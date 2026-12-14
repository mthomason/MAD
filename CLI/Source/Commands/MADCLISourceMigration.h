//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLISourceMigration.h
//  mad
//
//  Builds and applies one reviewed source change to a leaf query.  The model is
//  traced by typed identity: query fields, joins, predicates, sort keys, groups,
//  aggregate inputs, composed-parent projections, data-field labels, barcodes and
//  formula source text.  Opaque label-link text/URL is preserved with a warning.
//  Nothing here reads from or connects to a database.
//

#ifndef MAD_MADCLISourceMigration_h
#define MAD_MADCLISourceMigration_h

#import <Foundation/Foundation.h>

@class RptqDocument;
@class RptqQuery;
@class RptqStoreContext;
@class MADCLISourceSnapshot;

NS_ASSUME_NONNULL_BEGIN

@interface MADCLISourceMigration : NSObject

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

/// Error and warning diagnostics in the plan's stable shape:
/// severity, code, message and, where applicable, element, field, queryField,
/// source, query or occurrence.
@property (copy, nonatomic, readonly) NSArray<NSDictionary<NSString *, id> *> *diagnostics;
@property (readonly, nonatomic) BOOL hasErrors;
/// Formula elements whose source text this migration rewrites: element, before, after.
@property (copy, nonatomic, readonly) NSArray<NSDictionary<NSString *, id> *> *formulaRewrites;

+ (instancetype)migrationForModel:(RptqDocument *)model
							 leaf:(RptqQuery *)leaf
						   change:(NSDictionary<NSString *, id> *)change
						 snapshot:(MADCLISourceSnapshot *)snapshot;

/// Mutates the open document's store context.  Call only when hasErrors is NO,
/// for the same store context the migration was built from, and after the caller
/// has verified the document and snapshot digests.  Returns NO with an
/// MADCLIAuthoringErrorDomain error (with its stable code in userInfo[@"code"])
/// when the precondition or a deletion fails; `error` may be NULL.
- (BOOL)applyToContext:(RptqStoreContext *)context error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END

#endif
