//
//  MADDataTypeTests.m
//  Linux/Tests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Ported from MADFoundationTests/MADDataTypeTests.m: coverage for the
//  MADDataType enum, the name mapping and the sort-selector lookup that every
//  database driver shares.
//

#import "MADTestSupport.h"
#import <MADFoundation/MADDataType.h>
#import <Foundation/NSDecimalNumber.h>
#import <MADFoundation/NSData+Comparison.h>

static void testEnumRawValues(void) {
	// The enum skips value 4; the values below are the source of truth for
	// persistence and the SQL result-binding path.
	MAD_PASS(MADDataTypeBit == 0, "MADDataTypeBit's raw value");
	MAD_PASS(MADDataTypeBlob == 1, "MADDataTypeBlob's raw value");
	MAD_PASS(MADDataTypeDate == 2, "MADDataTypeDate's raw value");
	MAD_PASS(MADDataTypeDateTime == 3, "MADDataTypeDateTime's raw value");
	MAD_PASS(MADDataTypeFloat == 5, "MADDataTypeFloat's raw value");
	MAD_PASS(MADDataTypeGeometry == 6, "MADDataTypeGeometry's raw value");
	MAD_PASS(MADDataTypeImage == 7, "MADDataTypeImage's raw value");
	MAD_PASS(MADDataTypeInteger == 8, "MADDataTypeInteger's raw value");
	MAD_PASS(MADDataTypeNumber == 9, "MADDataTypeNumber's raw value");
	MAD_PASS(MADDataTypeSet == 10, "MADDataTypeSet's raw value");
	MAD_PASS(MADDataTypeString == 11, "MADDataTypeString's raw value");
	MAD_PASS(MADDataTypeTime == 12, "MADDataTypeTime's raw value");
	MAD_PASS(MADDataTypeTimeStamp == 13, "MADDataTypeTimeStamp's raw value");
	MAD_PASS(MADDataTypeYear == 14, "MADDataTypeYear's raw value");
	MAD_PASS(MADDataTypeUnknown == 15, "MADDataTypeUnknown's raw value");
	MAD_PASS(MADDataTypeDecimal == 16, "MADDataTypeDecimal's raw value");
	MAD_PASS(MADDataTypeDouble == 17, "MADDataTypeDouble's raw value");
	MAD_PASS(MADDataTypeEnum == 18, "MADDataTypeEnum's raw value");
	MAD_PASS(MADDataTypeInt24 == 19, "MADDataTypeInt24's raw value");
	MAD_PASS(MADDataTypeLong == 20, "MADDataTypeLong's raw value");
	MAD_PASS(MADDataTypeLongLong == 21, "MADDataTypeLongLong's raw value");
	MAD_PASS(MADDataTypeVarChar == 22, "MADDataTypeVarChar's raw value");
	MAD_PASS(MADDataTypeShort == 23, "MADDataTypeShort's raw value");
	MAD_PASS(MADDataTypeNull == 24, "MADDataTypeNull's raw value");
}

static void testNameMapping(void) {
	MAD_PASS_EQUAL(NSStringFromMADDataType(MADDataTypeBit), @"MADDataTypeBit", "Bit's name");
	MAD_PASS_EQUAL(NSStringFromMADDataType(MADDataTypeBlob), @"MADDataTypeBlob", "Blob's name");
	MAD_PASS_EQUAL(NSStringFromMADDataType(MADDataTypeString), @"MADDataTypeString", "String's name");
	MAD_PASS_EQUAL(NSStringFromMADDataType(MADDataTypeUnknown), @"MADDataTypeUnknown", "Unknown's name");
	MAD_PASS_EQUAL(NSStringFromMADDataType(MADDataTypeDecimal), @"MADDataTypeDecimal", "Decimal's name");
	MAD_PASS_EQUAL(NSStringFromMADDataType(MADDataTypeNull), @"MADDataTypeNull", "Null's name");
	// The skipped value (4) falls through to the default.
	MAD_PASS_EQUAL(NSStringFromMADDataType((MADDataType)4), @"Unknown", "the skipped value's fallback name");
}

static void testSortSelectorForString(void) {
	MAD_PASS(MADDataTypeSelectorForSorting(MADDataTypeString) == @selector(mad_orderedCompare:), "string sorts by the defined order");
}

static void testSortSelectorForBlob(void) {
	MAD_PASS(MADDataTypeSelectorForSorting(MADDataTypeBlob) == @selector(compareData:), "blob sorts by byte comparison");
}

static void testSortSelectorForNumericAndOthers(void) {
	MAD_PASS(MADDataTypeSelectorForSorting(MADDataTypeInteger) == @selector(compare:), "integer sorts with compare:");
	MAD_PASS(MADDataTypeSelectorForSorting(MADDataTypeFloat) == @selector(compare:), "float sorts with compare:");
	MAD_PASS(MADDataTypeSelectorForSorting(MADDataTypeDate) == @selector(compare:), "date sorts with compare:");
	MAD_PASS(MADDataTypeSelectorForSorting(MADDataTypeDouble) == @selector(compare:), "double sorts with compare:");
	MAD_PASS(MADDataTypeSelectorForSorting(MADDataTypeNull) == @selector(compare:), "null sorts with compare:");
}

#pragma mark - Exact decimal helpers

static void testDecimalCanonicalAndExactRange(void) {
	MAD_PASS_EQUAL(MADDecimalCanonicalString(@"1158.38"), @"1158.38", "plain decimal canonicalises");
	MAD_PASS_EQUAL(MADDecimalCanonicalString(@"  +001158.3800 "), @"1158.38", "sign spaces and trailing zeros normalise");
	MAD_PASS_EQUAL(MADDecimalCanonicalString(@"-0.00"), @"0", "negative zero becomes zero");
	MAD_PASS_EQUAL(MADDecimalCanonicalString(@"1.25e2"), @"125", "positive exponent expands");
	MAD_PASS_EQUAL(MADDecimalCanonicalString(@"1e-3"), @"0.001", "negative exponent expands");
	MAD_PASS_EQUAL(MADDecimalCanonicalString(@"12345678901234567890123456789012345678"),
				   @"12345678901234567890123456789012345678", "38 significant digits fit");
	MAD_PASS(MADDecimalCanonicalString(@"123456789012345678901234567890123456789") == nil,
			 "39 significant digits are rejected");
	MAD_PASS(MADDecimalCanonicalString(@"0.123456789012345678901234567890123456789") == nil,
			 "39 fractional digits are rejected");
	MAD_PASS(MADDecimalCanonicalString(@"not-a-number") == nil, "non-decimal text is rejected");
	MAD_PASS(MADDecimalCanonicalString(@"1e999999") == nil, "an excessive exponent is rejected");
	MAD_PASS(MADDecimalStringIsNonFinite(@"NaN"), "NaN is classified non-finite");
	MAD_PASS(MADDecimalStringIsNonFinite(@"-Infinity"), "-Infinity is classified non-finite");
	MAD_PASS(!MADDecimalStringIsNonFinite(@"1.0"), "finite text is not non-finite");

	NSDecimalNumber *parsed = MADDecimalNumberFromString(@"1158.380");
	MAD_PASS_EQUAL(parsed.stringValue, @"1158.38", "parsed NSDecimalNumber keeps the digits");
	MAD_PASS(MADDecimalNumberFromString(@"NaN") == nil, "NaN does not produce a decimal");
}

static void testDecimalRoundingAndExactComparison(void) {
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"1158.3799999999999", 2), @"1158.38", "binary artifact rounds to scale");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"2.345", 2), @"2.35", "positive tie rounds away from zero");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"-2.345", 2), @"-2.35", "negative tie rounds away from zero");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"-0.004", 2), @"0.00", "small negative rounds to zero without sign");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"-0.00", 2), @"0.00", "negative zero stays unsigned");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"1E-3", 2), @"0.00", "scientific tiny value rounds to zero");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"1234.5", 2), @"1234.50", "shorter fraction is padded");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"1e10", 2), @"10000000000.00", "positive exponent is padded");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"not-a-number", 2), @"not-a-number", "non-decimal text is returned unchanged");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"0.05e2", 0), @"5", "leading zeros before an exponent do not leak into the result");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"0.05e2", 2), @"5.00", "exponent leading zeros with a scale");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"-0.05e2", 0), @"-5", "negative exponent leading zeros");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"0.0049e3", 2), @"4.90", "fractional exponent leading zeros round at scale");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"0", 4), @"0.0000", "zero pads to the requested scale");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"0", 0), @"0", "zero at scale zero stays an integer");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"1234", 0), @"1234", "scale zero keeps an integer");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"-1234", 0), @"-1234", "negative scale zero keeps its sign");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"9.999", 2), @"10.00", "rounding carry grows the integer part");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"99999999999999999999.99995", 4), @"100000000000000000000.0000", "long carry grows the integer part");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"-99999999999999999999.99995", 4), @"-100000000000000000000.0000", "negative long carry keeps its sign");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"0.00009", 4), @"0.0001", "small fraction rounds up at the requested scale");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"0.00004", 4), @"0.0000", "small fraction rounds down at the requested scale");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"1", 38), @"1.00000000000000000000000000000000000000", "maximum scale pads");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"1.5e-40", 38), @"0.00000000000000000000000000000000000000", "tiny exponent rounds to zero at maximum scale");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(@"1.5e40", 4), @"15000000000000000000000000000000000000000.0000", "large exponent grows at scale");
	unichar nul = 0;
	NSString *embeddedNUL = [[@"1" stringByAppendingString: [NSString stringWithCharacters: &nul length: 1]] stringByAppendingString: @"tail"];
	MAD_PASS(MADDecimalCanonicalString(embeddedNUL) == nil, "text after an embedded NUL is rejected");
	MAD_PASS(!MADDecimalStringIsNonFinite(embeddedNUL), "embedded NUL is not a non-finite spelling");
	MAD_PASS_EQUAL(MADDecimalStringAtScale(embeddedNUL, 2), embeddedNUL, "embedded NUL is not a decimal");
	MAD_PASS(MADDecimalStringCompare(embeddedNUL, @"1") == NSOrderedDescending, "comparison includes bytes after an embedded NUL");

	MAD_PASS(MADDecimalStringCompare(@"-10", @"-2.5") == NSOrderedAscending, "negative ordering");
	MAD_PASS(MADDecimalStringCompare(MADDecimalCanonicalString(@"2.50"), MADDecimalCanonicalString(@"2.5")) == NSOrderedSame, "equivalent canonical decimal strings compare equal");
	MAD_PASS(MADDecimalStringCompare(@"1.10", @"1.2") == NSOrderedAscending, "fractional ordering");
	MAD_PASS(MADDecimalStringCompare(@"9007199254740993", @"9007199254740992") == NSOrderedDescending,
			 "exact comparison beyond double precision");
}

MAD_TEST_MAIN("MADDataTypeTests",
	MAD_TEST(testEnumRawValues),
	MAD_TEST(testNameMapping),
	MAD_TEST(testSortSelectorForString),
	MAD_TEST(testSortSelectorForBlob),
	MAD_TEST(testSortSelectorForNumericAndOthers),
	MAD_TEST(testDecimalCanonicalAndExactRange),
	MAD_TEST(testDecimalRoundingAndExactComparison));
