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

@interface MADQLBoundOutput : NSObject

/// Stable identity within the bound statement, independent of display alias
/// renames: `<nodeID>.o<ordinal>`.
@property (copy, nonatomic) NSString *identifier;
/// Public output key (explicit alias, inherited field name, or generated key).
@property (copy, nonatomic) NSString *key;
@property (copy, nonatomic) NSString *name;
@property (nonatomic) NSUInteger ordinal;
@property (strong, nonatomic) MADQLExpression *expression;
@property (nonatomic) MADQueryValueKind kind;
@property (nonatomic) int16_t scale;
@property (nonatomic) BOOL nullable;
/// YES for an offset-aware TIMESTAMPTZ expression (runtime typing aid).
@property (nonatomic) BOOL offsetAware;
/// YES when the output is the untyped NULL literal (used by compound typing).
@property (nonatomic) BOOL nullLiteral;
/// Source lineage strings such as `sales.InvoiceHeader.Amount` or `q1.Outstanding`.
@property (copy, nonatomic) NSArray<NSString *> *lineage;
/// YES when the output is a direct field reference (possibly through a child output).
@property (nonatomic) BOOL isSimpleField;
/// For a simple field: its effective input alias and field name.
@property (copy, nonatomic, nullable) NSString *sourceAlias;
@property (copy, nonatomic, nullable) NSString *sourceField;
/// For a synthetic scan output: the physical source field name.
@property (copy, nonatomic, nullable) NSString *sourceFieldName;
/// YES for a private column of a synthetic scan or an internal dependency.
@property (nonatomic) BOOL isPrivate;

@end

@interface MADQLBoundInput : NSObject

/// The effective alias this input is named by in the SELECT.
@property (copy, nonatomic) NSString *alias;
@property (strong, nonatomic, nullable) MADQLIdentifier *declaredAlias;
@property (nonatomic) BOOL explicitAlias;
@property (nonatomic) NSUInteger index;
@property (nonatomic) MADQLRelationKind relationKind;
@property (nonatomic) BOOL isDerived;
/// Upstream materialized node (derived child, WITH definition, or synthetic scan).
@property (copy, nonatomic, nullable) NSString *upstreamNodeID;
/// Logical source nickname for a physical table input.
@property (copy, nonatomic, nullable) NSString *sourceName;
/// Physical table path remainder (after the source nickname), e.g. `InvoiceHeader`.
@property (copy, nonatomic) NSArray<NSString *> *physicalPathComponents;
/// Full written path components for lineage and full-qualified field matching.
@property (copy, nonatomic) NSArray<NSString *> *tablePath;
/// WITH definition name when this input resolved to one.
@property (copy, nonatomic, nullable) NSString *withName;
@property (strong, nonatomic) MADQLRelation *relation;
@property (strong, nonatomic, nullable) MADQLSpan *span;
@property (copy, nonatomic, nullable) NSDictionary<NSString *, MADQLBoundOutput *> *upstreamOutputsByKey;

@end

@interface MADQLBoundOrderKey : NSObject

@property (strong, nonatomic) MADQLOrderKey *sourceKey;
@property (nonatomic) MADQLReferenceBindingKind referenceBindingKind;
@property (copy, nonatomic, nullable) NSString *inputAlias;
@property (copy, nonatomic, nullable) NSString *fieldName;
@property (copy, nonatomic, nullable) NSString *outputKey;
@property (copy, nonatomic, nullable) NSString *ownerNodeID;
@property (nonatomic) MADQLOrderDirection direction;
@property (nonatomic) MADQLNullsPlacement nullsPlacement;
@property (nonatomic) MADQueryValueKind kind;
@property (nonatomic) int16_t scale;
@property (strong, nonatomic) MADQLSpan *span;

@end

@interface MADQLBoundNode : NSObject

/// Stable structural node ID assigned in source order (`q0`, `q1`, ...).
@property (copy, nonatomic) NSString *nodeID;
/// User-facing name: `root`, the derived alias (`s`, `w`), or a WITH name.
@property (copy, nonatomic) NSString *name;
@property (nonatomic) MADQLBoundNodeKind kind;
@property (nonatomic) BOOL isSynthetic;
@property (nonatomic) BOOL isRoot;
@property (nonatomic) BOOL reachable;
@property (strong, nonatomic, nullable) MADQLSelectQuery *query;

/// Inputs in FROM/JOIN left-to-right textual order.
@property (copy, nonatomic) NSArray<MADQLBoundInput *> *inputs;
/// Upstream node IDs this node reads (derived, WITH and synthetic scan nodes).
@property (copy, nonatomic) NSArray<NSString *> *dependencies;
/// Set-operation metadata: the operator (`None` for a single-operand wrapper)
/// and its materialized operand nodes.
@property (nonatomic) MADQLSetOperationKind setOperation;
@property (copy, nonatomic, nullable) NSString *setLeftNodeID;
@property (copy, nonatomic, nullable) NSString *setRightNodeID;
/// Public ordered outputs (for a synthetic scan: its private projected fields).
@property (copy, nonatomic) NSArray<MADQLBoundOutput *> *outputs;
@property (copy, nonatomic) NSArray<MADQLBoundOrderKey *> *orderKeys;

/// Source-local and synthetic scan metadata.
@property (copy, nonatomic, nullable) NSString *sourceName;
@property (copy, nonatomic, nullable) NSString *driverToken;
@property (copy, nonatomic, nullable) NSArray<NSString *> *physicalPathComponents;
@property (copy, nonatomic, nullable) NSString *effectiveTableAlias;
@property (copy, nonatomic, nullable) NSString *physicalTableName;

@property (nonatomic) BOOL distinct;
@property (nonatomic) BOOL hasAggregates;
@property (nonatomic) BOOL hasGrouping;
@property (nonatomic) BOOL hasHaving;
/// Whole SELECT may be generated as one source statement.
@property (nonatomic) BOOL pushable;
@property (copy, nonatomic) NSArray<NSString *> *localOperations;
@property (copy, nonatomic) NSArray<NSString *> *warnings;
@property (strong, nonatomic, nullable) MADQLSpan *span;

@end

@interface MADQLBoundStatement : NSObject

@property (strong, nonatomic) MADQLStatement *statement;
@property (copy, nonatomic) NSString *rootNodeID;
/// All created nodes, keyed by nodeID.
@property (copy, nonatomic) NSDictionary<NSString *, MADQLBoundNode *> *nodesByID;
/// Reachable nodes in dependency order (children first, source-order ties).
@property (copy, nonatomic) NSArray<MADQLBoundNode *> *orderedNodes;
/// Public result columns per node.
@property (copy, nonatomic) NSDictionary<NSString *, NSArray<MADQueryColumn *> *> *columnsByNodeID;
@property (copy, nonatomic) NSArray<MADQLDiagnostic *> *diagnostics;
@property (copy, nonatomic) NSArray<NSString *> *warnings;
@property (copy, nonatomic) NSArray<NSString *> *checksPerformed;
@property (copy, nonatomic) NSArray<NSString *> *checksPending;
@property (nonatomic) BOOL catalogChecked;
@property (readonly, nonatomic) BOOL succeeded;

@end

@interface MADQLBinder : NSObject

/// Bind one parsed statement.  `bindings` and `catalog` may be nil for a purely
/// structural offline check.  Diagnostics carry stable codes, reasons and
/// UTF-8 byte spans; a failed bind still returns a result with diagnostics.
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
