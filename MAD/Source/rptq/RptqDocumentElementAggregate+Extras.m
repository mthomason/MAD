//
//  RptqDocumentElementAggregate+Extras.m
//  Reports
//
//  Created by Michael Thomason on 3/17/13.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "RptqStoreContext.h"
#import "RptqDocumentElementAggregate+Extras.h"

#import <MADFoundation/madlog.h>
#import <CoreFoundation/CFNumber.h>

#import <Foundation/NSSortDescriptor.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSError.h>

#import "RptqDocument.h"
#import "RptqDocumentElement+Extras.h"
#import "RptqDocumentElementFormula.h"
#import "RptqQueryField.h"
#import "RptqQueryField+Extras.h"

#import "RptqDataHelper.h"

static os_log_t rptq_log;

NSString * const MTAggregateTypeKeyGroupType = @"MTAggregateTypeKeyGroupType";
NSString * const MTAggregateTypeKeyFunctionType = @"MTAggregateTypeKeyFunctionType";
NSString * const MTAggregateTypeKeyGroupNumber = @"MTAggregateTypeKeyGroupNumber";

static NSError *MADUpdateAggregateError(MADDocumentElementDefinitionErrorCode code, NSString *message, NSError *underlying) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionaryWithObject: message ?: @"The aggregate could not be updated."
																		 forKey: NSLocalizedDescriptionKey];
	if (underlying != nil) userInfo[NSUnderlyingErrorKey] = underlying;
	return [NSError errorWithDomain: MADDocumentElementDefinitionErrorDomain code: code userInfo: userInfo];
}

@implementation RptqDocumentElementAggregate (Extras)

#pragma mark -
#pragma mark Static

+ (void)load {
	if (self == [RptqDocumentElementAggregate class]) {
		NSString *c = NSStringFromClass([RptqDocumentElementAggregate class]);
		rptq_log = os_log_create("com.mad", c.UTF8String);
	}
}

#pragma mark - Overrides

+ (instancetype)getElementForObjectID: (int64_t)objectId
					fromObjectContext: (RptqStoreContext *)managedObjectContext {
	RptqObject *result = [managedObjectContext objectForEntity:NSStringFromClass([RptqDocumentElement class])
												   identifier:objectId];
	if (!result) {
		os_log_error(rptq_log, "Error loading object with ID: %lld", objectId);
	}
	return (RptqDocumentElementAggregate *)result;
}

- (NSString *)designerRepresentationText {
	NSString *toStringHumanReadable = [self.aggregateField toStringHumanReadable];
	if (toStringHumanReadable.length == 0 && self.aggregateFunction != nil) {
		RptqDocumentElementFormula *formula = self.aggregateFunction;
		toStringHumanReadable = formula.name.length > 0 ? formula.name : formula.source;
	}
	if (toStringHumanReadable.length == 0) toStringHumanReadable = @"";
	NSString *functionNameShort = [RptqDocumentElementAggregate shortDisplayStringForType: self.functionType];
	return [[NSString alloc] initWithFormat:@"%@(%@)", functionNameShort, toStringHumanReadable];
}

- (NSString *)functionName {
	return [RptqDocumentElementAggregate newStringDisplayForType: self.functionType];
}

+ (NSString *)shortDisplayStringForType:(MTAggregateFunctionType)aggregateFunctionType {
	
	switch (aggregateFunctionType) {
			
		case MTAggregateFunctionTypeCount:
			return NSLocalizedString(@"Count", @"Count");
			break;
			
		case MTAggregateFunctionTypeFirst:
			return NSLocalizedString(@"First", @"First");
			break;
			
		case MTAggregateFunctionTypeLast:
			return NSLocalizedString(@"Last", @"Last");
			break;
			
		case MTAggregateFunctionTypeMax:
			return NSLocalizedString(@"Max", @"Max");
			break;
			
		case MTAggregateFunctionTypeMean:
			return NSLocalizedString(@"Mean", @"Mean");
			break;
			
		case MTAggregateFunctionTypeMin:
			return NSLocalizedString(@"Min", @"Min");
			break;
			
		case MTAggregateFunctionTypeSum:
			return NSLocalizedString(@"Sum", @"Sum");
			break;

		default:
			return @"";
			break;
	}
}

+ (NSString *)newStringDisplayForType:(MTAggregateFunctionType)aggregateFunctionType {

	switch (aggregateFunctionType) {
		case MTAggregateFunctionTypeCount: return NSLocalizedString(@"Count", @"Count");
		case MTAggregateFunctionTypeFirst: return NSLocalizedString(@"First", @"First");
		case MTAggregateFunctionTypeLast: return NSLocalizedString(@"Last", @"Last");
		case MTAggregateFunctionTypeMax: return NSLocalizedString(@"Maximum", @"Maximum");
		case MTAggregateFunctionTypeMean: return NSLocalizedString(@"Mean", @"Mean");
		case MTAggregateFunctionTypeMin: return NSLocalizedString(@"Minimum", @"Minimum");
		case MTAggregateFunctionTypeSum: return NSLocalizedString(@"Sum", @"Sum");
		default: return @"";
	}
	
}

+ (NSString *)newStringDisplayForGroupByType:(MTAggregateGroupByType)groupByType {

	switch (groupByType) {
		case MTAggregateGroupByTypeSection: return NSLocalizedString(@"Section: %d", @"Section: %d");
		case MTAggregateGroupByTypePage: return NSLocalizedString(@"Page", @"Page");
		case MTAggregateGroupByTypeReport: return NSLocalizedString(@"Report", @"Report");
		default: return @"";
	}
}

+ (int32_t)displayGroupNumberForStoredLevel:(int32_t)groupNumber {
	return groupNumber >= 0 ? groupNumber + 1 : groupNumber;
}

- (BOOL)updateAggregateFunctionWithFunctionType:(MTAggregateFunctionType)functionType
									  inputType:(MTAggregateFunctionInputType)inputType
									  groupType:(MTAggregateGroupByType)groupType
							  aggregateObjectID:(int64_t)aggregateObjectID  //RptqQueryField or MTAggregateFunctionInputTypeFormula
									groupNumber:(int32_t)groupNumber
										  error:(NSError * __autoreleasing *)error {
	RptqStoreContext *storeContext = self.storeContext;
	if (storeContext == nil) {
		if (error) *error = MADUpdateAggregateError(MADDocumentElementDefinitionErrorUnsupportedCopy,
			@"The aggregate is not attached to a store context.", nil);
		return NO;
	}
	// Resolve the target entity for the requested input kind and validate it before
	// changing any attribute or relationship.
	RptqQueryField *field = nil;
	RptqDocumentElementFormula *formula = nil;
	switch (inputType) {
		case MTAggregateFunctionInputTypeField: {
			if (aggregateObjectID != 0) {
				RptqObject *object = [storeContext objectForEntity: NSStringFromClass([RptqQueryField class])
														identifier: aggregateObjectID];
				if (![object isKindOfClass: [RptqQueryField class]]) {
					os_log_error(rptq_log, "Query field %lld not found for aggregate %lld", aggregateObjectID, self.identifier);
					if (error) *error = MADUpdateAggregateError(MADDocumentElementDefinitionErrorAggregateReferenceNotFound,
						[NSString stringWithFormat: @"No query field has identifier %lld.", aggregateObjectID], nil);
					return NO;
				}
				field = (RptqQueryField *)object;
			}
			break;
		}
		case MTAggregateFunctionInputTypeFormula: {
			if (aggregateObjectID != 0) {
				RptqObject *object = [storeContext objectForEntity: NSStringFromClass([RptqDocumentElementFormula class])
														identifier: aggregateObjectID];
				if (![object isKindOfClass: [RptqDocumentElementFormula class]]) {
					os_log_error(rptq_log, "Formula %lld not found for aggregate %lld", aggregateObjectID, self.identifier);
					if (error) *error = MADUpdateAggregateError(MADDocumentElementDefinitionErrorAggregateReferenceNotFound,
						[NSString stringWithFormat: @"No formula has identifier %lld.", aggregateObjectID], nil);
					return NO;
				}
				formula = (RptqDocumentElementFormula *)object;
				RptqDocumentElementAggregate *owner = formula.includedInAggregateObject;
				if (owner != nil && owner != self) {
					if (error) *error = MADUpdateAggregateError(MADDocumentElementDefinitionErrorFormulaOwnedByAnotherAggregate,
						[NSString stringWithFormat: @"Formula %lld belongs to another aggregate.", aggregateObjectID], nil);
					return NO;
				}
			}
			break;
		}
		default: {
			if (error) *error = MADUpdateAggregateError(MADDocumentElementDefinitionErrorUnsupportedCopy,
				[NSString stringWithFormat: @"Unsupported aggregate input type %d.", (int)inputType], nil);
			return NO;
		}
	}

	const MTAggregateFunctionType previousFunctionType = self.functionType;
	const MTAggregateGroupByType previousGroupType = self.groupType;
	const int32_t previousGroupNumber = self.groupNumber;
	RptqQueryField *previousField = self.aggregateField;
	RptqDocumentElementFormula *previousFormula = self.aggregateFunction;

	self.functionType = functionType;
	self.groupNumber = groupNumber;
	self.groupType = groupType;
	switch (inputType) {
		case MTAggregateFunctionInputTypeField: {
			self.aggregateField = field;
			self.aggregateFunction = nil;
			break;
		}
		case MTAggregateFunctionInputTypeFormula: {
			self.aggregateField = nil;
			self.aggregateFunction = formula;
			break;
		}
		default:
			break;
	}

	NSError * __autoreleasing saveError = nil;
	if (![storeContext save:&saveError]) {
		// A failed save must not leave the in-memory aggregate claiming values that
		// were never persisted (or that the store rejected).
		self.functionType = previousFunctionType;
		self.groupType = previousGroupType;
		self.groupNumber = previousGroupNumber;
		self.aggregateField = previousField;
		self.aggregateFunction = previousFormula;
		os_log_error(rptq_log, "Error saving managed object: %s", saveError.localizedDescription.UTF8String);
		if (error) *error = MADUpdateAggregateError(MADDocumentElementDefinitionErrorUnsupportedCopy,
			saveError.localizedDescription ?: @"The aggregate could not be saved.", saveError);
		return NO;
	}
	return YES;
}

- (id)debugQuickLookObject {
	NSMutableString *description = [[NSMutableString alloc] init];
	[description appendFormat:@"*********\n"];
	[description appendFormat:@"Identifier:             %lld\n", self.identifier];
	[description appendFormat:@"Function:               %hd\n", self.functionType];
	[description appendFormat:@"Group number:           %d\n", self.groupNumber];
	[description appendFormat:@"Group type:             %hd\n", self.groupType];
	[description appendFormat:@"*********"];
	return description;
}

@end
