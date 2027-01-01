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

@end
