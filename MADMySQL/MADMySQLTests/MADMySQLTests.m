//
//  MADMySQLTests.m
//  MADMySQLTests
//
//  Created by Michael Thomason on 9/18/15.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Offline unit tests for MADMySQL. Nothing in this file contacts a server;
//  see MADMySQLLiveTests.m for the tests that require the local MySQL instance
//  described in docs/project/build/DEVELOPER.md (127.0.0.1, root, root, employees).
//

#import <XCTest/XCTest.h>
#import <string.h>

#import <MADMySQL/MADMySQL.h>

#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADDataColumn.h>

#import "MADDataTypeMySQL.h"
#import "MADDatabaseMySQL.h"
#import "MADDatabaseConnectionMySql.h"
#import "MADMySQLServer.h"
#import "MADMySQLConnection.h"
#import "MADMySQLFetch.h"

#import <mysql.h>

// These selectors are implemented in MADDatabaseMySQL.m but are not declared in any
// @interface the framework exports. Declaring them here lets the tests reach them
// without widening MADDatabaseMySQL's public API.
@interface MADDatabaseMySQL (MADMySQLTestsInternal)
+ (NSError *)errorCouldNotGetCredientals;
- (NSString *)domain;
@end

@interface MADMySQLFetch (MADMySQLTestsInternal)
+ (MADDataColumn *)dataColumnForFieldName:(NSString *)fieldName
							   mySqlField:(MYSQL_FIELD)myField NS_RETURNS_RETAINED;
@end

@interface MADMySQLTests : XCTestCase

@end

@implementation MADMySQLTests

#pragma mark - MADDataTypeMySQL +dataTypeForNativeType:

// MySQL's native type codes are remapped onto the MADDataType enum. These tests
// pin the existing mapping rather than assert it is ideal; several entries are
// deliberately lossy (see the comments on the individual groups).

- (void)testDataTypeForNativeTypeMapsIntegralTypes {
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_TINY],     MADDataTypeShort);
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_SHORT],    MADDataTypeShort);
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_LONG],     MADDataTypeLong);
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_LONGLONG], MADDataTypeLongLong);
	// MYSQL_TYPE_INT24 (MEDIUMINT) maps to its own dedicated enum case, which every
	// downstream consumer groups with MADDataTypeInteger. The live suite exercises the
	// INT24 fetch path.
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_INT24],    MADDataTypeInt24);
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_BIT],      MADDataTypeBit);
}

- (void)testDataTypeForNativeTypeMapsStringTypes {
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_STRING],     MADDataTypeString);
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_VARCHAR],    MADDataTypeVarChar);
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_VAR_STRING], MADDataTypeVarChar);
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_ENUM],       MADDataTypeEnum);
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_SET],        MADDataTypeSet);
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_GEOMETRY],   MADDataTypeGeometry);
}

- (void)testDataTypeForNativeTypeMapsBlobVariants {
	// All four BLOB widths collapse to the single MADDataTypeBlob.
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_TINY_BLOB],   MADDataTypeBlob);
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_BLOB],        MADDataTypeBlob);
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_MEDIUM_BLOB], MADDataTypeBlob);
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_LONG_BLOB],   MADDataTypeBlob);
}

- (void)testDataTypeForNativeTypeMapsNumericTypes {
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_DECIMAL],    MADDataTypeDecimal);
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_NEWDECIMAL], MADDataTypeDecimal);
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_FLOAT],      MADDataTypeFloat);
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_DOUBLE],     MADDataTypeDouble);
}

- (void)testDataTypeForNativeTypeMapsTemporalTypes {
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_DATE],      MADDataTypeDate);
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_NEWDATE],   MADDataTypeDate);
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_DATETIME],  MADDataTypeDateTime);
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_TIMESTAMP], MADDataTypeTimeStamp);
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_YEAR],      MADDataTypeYear);
	// TIME is the dedicated MADDataTypeTime: the fetch code puts only hour/minute/second
	// into the NSDate, so a date-part formatter showed a date the value never had.
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_TIME],      MADDataTypeTime);
}

- (void)testDataTypeForNativeTypeMapsNullToNumber {
	// MYSQL_TYPE_NULL stays MADDataTypeNumber, deliberately. See docs/project/registers/BUGS.md, MADMySQL:
	// MADDataTypeNull is the binding-null used for null parameters, not a column type,
	// and it has no schema display case.
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:MYSQL_TYPE_NULL], MADDataTypeNumber);
}

- (void)testDataTypeForNativeTypeDefaultsToUnknownNativeCodesAreStrings {
	// Anything the switch does not recognise falls through to MADDataTypeString.
	// MADDataTypeUnknown is never produced by this mapping.
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:(NSInteger)-1],  MADDataTypeString);
	XCTAssertEqual((MADDataType)[MADDataTypeMySQL dataTypeForNativeType:(NSInteger)9999], MADDataTypeString);
}

#pragma mark - Identifier quoting

- (void)testNewSafeQueryFieldQualifiesAndQuotes {
	XCTAssertEqualObjects([MADDatabaseMySQL newSafeQueryField:@"emp_no" andTable:@"employees"],
						  @"`employees`.`emp_no`");
}

- (void)testNewSafeQueryFieldEscapesEmbeddedBackticks {
	// A backtick inside a name is escaped by doubling it, or the quoted name
	// would end early and the rest would be read as SQL.
	XCTAssertEqualObjects([MADDatabaseMySQL newSafeQueryField:@"a`b" andTable:@"t"], @"`t`.`a``b`");
}

- (void)testNewSafeIdentifierQuotesBareName {
	// -newSafeIdentifier: is declared as an instance method; the class-level variant
	// exists in the implementation but is not part of the published interface.
	MADDatabaseMySQL *db = [[MADDatabaseMySQL alloc] init];
	XCTAssertEqualObjects([db newSafeIdentifier:@"employees"], @"`employees`");
}

- (void)testQueryKeyTableMatchesSafeQueryField {
	MADDatabaseMySQL *db = [[MADDatabaseMySQL alloc] init];
	XCTAssertEqualObjects([db queryKey:@"salary" table:@"salaries"],
						  [MADDatabaseMySQL newSafeQueryField:@"salary" andTable:@"salaries"]);
	XCTAssertEqualObjects([db queryKey:@"salary" table:@"salaries"], @"`salaries`.`salary`");
	XCTAssertEqualObjects([db queryKey:@"a`b" table:@"salaries"], @"`salaries`.`a``b`");
}

- (void)testInstanceNewSafeIdentifierQuotesName {
	MADDatabaseMySQL *db = [[MADDatabaseMySQL alloc] init];
	XCTAssertEqualObjects([db newSafeIdentifier:@"dept_emp"], @"`dept_emp`");
}

#pragma mark - Literal quoting

// The complete escape needs the live session (see -newSafeLiteral:), and the live
// suite covers that. This pins the path taken when there is none: MySQL's default
// string rules, where backslash escapes the next byte. Doubling it keeps a later
// query from silently reading C:\temp as C:<TAB>emp after the session is gone.
- (void)testNewSafeLiteralWithoutASessionUsesMySQLDefaultEscapes {
	MADDatabaseMySQL *db = [[MADDatabaseMySQL alloc] init];
	XCTAssertEqualObjects([db newSafeLiteral:@"London"], @"'London'");
	XCTAssertEqualObjects([db newSafeLiteral:@"O'Brien"], @"'O''Brien'");
	XCTAssertEqualObjects([db newSafeLiteral:@"C:\\temp"], @"'C:\\\\temp'");
	XCTAssertEqualObjects([db newSafeLiteral:nil], @"NULL");
}

#pragma mark - MADDatabaseMySQL identity

- (void)testDriverMetadata {
	XCTAssertEqualObjects([MADDatabaseMySQL driverName], @"MySQL Native Client");
	XCTAssertEqualObjects([MADDatabaseMySQL imageIconName], @"UIImageExportTypeMySQL");
}

- (void)testDomainIsClassName {
	MADDatabaseMySQL *db = [[MADDatabaseMySQL alloc] init];
	XCTAssertEqualObjects([db domain], @"MADDatabaseMySQL");
}

- (void)testErrorCouldNotGetCredientalsShape {
	NSError *error = [MADDatabaseMySQL errorCouldNotGetCredientals];
	XCTAssertEqualObjects(error.domain, @"MADDatabaseMySQL");
	XCTAssertEqual(error.code, 43421);
	XCTAssertNotNil(error.localizedDescription);
	XCTAssertNotNil(error.localizedFailureReason);
}

#pragma mark - MADDatabaseConnectionMySql

- (void)testConnectionInitializationStoresProperties {
	MADDatabaseConnectionMySql *conn =
		[[MADDatabaseConnectionMySql alloc] initWithHost:@"db.example.com"
											   database:@"employees"
												andPort:3306];
	XCTAssertEqualObjects(conn.host, @"db.example.com");
	XCTAssertEqualObjects(conn.server, @"db.example.com");
	XCTAssertEqualObjects(conn.database, @"employees");
	XCTAssertEqual(conn.port, 3306);
	XCTAssertEqual(conn.databaseType, MADDatabaseTypeMySQL);
	XCTAssertTrue(conn.requiresCredentials);
}

- (void)testConnectionServerPropertyIsTrimmedButHostIsNot {
	MADDatabaseConnectionMySql *conn =
		[[MADDatabaseConnectionMySql alloc] initWithHost:@"  db.example.com \n"
											   database:@"employees"
												andPort:3306];
	XCTAssertEqualObjects(conn.server, @"db.example.com");
	XCTAssertEqualObjects(conn.host, @"  db.example.com \n");
}

- (void)testConnectionIdentifier {
	XCTAssertEqualObjects([MADDatabaseConnectionMySql Identifier], @"MySQL");
	MADDatabaseConnectionMySql *conn =
		[[MADDatabaseConnectionMySql alloc] initWithHost:@"h" database:@"d" andPort:1];
	XCTAssertEqualObjects(conn.identifier, @"MySQL");
}

- (void)testConnectionStringFormat {
	MADDatabaseConnectionMySql *conn =
		[[MADDatabaseConnectionMySql alloc] initWithHost:@"db.example.com"
											   database:@"employees"
												andPort:3306];
	XCTAssertEqualObjects(conn.connectionString, @"(MySQL)[db.example.com:3306]employees");
}

- (void)testConnectionCopyIsIndependent {
	MADDatabaseConnectionMySql *conn =
		[[MADDatabaseConnectionMySql alloc] initWithHost:@"db.example.com"
											   database:@"employees"
												andPort:3306];
	MADDatabaseConnectionMySql *copy = [conn copyWithZone:nil];
	XCTAssertEqualObjects(copy.host, conn.host);
	XCTAssertEqualObjects(copy.database, conn.database);
	XCTAssertEqual(copy.port, conn.port);
	XCTAssertEqualObjects(copy.connectionString, conn.connectionString);
}

- (void)testConnectionCodingRoundTripCarriesTheConnectionState {
	MADDatabaseConnectionMySql *conn =
		[[MADDatabaseConnectionMySql alloc] initWithHost:@"db.example.com"
											   database:@"employees"
												andPort:3306];

	NSError *error = nil;
	NSData *data = [NSKeyedArchiver archivedDataWithRootObject:conn requiringSecureCoding:YES error:&error];
	XCTAssertNil(error);
	XCTAssertNotNil(data);

	MADDatabaseConnectionMySql *decoded =
		[NSKeyedUnarchiver unarchivedObjectOfClass:[MADDatabaseConnectionMySql class]
										  fromData:data
											 error:&error];
	XCTAssertNil(error);
	XCTAssertNotNil(decoded);
	XCTAssertEqualObjects(decoded.host, @"db.example.com");
	XCTAssertEqualObjects(decoded.server, @"db.example.com");
	XCTAssertEqualObjects(decoded.database, @"employees");
	XCTAssertEqual(decoded.port, 3306);
	XCTAssertEqual(decoded.databaseType, MADDatabaseTypeMySQL);
	XCTAssertEqualObjects(decoded.connectionString, @"(MySQL)[db.example.com:3306]employees");
}

- (void)testNewDatabaseConnectionFromProperties {
	MADDatabaseConnectionMySql *seed =
		[[MADDatabaseConnectionMySql alloc] initWithHost:@"db.example.com"
											   database:@"employees"
												andPort:3306];
	MADDatabaseConnectionMySql *built = [MADDatabaseConnectionMySql newDatabaseConnection:seed];
	XCTAssertEqualObjects(built.host, @"db.example.com");
	XCTAssertEqualObjects(built.database, @"employees");
	XCTAssertEqual(built.port, 3306);
}

#pragma mark - MADMySQLServer defaults

- (void)testMADMySQLServerDefaults {
	MADMySQLServer *server = [[MADMySQLServer alloc] init];
	XCTAssertEqualObjects(server.host, @"localhost");
	XCTAssertEqualObjects(server.user, @"username");
	XCTAssertEqualObjects(server.password, @"password");
	XCTAssertEqualObjects(server.schema, @"test");
	XCTAssertEqual(server.port, 3306u);
	XCTAssertEqual(server.flags, (unsigned long)CLIENT_FOUND_ROWS);
	XCTAssertEqual(server.connectionTimeout, 30u);
}

- (void)testMADMySQLServerDescriptionOmitsPassword {
	MADMySQLServer *server = [[MADMySQLServer alloc] init];
	server.host = @"db.example.com";
	server.user = @"alice";
	server.password = @"super-secret";
	NSString *description = [server description];
	XCTAssertTrue([description containsString:@"db.example.com"]);
	XCTAssertTrue([description containsString:@"alice"]);
	XCTAssertFalse([description containsString:@"super-secret"]);
}

#pragma mark - mySQLTypeForType

- (void)testMySqlTypeForTypeNamesCommonTypes {
	XCTAssertEqualObjects(@(mySQLTypeForType(MYSQL_TYPE_TINY)),      @"MYSQL_TYPE_TINY");
	XCTAssertEqualObjects(@(mySQLTypeForType(MYSQL_TYPE_SHORT)),     @"MYSQL_TYPE_SHORT");
	XCTAssertEqualObjects(@(mySQLTypeForType(MYSQL_TYPE_LONG)),      @"MYSQL_TYPE_LONG");
	XCTAssertEqualObjects(@(mySQLTypeForType(MYSQL_TYPE_LONGLONG)),  @"MYSQL_TYPE_LONGLONG");
	XCTAssertEqualObjects(@(mySQLTypeForType(MYSQL_TYPE_INT24)),     @"MYSQL_TYPE_INT24");
	XCTAssertEqualObjects(@(mySQLTypeForType(MYSQL_TYPE_FLOAT)),     @"MYSQL_TYPE_FLOAT");
	XCTAssertEqualObjects(@(mySQLTypeForType(MYSQL_TYPE_DOUBLE)),    @"MYSQL_TYPE_DOUBLE");
	XCTAssertEqualObjects(@(mySQLTypeForType(MYSQL_TYPE_NEWDECIMAL)),@"MYSQL_TYPE_NEWDECIMAL");
	XCTAssertEqualObjects(@(mySQLTypeForType(MYSQL_TYPE_DATE)),      @"MYSQL_TYPE_DATE");
	XCTAssertEqualObjects(@(mySQLTypeForType(MYSQL_TYPE_TIME)),      @"MYSQL_TYPE_TIME");
	XCTAssertEqualObjects(@(mySQLTypeForType(MYSQL_TYPE_DATETIME)),  @"MYSQL_TYPE_DATETIME");
	XCTAssertEqualObjects(@(mySQLTypeForType(MYSQL_TYPE_TIMESTAMP)), @"MYSQL_TYPE_TIMESTAMP");
	XCTAssertEqualObjects(@(mySQLTypeForType(MYSQL_TYPE_YEAR)),      @"MYSQL_TYPE_YEAR");
	XCTAssertEqualObjects(@(mySQLTypeForType(MYSQL_TYPE_VARCHAR)),   @"MYSQL_TYPE_VARCHAR");
	XCTAssertEqualObjects(@(mySQLTypeForType(MYSQL_TYPE_STRING)),    @"MYSQL_TYPE_STRING");
	XCTAssertEqualObjects(@(mySQLTypeForType(MYSQL_TYPE_BLOB)),      @"MYSQL_TYPE_BLOB");
	XCTAssertEqualObjects(@(mySQLTypeForType(MYSQL_TYPE_TINY_BLOB)), @"MYSQL_TYPE_TINY_BLOB");
	XCTAssertEqualObjects(@(mySQLTypeForType(MYSQL_TYPE_ENUM)),      @"MYSQL_TYPE_ENUM");
	XCTAssertEqualObjects(@(mySQLTypeForType(MYSQL_TYPE_SET)),       @"MYSQL_TYPE_SET");
	XCTAssertEqualObjects(@(mySQLTypeForType(MYSQL_TYPE_BIT)),       @"MYSQL_TYPE_BIT");
	XCTAssertEqualObjects(@(mySQLTypeForType(MYSQL_TYPE_GEOMETRY)),  @"MYSQL_TYPE_GEOMETRY");
}

// MYSQL_TYPE_MEDIUM_BLOB and MYSQL_TYPE_LONG_BLOB both used to return the string
// "MYSQL_TYPE_DECIMAL" -- a copy/paste slip in this diagnostics-only helper. Fixed
// in MADMySQLFetch.m; these assertions keep it fixed. Likewise MYSQL_TYPE_LONGLONG had
// no case at all and fell through to "Unknown".
- (void)testMySqlTypeForTypeNamesBlobAndLongLongTypes {
	XCTAssertEqualObjects(@(mySQLTypeForType(MYSQL_TYPE_MEDIUM_BLOB)), @"MYSQL_TYPE_MEDIUM_BLOB");
	XCTAssertEqualObjects(@(mySQLTypeForType(MYSQL_TYPE_LONG_BLOB)),   @"MYSQL_TYPE_LONG_BLOB");
	XCTAssertEqualObjects(@(mySQLTypeForType(MYSQL_TYPE_LONGLONG)),    @"MYSQL_TYPE_LONGLONG");
}

- (void)testMySqlTypeForTypeUnknownFallsBack {
	XCTAssertEqualObjects(@(mySQLTypeForType((enum enum_field_types)12345)), @"Unknown");
}

// MySQL's wire metadata reports decimals = 31 for FLOAT/DOUBLE as a display hint,
// not a fixed scale; only DECIMAL/NEWDECIMAL carry a declared scale.
- (void)testColumnMetadataKeepsDecimalScaleAndLeavesFloatScaleZero {
	MYSQL_FIELD decimalField;
	memset(&decimalField, 0, sizeof(decimalField));
	decimalField.name = (char *)"amount";
	decimalField.type = MYSQL_TYPE_NEWDECIMAL;
	decimalField.length = 8;
	decimalField.decimals = 2;
	MADDataColumn *decimalColumn = [MADMySQLFetch dataColumnForFieldName:@"amount"
															 mySqlField:decimalField];
	XCTAssertEqual(decimalColumn.type, MADDataTypeDecimal);
	XCTAssertEqual(decimalColumn.dataPercision, 2);

	MYSQL_FIELD doubleField;
	memset(&doubleField, 0, sizeof(doubleField));
	doubleField.name = (char *)"ratio";
	doubleField.type = MYSQL_TYPE_DOUBLE;
	doubleField.length = 22;
	doubleField.decimals = 31;
	MADDataColumn *doubleColumn = [MADMySQLFetch dataColumnForFieldName:@"ratio"
															mySqlField:doubleField];
	XCTAssertEqual(doubleColumn.type, MADDataTypeDouble);
	XCTAssertEqual(doubleColumn.dataPercision, 0,
				   @"a DOUBLE's 31-decimal display hint is not a declared scale");

	MYSQL_FIELD floatField;
	memset(&floatField, 0, sizeof(floatField));
	floatField.name = (char *)"factor";
	floatField.type = MYSQL_TYPE_FLOAT;
	floatField.length = 12;
	floatField.decimals = 31;
	MADDataColumn *floatColumn = [MADMySQLFetch dataColumnForFieldName:@"factor"
														   mySqlField:floatField];
	XCTAssertEqual(floatColumn.type, MADDataTypeFloat);
	XCTAssertEqual(floatColumn.dataPercision, 0);
}

#pragma mark - Connection failure paths (no server required)

- (void)testConnectToServerWithNoListenerFailsCleanly {
	MADMySQLServer *server = [[MADMySQLServer alloc] init];
	server.host = @"127.0.0.1";
	server.port = 1;            // privileged, nothing listens here
	server.user = @"root";
	server.password = @"root";
	server.schema = @"employees";

	NSError *error = nil;
	MADMySQLConnection *connection = [MADMySQLConnection connectToServer:server error:&error];

	XCTAssertNil(connection);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, @"MADDatabaseMySQL");
	XCTAssertNotEqual(error.code, 0);
	XCTAssertNotNil(error.userInfo[@"MySQLErrorNumberKey"]);
	XCTAssertEqualObjects(error.userInfo[@"MySQLHostnameKey"], @"127.0.0.1");
	XCTAssertEqualObjects(error.userInfo[@"MySQLSchemaKey"], @"employees");
}

- (void)testConnectToServerWithoutErrorPointerStillReturnsNil {
	MADMySQLServer *server = [[MADMySQLServer alloc] init];
	server.host = @"127.0.0.1";
	server.port = 1;
	XCTAssertNil([MADMySQLConnection connectToServer:server]);
}

// The error: variant must treat a NULL error pointer as "I don't care", the same
// way +connectToServer: does.  Before the guard it wrote through NULL on a failed
// connection and took the process down.
- (void)testConnectToServerWithNoListenerAndANULLErrorPointerDoesNotCrash {
	MADMySQLServer *server = [[MADMySQLServer alloc] init];
	server.host = @"127.0.0.1";
	server.port = 1;
	XCTAssertNil([MADMySQLConnection connectToServer:server error:NULL]);
}

- (void)testConnectToServersReturnsNilWhenAllCandidatesFail {
	MADMySQLServer *first = [[MADMySQLServer alloc] init];
	first.host = @"127.0.0.1";
	first.port = 1;

	MADMySQLServer *second = [[MADMySQLServer alloc] init];
	second.host = @"127.0.0.1";
	second.port = 1;

	// Bind to a local first: a comma inside an @[...] literal would otherwise be
	// taken as an extra argument to the XCTest macro.
	NSArray *candidates = @[first, second];
	XCTAssertNil([MADMySQLConnection connectToServers:candidates]);
}

#pragma mark - MADMySQLConnection without a server behind it

// -[MADMySQLConnection init] is not how the app builds connections (the factories
// answer nil when the server cannot be reached), but it produces the state
// these tests need: an object whose handle is NULL.  Reading from it is safe;
// the mutating session commands are not (see docs/project/registers/BUGS.md).

- (void)testErrorAccessorsOnAConnectionWithoutAServer {
	MADMySQLConnection *connection = [[MADMySQLConnection alloc] init];

	// The client library checks for a NULL handle, so the "why did it not
	// connect?" accessors answer instead of faulting.
	XCTAssertEqual([connection errorNumber], (unsigned int)0);
	const char *text = [connection errorText];
	XCTAssertTrue(text != NULL);
	XCTAssertEqualObjects([NSString stringWithUTF8String:text], @"");
}

- (void)testTransactionsFlagStartsOff {
	MADMySQLConnection *connection = [[MADMySQLConnection alloc] init];
	XCTAssertFalse(connection.transactionsEnabled);
}

- (void)testDescriptionOfAConnectionWithoutAServer {
	MADMySQLConnection *connection = [[MADMySQLConnection alloc] init];

	NSString *description = [connection description];
	XCTAssertTrue([description containsString:@"NO"], @"Expected the disconnected state in: %@", description);
}

@end
