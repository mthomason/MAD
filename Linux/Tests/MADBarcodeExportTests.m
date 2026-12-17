//
//  MADBarcodeExportTests.m
//  Linux/Tests
//
//  The barcode element end to end on the headless engine: a document is opened
//  (its own process -- opening the London fixture twice in one process conflicts,
//  see MADReportExporterTests), refreshed, given a barcode element with a static
//  input, and exported.  The HTML facsimile must carry the symbol as a data-URI
//  PNG with the input as its alt text; the JSON report must carry the line's
//  kind and text.
//

#import "MADTestSupport.h"

#import <Foundation/NSDecimalNumber.h>

#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseField.h>

#import "MADMock.h"
#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADDocumentObjectDataReference.h>
#import <MAD/MADDocumentObjectDataReferenceBarcode.h>
#import <MAD/MADDocumentObjectType.h>
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADOperationRefresh.h>
#import <MAD/MADOperationRefreshInitialize.h>
#import <MAD/MADOperationRefreshInitalizeMainDataTable.h>
#import <MAD/MADPrintPageElement.h>
#import <MAD/MADPrintPageElement+Constructor.h>
#import <MAD/MADPrintPageElementBarcode.h>
#import <MAD/MADPrintPageRendererDataSource.h>
#import <MAD/MADReportExporterHTML.h>
#import <MAD/MADReportExporterJSONReport.h>
#import <MAD/MADReportExporterRegistry.h>
#import <MAD/MADReportExporting.h>
#import <MAD/MADStore.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabaseSchemaField.h>
#import <MAD/RptqDatabaseSchemaField+Extras.h>
#import <MAD/RptqDatabaseSchemaTable.h>
#import <MAD/RptqDatabaseSchemaTable+Extras.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqDocumentElement+Extras.h>
#import <MAD/RptqDocumentElementBarcode.h>
#import <MAD/RptqDocumentElementBarcode+Extras.h>
#import <MAD/RptqDocumentSection.h>
#import <MAD/RptqDocumentSection+Extras.h>
#import <MAD/RptqNumericFormat.h>
#import <MAD/RptqQueryField.h>
#import <MAD/RptqQueryField+Extras.h>
#import <MAD/RptqQueryTable.h>
#import <MAD/RptqQueryTable+Extras.h>
#import <MAD/RptqStoreContext.h>

#import <MADBarcodes/MADBarcode.h>
#import <MADBarcodes/MADBarcodeType.h>

#import <MADFoundation/MADApplication.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADOperationQueue.h>
#import <MADFoundation/MADURLFactory.h>

static NSString *MADBarcodeExportRepositoryRoot(void) {
	NSString *directory = [@(__FILE__) stringByDeletingLastPathComponent];
#if defined(_WIN32)
	directory = [directory stringByDeletingLastPathComponent];	// Engine
#endif
	directory = [directory stringByDeletingLastPathComponent];		// Linux / Windows
	return [directory stringByDeletingLastPathComponent];			// the root
}

static NSString *MADBarcodeExportFixturePath(void) {
	return [[MADBarcodeExportRepositoryRoot() stringByAppendingPathComponent: @"CLI/Fixtures"]
			stringByAppendingPathComponent: @"London.portable.mad"];
}

static NSString *MADBarcodeExportSampleDatabasePath(void) {
	return [[MADBarcodeExportRepositoryRoot() stringByAppendingPathComponent:
			 @"MADDesigner/Resources/Assets/Samples.xcassets/Data/chinook.dataset"]
			stringByAppendingPathComponent: @"chinook.sqlite3"];
}

// The document's Sqlite3 connection stores a bare filename and MADURLFactory
// resolves it against the app-support directory, so the sample goes there.
static void MADBarcodeExportInstallSampleDatabase(void) {
	NSString *samplePath = MADBarcodeExportSampleDatabasePath();
	if (![[NSFileManager defaultManager] fileExistsAtPath: samplePath]) return;

	NSURL *supportDirectory = [MADURLFactory newURLLocalApplicationSupportDirectoryForGroupID: [MADApplication groupIdentifier]];
	NSURL *target = [supportDirectory URLByAppendingPathComponent: @"chinook.sqlite3"];
	NSFileManager *fileManager = [NSFileManager defaultManager];
	[fileManager createDirectoryAtURL: supportDirectory withIntermediateDirectories: YES attributes: nil error: NULL];
	[fileManager removeItemAtURL: target error: NULL];
	[fileManager copyItemAtURL: [NSURL fileURLWithPath: samplePath] toURL: target error: NULL];
}

/// The refresh chain the app runs, synchronously, as MADReportExporterTests does.
static BOOL MADBarcodeExportRefresh(MADHeadlessDocument *document) {
	MADOperationRefreshInitializeMainDataTable *initializeTable =
		[[MADOperationRefreshInitializeMainDataTable alloc] initWithDocument: document];
	MADOperationRefreshInitialize *initialize = [[MADOperationRefreshInitialize alloc] initWithDocument: document];
	[initialize addDependency: initializeTable];
	MADOperationRefresh *refresh = [[MADOperationRefresh alloc] initWithDocument: document];
	[refresh addDependency: initializeTable];
	[refresh addDependency: initialize];

	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation: initializeTable];
	[queue addOperation: initialize];
	[queue addOperation: refresh];

	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow: 60];
	while (queue.operationCount > 0 && deadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode
								 beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.02]];
	}
	return queue.operationCount == 0 && refresh.errors.count == 0;
}

/// A copied fixture, refreshed, with one static-input barcode in its detail section.
/// One document per process: the exporter tests' rule, and the two tests below
/// read the same opened, mutated document.
static MADHeadlessDocument *MADBarcodeExportDocument(void) {
	static MADHeadlessDocument *document = nil;
	static BOOL prepared = NO;
	if (prepared) return document;
	prepared = YES;

	NSString *fixture = MADBarcodeExportFixturePath();
	if (![[NSFileManager defaultManager] fileExistsAtPath: fixture]) return nil;

	MADBarcodeExportInstallSampleDatabase();
	NSString *copy = [NSTemporaryDirectory() stringByAppendingPathComponent:
					  [[NSUUID UUID].UUIDString stringByAppendingPathExtension: @"mad"]];
	[[NSFileManager defaultManager] copyItemAtPath: fixture toPath: copy error: NULL];

	document = [[MADHeadlessDocument documentWithContentsOfURL: [NSURL fileURLWithPath: copy]
														 error: NULL] retain];
	if (document == nil || !MADBarcodeExportRefresh(document)) return nil;

	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	RptqDocumentSection *detail = model.hasDetailSection;
	if (detail == nil) return nil;

	RptqDocumentElementBarcode *barcode = (RptqDocumentElementBarcode *)[context insertObjectForEntity:
																		 NSStringFromClass([RptqDocumentElementBarcode class])
																		 identifier: 0];
	barcode.type = MADPrintPageElementTypeBarcode;
	barcode.barcodeType = (int16_t)MADBarcodeTypeCODE128;
	barcode.humanReadable = YES;
	barcode.useStaticInput1 = YES;
	barcode.inputStatic1 = @"UK-CUST";
	barcode.barcodeHeight = 40;
	[barcode setSizeWidth: 160.0f height: 48.0f];
	[detail addDocumentObject: barcode withDropPoint: CGPointMake(300.0, 6.0) managedObjectContext: context];
	return document;
}

static NSString *MADBarcodeExportOutput(NSString *format) {
	MADHeadlessDocument *document = MADBarcodeExportDocument();
	if (document == nil) return nil;

	Class <MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: format];
	if (exporterClass == Nil) return nil;

	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [NSUUID UUID].UUIDString];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent:
										  [[@"barcode." stringByAppendingString: format] stringByAppendingPathExtension: [exporterClass fileExtension]]]];

	id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
	NSError *error = nil;
	if (![exporter exportDocument: document toURL: url options: MADReportExportOptionsNone error: &error]) {
		MAD_PASS(NO, "the %s export failed: %s", [format UTF8String],
				 error != nil ? [[error description] UTF8String] : "no error given");
		return nil;
	}
	return [NSString stringWithContentsOfURL: url encoding: NSUTF8StringEncoding error: NULL];
}

static void testTheHTMLExportCarriesTheSymbolAsADataURI(void) {
	NSString *html = MADBarcodeExportOutput(@"html");
	MAD_NEED(html != nil, @"the London fixture is missing or did not refresh");

	MAD_PASS([html rangeOfString: @"data:image/png;base64,"].location != NSNotFound,
			 "the barcode line embeds a PNG data URI");
	MAD_PASS([html rangeOfString: @"alt=\"UK-CUST\""].location != NSNotFound,
			 "the image carries the input as its alt text");
}

static void testTheJSONReportCarriesTheBarcodeLine(void) {
	NSString *json = MADBarcodeExportOutput(@"json-report");
	MAD_NEED(json != nil, @"the London fixture is missing or did not refresh");

	MAD_PASS([json rangeOfString: @"\"kind\": \"Barcode\""].location != NSNotFound,
			 "the line names the barcode element");
	MAD_PASS([json rangeOfString: @"\"text\": \"UK-CUST\""].location != NSNotFound,
			 "the line carries the static input");
}

#pragma mark - Shared resolution, payloads and failure (Stage 3E.1)

@interface MADBarcodeProviderDatasourceDouble : NSObject <MADPrintPageRendererDataSourceProtocol>
@property (nonatomic, strong) MADDatabase *database;
@property (nonatomic, strong) MADDataTableFast *dataTable;
@property (nonatomic, strong) MADReportFormatter *reportFormatter;
@property (nonatomic, strong) NSDictionary *rowData;
@property (nonatomic, strong) NSError *rowError;
@property (nonatomic, assign) NSUInteger rowReads;
@property (nonatomic, assign) NSUInteger columnReads;
@property (nonatomic, assign) NSUInteger lastRowID;
@end

@implementation MADBarcodeProviderDatasourceDouble
- (NSArray<MADResult *> *)groupLevelKeys:(__unused int64_t)rowID { return @[]; }
- (NSArray<MADResult *> *)groupKeys:(__unused int64_t)rowID groupNumber:(__unused int64_t)groupNumber { return @[]; }
- (NSArray<NSString *> *)groupLevelKeyNames { return @[]; }
- (NSDictionary<NSString *, MADResult *> *)dataForRow:(NSUInteger)rowID
												error:(NSError * __autoreleasing *)error {
	self.rowReads++;
	self.lastRowID = rowID;
	if (self.rowError != nil) {
		if (error != NULL) *error = self.rowError;
		return nil;
	}
	if (error != NULL) *error = nil;
	return self.rowData;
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
- (NSUInteger)rowIDFirstOfReport { return 1; }
- (NSUInteger)rowIDLastOfReport { return 1; }
- (NSUInteger)rowIDFirstOfPage:(__unused NSUInteger)page { return 1; }
- (NSUInteger)rowIDLastOfPage:(__unused NSUInteger)page { return 1; }
- (NSArray<NSNumber *> *)rowIDsForPage:(__unused NSUInteger)pageIndex { return @[]; }
- (void)updatePrintingReportFormatter { }
@end

static RptqStoreContext *MADBarcodeProviderStore(void) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
	NSURL *url = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"barcode.sqlite"]];
	MADStore *store = [MADStore storeWithURL:url];
	NSError *error = nil;
	MAD_PASS([store openWithError:&error], "the barcode store opens");
	RptqStoreContext *context = [RptqStoreContext contextWithStore:store];
	MAD_PASS([context loadAllWithError:&error], "the barcode context loads");
	return context;
}

static RptqQueryField *MADBarcodeProviderField(RptqStoreContext *context, RptqDocument *document,
											   NSString *name, NSString *tableName) {
	MADDatabaseField *databaseField = [[MADDatabaseField alloc] initWithName:name];
	databaseField.fieldType = MADDataTypeString;
	RptqDatabaseSchemaField *schemaField =
		[RptqDatabaseSchemaField newDatabaseSchemaFieldFactoryForManagedObjectContext:context andField:databaseField];
	RptqDatabaseSchemaTable *schemaTable =
		[RptqDatabaseSchemaTable newDatabaseSchemaTableFactoryForManagedObjectContext:context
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

static RptqDocumentElementBarcode *MADBarcodeProviderElement(RptqStoreContext *context,
															 RptqQueryField *field1,
															 RptqQueryField *field2,
															 int16_t barcodeType) {
	RptqDocumentElementBarcode *element =
		(RptqDocumentElementBarcode *)[context insertObjectForEntity:@"RptqDocumentElementBarcode" identifier:0];
	element.type = MADPrintPageElementTypeBarcode;
	element.barcodeType = barcodeType;
	element.barcodeHeight = 40;
	element.referencesField1 = field1;
	element.referencesField2 = field2;
	return element;
}

static MADDocumentObjectDataReferenceBarcode *MADBarcodeProviderReference(
	RptqDocumentElementBarcode *element,
	id <MADPrintPageRendererDataSourceProtocol> datasource) {
	return (MADDocumentObjectDataReferenceBarcode *)
		[MADDocumentObjectDataReference newDocumentObjectDataReference:datasource
															 delegate:nil
																 page:2
																 item:element
															   itemID:7];
}

static void testBarcodeReferenceResolvesSharedFieldKeys(void) {
	RptqStoreContext *context = MADBarcodeProviderStore();
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *field1 = MADBarcodeProviderField(context, document, @"Name", @"Invoice");
	RptqQueryField *field2 = MADBarcodeProviderField(context, document, @"Code", @"Customer");
	RptqDocumentElementBarcode *element =
		MADBarcodeProviderElement(context, field1, field2, MADBarcodeTypeCODE128);
	MADBarcodeProviderDatasourceDouble *datasource = [[MADBarcodeProviderDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	MADDocumentObjectDataReferenceBarcode *reference = MADBarcodeProviderReference(element, datasource);

	MAD_PASS_EQUAL(reference.fieldKey1, @"Invoice0.Name", "ordinary slot 1 uses the alias and schema field");
	MAD_PASS_EQUAL(reference.fieldKey2, @"Customer0.Code", "ordinary slot 2 uses the alias and schema field");

	field1.outputKey = @"composed_name";
	field2.outputKey = @"composed_code";
	MAD_PASS_EQUAL(reference.fieldKey1, @"composed_name", "slot 1 prefers its explicit composed output key");
	MAD_PASS_EQUAL(reference.fieldKey2, @"composed_code", "slot 2 prefers its explicit composed output key");
	MAD_PASS_EQUAL(MADBarcodeProviderReference(element, nil).fieldKey1, @"composed_name",
				   "the explicit slot 1 key needs no datasource");
	MAD_PASS_EQUAL(MADBarcodeProviderReference(element, nil).fieldKey2, @"composed_code",
				   "the explicit slot 2 key needs no datasource");

	field1.outputKey = @"";
	field2.outputKey = nil;
	MAD_PASS_EQUAL(reference.fieldKey1, @"Invoice0.Name", "an empty output key falls back to the field's own alias");
	MAD_PASS_EQUAL(reference.fieldKey2, @"Customer0.Code", "a nil output key uses the field's own alias");

	RptqDocumentElementBarcode *unbound = MADBarcodeProviderElement(context, nil, nil, MADBarcodeTypeCODE128);
	MADDocumentObjectDataReferenceBarcode *unboundReference = MADBarcodeProviderReference(unbound, datasource);
	MAD_PASS(unboundReference.fieldKey1 == nil && unboundReference.fieldKey2 == nil,
			 "absent field references resolve to nil keys without a selector crash");
}

static void testBarcodeElementUsesSharedResolutionForBothSlots(void) {
	RptqStoreContext *context = MADBarcodeProviderStore();
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *field1 = MADBarcodeProviderField(context, document, @"Name", @"Invoice");
	RptqQueryField *field2 = MADBarcodeProviderField(context, document, @"Code", @"Invoice");

	// field/field: one shared row read feeds both slots.
	RptqDocumentElementBarcode *dynamicElement =
		MADBarcodeProviderElement(context, field1, field2, MADBarcodeTypeCODE128);
	MADBarcodeProviderDatasourceDouble *datasource = [[MADBarcodeProviderDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	datasource.rowData = @{ @"Invoice0.Name": @"123456", @"Invoice0.Code": @"note" };
	MADDocumentObjectDataReferenceBarcode *dynamicReference = MADBarcodeProviderReference(dynamicElement, datasource);
	MADPrintPageElement *dynamicDrawing = [MADPrintPageElement newDocumentObject:dynamicReference];
	MAD_PASS_EQUAL(NSStringFromClass([dynamicDrawing class]), @"MADPrintPageElementBarcode",
				   "the factory builds the barcode element");
	MAD_PASS(dynamicDrawing.renderError == nil, "two good field inputs produce no render error");
	MAD_PASS(datasource.rowReads == (NSUInteger)1, "two dynamic inputs share exactly one row read");
	MAD_PASS(datasource.columnReads == 0, "dynamic barcode inputs make no selected-column reads");
	MAD_PASS(datasource.lastRowID == (NSUInteger)7, "the row read uses the reference's detail row");
	MAD_PASS_EQUAL([(MADPrintPageElementText *)dynamicDrawing text], @"123456note",
				   "the composed barcode text joins both inputs");
	NSObject *dynamicBarcode = [dynamicDrawing valueForKey:@"_drawingObject"];
	MAD_PASS(dynamicBarcode != nil, "the barcode element holds a drawing object");
	MAD_PASS_EQUAL([dynamicBarcode valueForKey:@"input"], @"123456", "slot 1 reaches the encoder as its own input");
	MAD_PASS_EQUAL([dynamicBarcode valueForKey:@"primaryData"], @"note", "slot 2 reaches the encoder as primary data");
	MADBarcode *expectedDynamic = [MADBarcode newBarcode:dynamicElement input1:@"123456" input2:@"note"];
	MAD_PASS_EQUAL([(MADPrintPageElementBarcode *)dynamicDrawing renderedImageData],
				   [expectedDynamic renderedPNGData], "the encoded PNG matches an independent encode of the two inputs");

	// static/static: no row read at all, even with field references present.
	RptqDocumentElementBarcode *staticElement =
		MADBarcodeProviderElement(context, field1, field2, MADBarcodeTypeCODE128);
	staticElement.useStaticInput1 = YES;
	staticElement.useStaticInput2 = YES;
	staticElement.inputStatic1 = @"123456";
	staticElement.inputStatic2 = @"note";
	MADBarcodeProviderDatasourceDouble *staticDatasource = [[MADBarcodeProviderDatasourceDouble alloc] init];
	staticDatasource.database = [MADMock mockDatabase];
	MADDocumentObjectDataReferenceBarcode *staticReference = MADBarcodeProviderReference(staticElement, staticDatasource);
	MADPrintPageElement *staticDrawing = [MADPrintPageElement newDocumentObject:staticReference];
	MAD_PASS(staticDatasource.rowReads == 0, "two static inputs make no row read");
	MAD_PASS_EQUAL([(MADPrintPageElementText *)staticDrawing text], @"123456note",
				   "static inputs keep their order and exact text");
	NSObject *staticBarcode = [staticDrawing valueForKey:@"_drawingObject"];
	MAD_PASS_EQUAL([staticBarcode valueForKey:@"input"], @"123456", "static slot 1 reaches the encoder");
	MAD_PASS_EQUAL([staticBarcode valueForKey:@"primaryData"], @"note", "static slot 2 reaches the encoder");
	MADBarcode *expectedStatic = [MADBarcode newBarcode:staticElement input1:@"123456" input2:@"note"];
	MAD_PASS_EQUAL([(MADPrintPageElementBarcode *)staticDrawing renderedImageData],
				   [expectedStatic renderedPNGData], "static inputs encode to the independently encoded PNG");

	// static/field: one row read, only the field slot is formatted.
	RptqDocumentElementBarcode *mixedElement =
		MADBarcodeProviderElement(context, field1, field2, MADBarcodeTypeCODE128);
	mixedElement.useStaticInput1 = YES;
	mixedElement.inputStatic1 = @"123456";
	MADBarcodeProviderDatasourceDouble *mixedDatasource = [[MADBarcodeProviderDatasourceDouble alloc] init];
	mixedDatasource.database = [MADMock mockDatabase];
	mixedDatasource.rowData = @{ @"Invoice0.Code": @"note" };
	MADDocumentObjectDataReferenceBarcode *mixedReference = MADBarcodeProviderReference(mixedElement, mixedDatasource);
	MADPrintPageElement *mixedDrawing = [MADPrintPageElement newDocumentObject:mixedReference];
	MAD_PASS(mixedDatasource.rowReads == 1, "a static/field barcode reads the row once");
	MAD_PASS_EQUAL([(MADPrintPageElementText *)mixedDrawing text], @"123456note",
				   "static slot 1 and field slot 2 compose in order");
	NSObject *mixedBarcode = [mixedDrawing valueForKey:@"_drawingObject"];
	MAD_PASS_EQUAL([mixedBarcode valueForKey:@"input"], @"123456", "static slot 1 reaches the encoder");
	MAD_PASS_EQUAL([mixedBarcode valueForKey:@"primaryData"], @"note", "field slot 2 reaches the encoder");
	MADBarcode *expectedMixed = [MADBarcode newBarcode:mixedElement input1:@"123456" input2:@"note"];
	MAD_PASS_EQUAL([(MADPrintPageElementBarcode *)mixedDrawing renderedImageData],
				   [expectedMixed renderedPNGData], "static/field encodes to the expected PNG");

	// field/static: one row read, only the field slot is formatted.
	RptqDocumentElementBarcode *mixedReverse =
		MADBarcodeProviderElement(context, field1, field2, MADBarcodeTypeCODE128);
	mixedReverse.useStaticInput2 = YES;
	mixedReverse.inputStatic2 = @"note";
	MADBarcodeProviderDatasourceDouble *reverseDatasource = [[MADBarcodeProviderDatasourceDouble alloc] init];
	reverseDatasource.database = [MADMock mockDatabase];
	reverseDatasource.rowData = @{ @"Invoice0.Name": @"123456" };
	MADDocumentObjectDataReferenceBarcode *reverseReference = MADBarcodeProviderReference(mixedReverse, reverseDatasource);
	MADPrintPageElement *reverseDrawing = [MADPrintPageElement newDocumentObject:reverseReference];
	MAD_PASS(reverseDatasource.rowReads == 1, "a field/static barcode reads the row once");
	MAD_PASS_EQUAL([(MADPrintPageElementText *)reverseDrawing text], @"123456note",
				   "field slot 1 and static slot 2 compose in order");
	NSObject *reverseBarcode = [reverseDrawing valueForKey:@"_drawingObject"];
	MAD_PASS_EQUAL([reverseBarcode valueForKey:@"input"], @"123456", "field slot 1 reaches the encoder");
	MAD_PASS_EQUAL([reverseBarcode valueForKey:@"primaryData"], @"note", "static slot 2 reaches the encoder");
	MADBarcode *expectedReverse = [MADBarcode newBarcode:mixedReverse input1:@"123456" input2:@"note"];
	MAD_PASS_EQUAL([(MADPrintPageElementBarcode *)reverseDrawing renderedImageData],
				   [expectedReverse renderedPNGData], "field/static encodes to the expected PNG");

	// Optional second input: absent second slot stays a single-input payload.
	RptqDocumentElementBarcode *singleElement =
		MADBarcodeProviderElement(context, field1, field2, MADBarcodeTypeCODE128);
	singleElement.useStaticInput1 = YES;
	singleElement.useStaticInput2 = YES;
	singleElement.inputStatic1 = @"123456";
	MADBarcodeProviderDatasourceDouble *singleDatasource = [[MADBarcodeProviderDatasourceDouble alloc] init];
	singleDatasource.database = [MADMock mockDatabase];
	MADPrintPageElement *singleDrawing =
		[MADPrintPageElement newDocumentObject:MADBarcodeProviderReference(singleElement, singleDatasource)];
	MAD_PASS(singleDatasource.rowReads == 0, "a single static input still reads no row");
	MAD_PASS_EQUAL([(MADPrintPageElementText *)singleDrawing text], @"123456",
				   "an absent second input is omitted from the text");
	NSObject *singleBarcode = [singleDrawing valueForKey:@"_drawingObject"];
	MAD_PASS_EQUAL([singleBarcode valueForKey:@"primaryData"], @"", "the absent second encoder input is empty");
	MADBarcode *expectedSingle = [MADBarcode newBarcode:singleElement input1:@"123456" input2:@""];
	MAD_PASS_EQUAL([(MADPrintPageElementBarcode *)singleDrawing renderedImageData],
				   [expectedSingle renderedPNGData], "the single-input payload encodes as expected");
}

static void testBarcodeElementPropagatesReadErrorBeforeEncoding(void) {
	RptqStoreContext *context = MADBarcodeProviderStore();
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *field1 = MADBarcodeProviderField(context, document, @"Name", @"Invoice");
	RptqQueryField *field2 = MADBarcodeProviderField(context, document, @"Code", @"Invoice");
	RptqDocumentElementBarcode *element =
		MADBarcodeProviderElement(context, field1, field2, MADBarcodeTypeCODE128);
	MADBarcodeProviderDatasourceDouble *datasource = [[MADBarcodeProviderDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	NSError *readError = [NSError errorWithDomain:@"MADBarcodeProviderRead" code:17 userInfo:@{
		NSLocalizedDescriptionKey: @"the result row could not be read" }];
	datasource.rowError = readError;
	MADDocumentObjectDataReferenceBarcode *reference = MADBarcodeProviderReference(element, datasource);
	MADPrintPageElement *drawing = [MADPrintPageElement newDocumentObject:reference];

	MAD_PASS(datasource.rowReads == 1, "the failed barcode read happens once");
	MAD_PASS([drawing valueForKey:@"_drawingObject"] == nil, "a failed read does not encode or build a barcode");
	MAD_PASS([(MADPrintPageElementBarcode *)drawing renderedImageData] == nil, "a failed read produces no image");
	MAD_PASS_EQUAL([(MADPrintPageElementText *)drawing text], @"", "a failed read leaves the element empty");
	MAD_PASS(drawing.renderError != nil, "a failed read sets the render error");
	MAD_PASS_EQUAL(drawing.renderError.domain, MADReportRenderErrorDomain, "the failure uses the render domain");
	MAD_PASS(drawing.renderError.code == MADReportRenderErrorPageBuildFailed, "the failure is a page build error");
	MAD_PASS_EQUAL(drawing.renderError.userInfo[NSUnderlyingErrorKey], readError,
				   "the underlying datasource error is preserved");
	MAD_PASS_EQUAL(drawing.renderError.userInfo[MADReportRenderAggregateFieldErrorKey], @"Invoice0.Name",
				   "the failure names the first dynamic field");
	MAD_PASS_EQUAL(drawing.renderError.userInfo[MADReportRenderPageIndexErrorKey], @2, "the failure names the page");
	MAD_PASS_EQUAL(drawing.renderError.userInfo[MADReportRenderOperationErrorKey], @"data",
				   "the failure names the data operation");
	MAD_PASS_EQUAL(drawing.renderError.userInfo[MADReportRenderElementIdentifierErrorKey], @(element.identifier),
				   "the failure names the element");

	// A static first slot with a live second slot names the live slot's field.
	RptqDocumentElementBarcode *mixed =
		MADBarcodeProviderElement(context, field1, field2, MADBarcodeTypeCODE128);
	mixed.useStaticInput1 = YES;
	mixed.inputStatic1 = @"123456";
	MADBarcodeProviderDatasourceDouble *mixedDatasource = [[MADBarcodeProviderDatasourceDouble alloc] init];
	mixedDatasource.database = [MADMock mockDatabase];
	mixedDatasource.rowError = readError;
	MADPrintPageElement *mixedDrawing =
		[MADPrintPageElement newDocumentObject:MADBarcodeProviderReference(mixed, mixedDatasource)];
	MAD_PASS(mixedDrawing.renderError != nil, "a mixed barcode read failure sets the render error");
	MAD_PASS_EQUAL(mixedDrawing.renderError.userInfo[MADReportRenderAggregateFieldErrorKey], @"Invoice0.Code",
				   "the failure names the live second field");
	MAD_PASS([mixedDrawing valueForKey:@"_drawingObject"] == nil, "the mixed failure does not encode");
}

static void testBarcodeElementExplicitOutputKeyMissNeverFallsBack(void) {
	RptqStoreContext *context = MADBarcodeProviderStore();
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *field1 = MADBarcodeProviderField(context, document, @"Name", @"Invoice");
	RptqQueryField *field2 = MADBarcodeProviderField(context, document, @"Code", @"Invoice");
	field1.outputKey = @"missing_explicit";
	field2.outputKey = @"explicit_present";
	RptqDocumentElementBarcode *element =
		MADBarcodeProviderElement(context, field1, field2, MADBarcodeTypeCODE128);
	MADBarcodeProviderDatasourceDouble *datasource = [[MADBarcodeProviderDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	// The alias column holds a value that must not stand in for the missing explicit key.
	datasource.rowData = @{ @"Invoice0.Name": @"WRONG", @"explicit_present": @"RIGHT" };
	MADPrintPageElement *drawing =
		[MADPrintPageElement newDocumentObject:MADBarcodeProviderReference(element, datasource)];

	MAD_PASS(datasource.rowReads == 1, "the missing explicit key still reads the row once");
	MAD_PASS_EQUAL([(MADPrintPageElementText *)drawing text], @"RIGHT",
				   "the present explicit key resolves and the missing one stays blank");
	NSObject *barcode = [drawing valueForKey:@"_drawingObject"];
	MAD_PASS_EQUAL([barcode valueForKey:@"input"], @"", "the missing explicit slot is empty, never the alias value");
	MAD_PASS_EQUAL([barcode valueForKey:@"primaryData"], @"RIGHT", "the present explicit slot keeps its own value");
	MADBarcode *expected = [MADBarcode newBarcode:element input1:@"" input2:@"RIGHT"];
	MAD_PASS_EQUAL([(MADPrintPageElementBarcode *)drawing renderedImageData], [expected renderedPNGData],
				   "the encoded PNG binds only the explicit key's value");
}

static NSString *MADBarcodePayloadString(MADPrintPageElement *drawing, NSString *key) {
	NSObject *barcode = [drawing valueForKey:@"_drawingObject"];
	if (barcode == nil) return nil;
	return [barcode valueForKey:key];
}

static void testBarcodePayloadCharacterization(void) {
	RptqStoreContext *context = MADBarcodeProviderStore();
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];
	RptqQueryField *nameField = MADBarcodeProviderField(context, document, @"Name", @"Invoice");
	RptqQueryField *amountField = MADBarcodeProviderField(context, document, @"Amount", @"Invoice");
	amountField.databaseSchemaField.dataType = MADDataTypeDecimal;
	amountField.databaseSchemaField.decimals = 2;
	RptqDocumentElementBarcode *element =
		MADBarcodeProviderElement(context, nameField, amountField, MADBarcodeTypeCODE128);
	MADBarcodeProviderDatasourceDouble *datasource = [[MADBarcodeProviderDatasourceDouble alloc] init];
	datasource.database = [MADMock mockDatabase];
	NSDecimalNumber *exact = [NSDecimalNumber decimalNumberWithString:@"10.50"];
	datasource.rowData = @{ @"Invoice0.Name": @"000123", @"Invoice0.Amount": exact };
	MADDocumentObjectDataReferenceBarcode *reference = MADBarcodeProviderReference(element, datasource);
	MADPrintPageElement *drawing = [MADPrintPageElement newDocumentObject:reference];

	MAD_PASS(drawing.renderError == nil, "decimal and leading-zero payloads render without an error");
	MAD_PASS_EQUAL(MADBarcodePayloadString(drawing, @"input"), @"000123",
				   "a leading-zero string identifier survives exactly");
	// Observed baseline: formattedString:forValue: is called without the source scale, so
	// DECIMAL(10,2) 10.50 becomes 11.  Expected for an identifier is 10.50; changing the
	// decimal payload rule requires a separate decision and is documented in evidence.
	MAD_PASS_EQUAL(MADBarcodePayloadString(drawing, @"primaryData"), @"11",
				   "observed decimal payload for 10.50 is 11 (expected 10.50; unchanged pending decision)");

	// A string column spelling keeps its trailing zero exactly.
	amountField.databaseSchemaField.dataType = MADDataTypeString;
	datasource.rowData = @{ @"Invoice0.Name": @"000123", @"Invoice0.Amount": @"10.50" };
	MADPrintPageElement *stringDrawing =
		[MADPrintPageElement newDocumentObject:MADBarcodeProviderReference(element, datasource)];
	MAD_PASS_EQUAL(MADBarcodePayloadString(stringDrawing, @"primaryData"), @"10.50",
				   "a text column's trailing zero and decimal point survive exactly");

	// NULL and empty remain blank encoder inputs without a render error.
	datasource.rowData = @{ @"Invoice0.Name": [NSNull null], @"Invoice0.Amount": @"" };
	MADPrintPageElement *nullDrawing =
		[MADPrintPageElement newDocumentObject:MADBarcodeProviderReference(element, datasource)];
	MAD_PASS(nullDrawing.renderError == nil, "NULL and empty barcode inputs are not fatal");
	MAD_PASS_EQUAL([(MADPrintPageElementText *)nullDrawing text], @"", "NULL and empty produce empty text");
	MAD_PASS_EQUAL(MADBarcodePayloadString(nullDrawing, @"input"), @"", "NULL maps to the empty first input");
	MAD_PASS_EQUAL(MADBarcodePayloadString(nullDrawing, @"primaryData"), @"", "empty maps to the empty second input");

	// Locale formatting comes from the element's own numeric format, unchanged here.
	amountField.databaseSchemaField.dataType = MADDataTypeNumber;
	amountField.databaseSchemaField.decimals = 2;
	RptqNumericFormat *format = element.numericFormat;
	if (format == nil) {
		format = (RptqNumericFormat *)[context insertObjectForEntity:@"RptqNumericFormat" identifier:0];
		element.numericFormat = format;
	}
	format.enabled = YES;
	format.decimalCount = 2;
	format.locale = [NSLocale localeWithLocaleIdentifier:@"de_DE"];
	datasource.rowData = @{ @"Invoice0.Name": @"000123", @"Invoice0.Amount": @1234.5 };
	MADDocumentObjectDataReferenceBarcode *germanReference = MADBarcodeProviderReference(element, datasource);
	MADPrintPageElement *germanDrawing = [MADPrintPageElement newDocumentObject:germanReference];
	NSString *germanExpected = [germanReference formattedStringForValue2:@1234.5];
	MAD_PASS_EQUAL(MADBarcodePayloadString(germanDrawing, @"primaryData"), germanExpected,
				   "the German locale payload uses the element's existing formatting");
	format.locale = [NSLocale localeWithLocaleIdentifier:@"en_US"];
	MADDocumentObjectDataReferenceBarcode *englishReference = MADBarcodeProviderReference(element, datasource);
	MADPrintPageElement *englishDrawing = [MADPrintPageElement newDocumentObject:englishReference];
	NSString *englishExpected = [englishReference formattedStringForValue2:@1234.5];
	MAD_PASS_EQUAL(MADBarcodePayloadString(englishDrawing, @"primaryData"), englishExpected,
				   "the English locale payload uses the element's existing formatting");
	MAD_PASS(germanExpected.length > 0 && englishExpected.length > 0 &&
			 ![germanExpected isEqualToString:englishExpected],
			 "changing the document locale changes the barcode payload (characterization)");
}

MAD_TEST_MAIN("MADBarcodeExportTests",
	MAD_TEST(testTheHTMLExportCarriesTheSymbolAsADataURI),
	MAD_TEST(testTheJSONReportCarriesTheBarcodeLine),
	MAD_TEST(testBarcodeReferenceResolvesSharedFieldKeys),
	MAD_TEST(testBarcodeElementUsesSharedResolutionForBothSlots),
	MAD_TEST(testBarcodeElementPropagatesReadErrorBeforeEncoding),
	MAD_TEST(testBarcodeElementExplicitOutputKeyMissNeverFallsBack),
	MAD_TEST(testBarcodePayloadCharacterization));
