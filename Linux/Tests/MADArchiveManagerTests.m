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

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#import <MAD/MADArchiveManager.h>
#import <MAD/MADConstants.h>
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADStore.h>

static NSString *MADArchiveFixturePath(void) {
	NSString *testFile = [@(__FILE__) stringByDeletingLastPathComponent];
	NSString *linuxDirectory = [testFile stringByDeletingLastPathComponent];
	NSString *repositoryRoot = [linuxDirectory stringByDeletingLastPathComponent];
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

	// Reading the composed archive back checks the record and succeeds.
	NSURL *destination = MADArchiveTemporaryURL(@"reopened");
	MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL: destination archiveURL: composedArchive];
	NSError *error = nil;
	MAD_PASS([reader unarchiveWithError: &error], "the composed archive reads back: %s", [[error description] UTF8String]);
}

/// Field-image and canonical-barcode capabilities are independent: each lists only
/// its own name, either alone is accepted by this build, both list both, and
/// neither stays an ordinary 1.0 container.
static void testElementCapabilitiesAreIndependent(void) {
	NSURL *guts = MADArchiveGutsWithFile(@"meta.plist");
	struct { BOOL fieldImage; BOOL canonical; uint16_t minor; NSArray *expected; } cases[] = {
		{ YES, NO, 1, @[ @"field-image-png" ] },
		{ NO, YES, 1, @[ @"barcode-canonical-payload" ] },
		{ YES, YES, 1, @[ @"field-image-png", @"barcode-canonical-payload" ] },
		{ NO, NO, 0, @[] },
	};
	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
		NSURL *archive = MADArchiveTemporaryURL([NSString stringWithFormat: @"caps-%zu.mad", i]);
		MADArchiveManager *writer = [[MADArchiveManager alloc] initWithFileWrapperURL: guts archiveURL: archive];
		writer.fieldImage = cases[i].fieldImage;
		writer.canonicalBarcode = cases[i].canonical;
		MAD_PASS([writer archive: YES], "element capability archive %zu writes", i);
		MAD_PASS(MADArchiveHeaderMinor(archive) == cases[i].minor, "archive %zu minor version", i);
		NSString *requirements = [guts URLByAppendingPathComponent: @"requirements.plist"].path;
		if (cases[i].expected.count == 0) {
			MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath: requirements],
					 "archive %zu writes no requirements record", i);
		} else {
			NSDictionary *record = [NSDictionary dictionaryWithContentsOfFile: requirements];
			MAD_PASS_EQUAL(record[@"requiredCapabilities"], cases[i].expected,
						   "archive %zu lists exactly its independent capabilities", i);
			NSURL *destination = MADArchiveTemporaryURL([NSString stringWithFormat: @"caps-read-%zu", i]);
			MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL: destination archiveURL: archive];
			NSError *error = nil;
			MAD_PASS([reader unarchiveWithError: &error],
					 "archive %zu reads back in this build: %s", i, [[error description] UTF8String]);
		}
	}
}

/// A 1.1 archive whose requirements record is missing, malformed, or declares an
/// unknown capability is refused with an actionable error.
static void testComposedArchiveRequirementsAreChecked(void) {
	// Missing record.
	{
		NSURL *guts = MADArchiveGutsWithFile(@"meta.plist");
		MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL: guts archiveURL: MADArchiveTemporaryURL(@"x.mad")];
		NSError *error = nil;
		MAD_PASS(![reader checkRequirementsWithError: &error], "a missing requirements record is refused");
		MAD_PASS(error != nil, "the missing-record refusal carries an error");
	}

	// Unknown required capability.
	{
		NSURL *guts = MADArchiveGutsWithFile(@"meta.plist");
		NSDictionary *record = @{ @"format": @1, @"requiredCapabilities": @[ @"no-such-capability" ] };
		[record writeToURL: [guts URLByAppendingPathComponent: @"requirements.plist"] atomically: YES];
		MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL: guts archiveURL: MADArchiveTemporaryURL(@"x.mad")];
		NSError *error = nil;
		MAD_PASS(![reader checkRequirementsWithError: &error], "an unknown required capability is refused");
		MAD_PASS(error != nil, "the unknown-capability refusal carries an error");
	}

	// The supported capability passes.
	{
		NSURL *guts = MADArchiveGutsWithFile(@"meta.plist");
		NSDictionary *record = @{ @"format": @1, @"requiredCapabilities": @[ MADDocumentCapabilityQueryComposition ] };
		[record writeToURL: [guts URLByAppendingPathComponent: @"requirements.plist"] atomically: YES];
		MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL: guts archiveURL: MADArchiveTemporaryURL(@"x.mad")];
		NSError *error = nil;
		MAD_PASS([reader checkRequirementsWithError: &error], "a supported capability passes: %s", [[error description] UTF8String]);
	}
}

#pragma mark - Failure preservation and crafted archives

// The bzip2 compressor is part of the engine's linked libraries; declaring the
// one entry point here avoids depending on where the header is installed.
extern int BZ2_bzBuffToBuffCompress(char *dest, unsigned int *destLen, char *source,
									unsigned int sourceLen, int blockSize100k,
									int verbosity, int workFactor);
extern int mad_extract_root(const char *source, const char *root, long long headerOffset,
							char **outReason);

static NSData *MADTestTarHeader(NSString *name, char type, NSUInteger size, NSString *link) {
	uint8_t header[512];
	memset(header, 0, sizeof(header));
	const char *nameBytes = name.UTF8String ?: "";
	size_t nameLength = strlen(nameBytes);
	if (nameLength > 100) nameLength = 100;
	memcpy(header, nameBytes, nameLength);
	snprintf((char *)header + 100, 8, "%07o", 0644);
	snprintf((char *)header + 108, 8, "%07o", 0);
	snprintf((char *)header + 116, 8, "%07o", 0);
	snprintf((char *)header + 124, 12, "%011llo", (unsigned long long)size);
	snprintf((char *)header + 136, 12, "%011llo", (unsigned long long)1700000000);
	memset(header + 148, ' ', 8);
	header[156] = (uint8_t)type;
	memcpy(header + 257, "ustar", 6);
	header[263] = '0';
	header[264] = '0';
	if (link.length > 0) {
		const char *linkBytes = link.UTF8String ?: "";
		size_t linkLength = strlen(linkBytes);
		if (linkLength > 100) linkLength = 100;
		memcpy(header + 157, linkBytes, linkLength);
	}
	unsigned int checksum = 0;
	for (size_t index = 0; index < sizeof(header); index++) checksum += header[index];
	char checksumText[8];
	snprintf(checksumText, sizeof(checksumText), "%06o", checksum & 0777777);
	memcpy(header + 148, checksumText, 6);
	header[154] = 0;
	header[155] = ' ';
	return [NSData dataWithBytes: header length: sizeof(header)];
}

static void MADTestTarAppendEntry(NSMutableData *tar, NSString *name, char type,
								  NSData *data, NSString *link) {
	NSUInteger size = data.length;
	[tar appendData: MADTestTarHeader(name, type, size, link)];
	if (size > 0) {
		[tar appendData: data];
		NSUInteger padding = (512 - (size % 512)) % 512;
		if (padding > 0) {
			uint8_t zeroes[512];
			memset(zeroes, 0, sizeof(zeroes));
			[tar appendBytes: zeroes length: padding];
		}
	}
}

static void MADTestTarAppendEntryWithMode(NSMutableData *tar, NSString *name, char type,
										  NSData *data, NSString *link, unsigned int mode) {
	NSMutableData *header = [MADTestTarHeader(name, type, data.length, link) mutableCopy];
	uint8_t *bytes = header.mutableBytes;
	snprintf((char *)bytes + 100, 8, "%07o", mode);
	memset(bytes + 148, ' ', 8);
	unsigned int checksum = 0;
	for (size_t index = 0; index < 512; index++) checksum += bytes[index];
	char checksumText[8];
	snprintf(checksumText, sizeof(checksumText), "%06o", checksum & 0777777);
	memcpy(bytes + 148, checksumText, 6);
	bytes[154] = 0;
	bytes[155] = ' ';
	[tar appendData: header];
	NSUInteger size = data.length;
	if (size > 0) {
		[tar appendData: data];
		NSUInteger padding = (512 - (size % 512)) % 512;
		if (padding > 0) {
			uint8_t zeroes[512];
			memset(zeroes, 0, sizeof(zeroes));
			[tar appendBytes: zeroes length: padding];
		}
	}
}

static NSData *MADTestTarFinish(NSMutableData *tar) {
	uint8_t zeroes[1024];
	memset(zeroes, 0, sizeof(zeroes));
	[tar appendBytes: zeroes length: sizeof(zeroes)];
	return tar;
}

static NSData *MADTestBzip2Compress(NSData *input) {
	if (input.length > 0x7ffffff0U) return nil;
	unsigned int capacity = (unsigned int)(input.length + input.length / 100 + 1024);
	char *buffer = malloc(capacity);
	if (buffer == NULL) return nil;
	unsigned int length = capacity;
	int status = BZ2_bzBuffToBuffCompress(buffer, &length, (char *)input.bytes,
										 (unsigned int)input.length, 9, 0, 30);
	if (status != 0) {
		free(buffer);
		return nil;
	}
	NSData *result = [NSData dataWithBytes: buffer length: length];
	free(buffer);
	return result;
}

static NSData *MADTestVersionedArchive(NSData *compressedBody, uint16_t minorVersion) {
	NSMutableData *archive = [NSMutableData data];
	uint8_t header[16];
	memset(header, 0, sizeof(header));
	memcpy(header, MADFileFormatMagic, 8);
	header[8] = (uint8_t)(MADFileFormatMajorVersion & 0xFF);
	header[9] = (uint8_t)((MADFileFormatMajorVersion >> 8) & 0xFF);
	header[10] = (uint8_t)(minorVersion & 0xFF);
	header[11] = (uint8_t)((minorVersion >> 8) & 0xFF);
	[archive appendBytes: header length: sizeof(header)];
	[archive appendData: compressedBody];
	return archive;
}

static NSData *MADTestData(NSString *text) {
	return [text dataUsingEncoding: NSUTF8StringEncoding];
}

static NSArray<NSString *> *MADTestLeftoverSiblings(NSString *directory) {
	NSMutableArray<NSString *> *leftovers = [NSMutableArray array];
	NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath: directory error: NULL];
	for (NSString *name in names) {
		if ([name hasPrefix: @".mex-"] || [name hasPrefix: @".mbk-"] ||
			[name hasPrefix: @".madb-"] || [name hasPrefix: @".mads-"] ||
			[name hasPrefix: @".mad-pdf-"]) {
			[leftovers addObject: name];
		}
	}
	return leftovers;
}

/// A duplicate member is refused before the destination is replaced, and the
/// previous usable document and any unrelated file survive byte-for-byte.
static void testDuplicateMemberPreservesExistingDestination(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *container = MADArchiveTemporaryURL(@"container");
	[fileManager createDirectoryAtURL: container withIntermediateDirectories: YES attributes: nil error: NULL];
	NSURL *destination = [container URLByAppendingPathComponent: @"guts" isDirectory: YES];
	[fileManager createDirectoryAtURL: destination withIntermediateDirectories: YES attributes: nil error: NULL];
	NSData *previous = MADTestData(@"last usable document bytes");
	NSString *previousPath = [destination URLByAppendingPathComponent: @"meta.plist"].path;
	[previous writeToFile: previousPath options: 0 error: NULL];
	NSData *unrelated = MADTestData(@"unrelated sentinel");
	NSString *unrelatedPath = [destination URLByAppendingPathComponent: @"unrelated.txt"].path;
	[unrelated writeToFile: unrelatedPath options: 0 error: NULL];

	NSMutableData *tar = [NSMutableData data];
	MADTestTarAppendEntry(tar, @"new.txt", '0', MADTestData(@"new"), nil);
	MADTestTarAppendEntry(tar, @"meta.plist", '0', MADTestData(@"first"), nil);
	MADTestTarAppendEntry(tar, @"meta.plist", '0', MADTestData(@"second"), nil);
	NSData *archive = MADTestVersionedArchive(MADTestBzip2Compress(MADTestTarFinish(tar)), 0);
	NSURL *archiveURL = [container URLByAppendingPathComponent: @"duplicate.mad"];
	MAD_PASS([archive writeToFile: archiveURL.path options: 0 error: NULL], "the crafted archive is written");

	MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL: destination archiveURL: archiveURL];
	NSError *error = nil;
	MAD_PASS(![reader unarchiveWithError: &error], "a duplicate member is refused");
	MAD_PASS(error != nil, "the refusal carries an error");
	MAD_PASS_EQUAL([NSData dataWithContentsOfFile: previousPath], previous,
				   "the previous document's bytes are intact");
	MAD_PASS_EQUAL([NSData dataWithContentsOfFile: unrelatedPath], unrelated,
				   "unrelated content is intact");
	MAD_PASS(![fileManager fileExistsAtPath: [destination URLByAppendingPathComponent: @"new.txt"].path],
			 "no partial new member reached the destination");
	MAD_PASS(MADTestLeftoverSiblings(container.path).count == 0,
			 "no staging or backup directory is left behind");

	// A headerless (v0) archive with a file colliding with an existing nonempty
	// directory is refused and the existing directory tree stays untouched.
	NSURL *root = [container URLByAppendingPathComponent: @"lowlevel" isDirectory: YES];
	[fileManager createDirectoryAtURL: [root URLByAppendingPathComponent: @"d" isDirectory: YES]
			 withIntermediateDirectories: YES attributes: nil error: NULL];
	NSData *inside = MADTestData(@"inside");
	NSString *insidePath = [[root URLByAppendingPathComponent: @"d"]
							URLByAppendingPathComponent: @"inside.txt"].path;
	[inside writeToFile: insidePath options: 0 error: NULL];
	NSMutableData *collisionTar = [NSMutableData data];
	MADTestTarAppendEntry(collisionTar, @"newer.txt", '0', MADTestData(@"newer"), nil);
	MADTestTarAppendEntry(collisionTar, @"d", '0', MADTestData(@"file over dir"), nil);
	NSData *collision = MADTestBzip2Compress(MADTestTarFinish(collisionTar));
	NSURL *collisionURL = [container URLByAppendingPathComponent: @"collision.tar.bz2"];
	[collision writeToFile: collisionURL.path options: 0 error: NULL];
	char *reason = NULL;
	int status = mad_extract_root(collisionURL.path.fileSystemRepresentation,
								  root.path.fileSystemRepresentation, 0, &reason);
	MAD_PASS(status != 0, "the low-level extractor refuses a file over a directory");
	MAD_PASS(reason != NULL, "the low-level refusal carries a reason");
	free(reason);
	MAD_PASS_EQUAL([NSData dataWithContentsOfFile: insidePath], inside,
				   "the existing nonempty directory's content is intact");
	MAD_PASS(![fileManager fileExistsAtPath: [root URLByAppendingPathComponent: @"newer.txt"].path],
			 "content created before the collision is rolled back");

	// A member that traverses a symlink is rejected and writes nothing outside.
	NSURL *linkRoot = [container URLByAppendingPathComponent: @"link-root" isDirectory: YES];
	[fileManager createDirectoryAtURL: linkRoot withIntermediateDirectories: YES attributes: nil error: NULL];
	NSURL *outside = [container URLByAppendingPathComponent: @"outside.txt"];
	NSMutableData *escapeTar = [NSMutableData data];
	MADTestTarAppendEntry(escapeTar, @"link", '2', nil, outside.path);
	MADTestTarAppendEntry(escapeTar, @"link/escaped.txt", '0', MADTestData(@"escaped"), nil);
	NSData *escape = MADTestBzip2Compress(MADTestTarFinish(escapeTar));
	NSURL *escapeURL = [container URLByAppendingPathComponent: @"symlink.tar.bz2"];
	[escape writeToFile: escapeURL.path options: 0 error: NULL];
	char *escapeReason = NULL;
	status = mad_extract_root(escapeURL.path.fileSystemRepresentation,
							  linkRoot.path.fileSystemRepresentation, 0, &escapeReason);
	MAD_PASS(status != 0 && escapeReason != NULL, "symbolic-link members are refused");
	free(escapeReason);
	MAD_PASS(![fileManager fileExistsAtPath: outside.path],
			 "nothing was written through the refused link");

	[fileManager removeItemAtURL: container error: NULL];
}

/// A successful extraction replaces the destination wrapper through the
/// two-rename staged swap (not one atomic directory exchange): stale members
/// of the previous wrapper disappear, while unrelated siblings remain.
static void testSuccessfulUnarchiveReplacesOnlyTheDestination(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *container = MADArchiveTemporaryURL(@"replace");
	[fileManager createDirectoryAtURL: container withIntermediateDirectories: YES attributes: nil error: NULL];
	NSURL *source = [container URLByAppendingPathComponent: @"source" isDirectory: YES];
	[fileManager createDirectoryAtURL: source withIntermediateDirectories: YES attributes: nil error: NULL];
	[MADTestData(@"new value") writeToFile: [source URLByAppendingPathComponent: @"meta.plist"].path
								options: 0 error: NULL];
	NSURL *archiveURL = [container URLByAppendingPathComponent: @"valid.mad"];
	MADArchiveManager *writer = [[MADArchiveManager alloc] initWithFileWrapperURL: source archiveURL: archiveURL];
	NSError *error = nil;
	MAD_PASS([writer archive: YES error: &error], "the valid archive writes: %s",
			 error ? [[error description] UTF8String] : "no error");

	NSURL *destination = [container URLByAppendingPathComponent: @"guts" isDirectory: YES];
	[fileManager createDirectoryAtURL: destination withIntermediateDirectories: YES attributes: nil error: NULL];
	[MADTestData(@"old value") writeToFile: [destination URLByAppendingPathComponent: @"meta.plist"].path
								options: 0 error: NULL];
	[MADTestData(@"stale") writeToFile: [destination URLByAppendingPathComponent: @"stale.txt"].path
							   options: 0 error: NULL];
	NSData *sibling = MADTestData(@"unrelated sibling");
	NSString *siblingPath = [container URLByAppendingPathComponent: @"unrelated.txt"].path;
	[sibling writeToFile: siblingPath options: 0 error: NULL];

	MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL: destination
																	   archiveURL: archiveURL];
	MAD_PASS([reader unarchiveWithError: &error], "the valid archive replaces the wrapper: %s",
			 error ? [[error description] UTF8String] : "no error");
	MAD_PASS_EQUAL([NSData dataWithContentsOfFile:
		[destination URLByAppendingPathComponent: @"meta.plist"].path],
				   MADTestData(@"new value"), "the extracted member has the archive's bytes");
	MAD_PASS(![fileManager fileExistsAtPath:
		[destination URLByAppendingPathComponent: @"stale.txt"].path],
			 "a stale member of the previous wrapper is removed");
	MAD_PASS_EQUAL([NSData dataWithContentsOfFile: siblingPath], sibling,
				   "an unrelated sibling beside the destination is untouched");
	MAD_PASS(MADTestLeftoverSiblings(container.path).count == 0,
			 "the successful replacement leaves no backup or staging directory");

	[fileManager removeItemAtURL: container error: NULL];
}


// Compiled under DEBUG in MADArchiveManager.m (see the build configuration
// notes there); the seam is the only way to enable the replacement fault, never
// the environment.
#if defined(DEBUG) && DEBUG
extern void MADArchiveManagerSetTestReplacementFault(NSString * _Nullable fault);

static void MADArchiveTestSetReplaceFault(const char *value) {
	MADArchiveManagerSetTestReplacementFault(value != NULL ? [NSString stringWithUTF8String:value] : nil);
}
#endif

static void MADArchiveTestSetEnvironmentFault(const char *value) {
#if defined(_WIN32)
	_putenv_s("MAD_ARCHIVE_TEST_REPLACE_FAULT", value != NULL ? value : "");
#else
	if (value != NULL) setenv("MAD_ARCHIVE_TEST_REPLACE_FAULT", value, 1);
	else unsetenv("MAD_ARCHIVE_TEST_REPLACE_FAULT");
#endif
}

/// Shipping behavior is not reachable from the environment: even a stale or
/// hostile MAD_ARCHIVE_TEST_REPLACE_FAULT value cannot inject a fault.
static void testEnvironmentDoesNotInjectReplacementFault(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *container = MADArchiveTemporaryURL(@"replace-env");
	[fileManager createDirectoryAtURL: container withIntermediateDirectories: YES attributes: nil error: NULL];
	NSURL *source = [container URLByAppendingPathComponent: @"source" isDirectory: YES];
	[fileManager createDirectoryAtURL: source withIntermediateDirectories: YES attributes: nil error: NULL];
	NSString *sourceMeta = [source URLByAppendingPathComponent: @"meta.plist"].path;
	[MADTestData(@"from archive") writeToFile: sourceMeta options: 0 error: NULL];
	NSURL *archiveURL = [container URLByAppendingPathComponent: @"valid.mad"];
	MADArchiveManager *writer = [[MADArchiveManager alloc] initWithFileWrapperURL: source archiveURL: archiveURL];
	NSError *error = nil;
	MAD_PASS([writer archive: YES error: &error], "the environment-fault archive writes: %s",
			 error ? [[error description] UTF8String] : "no error");
	NSURL *destination = [container URLByAppendingPathComponent: @"guts" isDirectory: YES];
	[fileManager createDirectoryAtURL: destination withIntermediateDirectories: YES attributes: nil error: NULL];
	[MADTestData(@"previous extraction") writeToFile:
		[destination URLByAppendingPathComponent: @"meta.plist"].path options: 0 error: NULL];
	MADArchiveTestSetEnvironmentFault("interrupt-between-moves");
	MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL: destination archiveURL: archiveURL];
	error = nil;
	BOOL installed = [reader unarchiveWithError: &error];
	MADArchiveTestSetEnvironmentFault(NULL);
	MAD_PASS(installed, "the environment cannot inject the archive replacement fault: %s",
			 error ? [[error description] UTF8String] : "no error");
	MAD_PASS_EQUAL([NSData dataWithContentsOfFile:
		[destination URLByAppendingPathComponent: @"meta.plist"].path],
				   MADTestData(@"from archive"), "the normal replacement installs the archive bytes");
	MAD_PASS(MADTestLeftoverSiblings(container.path).count == 0,
			 "the environment-inert replacement leaves no backup or staging sibling");
	[fileManager removeItemAtURL: container error: NULL];
}

#if defined(DEBUG) && DEBUG
/// A failed install restores the previous disposable extraction, and an
/// interruption between the two renames leaves the durable archive untouched
/// and recoverable by a fresh extraction into the destination.
static void testReplacementRollbackAndInterruptionRecovery(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *container = MADArchiveTemporaryURL(@"replace-fault");
	[fileManager createDirectoryAtURL: container withIntermediateDirectories: YES attributes: nil error: NULL];
	NSURL *source = [container URLByAppendingPathComponent: @"source" isDirectory: YES];
	[fileManager createDirectoryAtURL: source withIntermediateDirectories: YES attributes: nil error: NULL];
	NSData *newValue = MADTestData(@"new value");
	NSString *sourceMeta = [source URLByAppendingPathComponent: @"meta.plist"].path;
	[newValue writeToFile: sourceMeta options: 0 error: NULL];
	NSURL *archiveURL = [container URLByAppendingPathComponent: @"valid.mad"];
	MADArchiveManager *writer = [[MADArchiveManager alloc] initWithFileWrapperURL: source archiveURL: archiveURL];
	NSError *error = nil;
	MAD_PASS([writer archive: YES error: &error], "the valid archive writes: %s",
			 error ? [[error description] UTF8String] : "no error");
	NSData *archiveBytes = [NSData dataWithContentsOfURL: archiveURL];

	NSURL *destination = [container URLByAppendingPathComponent: @"guts" isDirectory: YES];
	[fileManager createDirectoryAtURL: destination withIntermediateDirectories: YES attributes: nil error: NULL];
	NSData *oldValue = MADTestData(@"old value");
	NSString *destinationMeta = [destination URLByAppendingPathComponent: @"meta.plist"].path;
	[oldValue writeToFile: destinationMeta options: 0 error: NULL];
	NSString *stalePath = [destination URLByAppendingPathComponent: @"stale.txt"].path;
	[MADTestData(@"stale") writeToFile: stalePath options: 0 error: NULL];
	NSData *sibling = MADTestData(@"unrelated sibling");
	NSString *siblingPath = [container URLByAppendingPathComponent: @"unrelated.txt"].path;
	[sibling writeToFile: siblingPath options: 0 error: NULL];

	MADArchiveTestSetReplaceFault("fail-install");
	MADArchiveManager *rollbackReader = [[MADArchiveManager alloc] initWithFileWrapperURL: destination
																				archiveURL: archiveURL];
	error = nil;
	BOOL installed = [rollbackReader unarchiveWithError: &error];
	MADArchiveTestSetReplaceFault(NULL);
	MAD_PASS(!installed, "an injected staging move failure is reported");
	MAD_PASS(error != nil, "the injected install failure carries an error");
	MAD_PASS_EQUAL([NSData dataWithContentsOfFile: destinationMeta], oldValue,
				   "rollback restores the previous extraction's bytes");
	MAD_PASS([fileManager fileExistsAtPath: stalePath],
			 "rollback restores the whole previous directory");
	MAD_PASS_EQUAL([NSData dataWithContentsOfFile: siblingPath], sibling,
				   "an unrelated sibling is untouched by rollback");
	MAD_PASS(MADTestLeftoverSiblings(container.path).count == 0,
			 "rollback leaves no staging or backup sibling");

	MADArchiveTestSetReplaceFault("interrupt-between-moves");
	MADArchiveManager *interruptedReader = [[MADArchiveManager alloc] initWithFileWrapperURL: destination
																				   archiveURL: archiveURL];
	error = nil;
	BOOL interrupted = [interruptedReader unarchiveWithError: &error];
	MADArchiveTestSetReplaceFault(NULL);
	MAD_PASS(!interrupted, "an injected interruption between moves stops installation");
	MAD_PASS(error != nil, "the injected interruption carries an error");
	MAD_PASS(![fileManager fileExistsAtPath: destination.path],
			 "an interruption between the moves leaves the destination absent");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL: archiveURL], archiveBytes,
				   "the durable archive is unchanged by an interrupted replacement");
	NSString *backupName = nil;
	for (NSString *name in MADTestLeftoverSiblings(container.path)) {
		if ([name hasPrefix: @".mbk-"]) { backupName = name; break; }
	}
	MAD_PASS(backupName != nil, "the moved-aside extraction remains at a backup sibling");
	if (backupName != nil) {
		NSString *backupMeta = [[container.path stringByAppendingPathComponent: backupName]
								stringByAppendingPathComponent: @"meta.plist"];
		MAD_PASS_EQUAL([NSData dataWithContentsOfFile: backupMeta], oldValue,
					   "the backup holds the disposable previous extraction");
	}

	MADArchiveManager *recoveryReader = [[MADArchiveManager alloc] initWithFileWrapperURL: destination
																			   archiveURL: archiveURL];
	error = nil;
	MAD_PASS([recoveryReader unarchiveWithError: &error],
			 "a fresh extraction recovers after the interruption: %s",
			 error ? [[error description] UTF8String] : "no error");
	MAD_PASS_EQUAL([NSData dataWithContentsOfFile: destinationMeta], newValue,
				   "recovery installs the archive's content");
	MAD_PASS(![fileManager fileExistsAtPath: stalePath],
			 "recovery leaves no stale member of the previous extraction");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL: archiveURL], archiveBytes,
				   "the durable archive is still unchanged after recovery");
	[fileManager removeItemAtURL: container error: NULL];
}

#else
/// A failed install restores the previous disposable extraction, and an
/// interruption between the two renames leaves the durable archive untouched
/// and recoverable by a fresh extraction into the destination.
static void testReplacementRollbackAndInterruptionRecovery(void) {
	MAD_NEED(NO, @"the archive replacement fault seam is compiled only in DEBUG builds");
}
#endif

/// Truncated input fails with an error, leaves the previous document intact and
/// does not trip an assertion in the legacy fallback.
static void testTruncatedArchivePreservesExistingDestination(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *container = MADArchiveTemporaryURL(@"truncated");
	[fileManager createDirectoryAtURL: container withIntermediateDirectories: YES attributes: nil error: NULL];
	NSURL *source = [container URLByAppendingPathComponent: @"source" isDirectory: YES];
	[fileManager createDirectoryAtURL: source withIntermediateDirectories: YES attributes: nil error: NULL];
	NSMutableData *large = [NSMutableData dataWithLength: 10000];
	memset(large.mutableBytes, 'A', large.length);
	[large writeToFile: [source URLByAppendingPathComponent: @"meta.plist"].path options: 0 error: NULL];
	NSURL *goodArchive = [container URLByAppendingPathComponent: @"good.mad"];
	MADArchiveManager *writer = [[MADArchiveManager alloc] initWithFileWrapperURL: source archiveURL: goodArchive];
	MAD_PASS([writer archive: YES], "the full archive writes");
	NSData *goodBytes = [NSData dataWithContentsOfURL: goodArchive];
	NSData *truncatedBytes = [goodBytes subdataWithRange: NSMakeRange(0, goodBytes.length * 3 / 4)];
	NSURL *truncatedArchive = [container URLByAppendingPathComponent: @"truncated.mad"];
	MAD_PASS([truncatedBytes writeToFile: truncatedArchive.path options: 0 error: NULL],
			 "the truncated archive is written");

	NSURL *destination = [container URLByAppendingPathComponent: @"guts" isDirectory: YES];
	[fileManager createDirectoryAtURL: destination withIntermediateDirectories: YES attributes: nil error: NULL];
	NSData *previous = MADTestData(@"last usable document");
	NSString *previousPath = [destination URLByAppendingPathComponent: @"meta.plist"].path;
	[previous writeToFile: previousPath options: 0 error: NULL];

	MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL: destination
																	   archiveURL: truncatedArchive];
	NSError *error = nil;
	MAD_PASS(![reader unarchiveWithError: &error], "a truncated archive is refused");
	MAD_PASS(error != nil, "the truncated refusal carries an error");
	MAD_PASS_EQUAL([NSData dataWithContentsOfFile: previousPath], previous,
				   "the previous document's bytes are intact");
	MAD_PASS(MADTestLeftoverSiblings(container.path).count == 0,
			 "no staging directory is left behind after truncation");

	// A fresh destination stays absent when the archive is truncated.
	NSURL *fresh = [container URLByAppendingPathComponent: @"fresh" isDirectory: YES];
	MADArchiveManager *freshReader = [[MADArchiveManager alloc] initWithFileWrapperURL: fresh
																			archiveURL: truncatedArchive];
	MAD_PASS(![freshReader unarchiveWithError: &error], "a fresh truncated open fails");
	MAD_PASS(![fileManager fileExistsAtPath: fresh.path], "no destination is created for a failed open");

	// Garbage that is not a bzip2 tar must reach the error path, not assert.
	NSURL *garbageArchive = [container URLByAppendingPathComponent: @"garbage.mad"];
	[MADTestData(@"this is not an archive at all") writeToFile: garbageArchive.path options: 0 error: NULL];
	MADArchiveManager *garbageReader = [[MADArchiveManager alloc] initWithFileWrapperURL: destination
																			 archiveURL: garbageArchive];
	MAD_PASS(![garbageReader unarchiveWithError: &error], "unreadable legacy input is refused");
	MAD_PASS(error != nil, "the unreadable input carries an error");
	MAD_PASS_EQUAL([NSData dataWithContentsOfFile: previousPath], previous,
				   "unreadable input leaves the destination intact");

	// An archive with no members must not replace the destination with an empty wrapper.
	NSMutableData *emptyTar = [NSMutableData data];
	NSData *emptyArchive = MADTestVersionedArchive(MADTestBzip2Compress(MADTestTarFinish(emptyTar)), 0);
	NSURL *emptyURL = [container URLByAppendingPathComponent: @"empty.mad"];
	[emptyArchive writeToFile: emptyURL.path options: 0 error: NULL];
	MADArchiveManager *emptyReader = [[MADArchiveManager alloc] initWithFileWrapperURL: destination
																			archiveURL: emptyURL];
	MAD_PASS(![emptyReader unarchiveWithError: &error], "an empty archive is refused");
	MAD_PASS(error != nil, "the empty archive refusal carries an error");
	MAD_PASS_EQUAL([NSData dataWithContentsOfFile: previousPath], previous,
				   "an empty archive preserves the previous document");
	MAD_PASS(MADTestLeftoverSiblings(container.path).count == 0,
			 "an empty archive leaves no staging directory");

	[fileManager removeItemAtURL: container error: NULL];
}

/// A 1.1 archive whose requirements are missing or unsupported is refused before
/// the destination is replaced.
static void testRequirementsRefusalPreservesExistingDocument(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *container = MADArchiveTemporaryURL(@"requirements");
	[fileManager createDirectoryAtURL: container withIntermediateDirectories: YES attributes: nil error: NULL];
	NSURL *destination = [container URLByAppendingPathComponent: @"guts" isDirectory: YES];
	[fileManager createDirectoryAtURL: destination withIntermediateDirectories: YES attributes: nil error: NULL];
	NSData *previous = MADTestData(@"last usable document");
	NSString *previousPath = [destination URLByAppendingPathComponent: @"meta.plist"].path;
	[previous writeToFile: previousPath options: 0 error: NULL];

	NSMutableData *missingTar = [NSMutableData data];
	MADTestTarAppendEntry(missingTar, @"meta.plist", '0', MADTestData(@"replacement"), nil);
	NSData *missingArchive = MADTestVersionedArchive(MADTestBzip2Compress(MADTestTarFinish(missingTar)), 1);
	NSURL *missingURL = [container URLByAppendingPathComponent: @"missing-requirements.mad"];
	[missingArchive writeToFile: missingURL.path options: 0 error: NULL];
	MADArchiveManager *missingReader = [[MADArchiveManager alloc] initWithFileWrapperURL: destination
																			archiveURL: missingURL];
	NSError *error = nil;
	MAD_PASS(![missingReader unarchiveWithError: &error], "a missing requirements record is refused");
	MAD_PASS(error != nil, "the missing-record refusal carries an error");
	MAD_PASS_EQUAL([NSData dataWithContentsOfFile: previousPath], previous,
				   "a requirements refusal preserves the previous document");

	NSString *unknownPlist =
		@"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
		@"<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n"
		@"<plist version=\"1.0\"><dict><key>format</key><integer>1</integer>"
		@"<key>requiredCapabilities</key><array><string>no-such-capability</string></array></dict></plist>";
	NSMutableData *unknownTar = [NSMutableData data];
	MADTestTarAppendEntry(unknownTar, @"meta.plist", '0', MADTestData(@"replacement"), nil);
	MADTestTarAppendEntry(unknownTar, @"requirements.plist", '0', MADTestData(unknownPlist), nil);
	NSData *unknownArchive = MADTestVersionedArchive(MADTestBzip2Compress(MADTestTarFinish(unknownTar)), 1);
	NSURL *unknownURL = [container URLByAppendingPathComponent: @"unknown-requirements.mad"];
	[unknownArchive writeToFile: unknownURL.path options: 0 error: NULL];
	MADArchiveManager *unknownReader = [[MADArchiveManager alloc] initWithFileWrapperURL: destination
																			archiveURL: unknownURL];
	MAD_PASS(![unknownReader unarchiveWithError: &error], "an unknown required capability is refused");
	MAD_PASS(error != nil, "the capability refusal carries an error");
	MAD_PASS_EQUAL([NSData dataWithContentsOfFile: previousPath], previous,
				   "a capability refusal preserves the previous document");
	MAD_PASS(MADTestLeftoverSiblings(container.path).count == 0,
			 "a requirements refusal leaves no staging directory");

	NSString *malformedRecords[] = {
		@"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
		@"<plist version=\"1.0\"><dict><key>requiredCapabilities</key>"
		@"<array><string>query-composition</string></array></dict></plist>",
		@"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
		@"<plist version=\"1.0\"><dict><key>format</key><integer>99</integer>"
		@"<key>requiredCapabilities</key><array><string>query-composition</string></array></dict></plist>",
		@"<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
		@"<plist version=\"1.0\"><dict><key>format</key><integer>1</integer>"
		@"<key>requiredCapabilities</key><array></array></dict></plist>",
	};
	for (size_t recordIndex = 0; recordIndex < sizeof(malformedRecords) / sizeof(malformedRecords[0]); recordIndex++) {
		NSMutableData *malformedTar = [NSMutableData data];
		MADTestTarAppendEntry(malformedTar, @"meta.plist", '0', MADTestData(@"replacement"), nil);
		MADTestTarAppendEntry(malformedTar, @"requirements.plist", '0',
			MADTestData(malformedRecords[recordIndex]), nil);
		NSData *malformedArchive = MADTestVersionedArchive(MADTestBzip2Compress(MADTestTarFinish(malformedTar)), 1);
		NSURL *malformedURL = [container URLByAppendingPathComponent:
			[NSString stringWithFormat: @"malformed-requirements-%zu.mad", recordIndex]];
		[malformedArchive writeToFile: malformedURL.path options: 0 error: NULL];
		MADArchiveManager *malformedReader = [[MADArchiveManager alloc] initWithFileWrapperURL: destination
																				archiveURL: malformedURL];
		NSError *malformedError = nil;
		MAD_PASS(![malformedReader unarchiveWithError: &malformedError],
				 "a malformed requirements record is refused");
		MAD_PASS(malformedError.code == 3,
				 "the malformed-record refusal uses the format error code");
		MAD_PASS_EQUAL([NSData dataWithContentsOfFile: previousPath], previous,
					   "a malformed requirements record preserves the previous document");
	}
	MAD_PASS(MADTestLeftoverSiblings(container.path).count == 0,
			 "malformed requirements leave no staging directory");

	[fileManager removeItemAtURL: container error: NULL];
}

/// A save that fails inside the writer leaves the previous archive bytes and
/// unrelated files intact and removes its own temporary files.
static void testFailedSavePreservesPreviousArchiveAndCleansTemporaries(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *container = MADArchiveTemporaryURL(@"save");
	[fileManager createDirectoryAtURL: container withIntermediateDirectories: YES attributes: nil error: NULL];
	NSURL *source = [container URLByAppendingPathComponent: @"guts" isDirectory: YES];
	[fileManager createDirectoryAtURL: source withIntermediateDirectories: YES attributes: nil error: NULL];
	[MADTestData(@"one") writeToFile: [source URLByAppendingPathComponent: @"meta.plist"].path options: 0 error: NULL];
	NSURL *archiveURL = [container URLByAppendingPathComponent: @"report.mad"];
	MADArchiveManager *writer = [[MADArchiveManager alloc] initWithFileWrapperURL: source archiveURL: archiveURL];
	NSError *error = nil;
	MAD_PASS([writer archive: YES error: &error], "the first save succeeds: %s",
			 [[error description] UTF8String]);
	NSData *originalArchive = [NSData dataWithContentsOfURL: archiveURL];
	NSData *unrelated = MADTestData(@"unrelated sibling");
	NSString *unrelatedPath = [container URLByAppendingPathComponent: @"unrelated.txt"].path;
	[unrelated writeToFile: unrelatedPath options: 0 error: NULL];

#if !defined(_WIN32)
	NSString *linkPath = [source URLByAppendingPathComponent: @"link"].path;
	BOOL madeLink = symlink(unrelatedPath.fileSystemRepresentation,
							linkPath.fileSystemRepresentation) == 0;
#else
	BOOL madeLink = NO;
#endif
	if (madeLink) {
		MADArchiveManager *failing = [[MADArchiveManager alloc] initWithFileWrapperURL: source archiveURL: archiveURL];
		error = nil;
		MAD_PASS(![failing archive: YES error: &error], "a save containing an unsupported member fails");
		MAD_PASS(error != nil, "the failed save carries an error");
		MAD_PASS_EQUAL([NSData dataWithContentsOfURL: archiveURL], originalArchive,
					   "the previous archive's bytes are intact after a failed save");
		MAD_PASS_EQUAL([NSData dataWithContentsOfFile: unrelatedPath], unrelated,
					   "unrelated content beside the archive is intact");
		MAD_PASS(MADTestLeftoverSiblings(container.path).count == 0,
				 "the failed save leaves no body or staging temporary file");
	} else {
		MAD_NEED(NO, @"the filesystem did not allow creating a symbolic link for this test");
	}

	// A save with a missing working directory also fails before touching the archive.
	[fileManager removeItemAtURL: source error: NULL];
	MADArchiveManager *missing = [[MADArchiveManager alloc] initWithFileWrapperURL: source archiveURL: archiveURL];
	error = nil;
	MAD_PASS(![missing archive: YES error: &error], "a save from a missing directory fails");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL: archiveURL], originalArchive,
				   "the previous archive's bytes survive a missing-directory save");
	MAD_PASS(MADTestLeftoverSiblings(container.path).count == 0,
			 "no temporary files survive a missing-directory save");

	[fileManager removeItemAtURL: container error: NULL];
}

/// Unicode paths work and neither archiving nor unarchiving changes the
/// process working directory.
static void testUnicodePathsAndWorkingDirectoryUnchanged(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *container = MADArchiveTemporaryURL(@"unicode");
	[fileManager createDirectoryAtURL: container withIntermediateDirectories: YES attributes: nil error: NULL];
	NSString *unicodeDirectory = [container.path stringByAppendingPathComponent: @"Café 日本"];
	[fileManager createDirectoryAtPath: unicodeDirectory withIntermediateDirectories: YES attributes: nil error: NULL];
	NSString *memberPath = [unicodeDirectory stringByAppendingPathComponent: @"données.txt"];
	NSData *member = MADTestData(@"valeur");
	[member writeToFile: memberPath options: 0 error: NULL];
	NSURL *archiveURL = [container URLByAppendingPathComponent: @"unicode.mad"];
	NSString *before = fileManager.currentDirectoryPath;
	MADArchiveManager *writer = [[MADArchiveManager alloc] initWithFileWrapperURL:
		[NSURL fileURLWithPath: unicodeDirectory isDirectory: YES] archiveURL: archiveURL];
	NSError *error = nil;
	MAD_PASS([writer archive: YES error: &error], "a Unicode working directory archives: %s",
			 error ? [[error description] UTF8String] : "no error");
	MAD_PASS([fileManager.currentDirectoryPath isEqualToString: before],
			 "archiving does not change the working directory");

	NSURL *destination = [container URLByAppendingPathComponent: @"réouverture" isDirectory: YES];
	MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL: destination archiveURL: archiveURL];
	MAD_PASS([reader unarchiveWithError: &error], "the Unicode archive unpacks: %s",
			 error ? [[error description] UTF8String] : "no error");
	MAD_PASS([fileManager.currentDirectoryPath isEqualToString: before],
			 "unarchiving does not change the working directory");
	MAD_PASS_EQUAL([NSData dataWithContentsOfFile:
		[destination.path stringByAppendingPathComponent: @"données.txt"]], member,
				   "the Unicode member round-trips");

	[fileManager removeItemAtURL: container error: NULL];
}

/// Saving over an existing archive preserves its permission bits, and saving
/// through a symlink is refused without breaking the link or the target.
static void testSavePreservesModeAndRefusesSymlinkDestination(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *container = MADArchiveTemporaryURL(@"save-destination");
	[fileManager createDirectoryAtURL: container withIntermediateDirectories: YES attributes: nil error: NULL];
	NSURL *source = [container URLByAppendingPathComponent: @"guts" isDirectory: YES];
	[fileManager createDirectoryAtURL: source withIntermediateDirectories: YES attributes: nil error: NULL];
	[@"one" writeToFile: [source URLByAppendingPathComponent: @"meta.plist"].path
			   atomically: NO encoding: NSUTF8StringEncoding error: NULL];
	NSURL *archiveURL = [container URLByAppendingPathComponent: @"report.mad"];
	MADArchiveManager *writer = [[MADArchiveManager alloc] initWithFileWrapperURL: source archiveURL: archiveURL];
	NSError *error = nil;
	MAD_PASS([writer archive: YES error: &error], "the initial archive writes: %s",
			 [[error description] UTF8String]);
	MAD_PASS(chmod(archiveURL.path.fileSystemRepresentation, 0600) == 0,
			 "the archive mode can be restricted for the test");
	[@"two" writeToFile: [source URLByAppendingPathComponent: @"meta.plist"].path
			   atomically: NO encoding: NSUTF8StringEncoding error: NULL];
	MAD_PASS([writer archive: YES error: &error], "the second archive writes: %s",
			 [[error description] UTF8String]);
	NSDictionary *attributes = [fileManager attributesOfItemAtPath: archiveURL.path error: NULL];
	MAD_PASS((([attributes[NSFilePosixPermissions] unsignedShortValue] & 0777) == 0600),
			 "an existing archive keeps its access permissions");
	MAD_PASS(chmod(archiveURL.path.fileSystemRepresentation, 07777) == 0,
			 "the archive mode can carry special bits for the test");
	MAD_PASS([writer archive: YES error: &error], "the archive writes over mode 07777: %s",
			 [[error description] UTF8String]);
	attributes = [fileManager attributesOfItemAtPath: archiveURL.path error: NULL];
	MAD_PASS((([attributes[NSFilePosixPermissions] unsignedShortValue] & 07777) == 0777),
			 "ordinary archive replacement preserves access permissions through 0777 and discards special bits (got %04o)",
			 (unsigned)([attributes[NSFilePosixPermissions] unsignedShortValue] & 07777));
	MAD_PASS(chmod(archiveURL.path.fileSystemRepresentation, 04700) == 0,
			 "the archive mode can carry restrictive access plus set-user-ID for the test");
	MAD_PASS([writer archive: YES error: &error], "the archive writes over mode 04700: %s",
			 [[error description] UTF8String]);
	attributes = [fileManager attributesOfItemAtPath: archiveURL.path error: NULL];
	MAD_PASS((([attributes[NSFilePosixPermissions] unsignedShortValue] & 07777) == 0700),
			 "ordinary archive replacement keeps restrictive access permissions and discards special bits (got %04o)",
			 (unsigned)([attributes[NSFilePosixPermissions] unsignedShortValue] & 07777));

	NSData *realBytes = [NSData dataWithContentsOfURL: archiveURL];
	NSURL *linkURL = [container URLByAppendingPathComponent: @"link.mad"];
	MAD_PASS(symlink(archiveURL.path.fileSystemRepresentation, linkURL.path.fileSystemRepresentation) == 0,
			 "the symlink destination is created");
	MADArchiveManager *linkWriter = [[MADArchiveManager alloc] initWithFileWrapperURL: source archiveURL: linkURL];
	error = nil;
	MAD_PASS(![linkWriter archive: YES error: &error], "saving through a symbolic link is refused");
	MAD_PASS(error != nil, "the symlink refusal carries an error");
	NSDictionary *linkAttributes = [fileManager attributesOfItemAtPath: linkURL.path error: NULL];
	MAD_PASS([linkAttributes[NSFileType] isEqualToString: NSFileTypeSymbolicLink],
			 "the symbolic link is still a link");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL: archiveURL], realBytes,
				   "the symlink target bytes are unchanged");
	MAD_PASS(MADTestLeftoverSiblings(container.path).count == 0,
			 "the refused save leaves no temporary files");
	[fileManager removeItemAtURL: container error: NULL];
}

/// Restrictive directory permissions in a refused archive still clean up staging,
/// and extracting into an existing root leaves pre-existing directory metadata alone.
static void testRestrictiveDirectoryCleanupAndPreexistingDirectoryMetadata(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *container = MADArchiveTemporaryURL(@"modes");
	[fileManager createDirectoryAtURL: container withIntermediateDirectories: YES attributes: nil error: NULL];
	NSURL *destination = [container URLByAppendingPathComponent: @"guts" isDirectory: YES];
	[fileManager createDirectoryAtURL: destination withIntermediateDirectories: YES attributes: nil error: NULL];
	NSData *previous = MADTestData(@"last usable document");
	NSString *previousPath = [destination URLByAppendingPathComponent: @"meta.plist"].path;
	[previous writeToFile: previousPath options: 0 error: NULL];

	NSMutableData *restrictedTar = [NSMutableData data];
	MADTestTarAppendEntryWithMode(restrictedTar, @"d/", '5', [NSData data], nil, 0555);
	MADTestTarAppendEntry(restrictedTar, @"d/x", '0', MADTestData(@"value"), nil);
	MADTestTarAppendEntry(restrictedTar, @"meta.plist", '0', MADTestData(@"replacement"), nil);
	NSData *restrictedArchive = MADTestVersionedArchive(MADTestBzip2Compress(MADTestTarFinish(restrictedTar)), 1);
	NSURL *restrictedURL = [container URLByAppendingPathComponent: @"restricted.mad"];
	[restrictedArchive writeToFile: restrictedURL.path options: 0 error: NULL];
	MADArchiveManager *restrictedReader = [[MADArchiveManager alloc] initWithFileWrapperURL: destination
																				archiveURL: restrictedURL];
	NSError *error = nil;
	MAD_PASS(![restrictedReader unarchiveWithError: &error], "restrictive archive requirements refusal");
	MAD_PASS_EQUAL([NSData dataWithContentsOfFile: previousPath], previous,
				   "restrictive refusal preserves the previous document");
	MAD_PASS(MADTestLeftoverSiblings(container.path).count == 0,
			 "restrictive archive cleanup removes the staging tree");

	NSURL *root = [container URLByAppendingPathComponent: @"existing-root" isDirectory: YES];
	[fileManager createDirectoryAtPath: root.path withIntermediateDirectories: YES attributes: nil error: NULL];
	NSURL *existingDirectory = [root URLByAppendingPathComponent: @"existing" isDirectory: YES];
	[fileManager createDirectoryAtPath: existingDirectory.path withIntermediateDirectories: YES attributes: nil error: NULL];
	NSDate *oldDate = [NSDate dateWithTimeIntervalSince1970: 1000000];
	[fileManager setAttributes: @{ NSFilePosixPermissions: @(0700), NSFileModificationDate: oldDate }
				  ofItemAtPath: existingDirectory.path error: NULL];
	NSMutableData *existingTar = [NSMutableData data];
	MADTestTarAppendEntryWithMode(existingTar, @"existing/", '5', [NSData data], nil, 0777);
	NSData *existingArchive = MADTestBzip2Compress(MADTestTarFinish(existingTar));
	NSURL *existingArchiveURL = [container URLByAppendingPathComponent: @"existing-body.bz2"];
	[existingArchive writeToFile: existingArchiveURL.path options: 0 error: NULL];
	char *reason = NULL;
	int status = mad_extract_root(existingArchiveURL.path.fileSystemRepresentation,
								  root.path.fileSystemRepresentation, 0, &reason);
	MAD_PASS(status == 0, "extraction into an existing root succeeds");
	free(reason);
	NSDictionary *attributes = [fileManager attributesOfItemAtPath: existingDirectory.path error: NULL];
	MAD_PASS((([attributes[NSFilePosixPermissions] unsignedShortValue] & 0777) == 0700),
			 "a pre-existing directory keeps its permission bits");
	NSInteger oldSeconds = (NSInteger)[oldDate timeIntervalSince1970];
	NSInteger newSeconds = (NSInteger)[attributes[NSFileModificationDate] timeIntervalSince1970];
	MAD_PASS(newSeconds == oldSeconds, "a pre-existing directory keeps its modification date");
	[fileManager removeItemAtURL: container error: NULL];
}

/// A directory passed as the archive source is refused rather than copied.
static void testDirectorySourceIsRefused(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *container = MADArchiveTemporaryURL(@"dir-source");
	[fileManager createDirectoryAtURL: container withIntermediateDirectories: YES attributes: nil error: NULL];
	NSURL *sourceDirectory = [container URLByAppendingPathComponent: @"source" isDirectory: YES];
	[fileManager createDirectoryAtURL: sourceDirectory withIntermediateDirectories: YES attributes: nil error: NULL];
	[@"x" writeToFile: [sourceDirectory URLByAppendingPathComponent: @"file.txt"].path
		   atomically: NO encoding: NSUTF8StringEncoding error: NULL];
	NSURL *destination = [container URLByAppendingPathComponent: @"destination" isDirectory: YES];
	MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL: destination
																	   archiveURL: sourceDirectory];
	NSError *error = nil;
	MAD_PASS(![reader unarchiveWithError: &error], "a directory archive URL is refused");
	MAD_PASS(error != nil, "the directory refusal carries an error");
	MAD_PASS(![fileManager fileExistsAtPath: destination.path], "nothing is extracted from a directory");
	[fileManager removeItemAtURL: container error: NULL];
}

MAD_TEST_MAIN("MADArchiveManagerTests",
	MAD_TEST(testElementCapabilitiesAreIndependent),
	MAD_TEST(testUnarchiveReadsAContainer),
	MAD_TEST(testArchiveRoundTripIsByteIdentical),
	MAD_TEST(testTheOrdinaryWriterKeepsTheRealMetadata),
	MAD_TEST(testTheReproducibleWriterIsByteIdentical),
	MAD_TEST(testTheHeadlessDocumentWritesACopy),
	MAD_TEST(testComposedArchiveIsContainer11WithARequirementsRecord),
	MAD_TEST(testComposedArchiveRequirementsAreChecked),
	MAD_TEST(testDuplicateMemberPreservesExistingDestination),
	MAD_TEST(testSuccessfulUnarchiveReplacesOnlyTheDestination),
	MAD_TEST(testReplacementRollbackAndInterruptionRecovery),
	MAD_TEST(testEnvironmentDoesNotInjectReplacementFault),
	MAD_TEST(testTruncatedArchivePreservesExistingDestination),
	MAD_TEST(testRequirementsRefusalPreservesExistingDocument),
	MAD_TEST(testFailedSavePreservesPreviousArchiveAndCleansTemporaries),
	MAD_TEST(testUnicodePathsAndWorkingDirectoryUnchanged),
	MAD_TEST(testSavePreservesModeAndRefusesSymlinkDestination),
	MAD_TEST(testRestrictiveDirectoryCleanupAndPreexistingDirectoryMetadata),
	MAD_TEST(testDirectorySourceIsRefused));
