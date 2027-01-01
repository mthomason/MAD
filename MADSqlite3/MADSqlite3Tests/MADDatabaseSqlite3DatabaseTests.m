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
#import <MADFoundation/MADPrivateStorage.h>
#import <MADFoundation/MADURLFactory.h>

#import <MADSqlite3/MADDatabaseSqlite3.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>
#import <MADSqlite3/MADArrayCaching.h>
#import <MADSqlite3/MADLayoutRecord.h>
#import <MADSqlite3/MADDataTableFast.h>
#import "MADDataTableObjectEnumerator.h"
#import "MADDataTableSingleColumnEnumerator.h"

#import <MADFoundation/MADCacheProtocol.h>
#import <MADFoundation/MADDataTable.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADAPI/MADDatabaseField.h>
#import <MADAPI/MADDatabaseDataBinding.h>
#import <MADAPI/MADQuery.h>
#import <MADAPI/MADConnectionsPropertiesProtocol.h>

#import "sqlite3.h"
#import <TargetConditionals.h>
#include <limits.h>
#include <string.h>
#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>

#pragma mark - BUG-112 source-file fixtures

// Independent metadata inspection for the source-preservation tests.  It reads
// the platform's 64-bit length and kind directly, so the assertions also cover
// files above 2 GiB without depending on Foundation's attributes path.
static BOOL MADSourceTestInspectPath(NSString *path, BOOL *outExists, BOOL *outRegular, unsigned long long *outLength) {
	if (outExists != NULL) *outExists = NO;
	if (outRegular != NULL) *outRegular = NO;
	if (outLength != NULL) *outLength = 0;
	struct stat st;
	memset(&st, 0, sizeof(st));
	if (path.length == 0 || stat(path.fileSystemRepresentation, &st) != 0) return NO;
	if (outExists != NULL) *outExists = YES;
	if (outRegular != NULL) *outRegular = S_ISREG(st.st_mode) ? YES : NO;
	if (outLength != NULL) *outLength = (unsigned long long)st.st_size;
	return YES;
}

static BOOL MADSourceTestCreateSparseFile(NSString *path, unsigned long long length) {
	int descriptor = open(path.fileSystemRepresentation, O_CREAT | O_WRONLY | O_TRUNC, 0600);
	if (descriptor < 0) return NO;
	int result = ftruncate(descriptor, (off_t)length);
	int savedErrno = errno;
	if (close(descriptor) != 0 && result == 0) {
		result = -1;
		savedErrno = errno;
	}
	errno = savedErrno;
	return result == 0;
}

@interface MADSourceTestCredentials : NSObject <MADConnectionsPropertiesProtocol>
@property (nonatomic, copy) NSString *host;
@property (nonatomic, copy) NSString *database;
@end

@implementation MADSourceTestCredentials
@end

// Minimal MADCacheProtocol implementation that points MADArrayCaching at a
// caller-supplied directory.
typedef struct {
	__unsafe_unretained MADArrayCaching *cache;
	int32_t *mismatches;
} MADLayoutConcurrentContext;

static void MADLayoutConcurrentReader(void *rawContext, size_t worker) {
	MADLayoutConcurrentContext *context = (MADLayoutConcurrentContext *)rawContext;
	MADArrayCaching *shared = context->cache;
	for (NSUInteger iteration = 0; iteration < 20; iteration++) {
		NSUInteger index = (worker * 3 + iteration) % 12;
		@autoreleasepool {
			NSArray<NSNumber *> *values = [shared objectAtIndex:index];
			NSArray<NSNumber *> *expected = @[ @(index * 100 + 1), @(index * 100 + 2), @(index * 100 + 3) ];
			if (![values isEqualToArray:expected]) __sync_fetch_and_add(context->mismatches, 1);
		}
	}
}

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
// destination implements it (MADQLSourceSink and other publication sinks do).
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

@interface MADDataTableFast (MADReviewRowIdsEnumeration)
- (NSEnumerator *)enumeratorForRowIds:(NSArray *)cacheIds;
@end

@interface MADDatabaseSqlite3DatabaseTests : XCTestCase
@property (nonatomic, strong) NSURL *tempDirectory;
@property (nonatomic, strong) NSURL *databaseURL;
@property (nonatomic, strong) MADArrayCachingDirectoryDouble *retainedLayoutDelegate;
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
	self.retainedLayoutDelegate = nil;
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

#pragma mark - Versioned layout records and store

static NSData *MADLayoutTestHex(NSString *hex) {
	NSMutableData *data = [NSMutableData dataWithCapacity:hex.length / 2];
	for (NSUInteger i = 0; i + 1 < hex.length; i += 2) {
		unsigned int byte = 0;
		NSScanner *scanner = [NSScanner scannerWithString:[hex substringWithRange:NSMakeRange(i, 2)]];
		[scanner scanHexInt:&byte];
		uint8_t value = (uint8_t)byte;
		[data appendBytes:&value length:1];
	}
	return data;
}

static void MADLayoutTestExecSQL(NSURL *url, NSString *sql) {
	sqlite3 *handle = NULL;
	if (sqlite3_open(url.path.UTF8String, &handle) != SQLITE_OK) { sqlite3_close(handle); return; }
	sqlite3_exec(handle, sql.UTF8String, NULL, NULL, NULL);
	sqlite3_close(handle);
}

static NSString *MADLayoutTestDigestA(void) {
	return @"0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";
}

static NSString *MADLayoutTestDigestB(void) {
	return @"fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210";
}

static NSData *MADLayoutTestReadRecord(NSURL *url, NSUInteger page) {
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

static BOOL MADLayoutTestWriteRecord(NSURL *url, NSUInteger page, NSData *record) {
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

- (MADArrayCaching *)makeLayoutCacheKind:(MADLayoutRecordKind)kind
								  digest:(NSString *)digest
								  budget:(NSUInteger)budget
							  identifier:(NSString *)identifier {
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = self.tempDirectory;
	self.retainedLayoutDelegate = delegate;
	NSSet *types = [NSSet setWithObjects:[NSArray class], [NSNumber class], nil];
	MADArrayCaching *cache = [[MADArrayCaching alloc] initWithIdentifier:identifier
														  cachedDelegate:delegate
																   types:types
															  recordKind:kind
														  identityDigest:digest
													   decodedByteBudget:budget];
	XCTAssertTrue([cache initializeDatabaseWithError:NULL]);
	return cache;
}

- (NSArray<NSNumber *> *)layoutValuesForPage:(NSUInteger)page {
	return @[ @(page * 100 + 1), @(page * 100 + 2), @(page * 100 + 3) ];
}

- (void)testLayoutRecordGoldenRowIDRecord {
	const uint64_t values[] = { 0, 1, 0xffffffffffffffffULL, 0x0020000000000001ULL };
	uint64_t hash = MADLayoutRecordHashIdentityString(@"abc");
	XCTAssertEqual(hash, 0xe71fa2190541574bULL);
	NSData *raw = MADLayoutRecordEncodeRowIDValues(values, 4, 7, 0x0102030405060708ULL, NULL);
	NSData *fromNumbers = MADLayoutRecordEncodeRowIDs(@[ @0, @1, @(-1LL), @9007199254740993LL ],
													  7, 0x0102030405060708ULL, NULL);
	NSData *golden = MADLayoutTestHex(@"4d414450473030310101000004000000070000000000000008070605040302013c3ec2373a9cd09100000000000000000100000000000000ffffffffffffffff0100000000002000");
	XCTAssertEqualObjects(raw, golden, @"portable golden row-ID record");
	XCTAssertEqualObjects(fromNumbers, golden, @"NSNumber row IDs write the exact same bits");
	XCTAssertTrue(MADLayoutRecordIsModernRecord(golden));
	NSError *error = nil;
	NSArray<NSNumber *> *decoded = MADLayoutRecordDecodeRowIDs(golden, 7, 0x0102030405060708ULL, &error);
	XCTAssertNotNil(decoded, @"%@", error);
	XCTAssertEqual(decoded.count, (NSUInteger)4);
	XCTAssertEqual(decoded[0].unsignedLongLongValue, 0ULL);
	XCTAssertEqual(decoded[1].unsignedLongLongValue, 1ULL);
	XCTAssertEqual(decoded[2].unsignedLongLongValue, 0xffffffffffffffffULL);
	XCTAssertEqual(decoded[3].unsignedLongLongValue, 0x0020000000000001ULL);
	NSData *empty = MADLayoutRecordEncodeRowIDValues(NULL, 0, 0, 0, NULL);
	XCTAssertEqualObjects(empty, MADLayoutTestHex(@"4d414450473030310101000000000000000000000000000000000000000000003f4a5672840d2fd4"));
	NSError *floatError = nil;
	XCTAssertNil(MADLayoutRecordEncodeRowIDs(@[ @1.5 ], 0, 1, &floatError), @"floating-point row IDs are refused");
	XCTAssertEqual(floatError.code, (NSInteger)MADLayoutRecordErrorInvalidInput);
}

- (void)testLayoutRecordGoldenSectionRecordAndValidation {
	MADLayoutRecordSection sections[2] = {
		{ (int16_t)5, 0xffffffffffffffffULL, 0xffffffffffffffffULL },
		{ (int16_t)1, 0, 42 },
	};
	NSData *encoded = MADLayoutRecordEncodeSectionValues(sections, 2, 2, 0xfedcba9876543210ULL, NULL);
	NSData *golden = MADLayoutTestHex(@"4d41445047303031010200000200000002000000000000001032547698badcfe442ae6c1b9e0a07805000000ffffffffffffffffffffffffffffffff0100000000000000000000002a00000000000000");
	XCTAssertEqualObjects(encoded, golden, @"portable golden section record");
	uint32_t count = 0;
	const uint8_t *payload = NULL;
	NSError *error = nil;
	XCTAssertTrue(MADLayoutRecordValidate(golden, MADLayoutRecordKindSections, 2, 0xfedcba9876543210ULL, &count, &payload, &error), @"%@", error);
	XCTAssertEqual(count, (uint32_t)2);
	MADLayoutRecordSection first, second;
	XCTAssertTrue(MADLayoutRecordReadSectionAt(payload, 0, &first));
	XCTAssertTrue(MADLayoutRecordReadSectionAt(payload, 1, &second));
	XCTAssertEqual(first.sectionType, 5);
	XCTAssertEqual(first.groupLevel, UINT64_MAX);
	XCTAssertEqual(first.rowID, UINT64_MAX);
	XCTAssertEqual(second.sectionType, 1);
	XCTAssertEqual(second.groupLevel, 0ULL);
	XCTAssertEqual(second.rowID, 42ULL);
	MADLayoutRecordSection invalid = { (int16_t)8, 0, 0 };
	NSError *encodeError = nil;
	XCTAssertNil(MADLayoutRecordEncodeSectionValues(&invalid, 1, 0, 0, &encodeError));
	XCTAssertEqual(encodeError.code, (NSInteger)MADLayoutRecordErrorInvalidSectionType);
}

- (void)testLayoutRecordMalformedRecordsAreRejected {
	NSData *golden = MADLayoutTestHex(@"4d414450473030310101000004000000070000000000000008070605040302013c3ec2373a9cd09100000000000000000100000000000000ffffffffffffffff0100000000002000");
	uint32_t count = 99;
	const uint8_t *payload = (const uint8_t *)"x";
	NSError *error = nil;
	XCTAssertFalse(MADLayoutRecordValidate(nil, MADLayoutRecordKindRowIDs, 7, 0x0102030405060708ULL, &count, &payload, &error));
	XCTAssertEqual(error.code, (NSInteger)MADLayoutRecordErrorInvalidLength);
	XCTAssertFalse(MADLayoutRecordValidate(golden, MADLayoutRecordKindSections, 7, 0x0102030405060708ULL, &count, &payload, &error));
	XCTAssertEqual(error.code, (NSInteger)MADLayoutRecordErrorInvalidKind);
	XCTAssertFalse(MADLayoutRecordValidate(golden, MADLayoutRecordKindRowIDs, 8, 0x0102030405060708ULL, &count, &payload, &error));
	XCTAssertEqual(error.code, (NSInteger)MADLayoutRecordErrorPageIdentityMismatch);
	XCTAssertFalse(MADLayoutRecordValidate(golden, MADLayoutRecordKindRowIDs, 7, 1ULL, &count, &payload, &error));
	XCTAssertEqual(error.code, (NSInteger)MADLayoutRecordErrorContentIdentityMismatch);
	NSMutableData *mutated = [golden mutableCopy];
	uint8_t *bytes = (uint8_t *)mutated.mutableBytes;
	bytes[40] ^= 0x01;
	XCTAssertFalse(MADLayoutRecordValidate(mutated, MADLayoutRecordKindRowIDs, 7, 0x0102030405060708ULL, &count, &payload, &error));
	XCTAssertEqual(error.code, (NSInteger)MADLayoutRecordErrorChecksumMismatch);
	NSMutableData *badMagic = [golden mutableCopy];
	((uint8_t *)badMagic.mutableBytes)[0] ^= 0x01;
	XCTAssertFalse(MADLayoutRecordValidate(badMagic, MADLayoutRecordKindRowIDs, 7, 0x0102030405060708ULL, &count, &payload, &error));
	XCTAssertEqual(error.code, (NSInteger)MADLayoutRecordErrorInvalidMagic);
	NSMutableData *badVersion = [golden mutableCopy];
	((uint8_t *)badVersion.mutableBytes)[8] = 2;
	XCTAssertFalse(MADLayoutRecordValidate(badVersion, MADLayoutRecordKindRowIDs, 7, 0x0102030405060708ULL, &count, &payload, &error));
	XCTAssertEqual(error.code, (NSInteger)MADLayoutRecordErrorUnsupportedVersion);
	NSMutableData *badFlags = [golden mutableCopy];
	((uint8_t *)badFlags.mutableBytes)[10] = 1;
	XCTAssertFalse(MADLayoutRecordValidate(badFlags, MADLayoutRecordKindRowIDs, 7, 0x0102030405060708ULL, &count, &payload, &error));
	XCTAssertEqual(error.code, (NSInteger)MADLayoutRecordErrorUnsupportedFlags);
	NSData *truncated = [golden subdataWithRange:NSMakeRange(0, golden.length - 1)];
	XCTAssertFalse(MADLayoutRecordValidate(truncated, MADLayoutRecordKindRowIDs, 7, 0x0102030405060708ULL, &count, &payload, &error));
	XCTAssertEqual(error.code, (NSInteger)MADLayoutRecordErrorInvalidLength);
	NSMutableData *trailing = [golden mutableCopy];
	[trailing appendBytes:"x" length:1];
	XCTAssertFalse(MADLayoutRecordValidate(trailing, MADLayoutRecordKindRowIDs, 7, 0x0102030405060708ULL, &count, &payload, &error));
	XCTAssertEqual(error.code, (NSInteger)MADLayoutRecordErrorInvalidLength);
	NSMutableData *overflow = [golden mutableCopy];
	((uint8_t *)overflow.mutableBytes)[12] = 0xff;
	((uint8_t *)overflow.mutableBytes)[13] = 0xff;
	((uint8_t *)overflow.mutableBytes)[14] = 0xff;
	((uint8_t *)overflow.mutableBytes)[15] = 0xff;
	XCTAssertFalse(MADLayoutRecordValidate(overflow, MADLayoutRecordKindRowIDs, 7, 0x0102030405060708ULL, &count, &payload, &error));
	XCTAssertEqual(error.code, (NSInteger)MADLayoutRecordErrorCountOverflow);
	// A syntactically valid section record with an out-of-range type but a valid checksum.
	MADLayoutRecordSection sections[1] = { { (int16_t)5, UINT64_MAX, 1 } };
	NSMutableData *badSection = [MADLayoutRecordEncodeSectionValues(sections, 1, 0, 9, NULL) mutableCopy];
	uint8_t *sectionBytes = (uint8_t *)badSection.mutableBytes;
	sectionBytes[40] = 9;
	sectionBytes[41] = 0;
	uint64_t checksum = MADLayoutRecordHashBytes(sectionBytes + 8, 24, MADLayoutRecordChecksumSeed);
	checksum = MADLayoutRecordHashBytes(sectionBytes + MADLayoutRecordHeaderSize, 20, checksum);
	for (unsigned i = 0; i < 8; i++) sectionBytes[32 + i] = (uint8_t)((checksum >> (8u * i)) & 0xffu);
	XCTAssertFalse(MADLayoutRecordValidate(badSection, MADLayoutRecordKindSections, 0, 9, &count, &payload, &error));
	XCTAssertEqual(error.code, (NSInteger)MADLayoutRecordErrorInvalidSectionType);
}

- (void)testLayoutStoreNamespacePublicationAndPerPageValidation {
	MADArrayCaching *cache = [self makeLayoutCacheKind:MADLayoutRecordKindRowIDs digest:MADLayoutTestDigestA()
												 budget:1048576 identifier:@"docHashih{612, 792}_gen"];
	XCTAssertTrue(cache.usesLayoutRecords);
	XCTAssertTrue([cache.storeURL.lastPathComponent hasSuffix:@".madac"]);
	XCTAssertTrue([cache.storeURL.lastPathComponent rangeOfString:@"_v2_"].location != NSNotFound);
	XCTAssertEqual(cache.state, MADArrayCachingStateEmpty);
	NSArray<NSArray<NSNumber *> *> *pages = @[ [self layoutValuesForPage:0], [self layoutValuesForPage:1], [self layoutValuesForPage:2] ];
	[cache beginBulkInserts];
	for (NSArray<NSNumber *> *page in pages) [cache addObject:page];
	[cache endBulkInserts];
	XCTAssertNil(cache.bulkInsertError);
	XCTAssertEqual(cache.count, (NSUInteger)3);
	XCTAssertEqual(cache.state, MADArrayCachingStateLoaded);
	NSArray<NSString *> *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:self.tempDirectory.path error:NULL];
	XCTAssertEqual(files.count, (NSUInteger)1, @"only the versioned namespace file is created: %@", files);
	XCTAssertFalse([files.firstObject hasPrefix:@"docHashih{612, 792}_gen.madac"], @"older readers' legacy filename is never written");
	for (NSUInteger i = 0; i < pages.count; i++) {
		XCTAssertEqualObjects([cache objectAtIndex:i], pages[i]);
	}
	[cache finalizeDatabase];
	XCTAssertEqual(cache.decodedByteUsage, (NSUInteger)0);

	// Reopen the unchanged publication in a fresh owner: the layout hits with no rewrite.
	MADArrayCaching *reopened = [self makeLayoutCacheKind:MADLayoutRecordKindRowIDs digest:MADLayoutTestDigestA()
													budget:1048576 identifier:@"docHashih{612, 792}_gen"];
	XCTAssertEqual(reopened.count, (NSUInteger)3);
	XCTAssertEqual(reopened.state, MADArrayCachingStateLoaded);
	XCTAssertEqualObjects([reopened objectAtIndex:1], pages[1]);
	NSURL *storeURL = reopened.storeURL;
	[reopened finalizeDatabase];

	// Damage one payload byte of page 0: open still validates the manifest and
	// coverage only, and the damaged page fails at access without partial content.
	{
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
	}
	MADArrayCaching *damaged = [self makeLayoutCacheKind:MADLayoutRecordKindRowIDs digest:MADLayoutTestDigestA()
													budget:1048576 identifier:@"docHashih{612, 792}_gen"];
	XCTAssertEqual(damaged.count, (NSUInteger)3, @"open checks metadata only and does not scan payloads");
	id value = nil;
	NSError *readError = nil;
	XCTAssertFalse([damaged objectAtIndex:0 object:&value error:&readError], @"damaged page fails closed");
	XCTAssertNil(value);
	XCTAssertEqualObjects(readError.domain, MADLayoutRecordErrorDomain);
	XCTAssertEqual(readError.code, (NSInteger)MADLayoutRecordErrorChecksumMismatch);
	XCTAssertEqualObjects([damaged objectAtIndex:1], pages[1], @"undamaged pages remain readable");
	XCTAssertTrue([damaged objectAtIndex:99 object:&value error:&readError]);
	XCTAssertNil(value);
	XCTAssertNil(readError);
	[damaged finalizeDatabase];
}

- (void)testLayoutStoreDetectsIncompleteAndMismatchedPublications {
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = self.tempDirectory;
	self.retainedLayoutDelegate = delegate;
	NSSet *types = [NSSet setWithObjects:[NSArray class], [NSNumber class], nil];
	MADArrayCaching *cache = [[MADArrayCaching alloc] initWithIdentifier:@"manifestih{612, 792}_gen"
														  cachedDelegate:delegate types:types
															  recordKind:MADLayoutRecordKindRowIDs
														  identityDigest:MADLayoutTestDigestA()
													   decodedByteBudget:1048576];
	XCTAssertTrue([cache initializeDatabaseWithError:NULL]);
	[cache beginBulkInserts];
	for (NSUInteger i = 0; i < 3; i++) [cache addObject:[self layoutValuesForPage:i]];
	[cache endBulkInserts];
	XCTAssertNil(cache.bulkInsertError);
	NSURL *storeURL = cache.storeURL;
	[cache finalizeDatabase];
	NSData *original = [NSData dataWithContentsOfURL:storeURL];
	XCTAssertNotNil(original);

	void (^checkFailure)(NSString *, MADLayoutRecordErrorCode) = ^(NSString *sql, MADLayoutRecordErrorCode code) {
		if (sql.length > 0) MADLayoutTestExecSQL(storeURL, sql);
		MADArrayCaching *probe = [[MADArrayCaching alloc] initWithIdentifier:@"manifestih{612, 792}_gen"
															  cachedDelegate:delegate types:types
																  recordKind:MADLayoutRecordKindRowIDs
															  identityDigest:MADLayoutTestDigestA()
														   decodedByteBudget:1048576];
		NSError *error = nil;
		XCTAssertFalse([probe initializeDatabaseWithError:&error], @"%@ must be rejected", sql);
		XCTAssertEqualObjects(error.domain, MADLayoutRecordErrorDomain);
		XCTAssertEqual(error.code, (NSInteger)code, @"unexpected rejection code for %@", sql);
		XCTAssertEqual(probe.state, MADArrayCachingStateUnknown);
	};
	checkFailure(@"UPDATE layout_manifest_v1 SET completed = 0;", MADLayoutRecordErrorStoreManifest);
	[original writeToURL:storeURL options:NSDataWritingAtomic error:NULL];
	checkFailure(@"UPDATE layout_manifest_v1 SET identity_digest = 'fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210';", MADLayoutRecordErrorStoreManifest);
	[original writeToURL:storeURL options:NSDataWritingAtomic error:NULL];
	checkFailure(@"UPDATE layout_manifest_v1 SET manifest_checksum = manifest_checksum + 1;", MADLayoutRecordErrorStoreManifest);
	[original writeToURL:storeURL options:NSDataWritingAtomic error:NULL];
	checkFailure(@"DELETE FROM layout_pages_v1 WHERE page_index = 1;", MADLayoutRecordErrorStoreCoverage);
	[original writeToURL:storeURL options:NSDataWritingAtomic error:NULL];
	checkFailure(@"INSERT INTO layout_pages_v1 (page_index, kind, record) VALUES (3, 1, x'00');", MADLayoutRecordErrorStoreCoverage);
	[original writeToURL:storeURL options:NSDataWritingAtomic error:NULL];
	checkFailure(@"UPDATE layout_pages_v1 SET kind = 2 WHERE page_index = 0;", MADLayoutRecordErrorStoreCoverage);
	[original writeToURL:storeURL options:NSDataWritingAtomic error:NULL];
	// A different identity digest namespace cannot read this store.
	{
		MADArrayCaching *other = [[MADArrayCaching alloc] initWithIdentifier:@"manifestih{612, 792}_gen"
															 cachedDelegate:delegate types:types
																 recordKind:MADLayoutRecordKindRowIDs
															 identityDigest:MADLayoutTestDigestB()
														  decodedByteBudget:1048576];
		// A different digest derives a different file namespace, so a missing file is an
		// empty store rather than someone else's publication.
		XCTAssertTrue([other initializeDatabaseWithError:NULL]);
		XCTAssertEqual(other.count, (NSUInteger)0);
		XCTAssertNotEqualObjects(other.storeURL.lastPathComponent, cache.storeURL.lastPathComponent);
		[other finalizeDatabase];
	}
	// Garbage in the current namespace fails initialization instead of being read.
	[original writeToURL:storeURL options:NSDataWritingAtomic error:NULL];
	[[@"not a database" dataUsingEncoding:NSUTF8StringEncoding] writeToURL:storeURL options:NSDataWritingAtomic error:NULL];
	{
		MADArrayCaching *garbage = [[MADArrayCaching alloc] initWithIdentifier:@"manifestih{612, 792}_gen"
																cachedDelegate:delegate types:types
																	recordKind:MADLayoutRecordKindRowIDs
																identityDigest:MADLayoutTestDigestA()
															 decodedByteBudget:1048576];
		NSError *error = nil;
		XCTAssertFalse([garbage initializeDatabaseWithError:&error]);
		XCTAssertEqualObjects(error.domain, MADLayoutRecordErrorDomain);
		XCTAssertEqual(garbage.state, MADArrayCachingStateUnknown);
	}
}

// Stress beyond payload flips: missing, truncated, duplicated, reordered and
// foreign records (same page index, wrong digest; wrong page index, valid
// checksum) and a missing store file must never yield partial or mixed pages.
- (void)testLayoutStoreRejectsMissingTruncatedDuplicatedReorderedAndForeignPageRecords {
	NSString *identifier = @"stressih{612, 792}_gen";
	MADArrayCaching *cache = [self makeLayoutCacheKind:MADLayoutRecordKindRowIDs digest:MADLayoutTestDigestA()
												 budget:1048576 identifier:identifier];
	NSArray<NSArray<NSNumber *> *> *pages = @[ [self layoutValuesForPage:0], [self layoutValuesForPage:1], [self layoutValuesForPage:2] ];
	[cache beginBulkInserts];
	for (NSArray<NSNumber *> *page in pages) [cache addObject:page];
	[cache endBulkInserts];
	XCTAssertNil(cache.bulkInsertError);
	NSURL *storeURL = cache.storeURL;
	[cache finalizeDatabase];
	NSData *original = [NSData dataWithContentsOfURL:storeURL];
	XCTAssertNotNil(original);

	// A second report identity publishes structurally valid records with its own
	// content identity hash.
	NSString *otherIdentifier = @"stress-otherih{612, 792}_gen";
	MADArrayCaching *other = [self makeLayoutCacheKind:MADLayoutRecordKindRowIDs digest:MADLayoutTestDigestB()
												 budget:1048576 identifier:otherIdentifier];
	XCTAssertNotEqualObjects(other.storeURL.path, storeURL.path);
	[other beginBulkInserts];
	[other addObject:@[ @701, @702 ]];
	[other addObject:@[ @801, @802 ]];
	[other addObject:@[ @901, @902 ]];
	[other endBulkInserts];
	XCTAssertNil(other.bulkInsertError);
	NSURL *otherURL = other.storeURL;
	[other finalizeDatabase];
	NSData *foreignPageOne = MADLayoutTestReadRecord(otherURL, 1);
	NSData *foreignPageZero = MADLayoutTestReadRecord(otherURL, 0);
	XCTAssertNotNil(foreignPageOne);
	XCTAssertNotNil(foreignPageZero);

	void (^restore)(void) = ^{
		XCTAssertTrue([original writeToURL:storeURL options:NSDataWritingAtomic error:NULL]);
	};
	MADArrayCaching *(^probe)(void) = ^MADArrayCaching *{
		return [self makeLayoutCacheKind:MADLayoutRecordKindRowIDs digest:MADLayoutTestDigestA()
								  budget:1048576 identifier:identifier];
	};

	// Missing page record: rejected at open as incomplete coverage.
	restore();
	MADLayoutTestExecSQL(storeURL, @"DELETE FROM layout_pages_v1 WHERE page_index = 2;");
	NSError *error = nil;
	MADArrayCachingDirectoryDouble *negativeDelegate = [[MADArrayCachingDirectoryDouble alloc] init];
	negativeDelegate.directory = self.tempDirectory;
	self.retainedLayoutDelegate = negativeDelegate;
	MADArrayCaching *negative = [[MADArrayCaching alloc] initWithIdentifier:identifier
															cachedDelegate:negativeDelegate
																	types:[NSSet setWithObjects:[NSArray class], [NSNumber class], nil]
															   recordKind:MADLayoutRecordKindRowIDs
														   identityDigest:MADLayoutTestDigestA()
														decodedByteBudget:1048576];
	XCTAssertFalse([negative initializeDatabaseWithError:&error]);
	XCTAssertEqualObjects(error.domain, MADLayoutRecordErrorDomain);
	XCTAssertEqual(error.code, (NSInteger)MADLayoutRecordErrorStoreCoverage);

	// Truncated record: open checks only metadata; the damaged page fails at access.
	restore();
	MADLayoutTestExecSQL(storeURL, @"UPDATE layout_pages_v1 SET record = substr(record, 1, length(record) - 1) WHERE page_index = 1;");
	MADArrayCaching *truncated = probe();
	id value = nil;
	error = nil;
	XCTAssertFalse([truncated objectAtIndex:1 object:&value error:&error]);
	XCTAssertNil(value);
	XCTAssertEqual(error.code, (NSInteger)MADLayoutRecordErrorInvalidLength);
	XCTAssertEqualObjects([truncated objectAtIndex:0], pages[0]);
	[truncated finalizeDatabase];

	// Duplicated record: valid record for page 0 placed at page 1 is rejected by page identity.
	restore();
	XCTAssertTrue(MADLayoutTestWriteRecord(storeURL, 1, MADLayoutTestReadRecord(storeURL, 0)));
	MADArrayCaching *duplicated = probe();
	error = nil;
	XCTAssertFalse([duplicated objectAtIndex:1 object:&value error:&error]);
	XCTAssertNil(value);
	XCTAssertEqual(error.code, (NSInteger)MADLayoutRecordErrorPageIdentityMismatch);
	XCTAssertEqualObjects([duplicated objectAtIndex:0], pages[0]);
	XCTAssertEqualObjects([duplicated objectAtIndex:2], pages[2]);
	[duplicated finalizeDatabase];

	// Reordered records: swapping pages 0 and 1 fails page identity, not silently swaps output.
	restore();
	NSData *recordZero = MADLayoutTestReadRecord(storeURL, 0);
	NSData *recordOne = MADLayoutTestReadRecord(storeURL, 1);
	XCTAssertTrue(MADLayoutTestWriteRecord(storeURL, 0, recordOne));
	XCTAssertTrue(MADLayoutTestWriteRecord(storeURL, 1, recordZero));
	MADArrayCaching *reordered = probe();
	error = nil;
	XCTAssertFalse([reordered objectAtIndex:0 object:&value error:&error]);
	XCTAssertEqual(error.code, (NSInteger)MADLayoutRecordErrorPageIdentityMismatch);
	XCTAssertEqualObjects([reordered objectAtIndex:2], pages[2]);
	[reordered finalizeDatabase];

	// Structurally valid page from another report/generation: same page index, wrong content identity.
	restore();
	XCTAssertTrue(MADLayoutTestWriteRecord(storeURL, 1, foreignPageOne));
	MADArrayCaching *foreign = probe();
	error = nil;
	XCTAssertFalse([foreign objectAtIndex:1 object:&value error:&error]);
	XCTAssertNil(value);
	XCTAssertEqual(error.code, (NSInteger)MADLayoutRecordErrorContentIdentityMismatch);
	XCTAssertEqualObjects([foreign objectAtIndex:0], pages[0]);
	[foreign finalizeDatabase];

	// Structurally valid page from another page number: wrong page identity.
	restore();
	XCTAssertTrue(MADLayoutTestWriteRecord(storeURL, 1, foreignPageZero));
	MADArrayCaching *foreignPage = probe();
	error = nil;
	XCTAssertFalse([foreignPage objectAtIndex:1 object:&value error:&error]);
	XCTAssertEqual(error.code, (NSInteger)MADLayoutRecordErrorPageIdentityMismatch);
	[foreignPage finalizeDatabase];

	// Corrupt late page: earlier pages stay exact, only the damaged page fails.
	restore();
	NSMutableData *late = [MADLayoutTestReadRecord(storeURL, 2) mutableCopy];
	XCTAssertNotNil(late);
	((uint8_t *)late.mutableBytes)[late.length - 1] ^= 0x5a;
	XCTAssertTrue(MADLayoutTestWriteRecord(storeURL, 2, late));
	MADArrayCaching *lateProbe = probe();
	error = nil;
	XCTAssertFalse([lateProbe objectAtIndex:2 object:&value error:&error]);
	XCTAssertEqual(error.code, (NSInteger)MADLayoutRecordErrorChecksumMismatch);
	XCTAssertEqualObjects([lateProbe objectAtIndex:0], pages[0]);
	XCTAssertEqualObjects([lateProbe objectAtIndex:1], pages[1]);
	[lateProbe finalizeDatabase];

	// Missing store file: a fresh owner creates an empty store that can be rebuilt from rows.
	restore();
	XCTAssertTrue([[NSFileManager defaultManager] removeItemAtURL:storeURL error:NULL]);
	MADArrayCaching *missingFile = probe();
	XCTAssertEqual(missingFile.count, (NSUInteger)0);
	XCTAssertEqual(missingFile.state, MADArrayCachingStateEmpty);
	[missingFile beginBulkInserts];
	for (NSArray<NSNumber *> *page in pages) [missingFile addObject:page];
	[missingFile endBulkInserts];
	XCTAssertNil(missingFile.bulkInsertError);
	XCTAssertEqualObjects([missingFile objectAtIndex:1], pages[1]);
	[missingFile finalizeDatabase];

	// Missing schema table in an existing file is a schema failure, not an empty hit.
	restore();
	MADLayoutTestExecSQL(storeURL, @"DROP TABLE layout_manifest_v1;");
	self.retainedLayoutDelegate = negativeDelegate;
	MADArrayCaching *schema = [[MADArrayCaching alloc] initWithIdentifier:identifier
															cachedDelegate:negativeDelegate
																	types:[NSSet setWithObjects:[NSArray class], [NSNumber class], nil]
															   recordKind:MADLayoutRecordKindRowIDs
														   identityDigest:MADLayoutTestDigestA()
														decodedByteBudget:1048576];
	error = nil;
	XCTAssertFalse([schema initializeDatabaseWithError:&error]);
	XCTAssertEqual(error.code, (NSInteger)MADLayoutRecordErrorStoreSchema);

	// Legacy isolation: an older reader refuses a modern record in its legacy table
	// and never opens the versioned namespace file.
	restore();
	NSString *legacyDirPath = [self.tempDirectory.path stringByAppendingPathComponent:@"legacy-isolation"];
	XCTAssertTrue([[NSFileManager defaultManager] createDirectoryAtPath:legacyDirPath withIntermediateDirectories:YES attributes:NULL error:NULL]);
	MADArrayCachingDirectoryDouble *legacyDelegate = [[MADArrayCachingDirectoryDouble alloc] init];
	legacyDelegate.directory = [NSURL fileURLWithPath:legacyDirPath isDirectory:YES];
	NSURL *legacyURL = [[legacyDelegate cachedFilesDirectory] URLByAppendingPathComponent:@"legacy.madac"];
	sqlite3 *legacyHandle = NULL;
	if (sqlite3_open(legacyURL.path.UTF8String, &legacyHandle) == SQLITE_OK) {
		sqlite3_exec(legacyHandle, "CREATE TABLE ac (ci INTEGER PRIMARY KEY, ck BLOB NOT NULL);", NULL, NULL, NULL);
		sqlite3_stmt *insert = NULL;
		if (sqlite3_prepare_v2(legacyHandle, "INSERT INTO ac (ci, ck) VALUES (0, ?1);", -1, &insert, NULL) == SQLITE_OK) {
			NSData *modern = [MADLayoutRecordEncodeRowIDs(@[ @1, @2 ], 0, 7, NULL) copy];
			sqlite3_bind_blob(insert, 1, modern.bytes, (int)modern.length, SQLITE_TRANSIENT);
			XCTAssertEqual(sqlite3_step(insert), SQLITE_DONE);
		}
		if (insert != NULL) sqlite3_finalize(insert);
		sqlite3_close(legacyHandle);
	}
	self.retainedLayoutDelegate = legacyDelegate;
	MADArrayCaching *legacy = [[MADArrayCaching alloc] initWithIdentifier:@"legacy"
														   cachedDelegate:legacyDelegate
																	types:[NSSet setWithObjects:[NSArray class], [NSNumber class], nil]];
	XCTAssertTrue([legacy initializeDatabaseWithError:NULL]);
	XCTAssertEqual(legacy.count, (NSUInteger)1);
	id legacyValue = [NSNull null];
	XCTAssertTrue([legacy objectAtIndex:0 object:&legacyValue error:NULL]);
	XCTAssertNil(legacyValue, @"the legacy reader never interprets a modern record");
	[legacy finalizeDatabase];
}

- (void)testLayoutStoreFailedReplacementAndCloseRollBackAtomically {
	MADArrayCaching *cache = [self makeLayoutCacheKind:MADLayoutRecordKindRowIDs digest:MADLayoutTestDigestA()
												 budget:1048576 identifier:@"atomicih{612, 792}_gen"];
	NSArray<NSArray<NSNumber *> *> *original = @[ [self layoutValuesForPage:0], [self layoutValuesForPage:1] ];
	[cache beginBulkInserts];
	for (NSArray<NSNumber *> *page in original) [cache addObject:page];
	[cache endBulkInserts];
	XCTAssertNil(cache.bulkInsertError);
	NSURL *storeURL = cache.storeURL;

	// A build that fails to encode a page rolls back and leaves the previous
	// complete publication readable.
	[cache beginBulkInserts];
	[cache removeAllObjects];
	[cache addObject:@[ @1, @2 ]];
	[cache addObject:@[ @1.5 ]]; // refused: floating-point row ID
	[cache endBulkInserts];
	XCTAssertNotNil(cache.bulkInsertError);
	XCTAssertEqual(cache.count, (NSUInteger)2);
	XCTAssertEqualObjects([cache objectAtIndex:0], original[0]);
	XCTAssertEqualObjects([cache objectAtIndex:1], original[1]);
	[cache purgeDecodedCache];

	// An interrupted write (connection closed before commit, as on process death)
	// leaves the earlier committed publication intact.
	[cache beginBulkInserts];
	[cache removeAllObjects];
	[cache addObject:@[ @9, @10 ]];
	[cache finalizeDatabase]; // closes the handle; SQLite rolls the open transaction back
	MADArrayCaching *reopened = [self makeLayoutCacheKind:MADLayoutRecordKindRowIDs digest:MADLayoutTestDigestA()
													budget:1048576 identifier:@"atomicih{612, 792}_gen"];
	XCTAssertEqual(reopened.count, (NSUInteger)2);
	XCTAssertEqualObjects([reopened objectAtIndex:0], original[0]);
	XCTAssertEqualObjects([reopened objectAtIndex:1], original[1]);
	[reopened finalizeDatabase];
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:storeURL.path]);
}

- (void)testLayoutDecodedCacheBudgetEvictionOversizeZeroAndConcurrency {
	// Zero budget: every read decodes a fresh object and nothing is accounted.
	MADArrayCaching *zero = [self makeLayoutCacheKind:MADLayoutRecordKindRowIDs digest:MADLayoutTestDigestA()
											   budget:0 identifier:@"zeroih{612, 792}_gen"];
	[zero beginBulkInserts]; [zero addObject:[self layoutValuesForPage:0]]; [zero endBulkInserts];
	id zeroFirst = [zero objectAtIndex:0];
	id zeroSecond = [zero objectAtIndex:0];
	XCTAssertNotNil(zeroFirst);
	XCTAssertNotEqual(zeroFirst, zeroSecond, @"zero budget never retains a decoded page");
	XCTAssertEqual(zero.decodedByteUsage, (NSUInteger)0);
	[zero finalizeDatabase];

	NSUInteger pageCost = [MADArrayCaching estimatedDecodedCostForKind:MADLayoutRecordKindRowIDs elementCount:3];
	XCTAssertEqual(pageCost, (NSUInteger)(64 + MADArrayCachingMetadataBytesPerEntry + 3 * 40));
	MADArrayCaching *cache = [self makeLayoutCacheKind:MADLayoutRecordKindRowIDs digest:MADLayoutTestDigestA()
												 budget:pageCost identifier:@"lruih{612, 792}_gen"];
	[cache beginBulkInserts];
	for (NSUInteger i = 0; i < 4; i++) [cache addObject:[self layoutValuesForPage:i]];
	[cache endBulkInserts];
	XCTAssertNil(cache.bulkInsertError);
	id page0 = [cache objectAtIndex:0];
	XCTAssertEqual(cache.decodedByteUsage, pageCost);
	XCTAssertEqual([cache objectAtIndex:0], page0, @"a retained page is served from the LRU");
	XCTAssertEqual(cache.decodedByteUsage, pageCost);
	id page1 = [cache objectAtIndex:1];
	XCTAssertNotEqual(page0, page1);
	XCTAssertEqual(cache.decodedByteUsage, pageCost);
	id page0Reloaded = [cache objectAtIndex:0];
	XCTAssertNotEqual(page0Reloaded, page0, @"the least recently used page was evicted at the budget");
	XCTAssertEqual(cache.decodedByteUsage, pageCost);
	[cache purgeDecodedCache];
	XCTAssertEqual(cache.decodedByteUsage, (NSUInteger)0);
	XCTAssertNotEqual([cache objectAtIndex:0], page0Reloaded, @"purge releases retained pages");

	// Oversized admission is skipped without evicting an existing page.
	NSUInteger twoEntryCost = [MADArrayCaching estimatedDecodedCostForKind:MADLayoutRecordKindRowIDs elementCount:2];
	MADArrayCaching *tinyCache = [self makeLayoutCacheKind:MADLayoutRecordKindRowIDs digest:MADLayoutTestDigestB()
												budget:twoEntryCost identifier:@"oversizeih{612, 792}_gen"];
	[tinyCache beginBulkInserts];
	[tinyCache addObject:@[ @1, @2 ]];
	[tinyCache addObject:@[ @1, @2, @3, @4, @5, @6, @7, @8 ]];
	[tinyCache endBulkInserts];
	id kept = [tinyCache objectAtIndex:0];
	XCTAssertEqual(tinyCache.decodedByteUsage, twoEntryCost);
	id oversizedFirst = [tinyCache objectAtIndex:1];
	id oversizedSecond = [tinyCache objectAtIndex:1];
	XCTAssertNotEqual(oversizedFirst, oversizedSecond, @"an oversized page is never admitted");
	XCTAssertEqual(tinyCache.decodedByteUsage, twoEntryCost, @"an oversized page does not disturb retained pages");
	XCTAssertEqual([tinyCache objectAtIndex:0], kept);
	[tinyCache finalizeDatabase];

	// Concurrent fills on independent pages return complete decoded values and stay bounded.
	NSUInteger sharedCost = [MADArrayCaching estimatedDecodedCostForKind:MADLayoutRecordKindRowIDs elementCount:3];
	MADArrayCaching *shared = [self makeLayoutCacheKind:MADLayoutRecordKindRowIDs digest:MADLayoutTestDigestA()
												 budget:sharedCost * 4 identifier:@"concurrentih{612, 792}_gen"];
	[shared beginBulkInserts];
	for (NSUInteger i = 0; i < 12; i++) [shared addObject:[self layoutValuesForPage:i]];
	[shared endBulkInserts];
	XCTAssertNil(shared.bulkInsertError);
	int32_t *mismatches = (int32_t *)calloc(1, sizeof(int32_t));
	if (mismatches == NULL) return;
	MADLayoutConcurrentContext context;
	context.cache = shared;
	context.mismatches = mismatches;
	dispatch_apply_f(8, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), &context, MADLayoutConcurrentReader);
	XCTAssertEqual(*mismatches, 0);
	free(mismatches);
	XCTAssertLessThanOrEqual(shared.decodedByteUsage, sharedCost * 4);
	[shared finalizeDatabase];
	XCTAssertEqual(shared.decodedByteUsage, (NSUInteger)0);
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
	XCTAssertEqual(sqlite3_exec(handle, "CREATE TABLE t7 (c INTEGER);", NULL, NULL, NULL), SQLITE_OK);
	sqlite3_close(handle);
	NSError *protectError = nil;
	XCTAssertTrue([MADPrivateStorage prepareManagedFileAtURL:live createIfMissing:NO error:&protectError], @"%@", protectError);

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

- (void)testLoadWithPlistRefusesHistoricalAbsoluteUrlOutsideNamespace {
	NSURL *tempDirectory = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString] isDirectory:YES];
	NSURL *otherDirectory = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-historical-%@", NSUUID.UUID.UUIDString]] isDirectory:YES];
	NSFileManager *fm = [NSFileManager defaultManager];
	XCTAssertTrue([fm createDirectoryAtURL:tempDirectory withIntermediateDirectories:YES attributes:nil error:NULL]);
	XCTAssertTrue([fm createDirectoryAtURL:otherDirectory withIntermediateDirectories:YES attributes:nil error:NULL]);
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = tempDirectory;
	NSURL *unrelated = [otherDirectory URLByAppendingPathComponent:@"7.maddb" isDirectory:NO];
	sqlite3 *handle = NULL;
	XCTAssertEqual(sqlite3_open(unrelated.path.UTF8String, &handle), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(handle, "CREATE TABLE t7 (c INTEGER);", NULL, NULL, NULL), SQLITE_OK);
	sqlite3_close(handle);
	[[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions:@0644} ofItemAtPath:unrelated.path error:NULL];
	NSData *beforeBytes = [NSData dataWithContentsOfURL:unrelated];
	NSDictionary *beforeAttrs = [fm attributesOfItemAtPath:unrelated.path error:NULL];
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	table.cacheDelegate = delegate;
	NSMutableDictionary *plist = [[table copyPlist] mutableCopy];
	plist[@"urlFastCache"] = unrelated.absoluteString;
	MADDataTableFast *reloaded = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	reloaded.cacheDelegate = delegate;
	NSError *error = nil;
	XCTAssertFalse([reloaded loadWithPlist:plist error:&error]);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:unrelated], beforeBytes);
	XCTAssertEqual([[fm attributesOfItemAtPath:unrelated.path error:NULL][NSFilePosixPermissions] unsignedShortValue],
				   [beforeAttrs[NSFilePosixPermissions] unsignedShortValue]);
	[fm removeItemAtURL:tempDirectory error:NULL];
	[fm removeItemAtURL:otherDirectory error:NULL];
}

- (void)testLoadWithPlistRefusesPermissiveHistoricalAbsoluteUrlInNamespace {
	NSURL *tempDirectory = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString] isDirectory:YES];
	NSFileManager *fm = [NSFileManager defaultManager];
	XCTAssertTrue([fm createDirectoryAtURL:tempDirectory withIntermediateDirectories:YES attributes:nil error:NULL]);
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = tempDirectory;
	NSURL *live = [tempDirectory URLByAppendingPathComponent:@"7.maddb" isDirectory:NO];
	sqlite3 *handle = NULL;
	XCTAssertEqual(sqlite3_open(live.path.UTF8String, &handle), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(handle, "CREATE TABLE t7 (c INTEGER);", NULL, NULL, NULL), SQLITE_OK);
	sqlite3_close(handle);
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	table.cacheDelegate = delegate;
	NSMutableDictionary *plist = [[table copyPlist] mutableCopy];
	plist[@"urlFastCache"] = live.absoluteString;
	MADDataTableFast *reloaded = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	reloaded.cacheDelegate = delegate;
	[[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions:@0644} ofItemAtPath:live.path error:NULL];
	XCTAssertFalse([MADPrivateStorage managedFileIsPrivateAtURL:live]);
	NSError *error = nil;
	XCTAssertFalse([reloaded loadWithPlist:plist error:&error]);
	XCTAssertNotNil(error);
	XCTAssertFalse([MADPrivateStorage managedFileIsPrivateAtURL:live], @"historical absolute URL load must not tighten the file");
	XCTAssertEqual([[fm attributesOfItemAtPath:live.path error:NULL][NSFilePosixPermissions] unsignedShortValue] & 0777, 0644);
	[fm removeItemAtURL:tempDirectory error:NULL];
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
	XCTAssertEqual(sqlite3_exec(handle, "CREATE TABLE t7 (c INTEGER);", NULL, NULL, NULL), SQLITE_OK);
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

#pragma mark - Source acquisition conversion failures

- (void)testSourceAcquisitionRefusesInvalidUTF8OnArrayAndDictionaryPaths {
	sqlite3 *ddl = NULL;
	XCTAssertEqual(sqlite3_open(self.databaseURL.path.UTF8String, &ddl), SQLITE_OK);
	const char *schema =
		"CREATE TABLE source (id INTEGER, note TEXT);"
		"INSERT INTO source VALUES (1, 'first'), (2, 'second'), (3, 'third'), (4, 'fourth'), (5, 'fifth');"
		"UPDATE source SET note = CAST(X'FF' AS TEXT) WHERE id = 4;";
	XCTAssertEqual(sqlite3_exec(ddl, schema, NULL, NULL, NULL), SQLITE_OK);
	sqlite3_close(ddl);

	MADDatabaseSqlite3 *database = [self makeOpenDatabase];
	MADArrayCachingDirectoryDouble *cacheDouble = [[MADArrayCachingDirectoryDouble alloc] init];
	cacheDouble.directory = self.tempDirectory;

	// Array path: MADDataTableFast receives values directly.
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
	XCTAssertFalse(success, @"invalid stored UTF-8 must abort array acquisition");
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorValueUnrepresentable);
	XCTAssertEqual([fast numberOfRows], (NSUInteger)3);
	XCTAssertEqual(fast.rowCounter, (NSUInteger)3);
	XCTAssertEqualObjects([fast objectAtRow:0][@"note"], @"first");
	XCTAssertEqualObjects([fast objectAtRow:1][@"note"], @"second");
	XCTAssertEqualObjects([fast objectAtRow:2][@"note"], @"third");
	XCTAssertEqual([fast objectAtRow:3], nil, @"the failed row was never inserted");

	// Dictionary path, error-reporting writer.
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
	XCTAssertFalse(success, @"invalid stored UTF-8 must abort dictionary acquisition");
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorValueUnrepresentable);
	XCTAssertEqual(recorder.rows.count, (NSUInteger)3);
	XCTAssertEqualObjects(recorder.rows[0][@"note"], @"first");
	XCTAssertEqualObjects(recorder.rows[1][@"note"], @"second");
	XCTAssertEqualObjects(recorder.rows[2][@"note"], @"third");

	// Dictionary path, legacy void writer: conversion fails before the write.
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
	XCTAssertFalse(success, @"a void writer does not make a conversion failure succeed");
	XCTAssertNotNil(error);
	XCTAssertEqual(legacy.rows.count, (NSUInteger)3);
	XCTAssertEqualObjects(legacy.rows[2][@"note"], @"third");

	// The connection remains usable after the failed acquisition.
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
	XCTAssertTrue(success, @"%@", error);
	XCTAssertEqualObjects(after.rows[0][@"note"], @"ok");
}

- (void)testSourceAcquisitionPreservesNullEmptyEmbeddedNulZeroAndUnicode {
	sqlite3 *ddl = NULL;
	XCTAssertEqual(sqlite3_open(self.databaseURL.path.UTF8String, &ddl), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(ddl,
		"CREATE TABLE edge (id INTEGER, note TEXT, payload BLOB);", NULL, NULL, NULL), SQLITE_OK);
	sqlite3_stmt *insert = NULL;
	XCTAssertEqual(sqlite3_prepare_v2(ddl, "INSERT INTO edge VALUES (?, ?, ?);", -1, &insert, NULL), SQLITE_OK);
	const char embeddedText[] = {'A', '\0', 'B'};
	const unsigned char blobBytes[] = {0x00, 0x01, 0x00, 0xFF, 0x00};
	const char unicodeText[] = "Ünïcode 日本語";

#define MAD_INSERT_EDGE(ID, TEXT_PTR, TEXT_LEN, BLOB_PTR, BLOB_LEN) do { \
	XCTAssertEqual(sqlite3_bind_int(insert, 1, (ID)), SQLITE_OK); \
	if ((TEXT_PTR) == NULL) XCTAssertEqual(sqlite3_bind_null(insert, 2), SQLITE_OK); \
	else XCTAssertEqual(sqlite3_bind_text(insert, 2, (TEXT_PTR), (TEXT_LEN), SQLITE_TRANSIENT), SQLITE_OK); \
	if ((BLOB_PTR) == NULL) XCTAssertEqual(sqlite3_bind_null(insert, 3), SQLITE_OK); \
	else XCTAssertEqual(sqlite3_bind_blob(insert, 3, (BLOB_PTR), (BLOB_LEN), SQLITE_TRANSIENT), SQLITE_OK); \
	XCTAssertEqual(sqlite3_step(insert), SQLITE_DONE); \
	XCTAssertEqual(sqlite3_reset(insert), SQLITE_OK); \
} while (0)

	MAD_INSERT_EDGE(0, NULL, 0, NULL, 0);
	MAD_INSERT_EDGE(1, "", 0, "", 0);
	MAD_INSERT_EDGE(2, embeddedText, (int)sizeof(embeddedText), blobBytes, (int)sizeof(blobBytes));
	MAD_INSERT_EDGE(3, unicodeText, (int)strlen(unicodeText), NULL, 0);
#undef MAD_INSERT_EDGE
	sqlite3_finalize(insert);
	sqlite3_close(ddl);

	MADDatabaseSqlite3 *database = [self makeOpenDatabase];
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
	XCTAssertTrue(success, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual(recorder.rows.count, (NSUInteger)4);
	XCTAssertEqualObjects(recorder.rows[0][@"id"], @0);
	XCTAssertEqualObjects(recorder.rows[0][@"note"], [NSNull null]);
	XCTAssertEqualObjects(recorder.rows[0][@"payload"], [NSNull null]);
	XCTAssertEqualObjects(recorder.rows[1][@"note"], @"");
	NSData *emptyBlob = recorder.rows[1][@"payload"];
	XCTAssertTrue([emptyBlob isKindOfClass:[NSData class]]);
	XCTAssertEqual(emptyBlob.length, (NSUInteger)0);
	XCTAssertEqualObjects(recorder.rows[2][@"note"], @"A\0B");
	XCTAssertEqual([(NSString *)recorder.rows[2][@"note"] length], (NSUInteger)3);
	XCTAssertEqualObjects(recorder.rows[2][@"payload"], [NSData dataWithBytes:blobBytes length:sizeof(blobBytes)]);
	XCTAssertEqualObjects(recorder.rows[3][@"note"], @"Ünïcode 日本語");
	XCTAssertEqualObjects(recorder.rows[3][@"payload"], [NSNull null]);

	MADArrayCachingDirectoryDouble *cacheDouble = [[MADArrayCachingDirectoryDouble alloc] init];
	cacheDouble.directory = self.tempDirectory;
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
	XCTAssertTrue(success, @"%@", error);
	XCTAssertEqual([fast numberOfRows], (NSUInteger)4);
	XCTAssertEqualObjects([fast objectAtRow:0][@"id"], @0);
	XCTAssertEqualObjects([fast objectAtRow:0][@"note"], [NSNull null]);
	XCTAssertEqualObjects([fast objectAtRow:0][@"payload"], [NSNull null]);
	XCTAssertEqualObjects([fast objectAtRow:1][@"note"], @"");
	XCTAssertEqualObjects([fast objectAtRow:1][@"payload"], [NSData data]);
	XCTAssertEqualObjects([fast objectAtRow:2][@"note"], @"A\0B");
	XCTAssertEqualObjects([fast objectAtRow:2][@"payload"], [NSData dataWithBytes:blobBytes length:sizeof(blobBytes)]);
	XCTAssertEqualObjects([fast objectAtRow:3][@"note"], @"Ünïcode 日本語");
	XCTAssertEqualObjects([fast objectAtRow:3][@"payload"], [NSNull null]);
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

- (void)testConnectWithConnectionPreservesPreExistingZeroByteFile {
	NSURL *zeroURL = [self.tempDirectory URLByAppendingPathComponent:@"zero_artifact.sqlite3"];
	XCTAssertTrue([[NSData data] writeToURL:zeroURL atomically:YES]);
	BOOL existsBefore = NO;
	BOOL regularBefore = NO;
	unsigned long long lengthBefore = 99;
	XCTAssertTrue(MADSourceTestInspectPath(zeroURL.path, &existsBefore, &regularBefore, &lengthBefore));
	XCTAssertTrue(existsBefore && regularBefore && lengthBefore == 0, @"the 0-byte source file exists before connect");

	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:zeroURL];
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	database.databaseConnection = connection;

	NSError *error = nil;
	id handle = [database connectWithConnection:connection credentals:nil connectionError:&error];
	XCTAssertNil(handle);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorFileEmpty);
	XCTAssertGreaterThan(error.localizedFailureReason.length, 0u);

	BOOL existsAfter = NO;
	BOOL regularAfter = NO;
	unsigned long long lengthAfter = 99;
	XCTAssertTrue(MADSourceTestInspectPath(zeroURL.path, &existsAfter, &regularAfter, &lengthAfter),
				  @"a 0-byte source file must be preserved, not removed");
	XCTAssertTrue(existsAfter && regularAfter && lengthAfter == 0, @"the 0-byte source file keeps its zero length");

	id nullHandle = [database connectWithConnection:connection credentals:nil connectionError:NULL];
	XCTAssertNil(nullHandle, @"error:NULL still refuses a 0-byte source");
	XCTAssertTrue(MADSourceTestInspectPath(zeroURL.path, &existsAfter, &regularAfter, &lengthAfter) &&
				  existsAfter && lengthAfter == 0,
				  @"error:NULL refusal leaves the 0-byte source in place");
}

- (void)testConnectWithConnectionPreservesDirectoryAtSourcePath {
	NSURL *directoryURL = [self.tempDirectory URLByAppendingPathComponent:@"source_directory"];
	XCTAssertTrue([[NSFileManager defaultManager] createDirectoryAtURL:directoryURL
											 withIntermediateDirectories:NO
															  attributes:nil
																   error:NULL]);
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:directoryURL];
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	database.databaseConnection = connection;
	NSError *error = nil;
	id handle = [database connectWithConnection:connection credentals:nil connectionError:&error];
	XCTAssertNil(handle);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADDatabaseSqlite3ErrorDomain);
	XCTAssertEqual(error.code, MADDatabaseSqlite3ErrorConnectFailed);
	BOOL isDirectory = NO;
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:directoryURL.path isDirectory:&isDirectory] && isDirectory,
				  @"a directory at the source path is preserved");
}

- (void)testConnectWithConnectionPreservesInvalidNonEmptySource {
	NSURL *invalidURL = [self.tempDirectory URLByAppendingPathComponent:@"invalid_source.sqlite3"];
	NSMutableData *garbage = [NSMutableData dataWithLength:4096];
	memset(garbage.mutableBytes, 0x5A, garbage.length);
	XCTAssertTrue([garbage writeToURL:invalidURL atomically:YES]);

	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:invalidURL];
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	database.databaseConnection = connection;
	NSError *error = nil;
	id handle = [database connectWithConnection:connection credentals:nil connectionError:&error];
	if (handle == nil) {
		XCTAssertTrue(error.code == MADDatabaseSqlite3ErrorConnectFailed || error.code == MADDatabaseSqlite3ErrorExecuteFailed,
					  @"an invalid nonempty source is refused: %@", error);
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
		XCTAssertFalse(queried, @"an invalid nonempty source fails its first query");
		XCTAssertNotNil(queryError);
		XCTAssertEqualObjects(queryError.domain, MADDatabaseSqlite3ErrorDomain);
		XCTAssertEqual(queryError.code, MADDatabaseSqlite3ErrorExecuteFailed);
		NSString *detail = [NSString stringWithFormat:@"%@ %@", queryError.localizedDescription ?: @"", queryError.localizedFailureReason ?: @""];
		XCTAssertNotEqual([detail rangeOfString:@"not a database" options:NSCaseInsensitiveSearch].location, NSNotFound,
						  @"the invalid source reports file is not a database: %@", detail);
		[database closeDatabaseConnectionIfOpen];
	}
	BOOL existsAfter = NO;
	BOOL regularAfter = NO;
	unsigned long long lengthAfter = 0;
	XCTAssertTrue(MADSourceTestInspectPath(invalidURL.path, &existsAfter, &regularAfter, &lengthAfter));
	XCTAssertTrue(existsAfter && regularAfter && lengthAfter == garbage.length,
				  @"the invalid nonempty source keeps its length");
	NSData *after = [NSData dataWithContentsOfURL:invalidURL];
	XCTAssertEqualObjects(after, garbage, @"the invalid nonempty source bytes are unchanged");
}

- (void)testConnectWithConnectionPreservesTwoGiBSizeBoundarySources {
	const unsigned long long sizes[3] = { 2147483647ULL, 2147483648ULL, 2147483649ULL };
	for (int index = 0; index < 3; index++) {
		NSURL *sparseURL = [self.tempDirectory URLByAppendingPathComponent:
			[NSString stringWithFormat:@"boundary_%d.sqlite3", index]];
		XCTAssertTrue(MADSourceTestCreateSparseFile(sparseURL.path, sizes[index]),
					  @"the sparse boundary fixture is created");
		BOOL exists = NO;
		BOOL regular = NO;
		unsigned long long length = 0;
		XCTAssertTrue(MADSourceTestInspectPath(sparseURL.path, &exists, &regular, &length) && exists && regular && length == sizes[index]);

		MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:sparseURL];
		MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
		database.databaseConnection = connection;
		NSError *error = nil;
		id handle = [database connectWithConnection:connection credentals:nil connectionError:&error];
		XCTAssertNotNil(handle, @"a %llu-byte path is not misreported as missing or empty: %@", sizes[index], error);
		if (index == 1) {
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
			XCTAssertFalse(queried, @"a 2 GiB zero-filled file is invalid data, not a valid database");
			XCTAssertEqual(queryError.code, MADDatabaseSqlite3ErrorExecuteFailed);
		}
		[database closeDatabaseConnectionIfOpen];
		BOOL existsAfter = NO;
		BOOL regularAfter = NO;
		unsigned long long lengthAfter = 0;
		XCTAssertTrue(MADSourceTestInspectPath(sparseURL.path, &existsAfter, &regularAfter, &lengthAfter));
		XCTAssertTrue(existsAfter && regularAfter && lengthAfter == sizes[index],
					  @"the %llu-byte source file is preserved with its exact length", sizes[index]);
	}
}

- (void)testReadWriteSourceOpenOnMissingPathDoesNotCreateFile {
	NSURL *missingURL = [self.tempDirectory URLByAppendingPathComponent:@"never_created.sqlite3"];
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:missingURL];
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	database.databaseConnection = connection;
	NSError *error = nil;
	XCTAssertFalse([database openDatabaseWithFlags:(SQLITE_OPEN_READWRITE | SQLITE_OPEN_SHAREDCACHE | SQLITE_OPEN_FULLMUTEX)
											 error:&error]);
	XCTAssertNotNil(error);
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:missingURL.path],
				   @"READWRITE without CREATE must not create a missing source");
	error = nil;
	XCTAssertFalse([database openDatabaseWithFlags:(SQLITE_OPEN_READONLY | SQLITE_OPEN_SHAREDCACHE | SQLITE_OPEN_FULLMUTEX)
											 error:&error]);
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:missingURL.path],
				   @"the READONLY fallback must not create a missing source");
}

- (void)testResolvedSourcePathPreservesZeroByteAndLargeCandidates {
	NSURL *documentURL = [NSURL fileURLWithPath:[self.tempDirectory.path stringByAppendingPathComponent:@"Doc.mad"]];
	NSString *uniqueName = [NSString stringWithFormat:@"candidate-%@.sqlite3", NSUUID.UUID.UUIDString];

	NSURL *zeroURL = [self.tempDirectory URLByAppendingPathComponent:uniqueName];
	XCTAssertTrue([[NSData data] writeToURL:zeroURL atomically:YES]);
	MADSourceTestCredentials *zeroCredentials = [[MADSourceTestCredentials alloc] init];
	zeroCredentials.database = uniqueName;
	NSURL *zeroResolved = [MADDatabaseConnectionSqlite3 resolvedDatabaseURLForCredentials:zeroCredentials documentURL:documentURL];
	XCTAssertEqualObjects(zeroResolved.path, zeroURL.path);
	BOOL exists = NO;
	BOOL regular = NO;
	unsigned long long length = 99;
	XCTAssertTrue(MADSourceTestInspectPath(zeroURL.path, &exists, &regular, &length) && exists && length == 0,
				  @"path resolution must not delete a zero-byte candidate");

	NSString *largeName = [NSString stringWithFormat:@"large-%@.sqlite3", NSUUID.UUID.UUIDString];
	NSURL *largeURL = [self.tempDirectory URLByAppendingPathComponent:largeName];
	XCTAssertTrue(MADSourceTestCreateSparseFile(largeURL.path, 2147483649ULL));
	MADSourceTestCredentials *largeCredentials = [[MADSourceTestCredentials alloc] init];
	largeCredentials.database = largeName;
	NSURL *largeResolved = [MADDatabaseConnectionSqlite3 resolvedDatabaseURLForCredentials:largeCredentials documentURL:documentURL];
	XCTAssertEqualObjects(largeResolved.path, largeURL.path);
	XCTAssertTrue(MADSourceTestInspectPath(largeURL.path, &exists, &regular, &length) &&
				  exists && regular && length == 2147483649ULL,
				  @"path resolution selects and preserves a >2 GiB candidate");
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

#pragma mark - BUG-083 correction: failed reconnect, bulk failure and layout state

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

static MADDataTableFast *MADCorrectionSeedFastTable(NSURL *directory, NSString *value, NSError **error) {
	MADDataTableFast *seed = [[MADDataTableFast alloc] initWithId:7 cacheDirectory:directory];
	MADDataColumn *column = [[MADDataColumn alloc] initWithIdentifier:@"name"];
	column.fieldName = @"name";
	column.type = MADDataTypeString;
	[seed addColumn:column];
	if (![seed addRowWithDataForFieldKeys:@{ @"name": value } error:error]) return seed;
	[seed closeConnections];
	return seed;
}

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

- (void)testDataTableFastFailedReconnectDetachesStaleConnections {
	NSFileManager *fm = [NSFileManager defaultManager];
	NSURL *directoryA = self.tempDirectory;
	NSURL *directoryB = [self.tempDirectory URLByAppendingPathComponent:@"other" isDirectory:YES];
	XCTAssertTrue([fm createDirectoryAtURL:directoryB withIntermediateDirectories:YES attributes:nil error:NULL]);
	NSURL *blockedPath = [directoryB URLByAppendingPathComponent:@"7.maddb" isDirectory:YES];
	XCTAssertTrue([fm createDirectoryAtURL:blockedPath withIntermediateDirectories:YES attributes:nil error:NULL]);
	MADArrayCachingDirectoryDouble *delegateA = [[MADArrayCachingDirectoryDouble alloc] init];
	delegateA.directory = directoryA;
	MADArrayCachingDirectoryDouble *delegateB = [[MADArrayCachingDirectoryDouble alloc] init];
	delegateB.directory = directoryB;
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	table.cacheDelegate = delegateA;
	XCTAssertNil(table.storageError);
	[table addColumn:[self makeColumnWithIdentifier:@"name" type:MADDataTypeString]];
	NSError *error = nil;
	XCTAssertTrue([table addRowWithDataForFieldKeys:@{ @"name": @"alpha" } error:&error], @"%@", error);
	XCTAssertNotNil([table dataForRow:1 column:@"name" error:&error], @"%@", error);
	NSURL *rowA = [directoryA URLByAppendingPathComponent:@"7.maddb" isDirectory:NO];
	NSData *bytesBefore = [NSData dataWithContentsOfURL:rowA];
	XCTAssertGreaterThan(bytesBefore.length, (NSUInteger)0);
	table.cacheDelegate = delegateB;
	XCTAssertNotNil(table.storageError);
	XCTAssertNil(table.databaseForSelects);
	XCTAssertEqual(MADCorrectionRowCount(rowA), 1);
	error = nil;
	XCTAssertFalse([table addRowWithDataForFieldKeys:@{ @"name": @"beta" } error:&error]);
	XCTAssertNotNil(error);
	error = nil;
	XCTAssertNil([table dataForRow:1 column:@"name" error:&error]);
	XCTAssertNotNil(error);
	XCTAssertFalse([table addRowWithDataForFieldKeys:@{ @"name": @"beta" } error:NULL]);
	(void)[table dataForRow:1 column:@"name" error:NULL];
	[table removeAllObjects];
	[table beginBulkInsert];
	XCTAssertNotNil(table.storageError);
	XCTAssertFalse([table addRowWithDataForFieldKeys:@{ @"name": @"beta" } error:NULL]);
	[table endBulkInsert];
	XCTAssertEqual(MADCorrectionRowCount(rowA), 1);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:rowA], bytesBefore);

	XCTAssertTrue([fm removeItemAtURL:blockedPath error:NULL]);
	MADDataTableFast *seedB = [[MADDataTableFast alloc] initWithId:7 cacheDirectory:directoryB];
	[seedB addColumn:[self makeColumnWithIdentifier:@"name" type:MADDataTypeString]];
	XCTAssertTrue([seedB addRowWithDataForFieldKeys:@{ @"name": @"bravo" } error:&error], @"%@", error);
	[seedB closeConnections];
	table.cacheDelegate = delegateB;
	XCTAssertNil(table.storageError);
	XCTAssertNotNil(table.databaseForSelects);
	error = nil;
	XCTAssertNotNil([table dataForRow:1 column:@"name" error:&error], @"%@", error);
	[table closeConnections];
	XCTAssertEqual(MADCorrectionRowCount([directoryB URLByAppendingPathComponent:@"7.maddb"]), 1);
	XCTAssertEqual(MADCorrectionRowCount(rowA), 1);
}

- (void)testDataTableFastFailedReadOnlyTransitionDetachesStaleConnection {
	NSFileManager *fm = [NSFileManager defaultManager];
	NSURL *directoryA = self.tempDirectory;
	NSURL *directoryB = [self.tempDirectory URLByAppendingPathComponent:@"other" isDirectory:YES];
	XCTAssertTrue([fm createDirectoryAtURL:directoryB withIntermediateDirectories:YES attributes:nil error:NULL]);
	MADArrayCachingDirectoryDouble *delegateA = [[MADArrayCachingDirectoryDouble alloc] init];
	delegateA.directory = directoryA;
	MADArrayCachingDirectoryDouble *delegateB = [[MADArrayCachingDirectoryDouble alloc] init];
	delegateB.directory = directoryB;
	MADDataTableFast *seed = [[MADDataTableFast alloc] initWithId:7 cacheDirectory:directoryA];
	[seed addColumn:[self makeColumnWithIdentifier:@"name" type:MADDataTypeString]];
	NSError *error = nil;
	XCTAssertTrue([seed addRowWithDataForFieldKeys:@{ @"name": @"alpha" } error:&error], @"%@", error);
	[seed closeConnections];
	NSURL *rowB = [directoryB URLByAppendingPathComponent:@"7.maddb" isDirectory:NO];
	XCTAssertTrue([MADPrivateStorage prepareManagedFileAtURL:rowB createIfMissing:YES error:&error], @"%@", error);
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	[table prepareForReadOnlyCache];
	table.cacheDelegate = delegateA;
	XCTAssertNil(table.storageError);
	XCTAssertNotNil(table.databaseForSelects);
	NSURL *rowA = [directoryA URLByAppendingPathComponent:@"7.maddb" isDirectory:NO];
	NSData *bytesBefore = [NSData dataWithContentsOfURL:rowA];
	table.cacheDelegate = delegateB;
	XCTAssertNotNil(table.storageError);
	XCTAssertNil(table.databaseForSelects);
	error = nil;
	XCTAssertNil([table dataForRow:1 column:@"name" error:&error]);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:rowA], bytesBefore);
	table.cacheDelegate = delegateA;
	XCTAssertNotNil(table.databaseForSelects);
	NSMutableDictionary *badPlist = [NSMutableDictionary dictionary];
	badPlist[@"urlFastCache"] = [NSString stringWithFormat:@"%@/%@", directoryB.path, @"7.maddb"];
	NSError *loadError = nil;
	XCTAssertFalse([table loadWithPlist:badPlist error:&loadError]);
	XCTAssertNotNil(loadError);
	XCTAssertNil(table.databaseForSelects);
	XCTAssertNotNil(table.storageError, @"%@", table.storageError);
}

- (void)testArrayCachingLegacyBulkCompletionAndReopenFailure {
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = self.tempDirectory;
	MADArrayCaching *cache = [[MADArrayCaching alloc] initWithIdentifier:@"correctionLegacy"
														  cachedDelegate:delegate
																   types:[NSSet setWithObject:[NSString class]]];
	NSError *error = nil;
	XCTAssertTrue([cache initializeDatabaseWithError:&error], @"%@", error);
	[cache beginBulkInserts];
	[cache addObject:@"alpha"];
	[cache addObject:@"bravo"];
	[cache endBulkInserts];
	XCTAssertNil(cache.bulkInsertError);
	XCTAssertEqual(cache.state, MADArrayCachingStateLoaded);
	XCTAssertEqual(cache.count, (NSUInteger)2);
	XCTAssertEqualObjects([cache objectAtIndex:0], @"alpha");
	XCTAssertEqualObjects([cache objectAtIndex:1], @"bravo");
	[cache finalizeDatabase];

	MADArrayCachingDirectoryDouble *delegateFail = [[MADArrayCachingDirectoryDouble alloc] init];
	delegateFail.directory = self.tempDirectory;
	MADArrayCaching *failing = [[MADArrayCaching alloc] initWithIdentifier:@"correctionLegacyFail"
														   cachedDelegate:delegateFail
																	types:[NSSet setWithObject:[NSString class]]];
	XCTAssertTrue([failing initializeDatabaseWithError:NULL]);
	[failing beginBulkInserts];
	[failing addObject:@"committed-in-A"];
	NSURL *blocker = [self.tempDirectory URLByAppendingPathComponent:@"not-a-directory" isDirectory:NO];
	XCTAssertTrue([[NSFileManager defaultManager] createFileAtPath:blocker.path contents:[NSData data] attributes:nil]);
	delegateFail.directory = blocker;
	[failing endBulkInserts];
	XCTAssertNotNil(failing.bulkInsertError);
	XCTAssertEqual(failing.state, MADArrayCachingStateUnknown);
	XCTAssertEqual(failing.count, (NSUInteger)0);
	error = nil;
	id object = @"sentinel";
	XCTAssertFalse([failing objectAtIndex:0 object:&object error:&error]);
	XCTAssertNotNil(error);
	NSError *firstError = [failing.bulkInsertError copy];
	[failing endBulkInserts];
	XCTAssertNotNil(failing.bulkInsertError);
	XCTAssertEqualObjects(failing.bulkInsertError.domain, firstError.domain);
	XCTAssertEqual(failing.bulkInsertError.code, firstError.code);
	delegateFail.directory = self.tempDirectory;
	error = nil;
	XCTAssertTrue([failing initializeDatabaseWithError:&error], @"%@", error);
	XCTAssertNil(failing.bulkInsertError);
	XCTAssertEqual(failing.count, (NSUInteger)1);
	XCTAssertEqualObjects([failing objectAtIndex:0], @"committed-in-A");
	[failing finalizeDatabase];
}

- (void)testArrayCachingLegacyStatementPreparationFailure {
	NSFileManager *fm = [NSFileManager defaultManager];
	NSURL *directoryA = self.tempDirectory;
	NSURL *directoryB = [self.tempDirectory URLByAppendingPathComponent:@"other" isDirectory:YES];
	XCTAssertTrue([fm createDirectoryAtURL:directoryB withIntermediateDirectories:YES attributes:nil error:NULL]);
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = directoryA;
	MADArrayCaching *cache = [[MADArrayCaching alloc] initWithIdentifier:@"correctionPrep"
														  cachedDelegate:delegate
																   types:[NSSet setWithObject:[NSString class]]];
	XCTAssertTrue([cache initializeDatabaseWithError:NULL]);
	[cache beginBulkInserts];
	[cache addObject:@"alpha-in-A"];
	NSURL *badURL = [directoryB URLByAppendingPathComponent:@"correctionPrep.madac"];
	NSError *error = nil;
	XCTAssertTrue([MADPrivateStorage prepareManagedFileAtURL:badURL createIfMissing:YES error:&error], @"%@", error);
	sqlite3 *handle = NULL;
	XCTAssertEqual(sqlite3_open(badURL.path.UTF8String, &handle), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(handle, "CREATE TABLE wrong_schema (x INTEGER);", NULL, NULL, NULL), SQLITE_OK);
	sqlite3_close(handle);
	delegate.directory = directoryB;
	[cache endBulkInserts];
	XCTAssertNotNil(cache.bulkInsertError);
	XCTAssertEqual(cache.state, MADArrayCachingStateUnknown);
	XCTAssertEqual(cache.count, (NSUInteger)0);
	error = nil;
	id object = nil;
	XCTAssertFalse([cache objectAtIndex:0 object:&object error:&error]);
	XCTAssertNotNil(error);
	delegate.directory = directoryA;
	error = nil;
	XCTAssertTrue([cache initializeDatabaseWithError:&error], @"%@", error);
	XCTAssertEqual(cache.count, (NSUInteger)1);
	XCTAssertEqualObjects([cache objectAtIndex:0], @"alpha-in-A");
	[cache finalizeDatabase];
}

- (void)testLayoutInitializationFailureClearsOldStateAndDecodedPages {
	NSURL *directoryA = self.tempDirectory;
	NSURL *directoryB = [self.tempDirectory URLByAppendingPathComponent:@"other" isDirectory:YES];
	XCTAssertTrue([[NSFileManager defaultManager] createDirectoryAtURL:directoryB
											 withIntermediateDirectories:YES attributes:nil error:NULL]);
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = directoryA;
	NSSet *types = [NSSet setWithObjects:[NSArray class], [NSNumber class], nil];
	MADArrayCaching *cache = [[MADArrayCaching alloc] initWithIdentifier:@"correctionLayoutih{612, 792}_gen"
														  cachedDelegate:delegate types:types
															  recordKind:MADLayoutRecordKindRowIDs
														  identityDigest:MADLayoutTestDigestA()
													   decodedByteBudget:1048576];
	XCTAssertTrue([cache initializeDatabaseWithError:NULL]);
	[cache beginBulkInserts];
	for (NSUInteger i = 0; i < 2; i++) [cache addObject:[self layoutValuesForPage:i]];
	[cache endBulkInserts];
	XCTAssertNil(cache.bulkInsertError);
	XCTAssertEqualObjects([cache objectAtIndex:0], [self layoutValuesForPage:0]);
	XCTAssertGreaterThan(cache.decodedByteUsage, (NSUInteger)0);
	NSURL *blocker = [self.tempDirectory URLByAppendingPathComponent:@"not-a-directory" isDirectory:NO];
	XCTAssertTrue([[NSFileManager defaultManager] createFileAtPath:blocker.path contents:[NSData data] attributes:nil]);
	delegate.directory = blocker;
	NSError *error = nil;
	XCTAssertFalse([cache initializeDatabaseWithError:&error]);
	XCTAssertNotNil(error);
	XCTAssertEqual(cache.state, MADArrayCachingStateUnknown);
	XCTAssertNotNil(cache.bulkInsertError);
	XCTAssertEqual(cache.decodedByteUsage, (NSUInteger)0);
	XCTAssertEqual(cache.count, (NSUInteger)0);
	id object = nil;
	error = nil;
	XCTAssertFalse([cache objectAtIndex:0 object:&object error:&error]);
	XCTAssertNotNil(error);
	delegate.directory = directoryA;
	error = nil;
	XCTAssertTrue([cache initializeDatabaseWithError:&error], @"%@", error);
	XCTAssertEqual(cache.state, MADArrayCachingStateLoaded);
	XCTAssertNil(cache.bulkInsertError);
	XCTAssertEqual(cache.count, (NSUInteger)2);
	XCTAssertEqualObjects([cache objectAtIndex:1], [self layoutValuesForPage:1]);
	[cache finalizeDatabase];
}

- (void)testLayoutFailedStatementPreparationIsRejected {
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = self.tempDirectory;
	NSSet *types = [NSSet setWithObjects:[NSArray class], [NSNumber class], nil];
	MADArrayCaching *cache = [[MADArrayCaching alloc] initWithIdentifier:@"correctionPrepLayoutih{612, 792}_gen"
														  cachedDelegate:delegate types:types
															  recordKind:MADLayoutRecordKindRowIDs
														  identityDigest:MADLayoutTestDigestA()
													   decodedByteBudget:1048576];
	XCTAssertTrue([cache initializeDatabaseWithError:NULL]);
	[cache beginBulkInserts];
	[cache addObject:[self layoutValuesForPage:0]];
	[cache endBulkInserts];
	NSURL *storeURL = cache.storeURL;
	[cache finalizeDatabase];
	MADLayoutTestExecSQL(storeURL,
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
	MADArrayCaching *broken = [[MADArrayCaching alloc] initWithIdentifier:@"correctionPrepLayoutih{612, 792}_gen"
															cachedDelegate:delegate types:types
																recordKind:MADLayoutRecordKindRowIDs
															identityDigest:MADLayoutTestDigestA()
													 decodedByteBudget:1048576];
	NSError *error = nil;
	XCTAssertFalse([broken initializeDatabaseWithError:&error]);
	XCTAssertNotNil(error);
	XCTAssertEqual(broken.state, MADArrayCachingStateUnknown);
	XCTAssertNotNil(broken.bulkInsertError);
	id object = nil;
	error = nil;
	XCTAssertFalse([broken objectAtIndex:0 object:&object error:&error]);
	XCTAssertNotNil(error);
}

- (void)testManagedConsumersRefuseFailedNamespacePreparation {
	NSFileManager *fm = [NSFileManager defaultManager];
	NSURL *cachesRoot = [MADURLFactory newURLForLocalCacheDirectory];
	XCTAssertNotNil(cachesRoot);
	NSString *handle = [NSString stringWithFormat:@"plain-cache-%@", NSUUID.UUID.UUIDString];
	NSURL *failedDirectory = [cachesRoot URLByAppendingPathComponent:handle isDirectory:YES];
	NSError *error = nil;
	XCTAssertTrue([fm createDirectoryAtURL:failedDirectory withIntermediateDirectories:YES attributes:nil error:&error], @"%@", error);
	[[NSFileManager defaultManager] setAttributes:@{NSFilePosixPermissions:@0755} ofItemAtPath:failedDirectory.path error:NULL];
	NSURL *sentinel = [failedDirectory URLByAppendingPathComponent:@"keep.txt"];
	NSData *sentinelData = [@"keep-sentinel" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertTrue([sentinelData writeToURL:sentinel options:NSDataWritingAtomic error:&error], @"%@", error);
	NSURL *returned = [MADURLFactory newURLForLocalCacheDirectoryNamed:handle];
	XCTAssertNotNil(returned);
	XCTAssertEqualObjects(returned.path, failedDirectory.path);
	XCTAssertFalse([MADPrivateStorage managedDirectoryIsPrivateAtURL:returned]);
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 cacheDirectory:returned];
	XCTAssertNotNil(table.storageError);
	XCTAssertNil(table.databaseForSelects);
	XCTAssertFalse([fm fileExistsAtPath:[[failedDirectory URLByAppendingPathComponent:@"7.maddb"] path]]);
	MADArrayCachingDirectoryDouble *delegate = [[MADArrayCachingDirectoryDouble alloc] init];
	delegate.directory = returned;
	MADArrayCaching *cache = [[MADArrayCaching alloc] initWithIdentifier:@"failedNamespace"
														  cachedDelegate:delegate
																   types:[NSSet setWithObject:[NSString class]]];
	error = nil;
	XCTAssertFalse([cache initializeDatabaseWithError:&error]);
	XCTAssertNotNil(error);
	XCTAssertEqual(cache.state, MADArrayCachingStateUnknown);
	NSArray<NSString *> *contents = [fm contentsOfDirectoryAtPath:failedDirectory.path error:NULL];
	for (NSString *name in contents) {
		XCTAssertFalse([name.pathExtension isEqualToString:@"madac"]);
		XCTAssertFalse([name.pathExtension isEqualToString:@"maddb"]);
	}
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:sentinel], sentinelData);
	XCTAssertEqual([[fm attributesOfItemAtPath:sentinel.path error:NULL][NSFilePosixPermissions] unsignedShortValue] & 0777, 0644);
	[fm removeItemAtURL:failedDirectory error:nil];
}

- (void)testDatabaseConnectionLifetimeCoversOutstandingResources {
	NSURL *directory = self.tempDirectory;
	NSURL *databaseURL = [directory URLByAppendingPathComponent:@"lifetime.sqlite"];
	NSURL *copyOrdinary = [directory URLByAppendingPathComponent:@"copy-ordinary.sqlite"];
	NSURL *copyMultiple = [directory URLByAppendingPathComponent:@"copy-multiple.sqlite"];
	NSURL *copyStatement = [directory URLByAppendingPathComponent:@"copy-statement.sqlite"];
	NSURL *copyReleased = [directory URLByAppendingPathComponent:@"copy-released.sqlite"];
	NSError *error = nil;
	XCTAssertTrue([MADPrivateStorage prepareManagedFileAtURL:databaseURL createIfMissing:YES error:&error], @"%@", error);
	sqlite3 *seed = NULL;
	XCTAssertEqual(sqlite3_open(databaseURL.path.UTF8String, &seed), SQLITE_OK);
	XCTAssertEqual(sqlite3_exec(seed, "CREATE TABLE people (name TEXT); INSERT INTO people VALUES('alice');",
								NULL, NULL, NULL), SQLITE_OK);
	sqlite3_close(seed);

	NSURL *missingURL = [directory URLByAppendingPathComponent:@"missing-init.sqlite"];
	MADDatabaseSqlite3 *failedInitialization = [[MADDatabaseSqlite3 alloc] init];
	failedInitialization.databaseConnection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:missingURL];
	error = nil;
	XCTAssertFalse([failedInitialization openDatabaseWithFlags:SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX error:&error]);
	XCTAssertNotNil(error);
	error = nil;
	XCTAssertTrue([MADPrivateStorage prepareManagedFileAtURL:missingURL createIfMissing:YES error:&error], @"%@", error);
	error = nil;
	XCTAssertTrue([MADPrivateStorage writePrivateData:[@"x" dataUsingEncoding:NSUTF8StringEncoding]
											   toURL:missingURL error:&error], @"%@", error);

	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:databaseURL];
	MADDatabaseSqlite3 *holder = [[MADDatabaseSqlite3 alloc] init];
	holder.databaseConnection = connection;
	error = nil;
	XCTAssertTrue([holder openDatabaseWithFlags:SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX error:&error], @"%@", error);
	[holder closeDatabaseConnectionIfOpen];
	[holder closeDatabaseConnectionIfOpen];
	error = nil;
	XCTAssertTrue([MADPrivateStorage copyPrivateFileAtURL:databaseURL toURL:copyOrdinary error:&error], @"%@", error);

	MADDatabaseSqlite3 *first = [[MADDatabaseSqlite3 alloc] init];
	first.databaseConnection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:databaseURL];
	MADDatabaseSqlite3 *second = [[MADDatabaseSqlite3 alloc] init];
	second.databaseConnection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:databaseURL];
	error = nil;
	XCTAssertTrue([first openDatabaseWithFlags:SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX error:&error], @"%@", error);
	error = nil;
	XCTAssertTrue([second openDatabaseWithFlags:SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX error:&error], @"%@", error);
	[first closeDatabaseConnectionIfOpen];
	error = nil;
	XCTAssertFalse([MADPrivateStorage copyPrivateFileAtURL:databaseURL toURL:copyMultiple error:&error]);
	XCTAssertEqual(error.code, MADPrivateStorageErrorDatabaseInUse);
	[second closeDatabaseConnectionIfOpen];
	error = nil;
	XCTAssertTrue([MADPrivateStorage copyPrivateFileAtURL:databaseURL toURL:copyMultiple error:&error], @"%@", error);

	MADDatabaseSqlite3 *statementHolder = [[MADDatabaseSqlite3 alloc] init];
	statementHolder.databaseConnection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:databaseURL];
	error = nil;
	XCTAssertTrue([statementHolder openDatabaseWithFlags:SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX error:&error], @"%@", error);
	sqlite3 *rawHandle = (sqlite3 *)statementHolder.databaseHandle;
	sqlite3_stmt *statement = NULL;
	XCTAssertEqual(sqlite3_prepare_v2(rawHandle, "SELECT name FROM people LIMIT 1;", -1, &statement, NULL), SQLITE_OK);
	XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);
	XCTAssertTrue(sqlite3_column_text(statement, 0) != NULL &&
				  strcmp((const char *)sqlite3_column_text(statement, 0), "alice") == 0);
	[statementHolder closeDatabaseConnectionIfOpen];
	error = nil;
	XCTAssertFalse([MADPrivateStorage copyPrivateFileAtURL:databaseURL toURL:copyStatement error:&error]);
	XCTAssertEqual(error.code, MADPrivateStorageErrorDatabaseInUse);
	XCTAssertTrue(sqlite3_column_text(statement, 0) != NULL &&
				  strcmp((const char *)sqlite3_column_text(statement, 0), "alice") == 0);
	XCTAssertEqual(sqlite3_finalize(statement), SQLITE_OK);
	[statementHolder closeDatabaseConnectionIfOpen];
	error = nil;
	XCTAssertTrue([MADPrivateStorage copyPrivateFileAtURL:databaseURL toURL:copyReleased error:&error], @"%@", error);
}

#if TARGET_OS_OSX
static int MADCorrectionRunExternalExclusiveProbe(NSURL *databaseURL, NSString **outOutput) {
	NSTask *task = [[NSTask alloc] init];
	task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/sqlite3"];
	task.arguments = @[@"-cmd", @".timeout 0", databaseURL.path, @"BEGIN EXCLUSIVE; ROLLBACK;"];
	NSPipe *pipe = [NSPipe pipe];
	task.standardOutput = pipe;
	task.standardError = pipe;
	NSError *launchError = nil;
	BOOL launched = NO;
	@try {
		launched = [task launchAndReturnError:&launchError];
	} @catch (NSException *exception) {
		launchError = [NSError errorWithDomain:@"MADCorrectionExternalProbe" code:1
									  userInfo:@{ NSLocalizedDescriptionKey: exception.reason ?: @"launch exception" }];
	}
	if (!launched) {
		if (outOutput != NULL) *outOutput = launchError.description ?: @"external sqlite3 launch failed";
		return -1;
	}
	[task waitUntilExit];
	NSData *data = [[pipe fileHandleForReading] readDataToEndOfFile];
	if (outOutput != NULL) {
		*outOutput = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
	}
	return task.terminationStatus;
}

- (void)testDatabaseConnectionOutstandingStatementBlocksExternalProcess {
	NSURL *directory = self.tempDirectory;
	NSURL *databaseURL = [directory URLByAppendingPathComponent:@"external-lifetime.sqlite"];
	NSURL *copyWhileLive = [directory URLByAppendingPathComponent:@"external-copy-live.sqlite"];
	NSURL *copyAfterRelease = [directory URLByAppendingPathComponent:@"external-copy-released.sqlite"];
	NSError *error = nil;
	XCTAssertTrue([MADPrivateStorage prepareManagedFileAtURL:databaseURL createIfMissing:YES error:&error], @"%@", error);
	MADDatabaseSqlite3 *holder = [[MADDatabaseSqlite3 alloc] init];
	holder.databaseConnection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:databaseURL];
	error = nil;
	XCTAssertTrue([holder openDatabaseWithFlags:SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX error:&error], @"%@", error);
	sqlite3 *handle = (sqlite3 *)holder.databaseHandle;
	XCTAssertTrue(handle != NULL);
	XCTAssertEqual(sqlite3_exec(handle, "CREATE TABLE t (v TEXT); INSERT INTO t VALUES('before');", NULL, NULL, NULL), SQLITE_OK);
	sqlite3_stmt *statement = NULL;
	XCTAssertEqual(sqlite3_prepare_v2(handle, "SELECT v FROM t ORDER BY rowid LIMIT 1;", -1, &statement, NULL), SQLITE_OK);
	XCTAssertTrue(statement != NULL);
	XCTAssertEqual(sqlite3_step(statement), SQLITE_ROW);
	XCTAssertTrue(sqlite3_column_text(statement, 0) != NULL &&
				  strcmp((const char *)sqlite3_column_text(statement, 0), "before") == 0);
	// Close the wrapper while the externally owned statement keeps SQLite's
	// connection alive.  Registration and the stepped SELECT's read lock must
	// both remain until that statement is finalized.
	[holder closeDatabaseConnectionIfOpen];
	error = nil;
	XCTAssertFalse([MADPrivateStorage copyPrivateFileAtURL:databaseURL toURL:copyWhileLive error:&error]);
	XCTAssertEqual(error.code, MADPrivateStorageErrorDatabaseInUse);
	NSString *lockedOutput = nil;
	int lockedStatus = MADCorrectionRunExternalExclusiveProbe(databaseURL, &lockedOutput);
	XCTAssertNotEqual(lockedStatus, 0, @"external process acquired exclusive access while statement is live: %@", lockedOutput);
	XCTAssertTrue([lockedOutput containsString:@"locked"], @"unexpected external probe output: %@", lockedOutput);
	XCTAssertTrue(sqlite3_column_text(statement, 0) != NULL &&
				  strcmp((const char *)sqlite3_column_text(statement, 0), "before") == 0);
	XCTAssertEqual(sqlite3_finalize(statement), SQLITE_OK);
	NSString *releasedOutput = nil;
	int releasedStatus = MADCorrectionRunExternalExclusiveProbe(databaseURL, &releasedOutput);
	XCTAssertEqual(releasedStatus, 0, @"external process failed after statement release: %@", releasedOutput);
	error = nil;
	XCTAssertTrue([MADPrivateStorage copyPrivateFileAtURL:databaseURL toURL:copyAfterRelease error:&error], @"%@", error);
}
#endif

- (void)testDatabaseConnectionDeallocFinalizesOwnedBulkStatement {
	NSURL *directory = self.tempDirectory;
	NSURL *rowURL = [directory URLByAppendingPathComponent:@"7.maddb"];
	sqlite3 *rawHandle = NULL;
	@autoreleasepool {
		MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 cacheDirectory:directory];
		MADDataColumn *column = [[MADDataColumn alloc] initWithIdentifier:@"name"];
		column.fieldName = @"name";
		column.type = MADDataTypeString;
		[table addColumn:column];
		NSError *error = nil;
		XCTAssertTrue([table addRowWithDataForFieldKeys:@{ @"name": @"bulk-owned" } error:&error], @"%@", error);
		MADDatabaseSqlite3 *inserts = [table valueForKey:@"databaseForInserts"];
		rawHandle = inserts != nil ? (sqlite3 *)inserts.databaseHandle : NULL;
		XCTAssertTrue(rawHandle != NULL);
		if (rawHandle != NULL) {
			XCTAssertEqual(sqlite3_exec(rawHandle, "BEGIN IMMEDIATE;", NULL, NULL, NULL), SQLITE_OK);
		}
		table = nil;
	}
	sqlite3 *probe = NULL;
	XCTAssertEqual(sqlite3_open_v2(rowURL.path.UTF8String, &probe,
								   SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, NULL), SQLITE_OK);
	sqlite3_busy_timeout(probe, 0);
	int beginResult = sqlite3_exec(probe, "BEGIN IMMEDIATE;", NULL, NULL, NULL);
	if (beginResult == SQLITE_OK) sqlite3_exec(probe, "ROLLBACK;", NULL, NULL, NULL);
	sqlite3_close(probe);
	XCTAssertEqual(beginResult, SQLITE_OK);
	NSURL *copyURL = [directory URLByAppendingPathComponent:@"dealloc-copy.sqlite"];
	NSError *error = nil;
	XCTAssertTrue([MADPrivateStorage copyPrivateFileAtURL:rowURL toURL:copyURL error:&error], @"%@", error);
}

- (void)testDataTableFastEnumeratorsRefuseFailedLoadBeforeUrlReplacement {
	NSFileManager *fm = [NSFileManager defaultManager];
	NSURL *directoryA = self.tempDirectory;
	NSURL *directoryB = [self.tempDirectory URLByAppendingPathComponent:@"other" isDirectory:YES];
	XCTAssertTrue([fm createDirectoryAtURL:directoryB withIntermediateDirectories:YES attributes:nil error:NULL]);
	NSError *error = nil;
	MADDataTableFast *seedA = MADCorrectionSeedFastTable(directoryA, @"alpha", &error);
	XCTAssertNil(error, @"%@", error);
	NSDictionary *plistA = [[seedA copyPlist] copy];
	[seedA closeConnections];
	MADDataTableFast *seedB = MADCorrectionSeedFastTable(directoryB, @"bravo", &error);
	XCTAssertNil(error, @"%@", error);
	NSDictionary *plistB = [[seedB copyPlist] copy];
	[seedB closeConnections];
	MADArrayCachingDirectoryDouble *delegateA = [[MADArrayCachingDirectoryDouble alloc] init];
	delegateA.directory = directoryA;
	MADArrayCachingDirectoryDouble *delegateB = [[MADArrayCachingDirectoryDouble alloc] init];
	delegateB.directory = directoryB;
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7 fromCache:YES];
	table.cacheDelegate = delegateA;
	error = nil;
	XCTAssertTrue([table loadWithPlist:plistA error:&error], @"%@", error);
	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES]]];
	XCTAssertEqual(table.sortDescriptors.count, (NSUInteger)1);
	XCTAssertEqualObjects(MADCorrectionEnumeratedValues([table enumeratorForAllObjectsSorted]),
						  (@[ @{ @"ROWID": @1, @"name": @"alpha" } ]));
	XCTAssertEqualObjects(MADCorrectionEnumeratedValues([table enumeratorForKeyObjectsSorted]),
						  (@[ @{ @"ROWID": @1, @"name": @"alpha" } ]));
	XCTAssertEqualObjects(MADCorrectionEnumeratedValues([table enumeratorForAllObjectsSortedRowIdOnly]), (@[ @1 ]));
	XCTAssertEqualObjects(MADCorrectionEnumeratedValues([table enumeratorForRowIds:@[@1]]),
						  (@[ @{ @"ROWID": @1, @"name": @"alpha" } ]));
	XCTAssertEqualObjects(MADCorrectionEnumeratedValues([table objectEnumerator]),
						  (@[ @{ @"ROWID": @1, @"name": @"alpha" } ]));
	NSURL *rowURL_A = [directoryA URLByAppendingPathComponent:@"7.maddb"];
	NSData *bytesA = [NSData dataWithContentsOfURL:rowURL_A];
	XCTAssertGreaterThan(bytesA.length, (NSUInteger)0);

	error = nil;
	XCTAssertFalse([table loadWithPlist:@{} error:&error]);
	XCTAssertNotNil(error);
	XCTAssertNotNil(table.storageError);
	NSURL *heldURL = [table valueForKey:@"urlFastCache"];
	XCTAssertEqualObjects(heldURL.path, rowURL_A.path);

	MADDataTableObjectEnumerator *sorted = (MADDataTableObjectEnumerator *)[table enumeratorForAllObjectsSorted];
	XCTAssertNotNil(sorted);
	XCTAssertTrue(MADCorrectionErrorsMatch(sorted.error, table.storageError));
	XCTAssertEqualObjects(MADCorrectionEnumeratedValues(sorted), @[]);
	MADDataTableSingleColumnEnumerator *rowIds = (MADDataTableSingleColumnEnumerator *)[table enumeratorForAllObjectsSortedRowIdOnly];
	XCTAssertNotNil(rowIds);
	XCTAssertTrue(MADCorrectionErrorsMatch(rowIds.error, table.storageError));
	XCTAssertEqualObjects(MADCorrectionEnumeratedValues(rowIds), @[]);
	MADDataTableObjectEnumerator *keys = (MADDataTableObjectEnumerator *)[table enumeratorForKeyObjectsSorted];
	XCTAssertNotNil(keys);
	XCTAssertTrue(MADCorrectionErrorsMatch(keys.error, table.storageError));
	XCTAssertEqualObjects(MADCorrectionEnumeratedValues(keys), @[]);
	MADDataTableObjectEnumerator *byIds = (MADDataTableObjectEnumerator *)[table enumeratorForRowIds:@[@1]];
	XCTAssertNotNil(byIds);
	XCTAssertTrue(MADCorrectionErrorsMatch(byIds.error, table.storageError));
	XCTAssertEqualObjects(MADCorrectionEnumeratedValues(byIds), @[]);
	MADDataTableObjectEnumerator *ordinary = (MADDataTableObjectEnumerator *)[table objectEnumerator];
	XCTAssertNotNil(ordinary);
	XCTAssertTrue(MADCorrectionErrorsMatch(ordinary.error, table.storageError));
	XCTAssertEqualObjects(MADCorrectionEnumeratedValues(ordinary), @[]);
	NSError *sliceError = nil;
	XCTAssertNil([table objectEnumeratorFromRow:0 limit:NSNotFound error:&sliceError]);
	XCTAssertTrue(MADCorrectionErrorsMatch(sliceError, table.storageError));
	sliceError = nil;
	XCTAssertNil([table objectsForGroupKeys:@[] error:&sliceError]);
	XCTAssertNotNil(sliceError);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:rowURL_A], bytesA);
	XCTAssertEqual(MADCorrectionRowCount(rowURL_A), 1);

	table.cacheDelegate = delegateB;
	error = nil;
	XCTAssertTrue([table loadWithPlist:plistB error:&error], @"%@", error);
	XCTAssertNil(table.storageError);
	[table sortUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES]]];
	XCTAssertEqualObjects(MADCorrectionEnumeratedValues([table enumeratorForAllObjectsSorted]),
						  (@[ @{ @"ROWID": @1, @"name": @"bravo" } ]));
	XCTAssertEqualObjects(MADCorrectionEnumeratedValues([table enumeratorForKeyObjectsSorted]),
						  (@[ @{ @"ROWID": @1, @"name": @"bravo" } ]));
	XCTAssertEqualObjects(MADCorrectionEnumeratedValues([table enumeratorForAllObjectsSortedRowIdOnly]), (@[ @1 ]));
	XCTAssertEqualObjects(MADCorrectionEnumeratedValues([table enumeratorForRowIds:@[@1]]),
						  (@[ @{ @"ROWID": @1, @"name": @"bravo" } ]));
	XCTAssertEqualObjects(MADCorrectionEnumeratedValues([table objectEnumerator]),
						  (@[ @{ @"ROWID": @1, @"name": @"bravo" } ]));
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:rowURL_A], bytesA);
	[table closeConnections];
}

@end
