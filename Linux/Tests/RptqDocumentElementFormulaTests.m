//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  RptqDocumentElementFormulaTests.m
//  Linux/Tests
//
//  Ported from MAD/MADTests/RptqDocumentElementFormulaTests.m: the formula
//  element's autogen attributes over the portable store, the designer text (the
//  formula source), the log protocol members, and the factory entry point that
//  inserts a new formula at the front of the detail section's first row.  The
//  Xcode suite's in-memory Core Data context is a real SQLite store under a
//  per-test temp directory here.
//
//  The factory is implemented in the +Extras category but declared in no header
//  (the RptqDocumentElementFactory protocol is empty), so the test-only category
//  below is the deliberate bridge.
//

#import "MADTestSupport.h"

#import <MAD/RptqDocumentElementFormula.h>
#import <MAD/RptqDocumentElementFormula+Extras.h>
#import <MAD/RptqDocumentElement+Extras.h>
#import <MAD/RptqDocumentElementAggregate.h>
#import <MAD/RptqDocumentElementAggregate+Extras.h>
#import <MAD/RptqQueryField.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqDocumentSection.h>
#import <MAD/RptqDocumentSectionRows.h>
#import <MAD/MADDocumentObjectType.h>
#import <MAD/MADStore.h>
#import <MAD/RptqStoreContext.h>

@interface RptqDocumentElementFormula (TestFactory)
+ (RptqDocumentElement *)addDocumentObject:(NSDictionary *)documentObjectDefination
								toDocument:(RptqDocument *)document;
@end

#pragma mark - Fixture

static RptqStoreContext *inMemoryContext(void) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
	NSURL *url = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"test.sqlite"]];
	MADStore *store = [MADStore storeWithURL:url];
	NSError *error = nil;
	MAD_PASS([store openWithError:&error], "the store opens");
	RptqStoreContext *context = [RptqStoreContext contextWithStore:store];
	MAD_PASS([context loadAllWithError:&error], "the context loads");
	return context;
}

static RptqDocumentElementFormula *formulaInContext(RptqStoreContext *context) {
	return (RptqDocumentElementFormula *)[context insertObjectForEntity:@"RptqDocumentElementFormula" identifier:0];
}

#pragma mark - Factory

static void testAddDocumentObjectInsertsAtTheFrontOfTheDetailRow(void) {
	RptqStoreContext *context = inMemoryContext();
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqDocumentSectionRows *detailRow = document.hasDetailSection.hasRows[0];

	NSDictionary *definition = @{ MTDocumentObjectDefinationObject: @"SUM(x)" };
	RptqDocumentElementFormula *element = (RptqDocumentElementFormula *)[RptqDocumentElementFormula addDocumentObject:definition
																										  toDocument:document];

	MAD_PASS([element isKindOfClass:[RptqDocumentElementFormula class]], "the factory builds a formula element");
	MAD_PASS_EQUAL(element.source, @"SUM(x)", "the definition's source lands on the element");
	MAD_PASS(element.type == MADPrintPageElementTypeFormula, "the element's type is the formula type");
	MAD_PASS([detailRow.hasObjects indexOfObject:element] == (NSUInteger)0, "the formula is inserted at the front of the row");
	MAD_PASS(element.inSectionRow == detailRow, "the element points back at the detail row");
}

#pragma mark - Attributes

static void testAutogenAttributesRoundTrip(void) {
	RptqStoreContext *context = inMemoryContext();
	RptqDocumentElementFormula *element = formulaInContext(context);

	element.name = @"Margin";
	element.source = @"Price - Cost";
	element.functionScope = 3;
	element.functionType = 7;
	element.inputType = 2;
	element.resultType = 11;

	MAD_PASS_EQUAL(element.name, @"Margin", "the name round-trips");
	MAD_PASS_EQUAL(element.source, @"Price - Cost", "the source round-trips");
	MAD_PASS(element.functionScope == 3, "the function scope round-trips");
	MAD_PASS(element.functionType == 7, "the function type round-trips");
	MAD_PASS(element.inputType == 2, "the input type round-trips");
	MAD_PASS(element.resultType == 11, "the result type round-trips");
}

static void testIncludedInAggregateObjectWiresBothWays(void) {
	RptqStoreContext *context = inMemoryContext();
	RptqDocumentElementFormula *formula = formulaInContext(context);
	RptqDocumentElementAggregate *aggregate = (RptqDocumentElementAggregate *)[context insertObjectForEntity:@"RptqDocumentElementAggregate" identifier:0];

	formula.includedInAggregateObject = aggregate;

	MAD_PASS(formula.includedInAggregateObject == aggregate, "the formula points at its aggregate");
	MAD_PASS(aggregate.aggregateFunction == formula, "the inverse edge points back at the formula");
}

#pragma mark - Designer text

static void testDesignerRepresentationTextIsTheSource(void) {
	RptqStoreContext *context = inMemoryContext();
	RptqDocumentElementFormula *element = formulaInContext(context);

	// Unset source: the designer text is the source, so it is nil here.
	MAD_PASS(element.designerRepresentationText == nil, "an unset source gives no designer text");

	element.source = @"1 + 1";
	MAD_PASS_EQUAL(element.designerRepresentationText, @"1 + 1", "the designer text is the source");
}

#pragma mark - Log protocol

static void testLogMembersUseTheName(void) {
	RptqStoreContext *context = inMemoryContext();
	RptqDocumentElementFormula *element = formulaInContext(context);
	element.name = @"Margin";

	NSString *humanReadable = [element toStringHumanReadable];
	NSString *plain = [element toString];
	NSString *debug = [element toStringDebug];

	MAD_PASS_EQUAL(humanReadable, @"Margin", "the human-readable log line is the name");
	MAD_PASS_EQUAL(plain, @"Margin", "the plain log line is the name");
	MAD_PASS(debug != nil, "the debug log line exists");
}

static void testCopyAggregateWithFormulaCreatesFreshFormulaAndPreservesOriginal(void) {
	RptqStoreContext *context = inMemoryContext();
	RptqDocumentElementAggregate *aggregate = (RptqDocumentElementAggregate *)[context insertObjectForEntity:@"RptqDocumentElementAggregate" identifier:0];
	aggregate.functionType = MTAggregateFunctionTypeSum;
	aggregate.groupType = MTAggregateGroupByTypeReport;
	aggregate.groupNumber = 0;
	RptqDocumentElementFormula *formula = formulaInContext(context);
	formula.name = @"Margin";
	formula.source = @"amount + other_amount";
	formula.functionScope = 3;
	formula.functionType = 7;
	formula.inputType = 2;
	formula.resultType = 11;
	aggregate.aggregateFunction = formula;

	NSError *error = nil;
	MAD_PASS([aggregate canCreateDefinitionCopyWithError:&error], "a formula-linked aggregate is copyable: %s",
			 error ? error.localizedDescription.UTF8String : "no error");
	RptqDocumentElementAggregate *copy = (RptqDocumentElementAggregate *)[aggregate newDefinitionCopyWithError:&error];
	MAD_PASS([copy isKindOfClass:[RptqDocumentElementAggregate class]], "the copy is an aggregate");
	MAD_PASS(copy != aggregate && copy.identifier != aggregate.identifier, "the copy has a fresh identity");
	MAD_PASS(copy.functionType == aggregate.functionType && copy.groupType == aggregate.groupType &&
			 copy.groupNumber == aggregate.groupNumber, "function and scope copy");
	MAD_PASS(copy.aggregateField == nil, "the formula copy has no field binding");
	MAD_PASS(copy.aggregateFunction != nil && copy.aggregateFunction != formula, "the copy has a fresh formula entity");
	MAD_PASS(copy.aggregateFunction.identifier != formula.identifier, "the copied formula has a fresh identity");
	MAD_PASS_EQUAL(copy.aggregateFunction.name, @"Margin", "formula name copies");
	MAD_PASS_EQUAL(copy.aggregateFunction.source, @"amount + other_amount", "formula source copies");
	MAD_PASS(copy.aggregateFunction.functionScope == 3 && copy.aggregateFunction.functionType == 7 &&
			 copy.aggregateFunction.inputType == 2 && copy.aggregateFunction.resultType == 11,
			 "formula metadata copies");
	MAD_PASS(aggregate.aggregateFunction == formula, "the original aggregate keeps its formula");
	MAD_PASS(formula.includedInAggregateObject == aggregate, "the original formula still belongs to the original aggregate");
	MAD_PASS(copy.aggregateFunction.includedInAggregateObject == copy, "the copied formula belongs to the copy");
	MAD_PASS([context save:NULL], "the copied definitions save");
}

static void testCopyRejectsAggregateWithBothFieldAndFormula(void) {
	RptqStoreContext *context = inMemoryContext();
	RptqQueryField *field = (RptqQueryField *)[context insertObjectForEntity:@"RptqQueryField" identifier:5];
	RptqDocumentElementAggregate *aggregate = (RptqDocumentElementAggregate *)[context insertObjectForEntity:@"RptqDocumentElementAggregate" identifier:10];
	RptqDocumentElementFormula *formula = (RptqDocumentElementFormula *)[context insertObjectForEntity:@"RptqDocumentElementFormula" identifier:5];
	aggregate.aggregateField = field;
	aggregate.aggregateFunction = formula;

	NSError *error = nil;
	MAD_PASS(![aggregate canCreateDefinitionCopyWithError:&error], "an aggregate with both inputs is not copyable");
	MAD_PASS_EQUAL(error.domain, MADDocumentElementDefinitionErrorDomain, "the refusal uses the element definition domain");
	MAD_PASS(error.code == MADDocumentElementDefinitionErrorAmbiguousAggregateInput, "the refusal names the ambiguous input");
	NSUInteger before = [context objectsForEntity:@"RptqDocumentElementAggregate"].count;
	error = nil;
	MAD_PASS([aggregate newDefinitionCopyWithError:&error] == nil, "the ambiguous aggregate copy returns nil");
	MAD_PASS([context objectsForEntity:@"RptqDocumentElementAggregate"].count == before,
			 "a refused copy inserts no aggregate");
}

static void testUpdateAggregateResolvesOverlappingFieldAndFormulaIDs(void) {
	RptqStoreContext *context = inMemoryContext();
	RptqQueryField *field = (RptqQueryField *)[context insertObjectForEntity:@"RptqQueryField" identifier:5];
	RptqDocumentElementFormula *formula = (RptqDocumentElementFormula *)[context insertObjectForEntity:@"RptqDocumentElementFormula" identifier:5];
	formula.name = @"Overlap";
	RptqDocumentElementAggregate *aggregate = (RptqDocumentElementAggregate *)[context insertObjectForEntity:@"RptqDocumentElementAggregate" identifier:10];

	NSError *error = nil;
	MAD_PASS([aggregate updateAggregateFunctionWithFunctionType:MTAggregateFunctionTypeSum
													  inputType:MTAggregateFunctionInputTypeField
													  groupType:MTAggregateGroupByTypeReport
											  aggregateObjectID:5
													groupNumber:0
														  error:&error],
			 "field input resolves its query-field entity");
	MAD_PASS(aggregate.aggregateField == field, "the field binding came from RptqQueryField, not the element table");
	MAD_PASS(aggregate.aggregateFunction == nil, "field input clears the formula");

	error = nil;
	MAD_PASS([aggregate updateAggregateFunctionWithFunctionType:MTAggregateFunctionTypeSum
													  inputType:MTAggregateFunctionInputTypeFormula
													  groupType:MTAggregateGroupByTypeReport
											  aggregateObjectID:5
													groupNumber:0
														  error:&error],
			 "formula input resolves its formula entity from the shared element table");
	MAD_PASS(aggregate.aggregateFunction == formula, "the formula binding came from RptqDocumentElementFormula");
	MAD_PASS(aggregate.aggregateField == nil, "formula input clears the field");

	RptqDocumentElementAggregate *other = (RptqDocumentElementAggregate *)[context insertObjectForEntity:@"RptqDocumentElementAggregate" identifier:11];
	other.functionType = MTAggregateFunctionTypeCount;
	other.groupType = MTAggregateGroupByTypePage;
	other.groupNumber = 4;
	error = nil;
	MAD_PASS(![other updateAggregateFunctionWithFunctionType:MTAggregateFunctionTypeSum
													 inputType:MTAggregateFunctionInputTypeFormula
													 groupType:MTAggregateGroupByTypeReport
											 aggregateObjectID:5
												   groupNumber:0
														 error:&error],
			 "another aggregate cannot claim an owned formula");
	MAD_PASS_EQUAL(error.domain, MADDocumentElementDefinitionErrorDomain, "the ownership refusal uses the definition domain");
	MAD_PASS(error.code == MADDocumentElementDefinitionErrorFormulaOwnedByAnotherAggregate, "the refusal names the owner conflict");
	MAD_PASS(other.aggregateFunction == nil && other.aggregateField == nil, "the refused aggregate keeps no input");
	MAD_PASS(other.functionType == MTAggregateFunctionTypeCount && other.groupNumber == 4 &&
			 other.groupType == MTAggregateGroupByTypePage, "the refused aggregate keeps its previous attributes");
	MAD_PASS(formula.includedInAggregateObject == aggregate, "the original formula stays with its original aggregate");
}

static void testUpdateAggregateRollsBackWhenSaveFails(void) {
	RptqStoreContext *context = inMemoryContext();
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
	MAD_PASS(![aggregate updateAggregateFunctionWithFunctionType:MTAggregateFunctionTypeSum
														inputType:MTAggregateFunctionInputTypeFormula
														groupType:MTAggregateGroupByTypeReport
												aggregateObjectID:5
													groupNumber:0
														  error:&error],
			 "a failed save reports failure");
	MAD_PASS(error != nil, "the failed save is reported");
	MAD_PASS(aggregate.functionType == MTAggregateFunctionTypeCount && aggregate.groupType == MTAggregateGroupByTypePage &&
			 aggregate.groupNumber == 7, "the failed save restores the previous attributes");
	MAD_PASS(aggregate.aggregateField == field && aggregate.aggregateFunction == nil,
			 "the failed save restores the previous relationship");
}

MAD_TEST_MAIN("RptqDocumentElementFormulaTests",
	MAD_TEST(testAddDocumentObjectInsertsAtTheFrontOfTheDetailRow),
	MAD_TEST(testAutogenAttributesRoundTrip),
	MAD_TEST(testIncludedInAggregateObjectWiresBothWays),
	MAD_TEST(testDesignerRepresentationTextIsTheSource),
	MAD_TEST(testLogMembersUseTheName),
	MAD_TEST(testCopyAggregateWithFormulaCreatesFreshFormulaAndPreservesOriginal),
	MAD_TEST(testCopyRejectsAggregateWithBothFieldAndFormula),
	MAD_TEST(testUpdateAggregateResolvesOverlappingFieldAndFormulaIDs),
	MAD_TEST(testUpdateAggregateRollsBackWhenSaveFails));
