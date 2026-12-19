//
//  MADQueryCacheAggregateFunction.m
//  MAD
//
//  Created by Michael Thomason on 6/1/14.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADQueryCacheAggregateFunction.h"
#import <MADFoundation/madlog.h>
#import <MADFoundation/MADDataColumn.h>

#import <MADAPI/MADQueryType.h>
#import <MAD/RptqDocumentElementAggregate+Extras.h>
#import <MAD/MADQueryCacheAggregateFunctionParamaters.h>
#import <MADSqlite3/MADQuery+Sqlite3.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>

#import <Foundation/NSException.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSError.h>

static inline NSString *NSStringForAggregateFunctionType(MTAggregateFunctionType);
static inline NSString *NSStringForAggregateFunctionType(MTAggregateFunctionType functionType) {
	switch (functionType) {
		case MTAggregateFunctionTypeCount:
			return @"COUNT";
		case MTAggregateFunctionTypeFirst:
			return @"FIRST";
		case MTAggregateFunctionTypeLast:
			return @"LAST";
		case MTAggregateFunctionTypeMax:
			return @"MAX";
		case MTAggregateFunctionTypeMean:
			return @"AVG";
		case MTAggregateFunctionTypeMin:
			return @"MIN";
		case MTAggregateFunctionTypeSum:
			return @"SUM";
		default:
			return nil;
	}
}

static BOOL MADAggregateFunctionSupportsArithmetic(MADDataType type) {
	switch (type) {
		case MADDataTypeBit:
		case MADDataTypeInteger:
		case MADDataTypeShort:
		case MADDataTypeLong:
		case MADDataTypeLongLong:
		case MADDataTypeInt24:
		case MADDataTypeFloat:
		case MADDataTypeDouble:
		case MADDataTypeNumber:
		case MADDataTypeDecimal:
		case MADDataTypeEnum:
			return YES;
		default:
			return NO;
	}
}

static NSString *MADAggregateFunctionDisplayNameForError(MTAggregateFunctionType functionType) {
	switch (functionType) {
		case MTAggregateFunctionTypeSum: return @"SUM";
		case MTAggregateFunctionTypeMean: return @"AVG";
		case MTAggregateFunctionTypeFirst: return @"FIRST";
		case MTAggregateFunctionTypeLast: return @"LAST";
		case MTAggregateFunctionTypeCount: return @"COUNT";
		case MTAggregateFunctionTypeMin: return @"MIN";
		case MTAggregateFunctionTypeMax: return @"MAX";
		default: return @"aggregate";
	}
}

static NSError *MADAggregateFunctionError(NSString *description, NSString *reason) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = description;
	if (reason.length > 0) info[NSLocalizedFailureReasonErrorKey] = reason;
	return [NSError errorWithDomain:NSStringFromClass([MADQueryCacheAggregateFunction class])
							   code:0 userInfo:info];
}


@interface MADQueryCacheAggregateFunction ()

	@property (nonatomic, strong) NSString *tableName;
	@property (nonatomic, strong) NSString *columnKey;
	@property (nonatomic, strong) NSArray *predicateParamters;
	@property (nonatomic, strong) NSArray *rowids;
	@property (nonatomic, assign) MTAggregateGroupByType groupByType;
	@property (nonatomic, assign) MTAggregateFunctionType functionType;

@end

@implementation MADQueryCacheAggregateFunction

@synthesize binaryBindings = _binaryBindings;
@synthesize columns = _columns;

- (instancetype)initWithObject:(id)object {

	if (self = [super initWithObject:object]) {
		NSMutableArray *binaryBindings = [[NSMutableArray alloc] init];
		self.binaryBindings = binaryBindings;
		
		NSAssert([object isKindOfClass:[NSDictionary class]], @"%@ expects NSDictionary.", NSStringFromClass([self class]));

		NSDictionary *obj = object;

		NSNumber *keyRowIds = [[NSNumber alloc] initWithShort: MADParametersQueryCacheAggregateRowids];
		self.rowids = [[obj objectForKey:keyRowIds] copy];
		
		NSNumber *keyFieldDescriptors = [[NSNumber alloc] initWithShort: MADParametersQueryCacheAggregateFieldDescriptors];
		self.columns = [[obj objectForKey:keyFieldDescriptors] copy];

		NSNumber *keyTableName = [[NSNumber alloc] initWithShort: MADParametersQueryCacheAggregateTableName];
		self.tableName = [[obj objectForKey:keyTableName] copy];

		NSNumber *keyGroupByType = [[NSNumber alloc] initWithShort: MADParametersQueryCacheAggregateGroupByType];
		NSNumber *groupByType = [[obj objectForKey:keyGroupByType] copy];
		self.groupByType = groupByType.shortValue;
		
		NSNumber *keyAggregateFunctionType = [[NSNumber alloc] initWithShort: MADParametersQueryCacheAggregateAggregateFunctionType];
		NSNumber *functionType = [[obj objectForKey:keyAggregateFunctionType] copy];
		self.functionType = functionType.shortValue;
		
		NSNumber *keyParametersFieldKey = [[NSNumber alloc] initWithShort: MADParametersQueryCacheAggregateFieldKey];
		NSString *columnKey = [[obj objectForKey: keyParametersFieldKey] copy];
		self.columnKey = columnKey;
		
		NSArray *predicateParamters = [[obj objectForKey:@(MADParametersQueryCacheAggregatePredicates)] copy];
		self.predicateParamters = predicateParamters;
	}
	return self;
}

- (MADDataType)resultDataType {
	MADDataColumn *column = self.columns[self.columnKey];
	return column != nil ? column.type : MADDataTypeUnknown;
}

- (NSString *)getSql:(NSError * __autoreleasing *)error {
	MADDataColumn *column = self.columns[self.columnKey];
	NSString *functionName = NSStringForAggregateFunctionType(self.functionType);
	if (functionName == nil) {
		if (error != NULL) {
			*error = MADAggregateFunctionError(
				NSLocalizedString(@"The aggregate function is not supported.", @"Error when an aggregate element names an unknown function."),
				[NSString stringWithFormat: NSLocalizedString(@"The aggregate function type %d is not one of SUM, AVG, COUNT, MIN, MAX, FIRST or LAST.", @"Failure reason naming an unsupported aggregate function type."),
				 (int)self.functionType]);
		}
		return nil;
	}
	if (self.groupByType != MTAggregateGroupByTypeReport &&
		self.groupByType != MTAggregateGroupByTypePage &&
		self.groupByType != MTAggregateGroupByTypeSection) {
		if (error != NULL) {
			*error = MADAggregateFunctionError(
				NSLocalizedString(@"The aggregate scope is not supported.", @"Error when an aggregate element names an unknown scope."),
				[NSString stringWithFormat: NSLocalizedString(@"The aggregate group-by type %d is not report, page or group.", @"Failure reason naming an unsupported aggregate scope."),
				 (int)self.groupByType]);
		}
		return nil;
	}
	BOOL arithmetic = self.functionType == MTAggregateFunctionTypeSum ||
					  self.functionType == MTAggregateFunctionTypeMean;
	if (column != nil && arithmetic && !MADAggregateFunctionSupportsArithmetic(column.type)) {
		if (error != NULL) {
			*error = MADAggregateFunctionError(
				[NSString stringWithFormat: NSLocalizedString(@"The aggregate %@ requires a numeric field.", @"Error when SUM or AVG is used on a non-numeric field; %@ is the function name."),
				 MADAggregateFunctionDisplayNameForError(self.functionType)],
				[NSString stringWithFormat: NSLocalizedString(@"The field '%1$@' has type %2$@; %3$@ supports only numeric fields.", @"Failure reason when an aggregate function is applied to an incompatible field type; %1$@ is the field key, %2$@ the type, %3$@ the function."),
				 self.columnKey ?: @"", NSStringFromMADDataType(column.type),
				 MADAggregateFunctionDisplayNameForError(self.functionType)]);
		}
		return nil;
	}
	BOOL exactDecimal = column != nil && column.type == MADDataTypeDecimal;
	if (exactDecimal) {
		switch (self.functionType) {
			case MTAggregateFunctionTypeSum:
				functionName = @"mad_decimal_sum";
				break;
			case MTAggregateFunctionTypeMean:
				functionName = @"mad_decimal_avg";
				break;
			case MTAggregateFunctionTypeMin:
				functionName = @"mad_decimal_min";
				break;
			case MTAggregateFunctionTypeMax:
				functionName = @"mad_decimal_max";
				break;
			default:
				break;
		}
	}
	NSString *columnExpression = self.columnKey;
	if (column != nil && !exactDecimal &&
		(self.functionType == MTAggregateFunctionTypeMin || self.functionType == MTAggregateFunctionTypeMax)) {
		NSString *collation = [MADDatabaseSqlite3 collationForColumnType:column.type];
		if (collation.length > 0) {
			columnExpression = [NSString stringWithFormat:@"%@ %@", self.columnKey, collation];
		}
	}
	NSMutableString *sql = [[NSMutableString alloc] initWithString:@"SELECT "];
	[sql appendString:functionName];
	[sql appendString:@"("];
	[sql appendString:columnExpression];
	[sql appendString:@")"];
	[sql appendString:@" FROM "];
	[sql appendString:self.tableName];
	
	NSString *whereClause = (self.groupByType == MTAggregateGroupByTypePage) ?
		[self whereClauseWithRowIds:self.rowids] :
		[self whereClauseWithParameters:self.predicateParamters];
	if (whereClause != nil) {
		[sql appendString:whereClause];
	} else {
		if (error != nil) {
			*error = MADAggregateFunctionError(
				NSLocalizedString(@"No where clause.", @"Error when an aggregate query has no WHERE clause."), nil);
		}
		return nil;
	}
	return sql;
}

- (NSString *)description {
	return [NSString stringWithFormat:@"<%@: %p>, %@, %@, %@, %@, %@, %@",
			NSStringFromClass([self class]),
			self,
			self.rowids,
			self.columns,
			self.tableName,
			@(self.groupByType),
			@(self.functionType),
			self.columnKey];
}

- (NSString *)debugDescription {
	NSString *sql = [[self getSql:nil] stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
	return [NSString stringWithFormat:@"<%@: %p>, %@, %@, %@, %@, %@, %@, %@",
			NSStringFromClass([self class]),
			self,
			self.rowids,
			self.columns,
			self.tableName,
			@(self.groupByType),
			@(self.functionType),
			self.columnKey,
			sql];
}

- (MADQueryType)type { return MADQueryTypeCacheAggregateFunction; }

@end
