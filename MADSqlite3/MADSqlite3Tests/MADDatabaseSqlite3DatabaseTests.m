//
//  MADDatabaseSqlite3DatabaseTests.m
//  MADSqlite3Tests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Stateful coverage for the MADSqlite3 framework that exercises a real on-disk
//  sqlite3 database:
//    * MADDatabaseSqlite3 open/connection lifecycle (databaseHandle, tableExist:,
//      safe identifiers, identifier).
//    * MADArrayCaching end-to-end (initialize, add, read, remove).
//    * The write port: a bare <MADDataTableWriting> conformer with no MADDataTable
//      behind it, filled by the driver's row loop.
//

#import <XCTest/XCTest.h>

#import <MADSqlite3/MADDatabaseSqlite3.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>
#import <MADSqlite3/MADArrayCaching.h>
#import <MADSqlite3/MADDataTableFast.h>
#import "MADDataTableObjectEnumerator.h"
#import "MADDataTableSingleColumnEnumerator.h"

#import <MADFoundation/MADCacheProtocol.h>
#import <MADFoundation/MADDataTable.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADAPI/MADDatabaseField.h>
#import <MADAPI/MADDatabaseDataBinding.h>
#import <MADAPI/MADQuery.h>

#import "sqlite3.h"
#include <limits.h>

// Minimal MADCacheProtocol implementation that points MADArrayCaching at a
// caller-supplied directory.
@interface MADArrayCachingDirectoryDouble : NSObject <MADCacheProtocol>
@property (nonatomic, strong) NSURL *directory;
@end

@implementation MADArrayCachingDirectoryDouble
- (NSURL *)cachedFilesDirectory {
	return self.directory;
}
@end

// MADQuery subclass that returns a caller-supplied SQL string.  Lets the
// enumerator tests exercise the enumerators independent of any query builder.
@interface MADFixedSqlQuery : MADQuery
@property (nonatomic, copy) NSString *sql;
@end

@implementation MADFixedSqlQuery
- (NSString *)getSql:(NSError * __autoreleasing *)error {
	return self.sql;
}
@end

#pragma mark - The write port alone

// Conforms to <MADDataTableWriting> and to nothing else: not a MADDataTable, so no
// concrete MADDataTableFast behind it, and no cache delegate, so no .maddb file and
// no [MADApplication AppDelegate].  Handing one of these to the driver is what proves
// the driver is decoupled from the table class -- before Phase 1 it asked for a
// MADDataTable, and with it everything above.
@interface MADWritePortRecorder : NSObject <MADDataTableWriting>

@property (nonatomic, strong) NSMutableArray <NSString *> *columnKeys;
@property (nonatomic, strong) NSMutableDictionary <NSString *, MADDataColumn *> *columns;
/// The rows the driver handed over, in the order it handed them over.
@property (nonatomic, strong) NSMutableArray <NSDictionary <NSString *, id> *> *rows;
/// Every port call, in order, so the call sequence itself can be asserted.
@property (nonatomic, strong) NSMutableArray <NSString *> *callLog;
@property (nonatomic, assign) NSUInteger beginBulkInsertCount;
@property (nonatomic, assign) NSUInteger endBulkInsertCount;

@end

@implementation MADWritePortRecorder

- (instancetype)init {
	if (self = [super init]) {
		_columnKeys = [[NSMutableArray alloc] init];
		_columns = [[NSMutableDictionary alloc] init];
		_rows = [[NSMutableArray alloc] init];
		_callLog = [[NSMutableArray alloc] init];
	}
	return self;
}

- (void)removeAllObjects {
	[self.callLog addObject:@"removeAllObjects"];
	[self.columnKeys removeAllObjects];
	[self.columns removeAllObjects];
	[self.rows removeAllObjects];
}

- (void)addColumn:(MADDataColumn *)column {
	[self.callLog addObject:@"addColumn:"];
	self.columns[column.fieldName] = column;
	[self.columnKeys addObject:column.fieldName];
}

- (bool)addRow:(NSArray *)row error:(NSError * __autoreleasing *)error {
	[self.callLog addObject:@"addRow:error:"];
	return true;
}

- (void)addRowWithDataForFieldKeys:(NSDictionary<NSString *, id> *)row {
	[self.callLog addObject:@"addRowWithDataForFieldKeys:"];
	[self.rows addObject:row];
}

- (void)sortUsingDescriptors:(NSArray<NSSortDescriptor *> *)sortDescriptors {
	[self.callLog addObject:@"sortUsingDescriptors:"];
}

- (void)beginBulkInsert {
	self.beginBulkInsertCount++;
	[self.callLog addObject:@"beginBulkInsert"];
}

- (void)endBulkInsert {
	self.endBulkInsertCount++;
	[self.callLog addObject:@"endBulkInsert"];
}

@end

@interface MADDatabaseSqlite3DatabaseTests : XCTestCase
@property (nonatomic, strong) NSURL *tempDirectory;
@property (nonatomic, strong) NSURL *databaseURL;
@end

@implementation MADDatabaseSqlite3DatabaseTests

- (void)setUp {
	[super setUp];
	NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
	self.tempDirectory = [NSURL fileURLWithPath:path isDirectory:YES];
	[[NSFileManager defaultManager] createDirectoryAtURL:self.tempDirectory
							  withIntermediateDirectories:YES
											   attributes:nil
													error:nil];
	self.databaseURL = [self.tempDirectory URLByAppendingPathComponent:@"test.sqlite"];
}

- (void)tearDown {
	[[NSFileManager defaultManager] removeItemAtURL:self.tempDirectory error:nil];
	self.tempDirectory = nil;
	self.databaseURL = nil;
	[super tearDown];
}

- (MADDatabaseSqlite3 *)makeOpenDatabase {
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:self.databaseURL];
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	database.databaseConnection = connection;
	[database openDatabase];
	return database;
}

#pragma mark - MADDatabaseSqlite3 connection lifecycle

- (void)testDatabaseHandleNilBeforeOpen {
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	XCTAssertEqual([database databaseHandle], NULL);
}

- (void)testOpenDatabaseCreatesHandleAndFile {
	MADDatabaseSqlite3 *database = [self makeOpenDatabase];
	XCTAssertNotEqual([database databaseHandle], NULL);
	NSString *databasePath = self.databaseURL.path;
	XCTAssertNotNil(databasePath);
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:databasePath]);
}

- (void)testOpenDatabaseWithFlags {
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:self.databaseURL];
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	database.databaseConnection = connection;
	[database openDatabaseWithFlags:SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_SHAREDCACHE | SQLITE_OPEN_FULLMUTEX];
	XCTAssertNotEqual([database databaseHandle], NULL);
}

- (void)testIdentifier {
	MADDatabaseSqlite3 *database = [self makeOpenDatabase];
	XCTAssertEqualObjects([database identifier], @"Sqlite 3");
}

- (void)testTableExist {
	MADDatabaseSqlite3 *database = [self makeOpenDatabase];
	XCTAssertFalse([database tableExist:@"missing_table"]);

	sqlite3 *handle = (sqlite3 *)database.databaseHandle;
	XCTAssertEqual(sqlite3_exec(handle, "CREATE TABLE present_table (id INTEGER);", NULL, NULL, NULL), SQLITE_OK);
	XCTAssertTrue([database tableExist:@"present_table"]);
}

- (void)testInstanceSafeIdentifiers {
	MADDatabaseSqlite3 *database = [self makeOpenDatabase];
	XCTAssertEqualObjects([database newSafeIdentifier:@"name"], @"\"name\"");
	XCTAssertEqualObjects([database queryKey:@"field" table:@"tbl"], @"\"tbl\".\"field\"");
}

// SQLite does not enforce a declared type's arguments, but they are what the author
// wrote, and the report formatter reads `decimals` as the default fraction count.  A
// `NUMERIC(10,2)` amount used to import with scale 0 and print as an integer.
- (void)testFieldsForTableKeepsDeclaredPrecisionAndScale {
	sqlite3 *ddl = NULL;
	sqlite3_open(self.databaseURL.path.UTF8String, &ddl);
	sqlite3_exec(ddl,
				 "CREATE TABLE amounts (id INTEGER, amount NUMERIC(10,2), label NVARCHAR(70));",
				 NULL, NULL, NULL);
	sqlite3_close(ddl);

	MADDatabaseSqlite3 *database = [self makeOpenDatabase];
	NSError *error = nil;
	NSArray<MADDatabaseField *> *fields = [database fieldsForTable:@"amounts" connection:nil error:&error];
	XCTAssertNil(error);
	XCTAssertEqual(fields.count, 3);
	for (MADDatabaseField *field in fields) {
		if ([field.name isEqualToString:@"amount"]) {
			XCTAssertEqual(field.width, 10);
			XCTAssertEqual(field.decimals, 2);
		} else if ([field.name isEqualToString:@"label"]) {
			XCTAssertEqual(field.width, 70);
			XCTAssertEqual(field.decimals, 0);
		} else {
			XCTAssertEqual(field.width, 0);
			XCTAssertEqual(field.decimals, 0);
		}
	}
}

#pragma mark - MADArrayCaching lifecycle

- (MADArrayCaching *)makeArrayCaching {
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = self.tempDirectory;
	NSSet *types = [NSSet setWithObject:[NSString class]];
	MADArrayCaching *cache = [[MADArrayCaching alloc] initWithIdentifier:@"testCache"
														cachedDelegate:delegate
																  types:types];
	XCTAssertTrue([cache initializeDatabaseWithError:NULL]);
	return cache;
}

- (void)testArrayCachingInitializationFailureReportsErrorWithoutHandle {
	NSString *filePath = [self.tempDirectory URLByAppendingPathComponent:@"not-a-directory"].path;
	[[NSFileManager defaultManager] createFileAtPath:filePath contents:[NSData data] attributes:nil];
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = [NSURL fileURLWithPath:filePath isDirectory:YES];
	MADArrayCaching *cache = [[MADArrayCaching alloc] initWithIdentifier:@"failureCache"
														cachedDelegate:delegate
																  types:[NSSet setWithObject:[NSString class]]];
	NSError *error = nil;
	XCTAssertFalse([cache initializeDatabaseWithError:&error]);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(cache.state, MADArrayCachingStateUnknown);
}

- (void)testArrayCachingLifecycle {
	MADArrayCaching *cache = [self makeArrayCaching];
	XCTAssertEqual(cache.state, MADArrayCachingStateEmpty);

	[cache addObject:@"alpha"];
	[cache addObject:@"bravo"];

	XCTAssertEqual([cache count], 2);
	XCTAssertEqualObjects([cache objectAtIndex:0], @"alpha");
	XCTAssertEqualObjects([cache objectAtIndex:1], @"bravo");

	[cache finalizeDatabase];
}

- (void)testArrayCachingObjectAtIndexedSubscript {
	MADArrayCaching *cache = [self makeArrayCaching];
	[cache addObject:@"gamma"];
	XCTAssertEqualObjects(cache[0], @"gamma");
	[cache finalizeDatabase];
}

- (void)testArrayCachingOutOfRangeReturnsNil {
	MADArrayCaching *cache = [self makeArrayCaching];
	[cache addObject:@"delta"];
	XCTAssertNil([cache objectAtIndex:5]);
	[cache finalizeDatabase];
}

- (void)testArrayCachingRemoveAllObjects {
	MADArrayCaching *cache = [self makeArrayCaching];
	[cache addObject:@"epsilon"];
	[cache addObject:@"zeta"];

	XCTAssertTrue([cache removeAllObjects]);
	XCTAssertNil([cache objectAtIndex:0]);

	[cache finalizeDatabase];
}

// An empty cache must report zero and empty; -isEmpty was inverted (returned YES
// when there were rows) and -count read a garbage value off a done statement.
- (void)testArrayCachingIsEmptyAndCountForEmpty {
	MADArrayCaching *cache = [self makeArrayCaching];

	XCTAssertTrue([cache isEmpty], @"a fresh cache is empty");
	XCTAssertEqual([cache count], (NSUInteger)0);

	[cache addObject:@"alpha"];
	XCTAssertFalse([cache isEmpty], @"a cache with a row is not empty");
	XCTAssertEqual([cache count], (NSUInteger)1);

	[cache addObject:@"bravo"];
	XCTAssertEqual([cache count], (NSUInteger)2);

	XCTAssertTrue([cache removeAllObjects]);
	XCTAssertTrue([cache isEmpty]);
	XCTAssertEqual([cache count], (NSUInteger)0);

	[cache finalizeDatabase];
}

// The render cache is read repeatedly; a repeated read must return the cached object
// rather than unarchive a fresh copy each time, and the object must round-trip.
- (void)testArrayCachingRepeatedReadsReturnTheCachedObject {
	MADArrayCaching *cache = [self makeArrayCaching];
	[cache addObject:@"alpha"];
	[cache addObject:@"bravo"];

	XCTAssertEqualObjects([cache objectAtIndex:1], @"bravo");
	XCTAssertEqualObjects([cache objectAtIndex:0], @"alpha");
	XCTAssertEqualObjects([cache objectAtIndex:1], @"bravo");
	XCTAssertEqual([cache objectAtIndex:1], [cache objectAtIndex:1],
				   @"a repeated read returns the same cached instance");

	[cache finalizeDatabase];
}

#pragma mark - Enumerators

- (MADDataColumn *)makeColumnWithIdentifier:(NSString *)identifier type:(MADDataType)type {
	MADDataColumn *column = [[MADDataColumn alloc] initWithIdentifier:identifier];
	column.fieldName = identifier;
	column.type = type;
	return column;
}

- (void)createPeopleTable {
	sqlite3 *db = NULL;
	sqlite3_open(self.databaseURL.path.UTF8String, &db);
	sqlite3_exec(db, "CREATE TABLE people (name TEXT, age INTEGER);", NULL, NULL, NULL);
	sqlite3_exec(db, "INSERT INTO people (name, age) VALUES ('alice', 30);", NULL, NULL, NULL);
	sqlite3_exec(db, "INSERT INTO people (name, age) VALUES ('bob', 25);", NULL, NULL, NULL);
	sqlite3_close(db);
}

- (void)testDataTableObjectEnumerator {
	[self createPeopleTable];
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:self.databaseURL];

	MADFixedSqlQuery *query = [[MADFixedSqlQuery alloc] init];
	query.sql = @"SELECT name, age, ROWID FROM people ORDER BY rowid";

	NSDictionary *columns = @{
		@"name": [self makeColumnWithIdentifier:@"name" type:MADDataTypeString],
		@"age": [self makeColumnWithIdentifier:@"age" type:MADDataTypeInteger],
	};
	NSArray *columnKeys = @[@"name", @"age"];

	MADDataTableObjectEnumerator *enumerator = [[MADDataTableObjectEnumerator alloc]
		initWithDatabaseConnection:connection columns:columns columnKeys:columnKeys query:query];

	NSArray *all = [enumerator allObjects];
	XCTAssertEqual(all.count, 2);
	XCTAssertEqualObjects(all[0][@"name"], @"alice");
	XCTAssertEqualObjects(all[0][@"age"], @30);
	XCTAssertEqualObjects(all[1][@"name"], @"bob");
	XCTAssertEqualObjects(all[1][@"age"], @25);
}

- (void)testDataTableSingleColumnEnumerator {
	[self createPeopleTable];
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:self.databaseURL];

	MADFixedSqlQuery *query = [[MADFixedSqlQuery alloc] init];
	query.sql = @"SELECT name FROM people ORDER BY rowid";

	NSDictionary *columns = @{@"name": [self makeColumnWithIdentifier:@"name" type:MADDataTypeString]};
	NSArray *columnKeys = @[@"name"];

	MADDataTableSingleColumnEnumerator *enumerator = [[MADDataTableSingleColumnEnumerator alloc]
		initWithDatabaseConnection:connection columns:columns columnKeys:columnKeys query:query];

	NSArray *all = [enumerator allObjects];
	XCTAssertEqual(all.count, 2);
	XCTAssertEqualObjects(all[0], @"alice");
	XCTAssertEqualObjects(all[1], @"bob");
}

#pragma mark - Literal quoting

// A text filter used to be written as "London" -- a double-quoted token, which SQLite reads
// as a *column* name.  That survived only because SQLITE_DQS defaults to on;
// Compressor/sqlite3.xcconfig pins it to 0, and the London sample then failed to refresh
// with "no such column: London".  This puts a value containing a quote through a real query
// in the build that ships, so a literal that is bare or double-quoted fails here instead of
// in the app: either way the statement does not prepare and no row comes back.
- (void)testNewSafeLiteralProducesAValueSQLiteWillRead {
	sqlite3 *ddl = NULL;
	sqlite3_open(self.databaseURL.path.UTF8String, &ddl);
	sqlite3_exec(ddl, "CREATE TABLE people (name TEXT, age INTEGER);", NULL, NULL, NULL);
	sqlite3_exec(ddl, "INSERT INTO people (name, age) VALUES ('O''Brien', 41);", NULL, NULL, NULL);
	sqlite3_close(ddl);

	MADDatabaseSqlite3 *database = [self makeOpenDatabase];
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:self.databaseURL];

	MADFixedSqlQuery *query = [[MADFixedSqlQuery alloc] init];
	query.sql = [NSString stringWithFormat:@"SELECT name, age FROM people WHERE name = %@ ORDER BY rowid",
				 [database newSafeLiteral:@"O'Brien"]];

	MADDataTableObjectEnumerator *enumerator = [[MADDataTableObjectEnumerator alloc]
		initWithDatabaseConnection:connection
						   columns:@{@"name": [self makeColumnWithIdentifier:@"name" type:MADDataTypeString],
									 @"age": [self makeColumnWithIdentifier:@"age" type:MADDataTypeInteger]}
						columnKeys:@[@"name", @"age"]
							 query:query];

	NSArray *all = [enumerator allObjects];
	XCTAssertEqual(all.count, (NSUInteger)1, @"the literal did not select the row it names: %@", query.sql);
	XCTAssertEqualObjects(all[0][@"name"], @"O'Brien");
	XCTAssertEqualObjects(all[0][@"age"], @41);
}

#pragma mark - MADDataTableFast

- (void)testDataTableFastTableName {
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:123 fromCache:YES];
	XCTAssertEqualObjects([table tableName], @"t123");
}

- (void)testDataTableFastRoundTrip {
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = self.tempDirectory;

	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	table.cacheDelegate = delegate;

	[table addColumn:[self makeColumnWithIdentifier:@"name" type:MADDataTypeString]];
	[table addColumn:[self makeColumnWithIdentifier:@"age" type:MADDataTypeInteger]];

	[table addRowWithDataForFieldKeys:@{@"name": @"alice", @"age": @30}];
	[table addRowWithDataForFieldKeys:@{@"name": @"bob", @"age": @25}];

	XCTAssertEqual([table numberOfRows], 2);

	NSDictionary *row0 = [table objectAtRow:0];
	XCTAssertEqualObjects(row0[@"name"], @"alice");
	XCTAssertEqualObjects(row0[@"age"], @30);

	NSDictionary *row1 = [table objectAtRow:1];
	XCTAssertEqualObjects(row1[@"name"], @"bob");
	XCTAssertEqualObjects(row1[@"age"], @25);

	XCTAssertNotNil([table columnKeyForColumnName:@"name"]);
}

// Loading a retained cache is a read-only open: a missing row database must fail
// cleanly without SQLITE_OPEN_CREATE creating a 0-byte file or a missing parent.
- (void)testLoadWithPlistDiscardsACacheUrlWhoseDirectoryIsGone {
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = self.tempDirectory;

	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	table.cacheDelegate = delegate;

	NSMutableDictionary *plist = [[table copyPlist] mutableCopy];
	NSString *gone = [self.tempDirectory.path stringByAppendingPathComponent:@"gone/gone.maddb"];
	plist[@"urlFastCache"] = [[NSURL fileURLWithPath: gone] absoluteString];

	MADDataTableFast *reloaded = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	reloaded.cacheDelegate = delegate;
	NSError *error = nil;
	XCTAssertFalse([reloaded loadWithPlist: plist error: &error]);
	XCTAssertNotNil(error);
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath: gone],
				   @"the read-only load created a row database in a missing directory");
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:
		[self.tempDirectory.path stringByAppendingPathComponent:@"gone"]],
		@"the read-only load created the missing parent directory");
}

- (void)testLoadWithPlistKeepsACacheUrlWhoseDirectoryIsPresent {
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = self.tempDirectory;

	NSURL *live = [self.tempDirectory URLByAppendingPathComponent:@"7.maddb" isDirectory:NO];
	sqlite3 *handle = NULL;
	XCTAssertEqual(sqlite3_open(live.path.UTF8String, &handle), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(handle, "CREATE TABLE t (c INTEGER);", NULL, NULL, NULL), SQLITE_OK);
	sqlite3_close(handle);

	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	table.cacheDelegate = delegate;
	NSMutableDictionary *plist = [[table copyPlist] mutableCopy];
	plist[@"urlFastCache"] = live.absoluteString;

	MADDataTableFast *reloaded = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	reloaded.cacheDelegate = delegate;
	NSError *error = nil;
	XCTAssertTrue([reloaded loadWithPlist: plist error: &error], @"load failed: %@", error);

	NSURL *resolved = [reloaded valueForKey: @"urlFastCache"];
	XCTAssertEqualObjects(resolved.path, live.path);
}

- (void)testLoadWithPlistFailsWhenTheRowFileIsMissingWithoutCreatingIt {
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = self.tempDirectory;

	NSURL *missing = [self.tempDirectory URLByAppendingPathComponent:@"missing.maddb" isDirectory:NO];
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	table.cacheDelegate = delegate;
	NSMutableDictionary *plist = [[table copyPlist] mutableCopy];
	plist[@"urlFastCache"] = missing.absoluteString;

	MADDataTableFast *reloaded = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	reloaded.cacheDelegate = delegate;
	NSError *error = nil;
	XCTAssertFalse([reloaded loadWithPlist: plist error: &error]);
	XCTAssertNotNil(error);
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath: missing.path],
				   @"the read-only cache load created a 0-byte row database");
}

// Reading a stale absolute URL is safe now, but writing one is how the staleness got
// in: the path names the data container, and the container does not survive a
// reinstall.  What is written is the file name alone.
- (void)testCopyPlistStoresTheCacheFileNameNotAnAbsoluteUrl {
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = self.tempDirectory;

	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	table.cacheDelegate = delegate;

	NSString *stored = [table copyPlist][@"urlFastCache"];
	XCTAssertEqualObjects(stored, @"7.maddb",
						  @"the plist stored a path, which names the container as well as the file");
	XCTAssertFalse([stored containsString: @"/"], @"a container path was written: %@", stored);
	XCTAssertNil([NSURL URLWithString: stored].scheme, @"the stored value still parses as an absolute URL");
}

// The format fix in one test: a plist written against one cache directory resolves
// against the directory in use when it is read, so the cache survives the container
// that wrote it -- which is what an absolute URL could not do.
- (void)testLoadWithPlistResolvesAStoredFileNameInTheDirectoryInUseNow {
	NSURL *otherDirectory = [self.tempDirectory URLByAppendingPathComponent:@"other" isDirectory:YES];
	[[NSFileManager defaultManager] createDirectoryAtURL: otherDirectory
							 withIntermediateDirectories: YES
											  attributes: nil
												   error: NULL];

	MADArrayCachingDirectoryDouble *wrote = [[MADArrayCachingDirectoryDouble alloc] init];
	wrote.directory = otherDirectory;
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	table.cacheDelegate = wrote;
	NSDictionary *plist = [table copyPlist];
	XCTAssertEqualObjects(plist[@"urlFastCache"], @"7.maddb");

	NSURL *live = [self.tempDirectory URLByAppendingPathComponent:@"7.maddb" isDirectory:NO];
	sqlite3 *handle = NULL;
	XCTAssertEqual(sqlite3_open(live.path.UTF8String, &handle), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(handle, "CREATE TABLE t (c INTEGER);", NULL, NULL, NULL), SQLITE_OK);
	sqlite3_close(handle);

	MADArrayCachingDirectoryDouble *reading = [[MADArrayCachingDirectoryDouble alloc] init];
	reading.directory = self.tempDirectory;
	MADDataTableFast *reloaded = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	reloaded.cacheDelegate = reading;
	NSError *error = nil;
	XCTAssertTrue([reloaded loadWithPlist: plist error: &error], @"load failed: %@", error);

	NSURL *resolved = [reloaded valueForKey: @"urlFastCache"];
	NSURL *expected = [self.tempDirectory URLByAppendingPathComponent:@"7.maddb" isDirectory:NO];
	XCTAssertEqualObjects(resolved.path, expected.path,
						  @"the file name was not resolved against the cache directory in use");
}

- (void)testLoadWithPlistAllowsEmptyRowFileForZeroRowLegacyCache {
	NSURL *live = [self.tempDirectory URLByAppendingPathComponent:@"7.maddb" isDirectory:NO];
	XCTAssertTrue([[NSFileManager defaultManager] createFileAtPath:live.path contents:[NSData data] attributes:nil]);
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = self.tempDirectory;
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	table.cacheDelegate = delegate;
	NSDictionary *plist = [table copyPlist];
	XCTAssertEqualObjects(plist[@"urlFastCache"], @"7.maddb");
	MADDataTableFast *reloaded = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	reloaded.cacheDelegate = delegate;
	NSError *error = nil;
	XCTAssertTrue([reloaded loadWithPlist:plist error:&error], @"load failed: %@", error);
	XCTAssertEqual(reloaded.numberOfRows, (NSUInteger)0);
}

- (void)testDriverFillsAWritePortWithNoDataTableBehindIt {
	[self createPeopleTable];
	MADDatabaseSqlite3 *database = [self makeOpenDatabase];

	MADWritePortRecorder *table = [[MADWritePortRecorder alloc] init];
	NSError *error = nil;
	BOOL success = [database executeSQL:@"SELECT name, age FROM people ORDER BY rowid"
							  fieldKeys:@[@"name", @"age"]
						   onConnection:nil
						intoResultTable:table
						 transactionSet:NO
						 returnsResults:YES
						 binaryBindings:nil
							  withError:&error];

	XCTAssertTrue(success, @"the driver refused a bare write port: %@", error);

	// The five-call port, in the one order the drivers promise it in.
	XCTAssertEqualObjects(table.callLog, (@[@"removeAllObjects",
										   @"addColumn:", @"addColumn:",
										   @"beginBulkInsert",
										   @"addRowWithDataForFieldKeys:", @"addRowWithDataForFieldKeys:",
										   @"endBulkInsert"]));
	XCTAssertEqual(table.beginBulkInsertCount, (NSUInteger)1);
	XCTAssertEqual(table.endBulkInsertCount, (NSUInteger)1);

	XCTAssertEqualObjects(table.columnKeys, (@[@"name", @"age"]));
	XCTAssertEqual(table.rows.count, (NSUInteger)2);
	XCTAssertEqualObjects(table.rows[0][@"name"], @"alice");
	XCTAssertEqualObjects(table.rows[0][@"age"], @30);
	XCTAssertEqualObjects(table.rows[1][@"name"], @"bob");
	XCTAssertEqualObjects(table.rows[1][@"age"], @25);

	// Nothing on this path could have reached for a cache file.
	NSString *tempPath = self.tempDirectory.path;
	XCTAssertNotNil(tempPath);
	NSArray <NSString *> *contents = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:tempPath
																					   error:NULL];
	for (NSString *name in contents) {
		XCTAssertFalse([name.pathExtension isEqualToString:@"maddb"],
					   @"a .maddb cache file appeared: %@", name);
	}
}

- (void)testDriverZeroRowSelectCreatesTheResultTable {
	[self createPeopleTable];
	MADDatabaseSqlite3 *database = [self makeOpenDatabase];

	MADWritePortRecorder *recorder = [[MADWritePortRecorder alloc] init];
	NSError *error = nil;
	BOOL success = [database executeSQL:@"SELECT name, age FROM people WHERE age < 0"
							  fieldKeys:@[@"name", @"age"]
						   onConnection:nil
						intoResultTable:recorder
						 transactionSet:NO
						 returnsResults:YES
						 binaryBindings:nil
							  withError:&error];
	XCTAssertTrue(success, @"zero-row select failed: %@", error);
	XCTAssertEqual(recorder.beginBulkInsertCount, (NSUInteger)1);
	XCTAssertEqual(recorder.endBulkInsertCount, (NSUInteger)1);
	XCTAssertEqualObjects(recorder.callLog, (@[@"removeAllObjects",
											   @"addColumn:", @"addColumn:",
											   @"beginBulkInsert", @"endBulkInsert"]));
	XCTAssertEqualObjects(recorder.columnKeys, (@[@"name", @"age"]));
	XCTAssertEqual(recorder.rows.count, (NSUInteger)0);

	MADArrayCachingDirectoryDouble *cacheDouble = [[MADArrayCachingDirectoryDouble alloc] init];
	cacheDouble.directory = self.tempDirectory;
	MADDataTableFast *fastTable = [[MADDataTableFast alloc] initWithId:99 fromCache:YES];
	fastTable.cacheDelegate = cacheDouble;
	NSArray<NSString *> *keys = @[@"name", @"age"];
	error = nil;
	XCTAssertNoThrow((success = [database executeSQL:@"SELECT name, age FROM people WHERE age < 0"
										   fieldKeys:keys
										onConnection:nil
									 intoResultTable:fastTable
									  transactionSet:NO
									  returnsResults:YES
									  binaryBindings:nil
										   withError:&error]));
	XCTAssertTrue(success, @"zero-row select into MADDataTableFast failed: %@", error);
	XCTAssertEqual([fastTable count], (NSUInteger)0);
	XCTAssertEqual(fastTable.columnKeys.count, (NSUInteger)2);
	MADDataColumn *nameColumn = fastTable.columns[fastTable.columnKeys[0]];
	MADDataColumn *ageColumn = fastTable.columns[fastTable.columnKeys[1]];
	XCTAssertEqualObjects(nameColumn.fieldName, @"name");
	XCTAssertEqualObjects(ageColumn.fieldName, @"age");
	XCTAssertEqual(nameColumn.type, MADDataTypeString);
	XCTAssertEqual(ageColumn.type, MADDataTypeInteger);

	NSURL *rowFile = [self.tempDirectory URLByAppendingPathComponent:@"99.maddb"];
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:rowFile.path],
				  @"the zero-row select left no .maddb table");

	NSURL *plistURL = [self.tempDirectory URLByAppendingPathComponent:[fastTable newFilenameMDCache]];
	XCTAssertTrue([fastTable cacheWithUrl:plistURL error:&error], @"cache write failed: %@", error);
	MADDataTableFast *reloaded = [[MADDataTableFast alloc] initWithId:99 fromCache:YES];
	reloaded.cacheDelegate = cacheDouble;
	XCTAssertTrue([reloaded loadFromCacheWithUrl:plistURL error:&error], @"cache read failed: %@", error);
	XCTAssertEqual([reloaded count], (NSUInteger)0);
	XCTAssertEqual(reloaded.columnKeys.count, (NSUInteger)2);
	XCTAssertEqualObjects(reloaded.columns[reloaded.columnKeys[0]].fieldName, @"name");
	XCTAssertEqualObjects(reloaded.columns[reloaded.columnKeys[1]].fieldName, @"age");
}

- (void)testTypedColumnWithNullFirstValueKeepsItsDeclaredType {
	sqlite3 *db = NULL;
	XCTAssertEqual(sqlite3_open(self.databaseURL.path.UTF8String, &db), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE typed (t INTEGER); INSERT INTO typed (t) VALUES (NULL);",
								NULL, NULL, NULL), SQLITE_OK);
	sqlite3_close(db);

	MADDatabaseSqlite3 *database = [self makeOpenDatabase];
	MADWritePortRecorder *recorder = [[MADWritePortRecorder alloc] init];
	NSError *error = nil;
	BOOL success = [database executeSQL:@"SELECT t FROM typed"
							  fieldKeys:@[@"t"]
						   onConnection:nil
						intoResultTable:recorder
						 transactionSet:NO
						 returnsResults:YES
						 binaryBindings:nil
							  withError:&error];
	XCTAssertTrue(success, @"%@", error);
	XCTAssertEqual(recorder.rows.count, (NSUInteger)1);
	XCTAssertEqual(recorder.columns[@"t"].type, MADDataTypeInteger,
				   @"a NULL first value must not erase the declared INTEGER");
}

- (void)testUntypedExpressionUsesTheRuntimeTypeAndTheEmptyFallback {
	MADDatabaseSqlite3 *database = [self makeOpenDatabase];

	MADWritePortRecorder *withRow = [[MADWritePortRecorder alloc] init];
	NSError *error = nil;
	BOOL success = [database executeSQL:@"SELECT 1 + 1 AS total"
							  fieldKeys:@[@"total"]
						   onConnection:nil
						intoResultTable:withRow
						 transactionSet:NO
						 returnsResults:YES
						 binaryBindings:nil
							  withError:&error];
	XCTAssertTrue(success, @"%@", error);
	XCTAssertEqual(withRow.rows.count, (NSUInteger)1);
	XCTAssertEqual(withRow.columns[@"total"].type, MADDataTypeInteger,
				   @"an expression with a row keeps its runtime affinity");

	MADWritePortRecorder *empty = [[MADWritePortRecorder alloc] init];
	error = nil;
	success = [database executeSQL:@"SELECT 1 + 1 AS total WHERE 0"
						 fieldKeys:@[@"total"]
					  onConnection:nil
				   intoResultTable:empty
					transactionSet:NO
					returnsResults:YES
					binaryBindings:nil
						 withError:&error];
	XCTAssertTrue(success, @"%@", error);
	XCTAssertEqual(empty.rows.count, (NSUInteger)0);
	XCTAssertEqual(empty.beginBulkInsertCount, (NSUInteger)1);
	XCTAssertEqual(empty.endBulkInsertCount, (NSUInteger)1);
	XCTAssertEqual(empty.columns[@"total"].type, MADDataTypeString,
				   @"an empty untyped expression falls back to String");
}

- (void)testProjectionMismatchLeavesTheDestinationUntouched {
	[self createPeopleTable];
	MADDatabaseSqlite3 *database = [self makeOpenDatabase];

	MADWritePortRecorder *recorder = [[MADWritePortRecorder alloc] init];
	MADDataColumn *kept = [[MADDataColumn alloc] initWithIdentifier:@"kept"];
	kept.fieldName = @"kept";
	kept.type = MADDataTypeInteger;
	recorder.columnKeys = [@[@"kept"] mutableCopy];
	recorder.columns = [@{@"kept": kept} mutableCopy];
	recorder.rows = [@[@{@"kept": @1}] mutableCopy];

	NSError *error = nil;
	BOOL success = [database executeSQL:@"SELECT name, age FROM people"
							  fieldKeys:@[@"name"]
						   onConnection:nil
						intoResultTable:recorder
						 transactionSet:NO
						 returnsResults:YES
						 binaryBindings:nil
							  withError:&error];
	XCTAssertFalse(success, @"a mismatched projection must be refused");
	XCTAssertNotNil(error);
	XCTAssertEqual(error.code, 4785);
	XCTAssertEqualObjects(recorder.callLog, @[], @"the destination was touched before validation");
	XCTAssertEqualObjects(recorder.columnKeys, (@[@"kept"]));
	XCTAssertEqual(recorder.rows.count, (NSUInteger)1);
	XCTAssertEqualObjects(recorder.rows[0][@"kept"], @1);
}

- (void)testRepeatRefreshFromNonemptyToEmptyReplacesTheRowsAndColumns {
	[self createPeopleTable];
	MADDatabaseSqlite3 *database = [self makeOpenDatabase];
	MADArrayCachingDirectoryDouble *cacheDouble = [[MADArrayCachingDirectoryDouble alloc] init];
	cacheDouble.directory = self.tempDirectory;
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:42 fromCache:YES];
	table.cacheDelegate = cacheDouble;

	NSError *error = nil;
	BOOL success = [database executeSQL:@"SELECT name, age FROM people ORDER BY rowid"
							  fieldKeys:@[@"name", @"age"]
						   onConnection:nil
						intoResultTable:table
						 transactionSet:NO
						 returnsResults:YES
						 binaryBindings:nil
							  withError:&error];
	XCTAssertTrue(success, @"%@", error);
	XCTAssertEqual([table count], (NSUInteger)2);
	XCTAssertEqual(table.columnKeys.count, (NSUInteger)2);
	NSURL *plistURL = [self.tempDirectory URLByAppendingPathComponent:[table newFilenameMDCache]];
	XCTAssertTrue([table cacheWithUrl:plistURL error:&error], @"%@", error);

	// Delete the source rows and narrow the projection; neither the old rows nor
	// the old age column may survive.
	sqlite3 *db = NULL;
	XCTAssertEqual(sqlite3_open(self.databaseURL.path.UTF8String, &db), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(db, "DELETE FROM people;", NULL, NULL, NULL), SQLITE_OK);
	sqlite3_close(db);

	error = nil;
	success = [database executeSQL:@"SELECT name FROM people"
						 fieldKeys:@[@"name"]
					  onConnection:nil
				   intoResultTable:table
					transactionSet:NO
					returnsResults:YES
					binaryBindings:nil
						 withError:&error];
	XCTAssertTrue(success, @"%@", error);
	XCTAssertEqual([table count], (NSUInteger)0);
	XCTAssertEqual(table.columnKeys.count, (NSUInteger)1);
	XCTAssertEqualObjects(table.columns[table.columnKeys[0]].fieldName, @"name");
	XCTAssertEqual(table.columns[table.columnKeys[0]].type, MADDataTypeString);

	XCTAssertTrue([table cacheWithUrl:plistURL error:&error], @"%@", error);
	MADDataTableFast *reloaded = [[MADDataTableFast alloc] initWithId:42 fromCache:YES];
	reloaded.cacheDelegate = cacheDouble;
	XCTAssertTrue([reloaded loadFromCacheWithUrl:plistURL error:&error], @"%@", error);
	XCTAssertEqual([reloaded count], (NSUInteger)0);
	XCTAssertEqual(reloaded.columnKeys.count, (NSUInteger)1);
	XCTAssertEqualObjects(reloaded.columns[reloaded.columnKeys[0]].fieldName, @"name");
}

- (void)testCurrentProjectionDeclaredTypeBeatsTheCachedType {
	sqlite3 *db = NULL;
	XCTAssertEqual(sqlite3_open(self.databaseURL.path.UTF8String, &db), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE old (x INTEGER); INSERT INTO old (x) VALUES (1);",
								NULL, NULL, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(db, "CREATE TABLE new (x TEXT);", NULL, NULL, NULL), SQLITE_OK);
	sqlite3_close(db);

	MADDatabaseSqlite3 *database = [self makeOpenDatabase];
	MADArrayCachingDirectoryDouble *cacheDouble = [[MADArrayCachingDirectoryDouble alloc] init];
	cacheDouble.directory = self.tempDirectory;
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:77 fromCache:YES];
	table.cacheDelegate = cacheDouble;

	NSError *error = nil;
	BOOL success = [database executeSQL:@"SELECT x FROM old"
							  fieldKeys:@[@"x"]
						   onConnection:nil
						intoResultTable:table
						 transactionSet:NO
						 returnsResults:YES
						 binaryBindings:nil
							  withError:&error];
	XCTAssertTrue(success, @"%@", error);
	XCTAssertEqual(table.columns[table.columnKeys[0]].type, MADDataTypeInteger);

	// The projection reuses the output key for a different declared type and
	// returns no rows; the old cached INTEGER must not win.
	success = [database executeSQL:@"SELECT x FROM new WHERE 0"
						 fieldKeys:@[@"x"]
					  onConnection:nil
				   intoResultTable:table
					transactionSet:NO
					returnsResults:YES
					binaryBindings:nil
						 withError:&error];
	XCTAssertTrue(success, @"%@", error);
	XCTAssertEqual([table count], (NSUInteger)0);
	XCTAssertEqual(table.columns[table.columnKeys[0]].type, MADDataTypeString,
				   @"the current projection's TEXT must beat the cached INTEGER");
}

- (void)testPrepareAndStepErrorsAreDistinguishedFromSQLiteDone {
	MADDatabaseSqlite3 *database = [self makeOpenDatabase];

	MADWritePortRecorder *prepareFailure = [[MADWritePortRecorder alloc] init];
	NSError *error = nil;
	BOOL success = [database executeSQL:@"SELECT * FROM no_such_table"
							  fieldKeys:@[@"x"]
						   onConnection:nil
						intoResultTable:prepareFailure
						 transactionSet:NO
						 returnsResults:YES
						 binaryBindings:nil
							  withError:&error];
	XCTAssertFalse(success);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(prepareFailure.callLog, @[]);

	MADWritePortRecorder *stepFailure = [[MADWritePortRecorder alloc] init];
	error = nil;
	success = [database executeSQL:@"SELECT abs(-9223372036854775808) AS x"
						 fieldKeys:@[@"x"]
					  onConnection:nil
				   intoResultTable:stepFailure
					transactionSet:NO
					returnsResults:YES
					binaryBindings:nil
						 withError:&error];
	XCTAssertFalse(success, @"a step error must not look like SQLITE_DONE");
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(stepFailure.callLog, @[],
						  @"a step error before the first row leaves the destination untouched");
}

#pragma mark - Checkpoint

// The document save path folds a store's WAL before archiving so a reader that
// extracts only the main file sees everything.  This pins the helper that does the
// folding: a WAL-mode database with a committed write has a non-empty -wal side file,
// and the checkpoint resets it while the writer's own connection stays open.
- (void)testCheckpointStoreAtURLFoldsTheWal {

	sqlite3 *database = NULL;
	XCTAssertEqual(sqlite3_open_v2(self.databaseURL.fileSystemRepresentation, &database,
								   SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(database, "PRAGMA journal_mode=WAL;", NULL, NULL, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(database, "CREATE TABLE t (x INTEGER);", NULL, NULL, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(database, "INSERT INTO t VALUES (1);", NULL, NULL, NULL), SQLITE_OK);

	NSString *databasePath = self.databaseURL.path;
	XCTAssertNotNil(databasePath);
	NSURL *walURL = [NSURL fileURLWithPath:[databasePath stringByAppendingString:@"-wal"]];
	NSString *walPath = walURL.path;
	XCTAssertNotNil(walPath);
	unsigned long long before = [[[NSFileManager defaultManager] attributesOfItemAtPath:walPath
																			   error:NULL][NSFileSize] unsignedLongLongValue];
	XCTAssertGreaterThan(before, 0ULL, @"the write sits in the WAL before the checkpoint");

	BOOL checkpointed = [MADDatabaseSqlite3 checkpointStoreAtURL: self.databaseURL];
	XCTAssertTrue(checkpointed, @"the checkpoint completes while the writer is still open");

	unsigned long long after = [[[NSFileManager defaultManager] attributesOfItemAtPath:walPath
																			  error:NULL][NSFileSize] unsignedLongLongValue];
	XCTAssertEqual(after, 0ULL, @"TRUNCATE resets the WAL to zero bytes");

	sqlite3_close(database);
}

- (void)testConnectWithConnectionToMissingFileDoesNotCreateZeroByteFile {
	NSURL *missingURL = [self.tempDirectory URLByAppendingPathComponent:@"missing_source.sqlite3"];
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:missingURL];
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	database.databaseConnection = connection;

	NSError *error = nil;
	id handle = [database connectWithConnection:connection credentals:nil connectionError:&error];
	XCTAssertNil(handle);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorFileNotFound);
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:missingURL.path],
				   @"connectWithConnection must never create a 0-byte file at a missing source path");
}

- (void)testConnectWithConnectionRemovesPreExistingZeroByteArtifact {
	NSURL *zeroURL = [self.tempDirectory URLByAppendingPathComponent:@"zero_artifact.sqlite3"];
	[[NSData data] writeToURL:zeroURL atomically:YES];
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:zeroURL.path]);

	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:zeroURL];
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	database.databaseConnection = connection;

	NSError *error = nil;
	id handle = [database connectWithConnection:connection credentals:nil connectionError:&error];
	XCTAssertNil(handle);
	XCTAssertNotNil(error);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorFileNotFound);
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:zeroURL.path],
				   @"a 0-byte artifact at the source path is removed and treated as missing");
}


- (void)testExecuteSQLPropagatesBindFailureWithoutRunningTheStatement {
	MADDatabaseSqlite3 *database = [self makeOpenDatabase];
	sqlite3 *handle = (sqlite3 *)database.databaseHandle;
	XCTAssertEqual(sqlite3_exec(handle, "CREATE TABLE people (id INTEGER);", NULL, NULL, NULL), SQLITE_OK);
	MADWritePortRecorder *recorder = [[MADWritePortRecorder alloc] init];
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger
																		   fieldIndex:8
																				value:@1];
	NSError *error = nil;
	BOOL success = [database executeSQL:@"INSERT INTO people (id) VALUES (?)"
							  fieldKeys:@[]
						   onConnection:nil
						intoResultTable:recorder
						 transactionSet:NO
						 returnsResults:NO
						binaryBindings:@[binding]
							  withError:&error];
	XCTAssertFalse(success, @"a bind failure must fail the statement");
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorExecuteFailed);
	XCTAssertGreaterThan(error.localizedFailureReason.length, 0u);
	sqlite3_stmt *countStatement = NULL;
	XCTAssertEqual(sqlite3_prepare_v2(handle, "SELECT COUNT(*) FROM people;", -1, &countStatement, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_step(countStatement), SQLITE_ROW);
	XCTAssertEqual(sqlite3_column_int(countStatement, 0), 0);
	sqlite3_finalize(countStatement);

	// An invalid Decimal parameter fails before the statement runs and carries the
	// binding failure; it is not bound as SQL NULL.
	MADDatabaseDataBinding *badDecimal = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																			   fieldIndex:0
																					value:@"not-a-number"];
	error = nil;
	success = [database executeSQL:@"INSERT INTO people (id) VALUES (?)"
						  fieldKeys:@[]
					   onConnection:nil
					intoResultTable:recorder
					 transactionSet:NO
					 returnsResults:NO
					binaryBindings:@[badDecimal]
						  withError:&error];
	XCTAssertFalse(success);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorValueUnrepresentable);
	NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
	XCTAssertEqualObjects(underlying.domain, MADDatabaseDataBindingErrorDomain);
	XCTAssertEqual(underlying.code, MADDatabaseDataBindingErrorInvalidDecimal);
	XCTAssertEqual(sqlite3_prepare_v2(handle, "SELECT COUNT(*) FROM people;", -1, &countStatement, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_step(countStatement), SQLITE_ROW);
	XCTAssertEqual(sqlite3_column_int(countStatement, 0), 0);
	sqlite3_finalize(countStatement);
}

- (void)testExecuteSQLMaterializesExactDecimalSourceAndRejectsMalformedDecimal {
	sqlite3 *ddl = NULL;
	XCTAssertEqual(sqlite3_open(self.databaseURL.path.UTF8String, &ddl), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(ddl,
		"CREATE TABLE source_decimal (id INTEGER, amount TEXT MAD_DECIMAL);"
		"INSERT INTO source_decimal VALUES "
		"(1, '1158.38'), (2, '-0.005'), "
		"(3, '12345678901234567890123456789012345678'), "
		"(4, NULL), "
		"(5, '0.00000000000000000000000000000000000001');"
		"CREATE TABLE source_invalid (id INTEGER, amount TEXT MAD_DECIMAL);"
		"INSERT INTO source_invalid VALUES (1, 'not-a-number');"
		"CREATE TABLE source_empty (id INTEGER, amount TEXT MAD_DECIMAL);"
		"INSERT INTO source_empty VALUES (1, '');",
		NULL, NULL, NULL), SQLITE_OK);
	sqlite3_close(ddl);

	MADDatabaseSqlite3 *database = [self makeOpenDatabase];
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:200 cacheDirectory:self.tempDirectory];
	NSError *error = nil;
	BOOL success = [database executeSQL:@"SELECT id, amount FROM source_decimal ORDER BY id"
							  fieldKeys:@[@"id", @"amount"]
						   onConnection:nil
						intoResultTable:table
							  withError:&error];
	XCTAssertTrue(success, @"exact decimal materialization failed: %@", error);
	XCTAssertNil(error);
	XCTAssertEqual(table.numberOfRows, (NSUInteger)5);
	MADDataColumn *amountColumn = table.columns[table.columnKeys[1]];
	XCTAssertEqual(amountColumn.type, MADDataTypeDecimal);
	NSArray<NSNumber *> *rowIndexes = @[@0, @1, @2, @4];
	NSArray<NSString *> *expected = @[
		@"1158.38", @"-0.005", @"12345678901234567890123456789012345678",
		@"0.00000000000000000000000000000000000001",
	];
	for (NSUInteger i = 0; i < expected.count; i++) {
		NSUInteger rowIndex = rowIndexes[i].unsignedIntegerValue;
		id value = [table objectAtRow:rowIndex column:1];
		XCTAssertTrue([value isKindOfClass:[NSDecimalNumber class]], @"row %lu: %@", (unsigned long)rowIndex, value);
		XCTAssertEqualObjects(MADDecimalCanonicalString([(NSDecimalNumber *)value stringValue]), expected[i]);
	}
	XCTAssertEqualObjects([table objectAtRow:3 column:1], [NSNull null], @"source NULL stays NULL");

	MADDataTableFast *invalidTable = [[MADDataTableFast alloc] initWithId:201 cacheDirectory:self.tempDirectory];
	error = nil;
	success = [database executeSQL:@"SELECT id, amount FROM source_invalid"
						  fieldKeys:@[@"id", @"amount"]
					   onConnection:nil
					intoResultTable:invalidTable
						  withError:&error];
	XCTAssertFalse(success, @"malformed decimal source row must fail materialization");
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorValueUnrepresentable);
	XCTAssertEqual(invalidTable.numberOfRows, (NSUInteger)0);
	NSError *rowError = error.userInfo[NSUnderlyingErrorKey];
	XCTAssertEqualObjects(rowError.domain, MADDatabaseSqlite3ErrorDomain);
	NSError *bindingError = rowError.userInfo[NSUnderlyingErrorKey];
	XCTAssertEqualObjects(bindingError.domain, MADDatabaseDataBindingErrorDomain);
	XCTAssertEqual(bindingError.code, MADDatabaseDataBindingErrorInvalidDecimal);
	XCTAssertFalse([bindingError.localizedFailureReason containsString:@"not-a-number"],
				   @"the diagnostic does not include the rejected value");

	MADDataTableFast *emptyTable = [[MADDataTableFast alloc] initWithId:202 cacheDirectory:self.tempDirectory];
	error = nil;
	success = [database executeSQL:@"SELECT id, amount FROM source_empty"
						  fieldKeys:@[@"id", @"amount"]
					   onConnection:nil
					intoResultTable:emptyTable
						  withError:&error];
	XCTAssertFalse(success, @"empty text in a Decimal source column is an explicit failure");
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorValueUnrepresentable);
	NSError *emptyRowError = error.userInfo[NSUnderlyingErrorKey];
	NSError *emptyBindingError = emptyRowError.userInfo[NSUnderlyingErrorKey];
	XCTAssertEqualObjects(emptyBindingError.domain, MADDatabaseDataBindingErrorDomain);
	XCTAssertEqual(emptyBindingError.code, MADDatabaseDataBindingErrorEmptyDecimal);
	XCTAssertEqual(emptyTable.numberOfRows, (NSUInteger)0);
}

// Characterization of the legacy SQLite NUMERIC declared-type mapping: NUMERIC
// and DECIMAL(...,scale) map to MADDataTypeNumber, which the cache binder limits
// to MADDataTypeDouble and binds with sqlite3_bind_double.  This pins the
// current behavior for migration planning; changing the mapping or the cache
// column type requires migrating existing documents, snapshots and caches.
- (void)testSQLiteNumericDeclaredTypeLegacyMappingIsCharacterizedForMigration {
	sqlite3 *ddl = NULL;
	XCTAssertEqual(sqlite3_open(self.databaseURL.path.UTF8String, &ddl), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(ddl,
		"CREATE TABLE legacy_numeric (id INTEGER, amount NUMERIC(14,2));"
		"INSERT INTO legacy_numeric VALUES "
		"(1, 40.00), (2, -40.10), (3, 9007199254740993), "
		"(4, 12345678901234567890123456789012345678), "
		"(5, 'abc'), (6, ''), (7, NULL);",
		NULL, NULL, NULL), SQLITE_OK);
	sqlite3_close(ddl);

	MADDatabaseSqlite3 *database = [self makeOpenDatabase];
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:203 cacheDirectory:self.tempDirectory];
	NSError *error = nil;
	BOOL success = [database executeSQL:@"SELECT id, amount FROM legacy_numeric ORDER BY id"
							  fieldKeys:@[@"id", @"amount"]
						   onConnection:nil
						intoResultTable:table
							  withError:&error];
	XCTAssertTrue(success, @"legacy NUMERIC materialization failed: %@", error);
	MADDataColumn *amountColumn = table.columns[table.columnKeys[1]];
	XCTAssertEqual(amountColumn.type, MADDataTypeNumber);
	XCTAssertEqual(amountColumn.dataPercision, 2);
	XCTAssertEqual(table.numberOfRows, (NSUInteger)7);

	XCTAssertEqualObjects([table objectAtRow:0 column:1], @40, @"whole-number NUMERIC(14,2) stored as INTEGER 40");
	NSNumber *negative = [table objectAtRow:1 column:1];
	XCTAssertTrue([negative isKindOfClass:[NSNumber class]]);
	XCTAssertEqualWithAccuracy(negative.doubleValue, -40.1, 1e-12);
	XCTAssertEqualObjects([table objectAtRow:2 column:1], @(9007199254740992LL),
						  @"an integer above 2^53 loses precision through double binding");
	NSNumber *large = [table objectAtRow:3 column:1];
	XCTAssertTrue([large isKindOfClass:[NSNumber class]]);
	NSString *largeSpelling = [NSString stringWithFormat:@"%.17g", large.doubleValue];
	XCTAssertEqualObjects(largeSpelling, @"1.2345678901234568e+37",
						  @"the 38-digit decimal was stored by SQLite as REAL and stays approximate");
	XCTAssertEqualObjects([table objectAtRow:4 column:1], @0,
						  @"malformed text in a NUMERIC column is coerced to zero");
	XCTAssertEqualObjects([table objectAtRow:5 column:1], @0,
						  @"empty text in a NUMERIC column is coerced to zero, not NULL");
	XCTAssertEqualObjects([table objectAtRow:6 column:1], [NSNull null],
						  @"a genuine NULL stays NULL");
}

- (void)testDecimalCompareScalarIsExactNullSafeAndRejectsMalformedText {
	MADDatabaseSqlite3 *database = [self makeOpenDatabase];
	sqlite3 *handle = (sqlite3 *)[database databaseHandle];
	XCTAssertTrue(handle != NULL);
	XCTAssertEqual(sqlite3_exec(handle,
		"CREATE TABLE decimal_compare (id INTEGER, a TEXT, b TEXT);"
		"INSERT INTO decimal_compare VALUES "
		"(1, '40.00', '40'), (2, '2', '10'), (3, '-10', '2'), "
		"(4, '0.1', '0.10'), (5, '-0.00', '0'), "
		"(6, '12345678901234567890123456789012345678', '12345678901234567890123456789012345677'), "
		"(7, NULL, '1');",
		NULL, NULL, NULL), SQLITE_OK);

	sqlite3_stmt *statement = NULL;
	XCTAssertEqual(sqlite3_prepare_v2(handle,
		"SELECT id, mad_decimal_compare(a, b) FROM decimal_compare ORDER BY id", -1, &statement, NULL), SQLITE_OK);
	NSArray<NSNumber *> *expected = @[@0, @(-1), @(-1), @0, @0, @1];
	for (NSUInteger i = 0; i < expected.count; i++) {
		XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);
		XCTAssertEqualObjects(@(sqlite3_column_int(statement, 1)), expected[i], @"row %lu", (unsigned long)i);
	}
	XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);
	XCTAssertEqual(sqlite3_column_type(statement, 1), SQLITE_NULL, @"NULL operand yields NULL");
	XCTAssertEqual(sqlite3_step(statement), SQLITE_DONE);
	sqlite3_finalize(statement);

	for (NSString *malformed in @[@"not-a-number", @""]) {
		XCTAssertEqual(sqlite3_prepare_v2(handle, "SELECT mad_decimal_compare(?, '1')", -1, &statement, NULL), SQLITE_OK);
		sqlite3_bind_text(statement, 1, malformed.UTF8String, -1, SQLITE_TRANSIENT);
		XCTAssertEqual(sqlite3_step(statement), SQLITE_ERROR, @"malformed decimal '%@' is refused", malformed);
		XCTAssertTrue([@(sqlite3_errmsg(handle)) containsString:@"exact decimal"],
					  @"the error describes the decimal failure: %@", @(sqlite3_errmsg(handle)));
		sqlite3_finalize(statement);
	}

	XCTAssertEqual(sqlite3_prepare_v2(handle, "SELECT mad_decimal_compare(40, 40.0)", -1, &statement, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);
	XCTAssertEqual(sqlite3_column_int(statement, 0), 0, @"integer and real operands compare numerically");
	sqlite3_finalize(statement);
}

#pragma mark - Bound parameters

- (void)testExecuteSQLWithParametersBindsExactValues {
	MADDatabaseSqlite3 *database = [self makeOpenDatabase];
	MADWritePortRecorder *recorder = [[MADWritePortRecorder alloc] init];
	NSArray<NSString *> *keys = @[@"i", @"d", @"t", @"b", @"n", @"day", @"at", @"ts", @"tz"];
	NSString *text = @"O'Brien \\ Ünïcode 日本語";
	NSArray<MADDatabaseParameter *> *parameters = @[
		[MADDatabaseParameter integerParameterWithValue: LLONG_MIN],
		[MADDatabaseParameter decimalParameterWithValue: @"12345678901234.123456789012345678"
											  precision: 38 scale: 18],
		[MADDatabaseParameter textParameterWithValue: text],
		[MADDatabaseParameter booleanParameterWithValue: YES],
		[MADDatabaseParameter nullParameterWithKind: MADDatabaseParameterKindText precision: 0 scale: 0],
		[MADDatabaseParameter dateParameterWithValue: @"2026-02-28"],
		[MADDatabaseParameter timeParameterWithValue: @"23:59:59.125"],
		[MADDatabaseParameter timestampParameterWithValue: @"2026-02-28T23:59:59.125"],
		[MADDatabaseParameter timestamptzParameterWithValue: @"2026-02-28T23:59:59+05:30"],
	];
	NSError *error = nil;
	BOOL ok = [database executeSQL: @"SELECT ? AS i, ? AS d, ? AS t, ? AS b, ? AS n, ? AS day, ? AS at, ? AS ts, ? AS tz"
					withParameters: parameters
						 fieldKeys: keys
					  onConnection: nil
				   intoResultTable: recorder
						 withError: &error];
	XCTAssertTrue(ok, @"parameterized select failed: %@", error);
	XCTAssertNil(error);
	XCTAssertEqual(recorder.rows.count, (NSUInteger)1);
	NSDictionary *row = recorder.rows[0];
	XCTAssertEqualObjects(row[@"i"], @(LLONG_MIN));
	XCTAssertEqualObjects(row[@"d"], @"12345678901234.123456789012345678");
	XCTAssertEqualObjects(row[@"t"], text);
	XCTAssertEqualObjects(row[@"b"], @1);
	XCTAssertEqualObjects(row[@"n"], [NSNull null]);
	XCTAssertEqualObjects(row[@"day"], @"2026-02-28");
	XCTAssertEqualObjects(row[@"at"], @"23:59:59.125");
	XCTAssertEqualObjects(row[@"ts"], @"2026-02-28T23:59:59.125");
	XCTAssertEqualObjects(row[@"tz"], @"2026-02-28T23:59:59+05:30");
}

- (void)testExecuteSQLWithParametersFiltersRepeatedAndRejectsBadBindings {
	MADDatabaseSqlite3 *database = [self makeOpenDatabase];
	sqlite3 *ddl = NULL;
	XCTAssertEqual(sqlite3_open(self.databaseURL.path.UTF8String, &ddl), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(ddl,
		"CREATE TABLE items(id INTEGER, label TEXT);"
		"INSERT INTO items VALUES (1,'a'),(2,'b'),(3,'c');", NULL, NULL, NULL), SQLITE_OK);
	sqlite3_close(ddl);

	MADWritePortRecorder *recorder = [[MADWritePortRecorder alloc] init];
	NSArray<MADDatabaseParameter *> *filterParameters = @[
		[MADDatabaseParameter integerParameterWithValue: 1],
		[MADDatabaseParameter integerParameterWithValue: 3],
		[MADDatabaseParameter textParameterWithValue: @"b"],
	];
	NSError *error = nil;
	BOOL ok = [database executeSQL: @"SELECT id FROM items WHERE id >= ? AND id < ? AND label <> ? ORDER BY id ASC"
					withParameters: filterParameters
						 fieldKeys: @[@"id"]
					  onConnection: nil
				   intoResultTable: recorder
						 withError: &error];
	XCTAssertTrue(ok, @"%@", error);
	XCTAssertEqual(recorder.rows.count, (NSUInteger)1);
	XCTAssertEqualObjects(recorder.rows[0][@"id"], @1);

	MADWritePortRecorder *mismatch = [[MADWritePortRecorder alloc] init];
	NSArray<MADDatabaseParameter *> *one = @[[MADDatabaseParameter integerParameterWithValue: 987654]];
	error = nil;
	BOOL mismatchOK = [database executeSQL: @"SELECT ? AS one, ? AS two"
							withParameters: one
								 fieldKeys: @[@"one", @"two"]
							  onConnection: nil
						   intoResultTable: mismatch
								 withError: &error];
	XCTAssertFalse(mismatchOK);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertFalse([error.localizedFailureReason containsString: @"987654"]);

	MADWritePortRecorder *nul = [[MADWritePortRecorder alloc] init];
	NSArray<MADDatabaseParameter *> *nulParam = @[[MADDatabaseParameter textParameterWithValue: @"SECRETNUL\0tail"]];
	error = nil;
	BOOL nulOK = [database executeSQL: @"SELECT ? AS v"
					   withParameters: nulParam
							fieldKeys: @[@"v"]
						 onConnection: nil
					  intoResultTable: nul
							withError: &error];
	XCTAssertFalse(nulOK);
	XCTAssertNotNil(error);
	XCTAssertFalse([error.localizedDescription containsString: @"SECRETNUL"]);

	MADWritePortRecorder *invalid = [[MADWritePortRecorder alloc] init];
	unichar lone = 0xD800;
	NSString *badText = [NSString stringWithCharacters: &lone length: 1];
	NSArray<MADDatabaseParameter *> *badParams = @[[MADDatabaseParameter textParameterWithValue: badText]];
	error = nil;
	BOOL invalidOK = [database executeSQL: @"SELECT ? AS v"
						   withParameters: badParams
								fieldKeys: @[@"v"]
							 onConnection: nil
						  intoResultTable: invalid
								withError: &error];
	XCTAssertFalse(invalidOK);
	XCTAssertNotNil(error);

	MADWritePortRecorder *after = [[MADWritePortRecorder alloc] init];
	NSArray<MADDatabaseParameter *> *afterParams = @[[MADDatabaseParameter integerParameterWithValue: 2]];
	error = nil;
	BOOL afterOK = [database executeSQL: @"SELECT id FROM items WHERE id = ?"
						 withParameters: afterParams
							  fieldKeys: @[@"id"]
						   onConnection: nil
						intoResultTable: after
							  withError: &error];
	XCTAssertTrue(afterOK);
	XCTAssertNil(error);
	XCTAssertEqual(after.rows.count, (NSUInteger)1);
	XCTAssertEqualObjects(after.rows[0][@"id"], @2);
}

- (void)testExecuteSQLWithParametersCancellationStopsTheStatement {
	MADDatabaseSqlite3 *database = [self makeOpenDatabase];
	[database setQueryCancellationCheck:^BOOL { return YES; }];
	MADWritePortRecorder *recorder = [[MADWritePortRecorder alloc] init];
	NSArray<MADDatabaseParameter *> *one = @[[MADDatabaseParameter integerParameterWithValue: 1]];
	NSError *error = nil;
	NSDate *start = [NSDate date];
	BOOL ok = [database executeSQL:
		@"WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 5000000) SELECT COUNT(*) AS n FROM c WHERE ? = 1"
					withParameters: one
						 fieldKeys: @[@"n"]
					  onConnection: nil
				   intoResultTable: recorder
						 withError: &error];
	NSTimeInterval elapsed = -[start timeIntervalSinceNow];
	XCTAssertFalse(ok);
	XCTAssertNotNil(error);
	XCTAssertLessThan(elapsed, 4.0);
	[database setQueryCancellationCheck:nil];
	MADWritePortRecorder *after = [[MADWritePortRecorder alloc] init];
	NSArray<MADDatabaseParameter *> *seven = @[[MADDatabaseParameter integerParameterWithValue: 7]];
	error = nil;
	BOOL afterOK = [database executeSQL: @"SELECT ? AS v"
						  withParameters: seven
							   fieldKeys: @[@"v"]
							onConnection: nil
						 intoResultTable: after
							   withError: &error];
	XCTAssertTrue(afterOK);
	XCTAssertNil(error);
	XCTAssertEqualObjects(after.rows[0][@"v"], @7);
}

- (void)testExecuteSQLIntoFastTablePreservesMixedTypesAndNonFiniteValidation {
	sqlite3 *db = NULL;
	XCTAssertEqual(sqlite3_open(self.databaseURL.path.UTF8String, &db), SQLITE_OK);
	const char *ddl =
		"CREATE TABLE sample (id INTEGER, name TEXT, amount NUMERIC(14,2), ratio REAL, note TEXT);"
		"INSERT INTO sample VALUES (1, 'alice', 12.50, 1.5, NULL);"
		"INSERT INTO sample VALUES (2, '', -3.25, NULL, 'NaN');"
		"INSERT INTO sample VALUES (NULL, 'tail', 0, -2.5, 'Infinity');"
		"CREATE TABLE nonfinite (v REAL);"
		"INSERT INTO nonfinite VALUES (1e999);"
		"CREATE TABLE bad_decimal (amount TEXT MAD_DECIMAL);"
		"INSERT INTO bad_decimal VALUES ('1.2.3');";
	XCTAssertEqual(sqlite3_exec(db, ddl, NULL, NULL, NULL), SQLITE_OK);
	sqlite3_close(db);

	MADDatabaseSqlite3 *database = [self makeOpenDatabase];
	MADArrayCachingDirectoryDouble *cacheDouble = [[MADArrayCachingDirectoryDouble alloc] init];
	cacheDouble.directory = self.tempDirectory;
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:61 fromCache:YES];
	table.cacheDelegate = cacheDouble;

	NSError *error = nil;
	BOOL success = [database executeSQL:@"SELECT id, name, amount, ratio, note FROM sample ORDER BY rowid"
							  fieldKeys:@[@"id", @"name", @"amount", @"ratio", @"note"]
						   onConnection:nil
						intoResultTable:table
						 transactionSet:NO
						 returnsResults:YES
						 binaryBindings:nil
							  withError:&error];
	XCTAssertTrue(success, @"%@", error);
	XCTAssertEqual([table numberOfRows], (NSUInteger)3);
	XCTAssertEqual([table numberOfColumns], (NSUInteger)5);
	XCTAssertEqual(table.columns[table.columnKeys[0]].type, MADDataTypeInteger);
	XCTAssertEqual(table.columns[table.columnKeys[1]].type, MADDataTypeString);
	XCTAssertEqual(table.columns[table.columnKeys[2]].type, MADDataTypeNumber);
	XCTAssertEqual(table.columns[table.columnKeys[3]].type, MADDataTypeDouble);
	XCTAssertEqual(table.columns[table.columnKeys[4]].type, MADDataTypeString);

	NSDictionary *row0 = [table objectAtRow:0];
	NSDictionary *row1 = [table objectAtRow:1];
	NSDictionary *row2 = [table objectAtRow:2];
	XCTAssertEqualObjects(row0[@"id"], @1);
	XCTAssertEqualObjects(row0[@"name"], @"alice");
	XCTAssertEqualWithAccuracy([row0[@"amount"] doubleValue], 12.5, 0.0);
	XCTAssertEqualWithAccuracy([row0[@"ratio"] doubleValue], 1.5, 0.0);
	XCTAssertEqualObjects(row0[@"note"], [NSNull null]);
	XCTAssertEqualObjects(row1[@"id"], @2);
	XCTAssertEqualObjects(row1[@"name"], @"");
	XCTAssertEqualWithAccuracy([row1[@"amount"] doubleValue], -3.25, 0.0);
	XCTAssertEqualObjects(row1[@"ratio"], [NSNull null]);
	XCTAssertEqualObjects(row1[@"note"], @"NaN");
	XCTAssertEqualObjects(row2[@"id"], [NSNull null]);
	XCTAssertEqualObjects(row2[@"name"], @"tail");
	XCTAssertEqualWithAccuracy([row2[@"amount"] doubleValue], 0.0, 0.0);
	XCTAssertEqualWithAccuracy([row2[@"ratio"] doubleValue], -2.5, 0.0);
	XCTAssertEqualObjects(row2[@"note"], @"Infinity");

	NSString *detail = nil;
	BOOL incomplete = NO;
	BOOL handled = NO;
	BOOL found = [table containsNonFiniteNumericValueWithDetail:&detail incomplete:&incomplete handled:&handled];
	XCTAssertTrue(handled);
	XCTAssertFalse(found);
	XCTAssertFalse(incomplete);
	XCTAssertNil(detail);

	MADDataTableFast *nonfiniteTable = [[MADDataTableFast alloc] initWithId:62 fromCache:YES];
	nonfiniteTable.cacheDelegate = cacheDouble;
	error = nil;
	success = [database executeSQL:@"SELECT v FROM nonfinite"
						 fieldKeys:@[@"v"]
					  onConnection:nil
				   intoResultTable:nonfiniteTable
					transactionSet:NO
					returnsResults:YES
					binaryBindings:nil
						 withError:&error];
	XCTAssertFalse(success, @"a non-finite value is refused before binding, not stored as NULL or infinity");
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorValueUnrepresentable);
	XCTAssertEqual([nonfiniteTable numberOfRows], (NSUInteger)0);

	MADDataTableFast *badDecimal = [[MADDataTableFast alloc] initWithId:63 fromCache:YES];
	badDecimal.cacheDelegate = cacheDouble;
	error = nil;
	success = [database executeSQL:@"SELECT amount FROM bad_decimal"
						 fieldKeys:@[@"amount"]
					  onConnection:nil
				   intoResultTable:badDecimal
					transactionSet:NO
					returnsResults:YES
					binaryBindings:nil
						 withError:&error];
	XCTAssertFalse(success);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorValueUnrepresentable);
}

static MADDatabaseDataBinding *MADDatabaseTestMalformedBinding(MADDataType datatype, id value, NSUInteger fieldIndex) {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString
																			fieldIndex:fieldIndex
																				value:@"seed"];
	[binding setValue:value forKey:@"value"];
	[binding setValue:@(datatype) forKey:@"datatype"];
	return binding;
}

- (void)testExecuteSQLRejectsMalformedBinaryBindingsInFirstMiddleAndLastPositions {
	MADDatabaseSqlite3 *database = [self makeOpenDatabase];
	sqlite3 *handle = (sqlite3 *)database.databaseHandle;
	XCTAssertEqual(sqlite3_exec(handle, "CREATE TABLE triples (a, b, c);", NULL, NULL, NULL), SQLITE_OK);
	MADWritePortRecorder *recorder = [[MADWritePortRecorder alloc] init];
	NSArray<MADDatabaseDataBinding *> *(^validTriple)(void) = ^NSArray<MADDatabaseDataBinding *> *(void) {
		return @[
			[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@10],
			[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:1 value:@20],
			[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:2 value:@30],
		];
	};
	for (NSUInteger target = 0; target < 3; target++) {
		NSString *secret = [NSString stringWithFormat:@"SECRET_CALLER_%lu", (unsigned long)target];
		NSMutableArray<MADDatabaseDataBinding *> *bindings = [validTriple() mutableCopy];
		bindings[target] = MADDatabaseTestMalformedBinding(MADDataTypeInteger, secret, target);
		NSError *error = nil;
		BOOL success = [database executeSQL:@"INSERT INTO triples (a, b, c) VALUES (?, ?, ?)"
								  fieldKeys:@[]
							   onConnection:nil
							intoResultTable:recorder
							 transactionSet:NO
							 returnsResults:NO
							binaryBindings:bindings
								  withError:&error];
		XCTAssertFalse(success, @"malformed parameter %lu must fail the statement", (unsigned long)target);
		XCTAssertNotNil(error);
		XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
		XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorValueUnrepresentable);
		NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
		XCTAssertEqualObjects(underlying.domain, MADDatabaseDataBindingErrorDomain);
		XCTAssertEqual(underlying.code, MADDatabaseDataBindingErrorMalformedValuePairing);
		NSString *reason = error.localizedFailureReason ?: @"";
		NSString *columnPrefix = [NSString stringWithFormat:@"Column %lu", (unsigned long)target + 1];
		XCTAssertTrue([reason containsString:columnPrefix], @"%@", reason);
		XCTAssertTrue([reason containsString:@"Integer"], @"%@", reason);
		XCTAssertTrue([reason containsString:@"NSString"], @"%@", reason);
		XCTAssertFalse([reason containsString:secret], @"the diagnostic must not echo the rejected value");
		XCTAssertFalse([error.localizedDescription containsString:secret]);
	}
	sqlite3_stmt *count = NULL;
	XCTAssertEqual(sqlite3_prepare_v2(handle, "SELECT COUNT(*) FROM triples;", -1, &count, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_step(count), SQLITE_ROW);
	XCTAssertEqual(sqlite3_column_int64(count, 0), 0, @"no partially bound statement may execute");
	sqlite3_finalize(count);
}

- (void)testExecuteSQLReusedBulkStatementRetriesCleanlyWithoutStaleBindingsOrFabricatedNull {
	MADDatabaseSqlite3 *database = [self makeOpenDatabase];
	sqlite3 *handle = (sqlite3 *)database.databaseHandle;
	XCTAssertEqual(sqlite3_exec(handle, "CREATE TABLE pairs (a, b, c);", NULL, NULL, NULL), SQLITE_OK);
	MADWritePortRecorder *recorder = [[MADWritePortRecorder alloc] init];
	MADDatabaseDataBinding *validA = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@1];
	MADDatabaseDataBinding *badB = MADDatabaseTestMalformedBinding(MADDataTypeInteger, @"SECRET_STALE", 1);
	MADDatabaseDataBinding *validC = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:2 value:@3];
	NSError *error = nil;
	BOOL success = [database executeSQL:@"INSERT INTO pairs (a, b, c) VALUES (?, ?, ?)"
							  fieldKeys:@[]
						   onConnection:nil
						intoResultTable:recorder
						 transactionSet:YES
						 returnsResults:NO
						binaryBindings:@[validA, badB, validC]
							  withError:&error];
	XCTAssertFalse(success);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorValueUnrepresentable);
	NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
	XCTAssertEqualObjects(underlying.domain, MADDatabaseDataBindingErrorDomain);
	XCTAssertEqual(underlying.code, MADDatabaseDataBindingErrorMalformedValuePairing);
	XCTAssertFalse([error.localizedDescription containsString:@"SECRET_STALE"]);
	XCTAssertFalse([error.localizedFailureReason containsString:@"SECRET_STALE"]);

	// Retry the same reused bulk statement with fresh valid values.
	NSArray<MADDatabaseDataBinding *> *(^bindings)(NSInteger, NSInteger, NSInteger) =
		^NSArray<MADDatabaseDataBinding *> *(NSInteger a, NSInteger b, NSInteger c) {
		return @[
			[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@(a)],
			[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:1 value:@(b)],
			[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:2 value:@(c)],
		];
	};
	error = nil;
	success = [database executeSQL:@"INSERT INTO pairs (a, b, c) VALUES (?, ?, ?)"
						  fieldKeys:@[]
					   onConnection:nil
					intoResultTable:recorder
					 transactionSet:YES
					 returnsResults:NO
					binaryBindings:bindings(7, 8, 9)
						  withError:&error];
	XCTAssertTrue(success, @"%@", error);
	XCTAssertNil(error);

	// A malformed last parameter after a successful call must not poison the next row.
	MADDatabaseDataBinding *badC = MADDatabaseTestMalformedBinding(MADDataTypeInteger, @"SECRET_LAST", 2);
	NSArray<MADDatabaseDataBinding *> *secondBad = @[
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@11],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:1 value:@12],
		badC,
	];
	error = nil;
	success = [database executeSQL:@"INSERT INTO pairs (a, b, c) VALUES (?, ?, ?)"
						  fieldKeys:@[]
					   onConnection:nil
					intoResultTable:recorder
					 transactionSet:YES
					 returnsResults:NO
					binaryBindings:secondBad
						  withError:&error];
	XCTAssertFalse(success);

	// A wrong binding count is refused rather than executing with unbound NULLs.
	error = nil;
	NSArray<MADDatabaseDataBinding *> *shortBindings = @[
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@999],
	];
	success = [database executeSQL:@"INSERT INTO pairs (a, b, c) VALUES (?, ?, ?)"
						  fieldKeys:@[]
					   onConnection:nil
					intoResultTable:recorder
					 transactionSet:YES
					 returnsResults:NO
					binaryBindings:shortBindings
						  withError:&error];
	XCTAssertFalse(success);
	XCTAssertNotNil(error);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorExecuteFailed);
	XCTAssertTrue([error.localizedFailureReason containsString:@"3 parameter placeholders for 1 bound values"],
				  @"%@", error.localizedFailureReason);

	error = nil;
	success = [database executeSQL:@"INSERT INTO pairs (a, b, c) VALUES (?, ?, ?)"
						  fieldKeys:@[]
					   onConnection:nil
					intoResultTable:recorder
					 transactionSet:YES
					 returnsResults:NO
					binaryBindings:bindings(13, 14, 15)
						  withError:&error];
	XCTAssertTrue(success, @"%@", error);
	XCTAssertNil(error);

	sqlite3_stmt *statement = NULL;
	XCTAssertEqual(sqlite3_prepare_v2(handle, "SELECT a, b, c FROM pairs ORDER BY rowid;", -1, &statement, NULL), SQLITE_OK);
	NSMutableArray<NSArray<NSNumber *> *> *rows = [NSMutableArray array];
	while (sqlite3_step(statement) == SQLITE_ROW) {
		XCTAssertEqual(sqlite3_column_type(statement, 0), SQLITE_INTEGER);
		XCTAssertEqual(sqlite3_column_type(statement, 1), SQLITE_INTEGER);
		XCTAssertEqual(sqlite3_column_type(statement, 2), SQLITE_INTEGER);
		[rows addObject:@[@(sqlite3_column_int64(statement, 0)),
						  @(sqlite3_column_int64(statement, 1)),
						  @(sqlite3_column_int64(statement, 2))]];
	}
	sqlite3_finalize(statement);
	XCTAssertEqualObjects(rows, (@[ @[@7, @8, @9], @[@13, @14, @15] ]),
						  @"only the two completely bound rows exist");
}

@end
