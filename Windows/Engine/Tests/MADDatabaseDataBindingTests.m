//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADDatabaseDataBindingTests.m
//  Linux/Tests
//
//  Ported from MADAPITests/MADDatabaseDataBindingTests.m: the value type that
//  binds a typed value to a query-result field index -- the DataTypeLimited()
//  mapping, the nil/NSNull/unknown-type coercions, the 1-based column number,
//  NSCopying and the coding round trip.
//

#import "MADTestSupport.h"
#import <MADFoundation/MADDataType.h>
#import <Foundation/NSDecimalNumber.h>
#import <MADAPI/MADDatabaseDataBinding.h>

#pragma mark - Default init

static void testInitDefaults(void) {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] init];
	MAD_PASS(binding.value == nil, "the value starts nil");
	MAD_PASS(binding.datatype == MADDataTypeNull, "the type starts Null");
	MAD_PASS(binding.fieldIndex == (NSUInteger)0, "the field index starts at zero");
	MAD_PASS(binding.columnNumber == (NSUInteger)1, "the column number is one-based");
}

#pragma mark - Designated initializer coercions

static void testInitWithStringValue(void) {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString fieldIndex:3 value:@"hello"];
	MAD_PASS_EQUAL(binding.value, @"hello", "the string is stored");
	MAD_PASS(binding.datatype == MADDataTypeString, "the type is the string type");
	MAD_PASS(binding.fieldIndex == (NSUInteger)3, "the field index is stored");
	MAD_PASS(binding.columnNumber == (NSUInteger)4, "the column number is the index plus one");
}

static void testInitWithIntegerValue(void) {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@5];
	MAD_PASS_EQUAL(binding.value, @5, "the number is stored");
	MAD_PASS(binding.datatype == MADDataTypeInteger, "the type is the integer type");
}

static void testInitWithNilValueStoresNSNull(void) {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString fieldIndex:0 value:nil];
	MAD_PASS_EQUAL(binding.value, [NSNull null], "a nil value normalises to NSNull");
	MAD_PASS(binding.datatype == MADDataTypeNull, "the type becomes Null");
}

static void testInitWithNullValueStoresNSNull(void) {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString fieldIndex:0 value:[NSNull null]];
	MAD_PASS(binding.datatype == MADDataTypeNull, "the type becomes Null");
	MAD_PASS_EQUAL(binding.value, [NSNull null], "an explicit NSNull normalises to the same stored form");
}

static void testInitWithUnknownDatatypeCoercesToString(void) {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeUnknown fieldIndex:0 value:@42];
	MAD_PASS_EQUAL(binding.value, @"42", "an unknown type coerces the value to a string");
	MAD_PASS(binding.datatype == MADDataTypeString, "the type becomes String");
}

#pragma mark - DataTypeLimited mappings

static void testDataTypeLimitedIntegerFamily(void) {
	NSArray<NSNumber *> *types = @[
		@(MADDataTypeBit), @(MADDataTypeShort), @(MADDataTypeLong),
		@(MADDataTypeLongLong), @(MADDataTypeInt24), @(MADDataTypeEnum),
	];
	for (NSNumber *boxed in types) {
		MADDataType type = (MADDataType)boxed.intValue;
		MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:type fieldIndex:0 value:@1];
		MAD_PASS(binding.datatype == MADDataTypeInteger, "the integer family limits to Integer");
	}
}

static void testDataTypeLimitedStringFamily(void) {
	NSArray<NSNumber *> *types = @[
		@(MADDataTypeSet), @(MADDataTypeTime), @(MADDataTypeTimeStamp),
		@(MADDataTypeYear), @(MADDataTypeDate), @(MADDataTypeDateTime),
		@(MADDataTypeString), @(MADDataTypeVarChar), @(MADDataTypeGeometry),
	];
	for (NSNumber *boxed in types) {
		MADDataType type = (MADDataType)boxed.intValue;
		MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:type fieldIndex:0 value:@"x"];
		MAD_PASS(binding.datatype == MADDataTypeString, "the string family limits to String");
	}
}

static void testDataTypeLimitedFloatAndDoubleFamily(void) {
	MADDatabaseDataBinding *flt = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeFloat fieldIndex:0 value:@1.5f];
	MAD_PASS(flt.datatype == MADDataTypeFloat, "Float stays Float");

	MADDatabaseDataBinding *dec = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal fieldIndex:0 value:@1.5];
	MAD_PASS(dec.datatype == MADDataTypeDecimal, "Decimal stays Decimal");
	MAD_PASS_EQUAL(dec.value, @"1.5", "the decimal value is exact text");

	MADDatabaseDataBinding *num = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeNumber fieldIndex:0 value:@1];
	MAD_PASS(num.datatype == MADDataTypeDouble, "Number limits to Double");
}

static void testDataTypeLimitedBlob(void) {
	NSData *data = [@"abc" dataUsingEncoding:NSUTF8StringEncoding];
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeBlob fieldIndex:0 value:data];
	MAD_PASS(binding.datatype == MADDataTypeBlob, "Blob stays Blob");
	MAD_PASS_EQUAL(binding.value, data, "the data is stored");
}

#pragma mark - Canonical classes

// The contract (docs/project/registers/BUGS.md, the MADReportFormatter untyped-compare entry): the
// binding stores one canonical class per declared type, converting what the
// type can represent and storing NULL for what it cannot -- never silently as
// another class.

static void testDateFamilyTextParsesOffsets(void) {
	MADDatabaseDataBinding *date = [[MADDatabaseDataBinding alloc]
									initWithDataType:MADDataTypeDate fieldIndex:0 value:@"2026-10-28"];
	MAD_PASS([date.value isKindOfClass:[NSNumber class]], "a date-family text stores its epoch");

	// A clock with a negative offset is still a clock, not a date.
	MADDatabaseDataBinding *time = [[MADDatabaseDataBinding alloc]
									initWithDataType:MADDataTypeTime fieldIndex:0 value:@"14:35:20-05:00"];
	MAD_PASS([time.value isKindOfClass:[NSNumber class]], "the time stores its epoch");
	NSCalendar *utc = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
	utc.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
	NSDateComponents *parts = [utc components:NSCalendarUnitHour | NSCalendarUnitMinute | NSCalendarUnitSecond
									fromDate:[NSDate dateWithTimeIntervalSince1970:[time.value doubleValue]]];
	MAD_PASS(parts.hour == 19 && parts.minute == 35 && parts.second == 20,
			 "the negative offset moves the clock to 19:35:20Z");
}

static void testCanonicalDateFamilyStoresTheEpochNumber(void) {
	NSDate *date = [NSDate dateWithTimeIntervalSince1970:1234567890.5];
	NSArray<NSNumber *> *types = @[
		@(MADDataTypeDate), @(MADDataTypeDateTime),
		@(MADDataTypeTime), @(MADDataTypeTimeStamp),
	];
	for (NSNumber *boxed in types) {
		MADDataType type = (MADDataType)boxed.intValue;
		MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:type fieldIndex:0 value:date];
		MAD_PASS(binding.datatype == MADDataTypeString, "the date family limits to String");
		MAD_PASS([binding.value isKindOfClass:[NSNumber class]], "the date family stores the epoch number");
		MAD_PASS(((NSNumber *)binding.value).doubleValue > 1234567890.0 && ((NSNumber *)binding.value).doubleValue < 1234567891.0,
				 "the epoch is the date's");
	}
}

static void testCanonicalBlobConvertsTextToUtf8Data(void) {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeBlob fieldIndex:0 value:@"abc"];
	MAD_PASS([binding.value isKindOfClass:[NSData class]], "a blob column stores data");
	MAD_PASS_EQUAL(binding.value, [@"abc" dataUsingEncoding:NSUTF8StringEncoding], "the text is stored as its UTF-8 bytes");
}

static void testCanonicalStringConvertsNumbersToText(void) {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString fieldIndex:0 value:@42];
	MAD_PASS_EQUAL(binding.value, @"42", "a string column stores the number's text");
	MAD_PASS(binding.datatype == MADDataTypeString, "the type stays String");
}

static void testCanonicalIntegerConvertsTextByParsing(void) {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@"42"];
	MAD_PASS_EQUAL(binding.value, @42, "an integer column parses the number");
	MAD_PASS(binding.datatype == MADDataTypeInteger, "the type stays Integer");
}

static void testCanonicalUnrepresentableValuesStoreNull(void) {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:[NSData data]];
	MAD_PASS(binding.value == [NSNull null], "data in an integer column stores NULL");

	MADDatabaseDataBinding *stringBinding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString fieldIndex:0 value:[NSDate date]];
	MAD_PASS(stringBinding.value == [NSNull null], "a date in a plain string column stores NULL");
}

static void testCanonicalImageFamilyIsBlob(void) {
	NSData *data = [@"abc" dataUsingEncoding:NSUTF8StringEncoding];
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeImage fieldIndex:0 value:data];
	MAD_PASS(binding.datatype == MADDataTypeBlob, "an image column limits to Blob");
	MAD_PASS_EQUAL(binding.value, data, "the data is stored");

	MADDatabaseDataBinding *textBinding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeImage fieldIndex:0 value:@"abc"];
	MAD_PASS([textBinding.value isKindOfClass:[NSData class]], "text in an image column stores data");
	MAD_PASS_EQUAL(textBinding.value, data, "the UTF-8 bytes are stored");
}

static void testCanonicalRemainingFamilies(void) {
	// Bit is numeric; Set, Year and Geometry are text.
	MADDatabaseDataBinding *bit = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeBit fieldIndex:0 value:@1];
	MAD_PASS(bit.datatype == MADDataTypeInteger, "a bit limits to Integer");
	MAD_PASS_EQUAL(bit.value, @1, "the bit is stored");

	NSArray<NSNumber *> *types = @[@(MADDataTypeSet), @(MADDataTypeYear), @(MADDataTypeGeometry)];
	for (NSNumber *boxed in types) {
		MADDataType type = (MADDataType)boxed.intValue;
		MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:type fieldIndex:0 value:@42];
		MAD_PASS(binding.datatype == MADDataTypeString, "set/year/geometry limit to String");
		MAD_PASS_EQUAL(binding.value, @"42", "the number's text is stored");
	}
}

static void testCanonicalNullColumnWithAValueStringifies(void) {
	// A Null-declared column holding a real value is itself a violation of the
	// table; the value takes the Unknown fallback and stringifies, as it did
	// before the contract.
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeNull fieldIndex:0 value:@42];
	MAD_PASS(binding.datatype == MADDataTypeString, "a null column with a value stringifies to String");
	MAD_PASS_EQUAL(binding.value, @"42", "the value's text is stored");
}

static void testCanonicalDecimalPreservesExactDigits(void) {
	NSDecimalNumber *value = [NSDecimalNumber decimalNumberWithString:@"1158.38"];
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																		  fieldIndex:0
																			   value:value];
	MAD_PASS(binding.datatype == MADDataTypeDecimal, "Decimal stays Decimal");
	MAD_PASS_EQUAL(binding.value, @"1158.38", "1158.38 stays exact");
	MAD_PASS(binding.error == nil, "a valid decimal has no error");

	MADDatabaseDataBinding *wide = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																		   fieldIndex:0
																				value:@"12345678901234567890123456789012345678"];
	MAD_PASS_EQUAL(wide.value, @"12345678901234567890123456789012345678", "38 significant digits stay exact");
	MAD_PASS(wide.error == nil, "a 38-digit integer is valid");

	MADDatabaseDataBinding *fraction = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																			  fieldIndex:0
																				   value:@"0.12345678901234567890123456789012345678"];
	MAD_PASS_EQUAL(fraction.value, @"0.12345678901234567890123456789012345678", "38 fractional digits stay exact");

	MADDatabaseDataBinding *negative = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																			 fieldIndex:0
																				  value:@"-1158.38"];
	MAD_PASS_EQUAL(negative.value, @"-1158.38", "negative decimals keep their sign");

	MADDatabaseDataBinding *negativeZero = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																				   fieldIndex:0
																						value:@"-0.00"];
	MAD_PASS_EQUAL(negativeZero.value, @"0", "negative zero canonicalises to zero");

	MADDatabaseDataBinding *exponent = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																			fieldIndex:0
																				value:@"1.25e2"];
	MAD_PASS_EQUAL(exponent.value, @"125", "exponent form canonicalises");

	NSError *error = nil;
	MADDatabaseDataBinding *padded = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																		   fieldIndex:0
																				value:@"  +001158.3800 "
																				error:&error];
	MAD_PASS(padded != nil, "the error-returning initializer accepts a valid decimal");
	MAD_PASS(error == nil, "a valid decimal leaves the error nil");
	MAD_PASS_EQUAL(padded.value, @"1158.38", "padding and leading zeros canonicalise");
}

static void testLegitimateNullZeroAndEmptyTextAreDistinguished(void) {
	MADDatabaseDataBinding *nullFromNil = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																				 fieldIndex:0
																					  value:nil];
	MAD_PASS(nullFromNil.error == nil, "a nil value is SQL NULL, not a failure");
	MAD_PASS(nullFromNil.datatype == MADDataTypeNull, "a nil value limits to Null");
	MAD_PASS_EQUAL(nullFromNil.value, [NSNull null], "a nil value stores NSNull");

	MADDatabaseDataBinding *nullFromNull = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																				 fieldIndex:0
																					  value:[NSNull null]];
	MAD_PASS(nullFromNull.error == nil, "an NSNull value is SQL NULL");
	MAD_PASS_EQUAL(nullFromNull.value, [NSNull null], "an explicit NSNull stays NSNull");

	MADDatabaseDataBinding *zero = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																		 fieldIndex:0
																			  value:@"0.00"];
	MAD_PASS(zero.error == nil, "zero is a valid decimal");
	MAD_PASS_EQUAL(zero.value, @"0", "zero canonicalises to 0");

	MADDatabaseDataBinding *empty = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																		  fieldIndex:0
																			   value:@""];
	MAD_PASS(empty.error != nil, "empty text in a Decimal column is an explicit failure");
	MAD_PASS(empty.value == nil, "a failed binding has no value (never NSNull)");
	MAD_PASS_EQUAL(empty.error.domain, MADDatabaseDataBindingErrorDomain, "empty decimal uses the binding domain");
	MAD_PASS(empty.error.code == MADDatabaseDataBindingErrorEmptyDecimal, "empty text has the EmptyDecimal code");

	MADDatabaseDataBinding *whitespace = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																				fieldIndex:0
																					value:@"   "];
	MAD_PASS(whitespace.error != nil, "whitespace-only text fails");
	MAD_PASS(whitespace.error.code == MADDatabaseDataBindingErrorEmptyDecimal, "whitespace-only is EmptyDecimal");

	MADDatabaseDataBinding *stringEmpty = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString
																				 fieldIndex:0
																					  value:@""];
	MAD_PASS(stringEmpty.error == nil, "empty text in a String column is valid");
	MAD_PASS_EQUAL(stringEmpty.value, @"", "empty text is preserved in a String column");
	MAD_PASS(![stringEmpty.value isEqual:[NSNull null]], "empty text is distinct from SQL NULL");
}

static void testMalformedAndOutOfRangeDecimalsFailExplicitlyNotAsNull(void) {
	NSArray<NSString *> *outOfRange = @[
		@"123456789012345678901234567890123456789",
		@"0.123456789012345678901234567890123456789",
		@"12345678901234567890123456789012345678.12345678901234567890123456789012345678",
		@"1e999999",
	];
	for (NSString *token in outOfRange) {
		NSError *error = nil;
		MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																			  fieldIndex:4
																				   value:token
																				   error:&error];
		MAD_PASS(binding == nil, "an out-of-range decimal returns no binding");
		MAD_PASS(error != nil, "an out-of-range decimal fills the error");
		MAD_PASS_EQUAL(error.domain, MADDatabaseDataBindingErrorDomain, "out-of-range uses the binding domain");
		MAD_PASS(error.code == MADDatabaseDataBindingErrorDecimalOutOfRange, "out-of-range uses DecimalOutOfRange");
		MAD_PASS_EQUAL(error.userInfo[MADDatabaseDataBindingFieldIndexErrorKey], @4, "field index is reported");
		MAD_PASS_EQUAL(error.userInfo[MADDatabaseDataBindingColumnNumberErrorKey], @5, "one-based column number is reported");

		MADDatabaseDataBinding *legacy = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																				fieldIndex:4
																					 value:token];
		MAD_PASS(legacy != nil, "legacy initializer still returns an object");
		MAD_PASS(legacy.value == nil, "legacy initializer refuses to store NULL");
		MAD_PASS(legacy.error != nil, "legacy initializer records the failure");
		MAD_PASS(legacy.error.code == MADDatabaseDataBindingErrorDecimalOutOfRange, "legacy carries DecimalOutOfRange");
		MAD_PASS(![legacy.value isEqual:[NSNull null]], "the failed value is not NSNull");
	}

	NSArray<NSString *> *malformed = @[@"not-a-number", @"12.3.4", @"1,234.56", @"--1", @"12abc"];
	for (NSString *token in malformed) {
		NSError *error = nil;
		MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																			  fieldIndex:0
																				   value:token
																				   error:&error];
		MAD_PASS(binding == nil, "malformed decimal returns no binding");
		MAD_PASS(error != nil, "malformed decimal fills the error");
		MAD_PASS(error.code == MADDatabaseDataBindingErrorInvalidDecimal, "malformed decimal uses InvalidDecimal");
	}

	NSData *data = [NSData data];
	MADDatabaseDataBinding *unsupported = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																				 fieldIndex:0
																					  value:data];
	MAD_PASS(unsupported.value == nil, "unsupported value class stores no value");
	MAD_PASS(unsupported.error != nil, "unsupported value class reports an error");
	MAD_PASS(unsupported.error.code == MADDatabaseDataBindingErrorUnrepresentableDecimalValue,
			 "unsupported value class uses UnrepresentableDecimalValue");

	NSString *sensitive = @"4111111111111111.99x";
	MADDatabaseDataBinding *rejected = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																			 fieldIndex:0
																				  value:sensitive];
	MAD_PASS(rejected.error != nil, "the malformed token is rejected");
	MAD_PASS(![rejected.error.localizedFailureReason containsString:@"4111111111111111"],
			 "the diagnostic does not include the rejected value");
}

static void testNonFiniteDecimalIsPreservedForDownstreamRejection(void) {
	for (NSString *token in @[@"NaN", @"Infinity", @"-Infinity"]) {
		NSError *error = nil;
		MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																			  fieldIndex:0
																				   value:token
																				   error:&error];
		MAD_PASS(binding != nil, "a non-finite token still creates a binding");
		MAD_PASS(error == nil, "a non-finite token is not a parse failure");
		MAD_PASS_EQUAL(binding.value, token, "the non-finite token is preserved as text");
		MAD_PASS(binding.datatype == MADDataTypeDecimal, "the binding remains Decimal");
		MAD_PASS(![binding.value isEqual:[NSNull null]], "a non-finite token is never turned into NULL");
	}
	MADDatabaseDataBinding *nanDecimal = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																				 fieldIndex:0
																					  value:[NSDecimalNumber decimalNumberWithString:@"NaN"]];
	MAD_PASS(nanDecimal != nil && nanDecimal.error == nil, "NSDecimalNumber NaN is preserved");
	MAD_PASS_EQUAL(nanDecimal.value, @"NaN", "NSDecimalNumber NaN stores the token");
}

#pragma mark - NSCopying

static void testCopy(void) {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString fieldIndex:2 value:@"hello"];
	MADDatabaseDataBinding *copy = [binding copy];

	MAD_PASS(copy != binding, "the copy is a different object");
	MAD_PASS_EQUAL(copy.value, @"hello", "the value survives the copy");
	MAD_PASS(copy.datatype == MADDataTypeString, "the type survives");
	MAD_PASS(copy.fieldIndex == (NSUInteger)2, "the field index survives");
	MAD_PASS(copy.columnNumber == (NSUInteger)3, "the column number survives");
}

#pragma mark - NSSecureCoding

static void testSupportsSecureCoding(void) {
	MAD_PASS([MADDatabaseDataBinding supportsSecureCoding], "the class claims secure coding");
}

static void testNSCodingRoundTrip(void) {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString fieldIndex:2 value:@"hello"];
#if __APPLE__
	NSData *data = [NSKeyedArchiver archivedDataWithRootObject:binding requiringSecureCoding:YES error:NULL];
	MADDatabaseDataBinding *decoded = [NSKeyedUnarchiver unarchivedObjectOfClass:[MADDatabaseDataBinding class] fromData:data error:NULL];
#else
	// GNUstep has no secure-coding path (the toolchain probe records the need);
	// the round trip is asserted on the permissive path it does have.
	NSData *data = [NSKeyedArchiver archivedDataWithRootObject:binding requiringSecureCoding:NO error:NULL];
	MADDatabaseDataBinding *decoded = [NSKeyedUnarchiver unarchiveTopLevelObjectWithData:data error:NULL];
#endif
	MAD_PASS(decoded != nil, "the binding round trips");
	MAD_PASS_EQUAL(decoded.value, @"hello", "the value survives the round trip");
	MAD_PASS(decoded.datatype == MADDataTypeString, "the type survives");
	MAD_PASS(decoded.fieldIndex == (NSUInteger)2, "the field index survives");
}

MAD_TEST_MAIN("MADDatabaseDataBindingTests",
	MAD_TEST(testInitDefaults),
	MAD_TEST(testInitWithStringValue),
	MAD_TEST(testInitWithIntegerValue),
	MAD_TEST(testInitWithNilValueStoresNSNull),
	MAD_TEST(testInitWithNullValueStoresNSNull),
	MAD_TEST(testInitWithUnknownDatatypeCoercesToString),
	MAD_TEST(testDataTypeLimitedIntegerFamily),
	MAD_TEST(testDataTypeLimitedStringFamily),
	MAD_TEST(testDataTypeLimitedFloatAndDoubleFamily),
	MAD_TEST(testDataTypeLimitedBlob),
	MAD_TEST(testDateFamilyTextParsesOffsets),
	MAD_TEST(testCanonicalDateFamilyStoresTheEpochNumber),
	MAD_TEST(testCanonicalBlobConvertsTextToUtf8Data),
	MAD_TEST(testCanonicalStringConvertsNumbersToText),
	MAD_TEST(testCanonicalIntegerConvertsTextByParsing),
	MAD_TEST(testCanonicalUnrepresentableValuesStoreNull),
	MAD_TEST(testCanonicalImageFamilyIsBlob),
	MAD_TEST(testCanonicalRemainingFamilies),
	MAD_TEST(testCanonicalNullColumnWithAValueStringifies),
	MAD_TEST(testCanonicalDecimalPreservesExactDigits),
	MAD_TEST(testLegitimateNullZeroAndEmptyTextAreDistinguished),
	MAD_TEST(testMalformedAndOutOfRangeDecimalsFailExplicitlyNotAsNull),
	MAD_TEST(testNonFiniteDecimalIsPreservedForDownstreamRejection),
	MAD_TEST(testCopy),
	MAD_TEST(testSupportsSecureCoding),
	MAD_TEST(testNSCodingRoundTrip));
