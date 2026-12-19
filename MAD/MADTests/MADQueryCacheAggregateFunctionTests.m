//
//  MADQueryCacheAggregateFunctionTests.m
//  MADTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Tier 3 coverage for MADQueryCacheAggregateFunction -- the SQL generator the cache
//  uses to answer SUM/AVG/... requests -- and for the aggregate enum string mappers.
//
//  The generator has two WHERE strategies: a page-scoped aggregate filters by rowid,
//  everything else filters by the predicate bindings.  Both are pinned here, along
//  with the function-name mapping and the binary bindings the parameters produce.
//

#import <XCTest/XCTest.h>

#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADAPI/MADQueryType.h>
#import <MADAPI/MADDatabaseDataBinding.h>

#import "MADQuery+Extras.h"
#import "MADQueryCacheAggregateFunction.h"
#import "MADQueryCacheAggregateFunctionParamaters.h"
#import "MADAggregateFunctionType.h"
#import "MADAggregateFunctionGroupByType.h"
#import "MADAggregateFunctionInputType.h"

@interface MADQueryCacheAggregateFunctionTests : XCTestCase
@end

@implementation MADQueryCacheAggregateFunctionTests

#pragma mark - Fixture

- (NSDictionary *)parametersWithGroupBy:(MTAggregateGroupByType)groupBy
							   function:(MTAggregateFunctionType)function
							  predicates:(NSArray *)predicates
								  rowids:(NSArray *)rowids {
	MADDataColumn *groupColumn = [MADDataColumn newDataColumnWithIdentifier:@"grp"];
	groupColumn.type = MADDataTypeString;

	return @{
		@(MADParametersQueryCacheAggregateTableName): @"main.tbl",
		@(MADParametersQueryCacheAggregateGroupByType): @(groupBy),
		@(MADParametersQueryCacheAggregateAggregateFunctionType): @(function),
		@(MADParametersQueryCacheAggregateFieldKey): @"main.tbl.amount",
		@(MADParametersQueryCacheAggregatePredicates): predicates ?: @[],
		@(MADParametersQueryCacheAggregateFieldDescriptors): @{ @"grp": groupColumn },
		@(MADParametersQueryCacheAggregateRowids): rowids ?: @[],
	};
}

#pragma mark - SQL generation

- (void)testAggregateSqlWithPredicates {
	NSArray *predicates = @[ @{ @"c": @"grp", @"v": @"A" } ];
	NSDictionary *parameters = [self parametersWithGroupBy:MTAggregateGroupByTypeReport
												  function:MTAggregateFunctionTypeSum
												predicates:predicates
													rowids:nil];
	MADQueryCacheAggregateFunction *query = [[MADQueryCacheAggregateFunction alloc] initWithObject:parameters];

	XCTAssertEqualObjects([query getSql:NULL], @"SELECT SUM(main.tbl.amount) FROM main.tbl WHERE grp COLLATE LSASC = ?");
	// One data binding is produced per predicate.
	XCTAssertEqual(query.binaryBindings.count, (NSUInteger)1);
	MADDatabaseDataBinding *binding = query.binaryBindings.firstObject;
	XCTAssertEqualObjects(binding.value, @"A");
	XCTAssertEqual(binding.datatype, MADDataTypeString);
	XCTAssertEqual(binding.fieldIndex, (NSUInteger)0);
}

- (void)testAggregateSqlWithPageGroupingUsesRowIds {
	NSDictionary *parameters = [self parametersWithGroupBy:MTAggregateGroupByTypePage
												  function:MTAggregateFunctionTypeSum
												predicates:nil
													rowids:@[ @1, @2 ]];
	MADQueryCacheAggregateFunction *query = [[MADQueryCacheAggregateFunction alloc] initWithObject:parameters];

	XCTAssertEqualObjects([query getSql:NULL], @"SELECT SUM(main.tbl.amount) FROM main.tbl WHERE rowid = 1 OR rowid = 2");
	XCTAssertEqual(query.binaryBindings.count, (NSUInteger)0);
}

- (void)testAggregateSqlWithPageGroupingAndNoRows {
	NSDictionary *parameters = [self parametersWithGroupBy:MTAggregateGroupByTypePage
												  function:MTAggregateFunctionTypeSum
												predicates:nil
													rowids:@[]];
	MADQueryCacheAggregateFunction *query = [[MADQueryCacheAggregateFunction alloc] initWithObject:parameters];

	// An empty rowid list becomes an always-false filter, not an unfiltered scan.
	XCTAssertEqualObjects([query getSql:NULL], @"SELECT SUM(main.tbl.amount) FROM main.tbl WHERE rowid = -1 ");
}

- (void)testAggregateFunctionNameMapping {
	NSDictionary<NSNumber *, NSString *> *expected = @{
		@(MTAggregateFunctionTypeCount): @"COUNT",
		@(MTAggregateFunctionTypeFirst): @"FIRST",
		@(MTAggregateFunctionTypeLast): @"LAST",
		@(MTAggregateFunctionTypeMax): @"MAX",
		@(MTAggregateFunctionTypeMean): @"AVG",
		@(MTAggregateFunctionTypeMin): @"MIN",
		@(MTAggregateFunctionTypeSum): @"SUM",
	};

	[expected enumerateKeysAndObjectsUsingBlock:^(NSNumber *type, NSString *name, BOOL *stop) {
		NSDictionary *parameters = [self parametersWithGroupBy:MTAggregateGroupByTypePage
													  function:(MTAggregateFunctionType)type.shortValue
													predicates:nil
														rowids:@[ @1 ]];
		MADQueryCacheAggregateFunction *query = [[MADQueryCacheAggregateFunction alloc] initWithObject:parameters];
		NSString *prefix = [[NSString alloc] initWithFormat:@"SELECT %@(", name];
		XCTAssertTrue([[query getSql:NULL] hasPrefix:prefix], @"%@ should map to %@", type, name);
	}];
}

#pragma mark - Invalid function, scope and field type

- (NSDictionary *)parametersWithColumnType:(MADDataType)type
									function:(MTAggregateFunctionType)function
									 groupBy:(MTAggregateGroupByType)groupBy {
	MADDataColumn *column = [MADDataColumn newDataColumnWithIdentifier:@"main.tbl.amount"];
	column.type = type;
	return @{
		@(MADParametersQueryCacheAggregateTableName): @"main.tbl",
		@(MADParametersQueryCacheAggregateGroupByType): @(groupBy),
		@(MADParametersQueryCacheAggregateAggregateFunctionType): @(function),
		@(MADParametersQueryCacheAggregateFieldKey): @"main.tbl.amount",
		@(MADParametersQueryCacheAggregatePredicates): @[],
		@(MADParametersQueryCacheAggregateFieldDescriptors): @{ @"main.tbl.amount": column },
		@(MADParametersQueryCacheAggregateRowids): @[ @1 ],
	};
}

- (void)testUnknownAndUnsetAggregateFunctionsAreRefused {
	MTAggregateFunctionType invalid[] = {
		MTAggregateFunctionTypeUnknown,
		MTAggregateFunctionTypeNotSet,
		(MTAggregateFunctionType)1,
		(MTAggregateFunctionType)99,
	};
	for (size_t i = 0; i < sizeof(invalid) / sizeof(invalid[0]); i++) {
		NSDictionary *parameters = [self parametersWithGroupBy:MTAggregateGroupByTypePage
													  function:invalid[i] predicates:nil rowids:@[ @1 ]];
		MADQueryCacheAggregateFunction *query = [[MADQueryCacheAggregateFunction alloc] initWithObject:parameters];
		NSError *error = nil;
		NSString *sql = [query getSql:&error];
		XCTAssertNil(sql, @"unsupported function %d must not become SQL", (int)invalid[i]);
		XCTAssertNotNil(error);
		XCTAssertEqualObjects(error.domain, NSStringFromClass([MADQueryCacheAggregateFunction class]));
	}
}

- (void)testUnsupportedAggregateScopeIsRefused {
	NSDictionary *parameters = [self parametersWithGroupBy:MTAggregateGroupByUnknown
												  function:MTAggregateFunctionTypeSum
												predicates:nil rowids:nil];
	MADQueryCacheAggregateFunction *query = [[MADQueryCacheAggregateFunction alloc] initWithObject:parameters];
	NSError *error = nil;
	XCTAssertNil([query getSql:&error], @"an unknown scope must not become an unfiltered report aggregate");
	XCTAssertNotNil(error);
}

- (void)testArithmeticAggregatesRequireNumericField {
	MADDataType unsupported[] = { MADDataTypeString, MADDataTypeBlob, MADDataTypeDate, MADDataTypeUnknown };
	for (size_t i = 0; i < sizeof(unsupported) / sizeof(unsupported[0]); i++) {
		for (int f = 0; f < 2; f++) {
			MTAggregateFunctionType function = f == 0 ? MTAggregateFunctionTypeSum : MTAggregateFunctionTypeMean;
			NSDictionary *parameters = [self parametersWithColumnType:unsupported[i]
															 function:function
															  groupBy:MTAggregateGroupByTypePage];
			MADQueryCacheAggregateFunction *query = [[MADQueryCacheAggregateFunction alloc] initWithObject:parameters];
			NSError *error = nil;
			XCTAssertNil([query getSql:&error], @"%d over %@ must be refused", (int)function, NSStringFromMADDataType(unsupported[i]));
			XCTAssertNotNil(error);
		}
		NSDictionary *countParameters = [self parametersWithColumnType:unsupported[i]
															  function:MTAggregateFunctionTypeCount
															   groupBy:MTAggregateGroupByTypePage];
		MADQueryCacheAggregateFunction *countQuery = [[MADQueryCacheAggregateFunction alloc] initWithObject:countParameters];
		XCTAssertNotNil([countQuery getSql:NULL], @"COUNT supports %@", NSStringFromMADDataType(unsupported[i]));
	}
	MADDataType supported[] = { MADDataTypeInteger, MADDataTypeDouble, MADDataTypeDecimal };
	for (size_t i = 0; i < sizeof(supported) / sizeof(supported[0]); i++) {
		NSDictionary *parameters = [self parametersWithColumnType:supported[i]
														 function:MTAggregateFunctionTypeSum
														  groupBy:MTAggregateGroupByTypePage];
		MADQueryCacheAggregateFunction *query = [[MADQueryCacheAggregateFunction alloc] initWithObject:parameters];
		XCTAssertNotNil([query getSql:NULL], @"SUM supports %@", NSStringFromMADDataType(supported[i]));
	}
}

- (void)testTextMinMaxUseReportCollation {
	NSDictionary *minParameters = [self parametersWithColumnType:MADDataTypeString
														function:MTAggregateFunctionTypeMin
														 groupBy:MTAggregateGroupByTypePage];
	MADQueryCacheAggregateFunction *minQuery = [[MADQueryCacheAggregateFunction alloc] initWithObject:minParameters];
	XCTAssertEqualObjects([minQuery getSql:NULL],
		@"SELECT MIN(main.tbl.amount COLLATE LSASC) FROM main.tbl WHERE rowid = 1");
	NSDictionary *maxParameters = [self parametersWithColumnType:MADDataTypeString
														function:MTAggregateFunctionTypeMax
														 groupBy:MTAggregateGroupByTypePage];
	MADQueryCacheAggregateFunction *maxQuery = [[MADQueryCacheAggregateFunction alloc] initWithObject:maxParameters];
	XCTAssertEqualObjects([maxQuery getSql:NULL],
		@"SELECT MAX(main.tbl.amount COLLATE LSASC) FROM main.tbl WHERE rowid = 1");
	NSDictionary *numericParameters = [self parametersWithColumnType:MADDataTypeInteger
															function:MTAggregateFunctionTypeMin
															 groupBy:MTAggregateGroupByTypePage];
	MADQueryCacheAggregateFunction *numericQuery = [[MADQueryCacheAggregateFunction alloc] initWithObject:numericParameters];
	XCTAssertEqualObjects([numericQuery getSql:NULL],
		@"SELECT MIN(main.tbl.amount) FROM main.tbl WHERE rowid = 1");
}

- (void)testAggregateQueryType {
	NSDictionary *parameters = [self parametersWithGroupBy:MTAggregateGroupByTypePage
												  function:MTAggregateFunctionTypeSum
												predicates:nil
													rowids:@[ @1 ]];
	MADQueryCacheAggregateFunction *query = [[MADQueryCacheAggregateFunction alloc] initWithObject:parameters];

	XCTAssertEqual(query.type, MADQueryTypeCacheAggregateFunction);
	XCTAssertTrue(query.returnsResults);
}

- (void)testExactDecimalColumnsUseExactAggregateFunctions {
	MADDataColumn *amount = [MADDataColumn newDataColumnWithIdentifier:@"main.tbl.amount"];
	amount.type = MADDataTypeDecimal;
	NSDictionary<NSNumber *, NSString *> *functions = @{
		@(MTAggregateFunctionTypeSum): @"mad_decimal_sum",
		@(MTAggregateFunctionTypeMean): @"mad_decimal_avg",
		@(MTAggregateFunctionTypeMin): @"mad_decimal_min",
		@(MTAggregateFunctionTypeMax): @"mad_decimal_max",
		@(MTAggregateFunctionTypeCount): @"COUNT",
	};
	[functions enumerateKeysAndObjectsUsingBlock:^(NSNumber *type, NSString *functionName, BOOL *stop) {
		NSDictionary *parameters = @{
			@(MADParametersQueryCacheAggregateTableName): @"main.tbl",
			@(MADParametersQueryCacheAggregateGroupByType): @(MTAggregateGroupByTypePage),
			@(MADParametersQueryCacheAggregateAggregateFunctionType): type,
			@(MADParametersQueryCacheAggregateFieldKey): @"main.tbl.amount",
			@(MADParametersQueryCacheAggregatePredicates): @[],
			@(MADParametersQueryCacheAggregateFieldDescriptors): @{@"main.tbl.amount": amount},
			@(MADParametersQueryCacheAggregateRowids): @[@1],
		};
		MADQueryCacheAggregateFunction *query = [[MADQueryCacheAggregateFunction alloc] initWithObject:parameters];
		NSString *expected = [NSString stringWithFormat:@"SELECT %@(main.tbl.amount) FROM main.tbl WHERE rowid = 1", functionName];
		XCTAssertEqualObjects([query getSql:NULL], expected);
		XCTAssertEqual(query.resultDataType, MADDataTypeDecimal);
	}];
}

#pragma mark - Enum string mappers

- (void)testNSStringFromMADAggregateFunctionType {
	XCTAssertEqualObjects(NSStringFromMADAggregateFunctionType(MTAggregateFunctionTypeUnknown), @"MTAggregateFunctionTypeUnknown");
	XCTAssertEqualObjects(NSStringFromMADAggregateFunctionType(MTAggregateFunctionTypeSum), @"MTAggregateFunctionTypeSum");
	XCTAssertEqualObjects(NSStringFromMADAggregateFunctionType(MTAggregateFunctionTypeMean), @"MTAggregateFunctionTypeMean");
	XCTAssertEqualObjects(NSStringFromMADAggregateFunctionType(MTAggregateFunctionTypeFirst), @"MTAggregateFunctionTypeFirst");
	XCTAssertEqualObjects(NSStringFromMADAggregateFunctionType(MTAggregateFunctionTypeLast), @"MTAggregateFunctionTypeLast");
	XCTAssertEqualObjects(NSStringFromMADAggregateFunctionType(MTAggregateFunctionTypeCount), @"MTAggregateFunctionTypeCount");
	XCTAssertEqualObjects(NSStringFromMADAggregateFunctionType(MTAggregateFunctionTypeMin), @"MTAggregateFunctionTypeMin");
	XCTAssertEqualObjects(NSStringFromMADAggregateFunctionType(MTAggregateFunctionTypeMax), @"MTAggregateFunctionTypeMax");
	XCTAssertEqualObjects(NSStringFromMADAggregateFunctionType(MTAggregateFunctionTypeNotSet), @"MTAggregateFunctionTypeNotSet");
	// The enum skips values; an unhandled one resolves to Unknown.
	XCTAssertEqualObjects(NSStringFromMADAggregateFunctionType((MTAggregateFunctionType)1), @"MTAggregateFunctionTypeUnknown");
}

- (void)testNSStringFromMADAggregateGroupByType {
	XCTAssertEqualObjects(NSStringFromMADAggregateGroupByType(MTAggregateGroupByUnknown), @"MTAggregateGroupByUnknown");
	XCTAssertEqualObjects(NSStringFromMADAggregateGroupByType(MTAggregateGroupByTypePage), @"MTAggregateGroupByTypePage");
	XCTAssertEqualObjects(NSStringFromMADAggregateGroupByType(MTAggregateGroupByTypeReport), @"MTAggregateGroupByTypeReport");
	XCTAssertEqualObjects(NSStringFromMADAggregateGroupByType(MTAggregateGroupByTypeSection), @"MTAggregateGroupByTypeSection");
}

- (void)testNSStringFromMADParametersQueryCacheAggregate {
	XCTAssertEqualObjects(NSStringFromMADParametersQueryCacheAggregate(MADParametersQueryCacheAggregateUnknown), @"MADParametersQueryCacheAggregateUnknown");
	XCTAssertEqualObjects(NSStringFromMADParametersQueryCacheAggregate(MADParametersQueryCacheAggregateTableName), @"MADParametersQueryCacheAggregateTableName");
	XCTAssertEqualObjects(NSStringFromMADParametersQueryCacheAggregate(MADParametersQueryCacheAggregateGroupByType), @"MADParametersQueryCacheAggregateGroupByType");
	XCTAssertEqualObjects(NSStringFromMADParametersQueryCacheAggregate(MADParametersQueryCacheAggregateRowids), @"MADParametersQueryCacheAggregateRowids");
	XCTAssertEqualObjects(NSStringFromMADParametersQueryCacheAggregate(MADParametersQueryCacheAggregateAggregateFunctionType), @"MADParametersQueryCacheAggregateAggregateFunctionType");
	XCTAssertEqualObjects(NSStringFromMADParametersQueryCacheAggregate(MADParametersQueryCacheAggregateFieldKey), @"MADParametersQueryCacheAggregateFieldKey");
	XCTAssertEqualObjects(NSStringFromMADParametersQueryCacheAggregate(MADParametersQueryCacheAggregatePredicates), @"MADParametersQueryCacheAggregatePredicates");
	XCTAssertEqualObjects(NSStringFromMADParametersQueryCacheAggregate(MADParametersQueryCacheAggregateFieldDescriptors), @"MADParametersQueryCacheAggregateFieldDescriptors");
}

- (void)testAggregateFunctionInputTypeRawValues {
	XCTAssertEqual((int)MTAggregateFunctionInputTypeField, 0);
	XCTAssertEqual((int)MTAggregateFunctionInputTypeFormula, 1);
}

@end
