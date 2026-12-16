//
//  MADPostgresLiveTests.m
//  MADPostgresTests
//
//  Created by Michael Thomason on 10/28/26.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Integration tests for MADPostgres that talk to a real PostgreSQL server --
//  this is the only way to exercise MADPostgresConnection and the libpq calls
//  behind -connectWithConnection:credentals:connectionError:,
//  -getTablesFromConnection:error:, -fieldsForTable:connection:error:, and
//  -executeSQL:fieldKeys:onConnection:intoResultTable:withError:.
//
//  The server is the local Docker instance documented in docs/project/build/DEVELOPER.md:
//
//      PostgreSQL 17, 127.0.0.1:5432, mad, mad_test_pw, chinook
//
//  Every credential can be overridden with an environment variable so the suite
//  can be pointed at another instance without editing code:
//
//      MAD_PG_TEST_HOST, MAD_PG_TEST_PORT, MAD_PG_TEST_USER,
//      MAD_PG_TEST_PASSWORD, MAD_PG_TEST_DATABASE
//
//  If the server cannot be reached the suite SKIPS rather than fails, so a
//  machine without PostgreSQL still gets a green run for the offline tests in
//  MADPostgresTests.m.
//

#import <XCTest/XCTest.h>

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
#import <MADAPI/MADQuery.h>

#import "MADDatabasePostgres.h"
#import "MADDatabaseConnectionPostgres.h"
#import "MADPostgresConnection.h"
#import "MADDataTypePostgres.h"

@interface MADPostgresCredentialStub : NSObject <MADDatabaseResultsProtocol>
@property (nonatomic, copy) NSString *username;
@property (nonatomic, copy) NSString *password;
@end

@implementation MADPostgresCredentialStub
- (MADCredential *)getCredentialsForKey:(NSString * __unused)key {
	return [[MADCredential alloc] initWithUsername:self.username andPassword:self.password];
}
@end

@interface MADPostgresTestQuery : MADQuery <MADQueryFieldKeysProtocol>
@property (nonatomic, copy) NSString *sqlString;
@property (nonatomic, copy) NSArray<NSString *> *configuredKeys;
@property (nonatomic, strong) NSMutableDictionary<NSString *, id> *fields;
@property (nonatomic, strong) NSMutableArray *fieldKeys;
@end

@implementation MADPostgresTestQuery
- (instancetype)initWithSQL:(NSString *)sql fieldKeys:(NSArray<NSString *> *)keys {
	if (self = [super initWithObject:nil]) {
		_sqlString = [sql copy];
		_configuredKeys = [keys copy];
		_fields = [[NSMutableDictionary alloc] init];
		_fieldKeys = [[NSMutableArray alloc] init];
	}
	return self;
}
- (NSString *)getSql:(NSError * __autoreleasing *)error {
	[super getSql:error];
	if (self.configuredKeys.count > 0) {
		[self.fieldKeys addObjectsFromArray:self.configuredKeys];
	}
	return self.sqlString;
}
@end

@interface MADPostgresLiveTests : XCTestCase
@end

@implementation MADPostgresLiveTests

#pragma mark - Fixtures

+ (NSDictionary<NSString *, NSString *> *)testSettings {
	NSDictionary<NSString *, NSString *> *env = [[NSProcessInfo processInfo] environment];
	return @{
		@"host"     : env[@"MAD_PG_TEST_HOST"]     ?: @"127.0.0.1",
		@"port"     : env[@"MAD_PG_TEST_PORT"]     ?: @"5432",
		@"user"     : env[@"MAD_PG_TEST_USER"]     ?: @"mad",
		@"password" : env[@"MAD_PG_TEST_PASSWORD"] ?: @"mad_test_pw",
		@"database" : env[@"MAD_PG_TEST_DATABASE"] ?: @"chinook",
	};
}

+ (MADDatabaseConnectionPostgres *)testConnection {
	NSDictionary<NSString *, NSString *> *settings = [self testSettings];
	NSInteger port = [settings[@"port"] integerValue];
	return [MADDatabaseConnectionPostgres connectionWithHost:settings[@"host"]
														port:(port > 0 ? port : 5432)
												 andDatabase:settings[@"database"]];
}

+ (MADCredential *)testCredential {
	NSDictionary<NSString *, NSString *> *settings = [self testSettings];
	return [[MADCredential alloc] initWithUsername:settings[@"user"]
									   andPassword:settings[@"password"]];
}

+ (BOOL)serverIsAvailable {
	static BOOL available = NO;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		MADDatabasePostgres *db = [[MADDatabasePostgres alloc] init];
		MADDatabaseConnectionPostgres *conn = [self testConnection];
		db.databaseConnection = conn;
		NSError *error = nil;
		id session = [db connectWithConnection:conn
									credentals:[self testCredential]
							   connectionError:&error];
		available = (session != nil && error == nil);
		if (session != nil) {
			[db closeConnection:session];
		}
	});
	return available;
}

- (void)requireServer {
	XCTSkipIf(![[self class] serverIsAvailable],
			  @"No PostgreSQL server reachable; see docs/project/build/DEVELOPER.md for the expected test instance.");
}

- (MADPostgresConnection *)openSessionWithDatabase:(MADDatabasePostgres **)outDatabase {
	MADDatabasePostgres *db = [[MADDatabasePostgres alloc] init];
	MADDatabaseConnectionPostgres *conn = [[self class] testConnection];
	db.databaseConnection = conn;
	NSError *error = nil;
	MADPostgresConnection *session = [db connectWithConnection:conn
													credentals:[[self class] testCredential]
											   connectionError:&error];
	XCTAssertNotNil(session, @"Expected to connect to PostgreSQL, got error: %@", error);
	XCTAssertNil(error);
	if (outDatabase != NULL) {
		*outDatabase = db;
	}
	return session;
}

#pragma mark - Connection

- (void)testConnectToLocalServerSucceeds {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];
	XCTAssertTrue(session.isConnected);
	XCTAssertTrue(session.pgConn != NULL);
	[db closeConnection:session];
	XCTAssertFalse(session.isConnected);
}

- (void)testConnectionDescriptionMentionsHostAndConnectedState {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];
	NSString *description = [session description];
	XCTAssertTrue([description containsString:[[self class] testSettings][@"host"]]);
	XCTAssertTrue([description containsString:@"YES"], @"Expected connected state in: %@", description);
	[db closeConnection:session];
}

- (void)testConnectWithWrongPasswordReportsAuthenticationFailure {
	[self requireServer];
	MADDatabasePostgres *db = [[MADDatabasePostgres alloc] init];
	MADDatabaseConnectionPostgres *conn = [[self class] testConnection];
	MADCredential *badCred = [[MADCredential alloc] initWithUsername:[[self class] testSettings][@"user"]
														 andPassword:@"definitely-not-the-password"];
	NSError *error = nil;
	id session = [db connectWithConnection:conn credentals:badCred connectionError:&error];
	XCTAssertNil(session);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, @"MADDatabasePostgres");
}

- (void)testConnectWithUnknownDatabaseReportsError {
	[self requireServer];
	MADDatabasePostgres *db = [[MADDatabasePostgres alloc] init];
	NSDictionary<NSString *, NSString *> *settings = [[self class] testSettings];
	MADDatabaseConnectionPostgres *conn =
		[MADDatabaseConnectionPostgres connectionWithHost:settings[@"host"]
													 port:[settings[@"port"] integerValue]
											  andDatabase:@"mad_nonexistent_database_xyz"];
	NSError *error = nil;
	id session = [db connectWithConnection:conn credentals:[[self class] testCredential] connectionError:&error];
	XCTAssertNil(session);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, @"MADDatabasePostgres");
}

#pragma mark - Live Escaping

- (void)testLiveEscapeLiteralAndIdentifier {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];

	XCTAssertEqualObjects([session escapeLiteral:@"O'Brien"], @"'O''Brien'");
	XCTAssertEqualObjects([session escapeIdentifier:@"album_id"], @"\"album_id\"");
	XCTAssertEqualObjects([session escapeIdentifier:@"a\"b"], @"\"a\"\"b\"");

	XCTAssertEqualObjects([db newSafeLiteral:@"AC/DC's Best"], @"'AC/DC''s Best'");

	[db closeConnection:session];
}

#pragma mark - Schema Discovery

- (void)testGetTablesFromConnectionFindsAllChinookTables {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];

	NSError *error = nil;
	NSArray<MADDatabaseTable *> *tables = [db getTablesFromConnection:session error:&error];
	XCTAssertNil(error);
	XCTAssertNotNil(tables);

	NSMutableArray<NSString *> *names = [NSMutableArray arrayWithCapacity:tables.count];
	for (MADDatabaseTable *t in tables) {
		[names addObject:t.name];
	}

	NSArray<NSString *> *expected = @[
		@"album", @"artist", @"customer", @"employee", @"genre",
		@"invoice", @"invoice_line", @"media_type", @"playlist",
		@"playlist_track", @"track"
	];
	for (NSString *expectedName in expected) {
		XCTAssertTrue([names containsObject:expectedName], @"Missing Chinook table %@", expectedName);
	}
	XCTAssertFalse([names containsObject:@"pg_type"]);

	[db closeConnection:session];
}

- (void)testEnumerateTablesFromConnectionStreamsTablesAndHonorsStop {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];

	NSMutableArray<NSString *> *collected = [NSMutableArray array];
	__block BOOL completedSuccess = NO;
	__block NSError *completedError = nil;

	[db enumerateTablesFromConnection:session
						   usingBlock:^(MADDatabaseTable *table, NSUInteger __unused index, BOOL *stop) {
		[collected addObject:table.name];
		if (collected.count == 3) {
			*stop = YES;
		}
	}
						   completion:^(BOOL success, NSError *error, NSArray * __unused results) {
		completedSuccess = success;
		completedError = error;
	}];

	XCTAssertTrue(completedSuccess);
	XCTAssertNil(completedError);
	XCTAssertEqual(collected.count, 3u);

	[db closeConnection:session];
}

- (void)testGetTablesUsesDelegateCredentials {
	[self requireServer];
	MADDatabasePostgres *db = [[MADDatabasePostgres alloc] init];
	db.databaseConnection = [[self class] testConnection];

	NSDictionary<NSString *, NSString *> *settings = [[self class] testSettings];
	MADPostgresCredentialStub *stub = [[MADPostgresCredentialStub alloc] init];
	stub.username = settings[@"user"];
	stub.password = settings[@"password"];
	db.delegate = stub;

	__block BOOL ok = NO;
	__block NSError *err = nil;
	__block NSArray<MADDatabaseTable *> *tables = nil;
	[db getTables:^(BOOL success, NSError *error, NSArray<MADDatabaseTable *> *result) {
		ok = success;
		err = error;
		tables = result;
	}];

	XCTAssertTrue(ok, @"Expected getTables: to succeed, got error: %@", err);
	XCTAssertNil(err);
	XCTAssertGreaterThanOrEqual(tables.count, 11u);
}

- (void)testFieldsForTableDiscoversColumnsTypesNullabilityAndPrimaryKey {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];

	NSError *error = nil;
	NSArray<MADDatabaseField *> *invoiceFields = [db fieldsForTable:@"invoice" connection:session error:&error];
	XCTAssertNil(error);
	XCTAssertEqual(invoiceFields.count, 9u);

	NSMutableDictionary<NSString *, MADDatabaseField *> *byName = [NSMutableDictionary dictionary];
	for (MADDatabaseField *f in invoiceFields) {
		byName[f.name] = f;
	}

	MADDatabaseField *invoiceId = byName[@"invoice_id"];
	XCTAssertNotNil(invoiceId);
	XCTAssertEqual(invoiceId.fieldType, MADDataTypeInteger);
	XCTAssertTrue(invoiceId.primaryKey);

	MADDatabaseField *invoiceDate = byName[@"invoice_date"];
	XCTAssertNotNil(invoiceDate);
	XCTAssertEqual(invoiceDate.fieldType, MADDataTypeDateTime);
	XCTAssertFalse(invoiceDate.primaryKey);

	MADDatabaseField *billingAddress = byName[@"billing_address"];
	XCTAssertNotNil(billingAddress);
	XCTAssertEqual(billingAddress.fieldType, MADDataTypeString);
	XCTAssertEqual(billingAddress.width, 70);

	MADDatabaseField *total = byName[@"total"];
	XCTAssertNotNil(total);
	XCTAssertEqual(total.fieldType, MADDataTypeDecimal);
	XCTAssertEqual(total.width, 10);
	XCTAssertEqual(total.decimals, 2);

	// Composite primary key table: playlist_track (playlist_id, track_id)
	NSArray<MADDatabaseField *> *ptFields = [db fieldsForTable:@"playlist_track" connection:session error:&error];
	XCTAssertNil(error);
	XCTAssertEqual(ptFields.count, 2u);
	XCTAssertTrue(ptFields[0].primaryKey);
	XCTAssertTrue(ptFields[1].primaryKey);

	[db closeConnection:session];
}

- (void)testNonPublicSchemaTableDiscoveryAndFields {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];

	PGresult *res = PQexec(session.pgConn,
		"DROP SCHEMA IF EXISTS mad_pg_probe CASCADE;"
		"CREATE SCHEMA mad_pg_probe;"
		"CREATE TABLE mad_pg_probe.metrics ("
		"  metric_id INT PRIMARY KEY,"
		"  label VARCHAR(50) NOT NULL,"
		"  score NUMERIC(8,2)"
		");"
		"INSERT INTO mad_pg_probe.metrics VALUES (1, 'apdex', 98.50);");
	XCTAssertEqual(PQresultStatus(res), PGRES_COMMAND_OK, @"Setup failed: %s", PQerrorMessage(session.pgConn));
	PQclear(res);

	@try {
		NSError *error = nil;
		NSArray<MADDatabaseTable *> *tables = [db getTablesFromConnection:session error:&error];
		XCTAssertNil(error);
		NSMutableArray<NSString *> *tableNames = [NSMutableArray array];
		for (MADDatabaseTable *t in tables) {
			[tableNames addObject:t.name];
		}
		XCTAssertTrue([tableNames containsObject:@"mad_pg_probe.metrics"]);

		NSArray<MADDatabaseField *> *fields = [db fieldsForTable:@"mad_pg_probe.metrics"
													  connection:session
														   error:&error];
		XCTAssertNil(error);
		XCTAssertEqual(fields.count, 3u);
		XCTAssertEqualObjects(fields[0].name, @"metric_id");
		XCTAssertTrue(fields[0].primaryKey);
		XCTAssertEqual(fields[0].fieldType, MADDataTypeInteger);
		XCTAssertEqualObjects(fields[1].name, @"label");
		XCTAssertEqual(fields[1].fieldType, MADDataTypeString);
		XCTAssertEqual(fields[1].width, 50);
		XCTAssertEqualObjects(fields[2].name, @"score");
		XCTAssertEqual(fields[2].fieldType, MADDataTypeDecimal);
		XCTAssertEqual(fields[2].width, 8);
		XCTAssertEqual(fields[2].decimals, 2);

		MADDataTable *resultTable = [[MADDataTableVirtual alloc] initWithId:1];
		NSString *sql = [NSString stringWithFormat:@"SELECT %@, %@, %@ FROM %@",
						 [db queryKey:@"metric_id" table:@"mad_pg_probe.metrics"],
						 [db queryKey:@"label" table:@"mad_pg_probe.metrics"],
						 [db queryKey:@"score" table:@"mad_pg_probe.metrics"],
						 [db newSafeIdentifier:@"mad_pg_probe.metrics"]];
		BOOL ok = [db executeSQL:sql
					   fieldKeys:nil
					onConnection:session
				 intoResultTable:resultTable
					   withError:&error];
		XCTAssertTrue(ok, @"Query failed: %@", error);
		XCTAssertEqual([resultTable numberOfRows], 1u);
		XCTAssertEqualObjects([resultTable objectAtRow:0 column:0], @(1LL));
		XCTAssertEqualObjects([resultTable objectAtRow:0 column:1], @"apdex");
		XCTAssertEqualObjects([resultTable objectAtRow:0 column:2],
							  [NSDecimalNumber decimalNumberWithString:@"98.50"]);
	} @finally {
		PGresult *cleanup = PQexec(session.pgConn, "DROP SCHEMA IF EXISTS mad_pg_probe CASCADE;");
		PQclear(cleanup);
		[db closeConnection:session];
	}
}

#pragma mark - Query Execution and Data Types

- (void)testExecuteSQLReadsChinookArtistsAndTracks {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];

	MADDataTable *artists = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	BOOL ok = [db executeSQL:@"SELECT \"artist_id\", \"name\" FROM \"artist\" ORDER BY \"artist_id\""
				   fieldKeys:@[@"artist.artist_id", @"artist.name"]
				onConnection:session
			 intoResultTable:artists
				   withError:&error];
	XCTAssertTrue(ok, @"Expected query to succeed, got error: %@", error);
	XCTAssertNil(error);
	XCTAssertEqual([artists numberOfRows], 275u);
	XCTAssertEqual([artists numberOfColumns], 2u);
	XCTAssertEqualObjects(artists.columnKeys[0], @"artist.artist_id");
	XCTAssertEqualObjects(artists.columnKeys[1], @"artist.name");
	XCTAssertEqualObjects([artists objectAtRow:0 column:0], @(1LL));
	XCTAssertEqualObjects([artists objectAtRow:0 column:1], @"AC/DC");

	[db closeConnection:session];
}

- (void)testExecuteSQLReportsSyntaxError {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];

	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	BOOL ok = [db executeSQL:@"SELECT * FROM definitely_not_a_table_xyz"
				   fieldKeys:nil
				onConnection:session
			 intoResultTable:table
				   withError:&error];
	XCTAssertFalse(ok);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, @"MADDatabasePostgres");
	XCTAssertNotNil(error.userInfo[@"PostgresSQLStateKey"]);

	[db closeConnection:session];
}

- (void)testExecuteQueryViaDelegateCredentials {
	[self requireServer];
	MADDatabasePostgres *db = [[MADDatabasePostgres alloc] init];
	db.databaseConnection = [[self class] testConnection];

	NSDictionary<NSString *, NSString *> *settings = [[self class] testSettings];
	MADPostgresCredentialStub *stub = [[MADPostgresCredentialStub alloc] init];
	stub.username = settings[@"user"];
	stub.password = settings[@"password"];
	db.delegate = stub;

	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	MADPostgresTestQuery *query =
		[[MADPostgresTestQuery alloc] initWithSQL:@"SELECT \"genre_id\", \"name\" FROM \"genre\" ORDER BY \"genre_id\" LIMIT 5"
										fieldKeys:@[@"genre.genre_id", @"genre.name"]];
	NSError *error = nil;
	BOOL ok = [db executeQuery:query withDataTable:table andError:&error];
	XCTAssertTrue(ok, @"Expected executeQuery: to succeed, got error: %@", error);
	XCTAssertNil(error);
	XCTAssertEqual([table numberOfRows], 5u);
	XCTAssertEqualObjects([table objectAtRow:0 column:0], @(1LL));
	XCTAssertEqualObjects([table objectAtRow:0 column:1], @"Rock");
}

- (void)testExecuteSQLAllPostgresDataTypesRoundTrip {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];

	NSString *sql =
		@"SELECT "
		@"TRUE AS col_bool, "
		@"CAST(12 AS SMALLINT) AS col_int2, "
		@"CAST(345678 AS INTEGER) AS col_int4, "
		@"CAST(9876543210 AS BIGINT) AS col_int8, "
		@"CAST(1.5 AS REAL) AS col_float4, "
		@"CAST(2.75 AS DOUBLE PRECISION) AS col_float8, "
		@"CAST(19.99 AS NUMERIC(10,2)) AS col_numeric, "
		@"DATE '2026-10-28' AS col_date, "
		@"TIME '14:35:20.654321' AS col_time, "
		@"TIMESTAMP '2026-10-28 14:35:20.123456' AS col_ts, "
		@" decode('48656c6c6f', 'hex') AS col_bytea, "
		@"CAST('Chinook' AS VARCHAR(20)) AS col_varchar, "
		@"CAST('PostgreSQL' AS TEXT) AS col_text, "
		@"CAST('a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11' AS UUID) AS col_uuid, "
		@"CAST('{\"k\":1}' AS JSONB) AS col_jsonb, "
		@"CAST(NULL AS TEXT) AS col_null";

	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	BOOL ok = [db executeSQL:sql
				   fieldKeys:nil
				onConnection:session
			 intoResultTable:table
				   withError:&error];
	XCTAssertTrue(ok, @"Expected type round-trip query to succeed, got error: %@", error);
	XCTAssertNil(error);
	XCTAssertEqual([table numberOfRows], 1u);
	XCTAssertEqual([table numberOfColumns], 16u);

	XCTAssertEqualObjects([table objectAtRow:0 column:0], @YES);
	XCTAssertEqualObjects([table objectAtRow:0 column:1], @(12LL));
	XCTAssertEqualObjects([table objectAtRow:0 column:2], @(345678LL));
	XCTAssertEqualObjects([table objectAtRow:0 column:3], @(9876543210LL));
	XCTAssertEqualWithAccuracy([[table objectAtRow:0 column:4] doubleValue], 1.5, 0.0001);
	XCTAssertEqualWithAccuracy([[table objectAtRow:0 column:5] doubleValue], 2.75, 0.0001);
	XCTAssertEqualObjects([table objectAtRow:0 column:6], [NSDecimalNumber decimalNumberWithString:@"19.99"]);

	// A calendar component would silently drop the fraction.  These values are
	// carried exactly as PostgreSQL printed them.
	XCTAssertEqualObjects([table objectAtRow:0 column:7], @"2026-10-28");
	XCTAssertEqualObjects([table objectAtRow:0 column:8], @"14:35:20.654321");
	XCTAssertEqualObjects([table objectAtRow:0 column:9], @"2026-10-28T14:35:20.123456");

	XCTAssertEqualObjects([table objectAtRow:0 column:10], [@"Hello" dataUsingEncoding:NSUTF8StringEncoding]);
	XCTAssertEqualObjects([table objectAtRow:0 column:11], @"Chinook");
	XCTAssertEqualObjects([table objectAtRow:0 column:12], @"PostgreSQL");
	XCTAssertEqualObjects([table objectAtRow:0 column:13], @"a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11");
	XCTAssertEqualObjects([table objectAtRow:0 column:14], @"{\"k\": 1}");
	XCTAssertEqualObjects([table objectAtRow:0 column:15], [NSNull null]);

	[db closeConnection:session];
}

#pragma mark - Exact NUMERIC and cancellation

- (void)testExecuteSQLPreservesExactNumericValues {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];

	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	NSString *wide = @"12345678901234567890123456789012345678";
	NSString *fraction = @"0.12345678901234567890123456789012345678";
	NSString *sql = [NSString stringWithFormat:
		@"SELECT CAST(1158.38 AS NUMERIC(10,2)) AS amount, "
		 "CAST(-1158.38 AS NUMERIC(10,2)) AS negative, "
		 "CAST(0.00 AS NUMERIC(10,2)) AS zero, "
		 "CAST('%@' AS NUMERIC(38,0)) AS wide, "
		 "CAST('%@' AS NUMERIC(38,38)) AS fraction",
		wide, fraction];
	BOOL ok = [db executeSQL:sql
				   fieldKeys:nil
				onConnection:session
			 intoResultTable:table
				   withError:&error];
	XCTAssertTrue(ok, @"Expected exact NUMERIC query to succeed, got error: %@", error);
	XCTAssertNil(error);
	XCTAssertEqual([table numberOfRows], 1u);
	XCTAssertEqual([table numberOfColumns], 5u);

	NSArray<NSString *> *expected = @[@"1158.38", @"-1158.38", @"0", wide, fraction];
	for (NSUInteger col = 0; col < expected.count; col++) {
		id value = [table objectAtRow:0 column:col];
		XCTAssertTrue([value isKindOfClass:[NSDecimalNumber class]], @"column %lu: %@", (unsigned long)col, [value class]);
		XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)value stringValue]), expected[col], @"column %lu", (unsigned long)col);
	}
	MADDataColumn *wideColumn = table.columns[table.columnKeys[3]];
	XCTAssertEqual(wideColumn.dataPercision, 0);

	// Values outside the 38-digit exact-decimal contract fail explicitly and leave
	// the session usable for the next statement.
	NSArray<NSString *> *outOfRange = @[
		@"SELECT CAST('123456789012345678901234567890123456789' AS NUMERIC) AS too_wide",
		@"SELECT CAST('0.123456789012345678901234567890123456789' AS NUMERIC) AS too_precise",
	];
	for (NSString *badSQL in outOfRange) {
		MADDataTable *bad = [[MADDataTableVirtual alloc] initWithId:2];
		NSError *badError = nil;
		BOOL badOK = [db executeSQL:badSQL
						  fieldKeys:nil
					   onConnection:session
					intoResultTable:bad
						  withError:&badError];
		XCTAssertFalse(badOK, @"%@ should be rejected", badSQL);
		XCTAssertNotNil(badError);
		XCTAssertEqual(badError.code, 4534);
		XCTAssertEqual([bad numberOfRows], 0u);
	}

	MADDataTable *health = [[MADDataTableVirtual alloc] initWithId:3];
	NSError *healthError = nil;
	BOOL healthy = [db executeSQL:@"SELECT 42 AS answer" fieldKeys:nil onConnection:session
				   intoResultTable:health withError:&healthError];
	XCTAssertTrue(healthy, @"session should survive a rejected numeric: %@", healthError);
	XCTAssertNil(healthError);
	XCTAssertEqualObjects([health objectAtRow:0 column:0], @42);

	[db closeConnection:session];
}

- (void)testExecuteSQLRejectsNonFiniteFloatValuesAndKeepsSessionHealthy {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];

	NSArray<NSString *> *nonFiniteSQL = @[
		@"SELECT CAST('NaN' AS DOUBLE PRECISION) AS bad",
		@"SELECT CAST('Infinity' AS REAL) AS bad",
		@"SELECT CAST('-Infinity' AS DOUBLE PRECISION) AS bad",
	];
	for (NSString *badSQL in nonFiniteSQL) {
		MADDataTable *bad = [[MADDataTableVirtual alloc] initWithId:2];
		NSError *badError = nil;
		BOOL badOK = [db executeSQL:badSQL
						  fieldKeys:nil
					   onConnection:session
					intoResultTable:bad
						  withError:&badError];
		XCTAssertFalse(badOK, @"%@ should be rejected", badSQL);
		XCTAssertNotNil(badError);
		XCTAssertEqual(badError.code, 4534);
		XCTAssertTrue([badError.localizedDescription containsString:@"not a finite number"]);
		XCTAssertEqual([bad numberOfRows], 0u);
	}

	MADDataTable *health = [[MADDataTableVirtual alloc] initWithId:3];
	NSError *healthError = nil;
	BOOL healthy = [db executeSQL:@"SELECT 42 AS answer" fieldKeys:nil onConnection:session
				   intoResultTable:health withError:&healthError];
	XCTAssertTrue(healthy, @"session should survive a rejected float: %@", healthError);
	XCTAssertNil(healthError);
	XCTAssertEqualObjects([health objectAtRow:0 column:0], @42);

	[db closeConnection:session];
}

- (void)testQueryCancellationInterruptsInFlightQueryAndKeepsSessionHealthy {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];
	MADDatabasePostgres *observerDB = nil;
	MADPostgresConnection *observer = [self openSessionWithDatabase:&observerDB];

	NSLock *state = [[NSLock alloc] init];
	__block BOOL cancelRequested = NO;
	__block NSUInteger calls = 0;
	[db setQueryCancellationCheck:^BOOL {
		[state lock];
		calls++;
		BOOL result = cancelRequested;
		[state unlock];
		return result;
	}];

	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	__block BOOL queryOK = YES;
	__block NSError *queryError = nil;
	dispatch_semaphore_t done = dispatch_semaphore_create(0);
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		queryOK = [db executeSQL:@"SELECT pg_sleep(5)" fieldKeys:nil onConnection:session
				   intoResultTable:table withError:&queryError];
		dispatch_semaphore_signal(done);
	});

	BOOL sawActiveQuery = NO;
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
	while ([deadline timeIntervalSinceNow] > 0) {
		MADDataTable *activity = [[MADDataTableVirtual alloc] initWithId:2];
		NSError *activityError = nil;
		BOOL activityOK = [observerDB executeSQL:
			@"SELECT COUNT(*) FROM pg_stat_activity WHERE state = 'active' AND pid <> pg_backend_pid() AND query LIKE 'SELECT pg_sleep%'"
			fieldKeys:nil onConnection:observer intoResultTable:activity withError:&activityError];
		if (activityOK && [[activity objectAtRow:0 column:0] integerValue] > 0) {
			sawActiveQuery = YES;
			break;
		}
		[NSThread sleepForTimeInterval:0.02];
	}
	XCTAssertTrue(sawActiveQuery, @"the server should be executing pg_sleep before cancellation");

	[state lock];
	cancelRequested = YES;
	[state unlock];
	NSDate *cancelStart = [NSDate date];
	long waitResult = dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(4 * NSEC_PER_SEC)));
	NSTimeInterval elapsed = -[cancelStart timeIntervalSinceNow];
	XCTAssertEqual(waitResult, 0L, @"the cancelled query should return before the timeout");
	XCTAssertLessThan(elapsed, 3.0, @"cancellation should interrupt the sleep promptly");
	XCTAssertFalse(queryOK);
	XCTAssertNotNil(queryError);
	XCTAssertEqualObjects(queryError.domain, @"MADDatabasePostgres");
	XCTAssertEqual(queryError.code, 4534);
	XCTAssertEqualObjects(queryError.userInfo[@"PostgresSQLStateKey"], @"57014");

	[state lock];
	NSUInteger callsAtReturn = calls;
	[state unlock];
	[NSThread sleepForTimeInterval:0.15];
	[state lock];
	XCTAssertEqual(calls, callsAtReturn, @"the cancellation monitor must stop before the query returns");
	[state unlock];

	[state lock];
	cancelRequested = NO;
	[state unlock];
	MADDataTable *after = [[MADDataTableVirtual alloc] initWithId:3];
	NSError *afterError = nil;
	BOOL afterOK = [db executeSQL:@"SELECT 42 AS answer" fieldKeys:nil onConnection:session
				   intoResultTable:after withError:&afterError];
	XCTAssertTrue(afterOK, @"a late cancel must not affect the next query: %@", afterError);
	XCTAssertNil(afterError);
	XCTAssertEqualObjects([after objectAtRow:0 column:0], @42);

	[db setQueryCancellationCheck:nil];
	[observerDB closeConnection:observer];
	[db closeConnection:session];
}

- (void)testQueryCancellationBeforeStartFailsWithoutTouchingTheSession {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];
	[db setQueryCancellationCheck:^BOOL { return YES; }];

	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	NSDate *start = [NSDate date];
	BOOL ok = [db executeSQL:@"SELECT pg_sleep(5)" fieldKeys:nil onConnection:session
			   intoResultTable:table withError:&error];
	NSTimeInterval elapsed = -[start timeIntervalSinceNow];
	XCTAssertFalse(ok);
	XCTAssertNotNil(error);
	XCTAssertEqual(error.code, 4534);
	XCTAssertLessThan(elapsed, 1.0);

	[db setQueryCancellationCheck:nil];
	MADDataTable *after = [[MADDataTableVirtual alloc] initWithId:2];
	NSError *afterError = nil;
	XCTAssertTrue([db executeSQL:@"SELECT 1 AS answer" fieldKeys:nil onConnection:session
				   intoResultTable:after withError:&afterError]);
	XCTAssertEqualObjects([after objectAtRow:0 column:0], @1);
	[db closeConnection:session];
}


#pragma mark - Bound parameters

- (void)testExecuteSQLWithParametersBindsTypedValues {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];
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
	NSString *sql =
		@"SELECT $1::bigint AS i, $2::numeric(38,18) AS d, $3::text AS t, "
		@"$4::boolean AS b, $5::date AS day, $6::time(6) AS at, "
		@"$7::timestamp(6) AS ts, $8::timestamptz AS tz, $9 AS nullv, "
		@"$10::text AS t2, "
		@"($8::timestamptz = TIMESTAMPTZ '2026-02-28T18:29:59Z') AS tzeq, "
		@"($3::text = $10::text) AS teq";
	NSArray<NSString *> *keys = @[@"i", @"d", @"t", @"b", @"day", @"at", @"ts",
								  @"tz", @"nullv", @"t2", @"tzeq", @"teq"];
	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	BOOL ok = [db executeSQL: sql
			  withParameters: parameters
				   fieldKeys: keys
				onConnection: session
			 intoResultTable: table
				   withError: &error];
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
	XCTAssertEqualObjects([table objectAtRow:0 column:3], @YES);
	XCTAssertEqualObjects([table objectAtRow:0 column:4], @"2026-02-28");
	XCTAssertEqualObjects([table objectAtRow:0 column:5], @"23:59:59.125");
	XCTAssertEqualObjects([table objectAtRow:0 column:6], @"2026-02-28T23:59:59.125");
	id tz = [table objectAtRow:0 column:7];
	XCTAssertTrue([tz isKindOfClass: [NSString class]]);
	XCTAssertEqualObjects([table objectAtRow:0 column:8], [NSNull null]);
	XCTAssertEqualObjects([table objectAtRow:0 column:9], text);
	XCTAssertEqualObjects([table objectAtRow:0 column:10], @YES);
	XCTAssertEqualObjects([table objectAtRow:0 column:11], @YES);

	MADDataTable *compare = [[MADDataTableVirtual alloc] initWithId:2];
	NSArray<MADDatabaseParameter *> *compareParams = @[
		[MADDatabaseParameter decimalParameterWithValue: @"12345678901234.123456789012345678" precision: 38 scale: 18],
		[MADDatabaseParameter decimalParameterWithValue: @"12345678901234.123456789012345678" precision: 38 scale: 18],
		[MADDatabaseParameter decimalParameterWithValue: @"12345678901234.123456789012345679" precision: 38 scale: 18],
		[MADDatabaseParameter timestamptzParameterWithValue: @"2026-02-28T23:59:59+05:30"],
	];
	error = nil;
	BOOL compareOK = [db executeSQL:
		@"SELECT $1::numeric(38,18) = $2::numeric(38,18) AS same, "
		 "$1::numeric(38,18) = $3::numeric(38,18) AS differs, "
		 "$4::timestamptz = TIMESTAMPTZ '2026-02-28T18:29:59.000000Z' AS tzeq"
			  withParameters: compareParams
				   fieldKeys: @[@"same", @"differs", @"tzeq"]
				onConnection: session
			 intoResultTable: compare
				   withError: &error];
	XCTAssertTrue(compareOK, @"%@", error);
	XCTAssertEqualObjects([compare objectAtRow:0 column:0], @YES);
	XCTAssertEqualObjects([compare objectAtRow:0 column:1], @NO);
	XCTAssertEqualObjects([compare objectAtRow:0 column:2], @YES);
	[db closeConnection:session];
}

- (void)testExecuteSQLWithParametersInjectionErrorsAndCleanup {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];

	NSString *injection = @"x'; SELECT 1; -- \\ Ünïcode";
	MADDataTable *literal = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	NSArray<MADDatabaseParameter *> *injectionParams = @[[MADDatabaseParameter textParameterWithValue: injection]];
	BOOL literalOK = [db executeSQL:@"SELECT $1::text AS v"
					 withParameters:injectionParams
						  fieldKeys:@[@"v"]
					   onConnection:session
					intoResultTable:literal
						  withError:&error];
	XCTAssertTrue(literalOK, @"%@", error);
	XCTAssertEqualObjects([literal objectAtRow:0 column:0], injection);

	MADDataTable *nullTable = [[MADDataTableVirtual alloc] initWithId:2];
	NSArray<MADDatabaseParameter *> *nullParams = @[[MADDatabaseParameter nullParameterWithKind: MADDatabaseParameterKindText precision: 0 scale: 0]];
	error = nil;
	BOOL nullOK = [db executeSQL:@"SELECT $1::text IS NULL AS n"
				  withParameters:nullParams
					   fieldKeys:@[@"n"]
					onConnection:session
				 intoResultTable:nullTable
					   withError:&error];
	XCTAssertTrue(nullOK, @"%@", error);
	XCTAssertEqualObjects([nullTable objectAtRow:0 column:0], @YES);

	MADDataTable *mismatch = [[MADDataTableVirtual alloc] initWithId:3];
	NSArray<MADDatabaseParameter *> *one = @[[MADDatabaseParameter integerParameterWithValue: 987654]];
	error = nil;
	BOOL mismatchOK = [db executeSQL:@"SELECT $1::int8 AS v, $2::int8 AS w"
					  withParameters:one
						   fieldKeys:@[@"v", @"w"]
						onConnection:session
					 intoResultTable:mismatch
						   withError:&error];
	XCTAssertFalse(mismatchOK);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, @"MADDatabasePostgres");

	NSError *nulError = nil;
	MADDataTable *nulTable = [[MADDataTableVirtual alloc] initWithId:4];
	NSArray<MADDatabaseParameter *> *nulParams = @[[MADDatabaseParameter textParameterWithValue: @"SECRETNUL\0tail"]];
	BOOL nulOK = [db executeSQL:@"SELECT $1::text AS v"
				 withParameters:nulParams
					  fieldKeys:@[@"v"]
				   onConnection:session
				intoResultTable:nulTable
					  withError:&nulError];
	XCTAssertFalse(nulOK);
	XCTAssertNotNil(nulError);
	XCTAssertFalse([nulError.localizedDescription containsString: @"SECRETNUL"]);

	unichar lone = 0xD800;
	NSString *badText = [NSString stringWithCharacters: &lone length: 1];
	NSArray<MADDatabaseParameter *> *badParams = @[[MADDatabaseParameter textParameterWithValue: badText]];
	NSError *utf8Error = nil;
	MADDataTable *utf8Table = [[MADDataTableVirtual alloc] initWithId:5];
	BOOL utf8OK = [db executeSQL:@"SELECT $1::text AS v"
				  withParameters:badParams
					   fieldKeys:@[@"v"]
					onConnection:session
				 intoResultTable:utf8Table
					   withError:&utf8Error];
	XCTAssertFalse(utf8OK);
	XCTAssertNotNil(utf8Error);

	MADDataTable *after = [[MADDataTableVirtual alloc] initWithId:6];
	NSArray<MADDatabaseParameter *> *answerParams = @[[MADDatabaseParameter integerParameterWithValue: 42]];
	error = nil;
	BOOL afterOK = [db executeSQL:@"SELECT $1::int8 AS answer"
				   withParameters:answerParams
						fieldKeys:@[@"answer"]
					 onConnection:session
				  intoResultTable:after
						withError:&error];
	XCTAssertTrue(afterOK, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqualObjects([after objectAtRow:0 column:0], @42);
	[db closeConnection:session];
}

- (void)testExecuteSQLWithParametersCancellationStopsTheStatement {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];
	NSTimeInterval deadline = [NSDate timeIntervalSinceReferenceDate] + 0.2;
	[db setQueryCancellationCheck:^BOOL {
		return [NSDate timeIntervalSinceReferenceDate] > deadline;
	}];
	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSArray<MADDatabaseParameter *> *one = @[[MADDatabaseParameter integerParameterWithValue: 7]];
	NSError *error = nil;
	NSDate *start = [NSDate date];
	BOOL ok = [db executeSQL:@"SELECT pg_sleep(5), $1::int8 AS n"
			  withParameters:one
				   fieldKeys:@[@"s", @"n"]
				onConnection:session
			 intoResultTable:table
				   withError:&error];
	NSTimeInterval elapsed = -[start timeIntervalSinceNow];
	XCTAssertFalse(ok);
	XCTAssertNotNil(error);
	XCTAssertEqual(error.code, 4534);
	XCTAssertLessThan(elapsed, 3.0);
	[db setQueryCancellationCheck:nil];
	MADDataTable *after = [[MADDataTableVirtual alloc] initWithId:2];
	NSArray<MADDatabaseParameter *> *nine = @[[MADDatabaseParameter integerParameterWithValue: 9]];
	error = nil;
	BOOL afterOK = [db executeSQL:@"SELECT $1::int8 AS n"
				   withParameters:nine
						fieldKeys:@[@"n"]
					 onConnection:session
				  intoResultTable:after
						withError:&error];
	XCTAssertTrue(afterOK, @"%@", error);
	XCTAssertEqualObjects([after objectAtRow:0 column:0], @9);
	[db closeConnection:session];
}

- (void)testExecuteSQLStreamsLargeResult {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];

	NSString *sql =
		@"SELECT g::int8 AS n, "
		 "(g::numeric * 0.5)::numeric(10,2) AS half, "
		 "('row-' || g::text) AS label, "
		 "decode(lpad(to_hex(g), 8, '0'), 'hex') AS blob "
		 "FROM generate_series(1, 500) AS g ORDER BY g";
	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	BOOL ok = [db executeSQL:sql
				   fieldKeys:@[@"r.n", @"r.half", @"r.label", @"r.blob"]
				onConnection:session
			 intoResultTable:table
				   withError:&error];
	XCTAssertTrue(ok, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual([table numberOfRows], 500u);
	XCTAssertEqual([table numberOfColumns], 4u);
	XCTAssertEqualObjects(table.columnKeys[0], @"r.n");
	XCTAssertEqualObjects([table objectAtRow:0 column:0], @(1LL));
	XCTAssertEqualObjects([table objectAtRow:499 column:0], @(500LL));
	id firstHalf = [table objectAtRow:0 column:1];
	id lastHalf = [table objectAtRow:499 column:1];
	XCTAssertTrue([firstHalf isKindOfClass:[NSDecimalNumber class]]);
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)firstHalf stringValue]), @"0.5");
	XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)lastHalf stringValue]), @"250");
	XCTAssertEqualObjects([table objectAtRow:0 column:2], @"row-1");
	XCTAssertEqualObjects([table objectAtRow:499 column:2], @"row-500");
	XCTAssertEqualObjects([table objectAtRow:0 column:3], [NSData dataWithBytes:"\0\0\0\1" length:4]);
	XCTAssertEqualObjects([table objectAtRow:499 column:3], [NSData dataWithBytes:"\0\0\1\xf4" length:4]);

	[db closeConnection:session];
}

- (void)testExecuteSQLStreamsZeroRowResultWithColumnMetadata {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];

	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	BOOL ok = [db executeSQL:@"SELECT 1::int4 AS a, CAST('x' AS text) AS b WHERE false"
				   fieldKeys:@[@"z.a", @"z.b"]
				onConnection:session
			 intoResultTable:table
				   withError:&error];
	XCTAssertTrue(ok, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual([table numberOfRows], 0u);
	XCTAssertEqual([table numberOfColumns], 2u);
	XCTAssertEqualObjects(table.columnKeys, (@[@"z.a", @"z.b"]));
	MADDataColumn *colA = table.columns[table.columnKeys[0]];
	MADDataColumn *colB = table.columns[table.columnKeys[1]];
	XCTAssertEqual(colA.type, MADDataTypeInteger);
	XCTAssertEqual(colB.type, MADDataTypeString);

	[db closeConnection:session];
}

- (void)testExecuteSQLMultipleStatementsReturnLastResult {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];

	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	BOOL ok = [db executeSQL:@"SELECT 1 AS a, 'first' AS b; SELECT 2 AS c"
				   fieldKeys:nil
				onConnection:session
			 intoResultTable:table
				   withError:&error];
	XCTAssertTrue(ok, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual([table numberOfRows], 1u);
	XCTAssertEqual([table numberOfColumns], 1u);
	XCTAssertEqualObjects(table.columnKeys, (@[@"c"]));
	XCTAssertEqualObjects([table objectAtRow:0 column:0], @(2LL));

	[db closeConnection:session];
}

- (void)testExecuteSQLErrorAfterPartialDeliveryFailsAndKeepsSessionHealthy {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];

	NSString *sql =
		@"SELECT CASE WHEN g = 400 THEN CAST(1 / (g - 400) AS text) "
		 "ELSE repeat('x', 2048) END AS payload "
		 "FROM generate_series(1, 4000) AS g";
	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	BOOL ok = [db executeSQL:sql
				   fieldKeys:nil
				onConnection:session
			 intoResultTable:table
				   withError:&error];
	XCTAssertFalse(ok);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, @"MADDatabasePostgres");
	XCTAssertEqual(error.code, 4534);
	XCTAssertEqualObjects(error.userInfo[@"PostgresSQLStateKey"], @"22012");
	// The server streamed rows before the expression failed; the call still
	// fails, so the partial staged rows are not published by the caller.
	XCTAssertGreaterThan([table numberOfRows], 0u);

	MADDataTable *health = [[MADDataTableVirtual alloc] initWithId:2];
	NSError *healthError = nil;
	BOOL healthy = [db executeSQL:@"SELECT 42 AS answer"
						 fieldKeys:nil
					  onConnection:session
				   intoResultTable:health
						 withError:&healthError];
	XCTAssertTrue(healthy, @"%@", healthError);
	XCTAssertNil(healthError);
	XCTAssertEqualObjects([health objectAtRow:0 column:0], @42);

	[db closeConnection:session];
}

- (void)testExecuteSQLCancellationDuringStreamingKeepsSessionHealthy {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];

	NSTimeInterval deadline = [NSDate timeIntervalSinceReferenceDate] + 0.5;
	[db setQueryCancellationCheck:^BOOL {
		return [NSDate timeIntervalSinceReferenceDate] > deadline;
	}];
	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	NSDate *start = [NSDate date];
	BOOL ok = [db executeSQL:@"SELECT g, repeat('x', 1024) AS payload FROM generate_series(1, 1000000) AS g"
				   fieldKeys:nil
				onConnection:session
			 intoResultTable:table
				   withError:&error];
	NSTimeInterval elapsed = -[start timeIntervalSinceNow];
	XCTAssertFalse(ok);
	XCTAssertNotNil(error);
	XCTAssertEqual(error.code, 4534);
	XCTAssertEqualObjects(error.userInfo[@"PostgresSQLStateKey"], @"57014");
	XCTAssertLessThan(elapsed, 3.0);
	XCTAssertGreaterThan([table numberOfRows], 0u);

	[db setQueryCancellationCheck:nil];
	MADDataTable *health = [[MADDataTableVirtual alloc] initWithId:2];
	NSError *healthError = nil;
	BOOL healthy = [db executeSQL:@"SELECT 7 AS answer"
						 fieldKeys:nil
					  onConnection:session
				   intoResultTable:health
						 withError:&healthError];
	XCTAssertTrue(healthy, @"%@", healthError);
	XCTAssertNil(healthError);
	XCTAssertEqualObjects([health objectAtRow:0 column:0], @7);

	[db closeConnection:session];
}

- (void)testExecuteSQLWithParametersStreamsMultipleRows {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];

	NSArray<MADDatabaseParameter *> *parameters = @[
		[MADDatabaseParameter textParameterWithValue:@"bound"],
		[MADDatabaseParameter integerParameterWithValue:100],
	];
	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	BOOL ok = [db executeSQL:
		@"SELECT g::int8 AS n, $1::text AS label, ($2::int8 + g)::int8 AS total "
		 "FROM generate_series(1, 300) AS g ORDER BY g"
			  withParameters:parameters
				   fieldKeys:@[@"n", @"label", @"total"]
				onConnection:session
			 intoResultTable:table
				   withError:&error];
	XCTAssertTrue(ok, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual([table numberOfRows], 300u);
	XCTAssertEqual([table numberOfColumns], 3u);
	XCTAssertEqualObjects([table objectAtRow:0 column:0], @(1LL));
	XCTAssertEqualObjects([table objectAtRow:0 column:1], @"bound");
	XCTAssertEqualObjects([table objectAtRow:0 column:2], @(101LL));
	XCTAssertEqualObjects([table objectAtRow:299 column:2], @(400LL));

	[db closeConnection:session];
}

- (void)testExecuteSQLWithParametersErrorAfterPartialDeliveryFailsAndKeepsSessionHealthy {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];

	NSArray<MADDatabaseParameter *> *parameters = @[[MADDatabaseParameter integerParameterWithValue:1]];
	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	BOOL ok = [db executeSQL:
		@"SELECT CASE WHEN g = 400 THEN CAST(1 / (g - 400) AS text) "
		 "ELSE repeat('y', 2048) END AS payload "
		 "FROM generate_series(1, 4000) AS g WHERE $1::int8 = 1"
			  withParameters:parameters
				   fieldKeys:nil
				onConnection:session
			 intoResultTable:table
				   withError:&error];
	XCTAssertFalse(ok);
	XCTAssertNotNil(error);
	XCTAssertEqual(error.code, 4534);
	XCTAssertEqualObjects(error.userInfo[@"PostgresSQLStateKey"], @"22012");
	XCTAssertGreaterThan([table numberOfRows], 0u);

	MADDataTable *health = [[MADDataTableVirtual alloc] initWithId:2];
	NSArray<MADDatabaseParameter *> *answerParameters = @[[MADDatabaseParameter integerParameterWithValue:9]];
	NSError *healthError = nil;
	BOOL healthy = [db executeSQL:@"SELECT $1::int8 AS n"
				  withParameters:answerParameters
					   fieldKeys:@[@"n"]
					onConnection:session
				 intoResultTable:health
					   withError:&healthError];
	XCTAssertTrue(healthy, @"%@", healthError);
	XCTAssertNil(healthError);
	XCTAssertEqualObjects([health objectAtRow:0 column:0], @9);

	[db closeConnection:session];
}

- (void)testExecuteSQLUnsupportedCOPYResultFailsAndKeepsSessionHealthy {
	[self requireServer];
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = [self openSessionWithDatabase:&db];

	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	BOOL ok = [db executeSQL:@"COPY (SELECT 1) TO STDOUT"
				   fieldKeys:nil
				onConnection:session
			 intoResultTable:table
				   withError:&error];
	XCTAssertFalse(ok);
	XCTAssertNotNil(error);
	XCTAssertEqual(error.code, 4534);

	MADDataTable *health = [[MADDataTableVirtual alloc] initWithId:2];
	NSError *healthError = nil;
	BOOL healthy = [db executeSQL:@"SELECT 12 AS answer"
						 fieldKeys:nil
					  onConnection:session
				   intoResultTable:health
						 withError:&healthError];
	XCTAssertTrue(healthy, @"%@", healthError);
	XCTAssertNil(healthError);
	XCTAssertEqualObjects([health objectAtRow:0 column:0], @12);

	[db closeConnection:session];
}


@end
