//
//  MADSHA256Tests.m
//  MADFoundationTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  The SHA-256 standard vectors and the streaming contract: chunked updates
//  must produce the same digest as one update, and finalizing must not
//  disturb the receiver.
//

#import <XCTest/XCTest.h>

#import <MADFoundation/MADSHA256.h>

#include <string.h>

static const char * const MADSHA256EmptyDigest =
	"e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855";
static const char * const MADSHA256ABCDigest =
	"ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";
static const char * const MADSHA256MillionADigest =
	"cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0";

@interface MADSHA256Tests : XCTestCase
@end

@implementation MADSHA256Tests

- (void)testEmptyVector {
	NSString *hex = [MADSHA256 hexStringForDigest:[MADSHA256 digestOfData:[NSData data]]];
	XCTAssertEqualObjects(hex, @(MADSHA256EmptyDigest));
}

- (void)testABCVector {
	NSData *abc = [@"abc" dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
	NSString *hex = [MADSHA256 hexStringForDigest:[MADSHA256 digestOfData:abc]];
	XCTAssertEqualObjects(hex, @(MADSHA256ABCDigest));
}

- (void)testOneMillionAVector {
	NSMutableData *data = [NSMutableData dataWithLength:1000000];
	memset(data.mutableBytes, 'a', data.length);
	NSString *hex = [MADSHA256 hexStringForDigest:[MADSHA256 digestOfData:data]];
	XCTAssertEqualObjects(hex, @(MADSHA256MillionADigest));
}

- (void)testStringConvenienceMatchesData {
	NSData *utf8 = [@"MAD endpoint" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertEqualObjects([MADSHA256 digestOfString:@"MAD endpoint"],
						  [MADSHA256 digestOfData:utf8]);
}

- (void)testStreamingMatchesOneShot {
	NSMutableData *data = [NSMutableData data];
	for (NSUInteger i = 0; i < 1000; i++) {
		uint8_t byte = (uint8_t)(i * 7 + 3);
		[data appendBytes:&byte length:1];
	}
	MADSHA256 *streaming = [[MADSHA256 alloc] init];
	NSUInteger offset = 0;
	NSUInteger chunk = 1;
	while (offset < data.length) {
		NSUInteger length = MIN(chunk, data.length - offset);
		[streaming updateWithBytes:(const uint8_t *)data.bytes + offset length:length];
		offset += length;
		chunk = chunk == 1 ? 3 : chunk * 2;
	}
	XCTAssertEqual(streaming.byteCount, data.length);
	XCTAssertEqualObjects([streaming finalizeDigest], [MADSHA256 digestOfData:data]);
}

- (void)testFinalizeDoesNotDisturbTheReceiver {
	MADSHA256 *hash = [[MADSHA256 alloc] init];
	[hash updateWithString:@"abc"];
	NSData *first = [hash finalizeDigest];
	NSData *second = [hash finalizeDigest];
	XCTAssertEqualObjects(first, second);
	[hash updateWithString:@"abc"];
	NSData *abcabc = [MADSHA256 digestOfString:@"abcabc"];
	XCTAssertEqualObjects([hash finalizeDigest], abcabc);
}

- (void)testHexStringIsLowercaseAndSixtyFourCharacters {
	NSString *hex = [MADSHA256 hexStringForDigest:[MADSHA256 digestOfString:@"abc"]];
	XCTAssertEqual(hex.length, 64);
	XCTAssertEqualObjects(hex, hex.lowercaseString);
}

- (void)testEmptyUpdateIsHarmless {
	MADSHA256 *hash = [[MADSHA256 alloc] init];
	[hash updateWithData:[NSData data]];
	[hash updateWithBytes:"" length:0];
	[hash updateWithString:@""];
	XCTAssertEqualObjects([MADSHA256 hexStringForDigest:[hash finalizeDigest]],
						  @(MADSHA256EmptyDigest));
}

@end
