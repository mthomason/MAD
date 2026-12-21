//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLExecutor.h
//  MAD
//
//  Executes a bound MADQL statement against caller-bound sources without a
//  document.  A source-local SELECT (including a join over tables of one source)
//  is generated through the driver and materialized with typed projected outputs;
//  a local SELECT runs over those materialized child results in a private SQLite
//  workspace.  Parent composition never re-opens a live source, and nothing is
//  published to a report cache.
//
//  A successfully bound MADQLBoundStatement is an immutable snapshot that
//  independent executors may reuse sequentially or concurrently.  Each executor
//  owns its private workspace, source sessions, parameters, cancellation/trace
//  state and runtime-resolved column kinds/scales; execution never writes those
//  runtime values back into the bound statement or its AST.  A single executor
//  instance is stateful and is not itself safe for concurrent calls.
//

#ifndef MAD_MADQLExecutor_h
#define MAD_MADQLExecutor_h

#import <Foundation/Foundation.h>
#import "MADQLBinding.h"
#import "MADQLCheck.h"
#import "MADQLPlan.h"
#import "MADQLSource.h"
#import "MADQueryResult.h"

NS_ASSUME_NONNULL_BEGIN

/// One executed node in the private workspace.
@interface MADQLExecutionRecord : NSObject

@property (copy, nonatomic) NSString *nodeID;
@property (copy, nonatomic) NSString *nodeName;
@property (nonatomic) MADQLBoundNodeKind nodeKind;
@property (copy, nonatomic, nullable) NSString *sourceName;
@property (copy, nonatomic, nullable) NSString *sourceSQL;
/// Number of source statements issued by this node (0 for a local node).
@property (nonatomic) NSUInteger sourceReads;
/// Number of rows materialized in this node's result table.
@property (nonatomic) NSUInteger rowsMaterialized;
@property (copy, nonatomic) NSArray<NSString *> *outputKeys;
@property (nonatomic) BOOL executed;

@end

@interface MADQLExecutor : NSObject

/// Binds and executes a parsed statement; the executor owns the resulting
/// binding for its calls.  Prefer `initWithBoundStatement:` when one immutable
/// binding will be reused across executions or shared by independent executors.
- (instancetype)initWithStatement:(MADQLStatement *)statement
						 bindings:(NSDictionary<NSString *, MADQLSourceDescriptor *> *)bindings
						  provider:(nullable id<MADQLSourceConnectionProvider>)provider
						   options:(nullable MADQLExecutionOptions *)options;

/// Initializes with an immutable bound statement.  The executor never mutates
/// `boundStatement` or its referenced AST; runtime column kinds and scales
/// resolved during execution live only in this executor's execution state.
/// Independent executors may share the same bound statement concurrently.
- (instancetype)initWithBoundStatement:(MADQLBoundStatement *)boundStatement
							  bindings:(NSDictionary<NSString *, MADQLSourceDescriptor *> *)bindings
							  provider:(nullable id<MADQLSourceConnectionProvider>)provider
							   options:(nullable MADQLExecutionOptions *)options NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

/// The bound statement used or created by the last execute/plan/check call in
/// this executor.  `checkWithCatalog:` may replace this reference with a new
/// binding; the bound statement object itself is never mutated in place.
@property (readonly, strong, nonatomic, nullable) MADQLBoundStatement *boundStatement;
/// Ordered trace of nodes executed by the last executeWithError: call.
@property (readonly, copy, nonatomic) NSArray<MADQLExecutionRecord *> *executionTrace;

/// Validate and execute.  Returns the root's rows, paged by the options.
/// The returned lazy result owns the private SQLite result workspace until it
/// is released or `rows` materializes it.  On failure returns nil with an
/// `MADQLErrorDomain` error; the error's userInfo carries every diagnostic
/// under `MADQLDiagnosticsErrorKey`.
- (nullable MADQueryResult *)executeWithError:(NSError * _Nullable * _Nullable)error;

/// Validate runtime parameter values against a parsed statement's declarations
/// without executing anything.  `values` maps declared names to JSON-shaped
/// Foundation values (see MADQLExecutionOptions.parameterValues).  When
/// `requireAllDeclared` is NO, missing declarations are left pending; supplied
/// values are still checked for unknown names, duplicates, type mismatches and
/// numeric/temporal range.  Returns NO and fills an `MADQLErrorDomain` error on
/// the first problem; never connects to a source.
FOUNDATION_EXPORT BOOL MADQLValidateParameterValues(MADQLStatement *statement,
													NSDictionary<NSString *, id> * _Nullable values,
													BOOL requireAllDeclared,
													NSError * _Nullable * _Nullable error);

/// Validate and normalize runtime parameter values into canonical typed
/// Foundation values keyed by declaration name: integers as NSNumber,
/// decimals at the declared scale, booleans as NSNumber, text as NSString,
/// temporals as canonical date/time/UTC-or-offset text, and NULL as NSNull.
/// No value is echoed in an error; diagnostics name the parameter only.
FOUNDATION_EXPORT BOOL MADQLNormalizeParameterValues(MADQLStatement *statement,
													 NSDictionary<NSString *, id> * _Nullable values,
													 BOOL requireAllDeclared,
													 NSDictionary<NSString *, id> * _Nullable * _Nullable outNormalized,
													 NSError * _Nullable * _Nullable error);

/// Build the plan without executing a data query.  `catalog` may be nil.
- (MADQLPlan *)planWithCatalog:(nullable id<MADQLSourceCatalog>)catalog
						 error:(NSError * _Nullable * _Nullable)error;

/// The structural/semantic binding this executor would run, with an optional catalog.
- (MADQLBoundStatement *)checkWithCatalog:(nullable id<MADQLSourceCatalog>)catalog;

@end

NS_ASSUME_NONNULL_END

#endif
