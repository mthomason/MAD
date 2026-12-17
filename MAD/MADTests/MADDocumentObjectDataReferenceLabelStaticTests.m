//
//  MADDocumentObjectDataReferenceLabelStaticTests.m
//  MADTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Characterization coverage for MADDocumentObjectDataReferenceLabelStatic: the handle
//  over a static label element.  The factory maps MADPrintPageElementTypeLabelStatic to
//  it, and -text reads the element's text with an empty-string fallback.
//

#include <TargetConditionals.h>
#import <XCTest/XCTest.h>

#if TARGET_OS_OSX
#import <AppKit/AppKit.h>
#else
#import <UIKit/UIGraphics.h>
#import <UIKit/UIImage.h>
#endif

#import <MADAPI/MADDatabase.h>

#import "MADDocumentObjectDataReference.h"
#import "MADDocumentObjectType.h"
#import "MADPrintPageElement.h"
#import "MADPrintPageElement+Constructor.h"
#import "MADPrintPageRendererDataSource.h"
#import "MADValueProvider.h"
#import "MADStore.h"
#import "RptqStoreContext.h"
#import "RptqDocumentElement.h"
#import "RptqDocumentElementLabel.h"
#import "RptqDocumentElement+Extras.h"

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

@interface MADDocumentObjectDataReferenceLabelStaticTests : XCTestCase
@end

@implementation MADDocumentObjectDataReferenceLabelStaticTests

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

- (RptqDocumentElementLabel *)labelElementInContext:(RptqStoreContext *)context text:(NSString *)text {
	RptqDocumentElementLabel *element = (RptqDocumentElementLabel *)[context insertObjectForEntity:@"RptqDocumentElementLabel" identifier:0];
	element.type = MADPrintPageElementTypeLabelStatic;
	element.text = text;
	return element;
}

- (MADDocumentObjectDataReferenceLabelStatic *)referenceForElement:(RptqDocumentElementLabel *)element {
	return [self referenceForElement:element datasource:nil];
}

- (MADDocumentObjectDataReferenceLabelStatic *)referenceForElement:(RptqDocumentElementLabel *)element
														  datasource:(id <MADPrintPageRendererDataSourceProtocol>)datasource {
	return (MADDocumentObjectDataReferenceLabelStatic *)[MADDocumentObjectDataReference newDocumentObjectDataReference:datasource
																										   delegate:nil
																											   page:1
																											   item:element
																											 itemID:9];
}

#pragma mark - Tests

- (void)testFactoryReturnsLabelStaticReference {
	RptqStoreContext *context = [self inMemoryContext];
	RptqDocumentElementLabel *element = [self labelElementInContext:context text:@"Hello"];

	MADDocumentObjectDataReferenceLabelStatic *reference = [self referenceForElement:element];

	XCTAssertEqualObjects(NSStringFromClass([reference class]), @"MADDocumentObjectDataReferenceLabelStatic");
	XCTAssertEqual(reference.type, MADPrintPageElementTypeLabelStatic);
	XCTAssertEqual(reference.item, element);
}

- (void)testTextIsTheElementText {
	RptqStoreContext *context = [self inMemoryContext];
	RptqDocumentElementLabel *element = [self labelElementInContext:context text:@"Hello"];

	MADDocumentObjectDataReferenceLabelStatic *reference = [self referenceForElement:element];

	XCTAssertEqualObjects(reference.text, @"Hello");
}

- (void)testTextIsEmptyWhenTheElementHasNone {
	RptqStoreContext *context = [self inMemoryContext];
	RptqDocumentElementLabel *element = [self labelElementInContext:context text:nil];

	MADDocumentObjectDataReferenceLabelStatic *reference = [self referenceForElement:element];

	XCTAssertEqualObjects(reference.text, @"");
}

- (void)testStaticLiteralResolvesVerbatimWithoutARowRead {
	RptqStoreContext *context = [self inMemoryContext];
	NSArray<NSString *> *literals = @[ @"Café — 日本", @"", @"007", @"NULL", @"1.2300", @"  spaced  " ];
	for (NSString *literal in literals) {
		RptqDocumentElementLabel *element = [self labelElementInContext:context text:literal];
		MADStaticProviderDatasourceDouble *datasource = [[MADStaticProviderDatasourceDouble alloc] init];
		MADDocumentObjectDataReferenceLabelStatic *reference =
			[self referenceForElement:element datasource:datasource];
		id<MADValueProvider> provider = reference;

		XCTAssertTrue([(id)provider conformsToProtocol:@protocol(MADValueProvider)]);
		XCTAssertTrue((id)provider == (id)reference, @"the provider is the existing reference, not a wrapper");
		XCTAssertNil(reference.valueFieldKey, @"a literal has no field key");

		NSError *error = nil;
		id rawValue = nil;
		MADValueResolutionStatus status = [provider resolveValueWithError:&error value:&rawValue];
		XCTAssertEqual(status, MADValueResolutionStatusValue);
		XCTAssertNil(error);
		XCTAssertTrue([rawValue isKindOfClass:[NSString class]]);
		XCTAssertEqualObjects(rawValue, literal);
		XCTAssertEqualObjects([provider formattedStringForValue:rawValue], literal,
							  @"the literal is formatted verbatim, never interpreted as a number or field");
		XCTAssertEqual(datasource.columnReads, (NSUInteger)0);
		XCTAssertEqual(datasource.rowReads, (NSUInteger)0);
	}

	RptqDocumentElementLabel *unset = [self labelElementInContext:context text:nil];
	MADStaticProviderDatasourceDouble *datasource = [[MADStaticProviderDatasourceDouble alloc] init];
	MADDocumentObjectDataReferenceLabelStatic *unsetReference =
		[self referenceForElement:unset datasource:datasource];
	id<MADValueProvider> unsetProvider = unsetReference;
	id raw = nil;
	NSError *error = nil;
	XCTAssertEqual([unsetProvider resolveValueWithError:&error value:&raw], MADValueResolutionStatusValue);
	XCTAssertEqualObjects(raw, @"");
	XCTAssertEqualObjects([unsetProvider formattedStringForValue:raw], @"");
	XCTAssertEqual(datasource.columnReads, (NSUInteger)0);
	XCTAssertEqual(datasource.rowReads, (NSUInteger)0);
}

- (void)testStaticDrawingElementCopiesTheLiteralAndDoesNotRequeryOnDraw {
	RptqStoreContext *context = [self inMemoryContext];
	NSString *literal = @"Café — 007";
	RptqDocumentElementLabel *element = [self labelElementInContext:context text:literal];
	MADStaticProviderDatasourceDouble *datasource = [[MADStaticProviderDatasourceDouble alloc] init];
	MADDocumentObjectDataReferenceLabelStatic *reference =
		[self referenceForElement:element datasource:datasource];

	MADPrintPageElement *drawing = [MADPrintPageElement newDocumentObject:reference];
	XCTAssertEqualObjects(NSStringFromClass([drawing class]), @"MADPrintPageElementTextStatic");
	XCTAssertNil(drawing.renderError);
	XCTAssertEqualObjects([(MADPrintPageElementText *)drawing text], literal);

	element.text = @"changed";
	XCTAssertEqualObjects([(MADPrintPageElementText *)drawing text], literal,
						  @"mutating the definition leaves the copied text unchanged");
#if TARGET_OS_OSX
	NSImage *canvas = [[NSImage alloc] initWithSize:NSMakeSize(60.0, 20.0)];
	[canvas lockFocus];
	[drawing drawInRect:CGRectMake(0.0, 0.0, 60.0, 20.0)];
	[drawing drawInRect:CGRectMake(0.0, 0.0, 60.0, 20.0)];
	[canvas unlockFocus];
	XCTAssertNotNil(canvas);
#else
	UIGraphicsBeginImageContextWithOptions(CGSizeMake(60.0, 20.0), NO, 1.0);
	[drawing drawInRect:CGRectMake(0.0, 0.0, 60.0, 20.0)];
	[drawing drawInRect:CGRectMake(0.0, 0.0, 60.0, 20.0)];
	UIImage *canvas = UIGraphicsGetImageFromCurrentImageContext();
	UIGraphicsEndImageContext();
	XCTAssertNotNil(canvas);
#endif
	XCTAssertEqual(datasource.columnReads, (NSUInteger)0);
	XCTAssertEqual(datasource.rowReads, (NSUInteger)0);
	XCTAssertEqualObjects([(MADPrintPageElementText *)drawing text], literal);
}

@end
