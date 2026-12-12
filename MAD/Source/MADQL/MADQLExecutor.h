//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLExecutor.h
//  MAD
//
//  Executes a MADQL program against caller-bound sources without a document.
//  Leaf reads push projection, predicates, joins and ordering to their source;
//  composing queries and aggregation run over an isolated local SQLite store.
//  Nothing is published to a report cache.
//

#ifndef MAD_MADQLExecutor_h
#define MAD_MADQLExecutor_h

#import <Foundation/Foundation.h>
#import "MADQLCheck.h"
#import "MADQLPlan.h"
#import "MADQLProgram.h"
#import "MADQLSource.h"
#import "MADQueryResult.h"

NS_ASSUME_NONNULL_BEGIN

@interface MADQLExecutor : NSObject

- (instancetype)initWithProgram:(MADQLProgram *)program
					   bindings:(NSDictionary<NSString *, MADQLSourceDescriptor *> *)bindings
					   provider:(id<MADQLSourceConnectionProvider>)provider
						options:(nullable MADQLExecutionOptions *)options NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

/// Validate and execute.  Returns the root's rows, paged by the options.
/// On failure returns nil with an `MADQLErrorDomain` error; the error's
/// userInfo carries every diagnostic under `MADQLDiagnosticsErrorKey`.
- (nullable MADQueryResult *)executeWithError:(NSError * _Nullable * _Nullable)error;

/// Build the plan without executing a data query.  `catalog` may be nil.
- (MADQLPlan *)planWithCatalog:(nullable id<MADQLSourceCatalog>)catalog
						 error:(NSError * _Nullable * _Nullable)error;

/// The structural check this executor would run, with an optional catalog.
- (MADQLCheckedProgram *)checkWithCatalog:(nullable id<MADQLSourceCatalog>)catalog;

@end

NS_ASSUME_NONNULL_END

#endif
