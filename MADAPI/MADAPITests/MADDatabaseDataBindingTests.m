//
//  MADDatabaseDataBindingTests.m
//  MADAPITests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Tier 2 coverage for MADDatabaseDataBinding: the value type that binds a
//  typed value to a query-result field index.  Exercises the private
//  DataTypeLimited() mapping, the nil / NSNull / unknown-type coercions, the
//  1-based column number, and NSCopying / NSSecureCoding.
//

#import <XCTest/XCTest.h>

#import <MADFoundation/MADDataType.h>
#import <MADAPI/MADDatabaseDataBinding.h>

@interface MADDatabaseDataBindingTests : XCTestCase
@end

@implementation MADDatabaseDataBindingTests

#pragma mark - Default init

- (void)testInitDefaults {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] init];
	XCTAssertNil(binding.value);
	XCTAssertEqual(binding.datatype, MADDataTypeNull);
	XCTAssertEqual(binding.fieldIndex, (NSUInteger)0);
	XCTAssertEqual(binding.columnNumber, (NSUInteger)1);
}

#pragma mark - Designated initializer coercions

- (void)testInitWithStringValue {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString fieldIndex:3 value:@"hello"];
	XCTAssertEqualObjects(binding.value, @"hello");
	XCTAssertEqual(binding.datatype, MADDataTypeString);
	XCTAssertEqual(binding.fieldIndex, (NSUInteger)3);
	XCTAssertEqual(binding.columnNumber, (NSUInteger)4);
}

- (void)testInitWithIntegerValue {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@5];
	XCTAssertEqualObjects(binding.value, @5);
	XCTAssertEqual(binding.datatype, MADDataTypeInteger);
}

- (void)testInitWithNilValueStoresNSNull {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString fieldIndex:0 value:nil];
	XCTAssertEqualObjects(binding.value, [NSNull null]);
	XCTAssertEqual(binding.datatype, MADDataTypeNull);
}

- (void)testInitWithNullValueStoresNSNull {
	// A nil value and an explicit [NSNull null] now normalise to the same stored form.
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString fieldIndex:0 value:[NSNull null]];
	XCTAssertEqual(binding.datatype, MADDataTypeNull);
	XCTAssertEqualObjects(binding.value, [NSNull null]);
}

- (void)testInitWithUnknownDatatypeCoercesToString {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeUnknown fieldIndex:0 value:@42];
	XCTAssertEqualObjects(binding.value, @"42");
	XCTAssertEqual(binding.datatype, MADDataTypeString);
}

- (void)testDateFamilyTextIsParsedNotTreatedAsAnEpoch {
	MADDatabaseDataBinding *date = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDate
																		 fieldIndex:0 value:@"2026-10-28"];
	XCTAssertTrue([date.value isKindOfClass:[NSNumber class]]);
	NSCalendar *calendar = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
	// The parser anchors a date-only value at UTC; read the components in the same
	// zone so the assertion does not depend on the machine's local time zone.
	calendar.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
	NSDateComponents *parts = [calendar components:NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay
										  fromDate:[NSDate dateWithTimeIntervalSince1970:[date.value doubleValue]]];
	XCTAssertEqual(parts.year, 2026);
	XCTAssertEqual(parts.month, 10);
	XCTAssertEqual(parts.day, 28);

	MADDatabaseDataBinding *timestamp = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDateTime
																			  fieldIndex:0
																				   value:@"2026-10-28T14:35:20.123456+05:30"];
	XCTAssertTrue([timestamp.value isKindOfClass:[NSNumber class]]);
	NSCalendar *utc = [[NSCalendar alloc] initWithCalendarIdentifier:NSCalendarIdentifierGregorian];
	utc.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
	NSDateComponents *expected = [[NSDateComponents alloc] init];
	expected.year = 2026; expected.month = 10; expected.day = 28;
	expected.hour = 9; expected.minute = 5; expected.second = 20; expected.nanosecond = 123456000;
	NSDate *expectedDate = [utc dateFromComponents:expected];
	XCTAssertEqualWithAccuracy([timestamp.value doubleValue], expectedDate.timeIntervalSince1970, 0.001);

	MADDatabaseDataBinding *time = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeTime
																		 fieldIndex:0 value:@"14:35:20.654321"];
	XCTAssertTrue([time.value isKindOfClass:[NSNumber class]]);
	NSDateComponents *timeParts = [calendar components:NSCalendarUnitHour | NSCalendarUnitMinute | NSCalendarUnitSecond
											   fromDate:[NSDate dateWithTimeIntervalSince1970:[time.value doubleValue]]];
	XCTAssertEqual(timeParts.hour, 14);
	XCTAssertEqual(timeParts.minute, 35);
	XCTAssertEqual(timeParts.second, 20);

	// A time with a negative offset is still a clock, not a date: '-' must not
	// send it down the date branch and store the leading 14 as an epoch.
	MADDatabaseDataBinding *offsetTime = [[MADDatabaseDataBinding alloc]
										  initWithDataType:MADDataTypeTime
												fieldIndex:0 value:@"14:35:20-05:00"];
	XCTAssertTrue([offsetTime.value isKindOfClass:[NSNumber class]]);
	NSDateComponents *offsetParts = [utc components:NSCalendarUnitHour | NSCalendarUnitMinute |
									 NSCalendarUnitSecond
										  fromDate:[NSDate dateWithTimeIntervalSince1970:[offsetTime.value doubleValue]]];
	XCTAssertEqual(offsetParts.hour, 19);
	XCTAssertEqual(offsetParts.minute, 35);
	XCTAssertEqual(offsetParts.second, 20);
}

#pragma mark - DataTypeLimited mappings

- (void)testDataTypeLimitedIntegerFamily {
	NSArray<NSNumber *> *types = @[
		@(MADDataTypeBit), @(MADDataTypeShort), @(MADDataTypeLong),
		@(MADDataTypeLongLong), @(MADDataTypeInt24), @(MADDataTypeEnum),
	];
	for (NSNumber *boxed in types) {
		MADDataType type = (MADDataType)boxed.intValue;
		MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:type fieldIndex:0 value:@1];
		XCTAssertEqual(binding.datatype, MADDataTypeInteger, @"%@ should limit to Integer", NSStringFromMADDataType(type));
	}
}

- (void)testDataTypeLimitedStringFamily {
	NSArray<NSNumber *> *types = @[
		@(MADDataTypeSet), @(MADDataTypeTime), @(MADDataTypeTimeStamp),
		@(MADDataTypeYear), @(MADDataTypeDate), @(MADDataTypeDateTime),
		@(MADDataTypeString), @(MADDataTypeVarChar), @(MADDataTypeGeometry),
	];
	for (NSNumber *boxed in types) {
		MADDataType type = (MADDataType)boxed.intValue;
		MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:type fieldIndex:0 value:@"x"];
		XCTAssertEqual(binding.datatype, MADDataTypeString, @"%@ should limit to String", NSStringFromMADDataType(type));
	}
}

- (void)testDataTypeLimitedFloatAndDoubleFamily {
	MADDatabaseDataBinding *flt = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeFloat fieldIndex:0 value:@1.5f];
	XCTAssertEqual(flt.datatype, MADDataTypeFloat);

	MADDatabaseDataBinding *dec = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal fieldIndex:0 value:@1.5];
	XCTAssertEqual(dec.datatype, MADDataTypeDecimal);
	XCTAssertEqualObjects(dec.value, @"1.5");

	MADDatabaseDataBinding *num = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeNumber fieldIndex:0 value:@1];
	XCTAssertEqual(num.datatype, MADDataTypeDouble);
}

- (void)testDataTypeLimitedBlob {
	NSData *data = [@"abc" dataUsingEncoding:NSUTF8StringEncoding];
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeBlob fieldIndex:0 value:data];
	XCTAssertEqual(binding.datatype, MADDataTypeBlob);
	XCTAssertEqualObjects(binding.value, data);
}

#pragma mark - Canonical classes

// The contract (docs/project/registers/BUGS.md, the MADReportFormatter untyped-compare entry): the
// binding stores one canonical class per declared type, converting what the
// type can represent and storing NULL for what it cannot -- never silently as
// another class.

- (void)testCanonicalDateFamilyStoresTheEpochNumber {
	NSDate *date = [NSDate dateWithTimeIntervalSince1970:1234567890.5];
	for (NSNumber *boxed in @[@(MADDataTypeDate), @(MADDataTypeDateTime), @(MADDataTypeTime), @(MADDataTypeTimeStamp)]) {
		MADDataType type = (MADDataType)boxed.intValue;
		MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:type fieldIndex:0 value:date];
		XCTAssertEqual(binding.datatype, MADDataTypeString, @"%@ limits to String", NSStringFromMADDataType(type));
		XCTAssertTrue([binding.value isKindOfClass:[NSNumber class]], @"%@ stores the epoch number", NSStringFromMADDataType(type));
		XCTAssertEqualWithAccuracy(((NSNumber *)binding.value).doubleValue, 1234567890.5, 0.001);
	}
}

- (void)testCanonicalBlobConvertsTextToUtf8Data {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeBlob fieldIndex:0 value:@"abc"];
	XCTAssertTrue([binding.value isKindOfClass:[NSData class]]);
	XCTAssertEqualObjects(binding.value, [@"abc" dataUsingEncoding:NSUTF8StringEncoding]);
}

- (void)testCanonicalStringConvertsNumbersToText {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString fieldIndex:0 value:@42];
	XCTAssertEqualObjects(binding.value, @"42");
	XCTAssertEqual(binding.datatype, MADDataTypeString);
}

- (void)testCanonicalIntegerConvertsTextByParsing {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@"42"];
	XCTAssertEqualObjects(binding.value, @42);
	XCTAssertEqual(binding.datatype, MADDataTypeInteger);
}

- (void)testCanonicalUnrepresentableValuesStoreNull {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:[NSData data]];
	XCTAssertEqual(binding.value, [NSNull null]);

	MADDatabaseDataBinding *stringBinding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString fieldIndex:0 value:[NSDate date]];
	XCTAssertEqual(stringBinding.value, [NSNull null]);
}

- (void)testCanonicalImageFamilyIsBlob {
	NSData *data = [@"abc" dataUsingEncoding:NSUTF8StringEncoding];
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeImage fieldIndex:0 value:data];
	XCTAssertEqual(binding.datatype, MADDataTypeBlob);
	XCTAssertEqualObjects(binding.value, data);

	MADDatabaseDataBinding *textBinding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeImage fieldIndex:0 value:@"abc"];
	XCTAssertTrue([textBinding.value isKindOfClass:[NSData class]]);
	XCTAssertEqualObjects(textBinding.value, data);
}

- (void)testCanonicalRemainingFamilies {
	// Bit is numeric; Set, Year and Geometry are text.
	MADDatabaseDataBinding *bit = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeBit fieldIndex:0 value:@1];
	XCTAssertEqual(bit.datatype, MADDataTypeInteger);
	XCTAssertEqualObjects(bit.value, @1);

	for (NSNumber *boxed in @[@(MADDataTypeSet), @(MADDataTypeYear), @(MADDataTypeGeometry)]) {
		MADDataType type = (MADDataType)boxed.intValue;
		MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:type fieldIndex:0 value:@42];
		XCTAssertEqual(binding.datatype, MADDataTypeString, @"%@ limits to String", NSStringFromMADDataType(type));
		XCTAssertEqualObjects(binding.value, @"42", @"%@ stores the number's text", NSStringFromMADDataType(type));
	}
}

- (void)testCanonicalNullColumnWithAValueStringifies {
	// A Null-declared column holding a real value is itself a violation of the
	// table; the value takes the Unknown fallback and stringifies, as it did
	// before the contract.
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeNull fieldIndex:0 value:@42];
	XCTAssertEqual(binding.datatype, MADDataTypeString);
	XCTAssertEqualObjects(binding.value, @"42");
}

- (void)testCanonicalDecimalPreservesExactDigits {
	NSDecimalNumber *value = [NSDecimalNumber decimalNumberWithString:@"1158.38"];
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																		  fieldIndex:0
																			   value:value];
	XCTAssertEqual(binding.datatype, MADDataTypeDecimal);
	XCTAssertEqualObjects(binding.value, @"1158.38");
	XCTAssertNil(binding.error);

	MADDatabaseDataBinding *wide = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																		 fieldIndex:0
																			  value:@"12345678901234567890123456789012345678"];
	XCTAssertEqualObjects(wide.value, @"12345678901234567890123456789012345678");
	XCTAssertNil(wide.error);

	MADDatabaseDataBinding *largeFraction = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																					fieldIndex:0
																						 value:@"0.12345678901234567890123456789012345678"];
	XCTAssertEqualObjects(largeFraction.value, @"0.12345678901234567890123456789012345678");
	XCTAssertNil(largeFraction.error);

	MADDatabaseDataBinding *negative = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																			fieldIndex:0
																				value:@"-1158.38"];
	XCTAssertEqualObjects(negative.value, @"-1158.38");

	MADDatabaseDataBinding *negativeZero = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																				 fieldIndex:0
																					  value:@"-0.00"];
	XCTAssertEqualObjects(negativeZero.value, @"0");

	MADDatabaseDataBinding *exponent = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																			fieldIndex:0
																				value:@"1.25e2"];
	XCTAssertEqualObjects(exponent.value, @"125");

	NSError *error = nil;
	MADDatabaseDataBinding *padded = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																		   fieldIndex:0
																				value:@"  +001158.3800 "
																				error:&error];
	XCTAssertNotNil(padded);
	XCTAssertNil(error);
	XCTAssertEqualObjects(padded.value, @"1158.38");
	XCTAssertEqual(padded.datatype, MADDataTypeDecimal);
}

- (void)testLegitimateNullZeroAndEmptyTextAreDistinguished {
	MADDatabaseDataBinding *nullFromNil = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																				 fieldIndex:0
																					  value:nil];
	XCTAssertNil(nullFromNil.error);
	XCTAssertEqual(nullFromNil.datatype, MADDataTypeNull);
	XCTAssertEqualObjects(nullFromNil.value, [NSNull null]);

	MADDatabaseDataBinding *nullFromNull = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																				 fieldIndex:0
																					  value:[NSNull null]];
	XCTAssertNil(nullFromNull.error);
	XCTAssertEqualObjects(nullFromNull.value, [NSNull null]);

	MADDatabaseDataBinding *zero = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																		 fieldIndex:0
																			  value:@"0.00"];
	XCTAssertNil(zero.error);
	XCTAssertEqualObjects(zero.value, @"0");

	MADDatabaseDataBinding *empty = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																		  fieldIndex:0
																			   value:@""];
	XCTAssertNotNil(empty.error, @"empty text in a Decimal column is an explicit failure, not SQL NULL");
	XCTAssertNil(empty.value);
	XCTAssertEqualObjects(empty.error.domain, MADDatabaseDataBindingErrorDomain);
	XCTAssertEqual(empty.error.code, MADDatabaseDataBindingErrorEmptyDecimal);

	MADDatabaseDataBinding *whitespace = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																				fieldIndex:0
																					value:@"   "];
	XCTAssertNotNil(whitespace.error);
	XCTAssertNil(whitespace.value);
	XCTAssertEqual(whitespace.error.code, MADDatabaseDataBindingErrorEmptyDecimal);

	// A string column keeps empty text as empty text, distinct from SQL NULL.
	MADDatabaseDataBinding *stringEmpty = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString
																				 fieldIndex:0
																					  value:@""];
	XCTAssertNil(stringEmpty.error);
	XCTAssertEqualObjects(stringEmpty.value, @"");
	XCTAssertNotEqualObjects(stringEmpty.value, [NSNull null]);
}

- (void)testMalformedAndOutOfRangeDecimalsFailExplicitlyNotAsNull {
	NSArray<NSString *> *outOfRange = @[
		@"123456789012345678901234567890123456789",              // 39 significant digits
		@"0.123456789012345678901234567890123456789",            // 39 fractional digits
		@"12345678901234567890123456789012345678.12345678901234567890123456789012345678",
		@"1e999999",
	];
	for (NSString *token in outOfRange) {
		NSError *error = nil;
		MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																			  fieldIndex:4
																				   value:token
																				   error:&error];
		XCTAssertNil(binding, @"out-of-range decimal must not create a binding: %@", token);
		XCTAssertNotNil(error);
		XCTAssertEqualObjects(error.domain, MADDatabaseDataBindingErrorDomain);
		XCTAssertEqual(error.code, MADDatabaseDataBindingErrorDecimalOutOfRange);
		XCTAssertEqualObjects(error.userInfo[MADDatabaseDataBindingFieldIndexErrorKey], @4);
		XCTAssertEqualObjects(error.userInfo[MADDatabaseDataBindingColumnNumberErrorKey], @5);

		MADDatabaseDataBinding *legacy = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																				fieldIndex:4
																					 value:token];
		XCTAssertNotNil(legacy, @"legacy initializer still returns a binding object");
		XCTAssertNil(legacy.value, @"invalid decimal is not silently stored as NULL");
		XCTAssertNotNil(legacy.error);
		XCTAssertEqual(legacy.error.code, MADDatabaseDataBindingErrorDecimalOutOfRange);
		XCTAssertFalse([legacy.value isEqual:[NSNull null]]);
	}

	NSArray<NSString *> *malformed = @[
		@"not-a-number",
		@"12.3.4",
		@"1,234.56",
		@"--1",
		@"12abc",
		@"\0",
	];
	for (NSString *token in malformed) {
		NSError *error = nil;
		MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																			  fieldIndex:0
																				   value:token
																				   error:&error];
		XCTAssertNil(binding);
		XCTAssertNotNil(error);
		XCTAssertEqualObjects(error.domain, MADDatabaseDataBindingErrorDomain);
		XCTAssertEqual(error.code, MADDatabaseDataBindingErrorInvalidDecimal, @"%@", token);
	}

	NSData *data = [NSData data];
	MADDatabaseDataBinding *unsupported = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																				 fieldIndex:0
																					  value:data];
	XCTAssertNil(unsupported.value);
	XCTAssertNotNil(unsupported.error);
	XCTAssertEqual(unsupported.error.code, MADDatabaseDataBindingErrorUnrepresentableDecimalValue);

	// The diagnostic must not expose the values it rejects.
	NSString *sensitive = @"4111111111111111.99";
	MADDatabaseDataBinding *rejected = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																			 fieldIndex:0
																				  value:[sensitive stringByAppendingString:@"x"]];
	XCTAssertNotNil(rejected.error);
	XCTAssertFalse([rejected.error.localizedFailureReason containsString:sensitive]);
	XCTAssertFalse([rejected.error.localizedDescription containsString:sensitive]);
}

- (void)testNonFiniteDecimalIsPreservedForDownstreamRejection {
	// NaN and Infinity are not malformed finite text; the binding keeps the
	// server token as text so refresh/read paths reject it rather than storing NULL.
	for (NSString *token in @[@"NaN", @"Infinity", @"-Infinity"]) {
		NSError *error = nil;
		MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																			  fieldIndex:0
																				   value:token
																				   error:&error];
		XCTAssertNotNil(binding);
		XCTAssertNil(error);
		XCTAssertEqualObjects(binding.value, token);
		XCTAssertEqual(binding.datatype, MADDataTypeDecimal);
		XCTAssertNotEqualObjects(binding.value, [NSNull null]);
	}

	MADDatabaseDataBinding *nanDecimal = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																				 fieldIndex:0
																					  value:[NSDecimalNumber decimalNumberWithString:@"NaN"]];
	XCTAssertNotNil(nanDecimal);
	XCTAssertNil(nanDecimal.error);
	XCTAssertEqualObjects(nanDecimal.value, @"NaN");
}

#pragma mark - NSCopying

- (void)testCopy {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString fieldIndex:2 value:@"hello"];
	MADDatabaseDataBinding *copy = [binding copy];

	XCTAssertNotEqual(copy, binding);
	XCTAssertEqualObjects(copy.value, @"hello");
	XCTAssertEqual(copy.datatype, MADDataTypeString);
	XCTAssertEqual(copy.fieldIndex, (NSUInteger)2);
	XCTAssertEqual(copy.columnNumber, (NSUInteger)3);

	MADDatabaseDataBinding *failed = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																		   fieldIndex:1
																				value:@"not-a-number"];
	MADDatabaseDataBinding *failedCopy = [failed copy];
	XCTAssertNotNil(failedCopy.error);
	XCTAssertEqual(failedCopy.error.code, MADDatabaseDataBindingErrorInvalidDecimal);
	XCTAssertNil(failedCopy.value);
}

#pragma mark - NSSecureCoding

- (void)testSupportsSecureCoding {
	XCTAssertTrue([MADDatabaseDataBinding supportsSecureCoding]);
}

- (void)testNSCodingRoundTrip {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString fieldIndex:2 value:@"hello"];
	NSData *data = [NSKeyedArchiver archivedDataWithRootObject:binding requiringSecureCoding:YES error:NULL];
	MADDatabaseDataBinding *decoded = [NSKeyedUnarchiver unarchivedObjectOfClass:[MADDatabaseDataBinding class] fromData:data error:NULL];

	XCTAssertNotNil(decoded);
	XCTAssertEqualObjects(decoded.value, @"hello");
	XCTAssertEqual(decoded.datatype, MADDataTypeString);
	XCTAssertEqual(decoded.fieldIndex, (NSUInteger)2);
}

@end
