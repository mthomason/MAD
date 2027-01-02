//
//  MADURLFactoryTests.m
//  MADFoundationTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  MADURLFactory is the pure location resolver for MAD-managed locations:
//  calculating a location never creates, prepares or deletes anything.  These
//  tests cover the platform roots, the full-document thumbnail key, the single
//  unified filename suggestion, atomic reservations and owner-private
//  preparation by the caller.
//

#import <XCTest/XCTest.h>

#import <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIScreen.h>
#elif TARGET_OS_OSX
#import <AppKit/NSScreen.h>
#endif

#import <MADFoundation/MADApplication.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/MADPrivateStorage.h>
#import <MADFoundation/MADFileSystemPath.h>
#include <sys/stat.h>
#include <unistd.h>

@interface MADURLFactoryTests : XCTestCase

@property (nonatomic, strong) NSMutableArray<NSURL *> *createdDirectories;
@property (nonatomic, strong) NSMutableArray<NSURL *> *scratchDirectories;

@end

@implementation MADURLFactoryTests

- (void)setUp {
	[super setUp];
	self.createdDirectories = [NSMutableArray array];
	self.scratchDirectories = [NSMutableArray array];
}

- (void)tearDown {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	for (NSURL *url in self.createdDirectories) {
		[fileManager removeItemAtURL:url error:NULL];
	}
	for (NSURL *url in self.scratchDirectories) {
		[fileManager removeItemAtURL:url error:NULL];
	}
	self.createdDirectories = nil;
	self.scratchDirectories = nil;
	[super tearDown];
}

- (NSURL *)scratchDirectory {
	NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]
							isDirectory:YES];
	[[NSFileManager defaultManager] createDirectoryAtURL:url withIntermediateDirectories:YES attributes:nil error:NULL];
	[self.scratchDirectories addObject:url];
	return url;
}

- (NSString *)hashName:(NSString *)string {
	return [NSString stringWithFormat:@"%lu", (unsigned long)string.hash];
}

- (BOOL)isRetinaDisplay {
#if TARGET_OS_IPHONE
	return [UIScreen mainScreen].scale > 1.0;
#elif TARGET_OS_OSX
	NSScreen *screen = [NSScreen mainScreen];
	return screen ? (screen.backingScaleFactor > 1.0) : YES;
#else
	return YES;
#endif
}

#pragma mark - Base directories

- (void)testLocalTemporaryDirectory {
	NSURL *url = [MADURLFactory newURLLocalTemporaryDirectory];
	XCTAssertTrue(url.isFileURL);
	XCTAssertTrue(url.hasDirectoryPath);
	XCTAssertEqualObjects(url.path.stringByStandardizingPath,
						  NSTemporaryDirectory().stringByStandardizingPath);
#if !TARGET_OS_IPHONE
	// In the iOS sandbox NSHomeDirectory()/tmp *is* the platform temporary
	// directory; only macOS has the literal ~/tmp legacy location.
	XCTAssertNotEqualObjects(url.path, [NSHomeDirectory() stringByAppendingPathComponent:@"tmp"]);
#endif
}

- (void)testLocalCacheDirectoryIsStable {
	NSURL *first = [MADURLFactory newURLForLocalCacheDirectory];
	NSURL *second = [MADURLFactory newURLForLocalCacheDirectory];
	XCTAssertNotNil(first);
	XCTAssertTrue(first.isFileURL);
	XCTAssertEqualObjects(first.path, second.path);
	XCTAssertTrue([first.path containsString:@"Library/Caches"]);
}

- (void)testLocalDocumentsDirectory {
	NSURL *url = [MADURLFactory newURLForLocalDocumentsDirectory];
	XCTAssertNotNil(url);
	XCTAssertTrue([url.path hasSuffix:@"Documents"]);
}

#pragma mark - Group container

- (void)testDocumentsDirectoryForGroupIdentifier {
	NSString *group = [MADApplication groupIdentifier];
#if defined(__APPLE__) && TARGET_OS_IPHONE
	NSURL *container = [[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:group];
	if (container == nil) {
		XCTAssertThrows([MADURLFactory newURLLocalDocumentsDirectoryForGroupIdentifier:group]);
		XCTAssertThrows([MADURLFactory newURLLocalDocumentWithName:@"Report" extention:@"mad" fileGroup:group]);
		return;
	}
	NSURL *documents = [MADURLFactory newURLLocalDocumentsDirectoryForGroupIdentifier:group];
	XCTAssertTrue([documents.path hasPrefix:container.path]);
	XCTAssertEqualObjects(documents.lastPathComponent, @"Documents");
	NSURL *document = [MADURLFactory newURLLocalDocumentWithName:@"Report" extention:@"mad" fileGroup:group];
	XCTAssertEqualObjects(document.lastPathComponent, @"Report.mad");
	XCTAssertEqualObjects(document.URLByDeletingLastPathComponent.path, documents.path);
#else
	NSURL *documents = [MADURLFactory newURLLocalDocumentsDirectoryForGroupIdentifier:group];
	XCTAssertEqualObjects(documents.path, [MADURLFactory newURLForLocalDocumentsDirectory].path);
	NSURL *document = [MADURLFactory newURLLocalDocumentWithName:@"Report" extention:@"mad" fileGroup:group];
	XCTAssertEqualObjects(document.lastPathComponent, @"Report.mad");
	XCTAssertEqualObjects(document.URLByDeletingLastPathComponent.path, documents.path);
#endif
}

#pragma mark - Cache namespaces

- (void)testCacheDirectoryNamedIsPureAndCallerPrepared {
	NSURL *url = [MADURLFactory newURLForLocalCacheDirectoryNamed:@"MADURLFactoryTests-pure"];
	XCTAssertNotNil(url);
	XCTAssertTrue(url.isFileURL);
	XCTAssertEqualObjects(url.lastPathComponent, @"MADURLFactoryTests-pure");
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:url.path],
				   @"location lookup must not create the directory");

	NSError *error = nil;
	XCTAssertTrue([MADPrivateStorage prepareManagedDirectoryAtURL:url createIfMissing:YES error:&error], @"%@", error);
	[self.createdDirectories addObject:url];
	XCTAssertTrue([MADPrivateStorage managedDirectoryIsPrivateAtURL:url]);
	NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:url.path error:NULL];
	XCTAssertEqual(([attributes[NSFilePosixPermissions] unsignedShortValue] & 0077), 0);
}

- (void)testCacheFilesDirectoryIsKeyedByFilenameHash {
	NSString *filename = @"MADURLFactoryTests.mad";
	NSURL *url = [MADURLFactory newURLCacheFilesDirectoryForFilename:filename];
	XCTAssertNotNil(url);
	XCTAssertEqualObjects(url.lastPathComponent, [self hashName:filename]);
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:url.path]);
}

- (void)testCacheNamespacesAreOwnerPrivateIncludingGroupFallback {
	NSString *handle = [NSString stringWithFormat:@"MADURLFactoryTests-private-%@", NSUUID.UUID.UUIDString];
	NSURL *named = [MADURLFactory newURLForLocalCacheDirectoryNamed:handle];
	NSError *error = nil;
	XCTAssertTrue([MADPrivateStorage prepareManagedDirectoryAtURL:named createIfMissing:YES error:&error], @"%@", error);
	[self.createdDirectories addObject:named];
	XCTAssertTrue([MADPrivateStorage managedDirectoryIsPrivateAtURL:named]);
#if defined(__APPLE__) && TARGET_OS_IPHONE
	NSString *group = [MADApplication groupIdentifier];
	NSURL *container = [[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:group];
	if (container != nil) {
		NSURL *cacheRoot = [MADURLFactory newURLForLocalCacheDirectoryForGroupIdentifier:group];
		XCTAssertTrue([MADPrivateStorage prepareManagedDirectoryAtURL:cacheRoot createIfMissing:YES error:&error], @"%@", error);
		[self.createdDirectories addObject:cacheRoot];
		XCTAssertTrue([MADPrivateStorage managedDirectoryIsPrivateAtURL:cacheRoot]);
		NSURL *groupNamespace = [MADURLFactory newURLForLocalCacheDirectoryForGroupIdentifier:group handle:handle];
		[self.createdDirectories addObject:groupNamespace];
		XCTAssertTrue([groupNamespace.path hasPrefix:cacheRoot.path]);
		XCTAssertTrue([MADPrivateStorage prepareManagedDirectoryAtURL:groupNamespace createIfMissing:YES error:&error], @"%@", error);
		XCTAssertTrue([MADPrivateStorage managedDirectoryIsPrivateAtURL:groupNamespace]);
	}
#else
	NSURL *groupNamespace = [MADURLFactory newURLForLocalCacheDirectoryForGroupIdentifier:[MADApplication groupIdentifier]
																				   handle:handle];
	XCTAssertNotNil(groupNamespace);
	XCTAssertEqualObjects(groupNamespace.URLByDeletingLastPathComponent.path,
						  [MADURLFactory newURLForLocalCacheDirectory].path);
#endif
}

#pragma mark - Thumbnails

- (void)testThumbnailIsKeyedByFullDocumentIdentity {
	NSURL *first = [NSURL fileURLWithPath:@"/tmp/A/My Report.mad"];
	NSURL *second = [NSURL fileURLWithPath:@"/tmp/B/My Report.mad"];
	NSURL *firstThumbnail = [MADURLFactory newURLThumbnailForURL:first];
	NSURL *secondThumbnail = [MADURLFactory newURLThumbnailForURL:second];
	XCTAssertNotNil(firstThumbnail);
	XCTAssertNotNil(secondThumbnail);
	XCTAssertEqualObjects(firstThumbnail.path,
						  [MADURLFactory newURLThumbnailForURL:first].path);
	XCTAssertNotEqualObjects(firstThumbnail.path, secondThumbnail.path);
	NSString *expectedName = [self isRetinaDisplay] ? @"My Report@2x.png" : @"My Report.png";
	XCTAssertEqualObjects(firstThumbnail.lastPathComponent, expectedName);
	XCTAssertTrue([firstThumbnail.URLByDeletingLastPathComponent.lastPathComponent hasPrefix:@"mad-thumb-"]);
}

- (void)testThumbnailPreservesCaseDistinctions {
	NSURL *lower = [NSURL fileURLWithPath:@"/tmp/Case/report.mad"];
	NSURL *upper = [NSURL fileURLWithPath:@"/tmp/Case/Report.mad"];
	XCTAssertNotEqualObjects([MADURLFactory newURLThumbnailForURL:lower].path,
							 [MADURLFactory newURLThumbnailForURL:upper].path);
}

#pragma mark - Unique suggestions and reservations

- (void)testUniqueFilenameForURLWhenFree {
	NSURL *directory = [self scratchDirectory];
	NSURL *original = [directory URLByAppendingPathComponent:@"Report.mad"];
	NSURL *unique = [MADURLFactory newURLWithUniqueFilenameForURL:original];
	XCTAssertEqualObjects(unique, original);
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:original.path]);
}

- (void)testUniqueFilenameForURLSkipsExistingFiles {
	NSURL *directory = [self scratchDirectory];
	NSURL *original = [directory URLByAppendingPathComponent:@"Report.mad"];
	[[NSFileManager defaultManager] createFileAtPath:original.path contents:[NSData data] attributes:nil];
	NSURL *first = [MADURLFactory newURLWithUniqueFilenameForURL:original];
	XCTAssertEqualObjects(first.lastPathComponent, @"Report 1.mad");
	NSURL *occupied = [directory URLByAppendingPathComponent:@"Report 1.mad"];
	[[NSFileManager defaultManager] createFileAtPath:occupied.path contents:[NSData data] attributes:nil];
	NSURL *second = [MADURLFactory newURLWithUniqueFilenameForURL:original];
	XCTAssertEqualObjects(second.lastPathComponent, @"Report 2.mad");
}

- (void)testReserveUniqueFileDoesNotOverwriteSibling {
	NSURL *directory = [self scratchDirectory];
	NSURL *desired = [directory URLByAppendingPathComponent:@"Report.mad"];
	NSData *sentinel = [@"keep" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertTrue([sentinel writeToURL:desired options:NSDataWritingAtomic error:NULL]);
	NSError *error = nil;
	NSURL *reserved = [MADURLFactory reserveUniqueFileURLForDesiredURL:desired error:&error];
	XCTAssertNotNil(reserved, @"%@", error);
	XCTAssertEqualObjects(reserved.lastPathComponent, @"Report 1.mad");
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:reserved.path]);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:desired], sentinel);
}

- (void)testReserveExactFileCreatesOnceAndRefusesExisting {
	NSURL *directory = [self scratchDirectory];
	NSURL *desired = [directory URLByAppendingPathComponent:@"Exact.mad"];
	NSError *error = nil;
	NSURL *reserved = [MADURLFactory reserveFileURLForDesiredURL:desired error:&error];
	XCTAssertNotNil(reserved, @"%@", error);
	XCTAssertEqualObjects(reserved.path, desired.path);
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:desired.path]);
	NSData *sentinel = [@"exact-sentinel" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertTrue([sentinel writeToURL:desired options:NSDataWritingAtomic error:NULL]);
	error = nil;
	XCTAssertNil([MADURLFactory reserveFileURLForDesiredURL:desired error:&error]);
	XCTAssertEqualObjects(error.domain, MADURLFactoryErrorDomain);
	XCTAssertEqual(error.code, MADURLFactoryErrorAlreadyExists);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:desired], sentinel);
}

- (void)testConcurrentExactReservationsOnlyOneSucceeds {
	NSURL *directory = [self scratchDirectory];
	NSURL *desired = [directory URLByAppendingPathComponent:@"Exact.mad"];
	dispatch_group_t group = dispatch_group_create();
	dispatch_queue_t queue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
	NSMutableArray<NSNumber *> *results = [NSMutableArray array];
	NSLock *lock = [[NSLock alloc] init];
	for (NSUInteger i = 0; i < 8; i++) {
		dispatch_group_async(group, queue, ^{
			NSError *error = nil;
			NSURL *reserved = [MADURLFactory reserveFileURLForDesiredURL:desired error:&error];
			[lock lock];
			[results addObject:@(reserved != nil ? 1 : (error.code == MADURLFactoryErrorAlreadyExists ? 2 : 0))];
			[lock unlock];
		});
	}
	dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
	NSUInteger successes = 0, existed = 0;
	for (NSNumber *result in results) {
		if (result.integerValue == 1) successes++;
		else if (result.integerValue == 2) existed++;
	}
	XCTAssertEqual(successes, (NSUInteger)1);
	XCTAssertEqual(existed, (NSUInteger)7);
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath:desired.path]);
}

- (void)testTemporaryRootPredicateExcludesLegacyHomeTmp {
	NSURL *temporary = [MADURLFactory newURLLocalTemporaryDirectory];
	XCTAssertTrue([MADURLFactory isPathUnderTemporaryRoot:temporary.path]);
	XCTAssertTrue([MADURLFactory isPathUnderTemporaryRoot:[temporary.path stringByAppendingPathComponent:@"mad-child"]]);
	NSString *legacy = [[NSHomeDirectory() stringByAppendingPathComponent:@"tmp"] stringByStandardizingPath];
	if (![legacy isEqualToString:temporary.path.stringByStandardizingPath]) {
		XCTAssertFalse([MADURLFactory isPathUnderTemporaryRoot:legacy]);
	}
}

#pragma mark - Purpose-specific naming and long-path boundary

- (void)testPurposeSpecificNamingPolicy {
	NSURL *root = [MADURLFactory newURLLocalTemporaryDirectory];
	NSURL *dir = [MADURLFactory newURLForTemporaryDirectoryWithPurpose:@"Run_Test" identifier:@"ABC-123"];
	XCTAssertEqualObjects(dir.lastPathComponent, @"mad-run-test-ABC-123");
	XCTAssertEqualObjects(dir.URLByDeletingLastPathComponent.path.stringByStandardizingPath,
						  root.path.stringByStandardizingPath);
	XCTAssertNil([MADURLFactory newURLForTemporaryDirectoryWithPurpose:@"" identifier:@"x"]);
	XCTAssertNil([MADURLFactory newURLForTemporaryDirectoryWithPurpose:@"ok" identifier:@"../x"]);
	XCTAssertEqualObjects([MADURLFactory newURLForTemporaryFileWithPurpose:@"layout-verify" identifier:@"ABC" pathExtension:@"json"].lastPathComponent,
						  @"mad-layout-verify-ABC.json");
	XCTAssertEqualObjects([MADURLFactory newURLForSessionCacheDirectoryWithIdentifier:@"ABC"].lastPathComponent, @"mad-session-ABC");
	XCTAssertTrue([MADURLFactory isTemporarySessionCacheDirectoryURL:[MADURLFactory newURLForSessionCacheDirectoryWithIdentifier:@"ABC"]]);
	XCTAssertEqualObjects([MADURLFactory newURLForVerifiedSnapshotDirectoryWithIdentifier:@"abc"].lastPathComponent, @"mad-verified-abc");
	XCTAssertEqualObjects([MADURLFactory newURLForVerifiedTrustBundleDirectoryWithIdentifier:@"abc"].lastPathComponent, @"mad-verified-ca-abc");
	XCTAssertTrue([MADURLFactory isVerifiedTrustBundleDirectoryURL:[MADURLFactory newURLForVerifiedTrustBundleDirectoryWithIdentifier:@"abc"]]);
	XCTAssertEqualObjects([MADURLFactory newURLForPDFPreviewFile].lastPathComponent, @"preview.pdf");
	XCTAssertEqualObjects([MADURLFactory layoutCacheFileNameWithIdentifier:42 side:@"ih" sizeText:@"{612, 792}" generation:nil],
						  @"42ih{612, 792}");
	XCTAssertEqualObjects([MADURLFactory layoutCacheFileNameWithIdentifier:42 side:@"lh" sizeText:@"{612, 792}" generation:@"gen"],
						  @"42lh{612, 792}_gen");
	XCTAssertEqualObjects([MADURLFactory layoutCacheVersionedFileNameWithBaseIdentifier:@"base" identityDigest:@"abc"],
						  @"base_v2_abc.madac");
	XCTAssertEqualObjects([MADURLFactory resultRowFileNameWithGeneration:@"g"], @"g.maddb");
	XCTAssertEqualObjects([MADURLFactory resultColumnMapFileNameWithGeneration:@"g"], @"g.mdcache");
	XCTAssertEqualObjects([MADURLFactory resultTelemetryFileNameWithGeneration:@"g"], @"g.telemetry.json");
	XCTAssertEqualObjects([MADURLFactory publicationManifestFileName], @"generation.json");
	XCTAssertEqualObjects([MADURLFactory publicationFormatFileName], @"publication-format.json");
	XCTAssertEqualObjects([MADURLFactory publicationLockFileName], @".publication.lock");
	XCTAssertEqualObjects([MADURLFactory publicationStageLeaseFileNameWithGeneration:@"g"], @".mad-stage-g");
	XCTAssertEqualObjects([MADURLFactory publicationPinFileNameWithGeneration:@"g" processIdentifier:12 owner:@"o"], @".mad-serve-pin-g-12-o");
	XCTAssertEqualObjects([MADURLFactory publicationStableStagingFileNameWithGeneration:@"g" identifier:@"i"], @".mad-stable-g-i.tmp");
	XCTAssertEqualObjects([MADURLFactory publicationReceiptStagingFileNameWithPublicationIdentifier:@"p" processIdentifier:7], @".mad-receipt-p-7.tmp");
	XCTAssertEqualObjects([MADURLFactory privateStorageStagingFileNameWithIdentifier:@"ABC"], @".mad-private-abc.tmp");
	XCTAssertEqualObjects([MADURLFactory fileReservationStagingFileNameWithIdentifier:@"ABC"], @".mad-file-stage-ABC.tmp");
	XCTAssertEqualObjects([MADURLFactory credentialSecretFileNameForSourceName:@"MySQL.employees"], @"mad-MySQL-employees-v1");
	XCTAssertEqualObjects([MADURLFactory recoveryCheckpointFileNameWithSequence:3], @"checkpoint-3.mad");
	XCTAssertEqualObjects([MADURLFactory recoveryCheckpointStagingFileNameWithIdentifier:@"x"], @".checkpoint-x.mad");
	XCTAssertEqualObjects([MADURLFactory cliLegacyStoreFileName], @"analyitics");
	XCTAssertEqualObjects([MADURLFactory additionalContentDirectoryName], @"AdditionalContent");
}

- (void)testStagingSiblingAndExportNamingPolicy {
	NSURL *destination = [[MADURLFactory newURLLocalTemporaryDirectory] URLByAppendingPathComponent:@"Report.mad" isDirectory:NO];
	XCTAssertEqualObjects([MADURLFactory newStagingSiblingURLBesideURL:destination purpose:MADStagingSiblingPurposeDocumentBuild identifier:@"T"].lastPathComponent,
						  @".mad-build-T.mad");
	XCTAssertEqualObjects([MADURLFactory newStagingSiblingURLBesideURL:destination purpose:MADStagingSiblingPurposeDocumentApply identifier:@"T"].lastPathComponent,
						  @".mad-apply-T.mad");
	XCTAssertEqualObjects([MADURLFactory newStagingSiblingURLBesideURL:destination purpose:MADStagingSiblingPurposeDocumentCreate identifier:@"T"].lastPathComponent,
						  @".mad-create-T.mad");
	XCTAssertEqualObjects([MADURLFactory newStagingSiblingURLBesideURL:destination purpose:MADStagingSiblingPurposeDocumentRun identifier:@"T"].lastPathComponent,
						  @".mad-run-T.part");
	XCTAssertEqualObjects([MADURLFactory newStagingSiblingURLBesideURL:destination purpose:MADStagingSiblingPurposePDFExport identifier:@"T"].lastPathComponent,
						  @".mad-pdf-T.part");
	XCTAssertEqualObjects([MADURLFactory newStagingSiblingURLBesideURL:destination purpose:MADStagingSiblingPurposeAtomicWrite identifier:@"T"].lastPathComponent,
						  @".mad-write-T.tmp");
	XCTAssertNil([MADURLFactory newStagingSiblingURLBesideURL:destination purpose:(MADStagingSiblingPurpose)999 identifier:@"T"]);
	NSString *name = [MADURLFactory exportStagingFileNameWithIdentifier:@"0123456789abcdef" processIdentifier:1234 processStartToken:@"ABCDEF0123456789"];
	XCTAssertEqualObjects(name, @".mad-export-1234-abcdef01-0123456789abcdef.part");
	XCTAssertLessThanOrEqual(name.length, (NSUInteger)50);
	long long pid = 0;
	NSString *token = nil;
	XCTAssertTrue([MADURLFactory parseExportStagingFileName:name processIdentifier:&pid processStartToken:&token]);
	XCTAssertEqual(pid, (long long)1234);
	XCTAssertEqualObjects(token, @"abcdef01");
	NSString *legacy = @".mad-export-12345678-1234-5678-9abc-def012345678-4321-0123456789abcdef.part";
	XCTAssertTrue([MADURLFactory parseExportStagingFileName:legacy processIdentifier:&pid processStartToken:&token]);
	XCTAssertEqual(pid, (long long)4321);
	XCTAssertEqualObjects(token, @"0123456789abcdef");
	XCTAssertFalse([MADURLFactory parseExportStagingFileName:@".mad-export-unrelated.part" processIdentifier:&pid processStartToken:&token]);
	XCTAssertFalse([MADURLFactory parseExportStagingFileName:@".mad-pdf-unrelated.part" processIdentifier:&pid processStartToken:&token]);
}

- (void)testFileSystemBoundaryOperationsAtDeepPath {
	NSURL *root = [self scratchDirectory];
	NSMutableString *deep = [root.path mutableCopy];
	for (int i = 0; i < 8; i++) {
		[deep appendString:@"/segment with space ü 日本 😀 0123456789"];
	}
	XCTAssertGreaterThan(deep.length, (NSUInteger)300);
	NSError *error = nil;
	XCTAssertTrue(MADFileSystemCreateDirectoryAtPath(deep, YES, nil, &error));
	BOOL isDirectory = NO;
	XCTAssertTrue(MADFileSystemPathExists(deep, &isDirectory) && isDirectory);
	NSString *file = [deep stringByAppendingPathComponent:@"data ü 日本.txt"];
	NSData *data = [@"hello-long-path" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertTrue(MADFileSystemWriteDataToPath(file, data, &error));
	XCTAssertTrue(MADFileSystemPathIsWritable(file));
	XCTAssertFalse(MADFileSystemPathIsWritable([deep stringByAppendingPathComponent:@"missing.bin"]));
	XCTAssertEqualObjects(MADFileSystemReadDataAtPath(file, &error), data);
	XCTAssertTrue(MADFileSystemContentsOfDirectoryAtPath(deep, &error).count == 1);
	NSArray<NSString *> *subpaths = MADFileSystemSubpathsAtPath(deep);
	XCTAssertEqual(subpaths.count, (NSUInteger)1);
	XCTAssertEqualObjects(subpaths.firstObject.pathExtension, @"txt");
	NSData *replacement = [@"replacement" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertTrue(MADFileSystemWriteDataAtomicallyToPath(file, replacement, &error));
	XCTAssertEqualObjects(MADFileSystemReadDataAtPath(file, NULL), replacement);
	NSString *exclusiveSource = [deep stringByAppendingPathComponent:@"exclusive-src.bin"];
	NSString *exclusiveDest = [deep stringByAppendingPathComponent:@"exclusive-dst.bin"];
	NSData *exclusivePayload = [@"exclusive payload" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertTrue(MADFileSystemWriteDataToPath(exclusiveSource, exclusivePayload, &error));
	XCTAssertTrue(MADFileSystemPublishFileExclusivelyFromPath(exclusiveSource, exclusiveDest, &error));
	XCTAssertFalse(MADFileSystemPathExists(exclusiveSource, NULL));
	XCTAssertEqualObjects(MADFileSystemReadDataAtPath(exclusiveDest, NULL), exclusivePayload);
	NSString *exclusiveSecond = [deep stringByAppendingPathComponent:@"exclusive-second.bin"];
	NSData *exclusiveOther = [@"other payload" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertTrue(MADFileSystemWriteDataToPath(exclusiveSecond, exclusiveOther, &error));
	NSError *publishError = nil;
	XCTAssertFalse(MADFileSystemPublishFileExclusivelyFromPath(exclusiveSecond, exclusiveDest, &publishError));
	XCTAssertEqual(publishError.code, (NSInteger)516);
	XCTAssertEqualObjects(MADFileSystemReadDataAtPath(exclusiveSecond, NULL), exclusiveOther);
	XCTAssertEqualObjects(MADFileSystemReadDataAtPath(exclusiveDest, NULL), exclusivePayload);
	XCTAssertTrue(MADFileSystemRemoveItemAtPath(deep, &error));
	XCTAssertFalse(MADFileSystemPathExists(deep, NULL));
	XCTAssertEqualObjects(MADFileSystemNativePath(@"/tmp/x"), @"/tmp/x");
	XCTAssertEqualObjects(MADFileSystemLogicalPath(@"relative/x"), @"relative/x");
}


- (void)testAtomicWritePrivacyPermissionsFailureAndStagingCleanup {
	NSURL *dir = [self scratchDirectory];
	NSString *dirPath = dir.path;
	NSString *destDir = [dirPath stringByAppendingPathComponent:@"destination-dir"];
	NSError *error = nil;
	XCTAssertTrue([[NSFileManager defaultManager] createDirectoryAtPath:destDir withIntermediateDirectories:YES attributes:nil error:NULL]);
	NSString *inside = [destDir stringByAppendingPathComponent:@"sentinel.txt"];
	NSData *sentinel = [@"sentinel-bytes" dataUsingEncoding:NSUTF8StringEncoding];
	NSData *replacement = [@"replacement-bytes" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertTrue(MADFileSystemWriteDataToPath(inside, sentinel, &error));
	XCTAssertFalse(MADFileSystemWriteDataAtomicallyToPath(destDir, replacement, &error));
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(MADFileSystemReadDataAtPath(inside, NULL), sentinel);
	for (NSString *name in MADFileSystemContentsOfDirectoryAtPath(dirPath, NULL) ?: @[]) {
		XCTAssertFalse([name hasPrefix:@".mad-write-"], @"failed atomic write left staging %@", name);
	}

	mode_t savedMask = umask(0000);
	struct stat st;
	NSString *ordinaryNew = [dirPath stringByAppendingPathComponent:@"ordinary-new.bin"];
	NSString *privateNew = [dirPath stringByAppendingPathComponent:@"private-new.bin"];
	XCTAssertTrue(MADFileSystemWriteDataAtomicallyToPath(ordinaryNew, replacement, &error));
	XCTAssertEqual(stat(ordinaryNew.fileSystemRepresentation, &st) == 0 ? (st.st_mode & 0777) : 0, 0666);
	XCTAssertTrue(MADFileSystemWriteDataAtomicallyToPathWithPrivacy(privateNew, replacement,
																 MADFileSystemWritePrivacyOwnerOnly, &error));
	XCTAssertEqual(stat(privateNew.fileSystemRepresentation, &st) == 0 ? (st.st_mode & 0777) : 0, 0600);
	NSString *existing = [dirPath stringByAppendingPathComponent:@"existing.bin"];
	XCTAssertTrue(MADFileSystemWriteDataToPath(existing, sentinel, &error));
	XCTAssertEqual(chmod(existing.fileSystemRepresentation, 0600), 0);
	umask(0022);
	XCTAssertTrue(MADFileSystemWriteDataAtomicallyToPath(existing, replacement, &error));
	XCTAssertEqual(stat(existing.fileSystemRepresentation, &st) == 0 ? (st.st_mode & 0777) : 0, 0600);
	XCTAssertEqual(chmod(existing.fileSystemRepresentation, 0666), 0);
	umask(0000);
	// Ordinary replacement preserves access permissions through 0777 under a
	// restrictive umask while deliberately discarding special bits from the
	// newly generated content.
	XCTAssertEqual(chmod(existing.fileSystemRepresentation, 07777), 0);
	umask(0077);
	XCTAssertTrue(MADFileSystemWriteDataAtomicallyToPath(existing, replacement, &error));
	XCTAssertEqual(stat(existing.fileSystemRepresentation, &st) == 0 ? (st.st_mode & 07777) : 0, 0777);
	XCTAssertEqual(chmod(existing.fileSystemRepresentation, 04700), 0);
	XCTAssertTrue(MADFileSystemWriteDataAtomicallyToPath(existing, sentinel, &error));
	XCTAssertEqual(stat(existing.fileSystemRepresentation, &st) == 0 ? (st.st_mode & 07777) : 0, 0700);
	XCTAssertEqual(chmod(existing.fileSystemRepresentation, 0666), 0);
	umask(0000);
	XCTAssertTrue(MADFileSystemWriteDataAtomicallyToPathWithPrivacy(existing, sentinel,
																 MADFileSystemWritePrivacyOwnerOnly, &error));
	XCTAssertEqual(stat(existing.fileSystemRepresentation, &st) == 0 ? (st.st_mode & 0777) : 0, 0600);
	umask(savedMask);
	for (NSString *name in MADFileSystemContentsOfDirectoryAtPath(dirPath, NULL) ?: @[]) {
		XCTAssertFalse([name hasPrefix:@".mad-write-"], @"successful atomic write left staging %@", name);
	}
}

- (void)testExclusivePublishConcurrencyAndOwnedStagingReplacement {
	NSURL *dir = [self scratchDirectory];
	NSString *dirPath = dir.path;
	NSString *dest = [dirPath stringByAppendingPathComponent:@"exclusive-shared.bin"];
	const size_t workers = 8;
	__block NSInteger wins = 0;
	__block NSInteger conflicts = 0;
	dispatch_queue_t queue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
	dispatch_group_t group = dispatch_group_create();
	for (size_t i = 0; i < workers; i++) {
		dispatch_group_async(group, queue, ^{
			NSString *source = [dirPath stringByAppendingPathComponent:
				[NSString stringWithFormat:@"exclusive-worker-%zu.bin", i]];
			NSData *payload = [[NSString stringWithFormat:@"payload-%zu", i] dataUsingEncoding:NSUTF8StringEncoding];
			NSError *workerError = nil;
			BOOL published = MADFileSystemWriteDataToPath(source, payload, &workerError) &&
				MADFileSystemPublishFileExclusivelyFromPath(source, dest, &workerError);
			@synchronized (dir) {
				if (published) wins++;
				else if (workerError != nil && workerError.code == 516) conflicts++;
			}
		});
	}
	dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
#if !OS_OBJECT_USE_OBJC
	dispatch_release(group);
#endif
	XCTAssertEqual(wins, (NSInteger)1);
	XCTAssertEqual(conflicts, (NSInteger)(workers - 1));
	XCTAssertNotNil(MADFileSystemReadDataAtPath(dest, NULL));

	NSString *ownedPath = [dirPath stringByAppendingPathComponent:@"owned-staging.tmp"];
	NSError *error = nil;
	MADFileSystemOwnedFile *owned = [MADFileSystemOwnedFile createExclusiveEmptyFileAtPath:ownedPath
																				 privacy:MADFileSystemWritePrivacyOrdinary
																				   error:&error];
	XCTAssertNotNil(owned);
	NSString *replacementPath = [dirPath stringByAppendingPathComponent:@"replacement.bin"];
	NSData *replacementData = [@"intervening replacement" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertTrue(MADFileSystemWriteDataToPath(replacementPath, replacementData, &error));
	XCTAssertEqual(rename(replacementPath.fileSystemRepresentation, ownedPath.fileSystemRepresentation), 0);
	XCTAssertFalse([owned removeOwnedFileWithError:&error]);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(MADFileSystemReadDataAtPath(ownedPath, NULL), replacementData);
	[owned close];
}

- (void)testOwnedStagingFileCleanupAndExclusiveCreation {
	NSURL *dir = [self scratchDirectory];
	NSString *path = [dir.path stringByAppendingPathComponent:@"owned.tmp"];
	NSError *error = nil;
	MADFileSystemOwnedFile *owned = [MADFileSystemOwnedFile createExclusiveEmptyFileAtPath:path
																				 privacy:MADFileSystemWritePrivacyOwnerOnly
																				   error:&error];
	XCTAssertNotNil(owned);
	NSError *duplicateError = nil;
	XCTAssertNil([MADFileSystemOwnedFile createExclusiveEmptyFileAtPath:path
															 privacy:MADFileSystemWritePrivacyOwnerOnly
															   error:&duplicateError]);
	XCTAssertEqual(duplicateError.code, (NSInteger)516);
	XCTAssertTrue([owned removeOwnedFileWithError:&error]);
	XCTAssertFalse(MADFileSystemPathExists(path, NULL));
	XCTAssertTrue([owned removeOwnedFileWithError:&error]);
}

@end
