//
//  MADDocumentTests.m
//  MADTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Coverage for the accessors MADocument builds lazily.  A MADocument is a
//  UIDocument, so these exercise only the state that does not need a database
//  connection or a store on disk.
//

#import <XCTest/XCTest.h>
#import <CoreData/CoreData.h>
#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIColor.h>
#import <UIKit/UIGraphics.h>
#import <UIKit/UIImage.h>
#import <MAD/MADocument.h>
#import <MAD/MADQueryFull.h>
#import <MAD/MADConstants.h>
#import <MAD/MADDatabaseConnection+Constructor.h>
#import <MADAPI/MADDatabaseConnection.h>
#endif
#import <MAD/MADStore.h>
#import <MAD/MADStoreGraph.h>
#import <MAD/RptqStoreContext.h>
#import <MAD/MTPaper.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqDocumentElement.h>
#import <MAD/RptqDocumentElement+Extras.h>
#import <MAD/RptqNumericFormat.h>
#import <MAD/RptqTextStyle.h>
#import <MAD/MADDesignerLayout.h>
#import <MAD/MADSectionLayout.h>
#import <MAD/RptqRect.h>
#import <MAD/RptqPoint.h>
#import <MAD/RptqSize.h>
#import <MAD/RptqDirectionalAsymmetry.h>
#import <MAD/RptqBorder.h>
#import <MAD/RptqDocumentSection.h>
#import <MAD/RptqDocumentSection+Extras.h>
#import <MAD/RptqDocumentSectionRows.h>
#import <MAD/MADModelDocument.h>
#import <MAD/MADRefreshTelemetry.h>
#import <MAD/MADModelDatabase.h>
#import <MAD/MADModelTable.h>
#import <MAD/MADModelQuery.h>
#import <MAD/MADConstants.h>
#import "MADArchiveManager.h"

#import <string.h>

@interface MADDocumentTests : XCTestCase
@end

@implementation MADDocumentTests

#pragma mark - Helpers

// The model is loaded from the test bundle the way MADCoreDataModelTests does it:
// MADMock's own helper looks for Reports.momd in the framework bundle, where it is
// not compiled.
- (RptqStoreContext *)newTestContext {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
	[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
	NSURL *url = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"test.sqlite"]];
	MADStore *store = [MADStore storeWithURL:url];
	NSError *error = nil;
	XCTAssertTrue([store openWithError:&error], @"open failed: %@", error);
	RptqStoreContext *context = [RptqStoreContext contextWithStore:store];
	XCTAssertTrue([context loadAllWithError:&error], @"load failed: %@", error);
	return context;
}

// The caller keeps the context alive.  A store-backed object holds its context
// weakly, so one built and dropped inside this helper leaves the document with no
// context at all.
- (RptqDocument *)newDocumentModelOfType:(MTPaperType)paperType
							   inContext:(RptqStoreContext *)context {
	RptqDocument *document = [context insertObjectForEntity:@"RptqDocument" identifier:0];
	document.papersize = paperType;
	return document;
}

#if TARGET_OS_IPHONE
#pragma mark - -paperSize

// -paperSize used to read the _paper ivar, which stays nil until the lazy -paper
// accessor builds it from activeDocumentModel.paperType.  Whoever asked first
// therefore got {0, 0}; a zero layout size makes PrintableHeightForPage
// negative, so the formatter starts a new page on every row -- 3503 rows
// produced 11602 pages for the CLI, the only caller that asked before something
// else had touched -paper.  See docs/project/registers/BUGS.md.
- (void)testPaperSizeBuildsThePaperItself {

	NSURL *url = [NSURL fileURLWithPath:
				  [NSTemporaryDirectory() stringByAppendingPathComponent: @"MADDocumentTests.mad"]];
	MADocument *document = [[MADocument alloc] initWithFileURL: url];

	// -activeDocumentModel is readonly from outside the class, and its getter reads
	// the ivar this accessor had wrongly consulted, so the model goes in by KVC.
	RptqStoreContext *context = [self newTestContext];
	[document setValue: [self newDocumentModelOfType: MTPaperTypeLetter
										   inContext: context]
				forKey: @"activeDocumentModel"];

	CGSize paperSize = document.paperSize;
	CGSize expected = document.paper.paperSize;
	CGSize letter = [MTPaper sizeForType: MTPaperTypeLetter];

	XCTAssertFalse(CGSizeEqualToSize(paperSize, CGSizeZero),
				   @"-paperSize answered {0, 0}; it did not build the paper");
	XCTAssertTrue(CGSizeEqualToSize(paperSize, expected),
				  @"-paperSize disagrees with -paper");
	XCTAssertTrue(CGSizeEqualToSize(paperSize, letter),
				  @"-paperSize is not the letter paper the model asks for");
	XCTAssertEqual(document.paper.paperType, MTPaperTypeLetter);
}
#endif

#pragma mark - RptqDocumentElement -formattedString:forValue:

// A NULL read from a source database reaches the formatter as NSNull, which is not
// nil.  It used to fall through to the branches below, whose text paths write NSNull
// as "<null>" -- so that is what a NULL printed as -- and whose date branches read it
// as the interval 0, so a NULL date printed as the epoch.  The four callers tried to
// catch the text case by comparing against MTNullIdentifier, which is "(null)" with
// parentheses: a different string, so the guard never fired.
- (void)testFormattedStringRendersNullAsEmpty {

	RptqStoreContext *context = [self newTestContext];
	RptqDocumentElement *element =
		[context insertObjectForEntity:@"RptqDocumentElement" identifier:0];

	XCTAssertEqualObjects([element formattedString: MADDataTypeString forValue: [NSNull null]], @"");
	XCTAssertEqualObjects([element formattedString: MADDataTypeInteger forValue: [NSNull null]], @"");
	XCTAssertEqualObjects([element formattedString: MADDataTypeDate forValue: [NSNull null]], @"");
	XCTAssertEqualObjects([element formattedString: MADDataTypeDateTime forValue: [NSNull null]], @"");

	// nil was already empty, and stays that way.
	XCTAssertEqualObjects([element formattedString: MADDataTypeString forValue: nil], @"");

	// A value that is there still formats.
	XCTAssertEqualObjects([element formattedString: MADDataTypeString forValue: @"Group A"], @"Group A");
}

// The currency branch used to read [NSLocale currentLocale] and the locale's own
// precision, ignoring what the document stores.  That made the same report render
// "$0.99" on Apple and "$ 1" in a process under the C locale -- and GNUstep's
// currency style renders no fraction digits for any locale -- so the document's
// numeric format decides both: its locale identifier ("en_US", the store keeps the
// text) and its decimalCount.  A document that does not say falls back to en_US, not
// to the machine's locale (docs/project/registers/BUGS.md; Linux/README.md has the cross-platform
// comparison).  The Linux suite asserts the same four facts, which is what keeps the
// two platforms' rendered money byte-identical.
- (void)testFormattedStringTakesTheCurrencyLocaleAndPrecisionFromTheDocument {

	RptqStoreContext *context = [self newTestContext];
	RptqDocumentElement *element =
		[context insertObjectForEntity:@"RptqDocumentElement" identifier:0];
	RptqNumericFormat *format =
		[context insertObjectForEntity:@"RptqNumericFormat" identifier:0];
	format.enabled = YES;
	format.decimalCount = 2;
	element.numericFormat = format;

	// No design locale: the fixed fallback, not the machine's.
	format.locale = nil;
	XCTAssertEqualObjects([element formattedString: MADDataTypeDouble forValue: @(0.99)], @"$0.99");
	XCTAssertEqualObjects([element formattedString: MADDataTypeDouble forValue: @(1234.5)], @"$1,234.50");

	// The document's locale ("en_US" in the store's text column) and its precision.
	format.locale = (id)@"en_US";
	XCTAssertEqualObjects([element formattedString: MADDataTypeDouble forValue: @(0.99)], @"$0.99");
	// The platform's own rule at zero fraction digits, which both platforms share:
	// 1234.5 truncates to 1234 rather than rounding up.
	format.decimalCount = 0;
	XCTAssertEqualObjects([element formattedString: MADDataTypeDouble forValue: @(1234.5)], @"$1,234");

	// The yen sign is one code point everywhere: U+00A5, not GNUstep's fullwidth U+FFE5.
	format.locale = (id)@"ja_JP";
	format.decimalCount = 2;
	XCTAssertEqualObjects([element formattedString: MADDataTypeDouble forValue: @(1234.5)], @"¥1,234.50");

	// Exact decimals keep every digit under enabled currency formatting; the
	// locale layout is learned from the formatter but the digits never pass
	// through NSNumberFormatter's binary path (GNUstep rounded .5678 to .5700).
	format.locale = (id)@"en_US";
	format.decimalCount = 4;
	NSDecimalNumber *exact = [NSDecimalNumber decimalNumberWithString: @"12345678901234.5678"];
	XCTAssertEqualObjects([element formattedString: MADDataTypeDecimal forValue: exact decimals: 4],
						  @"$12,345,678,901,234.5678");
	XCTAssertEqualObjects([element formattedString: MADDataTypeDecimal forValue: @"12345678901234.5678" decimals: 4],
						  @"$12,345,678,901,234.5678");
	XCTAssertEqualObjects([element formattedString: MADDataTypeDecimal forValue: [NSDecimalNumber decimalNumberWithString: @"-1234.5"] decimals: 4],
						  @"-$1,234.5000");
}

// A plain decimal data label has no currency format, and a document that never
// touched the field leaves its decimalCount at zero.  Zero is the unconfigured
// default, not "print no decimals": the source field's scale is the right count, so
// a DECIMAL(10,2) amount prints "101.50" rather than being rounded to "102" (the
// Chinook sample's Total and the cross-database amount columns did).
- (void)testFormattedStringUsesTheSourceScaleWhenTheFormatNamesNone {

	RptqStoreContext *context = [self newTestContext];
	RptqDocumentElement *element =
		[context insertObjectForEntity:@"RptqDocumentElement" identifier:0];
	RptqNumericFormat *format =
		[context insertObjectForEntity:@"RptqNumericFormat" identifier:0];
	format.enabled = NO;
	format.decimalCount = 0;
	element.numericFormat = format;

	XCTAssertEqualObjects([element formattedString: MADDataTypeDecimal forValue: @(101.5) decimals: 2],
						  @"101.50");
	// With no source scale, the zero count still rounds (the barcode/text callers).
	XCTAssertEqualObjects([element formattedString: MADDataTypeDecimal forValue: @(101.5) decimals: -1],
						  @"102");
	// An integer field keeps zero fraction digits.
	XCTAssertEqualObjects([element formattedString: MADDataTypeInteger forValue: @(101) decimals: 0],
						  @"101");
	// An explicit positive count still wins over the source scale.
	format.decimalCount = 3;
	XCTAssertEqualObjects([element formattedString: MADDataTypeDecimal forValue: @(101.5) decimals: 2],
						  @"101.500");
}

#pragma mark - Document format

// The v1 header (docs/project/MAD_FORMAT.md section 7.1) is written ahead of the bzip2 stream by
// MADArchiveManager -archive: and stripped again by -unarchive.  A directory with one
// file should round-trip, and the archive should begin with the magic and version.
- (void)testArchiveRoundTripWritesAndStripsTheV1Header {

	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *temp = [NSURL fileURLWithPath: NSTemporaryDirectory() isDirectory: YES];

	NSURL *source = [temp URLByAppendingPathComponent: [NSUUID UUID].UUIDString isDirectory: YES];
	NSURL *destination = [temp URLByAppendingPathComponent: [NSUUID UUID].UUIDString isDirectory: YES];
	NSURL *archive = [temp URLByAppendingPathComponent: [[NSUUID UUID].UUIDString stringByAppendingPathExtension: @"mad"]];
	[fileManager createDirectoryAtURL: source withIntermediateDirectories: YES attributes: nil error: NULL];

	NSString *body = @"round-trip";
	[body writeToURL: [source URLByAppendingPathComponent: @"member.txt"]
		  atomically: YES encoding: NSUTF8StringEncoding error: NULL];

	MADArchiveManager *writer = [[MADArchiveManager alloc] initWithFileWrapperURL: source archiveURL: archive];
	XCTAssertTrue([writer archive: YES], @"archive should succeed");

	// The archive must open with the 8 magic bytes, then the two little-endian version
	// words, then four flags bytes (all zero: the store is not checkpointed).
	NSData *head = [NSData dataWithContentsOfURL: archive options: NSDataReadingMappedIfSafe error: NULL];
	XCTAssertGreaterThanOrEqual(head.length, (NSUInteger)MADFileFormatHeaderLength, @"the header is present");
	if (head.length >= MADFileFormatHeaderLength) {
		const uint8_t *bytes = head.bytes;
		XCTAssertEqual(memcmp(bytes, MADFileFormatMagic, 8), 0, @"the magic bytes match");
		uint16_t major = (uint16_t)(bytes[8] | (bytes[9] << 8));
		uint16_t minor = (uint16_t)(bytes[10] | (bytes[11] << 8));
		XCTAssertEqual(major, MADFileFormatMajorVersion, @"the major version is 1");
		XCTAssertEqual(minor, MADFileFormatMinorVersion, @"the minor version is 0");
		XCTAssertTrue(bytes[12] == 0 && bytes[13] == 0 && bytes[14] == 0 && bytes[15] == 0,
					  @"the flags are zero (not checkpointed)");
	}

	// Unarchive into a fresh directory; the member must come back verbatim.
	MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL: destination archiveURL: archive];
	XCTAssertTrue([reader unarchive], @"unarchive should succeed");

	NSString *extracted = [NSString stringWithContentsOfURL: [destination URLByAppendingPathComponent: @"member.txt"]
												  encoding: NSUTF8StringEncoding error: NULL];
	XCTAssertEqualObjects(extracted, body, @"the member round-trips");

	[fileManager removeItemAtURL: source error: NULL];
	[fileManager removeItemAtURL: destination error: NULL];
	[fileManager removeItemAtURL: archive error: NULL];
}

// A pre-header (v0) document written as a serialized NSFileWrapper is still read
// through the validated legacy fallback, with its member bytes intact.
- (void)testHeaderlessLegacyWrapperArchiveUsesTheSafeFallback {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *directory = [NSURL fileURLWithPath: NSTemporaryDirectory() isDirectory: YES];
	NSURL *container = [directory URLByAppendingPathComponent: NSUUID.UUID.UUIDString isDirectory: YES];
	[fileManager createDirectoryAtURL: container withIntermediateDirectories: YES attributes: nil error: NULL];
	NSURL *archiveURL = [container URLByAppendingPathComponent: @"legacy.mad"];
	NSURL *destination = [container URLByAppendingPathComponent: @"extracted" isDirectory: YES];

	NSFileWrapper *member = [[NSFileWrapper alloc] initRegularFileWithContents:
		[@"legacy member" dataUsingEncoding: NSUTF8StringEncoding]];
	member.preferredFilename = @"meta.plist";
	NSFileWrapper *root = [[NSFileWrapper alloc] initDirectoryWithFileWrappers:
		@{ @"meta.plist": member }];
	NSData *serialized = root.serializedRepresentation;
	XCTAssertGreaterThan(serialized.length, (NSUInteger)0, @"the legacy wrapper serializes");
	XCTAssertTrue([serialized writeToURL: archiveURL atomically: YES], @"the legacy wrapper is written");

	MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL: destination
																	   archiveURL: archiveURL];
	NSError *error = nil;
	XCTAssertTrue([reader unarchiveWithError: &error], @"the legacy wrapper extracts: %@", error);
	NSData *extracted = [NSData dataWithContentsOfURL: [destination URLByAppendingPathComponent: @"meta.plist"]];
	XCTAssertEqualObjects(extracted, [@"legacy member" dataUsingEncoding: NSUTF8StringEncoding],
						  @"the legacy member bytes survive the fallback");
	[fileManager removeItemAtURL: container error: NULL];
}

// A save whose destination directory has gone must fail cleanly.  CI reached this
// path when a document's fixture directory was removed while a save was still
// pending: the archive writer kept writing members after its open failed, filling
// the log with ARCHIVE_FATAL for every member, and the test process died.  The
// writer now returns at the failed open.
- (void)testArchiveAgainstARemovedDirectoryFailsCleanly {

	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *temp = [NSURL fileURLWithPath: NSTemporaryDirectory() isDirectory: YES];
	NSURL *container = [temp URLByAppendingPathComponent: [NSUUID UUID].UUIDString isDirectory: YES];
	NSURL *source = [container URLByAppendingPathComponent: @"guts" isDirectory: YES];
	NSURL *archive = [container URLByAppendingPathComponent: @"removed.mad"];
	[fileManager createDirectoryAtURL: source withIntermediateDirectories: YES attributes: nil error: NULL];
	[@"member" writeToURL: [source URLByAppendingPathComponent: @"member.txt"]
			   atomically: YES encoding: NSUTF8StringEncoding error: NULL];

	MADArchiveManager *writer = [[MADArchiveManager alloc] initWithFileWrapperURL: source archiveURL: archive];
	[fileManager removeItemAtURL: container error: NULL];

	XCTAssertFalse([writer archive: YES], @"a save whose directory is gone reports failure");
	XCTAssertFalse([fileManager fileExistsAtPath: archive.path], @"no document is left behind");
}

// The header's flag bit 0 records whether the store was checkpointed before archiving,
// so a reader knows whether to expect a WAL.  The writer sets it from its
// `checkpointed` property.
- (void)testArchiveHeaderRecordsTheCheckpointFlag {

	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *temp = [NSURL fileURLWithPath: NSTemporaryDirectory() isDirectory: YES];
	NSURL *source = [temp URLByAppendingPathComponent: [NSUUID UUID].UUIDString isDirectory: YES];
	NSURL *archive = [temp URLByAppendingPathComponent: [[NSUUID UUID].UUIDString stringByAppendingPathExtension: @"mad"]];
	[fileManager createDirectoryAtURL: source withIntermediateDirectories: YES attributes: nil error: NULL];
	[@"x" writeToURL: [source URLByAppendingPathComponent: @"member.txt"]
		 atomically: YES encoding: NSUTF8StringEncoding error: NULL];

	MADArchiveManager *writer = [[MADArchiveManager alloc] initWithFileWrapperURL: source archiveURL: archive];
	writer.checkpointed = YES;
	XCTAssertTrue([writer archive: YES]);

	NSData *head = [NSData dataWithContentsOfURL: archive options: NSDataReadingMappedIfSafe error: NULL];
	const uint8_t *bytes = head.bytes;
	XCTAssertEqual(bytes[12] & 0x01, 0x01, @"bit 0 records that the store was checkpointed");
	XCTAssertTrue(bytes[13] == 0 && bytes[14] == 0 && bytes[15] == 0, @"the other flag bits are clear");

	[fileManager removeItemAtURL: source error: NULL];
	[fileManager removeItemAtURL: archive error: NULL];
}

// The archive is not reproducible from unchanged members: the tar headers carry each
// member's stat -- uid, gid, mode and mtime (madtar.m:332-338) -- so the same document
// saved twice differs by those bytes, and an archive written on Linux cannot match one
// written here.  docs/project/registers/BUGS.md records it as the reason "the same .mad on both platforms" is
// not possible today, and as characterisation this test *fails* the day a reproducible
// writer lands -- which is the signal to delete it and re-status the entry.
- (void)testArchiveIsNotReproducibleFromUnchangedMembers {

	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *temp = [NSURL fileURLWithPath: NSTemporaryDirectory() isDirectory: YES];
	NSURL *source = [temp URLByAppendingPathComponent: [NSUUID UUID].UUIDString isDirectory: YES];
	NSURL *firstURL = [temp URLByAppendingPathComponent: [[NSUUID UUID].UUIDString stringByAppendingPathExtension: @"mad"]];
	NSURL *secondURL = [temp URLByAppendingPathComponent: [[NSUUID UUID].UUIDString stringByAppendingPathExtension: @"mad"]];
	[fileManager createDirectoryAtURL: source withIntermediateDirectories: YES attributes: nil error: NULL];
	[@"member" writeToURL: [source URLByAppendingPathComponent: @"member.txt"]
			   atomically: YES encoding: NSUTF8StringEncoding error: NULL];

	// Only the timestamps differ between the two archives: same member, same bytes,
	// same writer.  The member's own date is what enters the tar header -- the root
	// directory is not itself a member.
	NSURL *memberURL = [source URLByAppendingPathComponent: @"member.txt"];
	[fileManager setAttributes: @{ NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970: 1000000000] }
				   ofItemAtPath: memberURL.path error: NULL];
	MADArchiveManager *first = [[MADArchiveManager alloc] initWithFileWrapperURL: source archiveURL: firstURL];
	XCTAssertTrue([first archive: YES], @"the first archive is written");

	[fileManager setAttributes: @{ NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970: 1100000000] }
				   ofItemAtPath: memberURL.path error: NULL];
	MADArchiveManager *second = [[MADArchiveManager alloc] initWithFileWrapperURL: source archiveURL: secondURL];
	XCTAssertTrue([second archive: YES], @"the second archive is written");

	NSData *firstBytes = [NSData dataWithContentsOfURL: firstURL];
	NSData *secondBytes = [NSData dataWithContentsOfURL: secondURL];
	XCTAssertGreaterThan(firstBytes.length, (NSUInteger)0);
	XCTAssertGreaterThan(secondBytes.length, (NSUInteger)0);
	XCTAssertFalse([firstBytes isEqualToData: secondBytes],
				   @"an ordinary archive carries the members' mtimes, so it is not reproducible (docs/project/registers/BUGS.md)");

	[fileManager removeItemAtURL: source error: NULL];
	[fileManager removeItemAtURL: firstURL error: NULL];
	[fileManager removeItemAtURL: secondURL error: NULL];
}

// The opt-in mode is what makes the byte-identity requirement hold: the same members,
// written twice -- on either platform -- are the same file.  The Linux suite pins the
// bytes themselves against the Mac's (Linux/Tests/MADArchiveManagerTests.m); this is
// the mode's own contract, on this platform.
- (void)testArchiveIsReproducibleWithTheModeOn {

	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *temp = [NSURL fileURLWithPath: NSTemporaryDirectory() isDirectory: YES];
	NSURL *source = [temp URLByAppendingPathComponent: [NSUUID UUID].UUIDString isDirectory: YES];
	NSURL *firstURL = [temp URLByAppendingPathComponent: [[NSUUID UUID].UUIDString stringByAppendingPathExtension: @"mad"]];
	NSURL *secondURL = [temp URLByAppendingPathComponent: [[NSUUID UUID].UUIDString stringByAppendingPathExtension: @"mad"]];
	[fileManager createDirectoryAtURL: source withIntermediateDirectories: YES attributes: nil error: NULL];
	[@"member" writeToURL: [source URLByAppendingPathComponent: @"member.txt"]
			   atomically: YES encoding: NSUTF8StringEncoding error: NULL];

	NSURL *memberURL = [source URLByAppendingPathComponent: @"member.txt"];

	for (NSNumber *date in @[ @1000000000, @1100000000 ]) {
		[fileManager setAttributes: @{ NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970: date.doubleValue] }
					  ofItemAtPath: memberURL.path error: NULL];

		MADArchiveManager *writer = [[MADArchiveManager alloc]
									 initWithFileWrapperURL: source
												 archiveURL: date.doubleValue == 1000000000 ? firstURL : secondURL];
		writer.reproducible = YES;
		XCTAssertTrue([writer archive: YES], @"the reproducible archive is written");
	}

	NSData *firstBytes = [NSData dataWithContentsOfURL: firstURL];
	NSData *secondBytes = [NSData dataWithContentsOfURL: secondURL];
	XCTAssertGreaterThan(firstBytes.length, (NSUInteger)0);
	XCTAssertEqualObjects(firstBytes, secondBytes,
						  @"a reproducible archive ignores the members' times, so the two are one file");

	[fileManager removeItemAtURL: source error: NULL];
	[fileManager removeItemAtURL: firstURL error: NULL];
	[fileManager removeItemAtURL: secondURL error: NULL];
}

#if TARGET_OS_IPHONE
#pragma mark - The document path: convert on open, save, reopen

- (NSURL *)newTestDirectory {
	NSURL *directory = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
						URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
	[[NSFileManager defaultManager] createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:NULL];
	return directory;
}

// A real user's document must convert on open and survive a save/reopen with nothing
// lost: open the shipping London sample through MADDocument's own readFromURL:, save
// it through writeContents: (write the portable store, archive a new .mad), reopen
// that saved .mad, and compare the completed graphs.
- (void)testLegacyLondonConvertsSavesAndReopensUnchanged {
	NSURL *directory = [self newTestDirectory];
	NSURL *sampleURL = [[NSBundle bundleForClass:[self class]] URLForResource:@"London" withExtension:@"mad"];
	XCTAssertNotNil(sampleURL, @"London.mad was not copied into the test bundle.");
	NSURL *documentURL = [directory URLByAppendingPathComponent:@"London.mad"];

	NSError *error = nil;
	MADocument *document = [[MADocument alloc] initWithFileURL:documentURL];
	XCTAssertTrue([document readFromURL:sampleURL error:&error],
				  @"opening the legacy document failed: %@", error);

	MADStoreGraph *converted = [[document.storeContext.store allObjectsWithError:&error] graphByCompletingInverses];
	XCTAssertNotNil(converted, @"reading the converted store failed: %@", error);
	XCTAssertTrue(converted.count > 0, @"the converted document is empty");

	// Save: the portable store is written and a new .mad is archived.
	XCTAssertTrue([document writeContents:nil
							andAttributes:nil
							  safelyToURL:documentURL
						 forSaveOperation:UIDocumentSaveForOverwriting
									error:&error],
				  @"saving the converted document failed: %@", error);

	// Reopen the saved document from its own archive, as the next launch would.
	MADocument *reopened = [[MADocument alloc] initWithFileURL:documentURL];
	XCTAssertTrue([reopened readFromURL:documentURL error:&error],
				  @"reopening the saved document failed: %@", error);
	MADStoreGraph *reread = [[reopened.storeContext.store allObjectsWithError:&error] graphByCompletingInverses];
	XCTAssertNotNil(reread, @"reading the reopened store failed: %@", error);

	XCTAssertTrue([reread isEqualToGraph:converted],
				  @"the document changed across a save and reopen");

	// The MAD Query tab's list is fed by the model layer over these lookups; pin
	// the same path headlessly so an empty tab means a UI-layer problem, not a
	// store lookup returning nothing.
	XCTAssertGreaterThan([reopened.storeContext objectsForEntity:@"RptqQueryTable"].count, (NSUInteger)0,
						 @"London's query tables are in the reopened store");
	NSOrderedSet *databases = reopened.documentModel.databases;
	XCTAssertNotNil(databases.firstObject, @"the model layer found London's database");
	MADModelQuery *firstQuery = ((MADModelDatabase *)databases.firstObject).queries.firstObject;
	XCTAssertNotEqual(firstQuery.identifier, (int64_t)0,
					  @"the model layer found London's query");

	[[NSFileManager defaultManager] removeItemAtURL:directory error:NULL];
}

// A document reconnects through -updateDatabaseWithConnection: (the connection
// editor and the refresh's apply path both use it).  The cached mainQuery must
// pick up the new dialect; otherwise a compile after the change still speaks the
// old database's quoting.
- (void)testMainQueryUsesTheUpdatedDatabaseDialect {
	NSURL *directory = [self newTestDirectory];
	NSURL *sampleURL = [[NSBundle bundleForClass:[self class]] URLForResource:@"London" withExtension:@"mad"];
	XCTAssertNotNil(sampleURL, @"London.mad was not copied into the test bundle.");
	NSURL *documentURL = [directory URLByAppendingPathComponent:@"London.mad"];

	NSError *error = nil;
	MADocument *document = [[MADocument alloc] initWithFileURL:documentURL];
	XCTAssertTrue([document readFromURL:sampleURL error:&error],
				  @"opening the legacy document failed: %@", error);

	MADQueryFull *mainQuery = (MADQueryFull *)document.mainQuery;
	XCTAssertNotNil(mainQuery);

	NSString *sqliteSQL = [mainQuery SQLOnlyActiveFields:NO
								  managedObjectContext:document.storeContext
												 error:&error];
	XCTAssertNil(error);
	XCTAssertFalse([sqliteSQL containsString:@"["],
				   @"the SQLite query is not bracket-quoted: %@", sqliteSQL);

	MADDatabaseConnection *tds = [MADDatabaseConnection newDatabaseConnectionWithType:MADDatabaseTypeTDS
																				  host:@"localhost"
																			  database:@"London"
																				  port:1433];
	[document updateDatabaseWithConnection:tds];

	error = nil;
	NSString *tdsSQL = [mainQuery SQLOnlyActiveFields:NO
							   managedObjectContext:document.storeContext
											  error:&error];
	XCTAssertNil(error);
	XCTAssertTrue([tdsSQL containsString:@"["],
				  @"the cached main query kept the old dialect: %@", tdsSQL);

	[[NSFileManager defaultManager] removeItemAtURL:directory error:NULL];
}

// The point of the store migration is that a `.mad` holds no Core Data.  A legacy
// document converts on open, and the conversion removes the legacy store files from
// the guts directory, so a save afterwards archives a document whose StoreContent is
// only the portable store.
- (void)testConvertedDocumentSavesWithoutTheCoreDataStore {

	NSURL *directory = [self newTestDirectory];
	NSURL *sampleURL = [[NSBundle bundleForClass:[self class]] URLForResource:@"London" withExtension:@"mad"];
	XCTAssertNotNil(sampleURL, @"London.mad was not copied into the test bundle.");
	NSURL *documentURL = [directory URLByAppendingPathComponent:@"London.mad"];

	NSError *error = nil;
	MADocument *document = [[MADocument alloc] initWithFileURL:documentURL];
	XCTAssertTrue([document readFromURL:sampleURL error:&error], @"converting London failed: %@", error);
	XCTAssertTrue([document writeContents:nil
							andAttributes:nil
							  safelyToURL:documentURL
						 forSaveOperation:UIDocumentSaveForCreating
									error:&error],
				  @"saving the converted document failed: %@", error);

	// Unarchive the saved document the way an open would and look at what it carries.
	NSURL *extracted = [self newTestDirectory];
	MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL:extracted archiveURL:documentURL];
	XCTAssertTrue([reader unarchive], @"the saved document must unarchive");

	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSString *storeDirectory = [[extracted URLByAppendingPathComponent:@"StoreContent" isDirectory:YES] path];
	XCTAssertTrue([fileManager fileExistsAtPath:[storeDirectory stringByAppendingPathComponent:@"store.sqlite"]],
				  @"the portable store must be in the saved document");
	XCTAssertFalse([fileManager fileExistsAtPath:[storeDirectory stringByAppendingPathComponent:@"analyitics"]],
				   @"the legacy Core Data store must not survive into the saved document");

	[fileManager removeItemAtURL:directory error:NULL];
	[fileManager removeItemAtURL:extracted error:NULL];
}

// Save As names a new destination: the bytes there are the saved working
// definition, and the original document's bytes remain untouched.
- (void)testSaveAsWritesTheDestinationAndPreservesTheOriginal {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *directory = [self newTestDirectory];
	NSURL *originalURL = [directory URLByAppendingPathComponent:@"original.mad"];
	NSURL *destinationURL = [directory URLByAppendingPathComponent:@"copy.mad"];

	MADocument *writer = [[MADocument alloc] initWithFileURL:originalURL];
	RptqStoreContext *context = writer.storeContext;
	XCTAssertNotNil(context, @"the writer's store context did not open");
	RptqDocument *model = [context insertObjectForEntity:@"RptqDocument" identifier:0];
	model.papersize = MTPaperTypeLetter;
	XCTAssertTrue([context save:NULL]);
	NSError *error = nil;
	XCTAssertTrue([writer writeContents:nil
							andAttributes:nil
							  safelyToURL:originalURL
					 forSaveOperation:UIDocumentSaveForCreating
									error:&error],
				  @"the original document did not save: %@", error);
	NSData *originalBytes = [NSData dataWithContentsOfURL:originalURL];
	XCTAssertGreaterThan(originalBytes.length, (NSUInteger)0);

	model.papersize = MTPaperTypeA4;
	error = nil;
	XCTAssertTrue([writer writeContents:nil
								  toURL:destinationURL
					  forSaveOperation:UIDocumentSaveForCreating
				   originalContentsURL:originalURL
								  error:&error],
				  @"Save As did not write the destination: %@", error);
	NSData *originalAfter = [NSData dataWithContentsOfURL:originalURL];
	NSData *destinationBytes = [NSData dataWithContentsOfURL:destinationURL];
	XCTAssertEqualObjects(originalAfter, originalBytes,
						  @"Save As must not modify the original document");
	XCTAssertGreaterThan(destinationBytes.length, (NSUInteger)0,
						 @"Save As wrote the destination file");
	XCTAssertFalse([destinationBytes isEqualToData:originalBytes],
				   @"the destination carries the edited working definition");
	[writer closeWithCompletionHandler:nil];
	writer = nil;
	context = nil;

	MADocument *reopened = [[MADocument alloc] initWithFileURL:destinationURL];
	XCTAssertTrue([reopened readFromURL:destinationURL error:&error],
				  @"the Save As destination reopens: %@", error);
	XCTAssertEqual(reopened.activeDocumentModel.papersize, MTPaperTypeA4,
				   @"the saved edit is in the destination");
	[reopened closeWithCompletionHandler:nil];
	reopened = nil;

	[fileManager removeItemAtURL:directory error:NULL];
}

- (void)testSaveAsRedirectsALaterOverwriteRequestToTheDestination {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *directory = [self newTestDirectory];
	NSURL *originalURL = [directory URLByAppendingPathComponent:@"original-autosave.mad"];
	NSURL *destinationURL = [directory URLByAppendingPathComponent:@"copy-autosave.mad"];

	MADocument *writer = [[MADocument alloc] initWithFileURL:originalURL];
	RptqStoreContext *context = writer.storeContext;
	XCTAssertNotNil(context, @"the writer's store context did not open");
	RptqDocument *model = [context insertObjectForEntity:@"RptqDocument" identifier:0];
	model.papersize = MTPaperTypeLetter;
	XCTAssertTrue([context save:NULL]);
	NSError *error = nil;
	XCTAssertTrue([writer writeContents:nil
						  andAttributes:nil
							safelyToURL:originalURL
					   forSaveOperation:UIDocumentSaveForCreating
									error:&error],
				  @"the original document did not save: %@", error);
	NSData *originalBytes = [NSData dataWithContentsOfURL:originalURL];
	XCTAssertGreaterThan(originalBytes.length, (NSUInteger)0);

	model.papersize = MTPaperTypeA4;
	__block BOOL savedAs = NO;
	[writer saveToURL:destinationURL
	 forSaveOperation:UIDocumentSaveForCreating
	completionHandler:^(BOOL success) { savedAs = success; }];
	XCTAssertTrue(savedAs, @"Save As completed");
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:originalURL], originalBytes,
						  @"Save As must not modify the original document");

	// UIDocument's own fileURL remains the original after Save As; autosave must
	// resolve to the saved destination rather than overwrite the original.
	model.papersize = MTPaperTypeLegal;
	[writer updateChangeCount:UIDocumentChangeDone];
	__block BOOL autosaved = NO;
	[writer autosaveWithCompletionHandler:^(BOOL success) { autosaved = success; }];
	XCTAssertTrue(autosaved, @"the later autosave completed");
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:originalURL], originalBytes,
						  @"autosave after Save As must not overwrite the original document");
	NSData *destinationBytes = [NSData dataWithContentsOfURL:destinationURL];
	XCTAssertGreaterThan(destinationBytes.length, (NSUInteger)0);

	// An explicit Save As back to the original URL is honored, not redirected.
	model.papersize = MTPaperTypeLetter;
	__block BOOL savedBack = NO;
	[writer saveToURL:originalURL
	 forSaveOperation:UIDocumentSaveForCreating
	completionHandler:^(BOOL success) { savedBack = success; }];
	XCTAssertTrue(savedBack, @"the explicit Save As back to the original completed");
	NSData *originalAfterSaveBack = [NSData dataWithContentsOfURL:originalURL];
	XCTAssertFalse([originalAfterSaveBack isEqualToData:originalBytes],
				   @"the explicit Save As wrote the requested original destination");
	[writer closeWithCompletionHandler:nil];
	writer = nil;
	context = nil;

	MADocument *reopened = [[MADocument alloc] initWithFileURL:destinationURL];
	XCTAssertTrue([reopened readFromURL:destinationURL error:&error],
				  @"the Save As destination reopens: %@", error);
	XCTAssertEqual(reopened.activeDocumentModel.papersize, MTPaperTypeLegal,
				   @"the autosaved edit reached the saved-as destination");
	[reopened closeWithCompletionHandler:nil];
	reopened = nil;

	MADocument *reopenedOriginal = [[MADocument alloc] initWithFileURL:originalURL];
	XCTAssertTrue([reopenedOriginal readFromURL:originalURL error:&error],
				  @"the original reopens after an explicit Save As back to it: %@", error);
	XCTAssertEqual(reopenedOriginal.activeDocumentModel.papersize, MTPaperTypeLetter,
				   @"the explicit Save As back to the original wrote that destination");
	[reopenedOriginal closeWithCompletionHandler:nil];
	reopenedOriginal = nil;

	[fileManager removeItemAtURL:directory error:NULL];
}

#pragma mark - The UIDocument state machine

// The app opens documents through UIDocument's own machinery, so the state machine
// must actually turn: -openWithCompletionHandler: moves the document to Normal and
// registers its file presenter, -closeWithCompletionHandler: saves, releases the
// store, and returns it to Closed.  The document's persistence is the portable store,
// not a file wrapper; this pins that the superclass bookkeeping still runs around it.
- (void)testOpenAndCloseMoveThroughTheUIDocumentStateMachine {

	// The store is keyed by document name in the host's shared tmp; the unique
	// fixture directory goes into the name so the store starts empty.
	NSURL *directory = [self newTestDirectory];
	NSURL *documentURL = [directory URLByAppendingPathComponent:
						  [NSString stringWithFormat:@"lifecycle-%@.mad", directory.lastPathComponent]];

	// Build the fixture on disk through the same save path the app uses: the
	// document's own store context, so the definition lands inside the archive.
	MADocument *writer = [[MADocument alloc] initWithFileURL:documentURL];
	RptqStoreContext *context = writer.storeContext;
	XCTAssertNotNil(context, @"the writer's store context did not open");
	RptqDocument *model = [context insertObjectForEntity:@"RptqDocument" identifier:0];
	model.papersize = MTPaperTypeLetter;
	XCTAssertTrue([context save:NULL]);
	NSError *error = nil;
	XCTAssertTrue([writer writeContents:nil
						  andAttributes:nil
							safelyToURL:documentURL
					   forSaveOperation:UIDocumentSaveForCreating
								  error:&error],
				  @"the fixture document did not save: %@", error);

	// Release the fixture writer before another document opens the same URL.  The
	// writer's store context and document store stay open otherwise, so the reader
	// opens a second context over the same SQLite file and the open can block until
	// the expectation times out.  The writer was never opened through UIDocument, so
	// -closeWithCompletionHandler: closes its store and returns immediately.
	[writer closeWithCompletionHandler:nil];
	context = nil;
	writer = nil;

	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:documentURL.path],
				  @"the fixture document was not written");

	// Open it the way the app does.  The wait is a liveness check, not a latency
	// one: locally the open finishes in well under a second, but the hosted runner
	// can take longer than 20 seconds to hand it through UIDocument's file
	// coordinator while loaded (observed on 2026-11-29, the test reporting after
	// 37 s and passing on the rerun).
	MADocument *document = [[MADocument alloc] initWithFileURL:documentURL];
	XCTestExpectation *opened = [self expectationWithDescription:@"open"];
	[document openWithCompletionHandler:^(BOOL success) {
		XCTAssertTrue(success, @"opening the saved document failed");
		[opened fulfill];
	}];
	[self waitForExpectations:@[ opened ] timeout:60];
	XCTAssertEqual(document.documentState, UIDocumentStateNormal,
				   @"an open document reports UIDocumentStateNormal");
	XCTAssertNotNil(document.storeContext, @"an open document has a live store context");

	// Close it the way the app does.
	XCTestExpectation *closed = [self expectationWithDescription:@"close"];
	[document closeWithCompletionHandler:^(BOOL success) {
		XCTAssertTrue(success, @"closing the open document failed");
		[closed fulfill];
	}];
	[self waitForExpectations:@[ closed ] timeout:60];
	XCTAssertEqual(document.documentState, UIDocumentStateClosed,
				   @"a closed document reports UIDocumentStateClosed");
	XCTAssertFalse([[NSFileCoordinator filePresenters] containsObject:document],
				   @"the close released the document's file presenter");

	[[NSFileManager defaultManager] removeItemAtURL:documentURL.URLByDeletingLastPathComponent error:NULL];
}
#endif

#pragma mark - Model projections

/// CONTRACT: the model projections sort by name, as the pre-migration fetches
/// did.  The store keeps insertion order, so the sorts must come from the model
/// layer: tables by name, fields by name within each table.
- (void)testModelDatabaseSortsTablesAndFieldsByName {
	RptqStoreContext *context = [self newTestContext];

	RptqObject *database = [context insertObjectForEntity:@"RptqDatabase" identifier:3];
	[database setValue:@"Sqlite 3" forKey:@"databaseDriverType"];

	// Inserted out of name order on purpose.
	RptqObject *zebra = [context insertObjectForEntity:@"RptqDatabaseSchemaTable" identifier:1];
	[zebra setValue:@"zebra" forKey:@"name"];
	RptqObject *apple = [context insertObjectForEntity:@"RptqDatabaseSchemaTable" identifier:2];
	[apple setValue:@"apple" forKey:@"name"];

	RptqObject *yankee = [context insertObjectForEntity:@"RptqDatabaseSchemaField" identifier:11];
	[yankee setValue:@"yankee" forKey:@"name"];
	RptqObject *alpha = [context insertObjectForEntity:@"RptqDatabaseSchemaField" identifier:12];
	[alpha setValue:@"alpha" forKey:@"name"];
	RptqObject *beta = [context insertObjectForEntity:@"RptqDatabaseSchemaField" identifier:21];
	[beta setValue:@"beta" forKey:@"name"];
	RptqObject *zulu = [context insertObjectForEntity:@"RptqDatabaseSchemaField" identifier:22];
	[zulu setValue:@"zulu" forKey:@"name"];

	[database setValue:@[ zebra, apple ] forKey:@"hasTables"];
	[zebra setValue:@[ yankee, alpha ] forKey:@"hasFields"];
	[apple setValue:@[ zulu, beta ] forKey:@"hasFields"];

	XCTAssertTrue([context save:NULL]);

	MADModelDatabase *model = [[MADModelDatabase alloc] initWithIdentifier:3 managedObjectContext:context];
	NSArray *expectedTables = @[ @2, @1 ];
	XCTAssertEqualObjects(model.tables.array, expectedTables, @"tables come back sorted by name");

	NSArray *expectedZebraFields = @[ @12, @11 ];
	XCTAssertEqualObjects(((MADModelTable *)model.tableDictionary[@1]).fieldIDs.array, expectedZebraFields,
						  @"fields come back sorted by name");
	NSArray *expectedAppleFields = @[ @21, @22 ];
	XCTAssertEqualObjects(((MADModelTable *)model.tableDictionary[@2]).fieldIDs.array, expectedAppleFields,
						  @"fields come back sorted by name");
}

#if TARGET_OS_IPHONE
#pragma mark - Undo

// document.undoManager must be live, and a designer edit (updateElements:setBold: and
// its inverse) must undo and redo against a real store-backed document.
- (void)testDesignerBoldUndoesAndRedoesThroughTheDocument {
	NSURL *directory = [self newTestDirectory];
	NSURL *documentURL = [directory URLByAppendingPathComponent:
						  [NSString stringWithFormat:@"undo-%@.mad", directory.lastPathComponent]];
	MADocument *document = [[MADocument alloc] initWithFileURL:documentURL];

	// The context is normally opened by readFromURL:; KVC it in the way the other
	// store-less tests inject the model.
	RptqStoreContext *context = [self newTestContext];
	[document setValue:context forKey:@"storeContext"];

	NSUndoManager *undoManager = document.undoManager;
	XCTAssertNotNil(undoManager, @"document.undoManager is not live");
	XCTAssertTrue(document.designerLayout.delegate == document,
				  @"the designer layout's undo target is the document");

	RptqDocumentElement *element = [context insertObjectForEntity:NSStringFromClass([RptqDocumentElement class]) identifier:0];
	XCTAssertNotNil(element.textStyle, @"awakeFromInsert must create the satellites");
	XCTAssertTrue([context save:NULL]);

	[document.designerLayout updateElements:[NSSet setWithObject:@(element.identifier)] setBold:YES];
	XCTAssertTrue(element.textStyle.bold, @"the edit applied");

	[undoManager undo];
	XCTAssertFalse(element.textStyle.bold, @"undo must clear the bold");

	[undoManager redo];
	XCTAssertTrue(element.textStyle.bold, @"redo must restore the bold");

	// Clear the change count and release the store while the fixture's directory
	// still exists.  A pending UIDocument autosave otherwise fires after tearDown
	// has removed the directory; the archive write then runs its unbounded error
	// loop and can take the whole test process down (measured on CI, surfacing
	// against whichever test was running at the time).
	[document closeWithCompletionHandler:nil];
}

// A document that was never opened through UIDocument -- the shape the test harness
// builds, with the store context injected by KVC -- sits in UIDocumentStateClosed
// from init, registers no file presenter, and releases its store on close.  The
// opened lifecycle is pinned separately by
// testOpenAndCloseMoveThroughTheUIDocumentStateMachine.
- (void)testCloseReachesClosedStateAndReleasesTheFilePresenter {
	NSURL *directory = [self newTestDirectory];
	NSURL *documentURL = [directory URLByAppendingPathComponent:
						  [NSString stringWithFormat:@"close-%@.mad", directory.lastPathComponent]];
	MADocument *document = [[MADocument alloc] initWithFileURL:documentURL];
	RptqStoreContext *context = [self newTestContext];
	[document setValue:context forKey:@"storeContext"];

	XCTAssertFalse([[NSFileCoordinator filePresenters] containsObject:document],
				   @"the store-backed document must not register a file presenter");
	XCTAssertEqual(document.documentState, UIDocumentStateClosed,
				   @"the document reports UIDocumentStateClosed throughout its life");

	NSError *error = nil;
	XCTAssertTrue([document writeContents:nil
							andAttributes:nil
							  safelyToURL:documentURL
						 forSaveOperation:UIDocumentSaveForCreating
									error:&error], @"save failed: %@", error);
	XCTAssertFalse([[NSFileCoordinator filePresenters] containsObject:document],
				   @"saving through the portable store path registers no presenter");

	XCTestExpectation *closed = [self expectationWithDescription:@"close"];
	[document closeWithCompletionHandler:^(BOOL success) {
		XCTAssertTrue(success);
		[closed fulfill];
	}];
	[self waitForExpectations:@[ closed ] timeout:10];

	XCTAssertEqual(document.documentState, UIDocumentStateClosed,
				   @"the closed document still reports UIDocumentStateClosed");
	XCTAssertFalse(context.store.isOpen,
				   @"the close released the store");
	XCTAssertFalse([[NSFileCoordinator filePresenters] containsObject:document],
				   @"the closed document holds no file presenter");
}
#endif

// The section's displayHeight is the maximum calculated height of its elements --
// rect.origin.y + rect.size.height, plus the margin, padding and border edges --
// never the section's declared height.  MADReportFormatter places sections and
// decides page breaks from it, so the whole pagination depends on this value.
- (void)testSectionDisplayHeightIsTheMaximumElementCalculatedHeight {
	RptqStoreContext *context = [self newTestContext];
	RptqDocumentSection *section = [context insertObjectForEntity:@"RptqDocumentSection" identifier:100];
	RptqDocumentSectionRows *row = [context insertObjectForEntity:@"RptqDocumentSectionRows" identifier:0];
	[section setValue:[NSOrderedSet orderedSetWithObject:row] forKey:@"hasRows"];

	// The tall element: 10 + 20, margin 1+2, padding 3+4, border 5+6 = 51.
	RptqDocumentElement *tall = [context insertObjectForEntity:@"RptqDocumentElement" identifier:200];
	tall.rect.origin.y = 10;
	tall.rect.size.height = 20;
	tall.margin.top = 1;
	tall.margin.bottom = 2;
	tall.padding.top = 3;
	tall.padding.bottom = 4;
	tall.border.width.top = 5;
	tall.border.width.bottom = 6;

	// A shorter second element: the maximum must win, not the last row.
	RptqDocumentElement *shortElement = [context insertObjectForEntity:@"RptqDocumentElement" identifier:201];
	shortElement.rect.origin.y = 1;
	shortElement.rect.size.height = 1;

	// An element with every optional edge absent contributes 0, it must not crash.
	RptqDocumentElement *bareElement = [context insertObjectForEntity:@"RptqDocumentElement" identifier:202];
	[bareElement setValue:nil forKey:@"rect"];
	[bareElement setValue:nil forKey:@"margin"];
	[bareElement setValue:nil forKey:@"padding"];
	[bareElement setValue:nil forKey:@"border"];

	[row setValue:[NSOrderedSet orderedSetWithObjects:tall, shortElement, bareElement, nil] forKey:@"hasObjects"];

	NSDictionary *projection = @{
		NSStringFromSelector(@selector(identifier)): @100,
		[RptqDocumentSection keyPathHeight]: @99, // Declared height must not matter.
		[RptqDocumentSection keyPathNumberOfRows]: @1,
		[RptqDocumentSection keyPathType]: @0,
		[RptqDocumentSection keyPathVisibility]: @YES,
		[RptqDocumentSection keyPathWrappingStyle]: @0,
	};

	MADSectionLayout *layout = [[MADSectionLayout alloc] initWithObject:projection
												  managedObjectContext:context];
	XCTAssertEqualWithAccuracy(layout.displayHeight, 51.0f, 0.001f,
							   @"displayHeight is the maximum calculated element height, not the declared height");
}

// The projection's numbers must be read at the widths of the ivars they fill.
// The height used to be read as a double (8 bytes) into a float, and the type
// as an SInt64 (8 bytes) into an int16_t, so _height was zeroed by the type
// write and _groupLevel held the double's high half.
- (void)testSectionLayoutReadsEachNumberAtItsDeclaredWidth {
	RptqStoreContext *context = [self newTestContext];
	NSDictionary *projection = @{
		NSStringFromSelector(@selector(identifier)): @100,
		[RptqDocumentSection keyPathHeight]: @99,
		[RptqDocumentSection keyPathNumberOfRows]: @3,
		[RptqDocumentSection keyPathType]: @(MADDocumentSectionTypeGroupFooter),
		[RptqDocumentSection keyPathVisibility]: @NO,
		[RptqDocumentSection keyPathWrappingStyle]: @0,
	};

	MADSectionLayout *layout = [[MADSectionLayout alloc] initWithObject:projection
												  managedObjectContext:context];
	XCTAssertEqualWithAccuracy(layout.height, 99.0f, 0.001f,
							   @"height is the stored declared height, not zero from a wide write");
	XCTAssertEqual(layout.type, MADDocumentSectionTypeGroupFooter);
	XCTAssertEqual(layout.numberOfRows, (NSUInteger)3);
	XCTAssertEqual(layout.groupLevel, (NSUInteger)0,
				   @"the taller writes must not spill into the adjacent ivars");
}

#if TARGET_OS_IPHONE
// The viewer writes the thumbnail to the cache; the Core Data-era -thumbnail
// property never had a writer, so the file attribute that gives the document
// its Files-app icon was always empty.
- (void)testFileAttributesUseTheCachedThumbnailWhenThePropertyIsNil {
	NSString *name = [[NSString alloc] initWithFormat:@"Thumbnail-%@", NSUUID.UUID.UUIDString];
	NSURL *documentURL = [NSURL fileURLWithPath:
						  [NSTemporaryDirectory() stringByAppendingPathComponent:
						   [name stringByAppendingPathExtension:@"mad"]]];
	MADocument *document = [[MADocument alloc] initWithFileURL:documentURL];
	NSURL *thumbnailURL = document.thumbnailURL;
	XCTAssertNotNil(thumbnailURL);

	UIGraphicsBeginImageContextWithOptions(CGSizeMake(2.0, 2.0), YES, 1.0);
	[[UIColor redColor] setFill];
	UIRectFill(CGRectMake(0.0, 0.0, 2.0, 2.0));
	UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
	UIGraphicsEndImageContext();
	XCTAssertTrue([UIImagePNGRepresentation(image) writeToURL:thumbnailURL atomically:YES]);

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
	NSDictionary *attributes = [document fileAttributesToWriteToURL:documentURL
												  forSaveOperation:UIDocumentSaveForOverwriting
															 error:NULL];
	NSDictionary *thumbnails = attributes[NSURLThumbnailDictionaryKey];
	XCTAssertNotNil(thumbnails[NSThumbnail1024x1024SizeKey],
					@"the cached PNG must supply the file-attribute thumbnail");
#pragma clang diagnostic pop

	[[NSFileManager defaultManager] removeItemAtURL:thumbnailURL error:NULL];
}
#endif


#pragma mark - Generation pruning

/// SQLite's -journal/-wal/-shm companions belong to the generation token they
/// share a name with: an interrupted staged write leaves them behind and the
/// prune must remove them with an unreferenced generation while keeping a
/// protected generation's files and unrelated names.
- (void)testGenerationPruneRemovesOrphanedSqliteSidecars {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSString *directoryPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-sidecar-prune-%@", NSUUID.UUID.UUIDString]];
	NSURL *directory = [NSURL fileURLWithPath: directoryPath isDirectory: YES];
	XCTAssertTrue([fileManager createDirectoryAtURL: directory withIntermediateDirectories: YES attributes: nil error: NULL]);
	NSString *oldID = NSUUID.UUID.UUIDString;
	NSString *keepID = NSUUID.UUID.UUIDString;
	NSArray<NSString *> *suffixes = @[@".maddb-journal", @".maddb-wal", @".maddb-shm"];
	for (NSString *suffix in suffixes) {
		XCTAssertTrue([fileManager createFileAtPath: [directoryPath stringByAppendingPathComponent:
			[oldID stringByAppendingString: suffix]] contents: [NSData data] attributes: nil]);
		XCTAssertTrue([fileManager createFileAtPath: [directoryPath stringByAppendingPathComponent:
			[keepID stringByAppendingString: suffix]] contents: [NSData data] attributes: nil]);
	}
	XCTAssertTrue([fileManager createFileAtPath: [directoryPath stringByAppendingPathComponent: @"foreign-notes.maddb-journal"]
									contents: [NSData data] attributes: nil]);
	XCTAssertTrue([fileManager createFileAtPath: [directoryPath stringByAppendingPathComponent: [keepID stringByAppendingPathExtension: @"maddb"]]
									contents: [NSData data] attributes: nil]);
	NSSet<NSString *> *protectedIdentifiers = [NSSet setWithObject: keepID];
	NSString *guardPath = [directoryPath stringByAppendingPathComponent: @"generation.json"];
	XCTAssertTrue([fileManager createFileAtPath: guardPath contents: [NSData data] attributes: nil]);
	MADRefreshPruneSupersededGenerationFiles(directory, protectedIdentifiers);
	XCTAssertFalse([fileManager fileExistsAtPath: [directoryPath stringByAppendingPathComponent:
		[oldID stringByAppendingString: @".maddb-journal"]]],
		@"the shared prune runs under the publication lock despite marker files");
	[fileManager removeItemAtPath: guardPath error: NULL];
	MADRefreshPruneSupersededGenerationFiles(directory, protectedIdentifiers);
	for (NSString *suffix in suffixes) {
		XCTAssertFalse([fileManager fileExistsAtPath: [directoryPath stringByAppendingPathComponent:
			[oldID stringByAppendingString: suffix]]],
			@"an unreferenced generation's %@ companion is pruned", suffix);
		XCTAssertTrue([fileManager fileExistsAtPath: [directoryPath stringByAppendingPathComponent:
			[keepID stringByAppendingString: suffix]]],
			@"a protected generation's %@ companion is kept", suffix);
	}
	XCTAssertTrue([fileManager fileExistsAtPath: [directoryPath stringByAppendingPathComponent: @"foreign-notes.maddb-journal"]],
		@"a foreign journal is not pruned");
	[fileManager removeItemAtURL: directory error: NULL];
}

#pragma mark - Container header versions

- (void)testContainerHeaderAcceptsVersionOneZero {
	NSError *error = nil;
	uint8_t header[16] = { 'M','A','D','F','I','L','E',0, 1,0, 0,0, 0,0,0,0 };
	XCTAssertTrue(MADFileFormatHeaderIsSupported(header, sizeof(header), &error));
	XCTAssertNil(error);
}

- (void)testContainerHeaderAcceptsVersionOneOne {
	NSError *error = nil;
	uint8_t header[16] = { 'M','A','D','F','I','L','E',0, 1,0, 1,0, 0,0,0,0 };
	XCTAssertTrue(MADFileFormatHeaderIsSupported(header, sizeof(header), &error));
	XCTAssertNil(error);
}

- (void)testContainerHeaderRefusesANewerMajor {
	NSError *error = nil;
	uint8_t header[16] = { 'M','A','D','F','I','L','E',0, 2,0, 0,0, 0,0,0,0 };
	XCTAssertFalse(MADFileFormatHeaderIsSupported(header, sizeof(header), &error));
	XCTAssertEqualObjects(error.domain, MADFileFormatErrorDomain);
	XCTAssertTrue([error.localizedDescription containsString:@"Upgrade"]);
}

- (void)testContainerHeaderRefusesANewerMinor {
	NSError *error = nil;
	uint8_t header[16] = { 'M','A','D','F','I','L','E',0, 1,0, 2,0, 0,0,0,0 };
	XCTAssertFalse(MADFileFormatHeaderIsSupported(header, sizeof(header), &error));
	XCTAssertEqualObjects(error.domain, MADFileFormatErrorDomain);
}

- (void)testContainerHeaderTreatsNoMagicAsLegacy {
	uint8_t bytes[16] = { 0 };
	XCTAssertTrue(MADFileFormatHeaderIsSupported(bytes, sizeof(bytes), NULL));
}

@end
