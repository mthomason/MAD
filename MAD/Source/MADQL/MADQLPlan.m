//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLPlan.m
//  MAD
//

#import "MADQLPlan.h"

NSString *MADQLStringForPlanStageKind(MADQLPlanStageKind kind) {
	switch (kind) {
		case MADQLPlanStageKindSourceRead:		return @"source-read";
		case MADQLPlanStageKindLocalJoin:		return @"local-join";
		case MADQLPlanStageKindLocalAggregate:	return @"local-aggregate";
		case MADQLPlanStageKindLocalOrder:		return @"local-order";
		case MADQLPlanStageKindReturn:			return @"return";
		case MADQLPlanStageKindLocalEvaluate:	return @"local-evaluate";
		case MADQLPlanStageKindSyntheticScan:	return @"synthetic-scan";
		case MADQLPlanStageKindSetOperation:	return @"set-operation";
	}
	return @"source-read";
}

@implementation MADQLPlanStage
@end

@implementation MADQLPlan
@end
