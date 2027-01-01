//
//  MADFileUtilitiesTests.m
//  MADFileManagerTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Coverage for the active filesystem helpers on MADFileUtilities.  The
//  documentation-only and cached-file helpers were retired with their
//  basename-keyed namespace; this suite keeps the queue singleton and the
//  remove-completion error contract.
//

#import <XCTest/XCTest.h>

#import <MADFileManager/MADFileUtilities.h>

@interface MADFileUtilitiesTests : XCTestCase
@end

@implementation MADFileUtilitiesTests

- (void)testQueueIsSingleton {
	XCTAssertNotNil([MADFileUtilities queue]);
	XCTAssertEqual([MADFileUtilities queue], [MADFileUtilities queue]);
}

- (void)testRemoveMissingFileReportsAnError {
	// A missing file never reaches the file coordinator's accessor; the helper
	// must answer the error rather than leave the completion uncalled.
	NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
		[[NSUUID UUID].UUIDString stringByAppendingPathExtension:@"mad"]]];
	XCTestExpectation *expectation = [self expectationWithDescription:@"remove missing file"];

	[MADFileUtilities removeFileAtURL:url completion:^(NSError *error) {
		XCTAssertNotNil(error);
		XCTAssertEqualObjects(error.domain, NSCocoaErrorDomain);
		XCTAssertEqual(error.code, NSFileNoSuchFileError);
		[expectation fulfill];
	}];

	[self waitForExpectations:@[expectation] timeout:5.0];
}

- (void)testRemoveNilFileReportsAnError {
	XCTestExpectation *expectation = [self expectationWithDescription:@"remove nil file"];

	[MADFileUtilities removeFileAtURL:nil completion:^(NSError *error) {
		XCTAssertNotNil(error);
		XCTAssertEqualObjects(error.domain, NSCocoaErrorDomain);
		[expectation fulfill];
	}];

	[self waitForExpectations:@[expectation] timeout:5.0];
}


- (NSURL *)temporaryDirectory {
	NSURL *directory = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-fileutil-%@", NSUUID.UUID.UUIDString]] isDirectory:YES];
	[[NSFileManager defaultManager] createDirectoryAtURL:directory
							 withIntermediateDirectories:YES attributes:nil error:NULL];
	return directory;
}

- (void)testCreateFileAtURLRefusesExistingAndRetries {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = [self temporaryDirectory];
	NSURL *url = [directory URLByAppendingPathComponent:@"Exact.mad"];
	NSData *sentinel = [@"existing-document" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertTrue([sentinel writeToURL:url options:NSDataWritingAtomic error:NULL]);
	XCTestExpectation *refused = [self expectationWithDescription:@"existing exact create refused"];
	__block NSError *observedError = nil;
	[MADFileUtilities createFileAtURL:url completion:^(NSError *error) {
		observedError = error;
		[refused fulfill];
	}];
	[self waitForExpectations:@[refused] timeout:10.0];
	XCTAssertNotNil(observedError);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:url], sentinel);
	[manager removeItemAtURL:url error:NULL];

	XCTestExpectation *retried = [self expectationWithDescription:@"create retry"];
	__block NSError *retryError = nil;
	[MADFileUtilities createFileAtURL:url completion:^(NSError *error) {
		retryError = error;
		[retried fulfill];
	}];
	[self waitForExpectations:@[retried] timeout:10.0];
	XCTAssertNil(retryError);
	XCTAssertTrue([manager fileExistsAtPath:url.path]);
	[manager removeItemAtURL:directory error:NULL];
}

- (void)testConcurrentCreateFileAtURLOnlyOneWins {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = [self temporaryDirectory];
	NSURL *url = [directory URLByAppendingPathComponent:@"Concurrent.mad"];
	const NSUInteger workers = 4;
	NSMutableArray<XCTestExpectation *> *expectations = [NSMutableArray array];
	__block NSInteger successes = 0, failures = 0;
	NSLock *lock = [[NSLock alloc] init];
	for (NSUInteger i = 0; i < workers; i++) {
		XCTestExpectation *expectation = [self expectationWithDescription:@"create"];
		[expectations addObject:expectation];
		[MADFileUtilities createFileAtURL:url completion:^(NSError *error) {
			[lock lock];
			if (error == nil) successes++; else failures++;
			[lock unlock];
			[expectation fulfill];
		}];
	}
	[self waitForExpectations:expectations timeout:15.0];
	XCTAssertEqual(successes, (NSInteger)1);
	XCTAssertEqual(failures, (NSInteger)(workers - 1));
	XCTAssertTrue([manager fileExistsAtPath:url.path]);
	[manager removeItemAtURL:directory error:NULL];
}

- (void)testDuplicatePreservesSentinelAndHandlesConcurrentRequests {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = [self temporaryDirectory];
	NSURL *source = [directory URLByAppendingPathComponent:@"Report.mad"];
	NSData *sourceData = [@"source-document-bytes" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertTrue([sourceData writeToURL:source options:NSDataWritingAtomic error:NULL]);
	NSURL *sentinelURL = [directory URLByAppendingPathComponent:@"Report 1.mad"];
	NSData *sentinel = [@"duplicate-sentinel" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertTrue([sentinel writeToURL:sentinelURL options:NSDataWritingAtomic error:NULL]);
	const NSUInteger workers = 4;
	NSMutableArray<XCTestExpectation *> *expectations = [NSMutableArray array];
	NSMutableArray *results = [NSMutableArray array];
	NSLock *lock = [[NSLock alloc] init];
	for (NSUInteger i = 0; i < workers; i++) {
		XCTestExpectation *expectation = [self expectationWithDescription:@"duplicate"];
		[expectations addObject:expectation];
		[MADFileUtilities duplicateFileAtURL:source completion:^(NSURL *result, NSError *error) {
			[lock lock];
			[results addObject:result ?: (id)error];
			[lock unlock];
			[expectation fulfill];
		}];
	}
	[self waitForExpectations:expectations timeout:20.0];
	NSMutableSet *names = [NSMutableSet set];
	BOOL allValid = results.count == workers;
	for (id item in results) {
		if (![item isKindOfClass:[NSURL class]]) { allValid = NO; continue; }
		[names addObject:((NSURL *)item).lastPathComponent];
		if (![[NSData dataWithContentsOfURL:(NSURL *)item] isEqualToData:sourceData]) allValid = NO;
	}
	XCTAssertTrue(allValid);
	XCTAssertEqual(names.count, workers);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:sentinelURL], sentinel);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:source], sourceData);
	[manager removeItemAtURL:directory error:NULL];
}

- (void)testRenamePreservesSentinelAndHandlesConcurrentRequests {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = [self temporaryDirectory];
	NSURL *first = [directory URLByAppendingPathComponent:@"First.mad"];
	NSURL *second = [directory URLByAppendingPathComponent:@"Second.mad"];
	NSData *firstData = [@"first-document" dataUsingEncoding:NSUTF8StringEncoding];
	NSData *secondData = [@"second-document" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertTrue([firstData writeToURL:first options:NSDataWritingAtomic error:NULL]);
	XCTAssertTrue([secondData writeToURL:second options:NSDataWritingAtomic error:NULL]);
	NSURL *sentinelURL = [directory URLByAppendingPathComponent:@"Target.mad"];
	NSData *sentinel = [@"rename-sentinel" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertTrue([sentinel writeToURL:sentinelURL options:NSDataWritingAtomic error:NULL]);
	NSMutableArray *results = [NSMutableArray array];
	NSLock *lock = [[NSLock alloc] init];
	NSMutableArray<XCTestExpectation *> *expectations = [NSMutableArray array];
	for (NSURL *source in @[first, second]) {
		XCTestExpectation *expectation = [self expectationWithDescription:@"rename"];
		[expectations addObject:expectation];
		[MADFileUtilities renameFileAtURL:source toName:@"Target" completion:^(NSURL *sourceURL, NSURL *newURL, NSError *error) {
			[lock lock];
			[results addObject:@[sourceURL ?: (id)[NSNull null], newURL ?: (id)error]];
			[lock unlock];
			[expectation fulfill];
		}];
	}
	[self waitForExpectations:expectations timeout:20.0];
	NSMutableSet *newNames = [NSMutableSet set];
	NSMutableSet *contents = [NSMutableSet set];
	BOOL allRenamed = results.count == 2;
	for (NSArray *entry in results) {
		if (entry.count != 2 || ![entry[1] isKindOfClass:[NSURL class]]) { allRenamed = NO; continue; }
		NSURL *newURL = entry[1];
		[newNames addObject:newURL.lastPathComponent];
		NSData *bytes = [NSData dataWithContentsOfURL:newURL];
		if (bytes) [contents addObject:bytes];
		if ([manager fileExistsAtPath:((NSURL *)entry[0]).path]) allRenamed = NO;
	}
	NSMutableSet *expectedContents = [NSMutableSet setWithObjects:firstData, secondData, nil];
	XCTAssertTrue(allRenamed);
	XCTAssertEqual(newNames.count, (NSUInteger)2);
	XCTAssertEqualObjects(contents, expectedContents);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:sentinelURL], sentinel);
	[manager removeItemAtURL:directory error:NULL];
}

@end
