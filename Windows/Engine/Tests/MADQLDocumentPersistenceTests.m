//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLDocumentPersistenceTests.m
//  MADTests
//
//  Revision-5 MADQL document persistence: store revisions and transactional
//  migration, marker/capability compatibility, structural validation,
//  canonical emission and execution preservation, compatible re-application
//  and layout identity, parameter/credential hygiene, and document refresh
//  publication.
//
//  Everything here runs offline against temporary SQLite files.
//

#if __APPLE__
#import <XCTest/XCTest.h>
#else
#import "MADTestSupport.h"
#include <stdio.h>
#endif
#import <sqlite3.h>
#include <string.h>

#import <MAD/MADQLDocumentPersistence.h>
#import <MAD/MADQLDocumentAuthoring.h>
#import <MAD/MADQLDocumentRefresh.h>
#import <MAD/MADQLStatement.h>
#import <MAD/MADQLBinding.h>
#import <MAD/MADQLSource.h>
#import <MAD/MADQLCheck.h>
#import <MAD/MADQLError.h>
#import <MAD/MADQLExecutor.h>
#import <MAD/MADQueryResult.h>
#import <MAD/MADRefreshTelemetry.h>
#import <MAD/MADArchiveManager.h>
#import <MAD/MADConstants.h>
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADDocumentStore.h>
#import <MAD/MADStore.h>
#import <MAD/MADStoreSchema.h>
#import <MAD/MADDatabaseConnection+Constructor.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqStoreContext.h>
#import <MAD/RptqDocumentElement.h>
#import <MAD/RptqDocumentElementLabelDataField.h>
#import <MAD/RptqDocumentElementLabel.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQueryField.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabaseSchemaTable.h>
#import <MADAPI/MADDatabaseConnection.h>
#import <MADFoundation/MADSHA256.h>
#import <MADFoundation/MADCredential.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADDataType.h>
#import <MADSqlite3/MADDataTableFast.h>

#if __APPLE__
#define MADQP_CHECK(condition, message) XCTAssertTrue((condition), @"%s", message)
#define MADQP_FALSE(condition, message) XCTAssertFalse((condition), @"%s", message)
#define MADQP_EQ_INT(actual, expected, message) \
	XCTAssertEqual((long long)(actual), (long long)(expected), @"%s", message)
#define MADQP_EQ_UINT(actual, expected, message) \
	XCTAssertEqual((unsigned long long)(actual), (unsigned long long)(expected), @"%s", message)
#define MADQP_EQ_ID(actual, expected, message) \
	XCTAssertEqualObjects((actual), (expected), @"%s", message)
#else
#define MADQP_CHECK(condition, message) MAD_PASS((condition), "%s", message)
#define MADQP_FALSE(condition, message) MAD_PASS(!(condition), "%s", message)
#define MADQP_EQ_INT(actual, expected, message) do { \
	long long _madqpActual = (long long)(actual); \
	long long _madqpExpected = (long long)(expected); \
	MAD_PASS(_madqpActual == _madqpExpected, "%s", message); \
	if (_madqpActual != _madqpExpected) \
		fprintf(stderr, "        got %lld expected %lld\n", _madqpActual, _madqpExpected); \
} while (0)
#define MADQP_EQ_UINT(actual, expected, message) do { \
	unsigned long long _madqpActual = (unsigned long long)(actual); \
	unsigned long long _madqpExpected = (unsigned long long)(expected); \
	MAD_PASS(_madqpActual == _madqpExpected, "%s", message); \
	if (_madqpActual != _madqpExpected) \
		fprintf(stderr, "        got %llu expected %llu\n", _madqpActual, _madqpExpected); \
} while (0)
#define MADQP_EQ_ID(actual, expected, message) do { \
	id _madqpActual = (actual); \
	id _madqpExpected = (expected); \
	BOOL _madqpEqual = (_madqpActual == _madqpExpected) || [_madqpActual isEqual:_madqpExpected]; \
	MAD_PASS(_madqpEqual, "%s", message); \
	if (!_madqpEqual) fprintf(stderr, "        got %s, expected %s\n", \
		[[_madqpActual description] UTF8String] ?: "(null)", \
		[[_madqpExpected description] UTF8String] ?: "(null)"); \
} while (0)
#endif

#pragma mark - Temporary files and SQLite helpers

static NSURL *MADQPNewRootDirectory(void) {
	NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"madql-document-tests-%@", [NSUUID UUID].UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: path
							  withIntermediateDirectories: YES
											   attributes: nil
													error: NULL];
	return [NSURL fileURLWithPath: path isDirectory: YES];
}

static void MADQPRemoveURL(NSURL *url) {
	if (url != nil) [[NSFileManager defaultManager] removeItemAtURL: url error: NULL];
}

static const char *MADQPSQLitePath(NSURL *url) {
#if defined(_WIN32)
	return url.path.UTF8String;
#else
	return url.path.fileSystemRepresentation;
#endif
}

static BOOL MADQPSQLiteExec(NSURL *url, NSString *sql) {
	sqlite3 *database = NULL;
	if (sqlite3_open_v2(MADQPSQLitePath(url), &database,
						SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, NULL) != SQLITE_OK) {
		if (database != NULL) sqlite3_close(database);
		return NO;
	}
	char *message = NULL;
	int status = sqlite3_exec(database, sql.UTF8String, NULL, NULL, &message);
	if (status != SQLITE_OK) {
		fprintf(stderr, "MADQPSQLiteExec failed: %s\nSQL: %s\n", message ?: "unknown", sql.UTF8String);
	}
	if (message != NULL) sqlite3_free(message);
	sqlite3_close(database);
	return status == SQLITE_OK;
}

static BOOL MADQPCreateSQLite(NSURL *url, NSArray<NSString *> *statements) {
	sqlite3 *database = NULL;
	if (sqlite3_open_v2(MADQPSQLitePath(url), &database,
						SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, NULL) != SQLITE_OK) {
		if (database != NULL) sqlite3_close(database);
		return NO;
	}
	BOOL ok = YES;
	for (NSString *sql in statements) {
		char *message = NULL;
		if (sqlite3_exec(database, sql.UTF8String, NULL, NULL, &message) != SQLITE_OK) {
			if (message != NULL) fprintf(stderr, "SQLite fixture error: %s\n", message);
			ok = NO;
		}
		if (message != NULL) sqlite3_free(message);
		if (!ok) break;
	}
	sqlite3_close(database);
	return ok;
}

static NSArray<NSDictionary<NSString *, id> *> *MADQPSQLiteRows(NSURL *url, NSString *sql) {
	NSMutableArray<NSDictionary<NSString *, id> *> *rows = [NSMutableArray array];
	sqlite3 *database = NULL;
	if (sqlite3_open_v2(MADQPSQLitePath(url), &database, SQLITE_OPEN_READONLY, NULL) != SQLITE_OK) {
		if (database != NULL) sqlite3_close(database);
		return rows;
	}
	sqlite3_stmt *statement = NULL;
	if (sqlite3_prepare_v2(database, sql.UTF8String, -1, &statement, NULL) == SQLITE_OK) {
		while (sqlite3_step(statement) == SQLITE_ROW) {
			int count = sqlite3_column_count(statement);
			NSMutableDictionary<NSString *, id> *row = [NSMutableDictionary dictionaryWithCapacity: (NSUInteger)count];
			for (int column = 0; column < count; column++) {
				const char *rawName = sqlite3_column_name(statement, column);
				NSString *key = rawName != NULL ? [NSString stringWithUTF8String: rawName]
												: [NSString stringWithFormat: @"c%d", column];
				int type = sqlite3_column_type(statement, column);
				id value = [NSNull null];
				if (type == SQLITE_INTEGER) {
					value = @(sqlite3_column_int64(statement, column));
				} else if (type == SQLITE_FLOAT) {
					value = @(sqlite3_column_double(statement, column));
				} else if (type == SQLITE_TEXT) {
					const unsigned char *bytes = sqlite3_column_text(statement, column);
					int length = sqlite3_column_bytes(statement, column);
					value = (bytes != NULL && length >= 0)
						? [[NSString alloc] initWithBytes: bytes length: (NSUInteger)length encoding: NSUTF8StringEncoding]
						: @"";
					if (value == nil) value = @"";
				} else if (type == SQLITE_BLOB) {
					const void *bytes = sqlite3_column_blob(statement, column);
					int length = sqlite3_column_bytes(statement, column);
					value = (bytes != NULL && length > 0) ? [NSData dataWithBytes: bytes length: (NSUInteger)length]
														   : [NSData data];
				}
				row[key] = value;
			}
			[rows addObject: row];
		}
	}
	sqlite3_finalize(statement);
	sqlite3_close(database);
	return rows;
}

static id MADQPSQLiteScalar(NSURL *url, NSString *sql) {
	NSArray<NSDictionary<NSString *, id> *> *rows = MADQPSQLiteRows(url, sql);
	if (rows.count == 0) return nil;
	NSDictionary<NSString *, id> *row = rows.firstObject;
	if (row.count == 0) return nil;
	id value = row.allValues.firstObject;
	return value == [NSNull null] ? nil : value;
}

static long long MADQPSQLiteInt(NSURL *url, NSString *sql) {
	id value = MADQPSQLiteScalar(url, sql);
	return [value isKindOfClass: [NSNumber class]] ? [(NSNumber *)value longLongValue] : -1;
}

static BOOL MADQPSQLiteTableExists(NSURL *url, NSString *table) {
	NSString *sql = [NSString stringWithFormat:
		@"SELECT name AS v FROM sqlite_master WHERE type = 'table' AND name = '%@';", table];
	return MADQPSQLiteRows(url, sql).count > 0;
}

static BOOL MADQPSQLiteTableHasColumn(NSURL *url, NSString *table, NSString *column) {
	NSArray<NSDictionary<NSString *, id> *> *columns = MADQPSQLiteRows(url,
		[NSString stringWithFormat: @"PRAGMA table_info(\"%@\");", table]);
	for (NSDictionary<NSString *, id> *row in columns) {
		if ([row[@"name"] isEqualToString: column]) return YES;
	}
	return NO;
}

static NSArray<NSDictionary<NSString *, id> *> *MADQPSQLiteSchemaRows(NSURL *url) {
	return MADQPSQLiteRows(url,
		@"SELECT type AS kind, name AS name, COALESCE(sql, '') AS sql "
		@"FROM sqlite_master ORDER BY type, name;");
}

// The eleven revision-5 extension tables.
static NSArray<NSString *> *MADQPExtensionTableNames(void) {
	return @[
		@"RptqMADQLProgram", @"RptqMADQLSource", @"RptqMADQLParameter",
		@"RptqMADQLQueryNode", @"RptqMADQLSelectItem", @"RptqMADQLRelation",
		@"RptqMADQLExpression", @"RptqMADQLExpressionArgument", @"RptqMADQLNamePath",
		@"RptqMADQLOrderKey", @"RptqMADQLOutput",
	];
}

static NSUInteger MADQPExtensionTableCount(NSURL *storeURL) {
	NSUInteger count = 0;
	for (NSString *table in MADQPExtensionTableNames()) {
		if (MADQPSQLiteTableExists(storeURL, table)) count++;
	}
	return count;
}

#pragma mark - Archive helpers

static BOOL MADQPArchiveGuts(NSURL *guts, NSURL *archiveURL,
							 BOOL composed, BOOL madql, NSError **error) {
	MADArchiveManager *manager = [[MADArchiveManager alloc] initWithFileWrapperURL: guts archiveURL: archiveURL];
	manager.composed = composed;
	manager.madql = madql;
	manager.reproducible = YES;
	manager.checkpointed = YES;
	return [manager archive: YES error: error];
}

static NSURL *MADQPUnpackGuts(NSURL *archiveURL, NSURL *root, NSString *label, NSError **error) {
	NSURL *parent = [root URLByAppendingPathComponent:
		[NSString stringWithFormat: @"%@-%@", label, [NSUUID UUID].UUIDString] isDirectory: YES];
	[[NSFileManager defaultManager] createDirectoryAtURL: parent
							 withIntermediateDirectories: YES
											  attributes: nil
												   error: NULL];
	NSURL *guts = [parent URLByAppendingPathComponent: @"guts" isDirectory: YES];
	MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL: guts archiveURL: archiveURL];
	if (![reader unarchiveWithError: error]) return nil;
	return guts;
}

static NSURL *MADQPStoreURLForGuts(NSURL *guts) {
	return [[guts URLByAppendingPathComponent: @"StoreContent" isDirectory: YES]
		URLByAppendingPathComponent: @"store.sqlite" isDirectory: NO];
}

static NSDictionary *MADQPRequirementsRecord(NSURL *guts) {
	NSURL *url = [guts URLByAppendingPathComponent: @"requirements.plist" isDirectory: NO];
	id record = [NSDictionary dictionaryWithContentsOfURL: url];
	return [record isKindOfClass: [NSDictionary class]] ? record : nil;
}

static NSData *MADQPArchiveHeader(NSURL *url) {
	NSData *data = MADFileFormatReadHeaderAtURL(url, NULL);
	return data.length >= MADFileFormatHeaderLength ? data : nil;
}

static NSInteger MADQPArchiveMinorVersion(NSURL *url) {
	NSData *header = MADQPArchiveHeader(url);
	if (header == nil) return -1;
	const uint8_t *bytes = (const uint8_t *)header.bytes;
	return (NSInteger)(bytes[10] | (bytes[11] << 8));
}

static NSInteger MADQPArchiveMajorVersion(NSURL *url) {
	NSData *header = MADQPArchiveHeader(url);
	if (header == nil) return -1;
	const uint8_t *bytes = (const uint8_t *)header.bytes;
	return (NSInteger)(bytes[8] | (bytes[9] << 8));
}

#pragma mark - Source schema fixtures

static MADQLSourceSchemaField *MADQPField(NSString *name, NSString *typeName, int16_t scale, BOOL primaryKey) {
	MADQLSourceSchemaField *field = [[MADQLSourceSchemaField alloc] init];
	field.name = name;
	field.typeName = typeName;
	field.nativeType = 0;
	field.width = 0;
	field.scale = scale;
	field.primaryKey = primaryKey;
	return field;
}

static MADQLSourceSchemaTable *MADQPTable(NSString *name, NSArray<MADQLSourceSchemaField *> *fields) {
	MADQLSourceSchemaTable *table = [[MADQLSourceSchemaTable alloc] init];
	table.nameComponents = @[ name ];
	table.fields = fields;
	return table;
}

static MADQLSourceSchema *MADQPSchema(NSArray<MADQLSourceSchemaTable *> *tables) {
	MADQLSourceSchema *schema = [[MADQLSourceSchema alloc] init];
	schema.tables = tables;
	return schema;
}

@interface MADQPSourceCatalog : NSObject <MADQLSourceCatalog>
@property (copy, nonatomic) NSDictionary<NSString *, NSArray<MADQLTableInfo *> *> *tablesBySource;
@end

@implementation MADQPSourceCatalog

- (nullable NSArray<MADQLTableInfo *> *)tablesForSourceNamed:(NSString *)name error:(NSError **)error {
	NSArray<MADQLTableInfo *> *tables = self.tablesBySource[name];
	if (tables == nil && error != NULL) {
		*error = [NSError errorWithDomain: @"MADQLDocumentPersistenceTests"
									 code: 1
								 userInfo: @{ NSLocalizedDescriptionKey:
			[NSString stringWithFormat: @"No catalog for source '%@'.", name] }];
	}
	return tables;
}

+ (instancetype)catalogForSchemas:(NSDictionary<NSString *, MADQLSourceSchema *> *)schemas {
	MADQPSourceCatalog *catalog = [[MADQPSourceCatalog alloc] init];
	NSMutableDictionary<NSString *, NSArray<MADQLTableInfo *> *> *tablesBySource = [NSMutableDictionary dictionary];
	for (NSString *sourceName in schemas) {
		MADQLSourceSchema *schema = schemas[sourceName];
		NSMutableArray<MADQLTableInfo *> *tables = [NSMutableArray array];
		for (MADQLSourceSchemaTable *schemaTable in schema.tables) {
			NSMutableArray<MADQLFieldInfo *> *fields = [NSMutableArray array];
			for (MADQLSourceSchemaField *schemaField in schemaTable.fields) {
				MADQueryValueKind kind = MADQueryValueKindForTypeName(schemaField.typeName);
				NSString *typeName = schemaField.typeName;
				if (kind == MADQueryValueKindNumber && schemaField.scale > 0) {
					typeName = [NSString stringWithFormat: @"%@(38,%d)", typeName, (int)schemaField.scale];
				}
				[fields addObject: [[MADQLFieldInfo alloc] initWithName: schemaField.name
															   typeName: typeName
																   kind: kind]];
			}
			[tables addObject: [[MADQLTableInfo alloc] initWithName: schemaTable.displayName fields: fields]];
		}
		tablesBySource[sourceName] = tables;
	}
	catalog.tablesBySource = tablesBySource;
	return catalog;
}

@end

@interface MADQPFixture : NSObject
@property (strong, nonatomic) NSURL *root;
@property (strong, nonatomic) NSURL *alphaURL;
@property (strong, nonatomic) NSURL *betaURL;
@property (copy, nonatomic) NSDictionary<NSString *, MADQLSourceDescriptor *> *descriptors;
@property (copy, nonatomic) NSDictionary<NSString *, MADQLSourceSchema *> *schemas;
@end

@implementation MADQPFixture

+ (instancetype)standardFixtureInRoot:(NSURL *)root {
	MADQPFixture *fixture = [[MADQPFixture alloc] init];
	fixture.root = root;
	NSURL *alpha = [root URLByAppendingPathComponent: @"alpha.sqlite" isDirectory: NO];
	NSURL *beta = [root URLByAppendingPathComponent: @"beta.sqlite" isDirectory: NO];
	fixture.alphaURL = alpha;
	fixture.betaURL = beta;
	NSArray<NSString *> *alphaStatements = @[
		@"CREATE TABLE Orders(OrderId INTEGER PRIMARY KEY, OrderCode TEXT, Amount NUMERIC(12,2), Paid INTEGER, Note TEXT, AccountId INTEGER);",
		@"CREATE TABLE Lines(LineId INTEGER PRIMARY KEY, OrderId INTEGER, Item TEXT, Qty INTEGER, LineTotal NUMERIC(12,2));",
		@"CREATE TABLE \"Order.Table\"(\"total.amount\" NUMERIC(10,2), \"select\" TEXT);",
		[NSString stringWithFormat: @"%@%@",
			@"INSERT INTO Orders VALUES (1,'A-100',250.50,1,NULL,100),(2,'A-200',100.00,0,'',100),",
			@"(3,'A-300',NULL,NULL,'note',200),(4,'A-400',50.25,1,NULL,300),(5,'A-200',75.00,0,NULL,100);"],
		[NSString stringWithFormat: @"%@%@",
			@"INSERT INTO Lines VALUES (1,1,'Bolt',1,50.00),(2,1,'Nut',2,120.00),(3,2,'Gasket',1,25.00),",
			@"(4,3,'Tape',1,15.00),(5,4,'Clip',1,5.00),(6,5,'Pin',1,7.00);"],
		@"INSERT INTO \"Order.Table\" VALUES (12.50,'yes');",
	];
	NSArray<NSString *> *betaStatements = @[
		@"CREATE TABLE Accounts(AccountId INTEGER PRIMARY KEY, Email TEXT);",
		[NSString stringWithFormat: @"%@%@",
			@"INSERT INTO Accounts VALUES (100,'north@example.invalid'),(200,'south@example.invalid'),",
			@"(300,'west@example.invalid'),(400,'east@example.invalid');"],
	];
	if (!MADQPCreateSQLite(alpha, alphaStatements) || !MADQPCreateSQLite(beta, betaStatements)) {
		return fixture;
	}
	fixture.descriptors = @{
		@"alpha": [[MADQLSourceDescriptor alloc] initWithLogicalName: @"alpha"
														 driverToken: @"sqlite3"
																host: nil
																port: 0
															database: nil
															instance: nil
															filePath: alpha.path],
		@"beta": [[MADQLSourceDescriptor alloc] initWithLogicalName: @"beta"
														driverToken: @"sqlite3"
															   host: nil
															   port: 0
														   database: nil
														   instance: nil
														   filePath: beta.path],
	};
	MADQLSourceSchema *alphaSchema = MADQPSchema(@[
		MADQPTable(@"Orders", @[
			MADQPField(@"OrderId", @"Integer", 0, YES),
			MADQPField(@"OrderCode", @"String", 0, NO),
			MADQPField(@"Amount", @"Decimal", 2, NO),
			MADQPField(@"Paid", @"Bit", 0, NO),
			MADQPField(@"Note", @"String", 0, NO),
			MADQPField(@"AccountId", @"Integer", 0, NO),
		]),
		MADQPTable(@"Lines", @[
			MADQPField(@"LineId", @"Integer", 0, YES),
			MADQPField(@"OrderId", @"Integer", 0, NO),
			MADQPField(@"Item", @"String", 0, NO),
			MADQPField(@"Qty", @"Integer", 0, NO),
			MADQPField(@"LineTotal", @"Decimal", 2, NO),
		]),
		MADQPTable(@"Order.Table", @[
			MADQPField(@"total.amount", @"Decimal", 2, NO),
			MADQPField(@"select", @"String", 0, NO),
		]),
	]);
	MADQLSourceSchema *betaSchema = MADQPSchema(@[
		MADQPTable(@"Accounts", @[
			MADQPField(@"AccountId", @"Integer", 0, YES),
			MADQPField(@"Email", @"String", 0, NO),
		]),
	]);
	fixture.schemas = @{ @"alpha": alphaSchema, @"beta": betaSchema };
	return fixture;
}

@end

static NSString *MADQPStandardProgramText(void) {
	return @"PARAMETER minAmount DECIMAL(12, 2);\n"
		   @"WITH ActiveAccounts AS (\n"
		   @"    SELECT a.AccountId AS AccountId, a.Email AS Email\n"
		   @"    FROM beta.Accounts AS a\n"
		   @"    WHERE a.AccountId >= 100\n"
		   @")\n"
		   @"SELECT x.OrderId AS OrderId, x.OrderCode AS code, x.Amount AS amount, acc.Email AS email\n"
		   @"FROM (\n"
		   @"    SELECT o.OrderId AS OrderId, o.OrderCode AS OrderCode, o.AccountId AS AccountId, o.Amount AS Amount\n"
		   @"    FROM alpha.Orders AS o\n"
		   @") AS x\n"
		   @"INNER JOIN ActiveAccounts AS acc ON x.AccountId = acc.AccountId\n"
		   @"WHERE x.Amount >= :minAmount\n"
		   @"ORDER BY x.OrderCode ASC, x.OrderId ASC;";
}

static NSString *MADQPSharedProgramText(void) {
	return @"WITH OrderView AS (\n"
		   @"    SELECT o.OrderId AS OrderId, o.OrderCode AS OrderCode, o.AccountId AS AccountId\n"
		   @"    FROM alpha.Orders AS o\n"
		   @")\n"
		   @"SELECT a.OrderCode AS first_code, b.OrderCode AS second_code\n"
		   @"FROM OrderView AS a\n"
		   @"INNER JOIN OrderView AS b ON a.AccountId = b.AccountId AND a.OrderId < b.OrderId\n"
		   @"ORDER BY a.OrderId ASC, b.OrderId ASC;";
}

static NSString *MADQPQuotingProgramText(void) {
	return @"SELECT q.\"total.amount\" AS \"select\", q.\"select\" AS \"a\"\"b\"\n"
		   @"FROM alpha.\"Order.Table\" AS q\n"
		   @"WHERE q.\"select\" <> 'it''s'\n"
		   @"ORDER BY q.\"select\" ASC;";
}

static NSString *MADQPLiteralProgramText(void) {
	return @"SELECT o.OrderCode AS code, o.Amount AS amount\n"
		   @"FROM alpha.Orders AS o\n"
		   @"WHERE o.Amount >= 100.00 AND o.Amount <= 250.50\n"
		   @"ORDER BY o.Amount DESC, o.OrderCode ASC;";
}

static NSError *MADQPTestError(NSString *message) {
	return [NSError errorWithDomain: @"MADQLDocumentPersistenceTests"
							   code: 500
						   userInfo: @{ NSLocalizedDescriptionKey: message ?: @"test error" }];
}

static NSString *MADQPDiagnosticsDescription(NSArray<MADQLDiagnostic *> *diagnostics) {
	NSMutableArray<NSString *> *parts = [NSMutableArray array];
	for (MADQLDiagnostic *diagnostic in diagnostics) {
		[parts addObject: [NSString stringWithFormat: @"%@/%@: %@",
			diagnostic.code ?: @"?", diagnostic.reason ?: @"?", diagnostic.message ?: @""]];
	}
	return [parts componentsJoinedByString: @"; "];
}

static MADHeadlessDocument *MADQPCreateDocument(NSURL *documentURL,
												NSString *text,
												MADQPFixture *fixture,
												NSError **error) {
	MADQLStatementParseResult *structure = MADQLParseStatement(text);
	if (!structure.succeeded || structure.statement == nil) {
		if (error) *error = MADQPTestError([@"parse failed: " stringByAppendingString:
			MADQPDiagnosticsDescription(structure.diagnostics)]);
		return nil;
	}
	MADQLStatementParseResult *bindingParse = MADQLParseStatement(text);
	if (!bindingParse.succeeded || bindingParse.statement == nil) {
		if (error) *error = MADQPTestError([@"binding parse failed: " stringByAppendingString:
			MADQPDiagnosticsDescription(bindingParse.diagnostics)]);
		return nil;
	}
	MADQPSourceCatalog *catalog = [MADQPSourceCatalog catalogForSchemas: fixture.schemas];
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: bindingParse.statement
												   bindings: fixture.descriptors
													catalog: catalog];
	if (!bound.succeeded) {
		if (error) *error = MADQPTestError([@"bind failed: " stringByAppendingString:
			MADQPDiagnosticsDescription(bound.diagnostics)]);
		return nil;
	}
	return [MADQLDocumentAuthoring createDocumentAtURL: documentURL
											   program: structure.statement
										boundStatement: bound
										   descriptors: fixture.descriptors
											   schemas: fixture.schemas
												 error: error];
}

static MADQLStatement *MADQPParseProgram(NSString *text, NSError **error) {
	MADQLStatementParseResult *parsed = MADQLParseStatement(text);
	if (!parsed.succeeded || parsed.statement == nil) {
		if (error) *error = MADQPTestError([@"parse failed: " stringByAppendingString:
			MADQPDiagnosticsDescription(parsed.diagnostics)]);
		return nil;
	}
	return parsed.statement;
}

#pragma mark - Store validation helpers

static void MADQPExpectStoreRefusal(NSURL *storeURL,
									BOOL expectOpenFailure,
									NSInteger expectedCode,
									NSString *expectedReason,
									const char *message) {
	NSData *before = [NSData dataWithContentsOfURL: storeURL options: 0 error: NULL];
	MADStore *store = [MADStore storeWithURL: storeURL];
	NSError *error = nil;
	BOOL opened = [store openWithError: &error];
	MADQLDocumentStoredProgram *program = nil;
	if (opened) {
		if (expectOpenFailure) {
			MADQP_CHECK(NO, "the malformed store was expected to be refused at open");
		} else {
			error = nil;
			program = [MADQLDocumentPersistence readProgramFromStore: store error: &error];
		}
		[store close];
	} else {
		if (!expectOpenFailure) {
			MADQP_CHECK(NO, "the malformed store was expected to open and fail at read");
		}
	}
	if (!expectOpenFailure) {
		MADQP_CHECK(program == nil, message);
	}
	MADQP_CHECK(error != nil, message);
	if (error != nil) {
		MADQP_EQ_ID(error.domain, MADStoreErrorDomain, "the refusal uses MADStoreErrorDomain");
		MADQP_EQ_INT(error.code, expectedCode, message);
		if (expectedReason != nil) {
			MADQP_EQ_ID(error.userInfo[MADQLDocumentErrorReasonKey], expectedReason, message);
		}
	}
	NSData *after = [NSData dataWithContentsOfURL: storeURL options: 0 error: NULL];
	MADQP_EQ_ID(after, before, "the refusal leaves the store bytes unchanged");
}

/// Copies `source` store, runs `mutationSQL` against the copy, and expects the
/// read validation to reject it with MADStoreErrorInvalidMADQLDefinition.
static void MADQPMutateAndExpectInvalid(NSURL *sourceStoreURL,
										NSURL *root,
										NSString *label,
										NSString *mutationSQL,
										BOOL expectOpenFailure,
										NSString *expectedReason,
										const char *message) {
	NSURL *copy = [root URLByAppendingPathComponent:
		[NSString stringWithFormat: @"mutated-%@-%@.sqlite", label, [NSUUID UUID].UUIDString] isDirectory: NO];
	if (![[NSFileManager defaultManager] copyItemAtURL: sourceStoreURL toURL: copy error: NULL]) {
		MADQP_CHECK(NO, "could not copy the store for a mutation case");
		return;
	}
	if (!MADQPSQLiteExec(copy, mutationSQL)) {
		NSString *detail = [NSString stringWithFormat: @"the mutation SQL failed to apply (%@)", label];
		MADQP_CHECK(NO, detail.UTF8String);
		return;
	}
	MADQPExpectStoreRefusal(copy, expectOpenFailure, MADStoreErrorInvalidMADQLDefinition, expectedReason, message);
}

static id MADQPReadFieldValue(MADHeadlessDocument *document, NSUInteger row, NSString *key) {
	MADDataResult *result = document.currentResult;
	MADDataTableFast *table = result.dataTable;
	NSDictionary *rowValues = [table dataForRow: row column: key error: NULL];
	if (rowValues == nil) return nil;
	return rowValues[key];
}

static NSString *MADQPCellString(id value) {
	if (value == nil || value == [NSNull null]) return @"NULL";
	if ([value isKindOfClass: [NSString class]]) return value;
	if ([value isKindOfClass: [NSNumber class]]) return [(NSNumber *)value stringValue];
	return [value description];
}

static NSArray<NSString *> *MADQPResultRowStrings(MADHeadlessDocument *document, NSArray<NSString *> *keys) {
	MADDataResult *result = document.currentResult;
	NSMutableArray<NSString *> *rows = [NSMutableArray array];
	for (NSUInteger row = 1; row <= result.numberOfRows; row++) {
		NSMutableArray<NSString *> *cells = [NSMutableArray arrayWithCapacity: keys.count];
		for (NSString *key in keys) {
			id value = MADQPReadFieldValue(document, row, key);
			MADDataColumn *column = result.columns[key];
			if ([value isKindOfClass: [NSNumber class]] && column != nil &&
				column.type == MADDataTypeDecimal) {
				NSString *scaled = MADQueryStringAtScale([(NSNumber *)value stringValue], (int16_t)column.dataPercision);
				[cells addObject: scaled ?: MADQPCellString(value)];
			} else {
				[cells addObject: MADQPCellString(value)];
			}
		}
		[rows addObject: [cells componentsJoinedByString: @"|"]];
	}
	return rows;
}

#pragma mark - Connection provider

@interface MADQPTestProvider : NSObject <MADQLSourceConnectionProvider>
@property (nonatomic) NSUInteger connectionCalls;
@property (nonatomic) BOOL refuseConnections;
@property (strong, nonatomic) MADCredential *credential;
@end

@implementation MADQPTestProvider

- (nullable MADDatabaseConnection *)connectionForSource:(MADQLSourceDescriptor *)source error:(NSError **)error {
	self.connectionCalls += 1;
	if (self.refuseConnections) {
		if (error) *error = MADQPTestError(@"test connection refusal");
		return nil;
	}
	if (source.filePath.length == 0) {
		if (error) *error = MADQPTestError(@"the test source has no file path");
		return nil;
	}
	return [MADDatabaseConnection newDatabaseConnectionForUrl: [NSURL fileURLWithPath: source.filePath isDirectory: NO]];
}

- (nullable MADCredential *)credentialForSource:(MADQLSourceDescriptor *)source error:(NSError **)error {
	(void)source;
	(void)error;
	return self.credential;
}

@end

@interface MADQPFailingPublicationDocument : MADHeadlessDocument
@property (nonatomic) BOOL failPublication;
@end

@implementation MADQPFailingPublicationDocument

- (BOOL)writePublishedColumnMapData:(NSData *)data toURL:(NSURL *)url error:(NSError **)error {
	if (self.failPublication) {
		if (error) *error = MADQPTestError(@"forced publication failure");
		return NO;
	}
	return [super writePublishedColumnMapData: data toURL: url error: error];
}

@end

static BOOL MADQPRefreshDocument(MADHeadlessDocument *document,
								 NSURL *documentURL,
								 id<MADQLSourceConnectionProvider> provider,
								 NSDictionary<NSString *, id> *parameterValues,
								 NSArray<MADQLExecutionRecord *> * _Nullable * _Nullable traceOut,
								 NSError * _Nullable * _Nullable error) {
	return [MADQLDocumentRefresh refreshDocument: document
									 documentURL: documentURL
									 descriptors: nil
										provider: provider
								 parameterValues: parameterValues
								 executionOptions: nil
										  traceOut: traceOut
										   error: error];
}

static BOOL MADQPDataContainsUTF8(NSData *data, NSString *needle) {
	if (data.length == 0 || needle.length == 0) return NO;
	NSData *needleData = [needle dataUsingEncoding: NSUTF8StringEncoding];
	const uint8_t *needleBytes = (const uint8_t *)needleData.bytes;
	NSUInteger needleLength = needleData.length;
	const uint8_t *bytes = (const uint8_t *)data.bytes;
	NSUInteger length = data.length;
	if (needleLength == 0 || length < needleLength) return NO;
	for (NSUInteger index = 0; index + needleLength <= length; index++) {
		if (bytes[index] == needleBytes[0] &&
			memcmp(bytes + index, needleBytes, needleLength) == 0) {
			return YES;
		}
	}
	return NO;
}

static BOOL MADQPDirectoryContainsUTF8(NSURL *directory, NSString *needle) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSArray<NSString *> *subpaths = [manager subpathsAtPath: directory.path];
	for (NSString *relative in subpaths) {
		NSString *path = [directory.path stringByAppendingPathComponent: relative];
		BOOL isDirectory = NO;
		if (![manager fileExistsAtPath: path isDirectory: &isDirectory] || isDirectory) continue;
		NSData *data = [NSData dataWithContentsOfFile: path];
		if (MADQPDataContainsUTF8(data, needle)) return YES;
	}
	return NO;
}



#pragma mark - Test body: legacy documents and store revisions

static void madqpTestLegacyDocumentsOpenUnchangedAcrossRevisions(void) {
	NSURL *root = MADQPNewRootDirectory();
	@autoreleasepool {
		MADQPFixture *fixture = [MADQPFixture standardFixtureInRoot: root];

		// Ordinary revision-2 document.
		NSURL *ordinaryURL = [root URLByAppendingPathComponent: @"ordinary.mad" isDirectory: NO];
		NSError *error = nil;
		MADHeadlessDocument *created = [MADHeadlessDocument createEmptyDocumentAtURL: ordinaryURL error: &error];
		MADQP_CHECK(created != nil, "an ordinary empty document was created");
		MADQP_EQ_INT(MADQPArchiveMinorVersion(ordinaryURL), 0, "an ordinary document uses container 1.0");
		NSData *ordinaryBytes = [NSData dataWithContentsOfURL: ordinaryURL options: 0 error: NULL];
		MADQP_CHECK(ordinaryBytes.length > 0, "the ordinary archive has bytes");

		NSURL *ordinaryOriginalGuts = MADQPUnpackGuts(ordinaryURL, root, @"ordinary-original", &error);
		MADQP_CHECK(ordinaryOriginalGuts != nil, "the ordinary archive unpacks");
		NSURL *ordinaryOriginalStore = MADQPStoreURLForGuts(ordinaryOriginalGuts);
		NSArray *ordinaryOriginalSchema = MADQPSQLiteSchemaRows(ordinaryOriginalStore);
		MADQP_EQ_INT(MADQPSQLiteInt(ordinaryOriginalStore, @"PRAGMA user_version;"), MADStoreCurrentVersion,
					 "the ordinary fixture is revision 2");
		MADQP_EQ_UINT(MADQPExtensionTableCount(ordinaryOriginalStore), 0,
					  "the ordinary fixture carries no revision-5 tables");
		MADQP_CHECK(MADQPRequirementsRecord(ordinaryOriginalGuts) == nil,
					"an ordinary document carries no requirements record");

		MADHeadlessDocument *openedOrdinary = [MADHeadlessDocument documentWithContentsOfURL: ordinaryURL error: &error];
		MADQP_CHECK(openedOrdinary != nil, "the ordinary document opens");
		MADQP_EQ_ID([NSData dataWithContentsOfURL: ordinaryURL options: 0 error: NULL], ordinaryBytes,
					"opening an ordinary document does not rewrite its archive");
		if (openedOrdinary != nil) {
			MADStore *store = openedOrdinary.storeContext.store;
			MADQP_EQ_INT(store.storeVersion, MADStoreCurrentVersion, "the ordinary store stays at revision 2");
			MADQP_FALSE(store.isMADQLStore, "the ordinary store is not a MADQL store");
			NSURL *workingStore = openedOrdinary.documentStore.portableStoreURL;
			MADQP_EQ_INT(MADQPSQLiteInt(workingStore, @"PRAGMA user_version;"), MADStoreCurrentVersion,
						 "opening does not change the ordinary store's user_version");
			MADQP_EQ_UINT(MADQPExtensionTableCount(workingStore), 0,
						  "opening adds no revision-5 tables to an ordinary store");
			MADQP_EQ_ID(MADQPSQLiteSchemaRows(workingStore), ordinaryOriginalSchema,
						"opening leaves the ordinary store schema unchanged");
			NSError *readError = nil;
			MADQP_CHECK([MADQLDocumentPersistence readProgramFromStore: store error: &readError] == nil,
						"reading a MADQL program from an ordinary store is refused");
		}

		// Composed revision-3 and revision-4 documents.
		NSArray<NSNumber *> *composedVersions = @[ @3, @4 ];
		for (NSNumber *versionNumber in composedVersions) {
			NSInteger version = versionNumber.integerValue;
			NSString *label = [NSString stringWithFormat: @"revision-%ld", (long)version];
			NSURL *composedGuts = MADQPUnpackGuts(ordinaryURL, root, [label stringByAppendingString: @"-seed"], &error);
			MADQP_CHECK(composedGuts != nil, "the seed archive unpacks for a composed fixture");
			NSURL *composedStore = MADQPStoreURLForGuts(composedGuts);
			NSMutableString *sql = [NSMutableString string];
			[sql appendString: @"ALTER TABLE \"RptqQuery\" ADD COLUMN \"name\" TEXT;"];
			[sql appendString: @"ALTER TABLE \"RptqDocument\" ADD COLUMN \"rootQuery_identifier\" INTEGER;"];
			[sql appendString: @"ALTER TABLE \"RptqQueryTable\" ADD COLUMN \"upstreamQuery_identifier\" INTEGER;"];
			[sql appendString: @"ALTER TABLE \"RptqQueryField\" ADD COLUMN \"outputIndex\" INTEGER;"];
			[sql appendString: @"ALTER TABLE \"RptqQueryField\" ADD COLUMN \"outputKey\" TEXT;"];
			[sql appendString: @"INSERT INTO \"RptqQuery\" (\"identifier\", \"name\", \"override\") VALUES (1, 'root', 0);"];
			[sql appendString: @"UPDATE \"RptqDocument\" SET \"rootQuery_identifier\" = 1 "
							   @"WHERE \"identifier\" = (SELECT MIN(\"identifier\") FROM \"RptqDocument\");"];
			if (version >= 4) {
				[sql appendString: @"ALTER TABLE \"RptqDocumentSection\" ADD COLUMN \"ownerQuery_identifier\" INTEGER;"];
			}
			[sql appendFormat: @"PRAGMA user_version = %ld;", (long)version];
			MADQP_CHECK(MADQPSQLiteExec(composedStore, sql), "the composed fixture store was prepared");

			NSURL *composedArchive = [root URLByAppendingPathComponent:
				[NSString stringWithFormat: @"composed-%ld.mad", (long)version] isDirectory: NO];
			MADQP_CHECK(MADQPArchiveGuts(composedGuts, composedArchive, YES, NO, &error),
						"the composed fixture archive was written");
			MADQP_EQ_INT(MADQPArchiveMajorVersion(composedArchive), 1, "the composed fixture is container 1.x");
			MADQP_EQ_INT(MADQPArchiveMinorVersion(composedArchive), 1, "the composed fixture minor is 1");
			NSDictionary *requirements = MADQPRequirementsRecord(composedGuts);
			MADQP_EQ_ID(requirements[@"requiredCapabilities"], (@[ MADDocumentCapabilityQueryComposition ]),
						"the composed fixture requires only query-composition");

			NSData *composedBytes = [NSData dataWithContentsOfURL: composedArchive options: 0 error: NULL];
			NSURL *composedOriginalGuts = MADQPUnpackGuts(composedArchive, root,
														  [label stringByAppendingString: @"-original"], &error);
			MADQP_CHECK(composedOriginalGuts != nil, "the composed archive unpacks");
			NSURL *composedOriginalStore = MADQPStoreURLForGuts(composedOriginalGuts);
			NSArray *composedOriginalSchema = MADQPSQLiteSchemaRows(composedOriginalStore);
			MADQP_EQ_INT(MADQPSQLiteInt(composedOriginalStore, @"PRAGMA user_version;"), version,
						 "the composed fixture carries its revision");
			MADQP_EQ_UINT(MADQPExtensionTableCount(composedOriginalStore), 0,
						  "the composed fixture carries no revision-5 tables");

			MADHeadlessDocument *openedComposed = [MADHeadlessDocument documentWithContentsOfURL: composedArchive error: &error];
			MADQP_CHECK(openedComposed != nil, "the composed document opens");
			MADQP_EQ_ID([NSData dataWithContentsOfURL: composedArchive options: 0 error: NULL], composedBytes,
						"opening a composed document does not rewrite its archive");
			if (openedComposed != nil) {
				MADStore *store = openedComposed.storeContext.store;
				MADQP_EQ_INT(store.storeVersion, version, "the composed store keeps its revision");
				MADQP_FALSE(store.isMADQLStore, "the composed store is not a MADQL store");
				NSURL *workingStore = openedComposed.documentStore.portableStoreURL;
				MADQP_EQ_INT(MADQPSQLiteInt(workingStore, @"PRAGMA user_version;"), version,
							 "opening does not change the composed store version");
				MADQP_EQ_UINT(MADQPExtensionTableCount(workingStore), 0,
							  "opening adds no revision-5 tables to a composed store");
				MADQP_EQ_ID(MADQPSQLiteSchemaRows(workingStore), composedOriginalSchema,
							"opening leaves the composed store schema unchanged");
				if (version == 3) {
					MADQP_FALSE(MADQPSQLiteTableHasColumn(workingStore, @"RptqDocumentSection", @"ownerQuery_identifier"),
								"opening a revision-3 store does not add the revision-4 column");
				}
			}
		}

		// A layout-only save of a legacy composed document must not advance it.
		NSURL *composed4URL = [root URLByAppendingPathComponent: @"composed-4.mad" isDirectory: NO];
		MADHeadlessDocument *reopened4 = [MADHeadlessDocument documentWithContentsOfURL: composed4URL error: &error];
		MADQP_CHECK(reopened4 != nil, "the revision-4 composed fixture opens for a legacy save");
		if (reopened4 != nil) {
			NSURL *legacyCopy = [root URLByAppendingPathComponent: @"composed-4-saved.mad" isDirectory: NO];
			NSError *saveError = nil;
			MADQP_CHECK([reopened4 writeToURL: legacyCopy reproducible: NO error: &saveError],
						"a legacy document saves");
			NSURL *savedGuts = MADQPUnpackGuts(legacyCopy, root, @"composed-saved", &error);
			MADQP_CHECK(savedGuts != nil, "the legacy saved archive unpacks");
			if (savedGuts != nil) {
				NSURL *savedStore = MADQPStoreURLForGuts(savedGuts);
				MADQP_EQ_INT(MADQPSQLiteInt(savedStore, @"PRAGMA user_version;"), 4,
							 "saving a legacy document keeps revision 4");
				MADQP_EQ_UINT(MADQPExtensionTableCount(savedStore), 0,
							  "saving a legacy document adds no revision-5 tables");
			}
		}
		(void)fixture;
	}
	MADQPRemoveURL(root);
}

static void madqpTestExplicitMADQLMigrationRollsBackOnFailureAndReadOnly(void) {
	NSURL *root = MADQPNewRootDirectory();
	@autoreleasepool {
		NSURL *storeURL = [root URLByAppendingPathComponent: @"migration.sqlite" isDirectory: NO];
		MADStore *store = [MADStore storeWithURL: storeURL];
		NSError *error = nil;
		MADQP_CHECK([store openWithError: &error], "the revision-2 store opens");
		MADQP_EQ_INT(store.storeVersion, MADStoreCurrentVersion, "the store starts at revision 2");

		// A failing MADQL transaction must roll back schema creation and version stamp.
		error = nil;
		BOOL failed = [store performMADQLTransaction: ^BOOL(void *database, NSError **blockError) {
			(void)database;
			if (blockError) *blockError = MADQPTestError(@"injected MADQL transaction failure");
			return NO;
		} error: &error];
		MADQP_FALSE(failed, "the injected MADQL transaction fails");
		MADQP_CHECK(error != nil, "the injected failure carries an error");
		MADQP_EQ_INT(store.storeVersion, MADStoreCurrentVersion, "the failed transaction keeps the store revision");
		MADQP_FALSE(store.isMADQLStore, "the failed transaction is not a MADQL store");
		MADQP_EQ_INT(MADQPSQLiteInt(storeURL, @"PRAGMA user_version;"), MADStoreCurrentVersion,
					 "the failed transaction leaves user_version at 2");
		MADQP_EQ_UINT(MADQPExtensionTableCount(storeURL), 0,
					  "the failed transaction rolls back extension table creation");
		[store close];

		// A read-only connection refuses the upgrade without modifying the store.
		store = [MADStore storeWithURL: storeURL];
		MADQP_CHECK([store openWithError: &error], "the revision-2 store reopens");
		error = nil;
		BOOL queryOnlySet = [store performMADQLRead: ^BOOL(void *database, NSError **blockError) {
			(void)blockError;
			return sqlite3_exec((sqlite3 *)database, "PRAGMA query_only = ON;", NULL, NULL, NULL) == SQLITE_OK;
		} error: &error];
		MADQP_CHECK(queryOnlySet, "the test can place the connection in read-only mode");
		NSData *beforeReadOnly = [NSData dataWithContentsOfURL: storeURL options: 0 error: NULL];
		error = nil;
		BOOL readOnlyMigration = [store applyMADQLMigrationWithError: &error];
		MADQP_FALSE(readOnlyMigration, "a read-only connection cannot apply the revision-5 migration");
		MADQP_CHECK(error != nil, "the read-only migration refusal carries an error");
		MADQP_EQ_INT(store.storeVersion, MADStoreCurrentVersion, "the refused migration keeps the store revision");
		MADQP_EQ_INT(MADQPSQLiteInt(storeURL, @"PRAGMA user_version;"), MADStoreCurrentVersion,
					 "the refused migration keeps user_version at 2");
		MADQP_EQ_UINT(MADQPExtensionTableCount(storeURL), 0,
					  "the refused migration leaves no extension tables");
		MADQP_EQ_ID([NSData dataWithContentsOfURL: storeURL options: 0 error: NULL], beforeReadOnly,
					"the read-only migration leaves the store bytes unchanged");
		[store close];

		// A schema-only migration cannot produce a valid revision-5 store: the
		// program marker must be written in the same transaction as the stamp.
		store = [MADStore storeWithURL: storeURL];
		MADQP_CHECK([store openWithError: &error], "the revision-2 store opens for explicit migration");
		error = nil;
		MADQP_FALSE([store applyMADQLMigrationWithError: &error],
					 "a revision-5 migration without a program definition is refused");
		MADQP_CHECK(error != nil, "the refused schema-only migration carries an error");
		MADQP_EQ_INT(store.storeVersion, MADStoreCurrentVersion, "the refused migration keeps revision 2");
		MADQP_FALSE(store.isMADQLStore, "the refused migration is not marked as a MADQL store");
		MADQP_EQ_INT(MADQPSQLiteInt(storeURL, @"PRAGMA user_version;"), MADStoreCurrentVersion,
					 "the refused migration leaves user_version at 2");
		MADQP_EQ_UINT(MADQPExtensionTableCount(storeURL), 0,
					  "the refused migration creates no extension tables");
		[store close];

		// A valid revision-5 store verifies idempotently.
		MADQPFixture *fixture = [MADQPFixture standardFixtureInRoot: root];
		NSURL *docURL = [root URLByAppendingPathComponent: @"valid.mad" isDirectory: NO];
		MADHeadlessDocument *doc = MADQPCreateDocument(docURL, MADQPStandardProgramText(), fixture, &error);
		MADQP_CHECK(doc != nil, "the valid MADQL reference document was created");
		MADHeadlessDocument *opened = [MADHeadlessDocument documentWithContentsOfURL: docURL error: &error];
		MADQP_CHECK(opened != nil, "the valid MADQL document reopens");
		if (opened != nil) {
			MADStore *validStore = opened.storeContext.store;
			NSError *migrationError = nil;
			MADQP_CHECK([validStore applyMADQLMigrationWithError: &migrationError],
						"verifying an existing revision-5 store succeeds");
			MADQP_EQ_INT(validStore.storeVersion, MADStoreMADQLVersion, "the existing store stays revision 5");
		}
	}
	MADQPRemoveURL(root);
}

static void madqpTestRevisionFiveMarkerAndVersionRefusals(void) {
	NSURL *root = MADQPNewRootDirectory();
	@autoreleasepool {
		MADQPFixture *fixture = [MADQPFixture standardFixtureInRoot: root];
		NSURL *docURL = [root URLByAppendingPathComponent: @"reference.mad" isDirectory: NO];
		NSError *error = nil;
		MADHeadlessDocument *doc = MADQPCreateDocument(docURL, MADQPStandardProgramText(), fixture, &error);
		MADQP_CHECK(doc != nil, "the reference MADQL document was created");
		NSURL *baseGuts = MADQPUnpackGuts(docURL, root, @"reference", &error);
		MADQP_CHECK(baseGuts != nil, "the reference document unpacks");
		NSURL *baseStore = MADQPStoreURLForGuts(baseGuts);
		MADQP_EQ_INT(MADQPSQLiteInt(baseStore, @"PRAGMA user_version;"), MADStoreMADQLVersion,
					 "the reference store is revision 5");
		MADQP_EQ_INT(MADQPSQLiteInt(baseStore, @"SELECT COUNT(*) AS v FROM \"RptqMADQLProgram\";"), 1,
					 "the reference store carries exactly one program marker");

		// Missing program marker.
		MADQPMutateAndExpectInvalid(baseStore, root, @"missing-marker",
			@"DELETE FROM \"RptqMADQLProgram\";", YES, @"missing_program_marker",
			"a revision-5 store with no marker is refused at open");
		// Duplicate program marker.
		MADQPMutateAndExpectInvalid(baseStore, root, @"duplicate-marker",
			@"INSERT INTO \"RptqMADQLProgram\" (\"identifier\", \"formatVersion\", \"languageVersion\", "
			@"\"definitionDigest\", \"rootNodeID\", \"canonicalText\") "
			@"SELECT 2, \"formatVersion\", \"languageVersion\", \"definitionDigest\", \"rootNodeID\", "
			@"\"canonicalText\" FROM \"RptqMADQLProgram\" WHERE \"identifier\" = 1;", YES,
			@"missing_program_marker", "a revision-5 store with two markers is refused");
		// Missing extension table.
		MADQPMutateAndExpectInvalid(baseStore, root, @"missing-table",
			@"DROP TABLE \"RptqMADQLOutput\";", YES, @"missing_extension_table",
			"a revision-5 store missing an extension table is refused");
		// Unknown format and language versions.
		MADQPMutateAndExpectInvalid(baseStore, root, @"format-version",
			@"UPDATE \"RptqMADQLProgram\" SET \"formatVersion\" = 2 WHERE \"identifier\" = 1;", YES,
			@"unsupported_format_version", "an unknown format version is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"language-version",
			@"UPDATE \"RptqMADQLProgram\" SET \"languageVersion\" = 3 WHERE \"identifier\" = 1;", YES,
			@"unsupported_language_version", "an unknown language version is refused");
		// Malformed digest and root node.
		MADQPMutateAndExpectInvalid(baseStore, root, @"bad-digest",
			@"UPDATE \"RptqMADQLProgram\" SET \"definitionDigest\" = 'sha256:short' WHERE \"identifier\" = 1;", YES,
			@"invalid_definition_digest", "a malformed definition digest is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"bad-root",
			@"UPDATE \"RptqMADQLProgram\" SET \"rootNodeID\" = 'ghost' WHERE \"identifier\" = 1;", YES,
			@"invalid_root_node", "a marker naming a missing root node is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"empty-canonical",
			@"UPDATE \"RptqMADQLProgram\" SET \"canonicalText\" = '' WHERE \"identifier\" = 1;", YES,
			@"missing_program_marker", "a marker with empty canonical text is refused");

		// Contradictory versions: the extension marker with user_version below 5,
		// and a future revision above the supported maximum.
		MADQPMutateAndExpectInvalid(baseStore, root, @"contradictory-v4",
			@"PRAGMA user_version = 4;", YES, @"contradictory_store_version",
			"a store with revision-5 marker rows and user_version 4 is refused");
		{
			NSURL *future = [root URLByAppendingPathComponent: @"future.sqlite" isDirectory: NO];
			[[NSFileManager defaultManager] copyItemAtURL: baseStore toURL: future error: NULL];
			MADQP_CHECK(MADQPSQLiteExec(future, @"PRAGMA user_version = 7;"), "could stamp user_version 7");
			MADQPExpectStoreRefusal(future, YES, MADStoreErrorUnsupportedVersion, nil,
									"a revision-7 store is refused as unsupported");
		}
	}
	MADQPRemoveURL(root);
}

static void madqpTestArchiveCapabilitiesAndOldReaderRefusal(void) {
	NSURL *root = MADQPNewRootDirectory();
	@autoreleasepool {
		MADQPFixture *fixture = [MADQPFixture standardFixtureInRoot: root];
		NSURL *docURL = [root URLByAppendingPathComponent: @"capabilities.mad" isDirectory: NO];
		NSError *error = nil;
		MADHeadlessDocument *doc = MADQPCreateDocument(docURL, MADQPStandardProgramText(), fixture, &error);
		MADQP_CHECK(doc != nil, "the MADQL document was created");
		MADQP_EQ_INT(MADQPArchiveMajorVersion(docURL), 1, "a MADQL document uses container 1.x");
		MADQP_EQ_INT(MADQPArchiveMinorVersion(docURL), 1, "a MADQL document uses container 1.1");
		MADQP_EQ_ID(MADDocumentCapabilityMADQL, @"madql-definition", "the capability token is madql-definition");

		NSURL *guts = MADQPUnpackGuts(docURL, root, @"capabilities", &error);
		MADQP_CHECK(guts != nil, "the MADQL document unpacks");
		NSDictionary *requirements = MADQPRequirementsRecord(guts);
		MADQP_CHECK(requirements != nil, "the MADQL archive carries a requirements record");
		MADQP_EQ_ID(requirements[@"format"], @1, "the requirements record format is 1");
		NSArray *capabilities = requirements[@"requiredCapabilities"];
		MADQP_CHECK([capabilities isKindOfClass: [NSArray class]], "the record carries capabilities");
		MADQP_EQ_UINT(capabilities.count, 2, "the MADQL document declares two capabilities");
		MADQP_CHECK([capabilities containsObject: MADDocumentCapabilityMADQL],
					"the record declares madql-definition");
		MADQP_CHECK([capabilities containsObject: MADDocumentCapabilityQueryComposition],
					"the record declares query-composition for the rooted document");

		// Reading the document (open, validate, emit) never rewrites the archive.
		NSData *archiveBefore = [NSData dataWithContentsOfURL: docURL options: 0 error: NULL];
		MADHeadlessDocument *opened = [MADHeadlessDocument documentWithContentsOfURL: docURL error: &error];
		MADQP_CHECK(opened != nil, "the MADQL document opens");
		if (opened != nil) {
			MADQLDocumentStoredProgram *program = [MADQLDocumentPersistence readProgramFromStore: opened.storeContext.store
																							error: &error];
			MADQP_CHECK(program != nil, "the stored program validates");
			MADQP_CHECK([MADQLDocumentAuthoring canonicalTextForStore: opened.storeContext.store error: &error] != nil,
						"canonical text emits");
		}
		MADQP_EQ_ID([NSData dataWithContentsOfURL: docURL options: 0 error: NULL], archiveBefore,
					"opening, validating and emitting leaves the archive bytes unchanged");

		// An ordinary document stays container 1.0 and carries no requirements record.
		NSURL *ordinaryURL = [root URLByAppendingPathComponent: @"ordinary-cap.mad" isDirectory: NO];
		MADHeadlessDocument *ordinary = [MADHeadlessDocument createEmptyDocumentAtURL: ordinaryURL error: &error];
		MADQP_CHECK(ordinary != nil, "the ordinary document was created");
		MADQP_EQ_INT(MADQPArchiveMinorVersion(ordinaryURL), 0, "an ordinary document remains container 1.0");
		NSURL *ordinaryGuts = MADQPUnpackGuts(ordinaryURL, root, @"ordinary-cap", &error);
		MADQP_CHECK(ordinaryGuts != nil, "the ordinary document unpacks");
		MADQP_CHECK(MADQPRequirementsRecord(ordinaryGuts) == nil,
					"an ordinary document carries no requirements record");

		// Capability gating: both supported capabilities pass; an unknown required
		// capability (what an older reader sees for madql-definition) is refused.
		NSURL *gateDirectory = [root URLByAppendingPathComponent: @"gating" isDirectory: YES];
		[[NSFileManager defaultManager] createDirectoryAtURL: gateDirectory
								 withIntermediateDirectories: YES
												  attributes: nil
													   error: NULL];
		[@"meta" writeToURL: [gateDirectory URLByAppendingPathComponent: @"meta.plist"]
					atomically: YES
					  encoding: NSUTF8StringEncoding
						 error: NULL];
		NSDictionary *supportedRecord = @{
			@"format": @1,
			@"requiredCapabilities": @[ MADDocumentCapabilityQueryComposition, MADDocumentCapabilityMADQL ],
		};
		MADQP_CHECK([supportedRecord writeToURL: [gateDirectory URLByAppendingPathComponent: @"requirements.plist"]
									atomically: YES],
					"the supported requirements record was written");
		MADArchiveManager *supportedReader = [[MADArchiveManager alloc]
			initWithFileWrapperURL: gateDirectory
						archiveURL: [root URLByAppendingPathComponent: @"unused-supported.mad" isDirectory: NO]];
		NSError *gateError = nil;
		MADQP_CHECK([supportedReader checkRequirementsWithError: &gateError],
					"both recognized capabilities pass the gating check");
		NSDictionary *unknownRecord = @{
			@"format": @1,
			@"requiredCapabilities": @[ MADDocumentCapabilityMADQL, @"future-capability" ],
		};
		MADQP_CHECK([unknownRecord writeToURL: [gateDirectory URLByAppendingPathComponent: @"requirements.plist"]
								   atomically: YES],
					"the unknown-capability requirements record was written");
		MADArchiveManager *unknownReader = [[MADArchiveManager alloc]
			initWithFileWrapperURL: gateDirectory
						archiveURL: [root URLByAppendingPathComponent: @"unused-unknown.mad" isDirectory: NO]];
		gateError = nil;
		MADQP_FALSE([unknownReader checkRequirementsWithError: &gateError],
					"an unknown required capability is refused by gating");
		MADQP_CHECK(gateError != nil, "the capability refusal carries an error");
		MADQP_EQ_ID(gateError.domain, MADFileFormatErrorDomain, "the capability refusal uses the format domain");
		MADQP_EQ_INT(gateError.code, 4, "the unknown-capability refusal uses the format error code");
		MADQP_CHECK(gateError.localizedDescription != nil &&
					[gateError.localizedDescription rangeOfString: @"future-capability"].location != NSNotFound,
					"the refusal names the unsupported capability");

		// A reader that predates the MADQL capability is represented by refusing
		// the declaration; verify the requirements record itself is present so an
		// old reader that checks requirements cannot ignore the extension.
		MADQP_CHECK([requirements[@"requiredCapabilities"] containsObject: MADDocumentCapabilityMADQL],
					"an old reader sees madql-definition in the archive requirements");
	}
	MADQPRemoveURL(root);
}

static void madqpTestCanonicalRoundTripAndStructureAuthority(void) {
	NSURL *root = MADQPNewRootDirectory();
	@autoreleasepool {
		MADQPFixture *fixture = [MADQPFixture standardFixtureInRoot: root];
		NSURL *docURL = [root URLByAppendingPathComponent: @"roundtrip.mad" isDirectory: NO];
		NSError *error = nil;
		MADHeadlessDocument *doc = MADQPCreateDocument(docURL, MADQPStandardProgramText(), fixture, &error);
		MADQP_CHECK(doc != nil, "the reference MADQL document was created");

		// Authoring never overwrites an existing destination or leaves temporary
		// build artifacts behind on refusal.
		NSURL *existingDocURL = [root URLByAppendingPathComponent: @"existing.mad" isDirectory: NO];
		NSData *existingSentinel = [@"existing destination document" dataUsingEncoding: NSUTF8StringEncoding];
		MADQP_CHECK([existingSentinel writeToURL: existingDocURL options: 0 error: NULL],
					"the existing authoring destination was written");
		NSError *existingError = nil;
		MADHeadlessDocument *refusedCreate = MADQPCreateDocument(existingDocURL, MADQPStandardProgramText(),
																  fixture, &existingError);
		MADQP_CHECK(refusedCreate == nil, "authoring refuses an existing destination");
		MADQP_CHECK(existingError != nil, "the existing-destination refusal carries an error");
		MADQP_EQ_ID(existingError.userInfo[@"reason"], @"output_exists",
					"the existing-destination refusal reason");
		MADQP_EQ_ID([NSData dataWithContentsOfURL: existingDocURL options: 0 error: NULL], existingSentinel,
					"the existing authoring destination bytes remain intact");
		for (NSString *entry in [[NSFileManager defaultManager] contentsOfDirectoryAtPath: root.path error: NULL] ?: @[]) {
			MADQP_FALSE([entry hasPrefix: @".mad-build-"], "authoring leaves no temporary build artifacts");
		}

		NSURL *baseGuts = MADQPUnpackGuts(docURL, root, @"roundtrip", &error);
		MADQP_CHECK(baseGuts != nil, "the reference archive unpacks");
		NSURL *baseStore = MADQPStoreURLForGuts(baseGuts);
		MADQP_EQ_INT(MADQPSQLiteInt(baseStore, @"PRAGMA user_version;"), MADStoreMADQLVersion,
					 "the stored document is revision 5");
		MADQP_EQ_UINT(MADQPExtensionTableCount(baseStore), MADQPExtensionTableNames().count,
					  "the stored document has every revision-5 table");
		MADQP_EQ_INT(MADQPSQLiteInt(baseStore, @"SELECT COUNT(*) AS v FROM \"RptqMADQLProgram\";"), 1,
					 "the marker has one row");

		NSData *archiveBytes = [NSData dataWithContentsOfURL: docURL options: 0 error: NULL];
		MADHeadlessDocument *opened = [MADHeadlessDocument documentWithContentsOfURL: docURL error: &error];
		MADQP_CHECK(opened != nil, "the reference document reopens");
		if (opened == nil) { MADQPRemoveURL(root); return; }
		MADStore *store = opened.storeContext.store;
		MADQP_CHECK([MADQLDocumentPersistence storeHasMADQLDefinition: store],
					"the reopened store is a readable MADQL definition");
		MADQLDocumentStoredProgram *program = [MADQLDocumentPersistence readProgramFromStore: store error: &error];
		MADQP_CHECK(program != nil, "the stored definition reads and validates");
		if (program == nil) { MADQPRemoveURL(root); return; }
#if __has_feature(objc_arc)
		// A rebuild's recursive blocks must not keep the reconstructed statement
		// graph alive after the read returns (BUG-020).
		__weak MADQLSelectQuery *releasedRootQuery = nil;
		@autoreleasepool {
			MADQLDocumentStoredProgram *transient = [MADQLDocumentPersistence readProgramFromStore: store error: NULL];
			releasedRootQuery = transient.statement.rootQuery;
		}
		MADQP_CHECK(releasedRootQuery == nil, "a rebuilt query graph is released after the read");
#endif
		NSString *canonical = program.canonicalText;
		MADQP_CHECK(canonical.length > 0, "the stored program has canonical text");
		MADQLStatementParseResult *reparsed = MADQLParseStatement(canonical);
		MADQP_CHECK(reparsed.succeeded && reparsed.statement != nil, "canonical text re-parses");
		if (reparsed.statement != nil) {
			MADQP_EQ_ID(MADQLCanonicalTextForStatement(reparsed.statement), canonical,
						"re-parsing and re-emitting canonical text is byte-identical");
		}
		MADQP_CHECK([canonical rangeOfString: @" AS "].location != NSNotFound,
					"canonical text preserves explicit AS");
		MADQP_CHECK([canonical rangeOfString: @"INNER JOIN"].location != NSNotFound,
					"canonical text normalizes the inner join keyword");
		MADQP_CHECK([canonical rangeOfString: @"WITH ActiveAccounts AS"].location != NSNotFound,
					"canonical text preserves the WITH definition");
		MADQP_CHECK([canonical rangeOfString: @"PARAMETER minAmount DECIMAL(12, 2)"].location != NSNotFound,
					"canonical text preserves the parameter declaration and scale");
		MADQP_CHECK([canonical rangeOfString: @"ORDER BY"].location != NSNotFound,
					"canonical text preserves ORDER BY");
		MADQP_CHECK([canonical rangeOfString: @"AccountId" options: NSCaseInsensitiveSearch].location != NSNotFound,
					"canonical text retains the hidden join key inside the derived query");
		MADQP_EQ_ID([MADQLDocumentAuthoring canonicalTextForStore: store error: &error], canonical,
					"canonicalTextForStore regenerates the same text");
		MADQP_EQ_ID(program.definitionDigest,
					[MADQLDocumentPersistence definitionDigestForCanonicalText: canonical],
					"the definition digest matches the canonical text");
		MADQP_EQ_UINT(program.definitionDigest.length, 7 + 64, "the digest is sha256: plus 64 hex digits");
		MADQP_EQ_UINT(program.parameters.count, 1, "one parameter declaration is persisted");
		if (program.parameters.count == 1) {
			MADQLParameterDeclaration *declaration = program.parameters[0];
			MADQP_EQ_ID(declaration.name.text, @"minAmount", "the parameter name round-trips");
			MADQP_EQ_INT(declaration.typeKind, MADQLParameterTypeKindDecimal, "the parameter type round-trips");
			MADQP_EQ_UINT(declaration.precision, 12, "the parameter precision round-trips");
			MADQP_EQ_UINT(declaration.scale, 2, "the parameter scale round-trips");
			MADQP_FALSE(declaration.nullable, "the parameter nullability round-trips");
		}
		MADQP_EQ_UINT(program.sources.count, 2, "two logical sources are persisted");
		NSDictionary<NSString *, MADQLSourceDescriptor *> *descriptors =
			[program sourceDescriptorsWithDocumentURL: docURL error: &error];
		MADQP_CHECK(descriptors != nil, "the stored sources resolve to descriptors");
		if (descriptors != nil) {
			MADQP_EQ_UINT(descriptors.count, 2, "both source descriptors resolve");
			MADQP_EQ_ID(descriptors[@"alpha"].filePath, fixture.alphaURL.path,
						"the alpha SQLite path round-trips");
			MADQP_EQ_ID(descriptors[@"beta"].filePath, fixture.betaURL.path,
						"the beta SQLite path round-trips");
			MADQP_EQ_ID(descriptors[@"alpha"].driverToken, @"sqlite3", "the driver token round-trips");
		}
		NSUInteger nodeRowCount = (NSUInteger)MADQPSQLiteInt(baseStore,
			@"SELECT COUNT(*) AS v FROM \"RptqMADQLQueryNode\";");
		NSUInteger outputRowCount = (NSUInteger)MADQPSQLiteInt(baseStore,
			@"SELECT COUNT(*) AS v FROM \"RptqMADQLOutput\";");
		MADQP_EQ_UINT((NSUInteger)program.queryIDByNodeID.count, nodeRowCount,
					  "every query node has a bridge query identity");
		MADQP_EQ_UINT((NSUInteger)program.fieldIDByOutputIdentifier.count, outputRowCount,
					  "every output has a bridge field identity");
		MADQP_EQ_UINT([NSSet setWithArray: program.queryIDByNodeID.allValues].count, nodeRowCount,
					  "bridge query identities are distinct");
		MADQP_EQ_UINT([NSSet setWithArray: program.fieldIDByOutputIdentifier.allValues].count, outputRowCount,
					  "bridge field identities are distinct");

		// Reopen independently and verify the same definition and bytes.
		MADHeadlessDocument *reopened = [MADHeadlessDocument documentWithContentsOfURL: docURL error: &error];
		MADQP_CHECK(reopened != nil, "the document reopens after close");
		if (reopened != nil) {
			MADQLDocumentStoredProgram *again = [MADQLDocumentPersistence readProgramFromStore:
				reopened.storeContext.store error: &error];
			MADQP_CHECK(again != nil, "the stored definition validates on the second open");
			if (again != nil) {
				MADQP_EQ_ID(again.canonicalText, canonical, "canonical text is deterministic");
				MADQP_EQ_ID(again.definitionDigest, program.definitionDigest, "the digest is deterministic");
				MADQP_EQ_ID(again.queryIDByNodeID, program.queryIDByNodeID, "query bridge identities are stable");
				MADQP_EQ_ID(again.fieldIDByOutputIdentifier, program.fieldIDByOutputIdentifier,
							"field bridge identities are stable");
			}
		}
		MADQP_EQ_ID([NSData dataWithContentsOfURL: docURL options: 0 error: NULL], archiveBytes,
					"round-trip create/reopen/validate/emit leaves the archive unchanged");

		// The structured rows are authoritative: tampering with the secondary text
		// or the digest independently is refused.
		NSURL *tamperedText = [root URLByAppendingPathComponent: @"tampered-text.sqlite" isDirectory: NO];
		[[NSFileManager defaultManager] copyItemAtURL: baseStore toURL: tamperedText error: NULL];
		MADQP_CHECK(MADQPSQLiteExec(tamperedText,
			@"UPDATE \"RptqMADQLProgram\" SET \"canonicalText\" = 'SELECT o.OrderCode AS code FROM alpha.Orders AS o;' WHERE \"identifier\" = 1;"),
			"the canonical text tamper applied");
		MADQPExpectStoreRefusal(tamperedText, NO, MADStoreErrorInvalidMADQLDefinition,
								@"secondary_text_mismatch",
								"tampering with secondary canonical text is refused");

		NSURL *tamperedDigest = [root URLByAppendingPathComponent: @"tampered-digest.sqlite" isDirectory: NO];
		[[NSFileManager defaultManager] copyItemAtURL: baseStore toURL: tamperedDigest error: NULL];
		MADQP_CHECK(MADQPSQLiteExec(tamperedDigest,
			@"UPDATE \"RptqMADQLProgram\" SET \"definitionDigest\" = 'sha256:0000000000000000000000000000000000000000000000000000000000000000' WHERE \"identifier\" = 1;"),
			"the digest tamper applied");
		MADQPExpectStoreRefusal(tamperedDigest, NO, MADStoreErrorInvalidMADQLDefinition,
								@"digest_mismatch",
								"tampering with the definition digest is refused");

		NSURL *tamperedBoth = [root URLByAppendingPathComponent: @"tampered-both.sqlite" isDirectory: NO];
		[[NSFileManager defaultManager] copyItemAtURL: baseStore toURL: tamperedBoth error: NULL];
		NSString *staleText = @"SELECT o.OrderCode AS code FROM alpha.Orders AS o;\n";
		NSString *staleDigest = [MADQLDocumentPersistence definitionDigestForCanonicalText: staleText];
		NSString *bothSQL = [NSString stringWithFormat:
			@"UPDATE \"RptqMADQLProgram\" SET \"canonicalText\" = '%@', \"definitionDigest\" = '%@' WHERE \"identifier\" = 1;",
			[staleText stringByReplacingOccurrencesOfString: @"\n" withString: @""], staleDigest];
		MADQP_CHECK(MADQPSQLiteExec(tamperedBoth, bothSQL), "the consistent stale-text tamper applied");
		MADQPExpectStoreRefusal(tamperedBoth, NO, MADStoreErrorInvalidMADQLDefinition,
								@"secondary_text_mismatch",
								"consistent stale secondary text and digest are still refused against the structure");

		// A document carrying stale secondary text never executes it: refresh
		// refuses during preparation, before any source connection.
		NSURL *staleGuts = [root URLByAppendingPathComponent: @"stale-guts" isDirectory: YES];
		MADQP_CHECK([[NSFileManager defaultManager] copyItemAtURL: baseGuts toURL: staleGuts error: NULL],
					"the reference guts were copied for stale-text refresh");
		NSURL *staleStore = MADQPStoreURLForGuts(staleGuts);
		MADQP_CHECK(MADQPSQLiteExec(staleStore, bothSQL), "the stale-text archive's store was mutated");
		NSURL *staleArchive = [root URLByAppendingPathComponent: @"stale.mad" isDirectory: NO];
		MADQP_CHECK(MADQPArchiveGuts(staleGuts, staleArchive, YES, YES, &error),
					"the stale-text document was archived");
		MADHeadlessDocument *staleDoc = [MADHeadlessDocument documentWithContentsOfURL: staleArchive error: &error];
		MADQP_CHECK(staleDoc != nil, "the stale-text archive opens (open validates the marker only)");
		if (staleDoc != nil) {
			MADQPTestProvider *provider = [[MADQPTestProvider alloc] init];
			NSError *refreshError = nil;
			BOOL refreshed = MADQPRefreshDocument(staleDoc, staleArchive, provider,
												  @{ @"minAmount": @"0.00" }, NULL, &refreshError);
			MADQP_FALSE(refreshed, "refresh refuses a stale secondary definition");
			MADQP_CHECK(refreshError != nil, "the stale refresh refusal carries an error");
			MADQP_EQ_ID(refreshError.domain, MADStoreErrorDomain, "the stale refresh error is a store refusal");
			MADQP_EQ_INT(refreshError.code, MADStoreErrorInvalidMADQLDefinition,
						 "the stale refresh error is an invalid definition");
			MADQP_EQ_ID(refreshError.userInfo[MADQLDocumentErrorReasonKey], @"secondary_text_mismatch",
						"the stale refresh refusal names the secondary text mismatch");
			MADQP_EQ_UINT(provider.connectionCalls, 0,
						  "stale canonical text is never executed and no source is connected");
		}
	}
	MADQPRemoveURL(root);
}

static NSArray<NSString *> *MADQPQueryFieldKeys(NSURL *storeURL, BOOL rootOnly) {
	NSString *sql = rootOnly
		? @"SELECT qf.outputKey AS v FROM \"RptqQueryField\" qf "
		  @"JOIN \"RptqQueryTable\" qt ON qf.\"inQueryTable_identifier\" = qt.\"identifier\" "
		  @"WHERE qt.\"inQuery_identifier\" = (SELECT \"rootQuery_identifier\" FROM \"RptqDocument\" ORDER BY \"identifier\" LIMIT 1) "
		  @"ORDER BY qf.\"outputIndex\";"
		: @"SELECT qf.outputKey AS v FROM \"RptqQueryField\" qf ORDER BY qf.\"identifier\";";
	NSArray<NSDictionary<NSString *, id> *> *rows = MADQPSQLiteRows(storeURL, sql);
	NSMutableArray<NSString *> *keys = [NSMutableArray array];
	for (NSDictionary<NSString *, id> *row in rows) {
		if ([row[@"v"] isKindOfClass: [NSString class]]) [keys addObject: row[@"v"]];
	}
	return keys;
}

static NSUInteger MADQPCountOccurrences(NSString *text, NSString *needle) {
	if (text.length == 0 || needle.length == 0) return 0;
	NSUInteger count = 0;
	NSUInteger location = 0;
	while (location < text.length) {
		NSRange search = NSMakeRange(location, text.length - location);
		NSRange found = [text rangeOfString: needle options: 0 range: search];
		if (found.location == NSNotFound) break;
		count++;
		location = found.location + found.length;
	}
	return count;
}

static void madqpTestCanonicalEmissionAndExecutionPreservation(void) {
	NSURL *root = MADQPNewRootDirectory();
	@autoreleasepool {
		MADQPFixture *fixture = [MADQPFixture standardFixtureInRoot: root];

		// Nested SELECT + WITH, explicit AS, join normalization, parameter binding,
		// exact decimal scale, order, hidden operational fields, full execution.
		NSURL *standardURL = [root URLByAppendingPathComponent: @"standard.mad" isDirectory: NO];
		NSError *error = nil;
		MADHeadlessDocument *standard = MADQPCreateDocument(standardURL, MADQPStandardProgramText(), fixture, &error);
		MADQP_CHECK(standard != nil, "the standard nested/WITH document was created");
		if (standard != nil) {
			error = nil;
			MADHeadlessDocument *document = [MADHeadlessDocument documentWithContentsOfURL: standardURL error: &error];
			MADQP_CHECK(document != nil, "the standard document reopens");
			if (document != nil) {
				MADQPTestProvider *provider = [[MADQPTestProvider alloc] init];
				NSArray<MADQLExecutionRecord *> *trace = nil;
				error = nil;
				BOOL refreshed = MADQPRefreshDocument(document, standardURL, provider,
													  @{ @"minAmount": @"100.00" }, &trace, &error);
				MADQP_CHECK(refreshed, "the standard document refreshes");
				MADQP_CHECK(error == nil, "the standard refresh reports no error");
				if (refreshed) {
					MADDataResult *result = document.currentResult;
					MADQP_CHECK(result != nil, "the standard refresh published a result");
					MADQP_EQ_ID(result.columnKeys, (@[ @"OrderId", @"code", @"amount", @"email" ]),
								"the root projection order and keys are preserved");
					MADQP_EQ_UINT(result.numberOfRows, 2, "the parameter predicate leaves two rows");
					MADQP_EQ_ID(MADQPResultRowStrings(document, result.columnKeys),
								(@[ @"1|A-100|250.50|north@example.invalid",
									@"2|A-200|100.00|north@example.invalid" ]),
								"exact decimal strings and ordering survive persistence and execution");
					MADDataColumn *amountColumn = result.columns[@"amount"];
					MADQP_CHECK(amountColumn != nil, "the amount column is present");
					MADQP_EQ_INT(amountColumn.type, MADDataTypeDecimal, "amount stays an exact decimal");
					MADQP_EQ_INT(amountColumn.dataPercision, 2, "amount keeps its decimal scale");
					MADQP_FALSE([result.columnKeys containsObject: @"AccountId"],
								"the hidden join field is not exposed in the root result");
					MADQP_CHECK(trace != nil && trace.count > 0, "the refresh records an execution trace");
				}
				// Hidden fields are not in the root bridge query or layout.
				MADQP_EQ_ID(MADQPQueryFieldKeys(MADQPStoreURLForGuts(
					MADQPUnpackGuts(standardURL, root, @"standard-check", NULL)), YES),
							(@[ @"OrderId", @"code", @"amount", @"email" ]),
							"the root bridge query exposes only the public outputs");
				NSURL *layoutGuts = MADQPUnpackGuts(standardURL, root, @"standard-layout", NULL);
				NSURL *layoutStore = MADQPStoreURLForGuts(layoutGuts);
				MADQP_EQ_INT(MADQPSQLiteInt(layoutStore,
					@"SELECT COUNT(*) AS v FROM \"RptqDocumentElement\" WHERE \"kind\" = 'RptqDocumentElementLabelDataField';"),
					4, "the generated layout has one element per public output");
			}
		}

		// Canonical normalization of an abbreviated program (lowercase keywords and
		// bare joins become the canonical uppercase explicit form).
		NSURL *abbreviatedURL = [root URLByAppendingPathComponent: @"abbreviated.mad" isDirectory: NO];
		NSString *abbreviatedText =
			@"select x.OrderCode as code, y.Email as email "
			@"from (select o.OrderCode as OrderCode, o.AccountId as AccountId from alpha.Orders as o) as x "
			@"left join beta.Accounts as y on x.AccountId = y.AccountId "
			@"order by x.OrderCode asc;";
		MADHeadlessDocument *abbreviated = MADQPCreateDocument(abbreviatedURL, abbreviatedText, fixture, &error);
		MADQP_CHECK(abbreviated != nil, "the abbreviated document was created");
		if (abbreviated != nil) {
			MADHeadlessDocument *document = [MADHeadlessDocument documentWithContentsOfURL: abbreviatedURL error: &error];
			MADQLDocumentStoredProgram *program = document != nil
				? [MADQLDocumentPersistence readProgramFromStore: document.storeContext.store error: &error] : nil;
			MADQP_CHECK(program != nil, "the abbreviated definition validates");
			if (program != nil) {
				NSString *canonical = program.canonicalText;
				MADQP_CHECK([canonical rangeOfString: @"LEFT OUTER JOIN"].location != NSNotFound,
							"bare left join is normalized to LEFT OUTER JOIN");
				MADQP_CHECK([canonical rangeOfString: @"SELECT"].location != NSNotFound,
							"lowercase SELECT is normalized to uppercase");
				MADQP_CHECK([canonical rangeOfString: @"ORDER BY"].location != NSNotFound,
							"lowercase ORDER BY is normalized");
				MADQLStatementParseResult *parsedAgain = MADQLParseStatement(canonical);
				MADQP_CHECK(parsedAgain.succeeded && parsedAgain.statement != nil,
							"normalized canonical text re-parses");
				if (parsedAgain.statement != nil) {
					MADQP_EQ_ID(MADQLCanonicalTextForStatement(parsedAgain.statement), canonical,
								"normalized canonical text emits identically");
				}
			}
		}

		// Abbreviated inner joins normalize to INNER JOIN without changing the tree.
		NSURL *innerURL = [root URLByAppendingPathComponent: @"inner-abbreviated.mad" isDirectory: NO];
		NSString *innerText =
			@"select x.OrderCode as code, l.Item as item "
			@"from alpha.Orders as x join alpha.Lines as l on x.OrderId = l.OrderId "
			@"order by x.OrderCode asc, l.Item asc;";
		MADHeadlessDocument *inner = MADQPCreateDocument(innerURL, innerText, fixture, &error);
		MADQP_CHECK(inner != nil, "the abbreviated inner-join document was created");
		if (inner != nil) {
			MADHeadlessDocument *document = [MADHeadlessDocument documentWithContentsOfURL: innerURL error: &error];
			MADQLDocumentStoredProgram *program = document != nil
				? [MADQLDocumentPersistence readProgramFromStore: document.storeContext.store error: &error] : nil;
			MADQP_CHECK(program != nil, "the abbreviated inner-join definition validates");
			if (program != nil) {
				MADQP_CHECK([program.canonicalText rangeOfString: @"INNER JOIN"].location != NSNotFound,
							"bare join is normalized to INNER JOIN");
				MADQLStatementParseResult *parsedAgain = MADQLParseStatement(program.canonicalText);
				if (parsedAgain.statement != nil) {
					MADQP_EQ_ID(MADQLCanonicalTextForStatement(parsedAgain.statement), program.canonicalText,
								"the normalized inner join re-emits identically");
				}
			}
		}

		// Exact decimal literal scale is preserved through persisted canonical text.
		NSURL *literalURL = [root URLByAppendingPathComponent: @"literal.mad" isDirectory: NO];
		MADHeadlessDocument *literal = MADQPCreateDocument(literalURL, MADQPLiteralProgramText(), fixture, &error);
		MADQP_CHECK(literal != nil, "the decimal-literal document was created");
		if (literal != nil) {
			MADHeadlessDocument *document = [MADHeadlessDocument documentWithContentsOfURL: literalURL error: &error];
			MADQP_CHECK(document != nil, "the decimal-literal document reopens");
			if (document != nil) {
				MADQLDocumentStoredProgram *program = [MADQLDocumentPersistence readProgramFromStore:
					document.storeContext.store error: &error];
				MADQP_CHECK(program != nil, "the decimal-literal definition validates");
				if (program != nil) {
					MADQP_CHECK([program.canonicalText rangeOfString: @"100.00"].location != NSNotFound,
								"the 100.00 literal scale is retained");
					MADQP_CHECK([program.canonicalText rangeOfString: @"250.50"].location != NSNotFound,
								"the 250.50 literal scale is retained");
					MADQLStatementParseResult *parsedAgain = MADQLParseStatement(program.canonicalText);
					if (parsedAgain.statement != nil) {
						MADQP_EQ_ID(MADQLCanonicalTextForStatement(parsedAgain.statement), program.canonicalText,
									"decimal literals round-trip canonically");
					}
				}
				MADQPTestProvider *provider = [[MADQPTestProvider alloc] init];
				error = nil;
				MADQP_CHECK(MADQPRefreshDocument(document, literalURL, provider, nil, NULL, &error),
							"the decimal-literal document refreshes");
				if (error == nil) {
					MADQP_EQ_ID(MADQPResultRowStrings(document, document.currentResult.columnKeys),
								(@[ @"A-100|250.50", @"A-200|100.00" ]),
								"exact decimal literal filtering runs offline");
					MADQP_EQ_INT(document.currentResult.columns[@"amount"].dataPercision, 2,
								 "the decimal literal result keeps scale 2");
				}
			}
		}

		// Quoting, escaping and reserved aliases round-trip and execute.
		NSURL *quotingURL = [root URLByAppendingPathComponent: @"quoting.mad" isDirectory: NO];
		MADHeadlessDocument *quoting = MADQPCreateDocument(quotingURL, MADQPQuotingProgramText(), fixture, &error);
		MADQP_CHECK(quoting != nil, "the quoted/escaped document was created");
		if (quoting != nil) {
			MADHeadlessDocument *document = [MADHeadlessDocument documentWithContentsOfURL: quotingURL error: &error];
			MADQP_CHECK(document != nil, "the quoted document reopens");
			if (document != nil) {
				MADQLDocumentStoredProgram *program = [MADQLDocumentPersistence readProgramFromStore:
					document.storeContext.store error: &error];
				MADQP_CHECK(program != nil, "the quoted definition validates");
				if (program != nil) {
					NSString *canonical = program.canonicalText;
					MADQP_CHECK([canonical rangeOfString: @"\"Order.Table\""].location != NSNotFound,
								"quoted table name is preserved");
					MADQP_CHECK([canonical rangeOfString: @"\"total.amount\""].location != NSNotFound,
								"quoted dotted field name is preserved");
					MADQP_CHECK([canonical rangeOfString: @"\"select\""].location != NSNotFound,
								"reserved alias is quoted canonically");
					MADQP_CHECK([canonical rangeOfString: @"\"a\"\"b\""].location != NSNotFound,
								"escaped quote in an alias is preserved");
					MADQP_CHECK([canonical rangeOfString: @"'it''s'"].location != NSNotFound,
								"escaped quote in a string literal is preserved");
					MADQLStatementParseResult *parsedAgain = MADQLParseStatement(canonical);
					if (parsedAgain.statement != nil) {
						MADQP_EQ_ID(MADQLCanonicalTextForStatement(parsedAgain.statement), canonical,
									"quoted canonical text emits identically");
					}
				}
				MADQPTestProvider *provider = [[MADQPTestProvider alloc] init];
				error = nil;
				MADQP_CHECK(MADQPRefreshDocument(document, quotingURL, provider, nil, NULL, &error),
							"the quoted document refreshes");
				if (error == nil) {
					MADQP_EQ_ID(document.currentResult.columnKeys, (@[ @"select", @"a\"b" ]),
								"decoded output keys round-trip");
					MADQP_EQ_ID(MADQPResultRowStrings(document, document.currentResult.columnKeys),
								(@[ @"12.50|yes" ]),
								"quoted fields and escaped string predicates execute correctly");
				}
			}
		}

		// Shared intermediate (WITH used twice): stored once, materialized once,
		// never duplicated or inlined wrongly.
		NSURL *sharedURL = [root URLByAppendingPathComponent: @"shared.mad" isDirectory: NO];
		MADHeadlessDocument *shared = MADQPCreateDocument(sharedURL, MADQPSharedProgramText(), fixture, &error);
		MADQP_CHECK(shared != nil, "the shared-intermediate document was created");
		if (shared != nil) {
			NSURL *sharedGuts = MADQPUnpackGuts(sharedURL, root, @"shared", NULL);
			NSURL *sharedStore = MADQPStoreURLForGuts(sharedGuts);
			MADQP_EQ_INT(MADQPSQLiteInt(sharedStore, @"SELECT COUNT(*) AS v FROM \"RptqMADQLQueryNode\";"), 2,
						 "a shared WITH node is stored once beside the root");
			MADQP_EQ_INT(MADQPSQLiteInt(sharedStore,
				@"SELECT COUNT(*) AS v FROM \"RptqMADQLQueryNode\" WHERE \"kind\" = 1;"), 1,
				"there is exactly one WITH definition node");
			MADQP_EQ_INT(MADQPSQLiteInt(sharedStore, @"SELECT COUNT(*) AS v FROM \"RptqQuery\";"), 2,
						 "bridge queries are created once per node, not per input reference");
			MADHeadlessDocument *document = [MADHeadlessDocument documentWithContentsOfURL: sharedURL error: &error];
			MADQP_CHECK(document != nil, "the shared-intermediate document reopens");
			if (document != nil) {
				MADQLDocumentStoredProgram *program = [MADQLDocumentPersistence readProgramFromStore:
					document.storeContext.store error: &error];
				MADQP_CHECK(program != nil, "the shared-intermediate definition validates");
				if (program != nil) {
					MADQP_EQ_UINT(program.queryIDByNodeID.count, 2,
								  "the shared node keeps one stable identity");
					MADQP_EQ_UINT(MADQPCountOccurrences(program.canonicalText, @"WITH OrderView AS"), 1,
								  "canonical text contains one WITH definition");
				}
				MADQPTestProvider *provider = [[MADQPTestProvider alloc] init];
				NSArray<MADQLExecutionRecord *> *trace = nil;
				error = nil;
				MADQP_CHECK(MADQPRefreshDocument(document, sharedURL, provider, nil, &trace, &error),
							"the shared-intermediate document refreshes");
				if (error == nil) {
					MADQP_EQ_ID(document.currentResult.columnKeys, (@[ @"first_code", @"second_code" ]),
								"the shared self-join projection is preserved");
					MADQP_EQ_UINT(document.currentResult.numberOfRows, 3,
								  "the shared node produces the expected self-join multiplicity");
					MADQP_EQ_ID(MADQPResultRowStrings(document, document.currentResult.columnKeys),
								(@[ @"A-100|A-200", @"A-100|A-200", @"A-200|A-200" ]),
								"the shared intermediate is joined without duplication or wrong inlining");
					MADQP_EQ_UINT(trace.count, 2, "the shared node and root execute once each");
				}
			}
		}
	}
	MADQPRemoveURL(root);
}

static void madqpTestStructuralValidationRefusesMalformedStores(void) {
	NSURL *root = MADQPNewRootDirectory();
	@autoreleasepool {
		MADQPFixture *fixture = [MADQPFixture standardFixtureInRoot: root];
		NSURL *docURL = [root URLByAppendingPathComponent: @"structural-base.mad" isDirectory: NO];
		NSError *error = nil;
		MADHeadlessDocument *doc = MADQPCreateDocument(docURL, MADQPStandardProgramText(), fixture, &error);
		MADQP_CHECK(doc != nil, "the structural base document was created");
		NSURL *baseGuts = MADQPUnpackGuts(docURL, root, @"structural-base", &error);
		MADQP_CHECK(baseGuts != nil, "the structural base archive unpacks");
		NSURL *baseStore = MADQPStoreURLForGuts(baseGuts);

		// Duplicate node ID: rebuild the node table without its primary key and copy
		// a non-root node row under the same node ID.
		MADQPMutateAndExpectInvalid(baseStore, root, @"duplicate-node",
			@"ALTER TABLE \"RptqMADQLQueryNode\" RENAME TO \"RptqMADQLQueryNode_old\";"
			@"CREATE TABLE \"RptqMADQLQueryNode\" AS SELECT * FROM \"RptqMADQLQueryNode_old\";"
			@"INSERT INTO \"RptqMADQLQueryNode\" SELECT \"nodeID\", \"programID\", \"scopeParentNodeID\", \"kind\", "
			@"\"name\", \"nameQuoted\", \"distinct\", \"queryID\", \"projectionMode\", \"ordinal\" + 100, \"spanStart\", \"spanEnd\" "
			@"FROM \"RptqMADQLQueryNode_old\" WHERE \"nodeID\" <> (SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\");"
			@"DROP TABLE \"RptqMADQLQueryNode_old\";",
			NO, @"duplicate_node_id", "a duplicated query node ID is refused");

		// Duplicate query bridge identity across two query nodes.
		MADQPMutateAndExpectInvalid(baseStore, root, @"duplicate-query",
			@"UPDATE \"RptqMADQLQueryNode\" SET \"queryID\" = "
			@"(SELECT \"queryID\" FROM \"RptqMADQLQueryNode\" WHERE \"nodeID\" = "
			@"(SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\") LIMIT 1) "
			@"WHERE \"nodeID\" <> (SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\");",
			NO, @"duplicate_query_id", "a duplicate bridge query ID is refused");

		// Dangling expression reference from a select item.
		MADQPMutateAndExpectInvalid(baseStore, root, @"dangling-expression",
			@"UPDATE \"RptqMADQLSelectItem\" SET \"expressionID\" = 999999 WHERE \"nodeID\" = "
			@"(SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\" LIMIT 1) AND \"ordinal\" = 0;",
			NO, @"dangling_expression", "a dangling select-item expression reference is refused");

		// Orphan select-item row naming a missing node.
		MADQPMutateAndExpectInvalid(baseStore, root, @"dangling-select-item-node",
			@"INSERT INTO \"RptqMADQLSelectItem\" (\"nodeID\", \"ordinal\", \"kind\", \"starQualifier\", "
			@"\"starQualifierQuoted\", \"expressionID\", \"alias\", \"aliasQuoted\", \"aliasWasExplicitAS\") "
			@"SELECT 'ghost', \"ordinal\", \"kind\", \"starQualifier\", \"starQualifierQuoted\", \"expressionID\", "
			@"\"alias\", \"aliasQuoted\", \"aliasWasExplicitAS\" FROM \"RptqMADQLSelectItem\" "
			@"WHERE \"nodeID\" = (SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\" LIMIT 1) AND \"ordinal\" = 0;",
			NO, @"dangling_select_item_node", "an orphan select item node reference is refused");

		// Dangling relation target.
		MADQPMutateAndExpectInvalid(baseStore, root, @"dangling-relation",
			@"UPDATE \"RptqMADQLRelation\" SET \"kind\" = 1, \"targetNodeID\" = 'ghost', \"sourceID\" = NULL, \"alias\" = 'g' "
			@"WHERE \"identifier\" = (SELECT \"identifier\" FROM \"RptqMADQLRelation\" "
			@"WHERE \"kind\" = 0 AND \"parentRelationID\" IS NOT NULL LIMIT 1);",
			NO, @"dangling_relation", "a dangling derived relation target is refused");

		// Orphan order-key and output rows naming missing nodes.
		MADQPMutateAndExpectInvalid(baseStore, root, @"dangling-order-key-node",
			@"INSERT INTO \"RptqMADQLOrderKey\" (\"nodeID\", \"kind\", \"ordinal\", \"direction\", \"nullsPlacement\", \"nullsWasExplicit\") "
			@"VALUES ('ghost', 0, 0, 0, 0, 0);",
			NO, @"dangling_order_key_node", "an orphan order-key node reference is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"dangling-output-node",
			@"INSERT INTO \"RptqMADQLOutput\" (\"nodeID\", \"ordinal\", \"outputIdentifier\", \"key\", \"keyQuoted\", "
			@"\"valueKind\", \"decimalScale\", \"nullable\", \"fieldID\") "
			@"SELECT 'ghost', \"ordinal\", \"outputIdentifier\", \"key\", \"keyQuoted\", \"valueKind\", \"decimalScale\", "
			@"\"nullable\", \"fieldID\" FROM \"RptqMADQLOutput\" WHERE \"nodeID\" = "
			@"(SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\" LIMIT 1) AND \"ordinal\" = 0;",
			NO, @"dangling_output_node", "an orphan output node reference is refused");

		// Cross-node expression ownership.
		MADQPMutateAndExpectInvalid(baseStore, root, @"cross-node-expression",
			@"UPDATE \"RptqMADQLExpression\" SET \"nodeID\" = "
			@"(SELECT \"nodeID\" FROM \"RptqMADQLQueryNode\" WHERE \"nodeID\" <> "
			@"(SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\") LIMIT 1) "
			@"WHERE \"identifier\" = (SELECT \"expressionID\" FROM \"RptqMADQLSelectItem\" "
			@"WHERE \"nodeID\" = (SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\") AND \"ordinal\" = 0 LIMIT 1);",
			NO, @"cross_node_expression", "an expression owned by another node is refused");

		// Expression cycle.
		MADQPMutateAndExpectInvalid(baseStore, root, @"expression-cycle",
			@"UPDATE \"RptqMADQLExpression\" SET \"leftID\" = \"identifier\" WHERE \"kind\" = 5 AND \"identifier\" = "
			@"(SELECT MIN(\"identifier\") FROM \"RptqMADQLExpression\" WHERE \"kind\" = 5);",
			NO, @"expression_cycle", "an expression cycle is refused");

		// Scope-parent and relation-tree cycles.
		MADQPMutateAndExpectInvalid(baseStore, root, @"scope-cycle",
			@"UPDATE \"RptqMADQLQueryNode\" SET \"scopeParentNodeID\" = \"nodeID\" WHERE \"nodeID\" = "
			@"(SELECT \"nodeID\" FROM \"RptqMADQLQueryNode\" WHERE \"nodeID\" <> "
			@"(SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\") AND \"kind\" = 0 LIMIT 1);",
			NO, @"invalid_node_scope", "a query-node scope cycle is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"relation-cycle",
			@"UPDATE \"RptqMADQLRelation\" SET \"parentRelationID\" = \"identifier\" WHERE \"identifier\" = "
			@"(SELECT MIN(\"identifier\") FROM \"RptqMADQLRelation\" WHERE \"parentRelationID\" IS NULL);",
			NO, @"invalid_relation_tree", "a relation-tree cycle is refused");

		// Unreachable node.
		MADQPMutateAndExpectInvalid(baseStore, root, @"unreachable-node",
			@"INSERT INTO \"RptqMADQLQueryNode\" (\"nodeID\", \"programID\", \"scopeParentNodeID\", \"kind\", \"name\", "
			@"\"nameQuoted\", \"distinct\", \"queryID\", \"projectionMode\", \"ordinal\", \"spanStart\", \"spanEnd\") "
			@"SELECT 'q99', \"programID\", NULL, 0, 'orphan', 0, 0, 99999, 1, "
			@"(SELECT MAX(\"ordinal\") + 1 FROM \"RptqMADQLQueryNode\"), NULL, NULL FROM \"RptqMADQLQueryNode\" LIMIT 1;",
			NO, @"unreachable_node", "an unreachable query node is refused");

		// Orphan expression.
		MADQPMutateAndExpectInvalid(baseStore, root, @"orphan-expression",
			@"INSERT INTO \"RptqMADQLExpression\" (\"nodeID\", \"ownerKind\", \"ownerID\", \"kind\", \"operation\", "
			@"\"literalKind\", \"literalText\", \"literalBoolean\", \"parameterName\", \"aggregateKind\", "
			@"\"aggregateDistinct\", \"aggregateStar\") "
			@"SELECT (SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\"), 0, 999999, 2, 0, 1, '1', 0, NULL, 0, 0, 0 "
			@"FROM \"RptqMADQLQueryNode\" LIMIT 1;",
			NO, @"orphan_expression", "an orphan expression row is refused");
		// Ownership and shape enforcement added by the independent review.
		MADQPMutateAndExpectInvalid(baseStore, root, @"foreign-program-source",
			@"INSERT INTO \"RptqMADQLSource\" (\"programID\", \"ordinal\", \"logicalName\", \"logicalNameQuoted\", \"databaseID\") "
			@"SELECT 2, (SELECT MAX(\"ordinal\") + 1 FROM \"RptqMADQLSource\"), 'foreign', 0, "
			@"(SELECT \"databaseID\" FROM \"RptqMADQLSource\" LIMIT 1);",
			NO, @"foreign_program_rows", "a row tagged for another program is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"orphan-name-path",
			@"INSERT INTO \"RptqMADQLNamePath\" (\"ownerKind\", \"ownerID\", \"ordinal\", \"component\", \"quoted\") "
			@"VALUES (99, 999999, 0, 'ghost', 0);",
			NO, @"orphan_name_path", "an unclaimed identifier path is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"child-expression-owner",
			@"UPDATE \"RptqMADQLExpression\" SET \"ownerKind\" = 0, \"ownerID\" = 0 WHERE \"identifier\" = "
			@"(SELECT MIN(\"leftID\") FROM \"RptqMADQLExpression\" WHERE \"leftID\" IS NOT NULL);",
			NO, @"invalid_expression_owner", "a child expression with a contradictory owner is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"binary-with-comparison-operator",
			@"UPDATE \"RptqMADQLExpression\" SET \"kind\" = 4 WHERE \"kind\" = 5 AND \"identifier\" = "
			@"(SELECT MIN(\"identifier\") FROM \"RptqMADQLExpression\" WHERE \"kind\" = 5);",
			NO, @"invalid_expression", "a binary expression with a comparison operator is refused");

		// Ordinal gaps on select items, relations, order keys, outputs, parameters,
		// sources and nodes.
		MADQPMutateAndExpectInvalid(baseStore, root, @"select-item-ordinal",
			@"UPDATE \"RptqMADQLSelectItem\" SET \"ordinal\" = \"ordinal\" + 10 WHERE \"nodeID\" = "
			@"(SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\") AND \"ordinal\" = 1;",
			NO, @"invalid_select_item_ordinal", "a select-item ordinal gap is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"relation-ordinal",
			@"UPDATE \"RptqMADQLRelation\" SET \"ordinal\" = \"ordinal\" + 10 WHERE \"identifier\" = "
			@"(SELECT \"identifier\" FROM \"RptqMADQLRelation\" WHERE \"nodeID\" = "
			@"(SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\") AND \"ordinal\" = 0 LIMIT 1);",
			NO, @"invalid_relation_ordinal", "a relation ordinal gap is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"order-key-ordinal",
			@"UPDATE \"RptqMADQLOrderKey\" SET \"ordinal\" = \"ordinal\" + 5 WHERE \"nodeID\" = "
			@"(SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\") AND \"kind\" = 0 AND \"ordinal\" = 0;",
			NO, @"invalid_order_key", "an order-key ordinal gap is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"output-ordinal",
			@"UPDATE \"RptqMADQLOutput\" SET \"ordinal\" = \"ordinal\" + 10 WHERE \"nodeID\" = "
			@"(SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\") AND \"ordinal\" = 1;",
			NO, @"output_mismatch", "an output ordinal gap is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"parameter-ordinal",
			@"UPDATE \"RptqMADQLParameter\" SET \"ordinal\" = 5 WHERE \"ordinal\" = 0;",
			NO, @"invalid_parameter_ordinal", "a parameter ordinal gap is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"source-ordinal",
			@"UPDATE \"RptqMADQLSource\" SET \"ordinal\" = 5 WHERE \"ordinal\" = 0;",
			NO, @"invalid_source_ordinal", "a source ordinal gap is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"node-ordinal",
			@"UPDATE \"RptqMADQLQueryNode\" SET \"ordinal\" = 50 WHERE \"nodeID\" = "
			@"(SELECT \"nodeID\" FROM \"RptqMADQLQueryNode\" WHERE \"nodeID\" <> "
			@"(SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\") LIMIT 1);",
			NO, @"invalid_node_ordinal", "a query-node ordinal gap is refused");

		// Bad output metadata.
		MADQPMutateAndExpectInvalid(baseStore, root, @"output-nullable",
			@"UPDATE \"RptqMADQLOutput\" SET \"nullable\" = 1 - \"nullable\" WHERE \"nodeID\" = "
			@"(SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\") AND \"ordinal\" = 0;",
			NO, @"output_mismatch", "contradictory output nullability is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"output-kind",
			@"UPDATE \"RptqMADQLOutput\" SET \"valueKind\" = 99 WHERE \"nodeID\" = "
			@"(SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\") AND \"ordinal\" = 0;",
			NO, @"output_mismatch", "contradictory output kind metadata is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"output-scale",
			@"UPDATE \"RptqMADQLOutput\" SET \"decimalScale\" = \"decimalScale\" + 1 WHERE \"nodeID\" = "
			@"(SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\") AND \"ordinal\" = 0;",
			NO, @"output_mismatch", "contradictory output decimal scale is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"output-identity",
			@"UPDATE \"RptqMADQLOutput\" SET \"outputIdentifier\" = 'wrong' WHERE \"nodeID\" = "
			@"(SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\") AND \"ordinal\" = 0;",
			NO, @"output_mismatch", "a wrong stable output identity is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"output-cross-field",
			@"UPDATE \"RptqMADQLOutput\" SET \"fieldID\" = 999999 WHERE \"nodeID\" = "
			@"(SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\") AND \"ordinal\" = 0;",
			NO, @"dangling_field_bridge", "a dangling output field bridge is refused");

		// Bad bridge query, document root, and field rows.
		MADQPMutateAndExpectInvalid(baseStore, root, @"dangling-query-bridge",
			@"UPDATE \"RptqMADQLQueryNode\" SET \"queryID\" = 999999 WHERE \"nodeID\" = "
			@"(SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\");",
			NO, @"dangling_query_bridge", "a dangling query bridge reference is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"root-query-mismatch",
			@"UPDATE \"RptqDocument\" SET \"rootQuery_identifier\" = "
			@"(SELECT \"queryID\" FROM \"RptqMADQLQueryNode\" WHERE \"nodeID\" <> "
			@"(SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\") LIMIT 1) "
			@"WHERE \"identifier\" = (SELECT MIN(\"identifier\") FROM \"RptqDocument\");",
			NO, @"root_query_mismatch", "a document root query mismatch is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"field-output-key",
			@"UPDATE \"RptqQueryField\" SET \"outputKey\" = 'WRONG' WHERE \"identifier\" = "
			@"(SELECT \"fieldID\" FROM \"RptqMADQLOutput\" WHERE \"nodeID\" = "
			@"(SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\") AND \"ordinal\" = 0 LIMIT 1);",
			NO, @"output_bridge_mismatch", "a bridge field output-key mismatch is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"field-output-index",
			@"UPDATE \"RptqQueryField\" SET \"outputIndex\" = \"outputIndex\" + 1 WHERE \"identifier\" = "
			@"(SELECT \"fieldID\" FROM \"RptqMADQLOutput\" WHERE \"nodeID\" = "
			@"(SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\") AND \"ordinal\" = 0 LIMIT 1);",
			NO, @"output_bridge_mismatch", "a bridge field output-index mismatch is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"field-ownership",
			@"UPDATE \"RptqQueryField\" SET \"inQueryTable_identifier\" = "
			@"(SELECT \"identifier\" FROM \"RptqQueryTable\" WHERE \"inQuery_identifier\" = "
			@"(SELECT \"queryID\" FROM \"RptqMADQLQueryNode\" WHERE \"nodeID\" <> "
			@"(SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\") LIMIT 1) LIMIT 1) WHERE \"identifier\" = "
			@"(SELECT \"fieldID\" FROM \"RptqMADQLOutput\" WHERE \"nodeID\" = "
			@"(SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\") AND \"ordinal\" = 0 LIMIT 1);",
			NO, @"field_ownership_mismatch", "a field owned by another query is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"field-schema",
			@"UPDATE \"RptqQueryField\" SET \"databaseSchemaField_identifier\" = 999999 WHERE \"identifier\" = "
			@"(SELECT \"fieldID\" FROM \"RptqMADQLOutput\" WHERE \"nodeID\" = "
			@"(SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\") AND \"ordinal\" = 0 LIMIT 1);",
			NO, @"dangling_schema_field", "a dangling schema field reference is refused");

		// Layout reference to an unknown field.
		MADQPMutateAndExpectInvalid(baseStore, root, @"layout-unknown-field",
			@"UPDATE \"RptqDocumentElement\" SET \"referencesQueryField_identifier\" = 999999 WHERE \"identifier\" = "
			@"(SELECT MIN(\"identifier\") FROM \"RptqDocumentElement\" WHERE \"referencesQueryField_identifier\" IS NOT NULL);",
			NO, @"invalid_field_reference", "a layout reference to a non-public field is refused");

		// Missing source database row and duplicate parameter declarations.
		MADQPMutateAndExpectInvalid(baseStore, root, @"source-database",
			@"UPDATE \"RptqMADQLSource\" SET \"databaseID\" = 999999 WHERE \"ordinal\" = 0;",
			NO, @"dangling_source_database", "a source row naming a missing database is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"duplicate-parameter",
			@"INSERT INTO \"RptqMADQLParameter\" (\"programID\", \"ordinal\", \"name\", \"nameQuoted\", "
			@"\"typeKind\", \"precision\", \"scale\", \"nullable\") "
			@"SELECT \"programID\", (SELECT MAX(\"ordinal\") + 1 FROM \"RptqMADQLParameter\"), \"name\", \"nameQuoted\", "
			@"\"typeKind\", \"precision\", \"scale\", \"nullable\" FROM \"RptqMADQLParameter\" LIMIT 1;",
			NO, @"secondary_text_mismatch", "a duplicate parameter declaration is refused");
		MADQPMutateAndExpectInvalid(baseStore, root, @"expression-kind",
			@"UPDATE \"RptqMADQLExpression\" SET \"kind\" = 99 WHERE \"identifier\" = "
			@"(SELECT \"expressionID\" FROM \"RptqMADQLSelectItem\" WHERE \"nodeID\" = "
			@"(SELECT \"rootNodeID\" FROM \"RptqMADQLProgram\") AND \"ordinal\" = 0 LIMIT 1);",
			NO, @"invalid_expression", "an unknown expression kind is refused");
	}
	MADQPRemoveURL(root);
}

static NSString *MADQPApplyBaseProgramText(void) {
	return @"SELECT o.OrderId AS OrderId, o.OrderCode AS code, o.Amount AS amount, o.Paid AS paid\n"
		   @"FROM alpha.Orders AS o\n"
		   @"WHERE o.Amount >= 0.00\n"
		   @"ORDER BY o.OrderCode ASC;";
}

static NSString *MADQPApplyAliasRenameProgramText(void) {
	return @"SELECT o.OrderId AS OrderId, o.OrderCode AS code_renamed, o.Amount AS amount, o.Paid AS paid\n"
		   @"FROM alpha.Orders AS o\n"
		   @"WHERE o.Amount >= 0.00\n"
		   @"ORDER BY o.OrderCode ASC;";
}

static NSString *MADQPApplyReorderProgramText(void) {
	return @"SELECT o.Amount AS amount, o.OrderId AS OrderId, o.OrderCode AS code, o.Paid AS paid\n"
		   @"FROM alpha.Orders AS o\n"
		   @"WHERE o.Amount >= 0.00\n"
		   @"ORDER BY o.OrderCode ASC;";
}

static NSString *MADQPApplyPredicateProgramText(void) {
	return @"SELECT o.OrderId AS OrderId, o.OrderCode AS code, o.Amount AS amount, o.Paid AS paid\n"
		   @"FROM alpha.Orders AS o\n"
		   @"WHERE o.Amount > 100.00\n"
		   @"ORDER BY o.OrderCode ASC;";
}

static NSString *MADQPApplyTableChangeProgramText(void) {
	return @"SELECT l.OrderId AS OrderId, l.Item AS code, l.Qty AS amount, l.Qty AS paid\n"
		   @"FROM alpha.Lines AS l\n"
		   @"WHERE l.Qty >= 0\n"
		   @"ORDER BY l.Item ASC;";
}

static NSString *MADQPApplySourceChangeProgramText(void) {
	return @"SELECT o.AccountId AS OrderId, o.Email AS code, o.AccountId AS amount, o.AccountId AS paid\n"
		   @"FROM beta.Accounts AS o\n"
		   @"WHERE o.AccountId >= 0\n"
		   @"ORDER BY o.Email ASC;";
}

static NSString *MADQPApplyRemoveOutputProgramText(void) {
	return @"SELECT o.OrderId AS OrderId, o.OrderCode AS code, o.Paid AS paid\n"
		   @"FROM alpha.Orders AS o\n"
		   @"WHERE o.Amount >= 0.00\n"
		   @"ORDER BY o.OrderCode ASC;";
}

static NSString *MADQPApplyTypeChangeProgramText(void) {
	return @"SELECT o.OrderId AS OrderId, o.OrderCode AS code, o.OrderCode AS amount, o.Paid AS paid\n"
		   @"FROM alpha.Orders AS o\n"
		   @"WHERE o.Amount >= 0.00\n"
		   @"ORDER BY o.OrderCode ASC;";
}

static NSString *MADQPApplyScaleChangeProgramText(void) {
	return @"SELECT o.OrderId AS OrderId, o.OrderCode AS code, o.Amount * 1.000 AS amount, o.Paid AS paid\n"
		   @"FROM alpha.Orders AS o\n"
		   @"WHERE o.Amount >= 0.00\n"
		   @"ORDER BY o.OrderCode ASC;";
}

static NSDictionary<NSString *, NSNumber *> *MADQPRootFieldIDByKey(NSURL *storeURL) {
	NSArray<NSDictionary<NSString *, id> *> *rows = MADQPSQLiteRows(storeURL,
		@"SELECT qf.\"outputKey\" AS key, qf.\"identifier\" AS fieldID FROM \"RptqQueryField\" qf "
		@"JOIN \"RptqQueryTable\" qt ON qf.\"inQueryTable_identifier\" = qt.\"identifier\" "
		@"WHERE qt.\"inQuery_identifier\" = (SELECT \"rootQuery_identifier\" FROM \"RptqDocument\" ORDER BY \"identifier\" LIMIT 1) "
		@"ORDER BY qf.\"outputIndex\";");
	NSMutableDictionary<NSString *, NSNumber *> *result = [NSMutableDictionary dictionary];
	for (NSDictionary<NSString *, id> *row in rows) {
		if ([row[@"key"] isKindOfClass: [NSString class]] && [row[@"fieldID"] isKindOfClass: [NSNumber class]]) {
			result[row[@"key"]] = row[@"fieldID"];
		}
	}
	return result;
}

static NSArray<NSDictionary<NSString *, id> *> *MADQPRootFieldRows(NSURL *storeURL) {
	return MADQPSQLiteRows(storeURL,
		@"SELECT qf.\"outputKey\" AS key, qf.\"outputIndex\" AS outputIndex, qf.\"identifier\" AS fieldID "
		@"FROM \"RptqQueryField\" qf JOIN \"RptqQueryTable\" qt ON qf.\"inQueryTable_identifier\" = qt.\"identifier\" "
		@"WHERE qt.\"inQuery_identifier\" = (SELECT \"rootQuery_identifier\" FROM \"RptqDocument\" ORDER BY \"identifier\" LIMIT 1) "
		@"ORDER BY qf.\"outputIndex\";");
}

static NSArray<NSDictionary<NSString *, id> *> *MADQPLayoutFieldReferences(NSURL *storeURL) {
	return MADQPSQLiteRows(storeURL,
		@"SELECT \"identifier\" AS elementID, \"referencesQueryField_identifier\" AS fieldID, "
		@"COALESCE(\"fieldID\", '') AS cachedKey, COALESCE(\"tableID\", '') AS cachedTable "
		@"FROM \"RptqDocumentElement\" WHERE \"referencesQueryField_identifier\" IS NOT NULL "
		@"ORDER BY \"identifier\";");
}

static long long MADQPElementIDForField(NSURL *storeURL, long long fieldID) {
	return MADQPSQLiteInt(storeURL, [NSString stringWithFormat:
		@"SELECT MIN(\"identifier\") AS v FROM \"RptqDocumentElement\" "
		@"WHERE \"referencesQueryField_identifier\" = %lld;", fieldID]);
}

static BOOL MADQPApplyProgramToURL(NSURL *baseDocumentURL,
								   NSString *programText,
								   NSURL *outURL,
								   NSString *ifMatch,
								   NSError **error) {
	MADHeadlessDocument *document = [MADHeadlessDocument documentWithContentsOfURL: baseDocumentURL error: error];
	if (document == nil) return NO;
	NSError *parseError = nil;
	MADQLStatement *program = MADQPParseProgram(programText, &parseError);
	if (program == nil) {
		if (error) *error = parseError;
		return NO;
	}
	return [MADQLDocumentAuthoring applyProgram: program
									 toDocument: document
										 outURL: outURL
										 ifMatch: ifMatch
										   error: error];
}

static void madqpTestApplyCompatibleAndRefusals(void) {
	NSURL *root = MADQPNewRootDirectory();
	@autoreleasepool {
		MADQPFixture *fixture = [MADQPFixture standardFixtureInRoot: root];
		NSURL *baseURL = [root URLByAppendingPathComponent: @"apply-base.mad" isDirectory: NO];
		NSError *error = nil;
		MADHeadlessDocument *baseDoc = MADQPCreateDocument(baseURL, MADQPApplyBaseProgramText(), fixture, &error);
		MADQP_CHECK(baseDoc != nil, "the apply base document was created");
		if (baseDoc == nil) { MADQPRemoveURL(root); return; }
		NSData *baseBytes = [NSData dataWithContentsOfURL: baseURL options: 0 error: NULL];
		NSURL *baseGuts = MADQPUnpackGuts(baseURL, root, @"apply-base", &error);
		MADQP_CHECK(baseGuts != nil, "the apply base archive unpacks");
		NSURL *baseStore = MADQPStoreURLForGuts(baseGuts);
		NSDictionary<NSString *, NSNumber *> *baseFieldIDs = MADQPRootFieldIDByKey(baseStore);
		NSArray<NSDictionary<NSString *, id> *> *baseLayoutRefs = MADQPLayoutFieldReferences(baseStore);
		MADQP_EQ_UINT(baseFieldIDs.count, 4, "the base root has four bridged fields");
		MADQP_EQ_UINT(baseLayoutRefs.count, 4, "the base layout references four bridged fields");
		MADHeadlessDocument *baseOpened = [MADHeadlessDocument documentWithContentsOfURL: baseURL error: &error];
		MADQP_CHECK(baseOpened != nil, "the apply base opens for identity capture");
		MADQLDocumentStoredProgram *baseProgram = baseOpened != nil
			? [MADQLDocumentPersistence readProgramFromStore: baseOpened.storeContext.store error: &error] : nil;
		MADQP_CHECK(baseProgram != nil, "the apply base definition validates");

		// No-op apply preserves semantics, identities and layout.
		NSURL *noopURL = [root URLByAppendingPathComponent: @"apply-noop.mad" isDirectory: NO];
		NSString *ifMatch = [MADSHA256 hexStringForDigest:
			[MADSHA256 digestOfData: baseBytes]].lowercaseString;
		error = nil;
		MADQP_CHECK(MADQPApplyProgramToURL(baseURL, MADQPApplyBaseProgramText(), noopURL, ifMatch, &error),
					"a no-op apply with the correct if-match succeeds");
		MADQP_EQ_ID([NSData dataWithContentsOfURL: baseURL options: 0 error: NULL], baseBytes,
					"apply does not modify the original document");
		if ([[NSFileManager defaultManager] fileExistsAtPath: noopURL.path]) {
			MADHeadlessDocument *noopDoc = [MADHeadlessDocument documentWithContentsOfURL: noopURL error: &error];
			MADQP_CHECK(noopDoc != nil, "the no-op applied document reopens");
			MADQLDocumentStoredProgram *noopProgram = noopDoc != nil
				? [MADQLDocumentPersistence readProgramFromStore: noopDoc.storeContext.store error: &error] : nil;
			MADQP_CHECK(noopProgram != nil, "the no-op applied definition validates");
			if (noopProgram != nil && baseProgram != nil) {
				MADQP_EQ_ID(noopProgram.canonicalText, baseProgram.canonicalText, "no-op apply keeps canonical text");
				MADQP_EQ_ID(noopProgram.definitionDigest, baseProgram.definitionDigest, "no-op apply keeps the digest");
				MADQP_EQ_ID(noopProgram.queryIDByNodeID, baseProgram.queryIDByNodeID,
							"no-op apply keeps query identities");
				MADQP_EQ_ID(noopProgram.fieldIDByOutputIdentifier, baseProgram.fieldIDByOutputIdentifier,
							"no-op apply keeps field identities");
			}
			NSURL *noopGuts = MADQPUnpackGuts(noopURL, root, @"apply-noop-guts", NULL);
			NSURL *noopStore = MADQPStoreURLForGuts(noopGuts);
			MADQP_EQ_ID(MADQPRootFieldRows(noopStore), MADQPRootFieldRows(baseStore),
						"no-op apply leaves the bridge field rows unchanged");
			MADQP_EQ_ID(MADQPLayoutFieldReferences(noopStore), baseLayoutRefs,
						"no-op apply leaves the layout field references unchanged");
		}

		// Alias rename keeps the existing field identity and layout reference.
		NSURL *renamedURL = [root URLByAppendingPathComponent: @"apply-renamed.mad" isDirectory: NO];
		error = nil;
		MADQP_CHECK(MADQPApplyProgramToURL(baseURL, MADQPApplyAliasRenameProgramText(), renamedURL, nil, &error),
					"an output alias rename applies");
		if ([[NSFileManager defaultManager] fileExistsAtPath: renamedURL.path]) {
			NSURL *renamedGuts = MADQPUnpackGuts(renamedURL, root, @"apply-renamed-guts", NULL);
			NSURL *renamedStore = MADQPStoreURLForGuts(renamedGuts);
			NSDictionary<NSString *, NSNumber *> *renamedFields = MADQPRootFieldIDByKey(renamedStore);
			MADQP_EQ_ID(renamedFields[@"code_renamed"], baseFieldIDs[@"code"],
						"alias rename preserves the original field identity");
			MADQP_CHECK(renamedFields[@"code"] == nil, "the old alias is no longer a bridge output key");
			NSArray<NSDictionary<NSString *, id> *> *renamedLayout = MADQPLayoutFieldReferences(renamedStore);
			NSNumber *codeFieldID = baseFieldIDs[@"code"];
			BOOL foundRenamedReference = NO;
			for (NSDictionary<NSString *, id> *row in renamedLayout) {
				if ([row[@"fieldID"] isEqual: codeFieldID]) {
					foundRenamedReference = YES;
					MADQP_EQ_ID(row[@"cachedKey"], @"code_renamed", "the layout element fieldID caches the new key");
				}
			}
			MADQP_CHECK(foundRenamedReference, "the layout element still references the renamed field identity");
			MADHeadlessDocument *renamedDoc = [MADHeadlessDocument documentWithContentsOfURL: renamedURL error: &error];
			MADQP_CHECK(renamedDoc != nil, "the renamed document reopens");
			if (renamedDoc != nil) {
				MADQPTestProvider *provider = [[MADQPTestProvider alloc] init];
				error = nil;
				MADQP_CHECK(MADQPRefreshDocument(renamedDoc, renamedURL, provider, nil, NULL, &error),
							"the renamed document refreshes");
				if (error == nil) {
					MADQP_EQ_ID(renamedDoc.currentResult.columnKeys,
								(@[ @"OrderId", @"code_renamed", @"amount", @"paid" ]),
								"alias rename keeps the result column order");
				}
			}
		}

		// Projection reorder preserves each field identity and changes only order/index.
		NSURL *reorderedURL = [root URLByAppendingPathComponent: @"apply-reordered.mad" isDirectory: NO];
		error = nil;
		MADQP_CHECK(MADQPApplyProgramToURL(baseURL, MADQPApplyReorderProgramText(), reorderedURL, nil, &error),
					"a projection reorder applies");
		if ([[NSFileManager defaultManager] fileExistsAtPath: reorderedURL.path]) {
			NSURL *reorderedGuts = MADQPUnpackGuts(reorderedURL, root, @"apply-reordered-guts", NULL);
			NSURL *reorderedStore = MADQPStoreURLForGuts(reorderedGuts);
			NSDictionary<NSString *, NSNumber *> *reorderedFields = MADQPRootFieldIDByKey(reorderedStore);
			MADQP_EQ_ID(reorderedFields[@"amount"], baseFieldIDs[@"amount"],
						"projection reorder preserves the amount field identity");
			MADQP_EQ_ID(reorderedFields[@"OrderId"], baseFieldIDs[@"OrderId"],
						"projection reorder preserves the OrderId field identity");
			MADQP_EQ_ID(reorderedFields[@"code"], baseFieldIDs[@"code"],
						"projection reorder preserves the code field identity");
			MADQP_EQ_ID(reorderedFields[@"paid"], baseFieldIDs[@"paid"],
						"projection reorder preserves the paid field identity");
			NSArray<NSDictionary<NSString *, id> *> *reorderedRows = MADQPRootFieldRows(reorderedStore);
			NSMutableArray<NSString *> *order = [NSMutableArray array];
			for (NSDictionary<NSString *, id> *row in reorderedRows) [order addObject: row[@"key"]];
			MADQP_EQ_ID(order, (@[ @"amount", @"OrderId", @"code", @"paid" ]),
						"the bridge output order follows the new projection");
			for (NSUInteger index = 0; index < reorderedRows.count; index++) {
				MADQP_EQ_INT([reorderedRows[index][@"outputIndex"] longLongValue], (long long)index,
							 "bridge output indexes are renumbered contiguously");
			}
			MADQP_EQ_ID(MADQPLayoutFieldReferences(reorderedStore), baseLayoutRefs,
						"projection reorder leaves the layout references unchanged");
			MADHeadlessDocument *reorderedDoc = [MADHeadlessDocument documentWithContentsOfURL: reorderedURL error: &error];
			MADQP_CHECK(reorderedDoc != nil, "the reordered document reopens");
			if (reorderedDoc != nil) {
				MADQPTestProvider *provider = [[MADQPTestProvider alloc] init];
				error = nil;
				MADQP_CHECK(MADQPRefreshDocument(reorderedDoc, reorderedURL, provider, nil, NULL, &error),
							"the reordered document refreshes");
				if (error == nil) {
					MADQP_EQ_ID(reorderedDoc.currentResult.columnKeys,
								(@[ @"amount", @"OrderId", @"code", @"paid" ]),
								"execution follows the new projection order");
				}
			}
		}

		// A safe predicate change applies and changes only execution filtering.
		NSURL *predicateURL = [root URLByAppendingPathComponent: @"apply-predicate.mad" isDirectory: NO];
		error = nil;
		MADQP_CHECK(MADQPApplyProgramToURL(baseURL, MADQPApplyPredicateProgramText(), predicateURL, nil, &error),
					"a safe predicate change applies");
		if ([[NSFileManager defaultManager] fileExistsAtPath: predicateURL.path]) {
			NSURL *predicateGuts = MADQPUnpackGuts(predicateURL, root, @"apply-predicate-guts", NULL);
			NSURL *predicateStore = MADQPStoreURLForGuts(predicateGuts);
			MADQP_EQ_ID(MADQPRootFieldIDByKey(predicateStore), baseFieldIDs,
						"a predicate change preserves every field identity");
			MADQP_EQ_ID(MADQPLayoutFieldReferences(predicateStore), baseLayoutRefs,
						"a predicate change preserves the layout references");
			MADHeadlessDocument *predicateDoc = [MADHeadlessDocument documentWithContentsOfURL: predicateURL error: &error];
			MADQP_CHECK(predicateDoc != nil, "the predicate-changed document reopens");
			if (predicateDoc != nil) {
				MADQLDocumentStoredProgram *program = [MADQLDocumentPersistence readProgramFromStore:
					predicateDoc.storeContext.store error: &error];
				MADQP_CHECK(program != nil, "the predicate-changed definition validates");
				if (program != nil) {
					MADQP_CHECK([program.canonicalText rangeOfString: @"> 100.00"].location != NSNotFound,
								"the canonical definition reflects the changed predicate");
				}
				MADQPTestProvider *provider = [[MADQPTestProvider alloc] init];
				error = nil;
				MADQP_CHECK(MADQPRefreshDocument(predicateDoc, predicateURL, provider, nil, NULL, &error),
							"the predicate-changed document refreshes");
				if (error == nil) {
					MADQP_EQ_UINT(predicateDoc.currentResult.numberOfRows, 1,
								  "the changed predicate filters to the matching row");
					MADQP_EQ_ID(MADQPResultRowStrings(predicateDoc, predicateDoc.currentResult.columnKeys),
								(@[ @"1|A-100|250.50|1" ]),
								"the predicate-changed result is exact");
				}
			}
		}

		// Structural source/table changes are refused.
		NSURL *tableOut = [root URLByAppendingPathComponent: @"apply-table-out.mad" isDirectory: NO];
		error = nil;
		MADQP_FALSE(MADQPApplyProgramToURL(baseURL, MADQPApplyTableChangeProgramText(), tableOut, nil, &error),
					"changing a query's table is refused");
		MADQP_EQ_ID(error.userInfo[@"reason"], @"source_binding_change", "table change reason");
		MADQP_FALSE([[NSFileManager defaultManager] fileExistsAtPath: tableOut.path],
					"the refused table change creates no destination");
		MADQP_EQ_ID([NSData dataWithContentsOfURL: baseURL options: 0 error: NULL], baseBytes,
					"the refused table change leaves the input unchanged");
		NSURL *sourceOut = [root URLByAppendingPathComponent: @"apply-source-out.mad" isDirectory: NO];
		error = nil;
		MADQP_FALSE(MADQPApplyProgramToURL(baseURL, MADQPApplySourceChangeProgramText(), sourceOut, nil, &error),
					"changing the source symbol is refused");
		NSString *sourceChangeReason = error != nil ? error.userInfo[@"reason"] : nil;
		MADQP_CHECK([sourceChangeReason isEqualToString: @"source_binding_change"] ||
					[sourceChangeReason isEqualToString: @"missing_source"],
					"source change reason is source_binding_change or missing_source");
		MADQP_FALSE([[NSFileManager defaultManager] fileExistsAtPath: sourceOut.path],
					"the refused source change creates no destination");

		// Removing a layout-referenced output is refused, naming the dependent element.
		long long amountFieldID = baseFieldIDs[@"amount"].longLongValue;
		long long dependentElementID = MADQPElementIDForField(baseStore, amountFieldID);
		MADQP_CHECK(dependentElementID > 0, "the amount field has a dependent layout element");
		NSURL *removeOut = [root URLByAppendingPathComponent: @"apply-remove-out.mad" isDirectory: NO];
		error = nil;
		MADQP_FALSE(MADQPApplyProgramToURL(baseURL, MADQPApplyRemoveOutputProgramText(), removeOut, nil, &error),
					"removing a layout-referenced output is refused");
		MADQP_EQ_ID(error.userInfo[@"reason"], @"removed_field_referenced", "removed output reason");
		NSString *expectedElement = [NSString stringWithFormat: @"element #%lld", dependentElementID];
		MADQP_CHECK(error.localizedDescription != nil &&
					[error.localizedDescription rangeOfString: expectedElement].location != NSNotFound,
					"the removal refusal names the dependent layout element ID");
		MADQP_FALSE([[NSFileManager defaultManager] fileExistsAtPath: removeOut.path],
					"the refused removal creates no destination");
		MADQP_EQ_ID([NSData dataWithContentsOfURL: baseURL options: 0 error: NULL], baseBytes,
					"the refused removal leaves the input unchanged");

		// Type and scale changes on a layout-referenced output are refused with dependents.
		NSURL *typeOut = [root URLByAppendingPathComponent: @"apply-type-out.mad" isDirectory: NO];
		error = nil;
		MADQP_FALSE(MADQPApplyProgramToURL(baseURL, MADQPApplyTypeChangeProgramText(), typeOut, nil, &error),
					"a layout-referenced type change is refused");
		MADQP_EQ_ID(error.userInfo[@"reason"], @"incompatible_type_change", "type change reason");
		MADQP_CHECK(error.localizedDescription != nil &&
					[error.localizedDescription rangeOfString: expectedElement].location != NSNotFound,
					"the type-change refusal names the dependent layout element ID");
		MADQP_FALSE([[NSFileManager defaultManager] fileExistsAtPath: typeOut.path],
					"the refused type change creates no destination");
		NSURL *scaleOut = [root URLByAppendingPathComponent: @"apply-scale-out.mad" isDirectory: NO];
		error = nil;
		MADQP_FALSE(MADQPApplyProgramToURL(baseURL, MADQPApplyScaleChangeProgramText(), scaleOut, nil, &error),
					"a layout-referenced scale change is refused");
		MADQP_EQ_ID(error.userInfo[@"reason"], @"incompatible_type_change", "scale change reason");
		MADQP_CHECK(error.localizedDescription != nil &&
					[error.localizedDescription rangeOfString: expectedElement].location != NSNotFound,
					"the scale-change refusal names the dependent layout element ID");
		MADQP_FALSE([[NSFileManager defaultManager] fileExistsAtPath: scaleOut.path],
					"the refused scale change creates no destination");

		// Ambiguous mapping: two identical expressions renamed together.
		NSURL *ambiguousBaseURL = [root URLByAppendingPathComponent: @"apply-ambiguous-base.mad" isDirectory: NO];
		NSString *ambiguousBaseText =
			@"SELECT o.Amount AS amount_a, o.Amount AS amount_b FROM alpha.Orders AS o ORDER BY o.OrderCode ASC;";
		MADHeadlessDocument *ambiguousBase = MADQPCreateDocument(ambiguousBaseURL, ambiguousBaseText, fixture, &error);
		MADQP_CHECK(ambiguousBase != nil, "the ambiguous-mapping base document was created");
		NSString *ambiguousNewText =
			@"SELECT o.Amount AS renamed_a, o.Amount AS renamed_b FROM alpha.Orders AS o ORDER BY o.OrderCode ASC;";
		NSURL *ambiguousOut = [root URLByAppendingPathComponent: @"apply-ambiguous-out.mad" isDirectory: NO];
		error = nil;
		MADQP_FALSE(MADQPApplyProgramToURL(ambiguousBaseURL, ambiguousNewText, ambiguousOut, nil, &error),
					"an ambiguous output mapping is refused");
		MADQP_EQ_ID(error.userInfo[@"reason"], @"ambiguous_output_mapping", "ambiguous mapping reason");
		MADQP_FALSE([[NSFileManager defaultManager] fileExistsAtPath: ambiguousOut.path],
					"the ambiguous mapping creates no destination");

		// Existing destination and wrong if-match refuse without touching files.
		NSURL *existingOut = [root URLByAppendingPathComponent: @"apply-existing.mad" isDirectory: NO];
		NSData *sentinel = [@"existing destination bytes" dataUsingEncoding: NSUTF8StringEncoding];
		MADQP_CHECK([sentinel writeToURL: existingOut options: 0 error: NULL], "the existing destination was written");
		error = nil;
		MADQP_FALSE(MADQPApplyProgramToURL(baseURL, MADQPApplyBaseProgramText(), existingOut, nil, &error),
					"an existing destination is refused");
		MADQP_EQ_ID(error.userInfo[@"reason"], @"output_exists", "existing destination reason");
		MADQP_EQ_ID([NSData dataWithContentsOfURL: existingOut options: 0 error: NULL], sentinel,
					"the existing destination bytes remain intact");
		NSURL *wrongMatchOut = [root URLByAppendingPathComponent: @"apply-ifmatch-out.mad" isDirectory: NO];
		NSString *wrongIfMatch = [@"" stringByPaddingToLength: 64 withString: @"0" startingAtIndex: 0];
		error = nil;
		MADQP_FALSE(MADQPApplyProgramToURL(baseURL, MADQPApplyBaseProgramText(), wrongMatchOut, wrongIfMatch, &error),
					"a wrong if-match is refused");
		MADQP_EQ_ID(error.userInfo[@"reason"], @"if_match", "wrong if-match reason");
		MADQP_FALSE([[NSFileManager defaultManager] fileExistsAtPath: wrongMatchOut.path],
					"the if-match refusal creates no destination");
		MADQP_EQ_ID([NSData dataWithContentsOfURL: baseURL options: 0 error: NULL], baseBytes,
					"refused apply operations leave the original document bytes intact");
	}
	MADQPRemoveURL(root);
}

static void madqpTestLayoutOnlySavePreservesRevisionFiveExtension(void) {
	NSURL *root = MADQPNewRootDirectory();
	@autoreleasepool {
		MADQPFixture *fixture = [MADQPFixture standardFixtureInRoot: root];
		NSURL *baseURL = [root URLByAppendingPathComponent: @"layout-base.mad" isDirectory: NO];
		NSError *error = nil;
		MADHeadlessDocument *baseDoc = MADQPCreateDocument(baseURL, MADQPStandardProgramText(), fixture, &error);
		MADQP_CHECK(baseDoc != nil, "the layout base document was created");
		if (baseDoc == nil) { MADQPRemoveURL(root); return; }
		NSData *baseBytes = [NSData dataWithContentsOfURL: baseURL options: 0 error: NULL];
		MADHeadlessDocument *openedBase = [MADHeadlessDocument documentWithContentsOfURL: baseURL error: &error];
		MADQLDocumentStoredProgram *baseProgram = openedBase != nil
			? [MADQLDocumentPersistence readProgramFromStore: openedBase.storeContext.store error: &error] : nil;
		MADQP_CHECK(baseProgram != nil, "the layout base definition validates");

		MADHeadlessDocument *editor = [MADHeadlessDocument documentWithContentsOfURL: baseURL error: &error];
		MADQP_CHECK(editor != nil, "the layout editor document opens");
		if (editor != nil) {
			RptqStoreContext *context = editor.storeContext;
			NSArray *dataFields = [context objectsForEntity: @"RptqDocumentElementLabelDataField"];
			MADQP_CHECK(dataFields.count >= 4, "the generated layout has data-field elements");
			RptqDocumentElementLabelDataField *editedField = nil;
			for (id object in dataFields) {
				if ([object isKindOfClass: [RptqDocumentElementLabelDataField class]]) {
					editedField = (RptqDocumentElementLabelDataField *)object;
					break;
				}
			}
			MADQP_CHECK(editedField != nil, "a layout data field was found");
			if (editedField != nil) {
				editedField.text = @"[layout-edited]";
				editedField.fontsize = 13.5;
				MADQP_CHECK([context save: &error], "the layout edit saves to the working store");
			}
			NSURL *savedURL = [root URLByAppendingPathComponent: @"layout-saved.mad" isDirectory: NO];
			error = nil;
			MADQP_CHECK([editor writeToURL: savedURL reproducible: NO error: &error],
						"the layout-only save writes the document");
			MADQP_EQ_ID([NSData dataWithContentsOfURL: baseURL options: 0 error: NULL], baseBytes,
						"the layout-only save leaves the original document unchanged");
			MADQP_EQ_INT(MADQPArchiveMinorVersion(savedURL), 1,
						 "the layout-only save keeps container 1.1 for the MADQL definition");
			if ([[NSFileManager defaultManager] fileExistsAtPath: savedURL.path]) {
				NSURL *savedGuts = MADQPUnpackGuts(savedURL, root, @"layout-saved", &error);
				MADQP_CHECK(savedGuts != nil, "the layout-saved archive unpacks");
				NSDictionary *requirements = MADQPRequirementsRecord(savedGuts);
				NSArray *capabilities = requirements[@"requiredCapabilities"];
				MADQP_CHECK([capabilities containsObject: MADDocumentCapabilityMADQL],
							"the layout-only save preserves the madql-definition capability");
				MADQP_CHECK([capabilities containsObject: MADDocumentCapabilityQueryComposition],
							"the layout-only save preserves query-composition");
				NSURL *savedStore = MADQPStoreURLForGuts(savedGuts);
				MADQP_EQ_INT(MADQPSQLiteInt(savedStore, @"PRAGMA user_version;"), MADStoreMADQLVersion,
							 "the layout-only save stays at revision 5");
				MADQP_EQ_UINT(MADQPExtensionTableCount(savedStore), MADQPExtensionTableNames().count,
							  "the layout-only save keeps every revision-5 table");
				MADHeadlessDocument *reopened = [MADHeadlessDocument documentWithContentsOfURL: savedURL error: &error];
				MADQP_CHECK(reopened != nil, "the layout-saved document reopens");
				if (reopened != nil) {
					MADStore *store = reopened.storeContext.store;
					MADQP_CHECK(store.isMADQLStore, "the layout-saved document is still a MADQL store");
					MADQLDocumentStoredProgram *program = [MADQLDocumentPersistence readProgramFromStore:
						store error: &error];
					MADQP_CHECK(program != nil, "the layout-saved definition validates");
					if (program != nil && baseProgram != nil) {
						MADQP_EQ_ID(program.canonicalText, baseProgram.canonicalText,
									"layout-only save preserves canonical definition text");
						MADQP_EQ_ID(program.definitionDigest, baseProgram.definitionDigest,
									"layout-only save preserves the definition digest");
						MADQP_EQ_ID(program.queryIDByNodeID, baseProgram.queryIDByNodeID,
									"layout-only save preserves query identities");
						MADQP_EQ_ID(program.fieldIDByOutputIdentifier, baseProgram.fieldIDByOutputIdentifier,
									"layout-only save preserves field identities");
					}
					NSArray *savedFields = [reopened.storeContext objectsForEntity: @"RptqDocumentElementLabelDataField"];
					BOOL foundEdit = NO;
					for (id object in savedFields) {
						if ([object isKindOfClass: [RptqDocumentElementLabelDataField class]] &&
							[((RptqDocumentElementLabelDataField *)object).text isEqualToString: @"[layout-edited]"]) {
							foundEdit = YES;
						}
					}
					MADQP_CHECK(foundEdit, "the layout edit is present in the saved document");
					MADQP_EQ_UINT((NSUInteger)program.fieldIDByOutputIdentifier.count,
								  (NSUInteger)baseProgram.fieldIDByOutputIdentifier.count,
								  "the extension output count is unchanged");
					MADQP_EQ_INT(MADQPSQLiteInt(savedStore, @"SELECT COUNT(*) AS v FROM \"RptqMADQLProgram\";"), 1,
								 "the layout-only save keeps exactly one program marker");
				}
			}
		}
	}
	MADQPRemoveURL(root);
}

static NSString *MADQPParameterProgramText(void) {
	return @"PARAMETER secret TEXT;\n"
		   @"PARAMETER amount DECIMAL(12, 2);\n"
		   @"PARAMETER rate DECIMAL(12, 4);\n"
		   @"PARAMETER zero INTEGER;\n"
		   @"PARAMETER flag BOOLEAN;\n"
		   @"PARAMETER empty TEXT;\n"
		   @"PARAMETER nullable TEXT NULL;\n"
		   @"SELECT o.OrderCode AS code, :amount AS Amount, :rate AS Rate, :zero AS Zero, "
		   @":flag AS Flag, :empty AS Empty, :nullable AS Nullable\n"
		   @"FROM alpha.Orders AS o\n"
		   @"WHERE o.OrderId = 1 AND :secret <> ''\n"
		   @"ORDER BY o.OrderCode ASC;";
}

static NSString *MADQPParameterApplyProgramText(void) {
	return @"PARAMETER secret TEXT;\n"
		   @"PARAMETER amount DECIMAL(12, 2);\n"
		   @"PARAMETER rate DECIMAL(12, 4);\n"
		   @"PARAMETER zero INTEGER;\n"
		   @"PARAMETER flag BOOLEAN;\n"
		   @"PARAMETER empty TEXT;\n"
		   @"PARAMETER nullable TEXT NULL;\n"
		   @"SELECT o.OrderCode AS code, :amount AS Amount, :rate AS Rate, :zero AS Zero, "
		   @":flag AS Flag, :empty AS Empty, :nullable AS Nullable\n"
		   @"FROM alpha.Orders AS o\n"
		   @"WHERE o.OrderId = 1 AND :secret <> '' AND o.Amount >= :amount\n"
		   @"ORDER BY o.OrderCode ASC;";
}

static NSArray<NSDictionary<NSString *, id> *> *MADQPParameterRows(NSURL *storeURL) {
	return MADQPSQLiteRows(storeURL,
		@"SELECT \"ordinal\" AS ordinal, \"name\" AS name, \"typeKind\" AS typeKind, "
		@"\"precision\" AS precision, \"scale\" AS scale, \"nullable\" AS nullable "
		@"FROM \"RptqMADQLParameter\" ORDER BY \"ordinal\";");
}

static void madqpTestParameterPersistenceAndCredentialHygiene(void) {
	NSURL *root = MADQPNewRootDirectory();
	@autoreleasepool {
		MADQPFixture *fixture = [MADQPFixture standardFixtureInRoot: root];
		NSURL *docURL = [root URLByAppendingPathComponent: @"parameters.mad" isDirectory: NO];
		NSError *error = nil;
		MADHeadlessDocument *created = MADQPCreateDocument(docURL, MADQPParameterProgramText(), fixture, &error);
		MADQP_CHECK(created != nil, "the parameterized document was created");
		if (created == nil) { MADQPRemoveURL(root); return; }
		NSString *secretValue = @"S3CR3T-VALUE-9f2b";
		NSString *credentialValue = @"P@ssw0rd-SECRET-77";
		MADCredential *credential = [[MADCredential alloc] initWithUsername: @"secret-user"
																 andPassword: credentialValue];

		NSURL *guts = MADQPUnpackGuts(docURL, root, @"parameters", &error);
		MADQP_CHECK(guts != nil, "the parameterized archive unpacks");
		NSURL *storeURL = MADQPStoreURLForGuts(guts);
		NSArray<NSDictionary<NSString *, id> *> *parameterRows = MADQPParameterRows(storeURL);
		MADQP_EQ_UINT(parameterRows.count, 7, "all seven parameter declarations are persisted");
		NSArray<NSString *> *expectedNames = @[ @"secret", @"amount", @"rate", @"zero", @"flag", @"empty", @"nullable" ];
		NSArray<NSNumber *> *expectedTypes = @[ @(MADQLParameterTypeKindText), @(MADQLParameterTypeKindDecimal),
			@(MADQLParameterTypeKindDecimal), @(MADQLParameterTypeKindInteger), @(MADQLParameterTypeKindBoolean),
			@(MADQLParameterTypeKindText), @(MADQLParameterTypeKindText) ];
		for (NSUInteger index = 0; index < parameterRows.count && index < expectedNames.count; index++) {
			NSDictionary *row = parameterRows[index];
			MADQP_EQ_ID(row[@"name"], expectedNames[index], "parameter declaration order and name round-trip");
			MADQP_EQ_INT([row[@"typeKind"] longLongValue], expectedTypes[index].integerValue,
						 "parameter declaration type round-trips");
			MADQP_EQ_INT([row[@"ordinal"] longLongValue], (long long)index, "parameter ordinals are contiguous");
		}
		MADQP_EQ_INT([parameterRows[1][@"precision"] longLongValue], 12, "DECIMAL(12, 2) precision persists");
		MADQP_EQ_INT([parameterRows[1][@"scale"] longLongValue], 2, "DECIMAL(12, 2) scale persists");
		MADQP_EQ_INT([parameterRows[2][@"precision"] longLongValue], 12, "DECIMAL(12, 4) precision persists");
		MADQP_EQ_INT([parameterRows[2][@"scale"] longLongValue], 4, "DECIMAL(12, 4) scale persists");
		MADQP_EQ_INT([parameterRows[6][@"nullable"] longLongValue], 1, "the NULL declaration is nullable");
		MADQP_EQ_INT([parameterRows[0][@"nullable"] longLongValue], 0, "non-null declarations stay non-null");

		// No parameter values or credentials enter the portable archive or its members.
		NSData *archiveBytes = [NSData dataWithContentsOfURL: docURL options: 0 error: NULL];
		MADQP_FALSE(MADQPDataContainsUTF8(archiveBytes, secretValue),
					"the archive bytes contain no parameter value");
		MADQP_FALSE(MADQPDataContainsUTF8(archiveBytes, credentialValue),
					"the archive bytes contain no credential secret");
		MADQP_FALSE(MADQPDirectoryContainsUTF8(guts, secretValue),
					"the extracted document files contain no parameter value");
		MADQP_FALSE(MADQPDirectoryContainsUTF8(guts, credentialValue),
					"the extracted document files contain no credential secret");

		// Apply with the same typed declarations and a changed predicate preserves
		// the declaration rows and never writes runtime values.
		NSURL *appliedURL = [root URLByAppendingPathComponent: @"parameters-applied.mad" isDirectory: NO];
		error = nil;
		MADQP_CHECK(MADQPApplyProgramToURL(docURL, MADQPParameterApplyProgramText(), appliedURL, nil, &error),
					"apply with typed parameter declarations succeeds");
		if ([[NSFileManager defaultManager] fileExistsAtPath: appliedURL.path]) {
			NSURL *appliedGuts = MADQPUnpackGuts(appliedURL, root, @"parameters-applied", NULL);
			NSURL *appliedStore = MADQPStoreURLForGuts(appliedGuts);
			MADQP_EQ_ID(MADQPParameterRows(appliedStore), parameterRows,
						"apply preserves the parameter declaration rows");
			NSData *appliedBytes = [NSData dataWithContentsOfURL: appliedURL options: 0 error: NULL];
			MADQP_FALSE(MADQPDataContainsUTF8(appliedBytes, secretValue),
						"the applied archive contains no parameter value");
			MADQP_FALSE(MADQPDataContainsUTF8(appliedBytes, credentialValue),
						"the applied archive contains no credential secret");
		}

		MADHeadlessDocument *document = [MADHeadlessDocument documentWithContentsOfURL: appliedURL error: &error];
		MADQP_CHECK(document != nil, "the applied parameterized document reopens");
		if (document != nil) {
			NSDictionary<NSString *, id> *values = @{
				@"secret": secretValue,
				@"amount": @"250.50",
				@"rate": @"1.2300",
				@"zero": @0,
				@"flag": @NO,
				@"empty": @"",
				@"nullable": [NSNull null],
			};
			MADQPTestProvider *provider = [[MADQPTestProvider alloc] init];
			provider.credential = credential;
			NSArray<MADQLExecutionRecord *> *trace = nil;
			error = nil;
			BOOL refreshed = MADQPRefreshDocument(document, appliedURL, provider, values, &trace, &error);
			MADQP_CHECK(refreshed, "the parameterized document refreshes");
			MADQP_CHECK(error == nil, "the parameterized refresh reports no error");
			if (refreshed) {
				MADDataResult *result = document.currentResult;
				MADQP_EQ_ID(result.columnKeys,
							(@[ @"code", @"Amount", @"Rate", @"Zero", @"Flag", @"Empty", @"Nullable" ]),
							"parameter outputs keep projection order");
				MADQP_EQ_UINT(result.numberOfRows, 1, "the parameterized query returns one row");
				MADQP_EQ_ID(MADQPResultRowStrings(document, result.columnKeys),
							(@[ @"A-100|250.50|1.2300|0|0||NULL" ]),
							"decimal scale, zero/false, empty text and NULL round-trip through execution");
				MADQP_EQ_INT(result.columns[@"Amount"].dataPercision, 2, "DECIMAL(12,2) output keeps scale 2");
				MADQP_EQ_INT(result.columns[@"Rate"].dataPercision, 4, "DECIMAL(12,4) output keeps scale 4");
				MADQP_EQ_INT(result.columns[@"Amount"].type, MADDataTypeDecimal, "Amount is an exact decimal column");
				MADQP_EQ_INT(result.columns[@"Rate"].type, MADDataTypeDecimal, "Rate is an exact decimal column");
				MADQP_EQ_INT(result.columns[@"Zero"].type, MADDataTypeInteger, "zero is an integer column");
				MADQP_EQ_INT(result.columns[@"Flag"].type, MADDataTypeBit, "false is a boolean column");
				id emptyValue = MADQPReadFieldValue(document, 1, @"Empty");
				id nullableValue = MADQPReadFieldValue(document, 1, @"Nullable");
				id zeroValue = MADQPReadFieldValue(document, 1, @"Zero");
				id flagValue = MADQPReadFieldValue(document, 1, @"Flag");
				MADQP_CHECK([emptyValue isKindOfClass: [NSString class]] && [(NSString *)emptyValue length] == 0,
							"the empty string is distinct from NULL");
				MADQP_EQ_ID(nullableValue, [NSNull null], "the NULL parameter remains NULL");
				MADQP_CHECK([zeroValue isKindOfClass: [NSNumber class]] && [(NSNumber *)zeroValue longLongValue] == 0,
							"the zero integer is present");
				MADQP_CHECK([flagValue isKindOfClass: [NSNumber class]] && [(NSNumber *)flagValue boolValue] == NO,
							"the false boolean is present");

				// Source SQL trace redacts parameter values.
				for (MADQLExecutionRecord *record in trace ?: @[]) {
					if (record.sourceSQL == nil) continue;
					MADQP_FALSE([record.sourceSQL rangeOfString: secretValue].location != NSNotFound,
								"the execution trace does not expose a parameter value");
					MADQP_FALSE([record.sourceSQL rangeOfString: credentialValue].location != NSNotFound,
								"the execution trace does not expose a credential");
				}
				// The derived cache and telemetry receipt contain no non-projected
				// parameter value or credential secret.  (Projected parameters are
				// ordinary result data and are not scanned here.)
				NSURL *cacheDirectory = document.documentStore.cacheDirectory;
				MADQP_CHECK(cacheDirectory != nil, "the document has a cache directory");
				if (cacheDirectory != nil) {
					MADQP_FALSE(MADQPDirectoryContainsUTF8(cacheDirectory, secretValue),
								"the refresh cache and telemetry contain no parameter value");
					MADQP_FALSE(MADQPDirectoryContainsUTF8(cacheDirectory, credentialValue),
								"the refresh cache and telemetry contain no credential secret");
					MADRefreshTelemetry *telemetry = [document refreshTelemetryForResult: result];
					MADQP_CHECK(telemetry != nil, "the refresh published verified telemetry");
					if (telemetry != nil) {
						MADQP_EQ_ID(telemetry.generationIdentifier, result.identifier,
									"the telemetry names the published generation");
						MADQP_FALSE([[telemetry description] rangeOfString: secretValue].location != NSNotFound,
									"the telemetry object does not carry a parameter value");
					}
				}
			}
		}
		MADQP_EQ_ID([NSData dataWithContentsOfURL: docURL options: 0 error: NULL], archiveBytes,
					"refresh and apply leave the original document bytes unchanged");
	}
	MADQPRemoveURL(root);
}

static NSString *MADQPRefreshProgramText(void) {
	return @"PARAMETER minAmount DECIMAL(12, 2);\n"
		   @"SELECT o.OrderCode AS code, o.OrderId AS id, o.Amount AS amount\n"
		   @"FROM alpha.Orders AS o\n"
		   @"LEFT OUTER JOIN alpha.Lines AS l ON o.OrderId = l.OrderId\n"
		   @"WHERE o.Amount >= :minAmount\n"
		   @"ORDER BY o.OrderCode ASC, o.OrderId ASC, l.Item ASC;";
}

static void madqpTestRefreshPublicationAndParameterFailures(void) {
	NSURL *root = MADQPNewRootDirectory();
	@autoreleasepool {
		MADQPFixture *fixture = [MADQPFixture standardFixtureInRoot: root];
		NSURL *docURL = [root URLByAppendingPathComponent: @"refresh.mad" isDirectory: NO];
		NSError *error = nil;
		MADHeadlessDocument *created = MADQPCreateDocument(docURL, MADQPRefreshProgramText(), fixture, &error);
		MADQP_CHECK(created != nil, "the refresh document was created");
		if (created == nil) { MADQPRemoveURL(root); return; }
		NSData *originalArchiveBytes = [NSData dataWithContentsOfURL: docURL options: 0 error: NULL];

		MADHeadlessDocument *document = [MADHeadlessDocument documentWithContentsOfURL: docURL error: &error];
		MADQP_CHECK(document != nil, "the refresh document reopens");
		if (document == nil) { MADQPRemoveURL(root); return; }
		MADQPTestProvider *provider = [[MADQPTestProvider alloc] init];
		NSArray<MADQLExecutionRecord *> *trace = nil;
		error = nil;
		BOOL firstRefresh = MADQPRefreshDocument(document, docURL, provider,
												@{ @"minAmount": @"0.00" }, &trace, &error);
		MADQP_CHECK(firstRefresh, "the first document refresh succeeds");
		MADQP_CHECK(error == nil, "the first refresh reports no error");
		MADQP_CHECK(provider.connectionCalls > 0, "the first refresh connects to the source");
		NSString *firstIdentifier = nil;
		if (firstRefresh) {
			MADDataResult *first = document.currentResult;
			firstIdentifier = first.identifier;
			MADQP_CHECK(first != nil && firstIdentifier.length > 0, "the first refresh publishes a generation");
			MADQP_EQ_ID(first.columnKeys, (@[ @"code", @"id", @"amount" ]),
						"the refreshed projection keys and order are preserved");
			MADQP_EQ_UINT(first.numberOfRows, 5,
						  "the refresh publishes the join multiplicity and tied rows");
			MADQP_EQ_ID(MADQPResultRowStrings(document, first.columnKeys),
						(@[ @"A-100|1|250.50",
							@"A-100|1|250.50",
							@"A-200|2|100.00",
							@"A-200|5|75.00",
							@"A-400|4|50.25" ]),
						"the first refresh's rows, order and exact decimal scale are exact");
		}

		// Change the source data; a new refresh must publish the new rows, not stale ones.
		NSString *mutateSource =
			@"UPDATE Orders SET OrderCode = 'A-900' WHERE OrderId = 2;"
			@"INSERT INTO Orders (OrderId, OrderCode, Amount, Paid, Note, AccountId) VALUES (6, 'A-500', 300.00, 1, NULL, 100);"
			@"INSERT INTO Lines (LineId, OrderId, Item, Qty, LineTotal) VALUES (7, 6, 'New', 1, 10.00);";
		MADQP_CHECK(MADQPSQLiteExec(fixture.alphaURL, mutateSource), "the source data was changed");
		MADQPTestProvider *secondProvider = [[MADQPTestProvider alloc] init];
		error = nil;
		BOOL secondRefresh = MADQPRefreshDocument(document, docURL, secondProvider,
												 @{ @"minAmount": @"0.00" }, NULL, &error);
		MADQP_CHECK(secondRefresh, "the second refresh succeeds after source data changes");
		MADQP_CHECK(error == nil, "the second refresh reports no error");
		NSString *priorIdentifier = nil;
		NSArray<NSString *> *priorKeys = nil;
		if (secondRefresh) {
			MADDataResult *second = document.currentResult;
			priorIdentifier = second.identifier;
			priorKeys = second.columnKeys;
			MADQP_CHECK(![second.identifier isEqualToString: firstIdentifier],
						"a refresh after source changes publishes a new generation");
			MADQP_EQ_UINT(second.numberOfRows, 6, "the second refresh picks up the new and changed rows");
			MADQP_EQ_ID(MADQPResultRowStrings(document, second.columnKeys),
						(@[ @"A-100|1|250.50",
							@"A-100|1|250.50",
							@"A-200|5|75.00",
							@"A-400|4|50.25",
							@"A-500|6|300.00",
							@"A-900|2|100.00" ]),
						"the second refresh contains no stale rows");
		}

		// Missing, undeclared, mistyped and out-of-range parameter values fail before
		// any source connection, and leave the previous publication intact.
		NSArray<NSDictionary *> *invalidCases = @[
			@{ @"values": @{}, @"code": @"E_BINDING", @"reason": @"missing_parameter" },
			@{ @"values": @{ @"minAmount": @"0.00", @"extra": @1 }, @"code": @"E_BINDING", @"reason": @"unknown_parameter" },
			@{ @"values": @{ @"minAmount": @1 }, @"code": @"E_TYPE", @"reason": @"type_mismatch" },
			@{ @"values": @{ @"minAmount": @"1.234" }, @"code": @"E_UNREPRESENTABLE", @"reason": @"numeric_loss" },
			@{ @"values": @{ @"minAmount": [NSNull null] }, @"code": @"E_TYPE", @"reason": @"null_not_allowed" },
		];
		for (NSDictionary *invalidCase in invalidCases) {
			MADQPTestProvider *counting = [[MADQPTestProvider alloc] init];
			error = nil;
			BOOL ok = MADQPRefreshDocument(document, docURL, counting, invalidCase[@"values"], NULL, &error);
			MADQP_FALSE(ok, "an invalid parameter binding refuses the refresh");
			MADQP_CHECK(error != nil, "the invalid parameter refusal carries an error");
			MADQP_EQ_ID(error.domain, MADQLErrorDomain, "the parameter refusal uses the MADQL error domain");
			MADQP_EQ_ID(error.userInfo[MADQLDiagnosticCodeErrorKey], invalidCase[@"code"],
						"the parameter refusal carries the diagnostic code");
			MADQP_EQ_ID(error.userInfo[MADQLReasonErrorKey], invalidCase[@"reason"],
						"the parameter refusal carries the reason");
			MADQP_EQ_UINT(counting.connectionCalls, 0,
						  "parameter validation runs before any source connection");
			MADQP_EQ_ID(document.currentResult.identifier, priorIdentifier,
						"a refused parameter refresh preserves the prior generation");
			MADQP_EQ_ID(document.currentResult.columnKeys, priorKeys,
						"a refused parameter refresh preserves the prior columns");
		}
		{
			MADQPTestProvider *counting = [[MADQPTestProvider alloc] init];
			error = nil;
			BOOL ok = MADQPRefreshDocument(document, docURL, counting, nil, NULL, &error);
			MADQP_FALSE(ok, "omitted parameter values refuse the refresh");
			MADQP_CHECK(error != nil, "the omitted parameter refusal carries an error");
			MADQP_EQ_ID(error.domain, MADQLErrorDomain, "the omitted parameter refusal uses the MADQL error domain");
			MADQP_EQ_ID(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_BINDING", "missing value code");
			MADQP_EQ_ID(error.userInfo[MADQLReasonErrorKey], @"missing_parameter", "missing value reason");
			MADQP_EQ_UINT(counting.connectionCalls, 0, "missing parameters are refused before connecting");
			MADQP_EQ_ID(document.currentResult.identifier, priorIdentifier,
						"a missing-parameter refresh preserves the prior generation");
		}

		// A source failure after parameter validation also preserves the prior publication.
		MADQPTestProvider *refusing = [[MADQPTestProvider alloc] init];
		refusing.refuseConnections = YES;
		error = nil;
		BOOL refusedBySource = MADQPRefreshDocument(document, docURL, refusing,
													@{ @"minAmount": @"0.00" }, NULL, &error);
		MADQP_FALSE(refusedBySource, "a source connection failure refuses the refresh");
		MADQP_CHECK(error != nil, "the source failure carries an error");
		MADQP_EQ_UINT(refusing.connectionCalls, 1, "the valid refresh attempted the source connection");
		MADQP_EQ_ID(document.currentResult.identifier, priorIdentifier,
					"a source failure preserves the prior published generation");
		MADQP_EQ_UINT(document.currentResult.numberOfRows, 6,
					  "the prior published rows remain readable after a failed refresh");

		// A failure after staging/publication commit point preserves the previous result.
		MADQPFailingPublicationDocument *failing = (MADQPFailingPublicationDocument *)
			[MADQPFailingPublicationDocument documentWithContentsOfURL: docURL error: &error];
		MADQP_CHECK(failing != nil, "the failing-publication document opens");
		if (failing != nil) {
			MADQPTestProvider *publicationProvider = [[MADQPTestProvider alloc] init];
			error = nil;
			MADQP_CHECK(MADQPRefreshDocument(failing, docURL, publicationProvider,
											 @{ @"minAmount": @"0.00" }, NULL, &error),
						"the baseline publication succeeds with the test document");
			NSString *baselineIdentifier = failing.currentResult.identifier;
			NSArray<NSString *> *baselineKeys = failing.currentResult.columnKeys;
			NSUInteger baselineRows = failing.currentResult.numberOfRows;
			failing.failPublication = YES;
			MADQPTestProvider *failingProvider = [[MADQPTestProvider alloc] init];
			error = nil;
			BOOL published = MADQPRefreshDocument(failing, docURL, failingProvider,
												  @{ @"minAmount": @"0.00" }, NULL, &error);
			MADQP_FALSE(published, "a publication failure refuses the refresh");
			MADQP_CHECK(error != nil, "the publication failure carries an error");
			MADQP_EQ_ID(failing.currentResult.identifier, baselineIdentifier,
						"a failed publication preserves the previous generation");
			MADQP_EQ_UINT(failing.currentResult.numberOfRows, baselineRows,
						  "a failed publication preserves the previous rows");
			MADQP_EQ_ID(failing.currentResult.columnKeys, baselineKeys,
						"a failed publication preserves the previous columns");
			MADQP_CHECK(failing.pendingResult == nil, "a failed publication discards the staged result");
		}

		MADQP_EQ_ID([NSData dataWithContentsOfURL: docURL options: 0 error: NULL], originalArchiveBytes,
					"document refreshes never rewrite the .mad archive");
	}
	MADQPRemoveURL(root);
}

#pragma mark - Stage 3D persistence checks

static NSString *MADQPStage3DDirectProgramText(void) {
	return @"SELECT o.OrderId AS OrderId, o.OrderCode AS code, a.Email AS email, o.Amount AS amount\n"
		   @"FROM alpha.Orders AS o\n"
		   @"INNER JOIN beta.Accounts AS a ON o.AccountId = a.AccountId\n"
		   @"ORDER BY o.OrderId ASC;";
}

static NSString *MADQPStage3DExpressionProgramText(void) {
	return @"SELECT o.OrderId AS OrderId, UPPER(o.OrderCode) AS code, "
		   @"CAST(o.Amount AS TEXT) AS amount_text, ROUND(o.Amount, 1) AS rounded, 7 % 3 AS remainder\n"
		   @"FROM alpha.Orders AS o\n"
		   @"WHERE o.OrderId <= 2\n"
		   @"ORDER BY o.OrderId ASC;";
}

static NSString *MADQPStage3DExpressionEditedProgramText(void) {
	return @"SELECT o.OrderId AS identifier, UPPER(o.OrderCode) AS code, "
		   @"CAST(o.Amount AS TEXT) AS amount_text, ROUND(o.Amount, 1) AS round_value, 7 % 3 AS remainder\n"
		   @"FROM alpha.Orders AS o\n"
		   @"WHERE o.OrderId = 1\n"
		   @"ORDER BY identifier ASC;";
}

static NSString *MADQPStage3DExpressionRemovalProgramText(void) {
	return @"SELECT o.OrderId AS identifier, UPPER(o.OrderCode) AS code, "
		   @"CAST(o.Amount AS TEXT) AS amount_text, ROUND(o.Amount, 1) AS round_value\n"
		   @"FROM alpha.Orders AS o\n"
		   @"WHERE o.OrderId = 1\n"
		   @"ORDER BY identifier ASC;";
}

static NSString *MADQPStage3DCompoundRootProgramText(void) {
	return @"SELECT o.OrderId AS id, o.OrderCode AS code FROM alpha.Orders AS o WHERE o.OrderId <= 3\n"
		   @"UNION ALL\n"
		   @"SELECT o.OrderId AS id, o.OrderCode AS code FROM alpha.Orders AS o WHERE o.OrderId >= 5\n"
		   @"ORDER BY id ASC;";
}

static NSString *MADQPStage3DCompoundRootEditedProgramText(void) {
	return @"SELECT o.OrderId AS invoice_id, o.OrderCode AS code FROM alpha.Orders AS o WHERE o.OrderId <= 2\n"
		   @"UNION ALL\n"
		   @"SELECT o.OrderId AS invoice_id, o.OrderCode AS code FROM alpha.Orders AS o WHERE o.OrderId >= 4\n"
		   @"ORDER BY invoice_id ASC;";
}

static NSString *MADQPStage3DDerivedCompoundProgramText(void) {
	return @"SELECT u.id AS id, u.code AS code\n"
		   @"FROM (\n"
		   @"    SELECT o.OrderId AS id, o.OrderCode AS code FROM alpha.Orders AS o\n"
		   @"    UNION\n"
		   @"    SELECT o.OrderId AS id, o.OrderCode AS code FROM alpha.Orders AS o WHERE o.OrderId <= 2\n"
		   @") AS u\n"
		   @"ORDER BY u.id ASC;";
}

static NSString *MADQPStage3DWithCompoundProgramText(void) {
	return @"WITH Combined AS (\n"
		   @"    SELECT o.OrderId AS id, o.OrderCode AS code FROM alpha.Orders AS o WHERE o.OrderId <= 2\n"
		   @"    UNION\n"
		   @"    SELECT o.OrderId AS id, o.OrderCode AS code FROM alpha.Orders AS o WHERE o.OrderId >= 5\n"
		   @")\n"
		   @"SELECT id, code FROM Combined ORDER BY id ASC;";
}

static void MADQPStage3DRefreshAndExpect(NSURL *documentURL,
										 NSString *label,
										 NSArray<NSString *> *expectedColumns,
										 NSArray<NSString *> *expectedRows,
										 const char *message) {
	NSError *error = nil;
	MADHeadlessDocument *document = [MADHeadlessDocument documentWithContentsOfURL: documentURL error: &error];
	MADQP_CHECK(document != nil, message);
	if (document == nil) return;
	MADQPTestProvider *provider = [[MADQPTestProvider alloc] init];
	error = nil;
	BOOL refreshed = MADQPRefreshDocument(document, documentURL, provider, nil, NULL, &error);
	MADQP_CHECK(refreshed, message);
	MADQP_CHECK(error == nil, message);
	if (!refreshed) return;
	MADDataResult *result = document.currentResult;
	MADQP_CHECK(result != nil, message);
	MADQP_EQ_ID(result.columnKeys, expectedColumns, message);
	MADQP_EQ_ID(MADQPResultRowStrings(document, result.columnKeys), expectedRows, message);
	(void)label;
}

static void madqpTestStage3DDocumentRoundTrips(void) {
	NSURL *root = MADQPNewRootDirectory();
	@autoreleasepool {
		MADQPFixture *fixture = [MADQPFixture standardFixtureInRoot: root];
		NSError *error = nil;

		// Direct cross-source join document remains language version 1 so existing
		// readers keep interpreting it unchanged.
		NSURL *directURL = [root URLByAppendingPathComponent: @"stage3d-direct.mad" isDirectory: NO];
		MADHeadlessDocument *directDoc = MADQPCreateDocument(directURL, MADQPStage3DDirectProgramText(), fixture, &error);
		MADQP_CHECK(directDoc != nil, "the direct cross-source document was created");
		if (directDoc != nil) {
			NSURL *directGuts = MADQPUnpackGuts(directURL, root, @"stage3d-direct", &error);
			MADQP_CHECK(directGuts != nil, "the direct document archive unpacks");
			NSURL *directStore = MADQPStoreURLForGuts(directGuts);
			MADQP_EQ_INT(MADQPSQLiteInt(directStore,
				@"SELECT \"languageVersion\" AS v FROM \"RptqMADQLProgram\" WHERE \"identifier\" = 1;"), 1,
				"a baseline direct query stays at language version 1");
			NSArray *directCaps = MADQPRequirementsRecord(directGuts)[@"requiredCapabilities"];
			MADQP_CHECK([directCaps containsObject: MADDocumentCapabilityMADQL],
						"the direct document declares madql-definition");
			MADQP_FALSE([directCaps containsObject: MADDocumentCapabilityMADQLExtended],
						"the direct document does not require madql-extended");
			MADQP_EQ_ID(MADQPQueryFieldKeys(directStore, YES),
						(@[ @"OrderId", @"code", @"email", @"amount" ]),
						"the direct document exposes only public outputs");
			MADQP_CHECK(![MADQPQueryFieldKeys(directStore, YES) containsObject: @"AccountId"],
						"the direct document does not leak hidden join keys into the bridge");
			MADQPStage3DRefreshAndExpect(directURL, @"direct",
				(@[ @"OrderId", @"code", @"email", @"amount" ]),
				(@[ @"1|A-100|north@example.invalid|250.50",
					@"2|A-200|north@example.invalid|100.00",
					@"3|A-300|south@example.invalid|NULL",
					@"4|A-400|west@example.invalid|50.25",
					@"5|A-200|north@example.invalid|75.00" ]),
				"the direct cross-source document refreshes to the independent rows");

			MADHeadlessDocument *opened = [MADHeadlessDocument documentWithContentsOfURL: directURL error: &error];
			MADQLDocumentStoredProgram *stored = opened != nil
				? [MADQLDocumentPersistence readProgramFromStore: opened.storeContext.store error: &error] : nil;
			MADQP_CHECK(stored != nil, "the direct document definition validates");
			if (stored != nil) {
				MADQLStatementParseResult *reparsed = MADQLParseStatement(stored.canonicalText);
				MADQP_CHECK(reparsed.succeeded, "the direct canonical text reparses");
				if (reparsed.succeeded) {
					MADQP_EQ_ID(MADQLCanonicalTextForStatement(reparsed.statement), stored.canonicalText,
								"the direct canonical text is stable");
				}
			}
			NSURL *directApplyURL = [root URLByAppendingPathComponent: @"stage3d-direct-copy.mad" isDirectory: NO];
			error = nil;
			MADQP_CHECK(MADQPApplyProgramToURL(directURL, MADQPStage3DDirectProgramText(), directApplyURL, nil, &error),
						"a no-op apply of the direct document succeeds");
			MADQPStage3DRefreshAndExpect(directApplyURL, @"direct-copy",
				(@[ @"OrderId", @"code", @"email", @"amount" ]),
				(@[ @"1|A-100|north@example.invalid|250.50",
					@"2|A-200|north@example.invalid|100.00",
					@"3|A-300|south@example.invalid|NULL",
					@"4|A-400|west@example.invalid|50.25",
					@"5|A-200|north@example.invalid|75.00" ]),
				"the applied direct document keeps the same rows after reopen");

			NSURL *v1ExtRow = [root URLByAppendingPathComponent: @"stage3d-v1-extension-row.sqlite" isDirectory: NO];
			[[NSFileManager defaultManager] copyItemAtURL: directStore toURL: v1ExtRow error: NULL];
			MADQP_CHECK(MADQPSQLiteExec(v1ExtRow,
				@"INSERT INTO \"RptqMADQLExpressionExtension\" "
				@"(\"expressionID\", \"programID\", \"scalarFunction\", \"castTypeKind\", \"castPrecision\", \"castScale\") "
				@"VALUES (999, 1, 1, 0, 0, 0);"),
				"an extension row was inserted into the version-1 store copy");
			MADQPExpectStoreRefusal(v1ExtRow, NO, MADStoreErrorInvalidMADQLDefinition, @"unexpected_extension_row",
									"a language version 1 definition refuses extension rows");
		}

		// Expression document uses language version 2, capability madql-extended,
		// expression extension rows and survives open/edit/refresh.
		NSURL *exprURL = [root URLByAppendingPathComponent: @"stage3d-expressions.mad" isDirectory: NO];
		MADHeadlessDocument *exprDoc = MADQPCreateDocument(exprURL, MADQPStage3DExpressionProgramText(), fixture, &error);
		MADQP_CHECK(exprDoc != nil, "the expression document was created");
		if (exprDoc != nil) {
			NSData *exprBytes = [NSData dataWithContentsOfURL: exprURL options: 0 error: NULL];
			NSURL *exprGuts = MADQPUnpackGuts(exprURL, root, @"stage3d-expressions", &error);
			MADQP_CHECK(exprGuts != nil, "the expression document archive unpacks");
			NSURL *exprStore = MADQPStoreURLForGuts(exprGuts);
			MADQP_EQ_INT(MADQPSQLiteInt(exprStore,
				@"SELECT \"languageVersion\" AS v FROM \"RptqMADQLProgram\" WHERE \"identifier\" = 1;"), 2,
				"an expression document writes language version 2");
			NSArray *exprCaps = MADQPRequirementsRecord(exprGuts)[@"requiredCapabilities"];
			MADQP_CHECK([exprCaps containsObject: MADDocumentCapabilityMADQLExtended],
						"the expression document declares madql-extended");
			MADQP_CHECK([exprCaps containsObject: MADDocumentCapabilityMADQL],
						"the expression document keeps madql-definition");
			MADQP_EQ_INT(MADQPSQLiteInt(exprStore,
				@"SELECT COUNT(*) AS v FROM \"RptqMADQLExpressionExtension\";"), 3,
				"UPPER, CAST and ROUND persist expression extension rows");
			MADQP_EQ_INT(MADQPSQLiteInt(exprStore,
				@"SELECT COUNT(*) AS v FROM \"RptqMADQLQueryExtension\";"), 0,
				"a plain SELECT writes no query extension rows");
			MADHeadlessDocument *openedExpr = [MADHeadlessDocument documentWithContentsOfURL: exprURL error: &error];
			MADQLDocumentStoredProgram *exprProgram = openedExpr != nil
				? [MADQLDocumentPersistence readProgramFromStore: openedExpr.storeContext.store error: &error] : nil;
			MADQP_CHECK(exprProgram != nil, "the expression document definition validates");
			if (exprProgram != nil) {
				MADQP_CHECK([exprProgram.canonicalText rangeOfString: @"UPPER("].location != NSNotFound &&
							[exprProgram.canonicalText rangeOfString: @"CAST("].location != NSNotFound &&
							[exprProgram.canonicalText rangeOfString: @"ROUND("].location != NSNotFound &&
							[exprProgram.canonicalText rangeOfString: @" % "].location != NSNotFound,
							"canonical text preserves functions, CAST and remainder");
				MADQLStatementParseResult *reparsed = MADQLParseStatement(exprProgram.canonicalText);
				MADQP_CHECK(reparsed.succeeded, "the expression canonical text reparses");
				if (reparsed.succeeded) {
					MADQP_EQ_ID(MADQLCanonicalTextForStatement(reparsed.statement), exprProgram.canonicalText,
								"the expression canonical text is stable");
				}
			}
			MADQPStage3DRefreshAndExpect(exprURL, @"expressions",
				(@[ @"OrderId", @"code", @"amount_text", @"rounded", @"remainder" ]),
				(@[ @"1|A-100|250.50|250.50|1", @"2|A-200|100.00|100.00|1" ]),
				"the expression document refreshes to exact typed rows");

			NSDictionary<NSString *, NSNumber *> *baseFieldIDs = MADQPRootFieldIDByKey(exprStore);
			NSURL *editedURL = [root URLByAppendingPathComponent: @"stage3d-expressions-edited.mad" isDirectory: NO];
			error = nil;
			MADQP_CHECK(MADQPApplyProgramToURL(exprURL, MADQPStage3DExpressionEditedProgramText(), editedURL, nil, &error),
						"a compatible expression rename and predicate edit applies");
			MADQP_EQ_ID([NSData dataWithContentsOfURL: exprURL options: 0 error: NULL], exprBytes,
						"apply leaves the original expression document unchanged");
			if ([[NSFileManager defaultManager] fileExistsAtPath: editedURL.path]) {
				NSURL *editedGuts = MADQPUnpackGuts(editedURL, root, @"stage3d-expressions-edited", NULL);
				MADQP_CHECK(editedGuts != nil, "the edited expression document unpacks");
				NSURL *editedStore = MADQPStoreURLForGuts(editedGuts);
				MADQP_EQ_INT(MADQPSQLiteInt(editedStore,
					@"SELECT \"languageVersion\" AS v FROM \"RptqMADQLProgram\" WHERE \"identifier\" = 1;"), 2,
					"the edited expression document stays at language version 2");
				NSDictionary<NSString *, NSNumber *> *editedFields = MADQPRootFieldIDByKey(editedStore);
				MADQP_EQ_ID(editedFields[@"identifier"], baseFieldIDs[@"OrderId"],
							"the output alias rename keeps its stable field identity");
				MADQP_EQ_ID(editedFields[@"round_value"], baseFieldIDs[@"rounded"],
							"the second output alias rename keeps its stable field identity");
				MADQP_EQ_ID(editedFields[@"code"], baseFieldIDs[@"code"],
							"an unchanged output keeps its field identity");
				MADQPStage3DRefreshAndExpect(editedURL, @"expressions-edited",
					(@[ @"identifier", @"code", @"amount_text", @"round_value", @"remainder" ]),
					(@[ @"1|A-100|250.50|250.50|1" ]),
					"the edited expression document refreshes with the new predicate and names");
			}
			NSURL *removedURL = [root URLByAppendingPathComponent: @"stage3d-expressions-removed.mad" isDirectory: NO];
			error = nil;
			BOOL removedOK = MADQPApplyProgramToURL(exprURL, MADQPStage3DExpressionRemovalProgramText(), removedURL, nil, &error);
			MADQP_FALSE(removedOK, "removing a layout-referenced expression output is refused");
			MADQP_CHECK(error != nil, "the removal refusal carries an error");
			if (error != nil) {
				MADQP_EQ_ID(error.userInfo[MADQLDocumentErrorReasonKey], @"removed_field_referenced",
							"the refusal identifies the layout dependency");
			}
			MADQP_FALSE([[NSFileManager defaultManager] fileExistsAtPath: removedURL.path],
						"the refused apply creates no destination");
			MADQP_EQ_ID([NSData dataWithContentsOfURL: exprURL options: 0 error: NULL], exprBytes,
						"the refused apply leaves the source bytes unchanged");

			// A version-2 store claiming language version 1 is refused, and a
			// missing extension table is refused at open.
			NSURL *copyV1 = [root URLByAppendingPathComponent: @"stage3d-downgrade.sqlite" isDirectory: NO];
			[[NSFileManager defaultManager] copyItemAtURL: exprStore toURL: copyV1 error: NULL];
			MADQP_CHECK(MADQPSQLiteExec(copyV1,
				@"UPDATE \"RptqMADQLProgram\" SET \"languageVersion\" = 1 WHERE \"identifier\" = 1;"),
				"a downgraded marker was written");
			MADQPExpectStoreRefusal(copyV1, NO, MADStoreErrorInvalidMADQLDefinition, nil,
									"a language version 2 structure cannot masquerade as version 1");
			NSURL *copyMissing = [root URLByAppendingPathComponent: @"stage3d-missing-extension.sqlite" isDirectory: NO];
			[[NSFileManager defaultManager] copyItemAtURL: exprStore toURL: copyMissing error: NULL];
			MADQP_CHECK(MADQPSQLiteExec(copyMissing, @"DROP TABLE \"RptqMADQLExpressionExtension\";"),
						"the extension table was dropped from the copy");
			MADQPExpectStoreRefusal(copyMissing, YES, MADStoreErrorInvalidMADQLDefinition, @"missing_extension_table",
									"a language version 2 store needs its extension tables");
		}

		// Compound root document: persisted set operators, operand scope, apply
		// edits and old-reader capability declaration.
		NSURL *compoundURL = [root URLByAppendingPathComponent: @"stage3d-compound.mad" isDirectory: NO];
		MADHeadlessDocument *compoundDoc = MADQPCreateDocument(compoundURL, MADQPStage3DCompoundRootProgramText(), fixture, &error);
		MADQP_CHECK(compoundDoc != nil, "the compound document was created");
		if (compoundDoc != nil) {
			NSURL *compoundGuts = MADQPUnpackGuts(compoundURL, root, @"stage3d-compound", &error);
			MADQP_CHECK(compoundGuts != nil, "the compound document archive unpacks");
			NSURL *compoundStore = MADQPStoreURLForGuts(compoundGuts);
			MADQP_EQ_INT(MADQPSQLiteInt(compoundStore,
				@"SELECT \"languageVersion\" AS v FROM \"RptqMADQLProgram\" WHERE \"identifier\" = 1;"), 2,
				"the compound document writes language version 2");
			NSArray *compoundCaps = MADQPRequirementsRecord(compoundGuts)[@"requiredCapabilities"];
			MADQP_CHECK([compoundCaps containsObject: MADDocumentCapabilityMADQLExtended],
						"the compound document declares madql-extended");
			MADQP_EQ_INT(MADQPSQLiteInt(compoundStore,
				@"SELECT COUNT(*) AS v FROM \"RptqMADQLQueryExtension\";"), 1,
				"the compound root persists one query extension row");
			MADQPStage3DRefreshAndExpect(compoundURL, @"compound",
				(@[ @"id", @"code" ]),
				(@[ @"1|A-100", @"2|A-200", @"3|A-300", @"5|A-200" ]),
				"the compound root document refreshes to all rows");
			MADHeadlessDocument *openedCompound = [MADHeadlessDocument documentWithContentsOfURL: compoundURL error: &error];
			MADQLDocumentStoredProgram *compoundProgram = openedCompound != nil
				? [MADQLDocumentPersistence readProgramFromStore: openedCompound.storeContext.store error: &error] : nil;
			MADQP_CHECK(compoundProgram != nil, "the compound definition validates");
			if (compoundProgram != nil) {
				MADQP_CHECK(compoundProgram.statement.rootQuery.isSetQuery &&
							compoundProgram.statement.rootQuery.setOperation == MADQLSetOperationUnionAll,
							"the reopened root keeps its set operator");
				MADQP_CHECK([compoundProgram.canonicalText rangeOfString: @"UNION ALL"].location != NSNotFound,
							"canonical compound text keeps UNION ALL");
				MADQLStatementParseResult *reparsed = MADQLParseStatement(compoundProgram.canonicalText);
				MADQP_CHECK(reparsed.succeeded, "the compound canonical text reparses");
				if (reparsed.succeeded) {
					MADQP_EQ_ID(MADQLCanonicalTextForStatement(reparsed.statement), compoundProgram.canonicalText,
								"the compound canonical text is stable");
				}
			}
			NSDictionary<NSString *, NSNumber *> *compoundFields = MADQPRootFieldIDByKey(compoundStore);
			NSURL *compoundEditedURL = [root URLByAppendingPathComponent: @"stage3d-compound-edited.mad" isDirectory: NO];
			error = nil;
			MADQP_CHECK(MADQPApplyProgramToURL(compoundURL, MADQPStage3DCompoundRootEditedProgramText(),
											   compoundEditedURL, nil, &error),
						"a compound alias rename and arm predicate edit applies");
			if ([[NSFileManager defaultManager] fileExistsAtPath: compoundEditedURL.path]) {
				NSURL *editedGuts = MADQPUnpackGuts(compoundEditedURL, root, @"stage3d-compound-edited", NULL);
				NSURL *editedStore = MADQPStoreURLForGuts(editedGuts);
				NSDictionary<NSString *, NSNumber *> *editedFields = MADQPRootFieldIDByKey(editedStore);
				MADQP_EQ_ID(editedFields[@"invoice_id"], compoundFields[@"id"],
							"the compound output rename keeps its field identity");
				MADQP_EQ_ID(editedFields[@"code"], compoundFields[@"code"],
							"the compound unchanged output keeps its field identity");
				MADQPStage3DRefreshAndExpect(compoundEditedURL, @"compound-edited",
					(@[ @"invoice_id", @"code" ]),
					(@[ @"1|A-100", @"2|A-200", @"4|A-400", @"5|A-200" ]),
					"the edited compound document refreshes with the arm predicate change");
			}
			NSURL *downgraded = [root URLByAppendingPathComponent: @"stage3d-compound-downgrade.sqlite" isDirectory: NO];
			[[NSFileManager defaultManager] copyItemAtURL: compoundStore toURL: downgraded error: NULL];
			MADQP_CHECK(MADQPSQLiteExec(downgraded,
				@"UPDATE \"RptqMADQLProgram\" SET \"languageVersion\" = 1 WHERE \"identifier\" = 1;"),
				"the compound store copy was downgraded");
			MADQPExpectStoreRefusal(downgraded, NO, MADStoreErrorInvalidMADQLDefinition, nil,
									"a compound structure cannot open as language version 1");
			NSURL *missingQueryExtension = [root URLByAppendingPathComponent: @"stage3d-compound-missing.sqlite" isDirectory: NO];
			[[NSFileManager defaultManager] copyItemAtURL: compoundStore toURL: missingQueryExtension error: NULL];
			MADQP_CHECK(MADQPSQLiteExec(missingQueryExtension, @"DROP TABLE \"RptqMADQLQueryExtension\";"),
						"the query extension table was dropped");
			MADQPExpectStoreRefusal(missingQueryExtension, YES, MADStoreErrorInvalidMADQLDefinition, @"missing_extension_table",
									"a compound store needs the query extension table");
			NSURL *orphanQueryExtension = [root URLByAppendingPathComponent: @"stage3d-compound-orphan.sqlite" isDirectory: NO];
			[[NSFileManager defaultManager] copyItemAtURL: compoundStore toURL: orphanQueryExtension error: NULL];
			MADQP_CHECK(MADQPSQLiteExec(orphanQueryExtension,
				@"INSERT INTO \"RptqMADQLQueryExtension\" "
				@"(\"nodeID\", \"programID\", \"setOperation\", \"leftNodeID\", \"rightNodeID\") "
				@"VALUES ('qZ', 1, 0, 'q0', NULL);"),
				"an orphan query extension row was inserted into the store copy");
			MADQPExpectStoreRefusal(orphanQueryExtension, NO, MADStoreErrorInvalidMADQLDefinition, @"invalid_query_extension",
									"an orphan query extension row is refused");
		}

		// Leading-parenthesis compound: canonical text omits redundant outer
		// parentheses; apply must preserve stored node and field identities.
		NSURL *parenURL = [root URLByAppendingPathComponent: @"stage3d-paren.mad" isDirectory: NO];
		NSString *parenProgram = @"(SELECT o.OrderId AS id, o.OrderCode AS code FROM alpha.Orders AS o WHERE o.OrderId <= 3 "
			@"UNION SELECT o.OrderId AS id, o.OrderCode AS code FROM alpha.Orders AS o WHERE o.OrderId >= 5) ORDER BY id ASC;";
		MADHeadlessDocument *parenDoc = MADQPCreateDocument(parenURL, parenProgram, fixture, &error);
		MADQP_CHECK(parenDoc != nil, "the parenthesized compound document was created");
		if (parenDoc != nil) {
			MADHeadlessDocument *openedParen = [MADHeadlessDocument documentWithContentsOfURL: parenURL error: &error];
			MADQLDocumentStoredProgram *beforeParen = openedParen != nil
				? [MADQLDocumentPersistence readProgramFromStore: openedParen.storeContext.store error: &error] : nil;
			MADQP_CHECK(beforeParen != nil, "the parenthesized compound definition validates");
			if (beforeParen != nil) {
				MADQLStatementParseResult *reparseParen = MADQLParseStatement(beforeParen.canonicalText);
				MADQP_CHECK(reparseParen.succeeded, "the parenthesized canonical text reparses");
				NSURL *appliedParen = [root URLByAppendingPathComponent: @"stage3d-paren-applied.mad" isDirectory: NO];
				BOOL appliedOK = reparseParen.succeeded &&
					[MADQLDocumentAuthoring applyProgram: reparseParen.statement
											  toDocument: openedParen
												 outURL: appliedParen
												 ifMatch: nil
												   error: &error];
				MADQP_CHECK(appliedOK, "applying the parenthesized canonical text succeeds");
				if (appliedOK) {
					MADHeadlessDocument *openedAppliedParen = [MADHeadlessDocument documentWithContentsOfURL: appliedParen error: &error];
					MADQLDocumentStoredProgram *afterParen = openedAppliedParen != nil
						? [MADQLDocumentPersistence readProgramFromStore: openedAppliedParen.storeContext.store error: &error] : nil;
					MADQP_CHECK(afterParen != nil, "the applied parenthesized document validates");
					if (afterParen != nil) {
						MADQP_EQ_ID(afterParen.queryIDByNodeID, beforeParen.queryIDByNodeID,
									"apply preserves stored query node IDs for a parenthesized compound");
						MADQP_EQ_ID(afterParen.fieldIDByOutputIdentifier, beforeParen.fieldIDByOutputIdentifier,
									"apply preserves stored output field identities for a parenthesized compound");
						MADQP_EQ_ID(afterParen.canonicalText, beforeParen.canonicalText,
									"apply preserves the canonical text for a parenthesized compound");
					}
					MADQPStage3DRefreshAndExpect(appliedParen, @"paren",
						(@[ @"id", @"code" ]),
						(@[ @"1|A-100", @"2|A-200", @"3|A-300", @"5|A-200" ]),
						"the applied parenthesized compound refreshes to the expected rows");
				}
			}
		}

		// Nested compound forms: a derived relation over a compound and a WITH
		// definition whose query is a compound.
		NSURL *derivedURL = [root URLByAppendingPathComponent: @"stage3d-derived-compound.mad" isDirectory: NO];
		MADQP_CHECK(MADQPCreateDocument(derivedURL, MADQPStage3DDerivedCompoundProgramText(), fixture, &error) != nil,
					"the derived compound document was created");
		MADQPStage3DRefreshAndExpect(derivedURL, @"derived-compound",
			(@[ @"id", @"code" ]),
			(@[ @"1|A-100", @"2|A-200", @"3|A-300", @"4|A-400", @"5|A-200" ]),
			"the derived compound document refreshes DISTINCT rows");
		NSURL *withURL = [root URLByAppendingPathComponent: @"stage3d-with-compound.mad" isDirectory: NO];
		MADQP_CHECK(MADQPCreateDocument(withURL, MADQPStage3DWithCompoundProgramText(), fixture, &error) != nil,
					"the WITH compound document was created");
		MADQPStage3DRefreshAndExpect(withURL, @"with-compound",
			(@[ @"id", @"code" ]),
			(@[ @"1|A-100", @"2|A-200", @"5|A-200" ]),
			"the WITH compound document refreshes distinct rows");
	}
	MADQPRemoveURL(root);
}

static void MADQPImmutableSnapshotExpression(NSMutableString *out, MADQLExpression * _Nullable expression) {
	if (expression == nil) {
		[out appendString: @"e=nil;"];
		return;
	}
	[out appendFormat: @"e@%p:%ld:%ld:%ld:%@:%@:%@:%@:%ld:%@:%@;",
	 (__bridge const void *)expression, (long)expression.kind, (long)expression.operation,
	 (long)expression.referenceBindingKind, expression.boundInputAlias ?: @"-",
	 expression.boundFieldName ?: @"-", expression.boundOutputKey ?: @"-",
	 expression.boundOwnerNodeID ?: @"-", (long)expression.literalKind,
	 expression.literalText ?: @"-", expression.name.displayText ?: @"-"];
	MADQPImmutableSnapshotExpression(out, expression.operand);
	MADQPImmutableSnapshotExpression(out, expression.left);
	MADQPImmutableSnapshotExpression(out, expression.right);
	MADQPImmutableSnapshotExpression(out, expression.elseExpression);
	for (MADQLExpression *argument in expression.arguments ?: @[]) {
		MADQPImmutableSnapshotExpression(out, argument);
	}
}

static NSString *MADQPImmutableBoundSnapshot(MADQLBoundStatement *bound) {
	NSMutableString *out = [NSMutableString string];
	[out appendFormat: @"root=%@;stmt@%p;catalog=%d;colsDict@%p;nodesDict@%p;canonical=%@;",
	 bound.rootNodeID, (__bridge const void *)bound.statement, bound.catalogChecked ? 1 : 0,
	 (__bridge const void *)bound.columnsByNodeID, (__bridge const void *)bound.nodesByID,
	 MADQLCanonicalTextForBoundStatement(bound)];
	if (bound.statement.rootQuery != nil) {
		[out appendFormat: @"rootQuery@%p:%@;", (__bridge const void *)bound.statement.rootQuery,
		 bound.statement.rootQuery.nodeID ?: @"-"];
	}
	[out appendFormat: @"ordered=%lu;", (unsigned long)bound.orderedNodes.count];
	for (MADQLBoundNode *node in bound.orderedNodes) {
		[out appendFormat: @"node@%p:%@:%@:%ld:%d:%d:%d:query@%p:%@:exists=%d;",
		 (__bridge const void *)node, node.nodeID, node.name, (long)node.kind,
		 node.isSynthetic ? 1 : 0, node.isRoot ? 1 : 0, node.reachable ? 1 : 0,
		 (__bridge const void *)node.query, node.query.nodeID ?: @"-",
		 bound.nodesByID[node.nodeID] == node ? 1 : 0];
		[out appendFormat: @"set=%ld:%@:%@;deps=%@;inputsArr@%p;",
		 (long)node.setOperation, node.setLeftNodeID ?: @"-", node.setRightNodeID ?: @"-",
		 node.dependencies, (__bridge const void *)node.inputs];
		for (MADQLBoundInput *input in node.inputs) {
			[out appendFormat: @"in@%p:%@:%d:%@;rel@%p:%ld:%@;",
			 (__bridge const void *)input, input.alias, input.isDerived ? 1 : 0,
			 input.upstreamNodeID ?: @"-", (__bridge const void *)input.relation,
			 (long)input.relation.kind, input.relation.effectiveAlias ?: @"-"];
			if (input.upstreamOutputsByKey != nil) {
				[out appendFormat: @"upKeys=%@;", [input.upstreamOutputsByKey.allKeys sortedArrayUsingSelector: @selector(compare:)]];
				for (NSString *key in input.upstreamOutputsByKey) {
					MADQLBoundOutput *upstream = input.upstreamOutputsByKey[key];
					[out appendFormat: @"up=%@:@%p:%@;", key, (__bridge const void *)upstream, upstream.identifier];
				}
			}
		}
		[out appendFormat: @"outputsArr@%p;", (__bridge const void *)node.outputs];
		for (MADQLBoundOutput *output in node.outputs) {
			[out appendFormat: @"out@%p:%@:%@:%@:%lu:%ld:%d:%d:%d:%d:%d:%d:%@:%@:%@:%d:lin=%@:expr@%p;",
			 (__bridge const void *)output, output.identifier, output.key, output.name,
			 (unsigned long)output.ordinal, (long)output.kind, (int)output.scale,
			 output.nullable ? 1 : 0, output.offsetAware ? 1 : 0, output.nullLiteral ? 1 : 0,
			 output.isSimpleField ? 1 : 0, output.isPrivate ? 1 : 0,
			 output.sourceAlias ?: @"-", output.sourceField ?: @"-",
			 output.sourceFieldName ?: @"-", output.isPrivate ? 1 : 0,
			 output.lineage, (__bridge const void *)output.expression];
			MADQPImmutableSnapshotExpression(out, output.expression);
		}
		[out appendFormat: @"orderArr@%p;", (__bridge const void *)node.orderKeys];
		for (MADQLBoundOrderKey *key in node.orderKeys) {
			[out appendFormat: @"key@%p:%ld:%@:%@:%@:%@:%ld:%ld:%ld:%d:src@%p:%@:%ld;",
			 (__bridge const void *)key, (long)key.referenceBindingKind,
			 key.inputAlias ?: @"-", key.fieldName ?: @"-", key.outputKey ?: @"-",
			 key.ownerNodeID ?: @"-", (long)key.direction, (long)key.nullsPlacement,
			 (long)key.kind, (int)key.scale, (__bridge const void *)key.sourceKey,
			 key.sourceKey.name.displayText ?: @"-", (long)key.sourceKey.direction];
		}
		[out appendFormat: @"colsArr@%p;", (__bridge const void *)bound.columnsByNodeID[node.nodeID]];
		for (MADQueryColumn *column in bound.columnsByNodeID[node.nodeID] ?: @[]) {
			[out appendFormat: @"c@%p:%@:%@:%ld:%d;", (__bridge const void *)column,
			 column.key, column.name, (long)column.kind, (int)column.scale];
		}
	}
	return out;
}

static void madqpTestRepeatedAuthoringPreservesImmutableBoundStatement(void) {
	NSURL *root = MADQPNewRootDirectory();
	@autoreleasepool {
		MADQPFixture *fixture = [MADQPFixture standardFixtureInRoot: root];
		NSError *error = nil;
		NSString *programText = MADQPStandardProgramText();
		MADQLStatementParseResult *structure = MADQLParseStatement(programText);
		MADQLStatementParseResult *bindingParse = MADQLParseStatement(programText);
		MADQP_CHECK(structure.succeeded && structure.statement != nil, "the repeated-authoring structure parses");
		MADQP_CHECK(bindingParse.succeeded && bindingParse.statement != nil, "the repeated-authoring binding tree parses");
		if (!structure.succeeded || !bindingParse.succeeded) { MADQPRemoveURL(root); return; }
		MADQPSourceCatalog *catalog = [MADQPSourceCatalog catalogForSchemas: fixture.schemas];
		MADQLBoundStatement *bound = [MADQLBinder bindStatement: bindingParse.statement
													   bindings: fixture.descriptors
														catalog: catalog];
		MADQP_CHECK(bound.succeeded, "the repeated-authoring program binds");
		if (!bound.succeeded) { MADQPRemoveURL(root); return; }
		NSString *snapshotBefore = MADQPImmutableBoundSnapshot(bound);

		// Authoring twice with the same caller-owned bound statement leaves it unchanged
		// and produces equivalent validated revision-5 documents.
		NSURL *firstURL = [root URLByAppendingPathComponent: @"repeat-authoring-1.mad" isDirectory: NO];
		NSURL *secondURL = [root URLByAppendingPathComponent: @"repeat-authoring-2.mad" isDirectory: NO];
		MADHeadlessDocument *first = [MADQLDocumentAuthoring createDocumentAtURL: firstURL
																		 program: structure.statement
																  boundStatement: bound
																	  descriptors: fixture.descriptors
																		  schemas: fixture.schemas
																			error: &error];
		MADQP_CHECK(first != nil, "the first repeated authoring create succeeds");
		error = nil;
		MADHeadlessDocument *second = [MADQLDocumentAuthoring createDocumentAtURL: secondURL
																		  program: structure.statement
																   boundStatement: bound
																	   descriptors: fixture.descriptors
																		   schemas: fixture.schemas
																			 error: &error];
		MADQP_CHECK(second != nil, "the second repeated authoring create succeeds");
		MADQP_EQ_ID(MADQPImmutableBoundSnapshot(bound), snapshotBefore,
					"repeated document authoring leaves the caller's bound statement unchanged");

		MADQLDocumentStoredProgram *firstProgram = nil;
		MADQLDocumentStoredProgram *secondProgram = nil;
		if (first != nil) {
			MADHeadlessDocument *reopened = [MADHeadlessDocument documentWithContentsOfURL: firstURL error: &error];
			MADQP_CHECK(reopened != nil, "the first authored document reopens");
			error = nil;
			firstProgram = reopened != nil
				? [MADQLDocumentPersistence readProgramFromStore: reopened.storeContext.store error: &error] : nil;
			MADQP_CHECK(firstProgram != nil, "the first authored definition validates");
		}
		if (second != nil) {
			MADHeadlessDocument *reopened = [MADHeadlessDocument documentWithContentsOfURL: secondURL error: &error];
			MADQP_CHECK(reopened != nil, "the second authored document reopens");
			error = nil;
			secondProgram = reopened != nil
				? [MADQLDocumentPersistence readProgramFromStore: reopened.storeContext.store error: &error] : nil;
			MADQP_CHECK(secondProgram != nil, "the second authored definition validates");
		}
		if (firstProgram != nil && secondProgram != nil) {
			MADQP_EQ_ID(firstProgram.canonicalText, secondProgram.canonicalText,
						"repeated authoring emits the same canonical text");
			MADQP_EQ_ID(firstProgram.definitionDigest, secondProgram.definitionDigest,
						"repeated authoring produces the same definition digest");
			MADQP_EQ_ID(firstProgram.queryIDByNodeID, secondProgram.queryIDByNodeID,
						"repeated authoring assigns the same query identities");
			MADQP_EQ_ID(firstProgram.fieldIDByOutputIdentifier, secondProgram.fieldIDByOutputIdentifier,
						"repeated authoring assigns the same field identities");
		}
		MADQP_EQ_ID(MADQPImmutableBoundSnapshot(bound), snapshotBefore,
					"reopening authored documents leaves the caller's bound statement unchanged");

		// Stable-ID adoption during repeated apply keeps stored node and field identities
		// for canonical text whose redundant parentheses were omitted.
		NSURL *parenURL = [root URLByAppendingPathComponent: @"repeat-paren.mad" isDirectory: NO];
		error = nil;
		NSString *parenProgram =
			@"(SELECT o.OrderId AS id, o.OrderCode AS code FROM alpha.Orders AS o WHERE o.OrderId <= 3 "
			@"UNION SELECT o.OrderId AS id, o.OrderCode AS code FROM alpha.Orders AS o WHERE o.OrderId >= 5) ORDER BY id ASC;";
		MADHeadlessDocument *parenDoc = MADQPCreateDocument(parenURL, parenProgram, fixture, &error);
		MADQP_CHECK(parenDoc != nil, "the repeated-apply compound document was created");
		if (parenDoc != nil) {
			NSData *parenBytes = [NSData dataWithContentsOfURL: parenURL options: 0 error: NULL];
			MADHeadlessDocument *openedParen = [MADHeadlessDocument documentWithContentsOfURL: parenURL error: &error];
			MADQP_CHECK(openedParen != nil, "the compound document opens for repeated apply");
			error = nil;
			MADQLDocumentStoredProgram *beforeParen = openedParen != nil
				? [MADQLDocumentPersistence readProgramFromStore: openedParen.storeContext.store error: &error] : nil;
			MADQP_CHECK(beforeParen != nil, "the stored compound definition validates before apply");
			if (openedParen != nil && beforeParen != nil) {
				MADQLStatementParseResult *reparse = MADQLParseStatement(beforeParen.canonicalText);
				MADQP_CHECK(reparse.succeeded, "the compound canonical text reparses for repeated apply");
				if (reparse.succeeded) {
					NSURL *appliedURL1 = [root URLByAppendingPathComponent: @"repeat-paren-applied1.mad" isDirectory: NO];
					NSURL *appliedURL2 = [root URLByAppendingPathComponent: @"repeat-paren-applied2.mad" isDirectory: NO];
					error = nil;
					BOOL applied1 = [MADQLDocumentAuthoring applyProgram: reparse.statement
															  toDocument: openedParen
																  outURL: appliedURL1
																 ifMatch: nil
																   error: &error];
					MADQP_CHECK(applied1, "the first repeated apply succeeds");
					error = nil;
					BOOL applied2 = [MADQLDocumentAuthoring applyProgram: reparse.statement
															  toDocument: openedParen
																  outURL: appliedURL2
																 ifMatch: nil
																   error: &error];
					MADQP_CHECK(applied2, "the second repeated apply succeeds");
					MADQP_EQ_ID([NSData dataWithContentsOfURL: parenURL options: 0 error: NULL], parenBytes,
								"repeated apply leaves the source document bytes unchanged");
					MADQLDocumentStoredProgram *after1 = nil;
					MADQLDocumentStoredProgram *after2 = nil;
					if (applied1) {
						MADHeadlessDocument *document1 = [MADHeadlessDocument documentWithContentsOfURL: appliedURL1 error: &error];
						MADQP_CHECK(document1 != nil, "the first applied document reopens");
						error = nil;
						after1 = document1 != nil
							? [MADQLDocumentPersistence readProgramFromStore: document1.storeContext.store error: &error] : nil;
						MADQP_CHECK(after1 != nil, "the first applied definition validates");
					}
					if (applied2) {
						MADHeadlessDocument *document2 = [MADHeadlessDocument documentWithContentsOfURL: appliedURL2 error: &error];
						MADQP_CHECK(document2 != nil, "the second applied document reopens");
						error = nil;
						after2 = document2 != nil
							? [MADQLDocumentPersistence readProgramFromStore: document2.storeContext.store error: &error] : nil;
						MADQP_CHECK(after2 != nil, "the second applied definition validates");
					}
					if (after1 != nil && after2 != nil) {
						for (MADQLDocumentStoredProgram *after in @[ after1, after2 ]) {
							MADQP_EQ_ID(after.queryIDByNodeID, beforeParen.queryIDByNodeID,
										"repeated apply preserves stored query node IDs");
							MADQP_EQ_ID(after.fieldIDByOutputIdentifier, beforeParen.fieldIDByOutputIdentifier,
										"repeated apply preserves stored output field identities");
							MADQP_EQ_ID(after.canonicalText, beforeParen.canonicalText,
										"repeated apply preserves canonical text");
							MADQP_EQ_ID(after.definitionDigest, beforeParen.definitionDigest,
										"repeated apply preserves the definition digest");
						}
					}
					if (applied1) {
						MADQPStage3DRefreshAndExpect(appliedURL1, @"repeat-paren-1",
							(@[ @"id", @"code" ]),
							(@[ @"1|A-100", @"2|A-200", @"3|A-300", @"5|A-200" ]),
							"the first repeatedly applied compound refreshes");
					}
					if (applied2) {
						MADQPStage3DRefreshAndExpect(appliedURL2, @"repeat-paren-2",
							(@[ @"id", @"code" ]),
							(@[ @"1|A-100", @"2|A-200", @"3|A-300", @"5|A-200" ]),
							"the second repeatedly applied compound refreshes");
					}
				}
			}
		}
		MADQP_EQ_ID(MADQPImmutableBoundSnapshot(bound), snapshotBefore,
					"repeated authoring and apply leave the original bound statement unchanged");
	}
	MADQPRemoveURL(root);
}

#pragma mark - Tests

#if __APPLE__
@interface MADQLDocumentPersistenceTests : XCTestCase
@end

@implementation MADQLDocumentPersistenceTests

- (void)testLegacyDocumentsOpenUnchangedAcrossRevisions {
	madqpTestLegacyDocumentsOpenUnchangedAcrossRevisions();
}

- (void)testExplicitMADQLMigrationRollsBackOnFailureAndReadOnly {
	madqpTestExplicitMADQLMigrationRollsBackOnFailureAndReadOnly();
}

- (void)testRevisionFiveMarkerAndVersionRefusals {
	madqpTestRevisionFiveMarkerAndVersionRefusals();
}

- (void)testArchiveCapabilitiesAndOldReaderRefusal {
	madqpTestArchiveCapabilitiesAndOldReaderRefusal();
}

- (void)testCanonicalRoundTripAndStructureAuthority {
	madqpTestCanonicalRoundTripAndStructureAuthority();
}

- (void)testCanonicalEmissionAndExecutionPreservation {
	madqpTestCanonicalEmissionAndExecutionPreservation();
}

- (void)testStructuralValidationRefusesMalformedStores {
	madqpTestStructuralValidationRefusesMalformedStores();
}

- (void)testApplyCompatibleAndRefusals {
	madqpTestApplyCompatibleAndRefusals();
}

- (void)testLayoutOnlySavePreservesRevisionFiveExtension {
	madqpTestLayoutOnlySavePreservesRevisionFiveExtension();
}

- (void)testParameterPersistenceAndCredentialHygiene {
	madqpTestParameterPersistenceAndCredentialHygiene();
}

- (void)testRefreshPublicationAndParameterFailures {
	madqpTestRefreshPublicationAndParameterFailures();
}

- (void)testStage3DExtendedDocuments {
	madqpTestStage3DDocumentRoundTrips();
}

- (void)testRepeatedAuthoringPreservesImmutableBoundStatement {
	madqpTestRepeatedAuthoringPreservesImmutableBoundStatement();
}

@end
#else
MAD_TEST_MAIN("MADQLDocumentPersistenceTests",
	MAD_TEST(madqpTestLegacyDocumentsOpenUnchangedAcrossRevisions),
	MAD_TEST(madqpTestExplicitMADQLMigrationRollsBackOnFailureAndReadOnly),
	MAD_TEST(madqpTestRevisionFiveMarkerAndVersionRefusals),
	MAD_TEST(madqpTestArchiveCapabilitiesAndOldReaderRefusal),
	MAD_TEST(madqpTestCanonicalRoundTripAndStructureAuthority),
	MAD_TEST(madqpTestCanonicalEmissionAndExecutionPreservation),
	MAD_TEST(madqpTestStructuralValidationRefusesMalformedStores),
	MAD_TEST(madqpTestApplyCompatibleAndRefusals),
	MAD_TEST(madqpTestLayoutOnlySavePreservesRevisionFiveExtension),
	MAD_TEST(madqpTestParameterPersistenceAndCredentialHygiene),
	MAD_TEST(madqpTestRefreshPublicationAndParameterFailures),
	MAD_TEST(madqpTestStage3DDocumentRoundTrips),
	MAD_TEST(madqpTestRepeatedAuthoringPreservesImmutableBoundStatement));
#endif
