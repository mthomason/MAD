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

MAD_TEST_MAIN("MADFileUtilitiesTests",
	MAD_TEST(testQueueIsSingleton),
	MAD_TEST(testRemoveMissingFileReportsAnError),
	MAD_TEST(testRemoveNilFileReportsAnError));
