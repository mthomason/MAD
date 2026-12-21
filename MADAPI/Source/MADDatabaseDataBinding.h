//
//  MADDatabaseDataBinding.h
//  MAD
//
//  Created by Michael Thomason on 4/19/14.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MADAPI_MADDatabaseDataBinding_h
#define MADAPI_MADDatabaseDataBinding_h

#import <MADFoundation/MADDataType.h>
#import <MADAPI/MADAliases.h>

#import <Foundation/NSObject.h>
#import <Foundation/NSError.h>

NS_ASSUME_NONNULL_BEGIN

/// Errors from constructing or binding a typed cache value.  A typed Decimal
/// value that is malformed, empty or outside the supported exact range is a
/// recoverable failure: it is never silently replaced by SQL NULL.
FOUNDATION_EXPORT NSString * const MADDatabaseDataBindingErrorDomain;

typedef NS_ENUM(NSInteger, MADDatabaseDataBindingErrorCode) {
	MADDatabaseDataBindingErrorInvalidDecimal = 1,
	MADDatabaseDataBindingErrorEmptyDecimal = 2,
	MADDatabaseDataBindingErrorDecimalOutOfRange = 3,
	MADDatabaseDataBindingErrorUnrepresentableDecimalValue = 4,
	MADDatabaseDataBindingErrorUnrepresentableIntegerValue = 5,
	MADDatabaseDataBindingErrorUnrepresentableFloatingValue = 6,
	MADDatabaseDataBindingErrorUnrepresentableTextValue = 7,
	MADDatabaseDataBindingErrorUnrepresentableBlobValue = 8,
	MADDatabaseDataBindingErrorMalformedValuePairing = 9,
};

/// userInfo keys describing the failed binding without including the value.
FOUNDATION_EXPORT NSString * const MADDatabaseDataBindingFieldIndexErrorKey;
FOUNDATION_EXPORT NSString * const MADDatabaseDataBindingColumnNumberErrorKey;
FOUNDATION_EXPORT NSString * const MADDatabaseDataBindingDataTypeErrorKey;

/// The declared type of a typed bound query parameter.  The value is carried
/// exactly as supplied: integers as NSNumber (long long), booleans as NSNumber,
/// decimals as their canonical decimal text with declared precision/scale, and
/// text/temporal values as UTF-8 text.
typedef NS_ENUM(NSInteger, MADDatabaseParameterKind) {
	MADDatabaseParameterKindInteger = 1,
	MADDatabaseParameterKindDecimal = 2,
	MADDatabaseParameterKindText = 3,
	MADDatabaseParameterKindBoolean = 4,
	MADDatabaseParameterKindDate = 5,
	MADDatabaseParameterKindTime = 6,
	MADDatabaseParameterKindTimestamp = 7,
	MADDatabaseParameterKindTimestamptz = 8,
};

/// A typed value bound to a placeholder in a parameterized SQL statement.
/// NULL is represented explicitly by isNull with a nil value; a kind is still
/// retained so the driver can declare the placeholder's type.
@interface MADDatabaseParameter : NSObject <NSCopying>

@property (nonatomic, assign, readonly) MADDatabaseParameterKind kind;
/// YES when this parameter represents SQL NULL.
@property (nonatomic, assign, readonly) BOOL isNull;
/// NSNumber for integer and boolean parameters; NSString for decimal, text and
/// temporal parameters; nil for SQL NULL.
@property (nonatomic, strong, readonly, nullable) id value;
/// Declared precision and scale for DECIMAL; zero for other kinds.
@property (nonatomic, assign, readonly) NSUInteger precision;
@property (nonatomic, assign, readonly) NSUInteger scale;

/// A nil or NSNull value becomes SQL NULL of `kind`.  Programmer errors raise
/// NSInvalidArgumentException without echoing the value: a value whose class
/// does not match `kind`; an INTEGER value that is not an exact integral
/// NSNumber within the signed int64 range; a BOOLEAN value other than exactly
/// 0 or 1; a DECIMAL string that is empty, non-finite or not numeric (optional
/// sign, digits with optional fractional part, optional exponent); invalid
/// decimal precision/scale (each 0...38, and scale <= precision when precision
/// is non-zero); or a malformed DATE (YYYY-MM-DD), TIME (HH:MM:SS[.fraction]),
/// TIMESTAMP (date + T/space + time) or TIMESTAMPTZ (timestamp + Z or
/// +/-HH:MM, offset at most 14:00) string.  TEXT values are opaque here:
/// embedded NUL and non-UTF-8 text are rejected by each driver's binding path
/// with a recoverable error before any native bind.
- (instancetype)initWithKind:(MADDatabaseParameterKind)kind
					   value:(nullable id)value
				   precision:(NSUInteger)precision
					   scale:(NSUInteger)scale NS_DESIGNATED_INITIALIZER;

+ (instancetype)integerParameterWithValue:(long long)value;
+ (instancetype)decimalParameterWithValue:(NSString *)value
								precision:(NSUInteger)precision
									scale:(NSUInteger)scale;
+ (instancetype)textParameterWithValue:(NSString *)value;
+ (instancetype)booleanParameterWithValue:(BOOL)value;
+ (instancetype)dateParameterWithValue:(NSString *)value;
+ (instancetype)timeParameterWithValue:(NSString *)value;
+ (instancetype)timestampParameterWithValue:(NSString *)value;
+ (instancetype)timestamptzParameterWithValue:(NSString *)value;
+ (instancetype)nullParameterWithKind:(MADDatabaseParameterKind)kind
							precision:(NSUInteger)precision
								scale:(NSUInteger)scale;

@end

@interface MADDatabaseDataBinding : NSObject <NSCopying, NSSecureCoding>

/// The canonical value to bind, or nil when the binding failed.  A genuine
/// SQL NULL is stored as [NSNull null] with datatype MADDataTypeNull; an empty
/// string in a string column is stored as @""; an invalid Decimal never becomes
/// [NSNull null].
@property (nonatomic, strong, readonly, nullable) MADResult *value;
@property (nonatomic, assign, readonly) NSUInteger fieldIndex;
@property (nonatomic, assign, readonly) MADDataType datatype;
@property (nonatomic, readonly) NSUInteger columnNumber;

/// Returns nil when this binding's stored datatype/value pairing satisfies the
/// canonical binder contract.  A binding with a construction error returns that
/// error.  A malformed binding (for example one mutated through KVC or decoded
/// from a non-canonical archive) returns a payload-free error naming the column,
/// declared type and value class; binders refuse it instead of substituting SQL
/// NULL.
- (nullable NSError *)canonicalValidationError;

/// Non-nil when the value could not be represented for the declared type.  A
/// failed binding carries no value and must not be bound; bindStatement: returns
/// NO rather than storing SQL NULL.
@property (nonatomic, strong, readonly, nullable) NSError *error;

/// Backward-compatible initializer.  Valid values behave exactly as before.
/// When the value cannot be represented, the returned binding has a nil value
/// and a non-nil error, and binding it fails; callers that can handle failure
/// should use -initWithDataType:fieldIndex:value:error:.
- (instancetype)initWithDataType: (MADDataType)datatype
					  fieldIndex: (NSUInteger)fieldIndex
						   value: (nullable MADResult *)value NS_DESIGNATED_INITIALIZER;

/// Returns nil and fills @c error when the value cannot be represented (for
/// example a malformed, empty or out-of-range Decimal).  A nil or NSNull value
/// is a valid SQL NULL and returns a binding with [NSNull null] as its value.
- (nullable instancetype)initWithDataType: (MADDataType)datatype
							   fieldIndex: (NSUInteger)fieldIndex
									value: (nullable MADResult *)value
									error: (NSError * _Nullable __autoreleasing * _Nullable)error NS_DESIGNATED_INITIALIZER;

@end

NS_ASSUME_NONNULL_END

#endif
