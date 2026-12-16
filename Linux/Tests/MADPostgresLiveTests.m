//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADPostgresLiveTests.m
//  Linux/Tests
//
//  Ported from MADPostgresTests/MADPostgresLiveTests.m: integration tests for
//  MADPostgres that talk to a real PostgreSQL server -- the local instance
//  documented in docs/project/build/DEVELOPER.md (127.0.0.1:5432, mad, mad_test_pw,
//  chinook).  Every credential can be overridden with MAD_PG_TEST_*, and the
//  suite SKIPS when the server cannot be reached.
//

#import "MADTestSupport.h"
#include <math.h>

#import <MADFoundation/MADDataTable.h>
#import <Foundation/NSLock.h>
#import <Foundation/NSThread.h>
#import <MADFoundation/MADDataTableVirtual.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADCredential.h>
#import <MADAPI/MADDatabaseType.h>
#import <MADAPI/MADDatabaseConnection.h>
#import <MADAPI/MADDatabaseResultsProtocol.h>
#import <MADAPI/MADDatabaseTable.h>
#import <MADAPI/MADDatabaseField.h>
#import <MADAPI/MADQuery.h>
#import <MADAPI/MADDatabaseDataBinding.h>
#include <limits.h>

#import <MADPostgres/MADDatabasePostgres.h>
#import <MADPostgres/MADDatabaseConnectionPostgres.h>
#import <MADPostgres/MADPostgresConnection.h>
#import <MADPostgres/MADDataTypePostgres.h>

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
@property (nonatomic, retain) NSMutableDictionary<NSString *, id> *fields;
@property (nonatomic, retain) NSMutableArray *fieldKeys;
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

#pragma mark - Fixtures

static NSDictionary<NSString *, NSString *> *testSettings(void) {
	NSDictionary<NSString *, NSString *> *env = [[NSProcessInfo processInfo] environment];
	return @{
		@"host"     : env[@"MAD_PG_TEST_HOST"]     ?: @"127.0.0.1",
		@"port"     : env[@"MAD_PG_TEST_PORT"]     ?: @"5432",
		@"user"     : env[@"MAD_PG_TEST_USER"]     ?: @"mad",
		@"password" : env[@"MAD_PG_TEST_PASSWORD"] ?: @"mad_test_pw",
		@"database" : env[@"MAD_PG_TEST_DATABASE"] ?: @"chinook",
	};
}

static MADDatabaseConnectionPostgres *testConnection(void) {
	NSDictionary<NSString *, NSString *> *settings = testSettings();
	NSInteger port = [settings[@"port"] integerValue];
	return [MADDatabaseConnectionPostgres connectionWithHost:settings[@"host"]
														port:(port > 0 ? port : 5432)
												 andDatabase:settings[@"database"]];
}

static MADCredential *testCredential(void) {
	NSDictionary<NSString *, NSString *> *settings = testSettings();
	return [[MADCredential alloc] initWithUsername:settings[@"user"]
									   andPassword:settings[@"password"]];
}

static BOOL serverIsAvailable(void) {
	static BOOL available = NO;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		MADDatabasePostgres *db = [[MADDatabasePostgres alloc] init];
		MADDatabaseConnectionPostgres *conn = testConnection();
		db.databaseConnection = conn;
		NSError *error = nil;
		id session = [db connectWithConnection:conn
									credentals:testCredential()
							   connectionError:&error];
		available = (session != nil && error == nil);
		if (session != nil) {
			[db closeConnection:session];
		}
	});
	return available;
}

#define REQUIRE_SERVER() \
	MAD_SKIP(!serverIsAvailable(), \
			 @"No PostgreSQL server reachable; see docs/project/build/DEVELOPER.md for the expected test instance.")

static MADPostgresConnection *openSessionWithDatabase(MADDatabasePostgres **outDatabase) {
	MADDatabasePostgres *db = [[MADDatabasePostgres alloc] init];
	MADDatabaseConnectionPostgres *conn = testConnection();
	db.databaseConnection = conn;
	NSError *error = nil;
	MADPostgresConnection *session = [db connectWithConnection:conn
													credentals:testCredential()
											   connectionError:&error];
	MAD_PASS(session != nil, "connected to PostgreSQL");
	MAD_PASS(error == nil, "no connection error");
	if (outDatabase != NULL) {
		*outDatabase = db;
	}
	return session;
}

#pragma mark - Connection

static void testConnectToLocalServerSucceeds(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);
	MAD_PASS(session.isConnected, "session isConnected is YES");
	MAD_PASS(session.pgConn != NULL, "session pgConn is non-NULL");
	[db closeConnection:session];
	MAD_PASS(!session.isConnected, "session isConnected is NO after closeConnection:");
}

static void testConnectionDescriptionMentionsHostAndConnectedState(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);
	NSString *description = [session description];
	MAD_PASS([description containsString:testSettings()[@"host"]], "description mentions host");
	MAD_PASS([description containsString:@"YES"], "description mentions connected state");
	[db closeConnection:session];
}

static void testConnectWithWrongPasswordReportsAuthenticationFailure(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = [[MADDatabasePostgres alloc] init];
	MADDatabaseConnectionPostgres *conn = testConnection();
	MADCredential *badCred = [[MADCredential alloc] initWithUsername:testSettings()[@"user"]
														 andPassword:@"definitely-not-the-password"];
	NSError *error = nil;
	id session = [db connectWithConnection:conn credentals:badCred connectionError:&error];
	MAD_PASS(session == nil, "wrong password returns nil session");
	MAD_PASS(error != nil, "wrong password populates error");
	MAD_PASS_EQUAL(error.domain, @"MADDatabasePostgres", "error domain is MADDatabasePostgres");
}

static void testConnectWithUnknownDatabaseReportsError(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = [[MADDatabasePostgres alloc] init];
	NSDictionary<NSString *, NSString *> *settings = testSettings();
	MADDatabaseConnectionPostgres *conn =
		[MADDatabaseConnectionPostgres connectionWithHost:settings[@"host"]
													 port:[settings[@"port"] integerValue]
											  andDatabase:@"mad_nonexistent_database_xyz"];
	NSError *error = nil;
	id session = [db connectWithConnection:conn credentals:testCredential() connectionError:&error];
	MAD_PASS(session == nil, "unknown database returns nil session");
	MAD_PASS(error != nil, "unknown database populates error");
	MAD_PASS_EQUAL(error.domain, @"MADDatabasePostgres", "error domain is MADDatabasePostgres");
}

#pragma mark - Live Escaping

static void testLiveEscapeLiteralAndIdentifier(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);

	MAD_PASS_EQUAL([session escapeLiteral:@"O'Brien"], @"'O''Brien'", "PQescapeLiteral escapes single quote");
	MAD_PASS_EQUAL([session escapeIdentifier:@"album_id"], @"\"album_id\"", "PQescapeIdentifier quotes identifier");
	MAD_PASS_EQUAL([session escapeIdentifier:@"a\"b"], @"\"a\"\"b\"", "PQescapeIdentifier doubles embedded quote");
	MAD_PASS_EQUAL([db newSafeLiteral:@"AC/DC's Best"], @"'AC/DC''s Best'", "newSafeLiteral uses live connection");

	[db closeConnection:session];
}

#pragma mark - Schema Discovery

static void testGetTablesFromConnectionFindsAllChinookTables(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);

	NSError *error = nil;
	NSArray<MADDatabaseTable *> *tables = [db getTablesFromConnection:session error:&error];
	MAD_PASS(error == nil, "getTablesFromConnection error is nil");
	MAD_PASS(tables != nil, "getTablesFromConnection returned tables");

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
		MAD_PASS([names containsObject:expectedName], "Chinook table is present");
	}
	MAD_PASS(![names containsObject:@"pg_type"], "system catalog tables are excluded");

	[db closeConnection:session];
}

static void testEnumerateTablesFromConnectionStreamsTablesAndHonorsStop(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);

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

	MAD_PASS(completedSuccess, "enumerateTablesFromConnection completed with success");
	MAD_PASS(completedError == nil, "enumerateTablesFromConnection error is nil");
	MAD_PASS(collected.count == 3u, "enumerateTablesFromConnection stopped at 3 tables");

	[db closeConnection:session];
}

static void testGetTablesUsesDelegateCredentials(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = [[MADDatabasePostgres alloc] init];
	db.databaseConnection = testConnection();

	NSDictionary<NSString *, NSString *> *settings = testSettings();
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

	MAD_PASS(ok, "getTables: succeeded");
	MAD_PASS(err == nil, "getTables: error is nil");
	MAD_PASS(tables.count >= 11u, "getTables: found at least 11 Chinook tables");
}

static void testFieldsForTableDiscoversColumnsTypesNullabilityAndPrimaryKey(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);

	NSError *error = nil;
	NSArray<MADDatabaseField *> *invoiceFields = [db fieldsForTable:@"invoice" connection:session error:&error];
	MAD_PASS(error == nil, "fieldsForTable:invoice error is nil");
	MAD_PASS(invoiceFields.count == 9u, "invoice has 9 columns");

	NSMutableDictionary<NSString *, MADDatabaseField *> *byName = [NSMutableDictionary dictionary];
	for (MADDatabaseField *f in invoiceFields) {
		byName[f.name] = f;
	}

	MADDatabaseField *invoiceId = byName[@"invoice_id"];
	MAD_PASS(invoiceId != nil, "invoice_id found");
	MAD_PASS(invoiceId.fieldType == MADDataTypeInteger, "invoice_id is Integer");
	MAD_PASS(invoiceId.primaryKey, "invoice_id is primary key");

	MADDatabaseField *invoiceDate = byName[@"invoice_date"];
	MAD_PASS(invoiceDate != nil, "invoice_date found");
	MAD_PASS(invoiceDate.fieldType == MADDataTypeDateTime, "invoice_date is DateTime");
	MAD_PASS(!invoiceDate.primaryKey, "invoice_date is not primary key");

	MADDatabaseField *billingAddress = byName[@"billing_address"];
	MAD_PASS(billingAddress != nil, "billing_address found");
	MAD_PASS(billingAddress.fieldType == MADDataTypeString, "billing_address is String");
	MAD_PASS(billingAddress.width == 70, "billing_address width is 70");

	MADDatabaseField *total = byName[@"total"];
	MAD_PASS(total != nil, "total found");
	MAD_PASS(total.fieldType == MADDataTypeDecimal, "total is Decimal");
	MAD_PASS(total.width == 10, "total precision is 10");
	MAD_PASS(total.decimals == 2, "total scale is 2");

	NSArray<MADDatabaseField *> *ptFields = [db fieldsForTable:@"playlist_track" connection:session error:&error];
	MAD_PASS(error == nil, "fieldsForTable:playlist_track error is nil");
	MAD_PASS(ptFields.count == 2u, "playlist_track has 2 columns");
	MAD_PASS(ptFields[0].primaryKey && ptFields[1].primaryKey, "composite primary key columns marked");

	[db closeConnection:session];
}

static void testNonPublicSchemaTableDiscoveryAndFields(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);

	PGresult *res = PQexec(session.pgConn,
		"DROP SCHEMA IF EXISTS mad_pg_probe CASCADE;"
		"CREATE SCHEMA mad_pg_probe;"
		"CREATE TABLE mad_pg_probe.metrics ("
		"  metric_id INT PRIMARY KEY,"
		"  label VARCHAR(50) NOT NULL,"
		"  score NUMERIC(8,2)"
		");"
		"INSERT INTO mad_pg_probe.metrics VALUES (1, 'apdex', 98.50);");
	MAD_PASS(PQresultStatus(res) == PGRES_COMMAND_OK, "created mad_pg_probe schema and table");
	PQclear(res);

	@try {
		NSError *error = nil;
		NSArray<MADDatabaseTable *> *tables = [db getTablesFromConnection:session error:&error];
		MAD_PASS(error == nil, "getTablesFromConnection error is nil");
		NSMutableArray<NSString *> *tableNames = [NSMutableArray array];
		for (MADDatabaseTable *t in tables) {
			[tableNames addObject:t.name];
		}
		MAD_PASS([tableNames containsObject:@"mad_pg_probe.metrics"], "non-public table discovered as schema.table");

		NSArray<MADDatabaseField *> *fields = [db fieldsForTable:@"mad_pg_probe.metrics"
													  connection:session
														   error:&error];
		MAD_PASS(error == nil, "fieldsForTable:mad_pg_probe.metrics error is nil");
		MAD_PASS(fields.count == 3u, "mad_pg_probe.metrics has 3 columns");
		MAD_PASS_EQUAL(fields[0].name, @"metric_id", "column 0 is metric_id");
		MAD_PASS(fields[0].primaryKey, "metric_id is primary key");
		MAD_PASS(fields[0].fieldType == MADDataTypeInteger, "metric_id is Integer");
		MAD_PASS_EQUAL(fields[1].name, @"label", "column 1 is label");
		MAD_PASS(fields[1].fieldType == MADDataTypeString, "label is String");
		MAD_PASS(fields[1].width == 50, "label width is 50");
		MAD_PASS_EQUAL(fields[2].name, @"score", "column 2 is score");
		MAD_PASS(fields[2].fieldType == MADDataTypeDecimal, "score is Decimal");
		MAD_PASS(fields[2].width == 8 && fields[2].decimals == 2, "score precision and scale match");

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
		MAD_PASS(ok, "query against schema-qualified table succeeded");
		MAD_PASS([resultTable numberOfRows] == 1u, "resultTable has 1 row");
		MAD_PASS_EQUAL([resultTable objectAtRow:0 column:0], @(1LL), "metric_id is 1");
		MAD_PASS_EQUAL([resultTable objectAtRow:0 column:1], @"apdex", "label is apdex");
		MAD_PASS_EQUAL([resultTable objectAtRow:0 column:2],
					   [NSDecimalNumber decimalNumberWithString:@"98.50"], "score is 98.50");
	} @finally {
		PGresult *cleanup = PQexec(session.pgConn, "DROP SCHEMA IF EXISTS mad_pg_probe CASCADE;");
		PQclear(cleanup);
		[db closeConnection:session];
	}
}

#pragma mark - Query Execution and Data Types

static void testExecuteSQLReadsChinookArtistsAndTracks(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);

	MADDataTable *artists = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	BOOL ok = [db executeSQL:@"SELECT \"artist_id\", \"name\" FROM \"artist\" ORDER BY \"artist_id\""
				   fieldKeys:@[@"artist.artist_id", @"artist.name"]
				onConnection:session
			 intoResultTable:artists
				   withError:&error];
	MAD_PASS(ok, "artist query succeeded");
	MAD_PASS(error == nil, "artist query error is nil");
	MAD_PASS([artists numberOfRows] == 275u, "Chinook has 275 artists");
	MAD_PASS([artists numberOfColumns] == 2u, "result has 2 columns");
	MAD_PASS_EQUAL(artists.columnKeys[0], @"artist.artist_id", "column 0 name uses fieldKeys");
	MAD_PASS_EQUAL(artists.columnKeys[1], @"artist.name", "column 1 name uses fieldKeys");
	MAD_PASS_EQUAL([artists objectAtRow:0 column:0], @(1LL), "artist 1 id is 1");
	MAD_PASS_EQUAL([artists objectAtRow:0 column:1], @"AC/DC", "artist 1 name is AC/DC");

	[db closeConnection:session];
}

static void testExecuteSQLReportsSyntaxError(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);

	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	BOOL ok = [db executeSQL:@"SELECT * FROM definitely_not_a_table_xyz"
				   fieldKeys:nil
				onConnection:session
			 intoResultTable:table
				   withError:&error];
	MAD_PASS(!ok, "invalid query returns NO");
	MAD_PASS(error != nil, "invalid query populates error");
	MAD_PASS_EQUAL(error.domain, @"MADDatabasePostgres", "error domain is MADDatabasePostgres");
	MAD_PASS(error.userInfo[@"PostgresSQLStateKey"] != nil, "error includes PostgresSQLStateKey");

	[db closeConnection:session];
}

static void testExecuteQueryViaDelegateCredentials(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = [[MADDatabasePostgres alloc] init];
	db.databaseConnection = testConnection();

	NSDictionary<NSString *, NSString *> *settings = testSettings();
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
	MAD_PASS(ok, "executeQuery: succeeded");
	MAD_PASS(error == nil, "executeQuery: error is nil");
	MAD_PASS([table numberOfRows] == 5u, "genre LIMIT 5 returned 5 rows");
	MAD_PASS_EQUAL([table objectAtRow:0 column:0], @(1LL), "genre 1 id is 1");
	MAD_PASS_EQUAL([table objectAtRow:0 column:1], @"Rock", "genre 1 name is Rock");
}

static void testExecuteSQLAllPostgresDataTypesRoundTrip(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);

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
		@"decode('48656c6c6f', 'hex') AS col_bytea, "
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
	MAD_PASS(ok, "all-types query succeeded");
	MAD_PASS(error == nil, "all-types query error is nil");
	MAD_PASS([table numberOfRows] == 1u, "all-types query returned 1 row");
	MAD_PASS([table numberOfColumns] == 16u, "all-types query returned 16 columns");

	MAD_PASS_EQUAL([table objectAtRow:0 column:0], @YES, "col_bool is YES");
	MAD_PASS_EQUAL([table objectAtRow:0 column:1], @(12LL), "col_int2 is 12");
	MAD_PASS_EQUAL([table objectAtRow:0 column:2], @(345678LL), "col_int4 is 345678");
	MAD_PASS_EQUAL([table objectAtRow:0 column:3], @(9876543210LL), "col_int8 is 9876543210");
	MAD_PASS(fabs([[table objectAtRow:0 column:4] doubleValue] - 1.5) < 0.0001, "col_float4 is 1.5");
	MAD_PASS(fabs([[table objectAtRow:0 column:5] doubleValue] - 2.75) < 0.0001, "col_float8 is 2.75");
	MAD_PASS_EQUAL([table objectAtRow:0 column:6], [NSDecimalNumber decimalNumberWithString:@"19.99"], "col_numeric is 19.99");

	MAD_PASS_EQUAL([table objectAtRow:0 column:7], @"2026-10-28", "col_date keeps calendar text");
	MAD_PASS_EQUAL([table objectAtRow:0 column:8], @"14:35:20.654321", "col_time keeps fractional seconds");
	MAD_PASS_EQUAL([table objectAtRow:0 column:9], @"2026-10-28T14:35:20.123456", "col_ts keeps fractional seconds");

	MAD_PASS_EQUAL([table objectAtRow:0 column:10], [@"Hello" dataUsingEncoding:NSUTF8StringEncoding], "col_bytea is Hello");
	MAD_PASS_EQUAL([table objectAtRow:0 column:11], @"Chinook", "col_varchar is Chinook");
	MAD_PASS_EQUAL([table objectAtRow:0 column:12], @"PostgreSQL", "col_text is PostgreSQL");
	MAD_PASS_EQUAL([table objectAtRow:0 column:13], @"a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11", "col_uuid matches");
	MAD_PASS_EQUAL([table objectAtRow:0 column:14], @"{\"k\": 1}", "col_jsonb matches");
	MAD_PASS_EQUAL([table objectAtRow:0 column:15], [NSNull null], "col_null is NSNull");

	[db closeConnection:session];
}

#pragma mark - Exact NUMERIC and cancellation

static void testExecuteSQLPreservesExactNumericValues(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);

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
	MAD_PASS(ok, "exact NUMERIC query succeeds");
	MAD_PASS(error == nil, "exact NUMERIC query reports no error");
	MAD_PASS([table numberOfRows] == 1u, "one row returned");
	MAD_PASS([table numberOfColumns] == 5u, "five columns returned");

	NSArray<NSString *> *expected = @[@"1158.38", @"-1158.38", @"0", wide, fraction];
	for (NSUInteger col = 0; col < expected.count; col++) {
		id value = [table objectAtRow:0 column:col];
		MAD_PASS([value isKindOfClass:[NSDecimalNumber class]], "column %lu is an NSDecimalNumber",
				 (unsigned long)col);
		MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)value stringValue]), expected[col], "column %lu keeps its digits",
					   (unsigned long)col);
	}
	MADDataColumn *wideColumn = table.columns[table.columnKeys[3]];
	MAD_PASS(wideColumn.dataPercision == 0, "NUMERIC(38,0) carries scale 0 metadata");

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
		MAD_PASS(!badOK, "out-of-range NUMERIC is rejected");
		MAD_PASS(badError != nil, "rejection carries an error");
		MAD_PASS(badError.code == 4534, "rejection uses the exact-decimal error code");
		MAD_PASS([bad numberOfRows] == 0u, "rejection yields no rows");
	}

	MADDataTable *health = [[MADDataTableVirtual alloc] initWithId:3];
	NSError *healthError = nil;
	BOOL healthy = [db executeSQL:@"SELECT 42 AS answer" fieldKeys:nil onConnection:session
				   intoResultTable:health withError:&healthError];
	MAD_PASS(healthy, "session survives a rejected numeric");
	MAD_PASS(healthError == nil, "health query reports no error");
	MAD_PASS_EQUAL([health objectAtRow:0 column:0], @42, "health query returns 42");

	[db closeConnection:session];
}

static void testExecuteSQLRejectsNonFiniteFloatValuesAndKeepsSessionHealthy(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);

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
		MAD_PASS(!badOK, "non-finite float is rejected");
		MAD_PASS(badError != nil, "rejection carries an error");
		MAD_PASS(badError.code == 4534, "rejection uses the numeric error code");
		MAD_PASS([badError.localizedDescription containsString:@"not a finite number"],
				 "the rejection explains the non-finite float");
		MAD_PASS([bad numberOfRows] == 0u, "rejection yields no rows");
	}

	MADDataTable *health = [[MADDataTableVirtual alloc] initWithId:3];
	NSError *healthError = nil;
	BOOL healthy = [db executeSQL:@"SELECT 42 AS answer" fieldKeys:nil onConnection:session
				   intoResultTable:health withError:&healthError];
	MAD_PASS(healthy, "session survives a rejected float");
	MAD_PASS(healthError == nil, "health query reports no error");
	MAD_PASS_EQUAL([health objectAtRow:0 column:0], @42, "health query returns 42");

	[db closeConnection:session];
}

static void testQueryCancellationInterruptsInFlightQueryAndKeepsSessionHealthy(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);
	MADDatabasePostgres *observerDB = nil;
	MADPostgresConnection *observer = openSessionWithDatabase(&observerDB);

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
	__block NSInteger queryErrorCode = 0;
	__block BOOL finished = NO;
	dispatch_async(dispatch_get_global_queue(0, 0), ^{
		@autoreleasepool {
			NSError *queryError = nil;
			queryOK = [db executeSQL:@"SELECT pg_sleep(5)" fieldKeys:nil onConnection:session
					   intoResultTable:table withError:&queryError];
			queryErrorCode = queryError != nil ? queryError.code : 0;
		}
		finished = YES;
	});

	BOOL sawActiveQuery = NO;
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
	while ([deadline timeIntervalSinceNow] > 0) {
		MADDataTable *activity = [[MADDataTableVirtual alloc] initWithId:2];
		NSError *activityError = nil;
		BOOL activityOK = [observerDB executeSQL:
			@"SELECT COUNT(*) FROM pg_stat_activity WHERE state = 'active' AND pid <> pg_backend_pid() AND query LIKE 'SELECT pg_sleep%'"
			fieldKeys:nil onConnection:observer intoResultTable:activity withError:&activityError];
		if (activityOK && [activity numberOfRows] > 0 && [[activity objectAtRow:0 column:0] integerValue] > 0) {
			sawActiveQuery = YES;
			break;
		}
		[NSThread sleepForTimeInterval:0.02];
	}
	MAD_PASS(sawActiveQuery, "the server reports the pg_sleep query active before cancellation");

	[state lock];
	cancelRequested = YES;
	[state unlock];
	NSDate *cancelStart = [NSDate date];
	BOOL completed = MADWaitForFlag(&finished, 4.0);
	NSTimeInterval elapsed = -[cancelStart timeIntervalSinceNow];
	MAD_PASS(completed, "the cancelled query returns before the timeout");
	MAD_PASS(elapsed < 3.0, "cancellation interrupts the sleep promptly");
	MAD_PASS(!queryOK, "the cancelled query fails");
	MAD_PASS(queryErrorCode == 4534, "the cancellation error code is reported");

	[state lock];
	NSUInteger callsAtReturn = calls;
	[state unlock];
	[NSThread sleepForTimeInterval:0.15];
	[state lock];
	MAD_PASS(calls == callsAtReturn, "the cancellation monitor stops before the query returns");
	[state unlock];

	[state lock];
	cancelRequested = NO;
	[state unlock];
	MADDataTable *after = [[MADDataTableVirtual alloc] initWithId:3];
	NSError *afterError = nil;
	BOOL afterOK = [db executeSQL:@"SELECT 42 AS answer" fieldKeys:nil onConnection:session
				   intoResultTable:after withError:&afterError];
	MAD_PASS(afterOK, "a late cancel does not affect the next query");
	MAD_PASS(afterError == nil, "the next query reports no error");
	MAD_PASS_EQUAL([after objectAtRow:0 column:0], @42, "the next query returns 42");

	[db setQueryCancellationCheck:nil];
	[observerDB closeConnection:observer];
	[db closeConnection:session];
}

static void testQueryCancellationBeforeStartFailsWithoutTouchingTheSession(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);
	[db setQueryCancellationCheck:^BOOL { return YES; }];

	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	NSDate *start = [NSDate date];
	BOOL ok = [db executeSQL:@"SELECT pg_sleep(5)" fieldKeys:nil onConnection:session
			   intoResultTable:table withError:&error];
	NSTimeInterval elapsed = -[start timeIntervalSinceNow];
	MAD_PASS(!ok, "a pre-cancelled query fails");
	MAD_PASS(error != nil && error.code == 4534, "a pre-cancelled query reports cancellation");
	MAD_PASS(elapsed < 1.0, "a pre-cancelled query returns immediately");

	[db setQueryCancellationCheck:nil];
	MADDataTable *after = [[MADDataTableVirtual alloc] initWithId:2];
	NSError *afterError = nil;
	MAD_PASS([db executeSQL:@"SELECT 1 AS answer" fieldKeys:nil onConnection:session
			   intoResultTable:after withError:&afterError], "the session still answers after a pre-cancel");
	MAD_PASS_EQUAL([after objectAtRow:0 column:0], @1, "the session returns its row");
	[db closeConnection:session];
}

#pragma mark - Bound parameters

static void testExecuteSQLWithParametersBindsTypedValues(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);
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
	MAD_PASS(ok, "parameterized select succeeds");
	MAD_PASS(error == nil, "no error is reported");
	MAD_PASS([table numberOfRows] == 1u, "one row is returned");
	MAD_PASS([table numberOfColumns] == keys.count, "all columns are returned");
	MAD_PASS_EQUAL([table objectAtRow:0 column:0], @(LLONG_MIN), "minimum 64-bit integer is exact");
	id decimal = [table objectAtRow:0 column:1];
	MAD_PASS([decimal isKindOfClass:[NSDecimalNumber class]], "decimal comes back as NSDecimalNumber");
	MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)decimal stringValue]),
				   @"12345678901234.123456789012345678", "exact decimal digits survive");
	MAD_PASS_EQUAL([table objectAtRow:0 column:2], text, "unicode text is bound");
	MAD_PASS_EQUAL([table objectAtRow:0 column:3], @YES, "boolean is bound");
	MAD_PASS_EQUAL([table objectAtRow:0 column:4], @"2026-02-28", "date is bound");
	MAD_PASS_EQUAL([table objectAtRow:0 column:5], @"23:59:59.125", "time is bound");
	MAD_PASS_EQUAL([table objectAtRow:0 column:6], @"2026-02-28T23:59:59.125", "timestamp is bound");
	MAD_PASS([[table objectAtRow:0 column:7] isKindOfClass:[NSString class]], "timestamptz is returned");
	MAD_PASS_EQUAL([table objectAtRow:0 column:8], [NSNull null], "null is bound");
	MAD_PASS_EQUAL([table objectAtRow:0 column:9], text, "repeated text value is bound");
	MAD_PASS_EQUAL([table objectAtRow:0 column:10], @YES, "timestamptz offset compares by instant");
	MAD_PASS_EQUAL([table objectAtRow:0 column:11], @YES, "two bound text values compare equal");

	MADDataTable *compare = [[MADDataTableVirtual alloc] initWithId:2];
	NSArray<MADDatabaseParameter *> *compareParameters = @[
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
			  withParameters: compareParameters
				   fieldKeys: @[@"same", @"differs", @"tzeq"]
				onConnection: session
			 intoResultTable: compare
				   withError: &error];
	MAD_PASS(compareOK, "decimal and timestamptz comparison succeeds");
	MAD_PASS_EQUAL([compare objectAtRow:0 column:0], @YES, "identical high precision decimals match");
	MAD_PASS_EQUAL([compare objectAtRow:0 column:1], @NO, "near-tie decimals do not match");
	MAD_PASS_EQUAL([compare objectAtRow:0 column:2], @YES, "offset timestamp matches its UTC instant");
	[db closeConnection:session];
}

static void testExecuteSQLWithParametersInjectionErrorsAndCleanup(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);

	NSString *injection = @"x'; SELECT 1; -- \\ Ünïcode";
	MADDataTable *literal = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	MAD_PASS([db executeSQL:@"SELECT $1::text AS v"
			   withParameters:@[[MADDatabaseParameter textParameterWithValue: injection]]
					fieldKeys:@[@"v"]
				 onConnection:session
			  intoResultTable:literal
					withError:&error], "injection text is bound as a value");
	MAD_PASS_EQUAL([literal objectAtRow:0 column:0], injection, "the injection text round trips exactly");

	MADDataTable *nullTable = [[MADDataTableVirtual alloc] initWithId:2];
	error = nil;
	MAD_PASS([db executeSQL:@"SELECT $1::text IS NULL AS n"
			   withParameters:@[[MADDatabaseParameter nullParameterWithKind: MADDatabaseParameterKindText precision: 0 scale: 0]]
					fieldKeys:@[@"n"]
				 onConnection:session
			  intoResultTable:nullTable
					withError:&error], "null parameter query succeeds");
	MAD_PASS_EQUAL([nullTable objectAtRow:0 column:0], @YES, "NULL binds as SQL NULL");

	MADDataTable *mismatch = [[MADDataTableVirtual alloc] initWithId:3];
	error = nil;
	BOOL mismatchOK = [db executeSQL:@"SELECT $1::int8 AS v, $2::int8 AS w"
				withParameters:@[[MADDatabaseParameter integerParameterWithValue: 987654]]
					 fieldKeys:@[@"v", @"w"]
				  onConnection:session
			   intoResultTable:mismatch
					 withError:&error];
	MAD_PASS(!mismatchOK, "parameter count mismatch fails");
	MAD_PASS(error != nil, "mismatch reports an error");
	MAD_PASS_EQUAL(error.domain, @"MADDatabasePostgres", "mismatch uses the driver domain");

	NSError *nulError = nil;
	MADDataTable *nulTable = [[MADDataTableVirtual alloc] initWithId:4];
	MAD_PASS(![db executeSQL:@"SELECT $1::text AS v"
				withParameters:@[[MADDatabaseParameter textParameterWithValue: @"SECRETNUL\0tail"]]
					 fieldKeys:@[@"v"]
				  onConnection:session
			   intoResultTable:nulTable
					 withError:&nulError], "embedded NUL text is rejected");
	MAD_PASS(nulError != nil, "NUL rejection reports an error");
	MAD_PASS([nulError.localizedDescription rangeOfString: @"SECRETNUL"].location == NSNotFound,
			 "NUL error does not echo the value");

	unichar lone = 0xD800;
	NSString *badText = [NSString stringWithCharacters: &lone length: 1];
	BOOL surrogateConstructible = badText != nil &&
		[badText lengthOfBytesUsingEncoding: NSUTF8StringEncoding] == 0;
	if (surrogateConstructible) {
		NSError *utf8Error = nil;
		MADDataTable *utf8Table = [[MADDataTableVirtual alloc] initWithId:5];
		MAD_PASS(![db executeSQL:@"SELECT $1::text AS v"
					withParameters:@[[MADDatabaseParameter textParameterWithValue: badText]]
						 fieldKeys:@[@"v"]
					  onConnection:session
				   intoResultTable:utf8Table
						 withError:&utf8Error], "invalid UTF-8 text is rejected");
		MAD_PASS(utf8Error != nil, "invalid UTF-8 reports an error");
	} else {
		MAD_NEED_IF(NO, @"GNUstep NSString cannot represent an unpaired surrogate as invalid UTF-8; covered on Apple");
	}

	MADDataTable *after = [[MADDataTableVirtual alloc] initWithId:6];
	error = nil;
	MAD_PASS([db executeSQL:@"SELECT $1::int8 AS answer"
			   withParameters:@[[MADDatabaseParameter integerParameterWithValue: 42]]
					fieldKeys:@[@"answer"]
				 onConnection:session
			  intoResultTable:after
					withError:&error], "the session still answers after failed bindings");
	MAD_PASS(error == nil, "the later query reports no error");
	MAD_PASS_EQUAL([after objectAtRow:0 column:0], @42, "the later query returns its value");
	[db closeConnection:session];
}

static void testExecuteSQLWithParametersCancellationStopsTheStatement(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);
	NSTimeInterval deadline = [NSDate timeIntervalSinceReferenceDate] + 0.2;
	[db setQueryCancellationCheck:^BOOL {
		return [NSDate timeIntervalSinceReferenceDate] > deadline;
	}];
	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	NSDate *start = [NSDate date];
	BOOL ok = [db executeSQL:@"SELECT pg_sleep(5), $1::int8 AS n"
			  withParameters:@[[MADDatabaseParameter integerParameterWithValue: 7]]
				   fieldKeys:@[@"s", @"n"]
				onConnection:session
			 intoResultTable:table
				   withError:&error];
	NSTimeInterval elapsed = -[start timeIntervalSinceNow];
	MAD_PASS(!ok, "a cancelled parameterized query fails");
	MAD_PASS(error != nil && error.code == 4534, "cancellation reports the cancel error");
	MAD_PASS(elapsed < 3.0, "cancellation returns promptly");
	[db setQueryCancellationCheck:nil];
	MADDataTable *after = [[MADDataTableVirtual alloc] initWithId:2];
	error = nil;
	MAD_PASS([db executeSQL:@"SELECT $1::int8 AS n"
			   withParameters:@[[MADDatabaseParameter integerParameterWithValue: 9]]
					fieldKeys:@[@"n"]
				 onConnection:session
			  intoResultTable:after
					withError:&error], "the session answers after parameterized cancellation");
	MAD_PASS_EQUAL([after objectAtRow:0 column:0], @9, "the later query returns its value");
	[db closeConnection:session];
}

static void testExecuteSQLStreamsLargeResult(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);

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
	MAD_PASS(ok, "streamed large query succeeds");
	MAD_PASS(error == nil, "streamed large query has no error");
	MAD_PASS([table numberOfRows] == 500u, "streamed large query returns 500 rows");
	MAD_PASS([table numberOfColumns] == 4u, "streamed large query returns 4 columns");
	MAD_PASS_EQUAL(table.columnKeys[0], @"r.n", "fieldKeys name column 0");
	MAD_PASS_EQUAL([table objectAtRow:0 column:0], @(1LL), "first n is 1");
	MAD_PASS_EQUAL([table objectAtRow:499 column:0], @(500LL), "last n is 500");
	id firstHalf = [table objectAtRow:0 column:1];
	id lastHalf = [table objectAtRow:499 column:1];
	MAD_PASS([firstHalf isKindOfClass:[NSDecimalNumber class]], "first half is NSDecimalNumber");
	MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)firstHalf stringValue]), @"0.5", "first half is 0.5");
	MAD_PASS_EQUAL(MADDecimalCanonicalString([(NSDecimalNumber *)lastHalf stringValue]), @"250", "last half is 250");
	MAD_PASS_EQUAL([table objectAtRow:0 column:2], @"row-1", "first label");
	MAD_PASS_EQUAL([table objectAtRow:499 column:2], @"row-500", "last label");
	MAD_PASS_EQUAL([table objectAtRow:0 column:3], [NSData dataWithBytes:"\0\0\0\1" length:4], "first blob");
	MAD_PASS_EQUAL([table objectAtRow:499 column:3], [NSData dataWithBytes:"\0\0\1\xf4" length:4], "last blob");

	[db closeConnection:session];
}

static void testExecuteSQLStreamsZeroRowResultWithColumnMetadata(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);

	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	BOOL ok = [db executeSQL:@"SELECT 1::int4 AS a, CAST('x' AS text) AS b WHERE false"
				   fieldKeys:@[@"z.a", @"z.b"]
				onConnection:session
			 intoResultTable:table
				   withError:&error];
	MAD_PASS(ok, "zero-row query succeeds");
	MAD_PASS(error == nil, "zero-row query has no error");
	MAD_PASS([table numberOfRows] == 0u, "zero-row query returns no rows");
	MAD_PASS([table numberOfColumns] == 2u, "zero-row query still reports two columns");
	MAD_PASS_EQUAL(table.columnKeys, (@[@"z.a", @"z.b"]), "zero-row query keeps fieldKeys");
	MADDataColumn *colA = table.columns[table.columnKeys[0]];
	MADDataColumn *colB = table.columns[table.columnKeys[1]];
	MAD_PASS(colA.type == MADDataTypeInteger, "zero-row column 0 is integer");
	MAD_PASS(colB.type == MADDataTypeString, "zero-row column 1 is string");

	[db closeConnection:session];
}

static void testExecuteSQLMultipleStatementsReturnLastResult(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);

	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	BOOL ok = [db executeSQL:@"SELECT 1 AS a, 'first' AS b; SELECT 2 AS c"
				   fieldKeys:nil
				onConnection:session
			 intoResultTable:table
				   withError:&error];
	MAD_PASS(ok, "multi-statement query succeeds");
	MAD_PASS(error == nil, "multi-statement query has no error");
	MAD_PASS([table numberOfRows] == 1u, "multi-statement query returns the last result row");
	MAD_PASS([table numberOfColumns] == 1u, "multi-statement query returns the last result column");
	MAD_PASS_EQUAL(table.columnKeys, (@[@"c"]), "multi-statement query returns the last column name");
	MAD_PASS_EQUAL([table objectAtRow:0 column:0], @(2LL), "multi-statement query returns the last value");

	[db closeConnection:session];
}

static void testExecuteSQLErrorAfterPartialDeliveryFailsAndKeepsSessionHealthy(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);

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
	MAD_PASS(!ok, "mid-stream error fails the execution");
	MAD_PASS(error != nil, "mid-stream error carries an error");
	MAD_PASS_EQUAL(error.domain, @"MADDatabasePostgres", "mid-stream error domain");
	MAD_PASS(error.code == 4534, "mid-stream error code is 4534");
	MAD_PASS_EQUAL(error.userInfo[@"PostgresSQLStateKey"], @"22012", "mid-stream error keeps SQLSTATE 22012");
	MAD_PASS([table numberOfRows] > 0u, "rows were streamed before the error");

	MADDataTable *health = [[MADDataTableVirtual alloc] initWithId:2];
	NSError *healthError = nil;
	BOOL healthy = [db executeSQL:@"SELECT 42 AS answer"
						 fieldKeys:nil
					  onConnection:session
				   intoResultTable:health
						 withError:&healthError];
	MAD_PASS(healthy, "session survives a mid-stream error");
	MAD_PASS(healthError == nil, "session health query has no error");
	MAD_PASS_EQUAL([health objectAtRow:0 column:0], @42, "session health query returns 42");

	[db closeConnection:session];
}

static void testExecuteSQLCancellationDuringStreamingKeepsSessionHealthy(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);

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
	MAD_PASS(!ok, "streaming cancellation fails the execution");
	MAD_PASS(error != nil, "streaming cancellation carries an error");
	MAD_PASS(error.code == 4534, "streaming cancellation error code");
	MAD_PASS_EQUAL(error.userInfo[@"PostgresSQLStateKey"], @"57014", "streaming cancellation SQLSTATE");
	MAD_PASS(elapsed < 3.0, "streaming cancellation returns promptly");
	MAD_PASS([table numberOfRows] > 0u, "rows were streamed before cancellation");

	[db setQueryCancellationCheck:nil];
	MADDataTable *health = [[MADDataTableVirtual alloc] initWithId:2];
	NSError *healthError = nil;
	BOOL healthy = [db executeSQL:@"SELECT 7 AS answer"
						 fieldKeys:nil
					  onConnection:session
				   intoResultTable:health
						 withError:&healthError];
	MAD_PASS(healthy, "session survives streaming cancellation");
	MAD_PASS(healthError == nil, "post-cancel health query has no error");
	MAD_PASS_EQUAL([health objectAtRow:0 column:0], @7, "post-cancel health query returns 7");

	[db closeConnection:session];
}

static void testExecuteSQLWithParametersStreamsMultipleRows(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);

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
	MAD_PASS(ok, "parameterized streamed query succeeds");
	MAD_PASS(error == nil, "parameterized streamed query has no error");
	MAD_PASS([table numberOfRows] == 300u, "parameterized streamed query returns 300 rows");
	MAD_PASS([table numberOfColumns] == 3u, "parameterized streamed query returns 3 columns");
	MAD_PASS_EQUAL([table objectAtRow:0 column:0], @(1LL), "parameterized stream first n");
	MAD_PASS_EQUAL([table objectAtRow:0 column:1], @"bound", "parameterized stream label");
	MAD_PASS_EQUAL([table objectAtRow:0 column:2], @(101LL), "parameterized stream first total");
	MAD_PASS_EQUAL([table objectAtRow:299 column:2], @(400LL), "parameterized stream last total");

	[db closeConnection:session];
}

static void testExecuteSQLWithParametersErrorAfterPartialDeliveryFailsAndKeepsSessionHealthy(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);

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
	MAD_PASS(!ok, "parameterized mid-stream error fails");
	MAD_PASS(error != nil, "parameterized mid-stream error carries an error");
	MAD_PASS(error.code == 4534, "parameterized mid-stream error code");
	MAD_PASS_EQUAL(error.userInfo[@"PostgresSQLStateKey"], @"22012", "parameterized mid-stream SQLSTATE");
	MAD_PASS([table numberOfRows] > 0u, "parameterized rows were streamed before error");

	MADDataTable *health = [[MADDataTableVirtual alloc] initWithId:2];
	NSArray<MADDatabaseParameter *> *answerParameters = @[[MADDatabaseParameter integerParameterWithValue:9]];
	NSError *healthError = nil;
	BOOL healthy = [db executeSQL:@"SELECT $1::int8 AS n"
				  withParameters:answerParameters
					   fieldKeys:@[@"n"]
					onConnection:session
				 intoResultTable:health
					   withError:&healthError];
	MAD_PASS(healthy, "session survives parameterized mid-stream error");
	MAD_PASS(healthError == nil, "parameterized health query has no error");
	MAD_PASS_EQUAL([health objectAtRow:0 column:0], @9, "parameterized health query returns 9");

	[db closeConnection:session];
}

static void testExecuteSQLUnsupportedCOPYResultFailsAndKeepsSessionHealthy(void) {
	REQUIRE_SERVER();
	MADDatabasePostgres *db = nil;
	MADPostgresConnection *session = openSessionWithDatabase(&db);

	MADDataTable *table = [[MADDataTableVirtual alloc] initWithId:1];
	NSError *error = nil;
	BOOL ok = [db executeSQL:@"COPY (SELECT 1) TO STDOUT"
				   fieldKeys:nil
				onConnection:session
			 intoResultTable:table
				   withError:&error];
	MAD_PASS(!ok, "COPY TO STDOUT is refused");
	MAD_PASS(error != nil, "COPY refusal carries an error");
	MAD_PASS(error.code == 4534, "COPY refusal error code");

	MADDataTable *health = [[MADDataTableVirtual alloc] initWithId:2];
	NSError *healthError = nil;
	BOOL healthy = [db executeSQL:@"SELECT 12 AS answer"
						 fieldKeys:nil
					  onConnection:session
				   intoResultTable:health
						 withError:&healthError];
	MAD_PASS(healthy, "session survives COPY cleanup");
	MAD_PASS(healthError == nil, "COPY cleanup health query has no error");
	MAD_PASS_EQUAL([health objectAtRow:0 column:0], @12, "COPY cleanup health query returns 12");

	[db closeConnection:session];
}

MAD_TEST_MAIN("MADPostgresLiveTests",
	MAD_TEST(testConnectToLocalServerSucceeds),
	MAD_TEST(testConnectionDescriptionMentionsHostAndConnectedState),
	MAD_TEST(testConnectWithWrongPasswordReportsAuthenticationFailure),
	MAD_TEST(testConnectWithUnknownDatabaseReportsError),
	MAD_TEST(testLiveEscapeLiteralAndIdentifier),
	MAD_TEST(testGetTablesFromConnectionFindsAllChinookTables),
	MAD_TEST(testEnumerateTablesFromConnectionStreamsTablesAndHonorsStop),
	MAD_TEST(testGetTablesUsesDelegateCredentials),
	MAD_TEST(testFieldsForTableDiscoversColumnsTypesNullabilityAndPrimaryKey),
	MAD_TEST(testNonPublicSchemaTableDiscoveryAndFields),
	MAD_TEST(testExecuteSQLReadsChinookArtistsAndTracks),
	MAD_TEST(testExecuteSQLReportsSyntaxError),
	MAD_TEST(testExecuteQueryViaDelegateCredentials),
	MAD_TEST(testExecuteSQLAllPostgresDataTypesRoundTrip),
	MAD_TEST(testExecuteSQLPreservesExactNumericValues),
	MAD_TEST(testExecuteSQLRejectsNonFiniteFloatValuesAndKeepsSessionHealthy),
	MAD_TEST(testQueryCancellationInterruptsInFlightQueryAndKeepsSessionHealthy),
	MAD_TEST(testQueryCancellationBeforeStartFailsWithoutTouchingTheSession),
	MAD_TEST(testExecuteSQLWithParametersBindsTypedValues),
	MAD_TEST(testExecuteSQLWithParametersInjectionErrorsAndCleanup),
	MAD_TEST(testExecuteSQLWithParametersCancellationStopsTheStatement),
	MAD_TEST(testExecuteSQLStreamsLargeResult),
	MAD_TEST(testExecuteSQLStreamsZeroRowResultWithColumnMetadata),
	MAD_TEST(testExecuteSQLMultipleStatementsReturnLastResult),
	MAD_TEST(testExecuteSQLErrorAfterPartialDeliveryFailsAndKeepsSessionHealthy),
	MAD_TEST(testExecuteSQLCancellationDuringStreamingKeepsSessionHealthy),
	MAD_TEST(testExecuteSQLWithParametersStreamsMultipleRows),
	MAD_TEST(testExecuteSQLWithParametersErrorAfterPartialDeliveryFailsAndKeepsSessionHealthy),
	MAD_TEST(testExecuteSQLUnsupportedCOPYResultFailsAndKeepsSessionHealthy));
