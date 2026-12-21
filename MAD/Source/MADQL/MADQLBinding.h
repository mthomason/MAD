//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLBinding.h
//  MAD
//
//  Semantic binding for a MADQL statement: lexical scopes, alias visibility,
//  output identities, dependency graph, source-local versus local lowering,
//  typed output columns, and plan/diagnostic records.  Binding is pure: it
//  reads only the parsed AST, the caller's non-secret bindings and an optional
//  metadata catalog.  It never opens a source or reads a row.
//

#ifndef MAD_MADQLBinding_h
#define MAD_MADQLBinding_h

#import <Foundation/Foundation.h>
#import "MADQLStatement.h"
#import "MADQLSource.h"
#import "MADQueryResult.h"
#import "MADQLPlan.h"

@class MADDatabase;

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MADQLBoundNodeKind) {
	MADQLBoundNodeKindSourceLocal = 0,	// whole SELECT runs against one source
	MADQLBoundNodeKindLocal = 1,		// SELECT runs over materialized inputs
	MADQLBoundNodeKindSyntheticScan = 2,// internal read of one physical table
	MADQLBoundNodeKindSetOperation = 3,	// local UNION/INTERSECT/EXCEPT over materialized operands
};

/// Bound model objects are immutable snapshots once `MADQLBinder` returns a
/// successfully bound statement.  Independent `MADQLExecutor` instances may
/// reuse the same bound statement, including concurrently: execution resolves
/// runtime column kinds and scales into execution-local state and never writes
/// back into this graph.  The bound nodes reference the bound statement's
/// parsed AST (`statement`, `node.query`, `output.expression` and the order-key
/// source expressions); binding annotates that AST once, so callers must treat
/// the statement and its referenced AST objects as read-only after binding.
@interface MADQLBoundOutput : NSObject

/// Stable identity within the bound statement, independent of display alias
/// renames: `<nodeID>.o<ordinal>`.
@property (readonly, copy, nonatomic) NSString *identifier;
/// Public output key (explicit alias, inherited field name, or generated key).
@property (readonly, copy, nonatomic) NSString *key;
@property (readonly, copy, nonatomic) NSString *name;
@property (readonly, nonatomic) NSUInteger ordinal;
@property (readonly, strong, nonatomic) MADQLExpression *expression;
/// Bind-time declared kind.  `MADQueryValueKindUnknown` and
/// `MADQueryValueKindNull` leave the runtime kind to per-execution resolution.
@property (readonly, nonatomic) MADQueryValueKind kind;
/// Bind-time declared decimal scale; zero defers to runtime source metadata.
@property (readonly, nonatomic) int16_t scale;
@property (readonly, nonatomic) BOOL nullable;
/// YES for an offset-aware TIMESTAMPTZ expression (runtime typing aid).
@property (readonly, nonatomic) BOOL offsetAware;
/// YES when the output is the untyped NULL literal (used by compound typing).
@property (readonly, nonatomic) BOOL nullLiteral;
/// Source lineage strings such as `sales.InvoiceHeader.Amount` or `q1.Outstanding`.
@property (readonly, copy, nonatomic) NSArray<NSString *> *lineage;
/// YES when the output is a direct field reference (possibly through a child output).
@property (readonly, nonatomic) BOOL isSimpleField;
/// For a simple field: its effective input alias and field name.
@property (readonly, copy, nonatomic, nullable) NSString *sourceAlias;
@property (readonly, copy, nonatomic, nullable) NSString *sourceField;
/// For a synthetic scan output: the physical source field name.
@property (readonly, copy, nonatomic, nullable) NSString *sourceFieldName;
/// YES for a private column of a synthetic scan or an internal dependency.
@property (readonly, nonatomic) BOOL isPrivate;

@end

@interface MADQLBoundInput : NSObject

/// The effective alias this input is named by in the SELECT.
@property (readonly, copy, nonatomic) NSString *alias;
@property (readonly, strong, nonatomic, nullable) MADQLIdentifier *declaredAlias;
@property (readonly, nonatomic) BOOL explicitAlias;
@property (readonly, nonatomic) NSUInteger index;
@property (readonly, nonatomic) MADQLRelationKind relationKind;
@property (readonly, nonatomic) BOOL isDerived;
/// Upstream materialized node (derived child, WITH definition, or synthetic scan).
@property (readonly, copy, nonatomic, nullable) NSString *upstreamNodeID;
/// Logical source nickname for a physical table input.
@property (readonly, copy, nonatomic, nullable) NSString *sourceName;
/// Physical table path remainder (after the source nickname), e.g. `InvoiceHeader`.
@property (readonly, copy, nonatomic) NSArray<NSString *> *physicalPathComponents;
/// Full written path components for lineage and full-qualified field matching.
@property (readonly, copy, nonatomic) NSArray<NSString *> *tablePath;
/// WITH definition name when this input resolved to one.
@property (readonly, copy, nonatomic, nullable) NSString *withName;
@property (readonly, strong, nonatomic) MADQLRelation *relation;
@property (readonly, strong, nonatomic, nullable) MADQLSpan *span;
@property (readonly, copy, nonatomic, nullable) NSDictionary<NSString *, MADQLBoundOutput *> *upstreamOutputsByKey;

@end

@interface MADQLBoundOrderKey : NSObject

@property (readonly, strong, nonatomic) MADQLOrderKey *sourceKey;
@property (readonly, nonatomic) MADQLReferenceBindingKind referenceBindingKind;
@property (readonly, copy, nonatomic, nullable) NSString *inputAlias;
@property (readonly, copy, nonatomic, nullable) NSString *fieldName;
@property (readonly, copy, nonatomic, nullable) NSString *outputKey;
@property (readonly, copy, nonatomic, nullable) NSString *ownerNodeID;
@property (readonly, nonatomic) MADQLOrderDirection direction;
@property (readonly, nonatomic) MADQLNullsPlacement nullsPlacement;
@property (readonly, nonatomic) MADQueryValueKind kind;
@property (readonly, nonatomic) int16_t scale;
@property (readonly, strong, nonatomic) MADQLSpan *span;

@end

@interface MADQLBoundNode : NSObject

/// Stable structural node ID assigned in source order (`q0`, `q1`, ...).
@property (readonly, copy, nonatomic) NSString *nodeID;
/// User-facing name: `root`, the derived alias (`s`, `w`), or a WITH name.
@property (readonly, copy, nonatomic) NSString *name;
@property (readonly, nonatomic) MADQLBoundNodeKind kind;
@property (readonly, nonatomic) BOOL isSynthetic;
@property (readonly, nonatomic) BOOL isRoot;
@property (readonly, nonatomic) BOOL reachable;
@property (readonly, strong, nonatomic, nullable) MADQLSelectQuery *query;

/// Inputs in FROM/JOIN left-to-right textual order.
@property (readonly, copy, nonatomic) NSArray<MADQLBoundInput *> *inputs;
/// Upstream node IDs this node reads (derived, WITH and synthetic scan nodes).
@property (readonly, copy, nonatomic) NSArray<NSString *> *dependencies;
/// Set-operation metadata: the operator (`None` for a single-operand wrapper)
/// and its materialized operand nodes.
@property (readonly, nonatomic) MADQLSetOperationKind setOperation;
@property (readonly, copy, nonatomic, nullable) NSString *setLeftNodeID;
@property (readonly, copy, nonatomic, nullable) NSString *setRightNodeID;
/// Public ordered outputs (for a synthetic scan: its private projected fields).
@property (readonly, copy, nonatomic) NSArray<MADQLBoundOutput *> *outputs;
@property (readonly, copy, nonatomic) NSArray<MADQLBoundOrderKey *> *orderKeys;

/// Source-local and synthetic scan metadata.
@property (readonly, copy, nonatomic, nullable) NSString *sourceName;
@property (readonly, copy, nonatomic, nullable) NSString *driverToken;
@property (readonly, copy, nonatomic, nullable) NSArray<NSString *> *physicalPathComponents;
@property (readonly, copy, nonatomic, nullable) NSString *effectiveTableAlias;
@property (readonly, copy, nonatomic, nullable) NSString *physicalTableName;

@property (readonly, nonatomic) BOOL distinct;
@property (readonly, nonatomic) BOOL hasAggregates;
@property (readonly, nonatomic) BOOL hasGrouping;
@property (readonly, nonatomic) BOOL hasHaving;
/// Whole SELECT may be generated as one source statement.
@property (readonly, nonatomic) BOOL pushable;
@property (readonly, copy, nonatomic) NSArray<NSString *> *localOperations;
@property (readonly, copy, nonatomic) NSArray<NSString *> *warnings;
@property (readonly, strong, nonatomic, nullable) MADQLSpan *span;

@end

/// A finalized binding result.  After `MADQLBinder` returns, the statement and
/// every bound node, input, output, order key, dictionary and array below are
/// immutable read-only snapshots.  `columnsByNodeID` holds the bind-time
/// declared columns; runtime-resolved columns are owned by each execution and
/// are never stored here.  The statement is safe to pass to independent
/// `MADQLExecutor` instances concurrently.
@interface MADQLBoundStatement : NSObject

/// The parsed AST the binding annotates and refers to.  The bound statement
/// owns the read-only interpretation; callers must not mutate this statement
/// after binding.
@property (readonly, strong, nonatomic) MADQLStatement *statement;
@property (readonly, copy, nonatomic) NSString *rootNodeID;
/// All created nodes, keyed by nodeID.
@property (readonly, copy, nonatomic) NSDictionary<NSString *, MADQLBoundNode *> *nodesByID;
/// Reachable nodes in dependency order (children first, source-order ties).
@property (readonly, copy, nonatomic) NSArray<MADQLBoundNode *> *orderedNodes;
/// Bind-time public result columns per node.
@property (readonly, copy, nonatomic) NSDictionary<NSString *, NSArray<MADQueryColumn *> *> *columnsByNodeID;
@property (readonly, copy, nonatomic) NSArray<MADQLDiagnostic *> *diagnostics;
@property (readonly, copy, nonatomic) NSArray<NSString *> *warnings;
@property (readonly, copy, nonatomic) NSArray<NSString *> *checksPerformed;
@property (readonly, copy, nonatomic) NSArray<NSString *> *checksPending;
@property (readonly, nonatomic) BOOL catalogChecked;
@property (readonly, nonatomic) BOOL succeeded;

@end

@interface MADQLBinder : NSObject

/// Bind one parsed statement.  `bindings` and `catalog` may be nil for a purely
/// structural offline check.  Diagnostics carry stable codes, reasons and
/// UTF-8 byte spans; a failed bind still returns a result with diagnostics.
/// A successful result is an immutable snapshot: independent executors may
/// reuse it sequentially or concurrently, and no execution mutates it.
+ (MADQLBoundStatement *)bindStatement:(MADQLStatement *)statement
							  bindings:(nullable NSDictionary<NSString *, MADQLSourceDescriptor *> *)bindings
							   catalog:(nullable id<MADQLSourceCatalog>)catalog;

@end

/// Canonical text for a bound statement: uses the binder's effective aliases,
/// qualified field references and output-key order resolution.  It is identical
/// to MADQLCanonicalTextForStatement when the statement is already explicit.
FOUNDATION_EXPORT NSString *MADQLCanonicalTextForBoundStatement(MADQLBoundStatement *boundStatement);

/// How one source-local ORDER BY key lowers to the driver's SQL dialect.  The
/// decision is shared by binder planning, executor validation and SQL
/// generation so every path accepts and emits the same shape.
typedef NS_ENUM(NSInteger, MADQLSourceOrderStrategy) {
	/// The driver accepts `NULLS FIRST` / `NULLS LAST` directly.
	MADQLSourceOrderStrategyNativeClause = 0,
	/// The driver has fixed NULL placement and its default already matches.
	MADQLSourceOrderStrategyNativeDirection = 1,
	/// Emit a deterministic null-rank term before the directed value term.
	MADQLSourceOrderStrategyRankTerm = 2,
	/// The driver cannot prove equivalent NULL placement; refuse.
	MADQLSourceOrderStrategyUnsupported = 3,
};

/// The ordering decision for one key and driver token.
FOUNDATION_EXPORT MADQLSourceOrderStrategy MADQLSourceOrderStrategyForDriverToken(NSString * _Nullable driverToken,
																				 MADQLOrderDirection direction,
																				 MADQLNullsPlacement placement);

/// The complete ORDER BY term(s) for one resolved, dialect-quoted expression;
/// nil when the driver cannot prove equivalence.  `expressionSQL` must already
/// be a binder-verified expression quoted through the database dialect.
FOUNDATION_EXPORT NSString * _Nullable MADQLSourceOrderTermsForKey(NSString *expressionSQL,
																  NSString * _Nullable driverToken,
																  MADQLOrderDirection direction,
																  MADQLNullsPlacement placement);

/// Build the CLI/plan representation without reading any source rows.  SQL is
/// filled only when a driver instance is supplied through `sourceSQLProvider`
/// (a block returning a MADDatabase * for a source name, or nil).
FOUNDATION_EXPORT MADQLPlan * _Nullable MADQLPlanForBoundStatement(MADQLBoundStatement *boundStatement,
																   MADDatabase * _Nullable (^ _Nullable driverProvider)(NSString *sourceName),
																   NSError * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END

#endif
