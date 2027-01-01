//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADFileUtilitiesTests.m
//  Windows/Engine/Tests
//
//  Mirrors Linux/Tests/MADFileUtilitiesTests.m for the Windows runtime,
//  including the reservation, duplicate-source and staging-cleanup regressions.
//

#import "MADTestSupport.h"
#import <MADFileManager/MADFileUtilities.h>
#import <MADFoundation/MADURLFactory.h>
#include <windows.h>
#include "MADCompatPath.h"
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

static NSArray *MADFileUtilitiesDirectoryNames(NSURL *directory) {
	NSArray *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:directory.path error:NULL] ?: @[];
	return [names sortedArrayUsingSelector:@selector(compare:)];
}

static BOOL MADFileUtilitiesHasStagingFile(NSURL *directory) {
	for (NSString *name in MADFileUtilitiesDirectoryNames(directory)) {
		if ([name hasPrefix:@".mad-file-stage-"]) return YES;
	}
	return NO;
}

static BOOL MADFileUtilitiesSameFileIdentity(NSURL *first, NSURL *second) {
	if (first.path.length == 0 || second.path.length == 0) return NO;
	wchar_t *wideFirst = MADCompatPathCopyWideUTF8(first.fileSystemRepresentation);
	wchar_t *wideSecond = MADCompatPathCopyWideUTF8(second.fileSystemRepresentation);
	BOOL same = NO;
	if (wideFirst != NULL && wideSecond != NULL) {
		HANDLE firstHandle = CreateFileW(wideFirst, FILE_READ_ATTRIBUTES,
			FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
			FILE_FLAG_OPEN_REPARSE_POINT, NULL);
		HANDLE secondHandle = CreateFileW(wideSecond, FILE_READ_ATTRIBUTES,
			FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
			FILE_FLAG_OPEN_REPARSE_POINT, NULL);
		if (firstHandle != INVALID_HANDLE_VALUE && secondHandle != INVALID_HANDLE_VALUE) {
			BY_HANDLE_FILE_INFORMATION a, b;
			if (GetFileInformationByHandle(firstHandle, &a) && GetFileInformationByHandle(secondHandle, &b)) {
				same = a.dwVolumeSerialNumber == b.dwVolumeSerialNumber &&
					a.nFileIndexHigh == b.nFileIndexHigh && a.nFileIndexLow == b.nFileIndexLow;
			}
		}
		if (firstHandle != INVALID_HANDLE_VALUE) CloseHandle(firstHandle);
		if (secondHandle != INVALID_HANDLE_VALUE) CloseHandle(secondHandle);
	}
	free(wideFirst);
	free(wideSecond);
	return same;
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
	MAD_PASS(!MADFileUtilitiesHasStagingFile(directory), "a refused exact create leaves no staging file");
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
	MAD_PASS(!MADFileUtilitiesHasStagingFile(directory), "a successful retry leaves no staging file");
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
		if (MADFileUtilitiesSameFileIdentity(copyURL, source)) allCopiesValid = NO;
	}
	MAD_PASS(allCopiesValid && names.count == workers,
			 "concurrent duplicates all succeed with distinct names and matching bytes (%lu)",
			 (unsigned long)names.count);
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:sentinelURL], sentinel, "the existing copy sentinel is preserved");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:source], sourceData, "the duplicate source is preserved");
	MAD_PASS(!MADFileUtilitiesHasStagingFile(directory), "concurrent duplicates leave no staging files");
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

static void testDuplicateMissingSourceFailsWithoutRecreatingSource(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = MADFileUtilitiesTestDirectory();
	NSURL *source = [directory URLByAppendingPathComponent:@"Missing.mad"];
	__block volatile BOOL done = NO;
	__block NSURL *result = nil;
	__block NSError *error = nil;
	[MADFileUtilities duplicateFileAtURL:source completion:^(NSURL *newURL, NSError *e) {
		result = [newURL retain];
		error = [e retain];
		done = YES;
	}];
	MAD_PASS(MADWaitForFlag(&done, 10), "missing-source duplicate completes");
	MAD_PASS(result == nil, "missing-source duplicate returns no destination");
	MAD_PASS(error != nil, "missing-source duplicate reports an error");
	MAD_PASS(![manager fileExistsAtPath:source.path], "missing source is not recreated");
	MAD_PASS_EQUAL([[manager contentsOfDirectoryAtPath:directory.path error:NULL] sortedArrayUsingSelector:@selector(compare:)],
				   @[], "missing-source duplicate leaves no destination or staging file");
	[result release];
	[error release];
	[manager removeItemAtURL:directory error:NULL];
}


static void testDuplicateSourceRenamedAfterAcquisitionPreservesRenamedSource(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = MADFileUtilitiesTestDirectory();
	NSURL *source = [directory URLByAppendingPathComponent:@"Original.mad"];
	NSURL *renamed = [directory URLByAppendingPathComponent:@"Renamed.mad"];
	NSData *data = [@"acquisition-source-bytes" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([data writeToURL:source options:0 error:NULL], "acquisition source written");
	NSError *error = nil;
	MADFileReservation *reservation = [[MADFileReservation reservationForDuplicateOfURL:source error:&error] retain];
	MAD_PASS(reservation != nil, "duplicate reservation copied the source: %s", [[error description] UTF8String]);
	MAD_PASS([manager moveItemAtURL:source toURL:renamed error:NULL], "source renamed after duplicate acquisition");
	NSError *publishError = nil;
	NSURL *published = [reservation publishWithError:&publishError];
	MAD_PASS(published != nil && publishError == nil, "publishing after source rename succeeds");
	MAD_PASS_EQUAL(published.lastPathComponent, @"Original 1.mad", "publication skips the removed source pathname");
	MAD_PASS(![manager fileExistsAtPath:source.path], "removed source pathname is not recreated");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:published], data, "destination has the acquired source bytes");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:renamed], data, "renamed source file is preserved");
	MAD_PASS(!MADFileUtilitiesHasStagingFile(directory), "publication leaves no staging file");
	[reservation release];
	[manager removeItemAtURL:directory error:NULL];
}

static void testDuplicateEmptySourceAndIdentitySeparation(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = MADFileUtilitiesTestDirectory();
	NSURL *source = [directory URLByAppendingPathComponent:@"Empty.mad"];
	MAD_PASS([[@"" dataUsingEncoding:NSUTF8StringEncoding] writeToURL:source options:0 error:NULL], "empty source written");
	__block volatile BOOL done = NO;
	__block NSURL *result = nil;
	__block NSError *error = nil;
	[MADFileUtilities duplicateFileAtURL:source completion:^(NSURL *newURL, NSError *e) {
		result = [newURL retain];
		error = [e retain];
		done = YES;
	}];
	MAD_PASS(MADWaitForFlag(&done, 10) && error == nil && result != nil, "duplicating an existing empty source succeeds");
	MAD_PASS(![result.path isEqualToString:source.path], "the duplicate destination has a distinct pathname");
	MAD_PASS(!MADFileUtilitiesSameFileIdentity(source, result), "the duplicate destination is a distinct filesystem object");
	MAD_PASS([[NSData dataWithContentsOfURL:result] length] == 0, "the empty copy stays empty");
	MAD_PASS([[NSData dataWithContentsOfURL:source] length] == 0, "the empty source stays empty");
	MAD_PASS([manager fileExistsAtPath:source.path] && [manager fileExistsAtPath:result.path], "both empty files exist");
	MAD_PASS(!MADFileUtilitiesHasStagingFile(directory), "no staging file remains");
	[result release]; [error release];
	[manager removeItemAtURL:directory error:NULL];
}

static void testDuplicateRenamedSourceFailsWithoutRecreatingOldPath(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = MADFileUtilitiesTestDirectory();
	NSURL *source = [directory URLByAppendingPathComponent:@"Original.mad"];
	NSURL *renamed = [directory URLByAppendingPathComponent:@"Renamed.mad"];
	NSData *data = [@"renamed-source-bytes" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([data writeToURL:source options:0 error:NULL], "source written");
	MAD_PASS([manager moveItemAtURL:source toURL:renamed error:NULL], "source renamed before duplicate");
	__block volatile BOOL done = NO;
	__block NSURL *result = nil;
	__block NSError *error = nil;
	[MADFileUtilities duplicateFileAtURL:source completion:^(NSURL *newURL, NSError *e) {
		result = [newURL retain];
		error = [e retain];
		done = YES;
	}];
	MAD_PASS(MADWaitForFlag(&done, 10), "duplicate on the renamed source completes");
	MAD_PASS(result == nil && error != nil, "a source renamed before acquisition fails meaningfully");
	MAD_PASS(![manager fileExistsAtPath:source.path], "the old source pathname is not recreated");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:renamed], data, "the renamed source file is preserved");
	MAD_PASS([MADFileUtilitiesDirectoryNames(directory) isEqualToArray:@[@"Renamed.mad"]],
			 "no destination or staging file is left behind");
	[result release]; [error release];
	[manager removeItemAtURL:directory error:NULL];
}

static void testDuplicateFailureCleanupAndRetry(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = MADFileUtilitiesTestDirectory();
	NSURL *source = [directory URLByAppendingPathComponent:@"Retry.mad"];
	__block volatile BOOL done = NO;
	__block NSURL *result = nil;
	__block NSError *error = nil;
	[MADFileUtilities duplicateFileAtURL:source completion:^(NSURL *newURL, NSError *e) {
		result = [newURL retain];
		error = [e retain];
		done = YES;
	}];
	MAD_PASS(MADWaitForFlag(&done, 10) && result == nil && error != nil, "missing source fails before creating any destination");
	MAD_PASS([MADFileUtilitiesDirectoryNames(directory) count] == 0, "failed duplicate leaves the directory empty");
	[result release]; [error release];

	NSData *data = [@"retry-source-content" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([data writeToURL:source options:0 error:NULL], "source created for retry");
	done = NO; result = nil; error = nil;
	[MADFileUtilities duplicateFileAtURL:source completion:^(NSURL *newURL, NSError *e) {
		result = [newURL retain];
		error = [e retain];
		done = YES;
	}];
	MAD_PASS(MADWaitForFlag(&done, 10) && result != nil && error == nil, "retry after source creation succeeds");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:result], data, "retried duplicate contains the source bytes");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:source], data, "retried duplicate preserves the source");
	MAD_PASS(!MADFileUtilitiesHasStagingFile(directory), "retry leaves no staging files");
	[result release]; [error release];
	[manager removeItemAtURL:directory error:NULL];
}

static void testDuplicateDirectorySourceFailsWithoutPartialDestination(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = MADFileUtilitiesTestDirectory();
	NSURL *sourceDirectory = [directory URLByAppendingPathComponent:@"NotAFile.mad"];
	MAD_PASS([manager createDirectoryAtURL:sourceDirectory withIntermediateDirectories:NO attributes:nil error:NULL],
			 "directory source created");
	__block volatile BOOL done = NO;
	__block NSURL *result = nil;
	__block NSError *error = nil;
	[MADFileUtilities duplicateFileAtURL:sourceDirectory completion:^(NSURL *newURL, NSError *e) {
		result = [newURL retain];
		error = [e retain];
		done = YES;
	}];
	MAD_PASS(MADWaitForFlag(&done, 10) && result == nil && error != nil, "a directory source is refused");
	MAD_PASS([MADFileUtilitiesDirectoryNames(directory) isEqualToArray:@[@"NotAFile.mad"]],
			 "no destination or staging object is left for a directory source");
	[result release]; [error release];
	[manager removeItemAtURL:directory error:NULL];
}

static void testReservationReplacementBeforeWriteAndCleanupIsPreserved(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = MADFileUtilitiesTestDirectory();
	NSURL *destination = [directory URLByAppendingPathComponent:@"Exact.mad"];
	NSError *error = nil;
	MADFileReservation *reservation = [[MADFileReservation reservationForExactFileURL:destination error:&error] retain];
	MAD_PASS(reservation != nil, "exact reservation created: %s", [[error description] UTF8String]);
	MAD_PASS(![manager fileExistsAtPath:destination.path], "staging does not expose the destination pathname");
	NSData *replacement = [@"replacement-sentinel" dataUsingEncoding:NSUTF8StringEncoding];
	NSData *content = [@"reservation-content" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([replacement writeToURL:destination options:0 error:NULL], "intervening destination replacement created");

	NSError *writeError = nil;
	MAD_PASS([reservation writeData:content error:&writeError],
			 "reservation writes through its retained staging handle: %s", [[writeError description] UTF8String]);
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:destination], replacement,
				   "writing cannot modify or truncate an intervening destination replacement");
	NSError *publishError = nil;
	NSURL *published = [reservation publishWithError:&publishError];
	MAD_PASS(published == nil && publishError != nil, "exact publication refuses the replaced destination");
	MAD_PASS([publishError.domain isEqualToString:MADURLFactoryErrorDomain] &&
			 publishError.code == MADURLFactoryErrorAlreadyExists, "publication reports AlreadyExists");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:destination], replacement,
				   "failure cleanup cannot modify or delete the intervening replacement");
	MAD_PASS(!MADFileUtilitiesHasStagingFile(directory), "failed publication removes only its own staging object");
	[reservation cancel];
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:destination], replacement,
				   "repeated cancellation leaves the replacement untouched");
	[reservation release];
	[manager removeItemAtURL:directory error:NULL];
}

static void testReservationCancelPreservesInterveningReplacement(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = MADFileUtilitiesTestDirectory();
	NSURL *destination = [directory URLByAppendingPathComponent:@"Cancelled.mad"];
	NSError *error = nil;
	MADFileReservation *reservation = [[MADFileReservation reservationForExactFileURL:destination error:&error] retain];
	MAD_PASS(reservation != nil, "reservation created: %s", [[error description] UTF8String]);
	NSData *replacement = [@"cancel-replacement-sentinel" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([replacement writeToURL:destination options:0 error:NULL], "replacement created before cancellation");
	[reservation cancel];
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:destination], replacement,
				   "cancellation cleanup cannot delete an intervening replacement");
	MAD_PASS(!MADFileUtilitiesHasStagingFile(directory), "cancellation removes its own staging object");
	[reservation release];
	[manager removeItemAtURL:directory error:NULL];
}

static void testUniqueReservationSkipsInterveningReplacement(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = MADFileUtilitiesTestDirectory();
	NSURL *desired = [directory URLByAppendingPathComponent:@"Report.mad"];
	NSError *error = nil;
	MADFileReservation *reservation = [[MADFileReservation reservationForUniqueFileURL:desired excludingURL:nil error:&error] retain];
	MAD_PASS(reservation != nil, "unique reservation created: %s", [[error description] UTF8String]);
	NSData *replacement = [@"replacement-before-publish" dataUsingEncoding:NSUTF8StringEncoding];
	NSData *content = [@"unique-reservation-content" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([replacement writeToURL:desired options:0 error:NULL], "intervening replacement created at first candidate");
	NSError *writeError = nil;
	MAD_PASS([reservation writeData:content error:&writeError], "unique reservation write succeeds");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:desired], replacement, "replacement is untouched by staging write");
	NSError *publishError = nil;
	NSURL *published = [reservation publishWithError:&publishError];
	MAD_PASS(published != nil && publishError == nil, "unique publication skips the occupied candidate");
	MAD_PASS_EQUAL(published.lastPathComponent, @"Report 1.mad", "unique publication uses the next free name");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:published], content, "published copy has complete staging bytes");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:desired], replacement, "existing replacement sentinel is preserved");
	MAD_PASS(!MADFileUtilitiesHasStagingFile(directory), "successful publication leaves no staging file");
	[reservation release];
	[manager removeItemAtURL:directory error:NULL];
}

static void testUniqueReservationExcludesRemovedSourcePath(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = MADFileUtilitiesTestDirectory();
	NSURL *source = [directory URLByAppendingPathComponent:@"Removed.mad"];
	NSData *content = [@"excluded-source-path-content" dataUsingEncoding:NSUTF8StringEncoding];
	NSError *error = nil;
	MADFileReservation *reservation = [[MADFileReservation reservationForUniqueFileURL:source excludingURL:source error:&error] retain];
	MAD_PASS(reservation != nil, "unique reservation excluding source created: %s", [[error description] UTF8String]);
	MAD_PASS([reservation writeData:content error:&error], "staging content written");
	NSError *publishError = nil;
	NSURL *published = [reservation publishWithError:&publishError];
	MAD_PASS(published != nil && publishError == nil, "publication succeeds");
	MAD_PASS(![published.path isEqualToString:source.path], "excluded source pathname is never recreated as destination");
	MAD_PASS_EQUAL(published.lastPathComponent, @"Removed 1.mad", "publication uses the first non-excluded unique name");
	MAD_PASS(![manager fileExistsAtPath:source.path], "the removed source pathname stays absent");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:published], content, "destination contains the complete bytes");
	[reservation release];
	[manager removeItemAtURL:directory error:NULL];
}

MAD_TEST_MAIN("MADFileUtilitiesTests",
	MAD_TEST(testQueueIsSingleton),
	MAD_TEST(testRemoveMissingFileReportsAnError),
	MAD_TEST(testRemoveNilFileReportsAnError),
	MAD_TEST(testCreateFileAtURLRefusesExistingAndRetries),
	MAD_TEST(testDuplicateMissingSourceFailsWithoutRecreatingSource),
	MAD_TEST(testConcurrentCreateFileAtURLOnlyOneWins),
	MAD_TEST(testDuplicatePreservesSentinelAndHandlesConcurrentRequests),
	MAD_TEST(testDuplicateEmptySourceAndIdentitySeparation),
	MAD_TEST(testDuplicateSourceRenamedAfterAcquisitionPreservesRenamedSource),
	MAD_TEST(testDuplicateRenamedSourceFailsWithoutRecreatingOldPath),
	MAD_TEST(testDuplicateFailureCleanupAndRetry),
	MAD_TEST(testDuplicateDirectorySourceFailsWithoutPartialDestination),
	MAD_TEST(testReservationReplacementBeforeWriteAndCleanupIsPreserved),
	MAD_TEST(testReservationCancelPreservesInterveningReplacement),
	MAD_TEST(testUniqueReservationSkipsInterveningReplacement),
	MAD_TEST(testUniqueReservationExcludesRemovedSourcePath),
	MAD_TEST(testRenamePreservesSentinelAndHandlesConcurrentRequests));
