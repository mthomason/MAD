//
//  MADTdsClientLiveTests.m
//  MADTdsClientTests
//
//  Created by Michael Thomason on 9/30/26.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Integration tests for MADTdsClient that talk to a real SQL Server -- this is the
//  only way to exercise the freetds calls behind -connect:andPassword:error:,
//  -getTablesFromConnection:error:, -fieldsForTable:connection:error: and
//  -runSQL:onDataTable:fieldKeys:process:.
//
//  The server is the local Docker instance documented in docs/project/build/DEVELOPER.md:
//
//      SQL Server 2022 Developer Edition, 127.0.0.1, sa, Root1@Root2,
//      AdventureWorksLT2022
//
//  Every credential can be overridden with an environment variable so the suite can
//  be pointed at another instance without editing code:
//
//      MAD_TDS_TEST_HOST, MAD_TDS_TEST_USER, MAD_TDS_TEST_PASSWORD,
//      MAD_TDS_TEST_DATABASE
//
//  If the server cannot be reached the suite SKIPS rather than fails, so a machine
//  without SQL Server still gets a green run for the offline tests in
//  MADTdsClientTests.m.
//
//  The tests are read-only against the shipped AdventureWorksLT2022 tables. The one
//  test that has to write creates and drops its own table, dbo.mad_tds_dml_probe, and
//  drops it first so a re-run after an aborted test is self-healing.
//
//  Note on the port: this freetds build has no DBSETLPORT, so
//  -connect:andPassword:error: passes the port in the server string it hands to
//  dbopen() -- "host:port" -- which freetds parses. The tests below use 1433.
//
//  Note on connections: -runSQL:onDataTable:fieldKeys:process: closes the DBPROCESS it
//  is handed, so a statement cannot be run twice on one connection. Every query in
//  this file therefore opens its own, via -query: / -execute:. See
//  -testEachStatementNeedsItsOwnConnection.
//

#import <XCTest/XCTest.h>

#import <MADTdsClient/MADTdsClient.h>
#import <MADTds/sybdb.h>

#import <MADFoundation/MADDataTable.h>
#import <MADFoundation/MADDataTableVirtual.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADCredential.h>
#import <MADAPI/MADDatabaseType.h>
#import <MADAPI/MADDatabaseDataBinding.h>
#include <limits.h>
#import <MADAPI/MADDatabaseConnection.h>
#import <MADAPI/MADDatabaseResultsProtocol.h>
#import <MADAPI/MADDatabaseTable.h>
#import <MADAPI/MADDatabaseField.h>

// Declared in MADDatabaseSQLServer.m but not in any published header. Declaring them
// here reaches the live paths without widening the framework's public API.
@interface MADDatabaseSQLServer (MADTdsClientLiveTestsInternal)
- (void *)connect:(NSString *)username andPassword:(NSString *)password error:(NSError * __autoreleasing *)error;
- (id)connectWithConnection:(MADDatabaseConnection *)connection
				 credentals:(MADCredential *)credentals
			connectionError:(NSError * __autoreleasing *)error;
- (void)closeConnection:(id)process;
- (NSArray <MADDatabaseTable *> *)getTablesFromConnection:(id)process
													error:(NSError * __autoreleasing *)outError;
- (NSArray <MADDatabaseField *> *)fieldsForTable:(NSString *)tableName
									 connection:(id)process
										  error:(NSError * __autoreleasing *)error;
- (BOOL)runSQL:(NSString *)sql
   onDataTable:(MADDataTable *)datatable
	 fieldKeys:(NSArray *)fieldKeys
	   process:(id)process
		 error:(NSError * __autoreleasing *)error;
- (void)getTables:(void (^)(BOOL success, NSError *error, NSArray <MADDatabaseTable *> *tables))completion;
@end

// -getTables: calls -connectWithConnection:credentals:connectionError: with a nil
// credential, which makes the base class ask its delegate for the credentials of that
// connection string. Without a delegate nothing is vended, the connection is never
// opened and the block reports "No Connection" -- so the stub below is what the app's
// own controller supplies.
@interface MADTdsCredentialStub : NSObject <MADDatabaseResultsProtocol>
@property (nonatomic, copy) NSString *username;
@property (nonatomic, copy) NSString *password;
@end

@implementation MADTdsCredentialStub
- (MADCredential *)getCredentialsForKey:(NSString *)key {
	return [[MADCredential alloc] initWithUsername:self.username andPassword:self.password];
}
@end

@interface MADTdsClientLiveTests : XCTestCase

@end

@implementation MADTdsClientLiveTests {
	MADDatabaseSQLServer *_database;
	id _process;
}

#pragma mark - Fixtures

+ (NSDictionary<NSString *, NSString *> *)testSettings {
	NSDictionary<NSString *, NSString *> *env = [[NSProcessInfo processInfo] environment];
	return @{
		@"host"     : env[@"MAD_TDS_TEST_HOST"]     ?: @"127.0.0.1",
		@"user"     : env[@"MAD_TDS_TEST_USER"]     ?: @"sa",
		@"password" : env[@"MAD_TDS_TEST_PASSWORD"] ?: @"Root1@Root2",
		@"database" : env[@"MAD_TDS_TEST_DATABASE"] ?: @"AdventureWorksLT2022",
	};
}

+ (MADDatabaseConnectionSQLServer *)testConnection {
	NSDictionary<NSString *, NSString *> *settings = [self testSettings];
	NSString *host = settings[@"host"];
	return [[MADDatabaseConnectionSQLServer alloc] initWithHost:host
														 server:host
													   database:settings[@"database"]
														andPort:1433];
}

// Every test needs a server. Establishing the connection once proves reachability and
// is cached, so the suite skips as a unit when there is no SQL Server to talk to.
+ (BOOL)serverIsAvailable {
	static BOOL available = NO;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		MADDatabaseSQLServer *db = [[MADDatabaseSQLServer alloc] init];
		db.databaseConnection = [self testConnection];
		NSDictionary<NSString *, NSString *> *settings = [self testSettings];
		NSError *error = nil;
		DBPROCESS *dbconn = [db connect:settings[@"user"]
							andPassword:settings[@"password"]
								  error:&error];
		available = (dbconn != NULL && error == nil);
		if (dbconn != NULL) { dbclose(dbconn); }
	});
	return available;
}

- (void)requireServer {
	XCTSkipIf(![[self class] serverIsAvailable],
			  @"No SQL Server reachable; see docs/project/build/DEVELOPER.md for the expected test instance.");
}

- (id)openProcess {
	MADDatabaseSQLServer *db = [[MADDatabaseSQLServer alloc] init];
	MADDatabaseConnectionSQLServer *connection = [[self class] testConnection];
	db.databaseConnection = connection;

	NSDictionary<NSString *, NSString *> *settings = [[self class] testSettings];
	MADCredential *credential = [[MADCredential alloc] initWithUsername:settings[@"user"]
															andPassword:settings[@"password"]];

	// The error is deliberately not asked for: -connectWithConnection:... rebinds its
	// own error parameter to a local instead of writing through to the caller's, so a
	// nil return is the only signal it gives. Passing NULL also sidesteps the unguarded
	// *error dereferences in -connect:andPassword:error:.
	//
	// The DBPROCESS is boxed the way -connectWithConnection:... boxes it, because the
	// methods under test send -process to this argument rather than reading it as a
	// bare pointer.
	id process = [db connectWithConnection:connection
								credentals:credential
						  connectionError:NULL];
	XCTAssertNotNil(process, @"Expected to connect to %@", settings[@"host"]);

	_database = db;
	_process = process;
	return process;
}

- (void)tearDown {
	// Only the schema-reading tests still hold an open connection by this point; the
	// ones that ran a statement have had it closed underneath them by -runSQL:, so
	// closing it again would be a double free.
	if (_process != nil) {
		[_database closeConnection:_process];
	}
	_process = nil;
	_database = nil;
	[super tearDown];
}

// Runs one statement on a connection of its own and reports whether it succeeded.
- (BOOL)execute:(NSString *)sql {
	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	return [self execute:sql into:table];
}

- (BOOL)execute:(NSString *)sql into:(MADDataTable *)table {
	return [self execute:sql into:table error:NULL];
}

- (BOOL)execute:(NSString *)sql into:(MADDataTable *)table error:(NSError * __autoreleasing *)error {
	MADDatabaseSQLServer *db = [[MADDatabaseSQLServer alloc] init];
	MADDatabaseConnectionSQLServer *connection = [[self class] testConnection];
	db.databaseConnection = connection;

	NSDictionary<NSString *, NSString *> *settings = [[self class] testSettings];
	MADCredential *credential = [[MADCredential alloc] initWithUsername:settings[@"user"]
															andPassword:settings[@"password"]];
	id process = [db connectWithConnection:connection
								credentals:credential
						  connectionError:NULL];
	XCTAssertNotNil(process, @"Expected to connect to %@", settings[@"host"]);
	return [db runSQL:sql onDataTable:table fieldKeys:nil process:process error:error];
}

// Runs one statement on a connection of its own and returns the rows it produced.
- (MADDataTable *)query:(NSString *)sql {
	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	[self execute:sql into:table];
	return table;
}

#pragma mark - Connection

- (void)testConnectToLocalServerSucceeds {
	[self requireServer];
	MADDatabaseSQLServer *db = [[MADDatabaseSQLServer alloc] init];
	db.databaseConnection = [[self class] testConnection];
	NSDictionary<NSString *, NSString *> *settings = [[self class] testSettings];

	NSError *error = nil;
	DBPROCESS *dbconn = [db connect:settings[@"user"]
						andPassword:settings[@"password"]
							  error:&error];

	XCTAssertTrue(dbconn != NULL, @"Expected a connection, got error: %@", error);
	XCTAssertNil(error);
	dbclose(dbconn);
}

// The database named in the connection is sent as the login's default catalog, so a
// query can name an unqualified table from it. If DBSETLDBNAME were dropped the login
// would land in master and this would fail.
- (void)testConnectedSessionUsesTheRequestedDatabase {
	[self requireServer];
	MADDataTable *table = [self query:@"SELECT DB_NAME() AS db"];

	XCTAssertEqual([table numberOfRows], 1u);
	XCTAssertEqualObjects([table objectAtRow:0 column:0], [[self class] testSettings][@"database"]);
}

#pragma mark - Connection lifetime

// -runSQL:onDataTable:fieldKeys:process: calls dbclose() on the DBPROCESS it is given
// before returning, on every path. The DBPROCESS was opened by the caller --
// -executeQuery:... and -getTables: both connect and then hand the process to a callee
// -- so this frees memory the caller still considers live and leaves
// MADDatabaseProcessSQLServer holding a dangling pointer.
//
// The direct consequence is that a caller must not close the connection it opened, and
// that nothing may be run on it afterwards. Both abort the process inside freetds; the
// first was confirmed from a crash report:
//
//     dbstring_free -> dbclose -> -[MADDatabaseSQLServer closeConnection:]
//
// Neither is something a test can assert on, so what is pinned here is the pattern that
// does work, because it is the only one that does: one statement per connection.
//
// Contrast -getTablesFromConnection:error: and -fieldsForTable:connection:error:,
// which leave the connection open -- their dbclose calls are commented out.
- (void)testEachStatementNeedsItsOwnConnection {
	[self requireServer];
	XCTAssertEqualObjects([[self query:@"SELECT 1 AS a"] objectAtRow:0 column:0], @1);
	XCTAssertEqualObjects([[self query:@"SELECT 2 AS a"] objectAtRow:0 column:0], @2);
}

#pragma mark - Scalar round trips

- (void)testSelectIntegerLiteral {
	[self requireServer];
	MADDataTable *table = [self query:@"SELECT 255 AS f1"];

	XCTAssertEqual([table numberOfRows], 1u);
	XCTAssertEqual([table numberOfColumns], 1u);
	XCTAssertEqualObjects([table objectAtRow:0 column:0], @255);
}

- (void)testSelectStringLiteral {
	[self requireServer];
	MADDataTable *table = [self query:@"SELECT 'hello' AS greeting"];

	XCTAssertEqualObjects([table objectAtRow:0 column:0], @"hello");
}

// A literal NULL has no declared type at all, so it takes a different path from a
// typed column that happens to hold NULL -- see -testSelectNullColumnValueYieldsNSNull.
- (void)testSelectNullLiteralYieldsNSNull {
	[self requireServer];
	MADDataTable *table = [self query:@"SELECT NULL AS n"];

	XCTAssertEqual([table numberOfColumns], 1u);
	XCTAssertEqualObjects([table objectAtRow:0 column:0], [NSNull null]);
}

- (void)testSelectMultipleColumns {
	[self requireServer];
	// The float literal is cast explicitly: a bare "3.5" is DECIMAL(2,1) in T-SQL, not
	// FLOAT, and would take the decimal path exercised further down.
	MADDataTable *table = [self query:
		@"SELECT 1 AS a, 'two' AS b, CAST(3.5 AS FLOAT) AS c"];

	XCTAssertEqual([table numberOfColumns], 3u);
	XCTAssertEqualObjects([table objectAtRow:0 column:0], @1);
	XCTAssertEqualObjects([table objectAtRow:0 column:1], @"two");
	XCTAssertEqualObjects([table objectAtRow:0 column:2], @3.5);
}

- (void)testSelectMultipleRows {
	[self requireServer];
	MADDataTable *table = [self query:
		@"SELECT n FROM (VALUES (1),(2),(3),(4),(5)) AS v(n) ORDER BY n"];

	XCTAssertEqual([table numberOfRows], 5u);
	XCTAssertEqualObjects([table objectAtRow:0 column:0], @1);
	XCTAssertEqualObjects([table objectAtRow:4 column:0], @5);
}

- (void)testSelectNegativeNumbers {
	[self requireServer];
	MADDataTable *table = [self query:
		@"SELECT -1 AS i, CAST(-2.5 AS FLOAT) AS f, -300 AS s"];

	XCTAssertEqualObjects([table objectAtRow:0 column:0], @-1);
	XCTAssertEqualObjects([table objectAtRow:0 column:1], @-2.5);
	XCTAssertEqualObjects([table objectAtRow:0 column:2], @-300);
}

// SQL Server pads a CHAR column out to its declared width -- it reports DATALENGTH 5
// and LEN 2 for this expression -- but the trailing blanks do not reach the data table,
// because the column is bound as a NUL-terminated string. Pinned as the behaviour a
// report actually sees.
- (void)testSelectCharTrailingBlanksAreNotPreserved {
	[self requireServer];
	MADDataTable *table = [self query:@"SELECT CAST('ab' AS CHAR(5)) AS c"];

	XCTAssertEqualObjects([table objectAtRow:0 column:0], @"ab");
}

#pragma mark - DECIMAL / NUMERIC conversion

// DECIMAL and NUMERIC values survive the round trip with their sign and scale intact.
//
// The SYBNUMERIC case in -runSQL: used to derive a "separator" by trimming decimal
// digits off both ends of the value string -- which for "3.5" leaves ".", for "-2.5"
// leaves "-2." and for "1.00" leaves "." -- and then assigned the working copy of the
// string only when that bogus separator differed from the locale separator. Whenever no
// replacement was wanted the working copy stayed nil, and -initWithString: on nil
// yields notANumber, so the value was simply lost. The negative case was worse: the
// derived separator "-2." occurs inside the string being rewritten, so "-2.5" became
// ".5" and was reported as 0.5 -- a plausible number that was silently wrong.
- (void)testSelectDecimalReturnedValues {
	[self requireServer];
	MADDataTable *table = [self query:
		@"SELECT CAST(3.5 AS DECIMAL(2,1)) AS pos, CAST(1 AS DECIMAL(10,2)) AS whole, "
		 "CAST(123.456 AS DECIMAL(10,3)) AS frac"];

	XCTAssertEqual([table numberOfColumns], 3u);
	XCTAssertEqualObjects([table objectAtRow:0 column:0], [NSDecimalNumber decimalNumberWithString:@"3.5"]);
	XCTAssertEqualObjects([table objectAtRow:0 column:1], [NSDecimalNumber decimalNumberWithString:@"1.00"]);
	XCTAssertEqualObjects([table objectAtRow:0 column:2], [NSDecimalNumber decimalNumberWithString:@"123.456"]);
}

// The sign-bearing case the old separator search corrupted.
- (void)testSelectNegativeDecimalKeepsItsSign {
	[self requireServer];
	MADDataTable *table = [self query:@"SELECT CAST(-2.5 AS DECIMAL(4,1)) AS neg"];

	XCTAssertEqualObjects([table objectAtRow:0 column:0], [NSDecimalNumber decimalNumberWithString:@"-2.5"]);
}

#pragma mark - Column metadata

// The column type reported by the server is normalised before it reaches
// +dataTypeForNativeType:. SYBDECIMAL is rewritten to SYBNUMERIC and SYBMONEY4 to
// SYBMONEY, which is why those two -- unmapped in the method itself, see the offline
// suite -- still classify correctly when a real query is run.
- (void)testSelectColumnMetadataForScalars {
	[self requireServer];
	MADDataTable *table = [self query:
		@"SELECT CAST(1 AS INT) AS i, CAST('x' AS VARCHAR(4)) AS v, "
		 "CAST(1.25 AS FLOAT) AS f, CAST(123.45 AS DECIMAL(10,2)) AS d, "
		 "CAST(12.34 AS MONEY) AS m"];

	NSArray<NSString *> *keys = [table columnKeys];
	XCTAssertEqual(keys.count, 5u);

	XCTAssertEqual(table.columns[keys[0]].type, MADDataTypeInteger);
	XCTAssertEqual(table.columns[keys[1]].type, MADDataTypeString);
	XCTAssertEqual(table.columns[keys[2]].type, MADDataTypeFloat);
	// DECIMAL arrives as SYBDECIMAL, is rewritten to SYBNUMERIC, and so maps to Decimal.
	XCTAssertEqual(table.columns[keys[3]].type, MADDataTypeDecimal);
	XCTAssertEqual(table.columns[keys[3]].dataPercision, 2,
				   @"the result metadata carries the declared scale through dbcoltypeinfo()");
	// MONEY arrives as SYBMONEY, which is mapped directly. SMALLMONEY is the one that
	// arrives as SYBMONEY4 and needs the rewrite; see the test below.
	XCTAssertEqual(table.columns[keys[4]].type, MADDataTypeFloat);
}

- (void)testSelectSmallMoneyIsRewrittenToMoney {
	[self requireServer];
	MADDataTable *table = [self query:@"SELECT CAST(12.34 AS SMALLMONEY) AS sm"];

	NSString *key = [table columnKeys][0];
	// SYBMONEY4 would map to MADDataTypeString if it were not rewritten first.
	XCTAssertEqual(table.columns[key].type, MADDataTypeFloat);
	XCTAssertEqualObjects([table objectAtRow:0 column:0], @12.34);
}

// Reads a returned value back out as UTC calendar components, so the assertions below
// can name what went into the query rather than an instant that shifts with the
// runner's time zone. The driver builds its dates in GMT, so the reading is in GMT too.
static NSDateComponents *MADUTCComponents(NSDate *date) {
	NSCalendar *calendar = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
	calendar.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
	return [calendar components:(NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay |
								 NSCalendarUnitHour | NSCalendarUnitMinute | NSCalendarUnitSecond)
					   fromDate:date];
}

// The post-2005 date/time types map to the date/time cases of MADDataType instead of
// falling through to the String default, and now carry their values: the row conversion
// hands the raw column buffer to dbanydatecrack(), which is told the column's own type
// code and does the layout work itself. Nothing is bound for these types; freetds keeps
// each value in the row buffer in a layout only the type code explains.
- (void)testSelectModernDateTimeTypes {
	[self requireServer];
	MADDataTable *table = [self query:
		@"SELECT CAST('2020-01-15' AS DATE) AS d, "
		 "CAST('13:45:00' AS TIME) AS t, "
		 "CAST('2020-12-31T13:45:00' AS DATETIME2) AS dt2, "
		 "CAST('2020-01-15T13:45:00+00:00' AS DATETIMEOFFSET) AS dto"];

	NSArray<NSString *> *keys = [table columnKeys];
	XCTAssertEqual(keys.count, 4u);
	XCTAssertEqual(table.columns[keys[0]].type, MADDataTypeDate);
	XCTAssertEqual(table.columns[keys[1]].type, MADDataTypeTime);
	XCTAssertEqual(table.columns[keys[2]].type, MADDataTypeDateTime);
	XCTAssertEqual(table.columns[keys[3]].type, MADDataTypeDateTime);

	XCTAssertEqual([table numberOfRows], 1u);

	NSDate *date = [table objectAtRow:0 column:0];
	XCTAssertTrue([date isKindOfClass:[NSDate class]], @"DATE came back as %@", date);
	NSDateComponents *dateParts = MADUTCComponents(date);
	XCTAssertEqual(dateParts.year, 2020);
	XCTAssertEqual(dateParts.month, 1);
	XCTAssertEqual(dateParts.day, 15);

	// A bare TIME has no day of its own, so freetds cracks it onto its epoch day,
	// 1900-01-01. Only the clock is meaningful here.
	NSDate *time = [table objectAtRow:0 column:1];
	XCTAssertTrue([time isKindOfClass:[NSDate class]], @"TIME came back as %@", time);
	NSDateComponents *timeParts = MADUTCComponents(time);
	XCTAssertEqual(timeParts.hour, 13);
	XCTAssertEqual(timeParts.minute, 45);
	XCTAssertEqual(timeParts.second, 0);

	// December, not January: a month that is already its own successor catches an
	// unwanted +1 that a January value would hide.
	NSDate *dateTime2 = [table objectAtRow:0 column:2];
	XCTAssertTrue([dateTime2 isKindOfClass:[NSDate class]], @"DATETIME2 came back as %@", dateTime2);
	NSDateComponents *dateTime2Parts = MADUTCComponents(dateTime2);
	XCTAssertEqual(dateTime2Parts.year, 2020);
	XCTAssertEqual(dateTime2Parts.month, 12);
	XCTAssertEqual(dateTime2Parts.day, 31);
	XCTAssertEqual(dateTime2Parts.hour, 13);
	XCTAssertEqual(dateTime2Parts.minute, 45);

	// The offset is zero here, so this pins the value without committing to how a
	// non-zero offset is folded.
	NSDate *offset = [table objectAtRow:0 column:3];
	XCTAssertTrue([offset isKindOfClass:[NSDate class]], @"DATETIMEOFFSET came back as %@", offset);
	NSDateComponents *offsetParts = MADUTCComponents(offset);
	XCTAssertEqual(offsetParts.year, 2020);
	XCTAssertEqual(offsetParts.month, 1);
	XCTAssertEqual(offsetParts.day, 15);
	XCTAssertEqual(offsetParts.hour, 13);
	XCTAssertEqual(offsetParts.minute, 45);
}

// The classic DATETIME and DATETIMN types go through dbdatecrack, not dbanydatecrack,
// but both land in the same freetds record and so share its month convention.
- (void)testSelectClassicDateTimeKeepsItsMonth {
	[self requireServer];
	MADDataTable *table = [self query:
		@"SELECT CAST('2020-01-15T13:45:00' AS DATETIME) AS dt, "
		 "CAST('2020-12-15T13:45:00' AS DATETIME) AS dt2"];

	XCTAssertEqual([table numberOfRows], 1u);

	NSDate *january = [table objectAtRow:0 column:0];
	XCTAssertTrue([january isKindOfClass:[NSDate class]], @"DATETIME came back as %@", january);
	NSDateComponents *januaryParts = MADUTCComponents(january);
	XCTAssertEqual(januaryParts.year, 2020);
	XCTAssertEqual(januaryParts.month, 1);
	XCTAssertEqual(januaryParts.day, 15);

	NSDate *december = [table objectAtRow:0 column:1];
	XCTAssertTrue([december isKindOfClass:[NSDate class]], @"DATETIME came back as %@", december);
	NSDateComponents *decemberParts = MADUTCComponents(december);
	XCTAssertEqual(decemberParts.year, 2020);
	XCTAssertEqual(decemberParts.month, 12);
	XCTAssertEqual(decemberParts.day, 15);
}

// SMALLDATETIME (SYBDATETIME4) counts its days from 1900-01-01, so day 0 is
// 1900-01-01, not 1899-12-31.  The leap day also catches a base-date slip.
- (void)testSelectSmallDateTimeKeepsItsDay {
	[self requireServer];
	MADDataTable *table = [self query:
		@"SELECT CAST('2020-02-29T12:34:00' AS SMALLDATETIME) AS sdt"];

	XCTAssertEqual([table numberOfRows], 1u);

	NSDate *date = [table objectAtRow:0 column:0];
	XCTAssertTrue([date isKindOfClass:[NSDate class]], @"SMALLDATETIME came back as %@", date);
	NSDateComponents *parts = MADUTCComponents(date);
	XCTAssertEqual(parts.year, 2020);
	XCTAssertEqual(parts.month, 2);
	XCTAssertEqual(parts.day, 29);
	// The time-of-day is a separate convention: this path builds its components
	// without the server's timezone, so the hour shifts with the runner.  The
	// epoch assertion above is the defect this test was added for.
}

// A NULL of any of these types must still read back as [NSNull null] rather than being
// cracked out of a zero-length buffer.
- (void)testSelectModernDateTimeTypesNull {
	[self requireServer];
	MADDataTable *table = [self query:
		@"SELECT CAST(NULL AS DATE) AS d, "
		 "CAST(NULL AS TIME) AS t, "
		 "CAST(NULL AS DATETIME2) AS dt2"];

	XCTAssertEqual([table numberOfRows], 1u);
	XCTAssertEqualObjects([table objectAtRow:0 column:0], [NSNull null]);
	XCTAssertEqualObjects([table objectAtRow:0 column:1], [NSNull null]);
	XCTAssertEqualObjects([table objectAtRow:0 column:2], [NSNull null]);
}

#pragma mark - Type conversion round trip

// One query that exercises every type code the framework binds. Values are chosen so
// each conversion is distinguishable from the others.
- (void)testTypeConversionRoundTrip {
	[self requireServer];
	MADDataTable *table = [self query:
		@"SELECT CAST(1 AS BIT) AS b, CAST(300 AS SMALLINT) AS s, "
		 "CAST(70000 AS INT) AS i, CAST(5000000000 AS BIGINT) AS bi, "
		 "CAST(1.5 AS REAL) AS r, CAST(1.25 AS FLOAT) AS f, "
		 "CAST(123.456 AS DECIMAL(10,3)) AS d, CAST(12.34 AS MONEY) AS m, "
		 "CAST('abc' AS VARCHAR(10)) AS vc, CAST('def' AS NVARCHAR(10)) AS nvc, "
		 "CAST('2020-01-15T13:45:00' AS DATETIME) AS dt"];

	XCTAssertEqual([table numberOfRows], 1u);
	XCTAssertEqual([table numberOfColumns], 11u);
	XCTAssertEqualObjects([table objectAtRow:0 column:0],  @1);
	XCTAssertEqualObjects([table objectAtRow:0 column:1],  @300);
	XCTAssertEqualObjects([table objectAtRow:0 column:2],  @70000);
	XCTAssertEqualObjects([table objectAtRow:0 column:3],  @5000000000);
	XCTAssertEqualObjects([table objectAtRow:0 column:4],  @1.5);
	XCTAssertEqualObjects([table objectAtRow:0 column:5],  @1.25);
	XCTAssertEqualObjects([table objectAtRow:0 column:6],  [NSDecimalNumber decimalNumberWithString:@"123.456"]);
	XCTAssertEqualObjects([table objectAtRow:0 column:7],  @12.34);
	XCTAssertEqualObjects([table objectAtRow:0 column:8],  @"abc");
	XCTAssertEqualObjects([table objectAtRow:0 column:9],  @"def");
}

/// A FLOAT column carries an 8-byte value, and the fetch path must not narrow it
/// to float on the way into the NSNumber.  0.1 has no exact float representation,
/// so a narrowing round-trip would land on 0.10000000149011612 instead.
///
/// Scope note: this exercises the SYBFLT8 case.  The SYBREAL and SYBFLTN cases
/// cannot be told apart by any value -- a 4-byte REAL is float-exact by definition,
/// and SQL Server sends FLOAT as FLT8 -- so this test guards the 8-byte path rather
/// than discriminating those two cases.
- (void)testSelectFloatKeepsDoublePrecision {
	[self requireServer];
	MADDataTable *table = [self query:@"SELECT CAST(0.1 AS FLOAT) AS f"];

	NSNumber *value = [table objectAtRow:0 column:0];
	XCTAssertEqualWithAccuracy([value doubleValue], 0.1, 1e-15);
	XCTAssertGreaterThan(fabs([value doubleValue] - (double)(float)0.1), 1e-12,
						 @"the FLOAT value was narrowed to float precision");
}

#pragma mark - Real table data

- (void)testSelectKnownCustomerRow {
	[self requireServer];
	MADDataTable *table = [self query:
		@"SELECT TOP 5 CustomerID, FirstName, LastName "
		 "FROM SalesLT.Customer ORDER BY CustomerID"];

	XCTAssertEqual([table numberOfRows], 5u);
	XCTAssertEqual([table numberOfColumns], 3u);
	XCTAssertEqualObjects([table objectAtRow:0 column:0], @1);
	XCTAssertEqualObjects([table objectAtRow:0 column:1], @"Orlando");
	XCTAssertEqualObjects([table objectAtRow:0 column:2], @"Gee");
}

- (void)testSelectCountMatchesKnownRowCount {
	[self requireServer];
	MADDataTable *table = [self query:
		@"SELECT COUNT(*) AS total FROM SalesLT.Customer"];

	XCTAssertEqual([table numberOfRows], 1u);
	// COUNT(*) is BIGINT -> SYBINT8.
	XCTAssertEqualObjects([table objectAtRow:0 column:0], @847);
}

// A NULL in a real column takes the is_null path rather than the untyped-literal path,
// because the column still has a declared type and a bind buffer. CustomerID 2 is one
// of the seeded rows whose MiddleName really is NULL; CustomerID 1 is "N.".
- (void)testSelectNullColumnValueYieldsNSNull {
	[self requireServer];
	MADDataTable *table = [self query:
		@"SELECT MiddleName FROM SalesLT.Customer WHERE CustomerID = 2"];

	XCTAssertEqual([table numberOfRows], 1u);
	XCTAssertEqualObjects([table objectAtRow:0 column:0], [NSNull null]);
}

#pragma mark - Statements with no result set

// A statement that returns no rows has to come back without hanging and without
// inventing columns. SET NOCOUNT ON is used because it produces no result set and,
// unlike DDL, leaves nothing behind on the server.
- (void)testStatementWithNoResultSetReturnsEmptyTable {
	[self requireServer];
	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	BOOL success = [self execute:@"SET NOCOUNT ON" into:table];

	XCTAssertTrue(success);
	XCTAssertEqual([table numberOfColumns], 0u);
	XCTAssertEqual([table numberOfRows], 0u);
}

// DML is proven against a real table rather than a #temp table, because a #temp table
// is scoped to a single connection and each statement here needs its own.
- (void)testInsertUpdateDeleteRoundTrip {
	[self requireServer];
	NSString *table = @"dbo.mad_tds_dml_probe";

	// Self-healing: clears anything an earlier aborted run left behind.
	[self execute:[NSString stringWithFormat:
		@"IF OBJECT_ID('%@') IS NOT NULL DROP TABLE %@", table, table]];
	[self execute:[NSString stringWithFormat:
		@"CREATE TABLE %@ (id INT NOT NULL PRIMARY KEY, label NVARCHAR(20))", table]];

	// INSERT ... SELECT is used so the statement has no row-returning clause; the write
	// is verified by reading it back below.
	[self execute:[NSString stringWithFormat:
		@"INSERT INTO %@ (id, label) SELECT 1, 'alpha' UNION ALL SELECT 2, 'beta'", table]];

	MADDataTable *rows = [self query:[NSString stringWithFormat:
		@"SELECT id, label FROM %@ ORDER BY id", table]];
	XCTAssertEqual([rows numberOfRows], 2u);
	XCTAssertEqualObjects([rows objectAtRow:0 column:0], @1);
	XCTAssertEqualObjects([rows objectAtRow:0 column:1], @"alpha");
	XCTAssertEqualObjects([rows objectAtRow:1 column:0], @2);
	XCTAssertEqualObjects([rows objectAtRow:1 column:1], @"beta");

	[self execute:[NSString stringWithFormat:
		@"UPDATE %@ SET label = 'gamma' WHERE id = 1", table]];
	[self execute:[NSString stringWithFormat:
		@"DELETE FROM %@ WHERE id = 2", table]];

	rows = [self query:[NSString stringWithFormat:
		@"SELECT id, label FROM %@ ORDER BY id", table]];
	XCTAssertEqual([rows numberOfRows], 1u);
	XCTAssertEqualObjects([rows objectAtRow:0 column:0], @1);
	XCTAssertEqualObjects([rows objectAtRow:0 column:1], @"gamma");

	[self execute:[NSString stringWithFormat:@"DROP TABLE %@", table]];
}

// A failing statement returns NO, yields no columns, and reports why.
- (void)testFailingStatementReturnsNo {
	[self requireServer];
	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	BOOL success = [self execute:@"SELECT * FROM mad_no_such_table_xyz" into:table error:&error];

	XCTAssertFalse(success);
	XCTAssertEqual([table numberOfColumns], 0u);
	XCTAssertEqual([table numberOfRows], 0u);
	XCTAssertNotNil(error, @"The SQL Server failure must reach the caller");
	XCTAssertEqualObjects(error.domain, @"MTDatabaseTds");
}

#pragma mark - Schema discovery

- (void)testGetTablesFindsShippedTables {
	[self requireServer];
	MADDatabaseSQLServer *db = [[MADDatabaseSQLServer alloc] init];

	NSError *error = nil;
	NSArray<MADDatabaseTable *> *tables = [db getTablesFromConnection:[self openProcess]
															   error:&error];

	XCTAssertNil(error);
	XCTAssertGreaterThan(tables.count, 0u);

	NSMutableArray<NSString *> *names = [NSMutableArray array];
	for (MADDatabaseTable *table in tables) { [names addObject:table.name]; }

	// The query qualifies each name with its schema.
	XCTAssertTrue([names containsObject:@"SalesLT.Customer"], @"Got: %@", names);
	XCTAssertTrue([names containsObject:@"SalesLT.Product"], @"Got: %@", names);
}

// This test is also a regression guard. -getTables: used to bridge-cast the result of
// -connectWithConnection:credentals:connectionError: straight to a DBPROCESS *, but that
// method returns a MADDatabaseProcessSQLServer wrapping the DBPROCESS. Handing the
// wrapper to dbcmd() realloc'd at an offset inside the object instead of the command
// buffer, so every call aborted the process:
//
//     tds_realloc -> dbcmd -> __-[MADDatabaseSQLServer getTables:]_block_invoke_2
//
// The connection also has to come from a delegate, because -getTables: passes a nil
// credential and the base class then asks its delegate for them.
- (void)testGetTablesIsAsyncAndReportsSuccess {
	[self requireServer];
	MADDatabaseSQLServer *db = [[MADDatabaseSQLServer alloc] init];
	db.databaseConnection = [[self class] testConnection];

	NSDictionary<NSString *, NSString *> *settings = [[self class] testSettings];
	MADTdsCredentialStub *stub = [[MADTdsCredentialStub alloc] init];
	stub.username = settings[@"user"];
	stub.password = settings[@"password"];
	db.delegate = stub;

	XCTestExpectation *expectation = [self expectationWithDescription:@"getTables"];
	__block BOOL sawSuccess = NO;
	__block NSError *sawError = nil;
	__block NSArray *sawTables = nil;

	[db getTables:^(BOOL success, NSError *error, NSArray<MADDatabaseTable *> *tables) {
		sawSuccess = success;
		sawError = error;
		sawTables = tables;
		[expectation fulfill];
	}];

	[self waitForExpectationsWithTimeout:30.0 handler:nil];

	XCTAssertNil(sawError);
	XCTAssertTrue(sawSuccess);
	XCTAssertGreaterThan(sawTables.count, 0u);
}

// -fieldsForTable:connection:error: reads sys.columns.system_type_id -- SQL Server's
// own internal type id -- and passes it to +dataTypeForNativeType:, which expects a
// sybdb type code. The two numbering schemes overlap for the common types (int is 56
// in both, for instance) but diverge for others, so the mapping is right by
// coincidence where it is right at all.
- (void)testFieldsForTableMapsCommonTypes {
	[self requireServer];
	MADDatabaseSQLServer *db = [[MADDatabaseSQLServer alloc] init];

	NSError *error = nil;
	NSArray<MADDatabaseField *> *fields = [db fieldsForTable:@"SalesLT.Product"
												  connection:[self openProcess]
													   error:&error];

	XCTAssertNil(error);
	NSMutableDictionary<NSString *, MADDatabaseField *> *byName = [NSMutableDictionary dictionary];
	for (MADDatabaseField *field in fields) { byName[field.name] = field; }

	XCTAssertNotNil(byName[@"ProductID"]);
	XCTAssertEqual(byName[@"ProductID"].fieldType, MADDataTypeInteger);

	XCTAssertNotNil(byName[@"Name"]);
	XCTAssertEqual(byName[@"Name"].fieldType, MADDataTypeString);

	XCTAssertNotNil(byName[@"ListPrice"]);
	XCTAssertEqual(byName[@"ListPrice"].fieldType, MADDataTypeFloat);

	XCTAssertNotNil(byName[@"SellStartDate"]);
	XCTAssertEqual(byName[@"SellStartDate"].fieldType, MADDataTypeDateTime);
}

// system_type_id for DECIMAL is 106 and for VARBINARY is 165. 106 is SYBDECIMAL in
// sybdb, which had no case, and 165 is not a sybdb code at all, so both used to fall to
// the default branch and were reported as strings. -fieldsForTable: now maps
// system_type_id through its own table (+dataTypeForSystemTypeId:) instead.
- (void)testFieldsForTableMapsDecimalAndBinary {
	[self requireServer];
	MADDatabaseSQLServer *db = [[MADDatabaseSQLServer alloc] init];

	NSError *error = nil;
	NSArray<MADDatabaseField *> *fields = [db fieldsForTable:@"SalesLT.Product"
												  connection:[self openProcess]
													   error:&error];
	XCTAssertNil(error);

	NSMutableDictionary<NSString *, MADDatabaseField *> *byName = [NSMutableDictionary dictionary];
	for (MADDatabaseField *field in fields) { byName[field.name] = field; }

	XCTAssertNotNil(byName[@"Weight"], @"Expected a Weight column on SalesLT.Product");
	XCTAssertEqual(byName[@"Weight"].fieldType, MADDataTypeDecimal);
	XCTAssertEqual(byName[@"Weight"].decimals, 2);
	XCTAssertEqual(byName[@"Weight"].width, 8, @"a DECIMAL(8,2) reports its declared precision, not its 5-byte storage width");

	XCTAssertNotNil(byName[@"ThumbNailPhoto"], @"Expected a ThumbNailPhoto column");
	XCTAssertEqual(byName[@"ThumbNailPhoto"].fieldType, MADDataTypeBlob);
}

#pragma mark - Exact DECIMAL and cancellation

- (void)testSelectPreservesExactDecimalValues {
	[self requireServer];
	NSString *wide = @"12345678901234567890123456789012345678";
	NSString *fraction = @"0.12345678901234567890123456789012345678";
	NSString *sql = [NSString stringWithFormat:
		@"SELECT CAST('1158.38' AS DECIMAL(10,2)) AS amount, "
		 "CAST('-1158.38' AS DECIMAL(10,2)) AS negative, "
		 "CAST('-0.00' AS DECIMAL(10,2)) AS zero, "
		 "CAST('%@' AS DECIMAL(38,0)) AS wide, "
		 "CAST('%@' AS DECIMAL(38,38)) AS fraction",
		wide, fraction];
	MADDataTable *table = [self query:sql];
	XCTAssertEqual([table numberOfRows], 1u, @"query failed or returned no row");
	XCTAssertEqual([table numberOfColumns], 5u);
	if ([table numberOfColumns] != 5u) return;

	NSArray<NSString *> *expected = @[@"1158.38", @"-1158.38", @"0", wide, fraction];
	NSArray<NSNumber *> *expectedScales = @[@2, @2, @2, @0, @38];
	for (NSUInteger col = 0; col < expected.count; col++) {
		id value = [table objectAtRow:0 column:col];
		XCTAssertTrue([value isKindOfClass:[NSDecimalNumber class]], @"column %lu: %@", (unsigned long)col, [value class]);
		XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)value stringValue]), expected[col], @"column %lu", (unsigned long)col);
		MADDataColumn *column = table.columns[table.columnKeys[col]];
		XCTAssertEqual(column.dataPercision, expectedScales[col].intValue, @"column %lu keeps its declared scale", (unsigned long)col);
	}
}

- (void)testQueryCancellationInterruptsInFlightQueryAndFreshConnectionWorks {
	[self requireServer];
	MADDatabaseSQLServer *db = [[MADDatabaseSQLServer alloc] init];
	MADDatabaseConnectionSQLServer *connection = [[self class] testConnection];
	db.databaseConnection = connection;
	NSDictionary<NSString *, NSString *> *settings = [[self class] testSettings];
	MADCredential *credential = [[MADCredential alloc] initWithUsername:settings[@"user"]
															andPassword:settings[@"password"]];
	id process = [db connectWithConnection:connection credentals:credential connectionError:NULL];
	XCTAssertNotNil(process);
	if (process == nil) return;

	NSLock *state = [[NSLock alloc] init];
	__block BOOL cancelRequested = NO;
	__block NSUInteger calls = 0;
	__block BOOL signalledInFlight = NO;
	dispatch_semaphore_t inFlight = dispatch_semaphore_create(0);
	[db setQueryCancellationCheck:^BOOL {
		[state lock];
		calls++;
		BOOL signalNow = (calls == 2 && !signalledInFlight);
		if (signalNow) signalledInFlight = YES;
		BOOL result = cancelRequested;
		[state unlock];
		if (signalNow) dispatch_semaphore_signal(inFlight);
		return result;
	}];

	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	__block BOOL queryOK = YES;
	__block NSError *queryError = nil;
	dispatch_semaphore_t done = dispatch_semaphore_create(0);
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		queryOK = [db runSQL:@"WAITFOR DELAY '00:00:05'; SELECT 1 AS a"
				  onDataTable:table
					fieldKeys:nil
					  process:process
						error:&queryError];
		dispatch_semaphore_signal(done);
	});

	long sawInFlight = dispatch_semaphore_wait(inFlight, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)));
	XCTAssertEqual(sawInFlight, 0L, @"the FreeTDS interrupt check should run while the query is in flight");

	[state lock];
	cancelRequested = YES;
	[state unlock];
	NSDate *cancelStart = [NSDate date];
	long waitResult = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC)));
	NSTimeInterval elapsed = -[cancelStart timeIntervalSinceNow];
	XCTAssertEqual(waitResult, 0L, @"the cancelled query should return before the timeout");
	XCTAssertLessThan(elapsed, 4.0, @"cancellation should interrupt WAITFOR before its five seconds");
	XCTAssertFalse(queryOK);
	XCTAssertNotNil(queryError);
	XCTAssertEqualObjects(queryError.domain, @"MTDatabaseTds");
	XCTAssertEqual(queryError.code, 87635);

	[state lock];
	NSUInteger callsAtReturn = calls;
	[state unlock];
	[NSThread sleepForTimeInterval:0.15];
	[state lock];
	XCTAssertEqual(calls, callsAtReturn, @"the interrupt callbacks must stop before the query returns");
	[state unlock];

	[state lock];
	cancelRequested = NO;
	[state unlock];
	id nextProcess = [db connectWithConnection:connection credentals:credential connectionError:NULL];
	XCTAssertNotNil(nextProcess);
	if (nextProcess != nil) {
		MADDataTable *after = [[MADDataTableVirtual alloc] initWithId:2];
		NSError *afterError = nil;
		BOOL afterOK = [db runSQL:@"SELECT 42 AS answer" onDataTable:after fieldKeys:nil
						  process:nextProcess error:&afterError];
		XCTAssertTrue(afterOK, @"a later statement on a fresh process must succeed: %@", afterError);
		XCTAssertNil(afterError);
		XCTAssertEqualObjects([after objectAtRow:0 column:0], @42);
	}
	[db setQueryCancellationCheck:nil];
}

- (void)testQueryCancellationBeforeStartFailsWithoutRunningTheStatement {
	[self requireServer];
	MADDatabaseSQLServer *db = [[MADDatabaseSQLServer alloc] init];
	MADDatabaseConnectionSQLServer *connection = [[self class] testConnection];
	db.databaseConnection = connection;
	NSDictionary<NSString *, NSString *> *settings = [[self class] testSettings];
	MADCredential *credential = [[MADCredential alloc] initWithUsername:settings[@"user"]
															andPassword:settings[@"password"]];
	[db setQueryCancellationCheck:^BOOL { return YES; }];
	id process = [db connectWithConnection:connection credentals:credential connectionError:NULL];
	XCTAssertNotNil(process);
	if (process == nil) return;

	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	NSDate *start = [NSDate date];
	BOOL ok = [db runSQL:@"WAITFOR DELAY '00:00:05'; SELECT 1 AS a"
			 onDataTable:table fieldKeys:nil process:process error:&error];
	NSTimeInterval elapsed = -[start timeIntervalSinceNow];
	XCTAssertFalse(ok);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, @"MTDatabaseTds");
	XCTAssertEqual(error.code, 87635);
	XCTAssertLessThan(elapsed, 1.0);
	XCTAssertEqual([table numberOfRows], 0u);

	[db setQueryCancellationCheck:nil];
	XCTAssertEqualObjects([[self query:@"SELECT 42 AS answer"] objectAtRow:0 column:0], @42);
}


#pragma mark - Bound parameters

- (BOOL)executeSQL:(NSString *)sql
		parameters:(NSArray<MADDatabaseParameter *> *)parameters
		 fieldKeys:(NSArray *)fieldKeys
			  into:(MADDataTable *)table
			 error:(NSError * __autoreleasing *)error {
	MADDatabaseSQLServer *db = [[MADDatabaseSQLServer alloc] init];
	MADDatabaseConnectionSQLServer *connection = [[self class] testConnection];
	db.databaseConnection = connection;
	NSDictionary<NSString *, NSString *> *settings = [[self class] testSettings];
	MADCredential *credential = [[MADCredential alloc] initWithUsername:settings[@"user"]
															andPassword:settings[@"password"]];
	id process = [db connectWithConnection:connection credentals:credential connectionError:NULL];
	XCTAssertNotNil(process, @"Expected to connect to %@", settings[@"host"]);
	return [db executeSQL:sql withParameters:parameters fieldKeys:fieldKeys
			 onConnection:process intoResultTable:table withError:error];
}

- (void)testExecuteSQLWithParametersBindsTypedValues {
	[self requireServer];
	NSString *text = @"O'Brien \\ Ünïcode 日本語";
	NSArray<MADDatabaseParameter *> *parameters = @[
		[MADDatabaseParameter integerParameterWithValue: LLONG_MIN],
		[MADDatabaseParameter decimalParameterWithValue: @"12345678901234.123456789012345678"
											  precision: 38 scale: 18],
		[MADDatabaseParameter textParameterWithValue: text],
		[MADDatabaseParameter booleanParameterWithValue: YES],
		[MADDatabaseParameter dateParameterWithValue: @"2026-02-28"],
		[MADDatabaseParameter timeParameterWithValue: @"23:59:59.125"],
		[MADDatabaseParameter timestampParameterWithValue: @"2026-02-28T23:59:59.125"],
		[MADDatabaseParameter timestamptzParameterWithValue: @"2026-02-28T23:59:59+05:30"],
		[MADDatabaseParameter nullParameterWithKind: MADDatabaseParameterKindText precision: 0 scale: 0],
		[MADDatabaseParameter textParameterWithValue: text],
	];
	NSArray<NSString *> *keys = @[@"i", @"d", @"t", @"b", @"day", @"at", @"ts", @"tz", @"nullv", @"t2"];
	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	BOOL ok = [self executeSQL:
		@"SELECT @p1 AS i, @p2 AS d, @p3 AS t, @p4 AS b, @p5 AS day, @p6 AS at, "
		 "@p7 AS ts, @p8 AS tz, @p9 AS nullv, @p10 AS t2"
					parameters: parameters
					 fieldKeys: keys
						  into: table
						 error: &error];
	XCTAssertTrue(ok, @"parameterized select failed: %@", error);
	XCTAssertNil(error);
	XCTAssertEqual([table numberOfRows], 1u);
	XCTAssertEqual([table numberOfColumns], keys.count);
	XCTAssertEqualObjects([table objectAtRow:0 column:0], @(LLONG_MIN));
	id decimal = [table objectAtRow:0 column:1];
	XCTAssertTrue([decimal isKindOfClass: [NSDecimalNumber class]], @"decimal gave %@", [decimal class]);
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)decimal stringValue]),
						  @"12345678901234.123456789012345678");
	XCTAssertEqualObjects([table objectAtRow:0 column:2], text);
	XCTAssertEqualObjects([table objectAtRow:0 column:3], @1);
	XCTAssertEqualObjects([table objectAtRow:0 column:4], @"2026-02-28");
	XCTAssertEqualObjects([table objectAtRow:0 column:5], @"23:59:59.125");
	XCTAssertEqualObjects([table objectAtRow:0 column:6], @"2026-02-28T23:59:59.125");
	XCTAssertEqualObjects([table objectAtRow:0 column:7], @"2026-02-28T23:59:59+05:30");
	XCTAssertEqualObjects([table objectAtRow:0 column:8], [NSNull null]);
	XCTAssertEqualObjects([table objectAtRow:0 column:9], text);

	MADDataTable *compare = [[MADDataTableVirtual alloc] initWithId:2];
	NSArray<MADDatabaseParameter *> *compareParams = @[
		[MADDatabaseParameter decimalParameterWithValue: @"12345678901234.123456789012345678" precision: 38 scale: 18],
		[MADDatabaseParameter timestampParameterWithValue: @"2026-02-28T23:59:59.125"],
		[MADDatabaseParameter booleanParameterWithValue: YES],
		[MADDatabaseParameter dateParameterWithValue: @"2026-02-28"],
		[MADDatabaseParameter textParameterWithValue: text],
		[MADDatabaseParameter textParameterWithValue: text],
		[MADDatabaseParameter nullParameterWithKind: MADDatabaseParameterKindText precision: 0 scale: 0],
	];
	error = nil;
	BOOL compareOK = [self executeSQL:
		@"SELECT "
		 "CASE WHEN CAST('12345678901234.123456789012345678' AS DECIMAL(38,18)) = @p1 THEN 1 ELSE 0 END AS deq, "
		 "CASE WHEN CAST('2026-02-28T23:59:59.125' AS DATETIME2(7)) = @p2 THEN 1 ELSE 0 END AS tseq, "
		 "CASE WHEN CAST(1 AS BIT) = @p3 THEN 1 ELSE 0 END AS beq, "
		 "CASE WHEN CAST('2026-02-28' AS DATE) = @p4 THEN 1 ELSE 0 END AS dateq, "
		 "CASE WHEN @p5 = @p6 THEN 1 ELSE 0 END AS teq, "
		 "CASE WHEN @p7 IS NULL THEN 1 ELSE 0 END AS nq"
					parameters: compareParams
					 fieldKeys: @[@"deq", @"tseq", @"beq", @"dateq", @"teq", @"nq"]
						  into: compare
						 error: &error];
	XCTAssertTrue(compareOK, @"%@", error);
	XCTAssertEqualObjects([compare objectAtRow:0 column:0], @1);
	XCTAssertEqualObjects([compare objectAtRow:0 column:1], @1);
	XCTAssertEqualObjects([compare objectAtRow:0 column:2], @1);
	XCTAssertEqualObjects([compare objectAtRow:0 column:3], @1);
	XCTAssertEqualObjects([compare objectAtRow:0 column:4], @1);
	XCTAssertEqualObjects([compare objectAtRow:0 column:5], @1);
}

- (void)testExecuteSQLWithParametersInjectionErrorsAndFallbackBoundary {
	[self requireServer];
	NSString *injection = @"x'); SELECT 1; -- \\ Ünïcode";
	MADDataTable *literal = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	NSArray<MADDatabaseParameter *> *injectionParams = @[[MADDatabaseParameter textParameterWithValue: injection]];
	BOOL literalOK = [self executeSQL:@"SELECT @p1 AS v"
							parameters:injectionParams
							 fieldKeys:@[@"v"]
								  into:literal
								 error:&error];
	XCTAssertTrue(literalOK, @"%@", error);
	XCTAssertEqualObjects([literal objectAtRow:0 column:0], injection);

	MADDataTable *mismatch = [[MADDataTableVirtual alloc] initWithId:2];
	NSArray<MADDatabaseParameter *> *one = @[[MADDatabaseParameter integerParameterWithValue: 987654]];
	error = nil;
	BOOL mismatchOK = [self executeSQL:@"SELECT @p1 AS a, @p2 AS b"
							 parameters:one
							  fieldKeys:@[@"a", @"b"]
								   into:mismatch
								  error:&error];
	XCTAssertFalse(mismatchOK);
	XCTAssertNotNil(error);

	MADDataTable *nulTable = [[MADDataTableVirtual alloc] initWithId:3];
	NSArray<MADDatabaseParameter *> *nulParams = @[[MADDatabaseParameter textParameterWithValue: @"SECRETNUL\0tail"]];
	error = nil;
	BOOL nulOK = [self executeSQL:@"SELECT @p1 AS v"
						parameters:nulParams
						 fieldKeys:@[@"v"]
							  into:nulTable
							 error:&error];
	XCTAssertFalse(nulOK);
	XCTAssertNotNil(error);
	XCTAssertFalse([error.localizedDescription containsString: @"SECRETNUL"]);

	unichar lone = 0xD800;
	NSString *badText = [NSString stringWithCharacters: &lone length: 1];
	NSArray<MADDatabaseParameter *> *badParams = @[[MADDatabaseParameter textParameterWithValue: badText]];
	MADDataTable *utf8Table = [[MADDataTableVirtual alloc] initWithId:4];
	error = nil;
	BOOL utf8OK = [self executeSQL:@"SELECT @p1 AS v"
						 parameters:badParams
						  fieldKeys:@[@"v"]
							   into:utf8Table
							  error:&error];
	XCTAssertFalse(utf8OK);
	XCTAssertNotNil(error);

	NSError *emptyError = nil;
	MADDataTable *emptyTable = [[MADDataTableVirtual alloc] initWithId:5];
	NSArray<MADDatabaseParameter *> *emptyParams = @[[MADDatabaseParameter textParameterWithValue: @""]];
	BOOL emptyOK = [self executeSQL:@"SELECT @p1 AS v"
						  parameters:emptyParams
						   fieldKeys:@[@"v"]
								into:emptyTable
							   error:&emptyError];
	XCTAssertFalse(emptyOK);
	XCTAssertNotNil(emptyError);

	MADDatabaseSQLServer *db = [[MADDatabaseSQLServer alloc] init];
	MADDatabaseParameter *empty = [MADDatabaseParameter textParameterWithValue: @""];
	XCTAssertFalse([db canExecuteSQLWithBoundParameters:@"SELECT @p1 AS v" parameters:@[empty]]);
	NSArray<MADDatabaseParameter *> *intParams = @[[MADDatabaseParameter integerParameterWithValue: 1]];
	XCTAssertTrue([db canExecuteSQLWithBoundParameters:@"SELECT @p1 AS v" parameters:intParams]);
	NSMutableString *longSQL = [NSMutableString stringWithString:@"SELECT @p1 AS v /*"];
	while (longSQL.length < 4000) [longSQL appendString: @"aaaaaaaaaa"];
	[longSQL appendString: @"*/"];
	XCTAssertFalse([db canExecuteSQLWithBoundParameters: longSQL parameters:intParams]);
	MADDatabaseParameter *nullDecimal = [MADDatabaseParameter nullParameterWithKind: MADDatabaseParameterKindDecimal precision: 0 scale: 0];
	XCTAssertFalse([db canExecuteSQLWithBoundParameters:@"SELECT @p1 AS v" parameters:@[nullDecimal]]);
	NSMutableArray<MADDatabaseParameter *> *manyParams = [NSMutableArray array];
	for (NSUInteger i = 0; i < 260; i++) {
		[manyParams addObject: [MADDatabaseParameter integerParameterWithValue: (long long)i]];
	}
	XCTAssertFalse([db canExecuteSQLWithBoundParameters:@"SELECT 1" parameters:manyParams],
				   @"declaration text exceeding 3500 bytes must fall back to literals");

	MADDataTable *after = [[MADDataTableVirtual alloc] initWithId:6];
	NSArray<MADDatabaseParameter *> *answerParams = @[[MADDatabaseParameter integerParameterWithValue: 42]];
	error = nil;
	BOOL afterOK = [self executeSQL:@"SELECT @p1 AS answer"
						  parameters:answerParams
						   fieldKeys:@[@"answer"]
								into:after
							   error:&error];
	XCTAssertTrue(afterOK, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqualObjects([after objectAtRow:0 column:0], @42);
}

- (void)testExecuteSQLWithParametersCancellationStopsTheStatement {
	[self requireServer];
	MADDatabaseSQLServer *db = [[MADDatabaseSQLServer alloc] init];
	MADDatabaseConnectionSQLServer *connection = [[self class] testConnection];
	db.databaseConnection = connection;
	NSDictionary<NSString *, NSString *> *settings = [[self class] testSettings];
	MADCredential *credential = [[MADCredential alloc] initWithUsername:settings[@"user"]
															andPassword:settings[@"password"]];
	NSTimeInterval deadline = [NSDate timeIntervalSinceReferenceDate] + 0.2;
	[db setQueryCancellationCheck:^BOOL {
		return [NSDate timeIntervalSinceReferenceDate] > deadline;
	}];
	id process = [db connectWithConnection:connection credentals:credential connectionError:NULL];
	XCTAssertNotNil(process);
	if (process == nil) return;
	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSArray<MADDatabaseParameter *> *seven = @[[MADDatabaseParameter integerParameterWithValue: 7]];
	NSError *error = nil;
	NSDate *start = [NSDate date];
	BOOL ok = [db executeSQL:@"WAITFOR DELAY '00:00:05'; SELECT @p1 AS n"
			  withParameters:seven
				   fieldKeys:@[@"n"]
				onConnection:process
			 intoResultTable:table
				   withError:&error];
	NSTimeInterval elapsed = -[start timeIntervalSinceNow];
	XCTAssertFalse(ok);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, @"MTDatabaseTds");
	XCTAssertEqual(error.code, 87635);
	XCTAssertLessThan(elapsed, 4.0);
	[db setQueryCancellationCheck:nil];
	MADDataTable *after = [[MADDataTableVirtual alloc] initWithId:2];
	NSArray<MADDatabaseParameter *> *nine = @[[MADDatabaseParameter integerParameterWithValue: 9]];
	error = nil;
	BOOL afterOK = [self executeSQL:@"SELECT @p1 AS n"
						  parameters:nine
						   fieldKeys:@[@"n"]
								into:after
							   error:&error];
	XCTAssertTrue(afterOK, @"%@", error);
	XCTAssertEqualObjects([after objectAtRow:0 column:0], @9);
}

@end
