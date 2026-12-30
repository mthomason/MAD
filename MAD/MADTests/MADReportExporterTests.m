//
//  MADReportExporterTests.m
//  MADTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Coverage for the export seam: MADReportExporterRegistry (the lookup the CLI
//  reaches a format through) and the value spellings every Foundation format shares
//  (MADReportExportSource).  The formats themselves are exercised end to end on a
//  real document by the Linux suite (Linux/Tests/MADReportExporterTests.m), which
//  opens the London fixture, refreshes it and reads the exports back.
//

#import <XCTest/XCTest.h>
#import <TargetConditionals.h>
#import <dispatch/dispatch.h>
#import <objc/runtime.h>
#import <string.h>
#include <stdlib.h>

#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADOperationRefresh.h>
#import <MAD/MADRefreshTelemetry.h>
#import <MAD/MADOperationRefreshInitialize.h>
#import <MAD/MADOperationRefreshInitalizeMainDataTable.h>
#import <MAD/MADReportExporting.h>
#import <MAD/MADReportFormatter.h>
#import <MAD/MADPageOptions.h>
#import <MADCocoaExtensions/CGGeometry+Extras.h>
#import <MAD/MADReportExporterCSV.h>
#import <MAD/MADReportExporterTSV.h>
#import <MAD/MADReportExporterHTML.h>
#import <MAD/MADReportExporterHTMLFlow.h>
#import <MAD/MADReportExporterJSON.h>
#import <MAD/MADReportExporterJSONReport.h>
#import <MAD/MADReportExporterPDF.h>
#import <MAD/MADReportExporterRegistry.h>
#import <MAD/MADReportExporterText.h>
#import <MAD/MADReportExportSource.h>
#import <MAD/MADReportExportWriter.h>
#import <MAD/MADReportPageBuilder.h>
#import <MAD/MADPublicationReceipt.h>
#import "MADReportPageRepresentation.h"
#import "MADReportSectionRepresentation.h"
#import "MADReportSectionRowsRepresentation.h"
#import "MADReportLineRepresentation.h"
#import <MAD/MADDatabaseConnection+Constructor.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabaseCredentals.h>
#import <MADFoundation/MADCredential.h>

#import <MAD/MADPredicateOperator.h>
#import <MAD/MADQueryFull.h>
#import <MAD/MADQueryLinkType.h>
#import <MAD/MADArchiveManager.h>
#import <MAD/MADDocumentStore.h>
#import <MAD/RptqDocument+Extras.h>
#import <MADFoundation/MADDataColumn.h>
#import <MAD/RptqDatabase+Extras.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuerySort.h>
#import <MAD/RptqQuery+Extras.h>
#import <MAD/RptqQueryTable.h>
#import <MAD/RptqQueryField.h>
#import <MAD/RptqQueryLinks.h>
#import <MAD/RptqQueryPredicate.h>
#import <MAD/RptqDatabaseSchemaField.h>
#import <MAD/RptqNumericFormat.h>
#import <MAD/RptqDatabaseSchemaTable.h>
#import <MAD/RptqDocumentElementLabelDataField.h>
#import <MAD/RptqDocumentElementLabel.h>
#import <MAD/RptqDocumentElementAggregate.h>
#import <MAD/RptqDocumentElementBarcode.h>
#import <MAD/RptqDocumentElementGroupKey.h>
#import <MAD/RptqDocumentElementImage.h>
#import "RptqDocumentElementImage+Extras.h"
#import <MAD/RptqDocumentElementFormula.h>
#import <MAD/RptqDocumentElementLabelLink.h>
#import <MAD/RptqTextStyle.h>
#import <MAD/RptqAlignment.h>
#import <MAD/RptqDirectionalAsymmetry.h>
#import <MAD/RptqRect.h>
#import <MAD/RptqPoint.h>
#import "MADDocumentObjectDataReference.h"
#import "MADImageResource.h"
#import "MADPrintPageElement.h"
#import "MADPrintPageElement+Constructor.h"
#import "MADValueProvider.h"
#import <MAD/RptqDocumentSectionRows.h>
#import <MAD/RptqDocumentSectionRows+Extras.h>
#import <MAD/RptqDocumentElement+Extras.h>
#import <MAD/MADDocumentObjectType.h>
#import <MAD/RptqQueryField+Extras.h>
#import <MAD/RptqQueryTable+Extras.h>
#import <MAD/RptqObject.h>
#import <MAD/RptqStoreContext.h>
#import <MAD/RptqQueryGroup.h>
#import <MAD/RptqQueryGroup+Extras.h>
#import <MAD/RptqQueryPredicate.h>
#import <MAD/RptqQueryPredicate+Extras.h>
#import <MAD/MADPredicateOperator.h>
#import <MAD/RptqDocumentSection.h>
#import <MAD/RptqDocumentSection+Extras.h>
#import <MAD/MADocumentSectionType.h>
#import <MAD/MADSortOrder.h>
#import <MAD/MADSectionRepresentation.h>
#import <MAD/MADPublicationReceipt.h>
#import <MAD/MADSectionsLayout.h>
#import <MAD/MADSectionLayout.h>

#import <MADSqlite3/MADDataTableFast.h>
#import <MADSqlite3/MADDataTableObjectEnumerator.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>
#import <MADSqlite3/MADArrayCaching.h>
#import <MADSqlite3/MADLayoutRecord.h>

#import "sqlite3.h"

#import <math.h>

#if defined(_WIN32)
#include <io.h>
#else
#include <unistd.h>
#include <sys/stat.h>
#include <signal.h>
#endif

#import <MADFoundation/MADApplication.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADOperationQueue.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/NSString+Comparison.h>

#import <CommonCrypto/CommonDigest.h>

// A stub format: the protocol's required methods and nothing else, registered under a
// name no exporter claims so registering one cannot disturb another test.
@interface MADTestReportExporter : NSObject <MADReportExporting>
@end

@implementation MADTestReportExporter

+ (NSString *)formatName { return @"test-format"; }
+ (NSString *)formatDescription { return @"nothing"; }
+ (NSString *)fileExtension { return @"txt"; }
+ (BOOL)requiresOutputPath { return NO; }
+ (BOOL)isAvailable { return YES; }
+ (NSString *)unavailableReason { return nil; }
- (BOOL)exportDocument:(id <MADDocumentDataProtocol>)document
				 toURL:(NSURL *)url
			   options:(MADReportExportOptions)options
				 error:(NSError **)error { return YES; }

@end

// A second class claiming the same name, to make the duplicate claim raise.
@interface MADTestUsurperReportExporter : MADTestReportExporter
@end

@implementation MADTestUsurperReportExporter
@end

// A document whose publication commit can be failed after the rows are staged.
@interface MADFailingPublicationDocument : MADHeadlessDocument
@property (nonatomic) BOOL failPublication;
@end

@implementation MADFailingPublicationDocument
- (BOOL)writePublishedColumnMapData:(NSData *)data
							  toURL:(NSURL *)url
							  error:(NSError * __autoreleasing *)error {
	if (self.failPublication) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADFailingPublication"
										  code: 1
									  userInfo: @{ NSLocalizedDescriptionKey: @"forced publication failure" }];
		}
		return NO;
	}
	return [super writePublishedColumnMapData: data toURL: url error: error];
}
@end

// Forward declarations for the two helpers defined inside the test implementation
// below; the publishing document's -format override uses them.
static BOOL MADReportExporterRefreshDocument(MADHeadlessDocument *document, NSError **outError);
static RptqQueryPredicate *MADReportExporterAddImpossiblePredicate(MADHeadlessDocument *document);

// A document that publishes a zero-row result the first time it is asked to format,
// so a test can place a publish between an export source's capture and the page walk
// that renders the report.
@interface MADPublishingExportDocument : MADHeadlessDocument
@property (nonatomic) BOOL publishOnNextFormat;
@end

@implementation MADPublishingExportDocument
- (void)format {
	if (self.publishOnNextFormat) {
		self.publishOnNextFormat = NO;
		RptqQueryPredicate *predicate = MADReportExporterAddImpossiblePredicate(self);
		NSError *error = nil;
		MADReportExporterRefreshDocument(self, &error);
	}
	[super format];
}
@end

#pragma mark - Refresh commitment test hooks

@interface MADOperationRefresh (MADRefreshTestHooks)
- (BOOL)commitStagedPublicationWithError:(NSError * __autoreleasing *)error;
@end

@interface MADOperationRefreshComposed (MADRefreshTestHooks)
- (BOOL)commitStagedPublicationWithError:(NSError * __autoreleasing *)error;
- (nullable MADDataResult *)refreshLeafNode:(id)plan
								credentials:(nullable MADCredential *)credentials
							 cacheDirectory:(NSURL *)cacheDirectory;
@end

@interface MADGateOrdinaryRefreshOperation : MADOperationRefresh
@property (atomic) BOOL pauseBeforeCommit;
@property (atomic) BOOL commitEntered;
@property (nonatomic, strong) dispatch_semaphore_t allowCommit;
@end

@implementation MADGateOrdinaryRefreshOperation
- (instancetype)initWithDocument:(id <MADDocumentDataProtocol>)document {
	if (self = [super initWithDocument: document]) {
		_allowCommit = dispatch_semaphore_create(0);
	}
	return self;
}
- (BOOL)commitStagedPublicationWithError:(NSError * __autoreleasing *)error {
	if (self.pauseBeforeCommit) {
		self.commitEntered = YES;
		dispatch_semaphore_wait(self.allowCommit, DISPATCH_TIME_FOREVER);
	}
	return [super commitStagedPublicationWithError: error];
}
@end

@interface MADGateComposedRefreshOperation : MADOperationRefreshComposed
@property (atomic) BOOL pauseBeforeCommit;
@property (atomic) BOOL commitEntered;
@property (nonatomic, strong) dispatch_semaphore_t allowCommit;
@property (nonatomic, copy) NSString *gateLeafName;
@property (atomic) BOOL leafEntered;
@property (nonatomic, strong) dispatch_semaphore_t allowLeaf;
@end

@implementation MADGateComposedRefreshOperation
- (instancetype)initWithDocument:(id <MADDocumentDataProtocol>)document {
	if (self = [super initWithDocument: document]) {
		_allowCommit = dispatch_semaphore_create(0);
		_allowLeaf = dispatch_semaphore_create(0);
	}
	return self;
}
- (BOOL)commitStagedPublicationWithError:(NSError * __autoreleasing *)error {
	if (self.pauseBeforeCommit) {
		self.commitEntered = YES;
		dispatch_semaphore_wait(self.allowCommit, DISPATCH_TIME_FOREVER);
	}
	return [super commitStagedPublicationWithError: error];
}
- (nullable MADDataResult *)refreshLeafNode:(id)plan
								credentials:(nullable MADCredential *)credentials
							 cacheDirectory:(NSURL *)cacheDirectory {
	NSString *name = [plan valueForKey: @"name"];
	if (self.gateLeafName.length > 0 && [name isEqualToString: self.gateLeafName]) {
		self.leafEntered = YES;
		dispatch_semaphore_wait(self.allowLeaf, DISPATCH_TIME_FOREVER);
	}
	return [super refreshLeafNode: plan credentials: credentials cacheDirectory: cacheDirectory];
}
@end

@interface MADGatePublicationDocument : MADHeadlessDocument
@property (atomic) BOOL pauseBeforeCommit;
@property (atomic) BOOL pauseAfterCommit;
@property (atomic) BOOL forcedFailure;
@property (atomic) BOOL commitWriteEntered;
@property (atomic) BOOL afterCommitEntered;
@property (nonatomic, strong) dispatch_semaphore_t allowCommit;
@end

@implementation MADGatePublicationDocument
- (instancetype)initWithFileURL:(NSURL *)url {
	if (self = [super initWithFileURL: url]) {
		_allowCommit = dispatch_semaphore_create(0);
	}
	return self;
}
- (BOOL)writePublishedColumnMapData:(NSData *)data
							  toURL:(NSURL *)url
							  error:(NSError * __autoreleasing *)error {
	if (self.pauseBeforeCommit) {
		self.commitWriteEntered = YES;
		dispatch_semaphore_wait(self.allowCommit, DISPATCH_TIME_FOREVER);
	}
	if (self.forcedFailure) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADGatePublication" code: 1
									 userInfo: @{ NSLocalizedDescriptionKey: @"forced publication failure" }];
		}
		return NO;
	}
	BOOL ok = [super writePublishedColumnMapData: data toURL: url error: error];
	if (ok && self.pauseAfterCommit) {
		self.afterCommitEntered = YES;
		dispatch_semaphore_wait(self.allowCommit, DISPATCH_TIME_FOREVER);
	}
	return ok;
}
@end

@interface MADCleanupFailureDocument : MADGatePublicationDocument
@property (atomic) BOOL reportCleanupFailure;
@end

@implementation MADCleanupFailureDocument
- (NSError *)discardPendingResult:(MADDataResult *)pendingResult {
	NSError *real = [super discardPendingResult: pendingResult];
	(void)real;
	if (self.reportCleanupFailure && pendingResult != nil) {
		return [NSError errorWithDomain: @"MADCleanupFailure" code: 9
							   userInfo: @{ NSLocalizedDescriptionKey: @"forced cleanup failure" }];
	}
	return nil;
}
@end

@interface MADRefreshFinishObserver : NSObject <MADOperationObserver>
@property (atomic) NSUInteger finishCount;
@property (atomic, strong) NSArray<NSError *> *finishErrors;
@property (nonatomic, copy) void (^onFinish)(MADOperation *operation);
@end

@implementation MADRefreshFinishObserver
- (void)operationDidStart:(MADOperation *)operation { (void)operation; }
- (void)operation:(MADOperation *)operation didProduceOperation:(NSOperation *)newOperation { (void)operation; (void)newOperation; }
- (void)operationDidFinish:(MADOperation *)operation errors:(NSArray<NSError *> *)errors {
	self.finishCount += 1;
	self.finishErrors = errors ?: @[];
	if (self.onFinish) self.onFinish(operation);
}
@end

// Test doubles for the streaming/paging paths: a query and document that need
// no store, and a table whose slice reader records calls and can fail mid-stream.
@interface MADTestExportQuery : MADQueryFull
@end

@implementation MADTestExportQuery
- (NSString *)copySQLWithManagedObjectContext:(RptqStoreContext *)managedObjectContext error:(NSError **)error {
	(void)managedObjectContext;
	(void)error;
	return @"SELECT 1";
}
@end

@interface MADTestSliceEnumerator : MADDataTableObjectEnumerator
@property (nonatomic, strong) NSArray *testRows;
@property (nonatomic, assign) NSUInteger testIndex;
@property (nonatomic, strong) NSError *testError;
@property (nonatomic, assign) NSUInteger failAfter;
@property (nonatomic, assign) BOOL testFailed;
@end

@implementation MADTestSliceEnumerator
- (instancetype)initWithRows:(NSArray *)rows failAfter:(NSUInteger)failAfter error:(NSError *)error {
	if (self = [super init]) {
		_testRows = rows;
		_failAfter = failAfter;
		_testError = error;
	}
	return self;
}
- (id)nextObject {
	if (self.testIndex >= self.testRows.count) return nil;
	if (self.failAfter != NSNotFound && self.testIndex >= self.failAfter) {
		self.testFailed = YES;
		return nil;
	}
	return self.testRows[self.testIndex++];
}
- (NSError *)error {
	return self.testFailed ? self.testError : nil;
}
- (void)close {}
@end

@interface MADTestCountingTable : MADDataTableFast
@property (nonatomic, assign) NSUInteger fullEnumerateCalls;
@property (nonatomic, assign) NSUInteger sliceEnumerateCalls;
@property (nonatomic, assign) NSUInteger lastOffset;
@property (nonatomic, assign) NSUInteger lastLimit;
@property (nonatomic, strong) NSArray *testRows;
@property (nonatomic, assign) NSUInteger failAfterRow;
@property (nonatomic, assign) NSUInteger failOnSliceCall;
@property (nonatomic, strong) NSError *readError;
@end

@implementation MADTestCountingTable
- (NSEnumerator *)objectEnumerator {
	self.fullEnumerateCalls = self.fullEnumerateCalls + 1;
	return [super objectEnumerator];
}
- (MADDataTableObjectEnumerator *)objectEnumeratorFromRow:(NSUInteger)offset
													limit:(NSUInteger)limit
													error:(NSError * _Nullable __autoreleasing *)error {
	(void)error;
	self.sliceEnumerateCalls = self.sliceEnumerateCalls + 1;
	self.lastOffset = offset;
	self.lastLimit = limit;
	if (self.testRows == nil) return [super objectEnumeratorFromRow: offset limit: limit error: error];
	NSUInteger failAfter = self.failAfterRow;
	if (self.failOnSliceCall != 0 && self.sliceEnumerateCalls != self.failOnSliceCall) failAfter = NSNotFound;
	return [[MADTestSliceEnumerator alloc] initWithRows: self.testRows
											 failAfter: failAfter
												 error: self.readError];
}
@end

@interface MADTestExportDocument : NSObject <MADDocumentDataProtocol>
@property (nonatomic, strong) MADDataTableFast *dataTable;
@property (nonatomic, strong) MADQueryFull *mainQuery;
@property (nonatomic, assign) NSUInteger numberOfResults;
@end

@implementation MADTestExportDocument
@synthesize dataTable = _testDataTable;
@synthesize mainQuery = _testMainQuery;
- (RptqStoreContext *)storeContext { return nil; }
- (RptqDocument *)activeDocumentModel { return nil; }
- (MADDatabase *)database { return nil; }
- (NSURL *)urlDataTableCache { return nil; }
- (MADDataResult *)currentResult { return nil; }
- (MADDataResult *)pendingResult { return nil; }
- (NSDictionary<NSNumber *, MADDataResult *> *)nodeResults { return @{}; }
- (void)setNodeResults:(NSDictionary<NSNumber *, MADDataResult *> *)results { (void)results; }
- (MADDataResult *)beginRefreshResultWithError:(NSError **)error { (void)error; return nil; }
- (BOOL)publishPendingResultWithError:(NSError **)error { (void)error; return NO; }
- (void)discardPendingResult {}
- (BOOL)didRefresh { return NO; }
- (void)setRefreshed:(BOOL)refreshed { (void)refreshed; }
- (BOOL)limitResultsDesignMode { return NO; }
- (void)setLimitResultsDesignMode:(BOOL)value { (void)value; }
- (void)updateDatabaseWithConnection:(MADDatabaseConnection *)connection { (void)connection; }
- (void)resetCache {}
- (void)dataTableSetDataDelegate:(id <MADDataProtocol>)delegate { (void)delegate; }
- (void)dataTableSort:(RptqQuery *)query { (void)query; }
- (BOOL)dataTableMakeCache { return NO; }
@end

@interface MADTestDecimalSchemaField : RptqDatabaseSchemaField
@property (nonatomic, assign) int16_t testDecimals;
@end

@implementation MADTestDecimalSchemaField
- (int16_t)decimals { return self.testDecimals; }
@end

@interface MADTestTypedSchemaField : RptqDatabaseSchemaField
@property (nonatomic, assign) int16_t testDataType;
@property (nonatomic, assign) int16_t testDecimals;
@end

@implementation MADTestTypedSchemaField
- (int16_t)dataType { return self.testDataType; }
- (int16_t)decimals { return self.testDecimals; }
- (NSString *)name { return nil; }
- (RptqDatabaseSchemaTable *)inTable { return nil; }
@end

static MADTestExportDocument *MADTestTextExportDocument(NSString *directory,
														 NSArray <NSString *> *columnKeys,
														 NSArray <NSDictionary *> *rows,
														 NSUInteger reportedRows,
														 NSDictionary <NSString *, RptqDatabaseSchemaField *> *fields) {
	MADTestCountingTable *table = [[MADTestCountingTable alloc] initWithId: 9911
															cacheDirectory: [NSURL fileURLWithPath: directory]];
	for (NSString *columnKey in columnKeys) {
		MADDataColumn *column = [[MADDataColumn alloc] initWithIdentifier: columnKey];
		column.type = MADDataTypeString;
		[table addColumn: column];
	}
	table.testRows = rows;
	table.failAfterRow = NSNotFound;
	MADTestExportDocument *document = [[MADTestExportDocument alloc] init];
	document.dataTable = table;
	MADTestExportQuery *query = [[MADTestExportQuery alloc] init];
	query.fieldKeys = [NSMutableArray arrayWithArray: columnKeys];
	query.fields = [NSMutableDictionary dictionary];
	if (fields != nil) [query.fields addEntriesFromDictionary: fields];
	document.mainQuery = query;
	document.numberOfResults = reportedRows;
	return document;
}

static MADTestExportDocument *MADTestExactExportDocument(NSString *directory,
														 NSArray<NSString *> *columnKeys,
														 NSArray<NSNumber *> *columnTypes,
														 NSArray<NSDictionary *> *rows,
														 NSDictionary<NSString *, RptqDatabaseSchemaField *> *fields) {
	MADTestCountingTable *table = [[MADTestCountingTable alloc] initWithId: 9912
															cacheDirectory: [NSURL fileURLWithPath: directory]];
	NSUInteger index = 0;
	for (NSString *columnKey in columnKeys) {
		MADDataColumn *column = [[MADDataColumn alloc] initWithIdentifier: columnKey];
		column.fieldName = columnKey;
		column.type = index < columnTypes.count ? (MADDataType)columnTypes[index].intValue : MADDataTypeString;
		[table addColumn: column];
		index++;
	}
	table.testRows = rows;
	table.failAfterRow = NSNotFound;
	MADTestExportDocument *document = [[MADTestExportDocument alloc] init];
	document.dataTable = table;
	MADTestExportQuery *query = [[MADTestExportQuery alloc] init];
	query.fieldKeys = [NSMutableArray arrayWithArray: columnKeys];
	query.fields = [NSMutableDictionary dictionary];
	if (fields != nil) [query.fields addEntriesFromDictionary: fields];
	document.mainQuery = query;
	document.numberOfResults = rows.count;
	return document;
}

static NSString *MADTestTextTemporaryDirectory(void) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	return directory;
}

static NSData *MADTestTextExportedData(MADTestExportDocument *document, NSURL *url, NSError **error) {
	BOOL exported = [[[MADReportExporterText alloc] init] exportDocument: document
																   toURL: url
																 options: MADReportExportOptionsNone
																   error: error];
	return exported ? [NSData dataWithContentsOfURL: url] : nil;
}

static NSString *MADTestTextStringFromData(NSData *data) {
	return data != nil ? [[NSString alloc] initWithData: data encoding: NSUTF8StringEncoding] : nil;
}

static BOOL MADTestTextNoStagingFiles(NSString *directory) {
	for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath: directory error: NULL]) {
		if ([name hasPrefix: @".mad-export-"]) return NO;
	}
	return YES;
}

static int MADTestDuplicateDescriptor(int descriptor) {
#if defined(_WIN32)
	return _dup(descriptor);
#else
	return dup(descriptor);
#endif
}

static int MADTestReplaceDescriptor(int source, int destination) {
#if defined(_WIN32)
	return _dup2(source, destination);
#else
	return dup2(source, destination);
#endif
}

static int MADTestFileDescriptor(FILE *file) {
#if defined(_WIN32)
	return _fileno(file);
#else
	return fileno(file);
#endif
}

static void MADTestCloseDescriptor(int descriptor) {
#if defined(_WIN32)
	_close(descriptor);
#else
	close(descriptor);
#endif
}

static MADHeadlessDocument *AppleElementFailureDocument(BOOL barcode, NSString **outError);

// A formatter row enumerator that yields its good rows and then stops with a read
// failure, so tests can exercise the shared formatter error path instead of an
// element's per-row data read.
@interface MADEnumerationErrorEnumerator : NSEnumerator
@property (nonatomic, strong) NSArray *rows;
@property (nonatomic, assign) NSUInteger index;
@property (nonatomic, strong) NSError *failure;
@property (nonatomic, assign) BOOL failed;
@end

@implementation MADEnumerationErrorEnumerator
- (id)nextObject {
	if (self.index < self.rows.count) return self.rows[self.index++];
	self.failed = YES;
	return nil;
}
- (NSError *)error {
	return self.failed ? self.failure : nil;
}
@end

@interface MADElementErrorInjectingDocument : MADHeadlessDocument
@property (nonatomic, assign) NSUInteger injectAfterReads;
@property (nonatomic, assign) NSUInteger selectedReads;
@property (nonatomic, assign) NSUInteger rowReads;
@property (nonatomic, assign) NSUInteger successfulReads;
@property (nonatomic, assign) BOOL injectOnRowRead;
@property (nonatomic, assign) NSUInteger totalColumnReads;
@property (nonatomic, assign) NSUInteger totalRowReads;
@property (nonatomic, assign) BOOL injectEnumerationError;
@end

@implementation MADElementErrorInjectingDocument

- (NSEnumerator *)enumeratorForReportData {
	if (!self.injectEnumerationError) return [super enumeratorForReportData];
	MADEnumerationErrorEnumerator *enumerator = [[MADEnumerationErrorEnumerator alloc] init];
	enumerator.rows = @[ @{ MADIdentifierROWID: @1, @"name": @"one" } ];
	enumerator.failure = [NSError errorWithDomain: @"MADTest" code: 12
										userInfo: @{ NSLocalizedDescriptionKey: @"forced enumeration failure" }];
	return enumerator;
}

- (BOOL)injectErrorAtCount:(NSUInteger)count {
	if (self.injectAfterReads == 0 || count <= self.injectAfterReads) return NO;
	MADDataTableFast *table = self.currentResult.dataTable;
	if (table != nil) [table closeConnections];
	MADDataTableFast *plainTable = self.dataTable;
	if (plainTable != nil && plainTable != table) [plainTable closeConnections];
	return YES;
}

- (NSDictionary *)dataForRow:(NSUInteger)rowID
					  column:(NSString *)columnKey
					   error:(NSError * __autoreleasing *)error {
	self.totalColumnReads++;
	if (self.injectOnRowRead) {
		NSDictionary *result = [super dataForRow:rowID column:columnKey error:error];
		if (error == NULL || *error == nil) self.successfulReads++;
		return result;
	}
	self.selectedReads++;
	if ([self injectErrorAtCount: self.selectedReads]) {
		return [super dataForRow:rowID column:columnKey error:error];
	}
	NSDictionary *result = [super dataForRow:rowID column:columnKey error:error];
	if (error == NULL || *error == nil) self.successfulReads++;
	return result;
}

- (NSDictionary *)dataForRow:(NSUInteger)rowID error:(NSError * __autoreleasing *)error {
	self.totalRowReads++;
	if (!self.injectOnRowRead) {
		return [super dataForRow:rowID error:error];
	}
	self.rowReads++;
	if ([self injectErrorAtCount: self.rowReads]) {
		return [super dataForRow:rowID error:error];
	}
	NSDictionary *result = [super dataForRow:rowID error:error];
	if (error == NULL || *error == nil) self.successfulReads++;
	return result;
}

@end

@interface MADReportExporterTests : XCTestCase
@end

#define MAD_PREP_CHECK(condition, message) XCTAssertTrue((condition), @"%s", message)
#define MAD_PREP_EQUAL(actual, expected, message) XCTAssertEqualObjects((actual), (expected), @"%s", message)
#define MAD_PREP_REFRESH(document, error) MADReportExporterRefreshDocument((document), (error))

static BOOL MADCompositionCreateSource(NSURL *url, NSArray<NSString *> *statements);
static MADHeadlessDocument *MADCompositionDocument(NSString *name, NSURL *sourceURL,
												   NSString *tableName, NSArray<NSString *> *activeFields,
												   NSString **outError);
static RptqQueryField *MADRenderTestFieldNamed(RptqQuery *query, NSString *schemaName);

static void MADPreparedTestAddElement(RptqStoreContext *context, RptqDocumentSection *section,
									  RptqDocumentElement *element, CGFloat x, CGFloat y,
									  CGFloat width, CGFloat height) {
	[element setSizeWidth:(float)width height:(float)height];
	[section addDocumentObject:element withDropPoint:CGPointMake(x, y) managedObjectContext:context];
	element.inSectionRow = section.hasRows.firstObject;
}

static NSArray<MADReportLineRepresentation *> *MADPreparedTestPageLines(
		MADReportPageBuilder *builder, NSUInteger pageIndex, CGRect pageRect,
		NSError **outError) {
	NSError *error = nil;
	MADReportPageRepresentation *page = [builder buildPageAtIndex:pageIndex
														inPageRect:pageRect
															  draw:NULL
															 error:&error];
	if (outError != NULL) *outError = error;
	NSMutableArray<MADReportLineRepresentation *> *lines = [NSMutableArray array];
	if (page == nil) return lines;
	for (MADReportSectionRepresentation *section in [page allSections]) {
		for (MADReportSectionRowsRepresentation *row in [section allRows]) {
			for (MADReportLineRepresentation *line in [row allLines]) {
				[lines addObject:line];
			}
		}
	}
	return lines;
}

static NSArray<MADReportLineRepresentation *> *MADPreparedTestLinesOfType(
		NSArray<MADReportLineRepresentation *> *lines, MADPrintPageElementType type) {
	NSMutableArray<MADReportLineRepresentation *> *matching = [NSMutableArray array];
	for (MADReportLineRepresentation *line in lines) {
		if (line.elementType == type) [matching addObject:line];
	}
	return matching;
}

static BOOL MADPreparedTestAllStylesEqual(NSArray<MADReportLineRepresentation *> *lines,
										  MADReportLineStyle *style) {
	if (lines.count == 0 || style == nil) return NO;
	for (MADReportLineRepresentation *line in lines) {
		if (line.style != style) return NO;
	}
	return YES;
}

static void MADPreparedTestRun(void) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:NULL error:NULL];
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"prepared.sqlite"]];
	NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject:@"CREATE TABLE items (id INTEGER, name TEXT);"];
	for (NSUInteger i = 1; i <= 120; i++) {
		[statements addObject:[NSString stringWithFormat:@"INSERT INTO items VALUES (%lu, 'name%03lu');",
														 (unsigned long)i, (unsigned long)i]];
	}
	MAD_PREP_CHECK(MADCompositionCreateSource(sourceURL, statements), "prepared source written");
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionDocument(@"Prepared.mad", sourceURL, @"items",
														   @[@"id", @"name"], &errorDescription);
	MAD_PREP_CHECK(document != nil, "prepared document opened");
	if (document == nil) return;
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *nameField = query ? MADRenderTestFieldNamed(query, @"name") : nil;
	RptqDocumentSection *detail = model.hasDetailSection;
	MAD_PREP_CHECK(nameField != nil && detail != nil, "prepared layout field and detail band exist");
	if (nameField == nil || detail == nil) return;

	RptqDocumentElementLabel *label =
		(RptqDocumentElementLabel *)[context insertObjectForEntity:NSStringFromClass([RptqDocumentElementLabel class]) identifier:0];
	label.type = MADPrintPageElementTypeLabelStatic;
	label.text = @"PREPARED";
	label.fontname = @"Helvetica";
	label.fontsize = 12.0;
	MAD_PREP_CHECK(label.textStyle != nil && label.alignment != nil &&
				   label.margin != nil && label.padding != nil && label.rect != nil,
				   "prepared label satellites exist");
	if (!(label.textStyle && label.alignment && label.margin && label.padding && label.rect)) return;
	label.textStyle.bold = YES;
	label.alignment.horizontal = (int16_t)MADHorizontalAlignmentCenter;
	MADPreparedTestAddElement(context, detail, label, 10, 2, 90, 14);

	RptqDocumentElementLabelDataField *field =
		(RptqDocumentElementLabelDataField *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementLabelDataField class]) identifier:0];
	field.type = MADPrintPageElementTypeLabelDynamic;
	field.referencesQueryField = nameField;
	field.fontname = @"Courier";
	field.fontsize = 9.0;
	MAD_PREP_CHECK(field.textStyle != nil && field.alignment != nil, "prepared field satellites exist");
	if (!(field.textStyle && field.alignment)) return;
	field.textStyle.italic = YES;
	field.alignment.horizontal = (int16_t)MADHorizontalAlignmentRight;
	MADPreparedTestAddElement(context, detail, field, 110, 2, 90, 14);

	NSError *error = nil;
	MAD_PREP_CHECK([context save:&error], "prepared document saved");
	[document invalidateQueryAndModelCaches];
	MAD_PREP_CHECK(MAD_PREP_REFRESH(document, &error), "prepared document refreshed");
	MADReportPageBuilder *builder = [[MADReportPageBuilder alloc] initWithDataSource:document];
	NSError *prepareError = nil;
	MAD_PREP_CHECK([MADReportPageBuilder prepareDocumentForRender:document error:&prepareError],
				   "prepared document formatted");
	CGRect trim = [MADReportPageBuilder pageTrimBoxForDocument:document];
	NSUInteger pageCount = document.reportFormatter.numberOfPages;
	MAD_PREP_CHECK(pageCount > 1, "prepared report spans pages");

	NSError *pageError = nil;
	NSArray<MADReportLineRepresentation *> *page0Lines = MADPreparedTestPageLines(builder, 0, trim, &pageError);
	MAD_PREP_CHECK(pageError == nil && page0Lines.count > 0, "initial page 0 builds");
	NSArray<MADReportLineRepresentation *> *staticLines =
		MADPreparedTestLinesOfType(page0Lines, MADPrintPageElementTypeLabelStatic);
	NSArray<MADReportLineRepresentation *> *dynamicLines =
		MADPreparedTestLinesOfType(page0Lines, MADPrintPageElementTypeLabelDynamic);
	MAD_PREP_CHECK(staticLines.count >= 2 && dynamicLines.count >= 2,
				   "page 0 places each definition on multiple rows");
	MADReportLineRepresentation *firstStatic = staticLines.firstObject;
	MADReportLineStyle *staticStyle = firstStatic.style;
	MADReportLineStyle *dynamicStyle = dynamicLines.firstObject.style;
	MAD_PREP_CHECK(MADPreparedTestAllStylesEqual(staticLines, staticStyle),
				   "one style object is shared by all static placements");
	MAD_PREP_CHECK(MADPreparedTestAllStylesEqual(dynamicLines, dynamicStyle),
				   "one style object is shared by all dynamic placements");
	MAD_PREP_CHECK(staticStyle != nil && dynamicStyle != nil && staticStyle != dynamicStyle,
				   "distinct definitions have distinct style objects");
	MAD_PREP_CHECK(staticStyle.fontSize == 12.0 && staticStyle.bold && !staticStyle.italic &&
				   staticStyle.horizontalAlignment == MADHorizontalAlignmentCenter &&
				   [staticStyle.fontName isEqualToString:@"Helvetica"],
				   "static style carries the definition's typography and alignment");
	MAD_PREP_CHECK(dynamicStyle.fontSize == 9.0 && dynamicStyle.italic &&
				   dynamicStyle.horizontalAlignment == MADHorizontalAlignmentRight &&
				   [dynamicStyle.fontName isEqualToString:@"Courier"],
				   "dynamic style carries the definition's typography and alignment");
	CGRect originalFrame = firstStatic.frame;
	MAD_PREP_CHECK(fabs(originalFrame.origin.x - (trim.origin.x + 10.0)) < 0.001 &&
				   fabs(originalFrame.size.width - 90.0) < 0.001 &&
				   fabs(originalFrame.size.height - 14.0) < 0.001,
				   "first placement offsets the prepared local frame by the section origin");
	MAD_PREP_CHECK(staticLines.count > 1 &&
				   fabs(staticLines[1].frame.origin.y - originalFrame.origin.y) > 0.5,
				   "each placement uses its own section origin with the same prepared style");
	MAD_PREP_CHECK(MADPreparedTestAllStylesEqual(staticLines, staticStyle) &&
				   [firstStatic text] != nil && [[firstStatic text] isEqualToString:@"PREPARED"],
				   "initial static line text is resolved");

	NSArray<MADReportLineRepresentation *> *page1Lines = MADPreparedTestPageLines(builder, 1, trim, &pageError);
	MAD_PREP_CHECK(pageError == nil && page1Lines.count > 0, "second page builds with the same builder");
	NSArray<MADReportLineRepresentation *> *page1Static =
		MADPreparedTestLinesOfType(page1Lines, MADPrintPageElementTypeLabelStatic);
	MAD_PREP_CHECK(MADPreparedTestAllStylesEqual(page1Static, staticStyle),
				   "the same definition reuses its style across pages");

	// Reposition: the cached local frame and style must be invalidated by the revision.
	[label setOriginPoint:CGPointMake(25, 7)];
	pageError = nil;
	NSArray<MADReportLineRepresentation *> *repositionLines = MADPreparedTestPageLines(builder, 0, trim, &pageError);
	staticLines = MADPreparedTestLinesOfType(repositionLines, MADPrintPageElementTypeLabelStatic);
	MAD_PREP_CHECK(pageError == nil && staticLines.count > 0, "repositioned page builds");
	MADReportLineRepresentation *repositioned = staticLines.firstObject;
	MAD_PREP_CHECK(fabs(repositioned.frame.origin.x - (originalFrame.origin.x + 15.0)) < 0.001 &&
				   fabs(repositioned.frame.origin.y - (originalFrame.origin.y + 5.0)) < 0.001,
				   "reposition invalidates the prepared frame");
	MAD_PREP_CHECK(repositioned.style != staticStyle &&
				   MADPreparedTestAllStylesEqual(staticLines, repositioned.style),
				   "reposition invalidates the prepared style");
	MADReportLineStyle *previousStyle = repositioned.style;
	CGRect repositionFrame = repositioned.frame;
	MAD_PREP_CHECK(firstStatic.style == staticStyle &&
				   fabs(firstStatic.frame.origin.x - originalFrame.origin.x) < 0.001 &&
				   fabs(firstStatic.frame.origin.y - originalFrame.origin.y) < 0.001,
				   "an earlier page snapshot keeps its frame and style after invalidation");

	// Resize.
	[label setSizeWidth:120 height:24];
	pageError = nil;
	NSArray<MADReportLineRepresentation *> *resizeLines = MADPreparedTestPageLines(builder, 0, trim, &pageError);
	staticLines = MADPreparedTestLinesOfType(resizeLines, MADPrintPageElementTypeLabelStatic);
	MAD_PREP_CHECK(pageError == nil && staticLines.count > 0, "resized page builds");
	MADReportLineRepresentation *resized = staticLines.firstObject;
	MAD_PREP_CHECK(fabs(resized.frame.origin.x - repositionFrame.origin.x) < 0.001 &&
				   fabs(resized.frame.origin.y - repositionFrame.origin.y) < 0.001 &&
				   fabs(resized.frame.size.width - 120.0) < 0.001 &&
				   fabs(resized.frame.size.height - 24.0) < 0.001,
				   "resize updates the prepared local frame");
	MAD_PREP_CHECK(resized.style != previousStyle, "resize invalidates the prepared style object");
	previousStyle = resized.style;
	CGRect resizedFrame = resized.frame;

	// Spacing (margin and padding sides feed the derived frame).
	label.margin.left = 3.0f;
	label.margin.top = 4.0f;
	label.padding.right = 2.0f;
	pageError = nil;
	NSArray<MADReportLineRepresentation *> *spacingLines = MADPreparedTestPageLines(builder, 0, trim, &pageError);
	staticLines = MADPreparedTestLinesOfType(spacingLines, MADPrintPageElementTypeLabelStatic);
	MAD_PREP_CHECK(pageError == nil && staticLines.count > 0, "spaced page builds");
	MADReportLineRepresentation *spaced = staticLines.firstObject;
	MAD_PREP_CHECK(fabs(spaced.frame.origin.x - (resizedFrame.origin.x + 3.0)) < 0.001 &&
				   fabs(spaced.frame.origin.y - (resizedFrame.origin.y + 4.0)) < 0.001 &&
				   fabs(spaced.frame.size.width - (resizedFrame.size.width + 2.0)) < 0.001 &&
				   fabs(spaced.frame.size.height - resizedFrame.size.height) < 0.001,
				   "spacing changes invalidate the prepared frame");
	MAD_PREP_CHECK(spaced.style != previousStyle, "spacing edits invalidate the prepared style object");
	previousStyle = spaced.style;
	CGRect spacedFrame = spaced.frame;

	// Typography.
	label.fontsize = 15.0;
	label.fontname = @"Times New Roman";
	label.textStyle.bold = NO;
	label.textStyle.italic = YES;
	label.textStyle.underline = YES;
	label.textStyle.strikethrough = YES;
	pageError = nil;
	NSArray<MADReportLineRepresentation *> *typographyLines = MADPreparedTestPageLines(builder, 0, trim, &pageError);
	staticLines = MADPreparedTestLinesOfType(typographyLines, MADPrintPageElementTypeLabelStatic);
	MAD_PREP_CHECK(pageError == nil && staticLines.count > 0, "typography page builds");
	MADReportLineRepresentation *typography = staticLines.firstObject;
	MAD_PREP_CHECK(typography.style != previousStyle &&
				   MADPreparedTestAllStylesEqual(staticLines, typography.style),
				   "typography edits replace the shared style object");
	MAD_PREP_CHECK(typography.style.fontSize == 15.0 && !typography.style.bold &&
				   typography.style.italic && typography.style.underline &&
				   typography.style.strikethrough &&
				   [typography.style.fontName isEqualToString:@"Times New Roman"],
				   "typography edits take effect on the next placement");
	MAD_PREP_CHECK(fabs(typography.frame.origin.x - spacedFrame.origin.x) < 0.001 &&
				   fabs(typography.frame.origin.y - spacedFrame.origin.y) < 0.001 &&
				   fabs(typography.frame.size.width - spacedFrame.size.width) < 0.001 &&
				   fabs(typography.frame.size.height - spacedFrame.size.height) < 0.001,
				   "typography does not change element geometry");
	previousStyle = typography.style;

	// Alignment.
	label.alignment.horizontal = (int16_t)MADHorizontalAlignmentRight;
	pageError = nil;
	NSArray<MADReportLineRepresentation *> *alignmentLines = MADPreparedTestPageLines(builder, 0, trim, &pageError);
	staticLines = MADPreparedTestLinesOfType(alignmentLines, MADPrintPageElementTypeLabelStatic);
	MAD_PREP_CHECK(pageError == nil && staticLines.count > 0 &&
				   staticLines.firstObject.style != previousStyle &&
				   staticLines.firstObject.style.horizontalAlignment == MADHorizontalAlignmentRight,
				   "alignment edits take effect on the next placement");
	previousStyle = staticLines.firstObject.style;
	CGRect alignmentFrame = staticLines.firstObject.frame;

	// Undo/redo revert: restoring the original definition through the setters.
	[label setOriginPoint:CGPointMake(10, 2)];
	[label setSizeWidth:90 height:14];
	label.margin.left = 0.0f;
	label.margin.top = 0.0f;
	label.padding.right = 0.0f;
	label.fontsize = 12.0;
	label.fontname = @"Helvetica";
	label.textStyle.bold = YES;
	label.textStyle.italic = NO;
	label.textStyle.underline = NO;
	label.textStyle.strikethrough = NO;
	label.alignment.horizontal = (int16_t)MADHorizontalAlignmentCenter;
	pageError = nil;
	NSArray<MADReportLineRepresentation *> *revertedLines = MADPreparedTestPageLines(builder, 0, trim, &pageError);
	staticLines = MADPreparedTestLinesOfType(revertedLines, MADPrintPageElementTypeLabelStatic);
	MAD_PREP_CHECK(pageError == nil && staticLines.count > 0, "reverted page builds");
	MADReportLineRepresentation *reverted = staticLines.firstObject;
	MAD_PREP_CHECK(reverted.style != previousStyle &&
				   MADPreparedTestAllStylesEqual(staticLines, reverted.style),
				   "reverting the definition replaces the prepared style");
	MAD_PREP_CHECK(fabs(reverted.frame.origin.x - originalFrame.origin.x) < 0.001 &&
				   fabs(reverted.frame.origin.y - originalFrame.origin.y) < 0.001 &&
				   fabs(reverted.frame.size.width - originalFrame.size.width) < 0.001 &&
				   fabs(reverted.frame.size.height - originalFrame.size.height) < 0.001,
				   "reverting restores the original prepared frame");
	MAD_PREP_CHECK(reverted.style.fontSize == 12.0 && reverted.style.bold &&
				   !reverted.style.italic && !reverted.style.underline &&
				   !reverted.style.strikethrough &&
				   reverted.style.horizontalAlignment == MADHorizontalAlignmentCenter &&
				   [reverted.style.fontName isEqualToString:@"Helvetica"],
				   "reverting restores the original style values");
	MADReportLineStyle *revertedStyle = reverted.style;
	CGRect revertedFrame = reverted.frame;
	MAD_PREP_CHECK(fabs(alignmentFrame.origin.x - spacedFrame.origin.x) < 0.001,
				   "alignment does not change the prepared frame");

	// Zoom/viewport: a different page-rect origin offsets the placement without a
	// new definition revision, so the prepared definition is reused.
	CGRect shiftedTrim = CGRectOffset(trim, 12.0, 20.0);
	pageError = nil;
	NSArray<MADReportLineRepresentation *> *zoomedLines = MADPreparedTestPageLines(builder, 0, shiftedTrim, &pageError);
	staticLines = MADPreparedTestLinesOfType(zoomedLines, MADPrintPageElementTypeLabelStatic);
	MAD_PREP_CHECK(pageError == nil && staticLines.count > 0 &&
				   staticLines.firstObject.style == revertedStyle,
				   "a viewport offset reuses the prepared definition");
	MAD_PREP_CHECK(fabs(staticLines.firstObject.frame.origin.x - (revertedFrame.origin.x + 12.0)) < 0.001 &&
				   fabs(staticLines.firstObject.frame.origin.y - (revertedFrame.origin.y + 20.0)) < 0.001 &&
				   fabs(staticLines.firstObject.frame.size.width - revertedFrame.size.width) < 0.001,
				   "a viewport offset keeps local geometry and adds the actual origin");

	// Repagination: growing the element grows the derived section height and page count.
	[label setOriginPoint:CGPointMake(10, 120)];
	[label setSizeWidth:90 height:150];
	[document invalidateQueryAndModelCaches];
	MAD_PREP_CHECK(MAD_PREP_REFRESH(document, &error), "repagination change refreshes");
	MAD_PREP_CHECK([MADReportPageBuilder prepareDocumentForRender:document error:&error],
				   "repagination change reformats");
	NSUInteger repaginatedPages = document.reportFormatter.numberOfPages;
	MAD_PREP_CHECK(repaginatedPages > pageCount, "element growth increases the page count");
	pageError = nil;
	NSArray<MADReportLineRepresentation *> *repaginatedLines = MADPreparedTestPageLines(builder, 0, trim, &pageError);
	staticLines = MADPreparedTestLinesOfType(repaginatedLines, MADPrintPageElementTypeLabelStatic);
	MAD_PREP_CHECK(pageError == nil && staticLines.count > 0, "repaginated page builds with the reused builder");
	MAD_PREP_CHECK(staticLines.firstObject.style != revertedStyle &&
				   fabs(staticLines.firstObject.frame.origin.x - revertedFrame.origin.x) < 0.001 &&
				   fabs(staticLines.firstObject.frame.size.width - 90.0) < 0.001 &&
				   fabs(staticLines.firstObject.frame.size.height - 150.0) < 0.001,
				   "repagination invalidates the prepared definition");
	MADReportLineStyle *repaginatedStyle = staticLines.firstObject.style;

	// Deletion: removing the definition from the section row drops its lines and
	// restores the original page count (the dynamic field has the original height).
	RptqDocumentSectionRows *row = detail.hasRows.firstObject;
	MAD_PREP_CHECK(row != nil, "detail row exists");
	if (row == nil) return;
	NSMutableOrderedSet *objects = [row.hasObjects mutableCopy];
	[objects removeObject:label];
	row.hasObjects = objects;
	label.inSectionRow = nil;
	[document invalidateQueryAndModelCaches];
	MAD_PREP_CHECK(MAD_PREP_REFRESH(document, &error), "deletion refreshes");
	MAD_PREP_CHECK([MADReportPageBuilder prepareDocumentForRender:document error:&error],
				   "deletion reformats");
	MAD_PREP_CHECK(document.reportFormatter.numberOfPages == pageCount,
				   "deleting the tall label restores the original page count");
	pageError = nil;
	NSArray<MADReportLineRepresentation *> *deletedLines = MADPreparedTestPageLines(builder, 0, trim, &pageError);
	MAD_PREP_CHECK(pageError == nil && deletedLines.count > 0, "deleted-definition page builds");
	MAD_PREP_CHECK(MADPreparedTestLinesOfType(deletedLines, MADPrintPageElementTypeLabelStatic).count == 0 &&
				   MADPreparedTestLinesOfType(deletedLines, MADPrintPageElementTypeLabelDynamic).count >= 2,
				   "deleted definition disappears while other definitions remain");
	MAD_PREP_CHECK([firstStatic text] != nil && [[firstStatic text] isEqualToString:@"PREPARED"] &&
				   firstStatic.style == staticStyle,
				   "the snapshot page built before deletion still holds its line");

	// Replacement: a new definition object with new geometry and style is rendered
	// by the same builder; the cached old definition is not reused.
	RptqDocumentElementLabel *replacement =
		(RptqDocumentElementLabel *)[context insertObjectForEntity:NSStringFromClass([RptqDocumentElementLabel class]) identifier:0];
	replacement.type = MADPrintPageElementTypeLabelStatic;
	replacement.text = @"REPLACED";
	replacement.fontname = @"Georgia";
	replacement.fontsize = 10.0;
	MAD_PREP_CHECK(replacement.textStyle != nil && replacement.alignment != nil &&
				   replacement.rect != nil, "replacement satellites exist");
	if (!(replacement.textStyle && replacement.alignment && replacement.rect)) return;
	replacement.alignment.horizontal = (int16_t)MADHorizontalAlignmentLeft;
	[replacement setSizeWidth:80 height:16];
	[replacement setOriginPoint:CGPointMake(30, 5)];
	objects = [row.hasObjects mutableCopy];
	[objects addObject:replacement];
	row.hasObjects = objects;
	replacement.inSectionRow = row;
	[document invalidateQueryAndModelCaches];
	MAD_PREP_CHECK(MAD_PREP_REFRESH(document, &error), "replacement refreshes");
	MAD_PREP_CHECK([MADReportPageBuilder prepareDocumentForRender:document error:&error],
				   "replacement reformats");
	pageError = nil;
	NSArray<MADReportLineRepresentation *> *replacementLines = MADPreparedTestPageLines(builder, 0, trim, &pageError);
	staticLines = MADPreparedTestLinesOfType(replacementLines, MADPrintPageElementTypeLabelStatic);
	MAD_PREP_CHECK(pageError == nil && staticLines.count >= 2, "replacement page builds");
	MADReportLineRepresentation *replaced = staticLines.firstObject;
	MAD_PREP_CHECK(replaced.style != repaginatedStyle && replaced.style != staticStyle &&
				   MADPreparedTestAllStylesEqual(staticLines, replaced.style),
				   "replacement gets its own prepared style");
	MAD_PREP_CHECK([replaced text] != nil && [[replaced text] isEqualToString:@"REPLACED"] &&
				   fabs(replaced.frame.origin.x - (trim.origin.x + 30.0)) < 0.001 &&
				   fabs(replaced.frame.size.width - 80.0) < 0.001 &&
				   fabs(replaced.frame.size.height - 16.0) < 0.001,
				   "replacement text and geometry are rendered");
	MAD_PREP_CHECK(replaced.style.fontSize == 10.0 && !replaced.style.bold &&
				   replaced.style.horizontalAlignment == MADHorizontalAlignmentLeft &&
				   [replaced.style.fontName isEqualToString:@"Georgia"],
				   "replacement typography and alignment are rendered");
	MAD_PREP_CHECK([firstStatic text] != nil && [[firstStatic text] isEqualToString:@"PREPARED"],
				   "the earlier snapshot is still not aliased by the replacement");

	// A second document has its own definitions and cache; alternating builders
	// keeps each document's placement and style isolated (simultaneous exports use
	// independent builders).
	NSString *secondError = nil;
	MADHeadlessDocument *secondDocument = MADCompositionDocument(@"Second.mad", sourceURL, @"items",
																 @[@"id", @"name"], &secondError);
	MAD_PREP_CHECK(secondDocument != nil, "second document opened");
	if (secondDocument == nil) return;
	RptqStoreContext *secondContext = secondDocument.storeContext;
	RptqDocument *secondModel = [RptqDocument newDocumentReadFromManagedObjectContext:secondContext];
	RptqQuery *secondQuery = secondModel.mainQuery;
	RptqQueryField *secondNameField = secondQuery ? MADRenderTestFieldNamed(secondQuery, @"name") : nil;
	RptqDocumentSection *secondDetail = secondModel.hasDetailSection;
	MAD_PREP_CHECK(secondNameField != nil && secondDetail != nil, "second document layout exists");
	if (secondNameField == nil || secondDetail == nil) return;
	RptqDocumentElementLabel *secondLabel =
		(RptqDocumentElementLabel *)[secondContext insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementLabel class]) identifier:0];
	secondLabel.type = MADPrintPageElementTypeLabelStatic;
	secondLabel.text = @"SECOND";
	secondLabel.fontname = @"Menlo";
	secondLabel.fontsize = 8.0;
	MAD_PREP_CHECK(secondLabel.textStyle != nil && secondLabel.alignment != nil &&
				   secondLabel.rect != nil, "second label satellites exist");
	if (!(secondLabel.textStyle && secondLabel.alignment && secondLabel.rect)) return;
	secondLabel.textStyle.underline = YES;
	MADPreparedTestAddElement(secondContext, secondDetail, secondLabel, 40, 6, 70, 12);
	RptqDocumentElementLabelDataField *secondField =
		(RptqDocumentElementLabelDataField *)[secondContext insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementLabelDataField class]) identifier:0];
	secondField.type = MADPrintPageElementTypeLabelDynamic;
	secondField.referencesQueryField = secondNameField;
	MAD_PREP_CHECK(secondField.textStyle != nil && secondField.alignment != nil &&
				   secondField.rect != nil, "second field satellites exist");
	if (!(secondField.textStyle && secondField.alignment && secondField.rect)) return;
	MADPreparedTestAddElement(secondContext, secondDetail, secondField, 120, 6, 70, 12);
	NSError *secondSaveError = nil;
	MAD_PREP_CHECK([secondContext save:&secondSaveError], "second document saved");
	[secondDocument invalidateQueryAndModelCaches];
	MAD_PREP_CHECK(MAD_PREP_REFRESH(secondDocument, &secondSaveError), "second document refreshed");
	MADReportPageBuilder *secondBuilder = [[MADReportPageBuilder alloc] initWithDataSource:secondDocument];
	MAD_PREP_CHECK([MADReportPageBuilder prepareDocumentForRender:secondDocument error:&secondSaveError],
				   "second document formatted");
	CGRect secondTrim = [MADReportPageBuilder pageTrimBoxForDocument:secondDocument];
	NSError *secondPageError = nil;
	NSArray<MADReportLineRepresentation *> *secondLines = MADPreparedTestPageLines(secondBuilder, 0, secondTrim, &secondPageError);
	NSArray<MADReportLineRepresentation *> *secondStatic =
		MADPreparedTestLinesOfType(secondLines, MADPrintPageElementTypeLabelStatic);
	MAD_PREP_CHECK(secondPageError == nil && secondStatic.count > 0, "second document page builds");
	MADReportLineRepresentation *secondLine = secondStatic.firstObject;
	MAD_PREP_CHECK([secondLine text] != nil && [[secondLine text] isEqualToString:@"SECOND"] &&
				   secondLine.style.underline && secondLine.style.fontSize == 8.0 &&
				   [secondLine.style.fontName isEqualToString:@"Menlo"] &&
				   fabs(secondLine.frame.origin.x - (secondTrim.origin.x + 40.0)) < 0.001 &&
				   fabs(secondLine.frame.size.width - 70.0) < 0.001,
				   "second document renders its own definition");
	MAD_PREP_CHECK(secondLine.style != replaced.style, "separate documents use separate prepared styles");
	pageError = nil;
	NSArray<MADReportLineRepresentation *> *firstAgain = MADPreparedTestPageLines(builder, 0, trim, &pageError);
	NSArray<MADReportLineRepresentation *> *firstAgainStatic =
		MADPreparedTestLinesOfType(firstAgain, MADPrintPageElementTypeLabelStatic);
	MAD_PREP_CHECK(pageError == nil && firstAgainStatic.count > 0 &&
				   [firstAgainStatic.firstObject text] != nil &&
				   [[firstAgainStatic.firstObject text] isEqualToString:@"REPLACED"] &&
				   firstAgainStatic.firstObject.style == replaced.style,
				   "the first builder still serves its own document after the second runs");
}

static NSArray<NSString *> *MADPreparedFieldTexts(MADReportPageBuilder *builder,
												 MADReportFormatter *formatter,
												 CGRect trim,
												 NSError **outError) {
	NSMutableArray<NSString *> *texts = [NSMutableArray array];
	NSUInteger pageCount = formatter.numberOfPages;
	for (NSUInteger pageIndex = 0; pageIndex < pageCount; pageIndex++) {
		NSError *pageError = nil;
		NSArray<MADReportLineRepresentation *> *lines =
			MADPreparedTestPageLines(builder, pageIndex, trim, &pageError);
		if (pageError != nil) {
			if (outError != NULL) *outError = pageError;
			return texts;
		}
		for (MADReportLineRepresentation *line in MADPreparedTestLinesOfType(lines, MADPrintPageElementTypeLabelDynamic)) {
			[texts addObject: line.text != nil ? line.text : @""];
		}
	}
	return texts;
}

static NSArray<NSString *> *MADPreparedFieldChunkForLabel(NSArray<NSString *> *texts,
														  NSString *label,
														  NSUInteger width) {
	if (width == 0 || texts.count % width != 0) return nil;
	for (NSUInteger start = 0; start + width <= texts.count; start += width) {
		NSArray<NSString *> *chunk = [texts subarrayWithRange: NSMakeRange(start, width)];
		if (width > 1 && [chunk[1] isEqualToString: label]) return chunk;
	}
	return nil;
}

static void MADPreparedFieldMetadataRun(void) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:NULL error:NULL];
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"fields.sqlite"]];
	NSArray<NSString *> *statements = @[
		@"CREATE TABLE records (id INTEGER, label TEXT, amount \"TEXT MAD_DECIMAL(38,4)\");",
		@"INSERT INTO records VALUES (1, 'first', '12345678901234567890.1234');",
		@"INSERT INTO records VALUES (2, NULL, '2.5000');",
		@"INSERT INTO records VALUES (3, 'third', '-0.0001');",
	];
	MAD_PREP_CHECK(MADCompositionCreateSource(sourceURL, statements), "field-metadata source written");
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionDocument(@"Fields.mad", sourceURL, @"records",
														   @[@"id", @"label", @"amount"], &errorDescription);
	MAD_PREP_CHECK(document != nil, "field-metadata document opened");
	if (document == nil) return;
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *idField = query ? MADRenderTestFieldNamed(query, @"id") : nil;
	RptqQueryField *labelField = query ? MADRenderTestFieldNamed(query, @"label") : nil;
	RptqQueryField *amountField = query ? MADRenderTestFieldNamed(query, @"amount") : nil;
	RptqDocumentSection *detail = model.hasDetailSection;
	MAD_PREP_CHECK(idField && labelField && amountField && detail != nil,
				   "field-metadata fields and detail band exist");
	if (!(idField && labelField && amountField && detail != nil)) return;
	RptqDatabaseSchemaField *amountSchema = amountField.databaseSchemaField;

	RptqDocumentElementLabelDataField *amountElement =
		(RptqDocumentElementLabelDataField *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementLabelDataField class]) identifier:0];
	amountElement.type = MADPrintPageElementTypeLabelDynamic;
	amountElement.referencesQueryField = amountField;
	amountElement.numericFormat.enabled = NO;
	amountElement.numericFormat.decimalCount = 0;
	amountElement.numericFormat.locale = @"en_US";
	MADPreparedTestAddElement(context, detail, amountElement, 8, 2, 260, 14);

	RptqDocumentElementLabelDataField *labelElement =
		(RptqDocumentElementLabelDataField *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementLabelDataField class]) identifier:0];
	labelElement.type = MADPrintPageElementTypeLabelDynamic;
	labelElement.referencesQueryField = labelField;
	labelElement.numericFormat.enabled = NO;
	labelElement.numericFormat.decimalCount = 0;
	labelElement.numericFormat.locale = @"en_US";
	MADPreparedTestAddElement(context, detail, labelElement, 280, 2, 80, 14);

	RptqDocumentElementLabelDataField *currencyElement =
		(RptqDocumentElementLabelDataField *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementLabelDataField class]) identifier:0];
	currencyElement.type = MADPrintPageElementTypeLabelDynamic;
	currencyElement.referencesQueryField = amountField;
	currencyElement.numericFormat.enabled = YES;
	currencyElement.numericFormat.decimalCount = 2;
	currencyElement.numericFormat.locale = @"en_US";
	MADPreparedTestAddElement(context, detail, currencyElement, 8, 20, 260, 14);

	NSError *error = nil;
	MAD_PREP_CHECK([context save:&error], "field-metadata layout saved");
	[document invalidateQueryAndModelCaches];
	MAD_PREP_CHECK(MAD_PREP_REFRESH(document, &error), "field-metadata document refreshed");
	MAD_PREP_CHECK([MADReportPageBuilder prepareDocumentForRender:document error:&error],
				   "field-metadata document formatted");
	CGRect trim = [MADReportPageBuilder pageTrimBoxForDocument:document];
	MADReportFormatter *formatter = document.reportFormatter;
	MADReportPageBuilder *builder = [[MADReportPageBuilder alloc] initWithDataSource:document];
	NSString *exactAmount = @"12345678901234567890.1234";

	error = nil;
	NSArray<NSString *> *texts = MADPreparedFieldTexts(builder, formatter, trim, &error);
	MAD_PREP_CHECK(error == nil && texts.count == 9, "field-metadata renders three rows of three labels");
	NSArray<NSString *> *first = MADPreparedFieldChunkForLabel(texts, @"first", 3);
	NSArray<NSString *> *second = MADPreparedFieldChunkForLabel(texts, @"", 3);
	NSArray<NSString *> *third = MADPreparedFieldChunkForLabel(texts, @"third", 3);
	MAD_PREP_CHECK(first != nil && second != nil && third != nil, "every row has its label chunk");
	if (first == nil || second == nil || third == nil) return;
	MAD_PREP_CHECK([first[0] isEqualToString: exactAmount], "plain Decimal label keeps every exact digit");
	MAD_PREP_CHECK([second[0] isEqualToString: @"2.5000"] && [third[0] isEqualToString: @"-0.0001"],
				   "Decimal labels preserve scale and negative values");
	MAD_PREP_CHECK([second[1] isEqualToString: @""], "NULL label formats blank");
	NSString *currencyUS = first[2];
	MAD_PREP_CHECK(currencyUS.length > 0 && ![currencyUS isEqualToString: first[0]],
				   "currency override formats differently from the plain label");

	// Legacy Number recovery: the schema says Number while the materialized result
	// column still declares exact Decimal storage.
	MADDataType originalSchemaType = (MADDataType)amountSchema.dataType;
	amountSchema.dataType = MADDataTypeNumber;
	MAD_PREP_CHECK([context save:&error], "legacy Number schema saved");
	[document invalidateQueryAndModelCaches];
	MAD_PREP_CHECK([MADReportPageBuilder prepareDocumentForRender:document error:&error],
				   "legacy Number document formatted");
	texts = MADPreparedFieldTexts(builder, formatter, trim, &error);
	first = MADPreparedFieldChunkForLabel(texts, @"first", 3);
	MAD_PREP_CHECK(error == nil && first != nil && [first[0] isEqualToString: exactAmount],
				   "legacy Number schema recovers exact Decimal from the result column");

	// The result table schema changes in place: the legacy Number recovery must be
	// invalidated (not stale from the previous snapshot).
	MADDataTableFast *table = document.dataTable;
	MADDataColumn *amountColumn = nil;
	for (NSString *key in table.columnKeys) {
		MADDataColumn *column = table.columns[key];
		if ((column.identifier != nil && [column.identifier rangeOfString: @"amount"].location != NSNotFound) ||
			[column.fieldName isEqualToString: @"amount"]) {
			amountColumn = column;
			break;
		}
	}
	MAD_PREP_CHECK(amountColumn != nil && amountColumn.type == MADDataTypeDecimal,
				   "result column is exact Decimal");
	if (amountColumn == nil) return;
	amountColumn.type = MADDataTypeUnknown;
	MAD_PREP_CHECK([MADReportPageBuilder prepareDocumentForRender:document error:&error],
				   "changed result schema reformats");
	texts = MADPreparedFieldTexts(builder, formatter, trim, &error);
	NSArray<NSString *> *changedFirst = MADPreparedFieldChunkForLabel(texts, @"first", 3);
	NSArray<NSString *> *changedSecond = MADPreparedFieldChunkForLabel(texts, @"", 3);
	MAD_PREP_CHECK(error == nil && changedFirst != nil && changedSecond != nil &&
				   ![changedSecond[0] isEqualToString: @"2.5000"] &&
				   ![changedFirst[2] isEqualToString: currencyUS],
				   "changed result column type invalidates the prepared field metadata");
	amountColumn.type = MADDataTypeDecimal;
	amountSchema.dataType = originalSchemaType;
	MAD_PREP_CHECK([context save:&error], "restored Decimal schema saved");
	[document invalidateQueryAndModelCaches];
	MAD_PREP_CHECK([MADReportPageBuilder prepareDocumentForRender:document error:&error],
				   "restored Decimal formatted");
	texts = MADPreparedFieldTexts(builder, formatter, trim, &error);
	first = MADPreparedFieldChunkForLabel(texts, @"first", 3);
	MAD_PREP_CHECK(error == nil && first != nil && [first[0] isEqualToString: exactAmount],
				   "restored result schema returns to exact Decimal formatting");

	// Locale and override changes are formatting-time inputs: the prepared metadata
	// must not freeze them.
	currencyElement.numericFormat.locale = @"de_DE";
	MAD_PREP_CHECK([context save:&error], "German locale saved");
	[document invalidateQueryAndModelCaches];
	MAD_PREP_CHECK([MADReportPageBuilder prepareDocumentForRender:document error:&error],
				   "German locale formatted");
	texts = MADPreparedFieldTexts(builder, formatter, trim, &error);
	first = MADPreparedFieldChunkForLabel(texts, @"first", 3);
	MAD_PREP_CHECK(error == nil && first != nil && ![first[2] isEqualToString: currencyUS],
				   "locale change updates currency formatting");
	NSString *currencyDE = first[2];
	currencyElement.numericFormat.enabled = NO;
	currencyElement.numericFormat.decimalCount = 2;
	MAD_PREP_CHECK([context save:&error], "decimal override saved");
	[document invalidateQueryAndModelCaches];
	MAD_PREP_CHECK([MADReportPageBuilder prepareDocumentForRender:document error:&error],
				   "decimal override formatted");
	texts = MADPreparedFieldTexts(builder, formatter, trim, &error);
	first = MADPreparedFieldChunkForLabel(texts, @"first", 3);
	MAD_PREP_CHECK(error == nil && first != nil && [first[2] isEqualToString: @"12345678901234567890.12"],
				   "decimal-count override formats the exact Decimal at the requested scale");
	MAD_PREP_CHECK(![first[2] isEqualToString: currencyDE], "override change replaces the prior formatting");
	currencyElement.numericFormat.enabled = YES;
	currencyElement.numericFormat.decimalCount = 2;
	currencyElement.numericFormat.locale = @"en_US";

	// Field replacement and revert: binding the element to another typed field must
	// re-resolve its key, type and scale.
	amountElement.referencesQueryField = idField;
	MAD_PREP_CHECK([context save:&error], "replacement binding saved");
	[document invalidateQueryAndModelCaches];
	MAD_PREP_CHECK([MADReportPageBuilder prepareDocumentForRender:document error:&error],
				   "replacement binding formatted");
	texts = MADPreparedFieldTexts(builder, formatter, trim, &error);
	first = MADPreparedFieldChunkForLabel(texts, @"first", 3);
	MAD_PREP_CHECK(error == nil && first != nil && [first[0] isEqualToString: @"1"],
				   "replacement binding resolves the new field type and key");
	amountElement.referencesQueryField = amountField;
	MAD_PREP_CHECK([context save:&error], "reverted binding saved");
	[document invalidateQueryAndModelCaches];
	MAD_PREP_CHECK([MADReportPageBuilder prepareDocumentForRender:document error:&error],
				   "reverted binding formatted");
	texts = MADPreparedFieldTexts(builder, formatter, trim, &error);
	first = MADPreparedFieldChunkForLabel(texts, @"first", 3);
	MAD_PREP_CHECK(error == nil && first != nil && [first[0] isEqualToString: exactAmount],
				   "reverted binding restores the exact amount");

	// Changed results: a new published generation must replace every visible value
	// without stale metadata or row reads.
	MADDataResult *resultA = document.currentResult;
	MAD_PREP_CHECK(MADCompositionCreateSource(sourceURL, @[
		@"UPDATE records SET label = 'changed', amount = '9.8765' WHERE id = 1;"]) &&
		[context save:&error], "changed source and definition saved");
	[document invalidateQueryAndModelCaches];
	MAD_PREP_CHECK(MAD_PREP_REFRESH(document, &error), "changed result refreshed");
	MADDataResult *resultB = document.currentResult;
	MAD_PREP_CHECK(resultA != nil && resultB != nil && resultB != resultA,
				   "changed result publishes a new generation");
	MAD_PREP_CHECK([MADReportPageBuilder prepareDocumentForRender:document error:&error],
				   "changed result formatted");
	texts = MADPreparedFieldTexts(builder, formatter, trim, &error);
	first = MADPreparedFieldChunkForLabel(texts, @"changed", 3);
	MAD_PREP_CHECK(error == nil && first != nil && [first[0] isEqualToString: @"9.8765"],
				   "changed result shows the new exact value");

	// Explicit export pins: alternating pinned generations on shared builders never
	// serve stale prepared metadata or rows.
	MADReportPageBuilder *builderA = [[MADReportPageBuilder alloc] initWithDataSource:document];
	MADReportPageBuilder *builderB = [[MADReportPageBuilder alloc] initWithDataSource:document];
	[document pinRenderResult: resultA];
	MAD_PREP_CHECK([MADReportPageBuilder prepareDocumentForRender:document error:&error],
				   "pinned prior generation formatted");
	texts = MADPreparedFieldTexts(builderA, formatter, trim, &error);
	first = MADPreparedFieldChunkForLabel(texts, @"first", 3);
	MAD_PREP_CHECK(error == nil && first != nil && [first[0] isEqualToString: exactAmount],
				   "pinned prior generation renders its rows");
	[document pinRenderResult: resultB];
	MAD_PREP_CHECK([MADReportPageBuilder prepareDocumentForRender:document error:&error],
				   "pinned current generation formatted");
	texts = MADPreparedFieldTexts(builderB, formatter, trim, &error);
	first = MADPreparedFieldChunkForLabel(texts, @"changed", 3);
	MAD_PREP_CHECK(error == nil && first != nil && [first[0] isEqualToString: @"9.8765"],
				   "overlapping second builder renders the pinned current generation");
	texts = MADPreparedFieldTexts(builderA, formatter, trim, &error);
	first = MADPreparedFieldChunkForLabel(texts, @"changed", 3);
	MAD_PREP_CHECK(error == nil && first != nil && [first[0] isEqualToString: @"9.8765"],
				   "shared builder invalidates prepared metadata when the pin switches");
	[document unpinRenderResult];

	// Cancellation: a cancelled export preserves its destination and leaves the
	// prepared metadata usable for the next render.
	NSURL *cancelURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"cancelled.json"]];
	NSData *sentinel = [@"prior destination" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PREP_CHECK([sentinel writeToURL: cancelURL atomically: YES], "cancellation sentinel written");
	MADReportExportCancellation *cancellation = [[MADReportExportCancellation alloc] init];
	[cancellation cancel];
	[MADReportExportCancellation pushCurrentCancellation: cancellation];
	NSError *cancelError = nil;
	BOOL cancelled = [[[MADReportExporterJSONReport alloc] init] exportDocument: document
																		  toURL: cancelURL
																		options: MADReportExportOptionsDeterministic
																		  error: &cancelError];
	[MADReportExportCancellation popCurrentCancellation];
	MAD_PREP_CHECK(!cancelled && cancelError != nil &&
				   cancelError.code == MADReportExportErrorCancelled,
				   "cancelled export reports cancellation");
	MAD_PREP_CHECK([[NSData dataWithContentsOfURL: cancelURL] isEqualToData: sentinel],
				   "cancelled export preserves the destination");
	MAD_PREP_CHECK([MADReportPageBuilder prepareDocumentForRender:document error:&error],
				   "render after cancellation formats");
	texts = MADPreparedFieldTexts(builder, formatter, trim, &error);
	first = MADPreparedFieldChunkForLabel(texts, @"changed", 3);
	MAD_PREP_CHECK(error == nil && first != nil && [first[0] isEqualToString: @"9.8765"],
				   "prepared metadata stays valid after cancellation");

	// Offline reopen: persist, remove the source, reopen and render from the cache.
	MAD_PREP_CHECK([document writeToURL: document.fileURL reproducible: NO error: &error],
				   "field-metadata document saved");
	[[NSFileManager defaultManager] removeItemAtURL: sourceURL error: NULL];
	NSError *reopenError = nil;
	MADHeadlessDocument *reopened = [MADHeadlessDocument documentWithContentsOfURL: document.fileURL
																		   error: &reopenError];
	MAD_PREP_CHECK(reopened != nil, "offline reopened document opened");
	if (reopened == nil) return;
	[reopened resetCache];
	MAD_PREP_CHECK([MADReportPageBuilder prepareDocumentForRender:reopened error:&reopenError],
				   "offline reopened document formatted");
	MADReportFormatter *reopenedFormatter = reopened.reportFormatter;
	MADReportPageBuilder *reopenedBuilder = [[MADReportPageBuilder alloc] initWithDataSource:reopened];
	texts = MADPreparedFieldTexts(reopenedBuilder, reopenedFormatter,
								  [MADReportPageBuilder pageTrimBoxForDocument:reopened], &reopenError);
	first = MADPreparedFieldChunkForLabel(texts, @"changed", 3);
	MAD_PREP_CHECK(reopenError == nil && first != nil && [first[0] isEqualToString: @"9.8765"],
				   "offline reopen renders the persisted Decimal value");

	// Bounded lifetime: builder-owned prepared metadata is released with the builder.
#if __has_feature(objc_arc)
	__weak MADReportPageBuilder *weakBuilder = nil;
	@autoreleasepool {
		MADReportPageBuilder *temporaryBuilder = [[MADReportPageBuilder alloc] initWithDataSource:reopened];
		MADPreparedTestPageLines(temporaryBuilder, 0,
								 [MADReportPageBuilder pageTrimBoxForDocument:reopened], NULL);
		weakBuilder = temporaryBuilder;
	}
	MAD_PREP_CHECK(weakBuilder == nil, "prepared field metadata is released with its builder");
#else
	@autoreleasepool {
		MADReportPageBuilder *temporaryBuilder = [[MADReportPageBuilder alloc] initWithDataSource:reopened];
		NSArray<MADReportLineRepresentation *> *temporaryLines =
			MADPreparedTestPageLines(temporaryBuilder, 0,
									 [MADReportPageBuilder pageTrimBoxForDocument:reopened], NULL);
		MAD_PREP_CHECK(temporaryLines.count > 0, "temporary builder serves its own prepared metadata");
		[temporaryBuilder release];
	}
#endif
}

#define MAD_ESC_CHECK(condition, message) XCTAssertTrue((condition), @"%s", message)
#define MAD_ESC_EQUAL(actual, expected, message) XCTAssertEqualObjects((actual), (expected), @"%s", message)
#define MAD_ESC_REFRESH(document, error) MADReportExporterRefreshDocument((document), (error))

@interface MADReportExporterHTML (MADPreparedEscapingReference)
+ (NSString *)escapedString:(NSString *)string;
@end

static NSString *MADPreparedReferenceQuoted(NSString *string) {
	NSMutableString *quoted = [NSMutableString stringWithCapacity:string.length + 2];
	[quoted appendString:@"\""];
	NSUInteger index = 0;
	while (index < string.length) {
		unichar character = [string characterAtIndex:index];
		switch (character) {
			case '"':  [quoted appendString:@"\\\""]; break;
			case '\\': [quoted appendString:@"\\\\"]; break;
			case '\b': [quoted appendString:@"\\b"]; break;
			case '\f': [quoted appendString:@"\\f"]; break;
			case '\n': [quoted appendString:@"\\n"]; break;
			case '\r': [quoted appendString:@"\\r"]; break;
			case '\t': [quoted appendString:@"\\t"]; break;
			default:
				if (character < 0x20) [quoted appendFormat:@"\\u%04x", (unsigned int)character];
				else [quoted appendFormat:@"%C", character];
				break;
		}
		index++;
	}
	[quoted appendString:@"\""];
	return quoted;
}

static NSString *MADPreparedReferenceHTML(NSString *string) {
	NSMutableString *escaped = [NSMutableString stringWithCapacity:string.length];
	NSUInteger index = 0;
	while (index < string.length) {
		unichar character = [string characterAtIndex:index];
		switch (character) {
			case '&': [escaped appendString:@"&amp;"]; break;
			case '<': [escaped appendString:@"&lt;"]; break;
			case '>': [escaped appendString:@"&gt;"]; break;
			case '"': [escaped appendString:@"&quot;"]; break;
			case '\'': [escaped appendString:@"&#39;"]; break;
			default: [escaped appendFormat:@"%C", character]; break;
		}
		index++;
	}
	return escaped;
}

static NSString *MADPreparedEscapingUnits(const unichar *units, NSUInteger length) {
	NSString *string = [NSString stringWithCharacters:units length:length];
	if (string != nil) return string;
	NSMutableString *fallback = [NSMutableString stringWithCapacity:length];
	for (NSUInteger i = 0; i < length; i++) [fallback appendFormat:@"%C", units[i]];
	return fallback;
}

static void MADPreparedEscapingTestRun(void) {
	NSMutableArray<NSString *> *cases = [NSMutableArray array];
	NSMutableArray<NSString *> *validUTF8 = [NSMutableArray array];
	[cases addObject:@""]; [validUTF8 addObject:@""];
	[cases addObject:@"plain ASCII 1234567890"]; [validUTF8 addObject:@"plain ASCII 1234567890"];
	[cases addObject:@"a\"b\\c"]; [validUTF8 addObject:@"a\"b\\c"];
	[cases addObject:@"\n\r\t\b\f"]; [validUTF8 addObject:@"\n\r\t\b\f"];
	unichar controls[32];
	for (unichar unit = 0; unit < 32; unit++) controls[unit] = unit;
	[cases addObject:MADPreparedEscapingUnits(controls, 32)]; [validUTF8 addObject:MADPreparedEscapingUnits(controls, 32)];
	unichar nulEmbedded[6] = {'a', 0, 'b', '"', 0, 'c'};
	[cases addObject:MADPreparedEscapingUnits(nulEmbedded, 6)]; [validUTF8 addObject:MADPreparedEscapingUnits(nulEmbedded, 6)];
	[cases addObject:@"Café — 日本語"]; [validUTF8 addObject:@"Café — 日本語"];
	unichar emoji[7] = {'x', 0xD83D, 0xDE00, '&', '<', '>', 'y'};
	[cases addObject:MADPreparedEscapingUnits(emoji, 7)]; [validUTF8 addObject:MADPreparedEscapingUnits(emoji, 7)];
	unichar loneHigh[3] = {'a', 0xD800, 'b'};
	[cases addObject:MADPreparedEscapingUnits(loneHigh, 3)];
	unichar loneLow[3] = {'a', 0xDC00, 'b'};
	[cases addObject:MADPreparedEscapingUnits(loneLow, 3)];
	unichar reversed[2] = {0xDE00, 0xD83D};
	[cases addObject:MADPreparedEscapingUnits(reversed, 2)];
	unichar malformedMix[6] = {'"', 0xD800, '\\', 0xDC00, '\n', '&'};
	[cases addObject:MADPreparedEscapingUnits(malformedMix, 6)];
	NSMutableString *longRun = [NSMutableString string];
	for (NSUInteger i = 0; i < 4096; i++) [longRun appendString:@"abcdefghij"];
	[longRun appendString:@"\"&<>\\"];
	for (NSUInteger i = 0; i < 2048; i++) [longRun appendString:@"é😀"];
	[cases addObject:longRun]; [validUTF8 addObject:longRun];
	for (NSUInteger run = 0; run < 16; run++) {
		NSString *value = [NSString stringWithFormat:@"run %lu & <x> \"q\" 'a' \\\n tail %@",
						   (unsigned long)run, run % 2 ? @"😀" : @"é"];
		[cases addObject:value]; [validUTF8 addObject:value];
	}

	BOOL jsonStringsMatch = YES, htmlStringsMatch = YES, bytesMatch = YES;
	for (NSString *value in cases) {
		NSString *json = [MADReportExporterJSON quotedString:value];
		NSString *jsonReference = MADPreparedReferenceQuoted(value);
		if (json == nil || ![json isEqualToString:jsonReference]) jsonStringsMatch = NO;
		NSString *html = [MADReportExporterHTML escapedString:value];
		NSString *htmlReference = MADPreparedReferenceHTML(value);
		if (html == nil || ![html isEqualToString:htmlReference]) htmlStringsMatch = NO;
		NSData *jsonData = [json dataUsingEncoding:NSUTF8StringEncoding];
		NSData *jsonReferenceData = [jsonReference dataUsingEncoding:NSUTF8StringEncoding];
		if (!(jsonData == nil && jsonReferenceData == nil) && ![jsonData isEqualToData:jsonReferenceData]) bytesMatch = NO;
		NSData *htmlData = [html dataUsingEncoding:NSUTF8StringEncoding];
		NSData *htmlReferenceData = [htmlReference dataUsingEncoding:NSUTF8StringEncoding];
		if (!(htmlData == nil && htmlReferenceData == nil) && ![htmlData isEqualToData:htmlReferenceData]) bytesMatch = NO;
	}
	MAD_ESC_CHECK(jsonStringsMatch, "JSON quoting matches the prior escaping for every run/control/surrogate case");
	MAD_ESC_CHECK(htmlStringsMatch, "HTML escaping matches the prior escaping for every run/control/surrogate case");
	MAD_ESC_CHECK(bytesMatch, "UTF-8 bytes of both escaping functions match the prior behavior");

	BOOL parsedMatch = YES;
	for (NSString *value in validUTF8) {
		NSString *json = [MADReportExporterJSON quotedString:value];
		NSString *wrapper = [NSString stringWithFormat:@"{\"v\":%@}", json];
		NSData *data = [wrapper dataUsingEncoding:NSUTF8StringEncoding];
		id object = data != nil ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
		id parsed = [object isKindOfClass:[NSDictionary class]] ? object[@"v"] : nil;
		if (![parsed isKindOfClass:[NSString class]] || ![parsed isEqualToString:value]) parsedMatch = NO;
	}
	MAD_ESC_CHECK(parsedMatch, "JSON-parsed output round-trips every valid string exactly");
	MAD_ESC_EQUAL([MADReportExporterJSON quotedString:@"A&B \"q\""], @"\"A&B \\\"q\\\"\"", "explicit JSON expectation");
	MAD_ESC_EQUAL([MADReportExporterHTML escapedString:@"A&B \"q\" <x> 'a'"], @"A&amp;B &quot;q&quot; &lt;x&gt; &#39;a&#39;", "explicit HTML expectation");

	// Flow and facsimile escaping through a real document export with markup,
	// control, Unicode, a surrogate pair and a newline in one label.
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:NULL error:NULL];
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"escape.sqlite"]];
	MAD_ESC_CHECK(MADCompositionCreateSource(sourceURL, @[
		@"CREATE TABLE items (id INTEGER, name TEXT);",
		@"INSERT INTO items VALUES (1, 'alpha');"]), "escaping source written");
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionDocument(@"Escaping.mad", sourceURL, @"items", @[@"id", @"name"], &errorDescription);
	MAD_ESC_CHECK(document != nil, "escaping document opened");
	if (document == nil) return;
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqDocumentSection *detail = model.hasDetailSection;
	MAD_ESC_CHECK(detail != nil, "escaping detail band exists");
	if (detail == nil) return;
	unichar sampleUnits[] = {'R','&','D',' ','<','x','>',' ','"','q','"',' ','\'','a','\'',' ',0x0001,' ',
							 'C','a','f',0x00E9,' ',0xD83D,0xDE00,'\n','n','e','x','t'};
	NSString *displayText = MADPreparedEscapingUnits(sampleUnits, sizeof(sampleUnits) / sizeof(sampleUnits[0]));
	RptqDocumentElementLabel *label =
		(RptqDocumentElementLabel *)[context insertObjectForEntity:NSStringFromClass([RptqDocumentElementLabel class]) identifier:0];
	label.type = MADPrintPageElementTypeLabelStatic;
	label.text = displayText;
	MADPreparedTestAddElement(context, detail, label, 8, 2, 260, 20);
	NSError *error = nil;
	MAD_ESC_CHECK([context save:&error], "escaping document saved");
	[document invalidateQueryAndModelCaches];
	MAD_ESC_CHECK(MAD_ESC_REFRESH(document, &error), "escaping document refreshed");
	NSString *expectedHTML = MADPreparedReferenceHTML(displayText);
	NSArray *formats = @[@"json-report", @"html", @"html-flow"];
	for (NSString *format in formats) {
		NSURL *url = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:
			[NSString stringWithFormat:@"out.%@", format]]];
		Class <MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat:format];
		MAD_ESC_CHECK(exporterClass != Nil, "escaping exporter registered");
		if (exporterClass == Nil) continue;
		id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
		NSError *exportError = nil;
		MAD_ESC_CHECK([exporter exportDocument:document toURL:url options:MADReportExportOptionsDeterministic error:&exportError],
					   "escaping export succeeds");
		NSData *bytes = [NSData dataWithContentsOfURL:url];
		MAD_ESC_CHECK(bytes != nil, "escaping export produced bytes");
		if (bytes == nil) continue;
		if ([format isEqualToString:@"html"] || [format isEqualToString:@"html-flow"]) {
			NSString *text = [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding];
			MAD_ESC_CHECK(text != nil && [text rangeOfString:expectedHTML].location != NSNotFound,
						   "HTML family export carries the expected escaped label text");
		} else {
			NSString *raw = [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding];
			NSString *quoted = [MADReportExporterJSON quotedString:displayText];
			MAD_ESC_CHECK(raw != nil && [raw rangeOfString:quoted].location != NSNotFound,
						   "json-report raw bytes carry the escaped string");
			id parsed = [NSJSONSerialization JSONObjectWithData:bytes options:0 error:NULL];
			BOOL found = NO;
			if ([parsed isKindOfClass:[NSDictionary class]]) {
				for (NSDictionary *page in parsed[@"report"][@"pages"]) {
					for (NSDictionary *section in page[@"sections"]) {
						for (NSDictionary *row in section[@"rows"]) {
							for (NSDictionary *line in row[@"lines"]) {
								if ([line[@"text"] isKindOfClass:[NSString class]] &&
									[line[@"text"] isEqualToString:displayText]) found = YES;
							}
						}
					}
				}
			}
			MAD_ESC_CHECK(found, "json-report parsed value equals the original Unicode/control text");
		}
	}
}

#define MAD_IDX_CHECK(condition, message) XCTAssertTrue((condition), @"%s", message)
#define MAD_IDX_EQUAL(actual, expected, message) XCTAssertEqualObjects((actual), (expected), @"%s", message)
#define MAD_IDX_REFRESH(document, error) MADReportExporterRefreshDocument((document), (error))

static RptqQueryGroup *MADIndexTestAddGroup(RptqStoreContext *context, RptqQuery *query, RptqQueryField *field) {
	RptqQueryGroup *group = [RptqQueryGroup newQueryGroupQueryWithSortOrder:MADSortOrderAccending
													 andManagedObjectContext:context];
	group.hasField = field;
	group.inQuery = query;
	[query addHasQueryGroupsObject:group];
	return group;
}

static RptqDocumentSection *MADIndexTestAddBand(RptqStoreContext *context, RptqQueryGroup *group,
												MADDocumentSectionType type) {
	RptqDocumentSection *section = [RptqDocumentSection newDocumentSectionOfType:type
													  forManagedObjectContext:context];
	section.inGroup = group;
	RptqDocumentSectionRows *row = [RptqDocumentSectionRows newDocumentSectionRowsForManagedObjectContext:context];
	row.inSection = section;
	[section addHasRowsFixed:row];
	[group addHasSectionObject:section];
	[section setInterfaceHeight:30.0];
	return section;
}

static RptqDocumentElementAggregate *MADIndexTestAggregate(RptqStoreContext *context, RptqQueryField *field,
														   MTAggregateFunctionType function,
														   MTAggregateGroupByType groupType,
														   int32_t groupNumber) {
	RptqDocumentElementAggregate *aggregate =
		(RptqDocumentElementAggregate *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementAggregate class]) identifier:0];
	aggregate.type = MADPrintPageElementTypeAggregate;
	aggregate.aggregateField = field;
	aggregate.functionType = function;
	aggregate.groupType = groupType;
	aggregate.groupNumber = groupNumber;
	return aggregate;
}

static void MADIndexTestRun(void) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:NULL error:NULL];
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"sales.sqlite"]];
	NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject:
		@"CREATE TABLE sales (id INTEGER, region TEXT, amount \"TEXT MAD_DECIMAL(38,2)\");"];
	NSMutableDictionary<NSNumber *, NSString *> *amountByID = [NSMutableDictionary dictionary];
	[statements addObject:@"INSERT INTO sales VALUES (1, 'A', '12.50');"];
	amountByID[@1] = @"12.50";
	for (int identifier = 2; identifier <= 39; identifier++) {
		[statements addObject:[NSString stringWithFormat:@"INSERT INTO sales VALUES (%d, 'A', '0.01');", identifier]];
		amountByID[@(identifier)] = @"0.01";
	}
	[statements addObject:@"INSERT INTO sales VALUES (40, 'A', '0.05');"];
	amountByID[@40] = @"0.05";
	NSArray<NSArray<NSString *> *> *bRows = @[
		@[ @"41", @"1.00" ], @[ @"42", @"2.00" ], @[ @"43", @"0.00" ], @[ @"44", @"3.50" ], @[ @"45", @"4.50" ],
	];
	for (NSArray<NSString *> *row in bRows) {
		[statements addObject:[NSString stringWithFormat:@"INSERT INTO sales VALUES (%@, 'B', '%@');", row[0], row[1]]];
		amountByID[@(row[0].integerValue)] = row[1];
	}
	MAD_IDX_CHECK(MADCompositionCreateSource(sourceURL, statements), "page-index source written");
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionDocument(@"Indexed.mad", sourceURL, @"sales",
														   @[@"id", @"region", @"amount"], &errorDescription);
	MAD_IDX_CHECK(document != nil, "page-index document opened");
	if (document == nil) return;
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *regionField = query ? MADRenderTestFieldNamed(query, @"region") : nil;
	RptqQueryField *idField = query ? MADRenderTestFieldNamed(query, @"id") : nil;
	RptqQueryField *amountField = query ? MADRenderTestFieldNamed(query, @"amount") : nil;
	MAD_IDX_CHECK(regionField && idField && amountField && model.hasDetailSection &&
				  model.hasPageFooterSection && model.hasReportFooterSection,
				  "page-index fields and bands exist");
	if (!(regionField && idField && amountField && model.hasDetailSection &&
		  model.hasPageFooterSection && model.hasReportFooterSection)) return;

	RptqQueryGroup *group = MADIndexTestAddGroup(context, query, regionField);
	RptqDocumentSection *groupHeader = MADIndexTestAddBand(context, group, MADDocumentSectionTypeGroupHeader);
	RptqDocumentSection *groupFooter = MADIndexTestAddBand(context, group, MADDocumentSectionTypeGroupFooter);
	[groupHeader setProducesFormFeed:YES];
	RptqDocumentElementGroupKey *keyElement = (RptqDocumentElementGroupKey *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementGroupKey class]) identifier:0];
	keyElement.type = MADPrintPageElementTypeGroupKey;
	keyElement.groupNumber = 0;
	MADPreparedTestAddElement(context, groupHeader, keyElement, 8, 2, 120, 18);
	MADPreparedTestAddElement(context, groupFooter,
		MADIndexTestAggregate(context, amountField, MTAggregateFunctionTypeSum, MTAggregateGroupByTypeSection, 0),
		8, 2, 140, 18);
	MADPreparedTestAddElement(context, model.hasPageFooterSection,
		MADIndexTestAggregate(context, amountField, MTAggregateFunctionTypeSum, MTAggregateGroupByTypePage, 0),
		8, 2, 140, 18);
	MADPreparedTestAddElement(context, model.hasReportFooterSection,
		MADIndexTestAggregate(context, amountField, MTAggregateFunctionTypeSum, MTAggregateGroupByTypeReport, 0),
		8, 2, 140, 18);
	RptqDocumentElementLabel *detailLabel =
		(RptqDocumentElementLabel *)[context insertObjectForEntity:NSStringFromClass([RptqDocumentElementLabel class]) identifier:0];
	detailLabel.type = MADPrintPageElementTypeLabelStatic;
	detailLabel.text = @"D";
	MADPreparedTestAddElement(context, model.hasDetailSection, detailLabel, 220, 2, 24, 40);
	RptqDocumentElementLabelDataField *idElement =
		(RptqDocumentElementLabelDataField *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementLabelDataField class]) identifier:0];
	idElement.type = MADPrintPageElementTypeLabelDynamic;
	idElement.referencesQueryField = idField;
	MADPreparedTestAddElement(context, model.hasDetailSection, idElement, 8, 2, 40, 40);
	RptqDocumentElementLabelDataField *amountElement =
		(RptqDocumentElementLabelDataField *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementLabelDataField class]) identifier:0];
	amountElement.type = MADPrintPageElementTypeLabelDynamic;
	amountElement.referencesQueryField = amountField;
	MADPreparedTestAddElement(context, model.hasDetailSection, amountElement, 80, 2, 110, 40);

	NSError *error = nil;
	MAD_IDX_CHECK([context save:&error], "page-index layout saved");
	[document invalidateQueryAndModelCaches];
	MAD_IDX_CHECK(MAD_IDX_REFRESH(document, &error), "page-index document refreshed");
	MAD_IDX_CHECK([MADReportPageBuilder prepareDocumentForRender:document error:&error], "page-index document formatted");
	MADReportFormatter *formatter = document.reportFormatter;
	NSUInteger pageCount = formatter.numberOfPages;
	MAD_IDX_CHECK(pageCount >= 3, "forced-break grouped report has several pages");

	NSMutableArray<NSArray<NSNumber *> *> *snapshots = [NSMutableArray array];
	NSMutableArray<NSArray<NSNumber *> *> *snapshotValues = [NSMutableArray array];
	NSMutableArray<NSNumber *> *flattened = [NSMutableArray array];
	BOOL allImmutable = YES, allDistinct = YES, hasEmptyPage = NO;
	for (NSUInteger page = 0; page < pageCount; page++) {
		NSArray<NSNumber *> *ids = [formatter rowIDsForPage:page];
		if (ids == nil) ids = @[];
		if (![ids isKindOfClass:[NSArray class]]) allImmutable = NO;
		for (NSArray<NSNumber *> *earlier in snapshots) {
			if (earlier == ids) allDistinct = NO;
		}
		[snapshots addObject:ids];
		[snapshotValues addObject:[ids copy]];
		if (ids.count == 0) hasEmptyPage = YES;
		[flattened addObjectsFromArray:ids];
	}
	NSMutableArray<NSNumber *> *expectedIDs = [NSMutableArray array];
	for (NSUInteger identifier = 1; identifier <= 45; identifier++) {
		[expectedIDs addObject:@(identifier)];
	}
	MAD_IDX_CHECK(allImmutable, "every committed page index is a retained NSArray snapshot");
	MAD_IDX_CHECK(allDistinct, "adjacent and non-adjacent pages have distinct index objects");
	MAD_IDX_CHECK(hasEmptyPage, "a forced page break creates an empty page index");
	MAD_IDX_EQUAL(flattened, expectedIDs, "page indexes partition the exact ordered detail membership");

	// Page-scoped totals: each page footer SUM equals the exact sum of that page's rows.
	NSURL *reportURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"paged.json-report"]];
	id <MADReportExporting> reportExporter = [[MADReportExporterJSONReport alloc] init];
	NSError *exportError = nil;
	MAD_IDX_CHECK([reportExporter exportDocument:document toURL:reportURL options:MADReportExportOptionsDeterministic error:&exportError],
				  "page-index json-report export succeeds");
	NSData *reportData = [NSData dataWithContentsOfURL:reportURL];
	id reportRoot = reportData != nil ? [NSJSONSerialization JSONObjectWithData:reportData options:0 error:NULL] : nil;
	NSArray *reportPages = [reportRoot isKindOfClass:[NSDictionary class]] ? reportRoot[@"report"][@"pages"] : nil;
	MAD_IDX_CHECK([reportRoot isKindOfClass:[NSDictionary class]] && reportPages.count == pageCount,
				  "json-report has one page per formatter page");
	BOOL totalsMatch = YES;
	if ([reportPages isKindOfClass:[NSArray class]] && reportPages.count == pageCount) {
		for (NSUInteger page = 0; page < pageCount; page++) {
			NSString *footerText = nil;
			for (NSDictionary *section in reportPages[page][@"sections"]) {
				if (![section[@"type"] isEqualToString:@"PageFooter"]) continue;
				for (NSDictionary *row in section[@"rows"]) {
					for (NSDictionary *line in row[@"lines"]) {
						if ([line[@"kind"] isEqualToString:@"Aggregate"] &&
							[line[@"text"] isKindOfClass:[NSString class]]) {
							footerText = line[@"text"];
						}
					}
				}
			}
			NSDecimalNumber *expected = [NSDecimalNumber zero];
			for (NSNumber *identifier in snapshots[page]) {
				NSString *amount = amountByID[identifier];
				if (amount != nil) {
					expected = [expected decimalNumberByAdding:[NSDecimalNumber decimalNumberWithString:amount]];
				}
			}
			NSString *text = footerText ?: @"";
			NSDecimalNumber *rendered = text.length > 0 ? [NSDecimalNumber decimalNumberWithString:text] : [NSDecimalNumber zero];
			if (rendered == nil || [rendered compare:expected] != NSOrderedSame) totalsMatch = NO;
		}
	}
	MAD_IDX_CHECK(totalsMatch, "each page footer total matches the exact sum of its page's membership");

	// Reformat to dense pages: the same builder shrinks row height; membership stays exact
	// and the previously committed page snapshots keep their old values.
	[idElement setSizeWidth:40 height:4];
	[amountElement setSizeWidth:110 height:4];
	[detailLabel setSizeWidth:24 height:4];
	[document invalidateQueryAndModelCaches];
	MAD_IDX_CHECK(MAD_IDX_REFRESH(document, &error), "dense reformat refresh succeeds");
	MAD_IDX_CHECK([MADReportPageBuilder prepareDocumentForRender:document error:&error], "dense reformat succeeds");
	NSUInteger densePageCount = formatter.numberOfPages;
	MAD_IDX_CHECK(densePageCount > 0 && densePageCount < pageCount, "dense reformat reduces page count");
	NSMutableArray<NSNumber *> *denseFlattened = [NSMutableArray array];
	NSUInteger maxPageRows = 0;
	for (NSUInteger page = 0; page < densePageCount; page++) {
		NSArray<NSNumber *> *ids = [formatter rowIDsForPage:page] ?: @[];
		[denseFlattened addObjectsFromArray:ids];
		if (ids.count > maxPageRows) maxPageRows = ids.count;
	}
	MAD_IDX_EQUAL(denseFlattened, expectedIDs, "dense reformat keeps exact ordered page membership");
	MAD_IDX_CHECK(maxPageRows >= 40, "a dense page packs many detail rows");
	BOOL snapshotsUnchanged = YES;
	for (NSUInteger page = 0; page < snapshots.count; page++) {
		if (![snapshots[page] isEqualToArray:snapshotValues[page]]) snapshotsUnchanged = NO;
	}
	MAD_IDX_CHECK(snapshotsUnchanged, "prior page snapshots are not aliased or mutated by reformat");

	// Cancellation: a cancelled export publishes nothing, preserves the destination,
	// and leaves the formatter's committed page indexes coherent.
	NSURL *cancelURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"cancelled.json-report"]];
	NSData *sentinel = [@"prior destination" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_IDX_CHECK([sentinel writeToURL:cancelURL atomically:YES], "cancellation sentinel written");
	MADReportExportCancellation *cancellation = [[MADReportExportCancellation alloc] init];
	[cancellation cancel];
	[MADReportExportCancellation pushCurrentCancellation:cancellation];
	NSError *cancelError = nil;
	BOOL cancelledExported = [reportExporter exportDocument:document toURL:cancelURL
													options:MADReportExportOptionsDeterministic error:&cancelError];
	[MADReportExportCancellation popCurrentCancellation];
	MAD_IDX_CHECK(!cancelledExported && cancelError != nil &&
				  cancelError.code == MADReportExportErrorCancelled,
				  "cancelled export reports cancellation");
	MAD_IDX_CHECK([[NSData dataWithContentsOfURL:cancelURL] isEqualToData:sentinel],
				  "cancelled export preserves the destination");
	NSMutableArray<NSNumber *> *afterCancelFlattened = [NSMutableArray array];
	for (NSUInteger page = 0; page < formatter.numberOfPages; page++) {
		[afterCancelFlattened addObjectsFromArray:[formatter rowIDsForPage:page] ?: @[]];
	}
	MAD_IDX_EQUAL(afterCancelFlattened, expectedIDs, "page indexes stay coherent after cancellation");

	// Empty result: no detail rows means every page index is an immutable empty snapshot.
	NSURL *emptySourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"empty.sqlite"]];
	MAD_IDX_CHECK(MADCompositionCreateSource(emptySourceURL, @[
		@"CREATE TABLE items (id INTEGER, name TEXT);"]), "empty source written");
	NSString *emptyError = nil;
	MADHeadlessDocument *emptyDocument = MADCompositionDocument(@"Empty.mad", emptySourceURL, @"items",
																@[@"id", @"name"], &emptyError);
	MAD_IDX_CHECK(emptyDocument != nil, "empty document opened");
	if (emptyDocument != nil) {
		[emptyDocument invalidateQueryAndModelCaches];
		NSError *emptyRefreshError = nil;
		MAD_IDX_CHECK(MAD_IDX_REFRESH(emptyDocument, &emptyRefreshError), "empty document refreshed");
		MAD_IDX_CHECK([MADReportPageBuilder prepareDocumentForRender:emptyDocument error:&emptyRefreshError],
					  "empty document formatted");
		MADReportFormatter *emptyFormatter = emptyDocument.reportFormatter;
		BOOL emptyIndexes = YES;
		for (NSUInteger page = 0; page < emptyFormatter.numberOfPages; page++) {
			NSArray<NSNumber *> *ids = [emptyFormatter rowIDsForPage:page];
			if (ids == nil || ![ids isKindOfClass:[NSArray class]] || ids.count != 0) emptyIndexes = NO;
		}
		MAD_IDX_CHECK(emptyIndexes, "empty result pages have empty row membership");
	}
}

#pragma mark - Derived layout integrity and cache identity

static BOOL MADCompositionCreateSource(NSURL *url, NSArray<NSString *> *statements);
static MADHeadlessDocument *MADCompositionDocumentOfClass(Class documentClass,
														  NSString *name,
														  NSURL *sourceURL,
														  NSString *tableName,
														  NSArray<NSString *> *activeFields,
														  NSString **outError);
static BOOL MADReportExporterRefreshDocument(MADHeadlessDocument *document, NSError **outError);
static NSURL *MADReportExporterOutputURL(NSString *name);

#define LC_CHECK(condition, message) XCTAssertTrue((condition), @"%s", message)
#define LC_EQUAL(actual, expected, message) XCTAssertEqualObjects((actual), (expected), @"%s", message)
#define LC_NOT_NIL(value, message) XCTAssertNotNil((value), @"%s", message)
#define LC_NIL(value, message) XCTAssertNil((value), @"%s", message)

@interface MADReportFormatter (MADLayoutCacheTestAccess)
- (NSString *)layoutDependencyDigest;
@property (readonly) BOOL derivedLayoutRecoveryAttempted;
@end

typedef NS_ENUM(NSInteger, MADLayoutCorruptionMode) {
	MADLayoutCorruptionNone = 0,
	MADLayoutCorruptionFlipLastLayoutPage = 1,
	MADLayoutCorruptionFlipFirstIndexPage = 2,
	MADLayoutCorruptionManifestIncomplete = 3,
	MADLayoutCorruptionSwapFirstTwoLayoutPages = 4,
	MADLayoutCorruptionFlipLastThenLockDirectory = 5,
	MADLayoutCorruptionMismatchedIndexRows = 6,
};

static BOOL MADLayoutCorruptPagePayload(sqlite3 *handle, NSUInteger page);
static BOOL MADLayoutSwapPageRecords(sqlite3 *handle, NSUInteger first, NSUInteger second);
static BOOL MADLayoutReplacePageRecord(sqlite3 *handle, NSUInteger page, NSData *record);

@interface MADLayoutCorruptingDocument : MADHeadlessDocument
@property (nonatomic, assign) MADLayoutCorruptionMode corruptionMode;
@property (nonatomic, copy, nullable) NSString *lockedDirectoryPath;
@end

@implementation MADLayoutCorruptingDocument
- (void)format {
	[super format];
	if (self.corruptionMode == MADLayoutCorruptionNone) return;
	MADReportFormatter *formatter = self.reportFormatter;
	NSURL *layoutURL = formatter.reportLayout.storeURL;
	if (layoutURL == nil) return;
	NSString *directory = layoutURL.path.stringByDeletingLastPathComponent;
	NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:directory error:NULL] ?: @[];
	NSURL *indexURL = nil;
	for (NSString *name in names) {
		if ([name rangeOfString:@"_v2_"].location != NSNotFound && [name rangeOfString:@"ih"].location != NSNotFound) {
			indexURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:name]];
			break;
		}
	}
	NSURL *target = self.corruptionMode == MADLayoutCorruptionFlipFirstIndexPage ? (indexURL ?: layoutURL) : layoutURL;
	sqlite3 *handle = NULL;
	if (sqlite3_open(target.path.UTF8String, &handle) != SQLITE_OK) { sqlite3_close(handle); return; }
	if (self.corruptionMode == MADLayoutCorruptionFlipFirstIndexPage ||
		self.corruptionMode == MADLayoutCorruptionFlipLastLayoutPage ||
		self.corruptionMode == MADLayoutCorruptionFlipLastThenLockDirectory) {
		NSUInteger page = self.corruptionMode == MADLayoutCorruptionFlipFirstIndexPage ? 0
			: MAX((NSInteger)formatter.numberOfPages - 1, 0);
		MADLayoutCorruptPagePayload(handle, page);
	} else if (self.corruptionMode == MADLayoutCorruptionManifestIncomplete) {
		sqlite3_exec(handle, "UPDATE layout_manifest_v1 SET completed = 0;", NULL, NULL, NULL);
	} else if (self.corruptionMode == MADLayoutCorruptionSwapFirstTwoLayoutPages) {
		MADLayoutSwapPageRecords(handle, 0, 1);
	} else if (self.corruptionMode == MADLayoutCorruptionMismatchedIndexRows) {
		if (indexURL != nil) {
			NSString *digest = [formatter layoutDependencyDigest];
			uint64_t identityHash = MADLayoutRecordHashIdentityString(digest ?: @"");
			NSData *mismatched = MADLayoutRecordEncodeRowIDs(@[ @999999 ], 0, identityHash, NULL);
			if (mismatched != nil) MADLayoutReplacePageRecord(handle, 0, mismatched);
		}
	}
	sqlite3_close(handle);
	if (self.corruptionMode == MADLayoutCorruptionFlipLastThenLockDirectory) {
#if !defined(_WIN32)
		// Removing the scratch directory makes recovery unable to recreate its
		// store: the failure path must be explicit, never a silent partial export.
		self.lockedDirectoryPath = directory;
		[[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
#endif
	}
}
@end

static BOOL MADLayoutCorruptPagePayload(sqlite3 *handle, NSUInteger page) {
	sqlite3_stmt *select = NULL;
	if (sqlite3_prepare_v2(handle, "SELECT record FROM layout_pages_v1 WHERE page_index = ?1;", -1, &select, NULL) != SQLITE_OK) {
		if (select != NULL) sqlite3_finalize(select);
		return NO;
	}
	sqlite3_bind_int64(select, 1, (sqlite3_int64)page);
	NSData *broken = nil;
	if (sqlite3_step(select) == SQLITE_ROW) {
		const void *blob = sqlite3_column_blob(select, 0);
		int length = sqlite3_column_bytes(select, 0);
		if (blob != NULL && length > 40) {
			NSMutableData *copy = [NSMutableData dataWithBytes:blob length:(NSUInteger)length];
			uint8_t *bytes = (uint8_t *)copy.mutableBytes;
			NSUInteger offset = (NSUInteger)length > 41 ? 41 : (NSUInteger)length - 1;
			bytes[offset] ^= 0x5a;
			broken = [copy copy];
		}
	}
	sqlite3_finalize(select);
	if (broken == nil) return NO;
	sqlite3_stmt *update = NULL;
	if (sqlite3_prepare_v2(handle, "UPDATE layout_pages_v1 SET record = ?1 WHERE page_index = ?2;", -1, &update, NULL) != SQLITE_OK) {
		if (update != NULL) sqlite3_finalize(update);
		return NO;
	}
	sqlite3_bind_blob(update, 1, broken.bytes, (int)broken.length, SQLITE_TRANSIENT);
	sqlite3_bind_int64(update, 2, (sqlite3_int64)page);
	BOOL ok = sqlite3_step(update) == SQLITE_DONE;
	sqlite3_finalize(update);
	return ok;
}

static BOOL MADLayoutReplacePageRecord(sqlite3 *handle, NSUInteger page, NSData *record) {
	if (handle == NULL || record == nil) return NO;
	sqlite3_stmt *update = NULL;
	if (sqlite3_prepare_v2(handle, "UPDATE layout_pages_v1 SET record = ?1 WHERE page_index = ?2;", -1, &update, NULL) != SQLITE_OK) {
		if (update != NULL) sqlite3_finalize(update);
		return NO;
	}
	sqlite3_bind_blob(update, 1, record.bytes, (int)record.length, SQLITE_TRANSIENT);
	sqlite3_bind_int64(update, 2, (sqlite3_int64)page);
	BOOL ok = sqlite3_step(update) == SQLITE_DONE;
	sqlite3_finalize(update);
	return ok;
}

static BOOL MADLayoutSwapPageRecords(sqlite3 *handle, NSUInteger first, NSUInteger second) {
	sqlite3_stmt *select = NULL;
	if (sqlite3_prepare_v2(handle, "SELECT record FROM layout_pages_v1 WHERE page_index = ?1;", -1, &select, NULL) != SQLITE_OK) {
		if (select != NULL) sqlite3_finalize(select);
		return NO;
	}
	NSMutableArray<NSData *> *records = [NSMutableArray array];
	NSUInteger pages[2] = { first, second };
	for (int i = 0; i < 2; i++) {
		sqlite3_reset(select);
		sqlite3_clear_bindings(select);
		sqlite3_bind_int64(select, 1, (sqlite3_int64)pages[i]);
		if (sqlite3_step(select) == SQLITE_ROW) {
			const void *blob = sqlite3_column_blob(select, 0);
			int length = sqlite3_column_bytes(select, 0);
			[records addObject:blob != NULL ? [NSData dataWithBytes:blob length:(NSUInteger)length] : [NSData data]];
		}
	}
	sqlite3_finalize(select);
	if (records.count != 2) return NO;
	sqlite3_stmt *update = NULL;
	if (sqlite3_prepare_v2(handle, "UPDATE layout_pages_v1 SET record = ?1 WHERE page_index = ?2;", -1, &update, NULL) != SQLITE_OK) {
		if (update != NULL) sqlite3_finalize(update);
		return NO;
	}
	for (int i = 0; i < 2; i++) {
		NSData *replacement = records[(NSUInteger)(1 - i)];
		sqlite3_reset(update);
		sqlite3_clear_bindings(update);
		sqlite3_bind_blob(update, 1, replacement.bytes, (int)replacement.length, SQLITE_TRANSIENT);
		sqlite3_bind_int64(update, 2, (sqlite3_int64)pages[i]);
		sqlite3_step(update);
	}
	sqlite3_finalize(update);
	return YES;
}

static void MADLayoutCacheCloseFormatter(MADHeadlessDocument *document) {
	[document.reportFormatter discardScratchCaches];
}

static NSArray<NSString *> *MADLayoutVersionedFiles(MADHeadlessDocument *document) {
	NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:document.cachedFilesDirectory.path error:NULL] ?: @[];
	NSMutableArray<NSString *> *result = [NSMutableArray array];
	for (NSString *name in names) {
		if ([name rangeOfString:@"_v2_"].location != NSNotFound && [name hasSuffix:@".madac"]) [result addObject:name];
	}
	return [result sortedArrayUsingSelector:@selector(compare:)];
}

static RptqQueryField *MADLayoutCacheFieldNamed(RptqQuery *query, NSString *schemaName) {
	for (RptqQueryTable *table in query.hasQueryTables) {
		for (RptqQueryField *field in table.hasQueryFields) {
			if ([field.databaseSchemaField.name isEqualToString:schemaName]) return field;
		}
	}
	return nil;
}

static void MADLayoutCacheAddElement(RptqStoreContext *context, RptqDocumentSection *section,
									 RptqDocumentElement *element, CGFloat x, CGFloat y,
									 CGFloat width, CGFloat height) {
	[element setSizeWidth:(float)width height:(float)height];
	[section addDocumentObject:element withDropPoint:CGPointMake(x, y) managedObjectContext:context];
	element.inSectionRow = section.hasRows.firstObject;
}

static MADHeadlessDocument *MADLayoutCacheConfiguredDocument(Class documentClass,
															 NSString *name,
															 NSString *directory,
															 NSURL **outSourceURL,
															 RptqDocumentElement **outDetailElement,
															 RptqDocumentSection **outDetailSection,
															 NSString **outError) {
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"layout-source.sqlite"]];
	NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject:
		@"CREATE TABLE sales (id INTEGER, region TEXT, amount \"TEXT MAD_DECIMAL(38,2)\");"];
	[statements addObject:@"BEGIN;"];
	for (int identifier = 1; identifier <= 120; identifier++) {
		NSString *region = identifier <= 100 ? @"A" : @"B";
		[statements addObject:[NSString stringWithFormat:@"INSERT INTO sales VALUES (%d, '%@', '1.25');", identifier, region]];
	}
	[statements addObject:@"COMMIT;"];
	if (!MADCompositionCreateSource(sourceURL, statements)) {
		if (outError) *outError = @"source";
		return nil;
	}
	MADHeadlessDocument *document = nil;
	NSString *errorDescription = nil;
	// MADCompositionDocument creates a fresh directory per call; this helper is
	// used with explicit-directory documents below, so build through the public
	// create path and copy the source into place.
	document = MADCompositionDocumentOfClass(documentClass, name, sourceURL,
											 @"sales", @[@"id", @"region", @"amount"], &errorDescription);
	if (document == nil) {
		if (outError) *outError = errorDescription ?: @"document";
		return nil;
	}
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *regionField = query ? MADLayoutCacheFieldNamed(query, @"region") : nil;
	RptqQueryField *idField = query ? MADLayoutCacheFieldNamed(query, @"id") : nil;
	RptqQueryField *amountField = query ? MADLayoutCacheFieldNamed(query, @"amount") : nil;
	if (regionField == nil || idField == nil || amountField == nil || model.hasDetailSection == nil) {
		if (outError) *outError = @"fields";
		return nil;
	}
	RptqQueryGroup *group = [RptqQueryGroup newQueryGroupQueryWithSortOrder:MADSortOrderAccending
													andManagedObjectContext:context];
	group.hasField = regionField;
	group.inQuery = query;
	[query addHasQueryGroupsObject:group];
	RptqDocumentSection *groupHeader = [RptqDocumentSection newDocumentSectionOfType:MADDocumentSectionTypeGroupHeader
														  forManagedObjectContext:context];
	groupHeader.inGroup = group;
	RptqDocumentSectionRows *headerRow = [RptqDocumentSectionRows newDocumentSectionRowsForManagedObjectContext:context];
	headerRow.inSection = groupHeader;
	[groupHeader addHasRowsFixed:headerRow];
	[group addHasSectionObject:groupHeader];
	[groupHeader setInterfaceHeight:24.0];
	RptqDocumentSection *groupFooter = [RptqDocumentSection newDocumentSectionOfType:MADDocumentSectionTypeGroupFooter
														  forManagedObjectContext:context];
	groupFooter.inGroup = group;
	RptqDocumentSectionRows *footerRow = [RptqDocumentSectionRows newDocumentSectionRowsForManagedObjectContext:context];
	footerRow.inSection = groupFooter;
	[groupFooter addHasRowsFixed:footerRow];
	[group addHasSectionObject:groupFooter];
	[groupFooter setInterfaceHeight:24.0];
	RptqDocumentElementGroupKey *keyElement = (RptqDocumentElementGroupKey *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementGroupKey class]) identifier:0];
	keyElement.type = MADPrintPageElementTypeGroupKey;
	keyElement.groupNumber = 0;
	MADLayoutCacheAddElement(context, groupHeader, keyElement, 8, 2, 120, 18);
	RptqDocumentElementAggregate *groupSum = (RptqDocumentElementAggregate *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementAggregate class]) identifier:0];
	groupSum.type = MADPrintPageElementTypeAggregate;
	groupSum.aggregateField = amountField;
	groupSum.functionType = MTAggregateFunctionTypeSum;
	groupSum.groupType = MTAggregateGroupByTypeSection;
	groupSum.groupNumber = 0;
	MADLayoutCacheAddElement(context, groupFooter, groupSum, 8, 2, 140, 18);
	RptqDocumentElementAggregate *reportSum = (RptqDocumentElementAggregate *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementAggregate class]) identifier:0];
	reportSum.type = MADPrintPageElementTypeAggregate;
	reportSum.aggregateField = amountField;
	reportSum.functionType = MTAggregateFunctionTypeSum;
	reportSum.groupType = MTAggregateGroupByTypeReport;
	reportSum.groupNumber = 0;
	MADLayoutCacheAddElement(context, model.hasReportFooterSection ?: model.hasDetailSection, reportSum, 8, 2, 140, 18);
	RptqDocumentElementLabelDataField *idElement = (RptqDocumentElementLabelDataField *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementLabelDataField class]) identifier:0];
	idElement.type = MADPrintPageElementTypeLabelDynamic;
	idElement.referencesQueryField = idField;
	MADLayoutCacheAddElement(context, model.hasDetailSection, idElement, 8, 2, 120, 40);
	NSError *error = nil;
	if (![context save:&error]) {
		if (outError) *outError = error.description ?: @"save";
		return nil;
	}
	[document invalidateQueryAndModelCaches];
	error = nil;
	if (!MADReportExporterRefreshDocument(document, &error)) {
		if (outError) *outError = error.description ?: @"refresh";
		return nil;
	}
	[document prepareForQuery];
	if (outSourceURL) *outSourceURL = sourceURL;
	if (outDetailElement) *outDetailElement = idElement;
	if (outDetailSection) *outDetailSection = model.hasDetailSection;
	return document;
}

static NSData *MADLayoutCacheExportJSON(MADHeadlessDocument *document, NSString *name, NSError **outError) {
	NSURL *url = MADReportExporterOutputURL(name);
	id <MADReportExporting> exporter = [[MADReportExporterJSONReport alloc] init];
	NSError *error = nil;
	if (![exporter exportDocument:document toURL:url options:MADReportExportOptionsDeterministic error:&error]) {
		if (outError) *outError = error;
		return nil;
	}
	return [NSData dataWithContentsOfURL:url];
}

static NSArray<NSString *> *MADLayoutCachePageSnapshot(MADHeadlessDocument *document, NSError **outError) {
	MADReportFormatter *formatter = document.reportFormatter;
	CGRect trim = [MADReportPageBuilder pageTrimBoxForDocument:document];
	MADReportPageBuilder *builder = [[MADReportPageBuilder alloc] initWithDataSource:document];
	NSMutableArray<NSString *> *snapshot = [NSMutableArray array];
	for (NSUInteger pageIndex = 0; pageIndex < formatter.numberOfPages; pageIndex++) {
		NSError *pageError = nil;
		MADReportPageRepresentation *page = [builder buildPageAtIndex:pageIndex inPageRect:trim draw:NULL error:&pageError];
		if (page == nil) {
			if (outError) *outError = pageError;
			return nil;
		}
		NSMutableString *line = [NSMutableString stringWithFormat:@"P%lu", (unsigned long)pageIndex];
		for (MADReportSectionRepresentation *section in [page allSections]) {
			[line appendFormat:@"|S%d:G%lu", (int)section.type, (unsigned long)section.groupLevel];
			for (MADReportSectionRowsRepresentation *row in [section allRows]) {
				for (MADReportLineRepresentation *representation in [row allLines]) {
					NSString *text = [representation text] ?: @"";
					[line appendFormat:@":<%.*s>", (int)MIN(text.length, (NSUInteger)40), text.UTF8String];
				}
			}
		}
		[snapshot addObject:line];
	}
	return snapshot;
}

static void MADLayoutCacheIdentityTestRun(void) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:NULL error:NULL];
	RptqDocumentElement *detailElement = nil;
	RptqDocumentSection *detailSection = nil;
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADLayoutCacheConfiguredDocument([MADHeadlessDocument class], @"Identity.mad", directory,
																	NULL, &detailElement, &detailSection, &errorDescription);
	LC_NOT_NIL(document, errorDescription ?: @"identity document opened");
	if (document == nil) return;
	MADReportFormatter *formatter = document.reportFormatter;
	[document format];
	LC_NIL(formatter.renderError, "first format reports no render error");
	NSString *digest0 = [formatter layoutDependencyDigest];
	LC_CHECK(digest0.length == 64, "dependency digest is a 64-character SHA-256 hex string");
	NSUInteger pages0 = formatter.numberOfPages;
	LC_CHECK(pages0 >= 2, "configured grouped report spans several pages");
	NSArray<NSString *> *files0 = MADLayoutVersionedFiles(document);
	LC_CHECK(files0.count == 2, "one versioned index and one versioned layout store are published");

	// Unchanged definition and generation: same identity, cache hit, no rewrite.
	[document format];
	LC_EQUAL([formatter layoutDependencyDigest], digest0, "unchanged definition keeps the identity");
	LC_EQUAL(@(formatter.numberOfPages), @(pages0), "unchanged definition keeps the pages");
	LC_EQUAL(MADLayoutVersionedFiles(document), files0, "reuse does not create another namespace file");

	// Pure presentation edit: identity changes conservatively and rebuilds.
	RptqDocumentElement *detail = detailElement;
	id originalFontname = [detailElement.backingObject attributeValue:@"fontname"];
	id originalFontsize = [detailElement.backingObject attributeValue:@"fontsize"];
	detailElement.fontname = @"Courier";
	detailElement.fontsize = 17;
	NSString *fontDigest = [formatter layoutDependencyDigest];
	LC_CHECK(![fontDigest isEqualToString:digest0], "a font change alters the layout identity");
	[detailElement.backingObject setAttributeValue:originalFontname forName:@"fontname"];
	[detailElement.backingObject setAttributeValue:originalFontsize forName:@"fontsize"];
	[document.storeContext markObjectChanged:detailElement];
	LC_EQUAL([formatter layoutDependencyDigest], digest0, "undoing the font edit restores the identity");

	// Pagination-changing geometry edit: identity changes, rebuild produces new pages.
	[detail setSizeHeight:4];
	NSString *geometryDigest = [formatter layoutDependencyDigest];
	LC_CHECK(![geometryDigest isEqualToString:digest0], "an element geometry edit alters the layout identity");
	[document format];
	LC_NIL(formatter.renderError, "reformat after geometry edit succeeds");
	NSUInteger densePages = formatter.numberOfPages;
	LC_CHECK(densePages != pages0, "geometry edit changes pagination rather than reusing stale pages");
	[detail setSizeHeight:40];
	LC_EQUAL([formatter layoutDependencyDigest], digest0, "restoring geometry restores the identity");
	[document format];
	LC_EQUAL(@(formatter.numberOfPages), @(pages0), "restored definition reuses the original layout pages");
	(void)detailSection;

	// Page geometry (paper/layout size) is part of the identity.
	CGSize originalSizeUsed = document.paperSize;
	[formatter format:CGSizeMake(400, 500) contentChanged:NO];
	NSString *sizeDigest = [formatter layoutDependencyDigest];
	LC_CHECK(![sizeDigest isEqualToString:digest0], "a layout-size change alters the identity");
	[document format];
	LC_EQUAL([formatter layoutDependencyDigest], digest0, "restoring the paper size restores the identity");
	(void)originalSizeUsed;

	// Typography/locale presentation: numeric format locale is part of the definition.
	RptqNumericFormat *numericFormat = (RptqNumericFormat *)[document.storeContext insertObjectForEntity:
		NSStringFromClass([RptqNumericFormat class]) identifier:0];
	numericFormat.enabled = YES;
	numericFormat.decimalCount = 2;
	[numericFormat setValue:@"fr_FR" forKey:@"locale"];
	detailElement.numericFormat = numericFormat;
	NSString *localeFr = [formatter layoutDependencyDigest];
	[numericFormat setValue:@"de_DE" forKey:@"locale"];
	NSString *localeDe = [formatter layoutDependencyDigest];
	LC_CHECK(![localeFr isEqualToString:localeDe], "a locale change alters the layout identity");
	[numericFormat setValue:@"fr_FR" forKey:@"locale"];
	LC_EQUAL([formatter layoutDependencyDigest], localeFr, "restoring the locale restores the identity");

	// Group nesting: adding a group alters ordered grouping semantics.
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:document.storeContext];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *idField = MADLayoutCacheFieldNamed(query, @"id");
	RptqQueryGroup *nested = [RptqQueryGroup newQueryGroupQueryWithSortOrder:MADSortOrderDecending
												   andManagedObjectContext:document.storeContext];
	nested.hasField = idField;
	nested.inQuery = query;
	[query addHasQueryGroupsObject:nested];
	NSString *nestedDigest = [formatter layoutDependencyDigest];
	LC_CHECK(![nestedDigest isEqualToString:localeFr], "changing group nesting alters the layout identity");

	// Refresh: a new published result generation derives a new identity.
	[document.storeContext deleteObject:nested error:NULL];
	NSError *refreshError = nil;
	LC_CHECK(MADReportExporterRefreshDocument(document, &refreshError), refreshError ? refreshError.description.UTF8String : "refresh succeeds");
	[document prepareForQuery];
	[document format];
	NSString *refreshedDigest = [formatter layoutDependencyDigest];
	LC_CHECK(![refreshedDigest isEqualToString:digest0], "refresh changes the published generation identity");
	LC_NIL(formatter.renderError, "format after refresh succeeds");

	// Distinct documents with the same filename in different folders derive
	// different identities and never share a derived namespace.
	NSString *secondDirectory = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:secondDirectory withIntermediateDirectories:YES attributes:NULL error:NULL];
	RptqDocumentElement *secondElement = nil;
	RptqDocumentSection *secondSection = nil;
	MADHeadlessDocument *secondDocument = MADLayoutCacheConfiguredDocument([MADHeadlessDocument class], @"Identity.mad", secondDirectory,
																		   NULL, &secondElement, &secondSection, NULL);
	LC_NOT_NIL(secondDocument, "second same-named document opened");
	if (secondDocument != nil) {
		[secondDocument format];
		NSString *secondDigest = [secondDocument.reportFormatter layoutDependencyDigest];
		LC_CHECK(![secondDigest isEqualToString:digest0], "same-named documents in different folders have distinct identities");
		LC_CHECK(![secondDigest isEqualToString:refreshedDigest], "distinct document identity differs from the refreshed generation");
	}
	// Cache namespace isolation across generations: prior files are retained, never destroyed.
	NSArray<NSString *> *filesAfter = MADLayoutVersionedFiles(document);
	LC_CHECK(filesAfter.count >= files0.count, "earlier derived namespaces are retained");
}

static void MADLayoutCacheCorruptionRecoveryTestRun(void) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:NULL error:NULL];
	NSURL *sourceURL = nil;
	RptqDocumentElement *detailElement = nil;
	RptqDocumentSection *detailSection = nil;
	NSString *errorDescription = nil;
	MADLayoutCorruptingDocument *document = (MADLayoutCorruptingDocument *)MADLayoutCacheConfiguredDocument([MADLayoutCorruptingDocument class],
																										 @"Recover.mad", directory, &sourceURL,
																										 &detailElement, &detailSection, &errorDescription);
	LC_NOT_NIL(document, errorDescription ?: @"recovery document opened");
	if (document == nil) return;
	[document format];
	LC_NIL(document.reportFormatter.renderError, "baseline format succeeds");
	NSDictionary *receiptManifest = nil;
	NSError *receiptError = nil;
	LC_EQUAL(@(MADPublicationReadReceipt(document, &receiptManifest, &receiptError)),
			 @(MADPublicationReceiptStateValid), "the baseline publication has a valid receipt");
	NSString *receiptPath = [document.cachedFilesDirectory.path stringByAppendingPathComponent:@"generation.json"];
	NSData *receiptBytes = [NSData dataWithContentsOfFile:receiptPath];
	LC_NOT_NIL(receiptBytes, "baseline generation receipt bytes exist");
	NSString *resultIdentifier = document.currentResult.identifier;
	LC_NOT_NIL(resultIdentifier, "baseline result identifier exists");
	NSError *snapshotError = nil;
	NSArray<NSString *> *cleanSnapshot = MADLayoutCachePageSnapshot(document, &snapshotError);
	LC_NOT_NIL(cleanSnapshot, snapshotError ? snapshotError.description : @"clean page snapshot built");
	NSData *cleanExport = MADLayoutCacheExportJSON(document, @"layout-clean.report.json", NULL);
	LC_NOT_NIL(cleanExport, "clean export produced");
	LC_CHECK(![[NSFileManager defaultManager] fileExistsAtPath:sourceURL.path] ||
			 [[NSFileManager defaultManager] removeItemAtURL:sourceURL error:NULL],
			 "source database removed to prove offline recovery");

	// A legacy-namespace file beside the versioned namespace must never be
	// removed or rewritten by derived-layout recovery.
	NSMutableArray<NSString *> *legacySentinelPaths = [NSMutableArray array];
	for (NSString *name in MADLayoutVersionedFiles(document)) {
		NSRange marker = [name rangeOfString:@"_v2_"];
		if (marker.location == NSNotFound) continue;
		NSString *legacyName = [[name substringToIndex:marker.location] stringByAppendingPathExtension:@"madac"];
		NSString *legacyPath = [document.cachedFilesDirectory.path stringByAppendingPathComponent:legacyName];
		if ([[NSFileManager defaultManager] fileExistsAtPath:legacyPath]) continue;
		NSData *sentinel = [[NSString stringWithFormat:@"legacy sentinel %@", legacyName] dataUsingEncoding:NSUTF8StringEncoding];
		LC_CHECK([sentinel writeToFile:legacyPath options:NSDataWritingAtomic error:NULL],
				 "legacy sentinel file written");
		[legacySentinelPaths addObject:legacyPath];
	}
	LC_CHECK(legacySentinelPaths.count >= 2, "both legacy base-namespace sentinel files exist");

	// Valid records from the two stores that disagree on page 0 membership must
	// be rejected as a pair and rebuilt, never mixed into output.
	document.corruptionMode = MADLayoutCorruptionMismatchedIndexRows;
	NSError *pairExportError = nil;
	NSData *pairExport = MADLayoutCacheExportJSON(document, @"layout-mismatched-pair.report.json", &pairExportError);
	LC_NOT_NIL(pairExport, pairExportError ? pairExportError.description : @"mismatched valid index/layout pair recovers");
	LC_EQUAL(pairExport, cleanExport, "mismatched valid index/layout pair never mixes into output");
	document.corruptionMode = MADLayoutCorruptionNone;

	// Late-page corruption: the final layout page record is damaged before export.
	document.corruptionMode = MADLayoutCorruptionFlipLastLayoutPage;
	NSError *exportError = nil;
	NSData *recoveredExport = MADLayoutCacheExportJSON(document, @"layout-recovered.report.json", &exportError);
	LC_NOT_NIL(recoveredExport, exportError ? exportError.description : @"late-page corruption recovers during export");
	LC_EQUAL(recoveredExport, cleanExport, "recovered export matches the clean rebuild byte for byte");

	// Direct document/formatter path after reopening caches from the shared store.
	document.corruptionMode = MADLayoutCorruptionNone;
	[document format];
	LC_NIL(document.reportFormatter.renderError, "reformat before direct-path corruption succeeds");
	MADLayoutCacheCloseFormatter(document);
	NSURL *layoutURL = nil;
	for (NSString *name in MADLayoutVersionedFiles(document)) {
		if ([name rangeOfString:@"lh"].location != NSNotFound) {
			layoutURL = [NSURL fileURLWithPath:[document.cachedFilesDirectory.path stringByAppendingPathComponent:name]];
			break;
		}
	}
	LC_NOT_NIL(layoutURL, "versioned layout store exists");
	if (layoutURL != nil) {
		sqlite3 *handle = NULL;
		if (sqlite3_open(layoutURL.path.UTF8String, &handle) == SQLITE_OK) {
			MADLayoutCorruptPagePayload(handle, 0);
			sqlite3_close(handle);
		}
	}
	[document format];
	LC_NIL(document.reportFormatter.renderError, "reopen after shared-store corruption succeeds");
	NSError *directError = nil;
	NSArray<NSString *> *directSnapshot = MADLayoutCachePageSnapshot(document, &directError);
	LC_NOT_NIL(directSnapshot, directError ? directError.description : @"direct recovered snapshot built");
	LC_EQUAL(directSnapshot, cleanSnapshot, "recovered direct page build matches the clean pages");

	// Swapped pages are detected by their record page identity and rebuilt.
	document.corruptionMode = MADLayoutCorruptionSwapFirstTwoLayoutPages;
	NSData *swappedExport = MADLayoutCacheExportJSON(document, @"layout-swapped.report.json", NULL);
	LC_EQUAL(swappedExport, cleanExport, "swapped page records are never mixed into output");

	// Direct index-page corruption is detected through pair validation.
	document.corruptionMode = MADLayoutCorruptionFlipFirstIndexPage;
	NSData *indexExport = MADLayoutCacheExportJSON(document, @"layout-index-corrupt.report.json", NULL);
	LC_EQUAL(indexExport, cleanExport, "a damaged index page recovers coherently");

	// Incomplete publication manifest: discarding and rebuilding offline matches clean output.
	MADLayoutCacheCloseFormatter(document);
	for (NSString *name in MADLayoutVersionedFiles(document)) {
		NSURL *fileURL = [NSURL fileURLWithPath:[document.cachedFilesDirectory.path stringByAppendingPathComponent:name]];
		sqlite3 *handle = NULL;
		if (sqlite3_open(fileURL.path.UTF8String, &handle) == SQLITE_OK) {
			sqlite3_exec(handle, "UPDATE layout_manifest_v1 SET completed = 0;", NULL, NULL, NULL);
			sqlite3_close(handle);
		}
	}
	document.corruptionMode = MADLayoutCorruptionNone;
	NSError *manifestError = nil;
	NSData *manifestExport = MADLayoutCacheExportJSON(document, @"layout-manifest-corrupt.report.json", &manifestError);
	LC_NOT_NIL(manifestExport, manifestError ? manifestError.description : @"incomplete manifest rebuilds");
	LC_EQUAL(manifestExport, cleanExport, "rebuild after an incomplete manifest matches the clean export");
	// No derived-layout recovery path promoted or rewrote the publication receipt,
	// and the published result generation stayed the same throughout.
	LC_EQUAL([NSData dataWithContentsOfFile:receiptPath], receiptBytes,
			 "layout recovery leaves the publication receipt byte-for-byte unchanged");
	receiptError = nil;
	receiptManifest = nil;
	LC_EQUAL(@(MADPublicationReadReceipt(document, &receiptManifest, &receiptError)),
			 @(MADPublicationReceiptStateValid), "the publication receipt remains valid after layout recovery");
	LC_EQUAL(document.currentResult.identifier, resultIdentifier,
			 "layout recovery does not publish a new result generation");
	LC_EQUAL(@(document.reportFormatter.derivedLayoutRecoveryAttempted), @NO,
			 "at most one recovery attempt is left active after successful rebuild");
	for (NSString *legacyPath in legacySentinelPaths) {
		NSData *sentinel = [NSData dataWithContentsOfFile:legacyPath];
		LC_NOT_NIL(sentinel, "legacy base-namespace file survives layout recovery");
		LC_CHECK([sentinel rangeOfData:[@"legacy sentinel " dataUsingEncoding:NSUTF8StringEncoding]
							   options:0 range:NSMakeRange(0, sentinel.length)].location != NSNotFound,
				 "legacy base-namespace file content is unchanged");
	}
}

static void MADLayoutCacheUnrecoverableTestRun(void) {
#if defined(_WIN32)
	return; // POSIX directory permissions are not available on the Windows host.
#else
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:NULL error:NULL];
	NSURL *sourceURL = nil;
	RptqDocumentElement *detailElement = nil;
	RptqDocumentSection *detailSection = nil;
	NSString *errorDescription = nil;
	MADLayoutCorruptingDocument *document = (MADLayoutCorruptingDocument *)MADLayoutCacheConfiguredDocument([MADLayoutCorruptingDocument class],
																										 @"Unrecoverable.mad", directory, &sourceURL,
																										 &detailElement, &detailSection, &errorDescription);
	LC_NOT_NIL(document, errorDescription ?: @"unrecoverable document opened");
	if (document == nil) return;
	[document format];
	LC_NIL(document.reportFormatter.renderError, "baseline format succeeds before fault injection");
	NSURL *destination = MADReportExporterOutputURL(@"layout-unrecoverable.report.json");
	NSData *sentinel = [@"prior verified destination bytes\n" dataUsingEncoding:NSUTF8StringEncoding];
	[sentinel writeToURL:destination options:NSDataWritingAtomic error:NULL];
	document.corruptionMode = MADLayoutCorruptionFlipLastThenLockDirectory;
	NSError *exportError = nil;
	NSData *exported = MADLayoutCacheExportJSON(document, @"layout-unrecoverable.report.json", &exportError);
	if (document.lockedDirectoryPath.length > 0) {
		[document.reportFormatter discardScratchCaches];
	}
	LC_NIL(exported, "an unrecoverable damaged layout fails the export");
	LC_NOT_NIL(exportError, "the failure is reported as an error");
	LC_EQUAL(exportError.domain, MADReportRenderErrorDomain, "the failure keeps the render error domain");
	LC_EQUAL(@(exportError.code), @(MADReportRenderErrorDerivedLayoutCorrupt), "the failure identifies derived layout corruption");
	LC_EQUAL([NSData dataWithContentsOfURL:destination], sentinel, "the existing destination is preserved on failure");
	// A streaming render-side exporter stages a file destination atomically too:
	// a failed layout walk reports NO and leaves the prior destination intact.
	NSURL *flowDestination = MADReportExporterOutputURL(@"layout-unrecoverable.flow.html");
	[sentinel writeToURL:flowDestination options:NSDataWritingAtomic error:NULL];
	NSError *flowError = nil;
	BOOL flowOK = [[[MADReportExporterHTMLFlow alloc] init] exportDocument:document
																	toURL:flowDestination
																  options:MADReportExportOptionsDeterministic
																	error:&flowError];
	LC_CHECK(!flowOK, "the streaming HTML export fails on an unrecoverable damaged layout");
	LC_NOT_NIL(flowError, "the streaming HTML failure is reported");
	LC_EQUAL([NSData dataWithContentsOfURL:flowDestination], sentinel,
			 "the streaming HTML export preserves its existing destination on failure");
#endif
}


@implementation MADReportExporterTests

#pragma mark - The registry

- (void)testTheBuiltInFormatsAreRegisteredByLinking {
	// +load is what registers them, so this is the "a framework that links its
	// exporters has them" check, the way the driver registry's suite is.
	NSArray <NSString *> *names = [MADReportExporterRegistry registeredFormatNames];
	XCTAssertTrue([names containsObject: @"csv"]);
	XCTAssertTrue([names containsObject: @"tsv"]);
	XCTAssertTrue([names containsObject: @"json"]);
	XCTAssertTrue([names containsObject: @"text"]);

	XCTAssertEqual([MADReportExporterRegistry exporterClassForFormat: @"tsv"], [MADReportExporterTSV class]);
	XCTAssertEqual([MADReportExporterRegistry exporterClassForFormat: @"csv"], [MADReportExporterCSV class]);
	XCTAssertEqual([MADReportExporterRegistry exporterClassForFormat: @"json"], [MADReportExporterJSON class]);
	XCTAssertEqual([MADReportExporterRegistry exporterClassForFormat: @"text"], [MADReportExporterText class]);
}

- (void)testTheFormatNamesAreSorted {
	NSArray <NSString *> *names = [MADReportExporterRegistry registeredFormatNames];
	XCTAssertEqualObjects(names, [names sortedArrayUsingSelector: @selector(compare:)],
						  @"the names are handed out in one order, so a usage line reads the same twice");
}

- (void)testLookupIsCaseInsensitiveAndAnUnknownNameIsNil {
	XCTAssertEqual([MADReportExporterRegistry exporterClassForFormat: @"JSON"], [MADReportExporterJSON class]);
	XCTAssertNil([MADReportExporterRegistry exporterClassForFormat: @"yaml"]);
	XCTAssertNil([MADReportExporterRegistry exporterClassForFormat: @""]);
}

- (void)testRegistrationIsVisibleThroughTheLookup {
	[MADReportExporterRegistry registerExporterClass: [MADTestReportExporter class]];
	XCTAssertEqual([MADReportExporterRegistry exporterClassForFormat: @"test-format"], [MADTestReportExporter class]);
	XCTAssertTrue([[MADReportExporterRegistry registeredExporterClasses] containsObject: [MADTestReportExporter class]]);
	XCTAssertNoThrow([MADReportExporterRegistry registerExporterClass: [MADTestReportExporter class]]);
}

// The render-side formats: json-report and the two HTML ones read the page walk,
// which is compiled on both platforms now (docs/developers/build/linux.md §9 Phase E); pdf draws with
// Core Graphics and is Apple's, so it registers everywhere and says so.
- (void)testTheRenderSideFormatsAreRegistered {
	XCTAssertEqual([MADReportExporterRegistry exporterClassForFormat: @"html"], [MADReportExporterHTML class]);
	XCTAssertEqual([MADReportExporterRegistry exporterClassForFormat: @"html-flow"], [MADReportExporterHTMLFlow class]);
	XCTAssertEqual([MADReportExporterRegistry exporterClassForFormat: @"pdf"], [MADReportExporterPDF class]);

	XCTAssertTrue([MADReportExporterHTML isAvailable]);
	XCTAssertTrue([MADReportExporterHTMLFlow isAvailable]);
	XCTAssertEqualObjects([MADReportExporterHTML fileExtension], @"html");
	XCTAssertEqualObjects([MADReportExporterHTMLFlow fileExtension], @"html");
	XCTAssertFalse([MADReportExporterHTML requiresOutputPath], @"a file a browser opens writes to a stream");
	XCTAssertFalse([MADReportExporterHTMLFlow requiresOutputPath], @"the same");
}

- (void)testThePDFFormatDrawsHereAndNeedsAFile {
	XCTAssertEqual([MADReportExporterRegistry exporterClassForFormat: @"pdf"], [MADReportExporterPDF class]);
	XCTAssertTrue([MADReportExporterPDF isAvailable]);
	XCTAssertNil([MADReportExporterPDF unavailableReason]);
	XCTAssertEqualObjects([MADReportExporterPDF fileExtension], @"pdf");
	XCTAssertTrue([MADReportExporterPDF requiresOutputPath], @"Core Graphics writes a file, not a stream");
}

- (void)testTheReportFormatIsRegisteredAndAnswersForThisPlatform {
	Class <MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: @"json-report"];
	XCTAssertEqual(exporterClass, [MADReportExporterJSONReport class]);
	XCTAssertEqualObjects([exporterClass fileExtension], @"json", @"the report member rides in the json shape");
	XCTAssertTrue([exporterClass isKindOfClass: [NSObject class]]);
	XCTAssertTrue([MADReportExporterJSONReport isSubclassOfClass: [MADReportExporterJSON class]],
				  @"the report format is the json format plus one member");

	// The render half is Apple's, so this build answers yes and gives no reason --
	// the Linux port of this suite asserts the opposite, with the reason.
	XCTAssertTrue([exporterClass isAvailable]);
	XCTAssertNil([exporterClass unavailableReason]);
}

- (void)testASecondExporterForOneNameRaises {
	[MADReportExporterRegistry registerExporterClass: [MADTestReportExporter class]];
	// The claim has to fail loudly: keeping one of two formats silently would make
	// which one runs depend on +load order.
	XCTAssertThrows([MADReportExporterRegistry registerExporterClass: [MADTestUsurperReportExporter class]]);
}

#pragma mark - The shared spellings

- (void)testQuotedStringEscapesTheJSONMetacharacters {
	XCTAssertEqualObjects([MADReportExporterJSON quotedString: @"plain"], @"\"plain\"");
	XCTAssertEqualObjects([MADReportExporterJSON quotedString: @"a\"b"], @"\"a\\\"b\"");
	XCTAssertEqualObjects([MADReportExporterJSON quotedString: @"a\\b"], @"\"a\\\\b\"");
	XCTAssertEqualObjects([MADReportExporterJSON quotedString: @"a\nb\tc\rd"], @"\"a\\nb\\tc\\rd\"");
	XCTAssertEqualObjects([MADReportExporterJSON quotedString: @"\001"], @"\"\\u0001\"");
	// Anything above the control range is written as itself: the file is UTF-8, and a
	// reader that takes UTF-8 reads it back.
	XCTAssertEqualObjects([MADReportExporterJSON quotedString: @"Cláudio"], @"\"Cláudio\"");
}

- (void)testNumbersAreSpelledInOneRoundTripForm {
	XCTAssertEqualObjects([MADReportExportSource stringForNumber: @1], @"1");
	XCTAssertEqualObjects([MADReportExportSource stringForNumber: @(-42)], @"-42");
	XCTAssertEqualObjects([MADReportExportSource stringForNumber: @3.5], @"3.5");
	// An integral real prints without a fraction: a JSON reader sees the integer it is.
	XCTAssertEqualObjects([MADReportExportSource stringForNumber: @3.0], @"3");
	XCTAssertEqualObjects([MADReportExportSource stringForNumber: @0.99], @"0.99");
	// 0.1 + 0.2 is not 0.3, and the spelling round-trips rather than flattering it.
	XCTAssertEqualObjects([MADReportExportSource stringForNumber: @(0.1 + 0.2)], @"0.30000000000000004");
	// The huge integer stays an integer: it is an NSNumber of long long, not a double.
	XCTAssertEqualObjects([MADReportExportSource stringForNumber: @9007199254740993LL], @"9007199254740993");
	// NSDecimalNumber's objCType is "d"; its exact digits must bypass the double path.
	XCTAssertEqualObjects([MADReportExportSource stringForNumber: [NSDecimalNumber decimalNumberWithString: @"1158.38"]], @"1158.38");
	XCTAssertEqualObjects([MADReportExportSource stringForNumber: [NSDecimalNumber decimalNumberWithString: @"5.94"]], @"5.94");
	XCTAssertEqualObjects([MADReportExportSource stringForNumber: [NSDecimalNumber decimalNumberWithString: @"-12345678901234567890123456789012345678"]], @"-12345678901234567890123456789012345678");
}

- (void)testDatesAreISO8601InUTC {
	NSDate *epoch = [NSDate dateWithTimeIntervalSince1970: 979257600];	// 2001-01-12 00:00:00Z
	XCTAssertEqualObjects([MADReportExportSource stringForDate: epoch], @"2001-01-12T00:00:00Z");
}

#pragma mark - The London fixture, exported end to end

//  The Mac-side half of the digest gate (the Linux half is
//  Linux/Tests/MADReportExporterTests.m): the same London fixture, the same
//  refresh chain and the same FNV-1a checksums the Linux suite pins, so the
//  "same bytes on both platforms" claim (docs/developers/cli.md's `mad export` section)
//  is asserted on Apple too rather than assumed (docs/project/registers/BUGS.md, "The pinned
//  cross-platform export digests went stale on the Apple side").
//  __FILE__ is the source's absolute path: MADTests -> MAD -> the repository
//  root.
static NSString *MADReportExporterFixturePath(void) {
	NSString *testFile = [@(__FILE__) stringByDeletingLastPathComponent];
	NSString *repositoryRoot = [[testFile stringByDeletingLastPathComponent] stringByDeletingLastPathComponent];
	return [[repositoryRoot stringByAppendingPathComponent: @"CLI/Fixtures"]
			stringByAppendingPathComponent: @"London.portable.mad"];
}

static NSString *MADReportExporterSampleDatabasePath(void) {
	NSString *testFile = [@(__FILE__) stringByDeletingLastPathComponent];
	NSString *repositoryRoot = [[testFile stringByDeletingLastPathComponent] stringByDeletingLastPathComponent];
	return [[repositoryRoot stringByAppendingPathComponent:
			 @"MADDesigner/Resources/Assets/Samples.xcassets/Data/chinook.dataset"]
			stringByAppendingPathComponent: @"chinook.sqlite3"];
}

// The document's Sqlite3 connection stores a bare filename and MADURLFactory
// resolves it against the app-support directory, so the sample goes there.
static void MADReportExporterInstallSampleDatabase(void) {
	NSString *samplePath = MADReportExporterSampleDatabasePath();
	if (![[NSFileManager defaultManager] fileExistsAtPath: samplePath]) return;

	NSURL *supportDirectory = [MADURLFactory newURLLocalApplicationSupportDirectoryForGroupID: [MADApplication groupIdentifier]];
	NSURL *target = [supportDirectory URLByAppendingPathComponent: @"chinook.sqlite3"];
	NSFileManager *fileManager = [NSFileManager defaultManager];
	[fileManager createDirectoryAtURL: supportDirectory withIntermediateDirectories: YES attributes: nil error: NULL];
	[fileManager removeItemAtURL: target error: NULL];
	[fileManager copyItemAtURL: [NSURL fileURLWithPath: samplePath] toURL: target error: NULL];
}

/// The opened, refreshed fixture, or nil.  One document per process, and one
/// refresh, which every export test then reads.
static MADHeadlessDocument *MADReportExporterRefreshedDocument(void) {
	static MADHeadlessDocument *document = nil;
	static BOOL refreshed = NO;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		MADReportExporterInstallSampleDatabase();
		document = [MADHeadlessDocument documentWithContentsOfURL: [NSURL fileURLWithPath: MADReportExporterFixturePath()]
														   error: NULL];
	});
	if (document == nil || refreshed) return document;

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
	refreshed = queue.operationCount == 0 && refresh.errors.count == 0;
	return document;
}

static NSURL *MADReportExporterOutputURL(NSString *name) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	return [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: name]];
}

static NSData *MADReportExporterOutput(Class <MADReportExporting> exporterClass, NSString *name, NSString **errorDescription) {
	MADHeadlessDocument *document = MADReportExporterRefreshedDocument();
	if (document == nil) return nil;

	NSURL *url = MADReportExporterOutputURL(name);
	id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
	NSError *error = nil;
	if (![exporter exportDocument: document toURL: url options: MADReportExportOptionsNone error: &error]) {
		*errorDescription = [error description];
		return nil;
	}
	return [NSData dataWithContentsOfURL: url];
}

#pragma mark - Publication fixtures

/// A fresh copy of the London fixture under a unique name, so opening it does not
/// unarchive over the shared export fixture's guts.
static MADFailingPublicationDocument *MADReportExporterNewPublicationDocument(void) {
	MADReportExporterInstallSampleDatabase();
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory
							  withIntermediateDirectories: YES
											   attributes: NULL
													error: NULL];
	NSString *name = [NSString stringWithFormat: @"publication-%@.mad", [[NSUUID UUID] UUIDString]];
	NSURL *copy = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: name]];
	NSError *error = nil;
	if (![[NSFileManager defaultManager] copyItemAtURL: [NSURL fileURLWithPath: MADReportExporterFixturePath()]
												 toURL: copy
												 error: &error]) {
		return nil;
	}
	return (MADFailingPublicationDocument *)[MADFailingPublicationDocument documentWithContentsOfURL: copy error: &error];
}

static BOOL MADReportExporterRefreshDocument(MADHeadlessDocument *document, NSError **outError) {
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
	if (outError != NULL && refresh.errors.count > 0) {
		*outError = refresh.errors.firstObject;
	}
	return queue.operationCount == 0 && refresh.errors.count == 0;
}

// An equality predicate on an integer field with a value the fixture cannot hold.
// The projection is unchanged; the result is zero rows.
static RptqQueryPredicate *MADReportExporterAddImpossiblePredicate(MADHeadlessDocument *document) {
	RptqStoreContext *context = document.storeContext;
	RptqQuery *query = document.activeDocumentModel.defaultDatabase.defaultQuery;
	RptqQueryField *field = nil;
	for (RptqQueryTable *table in query.hasQueryTables) {
		for (RptqQueryField *candidate in table.hasQueryFields) {
			int16_t type = candidate.databaseSchemaField.dataType;
			if (type == MADDataTypeInteger || type == MADDataTypeLong ||
				type == MADDataTypeLongLong || type == MADDataTypeShort) {
				field = candidate;
				break;
			}
		}
		if (field != nil) break;
	}
	if (field == nil) return nil;

	RptqQueryPredicate *predicate =
		(RptqQueryPredicate *)[context insertObjectForEntity: @"RptqQueryPredicate" identifier: 0];
	predicate.comparson = (int16_t)MADPredicateOperatorEqual;
	predicate.hasLeftField = field;
	predicate.rigthFieldID = @"-1";
	[query addHasQueryPredicateObject: predicate];
	return predicate;
}

static void MADReportExporterRemovePredicate(MADHeadlessDocument *document, RptqQueryPredicate *predicate) {
	if (predicate == nil) return;
	RptqQuery *query = document.activeDocumentModel.defaultDatabase.defaultQuery;
	[query removeHasQueryPredicateObject: predicate];
	[document.storeContext deleteObject: predicate error: NULL];
}

/// FNV-1a, 64 bit: the whole output's bytes in one number, the same checksum
/// the Linux suite pins (Linux/Tests/MADReportExporterTests.m), so a spelling
/// that differs between GNUstep and Apple fails here rather than going
/// unnoticed.
static uint64_t MADReportExporterChecksum(NSData *data) {
	uint64_t hash = 14695981039346656037ULL;
	const uint8_t *bytes = data.bytes;
	for (NSUInteger index = 0; index < data.length; index++) {
		hash ^= (uint64_t)bytes[index];
		hash *= 1099511628211ULL;
	}
	return hash;
}

static NSString *MADReportExporterSHA256(NSData *data) {
	unsigned char digest[CC_SHA256_DIGEST_LENGTH];
	CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
	NSMutableString *hex = [[NSMutableString alloc] initWithCapacity: CC_SHA256_DIGEST_LENGTH * 2];
	for (NSUInteger index = 0; index < CC_SHA256_DIGEST_LENGTH; index++) {
		[hex appendFormat: @"%02x", digest[index]];
	}
	return hex;
}

- (void)testTheTSVFieldQuoting {
	XCTAssertEqualObjects([MADReportExporterTSV escapedField: @"plain, text"], @"plain, text");
	XCTAssertEqualObjects([MADReportExporterTSV escapedField: @""], @"");
	XCTAssertEqualObjects([MADReportExporterTSV escapedField: @"a\tb"], @"\"a\tb\"");
	XCTAssertEqualObjects([MADReportExporterTSV escapedField: @"a\rb"], @"\"a\rb\"");
	XCTAssertEqualObjects([MADReportExporterTSV escapedField: @"a\nb"], @"\"a\nb\"");
	XCTAssertEqualObjects([MADReportExporterTSV escapedField: @"a\"b"], @"\"a\"\"b\"");
}

- (void)testTheTSVHeaderFollowsTheLondonQuery {
	MADHeadlessDocument *document = MADReportExporterRefreshedDocument();
	XCTSkipIf(document == nil, @"the London fixture could not be opened and refreshed");

	NSString *errorDescription = nil;
	NSData *data = MADReportExporterOutput([MADReportExporterTSV class], @"london.tsv", &errorDescription);
	XCTAssertNotNil(data, @"%@", errorDescription);
	if (data == nil) return;
	NSString *tsv = [[NSString alloc] initWithData: data encoding: NSUTF8StringEncoding];
	NSArray <NSString *> *lines = [tsv componentsSeparatedByString: @"\n"];
	XCTAssertEqual(lines.count, (NSUInteger)78);
	XCTAssertEqualObjects(lines.lastObject, @"");

	// London keys contain literal quotes but no tabs or newlines.
	NSMutableArray *keys = [NSMutableArray array];
	for (NSString *field in [lines.firstObject componentsSeparatedByString: @"\t"]) {
		XCTAssertTrue(field.length >= 2 && [field hasPrefix: @"\""] && [field hasSuffix: @"\""]);
		if (field.length < 2) return;
		NSString *key = [field substringWithRange: NSMakeRange(1, field.length - 2)];
		[keys addObject: [key stringByReplacingOccurrencesOfString: @"\"\"" withString: @"\""]];
	}
	XCTAssertEqualObjects(keys, document.mainQuery.fieldKeys);
}

- (void)testTheTSVRowsPreserveSpecialCharactersAndEmptyFields {
	NSString *directory = MADTestTextTemporaryDirectory();
	MADTestExportDocument *document = MADTestTextExportDocument(directory, @[@"id", @"name", @"note"], @[
		@{ @"id": @1, @"name": @"a\t\"b\"\r\n", @"note": [NSNull null] },
		@{ @"id": @2, @"name": @"", @"note": @"c,d" },
	], 2, nil);
	NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"rows.tsv"]];
	NSError *error = nil;
	XCTAssertTrue([[[MADReportExporterTSV alloc] init] exportDocument: document toURL: url
		options: MADReportExportOptionsNone error: &error], @"%@", error);
	XCTAssertEqualObjects(MADTestTextStringFromData([NSData dataWithContentsOfURL: url]),
		@"id\tname\tnote\n1\t\"a\t\"\"b\"\"\r\n\"\t\n2\t\tc,d\n");
	[document.dataTable closeConnections];
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

- (void)testTheExportsMatchTheLinuxPinnedChecksums {
	MADHeadlessDocument *document = MADReportExporterRefreshedDocument();
	XCTSkipIf(document == nil, @"the London fixture could not be opened and refreshed");

	struct {
		Class exporterClass;
		NSString *name;
		uint64_t checksum;
	} formats[] = {
		{ [MADReportExporterText class], @"london.txt", 0x03008506CF27F6EFULL },
		{ [MADReportExporterCSV class], @"london.csv", 0xFF1C607E7D2F3391ULL },
		{ [MADReportExporterJSON class], @"london.json", 0xB548747AC759A4ABULL },
		// The London fixture repeats the inner InvoiceLine.InvoiceId key (the
		// invoice number) across Album.Title boundaries, so its inner footer
		// separates on each parent transition and adds the invoice totals the
		// older section walk dropped.
		{ [MADReportExporterJSONReport class], @"london.report.json", 0xB42CCC8DD90086C3ULL },
		{ [MADReportExporterHTML class], @"london.html", 0x18BF1ACFE8579AB7ULL },
		{ [MADReportExporterHTMLFlow class], @"london.flow.html", 0xB1BE92B1994C19F1ULL },
	};
	for (NSUInteger index = 0; index < sizeof(formats) / sizeof(formats[0]); index++) {
		NSString *errorDescription = nil;
		NSData *data = MADReportExporterOutput(formats[index].exporterClass, formats[index].name, &errorDescription);
		XCTAssertNotNil(data, @"the %@ export failed: %@", formats[index].name, errorDescription);
		if (data == nil) continue;
		XCTAssertEqualObjects(@(MADReportExporterChecksum(data)), @(formats[index].checksum),
							  @"the %@ export's bytes are the ones the Linux suite pins", formats[index].name);
	}
}

- (void)testTheReproducibleWriteMatchesTheLinuxPinnedBytes {
	MADHeadlessDocument *document = MADReportExporterRefreshedDocument();
	XCTSkipIf(document == nil, @"the London fixture could not be opened and refreshed");

	NSURL *url = MADReportExporterOutputURL(@"london-copy.mad");
	NSError *error = nil;
	XCTAssertTrue([document writeToURL: url reproducible: YES error: &error],
				  @"the reproducible write failed: %@", error);
	NSData *data = [NSData dataWithContentsOfURL: url];
	XCTAssertNotNil(data);
	if (data == nil) return;
	// The writer's bytes are not touched by the export order -- the cache is a
	// companion file, not a document member -- so this pin stays as it was.
	XCTAssertEqual(data.length, (NSUInteger)16261);
	XCTAssertEqualObjects(MADReportExporterSHA256(data), @"09815b24e91e03b6e526008f7c2700074fed10679771b9e1ee4609e54a1192f5");
}

- (void)testTheFormatterComparesStringGroupKeysByTheDefinedOrder {
	//  The formatter walks group boundaries with its own string comparator
	//  (+compareValue:withValue:forDataType:), and the cache's ORDER BY sorts
	//  the same keys with the LSASC collation; both must agree with
	//  -[NSString mad_orderedCompare:] on every pair, or the sections the walk
	//  finds will not be the sections the ORDER BY produced (docs/developers/cli.md's
	//  `mad export` section).
	NSArray *keys = @[@"", @"a", @"A", @"B", @"b", @"Core", @"[1997] Black Light Syndrome",
					  @"Ä", @"ä", @"Zebra", @"ac/dc", @"AC/DC", @"Straße", @"strabe"];
	for (NSString *lhs in keys) {
		for (NSString *rhs in keys) {
			XCTAssertEqual([MADReportFormatter compareValue: lhs
												  withValue: rhs
												forDataType: MADDataTypeString],
						   [lhs mad_orderedCompare: rhs],
						   @"the formatter and -mad_orderedCompare: agree on '%@' vs '%@'", lhs, rhs);
		}
	}
}

#pragma mark - Publication

- (void)testSuccessfulRefreshPublishesOneCompleteResult {
	MADHeadlessDocument *document = MADReportExporterNewPublicationDocument();
	XCTAssertNotNil(document, @"the London fixture could not be copied and opened");
	NSError *error = nil;
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);

	MADDataResult *result = document.currentResult;
	XCTAssertNotNil(result);
	XCTAssertGreaterThan(result.identifier.length, (NSUInteger)0);
	XCTAssertNotNil(result.rowDatabaseURL);
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath: result.rowDatabaseURL.path]);
	XCTAssertEqualObjects(result.columnMapURL.path, document.urlDataTableCache.path);
	XCTAssertEqual(result.numberOfRows, document.numberOfResults);
	XCTAssertEqual(result.numberOfRows, (NSUInteger)76);
	XCTAssertEqualObjects(result.columnKeys, document.mainQuery.fieldKeys,
						  @"the published columns are the active-field projection");
	for (NSString *key in result.columnKeys) {
		XCTAssertNotNil(result.columns[key], @"the column map has %@", key);
		XCTAssertEqualObjects(result.columns[key].identifier, key);
	}

	// The stable column map reopens as the same result through the normal cache path.
	MADDataTableFast *reopened = [[MADDataTableFast alloc] initWithId: document.filename.hash];
	reopened.cacheDelegate = document;
	XCTAssertTrue([reopened loadFromCacheWithUrl: document.urlDataTableCache error: &error], @"%@", error);
	XCTAssertEqual(reopened.numberOfRows, result.numberOfRows);
	XCTAssertEqual(reopened.columnKeys.count, result.columnKeys.count);
}

- (void)testZeroRowRefreshPublishesTheProjectedColumns {
	MADHeadlessDocument *document = MADReportExporterNewPublicationDocument();
	XCTAssertNotNil(document);
	RptqQueryPredicate *predicate = MADReportExporterAddImpossiblePredicate(document);
	XCTAssertNotNil(predicate, @"the fixture has an integer query field to constrain");

	NSError *error = nil;
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
	MADDataResult *result = document.currentResult;
	XCTAssertNotNil(result);
	XCTAssertEqual(result.numberOfRows, (NSUInteger)0);
	XCTAssertGreaterThan(result.columnKeys.count, (NSUInteger)0);
	XCTAssertEqualObjects(result.columnKeys, document.mainQuery.fieldKeys);
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath: result.rowDatabaseURL.path]);
}


- (void)testExportEligibilityRefusesCleanFirstUseAndExportsZeroAndPopulatedResults {
	MADHeadlessDocument *document = MADReportExporterNewPublicationDocument();
	XCTAssertNotNil(document, @"the London fixture could not be copied and opened");
	if (document == nil) return;
	XCTAssertNil(document.currentResult, @"a never-executed report has no result");
	XCTAssertEqual(document.dataTable.numberOfColumns, (NSUInteger)0, @"no result schema yet");
	XCTAssertFalse([MADReportExportSource documentHasEligibleResult: document query: nil]);
	NSError *sourceError = nil;
	MADReportExportSource *shaped = [MADReportExportSource sourceWithDocument: document error: &sourceError];
	XCTAssertNotNil(shaped, @"%s", sourceError.description.UTF8String);
	XCTAssertEqual(shaped.numberOfRows, (NSUInteger)0);
	XCTAssertGreaterThan(shaped.columnKeys.count, (NSUInteger)0);
	XCTAssertFalse([MADReportExportSource validateExportEligibilityForDocument: document query: nil error: &sourceError]);
	XCTAssertEqualObjects(sourceError.domain, @"MADReportExport");
	XCTAssertEqual(sourceError.code, MADReportExportErrorNoEligibleResult);
	XCTAssertEqualObjects(sourceError.userInfo[MADReportExportReasonErrorKey], MADReportExportReasonNotRefreshed);

	NSArray<NSString *> *formats = @[ @"csv", @"tsv", @"text", @"json", @"json-report", @"html", @"html-flow", @"pdf" ];
	NSString *directory = MADTestTextTemporaryDirectory();
	NSData *sentinel = [@"existing destination bytes\n" dataUsingEncoding: NSUTF8StringEncoding];
	for (NSString *format in formats) {
		Class<MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: format];
		XCTAssertNotNil(exporterClass, @"%@ is registered", format);
		XCTAssertTrue([exporterClass isAvailable], @"%@ is available", format);
		NSURL *destination = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent:
			[NSString stringWithFormat: @"never-%@.out", format]]];
		[sentinel writeToURL: destination options: NSDataWritingAtomic error: NULL];
		NSError *error = nil;
		id<MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
		BOOL exported = [exporter exportDocument: document toURL: destination
										 options: MADReportExportOptionsNone error: &error];
		XCTAssertFalse(exported, @"%@ refuses a never-executed report", format);
		XCTAssertEqualObjects(error.domain, @"MADReportExport", @"%@", format);
		XCTAssertEqual(error.code, MADReportExportErrorNoEligibleResult, @"%@", format);
		XCTAssertEqualObjects(error.userInfo[MADReportExportReasonErrorKey], MADReportExportReasonNotRefreshed, @"%@", format);
		XCTAssertNotEqual([error.localizedDescription rangeOfString: @"Refresh the report"
														   options: NSCaseInsensitiveSearch].location, NSNotFound, @"%@", format);
		XCTAssertEqualObjects([NSData dataWithContentsOfURL: destination], sentinel, @"%@", format);
		for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath: directory error: NULL]) {
			XCTAssertFalse([name hasPrefix: @".mad-export-"] || [name hasPrefix: @".mad-pdf-"],
						   @"%@ refusal leaves no staging file: %@", format, name);
		}
	}
	for (NSString *format in @[ @"json", @"json-report" ]) {
		Class<MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: format];
		NSURL *destination = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent:
			[NSString stringWithFormat: @"never-exact-%@.out", format]]];
		[sentinel writeToURL: destination options: NSDataWritingAtomic error: NULL];
		NSError *error = nil;
		id<MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
		XCTAssertFalse([exporter exportDocument: document toURL: destination
										 options: MADReportExportOptionsExactValues error: &error],
					   @"%@ exact refuses a never-executed report", format);
		XCTAssertEqual(error.code, MADReportExportErrorNoEligibleResult, @"%@", format);
		XCTAssertEqualObjects([NSData dataWithContentsOfURL: destination], sentinel, @"%@", format);
	}

	RptqQueryPredicate *predicate = MADReportExporterAddImpossiblePredicate(document);
	XCTAssertNotNil(predicate);
	NSError *refreshError = nil;
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &refreshError), @"%@", refreshError);
	XCTAssertNotNil(document.currentResult);
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)0);
	XCTAssertTrue([MADReportExportSource documentHasEligibleResult: document query: nil]);
	for (NSString *format in formats) {
		Class<MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: format];
		NSURL *destination = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent:
			[NSString stringWithFormat: @"zero-%@.out", format]]];
		NSError *error = nil;
		id<MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
		BOOL exported = [exporter exportDocument: document toURL: destination
										 options: MADReportExportOptionsNone error: &error];
		XCTAssertTrue(exported, @"%@ exports a zero-row result: %@", format, error);
		NSData *data = [NSData dataWithContentsOfURL: destination];
		XCTAssertGreaterThan(data.length, (NSUInteger)0, @"%@", format);
		XCTAssertNotEqualObjects(data, sentinel, @"%@", format);
	}
	for (NSString *format in @[ @"json", @"json-report" ]) {
		Class<MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: format];
		NSURL *destination = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent:
			[NSString stringWithFormat: @"zero-exact-%@.out", format]]];
		NSError *error = nil;
		id<MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
		BOOL exported = [exporter exportDocument: document toURL: destination
										 options: MADReportExportOptionsExactValues error: &error];
		NSDictionary *object = exported ? [NSJSONSerialization JSONObjectWithData:
			[NSData dataWithContentsOfURL: destination] options: 0 error: NULL] : nil;
		XCTAssertTrue(exported, @"%@ exact zero-row export: %@", format, error);
		XCTAssertEqualObjects(object[@"format"], @"mad.report/2", @"%@", format);
		XCTAssertEqual([object[@"rows"] count], (NSUInteger)0, @"%@", format);
		XCTAssertGreaterThan([object[@"columns"] count], (NSUInteger)0, @"%@", format);
	}
	NSString *zeroCSV = [[NSString alloc] initWithData: [NSData dataWithContentsOfFile:
		[directory stringByAppendingPathComponent: @"zero-csv.out"]] encoding: NSUTF8StringEncoding];
	XCTAssertTrue([zeroCSV rangeOfString: @"\"Customer0\""].location != NSNotFound, @"zero-row CSV header");
	XCTAssertEqual([[zeroCSV componentsSeparatedByString: @"\r\n"] count], (NSUInteger)2, @"zero-row CSV rows");
	NSString *zeroText = [[NSString alloc] initWithData: [NSData dataWithContentsOfFile:
		[directory stringByAppendingPathComponent: @"zero-text.out"]] encoding: NSUTF8StringEncoding];
	XCTAssertTrue([zeroText rangeOfString: @"0 rows"].location != NSNotFound, @"zero-row text table");
	NSDictionary *zeroJSON = [NSJSONSerialization JSONObjectWithData:
		[NSData dataWithContentsOfURL: [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"zero-json.out"]]]
		options: 0 error: NULL];
	XCTAssertEqualObjects(zeroJSON[@"query"][@"rowCount"], @0);
	XCTAssertEqual([zeroJSON[@"rows"] count], (NSUInteger)0);
	XCTAssertGreaterThan([zeroJSON[@"columns"] count], (NSUInteger)0);
	NSDictionary *zeroReport = [NSJSONSerialization JSONObjectWithData:
		[NSData dataWithContentsOfURL: [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"zero-json-report.out"]]]
		options: 0 error: NULL];
	XCTAssertEqual([zeroReport[@"rows"] count], (NSUInteger)0);
	XCTAssertGreaterThan([zeroReport[@"report"][@"pages"] count], (NSUInteger)0);
	NSString *zeroHTML = [[NSString alloc] initWithData: [NSData dataWithContentsOfFile:
		[directory stringByAppendingPathComponent: @"zero-html.out"]] encoding: NSUTF8StringEncoding];
	XCTAssertTrue([zeroHTML hasPrefix: @"<!doctype html>"], @"zero-row HTML");
	XCTAssertNotEqual([zeroHTML rangeOfString: @"<div class=\"page\""].location, NSNotFound);
	NSData *zeroPDF = [NSData dataWithContentsOfFile: [directory stringByAppendingPathComponent: @"zero-pdf.out"]];
	XCTAssertTrue(zeroPDF.length > 8 && [[[NSString alloc] initWithData: [zeroPDF subdataWithRange: NSMakeRange(0, 5)]
																 encoding: NSISOLatin1StringEncoding] isEqualToString: @"%PDF-"],
				  @"zero-row PDF");

	MADReportExporterRemovePredicate(document, predicate);
	refreshError = nil;
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &refreshError), @"%@", refreshError);
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)76);
	NSURL *populatedJSONURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"populated-json.out"]];
	NSError *error = nil;
	XCTAssertTrue([[[MADReportExporterJSON alloc] init] exportDocument: document toURL: populatedJSONURL
															  options: MADReportExportOptionsNone error: &error], @"%@", error);
	NSDictionary *populatedJSON = [NSJSONSerialization JSONObjectWithData: [NSData dataWithContentsOfURL: populatedJSONURL]
																  options: 0 error: NULL];
	XCTAssertEqualObjects(populatedJSON[@"query"][@"rowCount"], @76);
	XCTAssertEqual([populatedJSON[@"rows"] count], (NSUInteger)76);
	NSURL *populatedReportURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"populated-json-report.out"]];
	XCTAssertTrue([[[MADReportExporterJSONReport alloc] init] exportDocument: document toURL: populatedReportURL
																	options: MADReportExportOptionsNone error: &error], @"%@", error);
	NSDictionary *populatedReport = [NSJSONSerialization JSONObjectWithData: [NSData dataWithContentsOfURL: populatedReportURL]
																	 options: 0 error: NULL];
	XCTAssertEqual([populatedReport[@"report"][@"pages"] count], (NSUInteger)5);
	NSURL *populatedHTMLURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"populated-html.out"]];
	XCTAssertTrue([[[MADReportExporterHTML alloc] init] exportDocument: document toURL: populatedHTMLURL
															   options: MADReportExportOptionsNone error: &error], @"%@", error);
	NSString *populatedHTML = [[NSString alloc] initWithData: [NSData dataWithContentsOfURL: populatedHTMLURL]
													encoding: NSUTF8StringEncoding];
	XCTAssertNotEqual([populatedHTML rangeOfString: @"data-kind=\"LabelDynamic\""].location, NSNotFound);
	NSURL *populatedPDFURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"populated-pdf.out"]];
	XCTAssertTrue([[[MADReportExporterPDF alloc] init] exportDocument: document toURL: populatedPDFURL
															  options: MADReportExportOptionsNone error: &error], @"%@", error);
	NSData *populatedPDF = [NSData dataWithContentsOfURL: populatedPDFURL];
	XCTAssertTrue(populatedPDF.length > 8 && [[[NSString alloc] initWithData: [populatedPDF subdataWithRange: NSMakeRange(0, 5)]
																		encoding: NSISOLatin1StringEncoding] isEqualToString: @"%PDF-"],
				  @"populated PDF");
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

- (void)testFailedPublicationLeavesTheLastResultUsable {
	MADFailingPublicationDocument *document = MADReportExporterNewPublicationDocument();
	XCTAssertNotNil(document);
	NSError *error = nil;
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);

	MADDataResult *a = document.currentResult;
	XCTAssertNotNil(a);
	NSUInteger aRows = a.numberOfRows;
	NSArray<NSString *> *aKeys = a.columnKeys;
	NSString *aIdentifier = a.identifier;
	NSString *aRowPath = a.rowDatabaseURL.path;
	XCTAssertEqual(aRows, (NSUInteger)76);

	// A consumer that pinned A before the failed refresh.
	MADReportExportSource *pinned = [MADReportExportSource sourceWithDocument: document error: &error];
	XCTAssertNotNil(pinned);
	XCTAssertEqual(pinned.numberOfRows, aRows);
	XCTAssertEqualObjects(pinned.columnKeys, aKeys);

	// B is a different result: same projection, zero rows.  Its rows are written,
	// then the publication commit is forced to fail.
	RptqQueryPredicate *predicate = MADReportExporterAddImpossiblePredicate(document);
	XCTAssertNotNil(predicate);
	document.failPublication = YES;
	error = nil;
	XCTAssertFalse(MADReportExporterRefreshDocument(document, &error),
				   @"the forced publication must fail the refresh");
	XCTAssertNotNil(error);
	document.failPublication = NO;
	MADReportExporterRemovePredicate(document, predicate);

	// A is still the published generation, with its rows and column map intact.
	MADDataResult *current = document.currentResult;
	XCTAssertNotNil(current);
	XCTAssertEqualObjects(current.identifier, aIdentifier);
	XCTAssertEqualObjects(current.columnKeys, aKeys);
	XCTAssertEqual(current.numberOfRows, aRows);
	XCTAssertEqualObjects(current.rowDatabaseURL.path, aRowPath);
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath: aRowPath]);

	// The pinned consumer and a fresh one both read A through the export source.
	MADReportExportSource *fresh = [MADReportExportSource sourceWithDocument: document error: &error];
	XCTAssertNotNil(fresh);
	for (MADReportExportSource *source in @[pinned, fresh]) {
		XCTAssertEqual(source.numberOfRows, aRows);
		XCTAssertEqualObjects(source.columnKeys, aKeys);
		NSDictionary *firstRow = source.rowEnumerator.nextObject;
		XCTAssertNotNil(firstRow);
		for (NSString *key in aKeys) {
			XCTAssertNotNil(firstRow[key], @"the row still has %@", key);
		}
	}
}

- (void)testRenderOperationPinsOneGeneration {
	MADHeadlessDocument *document = MADReportExporterNewPublicationDocument();
	XCTAssertNotNil(document, @"the London fixture could not be copied and opened");
	if (document == nil) return;

	NSError *error = nil;
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)76);

	// Render A: the formatter pins the render data source to A.
	[MADReportPageBuilder prepareDocumentForRender: document];
	XCTAssertGreaterThan(document.reportFormatter.numberOfPages, (NSUInteger)0);
	NSDictionary *firstA = [document dataForRowReportFirst];
	XCTAssertNotNil(firstA, @"A's first detail row is readable");

	// Publish a visibly different B: zero rows, same projection.
	RptqQueryPredicate *predicate = MADReportExporterAddImpossiblePredicate(document);
	XCTAssertNotNil(predicate);
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
	XCTAssertEqual(document.numberOfResults, (NSUInteger)0);
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)0);

	// The in-flight render operation is still pinned to A.
	NSDictionary *stillFirstA = [document dataForRowReportFirst];
	XCTAssertNotNil(stillFirstA, @"the pinned render still reads A's first row");
	XCTAssertEqualObjects(stillFirstA, firstA, @"the pinned render reads the same A row");

	// A new render pins B and re-paginates.
	[MADReportPageBuilder prepareDocumentForRender: document];
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)0);
	XCTAssertNil([document dataForRowReportFirst], @"B has no detail row to read");

	MADReportExporterRemovePredicate(document, predicate);
}

- (void)testFailedFirstRefreshThenRetryPublishes {
	MADFailingPublicationDocument *document = MADReportExporterNewPublicationDocument();
	XCTAssertNotNil(document);
	document.failPublication = YES;
	NSError *error = nil;
	XCTAssertFalse(MADReportExporterRefreshDocument(document, &error));
	XCTAssertNotNil(error);
	XCTAssertNil(document.currentResult);
	XCTAssertEqual(document.numberOfResults, (NSUInteger)0);

	document.failPublication = NO;
	error = nil;
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
	XCTAssertNotNil(document.currentResult);
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)76);
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath: document.currentResult.rowDatabaseURL.path]);
}

#pragma mark - Composition

/// Deletes one file by path.  Windows' compat `unistd.h` maps `close` to `_close`,
/// so the test declares only the delete call and never includes that header.
static int MADCompositionDeleteFile(NSString *path) {
#if defined(_WIN32)
	extern int _unlink(const char *);
	return _unlink(path.UTF8String);
#else
	extern int unlink(const char *);
	return unlink(path.UTF8String);
#endif
}

typedef BOOL (*MADCompositionComposeIMP)(id, SEL, id, id, id, id, id, id);
static MADCompositionComposeIMP MADCompositionOriginalComposeIMP = NULL;
static char MADCompositionHookSourceA[4096];
static char MADCompositionHookSourceB[4096];
static BOOL MADCompositionHookFired = NO;

static int MADCompositionUnlinkPath(const char *path) {
#if defined(_WIN32)
	extern int _unlink(const char *);
	return _unlink(path);
#else
	extern int unlink(const char *);
	return unlink(path);
#endif
}

static BOOL MADCompositionHookedRefreshComposingNode(id self, SEL _cmd,
													 id plan, id results, id plans,
													 id document, id intoTable, id cacheDirectory) {
	if (!MADCompositionHookFired) {
		MADCompositionHookFired = YES;
		if (MADCompositionHookSourceA[0] != '\0') MADCompositionUnlinkPath(MADCompositionHookSourceA);
		if (MADCompositionHookSourceB[0] != '\0') MADCompositionUnlinkPath(MADCompositionHookSourceB);
	}
	return MADCompositionOriginalComposeIMP(self, _cmd, plan, results, plans, document, intoTable, cacheDirectory);
}

static BOOL MADCompositionInstallSourceDeleteHook(NSURL *sourceA, NSURL *sourceB) {
	const char *pathA = sourceA.path.UTF8String ?: "";
	const char *pathB = sourceB.path.UTF8String ?: "";
	strncpy(MADCompositionHookSourceA, pathA, sizeof(MADCompositionHookSourceA) - 1);
	MADCompositionHookSourceA[sizeof(MADCompositionHookSourceA) - 1] = '\0';
	strncpy(MADCompositionHookSourceB, pathB, sizeof(MADCompositionHookSourceB) - 1);
	MADCompositionHookSourceB[sizeof(MADCompositionHookSourceB) - 1] = '\0';
	MADCompositionHookFired = NO;
	Class cls = NSClassFromString(@"MADOperationRefreshComposed");
	SEL sel = NSSelectorFromString(@"refreshComposingNode:resultsByIdentifier:plansByIdentifier:document:intoTable:cacheDirectory:");
	Method method = (cls != Nil) ? class_getInstanceMethod(cls, sel) : NULL;
	if (method == NULL) return NO;
	MADCompositionOriginalComposeIMP = (MADCompositionComposeIMP)method_setImplementation(method, (IMP)MADCompositionHookedRefreshComposingNode);
	return MADCompositionOriginalComposeIMP != NULL;
}

static void MADCompositionRemoveSourceDeleteHook(void) {
	Class cls = NSClassFromString(@"MADOperationRefreshComposed");
	SEL sel = NSSelectorFromString(@"refreshComposingNode:resultsByIdentifier:plansByIdentifier:document:intoTable:cacheDirectory:");
	Method method = (cls != Nil) ? class_getInstanceMethod(cls, sel) : NULL;
	if (method != NULL && MADCompositionOriginalComposeIMP != NULL) {
		method_setImplementation(method, (IMP)MADCompositionOriginalComposeIMP);
	}
	MADCompositionOriginalComposeIMP = NULL;
	MADCompositionHookSourceA[0] = '\0';
	MADCompositionHookSourceB[0] = '\0';
}

static NSArray<NSString *> *MADCompositionCacheEntries(MADHeadlessDocument *document) {
	NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath: document.cachedFilesDirectory.path
																				   error: NULL];
	return names ?: @[];
}

static BOOL MADCompositionHasComposerScratch(MADHeadlessDocument *document) {
	for (NSString *name in MADCompositionCacheEntries(document)) {
		if ([name rangeOfString: @"-composer.maddb"].location != NSNotFound) return YES;
	}
	return NO;
}

static BOOL MADCompositionCreateSource(NSURL *url, NSArray<NSString *> *statements) {
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl: url];
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	database.databaseConnection = connection;
	[database openDatabase];
	NSError *error = nil;
	BOOL success = YES;
	for (NSString *statement in statements) {
		if (![database executeSQL: statement
						fieldKeys: @[]
					 onConnection: nil
				  intoResultTable: nil
				   transactionSet: NO
				   returnsResults: NO
				   binaryBindings: nil
						withError: &error]) {
			success = NO;
			break;
		}
	}
	// Close explicitly so the setup never leaves the source file open for the test.
	[database closeConnection: nil];
	return success;
}

static BOOL MADCompositionAddQuery(MADHeadlessDocument *document,
								   NSString *tableName,
								   NSArray<NSString *> *activeFields) {
	RptqStoreContext *context = document.storeContext;
	RptqDocument *rptqDocument = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	RptqDatabase *database = rptqDocument.hasDatabaseSchemas.anyObject;
	RptqDatabaseSchemaTable *schemaTable = nil;
	for (RptqDatabaseSchemaTable *candidate in database.hasTables) {
		if ([candidate.name isEqualToString: tableName]) { schemaTable = candidate; break; }
	}
	if (schemaTable == nil) return NO;

	RptqQueryTable *queryTable = [RptqQueryTable newQueryTableForSchemaTable: schemaTable
																	database: database
													 forManagedObjectContext: context];
	NSMutableSet *queryFields = [NSMutableSet set];
	for (RptqDatabaseSchemaField *schemaField in schemaTable.hasFields) {
		if (![activeFields containsObject: schemaField.name]) continue;
		RptqQueryField *queryField = [RptqQueryField newQueryField: context];
		queryField.inQueryTable = queryTable;
		queryField.databaseSchemaField = schemaField;
		[queryFields addObject: queryField];
		RptqDocumentElementLabelDataField *label =
			(RptqDocumentElementLabelDataField *)[context insertObjectForEntity:
				NSStringFromClass([RptqDocumentElementLabelDataField class]) identifier: 0];
		label.referencesQueryField = queryField;
	}
	queryTable.hasQueryFields = queryFields;
	NSError *error = nil;
	return [context save: &error];
}

static MADHeadlessDocument *MADCompositionDocumentOfClass(Class documentClass,
														  NSString *name,
														  NSURL *sourceURL,
														  NSString *tableName,
														  NSArray<NSString *> *activeFields,
														  NSString **outError) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *documentURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: name]];

	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl: sourceURL];
	NSError *error = nil;
	MADHeadlessDocument *document = (MADHeadlessDocument *)[(id)documentClass createDocumentAtURL: documentURL
													  withDatabaseConnection: connection
																 credentials: nil
																	   error: &error];
	if (document == nil) { if (outError) *outError = error.description; return nil; }
	if (!MADCompositionAddQuery(document, tableName, activeFields)) { if (outError) *outError = @"no query"; return nil; }
	if (!MADReportExporterRefreshDocument(document, &error)) { if (outError) *outError = error.description; return nil; }
	return document;
}

static MADHeadlessDocument *MADCompositionDocument(NSString *name,
												   NSURL *sourceURL,
												   NSString *tableName,
												   NSArray<NSString *> *activeFields,
												   NSString **outError) {
	return MADCompositionDocumentOfClass([MADHeadlessDocument class], name, sourceURL, tableName, activeFields, outError);
}

static NSString *MADCompositionLogicalKey(MADDataResult *result, NSString *fieldName) {
	for (NSString *key in result.columnKeys) {
		if ([key rangeOfString: fieldName].location != NSNotFound) {
			return key;
		}
	}
	return nil;
}

static RptqQueryField *MADRenderTestFieldNamed(RptqQuery *query, NSString *schemaName) {
	for (RptqQueryTable *table in query.hasQueryTables) {
		for (RptqQueryField *field in table.hasQueryFields) {
			if ([field.databaseSchemaField.name isEqualToString:schemaName]) return field;
		}
	}
	return nil;
}


#pragma mark - Layout-backed page aggregate integration fixture

static MADHeadlessDocument *MADLayoutAggregateFixtureCreate(NSString *directory,
															NSURL **outSourceURL,
															NSURL **outDocumentURL,
															NSString **outError) {
	NSFileManager *manager = [NSFileManager defaultManager];
	if (![manager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:NULL error:NULL]) {
		if (outError) *outError = @"directory";
		return nil;
	}
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"layout-aggregate.sqlite"]];
	if (!MADCompositionCreateSource(sourceURL, @[
		@"CREATE TABLE items (id INTEGER, seq INTEGER, amount INTEGER);",
		@"INSERT INTO items VALUES (1, 10, 100);",
		@"INSERT INTO items VALUES (2, 20, 200);",
	])) {
		if (outError) *outError = @"source";
		return nil;
	}
	NSURL *documentURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"LayoutAggregate.mad"]];
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:sourceURL];
	NSError *error = nil;
	MADHeadlessDocument *document = (MADHeadlessDocument *)[MADHeadlessDocument createDocumentAtURL:documentURL
																		  withDatabaseConnection:connection
																					   credentials:nil
																							 error:&error];
	if (document == nil) {
		if (outError) *outError = error.description ?: @"document";
		return nil;
	}
	if (!MADCompositionAddQuery(document, @"items", @[@"id", @"seq", @"amount"])) {
		if (outError) *outError = @"query";
		return nil;
	}
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *seqField = MADRenderTestFieldNamed(query, @"seq");
	RptqQueryField *idField = MADRenderTestFieldNamed(query, @"id");
	if (query == nil || seqField == nil || idField == nil || model.hasDetailSection == nil) {
		if (outError) *outError = @"model";
		return nil;
	}
	// Query groups define the report's result ordering (sortDescriptorsForDatabase:).
	// One group on seq gives deterministic ascending/descending row order without
	// adding any visual group bands.
	RptqQueryGroup *group = [RptqQueryGroup newQueryGroupQueryWithSortOrder:MADSortOrderAccending
													 andManagedObjectContext:context];
	group.hasField = seqField;
	group.inQuery = query;
	[query addHasQueryGroupsObject:group];
	RptqDocumentElementLabelDataField *detailLabel =
		(RptqDocumentElementLabelDataField *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementLabelDataField class]) identifier:0];
	detailLabel.type = MADPrintPageElementTypeLabelDynamic;
	detailLabel.referencesQueryField = seqField;
	// Two detail rows fit on a page; three do not, so pagination membership is
	// deterministic and changes when rows move across the page boundary.
	MADLayoutCacheAddElement(context, model.hasDetailSection, detailLabel, 8, 2, 160, 300);
	if (![context save:&error]) {
		if (outError) *outError = error.description ?: @"save";
		return nil;
	}
	[document invalidateQueryAndModelCaches];
	error = nil;
	if (!MADReportExporterRefreshDocument(document, &error)) {
		if (outError) *outError = error.description ?: @"refresh";
		return nil;
	}
	[document prepareForQuery];
	[document format];
	if (document.reportFormatter.renderError != nil) {
		if (outError) *outError = document.reportFormatter.renderError.description ?: @"format";
		return nil;
	}
	if (outSourceURL) *outSourceURL = sourceURL;
	if (outDocumentURL) *outDocumentURL = documentURL;
	return document;
}

static BOOL MADLayoutAggregateSetSortAscending(MADHeadlessDocument *document, BOOL ascending, NSString **outError) {
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqQueryGroup *group = model.mainQuery.sortedQueryGroups.firstObject;
	if (group == nil) {
		if (outError) *outError = @"missing sort group";
		return NO;
	}
	group.sort = ascending ? MADSortOrderAccending : MADSortOrderDecending;
	NSError *error = nil;
	if (![context save:&error]) {
		if (outError) *outError = error.description ?: @"save sort";
		return NO;
	}
	return YES;
}

static BOOL MADLayoutAggregateRefreshAndFormat(MADHeadlessDocument *document, NSString **outError) {
	[document invalidateQueryAndModelCaches];
	NSError *error = nil;
	if (!MADReportExporterRefreshDocument(document, &error)) {
		if (outError) *outError = error.description ?: @"refresh";
		return NO;
	}
	[document prepareForQuery];
	[document format];
	if (document.reportFormatter.renderError != nil) {
		if (outError) *outError = document.reportFormatter.renderError.description ?: @"format";
		return NO;
	}
	return YES;
}

static id MADLayoutAggregateJSONValue(id value) {
	if (value == nil) return [NSNull null];
	if ([value isKindOfClass:[NSNumber class]] || [value isKindOfClass:[NSString class]]) return value;
	return [value description] ?: [NSNull null];
}

static NSDictionary *MADLayoutAggregateState(MADHeadlessDocument *document, NSError **outError) {
	MADReportFormatter *formatter = document.reportFormatter;
	if (formatter.renderError != nil) {
		if (outError) *outError = formatter.renderError;
		return nil;
	}
	MADDataResult *result = document.currentResult;
	if (result == nil) {
		if (outError) *outError = [NSError errorWithDomain:@"MADLayoutAggregateIntegration" code:1
												  userInfo:@{ NSLocalizedDescriptionKey: @"No current result" }];
		return nil;
	}
	NSString *amountKey = MADCompositionLogicalKey(result, @"amount");
	NSString *seqKey = MADCompositionLogicalKey(result, @"seq");
	if (amountKey == nil || seqKey == nil) {
		if (outError) *outError = [NSError errorWithDomain:@"MADLayoutAggregateIntegration" code:2
												  userInfo:@{ NSLocalizedDescriptionKey: @"Missing field key" }];
		return nil;
	}
	NSUInteger pageCount = formatter.numberOfPages;
	NSMutableArray *pages = [NSMutableArray arrayWithCapacity:pageCount];
	for (NSUInteger pageIndex = 0; pageIndex < pageCount; pageIndex++) {
		NSError *layoutError = nil;
		NSArray<NSNumber *> *rowIDs = [formatter validatedRowIDsForPage:pageIndex error:&layoutError];
		if (rowIDs == nil || layoutError != nil) {
			if (outError) *outError = layoutError ?: [NSError errorWithDomain:@"MADLayoutAggregateIntegration" code:3
																	 userInfo:@{ NSLocalizedDescriptionKey: @"No validated row IDs" }];
			return nil;
		}
		NSMutableArray *seqs = [NSMutableArray arrayWithCapacity:rowIDs.count];
		NSMutableArray *amounts = [NSMutableArray arrayWithCapacity:rowIDs.count];
		for (NSNumber *rowID in rowIDs) {
			NSError *rowError = nil;
			NSDictionary *row = [document dataForRow:rowID.unsignedIntegerValue error:&rowError];
			if (row == nil || rowError != nil) {
				if (outError) *outError = rowError ?: [NSError errorWithDomain:@"MADLayoutAggregateIntegration" code:4
																	 userInfo:@{ NSLocalizedDescriptionKey: @"No row" }];
				return nil;
			}
			[seqs addObject:MADLayoutAggregateJSONValue(row[seqKey])];
			[amounts addObject:MADLayoutAggregateJSONValue(row[amountKey])];
		}
		NSError *aggregateError = nil;
		id sum = [document dataForRows:rowIDs column:amountKey groups:@[]
							 function:MTAggregateFunctionTypeSum
							  groupBy:MTAggregateGroupByTypePage error:&aggregateError];
		if (aggregateError != nil) {
			if (outError) *outError = aggregateError;
			return nil;
		}
		aggregateError = nil;
		id first = [document firstLastAggregateValueForField:amountKey
													function:MTAggregateFunctionTypeFirst
													   scope:MTAggregateGroupByTypePage
												   groupKeys:@[]
												 groupNumber:0
												   pageIndex:pageIndex
													   error:&aggregateError];
		if (aggregateError != nil) {
			if (outError) *outError = aggregateError;
			return nil;
		}
		aggregateError = nil;
		id last = [document firstLastAggregateValueForField:amountKey
												   function:MTAggregateFunctionTypeLast
													  scope:MTAggregateGroupByTypePage
												  groupKeys:@[]
												groupNumber:0
												  pageIndex:pageIndex
													  error:&aggregateError];
		if (aggregateError != nil) {
			if (outError) *outError = aggregateError;
			return nil;
		}
		[pages addObject:@{
			@"seq": seqs,
			@"amount": amounts,
			@"sum": MADLayoutAggregateJSONValue(sum),
			@"first": MADLayoutAggregateJSONValue(first),
			@"last": MADLayoutAggregateJSONValue(last),
		}];
	}
	return @{ @"pageCount": @(pageCount), @"pages": pages };
}

/// Independent arithmetic over the fixture's expected rows: no MAD grouping,
/// pagination or aggregate implementation participates in deriving expectations.
static NSDictionary *MADLayoutAggregateExpected(NSArray<NSArray<NSNumber *> *> *pageSeqs,
											   NSArray<NSArray<NSNumber *> *> *pageAmounts) {
	NSMutableArray *pages = [NSMutableArray array];
	for (NSUInteger index = 0; index < pageSeqs.count; index++) {
		NSArray<NSNumber *> *amounts = pageAmounts[index];
		long long sum = 0;
		for (NSNumber *amount in amounts) sum += amount.longLongValue;
		[pages addObject:@{
			@"seq": pageSeqs[index],
			@"amount": amounts,
			@"sum": amounts.count > 0 ? @(sum) : [NSNull null],
			@"first": amounts.firstObject ?: [NSNull null],
			@"last": amounts.lastObject ?: [NSNull null],
		}];
	}
	return @{ @"pageCount": @(pageSeqs.count), @"pages": pages };
}

static NSDictionary<NSString *, NSData *> *MADLayoutAggregateVersionedFilesInDirectory(NSString *directory) {
	NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:directory error:NULL] ?: @[];
	NSMutableDictionary<NSString *, NSData *> *result = [NSMutableDictionary dictionary];
	for (NSString *name in names) {
		if ([name rangeOfString:@"_v2_"].location == NSNotFound) continue;
		if (![name hasPrefix:@"madlayout"] && [name rangeOfString:@".madac"].location == NSNotFound) continue;
		NSData *data = [NSData dataWithContentsOfFile:[directory stringByAppendingPathComponent:name]];
		if (data != nil) result[name] = data;
	}
	return result;
}

#if TARGET_OS_OSX
static NSString *MADLayoutAggregateXCTestPath(NSString **outError) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSMutableArray<NSString *> *candidates = [NSMutableArray array];
	NSString *developerDir = NSProcessInfo.processInfo.environment[@"DEVELOPER_DIR"];
	if (developerDir.length > 0) {
		[candidates addObject:[developerDir stringByAppendingPathComponent:@"usr/bin/xctest"]];
	}
	@try {
		NSTask *task = [[NSTask alloc] init];
		task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/xcode-select"];
		task.arguments = @[@"-p"];
		NSPipe *pipe = [NSPipe pipe];
		task.standardOutput = pipe;
		task.standardError = [NSPipe pipe];
		[task launch];
		[task waitUntilExit];
		if (task.terminationStatus == 0) {
			NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
			NSString *path = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
			path = [path stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
			if (path.length > 0) [candidates addObject:[path stringByAppendingPathComponent:@"usr/bin/xctest"]];
		}
	} @catch (NSException *exception) { (void)exception; }
	[candidates addObject:@"/Applications/Xcode.app/Contents/Developer/usr/bin/xctest"];
	for (NSString *candidate in candidates) {
		if ([manager isExecutableFileAtPath:candidate]) return candidate;
	}
	if (outError) *outError = @"xctest executable unavailable";
	return nil;
}

static BOOL MADLayoutAggregateRunFreshProcess(NSURL *documentURL,
											  NSString *logDirectory,
											  NSDictionary *expected,
											  NSString **outError) {
	NSString *xctestPath = MADLayoutAggregateXCTestPath(outError);
	if (xctestPath == nil) return NO;
	NSString *bundlePath = [NSBundle bundleForClass:[MADReportExporterTests class]].bundlePath;
	NSString *productsDirectory = [bundlePath stringByDeletingLastPathComponent];
	NSString *token = [NSUUID.UUID.UUIDString copy];
	NSString *outputPath = [logDirectory stringByAppendingPathComponent:[NSString stringWithFormat:@"offline-child-%@.json", token]];
	NSString *logPath = [logDirectory stringByAppendingPathComponent:[NSString stringWithFormat:@"offline-child-%@.log", token]];
	[[NSFileManager defaultManager] createFileAtPath:logPath contents:nil attributes:nil];
	NSFileHandle *logHandle = [NSFileHandle fileHandleForWritingAtPath:logPath];
	NSMutableDictionary<NSString *, NSString *> *environment = [NSMutableDictionary dictionaryWithDictionary:NSProcessInfo.processInfo.environment];
	NSString *frameworkPath = environment[@"DYLD_FRAMEWORK_PATH"];
	environment[@"DYLD_FRAMEWORK_PATH"] = frameworkPath.length > 0
		? [productsDirectory stringByAppendingFormat:@":%@", frameworkPath] : productsDirectory;
	NSString *libraryPath = environment[@"DYLD_LIBRARY_PATH"];
	environment[@"DYLD_LIBRARY_PATH"] = libraryPath.length > 0
		? [productsDirectory stringByAppendingFormat:@":%@", libraryPath] : productsDirectory;
	for (NSString *key in @[@"XCTestConfigurationFilePath", @"XCTestBundlePath", @"XCTestSessionIdentifier",
							@"XCTestProcessIdentifier", @"XCTestManagerVariant", @"XCTestManagerTestBundlePath",
							@"XCTestManagerTestConfigurationPath", @"XCTestManagerTestIdentifier"]) {
		[environment removeObjectForKey:key];
	}
	environment[@"MAD_LAYOUT_AGGREGATE_CHILD_DOCUMENT"] = documentURL.path;
	environment[@"MAD_LAYOUT_AGGREGATE_CHILD_OUTPUT"] = outputPath;
	NSTask *task = [[NSTask alloc] init];
	task.executableURL = [NSURL fileURLWithPath:xctestPath];
	task.arguments = @[@"-XCTest", @"MADReportExporterTests/testLayoutBackedAggregateOfflineChild", bundlePath];
	task.environment = environment;
	task.standardOutput = logHandle;
	task.standardError = logHandle;
	NSError *launchError = nil;
	BOOL launched = NO;
	@try {
		launched = [task launchAndReturnError:&launchError];
	} @catch (NSException *exception) {
		launchError = [NSError errorWithDomain:@"MADLayoutAggregateIntegration" code:5
									  userInfo:@{ NSLocalizedDescriptionKey: exception.reason ?: @"launch exception" }];
	}
	if (!launched) {
		if (outError) *outError = launchError.description ?: @"fresh process launch failed";
		[logHandle closeFile];
		return NO;
	}
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:60.0];
	while (task.isRunning && deadline.timeIntervalSinceNow > 0.0) {
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
	}
	BOOL timedOut = task.isRunning;
	if (timedOut) [task terminate];
	[task waitUntilExit];
	[logHandle closeFile];
	NSString *logText = [[NSString alloc] initWithData:[NSData dataWithContentsOfFile:logPath] encoding:NSUTF8StringEncoding] ?: @"";
	if (timedOut || task.terminationStatus != 0) {
		if (outError) *outError = [NSString stringWithFormat:@"fresh process exited %d timedOut=%d log=%@",
								   task.terminationStatus, timedOut, logText.lastPathComponent];
		return NO;
	}
	NSData *outputData = [NSData dataWithContentsOfFile:outputPath];
	NSDictionary *observed = outputData != nil
		? [NSJSONSerialization JSONObjectWithData:outputData options:0 error:NULL] : nil;
	if (![observed isKindOfClass:[NSDictionary class]]) {
		if (outError) *outError = [NSString stringWithFormat:@"fresh process produced no JSON: %@", logText.lastPathComponent];
		return NO;
	}
	if (![observed isEqual:expected]) {
		if (outError) *outError = [NSString stringWithFormat:@"fresh process observed %@ expected %@", observed, expected];
		return NO;
	}
	return YES;
}
#endif

static BOOL MADRenderTestAddAggregateForField(MADHeadlessDocument *document,
											  RptqQueryField *field,
											  MTAggregateFunctionType function) {
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	RptqDocumentSection *section = model.hasReportFooterSection;
	if (field == nil || section == nil || section.hasRows.count == 0) return NO;
	RptqDocumentElementAggregate *aggregate =
		(RptqDocumentElementAggregate *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementAggregate class]) identifier:0];
	aggregate.type = MADPrintPageElementTypeAggregate;
	aggregate.aggregateField = field;
	aggregate.functionType = function;
	aggregate.groupType = MTAggregateGroupByTypeReport;
	aggregate.groupNumber = 0;
	[aggregate setSizeWidth:200.0f height:18.0f];
	[section addDocumentObject:aggregate withDropPoint:CGPointMake(8.0, 2.0) managedObjectContext:context];
	[aggregate setOriginPoint:CGPointMake(8.0, 2.0)];
	aggregate.inSectionRow = section.hasRows.firstObject;
	NSError *error = nil;
	if (![context save:&error]) return NO;
	[document invalidateQueryAndModelCaches];
	return YES;
}

static BOOL MADRenderTestAddReportAggregate(MADHeadlessDocument *document,
											 NSString *fieldName,
											 MTAggregateFunctionType function) {
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *field = query != nil ? MADRenderTestFieldNamed(query, fieldName) : nil;
	return MADRenderTestAddAggregateForField(document, field, function);
}

static MADHeadlessDocument *MADRenderTestAggregateDocumentWithFunction(NSArray<NSString *> *rows,
																	  NSString *typeName,
																	  MTAggregateFunctionType function,
																	  NSString **outError) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *sourceURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"sales.sqlite"]];
	NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject:
		[NSString stringWithFormat: @"CREATE TABLE sales (id INTEGER, amount \"%@\");", typeName]];
	[statements addObject: @"BEGIN;"];
	NSUInteger identifier = 1;
	for (NSString *amount in rows) {
		[statements addObject: [NSString stringWithFormat: @"INSERT INTO sales VALUES (%lu, %@);",
								(unsigned long)identifier++, amount]];
	}
	[statements addObject: @"COMMIT;"];
	if (!MADCompositionCreateSource(sourceURL, statements)) {
		if (outError) *outError = @"source";
		return nil;
	}
	MADHeadlessDocument *document = MADCompositionDocument(@"Aggregate.mad", sourceURL, @"sales",
															@[@"id", @"amount"], outError);
	if (document == nil) return nil;
	if (!MADRenderTestAddReportAggregate(document, @"amount", function)) {
		if (outError) *outError = @"layout";
		return nil;
	}
	NSError *error = nil;
	if (!MADReportExporterRefreshDocument(document, &error)) {
		if (outError) *outError = error.description ?: @"refresh";
		return nil;
	}
	return document;
}

static MADHeadlessDocument *MADRenderTestAggregateDocument(NSArray<NSString *> *rows, NSString **outError) {
	return MADRenderTestAggregateDocumentWithFunction(rows, @"TEXT MAD_DECIMAL(38,2)",
													   MTAggregateFunctionTypeSum, outError);
}

static MADDatabaseSqlite3 *MADCompositionConnection(NSURL *composerURL) {
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl: composerURL];
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	database.databaseConnection = connection;
	[database openDatabaseWithFlags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_URI];
	return database;
}

/// Builds a composed invoices/payments document through the production store and
/// archive writers, with a downstream-only join key on the payments side, and
/// reopens it as a headless document ready to refresh.
static MADHeadlessDocument *MADCompositionComposedDocument(NSString *directory, NSString **outError) {
	NSURL *invoicesURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"invoices.sqlite"]];
	NSURL *paymentsURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"payments.sqlite"]];
	NSURL *madURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"composed.mad"]];

	if (!MADCompositionCreateSource(invoicesURL, @[
		@"CREATE TABLE invoices (invoice_id INTEGER, amount REAL, city TEXT);",
		// Deliberately shuffled so an ascending invoice_id group has to reorder them.
		@"INSERT INTO invoices VALUES (3, 300.0, 'Paris');",
		@"INSERT INTO invoices VALUES (1, 100.0, 'London');",
		@"INSERT INTO invoices VALUES (2, 200.0, 'Paris');"])) {
		if (outError) *outError = @"invoices source";
		return nil;
	}
	if (!MADCompositionCreateSource(paymentsURL, @[
		@"CREATE TABLE payments (payment_id INTEGER, invoice_id INTEGER, amount REAL);",
		@"INSERT INTO payments VALUES (101, 1, 40.0);",
		@"INSERT INTO payments VALUES (102, 1, 60.0);"])) {
		if (outError) *outError = @"payments source";
		return nil;
	}

	MADDocumentStore *store = [MADDocumentStore storeForDocumentURL: madURL];
	NSError *error = nil;
	if (![store openWithError: &error]) {
		if (outError) *outError = error.description;
		return nil;
	}
	RptqStoreContext *context = store.context;
	[context loadAllWithError: NULL];

	RptqObject *(^insert)(NSString *, int64_t) = ^(NSString *entity, int64_t identifier) {
		return [context insertObjectForEntity: entity identifier: identifier];
	};

	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext: context];

	// A source: database, credential, schema table + fields, named query, query
	// table and the query fields it projects (a label makes a field active).
	RptqObject *(^source)(NSURL *, NSString *, int64_t, int64_t, int64_t, NSArray<NSString *> *) =
		^(NSURL *url, NSString *queryName, int64_t dbId, int64_t queryId, int64_t tableId, NSArray<NSString *> *labelled) {
		RptqObject *database = insert(@"RptqDatabase", dbId);
		[database setValue: @"Sqlite 3" forKey: @"databaseDriverType"];
		RptqObject *credential = insert(@"RptqDatabaseCredentals", 0);
		[credential setValue: url.lastPathComponent forKey: @"dbname"];
		[credential setValue: url.path forKey: @"host"];
		[database setValue: credential forKey: @"ownedByUser"];

		RptqObject *table = insert(@"RptqDatabaseSchemaTable", tableId + 1);
		[table setValue: queryName forKey: @"name"];
		RptqObject *idField = insert(@"RptqDatabaseSchemaField", tableId + 2);
		[idField setValue: @"invoice_id" forKey: @"name"];
		[idField setValue: @(MADDataTypeInteger) forKey: @"dataType"];
		RptqObject *amountField = insert(@"RptqDatabaseSchemaField", tableId + 3);
		[amountField setValue: @"amount" forKey: @"name"];
		[amountField setValue: @(MADDataTypeDouble) forKey: @"dataType"];
		[database setValue: @[ table ] forKey: @"hasTables"];
		[table setValue: @[ idField, amountField ] forKey: @"hasFields"];

		RptqObject *query = insert(@"RptqQuery", queryId);
		[query setValue: queryName forKey: @"name"];
		[database setValue: @[ query ] forKey: @"hasQueries"];
		RptqObject *queryTable = insert(@"RptqQueryTable", tableId);
		[queryTable setValue: table forKey: @"databaseSchemaTable"];
		[queryTable setValue: query forKey: @"inQuery"];

		NSMutableArray *fields = [NSMutableArray array];
		for (RptqObject *schemaField in @[ idField, amountField ]) {
			RptqObject *field = insert(@"RptqQueryField", 0);
			[field setValue: schemaField forKey: @"databaseSchemaField"];
			[field setValue: queryTable forKey: @"inQueryTable"];
			[fields addObject: field];
			if ([labelled containsObject: [schemaField valueForKey: @"name"]]) {
				RptqObject *label = insert(@"RptqDocumentElementLabelDataField", 0);
				[label setValue: field forKey: @"referencesQueryField"];
			}
		}
		[queryTable setValue: fields forKey: @"hasQueryFields"];
		return query;
	};

	RptqObject *invoices = source(invoicesURL, @"invoices", 10, 101, 200, @[ @"invoice_id", @"amount" ]);
	RptqObject *payments = source(paymentsURL, @"payments", 20, 102, 300, @[ @"amount" ]);

	// A predicate-only field on the payments source: payment_id is in the source table
	// but is neither an output nor a join key, so a filter on it is evaluated without the
	// value joining the source's projection (narrow projection).
	RptqObject *paymentsSchemaTable = [context objectForEntity: @"RptqDatabaseSchemaTable" identifier: 301];
	RptqObject *paymentIdSchemaField = [context insertObjectForEntity: @"RptqDatabaseSchemaField" identifier: 304];
	[paymentIdSchemaField setValue: @"payment_id" forKey: @"name"];
	[paymentIdSchemaField setValue: @(MADDataTypeInteger) forKey: @"dataType"];
	NSMutableArray *paymentsFields = [[paymentsSchemaTable valueForKey: @"hasFields"] mutableCopy];
	[paymentsFields addObject: paymentIdSchemaField];
	[paymentsSchemaTable setValue: paymentsFields forKey: @"hasFields"];

	RptqObject *paymentsQueryTable = [context objectForEntity: @"RptqQueryTable" identifier: 300];
	RptqObject *paymentIdQueryField = [context insertObjectForEntity: @"RptqQueryField" identifier: 0];
	[paymentIdQueryField setValue: paymentIdSchemaField forKey: @"databaseSchemaField"];
	[paymentIdQueryField setValue: paymentsQueryTable forKey: @"inQueryTable"];
	NSMutableArray *paymentsQueryFields = [[paymentsQueryTable valueForKey: @"hasQueryFields"] mutableCopy];
	[paymentsQueryFields addObject: paymentIdQueryField];
	[paymentsQueryTable setValue: paymentsQueryFields forKey: @"hasQueryFields"];

	// A London-style text field on the invoices source, absent from the outputs, so a
	// root text predicate can filter on it without it becoming visible.
	RptqObject *invoicesSchemaTable = [context objectForEntity: @"RptqDatabaseSchemaTable" identifier: 201];
	RptqObject *citySchemaField = [context insertObjectForEntity: @"RptqDatabaseSchemaField" identifier: 204];
	[citySchemaField setValue: @"city" forKey: @"name"];
	[citySchemaField setValue: @(MADDataTypeString) forKey: @"dataType"];
	NSMutableArray *invoicesFields = [[invoicesSchemaTable valueForKey: @"hasFields"] mutableCopy];
	[invoicesFields addObject: citySchemaField];
	[invoicesSchemaTable setValue: invoicesFields forKey: @"hasFields"];

	RptqObject *invoicesQueryTable = [context objectForEntity: @"RptqQueryTable" identifier: 200];
	RptqObject *cityQueryField = [context insertObjectForEntity: @"RptqQueryField" identifier: 0];
	[cityQueryField setValue: citySchemaField forKey: @"databaseSchemaField"];
	[cityQueryField setValue: invoicesQueryTable forKey: @"inQueryTable"];
	NSMutableArray *invoicesQueryFields = [[invoicesQueryTable valueForKey: @"hasQueryFields"] mutableCopy];
	[invoicesQueryFields addObject: cityQueryField];
	[invoicesQueryTable setValue: invoicesQueryFields forKey: @"hasQueryFields"];

	RptqObject *invoicesDB = [invoices valueForKey: @"inDatabase"];
	RptqObject *paymentsDB = [payments valueForKey: @"inDatabase"];
	[document setValue: @[ invoicesDB, paymentsDB ] forKey: @"hasDatabaseSchemas"];

	RptqObject *root = insert(@"RptqQuery", 100);
	[root setValue: @"root" forKey: @"name"];
	[root setValue: invoicesDB forKey: @"inDatabase"];
	RptqObject *rootInvoices = insert(@"RptqQueryTable", 400);
	[rootInvoices setValue: root forKey: @"inQuery"];
	[rootInvoices setValue: invoices forKey: @"upstreamQuery"];
	RptqObject *rootPayments = insert(@"RptqQueryTable", 401);
	[rootPayments setValue: root forKey: @"inQuery"];
	[rootPayments setValue: payments forKey: @"upstreamQuery"];

	RptqObject *invoiceIdField = [context objectForEntity: @"RptqDatabaseSchemaField" identifier: 202];
	RptqObject *invoiceAmountField = [context objectForEntity: @"RptqDatabaseSchemaField" identifier: 203];
	RptqObject *paymentIdField = [context objectForEntity: @"RptqDatabaseSchemaField" identifier: 302];
	RptqObject *paymentAmountField = [context objectForEntity: @"RptqDatabaseSchemaField" identifier: 303];

	RptqObject *leftKey = insert(@"RptqQueryField", 500);
	[leftKey setValue: invoiceIdField forKey: @"databaseSchemaField"];
	[leftKey setValue: rootInvoices forKey: @"inQueryTable"];
	RptqObject *rightKey = insert(@"RptqQueryField", 501);
	[rightKey setValue: paymentIdField forKey: @"databaseSchemaField"];
	[rightKey setValue: rootPayments forKey: @"inQueryTable"];
	RptqObject *join = insert(@"RptqQueryLinks", 450);
	[join setValue: @(MADLinkTypeLeftOuterJoin) forKey: @"type"];
	[join setValue: leftKey forKey: @"hasLeftField"];
	[join setValue: rightKey forKey: @"hasRightField"];
	[join setValue: root forKey: @"inQuery"];

	RptqObject *out0 = insert(@"RptqQueryField", 600);
	[out0 setValue: invoiceIdField forKey: @"databaseSchemaField"];
	[out0 setValue: rootInvoices forKey: @"inQueryTable"];
	[out0 setValue: @"invoice_id" forKey: @"outputKey"];
	[out0 setValue: @0 forKey: @"outputIndex"];
	RptqObject *out1 = insert(@"RptqQueryField", 601);
	[out1 setValue: invoiceAmountField forKey: @"databaseSchemaField"];
	[out1 setValue: rootInvoices forKey: @"inQueryTable"];
	[out1 setValue: @"invoice_amount" forKey: @"outputKey"];
	[out1 setValue: @1 forKey: @"outputIndex"];
	RptqObject *out2 = insert(@"RptqQueryField", 602);
	[out2 setValue: paymentAmountField forKey: @"databaseSchemaField"];
	[out2 setValue: rootPayments forKey: @"inQueryTable"];
	[out2 setValue: @"payment_amount" forKey: @"outputKey"];
	[out2 setValue: @2 forKey: @"outputIndex"];

	// A root field for the London-style text filter: it is neither an output nor a
	// join key, so it is materialized for the root's WHERE but never projected.
	RptqObject *cityRootField = insert(@"RptqQueryField", 603);
	[cityRootField setValue: citySchemaField forKey: @"databaseSchemaField"];
	[cityRootField setValue: rootInvoices forKey: @"inQueryTable"];

	[document setValue: root forKey: @"rootQuery"];

	if (![context saveComposed: &error]) {
		if (outError) *outError = error.description;
		return nil;
	}
	[store close];
	MADArchiveManager *writer = [[MADArchiveManager alloc] initWithFileWrapperURL: store.gutsURL archiveURL: madURL];
	writer.composed = YES;
	if (![writer archive: YES]) {
		if (outError) *outError = @"archive";
		return nil;
	}

	MADHeadlessDocument *result = [MADHeadlessDocument documentWithContentsOfURL: madURL error: &error];
	if (result == nil && outError) *outError = error.description;
	return result;
}

- (void)testComposedRefreshProducesRoot {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionComposedDocument(directory, &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	NSError *error = nil;
	MADOperationRefreshComposed *refresh = [[MADOperationRefreshComposed alloc] initWithDocument: document];
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation: refresh];
	while (queue.operationCount > 0) {
		[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode
								 beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
	}
	XCTAssertEqual(refresh.errors.count, (NSUInteger)0, @"%@", refresh.errors.firstObject);
	XCTAssertNotNil(document.currentResult);

	XCTAssertEqualObjects(document.currentResult.columnKeys, (@[ @"invoice_id", @"invoice_amount", @"payment_amount" ]));
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)4);
}

- (void)testComposedGroupingSortsByOutputKeysAndBreaksGroups {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionComposedDocument(directory, &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	// Add two nested groups to the root: invoice_id ascending, then payment_amount
	// descending -- the same way the app's add-group path does, and the fields both
	// upstream sources could name "amount" distinguish by their root output keys.
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	RptqQuery *root = model.rootQuery;
	XCTAssertNotNil(root);
	if (root == nil) return;

	NSArray<RptqQueryField *> *outputs = [model orderedCompositionOutputsWithError: NULL];
	RptqQueryField *invoiceIdField = nil;
	RptqQueryField *paymentAmountField = nil;
	for (RptqQueryField *field in outputs) {
		if ([field.outputKey isEqualToString: @"invoice_id"]) invoiceIdField = field;
		if ([field.outputKey isEqualToString: @"payment_amount"]) paymentAmountField = field;
	}
	XCTAssertNotNil(invoiceIdField);
	XCTAssertNotNil(paymentAmountField);
	if (invoiceIdField == nil || paymentAmountField == nil) return;

	void (^addGroup)(RptqQueryField *, MADSortOrder, int16_t) = ^(RptqQueryField *field, MADSortOrder order, int16_t weight) {
		RptqQueryGroup *group = [RptqQueryGroup newQueryGroupQueryWithSortOrder: order andManagedObjectContext: context];
		group.hasField = field;
		group.weight = weight;
		RptqDocumentSection *header = [RptqDocumentSection newDocumentSectionOfType: MADDocumentSectionTypeGroupHeader forManagedObjectContext: context];
		[group addHasSectionObject: header];
		RptqDocumentSection *footer = [RptqDocumentSection newDocumentSectionOfType: MADDocumentSectionTypeGroupFooter forManagedObjectContext: context];
		[group addHasSectionObject: footer];
		[root addHasQueryGroupsObject: group];
	};
	addGroup(invoiceIdField, MADSortOrderAccending, 0);
	addGroup(paymentAmountField, MADSortOrderDecending, 1);

	NSError *saveError = nil;
	XCTAssertTrue([context save: &saveError], @"%@", saveError);

	// The root's group fields resolve to output keys, not "<alias>.<field>" (which a
	// composed output field has none of), with their declared direction.
	NSArray<NSSortDescriptor *> *descriptors = [root sortDescriptorsForDatabase: document.database];
	XCTAssertEqual(descriptors.count, (NSUInteger)2);
	if (descriptors.count == 2) {
		XCTAssertEqualObjects(descriptors[0].key, @"invoice_id");
		XCTAssertTrue(descriptors[0].ascending);
		XCTAssertEqualObjects(descriptors[1].key, @"payment_amount");
		XCTAssertFalse(descriptors[1].ascending);
	}

	// Refresh, then sort through the document's own path (readCurrentSortDescriptors
	// must read the root, not the arbitrary default query, which has no groups).
	NSError *refreshError = nil;
	MADOperationRefreshComposed *refresh = [[MADOperationRefreshComposed alloc] initWithDocument: document];
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation: refresh];
	while (queue.operationCount > 0) {
		[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
	}
	XCTAssertEqual(refresh.errors.count, (NSUInteger)0, @"%@", refresh.errors.firstObject);
	[document prepareForQuery];

	// The sorted enumerator (the renderer's own read path) must yield invoice_id
	// ascending and payment_amount descending within invoice 1, so the document's
	// readCurrentSortDescriptors read the root and resolved the output keys.
	MADDataTableFast *table = document.dataTable;
	XCTAssertEqual(table.numberOfRows, (NSUInteger)4);
	NSMutableArray<NSNumber *> *invoiceIds = [NSMutableArray array];
	NSMutableArray<NSNumber *> *payments = [NSMutableArray array];
	for (NSDictionary *row in [table enumeratorForKeyObjectsSorted]) {
		id inv = row[@"invoice_id"];
		id pay = row[@"payment_amount"];
		[invoiceIds addObject: inv ? @([inv doubleValue]) : @(NAN)];
		[payments addObject: (pay && pay != [NSNull null]) ? @([pay doubleValue]) : @(NAN)];
	}
	XCTAssertEqual(invoiceIds.count, (NSUInteger)4);
	XCTAssertEqual(invoiceIds[0].doubleValue, 1.0);
	XCTAssertEqual(invoiceIds[1].doubleValue, 1.0);
	XCTAssertEqual(invoiceIds[2].doubleValue, 2.0);
	XCTAssertEqual(invoiceIds[3].doubleValue, 3.0);
	XCTAssertEqual(payments.count, (NSUInteger)4);
	XCTAssertEqual(payments[0].doubleValue, 60.0);
	XCTAssertEqual(payments[1].doubleValue, 40.0);
	XCTAssertTrue(isnan(payments[2].doubleValue));
	XCTAssertTrue(isnan(payments[3].doubleValue));

	// The renderer sees two groups and emits group breaks and all four detail rows.
	[document format];
	MADReportFormatter *formatter = document.reportFormatter;
	XCTAssertEqual(formatter.numberOfGroups, (NSUInteger)2);
	NSMutableSet<NSNumber *> *bodyRows = [NSMutableSet set];
	NSUInteger groupHeaders = 0;
	for (NSUInteger page = 0; page < formatter.reportLayout.count; page++) {
		for (MADSectionRepresentation *section in formatter.reportLayout[page]) {
			if (section.sectionType == MADDocumentSectionTypeGroupHeader) groupHeaders++;
			if (section.sectionType == MADDocumentSectionTypeBody) [bodyRows addObject: @(section.detailRowId)];
		}
	}
	XCTAssertGreaterThan(groupHeaders, (NSUInteger)0);
	XCTAssertEqual(bodyRows.count, (NSUInteger)4);
}

static RptqQuery *MADCompositionQueryNamed(RptqDocument *model, NSString *name) {
	for (RptqDatabase *db in model.hasDatabaseSchemas) {
		for (RptqQuery *q in db.hasQueries) {
			if ([q.name isEqualToString:name]) return q;
		}
	}
	return nil;
}

static RptqQueryField *MADCompositionFieldNamed(RptqQuery *query, NSString *name) {
	for (RptqQueryTable *qt in query.hasQueryTables) {
		for (RptqQueryField *f in qt.hasQueryFields) {
			if ([f.databaseSchemaField.name isEqualToString:name]) return f;
		}
	}
	return nil;
}

static RptqQueryField *MADCompositionRootOutputNamed(RptqDocument *model, NSString *outputKey) {
	for (RptqQueryField *f in [model orderedCompositionOutputsWithError: NULL]) {
		if ([f.outputKey isEqualToString:outputKey]) return f;
	}
	return nil;
}

static RptqQueryField *MADCompositionRootFieldNamed(RptqDocument *model, NSString *name) {
	for (RptqQueryTable *qt in model.rootQuery.hasQueryTables) {
		for (RptqQueryField *f in qt.hasQueryFields) {
			if ([f.databaseSchemaField.name isEqualToString:name]) return f;
		}
	}
	return nil;
}

static double MADCompositionValue(MADDataTableFast *table, NSUInteger row, NSString *key) {
	NSDictionary *dict = [table dataForRow:row column:key error:NULL];
	id value = dict[key];
	if (value == nil || value == [NSNull null]) return NAN;
	return [value doubleValue];
}

- (void)testComposedSourcePredicateFiltersTheSource {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionComposedDocument(directory, &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	RptqQuery *payments = MADCompositionQueryNamed(model, @"payments");
	RptqQueryField *amountField = MADCompositionFieldNamed(payments, @"amount");
	XCTAssertNotNil(payments);
	XCTAssertNotNil(amountField);

	NSError *error = nil;
	RptqQueryPredicate *predicate = [RptqQueryPredicate newQueryPredicateFactoryWithLeftFieldID: amountField.identifier
																				comparsonOperator: MADPredicateOperatorGreaterThan
																					andRightValue: @"50"
																			forManagedObjectContext: context
																						  error: &error];
	XCTAssertNotNil(predicate, @"%@", error);
	[payments addHasQueryPredicateObject: predicate];
	XCTAssertTrue([context save: &error], @"%@", error);

	// Re-archive and reopen so the predicate round-trips the production save path.
	XCTAssertTrue([document writeToURL: document.fileURL reproducible: NO error: &error], @"%@", error);
	MADHeadlessDocument *reopened = [MADHeadlessDocument documentWithContentsOfURL: document.fileURL error: &error];
	XCTAssertNotNil(reopened, @"%@", error);
	if (reopened == nil) return;

	RptqDocument *reopenedModel = [RptqDocument newDocumentReadFromManagedObjectContext: reopened.storeContext];
	XCTAssertEqual(MADCompositionQueryNamed(reopenedModel, @"payments").hasQueryPredicate.count, (NSUInteger)1);
	XCTAssertEqual(MADCompositionQueryNamed(reopenedModel, @"invoices").hasQueryPredicate.count, (NSUInteger)0);

	MADOperationRefreshComposed *refresh = [[MADOperationRefreshComposed alloc] initWithDocument: reopened];
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation: refresh];
	while (queue.operationCount > 0) {
		[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
	}
	XCTAssertEqual(refresh.errors.count, (NSUInteger)0, @"%@", refresh.errors.firstObject);

	// amount > 50 on payments leaves only payment 60; the left join keeps invoices 2 and 3.
	// The composed result has no ORDER BY, so compare by invoice_id rather than by row.
	XCTAssertEqual(reopened.currentResult.numberOfRows, (NSUInteger)3);
	MADDataTableFast *table = reopened.dataTable;
	NSMutableDictionary<NSNumber *, id> *rowsByInvoice = [NSMutableDictionary dictionary];
	for (NSUInteger r = 1; r <= table.numberOfRows; r++) {
		NSInteger invoice = (NSInteger)MADCompositionValue(table, r, @"invoice_id");
		double payment = MADCompositionValue(table, r, @"payment_amount");
		rowsByInvoice[@(invoice)] = isnan(payment) ? [NSNull null] : @(payment);
	}
	XCTAssertEqual(rowsByInvoice.count, (NSUInteger)3);
	XCTAssertEqual([rowsByInvoice[@1] doubleValue], 60.0);
	XCTAssertEqualObjects(rowsByInvoice[@2], [NSNull null]);
	XCTAssertEqualObjects(rowsByInvoice[@3], [NSNull null]);
}

- (void)testComposedSourcePredicateOnNonReturnedFieldPreservesProjection {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionComposedDocument(directory, &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	RptqQuery *payments = MADCompositionQueryNamed(model, @"payments");
	RptqQueryField *paymentIdField = MADCompositionFieldNamed(payments, @"payment_id");
	XCTAssertNotNil(paymentIdField);

	// Filter on payment_id, which is neither an output nor a join key, so the value is
	// used to evaluate the filter but never becomes a visible root output.
	NSError *error = nil;
	RptqQueryPredicate *predicate = [RptqQueryPredicate newQueryPredicateFactoryWithLeftFieldID: paymentIdField.identifier
																				comparsonOperator: MADPredicateOperatorEqual
																					andRightValue: @"101"
																			forManagedObjectContext: context
																						  error: &error];
	XCTAssertNotNil(predicate, @"%@", error);
	[payments addHasQueryPredicateObject: predicate];
	XCTAssertTrue([context save: &error], @"%@", error);

	MADOperationRefreshComposed *refresh = [[MADOperationRefreshComposed alloc] initWithDocument: document];
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation: refresh];
	while (queue.operationCount > 0) {
		[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
	}
	XCTAssertEqual(refresh.errors.count, (NSUInteger)0, @"%@", refresh.errors.firstObject);

	// payment_id stays out of the root projection.
	XCTAssertEqualObjects(document.currentResult.columnKeys, (@[ @"invoice_id", @"invoice_amount", @"payment_amount" ]));
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)3);

	// Only payment 101 (amount 40) survives; invoices 2 and 3 stay, with blank payments.
	MADDataTableFast *table = document.dataTable;
	NSMutableDictionary<NSNumber *, id> *rowsByInvoice = [NSMutableDictionary dictionary];
	for (NSUInteger r = 1; r <= table.numberOfRows; r++) {
		NSInteger invoice = (NSInteger)MADCompositionValue(table, r, @"invoice_id");
		double payment = MADCompositionValue(table, r, @"payment_amount");
		rowsByInvoice[@(invoice)] = isnan(payment) ? [NSNull null] : @(payment);
	}
	XCTAssertEqual(rowsByInvoice.count, (NSUInteger)3);
	XCTAssertEqual([rowsByInvoice[@1] doubleValue], 40.0);
	XCTAssertEqualObjects(rowsByInvoice[@2], [NSNull null]);
	XCTAssertEqualObjects(rowsByInvoice[@3], [NSNull null]);
}

- (void)testComposedRootPredicateFiltersTheRoot {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionComposedDocument(directory, &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	RptqQuery *root = model.rootQuery;
	RptqQueryField *paymentAmount = nil;
	for (RptqQueryField *output in [model orderedCompositionOutputsWithError: NULL]) {
		if ([output.outputKey isEqualToString: @"payment_amount"]) paymentAmount = output;
	}
	XCTAssertNotNil(root);
	XCTAssertNotNil(paymentAmount);

	NSError *error = nil;
	RptqQueryPredicate *predicate = [RptqQueryPredicate newQueryPredicateFactoryWithLeftFieldID: paymentAmount.identifier
																				comparsonOperator: MADPredicateOperatorGreaterThan
																					andRightValue: @"50"
																			forManagedObjectContext: context
																						  error: &error];
	XCTAssertNotNil(predicate, @"%@", error);
	[root addHasQueryPredicateObject: predicate];
	XCTAssertTrue([context save: &error], @"%@", error);

	MADOperationRefreshComposed *refresh = [[MADOperationRefreshComposed alloc] initWithDocument: document];
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation: refresh];
	while (queue.operationCount > 0) {
		[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
	}
	XCTAssertEqual(refresh.errors.count, (NSUInteger)0, @"%@", refresh.errors.firstObject);

	// The root predicate filters the joined rows: payment_amount > 50 keeps only
	// payment 60, and the null payments of invoices 2 and 3 fail the comparison.
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)1);
	XCTAssertEqualObjects(document.currentResult.columnKeys, (@[ @"invoice_id", @"invoice_amount", @"payment_amount" ]));
	MADDataTableFast *table = document.dataTable;
	XCTAssertEqual(MADCompositionValue(table, 1, @"invoice_id"), 1.0);
	XCTAssertEqual(MADCompositionValue(table, 1, @"invoice_amount"), 100.0);
	XCTAssertEqual(MADCompositionValue(table, 1, @"payment_amount"), 60.0);
}

- (void)testComposedChildAndRootPredicatesBothApply {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionComposedDocument(directory, &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	NSError *error = nil;

	// Child: amount > 50 on payments, so only payment 60 survives the source query.
	RptqQuery *payments = MADCompositionQueryNamed(model, @"payments");
	RptqQueryField *paymentsAmount = MADCompositionFieldNamed(payments, @"amount");
	RptqQueryPredicate *child = [RptqQueryPredicate newQueryPredicateFactoryWithLeftFieldID: paymentsAmount.identifier
																		comparsonOperator: MADPredicateOperatorGreaterThan
																			andRightValue: @"50"
																	forManagedObjectContext: context error: &error];
	XCTAssertNotNil(child, @"%@", error);
	[payments addHasQueryPredicateObject: child];

	// Root: invoice_amount < 250, so only invoices 1 and 2 survive the join's WHERE.
	RptqQueryField *invoiceAmount = MADCompositionRootOutputNamed(model, @"invoice_amount");
	RptqQueryPredicate *root = [RptqQueryPredicate newQueryPredicateFactoryWithLeftFieldID: invoiceAmount.identifier
																		comparsonOperator: MADPredicateOperatorLessThan
																			andRightValue: @"250"
																	forManagedObjectContext: context error: &error];
	XCTAssertNotNil(root, @"%@", error);
	[model.rootQuery addHasQueryPredicateObject: root];
	XCTAssertTrue([context save: &error], @"%@", error);

	MADOperationRefreshComposed *refresh = [[MADOperationRefreshComposed alloc] initWithDocument: document];
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation: refresh];
	while (queue.operationCount > 0) {
		[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
	}
	XCTAssertEqual(refresh.errors.count, (NSUInteger)0, @"%@", refresh.errors.firstObject);

	// Both take effect: the child drops payment 40, the root drops invoice 3.
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)2);
	MADDataTableFast *table = document.dataTable;
	NSMutableDictionary<NSNumber *, id> *rowsByInvoice = [NSMutableDictionary dictionary];
	for (NSUInteger r = 1; r <= table.numberOfRows; r++) {
		NSInteger invoice = (NSInteger)MADCompositionValue(table, r, @"invoice_id");
		double payment = MADCompositionValue(table, r, @"payment_amount");
		rowsByInvoice[@(invoice)] = isnan(payment) ? [NSNull null] : @(payment);
	}
	XCTAssertEqual(rowsByInvoice.count, (NSUInteger)2);
	XCTAssertEqual([rowsByInvoice[@1] doubleValue], 60.0);
	XCTAssertEqualObjects(rowsByInvoice[@2], [NSNull null]);
}

- (void)testComposedRootTextPredicateOnNonOutputField {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionComposedDocument(directory, &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	RptqQueryField *city = MADCompositionRootFieldNamed(model, @"city");
	XCTAssertNotNil(city);

	NSError *error = nil;
	RptqQueryPredicate *predicate = [RptqQueryPredicate newQueryPredicateFactoryWithLeftFieldID: city.identifier
																				comparsonOperator: MADPredicateOperatorEqual
																					andRightValue: @"London"
																			forManagedObjectContext: context error: &error];
	XCTAssertNotNil(predicate, @"%@", error);
	[model.rootQuery addHasQueryPredicateObject: predicate];
	XCTAssertTrue([context save: &error], @"%@", error);

	MADOperationRefreshComposed *refresh = [[MADOperationRefreshComposed alloc] initWithDocument: document];
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation: refresh];
	while (queue.operationCount > 0) {
		[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
	}
	XCTAssertEqual(refresh.errors.count, (NSUInteger)0, @"%@", refresh.errors.firstObject);

	// London's two payments survive; city never becomes a visible output.
	XCTAssertEqualObjects(document.currentResult.columnKeys, (@[ @"invoice_id", @"invoice_amount", @"payment_amount" ]));
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)2);
	MADDataTableFast *table = document.dataTable;
	XCTAssertEqual(MADCompositionValue(table, 1, @"invoice_id"), 1.0);
	XCTAssertEqual(MADCompositionValue(table, 2, @"invoice_id"), 1.0);
}

- (void)testComposedRootFieldToFieldPredicateAcrossInputs {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionComposedDocument(directory, &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	RptqQueryField *invoiceAmount = MADCompositionRootOutputNamed(model, @"invoice_amount");
	RptqQueryField *paymentAmount = MADCompositionRootOutputNamed(model, @"payment_amount");
	XCTAssertNotNil(invoiceAmount);
	XCTAssertNotNil(paymentAmount);

	// invoice_amount > payment_amount: both fields are named "amount" upstream, so the
	// comparison has to resolve each to its own input.
	NSError *error = nil;
	RptqQueryPredicate *predicate = [RptqQueryPredicate newQueryPredicateFactoryWithLeftFieldID: invoiceAmount.identifier
																				comparsonOperator: MADPredicateOperatorGreaterThan
																				  andRightFieldID: paymentAmount.identifier
																			forManagedObjectContext: context error: &error];
	XCTAssertNotNil(predicate, @"%@", error);
	[model.rootQuery addHasQueryPredicateObject: predicate];
	XCTAssertTrue([context save: &error], @"%@", error);

	MADOperationRefreshComposed *refresh = [[MADOperationRefreshComposed alloc] initWithDocument: document];
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation: refresh];
	while (queue.operationCount > 0) {
		[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
	}
	XCTAssertEqual(refresh.errors.count, (NSUInteger)0, @"%@", refresh.errors.firstObject);

	// invoice 1's two payments satisfy 100 > 40 and 100 > 60; invoices 2 and 3 have a
	// null payment, so their comparison is null and fails.
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)2);
	MADDataTableFast *table = document.dataTable;
	XCTAssertEqual(MADCompositionValue(table, 1, @"invoice_id"), 1.0);
	XCTAssertEqual(MADCompositionValue(table, 1, @"payment_amount"), 40.0);
	XCTAssertEqual(MADCompositionValue(table, 2, @"invoice_id"), 1.0);
	XCTAssertEqual(MADCompositionValue(table, 2, @"payment_amount"), 60.0);
}



- (void)testCompositionAttachGuards {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *invoicesURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"invoices.sqlite"]];
	MADCompositionCreateSource(invoicesURL, @[
		@"CREATE TABLE invoices (invoice_id INTEGER, amount REAL, note TEXT);",
		@"INSERT INTO invoices VALUES (1, 100.0, 'first');",
		@"INSERT INTO invoices VALUES (2, 200.0, 'second');",
		@"INSERT INTO invoices VALUES (3, 300.0, 'third');"]);

	NSString *errorDescription = nil;
	MADHeadlessDocument *invoices = MADCompositionDocument(@"invoices.mad", invoicesURL, @"invoices",
														   @[@"invoice_id", @"amount"], &errorDescription);
	XCTAssertNotNil(invoices, @"%@", errorDescription);
	if (invoices == nil) return;

	NSURL *composerURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"composer.sqlite"]];
	MADDatabaseSqlite3 *composer = MADCompositionConnection(composerURL);
	NSError *error = nil;
	XCTAssertTrue([composer attachReadOnlyDatabaseAtURL: invoices.currentResult.rowDatabaseURL asName: @"inv" error: &error]);

	NSString *writeSQL = [NSString stringWithFormat: @"INSERT INTO inv.%@ DEFAULT VALUES", invoices.currentResult.dataTable.tableName];
	BOOL wrote = [composer executeSQL: writeSQL fieldKeys: @[] onConnection: nil intoResultTable: nil
					  transactionSet: NO returnsResults: NO binaryBindings: nil withError: &error];
	XCTAssertFalse(wrote, @"a write into the read-only attachment is refused");

	error = nil;
	NSURL *missing = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"nope.maddb"]];
	XCTAssertFalse([composer attachReadOnlyDatabaseAtURL: missing asName: @"bad" error: &error]);
	XCTAssertNotNil(error);
	XCTAssertEqual(invoices.currentResult.numberOfRows, (NSUInteger)3);
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath: invoices.currentResult.rowDatabaseURL.path]);

	for (NSUInteger i = 2; i <= 11; i++) {
		NSString *name = [NSString stringWithFormat: @"db%lu", (unsigned long)i];
		BOOL ok = [composer attachReadOnlyDatabaseAtURL: invoices.currentResult.rowDatabaseURL asName: name error: &error];
		if (i <= 10) {
			XCTAssertTrue(ok, @"attachment %lu accepted", (unsigned long)i);
		} else {
			XCTAssertFalse(ok, @"the eleventh attachment is refused");
			XCTAssertNotNil(error);
		}
	}
}


- (void)testCompositionAttachUnicodeReservedPathAndAlias {
	// A unique root so the run never collides with a previous run's files; the tail
	// still carries Unicode and URI-reserved characters in the path.
	NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	NSString *directory = [root stringByAppendingPathComponent: @"Café ?#% ü"];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *db = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"data ?#%.sqlite"]];
	XCTAssertTrue(MADCompositionCreateSource(db, @[
		@"CREATE TABLE t (id INTEGER, v TEXT);",
		@"INSERT INTO t VALUES (1, 'one');"]));

	NSURL *composerURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"composer.sqlite"]];
	MADDatabaseSqlite3 *composer = MADCompositionConnection(composerURL);
	NSError *error = nil;
	// A space-containing alias, and a path with Unicode and URI-reserved characters.
	XCTAssertTrue([composer attachReadOnlyDatabaseAtURL: db asName: @"my attached db" error: &error], @"%@", error);
	BOOL wrote = [composer executeSQL: @"INSERT INTO \"my attached db\".t DEFAULT VALUES"
							fieldKeys: @[] onConnection: nil intoResultTable: nil
					   transactionSet: NO returnsResults: NO binaryBindings: nil withError: &error];
	XCTAssertFalse(wrote, @"the attached file is read-only through its encoded path and quoted alias");
}

- (void)testCompositionAttachmentLimitAndSQLiteVersion {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *db = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"invoices.sqlite"]];
	XCTAssertTrue(MADCompositionCreateSource(db, @[
		@"CREATE TABLE invoices (invoice_id INTEGER, amount REAL);",
		@"INSERT INTO invoices VALUES (1, 100.0);"]));

	NSString *errorDescription = nil;
	MADHeadlessDocument *invoices = MADCompositionDocument(@"invoices.mad", db, @"invoices", @[@"invoice_id"], &errorDescription);
	XCTAssertNotNil(invoices, @"%@", errorDescription);
	if (invoices == nil) return;

	NSURL *composerURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"composer.sqlite"]];
	MADDatabaseSqlite3 *composer = MADCompositionConnection(composerURL);
	sqlite3 *handle = (sqlite3 *)composer.databaseHandle;
	int effectiveLimit = sqlite3_limit(handle, SQLITE_LIMIT_ATTACHED, -1);
	const char *version = sqlite3_libversion();
	printf("composition connection: SQLite %s, effective SQLITE_MAX_ATTACHED %d\n", version, effectiveLimit);
	XCTAssertGreaterThan(effectiveLimit, 0, @"the connection reports its attach limit");

	NSError *error = nil;
	for (int i = 0; i < effectiveLimit; i++) {
		NSString *name = [NSString stringWithFormat: @"db%d", i];
		XCTAssertTrue([composer attachReadOnlyDatabaseAtURL: invoices.currentResult.rowDatabaseURL asName: name error: &error],
					  @"attachment %d within the limit: %@", i, error);
	}
	error = nil;
	XCTAssertFalse([composer attachReadOnlyDatabaseAtURL: invoices.currentResult.rowDatabaseURL asName: @"overflow" error: &error],
				   @"one past the limit is refused");
	XCTAssertNotNil(error);
}


- (void)testCompositionEmptyExpressionKeepsKnownType {
	// A zero-row refresh over a typed column must still expose the column's declared
	// type, not the String fallback for an untyped empty expression.
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *db = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"invoices.sqlite"]];
	XCTAssertTrue(MADCompositionCreateSource(db, @[
		@"CREATE TABLE invoices (invoice_id INTEGER, amount REAL);",
		@"INSERT INTO invoices VALUES (1, 100.0);"]));

	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionDocument(@"invoices.mad", db, @"invoices",
														   @[@"invoice_id", @"amount"], &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)1);

	// Force a zero-row refresh.
	RptqQueryPredicate *predicate = MADReportExporterAddImpossiblePredicate(document);
	XCTAssertNotNil(predicate);
	NSError *error = nil;
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);

	MADDataResult *empty = document.currentResult;
	XCTAssertEqual(empty.numberOfRows, (NSUInteger)0);
	NSString *invoiceKey = MADCompositionLogicalKey(empty, @"invoice_id");
	NSString *amountKey = MADCompositionLogicalKey(empty, @"amount");
	XCTAssertNotNil(invoiceKey);
	XCTAssertNotNil(amountKey);
	MADDataType invoiceType = empty.columns[invoiceKey].type;
	MADDataType amountType = empty.columns[amountKey].type;
	XCTAssertEqual(invoiceType, MADDataTypeInteger, @"the empty integer column keeps its declared type");
	XCTAssertEqual(amountType, MADDataTypeDouble, @"the empty real column keeps its declared type");
}

#pragma mark - General N-node composition

/// The connection-string → credential map the composed refresh still accepts, built
/// the way the older callers do: one entry per source database.
static NSDictionary<NSString *, MADCredential *> *MADCompositionCredentialsMap(MADHeadlessDocument *document) {
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	NSMutableDictionary<NSString *, MADCredential *> *map = [NSMutableDictionary dictionary];
	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		if (database.ownedByUser == nil) continue;
		MADDatabaseConnection *connection = [MADDatabaseConnection newDatabaseConnection: database.ownedByUser
																			documentURL: document.fileURL];
		if (connection.connectionString.length > 0) {
			map[connection.connectionString] = [[MADCredential alloc] initWithUsername: @"user" andPassword: @"pass"];
		}
	}
	return map;
}

static MADOperationRefreshComposed *MADCompositionRunRefreshWithCredentials(MADHeadlessDocument *document,
																		 NSDictionary<NSString *, MADCredential *> *credentials) {
	MADOperationRefreshComposed *refresh = [[MADOperationRefreshComposed alloc] initWithDocument: document];
	refresh.credentialsByConnectionString = credentials;
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation: refresh];
	while (queue.operationCount > 0) {
		[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
	}
	return refresh;
}

/// The same credentials keyed by leaf query id, the map `mad serve` supplies.
static NSDictionary<NSNumber *, MADCredential *> *MADCompositionCredentialsByQueryIdentifier(MADHeadlessDocument *document) {
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	NSMutableDictionary<NSNumber *, MADCredential *> *map = [NSMutableDictionary dictionary];
	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		for (RptqQuery *query in database.hasQueries) {
			if (query.hasQueryTables.anyObject.upstreamQuery != nil) continue;
			map[@(query.identifier)] = [[MADCredential alloc] initWithUsername: @"user" andPassword: @"pass"];
		}
	}
	return map;
}

static MADOperationRefreshComposed *MADCompositionRunRefreshWithQueryCredentials(MADHeadlessDocument *document,
																			  NSDictionary<NSNumber *, MADCredential *> *credentials) {
	MADOperationRefreshComposed *refresh = [[MADOperationRefreshComposed alloc] initWithDocument: document];
	refresh.credentialsByQueryIdentifier = credentials;
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation: refresh];
	while (queue.operationCount > 0) {
		[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
	}
	return refresh;
}

/// Runs a composed refresh to completion and returns the operation, for its errors
/// and its executed-node order.
static MADOperationRefreshComposed *MADCompositionRunRefresh(MADHeadlessDocument *document) {
	MADOperationRefreshComposed *refresh = [[MADOperationRefreshComposed alloc] initWithDocument: document];
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation: refresh];
	while (queue.operationCount > 0) {
		[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
	}
	return refresh;
}

/// Builds an N-node composed document from leaf and composer descriptions, through
/// the production store and archive writers, reopened as a headless document.
///
/// A leaf is @{@"name", @"file", @"rows"}: one table named after the leaf with two
/// columns, `id` (INTEGER) and `value` (REAL), populated from `rows` (arrays of two
/// numbers).  A composer is @{@"name", @"children", @"links", @"outputs"}:
/// `children` is the ordered list of child names, `links` are [leftChild, leftCol,
/// rightChild, rightCol] left-outer joins over the child columns, and `outputs` are
/// [child, column, outputKey] in the persisted order.
static MADHeadlessDocument *MADCompositionGraphDocumentOfClass(NSString *directory,
															 NSArray<NSDictionary *> *leaves,
															 NSArray<NSDictionary *> *composers,
															 NSString *rootName,
															 Class documentClass,
															 NSString **outError) {
	// Write the leaf source databases.
	for (NSDictionary *leaf in leaves) {
		NSString *name = leaf[@"name"];
		NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: leaf[@"file"]]];
		NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject:
			[NSString stringWithFormat: @"CREATE TABLE %@ (id INTEGER, value REAL);", name]];
		for (NSArray *row in leaf[@"rows"]) {
			[statements addObject: [NSString stringWithFormat: @"INSERT INTO %@ VALUES (%@, %@);",
				name, [row[0] description], [row[1] description]]];
		}
		if (!MADCompositionCreateSource(url, statements)) {
			if (outError) *outError = [NSString stringWithFormat: @"source %@", name];
			return nil;
		}
	}

	NSURL *madURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"composed.mad"]];
	MADDocumentStore *store = [MADDocumentStore storeForDocumentURL: madURL];
	NSError *error = nil;
	if (![store openWithError: &error]) { if (outError) *outError = error.description; return nil; }
	RptqStoreContext *context = store.context;
	[context loadAllWithError: NULL];

	RptqObject *(^insert)(NSString *, int64_t) = ^(NSString *entity, int64_t identifier) {
		return [context insertObjectForEntity: entity identifier: identifier];
	};

	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext: context];
	__block int64_t counter = 1000;

	// Every node exposes a set of column keys: a leaf's are `id` and `value`, a
	// composer's are its output keys.  `schemaFieldsByName` maps a column key to the
	// underlying schema field, so a parent's field always resolves to the same schema
	// field its child projected.
	NSMutableDictionary<NSString *, RptqObject *> *queryByName = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, NSArray<NSString *> *> *columnsByName = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, NSDictionary<NSString *, RptqObject *> *> *schemaFieldsByName = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, RptqObject *> *schemaTablesByName = [NSMutableDictionary dictionary];
	NSMutableArray<RptqObject *> *databases = [NSMutableArray array];

	for (NSDictionary *leaf in leaves) {
		NSString *name = leaf[@"name"];
		NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: leaf[@"file"]]];

		RptqObject *database = insert(@"RptqDatabase", counter++);
		[database setValue: @"Sqlite 3" forKey: @"databaseDriverType"];
		RptqObject *credential = insert(@"RptqDatabaseCredentals", counter++);
		[credential setValue: url.lastPathComponent forKey: @"dbname"];
		[credential setValue: url.path forKey: @"host"];
		[database setValue: credential forKey: @"ownedByUser"];

		RptqObject *table = insert(@"RptqDatabaseSchemaTable", counter++);
		[table setValue: name forKey: @"name"];
		RptqObject *idField = insert(@"RptqDatabaseSchemaField", counter++);
		[idField setValue: @"id" forKey: @"name"];
		[idField setValue: @(MADDataTypeInteger) forKey: @"dataType"];
		RptqObject *valueField = insert(@"RptqDatabaseSchemaField", counter++);
		[valueField setValue: @"value" forKey: @"name"];
		[valueField setValue: @(MADDataTypeDouble) forKey: @"dataType"];
		[database setValue: @[ table ] forKey: @"hasTables"];
		[table setValue: @[ idField, valueField ] forKey: @"hasFields"];

		RptqObject *query = insert(@"RptqQuery", counter++);
		[query setValue: name forKey: @"name"];
		[database setValue: @[ query ] forKey: @"hasQueries"];
		RptqObject *queryTable = insert(@"RptqQueryTable", counter++);
		[queryTable setValue: table forKey: @"databaseSchemaTable"];
		[queryTable setValue: query forKey: @"inQuery"];

		NSMutableArray *fields = [NSMutableArray array];
		for (RptqObject *schemaField in @[ idField, valueField ]) {
			RptqObject *field = insert(@"RptqQueryField", counter++);
			[field setValue: schemaField forKey: @"databaseSchemaField"];
			[field setValue: queryTable forKey: @"inQueryTable"];
			[fields addObject: field];
			RptqObject *label = insert(@"RptqDocumentElementLabelDataField", counter++);
			[label setValue: field forKey: @"referencesQueryField"];
		}
		[queryTable setValue: fields forKey: @"hasQueryFields"];

		queryByName[name] = query;
		columnsByName[name] = @[ @"id", @"value" ];
		schemaFieldsByName[name] = @{ @"id": idField, @"value": valueField };
		schemaTablesByName[name] = table;
		[databases addObject: database];
	}

	[document setValue: databases forKey: @"hasDatabaseSchemas"];

	for (NSDictionary *composer in composers) {
		NSString *name = composer[@"name"];
		NSArray<NSString *> *children = composer[@"children"];
		RptqObject *rootQuery = insert(@"RptqQuery", counter++);
		[rootQuery setValue: name forKey: @"name"];
		[rootQuery setValue: databases.firstObject forKey: @"inDatabase"];

		NSMutableDictionary<NSString *, NSDictionary<NSString *, RptqObject *> *> *fieldsByChild = [NSMutableDictionary dictionary];
		NSMutableArray<RptqObject *> *rootTables = [NSMutableArray array];
		for (NSString *childName in children) {
			RptqObject *childQuery = queryByName[childName];
			RptqObject *rootTable = insert(@"RptqQueryTable", counter++);
			[rootTable setValue: rootQuery forKey: @"inQuery"];
			[rootTable setValue: childQuery forKey: @"upstreamQuery"];

			NSDictionary<NSString *, RptqObject *> *childSchema = schemaFieldsByName[childName];
			NSMutableDictionary<NSString *, RptqObject *> *fieldsByCol = [NSMutableDictionary dictionary];
			NSMutableArray *fields = [NSMutableArray array];
			for (NSString *col in columnsByName[childName]) {
				RptqObject *field = insert(@"RptqQueryField", counter++);
				[field setValue: childSchema[col] forKey: @"databaseSchemaField"];
				[field setValue: rootTable forKey: @"inQueryTable"];
				[fields addObject: field];
				fieldsByCol[col] = field;
			}
			[rootTable setValue: fields forKey: @"hasQueryFields"];
			[rootTables addObject: rootTable];
			fieldsByChild[childName] = fieldsByCol;
		}
		// A composer may also list `remoteTables`: leaf schema tables added as remote
		// (non-upstream) tables, to build a node that mixes both kinds for the
		// mixed-node validation test.
		for (NSString *remoteName in composer[@"remoteTables"]) {
			RptqObject *remoteTable = insert(@"RptqQueryTable", counter++);
			[remoteTable setValue: rootQuery forKey: @"inQuery"];
			[remoteTable setValue: schemaTablesByName[remoteName] forKey: @"databaseSchemaTable"];
			RptqObject *remoteField = insert(@"RptqQueryField", counter++);
			[remoteField setValue: schemaFieldsByName[remoteName][@"id"] forKey: @"databaseSchemaField"];
			[remoteField setValue: remoteTable forKey: @"inQueryTable"];
			[remoteTable setValue: @[ remoteField ] forKey: @"hasQueryFields"];
			[rootTables addObject: remoteTable];
		}
		[rootQuery setValue: rootTables forKey: @"hasQueryTables"];

		NSMutableArray *links = [NSMutableArray array];
		for (NSArray *link in composer[@"links"]) {
			RptqObject *leftField = fieldsByChild[link[0]][link[1]];
			RptqObject *rightField = fieldsByChild[link[2]][link[3]];
			RptqObject *ql = insert(@"RptqQueryLinks", counter++);
			[ql setValue: @(MADLinkTypeLeftOuterJoin) forKey: @"type"];
			[ql setValue: leftField forKey: @"hasLeftField"];
			[ql setValue: rightField forKey: @"hasRightField"];
			[ql setValue: rootQuery forKey: @"inQuery"];
			[links addObject: ql];
		}
		[rootQuery setValue: links forKey: @"hasQueryLinks"];

		NSMutableArray<NSString *> *outputColumns = [NSMutableArray array];
		NSMutableDictionary<NSString *, RptqObject *> *outputSchema = [NSMutableDictionary dictionary];
		NSArray *outputs = composer[@"outputs"];
		[outputs enumerateObjectsUsingBlock: ^(NSArray *output, NSUInteger idx, BOOL *stop) {
			NSString *child = output[0], *col = output[1], *outputKey = output[2];
			RptqObject *field = fieldsByChild[child][col];
			[field setValue: outputKey forKey: @"outputKey"];
			[field setValue: @(idx) forKey: @"outputIndex"];
			[outputColumns addObject: outputKey];
			outputSchema[outputKey] = schemaFieldsByName[child][col];
		}];

		queryByName[name] = rootQuery;
		columnsByName[name] = outputColumns;
		schemaFieldsByName[name] = outputSchema;
	}

	[document setValue: queryByName[rootName] forKey: @"rootQuery"];

	if (![context saveComposed: &error]) { if (outError) *outError = error.description; return nil; }
	[store close];
	MADArchiveManager *writer = [[MADArchiveManager alloc] initWithFileWrapperURL: store.gutsURL archiveURL: madURL];
	writer.composed = YES;
	if (![writer archive: YES]) { if (outError) *outError = @"archive"; return nil; }

	MADHeadlessDocument *result = [documentClass documentWithContentsOfURL: madURL error: &error];
	if (result == nil && outError) *outError = error.description;
	return result;
}

static MADHeadlessDocument *MADCompositionGraphDocument(NSString *directory,
														NSArray<NSDictionary *> *leaves,
														NSArray<NSDictionary *> *composers,
														NSString *rootName,
														NSString **outError) {
	return MADCompositionGraphDocumentOfClass(directory, leaves, composers, rootName, [MADHeadlessDocument class], outError);
}

- (void)testComposedCredentialMapPrefersQueryIdentifier {
	NSURL *placeholder = [NSURL fileURLWithPath: [NSTemporaryDirectory() stringByAppendingPathComponent: @"mad-credential-map.mad"]];
	MADHeadlessDocument *document = [[MADHeadlessDocument alloc] initWithFileURL: placeholder];
	MADOperationRefreshComposed *refresh = [[MADOperationRefreshComposed alloc] initWithDocument: document];
	MADCredential *first = [[MADCredential alloc] initWithUsername: @"first" andPassword: @"one"];
	MADCredential *second = [[MADCredential alloc] initWithUsername: @"second" andPassword: @"two"];
	MADCredential *shared = [[MADCredential alloc] initWithUsername: @"shared" andPassword: @"same"];
	MADCredential *fallback = [[MADCredential alloc] initWithUsername: @"fallback" andPassword: @"fb"];
	NSString *connectionString = @"(PostgreSQL)[127.0.0.1:5432]chinook";
	refresh.credentialsByQueryIdentifier = @{ @(10): first, @(11): second };
	refresh.credentialsByConnectionString = @{ connectionString: shared };

	XCTAssertEqualObjects([refresh credentialForQueryIdentifier: 10 connectionString: connectionString fallbackCredential: fallback].username, @"first",
						  @"two query ids sharing one connection string keep different credentials (first)");
	XCTAssertEqualObjects([refresh credentialForQueryIdentifier: 11 connectionString: connectionString fallbackCredential: fallback].username, @"second",
						  @"two query ids sharing one connection string keep different credentials (second)");
	XCTAssertEqualObjects([refresh credentialForQueryIdentifier: 12 connectionString: connectionString fallbackCredential: fallback].username, @"shared",
						  @"a query not in the id map falls back to the connection-string entry");
	XCTAssertEqualObjects([refresh credentialForQueryIdentifier: 12 connectionString: @"(MySQL)[host:3306]other" fallbackCredential: fallback].username, @"fallback",
						  @"a query with no map entry falls back to the single credential");
}

- (void)testComposedRefreshUsesPerSourceCredentialsAndNamesTheFailingSource {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSArray *leaves = @[
		@{ @"name": @"a", @"file": @"a.sqlite", @"rows": @[ @[@1, @10] ] },
		@{ @"name": @"b", @"file": @"b.sqlite", @"rows": @[ @[@1, @20] ] },
	];
	NSArray *composers = @[
		@{ @"name": @"root", @"children": @[ @"a", @"b" ],
		   @"links": @[ @[ @"a", @"id", @"b", @"id" ] ],
		   @"outputs": @[ @[ @"a", @"id", @"a_id" ], @[ @"b", @"value", @"b_value" ] ] },
	];

	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionGraphDocument(directory, leaves, composers, @"root", &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	NSDictionary<NSString *, MADCredential *> *legacy = MADCompositionCredentialsMap(document);
	XCTAssertEqual(legacy.count, (NSUInteger)2);
	XCTAssertEqual(MADCompositionRunRefreshWithCredentials(document, legacy).errors.count, (NSUInteger)0,
				   @"the connection-string credential map still refreshes the composition");

	NSDictionary<NSNumber *, MADCredential *> *credentials = MADCompositionCredentialsByQueryIdentifier(document);
	XCTAssertEqual(credentials.count, (NSUInteger)2);

	MADOperationRefreshComposed *refresh = MADCompositionRunRefreshWithQueryCredentials(document, credentials);
	XCTAssertEqual(refresh.errors.count, (NSUInteger)0, @"%@", refresh.errors.firstObject);
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)1);

	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	int64_t bIdentifier = 0;
	RptqDatabaseCredentals *bCredentialRow = nil;
	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		for (RptqQuery *query in database.hasQueries) {
			if ([query.name isEqualToString: @"b"]) {
				bIdentifier = query.identifier;
				bCredentialRow = query.inDatabase.ownedByUser;
			}
		}
	}
	XCTAssertNotEqual(bIdentifier, 0);
	XCTAssertNotNil(bCredentialRow);

	bCredentialRow.host = @"/no-such-directory/ghost.sqlite";
	bCredentialRow.dbname = @"ghost.sqlite";
	[document.storeContext saveComposed: NULL];
	MADOperationRefreshComposed *failed = MADCompositionRunRefreshWithQueryCredentials(document, credentials);
	XCTAssertEqual(failed.errors.count, (NSUInteger)1);
	NSError *sourceError = failed.errors.firstObject;
	XCTAssertEqualObjects(sourceError.userInfo[MADOperationRefreshSourceNameKey], @"b");
	XCTAssertEqual([sourceError.userInfo[MADOperationRefreshSourceQueryIdentifierKey] longLongValue], bIdentifier);
	XCTAssertTrue([sourceError.userInfo[MADOperationRefreshSourceConnectionStringKey] containsString: @"ghost.sqlite"]);
}

- (void)testComposedRefreshClosesAndReopensSqliteSources {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSArray *leaves = @[
		@{ @"name": @"a", @"file": @"a.sqlite", @"rows": @[ @[@1, @10] ] },
		@{ @"name": @"b", @"file": @"b.sqlite", @"rows": @[ @[@1, @20] ] },
	];
	NSArray *composers = @[
		@{ @"name": @"root", @"children": @[ @"a", @"b" ],
		   @"links": @[ @[ @"a", @"id", @"b", @"id" ] ],
		   @"outputs": @[ @[ @"a", @"id", @"a_id" ], @[ @"b", @"value", @"b_value" ] ] },
	];

	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionGraphDocument(directory, leaves, composers, @"root", &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	XCTAssertEqual(MADCompositionRunRefresh(document).errors.count, (NSUInteger)0);
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)1);

	NSString *bPath = [directory stringByAppendingPathComponent: @"b.sqlite"];
	int removeResult = MADCompositionDeleteFile(bPath);
	XCTAssertEqual(removeResult, 0,
				   @"the refreshed source file is closed and can be removed (result %d)", removeResult);
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath: bPath]);

	NSURL *bURL = [NSURL fileURLWithPath: bPath];

	XCTAssertTrue(MADCompositionCreateSource(bURL, @[ @"CREATE TABLE b (id INTEGER, value REAL);",
													 @"INSERT INTO b VALUES (1, 20);"]));
	MADOperationRefreshComposed *again = MADCompositionRunRefresh(document);
	XCTAssertEqual(again.errors.count, (NSUInteger)0, @"%@", again.errors.firstObject);
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)1);
}

- (void)testComposedThreeLeafRootJoinsAllThree {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSArray *leaves = @[
		@{ @"name": @"a", @"file": @"a.sqlite", @"rows": @[ @[@1, @10], @[@2, @20] ] },
		@{ @"name": @"b", @"file": @"b.sqlite", @"rows": @[ @[@1, @100], @[@2, @200] ] },
		@{ @"name": @"c", @"file": @"c.sqlite", @"rows": @[ @[@1, @1000] ] },
	];
	NSArray *composers = @[
		@{ @"name": @"root", @"children": @[ @"a", @"b", @"c" ],
		   @"links": @[ @[ @"a", @"id", @"b", @"id" ], @[ @"b", @"id", @"c", @"id" ] ],
		   @"outputs": @[ @[ @"a", @"id", @"a_id" ], @[ @"a", @"value", @"a_value" ],
						  @[ @"b", @"value", @"b_value" ], @[ @"c", @"value", @"c_value" ] ] },
	];

	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionGraphDocument(directory, leaves, composers, @"root", &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	MADOperationRefreshComposed *refresh = MADCompositionRunRefresh(document);
	XCTAssertEqual(refresh.errors.count, (NSUInteger)0, @"%@", refresh.errors.firstObject);
	XCTAssertEqualObjects(document.currentResult.columnKeys, (@[ @"a_id", @"a_value", @"b_value", @"c_value" ]));
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)2);

	MADDataTableFast *table = document.dataTable;
	XCTAssertEqual(MADCompositionValue(table, 1, @"a_id"), 1.0);
	XCTAssertEqual(MADCompositionValue(table, 1, @"a_value"), 10.0);
	XCTAssertEqual(MADCompositionValue(table, 1, @"b_value"), 100.0);
	XCTAssertEqual(MADCompositionValue(table, 1, @"c_value"), 1000.0);
	XCTAssertEqual(MADCompositionValue(table, 2, @"a_id"), 2.0);
	XCTAssertEqual(MADCompositionValue(table, 2, @"a_value"), 20.0);
	XCTAssertEqual(MADCompositionValue(table, 2, @"b_value"), 200.0);
	XCTAssertTrue(isnan(MADCompositionValue(table, 2, @"c_value")));
}

- (void)testComposedNestedComposerRunsChildrenBeforeParents {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSArray *leaves = @[
		@{ @"name": @"A", @"file": @"a.sqlite", @"rows": @[ @[@1, @10] ] },
		@{ @"name": @"B", @"file": @"b.sqlite", @"rows": @[ @[@1, @20] ] },
		@{ @"name": @"R1", @"file": @"r1.sqlite", @"rows": @[ @[@1, @30] ] },
		@{ @"name": @"D", @"file": @"d.sqlite", @"rows": @[ @[@1, @40] ] },
		@{ @"name": @"R2", @"file": @"r2.sqlite", @"rows": @[ @[@1, @50] ] },
	];
	NSArray *composers = @[
		@{ @"name": @"C1", @"children": @[ @"A", @"B", @"R1" ],
		   @"links": @[], @"outputs": @[ @[ @"A", @"id", @"a_id" ] ] },
		@{ @"name": @"C2", @"children": @[ @"C1", @"D", @"R2" ],
		   @"links": @[], @"outputs": @[ @[ @"C1", @"a_id", @"c1_id" ], @[ @"D", @"value", @"d_value" ] ] },
	];

	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionGraphDocument(directory, leaves, composers, @"C2", &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	MADOperationRefreshComposed *refresh = MADCompositionRunRefresh(document);
	XCTAssertEqual(refresh.errors.count, (NSUInteger)0, @"%@", refresh.errors.firstObject);

	NSArray<NSString *> *order = refresh.executedNodeNames;
	XCTAssertEqual(order.count, (NSUInteger)7);
	XCTAssertEqualObjects(order.lastObject, @"C2");
	NSUInteger indexOfC1 = [order indexOfObject: @"C1"];
	XCTAssertLessThan([order indexOfObject: @"A"], indexOfC1);
	XCTAssertLessThan([order indexOfObject: @"B"], indexOfC1);
	XCTAssertLessThan([order indexOfObject: @"R1"], indexOfC1);
	XCTAssertLessThan(indexOfC1, [order indexOfObject: @"C2"]);
	XCTAssertLessThan([order indexOfObject: @"D"], [order indexOfObject: @"C2"]);
	XCTAssertLessThan([order indexOfObject: @"R2"], [order indexOfObject: @"C2"]);
}

- (void)testComposedSharedChildRunsOnce {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSArray *leaves = @[
		@{ @"name": @"A", @"file": @"a.sqlite", @"rows": @[ @[@1, @10] ] },
		@{ @"name": @"B", @"file": @"b.sqlite", @"rows": @[ @[@1, @20] ] },
	];
	// A is a child of both C1 and C2 (a diamond); it must run once.
	NSArray *composers = @[
		@{ @"name": @"C1", @"children": @[ @"A", @"B" ],
		   @"links": @[], @"outputs": @[ @[ @"A", @"id", @"a_id" ] ] },
		@{ @"name": @"C2", @"children": @[ @"C1", @"A" ],
		   @"links": @[], @"outputs": @[ @[ @"C1", @"a_id", @"c1_id" ], @[ @"A", @"value", @"a_value" ] ] },
	];

	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionGraphDocument(directory, leaves, composers, @"C2", &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	MADOperationRefreshComposed *refresh = MADCompositionRunRefresh(document);
	XCTAssertEqual(refresh.errors.count, (NSUInteger)0, @"%@", refresh.errors.firstObject);

	NSArray<NSString *> *order = refresh.executedNodeNames;
	NSArray<NSString *> *matches = [order filteredArrayUsingPredicate: [NSPredicate predicateWithFormat: @"self == %@", @"A"]];
	XCTAssertEqual(matches.count, (NSUInteger)1, @"the shared child runs once, not once per parent");
	XCTAssertEqualObjects(order.lastObject, @"C2");
}

- (void)testComposedRootWithMoreThanTenChildrenIsRejected {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];

	NSMutableArray<NSDictionary *> *leaves = [NSMutableArray array];
	NSMutableArray<NSString *> *children = [NSMutableArray array];
	NSMutableArray<NSArray *> *outputs = [NSMutableArray array];
	for (NSUInteger i = 0; i < 11; i++) {
		NSString *name = [NSString stringWithFormat: @"leaf%lu", (unsigned long)i];
		[leaves addObject: @{ @"name": name, @"file": [name stringByAppendingString: @".sqlite"], @"rows": @[ @[@1, @10] ] }];
		[children addObject: name];
		[outputs addObject: @[ name, @"id", [name stringByAppendingString: @"_id"] ]];
	}
	NSArray *composers = @[ @{ @"name": @"root", @"children": children, @"links": @[], @"outputs": outputs } ];

	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionGraphDocument(directory, leaves, composers, @"root", &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	NSError *error = nil;
	XCTAssertFalse([model validateCompositionGraphWithError: &error], @"more than ten direct children is a design-time error");
	XCTAssertNotNil(error);
	XCTAssertTrue([error.localizedDescription containsString: @"root"], @"the error names the offending node");
}

- (void)testComposedMixedNodeIsRejected {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSArray *leaves = @[ @{ @"name": @"a", @"file": @"a.sqlite", @"rows": @[ @[@1, @10] ] } ];
	NSArray *composers = @[ @{ @"name": @"root", @"children": @[ @"a" ], @"links": @[], @"outputs": @[ @[ @"a", @"id", @"a_id" ] ], @"remoteTables": @[ @"a" ] } ];

	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionGraphDocument(directory, leaves, composers, @"root", &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	NSError *error = nil;
	XCTAssertFalse([model validateCompositionGraphWithError: &error], @"a node that mixes remote and upstream tables is a design-time error");
	XCTAssertNotNil(error);
	XCTAssertTrue([error.localizedDescription containsString: @"root"], @"the error names the offending node");
}

#pragma mark - Cache ownership (P1)

static NSArray<NSString *> *MADCompositionMaddbFiles(MADHeadlessDocument *document) {
	NSURL *directory = document.cachedFilesDirectory;
	NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath: directory.path error: NULL];
	NSMutableArray<NSString *> *maddb = [NSMutableArray array];
	for (NSString *name in names) {
		if ([name.pathExtension isEqualToString: @"maddb"]) {
			[maddb addObject: [directory URLByAppendingPathComponent: name].path];
		}
	}
	return maddb;
}

- (void)testTwoSameNamedDocumentsInDifferentFoldersKeepSeparateCaches {
	NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent: [NSUUID UUID].UUIDString];
	[[NSFileManager defaultManager] createDirectoryAtPath: root withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *dbA = [NSURL fileURLWithPath: [root stringByAppendingPathComponent: @"a.sqlite"]];
	NSURL *dbB = [NSURL fileURLWithPath: [root stringByAppendingPathComponent: @"b.sqlite"]];

	XCTAssertTrue(MADCompositionCreateSource(dbA, @[
		@"CREATE TABLE invoices (invoice_id INTEGER, amount REAL, note TEXT);",
		@"INSERT INTO invoices VALUES (1, 100.0, 'first');",
		@"INSERT INTO invoices VALUES (2, 200.0, 'second');",
		@"INSERT INTO invoices VALUES (3, 300.0, 'third');"]));
	XCTAssertTrue(MADCompositionCreateSource(dbB, @[
		@"CREATE TABLE invoices (invoice_id INTEGER, amount REAL, note TEXT);",
		@"INSERT INTO invoices VALUES (1, 100.0, 'first');",
		@"INSERT INTO invoices VALUES (2, 200.0, 'second');",
		@"INSERT INTO invoices VALUES (3, 300.0, 'third');",
		@"INSERT INTO invoices VALUES (4, 400.0, 'fourth');",
		@"INSERT INTO invoices VALUES (5, 500.0, 'fifth');"]));

	// Two documents that share one basename; their caches used to collide on it.
	NSString *errorDescription = nil;
	MADHeadlessDocument *a = MADCompositionDocument(@"SharedName.mad", dbA, @"invoices", @[@"invoice_id", @"amount"], &errorDescription);
	XCTAssertNotNil(a, @"%@", errorDescription);
	XCTAssertEqual(a.currentResult.numberOfRows, (NSUInteger)3);
	NSURL *aURL = a.fileURL;
	NSString *aRowPath = a.currentResult.rowDatabaseURL.path;
	a = nil;

	MADHeadlessDocument *b = MADCompositionDocument(@"SharedName.mad", dbB, @"invoices", @[@"invoice_id", @"amount"], &errorDescription);
	XCTAssertNotNil(b, @"%@", errorDescription);
	XCTAssertEqual(b.currentResult.numberOfRows, (NSUInteger)5);
	NSURL *bURL = b.fileURL;
	NSString *bRowPath = b.currentResult.rowDatabaseURL.path;
	b = nil;

	XCTAssertNotEqualObjects(aRowPath, bRowPath, @"same-named documents in different folders keep separate row files");

	// Reopen each through the normal cache-loading path, without refreshing.
	MADHeadlessDocument *reopenedA = [MADHeadlessDocument documentWithContentsOfURL: aURL error: &errorDescription];
	XCTAssertNotNil(reopenedA, @"%@", errorDescription);
	[reopenedA resetCache];
	XCTAssertEqual(reopenedA.currentResult.numberOfRows, (NSUInteger)3, @"A reads its own rows, not B's");

	MADHeadlessDocument *reopenedB = [MADHeadlessDocument documentWithContentsOfURL: bURL error: &errorDescription];
	XCTAssertNotNil(reopenedB, @"%@", errorDescription);
	[reopenedB resetCache];
	XCTAssertEqual(reopenedB.currentResult.numberOfRows, (NSUInteger)5, @"B reads its own rows, not A's");
}

- (void)testSaveAsCopyRefreshDoesNotChangeTheOriginal {
	NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent: [NSUUID UUID].UUIDString];
	[[NSFileManager defaultManager] createDirectoryAtPath: root withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *db = [NSURL fileURLWithPath: [root stringByAppendingPathComponent: @"a.sqlite"]];
	XCTAssertTrue(MADCompositionCreateSource(db, @[
		@"CREATE TABLE invoices (invoice_id INTEGER, amount REAL, note TEXT);",
		@"INSERT INTO invoices VALUES (1, 100.0, 'first');",
		@"INSERT INTO invoices VALUES (2, 200.0, 'second');",
		@"INSERT INTO invoices VALUES (3, 300.0, 'third');"]));

	NSString *errorDescription = nil;
	MADHeadlessDocument *a = MADCompositionDocument(@"SharedName.mad", db, @"invoices", @[@"invoice_id", @"amount"], &errorDescription);
	XCTAssertNotNil(a, @"%@", errorDescription);
	XCTAssertEqual(a.currentResult.numberOfRows, (NSUInteger)3);
	NSURL *aURL = a.fileURL;

	// Save As into a second folder under the same name.
	NSURL *saveAsDirectory = [NSURL fileURLWithPath: [NSTemporaryDirectory() stringByAppendingPathComponent: [NSUUID UUID].UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtURL: saveAsDirectory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *docB = [saveAsDirectory URLByAppendingPathComponent: @"SharedName.mad"];
	NSError *error = nil;
	XCTAssertTrue([a writeToURL: docB reproducible: NO error: &error], @"%@", error);
	a = nil;

	// Open the copy and refresh it to a different, zero-row result.
	MADHeadlessDocument *b = [MADHeadlessDocument documentWithContentsOfURL: docB error: &errorDescription];
	XCTAssertNotNil(b, @"%@", errorDescription);
	RptqQueryPredicate *predicate = MADReportExporterAddImpossiblePredicate(b);
	XCTAssertNotNil(predicate);
	XCTAssertTrue(MADReportExporterRefreshDocument(b, &error), @"%@", error);
	XCTAssertEqual(b.currentResult.numberOfRows, (NSUInteger)0);
	b = nil;

	// The original still reopens to its own rows.
	MADHeadlessDocument *reopenedA = [MADHeadlessDocument documentWithContentsOfURL: aURL error: &errorDescription];
	XCTAssertNotNil(reopenedA, @"%@", errorDescription);
	[reopenedA resetCache];
	XCTAssertEqual(reopenedA.currentResult.numberOfRows, (NSUInteger)3, @"refreshing the copy cannot change what the original reopens");
}

#pragma mark - One render snapshot (P2)

static MADPublishingExportDocument *MADPublishingExportNewDocument(void) {
	MADReportExporterInstallSampleDatabase();
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [NSUUID UUID].UUIDString];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSString *name = [NSString stringWithFormat: @"publishing-%@.mad", [NSUUID UUID].UUIDString];
	NSURL *copy = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: name]];
	NSError *error = nil;
	if (![[NSFileManager defaultManager] copyItemAtURL: [NSURL fileURLWithPath: MADReportExporterFixturePath()] toURL: copy error: &error]) return nil;
	return (MADPublishingExportDocument *)[MADPublishingExportDocument documentWithContentsOfURL: copy error: &error];
}

- (void)testJSONReportExportUsesOneGenerationAcrossAPublish {
	MADPublishingExportDocument *document = MADPublishingExportNewDocument();
	XCTAssertNotNil(document, @"the London fixture could not be copied and opened");
	if (document == nil) return;

	NSError *error = nil;
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)76);

	id <MADReportExporting> cleanExporter = [[MADReportExporterJSONReport alloc] init];
	NSURL *cleanURL = MADReportExporterOutputURL(@"clean.json");
	XCTAssertTrue([cleanExporter exportDocument: document toURL: cleanURL options: 0 error: &error], @"%@", error);
	NSData *cleanData = [NSData dataWithContentsOfURL: cleanURL];
	XCTAssertNotNil(cleanData);

	// Publish a zero-row B after the export source captured A and wrote A's rows but
	// before the page walk formats.  The rows and the pages must both stay A.
	document.publishOnNextFormat = YES;
	id <MADReportExporting> crossingExporter = [[MADReportExporterJSONReport alloc] init];
	NSURL *crossingURL = MADReportExporterOutputURL(@"crossing.json");
	XCTAssertTrue([crossingExporter exportDocument: document toURL: crossingURL options: 0 error: &error], @"%@", error);
	NSData *crossingData = [NSData dataWithContentsOfURL: crossingURL];
	XCTAssertNotNil(crossingData);

	XCTAssertEqualObjects(crossingData, cleanData, @"the export's rows and pages describe one generation (A)");
}

/// Preparing a root render pins and sorts one published generation before the format
/// call.  A publish that lands inside -format must not replace that snapshot, and a
/// later render must pick up the new current generation rather than the old pin.
- (void)testRootRenderPreparationPinsOneGenerationAcrossAPublish {
	MADPublishingExportDocument *document = MADPublishingExportNewDocument();
	XCTAssertNotNil(document, @"the London fixture could not be copied and opened");
	if (document == nil) return;

	NSError *error = nil;
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)76);
	[MADReportPageBuilder prepareDocumentForRender: document];
	NSDictionary *firstA = [document dataForRowReportFirst];
	XCTAssertNotNil(firstA, @"A's first detail row is readable");

	document.publishOnNextFormat = YES;
	[MADReportPageBuilder prepareDocumentForRender: document];

	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)0, @"B is published");
	XCTAssertGreaterThan(document.reportFormatter.numberOfPages, (NSUInteger)0, @"the prepared pass kept A's pages");
	XCTAssertEqualObjects([document dataForRowReportFirst], firstA, @"the prepared pass reads A's rows, not B's");

	[MADReportPageBuilder prepareDocumentForRender: document];
	XCTAssertNil([document dataForRowReportFirst], @"the next render pins B");
}

#pragma mark - Staged-file cleanup (P3)

- (void)testFailedRefreshLeavesNoStagedFilesAndRetrySucceeds {
	MADFailingPublicationDocument *document = MADReportExporterNewPublicationDocument();
	XCTAssertNotNil(document);
	if (document == nil) return;

	NSError *error = nil;
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
	MADDataResult *a = document.currentResult;
	XCTAssertNotNil(a);
	NSString *aIdentifier = a.identifier;
	NSString *aRowPath = a.rowDatabaseURL.path;

	// The baseline set of row files: the live table's (empty) file plus A's.  A
	// failed refresh must add nothing to it.
	NSArray<NSString *> *maddbBefore = MADCompositionMaddbFiles(document);

	// Force a failed publish: the staged generation must be discarded, leaving A.
	RptqQueryPredicate *predicate = MADReportExporterAddImpossiblePredicate(document);
	XCTAssertNotNil(predicate);
	document.failPublication = YES;
	error = nil;
	XCTAssertFalse(MADReportExporterRefreshDocument(document, &error), @"the forced publication must fail");
	XCTAssertNotNil(error);
	document.failPublication = NO;

	XCTAssertEqualObjects(document.currentResult.identifier, aIdentifier, @"A stays published");
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath: aRowPath], @"A's row file is intact");

	// No staged row file leaked: the discard removed B with its handles closed.
	NSArray<NSString *> *maddbAfter = MADCompositionMaddbFiles(document);
	XCTAssertEqualObjects([maddbAfter sortedArrayUsingSelector: @selector(compare:)],
						  [maddbBefore sortedArrayUsingSelector: @selector(compare:)],
						  @"the staged row file was removed");

	// A retry succeeds.
	MADReportExporterRemovePredicate(document, predicate);
	error = nil;
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)76);
}

#pragma mark - Per-node results and node-scoped export (node-as-report)

/// A nested composition -- two leaves (A, B), an intermediate composer (C1) joining
/// them, and a root (C2) over C1 -- reopened and refreshed, so every non-root node
/// has a retained result in `nodeResults`.
static MADHeadlessDocument *MADNestedCompositionRefreshedDocument(NSString **outError) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSArray *leaves = @[
		@{ @"name": @"A", @"file": @"a.sqlite", @"rows": @[ @[@1, @10], @[@2, @20] ] },
		@{ @"name": @"B", @"file": @"b.sqlite", @"rows": @[ @[@1, @100] ] },
	];
	NSArray *composers = @[
		@{ @"name": @"C1", @"children": @[ @"A", @"B" ],
		   @"links": @[ @[ @"A", @"id", @"B", @"id" ] ],
		   @"outputs": @[ @[ @"A", @"id", @"a_id" ], @[ @"B", @"value", @"b_value" ] ] },
		@{ @"name": @"C2", @"children": @[ @"C1" ],
		   @"links": @[],
		   @"outputs": @[ @[ @"C1", @"a_id", @"c1_id" ] ] },
	];

	MADHeadlessDocument *document = MADCompositionGraphDocument(directory, leaves, composers, @"C2", outError);
	if (document == nil) return nil;
	MADOperationRefreshComposed *refresh = MADCompositionRunRefresh(document);
	if (refresh.errors.count > 0) {
		if (outError) *outError = refresh.errors.firstObject.description;
		return nil;
	}
	return document;
}

/// A successful composed refresh retains every non-root node's materialized table,
/// keyed by query identifier, while the root stays the document's current result.
- (void)testComposedRefreshRetainsNodeResults {
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADNestedCompositionRefreshedDocument(&errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	XCTAssertEqual(document.nodeResults.count, (NSUInteger)3);
	for (NSString *name in @[ @"A", @"B", @"C1" ]) {
		RptqQuery *query = MADCompositionQueryNamed(model, name);
		XCTAssertNotNil(query);
		MADDataResult *result = document.nodeResults[@(query.identifier)];
		XCTAssertNotNil(result, @"node %@ retained its result", name);
	}

	// The root is not in the map; its result is the document's current result.
	XCTAssertNil(document.nodeResults[@(model.rootQuery.identifier)]);
	XCTAssertNotNil(document.currentResult);
	XCTAssertEqualObjects(document.currentResult.columnKeys, (@[ @"c1_id" ]));
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)2);
}

/// A second refresh publishes a new generation: the node-result reads the new rows,
/// not the ones the previous publish retained.
- (void)testNodeResultReadsOneGenerationAcrossAPublish {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSArray *leaves = @[ @{ @"name": @"A", @"file": @"a.sqlite", @"rows": @[ @[@1, @10], @[@2, @20] ] } ];
	NSArray *composers = @[
		@{ @"name": @"root", @"children": @[ @"A" ], @"links": @[],
		   @"outputs": @[ @[ @"A", @"id", @"a_id" ], @[ @"A", @"value", @"a_value" ] ] },
	];
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionGraphDocument(directory, leaves, composers, @"root", &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	XCTAssertEqual(MADCompositionRunRefresh(document).errors.count, (NSUInteger)0);

	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	RptqQuery *leafA = MADCompositionQueryNamed(model, @"A");
	MADDataResult *first = document.nodeResults[@(leafA.identifier)];
	XCTAssertNotNil(first);
	XCTAssertEqual(first.numberOfRows, (NSUInteger)2);

	// Grow the leaf's source and refresh again: the retained result advances.
	NSURL *aURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"a.sqlite"]];
	XCTAssertTrue(MADCompositionCreateSource(aURL, @[ @"INSERT INTO A VALUES (3, 30);" ]));
	XCTAssertEqual(MADCompositionRunRefresh(document).errors.count, (NSUInteger)0);

	MADDataResult *second = document.nodeResults[@(leafA.identifier)];
	XCTAssertNotNil(second);
	XCTAssertEqual(second.numberOfRows, (NSUInteger)3, @"the node-result reads the new generation");
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)3, @"the root's rows advance too");
}

/// A failed leaf refresh leaves the previous complete node results in place: the
/// failed walk never publishes, so the map a prior refresh retained is untouched.
- (void)testFailedLeafKeepsPreviousNodeResults {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSArray *leaves = @[
		@{ @"name": @"A", @"file": @"a.sqlite", @"rows": @[ @[@1, @10] ] },
		@{ @"name": @"B", @"file": @"b.sqlite", @"rows": @[ @[@1, @100] ] },
	];
	NSArray *composers = @[
		@{ @"name": @"root", @"children": @[ @"A", @"B" ], @"links": @[],
		   @"outputs": @[ @[ @"A", @"id", @"a_id" ], @[ @"B", @"value", @"b_value" ] ] },
	];
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionGraphDocument(directory, leaves, composers, @"root", &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	XCTAssertEqual(MADCompositionRunRefresh(document).errors.count, (NSUInteger)0);

	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	RptqQuery *leafA = MADCompositionQueryNamed(model, @"A");
	MADDataResult *aResult = document.nodeResults[@(leafA.identifier)];
	XCTAssertNotNil(aResult);

	// Drop leaf B's source: the next refresh fails at B, before any publish.
	NSURL *bURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"b.sqlite"]];
	XCTAssertTrue([[NSFileManager defaultManager] removeItemAtURL: bURL error: NULL]);
	MADOperationRefreshComposed *failed = MADCompositionRunRefresh(document);
	XCTAssertGreaterThan(failed.errors.count, (NSUInteger)0, @"the dropped leaf fails the refresh");

	// The previous complete results survive: A's retained rows are unchanged.
	MADDataResult *aAfter = document.nodeResults[@(leafA.identifier)];
	XCTAssertEqualObjects(aAfter, aResult, @"the prior node result is retained");
	XCTAssertEqual(aAfter.numberOfRows, (NSUInteger)1);
}

/// Removing both leaf source files when the first composing node begins proves the
/// parent joins the materialized child results only; a later refresh with the
/// sources still missing fails without disturbing the published generation.
- (void)testComposedRefreshUsesMaterializedChildrenAfterSourcesAreGone {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSArray *leaves = @[
		@{ @"name": @"A", @"file": @"a.sqlite", @"rows": @[ @[@1, @10], @[@2, @20] ] },
		@{ @"name": @"B", @"file": @"b.sqlite", @"rows": @[ @[@1, @100], @[@2, @200] ] },
	];
	NSArray *composers = @[
		@{ @"name": @"root", @"children": @[ @"A", @"B" ],
		   @"links": @[ @[ @"A", @"id", @"B", @"id" ] ],
		   @"outputs": @[ @[ @"A", @"id", @"a_id" ], @[ @"A", @"value", @"a_value" ],
						  @[ @"B", @"value", @"b_value" ] ] },
	];
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionGraphDocument(directory, leaves, composers, @"root", &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	NSURL *aURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"a.sqlite"]];
	NSURL *bURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"b.sqlite"]];
	BOOL installed = MADCompositionInstallSourceDeleteHook(aURL, bURL);
	XCTAssertTrue(installed, @"the composing-node hook installed");
	MADOperationRefreshComposed *refresh = nil;
	@try {
		refresh = MADCompositionRunRefresh(document);
	} @finally {
		MADCompositionRemoveSourceDeleteHook();
	}
	XCTAssertTrue(MADCompositionHookFired, @"the hook ran when the first composing node began");
	XCTAssertNotNil(refresh);
	XCTAssertEqual(refresh.errors.count, (NSUInteger)0, @"%@", refresh.errors.firstObject);

	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath: aURL.path], @"source A is gone before composing");
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath: bURL.path], @"source B is gone before composing");
	sqlite3 *directDatabase = NULL;
	int directOpen = sqlite3_open_v2(aURL.path.UTF8String, &directDatabase, SQLITE_OPEN_READONLY, NULL);
	if (directDatabase != NULL) sqlite3_close(directDatabase);
	XCTAssertNotEqual(directOpen, SQLITE_OK, @"a direct sqlite3 open of the removed source fails");
	MADDatabaseConnectionSqlite3 *directConnection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl: aURL];
	MADDatabaseSqlite3 *directDriver = [[MADDatabaseSqlite3 alloc] init];
	directDriver.databaseConnection = directConnection;
	NSError *connectError = nil;
	id directHandle = [directDriver connectWithConnection: directConnection credentals: nil connectionError: &connectError];
	XCTAssertNil(directHandle, @"the SQLite driver refuses the removed source");
	XCTAssertNotNil(connectError, @"the driver reports the missing source");
	[directDriver closeConnection: nil];

	XCTAssertNotNil(document.currentResult, @"the root result is published");
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)2);
	XCTAssertEqualObjects(document.currentResult.columnKeys, (@[ @"a_id", @"a_value", @"b_value" ]));
	MADDataTableFast *table = document.dataTable;
	XCTAssertEqual(MADCompositionValue(table, 1, @"a_id"), 1.0);
	XCTAssertEqual(MADCompositionValue(table, 1, @"a_value"), 10.0);
	XCTAssertEqual(MADCompositionValue(table, 1, @"b_value"), 100.0);
	XCTAssertEqual(MADCompositionValue(table, 2, @"a_id"), 2.0);
	XCTAssertEqual(MADCompositionValue(table, 2, @"a_value"), 20.0);
	XCTAssertEqual(MADCompositionValue(table, 2, @"b_value"), 200.0);

	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	RptqQuery *leafA = MADCompositionQueryNamed(model, @"A");
	RptqQuery *leafB = MADCompositionQueryNamed(model, @"B");
	XCTAssertNotNil(leafA);
	XCTAssertNotNil(leafB);
	XCTAssertEqual(document.nodeResults.count, (NSUInteger)2);
	MADDataResult *aResult = document.nodeResults[@(leafA.identifier)];
	MADDataResult *bResult = document.nodeResults[@(leafB.identifier)];
	XCTAssertNotNil(aResult);
	XCTAssertNotNil(bResult);
	XCTAssertEqual(aResult.numberOfRows, (NSUInteger)2);
	XCTAssertEqual(bResult.numberOfRows, (NSUInteger)2);
	XCTAssertFalse(MADCompositionHasComposerScratch(document), @"the composer scratch file is removed");

	NSArray<NSString *> *entriesBeforeFailure = MADCompositionCacheEntries(document);
	NSString *rootIdentifier = document.currentResult.identifier;
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath: document.currentResult.rowDatabaseURL.path]);
	MADOperationRefreshComposed *failed = MADCompositionRunRefresh(document);
	XCTAssertGreaterThan(failed.errors.count, (NSUInteger)0, @"the later refresh fails with the removed sources");
	XCTAssertEqualObjects(document.currentResult.identifier, rootIdentifier, @"the previous root generation survives");
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)2);
	XCTAssertEqualObjects(document.currentResult.columnKeys, (@[ @"a_id", @"a_value", @"b_value" ]));
	XCTAssertTrue(document.nodeResults[@(leafA.identifier)] == aResult, @"the previous A node result survives");
	XCTAssertTrue(document.nodeResults[@(leafB.identifier)] == bResult, @"the previous B node result survives");
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath: aResult.rowDatabaseURL.path]);
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath: bResult.rowDatabaseURL.path]);
	XCTAssertFalse(MADCompositionHasComposerScratch(document), @"the failed refresh leaves no composer scratch");
	NSSet<NSString *> *beforeSet = [NSSet setWithArray: entriesBeforeFailure];
	for (NSString *name in MADCompositionCacheEntries(document)) {
		XCTAssertTrue([beforeSet containsObject: name], @"the failed refresh created no new cache file: %@", name);
	}
}

/// `MADReportExportSource sourceWithDocument:query:` reads a leaf's and a composing
/// child's retained result, not the root's.
- (void)testNodeResultExportSourceReadsLeafAndComposingChild {
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADNestedCompositionRefreshedDocument(&errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	RptqQuery *leafA = MADCompositionQueryNamed(model, @"A");
	RptqQuery *composer = MADCompositionQueryNamed(model, @"C1");

	NSError *error = nil;
	MADReportExportSource *leafSource = [MADReportExportSource sourceWithDocument: document query: leafA error: &error];
	XCTAssertNotNil(leafSource, @"%@", error);
	XCTAssertEqual(leafSource.numberOfRows, (NSUInteger)2);
	XCTAssertEqual(leafSource.columnKeys.count, (NSUInteger)2);

	MADReportExportSource *composerSource = [MADReportExportSource sourceWithDocument: document query: composer error: &error];
	XCTAssertNotNil(composerSource, @"%@", error);
	XCTAssertEqual(composerSource.numberOfRows, (NSUInteger)2);
	XCTAssertEqual(composerSource.columnKeys.count, (NSUInteger)2);
	XCTAssertTrue([composerSource.columnKeys containsObject: @"a_id"], @"%@", composerSource.columnKeys);
	XCTAssertTrue([composerSource.columnKeys containsObject: @"b_value"], @"%@", composerSource.columnKeys);
}

/// A node (leaf or composing child) exports as JSON through the query-scoped seam,
/// and the bytes name the node's own columns rather than the root's.
- (void)testLeafAndComposingChildJSONExport {
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADNestedCompositionRefreshedDocument(&errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	RptqQuery *leafA = MADCompositionQueryNamed(model, @"A");
	RptqQuery *composer = MADCompositionQueryNamed(model, @"C1");

	MADReportExporterJSON *exporter = [[MADReportExporterJSON alloc] init];
	NSError *error = nil;
	NSURL *leafURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"leaf.json"]];
	XCTAssertTrue([exporter exportDocument: document query: leafA toURL: leafURL options: MADReportExportOptionsNone error: &error], @"%@", error);
	NSURL *composerURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"composer.json"]];
	error = nil;
	XCTAssertTrue([exporter exportDocument: document query: composer toURL: composerURL options: MADReportExportOptionsNone error: &error], @"%@", error);

	NSData *leafData = [NSData dataWithContentsOfURL: leafURL];
	NSData *composerData = [NSData dataWithContentsOfURL: composerURL];
	XCTAssertGreaterThan(leafData.length, (NSUInteger)0);
	XCTAssertGreaterThan(composerData.length, (NSUInteger)0);
	NSString *composerJSON = [[NSString alloc] initWithData: composerData encoding: NSUTF8StringEncoding];
	XCTAssertTrue([composerJSON containsString: @"a_id"], @"the composing child's JSON carries its own columns");
	XCTAssertFalse([composerJSON containsString: @"c1_id"], @"the composing child's JSON does not carry the root's columns");
}

/// `json-report` is not node-scoped yet: a non-root query errors instead of writing
/// the root's rows under the node's name.
- (void)testJSONReportNonRootErrors {
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADNestedCompositionRefreshedDocument(&errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	RptqQuery *composer = MADCompositionQueryNamed(model, @"C1");

	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	MADReportExporterJSONReport *reporter = [[MADReportExporterJSONReport alloc] init];

	NSError *error = nil;
	NSURL *nodeURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"node.report.json"]];
	XCTAssertFalse([reporter exportDocument: document query: composer toURL: nodeURL options: MADReportExportOptionsNone error: &error],
				   @"a non-root json-report export must be refused");
	XCTAssertNotNil(error);

	// The root still exports.
	error = nil;
	NSURL *rootURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"root.report.json"]];
	XCTAssertTrue([reporter exportDocument: document query: model.rootQuery toURL: rootURL options: MADReportExportOptionsNone error: &error], @"%@", error);
	XCTAssertGreaterThan([[NSData dataWithContentsOfURL: rootURL] length], (NSUInteger)0);
}

/// The sections layout is per-node: the root's layout reads the document's sections,
/// a leaf's reads its own, and the two never share identifiers.
- (void)testSectionsLayoutIsDistinctPerQuery {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSArray *leaves = @[
		@{ @"name": @"A", @"file": @"a.sqlite", @"rows": @[ @[@1, @10] ] },
		@{ @"name": @"B", @"file": @"b.sqlite", @"rows": @[ @[@1, @100] ] },
	];
	NSArray *composers = @[
		@{ @"name": @"C1", @"children": @[ @"A", @"B" ], @"links": @[], @"outputs": @[ @[ @"A", @"id", @"a_id" ] ] },
		@{ @"name": @"C2", @"children": @[ @"C1" ], @"links": @[], @"outputs": @[ @[ @"C1", @"a_id", @"c1_id" ] ] },
	];
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionGraphDocument(directory, leaves, composers, @"C2", &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	RptqQuery *leafA = MADCompositionQueryNamed(model, @"A");
	XCTAssertNotNil(leafA);

	// The leaf owns its own five sections (authorable from a legacy revision-3 leaf).
	[RptqDocumentSection createStructuralSectionsForQuery: leafA managedObjectContext: document.storeContext];
	NSError *error = nil;
	XCTAssertTrue([document.storeContext saveComposed: &error], @"%@", error);

	MADSectionsLayout *rootLayout = [[MADSectionsLayout alloc] initWithManagedObjectContext: document.storeContext
																			  databaseClass: [document.database class]
																			queryIdentifier: 0];
	MADSectionsLayout *leafLayout = [[MADSectionsLayout alloc] initWithManagedObjectContext: document.storeContext
																			  databaseClass: [document.database class]
																			queryIdentifier: leafA.identifier];

	XCTAssertNotNil(rootLayout.detail, @"the root's layout reads the document's detail section");
	XCTAssertNotNil(leafLayout.detail, @"the leaf's layout reads the leaf's detail section");
	XCTAssertNotEqualObjects(rootLayout.detail.identifierObject, leafLayout.detail.identifierObject,
							 @"root and leaf layouts are distinct");
}

/// A non-root node with an authored layout renders its own bands: the page walk draws the
/// leaf's detail band and fills it with the leaf's elements, not the root's (empty) one.
- (void)testNodeScopedHTMLRendersTheNodeLayout {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSArray *leaves = @[ @{ @"name": @"a", @"file": @"a.sqlite", @"rows": @[ @[@1, @10], @[@2, @20] ] } ];
	NSArray *composers = @[ @{ @"name": @"root", @"children": @[ @"a" ], @"links": @[], @"outputs": @[ @[ @"a", @"id", @"a_id" ] ] } ];

	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionGraphDocument(directory, leaves, composers, @"root", &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	// Author the leaf's own layout: its five bands, a static label, and a data field bound
	// to the leaf's `value` column.
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	RptqQuery *leaf = MADCompositionQueryNamed(model, @"a");
	XCTAssertNotNil(leaf);
	if (leaf == nil) return;

	NSArray<RptqDocumentSection *> *sections = [RptqDocumentSection createStructuralSectionsForQuery: leaf
																		managedObjectContext: document.storeContext];
	RptqDocumentSection *detail = nil;
	for (RptqDocumentSection *section in sections) {
		if (section.type == MADDocumentSectionTypeBody) { detail = section; break; }
	}
	XCTAssertNotNil(detail, @"the leaf has a detail band");
	if (detail == nil) return;

	RptqDocumentElementLabel *label =
		(RptqDocumentElementLabel *)[document.storeContext insertObjectForEntity: NSStringFromClass([RptqDocumentElementLabel class]) identifier: 0];
	label.type = MADPrintPageElementTypeLabelStatic;
	label.text = @"NODE LABEL";
	[label setSizeWidth: 120.0f height: 20.0f];
	[detail addDocumentObject: label withDropPoint: CGPointMake(12.0f, 6.0f) managedObjectContext: document.storeContext];

	RptqQueryField *valueField = MADCompositionFieldNamed(leaf, @"value");
	XCTAssertNotNil(valueField, @"the leaf's value field is present");
	if (valueField != nil) {
		RptqDocumentElementLabelDataField *dataField =
			(RptqDocumentElementLabelDataField *)[document.storeContext insertObjectForEntity: NSStringFromClass([RptqDocumentElementLabelDataField class]) identifier: 0];
		dataField.type = MADPrintPageElementTypeLabelDynamic;
		dataField.referencesQueryField = valueField;
		[dataField setSizeWidth: 120.0f height: 20.0f];
		[detail addDocumentObject: dataField withDropPoint: CGPointMake(12.0f, 30.0f) managedObjectContext: document.storeContext];
	}

	NSError *error = nil;
	XCTAssertTrue([document.storeContext saveComposed: &error], @"%@", error);
	XCTAssertEqual(MADCompositionRunRefresh(document).errors.count, (NSUInteger)0);

	NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"leaf.html"]];
	MADReportExporterHTML *exporter = [[MADReportExporterHTML alloc] init];
	XCTAssertTrue([exporter exportDocument: document query: leaf toURL: url options: MADReportExportOptionsNone error: &error],
				  @"%@", error);

	NSString *html = [NSString stringWithContentsOfURL: url encoding: NSUTF8StringEncoding error: NULL];
	XCTAssertTrue([html containsString: @"NODE LABEL"], @"the leaf's HTML renders its own static label");
	XCTAssertTrue([html containsString: @"class=\"line\""], @"the leaf's HTML has rendered lines");
}

#pragma mark - Refresh commitment, cleanup and telemetry

static BOOL MADRefreshTestPumpUntil(BOOL (^condition)(void), NSTimeInterval timeoutSeconds) {
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow: timeoutSeconds];
	while (!condition() && deadline.timeIntervalSinceNow > 0) {
		@autoreleasepool {
			[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode
									 beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.01]];
		}
	}
	return condition();
}

static void MADRefreshTestDrainQueue(MADOperationQueue *queue) {
	MADRefreshTestPumpUntil(^BOOL{ return queue.operationCount == 0; }, 60.0);
}

static MADHeadlessDocument *MADRefreshTestNewDocumentOfClass(Class documentClass) {
	MADReportExporterInstallSampleDatabase();
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory
							  withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSString *name = [NSString stringWithFormat: @"refresh-gate-%@.mad", [[NSUUID UUID] UUIDString]];
	NSURL *copy = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: name]];
	NSError *error = nil;
	if (![[NSFileManager defaultManager] copyItemAtURL: [NSURL fileURLWithPath: MADReportExporterFixturePath()]
												 toURL: copy error: &error]) {
		return nil;
	}
	return [documentClass documentWithContentsOfURL: copy error: &error];
}

static MADOperationQueue *MADRefreshTestBeginOrdinary(MADHeadlessDocument *document,
													  MADOperationRefresh *refresh) {
	MADOperationRefreshInitializeMainDataTable *initializeTable =
		[[MADOperationRefreshInitializeMainDataTable alloc] initWithDocument: document];
	MADOperationRefreshInitialize *initialize = [[MADOperationRefreshInitialize alloc] initWithDocument: document];
	[initialize addDependency: initializeTable];
	[refresh addDependency: initializeTable];
	[refresh addDependency: initialize];
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation: initializeTable];
	[queue addOperation: initialize];
	[queue addOperation: refresh];
	return queue;
}

static NSArray<NSString *> *MADRefreshTestCacheEntries(MADHeadlessDocument *document) {
	NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath: document.cachedFilesDirectory.path error: NULL];
	return [names sortedArrayUsingSelector: @selector(compare:)] ?: @[];
}

static BOOL MADRefreshTestHasComposerScratch(NSArray<NSString *> *entries) {
	for (NSString *name in entries) {
		if ([name rangeOfString: @"-composer.maddb"].location != NSNotFound) return YES;
	}
	return NO;
}

static BOOL MADRefreshTestErrorsContainCancelled(NSArray<NSError *> *errors) {
	for (NSError *error in errors) {
		if ([error.domain isEqualToString: MADOperationRefreshErrorDomain] &&
			error.code == MADOperationRefreshErrorCancelled) return YES;
	}
	return NO;
}

static MADGatePublicationDocument *MADRefreshTestNewGateDocument(void) {
	return (MADGatePublicationDocument *)MADRefreshTestNewDocumentOfClass([MADGatePublicationDocument class]);
}

static MADHeadlessDocument *MADRefreshTestTwoLeafGraph(Class documentClass) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory
							  withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSArray *leaves = @[
		@{ @"name": @"A", @"file": @"a.sqlite", @"rows": @[ @[@1, @10], @[@2, @20] ] },
		@{ @"name": @"B", @"file": @"b.sqlite", @"rows": @[ @[@1, @100] ] },
	];
	NSArray *composers = @[
		@{ @"name": @"root", @"children": @[ @"A", @"B" ],
		   @"links": @[ @[ @"A", @"id", @"B", @"id" ] ],
		   @"outputs": @[ @[ @"A", @"id", @"a_id" ], @[ @"A", @"value", @"a_value" ],
						  @[ @"B", @"value", @"b_value" ] ] },
	];
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionGraphDocumentOfClass(directory, leaves, composers, @"root", documentClass, &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	return document;
}

static MADOperationRefreshComposed *MADRefreshTestRunComposedSync(MADHeadlessDocument *document) {
	MADOperationRefreshComposed *refresh = [[MADOperationRefreshComposed alloc] initWithDocument: document];
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation: refresh];
	MADRefreshTestDrainQueue(queue);
	return refresh;
}

- (void)testOrdinaryRefreshRecordsTelemetryAndPersistsSidecar {
	MADHeadlessDocument *document = MADReportExporterNewPublicationDocument();
	XCTAssertNotNil(document);
	NSError *error = nil;
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
	MADDataResult *result = document.currentResult;
	XCTAssertNotNil(result);
	MADRefreshTelemetry *telemetry = result.refreshTelemetry;
	XCTAssertNotNil(telemetry, @"a successful refresh attaches telemetry");
	if (telemetry == nil) return;
	XCTAssertEqualObjects(telemetry.generationIdentifier, result.identifier);
	XCTAssertNotNil(telemetry.publishedAt);
	XCTAssertTrue(telemetry.fullRefresh);
	XCTAssertEqual(telemetry.liveDatabasesQueried, (NSUInteger)1);
	XCTAssertEqual(telemetry.networkDatabasesQueried, (NSUInteger)0);
	XCTAssertEqual(telemetry.sqliteFilesQueried, (NSUInteger)1);
	XCTAssertEqual(telemetry.rowsReceived, (unsigned long long)result.numberOfRows);
	XCTAssertEqual(telemetry.rowsReceived, 76ull);
	XCTAssertTrue(telemetry.timingAvailable);
	XCTAssertGreaterThanOrEqual(telemetry.sourceExecutionSeconds, 0.0);
	XCTAssertGreaterThanOrEqual(telemetry.totalRefreshSeconds, 0.0);
	XCTAssertEqual(telemetry.databasesQueried.count, (NSUInteger)1);
	MADRefreshDatabaseIdentity *identity = telemetry.databasesQueried.firstObject;
	XCTAssertEqual(identity.kind, MADRefreshDatabaseKindSQLiteFile);
	XCTAssertEqualObjects(identity.driver, @"sqlite3");
	XCTAssertTrue([identity.summary containsString: @"SQLite"]);
	XCTAssertTrue([identity.summary containsString: @"chinook.sqlite3"]);

	NSString *sidecarName = [result.identifier stringByAppendingString: @".telemetry.json"];
	NSString *sidecarPath = [document.cachedFilesDirectory.path stringByAppendingPathComponent: sidecarName];
	NSData *sidecar = [NSData dataWithContentsOfFile: sidecarPath];
	XCTAssertNotNil(sidecar, @"telemetry persisted beside the derived cache");
	NSString *sidecarText = sidecar != nil ? [[NSString alloc] initWithData: sidecar encoding: NSUTF8StringEncoding] : @"";
	XCTAssertFalse([sidecarText.lowercaseString containsString: @"password"]);

	NSError *openError = nil;
	MADHeadlessDocument *reopened = [MADHeadlessDocument documentWithContentsOfURL: document.fileURL error: &openError];
	XCTAssertNotNil(reopened, @"%@", openError);
	if (reopened != nil) {
		[reopened resetCache];
		MADDataResult *reopenedResult = reopened.currentResult;
		XCTAssertNotNil(reopenedResult);
		MADRefreshTelemetry *loaded = [reopened refreshTelemetryForResult: reopenedResult];
		XCTAssertNotNil(loaded, @"the generation's telemetry loads from its sidecar");
		XCTAssertEqualObjects(loaded.generationIdentifier, result.identifier);
		XCTAssertEqual(loaded.rowsReceived, telemetry.rowsReceived);
		XCTAssertEqual(loaded.liveDatabasesQueried, telemetry.liveDatabasesQueried);
		XCTAssertNotNil(loaded.publishedAt);
	}
}

- (void)testOrdinaryCancelBeforeCommitKeepsGenerationAndCleansStaging {
	MADGatePublicationDocument *document = MADRefreshTestNewGateDocument();
	XCTAssertNotNil(document);
	NSError *error = nil;
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
	MADDataResult *g1 = document.currentResult;
	XCTAssertNotNil(g1);
	NSString *g1Identifier = g1.identifier;
	NSArray<NSString *> *entriesBefore = MADRefreshTestCacheEntries(document);

	MADGateOrdinaryRefreshOperation *op = [[MADGateOrdinaryRefreshOperation alloc] initWithDocument: document];
	op.pauseBeforeCommit = YES;
	MADOperationQueue *queue = MADRefreshTestBeginOrdinary(document, op);
	XCTAssertTrue(MADRefreshTestPumpUntil(^BOOL{ return op.commitEntered; }, 30.0),
				  @"the refresh reached the commit boundary before it was cancelled");
	[op cancel];
	XCTAssertTrue(op.isCancelled, @"a cancel before the commitment boundary takes effect");
	dispatch_semaphore_signal(op.allowCommit);
	MADRefreshTestDrainQueue(queue);

	XCTAssertTrue(op.cancelledBeforeCommit);
	XCTAssertFalse(op.lateCancellationIgnored);
	XCTAssertEqual(op.errors.count, (NSUInteger)1, @"cancellation is reported exactly once: %@", op.errors);
	XCTAssertTrue(MADRefreshTestErrorsContainCancelled(op.errors));
	XCTAssertEqualObjects(op.errors.firstObject.userInfo[@"code"], @"E_CANCELLED");
	XCTAssertEqual(op.cleanupErrors.count, (NSUInteger)0);
	XCTAssertEqualObjects(document.currentResult.identifier, g1Identifier, @"G1 stays published");
	XCTAssertNil(document.pendingResult, @"the staged result was discarded");
	XCTAssertEqualObjects(MADRefreshTestCacheEntries(document), entriesBefore,
						  @"cancellation left no staged files or sidecar behind");
	XCTAssertNil(op.publishedTelemetry, @"a cancelled refresh publishes no telemetry");

	error = nil;
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"immediate retry succeeds: %@", error);
	XCTAssertNotEqualObjects(document.currentResult.identifier, g1Identifier);
	XCTAssertNotNil(document.currentResult.refreshTelemetry);

	// With no prior G1, a cancelled first refresh leaves no usable partial generation.
	MADGatePublicationDocument *fresh = MADRefreshTestNewGateDocument();
	XCTAssertNotNil(fresh);
	MADGateOrdinaryRefreshOperation *first = [[MADGateOrdinaryRefreshOperation alloc] initWithDocument: fresh];
	first.pauseBeforeCommit = YES;
	MADOperationQueue *firstQueue = MADRefreshTestBeginOrdinary(fresh, first);
	XCTAssertTrue(MADRefreshTestPumpUntil(^BOOL{ return first.commitEntered; }, 30.0));
	[first cancel];
	dispatch_semaphore_signal(first.allowCommit);
	MADRefreshTestDrainQueue(firstQueue);
	XCTAssertEqual(first.errors.count, (NSUInteger)1);
	XCTAssertTrue(MADRefreshTestErrorsContainCancelled(first.errors));
	XCTAssertNil(fresh.currentResult, @"no partial generation is published");
	XCTAssertNil(fresh.pendingResult);
	XCTAssertFalse(MADRefreshTestHasComposerScratch(MADRefreshTestCacheEntries(fresh)));
	error = nil;
	XCTAssertTrue(MADReportExporterRefreshDocument(fresh, &error), @"retry after an empty cancelled refresh: %@", error);
	XCTAssertNotNil(fresh.currentResult);
}

- (void)testOrdinaryLateCancelDuringAndAfterCommitIsIgnored {
	for (NSInteger variant = 0; variant < 2; variant++) {
		MADGatePublicationDocument *document = MADRefreshTestNewGateDocument();
		XCTAssertNotNil(document);
		NSError *error = nil;
		XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
		NSString *g1Identifier = document.currentResult.identifier;
		document.allowCommit = dispatch_semaphore_create(0);
		if (variant == 0) document.pauseBeforeCommit = YES;
		else document.pauseAfterCommit = YES;

		MADOperationRefresh *op = [[MADOperationRefresh alloc] initWithDocument: document];
		MADOperationQueue *queue = MADRefreshTestBeginOrdinary(document, op);
		BOOL reached = MADRefreshTestPumpUntil(^BOOL{
			return variant == 0 ? document.commitWriteEntered : document.afterCommitEntered;
		}, 30.0);
		XCTAssertTrue(reached, @"publication reached the paused commit phase");
		[op cancel];
		XCTAssertFalse(op.isCancelled, @"a late cancel is not forwarded to the operation");
		dispatch_semaphore_signal(document.allowCommit);
		MADRefreshTestDrainQueue(queue);

		XCTAssertFalse(op.cancelledBeforeCommit);
		XCTAssertTrue(op.lateCancellationIgnored, @"the late cancel is recorded as ignored");
		XCTAssertEqual(op.errors.count, (NSUInteger)0, @"the committed publication reports success: %@", op.errors);
		XCTAssertNotEqualObjects(document.currentResult.identifier, g1Identifier);
		XCTAssertNotNil(document.currentResult.refreshTelemetry);
		XCTAssertEqualObjects(op.publishedTelemetry.generationIdentifier, document.currentResult.identifier);
		XCTAssertNil(document.pendingResult);
	}
}

- (void)testSupersededPublicationsPruneGenerationsAndKeepPinnedResult {
	MADHeadlessDocument *document = MADReportExporterNewPublicationDocument();
	XCTAssertNotNil(document);
	if (document == nil) return;
	NSError *error = nil;
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
	MADDataResult *g1 = document.currentResult;
	NSString *path1 = g1.rowDatabaseURL.path;
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
	MADDataResult *g2 = document.currentResult;
	NSString *path2 = g2.rowDatabaseURL.path;
	// Release the superseded result's SQLite handles so Windows can unlink it
	// when it leaves the grace window; the assertions are unchanged.
	[g1.dataTable closeConnections];
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath: path1],
				  @"the immediately previous generation is kept as a one-publication grace");
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
	MADDataResult *g3 = document.currentResult;
	NSString *path3 = g3.rowDatabaseURL.path;
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath: path1],
				   @"a generation older than the previous publication is pruned");
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath: path2]);
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath: path3]);

	[document pinRenderResult: g2];
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
	MADDataResult *g4 = document.currentResult;
	NSString *path4 = g4.rowDatabaseURL.path;
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath: path2],
				  @"an explicitly pinned generation is not pruned");
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath: path4]);

	[document unpinRenderResult];
	[g2.dataTable closeConnections];
	[g3.dataTable closeConnections];
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
	MADDataResult *g5 = document.currentResult;
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath: g4.rowDatabaseURL.path]);
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath: g5.rowDatabaseURL.path]);
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath: path2],
				   @"an unpinned older generation is pruned after it leaves the grace window");
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath: path3],
				   @"older unpinned generations do not accumulate");
}

- (void)testGenerationPruneSkipsCliOwnedCacheAndForeignFiles {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *directory = [NSURL fileURLWithPath: [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-prune-%@", NSUUID.UUID.UUIDString]] isDirectory: YES];
	XCTAssertTrue([fileManager createDirectoryAtURL: directory withIntermediateDirectories: YES attributes: nil error: NULL]);
	NSString *oldID = NSUUID.UUID.UUIDString;
	NSString *keepID = NSUUID.UUID.UUIDString;
	NSArray<NSString *> *extensions = @[@".maddb", @".mdcache", @".telemetry.json"];
	for (NSString *extension in extensions) {
		XCTAssertTrue([fileManager createFileAtPath: [directory.path stringByAppendingPathComponent:
			[oldID stringByAppendingString: extension]] contents: [NSData data] attributes: nil]);
		XCTAssertTrue([fileManager createFileAtPath: [directory.path stringByAppendingPathComponent:
			[keepID stringByAppendingString: extension]] contents: [NSData data] attributes: nil]);
	}
	XCTAssertTrue([fileManager createFileAtPath: [directory.path stringByAppendingPathComponent: @"12345678901234567890.mdcache"]
									contents: [NSData data] attributes: nil]);
	XCTAssertTrue([fileManager createFileAtPath: [directory.path stringByAppendingPathComponent: @"foreign-notes.maddb"]
									contents: [NSData data] attributes: nil]);
	NSString *directoryName = [NSUUID.UUID.UUIDString stringByAppendingString: @".maddb"];
	XCTAssertTrue([fileManager createDirectoryAtPath: [directory.path stringByAppendingPathComponent: directoryName]
						 withIntermediateDirectories: YES attributes: nil error: NULL]);
	NSSet<NSString *> *protectedIdentifiers = [NSSet setWithObject: keepID];
	for (NSString *guard in @[@"generation.json", @".publication.lock", @"publication-format.json"]) {
		NSString *guardPath = [directory.path stringByAppendingPathComponent: guard];
		XCTAssertTrue([fileManager createFileAtPath: guardPath contents: [NSData data] attributes: nil]);
		MADRefreshPruneSupersededGenerationFiles(directory, protectedIdentifiers);
		XCTAssertFalse([fileManager fileExistsAtPath: [directory.path stringByAppendingPathComponent:
			[oldID stringByAppendingString: @".maddb"]]],
			@"a marker file no longer disables pruning of unreferenced generations");
		[fileManager removeItemAtPath: guardPath error: NULL];
	}
	MADRefreshPruneSupersededGenerationFiles(directory, protectedIdentifiers);
	for (NSString *extension in extensions) {
		NSString *oldPath = [directory.path stringByAppendingPathComponent: [oldID stringByAppendingString: extension]];
		NSString *keepPath = [directory.path stringByAppendingPathComponent: [keepID stringByAppendingString: extension]];
		XCTAssertFalse([fileManager fileExistsAtPath: oldPath], @"unprotected UUID generation files are pruned");
		XCTAssertTrue([fileManager fileExistsAtPath: keepPath], @"protected generation files are kept");
	}
	XCTAssertTrue([fileManager fileExistsAtPath: [directory.path stringByAppendingPathComponent: @"12345678901234567890.mdcache"]],
			  @"the stable numeric map is not a UUID generation");
	XCTAssertTrue([fileManager fileExistsAtPath: [directory.path stringByAppendingPathComponent: @"foreign-notes.maddb"]],
			  @"foreign files are not pruned");
	XCTAssertTrue([fileManager fileExistsAtPath: [directory.path stringByAppendingPathComponent: directoryName]],
			  @"directories are not pruned");
	[fileManager removeItemAtURL: directory error: NULL];
}

- (void)testOrdinaryPublicationFailurePreservesGenerationAndCleansStaging {
	MADGatePublicationDocument *document = MADRefreshTestNewGateDocument();
	XCTAssertNotNil(document);
	NSError *error = nil;
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
	MADDataResult *g1 = document.currentResult;
	XCTAssertNotNil(g1);
	NSArray<NSString *> *entriesBefore = MADRefreshTestCacheEntries(document);
	NSDate *g1Time = g1.refreshTelemetry.publishedAt;

	document.forcedFailure = YES;
	MADOperationRefresh *op = [[MADOperationRefresh alloc] initWithDocument: document];
	MADOperationQueue *queue = MADRefreshTestBeginOrdinary(document, op);
	MADRefreshTestDrainQueue(queue);

	XCTAssertEqual(op.errors.count, (NSUInteger)1, @"%@", op.errors);
	XCTAssertEqualObjects(op.errors.firstObject.domain, @"MADGatePublication");
	XCTAssertEqual(op.cleanupErrors.count, (NSUInteger)0);
	XCTAssertFalse(op.cancelledBeforeCommit);
	XCTAssertEqualObjects(document.currentResult.identifier, g1.identifier);
	XCTAssertEqualObjects(document.currentResult.refreshTelemetry.publishedAt, g1Time);
	XCTAssertNil(document.pendingResult);
	XCTAssertEqualObjects(MADRefreshTestCacheEntries(document), entriesBefore,
						  @"failed publication leaves no staged files or sidecar");

	document.forcedFailure = NO;
	error = nil;
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
	XCTAssertNotEqualObjects(document.currentResult.identifier, g1.identifier);
}

- (void)testDiscardingInstalledResultDoesNotRemovePublishedGeneration {
	MADGatePublicationDocument *document = MADRefreshTestNewGateDocument();
	XCTAssertNotNil(document);
	NSError *error = nil;
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
	MADDataResult *published = document.currentResult;
	XCTAssertNotNil(published);
	NSString *rowPath = published.rowDatabaseURL.path;
	NSArray<NSString *> *entriesBefore = MADRefreshTestCacheEntries(document);
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath: rowPath]);

	NSError *discardError = [document discardPendingResult: published];
	XCTAssertNil(discardError, @"an installed result is not pending staging: %@", discardError);
	XCTAssertTrue(document.currentResult == published, @"the published result remains installed");
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath: rowPath],
				  @"discarding an installed result does not delete its row database");
	XCTAssertEqualObjects(MADRefreshTestCacheEntries(document), entriesBefore);
}

- (void)testDiscardingInstalledNodeResultDoesNotRemovePublishedGeneration {
	MADGatePublicationDocument *document = (MADGatePublicationDocument *)MADRefreshTestTwoLeafGraph([MADGatePublicationDocument class]);
	XCTAssertNotNil(document);
	if (document == nil) return;
	MADOperationRefreshComposed *refresh = MADRefreshTestRunComposedSync(document);
	XCTAssertEqual(refresh.errors.count, (NSUInteger)0, @"%@", refresh.errors.firstObject);
	MADDataResult *root = document.currentResult;
	MADDataResult *node = document.nodeResults.allValues.firstObject;
	XCTAssertNotNil(root);
	XCTAssertNotNil(node);
	if (node == nil) return;
	NSString *rootPath = root.rowDatabaseURL.path;
	NSString *nodePath = node.rowDatabaseURL.path;
	NSArray<NSString *> *entriesBefore = MADRefreshTestCacheEntries(document);
	NSError *discardError = [document discardPendingResult: node];
	XCTAssertNil(discardError);
	XCTAssertTrue(document.currentResult == root);
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath: rootPath]);
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath: nodePath]);
	XCTAssertEqualObjects(MADRefreshTestCacheEntries(document), entriesBefore);
}

- (void)testSupersededStagedResultRefusedWithoutTouchingNewerStaging {
	MADGatePublicationDocument *document = MADRefreshTestNewGateDocument();
	XCTAssertNotNil(document);
	NSError *error = nil;
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
	NSString *g1Identifier = document.currentResult.identifier;

	MADGateOrdinaryRefreshOperation *op = [[MADGateOrdinaryRefreshOperation alloc] initWithDocument: document];
	op.pauseBeforeCommit = YES;
	MADOperationQueue *queue = MADRefreshTestBeginOrdinary(document, op);
	XCTAssertTrue(MADRefreshTestPumpUntil(^BOOL{ return op.commitEntered; }, 30.0));
	NSError *stageError = nil;
	MADDataResult *newerPending = [document beginRefreshResultWithError: &stageError];
	XCTAssertNotNil(newerPending, @"%@", stageError);
	dispatch_semaphore_signal(op.allowCommit);
	MADRefreshTestDrainQueue(queue);

	XCTAssertEqual(op.errors.count, (NSUInteger)1, @"%@", op.errors);
	XCTAssertEqual(op.errors.firstObject.code, MADOperationRefreshErrorStale);
	XCTAssertTrue([op.errors.firstObject.localizedDescription rangeOfString: @"superseded" options: NSCaseInsensitiveSearch].location != NSNotFound);
	XCTAssertEqualObjects(document.currentResult.identifier, g1Identifier);
	XCTAssertTrue(document.pendingResult == newerPending, @"the newer staged generation is untouched");
	XCTAssertNotNil(newerPending);
	[document discardPendingResult: newerPending];
}

- (void)testCleanupFailureIsSurfacedAfterPrimaryOutcome {
	MADCleanupFailureDocument *document = (MADCleanupFailureDocument *)MADRefreshTestNewDocumentOfClass([MADCleanupFailureDocument class]);
	XCTAssertNotNil(document);
	NSError *error = nil;
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
	NSString *g1Identifier = document.currentResult.identifier;
	NSArray<NSString *> *entriesBefore = MADRefreshTestCacheEntries(document);
	document.reportCleanupFailure = YES;

	MADGateOrdinaryRefreshOperation *op = [[MADGateOrdinaryRefreshOperation alloc] initWithDocument: document];
	op.pauseBeforeCommit = YES;
	MADOperationQueue *queue = MADRefreshTestBeginOrdinary(document, op);
	XCTAssertTrue(MADRefreshTestPumpUntil(^BOOL{ return op.commitEntered; }, 30.0));
	[op cancel];
	dispatch_semaphore_signal(op.allowCommit);
	MADRefreshTestDrainQueue(queue);

	XCTAssertEqual(op.errors.count, (NSUInteger)2, @"primary cancellation plus cleanup failure: %@", op.errors);
	XCTAssertTrue(MADRefreshTestErrorsContainCancelled(op.errors));
	XCTAssertEqualObjects(op.errors.firstObject.domain, MADOperationRefreshErrorDomain);
	XCTAssertEqualObjects(op.errors.lastObject.domain, @"MADCleanupFailure");
	XCTAssertEqual(op.cleanupErrors.count, (NSUInteger)1);
	XCTAssertEqualObjects(op.cleanupErrors.firstObject.domain, @"MADCleanupFailure");
	XCTAssertEqualObjects(document.currentResult.identifier, g1Identifier);
	XCTAssertNil(document.pendingResult);
	XCTAssertEqualObjects(MADRefreshTestCacheEntries(document), entriesBefore);
}

- (void)testComposedRefreshTelemetryDistinguishesRowsReceivedFromReportRows {
	MADHeadlessDocument *document = MADRefreshTestTwoLeafGraph([MADHeadlessDocument class]);
	XCTAssertNotNil(document);
	if (document == nil) return;
	MADOperationRefreshComposed *refresh = MADRefreshTestRunComposedSync(document);
	XCTAssertEqual(refresh.errors.count, (NSUInteger)0, @"%@", refresh.errors.firstObject);
	MADDataResult *root = document.currentResult;
	XCTAssertNotNil(root);
	XCTAssertEqual(root.numberOfRows, (NSUInteger)2);
	XCTAssertEqual(document.nodeResults.count, (NSUInteger)2);
	MADRefreshTelemetry *telemetry = root.refreshTelemetry;
	XCTAssertNotNil(telemetry);
	if (telemetry == nil) return;
	XCTAssertEqualObjects(telemetry.generationIdentifier, root.identifier);
	XCTAssertNotNil(telemetry.publishedAt);
	XCTAssertTrue(telemetry.fullRefresh);
	XCTAssertEqual(telemetry.liveDatabasesQueried, (NSUInteger)2, @"A and B are distinct external SQLite files");
	XCTAssertEqual(telemetry.sqliteFilesQueried, (NSUInteger)2);
	XCTAssertEqual(telemetry.networkDatabasesQueried, (NSUInteger)0);
	// A delivered 2 rows and B delivered 1 row before the local join; the result has 2.
	XCTAssertEqual(telemetry.rowsReceived, 3ull);
	XCTAssertEqual(root.numberOfRows, (NSUInteger)2);
	XCTAssertTrue(telemetry.timingAvailable);
	XCTAssertGreaterThanOrEqual(telemetry.localCompositionSeconds, 0.0);
	XCTAssertGreaterThanOrEqual(telemetry.sourceExecutionSeconds, 0.0);
	XCTAssertGreaterThanOrEqual(telemetry.totalRefreshSeconds, 0.0);
	for (MADDataResult *nodeResult in document.nodeResults.allValues) {
		XCTAssertTrue(nodeResult.refreshTelemetry == telemetry,
					  @"root and node results share the producing refresh telemetry");
	}
	XCTAssertEqualObjects(refresh.publishedTelemetry.generationIdentifier, root.identifier);

	NSString *sidecarName = [root.identifier stringByAppendingString: @".telemetry.json"];
	NSString *sidecarPath = [document.cachedFilesDirectory.path stringByAppendingPathComponent: sidecarName];
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath: sidecarPath]);
	NSData *sidecarData = [NSData dataWithContentsOfFile: sidecarPath];
	NSDictionary *sidecarObject = sidecarData != nil
		? [NSJSONSerialization JSONObjectWithData: sidecarData options: 0 error: NULL] : nil;
	MADDataResult *node = document.nodeResults.allValues.firstObject;
	XCTAssertNotNil(node);
	if (node != nil) {
		XCTAssertTrue([sidecarObject[@"nodeGenerations"] containsObject: node.identifier],
					  @"the sidecar records its child generation identifiers");
		NSURL *cacheDirectory = document.cachedFilesDirectory;
		MADRefreshTelemetry *nodeTelemetry = MADRefreshTelemetryReadSidecarForResult(node.identifier, cacheDirectory);
		XCTAssertNotNil(nodeTelemetry, @"a pinned node generation recovers the producing refresh telemetry");
		XCTAssertEqualObjects(nodeTelemetry.generationIdentifier, root.identifier);
		XCTAssertEqual(nodeTelemetry.rowsReceived, telemetry.rowsReceived);
	}
}

- (void)testComposedCancelBeforeCommitPreservesNodeResultsAndCleansAllStaging {
	MADGatePublicationDocument *document = (MADGatePublicationDocument *)MADRefreshTestTwoLeafGraph([MADGatePublicationDocument class]);
	XCTAssertNotNil(document);
	if (document == nil) return;
	MADOperationRefreshComposed *g1Refresh = MADRefreshTestRunComposedSync(document);
	XCTAssertEqual(g1Refresh.errors.count, (NSUInteger)0, @"%@", g1Refresh.errors.firstObject);
	MADDataResult *g1Root = document.currentResult;
	NSDictionary<NSNumber *, MADDataResult *> *g1Nodes = document.nodeResults;
	XCTAssertEqual(g1Nodes.count, (NSUInteger)2);
	NSArray<NSString *> *entriesBefore = MADRefreshTestCacheEntries(document);

	MADGateComposedRefreshOperation *op = [[MADGateComposedRefreshOperation alloc] initWithDocument: document];
	op.pauseBeforeCommit = YES;
	__block NSUInteger finishCount = 0;
	__block NSArray<NSError *> *finishErrors = nil;
	__block MADDataResult *pendingAtFinish = nil;
	__block NSArray<NSString *> *entriesAtFinish = nil;
	MADRefreshFinishObserver *observer = [[MADRefreshFinishObserver alloc] init];
	observer.onFinish = ^(MADOperation *operation) {
		finishCount += 1;
		finishErrors = [(MADOperationRefreshComposed *)operation errors];
		pendingAtFinish = document.pendingResult;
		entriesAtFinish = MADRefreshTestCacheEntries(document);
	};
	[op addObserver: observer];
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation: op];
	XCTAssertTrue(MADRefreshTestPumpUntil(^BOOL{ return op.commitEntered; }, 30.0));
	[op cancel];
	dispatch_semaphore_signal(op.allowCommit);
	MADRefreshTestDrainQueue(queue);

	XCTAssertEqual(finishCount, (NSUInteger)1, @"observers are notified exactly once");
	XCTAssertEqual(op.errors.count, (NSUInteger)1, @"%@", op.errors);
	XCTAssertTrue(MADRefreshTestErrorsContainCancelled(op.errors));
	XCTAssertTrue(op.cancelledBeforeCommit);
	XCTAssertNil(pendingAtFinish, @"staged root is gone before observers run");
	XCTAssertFalse(MADRefreshTestHasComposerScratch(entriesAtFinish ?: @[]),
				   @"composer scratch is gone before observers run");
	XCTAssertEqualObjects(entriesAtFinish, entriesBefore,
						  @"cancel-before-commit left no intermediate files");
	XCTAssertEqualObjects(document.currentResult.identifier, g1Root.identifier);
	XCTAssertTrue(document.nodeResults == g1Nodes ||
				  (document.nodeResults[@(0)] == nil && document.nodeResults.count == g1Nodes.count),
				  @"previous node map is preserved");
	for (NSNumber *key in g1Nodes) {
		XCTAssertTrue(document.nodeResults[key] == g1Nodes[key], @"node %@ result survives", key);
	}
	XCTAssertEqualObjects(op.errors, finishErrors);

	MADOperationRefreshComposed *retry = MADRefreshTestRunComposedSync(document);
	XCTAssertEqual(retry.errors.count, (NSUInteger)0, @"%@", retry.errors.firstObject);
	XCTAssertNotEqualObjects(document.currentResult.identifier, g1Root.identifier);
	for (NSNumber *key in document.nodeResults) {
		XCTAssertFalse(document.nodeResults[key] == g1Nodes[key]);
	}
	XCTAssertEqualObjects(retry.publishedTelemetry.generationIdentifier, document.currentResult.identifier);
}

- (void)testComposedLateCancelDuringCommitInstallsRootAndNodesTogether {
	MADGatePublicationDocument *document = (MADGatePublicationDocument *)MADRefreshTestTwoLeafGraph([MADGatePublicationDocument class]);
	XCTAssertNotNil(document);
	if (document == nil) return;
	MADOperationRefreshComposed *g1Refresh = MADRefreshTestRunComposedSync(document);
	XCTAssertEqual(g1Refresh.errors.count, (NSUInteger)0, @"%@", g1Refresh.errors.firstObject);
	NSString *g1Identifier = document.currentResult.identifier;
	MADDataResult *g1Node = document.nodeResults.allValues.firstObject;

	document.allowCommit = dispatch_semaphore_create(0);
	document.pauseBeforeCommit = YES;
	MADOperationRefreshComposed *op = [[MADOperationRefreshComposed alloc] initWithDocument: document];
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation: op];
	XCTAssertTrue(MADRefreshTestPumpUntil(^BOOL{ return document.commitWriteEntered; }, 30.0));
	[op cancel];
	XCTAssertFalse(op.isCancelled, @"a cancel after the commitment decision is ignored");
	document.pauseBeforeCommit = NO;
	dispatch_semaphore_signal(document.allowCommit);
	MADRefreshTestDrainQueue(queue);

	XCTAssertEqual(op.errors.count, (NSUInteger)0, @"%@", op.errors);
	XCTAssertTrue(op.lateCancellationIgnored);
	XCTAssertFalse(op.cancelledBeforeCommit);
	XCTAssertNotEqualObjects(document.currentResult.identifier, g1Identifier);
	XCTAssertEqual(document.nodeResults.count, (NSUInteger)2);
	for (MADDataResult *node in document.nodeResults.allValues) {
		XCTAssertFalse(node == g1Node, @"node results advance with the root");
		XCTAssertTrue(node.refreshTelemetry == document.currentResult.refreshTelemetry);
		XCTAssertEqualObjects(node.refreshTelemetry.generationIdentifier, document.currentResult.identifier);
	}
	XCTAssertTrue(document.dataTable.numberOfRows == document.currentResult.numberOfRows);
}

- (void)testComposedEarlyLeafCancelCleansBeforeObserversRun {
	MADHeadlessDocument *document = MADRefreshTestTwoLeafGraph([MADHeadlessDocument class]);
	XCTAssertNotNil(document);
	if (document == nil) return;
	MADOperationRefreshComposed *g1Refresh = MADRefreshTestRunComposedSync(document);
	XCTAssertEqual(g1Refresh.errors.count, (NSUInteger)0, @"%@", g1Refresh.errors.firstObject);
	NSString *g1Identifier = document.currentResult.identifier;
	NSDictionary<NSNumber *, MADDataResult *> *g1Nodes = document.nodeResults;
	NSArray<NSString *> *entriesBefore = MADRefreshTestCacheEntries(document);

	MADGateComposedRefreshOperation *op = [[MADGateComposedRefreshOperation alloc] initWithDocument: document];
	op.gateLeafName = @"B";
	__block NSUInteger finishCount = 0;
	__block NSArray<NSError *> *finishErrors = nil;
	__block MADDataResult *pendingAtFinish = nil;
	__block NSArray<NSString *> *entriesAtFinish = nil;
	MADRefreshFinishObserver *observer = [[MADRefreshFinishObserver alloc] init];
	observer.onFinish = ^(MADOperation *operation) {
		finishCount += 1;
		finishErrors = [(MADOperationRefreshComposed *)operation errors];
		pendingAtFinish = document.pendingResult;
		entriesAtFinish = MADRefreshTestCacheEntries(document);
	};
	[op addObserver: observer];
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation: op];
	XCTAssertTrue(MADRefreshTestPumpUntil(^BOOL{ return op.leafEntered; }, 30.0));
	[op cancel];
	dispatch_semaphore_signal(op.allowLeaf);
	MADRefreshTestDrainQueue(queue);

	XCTAssertEqual(finishCount, (NSUInteger)1);
	XCTAssertEqual(op.errors.count, (NSUInteger)1, @"%@", op.errors);
	XCTAssertTrue(MADRefreshTestErrorsContainCancelled(op.errors));
	XCTAssertEqualObjects(op.errors, finishErrors);
	XCTAssertTrue(op.cancelledBeforeCommit);
	XCTAssertNil(pendingAtFinish);
	XCTAssertNil(document.pendingResult);
	XCTAssertFalse(MADRefreshTestHasComposerScratch(entriesAtFinish ?: @[]));
	XCTAssertEqualObjects(entriesAtFinish, entriesBefore,
						  @"intermediate leaf files are gone before observers run");
	XCTAssertEqualObjects(document.currentResult.identifier, g1Identifier);
	for (NSNumber *key in g1Nodes) {
		XCTAssertTrue(document.nodeResults[key] == g1Nodes[key]);
	}

	MADOperationRefreshComposed *retry = MADRefreshTestRunComposedSync(document);
	XCTAssertEqual(retry.errors.count, (NSUInteger)0, @"%@", retry.errors.firstObject);
	XCTAssertNotEqualObjects(document.currentResult.identifier, g1Identifier);
}

- (void)testComposedPublicationFailureKeepsPreviousRootAndNodes {
	MADGatePublicationDocument *document = (MADGatePublicationDocument *)MADRefreshTestTwoLeafGraph([MADGatePublicationDocument class]);
	XCTAssertNotNil(document);
	if (document == nil) return;
	MADOperationRefreshComposed *g1Refresh = MADRefreshTestRunComposedSync(document);
	XCTAssertEqual(g1Refresh.errors.count, (NSUInteger)0, @"%@", g1Refresh.errors.firstObject);
	MADDataResult *g1Root = document.currentResult;
	NSDictionary<NSNumber *, MADDataResult *> *g1Nodes = document.nodeResults;
	NSArray<NSString *> *entriesBefore = MADRefreshTestCacheEntries(document);

	document.forcedFailure = YES;
	MADOperationRefreshComposed *op = [[MADOperationRefreshComposed alloc] initWithDocument: document];
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation: op];
	MADRefreshTestDrainQueue(queue);

	XCTAssertEqual(op.errors.count, (NSUInteger)1, @"%@", op.errors);
	XCTAssertEqualObjects(op.errors.firstObject.domain, @"MADGatePublication");
	XCTAssertEqualObjects(document.currentResult.identifier, g1Root.identifier);
	for (NSNumber *key in g1Nodes) {
		XCTAssertTrue(document.nodeResults[key] == g1Nodes[key], @"node %@ survives a failed publish", key);
		XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath: document.nodeResults[key].rowDatabaseURL.path]);
	}
	XCTAssertNil(document.pendingResult);
	XCTAssertEqualObjects(MADRefreshTestCacheEntries(document), entriesBefore,
						  @"failed composed publish cleans all new staging");

	document.forcedFailure = NO;
	MADOperationRefreshComposed *retry = MADRefreshTestRunComposedSync(document);
	XCTAssertEqual(retry.errors.count, (NSUInteger)0, @"%@", retry.errors.firstObject);
	XCTAssertNotEqualObjects(document.currentResult.identifier, g1Root.identifier);
}

- (void)testDatabaseIdentityCanonicalizationAndSidecarValidation {
	MADDatabaseConnection *mysqlA = [MADDatabaseConnection newDatabaseConnectionWithType: MADDatabaseTypeMySQL
																					 host: @"DB.Example.com"
																				 database: @"People"
																					 port: 3306];
	MADDatabaseConnection *mysqlB = [MADDatabaseConnection newDatabaseConnectionWithType: MADDatabaseTypeMySQL
																					 host: @"db.example.com"
																				 database: @"People"
																					 port: 3306];
	MADDatabaseConnection *mysqlOtherDB = [MADDatabaseConnection newDatabaseConnectionWithType: MADDatabaseTypeMySQL
																						   host: @"db.example.com"
																					   database: @"Other"
																						   port: 3306];
	MADDatabaseConnection *mysqlOtherPort = [MADDatabaseConnection newDatabaseConnectionWithType: MADDatabaseTypeMySQL
																							 host: @"db.example.com"
																						 database: @"People"
																							 port: 3307];
	MADRefreshDatabaseIdentity *ia = MADRefreshDatabaseIdentityForConnection(mysqlA);
	MADRefreshDatabaseIdentity *ib = MADRefreshDatabaseIdentityForConnection(mysqlB);
	MADRefreshDatabaseIdentity *iDB = MADRefreshDatabaseIdentityForConnection(mysqlOtherDB);
	MADRefreshDatabaseIdentity *iPort = MADRefreshDatabaseIdentityForConnection(mysqlOtherPort);
	XCTAssertNotNil(ia);
	XCTAssertEqualObjects(ia.canonicalKey, ib.canonicalKey, @"host case does not split one database identity");
	XCTAssertEqualObjects(ia, ib);
	XCTAssertNotEqualObjects(ia, iDB, @"different databases on one server are separate identities");
	XCTAssertNotEqualObjects(ia, iPort, @"different ports are separate identities");
	XCTAssertEqual(ia.kind, MADRefreshDatabaseKindNetwork);
	XCTAssertEqualObjects(ia.driver, @"mysql");
	XCTAssertTrue([ia.summary containsString: @"MySQL"]);
	XCTAssertTrue([ia.summary containsString: @"db.example.com:3306"]);
	XCTAssertTrue([ia.summary containsString: @"People"]);
	XCTAssertFalse([ia.summary.lowercaseString containsString: @"password"]);

	MADRefreshTelemetryBuilder *builder = [[MADRefreshTelemetryBuilder alloc] initWithGenerationIdentifier: @"gen-identity"];
	[builder recordDatabaseQueried: ia];
	[builder recordDatabaseQueried: ib];		// same canonical identity collapses
	[builder recordDatabaseQueried: iDB];
	[builder addSourceRowsReceived: 10];
	[builder addSourceRowsReceived: 5];
	[builder addSourceExecutionSeconds: 0.25];
	[builder addLocalCompositionSeconds: 0.5];
	[builder setTotalRefreshSeconds: 1.0];
	MADRefreshTelemetry *telemetry = [builder telemetry];
	XCTAssertEqual(telemetry.liveDatabasesQueried, (NSUInteger)2);
	XCTAssertEqualObjects(telemetry.databasesQueried.firstObject, ia);
	XCTAssertEqualObjects(telemetry.databasesQueried.lastObject, iDB);
	XCTAssertEqual(telemetry.rowsReceived, 15ull);
	XCTAssertTrue(telemetry.timingAvailable);
	XCTAssertEqualWithAccuracy(telemetry.sourceExecutionSeconds, 0.25, 1e-9);
	XCTAssertEqualWithAccuracy(telemetry.localCompositionSeconds, 0.5, 1e-9);
	XCTAssertEqualWithAccuracy(telemetry.totalRefreshSeconds, 1.0, 1e-9);

	MADRefreshTelemetry *stamped = [telemetry telemetryBySettingPublishedAt: [NSDate dateWithTimeIntervalSince1970: 1234567890]];
	XCTAssertNotNil(stamped.publishedAt);
	XCTAssertNil(telemetry.publishedAt);
	XCTAssertEqualObjects(stamped.generationIdentifier, @"gen-identity");

	NSString *directoryPath = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	NSURL *directory = [NSURL fileURLWithPath: directoryPath isDirectory: YES];
	XCTAssertTrue([[NSFileManager defaultManager] createDirectoryAtPath: directoryPath withIntermediateDirectories: YES attributes: NULL error: NULL]);
	NSError *writeError = nil;
	XCTAssertTrue(MADRefreshTelemetryWriteSidecar(stamped, directory, &writeError), @"%@", writeError);
	MADRefreshTelemetry *loaded = MADRefreshTelemetryReadSidecar(@"gen-identity", directory);
	XCTAssertNotNil(loaded);
	XCTAssertEqualObjects(loaded.generationIdentifier, stamped.generationIdentifier);
	XCTAssertEqualObjects(loaded.publishedAt, stamped.publishedAt);
	XCTAssertEqual(loaded.rowsReceived, stamped.rowsReceived);
	XCTAssertEqual(loaded.liveDatabasesQueried, stamped.liveDatabasesQueried);
	XCTAssertEqualWithAccuracy(loaded.sourceExecutionSeconds, 0.25, 1e-9);
	XCTAssertNil(MADRefreshTelemetryReadSidecar(@"another-generation", directory),
				 @"a sidecar does not describe another generation");
	MADRefreshTelemetry *unsafe = [telemetry telemetryBySettingPublishedAt: [NSDate date]];
	// The generation token is immutable on a snapshot; building one with a traversal token must refuse.
	MADRefreshTelemetryBuilder *unsafeBuilder = [[MADRefreshTelemetryBuilder alloc] initWithGenerationIdentifier: @"../escape"];
	XCTAssertFalse(MADRefreshTelemetryWriteSidecar([unsafeBuilder telemetry], directory, NULL),
				   @"a generation token cannot escape the cache directory");
	(void)unsafe;
}

#pragma mark - Streaming exports and bounded reads

- (void)testRowReaderMatchesTheFullEnumeratorOrderAndSlice {
	MADHeadlessDocument *document = MADReportExporterRefreshedDocument();
	XCTSkipIf(document == nil, @"the London fixture could not be opened and refreshed");

	NSError *error = nil;
	MADReportExportSource *source = [MADReportExportSource sourceWithDocument: document error: &error];
	XCTAssertNotNil(source, @"%@", error);
	if (source == nil) return;

	NSMutableArray *all = [NSMutableArray array];
	NSEnumerator <NSDictionary <NSString *, id> *> *enumerator = [source rowEnumerator];
	XCTAssertNotNil(enumerator);
	NSDictionary <NSString *, id> *row = nil;
	while ((row = [enumerator nextObject]) != nil) [all addObject: row];

	XCTAssertEqual(source.enumerableRowCount, source.numberOfRows);
	XCTAssertEqual(all.count, source.enumerableRowCount);
	XCTAssertGreaterThan(all.count, (NSUInteger)3);
	if (all.count <= 3) return;

	NSUInteger offsets[] = { 0, 1, all.count / 2, all.count - 2 };
	NSUInteger limits[] = { 3, 2, 5, 2 };
	for (NSUInteger index = 0; index < 4; index++) {
		NSUInteger offset = offsets[index];
		NSUInteger limit = limits[index];
		NSUInteger expected = MIN(limit, all.count - offset);
		MADReportRowReader *reader = [source rowReaderFromRow: offset limit: limit error: &error];
		XCTAssertNotNil(reader, @"reader at offset %lu", (unsigned long)offset);
		XCTAssertNil(error);
		if (reader == nil) continue;
		NSMutableArray *slice = [NSMutableArray array];
		while ((row = [reader nextRowWithError: NULL]) != nil) [slice addObject: row];
		XCTAssertEqual(slice.count, expected, @"the slice returns exactly its limit");
		XCTAssertEqualObjects(slice, [all subarrayWithRange: NSMakeRange(offset, expected)],
							  @"the slice agrees with the full enumerator's order");
		[reader close];
	}

	MADReportRowReader *past = [source rowReaderFromRow: all.count + 5 limit: 2 error: &error];
	XCTAssertNotNil(past, @"an offset past the end opens an empty reader");
	XCTAssertNil(error, @"an absent slice is not an error");
	XCTAssertNil([past nextRowWithError: NULL], @"an offset past the end yields no rows");
	[past close];
}

- (void)testExportWriterStagesAtomicallyAndPreservesDestination {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSString *path = [directory stringByAppendingPathComponent: @"result.csv"];
	NSData *previous = [@"previous export bytes\n" dataUsingEncoding: NSUTF8StringEncoding];
	XCTAssertTrue([previous writeToFile: path options: NSDataWritingAtomic error: NULL]);
	NSURL *url = [NSURL fileURLWithPath: path];

	NSError *error = nil;
	MADReportExportWriter *writer = [MADReportExportWriter streamingWriterToURL: url error: &error];
	XCTAssertNotNil(writer, @"%@", error);
	XCTAssertTrue([writer writeString: @"partial published bytes" error: &error], @"%@", error);
	[writer cancel];
	XCTAssertEqualObjects([NSData dataWithContentsOfURL: url], previous,
						  @"a cancelled stream leaves the previous destination");
	for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath: directory error: NULL]) {
		XCTAssertFalse([name hasPrefix: @".mad-export-"], @"no staging file is left: %@", name);
	}

	MADReportExportWriter *complete = [MADReportExportWriter streamingWriterToURL: url error: &error];
	XCTAssertNotNil(complete, @"%@", error);
	XCTAssertTrue([complete writeString: @"new bytes" error: &error], @"%@", error);
	XCTAssertTrue([complete finishWithError: &error], @"%@", error);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL: url],
						  [@"new bytes" dataUsingEncoding: NSUTF8StringEncoding],
						  @"a completed stream replaces the destination");
	for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath: directory error: NULL]) {
		XCTAssertFalse([name hasPrefix: @".mad-export-"], @"no staging file is left: %@", name);
	}
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

- (void)testStreamingExportsUseTheSliceReaderAndFailClosed {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	MADTestCountingTable *table = [[MADTestCountingTable alloc] initWithId: 9911
															cacheDirectory: [NSURL fileURLWithPath: directory]];
	MADDataColumn *idColumn = [[MADDataColumn alloc] initWithIdentifier: @"id"];
	idColumn.fieldName = @"id";
	idColumn.type = MADDataTypeInteger;
	[table addColumn: idColumn];
	MADDataColumn *nameColumn = [[MADDataColumn alloc] initWithIdentifier: @"name"];
	nameColumn.fieldName = @"name";
	nameColumn.type = MADDataTypeString;
	[table addColumn: nameColumn];

	MADTestExportDocument *document = [[MADTestExportDocument alloc] init];
	document.dataTable = table;
	document.mainQuery = [[MADTestExportQuery alloc] init];
	document.numberOfResults = 2;
	table.testRows = @[ @{ @"id": @1, @"name": @"alice" }, @{ @"id": @2, @"name": @"bob" } ];
	table.failAfterRow = NSNotFound;

	NSError *error = nil;
	NSURL *csvURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"ok.csv"]];
	XCTAssertTrue([[[MADReportExporterCSV alloc] init] exportDocument: document
																 toURL: csvURL
															   options: MADReportExportOptionsNone
																 error: &error], @"%@", error);
	XCTAssertEqual(table.fullEnumerateCalls, (NSUInteger)0, @"the CSV export does not use the full enumerator");
	XCTAssertEqual(table.sliceEnumerateCalls, (NSUInteger)1, @"the CSV export uses the slice reader once");
	XCTAssertEqual(table.lastOffset, (NSUInteger)0);
	XCTAssertEqual(table.lastLimit, NSNotFound);
	id csvText = [[NSString alloc] initWithData: [NSData dataWithContentsOfURL: csvURL]
										encoding: NSUTF8StringEncoding];
	XCTAssertEqualObjects(csvText, @"id,name\r\n1,alice\r\n2,bob\r\n",
						  @"the streamed CSV bytes equal the materialized rows");

	table.fullEnumerateCalls = 0;
	table.sliceEnumerateCalls = 0;
	NSURL *jsonURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"ok.json"]];
	XCTAssertTrue([[[MADReportExporterJSON alloc] init] exportDocument: document
																  toURL: jsonURL
																options: MADReportExportOptionsNone
																  error: &error], @"%@", error);
	XCTAssertEqual(table.fullEnumerateCalls, (NSUInteger)0, @"the JSON export does not use the full enumerator");
	XCTAssertEqual(table.sliceEnumerateCalls, (NSUInteger)1, @"the JSON export uses the slice reader once");
	id jsonText = [[NSString alloc] initWithData: [NSData dataWithContentsOfURL: jsonURL]
										 encoding: NSUTF8StringEncoding];
	XCTAssertTrue([jsonText rangeOfString: @"\"rowCount\": 2"].location != NSNotFound, @"the JSON row count");
	XCTAssertTrue([jsonText rangeOfString: @"\"id\": 1, \"name\": \"alice\""].location != NSNotFound,
				  @"the JSON carries the streamed row values");

	// A read failure after the first row fails the export, leaves the previous
	// destination unchanged and leaves no staging file.
	table.failAfterRow = 1;
	table.readError = [NSError errorWithDomain: @"MADTest" code: 7
									  userInfo: @{ NSLocalizedDescriptionKey: @"forced read failure" }];
	NSData *previous = [@"previous export bytes\n" dataUsingEncoding: NSUTF8StringEncoding];
	NSArray<Class<MADReportExporting>> *formats = @[ [MADReportExporterCSV class], [MADReportExporterTSV class], [MADReportExporterJSON class], [MADReportExporterText class] ];
	for (Class<MADReportExporting> exporterClass in formats) {
		NSString *name = [NSString stringWithFormat: @"failed-%@.out", [exporterClass formatName]];
		NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: name]];
		XCTAssertTrue([previous writeToFile: url.path options: NSDataWritingAtomic error: NULL]);
		error = nil;
		id<MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
		XCTAssertFalse([exporter exportDocument: document toURL: url options: MADReportExportOptionsNone error: &error],
					   @"%@ fails on the slice read error", [exporterClass formatName]);
		XCTAssertNotNil(error, @"%@ reports the slice read error", [exporterClass formatName]);
		XCTAssertEqualObjects([NSData dataWithContentsOfURL: url], previous,
							  @"%@ leaves the previous destination unchanged", [exporterClass formatName]);
		for (NSString *file in [[NSFileManager defaultManager] contentsOfDirectoryAtPath: directory error: NULL]) {
			XCTAssertFalse([file hasPrefix: @".mad-export-"],
						   @"%@ left a staging file behind: %@", [exporterClass formatName], file);
		}
	}

	// The source reader surfaces the same error to a direct caller.
	error = nil;
	MADReportExportSource *source = [MADReportExportSource sourceWithDocument: document error: &error];
	XCTAssertNotNil(source, @"%@", error);
	XCTAssertNil(source.result, @"the synthetic document has no published result");
	XCTAssertEqualObjects(source.fallbackTable, table, @"the source captures the legacy table once");
	XCTAssertEqual(source.fallbackRowCount, (NSUInteger)2);
	document.dataTable = nil; // prove rows still come from the captured snapshot
	MADReportRowReader *reader = [source rowReaderFromRow: 0 limit: NSNotFound error: &error];
	XCTAssertNotNil(reader);
	XCTAssertNil(error);
	XCTAssertNotNil([reader nextRowWithError: &error]);
	XCTAssertNil(error);
	XCTAssertNil([reader nextRowWithError: &error]);
	XCTAssertEqual(error.code, (NSInteger)7, @"the reader surfaces the underlying read error");
	[reader close];

	[table closeConnections];
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

#pragma mark - Streaming text export

- (void)testTextExportStreamsTwoPassPaddedRows {
	NSString *directory = MADTestTextTemporaryDirectory();
	MADTestExportDocument *document = MADTestTextExportDocument(directory, @[@"id", @"name", @"note"], @[
		@{ @"id": @1, @"name": @"x", @"note": @"a" },
		@{ @"id": @2, @"name": @"longer", @"note": @"b" },
		@{ @"id": @3, @"name": @"y\nz", @"note": @"" },
		@{ @"id": @4, @"name": [NSNull null], @"note": @"Cláudio" },
	], 4, nil);
	MADTestCountingTable *table = (MADTestCountingTable *)document.dataTable;
	NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"table.txt"]];
	NSError *error = nil;
	NSData *data = MADTestTextExportedData(document, url, &error);
	XCTAssertNotNil(data, @"%@", error);
	XCTAssertEqualObjects(MADTestTextStringFromData(data),
		@"(unknown driver) -- 3 columns, 4 rows\n\nid  name    note\n1   x       a\n2   longer  b\n3   y\\nz    \n4           Cláudio\n");
	XCTAssertEqual(table.sliceEnumerateCalls, (NSUInteger)2, @"one pass measures widths and one pass writes");
	XCTAssertEqual(table.fullEnumerateCalls, (NSUInteger)0, @"the text export never materializes the whole table");
	XCTAssertEqual(table.lastOffset, (NSUInteger)0);
	XCTAssertEqual(table.lastLimit, NSNotFound);
	XCTAssertTrue(MADTestTextNoStagingFiles(directory));
	[table closeConnections];
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

- (void)testTextExportMeasuresUnicodeWidthsByUTF16Units {
	NSString *directory = MADTestTextTemporaryDirectory();
	MADTestExportDocument *document = MADTestTextExportDocument(directory, @[@"u", @"tail"], @[
		@{ @"u": @"Cláudio", @"tail": @"1" },
		@{ @"u": @"日本語", @"tail": @"2" },
		@{ @"u": @"😀", @"tail": @"3" },
		@{ @"u": @"y\nz", @"tail": @"4" },
	], 4, nil);
	MADTestCountingTable *table = (MADTestCountingTable *)document.dataTable;
	NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"unicode.txt"]];
	NSError *error = nil;
	NSData *data = MADTestTextExportedData(document, url, &error);
	XCTAssertNotNil(data, @"%@", error);
	XCTAssertEqualObjects(MADTestTextStringFromData(data),
		@"(unknown driver) -- 2 columns, 4 rows\n\nu        tail\nCláudio  1\n日本語      2\n😀       3\ny\\nz     4\n");
	[table closeConnections];
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

- (void)testTextExportEscapesAndElidesAtMaximumValueLength {
	NSString *directory = MADTestTextTemporaryDirectory();
	MADTestExportDocument *document = MADTestTextExportDocument(directory, @[@"v"], @[
		@{ @"v": @"Cláudio" },
		@{ @"v": @"日本語" },
		@{ @"v": @"😀" },
		@{ @"v": @"a\tb\rc\nd" },
		@{ @"v": [@"a" stringByPaddingToLength: 400 withString: @"a" startingAtIndex: 0] },
		@{ @"v": [@"a" stringByPaddingToLength: 401 withString: @"a" startingAtIndex: 0] },
		@{ @"v": [[@"a" stringByPaddingToLength: 399 withString: @"a" startingAtIndex: 0] stringByAppendingString: @"\n"] },
		@{ @"v": [@"\n" stringByPaddingToLength: 400 withString: @"\n" startingAtIndex: 0] },
	], 8, nil);
	MADTestCountingTable *table = (MADTestCountingTable *)document.dataTable;
	NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"escape.txt"]];
	NSError *error = nil;
	NSData *data = MADTestTextExportedData(document, url, &error);
	XCTAssertNotNil(data, @"%@", error);
	NSMutableString *expected = [NSMutableString stringWithString:
		@"(unknown driver) -- 1 column, 8 rows\n\nv\nCláudio\n日本語\n😀\na\\tb\\rc\\nd\n"];
	NSString *a400 = [@"a" stringByPaddingToLength: 400 withString: @"a" startingAtIndex: 0];
	[expected appendFormat: @"%@\n%@...\n", a400, a400];
	[expected appendFormat: @"%@\\n\n", [@"a" stringByPaddingToLength: 399 withString: @"a" startingAtIndex: 0]];
	for (NSUInteger index = 0; index < 200; index++) [expected appendString: @"\\n"];
	[expected appendString: @"...\n"];
	XCTAssertEqualObjects(MADTestTextStringFromData(data), expected);
	[table closeConnections];
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

- (void)testTextExportEmptyResultAndReportedRowCount {
	NSString *emptyDirectory = MADTestTextTemporaryDirectory();
	MADTestExportDocument *emptyDocument = MADTestTextExportDocument(emptyDirectory, @[@"id", @"name"], @[], 0, nil);
	MADTestCountingTable *emptyTable = (MADTestCountingTable *)emptyDocument.dataTable;
	NSURL *emptyURL = [NSURL fileURLWithPath: [emptyDirectory stringByAppendingPathComponent: @"empty.txt"]];
	NSError *error = nil;
	NSData *emptyData = MADTestTextExportedData(emptyDocument, emptyURL, &error);
	XCTAssertNotNil(emptyData, @"%@", error);
	XCTAssertEqualObjects(MADTestTextStringFromData(emptyData),
		@"(unknown driver) -- 2 columns, 0 rows\n\nid  name\n");
	XCTAssertEqual(emptyTable.sliceEnumerateCalls, (NSUInteger)2);
	[emptyTable closeConnections];
	[[NSFileManager defaultManager] removeItemAtPath: emptyDirectory error: NULL];

	NSString *directory = MADTestTextTemporaryDirectory();
	MADTestExportDocument *document = MADTestTextExportDocument(directory, @[@"id"], @[
		@{ @"id": @1 }, @{ @"id": @2 },
	], 5, nil);
	MADTestCountingTable *table = (MADTestCountingTable *)document.dataTable;
	NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"count.txt"]];
	error = nil;
	NSData *data = MADTestTextExportedData(document, url, &error);
	XCTAssertNotNil(data, @"%@", error);
	XCTAssertEqualObjects(MADTestTextStringFromData(data),
		@"(unknown driver) -- 1 column, 5 rows\n\nid\n1\n2\n",
		@"the header keeps the source's row count exactly");
	[table closeConnections];
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

- (void)testTextExportNullsNumbersAndDeclaredDecimalScale {
	NSString *directory = MADTestTextTemporaryDirectory();
	MADTestDecimalSchemaField *amountField = [[MADTestDecimalSchemaField alloc] init];
	amountField.testDecimals = 2;
	MADTestExportDocument *document = MADTestTextExportDocument(directory, @[@"n", @"amount", @"text"], @[
		@{ @"n": [NSNull null], @"amount": [NSNull null], @"text": [NSNull null] },
		@{ @"n": @1, @"amount": @40, @"text": @"ok" },
		@{ @"n": @(-42), @"amount": [NSDecimalNumber decimalNumberWithString: @"1158.38"], @"text": @"x" },
		@{ @"n": @9007199254740993LL, @"amount": @1234.5, @"text": @"" },
	], 4, @{ @"amount": amountField });
	MADTestCountingTable *table = (MADTestCountingTable *)document.dataTable;
	NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"numbers.txt"]];
	NSError *error = nil;
	NSData *data = MADTestTextExportedData(document, url, &error);
	XCTAssertNotNil(data, @"%@", error);
	XCTAssertEqualObjects(MADTestTextStringFromData(data),
		@"(unknown driver) -- 3 columns, 4 rows\n\nn                 amount   text\n                           \n1                 40.00    ok\n-42               1158.38  x\n9007199254740993  1234.50  \n");
	[table closeConnections];
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

- (void)testTextExportReadFailuresPreserveDestinationAndCleanStaging {
	NSString *directory = MADTestTextTemporaryDirectory();
	MADTestExportDocument *document = MADTestTextExportDocument(directory, @[@"id"], @[
		@{ @"id": @1 }, @{ @"id": @2 }, @{ @"id": @3 },
	], 3, nil);
	MADTestCountingTable *table = (MADTestCountingTable *)document.dataTable;
	table.failAfterRow = 1;
	table.readError = [NSError errorWithDomain: @"MADTest" code: 11
									  userInfo: @{ NSLocalizedDescriptionKey: @"forced read failure" }];
	NSData *previous = [@"previous export bytes\n" dataUsingEncoding: NSUTF8StringEncoding];
	NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"failure.txt"]];

	XCTAssertTrue([previous writeToURL: url atomically: YES]);
	table.sliceEnumerateCalls = 0;
	table.fullEnumerateCalls = 0;
	NSError *error = nil;
	XCTAssertFalse([[[MADReportExporterText alloc] init] exportDocument: document toURL: url
																options: MADReportExportOptionsNone error: &error]);
	XCTAssertEqual(error.code, (NSInteger)11, @"the pass-one read error is returned");
	XCTAssertEqualObjects([NSData dataWithContentsOfURL: url], previous, @"a failed pass one leaves the destination");
	XCTAssertEqual(table.sliceEnumerateCalls, (NSUInteger)1, @"pass one failed before the write pass");
	XCTAssertEqual(table.fullEnumerateCalls, (NSUInteger)0);
	XCTAssertTrue(MADTestTextNoStagingFiles(directory));

	XCTAssertTrue([previous writeToURL: url atomically: YES]);
	table.sliceEnumerateCalls = 0;
	table.failOnSliceCall = 2;
	error = nil;
	XCTAssertFalse([[[MADReportExporterText alloc] init] exportDocument: document toURL: url
																options: MADReportExportOptionsNone error: &error]);
	XCTAssertEqual(error.code, (NSInteger)11, @"the pass-two read error is returned");
	XCTAssertEqualObjects([NSData dataWithContentsOfURL: url], previous, @"a failed pass two leaves the destination");
	XCTAssertEqual(table.sliceEnumerateCalls, (NSUInteger)2, @"both passes ran before pass two failed");
	XCTAssertTrue(MADTestTextNoStagingFiles(directory), @"the staging file is removed on a pass-two failure");
	[table closeConnections];
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

- (void)testTextExportStdoutAndAtomicReplacement {
	NSString *directory = MADTestTextTemporaryDirectory();
	MADTestExportDocument *document = MADTestTextExportDocument(directory, @[@"id", @"name"], @[
		@{ @"id": @1, @"name": @"a" }, @{ @"id": @2, @"name": @"b" },
	], 2, nil);
	MADTestCountingTable *table = (MADTestCountingTable *)document.dataTable;
	NSString *expected = @"(unknown driver) -- 2 columns, 2 rows\n\nid  name\n1   a\n2   b\n";
	NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"output.txt"]];
	XCTAssertTrue([[@"previous bytes\n" dataUsingEncoding: NSUTF8StringEncoding] writeToURL: url atomically: YES]);
	NSError *error = nil;
	NSData *data = MADTestTextExportedData(document, url, &error);
	XCTAssertNotNil(data, @"%@", error);
	XCTAssertEqualObjects(MADTestTextStringFromData(data), expected,
						  @"a successful export atomically replaces the destination");
	XCTAssertTrue(MADTestTextNoStagingFiles(directory));

	NSString *capturePath = [directory stringByAppendingPathComponent: @"stdout.bin"];
	fflush(stdout);
	int stdoutDescriptor = MADTestFileDescriptor(stdout);
	int savedDescriptor = MADTestDuplicateDescriptor(stdoutDescriptor);
	FILE *capture = fopen(capturePath.fileSystemRepresentation, "wb");
	XCTAssertTrue(capture != NULL && savedDescriptor >= 0, @"stdout capture could be set up");
	if (capture != NULL && savedDescriptor >= 0) {
		MADTestReplaceDescriptor(MADTestFileDescriptor(capture), stdoutDescriptor);
		NSError *exportError = nil;
		BOOL exported = [[[MADReportExporterText alloc] init] exportDocument: document
																	   toURL: nil
																	 options: MADReportExportOptionsNone
																	   error: &exportError];
		fflush(stdout);
		MADTestReplaceDescriptor(savedDescriptor, stdoutDescriptor);
		MADTestCloseDescriptor(savedDescriptor);
		fclose(capture);
		XCTAssertTrue(exported, @"%@", exportError);
	}
	XCTAssertEqualObjects([NSData dataWithContentsOfFile: capturePath],
						  [expected dataUsingEncoding: NSUTF8StringEncoding],
						  @"a nil URL streams the same bytes to stdout");

	NSString *destinationDirectory = [directory stringByAppendingPathComponent: @"destination-dir"];
	[[NSFileManager defaultManager] createDirectoryAtPath: destinationDirectory
							  withIntermediateDirectories: YES attributes: NULL error: NULL];
	error = nil;
	XCTAssertFalse([[[MADReportExporterText alloc] init] exportDocument: document
																   toURL: [NSURL fileURLWithPath: destinationDirectory]
																 options: MADReportExportOptionsNone error: &error]);
	XCTAssertNotNil(error, @"a destination that cannot be replaced reports the failure");
	XCTAssertTrue([[NSFileManager defaultManager] fileExistsAtPath: destinationDirectory]);
	XCTAssertTrue(MADTestTextNoStagingFiles(directory), @"the failed replacement cleans its staging file");
	[table closeConnections];
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

- (void)testFailedStdoutExportEmitsNothingAndBrokenConsumerReportsFailure {
	// A failure during rendering/streaming before the stdout copy emits nothing:
	// the writer spools to a private file and only copies after successful finish.
	NSString *directory = MADTestTextTemporaryDirectory();
	MADTestExportDocument *failing = MADTestTextExportDocument(directory, @[@"id"], @[
		@{ @"id": @1 }, @{ @"id": @2 }, @{ @"id": @3 },
	], 3, nil);
	MADTestCountingTable *failingTable = (MADTestCountingTable *)failing.dataTable;
	failingTable.failAfterRow = 1;
	failingTable.readError = [NSError errorWithDomain:@"MADTest" code:11
											  userInfo:@{ NSLocalizedDescriptionKey: @"forced stdout pre-copy failure" }];
	NSString *capturePath = [directory stringByAppendingPathComponent:@"failed-stdout.bin"];
	fflush(stdout);
	int stdoutDescriptor = MADTestFileDescriptor(stdout);
	int savedDescriptor = MADTestDuplicateDescriptor(stdoutDescriptor);
	FILE *capture = fopen(capturePath.fileSystemRepresentation, "wb");
	XCTAssertTrue(capture != NULL && savedDescriptor >= 0, @"stdout capture could be set up");
	if (capture != NULL && savedDescriptor >= 0) {
		MADTestReplaceDescriptor(MADTestFileDescriptor(capture), stdoutDescriptor);
		NSError *error = nil;
		BOOL exported = [[[MADReportExporterText alloc] init] exportDocument:failing
																	  toURL:nil
																	options:MADReportExportOptionsNone
																	  error:&error];
		fflush(stdout);
		MADTestReplaceDescriptor(savedDescriptor, stdoutDescriptor);
		MADTestCloseDescriptor(savedDescriptor);
		fclose(capture);
		XCTAssertFalse(exported, @"the failing stdout export reports failure");
		XCTAssertEqual(error.code, (NSInteger)11);
	}
	XCTAssertEqualObjects([NSData dataWithContentsOfFile:capturePath], [NSData data],
						  @"a failure before commit emits no bytes to the stream");
	XCTAssertTrue(MADTestTextNoStagingFiles(directory), @"the failed stdout spool is removed");
	[failingTable closeConnections];

#if !defined(_WIN32)
	// A non-seekable consumer that has already gone away cannot receive retracted
	// bytes: the final copy fails with EPIPE, and the exporter reports that failure.
	MADTestExportDocument *success = MADTestTextExportDocument(directory, @[@"id"], @[
		@{ @"id": @1 }, @{ @"id": @2 },
	], 2, nil);
	MADTestCountingTable *successTable = (MADTestCountingTable *)success.dataTable;
	int pipeDescriptors[2] = { -1, -1 };
	if (pipe(pipeDescriptors) == 0) {
		close(pipeDescriptors[0]); // no reader: writes fail with EPIPE
		void (*previousHandler)(int) = signal(SIGPIPE, SIG_IGN);
		fflush(stdout);
		int stdoutDescriptor2 = MADTestFileDescriptor(stdout);
		int savedDescriptor2 = MADTestDuplicateDescriptor(stdoutDescriptor2);
		MADTestReplaceDescriptor(pipeDescriptors[1], stdoutDescriptor2);
		close(pipeDescriptors[1]);
		NSError *error = nil;
		BOOL exported = [[[MADReportExporterText alloc] init] exportDocument:success
																	  toURL:nil
																	options:MADReportExportOptionsNone
																	  error:&error];
		MADTestReplaceDescriptor(savedDescriptor2, stdoutDescriptor2);
		MADTestCloseDescriptor(savedDescriptor2);
		signal(SIGPIPE, previousHandler);
		XCTAssertFalse(exported, @"a closed non-seekable consumer makes the export fail");
		XCTAssertNotNil(error, @"the broken-pipe write failure is reported");
		XCTAssertTrue(MADTestTextNoStagingFiles(directory), @"the broken-pipe spool is removed");
	}
	[successTable closeConnections];
#endif
	[[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
}

- (void)testTextExportStreamsAcrossChunkBoundaries {
	NSString *directory = MADTestTextTemporaryDirectory();
	NSString *tail = [@"x" stringByPaddingToLength: 396 withString: @"x" startingAtIndex: 0];
	NSMutableArray <NSDictionary *> *rows = [NSMutableArray arrayWithCapacity: 700];
	NSMutableString *expected = [NSMutableString stringWithString:
		@"(unknown driver) -- 1 column, 700 rows\n\nv\n"];
	for (NSUInteger index = 0; index < 700; index++) {
		NSString *value = [NSString stringWithFormat: @"%04lu%@", (unsigned long)index, tail];
		[rows addObject: @{ @"v": value }];
		[expected appendFormat: @"%@\n", value];
	}
	MADTestExportDocument *document = MADTestTextExportDocument(directory, @[@"v"], rows, 700, nil);
	MADTestCountingTable *table = (MADTestCountingTable *)document.dataTable;
	NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"chunks.txt"]];
	NSError *error = nil;
	NSData *data = MADTestTextExportedData(document, url, &error);
	XCTAssertNotNil(data, @"%@", error);
	XCTAssertEqualObjects(MADTestTextStringFromData(data), expected);
	XCTAssertGreaterThan(data.length, (NSUInteger)262144, @"the output crosses the streaming buffer size");
	[table closeConnections];
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

- (void)testRenderedExportsRejectFailedAggregateAndPreserveDestination {
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADRenderTestAggregateDocument(@[
		@"'99999999999999999999999999999999999999'",
		@"'99999999999999999999999999999999999998'"], &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	NSArray *formats = @[@"json-report", @"html", @"html-flow", @"pdf"];
	NSData *sentinel = [@"existing destination" dataUsingEncoding:NSUTF8StringEncoding];
	for (NSString *format in formats) {
		NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
		[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
		NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent:
			[NSString stringWithFormat: @"existing.%@", format]]];
		XCTAssertTrue([sentinel writeToURL:url atomically:YES]);
		Class <MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: format];
		XCTAssertNotNil(exporterClass);
		id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
		NSError *renderError = nil;
		BOOL exported = [exporter exportDocument: document toURL: url options: MADReportExportOptionsNone error: &renderError];
		XCTAssertFalse(exported, @"%@ must reject a failed aggregate", format);
		XCTAssertNotNil(renderError, @"%@ must report the aggregate failure", format);
		XCTAssertEqualObjects(renderError.domain, MADReportRenderErrorDomain, @"%@", format);
		XCTAssertEqual(renderError.code, MADReportRenderErrorAggregateQueryFailed, @"%@", format);
		XCTAssertEqualObjects(renderError.userInfo[MADReportRenderAggregateFunctionErrorKey], @"SUM", @"%@", format);
		XCTAssertNotNil(renderError.userInfo[MADReportRenderElementIdentifierErrorKey], @"%@", format);
		XCTAssertNotNil(renderError.userInfo[MADReportRenderPageIndexErrorKey], @"%@", format);
		NSString *field = renderError.userInfo[MADReportRenderAggregateFieldErrorKey];
		XCTAssertTrue([field isKindOfClass:[NSString class]] && [field containsString:@"amount"], @"%@: %@", format, field);
		NSError *underlying = renderError.userInfo[NSUnderlyingErrorKey];
		XCTAssertNotNil(underlying, @"%@", format);
		XCTAssertGreaterThan(underlying.localizedFailureReason.length, 0u, @"%@", format);
		NSData *after = [NSData dataWithContentsOfURL: url];
		XCTAssertEqualObjects(after, sentinel, @"%@ leaves the existing destination byte-for-byte unchanged", format);
		NSArray<NSString *> *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath: directory error: NULL];
		for (NSString *name in files) {
			XCTAssertFalse([name hasPrefix:@".mad-export-"] || [name hasPrefix:@".mad-pdf-"],
						   @"%@ left no staging file %@", format, name);
		}
	}
}

- (void)testRenderedExportsShowValidNegativeZeroAndNullAggregates {
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADRenderTestAggregateDocument(@[@"0.00", @"-15.25", @"10.50"], &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;
	NSURL *url = MADReportExporterOutputURL(@"valid-aggregate.json-report");
	MADReportExporterJSONReport *exporter = [[MADReportExporterJSONReport alloc] init];
	NSError *error = nil;
	XCTAssertTrue([exporter exportDocument: document toURL: url options: MADReportExportOptionsNone error: &error], @"%@", error);
	NSData *data = [NSData dataWithContentsOfURL: url];
	NSDictionary *root = data != nil ? [NSJSONSerialization JSONObjectWithData: data options: 0 error: NULL] : nil;
	NSMutableArray<NSString *> *aggregateTexts = [NSMutableArray array];
	for (NSDictionary *page in root[@"report"][@"pages"]) {
		for (NSDictionary *section in page[@"sections"]) {
			for (NSDictionary *row in section[@"rows"]) {
				for (NSDictionary *line in row[@"lines"]) {
					if ([line[@"kind"] isEqualToString:@"Aggregate"] && [line[@"text"] isKindOfClass:[NSString class]]) {
						[aggregateTexts addObject: line[@"text"]];
					}
				}
			}
		}
	}
	XCTAssertTrue([aggregateTexts containsObject:@"-4.75"], @"aggregates: %@", aggregateTexts);

	MADHeadlessDocument *precisionDocument = MADRenderTestAggregateDocument(
		@[@"'0.10'", @"'0.20'", @"'9007199254740992.01'", @"'-0.01'"], &errorDescription);
	XCTAssertNotNil(precisionDocument, @"%@", errorDescription);
	if (precisionDocument == nil) return;
	NSURL *precisionURL = MADReportExporterOutputURL(@"precision-aggregate.json-report");
	MADReportExporterJSONReport *precisionExporter = [[MADReportExporterJSONReport alloc] init];
	error = nil;
	XCTAssertTrue([precisionExporter exportDocument: precisionDocument toURL: precisionURL options: MADReportExportOptionsNone error: &error], @"%@", error);
	NSData *precisionData = [NSData dataWithContentsOfURL: precisionURL];
	NSDictionary *precisionRoot = precisionData != nil ? [NSJSONSerialization JSONObjectWithData: precisionData options: 0 error: NULL] : nil;
	NSMutableArray<NSString *> *precisionTexts = [NSMutableArray array];
	for (NSDictionary *page in precisionRoot[@"report"][@"pages"]) {
		for (NSDictionary *section in page[@"sections"]) {
			for (NSDictionary *row in section[@"rows"]) {
				for (NSDictionary *line in row[@"lines"]) {
					if ([line[@"kind"] isEqualToString:@"Aggregate"] && [line[@"text"] isKindOfClass:[NSString class]]) {
						[precisionTexts addObject: line[@"text"]];
					}
				}
			}
		}
	}
	XCTAssertTrue([precisionTexts containsObject:@"9007199254740992.30"], @"high-precision aggregates: %@", precisionTexts);

	MADHeadlessDocument *tieDocument = MADRenderTestAggregateDocumentWithFunction(
		@[@"'0'", @"'0.000001'"], @"TEXT MAD_DECIMAL(38,6)", MTAggregateFunctionTypeMean, &errorDescription);
	XCTAssertNotNil(tieDocument, @"%@", errorDescription);
	if (tieDocument == nil) return;
	NSURL *tieURL = MADReportExporterOutputURL(@"tie-aggregate.json-report");
	MADReportExporterJSONReport *tieExporter = [[MADReportExporterJSONReport alloc] init];
	error = nil;
	XCTAssertTrue([tieExporter exportDocument: tieDocument toURL: tieURL options: MADReportExportOptionsNone error: &error], @"%@", error);
	NSData *tieData = [NSData dataWithContentsOfURL: tieURL];
	NSDictionary *tieRoot = tieData != nil ? [NSJSONSerialization JSONObjectWithData: tieData options: 0 error: NULL] : nil;
	NSMutableArray<NSString *> *tieTexts = [NSMutableArray array];
	for (NSDictionary *page in tieRoot[@"report"][@"pages"]) {
		for (NSDictionary *section in page[@"sections"]) {
			for (NSDictionary *row in section[@"rows"]) {
				for (NSDictionary *line in row[@"lines"]) {
					if ([line[@"kind"] isEqualToString:@"Aggregate"] && [line[@"text"] isKindOfClass:[NSString class]]) {
						[tieTexts addObject: line[@"text"]];
					}
				}
			}
		}
	}
	XCTAssertEqualObjects(tieTexts, (@[ @"0.000001" ]), @"the half tie rounds away from zero");

	MADHeadlessDocument *nullDocument = MADRenderTestAggregateDocument(@[@"NULL", @"NULL"], &errorDescription);
	XCTAssertNotNil(nullDocument, @"%@", errorDescription);
	if (nullDocument == nil) return;
	NSURL *nullURL = MADReportExporterOutputURL(@"null-aggregate.html");
	MADReportExporterHTML *htmlExporter = [[MADReportExporterHTML alloc] init];
	error = nil;
	XCTAssertTrue([htmlExporter exportDocument: nullDocument toURL: nullURL options: MADReportExportOptionsNone error: &error], @"%@", error);
	NSString *html = [NSString stringWithContentsOfURL: nullURL encoding: NSUTF8StringEncoding error: NULL];
	XCTAssertNotNil(html);
	XCTAssertFalse([html containsString:@"<null>"], @"a NULL aggregate is empty, not <null>");

	MADHeadlessDocument *emptyDocument = MADRenderTestAggregateDocument(@[], &errorDescription);
	XCTAssertNotNil(emptyDocument, @"%@", errorDescription);
	if (emptyDocument == nil) return;
	NSURL *emptyURL = MADReportExporterOutputURL(@"empty-aggregate.html");
	error = nil;
	XCTAssertTrue([htmlExporter exportDocument: emptyDocument toURL: emptyURL options: MADReportExportOptionsNone error: &error], @"%@", error);
}

- (void)testComposedReportAggregateErrorsAndValidResult {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSString *errorDescription = nil;
	MADHeadlessDocument *valid = MADCompositionComposedDocument(directory, &errorDescription);
	XCTAssertNotNil(valid, @"%@", errorDescription);
	if (valid == nil) return;

	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: valid.storeContext];
	NSArray<RptqQueryField *> *outputs = [model orderedCompositionOutputsWithError:NULL];
	RptqQueryField *invoiceId = nil;
	for (RptqQueryField *field in outputs) {
		if ([field.outputKey isEqualToString:@"invoice_id"]) invoiceId = field;
	}
	XCTAssertNotNil(invoiceId);
	XCTAssertTrue(MADRenderTestAddAggregateForField(valid, invoiceId, MTAggregateFunctionTypeSum));

	NSError *refreshError = nil;
	MADOperationRefreshComposed *refresh = [[MADOperationRefreshComposed alloc] initWithDocument: valid];
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation: refresh];
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow: 60];
	while (queue.operationCount > 0 && deadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.02]];
	}
	XCTAssertEqual(refresh.errors.count, (NSUInteger)0, @"%@", refresh.errors.firstObject);
	XCTAssertNil(refreshError);
	XCTAssertNotNil(valid.currentResult);

	NSURL *validURL = MADReportExporterOutputURL(@"composed-aggregate.html");
	MADReportExporterHTML *htmlExporter = [[MADReportExporterHTML alloc] init];
	NSError *exportError = nil;
	XCTAssertTrue([htmlExporter exportDocument: valid toURL: validURL options: MADReportExportOptionsNone error: &exportError], @"%@", exportError);
	NSString *validHTML = [NSString stringWithContentsOfURL: validURL encoding: NSUTF8StringEncoding error: NULL];
	XCTAssertTrue([validHTML containsString:@">7<"], @"the composed SUM(invoice_id) renders 7");

	// A composed aggregate whose output key is absent from the composed result
	// table must fail the page walk instead of rendering blank.
	NSString *badDirectory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: badDirectory withIntermediateDirectories: YES attributes: NULL error: NULL];
	MADHeadlessDocument *bad = MADCompositionComposedDocument(badDirectory, &errorDescription);
	XCTAssertNotNil(bad, @"%@", errorDescription);
	if (bad == nil) return;
	RptqStoreContext *badContext = bad.storeContext;
	RptqDocument *badModel = [RptqDocument newDocumentReadFromManagedObjectContext: badContext];
	RptqQueryField *badField = (RptqQueryField *)[badContext insertObjectForEntity: @"RptqQueryField" identifier: 0];
	badField.outputKey = @"missing_amount";
	XCTAssertTrue(MADRenderTestAddAggregateForField(bad, badField, MTAggregateFunctionTypeSum));
	MADOperationRefreshComposed *badRefresh = [[MADOperationRefreshComposed alloc] initWithDocument: bad];
	MADOperationQueue *badQueue = [[MADOperationQueue alloc] init];
	badQueue.maxConcurrentOperationCount = 1;
	[badQueue addOperation: badRefresh];
	deadline = [NSDate dateWithTimeIntervalSinceNow: 60];
	while (badQueue.operationCount > 0 && deadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.02]];
	}
	XCTAssertEqual(badRefresh.errors.count, (NSUInteger)0, @"%@", badRefresh.errors.firstObject);
	NSData *sentinel = [@"composed existing" dataUsingEncoding:NSUTF8StringEncoding];
	for (NSString *format in @[@"json-report", @"html", @"html-flow", @"pdf"]) {
		NSURL *badURL = MADReportExporterOutputURL([@"composed-bad." stringByAppendingString: format]);
		XCTAssertTrue([sentinel writeToURL:badURL atomically:YES]);
		Class <MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: format];
		XCTAssertNotNil(exporterClass, @"%@ exporter is registered", format);
		id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
		exportError = nil;
		XCTAssertFalse([exporter exportDocument: bad toURL: badURL options: MADReportExportOptionsNone error: &exportError],
					   @"the composed aggregate failure must fail %@", format);
		XCTAssertEqualObjects(exportError.domain, MADReportRenderErrorDomain, @"%@", format);
		XCTAssertEqual(exportError.code, MADReportRenderErrorAggregateDefinitionInvalid,
					   @"%@ unexpected code %ld", format, (long)exportError.code);
		XCTAssertNotNil(exportError.userInfo[MADReportRenderElementIdentifierErrorKey], @"%@", format);
		XCTAssertEqualObjects(exportError.userInfo[MADReportRenderAggregateFunctionErrorKey], @"SUM", @"%@", format);
		XCTAssertEqualObjects([NSData dataWithContentsOfURL:badURL], sentinel, @"%@ preserved destination", format);
	}
}

#pragma mark - Element baseline

static RptqQueryGroup *MADGroupedAddGroup(RptqStoreContext *context, RptqQuery *query, RptqQueryField *field) {
	RptqQueryGroup *group = [RptqQueryGroup newQueryGroupQueryWithSortOrder:MADSortOrderAccending
												   andManagedObjectContext:context];
	group.hasField = field;
	group.inQuery = query;
	[query addHasQueryGroupsObject:group];
	return group;
}

static RptqDocumentSection *MADGroupedAddBand(RptqStoreContext *context, RptqQueryGroup *group,
											  MADDocumentSectionType type) {
	RptqDocumentSection *section = [RptqDocumentSection newDocumentSectionOfType:type
													  forManagedObjectContext:context];
	section.inGroup = group;
	RptqDocumentSectionRows *row = [RptqDocumentSectionRows newDocumentSectionRowsForManagedObjectContext:context];
	row.inSection = section;
	[section addHasRowsFixed:row];
	[group addHasSectionObject:section];
	[section setInterfaceHeight:30.0];
	return section;
}

static RptqDocumentElementAggregate *MADGroupedAggregate(RptqStoreContext *context, RptqQueryField *field,
														MTAggregateFunctionType function,
														MTAggregateGroupByType groupType, int32_t groupNumber) {
	RptqDocumentElementAggregate *aggregate =
		(RptqDocumentElementAggregate *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementAggregate class]) identifier:0];
	aggregate.type = MADPrintPageElementTypeAggregate;
	aggregate.aggregateField = field;
	aggregate.functionType = function;
	aggregate.groupType = groupType;
	aggregate.groupNumber = groupNumber;
	return aggregate;
}

static void AppleBaselineAddElement(RptqStoreContext *context, RptqDocumentSection *section,
									RptqDocumentElement *element, CGFloat x, CGFloat y,
									CGFloat width, CGFloat height) {
	[element setSizeWidth:(float)width height:(float)height];
	[section addDocumentObject:element withDropPoint:CGPointMake(x, y) managedObjectContext:context];
	[element setOriginPoint:CGPointMake(x, y)];
	element.inSectionRow = section.hasRows.firstObject;
}

static RptqDocumentElementLabel *AppleBaselineAddStaticLabel(RptqStoreContext *context,
															 RptqDocumentSection *section,
															 NSString *text, CGFloat x, CGFloat y,
															 CGFloat width, CGFloat height) {
	RptqDocumentElementLabel *label =
		(RptqDocumentElementLabel *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementLabel class]) identifier:0];
	label.type = MADPrintPageElementTypeLabelStatic;
	label.text = text;
	AppleBaselineAddElement(context, section, label, x, y, width, height);
	return label;
}

static RptqDocumentElementLabelDataField *AppleBaselineDataField(RptqStoreContext *context,
																 RptqQueryField *field) {
	RptqDocumentElementLabelDataField *element =
		(RptqDocumentElementLabelDataField *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementLabelDataField class]) identifier:0];
	element.type = MADPrintPageElementTypeLabelDynamic;
	element.referencesQueryField = field;
	return element;
}

static NSData *AppleBaselineExportData(id document, Class <MADReportExporting> exporterClass,
									   NSString *name, MADReportExportOptions options) {
	NSURL *url = MADReportExporterOutputURL(name);
	id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
	NSError *error = nil;
	if (![exporter exportDocument:document toURL:url options:options error:&error]) {
		XCTFail(@"the %@ export failed: %@", name, error);
		return nil;
	}
	return [NSData dataWithContentsOfURL:url];
}

static NSDictionary *AppleBaselineExportJSON(id document, Class <MADReportExporting> exporterClass,
											 NSString *name) {
	NSData *data = AppleBaselineExportData(document, exporterClass, name, MADReportExportOptionsDeterministic);
	return data != nil ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
}

static NSArray<NSDictionary *> *AppleBaselineLines(NSDictionary *reportRoot) {
	NSMutableArray<NSDictionary *> *lines = [NSMutableArray array];
	NSArray *pages = reportRoot[@"report"][@"pages"];
	if (![pages isKindOfClass:[NSArray class]]) return lines;
	for (NSDictionary *page in pages) {
		for (NSDictionary *section in page[@"sections"]) {
			for (NSDictionary *row in section[@"rows"]) {
				for (NSDictionary *line in row[@"lines"]) {
					NSMutableDictionary *decorated = [line mutableCopy];
					decorated[@"_sectionType"] = section[@"type"] ?: @"";
					decorated[@"_groupLevel"] = section[@"groupLevel"] ?: [NSNull null];
					decorated[@"_page"] = page[@"index"] ?: @0;
					[lines addObject:decorated];
				}
			}
		}
	}
	return lines;
}

static NSString *AppleBaselineLineText(NSDictionary *line) {
	id text = line[@"text"];
	return [text isKindOfClass:[NSString class]] ? text : nil;
}

static NSString *AppleBaselineColumnKeyForName(NSArray *columns, NSString *name) {
	for (NSDictionary *column in columns) {
		NSString *key = column[@"key"];
		if (![key isKindOfClass:[NSString class]]) continue;
		NSString *leaf = key;
		NSRange dot = [key rangeOfString:@"." options:NSBackwardsSearch];
		if (dot.location != NSNotFound) leaf = [key substringFromIndex:dot.location + 1];
		leaf = [leaf stringByReplacingOccurrencesOfString:@"\"" withString:@""];
		if ([leaf isEqualToString:name]) return key;
	}
	return nil;
}

static NSUInteger AppleBaselineCountOccurrences(NSString *haystack, NSString *needle) {
	if (haystack.length == 0 || needle.length == 0) return 0;
	NSUInteger count = 0;
	NSRange search = NSMakeRange(0, haystack.length);
	while (search.length > 0) {
		NSRange found = [haystack rangeOfString:needle options:0 range:search];
		if (found.location == NSNotFound) break;
		count++;
		NSUInteger next = found.location + found.length;
		search = NSMakeRange(next, haystack.length - next);
	}
	return count;
}

static NSData *AppleBaselinePNGTransparent(void) {
	return [[NSData alloc] initWithBase64EncodedString:
			@"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
											   options: 0];
}

static NSData *AppleBaselinePNGRed(void) {
	return [[NSData alloc] initWithBase64EncodedString:
			@"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR42mP4z8AAAAMBAQD3A0FDAAAAAElFTkSuQmCC"
											   options: 0];
}

- (void)testElementBaselineTextValuesFormattingStyleAndRepeatedExports {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:NULL error:NULL];
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"values.sqlite"]];
	XCTAssertTrue(MADCompositionCreateSource(sourceURL, @[
		@"CREATE TABLE items (id INTEGER, name TEXT, amount \"TEXT MAD_DECIMAL(38,2)\", qty INTEGER, note TEXT);",
		@"INSERT INTO items VALUES (1, 'Alpha', '9007199254740992.01', 0, NULL);",
		@"INSERT INTO items VALUES (2, 'Alpha', '0.10', 0, '');",
		@"INSERT INTO items VALUES (3, '', '0.00', 7, 'x');",
		@"INSERT INTO items VALUES (4, NULL, NULL, 0, 'x');"]), @"the value source is written");
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionDocument(@"Values.mad", sourceURL, @"items",
														   @[@"id", @"name", @"amount", @"qty", @"note"],
														   &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;

	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *idField = query ? MADCompositionFieldNamed(query, @"id") : nil;
	RptqQueryField *nameField = query ? MADCompositionFieldNamed(query, @"name") : nil;
	RptqQueryField *amountField = query ? MADCompositionFieldNamed(query, @"amount") : nil;
	RptqQueryField *qtyField = query ? MADCompositionFieldNamed(query, @"qty") : nil;
	RptqQueryField *noteField = query ? MADCompositionFieldNamed(query, @"note") : nil;
	RptqDocumentSection *header = model.hasPageHeaderSection;
	RptqDocumentSection *detail = model.hasDetailSection;
	XCTAssertTrue(idField && nameField && amountField && qtyField && noteField && header && detail);
	if (!(idField && nameField && amountField && qtyField && noteField && header && detail)) return;

	AppleBaselineAddStaticLabel(context, header, @"REPORT TITLE", 8, 2, 120, 16);
	AppleBaselineAddStaticLabel(context, detail, @"ROW", 8, 2, 24, 14);
	AppleBaselineAddElement(context, detail, AppleBaselineDataField(context, idField), 36, 2, 24, 14);
	RptqDocumentElementLabelDataField *nameElement = AppleBaselineDataField(context, nameField);
	AppleBaselineAddElement(context, detail, nameElement, 64, 2, 70, 14);
	RptqDocumentElementLabelDataField *boldNameElement = AppleBaselineDataField(context, nameField);
	boldNameElement.fontsize = 18.0;
	if (boldNameElement.textStyle != nil) boldNameElement.textStyle.bold = YES;
	AppleBaselineAddElement(context, detail, boldNameElement, 140, 2, 70, 14);
	AppleBaselineAddElement(context, detail, AppleBaselineDataField(context, noteField), 220, 2, 70, 14);
	AppleBaselineAddElement(context, detail, AppleBaselineDataField(context, qtyField), 300, 2, 70, 14);
	AppleBaselineAddElement(context, detail, AppleBaselineDataField(context, amountField), 380, 2, 120, 14);

	NSError *error = nil;
	XCTAssertTrue([context save:&error], @"%@", error);
	[document invalidateQueryAndModelCaches];
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);

	NSData *rawData = AppleBaselineExportData(document, [MADReportExporterJSON class], @"values-raw.json",
											  MADReportExportOptionsDeterministic);
	XCTAssertNotNil(rawData);
	if (rawData == nil) return;
	NSString *rawText = [[NSString alloc] initWithData:rawData encoding:NSUTF8StringEncoding];
	NSDictionary *raw = [NSJSONSerialization JSONObjectWithData:rawData options:0 error:NULL];
	XCTAssertTrue([raw isKindOfClass:[NSDictionary class]]);
	if (![raw isKindOfClass:[NSDictionary class]]) return;
	NSString *idKey = AppleBaselineColumnKeyForName(raw[@"columns"], @"id");
	NSString *nameKey = AppleBaselineColumnKeyForName(raw[@"columns"], @"name");
	NSString *amountKey = AppleBaselineColumnKeyForName(raw[@"columns"], @"amount");
	NSString *qtyKey = AppleBaselineColumnKeyForName(raw[@"columns"], @"qty");
	NSString *noteKey = AppleBaselineColumnKeyForName(raw[@"columns"], @"note");
	XCTAssertTrue(idKey && nameKey && amountKey && qtyKey && noteKey);
	NSMutableDictionary<NSString *, NSDictionary *> *rawByID = [NSMutableDictionary dictionary];
	for (NSDictionary *row in raw[@"rows"]) rawByID[[NSString stringWithFormat:@"%@", row[idKey]]] = row;
	XCTAssertEqual(rawByID.count, (NSUInteger)4);
	XCTAssertEqualObjects(rawByID[@"2"][noteKey], @"");
	XCTAssertEqual(rawByID[@"1"][noteKey], [NSNull null]);
	XCTAssertEqualObjects(rawByID[@"3"][nameKey], @"");
	XCTAssertEqual(rawByID[@"4"][nameKey], [NSNull null]);
	XCTAssertEqual(rawByID[@"4"][amountKey], [NSNull null]);
	XCTAssertEqualObjects([rawByID[@"1"][qtyKey] stringValue], @"0");
	XCTAssertEqualObjects([rawByID[@"3"][qtyKey] stringValue], @"7");
	XCTAssertTrue([rawText rangeOfString:@"9007199254740992.01"].location != NSNotFound);
	XCTAssertTrue([rawText rangeOfString:@"0.10"].location != NSNotFound);
	XCTAssertTrue([rawText rangeOfString:@"0.00"].location != NSNotFound);

	NSDictionary *reportRoot = AppleBaselineExportJSON(document, [MADReportExporterJSONReport class], @"values.report.json");
	XCTAssertTrue([reportRoot isKindOfClass:[NSDictionary class]]);
	if (![reportRoot isKindOfClass:[NSDictionary class]]) return;
	NSMutableArray<NSArray<NSString *> *> *bodyRows = [NSMutableArray array];
	BOOL literalHeader = NO;
	for (NSDictionary *line in AppleBaselineLines(reportRoot)) {
		if ([line[@"kind"] isEqualToString:@"LabelStatic"] &&
			[AppleBaselineLineText(line) isEqualToString:@"REPORT TITLE"]) literalHeader = YES;
	}
	for (NSDictionary *page in reportRoot[@"report"][@"pages"]) {
		for (NSDictionary *section in page[@"sections"]) {
			if (![section[@"type"] isEqualToString:@"Body"]) continue;
			for (NSDictionary *row in section[@"rows"]) {
				NSArray *rowLines = [row[@"lines"] sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
					double ax = [a[@"frame"][0] doubleValue], bx = [b[@"frame"][0] doubleValue];
					return ax < bx ? NSOrderedAscending : (ax > bx ? NSOrderedDescending : NSOrderedSame);
				}];
				NSMutableArray<NSString *> *texts = [NSMutableArray array];
				for (NSDictionary *line in rowLines) {
					if ([line[@"kind"] isEqualToString:@"LabelStatic"] || [line[@"kind"] isEqualToString:@"LabelDynamic"]) {
						[texts addObject: AppleBaselineLineText(line) ?: @""];
					}
				}
				[bodyRows addObject: texts];
			}
		}
	}
	XCTAssertTrue(literalHeader, @"the literal header label renders");
	NSArray<NSArray<NSString *> *> *expectedRows = @[
		@[ @"ROW", @"1", @"Alpha", @"Alpha", @"", @"0", @"9007199254740992.01" ],
		@[ @"ROW", @"2", @"Alpha", @"Alpha", @"", @"0", @"0.10" ],
		@[ @"ROW", @"3", @"", @"", @"x", @"7", @"0.00" ],
		@[ @"ROW", @"4", @"", @"", @"x", @"0", @"" ],
	];
	XCTAssertEqualObjects(bodyRows, expectedRows, @"literal, bound, repeated, NULL, empty, zero and exact decimals render");
	XCTAssertEqualObjects(nameElement.referencesQueryField, nameField);
	XCTAssertEqualObjects(boldNameElement.referencesQueryField, nameField);
	XCTAssertTrue(boldNameElement.fontsize == 18.0 && boldNameElement.textStyle.bold);

	NSData *htmlData = AppleBaselineExportData(document, [MADReportExporterHTML class], @"values.html",
											   MADReportExportOptionsDeterministic);
	XCTAssertNotNil(htmlData);
	if (htmlData == nil) return;
	NSString *html = [[NSString alloc] initWithData:htmlData encoding:NSUTF8StringEncoding];
	XCTAssertTrue([html rangeOfString:@"font-weight:bold"].location != NSNotFound);
	XCTAssertTrue([html rangeOfString:@"font-size:18pt"].location != NSNotFound);
	XCTAssertEqual(AppleBaselineCountOccurrences(html, @">Alpha<"), (NSUInteger)4);
	NSData *reportAgain = AppleBaselineExportData(document, [MADReportExporterJSONReport class],
												  @"repeat.report.json", MADReportExportOptionsDeterministic);
	NSData *reportAgain2 = AppleBaselineExportData(document, [MADReportExporterJSONReport class],
												   @"repeat2.report.json", MADReportExportOptionsDeterministic);
	XCTAssertTrue(reportAgain != nil && [reportAgain isEqualToData:reportAgain2]);
	NSData *htmlAgain = AppleBaselineExportData(document, [MADReportExporterHTML class],
												@"values-again.html", MADReportExportOptionsDeterministic);
	XCTAssertTrue(htmlAgain != nil && [htmlAgain isEqualToData:htmlData]);
	XCTAssertEqualObjects(nameElement.referencesQueryField, nameField);
}

- (void)testElementBaselineSaveReopenAndUnsupportedPreservation {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:NULL error:NULL];
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"items.sqlite"]];
	XCTAssertTrue(MADCompositionCreateSource(sourceURL, @[
		@"CREATE TABLE items (id INTEGER, name TEXT);",
		@"INSERT INTO items VALUES (1, 'one');",
		@"INSERT INTO items VALUES (2, 'two');"]));
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionDocument(@"Reopen.mad", sourceURL, @"items", @[@"id", @"name"], &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *nameField = query ? MADCompositionFieldNamed(query, @"name") : nil;
	RptqDocumentSection *detail = model.hasDetailSection;
	RptqDocumentSection *header = model.hasPageHeaderSection;
	XCTAssertTrue(nameField && detail && header);
	if (!(nameField && detail && header)) return;

	AppleBaselineAddStaticLabel(context, header, @"KEEP HEADER", 8, 2, 120, 16);
	AppleBaselineAddStaticLabel(context, detail, @"KEEP DETAIL", 8, 2, 120, 16);
	RptqDocumentElementLabelDataField *nameElement = AppleBaselineDataField(context, nameField);
	nameElement.fontsize = 11.0;
	if (nameElement.textStyle != nil) nameElement.textStyle.bold = YES;
	AppleBaselineAddElement(context, detail, nameElement, 140, 2, 80, 16);
	RptqDocumentElementFormula *formula = (RptqDocumentElementFormula *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementFormula class]) identifier:0];
	formula.type = MADPrintPageElementTypeFormula;
	formula.name = @"Margin";
	formula.source = @"amount * 2";
	AppleBaselineAddElement(context, detail, formula, 8, 24, 80, 16);
	RptqDocumentElementLabelLink *link = (RptqDocumentElementLabelLink *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementLabelLink class]) identifier:0];
	link.type = MADPrintPageElementTypeLabelLink;
	link.text = @"Open report";
	link.url = @"https://example.invalid/report";
	AppleBaselineAddElement(context, detail, link, 100, 24, 100, 16);

	NSError *error = nil;
	XCTAssertTrue([context save:&error], @"%@", error);
	[document invalidateQueryAndModelCaches];
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
	NSURL *savedURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"Saved.mad"]];
	XCTAssertTrue([document writeToURL:savedURL reproducible:NO error:&error], @"%@", error);
	MADHeadlessDocument *reopened = [MADHeadlessDocument documentWithContentsOfURL:savedURL error:&error];
	XCTAssertNotNil(reopened, @"%@", error);
	if (reopened == nil) return;
	XCTAssertTrue(MADReportExporterRefreshDocument(reopened, &error), @"%@", error);

	RptqDocumentElementFormula *reopenedFormula = nil;
	for (id object in [reopened.storeContext objectsForEntity:NSStringFromClass([RptqDocumentElementFormula class])]) {
		if ([object isKindOfClass:[RptqDocumentElementFormula class]]) { reopenedFormula = object; break; }
	}
	RptqDocumentElementLabelLink *reopenedLink = nil;
	for (id object in [reopened.storeContext objectsForEntity:NSStringFromClass([RptqDocumentElementLabelLink class])]) {
		if ([object isKindOfClass:[RptqDocumentElementLabelLink class]]) { reopenedLink = object; break; }
	}
	XCTAssertEqualObjects(reopenedFormula.source, @"amount * 2");
	XCTAssertEqualObjects(reopenedFormula.name, @"Margin");
	XCTAssertEqualObjects(reopenedLink.text, @"Open report");
	XCTAssertEqualObjects(reopenedLink.url, @"https://example.invalid/report");
	BOOL foundStyle = NO;
	for (id object in [reopened.storeContext objectsForEntity:NSStringFromClass([RptqDocumentElementLabelDataField class])]) {
		if (![object isKindOfClass:[RptqDocumentElementLabelDataField class]]) continue;
		RptqDocumentElementLabelDataField *candidate = object;
		if (candidate.fontsize == 11.0 && candidate.textStyle != nil && candidate.textStyle.bold) foundStyle = YES;
	}
	XCTAssertTrue(foundStyle, @"the bound label's style survives save and reopen");

	MADDocumentObjectDataReference *pathFormula = [MADDocumentObjectDataReference newDocumentObjectDataReference:nil delegate:nil page:0 item:formula itemID:0];
	MADDocumentObjectDataReference *pathLink = [MADDocumentObjectDataReference newDocumentObjectDataReference:nil delegate:nil page:0 item:link itemID:0];
	XCTAssertNil([MADPrintPageElement newDocumentObject:pathFormula]);
	XCTAssertNil([MADPrintPageElement newDocumentObject:pathLink]);

	NSDictionary *root = AppleBaselineExportJSON(reopened, [MADReportExporterJSONReport class], @"reopen.report.json");
	XCTAssertTrue([root isKindOfClass:[NSDictionary class]]);
	if (![root isKindOfClass:[NSDictionary class]]) return;
	NSMutableArray<NSArray<NSString *> *> *bodyRows = [NSMutableArray array];
	BOOL sawFormula = NO, sawLink = NO, sawHeader = NO;
	for (NSDictionary *line in AppleBaselineLines(root)) {
		if ([line[@"kind"] isEqualToString:@"LabelStatic"] &&
			[AppleBaselineLineText(line) isEqualToString:@"KEEP HEADER"]) sawHeader = YES;
	}
	for (NSDictionary *page in root[@"report"][@"pages"]) {
		for (NSDictionary *section in page[@"sections"]) {
			if (![section[@"type"] isEqualToString:@"Body"]) continue;
			for (NSDictionary *row in section[@"rows"]) {
				NSArray *rowLines = [row[@"lines"] sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
					double ax = [a[@"frame"][0] doubleValue], bx = [b[@"frame"][0] doubleValue];
					return ax < bx ? NSOrderedAscending : (ax > bx ? NSOrderedDescending : NSOrderedSame);
				}];
				NSMutableArray<NSString *> *texts = [NSMutableArray array];
				for (NSDictionary *line in rowLines) {
					NSString *kind = line[@"kind"];
					if ([kind isEqualToString:@"Formula"]) {
						sawFormula = YES;
						XCTAssertNil(line[@"text"]);
					} else if ([kind isEqualToString:@"LabelLink"]) {
						sawLink = YES;
						XCTAssertNil(line[@"text"]);
					} else if ([kind isEqualToString:@"LabelStatic"] || [kind isEqualToString:@"LabelDynamic"]) {
						[texts addObject: AppleBaselineLineText(line) ?: @""];
					}
				}
				if (texts.count > 0) [bodyRows addObject: texts];
			}
		}
	}
	XCTAssertTrue(sawFormula && sawLink && sawHeader);
	XCTAssertEqualObjects(bodyRows, (@[ @[ @"KEEP DETAIL", @"one" ], @[ @"KEEP DETAIL", @"two" ] ]));
}

- (void)testElementBaselineGroupedPaginationAndTotals {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:NULL error:NULL];
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"sales.sqlite"]];
	NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject:
		@"CREATE TABLE sales (id INTEGER, region TEXT, amount \"TEXT MAD_DECIMAL(38,2)\");"];
	[statements addObject: @"INSERT INTO sales VALUES (1, 'A', '12.50');"];
	for (int identifier = 2; identifier <= 39; identifier++) {
		[statements addObject: [NSString stringWithFormat:@"INSERT INTO sales VALUES (%d, 'A', '0.01');", identifier]];
	}
	[statements addObject: @"INSERT INTO sales VALUES (40, 'A', '0.05');"];
	NSArray<NSArray<NSString *> *> *bRows = @[
		@[ @"41", @"1.00" ], @[ @"42", @"2.00" ], @[ @"43", @"0.00" ], @[ @"44", @"3.50" ], @[ @"45", @"4.50" ],
	];
	for (NSArray<NSString *> *row in bRows) {
		[statements addObject: [NSString stringWithFormat:@"INSERT INTO sales VALUES (%@, 'B', '%@');", row[0], row[1]]];
	}
	XCTAssertTrue(MADCompositionCreateSource(sourceURL, statements));
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionDocument(@"Paged.mad", sourceURL, @"sales",
														   @[@"id", @"region", @"amount"], &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *regionField = query ? MADCompositionFieldNamed(query, @"region") : nil;
	RptqQueryField *idField = query ? MADCompositionFieldNamed(query, @"id") : nil;
	RptqQueryField *amountField = query ? MADCompositionFieldNamed(query, @"amount") : nil;
	XCTAssertTrue(regionField && idField && amountField && model.hasDetailSection && model.hasReportFooterSection);
	if (!(regionField && idField && amountField && model.hasDetailSection && model.hasReportFooterSection)) return;

	RptqQueryGroup *group = MADGroupedAddGroup(context, query, regionField);
	RptqDocumentSection *groupHeader = MADGroupedAddBand(context, group, MADDocumentSectionTypeGroupHeader);
	RptqDocumentSection *groupFooter = MADGroupedAddBand(context, group, MADDocumentSectionTypeGroupFooter);
	RptqDocumentElementGroupKey *keyElement = (RptqDocumentElementGroupKey *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementGroupKey class]) identifier:0];
	keyElement.type = MADPrintPageElementTypeGroupKey;
	keyElement.groupNumber = 0;
	AppleBaselineAddElement(context, groupHeader, keyElement, 8, 2, 120, 18);
	AppleBaselineAddElement(context, groupFooter,
		MADGroupedAggregate(context, amountField, MTAggregateFunctionTypeSum, MTAggregateGroupByTypeSection, 0), 8, 2, 140, 18);
	AppleBaselineAddElement(context, groupFooter,
		MADGroupedAggregate(context, amountField, MTAggregateFunctionTypeFirst, MTAggregateGroupByTypeSection, 0), 160, 2, 140, 18);
	AppleBaselineAddElement(context, groupFooter,
		MADGroupedAggregate(context, amountField, MTAggregateFunctionTypeLast, MTAggregateGroupByTypeSection, 0), 300, 2, 140, 18);
	AppleBaselineAddElement(context, model.hasReportFooterSection,
		MADGroupedAggregate(context, amountField, MTAggregateFunctionTypeSum, MTAggregateGroupByTypeReport, 0), 8, 2, 140, 18);
	AppleBaselineAddStaticLabel(context, model.hasDetailSection, @"D", 220, 2, 24, 40);
	AppleBaselineAddElement(context, model.hasDetailSection, AppleBaselineDataField(context, idField), 8, 2, 40, 40);
	AppleBaselineAddElement(context, model.hasDetailSection, AppleBaselineDataField(context, amountField), 80, 2, 110, 40);
	[model.hasDetailSection setInterfaceHeight:30.0];

	NSError *error = nil;
	XCTAssertTrue([context save:&error], @"%@", error);
	[document invalidateQueryAndModelCaches];
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
	NSData *data = AppleBaselineExportData(document, [MADReportExporterJSONReport class],
										   @"paged.report.json", MADReportExportOptionsDeterministic);
	XCTAssertNotNil(data);
	if (data == nil) return;
	NSDictionary *root = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
	XCTAssertTrue([root isKindOfClass:[NSDictionary class]]);
	if (![root isKindOfClass:[NSDictionary class]]) return;
	NSArray *pages = root[@"report"][@"pages"];
	XCTAssertGreaterThanOrEqual(pages.count, (NSUInteger)2);

	NSMutableArray<NSString *> *headerKeys = [NSMutableArray array];
	NSMutableArray<NSNumber *> *headerPages = [NSMutableArray array];
	NSMutableArray<NSArray<NSString *> *> *detailRows = [NSMutableArray array];
	NSMutableArray<NSNumber *> *detailPages = [NSMutableArray array];
	NSMutableArray<NSArray<NSString *> *> *footerTotals = [NSMutableArray array];
	NSMutableArray<NSArray<NSString *> *> *reportTotals = [NSMutableArray array];
	NSUInteger pageIndex = 0;
	for (NSDictionary *page in pages) {
		for (NSDictionary *section in page[@"sections"]) {
			NSString *type = section[@"type"];
			for (NSDictionary *row in section[@"rows"]) {
				NSArray *rowLines = [row[@"lines"] sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
					double ax = [a[@"frame"][0] doubleValue], bx = [b[@"frame"][0] doubleValue];
					return ax < bx ? NSOrderedAscending : (ax > bx ? NSOrderedDescending : NSOrderedSame);
				}];
				if ([type isEqualToString:@"GroupHeader"]) {
					for (NSDictionary *line in rowLines) {
						if ([line[@"kind"] isEqualToString:@"GroupKey"]) {
							[headerKeys addObject: AppleBaselineLineText(line) ?: @""];
							[headerPages addObject: @(pageIndex)];
						}
					}
				} else if ([type isEqualToString:@"GroupFooter"] || [type isEqualToString:@"ReportFooter"]) {
					NSMutableArray<NSString *> *texts = [NSMutableArray array];
					for (NSDictionary *line in rowLines) {
						if ([line[@"kind"] isEqualToString:@"Aggregate"]) [texts addObject: AppleBaselineLineText(line) ?: @""];
					}
					if (texts.count > 0) {
						if ([type isEqualToString:@"GroupFooter"]) [footerTotals addObject:texts];
						else [reportTotals addObject:texts];
					}
				} else if ([type isEqualToString:@"Body"]) {
					NSMutableArray<NSString *> *texts = [NSMutableArray array];
					for (NSDictionary *line in rowLines) {
						if ([line[@"kind"] isEqualToString:@"LabelStatic"] || [line[@"kind"] isEqualToString:@"LabelDynamic"]) {
							[texts addObject: AppleBaselineLineText(line) ?: @""];
						}
					}
					if (texts.count > 0) {
						[detailRows addObject:texts];
						[detailPages addObject: @(pageIndex)];
					}
				}
			}
		}
		pageIndex++;
	}
	XCTAssertEqualObjects(headerKeys, (@[ @"A", @"B" ]));
	XCTAssertEqual(detailRows.count, (NSUInteger)45);
	XCTAssertEqualObjects(detailRows.firstObject, (@[ @"1", @"12.50", @"D" ]));
	XCTAssertEqualObjects(detailRows.lastObject, (@[ @"45", @"4.50", @"D" ]));
	NSMutableArray<NSString *> *expectedIDs = [NSMutableArray array];
	NSMutableArray<NSString *> *expectedAmounts = [NSMutableArray array];
	for (NSUInteger identifier = 1; identifier <= 45; identifier++) {
		[expectedIDs addObject: [NSString stringWithFormat:@"%lu", (unsigned long)identifier]];
		if (identifier == 1) [expectedAmounts addObject:@"12.50"];
		else if (identifier == 40) [expectedAmounts addObject:@"0.05"];
		else if (identifier <= 39) [expectedAmounts addObject:@"0.01"];
		else if (identifier == 41) [expectedAmounts addObject:@"1.00"];
		else if (identifier == 42) [expectedAmounts addObject:@"2.00"];
		else if (identifier == 43) [expectedAmounts addObject:@"0.00"];
		else if (identifier == 44) [expectedAmounts addObject:@"3.50"];
		else [expectedAmounts addObject:@"4.50"];
	}
	NSMutableArray<NSString *> *actualIDs = [NSMutableArray array];
	NSMutableArray<NSString *> *actualAmounts = [NSMutableArray array];
	for (NSArray<NSString *> *texts in detailRows) {
		if (texts.count == 3) {
			[actualIDs addObject:texts[0]];
			[actualAmounts addObject:texts[1]];
		}
	}
	XCTAssertEqualObjects(actualIDs, expectedIDs);
	XCTAssertEqualObjects(actualAmounts, expectedAmounts);
	NSMutableSet<NSNumber *> *aPages = [NSMutableSet set];
	for (NSUInteger index = 0; index < detailRows.count; index++) {
		if ([detailRows[index][0] integerValue] <= 40) [aPages addObject:detailPages[index]];
	}
	XCTAssertGreaterThanOrEqual(aPages.count, (NSUInteger)2);
	XCTAssertEqual(headerKeys.count, (NSUInteger)2);
	XCTAssertEqualObjects(footerTotals, (@[
		@[ @"12.93", @"12.50", @"0.05" ],
		@[ @"11.00", @"1.00", @"4.50" ],
	]));
	XCTAssertEqualObjects(reportTotals, (@[ @[ @"23.93" ] ]));
	NSData *again = AppleBaselineExportData(document, [MADReportExporterJSONReport class],
											@"paged-again.report.json", MADReportExportOptionsDeterministic);
	XCTAssertTrue(again != nil && [again isEqualToData:data]);
}

static BOOL AppleBaselineRenameSQLiteTable(NSURL *url, NSString *from, NSString *to) {
	sqlite3 *handle = NULL;
	if (sqlite3_open_v2(url.path.UTF8String, &handle, SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK) {
		if (handle != NULL) sqlite3_close(handle);
		return NO;
	}
	NSString *sql = [NSString stringWithFormat:@"ALTER TABLE \"%@\" RENAME TO \"%@\";", from, to];
	char *message = NULL;
	int result = sqlite3_exec(handle, sql.UTF8String, NULL, NULL, &message);
	if (message != NULL) sqlite3_free(message);
	sqlite3_close(handle);
	return result == SQLITE_OK;
}

- (void)testElementBaselineNodeScopedDuplicateAliases {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:NULL error:NULL];
	NSArray *leaves = @[
		@{ @"name": @"a", @"file": @"a.sqlite", @"rows": @[ @[@1, @1111], @[@2, @2222] ] },
		@{ @"name": @"b", @"file": @"b.sqlite", @"rows": @[ @[@1, @3333], @[@3, @4444] ] },
	];
	NSArray *composers = @[
		@{ @"name": @"root", @"children": @[ @"a", @"b" ],
		   @"links": @[ @[ @"a", @"id", @"b", @"id" ] ],
		   @"outputs": @[ @[ @"a", @"id", @"a_id" ], @[ @"a", @"value", @"a_value" ],
						  @[ @"b", @"value", @"b_value" ] ] },
	];
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionGraphDocument(directory, leaves, composers, @"root", &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;
	XCTAssertTrue(AppleBaselineRenameSQLiteTable([NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"a.sqlite"]], @"a", @"items"));
	XCTAssertTrue(AppleBaselineRenameSQLiteTable([NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"b.sqlite"]], @"b", @"items"));
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqQuery *leafA = MADCompositionQueryNamed(model, @"a");
	RptqQuery *leafB = MADCompositionQueryNamed(model, @"b");
	XCTAssertNotNil(leafA);
	XCTAssertNotNil(leafB);
	if (leafA == nil || leafB == nil) return;
	for (RptqQuery *leaf in @[ leafA, leafB ]) {
		for (RptqQueryTable *table in leaf.hasQueryTables) table.databaseSchemaTable.name = @"items";
	}
	NSArray<RptqQuery *> *leafQueries = @[ leafA, leafB ];
	NSArray<NSString *> *leafLabels = @[ @"LEAF A", @"LEAF B" ];
	for (NSUInteger index = 0; index < leafQueries.count; index++) {
		RptqQuery *leaf = leafQueries[index];
		NSArray<RptqDocumentSection *> *sections = [RptqDocumentSection createStructuralSectionsForQuery:leaf managedObjectContext:context];
		RptqDocumentSection *detail = nil;
		for (RptqDocumentSection *section in sections) {
			if (section.type == MADDocumentSectionTypeBody) { detail = section; break; }
		}
		XCTAssertNotNil(detail);
		if (detail == nil) return;
		AppleBaselineAddStaticLabel(context, detail, leafLabels[index], 8, 20, 120, 16);
		RptqQueryField *value = MADCompositionFieldNamed(leaf, @"value");
		XCTAssertNotNil(value);
		if (value == nil) return;
		AppleBaselineAddElement(context, detail, AppleBaselineDataField(context, value), 8, 2, 120, 14);
	}
	NSError *error = nil;
	XCTAssertTrue([context saveComposed:&error], @"%@", error);
	[document invalidateQueryAndModelCaches];
	XCTAssertEqual(MADCompositionRunRefresh(document).errors.count, (NSUInteger)0);
	MADDataResult *resultA = document.nodeResults[@(leafA.identifier)];
	MADDataResult *resultB = document.nodeResults[@(leafB.identifier)];
	XCTAssertNotNil(resultA);
	XCTAssertNotNil(resultB);
	if (resultA == nil || resultB == nil) return;
	NSString *valueKeyA = nil, *valueKeyB = nil;
	for (NSString *key in resultA.columnKeys) if ([key rangeOfString:@"value"].location != NSNotFound) valueKeyA = key;
	for (NSString *key in resultB.columnKeys) if ([key rangeOfString:@"value"].location != NSNotFound) valueKeyB = key;
	XCTAssertEqualObjects(valueKeyA, valueKeyB);
	XCTAssertTrue([valueKeyA rangeOfString:@"items0"].location != NSNotFound);
	NSURL *urlA = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"leaf-a.html"]];
	NSURL *urlB = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"leaf-b.html"]];
	MADReportExporterHTML *exporter = [[MADReportExporterHTML alloc] init];
	XCTAssertTrue([exporter exportDocument:document query:leafA toURL:urlA options:MADReportExportOptionsDeterministic error:&error], @"%@", error);
	XCTAssertTrue([exporter exportDocument:document query:leafB toURL:urlB options:MADReportExportOptionsDeterministic error:&error], @"%@", error);
	NSString *htmlA = [NSString stringWithContentsOfURL:urlA encoding:NSUTF8StringEncoding error:NULL];
	NSString *htmlB = [NSString stringWithContentsOfURL:urlB encoding:NSUTF8StringEncoding error:NULL];
	XCTAssertNotNil(htmlA);
	XCTAssertNotNil(htmlB);
	if (htmlA == nil || htmlB == nil) return;
	XCTAssertTrue([htmlA rangeOfString:@"LEAF A"].location != NSNotFound);
	XCTAssertTrue([htmlA rangeOfString:@">1111<"].location != NSNotFound);
	XCTAssertTrue([htmlA rangeOfString:@">2222<"].location != NSNotFound);
	XCTAssertTrue([htmlA rangeOfString:@"3333"].location == NSNotFound);
	XCTAssertTrue([htmlA rangeOfString:@"4444"].location == NSNotFound);
	XCTAssertTrue([htmlB rangeOfString:@"LEAF B"].location != NSNotFound);
	XCTAssertTrue([htmlB rangeOfString:@">3333<"].location != NSNotFound);
	XCTAssertTrue([htmlB rangeOfString:@">4444<"].location != NSNotFound);
	XCTAssertTrue([htmlB rangeOfString:@"1111"].location == NSNotFound);
	XCTAssertTrue([htmlB rangeOfString:@"2222"].location == NSNotFound);
}

- (void)testElementBaselineImageDrawPlacement {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:NULL error:NULL];
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"items.sqlite"]];
	XCTAssertTrue(MADCompositionCreateSource(sourceURL, @[
		@"CREATE TABLE items (id INTEGER, name TEXT);",
		@"INSERT INTO items VALUES (1, 'one');",
		@"INSERT INTO items VALUES (2, 'two');",
		@"INSERT INTO items VALUES (3, 'three');"]));
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionDocument(@"Images.mad", sourceURL, @"items", @[@"id", @"name"], &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *nameField = query ? MADCompositionFieldNamed(query, @"name") : nil;
	RptqDocumentSection *header = model.hasPageHeaderSection;
	RptqDocumentSection *detail = model.hasDetailSection;
	XCTAssertTrue(nameField && header && detail);
	if (!(nameField && header && detail)) return;
	NSData *pngA = AppleBaselinePNGTransparent();
	NSData *pngB = AppleBaselinePNGRed();
	RptqDocumentElementImage *headerImage = (RptqDocumentElementImage *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementImage class]) identifier:0];
	headerImage.type = MADPrintPageElementTypeImage;
	[headerImage setPngData:pngA];
	AppleBaselineAddElement(context, header, headerImage, 8, 2, 20, 20);
	RptqDocumentElementImage *detailImageA = (RptqDocumentElementImage *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementImage class]) identifier:0];
	detailImageA.type = MADPrintPageElementTypeImage;
	[detailImageA setPngData:pngA];
	AppleBaselineAddElement(context, detail, detailImageA, 40, 2, 16, 16);
	RptqDocumentElementImage *detailImageB = (RptqDocumentElementImage *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementImage class]) identifier:0];
	detailImageB.type = MADPrintPageElementTypeImage;
	[detailImageB setPngData:pngB];
	AppleBaselineAddElement(context, detail, detailImageB, 60, 2, 16, 16);
	RptqDocumentElementImage *missingImage = (RptqDocumentElementImage *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementImage class]) identifier:0];
	missingImage.type = MADPrintPageElementTypeImage;
	AppleBaselineAddElement(context, detail, missingImage, 80, 2, 16, 16);
	AppleBaselineAddElement(context, detail, AppleBaselineDataField(context, nameField), 120, 2, 80, 14);
	NSError *error = nil;
	XCTAssertTrue([context save:&error], @"%@", error);
	[document invalidateQueryAndModelCaches];
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);

	MADReportPageBuilder *builder = [MADReportPageBuilder builderForDocument:document];
	CGRect trim = [MADReportPageBuilder pageTrimBoxForDocument:document];
	NSUInteger pageCount = document.reportFormatter.numberOfPages;
	XCTAssertGreaterThan(pageCount, (NSUInteger)0);
	NSMutableArray<NSDictionary *> *draws = [NSMutableArray array];
	for (NSUInteger pageIndex = 0; pageIndex < pageCount; pageIndex++) {
		MADReportPageRepresentation *page = [builder buildPageAtIndex:pageIndex
														   inPageRect:trim
																 draw:^(__kindof MADPrintPageElement *element, CGRect frame) {
			if (![element isKindOfClass:[MADPrintPageElementImage class]]) return;
			CGRect storedFrame = frame;
			[draws addObject:@{
				@"page": @(pageIndex),
				@"frame": [NSValue valueWithBytes:&storedFrame objCType:@encode(CGRect)],
				@"image": [element valueForKey:@"image"] ?: [NSNull null],
			}];
		}
																error:&error];
		XCTAssertNotNil(page, @"%@", error);
	}
	XCTAssertEqual(draws.count, (NSUInteger)(pageCount + 3 * 3));
	NSUInteger headerDraws = 0, presentDetailDraws = 0, missingDraws = 0;
	BOOL headerPlaced = NO;
	id pngADrawImage = nil;
	id pngBDrawImage = nil;
	BOOL sharedIdentity = YES;
	for (NSDictionary *draw in draws) {
		CGRect frame = CGRectZero;
		[draw[@"frame"] getValue:&frame size:sizeof(frame)];
		id image = draw[@"image"];
		BOOL present = image != [NSNull null];
		if (fabs(frame.origin.x - 9.0) < 0.001 && fabs(frame.origin.y - 3.0) < 0.001 &&
			fabs(frame.size.width - 20.0) < 0.001 && fabs(frame.size.height - 20.0) < 0.001) {
			headerPlaced = present;
			headerDraws++;
			if (present) {
				if (pngADrawImage == nil) pngADrawImage = image;
				else sharedIdentity = sharedIdentity && (image == pngADrawImage);
			}
		} else if (fabs(frame.size.width - 16.0) < 0.001 && fabs(frame.size.height - 16.0) < 0.001 &&
				   (fabs(frame.origin.x - 41.0) < 0.001 || fabs(frame.origin.x - 61.0) < 0.001 ||
					fabs(frame.origin.x - 81.0) < 0.001)) {
			if (present) {
				presentDetailDraws++;
				if (fabs(frame.origin.x - 41.0) < 0.001) {
					if (pngADrawImage == nil) pngADrawImage = image;
					else sharedIdentity = sharedIdentity && (image == pngADrawImage);
				} else if (fabs(frame.origin.x - 61.0) < 0.001) {
					if (pngBDrawImage == nil) pngBDrawImage = image;
					else sharedIdentity = sharedIdentity && (image == pngBDrawImage);
				}
			} else missingDraws++;
		}
	}
	XCTAssertTrue(headerPlaced, @"the page-header image draws at its stored frame plus the trim origin");
	XCTAssertEqual(headerDraws, pageCount);
	XCTAssertEqual(presentDetailDraws, (NSUInteger)6);
	XCTAssertEqual(missingDraws, (NSUInteger)3);
	XCTAssertTrue(sharedIdentity, @"equal PNGs share one decoded native image across placements");
	XCTAssertNotNil(pngADrawImage);
	XCTAssertNotNil(pngBDrawImage);
	XCTAssertNotEqual(pngADrawImage, pngBDrawImage, @"distinct PNGs use distinct decoded native images");

	MADImageResourceStore *store = builder.imageResourceStore;
	XCTAssertEqual(store.backend, MADImageResourceBackendApple);
	XCTAssertEqual(store.decodeCount, (NSUInteger)2, @"two distinct payloads decode once each");
	XCTAssertEqual(store.missCount, (NSUInteger)2);
	XCTAssertEqual(store.entryCount, (NSUInteger)2);
	XCTAssertEqual(store.evictionCount, (NSUInteger)0);
	XCTAssertEqual(store.hitCount, pageCount + 4, @"repeated placements reuse without decoding");
	XCTAssertEqual(store.retainedEncodedBytes, pngA.length + pngB.length);
	XCTAssertGreaterThan(store.retainedDecodedBytes, (NSUInteger)0);
	XCTAssertEqual(store.retainedMetadataBytes, (NSUInteger)2 * MADImageResourceMetadataBytes);

	// Apple's HTML facsimile and json-report now carry the validated PNG bytes/token.
	NSData *htmlData = AppleBaselineExportData(document, [MADReportExporterHTML class], @"images.html",
											   MADReportExportOptionsDeterministic);
	XCTAssertNotNil(htmlData);
	if (htmlData != nil) {
		NSString *html = [[NSString alloc] initWithData: htmlData encoding: NSUTF8StringEncoding];
		NSString *dataA = [@"data:image/png;base64," stringByAppendingString:
						   [pngA base64EncodedStringWithOptions:0]];
		NSString *dataB = [@"data:image/png;base64," stringByAppendingString:
						   [pngB base64EncodedStringWithOptions:0]];
		XCTAssertEqual(AppleBaselineCountOccurrences(html, dataA), pageCount + 3);
		XCTAssertEqual(AppleBaselineCountOccurrences(html, dataB), (NSUInteger)3);
		XCTAssertEqual(AppleBaselineCountOccurrences(html, @"<img "), pageCount + 6);
	}
	NSDictionary *reportRoot = AppleBaselineExportJSON(document, [MADReportExporterJSONReport class],
													   @"images.report.json");
	XCTAssertTrue([reportRoot isKindOfClass:[NSDictionary class]]);
	if ([reportRoot isKindOfClass:[NSDictionary class]]) {
		NSUInteger imageLines = 0, imageTokens = 0;
		for (NSDictionary *line in AppleBaselineLines(reportRoot)) {
			if (![line[@"kind"] isEqualToString:@"Image"]) continue;
			imageLines++;
			if (line[@"image"] != nil && line[@"image"] != [NSNull null]) imageTokens++;
		}
		XCTAssertEqual(imageLines, pageCount + 9);
		XCTAssertEqual(imageTokens, pageCount + 6);
	}
}

#pragma mark - Composed barcode and failure propagation (Stage 3E.1)

static void AppleElementAssertRenderDataFailure(NSError *renderError) {
	XCTAssertNotNil(renderError, @"the failed element export reports an error");
	XCTAssertEqualObjects(renderError.domain, MADReportRenderErrorDomain);
	XCTAssertEqual(renderError.code, MADReportRenderErrorPageBuildFailed);
	XCTAssertNotNil(renderError.userInfo[MADReportRenderElementIdentifierErrorKey]);
	XCTAssertNotNil(renderError.userInfo[MADReportRenderPageIndexErrorKey]);
	NSString *field = renderError.userInfo[MADReportRenderAggregateFieldErrorKey];
	XCTAssertTrue([field isKindOfClass:[NSString class]] && [field containsString:@"name"], @"%@", field);
	XCTAssertEqualObjects(renderError.userInfo[MADReportRenderOperationErrorKey], @"data");
	XCTAssertNotNil(renderError.userInfo[NSUnderlyingErrorKey]);
}

static MADHeadlessDocument *AppleElementFailureDocument(BOOL barcode, NSString **outError) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *sourceURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"items.sqlite"]];
	if (!MADCompositionCreateSource(sourceURL, @[
		@"CREATE TABLE items (id INTEGER, name TEXT);",
		@"INSERT INTO items VALUES (1, 'one');",
		@"INSERT INTO items VALUES (2, 'two');",
		@"INSERT INTO items VALUES (3, 'three');"])) {
		if (outError) *outError = @"source";
		return nil;
	}
	MADHeadlessDocument *created = MADCompositionDocumentOfClass([MADElementErrorInjectingDocument class],
																 @"Failure.mad", sourceURL, @"items",
																 @[@"id", @"name"], outError);
	if (created == nil) return nil;
	RptqStoreContext *context = created.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *nameField = query ? MADCompositionFieldNamed(query, @"name") : nil;
	RptqDocumentSection *detail = model.hasDetailSection;
	if (nameField == nil || detail == nil) {
		if (outError) *outError = @"layout";
		return nil;
	}
	if (barcode) {
		RptqDocumentElementBarcode *element =
			(RptqDocumentElementBarcode *)[context insertObjectForEntity:
				NSStringFromClass([RptqDocumentElementBarcode class]) identifier:0];
		element.type = MADPrintPageElementTypeBarcode;
		element.barcodeType = (int16_t)8;	// Code 39
		element.barcodeHeight = 40;
		element.referencesField1 = nameField;
		AppleBaselineAddElement(context, detail, element, 8, 2, 160, 48);
	} else {
		AppleBaselineAddElement(context, detail, AppleBaselineDataField(context, nameField), 8, 2, 100, 14);
	}
	NSError *error = nil;
	if (![context save: &error]) {
		if (outError) *outError = error.description ?: @"save";
		return nil;
	}
	[created invalidateQueryAndModelCaches];
	if (!MADReportExporterRefreshDocument(created, &error)) {
		if (outError) *outError = error.description ?: @"refresh";
		return nil;
	}
	return created;
}

- (void)testElementBaselineComposedBarcodeUsesExplicitOutputKeys {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:NULL error:NULL];
	NSArray *leaves = @[
		@{ @"name": @"a", @"file": @"a.sqlite", @"rows": @[ @[@1, @10], @[@2, @20] ] },
		@{ @"name": @"b", @"file": @"b.sqlite", @"rows": @[ @[@1, @110], @[@2, @220] ] },
	];
	NSArray *composers = @[
		@{ @"name": @"root", @"children": @[ @"a", @"b" ],
		   @"links": @[ @[ @"a", @"id", @"b", @"id" ] ],
		   @"outputs": @[ @[ @"a", @"id", @"a_id" ], @[ @"a", @"value", @"a_value" ],
						  @[ @"b", @"value", @"b_value" ] ] },
	];
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionGraphDocument(directory, leaves, composers, @"root", &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;
	XCTAssertTrue(AppleBaselineRenameSQLiteTable([NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"a.sqlite"]], @"a", @"items"));
	XCTAssertTrue(AppleBaselineRenameSQLiteTable([NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"b.sqlite"]], @"b", @"items"));
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqQuery *root = MADCompositionQueryNamed(model, @"root");
	RptqQuery *leafA = MADCompositionQueryNamed(model, @"a");
	RptqQuery *leafB = MADCompositionQueryNamed(model, @"b");
	XCTAssertNotNil(root);
	XCTAssertNotNil(leafA);
	XCTAssertNotNil(leafB);
	if (root == nil || leafA == nil || leafB == nil) return;
	for (RptqQuery *leaf in @[ leafA, leafB ]) {
		for (RptqQueryTable *table in leaf.hasQueryTables) table.databaseSchemaTable.name = @"items";
	}
	RptqQueryField *aValue = MADCompositionRootOutputNamed(model, @"a_value");
	RptqQueryField *bValue = MADCompositionRootOutputNamed(model, @"b_value");
	RptqDocumentSection *detail = model.hasDetailSection;
	XCTAssertNotNil(aValue);
	XCTAssertNotNil(bValue);
	XCTAssertNotNil(detail);
	if (aValue == nil || bValue == nil || detail == nil) return;
	XCTAssertEqualObjects(aValue.outputKey, @"a_value");
	XCTAssertEqualObjects(bValue.outputKey, @"b_value");

	RptqDocumentElementBarcode *barcode =
		(RptqDocumentElementBarcode *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementBarcode class]) identifier:0];
	barcode.type = MADPrintPageElementTypeBarcode;
	barcode.barcodeType = (int16_t)8;	// Code 39
	barcode.barcodeHeight = 40;
	barcode.humanReadable = YES;
	barcode.referencesField1 = aValue;
	barcode.referencesField2 = bValue;
	AppleBaselineAddElement(context, detail, barcode, 8, 4, 160, 48);
	NSError *error = nil;
	XCTAssertTrue([context saveComposed: &error], @"%@", error);
	[document invalidateQueryAndModelCaches];
	MADOperationRefreshComposed *refresh = MADCompositionRunRefresh(document);
	XCTAssertEqual(refresh.errors.count, (NSUInteger)0, @"%@", refresh.errors);

	NSDictionary *reportRoot = AppleBaselineExportJSON(document, [MADReportExporterJSONReport class],
													   @"composed-barcode.report.json");
	XCTAssertTrue([reportRoot isKindOfClass:[NSDictionary class]]);
	if (![reportRoot isKindOfClass:[NSDictionary class]]) return;
	NSMutableArray<NSString *> *texts = [NSMutableArray array];
	for (NSDictionary *line in AppleBaselineLines(reportRoot)) {
		if (![line[@"kind"] isEqualToString:@"Barcode"]) continue;
		[texts addObject: AppleBaselineLineText(line) ?: @""];
	}
	XCTAssertEqualObjects(texts, (@[ @"10110", @"20220" ]),
						  @"both composed output keys bind each row's own values in slot order");

	NSData *htmlData = AppleBaselineExportData(document, [MADReportExporterHTML class],
											   @"composed-barcode.html", MADReportExportOptionsDeterministic);
	XCTAssertNotNil(htmlData);
	if (htmlData == nil) return;
	NSString *html = [[NSString alloc] initWithData:htmlData encoding:NSUTF8StringEncoding];
	XCTAssertEqual(AppleBaselineCountOccurrences(html, @"data:image/png;base64,"), (NSUInteger)2);
	XCTAssertTrue([html containsString:@"alt=\"10110\""] && [html containsString:@"alt=\"20220\""]);

	NSData *pdfData = AppleBaselineExportData(document, [MADReportExporterPDF class],
											  @"composed-barcode.pdf", MADReportExportOptionsDeterministic);
	XCTAssertNotNil(pdfData);
	if (pdfData != nil) {
		XCTAssertGreaterThan(pdfData.length, (NSUInteger)8);
		NSString *pdfText = [[NSString alloc] initWithData:pdfData encoding:NSISOLatin1StringEncoding];
		XCTAssertTrue([pdfText hasPrefix:@"%PDF-"]);
		XCTAssertTrue([pdfText containsString:@"/Subtype /Image"],
					  @"the composed barcode PDF embeds the image XObject");
	}

	NSURL *savedURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"ComposedBarcode.mad"]];
	NSError *saveError = nil;
	XCTAssertTrue([document writeToURL:savedURL reproducible:NO error:&saveError], @"%@", saveError);
	MADHeadlessDocument *reopened = [MADHeadlessDocument documentWithContentsOfURL:savedURL error:&saveError];
	XCTAssertNotNil(reopened, @"%@", saveError);
	if (reopened != nil) {
		[reopened invalidateQueryAndModelCaches];
		MADOperationRefreshComposed *reopenedRefresh = MADCompositionRunRefresh(reopened);
		XCTAssertEqual(reopenedRefresh.errors.count, (NSUInteger)0, @"%@", reopenedRefresh.errors);
		NSDictionary *reopenedRoot = AppleBaselineExportJSON(reopened, [MADReportExporterJSONReport class],
															 @"reopened-barcode.report.json");
		XCTAssertTrue([reopenedRoot isKindOfClass:[NSDictionary class]]);
		if ([reopenedRoot isKindOfClass:[NSDictionary class]]) {
			NSMutableArray<NSString *> *reopenedTexts = [NSMutableArray array];
			for (NSDictionary *line in AppleBaselineLines(reopenedRoot)) {
				if (![line[@"kind"] isEqualToString:@"Barcode"]) continue;
				[reopenedTexts addObject: AppleBaselineLineText(line) ?: @""];
			}
			XCTAssertEqualObjects(reopenedTexts, (@[ @"10110", @"20220" ]),
								  @"the reopened composed document re-exports the same bound barcode values");
		}
	}
}

- (void)testElementDataSourceErrorAfterGoodRowsPreservesDestination {
	NSArray<NSString *> *formats = @[ @"json-report", @"html", @"html-flow", @"pdf" ];
	NSData *sentinel = [@"existing destination" dataUsingEncoding:NSUTF8StringEncoding];
	for (NSString *format in formats) {
		NSString *errorDescription = nil;
		MADElementErrorInjectingDocument *document =
			(MADElementErrorInjectingDocument *)AppleElementFailureDocument(NO, &errorDescription);
		XCTAssertNotNil(document, @"%@", errorDescription);
		if (document == nil) return;
		document.injectAfterReads = 2;
		document.selectedReads = 0;
		document.successfulReads = 0;
		NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
		[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:NULL error:NULL];
		NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent:
			[NSString stringWithFormat: @"existing.%@", format]]];
		XCTAssertTrue([sentinel writeToURL:url atomically:YES]);
		Class <MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: format];
		XCTAssertNotNil(exporterClass);
		if (exporterClass == Nil) continue;
		id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
		NSError *renderError = nil;
		BOOL exported = [exporter exportDocument: document toURL: url options: MADReportExportOptionsNone error: &renderError];
		XCTAssertFalse(exported, @"%@ rejects a failed label read", format);
		XCTAssertGreaterThanOrEqual(document.successfulReads, (NSUInteger)2, @"%@ fails after good rows", format);
		XCTAssertGreaterThan(document.selectedReads, (NSUInteger)2, @"%@ attempted the failing read", format);
		AppleElementAssertRenderDataFailure(renderError);
		XCTAssertEqualObjects([NSData dataWithContentsOfURL: url], sentinel,
							  @"%@ leaves the existing destination byte-for-byte unchanged", format);
		NSArray<NSString *> *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath: directory error: NULL];
		for (NSString *name in files) {
			XCTAssertFalse([name hasPrefix:@".mad-export-"] || [name hasPrefix:@".mad-pdf-"],
						   @"%@ left no staging file %@", format, name);
		}
	}
}


- (void)testFormatterEnumerationErrorAfterGoodRowsPreservesDestination {
	NSArray<NSString *> *formats = @[ @"json-report", @"html", @"html-flow", @"pdf" ];
	NSData *sentinel = [@"existing destination" dataUsingEncoding:NSUTF8StringEncoding];
	for (NSString *format in formats) {
		NSString *errorDescription = nil;
		MADElementErrorInjectingDocument *document =
			(MADElementErrorInjectingDocument *)AppleElementFailureDocument(NO, &errorDescription);
		XCTAssertNotNil(document, @"%@", errorDescription);
		if (document == nil) return;
		document.injectEnumerationError = YES;
		NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
		[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:NULL error:NULL];
		NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent:
			[NSString stringWithFormat: @"existing.%@", format]]];
		XCTAssertTrue([sentinel writeToURL:url atomically:YES]);
		Class <MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: format];
		XCTAssertNotNil(exporterClass);
		if (exporterClass == Nil) continue;
		id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
		NSError *renderError = nil;
		BOOL exported = [exporter exportDocument: document toURL: url options: MADReportExportOptionsNone error: &renderError];
		XCTAssertFalse(exported, @"%@ rejects a failed row enumeration", format);
		XCTAssertNotNil(renderError, @"%@ reports the enumeration failure", format);
		XCTAssertEqualObjects(renderError.domain, MADReportRenderErrorDomain, @"%@", format);
		XCTAssertEqual(renderError.code, MADReportRenderErrorRowReadFailed, @"%@", format);
		NSError *underlying = renderError.userInfo[NSUnderlyingErrorKey];
		XCTAssertEqualObjects(underlying.domain, @"MADTest", @"%@", format);
		XCTAssertEqual(underlying.code, (NSInteger)12, @"%@", format);
		XCTAssertEqualObjects([NSData dataWithContentsOfURL: url], sentinel,
							  @"%@ leaves the existing destination byte-for-byte unchanged", format);
		NSArray<NSString *> *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath: directory error: NULL];
		for (NSString *name in files) {
			XCTAssertFalse([name hasPrefix:@".mad-export-"] || [name hasPrefix:@".mad-pdf-"],
						   @"%@ left no staging file %@", format, name);
		}
		document.injectEnumerationError = NO;
		renderError = nil;
		XCTAssertTrue([exporter exportDocument: document toURL: url options: MADReportExportOptionsNone error: &renderError],
					  @"%@ export succeeds after the failure is cleared: %@", format, renderError);
		XCTAssertNotEqualObjects([NSData dataWithContentsOfURL: url], sentinel,
								 @"%@ replaces the destination after a healthy retry", format);
	}
}

- (void)testElementBarcodeDataSourceErrorPreservesDestination {
	NSArray<NSString *> *formats = @[ @"json-report", @"html", @"html-flow", @"pdf" ];
	NSData *sentinel = [@"existing destination" dataUsingEncoding:NSUTF8StringEncoding];
	for (NSString *format in formats) {
		NSString *errorDescription = nil;
		MADElementErrorInjectingDocument *document =
			(MADElementErrorInjectingDocument *)AppleElementFailureDocument(YES, &errorDescription);
		XCTAssertNotNil(document, @"%@", errorDescription);
		if (document == nil) return;
		document.injectOnRowRead = YES;
		document.injectAfterReads = 1;
		document.rowReads = 0;
		document.successfulReads = 0;
		NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
		[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:NULL error:NULL];
		NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent:
			[NSString stringWithFormat: @"existing.%@", format]]];
		XCTAssertTrue([sentinel writeToURL:url atomically:YES]);
		Class <MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: format];
		XCTAssertNotNil(exporterClass);
		if (exporterClass == Nil) continue;
		id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
		NSError *renderError = nil;
		BOOL exported = [exporter exportDocument: document toURL: url options: MADReportExportOptionsNone error: &renderError];
		XCTAssertFalse(exported, @"%@ rejects a failed barcode row read", format);
		XCTAssertGreaterThanOrEqual(document.successfulReads, (NSUInteger)1, @"%@ barcode reads a good row first", format);
		XCTAssertGreaterThan(document.rowReads, (NSUInteger)1, @"%@ barcode reached the failing row", format);
		AppleElementAssertRenderDataFailure(renderError);
		XCTAssertEqualObjects([NSData dataWithContentsOfURL: url], sentinel,
							  @"%@ leaves the existing barcode destination byte-for-byte unchanged", format);
		NSArray<NSString *> *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath: directory error: NULL];
		for (NSString *name in files) {
			XCTAssertFalse([name hasPrefix:@".mad-export-"] || [name hasPrefix:@".mad-pdf-"],
						   @"%@ left no barcode staging file %@", format, name);
		}
	}
}

- (void)testElementMixedReportReadCountsWithPageBuilder {
	NSUInteger providerClasses = 0;
	int classCount = objc_getClassList(NULL, 0);
	if (classCount > 0) {
		__unsafe_unretained Class *classes = (__unsafe_unretained Class *)malloc(sizeof(Class) * (size_t)classCount);
		if (classes != NULL) {
			classCount = objc_getClassList(classes, classCount);
			for (int i = 0; i < classCount; i++) {
				unsigned int protocolCount = 0;
				Protocol * __unsafe_unretained *protocols = class_copyProtocolList(classes[i], &protocolCount);
				for (unsigned int j = 0; j < protocolCount; j++) {
					if (strcmp(protocol_getName(protocols[j]), "MADValueProvider") == 0) {
						providerClasses++;
						break;
					}
				}
				if (protocols != NULL) free((void *)protocols);
			}
			free((void *)classes);
		}
	}
	XCTAssertEqual(providerClasses, (NSUInteger)2,
				   @"only the existing static and dynamic references conform to the provider");

	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:NULL error:NULL];
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"items.sqlite"]];
	NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject:
		@"CREATE TABLE items (id INTEGER, name TEXT, amount \"TEXT MAD_DECIMAL(38,2)\");"];
	for (NSUInteger identifier = 1; identifier <= 12; identifier++) {
		[statements addObject: [NSString stringWithFormat:
			@"INSERT INTO items VALUES (%lu, 'name%lu', '0.10');",
			(unsigned long)identifier, (unsigned long)identifier]];
	}
	XCTAssertTrue(MADCompositionCreateSource(sourceURL, statements));
	NSString *errorDescription = nil;
	MADElementErrorInjectingDocument *document =
		(MADElementErrorInjectingDocument *)MADCompositionDocumentOfClass([MADElementErrorInjectingDocument class],
																		  @"Mixed.mad", sourceURL, @"items",
																		  @[@"id", @"name", @"amount"], &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *nameField = query ? MADCompositionFieldNamed(query, @"name") : nil;
	RptqQueryField *amountField = query ? MADCompositionFieldNamed(query, @"amount") : nil;
	RptqDocumentSection *detail = model.hasDetailSection;
	XCTAssertNotNil(nameField);
	XCTAssertNotNil(amountField);
	XCTAssertNotNil(detail);
	if (nameField == nil || amountField == nil || detail == nil) return;

	AppleBaselineAddStaticLabel(context, detail, @"ROW", 8, 2, 24, 14);
	AppleBaselineAddStaticLabel(context, detail, @"Café — 007", 32, 2, 60, 14);
	for (NSUInteger copy = 0; copy < 2; copy++) {
		AppleBaselineAddElement(context, detail, AppleBaselineDataField(context, nameField),
								100 + 40 * copy, 2, 36, 14);
		AppleBaselineAddElement(context, detail, AppleBaselineDataField(context, amountField),
								200 + 40 * copy, 2, 50, 14);
	}
	NSError *error = nil;
	XCTAssertTrue([context save: &error], @"%@", error);
	[document invalidateQueryAndModelCaches];
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);

	MADReportPageBuilder *builder = [MADReportPageBuilder builderForDocument: document];
	CGRect trim = [MADReportPageBuilder pageTrimBoxForDocument: document];
	NSUInteger pageCount = document.reportFormatter.numberOfPages;
	XCTAssertGreaterThan(pageCount, (NSUInteger)0);
	document.totalColumnReads = 0;
	document.totalRowReads = 0;
	NSUInteger totalLines = 0;
	NSUInteger literalCount = 0;
	NSUInteger decimalCount = 0;
	for (NSUInteger pageIndex = 0; pageIndex < pageCount; pageIndex++) {
		NSError *pageError = nil;
		MADReportPageRepresentation *page = [builder buildPageAtIndex: pageIndex
														   inPageRect: trim
																 draw: NULL
																error: &pageError];
		XCTAssertNotNil(page, @"%@", pageError);
		if (page == nil) break;
		for (MADReportSectionRepresentation *section in [page allSections]) {
			for (MADReportSectionRowsRepresentation *row in [section allRows]) {
				for (MADReportLineRepresentation *line in [row allLines]) {
					totalLines++;
					NSString *text = [line text] ?: @"";
					if ([text isEqualToString:@"Café — 007"]) literalCount++;
					if ([text isEqualToString:@"0.10"]) decimalCount++;
				}
			}
		}
	}
	XCTAssertEqual(totalLines, (NSUInteger)72);
	XCTAssertEqual(document.totalColumnReads, (NSUInteger)48);
	XCTAssertEqual(document.totalRowReads, (NSUInteger)0);
	XCTAssertEqual(literalCount, (NSUInteger)12);
	XCTAssertEqual(decimalCount, (NSUInteger)24);
}


#pragma mark - Exact JSON transport

- (void)testExactJSONExportDeclaresEncodingsAndPreservesValues {
	NSString *directory = MADTestTextTemporaryDirectory();
	NSArray<NSString *> *keys = @[
		@"id", @"unsafe", @"i64max", @"i64min", @"safe", @"at53", @"negsafe", @"negat53",
		@"amount", @"big", @"neg",
		@"flag", @"text", @"nultext", @"emptytext", @"blob", @"emptyblob", @"nothing",
	];
	NSArray<NSNumber *> *types = @[
		@(MADDataTypeInteger), @(MADDataTypeLongLong), @(MADDataTypeLongLong), @(MADDataTypeLongLong),
		@(MADDataTypeLongLong), @(MADDataTypeLongLong), @(MADDataTypeLongLong), @(MADDataTypeLongLong),
		@(MADDataTypeDecimal), @(MADDataTypeDecimal), @(MADDataTypeDecimal),
		@(MADDataTypeBit), @(MADDataTypeString), @(MADDataTypeString), @(MADDataTypeString),
		@(MADDataTypeBlob), @(MADDataTypeBlob), @(MADDataTypeString),
	];
	MADTestTypedSchemaField *amount = [[MADTestTypedSchemaField alloc] init];
	amount.testDataType = MADDataTypeDecimal; amount.testDecimals = 4;
	MADTestTypedSchemaField *big = [[MADTestTypedSchemaField alloc] init];
	big.testDataType = MADDataTypeDecimal; big.testDecimals = 10;
	MADTestTypedSchemaField *neg = [[MADTestTypedSchemaField alloc] init];
	neg.testDataType = MADDataTypeDecimal; neg.testDecimals = 4;
	MADTestTypedSchemaField *idField = [[MADTestTypedSchemaField alloc] init];
	idField.testDataType = MADDataTypeInteger;
	MADTestTypedSchemaField *unsafeField = [[MADTestTypedSchemaField alloc] init];
	unsafeField.testDataType = MADDataTypeLongLong;
	MADTestTypedSchemaField *maxField = [[MADTestTypedSchemaField alloc] init];
	maxField.testDataType = MADDataTypeLongLong;
	MADTestTypedSchemaField *minField = [[MADTestTypedSchemaField alloc] init];
	minField.testDataType = MADDataTypeLongLong;
	MADTestTypedSchemaField *safeField = [[MADTestTypedSchemaField alloc] init];
	safeField.testDataType = MADDataTypeLongLong;
	MADTestTypedSchemaField *at53Field = [[MADTestTypedSchemaField alloc] init];
	at53Field.testDataType = MADDataTypeLongLong;
	MADTestTypedSchemaField *negSafeField = [[MADTestTypedSchemaField alloc] init];
	negSafeField.testDataType = MADDataTypeLongLong;
	MADTestTypedSchemaField *negAt53Field = [[MADTestTypedSchemaField alloc] init];
	negAt53Field.testDataType = MADDataTypeLongLong;
	MADTestTypedSchemaField *flagField = [[MADTestTypedSchemaField alloc] init];
	flagField.testDataType = MADDataTypeBit;
	MADTestTypedSchemaField *textField = [[MADTestTypedSchemaField alloc] init];
	textField.testDataType = MADDataTypeString;
	MADTestTypedSchemaField *nulTextField = [[MADTestTypedSchemaField alloc] init];
	nulTextField.testDataType = MADDataTypeString;
	MADTestTypedSchemaField *emptyTextField = [[MADTestTypedSchemaField alloc] init];
	emptyTextField.testDataType = MADDataTypeString;
	MADTestTypedSchemaField *blobField = [[MADTestTypedSchemaField alloc] init];
	blobField.testDataType = MADDataTypeBlob;
	MADTestTypedSchemaField *emptyBlobField = [[MADTestTypedSchemaField alloc] init];
	emptyBlobField.testDataType = MADDataTypeBlob;
	MADTestTypedSchemaField *nothingField = [[MADTestTypedSchemaField alloc] init];
	nothingField.testDataType = MADDataTypeString;
	NSDictionary *fields = @{
		@"id": idField, @"unsafe": unsafeField, @"i64max": maxField, @"i64min": minField,
		@"safe": safeField, @"at53": at53Field, @"negsafe": negSafeField, @"negat53": negAt53Field,
		@"amount": amount, @"big": big, @"neg": neg, @"flag": flagField,
		@"text": textField, @"nultext": nulTextField, @"emptytext": emptyTextField,
		@"blob": blobField, @"emptyblob": emptyBlobField, @"nothing": nothingField,
	};
	NSData *blob = [NSData dataWithBytes: "\x00\xff\x10opaque" length: 9];
	NSString *nulText = [NSString stringWithFormat: @"a%Cb", (unichar)0];
	NSArray<NSDictionary *> *rows = @[ @{
		@"id": @1,
		@"unsafe": @9007199254740993LL,
		@"i64max": @(LLONG_MAX),
		@"i64min": @(LLONG_MIN),
		@"safe": @9007199254740991LL,
		@"at53": @9007199254740992LL,
		@"negsafe": @-9007199254740991LL,
		@"negat53": @-9007199254740992LL,
		@"amount": [NSDecimalNumber decimalNumberWithString: @"12345678901234.5678"],
		@"big": [NSDecimalNumber decimalNumberWithString: @"1234567890123456789012345678.1234567891"],
		@"neg": [NSDecimalNumber decimalNumberWithString: @"-0.0001"],
		@"flag": @NO,
		@"text": @"00123",
		@"nultext": nulText,
		@"emptytext": @"",
		@"blob": blob,
		@"emptyblob": [NSData data],
		@"nothing": [NSNull null],
	} ];
	MADTestExportDocument *document = MADTestExactExportDocument(directory, keys, types, rows, fields);
	MADTestCountingTable *table = (MADTestCountingTable *)document.dataTable;
	NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"exact.json"]];
	NSError *error = nil;
	MADReportExporterJSON *exporter = [[MADReportExporterJSON alloc] init];
	XCTAssertTrue([MADReportExporterJSON supportsExactValues]);
	XCTAssertTrue([exporter exportDocument: document toURL: url options: MADReportExportOptionsExactValues error: &error], @"%@", error);
	NSString *text = MADTestTextStringFromData([NSData dataWithContentsOfURL: url]);
	XCTAssertNotNil(text);
	XCTAssertTrue([text rangeOfString: @"\"format\": \"mad.report/2\""].location != NSNotFound);
	XCTAssertTrue([text rangeOfString: @"\"encoding\": \"decimal-string\""].location != NSNotFound);
	XCTAssertTrue([text rangeOfString: @"\"unsafe\": \"9007199254740993\""].location != NSNotFound);
	XCTAssertTrue([text rangeOfString: @"\"i64min\": \"-9223372036854775808\""].location != NSNotFound);
	XCTAssertTrue([text rangeOfString: @"\"safe\": 9007199254740991"].location != NSNotFound);
	XCTAssertTrue([text rangeOfString: @"\"at53\": \"9007199254740992\""].location != NSNotFound);
	XCTAssertTrue([text rangeOfString: @"\"negsafe\": -9007199254740991"].location != NSNotFound);
	XCTAssertTrue([text rangeOfString: @"\"negat53\": \"-9007199254740992\""].location != NSNotFound);
	XCTAssertTrue([text rangeOfString: @"\"amount\": \"12345678901234.5678\""].location != NSNotFound);
	XCTAssertTrue([text rangeOfString: @"\"big\": \"1234567890123456789012345678.1234567891\""].location != NSNotFound);
	XCTAssertTrue([text rangeOfString: @"\"text\": \"00123\""].location != NSNotFound);

	NSDictionary *root = [NSJSONSerialization JSONObjectWithData: [NSData dataWithContentsOfURL: url] options: 0 error: NULL];
	NSDictionary *row = root[@"rows"][0];
	XCTAssertEqualObjects(root[@"format"], @"mad.report/2");
	XCTAssertEqualObjects(row[@"id"], @1);
	XCTAssertEqualObjects(row[@"unsafe"], @"9007199254740993");
	XCTAssertEqualObjects(row[@"i64max"], @"9223372036854775807");
	XCTAssertEqualObjects(row[@"i64min"], @"-9223372036854775808");
	XCTAssertEqualObjects(row[@"safe"], @9007199254740991LL);
	XCTAssertEqualObjects(row[@"at53"], @"9007199254740992");
	XCTAssertEqualObjects(row[@"negsafe"], @-9007199254740991LL);
	XCTAssertEqualObjects(row[@"negat53"], @"-9007199254740992");
	XCTAssertEqualObjects(row[@"amount"], @"12345678901234.5678");
	XCTAssertEqualObjects(row[@"big"], @"1234567890123456789012345678.1234567891");
	XCTAssertEqualObjects(row[@"neg"], @"-0.0001");
	XCTAssertEqualObjects(row[@"flag"], @NO);
	XCTAssertEqualObjects(row[@"text"], @"00123");
	XCTAssertEqualObjects(row[@"nultext"], nulText);
	XCTAssertEqualObjects(row[@"emptytext"], @"");
	XCTAssertEqualObjects(row[@"blob"], [blob base64EncodedStringWithOptions: 0]);
	XCTAssertEqualObjects(row[@"emptyblob"], @"");
	XCTAssertTrue(row[@"nothing"] == [NSNull null]);

	// The legacy export keeps its v1 shape and omits the exact metadata.
	NSURL *legacyURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"legacy.json"]];
	error = nil;
	XCTAssertTrue([exporter exportDocument: document toURL: legacyURL options: MADReportExportOptionsNone error: &error], @"%@", error);
	NSString *legacy = MADTestTextStringFromData([NSData dataWithContentsOfURL: legacyURL]);
	XCTAssertTrue([legacy rangeOfString: @"\"format\": \"mad.report/1\""].location != NSNotFound);
	XCTAssertTrue([legacy rangeOfString: @"\"encoding\""].location == NSNotFound);
	[table closeConnections];
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

- (void)testExactJSONExportRefusesUnrepresentableValueAndPreservesDestination {
	NSString *directory = MADTestTextTemporaryDirectory();
	MADTestTypedSchemaField *amount = [[MADTestTypedSchemaField alloc] init];
	amount.testDataType = MADDataTypeDecimal; amount.testDecimals = 4;
	MADTestExportDocument *document = MADTestExactExportDocument(directory, @[@"amount"], @[@(MADDataTypeDecimal)],
		@[ @{ @"amount": @"NaN" } ], @{ @"amount": amount });
	MADTestCountingTable *table = (MADTestCountingTable *)document.dataTable;
	NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"refused.json"]];
	NSData *previous = [@"previous report bytes\n" dataUsingEncoding: NSUTF8StringEncoding];
	XCTAssertTrue([previous writeToURL: url atomically: YES]);
	NSError *error = nil;
	XCTAssertFalse([[[MADReportExporterJSON alloc] init] exportDocument: document toURL: url
																options: MADReportExportOptionsExactValues error: &error]);
	XCTAssertEqualObjects(error.domain, @"MADReportExport");
	XCTAssertEqual(error.code, (NSInteger)6);
	XCTAssertEqualObjects(error.userInfo[@"MADReportExportColumnKey"], @"amount");
	XCTAssertEqualObjects([NSData dataWithContentsOfURL: url], previous, @"a refused exact export leaves the previous destination");
	XCTAssertFalse([error.localizedDescription rangeOfString: @"NaN"].location != NSNotFound,
				   @"the refusal does not echo the rejected value");
	[table closeConnections];
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

- (void)testPageBuilderPreparedDefinitionsTrackDefinitionChanges {
	MADPreparedTestRun();
}

- (void)testPageBuilderPreparedFieldMetadataAndScopeInvalidation {
	MADPreparedFieldMetadataRun();
}

- (void)testEscapingRunsMatchPriorBehaviorAcrossOutputs {
	MADPreparedEscapingTestRun();
}

- (void)testFormatterPageIndexBuilderSnapshotsMembershipAndTotals {
	MADIndexTestRun();
}

- (void)testFailedRefreshFromMalformedDecimalPreservesPublishedResultReceiptAndOutput {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:NULL error:NULL];
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"refresh-source.sqlite"]];
	XCTAssertTrue(MADCompositionCreateSource(sourceURL, @[
		@"CREATE TABLE items (id INTEGER, amount \"TEXT MAD_DECIMAL(38,2)\");",
		@"INSERT INTO items VALUES (1, '1.25'), (2, '2.50');",
	]), @"valid source created");
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionDocumentOfClass([MADHeadlessDocument class],
																   @"Bug067Refresh.mad", sourceURL,
																   @"items", @[@"id", @"amount"], &errorDescription);
	XCTAssertNotNil(document, @"%@", errorDescription);
	if (document == nil) return;
	MADDataResult *resultBefore = document.currentResult;
	XCTAssertNotNil(resultBefore);
	NSString *amountKey = MADCompositionLogicalKey(resultBefore, @"amount");
	XCTAssertNotNil(amountKey);
	XCTAssertEqual(resultBefore.numberOfRows, (NSUInteger)2);
	XCTAssertEqualWithAccuracy(MADCompositionValue(document.dataTable, 1, amountKey), 1.25, 0.0001);

	NSDictionary *manifestBefore = nil;
	NSError *error = nil;
	MADPublicationReceiptState receiptStateBefore = MADPublicationReadReceipt(document, &manifestBefore, &error);
	XCTAssertEqual(receiptStateBefore, MADPublicationReceiptStateValid, @"%@", error);
	NSString *receiptPath = [document.cachedFilesDirectory.path stringByAppendingPathComponent:@"generation.json"];
	NSData *receiptBefore = [NSData dataWithContentsOfFile:receiptPath];
	XCTAssertNotNil(receiptBefore);
	XCTAssertNotNil(manifestBefore);

	NSURL *beforeURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"before.report.json"]];
	error = nil;
	XCTAssertTrue([[[MADReportExporterJSONReport alloc] init] exportDocument:document
																	   toURL:beforeURL
																	 options:MADReportExportOptionsDeterministic
																	   error:&error], @"%@", error);
	NSData *outputBefore = [NSData dataWithContentsOfURL:beforeURL];
	XCTAssertNotNil(outputBefore);

	// A refresh encountering a malformed Decimal from the source must fail and
	// leave the previous result, receipt and exported output untouched.
	XCTAssertTrue(MADCompositionCreateSource(sourceURL, @[
		@"UPDATE items SET amount = 'not-a-number' WHERE id = 1;",
	]), @"source corrupted");
	[document invalidateQueryAndModelCaches];
	error = nil;
	XCTAssertFalse(MADReportExporterRefreshDocument(document, &error), @"malformed Decimal must fail refresh");
	XCTAssertNotNil(error);
	XCTAssertNil(document.pendingResult);
	XCTAssertEqualObjects(document.currentResult.identifier, resultBefore.identifier);
	XCTAssertEqual(document.currentResult.numberOfRows, (NSUInteger)2);
	XCTAssertEqualWithAccuracy(MADCompositionValue(document.dataTable, 1, amountKey), 1.25, 0.0001);
	XCTAssertEqualWithAccuracy(MADCompositionValue(document.dataTable, 2, amountKey), 2.50, 0.0001);

	NSDictionary *manifestAfter = nil;
	error = nil;
	XCTAssertEqual(MADPublicationReadReceipt(document, &manifestAfter, &error), receiptStateBefore, @"%@", error);
	XCTAssertEqualObjects(manifestAfter, manifestBefore);
	XCTAssertEqualObjects([NSData dataWithContentsOfFile:receiptPath], receiptBefore, @"the receipt is unchanged");
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:beforeURL], outputBefore, @"the previous output file is untouched");
	NSURL *afterURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"after-failure.report.json"]];
	error = nil;
	XCTAssertTrue([[[MADReportExporterJSONReport alloc] init] exportDocument:document
																	   toURL:afterURL
																	 options:MADReportExportOptionsDeterministic
																	   error:&error], @"%@", error);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:afterURL], outputBefore,
						  @"the failed refresh leaves the published output identical");

	// Repairing the source permits a fresh generation with the new exact value.
	XCTAssertTrue(MADCompositionCreateSource(sourceURL, @[
		@"UPDATE items SET amount = '9.99' WHERE id = 1;",
	]), @"source repaired");
	[document invalidateQueryAndModelCaches];
	error = nil;
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
	XCTAssertNotEqualObjects(document.currentResult.identifier, resultBefore.identifier);
	XCTAssertEqualWithAccuracy(MADCompositionValue(document.dataTable, 1, amountKey), 9.99, 0.0001);
}

- (void)testSharedExportsPreserveLiveDocumentFormatterLayout {
	MADHeadlessDocument *document = MADReportExporterNewPublicationDocument();
	XCTAssertNotNil(document, @"the London fixture could not be copied and opened");
	if (document == nil) return;
	NSError *error = nil;
	XCTAssertTrue(MADReportExporterRefreshDocument(document, &error), @"%@", error);
	MADReportFormatter *formatter = document.reportFormatter;
	formatter.didRefresh = YES;
	[formatter format:document.paperSize contentChanged:YES];
	XCTAssertGreaterThan(formatter.numberOfPages, (NSUInteger)0);
	UIEdgeInsets liveMargins = formatter.page.margins;
	CGSize liveSize = formatter.page.layoutSize;
	NSString *liveOverride = formatter.overrideIdentifier;
	NSUInteger livePages = formatter.numberOfPages;
	NSArray<NSNumber *> *liveRows0 = [[formatter rowIDsForPage:0] copy];

	MADReportPageBuilder *viewerBuilder = [[MADReportPageBuilder alloc] initWithDataSource:document];
	CGRect viewerPage = [MADReportPageBuilder pageBoundsForDocument:document];
	NSError *pageError = nil;
	NSArray<MADReportLineRepresentation *> *beforeLines =
		MADPreparedTestPageLines(viewerBuilder, 0, viewerPage, &pageError);
	XCTAssertNil(pageError, @"%@", pageError);
	NSMutableArray<NSString *> *beforeTexts = [NSMutableArray array];
	for (MADReportLineRepresentation *line in beforeLines) [beforeTexts addObject:line.text ?: @""];

	NSArray<Class> *exporterClasses = @[
		[MADReportExporterJSONReport class],
		[MADReportExporterHTML class],
		[MADReportExporterHTMLFlow class],
		[MADReportExporterPDF class],
	];
	for (Class exporterClass in exporterClasses) {
		NSString *name = [NSString stringWithFormat:@"live-state-%@", NSStringFromClass(exporterClass)];
		NSURL *url = MADReportExporterOutputURL(name);
		id<MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
		error = nil;
		XCTAssertTrue([exporter exportDocument:document toURL:url options:MADReportExportOptionsNone error:&error],
					  @"%@ export failed: %@", NSStringFromClass(exporterClass), error);
		MADReportFormatter *after = document.reportFormatter;
		XCTAssertEqual(after, formatter, @"export keeps the document's formatter instance");
		XCTAssertEqual(after.numberOfPages, livePages, @"%@ export restored the live page count", NSStringFromClass(exporterClass));
		XCTAssertTrue(UIEdgeInsetsEqualToEdgeInsets(after.page.margins, liveMargins),
					  @"%@ export restored live margins (%.2f,%.2f,%.2f,%.2f) -> (%.2f,%.2f,%.2f,%.2f)",
					  NSStringFromClass(exporterClass),
					  liveMargins.top, liveMargins.left, liveMargins.bottom, liveMargins.right,
					  after.page.margins.top, after.page.margins.left, after.page.margins.bottom, after.page.margins.right);
		XCTAssertTrue(CGSizeEqualToSize(after.page.layoutSize, liveSize),
					  @"%@ export restored live layout size", NSStringFromClass(exporterClass));
		XCTAssertEqualObjects(after.overrideIdentifier, liveOverride,
							  @"%@ export restored the live override namespace", NSStringFromClass(exporterClass));
		XCTAssertEqualObjects([[after rowIDsForPage:0] copy], liveRows0,
							  @"%@ export restored the live first-page membership", NSStringFromClass(exporterClass));
		pageError = nil;
		NSArray<MADReportLineRepresentation *> *afterLines =
			MADPreparedTestPageLines(viewerBuilder, 0, viewerPage, &pageError);
		XCTAssertNil(pageError, @"%@", pageError);
		NSMutableArray<NSString *> *afterTexts = [NSMutableArray array];
		for (MADReportLineRepresentation *line in afterLines) [afterTexts addObject:line.text ?: @""];
		XCTAssertEqualObjects(afterTexts, beforeTexts,
							  @"%@ export left the live page representation unchanged", NSStringFromClass(exporterClass));
	}

	// A failed export after preparation restores the live state too.
	NSURL *directoryURL = MADReportExporterOutputURL(@"live-state-directory");
	XCTAssertTrue([[NSFileManager defaultManager] createDirectoryAtURL:directoryURL withIntermediateDirectories:YES attributes:nil error:NULL]);
	error = nil;
	XCTAssertFalse([[[MADReportExporterHTML alloc] init] exportDocument:document toURL:directoryURL
																options:MADReportExportOptionsNone error:&error]);
	MADReportFormatter *afterFailure = document.reportFormatter;
	XCTAssertTrue(UIEdgeInsetsEqualToEdgeInsets(afterFailure.page.margins, liveMargins));
	XCTAssertEqual(afterFailure.numberOfPages, livePages);
	XCTAssertEqualObjects([[afterFailure rowIDsForPage:0] copy], liveRows0);
}

- (void)testLayoutCacheIdentityInvalidatesAndReusesByDependency {
	MADLayoutCacheIdentityTestRun();
}

- (void)testLayoutCacheCorruptionRecoversOfflineAndMatchesCleanOutput {
	MADLayoutCacheCorruptionRecoveryTestRun();
}

- (void)testLayoutCacheUnrecoverableFailurePreservesDestination {
	MADLayoutCacheUnrecoverableTestRun();
}

#pragma mark - Simultaneous viewers and exports

static NSString *MADConcurrentErrorSummary(NSError * _Nullable error) {
	if (error == nil) return @"no error";
	NSMutableArray<NSString *> *parts = [NSMutableArray array];
	NSError *current = error;
	for (NSUInteger depth = 0; current != nil && depth < 6; depth++) {
		NSMutableString *part = [NSMutableString stringWithFormat:@"%@/%ld",
			current.domain ?: @"", (long)current.code];
		NSString *diagnostic = current.userInfo[@"MADQLDiagnosticCode"];
		NSString *reason = current.userInfo[@"MADQLReason"];
		NSString *operation = current.userInfo[@"MADReportRenderOperation"];
		if (diagnostic.length > 0) [part appendFormat:@"[%@]", diagnostic];
		if (reason.length > 0) [part appendFormat:@":%@", reason];
		if (operation.length > 0) [part appendFormat:@":%@", operation];
		[parts addObject:part];
		current = current.userInfo[NSUnderlyingErrorKey];
	}
	return parts.count > 0 ? [parts componentsJoinedByString:@" <- "] : @"unknown error";
}

- (void)testConcurrentOfflineExportsAndPageReadsShareOneCoherentPublication {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:NULL error:NULL];
	NSURL *sourceURL = nil;
	NSURL *documentURL = nil;
	NSError *error = nil;
	NSData *baseline = nil;
	@autoreleasepool {
		MADHeadlessDocument *document = MADLayoutCacheConfiguredDocument([MADHeadlessDocument class], @"ConcurrentView.mad", directory,
																		&sourceURL, NULL, NULL, NULL);
		LC_NOT_NIL(document, @"concurrent-view fixture opened");
		if (document == nil) return;
		documentURL = document.fileURL;
		[document format];
		LC_NIL(document.reportFormatter.renderError, "baseline export layout formats");
		baseline = MADLayoutCacheExportJSON(document, @"concurrent-baseline.report.json", &error);
		LC_NOT_NIL(baseline, error ? error.description : @"baseline export produced");
		LC_CHECK([document writeToURL:documentURL reproducible:NO error:&error],
				 error ? error.description.UTF8String : "saved for concurrent offline viewers");
	}
	LC_CHECK([[NSFileManager defaultManager] removeItemAtURL:sourceURL error:NULL],
			 "source removed before concurrent offline readers open");
	LC_CHECK(baseline.length > 0, "baseline export bytes exist");

	NSMutableArray<MADHeadlessDocument *> *documents = [NSMutableArray array];
	for (NSUInteger i = 0; i < 4; i++) {
		NSError *openError = nil;
		MADHeadlessDocument *reader = [MADHeadlessDocument documentWithContentsOfURL:documentURL error:&openError];
		LC_NOT_NIL(reader, openError ? openError.description : @"concurrent reader opened");
		if (reader == nil) return;
		[reader resetCache];
		[reader prepareForQuery];
		[reader format];
		LC_NIL(reader.reportFormatter.renderError, "concurrent reader layout formats cleanly");
		[documents addObject:reader];
	}

	dispatch_group_t group = dispatch_group_create();
	dispatch_queue_t queue = dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0);
	NSMutableArray<NSData *> *outputs = [NSMutableArray arrayWithCapacity:documents.count];
	NSMutableArray<NSString *> *exportErrors = [NSMutableArray array];
	NSMutableArray<NSString *> *readerDiagnostics = [NSMutableArray arrayWithCapacity:documents.count];
	for (NSUInteger i = 0; i < documents.count; i++) [readerDiagnostics addObject:@""];
	NSLock *resultLock = [[NSLock alloc] init];
	__block NSUInteger completed = 0;
	__block NSUInteger pageReadFailures = 0;
	for (NSUInteger i = 0; i < documents.count; i++) {
		MADHeadlessDocument *reader = documents[i];
		NSString *name = [NSString stringWithFormat:@"concurrent-%lu.report.json", (unsigned long)i];
		dispatch_group_async(group, queue, ^{
			@autoreleasepool {
				NSURL *url = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:name]];
				NSError *exportError = nil;
				BOOL exportOK = [[[MADReportExporterJSONReport alloc] init] exportDocument:reader
																					  toURL:url
																					options:MADReportExportOptionsDeterministic
																					  error:&exportError];
				NSError *capturedExportError = [exportError copy];
				NSError *readError = nil;
				NSData *data = nil;
				if (exportOK) {
					data = [NSData dataWithContentsOfURL:url options:0 error:&readError];
				}
				NSError *capturedReadError = [readError copy];
				NSError *snapshotError = nil;
				NSArray<NSString *> *snapshot = MADLayoutCachePageSnapshot(reader, &snapshotError);
				NSError *capturedSnapshotError = [snapshotError copy];
				NSUInteger numberOfPages = reader.reportFormatter.numberOfPages;
				BOOL pageOK = snapshot != nil && snapshot.count == numberOfPages;
				NSError *formatterError = [reader.reportFormatter.renderError copy];
				NSMutableString *diagnostic = [NSMutableString stringWithFormat:@"reader=%lu", (unsigned long)i];
				if (exportOK) {
					[diagnostic appendString:@" export=ok"];
				} else {
					[diagnostic appendFormat:@" export=failed(%@)", MADConcurrentErrorSummary(capturedExportError)];
				}
				if (!exportOK) {
					[diagnostic appendString:@" read=skipped"];
				} else if (data == nil) {
					[diagnostic appendFormat:@" read=failed(%@)", MADConcurrentErrorSummary(capturedReadError)];
				} else {
					[diagnostic appendFormat:@" read=ok(%lu bytes)", (unsigned long)data.length];
				}
				if (snapshot == nil) {
					[diagnostic appendFormat:@" snapshot=failed(%@)", MADConcurrentErrorSummary(capturedSnapshotError)];
				} else {
					[diagnostic appendFormat:@" snapshot=%@(%lu/%lu)",
						pageOK ? @"ok" : @"mismatch", (unsigned long)snapshot.count, (unsigned long)numberOfPages];
				}
				if (capturedSnapshotError != nil) {
					[diagnostic appendFormat:@" snapshotError=%@", MADConcurrentErrorSummary(capturedSnapshotError)];
				}
				if (formatterError != nil) {
					[diagnostic appendFormat:@" formatterError=%@", MADConcurrentErrorSummary(formatterError)];
				}
				[resultLock lock];
				completed += 1;
				if (!exportOK || data == nil) {
					[exportErrors addObject:[NSString stringWithFormat:@"reader=%lu %@ failed: %@",
						(unsigned long)i, exportOK ? @"read" : @"export",
						MADConcurrentErrorSummary(exportOK ? capturedReadError : capturedExportError)]];
				} else {
					[outputs addObject:data];
				}
				if (!pageOK) pageReadFailures += 1;
				readerDiagnostics[i] = [diagnostic copy];
				[resultLock unlock];
			}
		});
	}
	dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
	NSString *concurrentDiagnostics = [NSString stringWithFormat:
		@"completed=%lu/%lu exportErrors=%lu pageReadFailures=%lu outputs=%lu firstExportFailure=%@ readers=[%@]",
		(unsigned long)completed, (unsigned long)documents.count,
		(unsigned long)exportErrors.count, (unsigned long)pageReadFailures,
		(unsigned long)outputs.count, exportErrors.firstObject ?: @"none",
		[readerDiagnostics componentsJoinedByString:@" | "]];
	NSString *exportErrorsMessage = [NSString stringWithFormat:@"no concurrent export errors: %@", concurrentDiagnostics];
	NSString *pageReadsMessage = [NSString stringWithFormat:@"every concurrent reader validated all page records: %@", concurrentDiagnostics];
	NSString *outputsMessage = [NSString stringWithFormat:@"every concurrent export produced output: %@", concurrentDiagnostics];
	const char *exportErrorsUTF8 = exportErrorsMessage.UTF8String;
	const char *pageReadsUTF8 = pageReadsMessage.UTF8String;
	const char *outputsUTF8 = outputsMessage.UTF8String;
	LC_EQUAL(@(completed), @(documents.count), "every concurrent export completed");
	LC_EQUAL(@(exportErrors.count), @0, exportErrorsUTF8);
	LC_EQUAL(@(pageReadFailures), @0, pageReadsUTF8);
	LC_EQUAL(@(outputs.count), @(documents.count), outputsUTF8);
	for (NSData *data in outputs) {
		LC_EQUAL(data, baseline, "each concurrent export equals the single-writer baseline byte for byte");
	}
}

#pragma mark - Corrective pass: real formatter and disk-backed page aggregates

- (void)testLayoutBackedPageAggregatesTrackMembershipOrderWarmReopenAndOfflineFreshProcess {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
	NSURL *sourceURL = nil;
	NSURL *documentURL = nil;
	NSString *errorDescription = nil;
	NSDictionary *expectedInitial = MADLayoutAggregateExpected(@[@[@10, @20]], @[@[@100, @200]]);
	NSDictionary *expectedReversed = MADLayoutAggregateExpected(@[@[@20, @10]], @[@[@200, @100]]);
	NSDictionary *expectedFinal = MADLayoutAggregateExpected(@[@[@30, @25], @[@10]], @[@[@200, @300], @[@100]]);
	NSString *cacheDirectory = nil;
#if TARGET_OS_OSX
	NSDictionary<NSString *, NSData *> *filesBeforeChildren = nil;
#endif
	@autoreleasepool {
		MADHeadlessDocument *document = MADLayoutAggregateFixtureCreate(directory, &sourceURL, &documentURL, &errorDescription);
		XCTAssertNotNil(document, @"%@", errorDescription ?: @"layout aggregate document");
		if (document == nil) return;
		XCTAssertEqualObjects(MADLayoutAggregateState(document, NULL), expectedInitial,
							  @"initial page membership and totals follow the ascending rows");
		XCTAssertGreaterThanOrEqual(MADLayoutVersionedFiles(document).count, (NSUInteger)2,
									@"the real formatter published disk-backed versioned layout records");

		// Warm access after discarding decoded pages reads validated records again.
		[document.reportFormatter purgeDecodedLayoutCaches];
		XCTAssertEqualObjects(MADLayoutAggregateState(document, NULL), expectedInitial,
							  @"warm validated access returns the same page and totals");

		// Same membership, reversed display order at the same page index.
		XCTAssertTrue(MADLayoutAggregateSetSortAscending(document, NO, &errorDescription), @"%@",
					  errorDescription ?: @"sort descending");
		XCTAssertTrue(MADLayoutAggregateRefreshAndFormat(document, &errorDescription), @"%@",
					  errorDescription ?: @"format reversed");
		XCTAssertEqualObjects(MADLayoutAggregateState(document, NULL), expectedReversed,
							  @"reversing page order changes First/Last at page 0 while SUM stays exact");

		// Membership changes at the same page index: one row moves out, one new row enters.
		XCTAssertTrue(MADCompositionCreateSource(sourceURL, @[
			@"UPDATE items SET seq = 30 WHERE id = 2;",
			@"INSERT INTO items VALUES (3, 25, 300);",
		]), @"source membership updated");
		XCTAssertTrue(MADLayoutAggregateRefreshAndFormat(document, &errorDescription), @"%@",
					  errorDescription ?: @"format membership");
		XCTAssertEqualObjects(MADLayoutAggregateState(document, NULL), expectedFinal,
							  @"repagination changes page 0 membership and totals");
		[document.reportFormatter purgeDecodedLayoutCaches];
		XCTAssertEqualObjects(MADLayoutAggregateState(document, NULL), expectedFinal,
							  @"discarded decoded pages reload the same membership from disk");

		// File-URL save; a second renderer in this process recreates the formatter and reuses the disk layout.
		NSError *writeError = nil;
		XCTAssertTrue([document writeToURL:documentURL reproducible:NO error:&writeError], @"%@",
					  writeError ? writeError.description : @"saved document");
		cacheDirectory = [document.cachedFilesDirectory.path copy];
		NSArray<NSString *> *filesBefore = MADLayoutVersionedFiles(document);
		XCTAssertGreaterThanOrEqual(filesBefore.count, (NSUInteger)2,
									@"final layout store exists before renderer recreation");
	}
	{
		NSError *openError = nil;
		MADHeadlessDocument *reopened = [MADHeadlessDocument documentWithContentsOfURL:documentURL error:&openError];
		XCTAssertNotNil(reopened, @"%@", openError ? openError.description : @"same-process renderer recreation opened");
		if (reopened != nil) {
			[reopened resetCache];
			[reopened prepareForQuery];
			[reopened format];
			XCTAssertNil(reopened.reportFormatter.renderError, @"recreated renderer formats cleanly");
			XCTAssertEqualObjects(MADLayoutAggregateState(reopened, NULL), expectedFinal,
								  @"recreated renderer has the same page membership and totals");
			XCTAssertGreaterThanOrEqual(MADLayoutVersionedFiles(reopened).count, (NSUInteger)2,
										@"recreated renderer uses disk-backed layout files");
		}
	}
#if TARGET_OS_OSX
	filesBeforeChildren = MADLayoutAggregateVersionedFilesInDirectory(cacheDirectory);
	XCTAssertGreaterThanOrEqual(filesBeforeChildren.count, (NSUInteger)2,
								@"versioned files captured before fresh-process checks");

	// Source removed: both child processes are offline.
	NSError *removeError = nil;
	XCTAssertTrue(![[NSFileManager defaultManager] fileExistsAtPath:sourceURL.path] ||
				  [[NSFileManager defaultManager] removeItemAtURL:sourceURL error:&removeError], @"%@",
				  removeError ? removeError.description : @"source removed for offline fresh-process checks");
	XCTAssertTrue(MADLayoutAggregateRunFreshProcess(documentURL, directory, expectedFinal, &errorDescription), @"%@",
				  errorDescription ?: @"warm offline fresh-process reopen");
	XCTAssertEqualObjects(MADLayoutAggregateVersionedFilesInDirectory(cacheDirectory), filesBeforeChildren,
						  @"warm fresh-process reopen reads disk layout records without rewriting them");

	// Cold offline: delete the derived layout records; the fresh process must rebuild them from verified rows offline.
	for (NSString *name in filesBeforeChildren.allKeys) {
		[[NSFileManager defaultManager] removeItemAtPath:[cacheDirectory stringByAppendingPathComponent:name] error:NULL];
	}
	XCTAssertEqual(MADLayoutAggregateVersionedFilesInDirectory(cacheDirectory).count, (NSUInteger)0,
				   @"versioned layout files removed before cold offline reopen");
	XCTAssertTrue(MADLayoutAggregateRunFreshProcess(documentURL, directory, expectedFinal, &errorDescription), @"%@",
				  errorDescription ?: @"cold offline fresh-process reopen");
	XCTAssertGreaterThanOrEqual(MADLayoutAggregateVersionedFilesInDirectory(cacheDirectory).count, (NSUInteger)2,
								@"cold offline fresh-process reopen rebuilt disk layout records from persisted rows");
#endif
}

- (void)testLayoutBackedAggregateOfflineChild {
	NSDictionary<NSString *, NSString *> *environment = NSProcessInfo.processInfo.environment;
	NSString *documentPath = environment[@"MAD_LAYOUT_AGGREGATE_CHILD_DOCUMENT"];
	NSString *outputPath = environment[@"MAD_LAYOUT_AGGREGATE_CHILD_OUTPUT"];
	if (documentPath.length == 0 || outputPath.length == 0) return;
	NSError *error = nil;
	NSDictionary *state = nil;
	MADHeadlessDocument *document = [MADHeadlessDocument documentWithContentsOfURL:[NSURL fileURLWithPath:documentPath] error:&error];
	if (document == nil) {
		state = @{ @"error": error.description ?: @"open failed" };
	} else {
		[document resetCache];
		[document prepareForQuery];
		[document format];
		NSError *stateError = nil;
		state = MADLayoutAggregateState(document, &stateError);
		if (state == nil) state = @{ @"error": stateError.description ?: @"state failed" };
	}
	NSData *data = [NSJSONSerialization dataWithJSONObject:state options:0 error:NULL];
	[data writeToFile:outputPath atomically:YES];
}


@end
