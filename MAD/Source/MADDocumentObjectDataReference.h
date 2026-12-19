//
//  MADDocumentObjectDataReference.h
//  MAD
//
//  Created by Michael on 1/16/17.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MAD_MADDocumentObjectDataReference_h
#define MAD_MADDocumentObjectDataReference_h

#include <TargetConditionals.h>
#import <Foundation/NSObject.h>
#import <Foundation/NSValue.h>
#import <MADFoundation/MADDataType.h>
#import <MAD/MADDocumentObjectType.h>
#import <MAD/MADAggregateFunctionGroupByType.h>
#import <MAD/MADAggregateFunctionType.h>

NS_ASSUME_NONNULL_BEGIN

@protocol MADPrintPageRendererDataSourceProtocol, MADBarcodeProtocol;
@class RptqDocumentElement, RptqQueryField, MADDocumentObjectDataReference, MADElementStylizedText, NSMutableDictionary;

#if defined(__APPLE__) && TARGET_OS_OSX
@class NSImage;
typedef NSImage MADReferenceImage;
#elif defined(__APPLE__)
@class UIImage;
typedef UIImage MADReferenceImage;
#else
// No AppKit or UIKit: the element's picture is the store's wire format itself.
// The render layer hands these bytes to a line representation, whose -imageData
// is what the exporters embed (the barcode closure's seam).
@class NSData;
typedef NSData MADReferenceImage;
#endif

@protocol MADDocumentObjectDataReferenceProtocol <NSObject>
@required
- (NSDictionary <NSString *, id> *)fontAttributes:(MADDocumentObjectDataReference *)dataRef;
@end

@interface MADDocumentObjectDataReference : NSObject <NSCopying>

/// Weak and not always set; nil after the data source goes away.
@property (readonly, nonatomic, nullable, weak) NSObject <MADPrintPageRendererDataSourceProtocol> *datasource;
/// Never populated today; nil is the normal state.
@property (readonly, nonatomic, nullable, strong) NSMutableDictionary <NSNumber *, MADElementStylizedText *> *fontDescriptors;
/// Weak; nil once the element is released.
@property (readwrite, nonatomic, nullable, weak) __kindof RptqDocumentElement *item;
@property (readonly, nonatomic, assign) MADPrintPageElementType type;
@property (readwrite, nonatomic, assign) NSUInteger pageIndex;
@property (readwrite, nonatomic, assign) NSUInteger detailRowId;

+ (instancetype)newDocumentObjectDataReference:(NSObject <MADPrintPageRendererDataSourceProtocol> *)datasource
									  delegate:(NSObject <MADDocumentObjectDataReferenceProtocol> *)delegate
										  page:(NSUInteger)page
										  item:(__kindof RptqDocumentElement *)item
										itemID:(NSUInteger)itemID;
/// nil when the delegate is gone; callers treat nil as "no attributes".
- (nullable NSDictionary <NSString *, id> *)fontAttributes;
- (NSString *)formattedString:(MADDataType)dataType forValue:(nullable id)value;

/// The presentation data type for a query field.  The document schema field's
/// declared type is authoritative for new and legacy documents; an ambiguous
/// legacy Number field whose published result column is itself an exact Decimal
/// (a revision-5 document whose schema was written before the mapping was
/// corrected) is presented as Decimal so the exact stored value is not rounded
/// through a double.  The result column metadata is the proof: a legacy Number
/// column keeps the approximate Number presentation.
- (MADDataType)resolvedDataTypeForQueryField:(nullable RptqQueryField *)field
									fieldKey:(nullable NSString *)fieldKey;

@end

@interface MADDocumentObjectDataReferenceLabelStatic : MADDocumentObjectDataReference

@property (nonatomic, copy, readonly) NSString *text;

@end

@interface MADDocumentObjectDataReferenceLabelDynamic : MADDocumentObjectDataReference

/// nil when the referenced field, its key, or the data source cannot be resolved.
@property (nonatomic, copy, readonly, nullable) NSString *fieldKey;
- (NSString *)formattedStringForValue:(nullable id)value;

@end

@interface MADDocumentObjectDataReferenceAggregate : MADDocumentObjectDataReference

/// nil when the element, its aggregate field, schema field, table, or data
/// source cannot be resolved.  The caller treats nil as "no key" and skips it.
@property (nonatomic, copy, readonly, nullable) NSString *fieldKey;
@property (nonatomic, assign, readonly) int32_t groupNumber;
@property (nonatomic, assign, readonly) BOOL calculateInMemory;
@property (nonatomic, assign, readonly) MTAggregateGroupByType groupType;
@property (nonatomic, assign, readonly) MTAggregateFunctionType functionType;
- (NSString *)formattedStringForValue:(nullable id)value;

/// Error-reporting field resolution and formatting.  A nil fieldKey with an error
/// describes the missing element, query field, empty schema-field name or table,
/// database, data source or unmapped result column.  These are the forms the page
/// walk uses so a missing definition fails the render instead of drawing an empty
/// value for the missing field.
- (nullable NSString *)fieldKeyWithError:(NSError * _Nullable __autoreleasing *)error;
- (nullable NSString *)formattedStringForValue:(nullable id)value
										 error:(NSError * _Nullable __autoreleasing *)error;

@end

@interface MADDocumentObjectDataReferenceImage : MADDocumentObjectDataReference

@property (nullable, nonatomic, copy, readonly) MADReferenceImage *image;

@end

@interface MADDocumentObjectDataReferenceGroupKey : MADDocumentObjectDataReference

/// The group level the element displays, 0-based in the query's weight-sorted
/// group order -- the same order the formatter lays group sections out in.
@property (nonatomic, assign, readonly) int16_t groupNumber;
/// The result column key of the level's grouping field; nil when the element,
/// its query group, or the field for the level cannot be resolved.  A composed
/// field's explicit output key resolves without a datasource; an alias-qualified
/// key also requires the datasource's database.
@property (nonatomic, copy, readonly, nullable) NSString *fieldKey;
- (NSString *)formattedStringForValue:(nullable id)value;

@end

NS_ASSUME_NONNULL_END

#endif
