//
//  MADDataType.h
//  MAD
//
//  Created by Michael Thomason on 9/28/14.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MAD_MADFoundation_MADDataType_h
#define MAD_MADFoundation_MADDataType_h

#import <Foundation/NSObjCRuntime.h>
#import <Foundation/NSString.h>

NS_ASSUME_NONNULL_BEGIN

@class NSNumber, NSDecimalNumber;

typedef NS_ENUM(int16_t, MADDataType) {
	MADDataTypeBit           = 0,
	MADDataTypeBlob          = 1,
	MADDataTypeDate          = 2,
	MADDataTypeDateTime      = 3,
	MADDataTypeFloat         = 5,
	MADDataTypeGeometry      = 6,
	MADDataTypeImage         = 7,
	MADDataTypeInteger       = 8,
	MADDataTypeNumber        = 9,
	MADDataTypeSet           = 10,
	MADDataTypeString        = 11,
	MADDataTypeTime          = 12,
	MADDataTypeTimeStamp     = 13,
	MADDataTypeYear          = 14,
	MADDataTypeUnknown       = 15,
	MADDataTypeDecimal       = 16,
	MADDataTypeDouble        = 17,
	MADDataTypeEnum          = 18,
	MADDataTypeInt24         = 19,
	MADDataTypeLong          = 20,
	MADDataTypeLongLong      = 21,
	MADDataTypeVarChar       = 22,
	MADDataTypeShort         = 23,
	MADDataTypeNull          = 24
};

static inline NSString *NSStringFromMADDataType(MADDataType);
static inline NSString *NSStringFromMADDataType(MADDataType type) {
	switch (type) {
		case MADDataTypeBit: return @"MADDataTypeBit";
		case MADDataTypeBlob: return @"MADDataTypeBlob";
		case MADDataTypeDate: return @"MADDataTypeDate";
		case MADDataTypeDateTime: return @"MADDataTypeDateTime";
		case MADDataTypeFloat: return @"MADDataTypeFloat";
		case MADDataTypeGeometry: return @"MADDataTypeGeometry";
		case MADDataTypeImage: return @"MADDataTypeImage";
		case MADDataTypeInteger: return @"MADDataTypeInteger";
		case MADDataTypeNumber: return @"MADDataTypeNumber";
		case MADDataTypeSet: return @"MADDataTypeSet";
		case MADDataTypeString: return @"MADDataTypeString";
		case MADDataTypeTime: return @"MADDataTypeTime";
		case MADDataTypeTimeStamp: return @"MADDataTypeTimeStamp";
		case MADDataTypeYear: return @"MADDataTypeYear";
		case MADDataTypeUnknown: return @"MADDataTypeUnknown";
		case MADDataTypeDecimal: return @"MADDataTypeDecimal";
		case MADDataTypeDouble: return @"MADDataTypeDouble";
		case MADDataTypeEnum: return @"MADDataTypeEnum";
		case MADDataTypeInt24: return @"MADDataTypeInt24";
		case MADDataTypeLong: return @"MADDataTypeLong";
		case MADDataTypeLongLong: return @"MADDataTypeLongLong";
		case MADDataTypeVarChar: return @"MADDataTypeVarChar";
		case MADDataTypeShort: return @"MADDataTypeShort";
		case MADDataTypeNull: return @"MADDataTypeNull";
		default: return @"Unknown";
	}
}


/// Exact decimal helpers shared by the drivers, cache binder, formatter and
/// SQLite decimal collation.  The supported exact range is a finite decimal with
/// at most 38 significant digits and at most 38 fractional digits (NSDecimalNumber's
/// precision, matching the MADQL decimal contract).
FOUNDATION_EXPORT BOOL MADDecimalStringIsNonFinite(NSString * _Nullable text);
/// Returns the normalized plain-decimal spelling (no exponent, no leading zeros,
/// no trailing fraction zeros, zero as "0") or nil when the text is not a finite
/// decimal in the supported exact range.
FOUNDATION_EXPORT NSString * _Nullable MADDecimalCanonicalString(NSString * _Nullable text);
/// Exact numeric comparison of two canonical decimal strings.  Falls back to
/// code-point order when either string is not canonical.
FOUNDATION_EXPORT NSComparisonResult MADDecimalStringCompare(NSString * _Nonnull a, NSString * _Nonnull b);
/// The same comparison over raw UTF-8 bytes (used by the SQLite collation).
FOUNDATION_EXPORT int MADDecimalBytesCompare(const void * _Nullable a, int lenA, const void * _Nullable b, int lenB);
/// Rounds/pads a decimal string to `scale` fraction digits, rounding ties half
/// away from zero.  Non-decimal text is returned unchanged.
FOUNDATION_EXPORT NSString * _Nonnull MADDecimalStringAtScale(NSString * _Nonnull text, NSInteger scale);
/// Parses a canonical finite decimal string into NSDecimalNumber, or nil when it
/// is not representable.
FOUNDATION_EXPORT NSDecimalNumber * _Nullable MADDecimalNumberFromString(NSString * _Nullable text);

SEL MADDataTypeSelectorForSorting(MADDataType dataType);

/// YES when @c number is a boolean NSNumber.  On Windows GNUstep @c @encode(BOOL)
/// is @c "i", the same type integer 1 uses, so the class is consulted as well.
BOOL MADNumberIsBoolean(NSNumber *number);

NS_ASSUME_NONNULL_END

#endif

