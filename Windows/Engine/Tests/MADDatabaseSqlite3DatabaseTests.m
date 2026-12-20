//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADDatabaseSqlite3DatabaseTests.m
//  Linux/Tests
//
//  Ported from MADSqlite3Tests/MADDatabaseSqlite3DatabaseTests.m: stateful
//  coverage for the MADSqlite3 framework that exercises a real on-disk sqlite3
//  database -- MADDatabaseSqlite3 open/connection lifecycle, MADArrayCaching
//  end-to-end, and the write port filled by the driver's row loop.  The Xcode
//  setUp/tearDown pair is a fresh temp directory per test here.
//

#import "MADTestSupport.h"

#import <MADSqlite3/MADDatabaseSqlite3.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>
#import <MADSqlite3/MADArrayCaching.h>
#import <MADSqlite3/MADDataTableFast.h>
#import <MADSqlite3/MADDataTableObjectEnumerator.h>
#import <MADSqlite3/MADDataTableSingleColumnEnumerator.h>

#import <MADFoundation/MADCacheProtocol.h>
#import <MADFoundation/MADDataTable.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADAPI/MADQuery.h>
#import <MADAPI/MADDatabaseDataBinding.h>
#include <limits.h>

#import <MADSqlite3/sqlite3.h>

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

#pragma mark - Fixture helpers

static NSURL *makeTempDirectory(void) {
	NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
	NSURL *directory = [NSURL fileURLWithPath:path isDirectory:YES];
	[[NSFileManager defaultManager] createDirectoryAtURL:directory
							 withIntermediateDirectories:YES
											  attributes:nil
												   error:nil];
	return directory;
}

static void removeTempDirectory(NSURL *directory) {
	[[NSFileManager defaultManager] removeItemAtURL:directory error:nil];
}

static MADDatabaseSqlite3 *makeOpenDatabase(NSURL *databaseURL) {
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:databaseURL];
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	database.databaseConnection = connection;
	[database openDatabase];
	return database;
}

static MADArrayCaching *makeArrayCaching(NSURL *tempDirectory) {
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = tempDirectory;
	NSSet *types = [NSSet setWithObject:[NSString class]];
	MADArrayCaching *cache = [[MADArrayCaching alloc] initWithIdentifier:@"testCache"
														   cachedDelegate:delegate
																	 types:types];
	MAD_PASS([cache initializeDatabaseWithError:NULL], "the array cache database initializes");
	return cache;
}

static MADDataColumn *makeColumnWithIdentifier(NSString *identifier, MADDataType type) {
	MADDataColumn *column = [[MADDataColumn alloc] initWithIdentifier:identifier];
	column.fieldName = identifier;
	column.type = type;
	return column;
}

static void createPeopleTable(NSURL *databaseURL) {
	sqlite3 *db = NULL;
	sqlite3_open(databaseURL.path.UTF8String, &db);
	sqlite3_exec(db, "CREATE TABLE people (name TEXT, age INTEGER);", NULL, NULL, NULL);
	sqlite3_exec(db, "INSERT INTO people (name, age) VALUES ('alice', 30);", NULL, NULL, NULL);
	sqlite3_exec(db, "INSERT INTO people (name, age) VALUES ('bob', 25);", NULL, NULL, NULL);
	sqlite3_close(db);
}

#pragma mark - MADDatabaseSqlite3 connection lifecycle

static void testDatabaseHandleNilBeforeOpen(void) {
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	MAD_PASS([database databaseHandle] == NULL, "the database handle is null before open");
}

static void testOpenDatabaseCreatesHandleAndFile(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"test.sqlite"];
	MADDatabaseSqlite3 *database = makeOpenDatabase(databaseURL);
	MAD_PASS([database databaseHandle] != NULL, "the handle exists after open");
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath:databaseURL.path], "the database file exists");
	removeTempDirectory(tempDirectory);
}

static void testOpenDatabaseWithFlags(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"test.sqlite"];
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:databaseURL];
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	database.databaseConnection = connection;
	[database openDatabaseWithFlags:SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_SHAREDCACHE | SQLITE_OPEN_FULLMUTEX];
	MAD_PASS([database databaseHandle] != NULL, "the handle exists after opening with flags");
	removeTempDirectory(tempDirectory);
}

static void testIdentifier(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"test.sqlite"];
	MADDatabaseSqlite3 *database = makeOpenDatabase(databaseURL);
	MAD_PASS_EQUAL([database identifier], @"Sqlite 3", "the open database carries the driver name");
	removeTempDirectory(tempDirectory);
}

static void testTableExist(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"test.sqlite"];
	MADDatabaseSqlite3 *database = makeOpenDatabase(databaseURL);
	MAD_PASS(![database tableExist:@"missing_table"], "a table that was never created does not exist");

	sqlite3 *handle = (sqlite3 *)database.databaseHandle;
	MAD_PASS(sqlite3_exec(handle, "CREATE TABLE present_table (id INTEGER);", NULL, NULL, NULL) == SQLITE_OK, "the table is created");
	MAD_PASS([database tableExist:@"present_table"], "the created table exists");
	removeTempDirectory(tempDirectory);
}

static void testInstanceSafeIdentifiers(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"test.sqlite"];
	MADDatabaseSqlite3 *database = makeOpenDatabase(databaseURL);
	MAD_PASS_EQUAL([database newSafeIdentifier:@"name"], @"\"name\"", "the instance safe identifier is quoted");
	MAD_PASS_EQUAL([database queryKey:@"field" table:@"tbl"], @"\"tbl\".\"field\"", "the instance query key is quoted table-dot-field");
	removeTempDirectory(tempDirectory);
}

#pragma mark - MADArrayCaching lifecycle

static void testArrayCachingLifecycle(void) {
	NSURL *tempDirectory = makeTempDirectory();
	MADArrayCaching *cache = makeArrayCaching(tempDirectory);
	MAD_PASS(cache.state == MADArrayCachingStateEmpty, "a fresh cache is empty");

	[cache addObject:@"alpha"];
	[cache addObject:@"bravo"];

	MAD_PASS([cache count] == (NSUInteger)2, "two objects are cached");
	MAD_PASS_EQUAL([cache objectAtIndex:0], @"alpha", "the first object round trips");
	MAD_PASS_EQUAL([cache objectAtIndex:1], @"bravo", "the second object round trips");

	[cache finalizeDatabase];
	removeTempDirectory(tempDirectory);
}

static void testArrayCachingObjectAtIndexedSubscript(void) {
	NSURL *tempDirectory = makeTempDirectory();
	MADArrayCaching *cache = makeArrayCaching(tempDirectory);
	[cache addObject:@"gamma"];
	MAD_PASS_EQUAL(cache[0], @"gamma", "subscripting reads the first object");
	[cache finalizeDatabase];
	removeTempDirectory(tempDirectory);
}

static void testArrayCachingOutOfRangeReturnsNil(void) {
	NSURL *tempDirectory = makeTempDirectory();
	MADArrayCaching *cache = makeArrayCaching(tempDirectory);
	[cache addObject:@"delta"];
	MAD_PASS([cache objectAtIndex:5] == nil, "an out-of-range index reads nil");
	[cache finalizeDatabase];
	removeTempDirectory(tempDirectory);
}

static void testArrayCachingRemoveAllObjects(void) {
	NSURL *tempDirectory = makeTempDirectory();
	MADArrayCaching *cache = makeArrayCaching(tempDirectory);
	[cache addObject:@"epsilon"];
	[cache addObject:@"zeta"];

	MAD_PASS([cache removeAllObjects], "the cache empties");
	MAD_PASS([cache objectAtIndex:0] == nil, "the first object is gone");

	[cache finalizeDatabase];
	removeTempDirectory(tempDirectory);
}

// An empty cache must report zero and empty; -isEmpty was inverted (returned YES
// when there were rows) and -count read a garbage value off a done statement.
static void testArrayCachingIsEmptyAndCountForEmpty(void) {
	NSURL *tempDirectory = makeTempDirectory();
	MADArrayCaching *cache = makeArrayCaching(tempDirectory);

	MAD_PASS([cache isEmpty], "a fresh cache is empty");
	MAD_PASS([cache count] == (NSUInteger)0, "a fresh cache counts zero");

	[cache addObject:@"alpha"];
	MAD_PASS(![cache isEmpty], "a cache with a row is not empty");
	MAD_PASS([cache count] == (NSUInteger)1, "one row counts one");

	[cache addObject:@"bravo"];
	MAD_PASS([cache count] == (NSUInteger)2, "two rows count two");

	MAD_PASS([cache removeAllObjects], "the cache empties");
	MAD_PASS([cache isEmpty], "an emptied cache is empty");
	MAD_PASS([cache count] == (NSUInteger)0, "an emptied cache counts zero");

	[cache finalizeDatabase];
	removeTempDirectory(tempDirectory);
}

// The render cache is read repeatedly; a repeated read must return the cached object
// rather than unarchive a fresh copy each time, and the object must round-trip.
static void testArrayCachingRepeatedReadsReturnTheCachedObject(void) {
	NSURL *tempDirectory = makeTempDirectory();
	MADArrayCaching *cache = makeArrayCaching(tempDirectory);
	[cache addObject:@"alpha"];
	[cache addObject:@"bravo"];

	MAD_PASS_EQUAL([cache objectAtIndex:1], @"bravo", "the first read returns the second object");
	MAD_PASS_EQUAL([cache objectAtIndex:0], @"alpha", "the second read returns the first object");
	MAD_PASS_EQUAL([cache objectAtIndex:1], @"bravo", "a repeated read returns the second object");
	MAD_PASS([cache objectAtIndex:1] == [cache objectAtIndex:1], "a repeated read returns the same cached instance");

	[cache finalizeDatabase];
	removeTempDirectory(tempDirectory);
}

#pragma mark - Enumerators

static void testDataTableObjectEnumerator(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"test.sqlite"];
	createPeopleTable(databaseURL);
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:databaseURL];

	MADFixedSqlQuery *query = [[MADFixedSqlQuery alloc] init];
	query.sql = @"SELECT name, age, ROWID FROM people ORDER BY rowid";

	NSDictionary *columns = @{
		@"name": makeColumnWithIdentifier(@"name", MADDataTypeString),
		@"age": makeColumnWithIdentifier(@"age", MADDataTypeInteger),
	};
	NSArray *columnKeys = @[@"name", @"age"];

	MADDataTableObjectEnumerator *enumerator = [[MADDataTableObjectEnumerator alloc]
		initWithDatabaseConnection:connection columns:columns columnKeys:columnKeys query:query];

	NSArray *all = [enumerator allObjects];
	MAD_PASS(all.count == (NSUInteger)2, "both people enumerate");
	MAD_PASS_EQUAL(all[0][@"name"], @"alice", "the first name");
	MAD_PASS_EQUAL(all[0][@"age"], @30, "the first age");
	MAD_PASS_EQUAL(all[1][@"name"], @"bob", "the second name");
	MAD_PASS_EQUAL(all[1][@"age"], @25, "the second age");
	removeTempDirectory(tempDirectory);
}

static void testDataTableSingleColumnEnumerator(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"test.sqlite"];
	createPeopleTable(databaseURL);
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:databaseURL];

	MADFixedSqlQuery *query = [[MADFixedSqlQuery alloc] init];
	query.sql = @"SELECT name FROM people ORDER BY rowid";

	NSDictionary *columns = @{@"name": makeColumnWithIdentifier(@"name", MADDataTypeString)};
	NSArray *columnKeys = @[@"name"];

	MADDataTableSingleColumnEnumerator *enumerator = [[MADDataTableSingleColumnEnumerator alloc]
		initWithDatabaseConnection:connection columns:columns columnKeys:columnKeys query:query];

	NSArray *all = [enumerator allObjects];
	MAD_PASS(all.count == (NSUInteger)2, "both names enumerate");
	MAD_PASS_EQUAL(all[0], @"alice", "the first name");
	MAD_PASS_EQUAL(all[1], @"bob", "the second name");
	removeTempDirectory(tempDirectory);
}

#pragma mark - Literal quoting

// A text filter used to be written as "London" -- a double-quoted token, which SQLite reads
// as a *column* name.  That survived only because SQLITE_DQS defaults to on;
// Compressor/sqlite3.xcconfig pins it to 0, and the London sample then failed to refresh
// with "no such column: London".  This puts a value containing a quote through a real query
// in the build that ships, so a literal that is bare or double-quoted fails here instead of
// in the app: either way the statement does not prepare and no row comes back.
static void testNewSafeLiteralProducesAValueSQLiteWillRead(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"test.sqlite"];

	sqlite3 *ddl = NULL;
	sqlite3_open(databaseURL.path.UTF8String, &ddl);
	sqlite3_exec(ddl, "CREATE TABLE people (name TEXT, age INTEGER);", NULL, NULL, NULL);
	sqlite3_exec(ddl, "INSERT INTO people (name, age) VALUES ('O''Brien', 41);", NULL, NULL, NULL);
	sqlite3_close(ddl);

	MADDatabaseSqlite3 *database = makeOpenDatabase(databaseURL);
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:databaseURL];

	MADFixedSqlQuery *query = [[MADFixedSqlQuery alloc] init];
	query.sql = [[NSString alloc] initWithFormat:@"SELECT name, age FROM people WHERE name = %@ ORDER BY rowid",
				 [database newSafeLiteral:@"O'Brien"]];

	MADDataTableObjectEnumerator *enumerator = [[MADDataTableObjectEnumerator alloc]
		initWithDatabaseConnection:connection
						   columns:@{@"name": makeColumnWithIdentifier(@"name", MADDataTypeString),
									 @"age": makeColumnWithIdentifier(@"age", MADDataTypeInteger)}
						columnKeys:@[@"name", @"age"]
							 query:query];

	NSArray *all = [enumerator allObjects];
	// pass() carries a printf format attribute, which rejects %@, so the SQL goes in
	// as its C string.
	MAD_PASS(all.count == (NSUInteger)1, "the literal did not select the row it names: %s", query.sql.UTF8String);
	MAD_PASS_EQUAL(all[0][@"name"], @"O'Brien", "the quoted name comes back");
	MAD_PASS_EQUAL(all[0][@"age"], @41, "the age comes back");
	removeTempDirectory(tempDirectory);
}

#pragma mark - MADDataTableFast

static void testDataTableFastTableName(void) {
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:123 fromCache:YES];
	MAD_PASS_EQUAL([table tableName], @"t123", "the table name is t plus the id");
}

static void testDataTableFastRoundTrip(void) {
	NSURL *tempDirectory = makeTempDirectory();
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = tempDirectory;

	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	table.cacheDelegate = delegate;

	[table addColumn:makeColumnWithIdentifier(@"name", MADDataTypeString)];
	[table addColumn:makeColumnWithIdentifier(@"age", MADDataTypeInteger)];

	[table addRowWithDataForFieldKeys:@{@"name": @"alice", @"age": @30}];
	[table addRowWithDataForFieldKeys:@{@"name": @"bob", @"age": @25}];

	MAD_PASS([table numberOfRows] == (NSUInteger)2, "two rows are stored");

	NSDictionary *row0 = [table objectAtRow:0];
	MAD_PASS_EQUAL(row0[@"name"], @"alice", "the first row's name");
	MAD_PASS_EQUAL(row0[@"age"], @30, "the first row's age");

	NSDictionary *row1 = [table objectAtRow:1];
	MAD_PASS_EQUAL(row1[@"name"], @"bob", "the second row's name");
	MAD_PASS_EQUAL(row1[@"age"], @25, "the second row's age");

	MAD_PASS([table columnKeyForColumnName:@"name"] != nil, "the column key is found by name");
	removeTempDirectory(tempDirectory);
}

// Loading a retained cache is a read-only open: a missing row database must fail
// cleanly without SQLITE_OPEN_CREATE creating a 0-byte file or a missing parent.
static void testLoadWithPlistDiscardsACacheUrlWhoseDirectoryIsGone(void) {
	NSURL *tempDirectory = makeTempDirectory();
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = tempDirectory;

	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	table.cacheDelegate = delegate;

	NSMutableDictionary *plist = [[table copyPlist] mutableCopy];
	NSString *gone = [tempDirectory.path stringByAppendingPathComponent:@"gone/gone.maddb"];
	plist[@"urlFastCache"] = [[NSURL fileURLWithPath: gone] absoluteString];

	MADDataTableFast *reloaded = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	reloaded.cacheDelegate = delegate;
	NSError *error = nil;
	MAD_PASS(![reloaded loadWithPlist: plist error: &error], "the read-only load fails cleanly (error: %s)", [[error description] UTF8String]);
	MAD_PASS(error != nil, "the failed load reports an error");
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath: gone], "no row database was created in a missing directory");
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath: [tempDirectory.path stringByAppendingPathComponent:@"gone"]], "no parent directory was created");
	removeTempDirectory(tempDirectory);
}

static void testLoadWithPlistKeepsACacheUrlWhoseDirectoryIsPresent(void) {
	NSURL *tempDirectory = makeTempDirectory();
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = tempDirectory;

	NSURL *live = [tempDirectory URLByAppendingPathComponent:@"7.maddb" isDirectory:NO];
	sqlite3 *handle = NULL;
	MAD_PASS(sqlite3_open(live.path.UTF8String, &handle) == SQLITE_OK, "the fixture row database opens");
	if (handle != NULL) {
		MAD_PASS(sqlite3_exec(handle, "CREATE TABLE t (c INTEGER);", NULL, NULL, NULL) == SQLITE_OK, "the fixture row table is created");
		sqlite3_close(handle);
	}

	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	table.cacheDelegate = delegate;

	NSMutableDictionary *plist = [[table copyPlist] mutableCopy];
	plist[@"urlFastCache"] = live.absoluteString;

	MADDataTableFast *reloaded = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	reloaded.cacheDelegate = delegate;
	NSError *error = nil;
	MAD_PASS([reloaded loadWithPlist: plist error: &error], "the load succeeds (error: %s)", [[error description] UTF8String]);

	NSURL *resolved = [reloaded valueForKey: @"urlFastCache"];
	MAD_PASS_EQUAL(resolved.path, live.path, "the reload keeps a cache url whose directory is present");
	removeTempDirectory(tempDirectory);
}

static void testLoadWithPlistFailsWhenTheRowFileIsMissingWithoutCreatingIt(void) {
	NSURL *tempDirectory = makeTempDirectory();
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = tempDirectory;

	NSURL *missing = [tempDirectory URLByAppendingPathComponent:@"missing.maddb" isDirectory:NO];
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	table.cacheDelegate = delegate;
	NSMutableDictionary *plist = [[table copyPlist] mutableCopy];
	plist[@"urlFastCache"] = missing.absoluteString;

	MADDataTableFast *reloaded = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	reloaded.cacheDelegate = delegate;
	NSError *error = nil;
	MAD_PASS(![reloaded loadWithPlist: plist error: &error], "the read-only load fails cleanly");
	MAD_PASS(error != nil, "the failed load reports an error");
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath: missing.path], "the read-only cache load created no 0-byte row database");
	removeTempDirectory(tempDirectory);
}

// Reading a stale absolute URL is safe now, but writing one is how the staleness got
// in: the path names the data container, and the container does not survive a
// reinstall.  What is written is the file name alone.
static void testCopyPlistStoresTheCacheFileNameNotAnAbsoluteUrl(void) {
	NSURL *tempDirectory = makeTempDirectory();
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = tempDirectory;

	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	table.cacheDelegate = delegate;

	NSString *stored = [table copyPlist][@"urlFastCache"];
	MAD_PASS_EQUAL(stored, @"7.maddb",
				   "the plist stored a path, which names the container as well as the file");
	MAD_PASS(![stored containsString: @"/"], "a container path was written: %s", stored.UTF8String);
	MAD_PASS([NSURL URLWithString: stored].scheme == nil, "the stored value still parses as an absolute URL");
	removeTempDirectory(tempDirectory);
}

// The format fix in one test: a plist written against one cache directory resolves
// against the directory in use when it is read, so the cache survives the container
// that wrote it -- which is what an absolute URL could not do.
static void testLoadWithPlistResolvesAStoredFileNameInTheDirectoryInUseNow(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *otherDirectory = [tempDirectory URLByAppendingPathComponent:@"other" isDirectory:YES];
	[[NSFileManager defaultManager] createDirectoryAtURL: otherDirectory
							 withIntermediateDirectories: YES
											  attributes: nil
												   error: NULL];

	MADArrayCachingDirectoryDouble *wrote = [[MADArrayCachingDirectoryDouble alloc] init];
	wrote.directory = otherDirectory;
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	table.cacheDelegate = wrote;
	NSDictionary *plist = [table copyPlist];
	MAD_PASS_EQUAL(plist[@"urlFastCache"], @"7.maddb", "the written plist stores the file name alone");

	NSURL *live = [tempDirectory URLByAppendingPathComponent:@"7.maddb" isDirectory:NO];
	sqlite3 *handle = NULL;
	MAD_PASS(sqlite3_open(live.path.UTF8String, &handle) == SQLITE_OK, "the fixture row database opens");
	if (handle != NULL) {
		MAD_PASS(sqlite3_exec(handle, "CREATE TABLE t (c INTEGER);", NULL, NULL, NULL) == SQLITE_OK, "the fixture row table is created");
		sqlite3_close(handle);
	}

	MADArrayCachingDirectoryDouble *reading = [[MADArrayCachingDirectoryDouble alloc] init];
	reading.directory = tempDirectory;
	MADDataTableFast *reloaded = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	reloaded.cacheDelegate = reading;
	NSError *error = nil;
	MAD_PASS([reloaded loadWithPlist: plist error: &error], "the load succeeds (error: %s)", [[error description] UTF8String]);

	NSURL *resolved = [reloaded valueForKey: @"urlFastCache"];
	NSURL *expected = [tempDirectory URLByAppendingPathComponent:@"7.maddb" isDirectory:NO];
	MAD_PASS_EQUAL(resolved.path, expected.path,
				   "the file name was not resolved against the cache directory in use");
	removeTempDirectory(tempDirectory);
}

static void testLoadWithPlistAllowsEmptyRowFileForZeroRowLegacyCache(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *live = [tempDirectory URLByAppendingPathComponent:@"7.maddb" isDirectory:NO];
	MAD_PASS([[NSFileManager defaultManager] createFileAtPath:live.path contents:[NSData data] attributes:nil], "empty legacy row file created");
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = tempDirectory;
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	table.cacheDelegate = delegate;
	NSDictionary *plist = [table copyPlist];
	MAD_PASS_EQUAL(plist[@"urlFastCache"], @"7.maddb", "the plist stores the file name alone");
	MADDataTableFast *reloaded = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	reloaded.cacheDelegate = delegate;
	NSError *error = nil;
	MAD_PASS([reloaded loadWithPlist:plist error:&error], "a zero-row legacy cache with an empty row file loads: %s", [[error description] UTF8String]);
	MAD_PASS(reloaded.numberOfRows == 0, "the zero-row legacy cache reports zero rows");
	removeTempDirectory(tempDirectory);
}

static void testDriverFillsAWritePortWithNoDataTableBehindIt(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"test.sqlite"];
	createPeopleTable(databaseURL);
	MADDatabaseSqlite3 *database = makeOpenDatabase(databaseURL);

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

	MAD_PASS(success, "the driver refused a bare write port: %s", [[error description] UTF8String]);

	// The five-call port, in the one order the drivers promise it in.
	MAD_PASS_EQUAL(table.callLog, (@[@"removeAllObjects",
									 @"addColumn:", @"addColumn:",
									 @"beginBulkInsert",
									 @"addRowWithDataForFieldKeys:", @"addRowWithDataForFieldKeys:",
									 @"endBulkInsert"]),
				   "the five-call port, in the one order the drivers promise it in");
	MAD_PASS(table.beginBulkInsertCount == (NSUInteger)1, "one bulk insert begins");
	MAD_PASS(table.endBulkInsertCount == (NSUInteger)1, "one bulk insert ends");

	MAD_PASS_EQUAL(table.columnKeys, (@[@"name", @"age"]), "the column keys arrive in order");
	MAD_PASS(table.rows.count == (NSUInteger)2, "both rows arrive");
	MAD_PASS_EQUAL(table.rows[0][@"name"], @"alice", "the first row's name");
	MAD_PASS_EQUAL(table.rows[0][@"age"], @30, "the first row's age");
	MAD_PASS_EQUAL(table.rows[1][@"name"], @"bob", "the second row's name");
	MAD_PASS_EQUAL(table.rows[1][@"age"], @25, "the second row's age");

	// Nothing on this path could have reached for a cache file.
	NSArray <NSString *> *contents = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:tempDirectory.path
																						   error:NULL];
	for (NSString *name in contents) {
		MAD_PASS(![name.pathExtension isEqualToString:@"maddb"],
				 "a .maddb cache file appeared: %s", name.UTF8String);
	}
	removeTempDirectory(tempDirectory);
}

static void testDriverZeroRowSelectCreatesTheResultTable(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"test.sqlite"];
	createPeopleTable(databaseURL);
	MADDatabaseSqlite3 *database = makeOpenDatabase(databaseURL);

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
	MAD_PASS(success, "zero-row select failed: %s", [[error description] UTF8String]);
	MAD_PASS(recorder.beginBulkInsertCount == (NSUInteger)1, "zero-row select begins a paired bulk insert");
	MAD_PASS(recorder.endBulkInsertCount == (NSUInteger)1, "zero-row select ends the bulk insert");
	MAD_PASS_EQUAL(recorder.callLog, (@[@"removeAllObjects",
										@"addColumn:", @"addColumn:",
										@"beginBulkInsert", @"endBulkInsert"]),
				   "the zero-row port sequence creates the columns and the table");
	MAD_PASS_EQUAL(recorder.columnKeys, (@[@"name", @"age"]), "the columns follow the projection");
	MAD_PASS(recorder.rows.count == (NSUInteger)0, "no rows are handed over");

	MADArrayCachingDirectoryDouble *cacheDouble = [[MADArrayCachingDirectoryDouble alloc] init];
	cacheDouble.directory = tempDirectory;
	MADDataTableFast *fastTable = [[MADDataTableFast alloc] initWithId:99 fromCache:YES];
	fastTable.cacheDelegate = cacheDouble;
	error = nil;
	success = [database executeSQL:@"SELECT name, age FROM people WHERE age < 0"
						 fieldKeys:@[@"name", @"age"]
					  onConnection:nil
				   intoResultTable:fastTable
					transactionSet:NO
					returnsResults:YES
					binaryBindings:nil
						 withError:&error];
	MAD_PASS(success, "zero-row select into MADDataTableFast failed: %s", [[error description] UTF8String]);
	MAD_PASS([fastTable count] == (NSUInteger)0, "fast table remains empty");
	MAD_PASS(fastTable.columnKeys.count == (NSUInteger)2, "the fast table has both columns");
	MAD_PASS_EQUAL(fastTable.columns[fastTable.columnKeys[0]].fieldName, @"name", "the first column is name");
	MAD_PASS_EQUAL(fastTable.columns[fastTable.columnKeys[1]].fieldName, @"age", "the second column is age");
	MAD_PASS(fastTable.columns[fastTable.columnKeys[0]].type == MADDataTypeString, "name keeps its declared TEXT");
	MAD_PASS(fastTable.columns[fastTable.columnKeys[1]].type == MADDataTypeInteger, "age keeps its declared INTEGER");

	NSURL *rowFile = [tempDirectory URLByAppendingPathComponent:@"99.maddb"];
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath: rowFile.path],
			 "the zero-row select left a .maddb table");

	NSURL *plistURL = [tempDirectory URLByAppendingPathComponent:[fastTable newFilenameMDCache]];
	MAD_PASS([fastTable cacheWithUrl: plistURL error: &error], "cache write failed: %s", [[error description] UTF8String]);
	MADDataTableFast *reloaded = [[MADDataTableFast alloc] initWithId:99 fromCache:YES];
	reloaded.cacheDelegate = cacheDouble;
	MAD_PASS([reloaded loadFromCacheWithUrl: plistURL error: &error], "cache read failed: %s", [[error description] UTF8String]);
	MAD_PASS([reloaded count] == (NSUInteger)0, "the reopened table is empty");
	MAD_PASS(reloaded.columnKeys.count == (NSUInteger)2, "the reopened table has both columns");
	MAD_PASS_EQUAL(reloaded.columns[reloaded.columnKeys[0]].fieldName, @"name", "the reopened first column is name");
	MAD_PASS_EQUAL(reloaded.columns[reloaded.columnKeys[1]].fieldName, @"age", "the reopened second column is age");
	removeTempDirectory(tempDirectory);
}

static void testTypedColumnWithNullFirstValueKeepsItsDeclaredType(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"test.sqlite"];
	sqlite3 *db = NULL;
	sqlite3_open(databaseURL.path.UTF8String, &db);
	sqlite3_exec(db, "CREATE TABLE typed (t INTEGER); INSERT INTO typed (t) VALUES (NULL);", NULL, NULL, NULL);
	sqlite3_close(db);

	MADDatabaseSqlite3 *database = makeOpenDatabase(databaseURL);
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
	MAD_PASS(success, "%s", [[error description] UTF8String]);
	MAD_PASS(recorder.rows.count == (NSUInteger)1, "the NULL row is handed over");
	MAD_PASS(recorder.columns[@"t"].type == MADDataTypeInteger,
			 "a NULL first value must not erase the declared INTEGER");
	removeTempDirectory(tempDirectory);
}

static void testUntypedExpressionUsesTheRuntimeTypeAndTheEmptyFallback(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"test.sqlite"];
	MADDatabaseSqlite3 *database = makeOpenDatabase(databaseURL);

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
	MAD_PASS(success, "%s", [[error description] UTF8String]);
	MAD_PASS(withRow.rows.count == (NSUInteger)1, "the expression row is handed over");
	MAD_PASS(withRow.columns[@"total"].type == MADDataTypeInteger,
			 "an expression with a row keeps its runtime affinity");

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
	MAD_PASS(success, "%s", [[error description] UTF8String]);
	MAD_PASS(empty.rows.count == (NSUInteger)0, "the empty expression has no rows");
	MAD_PASS(empty.beginBulkInsertCount == (NSUInteger)1, "the empty expression begins a bulk insert");
	MAD_PASS(empty.endBulkInsertCount == (NSUInteger)1, "the empty expression ends the bulk insert");
	MAD_PASS(empty.columns[@"total"].type == MADDataTypeString,
			 "an empty untyped expression falls back to String");
	removeTempDirectory(tempDirectory);
}

static void testProjectionMismatchLeavesTheDestinationUntouched(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"test.sqlite"];
	createPeopleTable(databaseURL);
	MADDatabaseSqlite3 *database = makeOpenDatabase(databaseURL);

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
	MAD_PASS(!success, "a mismatched projection must be refused");
	MAD_PASS(error != nil, "the mismatch reports an error");
	MAD_PASS_EQUAL(@(error.code), @(4785), "the mismatch carries its own code");
	MAD_PASS_EQUAL(recorder.callLog, (@[]), "the destination was touched before validation");
	MAD_PASS_EQUAL(recorder.columnKeys, (@[@"kept"]), "the previous column survives");
	MAD_PASS(recorder.rows.count == (NSUInteger)1, "the previous row survives");
	MAD_PASS_EQUAL(recorder.rows[0][@"kept"], @1, "the previous value survives");
	removeTempDirectory(tempDirectory);
}

static void testRepeatRefreshFromNonemptyToEmptyReplacesTheRowsAndColumns(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"test.sqlite"];
	createPeopleTable(databaseURL);
	MADDatabaseSqlite3 *database = makeOpenDatabase(databaseURL);
	MADArrayCachingDirectoryDouble *cacheDouble = [[MADArrayCachingDirectoryDouble alloc] init];
	cacheDouble.directory = tempDirectory;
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
	MAD_PASS(success, "%s", [[error description] UTF8String]);
	MAD_PASS([table count] == (NSUInteger)2, "the nonempty refresh has two rows");
	MAD_PASS(table.columnKeys.count == (NSUInteger)2, "the nonempty refresh has two columns");
	NSURL *plistURL = [tempDirectory URLByAppendingPathComponent:[table newFilenameMDCache]];
	MAD_PASS([table cacheWithUrl: plistURL error: &error], "%s", [[error description] UTF8String]);

	sqlite3 *db = NULL;
	sqlite3_open(databaseURL.path.UTF8String, &db);
	sqlite3_exec(db, "DELETE FROM people;", NULL, NULL, NULL);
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
	MAD_PASS(success, "%s", [[error description] UTF8String]);
	MAD_PASS([table count] == (NSUInteger)0, "the empty refresh has no rows");
	MAD_PASS(table.columnKeys.count == (NSUInteger)1, "the old age column did not survive");
	MAD_PASS_EQUAL(table.columns[table.columnKeys[0]].fieldName, @"name", "the new projection is name only");
	MAD_PASS(table.columns[table.columnKeys[0]].type == MADDataTypeString, "name keeps its known type");

	MAD_PASS([table cacheWithUrl: plistURL error: &error], "%s", [[error description] UTF8String]);
	MADDataTableFast *reloaded = [[MADDataTableFast alloc] initWithId:42 fromCache:YES];
	reloaded.cacheDelegate = cacheDouble;
	MAD_PASS([reloaded loadFromCacheWithUrl: plistURL error: &error], "%s", [[error description] UTF8String]);
	MAD_PASS([reloaded count] == (NSUInteger)0, "the reopened table is empty");
	MAD_PASS(reloaded.columnKeys.count == (NSUInteger)1, "the reopened table has one column");
	MAD_PASS_EQUAL(reloaded.columns[reloaded.columnKeys[0]].fieldName, @"name", "the reopened column is name");
	removeTempDirectory(tempDirectory);
}

static void testCurrentProjectionDeclaredTypeBeatsTheCachedType(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"test.sqlite"];
	sqlite3 *db = NULL;
	sqlite3_open(databaseURL.path.UTF8String, &db);
	sqlite3_exec(db, "CREATE TABLE old (x INTEGER); INSERT INTO old (x) VALUES (1);", NULL, NULL, NULL);
	sqlite3_exec(db, "CREATE TABLE new (x TEXT);", NULL, NULL, NULL);
	sqlite3_close(db);

	MADDatabaseSqlite3 *database = makeOpenDatabase(databaseURL);
	MADArrayCachingDirectoryDouble *cacheDouble = [[MADArrayCachingDirectoryDouble alloc] init];
	cacheDouble.directory = tempDirectory;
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
	MAD_PASS(success, "%s", [[error description] UTF8String]);
	MAD_PASS(table.columns[table.columnKeys[0]].type == MADDataTypeInteger, "the first result is INTEGER");

	error = nil;
	success = [database executeSQL:@"SELECT x FROM new WHERE 0"
						 fieldKeys:@[@"x"]
					  onConnection:nil
				   intoResultTable:table
					transactionSet:NO
					returnsResults:YES
					binaryBindings:nil
						 withError:&error];
	MAD_PASS(success, "%s", [[error description] UTF8String]);
	MAD_PASS([table count] == (NSUInteger)0, "the second result has no rows");
	MAD_PASS(table.columns[table.columnKeys[0]].type == MADDataTypeString,
			 "the current projection's TEXT must beat the cached INTEGER");
	removeTempDirectory(tempDirectory);
}

static void testPrepareAndStepErrorsAreDistinguishedFromSQLiteDone(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"test.sqlite"];
	MADDatabaseSqlite3 *database = makeOpenDatabase(databaseURL);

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
	MAD_PASS(!success, "a prepare failure is not a success");
	MAD_PASS(error != nil, "the prepare failure reports an error");
	MAD_PASS_EQUAL(prepareFailure.callLog, (@[]), "a prepare failure leaves the destination untouched");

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
	MAD_PASS(!success, "a step error must not look like SQLITE_DONE");
	MAD_PASS(error != nil, "the step error reports an error");
	MAD_PASS_EQUAL(stepFailure.callLog, (@[]),
				   "a step error before the first row leaves the destination untouched");
	removeTempDirectory(tempDirectory);
}

#pragma mark - Checkpoint

// The document save path folds a store's WAL before archiving so a reader that
// extracts only the main file sees everything.  This pins the helper that does the
// folding: a WAL-mode database with a committed write has a non-empty -wal side file,
// and the checkpoint resets it while the writer's own connection stays open.
static void testCheckpointStoreAtURLFoldsTheWal(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"test.sqlite"];

	sqlite3 *database = NULL;
	MAD_PASS(sqlite3_open_v2(databaseURL.fileSystemRepresentation, &database,
							 SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, NULL) == SQLITE_OK,
			 "the WAL database opens");
	MAD_PASS(sqlite3_exec(database, "PRAGMA journal_mode=WAL;", NULL, NULL, NULL) == SQLITE_OK, "WAL journaling is set");
	MAD_PASS(sqlite3_exec(database, "CREATE TABLE t (x INTEGER);", NULL, NULL, NULL) == SQLITE_OK, "the table is created");
	MAD_PASS(sqlite3_exec(database, "INSERT INTO t VALUES (1);", NULL, NULL, NULL) == SQLITE_OK, "a row is written");

	NSURL *walURL = [NSURL fileURLWithPath: [databaseURL.path stringByAppendingString: @"-wal"]];
	unsigned long long before = [[[NSFileManager defaultManager] attributesOfItemAtPath: walURL.path
																				   error: NULL][NSFileSize] unsignedLongLongValue];
	MAD_PASS(before > 0ULL, "the write sits in the WAL before the checkpoint");

	BOOL checkpointed = [MADDatabaseSqlite3 checkpointStoreAtURL: databaseURL];
	MAD_PASS(checkpointed, "the checkpoint completes while the writer is still open");

	unsigned long long after = [[[NSFileManager defaultManager] attributesOfItemAtPath: walURL.path
																				  error: NULL][NSFileSize] unsignedLongLongValue];
	MAD_PASS(after == 0ULL, "TRUNCATE resets the WAL to zero bytes");

	sqlite3_close(database);
	removeTempDirectory(tempDirectory);
}

static void testConnectWithConnectionToMissingFileDoesNotCreateZeroByteFile(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *missingURL = [tempDirectory URLByAppendingPathComponent:@"missing_source.sqlite3"];
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:missingURL];
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	database.databaseConnection = connection;

	NSError *error = nil;
	id handle = [database connectWithConnection:connection credentals:nil connectionError:&error];
	MAD_PASS(handle == nil, "connectWithConnection returns nil for a missing source file");
	MAD_PASS(error != nil, "connectWithConnection populates error for a missing source file");
	MAD_PASS_EQUAL(error.domain, MADDatabaseSqlite3ErrorDomain, "error domain is MADDatabaseSqlite3ErrorDomain");
	MAD_PASS(error.code == MADDatabaseSqlite3ErrorFileNotFound, "error code is MADDatabaseSqlite3ErrorFileNotFound");
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:missingURL.path],
			 "connectWithConnection must never create a 0-byte file at a missing source path");
	removeTempDirectory(tempDirectory);
}

static void testConnectWithConnectionRemovesPreExistingZeroByteArtifact(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *zeroURL = [tempDirectory URLByAppendingPathComponent:@"zero_artifact.sqlite3"];
	[[NSData data] writeToURL:zeroURL atomically:YES];
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath:zeroURL.path], "0-byte artifact exists before connect");

	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:zeroURL];
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	database.databaseConnection = connection;

	NSError *error = nil;
	id handle = [database connectWithConnection:connection credentals:nil connectionError:&error];
	MAD_PASS(handle == nil, "connectWithConnection rejects 0-byte artifact");
	MAD_PASS(error != nil && error.code == MADDatabaseSqlite3ErrorFileNotFound, "0-byte artifact reports FileNotFound");
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:zeroURL.path],
			 "0-byte artifact is removed from disk");
	removeTempDirectory(tempDirectory);
}

static void testDecimalCompareScalarIsExactNullSafeAndRejectsMalformedText(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"test.sqlite"];
	MADDatabaseSqlite3 *database = makeOpenDatabase(databaseURL);
	sqlite3 *handle = (sqlite3 *)[database databaseHandle];
	MAD_PASS(handle != NULL, "the open database has a handle");
	MAD_PASS(sqlite3_exec(handle,
		"CREATE TABLE decimal_compare (id INTEGER, a TEXT, b TEXT);"
		"INSERT INTO decimal_compare VALUES "
		"(1, '40.00', '40'), (2, '2', '10'), (3, '-10', '2'), "
		"(4, '0.1', '0.10'), (5, '-0.00', '0'), "
		"(6, '12345678901234567890123456789012345678', '12345678901234567890123456789012345677'), "
		"(7, NULL, '1');",
		NULL, NULL, NULL) == SQLITE_OK, "the decimal compare fixture is created");

	sqlite3_stmt *statement = NULL;
	MAD_PASS(sqlite3_prepare_v2(handle,
		"SELECT id, mad_decimal_compare(a, b) FROM decimal_compare ORDER BY id", -1, &statement, NULL) == SQLITE_OK,
		"the decimal compare query prepares");
	NSArray<NSNumber *> *expected = @[@0, @(-1), @(-1), @0, @0, @1];
	for (NSUInteger i = 0; i < expected.count; i++) {
		MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "the compare row is present");
		MAD_PASS_EQUAL(@(sqlite3_column_int(statement, 1)), expected[i], "the exact decimal comparison matches");
	}
	MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "the NULL row is present");
	MAD_PASS(sqlite3_column_type(statement, 1) == SQLITE_NULL, "NULL operand yields NULL");
	MAD_PASS(sqlite3_step(statement) == SQLITE_DONE, "the compare query ends");
	sqlite3_finalize(statement);

	for (NSString *malformed in @[@"not-a-number", @""]) {
		MAD_PASS(sqlite3_prepare_v2(handle, "SELECT mad_decimal_compare(?, '1')", -1, &statement, NULL) == SQLITE_OK,
				 "the malformed compare query prepares");
		sqlite3_bind_text(statement, 1, malformed.UTF8String, -1, SQLITE_TRANSIENT);
		MAD_PASS(sqlite3_step(statement) == SQLITE_ERROR, "malformed decimal text is refused");
		MAD_PASS([@(sqlite3_errmsg(handle)) containsString:@"exact decimal"],
				 "the error describes the decimal failure");
		sqlite3_finalize(statement);
	}

	MAD_PASS(sqlite3_prepare_v2(handle, "SELECT mad_decimal_compare(40, 40.0)", -1, &statement, NULL) == SQLITE_OK,
			 "the numeric compare query prepares");
	MAD_PASS(sqlite3_step(statement) == SQLITE_ROW, "the numeric compare returns a row");
	MAD_PASS(sqlite3_column_int(statement, 0) == 0, "integer and real operands compare numerically");
	sqlite3_finalize(statement);
	removeTempDirectory(tempDirectory);
}

#pragma mark - Bound parameters

static void testExecuteSQLWithParametersBindsExactValues(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"params.sqlite"];
	MADDatabaseSqlite3 *database = makeOpenDatabase(databaseURL);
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
	MAD_PASS(ok, "the parameterized select succeeds");
	MAD_PASS(error == nil, "no error is reported");
	MAD_PASS(recorder.rows.count == (NSUInteger)1, "one row is returned");
	NSDictionary *row = recorder.rows[0];
	MAD_PASS_EQUAL(row[@"i"], @(LLONG_MIN), "minimum 64-bit integer is exact");
	MAD_PASS_EQUAL(row[@"d"], @"12345678901234.123456789012345678", "exact decimal text is bound");
	MAD_PASS_EQUAL(row[@"t"], text, "unicode text is bound");
	MAD_PASS_EQUAL(row[@"b"], @1, "boolean binds as 1");
	MAD_PASS_EQUAL(row[@"n"], [NSNull null], "null is bound as SQL NULL");
	MAD_PASS_EQUAL(row[@"day"], @"2026-02-28", "date text is bound");
	MAD_PASS_EQUAL(row[@"at"], @"23:59:59.125", "time text is bound");
	MAD_PASS_EQUAL(row[@"ts"], @"2026-02-28T23:59:59.125", "timestamp text is bound");
	MAD_PASS_EQUAL(row[@"tz"], @"2026-02-28T23:59:59+05:30", "timestamptz text is bound");
	removeTempDirectory(tempDirectory);
}

static void testExecuteSQLWithParametersFiltersRepeatedAndRejectsBadBindings(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"params.sqlite"];
	MADDatabaseSqlite3 *database = makeOpenDatabase(databaseURL);
	sqlite3 *ddl = NULL;
	MAD_PASS(sqlite3_open(databaseURL.path.UTF8String, &ddl) == SQLITE_OK, "ddl opens");
	MAD_PASS(sqlite3_exec(ddl,
		"CREATE TABLE items(id INTEGER, label TEXT);"
		"INSERT INTO items VALUES (1,'a'),(2,'b'),(3,'c');", NULL, NULL, NULL) == SQLITE_OK, "items table prepared");
	sqlite3_close(ddl);

	MADWritePortRecorder *recorder = [[MADWritePortRecorder alloc] init];
	NSError *error = nil;
	BOOL ok = [database executeSQL: @"SELECT id FROM items WHERE id >= ? AND id < ? AND label <> ? ORDER BY id ASC"
					withParameters: @[[MADDatabaseParameter integerParameterWithValue: 1],
									  [MADDatabaseParameter integerParameterWithValue: 3],
									  [MADDatabaseParameter textParameterWithValue: @"b"]]
						 fieldKeys: @[@"id"]
					  onConnection: nil
				   intoResultTable: recorder
						 withError: &error];
	MAD_PASS(ok, "repeated-placeholder filter succeeds");
	MAD_PASS(recorder.rows.count == (NSUInteger)1, "one row matches the filter");
	MAD_PASS_EQUAL(recorder.rows[0][@"id"], @1, "parameter order is preserved");

	MADWritePortRecorder *mismatch = [[MADWritePortRecorder alloc] init];
	error = nil;
	BOOL mismatchOK = [database executeSQL: @"SELECT ? AS one, ? AS two"
					 withParameters: @[[MADDatabaseParameter integerParameterWithValue: 987654]]
						  fieldKeys: @[@"one", @"two"]
					   onConnection: nil
					intoResultTable: mismatch
						  withError: &error];
	MAD_PASS(!mismatchOK, "placeholder count mismatch fails");
	MAD_PASS(error != nil, "mismatch reports an error");
	MAD_PASS_EQUAL(error.domain, MADDatabaseSqlite3ErrorDomain, "mismatch uses the driver domain");
	MAD_PASS([error.localizedFailureReason rangeOfString: @"987654"].location == NSNotFound,
			 "mismatch diagnostic does not include the value");

	MADWritePortRecorder *nul = [[MADWritePortRecorder alloc] init];
	error = nil;
	MAD_PASS(![database executeSQL: @"SELECT ? AS v"
					 withParameters: @[[MADDatabaseParameter textParameterWithValue: @"SECRETNUL\0tail"]]
						  fieldKeys: @[@"v"]
					   onConnection: nil
					intoResultTable: nul
						  withError: &error], "embedded NUL text is rejected");
	MAD_PASS(error != nil, "NUL rejection reports an error");
	MAD_PASS([error.localizedDescription rangeOfString: @"SECRETNUL"].location == NSNotFound,
			 "NUL error does not echo the value");

	unichar lone = 0xD800;
	NSString *badText = [NSString stringWithCharacters: &lone length: 1];
	BOOL surrogateConstructible = badText != nil &&
		[badText lengthOfBytesUsingEncoding: NSUTF8StringEncoding] == 0;
	if (surrogateConstructible) {
		MADWritePortRecorder *invalid = [[MADWritePortRecorder alloc] init];
		error = nil;
		MAD_PASS(![database executeSQL: @"SELECT ? AS v"
						 withParameters: @[[MADDatabaseParameter textParameterWithValue: badText]]
							  fieldKeys: @[@"v"]
						   onConnection: nil
						intoResultTable: invalid
							  withError: &error], "invalid UTF-8 text is rejected");
		MAD_PASS(error != nil, "invalid UTF-8 reports an error");
	} else {
		MAD_NEED_IF(NO, @"GNUstep NSString cannot represent an unpaired surrogate as invalid UTF-8; covered on Apple");
	}

	MADWritePortRecorder *after = [[MADWritePortRecorder alloc] init];
	error = nil;
	MAD_PASS([database executeSQL: @"SELECT id FROM items WHERE id = ?"
				   withParameters: @[[MADDatabaseParameter integerParameterWithValue: 2]]
						fieldKeys: @[@"id"]
					 onConnection: nil
				  intoResultTable: after
						withError: &error], "a later parameterized select succeeds");
	MAD_PASS(error == nil, "the failed bind left no error behind");
	MAD_PASS(after.rows.count == (NSUInteger)1, "the later query returns one row");
	MAD_PASS_EQUAL(after.rows[0][@"id"], @2, "the later query binds its parameter");
	removeTempDirectory(tempDirectory);
}

static void testExecuteSQLWithParametersCancellationStopsTheStatement(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"params.sqlite"];
	MADDatabaseSqlite3 *database = makeOpenDatabase(databaseURL);
	[database setQueryCancellationCheck:^BOOL { return YES; }];
	MADWritePortRecorder *recorder = [[MADWritePortRecorder alloc] init];
	NSError *error = nil;
	NSDate *start = [NSDate date];
	BOOL ok = [database executeSQL:
		@"WITH RECURSIVE c(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM c WHERE x < 5000000) SELECT COUNT(*) AS n FROM c WHERE ? = 1"
					withParameters: @[[MADDatabaseParameter integerParameterWithValue: 1]]
						 fieldKeys: @[@"n"]
					  onConnection: nil
				   intoResultTable: recorder
						 withError: &error];
	NSTimeInterval elapsed = -[start timeIntervalSinceNow];
	MAD_PASS(!ok, "a cancelled parameterized select fails");
	MAD_PASS(error != nil, "cancellation reports an error");
	MAD_PASS(elapsed < 4.0, "cancellation returns promptly");
	[database setQueryCancellationCheck:nil];
	MADWritePortRecorder *after = [[MADWritePortRecorder alloc] init];
	error = nil;
	MAD_PASS([database executeSQL: @"SELECT ? AS v"
				   withParameters: @[[MADDatabaseParameter integerParameterWithValue: 7]]
						fieldKeys: @[@"v"]
					 onConnection: nil
				  intoResultTable: after
						withError: &error], "the session answers after cancellation");
	MAD_PASS_EQUAL(after.rows[0][@"v"], @7, "the later query returns its value");
	removeTempDirectory(tempDirectory);
}

static void testExecuteSQLIntoFastTablePreservesMixedTypesAndNonFiniteValidation(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"mixed.sqlite"];
	sqlite3 *db = NULL;
	MAD_PASS(sqlite3_open(databaseURL.path.UTF8String, &db) == SQLITE_OK, "mixed fixture opens");
	const char *ddl =
		"CREATE TABLE sample (id INTEGER, name TEXT, amount NUMERIC(14,2), ratio REAL, note TEXT);"
		"INSERT INTO sample VALUES (1, 'alice', 12.50, 1.5, NULL);"
		"INSERT INTO sample VALUES (2, '', -3.25, NULL, 'NaN');"
		"INSERT INTO sample VALUES (NULL, 'tail', 0, -2.5, 'Infinity');"
		"CREATE TABLE nonfinite (v REAL);"
		"INSERT INTO nonfinite VALUES (1e999);"
		"CREATE TABLE bad_decimal (amount TEXT MAD_DECIMAL);"
		"INSERT INTO bad_decimal VALUES ('1.2.3');";
	MAD_PASS(sqlite3_exec(db, ddl, NULL, NULL, NULL) == SQLITE_OK, "mixed fixture is created");
	sqlite3_close(db);

	MADDatabaseSqlite3 *database = makeOpenDatabase(databaseURL);
	MADArrayCachingDirectoryDouble *cacheDouble = [[MADArrayCachingDirectoryDouble alloc] init];
	cacheDouble.directory = tempDirectory;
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
	MAD_PASS(success, "mixed projection failed: %s", [[error description] UTF8String]);
	MAD_PASS([table numberOfRows] == (NSUInteger)3, "the fast table has all three rows");
	MAD_PASS([table numberOfColumns] == (NSUInteger)5, "the fast table has all five columns");
	MAD_PASS(table.columns[table.columnKeys[0]].type == MADDataTypeInteger, "id is Integer");
	MAD_PASS(table.columns[table.columnKeys[1]].type == MADDataTypeString, "name is String");
	MAD_PASS(table.columns[table.columnKeys[2]].type == MADDataTypeNumber, "amount is Number");
	MAD_PASS(table.columns[table.columnKeys[3]].type == MADDataTypeDouble, "ratio is Double");
	MAD_PASS(table.columns[table.columnKeys[4]].type == MADDataTypeString, "note is String");

	NSDictionary *row0 = [table objectAtRow:0];
	NSDictionary *row1 = [table objectAtRow:1];
	NSDictionary *row2 = [table objectAtRow:2];
	MAD_PASS_EQUAL(row0[@"id"], @1, "first row id");
	MAD_PASS_EQUAL(row0[@"name"], @"alice", "first row name");
	MAD_PASS([row0[@"amount"] doubleValue] == 12.5, "first row amount preserves its value");
	MAD_PASS([row0[@"ratio"] doubleValue] == 1.5, "first row ratio preserves its value");
	MAD_PASS(row0[@"note"] == [NSNull null], "first row SQL NULL stays NULL");
	MAD_PASS_EQUAL(row1[@"id"], @2, "second row id");
	MAD_PASS_EQUAL(row1[@"name"], @"", "second row empty string stays empty, not NULL");
	MAD_PASS([row1[@"amount"] doubleValue] == -3.25, "second row negative amount");
	MAD_PASS(row1[@"ratio"] == [NSNull null], "second row NULL ratio");
	MAD_PASS_EQUAL(row1[@"note"], @"NaN", "non-numeric text keeps its token");
	MAD_PASS(row2[@"id"] == [NSNull null], "third row NULL id");
	MAD_PASS_EQUAL(row2[@"name"], @"tail", "third row name");
	MAD_PASS([row2[@"amount"] doubleValue] == 0.0, "third row zero amount");
	MAD_PASS([row2[@"ratio"] doubleValue] == -2.5, "third row ratio");
	MAD_PASS_EQUAL(row2[@"note"], @"Infinity", "non-numeric text keeps its token");

	NSString *detail = nil;
	BOOL incomplete = NO;
	BOOL handled = NO;
	BOOL found = [table containsNonFiniteNumericValueWithDetail:&detail incomplete:&incomplete handled:&handled];
	MAD_PASS(handled, "the fast table validation handles the mixed result");
	MAD_PASS(!found, "finite numeric columns pass validation");
	MAD_PASS(!incomplete, "the mixed result scan completes");
	MAD_PASS(detail == nil, "no non-finite detail for the mixed result");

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
	MAD_PASS(!success, "a non-finite source value is refused before binding, not stored as NULL or infinity");
	MAD_PASS(error != nil && [error.domain isEqualToString:MADDatabaseSqlite3ErrorDomain] &&
			 error.code == MADDatabaseSqlite3ErrorValueUnrepresentable,
			 "the non-finite value carries the unrepresentable error");
	MAD_PASS([nonfiniteTable numberOfRows] == (NSUInteger)0, "the refused row is not staged");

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
	MAD_PASS(!success, "a malformed exact decimal is refused during insert");
	MAD_PASS(error != nil && [error.domain isEqualToString:MADDatabaseSqlite3ErrorDomain] &&
			 error.code == MADDatabaseSqlite3ErrorValueUnrepresentable,
			 "the malformed decimal carries the unrepresentable error");
	removeTempDirectory(tempDirectory);
}

static MADDatabaseDataBinding *MADDatabaseTestMalformedBinding(MADDataType datatype, id value, NSUInteger fieldIndex) {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString
																			fieldIndex:fieldIndex
																				value:@"seed"];
	[binding setValue:value forKey:@"value"];
	[binding setValue:@(datatype) forKey:@"datatype"];
	return binding;
}

static void testExecuteSQLRejectsMalformedBinaryBindingsAndWrongCount(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"test.sqlite"];
	MADDatabaseSqlite3 *database = makeOpenDatabase(databaseURL);
	sqlite3 *handle = (sqlite3 *)database.databaseHandle;
	MAD_PASS(sqlite3_exec(handle, "CREATE TABLE triples (a, b, c);", NULL, NULL, NULL) == SQLITE_OK,
			 "the triples table is created");
	MADWritePortRecorder *recorder = [[MADWritePortRecorder alloc] init];
	for (NSUInteger target = 0; target < 3; target++) {
		NSMutableArray<MADDatabaseDataBinding *> *bindings = [NSMutableArray array];
		NSString *secret = [NSString stringWithFormat:@"SECRET_CALLER_%lu", (unsigned long)target];
		for (NSUInteger index = 0; index < 3; index++) {
			MADDatabaseDataBinding *binding = index == target
				? MADDatabaseTestMalformedBinding(MADDataTypeInteger, secret, index)
				: [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:index value:@(index + 10)];
			[bindings addObject:binding];
		}
		NSError *error = nil;
		BOOL success = [database executeSQL:@"INSERT INTO triples (a, b, c) VALUES (?, ?, ?)"
								  fieldKeys:@[]
							   onConnection:nil
							intoResultTable:recorder
							 transactionSet:NO
							 returnsResults:NO
							binaryBindings:bindings
								  withError:&error];
		MAD_PASS(!success, "a malformed binary binding fails the statement");
		MAD_PASS(error != nil && [error.domain isEqualToString:MADDatabaseSqlite3ErrorDomain] &&
				 error.code == MADDatabaseSqlite3ErrorValueUnrepresentable,
				 "the malformed binding reports the unrepresentable error");
		NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
		MAD_PASS([underlying.domain isEqualToString:MADDatabaseDataBindingErrorDomain] &&
				 underlying.code == MADDatabaseDataBindingErrorMalformedValuePairing,
				 "the underlying error is the canonical pairing error");
		NSString *columnPrefix = [NSString stringWithFormat:@"Column %lu", (unsigned long)target + 1];
		MAD_PASS([underlying.localizedFailureReason containsString:columnPrefix], "the error names the column");
		MAD_PASS([underlying.localizedFailureReason containsString:@"Integer"], "the error names the type");
		MAD_PASS([underlying.localizedFailureReason containsString:@"NSString"], "the error names the value class");
		MAD_PASS(![underlying.localizedFailureReason containsString:secret], "the error does not echo the value");
	}
	sqlite3_stmt *count = NULL;
	if (sqlite3_prepare_v2(handle, "SELECT COUNT(*) FROM triples;", -1, &count, NULL) == SQLITE_OK) {
		MAD_PASS(sqlite3_step(count) == SQLITE_ROW && sqlite3_column_int64(count, 0) == 0,
				 "no partially bound statement executed");
		sqlite3_finalize(count);
	}
	NSArray<MADDatabaseDataBinding *> *shortBindings = @[
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@999],
	];
	NSError *error = nil;
	BOOL success = [database executeSQL:@"INSERT INTO triples (a, b, c) VALUES (?, ?, ?)"
							  fieldKeys:@[]
						   onConnection:nil
						intoResultTable:recorder
						 transactionSet:NO
						 returnsResults:NO
						binaryBindings:shortBindings
							  withError:&error];
	MAD_PASS(!success, "a binding count mismatch is refused");
	MAD_PASS(error != nil && error.code == MADDatabaseSqlite3ErrorExecuteFailed &&
			 [error.localizedFailureReason containsString:@"3 parameter placeholders for 1 bound values"],
			 "the mismatch reports the placeholder and binding counts");
	removeTempDirectory(tempDirectory);
}

static void testExecuteSQLBulkStatementRetriesWithoutStaleBindingsOrNull(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"test.sqlite"];
	MADDatabaseSqlite3 *database = makeOpenDatabase(databaseURL);
	sqlite3 *handle = (sqlite3 *)database.databaseHandle;
	MAD_PASS(sqlite3_exec(handle, "CREATE TABLE pairs (a, b, c);", NULL, NULL, NULL) == SQLITE_OK,
			 "the pairs table is created");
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
	MAD_PASS(!success, "the malformed middle binding fails the bulk statement");
	MAD_PASS(error != nil && error.code == MADDatabaseSqlite3ErrorValueUnrepresentable,
			 "the bulk statement reports the unrepresentable error");
	MAD_PASS(![error.localizedFailureReason containsString:@"SECRET_STALE"], "the bulk error does not echo the value");

	NSArray<MADDatabaseDataBinding *> *fresh1 = @[
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@7],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:1 value:@8],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:2 value:@9],
	];
	error = nil;
	success = [database executeSQL:@"INSERT INTO pairs (a, b, c) VALUES (?, ?, ?)"
						  fieldKeys:@[]
					   onConnection:nil
					intoResultTable:recorder
					 transactionSet:YES
					 returnsResults:NO
					binaryBindings:fresh1
						  withError:&error];
	MAD_PASS(success, "retry on the reused bulk statement succeeds: %s", [[error description] UTF8String]);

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
	MAD_PASS(!success, "a malformed last binding after a success is refused");

	NSArray<MADDatabaseDataBinding *> *shortBindings = @[
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@999],
	];
	error = nil;
	success = [database executeSQL:@"INSERT INTO pairs (a, b, c) VALUES (?, ?, ?)"
						  fieldKeys:@[]
					   onConnection:nil
					intoResultTable:recorder
					 transactionSet:YES
					 returnsResults:NO
					binaryBindings:shortBindings
						  withError:&error];
	MAD_PASS(!success, "a wrong binding count on the reused statement is refused");

	NSArray<MADDatabaseDataBinding *> *fresh2 = @[
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@13],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:1 value:@14],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:2 value:@15],
	];
	error = nil;
	success = [database executeSQL:@"INSERT INTO pairs (a, b, c) VALUES (?, ?, ?)"
						  fieldKeys:@[]
					   onConnection:nil
					intoResultTable:recorder
					 transactionSet:YES
					 returnsResults:NO
					binaryBindings:fresh2
						  withError:&error];
	MAD_PASS(success, "the second retry succeeds: %s", [[error description] UTF8String]);

	sqlite3_stmt *statement = NULL;
	NSMutableArray<NSArray<NSNumber *> *> *rows = [NSMutableArray array];
	if (sqlite3_prepare_v2(handle, "SELECT a, b, c FROM pairs ORDER BY rowid;", -1, &statement, NULL) == SQLITE_OK) {
		while (sqlite3_step(statement) == SQLITE_ROW) {
			MAD_PASS(sqlite3_column_type(statement, 0) == SQLITE_INTEGER &&
					 sqlite3_column_type(statement, 1) == SQLITE_INTEGER &&
					 sqlite3_column_type(statement, 2) == SQLITE_INTEGER,
					 "the stored columns are integer values, never fabricated NULL");
			[rows addObject:@[@(sqlite3_column_int64(statement, 0)),
							  @(sqlite3_column_int64(statement, 1)),
							  @(sqlite3_column_int64(statement, 2))]];
		}
		sqlite3_finalize(statement);
	}
	MAD_PASS_EQUAL(rows, (@[ @[@7, @8, @9], @[@13, @14, @15] ]), "only completely bound rows exist");
	removeTempDirectory(tempDirectory);
}

MAD_TEST_MAIN("MADDatabaseSqlite3DatabaseTests",
	MAD_TEST(testDatabaseHandleNilBeforeOpen),
	MAD_TEST(testOpenDatabaseCreatesHandleAndFile),
	MAD_TEST(testOpenDatabaseWithFlags),
	MAD_TEST(testIdentifier),
	MAD_TEST(testTableExist),
	MAD_TEST(testInstanceSafeIdentifiers),
	MAD_TEST(testArrayCachingLifecycle),
	MAD_TEST(testArrayCachingObjectAtIndexedSubscript),
	MAD_TEST(testArrayCachingOutOfRangeReturnsNil),
	MAD_TEST(testArrayCachingRemoveAllObjects),
	MAD_TEST(testArrayCachingIsEmptyAndCountForEmpty),
	MAD_TEST(testArrayCachingRepeatedReadsReturnTheCachedObject),
	MAD_TEST(testDataTableObjectEnumerator),
	MAD_TEST(testDataTableSingleColumnEnumerator),
	MAD_TEST(testNewSafeLiteralProducesAValueSQLiteWillRead),
	MAD_TEST(testDataTableFastTableName),
	MAD_TEST(testDataTableFastRoundTrip),
	MAD_TEST(testLoadWithPlistDiscardsACacheUrlWhoseDirectoryIsGone),
	MAD_TEST(testLoadWithPlistKeepsACacheUrlWhoseDirectoryIsPresent),
	MAD_TEST(testLoadWithPlistFailsWhenTheRowFileIsMissingWithoutCreatingIt),
	MAD_TEST(testCopyPlistStoresTheCacheFileNameNotAnAbsoluteUrl),
	MAD_TEST(testLoadWithPlistResolvesAStoredFileNameInTheDirectoryInUseNow),
	MAD_TEST(testLoadWithPlistAllowsEmptyRowFileForZeroRowLegacyCache),
	MAD_TEST(testDriverFillsAWritePortWithNoDataTableBehindIt),
	MAD_TEST(testDriverZeroRowSelectCreatesTheResultTable),
	MAD_TEST(testTypedColumnWithNullFirstValueKeepsItsDeclaredType),
	MAD_TEST(testUntypedExpressionUsesTheRuntimeTypeAndTheEmptyFallback),
	MAD_TEST(testProjectionMismatchLeavesTheDestinationUntouched),
	MAD_TEST(testRepeatRefreshFromNonemptyToEmptyReplacesTheRowsAndColumns),
	MAD_TEST(testCurrentProjectionDeclaredTypeBeatsTheCachedType),
	MAD_TEST(testPrepareAndStepErrorsAreDistinguishedFromSQLiteDone),
	MAD_TEST(testCheckpointStoreAtURLFoldsTheWal),
	MAD_TEST(testConnectWithConnectionToMissingFileDoesNotCreateZeroByteFile),
	MAD_TEST(testConnectWithConnectionRemovesPreExistingZeroByteArtifact),
	MAD_TEST(testDecimalCompareScalarIsExactNullSafeAndRejectsMalformedText),
	MAD_TEST(testExecuteSQLWithParametersBindsExactValues),
	MAD_TEST(testExecuteSQLWithParametersFiltersRepeatedAndRejectsBadBindings),
	MAD_TEST(testExecuteSQLWithParametersCancellationStopsTheStatement),
	MAD_TEST(testExecuteSQLIntoFastTablePreservesMixedTypesAndNonFiniteValidation),
	MAD_TEST(testExecuteSQLRejectsMalformedBinaryBindingsAndWrongCount),
	MAD_TEST(testExecuteSQLBulkStatementRetriesWithoutStaleBindingsOrNull));
