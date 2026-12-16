//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADHeadlessDocumentTests.m
//  Linux/Tests
//
//  The data path, end to end, without a UI: MADHeadlessDocument opens a portable
//  .mad, reads its definition out of the store, compiles the query, and the
//  application's own refresh chain (MADOperationRefresh and its two initializers)
//  runs against it and fills the row cache.  This is Phase D's checkpoint in test
//  form (docs/developers/build/linux.md §9).
//
//  The document is the checked-in portable copy of the London sample
//  (CLI/Fixtures/London.portable.mad, made on the Mac -- a legacy document needs
//  Core Data to convert, which is why the fixture exists at all; see
//  CLI/Fixtures/README.md).  Its source database is chinook.sqlite3, which the app
//  ships as a sample and which this test puts where the Sqlite3 driver looks.
//

#import "MADTestSupport.h"
#import <Foundation/NSDecimalNumber.h>

#if defined(_WIN32)
#include <stdlib.h>
#include <windows.h>
#endif


#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADDocumentStore.h>
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADOperationRefresh.h>
#import <MAD/MADOperationRefreshInitialize.h>
#import <MAD/MADOperationRefreshInitalizeMainDataTable.h>
#import <MAD/MADRefreshTelemetry.h>
#import <MAD/MADDatabaseConnection+Constructor.h>
#import <MAD/MADQueryFull.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabase+Extras.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqDocumentElement.h>
#import <MAD/RptqDocumentElement+Extras.h>
#import <MAD/RptqNumericFormat.h>
#import <MAD/RptqStoreContext.h>

#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseConnection.h>
#import <MADFoundation/MADApplication.h>
#import <MADFoundation/MADOperationQueue.h>
#import <MADFoundation/MADURLFactory.h>

// __FILE__ is absolute here (CMake hands the compiler an absolute path), so
// Tests -> Linux -> the repository root.
static NSString *MADHeadlessFixturePath(void) {
	NSString *testFile = [@(__FILE__) stringByDeletingLastPathComponent];
	NSString *linuxDirectory = [testFile stringByDeletingLastPathComponent];
	NSString *repositoryRoot = [linuxDirectory stringByDeletingLastPathComponent];
	return [[repositoryRoot stringByAppendingPathComponent: @"CLI/Fixtures"]
			stringByAppendingPathComponent: @"London.portable.mad"];
}

static NSString *MADHeadlessSampleDatabasePath(void) {
	NSString *testFile = [@(__FILE__) stringByDeletingLastPathComponent];
	NSString *linuxDirectory = [testFile stringByDeletingLastPathComponent];
	NSString *repositoryRoot = [linuxDirectory stringByDeletingLastPathComponent];
	return [[repositoryRoot stringByAppendingPathComponent:
			 @"MADDesigner/Resources/Assets/Samples.xcassets/Data/chinook.dataset"]
			stringByAppendingPathComponent: @"chinook.sqlite3"];
}

static BOOL MADHeadlessFixtureIsThere(void) {
	return [[NSFileManager defaultManager] fileExistsAtPath: MADHeadlessFixturePath()];
}

/// Put the sample database where the document's Sqlite3 connection will look for
/// it: the connection stores a bare filename and MADURLFactory resolves it against
/// the app-support directory, so that is where it goes.  It has to happen before
/// anything opens the connection -- Sqlite3 creates an empty file for a missing
/// database, and that empty file is what "no such table" comes from.
static void MADHeadlessInstallSampleDatabase(void) {
	NSString *samplePath = MADHeadlessSampleDatabasePath();
	if (![[NSFileManager defaultManager] fileExistsAtPath: samplePath]) return;

	NSURL *supportDirectory = [MADURLFactory newURLLocalApplicationSupportDirectoryForGroupID: [MADApplication groupIdentifier]];
	NSURL *target = [supportDirectory URLByAppendingPathComponent: @"chinook.sqlite3"];	// the document's dbname
	NSFileManager *fileManager = [NSFileManager defaultManager];
	[fileManager createDirectoryAtURL: supportDirectory withIntermediateDirectories: YES attributes: nil error: NULL];
	[fileManager removeItemAtURL: target error: NULL];
	[fileManager copyItemAtURL: [NSURL fileURLWithPath: samplePath] toURL: target error: NULL];
}

/// The opened fixture, or nil.  One document per process, as the CLI has: opening
/// the same .mad twice would unarchive the second copy over the first one's guts.
/// Retained because the library is ARC and the test's autorelease pool is not the
/// document's keeper (Linux/AGENTS.md).
static MADHeadlessDocument *MADHeadlessDocumentForTests(void) {
	static MADHeadlessDocument *document = nil;
	if (document == nil) {
		MADHeadlessInstallSampleDatabase();
		document = [[MADHeadlessDocument documentWithContentsOfURL: [NSURL fileURLWithPath: MADHeadlessFixturePath()]
															 error: NULL] retain];
	}
	return document;
}

#pragma mark - The definition

static void testOpeningReadsTheDefinition(void) {
	MAD_NEED(MADHeadlessFixtureIsThere(), @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	MADHeadlessDocument *document = MADHeadlessDocumentForTests();
	MAD_NEED(document != nil, @"could not open CLI/Fixtures/London.portable.mad");
	if (document == nil) return;

	MAD_PASS(document.storeContext != nil, "the portable store opened");
	MAD_PASS(document.activeDocumentModel != nil, "the document definition was read");

	NSArray *tables = [document.storeContext objectsForEntity: @"RptqDatabaseSchemaTable"];
	MAD_PASS(tables.count == 11, "chinook's eleven tables are in the schema");
}

static void testTheQueryCompilesToSQL(void) {
	MAD_NEED(MADHeadlessFixtureIsThere(), @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	MADHeadlessDocument *document = MADHeadlessDocumentForTests();
	MAD_NEED(document != nil, @"could not open CLI/Fixtures/London.portable.mad");
	if (document == nil) return;

	NSError *error = nil;
	NSString *sql = [document.mainQuery copySQLWithManagedObjectContext: document.storeContext error: &error];
	MAD_PASS(sql != nil, "the document's query produced SQL");
	MAD_PASS([sql hasPrefix: @"SELECT\n"], "the statement starts with SELECT");
	MAD_PASS([sql rangeOfString: @"FROM"].location != NSNotFound, "the statement names a source");
	NSString *upper = [sql uppercaseString];
	MAD_PASS([upper rangeOfString: @"CITY"].location != NSNotFound, "the London sample's city field is selected");
	MAD_PASS([sql rangeOfString: @"'London'"].location != NSNotFound, "the London sample's predicate is in the statement");
}

static void testTheDataSourceResolvesWithoutCredentials(void) {
	MAD_NEED(MADHeadlessFixtureIsThere(), @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	MADHeadlessDocument *document = MADHeadlessDocumentForTests();
	MAD_NEED(document != nil, @"could not open CLI/Fixtures/London.portable.mad");
	if (document == nil) return;

	// The connection comes from the stored credential row through the driver
	// registry, and a Sqlite3 connection needs no credentials.
	MAD_PASS(document.database != nil, "the driver was constructed");
	MAD_PASS([NSStringFromClass([document.database class]) rangeOfString: @"Sqlite3"].location != NSNotFound,
			 "the Sqlite3 driver answers a Sqlite3 document");
}

// A document reconnects through -updateDatabaseWithConnection: (the connection
// editor and the refresh's apply path both use it).  The cached mainQuery must
// pick up the new dialect; otherwise a compile after the change still speaks the
// old database's quoting.
static void testMainQueryUsesTheUpdatedDatabaseDialect(void) {
	MAD_NEED(MADHeadlessFixtureIsThere(), @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	MADHeadlessDocument *document = MADHeadlessDocumentForTests();
	MAD_NEED(document != nil, @"could not open CLI/Fixtures/London.portable.mad");
	if (document == nil) return;

	// MRC: the document releases the old database when the update replaces it.
	MADDatabase *original = [document.database retain];
	MADQueryFull *mainQuery = document.mainQuery;
	NSError *error = nil;
	NSString *sqliteSQL = [mainQuery SQLOnlyActiveFields:NO
								   managedObjectContext:document.storeContext
												  error:&error];
	MAD_PASS(sqliteSQL != nil, "the SQLite query compiles");
	MAD_PASS([sqliteSQL rangeOfString:@"["].location == NSNotFound,
			 "the SQLite query is not bracket-quoted");

	MADDatabaseConnection *tds = [MADDatabaseConnection newDatabaseConnectionWithType:MADDatabaseTypeTDS
																				  host:@"localhost"
																			  database:@"London"
																				  port:1433];
	[document updateDatabaseWithConnection:tds];

	error = nil;
	NSString *tdsSQL = [mainQuery SQLOnlyActiveFields:NO
							   managedObjectContext:document.storeContext
											  error:&error];
	MAD_PASS(tdsSQL != nil, "the TDS query compiles");
	MAD_PASS([tdsSQL rangeOfString:@"["].location != NSNotFound,
			 "the cached main query uses the updated dialect");

	// Restore the singleton's source for the rest of the suite.
	[document updateDatabaseWithConnection:original.databaseConnection];
	[original release];
}

#pragma mark - Rendered values

// The report's money is formatted from the document's own locale and precision, not
// the machine's (docs/project/registers/BUGS.md).  Both facts are asserted here because this is where the
// divergence was measured: the image's current locale is en_US_POSIX, which used to
// render "$ 1" where the Mac rendered "$0.99".
static void testMoneyIsFormattedFromTheDocumentNotTheMachine(void) {
	MAD_NEED(MADHeadlessFixtureIsThere(), @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	MADHeadlessDocument *document = MADHeadlessDocumentForTests();
	MAD_NEED(document != nil, @"could not open CLI/Fixtures/London.portable.mad");
	if (document == nil) return;

	RptqStoreContext *context = document.storeContext;
	RptqDocumentElement *element = [context insertObjectForEntity: @"RptqDocumentElement" identifier: 0];
	RptqNumericFormat *format = [context insertObjectForEntity: @"RptqNumericFormat" identifier: 0];
	format.enabled = YES;
	format.decimalCount = 2;
	format.locale = nil;				// no design locale: the fixed fallback
	element.numericFormat = format;

	MAD_PASS_EQUAL([element formattedString: MADDataTypeDouble forValue: @(0.99)], @"$0.99",
				   "a document with no locale falls back to en_US, not to the machine's");
	MAD_PASS_EQUAL([element formattedString: MADDataTypeDouble forValue: @(1234.5)], @"$1,234.50",
				   "with grouping and the document's two decimals");

	format.locale = (id)@"ja_JP";
	MAD_PASS_EQUAL([element formattedString: MADDataTypeDouble forValue: @(1234.5)], @"¥1,234.50",
				   "the yen sign is U+00A5, not GNUstep's fullwidth U+FFE5");

	format.decimalCount = 0;
	MAD_PASS_EQUAL([element formattedString: MADDataTypeDouble forValue: @(1234.5)], @"¥1,234",
				   "and the precision is still the document's (truncating, as both platforms do)");

	format.decimalCount = -4;			// a corrupt store value, not a precision
	MAD_PASS([element formattedString: MADDataTypeDouble forValue: @(1234.5)] != nil,
			 "a negative decimal count does not wrap into a huge fraction width");
}

// Exact decimal formatting: the value's digits and the half-away-from-zero rule
// are kept rather than round-tripped through a binary double.
static void testDecimalFormattingPreservesExactValue(void) {
	MAD_NEED(MADHeadlessFixtureIsThere(), @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	MADHeadlessDocument *document = MADHeadlessDocumentForTests();
	MAD_NEED(document != nil, @"could not open CLI/Fixtures/London.portable.mad");
	if (document == nil) return;

	RptqStoreContext *context = document.storeContext;
	RptqDocumentElement *element = [context insertObjectForEntity: @"RptqDocumentElement" identifier: 0];
	RptqNumericFormat *format = [context insertObjectForEntity: @"RptqNumericFormat" identifier: 0];
	format.enabled = NO;
	format.decimalCount = 0;
	element.numericFormat = format;

	MAD_PASS_EQUAL([element formattedString: MADDataTypeDecimal
								  forValue: [NSDecimalNumber decimalNumberWithString: @"1158.38"]
								   decimals: 2], @"1158.38",
				   "an exact two-place decimal keeps its digits");
	MAD_PASS_EQUAL([element formattedString: MADDataTypeDecimal
								  forValue: [NSDecimalNumber decimalNumberWithString: @"1158.3799999999999"]
								   decimals: 2], @"1158.38",
				   "a decimal rounds half away at the source scale");
	MAD_PASS_EQUAL([element formattedString: MADDataTypeDecimal
								  forValue: [NSDecimalNumber decimalNumberWithString: @"2.345"]
								   decimals: 2], @"2.35",
				   "positive halfway rounds away from zero");
	MAD_PASS_EQUAL([element formattedString: MADDataTypeDecimal
								  forValue: [NSDecimalNumber decimalNumberWithString: @"-2.345"]
								   decimals: 2], @"-2.35",
				   "negative halfway rounds away from zero");
	MAD_PASS_EQUAL([element formattedString: MADDataTypeDecimal
								  forValue: [NSDecimalNumber decimalNumberWithString: @"-0.00"]
								   decimals: 2], @"0.00",
				   "negative zero formats as zero");

	NSString *wide = @"12345678901234567890123456789012345678";
	MAD_PASS_EQUAL([element formattedString: MADDataTypeDecimal
								  forValue: [NSDecimalNumber decimalNumberWithString: wide]
								   decimals: 0], wide,
				   "38 exact integer digits survive formatting");
	NSString *twentyPlaces = @"0.12345678901234567890";
	MAD_PASS_EQUAL([element formattedString: MADDataTypeDecimal
								  forValue: [NSDecimalNumber decimalNumberWithString: twentyPlaces]
								   decimals: 20], twentyPlaces,
				   "more than 12 fractional places are kept");
	MAD_PASS_EQUAL([element formattedString: MADDataTypeDecimal
								  forValue: @"1158.3799999999999"
								   decimals: 2], @"1158.38",
				   "a decimal string rounds exactly too");
	MAD_PASS_EQUAL([element formattedString: MADDataTypeDecimal
								  forValue: @"NaN"
								   decimals: 2], @"NaN",
				   "a non-finite value is left visible rather than turned into zero");

	format.decimalCount = 3;
	MAD_PASS_EQUAL([element formattedString: MADDataTypeDecimal
								  forValue: [NSDecimalNumber decimalNumberWithString: @"1158.38"]
								   decimals: 2], @"1158.380",
				   "the document's explicit precision wins over the source scale");
}

#pragma mark - The refresh

static void testTheRefreshChainFillsTheRowCache(void) {
	MAD_NEED(MADHeadlessFixtureIsThere(), @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	MADHeadlessDocument *document = MADHeadlessDocumentForTests();
	MAD_NEED(document != nil, @"could not open CLI/Fixtures/London.portable.mad");
	if (document == nil) return;

	MAD_NEED([[NSFileManager defaultManager] fileExistsAtPath: MADHeadlessSampleDatabasePath()],
			 @"the chinook sample database is missing");
	if (![[NSFileManager defaultManager] fileExistsAtPath: MADHeadlessSampleDatabasePath()]) return;

	MADOperationRefreshInitializeMainDataTable *initializeTable =
		[[MADOperationRefreshInitializeMainDataTable alloc] initWithDocument: document];
	MADOperationRefreshInitialize *initialize = [[MADOperationRefreshInitialize alloc] initWithDocument: document];
	[initialize addDependency: initializeTable];
	MADOperationRefresh *refresh = [[MADOperationRefresh alloc] initWithDocument: document];
	[refresh addDependency: initializeTable];
	[refresh addDependency: initialize];

	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation: initializeTable];
	[queue addOperation: initialize];
	[queue addOperation: refresh];

	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow: 60];
	while (queue.operationCount > 0 && deadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode
								 beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.02]];
	}

	MAD_PASS(queue.operationCount == 0, "the refresh chain finished");
	MAD_PASS(refresh.errors.count == 0, "the refresh reported no error: %s",
			 refresh.errors.count > 0 ? [[refresh.errors.firstObject description] UTF8String] : "none");
	MAD_PASS(document.didRefresh, "the document reports itself refreshed");
	MAD_PASS(document.numberOfResults == 76, "the London sample's 76 rows are in the row cache");
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath: document.urlDataTableCache.path],
			 "the cache was written where the document says it is");
}

/// Windows reaches one file through `/` or `\`, and compares it without regard
/// to case.  A refresh through one spelling must publish where a read through
/// another spelling finds it.
static void testCacheNamespaceNormalizesWindowsPathSpellings(void) {
#if !defined(_WIN32)
	MAD_SKIP(YES, @"Windows path identity");
	return;
#else
	MADDocumentStore *native = [MADDocumentStore storeForDocumentURL:
		[NSURL fileURLWithPath: @"C:\\Reports\\Case Test.mad"]];
	MADDocumentStore *slashed = [MADDocumentStore storeForDocumentURL:
		[NSURL fileURLWithPath: @"C:/reports/case test.mad"]];
	MAD_PASS([[native.cacheDirectory.path lowercaseString]
			  isEqualToString: [slashed.cacheDirectory.path lowercaseString]],
			 "slash and case variants name one cache namespace");
	MAD_PASS(native.cacheNamespaceHash == slashed.cacheNamespaceHash,
			 "slash and case variants hash to one namespace");
	MADDocumentStore *other = [MADDocumentStore storeForDocumentURL:
		[NSURL fileURLWithPath: @"C:/reports/Other.mad"]];
	MAD_PASS(native.cacheNamespaceHash != other.cacheNamespaceHash,
			 "a different document keeps a different namespace");
#endif
}


/// SQLite's -journal/-wal/-shm companions belong to the generation token they
/// share a name with: an interrupted staged write leaves them behind and the
/// prune must remove them with an unreferenced generation while keeping a
/// protected generation's files and unrelated names.
static void testGenerationPruneRemovesOrphanedSqliteSidecars(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSString *directoryPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-sidecar-prune-%@", NSUUID.UUID.UUIDString]];
	NSURL *directory = [NSURL fileURLWithPath: directoryPath isDirectory: YES];
	MAD_NEED([fileManager createDirectoryAtURL: directory withIntermediateDirectories: YES attributes: nil error: NULL],
			 @"the sidecar prune fixture directory was created");
	if (![fileManager fileExistsAtPath: directoryPath]) return;
	NSString *oldID = NSUUID.UUID.UUIDString;
	NSString *keepID = NSUUID.UUID.UUIDString;
	NSArray<NSString *> *suffixes = @[@".maddb-journal", @".maddb-wal", @".maddb-shm"];
	for (NSString *suffix in suffixes) {
		[fileManager createFileAtPath: [directoryPath stringByAppendingPathComponent:
			[oldID stringByAppendingString: suffix]] contents: [NSData data] attributes: nil];
		[fileManager createFileAtPath: [directoryPath stringByAppendingPathComponent:
			[keepID stringByAppendingString: suffix]] contents: [NSData data] attributes: nil];
	}
	[fileManager createFileAtPath: [directoryPath stringByAppendingPathComponent: @"foreign-notes.maddb-journal"]
						 contents: [NSData data] attributes: nil];
	[fileManager createFileAtPath: [directoryPath stringByAppendingPathComponent: [keepID stringByAppendingPathExtension: @"maddb"]]
						 contents: [NSData data] attributes: nil];
	NSSet<NSString *> *protectedIdentifiers = [NSSet setWithObject: keepID];
	// Publication markers no longer blanket-disable the shared prune; it
	// holds the publication lock and protects referenced tokens.
	NSString *guardPath = [directoryPath stringByAppendingPathComponent: @"generation.json"];
	[fileManager createFileAtPath: guardPath contents: [NSData data] attributes: nil];
	MADRefreshPruneSupersededGenerationFiles(directory, protectedIdentifiers);
	MAD_PASS(![fileManager fileExistsAtPath: [directoryPath stringByAppendingPathComponent:
		[oldID stringByAppendingString: @".maddb-journal"]]],
		"the shared prune runs under the publication lock despite marker files");
	[fileManager removeItemAtPath: guardPath error: NULL];
	MADRefreshPruneSupersededGenerationFiles(directory, protectedIdentifiers);
	for (NSString *suffix in suffixes) {
		MAD_PASS(![fileManager fileExistsAtPath: [directoryPath stringByAppendingPathComponent:
			[oldID stringByAppendingString: suffix]]],
			"an unreferenced generation's %s companion is pruned", suffix.UTF8String);
		MAD_PASS([fileManager fileExistsAtPath: [directoryPath stringByAppendingPathComponent:
			[keepID stringByAppendingString: suffix]]],
			"a protected generation's %s companion is kept", suffix.UTF8String);
	}
	MAD_PASS([fileManager fileExistsAtPath: [directoryPath stringByAppendingPathComponent: @"foreign-notes.maddb-journal"]],
			 "a foreign journal is not pruned");
	[fileManager removeItemAtURL: directory error: NULL];
}

#if defined(_WIN32)
static NSString *MADTestWindowsShortPath(NSString *path) {
	const char *utf8 = path.UTF8String;
	if (utf8 == NULL) return nil;
	int needed = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (needed <= 0) return nil;
	wchar_t *wide = calloc((size_t)needed, sizeof(wchar_t));
	if (wide == NULL) return nil;
	MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, needed);
	wchar_t shortBuffer[32768];
	DWORD length = GetShortPathNameW(wide, shortBuffer, 32768);
	free(wide);
	if (length == 0 || length >= 32768) return nil;
	return [[NSString alloc] initWithCharacters: shortBuffer length: length];
}
#endif

/// One existing document reached through its long path and its 8.3 short path
/// must name one cache namespace and one publication.
static void testCacheNamespaceResolvesShortWindowsPaths(void) {
#if !defined(_WIN32)
	MAD_SKIP(YES, @"Windows path identity");
	return;
#else
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"MAD Path Identity Test %@", NSUUID.UUID.UUIDString]];
	MAD_NEED([fileManager createDirectoryAtPath: root withIntermediateDirectories: YES attributes: nil error: NULL],
			 @"the short path fixture directory was created");
	NSString *documentPath = [root stringByAppendingPathComponent: @"Long Document Name.mad"];
	MAD_NEED([fileManager createFileAtPath: documentPath contents: [NSData data] attributes: nil],
			 @"the short path fixture document was created");
	NSString *shortPath = MADTestWindowsShortPath(documentPath);
	if (shortPath.length == 0 || [shortPath caseInsensitiveCompare: documentPath] == NSOrderedSame) {
		[fileManager removeItemAtPath: root error: NULL];
		MAD_SKIP(YES, @"8.3 short path names are unavailable on this volume");
	}
	MADDocumentStore *longStore = [MADDocumentStore storeForDocumentURL: [NSURL fileURLWithPath: documentPath]];
	MADDocumentStore *shortStore = [MADDocumentStore storeForDocumentURL: [NSURL fileURLWithPath: shortPath]];
	MAD_PASS(longStore.cacheNamespaceHash == shortStore.cacheNamespaceHash,
			 "long and 8.3 short paths hash to one cache namespace");
	MAD_PASS([[longStore.cacheDirectory.path lowercaseString] isEqualToString: [shortStore.cacheDirectory.path lowercaseString]],
			 "long and 8.3 short paths name one cache directory");
	[fileManager removeItemAtPath: root error: NULL];
#endif
}

MAD_TEST_MAIN("MADHeadlessDocumentTests",
	MAD_TEST(testOpeningReadsTheDefinition),
	MAD_TEST(testTheQueryCompilesToSQL),
	MAD_TEST(testTheDataSourceResolvesWithoutCredentials),
	MAD_TEST(testMainQueryUsesTheUpdatedDatabaseDialect),
	MAD_TEST(testTheRefreshChainFillsTheRowCache),
	MAD_TEST(testMoneyIsFormattedFromTheDocumentNotTheMachine),
	MAD_TEST(testDecimalFormattingPreservesExactValue),
	MAD_TEST(testCacheNamespaceNormalizesWindowsPathSpellings),
	MAD_TEST(testGenerationPruneRemovesOrphanedSqliteSidecars),
	MAD_TEST(testCacheNamespaceResolvesShortWindowsPaths));
