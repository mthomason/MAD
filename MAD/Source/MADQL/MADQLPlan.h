//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLPlan.h
//  MAD
//
//  The execution plan `mad plan` prints.  It is derived without reading a
//  source row: stages, dialects, reads, local operations, projected keys and
//  warnings.  `--live` may fill in the catalog-derived types; the plan never
//  issues a data SELECT or a side-effecting EXPLAIN.
//

#ifndef MAD_MADQLPlan_h
#define MAD_MADQLPlan_h

#import <Foundation/Foundation.h>
#import "MADQueryResult.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MADQLPlanStageKind) {
	MADQLPlanStageKindSourceRead = 0,
	MADQLPlanStageKindLocalJoin,
	MADQLPlanStageKindLocalAggregate,
	MADQLPlanStageKindLocalOrder,
	MADQLPlanStageKindReturn,
	MADQLPlanStageKindLocalEvaluate,
	MADQLPlanStageKindSyntheticScan,
	MADQLPlanStageKindSetOperation,
};

FOUNDATION_EXPORT NSString *MADQLStringForPlanStageKind(MADQLPlanStageKind kind);

@interface MADQLPlanStage : NSObject
@property (nonatomic) MADQLPlanStageKind kind;
@property (copy, nonatomic) NSString *querySymbol;
@property (copy, nonatomic, nullable) NSString *sourceName;
@property (copy, nonatomic, nullable) NSString *driverToken;
@property (copy, nonatomic) NSArray<NSString *> *reads;				// table or upstream symbols
@property (copy, nonatomic) NSArray<NSString *> *localOperations;	// join, predicate, group, order
@property (copy, nonatomic) NSArray<NSString *> *outputKeys;
@property (copy, nonatomic, nullable) NSString *sql;				// generated source SQL
@property (copy, nonatomic) NSArray<MADQueryColumn *> *columns;		// known types, else Unknown

/// Stage 3 structured plan fields (additive; existing fields above remain).
@property (copy, nonatomic, nullable) NSString *nodeID;
@property (copy, nonatomic, nullable) NSString *nodeName;
/// `source` when the stage reads a source, `local` when it reads materialized inputs.
@property (copy, nonatomic, nullable) NSString *executionSite;
@property (copy, nonatomic, nullable) NSString *sourceTable;
@property (copy, nonatomic) NSArray<NSString *> *dependencies;
/// Non-public fields needed for execution but not exposed by the result.
@property (copy, nonatomic) NSArray<MADQueryColumn *> *internalColumns;
/// Risk notes attached to this stage (fan-out, independent reads, ...).
@property (copy, nonatomic) NSArray<NSString *> *risks;
@property (nonatomic) NSUInteger spanStartByte;
@property (nonatomic) NSUInteger spanEndByte;
@property (nonatomic) BOOL spanKnown;
@end

@interface MADQLPlan : NSObject
@property (copy, nonatomic) NSArray<MADQLPlanStage *> *stages;
@property (copy, nonatomic) NSArray<NSString *> *warnings;
@property (copy, nonatomic) NSArray<NSString *> *checksPerformed;
@property (copy, nonatomic) NSArray<NSString *> *checksPending;
@property (copy, nonatomic) NSDictionary<NSString *, NSString *> *sourceDrivers; // name -> token
/// The stable node ID of the root stage, when the plan was built by MADQLBinder.
@property (copy, nonatomic, nullable) NSString *rootNodeID;
@end

NS_ASSUME_NONNULL_END

#endif
