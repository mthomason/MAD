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
#import <Foundation/NSException.h>

#import <MADFoundation/MADDataType.h>
#import <MADAPI/MADDatabaseDataBinding.h>
#include <limits.h>

@interface MADDatabaseDataBindingTests : XCTestCase
@end

static MADDatabaseDataBinding *MADBindingTestMalformed(MADDataType datatype, id value, NSUInteger fieldIndex) {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString
																			fieldIndex:fieldIndex
																				value:@"seed"];
	[binding setValue:value forKey:@"value"];
	[binding setValue:@(datatype) forKey:@"datatype"];
	return binding;
}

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

#pragma mark - MADDatabaseParameter

- (void)testDatabaseParameterFactoriesAndNull {
	MADDatabaseParameter *integer = [MADDatabaseParameter integerParameterWithValue: LLONG_MIN];
	XCTAssertEqual(integer.kind, MADDatabaseParameterKindInteger);
	XCTAssertFalse(integer.isNull);
	XCTAssertEqualObjects(integer.value, @(LLONG_MIN));

	MADDatabaseParameter *decimal = [MADDatabaseParameter decimalParameterWithValue: @"0012.50" precision: 38 scale: 18];
	XCTAssertEqual(decimal.kind, MADDatabaseParameterKindDecimal);
	XCTAssertEqual(decimal.precision, (NSUInteger)38);
	XCTAssertEqual(decimal.scale, (NSUInteger)18);
	XCTAssertEqualObjects(decimal.value, @"0012.50");

	MADDatabaseParameter *text = [MADDatabaseParameter textParameterWithValue: @"O'Brien"];
	XCTAssertEqual(text.kind, MADDatabaseParameterKindText);
	XCTAssertEqualObjects(text.value, @"O'Brien");

	MADDatabaseParameter *flag = [MADDatabaseParameter booleanParameterWithValue: YES];
	XCTAssertEqual(flag.kind, MADDatabaseParameterKindBoolean);
	XCTAssertEqualObjects(flag.value, @YES);

	MADDatabaseParameter *date = [MADDatabaseParameter dateParameterWithValue: @"2026-02-28"];
	MADDatabaseParameter *time = [MADDatabaseParameter timeParameterWithValue: @"23:59:59.125"];
	MADDatabaseParameter *timestamp = [MADDatabaseParameter timestampParameterWithValue: @"2026-02-28T23:59:59"];
	MADDatabaseParameter *timestamptz = [MADDatabaseParameter timestamptzParameterWithValue: @"2026-02-28T23:59:59+05:30"];
	XCTAssertEqual(date.kind, MADDatabaseParameterKindDate);
	XCTAssertEqual(time.kind, MADDatabaseParameterKindTime);
	XCTAssertEqual(timestamp.kind, MADDatabaseParameterKindTimestamp);
	XCTAssertEqual(timestamptz.kind, MADDatabaseParameterKindTimestamptz);

	MADDatabaseParameter *nullValue = [MADDatabaseParameter nullParameterWithKind: MADDatabaseParameterKindDecimal
																	   precision: 12
																		   scale: 2];
	XCTAssertEqual(nullValue.kind, MADDatabaseParameterKindDecimal);
	XCTAssertTrue(nullValue.isNull);
	XCTAssertNil(nullValue.value);
	XCTAssertEqual(nullValue.precision, (NSUInteger)12);
	XCTAssertEqual(nullValue.scale, (NSUInteger)2);

	MADDatabaseParameter *nilValue = [[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindText
																		  value: nil
																	  precision: 0
																		  scale: 0];
	XCTAssertTrue(nilValue.isNull);
	XCTAssertNil(nilValue.value);
}

- (void)testDatabaseParameterRejectsMismatchedValues {
	XCTAssertThrowsSpecificNamed([[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindInteger
																	  value: @"1"
																  precision: 0
																	  scale: 0],
								 NSException, NSInvalidArgumentException);
	XCTAssertThrowsSpecificNamed([[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindText
																	  value: @1
																  precision: 0
																	  scale: 0],
								 NSException, NSInvalidArgumentException);
	XCTAssertThrowsSpecificNamed([[MADDatabaseParameter alloc] initWithKind: (MADDatabaseParameterKind)99
																	  value: nil
																  precision: 0
																	  scale: 0],
								 NSException, NSInvalidArgumentException);
}

- (void)testDatabaseParameterRejectsInvalidIntegerAndBooleanValues {
	XCTAssertThrowsSpecificNamed([[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindInteger
																	  value: @3.5
																  precision: 0
																	  scale: 0],
								 NSException, NSInvalidArgumentException);
	XCTAssertThrowsSpecificNamed([[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindInteger
																	  value: @(1e30)
																  precision: 0
																	  scale: 0],
								 NSException, NSInvalidArgumentException);
	NSNumber *unsignedMax = [NSNumber numberWithUnsignedLongLong: ULLONG_MAX];
	XCTAssertThrowsSpecificNamed([[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindInteger
																	  value: unsignedMax
																  precision: 0
																	  scale: 0],
								 NSException, NSInvalidArgumentException);
	XCTAssertThrowsSpecificNamed([[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindBoolean
																	  value: @2
																  precision: 0
																	  scale: 0],
								 NSException, NSInvalidArgumentException);
	XCTAssertThrowsSpecificNamed([[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindBoolean
																	  value: @(-1)
																  precision: 0
																	  scale: 0],
								 NSException, NSInvalidArgumentException);
	XCTAssertThrowsSpecificNamed([[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindBoolean
																	  value: @0.5
																  precision: 0
																	  scale: 0],
								 NSException, NSInvalidArgumentException);

	MADDatabaseParameter *integralDouble = [[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindInteger
																				 value: @3.0
																			 precision: 0
																				 scale: 0];
	XCTAssertEqualObjects(integralDouble.value, @3);
	MADDatabaseParameter *numericTrue = [[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindBoolean
																			 value: @1
																		 precision: 0
																			 scale: 0];
	MADDatabaseParameter *numericFalse = [[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindBoolean
																			  value: @0
																		  precision: 0
																			  scale: 0];
	XCTAssertEqualObjects(numericTrue.value, @YES);
	XCTAssertEqualObjects(numericFalse.value, @NO);
}

- (void)testDatabaseParameterRejectsInvalidDecimalAndTemporalValues {
	NSArray<NSString *> *badDecimals = @[
		@"", @"NaN", @"Inf", @"-Infinity", @"1.2.3", @"12x", @"1 2", @"12\0x",
	];
	for (NSString *bad in badDecimals) {
		XCTAssertThrowsSpecificNamed([MADDatabaseParameter decimalParameterWithValue: bad precision: 10 scale: 2],
									 NSException, NSInvalidArgumentException);
	}
	XCTAssertThrowsSpecificNamed([MADDatabaseParameter decimalParameterWithValue: @"1.5" precision: 39 scale: 0],
								 NSException, NSInvalidArgumentException);
	XCTAssertThrowsSpecificNamed([MADDatabaseParameter decimalParameterWithValue: @"1.5" precision: 10 scale: 11],
								 NSException, NSInvalidArgumentException);
	XCTAssertThrowsSpecificNamed([MADDatabaseParameter decimalParameterWithValue: @"1.5" precision: 0 scale: 39],
								 NSException, NSInvalidArgumentException);
	XCTAssertThrowsSpecificNamed([[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindDecimal
																	  value: nil
																  precision: 39
																	  scale: 0],
								 NSException, NSInvalidArgumentException);
	MADDatabaseParameter *noncanonical = [MADDatabaseParameter decimalParameterWithValue: @"+0012.500e-1"
																			  precision: 10
																				  scale: 3];
	XCTAssertEqualObjects(noncanonical.value, @"+0012.500e-1");

	NSArray<NSString *> *badDates = @[
		@"", @"2026-02-30", @"2026-13-01", @"2026-2-28", @"2026-02-28T00:00:00", @"2026-02-28\0x",
	];
	for (NSString *bad in badDates) {
		XCTAssertThrowsSpecificNamed([MADDatabaseParameter dateParameterWithValue: bad],
									 NSException, NSInvalidArgumentException);
	}
	NSArray<NSString *> *badTimes = @[
		@"24:00:00", @"23:60:00", @"23:59:60", @"23:59", @"23:59:59.1234567890",
		@"23:59:59+05:30", @"23:59:59.1\0",
	];
	for (NSString *bad in badTimes) {
		XCTAssertThrowsSpecificNamed([MADDatabaseParameter timeParameterWithValue: bad],
									 NSException, NSInvalidArgumentException);
	}
	NSArray<NSString *> *badTimestamps = @[
		@"2026-02-28", @"2026-02-30T00:00:00", @"2026-02-28T24:00:00",
		@"2026-02-28T23:59:59+05:30", @"2026-02-28T23:59:59Z", @"2026-02-28\0T00:00:00",
	];
	for (NSString *bad in badTimestamps) {
		XCTAssertThrowsSpecificNamed([MADDatabaseParameter timestampParameterWithValue: bad],
									 NSException, NSInvalidArgumentException);
	}
	NSArray<NSString *> *badTimestamptz = @[
		@"2026-02-28T23:59:59", @"2026-02-28T23:59:59+14:30", @"2026-02-28T23:59:59+25:00",
		@"2026-02-28T23:59:59+05:3", @"2026-02-28T23:59:59\0+05:30", @"2026-02-28T23:59:59+05:30x",
	];
	for (NSString *bad in badTimestamptz) {
		XCTAssertThrowsSpecificNamed([MADDatabaseParameter timestamptzParameterWithValue: bad],
									 NSException, NSInvalidArgumentException);
	}
	MADDatabaseParameter *spaceTimestamp = [MADDatabaseParameter timestampParameterWithValue: @"2026-02-28 23:59:59"];
	MADDatabaseParameter *zulu = [MADDatabaseParameter timestamptzParameterWithValue: @"2026-02-28T23:59:59.123456789Z"];
	XCTAssertEqualObjects(spaceTimestamp.value, @"2026-02-28 23:59:59");
	XCTAssertEqualObjects(zulu.value, @"2026-02-28T23:59:59.123456789Z");
}

- (void)testDatabaseParameterRejectionDoesNotEchoValue {
	NSString *secretDecimal = @"SECRET_DECIMAL_VALUE";
	@try {
		(void)[MADDatabaseParameter decimalParameterWithValue: secretDecimal precision: 10 scale: 2];
		XCTFail(@"malformed decimal did not raise");
	} @catch (NSException *exception) {
		XCTAssertEqualObjects(exception.name, NSInvalidArgumentException);
		XCTAssertFalse([exception.reason containsString: secretDecimal]);
	}
	NSString *secretTemporal = @"2026-02-30T00:00:00SECRET";
	@try {
		(void)[MADDatabaseParameter timestampParameterWithValue: secretTemporal];
		XCTFail(@"malformed temporal did not raise");
	} @catch (NSException *exception) {
		XCTAssertEqualObjects(exception.name, NSInvalidArgumentException);
		XCTAssertFalse([exception.reason containsString: secretTemporal]);
	}
	@try {
		(void)[[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindInteger
												   value: @3.5
											   precision: 0
												   scale: 0];
		XCTFail(@"fractional integer did not raise");
	} @catch (NSException *exception) {
		XCTAssertFalse([exception.reason containsString: @"3.5"]);
	}
}

#pragma mark - Canonical validation and archive integrity (BUG-067)

- (void)testCanonicalValidationAcceptsLegitimateValuesAndPreservesNull {
	NSArray<MADDatabaseDataBinding *> *valid = @[
		[[MADDatabaseDataBinding alloc] init],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@(-42)],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:[NSNull null]],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeFloat fieldIndex:0 value:@1.5f],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDouble fieldIndex:0 value:@1.5],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString fieldIndex:0 value:@""],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString fieldIndex:0 value:@"text"],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDate fieldIndex:0 value:@"2026-10-28"],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal fieldIndex:0 value:@"1158.38"],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal fieldIndex:0 value:@"NaN"],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeBlob fieldIndex:0 value:[NSData data]],
	];
	for (MADDatabaseDataBinding *binding in valid) {
		XCTAssertNil(binding.error, @"%@", binding);
		XCTAssertNil([binding canonicalValidationError], @"datatype %d value %@", (int)binding.datatype, binding.value);
	}
	MADDatabaseDataBinding *failed = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																		   fieldIndex:0
																				value:@"not-a-number"];
	XCTAssertNotNil(failed.error);
	XCTAssertEqual([failed canonicalValidationError].code, MADDatabaseDataBindingErrorInvalidDecimal);
}

- (void)testCanonicalValidationRejectsMalformedPairingsWithoutEchoingValue {
	NSString *secret = @"SECRET_PAIRING_VALUE";
	NSArray<NSDictionary *> *cases = @[
		@{ @"datatype": @(MADDataTypeInteger), @"value": secret },
		@{ @"datatype": @(MADDataTypeInteger), @"value": @3.5 },
		@{ @"datatype": @(MADDataTypeDouble), @"value": secret },
		@{ @"datatype": @(MADDataTypeString), @"value": [NSData data] },
		@{ @"datatype": @(MADDataTypeString), @"value": @(INFINITY) },
		@{ @"datatype": @(MADDataTypeBlob), @"value": @1 },
		@{ @"datatype": @(MADDataTypeDecimal), @"value": @"not-a-number" },
		@{ @"datatype": @(MADDataTypeDecimal), @"value": @"001.0" },
		@{ @"datatype": @(MADDataTypeDecimal), @"value": @1.5 },
		@{ @"datatype": @(MADDataTypeNull), @"value": @42 },
		@{ @"datatype": @(MADDataTypeBit), @"value": @1 },
		@{ @"datatype": @((MADDataType)999), @"value": @"x" },
	];
	for (NSDictionary *testCase in cases) {
		MADDataType datatype = (MADDataType)[testCase[@"datatype"] intValue];
		MADDatabaseDataBinding *binding = MADBindingTestMalformed(datatype, testCase[@"value"], 4);
		NSError *error = [binding canonicalValidationError];
		XCTAssertNotNil(error, @"datatype %d must reject %@", (int)datatype, testCase[@"value"]);
		XCTAssertEqualObjects(error.domain, MADDatabaseDataBindingErrorDomain);
		XCTAssertEqual(error.code, MADDatabaseDataBindingErrorMalformedValuePairing);
		XCTAssertEqualObjects(error.userInfo[MADDatabaseDataBindingFieldIndexErrorKey], @4);
		XCTAssertEqualObjects(error.userInfo[MADDatabaseDataBindingColumnNumberErrorKey], @5);
		XCTAssertEqualObjects(error.userInfo[MADDatabaseDataBindingDataTypeErrorKey], @(datatype));
		NSString *reason = error.localizedFailureReason;
		XCTAssertTrue([reason containsString:@"Column 5"], @"%@", reason);
		XCTAssertFalse([reason containsString:secret]);
		XCTAssertFalse([error.localizedDescription containsString:secret]);

		MADDatabaseDataBinding *copied = [binding copy];
		NSError *copyError = [copied canonicalValidationError];
		XCTAssertNotNil(copyError);
		XCTAssertEqual(copyError.code, MADDatabaseDataBindingErrorMalformedValuePairing);
		XCTAssertFalse([copyError.localizedFailureReason containsString:secret]);
	}
	MADDatabaseDataBinding *malformed = MADBindingTestMalformed(MADDataTypeInteger, secret, 0);
	MADDatabaseDataBinding *copy = [malformed copy];
	XCTAssertFalse([[malformed canonicalValidationError].localizedFailureReason containsString:secret]);
	XCTAssertEqualObjects(copy.value, secret, @"copy preserves the malformed state for the binder to reject");
}

- (void)testArchiveRoundTripPreservesAllCanonicalBindingsIncludingNull {
	NSArray<MADDatabaseDataBinding *> *bindings = @[
		[[MADDatabaseDataBinding alloc] init],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:1 value:@(-9223372036854775807LL - 1)],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDouble fieldIndex:2 value:@1.5],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal fieldIndex:3 value:@"12.50"],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString fieldIndex:4 value:@""],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeBlob fieldIndex:5 value:[@"blob" dataUsingEncoding:NSUTF8StringEncoding]],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString fieldIndex:6 value:[NSNull null]],
	];
	for (MADDatabaseDataBinding *binding in bindings) {
		NSError *archiveError = nil;
		NSData *archive = [NSKeyedArchiver archivedDataWithRootObject:binding requiringSecureCoding:YES error:&archiveError];
		XCTAssertNotNil(archive, @"%@", archiveError);
		NSError *decodeError = nil;
		MADDatabaseDataBinding *decoded = [NSKeyedUnarchiver unarchivedObjectOfClass:[MADDatabaseDataBinding class]
																		   fromData:archive
																			  error:&decodeError];
		XCTAssertNotNil(decoded, @"%@", decodeError);
		XCTAssertEqual(decoded.datatype, binding.datatype);
		XCTAssertEqual(decoded.fieldIndex, binding.fieldIndex);
		XCTAssertNil([decoded canonicalValidationError]);
		XCTAssertEqualObjects(decoded.value, binding.value);
	}
}

- (void)testMalformedArchiveIsRejectedAndFailedBindingArchiveRemainsUnbindable {
	NSString *secret = @"SECRET_ARCHIVE_PAYLOAD";
	NSArray<MADDatabaseDataBinding *> *malformed = @[
		MADBindingTestMalformed(MADDataTypeInteger, secret, 0),
		MADBindingTestMalformed(MADDataTypeInteger, @3.5, 0),
		MADBindingTestMalformed(MADDataTypeString, [NSDate dateWithTimeIntervalSince1970:1], 0),
		MADBindingTestMalformed(MADDataTypeDecimal, @"not-a-number", 0),
		MADBindingTestMalformed(MADDataTypeNull, @42, 0),
		MADBindingTestMalformed((MADDataType)999, @"x", 0),
	];
	for (MADDatabaseDataBinding *bad in malformed) {
		NSData *archive = [NSKeyedArchiver archivedDataWithRootObject:bad requiringSecureCoding:YES error:NULL];
		XCTAssertNotNil(archive);
		NSError *decodeError = nil;
		MADDatabaseDataBinding *decoded = [NSKeyedUnarchiver unarchivedObjectOfClass:[MADDatabaseDataBinding class]
																		   fromData:archive
																			  error:&decodeError];
		XCTAssertNil(decoded, @"malformed archive must decode as nil");
		if (decodeError != nil) {
			XCTAssertFalse([decodeError.localizedDescription containsString:secret]);
		}
	}

	MADDatabaseDataBinding *failed = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																		   fieldIndex:0
																				value:@"not-a-number"];
	NSData *failedArchive = [NSKeyedArchiver archivedDataWithRootObject:failed requiringSecureCoding:YES error:NULL];
	MADDatabaseDataBinding *decodedFailed = [NSKeyedUnarchiver unarchivedObjectOfClass:[MADDatabaseDataBinding class]
																			 fromData:failedArchive
																				error:NULL];
	XCTAssertNotNil(decodedFailed);
	XCTAssertNotNil(decodedFailed.error);
	XCTAssertEqual(decodedFailed.error.code, MADDatabaseDataBindingErrorInvalidDecimal);
	XCTAssertNil(decodedFailed.value);
	XCTAssertEqual([decodedFailed canonicalValidationError].code, MADDatabaseDataBindingErrorInvalidDecimal);
}

@end
