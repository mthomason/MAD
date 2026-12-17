//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADDocumentObjectDataReferenceLabelStaticTests.m
//  Linux/Tests
//
//  Ported from MAD/MADTests/MADDocumentObjectDataReferenceLabelStaticTests.m:
//  MADDocumentObjectDataReferenceLabelStatic, the handle over a static label
//  element.  The factory maps MADPrintPageElementTypeLabelStatic to it, and
//  -text reads the element's text with an empty-string fallback.  The Stage 3E.1
//  value-provider cases prove the literal resolves through the shared private
//  contract without a datasource read, that numeric-looking and Unicode text
//  survives verbatim, and that the drawing element keeps its copied text.
//
//  The store is a real SQLite file under a per-test temp directory, exactly as
//  the Xcode suite builds it; nothing here needs the Core Data fixture.
//

#import "MADTestSupport.h"

#import <MADAPI/MADDatabase.h>

#import <MAD/MADDocumentObjectDataReference.h>
#import <MAD/MADDocumentObjectType.h>
#import <MAD/MADPrintPageElement.h>
#import <MAD/MADPrintPageElement+Constructor.h>
#import <MAD/MADPrintPageRendererDataSource.h>
#import <MAD/MADValueProvider.h>
#import <MAD/MADStore.h>
#import <MAD/RptqStoreContext.h>
#import <MAD/RptqDocumentElement.h>
#import <MAD/RptqDocumentElementLabel.h>
#import <MAD/RptqDocumentElement+Extras.h>

// A datasource that would notice a read: a static literal must resolve with zero
// row or selected-column reads.
@interface MADStaticProviderDatasourceDouble : NSObject <MADPrintPageRendererDataSourceProtocol>
@property (nonatomic, strong) MADDatabase *database;
@property (nonatomic, strong) MADDataTableFast *dataTable;
@property (nonatomic, strong) MADReportFormatter *reportFormatter;
@property (nonatomic, assign) NSUInteger columnReads;
@property (nonatomic, assign) NSUInteger rowReads;
@end

@implementation MADStaticProviderDatasourceDouble
- (NSArray<MADResult *> *)groupLevelKeys:(__unused int64_t)rowID { return @[]; }
- (NSArray<MADResult *> *)groupKeys:(__unused int64_t)rowID groupNumber:(__unused int64_t)groupNumber { return @[]; }
- (NSArray<NSString *> *)groupLevelKeyNames { return @[]; }
- (NSDictionary<NSString *, MADResult *> *)dataForRow:(__unused NSUInteger)rowID
												error:(__unused NSError * __autoreleasing *)error {
	self.rowReads++;
	return nil;
}
- (NSDictionary *)dataForRowReportFirst { return nil; }
- (NSDictionary *)dataForRowReportLast { return nil; }
- (NSDictionary *)dataForRowPageFirst:(__unused NSUInteger)pageIndex { return nil; }
- (NSDictionary *)dataForRowPageLast:(__unused NSUInteger)pageIndex { return nil; }
- (NSDictionary *)dataForRow:(__unused NSUInteger)rowID
					  column:(__unused NSString *)columnKey
					   error:(__unused NSError * __autoreleasing *)error {
	self.columnReads++;
	return nil;
}
- (NSArray<__kindof NSDictionary *> *)dataForGroups:(__unused NSArray *)groupKeys
											groupID:(__unused int64_t)groupID { return @[]; }
- (__kindof NSObject<NSCopying> *)dataForRows:(__unused NSArray *)rowIDs
									   column:(__unused NSString *)columnKey
									   groups:(__unused NSArray *)groupKeys
									 function:(__unused MTAggregateFunctionType)function
									  groupBy:(__unused MTAggregateGroupByType)groupBy { return nil; }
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

static RptqDocumentElementLabel *labelElementInContext(RptqStoreContext *context, NSString *text) {
	RptqDocumentElementLabel *element = (RptqDocumentElementLabel *)[context insertObjectForEntity:@"RptqDocumentElementLabel" identifier:0];
	element.type = MADPrintPageElementTypeLabelStatic;
	element.text = text;
	return element;
}

static MADDocumentObjectDataReferenceLabelStatic *referenceForElement(RptqDocumentElementLabel *element) {
	return (MADDocumentObjectDataReferenceLabelStatic *)[MADDocumentObjectDataReference newDocumentObjectDataReference:nil
																										   delegate:nil
																											   page:1
																											   item:element
																										   itemID:9];
}

static MADDocumentObjectDataReferenceLabelStatic *referenceForElementWithDatasource(
	RptqDocumentElementLabel *element,
	id <MADPrintPageRendererDataSourceProtocol> datasource) {
	return (MADDocumentObjectDataReferenceLabelStatic *)[MADDocumentObjectDataReference newDocumentObjectDataReference:datasource
																										   delegate:nil
																											   page:1
																											   item:element
																										   itemID:9];
}

#pragma mark - Tests

static void testFactoryReturnsLabelStaticReference(void) {
	RptqStoreContext *context = inMemoryContext();
	RptqDocumentElementLabel *element = labelElementInContext(context, @"Hello");

	MADDocumentObjectDataReferenceLabelStatic *reference = referenceForElement(element);

	MAD_PASS_EQUAL(NSStringFromClass([reference class]), @"MADDocumentObjectDataReferenceLabelStatic",
				   "the factory returns the static-label reference");
	MAD_PASS(reference.type == MADPrintPageElementTypeLabelStatic, "the reference reads the element's type");
	MAD_PASS(reference.item == element, "the reference holds the element");
}

static void testTextIsTheElementText(void) {
	RptqStoreContext *context = inMemoryContext();
	RptqDocumentElementLabel *element = labelElementInContext(context, @"Hello");

	MADDocumentObjectDataReferenceLabelStatic *reference = referenceForElement(element);

	MAD_PASS_EQUAL(reference.text, @"Hello", "the text is the element's text");
}

static void testTextIsEmptyWhenTheElementHasNone(void) {
	RptqStoreContext *context = inMemoryContext();
	RptqDocumentElementLabel *element = labelElementInContext(context, nil);

	MADDocumentObjectDataReferenceLabelStatic *reference = referenceForElement(element);

	MAD_PASS_EQUAL(reference.text, @"", "an unset text reads as empty");
}

static void testStaticLiteralResolvesVerbatimWithoutARowRead(void) {
	RptqStoreContext *context = inMemoryContext();
	NSArray<NSString *> *literals = @[ @"Café — 日本", @"", @"007", @"NULL", @"1.2300", @"  spaced  " ];
	for (NSString *literal in literals) {
		RptqDocumentElementLabel *element = labelElementInContext(context, literal);
		MADStaticProviderDatasourceDouble *datasource = [[MADStaticProviderDatasourceDouble alloc] init];
		MADDocumentObjectDataReferenceLabelStatic *reference =
			referenceForElementWithDatasource(element, datasource);
		id<MADValueProvider> provider = reference;

		MAD_PASS([(id)provider conformsToProtocol:@protocol(MADValueProvider)],
				 "the static reference conforms to the value-provider protocol");
		MAD_PASS((id)provider == (id)reference, "the provider is the existing reference, not a wrapper");
		MAD_PASS([provider respondsToSelector:@selector(valueFieldKey)] && reference.valueFieldKey == nil,
				 "a literal has no field key");

		NSError *error = nil;
		id rawValue = nil;
		MADValueResolutionStatus status = [provider resolveValueWithError:&error value:&rawValue];
		MAD_PASS(status == MADValueResolutionStatusValue, "the literal resolves as a value");
		MAD_PASS(error == nil, "a literal resolution reports no error");
		MAD_PASS([rawValue isKindOfClass:[NSString class]], "the literal's raw value is a string");
		MAD_PASS_EQUAL(rawValue, literal, "the literal is the raw value verbatim");
		MAD_PASS_EQUAL([provider formattedStringForValue:rawValue], literal,
					   "the literal is formatted verbatim, never interpreted as a number or field");
		MAD_PASS(datasource.columnReads == 0 && datasource.rowReads == 0,
				 "resolving a literal reads no row and no column");
	}

	// The element's nil text keeps the historical empty-literal fallback.
	RptqDocumentElementLabel *unset = labelElementInContext(context, nil);
	MADStaticProviderDatasourceDouble *datasource = [[MADStaticProviderDatasourceDouble alloc] init];
	MADDocumentObjectDataReferenceLabelStatic *unsetReference =
		referenceForElementWithDatasource(unset, datasource);
	id<MADValueProvider> unsetProvider = unsetReference;
	id raw = nil;
	NSError *error = nil;
	MAD_PASS([unsetProvider resolveValueWithError:&error value:&raw] == MADValueResolutionStatusValue,
			 "an unset literal resolves as the empty literal");
	MAD_PASS_EQUAL(raw, @"", "an unset literal's raw value is the empty string");
	MAD_PASS_EQUAL([unsetProvider formattedStringForValue:raw], @"", "an unset literal displays as empty");
	MAD_PASS(datasource.columnReads == 0 && datasource.rowReads == 0,
			 "an unset literal reads no row and no column");
}

static void testStaticDrawingElementCopiesTheLiteralAndDoesNotRequeryOnDraw(void) {
	RptqStoreContext *context = inMemoryContext();
	NSString *literal = @"Café — 007";
	RptqDocumentElementLabel *element = labelElementInContext(context, literal);
	MADStaticProviderDatasourceDouble *datasource = [[MADStaticProviderDatasourceDouble alloc] init];
	MADDocumentObjectDataReferenceLabelStatic *reference =
		referenceForElementWithDatasource(element, datasource);

	MADPrintPageElement *drawing = [MADPrintPageElement newDocumentObject:reference];
	MAD_PASS_EQUAL(NSStringFromClass([drawing class]), @"MADPrintPageElementTextStatic",
				   "the factory builds the static text element through the provider path");
	MAD_PASS(drawing.renderError == nil, "a literal never produces a render error");
	MAD_PASS_EQUAL([(MADPrintPageElementText *)drawing text], literal,
				   "the drawing element keeps the literal verbatim");

	// The drawing element took a copy; changing the definition afterwards does not
	// change the constructed line, and repeated draws never read the datasource.
	element.text = @"changed";
	MAD_PASS_EQUAL([(MADPrintPageElementText *)drawing text], literal,
				   "mutating the definition leaves the copied text unchanged");
	[drawing drawInRect:CGRectMake(0.0, 0.0, 40.0, 12.0)];
	[drawing drawInRect:CGRectMake(0.0, 0.0, 40.0, 12.0)];
	MAD_PASS(datasource.columnReads == 0 && datasource.rowReads == 0,
			 "repeated drawing of a built static element never reads a row");
}

MAD_TEST_MAIN("MADDocumentObjectDataReferenceLabelStaticTests",
	MAD_TEST(testFactoryReturnsLabelStaticReference),
	MAD_TEST(testTextIsTheElementText),
	MAD_TEST(testTextIsEmptyWhenTheElementHasNone),
	MAD_TEST(testStaticLiteralResolvesVerbatimWithoutARowRead),
	MAD_TEST(testStaticDrawingElementCopiesTheLiteralAndDoesNotRequeryOnDraw));
