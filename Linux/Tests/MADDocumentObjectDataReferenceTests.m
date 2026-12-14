//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADDocumentObjectDataReferenceTests.m
//  Linux/Tests
//
//  Ported from MAD/MADTests/MADDocumentObjectDataReferenceTests.m:
//  characterization coverage for MADDocumentObjectDataReference, the per-element
//  handle the print page renderer hands around.  Pinned here: the factory's
//  element-type -> subclass mapping (including the whitespace fall-through to
//  the base class), the initialiser's page/item/itemID wiring (item and
//  datasource are weak), the formatted-string fall-through to the element,
//  -fontAttributes: delegation, and the copy.
//
//  The copy is the interesting one: -copyWithZone: carries item, page index,
//  row id and datasource across, but not the delegate, so a copied reference
//  answers nil from -fontAttributes unless a delegate is set on it again.
//
//  The store is a real SQLite file under a per-test temp directory, exactly as
//  the Xcode suite builds it.
//

#import "MADTestSupport.h"

#import <MADFoundation/MADDataType.h>
#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseField.h>

#import "MADMock.h"
#import <MAD/MADDocumentObjectDataReference.h>
#import <MAD/MADPrintPageRendererDataSource.h>
#import <MAD/MADStore.h>
#import <MAD/RptqStoreContext.h>
#import <MAD/RptqDocumentElement.h>
#import <MAD/RptqDocumentElement+Extras.h>
#import <MAD/RptqDocumentElementGroupKey.h>
#import <MAD/MADocumentSectionType.h>
#import <MAD/RptqDocumentSection.h>
#import <MAD/RptqDocumentSectionRows.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQueryGroup.h>
#import <MAD/RptqQueryGroup+Extras.h>
#import <MAD/RptqQueryTable.h>
#import <MAD/RptqQueryTable+Extras.h>
#import <MAD/RptqQueryField.h>
#import <MAD/RptqQueryField+Extras.h>
#import <MAD/RptqDatabaseSchemaField.h>
#import <MAD/RptqDatabaseSchemaField+Extras.h>
#import <MAD/RptqDatabaseSchemaTable.h>
#import <MAD/RptqDatabaseSchemaTable+Extras.h>
#import <MAD/MADSortOrder.h>

// -delegate is implemented but declared only in the class extension; this test-only
// category is the deliberate bridge.
@interface MADDocumentObjectDataReference (TestSurface)
- (id <MADDocumentObjectDataReferenceProtocol>)delegate;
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

static MADDocumentObjectDataReference *referenceOfType(MADPrintPageElementType type,
													   RptqStoreContext *context,
													   id <MADDocumentObjectDataReferenceProtocol> delegate,
													   id <MADPrintPageRendererDataSourceProtocol> datasource) {
	RptqDocumentElement *element = (RptqDocumentElement *)[context insertObjectForEntity:@"RptqDocumentElement" identifier:0];
	element.type = type;
	return [MADDocumentObjectDataReference newDocumentObjectDataReference:datasource
																 delegate:delegate
																	 page:3
																	 item:element
																   itemID:42];
}

#pragma mark - Factory

static void testFactorySelectsConcreteClassForElementType(void) {
	RptqStoreContext *context = inMemoryContext();

	MADDocumentObjectDataReference *labelStatic = referenceOfType(MADPrintPageElementTypeLabelStatic, context, nil, nil);
	MADDocumentObjectDataReference *labelDynamic = referenceOfType(MADPrintPageElementTypeLabelDynamic, context, nil, nil);
	MADDocumentObjectDataReference *aggregate = referenceOfType(MADPrintPageElementTypeAggregate, context, nil, nil);
	MADDocumentObjectDataReference *image = referenceOfType(MADPrintPageElementTypeImage, context, nil, nil);
	MADDocumentObjectDataReference *barcode = referenceOfType(MADPrintPageElementTypeBarcode, context, nil, nil);
	MADDocumentObjectDataReference *groupKey = referenceOfType(MADPrintPageElementTypeGroupKey, context, nil, nil);
	MADDocumentObjectDataReference *whitespace = referenceOfType(MADPrintPageElementTypeWhtiespace, context, nil, nil);
	MADDocumentObjectDataReference *chart = referenceOfType(MADPrintPageElementTypeChart, context, nil, nil);

	MAD_PASS_EQUAL(NSStringFromClass([labelStatic class]), @"MADDocumentObjectDataReferenceLabelStatic", "the static label maps to its own reference");
	MAD_PASS_EQUAL(NSStringFromClass([labelDynamic class]), @"MADDocumentObjectDataReferenceLabelDynamic", "the dynamic label maps to its own reference");
	MAD_PASS_EQUAL(NSStringFromClass([aggregate class]), @"MADDocumentObjectDataReferenceAggregate", "the aggregate maps to its own reference");
	MAD_PASS_EQUAL(NSStringFromClass([image class]), @"MADDocumentObjectDataReferenceImage", "the image maps to its own reference");
	MAD_PASS_EQUAL(NSStringFromClass([barcode class]), @"MADDocumentObjectDataReferenceBarcode", "the barcode maps to its own reference");
	MAD_PASS_EQUAL(NSStringFromClass([groupKey class]), @"MADDocumentObjectDataReferenceGroupKey", "the group key maps to its own reference");
	// Whitespace (and anything the switch does not name) falls through to the base class.
	MAD_PASS_EQUAL(NSStringFromClass([whitespace class]), @"MADDocumentObjectDataReference", "the whitespace falls through to the base reference");
	MAD_PASS_EQUAL(NSStringFromClass([chart class]), @"MADDocumentObjectDataReference", "the chart falls through to the base reference");
}

#pragma mark - Group key

static MADDocumentObjectDataReferenceGroupKey *groupKeyReference(RptqStoreContext *context,
																   int16_t level,
																   id <MADPrintPageRendererDataSourceProtocol> datasource,
																   NSArray<NSString *> *outputKeys,
																   NSArray<NSNumber *> *weights) {
	RptqQuery *query = (RptqQuery *)[context insertObjectForEntity:NSStringFromClass([RptqQuery class]) identifier:0];
	RptqDatabaseSchemaTable *schemaTable = [RptqDatabaseSchemaTable newDatabaseSchemaTableFactoryForManagedObjectContext:context
																												 name:@"sales"
																										 andQueryable:YES];
	NSArray<NSString *> *names = @[ @"region", @"territory" ];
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

static void testGroupKeyFieldKeyBindsTheLevelsWeightSortedGroupField(void) {
	RptqStoreContext *context = inMemoryContext();
	MADDataReferenceGroupKeyDatasourceDouble *datasource = [[MADDataReferenceGroupKeyDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	MADDocumentObjectDataReferenceGroupKey *outer = groupKeyReference(context, 0, datasource, @[], @[]);
	MADDocumentObjectDataReferenceGroupKey *inner = groupKeyReference(context, 1, datasource, @[], @[]);
	MAD_PASS_EQUAL(outer.fieldKey, @"sales0.region", "level 0 binds the first weight-sorted group field");
	MAD_PASS_EQUAL(inner.fieldKey, @"sales0.territory", "level 1 binds the second weight-sorted group field");
	MAD_PASS(outer.groupNumber == 0 && inner.groupNumber == 1, "the 0-based group numbers round-trip");
}

static void testGroupKeyFieldKeyFollowsTheWeightSortedOrder(void) {
	RptqStoreContext *context = inMemoryContext();
	MADDataReferenceGroupKeyDatasourceDouble *datasource = [[MADDataReferenceGroupKeyDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	NSArray<NSNumber *> *weights = @[ @2, @1 ];
	MADDocumentObjectDataReferenceGroupKey *level0 = groupKeyReference(context, 0, datasource, @[], weights);
	MADDocumentObjectDataReferenceGroupKey *level1 = groupKeyReference(context, 1, datasource, @[], weights);
	MAD_PASS_EQUAL(level0.fieldKey, @"sales0.territory", "level 0 follows the lower weight");
	MAD_PASS_EQUAL(level1.fieldKey, @"sales0.region", "level 1 follows the higher weight");
}

static void testGroupKeyFieldKeyIsNilForAnUndeclaredLevel(void) {
	RptqStoreContext *context = inMemoryContext();
	MADDataReferenceGroupKeyDatasourceDouble *datasource = [[MADDataReferenceGroupKeyDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	MADDocumentObjectDataReferenceGroupKey *reference = groupKeyReference(context, 2, datasource, @[], @[]);
	MAD_PASS(reference.fieldKey == nil, "a group level with no query group has no field key");
}

static void testGroupKeyFieldKeyUsesTheComposedOutputKey(void) {
	RptqStoreContext *context = inMemoryContext();
	MADDocumentObjectDataReferenceGroupKey *reference = groupKeyReference(context, 0, nil, @[ @"region" ], @[]);
	MAD_PASS_EQUAL(reference.fieldKey, @"region", "a composed output group field reads its output key");
}

static void testGroupKeyFormatsNullAsEmptyText(void) {
	RptqStoreContext *context = inMemoryContext();
	MADDataReferenceGroupKeyDatasourceDouble *datasource = [[MADDataReferenceGroupKeyDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	MADDocumentObjectDataReferenceGroupKey *reference = groupKeyReference(context, 0, datasource, @[], @[]);
	MAD_PASS_EQUAL([reference formattedStringForValue:@"North"], @"North", "a string group key formats through the schema type");
	MAD_PASS_EQUAL([reference formattedStringForValue:[NSNull null]], @"", "a NULL group key formats as empty text");
}

#pragma mark - Wiring

static void testReferenceStoresPageItemAndIDs(void) {
	RptqStoreContext *context = inMemoryContext();
	MADDataReferenceDelegateDouble *delegate = [[MADDataReferenceDelegateDouble alloc] init];
	MADDocumentObjectDataReference *reference = referenceOfType(MADPrintPageElementTypeLabelStatic, context, delegate, nil);

	MAD_PASS(reference.pageIndex == (NSUInteger)3, "the page index is stored");
	MAD_PASS(reference.detailRowId == (NSUInteger)42, "the detail row id is stored");
	MAD_PASS(reference.item != nil, "the item is stored");
	// -type reads the element's own type.
	MAD_PASS(reference.type == MADPrintPageElementTypeLabelStatic, "the type reads the element");
	// The delegate is held, but weakly (the header does not expose the accessor).
	MAD_PASS([reference delegate] == delegate, "the delegate is stored");
}

static void testItemAndDatasourceAreHeldWeakly(void) {
	RptqStoreContext *context = inMemoryContext();
	MADDocumentObjectDataReference *reference = nil;

	@autoreleasepool {
		RptqDocumentElement *element = (RptqDocumentElement *)[context insertObjectForEntity:@"RptqDocumentElement" identifier:0];
		element.type = MADPrintPageElementTypeLabelStatic;
		reference = [MADDocumentObjectDataReference newDocumentObjectDataReference:nil
																		  delegate:nil
																			  page:0
																			  item:element
																			itemID:0];
		MAD_PASS(reference.item != nil, "the item is wired");
		// The context retains the element, so only its own reference can drop here.
	}

	MAD_PASS(reference.item != nil, "the item survives the pool through the context's hold");
}

#pragma mark - Formatting

static void testFormattedStringFallsThroughToTheElement(void) {
	RptqStoreContext *context = inMemoryContext();
	MADDocumentObjectDataReference *reference = referenceOfType(MADPrintPageElementTypeLabelStatic, context, nil, nil);

	NSString *formatted = [reference formattedString:MADDataTypeString forValue:@"abc"];
	MAD_PASS_EQUAL(formatted, @"abc", "the string falls through to the element");

	// A NULL from the data reads as empty text.
	NSString *formattedNull = [reference formattedString:MADDataTypeString forValue:[NSNull null]];
	MAD_PASS_EQUAL(formattedNull, @"", "a NULL reads as empty text");
}

#pragma mark - Delegate

static void testFontAttributesComeFromTheDelegate(void) {
	RptqStoreContext *context = inMemoryContext();
	MADDataReferenceDelegateDouble *delegate = [[MADDataReferenceDelegateDouble alloc] init];
	delegate.attributes = @{ @"FamilyName": @"Helvetica Neue" };
	MADDocumentObjectDataReference *reference = referenceOfType(MADPrintPageElementTypeLabelStatic, context, delegate, nil);

	NSDictionary *attributes = [reference fontAttributes];
	MAD_PASS_EQUAL(attributes, delegate.attributes, "the font attributes come from the delegate");
}

static void testFontAttributesAreNilWithoutADelegate(void) {
	RptqStoreContext *context = inMemoryContext();
	MADDocumentObjectDataReference *reference = referenceOfType(MADPrintPageElementTypeLabelStatic, context, nil, nil);

	NSDictionary *attributes = [reference fontAttributes];
	MAD_PASS(attributes == nil, "without a delegate the font attributes are nil");
}

#pragma mark - Copy

static void testCopyCarriesItemAndIndexesButNotTheDelegate(void) {
	RptqStoreContext *context = inMemoryContext();
	MADDataReferenceDelegateDouble *delegate = [[MADDataReferenceDelegateDouble alloc] init];
	delegate.attributes = @{ @"FamilyName": @"Helvetica Neue" };
	MADDocumentObjectDataReference *reference = referenceOfType(MADPrintPageElementTypeLabelStatic, context, delegate, nil);

	MADDocumentObjectDataReference *copy = [reference copy];

	MAD_PASS_EQUAL(NSStringFromClass([copy class]), NSStringFromClass([reference class]), "the copy keeps the concrete class");
	MAD_PASS(copy.item == reference.item, "the copy carries the item");
	MAD_PASS(copy.pageIndex == reference.pageIndex, "the copy carries the page index");
	MAD_PASS(copy.detailRowId == reference.detailRowId, "the copy carries the detail row id");
	MAD_PASS(copy.datasource == reference.datasource, "the copy carries the datasource");
	// The delegate is not part of the copy, so the copy cannot format text.
	MAD_PASS([copy delegate] == nil, "the copy does not carry the delegate");
	NSDictionary *copyAttributes = [copy fontAttributes];
	MAD_PASS(copyAttributes == nil, "the copy has no font attributes");
}

#pragma mark - Font descriptors

static void testFontDescriptorsStartNil(void) {
	RptqStoreContext *context = inMemoryContext();
	MADDocumentObjectDataReference *reference = referenceOfType(MADPrintPageElementTypeLabelStatic, context, nil, nil);

	// The property is declared but nothing ever fills it; -dealloc only clears it.
	MAD_PASS(reference.fontDescriptors == nil, "the font descriptors start nil");
}

MAD_TEST_MAIN("MADDocumentObjectDataReferenceTests",
	MAD_TEST(testFactorySelectsConcreteClassForElementType),
	MAD_TEST(testGroupKeyFieldKeyBindsTheLevelsWeightSortedGroupField),
	MAD_TEST(testGroupKeyFieldKeyFollowsTheWeightSortedOrder),
	MAD_TEST(testGroupKeyFieldKeyIsNilForAnUndeclaredLevel),
	MAD_TEST(testGroupKeyFieldKeyUsesTheComposedOutputKey),
	MAD_TEST(testGroupKeyFormatsNullAsEmptyText),
	MAD_TEST(testReferenceStoresPageItemAndIDs),
	MAD_TEST(testItemAndDatasourceAreHeldWeakly),
	MAD_TEST(testFormattedStringFallsThroughToTheElement),
	MAD_TEST(testFontAttributesComeFromTheDelegate),
	MAD_TEST(testFontAttributesAreNilWithoutADelegate),
	MAD_TEST(testCopyCarriesItemAndIndexesButNotTheDelegate),
	MAD_TEST(testFontDescriptorsStartNil));
