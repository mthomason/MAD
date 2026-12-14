//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADArchiveManagerTests.m
//  Linux/Tests
//
//  The `.mad` container on Linux (docs/project/MAD_FORMAT.md §2, §7): the reader the CLI's verbs
//  run on, and the writer, which works here since 2026-10-16 -- -write_archive: walks
//  the directory with -subpathsAtPath: rather than the URL enumerator GNUstep strips
//  the containing directory from (docs/project/registers/BUGS.md -- "the same .mad on both platforms").
//
//  The writer is pinned three ways: the round trip (unpack, repack, unpack again, and
//  every member's bytes are unchanged -- docs/developers/cli.md §6.1), the ordinary mode's
//  characterisation (two writes of a changed directory differ, because the metadata
//  is the filesystem's), and the reproducible mode (two writes are equal, and equal
//  to the Mac's bytes for the same document -- the user's byte-identity requirement).
//

#import "MADTestSupport.h"

#import <MAD/MADArchiveManager.h>
#import <MAD/MADConstants.h>
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADStore.h>

#if defined(_WIN32)
#import <dispatch/dispatch.h>
#endif

extern int mad_extract(const char *source, const char *dest, const char *filename);

static NSString *MADArchiveFixturePath(void) {
	// __FILE__ is absolute; the fixture is CLI/Fixtures/London.portable.mad.  The
	// Linux tests live at Linux/Tests (two levels under the root); the Windows
	// copies live at Windows/Engine/Tests (three levels under it).
	NSString *directory = [@(__FILE__) stringByDeletingLastPathComponent];
	NSString *repositoryRoot = directory;
#if defined(_WIN32)
	repositoryRoot = [repositoryRoot stringByDeletingLastPathComponent]; // Engine
#endif
	repositoryRoot = [repositoryRoot stringByDeletingLastPathComponent]; // Linux / Windows
	repositoryRoot = [repositoryRoot stringByDeletingLastPathComponent]; // the root
	return [[repositoryRoot stringByAppendingPathComponent: @"CLI/Fixtures"]
			stringByAppendingPathComponent: @"London.portable.mad"];
}

static NSURL *MADArchiveTemporaryDirectory(void) {
	return [NSURL fileURLWithPath: NSTemporaryDirectory() isDirectory: YES];
}

static NSURL *MADArchiveTemporaryURL(NSString *name) {
	NSURL *directory = [MADArchiveTemporaryDirectory() URLByAppendingPathComponent: [NSUUID UUID].UUIDString];
	[[NSFileManager defaultManager] createDirectoryAtURL: directory
							 withIntermediateDirectories: YES
											  attributes: nil
												   error: NULL];
	return [directory URLByAppendingPathComponent: name];
}

/// Unpacks the fixture into a fresh directory and answers it, or nil.
static NSURL *MADArchiveUnpackedFixture(void) {
	NSURL *destination = MADArchiveTemporaryURL(@"unpacked");
	MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL: destination
																	   archiveURL: [NSURL fileURLWithPath: MADArchiveFixturePath()]];
	if (![reader unarchive]) return nil;
	return destination;
}

/// Every file under `directory`, by relative path, with its bytes.
static NSDictionary <NSString *, NSData *> *MADArchiveMembersAtURL(NSURL *directory) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSMutableDictionary <NSString *, NSData *> *members = [NSMutableDictionary dictionary];
	for (NSString *relativePath in [fileManager subpathsAtPath: directory.path]) {
		NSString *absolute = [directory.path stringByAppendingPathComponent: relativePath];
		BOOL isDirectory = NO;
		[fileManager fileExistsAtPath: absolute isDirectory: &isDirectory];
		if (isDirectory) continue;
		NSData *contents = [NSData dataWithContentsOfFile: absolute];
		if (contents != nil) members[relativePath] = contents;
	}
	return members;
}

/// FNV-1a, 64 bit: the whole file's bytes in one number, so a byte that differs
/// between GNUstep and Apple -- a header field, a tar field, a compression choice --
/// fails here rather than going unnoticed.  The constant is the Mac's `mad write
/// --reproducible` output for the same document (Linux/README.md).
static uint64_t MADArchiveChecksum(NSData *data) {
	uint64_t hash = 14695981039346656037ULL;
	const uint8_t *bytes = data.bytes;
	for (NSUInteger index = 0; index < data.length; index++) {
		hash ^= (uint64_t)bytes[index];
		hash *= 1099511628211ULL;
	}
	return hash;
}

#pragma mark - Reading

static void testUnarchiveReadsAContainer(void) {
	MAD_NEED([[NSFileManager defaultManager] fileExistsAtPath: MADArchiveFixturePath()],
			 @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	if (![[NSFileManager defaultManager] fileExistsAtPath: MADArchiveFixturePath()]) return;

	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *destination = MADArchiveTemporaryURL(@"unpacked");

	MADArchiveManager *reader = [[MADArchiveManager alloc]
								 initWithFileWrapperURL: destination
											 archiveURL: [NSURL fileURLWithPath: MADArchiveFixturePath()]];
	MAD_PASS([reader unarchive], "the v1 container unpacks");

	// The members a portable document has, by docs/project/MAD_FORMAT.md §7.3.
	MAD_PASS([fileManager fileExistsAtPath: [destination URLByAppendingPathComponent: @"meta.plist"].path],
			 "meta.plist is a member");
	MAD_PASS([fileManager fileExistsAtPath:
			  [destination URLByAppendingPathComponent: @"StoreContent/store.sqlite"].path],
			 "the portable store is a member");

	// And the store is a readable SQLite database, which is what every verb needs.
	NSData *store = [NSData dataWithContentsOfURL:
					 [destination URLByAppendingPathComponent: @"StoreContent/store.sqlite"]];
	MAD_PASS(store.length > 100, "the store has bytes");
	if (store.length >= 16) {
		MAD_PASS(memcmp(store.bytes, "SQLite format 3\0", 16) == 0, "the store is a SQLite database");
	}

	[fileManager removeItemAtURL: destination error: NULL];
}

#pragma mark - Writing

/// docs/developers/cli.md §6.1's container fidelity: unpack, repack, unpack again, and the member
/// list and every member's bytes are unchanged.
static void testArchiveRoundTripIsByteIdentical(void) {
	MAD_NEED([[NSFileManager defaultManager] fileExistsAtPath: MADArchiveFixturePath()],
			 @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	if (![[NSFileManager defaultManager] fileExistsAtPath: MADArchiveFixturePath()]) return;

	NSURL *guts = MADArchiveUnpackedFixture();
	MAD_NEED(guts != nil, @"the fixture did not unpack");
	if (guts == nil) return;

	NSURL *repacked = MADArchiveTemporaryURL(@"repacked.mad");
	MADArchiveManager *writer = [[MADArchiveManager alloc] initWithFileWrapperURL: guts
																	   archiveURL: repacked];
	MAD_PASS([writer archive: YES], "the writer finishes on this platform");

	NSData *written = [NSData dataWithContentsOfURL: repacked];
	MAD_PASS(written.length > MADFileFormatHeaderLength, "the document has bytes");
	MAD_PASS(written.length >= 8 && memcmp(written.bytes, MADFileFormatMagic, 8) == 0,
			 "the v1 magic is the first thing in it");

	// Unpack what was written and compare it with what was written from.
	NSURL *roundTripped = MADArchiveTemporaryURL(@"round-tripped");
	MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL: roundTripped
																	   archiveURL: repacked];
	MAD_PASS([reader unarchive], "the document it wrote unpacks");

	NSDictionary <NSString *, NSData *> *before = MADArchiveMembersAtURL(guts);
	NSDictionary <NSString *, NSData *> *after = MADArchiveMembersAtURL(roundTripped);
	MAD_PASS([[NSSet setWithArray: after.allKeys] isEqualToSet: [NSSet setWithArray: before.allKeys]],
			 "the same members, by path");
	MAD_PASS(after.count == 2, "the portable fixture's two files (the two directories are members too)");
	for (NSString *relativePath in before) {
		MAD_PASS_EQUAL(after[relativePath], before[relativePath],
					   "the member's bytes are unchanged: %s", [relativePath UTF8String]);
	}

	NSFileManager *fileManager = [NSFileManager defaultManager];
	[fileManager removeItemAtURL: guts error: NULL];
	[fileManager removeItemAtURL: roundTripped error: NULL];
}

/// The ordinary mode is the characterisation the Apple suite pins too: the archive
/// carries the members' own modification times, so a changed directory is changed
/// bytes.  That is what the reproducible mode exists to avoid.
static void testTheOrdinaryWriterKeepsTheRealMetadata(void) {
	MAD_NEED([[NSFileManager defaultManager] fileExistsAtPath: MADArchiveFixturePath()],
			 @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	if (![[NSFileManager defaultManager] fileExistsAtPath: MADArchiveFixturePath()]) return;

	NSURL *guts = MADArchiveUnpackedFixture();
	MAD_NEED(guts != nil, @"the fixture did not unpack");
	if (guts == nil) return;

	NSURL *first = MADArchiveTemporaryURL(@"first.mad");
	NSURL *second = MADArchiveTemporaryURL(@"second.mad");
	MADArchiveManager *writer = [[MADArchiveManager alloc] initWithFileWrapperURL: guts archiveURL: first];
	MAD_PASS([writer archive: YES], "the first write finishes");

	// Age one member: an ordinary archive records what the filesystem says.
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSString *member = [guts.path stringByAppendingPathComponent: @"meta.plist"];
	[fileManager setAttributes: @{ NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970: 1000000000] }
				  ofItemAtPath: member error: NULL];

	writer = [[MADArchiveManager alloc] initWithFileWrapperURL: guts archiveURL: second];
	MAD_PASS([writer archive: YES], "the second write finishes");

	NSData *firstBytes = [NSData dataWithContentsOfURL: first];
	NSData *secondBytes = [NSData dataWithContentsOfURL: second];
	MAD_PASS(firstBytes.length != secondBytes.length || ![firstBytes isEqualToData: secondBytes],
			 "an ordinary write records the members' own times, so the bytes changed");

	[fileManager removeItemAtURL: guts error: NULL];
}

/// The user's requirement, as a test: the same document written twice, and written on
/// the other platform, is the same file.
static void testTheReproducibleWriterIsByteIdentical(void) {
	MAD_NEED([[NSFileManager defaultManager] fileExistsAtPath: MADArchiveFixturePath()],
			 @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	if (![[NSFileManager defaultManager] fileExistsAtPath: MADArchiveFixturePath()]) return;

	NSURL *guts = MADArchiveUnpackedFixture();
	MAD_NEED(guts != nil, @"the fixture did not unpack");
	if (guts == nil) return;

	// The Mac's `mad write` opens the document before it archives, and opening
	// migrates the store to the current version (docs/developers/sql-entry.md §8.2) -- so the
	// bytes the pin names are the opened store's.  Open and close here for the
	// same reason; the fixture itself is a version-1 store and stays one.
	MADStore *store = [MADStore storeWithURL: [guts URLByAppendingPathComponent: @"StoreContent/store.sqlite"]];
	NSError *openError = nil;
	MAD_PASS([store openWithError: &openError], "the fixture's store opens: %s",
			 openError != nil ? [[openError description] UTF8String] : "no error");
	[store close];

	// Age a member: a reproducible archive must not care.
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSString *member = [guts.path stringByAppendingPathComponent: @"meta.plist"];
	[fileManager setAttributes: @{ NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970: 1000000000] }
				  ofItemAtPath: member error: NULL];

	NSURL *first = MADArchiveTemporaryURL(@"first.mad");
	NSURL *second = MADArchiveTemporaryURL(@"second.mad");
	// checkpointed as a document's write sets it, so this is the same file the
	// document-level test -- and the Mac -- produces.
	MADArchiveManager *writer = [[MADArchiveManager alloc] initWithFileWrapperURL: guts archiveURL: first];
	writer.checkpointed = YES;
	writer.reproducible = YES;
	MAD_PASS([writer archive: YES], "the first reproducible write finishes");

	writer = [[MADArchiveManager alloc] initWithFileWrapperURL: guts archiveURL: second];
	writer.checkpointed = YES;
	writer.reproducible = YES;
	MAD_PASS([writer archive: YES], "the second finishes");

	NSData *firstBytes = [NSData dataWithContentsOfURL: first];
	NSData *secondBytes = [NSData dataWithContentsOfURL: second];
	MAD_PASS([firstBytes isEqualToData: secondBytes], "two reproducible writes of one directory are one file");
	MAD_PASS_EQUAL(@(MADArchiveChecksum(firstBytes)), @(0x7A7978D6C388EE44ULL),
				   "and they are the bytes the Mac writes for the same document (Linux/README.md)");

	[fileManager removeItemAtURL: guts error: NULL];
}

/// `mad write`'s path: a headless document writes a copy of what it read, and the
/// document it read is not touched.
static void testTheHeadlessDocumentWritesACopy(void) {
	MAD_NEED([[NSFileManager defaultManager] fileExistsAtPath: MADArchiveFixturePath()],
			 @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	if (![[NSFileManager defaultManager] fileExistsAtPath: MADArchiveFixturePath()]) return;

	NSData *sourceBefore = [NSData dataWithContentsOfFile: MADArchiveFixturePath()];

	NSError *error = nil;
	MADHeadlessDocument *document =
		[MADHeadlessDocument documentWithContentsOfURL: [NSURL fileURLWithPath: MADArchiveFixturePath()]
												 error: &error];
	MAD_NEED(document != nil, @"could not open the London fixture");
	if (document == nil) return;

	NSURL *copy = MADArchiveTemporaryURL(@"copy.mad");
	MAD_PASS([document writeToURL: copy reproducible: YES error: &error],
			 "the document writes: %s", error != nil ? [[error description] UTF8String] : "no error");

	NSData *written = [NSData dataWithContentsOfURL: copy];
	MAD_PASS(written.length > 0, "the copy has bytes");
	MAD_PASS_EQUAL(@(MADArchiveChecksum(written)), @(0x7A7978D6C388EE44ULL),
				   "the copy is the same file the Mac writes for this document");

	NSData *sourceAfter = [NSData dataWithContentsOfFile: MADArchiveFixturePath()];
	MAD_PASS_EQUAL(sourceAfter, sourceBefore, "the document that was read is unchanged");

	[[NSFileManager defaultManager] removeItemAtURL: copy error: NULL];
}

static NSURL *MADArchiveGutsWithFile(NSString *name) {
	NSURL *guts = MADArchiveTemporaryURL(@"guts");
	[[NSFileManager defaultManager] createDirectoryAtURL: guts withIntermediateDirectories: YES attributes: nil error: NULL];
	[[@"guts" dataUsingEncoding:NSUTF8StringEncoding] writeToURL: [guts URLByAppendingPathComponent: name] atomically: YES];
	return guts;
}

static uint16_t MADArchiveHeaderMinor(NSURL *archive) {
	NSData *data = [NSData dataWithContentsOfFile: archive.path];
	if (data.length < 16) return 0;
	const uint8_t *bytes = data.bytes;
	return (uint16_t)(bytes[10] | (bytes[11] << 8));
}

/// A composed document is written as container 1.1 with a requirements record;
/// an ordinary one is 1.0 without.  Reading a composed archive back checks the
/// record and succeeds.
static void testComposedArchiveIsContainer11WithARequirementsRecord(void) {
	NSURL *guts = MADArchiveGutsWithFile(@"meta.plist");
	NSURL *composedArchive = MADArchiveTemporaryURL(@"composed.mad");

	MADArchiveManager *composed = [[MADArchiveManager alloc] initWithFileWrapperURL: guts archiveURL: composedArchive];
	composed.composed = YES;
	MAD_PASS([composed archive: YES], "the composed archive writes");
	MAD_PASS(MADArchiveHeaderMinor(composedArchive) == 1, "the composed header is 1.1");
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath: [guts URLByAppendingPathComponent: @"requirements.plist"].path],
			 "the requirements record is written into the guts");

	NSURL *ordinaryArchive = MADArchiveTemporaryURL(@"ordinary.mad");
	MADArchiveManager *ordinary = [[MADArchiveManager alloc] initWithFileWrapperURL: guts archiveURL: ordinaryArchive];
	ordinary.composed = NO;
	MAD_PASS([ordinary archive: YES], "the ordinary archive writes");
	MAD_PASS(MADArchiveHeaderMinor(ordinaryArchive) == 0, "the ordinary header is 1.0");

	NSURL *destination = MADArchiveTemporaryURL(@"reopened");
	MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL: destination archiveURL: composedArchive];
	NSError *error = nil;
	MAD_PASS([reader unarchiveWithError: &error], "the composed archive reads back: %s", [[error description] UTF8String]);
}

/// A 1.1 archive whose requirements record is missing, malformed, or declares an
/// unknown capability is refused with an actionable error.
static void testComposedArchiveRequirementsAreChecked(void) {
	{
		NSURL *guts = MADArchiveGutsWithFile(@"meta.plist");
		MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL: guts archiveURL: MADArchiveTemporaryURL(@"x.mad")];
		NSError *error = nil;
		MAD_PASS(![reader checkRequirementsWithError: &error], "a missing requirements record is refused");
		MAD_PASS(error != nil, "the missing-record refusal carries an error");
	}
	{
		NSURL *guts = MADArchiveGutsWithFile(@"meta.plist");
		NSDictionary *record = @{ @"format": @1, @"requiredCapabilities": @[ @"no-such-capability" ] };
		[record writeToURL: [guts URLByAppendingPathComponent: @"requirements.plist"] atomically: YES];
		MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL: guts archiveURL: MADArchiveTemporaryURL(@"x.mad")];
		NSError *error = nil;
		MAD_PASS(![reader checkRequirementsWithError: &error], "an unknown required capability is refused");
		MAD_PASS(error != nil, "the unknown-capability refusal carries an error");
	}
	{
		NSURL *guts = MADArchiveGutsWithFile(@"meta.plist");
		NSDictionary *record = @{ @"format": @1, @"requiredCapabilities": @[ MADDocumentCapabilityQueryComposition ] };
		[record writeToURL: [guts URLByAppendingPathComponent: @"requirements.plist"] atomically: YES];
		MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL: guts archiveURL: MADArchiveTemporaryURL(@"x.mad")];
		NSError *error = nil;
		MAD_PASS([reader checkRequirementsWithError: &error], "a supported capability passes: %s", [[error description] UTF8String]);
	}
}

/// The document, its destination directory and its extraction directory all carry
/// spaces and non-ASCII text: the archive reader and libarchive's disk writer must
/// both use paths Windows can actually open.
static void testUnicodeArchiveAndExtractionPaths(void) {
#if !defined(_WIN32)
	MAD_SKIP(YES, @"Windows Unicode archive paths");
	return;
#else
	NSData *fixture = [NSData dataWithContentsOfFile: MADArchiveFixturePath()];
	MAD_NEED(fixture.length > 0, @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	if (fixture.length == 0) return;
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *root = [[NSURL fileURLWithPath: NSTemporaryDirectory() isDirectory: YES]
		URLByAppendingPathComponent: [NSString stringWithFormat: @"mad archive ü 日本 %@", [[NSUUID UUID] UUIDString]]
						isDirectory: YES];
	[manager createDirectoryAtURL: root withIntermediateDirectories: YES attributes: nil error: NULL];
	NSURL *archive = [root URLByAppendingPathComponent: @"CASE Source ü 日本.MAD"];
	NSURL *extraction = [root URLByAppendingPathComponent: @"extract ü 日本" isDirectory: YES];
	MAD_PASS([fixture writeToURL: archive atomically: YES], "the archive is written at a Unicode path");
	MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL: extraction archiveURL: archive];
	NSError *error = nil;
	MAD_PASS([reader unarchiveWithError: &error], "a Unicode archive extracts to a Unicode directory: %s",
			 error ? [[error description] UTF8String] : "none");
	MAD_PASS([manager fileExistsAtPath:
			  [extraction URLByAppendingPathComponent: @"StoreContent/store.sqlite"].path],
			 "the portable store landed in the Unicode extraction directory");

	// Saving walks a Unicode filewrapper and writes a Unicode archive path; neither
	// may go through the narrow stat/open calls.
	NSURL *guts = [root URLByAppendingPathComponent: @"guts ü 日本" isDirectory: YES];
	MAD_PASS([manager createDirectoryAtURL: guts withIntermediateDirectories: YES attributes: nil error: NULL],
			 "a Unicode filewrapper is created");
	MAD_PASS([[@"payload" dataUsingEncoding: NSUTF8StringEncoding]
			  writeToURL: [guts URLByAppendingPathComponent: @"meta.plist"] atomically: YES],
			 "a member is written into the Unicode filewrapper");
	NSURL *roundTrip = [root URLByAppendingPathComponent: @"RoundTrip ü 日本.MAD"];
	MADArchiveManager *writer = [[MADArchiveManager alloc] initWithFileWrapperURL: guts archiveURL: roundTrip];
	MAD_PASS([writer archive: YES], "a Unicode filewrapper writes an archive at a Unicode path");
	NSURL *roundTripExtraction = [root URLByAppendingPathComponent: @"roundtrip extract ü 日本" isDirectory: YES];
	MADArchiveManager *roundTripReader = [[MADArchiveManager alloc] initWithFileWrapperURL: roundTripExtraction archiveURL: roundTrip];
	NSError *readError = nil;
	MAD_PASS([roundTripReader unarchiveWithError: &readError],
			 "the Unicode-written archive reads back: %s", readError ? [[readError description] UTF8String] : "none");
	NSString *payload = [NSString stringWithContentsOfURL:
		[roundTripExtraction URLByAppendingPathComponent: @"meta.plist"] encoding: NSUTF8StringEncoding error: NULL];
	MAD_PASS([payload isEqualToString: @"payload"], "the Unicode member bytes survive the round trip");
	[manager removeItemAtURL: root error: NULL];
#endif
}

/// Extraction never changes the process working directory: independent extractions
/// run while a relative reader/writer continuously uses the current directory.  The
/// old Windows implementation changed the shared directory with _wchdir, so this
/// reader would either fail or observe a different directory.
static void testWindowsExtractionDoesNotChangeTheWorkingDirectory(void) {
#if !defined(_WIN32)
	MAD_SKIP(YES, @"Windows working-directory extraction");
	return;
#else
	NSData *fixture = [NSData dataWithContentsOfFile: MADArchiveFixturePath()];
	MAD_NEED(fixture.length > 0, @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	if (fixture.length == 0) return;
	NSFileManager *manager = [NSFileManager defaultManager];
	NSString *originalDirectory = manager.currentDirectoryPath;
	NSURL *root = [[NSURL fileURLWithPath: NSTemporaryDirectory() isDirectory: YES]
		URLByAppendingPathComponent: [NSString stringWithFormat: @"mad cwd ü 日本 %@", [[NSUUID UUID] UUIDString]]
						isDirectory: YES];
	[manager createDirectoryAtURL: root withIntermediateDirectories: YES attributes: nil error: NULL];
	if (![manager changeCurrentDirectoryPath: root.path]) {
		MAD_PASS(NO, "the test can enter its temporary directory");
		[manager removeItemAtURL: root error: NULL];
		return;
	}

	__block BOOL activityFailed = NO;
	dispatch_semaphore_t start = dispatch_semaphore_create(0);
	dispatch_group_t group = dispatch_group_create();
	dispatch_group_async(group, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
		dispatch_semaphore_wait(start, DISPATCH_TIME_FOREVER);
		for (NSInteger iteration = 0; iteration < 1000 && !activityFailed; iteration++) {
			NSString *value = [NSString stringWithFormat: @"relative-%ld", (long)iteration];
			NSString *relative = @"relative-activity.txt";
			if (![value writeToFile: relative atomically: YES encoding: NSUTF8StringEncoding error: NULL] ||
				![manager.currentDirectoryPath isEqualToString: root.path]) {
				activityFailed = YES;
				break;
			}
			NSString *read = [NSString stringWithContentsOfFile: relative encoding: NSUTF8StringEncoding error: NULL];
			if (![read isEqualToString: value]) {
				activityFailed = YES;
				break;
			}
			[NSThread sleepForTimeInterval: 0.001];
		}
	});
	dispatch_semaphore_signal(start);

	BOOL extracted = YES;
	for (NSInteger iteration = 0; iteration < 8; iteration++) {
		NSURL *destination = [root URLByAppendingPathComponent:
			[NSString stringWithFormat: @"extract %ld ü 日本", (long)iteration] isDirectory: YES];
		MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL: destination
																		   archiveURL: [NSURL fileURLWithPath: MADArchiveFixturePath()]];
		if (![reader unarchive]) extracted = NO;
		[reader release];
		if (![manager.currentDirectoryPath isEqualToString: root.path]) extracted = NO;
	}
	dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
	BOOL sameDirectory = [manager.currentDirectoryPath isEqualToString: root.path];
	MAD_PASS(extracted, "independent Unicode extractions all succeed");
	MAD_PASS(!activityFailed, "relative filesystem activity keeps its directory throughout extraction");
	MAD_PASS(sameDirectory, "extraction leaves the process working directory unchanged");

	[manager changeCurrentDirectoryPath: originalDirectory];
	[manager removeItemAtURL: root error: NULL];
#endif
}

/// Relative source and destination paths are resolved without entering either one,
/// and a failed extraction removes only what it created rather than reporting
/// partial output as success.
static void testWindowsExtractionRelativePathsAndFailureCleanup(void) {
#if !defined(_WIN32)
	MAD_SKIP(YES, @"Windows relative extraction paths");
	return;
#else
	NSData *fixture = [NSData dataWithContentsOfFile: MADArchiveFixturePath()];
	MAD_NEED(fixture.length > MADFileFormatHeaderLength, @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	if (fixture.length <= MADFileFormatHeaderLength) return;
	NSFileManager *manager = [NSFileManager defaultManager];
	NSString *originalDirectory = manager.currentDirectoryPath;
	NSURL *root = [[NSURL fileURLWithPath: NSTemporaryDirectory() isDirectory: YES]
		URLByAppendingPathComponent: [NSString stringWithFormat: @"mad relative ü 日本 %@", [[NSUUID UUID] UUIDString]]
						isDirectory: YES];
	[manager createDirectoryAtURL: root withIntermediateDirectories: YES attributes: nil error: NULL];
	[manager changeCurrentDirectoryPath: root.path];

	NSData *body = [fixture subdataWithRange: NSMakeRange(MADFileFormatHeaderLength,
														 fixture.length - MADFileFormatHeaderLength)];
	NSString *relativeArchive = @"relative body ü 日本.tar.bz2";
	MAD_PASS([body writeToFile: relativeArchive atomically: YES],
			 "the extraction body is written at a relative Unicode path");
	NSString *relativeDestination = @"relative destination ü 日本";
	int result = mad_extract([relativeArchive UTF8String], [relativeDestination UTF8String],
							 "root ü 日本");
	MAD_PASS(result == 0, "relative source and destination paths extract");
	MAD_PASS([manager fileExistsAtPath:
			  [relativeDestination stringByAppendingPathComponent: @"root ü 日本/StoreContent/store.sqlite"]],
			 "the relative extraction wrote the portable store");
	MAD_PASS([manager.currentDirectoryPath isEqualToString: root.path],
			 "relative extraction still leaves the working directory unchanged");

	NSString *existingDestination = @"existing destination ü 日本";
	NSString *existingRoot = [existingDestination stringByAppendingPathComponent: @"root ü 日本"];
	[manager createDirectoryAtPath: existingRoot withIntermediateDirectories: YES attributes: nil error: NULL];
	NSString *sentinel = [existingRoot stringByAppendingPathComponent: @"sentinel.txt"];
	MAD_PASS([@"keep" writeToFile: sentinel atomically: YES encoding: NSUTF8StringEncoding error: NULL],
			 "a pre-existing destination has content to preserve");
	NSData *truncated = [body subdataWithRange: NSMakeRange(0, MIN((NSUInteger)2048, body.length))];
	NSString *brokenRelative = @"broken body ü 日本.tar.bz2";
	[truncated writeToFile: brokenRelative atomically: YES];
	int broken = mad_extract([brokenRelative UTF8String], [existingDestination UTF8String], "root ü 日本");
	MAD_PASS(broken != 0, "a truncated archive reports extraction failure");
	MAD_PASS([manager fileExistsAtPath: sentinel],
			 "a failed extraction preserves pre-existing destination content");
	MAD_PASS(![manager fileExistsAtPath:
			   [existingRoot stringByAppendingPathComponent: @"StoreContent/store.sqlite"]],
			 "a failed extraction leaves no partial store");

	[manager changeCurrentDirectoryPath: originalDirectory];
	[manager removeItemAtURL: root error: NULL];
#endif
}

MAD_TEST_MAIN("MADArchiveManagerTests",
	MAD_TEST(testUnarchiveReadsAContainer),
	MAD_TEST(testArchiveRoundTripIsByteIdentical),
	MAD_TEST(testTheOrdinaryWriterKeepsTheRealMetadata),
	MAD_TEST(testTheReproducibleWriterIsByteIdentical),
	MAD_TEST(testTheHeadlessDocumentWritesACopy),
	MAD_TEST(testComposedArchiveIsContainer11WithARequirementsRecord),
	MAD_TEST(testComposedArchiveRequirementsAreChecked),
	MAD_TEST(testUnicodeArchiveAndExtractionPaths),
	MAD_TEST(testWindowsExtractionDoesNotChangeTheWorkingDirectory),
	MAD_TEST(testWindowsExtractionRelativePathsAndFailureCleanup));
