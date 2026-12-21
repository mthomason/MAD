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
#import <Foundation/NSException.h>
#import <MADFoundation/MADDataType.h>
#import <Foundation/NSDecimalNumber.h>
#import <MADAPI/MADDatabaseDataBinding.h>
#include <limits.h>
#include <math.h>

static MADDatabaseDataBinding *MADBindingTestMalformed(MADDataType datatype, id value, NSUInteger fieldIndex) {
	MADDatabaseDataBinding *binding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString
																			fieldIndex:fieldIndex
																				value:@"seed"];
	[binding setValue:value forKey:@"value"];
	[binding setValue:@(datatype) forKey:@"datatype"];
	return binding;
}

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

#pragma mark - MADDatabaseParameter

static void testDatabaseParameterFactoriesAndNull(void) {
	MADDatabaseParameter *integer = [MADDatabaseParameter integerParameterWithValue: LLONG_MIN];
	MAD_PASS(integer.kind == MADDatabaseParameterKindInteger, "integer kind is stored");
	MAD_PASS(!integer.isNull, "an integer is not null");
	MAD_PASS_EQUAL(integer.value, @(LLONG_MIN), "the exact minimum integer survives");

	MADDatabaseParameter *decimal = [MADDatabaseParameter decimalParameterWithValue: @"0012.50" precision: 38 scale: 18];
	MAD_PASS(decimal.kind == MADDatabaseParameterKindDecimal, "decimal kind is stored");
	MAD_PASS(decimal.precision == (NSUInteger)38, "decimal precision is stored");
	MAD_PASS(decimal.scale == (NSUInteger)18, "decimal scale is stored");
	MAD_PASS_EQUAL(decimal.value, @"0012.50", "decimal text is stored exactly");

	MADDatabaseParameter *text = [MADDatabaseParameter textParameterWithValue: @"O'Brien"];
	MAD_PASS(text.kind == MADDatabaseParameterKindText, "text kind is stored");
	MAD_PASS_EQUAL(text.value, @"O'Brien", "text is stored exactly");

	MADDatabaseParameter *flag = [MADDatabaseParameter booleanParameterWithValue: YES];
	MAD_PASS(flag.kind == MADDatabaseParameterKindBoolean, "boolean kind is stored");
	MAD_PASS_EQUAL(flag.value, @YES, "boolean value is stored");

	MADDatabaseParameter *date = [MADDatabaseParameter dateParameterWithValue: @"2026-02-28"];
	MADDatabaseParameter *time = [MADDatabaseParameter timeParameterWithValue: @"23:59:59.125"];
	MADDatabaseParameter *timestamp = [MADDatabaseParameter timestampParameterWithValue: @"2026-02-28T23:59:59"];
	MADDatabaseParameter *timestamptz = [MADDatabaseParameter timestamptzParameterWithValue: @"2026-02-28T23:59:59+05:30"];
	MAD_PASS(date.kind == MADDatabaseParameterKindDate, "date kind");
	MAD_PASS(time.kind == MADDatabaseParameterKindTime, "time kind");
	MAD_PASS(timestamp.kind == MADDatabaseParameterKindTimestamp, "timestamp kind");
	MAD_PASS(timestamptz.kind == MADDatabaseParameterKindTimestamptz, "timestamptz kind");

	MADDatabaseParameter *nullValue = [MADDatabaseParameter nullParameterWithKind: MADDatabaseParameterKindDecimal
																	   precision: 12
																		   scale: 2];
	MAD_PASS(nullValue.kind == MADDatabaseParameterKindDecimal, "null keeps its kind");
	MAD_PASS(nullValue.isNull, "null parameter reports isNull");
	MAD_PASS(nullValue.value == nil, "null parameter has nil value");
	MAD_PASS(nullValue.precision == (NSUInteger)12, "null keeps precision");
	MAD_PASS(nullValue.scale == (NSUInteger)2, "null keeps scale");

	MADDatabaseParameter *nilValue = [[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindText
																		  value: nil
																	  precision: 0
																		  scale: 0];
	MAD_PASS(nilValue.isNull && nilValue.value == nil, "nil becomes SQL NULL");
}

static void testDatabaseParameterRejectsMismatchedValues(void) {
	MAD_THROWS_NAMED([[[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindInteger
														   value: @"1"
													   precision: 0
														   scale: 0] value],
					 NSInvalidArgumentException, "integer requires a number");
	MAD_THROWS_NAMED([[[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindText
														   value: @1
													   precision: 0
														   scale: 0] value],
					 NSInvalidArgumentException, "text requires a string");
	MAD_THROWS_NAMED([[[MADDatabaseParameter alloc] initWithKind: (MADDatabaseParameterKind)99
														   value: nil
													   precision: 0
														   scale: 0] value],
					 NSInvalidArgumentException, "unknown kind is rejected");
}

static void testDatabaseParameterRejectsInvalidIntegerAndBooleanValues(void) {
	MAD_THROWS_NAMED([[[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindInteger
														   value: @3.5
													   precision: 0
														   scale: 0] value],
					 NSInvalidArgumentException, "fractional integer is rejected");
	MAD_THROWS_NAMED([[[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindInteger
														   value: @(1e30)
													   precision: 0
														   scale: 0] value],
					 NSInvalidArgumentException, "out-of-range double integer is rejected");
	NSNumber *unsignedMax = [NSNumber numberWithUnsignedLongLong: ULLONG_MAX];
	MAD_THROWS_NAMED([[[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindInteger
														   value: unsignedMax
													   precision: 0
														   scale: 0] value],
					 NSInvalidArgumentException, "unsigned integer above int64 is rejected");
	MAD_THROWS_NAMED([[[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindBoolean
														   value: @2
													   precision: 0
														   scale: 0] value],
					 NSInvalidArgumentException, "non-clean boolean 2 is rejected");
	MAD_THROWS_NAMED([[[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindBoolean
														   value: @(-1)
													   precision: 0
														   scale: 0] value],
					 NSInvalidArgumentException, "non-clean boolean -1 is rejected");
	MAD_THROWS_NAMED([[[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindBoolean
														   value: @0.5
													   precision: 0
														   scale: 0] value],
					 NSInvalidArgumentException, "fractional boolean is rejected");

	MADDatabaseParameter *integralDouble = [[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindInteger
																				value: @3.0
																			precision: 0
																				scale: 0];
	MAD_PASS_EQUAL(integralDouble.value, @3, "integral double is accepted as an integer");
	MADDatabaseParameter *numericTrue = [[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindBoolean
																			 value: @1
																		 precision: 0
																			 scale: 0];
	MADDatabaseParameter *numericFalse = [[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindBoolean
																			  value: @0
																		  precision: 0
																			  scale: 0];
	MAD_PASS_EQUAL(numericTrue.value, @YES, "numeric 1 is accepted as true");
	MAD_PASS_EQUAL(numericFalse.value, @NO, "numeric 0 is accepted as false");
}

static void testDatabaseParameterRejectsInvalidDecimalAndTemporalValues(void) {
	NSArray<NSString *> *badDecimals = @[
		@"", @"NaN", @"Inf", @"-Infinity", @"1.2.3", @"12x", @"1 2", @"12\0x",
	];
	for (NSString *bad in badDecimals) {
		MAD_THROWS_NAMED([MADDatabaseParameter decimalParameterWithValue: bad precision: 10 scale: 2],
						 NSInvalidArgumentException, "malformed decimal is rejected");
	}
	MAD_THROWS_NAMED([MADDatabaseParameter decimalParameterWithValue: @"1.5" precision: 39 scale: 0],
					 NSInvalidArgumentException, "decimal precision above 38 is rejected");
	MAD_THROWS_NAMED([MADDatabaseParameter decimalParameterWithValue: @"1.5" precision: 10 scale: 11],
					 NSInvalidArgumentException, "decimal scale above precision is rejected");
	MAD_THROWS_NAMED([MADDatabaseParameter decimalParameterWithValue: @"1.5" precision: 0 scale: 39],
					 NSInvalidArgumentException, "decimal scale above 38 is rejected");
	MAD_THROWS_NAMED([[[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindDecimal
														   value: nil
													   precision: 39
														   scale: 0] value],
					 NSInvalidArgumentException, "null decimal still validates precision");
	MADDatabaseParameter *noncanonical = [MADDatabaseParameter decimalParameterWithValue: @"+0012.500e-1"
																			  precision: 10
																				  scale: 3];
	MAD_PASS_EQUAL(noncanonical.value, @"+0012.500e-1", "valid non-canonical decimal is kept verbatim");

	NSArray<NSString *> *badDates = @[
		@"", @"2026-02-30", @"2026-13-01", @"2026-2-28", @"2026-02-28T00:00:00", @"2026-02-28\0x",
	];
	for (NSString *bad in badDates) {
		MAD_THROWS_NAMED([MADDatabaseParameter dateParameterWithValue: bad],
						 NSInvalidArgumentException, "malformed date is rejected");
	}
	NSArray<NSString *> *badTimes = @[
		@"24:00:00", @"23:60:00", @"23:59:60", @"23:59", @"23:59:59.1234567890",
		@"23:59:59+05:30", @"23:59:59.1\0",
	];
	for (NSString *bad in badTimes) {
		MAD_THROWS_NAMED([MADDatabaseParameter timeParameterWithValue: bad],
						 NSInvalidArgumentException, "malformed time is rejected");
	}
	NSArray<NSString *> *badTimestamps = @[
		@"2026-02-28", @"2026-02-30T00:00:00", @"2026-02-28T24:00:00",
		@"2026-02-28T23:59:59+05:30", @"2026-02-28T23:59:59Z", @"2026-02-28\0T00:00:00",
	];
	for (NSString *bad in badTimestamps) {
		MAD_THROWS_NAMED([MADDatabaseParameter timestampParameterWithValue: bad],
						 NSInvalidArgumentException, "malformed timestamp is rejected");
	}
	NSArray<NSString *> *badTimestamptz = @[
		@"2026-02-28T23:59:59", @"2026-02-28T23:59:59+14:30", @"2026-02-28T23:59:59+25:00",
		@"2026-02-28T23:59:59+05:3", @"2026-02-28T23:59:59\0+05:30", @"2026-02-28T23:59:59+05:30x",
	];
	for (NSString *bad in badTimestamptz) {
		MAD_THROWS_NAMED([MADDatabaseParameter timestamptzParameterWithValue: bad],
						 NSInvalidArgumentException, "malformed timestamptz is rejected");
	}
	MADDatabaseParameter *spaceTimestamp = [MADDatabaseParameter timestampParameterWithValue: @"2026-02-28 23:59:59"];
	MADDatabaseParameter *zulu = [MADDatabaseParameter timestamptzParameterWithValue: @"2026-02-28T23:59:59.123456789Z"];
	MAD_PASS_EQUAL(spaceTimestamp.value, @"2026-02-28 23:59:59", "space-separated timestamp is accepted");
	MAD_PASS_EQUAL(zulu.value, @"2026-02-28T23:59:59.123456789Z", "zulu timestamptz is accepted");
}

static void testDatabaseParameterRejectionDoesNotEchoValue(void) {
	NSString *secretDecimal = @"SECRET_DECIMAL_VALUE";
	BOOL threw = NO;
	@try {
		(void)[MADDatabaseParameter decimalParameterWithValue: secretDecimal precision: 10 scale: 2];
	} @catch (NSException *exception) {
		threw = [exception.name isEqualToString: NSInvalidArgumentException];
		MAD_PASS(![exception.reason containsString: secretDecimal], "decimal exception reason does not echo the value");
	}
	MAD_PASS(threw, "malformed decimal raises NSInvalidArgumentException");
	NSString *secretTemporal = @"2026-02-30T00:00:00SECRET";
	threw = NO;
	@try {
		(void)[MADDatabaseParameter timestampParameterWithValue: secretTemporal];
	} @catch (NSException *exception) {
		threw = [exception.name isEqualToString: NSInvalidArgumentException];
		MAD_PASS(![exception.reason containsString: secretTemporal], "temporal exception reason does not echo the value");
	}
	MAD_PASS(threw, "malformed temporal raises NSInvalidArgumentException");
	threw = NO;
	@try {
		(void)[[MADDatabaseParameter alloc] initWithKind: MADDatabaseParameterKindInteger
												   value: @3.5
											   precision: 0
												   scale: 0];
	} @catch (NSException *exception) {
		threw = [exception.name isEqualToString: NSInvalidArgumentException];
		MAD_PASS(![exception.reason containsString: @"3.5"], "integer exception reason does not echo the value");
	}
	MAD_PASS(threw, "fractional integer raises NSInvalidArgumentException");
}

static void testCanonicalValidationAndDecodedArchiveContract(void) {
	NSArray<MADDatabaseDataBinding *> *valid = @[
		[[MADDatabaseDataBinding alloc] init],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@(-42)],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:[NSNull null]],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDouble fieldIndex:0 value:@1.5],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeString fieldIndex:0 value:@""],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDate fieldIndex:0 value:@"2026-10-28"],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal fieldIndex:0 value:@"1158.38"],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal fieldIndex:0 value:@"NaN"],
		[[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeBlob fieldIndex:0 value:[NSData data]],
	];
	for (MADDatabaseDataBinding *binding in valid) {
		MAD_PASS(binding.error == nil && [binding canonicalValidationError] == nil, "a valid canonical binding passes validation");
	}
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
		MAD_PASS(error != nil && [error.domain isEqualToString:MADDatabaseDataBindingErrorDomain] &&
				 error.code == MADDatabaseDataBindingErrorMalformedValuePairing,
				 "a malformed pairing reports the canonical error");
		MAD_PASS_EQUAL(error.userInfo[MADDatabaseDataBindingFieldIndexErrorKey], @4, "the field index is reported");
		MAD_PASS_EQUAL(error.userInfo[MADDatabaseDataBindingColumnNumberErrorKey], @5, "the column number is reported");
		MAD_PASS_EQUAL(error.userInfo[MADDatabaseDataBindingDataTypeErrorKey], @(datatype), "the declared type is reported");
		MAD_PASS([error.localizedFailureReason containsString:@"Column 5"], "the reason names the column");
		MAD_PASS(![error.localizedFailureReason containsString:secret], "the reason does not echo the value");
		MADDatabaseDataBinding *copy = [binding copy];
		MAD_PASS([copy canonicalValidationError].code == MADDatabaseDataBindingErrorMalformedValuePairing,
				 "a copied malformed binding stays rejected");
	}

	MADDatabaseDataBinding *validBinding = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeInteger fieldIndex:0 value:@7];
	MADDatabaseDataBinding *badBinding = MADBindingTestMalformed(MADDataTypeInteger, secret, 0);
#if __APPLE__
	NSData *validArchive = [NSKeyedArchiver archivedDataWithRootObject:validBinding requiringSecureCoding:YES error:NULL];
	MADDatabaseDataBinding *decodedValid = [NSKeyedUnarchiver unarchivedObjectOfClass:[MADDatabaseDataBinding class] fromData:validArchive error:NULL];
	NSData *badArchive = [NSKeyedArchiver archivedDataWithRootObject:badBinding requiringSecureCoding:YES error:NULL];
	MADDatabaseDataBinding *decodedBad = [NSKeyedUnarchiver unarchivedObjectOfClass:[MADDatabaseDataBinding class] fromData:badArchive error:NULL];
#else
	NSData *validArchive = [NSKeyedArchiver archivedDataWithRootObject:validBinding requiringSecureCoding:NO error:NULL];
	MADDatabaseDataBinding *decodedValid = [NSKeyedUnarchiver unarchiveTopLevelObjectWithData:validArchive error:NULL];
	NSData *badArchive = [NSKeyedArchiver archivedDataWithRootObject:badBinding requiringSecureCoding:NO error:NULL];
	MADDatabaseDataBinding *decodedBad = [NSKeyedUnarchiver unarchiveTopLevelObjectWithData:badArchive error:NULL];
#endif
	MAD_PASS(decodedValid != nil && [decodedValid canonicalValidationError] == nil && [decodedValid.value isEqual:@7],
			 "a valid archive decodes and validates");
	MAD_PASS(decodedBad == nil, "a malformed archive decodes as nil");

	MADDatabaseDataBinding *failed = [[MADDatabaseDataBinding alloc] initWithDataType:MADDataTypeDecimal
																		   fieldIndex:0
																				value:@"not-a-number"];
#if __APPLE__
	NSData *failedArchive = [NSKeyedArchiver archivedDataWithRootObject:failed requiringSecureCoding:YES error:NULL];
	MADDatabaseDataBinding *decodedFailed = [NSKeyedUnarchiver unarchivedObjectOfClass:[MADDatabaseDataBinding class] fromData:failedArchive error:NULL];
#else
	NSData *failedArchive = [NSKeyedArchiver archivedDataWithRootObject:failed requiringSecureCoding:NO error:NULL];
	MADDatabaseDataBinding *decodedFailed = [NSKeyedUnarchiver unarchiveTopLevelObjectWithData:failedArchive error:NULL];
#endif
	MAD_PASS(decodedFailed != nil && decodedFailed.error != nil &&
			 decodedFailed.error.code == MADDatabaseDataBindingErrorInvalidDecimal,
			 "a failed binding archive stays failed and unbindable");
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
	MAD_TEST(testNSCodingRoundTrip),
	MAD_TEST(testDatabaseParameterFactoriesAndNull),
	MAD_TEST(testDatabaseParameterRejectsMismatchedValues),
	MAD_TEST(testDatabaseParameterRejectsInvalidIntegerAndBooleanValues),
	MAD_TEST(testDatabaseParameterRejectsInvalidDecimalAndTemporalValues),
	MAD_TEST(testDatabaseParameterRejectionDoesNotEchoValue),
	MAD_TEST(testCanonicalValidationAndDecodedArchiveContract));
