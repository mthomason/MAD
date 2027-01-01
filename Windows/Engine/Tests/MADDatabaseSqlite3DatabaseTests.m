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
#import <MADFoundation/MADPrivateStorage.h>
#import <MADFoundation/MADURLFactory.h>

#import <MADSqlite3/MADDatabaseSqlite3.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>
#import <MADSqlite3/MADArrayCaching.h>
#import <MADSqlite3/MADLayoutRecord.h>
#import <MADSqlite3/MADDataTableFast.h>
#import <MADSqlite3/MADDataTableObjectEnumerator.h>
#import <MADSqlite3/MADDataTableSingleColumnEnumerator.h>

#import <MADFoundation/MADCacheProtocol.h>
#import <MADFoundation/MADDataTable.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADAPI/MADQuery.h>
#import <MADAPI/MADDatabaseDataBinding.h>
#import <MADAPI/MADConnectionsPropertiesProtocol.h>
#include <limits.h>
#include <string.h>
#include <errno.h>
#include <stdlib.h>
#if defined(_WIN32)
#include <windows.h>
#include <aclapi.h>
#include <sddl.h>
#else
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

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

// Error-reporting dictionary writer: the row loop uses this selector when a
// destination implements it (publication sinks do).
@interface MADErrorWritePortRecorder : MADWritePortRecorder
@end

@implementation MADErrorWritePortRecorder

- (BOOL)addRowWithDataForFieldKeys:(NSDictionary<NSString *, id> *)row
							 error:(NSError * __autoreleasing *)error {
	[self.callLog addObject:@"addRowWithDataForFieldKeys:error:"];
	[self.rows addObject:row];
	if (error != NULL) *error = nil;
	return YES;
}

@end

#pragma mark - Fixture helpers

// BUG-112 source-file fixtures.  These inspect the platform's 64-bit length
// and kind directly so the assertions also cover files above 2 GiB without
// depending on Foundation's attributes path.
static BOOL MADSourceTestInspectPath(NSString *path, BOOL *outExists, BOOL *outRegular, unsigned long long *outLength) {
	if (outExists != NULL) *outExists = NO;
	if (outRegular != NULL) *outRegular = NO;
	if (outLength != NULL) *outLength = 0;
#if defined(_WIN32)
	const char *utf8 = path.UTF8String;
	if (utf8 == NULL) return NO;
	int wideCount = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (wideCount <= 0) return NO;
	wchar_t *wide = (wchar_t *)malloc(sizeof(wchar_t) * (size_t)wideCount);
	if (wide == NULL) return NO;
	if (MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, wideCount) <= 0) { free(wide); return NO; }
	WIN32_FILE_ATTRIBUTE_DATA data;
	memset(&data, 0, sizeof(data));
	BOOL ok = GetFileAttributesExW(wide, GetFileExInfoStandard, &data);
	free(wide);
	if (!ok) return NO;
	if (outExists != NULL) *outExists = YES;
	if (outRegular != NULL) {
		*outRegular = ((data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) == 0 &&
					   (data.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) == 0) ? YES : NO;
	}
	if (outLength != NULL) {
		*outLength = ((unsigned long long)data.nFileSizeHigh << 32) | (unsigned long long)data.nFileSizeLow;
	}
	return YES;
#else
	struct stat st;
	memset(&st, 0, sizeof(st));
	if (path.length == 0 || stat(path.fileSystemRepresentation, &st) != 0) return NO;
	if (outExists != NULL) *outExists = YES;
	if (outRegular != NULL) *outRegular = S_ISREG(st.st_mode) ? YES : NO;
	if (outLength != NULL) *outLength = (unsigned long long)st.st_size;
	return YES;
#endif
}

static BOOL MADSourceTestCreateSparseFile(NSString *path, unsigned long long length) {
#if defined(_WIN32)
	const char *utf8 = path.UTF8String;
	if (utf8 == NULL) return NO;
	int wideCount = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (wideCount <= 0) return NO;
	wchar_t *wide = (wchar_t *)malloc(sizeof(wchar_t) * (size_t)wideCount);
	if (wide == NULL) return NO;
	if (MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, wideCount) <= 0) { free(wide); return NO; }
	HANDLE handle = CreateFileW(wide, GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE, NULL,
								CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, NULL);
	DWORD openError = (handle == INVALID_HANDLE_VALUE) ? GetLastError() : 0;
	free(wide);
	if (handle == INVALID_HANDLE_VALUE) { errno = (int)openError; return NO; }
	LARGE_INTEGER position;
	position.QuadPart = (LONGLONG)length;
	BOOL ok = SetFilePointerEx(handle, position, NULL, FILE_BEGIN) && SetEndOfFile(handle);
	if (!ok) errno = (int)GetLastError();
	if (!CloseHandle(handle)) ok = NO;
	return ok ? YES : NO;
#else
	int descriptor = open(path.fileSystemRepresentation, O_CREAT | O_WRONLY | O_TRUNC, 0600);
	if (descriptor < 0) return NO;
	int result = ftruncate(descriptor, (off_t)length);
	int savedErrno = errno;
	if (close(descriptor) != 0 && result == 0) {
		result = -1;
		savedErrno = errno;
	}
	errno = savedErrno;
	return result == 0 ? YES : NO;
#endif
}

@interface MADSourceTestCredentials : NSObject <MADConnectionsPropertiesProtocol>
@property (nonatomic, copy, readwrite) NSString *host;
@property (nonatomic, copy, readwrite) NSString *database;
@end

@implementation MADSourceTestCredentials
@end

static NSURL *makeTempDirectory(void) {
	NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
	NSURL *directory = [NSURL fileURLWithPath:path isDirectory:YES];
	[[NSFileManager defaultManager] createDirectoryAtURL:directory
							 withIntermediateDirectories:YES
											  attributes:nil
												   error:nil];
	return directory;
}


static unsigned short MADCorrectionPosixMode(NSString *path) {
#if defined(_WIN32)
	(void)path;
	return 0;
#else
	NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL];
	return (unsigned short)([attributes[NSFilePosixPermissions] unsignedShortValue] & 0777);
#endif
}


#if defined(_WIN32)
static BOOL MADCorrectionAddEveryoneAccess(NSString *path, BOOL isDirectory) {
	const char *utf8 = path.UTF8String;
	if (utf8 == NULL) return NO;
	int length = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (length <= 0) return NO;
	wchar_t *wide = calloc((size_t)length, sizeof(wchar_t));
	if (wide == NULL) return NO;
	MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, length);
	PSECURITY_DESCRIPTOR descriptor = NULL;
	PSID owner = NULL;
	PACL dacl = NULL;
	DWORD status = GetNamedSecurityInfoW(wide, SE_FILE_OBJECT,
		OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
		&owner, NULL, &dacl, NULL, &descriptor);
	if (status != ERROR_SUCCESS) { free(wide); return NO; }
	BYTE sidBuffer[SECURITY_MAX_SID_SIZE];
	PSID everyone = sidBuffer;
	DWORD sidSize = (DWORD)sizeof(sidBuffer);
	BOOL ok = CreateWellKnownSid(WinWorldSid, NULL, everyone, &sidSize) != 0;
	PACL newDACL = NULL;
	if (ok) {
		EXPLICIT_ACCESS_W entry;
		memset(&entry, 0, sizeof(entry));
		entry.grfAccessPermissions = FILE_ALL_ACCESS;
		entry.grfAccessMode = GRANT_ACCESS;
		entry.grfInheritance = isDirectory ? (OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE) : NO_INHERITANCE;
		entry.Trustee.TrusteeForm = TRUSTEE_IS_SID;
		entry.Trustee.TrusteeType = TRUSTEE_IS_WELL_KNOWN_GROUP;
		entry.Trustee.ptstrName = (LPWSTR)everyone;
		ok = SetEntriesInAclW(1, &entry, dacl, &newDACL) == ERROR_SUCCESS;
	}
	if (ok) {
		ok = SetNamedSecurityInfoW(wide, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION,
			NULL, NULL, newDACL, NULL) == ERROR_SUCCESS;
	}
	if (newDACL != NULL) LocalFree(newDACL);
	if (descriptor != NULL) LocalFree(descriptor);
	free(wide);
	return ok;
}
#endif

static void MADCorrectionPosixSetMode(NSString *path, unsigned short mode) {
#if !defined(_WIN32)
	(void)mode;
	[[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions: @(mode)} ofItemAtPath:path error:NULL];
#else
	(void)path;
	(void)mode;
#endif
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
		MAD_PASS(sqlite3_exec(handle, "CREATE TABLE t7 (c INTEGER);", NULL, NULL, NULL) == SQLITE_OK, "the fixture row table is created");
		sqlite3_close(handle);
	}
	NSError *protectError = nil;
	MAD_PASS([MADPrivateStorage prepareManagedFileAtURL: live createIfMissing: NO error: &protectError],
			 "the historical fixture row database is made owner-private: %s", [[protectError description] UTF8String]);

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

static void testLoadWithPlistRefusesHistoricalAbsoluteUrlOutsideNamespace(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSString *otherName = [NSString stringWithFormat:@"mad-historical-%@", NSUUID.UUID.UUIDString];
	NSURL *otherDirectory = [NSURL fileURLWithPath: [NSTemporaryDirectory() stringByAppendingPathComponent: otherName]
										isDirectory: YES];
	[[NSFileManager defaultManager] createDirectoryAtURL: otherDirectory withIntermediateDirectories: YES attributes: nil error: NULL];
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = tempDirectory;
	NSURL *unrelated = [otherDirectory URLByAppendingPathComponent:@"7.maddb" isDirectory:NO];
	sqlite3 *handle = NULL;
	MAD_PASS(sqlite3_open(unrelated.path.UTF8String, &handle) == SQLITE_OK, "unrelated row fixture opens");
	if (handle != NULL) {
		MAD_PASS(sqlite3_exec(handle, "CREATE TABLE t7 (c INTEGER);", NULL, NULL, NULL) == SQLITE_OK, "unrelated row fixture table");
		sqlite3_close(handle);
	}
	NSData *beforeBytes = [NSData dataWithContentsOfURL: unrelated];
#if !defined(_WIN32)
	unsigned short beforeMode = MADCorrectionPosixMode(unrelated.path);
#endif
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	table.cacheDelegate = delegate;
	NSMutableDictionary *plist = [[table copyPlist] mutableCopy];
	plist[@"urlFastCache"] = unrelated.absoluteString;
	MADDataTableFast *reloaded = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	reloaded.cacheDelegate = delegate;
	NSError *error = nil;
	MAD_PASS(![reloaded loadWithPlist: plist error: &error], "an absolute URL outside the current cache namespace is refused");
	MAD_PASS(error != nil, "escaping historical absolute URL reports an error");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL: unrelated], beforeBytes, "unrelated historical target bytes are unchanged");
#if !defined(_WIN32)
	unsigned short afterMode = MADCorrectionPosixMode(unrelated.path);
	MAD_PASS_EQUAL(@(afterMode), @(beforeMode), "unrelated historical target mode is unchanged");
#endif
	removeTempDirectory(tempDirectory);
	removeTempDirectory(otherDirectory);
}

static void testLoadWithPlistRefusesPermissiveHistoricalAbsoluteUrlInNamespace(void) {
	NSURL *tempDirectory = makeTempDirectory();
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = tempDirectory;
	NSURL *live = [tempDirectory URLByAppendingPathComponent:@"7.maddb" isDirectory:NO];
	sqlite3 *handle = NULL;
	MAD_PASS(sqlite3_open(live.path.UTF8String, &handle) == SQLITE_OK, "permissive historical fixture opens");
	if (handle != NULL) {
		MAD_PASS(sqlite3_exec(handle, "CREATE TABLE t7 (c INTEGER);", NULL, NULL, NULL) == SQLITE_OK, "permissive historical fixture table");
		sqlite3_close(handle);
	}
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	table.cacheDelegate = delegate;
	NSMutableDictionary *plist = [[table copyPlist] mutableCopy];
	plist[@"urlFastCache"] = live.absoluteString;
	MADDataTableFast *reloaded = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	reloaded.cacheDelegate = delegate;
#if !defined(_WIN32)
	[[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions: @0644} ofItemAtPath: live.path error: NULL];
	unsigned short beforeMode = MADCorrectionPosixMode(live.path);
#else
	MAD_PASS(MADCorrectionAddEveryoneAccess(tempDirectory.path, YES),
			 "permissive historical directory ACL fixture applied");
	MAD_PASS(MADCorrectionAddEveryoneAccess(live.path, NO),
			 "permissive historical fixture ACL applied");
#endif
	MAD_PASS(![MADPrivateStorage managedFileIsPrivateAtURL: live], "permissive historical fixture is not private at load time");
	NSError *error = nil;
	MAD_PASS(![reloaded loadWithPlist: plist error: &error], "a permissive historical absolute URL is validated read-only and refused");
	MAD_PASS(error != nil, "permissive historical absolute URL reports an error");
	MAD_PASS(![MADPrivateStorage managedFileIsPrivateAtURL: live], "historical absolute URL load did not tighten the file");
#if !defined(_WIN32)
	unsigned short afterLiveMode = MADCorrectionPosixMode(live.path);
	MAD_PASS_EQUAL(@(afterLiveMode), @(beforeMode), "permissive historical target mode unchanged");
#endif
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
		MAD_PASS(sqlite3_exec(handle, "CREATE TABLE t7 (c INTEGER);", NULL, NULL, NULL) == SQLITE_OK, "the fixture row table is created");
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

static void testConnectWithConnectionPreservesPreExistingZeroByteFile(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *zeroURL = [tempDirectory URLByAppendingPathComponent:@"zero_artifact.sqlite3"];
	[[NSData data] writeToURL:zeroURL atomically:YES];
	BOOL existsBefore = NO;
	BOOL regularBefore = NO;
	unsigned long long lengthBefore = 99;
	MAD_PASS(MADSourceTestInspectPath(zeroURL.path, &existsBefore, &regularBefore, &lengthBefore) &&
			 existsBefore && regularBefore && lengthBefore == 0,
			 "the 0-byte source file exists before connect");

	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:zeroURL];
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	database.databaseConnection = connection;

	NSError *error = nil;
	id handle = [database connectWithConnection:connection credentals:nil connectionError:&error];
	MAD_PASS(handle == nil, "connectWithConnection refuses a 0-byte source file");
	MAD_PASS(error != nil && [error.domain isEqualToString:MADDatabaseSqlite3ErrorDomain] &&
			 error.code == MADDatabaseSqlite3ErrorFileEmpty,
			 "the 0-byte source reports MADDatabaseSqlite3ErrorFileEmpty");
	MAD_PASS(error != nil && error.localizedFailureReason.length > 0, "the empty-source error explains the file was left in place");

	BOOL existsAfter = NO;
	BOOL regularAfter = NO;
	unsigned long long lengthAfter = 99;
	MAD_PASS(MADSourceTestInspectPath(zeroURL.path, &existsAfter, &regularAfter, &lengthAfter) &&
			 existsAfter && regularAfter && lengthAfter == 0,
			 "the 0-byte source file is preserved on disk");

	id nullHandle = [database connectWithConnection:connection credentals:nil connectionError:NULL];
	MAD_PASS(nullHandle == nil, "connectWithConnection refuses a 0-byte source with error:NULL");
	MAD_PASS(MADSourceTestInspectPath(zeroURL.path, &existsAfter, &regularAfter, &lengthAfter) &&
			 existsAfter && lengthAfter == 0,
			 "error:NULL refusal keeps the 0-byte source file");
	removeTempDirectory(tempDirectory);
}

static void testConnectWithConnectionPreservesDirectoryAtSourcePath(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *directoryURL = [tempDirectory URLByAppendingPathComponent:@"source_directory"];
	[[NSFileManager defaultManager] createDirectoryAtURL:directoryURL
							 withIntermediateDirectories:NO
											  attributes:nil
												   error:NULL];
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:directoryURL];
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	database.databaseConnection = connection;
	NSError *error = nil;
	id handle = [database connectWithConnection:connection credentals:nil connectionError:&error];
	MAD_PASS(handle == nil, "connectWithConnection refuses a directory source path");
	MAD_PASS(error != nil && error.code == MADDatabaseSqlite3ErrorConnectFailed,
			 "a directory source path reports ConnectFailed");
	BOOL isDirectory = NO;
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath:directoryURL.path isDirectory:&isDirectory] && isDirectory,
			 "a directory at the source path is preserved");
	removeTempDirectory(tempDirectory);
}

static void testConnectWithConnectionPreservesInvalidNonEmptySource(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *invalidURL = [tempDirectory URLByAppendingPathComponent:@"invalid_source.sqlite3"];
	NSMutableData *garbage = [NSMutableData dataWithLength:4096];
	memset(garbage.mutableBytes, 0x5A, garbage.length);
	MAD_PASS([garbage writeToURL:invalidURL atomically:YES], "the invalid nonempty source is written");

	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:invalidURL];
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	database.databaseConnection = connection;
	NSError *error = nil;
	id handle = [database connectWithConnection:connection credentals:nil connectionError:&error];
	if (handle == nil) {
		MAD_PASS(error != nil && (error.code == MADDatabaseSqlite3ErrorConnectFailed ||
								  error.code == MADDatabaseSqlite3ErrorExecuteFailed),
				 "an invalid nonempty source is refused without touching it");
	} else {
		MADWritePortRecorder *destination = [[MADWritePortRecorder alloc] init];
		NSError *queryError = nil;
		BOOL queried = [database executeSQL:@"SELECT name FROM sqlite_master WHERE type = 'table'"
								  fieldKeys:@[]
							   onConnection:nil
							intoResultTable:destination
							 transactionSet:NO
							returnsResults:YES
							binaryBindings:nil
								  withError:&queryError];
		MAD_PASS(!queried, "an invalid nonempty source fails its first query");
		MAD_PASS(queryError != nil && [queryError.domain isEqualToString:MADDatabaseSqlite3ErrorDomain] &&
				 queryError.code == MADDatabaseSqlite3ErrorExecuteFailed,
				 "the invalid source surfaces ExecuteFailed");
		NSString *detail = [NSString stringWithFormat:@"%@ %@", queryError.localizedDescription ?: @"",
							queryError.localizedFailureReason ?: @""];
		MAD_PASS([detail rangeOfString:@"not a database" options:NSCaseInsensitiveSearch].location != NSNotFound,
				 "the invalid source reports file is not a database");
		[database closeDatabaseConnectionIfOpen];
	}
	BOOL existsAfter = NO;
	BOOL regularAfter = NO;
	unsigned long long lengthAfter = 0;
	MAD_PASS(MADSourceTestInspectPath(invalidURL.path, &existsAfter, &regularAfter, &lengthAfter) &&
			 existsAfter && regularAfter && lengthAfter == garbage.length,
			 "the invalid nonempty source keeps its length");
	NSData *after = [NSData dataWithContentsOfURL:invalidURL];
	MAD_PASS(after != nil && [after isEqualToData:garbage], "the invalid nonempty source bytes are unchanged");
	removeTempDirectory(tempDirectory);
}

static void testConnectWithConnectionPreservesTwoGiBSizeBoundarySources(void) {
	const unsigned long long sizes[3] = { 2147483647ULL, 2147483648ULL, 2147483649ULL };
	NSURL *tempDirectory = makeTempDirectory();
	for (int index = 0; index < 3; index++) {
		NSURL *sparseURL = [tempDirectory URLByAppendingPathComponent:
			[NSString stringWithFormat:@"boundary_%d.sqlite3", index]];
		if (!MADSourceTestCreateSparseFile(sparseURL.path, sizes[index])) {
			MAD_PASS(0, "the sparse boundary fixture is created");
			continue;
		}
		BOOL exists = NO;
		BOOL regular = NO;
		unsigned long long length = 0;
		MAD_PASS(MADSourceTestInspectPath(sparseURL.path, &exists, &regular, &length) &&
				 exists && regular && length == sizes[index],
				 "the sparse boundary fixture has the requested length");

		MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:sparseURL];
		MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
		database.databaseConnection = connection;
		NSError *error = nil;
		id handle = [database connectWithConnection:connection credentals:nil connectionError:&error];
		MAD_PASS(handle != nil && error == nil,
				 "a boundary-size path is not misreported as missing or empty");
		if (index == 1 && handle != nil) {
			MADWritePortRecorder *destination = [[MADWritePortRecorder alloc] init];
			NSError *queryError = nil;
			BOOL queried = [database executeSQL:@"SELECT name FROM sqlite_master WHERE type = 'table'"
									  fieldKeys:@[]
								   onConnection:nil
								intoResultTable:destination
								 transactionSet:NO
								returnsResults:YES
								binaryBindings:nil
									  withError:&queryError];
			MAD_PASS(!queried && queryError != nil && queryError.code == MADDatabaseSqlite3ErrorExecuteFailed,
					 "a 2 GiB zero-filled file is invalid data, not a valid database");
		}
		[database closeDatabaseConnectionIfOpen];
		BOOL existsAfter = NO;
		BOOL regularAfter = NO;
		unsigned long long lengthAfter = 0;
		MAD_PASS(MADSourceTestInspectPath(sparseURL.path, &existsAfter, &regularAfter, &lengthAfter) &&
				 existsAfter && regularAfter && lengthAfter == sizes[index],
				 "the boundary-size source file is preserved with its exact length");
	}
	removeTempDirectory(tempDirectory);
}

static void testReadWriteSourceOpenOnMissingPathDoesNotCreateFile(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *missingURL = [tempDirectory URLByAppendingPathComponent:@"never_created.sqlite3"];
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:missingURL];
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	database.databaseConnection = connection;
	NSError *error = nil;
	BOOL readWriteOpened = [database openDatabaseWithFlags:(SQLITE_OPEN_READWRITE | SQLITE_OPEN_SHAREDCACHE | SQLITE_OPEN_FULLMUTEX)
													error:&error];
	MAD_PASS(!readWriteOpened && error != nil, "READWRITE without CREATE fails on a missing source");
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:missingURL.path],
			 "READWRITE without CREATE must not create a missing source");
	error = nil;
	BOOL readOnlyOpened = [database openDatabaseWithFlags:(SQLITE_OPEN_READONLY | SQLITE_OPEN_SHAREDCACHE | SQLITE_OPEN_FULLMUTEX)
												   error:&error];
	MAD_PASS(!readOnlyOpened && error != nil, "the READONLY fallback fails on a missing source");
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:missingURL.path],
			 "the READONLY fallback must not create a missing source");
	removeTempDirectory(tempDirectory);
}

static void testResolvedSourcePathPreservesZeroByteAndLargeCandidates(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *documentURL = [NSURL fileURLWithPath:[tempDirectory.path stringByAppendingPathComponent:@"Doc.mad"]];
	NSString *uniqueName = [NSString stringWithFormat:@"candidate-%@.sqlite3", [[NSUUID UUID] UUIDString]];

	NSURL *zeroURL = [tempDirectory URLByAppendingPathComponent:uniqueName];
	[[NSData data] writeToURL:zeroURL atomically:YES];
	MADSourceTestCredentials *zeroCredentials = [[MADSourceTestCredentials alloc] init];
	zeroCredentials.database = uniqueName;
	NSURL *zeroResolved = [MADDatabaseConnectionSqlite3 resolvedDatabaseURLForCredentials:zeroCredentials
																		   documentURL:documentURL];
	MAD_PASS(zeroResolved != nil && [zeroResolved.path isEqualToString:zeroURL.path],
			 "zero-byte candidate resolution keeps the expected fallback path");
	BOOL exists = NO;
	BOOL regular = NO;
	unsigned long long length = 99;
	MAD_PASS(MADSourceTestInspectPath(zeroURL.path, &exists, &regular, &length) && exists && length == 0,
			 "path resolution must not delete a zero-byte candidate");

	NSString *largeName = [NSString stringWithFormat:@"large-%@.sqlite3", [[NSUUID UUID] UUIDString]];
	NSURL *largeURL = [tempDirectory URLByAppendingPathComponent:largeName];
	if (MADSourceTestCreateSparseFile(largeURL.path, 2147483649ULL)) {
		MADSourceTestCredentials *largeCredentials = [[MADSourceTestCredentials alloc] init];
		largeCredentials.database = largeName;
		NSURL *largeResolved = [MADDatabaseConnectionSqlite3 resolvedDatabaseURLForCredentials:largeCredentials
																			   documentURL:documentURL];
		MAD_PASS(largeResolved != nil && [largeResolved.path isEqualToString:largeURL.path],
				 "path resolution selects an existing >2 GiB source candidate");
		MAD_PASS(MADSourceTestInspectPath(largeURL.path, &exists, &regular, &length) &&
				 exists && regular && length == 2147483649ULL,
				 "path resolution preserves the >2 GiB source candidate");
	} else {
		MAD_PASS(0, "the >2 GiB resolver fixture is created");
	}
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

static NSData *MADLayoutPortHex(NSString *hex) {
	NSMutableData *data = [NSMutableData dataWithCapacity:hex.length / 2];
	for (NSUInteger i = 0; i + 1 < hex.length; i += 2) {
		NSUInteger high = [hex characterAtIndex:i], low = [hex characterAtIndex:i + 1];
		unsigned v = (unsigned)((high <= '9' ? high - '0' : high - 'a' + 10) * 16 + (low <= '9' ? low - '0' : low - 'a' + 10));
		uint8_t byte = (uint8_t)v;
		[data appendBytes:&byte length:1];
	}
	return data;
}

static void MADLayoutPortExecSQL(NSURL *url, NSString *sql) {
	sqlite3 *handle = NULL;
	if (sqlite3_open(url.path.UTF8String, &handle) != SQLITE_OK) { sqlite3_close(handle); return; }
	sqlite3_exec(handle, sql.UTF8String, NULL, NULL, NULL);
	sqlite3_close(handle);
}

static NSString *MADLayoutPortDigestA(void) {
	return @"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
}

static NSString *MADLayoutPortDigestB(void) {
	return @"fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210";
}

static MADArrayCaching *MADLayoutPortCache(NSURL *tempDirectory, MADArrayCachingDirectoryDouble *delegate,
										   MADLayoutRecordKind kind, NSString *digest, NSUInteger budget, NSString *identifier) {
	delegate.directory = tempDirectory;
	NSSet *types = [NSSet setWithObjects:[NSArray class], [NSNumber class], nil];
	MADArrayCaching *cache = [[MADArrayCaching alloc] initWithIdentifier:identifier
														  cachedDelegate:delegate
																   types:types
															  recordKind:kind
														  identityDigest:digest
													   decodedByteBudget:budget];
	MAD_PASS([cache initializeDatabaseWithError:NULL], "layout cache initializes");
	return cache;
}

static NSArray<NSNumber *> *MADLayoutPortPage(NSUInteger page) {
	return @[ @(page * 100 + 1), @(page * 100 + 2), @(page * 100 + 3) ];
}

static void testLayoutRecordGoldenAndMalformed(void) {
	const uint64_t values[] = { 0, 1, 0xffffffffffffffffULL, 0x0020000000000001ULL };
	uint64_t hash = MADLayoutRecordHashIdentityString(@"abc");
	MAD_PASS(hash == 0xe71fa2190541574bULL, "FNV-1a identity hash matches the reference value");
	NSData *raw = MADLayoutRecordEncodeRowIDValues(values, 4, 7, 0x0102030405060708ULL, NULL);
	NSData *fromNumbers = MADLayoutRecordEncodeRowIDs(@[ @0, @1, @(-1LL), @9007199254740993LL ], 7, 0x0102030405060708ULL, NULL);
	NSData *golden = MADLayoutPortHex(@"4d414450473030310101000004000000070000000000000008070605040302013c3ec2373a9cd09100000000000000000100000000000000ffffffffffffffff0100000000002000");
	MAD_PASS_EQUAL(raw, golden, "portable golden row-ID record");
	MAD_PASS_EQUAL(fromNumbers, golden, "NSNumber row IDs use the exact same bits");
	MAD_PASS(MADLayoutRecordIsModernRecord(golden), "modern record magic is recognized");
	NSError *error = nil;
	NSArray<NSNumber *> *decoded = MADLayoutRecordDecodeRowIDs(golden, 7, 0x0102030405060708ULL, &error);
	MAD_PASS(decoded != nil, "golden row record decodes");
	if (decoded != nil) {
		MAD_PASS(decoded.count == 4 && decoded[2].unsignedLongLongValue == 0xffffffffffffffffULL &&
				 decoded[3].unsignedLongLongValue == 0x0020000000000001ULL, "decoded row IDs preserve exact bits");
	}
	NSData *empty = MADLayoutRecordEncodeRowIDValues(NULL, 0, 0, 0, NULL);
	MAD_PASS_EQUAL(empty, MADLayoutPortHex(@"4d414450473030310101000000000000000000000000000000000000000000003f4a5672840d2fd4"), "empty row record is golden");
	NSError *inputError = nil;
	MAD_PASS(MADLayoutRecordEncodeRowIDs(@[ @1.5 ], 0, 1, &inputError) == nil && inputError.code == MADLayoutRecordErrorInvalidInput,
			 "floating-point row IDs are refused");
	MADLayoutRecordSection sections[2] = {
		{ (int16_t)5, 0xffffffffffffffffULL, 0xffffffffffffffffULL },
		{ (int16_t)1, 0, 42 },
	};
	NSData *sectionData = MADLayoutRecordEncodeSectionValues(sections, 2, 2, 0xfedcba9876543210ULL, NULL);
	NSData *sectionGolden = MADLayoutPortHex(@"4d41445047303031010200000200000002000000000000001032547698badcfe442ae6c1b9e0a07805000000ffffffffffffffffffffffffffffffff0100000000000000000000002a00000000000000");
	MAD_PASS_EQUAL(sectionData, sectionGolden, "portable golden section record");
	uint32_t count = 0;
	const uint8_t *payload = NULL;
	error = nil;
	MAD_PASS(MADLayoutRecordValidate(sectionGolden, MADLayoutRecordKindSections, 2, 0xfedcba9876543210ULL, &count, &payload, &error),
			 "golden section record validates");
	if (payload != NULL) {
		MADLayoutRecordSection first, second;
		MADLayoutRecordReadSectionAt(payload, 0, &first);
		MADLayoutRecordReadSectionAt(payload, 1, &second);
		MAD_PASS(first.sectionType == 5 && first.groupLevel == UINT64_MAX && first.rowID == UINT64_MAX &&
				 second.sectionType == 1 && second.groupLevel == 0 && second.rowID == 42, "section fields decode exactly");
	}
	MADLayoutRecordSection invalid = { (int16_t)8, 0, 0 };
	error = nil;
	MAD_PASS(MADLayoutRecordEncodeSectionValues(&invalid, 1, 0, 0, &error) == nil && error.code == MADLayoutRecordErrorInvalidSectionType,
			 "out-of-range section type is refused on encode");

	// Malformed records fail closed with the specific rejection reason.
	MAD_PASS(!MADLayoutRecordValidate(nil, MADLayoutRecordKindRowIDs, 7, 0x0102030405060708ULL, &count, &payload, &error), "nil record rejected");
	MAD_PASS(!MADLayoutRecordValidate(golden, MADLayoutRecordKindSections, 7, 0x0102030405060708ULL, &count, &payload, &error) &&
			 error.code == MADLayoutRecordErrorInvalidKind, "kind mismatch rejected");
	MAD_PASS(!MADLayoutRecordValidate(golden, MADLayoutRecordKindRowIDs, 8, 0x0102030405060708ULL, &count, &payload, &error) &&
			 error.code == MADLayoutRecordErrorPageIdentityMismatch, "page identity mismatch rejected");
	MAD_PASS(!MADLayoutRecordValidate(golden, MADLayoutRecordKindRowIDs, 7, 1ULL, &count, &payload, &error) &&
			 error.code == MADLayoutRecordErrorContentIdentityMismatch, "content identity mismatch rejected");
	NSMutableData *mutated = [golden mutableCopy];
	((uint8_t *)mutated.mutableBytes)[40] ^= 0x01;
	MAD_PASS(!MADLayoutRecordValidate(mutated, MADLayoutRecordKindRowIDs, 7, 0x0102030405060708ULL, &count, &payload, &error) &&
			 error.code == MADLayoutRecordErrorChecksumMismatch, "payload corruption fails checksum");
	NSMutableData *badVersion = [golden mutableCopy];
	((uint8_t *)badVersion.mutableBytes)[8] = 2;
	MAD_PASS(!MADLayoutRecordValidate(badVersion, MADLayoutRecordKindRowIDs, 7, 0x0102030405060708ULL, &count, &payload, &error) &&
			 error.code == MADLayoutRecordErrorUnsupportedVersion, "unsupported version rejected");
	NSMutableData *badFlags = [golden mutableCopy];
	((uint8_t *)badFlags.mutableBytes)[10] = 1;
	MAD_PASS(!MADLayoutRecordValidate(badFlags, MADLayoutRecordKindRowIDs, 7, 0x0102030405060708ULL, &count, &payload, &error) &&
			 error.code == MADLayoutRecordErrorUnsupportedFlags, "unknown flags rejected");
	NSData *truncated = [golden subdataWithRange:NSMakeRange(0, golden.length - 1)];
	MAD_PASS(!MADLayoutRecordValidate(truncated, MADLayoutRecordKindRowIDs, 7, 0x0102030405060708ULL, &count, &payload, &error) &&
			 error.code == MADLayoutRecordErrorInvalidLength, "truncated record rejected");
	NSMutableData *overflow = [golden mutableCopy];
	((uint8_t *)overflow.mutableBytes)[12] = 0xff;
	((uint8_t *)overflow.mutableBytes)[13] = 0xff;
	((uint8_t *)overflow.mutableBytes)[14] = 0xff;
	((uint8_t *)overflow.mutableBytes)[15] = 0xff;
	MAD_PASS(!MADLayoutRecordValidate(overflow, MADLayoutRecordKindRowIDs, 7, 0x0102030405060708ULL, &count, &payload, &error) &&
			 error.code == MADLayoutRecordErrorCountOverflow, "count overflow rejected before allocation");
	MADLayoutRecordSection one = { (int16_t)5, UINT64_MAX, 1 };
	NSMutableData *badSection = [MADLayoutRecordEncodeSectionValues(&one, 1, 0, 9, NULL) mutableCopy];
	uint8_t *sectionBytes = (uint8_t *)badSection.mutableBytes;
	sectionBytes[40] = 9;
	uint64_t checksum = MADLayoutRecordHashBytes(sectionBytes + 8, 24, MADLayoutRecordChecksumSeed);
	checksum = MADLayoutRecordHashBytes(sectionBytes + MADLayoutRecordHeaderSize, 20, checksum);
	for (unsigned i = 0; i < 8; i++) sectionBytes[32 + i] = (uint8_t)((checksum >> (8u * i)) & 0xffu);
	MAD_PASS(!MADLayoutRecordValidate(badSection, MADLayoutRecordKindSections, 0, 9, &count, &payload, &error) &&
			 error.code == MADLayoutRecordErrorInvalidSectionType, "invalid section type rejected after checksum");
}

static void testLayoutStoreGoldenNamespacePublicationAndDamage(void) {
	NSURL *tempDirectory = makeTempDirectory();
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	MADArrayCaching *cache = MADLayoutPortCache(tempDirectory, delegate, MADLayoutRecordKindRowIDs, MADLayoutPortDigestA(), 1048576, @"docHashih{612, 792}_gen");
	MAD_PASS(cache.usesLayoutRecords, "versioned layout mode enabled");
	MAD_PASS([cache.storeURL.lastPathComponent hasSuffix:@".madac"], "store is a .madac file");
	MAD_PASS([cache.storeURL.lastPathComponent rangeOfString:@"_v2_"].location != NSNotFound, "store uses the isolated v2 namespace");
	MAD_PASS(cache.state == MADArrayCachingStateEmpty, "new layout store is empty");
	[cache beginBulkInserts];
	for (NSUInteger i = 0; i < 3; i++) [cache addObject:MADLayoutPortPage(i)];
	[cache endBulkInserts];
	MAD_PASS(cache.bulkInsertError == nil, "bulk publication succeeds");
	MAD_PASS(cache.count == 3 && cache.state == MADArrayCachingStateLoaded, "published store reports three pages");
	NSArray<NSString *> *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:tempDirectory.path error:NULL];
	MAD_PASS(files.count == 1, "only the versioned namespace file exists");
	MAD_PASS_EQUAL([cache objectAtIndex:1], MADLayoutPortPage(1), "published page decodes exactly");
	NSURL *storeURL = cache.storeURL;
	[cache finalizeDatabase];
	MAD_PASS(cache.decodedByteUsage == 0, "teardown clears decoded usage");

	MADArrayCachingDirectoryDouble *delegate2 = [[MADArrayCachingDirectoryDouble alloc] init];
	MADArrayCaching *reopened = MADLayoutPortCache(tempDirectory, delegate2, MADLayoutRecordKindRowIDs, MADLayoutPortDigestA(), 1048576, @"docHashih{612, 792}_gen");
	MAD_PASS(reopened.count == 3 && reopened.state == MADArrayCachingStateLoaded, "unchanged publication reopens as a hit");
	MAD_PASS_EQUAL([reopened objectAtIndex:1], MADLayoutPortPage(1), "reopened page decodes exactly");
	[reopened finalizeDatabase];

	// Damage page 0 payload without changing its length: open checks metadata
	// only; the damaged page fails at access with a checksum error.
	sqlite3 *handle = NULL;
	if (sqlite3_open(storeURL.path.UTF8String, &handle) == SQLITE_OK) {
		sqlite3_stmt *select = NULL;
		if (sqlite3_prepare_v2(handle, "SELECT record FROM layout_pages_v1 WHERE page_index = 0;", -1, &select, NULL) == SQLITE_OK &&
			sqlite3_step(select) == SQLITE_ROW) {
			const void *blob = sqlite3_column_blob(select, 0);
			int length = sqlite3_column_bytes(select, 0);
			NSMutableData *broken = [NSMutableData dataWithBytes:blob length:(NSUInteger)length];
			((uint8_t *)broken.mutableBytes)[45] ^= 0x5a;
			sqlite3_stmt *update = NULL;
			if (sqlite3_prepare_v2(handle, "UPDATE layout_pages_v1 SET record = ?1 WHERE page_index = 0;", -1, &update, NULL) == SQLITE_OK) {
				sqlite3_bind_blob(update, 1, broken.bytes, (int)broken.length, SQLITE_TRANSIENT);
				sqlite3_step(update);
				sqlite3_finalize(update);
			}
		}
		if (select != NULL) sqlite3_finalize(select);
		sqlite3_close(handle);
	}
	MADArrayCachingDirectoryDouble *delegate3 = [[MADArrayCachingDirectoryDouble alloc] init];
	MADArrayCaching *damaged = MADLayoutPortCache(tempDirectory, delegate3, MADLayoutRecordKindRowIDs, MADLayoutPortDigestA(), 1048576, @"docHashih{612, 792}_gen");
	MAD_PASS(damaged.count == 3, "open validates metadata without scanning payloads");
	id value = nil;
	NSError *readError = nil;
	MAD_PASS(![damaged objectAtIndex:0 object:&value error:&readError] && value == nil, "damaged page fails closed");
	MAD_PASS_EQUAL(readError.domain, MADLayoutRecordErrorDomain, "damaged page error uses the layout record domain");
	MAD_PASS(readError.code == MADLayoutRecordErrorChecksumMismatch, "damaged page reports checksum mismatch");
	MAD_PASS_EQUAL([damaged objectAtIndex:1], MADLayoutPortPage(1), "undamaged pages remain readable");
	MAD_PASS([damaged objectAtIndex:99 object:&value error:&readError] && value == nil && readError == nil, "out-of-range page is expected absence");
	[damaged finalizeDatabase];
	removeTempDirectory(tempDirectory);
}

static void testLayoutStoreRejectsIncompletePublicationAndRollsBack(void) {
	NSURL *tempDirectory = makeTempDirectory();
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = tempDirectory;
	NSSet *types = [NSSet setWithObjects:[NSArray class], [NSNumber class], nil];
	MADArrayCaching *cache = [[MADArrayCaching alloc] initWithIdentifier:@"atomicih{612, 792}_gen"
														  cachedDelegate:delegate types:types
															  recordKind:MADLayoutRecordKindRowIDs
														  identityDigest:MADLayoutPortDigestA()
													   decodedByteBudget:1048576];
	MAD_PASS([cache initializeDatabaseWithError:NULL], "atomic layout cache opens");
	NSArray<NSArray<NSNumber *> *> *original = @[ MADLayoutPortPage(0), MADLayoutPortPage(1) ];
	[cache beginBulkInserts];
	for (NSArray<NSNumber *> *page in original) [cache addObject:page];
	[cache endBulkInserts];
	MAD_PASS(cache.bulkInsertError == nil, "initial publication succeeds");
	NSURL *storeURL = cache.storeURL;

	// Failed replacement (encode error) rolls back and leaves the prior complete generation.
	[cache beginBulkInserts];
	[cache removeAllObjects];
	[cache addObject:@[ @1, @2 ]];
	[cache addObject:@[ @1.5 ]];
	[cache endBulkInserts];
	MAD_PASS(cache.bulkInsertError != nil, "failed replacement reports a bulk error");
	MAD_PASS(cache.count == 2, "rollback preserves the published page count");
	MAD_PASS_EQUAL([cache objectAtIndex:0], original[0], "rollback preserves page 0");
	MAD_PASS_EQUAL([cache objectAtIndex:1], original[1], "rollback preserves page 1");
	[cache purgeDecodedCache];

	// Connection close before commit (process death) rolls back the open transaction.
	[cache beginBulkInserts];
	[cache removeAllObjects];
	[cache addObject:@[ @9, @10 ]];
	[cache finalizeDatabase];
	MADArrayCachingDirectoryDouble *delegate2 = [[MADArrayCachingDirectoryDouble alloc] init];
	MADArrayCaching *reopened = MADLayoutPortCache(tempDirectory, delegate2, MADLayoutRecordKindRowIDs, MADLayoutPortDigestA(), 1048576, @"atomicih{612, 792}_gen");
	MAD_PASS(reopened.count == 2, "interrupted write keeps the previous publication");
	MAD_PASS_EQUAL([reopened objectAtIndex:0], original[0], "interrupted write keeps page 0 content");
	MAD_PASS_EQUAL([reopened objectAtIndex:1], original[1], "interrupted write keeps page 1 content");
	[reopened finalizeDatabase];

	// Manifest/coverage validation rejects damaged metadata.
	NSData *good = [NSData dataWithContentsOfURL:storeURL];
	struct { NSString *sql; MADLayoutRecordErrorCode code; } cases[] = {
		{ @"UPDATE layout_manifest_v1 SET completed = 0;", MADLayoutRecordErrorStoreManifest },
		{ @"UPDATE layout_manifest_v1 SET manifest_checksum = manifest_checksum + 1;", MADLayoutRecordErrorStoreManifest },
		{ @"DELETE FROM layout_pages_v1 WHERE page_index = 1;", MADLayoutRecordErrorStoreCoverage },
		{ @"INSERT INTO layout_pages_v1 (page_index, kind, record) VALUES (3, 1, x'00');", MADLayoutRecordErrorStoreCoverage },
		{ @"UPDATE layout_pages_v1 SET kind = 2 WHERE page_index = 0;", MADLayoutRecordErrorStoreCoverage },
	};
	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
		[good writeToURL:storeURL options:NSDataWritingAtomic error:NULL];
		MADLayoutPortExecSQL(storeURL, cases[i].sql);
		MADArrayCachingDirectoryDouble *probeDelegate = [[MADArrayCachingDirectoryDouble alloc] init];
		probeDelegate.directory = tempDirectory;
		MADArrayCaching *probe = [[MADArrayCaching alloc] initWithIdentifier:@"atomicih{612, 792}_gen"
															  cachedDelegate:probeDelegate types:types
																  recordKind:MADLayoutRecordKindRowIDs
															  identityDigest:MADLayoutPortDigestA()
														   decodedByteBudget:1048576];
		NSError *initError = nil;
		MAD_PASS(![probe initializeDatabaseWithError:&initError], "damaged metadata is rejected at open");
		MAD_PASS(initError != nil && initError.code == cases[i].code, "damaged metadata reports the expected code");
	}
	removeTempDirectory(tempDirectory);
}

static NSData *MADLayoutPortReadRecord(NSURL *url, NSUInteger page) {
	sqlite3 *handle = NULL;
	if (sqlite3_open(url.path.UTF8String, &handle) != SQLITE_OK) { sqlite3_close(handle); return nil; }
	sqlite3_stmt *select = NULL;
	NSData *result = nil;
	if (sqlite3_prepare_v2(handle, "SELECT record FROM layout_pages_v1 WHERE page_index = ?1;", -1, &select, NULL) == SQLITE_OK) {
		sqlite3_bind_int64(select, 1, (sqlite3_int64)page);
		if (sqlite3_step(select) == SQLITE_ROW) {
			const void *blob = sqlite3_column_blob(select, 0);
			int length = sqlite3_column_bytes(select, 0);
			if (blob != NULL && length > 0) result = [NSData dataWithBytes:blob length:(NSUInteger)length];
		}
	}
	if (select != NULL) sqlite3_finalize(select);
	sqlite3_close(handle);
	return result;
}

static BOOL MADLayoutPortWriteRecord(NSURL *url, NSUInteger page, NSData *record) {
	sqlite3 *handle = NULL;
	if (sqlite3_open(url.path.UTF8String, &handle) != SQLITE_OK) { sqlite3_close(handle); return NO; }
	sqlite3_stmt *update = NULL;
	BOOL ok = NO;
	if (sqlite3_prepare_v2(handle, "UPDATE layout_pages_v1 SET record = ?1 WHERE page_index = ?2;", -1, &update, NULL) == SQLITE_OK) {
		sqlite3_bind_blob(update, 1, record.bytes, (int)record.length, SQLITE_TRANSIENT);
		sqlite3_bind_int64(update, 2, (sqlite3_int64)page);
		ok = sqlite3_step(update) == SQLITE_DONE;
	}
	if (update != NULL) sqlite3_finalize(update);
	sqlite3_close(handle);
	return ok;
}

static void testLayoutStoreStressMutatedDuplicatedReorderedForeignAndLegacy(void) {
	NSURL *tempDirectory = makeTempDirectory();
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	NSString *identifier = @"stressih{612, 792}_gen";
	MADArrayCaching *cache = MADLayoutPortCache(tempDirectory, delegate, MADLayoutRecordKindRowIDs, MADLayoutPortDigestA(), 1048576, identifier);
	[cache beginBulkInserts];
	for (NSUInteger i = 0; i < 3; i++) [cache addObject:MADLayoutPortPage(i)];
	[cache endBulkInserts];
	MAD_PASS(cache.bulkInsertError == nil, "stress layout publication succeeds");
	NSURL *storeURL = cache.storeURL;
	[cache finalizeDatabase];
	NSData *original = [NSData dataWithContentsOfURL:storeURL];
	MAD_PASS(original != nil, "stress baseline store captured");

	MADArrayCachingDirectoryDouble *otherDelegate = [[MADArrayCachingDirectoryDouble alloc] init];
	MADArrayCaching *other = MADLayoutPortCache(tempDirectory, otherDelegate, MADLayoutRecordKindRowIDs, MADLayoutPortDigestB(), 1048576, @"stress-otherih{612, 792}_gen");
	[other beginBulkInserts];
	[other addObject:@[ @701, @702 ]];
	[other addObject:@[ @801, @802 ]];
	[other addObject:@[ @901, @902 ]];
	[other endBulkInserts];
	NSURL *otherURL = other.storeURL;
	[other finalizeDatabase];
	NSData *foreignPageOne = MADLayoutPortReadRecord(otherURL, 1);
	NSData *foreignPageZero = MADLayoutPortReadRecord(otherURL, 0);
	MAD_PASS(foreignPageOne != nil && foreignPageZero != nil, "foreign records captured");

	NSSet *types = [NSSet setWithObjects:[NSArray class], [NSNumber class], nil];
	MADArrayCaching *(^openProbe)(void) = ^MADArrayCaching *{
		MADArrayCachingDirectoryDouble *probeDelegate = [[MADArrayCachingDirectoryDouble alloc] init];
		probeDelegate.directory = tempDirectory;
		return [[MADArrayCaching alloc] initWithIdentifier:identifier
										   cachedDelegate:probeDelegate
													types:types
											   recordKind:MADLayoutRecordKindRowIDs
										   identityDigest:MADLayoutPortDigestA()
										decodedByteBudget:1048576];
	};
	void (^restore)(void) = ^{
		[original writeToURL:storeURL options:NSDataWritingAtomic error:NULL];
	};

	// Missing page: rejected at open.
	restore();
	MADLayoutPortExecSQL(storeURL, @"DELETE FROM layout_pages_v1 WHERE page_index = 2;");
	MADArrayCaching *missing = openProbe();
	NSError *error = nil;
	MAD_PASS(![missing initializeDatabaseWithError:&error] && error != nil &&
			 error.code == MADLayoutRecordErrorStoreCoverage, "missing page is rejected as incomplete coverage");

	// Truncated record fails at access; valid siblings stay readable.
	restore();
	MADLayoutPortExecSQL(storeURL, @"UPDATE layout_pages_v1 SET record = substr(record, 1, length(record) - 1) WHERE page_index = 1;");
	MADArrayCaching *truncated = openProbe();
	MAD_PASS([truncated initializeDatabaseWithError:NULL], "truncated record opens with metadata intact");
	id value = nil;
	error = nil;
	MAD_PASS(![truncated objectAtIndex:1 object:&value error:&error] && value == nil &&
			 error.code == MADLayoutRecordErrorInvalidLength, "truncated record fails closed");
	MAD_PASS_EQUAL([truncated objectAtIndex:0], MADLayoutPortPage(0), "sibling remains readable");
	[truncated finalizeDatabase];

	// Duplicated page 0 record at page 1 fails page identity.
	restore();
	MAD_PASS(MADLayoutPortWriteRecord(storeURL, 1, MADLayoutPortReadRecord(storeURL, 0)), "duplicate write succeeded");
	MADArrayCaching *duplicated = openProbe();
	MAD_PASS([duplicated initializeDatabaseWithError:NULL], "duplicated record opens");
	error = nil;
	MAD_PASS(![duplicated objectAtIndex:1 object:&value error:&error] && value == nil &&
			 error.code == MADLayoutRecordErrorPageIdentityMismatch, "duplicate fails page identity");
	MAD_PASS_EQUAL([duplicated objectAtIndex:2], MADLayoutPortPage(2), "other page remains readable");
	[duplicated finalizeDatabase];

	// Reordered records fail page identity.
	restore();
	NSData *zero = MADLayoutPortReadRecord(storeURL, 0);
	NSData *one = MADLayoutPortReadRecord(storeURL, 1);
	MAD_PASS(MADLayoutPortWriteRecord(storeURL, 0, one) && MADLayoutPortWriteRecord(storeURL, 1, zero), "swap write succeeded");
	MADArrayCaching *reordered = openProbe();
	MAD_PASS([reordered initializeDatabaseWithError:NULL], "reordered record opens");
	error = nil;
	MAD_PASS(![reordered objectAtIndex:0 object:&value error:&error] &&
			 error.code == MADLayoutRecordErrorPageIdentityMismatch, "reordered pages fail page identity");
	MAD_PASS_EQUAL([reordered objectAtIndex:2], MADLayoutPortPage(2), "unaffected page remains readable");
	[reordered finalizeDatabase];

	// Structurally valid record from another digest at the same page number fails content identity.
	restore();
	MAD_PASS(MADLayoutPortWriteRecord(storeURL, 1, foreignPageOne), "foreign digest write succeeded");
	MADArrayCaching *foreign = openProbe();
	MAD_PASS([foreign initializeDatabaseWithError:NULL], "foreign digest record opens");
	error = nil;
	MAD_PASS(![foreign objectAtIndex:1 object:&value error:&error] && value == nil &&
			 error.code == MADLayoutRecordErrorContentIdentityMismatch, "foreign report record fails content identity");
	MAD_PASS_EQUAL([foreign objectAtIndex:0], MADLayoutPortPage(0), "own page remains readable");
	[foreign finalizeDatabase];

	// Structurally valid record from another page number fails page identity.
	restore();
	MAD_PASS(MADLayoutPortWriteRecord(storeURL, 1, foreignPageZero), "foreign page write succeeded");
	MADArrayCaching *foreignPage = openProbe();
	MAD_PASS([foreignPage initializeDatabaseWithError:NULL], "foreign page record opens");
	error = nil;
	MAD_PASS(![foreignPage objectAtIndex:1 object:&value error:&error] &&
			 error.code == MADLayoutRecordErrorPageIdentityMismatch, "foreign page number fails page identity");
	[foreignPage finalizeDatabase];

	// Corrupt late page leaves earlier pages exact.
	restore();
	NSMutableData *late = [MADLayoutPortReadRecord(storeURL, 2) mutableCopy];
	((uint8_t *)late.mutableBytes)[late.length - 1] ^= 0x5a;
	MAD_PASS(MADLayoutPortWriteRecord(storeURL, 2, late), "late corruption write succeeded");
	MADArrayCaching *lateProbe = openProbe();
	MAD_PASS([lateProbe initializeDatabaseWithError:NULL], "late corrupted store opens");
	error = nil;
	MAD_PASS(![lateProbe objectAtIndex:2 object:&value error:&error] &&
			 error.code == MADLayoutRecordErrorChecksumMismatch, "late page fails checksum");
	MAD_PASS_EQUAL([lateProbe objectAtIndex:0], MADLayoutPortPage(0), "earlier page 0 exact");
	MAD_PASS_EQUAL([lateProbe objectAtIndex:1], MADLayoutPortPage(1), "earlier page 1 exact");
	[lateProbe finalizeDatabase];

	// Missing store file creates an empty store that can be rebuilt.
	restore();
	[[NSFileManager defaultManager] removeItemAtURL:storeURL error:NULL];
	MADArrayCaching *missingFile = openProbe();
	MAD_PASS([missingFile initializeDatabaseWithError:NULL] && missingFile.count == 0 &&
			 missingFile.state == MADArrayCachingStateEmpty, "missing store file opens empty");
	[missingFile beginBulkInserts];
	for (NSUInteger i = 0; i < 3; i++) [missingFile addObject:MADLayoutPortPage(i)];
	[missingFile endBulkInserts];
	MAD_PASS(missingFile.bulkInsertError == nil && [[missingFile objectAtIndex:1] isEqual:MADLayoutPortPage(1)],
			 "empty store rebuilds from rows");
	[missingFile finalizeDatabase];

	// Missing schema table fails schema validation.
	restore();
	MADLayoutPortExecSQL(storeURL, @"DROP TABLE layout_manifest_v1;");
	MADArrayCaching *schema = openProbe();
	error = nil;
	MAD_PASS(![schema initializeDatabaseWithError:&error] && error != nil &&
			 error.code == MADLayoutRecordErrorStoreSchema, "missing schema table is rejected");

	// Legacy namespace refuses modern records and never opens the v2 file.
	restore();
	NSString *legacyDirPath = [tempDirectory.path stringByAppendingPathComponent:@"legacy-isolation"];
	[[NSFileManager defaultManager] createDirectoryAtPath:legacyDirPath withIntermediateDirectories:YES attributes:NULL error:NULL];
	MADArrayCachingDirectoryDouble *legacyDelegate = [[MADArrayCachingDirectoryDouble alloc] init];
	legacyDelegate.directory = [NSURL fileURLWithPath:legacyDirPath isDirectory:YES];
	NSURL *legacyURL = [[legacyDelegate cachedFilesDirectory] URLByAppendingPathComponent:@"legacy.madac"];
	sqlite3 *legacyHandle = NULL;
	if (sqlite3_open(legacyURL.path.UTF8String, &legacyHandle) == SQLITE_OK) {
		sqlite3_exec(legacyHandle, "CREATE TABLE ac (ci INTEGER PRIMARY KEY, ck BLOB NOT NULL);", NULL, NULL, NULL);
		sqlite3_stmt *insert = NULL;
		if (sqlite3_prepare_v2(legacyHandle, "INSERT INTO ac (ci, ck) VALUES (0, ?1);", -1, &insert, NULL) == SQLITE_OK) {
			NSData *modern = MADLayoutRecordEncodeRowIDs(@[ @1, @2 ], 0, 7, NULL);
			sqlite3_bind_blob(insert, 1, modern.bytes, (int)modern.length, SQLITE_TRANSIENT);
			MAD_PASS(sqlite3_step(insert) == SQLITE_DONE, "legacy modern-record fixture inserted");
		}
		if (insert != NULL) sqlite3_finalize(insert);
		sqlite3_close(legacyHandle);
	}
	MADArrayCaching *legacy = [[MADArrayCaching alloc] initWithIdentifier:@"legacy"
														   cachedDelegate:legacyDelegate
																	types:types];
	MAD_PASS([legacy initializeDatabaseWithError:NULL] && legacy.count == 1, "legacy store opens");
	id legacyValue = [NSNull null];
	MAD_PASS([legacy objectAtIndex:0 object:&legacyValue error:NULL] && legacyValue == nil,
			 "legacy reader refuses a modern record");
	[legacy finalizeDatabase];
	removeTempDirectory(tempDirectory);
}

static void testLayoutDecodedCacheBudgetZeroOversizeEvictionAndConcurrency(void) {
	NSURL *tempDirectory = makeTempDirectory();
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	MADArrayCaching *zero = MADLayoutPortCache(tempDirectory, delegate, MADLayoutRecordKindRowIDs, MADLayoutPortDigestA(), 0, @"zeroih{612, 792}_gen");
	[zero beginBulkInserts]; [zero addObject:MADLayoutPortPage(0)]; [zero endBulkInserts];
	id zeroFirst = [zero objectAtIndex:0];
	id zeroSecond = [zero objectAtIndex:0];
	MAD_PASS(zeroFirst != nil && zeroFirst != zeroSecond, "zero budget never retains a decoded page");
	MAD_PASS(zero.decodedByteUsage == 0, "zero budget accounts no bytes");
	[zero finalizeDatabase];

	NSUInteger pageCost = [MADArrayCaching estimatedDecodedCostForKind:MADLayoutRecordKindRowIDs elementCount:3];
	MAD_PASS(pageCost == 64 + MADArrayCachingMetadataBytesPerEntry + 3 * 40, "decoded cost includes arrays, elements and metadata");
	MADArrayCachingDirectoryDouble *delegate2 = [[MADArrayCachingDirectoryDouble alloc] init];
	MADArrayCaching *cache = MADLayoutPortCache(tempDirectory, delegate2, MADLayoutRecordKindRowIDs, MADLayoutPortDigestA(), pageCost, @"lruih{612, 792}_gen");
	[cache beginBulkInserts];
	for (NSUInteger i = 0; i < 4; i++) [cache addObject:MADLayoutPortPage(i)];
	[cache endBulkInserts];
	id page0 = [cache objectAtIndex:0];
	MAD_PASS(cache.decodedByteUsage == pageCost, "one retained page equals the budget");
	MAD_PASS([cache objectAtIndex:0] == page0, "repeated read is an LRU hit");
	id page1 = [cache objectAtIndex:1];
	MAD_PASS(page1 != page0 && cache.decodedByteUsage == pageCost, "next page evicts at the one-page budget");
	id page0Reloaded = [cache objectAtIndex:0];
	MAD_PASS(page0Reloaded != page0, "least recently used page was evicted");
	[cache purgeDecodedCache];
	MAD_PASS(cache.decodedByteUsage == 0, "purge releases decoded pages");
	MAD_PASS([cache objectAtIndex:0] != page0Reloaded, "post-purge read decodes again");
	[cache finalizeDatabase];

	NSUInteger twoCost = [MADArrayCaching estimatedDecodedCostForKind:MADLayoutRecordKindRowIDs elementCount:2];
	MADArrayCachingDirectoryDouble *delegate3 = [[MADArrayCachingDirectoryDouble alloc] init];
	MADArrayCaching *tinyCache = MADLayoutPortCache(tempDirectory, delegate3, MADLayoutRecordKindRowIDs, MADLayoutPortDigestB(), twoCost, @"oversizeih{612, 792}_gen");
	[tinyCache beginBulkInserts];
	[tinyCache addObject:@[ @1, @2 ]];
	[tinyCache addObject:@[ @1, @2, @3, @4, @5, @6, @7, @8 ]];
	[tinyCache endBulkInserts];
	id kept = [tinyCache objectAtIndex:0];
	MAD_PASS(tinyCache.decodedByteUsage == twoCost, "tinyCache page admitted");
	MAD_PASS([tinyCache objectAtIndex:1] != [tinyCache objectAtIndex:1], "oversized page skipped admission");
	MAD_PASS(tinyCache.decodedByteUsage == twoCost && [tinyCache objectAtIndex:0] == kept, "oversized page does not evict retained page");
	[tinyCache finalizeDatabase];

	NSUInteger sharedCost = [MADArrayCaching estimatedDecodedCostForKind:MADLayoutRecordKindRowIDs elementCount:3];
	MADArrayCachingDirectoryDouble *delegate4 = [[MADArrayCachingDirectoryDouble alloc] init];
	MADArrayCaching *shared = MADLayoutPortCache(tempDirectory, delegate4, MADLayoutRecordKindRowIDs, MADLayoutPortDigestA(), sharedCost * 4, @"concurrentih{612, 792}_gen");
	[shared beginBulkInserts];
	for (NSUInteger i = 0; i < 12; i++) [shared addObject:MADLayoutPortPage(i)];
	[shared endBulkInserts];
	int32_t *mismatches = (int32_t *)calloc(1, sizeof(int32_t));
	if (mismatches == NULL) return;
	MADArrayCaching *sharedCache = shared;
	dispatch_apply(8, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^(size_t worker) {
		for (NSUInteger iteration = 0; iteration < 20; iteration++) {
			NSUInteger index = (worker * 3 + iteration) % 12;
			@autoreleasepool {
				NSArray<NSNumber *> *values = [sharedCache objectAtIndex:index];
				NSArray<NSNumber *> *expected = @[ @(index * 100 + 1), @(index * 100 + 2), @(index * 100 + 3) ];
				if (![values isEqualToArray:expected]) __sync_fetch_and_add(mismatches, 1);
			}
		}
	});
	MAD_PASS(*mismatches == 0, "concurrent fills return complete decoded pages");
	free(mismatches);
	MAD_PASS(shared.decodedByteUsage <= sharedCost * 4, "concurrent fills stay within the byte budget");
	[shared finalizeDatabase];
	MAD_PASS(shared.decodedByteUsage == 0, "teardown clears concurrent cache usage");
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

static void testSourceAcquisitionRefusesInvalidUTF8OnArrayAndDictionaryPaths(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"test.sqlite"];
	sqlite3 *ddl = NULL;
	MAD_PASS(sqlite3_open(databaseURL.path.UTF8String, &ddl) == SQLITE_OK, "open source database");
	const char *schema =
		"CREATE TABLE source (id INTEGER, note TEXT);"
		"INSERT INTO source VALUES (1, 'first'), (2, 'second'), (3, 'third'), (4, 'fourth'), (5, 'fifth');"
		"UPDATE source SET note = CAST(X'FF' AS TEXT) WHERE id = 4;";
	MAD_PASS(sqlite3_exec(ddl, schema, NULL, NULL, NULL) == SQLITE_OK, "create source rows");
	sqlite3_close(ddl);

	MADDatabaseSqlite3 *database = makeOpenDatabase(databaseURL);
	MADArrayCachingDirectoryDouble *cacheDouble = [[MADArrayCachingDirectoryDouble alloc] init];
	cacheDouble.directory = tempDirectory;

	MADDataTableFast *fast = [[MADDataTableFast alloc] initWithId:64 fromCache:YES];
	fast.cacheDelegate = cacheDouble;
	NSError *error = nil;
	BOOL success = [database executeSQL:@"SELECT id, note FROM source ORDER BY id"
							  fieldKeys:@[@"id", @"note"]
						   onConnection:nil
						intoResultTable:fast
						 transactionSet:NO
						 returnsResults:YES
						 binaryBindings:nil
							  withError:&error];
	MAD_PASS(!success, "invalid stored UTF-8 must abort array acquisition");
	MAD_PASS(error != nil && [error.domain isEqualToString:MADDatabaseSqlite3ErrorDomain]
			 && error.code == MADDatabaseSqlite3ErrorValueUnrepresentable,
			 "the array acquisition reports a conversion error");
	MAD_PASS([fast numberOfRows] == (NSUInteger)3, "only the healthy prefix reaches the fast table");
	MAD_PASS_EQUAL([fast objectAtRow:0][@"note"], @"first", "first row preserved");
	MAD_PASS_EQUAL([fast objectAtRow:2][@"note"], @"third", "third row preserved");
	MAD_PASS([fast objectAtRow:3] == nil, "the failed row was never inserted");

	MADErrorWritePortRecorder *recorder = [[MADErrorWritePortRecorder alloc] init];
	error = nil;
	success = [database executeSQL:@"SELECT id, note FROM source ORDER BY id"
						 fieldKeys:@[@"id", @"note"]
					  onConnection:nil
				   intoResultTable:recorder
					transactionSet:NO
					returnsResults:YES
					binaryBindings:nil
						   withError:&error];
	MAD_PASS(!success, "invalid stored UTF-8 must abort dictionary acquisition");
	MAD_PASS(error != nil && error.code == MADDatabaseSqlite3ErrorValueUnrepresentable,
			 "the dictionary acquisition reports a conversion error");
	MAD_PASS(recorder.rows.count == (NSUInteger)3, "only the healthy prefix reaches the dictionary writer");
	MAD_PASS_EQUAL(recorder.rows[2][@"note"], @"third", "the third dictionary row is preserved");

	MADWritePortRecorder *legacy = [[MADWritePortRecorder alloc] init];
	error = nil;
	success = [database executeSQL:@"SELECT id, note FROM source ORDER BY id"
						 fieldKeys:@[@"id", @"note"]
					  onConnection:nil
				   intoResultTable:legacy
					transactionSet:NO
					returnsResults:YES
					binaryBindings:nil
						   withError:&error];
	MAD_PASS(!success, "a void writer does not make a conversion failure succeed");
	MAD_PASS(legacy.rows.count == (NSUInteger)3, "the void writer receives only the healthy prefix");

	error = nil;
	MADErrorWritePortRecorder *after = [[MADErrorWritePortRecorder alloc] init];
	success = [database executeSQL:@"SELECT 7 AS id, 'ok' AS note"
						  fieldKeys:@[@"id", @"note"]
					   onConnection:nil
					intoResultTable:after
					 transactionSet:NO
					 returnsResults:YES
					 binaryBindings:nil
						   withError:&error];
	MAD_PASS(success, "the connection remains usable after a failed acquisition");
	MAD_PASS_EQUAL(after.rows[0][@"note"], @"ok", "the next query succeeds");
	removeTempDirectory(tempDirectory);
}

static void testSourceAcquisitionPreservesNullEmptyEmbeddedNulZeroAndUnicode(void) {
	NSURL *tempDirectory = makeTempDirectory();
	NSURL *databaseURL = [tempDirectory URLByAppendingPathComponent:@"test.sqlite"];
	sqlite3 *ddl = NULL;
	MAD_PASS(sqlite3_open(databaseURL.path.UTF8String, &ddl) == SQLITE_OK, "open source database");
	MAD_PASS(sqlite3_exec(ddl, "CREATE TABLE edge (id INTEGER, note TEXT, payload BLOB);", NULL, NULL, NULL) == SQLITE_OK, "create edge table");
	sqlite3_stmt *insert = NULL;
	MAD_PASS(sqlite3_prepare_v2(ddl, "INSERT INTO edge VALUES (?, ?, ?);", -1, &insert, NULL) == SQLITE_OK, "prepare insert");
	const char embeddedText[] = {'A', '\0', 'B'};
	const unsigned char blobBytes[] = {0x00, 0x01, 0x00, 0xFF, 0x00};
	const char unicodeText[] = "Ünïcode 日本語";
	MAD_PASS(sqlite3_bind_int(insert, 1, 0) == SQLITE_OK && sqlite3_bind_null(insert, 2) == SQLITE_OK
			 && sqlite3_bind_null(insert, 3) == SQLITE_OK && sqlite3_step(insert) == SQLITE_DONE
			 && sqlite3_reset(insert) == SQLITE_OK, "insert NULL row");
	MAD_PASS(sqlite3_bind_int(insert, 1, 1) == SQLITE_OK
			 && sqlite3_bind_text(insert, 2, "", 0, SQLITE_TRANSIENT) == SQLITE_OK
			 && sqlite3_bind_blob(insert, 3, "", 0, SQLITE_TRANSIENT) == SQLITE_OK
			 && sqlite3_step(insert) == SQLITE_DONE && sqlite3_reset(insert) == SQLITE_OK, "insert empty row");
	MAD_PASS(sqlite3_bind_int(insert, 1, 2) == SQLITE_OK
			 && sqlite3_bind_text(insert, 2, embeddedText, (int)sizeof(embeddedText), SQLITE_TRANSIENT) == SQLITE_OK
			 && sqlite3_bind_blob(insert, 3, blobBytes, (int)sizeof(blobBytes), SQLITE_TRANSIENT) == SQLITE_OK
			 && sqlite3_step(insert) == SQLITE_DONE && sqlite3_reset(insert) == SQLITE_OK, "insert embedded NUL row");
	MAD_PASS(sqlite3_bind_int(insert, 1, 3) == SQLITE_OK
			 && sqlite3_bind_text(insert, 2, unicodeText, (int)strlen(unicodeText), SQLITE_TRANSIENT) == SQLITE_OK
			 && sqlite3_bind_null(insert, 3) == SQLITE_OK
			 && sqlite3_step(insert) == SQLITE_DONE, "insert unicode row");
	sqlite3_finalize(insert);
	sqlite3_close(ddl);

	MADDatabaseSqlite3 *database = makeOpenDatabase(databaseURL);
	MADErrorWritePortRecorder *recorder = [[MADErrorWritePortRecorder alloc] init];
	NSError *error = nil;
	BOOL success = [database executeSQL:@"SELECT id, note, payload FROM edge ORDER BY id"
							  fieldKeys:@[@"id", @"note", @"payload"]
						   onConnection:nil
						intoResultTable:recorder
						 transactionSet:NO
						 returnsResults:YES
						 binaryBindings:nil
							  withError:&error];
	MAD_PASS(success, "healthy edge values acquire: %s", [[error description] UTF8String]);
	MAD_PASS(recorder.rows.count == (NSUInteger)4, "all four rows acquired");
	MAD_PASS_EQUAL(recorder.rows[0][@"id"], @0, "zero integer preserved");
	MAD_PASS_EQUAL(recorder.rows[0][@"note"], [NSNull null], "SQL NULL text preserved");
	MAD_PASS_EQUAL(recorder.rows[0][@"payload"], [NSNull null], "SQL NULL blob preserved");
	MAD_PASS_EQUAL(recorder.rows[1][@"note"], @"", "empty text preserved");
	id emptyBlob = recorder.rows[1][@"payload"];
	MAD_PASS([emptyBlob isKindOfClass:[NSData class]] && [emptyBlob length] == (NSUInteger)0, "empty blob preserved");
	MAD_PASS_EQUAL(recorder.rows[2][@"note"], @"A\0B", "embedded NUL text preserved");
	MAD_PASS([(NSString *)recorder.rows[2][@"note"] length] == (NSUInteger)3, "embedded NUL text length preserved");
	id expectedBlob = [NSData dataWithBytes:blobBytes length:sizeof(blobBytes)];
	MAD_PASS_EQUAL(recorder.rows[2][@"payload"], expectedBlob, "zero-byte blob preserved");
	MAD_PASS_EQUAL(recorder.rows[3][@"note"], @"Ünïcode 日本語", "valid Unicode preserved");

	MADArrayCachingDirectoryDouble *cacheDouble = [[MADArrayCachingDirectoryDouble alloc] init];
	cacheDouble.directory = tempDirectory;
	MADDataTableFast *fast = [[MADDataTableFast alloc] initWithId:65 fromCache:YES];
	fast.cacheDelegate = cacheDouble;
	error = nil;
	success = [database executeSQL:@"SELECT id, note, payload FROM edge ORDER BY id"
						 fieldKeys:@[@"id", @"note", @"payload"]
					  onConnection:nil
				   intoResultTable:fast
					transactionSet:NO
					returnsResults:YES
					binaryBindings:nil
						   withError:&error];
	MAD_PASS(success, "healthy edge values acquire into fast table: %s", [[error description] UTF8String]);
	MAD_PASS([fast numberOfRows] == (NSUInteger)4, "fast table has all four rows");
	MAD_PASS_EQUAL([fast objectAtRow:0][@"note"], [NSNull null], "fast table keeps SQL NULL");
	MAD_PASS_EQUAL([fast objectAtRow:1][@"note"], @"", "fast table keeps empty text");
	MAD_PASS_EQUAL([fast objectAtRow:1][@"payload"], [NSData data], "fast table keeps empty blob");
	MAD_PASS_EQUAL([fast objectAtRow:2][@"note"], @"A\0B", "fast table keeps embedded NUL text");
	MAD_PASS_EQUAL([fast objectAtRow:2][@"payload"], expectedBlob, "fast table keeps zero-byte blob");
	MAD_PASS_EQUAL([fast objectAtRow:3][@"note"], @"Ünïcode 日本語", "fast table keeps Unicode");
	MAD_PASS_EQUAL([fast objectAtRow:3][@"payload"], [NSNull null], "fast table keeps SQL NULL blob");
	removeTempDirectory(tempDirectory);
}

#pragma mark - BUG-083 correction: failed reconnect, bulk failure and layout state

static long long MADCorrectionRowCount(NSURL *url) {
	sqlite3 *handle = NULL;
	if (sqlite3_open_v2(url.path.UTF8String, &handle, SQLITE_OPEN_READONLY, NULL) != SQLITE_OK) {
		if (handle != NULL) sqlite3_close(handle);
		return -1;
	}
	sqlite3_stmt *statement = NULL;
	long long count = -1;
	if (sqlite3_prepare_v2(handle, "SELECT COUNT(*) FROM t7;", -1, &statement, NULL) == SQLITE_OK &&
		sqlite3_step(statement) == SQLITE_ROW) {
		count = sqlite3_column_int64(statement, 0);
	}
	if (statement != NULL) sqlite3_finalize(statement);
	sqlite3_close(handle);
	return count;
}

static MADDataTableFast *MADCorrectionSeedFastTable(NSURL *directory, NSString *value, NSError **error) {
	MADDataTableFast *seed = [[MADDataTableFast alloc] initWithId:7 cacheDirectory:directory];
	[seed addColumn:makeColumnWithIdentifier(@"name", MADDataTypeString)];
	if (![seed addRowWithDataForFieldKeys:@{ @"name": value } error:error]) return seed;
	[seed closeConnections];
	return seed;
}

static void testDataTableFastFailedReconnectDetachesStaleConnections(void) {
	NSURL *directoryA = makeTempDirectory();
	NSURL *directoryB = makeTempDirectory();
	NSURL *blockedPath = [directoryB URLByAppendingPathComponent:@"7.maddb" isDirectory:YES];
	MAD_PASS([[NSFileManager defaultManager] createDirectoryAtURL:blockedPath
									  withIntermediateDirectories:YES attributes:nil error:NULL],
			 "blocked B row path directory created");
	MADArrayCachingDirectoryDouble *delegateA = [[MADArrayCachingDirectoryDouble alloc] init];
	delegateA.directory = directoryA;
	MADArrayCachingDirectoryDouble *delegateB = [[MADArrayCachingDirectoryDouble alloc] init];
	delegateB.directory = directoryB;
	NSError *error = nil;
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	table.cacheDelegate = delegateA;
	MAD_PASS(table.storageError == nil, "table A opens: %s", [[table.storageError description] UTF8String]);
	[table addColumn:makeColumnWithIdentifier(@"name", MADDataTypeString)];
	MAD_PASS([table addRowWithDataForFieldKeys:@{ @"name": @"alpha" } error:&error],
			 "table A row inserted: %s", [[error description] UTF8String]);
	MAD_PASS([table dataForRow:1 column:@"name" error:&error] != nil,
			 "table A prepared select reads the row: %s", [[error description] UTF8String]);
	NSURL *rowA = [directoryA URLByAppendingPathComponent:@"7.maddb" isDirectory:NO];
	NSData *bytesBefore = [NSData dataWithContentsOfURL:rowA];
	MAD_PASS(bytesBefore.length > 0, "table A row file has bytes");

	[table setCacheDelegate:delegateB];
	MAD_PASS(table.storageError != nil, "failed delegate transition records the privacy/open error");
	MAD_PASS(table.databaseForSelects == nil, "failed transition detaches the previous selects connection");
	MAD_PASS_EQUAL(@(MADCorrectionRowCount(rowA)), @1, "transition refusal left database A intact");

	error = nil;
	MAD_PASS(![table addRowWithDataForFieldKeys:@{ @"name": @"beta" } error:&error] && error != nil,
			 "insert after failed transition is refused with an error");
	error = nil;
	MAD_PASS([table dataForRow:1 column:@"name" error:&error] == nil && error != nil,
			 "read after failed transition is refused with an error");
	MAD_PASS(![table addRowWithDataForFieldKeys:@{ @"name": @"beta" } error:NULL],
			 "insert refusal works with error:NULL");
	(void)[table dataForRow:1 column:@"name" error:NULL];
	[table removeAllObjects];
	[table beginBulkInsert];
	MAD_PASS(table.storageError != nil, "bulk begin after failed transition preserves the failure state");
	MAD_PASS(![table addRowWithDataForFieldKeys:@{ @"name": @"beta" } error:NULL],
			 "bulk insert after failed transition is refused with error:NULL");
	[table endBulkInsert];
	MAD_PASS_EQUAL(@(MADCorrectionRowCount(rowA)), @1,
				   "removeAllObjects/beginBulkInsert did not modify database A under B's identity");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:rowA], bytesBefore,
				   "database A bytes are unchanged after all failed operations");

	// Establish a valid table B and verify a later successful transition works
	// and replaces the state cleanly.
	MAD_PASS([[NSFileManager defaultManager] removeItemAtURL:blockedPath error:NULL], "blocked B path removed");
	NSError *seedError = nil;
	MADDataTableFast *seedB = MADCorrectionSeedFastTable(directoryB, @"bravo", &seedError);
	MAD_PASS(seedError == nil, "valid table B seeded: %s", [[seedError description] UTF8String]);
	[seedB closeConnections];
	[table setCacheDelegate:delegateB];
	MAD_PASS(table.storageError == nil, "successful transition to B clears the stored failure");
	MAD_PASS(table.databaseForSelects != nil, "successful transition installs B's connections");
	error = nil;
	MAD_PASS([table dataForRow:1 column:@"name" error:&error] != nil,
			 "table B reads through its own connection: %s", [[error description] UTF8String]);
	[table closeConnections];
	MAD_PASS_EQUAL(@(MADCorrectionRowCount([directoryB URLByAppendingPathComponent:@"7.maddb"])), @1,
				   "table B row file has its own row");
	MAD_PASS_EQUAL(@(MADCorrectionRowCount(rowA)), @1, "database A remains unchanged after successful B transition");
	removeTempDirectory(directoryA);
	removeTempDirectory(directoryB);
}

static void testDataTableFastFailedReadOnlyTransitionDetachesStaleConnection(void) {
	NSURL *directoryA = makeTempDirectory();
	NSURL *directoryB = makeTempDirectory();
	NSError *error = nil;
	MADDataTableFast *seed = MADCorrectionSeedFastTable(directoryA, @"alpha", &error);
	MAD_PASS(error == nil, "read-only fixture A seeded: %s", [[error description] UTF8String]);
	[seed closeConnections];
	NSURL *rowB = [directoryB URLByAppendingPathComponent:@"7.maddb" isDirectory:NO];
	MAD_PASS([MADPrivateStorage prepareManagedFileAtURL:rowB createIfMissing:YES error:&error],
			 "private empty row B created: %s", [[error description] UTF8String]);
	MADArrayCachingDirectoryDouble *delegateA = [[MADArrayCachingDirectoryDouble alloc] init];
	delegateA.directory = directoryA;
	MADArrayCachingDirectoryDouble *delegateB = [[MADArrayCachingDirectoryDouble alloc] init];
	delegateB.directory = directoryB;
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	[table prepareForReadOnlyCache];
	table.cacheDelegate = delegateA;
	MAD_PASS(table.storageError == nil, "read-only connection to A opens: %s", [[table.storageError description] UTF8String]);
	MAD_PASS(table.databaseForSelects != nil, "read-only A has a selects connection");
	NSData *bytesBefore = [NSData dataWithContentsOfURL:[directoryA URLByAppendingPathComponent:@"7.maddb"]];
	table.cacheDelegate = delegateB;
	MAD_PASS(table.storageError != nil, "failed read-only reopen after privacy preparation records the error");
	MAD_PASS(table.databaseForSelects == nil, "failed read-only reopen detaches the stale A connection");
	error = nil;
	MAD_PASS([table dataForRow:1 column:@"name" error:&error] == nil && error != nil,
			 "read after failed read-only reopen reports the failure");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:[directoryA URLByAppendingPathComponent:@"7.maddb"]], bytesBefore,
				   "failed read-only reopen left A's file bytes unchanged");
	// A loadWithPlist failure must also detach old connections and not leave a
	// previous generation reachable through stale state.
	table.cacheDelegate = delegateA;
	MAD_PASS(table.databaseForSelects != nil, "reconnect to A succeeds before loadWithPlist failure");
	NSMutableDictionary *badPlist = [NSMutableDictionary dictionary];
	badPlist[@"urlFastCache"] = [NSString stringWithFormat:@"%@/%@", directoryB.path, @"7.maddb"];
	NSError *loadError = nil;
	MAD_PASS(![table loadWithPlist:badPlist error:&loadError], "invalid plist load fails");
	MAD_PASS(loadError != nil, "invalid plist load reports an error");
	MAD_PASS(table.databaseForSelects == nil, "failed loadWithPlist detaches the previous connection");
	MAD_PASS(table.storageError != nil, "failed loadWithPlist records the failure state: %s", [[table.storageError description] UTF8String]);
	[table closeConnections];
	removeTempDirectory(directoryA);
	removeTempDirectory(directoryB);
}

static void testArrayCachingLegacyBulkCompletionAndReopenFailure(void) {
	NSURL *directory = makeTempDirectory();
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = directory;
	MADArrayCaching *cache = [[MADArrayCaching alloc] initWithIdentifier:@"correctionLegacy"
														  cachedDelegate:delegate
																   types:[NSSet setWithObject:[NSString class]]];
	NSError *error = nil;
	MAD_PASS([cache initializeDatabaseWithError:&error], "legacy cache initializes: %s", [[error description] UTF8String]);
	[cache beginBulkInserts];
	[cache addObject:@"alpha"];
	[cache addObject:@"bravo"];
	[cache endBulkInserts];
	MAD_PASS(cache.bulkInsertError == nil, "successful legacy bulk completion has no error");
	MAD_PASS(cache.state == MADArrayCachingStateLoaded, "successful legacy bulk completion is Loaded");
	MAD_PASS_EQUAL(@(cache.count), @2, "successful legacy bulk completion reads the committed count");
	MAD_PASS_EQUAL([cache objectAtIndex:0], @"alpha", "legacy bulk page 0 reads back");
	MAD_PASS_EQUAL([cache objectAtIndex:1], @"bravo", "legacy bulk page 1 reads back");
	[cache finalizeDatabase];

	MADArrayCachingDirectoryDouble *delegateFail = [[MADArrayCachingDirectoryDouble alloc] init];
	delegateFail.directory = directory;
	MADArrayCaching *failing = [[MADArrayCaching alloc] initWithIdentifier:@"correctionLegacyFail"
														   cachedDelegate:delegateFail
																	types:[NSSet setWithObject:[NSString class]]];
	MAD_PASS([failing initializeDatabaseWithError:NULL], "failing legacy cache initializes with error:NULL");
	[failing beginBulkInserts];
	[failing addObject:@"committed-in-A"];
	NSURL *blocker = [directory URLByAppendingPathComponent:@"not-a-directory"];
	[[NSFileManager defaultManager] createFileAtPath:blocker.path contents:[NSData data] attributes:nil];
	delegateFail.directory = blocker;
	[failing endBulkInserts];
	MAD_PASS(failing.bulkInsertError != nil, "legacy end-bulk reopen refusal is recorded even without an error output");
	MAD_PASS(failing.state == MADArrayCachingStateUnknown, "legacy end-bulk reopen refusal leaves Unknown state");
	MAD_PASS_EQUAL(@(failing.count), @0, "failed legacy reopen exposes no stale count");
	error = nil;
	id object = @"sentinel";
	MAD_PASS(![failing objectAtIndex:0 object:&object error:&error] && error != nil,
			 "failed legacy reopen read returns NO with an error");
	NSError *firstError = [failing.bulkInsertError copy];
	[failing endBulkInserts];
	MAD_PASS(failing.bulkInsertError != nil &&
			 [failing.bulkInsertError.domain isEqualToString:firstError.domain] &&
			 failing.bulkInsertError.code == firstError.code,
			 "legacy bulk error preserves the first failure across retries");
	// A's transaction committed and closed; a fresh cache on A still reads the row.
	delegateFail.directory = directory;
	error = nil;
	MAD_PASS([failing initializeDatabaseWithError:&error], "legacy cache reinitializes after failure: %s", [[error description] UTF8String]);
	MAD_PASS(failing.bulkInsertError == nil, "successful legacy reinitialization clears the error");
	MAD_PASS_EQUAL(@(failing.count), @1, "committed A row is readable after the failed reopen");
	MAD_PASS_EQUAL([failing objectAtIndex:0], @"committed-in-A", "committed A value is intact");
	[failing finalizeDatabase];
	removeTempDirectory(directory);
}

static void testArrayCachingLegacyStatementPreparationFailure(void) {
	NSURL *directoryA = makeTempDirectory();
	NSURL *directoryB = makeTempDirectory();
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = directoryA;
	MADArrayCaching *cache = [[MADArrayCaching alloc] initWithIdentifier:@"correctionPrep"
														  cachedDelegate:delegate
																   types:[NSSet setWithObject:[NSString class]]];
	MAD_PASS([cache initializeDatabaseWithError:NULL], "legacy preparation cache initializes");
	[cache beginBulkInserts];
	[cache addObject:@"alpha-in-A"];
	NSURL *badURL = [directoryB URLByAppendingPathComponent:@"correctionPrep.madac"];
	NSError *error = nil;
	MAD_PASS([MADPrivateStorage prepareManagedFileAtURL:badURL createIfMissing:YES error:&error],
			 "private wrong-schema B file created: %s", [[error description] UTF8String]);
	sqlite3 *handle = NULL;
	MAD_PASS(sqlite3_open(badURL.path.UTF8String, &handle) == SQLITE_OK, "wrong-schema B opens");
	if (handle != NULL) {
		sqlite3_exec(handle, "CREATE TABLE wrong_schema (x INTEGER);", NULL, NULL, NULL);
		sqlite3_close(handle);
	}
	delegate.directory = directoryB;
	[cache endBulkInserts];
	MAD_PASS(cache.bulkInsertError != nil, "failed statement preparation after bulk completion is recorded");
	MAD_PASS(cache.state == MADArrayCachingStateUnknown, "failed statement preparation leaves Unknown state");
	MAD_PASS_EQUAL(@(cache.count), @0, "failed statement preparation exposes no count");
	error = nil;
	id object = nil;
	MAD_PASS(![cache objectAtIndex:0 object:&object error:&error] && error != nil,
			 "failed statement preparation read returns NO with an error");
	delegate.directory = directoryA;
	error = nil;
	MAD_PASS([cache initializeDatabaseWithError:&error], "legacy cache reinitializes on A: %s", [[error description] UTF8String]);
	MAD_PASS_EQUAL(@(cache.count), @1, "transaction committed to A before the failed preparation");
	MAD_PASS_EQUAL([cache objectAtIndex:0], @"alpha-in-A", "A row is intact after failed B preparation");
	[cache finalizeDatabase];
	removeTempDirectory(directoryA);
	removeTempDirectory(directoryB);
}

static void testLayoutInitializationFailureClearsOldStateAndDecodedPages(void) {
	NSURL *directoryA = makeTempDirectory();
	NSURL *directoryB = makeTempDirectory();
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = directoryA;
	MADArrayCaching *cache = MADLayoutPortCache(directoryA, delegate, MADLayoutRecordKindRowIDs,
												MADLayoutPortDigestA(), 1048576, @"correctionLayoutih{612, 792}_gen");
	[cache beginBulkInserts];
	for (NSUInteger i = 0; i < 2; i++) [cache addObject:MADLayoutPortPage(i)];
	[cache endBulkInserts];
	MAD_PASS(cache.bulkInsertError == nil, "layout fixture bulk succeeds");
	MAD_PASS_EQUAL([cache objectAtIndex:0], MADLayoutPortPage(0), "layout fixture page readable");
	MAD_PASS(cache.decodedByteUsage > 0, "layout decoded page retained before failure");
	NSURL *blocker = [directoryB URLByAppendingPathComponent:@"not-a-directory"];
	[[NSFileManager defaultManager] createFileAtPath:blocker.path contents:[NSData data] attributes:nil];
	delegate.directory = blocker;
	NSError *error = nil;
	MAD_PASS(![cache initializeDatabaseWithError:&error], "layout reinitialization against an invalid namespace fails");
	MAD_PASS(error != nil, "layout reinitialization failure reports an error even from previous state");
	MAD_PASS(cache.state == MADArrayCachingStateUnknown, "failed layout reinitialization leaves Unknown state");
	MAD_PASS(cache.bulkInsertError != nil, "failed layout reinitialization records the failure");
	MAD_PASS_EQUAL(@(cache.decodedByteUsage), @0, "failed layout reinitialization clears decoded pages");
	MAD_PASS_EQUAL(@(cache.count), @0, "failed layout reinitialization exposes no stale count");
	id object = nil;
	error = nil;
	MAD_PASS(![cache objectAtIndex:0 object:&object error:&error] && error != nil,
			 "failed layout reinitialization refuses reads with an error");
	delegate.directory = directoryA;
	error = nil;
	MAD_PASS([cache initializeDatabaseWithError:&error], "layout cache recovers on its original namespace: %s", [[error description] UTF8String]);
	MAD_PASS(cache.state == MADArrayCachingStateLoaded, "recovered layout cache is Loaded");
	MAD_PASS(cache.bulkInsertError == nil, "recovered layout cache clears the failure");
	MAD_PASS_EQUAL(@(cache.count), @2, "recovered layout cache count is correct");
	MAD_PASS_EQUAL([cache objectAtIndex:1], MADLayoutPortPage(1), "recovered layout page decodes exactly");
	[cache finalizeDatabase];
	removeTempDirectory(directoryA);
	removeTempDirectory(directoryB);
}

static void testLayoutFailedStatementPreparationIsRejected(void) {
	NSURL *directory = makeTempDirectory();
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = directory;
	MADArrayCaching *cache = MADLayoutPortCache(directory, delegate, MADLayoutRecordKindRowIDs,
												MADLayoutPortDigestA(), 1048576, @"correctionPrepLayoutih{612, 792}_gen");
	[cache beginBulkInserts];
	[cache addObject:MADLayoutPortPage(0)];
	[cache endBulkInserts];
	NSURL *storeURL = cache.storeURL;
	[cache finalizeDatabase];
	// Rebuild the manifest table with a generated column that validation can
	// read but that INSERT cannot target; validation succeeds and statement
	// preparation fails.
	MADLayoutPortExecSQL(storeURL,
		@"PRAGMA writable_schema=OFF;"
		@"BEGIN;"
		@"CREATE TABLE layout_manifest_v1_new ("
		@"id INTEGER PRIMARY KEY CHECK (id = 1),"
		@"format_version INTEGER NOT NULL,"
		@"kind INTEGER NOT NULL,"
		@"identity_digest TEXT NOT NULL,"
		@"page_count INTEGER NOT NULL,"
		@"completed INTEGER NOT NULL GENERATED ALWAYS AS (1) STORED,"
		@"manifest_checksum INTEGER NOT NULL);"
		@"INSERT INTO layout_manifest_v1_new (id, format_version, kind, identity_digest, page_count, manifest_checksum) "
		@"SELECT id, format_version, kind, identity_digest, page_count, manifest_checksum FROM layout_manifest_v1;"
		@"DROP TABLE layout_manifest_v1;"
		@"ALTER TABLE layout_manifest_v1_new RENAME TO layout_manifest_v1;"
		@"COMMIT;");
	NSError *error = nil;
	MADArrayCaching *broken = [[MADArrayCaching alloc] initWithIdentifier:@"correctionPrepLayoutih{612, 792}_gen"
														   cachedDelegate:delegate
																	types:[NSSet setWithObjects:[NSArray class], [NSNumber class], nil]
															   recordKind:MADLayoutRecordKindRowIDs
														   identityDigest:MADLayoutPortDigestA()
														decodedByteBudget:1048576];
	MAD_PASS(![broken initializeDatabaseWithError:&error], "layout statement preparation failure is reported");
	MAD_PASS(error != nil, "layout statement preparation failure has an error");
	MAD_PASS(broken.state == MADArrayCachingStateUnknown, "layout statement preparation failure leaves Unknown state");
	MAD_PASS(broken.bulkInsertError != nil, "layout statement preparation failure is recorded");
	id object = nil;
	error = nil;
	MAD_PASS(![broken objectAtIndex:0 object:&object error:&error] && error != nil,
			 "layout cache with failed preparation refuses reads");
	removeTempDirectory(directory);
}

static void testManagedConsumersRefuseFailedNamespacePreparation(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *cachesRoot = [MADURLFactory newURLForLocalCacheDirectory];
	MAD_PASS(cachesRoot != nil && cachesRoot.isFileURL, "URL factory cache root resolves");
	if (cachesRoot == nil) return;
	NSString *handle = [NSString stringWithFormat:@"plain-cache-%@", NSUUID.UUID.UUIDString];
	NSURL *failedDirectory = [cachesRoot URLByAppendingPathComponent:handle isDirectory:YES];
	NSError *error = nil;
	MAD_PASS([fileManager createDirectoryAtURL:failedDirectory withIntermediateDirectories:YES attributes:nil error:&error],
			 "pre-existing unmanaged cache directory created: %s", [[error description] UTF8String]);
#if !defined(_WIN32)
	MADCorrectionPosixSetMode(failedDirectory.path, 0755);
#else
	MAD_PASS(MADCorrectionAddEveryoneAccess(failedDirectory.path, YES), "unmanaged namespace made permissive");
#endif
	NSURL *sentinel = [failedDirectory URLByAppendingPathComponent:@"keep.txt"];
	NSData *sentinelData = [@"keep-sentinel" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([sentinelData writeToURL:sentinel options:NSDataWritingAtomic error:&error], "unmanaged sentinel written");
	NSURL *returned = [MADURLFactory newURLForLocalCacheDirectoryNamed:handle];
	MAD_PASS(returned != nil && [returned.path isEqualToString:failedDirectory.path],
			 "the factory returns the URL after namespace preparation fails");
	MAD_PASS(![MADPrivateStorage managedDirectoryIsPrivateAtURL:returned],
			 "the pre-existing namespace is not private");

	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 cacheDirectory:returned];
	MAD_PASS(table.storageError != nil, "failed namespace preparation blocks row cache open");
	MAD_PASS(table.databaseForSelects == nil,
			 "no SQLite connection attaches inside a failed namespace");
	MAD_PASS(![fileManager fileExistsAtPath:[[failedDirectory URLByAppendingPathComponent:@"7.maddb"] path]],
			 "no row database is created inside the failed namespace");

	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = returned;
	MADArrayCaching *cache = [[MADArrayCaching alloc] initWithIdentifier:@"failedNamespace"
														  cachedDelegate:delegate
																   types:[NSSet setWithObject:[NSString class]]];
	error = nil;
	MAD_PASS(![cache initializeDatabaseWithError:&error], "failed namespace preparation blocks array cache initialization");
	MAD_PASS(error != nil, "array cache initialization reports the namespace error");
	MAD_PASS(cache.state == MADArrayCachingStateUnknown, "failed array cache initialization leaves Unknown state");
	NSArray<NSString *> *contents = [fileManager contentsOfDirectoryAtPath:failedDirectory.path error:NULL];
	for (NSString *name in contents) {
		MAD_PASS(![name.pathExtension isEqualToString:@"madac"] && ![name.pathExtension isEqualToString:@"maddb"],
				 "no managed cache artifact was created in the failed namespace: %s", [name UTF8String]);
	}
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:sentinel], sentinelData, "unmanaged sentinel contents preserved");
#if !defined(_WIN32)
	MAD_PASS_EQUAL(@(MADCorrectionPosixMode(sentinel.path)), @0644, "unmanaged sentinel mode preserved");
#endif
	[fileManager removeItemAtURL:failedDirectory error:NULL];
}

@interface MADDataTableFast (MADReviewRowIdsEnumeration)
- (NSEnumerator *)enumeratorForRowIds:(NSArray *)cacheIds;
@end

static BOOL MADCorrectionErrorsMatch(NSError *left, NSError *right) {
	return left != nil && right != nil &&
		[left.domain isEqualToString:right.domain] && left.code == right.code;
}

static NSArray *MADCorrectionEnumeratedValues(id enumerator) {
	NSMutableArray *values = [NSMutableArray array];
	if (enumerator == nil) return values;
	for (id value in enumerator) {
		if (value != nil) [values addObject:value];
	}
	return values;
}

static void testDatabaseConnectionLifetimeCoversOutstandingResources(void) {
	NSURL *directory = makeTempDirectory();
	NSURL *databaseURL = [directory URLByAppendingPathComponent:@"lifetime.sqlite"];
	NSURL *copyOrdinary = [directory URLByAppendingPathComponent:@"copy-ordinary.sqlite"];
	NSURL *copyMultiple = [directory URLByAppendingPathComponent:@"copy-multiple.sqlite"];
	NSURL *copyStatement = [directory URLByAppendingPathComponent:@"copy-statement.sqlite"];
	NSURL *copyReleased = [directory URLByAppendingPathComponent:@"copy-released.sqlite"];
	NSError *error = nil;
	MAD_PASS([MADPrivateStorage prepareManagedFileAtURL:databaseURL createIfMissing:YES error:&error],
			 "lifetime fixture database path prepared: %s", [[error description] UTF8String]);
	sqlite3 *seed = NULL;
	MAD_PASS(sqlite3_open(databaseURL.path.UTF8String, &seed) == SQLITE_OK, "lifetime fixture opens");
	if (seed != NULL) {
		MAD_PASS(sqlite3_exec(seed, "CREATE TABLE people (name TEXT); INSERT INTO people VALUES('alice');",
							  NULL, NULL, NULL) == SQLITE_OK, "lifetime fixture populated");
		sqlite3_close(seed);
	}

	// Failed initialization must not leave the attempted path registered.
	NSURL *missingURL = [directory URLByAppendingPathComponent:@"missing-init.sqlite"];
	MADDatabaseSqlite3 *failedInitialization = [[MADDatabaseSqlite3 alloc] init];
	failedInitialization.databaseConnection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:missingURL];
	error = nil;
	MAD_PASS(![failedInitialization openDatabaseWithFlags:SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX error:&error] &&
			 error != nil, "failed initialization reports an error: %s", [[error description] UTF8String]);
	error = nil;
	MAD_PASS([MADPrivateStorage prepareManagedFileAtURL:missingURL createIfMissing:YES error:&error],
			 "failed initialization releases its path before subsequent creation: %s", [[error description] UTF8String]);
	error = nil;
	MAD_PASS([MADPrivateStorage writePrivateData:[@"x" dataUsingEncoding:NSUTF8StringEncoding]
											toURL:missingURL error:&error],
			 "failed initialization releases its active registration: %s", [[error description] UTF8String]);

	// Ordinary and repeated closure release the active registration.
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:databaseURL];
	MADDatabaseSqlite3 *holder = [[MADDatabaseSqlite3 alloc] init];
	holder.databaseConnection = connection;
	error = nil;
	MAD_PASS([holder openDatabaseWithFlags:SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX error:&error],
			 "ordinary holder opens: %s", [[error description] UTF8String]);
	[holder closeDatabaseConnectionIfOpen];
	[holder closeDatabaseConnectionIfOpen];
	error = nil;
	MAD_PASS([MADPrivateStorage copyPrivateFileAtURL:databaseURL toURL:copyOrdinary error:&error],
			 "ordinary repeated close releases the active registration: %s", [[error description] UTF8String]);

	// Closing one of two simultaneous connections keeps the shared file active.
	MADDatabaseSqlite3 *first = [[MADDatabaseSqlite3 alloc] init];
	first.databaseConnection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:databaseURL];
	MADDatabaseSqlite3 *second = [[MADDatabaseSqlite3 alloc] init];
	second.databaseConnection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:databaseURL];
	error = nil;
	MAD_PASS([first openDatabaseWithFlags:SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX error:&error],
			 "first simultaneous holder opens: %s", [[error description] UTF8String]);
	error = nil;
	MAD_PASS([second openDatabaseWithFlags:SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX error:&error],
			 "second simultaneous holder opens: %s", [[error description] UTF8String]);
	[first closeDatabaseConnectionIfOpen];
	error = nil;
	BOOL copiedWhileSecond = [MADPrivateStorage copyPrivateFileAtURL:databaseURL toURL:copyMultiple error:&error];
	MAD_PASS(!copiedWhileSecond && error != nil && error.code == MADPrivateStorageErrorDatabaseInUse,
			 "one of two simultaneous connections keeps the file active: %s", [[error description] UTF8String]);
	[second closeDatabaseConnectionIfOpen];
	error = nil;
	MAD_PASS([MADPrivateStorage copyPrivateFileAtURL:databaseURL toURL:copyMultiple error:&error],
			 "closing the last simultaneous connection releases the file: %s", [[error description] UTF8String]);

	// An external stepped statement keeps the SQLite connection and locks alive
	// after the wrapper closes; the wrapper must not finalize or invalidate it.
	MADDatabaseSqlite3 *statementHolder = [[MADDatabaseSqlite3 alloc] init];
	statementHolder.databaseConnection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:databaseURL];
	error = nil;
	MAD_PASS([statementHolder openDatabaseWithFlags:SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX error:&error],
			 "statement holder opens: %s", [[error description] UTF8String]);
	sqlite3 *rawHandle = (sqlite3 *)statementHolder.databaseHandle;
	sqlite3_stmt *statement = NULL;
	MAD_PASS(rawHandle != NULL &&
			 sqlite3_prepare_v2(rawHandle, "SELECT name FROM people LIMIT 1;", -1, &statement, NULL) == SQLITE_OK &&
			 statement != NULL, "external stepped statement prepares");
	MAD_PASS(statement != NULL && sqlite3_step(statement) == SQLITE_ROW, "external statement holds a row");
	MAD_PASS(statement != NULL && sqlite3_column_text(statement, 0) != NULL &&
			 strcmp((const char *)sqlite3_column_text(statement, 0), "alice") == 0,
			 "external statement reads the fixture value");
	[statementHolder closeDatabaseConnectionIfOpen];
	error = nil;
	BOOL copiedWhileStatement = [MADPrivateStorage copyPrivateFileAtURL:databaseURL toURL:copyStatement error:&error];
	MAD_PASS(!copiedWhileStatement && error != nil && error.code == MADPrivateStorageErrorDatabaseInUse,
			 "closing the wrapper does not release an outstanding statement's registration: %s", [[error description] UTF8String]);
	MAD_PASS(statement != NULL && sqlite3_column_text(statement, 0) != NULL &&
			 strcmp((const char *)sqlite3_column_text(statement, 0), "alice") == 0,
			 "the wrapper did not finalize the external statement");
	MAD_PASS(sqlite3_finalize(statement) == SQLITE_OK, "external statement finalizes after wrapper close");
	[statementHolder closeDatabaseConnectionIfOpen];
	error = nil;
	MAD_PASS([MADPrivateStorage copyPrivateFileAtURL:databaseURL toURL:copyReleased error:&error],
			 "finalizing the last statement releases the active registration: %s", [[error description] UTF8String]);
	removeTempDirectory(directory);
}

static void testDatabaseConnectionDeallocFinalizesOwnedBulkStatement(void) {
	NSURL *directory = makeTempDirectory();
	NSURL *rowURL = [directory URLByAppendingPathComponent:@"7.maddb"];
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 cacheDirectory:directory];
	[table addColumn:makeColumnWithIdentifier(@"name", MADDataTypeString)];
	NSError *error = nil;
	MAD_PASS([table addRowWithDataForFieldKeys:@{ @"name": @"bulk-owned" } error:&error],
			 "owned bulk statement fixture row inserted: %s", [[error description] UTF8String]);
	MADDatabaseSqlite3 *inserts = [table valueForKey:@"databaseForInserts"];
	sqlite3 *rawHandle = inserts != nil ? (sqlite3 *)inserts.databaseHandle : NULL;
	MAD_PASS(rawHandle != NULL, "bulk statement wrapper handle exists");
	if (rawHandle != NULL) {
		MAD_PASS(sqlite3_exec(rawHandle, "BEGIN IMMEDIATE;", NULL, NULL, NULL) == SQLITE_OK,
				 "bulk statement fixture opens a write transaction");
	}
#if __has_feature(objc_arc)
	table = nil;
#else
	[table release];
	table = nil;
#endif
	sqlite3 *probe = NULL;
	MAD_PASS(sqlite3_open_v2(rowURL.path.UTF8String, &probe,
							 SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, NULL) == SQLITE_OK && probe != NULL,
			 "fresh probe connection opens after wrapper dealloc");
	int beginResult = SQLITE_MISUSE;
	if (probe != NULL) {
		sqlite3_busy_timeout(probe, 0);
		beginResult = sqlite3_exec(probe, "BEGIN IMMEDIATE;", NULL, NULL, NULL);
		if (beginResult == SQLITE_OK) sqlite3_exec(probe, "ROLLBACK;", NULL, NULL, NULL);
		sqlite3_close(probe);
	}
	MAD_PASS(beginResult == SQLITE_OK,
			 "wrapper dealloc finalizes its owned bulk statement and releases the write lock (code %d)",
			 beginResult);
	NSURL *copyURL = [directory URLByAppendingPathComponent:@"dealloc-copy.sqlite"];
	error = nil;
	MAD_PASS([MADPrivateStorage copyPrivateFileAtURL:rowURL toURL:copyURL error:&error],
			 "wrapper dealloc releases the active registration: %s", [[error description] UTF8String]);
	removeTempDirectory(directory);
}

static void testDataTableFastEnumeratorsRefuseFailedLoadBeforeUrlReplacement(void) {
	NSURL *directoryA = makeTempDirectory();
	NSURL *directoryB = makeTempDirectory();
	NSError *error = nil;
	MADDataTableFast *seedA = MADCorrectionSeedFastTable(directoryA, @"alpha", &error);
	MAD_PASS(error == nil, "enumerator fixture A seeded: %s", [[error description] UTF8String]);
	NSDictionary *plistA = [[seedA copyPlist] copy];
	[seedA closeConnections];
	MADDataTableFast *seedB = MADCorrectionSeedFastTable(directoryB, @"bravo", &error);
	MAD_PASS(error == nil, "enumerator fixture B seeded: %s", [[error description] UTF8String]);
	NSDictionary *plistB = [[seedB copyPlist] copy];
	[seedB closeConnections];
	MADArrayCachingDirectoryDouble *delegateA = [[MADArrayCachingDirectoryDouble alloc] init];
	delegateA.directory = directoryA;
	MADArrayCachingDirectoryDouble *delegateB = [[MADArrayCachingDirectoryDouble alloc] init];
	delegateB.directory = directoryB;
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	table.cacheDelegate = delegateA;
	error = nil;
	MAD_PASS([table loadWithPlist:plistA error:&error], "enumerator fixture A loads: %s", [[error description] UTF8String]);
	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES]]];
	MAD_PASS(table.sortDescriptors.count == 1, "enumerator fixture has a grouping sort descriptor");
	MAD_PASS_EQUAL(MADCorrectionEnumeratedValues([table enumeratorForAllObjectsSorted]), (@[ @{ @"ROWID": @1, @"name": @"alpha" } ]),
				   "healthy sorted enumerator returns A");
	MAD_PASS_EQUAL(MADCorrectionEnumeratedValues([table enumeratorForKeyObjectsSorted]), (@[ @{ @"ROWID": @1, @"name": @"alpha" } ]),
				   "healthy key enumerator returns A");
	MAD_PASS_EQUAL(MADCorrectionEnumeratedValues([table enumeratorForAllObjectsSortedRowIdOnly]), (@[ @1 ]),
				   "healthy row-id enumerator returns A's row id");
	MAD_PASS_EQUAL(MADCorrectionEnumeratedValues([table enumeratorForRowIds:@[@1]]), (@[ @{ @"ROWID": @1, @"name": @"alpha" } ]),
				   "healthy explicit row-id enumerator returns A");
	MAD_PASS_EQUAL(MADCorrectionEnumeratedValues([table objectEnumerator]), (@[ @{ @"ROWID": @1, @"name": @"alpha" } ]),
				   "healthy ordinary enumerator returns A");
	NSURL *rowURL_A = [directoryA URLByAppendingPathComponent:@"7.maddb"];
	NSData *bytesA = [NSData dataWithContentsOfURL:rowURL_A];
	MAD_PASS(bytesA.length > 0, "database A has bytes before failed load");

	// Missing column keys fails inside super's map load before `_urlFastCache`
	// is replaced, so the previous A URL is still reachable if the convenience
	// enumerators bypass storageError.
	error = nil;
	MAD_PASS(![table loadWithPlist:@{} error:&error], "invalid map load before URL replacement fails");
	MAD_PASS(error != nil && table.storageError != nil, "failed map load records storageError");
	NSURL *heldURL = [table valueForKey:@"urlFastCache"];
	MAD_PASS(heldURL != nil && [heldURL.path isEqualToString:rowURL_A.path],
			 "failed map load left the previous A URL in place");

	MADDataTableObjectEnumerator *sorted = (MADDataTableObjectEnumerator *)[table enumeratorForAllObjectsSorted];
	MAD_PASS(sorted != nil && MADCorrectionErrorsMatch(sorted.error, table.storageError),
			 "sorted enumerator reports the stored failure");
	MAD_PASS_EQUAL(MADCorrectionEnumeratedValues(sorted), (@[]), "failed sorted enumerator yields no rows");
	MADDataTableSingleColumnEnumerator *rowIds = (MADDataTableSingleColumnEnumerator *)[table enumeratorForAllObjectsSortedRowIdOnly];
	MAD_PASS(rowIds != nil && MADCorrectionErrorsMatch(rowIds.error, table.storageError),
			 "single-column enumerator reports the stored failure");
	MAD_PASS_EQUAL(MADCorrectionEnumeratedValues(rowIds), (@[]), "failed row-id enumerator yields no rows");
	MADDataTableObjectEnumerator *keys = (MADDataTableObjectEnumerator *)[table enumeratorForKeyObjectsSorted];
	MAD_PASS(keys != nil && MADCorrectionErrorsMatch(keys.error, table.storageError),
			 "key-object enumerator reports the stored failure");
	MAD_PASS_EQUAL(MADCorrectionEnumeratedValues(keys), (@[]), "failed key-object enumerator yields no rows");
	MADDataTableObjectEnumerator *byIds = (MADDataTableObjectEnumerator *)[table enumeratorForRowIds:@[@1]];
	MAD_PASS(byIds != nil && MADCorrectionErrorsMatch(byIds.error, table.storageError),
			 "explicit row-id enumerator reports the stored failure");
	MAD_PASS_EQUAL(MADCorrectionEnumeratedValues(byIds), (@[]), "failed explicit row-id enumerator yields no rows");
	MADDataTableObjectEnumerator *ordinary = (MADDataTableObjectEnumerator *)[table objectEnumerator];
	MAD_PASS(ordinary != nil && MADCorrectionErrorsMatch(ordinary.error, table.storageError),
			 "ordinary enumerator carries the stored failure instead of reporting success");
	MAD_PASS_EQUAL(MADCorrectionEnumeratedValues(ordinary), (@[]), "failed ordinary enumerator yields no rows");
	NSError *sliceError = nil;
	MAD_PASS([table objectEnumeratorFromRow:0 limit:NSNotFound error:&sliceError] == nil &&
			 MADCorrectionErrorsMatch(sliceError, table.storageError),
			 "error-carrying slice enumeration refuses the failed table");
	MAD_PASS([table objectsForGroupKeys:@[] error:&sliceError] == nil &&
			 sliceError != nil, "grouping lookup refuses the failed table");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:rowURL_A], bytesA, "failed enumerations leave database A bytes unchanged");
	MAD_PASS_EQUAL(@(MADCorrectionRowCount(rowURL_A)), @1, "database A still has only its row");

	// Explicit recovery to B clears the failure and enumerates B only.
	table.cacheDelegate = delegateB;
	error = nil;
	MAD_PASS([table loadWithPlist:plistB error:&error], "explicit recovery load from B succeeds: %s", [[error description] UTF8String]);
	MAD_PASS(table.storageError == nil, "successful explicit load clears the stored failure");
	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES]]];
	MAD_PASS_EQUAL(MADCorrectionEnumeratedValues([table enumeratorForAllObjectsSorted]), (@[ @{ @"ROWID": @1, @"name": @"bravo" } ]),
				   "recovered sorted enumerator returns B");
	MAD_PASS_EQUAL(MADCorrectionEnumeratedValues([table enumeratorForKeyObjectsSorted]), (@[ @{ @"ROWID": @1, @"name": @"bravo" } ]),
				   "recovered key enumerator returns B");
	MAD_PASS_EQUAL(MADCorrectionEnumeratedValues([table enumeratorForAllObjectsSortedRowIdOnly]), (@[ @1 ]),
				   "recovered row-id enumerator returns B's row id");
	MAD_PASS_EQUAL(MADCorrectionEnumeratedValues([table enumeratorForRowIds:@[@1]]), (@[ @{ @"ROWID": @1, @"name": @"bravo" } ]),
				   "recovered explicit row-id enumerator returns B");
	MAD_PASS_EQUAL(MADCorrectionEnumeratedValues([table objectEnumerator]), (@[ @{ @"ROWID": @1, @"name": @"bravo" } ]),
				   "recovered ordinary enumerator returns B");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:rowURL_A], bytesA, "recovery to B leaves database A bytes unchanged");
	[table closeConnections];
	removeTempDirectory(directoryA);
	removeTempDirectory(directoryB);
}

static void testFileSystemPathUTF8RoundTrip(void) {
	// The SQLite open boundary takes the URL's UTF-8 filesystem representation
	// (NSURL+FileSystem.m): prove a non-ASCII directory and database name round
	// trip through sqlite3_open_v2, table creation and the on-disk check.
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-sqlite-路径-%@", NSUUID.UUID.UUIDString]];
	NSError *error = nil;
	MAD_PASS([fileManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:&error],
			 "the non-ASCII directory is created");
	NSString *databasePath = [directory stringByAppendingPathComponent:@"数据-é.sqlite"];
	NSURL *databaseURL = [NSURL fileURLWithPath:databasePath];
	sqlite3 *database = NULL;
	int result = sqlite3_open_v2(databaseURL.fileSystemRepresentation, &database,
								 SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, NULL);
	MAD_PASS(result == SQLITE_OK && database != NULL, "SQLite opens the non-ASCII UTF-8 path: %s",
			 database != NULL ? sqlite3_errmsg(database) : "no handle");
	if (database != NULL) {
		char *message = NULL;
		result = sqlite3_exec(database, "CREATE TABLE t (v TEXT); INSERT INTO t VALUES('ok');",
							  NULL, NULL, &message);
		MAD_PASS(result == SQLITE_OK, "SQLite creates and fills the table: %s", message != NULL ? message : "ok");
		sqlite3_free(message);
		sqlite3_close(database);
	}
	MAD_PASS([fileManager fileExistsAtPath:databasePath], "the non-ASCII database file exists on disk");
	[fileManager removeItemAtPath:directory error:NULL];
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
	MAD_TEST(testLoadWithPlistRefusesHistoricalAbsoluteUrlOutsideNamespace),
	MAD_TEST(testLoadWithPlistRefusesPermissiveHistoricalAbsoluteUrlInNamespace),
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
	MAD_TEST(testConnectWithConnectionPreservesPreExistingZeroByteFile),
	MAD_TEST(testConnectWithConnectionPreservesDirectoryAtSourcePath),
	MAD_TEST(testConnectWithConnectionPreservesInvalidNonEmptySource),
	MAD_TEST(testConnectWithConnectionPreservesTwoGiBSizeBoundarySources),
	MAD_TEST(testReadWriteSourceOpenOnMissingPathDoesNotCreateFile),
	MAD_TEST(testResolvedSourcePathPreservesZeroByteAndLargeCandidates),
	MAD_TEST(testDecimalCompareScalarIsExactNullSafeAndRejectsMalformedText),
	MAD_TEST(testExecuteSQLWithParametersBindsExactValues),
	MAD_TEST(testExecuteSQLWithParametersFiltersRepeatedAndRejectsBadBindings),
	MAD_TEST(testExecuteSQLWithParametersCancellationStopsTheStatement),
	MAD_TEST(testExecuteSQLIntoFastTablePreservesMixedTypesAndNonFiniteValidation),
	MAD_TEST(testLayoutRecordGoldenAndMalformed),
	MAD_TEST(testLayoutStoreGoldenNamespacePublicationAndDamage),
	MAD_TEST(testLayoutStoreRejectsIncompletePublicationAndRollsBack),
	MAD_TEST(testLayoutDecodedCacheBudgetZeroOversizeEvictionAndConcurrency),
	MAD_TEST(testLayoutStoreStressMutatedDuplicatedReorderedForeignAndLegacy),
	MAD_TEST(testExecuteSQLRejectsMalformedBinaryBindingsAndWrongCount),
	MAD_TEST(testExecuteSQLBulkStatementRetriesWithoutStaleBindingsOrNull),
	MAD_TEST(testSourceAcquisitionRefusesInvalidUTF8OnArrayAndDictionaryPaths),
	MAD_TEST(testSourceAcquisitionPreservesNullEmptyEmbeddedNulZeroAndUnicode),
	MAD_TEST(testFileSystemPathUTF8RoundTrip),
			  MAD_TEST(testDataTableFastFailedReconnectDetachesStaleConnections),
			  MAD_TEST(testDataTableFastFailedReadOnlyTransitionDetachesStaleConnection),
			  MAD_TEST(testArrayCachingLegacyBulkCompletionAndReopenFailure),
			  MAD_TEST(testArrayCachingLegacyStatementPreparationFailure),
			  MAD_TEST(testLayoutInitializationFailureClearsOldStateAndDecodedPages),
			  MAD_TEST(testLayoutFailedStatementPreparationIsRejected),
			  MAD_TEST(testManagedConsumersRefuseFailedNamespacePreparation),
			  MAD_TEST(testDatabaseConnectionLifetimeCoversOutstandingResources),
			  MAD_TEST(testDatabaseConnectionDeallocFinalizesOwnedBulkStatement),
			  MAD_TEST(testDataTableFastEnumeratorsRefuseFailedLoadBeforeUrlReplacement));
