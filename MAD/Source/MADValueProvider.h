//
//  MADValueProvider.h
//  MAD
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Private value-resolution boundary for report elements (Stage 3E.1).  Not a
//  public header: it is not imported by MAD.h and is not in the framework's
//  Public Headers phase.  The existing static and dynamic label references are
//  the conformers; no wrapper object is allocated per element placement.
//
//  A provider resolves one raw typed value in the render context the reference
//  already holds (the current datasource, owning query and field identity, the
//  detail row and the page) and formats that value as a separate operation.  The
//  text presentation consumes either source through this one contract; page
//  layout, measurement, grouping and pagination stay unaware of provider kinds.
//

#ifndef MAD_MADValueProvider_h
#define MAD_MADValueProvider_h

#import <Foundation/NSObject.h>
#import <Foundation/NSError.h>
#import <Foundation/NSDictionary.h>

#import "MADDocumentObjectDataReference.h"
#import "MADPrintPageElement.h"

NS_ASSUME_NONNULL_BEGIN

@class RptqQueryField;

/// The outcome of resolving a provider's raw value.
///
/// The existing datasource represents an explicit SQL NULL as [NSNull null] in a
/// non-nil row dictionary (MADDataTableFast stores the value it reads from
/// SQLite).  A nil row dictionary, a row dictionary without the resolved key, or
/// no datasource at all is an absent value.  A datasource error is a failure.
typedef NS_ENUM(NSInteger, MADValueResolutionStatus) {
	/// A typed non-NULL value was read; *value holds the existing raw object.
	MADValueResolutionStatusValue = 0,
	/// The row holds an explicit SQL NULL; *value is [NSNull null].
	MADValueResolutionStatusNull,
	/// No row, key or value is present; *value is nil.
	MADValueResolutionStatusAbsent,
	/// The read failed; *error is the datasource error and *value is nil.
	MADValueResolutionStatusFailure,
};

/// One synchronous resolution operation plus a separate formatting operation.
@protocol MADValueProvider <NSObject>
@required
/// Resolves the raw value in the reference's existing render context.
- (MADValueResolutionStatus)resolveValueWithError:(NSError * _Nullable __autoreleasing *)error
											value:(id _Nullable __autoreleasing *)value;
/// Formats a raw value for display.  Kept separate from resolution so a
/// presentation owns the conversion it actually needs; display text is never
/// handed back in as a raw value.
- (NSString *)formattedStringForValue:(nullable id)value;
@optional
/// The result-column key a failure should name, when one applies.
- (nullable NSString *)valueFieldKey;
@end

/// The existing reference classes conform directly, through private
/// declarations rather than a change to the public headers.
@interface MADDocumentObjectDataReferenceLabelStatic (MADValueProviderConformance) <MADValueProvider>
@end

@interface MADDocumentObjectDataReferenceLabelDynamic (MADValueProviderConformance) <MADValueProvider>
@end

@interface MADDocumentObjectDataReference (MADValueProviderFieldKey)
/// Shared, scoped field-key resolution: prefers a nonempty explicit outputKey
/// (a composed root's result column), otherwise the field's owning database
/// queryKey for its query alias and schema field name.  Nil when the field,
/// its schema name, alias or database cannot be resolved.  Never substitutes
/// another node's column, a fallback alias after an explicit key misses, or a
/// display caption.
- (nullable NSString *)valueFieldKeyForQueryField:(nullable RptqQueryField *)field;
@end

/// Shared row lookup against an already-read row dictionary.  Never looks up a
/// nil key; returns the existing typed object through @c value.
extern MADValueResolutionStatus MADResolveRowValue(NSDictionary<NSString *, id> * _Nullable rowData,
													NSString * _Nullable fieldKey,
													id _Nullable __autoreleasing * _Nullable value);

/// Wraps a datasource read failure into the render error domain with the
/// element, page, field and operation context.  Shared by the text and barcode
/// initializers.
extern NSError * _Nullable MADPrintPageElementDataError(NSError * _Nullable source,
														MADDocumentObjectDataReference * _Nullable definition,
														NSString * _Nullable fieldKey);

/// The private setter for an element's renderError (readonly in the public
/// header, readwrite in MADPrintPageElement's own class extension).
@interface MADPrintPageElement (MADValueProviderFailure)
- (void)setRenderError:(nullable NSError *)renderError;
@end

NS_ASSUME_NONNULL_END

#endif
