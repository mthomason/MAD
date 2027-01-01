//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADFileUtilitiesTests.m
//  Linux/Tests
//
//  Ported from MADFileManagerTests/MADFileUtilitiesTests.m.  The pure
//  filesystem helpers that existed only for the retired basename-keyed cache
//  namespace were removed with it; the queue singleton and the
//  remove-completion error contract remain.
//

#import "MADTestSupport.h"
#import <MADFileManager/MADFileUtilities.h>
#include <dispatch/dispatch.h>

static void testQueueIsSingleton(void) {
	MAD_PASS([MADFileUtilities queue] != nil, "the queue exists");
	MAD_PASS([MADFileUtilities queue] == [MADFileUtilities queue], "the queue is a singleton");
}

static void testRemoveMissingFileReportsAnError(void) {
	// A missing file never reaches the coordinator's accessor; the helper must
	// answer the error rather than leave the completion uncalled.
	NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
		[[NSUUID UUID].UUIDString stringByAppendingPathExtension:@"mad"]]];
	__block BOOL called = NO;
	__block NSError *error = nil;

	[MADFileUtilities removeFileAtURL:url completion:^(NSError *e) {
		called = YES;
		error = [e retain];
	}];

	MAD_PASS(called, "the completion is called");
	MAD_PASS(error != nil, "an error is reported");
	MAD_PASS([error.domain isEqualToString:NSCocoaErrorDomain], "the domain is Cocoa");
	MAD_PASS(error.code == NSFileNoSuchFileError, "the code is no-such-file");
	[error release];
}

static void testRemoveNilFileReportsAnError(void) {
	__block BOOL called = NO;
	__block NSError *error = nil;

	[MADFileUtilities removeFileAtURL:nil completion:^(NSError *e) {
		called = YES;
		error = [e retain];
	}];

	MAD_PASS(called, "the completion is called");
	MAD_PASS(error != nil, "an error is reported");
	[error release];
}


static NSURL *MADFileUtilitiesTestDirectory(void) {
	NSURL *directory = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-fileutil-%@", NSUUID.UUID.UUIDString]] isDirectory:YES];
	[[NSFileManager defaultManager] createDirectoryAtURL:directory
							 withIntermediateDirectories:YES attributes:nil error:NULL];
	return directory;
}

static void testCreateFileAtURLRefusesExistingAndRetries(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = MADFileUtilitiesTestDirectory();
	NSURL *url = [directory URLByAppendingPathComponent:@"Exact.mad"];
	NSData *sentinel = [@"existing-document" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([sentinel writeToURL:url options:0 error:NULL], "existing document sentinel written");
	__block volatile BOOL done = NO;
	__block NSError *observedError = nil;
	[MADFileUtilities createFileAtURL:url completion:^(NSError *error) {
		observedError = [error retain];
		done = YES;
	}];
	MAD_PASS(MADWaitForFlag(&done, 10) && observedError != nil, "creating an existing exact document is refused");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:url], sentinel, "the existing document bytes are preserved");
	[observedError release];
	[manager removeItemAtURL:url error:NULL];

	done = NO;
	observedError = nil;
	[MADFileUtilities createFileAtURL:url completion:^(NSError *error) {
		observedError = [error retain];
		done = YES;
	}];
	MAD_PASS(MADWaitForFlag(&done, 10) && observedError == nil, "creating the document after failure succeeds on retry");
	MAD_PASS([manager fileExistsAtPath:url.path], "the retried destination file exists");
	[observedError release];
	[manager removeItemAtURL:directory error:NULL];
}

static void testConcurrentCreateFileAtURLOnlyOneWins(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = MADFileUtilitiesTestDirectory();
	NSURL *url = [directory URLByAppendingPathComponent:@"Concurrent.mad"];
	const NSUInteger workers = 4;
	__block NSInteger successes = 0;
	__block NSInteger failures = 0;
	dispatch_queue_t queue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
	dispatch_group_t group = dispatch_group_create();
	for (NSUInteger i = 0; i < workers; i++) {
		dispatch_group_enter(group);
		dispatch_async(queue, ^{
			[MADFileUtilities createFileAtURL:url completion:^(NSError *error) {
				@synchronized (directory) {
					if (error == nil) successes++;
					else failures++;
				}
				dispatch_group_leave(group);
			}];
		});
	}
	long waitResult = dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
#if !OS_OBJECT_USE_OBJC
	dispatch_release(group);
#endif
	MAD_PASS(waitResult == 0 && successes == 1 && failures == (NSInteger)(workers - 1),
			 "concurrent exact creates have one winner and refuse the others (%ld ok, %ld failed)",
			 (long)successes, (long)failures);
	MAD_PASS([manager fileExistsAtPath:url.path], "the winning file exists");
	[manager removeItemAtURL:directory error:NULL];
}

static void testDuplicatePreservesSentinelAndHandlesConcurrentRequests(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = MADFileUtilitiesTestDirectory();
	NSURL *source = [directory URLByAppendingPathComponent:@"Report.mad"];
	NSData *sourceData = [@"source-document-bytes" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([sourceData writeToURL:source options:0 error:NULL], "duplicate source written");
	NSURL *sentinelURL = [directory URLByAppendingPathComponent:@"Report 1.mad"];
	NSData *sentinel = [@"duplicate-sentinel" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([sentinel writeToURL:sentinelURL options:0 error:NULL], "duplicate sentinel written");
	const NSUInteger workers = 4;
	__block NSMutableArray *results = [NSMutableArray array];
	dispatch_queue_t queue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
	dispatch_group_t group = dispatch_group_create();
	for (NSUInteger i = 0; i < workers; i++) {
		dispatch_group_enter(group);
		dispatch_async(queue, ^{
			[MADFileUtilities duplicateFileAtURL:source completion:^(NSURL *result, NSError *error) {
				@synchronized (results) {
					[results addObject:result ?: (id)error];
				}
				dispatch_group_leave(group);
			}];
		});
	}
	long waitResult = dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC));
#if !OS_OBJECT_USE_OBJC
	dispatch_release(group);
#endif
	NSMutableSet *names = [NSMutableSet set];
	BOOL allCopiesValid = waitResult == 0 && results.count == workers;
	for (id item in results) {
		if (![item isKindOfClass:[NSURL class]]) { allCopiesValid = NO; continue; }
		NSURL *copyURL = (NSURL *)item;
		[names addObject:copyURL.lastPathComponent];
		if (![[NSData dataWithContentsOfURL:copyURL] isEqualToData:sourceData]) allCopiesValid = NO;
	}
	MAD_PASS(allCopiesValid && names.count == workers,
			 "concurrent duplicates all succeed with distinct names and matching bytes (%lu)",
			 (unsigned long)names.count);
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:sentinelURL], sentinel, "the existing copy sentinel is preserved");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:source], sourceData, "the duplicate source is preserved");
	[manager removeItemAtURL:directory error:NULL];
}

static void testRenamePreservesSentinelAndHandlesConcurrentRequests(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = MADFileUtilitiesTestDirectory();
	NSURL *first = [directory URLByAppendingPathComponent:@"First.mad"];
	NSURL *second = [directory URLByAppendingPathComponent:@"Second.mad"];
	NSData *firstData = [@"first-document" dataUsingEncoding:NSUTF8StringEncoding];
	NSData *secondData = [@"second-document" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([firstData writeToURL:first options:0 error:NULL] &&
			 [secondData writeToURL:second options:0 error:NULL], "rename sources written");
	NSURL *sentinelURL = [directory URLByAppendingPathComponent:@"Target.mad"];
	NSData *sentinel = [@"rename-sentinel" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([sentinel writeToURL:sentinelURL options:0 error:NULL], "rename sentinel written");
	__block NSMutableArray *results = [NSMutableArray array];
	dispatch_queue_t queue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
	dispatch_group_t group = dispatch_group_create();
	for (NSURL *source in @[first, second]) {
		dispatch_group_enter(group);
		dispatch_async(queue, ^{
			[MADFileUtilities renameFileAtURL:source toName:@"Target" completion:^(NSURL *sourceURL, NSURL *newURL, NSError *error) {
				@synchronized (results) {
					[results addObject:@[sourceURL ?: (id)[NSNull null], newURL ?: (id)error]];
				}
				dispatch_group_leave(group);
			}];
		});
	}
	long waitResult = dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC));
#if !OS_OBJECT_USE_OBJC
	dispatch_release(group);
#endif
	NSMutableSet *newNames = [NSMutableSet set];
	NSMutableSet *contents = [NSMutableSet set];
	BOOL allRenamed = waitResult == 0 && results.count == 2;
	for (NSArray *entry in results) {
		if (entry.count != 2 || ![entry[1] isKindOfClass:[NSURL class]]) { allRenamed = NO; continue; }
		NSURL *newURL = entry[1];
		[newNames addObject:newURL.lastPathComponent];
		NSData *bytes = [NSData dataWithContentsOfURL:newURL];
		if (bytes != nil) [contents addObject:bytes];
		if ([[NSFileManager defaultManager] fileExistsAtPath:((NSURL *)entry[0]).path]) allRenamed = NO;
	}
	NSMutableSet *expectedContents = [NSMutableSet setWithObjects:firstData, secondData, nil];
	MAD_PASS(allRenamed && newNames.count == 2 && [contents isEqualToSet:expectedContents],
			 "concurrent renames both succeed with distinct names and preserved contents");
	MAD_PASS([[NSData dataWithContentsOfURL:sentinelURL] isEqualToData:sentinel], "the rename sentinel is preserved");
	[manager removeItemAtURL:directory error:NULL];
}

MAD_TEST_MAIN("MADFileUtilitiesTests",
	MAD_TEST(testQueueIsSingleton),
	MAD_TEST(testRemoveMissingFileReportsAnError),
	MAD_TEST(testRemoveNilFileReportsAnError),
	MAD_TEST(testCreateFileAtURLRefusesExistingAndRetries),
	MAD_TEST(testConcurrentCreateFileAtURLOnlyOneWins),
	MAD_TEST(testDuplicatePreservesSentinelAndHandlesConcurrentRequests),
	MAD_TEST(testRenamePreservesSentinelAndHandlesConcurrentRequests));
