//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADDocumentObjectDataReferenceLabelDynamicTests.m
//  Linux/Tests
//
//  Ported from MAD/MADTests/MADDocumentObjectDataReferenceLabelDynamicTests.m:
//  MADDocumentObjectDataReferenceLabelDynamic, the handle over a data label.
//  Its fieldKey is the qualified name built from the referenced query field's
//  table alias and schema field name via the datasource's database;
//  formattedStringForValue: reads the value using the schema field's data type.
//
//  The datasource is consulted through its `database` property only, so the
//  double below returns a MADMock database (queryKey:table: -> "<table>.<field>")
//  and empty answers for everything else; the mock is the portable half of
//  MADMock (Tests/Support/MADMock.h).  The store is a real SQLite file under a
//  per-test temp directory, as in the Xcode suite.
//

#import "MADTestSupport.h"
#import <Foundation/NSDecimalNumber.h>

#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseField.h>
#import <MADFoundation/MADDataType.h>

#import "MADMock.h"
#import <MAD/MADDocumentObjectDataReference.h>
#import <MAD/MADValueProvider.h>
#import <MAD/MADPrintPageRendererDataSource.h>
#import <MAD/MADStore.h>
#import <MAD/RptqStoreContext.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqQueryTable.h>
#import <MAD/RptqQueryTable+Extras.h>
#import <MAD/RptqQueryField.h>
#import <MAD/RptqQueryField+Extras.h>
#import <MAD/RptqDatabaseSchemaField.h>
#import <MAD/RptqDatabaseSchemaField+Extras.h>
#import <MAD/RptqDatabaseSchemaTable.h>
#import <MAD/RptqDatabaseSchemaTable+Extras.h>
#import <MAD/RptqDocumentElementLabelDataField.h>
#import <MAD/RptqDocumentElement+Extras.h>

// The smallest datasource the reference actually asks questions of: `database` plus
// configured selected-column answers and read counters.
@interface MADDataReferenceLabelDynamicDatasourceDouble : NSObject <MADPrintPageRendererDataSourceProtocol>
@property (nonatomic, strong) MADDatabase *database;
@property (nonatomic, strong) MADDataTableFast *dataTable;
@property (nonatomic, strong) MADReportFormatter *reportFormatter;
@property (nonatomic, strong) NSDictionary *rowData;
@property (nonatomic, strong) NSError *rowError;
@property (nonatomic, assign) NSUInteger columnReads;
@property (nonatomic, assign) NSUInteger rowReads;
@property (nonatomic, assign) NSUInteger invalidColumnReads;
@property (nonatomic, copy) NSString *lastColumnKey;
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
- (NSDictionary *)dataForRow:(__unused NSUInteger)rowID
					  column:(NSString *)columnKey
					   error:(NSError * __autoreleasing *)error {
	self.columnReads++;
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

// A query field wired the way the document model expects: schema field -> schema
// table -> query table -> query field.
static RptqQueryField *queryFieldNamed(NSString *name, NSString *tableName,
									   RptqStoreContext *context, RptqDocument *document) {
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

static MADDocumentObjectDataReferenceLabelDynamic *referenceForField(RptqQueryField *field,
																	 RptqStoreContext *context,
																	 id <MADPrintPageRendererDataSourceProtocol> datasource) {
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

static void testFactoryReturnsLabelDynamicReference(void) {
	RptqStoreContext *context = inMemoryContext();
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *field = queryFieldNamed(@"Name", @"Invoice", context, document);

	MADDocumentObjectDataReferenceLabelDynamic *reference = referenceForField(field, context, nil);

	MAD_PASS_EQUAL(NSStringFromClass([reference class]), @"MADDocumentObjectDataReferenceLabelDynamic",
				   "the factory returns the dynamic-label reference");
	MAD_PASS(reference.type == MADPrintPageElementTypeLabelDynamic, "the reference reads the element's type");
}

static void testFieldKeyQualifiesTheFieldWithTheTableAlias(void) {
	RptqStoreContext *context = inMemoryContext();
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *field = queryFieldNamed(@"Name", @"Invoice", context, document);
	MADDataReferenceLabelDynamicDatasourceDouble *datasource = [[MADDataReferenceLabelDynamicDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];

	MADDocumentObjectDataReferenceLabelDynamic *reference = referenceForField(field, context, datasource);

	// The first table keeps dropIndex 0, so the alias is the table name plus "0".
	MAD_PASS_EQUAL(reference.fieldKey, @"Invoice0.Name", "the field key qualifies the field with the table alias");
}

static void testFieldKeyIsNilWithoutADatasource(void) {
	RptqStoreContext *context = inMemoryContext();
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *field = queryFieldNamed(@"Name", @"Invoice", context, document);

	MADDocumentObjectDataReferenceLabelDynamic *reference = referenceForField(field, context, nil);

	MAD_PASS(reference.fieldKey == nil, "without a datasource there is no field key");
}

static void testFormattedStringUsesTheSchemaFieldType(void) {
	RptqStoreContext *context = inMemoryContext();
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *field = queryFieldNamed(@"Name", @"Invoice", context, document);
	MADDataReferenceLabelDynamicDatasourceDouble *datasource = [[MADDataReferenceLabelDynamicDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	MADDocumentObjectDataReferenceLabelDynamic *reference = referenceForField(field, context, datasource);

	NSString *formatted = [reference formattedStringForValue:@"abc"];
	MAD_PASS_EQUAL(formatted, @"abc", "the string formats through the schema field type");
}

static void testDynamicValueProviderResolvesTypedValuesOutputKeysAndErrors(void) {
	RptqStoreContext *context = inMemoryContext();
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *amountField = queryFieldNamed(@"Amount", @"Invoice", context, document);
	amountField.databaseSchemaField.dataType = MADDataTypeDecimal;
	amountField.databaseSchemaField.decimals = 2;
	MADDataReferenceLabelDynamicDatasourceDouble *datasource = [[MADDataReferenceLabelDynamicDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	MADDocumentObjectDataReferenceLabelDynamic *reference = referenceForField(amountField, context, datasource);
	id<MADValueProvider> provider = reference;
	MAD_PASS([(id)provider conformsToProtocol:@protocol(MADValueProvider)],
			 "the dynamic reference conforms to the value-provider protocol");

	NSDecimalNumber *exact = [NSDecimalNumber decimalNumberWithString:@"9007199254740992.01"];
	datasource.rowData = @{ @"Invoice0.Amount": exact };
	NSError *error = nil;
	id rawValue = nil;
	MADValueResolutionStatus status = [provider resolveValueWithError:&error value:&rawValue];
	MAD_PASS(status == MADValueResolutionStatusValue && error == nil, "the exact decimal resolves as a value");
	MAD_PASS(rawValue == exact, "the raw value is the datasource's exact decimal object");
	MAD_PASS_EQUAL([provider formattedStringForValue:rawValue], @"9007199254740992.01",
				   "presentation keeps the exact declared scale");
	MAD_PASS_EQUAL(datasource.lastColumnKey, @"Invoice0.Amount", "the key is the qualified column key");
	MAD_PASS(datasource.columnReads == 1 && datasource.rowReads == 0, "one selected read, no whole-row read");

	datasource.rowData = @{ @"Invoice0.Amount": [NSNull null] };
	rawValue = @"sentinel";
	status = [provider resolveValueWithError:&error value:&rawValue];
	MAD_PASS(status == MADValueResolutionStatusNull && [rawValue isEqual:[NSNull null]],
			 "NULL keeps its explicit null outcome and sentinel");
	datasource.rowData = @{ @"Invoice0.Amount": @0 };
	rawValue = nil;
	status = [provider resolveValueWithError:&error value:&rawValue];
	MAD_PASS(status == MADValueResolutionStatusValue && [rawValue isEqual:@0], "zero stays a value");
	datasource.rowData = @{ @"other": @"x" };
	rawValue = @"sentinel";
	status = [provider resolveValueWithError:&error value:&rawValue];
	MAD_PASS(status == MADValueResolutionStatusAbsent && rawValue == nil,
			 "a missing key is absent and clears the out value");

	// Explicit output key is final and never falls back to the alias key.
	amountField.outputKey = @"explicit_amount";
	MADDocumentObjectDataReferenceLabelDynamic *composed = referenceForField(amountField, context, datasource);
	datasource.rowData = @{ @"explicit_amount": @"10.50", @"Invoice0.Amount": @"999" };
	error = nil;
	rawValue = nil;
	status = [composed resolveValueWithError:&error value:&rawValue];
	MAD_PASS(status == MADValueResolutionStatusValue, "the explicit output key resolves");
	MAD_PASS_EQUAL(rawValue, @"10.50", "the explicit output key reads the composed column");
	MAD_PASS_EQUAL(datasource.lastColumnKey, @"explicit_amount", "no alias fallback is used");
	datasource.rowData = @{ @"Invoice0.Amount": @"Alias" };
	rawValue = @"sentinel";
	error = nil;
	status = [composed resolveValueWithError:&error value:&rawValue];
	MAD_PASS(status == MADValueResolutionStatusAbsent && rawValue == nil,
			 "a missing explicit key is absent, not the alias value");

	NSError *readError = [NSError errorWithDomain:@"MADProviderTestRead" code:77 userInfo:@{
		NSLocalizedDescriptionKey: @"read failed" }];
	datasource.rowError = readError;
	error = nil;
	rawValue = @"sentinel";
	status = [composed resolveValueWithError:&error value:&rawValue];
	MAD_PASS(status == MADValueResolutionStatusFailure && error == readError && rawValue == nil,
			 "a datasource error is a failure preserving the underlying error");
	MAD_PASS(datasource.rowReads == 0, "the failure path never falls back to a whole-row read");
}

static void testDynamicValueProviderMissingKeyNeverReachesStrictDatasource(void) {
	RptqStoreContext *context = inMemoryContext();
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	MADDataReferenceLabelDynamicDatasourceDouble *datasource = [[MADDataReferenceLabelDynamicDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	datasource.strictColumnKey = YES;
	datasource.rowData = @{ @"Invoice0.Name": @"Should not be read" };

	MADDocumentObjectDataReferenceLabelDynamic *missingField = referenceForField(nil, context, datasource);
	id<MADValueProvider> provider = missingField;
	NSError *error = nil;
	id rawValue = @"sentinel";
	MADValueResolutionStatus status = [provider resolveValueWithError:&error value:&rawValue];
	MAD_PASS(status == MADValueResolutionStatusAbsent && error == nil && rawValue == nil,
			 "an unresolved field is absent without an error");
	MAD_PASS(datasource.columnReads == 0 && datasource.rowReads == 0 && datasource.invalidColumnReads == 0,
			 "a nil resolved key never reaches a strict datasource");

	RptqQueryField *emptyName = queryFieldNamed(@"", @"Invoice", context, document);
	MADDocumentObjectDataReferenceLabelDynamic *emptyReference = referenceForField(emptyName, context, datasource);
	MAD_PASS(emptyReference.fieldKey.length == 0, "an empty schema name resolves an empty key");
	error = nil;
	rawValue = @"sentinel";
	status = [emptyReference resolveValueWithError:&error value:&rawValue];
	MAD_PASS(status == MADValueResolutionStatusAbsent && error == nil && rawValue == nil,
			 "an empty resolved key is absent without an error");
	MAD_PASS(datasource.columnReads == 0 && datasource.invalidColumnReads == 0,
			 "an empty resolved key never reaches a strict datasource");
}

MAD_TEST_MAIN("MADDocumentObjectDataReferenceLabelDynamicTests",
	MAD_TEST(testFactoryReturnsLabelDynamicReference),
	MAD_TEST(testFieldKeyQualifiesTheFieldWithTheTableAlias),
	MAD_TEST(testFieldKeyIsNilWithoutADatasource),
	MAD_TEST(testFormattedStringUsesTheSchemaFieldType),
	MAD_TEST(testDynamicValueProviderResolvesTypedValuesOutputKeysAndErrors),
	MAD_TEST(testDynamicValueProviderMissingKeyNeverReachesStrictDatasource));
