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

@end
