//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLISourceMigration.h
//  mad
//
//  Builds and applies one reviewed source change to a leaf query.  The model is
//  traced by typed identity: query fields, joins, predicates, sort keys, groups,
//  aggregate inputs, parent projections, labels, barcodes and formula source text.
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

/// Error and warning diagnostics in the plan's stable shape:
/// severity, code, message and, where applicable, element.
@property (copy, nonatomic, readonly) NSArray<NSDictionary<NSString *, id> *> *diagnostics;
@property (readonly, nonatomic) BOOL hasErrors;
/// Formula elements whose source text this migration rewrites: element, before, after.
@property (copy, nonatomic, readonly) NSArray<NSDictionary<NSString *, id> *> *formulaRewrites;

+ (instancetype)migrationForModel:(RptqDocument *)model
							 leaf:(RptqQuery *)leaf
						   change:(NSDictionary<NSString *, id> *)change
						 snapshot:(MADCLISourceSnapshot *)snapshot;

/// Mutates the open document's store context.  Call only when hasErrors is NO
/// and after the caller has verified the document and snapshot digests.
- (BOOL)applyToContext:(RptqStoreContext *)context error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END

#endif
