//
//  RptqDocumentElementAggregate+Extras.h
//  Reports
//
//  Created by Michael Thomason on 3/17/13.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef Reports_RptqDocumentElementAggregate_Extras_h
#define Reports_RptqDocumentElementAggregate_Extras_h

#import <MAD/RptqDocumentElementAggregate.h>
#import <MAD/RptqDocumentElement+Extras.h>

#import <MAD/MADAggregateFunctionType.h>
#import <MAD/MADAggregateFunctionInputType.h>
#import <MAD/MADAggregateFunctionGroupByType.h>

#import <MADFoundation/MADDataType.h>

extern NSString * const MTAggregateTypeKeyGroupType;
extern NSString * const MTAggregateTypeKeyFunctionType;
extern NSString * const MTAggregateTypeKeyGroupNumber;

NS_ASSUME_NONNULL_BEGIN

@interface RptqDocumentElementAggregate (Extras)

	+ (NSString *)newStringDisplayForType:(MTAggregateFunctionType)aggregateFunctionType;
	+ (NSString *)newStringDisplayForGroupByType:(MTAggregateGroupByType)groupByType;

	/// Human group numbering for a stored zero-based section group level.  The
	/// stored level is what the renderer consumes; display only adds one for a
	/// valid non-negative level and leaves invalid negative values unchanged.
	+ (int32_t)displayGroupNumberForStoredLevel:(int32_t)groupNumber;

	/// Resolves `aggregateObjectID` as the entity its `inputType` names
	/// (`RptqQueryField` for Field, `RptqDocumentElementFormula` for Formula),
	/// validates the formula is not owned by a different aggregate, and only then
	/// updates the function/group/input fields and saves. Returns NO with `error`
	/// set and leaves the aggregate unchanged when validation or save fails.
	- (BOOL)updateAggregateFunctionWithFunctionType:(MTAggregateFunctionType)functionType
										  inputType:(MTAggregateFunctionInputType)inputType
										  groupType:(MTAggregateGroupByType)groupType
								  aggregateObjectID:(int64_t)aggregateObject  //RptqQueryField or MTAggregateFunctionInputTypeFormula
										groupNumber:(int32_t)groupNumber
											  error:(NSError * _Nullable __autoreleasing *)error;
	- (NSString *)designerRepresentationText;

@end

NS_ASSUME_NONNULL_END

#endif
