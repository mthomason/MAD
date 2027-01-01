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
#import <MADFoundation/MADURLFactory.h>
#include <sys/stat.h>

static NSArray<NSString *> *MADFileUtilitiesDirectoryNames(NSURL *directory) {
	NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:directory.path error:NULL] ?: @[];
	return [names sortedArrayUsingSelector:@selector(compare:)];
}

static BOOL MADFileUtilitiesHasStagingFile(NSURL *directory) {
	for (NSString *name in MADFileUtilitiesDirectoryNames(directory)) {
		if ([name hasPrefix:@".mad-file-stage-"]) return YES;
	}
	return NO;
}

static BOOL MADFileUtilitiesSameFileIdentity(NSURL *first, NSURL *second) {
	struct stat a, b;
	if (first.path.length == 0 || second.path.length == 0) return NO;
	if (stat(first.path.fileSystemRepresentation, &a) != 0) return NO;
	if (stat(second.path.fileSystemRepresentation, &b) != 0) return NO;
	return a.st_dev == b.st_dev && a.st_ino == b.st_ino;
}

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
	XCTAssertFalse(MADFileUtilitiesHasStagingFile(directory));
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
	XCTAssertFalse(MADFileUtilitiesHasStagingFile(directory));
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
	XCTAssertFalse(MADFileUtilitiesHasStagingFile(directory));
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
		NSURL *copyURL = (NSURL *)item;
		[names addObject:copyURL.lastPathComponent];
		if (![[NSData dataWithContentsOfURL:copyURL] isEqualToData:sourceData]) allValid = NO;
		if (MADFileUtilitiesSameFileIdentity(copyURL, source)) allValid = NO;
	}
	XCTAssertTrue(allValid);
	XCTAssertEqual(names.count, workers);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:sentinelURL], sentinel);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:source], sourceData);
	XCTAssertFalse(MADFileUtilitiesHasStagingFile(directory));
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

- (void)testDuplicateMissingSourceFailsWithoutRecreatingSource {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = [self temporaryDirectory];
	NSURL *source = [directory URLByAppendingPathComponent:@"Missing.mad"];
	XCTestExpectation *expectation = [self expectationWithDescription:@"missing source duplicate"];
	__block NSURL *result = nil;
	__block NSError *error = nil;
	[MADFileUtilities duplicateFileAtURL:source completion:^(NSURL *newURL, NSError *e) {
		result = newURL;
		error = e;
		[expectation fulfill];
	}];
	[self waitForExpectations:@[expectation] timeout:10.0];
	XCTAssertNil(result);
	XCTAssertNotNil(error);
	XCTAssertFalse([manager fileExistsAtPath:source.path]);
	XCTAssertEqualObjects(MADFileUtilitiesDirectoryNames(directory), @[]);
	[manager removeItemAtURL:directory error:NULL];
}

- (void)testDuplicateSourceRenamedAfterAcquisitionPreservesRenamedSource {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = [self temporaryDirectory];
	NSURL *source = [directory URLByAppendingPathComponent:@"Original.mad"];
	NSURL *renamed = [directory URLByAppendingPathComponent:@"Renamed.mad"];
	NSData *data = [@"acquisition-source-bytes" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertTrue([data writeToURL:source options:NSDataWritingAtomic error:NULL]);
	NSError *error = nil;
	MADFileReservation *reservation = [MADFileReservation reservationForDuplicateOfURL:source error:&error];
	XCTAssertNotNil(reservation, @"%@", error);
	XCTAssertTrue([manager moveItemAtURL:source toURL:renamed error:NULL]);
	NSError *publishError = nil;
	NSURL *published = [reservation publishWithError:&publishError];
	XCTAssertNotNil(published);
	XCTAssertNil(publishError);
	XCTAssertEqualObjects(published.lastPathComponent, @"Original 1.mad");
	XCTAssertFalse([manager fileExistsAtPath:source.path]);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:published], data);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:renamed], data);
	XCTAssertFalse(MADFileUtilitiesHasStagingFile(directory));
	[manager removeItemAtURL:directory error:NULL];
}

- (void)testDuplicateEmptySourceAndIdentitySeparation {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = [self temporaryDirectory];
	NSURL *source = [directory URLByAppendingPathComponent:@"Empty.mad"];
	XCTAssertTrue([[@"" dataUsingEncoding:NSUTF8StringEncoding] writeToURL:source options:NSDataWritingAtomic error:NULL]);
	XCTestExpectation *expectation = [self expectationWithDescription:@"empty source duplicate"];
	__block NSURL *result = nil;
	__block NSError *error = nil;
	[MADFileUtilities duplicateFileAtURL:source completion:^(NSURL *newURL, NSError *e) {
		result = newURL;
		error = e;
		[expectation fulfill];
	}];
	[self waitForExpectations:@[expectation] timeout:10.0];
	XCTAssertNil(error);
	XCTAssertNotNil(result);
	XCTAssertNotEqualObjects(result.path, source.path);
	XCTAssertFalse(MADFileUtilitiesSameFileIdentity(source, result));
	XCTAssertEqual([[NSData dataWithContentsOfURL:result] length], (NSUInteger)0);
	XCTAssertEqual([[NSData dataWithContentsOfURL:source] length], (NSUInteger)0);
	XCTAssertTrue([manager fileExistsAtPath:source.path] && [manager fileExistsAtPath:result.path]);
	XCTAssertFalse(MADFileUtilitiesHasStagingFile(directory));
	[manager removeItemAtURL:directory error:NULL];
}

- (void)testDuplicateRenamedSourceFailsWithoutRecreatingOldPath {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = [self temporaryDirectory];
	NSURL *source = [directory URLByAppendingPathComponent:@"Original.mad"];
	NSURL *renamed = [directory URLByAppendingPathComponent:@"Renamed.mad"];
	NSData *data = [@"renamed-source-bytes" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertTrue([data writeToURL:source options:NSDataWritingAtomic error:NULL]);
	XCTAssertTrue([manager moveItemAtURL:source toURL:renamed error:NULL]);
	XCTestExpectation *expectation = [self expectationWithDescription:@"renamed source duplicate"];
	__block NSURL *result = nil;
	__block NSError *error = nil;
	[MADFileUtilities duplicateFileAtURL:source completion:^(NSURL *newURL, NSError *e) {
		result = newURL;
		error = e;
		[expectation fulfill];
	}];
	[self waitForExpectations:@[expectation] timeout:10.0];
	XCTAssertNil(result);
	XCTAssertNotNil(error);
	XCTAssertFalse([manager fileExistsAtPath:source.path]);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:renamed], data);
	XCTAssertEqualObjects(MADFileUtilitiesDirectoryNames(directory), @[@"Renamed.mad"]);
	[manager removeItemAtURL:directory error:NULL];
}

- (void)testDuplicateFailureCleanupAndRetry {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = [self temporaryDirectory];
	NSURL *source = [directory URLByAppendingPathComponent:@"Retry.mad"];
	XCTestExpectation *failed = [self expectationWithDescription:@"missing source fails"];
	__block NSURL *failedResult = nil;
	__block NSError *failedError = nil;
	[MADFileUtilities duplicateFileAtURL:source completion:^(NSURL *newURL, NSError *e) {
		failedResult = newURL;
		failedError = e;
		[failed fulfill];
	}];
	[self waitForExpectations:@[failed] timeout:10.0];
	XCTAssertNil(failedResult);
	XCTAssertNotNil(failedError);
	XCTAssertEqual(MADFileUtilitiesDirectoryNames(directory).count, (NSUInteger)0);

	NSData *data = [@"retry-source-content" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertTrue([data writeToURL:source options:NSDataWritingAtomic error:NULL]);
	XCTestExpectation *retried = [self expectationWithDescription:@"retry duplicate"];
	__block NSURL *result = nil;
	__block NSError *error = nil;
	[MADFileUtilities duplicateFileAtURL:source completion:^(NSURL *newURL, NSError *e) {
		result = newURL;
		error = e;
		[retried fulfill];
	}];
	[self waitForExpectations:@[retried] timeout:10.0];
	XCTAssertNotNil(result);
	XCTAssertNil(error);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:result], data);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:source], data);
	XCTAssertFalse(MADFileUtilitiesHasStagingFile(directory));
	[manager removeItemAtURL:directory error:NULL];
}

- (void)testDuplicateDirectorySourceFailsWithoutPartialDestination {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = [self temporaryDirectory];
	NSURL *sourceDirectory = [directory URLByAppendingPathComponent:@"NotAFile.mad"];
	XCTAssertTrue([manager createDirectoryAtURL:sourceDirectory withIntermediateDirectories:NO attributes:nil error:NULL]);
	XCTestExpectation *expectation = [self expectationWithDescription:@"directory source duplicate"];
	__block NSURL *result = nil;
	__block NSError *error = nil;
	[MADFileUtilities duplicateFileAtURL:sourceDirectory completion:^(NSURL *newURL, NSError *e) {
		result = newURL;
		error = e;
		[expectation fulfill];
	}];
	[self waitForExpectations:@[expectation] timeout:10.0];
	XCTAssertNil(result);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(MADFileUtilitiesDirectoryNames(directory), @[@"NotAFile.mad"]);
	[manager removeItemAtURL:directory error:NULL];
}

- (void)testReservationReplacementBeforeWriteAndCleanupIsPreserved {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = [self temporaryDirectory];
	NSURL *destination = [directory URLByAppendingPathComponent:@"Exact.mad"];
	NSError *error = nil;
	MADFileReservation *reservation = [MADFileReservation reservationForExactFileURL:destination error:&error];
	XCTAssertNotNil(reservation, @"%@", error);
	XCTAssertFalse([manager fileExistsAtPath:destination.path]);
	NSData *replacement = [@"replacement-sentinel" dataUsingEncoding:NSUTF8StringEncoding];
	NSData *content = [@"reservation-content" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertTrue([replacement writeToURL:destination options:NSDataWritingAtomic error:NULL]);

	NSError *writeError = nil;
	XCTAssertTrue([reservation writeData:content error:&writeError], @"%@", writeError);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:destination], replacement);
	NSError *publishError = nil;
	NSURL *published = [reservation publishWithError:&publishError];
	XCTAssertNil(published);
	XCTAssertNotNil(publishError);
	XCTAssertEqualObjects(publishError.domain, MADURLFactoryErrorDomain);
	XCTAssertEqual(publishError.code, MADURLFactoryErrorAlreadyExists);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:destination], replacement);
	XCTAssertFalse(MADFileUtilitiesHasStagingFile(directory));
	[reservation cancel];
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:destination], replacement);
	[manager removeItemAtURL:directory error:NULL];
}

- (void)testReservationCancelPreservesInterveningReplacement {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = [self temporaryDirectory];
	NSURL *destination = [directory URLByAppendingPathComponent:@"Cancelled.mad"];
	NSError *error = nil;
	MADFileReservation *reservation = [MADFileReservation reservationForExactFileURL:destination error:&error];
	XCTAssertNotNil(reservation, @"%@", error);
	NSData *replacement = [@"cancel-replacement-sentinel" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertTrue([replacement writeToURL:destination options:NSDataWritingAtomic error:NULL]);
	[reservation cancel];
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:destination], replacement);
	XCTAssertFalse(MADFileUtilitiesHasStagingFile(directory));
	[manager removeItemAtURL:directory error:NULL];
}

- (void)testUniqueReservationSkipsInterveningReplacement {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = [self temporaryDirectory];
	NSURL *desired = [directory URLByAppendingPathComponent:@"Report.mad"];
	NSError *error = nil;
	MADFileReservation *reservation = [MADFileReservation reservationForUniqueFileURL:desired excludingURL:nil error:&error];
	XCTAssertNotNil(reservation, @"%@", error);
	NSData *replacement = [@"replacement-before-publish" dataUsingEncoding:NSUTF8StringEncoding];
	NSData *content = [@"unique-reservation-content" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertTrue([replacement writeToURL:desired options:NSDataWritingAtomic error:NULL]);
	NSError *writeError = nil;
	XCTAssertTrue([reservation writeData:content error:&writeError], @"%@", writeError);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:desired], replacement);
	NSError *publishError = nil;
	NSURL *published = [reservation publishWithError:&publishError];
	XCTAssertNotNil(published);
	XCTAssertNil(publishError);
	XCTAssertEqualObjects(published.lastPathComponent, @"Report 1.mad");
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:published], content);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:desired], replacement);
	XCTAssertFalse(MADFileUtilitiesHasStagingFile(directory));
	[manager removeItemAtURL:directory error:NULL];
}

- (void)testUniqueReservationExcludesRemovedSourcePath {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = [self temporaryDirectory];
	NSURL *source = [directory URLByAppendingPathComponent:@"Removed.mad"];
	NSData *content = [@"excluded-source-path-content" dataUsingEncoding:NSUTF8StringEncoding];
	NSError *error = nil;
	MADFileReservation *reservation = [MADFileReservation reservationForUniqueFileURL:source excludingURL:source error:&error];
	XCTAssertNotNil(reservation, @"%@", error);
	XCTAssertTrue([reservation writeData:content error:&error], @"%@", error);
	NSError *publishError = nil;
	NSURL *published = [reservation publishWithError:&publishError];
	XCTAssertNotNil(published);
	XCTAssertNil(publishError);
	XCTAssertNotEqualObjects(published.path, source.path);
	XCTAssertEqualObjects(published.lastPathComponent, @"Removed 1.mad");
	XCTAssertFalse([manager fileExistsAtPath:source.path]);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:published], content);
	[manager removeItemAtURL:directory error:NULL];
}

@end
