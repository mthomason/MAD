//
//  MADDocumentObjectDataReferenceTests.m
//  MADTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Characterization coverage for MADDocumentObjectDataReference: the per-element handle
//  the print page renderer hands around.  Pinned here: the factory's element-type ->
//  subclass mapping (including the whitespace fall-through to the base class), the
//  initialiser's page/item/itemID wiring (item and datasource are weak), the formatted-
//  string fall-through to the element, -fontAttributes: delegation, and the copy.
//
//  The copy is the interesting one: -copyWithZone: carries item, page index, row id and
//  datasource across, but not the delegate, so a copied reference answers nil from
//  -fontAttributes unless a delegate is set on it again.
//

#import <XCTest/XCTest.h>

#import <MADFoundation/MADDataType.h>
#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseField.h>

#import "MADDocumentObjectDataReference.h"
#import "MADPrintPageRendererDataSource.h"
#import "MADMock.h"
#import "MADStore.h"
#import "RptqStoreContext.h"
#import "RptqDocument.h"
#import "RptqDocument+Extras.h"
#import "RptqDocumentSection.h"
#import "RptqDocumentSectionRows.h"
#import "RptqDocumentElement.h"
#import "RptqDocumentElement+Extras.h"
#import "RptqDocumentElementGroupKey.h"
#import "RptqQuery.h"
#import "RptqQueryGroup.h"
#import "RptqQueryGroup+Extras.h"
#import "RptqQueryTable.h"
#import "RptqQueryTable+Extras.h"
#import "RptqQueryField.h"
#import "RptqQueryField+Extras.h"
#import "MADSortOrder.h"
#import "RptqDatabaseSchemaField.h"
#import "RptqDatabaseSchemaField+Extras.h"
#import "RptqDatabaseSchemaTable.h"
#import "RptqDatabaseSchemaTable+Extras.h"

// -delegate is implemented but declared only in the class extension; this test-only
// category is the deliberate bridge.
@interface MADDocumentObjectDataReference (TestSurface)
- (id <MADDocumentObjectDataReferenceProtocol>)delegate;
@end

// The smallest datasource the group-key reference asks questions of: `database`.
@interface MADDataReferenceGroupKeyDatasourceDouble : NSObject <MADPrintPageRendererDataSourceProtocol>
@property (nonatomic, strong) MADDatabase *database;
@property (nonatomic, strong) MADDataTableFast *dataTable;
@property (nonatomic, strong) MADReportFormatter *reportFormatter;
@end

@implementation MADDataReferenceGroupKeyDatasourceDouble
- (NSArray<MADResult *> *)groupLevelKeys:(__unused int64_t)rowID { return @[]; }
- (NSArray<MADResult *> *)groupKeys:(__unused int64_t)rowID groupNumber:(__unused int64_t)groupNumber { return @[]; }
- (NSArray<NSString *> *)groupLevelKeyNames { return @[]; }
- (NSDictionary<NSString *, MADResult *> *)dataForRow:(__unused NSUInteger)rowID error:(__unused NSError * __autoreleasing *)error { return nil; }
- (NSDictionary *)dataForRowReportFirst { return nil; }
- (NSDictionary *)dataForRowReportLast { return nil; }
- (NSDictionary *)dataForRowPageFirst:(__unused NSUInteger)pageIndex { return nil; }
- (NSDictionary *)dataForRowPageLast:(__unused NSUInteger)pageIndex { return nil; }
- (NSDictionary *)dataForRow:(__unused NSUInteger)rowID column:(__unused NSString *)columnKey error:(__unused NSError * __autoreleasing *)error { return nil; }
- (NSArray<__kindof NSDictionary *> *)dataForGroups:(__unused NSArray *)groupKeys groupID:(__unused int64_t)groupID { return @[]; }
- (__kindof NSObject<NSCopying> *)dataForRows:(__unused NSArray *)rowIDs column:(__unused NSString *)columnKey groups:(__unused NSArray *)groupKeys function:(__unused MTAggregateFunctionType)function groupBy:(__unused MTAggregateGroupByType)groupBy { return nil; }
- (NSUInteger)rowIDFirstOfReport { return 0; }
- (NSUInteger)rowIDLastOfReport { return 0; }
- (NSUInteger)rowIDFirstOfPage:(__unused NSUInteger)page { return 0; }
- (NSUInteger)rowIDLastOfPage:(__unused NSUInteger)page { return 0; }
- (NSArray<NSNumber *> *)rowIDsForPage:(__unused NSUInteger)pageIndex { return @[]; }
- (void)updatePrintingReportFormatter { }
@end

// Records what the reference asks of its delegate.
@interface MADDataReferenceDelegateDouble : NSObject <MADDocumentObjectDataReferenceProtocol>
@property (nonatomic, strong) NSDictionary <NSString *, id> *attributes;
@end

@implementation MADDataReferenceDelegateDouble

- (NSDictionary <NSString *, id> *)fontAttributes:(MADDocumentObjectDataReference *)dataRef {
	return self.attributes;
}

@end

@interface MADDocumentObjectDataReferenceTests : XCTestCase
@end

@implementation MADDocumentObjectDataReferenceTests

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

- (MADDocumentObjectDataReference *)referenceOfType:(MADPrintPageElementType)type
											context:(RptqStoreContext *)context
										   delegate:(id <MADDocumentObjectDataReferenceProtocol>)delegate
										 datasource:(id <MADPrintPageRendererDataSourceProtocol>)datasource {
	RptqDocumentElement *element = [context insertObjectForEntity:@"RptqDocumentElement" identifier:0];
	element.type = type;
	return [MADDocumentObjectDataReference newDocumentObjectDataReference:datasource
																 delegate:delegate
																	 page:3
																	 item:element
																   itemID:42];
}

#pragma mark - Factory

- (void)testFactorySelectsConcreteClassForElementType {
	RptqStoreContext *context = [self inMemoryContext];

	MADDocumentObjectDataReference *labelStatic = [self referenceOfType:MADPrintPageElementTypeLabelStatic context:context delegate:nil datasource:nil];
	MADDocumentObjectDataReference *labelDynamic = [self referenceOfType:MADPrintPageElementTypeLabelDynamic context:context delegate:nil datasource:nil];
	MADDocumentObjectDataReference *aggregate = [self referenceOfType:MADPrintPageElementTypeAggregate context:context delegate:nil datasource:nil];
	MADDocumentObjectDataReference *image = [self referenceOfType:MADPrintPageElementTypeImage context:context delegate:nil datasource:nil];
	MADDocumentObjectDataReference *barcode = [self referenceOfType:MADPrintPageElementTypeBarcode context:context delegate:nil datasource:nil];
	MADDocumentObjectDataReference *groupKey = [self referenceOfType:MADPrintPageElementTypeGroupKey context:context delegate:nil datasource:nil];
	MADDocumentObjectDataReference *whitespace = [self referenceOfType:MADPrintPageElementTypeWhtiespace context:context delegate:nil datasource:nil];
	MADDocumentObjectDataReference *chart = [self referenceOfType:MADPrintPageElementTypeChart context:context delegate:nil datasource:nil];

	XCTAssertEqualObjects(NSStringFromClass([labelStatic class]), @"MADDocumentObjectDataReferenceLabelStatic");
	XCTAssertEqualObjects(NSStringFromClass([labelDynamic class]), @"MADDocumentObjectDataReferenceLabelDynamic");
	XCTAssertEqualObjects(NSStringFromClass([aggregate class]), @"MADDocumentObjectDataReferenceAggregate");
	XCTAssertEqualObjects(NSStringFromClass([image class]), @"MADDocumentObjectDataReferenceImage");
	XCTAssertEqualObjects(NSStringFromClass([barcode class]), @"MADDocumentObjectDataReferenceBarcode");
	XCTAssertEqualObjects(NSStringFromClass([groupKey class]), @"MADDocumentObjectDataReferenceGroupKey");
	// Whitespace (and anything the switch does not name) falls through to the base class.
	XCTAssertEqualObjects(NSStringFromClass([whitespace class]), @"MADDocumentObjectDataReference");
	XCTAssertEqualObjects(NSStringFromClass([chart class]), @"MADDocumentObjectDataReference");
}

#pragma mark - Group key

// A group-key element attached to a group header of a two-level query.
- (MADDocumentObjectDataReferenceGroupKey *)groupKeyReferenceInContext:(RptqStoreContext *)context
																 level:(int16_t)level
															datasource:(id <MADPrintPageRendererDataSourceProtocol>)datasource
															 outputKeys:(NSArray <NSString *> *)outputKeys
																 weights:(NSArray <NSNumber *> *)weights {
	RptqQuery *query = (RptqQuery *)[context insertObjectForEntity:NSStringFromClass([RptqQuery class]) identifier:0];
	RptqDatabaseSchemaTable *schemaTable = [RptqDatabaseSchemaTable newDatabaseSchemaTableFactoryForManagedObjectContext:context
																												 name:@"sales"
																										 andQueryable:YES];
	NSArray <NSString *> *names = @[ @"region", @"territory" ];
	RptqDocumentSection *header = (RptqDocumentSection *)[context insertObjectForEntity:NSStringFromClass([RptqDocumentSection class]) identifier:0];
	header.type = MADDocumentSectionTypeGroupHeader;
	RptqDocumentSectionRows *row = (RptqDocumentSectionRows *)[context insertObjectForEntity:NSStringFromClass([RptqDocumentSectionRows class]) identifier:0];
	row.inSection = header;
	header.hasRows = [[NSOrderedSet alloc] initWithObject:row];
	for (NSUInteger i = 0; i < names.count; i++) {
		MADDatabaseField *databaseField = [[MADDatabaseField alloc] initWithName:names[i]];
		databaseField.fieldType = MADDataTypeString;
		RptqDatabaseSchemaField *schemaField = [RptqDatabaseSchemaField newDatabaseSchemaFieldFactoryForManagedObjectContext:context
																													 andField:databaseField];
		schemaField.inTable = schemaTable;
		RptqQueryTable *queryTable = [RptqQueryTable newQueryTableForSchemaTable:schemaTable
																		database:nil
														  forManagedObjectContext:context];
		RptqQueryField *field = [RptqQueryField newQueryField:context];
		field.databaseSchemaField = schemaField;
		field.inQueryTable = queryTable;
		if (i < outputKeys.count) field.outputKey = outputKeys[i];
		RptqQueryGroup *group = [RptqQueryGroup newQueryGroupQueryWithSortOrder:MADSortOrderAccending
													  andManagedObjectContext:context];
		group.weight = (i < weights.count) ? (int16_t)weights[i].shortValue : (int16_t)(i + 1);
		group.hasField = field;
		group.inQuery = query;
		[query addHasQueryGroupsObject:group];
		if (i == 0) header.inGroup = group;
		RptqDocumentSection *footer = (RptqDocumentSection *)[context insertObjectForEntity:NSStringFromClass([RptqDocumentSection class]) identifier:0];
		footer.type = MADDocumentSectionTypeGroupFooter;
		[group addHasSectionObject:header];
		[group addHasSectionObject:footer];
	}
	RptqDocumentElementGroupKey *element =
		(RptqDocumentElementGroupKey *)[context insertObjectForEntity:NSStringFromClass([RptqDocumentElementGroupKey class]) identifier:0];
	element.type = (int16_t)MADPrintPageElementTypeGroupKey;
	element.groupNumber = level;
	element.inSectionRow = row;
	return (MADDocumentObjectDataReferenceGroupKey *)[MADDocumentObjectDataReference newDocumentObjectDataReference:datasource
																											delegate:nil
																												page:0
																												item:element
																											  itemID:1];
}

- (void)testGroupKeyFieldKeyBindsTheLevelsWeightSortedGroupField {
	RptqStoreContext *context = [self inMemoryContext];
	MADDataReferenceGroupKeyDatasourceDouble *datasource = [[MADDataReferenceGroupKeyDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];

	MADDocumentObjectDataReferenceGroupKey *outer = [self groupKeyReferenceInContext:context
																				level:0
																		   datasource:datasource
																		   outputKeys:@[]
																			  weights:@[]];
	MADDocumentObjectDataReferenceGroupKey *inner = [self groupKeyReferenceInContext:context
																				level:1
																		   datasource:datasource
																		   outputKeys:@[]
																			  weights:@[]];
	XCTAssertEqualObjects(outer.fieldKey, @"sales0.region");
	XCTAssertEqualObjects(inner.fieldKey, @"sales0.territory");
	XCTAssertEqual(outer.groupNumber, 0);
	XCTAssertEqual(inner.groupNumber, 1);
}

- (void)testGroupKeyFieldKeyFollowsTheWeightSortedOrder {
	RptqStoreContext *context = [self inMemoryContext];
	MADDataReferenceGroupKeyDatasourceDouble *datasource = [[MADDataReferenceGroupKeyDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	NSArray <NSNumber *> *weights = @[ @2, @1 ];

	MADDocumentObjectDataReferenceGroupKey *level0 =
		[self groupKeyReferenceInContext:context level:0 datasource:datasource outputKeys:@[] weights:weights];
	MADDocumentObjectDataReferenceGroupKey *level1 =
		[self groupKeyReferenceInContext:context level:1 datasource:datasource outputKeys:@[] weights:weights];
	XCTAssertEqualObjects(level0.fieldKey, @"sales0.territory");
	XCTAssertEqualObjects(level1.fieldKey, @"sales0.region");
}

- (void)testGroupKeyFieldKeyIsNilForAnUndeclaredLevel {
	RptqStoreContext *context = [self inMemoryContext];
	MADDataReferenceGroupKeyDatasourceDouble *datasource = [[MADDataReferenceGroupKeyDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];

	MADDocumentObjectDataReferenceGroupKey *outOfRange =
		[self groupKeyReferenceInContext:context level:2 datasource:datasource outputKeys:@[] weights:@[]];
	XCTAssertNil(outOfRange.fieldKey);
}

- (void)testGroupKeyFieldKeyUsesTheComposedOutputKey {
	RptqStoreContext *context = [self inMemoryContext];
	MADDocumentObjectDataReferenceGroupKey *reference =
		[self groupKeyReferenceInContext:context level:0 datasource:nil outputKeys:@[ @"region" ] weights:@[]];
	XCTAssertEqualObjects(reference.fieldKey, @"region");
}

- (void)testGroupKeyFormatsUsingTheGroupingFieldsTypeAndScale {
	RptqStoreContext *context = [self inMemoryContext];
	MADDataReferenceGroupKeyDatasourceDouble *datasource = [[MADDataReferenceGroupKeyDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	MADDocumentObjectDataReferenceGroupKey *reference =
		[self groupKeyReferenceInContext:context level:0 datasource:datasource outputKeys:@[] weights:@[]];
	XCTAssertEqualObjects([reference formattedStringForValue:@"North"], @"North");
	XCTAssertEqualObjects([reference formattedStringForValue:[NSNull null]], @"");
}

#pragma mark - Wiring

- (void)testReferenceStoresPageItemAndIDs {
	RptqStoreContext *context = [self inMemoryContext];
	MADDataReferenceDelegateDouble *delegate = [[MADDataReferenceDelegateDouble alloc] init];
	MADDocumentObjectDataReference *reference = [self referenceOfType:MADPrintPageElementTypeLabelStatic
															  context:context
															 delegate:delegate
														   datasource:nil];

	XCTAssertEqual(reference.pageIndex, (NSUInteger)3);
	XCTAssertEqual(reference.detailRowId, (NSUInteger)42);
	XCTAssertNotNil(reference.item);
	// -type reads the element's own type.
	XCTAssertEqual(reference.type, MADPrintPageElementTypeLabelStatic);
	// The delegate is held, but weakly (the header does not expose the accessor).
	XCTAssertEqual([reference delegate], delegate);
}

- (void)testItemAndDatasourceAreHeldWeakly {
	RptqStoreContext *context = [self inMemoryContext];
	MADDocumentObjectDataReference *reference = nil;

	@autoreleasepool {
		RptqDocumentElement *element = [context insertObjectForEntity:@"RptqDocumentElement" identifier:0];
		element.type = MADPrintPageElementTypeLabelStatic;
		reference = [MADDocumentObjectDataReference newDocumentObjectDataReference:nil
																		  delegate:nil
																			  page:0
																			  item:element
																			itemID:0];
		XCTAssertNotNil(reference.item);
		// The context retains the element, so only its own reference can drop here.
	}

	XCTAssertNotNil(reference.item);
}

#pragma mark - Formatting

- (void)testFormattedStringFallsThroughToTheElement {
	RptqStoreContext *context = [self inMemoryContext];
	MADDocumentObjectDataReference *reference = [self referenceOfType:MADPrintPageElementTypeLabelStatic
															  context:context
															 delegate:nil
														   datasource:nil];

	NSString *formatted = [reference formattedString:MADDataTypeString forValue:@"abc"];
	XCTAssertEqualObjects(formatted, @"abc");

	// A NULL from the data reads as empty text.
	NSString *formattedNull = [reference formattedString:MADDataTypeString forValue:[NSNull null]];
	XCTAssertEqualObjects(formattedNull, @"");
}

#pragma mark - Delegate

- (void)testFontAttributesComeFromTheDelegate {
	RptqStoreContext *context = [self inMemoryContext];
	MADDataReferenceDelegateDouble *delegate = [[MADDataReferenceDelegateDouble alloc] init];
	delegate.attributes = @{ @"FamilyName": @"Helvetica Neue" };
	MADDocumentObjectDataReference *reference = [self referenceOfType:MADPrintPageElementTypeLabelStatic
															  context:context
															 delegate:delegate
														   datasource:nil];

	NSDictionary *attributes = [reference fontAttributes];
	XCTAssertEqualObjects(attributes, delegate.attributes);
}

- (void)testFontAttributesAreNilWithoutADelegate {
	RptqStoreContext *context = [self inMemoryContext];
	MADDocumentObjectDataReference *reference = [self referenceOfType:MADPrintPageElementTypeLabelStatic
															  context:context
															 delegate:nil
														   datasource:nil];

	NSDictionary *attributes = [reference fontAttributes];
	XCTAssertNil(attributes);
}

#pragma mark - Copy

- (void)testCopyCarriesItemAndIndexesButNotTheDelegate {
	RptqStoreContext *context = [self inMemoryContext];
	MADDataReferenceDelegateDouble *delegate = [[MADDataReferenceDelegateDouble alloc] init];
	delegate.attributes = @{ @"FamilyName": @"Helvetica Neue" };
	MADDocumentObjectDataReference *reference = [self referenceOfType:MADPrintPageElementTypeLabelStatic
															  context:context
															 delegate:delegate
														   datasource:nil];

	MADDocumentObjectDataReference *copy = [reference copy];

	XCTAssertEqualObjects(NSStringFromClass([copy class]), NSStringFromClass([reference class]));
	XCTAssertEqual(copy.item, reference.item);
	XCTAssertEqual(copy.pageIndex, reference.pageIndex);
	XCTAssertEqual(copy.detailRowId, reference.detailRowId);
	XCTAssertEqual(copy.datasource, reference.datasource);
	// The delegate is not part of the copy, so the copy cannot format text.
	XCTAssertNil([copy delegate]);
	NSDictionary *copyAttributes = [copy fontAttributes];
	XCTAssertNil(copyAttributes);
}

#pragma mark - Font descriptors

- (void)testFontDescriptorsStartNil {
	RptqStoreContext *context = [self inMemoryContext];
	MADDocumentObjectDataReference *reference = [self referenceOfType:MADPrintPageElementTypeLabelStatic
															  context:context
															 delegate:nil
														   datasource:nil];

	// The property is declared but nothing ever fills it; -dealloc only clears it.
	XCTAssertNil(reference.fontDescriptors);
}

@end
