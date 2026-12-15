//
//  MADDataTypeTests.m
//  MADFoundationTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Coverage for the MADDataType enum: the name mapping and the sort-selector
//  lookup that every database driver shares.
//

#import <XCTest/XCTest.h>

#import <MADFoundation/MADDataType.h>
#import <MADFoundation/NSData+Comparison.h>
#import <Foundation/NSDecimalNumber.h>

@interface MADDataTypeTests : XCTestCase
@end

@implementation MADDataTypeTests

- (void)testEnumRawValues {
	// The enum skips value 4; the values below are the source of truth for
	// persistence and the SQL result-binding path.
	XCTAssertEqual(MADDataTypeBit, 0);
	XCTAssertEqual(MADDataTypeBlob, 1);
	XCTAssertEqual(MADDataTypeDate, 2);
	XCTAssertEqual(MADDataTypeDateTime, 3);
	XCTAssertEqual(MADDataTypeFloat, 5);
	XCTAssertEqual(MADDataTypeGeometry, 6);
	XCTAssertEqual(MADDataTypeImage, 7);
	XCTAssertEqual(MADDataTypeInteger, 8);
	XCTAssertEqual(MADDataTypeNumber, 9);
	XCTAssertEqual(MADDataTypeSet, 10);
	XCTAssertEqual(MADDataTypeString, 11);
	XCTAssertEqual(MADDataTypeTime, 12);
	XCTAssertEqual(MADDataTypeTimeStamp, 13);
	XCTAssertEqual(MADDataTypeYear, 14);
	XCTAssertEqual(MADDataTypeUnknown, 15);
	XCTAssertEqual(MADDataTypeDecimal, 16);
	XCTAssertEqual(MADDataTypeDouble, 17);
	XCTAssertEqual(MADDataTypeEnum, 18);
	XCTAssertEqual(MADDataTypeInt24, 19);
	XCTAssertEqual(MADDataTypeLong, 20);
	XCTAssertEqual(MADDataTypeLongLong, 21);
	XCTAssertEqual(MADDataTypeVarChar, 22);
	XCTAssertEqual(MADDataTypeShort, 23);
	XCTAssertEqual(MADDataTypeNull, 24);
}

- (void)testNameMapping {
	XCTAssertEqualObjects(NSStringFromMADDataType(MADDataTypeBit), @"MADDataTypeBit");
	XCTAssertEqualObjects(NSStringFromMADDataType(MADDataTypeBlob), @"MADDataTypeBlob");
	XCTAssertEqualObjects(NSStringFromMADDataType(MADDataTypeString), @"MADDataTypeString");
	XCTAssertEqualObjects(NSStringFromMADDataType(MADDataTypeUnknown), @"MADDataTypeUnknown");
	XCTAssertEqualObjects(NSStringFromMADDataType(MADDataTypeDecimal), @"MADDataTypeDecimal");
	XCTAssertEqualObjects(NSStringFromMADDataType(MADDataTypeNull), @"MADDataTypeNull");
	// The skipped value (4) falls through to the default.
	XCTAssertEqualObjects(NSStringFromMADDataType((MADDataType)4), @"Unknown");
}

- (void)testSortSelectorForString {
	XCTAssertEqual(MADDataTypeSelectorForSorting(MADDataTypeString), @selector(mad_orderedCompare:));
}

- (void)testSortSelectorForBlob {
	XCTAssertEqual(MADDataTypeSelectorForSorting(MADDataTypeBlob), @selector(compareData:));
}

- (void)testSortSelectorForNumericAndOthers {
	XCTAssertEqual(MADDataTypeSelectorForSorting(MADDataTypeInteger), @selector(compare:));
	XCTAssertEqual(MADDataTypeSelectorForSorting(MADDataTypeFloat), @selector(compare:));
	XCTAssertEqual(MADDataTypeSelectorForSorting(MADDataTypeDate), @selector(compare:));
	XCTAssertEqual(MADDataTypeSelectorForSorting(MADDataTypeDouble), @selector(compare:));
	XCTAssertEqual(MADDataTypeSelectorForSorting(MADDataTypeNull), @selector(compare:));
}

- (void)testDecimalCanonicalAndExactRange {
	XCTAssertEqualObjects(MADDecimalCanonicalString(@"1158.38"), @"1158.38");
	XCTAssertEqualObjects(MADDecimalCanonicalString(@"  +001158.3800 "), @"1158.38");
	XCTAssertEqualObjects(MADDecimalCanonicalString(@"-0.00"), @"0");
	XCTAssertEqualObjects(MADDecimalCanonicalString(@"0"), @"0");
	XCTAssertEqualObjects(MADDecimalCanonicalString(@"1.25e2"), @"125");
	XCTAssertEqualObjects(MADDecimalCanonicalString(@"1e-3"), @"0.001");
	XCTAssertEqualObjects(MADDecimalCanonicalString(@"12345678901234567890123456789012345678"),
						  @"12345678901234567890123456789012345678");
	XCTAssertNil(MADDecimalCanonicalString(@"123456789012345678901234567890123456789"));
	XCTAssertNil(MADDecimalCanonicalString(@"0.123456789012345678901234567890123456789"));
	XCTAssertNil(MADDecimalCanonicalString(@"not-a-number"));
	XCTAssertNil(MADDecimalCanonicalString(@"1e999999"));
	XCTAssertTrue(MADDecimalStringIsNonFinite(@"NaN"));
	XCTAssertTrue(MADDecimalStringIsNonFinite(@"-Infinity"));
	XCTAssertFalse(MADDecimalStringIsNonFinite(@"1.0"));
	unichar nul = 0;
	NSString *embeddedNUL = [[@"1" stringByAppendingString: [NSString stringWithCharacters: &nul length: 1]] stringByAppendingString: @"tail"];
	XCTAssertNil(MADDecimalCanonicalString(embeddedNUL), @"text after an embedded NUL is not silently dropped");
	XCTAssertFalse(MADDecimalStringIsNonFinite(embeddedNUL));
	NSString *nanNUL = [[@"nan" stringByAppendingString: [NSString stringWithCharacters: &nul length: 1]] stringByAppendingString: @"x"];
	XCTAssertFalse(MADDecimalStringIsNonFinite(nanNUL), @"non-finite spelling must consume the whole string");

	NSDecimalNumber *parsed = MADDecimalNumberFromString(@"1158.380");
	XCTAssertEqualObjects(parsed.stringValue, @"1158.38");
	XCTAssertNil(MADDecimalNumberFromString(@"NaN"));
}

- (void)testDecimalRoundingAndExactComparison {
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"1158.3799999999999", 2), @"1158.38");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"2.345", 2), @"2.35");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"-2.345", 2), @"-2.35");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"-0.004", 2), @"0.00");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"-0.00", 2), @"0.00");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"1E-3", 2), @"0.00");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"1234.5", 2), @"1234.50");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"1e10", 2), @"10000000000.00");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"not-a-number", 2), @"not-a-number");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"0.05e2", 0), @"5");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"0.05e2", 2), @"5.00");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"-0.05e2", 0), @"-5");
	XCTAssertEqualObjects(MADDecimalStringAtScale(@"0.0049e3", 2), @"4.90");
	unichar nul = 0;
	NSString *embeddedNUL = [[@"1" stringByAppendingString: [NSString stringWithCharacters: &nul length: 1]] stringByAppendingString: @"tail"];
	XCTAssertEqualObjects(MADDecimalStringAtScale(embeddedNUL, 2), embeddedNUL, @"embedded NUL is not a decimal");
	XCTAssertEqual(MADDecimalStringCompare(embeddedNUL, @"1"), NSOrderedDescending,
				   @"comparison includes bytes after an embedded NUL");

	XCTAssertEqual(MADDecimalStringCompare(@"-10", @"-2.5"), NSOrderedAscending);
	XCTAssertEqual(MADDecimalStringCompare(MADDecimalCanonicalString(@"2.50"), MADDecimalCanonicalString(@"2.5")), NSOrderedSame);
	XCTAssertEqual(MADDecimalStringCompare(@"1.10", @"1.2"), NSOrderedAscending);
	XCTAssertEqual(MADDecimalStringCompare(@"9007199254740993", @"9007199254740992"), NSOrderedDescending);
	// Canonical numbers order numerically and precede non-canonical text, keeping
	// the comparison transitive for mixed legacy values.
	XCTAssertEqual(MADDecimalStringCompare(@"9", @"10"), NSOrderedAscending);
	XCTAssertEqual(MADDecimalStringCompare(@"10", @"1a"), NSOrderedAscending);
	XCTAssertEqual(MADDecimalStringCompare(@"9", @"1a"), NSOrderedAscending);
	XCTAssertEqual(MADDecimalStringCompare(@"1a", @"2a"), NSOrderedAscending);
}

@end
