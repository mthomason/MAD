//
//  RptqDocumentElementFormulaTests.m
//  MADTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Characterization coverage for RptqDocumentElementFormula: the formula element's autogen
//  attributes over the portable store, the designer text (the formula source), the log
//  protocol members, and the factory entry point that inserts a new formula at the front
//  of the detail section's first row.
//
//  The factory is implemented in the +Extras category but declared in no header (the
//  RptqDocumentElementFactory protocol is empty), so the test-only category below is the
//  deliberate bridge.
//

#import <XCTest/XCTest.h>

#import "RptqDocumentElementFormula.h"
#import "RptqDocumentElementFormula+Extras.h"
#import "RptqDocumentElement+Extras.h"
#import "RptqDocumentElementAggregate.h"
#import "RptqDocumentElementAggregate+Extras.h"
#import "RptqQueryField.h"
#import "RptqDocument.h"
#import "RptqDocument+Extras.h"
#import "RptqDocumentSection.h"
#import "RptqDocumentSectionRows.h"
#import "MADDocumentObjectType.h"
#import "MADStore.h"
#import "RptqStoreContext.h"

@interface RptqDocumentElementFormula (TestFactory)
+ (RptqDocumentElement *)addDocumentObject:(NSDictionary *)documentObjectDefination
								toDocument:(RptqDocument *)document;
@end

@interface RptqDocumentElementFormulaTests : XCTestCase
@end

@implementation RptqDocumentElementFormulaTests

#pragma mark - Fixture

- (RptqStoreContext *)inMemoryContext {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
	[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
	NSURL *url = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"test.sqlite"]];
	MADStore *store = [MADStore storeWithURL:url];
	NSError *error = nil;
	XCTAssertTrue([store openWithError:&error], @"open failed: %@", error);
	RptqStoreContext *context = [RptqStoreContext contextWithStore:store];
	XCTAssertTrue([context loadAllWithError:&error], @"load failed: %@", error);
	return context;
}

- (RptqDocumentElementFormula *)formulaInContext:(RptqStoreContext *)context {
	return (RptqDocumentElementFormula *)[context insertObjectForEntity:@"RptqDocumentElementFormula" identifier:0];
}

#pragma mark - Factory

- (void)testAddDocumentObjectInsertsAtTheFrontOfTheDetailRow {
	RptqStoreContext *context = [self inMemoryContext];
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqDocumentSectionRows *detailRow = document.hasDetailSection.hasRows[0];

	NSDictionary *definition = @{ MTDocumentObjectDefinationObject: @"SUM(x)" };
	RptqDocumentElementFormula *element = (RptqDocumentElementFormula *)[RptqDocumentElementFormula addDocumentObject:definition
																										  toDocument:document];

	XCTAssertTrue([element isKindOfClass:[RptqDocumentElementFormula class]]);
	XCTAssertEqualObjects(element.source, @"SUM(x)");
	XCTAssertEqual(element.type, MADPrintPageElementTypeFormula);
	XCTAssertEqual([detailRow.hasObjects indexOfObject:element], (NSUInteger)0);
	XCTAssertEqual(element.inSectionRow, detailRow);
}

#pragma mark - Attributes

- (void)testAutogenAttributesRoundTrip {
	RptqStoreContext *context = [self inMemoryContext];
	RptqDocumentElementFormula *element = [self formulaInContext:context];

	element.name = @"Margin";
	element.source = @"Price - Cost";
	element.functionScope = 3;
	element.functionType = 7;
	element.inputType = 2;
	element.resultType = 11;

	XCTAssertEqualObjects(element.name, @"Margin");
	XCTAssertEqualObjects(element.source, @"Price - Cost");
	XCTAssertEqual(element.functionScope, 3);
	XCTAssertEqual(element.functionType, 7);
	XCTAssertEqual(element.inputType, 2);
	XCTAssertEqual(element.resultType, 11);
}

- (void)testIncludedInAggregateObjectWiresBothWays {
	RptqStoreContext *context = [self inMemoryContext];
	RptqDocumentElementFormula *formula = [self formulaInContext:context];
	RptqDocumentElementAggregate *aggregate = (RptqDocumentElementAggregate *)[context insertObjectForEntity:@"RptqDocumentElementAggregate" identifier:0];

	formula.includedInAggregateObject = aggregate;

	XCTAssertEqual(formula.includedInAggregateObject, aggregate);
	XCTAssertEqual(aggregate.aggregateFunction, formula);
}

#pragma mark - Designer text

- (void)testDesignerRepresentationTextIsTheSource {
	RptqStoreContext *context = [self inMemoryContext];
	RptqDocumentElementFormula *element = [self formulaInContext:context];

	// Unset source: the designer text is the source, so it is nil here.
	XCTAssertNil(element.designerRepresentationText);

	element.source = @"1 + 1";
	XCTAssertEqualObjects(element.designerRepresentationText, @"1 + 1");
}

#pragma mark - Log protocol

- (void)testLogMembersUseTheName {
	RptqStoreContext *context = [self inMemoryContext];
	RptqDocumentElementFormula *element = [self formulaInContext:context];
	element.name = @"Margin";

	NSString *humanReadable = [element toStringHumanReadable];
	NSString *plain = [element toString];
	NSString *debug = [element toStringDebug];

	XCTAssertEqualObjects(humanReadable, @"Margin");
	XCTAssertEqualObjects(plain, @"Margin");
	XCTAssertNotNil(debug);
}

#pragma mark - Definition copy and aggregate input

- (void)testCopyAggregateWithFormulaCreatesFreshFormulaAndPreservesOriginal {
	RptqStoreContext *context = [self inMemoryContext];
	RptqDocumentElementAggregate *aggregate = (RptqDocumentElementAggregate *)[context insertObjectForEntity:@"RptqDocumentElementAggregate" identifier:0];
	aggregate.functionType = MTAggregateFunctionTypeSum;
	aggregate.groupType = MTAggregateGroupByTypeReport;
	aggregate.groupNumber = 0;
	RptqDocumentElementFormula *formula = [self formulaInContext:context];
	formula.name = @"Margin";
	formula.source = @"amount + other_amount";
	formula.functionScope = 3;
	formula.functionType = 7;
	formula.inputType = 2;
	formula.resultType = 11;
	aggregate.aggregateFunction = formula;

	NSError *error = nil;
	XCTAssertTrue([aggregate canCreateDefinitionCopyWithError:&error], @"%@", error);
	RptqDocumentElementAggregate *copy = (RptqDocumentElementAggregate *)[aggregate newDefinitionCopyWithError:&error];
	XCTAssertTrue([copy isKindOfClass:[RptqDocumentElementAggregate class]]);
	XCTAssertNotEqual(copy.identifier, aggregate.identifier);
	XCTAssertEqual(copy.functionType, aggregate.functionType);
	XCTAssertEqual(copy.groupType, aggregate.groupType);
	XCTAssertEqual(copy.groupNumber, aggregate.groupNumber);
	XCTAssertNil(copy.aggregateField);
	XCTAssertNotNil(copy.aggregateFunction);
	XCTAssertNotEqual(copy.aggregateFunction, formula);
	XCTAssertNotEqual(copy.aggregateFunction.identifier, formula.identifier);
	XCTAssertEqualObjects(copy.aggregateFunction.name, @"Margin");
	XCTAssertEqualObjects(copy.aggregateFunction.source, @"amount + other_amount");
	XCTAssertEqual(copy.aggregateFunction.functionScope, 3);
	XCTAssertEqual(copy.aggregateFunction.functionType, 7);
	XCTAssertEqual(copy.aggregateFunction.inputType, 2);
	XCTAssertEqual(copy.aggregateFunction.resultType, 11);
	XCTAssertEqual(aggregate.aggregateFunction, formula);
	XCTAssertEqual(formula.includedInAggregateObject, aggregate);
	XCTAssertEqual(copy.aggregateFunction.includedInAggregateObject, copy);
	XCTAssertTrue([context save:NULL]);
}

- (void)testCopyRejectsAggregateWithBothFieldAndFormula {
	RptqStoreContext *context = [self inMemoryContext];
	RptqQueryField *field = (RptqQueryField *)[context insertObjectForEntity:@"RptqQueryField" identifier:5];
	RptqDocumentElementAggregate *aggregate = (RptqDocumentElementAggregate *)[context insertObjectForEntity:@"RptqDocumentElementAggregate" identifier:10];
	RptqDocumentElementFormula *formula = (RptqDocumentElementFormula *)[context insertObjectForEntity:@"RptqDocumentElementFormula" identifier:5];
	aggregate.aggregateField = field;
	aggregate.aggregateFunction = formula;

	NSError *error = nil;
	XCTAssertFalse([aggregate canCreateDefinitionCopyWithError:&error]);
	XCTAssertEqualObjects(error.domain, MADDocumentElementDefinitionErrorDomain);
	XCTAssertEqual(error.code, MADDocumentElementDefinitionErrorAmbiguousAggregateInput);
	NSUInteger before = [context objectsForEntity:@"RptqDocumentElementAggregate"].count;
	error = nil;
	XCTAssertNil([aggregate newDefinitionCopyWithError:&error]);
	XCTAssertEqual([context objectsForEntity:@"RptqDocumentElementAggregate"].count, before);
}

- (void)testUpdateAggregateResolvesOverlappingFieldAndFormulaIDs {
	RptqStoreContext *context = [self inMemoryContext];
	RptqQueryField *field = (RptqQueryField *)[context insertObjectForEntity:@"RptqQueryField" identifier:5];
	RptqDocumentElementFormula *formula = (RptqDocumentElementFormula *)[context insertObjectForEntity:@"RptqDocumentElementFormula" identifier:5];
	formula.name = @"Overlap";
	RptqDocumentElementAggregate *aggregate = (RptqDocumentElementAggregate *)[context insertObjectForEntity:@"RptqDocumentElementAggregate" identifier:10];

	NSError *error = nil;
	XCTAssertTrue([aggregate updateAggregateFunctionWithFunctionType:MTAggregateFunctionTypeSum
														  inputType:MTAggregateFunctionInputTypeField
														  groupType:MTAggregateGroupByTypeReport
												  aggregateObjectID:5
														groupNumber:0
															  error:&error], @"%@", error);
	XCTAssertEqual(aggregate.aggregateField, field);
	XCTAssertNil(aggregate.aggregateFunction);

	error = nil;
	XCTAssertTrue([aggregate updateAggregateFunctionWithFunctionType:MTAggregateFunctionTypeSum
														  inputType:MTAggregateFunctionInputTypeFormula
														  groupType:MTAggregateGroupByTypeReport
												  aggregateObjectID:5
														groupNumber:0
															  error:&error], @"%@", error);
	XCTAssertEqual(aggregate.aggregateFunction, formula);
	XCTAssertNil(aggregate.aggregateField);

	RptqDocumentElementAggregate *other = (RptqDocumentElementAggregate *)[context insertObjectForEntity:@"RptqDocumentElementAggregate" identifier:11];
	other.functionType = MTAggregateFunctionTypeCount;
	other.groupType = MTAggregateGroupByTypePage;
	other.groupNumber = 4;
	error = nil;
	XCTAssertFalse([other updateAggregateFunctionWithFunctionType:MTAggregateFunctionTypeSum
														 inputType:MTAggregateFunctionInputTypeFormula
														 groupType:MTAggregateGroupByTypeReport
												 aggregateObjectID:5
													   groupNumber:0
															 error:&error]);
	XCTAssertEqualObjects(error.domain, MADDocumentElementDefinitionErrorDomain);
	XCTAssertEqual(error.code, MADDocumentElementDefinitionErrorFormulaOwnedByAnotherAggregate);
	XCTAssertNil(other.aggregateFunction);
	XCTAssertNil(other.aggregateField);
	XCTAssertEqual(other.functionType, MTAggregateFunctionTypeCount);
	XCTAssertEqual(other.groupNumber, 4);
	XCTAssertEqual(other.groupType, MTAggregateGroupByTypePage);
	XCTAssertEqual(formula.includedInAggregateObject, aggregate);
}

- (void)testUpdateAggregateRollsBackWhenSaveFails {
	RptqStoreContext *context = [self inMemoryContext];
	RptqQueryField *field = (RptqQueryField *)[context insertObjectForEntity:@"RptqQueryField" identifier:5];
	RptqDocumentElementFormula *formula = (RptqDocumentElementFormula *)[context insertObjectForEntity:@"RptqDocumentElementFormula" identifier:5];
	formula.name = @"Rollback";
	RptqDocumentElementAggregate *aggregate = (RptqDocumentElementAggregate *)[context insertObjectForEntity:@"RptqDocumentElementAggregate" identifier:10];
	aggregate.functionType = MTAggregateFunctionTypeCount;
	aggregate.groupType = MTAggregateGroupByTypePage;
	aggregate.groupNumber = 7;
	aggregate.aggregateField = field;

	[context.store close];
	NSError *error = nil;
	XCTAssertFalse([aggregate updateAggregateFunctionWithFunctionType:MTAggregateFunctionTypeSum
														   inputType:MTAggregateFunctionInputTypeFormula
														   groupType:MTAggregateGroupByTypeReport
												   aggregateObjectID:5
														groupNumber:0
															  error:&error]);
	XCTAssertNotNil(error);
	XCTAssertEqual(aggregate.functionType, MTAggregateFunctionTypeCount);
	XCTAssertEqual(aggregate.groupType, MTAggregateGroupByTypePage);
	XCTAssertEqual(aggregate.groupNumber, 7);
	XCTAssertEqual(aggregate.aggregateField, field);
	XCTAssertNil(aggregate.aggregateFunction);
}

@end
