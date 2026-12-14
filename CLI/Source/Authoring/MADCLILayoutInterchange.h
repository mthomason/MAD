//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLILayoutInterchange.h
//  mad
//
//  Layout model v1: the versioned, offline interchange for one query's bands and
//  elements.  Element references use stable field keys, never captions or
//  ordinals.  The model is a view of the running engine: `layout kinds` derives
//  the supported kinds and properties from the classes this build links.
//

#ifndef MAD_MADCLILayoutInterchange_h
#define MAD_MADCLILayoutInterchange_h

#import <Foundation/Foundation.h>

@class MADHeadlessDocument, RptqDocument, RptqQuery, RptqDocumentSection, RptqQueryField;

NS_ASSUME_NONNULL_BEGIN

@interface MADCLILayoutInterchange : NSObject

/// The document's current model for `query` (or the layout root when nil).
+ (nullable NSDictionary *)modelForDocument:(MADHeadlessDocument *)document
									  query:(nullable RptqQuery *)query
									  error:(NSError * _Nullable * _Nullable)error;

/// A generated table model: headings in the page header, one bound data field
/// per output key in the detail band.  It is not applied to the document.
+ (nullable NSDictionary *)tableModelForDocument:(MADHeadlessDocument *)document
										   query:(nullable RptqQuery *)query
										   error:(NSError * _Nullable * _Nullable)error;

/// Validates a model against a document and query.  Answers the diagnostics,
/// or nil with `error` when the model itself cannot be read.
+ (nullable NSArray<NSDictionary *> *)checkModel:(NSDictionary *)model
									   document:(MADHeadlessDocument *)document
										  query:(nullable RptqQuery *)query
										  error:(NSError * _Nullable * _Nullable)error;

/// Replaces the selected query's layout with the model.  Every reference is
/// resolved before anything is deleted; a failure leaves the document's working
/// store unchanged apart from being discarded, and no destination is written.
+ (BOOL)applyModel:(NSDictionary *)model
		  document:(MADHeadlessDocument *)document
			 query:(nullable RptqQuery *)query
			 error:(NSError * _Nullable * _Nullable)error;

/// The capabilities of each element kind this build links, derived from the
/// element classes rather than a second fixed list.
+ (NSArray<NSDictionary *> *)kindCapabilities;

/// Walk a published generation with the real page walker and report rendering
/// defects.  The document must already have a current or pinned result.
+ (NSArray<NSDictionary *> *)verifyDocument:(MADHeadlessDocument *)document
									  query:(nullable RptqQuery *)query;

/// The stable field key a layout element uses for `field`.
+ (NSString *)fieldKeyForField:(RptqQueryField *)field;

/// The field a stable key names, or nil.
+ (nullable RptqQueryField *)fieldForKey:(NSString *)key inQuery:(RptqQuery *)query;

/// Resolves the query a model names; nil selects the layout root.
+ (nullable RptqQuery *)queryForDocument:(RptqDocument *)model
							 queryIdentifier:(nullable NSNumber *)identifier
									 error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END

#endif
