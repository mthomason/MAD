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
@end

@interface MADQLPlan : NSObject
@property (copy, nonatomic) NSArray<MADQLPlanStage *> *stages;
@property (copy, nonatomic) NSArray<NSString *> *warnings;
@property (copy, nonatomic) NSArray<NSString *> *checksPerformed;
@property (copy, nonatomic) NSArray<NSString *> *checksPending;
@property (copy, nonatomic) NSDictionary<NSString *, NSString *> *sourceDrivers; // name -> token
@end

NS_ASSUME_NONNULL_END

#endif
