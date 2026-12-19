//
//  MADDocumentObjectDataReferenceLabelDynamicTests.m
//  MADTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Characterization coverage for MADDocumentObjectDataReferenceLabelDynamic: the handle
//  over a data label.  Its fieldKey is the qualified name built from the referenced query
//  field's table alias and schema field name via the datasource's database; its
//  formattedStringForValue: reads the value using the schema field's data type.
//
//  The datasource is consulted through its `database` property only, so the double below
//  returns a MADMock database (queryKey:table: -> "<table>.<field>") and empty answers
//  for everything else.
//

#include <TargetConditionals.h>
#import <XCTest/XCTest.h>
#import <Foundation/NSDecimalNumber.h>

#if TARGET_OS_OSX
#import <AppKit/AppKit.h>
#else
#import <UIKit/UIGraphics.h>
#import <UIKit/UIImage.h>
#endif

#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseField.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADSqlite3/MADDataTableFast.h>

#import "MADDocumentObjectDataReference.h"
#import "MADDocumentObjectType.h"
#import "MADPrintPageElement.h"
#import "MADPrintPageElement+Constructor.h"
#import "MADPrintPageRendererDataSource.h"
#import "MADValueProvider.h"
#import "MADMock.h"
#import "MADStore.h"
#import "RptqStoreContext.h"
#import "RptqDocument.h"
#import "RptqDocument+Extras.h"
#import "RptqDatabase.h"
#import "RptqQueryTable.h"
#import "RptqQueryTable+Extras.h"
#import "RptqQueryField.h"
#import "RptqQueryField+Extras.h"
#import "RptqDatabaseSchemaField.h"
#import "RptqDatabaseSchemaField+Extras.h"
#import "RptqDatabaseSchemaTable.h"
#import "RptqDatabaseSchemaTable+Extras.h"
#import "RptqDocumentElementLabelDataField.h"
#import "RptqNumericFormat.h"
#import "RptqDocumentElement+Extras.h"

// The smallest datasource the reference actually asks questions of: `database`,
// plus configured selected-column answers and read counters so the tests see the
// exact row, column and count of every read.
@interface MADDataReferenceLabelDynamicDatasourceDouble : NSObject <MADPrintPageRendererDataSourceProtocol>
@property (nonatomic, strong) MADDatabase *database;
@property (nonatomic, strong) MADDataTableFast *dataTable;
@property (nonatomic, strong) MADReportFormatter *reportFormatter;
@property (nonatomic, strong) NSDictionary *rowData;
@property (nonatomic, strong) NSError *rowError;
@property (nonatomic, assign) NSUInteger columnReads;
@property (nonatomic, assign) NSUInteger rowReads;
@property (nonatomic, assign) NSUInteger invalidColumnReads;
@property (nonatomic, assign) NSUInteger lastRowID;
@property (nonatomic, copy) NSString *lastColumnKey;
// YES models the real MADDataTableFast: a nil or empty column key is an invalid
// column request and fails with an error rather than resolving as absent.
@property (nonatomic, assign) BOOL strictColumnKey;
@end

@implementation MADDataReferenceLabelDynamicDatasourceDouble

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
- (NSDictionary *)dataForRow:(NSUInteger)rowID
					  column:(NSString *)columnKey
					   error:(NSError * __autoreleasing *)error {
	self.columnReads++;
	self.lastRowID = rowID;
	self.lastColumnKey = columnKey;
	if (self.strictColumnKey && columnKey.length == 0) {
		self.invalidColumnReads++;
		if (error != NULL) {
			*error = [NSError errorWithDomain:@"MADDataTableFast" code:8927 userInfo:@{
				NSLocalizedDescriptionKey: @"Missing results",
				NSLocalizedFailureReasonErrorKey: @"Error" }];
		}
		return nil;
	}
	if (self.rowError != nil) {
		if (error != NULL) *error = self.rowError;
		return nil;
	}
	return self.rowData;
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

@interface MADDocumentObjectDataReferenceLabelDynamicTests : XCTestCase
@end

@implementation MADDocumentObjectDataReferenceLabelDynamicTests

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

// A query field wired the way the document model expects: schema field -> schema
// table -> query table -> query field.
- (RptqQueryField *)queryFieldNamed:(NSString *)name
						   tableName:(NSString *)tableName
							 context:(RptqStoreContext *)context
							document:(RptqDocument *)document {

	MADDatabaseField *databaseField = [[MADDatabaseField alloc] initWithName:name];
	databaseField.fieldType = MADDataTypeString;

	RptqDatabaseSchemaField *schemaField = [RptqDatabaseSchemaField newDatabaseSchemaFieldFactoryForManagedObjectContext:context
																												 andField:databaseField];
	RptqDatabaseSchemaTable *schemaTable = [RptqDatabaseSchemaTable newDatabaseSchemaTableFactoryForManagedObjectContext:context
																													name:tableName
																											andQueryable:YES];
	[document.defaultDatabase addHasTablesObject:schemaTable];
	schemaField.inTable = schemaTable;

	RptqQueryTable *queryTable = [RptqQueryTable newQueryTableForSchemaTable:schemaTable
																	database:document.defaultDatabase
													  forManagedObjectContext:context];

	RptqQueryField *queryField = [RptqQueryField newQueryField:context];
	queryField.databaseSchemaField = schemaField;
	queryField.inQueryTable = queryTable;
	return queryField;
}

- (MADDocumentObjectDataReferenceLabelDynamic *)referenceForField:(RptqQueryField *)field
														   context:(RptqStoreContext *)context
														datasource:(id <MADPrintPageRendererDataSourceProtocol>)datasource {
	RptqDocumentElementLabelDataField *element = (RptqDocumentElementLabelDataField *)[context insertObjectForEntity:@"RptqDocumentElementLabelDataField" identifier:0];
	element.type = MADPrintPageElementTypeLabelDynamic;
	element.referencesQueryField = field;
	return (MADDocumentObjectDataReferenceLabelDynamic *)[MADDocumentObjectDataReference newDocumentObjectDataReference:datasource
																												delegate:nil
																													page:1
																													item:element
																												  itemID:7];
}

#pragma mark - Tests

- (void)testFactoryReturnsLabelDynamicReference {
	RptqStoreContext *context = [self inMemoryContext];
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *field = [self queryFieldNamed:@"Name" tableName:@"Invoice" context:context document:document];

	MADDocumentObjectDataReferenceLabelDynamic *reference = [self referenceForField:field context:context datasource:nil];

	XCTAssertEqualObjects(NSStringFromClass([reference class]), @"MADDocumentObjectDataReferenceLabelDynamic");
	XCTAssertEqual(reference.type, MADPrintPageElementTypeLabelDynamic);
}

- (void)testFieldKeyQualifiesTheFieldWithTheTableAlias {
	RptqStoreContext *context = [self inMemoryContext];
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *field = [self queryFieldNamed:@"Name" tableName:@"Invoice" context:context document:document];
	MADDataReferenceLabelDynamicDatasourceDouble *datasource = [[MADDataReferenceLabelDynamicDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];

	MADDocumentObjectDataReferenceLabelDynamic *reference = [self referenceForField:field context:context datasource:datasource];

	// The first table keeps dropIndex 0, so the alias is the table name plus "0".
	XCTAssertEqualObjects(reference.fieldKey, @"Invoice0.Name");
}

- (void)testFieldKeyIsNilWithoutADatasource {
	RptqStoreContext *context = [self inMemoryContext];
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *field = [self queryFieldNamed:@"Name" tableName:@"Invoice" context:context document:document];

	MADDocumentObjectDataReferenceLabelDynamic *reference = [self referenceForField:field context:context datasource:nil];

	XCTAssertNil(reference.fieldKey);
}

- (void)testFieldKeyUsesTheComposedOutputKey {
	RptqStoreContext *context = [self inMemoryContext];
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *field = [self queryFieldNamed:@"Amount" tableName:@"Invoice" context:context document:document];
	// A composed document's root output field persists an explicit output key; the
	// composed result table is keyed by that, so the reference reads it directly and
	// needs no datasource (nor a source-table alias).
	field.outputKey = @"invoice_amount";

	MADDocumentObjectDataReferenceLabelDynamic *reference = [self referenceForField:field context:context datasource:nil];

	XCTAssertEqualObjects(reference.fieldKey, @"invoice_amount");
}

- (void)testFormattedStringUsesTheSchemaFieldType {
	RptqStoreContext *context = [self inMemoryContext];
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *field = [self queryFieldNamed:@"Name" tableName:@"Invoice" context:context document:document];
	MADDataReferenceLabelDynamicDatasourceDouble *datasource = [[MADDataReferenceLabelDynamicDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	MADDocumentObjectDataReferenceLabelDynamic *reference = [self referenceForField:field context:context datasource:datasource];

	NSString *formatted = [reference formattedStringForValue:@"abc"];
	XCTAssertEqualObjects(formatted, @"abc");
}

- (void)testFormattedStringUsesTheSchemaFieldsScale {
	RptqStoreContext *context = [self inMemoryContext];
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *field = [self queryFieldNamed:@"Amount" tableName:@"Invoice" context:context document:document];
	field.databaseSchemaField.dataType = MADDataTypeDecimal;
	field.databaseSchemaField.decimals = 2;
	MADDataReferenceLabelDynamicDatasourceDouble *datasource = [[MADDataReferenceLabelDynamicDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	MADDocumentObjectDataReferenceLabelDynamic *reference = [self referenceForField:field context:context datasource:datasource];

	// The element's numeric format is the default (count 0), so the field's
	// DECIMAL(10,2) scale supplies the fraction digits instead of rounding to "102".
	XCTAssertEqualObjects([reference formattedStringForValue:@(101.5)], @"101.50");
}

- (void)testDynamicProviderResolvesRawValuesAndDistinguishesStatuses {
	RptqStoreContext *context = [self inMemoryContext];
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *field = [self queryFieldNamed:@"Amount" tableName:@"Invoice" context:context document:document];
	field.databaseSchemaField.dataType = MADDataTypeDecimal;
	field.databaseSchemaField.decimals = 2;
	MADDataReferenceLabelDynamicDatasourceDouble *datasource = [[MADDataReferenceLabelDynamicDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	MADDocumentObjectDataReferenceLabelDynamic *reference = [self referenceForField:field context:context datasource:datasource];
	id<MADValueProvider> provider = reference;

	XCTAssertTrue([(id)provider conformsToProtocol:@protocol(MADValueProvider)]);
	XCTAssertTrue((id)provider == (id)reference, @"the provider is the existing reference, not a wrapper");
	XCTAssertEqualObjects(reference.valueFieldKey, @"Invoice0.Amount");

	NSDecimalNumber *exact = [NSDecimalNumber decimalNumberWithString:@"9007199254740992.01"];
	datasource.rowData = @{ @"Invoice0.Amount": exact };
	NSError *error = nil;
	id rawValue = nil;
	MADValueResolutionStatus status = [provider resolveValueWithError:&error value:&rawValue];
	XCTAssertEqual(status, MADValueResolutionStatusValue);
	XCTAssertNil(error);
	XCTAssertTrue([rawValue isKindOfClass:[NSDecimalNumber class]]);
	XCTAssertTrue(rawValue == exact, @"the raw value is the datasource's exact decimal object");
	XCTAssertEqualObjects([provider formattedStringForValue:rawValue], @"9007199254740992.01");
	XCTAssertEqual(datasource.lastRowID, (NSUInteger)7);
	XCTAssertEqualObjects(datasource.lastColumnKey, @"Invoice0.Amount");
	XCTAssertEqual(datasource.columnReads, (NSUInteger)1);
	XCTAssertEqual(datasource.rowReads, (NSUInteger)0);

	field.databaseSchemaField.dataType = MADDataTypeInteger;
	field.databaseSchemaField.decimals = 0;
	datasource.rowData = @{ @"Invoice0.Amount": @0 };
	rawValue = nil;
	status = [provider resolveValueWithError:&error value:&rawValue];
	XCTAssertEqual(status, MADValueResolutionStatusValue);
	XCTAssertEqualObjects(rawValue, @0);
	XCTAssertEqualObjects([provider formattedStringForValue:rawValue], @"0");

	field.databaseSchemaField.dataType = MADDataTypeString;
	datasource.rowData = @{ @"Invoice0.Amount": @"" };
	rawValue = nil;
	status = [provider resolveValueWithError:&error value:&rawValue];
	XCTAssertEqual(status, MADValueResolutionStatusValue);
	XCTAssertEqualObjects(rawValue, @"");
	XCTAssertEqualObjects([provider formattedStringForValue:rawValue], @"");

	datasource.rowData = @{ @"Invoice0.Amount": [NSNull null] };
	rawValue = @"sentinel";
	error = nil;
	status = [provider resolveValueWithError:&error value:&rawValue];
	XCTAssertEqual(status, MADValueResolutionStatusNull);
	XCTAssertEqualObjects(rawValue, [NSNull null]);
	XCTAssertNil(error);
	XCTAssertEqualObjects([provider formattedStringForValue:rawValue], @"");

	datasource.rowData = nil;
	rawValue = @"sentinel";
	error = nil;
	status = [provider resolveValueWithError:&error value:&rawValue];
	XCTAssertEqual(status, MADValueResolutionStatusAbsent);
	XCTAssertNil(rawValue);
	XCTAssertNil(error);

	datasource.rowData = @{ @"other": @"x" };
	rawValue = @"sentinel";
	status = [provider resolveValueWithError:&error value:&rawValue];
	XCTAssertEqual(status, MADValueResolutionStatusAbsent);
	XCTAssertNil(rawValue);

	NSError *readError = [NSError errorWithDomain:@"MADProviderTestRead" code:77 userInfo:@{
		NSLocalizedDescriptionKey: @"read failed" }];
	datasource.rowError = readError;
	datasource.rowData = @{ @"Invoice0.Amount": @"ignored" };
	rawValue = @"sentinel";
	error = nil;
	status = [provider resolveValueWithError:&error value:&rawValue];
	XCTAssertEqual(status, MADValueResolutionStatusFailure);
	XCTAssertNil(rawValue);
	XCTAssertEqualObjects(error, readError);
	XCTAssertEqual(datasource.rowReads, (NSUInteger)0);
}

- (void)testDynamicProviderUsesExplicitOutputKeyAndNeverFallsBack {
	RptqStoreContext *context = [self inMemoryContext];
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *field = [self queryFieldNamed:@"Name" tableName:@"Invoice" context:context document:document];
	field.outputKey = @"explicit_name";
	MADDataReferenceLabelDynamicDatasourceDouble *datasource = [[MADDataReferenceLabelDynamicDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	MADDocumentObjectDataReferenceLabelDynamic *reference = [self referenceForField:field context:context datasource:datasource];
	id<MADValueProvider> provider = reference;

	datasource.rowData = @{ @"explicit_name": @"Composed", @"Invoice0.Name": @"Alias" };
	NSError *error = nil;
	id rawValue = nil;
	MADValueResolutionStatus status = [provider resolveValueWithError:&error value:&rawValue];
	XCTAssertEqual(status, MADValueResolutionStatusValue);
	XCTAssertEqualObjects(rawValue, @"Composed");
	XCTAssertEqualObjects(datasource.lastColumnKey, @"explicit_name");
	XCTAssertEqual(datasource.columnReads, (NSUInteger)1);
	XCTAssertEqual(datasource.rowReads, (NSUInteger)0);

	datasource.rowData = @{ @"Invoice0.Name": @"Alias" };
	rawValue = @"sentinel";
	status = [provider resolveValueWithError:&error value:&rawValue];
	XCTAssertEqual(status, MADValueResolutionStatusAbsent,
				   @"a missing explicit key does not read another column");
	XCTAssertNil(rawValue);
	XCTAssertEqualObjects(datasource.lastColumnKey, @"explicit_name");
	XCTAssertEqual(datasource.columnReads, (NSUInteger)2);
	XCTAssertEqual(datasource.rowReads, (NSUInteger)0);
}

- (void)testDynamicProviderPreservesUnicodeDateAndSecondLocaleFormatting {
	RptqStoreContext *context = [self inMemoryContext];
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	MADDataReferenceLabelDynamicDatasourceDouble *datasource = [[MADDataReferenceLabelDynamicDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];

	RptqQueryField *nameField = [self queryFieldNamed:@"Name" tableName:@"Invoice" context:context document:document];
	MADDocumentObjectDataReferenceLabelDynamic *nameReference = [self referenceForField:nameField context:context datasource:datasource];
	datasource.rowData = @{ @"Invoice0.Name": @"Café — 日本" };
	NSError *error = nil;
	id raw = nil;
	XCTAssertEqual([nameReference resolveValueWithError:&error value:&raw], MADValueResolutionStatusValue);
	XCTAssertEqualObjects(raw, @"Café — 日本");
	XCTAssertEqualObjects([nameReference formattedStringForValue:raw], @"Café — 日本");

	RptqQueryField *dateField = [self queryFieldNamed:@"Created" tableName:@"Invoice" context:context document:document];
	dateField.databaseSchemaField.dataType = MADDataTypeDate;
	dateField.databaseSchemaField.decimals = 0;
	MADDocumentObjectDataReferenceLabelDynamic *dateReference = [self referenceForField:dateField context:context datasource:datasource];
	datasource.rowData = @{ @"Invoice0.Created": @1700000000 };
	raw = nil;
	XCTAssertEqual([dateReference resolveValueWithError:&error value:&raw], MADValueResolutionStatusValue);
	XCTAssertTrue([raw isKindOfClass:[NSNumber class]] && [(NSNumber *)raw longLongValue] == 1700000000);
	RptqDocumentElementLabelDataField *dateElement = (RptqDocumentElementLabelDataField *)dateReference.item;
	NSString *directDate = [dateElement formattedString:MADDataTypeDate
											   forValue:raw
											   decimals:dateField.databaseSchemaField.decimals];
	XCTAssertEqualObjects([dateReference formattedStringForValue:raw], directDate);
	XCTAssertGreaterThan(directDate.length, 0u);

	RptqQueryField *amountField = [self queryFieldNamed:@"Amount" tableName:@"Invoice" context:context document:document];
	amountField.databaseSchemaField.dataType = MADDataTypeNumber;
	amountField.databaseSchemaField.decimals = 2;
	MADDocumentObjectDataReferenceLabelDynamic *amountReference = [self referenceForField:amountField context:context datasource:datasource];
	RptqDocumentElementLabelDataField *amountElement = (RptqDocumentElementLabelDataField *)amountReference.item;
	XCTAssertNotNil(amountElement.numericFormat);
	if (amountElement.numericFormat == nil) return;
	amountElement.numericFormat.enabled = YES;
	amountElement.numericFormat.decimalCount = 2;
	amountElement.numericFormat.locale = [NSLocale localeWithLocaleIdentifier:@"de_DE"];
	NSString *german = [amountReference formattedStringForValue:@1234.5];
	NSString *directGerman = [amountElement formattedString:MADDataTypeNumber
												   forValue:@1234.5
												   decimals:amountField.databaseSchemaField.decimals];
	XCTAssertEqualObjects(german, directGerman);
	amountElement.numericFormat.locale = [NSLocale localeWithLocaleIdentifier:@"en_US"];
	NSString *english = [amountReference formattedStringForValue:@1234.5];
	XCTAssertGreaterThan(german.length, 0u);
	XCTAssertGreaterThan(english.length, 0u);
	XCTAssertFalse([german isEqualToString:english]);
}

- (void)testDynamicTextSnapshotsLifetimeAndFailureContext {
	RptqStoreContext *context = [self inMemoryContext];
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *field = [self queryFieldNamed:@"Name" tableName:@"Invoice" context:context document:document];
	MADDataReferenceLabelDynamicDatasourceDouble *datasource = [[MADDataReferenceLabelDynamicDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	datasource.rowData = @{ @"Invoice0.Name": @"First" };

	MADDocumentObjectDataReferenceLabelDynamic *firstReference = [self referenceForField:field context:context datasource:datasource];
	MADPrintPageElement *first = [MADPrintPageElement newDocumentObject:firstReference];
	XCTAssertEqualObjects(NSStringFromClass([first class]), @"MADPrintPageElementTextDynamic");
	XCTAssertEqualObjects([(MADPrintPageElementText *)first text], @"First");
	XCTAssertNil(first.renderError);
	XCTAssertEqual(datasource.columnReads, (NSUInteger)1);
	XCTAssertEqual(datasource.rowReads, (NSUInteger)0);

	datasource.rowData = @{ @"Invoice0.Name": @"Second" };
#if TARGET_OS_OSX
	NSImage *canvas = [[NSImage alloc] initWithSize:NSMakeSize(60.0, 20.0)];
	[canvas lockFocus];
	[first drawInRect:CGRectMake(0.0, 0.0, 60.0, 20.0)];
	[first drawInRect:CGRectMake(0.0, 0.0, 60.0, 20.0)];
	[canvas unlockFocus];
	XCTAssertNotNil(canvas);
#else
	UIGraphicsBeginImageContextWithOptions(CGSizeMake(60.0, 20.0), NO, 1.0);
	[first drawInRect:CGRectMake(0.0, 0.0, 60.0, 20.0)];
	[first drawInRect:CGRectMake(0.0, 0.0, 60.0, 20.0)];
	UIImage *canvas = UIGraphicsGetImageFromCurrentImageContext();
	UIGraphicsEndImageContext();
	XCTAssertNotNil(canvas);
#endif
	XCTAssertEqualObjects([(MADPrintPageElementText *)first text], @"First");
	XCTAssertEqual(datasource.columnReads, (NSUInteger)1);
	XCTAssertEqual(datasource.rowReads, (NSUInteger)0);

	MADDocumentObjectDataReferenceLabelDynamic *secondReference = [self referenceForField:field context:context datasource:datasource];
	MADPrintPageElement *second = [MADPrintPageElement newDocumentObject:secondReference];
	XCTAssertEqualObjects([(MADPrintPageElementText *)second text], @"Second");
	XCTAssertEqualObjects([(MADPrintPageElementText *)first text], @"First");

	MADDataReferenceLabelDynamicDatasourceDouble *datasourceA = [[MADDataReferenceLabelDynamicDatasourceDouble alloc] init];
	datasourceA.database = [MADMock mockDatabase];
	datasourceA.rowData = @{ @"Invoice0.Name": @"Thread A" };
	MADDataReferenceLabelDynamicDatasourceDouble *datasourceB = [[MADDataReferenceLabelDynamicDatasourceDouble alloc] init];
	datasourceB.database = [MADMock mockDatabase];
	datasourceB.rowData = @{ @"Invoice0.Name": @"Thread B" };
	MADDocumentObjectDataReferenceLabelDynamic *referenceA = [self referenceForField:field context:context datasource:datasourceA];
	MADDocumentObjectDataReferenceLabelDynamic *referenceB = [self referenceForField:field context:context datasource:datasourceB];
	__block BOOL matchesA = NO;
	__block BOOL matchesB = NO;
	dispatch_apply(2, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^(size_t index) {
		@autoreleasepool {
			if (index == 0) {
				MADPrintPageElement *element = [MADPrintPageElement newDocumentObject:referenceA];
				matchesA = [((MADPrintPageElementText *)element).text isEqualToString:@"Thread A"];
			} else {
				MADPrintPageElement *element = [MADPrintPageElement newDocumentObject:referenceB];
				matchesB = [((MADPrintPageElementText *)element).text isEqualToString:@"Thread B"];
			}
		}
	});
	XCTAssertTrue(matchesA && matchesB);

	NSError *readError = [NSError errorWithDomain:@"MADProviderTestRead" code:88 userInfo:@{
		NSLocalizedDescriptionKey: @"row read failed" }];
	datasource.rowError = readError;
	MADDocumentObjectDataReferenceLabelDynamic *failingReference = [self referenceForField:field context:context datasource:datasource];
	MADPrintPageElement *failing = [MADPrintPageElement newDocumentObject:failingReference];
	XCTAssertEqualObjects([(MADPrintPageElementText *)failing text], @"");
	XCTAssertNotNil(failing.renderError);
	XCTAssertEqualObjects(failing.renderError.domain, MADReportRenderErrorDomain);
	XCTAssertEqual(failing.renderError.code, MADReportRenderErrorPageBuildFailed);
	XCTAssertEqualObjects(failing.renderError.userInfo[NSUnderlyingErrorKey], readError);
	XCTAssertEqualObjects(failing.renderError.userInfo[MADReportRenderAggregateFieldErrorKey], @"Invoice0.Name");
	XCTAssertEqualObjects(failing.renderError.userInfo[MADReportRenderOperationErrorKey], @"data");
	XCTAssertEqualObjects(failing.renderError.userInfo[MADReportRenderPageIndexErrorKey], @1);
	XCTAssertEqualObjects(failing.renderError.userInfo[MADReportRenderElementIdentifierErrorKey],
						 @(failingReference.item.identifier));
}

- (void)testDynamicProviderTreatsUnresolvedFieldKeyAsAbsentWithoutRead {
	RptqStoreContext *context = [self inMemoryContext];
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *unboundField = [self queryFieldNamed:@"Name" tableName:@"Invoice" context:context document:document];
	MADDataReferenceLabelDynamicDatasourceDouble *datasource = [[MADDataReferenceLabelDynamicDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	datasource.strictColumnKey = YES;
	datasource.rowData = @{ @"Invoice0.Name": @"Should not be read" };

	MADDocumentObjectDataReferenceLabelDynamic *missingField =
		[self referenceForField:nil context:context datasource:datasource];
	id<MADValueProvider> provider = missingField;
	NSError *error = nil;
	id rawValue = @"sentinel";
	MADValueResolutionStatus status = [provider resolveValueWithError:&error value:&rawValue];
	XCTAssertEqual(status, MADValueResolutionStatusAbsent);
	XCTAssertNil(error);
	XCTAssertNil(rawValue);
	XCTAssertEqual(datasource.columnReads, (NSUInteger)0);
	XCTAssertEqual(datasource.invalidColumnReads, (NSUInteger)0);
	XCTAssertEqual(datasource.rowReads, (NSUInteger)0);

	RptqQueryField *emptyNameField = [self queryFieldNamed:@"" tableName:@"Invoice" context:context document:document];
	MADDocumentObjectDataReferenceLabelDynamic *emptyKeyReference =
		[self referenceForField:emptyNameField context:context datasource:datasource];
	XCTAssertEqual(emptyKeyReference.fieldKey.length, (NSUInteger)0);
	error = nil;
	rawValue = @"sentinel";
	status = [emptyKeyReference resolveValueWithError:&error value:&rawValue];
	XCTAssertEqual(status, MADValueResolutionStatusAbsent);
	XCTAssertNil(error);
	XCTAssertNil(rawValue);
	XCTAssertEqual(datasource.columnReads, (NSUInteger)0);
	XCTAssertEqual(datasource.invalidColumnReads, (NSUInteger)0);

	datasource.strictColumnKey = NO;
	datasource.rowError = nil;
	datasource.rowData = @{ @"Invoice0.Name": @"Alias" };
	unboundField.outputKey = @"explicit_missing";
	MADDocumentObjectDataReferenceLabelDynamic *explicit =
		[self referenceForField:unboundField context:context datasource:datasource];
	error = nil;
	status = [explicit resolveValueWithError:&error value:&rawValue];
	XCTAssertEqual(status, MADValueResolutionStatusAbsent);
	XCTAssertNil(error);
	XCTAssertEqual(datasource.columnReads, (NSUInteger)1);
	XCTAssertEqualObjects(datasource.lastColumnKey, @"explicit_missing");

	NSError *readError = [NSError errorWithDomain:@"MADProviderTestRead" code:91 userInfo:@{
		NSLocalizedDescriptionKey: @"strict read failed" }];
	datasource.rowError = readError;
	error = nil;
	rawValue = @"sentinel";
	status = [explicit resolveValueWithError:&error value:&rawValue];
	XCTAssertEqual(status, MADValueResolutionStatusFailure);
	XCTAssertEqualObjects(error, readError);
	XCTAssertNil(rawValue);

	datasource.rowError = nil;
	RptqQueryField *boundField = [self queryFieldNamed:@"Amount" tableName:@"Invoice" context:context document:document];
	boundField.databaseSchemaField.dataType = MADDataTypeDecimal;
	boundField.databaseSchemaField.decimals = 2;
	MADDocumentObjectDataReferenceLabelDynamic *bound = [self referenceForField:boundField context:context datasource:datasource];
	datasource.rowData = @{ @"Invoice0.Amount": [NSNull null] };
	error = nil;
	rawValue = nil;
	status = [bound resolveValueWithError:&error value:&rawValue];
	XCTAssertEqual(status, MADValueResolutionStatusNull);
	XCTAssertEqualObjects(rawValue, [NSNull null]);
	datasource.rowData = @{ @"Invoice0.Amount": @0 };
	error = nil;
	rawValue = nil;
	status = [bound resolveValueWithError:&error value:&rawValue];
	XCTAssertEqual(status, MADValueResolutionStatusValue);
	XCTAssertEqualObjects(rawValue, @0);
}


#pragma mark - Exact decimal proof

- (MADDataTableFast *)tableWithDecimalColumnNamed:(NSString *)identifier precision:(int32_t)precision {
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId: 7711];
	MADDataColumn *column = [[MADDataColumn alloc] initWithIdentifier: identifier];
	column.fieldName = identifier;
	column.type = MADDataTypeDecimal;
	column.dataPercision = precision;
	[table addColumn: column];
	return table;
}

- (void)testResolvedDataTypeProvesExactDecimalFromResultColumnMetadata {
	RptqStoreContext *context = [self inMemoryContext];
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext: context];
	RptqQueryField *field = [self queryFieldNamed: @"Amount" tableName: @"Invoice" context: context document: document];
	field.databaseSchemaField.dataType = MADDataTypeNumber;
	field.databaseSchemaField.decimals = 4;
	MADDataReferenceLabelDynamicDatasourceDouble *datasource = [[MADDataReferenceLabelDynamicDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	datasource.dataTable = [self tableWithDecimalColumnNamed: @"Invoice0.Amount" precision: 4];
	MADDocumentObjectDataReferenceLabelDynamic *reference = [self referenceForField: field context: context datasource: datasource];
	XCTAssertEqualObjects(reference.fieldKey, @"Invoice0.Amount");
	XCTAssertEqual([reference resolvedDataTypeForQueryField: field fieldKey: @"Invoice0.Amount"], MADDataTypeDecimal,
				   @"a Decimal result column proves the stale legacy Number schema mapping");

	// Scale is preserved, negatives keep their sign, and the final fractional digit survives.
	XCTAssertEqualObjects([reference formattedStringForValue: @"12345678901234.5678"], @"12345678901234.5678");
	XCTAssertEqualObjects([reference formattedStringForValue: @"-0.0001"], @"-0.0001");
	XCTAssertEqualObjects([reference formattedStringForValue: @"0.0000"], @"0.0000");
	XCTAssertEqualObjects([reference formattedStringForValue: @"1234567890123456789012345678901234.5678"],
						 @"1234567890123456789012345678901234.5678");

	// SQL NULL remains NULL at resolution, never zero or an empty string.
	datasource.rowData = @{ @"Invoice0.Amount": [NSNull null] };
	NSError *error = nil;
	id raw = nil;
	XCTAssertEqual([reference resolveValueWithError: &error value: &raw], MADValueResolutionStatusNull);
	XCTAssertEqualObjects(raw, [NSNull null]);

	// A Number result column is a legacy approximate value and stays Number.
	MADDataTableFast *approximate = [[MADDataTableFast alloc] initWithId: 7712];
	MADDataColumn *numberColumn = [[MADDataColumn alloc] initWithIdentifier: @"Invoice0.Amount"];
	numberColumn.fieldName = numberColumn.identifier;
	numberColumn.type = MADDataTypeNumber;
	[approximate addColumn: numberColumn];
	datasource.dataTable = approximate;
	XCTAssertEqual([reference resolvedDataTypeForQueryField: field fieldKey: @"Invoice0.Amount"], MADDataTypeNumber);

	// An explicit Decimal schema stays Decimal even with no result-table proof.
	field.databaseSchemaField.dataType = MADDataTypeDecimal;
	datasource.dataTable = nil;
	XCTAssertEqual([reference resolvedDataTypeForQueryField: field fieldKey: @"Invoice0.Amount"], MADDataTypeDecimal);
	XCTAssertEqual([reference resolvedDataTypeForQueryField: nil fieldKey: @"Invoice0.Amount"], MADDataTypeUnknown);
}
@end
