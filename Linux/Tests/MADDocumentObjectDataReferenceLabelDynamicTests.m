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
#import <MADFoundation/MADDataColumn.h>
#import <MADSqlite3/MADDataTableFast.h>

#import "MADMock.h"
#import <MAD/MADDocumentObjectDataReference.h>
#import <MAD/MADDocumentObjectType.h>
#import <MAD/MADPrintPageElement.h>
#import <MAD/MADPrintPageElement+Constructor.h>
#import <MAD/MADPrintPageRendererDataSource.h>
#import <MAD/MADValueProvider.h>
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
#import <MAD/RptqNumericFormat.h>
#import <MAD/RptqDocumentElement+Extras.h>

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

static void testFieldKeyUsesTheComposedOutputKey(void) {
	RptqStoreContext *context = inMemoryContext();
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *field = queryFieldNamed(@"Amount", @"Invoice", context, document);
	// A composed document's root output field persists an explicit output key; the
	// composed result table is keyed by that, so the reference reads it directly and
	// needs no datasource (nor a source-table alias).
	field.outputKey = @"invoice_amount";

	MADDocumentObjectDataReferenceLabelDynamic *reference = referenceForField(field, context, nil);

	MAD_PASS_EQUAL(reference.fieldKey, @"invoice_amount", "a composed output field reads its output key directly");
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

static void testDynamicProviderResolvesRawValuesAndDistinguishesStatuses(void) {
	RptqStoreContext *context = inMemoryContext();
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *field = queryFieldNamed(@"Amount", @"Invoice", context, document);
	field.databaseSchemaField.dataType = MADDataTypeDecimal;
	field.databaseSchemaField.decimals = 2;
	MADDataReferenceLabelDynamicDatasourceDouble *datasource = [[MADDataReferenceLabelDynamicDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	MADDocumentObjectDataReferenceLabelDynamic *reference = referenceForField(field, context, datasource);
	id<MADValueProvider> provider = reference;

	MAD_PASS([(id)provider conformsToProtocol:@protocol(MADValueProvider)],
			 "the dynamic reference conforms to the value-provider protocol");
	MAD_PASS((id)provider == (id)reference, "the provider is the existing reference, not a wrapper");
	MAD_PASS([provider respondsToSelector:@selector(valueFieldKey)] &&
			 [reference.valueFieldKey isEqualToString:@"Invoice0.Amount"],
			 "the provider names the field key a failure should report");

	// Exact decimal: the raw object is the scaled decimal, not a double-rounded copy,
	// and formatting applies the schema field's declared scale.
	NSDecimalNumber *exact = [NSDecimalNumber decimalNumberWithString:@"9007199254740992.01"];
	datasource.rowData = @{ @"Invoice0.Amount": exact };
	NSError *error = nil;
	id rawValue = nil;
	MADValueResolutionStatus status = [provider resolveValueWithError:&error value:&rawValue];
	MAD_PASS(status == MADValueResolutionStatusValue, "the decimal resolves as a value");
	MAD_PASS(error == nil, "a successful resolution reports no error");
	MAD_PASS([rawValue isKindOfClass:[NSDecimalNumber class]], "the raw value stays an NSDecimalNumber");
	MAD_PASS(rawValue == exact,
			 "the raw value is the datasource's exact decimal object, not a rounded copy");
	MAD_PASS_EQUAL([provider formattedStringForValue:rawValue], @"9007199254740992.01",
				   "presentation keeps the exact scaled decimal");
	MAD_PASS(datasource.lastRowID == (NSUInteger)7, "the selected-column read uses the reference's detail row");
	MAD_PASS_EQUAL(datasource.lastColumnKey, @"Invoice0.Amount", "the selected-column read uses the resolved key");
	MAD_PASS(datasource.columnReads == (NSUInteger)1 && datasource.rowReads == 0,
			 "dynamic text makes one selected-column read and no whole-row read");

	// Zero is a value, distinct from absent or NULL.
	field.databaseSchemaField.dataType = MADDataTypeInteger;
	field.databaseSchemaField.decimals = 0;
	datasource.rowData = @{ @"Invoice0.Amount": @0 };
	rawValue = nil;
	error = nil;
	status = [provider resolveValueWithError:&error value:&rawValue];
	MAD_PASS(status == MADValueResolutionStatusValue, "zero resolves as a value");
	MAD_PASS([rawValue isKindOfClass:[NSNumber class]] && [(NSNumber *)rawValue longLongValue] == 0,
			 "zero stays the numeric zero object");
	MAD_PASS_EQUAL([provider formattedStringForValue:rawValue], @"0", "zero formats as 0");

	// An empty string is a value.
	field.databaseSchemaField.dataType = MADDataTypeString;
	datasource.rowData = @{ @"Invoice0.Amount": @"" };
	rawValue = nil;
	status = [provider resolveValueWithError:&error value:&rawValue];
	MAD_PASS(status == MADValueResolutionStatusValue, "an empty string resolves as a value");
	MAD_PASS_EQUAL(rawValue, @"", "an empty string stays empty");
	MAD_PASS_EQUAL([provider formattedStringForValue:rawValue], @"", "an empty string formats as empty");

	// An explicit SQL NULL arrives from the datasource as NSNull.
	datasource.rowData = @{ @"Invoice0.Amount": [NSNull null] };
	rawValue = @"sentinel";
	error = nil;
	status = [provider resolveValueWithError:&error value:&rawValue];
	MAD_PASS(status == MADValueResolutionStatusNull, "NSNull resolves as an explicit SQL NULL");
	MAD_PASS_EQUAL(rawValue, [NSNull null], "the NULL out value is the datasource's NSNull");
	MAD_PASS(error == nil, "NULL is not an error");
	MAD_PASS_EQUAL([provider formattedStringForValue:rawValue], @"", "NULL formats as empty text");

	// A missing row and a missing key are an absent value.
	datasource.rowData = nil;
	rawValue = @"sentinel";
	error = nil;
	status = [provider resolveValueWithError:&error value:&rawValue];
	MAD_PASS(status == MADValueResolutionStatusAbsent, "a missing row resolves as absent");
	MAD_PASS(rawValue == nil, "an absent value clears the out value");
	MAD_PASS(error == nil, "a missing row is not an error");

	datasource.rowData = @{ @"other": @"x" };
	rawValue = @"sentinel";
	status = [provider resolveValueWithError:&error value:&rawValue];
	MAD_PASS(status == MADValueResolutionStatusAbsent, "a row without the field key resolves as absent");
	MAD_PASS(rawValue == nil, "an absent key clears the out value");

	// A datasource failure keeps the underlying error and returns no value.
	NSError *readError = [NSError errorWithDomain:@"MADProviderTestRead" code:77 userInfo:@{
		NSLocalizedDescriptionKey: @"read failed" }];
	datasource.rowError = readError;
	datasource.rowData = @{ @"Invoice0.Amount": @"ignored" };
	rawValue = @"sentinel";
	error = nil;
	status = [provider resolveValueWithError:&error value:&rawValue];
	MAD_PASS(status == MADValueResolutionStatusFailure, "a datasource error resolves as failure");
	MAD_PASS(rawValue == nil, "a failed resolution returns no value");
	MAD_PASS_EQUAL(error, readError, "a failed resolution returns the underlying error");
	MAD_PASS(datasource.rowReads == 0, "the failure path never falls back to a whole-row read");
}

static void testDynamicProviderUsesExplicitOutputKeyAndNeverFallsBack(void) {
	RptqStoreContext *context = inMemoryContext();
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *field = queryFieldNamed(@"Name", @"Invoice", context, document);
	field.outputKey = @"explicit_name";
	MADDataReferenceLabelDynamicDatasourceDouble *datasource = [[MADDataReferenceLabelDynamicDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	MADDocumentObjectDataReferenceLabelDynamic *reference = referenceForField(field, context, datasource);
	id<MADValueProvider> provider = reference;

	datasource.rowData = @{ @"explicit_name": @"Composed", @"Invoice0.Name": @"Alias" };
	NSError *error = nil;
	id rawValue = nil;
	MADValueResolutionStatus status = [provider resolveValueWithError:&error value:&rawValue];
	MAD_PASS(status == MADValueResolutionStatusValue, "the explicit output key resolves");
	MAD_PASS_EQUAL(rawValue, @"Composed", "the explicit output key reads the composed column");
	MAD_PASS_EQUAL(datasource.lastColumnKey, @"explicit_name", "the read names the exact composed column");
	MAD_PASS(datasource.columnReads == 1 && datasource.rowReads == 0,
			 "no whole-row read accompanies the explicit key lookup");

	// The explicit key is final: a miss must not fall back to the alias key.
	datasource.rowData = @{ @"Invoice0.Name": @"Alias" };
	rawValue = @"sentinel";
	status = [provider resolveValueWithError:&error value:&rawValue];
	MAD_PASS(status == MADValueResolutionStatusAbsent, "a missing explicit key does not read another column");
	MAD_PASS(rawValue == nil, "the missing explicit key returns no alias value");
	MAD_PASS_EQUAL(datasource.lastColumnKey, @"explicit_name", "the alias key is never attempted");
	MAD_PASS(datasource.columnReads == 2 && datasource.rowReads == 0,
			 "the fallback trap saw only the explicit-key read");
}

static void testDynamicProviderPreservesUnicodeDateAndSecondLocaleFormatting(void) {
	RptqStoreContext *context = inMemoryContext();
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	MADDataReferenceLabelDynamicDatasourceDouble *datasource = [[MADDataReferenceLabelDynamicDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];

	RptqQueryField *nameField = queryFieldNamed(@"Name", @"Invoice", context, document);
	MADDocumentObjectDataReferenceLabelDynamic *nameReference = referenceForField(nameField, context, datasource);
	datasource.rowData = @{ @"Invoice0.Name": @"Café — 日本" };
	NSError *error = nil;
	id raw = nil;
	MADValueResolutionStatus status = [nameReference resolveValueWithError:&error value:&raw];
	MAD_PASS(status == MADValueResolutionStatusValue, "a Unicode string resolves");
	MAD_PASS_EQUAL(raw, @"Café — 日本", "the Unicode raw value survives verbatim");
	MAD_PASS_EQUAL([nameReference formattedStringForValue:raw], @"Café — 日本",
				   "the Unicode display text survives verbatim");

	RptqQueryField *dateField = queryFieldNamed(@"Created", @"Invoice", context, document);
	dateField.databaseSchemaField.dataType = MADDataTypeDate;
	dateField.databaseSchemaField.decimals = 0;
	MADDocumentObjectDataReferenceLabelDynamic *dateReference = referenceForField(dateField, context, datasource);
	datasource.rowData = @{ @"Invoice0.Created": @1700000000 };
	raw = nil;
	status = [dateReference resolveValueWithError:&error value:&raw];
	MAD_PASS(status == MADValueResolutionStatusValue, "a date resolves");
	MAD_PASS([raw isKindOfClass:[NSNumber class]] && [(NSNumber *)raw longLongValue] == 1700000000,
			 "the raw date object keeps the epoch value");
	RptqDocumentElementLabelDataField *dateElement = (RptqDocumentElementLabelDataField *)dateReference.item;
	NSString *directDate = [dateElement formattedString:MADDataTypeDate
											   forValue:raw
											   decimals:dateField.databaseSchemaField.decimals];
	MAD_PASS_EQUAL([dateReference formattedStringForValue:raw], directDate,
				   "date presentation uses the existing element formatting");
	MAD_PASS(directDate.length > 0, "the date formats to a nonempty display string");

	RptqQueryField *amountField = queryFieldNamed(@"Amount", @"Invoice", context, document);
	amountField.databaseSchemaField.dataType = MADDataTypeNumber;
	amountField.databaseSchemaField.decimals = 2;
	MADDocumentObjectDataReferenceLabelDynamic *amountReference = referenceForField(amountField, context, datasource);
	RptqDocumentElementLabelDataField *amountElement = (RptqDocumentElementLabelDataField *)amountReference.item;
	MAD_NEED(amountElement.numericFormat != nil, @"the label has a numeric format");
	if (amountElement.numericFormat == nil) return;
	amountElement.numericFormat.enabled = YES;
	amountElement.numericFormat.decimalCount = 2;
	amountElement.numericFormat.locale = [NSLocale localeWithLocaleIdentifier:@"de_DE"];
	NSString *german = [amountReference formattedStringForValue:@1234.5];
	NSString *directGerman = [amountElement formattedString:MADDataTypeNumber
												   forValue:@1234.5
												   decimals:amountField.databaseSchemaField.decimals];
	MAD_PASS_EQUAL(german, directGerman, "the second locale uses the element's existing formatting settings");
	amountElement.numericFormat.locale = [NSLocale localeWithLocaleIdentifier:@"en_US"];
	NSString *english = [amountReference formattedStringForValue:@1234.5];
	MAD_PASS(german.length > 0 && english.length > 0, "both locales format a nonempty value");
	MAD_PASS(![german isEqualToString:english],
			 "a second locale changes the presentation through the element's own settings");
}

static void testDynamicTextSnapshotsLifetimeAndFailureContext(void) {
	RptqStoreContext *context = inMemoryContext();
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *field = queryFieldNamed(@"Name", @"Invoice", context, document);
	MADDataReferenceLabelDynamicDatasourceDouble *datasource = [[MADDataReferenceLabelDynamicDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	datasource.rowData = @{ @"Invoice0.Name": @"First" };

	MADDocumentObjectDataReferenceLabelDynamic *firstReference = referenceForField(field, context, datasource);
	MADPrintPageElement *first = [MADPrintPageElement newDocumentObject:firstReference];
	MAD_PASS_EQUAL(NSStringFromClass([first class]), @"MADPrintPageElementTextDynamic",
				   "the factory builds the dynamic text element through the provider path");
	MAD_PASS_EQUAL([(MADPrintPageElementText *)first text], @"First", "the dynamic element resolves its row");
	MAD_PASS(first.renderError == nil, "a good row has no render error");
	MAD_PASS(datasource.columnReads == 1 && datasource.rowReads == 0,
			 "building the dynamic element performs one selected-column read");

	// The built element is a snapshot: a later row value and repeated draws do not
	// change it or read again.
	datasource.rowData = @{ @"Invoice0.Name": @"Second" };
	[first drawInRect:CGRectMake(0.0, 0.0, 40.0, 12.0)];
	[first drawInRect:CGRectMake(0.0, 0.0, 40.0, 12.0)];
	MAD_PASS_EQUAL([(MADPrintPageElementText *)first text], @"First",
				   "drawing never re-resolves an already built line");
	MAD_PASS(datasource.columnReads == 1, "repeated draws never query the datasource again");

	// A separate render observes its own snapshot.
	MADDocumentObjectDataReferenceLabelDynamic *secondReference = referenceForField(field, context, datasource);
	MADPrintPageElement *second = [MADPrintPageElement newDocumentObject:secondReference];
	MAD_PASS_EQUAL([(MADPrintPageElementText *)second text], @"Second",
				   "a subsequent render observes the changed row");
	MAD_PASS_EQUAL([(MADPrintPageElementText *)first text], @"First",
				   "the earlier line keeps its own snapshot");

	// Independent contexts do not share mutable state.
	MADDataReferenceLabelDynamicDatasourceDouble *datasourceA = [[MADDataReferenceLabelDynamicDatasourceDouble alloc] init];
	datasourceA.database = [MADMock mockDatabase];
	datasourceA.rowData = @{ @"Invoice0.Name": @"Thread A" };
	MADDataReferenceLabelDynamicDatasourceDouble *datasourceB = [[MADDataReferenceLabelDynamicDatasourceDouble alloc] init];
	datasourceB.database = [MADMock mockDatabase];
	datasourceB.rowData = @{ @"Invoice0.Name": @"Thread B" };
	MADDocumentObjectDataReferenceLabelDynamic *referenceA = referenceForField(field, context, datasourceA);
	MADDocumentObjectDataReferenceLabelDynamic *referenceB = referenceForField(field, context, datasourceB);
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
	MAD_PASS(matchesA && matchesB, "independent concurrent contexts resolve only their own values");

	// A datasource failure becomes the element's renderError with full context.
	NSError *readError = [NSError errorWithDomain:@"MADProviderTestRead" code:88 userInfo:@{
		NSLocalizedDescriptionKey: @"row read failed" }];
	datasource.rowError = readError;
	MADDocumentObjectDataReferenceLabelDynamic *failingReference = referenceForField(field, context, datasource);
	MADPrintPageElement *failing = [MADPrintPageElement newDocumentObject:failingReference];
	MAD_PASS_EQUAL([(MADPrintPageElementText *)failing text], @"", "a failed element stays empty");
	MAD_PASS(failing.renderError != nil, "a failed element carries a render error");
	MAD_PASS_EQUAL(failing.renderError.domain, MADReportRenderErrorDomain, "the failure uses the render domain");
	MAD_PASS(failing.renderError.code == MADReportRenderErrorPageBuildFailed, "the failure is a page build error");
	MAD_PASS_EQUAL(failing.renderError.userInfo[NSUnderlyingErrorKey], readError,
				   "the underlying datasource error is preserved");
	MAD_PASS_EQUAL(failing.renderError.userInfo[MADReportRenderAggregateFieldErrorKey], @"Invoice0.Name",
				   "the failure names the field");
	MAD_PASS_EQUAL(failing.renderError.userInfo[MADReportRenderOperationErrorKey], @"data",
				   "the failure names the data operation");
	MAD_PASS_EQUAL(failing.renderError.userInfo[MADReportRenderPageIndexErrorKey], @1,
				   "the failure names the page");
	MAD_PASS_EQUAL(failing.renderError.userInfo[MADReportRenderElementIdentifierErrorKey],
				   @(failingReference.item.identifier), "the failure names the element");
}

static void testDynamicProviderTreatsUnresolvedFieldKeyAsAbsentWithoutRead(void) {
	RptqStoreContext *context = inMemoryContext();
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *unboundField = queryFieldNamed(@"Name", @"Invoice", context, document);
	MADDataReferenceLabelDynamicDatasourceDouble *datasource = [[MADDataReferenceLabelDynamicDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	datasource.strictColumnKey = YES;
	datasource.rowData = @{ @"Invoice0.Name": @"Should not be read" };

	// A reference with no query field resolves no field key at all.
	MADDocumentObjectDataReferenceLabelDynamic *missingField =
		referenceForField(nil, context, datasource);
	id<MADValueProvider> provider = missingField;
	NSError *error = nil;
	id rawValue = @"sentinel";
	MADValueResolutionStatus status = [provider resolveValueWithError:&error value:&rawValue];
	MAD_PASS(status == MADValueResolutionStatusAbsent,
			 "an unresolved field is absent, not a datasource failure");
	MAD_PASS(error == nil, "an unresolved field is not an error");
	MAD_PASS(rawValue == nil, "an absent unresolved field clears the out value");
	MAD_PASS(datasource.columnReads == 0 && datasource.invalidColumnReads == 0,
			 "a nil resolved key performs no column read at all");
	MAD_PASS(datasource.rowReads == 0, "a nil resolved key performs no whole-row read");

	// An empty schema-field name resolves to an empty key via the shared resolver.
	RptqQueryField *emptyNameField = queryFieldNamed(@"", @"Invoice", context, document);
	MADDocumentObjectDataReferenceLabelDynamic *emptyKeyReference =
		referenceForField(emptyNameField, context, datasource);
	MAD_PASS(emptyKeyReference.fieldKey.length == 0, "the empty schema name resolves no key");
	error = nil;
	rawValue = @"sentinel";
	status = [emptyKeyReference resolveValueWithError:&error value:&rawValue];
	MAD_PASS(status == MADValueResolutionStatusAbsent,
			 "an empty resolved key is absent, not a datasource failure");
	MAD_PASS(error == nil, "an empty resolved key is not an error");
	MAD_PASS(rawValue == nil, "an absent empty key clears the out value");
	MAD_PASS(datasource.columnReads == 0 && datasource.invalidColumnReads == 0,
			 "an empty resolved key never reaches the datasource");

	// A nonempty explicit output key still reaches the datasource and a missing
	// column is absent without falling back or failing.
	datasource.strictColumnKey = NO;
	datasource.rowError = nil;
	datasource.rowData = @{ @"Invoice0.Name": @"Alias" };
	unboundField.outputKey = @"explicit_missing";
	MADDocumentObjectDataReferenceLabelDynamic *explicit =
		referenceForField(unboundField, context, datasource);
	error = nil;
	status = [explicit resolveValueWithError:&error value:&rawValue];
	MAD_PASS(status == MADValueResolutionStatusAbsent,
			 "an explicit output-key miss remains absent");
	MAD_PASS(error == nil, "an explicit output-key miss is not an error");
	MAD_PASS(datasource.columnReads == 1 && datasource.invalidColumnReads == 0,
			 "the explicit key is still sent to the datasource once");
	MAD_PASS_EQUAL(datasource.lastColumnKey, @"explicit_missing",
				   "the explicit output key is the column read, with no alias fallback");

	// A real datasource error for a resolved key is still a failure with its error.
	NSError *readError = [NSError errorWithDomain:@"MADProviderTestRead" code:91 userInfo:@{
		NSLocalizedDescriptionKey: @"strict read failed" }];
	datasource.rowError = readError;
	error = nil;
	rawValue = @"sentinel";
	status = [explicit resolveValueWithError:&error value:&rawValue];
	MAD_PASS(status == MADValueResolutionStatusFailure, "a real datasource error is still a failure");
	MAD_PASS_EQUAL(error, readError, "the real error is preserved");
	MAD_PASS(rawValue == nil, "a failed resolution clears the value");

	// NULL and zero keep their meanings through the unaffected read path.
	datasource.rowError = nil;
	RptqQueryField *boundField = queryFieldNamed(@"Amount", @"Invoice", context, document);
	boundField.databaseSchemaField.dataType = MADDataTypeDecimal;
	boundField.databaseSchemaField.decimals = 2;
	MADDocumentObjectDataReferenceLabelDynamic *bound = referenceForField(boundField, context, datasource);
	datasource.rowData = @{ @"Invoice0.Amount": [NSNull null] };
	error = nil;
	rawValue = nil;
	status = [bound resolveValueWithError:&error value:&rawValue];
	MAD_PASS(status == MADValueResolutionStatusNull, "NULL stays an explicit NULL");
	MAD_PASS_EQUAL(rawValue, [NSNull null], "NULL keeps its sentinel object");
	datasource.rowData = @{ @"Invoice0.Amount": @0 };
	error = nil;
	rawValue = nil;
	status = [bound resolveValueWithError:&error value:&rawValue];
	MAD_PASS(status == MADValueResolutionStatusValue, "zero stays a value");
	MAD_PASS([rawValue isKindOfClass:[NSNumber class]] && [(NSNumber *)rawValue intValue] == 0,
			 "zero keeps its raw value");
}


#pragma mark - Exact decimal proof

static MADDataTableFast *MADExactProofTable(NSString *columnIdentifier, MADDataType columnType, int32_t precision) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId:7711 cacheDirectory:[NSURL fileURLWithPath:directory]];
	MADDataColumn *column = [[MADDataColumn alloc] initWithIdentifier:columnIdentifier];
	column.fieldName = columnIdentifier;
	column.type = columnType;
	column.dataPercision = precision;
	[table addColumn:column];
	return table;
}

static void testResolvedDataTypeProvesExactDecimalFromResultColumnMetadata(void) {
	RptqStoreContext *context = inMemoryContext();
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *field = queryFieldNamed(@"Amount", @"Invoice", context, document);
	field.databaseSchemaField.dataType = MADDataTypeNumber;
	field.databaseSchemaField.decimals = 4;
	MADDataReferenceLabelDynamicDatasourceDouble *datasource = [[MADDataReferenceLabelDynamicDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	datasource.dataTable = MADExactProofTable(@"Invoice0.Amount", MADDataTypeDecimal, 4);
	MADDocumentObjectDataReferenceLabelDynamic *reference = referenceForField(field, context, datasource);
	MAD_PASS_EQUAL(reference.fieldKey, @"Invoice0.Amount", "the field key names the result column");
	MAD_PASS([reference resolvedDataTypeForQueryField:field fieldKey:@"Invoice0.Amount"] == MADDataTypeDecimal,
			 "a Decimal result column proves the stale legacy Number schema mapping");

	// Scale is preserved, negatives keep their sign, and the final fractional digit survives.
	MAD_PASS_EQUAL([reference formattedStringForValue:@"12345678901234.5678"], @"12345678901234.5678", "exact decimal scale is preserved");
	MAD_PASS_EQUAL([reference formattedStringForValue:@"-0.0001"], @"-0.0001", "negative exact decimal keeps its sign");
	MAD_PASS_EQUAL([reference formattedStringForValue:@"0.0000"], @"0.0000", "zero preserves its declared scale");
	MAD_PASS_EQUAL([reference formattedStringForValue:@"1234567890123456789012345678901234.5678"], @"1234567890123456789012345678901234.5678",
				   "the 38-significant-digit precision limit survives");

	// SQL NULL remains NULL at resolution, never zero or an empty string.
	datasource.rowData = @{@"Invoice0.Amount": [NSNull null]};
	NSError *error = nil;
	id raw = nil;
	MAD_PASS([reference resolveValueWithError:&error value:&raw] == MADValueResolutionStatusNull, "a NULL decimal resolves as NULL");
	MAD_PASS_EQUAL(raw, [NSNull null], "NULL resolution carries NSNull");

	// A Number result column is a legacy approximate value and stays Number.
	datasource.dataTable = MADExactProofTable(@"Invoice0.Amount", MADDataTypeNumber, 0);
	MAD_PASS([reference resolvedDataTypeForQueryField:field fieldKey:@"Invoice0.Amount"] == MADDataTypeNumber,
			 "a Number result column keeps approximate Number presentation");

	// An explicit Decimal schema stays Decimal even with no result-table proof.
	field.databaseSchemaField.dataType = MADDataTypeDecimal;
	datasource.dataTable = nil;
	MAD_PASS([reference resolvedDataTypeForQueryField:field fieldKey:@"Invoice0.Amount"] == MADDataTypeDecimal,
			 "an explicit Decimal schema needs no result proof");
	MAD_PASS([reference resolvedDataTypeForQueryField:nil fieldKey:@"Invoice0.Amount"] == MADDataTypeUnknown,
			 "a nil query field resolves as Unknown");
}

MAD_TEST_MAIN("MADDocumentObjectDataReferenceLabelDynamicTests",
	MAD_TEST(testFactoryReturnsLabelDynamicReference),
	MAD_TEST(testFieldKeyQualifiesTheFieldWithTheTableAlias),
	MAD_TEST(testFieldKeyIsNilWithoutADatasource),
	MAD_TEST(testFieldKeyUsesTheComposedOutputKey),
	MAD_TEST(testFormattedStringUsesTheSchemaFieldType),
	MAD_TEST(testDynamicProviderResolvesRawValuesAndDistinguishesStatuses),
	MAD_TEST(testDynamicProviderUsesExplicitOutputKeyAndNeverFallsBack),
	MAD_TEST(testDynamicProviderPreservesUnicodeDateAndSecondLocaleFormatting),
	MAD_TEST(testDynamicTextSnapshotsLifetimeAndFailureContext),
	MAD_TEST(testDynamicProviderTreatsUnresolvedFieldKeyAsAbsentWithoutRead),
	MAD_TEST(testResolvedDataTypeProvesExactDecimalFromResultColumnMetadata));
