//
//  MADDatabaseSqlite3BindingTests.m
//  MADSqlite3Tests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Coverage for the cache's bind path: a value bound under a column's declared
//  MADDataType, and the storage class it lands in.  Every pair is driven through
//  MADDatabaseDataBinding and -bindStatement:withBindings: into a NONE-affinity
//  column, so what sqlite3_column_type reports is exactly the class the bind
//  stored -- no affinity conversion.  See docs/project/registers/BUGS.md, "MADReportFormatter compares
//  untyped values through id" (the canonical-class contract).
//
//  Two tranches.  "Characterization" pins the pairs whose stored form the
//  contract keeps (NSNull -> NULL, NSNumber -> numeric, NSString -> TEXT,
//  NSData -> BLOB, and the coercions the bind has always done).  "Contract"
//  pins the pairs the contract changes: a value the bind could not represent
//  used to vanish silently (or raise); it must now be converted to the
//  column's canonical class, or stored NULL with a log -- never bound as
//  another class.
//

#import <XCTest/XCTest.h>

#import <MADFoundation/MADDataType.h>
#import <Foundation/NSDecimalNumber.h>
#import <MADAPI/MADDatabaseDataBinding.h>

#import "MADDatabaseSqlite3.h"
#import "sqlite3.h"

@interface MADDatabaseSqlite3BindingTests : XCTestCase

@property (nonatomic, assign) sqlite3 *database;
@property (nonatomic, strong) MADDatabaseSqlite3 *sqliteDatabase;

@end

@implementation MADDatabaseSqlite3BindingTests

- (void)setUp {
	[super setUp];
	XCTAssertEqual(sqlite3_open(":memory:", &_database), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(self.database, "CREATE TABLE t (c);", NULL, NULL, NULL), SQLITE_OK);
	// The binder is an instance method; it reads the handle only for error text.
	self.sqliteDatabase = [[MADDatabaseSqlite3 alloc] init];
}

- (void)tearDown {
	self.sqliteDatabase = nil;
	sqlite3_close(_database);
	_database = NULL;
	[super tearDown];
}

// Binds one value under its declared type and answers what the untyped reader
// gives back for the stored cell, with the raw storage class out.  The table is
// emptied between calls, so each pair is independent.
- (id)storedValueForType:(MADDataType)type value:(id)value storageClass:(int *)outStorageClass {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:type fieldIndex:0 value:value];
	sqlite3_stmt *statement = NULL;
	XCTAssertEqual(sqlite3_prepare_v2(self.database, "INSERT INTO t (c) VALUES (?);", -1, &statement, NULL), SQLITE_OK);
	[self.sqliteDatabase bindStatement:(void **)&statement withBindings:binding];
	XCTAssertEqual(sqlite3_step(statement), SQLITE_DONE);
	sqlite3_finalize(statement);

	XCTAssertEqual(sqlite3_prepare_v2(self.database, "SELECT c FROM t;", -1, &statement, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);
	int storage = sqlite3_column_type(statement, 0);
	id stored = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0];
	sqlite3_finalize(statement);
	XCTAssertEqual(sqlite3_exec(self.database, "DELETE FROM t;", NULL, NULL, NULL), SQLITE_OK);

	if (outStorageClass != NULL) *outStorageClass = storage;
	return stored;
}

#pragma mark - Characterization (the pairs the contract keeps)

- (void)testNullValuesStoreNull {
	int storage = 0;
	id stored = [self storedValueForType:MADDataTypeString value:[NSNull null] storageClass:&storage];
	XCTAssertEqual(storage, SQLITE_NULL);
	XCTAssertEqual(stored, [NSNull null]);
}

- (void)testBlobDataStoresABlob {
	NSData *data = [@"abc" dataUsingEncoding:NSUTF8StringEncoding];
	int storage = 0;
	id stored = [self storedValueForType:MADDataTypeBlob value:data storageClass:&storage];
	XCTAssertEqual(storage, SQLITE_BLOB);
	XCTAssertTrue([stored isKindOfClass:[NSData class]]);
	XCTAssertEqualObjects(stored, data);
}

- (void)testStringTextStoresText {
	int storage = 0;
	id stored = [self storedValueForType:MADDataTypeString value:@"hello" storageClass:&storage];
	XCTAssertEqual(storage, SQLITE3_TEXT);
	XCTAssertEqualObjects(stored, @"hello");
}

- (void)testIntegerNumberStoresAnInteger {
	int storage = 0;
	id stored = [self storedValueForType:MADDataTypeInteger value:@42 storageClass:&storage];
	XCTAssertEqual(storage, SQLITE_INTEGER);
	XCTAssertEqualObjects(stored, @42);
}

- (void)testDoubleNumberStoresAReal {
	int storage = 0;
	id stored = [self storedValueForType:MADDataTypeDouble value:@1.5 storageClass:&storage];
	XCTAssertEqual(storage, SQLITE_FLOAT);
	XCTAssertEqualWithAccuracy([(NSNumber *)stored doubleValue], 1.5, 0.0001);
}

- (void)testUnknownTypeStringifiesValues {
	int storage = 0;
	id stored = [self storedValueForType:MADDataTypeUnknown value:@42 storageClass:&storage];
	XCTAssertEqual(storage, SQLITE3_TEXT);
	XCTAssertEqualObjects(stored, @"42");
}

- (void)testDateComponentsInAStringColumnStoreTheEpoch {
	NSCalendar *gregorian = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
	NSDateComponents *components = [[NSDateComponents alloc] init];
	components.calendar = gregorian;
	components.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
	components.year = 2020; components.month = 1; components.day = 2;
	components.hour = 3; components.minute = 4; components.second = 5;
	NSDate *expected = [gregorian dateFromComponents:components];

	int storage = 0;
	id stored = [self storedValueForType:MADDataTypeDate value:components storageClass:&storage];
	XCTAssertEqual(storage, SQLITE_FLOAT);
	XCTAssertEqualWithAccuracy([(NSNumber *)stored doubleValue], expected.timeIntervalSince1970, 0.001);
}

- (void)testNumberInABlobColumnStoresNull {
	// Never silently another class: a number cannot be blob bytes, so the cell
	// is NULL -- silently today, logged once under the contract.
	int storage = 0;
	id stored = [self storedValueForType:MADDataTypeBlob value:@1 storageClass:&storage];
	XCTAssertEqual(storage, SQLITE_NULL);
	XCTAssertEqual(stored, [NSNull null]);
}

- (void)testTextInAnIntegerColumnParsesTheNumber {
	int storage = 0;
	id stored = [self storedValueForType:MADDataTypeInteger value:@"42" storageClass:&storage];
	XCTAssertEqual(storage, SQLITE_INTEGER);
	XCTAssertEqualObjects(stored, @42);
}

- (void)testTextInADoubleColumnCoercesTheNumber {
	int storage = 0;
	id stored = [self storedValueForType:MADDataTypeDouble value:@"1.5" storageClass:&storage];
	XCTAssertEqual(storage, SQLITE_FLOAT);
	XCTAssertEqualWithAccuracy([(NSNumber *)stored doubleValue], 1.5, 0.0001);
}

#pragma mark - Contract (the pairs the contract changes)

- (void)testDateInAStringColumnStoresNullWithoutRaising {
	// The old bind stored nothing and the cell came back NULL.  A plain string
	// column is not a date-family type -- only Date/DateTime/TimeStamp/Time get
	// the epoch form -- so an NSDate cannot be represented here: NULL with a
	// one-time log, never a crash and never another class.
	NSDate *date = [NSDate dateWithTimeIntervalSince1970:1234567890.5];
	int storage = 0;
	id stored = [self storedValueForType:MADDataTypeString value:date storageClass:&storage];
	XCTAssertEqual(storage, SQLITE_NULL);
	XCTAssertEqual(stored, [NSNull null]);
}

- (void)testDateInADateTimeColumnStoresTheEpoch {
	NSDate *date = [NSDate dateWithTimeIntervalSince1970:1234567890.5];
	int storage = 0;
	id stored = [self storedValueForType:MADDataTypeDateTime value:date storageClass:&storage];
	XCTAssertEqual(storage, SQLITE_FLOAT);
	XCTAssertEqualWithAccuracy([(NSNumber *)stored doubleValue], date.timeIntervalSince1970, 0.001);
}

- (void)testTextInABlobColumnStoresUtf8Data {
	// docs/project/registers/BUGS.md: the old bind stored the string as TEXT -- a different storage
	// class than the column's.  The canonical blob class is NSData.
	int storage = 0;
	id stored = [self storedValueForType:MADDataTypeBlob value:@"abc" storageClass:&storage];
	XCTAssertEqual(storage, SQLITE_BLOB);
	XCTAssertTrue([stored isKindOfClass:[NSData class]]);
	XCTAssertEqualObjects(stored, [@"abc" dataUsingEncoding:NSUTF8StringEncoding]);
}

- (void)testNumberInAStringColumnStoresItsText {
	// docs/project/registers/BUGS.md: the old bind stored nothing and the cell came back NULL.  The
	// canonical string class is NSString, and a number has a string form.
	int storage = 0;
	id stored = [self storedValueForType:MADDataTypeString value:@42 storageClass:&storage];
	XCTAssertEqual(storage, SQLITE3_TEXT);
	XCTAssertEqualObjects(stored, @"42");
}

- (void)testTextInADateColumnParsesTheEpoch {
	int storage = 0;
	id stored = [self storedValueForType:MADDataTypeDate value:@"1234567890" storageClass:&storage];
	XCTAssertEqual(storage, SQLITE_FLOAT);
	XCTAssertEqualWithAccuracy([(NSNumber *)stored doubleValue], 1234567890.0, 0.001);
}

- (void)testDataInAnIntegerColumnStoresNullWithoutRaising {
	// The old bind sent -longLongValue to the NSData and raised; a value the
	// column cannot represent must be NULL with a log, never a crash.
	NSData *data = [@"abc" dataUsingEncoding:NSUTF8StringEncoding];
	int storage = 0;
	id stored = [self storedValueForType:MADDataTypeInteger value:data storageClass:&storage];
	XCTAssertEqual(storage, SQLITE_NULL);
	XCTAssertEqual(stored, [NSNull null]);
}

- (void)testDateInADoubleColumnStoresNullWithoutRaising {
	// The old bind sent -doubleValue to the NSDate and raised.
	NSDate *date = [NSDate dateWithTimeIntervalSince1970:1234567890.5];
	int storage = 0;
	id stored = [self storedValueForType:MADDataTypeDouble value:date storageClass:&storage];
	XCTAssertEqual(storage, SQLITE_NULL);
	XCTAssertEqual(stored, [NSNull null]);
}

- (void)testBitStoresAnInteger {
	int storage = 0;
	id stored = [self storedValueForType:MADDataTypeBit value:@1 storageClass:&storage];
	XCTAssertEqual(storage, SQLITE_INTEGER);
	XCTAssertEqualObjects(stored, @1);
}

- (void)testSetYearAndGeometryStoreText {
	for (NSNumber *boxed in @[@(MADDataTypeSet), @(MADDataTypeYear), @(MADDataTypeGeometry)]) {
		MADDataType type = (MADDataType)boxed.intValue;
		int storage = 0;
		id stored = [self storedValueForType:type value:@"x" storageClass:&storage];
		XCTAssertEqual(storage, SQLITE3_TEXT, @"%@ stores TEXT", NSStringFromMADDataType(type));
		XCTAssertEqualObjects(stored, @"x");
	}
}

- (void)testImageStoresABlob {
	NSData *data = [@"abc" dataUsingEncoding:NSUTF8StringEncoding];
	int storage = 0;
	id stored = [self storedValueForType:MADDataTypeImage value:data storageClass:&storage];
	XCTAssertEqual(storage, SQLITE_BLOB);
	XCTAssertTrue([stored isKindOfClass:[NSData class]]);
	XCTAssertEqualObjects(stored, data);
}

static MADDatabaseDataBinding *MADMalformedBinding(MADDataType datatype, id value, NSUInteger fieldIndex) {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString
																			fieldIndex:fieldIndex
																				value:@"seed"];
	[binding setValue:value forKey:@"value"];
	[binding setValue:@(datatype) forKey:@"datatype"];
	return binding;
}

- (void)testHandBuiltBindingOutsideTheContractFailsClosedInDebugAndRelease {
	// A binding that bypasses -initWithDataType:fieldIndex:value: is refused in
	// both Debug and Release without calling sqlite3_bind: no SQL NULL is
	// fabricated and no statement executes.
	NSString *secretPayload = @"SECRET_MALFORMED_PAYLOAD";
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@1];
	XCTAssertNil(binding.error);
	[binding setValue:secretPayload forKey:@"value"];

	NSError *validationError = [binding canonicalValidationError];
	XCTAssertNotNil(validationError);
	XCTAssertEqualObjects(validationError.domain, MADDatabaseDataBindingErrorDomain);
	XCTAssertEqual(validationError.code, MADDatabaseDataBindingErrorMalformedValuePairing);
	XCTAssertEqualObjects(validationError.userInfo[MADDatabaseDataBindingFieldIndexErrorKey], @0);
	XCTAssertEqualObjects(validationError.userInfo[MADDatabaseDataBindingColumnNumberErrorKey], @1);
	XCTAssertEqualObjects(validationError.userInfo[MADDatabaseDataBindingDataTypeErrorKey], @(MADDataTypeInteger));
	NSString *reason = validationError.localizedFailureReason;
	XCTAssertTrue([reason containsString:@"Column 1"], @"%@", reason);
	XCTAssertTrue([reason containsString:@"Integer"], @"%@", reason);
	XCTAssertTrue([reason containsString:@"NSString"], @"%@", reason);
	XCTAssertFalse([reason containsString:secretPayload], @"the diagnostic must not echo the value");

	sqlite3_stmt *statement = NULL;
	XCTAssertEqual(sqlite3_prepare_v2(self.database, "INSERT INTO t (c) VALUES (?);", -1, &statement, NULL), SQLITE_OK);
	XCTAssertFalse([self.sqliteDatabase bindStatement:(void **)&statement withBindings:binding],
				   @"malformed binding must fail in Debug and Release");
	sqlite3_finalize(statement);
	statement = NULL;
	XCTAssertEqual(sqlite3_prepare_v2(self.database, "SELECT COUNT(*) FROM t;", -1, &statement, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);
	XCTAssertEqual(sqlite3_column_int64(statement, 0), 0);
	sqlite3_finalize(statement);

	// A genuine SQL NULL and the explicit empty/zero distinctions remain legal.
	int storage = 0;
	MADDatabaseDataBinding *genuineNull = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:[NSNull null]];
	XCTAssertNil(genuineNull.error);
	XCTAssertNil([genuineNull canonicalValidationError]);
	XCTAssertEqualObjects([self storedValueForType:MADDataTypeInteger value:[NSNull null] storageClass:&storage], [NSNull null]);
	XCTAssertEqual(storage, SQLITE_NULL);
	XCTAssertEqualObjects([self storedValueForType:MADDataTypeString value:@"" storageClass:&storage], @"");
	XCTAssertEqual(storage, SQLITE3_TEXT);
	XCTAssertEqualObjects([self storedValueForType:MADDataTypeInteger value:@0 storageClass:&storage], @0);
	XCTAssertEqual(storage, SQLITE_INTEGER);
}

- (void)testCanonicalValidationAcceptsLegitimateValuesAndRejectsMalformedMatrix {
	MADDatabaseDataBinding *validInteger = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:3 value:@(-9223372036854775807LL - 1)];
	XCTAssertNil([validInteger canonicalValidationError]);
	MADDatabaseDataBinding *validFloat = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeFloat fieldIndex:0 value:@1.5f];
	XCTAssertNil([validFloat canonicalValidationError]);
	MADDatabaseDataBinding *validDouble = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDouble fieldIndex:0 value:@1.5];
	XCTAssertNil([validDouble canonicalValidationError]);
	MADDatabaseDataBinding *validString = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString fieldIndex:0 value:@"héllo"];
	XCTAssertNil([validString canonicalValidationError]);
	MADDatabaseDataBinding *validDateEpoch = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDate fieldIndex:0 value:@"2026-10-28"];
	XCTAssertNil([validDateEpoch canonicalValidationError]);
	MADDatabaseDataBinding *validDecimal = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal fieldIndex:0 value:@"1158.38"];
	XCTAssertNil([validDecimal canonicalValidationError]);
	MADDatabaseDataBinding *validNaN = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal fieldIndex:0
																		   value:[NSDecimalNumber decimalNumberWithString:@"NaN"]];
	XCTAssertNil([validNaN canonicalValidationError]);
	MADDatabaseDataBinding *validBlob = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeBlob fieldIndex:0 value:[NSData data]];
	XCTAssertNil([validBlob canonicalValidationError]);
	MADDatabaseDataBinding *validNull = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal fieldIndex:0 value:[NSNull null]];
	XCTAssertNil([validNull canonicalValidationError]);

	NSString *secret = @"SECRET_PAIRING_VALUE";
	NSArray<NSDictionary *> *cases = @[
		@{ @"datatype": @(MADDataTypeInteger), @"value": secret },
		@{ @"datatype": @(MADDataTypeInteger), @"value": @3.5 },
		@{ @"datatype": @(MADDataTypeInteger), @"value": [NSData data] },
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
	for (NSDictionary *testCase in cases) {
		MADDataType datatype = (MADDataType)[testCase[@"datatype"] intValue];
		MADDatabaseDataBinding *binding = MADMalformedBinding(datatype, testCase[@"value"], 2);
		NSError *error = [binding canonicalValidationError];
		XCTAssertNotNil(error, @"datatype %d must reject %@", (int)datatype, testCase[@"value"]);
		XCTAssertEqualObjects(error.domain, MADDatabaseDataBindingErrorDomain);
		XCTAssertEqual(error.code, MADDatabaseDataBindingErrorMalformedValuePairing);
		XCTAssertEqualObjects(error.userInfo[MADDatabaseDataBindingFieldIndexErrorKey], @2);
		XCTAssertEqualObjects(error.userInfo[MADDatabaseDataBindingColumnNumberErrorKey], @3);
		XCTAssertEqualObjects(error.userInfo[MADDatabaseDataBindingDataTypeErrorKey], @(datatype));
		XCTAssertFalse([error.localizedFailureReason containsString:secret]);
		XCTAssertFalse([error.localizedDescription containsString:secret]);

		sqlite3_stmt *statement = NULL;
		XCTAssertEqual(sqlite3_prepare_v2(self.database, "INSERT INTO t (c) VALUES (?);", -1, &statement, NULL), SQLITE_OK);
		XCTAssertFalse([self.sqliteDatabase bindStatement:(void **)&statement withBindings:binding]);
		sqlite3_finalize(statement);
	}
	sqlite3_stmt *count = NULL;
	XCTAssertEqual(sqlite3_prepare_v2(self.database, "SELECT COUNT(*) FROM t;", -1, &count, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_step(count), SQLITE_ROW);
	XCTAssertEqual(sqlite3_column_int64(count, 0), 0);
	sqlite3_finalize(count);
}

- (void)testMalformedFirstMiddleAndLastParametersRejectPartiallyBoundStatement {
	XCTAssertEqual(sqlite3_exec(self.database, "CREATE TABLE triples (a, b, c);", NULL, NULL, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(self.database, "CREATE TABLE single (c);", NULL, NULL, NULL), SQLITE_OK);
	for (NSUInteger target = 0; target < 3; target++) {
		sqlite3_stmt *statement = NULL;
		XCTAssertEqual(sqlite3_prepare_v2(self.database, "INSERT INTO triples (a, b, c) VALUES (?, ?, ?);", -1, &statement, NULL), SQLITE_OK);
		NSString *secret = [NSString stringWithFormat:@"SECRET_PARAM_%lu", (unsigned long)target];
		for (NSUInteger index = 0; index < 3; index++) {
			MADDatabaseDataBinding *binding = index == target
				? MADMalformedBinding(MADDataTypeInteger, secret, index)
				: [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:index value:@(index + 10)];
			BOOL bound = [self.sqliteDatabase bindStatement:(void **)&statement withBindings:binding];
			XCTAssertEqual(bound, index != target,
						   @"parameter %lu should be %@", (unsigned long)index, index == target ? @"rejected" : @"bound");
		}
		char *expanded = sqlite3_expanded_sql(statement);
		NSString *expandedText = expanded != NULL ? [NSString stringWithUTF8String:expanded] : @"";
		sqlite3_free(expanded);
		XCTAssertFalse([expandedText containsString:secret], @"the rejected value is not bound or echoed: %@", expandedText);
		for (NSUInteger index = 0; index < 3; index++) {
			if (index == target) continue;
			NSString *validText = [NSString stringWithFormat:@"%lu", (unsigned long)(index + 10)];
			XCTAssertTrue([expandedText containsString:validText], @"valid parameter %lu retained: %@", (unsigned long)index, expandedText);
		}
		sqlite3_finalize(statement);
		XCTAssertEqual(sqlite3_exec(self.database, "SELECT COUNT(*) FROM triples;", NULL, NULL, NULL), SQLITE_OK);
	}

	// The caller-owned connection path reports the same rejection without
	// stepping the statement or storing a partial row.
	MADDatabaseDataBinding *validA = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@1];
	MADDatabaseDataBinding *badB = MADMalformedBinding(MADDataTypeInteger, @"SECRET_MIDDLE", 1);
	MADDatabaseDataBinding *validC = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:2 value:@3];
	sqlite3_stmt *statement = NULL;
	XCTAssertEqual(sqlite3_prepare_v2(self.database, "INSERT INTO single (c) VALUES (?);", -1, &statement, NULL), SQLITE_OK);
	XCTAssertTrue([self.sqliteDatabase bindStatement:(void **)&statement withBindings:validA]);
	XCTAssertFalse([self.sqliteDatabase bindStatement:(void **)&statement withBindings:badB]);
	char *expanded = sqlite3_expanded_sql(statement);
	NSString *expandedText = expanded != NULL ? [NSString stringWithUTF8String:expanded] : @"";
	sqlite3_free(expanded);
	XCTAssertTrue([expandedText containsString:@"1"], @"earlier valid binding retained: %@", expandedText);
	XCTAssertFalse([expandedText containsString:@"SECRET_MIDDLE"]);
	sqlite3_finalize(statement);
	// Keep validA/validC referenced for the compiler's unused warning policy.
	XCTAssertNotNil(validC.value);
}

- (void)testResetAndRetryBindsFreshValuesWithoutStaleParameters {
	sqlite3_stmt *statement = NULL;
	XCTAssertEqual(sqlite3_prepare_v2(self.database, "SELECT ?1 AS first, ?2 AS second;", -1, &statement, NULL), SQLITE_OK);
	MADDatabaseDataBinding *first = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@11];
	MADDatabaseDataBinding *badSecond = MADMalformedBinding(MADDataTypeInteger, @"SECRET", 1);
	XCTAssertTrue([self.sqliteDatabase bindStatement:(void **)&statement withBindings:first]);
	XCTAssertFalse([self.sqliteDatabase bindStatement:(void **)&statement withBindings:badSecond]);
	sqlite3_clear_bindings(statement);
	XCTAssertEqual(sqlite3_reset(statement), SQLITE_OK);

	MADDatabaseDataBinding *freshFirst = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@21];
	MADDatabaseDataBinding *freshSecond = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:1 value:@22];
	XCTAssertTrue([self.sqliteDatabase bindStatement:(void **)&statement withBindings:freshFirst]);
	XCTAssertTrue([self.sqliteDatabase bindStatement:(void **)&statement withBindings:freshSecond]);
	XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);
	XCTAssertEqual(sqlite3_column_int64(statement, 0), 21);
	XCTAssertEqual(sqlite3_column_int64(statement, 1), 22);
	XCTAssertEqual(sqlite3_reset(statement), SQLITE_OK);
	XCTAssertEqual(sqlite3_finalize(statement), SQLITE_OK);
}

- (void)testCopiedMalformedBindingIsRejectedAndValidCopyBinds {
	MADDatabaseDataBinding *valid = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString fieldIndex:0 value:@"hello"];
	MADDatabaseDataBinding *validCopy = [valid copy];
	XCTAssertNil([validCopy canonicalValidationError]);
	int storage = 0;
	MADDatabaseDataBinding *copyToStore = validCopy;
	sqlite3_stmt *statement = NULL;
	XCTAssertEqual(sqlite3_prepare_v2(self.database, "INSERT INTO t (c) VALUES (?);", -1, &statement, NULL), SQLITE_OK);
	XCTAssertTrue([self.sqliteDatabase bindStatement:(void **)&statement withBindings:copyToStore]);
	XCTAssertEqual(sqlite3_step(statement), SQLITE_DONE);
	sqlite3_finalize(statement);
	XCTAssertEqual(sqlite3_prepare_v2(self.database, "SELECT c FROM t;", -1, &statement, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);
	XCTAssertEqual(sqlite3_column_type(statement, 0), SQLITE3_TEXT);
	storage = sqlite3_column_type(statement, 0);
	XCTAssertEqual(storage, SQLITE3_TEXT);
	sqlite3_finalize(statement);
	XCTAssertEqual(sqlite3_exec(self.database, "DELETE FROM t;", NULL, NULL, NULL), SQLITE_OK);

	MADDatabaseDataBinding *malformed = MADMalformedBinding(MADDataTypeInteger, @"SECRET_BAD", 0);
	MADDatabaseDataBinding *malformedCopy = [malformed copy];
	NSError *copyError = [malformedCopy canonicalValidationError];
	XCTAssertNotNil(copyError);
	XCTAssertEqual(copyError.code, MADDatabaseDataBindingErrorMalformedValuePairing);
	XCTAssertFalse([copyError.localizedFailureReason containsString:@"SECRET_BAD"]);
	XCTAssertEqual(sqlite3_prepare_v2(self.database, "INSERT INTO t (c) VALUES (?);", -1, &statement, NULL), SQLITE_OK);
	XCTAssertFalse([self.sqliteDatabase bindStatement:(void **)&statement withBindings:malformedCopy]);
	sqlite3_finalize(statement);
}

- (void)testDecodedBindingArchiveValidatesCanonicalContract {
	// Valid values round-trip and bind normally, including genuine NULL.
	NSArray<MADDatabaseDataBinding *> *validBindings = @[
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@7],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString fieldIndex:0 value:@"text"],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal fieldIndex:0 value:@"12.50"],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeBlob fieldIndex:0 value:[@"blob" dataUsingEncoding:NSUTF8StringEncoding]],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:[NSNull null]],
	];
	MADDatabaseDataBinding *valid = validBindings.firstObject;
	NSData *validArchive = [NSKeyedArchiver archivedDataWithRootObject:valid requiringSecureCoding:YES error:NULL];
	NSError *archiveError = nil;
	MADDatabaseDataBinding *decoded = [NSKeyedUnarchiver unarchivedObjectOfClass:[MADDatabaseDataBinding class]
																	   fromData:validArchive
																		  error:&archiveError];
	XCTAssertNotNil(decoded, @"%@", archiveError);
	XCTAssertNil([decoded canonicalValidationError]);
	XCTAssertEqualObjects(decoded.value, @7);
	XCTAssertEqual(decoded.datatype, MADDataTypeInteger);
	sqlite3_stmt *statement = NULL;
	XCTAssertEqual(sqlite3_prepare_v2(self.database, "SELECT ?;", -1, &statement, NULL), SQLITE_OK);
	XCTAssertTrue([self.sqliteDatabase bindStatement:(void **)&statement withBindings:decoded]);
	XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);
	XCTAssertEqual(sqlite3_column_int64(statement, 0), 7);
	XCTAssertEqual(sqlite3_reset(statement), SQLITE_OK);
	sqlite3_finalize(statement);

	NSString *secret = @"SECRET_ARCHIVE_PAYLOAD";
	NSArray<MADDatabaseDataBinding *> *malformed = @[
		MADMalformedBinding(MADDataTypeInteger, secret, 0),
		MADMalformedBinding(MADDataTypeInteger, @3.5, 0),
		MADMalformedBinding(MADDataTypeString, [NSData data], 0),
		MADMalformedBinding(MADDataTypeDecimal, @"not-a-number", 0),
		MADMalformedBinding(MADDataTypeNull, @42, 0),
		MADMalformedBinding((MADDataType)999, @"x", 0),
	];
	for (MADDatabaseDataBinding *bad in malformed) {
		NSData *archive = [NSKeyedArchiver archivedDataWithRootObject:bad requiringSecureCoding:YES error:NULL];
		NSError *decodeError = nil;
		MADDatabaseDataBinding *badDecoded = [NSKeyedUnarchiver unarchivedObjectOfClass:[MADDatabaseDataBinding class]
																			  fromData:archive
																				 error:&decodeError];
		XCTAssertNil(badDecoded, @"a malformed archive must be rejected: %@", bad);
		if (decodeError != nil) {
			XCTAssertFalse([decodeError.localizedDescription containsString:secret]);
		}
	}

	// A failed binding archive keeps its construction error and stays unbindable.
	MADDatabaseDataBinding *failed = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																		   fieldIndex:0
																				value:@"not-a-number"];
	NSError *failedArchiveError = nil;
	NSData *failedArchive = [NSKeyedArchiver archivedDataWithRootObject:failed requiringSecureCoding:YES error:&failedArchiveError];
	XCTAssertNotNil(failedArchive, @"%@", failedArchiveError);
	failedArchiveError = nil;
	MADDatabaseDataBinding *decodedFailed = [NSKeyedUnarchiver unarchivedObjectOfClass:[MADDatabaseDataBinding class]
																			 fromData:failedArchive
																				error:&failedArchiveError];
	XCTAssertNotNil(decodedFailed, @"%@", failedArchiveError);
	XCTAssertNotNil(decodedFailed.error);
	XCTAssertEqual(decodedFailed.error.code, MADDatabaseDataBindingErrorInvalidDecimal);
	XCTAssertEqual([decodedFailed canonicalValidationError].code, MADDatabaseDataBindingErrorInvalidDecimal);
	XCTAssertEqual(sqlite3_prepare_v2(self.database, "INSERT INTO t (c) VALUES (?);", -1, &statement, NULL), SQLITE_OK);
	XCTAssertFalse([self.sqliteDatabase bindStatement:(void **)&statement withBindings:decodedFailed]);
	sqlite3_finalize(statement);
}

- (void)testDecimalStoresCanonicalTextAndReadsBackAsNSDecimalNumber {
	NSDecimalNumber *value = [NSDecimalNumber decimalNumberWithString:@"1158.38"];
	int storage = 0;
	id raw = [self storedValueForType:MADDataTypeDecimal value:value storageClass:&storage];
	XCTAssertEqual(storage, SQLITE3_TEXT);
	XCTAssertEqualObjects(raw, @"1158.38");

	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																		  fieldIndex:0
																			   value:value];
	sqlite3_stmt *statement = NULL;
	XCTAssertEqual(sqlite3_prepare_v2(self.database, "INSERT INTO t (c) VALUES (?);", -1, &statement, NULL), SQLITE_OK);
	[self.sqliteDatabase bindStatement:(void **)&statement withBindings:binding];
	XCTAssertEqual(sqlite3_step(statement), SQLITE_DONE);
	sqlite3_finalize(statement);

	XCTAssertEqual(sqlite3_prepare_v2(self.database, "SELECT c FROM t;", -1, &statement, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);
	id typed = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0 dataType:MADDataTypeDecimal];
	XCTAssertTrue([typed isKindOfClass:[NSDecimalNumber class]]);
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)typed stringValue]), @"1158.38");
	sqlite3_finalize(statement);
	XCTAssertEqual(sqlite3_exec(self.database, "DELETE FROM t;", NULL, NULL, NULL), SQLITE_OK);

	// A legacy cache row stored as REAL still reads back as NSNumber, not a fabricated decimal.
	XCTAssertEqual(sqlite3_exec(self.database, "INSERT INTO t (c) VALUES (1.25);", NULL, NULL, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_prepare_v2(self.database, "SELECT c FROM t;", -1, &statement, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);
	id legacy = [MADDatabaseSqlite3 databaseResultValue:statement columnNumber:0 dataType:MADDataTypeDecimal];
	XCTAssertTrue([legacy isKindOfClass:[NSNumber class]]);
	XCTAssertFalse([legacy isKindOfClass:[NSDecimalNumber class]]);
	XCTAssertEqualWithAccuracy([(NSNumber *)legacy doubleValue], 1.25, 0.0001);
	sqlite3_finalize(statement);
	XCTAssertEqual(sqlite3_exec(self.database, "DELETE FROM t;", NULL, NULL, NULL), SQLITE_OK);

	// Non-finite values are preserved as text so refresh/MADQL can reject them instead of
	// the cache reader manufacturing a NaN decimal.
	id nan = [self storedValueForType:MADDataTypeDecimal
								value:[NSDecimalNumber decimalNumberWithString:@"NaN"]
						 storageClass:&storage];
	XCTAssertEqual(storage, SQLITE3_TEXT);
	XCTAssertEqualObjects(nan, @"NaN");
}

- (void)testDecimalMalformedEmptyAndOutOfRangeBindingsFailInsteadOfStoringNull {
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
		XCTAssertNil(strict);
		XCTAssertEqualObjects(initError.domain, MADDatabaseDataBindingErrorDomain);
		XCTAssertEqual(initError.code, [testCase[@"code"] integerValue]);

		MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																				fieldIndex:0
																					 value:testCase[@"value"]];
		XCTAssertNotNil(binding);
		XCTAssertNil(binding.value, @"an invalid Decimal must never become NSNull");
		XCTAssertNotNil(binding.error);
		XCTAssertNotEqualObjects(binding.value, [NSNull null]);

		sqlite3_stmt *statement = NULL;
		XCTAssertEqual(sqlite3_prepare_v2(self.database, "INSERT INTO t (c) VALUES (?);", -1, &statement, NULL), SQLITE_OK);
		XCTAssertFalse([self.sqliteDatabase bindStatement:(void **)&statement withBindings:binding],
					   @"the binder refuses a failed binding instead of storing NULL");
		sqlite3_finalize(statement);

		XCTAssertEqual(sqlite3_prepare_v2(self.database, "SELECT COUNT(*) FROM t;", -1, &statement, NULL), SQLITE_OK);
		XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);
		XCTAssertEqual(sqlite3_column_int(statement, 0), 0);
		sqlite3_finalize(statement);
	}
}

@end
