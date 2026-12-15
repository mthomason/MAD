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
};

/// userInfo keys describing the failed binding without including the value.
FOUNDATION_EXPORT NSString * const MADDatabaseDataBindingFieldIndexErrorKey;
FOUNDATION_EXPORT NSString * const MADDatabaseDataBindingColumnNumberErrorKey;
FOUNDATION_EXPORT NSString * const MADDatabaseDataBindingDataTypeErrorKey;

@interface MADDatabaseDataBinding : NSObject <NSCopying, NSSecureCoding>

/// The canonical value to bind, or nil when the binding failed.  A genuine
/// SQL NULL is stored as [NSNull null] with datatype MADDataTypeNull; an empty
/// string in a string column is stored as @""; an invalid Decimal never becomes
/// [NSNull null].
@property (nonatomic, strong, readonly, nullable) MADResult *value;
@property (nonatomic, assign, readonly) NSUInteger fieldIndex;
@property (nonatomic, assign, readonly) MADDataType datatype;
@property (nonatomic, readonly) NSUInteger columnNumber;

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
