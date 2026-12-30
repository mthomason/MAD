//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADReportExporterTests.m
//  Linux/Tests
//
//  The export seam end to end (docs/developers/cli.md §5.3, docs/developers/build/linux.md §9 Phase E): the
//  formats register themselves, and each Foundation exporter writes the London
//  fixture's rows -- the same bytes the Mac's `mad export` writes for the same
//  document, pinned here by a checksum of the whole output (Linux/README.md carries
//  the comparison and how it was made).
//
//  The document is the checked-in portable fixture MADHeadlessDocumentTests opens,
//  refreshed through the application's own chain, so the exporters are exercised on
//  the same rows the CLI's `refresh` verb produces rather than on a stub.
//

#import "MADTestSupport.h"
#import <Foundation/NSDecimalNumber.h>
#import <objc/runtime.h>
#import <string.h>
#include <stdlib.h>

#if defined(_WIN32)
#include <io.h>
#else
#include <unistd.h>
#endif

#import <MAD/MADDatabaseConnection+Constructor.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabaseCredentals.h>
#import <MADFoundation/MADCredential.h>
#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADReportFormatter.h>
#import <MAD/MADOperationRefresh.h>
#import <MAD/MADRefreshTelemetry.h>
#import <MAD/MADOperationRefreshInitialize.h>
#import <MAD/MADOperationRefreshInitalizeMainDataTable.h>
#import <MAD/MADReportExporting.h>
#import <MAD/MADReportExporterCSV.h>
#import <MAD/MADReportExporterTSV.h>
#import <MAD/MADReportExporterHTML.h>
#import <MAD/MADReportExporterHTMLFlow.h>
#import <MAD/MADReportExporterJSON.h>
#import <MAD/MADReportExporterJSONReport.h>
#import <MAD/MADReportExporterPDF.h>
#import <MAD/MADReportExporterPDFCairo.h>
#import <MAD/MADReportExporterRegistry.h>
#import <MAD/MADReportExporterText.h>
#import <MAD/MADReportExportSource.h>
#import <MAD/MADReportExportWriter.h>
#import <MAD/MADReportPageBuilder.h>
#import <MAD/MADImageResource.h>
#import <MAD/MADReportPageRepresentation.h>
#import <MAD/MADReportSectionRepresentation.h>
#import <MAD/MADReportSectionRowsRepresentation.h>
#import <MAD/MADReportLineRepresentation.h>
#import <MAD/MADValueProvider.h>
#import <MAD/MADQueryFull.h>
#import <MAD/MADPredicateOperator.h>
#import <MAD/RptqDocumentElementLabelDataField.h>
#import <MAD/RptqDocumentElementLabel.h>
#import <MAD/RptqDocumentElementGroupKey.h>
#import <MAD/RptqDocumentElementAggregate.h>
#import <MAD/RptqDocumentElementImage.h>
#import <MAD/RptqDocumentElementImage+Extras.h>
#import <MAD/RptqDocumentElementBarcode.h>
#import <MAD/RptqDocumentElementFormula.h>
#import <MAD/RptqDocumentElementLabelLink.h>
#import <MAD/RptqTextStyle.h>
#import <MAD/RptqDocumentElement+Extras.h>
#import <MAD/MADDocumentObjectDataReference.h>
#import <MAD/MADPrintPageElement.h>
#import <MAD/MADPrintPageElement+Constructor.h>
#import <MAD/MADReportLineRepresentation.h>
#import <MAD/RptqDocumentSection.h>
#import <MAD/RptqDocumentSection+Extras.h>
#import <MAD/RptqDocumentSectionRows.h>
#import <MAD/RptqDocumentSectionRows+Extras.h>
#import <MAD/RptqQueryGroup.h>
#import <MAD/RptqQueryGroup+Extras.h>
#import <MAD/MADSortOrder.h>
#import <MAD/MADDocumentObjectType.h>
#import <MADBarcodes/MADBarcodeType.h>
#import <MAD/RptqDatabaseSchemaTable.h>
#import <MAD/RptqQueryField+Extras.h>
#import <MAD/RptqQueryTable+Extras.h>
#import <MADFoundation/MADDataColumn.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqDatabase+Extras.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQueryTable.h>
#import <MAD/RptqQueryField.h>
#import <MAD/RptqQueryPredicate.h>
#import <MAD/RptqDatabaseSchemaField.h>
#import <MAD/RptqNumericFormat.h>
#import <MAD/RptqStoreContext.h>
#import <MAD/RptqObject.h>
#import <MAD/MADArchiveManager.h>
#import <MAD/MADDocumentStore.h>
#import <MAD/MADQueryLinkType.h>
#import <MAD/RptqAlignment.h>
#import <MAD/RptqDirectionalAsymmetry.h>
#import <MAD/RptqRect.h>
#import <MAD/RptqPoint.h>
#import <MAD/MADReportLineStyle.h>

#import <MADFoundation/MADApplication.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADOperationQueue.h>
#import <MADFoundation/MADOperationObserver.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/NSString+Comparison.h>

#import <MADSqlite3/MADDatabaseSqlite3.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>
#import <MADSqlite3/MADDataTableFast.h>
#import <MADSqlite3/MADArrayCaching.h>
#import <MADSqlite3/MADDataTableObjectEnumerator.h>

#import "sqlite3.h"
#if !defined(_WIN32)
#include <sys/stat.h>
#endif

// __FILE__ is absolute here (CMake hands the compiler an absolute path), so
// The test file's directory, walked up until the repository root (the directory
// holding Versions.yml) is found.  The Linux test lives at Linux/Tests and the
// Windows mirror at Windows/Engine/Tests, so a fixed number of levels cannot
// describe both.
static NSString *MADExporterRepositoryRoot(void) {
	NSString *directory = [@(__FILE__) stringByDeletingLastPathComponent];
	while (directory.length > 0) {
		if ([[NSFileManager defaultManager] fileExistsAtPath:
				[directory stringByAppendingPathComponent: @"Versions.yml"]]) {
			return directory;
		}
		directory = [directory stringByDeletingLastPathComponent];
	}
	return directory;
}

static NSString *MADExporterFixturePath(void) {
	return [[MADExporterRepositoryRoot() stringByAppendingPathComponent: @"CLI/Fixtures"]
			stringByAppendingPathComponent: @"London.portable.mad"];
}

static NSString *MADExporterSampleDatabasePath(void) {
	return [[MADExporterRepositoryRoot() stringByAppendingPathComponent:
			 @"MADDesigner/Resources/Assets/Samples.xcassets/Data/chinook.dataset"]
			stringByAppendingPathComponent: @"chinook.sqlite3"];
}

static BOOL MADExporterFixtureIsThere(void) {
	return [[NSFileManager defaultManager] fileExistsAtPath: MADExporterFixturePath()];
}

// The document's Sqlite3 connection stores a bare filename and MADURLFactory resolves
// it against the app-support directory, so the sample goes there (the same install
// MADHeadlessDocumentTests does).
static void MADExporterInstallSampleDatabase(void) {
	NSString *samplePath = MADExporterSampleDatabasePath();
	if (![[NSFileManager defaultManager] fileExistsAtPath: samplePath]) return;

	NSURL *supportDirectory = [MADURLFactory newURLLocalApplicationSupportDirectoryForGroupID: [MADApplication groupIdentifier]];
	NSURL *target = [supportDirectory URLByAppendingPathComponent: @"chinook.sqlite3"];
	NSFileManager *fileManager = [NSFileManager defaultManager];
	[fileManager createDirectoryAtURL: supportDirectory withIntermediateDirectories: YES attributes: nil error: NULL];
	[fileManager removeItemAtURL: target error: NULL];
	[fileManager copyItemAtURL: [NSURL fileURLWithPath: samplePath] toURL: target error: NULL];
}

/// The opened, refreshed fixture, or nil.  One document per process (opening the
/// same .mad twice would unarchive the second copy over the first one's guts), and
/// one refresh, which every export test then reads.
static MADHeadlessDocument *MADExporterDocument(void) {
	static MADHeadlessDocument *document = nil;
	static BOOL refreshed = NO;
	if (document == nil) {
		MADExporterInstallSampleDatabase();
		document = [[MADHeadlessDocument documentWithContentsOfURL: [NSURL fileURLWithPath: MADExporterFixturePath()]
															 error: NULL] retain];
	}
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

#pragma mark - Publication fixtures

static BOOL MADExporterRefreshDocument(MADHeadlessDocument *document, NSError **outError);
static RptqQueryPredicate *MADExporterAddImpossiblePredicate(MADHeadlessDocument *document);

// A document whose publication commit can be failed after the rows are staged.
@interface MADFailingPublicationDocument : MADHeadlessDocument
@property (nonatomic, assign) BOOL failPublication;
@property (nonatomic, assign) BOOL publishOnNextFormat;
@end

@implementation MADFailingPublicationDocument
- (BOOL)writePublishedColumnMapData:(NSData *)data toURL:(NSURL *)url error:(NSError * __autoreleasing *)error {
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
- (void)format {
	if (self.publishOnNextFormat) {
		self.publishOnNextFormat = NO;
		RptqQueryPredicate *predicate = MADExporterAddImpossiblePredicate(self);
		NSError *error = nil;
		MADExporterRefreshDocument(self, &error);
		MAD_PASS(predicate != nil, "the format-time publish built its predicate");
	}
	[super format];
}
@end

#pragma mark - Refresh commitment test hooks

@class MADDataResult;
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
@property (atomic) BOOL allowCommit;
@end
@implementation MADGateOrdinaryRefreshOperation
@synthesize pauseBeforeCommit = _pauseBeforeCommit;
@synthesize commitEntered = _commitEntered;
@synthesize allowCommit = _allowCommit;
- (BOOL)commitStagedPublicationWithError:(NSError * __autoreleasing *)error {
	if (self.pauseBeforeCommit) {
		self.commitEntered = YES;
		while (!self.allowCommit) [NSThread sleepForTimeInterval: 0.001];
	}
	return [super commitStagedPublicationWithError: error];
}
@end

@interface MADGateComposedRefreshOperation : MADOperationRefreshComposed
@property (atomic) BOOL pauseBeforeCommit;
@property (atomic) BOOL commitEntered;
@property (atomic) BOOL allowCommit;
@property (nonatomic, copy) NSString *gateLeafName;
@property (atomic) BOOL leafEntered;
@property (atomic) BOOL allowLeaf;
@end
@implementation MADGateComposedRefreshOperation
@synthesize pauseBeforeCommit = _pauseBeforeCommit;
@synthesize commitEntered = _commitEntered;
@synthesize allowCommit = _allowCommit;
@synthesize gateLeafName = _gateLeafName;
@synthesize leafEntered = _leafEntered;
@synthesize allowLeaf = _allowLeaf;
- (BOOL)commitStagedPublicationWithError:(NSError * __autoreleasing *)error {
	if (self.pauseBeforeCommit) {
		self.commitEntered = YES;
		while (!self.allowCommit) [NSThread sleepForTimeInterval: 0.001];
	}
	return [super commitStagedPublicationWithError: error];
}
- (nullable MADDataResult *)refreshLeafNode:(id)plan
								credentials:(nullable MADCredential *)credentials
							 cacheDirectory:(NSURL *)cacheDirectory {
	NSString *name = [plan valueForKey: @"name"];
	if (self.gateLeafName.length > 0 && [name isEqualToString: self.gateLeafName]) {
		self.leafEntered = YES;
		while (!self.allowLeaf) [NSThread sleepForTimeInterval: 0.001];
	}
	return [super refreshLeafNode: plan credentials: credentials cacheDirectory: cacheDirectory];
}
@end

@interface MADGatePublicationDocument : MADHeadlessDocument
@property (atomic) BOOL pauseBeforeCommit;
@property (atomic) BOOL forcedFailure;
@property (atomic) BOOL commitWriteEntered;
@property (atomic) BOOL allowCommit;
@end
@implementation MADGatePublicationDocument
@synthesize pauseBeforeCommit = _pauseBeforeCommit;
@synthesize forcedFailure = _forcedFailure;
@synthesize commitWriteEntered = _commitWriteEntered;
@synthesize allowCommit = _allowCommit;
- (BOOL)writePublishedColumnMapData:(NSData *)data toURL:(NSURL *)url error:(NSError * __autoreleasing *)error {
	if (self.pauseBeforeCommit) {
		self.commitWriteEntered = YES;
		while (!self.allowCommit) [NSThread sleepForTimeInterval: 0.001];
	}
	if (self.forcedFailure) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADGatePublication" code: 1
									 userInfo: @{ NSLocalizedDescriptionKey: @"forced publication failure" }];
		}
		return NO;
	}
	return [super writePublishedColumnMapData: data toURL: url error: error];
}
@end

@interface MADCleanupFailureDocument : MADGatePublicationDocument
@property (atomic) BOOL reportCleanupFailure;
@end
@implementation MADCleanupFailureDocument
@synthesize reportCleanupFailure = _reportCleanupFailure;
- (NSError *)discardPendingResult:(MADDataResult *)pendingResult {
	[super discardPendingResult: pendingResult];
	if (self.reportCleanupFailure && pendingResult != nil) {
		return [NSError errorWithDomain: @"MADCleanupFailure" code: 9
							   userInfo: @{ NSLocalizedDescriptionKey: @"forced cleanup failure" }];
	}
	return nil;
}
@end

@interface MADRefreshTestObserver : NSObject <MADOperationObserver>
@property (nonatomic, assign) MADHeadlessDocument *document;
@property (atomic) NSUInteger finishCount;
@property (nonatomic, retain) NSArray *finishErrors;
@property (nonatomic, retain) MADDataResult *pendingAtFinish;
@property (nonatomic, retain) NSArray *entriesAtFinish;
@end
@implementation MADRefreshTestObserver
@synthesize document = _document;
@synthesize finishCount = _finishCount;
@synthesize finishErrors = _finishErrors;
@synthesize pendingAtFinish = _pendingAtFinish;
@synthesize entriesAtFinish = _entriesAtFinish;
- (void)dealloc { [_finishErrors release]; [_pendingAtFinish release]; [_entriesAtFinish release]; [super dealloc]; }
- (void)operationDidStart:(MADOperation *)operation { (void)operation; }
- (void)operation:(MADOperation *)operation didProduceOperation:(NSOperation *)newOperation { (void)operation; (void)newOperation; }
- (void)operationDidFinish:(MADOperation *)operation errors:(NSArray<NSError *> *)errors {
	self.finishCount += 1;
	self.finishErrors = errors ?: @[];
	self.pendingAtFinish = self.document != nil ? self.document.pendingResult : nil;
	NSArray *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath: self.document.cachedFilesDirectory.path error: NULL];
	self.entriesAtFinish = [names sortedArrayUsingSelector: @selector(compare:)] ?: @[];
}
@end

@interface MADRefreshTestEnqueuer : NSObject
@property (nonatomic, retain) MADOperationQueue *queue;
@property (nonatomic, retain) NSArray *operations;
@end
@implementation MADRefreshTestEnqueuer
@synthesize queue = _queue;
@synthesize operations = _operations;
- (void)enqueue:(id)__unused ignored {
	for (NSOperation *operation in self.operations) {
		[self.queue addOperation: operation];
	}
}
@end


/// A fresh copy of the London fixture under a unique name, so opening it does not
/// unarchive over the shared export fixture's guts.
static MADFailingPublicationDocument *MADExporterNewPublicationDocument(void) {
	MADExporterInstallSampleDatabase();
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory
							  withIntermediateDirectories: YES
											   attributes: NULL
													error: NULL];
	NSString *name = [NSString stringWithFormat: @"publication-%@.mad", [[NSUUID UUID] UUIDString]];
	NSURL *copy = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: name]];
	NSError *error = nil;
	if (![[NSFileManager defaultManager] copyItemAtURL: [NSURL fileURLWithPath: MADExporterFixturePath()]
												 toURL: copy
												 error: &error]) {
		return nil;
	}
	return (MADFailingPublicationDocument *)[MADFailingPublicationDocument documentWithContentsOfURL: copy
																							  error: &error];
}

static BOOL MADExporterRefreshDocument(MADHeadlessDocument *document, NSError **outError) {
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
static RptqQueryPredicate *MADExporterAddImpossiblePredicate(MADHeadlessDocument *document) {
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

static void MADExporterRemovePredicate(MADHeadlessDocument *document, RptqQueryPredicate *predicate) {
	if (predicate == nil) return;
	RptqQuery *query = document.activeDocumentModel.defaultDatabase.defaultQuery;
	[query removeHasQueryPredicateObject: predicate];
	[document.storeContext deleteObject: predicate error: NULL];
}

// The three conditions every export test needs, in the shape MAD_NEED wants (it
// returns from the test, so it can only be used in a void function).
#define MAD_EXPORTER_REQUIRE_FIXTURE() \
	MAD_NEED(MADExporterFixtureIsThere(), @"CLI/Fixtures/London.portable.mad is missing (it is checked in)"); \
	MAD_NEED(MADExporterDocument() != nil, @"could not open the London fixture"); \
	MAD_NEED(MADExporterDocument().numberOfResults == 76, @"the fixture did not refresh (76 rows expected)")

/// A fresh directory for one export.
static NSURL *MADExporterOutputURL(NSString *name) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	return [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: name]];
}

/// The export a format writes for the fixture, or nil.
static NSData *MADExporterOutput(Class <MADReportExporting> exporterClass, NSString *name) {
	MADHeadlessDocument *document = MADExporterDocument();
	if (document == nil) return nil;

	NSURL *url = MADExporterOutputURL(name);
	id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
	NSError *error = nil;
	if (![exporter exportDocument: document toURL: url options: MADReportExportOptionsNone error: &error]) {
		MAD_PASS(NO, "the %s export failed: %s", [name UTF8String],
				 error != nil ? [[error description] UTF8String] : "no error given");
		return nil;
	}
	return [NSData dataWithContentsOfURL: url];
}

/// FNV-1a, 64 bit: the whole output's bytes in one number, so a spelling that
/// differs between GNUstep and Apple -- a number, a date, an escape -- fails here
/// rather than going unnoticed.  The constants are the Mac's `mad export` output for
/// the same document (Linux/README.md).
static uint64_t MADExporterChecksum(NSData *data) {
	uint64_t hash = 14695981039346656037ULL;
	const uint8_t *bytes = data.bytes;
	for (NSUInteger index = 0; index < data.length; index++) {
		hash ^= (uint64_t)bytes[index];
		hash *= 1099511628211ULL;
	}
	return hash;
}

#pragma mark - The registry

static void testTheFormatsAreRegistered(void) {
	NSArray <NSString *> *names = [MADReportExporterRegistry registeredFormatNames];
	MAD_PASS([names containsObject: @"text"], "text is registered");
	MAD_PASS([names containsObject: @"csv"], "csv is registered");
	MAD_PASS([names containsObject: @"tsv"], "tsv is registered");
	MAD_PASS([names containsObject: @"json"], "json is registered");

	MAD_PASS([names containsObject: @"json-report"], "json-report is registered");
	MAD_PASS_EQUAL([MADReportExporterRegistry exporterClassForFormat: @"JSON"], [MADReportExporterJSON class],
				   "the lookup is case-insensitive");
	MAD_PASS([MADReportExporterRegistry exporterClassForFormat: @"yaml"] == Nil,
			 "an unregistered format answers Nil");
}

// The render half is in this build now (docs/developers/build/linux.md §9 Phase E): the formats that
// need it -- json-report, html, html-flow -- run here, on the same page walk the
// PDF draws from on Apple.
static void testTheRenderSideFormatsRegisterHere(void) {
	MAD_PASS([MADReportExporterRegistry exporterClassForFormat: @"json-report"] != Nil, "json-report is registered");
	MAD_PASS([MADReportExporterRegistry exporterClassForFormat: @"html"] != Nil, "html is registered");
	MAD_PASS([MADReportExporterRegistry exporterClassForFormat: @"html-flow"] != Nil, "html-flow is registered");

	MAD_PASS([MADReportExporterJSONReport isAvailable], "the render half is compiled here, so json-report runs");
	MAD_PASS([MADReportExporterHTML isAvailable], "and the facsimile runs");
	MAD_PASS([MADReportExporterHTMLFlow isAvailable], "and the reflowable one runs");
}

// PDF runs here too now: the walk is MADReportPageBuilder's on every platform, and
// the headless body draws it into a Cairo PDF surface (MADReportExporterPDFCairo,
// docs/developers/build/pdf.md).  The bytes are not the Mac's -- the target is
// structural parity -- so this checks the file and the walk's page count, and
// MADPDFExportTests checks each line against the json-report.
static void testThePDFFormatRunsHere(void) {
	Class <MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: @"pdf"];
	MAD_PASS(exporterClass != Nil, "pdf is registered");
	MAD_PASS([exporterClass isAvailable], "this build produces it");
	MAD_PASS([exporterClass unavailableReason] == nil, "and gives no reason why it could not");
	MAD_PASS([exporterClass requiresOutputPath], "pdf needs --out, on every platform");
	MAD_PASS_EQUAL([exporterClass fileExtension], @"pdf", "and it is a .pdf");

	if (!MADExporterFixtureIsThere()) return;
	MADHeadlessDocument *document = MADExporterDocument();
	MAD_NEED(document != nil, @"could not open the London fixture");

	NSData *data = MADExporterOutput(exporterClass, @"london.pdf");
	if (data == nil) return;
	NSString *text = [[NSString alloc] initWithData: data encoding: NSISOLatin1StringEncoding];
	MAD_PASS([text hasPrefix: @"%PDF-1.4"], "the London fixture's PDF is a PDF");

	NSUInteger pages = 0;
	NSRange search = NSMakeRange(0, text.length);
	while (search.length > 0) {
		NSRange found = [text rangeOfString: @"/Type /Page " options: 0 range: search];
		if (found.location == NSNotFound) break;
		pages++;
		NSUInteger next = found.location + found.length;
		search = NSMakeRange(next, text.length - next);
	}
	MAD_PASS(pages == 5, "five pages, the walk's page count for the fixture (found %lu)", (unsigned long)pages);
	[text release];
}

#pragma mark - The formats

static void testTheTextExportIsATableOfTheRows(void) {
	MAD_EXPORTER_REQUIRE_FIXTURE();
	NSData *data = MADExporterOutput([MADReportExporterText class], @"london.txt");
	if (data == nil) return;
	NSString *text = [[NSString alloc] initWithData: data encoding: NSUTF8StringEncoding];

	MAD_PASS([text hasPrefix: @"Sqlite 3 -- 21 columns, 76 rows\n"], "the header names the driver and the shape");
	MAD_PASS([text rangeOfString: @"\"Customer0\".\"City\""].location != NSNotFound,
			 "the column keys are the ones the SELECT list writes");
	MAD_PASS([text rangeOfString: @"London"].location != NSNotFound, "the rows carry the London data");
	// The header, the blank line, the column-name line and one line per row.
	MAD_PASS([text componentsSeparatedByString: @"\n"].count == 80, "76 rows and three lines of framing");
	MAD_PASS_EQUAL(@(MADExporterChecksum(data)), @(0x03008506CF27F6EFULL),
				   "the text export's bytes are the ones the Mac writes (see this file's header)");
}

static void testTheCSVExportIsTheRowsAndTheColumnKeys(void) {
	MAD_EXPORTER_REQUIRE_FIXTURE();
	NSData *data = MADExporterOutput([MADReportExporterCSV class], @"london.csv");
	if (data == nil) return;
	NSString *csv = [[NSString alloc] initWithData: data encoding: NSUTF8StringEncoding];

	MAD_PASS([csv hasSuffix: @"\r\n"], "RFC 4180 line endings");
	MAD_PASS([csv rangeOfString: @"\"\"\"Album0\"\".\"\"AlbumId\"\"\""].location != NSNotFound,
			 "a column key with quotes in it is quoted and its quotes doubled");
	MAD_PASS([csv rangeOfString: @"phil.hughes@gmail.com"].location != NSNotFound, "the rows carry the London data");
	// The header and one line per row, plus the empty piece after the last CRLF.
	MAD_PASS([csv componentsSeparatedByString: @"\r\n"].count == 78, "76 rows and a header");
	MAD_PASS_EQUAL(@(MADExporterChecksum(data)), @(0xFF1C607E7D2F3391ULL),
				   "the csv export's bytes are the ones the Mac writes (see this file's header)");
}

static void testTheTSVExportIsTheRowsAndTheColumnKeys(void) {
	MAD_EXPORTER_REQUIRE_FIXTURE();
	NSData *data = MADExporterOutput([MADReportExporterTSV class], @"london.tsv");
	MAD_PASS(data != nil, "the TSV export can be read");
	if (data == nil) return;
	NSString *tsv = [[[NSString alloc] initWithData: data encoding: NSUTF8StringEncoding] autorelease];
	MAD_PASS([tsv hasSuffix: @"\n"] && [tsv rangeOfString: @"\r"].location == NSNotFound, "LF endings");
	MAD_PASS([tsv componentsSeparatedByString: @"\n"].count == 78, "76 rows, a header and a final LF");
	MAD_PASS([tsv hasPrefix: @"\"\"\"Album0\"\".\"\"AlbumId\"\"\"\t"], "quoted column key followed by a tab");
	MAD_PASS_EQUAL([MADReportExporterTSV escapedField: @"a\tb"], @"\"a\tb\"", "a tab quotes the field");
}

static void testTheJSONExportIsTheSchemaAndTheRows(void) {
	MAD_EXPORTER_REQUIRE_FIXTURE();
	NSData *data = MADExporterOutput([MADReportExporterJSON class], @"london.json");
	if (data == nil) return;
	NSString *json = [[NSString alloc] initWithData: data encoding: NSUTF8StringEncoding];

	MAD_PASS([json hasPrefix: @"{\n  \"format\": \"mad.report/1\","], "the schema is named first");
	MAD_PASS([json rangeOfString: @"\"driver\": \"Sqlite 3\""].location != NSNotFound, "the driver is named");
	MAD_PASS([json rangeOfString: @"\"rowCount\": 76"].location != NSNotFound, "the row count is the cache's");
	MAD_PASS([json rangeOfString: @"\"name\": \"City\""].location != NSNotFound,
			 "a column carries the schema field's name");
	MAD_PASS([json rangeOfString: @"\"table\": \"Customer\""].location != NSNotFound,
			 "a column carries the schema table's name");
	MAD_PASS([json rangeOfString: @"\"type\": \"String\""].location != NSNotFound,
			 "a column carries a stable type token");
	MAD_PASS([json rangeOfString: @"\"\\\"Invoice0\\\".\\\"Total\\\"\": 0.99"].location != NSNotFound,
			 "a real keeps its exact value -- not 0.99000000000000005 and not a string");
	MAD_PASS([json rangeOfString: @"\"\"Customer0\"\".\"\"City\"\"\": \"London\""].location == NSNotFound,
			 "the row keys are escaped JSON strings, not CSV-quoted");
	MAD_PASS([json rangeOfString: @"\"\\\"Customer0\\\".\\\"City\\\"\": \"London\""].location != NSNotFound,
			 "a row is keyed by the column key and carries the value");
	// One line per row, and the object closes without a trailing comma.
	MAD_PASS([json hasSuffix: @"\n  ]\n}\n"], "the rows array closes the object");
	MAD_PASS_EQUAL(@(MADExporterChecksum(data)), @(0xB548747AC759A4ABULL),
				   "the json export's bytes are the ones the Mac writes (see this file's header)");
}

static void testTheJSONReportAddsTheRenderedReport(void) {
	MAD_EXPORTER_REQUIRE_FIXTURE();
	NSData *data = MADExporterOutput([MADReportExporterJSONReport class], @"london.report.json");
	if (data == nil) return;
	NSString *json = [[NSString alloc] initWithData: data encoding: NSUTF8StringEncoding];

	// The data half is the json format's, and the report member follows it.
	MAD_PASS([json hasPrefix: @"{\n  \"format\": \"mad.report/1\","], "the schema is named first");
	MAD_PASS([json rangeOfString: @"\"rows\": ["].location != NSNotFound, "the rows are the data half's");
	MAD_PASS([json rangeOfString: @"\"report\": {\n    \"pages\": [\n"].location != NSNotFound,
			 "the report member holds the pages");
	MAD_PASS([json rangeOfString: @"\"type\": \"ReportHeader\""].location != NSNotFound,
			 "a section carries its type");
	MAD_PASS([json rangeOfString: @"\"kind\": \"LabelStatic\", \"frame\": ["].location != NSNotFound,
			 "a line carries its element kind and where it sits on the page");
	MAD_PASS([json rangeOfString: @"\"text\": \"Sales Report\""].location != NSNotFound,
			 "and its resolved text");
	// The frames are page coordinates: the trim box's 1pt origin, not the section's 0.
	MAD_PASS([json rangeOfString: @"\"frame\": [1, 1, 170, 29]" ].location != NSNotFound,
			 "the first line sits at the page's trim corner, where the PDF draws it");
	// The render side's bytes are the Mac's, like text/csv/json: the money in the
	// report is formatted from the document's own locale and precision, not the
	// machine's, so the same document writes the same report here (docs/project/registers/BUGS.md).
	// The London fixture repeats its inner InvoiceLine.InvoiceId key across
	// Album.Title boundaries, so the fixed group walk emits the inner footer for
	// each parent transition.
	MAD_PASS_EQUAL(@(MADExporterChecksum(data)), @(0xB42CCC8DD90086C3ULL),
				   "the report member's bytes are the ones the Mac writes");
}

static void testTheHTMExportIsAFacsimileOfThePages(void) {
	MAD_EXPORTER_REQUIRE_FIXTURE();
	NSData *data = MADExporterOutput([MADReportExporterHTML class], @"london.html");
	if (data == nil) return;
	NSString *html = [[NSString alloc] initWithData: data encoding: NSUTF8StringEncoding];

	MAD_PASS([html hasPrefix: @"<!doctype html>\n<html lang=\"en\">\n"], "it is an HTML file");
	MAD_PASS([html rangeOfString: @"<title>London.portable</title>"].location != NSNotFound, "titled for the document");
	// One CSS page box per walked page, at the PDF's own page size.
	MAD_PASS([html rangeOfString: @"@page { size: 612pt 792pt; margin: 0 }"].location != NSNotFound,
			 "the printed page is the PDF's page");
	NSUInteger pages = 0;
	for (NSString *piece in [html componentsSeparatedByString: @"<div class=\"page\""]) pages++;
	MAD_PASS(pages - 1 == 5, "five page boxes for the five the walk lays out");
	MAD_PASS([html rangeOfString: @"data-kind=\"LabelStatic\" style=\"left:1pt; top:1pt; width:170pt; height:29pt;" ].location != NSNotFound,
			 "an element is a box at its walked frame");
	MAD_PASS([html rangeOfString: @"font-family:'Verdana', sans-serif; font-size:22pt; font-weight:bold"].location != NSNotFound,
			 "styled with the element's own font, size and traits");
	MAD_PASS([html rangeOfString: @"Sales Report"].location != NSNotFound, "and it carries the report's text");
	MAD_PASS([html rangeOfString: @"white-space: pre; overflow: hidden; text-overflow: ellipsis"].location != NSNotFound,
			 "one line, clipped with an ellipsis: the renderer's own line-break rule");
	MAD_PASS([html hasSuffix: @"</body>\n</html>\n"], "and it closes");
	MAD_PASS_EQUAL(@(MADExporterChecksum(data)), @(0x18BF1ACFE8579AB7ULL),
				   "the facsimile's bytes are the ones the Mac writes");
}

static void testTheHTMLFlowExportIsTheSectionsAndRows(void) {
	MAD_EXPORTER_REQUIRE_FIXTURE();
	NSData *data = MADExporterOutput([MADReportExporterHTMLFlow class], @"london.flow.html");
	if (data == nil) return;
	NSString *html = [[NSString alloc] initWithData: data encoding: NSUTF8StringEncoding];

	MAD_PASS([html rangeOfString: @"<section data-type=\"ReportHeader\" data-visible=\"true\">"].location != NSNotFound,
			 "a section is a section");
	MAD_PASS([html rangeOfString: @"<section data-type=\"Body\" data-visible=\"true\">"].location != NSNotFound,
			 "the detail rows are one");
	MAD_PASS([html rangeOfString: @"<tr><td class=\"s"].location != NSNotFound, "a row is a table row");
	MAD_PASS([html rangeOfString: @"data-kind=\"LabelDynamic\""].location != NSNotFound, "a cell says what kind of element it is");
	MAD_PASS([html rangeOfString: @"Blue Rythm Fantasy"].location != NSNotFound, "and carries the data");
	// The page furniture is emitted once, not once per page.
	NSUInteger headers = 0;
	for (NSString *piece in [html componentsSeparatedByString: @"data-type=\"PageHeader\""]) headers++;
	MAD_PASS(headers - 1 == 1, "the page header appears once, not five times");
	// A style table rather than an inline style per cell.
	MAD_PASS([html rangeOfString: @".s1 { font-family:"].location != NSNotFound, "the styles are a class table");
	MAD_PASS([html rangeOfString: @"<section data-type=\"GroupFooter\" data-group-level=\"0\" data-visible=\"false\">"].location != NSNotFound,
			 "an invisible section is named and left empty");
	MAD_PASS_EQUAL(@(MADExporterChecksum(data)), @(0xB1BE92B1994C19F1ULL),
				   "the reflowable file's bytes are the ones the Mac writes");
}

#pragma mark - The defined order, shared by the three comparison sites

static NSComparisonResult MADExporterCollationResult(NSString *lhs, NSString *rhs) {
	const char *l = lhs.UTF8String;
	const char *r = rhs.UTF8String;
	int result = compare_string_utf8_localized_asc_collation(NULL,
															 (int)[lhs lengthOfBytesUsingEncoding:NSUTF8StringEncoding], l,
															 (int)[rhs lengthOfBytesUsingEncoding:NSUTF8StringEncoding], r);
	return (NSComparisonResult)result;
}

static void testTheFormatterComparesStringGroupKeysByTheDefinedOrder(void) {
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
			NSComparisonResult expected = [lhs mad_orderedCompare: rhs];
			NSComparisonResult formatterResult = [MADReportFormatter compareValue: lhs
																		withValue: rhs
																	  forDataType: MADDataTypeString];
			MAD_PASS(formatterResult == expected,
					 "the formatter and -mad_orderedCompare: agree on '%s' vs '%s'",
					 lhs.UTF8String, rhs.UTF8String);
			MAD_PASS(MADExporterCollationResult(lhs, rhs) == expected,
					 "the collation and -mad_orderedCompare: agree on '%s' vs '%s'",
					 lhs.UTF8String, rhs.UTF8String);
		}
	}
}

#pragma mark - The value presentations, shared by the formats

static void testNumbersAreSpelledInOneRoundTripForm(void) {
	MAD_PASS_EQUAL([MADReportExportSource stringForNumber: @1], @"1", "an integer");
	MAD_PASS_EQUAL([MADReportExportSource stringForNumber: @3.0], @"3", "an integral real prints as an integer");
	MAD_PASS_EQUAL([MADReportExportSource stringForNumber: @0.99], @"0.99", "a real keeps its digits");
	MAD_PASS_EQUAL([MADReportExportSource stringForNumber: @(0.1 + 0.2)], @"0.30000000000000004",
				   "a real that needs 17 digits gets them");
	MAD_PASS_EQUAL([MADReportExportSource stringForNumber: [NSDecimalNumber decimalNumberWithString: @"1158.38"]],
				   @"1158.38", "an NSDecimalNumber bypasses the double spelling");
	MAD_PASS_EQUAL([MADReportExportSource stringForNumber: [NSDecimalNumber decimalNumberWithString: @"5.94"]],
				   @"5.94", "an NSDecimalNumber keeps its exact decimal digits");
	MAD_PASS_EQUAL([MADReportExportSource stringForNumber: [NSDecimalNumber decimalNumberWithString: @"-12345678901234567890123456789012345678"]],
				   @"-12345678901234567890123456789012345678", "a 38-digit NSDecimalNumber stays exact");
}

static void testDatesAreISO8601InUTC(void) {
	NSDate *date = [NSDate dateWithTimeIntervalSince1970: 979257600];	// 2001-01-12 00:00:00Z
	MAD_PASS_EQUAL([MADReportExportSource stringForDate: date], @"2001-01-12T00:00:00Z", "the ISO 8601 UTC spelling");
}

#pragma mark - Publication

static void testSuccessfulRefreshPublishesOneCompleteResult(void) {
	MADHeadlessDocument *document = MADExporterNewPublicationDocument();
	MAD_PASS(document != nil, "the London fixture could not be copied and opened");
	if (document == nil) return;

	NSError *error = nil;
	MAD_PASS(MADExporterRefreshDocument(document, &error), "the refresh publishes: %s", [[error description] UTF8String]);
	MADDataResult *result = document.currentResult;
	MAD_PASS(result != nil, "the refresh published a result");
	MAD_PASS(result.identifier.length > 0, "the result has a generation identifier");
	MAD_PASS(result.rowDatabaseURL != nil, "the result names its row database");
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath: result.rowDatabaseURL.path], "the row database exists");
	MAD_PASS_EQUAL(result.columnMapURL.path, document.urlDataTableCache.path, "the column map is the stable one");
	MAD_PASS(result.numberOfRows == document.numberOfResults, "the result's row count is the document's");
	MAD_PASS(result.numberOfRows == (NSUInteger)76, "the London fixture published 76 rows");
	MAD_PASS_EQUAL(result.columnKeys, document.mainQuery.fieldKeys, "the columns are the active-field projection");
	for (NSString *key in result.columnKeys) {
		MAD_PASS(result.columns[key] != nil, "the column map has %s", [key UTF8String]);
		MAD_PASS_EQUAL(result.columns[key].identifier, key, "the column key is the field key");
	}

	MADDataTableFast *reopened = [[MADDataTableFast alloc] initWithId: document.filename.hash];
	reopened.cacheDelegate = document;
	MAD_PASS([reopened loadFromCacheWithUrl: document.urlDataTableCache error: &error],
			 "the stable cache reopens: %s", [[error description] UTF8String]);
	MAD_PASS(reopened.numberOfRows == result.numberOfRows, "the reopened table has the published rows");
	MAD_PASS(reopened.columnKeys.count == result.columnKeys.count, "the reopened table has the published columns");
}

static void testZeroRowRefreshPublishesTheProjectedColumns(void) {
	MADHeadlessDocument *document = MADExporterNewPublicationDocument();
	MAD_PASS(document != nil, "the London fixture could not be copied and opened");
	if (document == nil) return;

	RptqQueryPredicate *predicate = MADExporterAddImpossiblePredicate(document);
	MAD_PASS(predicate != nil, "the fixture has an integer query field to constrain");
	NSError *error = nil;
	MAD_PASS(MADExporterRefreshDocument(document, &error), "the zero-row refresh publishes: %s", [[error description] UTF8String]);
	MADDataResult *result = document.currentResult;
	MAD_PASS(result != nil, "the zero-row refresh published a result");
	MAD_PASS(result.numberOfRows == (NSUInteger)0, "the published result has no rows");
	MAD_PASS(result.columnKeys.count > 0, "the published result still has columns");
	MAD_PASS_EQUAL(result.columnKeys, document.mainQuery.fieldKeys, "the columns are the projection");
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath: result.rowDatabaseURL.path], "the row table exists");
}

static void testFailedPublicationLeavesTheLastResultUsable(void) {
	MADFailingPublicationDocument *document = MADExporterNewPublicationDocument();
	MAD_PASS(document != nil, "the London fixture could not be copied and opened");
	if (document == nil) return;

	NSError *error = nil;
	MAD_PASS(MADExporterRefreshDocument(document, &error), "A publishes: %s", [[error description] UTF8String]);
	MADDataResult *a = document.currentResult;
	MAD_PASS(a != nil, "A is published");
	NSUInteger aRows = a.numberOfRows;
	NSArray *aKeys = a.columnKeys;
	NSString *aIdentifier = a.identifier;
	NSString *aRowPath = a.rowDatabaseURL.path;
	MAD_PASS(aRows == (NSUInteger)76, "A has the fixture's rows");

	MADReportExportSource *pinned = [MADReportExportSource sourceWithDocument: document error: &error];
	MAD_PASS(pinned != nil, "the export source pins A");
	MAD_PASS(pinned.numberOfRows == aRows, "the pinned source sees A's rows");
	MAD_PASS_EQUAL(pinned.columnKeys, aKeys, "the pinned source sees A's columns");

	// B is a different result: same projection, zero rows.  Its rows are written,
	// then the publication commit is forced to fail.
	RptqQueryPredicate *predicate = MADExporterAddImpossiblePredicate(document);
	MAD_PASS(predicate != nil, "B constrains an integer field");
	document.failPublication = YES;
	error = nil;
	MAD_PASS(!MADExporterRefreshDocument(document, &error), "the forced publication fails the refresh");
	MAD_PASS(error != nil, "the failed refresh reports an error");
	document.failPublication = NO;
	MADExporterRemovePredicate(document, predicate);

	MADDataResult *current = document.currentResult;
	MAD_PASS(current != nil, "A is still current");
	MAD_PASS_EQUAL(current.identifier, aIdentifier, "A's generation is still current");
	MAD_PASS_EQUAL(current.columnKeys, aKeys, "A's column map is still current");
	MAD_PASS(current.numberOfRows == aRows, "A's rows are still current");
	MAD_PASS_EQUAL(current.rowDatabaseURL.path, aRowPath, "A's row database is still current");
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath: aRowPath], "A's row database is still there");

	MADReportExportSource *fresh = [MADReportExportSource sourceWithDocument: document error: &error];
	MAD_PASS(fresh != nil, "a fresh export source pins A");
	MADReportExportSource *sources[] = { pinned, fresh };
	for (int index = 0; index < 2; index++) {
		MADReportExportSource *source = sources[index];
		MAD_PASS(source.numberOfRows == aRows, "the source sees A's rows");
		MAD_PASS_EQUAL(source.columnKeys, aKeys, "the source sees A's columns");
		NSDictionary *firstRow = source.rowEnumerator.nextObject;
		MAD_PASS(firstRow != nil, "the source reads A's first row");
		for (NSString *key in aKeys) {
			MAD_PASS(firstRow[key] != nil, "the row still has %s", [key UTF8String]);
		}
	}
}

static void testRenderOperationPinsOneGeneration(void) {
	MADHeadlessDocument *document = MADExporterNewPublicationDocument();
	MAD_NEED(document != nil, "the London fixture could not be copied and opened");
	if (document == nil) return;

	NSError *error = nil;
	MAD_PASS(MADExporterRefreshDocument(document, &error), "A publishes: %s", [[error description] UTF8String]);
	MAD_PASS(document.currentResult.numberOfRows == (NSUInteger)76, "A has the fixture's rows");

	// Render A: the formatter pins the render data source to A.
	[MADReportPageBuilder prepareDocumentForRender: document];
	MAD_PASS(document.reportFormatter.numberOfPages > 0, "A produced pages");
	NSDictionary *firstA = [document dataForRowReportFirst];
	MAD_PASS(firstA != nil, "A's first detail row is readable");

	// Publish a visibly different B: zero rows, same projection.
	RptqQueryPredicate *predicate = MADExporterAddImpossiblePredicate(document);
	MAD_PASS(predicate != nil, "B constrains an integer field");
	MAD_PASS(MADExporterRefreshDocument(document, &error), "B publishes: %s", [[error description] UTF8String]);
	MAD_PASS(document.numberOfResults == (NSUInteger)0, "the data half sees B's zero rows");
	MAD_PASS(document.currentResult.numberOfRows == (NSUInteger)0, "B's generation is published");

	// The in-flight render operation is still pinned to A.
	NSDictionary *stillFirstA = [document dataForRowReportFirst];
	MAD_PASS(stillFirstA != nil, "the pinned render still reads A's first row");
	MAD_PASS_EQUAL(stillFirstA, firstA, "the pinned render reads the same A row");

	// A new render pins B and re-paginates.
	[MADReportPageBuilder prepareDocumentForRender: document];
	MAD_PASS(document.currentResult.numberOfRows == (NSUInteger)0, "B is still the current generation");
	MAD_PASS([document dataForRowReportFirst] == nil, "B has no detail row to read");

	MADExporterRemovePredicate(document, predicate);
}

static void testRootRenderPreparationPinsOneGenerationAcrossAPublish(void) {
	MADFailingPublicationDocument *document = MADExporterNewPublicationDocument();
	MAD_NEED(document != nil, "the London fixture could not be copied and opened");
	if (document == nil) return;

	NSError *error = nil;
	MAD_PASS(MADExporterRefreshDocument(document, &error), "A publishes before the prepared render");
	MAD_PASS(document.currentResult.numberOfRows == (NSUInteger)76, "A has the fixture's rows");
	[MADReportPageBuilder prepareDocumentForRender: document];
	NSDictionary *firstA = [document dataForRowReportFirst];
	MAD_PASS(firstA != nil, "A's first detail row is readable");

	document.publishOnNextFormat = YES;
	[MADReportPageBuilder prepareDocumentForRender: document];

	MAD_PASS(document.currentResult.numberOfRows == (NSUInteger)0, "B is published");
	MAD_PASS(document.reportFormatter.numberOfPages > 0, "the prepared pass kept A's pages");
	MAD_PASS_EQUAL([document dataForRowReportFirst], firstA, "the prepared pass reads A's rows, not B's");

	[MADReportPageBuilder prepareDocumentForRender: document];
	MAD_PASS([document dataForRowReportFirst] == nil, "the next render pins B");
}

static void testFailedFirstRefreshThenRetryPublishes(void) {
	MADFailingPublicationDocument *document = MADExporterNewPublicationDocument();
	MAD_PASS(document != nil, "the London fixture could not be copied and opened");
	if (document == nil) return;

	document.failPublication = YES;
	NSError *error = nil;
	MAD_PASS(!MADExporterRefreshDocument(document, &error), "the first refresh fails at publication");
	MAD_PASS(error != nil, "the failed first refresh reports an error");
	MAD_PASS(document.currentResult == nil, "there is no result before the first success");
	MAD_PASS(document.numberOfResults == (NSUInteger)0, "the row table is empty");

	document.failPublication = NO;
	error = nil;
	MAD_PASS(MADExporterRefreshDocument(document, &error), "the retry publishes: %s", [[error description] UTF8String]);
	MAD_PASS(document.currentResult != nil, "the retry published a result");
	MAD_PASS(document.currentResult.numberOfRows == (NSUInteger)76, "the retry has the fixture's rows");
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath: document.currentResult.rowDatabaseURL.path],
			 "the retry wrote the row table");
}

#pragma mark - Composition

// The first composition join, through the engine's own SQLite.  Two small
// portable documents (invoices, payments) are refreshed through the ordinary
// chain, their committed .maddb files are attached read-only, and the root
// join is materialized into a fresh result read back through MADDataResult.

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

static RptqQuery *MADCompositionQueryNamed(RptqDocument *model, NSString *name) {
	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		for (RptqQuery *query in database.hasQueries) {
			if ([query.name isEqualToString: name]) return query;
		}
	}
	return nil;
}

/// Write a schema and rows into a SQLite file using the engine's driver.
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

/// A document whose imported schema has one table; add a one-table query whose
/// active fields are `activeFields` (the join key is one of them; other columns
/// stay out of the projection).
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

/// Build a refreshed document whose query projects `activeFields` of `tableName`.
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
	if (!MADExporterRefreshDocument(document, &error)) { if (outError) *outError = error.description; return nil; }
	return document;
}

static MADHeadlessDocument *MADCompositionDocument(NSString *name,
												   NSURL *sourceURL,
												   NSString *tableName,
												   NSArray<NSString *> *activeFields,
												   NSString **outError) {
	return MADCompositionDocumentOfClass([MADHeadlessDocument class], name, sourceURL, tableName, activeFields, outError);
}

/// The full logical key a published result uses for a source field.
static NSString *MADCompositionLogicalKey(MADDataResult *result, NSString *fieldName) {
	for (NSString *key in result.columnKeys) {
		if ([key rangeOfString: fieldName].location != NSNotFound) {
			return key;
		}
	}
	return nil;
}

/// Open a composition connection that can attach read-only URI databases.
static RptqQueryField *MADRenderTestFieldNamed(RptqQuery *query, NSString *schemaName) {
	for (RptqQueryTable *table in query.hasQueryTables) {
		for (RptqQueryField *field in table.hasQueryFields) {
			if ([field.databaseSchemaField.name isEqualToString:schemaName]) return field;
		}
	}
	return nil;
}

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
	if (!MADExporterRefreshDocument(document, &error)) {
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


// Two documents: three invoices (one with an unused `note` column) and two
// payments for invoice 1.  Both projects join the key and its amount; the other
// columns stay out of the projection.

// Refresh payments to zero rows; the LEFT JOIN keeps all three invoices with
// NULL payment fields.

// The attachment surface: read-only enforcement, a missing file, and the limit.
static void testCompositionAttachGuards(void) {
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
	MAD_NEED(invoices != nil, @"the invoices document opened");
	if (invoices == nil) return;

	NSURL *composerURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"composer.sqlite"]];
	MADDatabaseSqlite3 *composer = MADCompositionConnection(composerURL);
	NSError *error = nil;
	MAD_PASS([composer attachReadOnlyDatabaseAtURL: invoices.currentResult.rowDatabaseURL asName: @"inv" error: &error],
			 "the read-only attach succeeds");

	// Read-only enforcement: writing into the attached database is refused.
	NSString *writeSQL = [NSString stringWithFormat: @"INSERT INTO inv.%@ DEFAULT VALUES", invoices.currentResult.dataTable.tableName];
	BOOL wrote = [composer executeSQL: writeSQL fieldKeys: @[] onConnection: nil intoResultTable: nil
					  transactionSet: NO returnsResults: NO binaryBindings: nil withError: &error];
	MAD_PASS(!wrote, "a write into the read-only attachment is refused");

	// A missing input file fails the attach and leaves the inputs usable.
	error = nil;
	NSURL *missing = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"nope.maddb"]];
	MAD_PASS(![composer attachReadOnlyDatabaseAtURL: missing asName: @"bad" error: &error],
			 "a missing input file fails to attach");
	MAD_PASS(error != nil, "the missing input reports an error");
	MAD_PASS(invoices.currentResult.numberOfRows == (NSUInteger)3, "the invoices input is still usable");
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath: invoices.currentResult.rowDatabaseURL.path],
			 "the invoices row file is still present");

	// The attachment limit: ten attachments fit, the eleventh is refused.
	for (NSUInteger i = 2; i <= 11; i++) {
		NSString *name = [NSString stringWithFormat: @"db%lu", (unsigned long)i];
		BOOL ok = [composer attachReadOnlyDatabaseAtURL: invoices.currentResult.rowDatabaseURL asName: name error: &error];
		if (i <= 10) {
			MAD_PASS(ok, "attachment %lu is accepted", (unsigned long)i);
		} else {
			MAD_PASS(!ok, "the eleventh attachment is refused");
			MAD_PASS(error != nil, "the attachment limit reports an error");
		}
	}
}

// The root ORDER BY over a text key must use the LSASC collation the MAD
// connection registers -- a raw sqlite3 handle would reject it.

// The attach helper must percent-encode a URI-reserved or Unicode path and quote
// an alias that needs it, so read-only cannot silently become writable.
static void testCompositionAttachUnicodeReservedPathAndAlias(void) {
	// A unique root so the run never collides with a previous run's files; the tail
	// still carries Unicode and URI-reserved characters in the path.
	NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	// '?' is a DOS wildcard and cannot name a Windows file or directory; '#' and '%'
	// are legal on every platform and still exercise the URI-reserved encoding.
	NSString *directory = [root stringByAppendingPathComponent: @"Café #% ü"];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *db = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"data #%.sqlite"]];
	MAD_PASS(MADCompositionCreateSource(db, @[
		@"CREATE TABLE t (id INTEGER, v TEXT);",
		@"INSERT INTO t VALUES (1, 'one');"]), "the unicode-path source is written");

	NSURL *composerURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"composer.sqlite"]];
	MADDatabaseSqlite3 *composer = MADCompositionConnection(composerURL);
	NSError *error = nil;
	// A space-containing alias, and a path with Unicode and URI-reserved characters.
	MAD_PASS([composer attachReadOnlyDatabaseAtURL: db asName: @"my attached db" error: &error],
			 "the unicode path attaches: %s", [[error description] UTF8String]);
	BOOL wrote = [composer executeSQL: @"INSERT INTO \"my attached db\".t DEFAULT VALUES"
							fieldKeys: @[] onConnection: nil intoResultTable: nil
					   transactionSet: NO returnsResults: NO binaryBindings: nil withError: &error];
	MAD_PASS(!wrote, "the attached file is read-only through its encoded path and quoted alias");
}

// The attachment limit, reported against the engine-linked SQLite rather than the
// host build.
static void testCompositionAttachmentLimitAndSQLiteVersion(void) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *db = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"invoices.sqlite"]];
	MAD_PASS(MADCompositionCreateSource(db, @[
		@"CREATE TABLE invoices (invoice_id INTEGER, amount REAL);",
		@"INSERT INTO invoices VALUES (1, 100.0);"]), "the invoices source is written");

	NSString *errorDescription = nil;
	MADHeadlessDocument *invoices = MADCompositionDocument(@"invoices.mad", db, @"invoices", @[@"invoice_id"], &errorDescription);
	MAD_NEED(invoices != nil, @"the invoices document opened");
	if (invoices == nil) return;

	NSURL *composerURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"composer.sqlite"]];
	MADDatabaseSqlite3 *composer = MADCompositionConnection(composerURL);
	sqlite3 *handle = (sqlite3 *)composer.databaseHandle;
	int effectiveLimit = sqlite3_limit(handle, SQLITE_LIMIT_ATTACHED, -1);
	const char *version = sqlite3_libversion();
	printf("composition connection: SQLite %s, effective SQLITE_MAX_ATTACHED %d\n", version, effectiveLimit);
	MAD_PASS(effectiveLimit > 0, "the connection reports its attach limit");

	NSError *error = nil;
	for (int i = 0; i < effectiveLimit; i++) {
		NSString *name = [NSString stringWithFormat: @"db%d", i];
		MAD_PASS([composer attachReadOnlyDatabaseAtURL: invoices.currentResult.rowDatabaseURL asName: name error: &error],
				 "attachment %d within the limit: %s", i, [[error description] UTF8String]);
	}
	error = nil;
	MAD_PASS(![composer attachReadOnlyDatabaseAtURL: invoices.currentResult.rowDatabaseURL asName: @"overflow" error: &error],
			 "one past the limit is refused");
	MAD_PASS(error != nil, "the attachment limit reports an error");
}

// The root's join key lives only on the payments side and is not otherwise
// projected; the composer must still project it as a required field.

#pragma mark - Grouped rendering

static RptqQueryField *MADGroupedFieldNamed(RptqQuery *query, NSString *schemaName) {
	for (RptqQueryTable *table in query.hasQueryTables) {
		for (RptqQueryField *field in table.hasQueryFields) {
			if ([field.databaseSchemaField.name isEqualToString:schemaName]) return field;
		}
	}
	return nil;
}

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

static void MADGroupedAddElement(RptqStoreContext *context, RptqDocumentSection *section,
								 RptqDocumentElement *element, CGFloat x, CGFloat y) {
	[element setSizeWidth:140.0f height:18.0f];
	[section addDocumentObject:element withDropPoint:CGPointMake(x, y) managedObjectContext:context];
	[element setOriginPoint:CGPointMake(x, y)];
	element.inSectionRow = section.hasRows.firstObject;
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

// A real RptqDocumentElementGroupKey in nested group headers, NULL group keys and
// group boundaries, a repeated inner key across an outer boundary, group/report
// totals and detail retention, rendered through the headless engine.
static void testGroupedRenderingGroupKeyNestedNullsAndTotals(void) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *sourceURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"sales.sqlite"]];
	MAD_PASS(MADCompositionCreateSource(sourceURL, @[
		@"CREATE TABLE sales (id INTEGER, region TEXT, territory TEXT, amount NUMERIC(12,2));",
		@"INSERT INTO sales VALUES (1,'North','East',40.00);",
		@"INSERT INTO sales VALUES (2,'North','West',2.50);",
		@"INSERT INTO sales VALUES (3,'South','West',1234.50);",
		@"INSERT INTO sales VALUES (4,'South','West',0.00);",
		@"INSERT INTO sales VALUES (5,NULL,NULL,5.00);"]),
		"the grouped source is written");
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionDocument(@"Grouped.mad", sourceURL, @"sales",
														   @[@"region", @"territory", @"amount"],
														   &errorDescription);
	MAD_NEED(document != nil, @"the grouped document opened");
	if (document == nil) return;

	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *region = query ? MADGroupedFieldNamed(query, @"region") : nil;
	RptqQueryField *territory = query ? MADGroupedFieldNamed(query, @"territory") : nil;
	RptqQueryField *amount = query ? MADGroupedFieldNamed(query, @"amount") : nil;
	MAD_NEED(region != nil && territory != nil && amount != nil, @"the grouped query fields are present");
	if (region == nil || territory == nil || amount == nil) return;

	RptqQueryGroup *outer = MADGroupedAddGroup(context, query, region);
	RptqQueryGroup *inner = MADGroupedAddGroup(context, query, territory);
	RptqDocumentSection *outerHeader = MADGroupedAddBand(context, outer, MADDocumentSectionTypeGroupHeader);
	RptqDocumentSection *outerFooter = MADGroupedAddBand(context, outer, MADDocumentSectionTypeGroupFooter);
	RptqDocumentSection *innerHeader = MADGroupedAddBand(context, inner, MADDocumentSectionTypeGroupHeader);
	RptqDocumentSection *innerFooter = MADGroupedAddBand(context, inner, MADDocumentSectionTypeGroupFooter);

	RptqDocumentElementGroupKey *outerKey =
		(RptqDocumentElementGroupKey *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementGroupKey class]) identifier:0];
	outerKey.type = MADPrintPageElementTypeGroupKey;
	outerKey.groupNumber = 0;
	MADGroupedAddElement(context, outerHeader, outerKey, 8, 2);
	RptqDocumentElementGroupKey *innerKey =
		(RptqDocumentElementGroupKey *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementGroupKey class]) identifier:0];
	innerKey.type = MADPrintPageElementTypeGroupKey;
	innerKey.groupNumber = 1;
	MADGroupedAddElement(context, innerHeader, innerKey, 24, 2);
	MADGroupedAddElement(context, innerFooter,
		MADGroupedAggregate(context, amount, MTAggregateFunctionTypeSum, MTAggregateGroupByTypeSection, 1), 24, 2);
	MADGroupedAddElement(context, outerFooter,
		MADGroupedAggregate(context, amount, MTAggregateFunctionTypeSum, MTAggregateGroupByTypeSection, 0), 8, 2);
	MADGroupedAddElement(context, model.hasReportFooterSection,
		MADGroupedAggregate(context, amount, MTAggregateFunctionTypeSum, MTAggregateGroupByTypeReport, 0), 8, 2);
	RptqDocumentElementLabelDataField *detailField =
		(RptqDocumentElementLabelDataField *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementLabelDataField class]) identifier:0];
	detailField.type = MADPrintPageElementTypeLabelDynamic;
	detailField.referencesQueryField = amount;
	MADGroupedAddElement(context, model.hasDetailSection, detailField, 8, 2);

	NSError *error = nil;
	MAD_PASS([context save:&error], "the grouped layout saved: %s", [[error description] UTF8String]);
	[document invalidateQueryAndModelCaches];
	MAD_PASS(MADExporterRefreshDocument(document, &error), "the grouped document refreshed: %s", [[error description] UTF8String]);
	MAD_PASS(document.currentResult.numberOfRows == (NSUInteger)5, "all five rows are retained");

	NSURL *url = MADExporterOutputURL(@"grouped.report.json");
	MADReportExporterJSONReport *exporter = [[MADReportExporterJSONReport alloc] init];
	error = nil;
	MAD_PASS([exporter exportDocument: document toURL: url options: MADReportExportOptionsNone error: &error],
			 "the grouped json-report exports: %s", [[error description] UTF8String]);
	NSData *data = [NSData dataWithContentsOfURL: url];
	NSDictionary *root = data != nil ? [NSJSONSerialization JSONObjectWithData: data options: 0 error: NULL] : nil;
	MAD_NEED([root isKindOfClass: [NSDictionary class]], @"the grouped report is JSON");
	if (![root isKindOfClass: [NSDictionary class]]) return;

	NSMutableArray<NSString *> *outerKeys = [NSMutableArray array];
	NSMutableArray<NSString *> *innerKeys = [NSMutableArray array];
	NSMutableArray<NSString *> *aggregates = [NSMutableArray array];
	NSMutableArray<NSString *> *details = [NSMutableArray array];
	BOOL nullPrinted = NO;
	for (NSDictionary *page in root[@"report"][@"pages"]) {
		for (NSDictionary *section in page[@"sections"]) {
			NSString *type = section[@"type"];
			NSNumber *level = section[@"groupLevel"];
			for (NSDictionary *row in section[@"rows"]) {
				for (NSDictionary *line in row[@"lines"]) {
					NSString *kind = line[@"kind"];
					id text = line[@"text"];
					if (text == [NSNull null]) text = nil;
					if ([text isKindOfClass: [NSString class]] &&
						[text rangeOfString: @"<null>"].location != NSNotFound) nullPrinted = YES;
					if ([kind isEqualToString: @"GroupKey"] && [type isEqualToString: @"GroupHeader"]) {
						NSString *value = [text isKindOfClass: [NSString class]] ? text : @"";
						if ([level integerValue] == 0) [outerKeys addObject: value];
						else if ([level integerValue] == 1) [innerKeys addObject: value];
					} else if ([kind isEqualToString: @"Aggregate"]) {
						if ([text isKindOfClass: [NSString class]]) [aggregates addObject: text];
					} else if ([kind isEqualToString: @"LabelDynamic"] && [type isEqualToString: @"Body"]) {
						if ([text isKindOfClass: [NSString class]]) [details addObject: text];
					}
				}
			}
		}
	}
	MAD_PASS(!nullPrinted, "a NULL group key never renders as <null>");
	MAD_PASS_EQUAL(outerKeys, (@[ @"", @"North", @"South" ]), "the outer group-key level renders NULL, North and South");
	MAD_PASS_EQUAL(innerKeys, (@[ @"", @"East", @"West", @"West" ]),
				   "the inner group-key level reopens West across the outer boundary");
	MAD_PASS_EQUAL(details, (@[ @"5.00", @"40.00", @"2.50", @"1234.50", @"0.00" ]),
				   "the detail rows are retained in grouped order");

	NSArray<NSNumber *> *expectedTotals = @[ @5.0, @5.0, @40.0, @2.5, @42.5, @1234.5, @1234.5, @1282.0 ];
	MAD_PASS(aggregates.count == expectedTotals.count, "all nested group and report totals are present (%lu)",
			 (unsigned long)aggregates.count);
	if (aggregates.count == expectedTotals.count) {
		for (NSUInteger index = 0; index < aggregates.count; index++) {
			MAD_PASS(fabs(aggregates[index].doubleValue - expectedTotals[index].doubleValue) < 0.0001,
					 "aggregate %lu is %s", (unsigned long)index, aggregates[index].UTF8String);
		}
	}
}

// A zero-row refresh over a typed column must still expose the column's declared
// type, not the String fallback for an untyped empty expression.
static void testCompositionEmptyExpressionKeepsKnownType(void) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *db = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"invoices.sqlite"]];
	MAD_PASS(MADCompositionCreateSource(db, @[
		@"CREATE TABLE invoices (invoice_id INTEGER, amount REAL);",
		@"INSERT INTO invoices VALUES (1, 100.0);"]), "the invoices source is written");

	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionDocument(@"invoices.mad", db, @"invoices",
														   @[@"invoice_id", @"amount"], &errorDescription);
	MAD_NEED(document != nil, @"the document opened and refreshed");
	if (document == nil) return;
	MAD_PASS(document.currentResult.numberOfRows == (NSUInteger)1, "the document has one row");

	// Force a zero-row refresh.
	RptqQueryPredicate *predicate = MADExporterAddImpossiblePredicate(document);
	MAD_PASS(predicate != nil, "the query has an integer key to constrain");
	NSError *error = nil;
	MAD_PASS(MADExporterRefreshDocument(document, &error), "the document refreshes to zero rows: %s", [[error description] UTF8String]);

	MADDataResult *empty = document.currentResult;
	MAD_PASS(empty.numberOfRows == (NSUInteger)0, "the result is empty");
	NSString *invoiceKey = MADCompositionLogicalKey(empty, @"invoice_id");
	NSString *amountKey = MADCompositionLogicalKey(empty, @"amount");
	MAD_PASS(invoiceKey != nil, "the empty result keeps the invoice_id column");
	MAD_PASS(amountKey != nil, "the empty result keeps the amount column");
	MADDataType invoiceType = empty.columns[invoiceKey].type;
	MADDataType amountType = empty.columns[amountKey].type;
	MAD_PASS(invoiceType == MADDataTypeInteger, "the empty integer column keeps its declared type");
	MAD_PASS(amountType == MADDataTypeDouble, "the empty real column keeps its declared type");
}

static RptqObject *MADCompositionGraphInsert(RptqStoreContext *context, NSString *entity, int64_t identifier) {
	return [context insertObjectForEntity: entity identifier: identifier];
}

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

static double MADCompositionCell(MADDataTableFast *table, NSUInteger row, NSString *key) {
	NSDictionary *dict = [table dataForRow: row column: key error: NULL];
	id value = dict[key];
	if (value == nil || value == [NSNull null]) return NAN;
	return [value doubleValue];
}

/// Builds an N-node composed document from leaf and composer descriptions, through
/// the production store and archive writers, reopened as a headless document.
/// A leaf is @{@"name", @"file", @"rows"}; a composer is @{@"name", @"children",
/// @"links", @"outputs"} with the same shapes as the Apple suite's helper.
static MADHeadlessDocument *MADCompositionGraphDocumentOfClass(NSString *directory,
															 NSArray *leaves,
															 NSArray *composers,
															 NSString *rootName,
															 Class documentClass,
															 NSString **outError) {
	for (NSDictionary *leaf in leaves) {
		NSString *name = leaf[@"name"];
		NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: leaf[@"file"]]];
		NSMutableArray *statements = [NSMutableArray arrayWithObject:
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

	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext: context];
	int64_t counter = 1000;

	NSMutableDictionary *queryByName = [NSMutableDictionary dictionary];
	NSMutableDictionary *columnsByName = [NSMutableDictionary dictionary];
	NSMutableDictionary *schemaFieldsByName = [NSMutableDictionary dictionary];
	NSMutableDictionary *schemaTablesByName = [NSMutableDictionary dictionary];
	NSMutableArray *databases = [NSMutableArray array];

	for (NSDictionary *leaf in leaves) {
		NSString *name = leaf[@"name"];
		NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: leaf[@"file"]]];

		RptqObject *database = MADCompositionGraphInsert(context, @"RptqDatabase", counter++);
		[database setValue: @"Sqlite 3" forKey: @"databaseDriverType"];
		RptqObject *credential = MADCompositionGraphInsert(context, @"RptqDatabaseCredentals", counter++);
		[credential setValue: url.lastPathComponent forKey: @"dbname"];
		[credential setValue: url.path forKey: @"host"];
		[database setValue: credential forKey: @"ownedByUser"];

		RptqObject *table = MADCompositionGraphInsert(context, @"RptqDatabaseSchemaTable", counter++);
		[table setValue: name forKey: @"name"];
		RptqObject *idField = MADCompositionGraphInsert(context, @"RptqDatabaseSchemaField", counter++);
		[idField setValue: @"id" forKey: @"name"];
		[idField setValue: @(MADDataTypeInteger) forKey: @"dataType"];
		RptqObject *valueField = MADCompositionGraphInsert(context, @"RptqDatabaseSchemaField", counter++);
		[valueField setValue: @"value" forKey: @"name"];
		[valueField setValue: @(MADDataTypeDouble) forKey: @"dataType"];
		[database setValue: @[ table ] forKey: @"hasTables"];
		[table setValue: @[ idField, valueField ] forKey: @"hasFields"];

		RptqObject *query = MADCompositionGraphInsert(context, @"RptqQuery", counter++);
		[query setValue: name forKey: @"name"];
		[database setValue: @[ query ] forKey: @"hasQueries"];
		RptqObject *queryTable = MADCompositionGraphInsert(context, @"RptqQueryTable", counter++);
		[queryTable setValue: table forKey: @"databaseSchemaTable"];
		[queryTable setValue: query forKey: @"inQuery"];

		NSMutableArray *fields = [NSMutableArray array];
		NSArray *schemaFields = @[ idField, valueField ];
		for (RptqObject *schemaField in schemaFields) {
			RptqObject *field = MADCompositionGraphInsert(context, @"RptqQueryField", counter++);
			[field setValue: schemaField forKey: @"databaseSchemaField"];
			[field setValue: queryTable forKey: @"inQueryTable"];
			[fields addObject: field];
			RptqObject *label = MADCompositionGraphInsert(context, @"RptqDocumentElementLabelDataField", counter++);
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
		NSArray *children = composer[@"children"];
		RptqObject *rootQuery = MADCompositionGraphInsert(context, @"RptqQuery", counter++);
		[rootQuery setValue: name forKey: @"name"];
		[rootQuery setValue: databases.firstObject forKey: @"inDatabase"];

		NSMutableDictionary *fieldsByChild = [NSMutableDictionary dictionary];
		NSMutableArray *rootTables = [NSMutableArray array];
		for (NSString *childName in children) {
			RptqObject *childQuery = queryByName[childName];
			RptqObject *rootTable = MADCompositionGraphInsert(context, @"RptqQueryTable", counter++);
			[rootTable setValue: rootQuery forKey: @"inQuery"];
			[rootTable setValue: childQuery forKey: @"upstreamQuery"];

			NSDictionary *childSchema = schemaFieldsByName[childName];
			NSMutableDictionary *fieldsByCol = [NSMutableDictionary dictionary];
			NSMutableArray *fields = [NSMutableArray array];
			for (NSString *col in columnsByName[childName]) {
				RptqObject *field = MADCompositionGraphInsert(context, @"RptqQueryField", counter++);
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
			RptqObject *remoteTable = MADCompositionGraphInsert(context, @"RptqQueryTable", counter++);
			[remoteTable setValue: rootQuery forKey: @"inQuery"];
			[remoteTable setValue: schemaTablesByName[remoteName] forKey: @"databaseSchemaTable"];
			RptqObject *remoteField = MADCompositionGraphInsert(context, @"RptqQueryField", counter++);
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
			RptqObject *ql = MADCompositionGraphInsert(context, @"RptqQueryLinks", counter++);
			[ql setValue: @(MADLinkTypeLeftOuterJoin) forKey: @"type"];
			[ql setValue: leftField forKey: @"hasLeftField"];
			[ql setValue: rightField forKey: @"hasRightField"];
			[ql setValue: rootQuery forKey: @"inQuery"];
			[links addObject: ql];
		}
		[rootQuery setValue: links forKey: @"hasQueryLinks"];

		NSMutableArray *outputColumns = [NSMutableArray array];
		NSMutableDictionary *outputSchema = [NSMutableDictionary dictionary];
		NSArray *outputs = composer[@"outputs"];
		for (NSUInteger idx = 0; idx < outputs.count; idx++) {
			NSArray *output = outputs[idx];
			NSString *child = output[0], *col = output[1], *outputKey = output[2];
			RptqObject *field = fieldsByChild[child][col];
			[field setValue: outputKey forKey: @"outputKey"];
			[field setValue: @(idx) forKey: @"outputIndex"];
			[outputColumns addObject: outputKey];
			outputSchema[outputKey] = schemaFieldsByName[child][col];
		}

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
														NSArray *leaves,
														NSArray *composers,
														NSString *rootName,
														NSString **outError) {
	return MADCompositionGraphDocumentOfClass(directory, leaves, composers, rootName, [MADHeadlessDocument class], outError);
}

/// The connection-string → credential map the composed refresh is keyed by, built the
/// way the CLI does: one entry per source database, from its persisted credential row.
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

/// The same credentials keyed by leaf query id — the map `mad serve` now supplies, and
/// the one that can distinguish two sources on an identical connection string.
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

// The query-id map is what lets two sources on one connection string carry different
// credentials; the connection-string map remains the next fallback, then the single
// credential.  This pins the precedence without a live server.
static void testComposedCredentialMapPrefersQueryIdentifier(void) {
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

	MAD_PASS([[refresh credentialForQueryIdentifier: 10 connectionString: connectionString fallbackCredential: fallback].username isEqualToString: @"first"],
			 "two query ids sharing one connection string keep different credentials (first)");
	MAD_PASS([[refresh credentialForQueryIdentifier: 11 connectionString: connectionString fallbackCredential: fallback].username isEqualToString: @"second"],
			 "two query ids sharing one connection string keep different credentials (second)");
	MAD_PASS([[refresh credentialForQueryIdentifier: 12 connectionString: connectionString fallbackCredential: fallback].username isEqualToString: @"shared"],
			 "a query not in the id map falls back to the connection-string entry");
	MAD_PASS([[refresh credentialForQueryIdentifier: 12 connectionString: @"(MySQL)[host:3306]other" fallbackCredential: fallback].username isEqualToString: @"fallback"],
			 "a query with no map entry falls back to the single credential");
}

// The composed refresh takes one credential per source, keyed by that source's query
// id (the map `mad serve` supplies), and a source that fails names itself — name,
// query id and connection string — which is what the serve error and the WPF prompt
// rely on.  The sources are SQLite, so no live server is needed to pin the contract.
static void testComposedRefreshUsesPerSourceCredentialsAndNamesTheFailingSource(void) {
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
	MAD_NEED(document != nil, "the two-source composition opened");
	if (document == nil) return;

	// The older connection-string map still refreshes, for callers that have not moved.
	NSDictionary<NSString *, MADCredential *> *legacy = MADCompositionCredentialsMap(document);
	MAD_PASS(legacy.count == 2, "each source has its own connection-string credential");
	MAD_PASS(MADCompositionRunRefreshWithCredentials(document, legacy).errors.count == 0,
			 "the connection-string credential map still refreshes the composition");

	NSDictionary<NSNumber *, MADCredential *> *credentials = MADCompositionCredentialsByQueryIdentifier(document);
	MAD_PASS(credentials.count == 2, "each source has its own query-id credential");

	MADOperationRefreshComposed *refresh = MADCompositionRunRefreshWithQueryCredentials(document, credentials);
	MAD_PASS(refresh.errors.count == 0, "the per-source credentials refresh the composition");
	MAD_PASS(document.currentResult.numberOfRows == 1, "the join produced its row");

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
	MAD_PASS(bIdentifier != 0, "the b source has a query id");

	// Point one source at an impossible path: the next refresh must fail on it and name
	// it.  A path that does not resolve to a readable sibling keeps the test independent
	// of whether the first refresh still holds the source file open.
	MAD_PASS(bCredentialRow != nil, "the b source has a credential row");
	bCredentialRow.host = @"/no-such-directory/ghost.sqlite";
	bCredentialRow.dbname = @"ghost.sqlite";
	[document.storeContext saveComposed: NULL];
	MADOperationRefreshComposed *failed = MADCompositionRunRefreshWithQueryCredentials(document, credentials);
	MAD_PASS(failed.errors.count == 1, "the broken source fails the refresh");
	NSError *sourceError = failed.errors.firstObject;
	MAD_PASS([sourceError.userInfo[MADOperationRefreshSourceNameKey] isEqualToString: @"b"],
			 "the error names the failing source");
	NSNumber *queryIdentifier = sourceError.userInfo[MADOperationRefreshSourceQueryIdentifierKey];
	MAD_PASS(queryIdentifier != nil && [queryIdentifier longLongValue] == bIdentifier,
			 "the error carries the failing source's query id");
	NSString *connectionString = sourceError.userInfo[MADOperationRefreshSourceConnectionStringKey];
	MAD_PASS([connectionString containsString: @"ghost.sqlite"],
			 "the error carries the failing source's connection string");
}

// The composed refresh closes each leaf's SQLite handle after its query, so the source
// file is not left locked.  The file can be deleted, recreated, and picked up again by
// the next refresh — the behavior the impossible-path test used to work around.
static void testComposedRefreshClosesAndReopensSqliteSources(void) {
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
	MAD_NEED(document != nil, "the composition opened");
	if (document == nil) return;

	MAD_PASS(MADCompositionRunRefresh(document).errors.count == 0, "the first refresh closes its sources");
	MAD_PASS(document.currentResult.numberOfRows == 1, "the first refresh joined its row");

	NSString *bPath = [directory stringByAppendingPathComponent: @"b.sqlite"];
	int removeResult = MADCompositionDeleteFile(bPath);
	MAD_PASS(removeResult == 0,
			 "the refreshed source file is closed and can be removed (result %d)", removeResult);
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath: bPath],
			 "the source file is gone after the remove");

	NSURL *bURL = [NSURL fileURLWithPath: bPath];

	MAD_PASS(MADCompositionCreateSource(bURL, @[ @"CREATE TABLE b (id INTEGER, value REAL);",
												 @"INSERT INTO b VALUES (1, 20);"]),
			 "the source can be recreated after the close");
	MADOperationRefreshComposed *again = MADCompositionRunRefresh(document);
	MAD_PASS(again.errors.count == 0, "the recreated source refreshes through a new connection");
	MAD_PASS(document.currentResult.numberOfRows == 1, "the second refresh joined its row");
}

static void testComposedThreeLeafRootJoinsAllThree(void) {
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
	MAD_NEED(document != nil, "the composed document opened");
	if (document == nil) return;

	MADOperationRefreshComposed *refresh = MADCompositionRunRefresh(document);
	MAD_PASS(refresh.errors.count == 0, "the three-leaf refresh succeeds");
	MAD_PASS([document.currentResult.columnKeys isEqualToArray: (@[ @"a_id", @"a_value", @"b_value", @"c_value" ])], "the root projects in output order");
	MAD_PASS(document.currentResult.numberOfRows == 2, "the chain join keeps both left rows");

	MADDataTableFast *table = document.dataTable;
	MAD_PASS(MADCompositionCell(table, 1, @"a_id") == 1.0, "row 1 joins a/b/c");
	MAD_PASS(MADCompositionCell(table, 1, @"c_value") == 1000.0, "row 1 c value");
	MAD_PASS(MADCompositionCell(table, 2, @"a_id") == 2.0, "row 2 a id");
	MAD_PASS(MADCompositionCell(table, 2, @"b_value") == 200.0, "row 2 b value");
	MAD_PASS(isnan(MADCompositionCell(table, 2, @"c_value")), "row 2 has no c match");
}

static void testComposedNestedComposerRunsChildrenBeforeParents(void) {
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
	MAD_NEED(document != nil, "the nested document opened");
	if (document == nil) return;

	MADOperationRefreshComposed *refresh = MADCompositionRunRefresh(document);
	MAD_PASS(refresh.errors.count == 0, "the nested refresh succeeds");

	NSArray *order = refresh.executedNodeNames;
	MAD_PASS(order.count == 7, "all seven nodes execute");
	MAD_PASS([order.lastObject isEqualToString: @"C2"], "the root runs last");
	NSUInteger c1 = [order indexOfObject: @"C1"];
	MAD_PASS([order indexOfObject: @"A"] < c1, "A before C1");
	MAD_PASS([order indexOfObject: @"B"] < c1, "B before C1");
	MAD_PASS([order indexOfObject: @"R1"] < c1, "R1 before C1");
	MAD_PASS(c1 < [order indexOfObject: @"C2"], "C1 before C2");
	MAD_PASS([order indexOfObject: @"D"] < [order indexOfObject: @"C2"], "D before C2");
	MAD_PASS([order indexOfObject: @"R2"] < [order indexOfObject: @"C2"], "R2 before C2");
}

static void testComposedSharedChildRunsOnce(void) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSArray *leaves = @[
		@{ @"name": @"A", @"file": @"a.sqlite", @"rows": @[ @[@1, @10] ] },
		@{ @"name": @"B", @"file": @"b.sqlite", @"rows": @[ @[@1, @20] ] },
	];
	NSArray *composers = @[
		@{ @"name": @"C1", @"children": @[ @"A", @"B" ],
		   @"links": @[], @"outputs": @[ @[ @"A", @"id", @"a_id" ] ] },
		@{ @"name": @"C2", @"children": @[ @"C1", @"A" ],
		   @"links": @[], @"outputs": @[ @[ @"C1", @"a_id", @"c1_id" ], @[ @"A", @"value", @"a_value" ] ] },
	];

	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionGraphDocument(directory, leaves, composers, @"C2", &errorDescription);
	MAD_NEED(document != nil, "the diamond document opened");
	if (document == nil) return;

	MADOperationRefreshComposed *refresh = MADCompositionRunRefresh(document);
	MAD_PASS(refresh.errors.count == 0, "the diamond refresh succeeds");

	NSUInteger aCount = 0;
	for (NSString *name in refresh.executedNodeNames) {
		if ([name isEqualToString: @"A"]) aCount++;
	}
	MAD_PASS(aCount == 1, "the shared child runs once");
	MAD_PASS([refresh.executedNodeNames.lastObject isEqualToString: @"C2"], "the root runs last");
}

static void testComposedRefreshUsesMaterializedChildrenAfterSourcesAreGone(void) {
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
	MAD_NEED(document != nil, "the composed document opened");
	if (document == nil) return;

	NSURL *aURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"a.sqlite"]];
	NSURL *bURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"b.sqlite"]];
	BOOL installed = MADCompositionInstallSourceDeleteHook(aURL, bURL);
	MAD_PASS(installed, "the composing-node hook installed");
	MADOperationRefreshComposed *refresh = nil;
	@try {
		refresh = MADCompositionRunRefresh(document);
	} @finally {
		MADCompositionRemoveSourceDeleteHook();
	}
	MAD_PASS(MADCompositionHookFired, "the hook ran when the first composing node began");
	MAD_PASS(refresh != nil && refresh.errors.count == 0,
			 "the parent composition completes from materialized children: %s",
			 [[refresh.errors.firstObject description] UTF8String] ?: "(no error)");

	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath: aURL.path],
			 "source A was removed before the parent composed");
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath: bURL.path],
			 "source B was removed before the parent composed");
	sqlite3 *directDatabase = NULL;
	int directOpen = sqlite3_open_v2(aURL.path.UTF8String, &directDatabase, SQLITE_OPEN_READONLY, NULL);
	if (directDatabase != NULL) sqlite3_close(directDatabase);
	MAD_PASS(directOpen != SQLITE_OK, "a direct sqlite3 open of the removed source fails");
	MADDatabaseConnectionSqlite3 *directConnection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl: aURL];
	MADDatabaseSqlite3 *directDriver = [[MADDatabaseSqlite3 alloc] init];
	directDriver.databaseConnection = directConnection;
	NSError *connectError = nil;
	id directHandle = [directDriver connectWithConnection: directConnection credentals: nil connectionError: &connectError];
	MAD_PASS(directHandle == nil, "the SQLite driver refuses the removed source");
	MAD_PASS(connectError != nil, "the driver reports the missing source");
	[directDriver closeConnection: nil];

	MAD_PASS(document.currentResult != nil, "the root result is published");
	MAD_PASS(document.currentResult.numberOfRows == 2, "the root has two rows");
	MAD_PASS([document.currentResult.columnKeys isEqualToArray: (@[ @"a_id", @"a_value", @"b_value" ])],
			 "the root projects in output order");
	MADDataTableFast *table = document.dataTable;
	MAD_PASS(MADCompositionCell(table, 1, @"a_id") == 1.0, "row 1 joins A and B on id 1");
	MAD_PASS(MADCompositionCell(table, 1, @"a_value") == 10.0, "row 1 carries A's value");
	MAD_PASS(MADCompositionCell(table, 1, @"b_value") == 100.0, "row 1 carries B's value");
	MAD_PASS(MADCompositionCell(table, 2, @"a_id") == 2.0, "row 2 joins A and B on id 2");
	MAD_PASS(MADCompositionCell(table, 2, @"a_value") == 20.0, "row 2 carries A's value");
	MAD_PASS(MADCompositionCell(table, 2, @"b_value") == 200.0, "row 2 carries B's value");

	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	RptqQuery *leafA = MADCompositionQueryNamed(model, @"A");
	RptqQuery *leafB = MADCompositionQueryNamed(model, @"B");
	MAD_PASS(leafA != nil && leafB != nil, "both leaf queries are present");
	MAD_PASS(document.nodeResults.count == 2, "both leaf node results are retained");
	MADDataResult *aResult = leafA != nil ? [document.nodeResults objectForKey: @(leafA.identifier)] : nil;
	MADDataResult *bResult = leafB != nil ? [document.nodeResults objectForKey: @(leafB.identifier)] : nil;
	MAD_PASS(aResult != nil, "leaf A has a retained result");
	MAD_PASS(bResult != nil, "leaf B has a retained result");
	MAD_PASS(aResult.numberOfRows == 2, "leaf A retains two rows");
	MAD_PASS(bResult.numberOfRows == 2, "leaf B retains two rows");
	MAD_PASS(!MADCompositionHasComposerScratch(document), "the composer scratch file is removed");

	NSArray<NSString *> *entriesBeforeFailure = MADCompositionCacheEntries(document);
	NSString *rootIdentifier = document.currentResult.identifier;
	MAD_PASS(rootIdentifier.length > 0, "the root generation has an identifier");
	MAD_PASS(rootIdentifier != nil &&
			 [[NSFileManager defaultManager] fileExistsAtPath: document.currentResult.rowDatabaseURL.path],
			 "the published root row file is present");
	MADOperationRefreshComposed *failed = MADCompositionRunRefresh(document);
	MAD_PASS(failed.errors.count > 0, "the later refresh fails with the removed sources");
	MAD_PASS_EQUAL(document.currentResult.identifier, rootIdentifier, "the previous root generation survives");
	MAD_PASS(document.currentResult.numberOfRows == 2, "the previous root rows survive");
	MAD_PASS([document.currentResult.columnKeys isEqualToArray: (@[ @"a_id", @"a_value", @"b_value" ])],
			 "the previous root columns survive");
	MAD_PASS(leafA != nil && [document.nodeResults objectForKey: @(leafA.identifier)] == aResult,
			 "the previous A node result survives");
	MAD_PASS(leafB != nil && [document.nodeResults objectForKey: @(leafB.identifier)] == bResult,
			 "the previous B node result survives");
	MAD_PASS(aResult != nil && [[NSFileManager defaultManager] fileExistsAtPath: aResult.rowDatabaseURL.path],
			 "the previous A node row file survives");
	MAD_PASS(bResult != nil && [[NSFileManager defaultManager] fileExistsAtPath: bResult.rowDatabaseURL.path],
			 "the previous B node row file survives");
	MAD_PASS(!MADCompositionHasComposerScratch(document), "the failed refresh leaves no composer scratch");
	NSSet<NSString *> *beforeSet = [NSSet setWithArray: entriesBeforeFailure];
	for (NSString *name in MADCompositionCacheEntries(document)) {
		MAD_PASS([beforeSet containsObject: name], "the failed refresh created no new cache file: %s",
				 [name UTF8String] ?: "(nil)");
	}
}

static void testComposedRootWithMoreThanTenChildrenIsRejected(void) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];

	NSMutableArray *leaves = [NSMutableArray array];
	NSMutableArray *children = [NSMutableArray array];
	NSMutableArray *outputs = [NSMutableArray array];
	for (NSUInteger i = 0; i < 11; i++) {
		NSString *name = [NSString stringWithFormat: @"leaf%lu", (unsigned long)i];
		[leaves addObject: @{ @"name": name, @"file": [name stringByAppendingString: @".sqlite"], @"rows": @[ @[@1, @10] ] }];
		[children addObject: name];
		[outputs addObject: @[ name, @"id", [name stringByAppendingString: @"_id"] ]];
	}
	NSArray *composers = @[ @{ @"name": @"root", @"children": children, @"links": @[], @"outputs": outputs } ];

	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionGraphDocument(directory, leaves, composers, @"root", &errorDescription);
	MAD_NEED(document != nil, "the over-wide document opened");
	if (document == nil) return;

	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	NSError *error = nil;
	MAD_PASS(![model validateCompositionGraphWithError: &error], "more than ten direct children is a design-time error");
	MAD_PASS(error != nil && [error.localizedDescription rangeOfString: @"root"].location != NSNotFound, "the error names the node");
}

static void testComposedMixedNodeIsRejected(void) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSArray *leaves = @[ @{ @"name": @"a", @"file": @"a.sqlite", @"rows": @[ @[@1, @10] ] } ];
	NSArray *composers = @[ @{ @"name": @"root", @"children": @[ @"a" ], @"links": @[], @"outputs": @[ @[ @"a", @"id", @"a_id" ] ], @"remoteTables": @[ @"a" ] } ];

	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionGraphDocument(directory, leaves, composers, @"root", &errorDescription);
	MAD_NEED(document != nil, "the mixed document opened");
	if (document == nil) return;

	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	NSError *error = nil;
	MAD_PASS(![model validateCompositionGraphWithError: &error], "a node that mixes remote and upstream tables is a design-time error");
	MAD_PASS(error != nil && [error.localizedDescription rangeOfString: @"root"].location != NSNotFound, "the error names the offending node");
}

// A non-root node with an authored layout renders its OWN bands: the page walk draws the
// leaf's detail band and fills it with the leaf's elements, not the root's (empty) one.
static void testNodeScopedHTMLRendersTheNodeLayout(void) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSArray *leaves = @[ @{ @"name": @"a", @"file": @"a.sqlite", @"rows": @[ @[@1, @10], @[@2, @20] ] } ];
	NSArray *composers = @[ @{ @"name": @"root", @"children": @[ @"a" ], @"links": @[], @"outputs": @[ @[ @"a", @"id", @"a_id" ] ] } ];

	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionGraphDocument(directory, leaves, composers, @"root", &errorDescription);
	MAD_NEED(document != nil, "the composed document opened");
	if (document == nil) return;

	// Author the leaf's own layout: its five bands, a static label, and a data field bound
	// to the leaf's `value` column.
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	RptqQuery *leaf = nil;
	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		for (RptqQuery *query in database.hasQueries) {
			if ([query.name isEqualToString: @"a"]) { leaf = query; break; }
		}
		if (leaf != nil) break;
	}
	MAD_NEED(leaf != nil, "the leaf query is present");
	if (leaf == nil) return;

	NSArray<RptqDocumentSection *> *sections = [RptqDocumentSection createStructuralSectionsForQuery: leaf
																		managedObjectContext: document.storeContext];
	RptqDocumentSection *detail = nil;
	for (RptqDocumentSection *section in sections) {
		if (section.type == MADDocumentSectionTypeBody) { detail = section; break; }
	}
	MAD_NEED(detail != nil, "the leaf has a detail band");
	if (detail == nil) return;

	RptqDocumentElementLabel *label =
		(RptqDocumentElementLabel *)[document.storeContext insertObjectForEntity: NSStringFromClass([RptqDocumentElementLabel class]) identifier: 0];
	label.type = MADPrintPageElementTypeLabelStatic;
	label.text = @"NODE LABEL";
	[label setSizeWidth: 120.0f height: 20.0f];
	[detail addDocumentObject: label withDropPoint: CGPointMake(12.0f, 6.0f) managedObjectContext: document.storeContext];

	RptqQueryField *valueField = nil;
	for (RptqQueryTable *table in leaf.hasQueryTables) {
		for (RptqQueryField *field in table.hasQueryFields) {
			if ([field.databaseSchemaField.name isEqualToString: @"value"]) { valueField = field; break; }
		}
		if (valueField != nil) break;
	}
	MAD_NEED(valueField != nil, "the leaf's value field is present");
	if (valueField != nil) {
		RptqDocumentElementLabelDataField *dataField =
			(RptqDocumentElementLabelDataField *)[document.storeContext insertObjectForEntity: NSStringFromClass([RptqDocumentElementLabelDataField class]) identifier: 0];
		dataField.type = MADPrintPageElementTypeLabelDynamic;
		dataField.referencesQueryField = valueField;
		[dataField setSizeWidth: 120.0f height: 20.0f];
		[detail addDocumentObject: dataField withDropPoint: CGPointMake(12.0f, 30.0f) managedObjectContext: document.storeContext];
	}

	NSError *error = nil;
	MAD_PASS([document.storeContext saveComposed: &error], "the authored leaf layout saved");
	MAD_PASS(MADCompositionRunRefresh(document).errors.count == 0, "the composition refreshed");

	NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"leaf.html"]];
	MADReportExporterHTML *exporter = [[MADReportExporterHTML alloc] init];
	MAD_PASS([exporter exportDocument: document query: leaf toURL: url options: MADReportExportOptionsNone error: &error],
			 "the leaf exports its HTML");

	NSString *html = [NSString stringWithContentsOfURL: url encoding: NSUTF8StringEncoding error: NULL];
	MAD_PASS([html containsString: @"NODE LABEL"], "the leaf's HTML renders its own static label");
	MAD_PASS([html containsString: @"class=\"line\""], "the leaf's HTML has rendered lines");
}


#pragma mark - Refresh commitment and telemetry (headless)

#define MADRefreshTestWait(condition) ({ \
	NSDate *_madRefreshDeadline = [NSDate dateWithTimeIntervalSinceNow: 30.0]; \
	BOOL _madRefreshDone = NO; \
	while (!(_madRefreshDone = (condition)) && [_madRefreshDeadline timeIntervalSinceNow] > 0) { \
		@autoreleasepool { \
			[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode \
									 beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.01]]; \
		} \
	} \
	_madRefreshDone; })

static void MADRefreshTestDrainQueue(MADOperationQueue *queue) {
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow: 60.0];
	while (queue.operationCount > 0 && deadline.timeIntervalSinceNow > 0) {
		@autoreleasepool {
			[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode
									 beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.01]];
		}
	}
}

static MADHeadlessDocument *MADRefreshTestNewDocumentOfClass(Class documentClass) {
	MADExporterInstallSampleDatabase();
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory
							  withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSString *name = [NSString stringWithFormat: @"refresh-gate-%@.mad", [[NSUUID UUID] UUIDString]];
	NSURL *copy = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: name]];
	NSError *error = nil;
	if (![[NSFileManager defaultManager] copyItemAtURL: [NSURL fileURLWithPath: MADExporterFixturePath()]
												 toURL: copy error: &error]) {
		return nil;
	}
	return [documentClass documentWithContentsOfURL: copy error: &error];
}

static void MADRefreshTestEnqueueOnThread(MADOperationQueue *queue, NSArray *operations) {
	MADRefreshTestEnqueuer *enqueuer = [[MADRefreshTestEnqueuer alloc] init];
	enqueuer.queue = queue;
	enqueuer.operations = operations;
	[NSThread detachNewThreadSelector: @selector(enqueue:) toTarget: enqueuer withObject: nil];
}

static void MADRefreshTestDrainOperation(MADOperation *operation) {
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow: 60.0];
	while (!operation.isFinished && deadline.timeIntervalSinceNow > 0) {
		@autoreleasepool {
			[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode
									 beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.01]];
		}
	}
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
	MADRefreshTestEnqueueOnThread(queue, @[ initializeTable, initialize, refresh ]);
	return queue;
}

static NSArray<NSString *> *MADRefreshTestCacheEntries(MADHeadlessDocument *document) {
	NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath: document.cachedFilesDirectory.path error: NULL];
	return [names sortedArrayUsingSelector: @selector(compare:)] ?: @[];
}

static BOOL MADRefreshTestErrorsContainCancelled(NSArray *errors) {
	for (NSError *error in errors) {
		if ([error.domain isEqualToString: MADOperationRefreshErrorDomain] &&
			error.code == MADOperationRefreshErrorCancelled) return YES;
	}
	return NO;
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
	MAD_PASS(document != nil, "the two-leaf composition opened: %s", errorDescription ? [errorDescription UTF8String] : "ok");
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

static void testRefreshTelemetryAndSidecar(void) {
	MADHeadlessDocument *document = MADExporterNewPublicationDocument();
	MAD_NEED(document != nil, "the London fixture could not be copied and opened");
	if (document == nil) return;
	NSError *error = nil;
	MAD_PASS(MADExporterRefreshDocument(document, &error), "the refresh publishes: %s", error ? [[error description] UTF8String] : "ok");
	MADDataResult *result = document.currentResult;
	MADRefreshTelemetry *telemetry = result.refreshTelemetry;
	MAD_PASS(telemetry != nil, "a successful refresh attaches telemetry");
	if (telemetry == nil) return;
	MAD_PASS_EQUAL(telemetry.generationIdentifier, result.identifier, "telemetry names the generation");
	MAD_PASS(telemetry.publishedAt != nil, "publication time is recorded");
	MAD_PASS(telemetry.fullRefresh, "the refresh covers the whole document");
	MAD_PASS(telemetry.liveDatabasesQueried == 1, "one external database was queried");
	MAD_PASS(telemetry.networkDatabasesQueried == 0, "a SQLite file is not counted as a network database");
	MAD_PASS(telemetry.sqliteFilesQueried == 1, "one external SQLite file was queried");
	MAD_PASS(telemetry.rowsReceived == 76ull, "rows received equals the 76 delivered rows");
	MAD_PASS(telemetry.timingAvailable, "timings were measured");
	MAD_PASS(telemetry.sourceExecutionSeconds >= 0.0 && telemetry.totalRefreshSeconds >= 0.0,
			 "timings are non-negative");
	MAD_PASS(telemetry.databasesQueried.count == 1, "the identity list has one entry");
	MADRefreshDatabaseIdentity *identity = [telemetry.databasesQueried firstObject];
	MAD_PASS(identity.kind == MADRefreshDatabaseKindSQLiteFile, "identity kind is an external SQLite file");
	MAD_PASS_EQUAL(identity.driver, @"sqlite3", "driver token is sqlite3");
	MAD_PASS([identity.summary rangeOfString: @"chinook.sqlite3"].location != NSNotFound, "summary names the SQLite file");
	NSString *sidecarName = [result.identifier stringByAppendingString: @".telemetry.json"];
	NSString *sidecarPath = [document.cachedFilesDirectory.path stringByAppendingPathComponent: sidecarName];
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath: sidecarPath], "telemetry sidecar persisted in the cache directory");
	MADRefreshTelemetry *loaded = MADRefreshTelemetryReadSidecar(result.identifier, document.cachedFilesDirectory);
	MAD_PASS(loaded != nil, "the sidecar reads back");
	if (loaded != nil) {
		MAD_PASS(loaded.rowsReceived == telemetry.rowsReceived, "saved rowsReceived round-trips");
		MAD_PASS_EQUAL(loaded.generationIdentifier, telemetry.generationIdentifier, "saved generation round-trips");
		MAD_PASS(loaded.publishedAt != nil, "saved publication time round-trips");
	}
}

static void testOrdinaryCancelBeforeCommitKeepsGenerationAndCleansStaging(void) {
	MADGatePublicationDocument *document = (MADGatePublicationDocument *)MADRefreshTestNewDocumentOfClass([MADGatePublicationDocument class]);
	MAD_NEED(document != nil, @"the gated document opened");
	if (document == nil) return;
	NSError *error = nil;
	MAD_PASS(MADExporterRefreshDocument(document, &error), "G1 publishes: %s", error ? [[error description] UTF8String] : "ok");
	NSString *g1Identifier = document.currentResult.identifier;
	NSArray<NSString *> *entriesBefore = MADRefreshTestCacheEntries(document);

	MADGateOrdinaryRefreshOperation *op = [[MADGateOrdinaryRefreshOperation alloc] initWithDocument: document];
	op.pauseBeforeCommit = YES;
	MADRefreshTestBeginOrdinary(document, op);
	MAD_PASS(MADRefreshTestWait(op.commitEntered), "the refresh reached the commit boundary");
	[op cancel];
	MAD_PASS(op.isCancelled, "cancel before commitment takes effect");
	op.allowCommit = YES;
	MADRefreshTestDrainOperation(op);

	MAD_PASS(op.cancelledBeforeCommit, "the operation reports cancelling before commitment");
	MAD_PASS(!op.lateCancellationIgnored, "the cancel was not late");
	MAD_PASS(op.errors.count == 1 && MADRefreshTestErrorsContainCancelled(op.errors), "cancellation is reported exactly once");
	MAD_PASS(op.cleanupErrors.count == 0, "no cleanup failure occurred");
	MAD_PASS_EQUAL(document.currentResult.identifier, g1Identifier, "G1 stays published");
	MAD_PASS(document.pendingResult == nil, "staged result discarded");
	MAD_PASS_EQUAL(MADRefreshTestCacheEntries(document), entriesBefore, "no staged files or sidecar left behind");
	MAD_PASS(op.publishedTelemetry == nil, "cancelled refresh publishes no telemetry");

	error = nil;
	MAD_PASS(MADExporterRefreshDocument(document, &error), "retry succeeds: %s", error ? [[error description] UTF8String] : "ok");
	MAD_PASS(![document.currentResult.identifier isEqualToString: g1Identifier], "retry publishes a new generation");
	MAD_PASS(document.currentResult.refreshTelemetry != nil, "retry attaches telemetry");

	MADGatePublicationDocument *fresh = (MADGatePublicationDocument *)MADRefreshTestNewDocumentOfClass([MADGatePublicationDocument class]);
	MAD_PASS(fresh != nil, "fresh gated document opened");
	if (fresh == nil) return;
	MADGateOrdinaryRefreshOperation *first = [[MADGateOrdinaryRefreshOperation alloc] initWithDocument: fresh];
	first.pauseBeforeCommit = YES;
	MADRefreshTestBeginOrdinary(fresh, first);
	MAD_PASS(MADRefreshTestWait(first.commitEntered), "the first refresh reached the commit boundary");
	[first cancel];
	first.allowCommit = YES;
	MADRefreshTestDrainOperation(first);
	MAD_PASS(first.errors.count == 1 && MADRefreshTestErrorsContainCancelled(first.errors), "first cancellations reported once");
	MAD_PASS(fresh.currentResult == nil, "no partial generation is published");
	MAD_PASS(fresh.pendingResult == nil, "no staged result remains");
	MAD_PASS(!MADCompositionHasComposerScratch(fresh), "no composer scratch remains");
	error = nil;
	MAD_PASS(MADExporterRefreshDocument(fresh, &error), "retry after empty cancelled refresh succeeds: %s", error ? [[error description] UTF8String] : "ok");
	MAD_PASS(fresh.currentResult != nil, "the retry publishes a first generation");
}

static void testOrdinaryLateCancelDuringCommitIsIgnored(void) {
	MADGatePublicationDocument *document = (MADGatePublicationDocument *)MADRefreshTestNewDocumentOfClass([MADGatePublicationDocument class]);
	MAD_NEED(document != nil, @"the gated document opened");
	if (document == nil) return;
	NSError *error = nil;
	MAD_PASS(MADExporterRefreshDocument(document, &error), "G1 publishes: %s", error ? [[error description] UTF8String] : "ok");
	NSString *g1Identifier = document.currentResult.identifier;

	document.pauseBeforeCommit = YES;
	MADOperationRefresh *op = [[MADOperationRefresh alloc] initWithDocument: document];
	MADRefreshTestBeginOrdinary(document, op);
	MAD_PASS(MADRefreshTestWait(document.commitWriteEntered), "publication reached the commit write");
	[op cancel];
	MAD_PASS(!op.isCancelled, "late cancel is not forwarded");
	document.pauseBeforeCommit = NO;
	document.allowCommit = YES;
	MADRefreshTestDrainOperation(op);
	MAD_PASS(!op.cancelledBeforeCommit && op.lateCancellationIgnored, "late cancel is recorded as ignored");
	MAD_PASS(op.errors.count == 0, "the committed publication reports success");
	MAD_PASS(![document.currentResult.identifier isEqualToString: g1Identifier], "G2 published");
	MAD_PASS(document.currentResult.refreshTelemetry != nil, "G2 carries telemetry");
	MAD_PASS(document.pendingResult == nil, "no pending result remains");
}

static void testSuccessfulPublicationsPruneSupersededGenerationsKeepingPin(void) {
	MADHeadlessDocument *document = MADExporterNewPublicationDocument();
	MAD_NEED(document != nil, @"the publication document opened");
	if (document == nil) return;
	NSError *error = nil;
	MAD_PASS(MADExporterRefreshDocument(document, &error), "G1 publishes: %s", error ? [[error description] UTF8String] : "ok");
	MADDataResult *g1 = document.currentResult;
	NSString *path1 = g1.rowDatabaseURL.path;
	MAD_PASS(MADExporterRefreshDocument(document, &error), "G2 publishes: %s", error ? [[error description] UTF8String] : "ok");
	MADDataResult *g2 = document.currentResult;
	NSString *path2 = g2.rowDatabaseURL.path;
	// Release the superseded result's SQLite handles so Windows can unlink it
	// when it leaves the grace window; the assertions are unchanged.
	[g1.dataTable closeConnections];
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath: path1], "the previous generation keeps its one-publication grace");
	MAD_PASS(MADExporterRefreshDocument(document, &error), "G3 publishes: %s", error ? [[error description] UTF8String] : "ok");
	MADDataResult *g3 = document.currentResult;
	NSString *path3 = g3.rowDatabaseURL.path;
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath: path1], "a generation older than the previous publication is pruned");
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath: path2], "G2 is the previous generation");
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath: path3], "G3 is current");

	[document pinRenderResult: g2];
	MAD_PASS(MADExporterRefreshDocument(document, &error), "G4 publishes: %s", error ? [[error description] UTF8String] : "ok");
	MADDataResult *g4 = document.currentResult;
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath: path2], "an explicitly pinned generation is not pruned");
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath: g4.rowDatabaseURL.path], "G4 is current");

	[document unpinRenderResult];
	[g2.dataTable closeConnections];
	[g3.dataTable closeConnections];
	MAD_PASS(MADExporterRefreshDocument(document, &error), "G5 publishes: %s", error ? [[error description] UTF8String] : "ok");
	MADDataResult *g5 = document.currentResult;
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath: g4.rowDatabaseURL.path], "G4 is the previous generation");
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath: g5.rowDatabaseURL.path], "G5 is current");
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath: path2], "an unpinned older generation is pruned after it leaves the grace window");
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath: path3], "older unpinned generations do not accumulate");
}


static void testGenerationPruneSkipsCliOwnedCacheAndForeignFiles(void) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSString *directoryPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-prune-%@", NSUUID.UUID.UUIDString]];
	NSURL *directory = [NSURL fileURLWithPath: directoryPath isDirectory: YES];
	MAD_NEED([fileManager createDirectoryAtURL: directory withIntermediateDirectories: YES attributes: nil error: NULL],
			 @"the prune fixture directory was created");
	NSString *oldID = NSUUID.UUID.UUIDString;
	NSString *keepID = NSUUID.UUID.UUIDString;
	NSArray<NSString *> *extensions = @[@".maddb", @".mdcache", @".telemetry.json"];
	for (NSString *extension in extensions) {
		[fileManager createFileAtPath: [directoryPath stringByAppendingPathComponent: [oldID stringByAppendingString: extension]]
							 contents: [NSData data] attributes: nil];
		[fileManager createFileAtPath: [directoryPath stringByAppendingPathComponent: [keepID stringByAppendingString: extension]]
							 contents: [NSData data] attributes: nil];
	}
	[fileManager createFileAtPath: [directoryPath stringByAppendingPathComponent: @"12345678901234567890.mdcache"]
						 contents: [NSData data] attributes: nil];
	[fileManager createFileAtPath: [directoryPath stringByAppendingPathComponent: @"foreign-notes.maddb"]
						 contents: [NSData data] attributes: nil];
	NSString *directoryName = [NSUUID.UUID.UUIDString stringByAppendingString: @".maddb"];
	[fileManager createDirectoryAtPath: [directoryPath stringByAppendingPathComponent: directoryName]
		  withIntermediateDirectories: YES attributes: nil error: NULL];
	NSSet<NSString *> *protectedIdentifiers = [NSSet setWithObject: keepID];
	for (NSString *guard in @[@"generation.json", @".publication.lock", @"publication-format.json"]) {
		NSString *guardPath = [directoryPath stringByAppendingPathComponent: guard];
		[fileManager createFileAtPath: guardPath contents: [NSData data] attributes: nil];
		MADRefreshPruneSupersededGenerationFiles(directory, protectedIdentifiers);
		MAD_PASS(![fileManager fileExistsAtPath: [directoryPath stringByAppendingPathComponent:
			[oldID stringByAppendingString: @".maddb"]]], "marker files no longer disable pruning of unreferenced generations");
		[fileManager removeItemAtPath: guardPath error: NULL];
	}
	MADRefreshPruneSupersededGenerationFiles(directory, protectedIdentifiers);
	for (NSString *extension in extensions) {
		NSString *oldPath = [directoryPath stringByAppendingPathComponent: [oldID stringByAppendingString: extension]];
		NSString *keepPath = [directoryPath stringByAppendingPathComponent: [keepID stringByAppendingString: extension]];
		MAD_PASS(![fileManager fileExistsAtPath: oldPath], "unprotected UUID generation files are pruned");
		MAD_PASS([fileManager fileExistsAtPath: keepPath], "protected generation files are kept");
	}
	MAD_PASS([fileManager fileExistsAtPath: [directoryPath stringByAppendingPathComponent: @"12345678901234567890.mdcache"]],
			 "the stable numeric map is not a UUID generation");
	MAD_PASS([fileManager fileExistsAtPath: [directoryPath stringByAppendingPathComponent: @"foreign-notes.maddb"]],
			 "foreign files are not pruned");
	MAD_PASS([fileManager fileExistsAtPath: [directoryPath stringByAppendingPathComponent: directoryName]],
			 "directories are not pruned");
	[fileManager removeItemAtURL: directory error: NULL];
}

static void testOrdinaryPublicationFailurePreservesAndCleans(void) {
	MADGatePublicationDocument *document = (MADGatePublicationDocument *)MADRefreshTestNewDocumentOfClass([MADGatePublicationDocument class]);
	MAD_NEED(document != nil, @"the gated document opened");
	if (document == nil) return;
	NSError *error = nil;
	MAD_PASS(MADExporterRefreshDocument(document, &error), "G1 publishes: %s", error ? [[error description] UTF8String] : "ok");
	MADDataResult *g1 = document.currentResult;
	NSArray<NSString *> *entriesBefore = MADRefreshTestCacheEntries(document);
	document.forcedFailure = YES;
	MADOperationRefresh *op = [[MADOperationRefresh alloc] initWithDocument: document];
	MADRefreshTestBeginOrdinary(document, op);
	MADRefreshTestDrainOperation(op);
	MAD_PASS(op.errors.count == 1 && [op.errors.firstObject.domain isEqualToString: @"MADGatePublication"], "publication failure reported");
	MAD_PASS(op.cleanupErrors.count == 0, "no cleanup failure");
	MAD_PASS_EQUAL(document.currentResult.identifier, g1.identifier, "G1 stays published");
	MAD_PASS(document.pendingResult == nil, "staged result discarded");
	MAD_PASS_EQUAL(MADRefreshTestCacheEntries(document), entriesBefore, "failed publication cleans staging");
	document.forcedFailure = NO;
	error = nil;
	MAD_PASS(MADExporterRefreshDocument(document, &error), "retry publishes: %s", error ? [[error description] UTF8String] : "ok");
	MAD_PASS(![document.currentResult.identifier isEqualToString: g1.identifier], "retry is G2");
}

static void testSupersededStagedResultRefused(void) {
	MADGatePublicationDocument *document = (MADGatePublicationDocument *)MADRefreshTestNewDocumentOfClass([MADGatePublicationDocument class]);
	MAD_NEED(document != nil, @"the gated document opened");
	if (document == nil) return;
	NSError *error = nil;
	MAD_PASS(MADExporterRefreshDocument(document, &error), "G1 publishes: %s", error ? [[error description] UTF8String] : "ok");
	MADGateOrdinaryRefreshOperation *op = [[MADGateOrdinaryRefreshOperation alloc] initWithDocument: document];
	op.pauseBeforeCommit = YES;
	MADRefreshTestBeginOrdinary(document, op);
	MAD_PASS(MADRefreshTestWait(op.commitEntered), "old refresh reached its commit boundary");
	NSError *stageError = nil;
	MADDataResult *newerPending = [document beginRefreshResultWithError: &stageError];
	MAD_PASS(newerPending != nil, "newer staging succeeded");
	op.allowCommit = YES;
	MADRefreshTestDrainOperation(op);
	MAD_PASS(op.errors.count == 1 && op.errors.firstObject.code == MADOperationRefreshErrorStale, "stale publication refused");
	MAD_PASS(document.pendingResult == newerPending, "newer staged result untouched");
	[document discardPendingResult: newerPending];
}

static void testCleanupFailureSurfacedAfterPrimaryOutcome(void) {
	MADCleanupFailureDocument *document = (MADCleanupFailureDocument *)MADRefreshTestNewDocumentOfClass([MADCleanupFailureDocument class]);
	MAD_NEED(document != nil, @"the cleanup-failure document opened");
	if (document == nil) return;
	NSError *error = nil;
	MAD_PASS(MADExporterRefreshDocument(document, &error), "G1 publishes: %s", error ? [[error description] UTF8String] : "ok");
	document.reportCleanupFailure = YES;
	MADGateOrdinaryRefreshOperation *op = [[MADGateOrdinaryRefreshOperation alloc] initWithDocument: document];
	op.pauseBeforeCommit = YES;
	MADRefreshTestBeginOrdinary(document, op);
	MAD_PASS(MADRefreshTestWait(op.commitEntered), "refresh reached the commit boundary");
	[op cancel];
	op.allowCommit = YES;
	MADRefreshTestDrainOperation(op);
	MAD_PASS(op.errors.count == 2, "primary cancellation plus cleanup failure are both reported");
	MAD_PASS(MADRefreshTestErrorsContainCancelled(op.errors), "the primary outcome stays cancellation");
	MAD_PASS(op.cleanupErrors.count == 1 && [op.cleanupErrors.firstObject.domain isEqualToString: @"MADCleanupFailure"],
			 "cleanup failure is surfaced separately");
	MAD_PASS(document.pendingResult == nil, "staged result is detached");
}

static void testComposedRefreshTelemetryAndCommitment(void) {
	MADGatePublicationDocument *document = (MADGatePublicationDocument *)MADRefreshTestTwoLeafGraph([MADGatePublicationDocument class]);
	MAD_NEED(document != nil, @"the two-leaf composition opened");
	if (document == nil) return;
	MADOperationRefreshComposed *g1Refresh = MADRefreshTestRunComposedSync(document);
	MAD_PASS(g1Refresh.errors.count == 0, "G1 composed refresh succeeds");
	MADDataResult *g1Root = document.currentResult;
	NSDictionary *g1Nodes = document.nodeResults;
	MAD_PASS(g1Root.numberOfRows == 2 && g1Nodes.count == 2, "G1 root and two node results published");
	MADRefreshTelemetry *telemetry = g1Root.refreshTelemetry;
	MAD_PASS(telemetry != nil, "composed refresh attaches telemetry");
	if (telemetry != nil) {
		MAD_PASS(telemetry.liveDatabasesQueried == 2 && telemetry.sqliteFilesQueried == 2,
				 "two distinct external SQLite files were queried");
		MAD_PASS(telemetry.rowsReceived == 3ull, "rows received counts A(2)+B(1) before the local join");
		MAD_PASS(g1Root.numberOfRows == 2, "report rows differ from rows received");
		MAD_PASS(telemetry.timingAvailable && telemetry.localCompositionSeconds >= 0.0,
				 "local composition timing recorded");
		for (MADDataResult *node in g1Nodes.allValues) {
			MAD_PASS(node.refreshTelemetry == telemetry, "node results share the producing refresh telemetry");
		}
	}
	NSArray<NSString *> *entriesBefore = MADRefreshTestCacheEntries(document);

	MADGateComposedRefreshOperation *op = [[MADGateComposedRefreshOperation alloc] initWithDocument: document];
	op.pauseBeforeCommit = YES;
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	MADRefreshTestEnqueueOnThread(queue, @[ op ]);
	MAD_PASS(MADRefreshTestWait(op.commitEntered), "composed refresh reached the commit boundary");
	[op cancel];
	op.allowCommit = YES;
	MADRefreshTestDrainOperation(op);
	MAD_PASS(op.errors.count == 1 && MADRefreshTestErrorsContainCancelled(op.errors), "composed cancel reported once");
	MAD_PASS_EQUAL(document.currentResult.identifier, g1Root.identifier, "G1 root stays published");
	for (id key in g1Nodes) {
		MAD_PASS(document.nodeResults[key] == g1Nodes[key], "G1 node result survives cancel");
	}
	MAD_PASS(document.pendingResult == nil, "staged root discarded");
	MAD_PASS_EQUAL(MADRefreshTestCacheEntries(document), entriesBefore, "composed cancel cleans intermediates before completion");
	MAD_PASS(!MADCompositionHasComposerScratch(document), "no composer scratch remains");

	// Late cancel during a composed publication is ignored and root+nodes advance together.
	document.pauseBeforeCommit = YES;
	MADOperationRefreshComposed *lateOp = [[MADOperationRefreshComposed alloc] initWithDocument: document];
	MADOperationQueue *lateQueue = [[MADOperationQueue alloc] init];
	lateQueue.maxConcurrentOperationCount = 1;
	MADRefreshTestEnqueueOnThread(lateQueue, @[ lateOp ]);
	MAD_PASS(MADRefreshTestWait(document.commitWriteEntered), "composed publication reached its commit write");
	[lateOp cancel];
	MAD_PASS(!lateOp.isCancelled, "composed late cancel is not forwarded");
	document.pauseBeforeCommit = NO;
	document.allowCommit = YES;
	MADRefreshTestDrainOperation(lateOp);
	MAD_PASS(lateOp.lateCancellationIgnored && !lateOp.cancelledBeforeCommit, "composed late cancel recorded as ignored");
	MAD_PASS(lateOp.errors.count == 0, "committed composed publication reports success");
	MAD_PASS(![document.currentResult.identifier isEqualToString: g1Root.identifier], "composed G2 published");
	MAD_PASS(document.nodeResults.count == 2, "composed G2 installs all node results");
	for (MADDataResult *node in document.nodeResults.allValues) {
		MAD_PASS(![node.identifier isEqualToString: g1Root.identifier], "node result advanced to G2");
	}

	// Publication failure preserves the previous root and node results and cleans staging.
	NSArray<NSString *> *entriesBeforeFailure = MADRefreshTestCacheEntries(document);
	MADDataResult *keptRoot = document.currentResult;
	NSDictionary *keptNodes = document.nodeResults;
	document.forcedFailure = YES;
	MADOperationRefreshComposed *failed = MADRefreshTestRunComposedSync(document);
	MAD_PASS(failed.errors.count == 1 && [failed.errors.firstObject.domain isEqualToString: @"MADGatePublication"],
			 "composed publish failure reported");
	MAD_PASS_EQUAL(document.currentResult.identifier, keptRoot.identifier, "previous root survives failed composed publish");
	for (id key in keptNodes) {
		MAD_PASS(document.nodeResults[key] == keptNodes[key], "previous node survives failed composed publish");
	}
	MAD_PASS(document.pendingResult == nil, "failed composed publish discards staged root");
	MAD_PASS_EQUAL(MADRefreshTestCacheEntries(document), entriesBeforeFailure, "failed composed publish cleans staging");
}

static void testComposedEarlyLeafCancelCleansBeforeObserversRun(void) {
	MADHeadlessDocument *document = MADRefreshTestTwoLeafGraph([MADHeadlessDocument class]);
	MAD_NEED(document != nil, @"the two-leaf composition opened");
	if (document == nil) return;
	MAD_PASS(MADRefreshTestRunComposedSync(document).errors.count == 0, "G1 composed refresh succeeds");
	NSString *g1Identifier = document.currentResult.identifier;
	NSDictionary *g1Nodes = document.nodeResults;
	NSArray<NSString *> *entriesBefore = MADRefreshTestCacheEntries(document);

	MADGateComposedRefreshOperation *op = [[MADGateComposedRefreshOperation alloc] initWithDocument: document];
	op.gateLeafName = @"B";
	MADRefreshTestObserver *observer = [[MADRefreshTestObserver alloc] init];
	observer.document = document;
	[op addObserver: observer];
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	MADRefreshTestEnqueueOnThread(queue, @[ op ]);
	MAD_PASS(MADRefreshTestWait(op.leafEntered), "second leaf reached");
	[op cancel];
	op.allowLeaf = YES;
	MADRefreshTestDrainOperation(op);
	MAD_PASS(observer.finishCount == 1, "observer notified exactly once");
	MAD_PASS(op.errors.count == 1 && MADRefreshTestErrorsContainCancelled(op.errors), "leaf cancellation reported once");
	MAD_PASS(observer.pendingAtFinish == nil, "staged root gone before observer ran");
	MAD_PASS(observer.entriesAtFinish != nil && [observer.entriesAtFinish isEqual: entriesBefore],
			 "intermediate files gone before observer ran");
	MAD_PASS_EQUAL(document.currentResult.identifier, g1Identifier, "G1 root survives leaf cancel");
	for (id key in g1Nodes) {
		MAD_PASS(document.nodeResults[key] == g1Nodes[key], "G1 node survives leaf cancel");
	}
	MAD_PASS(MADRefreshTestRunComposedSync(document).errors.count == 0, "retry succeeds after leaf cancel");
}

static void testDatabaseIdentityCanonicalizationAndSidecarValidation(void) {
	MADDatabaseConnection *mysqlA = [MADDatabaseConnection newDatabaseConnectionWithType: MADDatabaseTypeMySQL
																					 host: @"DB.Example.com"
																				 database: @"People" port: 3306];
	MADDatabaseConnection *mysqlB = [MADDatabaseConnection newDatabaseConnectionWithType: MADDatabaseTypeMySQL
																					 host: @"db.example.com"
																				 database: @"People" port: 3306];
	MADDatabaseConnection *otherDB = [MADDatabaseConnection newDatabaseConnectionWithType: MADDatabaseTypeMySQL
																					   host: @"db.example.com"
																				   database: @"Other" port: 3306];
	MADRefreshDatabaseIdentity *ia = MADRefreshDatabaseIdentityForConnection(mysqlA);
	MADRefreshDatabaseIdentity *ib = MADRefreshDatabaseIdentityForConnection(mysqlB);
	MADRefreshDatabaseIdentity *idb = MADRefreshDatabaseIdentityForConnection(otherDB);
	MAD_PASS(ia != nil && ib != nil && idb != nil, "network identities built");
	if (ia == nil || ib == nil || idb == nil) return;
	MAD_PASS([ia.canonicalKey isEqualToString: ib.canonicalKey], "host case collapses to one identity");
	MAD_PASS(![ia isEqual: idb], "different databases on one server stay distinct");
	MAD_PASS_EQUAL(ia.driver, @"mysql", "driver token");
	MAD_PASS([ia.summary rangeOfString: @"db.example.com:3306"].location != NSNotFound, "summary contains canonical endpoint");
	MADRefreshTelemetryBuilder *builder = [[MADRefreshTelemetryBuilder alloc] initWithGenerationIdentifier: @"gen-identity"];
	[builder recordDatabaseQueried: ia];
	[builder recordDatabaseQueried: ib];
	[builder recordDatabaseQueried: idb];
	[builder addSourceRowsReceived: 10];
	[builder addSourceRowsReceived: 5];
	[builder addSourceExecutionSeconds: 0.25];
	[builder addLocalCompositionSeconds: 0.5];
	[builder setTotalRefreshSeconds: 1.0];
	MADRefreshTelemetry *telemetry = [builder telemetry];
	MAD_PASS(telemetry.liveDatabasesQueried == 2, "duplicate canonical identity collapses");
	MAD_PASS(telemetry.rowsReceived == 15ull, "rows received accumulate");
	MAD_PASS(telemetry.timingAvailable, "timings recorded");
	MADRefreshTelemetry *stamped = [telemetry telemetryBySettingPublishedAt: [NSDate dateWithTimeIntervalSince1970: 1234567890]];
	NSString *directoryPath = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	NSURL *directory = [NSURL fileURLWithPath: directoryPath isDirectory: YES];
	[[NSFileManager defaultManager] createDirectoryAtPath: directoryPath withIntermediateDirectories: YES attributes: NULL error: NULL];
	MAD_PASS(MADRefreshTelemetryWriteSidecar(stamped, directory, NULL), "sidecar written");
	MADRefreshTelemetry *loaded = MADRefreshTelemetryReadSidecar(@"gen-identity", directory);
	MAD_PASS(loaded != nil, "sidecar read back");
	if (loaded != nil) {
		MAD_PASS(loaded.rowsReceived == stamped.rowsReceived, "rows round-trip");
		MAD_PASS_EQUAL(loaded.publishedAt, stamped.publishedAt, "publication time round-trips");
	}
	MAD_PASS(MADRefreshTelemetryReadSidecar(@"another-generation", directory) == nil, "wrong generation refused");
	MADRefreshTelemetryBuilder *unsafe = [[MADRefreshTelemetryBuilder alloc] initWithGenerationIdentifier: @"../escape"];
	MAD_PASS(!MADRefreshTelemetryWriteSidecar([unsafe telemetry], directory, NULL), "unsafe generation token refused");
}

static void testRowReaderMatchesTheFullEnumeratorOrderAndSlice(void) {
	MAD_EXPORTER_REQUIRE_FIXTURE();
	NSError *error = nil;
	MADReportExportSource *source = [MADReportExportSource sourceWithDocument: MADExporterDocument() error: &error];
	MAD_PASS(source != nil, "the export source opens");
	if (source == nil) return;

	NSMutableArray *all = [NSMutableArray array];
	NSEnumerator *enumerator = [source rowEnumerator];
	MAD_PASS(enumerator != nil, "the full row enumerator exists");
	NSDictionary *row = nil;
	while ((row = (NSDictionary *)[enumerator nextObject]) != nil) [all addObject: row];
	MAD_PASS(source.enumerableRowCount == source.numberOfRows, "the enumerable row count matches the row count");
	MAD_PASS(all.count == source.enumerableRowCount, "the enumerator yields every row");
	if (all.count <= 3) return;

	NSUInteger offsets[] = { 0, 1, all.count / 2, all.count - 2 };
	NSUInteger limits[] = { 3, 2, 5, 2 };
	for (NSUInteger index = 0; index < 4; index++) {
		NSUInteger offset = offsets[index];
		NSUInteger limit = limits[index];
		NSUInteger expected = MIN(limit, all.count - offset);
		error = nil;
		MADReportRowReader *reader = [source rowReaderFromRow: offset limit: limit error: &error];
		MAD_PASS(reader != nil && error == nil, "the slice reader opens at offset %lu", (unsigned long)offset);
		if (reader == nil) continue;
		NSMutableArray *slice = [NSMutableArray array];
		while ((row = (NSDictionary *)[reader nextRowWithError: NULL]) != nil) [slice addObject: row];
		MAD_PASS(slice.count == expected, "the slice returns exactly its limit");
		MAD_PASS_EQUAL(slice, [all subarrayWithRange: NSMakeRange(offset, expected)],
					   "the slice agrees with the full enumerator's order");
		[reader close];
	}

	error = nil;
	MADReportRowReader *past = [source rowReaderFromRow: all.count + 5 limit: 2 error: &error];
	MAD_PASS(past != nil, "an offset past the end opens an empty reader");
	MAD_PASS(error == nil, "an absent slice is not an error");
	MAD_PASS([past nextRowWithError: NULL] == nil, "an offset past the end yields no rows");
	[past close];
}

static void testExportWriterStagesAtomicallyAndPreservesDestination(void) {
	NSURL *url = MADExporterOutputURL(@"writer-atomic.csv");
	NSString *path = url.path;
	NSString *directory = path.stringByDeletingLastPathComponent;
	NSData *previous = [@"previous export bytes\n" dataUsingEncoding: NSUTF8StringEncoding];
	MAD_PASS([previous writeToFile: path options: NSDataWritingAtomic error: NULL], "the previous destination is written");

	NSError *error = nil;
	MADReportExportWriter *writer = [MADReportExportWriter streamingWriterToURL: url error: &error];
	MAD_PASS(writer != nil, "the streaming writer opens: %s", error != nil ? [error.description UTF8String] : "no error");
	MAD_PASS([writer writeString: @"partial published bytes" error: &error], "a partial write succeeds");
	[writer cancel];
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL: url], previous, "a cancelled stream leaves the destination unchanged");
	for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath: directory error: NULL]) {
		MAD_PASS(![name hasPrefix: @".mad-export-"], "no staging file is left after cancel: %s", name.UTF8String);
	}

	MADReportExportWriter *complete = [MADReportExportWriter streamingWriterToURL: url error: &error];
	MAD_PASS(complete != nil, "a second streaming writer opens");
	MAD_PASS([complete writeString: @"new bytes" error: &error], "the replacement write succeeds");
	MAD_PASS([complete finishWithError: &error], "the replacement finishes");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL: url], [@"new bytes" dataUsingEncoding: NSUTF8StringEncoding],
				   "a completed stream replaces the destination");
	for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath: directory error: NULL]) {
		MAD_PASS(![name hasPrefix: @".mad-export-"], "no staging file is left after finish: %s", name.UTF8String);
	}
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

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

static void testStreamingExportsUseTheSliceReaderAndFailClosed(void) {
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
	MAD_PASS([[[MADReportExporterCSV alloc] init] exportDocument: document
															toURL: csvURL
														  options: MADReportExportOptionsNone
															error: &error],
			 "the streamed CSV export succeeds");
	MAD_PASS(table.fullEnumerateCalls == (NSUInteger)0, "the CSV export does not use the full enumerator");
	MAD_PASS(table.sliceEnumerateCalls == (NSUInteger)1, "the CSV export uses the slice reader once");
	MAD_PASS(table.lastOffset == (NSUInteger)0, "the CSV reader starts at row zero");
	MAD_PASS(table.lastLimit == NSNotFound, "the CSV reader asks for every row");
	NSString *csvText = [[NSString alloc] initWithData: [NSData dataWithContentsOfURL: csvURL]
											  encoding: NSUTF8StringEncoding];
	MAD_PASS_EQUAL(csvText, @"id,name\r\n1,alice\r\n2,bob\r\n", "the streamed CSV bytes equal the materialized rows");
	[csvText release];

	table.fullEnumerateCalls = 0;
	table.sliceEnumerateCalls = 0;
	NSURL *jsonURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"ok.json"]];
	MAD_PASS([[[MADReportExporterJSON alloc] init] exportDocument: document
															 toURL: jsonURL
														   options: MADReportExportOptionsNone
															 error: &error],
			 "the streamed JSON export succeeds");
	MAD_PASS(table.fullEnumerateCalls == (NSUInteger)0, "the JSON export does not use the full enumerator");
	MAD_PASS(table.sliceEnumerateCalls == (NSUInteger)1, "the JSON export uses the slice reader once");
	NSString *jsonText = [[NSString alloc] initWithData: [NSData dataWithContentsOfURL: jsonURL]
											   encoding: NSUTF8StringEncoding];
	MAD_PASS(jsonText != nil && [jsonText rangeOfString: @"\"rowCount\": 2"].location != NSNotFound,
			 "the JSON row count is streamed");
	MAD_PASS(jsonText != nil && [jsonText rangeOfString: @"\"id\": 1, \"name\": \"alice\""].location != NSNotFound,
			 "the JSON carries the streamed row values");
	[jsonText release];

	// A read failure after the first row fails the export, leaves the previous
	// destination unchanged and leaves no staging file.
	table.failAfterRow = 1;
	table.readError = [NSError errorWithDomain: @"MADTest" code: 7
									  userInfo: @{ NSLocalizedDescriptionKey: @"forced read failure" }];
	NSData *previous = [@"previous export bytes\n" dataUsingEncoding: NSUTF8StringEncoding];
	Class formats[] = { [MADReportExporterCSV class], [MADReportExporterJSON class] };
	for (NSUInteger index = 0; index < 2; index++) {
		Class exporterClass = formats[index];
		NSString *name = [NSString stringWithFormat: @"failed-%@.out", [exporterClass formatName]];
		NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: name]];
		MAD_PASS([previous writeToFile: url.path options: NSDataWritingAtomic error: NULL],
				 "the previous %s destination is written", [[exporterClass formatName] UTF8String]);
		error = nil;
		id<MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
		MAD_PASS(![exporter exportDocument: document toURL: url options: MADReportExportOptionsNone error: &error],
				 "%s fails on the slice read error", [[exporterClass formatName] UTF8String]);
		MAD_PASS(error != nil, "%s reports the slice read error", [[exporterClass formatName] UTF8String]);
		MAD_PASS_EQUAL([NSData dataWithContentsOfURL: url], previous,
					   "%s leaves the previous destination unchanged", [[exporterClass formatName] UTF8String]);
		for (NSString *file in [[NSFileManager defaultManager] contentsOfDirectoryAtPath: directory error: NULL]) {
			MAD_PASS(![file hasPrefix: @".mad-export-"], "%s left a staging file behind: %s",
					 [[exporterClass formatName] UTF8String], file.UTF8String);
		}
	}

	// The source reader surfaces the same error to a direct caller.
	error = nil;
	MADReportExportSource *source = [MADReportExportSource sourceWithDocument: document error: &error];
	MAD_PASS(source != nil, "the source opens for the read-error check");
	MAD_PASS(source.result == nil, "the synthetic document has no published result");
	MAD_PASS(source.fallbackTable == table, "the source captures the legacy table once");
	MAD_PASS_EQUAL(@(source.fallbackRowCount), @((NSUInteger)2), "the source captures the legacy row count");
	document.dataTable = nil;
	MADReportRowReader *reader = [source rowReaderFromRow: 0 limit: NSNotFound error: &error];
	MAD_PASS(reader != nil && error == nil, "the slice reader opens");
	MAD_PASS([reader nextRowWithError: &error] != nil && error == nil, "the first row reads");
	MAD_PASS([reader nextRowWithError: &error] == nil, "the failing row ends the reader");
	MAD_PASS(error != nil && error.code == 7, "the reader surfaces the underlying read error");
	[reader close];

	[table closeConnections];
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

static void testTextExportStreamsTwoPassPaddedRows(void) {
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
	MAD_PASS(data != nil, "the text export succeeds: %s", error != nil ? [[error description] UTF8String] : "ok");
	MAD_PASS_EQUAL(MADTestTextStringFromData(data),
		@"(unknown driver) -- 3 columns, 4 rows\n\nid  name    note\n1   x       a\n2   longer  b\n3   y\\nz    \n4           Cláudio\n",
		"the two-pass table pads every row to the widest cell");
	MAD_PASS(table.sliceEnumerateCalls == (NSUInteger)2, "one pass measures widths and one pass writes");
	MAD_PASS(table.fullEnumerateCalls == (NSUInteger)0, "the text export never materializes the whole table");
	MAD_PASS(table.lastOffset == (NSUInteger)0, "the write pass reads from the start");
	MAD_PASS(table.lastLimit == NSNotFound, "the write pass asks for every row");
	MAD_PASS(MADTestTextNoStagingFiles(directory), "no staging file is left behind");
	[table closeConnections];
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

static void testTextExportMeasuresUnicodeWidthsByUTF16Units(void) {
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
	MAD_PASS(data != nil, "the unicode text export succeeds: %s", error != nil ? [[error description] UTF8String] : "ok");
	MAD_PASS_EQUAL(MADTestTextStringFromData(data),
		@"(unknown driver) -- 2 columns, 4 rows\n\nu        tail\nCláudio  1\n日本語      2\n😀       3\ny\\nz     4\n",
		"unicode widths count UTF-16 units and survive UTF-8 encoding");
	[table closeConnections];
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

static void testTextExportEscapesAndElidesAtMaximumValueLength(void) {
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
	MAD_PASS(data != nil, "the escaped text export succeeds: %s", error != nil ? [[error description] UTF8String] : "ok");
	NSMutableString *expected = [NSMutableString stringWithString:
		@"(unknown driver) -- 1 column, 8 rows\n\nv\nCláudio\n日本語\n😀\na\\tb\\rc\\nd\n"];
	NSString *a400 = [@"a" stringByPaddingToLength: 400 withString: @"a" startingAtIndex: 0];
	[expected appendFormat: @"%@\n%@...\n", a400, a400];
	[expected appendFormat: @"%@\\n\n", [@"a" stringByPaddingToLength: 399 withString: @"a" startingAtIndex: 0]];
	for (NSUInteger index = 0; index < 200; index++) [expected appendString: @"\\n"];
	[expected appendString: @"...\n"];
	MAD_PASS_EQUAL(MADTestTextStringFromData(data), expected,
				   "escaping, the 400-unit boundary and the ellipsis match the table format");
	[table closeConnections];
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

static void testTextExportEmptyResultAndReportedRowCount(void) {
	NSString *emptyDirectory = MADTestTextTemporaryDirectory();
	MADTestExportDocument *emptyDocument = MADTestTextExportDocument(emptyDirectory, @[@"id", @"name"], @[], 0, nil);
	MADTestCountingTable *emptyTable = (MADTestCountingTable *)emptyDocument.dataTable;
	NSURL *emptyURL = [NSURL fileURLWithPath: [emptyDirectory stringByAppendingPathComponent: @"empty.txt"]];
	NSError *error = nil;
	NSData *emptyData = MADTestTextExportedData(emptyDocument, emptyURL, &error);
	MAD_PASS(emptyData != nil, "the empty text export succeeds: %s", error != nil ? [[error description] UTF8String] : "ok");
	MAD_PASS_EQUAL(MADTestTextStringFromData(emptyData),
		@"(unknown driver) -- 2 columns, 0 rows\n\nid  name\n",
		"an empty result is the header and the column line");
	MAD_PASS(emptyTable.sliceEnumerateCalls == (NSUInteger)2, "an empty result still walks both passes");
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
	MAD_PASS(data != nil, "the count-mismatch text export succeeds: %s", error != nil ? [[error description] UTF8String] : "ok");
	MAD_PASS_EQUAL(MADTestTextStringFromData(data),
		@"(unknown driver) -- 1 column, 5 rows\n\nid\n1\n2\n",
		"the header keeps the source's row count exactly");
	[table closeConnections];
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

static void testTextExportNullsNumbersAndDeclaredDecimalScale(void) {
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
	MAD_PASS(data != nil, "the numeric text export succeeds: %s", error != nil ? [[error description] UTF8String] : "ok");
	MAD_PASS_EQUAL(MADTestTextStringFromData(data),
		@"(unknown driver) -- 3 columns, 4 rows\n\nn                 amount   text\n                           \n1                 40.00    ok\n-42               1158.38  x\n9007199254740993  1234.50  \n",
		"NULL, numbers and the declared decimal scale render as the shared spellings");
	[table closeConnections];
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

static void testTextExportReadFailuresPreserveDestinationAndCleanStaging(void) {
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

	MAD_PASS([previous writeToURL: url atomically: YES], "the previous destination is written");
	table.sliceEnumerateCalls = 0;
	table.fullEnumerateCalls = 0;
	NSError *error = nil;
	MAD_PASS(![[[MADReportExporterText alloc] init] exportDocument: document toURL: url
														   options: MADReportExportOptionsNone error: &error],
			 "the pass-one read error fails the export");
	MAD_PASS(error != nil && error.code == (NSInteger)11, "the pass-one read error is returned");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL: url], previous, "a failed pass one leaves the destination");
	MAD_PASS(table.sliceEnumerateCalls == (NSUInteger)1, "pass one failed before the write pass");
	MAD_PASS(table.fullEnumerateCalls == (NSUInteger)0, "pass one does not use the full enumerator");
	MAD_PASS(MADTestTextNoStagingFiles(directory), "a failed pass one leaves no staging file");

	MAD_PASS([previous writeToURL: url atomically: YES], "the previous destination is restored");
	table.sliceEnumerateCalls = 0;
	table.failOnSliceCall = 2;
	error = nil;
	MAD_PASS(![[[MADReportExporterText alloc] init] exportDocument: document toURL: url
														   options: MADReportExportOptionsNone error: &error],
			 "the pass-two read error fails the export");
	MAD_PASS(error != nil && error.code == (NSInteger)11, "the pass-two read error is returned");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL: url], previous, "a failed pass two leaves the destination");
	MAD_PASS(table.sliceEnumerateCalls == (NSUInteger)2, "both passes ran before pass two failed");
	MAD_PASS(MADTestTextNoStagingFiles(directory), "a pass-two failure removes the staging file");
	[table closeConnections];
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

static void testTextExportStdoutAndAtomicReplacement(void) {
	NSString *directory = MADTestTextTemporaryDirectory();
	MADTestExportDocument *document = MADTestTextExportDocument(directory, @[@"id", @"name"], @[
		@{ @"id": @1, @"name": @"a" }, @{ @"id": @2, @"name": @"b" },
	], 2, nil);
	MADTestCountingTable *table = (MADTestCountingTable *)document.dataTable;
	NSString *expected = @"(unknown driver) -- 2 columns, 2 rows\n\nid  name\n1   a\n2   b\n";
	NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"output.txt"]];
	MAD_PASS([[@"previous bytes\n" dataUsingEncoding: NSUTF8StringEncoding] writeToURL: url atomically: YES],
			 "the previous destination is written");
	NSError *error = nil;
	NSData *data = MADTestTextExportedData(document, url, &error);
	MAD_PASS(data != nil, "the overwrite export succeeds: %s", error != nil ? [[error description] UTF8String] : "ok");
	MAD_PASS_EQUAL(MADTestTextStringFromData(data), expected,
				   "a successful export atomically replaces the destination");
	MAD_PASS(MADTestTextNoStagingFiles(directory), "the replacement leaves no staging file");

	NSString *capturePath = [directory stringByAppendingPathComponent: @"stdout.bin"];
	fflush(stdout);
	int stdoutDescriptor = MADTestFileDescriptor(stdout);
	int savedDescriptor = MADTestDuplicateDescriptor(stdoutDescriptor);
	FILE *capture = fopen(capturePath.fileSystemRepresentation, "wb");
	MAD_PASS(capture != NULL && savedDescriptor >= 0, "stdout capture could be set up");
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
		MAD_PASS(exported, "the stdout export succeeds: %s",
				 exportError != nil ? [[exportError description] UTF8String] : "ok");
	}
	MAD_PASS_EQUAL([NSData dataWithContentsOfFile: capturePath],
				   [expected dataUsingEncoding: NSUTF8StringEncoding],
				   "a nil URL streams the same bytes to stdout");

	NSString *destinationDirectory = [directory stringByAppendingPathComponent: @"destination-dir"];
	[[NSFileManager defaultManager] createDirectoryAtPath: destinationDirectory
							  withIntermediateDirectories: YES attributes: NULL error: NULL];
	error = nil;
	MAD_PASS(![[[MADReportExporterText alloc] init] exportDocument: document
														   toURL: [NSURL fileURLWithPath: destinationDirectory]
														 options: MADReportExportOptionsNone error: &error],
			 "a directory destination fails the export");
	MAD_PASS(error != nil, "a destination that cannot be replaced reports the failure");
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath: destinationDirectory],
			 "the directory destination is left alone");
	MAD_PASS(MADTestTextNoStagingFiles(directory), "the failed replacement cleans its staging file");
	[table closeConnections];
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

static void testTextExportStreamsAcrossChunkBoundaries(void) {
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
	MAD_PASS(data != nil, "the chunked text export succeeds: %s", error != nil ? [[error description] UTF8String] : "ok");
	MAD_PASS_EQUAL(MADTestTextStringFromData(data), expected,
				   "streaming across buffer boundaries preserves every row");
	MAD_PASS(data.length > (NSUInteger)262144, "the output crosses the streaming buffer size");
	[table closeConnections];
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
}

static void testRenderedExportsRejectFailedAggregateAndPreserveDestination(void) {
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADRenderTestAggregateDocument(@[
		@"'99999999999999999999999999999999999999'",
		@"'99999999999999999999999999999999999998'"], &errorDescription);
	MAD_NEED(document != nil, @"the failing aggregate document opened");
	if (document == nil) return;

	NSArray *formats = @[@"json-report", @"html", @"html-flow", @"pdf"];
	NSData *sentinel = [@"existing destination" dataUsingEncoding:NSUTF8StringEncoding];
	for (NSString *format in formats) {
		NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
		[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
		NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent:
			[NSString stringWithFormat: @"existing.%@", format]]];
		MAD_PASS([sentinel writeToURL:url atomically:YES], "the pre-existing %s destination is written", [format UTF8String]);
		Class <MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: format];
		MAD_PASS(exporterClass != Nil, "the %s exporter is registered", [format UTF8String]);
		if (exporterClass == Nil) continue;
		id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
		NSError *renderError = nil;
		BOOL exported = [exporter exportDocument: document toURL: url options: MADReportExportOptionsNone error: &renderError];
		MAD_PASS(!exported, "%s rejects a failed aggregate", [format UTF8String]);
		MAD_PASS(renderError != nil, "%s reports the aggregate failure", [format UTF8String]);
		MAD_PASS_EQUAL(renderError.domain, MADReportRenderErrorDomain, "the failure uses the render domain");
		MAD_PASS(renderError.code == MADReportRenderErrorAggregateQueryFailed, "the failure is an aggregate query error");
		MAD_PASS_EQUAL([renderError.userInfo objectForKey: MADReportRenderAggregateFunctionErrorKey], @"SUM", "the function is named");
		MAD_PASS([renderError.userInfo objectForKey: MADReportRenderElementIdentifierErrorKey] != nil, "the element is identified");
		MAD_PASS([renderError.userInfo objectForKey: MADReportRenderPageIndexErrorKey] != nil, "the page is identified");
		NSString *field = [renderError.userInfo objectForKey: MADReportRenderAggregateFieldErrorKey];
		MAD_PASS([field isKindOfClass:[NSString class]] && [field rangeOfString:@"amount"].location != NSNotFound,
				 "the field is named: %s", field != nil ? [field UTF8String] : "(nil)");
		NSError *underlying = [renderError.userInfo objectForKey: NSUnderlyingErrorKey];
		MAD_PASS(underlying != nil, "the underlying error is preserved");
		MAD_PASS(underlying.localizedFailureReason.length > 0, "the underlying error has a reason");
		MAD_PASS_EQUAL([NSData dataWithContentsOfURL: url], sentinel,
					   "%s leaves the existing destination byte-for-byte unchanged", [format UTF8String]);
		NSArray<NSString *> *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath: directory error: NULL];
		for (NSString *name in files) {
			MAD_PASS(![name hasPrefix:@".mad-export-"] && ![name hasPrefix:@".mad-pdf-"],
					 "%s left no staging file %s", [format UTF8String], [name UTF8String]);
		}
	}
}

static void testRenderedExportsShowValidNegativeZeroAndNullAggregates(void) {
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADRenderTestAggregateDocument(@[@"0.00", @"-15.25", @"10.50"], &errorDescription);
	MAD_NEED(document != nil, @"the valid aggregate document opened");
	if (document == nil) return;
	NSURL *url = MADExporterOutputURL(@"valid-aggregate.json-report");
	MADReportExporterJSONReport *exporter = [[MADReportExporterJSONReport alloc] init];
	NSError *error = nil;
	MAD_PASS([exporter exportDocument: document toURL: url options: MADReportExportOptionsNone error: &error],
			 "the valid aggregate json-report exports: %s", error != nil ? [[error description] UTF8String] : "ok");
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
	MAD_PASS([aggregateTexts containsObject:@"-4.75"], "the exact sum of zero, negative and positive values renders: %s",
			 [[aggregateTexts description] UTF8String]);

	MADHeadlessDocument *precisionDocument = MADRenderTestAggregateDocument(
		@[@"'0.10'", @"'0.20'", @"'9007199254740992.01'", @"'-0.01'"], &errorDescription);
	MAD_NEED(precisionDocument != nil, @"the precision aggregate document opened");
	if (precisionDocument == nil) return;
	NSURL *precisionURL = MADExporterOutputURL(@"precision-aggregate.json-report");
	MADReportExporterJSONReport *precisionExporter = [[MADReportExporterJSONReport alloc] init];
	error = nil;
	MAD_PASS([precisionExporter exportDocument: precisionDocument toURL: precisionURL options: MADReportExportOptionsNone error: &error],
			 "the precision aggregate exports");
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
	MAD_PASS([precisionTexts containsObject:@"9007199254740992.30"], "the high-precision sum is exact: %s",
			 [[precisionTexts description] UTF8String]);

	MADHeadlessDocument *tieDocument = MADRenderTestAggregateDocumentWithFunction(
		@[@"'0'", @"'0.000001'"], @"TEXT MAD_DECIMAL(38,6)", MTAggregateFunctionTypeMean, &errorDescription);
	MAD_NEED(tieDocument != nil, @"the tie aggregate document opened");
	if (tieDocument == nil) return;
	NSURL *tieURL = MADExporterOutputURL(@"tie-aggregate.json-report");
	MADReportExporterJSONReport *tieExporter = [[MADReportExporterJSONReport alloc] init];
	error = nil;
	MAD_PASS([tieExporter exportDocument: tieDocument toURL: tieURL options: MADReportExportOptionsNone error: &error],
			 "the tie aggregate exports");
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
	MAD_PASS_EQUAL(tieTexts, (@[ @"0.000001" ]), "the half tie rounds away from zero");

	MADHeadlessDocument *nullDocument = MADRenderTestAggregateDocument(@[@"NULL", @"NULL"], &errorDescription);
	MAD_NEED(nullDocument != nil, @"the NULL aggregate document opened");
	if (nullDocument == nil) return;
	NSURL *nullURL = MADExporterOutputURL(@"null-aggregate.html");
	MADReportExporterHTML *htmlExporter = [[MADReportExporterHTML alloc] init];
	error = nil;
	MAD_PASS([htmlExporter exportDocument: nullDocument toURL: nullURL options: MADReportExportOptionsNone error: &error],
			 "the NULL aggregate exports: %s", error != nil ? [[error description] UTF8String] : "ok");
	NSString *html = [NSString stringWithContentsOfURL: nullURL encoding: NSUTF8StringEncoding error: NULL];
	MAD_PASS(html != nil, "the NULL aggregate HTML is readable");
	MAD_PASS(![html containsString:@"<null>"], "a NULL aggregate is empty, not <null>");

	MADHeadlessDocument *emptyDocument = MADRenderTestAggregateDocument(@[], &errorDescription);
	MAD_NEED(emptyDocument != nil, @"the empty aggregate document opened");
	if (emptyDocument == nil) return;
	NSURL *emptyURL = MADExporterOutputURL(@"empty-aggregate.html");
	error = nil;
	MAD_PASS([htmlExporter exportDocument: emptyDocument toURL: emptyURL options: MADReportExportOptionsNone error: &error],
			 "the empty dataset aggregate exports: %s", error != nil ? [[error description] UTF8String] : "ok");
}

#pragma mark - Element baseline

static void MADBaselineAddElement(RptqStoreContext *context, RptqDocumentSection *section,
								  RptqDocumentElement *element, CGFloat x, CGFloat y,
								  CGFloat width, CGFloat height) {
	[element setSizeWidth:(float)width height:(float)height];
	[section addDocumentObject:element withDropPoint:CGPointMake(x, y) managedObjectContext:context];
	[element setOriginPoint:CGPointMake(x, y)];
	element.inSectionRow = section.hasRows.firstObject;
}

static RptqDocumentElementLabel *MADBaselineAddStaticLabel(RptqStoreContext *context,
														   RptqDocumentSection *section,
														   NSString *text, CGFloat x, CGFloat y,
														   CGFloat width, CGFloat height) {
	RptqDocumentElementLabel *label =
		(RptqDocumentElementLabel *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementLabel class]) identifier:0];
	label.type = MADPrintPageElementTypeLabelStatic;
	label.text = text;
	MADBaselineAddElement(context, section, label, x, y, width, height);
	return label;
}

static RptqDocumentElementLabelDataField *MADBaselineDataField(RptqStoreContext *context,
															   RptqQueryField *field) {
	RptqDocumentElementLabelDataField *element =
		(RptqDocumentElementLabelDataField *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementLabelDataField class]) identifier:0];
	element.type = MADPrintPageElementTypeLabelDynamic;
	element.referencesQueryField = field;
	return element;
}

static NSDictionary *MADBaselineExportJSON(id document, Class <MADReportExporting> exporterClass,
										   NSString *name) {
	NSURL *url = MADExporterOutputURL(name);
	id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
	NSError *error = nil;
	if (![exporter exportDocument:document toURL:url options:MADReportExportOptionsDeterministic error:&error]) {
		MAD_PASS(NO, "the %s export failed: %s", [name UTF8String],
				 error != nil ? [[error description] UTF8String] : "no error given");
		return nil;
	}
	NSData *data = [NSData dataWithContentsOfURL:url];
	return data != nil ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
}

static NSData *MADBaselineExportData(id document, Class <MADReportExporting> exporterClass,
									 NSString *name, MADReportExportOptions options) {
	NSURL *url = MADExporterOutputURL(name);
	id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
	NSError *error = nil;
	if (![exporter exportDocument:document toURL:url options:options error:&error]) {
		MAD_PASS(NO, "the %s export failed: %s", [name UTF8String],
				 error != nil ? [[error description] UTF8String] : "no error given");
		return nil;
	}
	return [NSData dataWithContentsOfURL:url];
}

/// Returns every rendered line from a json-report object, in page/section/row order,
/// with the section type, group level and page index alongside the line members.
static NSArray<NSDictionary *> *MADBaselineLines(NSDictionary *reportRoot) {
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

static NSString *MADBaselineLineText(NSDictionary *line) {
	id text = line[@"text"];
	return [text isKindOfClass:[NSString class]] ? text : nil;
}

static NSString *MADBaselineColumnKeyForName(NSArray *columns, NSString *name) {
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

static NSDictionary<NSString *, NSDictionary *> *MADBaselineRawRowsByID(NSDictionary *rawRoot,
																		 NSString *idKey) {
	NSMutableDictionary<NSString *, NSDictionary *> *byID = [NSMutableDictionary dictionary];
	for (NSDictionary *row in rawRoot[@"rows"]) {
		NSString *identifier = [NSString stringWithFormat:@"%@", row[idKey]];
		byID[identifier] = row;
	}
	return byID;
}

static void testElementBaselineTextValuesFormattingStyleAndRepeatedExports(void) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *sourceURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"values.sqlite"]];
	MAD_PASS(MADCompositionCreateSource(sourceURL, @[
		@"CREATE TABLE items (id INTEGER, name TEXT, amount \"TEXT MAD_DECIMAL(38,2)\", qty INTEGER, note TEXT);",
		@"INSERT INTO items VALUES (1, 'Alpha', '9007199254740992.01', 0, NULL);",
		@"INSERT INTO items VALUES (2, 'Alpha', '0.10', 0, '');",
		@"INSERT INTO items VALUES (3, '', '0.00', 7, 'x');",
		@"INSERT INTO items VALUES (4, NULL, NULL, 0, 'x');"]),
		"the value source is written");
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionDocument(@"Values.mad", sourceURL, @"items",
														   @[@"id", @"name", @"amount", @"qty", @"note"],
														   &errorDescription);
	if (document == nil) { MAD_PASS(NO, "the values document opened: %s", errorDescription.UTF8String ?: ""); return; }
	if (document == nil) return;

	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *idField = query ? MADGroupedFieldNamed(query, @"id") : nil;
	RptqQueryField *nameField = query ? MADGroupedFieldNamed(query, @"name") : nil;
	RptqQueryField *amountField = query ? MADGroupedFieldNamed(query, @"amount") : nil;
	RptqQueryField *qtyField = query ? MADGroupedFieldNamed(query, @"qty") : nil;
	RptqQueryField *noteField = query ? MADGroupedFieldNamed(query, @"note") : nil;
	RptqDocumentSection *header = model.hasPageHeaderSection;
	RptqDocumentSection *detail = model.hasDetailSection;
	MAD_NEED(idField && nameField && amountField && qtyField && noteField && header && detail,
			 @"the values query fields and bands are present");
	if (!(idField && nameField && amountField && qtyField && noteField && header && detail)) return;

	MADBaselineAddStaticLabel(context, header, @"REPORT TITLE", 8, 2, 120, 16);
	MADBaselineAddStaticLabel(context, detail, @"ROW", 8, 2, 24, 14);
	MADBaselineAddElement(context, detail, MADBaselineDataField(context, idField), 36, 2, 24, 14);
	RptqDocumentElementLabelDataField *nameElement = MADBaselineDataField(context, nameField);
	MADBaselineAddElement(context, detail, nameElement, 64, 2, 70, 14);
	RptqDocumentElementLabelDataField *boldNameElement = MADBaselineDataField(context, nameField);
	boldNameElement.fontsize = 18.0;
	if (boldNameElement.textStyle != nil) boldNameElement.textStyle.bold = YES;
	MADBaselineAddElement(context, detail, boldNameElement, 140, 2, 70, 14);
	MADBaselineAddElement(context, detail, MADBaselineDataField(context, noteField), 220, 2, 70, 14);
	MADBaselineAddElement(context, detail, MADBaselineDataField(context, qtyField), 300, 2, 70, 14);
	MADBaselineAddElement(context, detail, MADBaselineDataField(context, amountField), 380, 2, 120, 14);

	NSError *error = nil;
	MAD_PASS([context save: &error], "the values layout saved: %s", [[error description] UTF8String]);
	[document invalidateQueryAndModelCaches];
	MAD_PASS(MADExporterRefreshDocument(document, &error), "the values document refreshed: %s",
			 [[error description] UTF8String]);

	NSData *rawData = MADBaselineExportData(document, [MADReportExporterJSON class], @"values-raw.json",
										 MADReportExportOptionsDeterministic);
	MAD_NEED(rawData != nil, @"the raw JSON export returned bytes");
	if (rawData == nil) return;
	NSString *rawText = [[NSString alloc] initWithData: rawData encoding: NSUTF8StringEncoding];
	NSDictionary *raw = [NSJSONSerialization JSONObjectWithData: rawData options: 0 error: NULL];
	MAD_NEED([raw isKindOfClass: [NSDictionary class]], @"the raw JSON export parses");
	if (![raw isKindOfClass: [NSDictionary class]]) return;
	NSString *idKey = MADBaselineColumnKeyForName(raw[@"columns"], @"id");
	NSString *nameKey = MADBaselineColumnKeyForName(raw[@"columns"], @"name");
	NSString *amountKey = MADBaselineColumnKeyForName(raw[@"columns"], @"amount");
	NSString *qtyKey = MADBaselineColumnKeyForName(raw[@"columns"], @"qty");
	NSString *noteKey = MADBaselineColumnKeyForName(raw[@"columns"], @"note");
	MAD_NEED(idKey && nameKey && amountKey && qtyKey && noteKey, @"the raw JSON columns are named");
	if (!(idKey && nameKey && amountKey && qtyKey && noteKey)) return;
	NSDictionary<NSString *, NSDictionary *> *rawByID = MADBaselineRawRowsByID(raw, idKey);
	MAD_PASS(rawByID.count == (NSUInteger)4, "the raw result has four rows");
	MAD_PASS_EQUAL(rawByID[@"2"][noteKey], @"", "raw empty string stays empty");
	MAD_PASS(rawByID[@"1"][noteKey] == [NSNull null], "raw NULL note stays null");
	MAD_PASS_EQUAL(rawByID[@"3"][nameKey], @"", "raw empty name stays empty");
	MAD_PASS(rawByID[@"4"][nameKey] == [NSNull null], "raw NULL name stays null");
	MAD_PASS(rawByID[@"4"][amountKey] == [NSNull null], "raw NULL decimal stays null");
	MAD_PASS_EQUAL([rawByID[@"1"][qtyKey] stringValue], @"0", "raw zero integer is zero");
	MAD_PASS_EQUAL([rawByID[@"3"][qtyKey] stringValue], @"7", "raw nonzero integer is seven");
	// The export spells an exact decimal with its declared scale in the JSON token;
	// NSJSONSerialization parses JSON numbers as doubles, so check the file text too.
	MAD_PASS([rawText rangeOfString: @"9007199254740992.01"].location != NSNotFound,
			 "the raw JSON token keeps every high-precision decimal digit");
	MAD_PASS([rawText rangeOfString: @"0.10"].location != NSNotFound,
			 "the raw JSON token keeps 0.10's declared scale");
	MAD_PASS([rawText rangeOfString: @"0.00"].location != NSNotFound,
			 "the raw JSON token keeps zero decimal text");

	NSDictionary *reportRoot = MADBaselineExportJSON(document, [MADReportExporterJSONReport class], @"values.report.json");
	MAD_NEED([reportRoot isKindOfClass: [NSDictionary class]], @"the json-report export returned an object");
	if (![reportRoot isKindOfClass: [NSDictionary class]]) return;
	NSArray<NSDictionary *> *lines = MADBaselineLines(reportRoot);
	NSMutableArray<NSArray<NSString *> *> *bodyRows = [NSMutableArray array];
	for (NSDictionary *page in reportRoot[@"report"][@"pages"]) {
		for (NSDictionary *section in page[@"sections"]) {
			if (![section[@"type"] isEqualToString: @"Body"]) continue;
			for (NSDictionary *row in section[@"rows"]) {
				NSArray *rowLines = [row[@"lines"] sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
					double ax = [a[@"frame"][0] doubleValue];
					double bx = [b[@"frame"][0] doubleValue];
					return ax < bx ? NSOrderedAscending : (ax > bx ? NSOrderedDescending : NSOrderedSame);
				}];
				NSMutableArray<NSString *> *texts = [NSMutableArray array];
				for (NSDictionary *line in rowLines) {
					if (![line[@"kind"] isEqualToString: @"LabelStatic"] &&
						![line[@"kind"] isEqualToString: @"LabelDynamic"]) continue;
					[texts addObject: MADBaselineLineText(line) ?: @""];
				}
				[bodyRows addObject: texts];
			}
		}
	}
	NSArray<NSArray<NSString *> *> *expectedRows = @[
		@[ @"ROW", @"1", @"Alpha", @"Alpha", @"", @"0", @"9007199254740992.01" ],
		@[ @"ROW", @"2", @"Alpha", @"Alpha", @"", @"0", @"0.10" ],
		@[ @"ROW", @"3", @"", @"", @"x", @"7", @"0.00" ],
		@[ @"ROW", @"4", @"", @"", @"x", @"0", @"" ],
	];
	MAD_PASS_EQUAL(bodyRows, expectedRows,
				   "literal, bound, repeated, NULL, empty, zero and exact-decimal text all render as expected");
	BOOL literalHeader = NO;
	for (NSDictionary *line in lines) {
		if ([line[@"kind"] isEqualToString: @"LabelStatic"] && [MADBaselineLineText(line) isEqualToString: @"REPORT TITLE"]) {
			literalHeader = YES;
			break;
		}
	}
	MAD_PASS(literalHeader, "the literal header label renders its text");

	// Style is independent of the resolved value: both name elements carry "Alpha",
	// while the second carries the bold/larger style on the definition and in HTML.
	MAD_PASS_EQUAL(nameElement.referencesQueryField, nameField, "the first name label keeps its field identity");
	MAD_PASS_EQUAL(boldNameElement.referencesQueryField, nameField, "the styled name label keeps the same field identity");
	MAD_PASS(boldNameElement.fontsize == 18.0 && boldNameElement.textStyle.bold, "the styled label keeps its style");
	NSData *htmlData = MADBaselineExportData(document, [MADReportExporterHTML class], @"values.html",
											 MADReportExportOptionsDeterministic);
	MAD_NEED(htmlData != nil, @"the values HTML export succeeded");
	if (htmlData == nil) return;
	NSString *htmlSource = [[NSString alloc] initWithData: htmlData encoding: NSUTF8StringEncoding];
	MAD_PASS([htmlSource rangeOfString: @"font-weight:bold"].location != NSNotFound,
			 "the styled label's bold style reaches HTML");
	MAD_PASS([htmlSource rangeOfString: @"font-size:18pt"].location != NSNotFound,
			 "the styled label's font size reaches HTML");
	NSUInteger alphaCount = 0;
	NSRange search = NSMakeRange(0, htmlSource.length);
	while (search.length > 0) {
		NSRange found = [htmlSource rangeOfString: @">Alpha<" options: 0 range: search];
		if (found.location == NSNotFound) break;
		alphaCount++;
		NSUInteger next = found.location + found.length;
		search = NSMakeRange(next, htmlSource.length - next);
	}
	MAD_PASS(alphaCount == (NSUInteger)4, "both name labels render Alpha on both repeated rows (%lu)", (unsigned long)alphaCount);

	NSData *reportAgain1 = MADBaselineExportData(document, [MADReportExporterJSONReport class],
												 @"repeat1.report.json", MADReportExportOptionsDeterministic);
	NSData *reportAgain2 = MADBaselineExportData(document, [MADReportExporterJSONReport class],
												 @"repeat2.report.json", MADReportExportOptionsDeterministic);
	MAD_PASS(reportAgain1 != nil && [reportAgain1 isEqualToData: reportAgain2],
			 "a repeated json-report export produces identical bytes");
	NSData *htmlAgain = MADBaselineExportData(document, [MADReportExporterHTML class],
											  @"values-again.html", MADReportExportOptionsDeterministic);
	MAD_PASS(htmlAgain != nil && [htmlAgain isEqualToData: htmlData],
			 "a repeated HTML export produces identical bytes");
	MAD_PASS(nameElement.referencesQueryField == nameField && boldNameElement.textStyle.bold,
			 "repeated exports leave the element definitions intact");
}

static NSUInteger MADBaselineCountOccurrences(NSString *haystack, NSString *needle) {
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

static void testElementBaselineSaveReopenAndUnsupportedPreservation(void) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *sourceURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"items.sqlite"]];
	MAD_PASS(MADCompositionCreateSource(sourceURL, @[
		@"CREATE TABLE items (id INTEGER, name TEXT);",
		@"INSERT INTO items VALUES (1, 'one');",
		@"INSERT INTO items VALUES (2, 'two');"]),
		"the reopen source is written");
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionDocument(@"Reopen.mad", sourceURL, @"items", @[@"id", @"name"], &errorDescription);
	MAD_NEED(document != nil, @"the reopen document opened");
	if (document == nil) return;

	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *nameField = query ? MADGroupedFieldNamed(query, @"name") : nil;
	RptqDocumentSection *detail = model.hasDetailSection;
	RptqDocumentSection *header = model.hasPageHeaderSection;
	MAD_NEED(nameField != nil && detail != nil && header != nil, @"the reopen layout bands exist");
	if (nameField == nil || detail == nil || header == nil) return;

	MADBaselineAddStaticLabel(context, header, @"KEEP HEADER", 8, 2, 120, 16);
	MADBaselineAddStaticLabel(context, detail, @"KEEP DETAIL", 8, 2, 120, 16);
	RptqDocumentElementLabelDataField *nameElement = MADBaselineDataField(context, nameField);
	nameElement.fontsize = 11.0;
	if (nameElement.textStyle != nil) nameElement.textStyle.bold = YES;
	MADBaselineAddElement(context, detail, nameElement, 140, 2, 80, 16);

	RptqDocumentElementFormula *formula = (RptqDocumentElementFormula *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementFormula class]) identifier:0];
	formula.type = MADPrintPageElementTypeFormula;
	formula.name = @"Margin";
	formula.source = @"amount * 2";
	formula.resultType = 11;
	MADBaselineAddElement(context, detail, formula, 8, 24, 80, 16);

	RptqDocumentElementLabelLink *link = (RptqDocumentElementLabelLink *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementLabelLink class]) identifier:0];
	link.type = MADPrintPageElementTypeLabelLink;
	link.text = @"Open report";
	link.url = @"https://example.invalid/report";
	MADBaselineAddElement(context, detail, link, 100, 24, 100, 16);

	NSError *error = nil;
	MAD_PASS([context save: &error], "the reopen layout saved: %s", [[error description] UTF8String]);
	[document invalidateQueryAndModelCaches];
	MAD_PASS(MADExporterRefreshDocument(document, &error), "the reopen document refreshed: %s",
			 [[error description] UTF8String]);

	NSURL *savedURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"Saved.mad"]];
	MAD_PASS([document writeToURL: savedURL reproducible: NO error: &error],
			 "the document writes a new archive: %s", [[error description] UTF8String]);
	MADHeadlessDocument *reopened = [MADHeadlessDocument documentWithContentsOfURL: savedURL error: &error];
	MAD_NEED(reopened != nil, @"the saved archive reopens");
	if (reopened == nil) return;
	MAD_PASS(MADExporterRefreshDocument(reopened, &error), "the reopened document refreshes: %s",
			 [[error description] UTF8String]);

	RptqDocumentElementFormula *reopenedFormula = nil;
	for (id object in [reopened.storeContext objectsForEntity: NSStringFromClass([RptqDocumentElementFormula class])]) {
		if ([object isKindOfClass: [RptqDocumentElementFormula class]]) {
			reopenedFormula = (RptqDocumentElementFormula *)object;
			break;
		}
	}
	RptqDocumentElementLabelLink *reopenedLink = nil;
	for (id object in [reopened.storeContext objectsForEntity: NSStringFromClass([RptqDocumentElementLabelLink class])]) {
		if ([object isKindOfClass: [RptqDocumentElementLabelLink class]]) {
			reopenedLink = (RptqDocumentElementLabelLink *)object;
			break;
		}
	}
	MAD_PASS(reopenedFormula != nil && [reopenedFormula.source isEqualToString: @"amount * 2"] &&
			 [reopenedFormula.name isEqualToString: @"Margin"],
			 "the unsupported formula's source and name survive save and reopen");
	MAD_PASS(reopenedLink != nil && [reopenedLink.text isEqualToString: @"Open report"] &&
			 [reopenedLink.url isEqualToString: @"https://example.invalid/report"],
			 "the unsupported label-link's text and url survive save and reopen");
	RptqDocumentElementLabelDataField *reopenedName = nil;
	for (id object in [reopened.storeContext objectsForEntity: NSStringFromClass([RptqDocumentElementLabelDataField class])]) {
		if ([object isKindOfClass: [RptqDocumentElementLabelDataField class]]) {
			RptqDocumentElementLabelDataField *candidate = (RptqDocumentElementLabelDataField *)object;
			if (candidate.fontsize == 11.0 && candidate.textStyle != nil && candidate.textStyle.bold) {
				reopenedName = candidate;
				break;
			}
		}
	}
	MAD_PASS(reopenedName != nil, "the bound label's style survives save and reopen");

	// The unsupported kinds have no drawing object; the page walk still carries their
	// definition lines without inventing text, and the supported labels render normally.
	MADDocumentObjectDataReference *pathFormula = [MADDocumentObjectDataReference newDocumentObjectDataReference:nil
																												  delegate:nil
																													  page:0
																													  item:formula
																													itemID:0];
	MADDocumentObjectDataReference *pathLink = [MADDocumentObjectDataReference newDocumentObjectDataReference:nil
																											   delegate:nil
																												   page:0
																												   item:link
																												 itemID:0];
	MAD_PASS([MADPrintPageElement newDocumentObject: pathFormula] == nil,
			 "the formula has no drawing object (unsupported render boundary)");
	MAD_PASS([MADPrintPageElement newDocumentObject: pathLink] == nil,
			 "the label-link has no drawing object (unsupported render boundary)");

	NSDictionary *root = MADBaselineExportJSON(reopened, [MADReportExporterJSONReport class], @"reopen.report.json");
	MAD_NEED([root isKindOfClass: [NSDictionary class]], @"the reopened report exports");
	if (![root isKindOfClass: [NSDictionary class]]) return;
	NSArray<NSDictionary *> *lines = MADBaselineLines(root);
	NSMutableArray<NSArray<NSString *> *> *bodyRows = [NSMutableArray array];
	BOOL sawFormula = NO, sawLink = NO;
	for (NSDictionary *page in root[@"report"][@"pages"]) {
		for (NSDictionary *section in page[@"sections"]) {
			if (![section[@"type"] isEqualToString: @"Body"]) continue;
			for (NSDictionary *row in section[@"rows"]) {
				NSArray *rowLines = [row[@"lines"] sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
					double ax = [a[@"frame"][0] doubleValue];
					double bx = [b[@"frame"][0] doubleValue];
					return ax < bx ? NSOrderedAscending : (ax > bx ? NSOrderedDescending : NSOrderedSame);
				}];
				NSMutableArray<NSString *> *texts = [NSMutableArray array];
				for (NSDictionary *line in rowLines) {
					NSString *kind = line[@"kind"];
					if ([kind isEqualToString: @"Formula"]) {
						sawFormula = YES;
						MAD_PASS(line[@"text"] == nil, "the unsupported formula line invents no text");
					} else if ([kind isEqualToString: @"LabelLink"]) {
						sawLink = YES;
						MAD_PASS(line[@"text"] == nil, "the unsupported label-link line invents no text");
					} else if ([kind isEqualToString: @"LabelStatic"] || [kind isEqualToString: @"LabelDynamic"]) {
						[texts addObject: MADBaselineLineText(line) ?: @""];
					}
				}
				if (texts.count > 0) [bodyRows addObject: texts];
			}
		}
	}
	MAD_PASS(sawFormula && sawLink, "the unsupported elements remain in the rendered structure");
	MAD_PASS_EQUAL(bodyRows, (@[
		@[ @"KEEP DETAIL", @"one" ],
		@[ @"KEEP DETAIL", @"two" ],
	]), "supported labels still render their saved values around preserved unsupported content");
	BOOL sawHeader = NO;
	for (NSDictionary *line in lines) {
		if ([line[@"kind"] isEqualToString: @"LabelStatic"] && [MADBaselineLineText(line) isEqualToString: @"KEEP HEADER"]) {
			sawHeader = YES;
		}
	}
	MAD_PASS(sawHeader, "the reopened page header renders its saved label");
}

static void testElementBaselineGroupedPaginationAndTotals(void) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *sourceURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"sales.sqlite"]];
	NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject:
		@"CREATE TABLE sales (id INTEGER, region TEXT, amount \"TEXT MAD_DECIMAL(38,2)\");"];
	[statements addObject: @"INSERT INTO sales VALUES (1, 'A', '12.50');"];
	for (int identifier = 2; identifier <= 39; identifier++) {
		[statements addObject: [NSString stringWithFormat: @"INSERT INTO sales VALUES (%d, 'A', '0.01');", identifier]];
	}
	[statements addObject: @"INSERT INTO sales VALUES (40, 'A', '0.05');"];
	NSArray<NSArray<NSString *> *> *bRows = @[
		@[ @"41", @"1.00" ], @[ @"42", @"2.00" ], @[ @"43", @"0.00" ], @[ @"44", @"3.50" ], @[ @"45", @"4.50" ],
	];
	for (NSArray<NSString *> *row in bRows) {
		[statements addObject: [NSString stringWithFormat: @"INSERT INTO sales VALUES (%@, 'B', '%@');", row[0], row[1]]];
	}
	MAD_PASS(MADCompositionCreateSource(sourceURL, statements), "the grouped pagination source is written");
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionDocument(@"Paged.mad", sourceURL, @"sales",
														   @[@"id", @"region", @"amount"], &errorDescription);
	MAD_NEED(document != nil, @"the grouped pagination document opened");
	if (document == nil) return;

	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *regionField = query ? MADGroupedFieldNamed(query, @"region") : nil;
	RptqQueryField *idField = query ? MADGroupedFieldNamed(query, @"id") : nil;
	RptqQueryField *amountField = query ? MADGroupedFieldNamed(query, @"amount") : nil;
	MAD_NEED(regionField && idField && amountField && model.hasDetailSection && model.hasReportFooterSection,
			 @"the grouped pagination fields and bands are present");
	if (!(regionField && idField && amountField && model.hasDetailSection && model.hasReportFooterSection)) return;

	RptqQueryGroup *group = MADGroupedAddGroup(context, query, regionField);
	RptqDocumentSection *groupHeader = MADGroupedAddBand(context, group, MADDocumentSectionTypeGroupHeader);
	RptqDocumentSection *groupFooter = MADGroupedAddBand(context, group, MADDocumentSectionTypeGroupFooter);
	RptqDocumentElementGroupKey *keyElement = (RptqDocumentElementGroupKey *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementGroupKey class]) identifier:0];
	keyElement.type = MADPrintPageElementTypeGroupKey;
	keyElement.groupNumber = 0;
	MADBaselineAddElement(context, groupHeader, keyElement, 8, 2, 120, 18);
	MADBaselineAddElement(context, groupFooter,
		MADGroupedAggregate(context, amountField, MTAggregateFunctionTypeSum, MTAggregateGroupByTypeSection, 0), 8, 2, 140, 18);
	MADBaselineAddElement(context, groupFooter,
		MADGroupedAggregate(context, amountField, MTAggregateFunctionTypeFirst, MTAggregateGroupByTypeSection, 0), 160, 2, 140, 18);
	MADBaselineAddElement(context, groupFooter,
		MADGroupedAggregate(context, amountField, MTAggregateFunctionTypeLast, MTAggregateGroupByTypeSection, 0), 300, 2, 140, 18);
	MADBaselineAddElement(context, model.hasReportFooterSection,
		MADGroupedAggregate(context, amountField, MTAggregateFunctionTypeSum, MTAggregateGroupByTypeReport, 0), 8, 2, 140, 18);
	MADBaselineAddStaticLabel(context, model.hasDetailSection, @"D", 220, 2, 24, 40);
	MADBaselineAddElement(context, model.hasDetailSection, MADBaselineDataField(context, idField), 8, 2, 40, 40);
	MADBaselineAddElement(context, model.hasDetailSection, MADBaselineDataField(context, amountField), 80, 2, 110, 40);
	[model.hasDetailSection setInterfaceHeight: 30.0];

	NSError *error = nil;
	MAD_PASS([context save: &error], "the grouped pagination layout saved: %s", [[error description] UTF8String]);
	[document invalidateQueryAndModelCaches];
	MAD_PASS(MADExporterRefreshDocument(document, &error), "the grouped pagination document refreshed: %s",
			 [[error description] UTF8String]);

	NSData *data = MADBaselineExportData(document, [MADReportExporterJSONReport class],
										 @"paged.report.json", MADReportExportOptionsDeterministic);
	MAD_NEED(data != nil, @"the grouped pagination json-report exported");
	if (data == nil) return;
	NSDictionary *root = [NSJSONSerialization JSONObjectWithData: data options: 0 error: NULL];
	MAD_NEED([root isKindOfClass: [NSDictionary class]], @"the grouped pagination report is JSON");
	if (![root isKindOfClass: [NSDictionary class]]) return;
	NSArray *pages = root[@"report"][@"pages"];
	MAD_PASS(pages.count >= (NSUInteger)2, "the grouped report paginates (%lu pages)", (unsigned long)pages.count);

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
					double ax = [a[@"frame"][0] doubleValue];
					double bx = [b[@"frame"][0] doubleValue];
					return ax < bx ? NSOrderedAscending : (ax > bx ? NSOrderedDescending : NSOrderedSame);
				}];
				if ([type isEqualToString: @"GroupHeader"]) {
					for (NSDictionary *line in rowLines) {
						if ([line[@"kind"] isEqualToString: @"GroupKey"]) {
							[headerKeys addObject: MADBaselineLineText(line) ?: @""];
							[headerPages addObject: @(pageIndex)];
						}
					}
				} else if ([type isEqualToString: @"GroupFooter"]) {
					NSMutableArray<NSString *> *texts = [NSMutableArray array];
					for (NSDictionary *line in rowLines) {
						if ([line[@"kind"] isEqualToString: @"Aggregate"]) {
							[texts addObject: MADBaselineLineText(line) ?: @""];
						}
					}
					if (texts.count > 0) [footerTotals addObject: texts];
				} else if ([type isEqualToString: @"ReportFooter"]) {
					NSMutableArray<NSString *> *texts = [NSMutableArray array];
					for (NSDictionary *line in rowLines) {
						if ([line[@"kind"] isEqualToString: @"Aggregate"]) {
							[texts addObject: MADBaselineLineText(line) ?: @""];
						}
					}
					if (texts.count > 0) [reportTotals addObject: texts];
				} else if ([type isEqualToString: @"Body"]) {
					NSMutableArray<NSString *> *texts = [NSMutableArray array];
					for (NSDictionary *line in rowLines) {
						if ([line[@"kind"] isEqualToString: @"LabelStatic"] ||
							[line[@"kind"] isEqualToString: @"LabelDynamic"]) {
							[texts addObject: MADBaselineLineText(line) ?: @""];
						}
					}
					if (texts.count > 0) {
						[detailRows addObject: texts];
						[detailPages addObject: @(pageIndex)];
					}
				}
			}
		}
		pageIndex++;
	}

	MAD_PASS_EQUAL(headerKeys, (@[ @"A", @"B" ]), "group headers render A then B once each");
	MAD_PASS(detailRows.count == (NSUInteger)45, "all 45 detail rows render (%lu)", (unsigned long)detailRows.count);
	MAD_PASS_EQUAL(detailRows.firstObject, (@[ @"1", @"12.50", @"D" ]), "the first detail row renders its id, amount and literal");
	MAD_PASS_EQUAL(detailRows.lastObject, (@[ @"45", @"4.50", @"D" ]), "the last detail row renders its id, amount and literal");
	NSMutableArray<NSString *> *expectedDetailIDs = [NSMutableArray array];
	NSMutableArray<NSString *> *expectedDetailAmounts = [NSMutableArray array];
	for (NSUInteger identifier = 1; identifier <= 45; identifier++) {
		[expectedDetailIDs addObject: [NSString stringWithFormat: @"%lu", (unsigned long)identifier]];
		if (identifier == 1) [expectedDetailAmounts addObject: @"12.50"];
		else if (identifier == 40) [expectedDetailAmounts addObject: @"0.05"];
		else if (identifier <= 39) [expectedDetailAmounts addObject: @"0.01"];
		else if (identifier == 41) [expectedDetailAmounts addObject: @"1.00"];
		else if (identifier == 42) [expectedDetailAmounts addObject: @"2.00"];
		else if (identifier == 43) [expectedDetailAmounts addObject: @"0.00"];
		else if (identifier == 44) [expectedDetailAmounts addObject: @"3.50"];
		else [expectedDetailAmounts addObject: @"4.50"];
	}
	NSMutableArray<NSString *> *actualDetailIDs = [NSMutableArray array];
	NSMutableArray<NSString *> *actualDetailAmounts = [NSMutableArray array];
	for (NSArray<NSString *> *texts in detailRows) {
		if (texts.count == 3) {
			[actualDetailIDs addObject: texts[0]];
			[actualDetailAmounts addObject: texts[1]];
		}
	}
	MAD_PASS_EQUAL(actualDetailIDs, expectedDetailIDs, "every detail id renders in group order");
	MAD_PASS_EQUAL(actualDetailAmounts, expectedDetailAmounts, "every detail decimal renders at its exact scale");

	// Group A spans a page boundary: its 40 detail rows appear on at least two pages,
	// while its header is emitted once before them.
	NSMutableSet<NSNumber *> *aPages = [NSMutableSet set];
	NSMutableSet<NSNumber *> *bPages = [NSMutableSet set];
	for (NSUInteger index = 0; index < detailRows.count; index++) {
		NSString *identifier = detailRows[index][0];
		if ([identifier integerValue] <= 40) [aPages addObject: detailPages[index]];
		else [bPages addObject: detailPages[index]];
	}
	MAD_PASS(aPages.count >= (NSUInteger)2, "group A's detail rows cross a page boundary (%lu pages)",
			 (unsigned long)aPages.count);
	MAD_PASS(headerKeys.count == (NSUInteger)2, "the crossing group header is not repeated on continuation pages");
	MAD_PASS(headerPages.count == 2 && [headerPages[0] integerValue] <= [[detailPages firstObject] integerValue] &&
			 [headerPages[1] integerValue] >= [[detailPages lastObject] integerValue] - 1,
			 "the group headers sit before their group's rows and the second begins after the first group");
	MAD_PASS_EQUAL(footerTotals, (@[
		@[ @"12.93", @"12.50", @"0.05" ],
		@[ @"11.00", @"1.00", @"4.50" ],
	]), "each group footer renders exact SUM, FIRST and LAST aggregates");
	MAD_PASS_EQUAL(reportTotals, (@[ @[ @"23.93" ] ]), "the report footer renders the exact sum of both groups");

	NSData *again = MADBaselineExportData(document, [MADReportExporterJSONReport class],
										  @"paged-again.report.json", MADReportExportOptionsDeterministic);
	MAD_PASS(again != nil && [again isEqualToData: data], "a repeated paginated export is byte-identical");
}

static BOOL MADBaselineRenameSQLiteTable(NSURL *url, NSString *from, NSString *to) {
	sqlite3 *handle = NULL;
	if (sqlite3_open_v2(url.path.UTF8String, &handle, SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK) {
		if (handle != NULL) sqlite3_close(handle);
		return NO;
	}
	NSString *sql = [NSString stringWithFormat: @"ALTER TABLE \"%@\" RENAME TO \"%@\";", from, to];
	char *message = NULL;
	int result = sqlite3_exec(handle, sql.UTF8String, NULL, NULL, &message);
	if (message != NULL) sqlite3_free(message);
	sqlite3_close(handle);
	return result == SQLITE_OK;
}

static void testElementBaselineNodeScopedDuplicateAliases(void) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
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
	MAD_NEED(document != nil, @"the duplicate-alias composition document opened");
	if (document == nil) return;

	// Both leaf tables are named `items` in their own source, so both query tables
	// have the alias `items0` in their separate node scopes.
	MAD_PASS(MADBaselineRenameSQLiteTable([NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"a.sqlite"]],
										   @"a", @"items"), "the first leaf table is renamed to the shared name");
	MAD_PASS(MADBaselineRenameSQLiteTable([NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"b.sqlite"]],
										   @"b", @"items"), "the second leaf table is renamed to the shared name");
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	RptqQuery *leafA = MADCompositionQueryNamed(model, @"a");
	RptqQuery *leafB = MADCompositionQueryNamed(model, @"b");
	MAD_NEED(leafA != nil && leafB != nil, @"the two leaf queries are present");
	if (leafA == nil || leafB == nil) return;
	for (RptqQuery *leaf in @[ leafA, leafB ]) {
		for (RptqQueryTable *table in leaf.hasQueryTables) {
			table.databaseSchemaTable.name = @"items";
		}
	}
	NSArray<RptqQuery *> *leafQueries = @[ leafA, leafB ];
	NSArray<NSString *> *leafLabels = @[ @"LEAF A", @"LEAF B" ];
	for (NSUInteger index = 0; index < leafQueries.count; index++) {
		RptqQuery *leaf = leafQueries[index];
		NSArray<RptqDocumentSection *> *sections = [RptqDocumentSection createStructuralSectionsForQuery: leaf
																		managedObjectContext: context];
		RptqDocumentSection *detail = nil;
		for (RptqDocumentSection *section in sections) {
			if (section.type == MADDocumentSectionTypeBody) { detail = section; break; }
		}
		MAD_NEED(detail != nil, @"the leaf has a detail band");
		if (detail == nil) return;
		MADBaselineAddStaticLabel(context, detail, leafLabels[index], 8, 20, 120, 16);
		RptqQueryField *value = MADGroupedFieldNamed(leaf, @"value");
		MAD_NEED(value != nil, @"the leaf value field is present");
		if (value == nil) return;
		MADBaselineAddElement(context, detail, MADBaselineDataField(context, value), 8, 2, 120, 14);
	}
	NSError *error = nil;
	MAD_PASS([context saveComposed: &error], "the duplicate-alias leaf layouts saved: %s",
			 [[error description] UTF8String]);
	[document invalidateQueryAndModelCaches];
	MAD_PASS(MADCompositionRunRefresh(document).errors.count == 0, "the duplicate-alias composition refreshed");
	MADDataResult *resultA = document.nodeResults[@(leafA.identifier)];
	MADDataResult *resultB = document.nodeResults[@(leafB.identifier)];
	MAD_NEED(resultA != nil && resultB != nil, @"both leaf node results exist");
	if (resultA == nil || resultB == nil) return;
	NSString *valueKeyA = nil, *valueKeyB = nil;
	for (NSString *key in resultA.columnKeys) {
		if ([key rangeOfString: @"value"].location != NSNotFound) valueKeyA = key;
	}
	for (NSString *key in resultB.columnKeys) {
		if ([key rangeOfString: @"value"].location != NSNotFound) valueKeyB = key;
	}
	MAD_PASS_EQUAL(valueKeyA, valueKeyB, "both node scopes use the same duplicate alias and field name");
	MAD_PASS([valueKeyA rangeOfString: @"items0"].location != NSNotFound,
			 "the duplicate alias is items0 in both node scopes");

	NSURL *urlA = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"leaf-a.html"]];
	NSURL *urlB = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"leaf-b.html"]];
	MADReportExporterHTML *exporter = [[MADReportExporterHTML alloc] init];
	error = nil;
	MAD_PASS([exporter exportDocument: document query: leafA toURL: urlA options: MADReportExportOptionsDeterministic error: &error],
			 "the first leaf HTML exports: %s", [[error description] UTF8String]);
	error = nil;
	MAD_PASS([exporter exportDocument: document query: leafB toURL: urlB options: MADReportExportOptionsDeterministic error: &error],
			 "the second leaf HTML exports: %s", [[error description] UTF8String]);
	NSString *htmlA = [NSString stringWithContentsOfURL: urlA encoding: NSUTF8StringEncoding error: NULL];
	NSString *htmlB = [NSString stringWithContentsOfURL: urlB encoding: NSUTF8StringEncoding error: NULL];
	MAD_NEED(htmlA != nil && htmlB != nil, @"both leaf HTML files read");
	if (htmlA == nil || htmlB == nil) return;
	MAD_PASS([htmlA rangeOfString: @"LEAF A"].location != NSNotFound &&
			 [htmlA rangeOfString: @">1111<"].location != NSNotFound &&
			 [htmlA rangeOfString: @">2222<"].location != NSNotFound,
			 "node A resolves its own items0.value values");
	MAD_PASS([htmlA rangeOfString: @"3333"].location == NSNotFound &&
			 [htmlA rangeOfString: @"4444"].location == NSNotFound,
			 "node A never reads node B's items0.value values");
	MAD_PASS([htmlB rangeOfString: @"LEAF B"].location != NSNotFound &&
			 [htmlB rangeOfString: @">3333<"].location != NSNotFound &&
			 [htmlB rangeOfString: @">4444<"].location != NSNotFound,
			 "node B resolves its own items0.value values");
	MAD_PASS([htmlB rangeOfString: @"1111"].location == NSNotFound &&
			 [htmlB rangeOfString: @"2222"].location == NSNotFound,
			 "node B never reads node A's items0.value values");
}

static NSData *MADBaselinePNGTransparent(void) {
	static NSData *data = nil;
	if (data == nil) {
		data = [[NSData alloc] initWithBase64EncodedString:
				@"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
												   options: 0];
	}
	return data;
}

static NSData *MADBaselinePNGRed(void) {
	static NSData *data = nil;
	if (data == nil) {
		data = [[NSData alloc] initWithBase64EncodedString:
				@"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR42mP4z8AAAAMBAQD3A0FDAAAAAElFTkSuQmCC"
												   options: 0];
	}
	return data;
}

static NSData *MADBaselinePNG64Pattern(void) {
	static NSData *data = nil;
	if (data == nil) {
		data = [[NSData alloc] initWithBase64EncodedString:
				@"iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAAcUlEQVR42u3XuwkAIAwFQHexcf9lbBzGAYxgIfjhQsoUuerxUvpgWinj5lrDDY9P3QMAAABcAbj/0dk9AAAAAMAOgCQGAAAA0AckMQAAAIA+IIkBAAAA9AFJDAAAAKAPSGIAAAAAfUASAwAAACwDnp4OSC9wxWVld2cAAAAASUVORK5CYII="
												   options: 0];
	}
	return data;
}

static NSData *MADBaselinePNG16Transparent(void) {
	static NSData *data = nil;
	if (data == nil) {
		data = [[NSData alloc] initWithBase64EncodedString:
				@"iVBORw0KGgoAAAANSUhEUgAAABAAAAAQCAYAAAAf8/9hAAAAUUlEQVR42mNgYGBYgIb/E8Do6hkW3NHQQMb/kbHy9evoeAEMDx4D/qNrQjNgARqGGwYNk2FhAK5AAmF8hg8jA3AGEghj0QhPdPCUOPAGUJKdAQAtAFlP37X/AAAAAElFTkSuQmCC"
												   options: 0];
	}
	return data;
}

static void testElementBaselineImagesReusePlacementAndMissingControl(void) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *sourceURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"items.sqlite"]];
	MAD_PASS(MADCompositionCreateSource(sourceURL, @[
		@"CREATE TABLE items (id INTEGER, name TEXT);",
		@"INSERT INTO items VALUES (1, 'one');",
		@"INSERT INTO items VALUES (2, 'two');",
		@"INSERT INTO items VALUES (3, 'three');"]),
		"the image workload source is written");
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionDocument(@"Images.mad", sourceURL, @"items", @[@"id", @"name"], &errorDescription);
	MAD_NEED(document != nil, @"the image document opened");
	if (document == nil) return;
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *nameField = query ? MADGroupedFieldNamed(query, @"name") : nil;
	RptqDocumentSection *header = model.hasPageHeaderSection;
	RptqDocumentSection *detail = model.hasDetailSection;
	MAD_NEED(nameField && header && detail, @"the image bands and field are present");
	if (!(nameField && header && detail)) return;

	NSData *pngA = MADBaselinePNGTransparent();
	NSData *pngB = MADBaselinePNGRed();
	MAD_PASS(pngA.length > 8 && pngB.length > 8 && ![pngA isEqualToData: pngB],
			 "the two fixture PNGs are valid, distinct byte streams");

	RptqDocumentElementImage *headerImage = (RptqDocumentElementImage *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementImage class]) identifier:0];
	headerImage.type = MADPrintPageElementTypeImage;
	headerImage.image = pngA;
	MADBaselineAddElement(context, header, headerImage, 8, 2, 20, 20);

	RptqDocumentElementImage *detailImageA = (RptqDocumentElementImage *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementImage class]) identifier:0];
	detailImageA.type = MADPrintPageElementTypeImage;
	detailImageA.image = pngA;
	MADBaselineAddElement(context, detail, detailImageA, 40, 2, 16, 16);

	RptqDocumentElementImage *detailImageB = (RptqDocumentElementImage *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementImage class]) identifier:0];
	detailImageB.type = MADPrintPageElementTypeImage;
	detailImageB.image = pngB;
	MADBaselineAddElement(context, detail, detailImageB, 60, 2, 16, 16);

	RptqDocumentElementImage *missingImage = (RptqDocumentElementImage *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementImage class]) identifier:0];
	missingImage.type = MADPrintPageElementTypeImage;
	MADBaselineAddElement(context, detail, missingImage, 80, 2, 16, 16);
	MADBaselineAddElement(context, detail, MADBaselineDataField(context, nameField), 120, 2, 80, 14);

	MADDocumentObjectDataReferenceImage *headerRef = (MADDocumentObjectDataReferenceImage *)
		[MADDocumentObjectDataReference newDocumentObjectDataReference:nil delegate:nil page:0 item:headerImage itemID:0];
	MADDocumentObjectDataReferenceImage *detailRef = (MADDocumentObjectDataReferenceImage *)
		[MADDocumentObjectDataReference newDocumentObjectDataReference:nil delegate:nil page:0 item:detailImageA itemID:0];
	MADDocumentObjectDataReferenceImage *distinctRef = (MADDocumentObjectDataReferenceImage *)
		[MADDocumentObjectDataReference newDocumentObjectDataReference:nil delegate:nil page:0 item:detailImageB itemID:0];
	MADDocumentObjectDataReferenceImage *missingRef = (MADDocumentObjectDataReferenceImage *)
		[MADDocumentObjectDataReference newDocumentObjectDataReference:nil delegate:nil page:0 item:missingImage itemID:0];
	MAD_PASS([headerRef.image isEqualToData: pngA] && [detailRef.image isEqualToData: pngA] &&
			 headerImage != detailImageA,
			 "the header and detail placements are separate elements with the same PNG bytes");
	MAD_PASS([distinctRef.image isEqualToData: pngB], "the distinct element carries the distinct PNG");
	MAD_PASS(missingRef.image == nil, "the missing-image control reads no picture");
	MADPrintPageElementImage *headerDrawing = (MADPrintPageElementImage *)[MADPrintPageElement newDocumentObject: headerRef];
	MADPrintPageElementImage *missingDrawing = (MADPrintPageElementImage *)[MADPrintPageElement newDocumentObject: missingRef];
	MAD_PASS([headerDrawing renderedImageData] != nil &&
			 [[headerDrawing renderedImageData] isEqualToData: pngA],
			 "the headless drawing object hands the stored PNG to the line seam");
	MAD_PASS(missingDrawing == nil || [missingDrawing renderedImageData] == nil,
			 "the missing-image control hands no image data to the line seam");

	NSError *error = nil;
	MAD_PASS([context save: &error], "the image layout saved: %s", [[error description] UTF8String]);
	[document invalidateQueryAndModelCaches];
	MAD_PASS(MADExporterRefreshDocument(document, &error), "the image document refreshed: %s",
			 [[error description] UTF8String]);

	// One operation-scoped store serves the walk: equal content decodes once and
	// is reused across header and detail placements, missing placeholders do not
	// decode and distinct bytes decode separately.
	MADReportPageBuilder *resourceBuilder = [MADReportPageBuilder builderForDocument: document];
	MAD_NEED(resourceBuilder.imageResourceStore.backend == MADImageResourceBackendCairo,
			 @"the headless page builder uses the Cairo resource backend");
	CGRect resourceTrim = [MADReportPageBuilder pageTrimBoxForDocument: document];
	NSUInteger resourcePages = 0;
	for (NSUInteger resourcePage = 0; resourcePage < document.reportFormatter.numberOfPages; resourcePage++) {
		NSError *pageError = nil;
		@autoreleasepool {
			MADReportPageRepresentation *built = [resourceBuilder buildPageAtIndex: resourcePage
																		inPageRect: resourceTrim
																			  draw: NULL
																			 error: &pageError];
			MAD_NEED(built != nil, @"the resource walk page builds");
			resourcePages++;
		}
	}
	MADImageResourceStore *resourceStore = resourceBuilder.imageResourceStore;
	MAD_PASS(resourceStore.decodeCount == 2 && resourceStore.missCount == 2,
			 "the two distinct PNG payloads decode once each");
	MAD_PASS(resourceStore.entryCount == 2 && resourceStore.evictionCount == 0,
			 "both distinct resources stay cached for the operation");
	MAD_PASS(resourceStore.retainedEncodedBytes == pngA.length + pngB.length,
			 "retained encoded bytes come from the immutable snapshots");
	MAD_PASS(resourceStore.retainedDecodedBytes > 0 && resourceStore.retainedMetadataBytes == 2 * MADImageResourceMetadataBytes,
			 "decoded pixels and metadata are accounted");
	MAD_PASS(resourceStore.hitCount == resourcePages + 4,
			 "every repeated placement reuses a validated resource without decoding (%lu hits)", (unsigned long)resourceStore.hitCount);

	NSDictionary *reportRoot = MADBaselineExportJSON(document, [MADReportExporterJSONReport class], @"images.report.json");
	MAD_NEED([reportRoot isKindOfClass: [NSDictionary class]], @"the image json-report exported");
	if (![reportRoot isKindOfClass: [NSDictionary class]]) return;
	NSArray *pages = reportRoot[@"report"][@"pages"];
	MAD_NEED(pages.count >= (NSUInteger)1, @"the image document has a page");
	if (pages.count == 0) return;
	NSUInteger pageCount = pages.count;
	NSUInteger imageTokens = 0;
	NSUInteger imageLines = 0;
	BOOL sawHeaderFrame = NO;
	BOOL sawMissingControl = NO;
	for (NSDictionary *page in pages) {
		for (NSDictionary *section in page[@"sections"]) {
			NSString *sectionType = section[@"type"];
			for (NSDictionary *row in section[@"rows"]) {
				NSArray *rowLines = [row[@"lines"] sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
					double ax = [a[@"frame"][0] doubleValue];
					double bx = [b[@"frame"][0] doubleValue];
					return ax < bx ? NSOrderedAscending : (ax > bx ? NSOrderedDescending : NSOrderedSame);
				}];
				for (NSDictionary *line in rowLines) {
					NSString *kind = line[@"kind"];
					if (![kind isEqualToString: @"Image"]) continue;
					imageLines++;
					if (line[@"image"] == [NSNull null] || line[@"image"] == nil) {
						if ([sectionType isEqualToString: @"Body"]) {
							sawMissingControl = YES;
						}
					} else {
						imageTokens++;
						if ([sectionType isEqualToString: @"PageHeader"]) {
							NSArray *frame = line[@"frame"];
							if (frame.count == 4 &&
								fabs([frame[0] doubleValue] - 9.0) < 0.001 &&
								fabs([frame[1] doubleValue] - 3.0) < 0.001 &&
								fabs([frame[2] doubleValue] - 20.0) < 0.001 &&
								fabs([frame[3] doubleValue] - 20.0) < 0.001) {
								sawHeaderFrame = YES;
							}
						}
					}
				}
			}
		}
	}
	MAD_PASS(imageLines == (NSUInteger)(pageCount + 3 * 3), "every placement produces an image line, including the missing control (%lu)",
			 (unsigned long)imageLines);
	MAD_PASS(imageTokens == (NSUInteger)(pageCount + 3 * 2), "only the present images carry image data (%lu tokens)",
			 (unsigned long)imageTokens);
	MAD_PASS(sawHeaderFrame, "the page-header image sits at its stored frame plus the trim origin");
	MAD_PASS(sawMissingControl, "the missing-image control renders without image data and without failing");

	NSData *htmlData = MADBaselineExportData(document, [MADReportExporterHTML class], @"images.html",
											 MADReportExportOptionsDeterministic);
	MAD_NEED(htmlData != nil, @"the image HTML export succeeded");
	if (htmlData == nil) return;
	NSString *html = [[NSString alloc] initWithData: htmlData encoding: NSUTF8StringEncoding];
	NSString *dataA = [[@"data:image/png;base64," stringByAppendingString:
						[pngA base64EncodedStringWithOptions:0]] copy];
	NSString *dataB = [[@"data:image/png;base64," stringByAppendingString:
						[pngB base64EncodedStringWithOptions:0]] copy];
	NSUInteger countA = MADBaselineCountOccurrences(html, dataA);
	NSUInteger countB = MADBaselineCountOccurrences(html, dataB);
	MAD_PASS(countA == (NSUInteger)(pageCount + 3), "the shared PNG appears in every header and detail row (%lu)", (unsigned long)countA);
	MAD_PASS(countB == (NSUInteger)3, "the distinct PNG appears in every detail row (%lu)", (unsigned long)countB);
	MAD_PASS(MADBaselineCountOccurrences(html, @"<img ") == countA + countB,
			 "the missing control emits no HTML image element");

	NSData *pdfData = MADBaselineExportData(document, [MADReportExporterPDF class], @"images.pdf",
											MADReportExportOptionsDeterministic);
	MAD_NEED(pdfData != nil && pdfData.length > 8, @"the image PDF export succeeded");
	if (pdfData != nil) {
		NSString *pdfText = [[NSString alloc] initWithData: pdfData encoding: NSISOLatin1StringEncoding];
		NSUInteger pdfPages = MADBaselineCountOccurrences(pdfText, @"/Type /Page ");
		MAD_PASS(pdfPages == pageCount, "the PDF page count matches the walk (%lu)", (unsigned long)pdfPages);
		MAD_PASS(MADBaselineCountOccurrences(pdfText, @"/Subtype /Image") == 3,
				 "the PDF embeds one shared image XObject per distinct payload (plus its soft mask), not one per placement");
		MAD_PASS([pdfText rangeOfString: @"/Subtype /Image"].location != NSNotFound,
				 "the PDF embeds the picture as an image XObject");
	}

	// Missing resource in isolation: a document whose only element has no image.
	NSString *isolatedName = [NSString stringWithFormat: @"Missing-%@.mad", [[NSUUID UUID] UUIDString]];
	MADHeadlessDocument *isolated = MADCompositionDocument(isolatedName, sourceURL, @"items", @[@"id"], &errorDescription);
	MAD_NEED(isolated != nil, @"the isolated missing-resource document opened");
	if (isolated != nil) {
		RptqDocument *isolatedModel = [RptqDocument newDocumentReadFromManagedObjectContext: isolated.storeContext];
		RptqDocumentSection *isolatedDetail = isolatedModel.hasDetailSection;
		RptqDocumentElementImage *isolatedImage = (RptqDocumentElementImage *)[isolated.storeContext insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementImage class]) identifier:0];
		isolatedImage.type = MADPrintPageElementTypeImage;
		MADBaselineAddElement(isolated.storeContext, isolatedDetail, isolatedImage, 8, 2, 16, 16);
		MAD_PASS([isolated.storeContext save: &error], "the isolated missing-image layout saves");
		[isolated invalidateQueryAndModelCaches];
		MAD_PASS(MADExporterRefreshDocument(isolated, &error), "the isolated missing-image document refreshes");
		NSDictionary *isolatedReport = MADBaselineExportJSON(isolated, [MADReportExporterJSONReport class],
															  @"isolated-missing.report.json");
		NSArray<NSDictionary *> *isolatedLines = MADBaselineLines(isolatedReport);
		NSUInteger isolatedImageLines = 0, isolatedImageTokens = 0;
		for (NSDictionary *line in isolatedLines) {
			if (![line[@"kind"] isEqualToString: @"Image"]) continue;
			isolatedImageLines++;
			if (line[@"image"] != nil && line[@"image"] != [NSNull null]) isolatedImageTokens++;
			MAD_PASS(line[@"text"] == nil, "a missing image line invents no text");
		}
		MAD_PASS(isolatedImageLines >= (NSUInteger)1 && isolatedImageTokens == (NSUInteger)0,
				 "a missing image line carries no image token (%lu lines, %lu tokens)",
				 (unsigned long)isolatedImageLines, (unsigned long)isolatedImageTokens);
		NSData *isolatedHTMLData = MADBaselineExportData(isolated, [MADReportExporterHTML class],
														  @"isolated-missing.html", MADReportExportOptionsDeterministic);
		NSString *isolatedHTML = [[NSString alloc] initWithData: isolatedHTMLData encoding: NSUTF8StringEncoding];
		MAD_PASS(isolatedHTML != nil && MADBaselineCountOccurrences(isolatedHTML, @"<img ") == (NSUInteger)0,
				 "a missing image emits no image element in HTML");
	}
}

static NSArray<NSString *> *MADImageManyRowStatements(NSUInteger rows) {
	return @[
		@"CREATE TABLE items (id INTEGER, region TEXT, name TEXT);",
		[NSString stringWithFormat:
		 @"WITH RECURSIVE cnt(x) AS (SELECT 1 UNION ALL SELECT x+1 FROM cnt WHERE x<%lu) "
		 @"INSERT INTO items(id, region, name) SELECT x, CASE WHEN x%%2=0 THEN 'North' ELSE 'South' END, "
		 @"printf('Item %%05d', x) FROM cnt;", (unsigned long)rows]
	];
}

static void testImageMixedSectionsOverlapTransparencyAndPages(void) {
	NSData *png64 = MADBaselinePNG64Pattern();
	NSData *transparent = MADBaselinePNG16Transparent();
	NSData *red = MADBaselinePNGRed();
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *sourceURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"items.sqlite"]];
	MAD_PASS(MADCompositionCreateSource(sourceURL, MADImageManyRowStatements(120)),
			 "the mixed image source is written");
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionDocument(@"MixedImages.mad", sourceURL, @"items",
														   @[@"id", @"region", @"name"], &errorDescription);
	MAD_NEED(document != nil, @"the mixed image document opened");
	if (document == nil) return;
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *region = query ? MADGroupedFieldNamed(query, @"region") : nil;
	RptqDocumentSection *header = model.hasPageHeaderSection;
	RptqDocumentSection *detail = model.hasDetailSection;
	RptqDocumentSection *reportFooter = model.hasReportFooterSection;
	MAD_NEED(region && header && detail && reportFooter, @"the mixed bands and group field exist");
	if (!(region && header && detail && reportFooter)) return;
	RptqQueryGroup *group = MADGroupedAddGroup(context, query, region);
	RptqDocumentSection *groupHeader = MADGroupedAddBand(context, group, MADDocumentSectionTypeGroupHeader);
	RptqDocumentSection *groupFooter = MADGroupedAddBand(context, group, MADDocumentSectionTypeGroupFooter);
	MAD_NEED(groupHeader != nil && groupFooter != nil, @"the group bands are created");
	if (groupHeader == nil || groupFooter == nil) return;

	RptqDocumentElementImage *headerImage = (RptqDocumentElementImage *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementImage class]) identifier:0];
	headerImage.type = MADPrintPageElementTypeImage;
	[headerImage setPngData: png64];
	MADBaselineAddElement(context, header, headerImage, 8, 2, 20, 20);

	RptqDocumentElementImage *groupImage = (RptqDocumentElementImage *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementImage class]) identifier:0];
	groupImage.type = MADPrintPageElementTypeImage;
	[groupImage setPngData: png64];
	MADGroupedAddElement(context, groupHeader, groupImage, 8, 2);
	[groupImage setSizeWidth:20.0f height:20.0f];

	RptqDocumentElementImage *detailPattern = (RptqDocumentElementImage *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementImage class]) identifier:0];
	detailPattern.type = MADPrintPageElementTypeImage;
	[detailPattern setPngData: png64];
	MADBaselineAddElement(context, detail, detailPattern, 40, 2, 20, 20);

	// Two different images at the same location: overlap is a legitimate layout.
	RptqDocumentElementImage *detailOverlap = (RptqDocumentElementImage *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementImage class]) identifier:0];
	detailOverlap.type = MADPrintPageElementTypeImage;
	[detailOverlap setPngData: transparent];
	MADBaselineAddElement(context, detail, detailOverlap, 40, 2, 20, 20);

	RptqDocumentElementImage *footerImage = (RptqDocumentElementImage *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementImage class]) identifier:0];
	footerImage.type = MADPrintPageElementTypeImage;
	[footerImage setPngData: red];
	MADBaselineAddElement(context, reportFooter, footerImage, 8, 2, 16, 16);

	NSError *error = nil;
	MAD_PASS([context save:&error], "the mixed image layout saved: %s", [[error description] UTF8String]);
	[document invalidateQueryAndModelCaches];
	MAD_PASS(MADExporterRefreshDocument(document, &error), "the mixed image document refreshed: %s",
			 [[error description] UTF8String]);
	[MADReportPageBuilder prepareDocumentForRender: document];
	MAD_PASS(document.reportFormatter.numberOfPages > 1, "the mixed image report spans multiple pages");

	NSDictionary *reportRoot = MADBaselineExportJSON(document, [MADReportExporterJSONReport class],
													  @"mixed-images.report.json");
	MAD_NEED([reportRoot isKindOfClass:[NSDictionary class]], @"the mixed image json-report exported");
	if (![reportRoot isKindOfClass:[NSDictionary class]]) return;
	NSArray *pages = reportRoot[@"report"][@"pages"];
	NSUInteger pageCount = pages.count;
	NSUInteger imageLines = 0, imageTokens = 0, headerImages = 0, groupImages = 0;
	NSUInteger detailImages = 0, footerImages = 0, overlapFrames = 0;
	for (NSDictionary *page in pages) {
		for (NSDictionary *section in page[@"sections"]) {
			NSString *sectionType = section[@"type"];
			for (NSDictionary *row in section[@"rows"]) {
				NSMutableArray<NSDictionary *> *rowImages = [NSMutableArray array];
				for (NSDictionary *line in row[@"lines"]) {
					if (![line[@"kind"] isEqualToString:@"Image"]) continue;
					imageLines++;
					if (line[@"image"] != nil && line[@"image"] != [NSNull null]) imageTokens++;
					[rowImages addObject: line];
					if ([sectionType isEqualToString:@"PageHeader"]) headerImages++;
					else if ([sectionType isEqualToString:@"GroupHeader"]) groupImages++;
					else if ([sectionType isEqualToString:@"Body"]) detailImages++;
					else if ([sectionType isEqualToString:@"ReportFooter"]) footerImages++;
					else MAD_PASS(NO, "unexpected image section %s", [sectionType UTF8String]);
				}
				if (rowImages.count == 2) {
					NSArray *a = rowImages[0][@"frame"];
					NSArray *b = rowImages[1][@"frame"];
					if ([a isEqualToArray:b]) overlapFrames++;
				}
			}
		}
	}
	MAD_PASS(headerImages == pageCount, "the logo appears once per page header (%lu)", (unsigned long)headerImages);
	MAD_PASS(groupImages == (NSUInteger)2, "the group header logo appears once per group (%lu)", (unsigned long)groupImages);
	MAD_PASS(detailImages == (NSUInteger)(120 * 2), "detail overlap emits both image lines per row (%lu)", (unsigned long)detailImages);
	MAD_PASS(footerImages == (NSUInteger)1, "the report footer image appears once (%lu)", (unsigned long)footerImages);
	MAD_PASS(overlapFrames == (NSUInteger)120, "both overlapping images keep the same frame (%lu)", (unsigned long)overlapFrames);
	MAD_PASS(imageLines == (NSUInteger)(pageCount + 2 + 120 * 2 + 1) && imageTokens == imageLines,
			 "every mixed image line carries validated image data (%lu/%lu)", (unsigned long)imageTokens, (unsigned long)imageLines);

	NSData *htmlData = MADBaselineExportData(document, [MADReportExporterHTML class], @"mixed-images.html",
											 MADReportExportOptionsDeterministic);
	MAD_NEED(htmlData != nil, @"the mixed image HTML exported");
	if (htmlData != nil) {
		NSString *html = [[NSString alloc] initWithData: htmlData encoding: NSUTF8StringEncoding];
		NSString *dataPattern = [@"data:image/png;base64," stringByAppendingString:
								 [png64 base64EncodedStringWithOptions:0]];
		NSString *dataTransparent = [@"data:image/png;base64," stringByAppendingString:
									 [transparent base64EncodedStringWithOptions:0]];
		NSString *dataRed = [@"data:image/png;base64," stringByAppendingString:
							 [red base64EncodedStringWithOptions:0]];
		MAD_PASS(MADBaselineCountOccurrences(html, dataPattern) == pageCount + 2 + 120,
				 "the shared header/group/detail logo repeats from one resource (%lu)",
				 (unsigned long)MADBaselineCountOccurrences(html, dataPattern));
		MAD_PASS(MADBaselineCountOccurrences(html, dataTransparent) == 120,
				 "the transparent overlap image appears in every detail row");
		MAD_PASS(MADBaselineCountOccurrences(html, dataRed) == 1,
				 "the report footer image appears once");
	}

	NSData *pdfData = MADBaselineExportData(document, [MADReportExporterPDF class], @"mixed-images.pdf",
											MADReportExportOptionsDeterministic);
	MAD_NEED(pdfData != nil && pdfData.length > 8, @"the mixed image PDF exported");
	if (pdfData != nil) {
		NSString *pdfText = [[NSString alloc] initWithData: pdfData encoding: NSISOLatin1StringEncoding];
		NSUInteger pdfPages = MADBaselineCountOccurrences(pdfText, @"/Type /Page ");
		MAD_PASS(pdfPages == pageCount, "the mixed PDF has the report's pages (%lu)", (unsigned long)pdfPages);
		NSUInteger imageObjects = MADBaselineCountOccurrences(pdfText, @"/Subtype /Image");
		// Three distinct payloads; the transparent PNG needs one soft-mask image too.
		MAD_PASS(imageObjects == (NSUInteger)4,
				 "the mixed PDF embeds one resource per distinct payload (+mask), not per placement (%lu)",
				 (unsigned long)imageObjects);
	}

	// Save/reopen preserves the mixed definition and re-exports the reviewed result.
	NSURL *savedURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"MixedImagesSaved.mad"]];
	MAD_PASS([document writeToURL: savedURL reproducible: NO error: &error],
			 "the mixed image document writes: %s", [[error description] UTF8String]);
	MADHeadlessDocument *reopened = [MADHeadlessDocument documentWithContentsOfURL: savedURL error: &error];
	MAD_NEED(reopened != nil, @"the mixed image document reopens");
	if (reopened != nil) {
		[reopened invalidateQueryAndModelCaches];
		MAD_PASS(MADExporterRefreshDocument(reopened, &error), "the reopened mixed document refreshes: %s",
				 [[error description] UTF8String]);
		NSDictionary *reopenedRoot = MADBaselineExportJSON(reopened, [MADReportExporterJSONReport class],
														   @"mixed-images-reopened.report.json");
		MAD_NEED([reopenedRoot isKindOfClass:[NSDictionary class]], @"the reopened mixed json-report exported");
		if ([reopenedRoot isKindOfClass:[NSDictionary class]]) {
			NSArray *reopenedPages = reopenedRoot[@"report"][@"pages"];
			NSUInteger reopenedImages = 0;
			for (NSDictionary *page in reopenedPages)
				for (NSDictionary *section in page[@"sections"])
					for (NSDictionary *row in section[@"rows"])
						for (NSDictionary *line in row[@"lines"])
							if ([line[@"kind"] isEqualToString:@"Image"]) reopenedImages++;
			MAD_PASS(reopenedPages.count == pageCount && reopenedImages == imageLines,
					 "the reopened mixed document re-renders the same pages and image placements");
		}
	}
}

static void testImageDecodeFailureAfterGoodRowsPreservesDestination(void) {
	NSData *png64 = MADBaselinePNG64Pattern();
	NSData *truncated = [png64 subdataWithRange: NSMakeRange(0, png64.length / 2)];
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *sourceURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"items.sqlite"]];
	MAD_PASS(MADCompositionCreateSource(sourceURL, MADImageManyRowStatements(120)),
			 "the failure source is written");
	NSString *errorDescription = nil;
	MADHeadlessDocument *document = MADCompositionDocument(@"ImageFailure.mad", sourceURL, @"items",
														   @[@"id", @"name"], &errorDescription);
	MAD_NEED(document != nil, @"the failure document opened");
	if (document == nil) return;
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	RptqDocumentSection *header = model.hasPageHeaderSection;
	RptqDocumentSection *detail = model.hasDetailSection;
	RptqDocumentSection *reportFooter = model.hasReportFooterSection;
	MAD_NEED(header && detail && reportFooter, @"the failure bands exist");
	if (!(header && detail && reportFooter)) return;
	RptqDocumentElementImage *goodHeader = (RptqDocumentElementImage *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementImage class]) identifier:0];
	goodHeader.type = MADPrintPageElementTypeImage;
	[goodHeader setPngData: png64];
	MADBaselineAddElement(context, header, goodHeader, 8, 2, 20, 20);
	RptqDocumentElementImage *goodDetail = (RptqDocumentElementImage *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementImage class]) identifier:0];
	goodDetail.type = MADPrintPageElementTypeImage;
	[goodDetail setPngData: png64];
	MADBaselineAddElement(context, detail, goodDetail, 40, 2, 20, 20);
	RptqDocumentElementImage *badFooter = (RptqDocumentElementImage *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementImage class]) identifier:0];
	badFooter.type = MADPrintPageElementTypeImage;
	[badFooter setPngData: truncated];
	MADBaselineAddElement(context, reportFooter, badFooter, 8, 2, 20, 20);

	NSError *error = nil;
	MAD_PASS([context save: &error], "the failure layout saved: %s", [[error description] UTF8String]);
	[document invalidateQueryAndModelCaches];
	MAD_PASS(MADExporterRefreshDocument(document, &error), "the failure document refreshed: %s",
			 [[error description] UTF8String]);
	[MADReportPageBuilder prepareDocumentForRender: document];
	NSUInteger pages = document.reportFormatter.numberOfPages;
	MAD_PASS(pages > 1, "the failure document spans pages after good rows (%lu)", (unsigned long)pages);
	NSString *reviewedGeneration = document.currentResult.identifier;

	NSArray<NSString *> *formats = @[ @"json-report", @"html", @"html-flow", @"pdf" ];
	NSData *sentinel = [@"existing destination" dataUsingEncoding: NSUTF8StringEncoding];
	for (NSString *format in formats) {
		NSString *dir = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
		[[NSFileManager defaultManager] createDirectoryAtPath: dir withIntermediateDirectories: YES attributes: NULL error: NULL];
		NSURL *url = [NSURL fileURLWithPath: [dir stringByAppendingPathComponent:
			[NSString stringWithFormat: @"existing.%@", format]]];
		MAD_PASS([sentinel writeToURL: url atomically: YES], "the %s sentinel destination is written", [format UTF8String]);
		Class <MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: format];
		MAD_PASS(exporterClass != Nil, "the %s exporter is registered", [format UTF8String]);
		if (exporterClass == Nil) continue;
		id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
		NSError *renderError = nil;
		BOOL exported = [exporter exportDocument: document toURL: url options: MADReportExportOptionsNone error: &renderError];
		MAD_PASS(!exported, "%s rejects a truncated image after good rows", [format UTF8String]);
		MAD_PASS_EQUAL(renderError.domain, MADReportRenderErrorDomain, "%s uses the render domain", [format UTF8String]);
		MAD_PASS(renderError.code == MADReportRenderErrorPageBuildFailed,
				 "%s reports a page build failure", [format UTF8String]);
		MAD_PASS_EQUAL(renderError.userInfo[MADReportRenderOperationErrorKey], @"image",
					   "%s names the image operation", [format UTF8String]);
		MAD_PASS_EQUAL(renderError.userInfo[MADReportRenderElementIdentifierErrorKey],
					   @(badFooter.identifier), "%s names the failing element", [format UTF8String]);
		MAD_PASS_EQUAL(renderError.userInfo[MADReportRenderPageIndexErrorKey],
					   @(pages - 1), "%s names the last page where the footer draws", [format UTF8String]);
		NSError *underlying = renderError.userInfo[NSUnderlyingErrorKey];
		MAD_PASS_EQUAL(underlying.domain, MADImageResourceErrorDomain,
					   "%s preserves the decoder error domain", [format UTF8String]);
		MAD_PASS(renderError.localizedFailureReason.length > 0,
				 "%s preserves a readable underlying reason", [format UTF8String]);
		MAD_PASS_EQUAL([NSData dataWithContentsOfURL: url], sentinel,
					   "%s leaves the existing destination byte-for-byte unchanged", [format UTF8String]);
		NSArray<NSString *> *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath: dir error: NULL];
		for (NSString *name in files) {
			MAD_PASS(![name hasPrefix:@".mad-export-"] && ![name hasPrefix:@".mad-pdf-"],
					 "%s left no staging file %s", [format UTF8String], [name UTF8String]);
		}
		MAD_PASS_EQUAL(document.currentResult.identifier, reviewedGeneration,
					   "%s keeps the reviewed generation", [format UTF8String]);
		MAD_PASS(document.currentResult.numberOfRows == 120,
				 "%s does not invalidate the refreshed result", [format UTF8String]);
	}

	// Raw data exports do not render pictures and stay valid with the bad footer.
	NSData *rawJSON = MADBaselineExportData(document, [MADReportExporterJSON class], @"failure-raw.json",
										   MADReportExportOptionsDeterministic);
	NSDictionary *rawRoot = rawJSON != nil ? [NSJSONSerialization JSONObjectWithData: rawJSON options: 0 error: NULL] : nil;
	MAD_PASS([rawRoot isKindOfClass: [NSDictionary class]] &&
			 [rawRoot[@"query"][@"rowCount"] integerValue] == 120,
			 "raw JSON data export succeeds with a bad image in the render layout");
	NSData *rawCSV = MADBaselineExportData(document, [MADReportExporterCSV class], @"failure-raw.csv",
										   MADReportExportOptionsDeterministic);
	MAD_PASS(rawCSV != nil && rawCSV.length > 0, "raw CSV data export succeeds with a bad image in the layout");

	// A corrected image makes a subsequent export succeed and replace the destination.
	NSString *retryDir = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: retryDir withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *retryURL = [NSURL fileURLWithPath: [retryDir stringByAppendingPathComponent: @"retry.html"]];
	MAD_PASS([sentinel writeToURL: retryURL atomically: YES], "the retry sentinel destination is written");
	[badFooter setPngData: png64];
	NSError *retryError = nil;
	MADReportExporterHTML *retryExporter = [[MADReportExporterHTML alloc] init];
	MAD_PASS([retryExporter exportDocument: document toURL: retryURL options: MADReportExportOptionsNone error: &retryError],
			 "a subsequent export succeeds after the image is fixed: %s",
			 retryError != nil ? [[retryError description] UTF8String] : "ok");
	NSData *retryData = [NSData dataWithContentsOfURL: retryURL];
	NSString *retryHTML = retryData != nil ? [[NSString alloc] initWithData: retryData encoding: NSUTF8StringEncoding] : nil;
	MAD_PASS(retryHTML != nil &&
			 [retryHTML rangeOfString: [@"data:image/png;base64," stringByAppendingString:
										[png64 base64EncodedStringWithOptions:0]]].location != NSNotFound,
			 "the successful retry publishes the corrected image");
	NSArray *retryFiles = [[NSFileManager defaultManager] contentsOfDirectoryAtPath: retryDir error: NULL];
	for (NSString *name in retryFiles) {
		MAD_PASS(![name hasPrefix:@".mad-export-"] && ![name hasPrefix:@".mad-pdf-"],
				 "the successful retry leaves no staging file %s", [name UTF8String]);
	}
}

static MADHeadlessDocument *MADImageConcurrentDocument(NSString *name, NSData *png, NSString **outError,
													   RptqDocumentElementImage **outImage) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *sourceURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"items.sqlite"]];
	if (!MADCompositionCreateSource(sourceURL, @[
		@"CREATE TABLE items (id INTEGER, name TEXT);",
		@"INSERT INTO items VALUES (1, 'one');",
		@"INSERT INTO items VALUES (2, 'two');"])) {
		if (outError) *outError = @"source";
		return nil;
	}
	MADHeadlessDocument *document = MADCompositionDocument(name, sourceURL, @"items", @[@"id", @"name"], outError);
	if (document == nil) return nil;
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	RptqDocumentSection *header = model.hasPageHeaderSection;
	if (header == nil) {
		if (outError) *outError = @"header";
		return nil;
	}
	RptqDocumentElementImage *image = (RptqDocumentElementImage *)[context insertObjectForEntity:
		NSStringFromClass([RptqDocumentElementImage class]) identifier:0];
	image.type = MADPrintPageElementTypeImage;
	[image setPngData: png];
	MADBaselineAddElement(context, header, image, 8, 2, 20, 20);
	NSError *error = nil;
	if (![context save: &error]) {
		if (outError) *outError = error.description ?: @"save";
		return nil;
	}
	[document invalidateQueryAndModelCaches];
	if (!MADExporterRefreshDocument(document, &error)) {
		if (outError) *outError = error.description ?: @"refresh";
		return nil;
	}
	if (outImage != NULL) *outImage = image;
	return document;
}

static void testPDFMissingCairoSurfaceFailsStructuredAndPreservesDestination(void) {
	NSData *png = MADBaselinePNGRed();
	NSString *errorDescription = nil;
	RptqDocumentElementImage *image = nil;
	MADHeadlessDocument *document = MADImageConcurrentDocument(@"MissingSurface.mad", png, &errorDescription, &image);
	MAD_NEED(document != nil && image != nil, @"the missing-surface document opened");
	if (document == nil || image == nil) return;
	NSUInteger pageCount = document.reportFormatter.numberOfPages;
	[MADReportPageBuilder prepareDocumentForRender: document];
	pageCount = document.reportFormatter.numberOfPages;
	MAD_PASS(pageCount > 0, "the missing-surface document has a page");
	NSString *reviewedGeneration = document.currentResult.identifier;
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"existing.pdf"]];
	NSData *sentinel = [@"existing pdf destination bytes" dataUsingEncoding: NSUTF8StringEncoding];
	MAD_PASS([sentinel writeToURL: url atomically: YES], "the PDF sentinel destination is written");

	MADReportPageBuilder *mismatched = [MADReportPageBuilder builderForDocument: document];
	[mismatched setImageResourceBackend: MADImageResourceBackendValidationOnly];
	NSError *error = nil;
	BOOL exported = [MADReportExporterPDFCairo writeDocument: document
													   toURL: url
													 options: MADReportExportOptionsDeterministic
												 pageBuilder: mismatched
													   error: &error];
	MAD_PASS(!exported, "PDF export refuses a present image resource with no Cairo surface instead of publishing silently");
	if (!exported) {
		MAD_PASS_EQUAL(error.domain, MADReportRenderErrorDomain, "the missing-surface error uses the render domain");
		MAD_PASS(error.code == MADReportRenderErrorPageBuildFailed, "the missing-surface error is a page-build failure");
		MAD_PASS_EQUAL(error.userInfo[MADReportRenderOperationErrorKey], @"image", "the error names the image operation");
		MAD_PASS_EQUAL(error.userInfo[MADReportRenderElementIdentifierErrorKey], @(image.identifier),
					   "the error names the offending image element");
		MAD_PASS(error.userInfo[MADReportRenderPageIndexErrorKey] != nil, "the error names the page index");
		NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
		MAD_PASS_EQUAL(underlying.domain, MADImageResourceErrorDomain, "the error preserves the resource error domain");
		MAD_PASS(underlying.code == MADImageResourceErrorResourceUnavailable,
				 "the error preserves the missing-surface resource code");
		MAD_PASS(error.localizedFailureReason.length > 0, "the error carries a readable failure reason");
	}
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL: url], sentinel,
				   "the failed missing-surface export leaves the destination byte-for-byte unchanged");
	for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath: directory error: NULL]) {
		MAD_PASS(![name hasPrefix:@".mad-pdf-"] && ![name hasPrefix:@".mad-export-"],
				 "no staging file remains after the missing-surface failure: %s", name.UTF8String);
	}
	MAD_PASS_EQUAL(document.currentResult.identifier, reviewedGeneration,
				   "the reviewed generation survives the missing-surface failure");

	// A real blank placeholder remains blank and exports successfully through the same seam.
	NSString *placeholderDescription = nil;
	MADHeadlessDocument *placeholder = MADImageConcurrentDocument(@"BlankPlaceholder.mad", [NSData data],
																	&placeholderDescription, NULL);
	MAD_NEED(placeholder != nil, @"the blank-placeholder document opened");
	if (placeholder != nil) {
		NSURL *placeholderURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"placeholder.pdf"]];
		MADReportPageBuilder *placeholderBuilder = [MADReportPageBuilder builderForDocument: placeholder];
		[placeholderBuilder setImageResourceBackend: MADImageResourceBackendValidationOnly];
		NSError *placeholderError = nil;
		MAD_PASS([MADReportExporterPDFCairo writeDocument: placeholder toURL: placeholderURL
												 options: MADReportExportOptionsDeterministic
											 pageBuilder: placeholderBuilder error: &placeholderError],
				 "a blank image placeholder still exports: %s",
				 placeholderError != nil ? [[placeholderError description] UTF8String] : "ok");
		NSData *placeholderPDF = [NSData dataWithContentsOfFile: placeholderURL.path];
		MAD_PASS(placeholderPDF.length > 8, "the blank-placeholder PDF was published");
	}

	// The normal Cairo export path still succeeds and replaces the sentinel.
	NSError *retryError = nil;
	MAD_PASS([MADReportExporterPDFCairo writeDocument: document toURL: url
											  options: MADReportExportOptionsDeterministic error: &retryError],
			 "a subsequent normal PDF export succeeds: %s",
			 retryError != nil ? [[retryError description] UTF8String] : "ok");
	NSData *retryPDF = [NSData dataWithContentsOfURL: url];
	NSString *retryPDFText = retryPDF != nil
		? [[NSString alloc] initWithData: retryPDF encoding: NSISOLatin1StringEncoding] : nil;
	MAD_PASS(retryPDF.length > 8 && [retryPDFText hasPrefix: @"%PDF-"] &&
			 [retryPDFText rangeOfString: @"/Subtype /Image"].location != NSNotFound,
			 "the retry publishes a complete PDF containing the image resource");
	MAD_PASS_EQUAL(document.currentResult.identifier, reviewedGeneration,
				   "the reviewed generation still matches after the successful retry");
}

static void testConcurrentImageExportsStayIndependentAndRejectStaleBytes(void) {
	NSData *transparent = MADBaselinePNG16Transparent();
	NSData *red = MADBaselinePNGRed();
	NSData *bad = [transparent subdataWithRange: NSMakeRange(0, transparent.length / 2)];
	NSString *errorDescription = nil;
	RptqDocumentElementImage *imageA = nil;
	MADHeadlessDocument *docA = MADImageConcurrentDocument(@"ConcurrentA.mad", transparent, &errorDescription, &imageA);
	MADHeadlessDocument *docB = MADImageConcurrentDocument(@"ConcurrentB.mad", red, &errorDescription, NULL);
	MADHeadlessDocument *docC = MADImageConcurrentDocument(@"ConcurrentC.mad", bad, &errorDescription, NULL);
	MAD_NEED(docA && docB && docC, @"the concurrent documents opened");
	if (!(docA && docB && docC)) return;
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *urlA = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"a.html"]];
	NSURL *urlB = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"b.html"]];
	NSURL *urlC = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"c.html"]];
	__block BOOL okA = NO, okB = NO, okC = YES;
	__block NSError *errorA = nil, *errorB = nil, *errorC = nil;
	dispatch_apply(3, dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^(size_t index) {
		@autoreleasepool {
			MADReportExporterHTML *exporter = [[MADReportExporterHTML alloc] init];
			if (index == 0) {
				okA = [exporter exportDocument: docA toURL: urlA options: MADReportExportOptionsDeterministic error: &errorA];
			} else if (index == 1) {
				okB = [exporter exportDocument: docB toURL: urlB options: MADReportExportOptionsDeterministic error: &errorB];
			} else {
				okC = [exporter exportDocument: docC toURL: urlC options: MADReportExportOptionsDeterministic error: &errorC];
			}
		}
	});
	MAD_PASS(okA && errorA == nil, "concurrent export A succeeds");
	MAD_PASS(okB && errorB == nil, "concurrent export B succeeds");
	MAD_PASS(!okC && errorC != nil && errorC.code == MADReportRenderErrorPageBuildFailed,
			 "concurrent export C fails with its own image error without disturbing A and B");
	NSString *htmlA = [[NSString alloc] initWithData: [NSData dataWithContentsOfURL: urlA] encoding: NSUTF8StringEncoding];
	NSString *htmlB = [[NSString alloc] initWithData: [NSData dataWithContentsOfURL: urlB] encoding: NSUTF8StringEncoding];
	NSString *dataTransparent = [@"data:image/png;base64," stringByAppendingString:
								 [transparent base64EncodedStringWithOptions:0]];
	NSString *dataRed = [@"data:image/png;base64," stringByAppendingString:
						 [red base64EncodedStringWithOptions:0]];
	MAD_PASS(htmlA != nil && [htmlA rangeOfString: dataTransparent].location != NSNotFound &&
			 [htmlA rangeOfString: dataRed].location == NSNotFound,
			 "export A carries only its own PNG bytes");
	MAD_PASS(htmlB != nil && [htmlB rangeOfString: dataRed].location != NSNotFound &&
			 [htmlB rangeOfString: dataTransparent].location == NSNotFound,
			 "export B carries only its own PNG bytes");
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath: urlC.path] ||
			 ![[NSData dataWithContentsOfURL: urlC] isEqualToData: [NSData data]],
			 "the failed concurrent C export publishes no artifact");
	MAD_NEED(imageA != nil, @"the document A image element was found for the snapshot change");
	if (imageA != nil) {
		// A changed image in a new operation/snapshot is never served from an old cache.
		[imageA setPngData: red];
		NSURL *urlA2 = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"a2.html"]];
		NSError *snapshotError = nil;
		MADReportExporterHTML *exporter = [[MADReportExporterHTML alloc] init];
		MAD_PASS([exporter exportDocument: docA toURL: urlA2 options: MADReportExportOptionsDeterministic error: &snapshotError],
				 "the changed-image export succeeds: %s", [[snapshotError description] UTF8String]);
		NSString *htmlA2 = [[NSString alloc] initWithData: [NSData dataWithContentsOfURL: urlA2] encoding: NSUTF8StringEncoding];
		MAD_PASS(htmlA2 != nil && [htmlA2 rangeOfString: dataRed].location != NSNotFound &&
				 [htmlA2 rangeOfString: dataTransparent].location == NSNotFound,
				 "the new export uses the changed image and no stale bytes");
	}
}

static RptqQueryField *MADBaselineOutputField(RptqDocument *model, NSString *outputKey) {
	for (RptqQueryField *field in [model orderedCompositionOutputsWithError: NULL]) {
		if ([field.outputKey isEqualToString: outputKey]) return field;
	}
	return nil;
}

static void testElementBaselineComposedBarcodeUsesExplicitOutputKeys(void) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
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
	MAD_NEED(document != nil, @"the composed barcode document opened");
	if (document == nil) return;

	// Both leaves' tables share the same source name, so each leaf query has the
	// same alias in its own node scope; the root outputs are keyed only by outputKey.
	MAD_PASS(MADBaselineRenameSQLiteTable([NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"a.sqlite"]],
										   @"a", @"items"), "leaf a's table is renamed to the shared name");
	MAD_PASS(MADBaselineRenameSQLiteTable([NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"b.sqlite"]],
										   @"b", @"items"), "leaf b's table is renamed to the shared name");
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	RptqQuery *root = MADCompositionQueryNamed(model, @"root");
	MAD_NEED(root != nil, @"the composed root query is present");
	if (root == nil) return;
	for (NSString *name in @[ @"a", @"b" ]) {
		RptqQuery *leaf = MADCompositionQueryNamed(model, name);
		MAD_NEED(leaf != nil, @"each leaf query is present");
		if (leaf == nil) return;
		for (RptqQueryTable *table in leaf.hasQueryTables) {
			table.databaseSchemaTable.name = @"items";
		}
	}
	RptqQueryField *aValue = MADBaselineOutputField(model, @"a_value");
	RptqQueryField *bValue = MADBaselineOutputField(model, @"b_value");
	RptqDocumentSection *detail = model.hasDetailSection;
	MAD_NEED(aValue != nil && bValue != nil && detail != nil, @"the root outputs and detail band exist");
	if (aValue == nil || bValue == nil || detail == nil) return;
	MAD_PASS_EQUAL(aValue.outputKey, @"a_value", "the first slot references the a_value output");
	MAD_PASS_EQUAL(bValue.outputKey, @"b_value", "the second slot references the b_value output");

	RptqDocumentElementBarcode *barcode =
		(RptqDocumentElementBarcode *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementBarcode class]) identifier:0];
	barcode.type = MADPrintPageElementTypeBarcode;
	barcode.barcodeType = (int16_t)MADBarcodeTypeCODE128;
	barcode.barcodeHeight = 40;
	barcode.humanReadable = YES;
	barcode.referencesField1 = aValue;
	barcode.referencesField2 = bValue;
	MADBaselineAddElement(context, detail, barcode, 8, 4, 160, 48);
	NSError *error = nil;
	MAD_PASS([context saveComposed: &error], "the composed barcode layout saved: %s",
			 [[error description] UTF8String]);
	[document invalidateQueryAndModelCaches];
	MADOperationRefreshComposed *refresh = MADCompositionRunRefresh(document);
	MAD_PASS(refresh.errors.count == 0, "the composed barcode document refreshed");

	NSDictionary *reportRoot = MADBaselineExportJSON(document, [MADReportExporterJSONReport class],
													  @"composed-barcode.report.json");
	MAD_NEED([reportRoot isKindOfClass: [NSDictionary class]], @"the composed json-report parsed");
	if (![reportRoot isKindOfClass: [NSDictionary class]]) return;
	NSMutableArray<NSString *> *texts = [NSMutableArray array];
	for (NSDictionary *line in MADBaselineLines(reportRoot)) {
		if (![line[@"kind"] isEqualToString: @"Barcode"]) continue;
		[texts addObject: MADBaselineLineText(line) ?: @""];
	}
	NSArray<NSString *> *expected = @[ @"10110", @"20220" ];
	MAD_PASS_EQUAL(texts, expected,
				   "both composed output keys bind each row's own values in slot order");

	NSData *htmlData = MADBaselineExportData(document, [MADReportExporterHTML class],
											  @"composed-barcode.html", MADReportExportOptionsDeterministic);
	MAD_NEED(htmlData != nil, @"the composed barcode HTML exported");
	if (htmlData == nil) return;
	NSString *html = [[NSString alloc] initWithData: htmlData encoding: NSUTF8StringEncoding];
	MAD_PASS(MADBaselineCountOccurrences(html, @"data:image/png;base64,") == (NSUInteger)2,
			 "each composed row embeds its encoded barcode PNG");
	MAD_PASS([html rangeOfString: @"alt=\"10110\""].location != NSNotFound &&
			 [html rangeOfString: @"alt=\"20220\""].location != NSNotFound,
			 "the embedded symbols carry each row's bound inputs as alt text");

	NSData *pdfData = MADBaselineExportData(document, [MADReportExporterPDF class],
											@"composed-barcode.pdf", MADReportExportOptionsDeterministic);
	MAD_NEED(pdfData != nil && pdfData.length > 8, @"the composed barcode PDF exported");
	if (pdfData != nil) {
		NSString *pdfText = [[NSString alloc] initWithData: pdfData encoding: NSISOLatin1StringEncoding];
		MAD_PASS([pdfText rangeOfString: @"%PDF-"].location == 0, "the composed barcode PDF has the PDF signature");
		MAD_PASS([pdfText rangeOfString: @"/Subtype /Image"].location != NSNotFound,
				 "the composed barcode PDF embeds the image XObject");
	}

	// Save/reopen the composed definition and re-export the reviewed result.
	NSURL *savedURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"ComposedBarcode.mad"]];
	NSError *saveError = nil;
	MAD_PASS([document writeToURL: savedURL reproducible: NO error: &saveError],
			 "the composed barcode document writes: %s", [[saveError description] UTF8String]);
	MADHeadlessDocument *reopened = [MADHeadlessDocument documentWithContentsOfURL: savedURL error: &saveError];
	MAD_NEED(reopened != nil, @"the composed barcode document reopens");
	if (reopened != nil) {
		[reopened invalidateQueryAndModelCaches];
		MADOperationRefreshComposed *reopenedRefresh = MADCompositionRunRefresh(reopened);
		MAD_PASS(reopenedRefresh.errors.count == 0, "the reopened composed document refreshes");
		NSDictionary *reopenedRoot = MADBaselineExportJSON(reopened, [MADReportExporterJSONReport class],
														   @"reopened-barcode.report.json");
		MAD_NEED([reopenedRoot isKindOfClass: [NSDictionary class]], @"the reopened composed json-report parsed");
		if ([reopenedRoot isKindOfClass: [NSDictionary class]]) {
			NSMutableArray<NSString *> *reopenedTexts = [NSMutableArray array];
			for (NSDictionary *line in MADBaselineLines(reopenedRoot)) {
				if (![line[@"kind"] isEqualToString: @"Barcode"]) continue;
				[reopenedTexts addObject: MADBaselineLineText(line) ?: @""];
			}
			MAD_PASS_EQUAL(reopenedTexts, expected,
						   "the reopened composed document re-exports the same bound barcode values");
		}
	}
}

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

static MADHeadlessDocument *MADElementFailureDocument(BOOL barcode, NSString **outError) {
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
	RptqQueryField *nameField = query ? MADGroupedFieldNamed(query, @"name") : nil;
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
		element.barcodeType = (int16_t)MADBarcodeTypeCODE128;
		element.barcodeHeight = 40;
		element.referencesField1 = nameField;
		MADBaselineAddElement(context, detail, element, 8, 2, 160, 48);
	} else {
		MADBaselineAddElement(context, detail, MADBaselineDataField(context, nameField), 8, 2, 100, 14);
	}
	NSError *error = nil;
	if (![context save: &error]) {
		if (outError) *outError = error.description ?: @"save";
		return nil;
	}
	[created invalidateQueryAndModelCaches];
	if (!MADExporterRefreshDocument(created, &error)) {
		if (outError) *outError = error.description ?: @"refresh";
		return nil;
	}
	return created;
}

static void MADElementAssertRenderDataFailure(NSError *renderError) {
	MAD_PASS(renderError != nil, "the failed element export reports an error");
	MAD_PASS_EQUAL(renderError.domain, MADReportRenderErrorDomain, "the failure uses the render domain");
	MAD_PASS(renderError.code == MADReportRenderErrorPageBuildFailed, "the failure is a page build error");
	MAD_PASS(renderError.userInfo[MADReportRenderElementIdentifierErrorKey] != nil,
			 "the failure names the element");
	MAD_PASS(renderError.userInfo[MADReportRenderPageIndexErrorKey] != nil, "the failure names the page");
	NSString *field = renderError.userInfo[MADReportRenderAggregateFieldErrorKey];
	MAD_PASS([field isKindOfClass:[NSString class]] && [field rangeOfString:@"name"].location != NSNotFound,
			 "the failure names the field: %s", field != nil ? [field UTF8String] : "(nil)");
	MAD_PASS_EQUAL(renderError.userInfo[MADReportRenderOperationErrorKey], @"data",
				   "the failure names the data operation");
	NSError *underlying = renderError.userInfo[NSUnderlyingErrorKey];
	MAD_PASS(underlying != nil, "the underlying datasource error is preserved");
}

static void testElementDataSourceErrorAfterGoodRowsPreservesDestination(void) {
	NSArray<NSString *> *formats = @[ @"json-report", @"html", @"html-flow", @"pdf" ];
	NSData *sentinel = [@"existing destination" dataUsingEncoding: NSUTF8StringEncoding];
	for (NSString *format in formats) {
		NSString *errorDescription = nil;
		MADElementErrorInjectingDocument *document =
			(MADElementErrorInjectingDocument *)MADElementFailureDocument(NO, &errorDescription);
		MAD_NEED(document != nil, @"the failure text document opened");
		if (document == nil) return;
		document.injectAfterReads = 2;
		document.selectedReads = 0;
		document.successfulReads = 0;
		NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
		[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
		NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent:
			[NSString stringWithFormat: @"existing.%@", format]]];
		MAD_PASS([sentinel writeToURL:url atomically:YES], "the pre-existing %s destination is written", [format UTF8String]);
		Class <MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: format];
		MAD_PASS(exporterClass != Nil, "the %s exporter is registered", [format UTF8String]);
		if (exporterClass == Nil) continue;
		id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
		NSError *renderError = nil;
		BOOL exported = [exporter exportDocument: document toURL: url options: MADReportExportOptionsNone error: &renderError];
		MAD_PASS(!exported, "%s rejects a failed label read", [format UTF8String]);
		MAD_PASS(document.successfulReads >= (NSUInteger)2,
				 "%s fails after good rows were read (%lu)", [format UTF8String], (unsigned long)document.successfulReads);
		MAD_PASS(document.selectedReads > (NSUInteger)2,
				 "%s attempted the failing read after the good rows", [format UTF8String]);
		MADElementAssertRenderDataFailure(renderError);
		MAD_PASS_EQUAL([NSData dataWithContentsOfURL: url], sentinel,
					   "%s leaves the existing destination byte-for-byte unchanged", [format UTF8String]);
		NSArray<NSString *> *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath: directory error: NULL];
		for (NSString *name in files) {
			MAD_PASS(![name hasPrefix:@".mad-export-"] && ![name hasPrefix:@".mad-pdf-"],
					 "%s left no staging file %s", [format UTF8String], [name UTF8String]);
		}
	}
}


static void testFormatterEnumerationErrorAfterGoodRowsPreservesDestination(void) {
	NSArray<NSString *> *formats = @[ @"json-report", @"html", @"html-flow", @"pdf" ];
	NSData *sentinel = [@"existing destination" dataUsingEncoding: NSUTF8StringEncoding];
	for (NSString *format in formats) {
		NSString *errorDescription = nil;
		MADElementErrorInjectingDocument *document =
			(MADElementErrorInjectingDocument *)MADElementFailureDocument(NO, &errorDescription);
		MAD_PASS(document != nil, "the fixture document builds: %s", errorDescription != nil ? errorDescription.UTF8String : "");
		if (document == nil) return;
		document.injectEnumerationError = YES;
		NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
		[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:NULL error:NULL];
		NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent:
			[NSString stringWithFormat: @"existing.%@", format]]];
		MAD_PASS([sentinel writeToURL:url atomically:YES], "the sentinel destination is written");
		Class <MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: format];
		MAD_PASS(exporterClass != Nil, "%s exporter is registered", format.UTF8String);
		if (exporterClass == Nil) continue;
		id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
		NSError *renderError = nil;
		BOOL exported = [exporter exportDocument: document toURL: url options: MADReportExportOptionsNone error: &renderError];
		MAD_PASS(!exported, "%s rejects a failed row enumeration", format.UTF8String);
		MAD_PASS(renderError != nil, "%s reports the enumeration failure", format.UTF8String);
		MAD_PASS_EQUAL(renderError.domain, MADReportRenderErrorDomain, "the render domain is preserved");
		MAD_PASS(renderError.code == MADReportRenderErrorRowReadFailed, "the enumeration failure has the row-read code");
		NSError *underlying = renderError.userInfo[NSUnderlyingErrorKey];
		MAD_PASS_EQUAL(underlying.domain, @"MADTest", "the underlying read failure is preserved");
		MAD_PASS(underlying.code == (NSInteger)12, "the underlying read failure code is preserved");
		MAD_PASS_EQUAL([NSData dataWithContentsOfURL: url], sentinel,
					   "the existing destination is byte-for-byte unchanged");
		NSArray<NSString *> *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath: directory error: NULL];
		for (NSString *name in files) {
			MAD_PASS(![name hasPrefix:@".mad-export-"] && ![name hasPrefix:@".mad-pdf-"],
					 "no staging file is left: %s", name.UTF8String);
		}
		document.injectEnumerationError = NO;
		renderError = nil;
		MAD_PASS([exporter exportDocument: document toURL: url options: MADReportExportOptionsNone error: &renderError],
				 "%s export succeeds after the failure is cleared: %s", format.UTF8String,
				 renderError != nil ? [[renderError description] UTF8String] : "");
		MAD_PASS(![[NSData dataWithContentsOfURL: url] isEqual: sentinel],
				 "%s replaces the destination after a healthy retry", format.UTF8String);
	}
}

static void testElementBarcodeDataSourceErrorPreservesDestination(void) {
	NSArray<NSString *> *formats = @[ @"json-report", @"html", @"html-flow", @"pdf" ];
	NSData *sentinel = [@"existing destination" dataUsingEncoding: NSUTF8StringEncoding];
	for (NSString *format in formats) {
		NSString *errorDescription = nil;
		MADElementErrorInjectingDocument *document =
			(MADElementErrorInjectingDocument *)MADElementFailureDocument(YES, &errorDescription);
		MAD_NEED(document != nil, @"the failure barcode document opened");
		if (document == nil) return;
		document.injectOnRowRead = YES;
		document.injectAfterReads = 1;
		document.rowReads = 0;
		document.successfulReads = 0;
		NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
		[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
		NSURL *url = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent:
			[NSString stringWithFormat: @"existing.%@", format]]];
		MAD_PASS([sentinel writeToURL:url atomically:YES], "the pre-existing %s barcode destination is written", [format UTF8String]);
		Class <MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: format];
		MAD_PASS(exporterClass != Nil, "the %s exporter is registered for barcodes", [format UTF8String]);
		if (exporterClass == Nil) continue;
		id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
		NSError *renderError = nil;
		BOOL exported = [exporter exportDocument: document toURL: url options: MADReportExportOptionsNone error: &renderError];
		MAD_PASS(!exported, "%s rejects a failed barcode row read", [format UTF8String]);
		MAD_PASS(document.successfulReads >= (NSUInteger)1,
				 "%s barcode read succeeds for a good row before the failure (%lu)",
				 [format UTF8String], (unsigned long)document.successfulReads);
		MAD_PASS(document.rowReads > (NSUInteger)1,
				 "%s barcode read reached the failing row", [format UTF8String]);
		MADElementAssertRenderDataFailure(renderError);
		MAD_PASS_EQUAL([NSData dataWithContentsOfURL: url], sentinel,
					   "%s leaves the existing barcode destination byte-for-byte unchanged", [format UTF8String]);
		NSArray<NSString *> *files = [[NSFileManager defaultManager] contentsOfDirectoryAtPath: directory error: NULL];
		for (NSString *name in files) {
			MAD_PASS(![name hasPrefix:@".mad-export-"] && ![name hasPrefix:@".mad-pdf-"],
					 "%s left no barcode staging file %s", [format UTF8String], [name UTF8String]);
		}
	}
}

static NSUInteger MADValueProviderConformingClassCount(void) {
	int count = objc_getClassList(NULL, 0);
	if (count <= 0) return 0;
	Class *classes = malloc(sizeof(Class) * (size_t)count);
	if (classes == NULL) return 0;
	count = objc_getClassList(classes, count);
	NSUInteger matching = 0;
	for (int i = 0; i < count; i++) {
		unsigned int protocolCount = 0;
		Protocol * __unsafe_unretained *protocols = class_copyProtocolList(classes[i], &protocolCount);
		for (unsigned int j = 0; j < protocolCount; j++) {
			if (strcmp(protocol_getName(protocols[j]), "MADValueProvider") == 0) {
				matching++;
				break;
			}
		}
		if (protocols != NULL) free(protocols);
	}
	free(classes);
	return matching;
}

static void testElementMixedReportReadCountsWithPageBuilder(void) {
	// Only the existing static and dynamic reference classes declare the provider
	// protocol directly: no wrapper class exists to be allocated per cell.
	NSUInteger providerClasses = MADValueProviderConformingClassCount();
	MAD_PASS(providerClasses == (NSUInteger)2,
			 "only the existing static and dynamic references conform to the provider (%lu classes)",
			 (unsigned long)providerClasses);
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSURL *sourceURL = [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: @"items.sqlite"]];
	NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject:
		@"CREATE TABLE items (id INTEGER, name TEXT, amount \"TEXT MAD_DECIMAL(38,2)\");"];
	for (NSUInteger identifier = 1; identifier <= 12; identifier++) {
		[statements addObject: [NSString stringWithFormat:
			@"INSERT INTO items VALUES (%lu, 'name%lu', '0.10');",
			(unsigned long)identifier, (unsigned long)identifier]];
	}
	MAD_PASS(MADCompositionCreateSource(sourceURL, statements), "the mixed source is written");
	NSString *errorDescription = nil;
	MADElementErrorInjectingDocument *document =
		(MADElementErrorInjectingDocument *)MADCompositionDocumentOfClass([MADElementErrorInjectingDocument class],
																		  @"Mixed.mad", sourceURL, @"items",
																		  @[@"id", @"name", @"amount"], &errorDescription);
	MAD_NEED(document != nil, @"the mixed text document opened");
	if (document == nil) return;
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *nameField = query ? MADGroupedFieldNamed(query, @"name") : nil;
	RptqQueryField *amountField = query ? MADGroupedFieldNamed(query, @"amount") : nil;
	RptqDocumentSection *detail = model.hasDetailSection;
	MAD_NEED(nameField != nil && amountField != nil && detail != nil, @"the mixed layout fields exist");
	if (nameField == nil || amountField == nil || detail == nil) return;

	MADBaselineAddStaticLabel(context, detail, @"ROW", 8, 2, 24, 14);
	MADBaselineAddStaticLabel(context, detail, @"Café — 007", 32, 2, 60, 14);
	for (NSUInteger copy = 0; copy < 2; copy++) {
		MADBaselineAddElement(context, detail, MADBaselineDataField(context, nameField),
							  100 + 40 * copy, 2, 36, 14);
		MADBaselineAddElement(context, detail, MADBaselineDataField(context, amountField),
							  200 + 40 * copy, 2, 50, 14);
	}
	NSError *error = nil;
	MAD_PASS([context save: &error], "the mixed layout saved: %s", [[error description] UTF8String]);
	[document invalidateQueryAndModelCaches];
	MAD_PASS(MADExporterRefreshDocument(document, &error), "the mixed document refreshed: %s",
			 [[error description] UTF8String]);

	MADReportPageBuilder *builder = [MADReportPageBuilder builderForDocument: document];
	CGRect trim = [MADReportPageBuilder pageTrimBoxForDocument: document];
	NSUInteger pageCount = document.reportFormatter.numberOfPages;
	MAD_PASS(pageCount > 0, "the mixed report has pages");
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
		MAD_PASS(page != nil, "mixed page %lu builds: %s", (unsigned long)pageIndex,
				 pageError != nil ? [[pageError description] UTF8String] : "ok");
		if (page == nil) break;
		for (MADReportSectionRepresentation *section in [page allSections]) {
			for (MADReportSectionRowsRepresentation *row in [section allRows]) {
				for (MADReportLineRepresentation *line in [row allLines]) {
					totalLines++;
					NSString *text = [line text] ?: @"";
					if ([text isEqualToString: @"Café — 007"]) literalCount++;
					if ([text isEqualToString: @"0.10"]) decimalCount++;
				}
			}
		}
	}

	// 12 detail rows x (2 static + 2 name + 2 amount) placements.
	MAD_PASS(totalLines == (NSUInteger)72, "the page walk built every mixed placement (%lu lines)",
			 (unsigned long)totalLines);
	MAD_PASS(document.totalColumnReads == (NSUInteger)48,
			 "only the 4 dynamic placements read a selected column per row (%lu reads)",
			 (unsigned long)document.totalColumnReads);
	MAD_PASS(document.totalRowReads == (NSUInteger)0,
			 "label text makes no whole-row read (%lu)", (unsigned long)document.totalRowReads);
	MAD_PASS(literalCount == (NSUInteger)12,
			 "the literal placement repeats once per row (%lu)", (unsigned long)literalCount);
	MAD_PASS(decimalCount == (NSUInteger)24,
			 "the two decimal placements per row keep their declared scale (%lu)", (unsigned long)decimalCount);
}
#define MAD_PREP_CHECK(condition, message) MAD_PASS((condition), "%s", message)
#define MAD_PREP_EQUAL(actual, expected, message) MAD_PASS_EQUAL((actual), (expected), "%s", message)
#define MAD_PREP_REFRESH(document, error) MADExporterRefreshDocument((document), (error))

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

static void testPageBuilderPreparedDefinitionsTrackDefinitionChanges(void) {
	MADPreparedTestRun();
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

static void testPageBuilderPreparedFieldMetadataAndScopeInvalidation(void) {
	MADPreparedFieldMetadataRun();
}

#define MAD_ESC_CHECK(condition, message) MAD_PASS((condition), "%s", message)
#define MAD_ESC_EQUAL(actual, expected, message) MAD_PASS_EQUAL((actual), (expected), "%s", message)
#define MAD_ESC_REFRESH(document, error) MADExporterRefreshDocument((document), (error))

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

static void testEscapingRunsMatchPriorBehaviorAcrossOutputs(void) {
	MADPreparedEscapingTestRun();
}
#define MAD_IDX_CHECK(condition, message) MAD_PASS((condition), "%s", message)
#define MAD_IDX_EQUAL(actual, expected, message) MAD_PASS_EQUAL((actual), (expected), "%s", message)
#define MAD_IDX_REFRESH(document, error) MADExporterRefreshDocument((document), (error))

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

static void testFormatterPageIndexBuilderSnapshotsMembershipAndTotals(void) {
	MADIndexTestRun();
}

#pragma mark - Derived layout integrity and cache identity

static NSURL *MADExporterOutputURL(NSString *name);

#define LC_CHECK(condition, message) MAD_PASS((condition), "%s", message)
#define LC_EQUAL(actual, expected, message) MAD_PASS_EQUAL((actual), (expected), "%s", message)
#define LC_NOT_NIL(value, message) MAD_PASS((value) != nil, "%s", message)
#define LC_NIL(value, message) MAD_PASS((value) == nil, "%s", message)

@interface MADReportFormatter (MADLayoutCacheTestAccess)
- (NSString *)layoutDependencyDigest;
@end

typedef NS_ENUM(NSInteger, MADLayoutCorruptionMode) {
	MADLayoutCorruptionNone = 0,
	MADLayoutCorruptionFlipLastLayoutPage = 1,
	MADLayoutCorruptionFlipFirstIndexPage = 2,
	MADLayoutCorruptionManifestIncomplete = 3,
	MADLayoutCorruptionSwapFirstTwoLayoutPages = 4,
	MADLayoutCorruptionFlipLastThenLockDirectory = 5,
};

static BOOL MADLayoutCorruptPagePayload(sqlite3 *handle, NSUInteger page);
static BOOL MADLayoutSwapPageRecords(sqlite3 *handle, NSUInteger first, NSUInteger second);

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
	if (!MADExporterRefreshDocument(document, &error)) {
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
	NSURL *url = MADExporterOutputURL(name);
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
	LC_CHECK(MADExporterRefreshDocument(document, &refreshError), refreshError ? refreshError.description.UTF8String : "refresh succeeds");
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
	NSError *snapshotError = nil;
	NSArray<NSString *> *cleanSnapshot = MADLayoutCachePageSnapshot(document, &snapshotError);
	LC_NOT_NIL(cleanSnapshot, snapshotError ? snapshotError.description : @"clean page snapshot built");
	NSData *cleanExport = MADLayoutCacheExportJSON(document, @"layout-clean.report.json", NULL);
	LC_NOT_NIL(cleanExport, "clean export produced");
	LC_CHECK(![[NSFileManager defaultManager] fileExistsAtPath:sourceURL.path] ||
			 [[NSFileManager defaultManager] removeItemAtURL:sourceURL error:NULL],
			 "source database removed to prove offline recovery");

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
	NSURL *destination = MADExporterOutputURL(@"layout-unrecoverable.report.json");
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
#endif
}



static void testLayoutCacheIdentityInvalidatesAndReusesByDependency(void) {
	MADLayoutCacheIdentityTestRun();
}

static void testLayoutCacheCorruptionRecoversOfflineAndMatchesCleanOutput(void) {
	MADLayoutCacheCorruptionRecoveryTestRun();
}

static void testLayoutCacheUnrecoverableFailurePreservesDestination(void) {
	MADLayoutCacheUnrecoverableTestRun();
}

#pragma mark - Export eligibility contract

static NSString *MADExporterReadText(NSURL *url) {
	NSData *data = [NSData dataWithContentsOfURL: url];
	if (data == nil) return nil;
	return [[[NSString alloc] initWithData: data encoding: NSUTF8StringEncoding] autorelease];
}

static NSString *MADExporterBytePrefix(NSData *data) {
	if (data.length < 5) return nil;
	return [[[NSString alloc] initWithData: [data subdataWithRange: NSMakeRange(0, 5)]
								  encoding: NSISOLatin1StringEncoding] autorelease];
}

static BOOL MADExporterDirectoryHasStagingFiles(NSURL *directory) {
	for (NSString *name in [[NSFileManager defaultManager] contentsOfDirectoryAtPath: directory.path error: NULL]) {
		if ([name hasPrefix: @".mad-export-"] || [name hasPrefix: @".mad-pdf-"]) return YES;
	}
	return NO;
}

// The approved export contract: a report that never executed has no exportable
// result, a successful zero-row result exports normally, and a populated result
// keeps its values and structure.  A synthetic/legacy in-memory table with an
// established schema remains eligible (covered by the streaming slice tests).
static void testExportEligibilityContract(void) {
	MAD_NEED(MADExporterFixtureIsThere(), @"CLI/Fixtures/London.portable.mad is missing (it is checked in)");
	MADExporterInstallSampleDatabase();
	NSString *documentDirectory = [NSTemporaryDirectory() stringByAppendingPathComponent: [[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: documentDirectory
							  withIntermediateDirectories: YES attributes: NULL error: NULL];
	NSString *documentName = [NSString stringWithFormat: @"eligibility-%@.mad", [[NSUUID UUID] UUIDString]];
	NSURL *documentURL = [NSURL fileURLWithPath: [documentDirectory stringByAppendingPathComponent: documentName]];
	NSError *openError = nil;
	if (![[NSFileManager defaultManager] copyItemAtURL: [NSURL fileURLWithPath: MADExporterFixturePath()]
												 toURL: documentURL error: &openError]) {
		MAD_PASS(NO, "could not copy the London fixture: %s",
				 openError != nil ? [[openError description] UTF8String] : "no error");
		return;
	}
	MADHeadlessDocument *document = [MADHeadlessDocument documentWithContentsOfURL: documentURL error: &openError];
	MAD_NEED(document != nil, @"could not open the London fixture copy");
	MAD_PASS(document.currentResult == nil, "a never-executed report has no result");
	MAD_PASS_EQUAL(@(document.dataTable.numberOfColumns), @((NSUInteger)0),
				   "a never-executed report has no result schema");
	MAD_PASS(![MADReportExportSource documentHasEligibleResult: document query: nil],
			 "there is no positive evidence of an execution");
	NSError *sourceError = nil;
	MADReportExportSource *shaped = [MADReportExportSource sourceWithDocument: document error: &sourceError];
	MAD_PASS(shaped != nil && shaped.numberOfRows == 0 && shaped.columnKeys.count > 0 && sourceError == nil,
			 "first-use metadata discovery still describes the report's columns");
	MAD_PASS(![MADReportExportSource validateExportEligibilityForDocument: document query: nil error: &sourceError],
			 "direct export eligibility refuses before execution");
	MAD_PASS_EQUAL(@(sourceError.code), @(MADReportExportErrorNoEligibleResult),
				   "the eligibility refusal uses the no-result code");
	MAD_PASS_EQUAL(sourceError.userInfo[MADReportExportReasonErrorKey], MADReportExportReasonNotRefreshed,
				   "the eligibility refusal carries the stable not_refreshed reason");

	NSArray<NSString *> *formats = @[ @"csv", @"tsv", @"text", @"json", @"json-report", @"html", @"html-flow", @"pdf" ];
	for (NSString *format in formats) {
		Class<MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: format];
		MAD_PASS(exporterClass != Nil && [exporterClass isAvailable], "%s exporter is registered and available",
				 [format UTF8String]);
	}
	NSURL *outputDirectory = [MADExporterOutputURL(@"placeholder") URLByDeletingLastPathComponent];
	NSData *sentinel = [@"existing destination bytes\n" dataUsingEncoding: NSUTF8StringEncoding];
	for (NSString *format in formats) {
		Class<MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: format];
		if (exporterClass == Nil || ![exporterClass isAvailable]) continue;
		NSURL *destination = [outputDirectory URLByAppendingPathComponent:
			[NSString stringWithFormat: @"never-%@.out", format]];
		[sentinel writeToURL: destination options: NSDataWritingAtomic error: NULL];
		NSError *error = nil;
		id<MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
		BOOL exported = [exporter exportDocument: document toURL: destination
										 options: MADReportExportOptionsNone error: &error];
		MAD_PASS(!exported, "%s refuses a never-executed report", [format UTF8String]);
		MAD_PASS_EQUAL(error.domain, @"MADReportExport", "%s refusal domain", [format UTF8String]);
		MAD_PASS_EQUAL(@(error.code), @(MADReportExportErrorNoEligibleResult), "%s refusal code", [format UTF8String]);
		MAD_PASS_EQUAL(error.userInfo[MADReportExportReasonErrorKey], MADReportExportReasonNotRefreshed,
					   "%s refusal reason", [format UTF8String]);
		MAD_PASS([error.localizedDescription rangeOfString: @"Refresh the report"
												   options: NSCaseInsensitiveSearch].location != NSNotFound,
				 "%s refusal gives refresh guidance", [format UTF8String]);
		MAD_PASS_EQUAL([NSData dataWithContentsOfURL: destination], sentinel,
					   "%s refusal preserves the existing destination", [format UTF8String]);
		MAD_PASS(!MADExporterDirectoryHasStagingFiles(outputDirectory),
				 "%s refusal leaves no staging file", [format UTF8String]);
		[exporter release];
	}
	for (NSString *format in @[ @"json", @"json-report" ]) {
		Class<MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: format];
		NSURL *destination = [outputDirectory URLByAppendingPathComponent:
			[NSString stringWithFormat: @"never-exact-%@.out", format]];
		[sentinel writeToURL: destination options: NSDataWritingAtomic error: NULL];
		NSError *error = nil;
		id<MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
		BOOL exported = [exporter exportDocument: document toURL: destination
										 options: MADReportExportOptionsExactValues error: &error];
		MAD_PASS(!exported && error.code == MADReportExportErrorNoEligibleResult &&
				 [error.userInfo[MADReportExportReasonErrorKey] isEqualToString: MADReportExportReasonNotRefreshed],
				 "%s exact mode refuses a never-executed report", [format UTF8String]);
		MAD_PASS_EQUAL([NSData dataWithContentsOfURL: destination], sentinel,
					   "%s exact refusal preserves the destination", [format UTF8String]);
		[exporter release];
	}

	// A successful zero-row execution is a real result: every format exports.
	RptqQueryPredicate *predicate = MADExporterAddImpossiblePredicate(document);
	MAD_NEED(predicate != nil, @"the London fixture has an integer field for a zero-row predicate");
	NSError *refreshError = nil;
	MAD_PASS(MADExporterRefreshDocument(document, &refreshError), "zero-row refresh publishes: %s",
			 refreshError != nil ? [[refreshError description] UTF8String] : "ok");
	MAD_PASS(document.currentResult != nil && document.currentResult.numberOfRows == 0,
			 "zero-row execution publishes an empty result");
	MAD_PASS([MADReportExportSource documentHasEligibleResult: document query: nil],
			 "a zero-row result is eligible for export");
	for (NSString *format in formats) {
		Class<MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: format];
		if (exporterClass == Nil || ![exporterClass isAvailable]) continue;
		NSURL *destination = [outputDirectory URLByAppendingPathComponent:
			[NSString stringWithFormat: @"zero-%@.out", format]];
		NSError *error = nil;
		id<MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
		BOOL exported = [exporter exportDocument: document toURL: destination
										 options: MADReportExportOptionsNone error: &error];
		MAD_PASS(exported && error == nil, "%s exports a zero-row result: %s", [format UTF8String],
				 error != nil ? [[error description] UTF8String] : "ok");
		NSData *data = [NSData dataWithContentsOfURL: destination];
		MAD_PASS(data.length > 0 && ![data isEqualToData: sentinel],
				 "%s zero-row output replaced the destination with content", [format UTF8String]);
		[exporter release];
	}
	for (NSString *format in @[ @"json", @"json-report" ]) {
		Class<MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: format];
		NSURL *destination = [outputDirectory URLByAppendingPathComponent:
			[NSString stringWithFormat: @"zero-exact-%@.out", format]];
		NSError *error = nil;
		id<MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
		BOOL exported = [exporter exportDocument: document toURL: destination
										 options: MADReportExportOptionsExactValues error: &error];
		NSDictionary *object = exported ? [NSJSONSerialization JSONObjectWithData: [NSData dataWithContentsOfURL: destination]
																		  options: 0 error: NULL] : nil;
		MAD_PASS(exported && [object isKindOfClass: [NSDictionary class]] &&
				 [object[@"format"] isEqualToString: @"mad.report/2"] &&
				 [object[@"rows"] count] == 0 && [object[@"columns"] count] > 0,
				 "%s exact mode exports a zero-row result as mad.report/2", [format UTF8String]);
		[exporter release];
	}

	NSString *zeroCSV = MADExporterReadText([outputDirectory URLByAppendingPathComponent: @"zero-csv.out"]);
	MAD_PASS(zeroCSV != nil && [zeroCSV rangeOfString: @"\"Customer0\""].location != NSNotFound &&
			 [zeroCSV rangeOfString: @"London"].location == NSNotFound,
			 "zero-row CSV keeps the projected header and has no detail rows");
	NSUInteger zeroCSVLines = [[zeroCSV componentsSeparatedByString: @"\r\n"] count];
	MAD_PASS(zeroCSVLines == 2, "zero-row CSV is one header line and a trailing break (got %lu lines)",
			 (unsigned long)zeroCSVLines);
	NSString *zeroTSV = MADExporterReadText([outputDirectory URLByAppendingPathComponent: @"zero-tsv.out"]);
	MAD_PASS(zeroTSV != nil && [zeroTSV rangeOfString: @"Customer0"].location != NSNotFound &&
			 [zeroTSV rangeOfString: @"London"].location == NSNotFound,
			 "zero-row TSV keeps the header and has no detail rows");
	NSString *zeroText = MADExporterReadText([outputDirectory URLByAppendingPathComponent: @"zero-text.out"]);
	MAD_PASS(zeroText != nil && [zeroText rangeOfString: @"0 rows"].location != NSNotFound &&
			 [zeroText rangeOfString: @"21 columns"].location != NSNotFound,
			 "zero-row text table reports 0 rows and its columns");
	NSDictionary *zeroJSON = [NSJSONSerialization JSONObjectWithData:
		[NSData dataWithContentsOfURL: [outputDirectory URLByAppendingPathComponent: @"zero-json.out"]]
		options: 0 error: NULL];
	MAD_PASS([zeroJSON isKindOfClass: [NSDictionary class]] &&
			 [zeroJSON[@"query"][@"rowCount"] isEqual: @0] &&
			 [zeroJSON[@"rows"] count] == 0 && [zeroJSON[@"columns"] count] > 0,
			 "zero-row JSON reports rowCount 0, empty rows and the projected columns");
	NSDictionary *zeroReport = [NSJSONSerialization JSONObjectWithData:
		[NSData dataWithContentsOfURL: [outputDirectory URLByAppendingPathComponent: @"zero-json-report.out"]]
		options: 0 error: NULL];
	MAD_PASS([zeroReport isKindOfClass: [NSDictionary class]] &&
			 [zeroReport[@"query"][@"rowCount"] isEqual: @0] &&
			 [zeroReport[@"rows"] count] == 0 &&
			 [zeroReport[@"report"][@"pages"] isKindOfClass: [NSArray class]] &&
			 [zeroReport[@"report"][@"pages"] count] > 0,
			 "zero-row json-report keeps its rows shape and rendered pages");
	NSString *zeroHTML = MADExporterReadText([outputDirectory URLByAppendingPathComponent: @"zero-html.out"]);
	MAD_PASS([zeroHTML hasPrefix: @"<!doctype html>"] &&
			 [zeroHTML rangeOfString: @"<div class=\"page\""].location != NSNotFound &&
			 [zeroHTML rangeOfString: @"Sales Report"].location != NSNotFound,
			 "zero-row HTML keeps its page layout and static text");
	NSString *zeroFlow = MADExporterReadText([outputDirectory URLByAppendingPathComponent: @"zero-html-flow.out"]);
	MAD_PASS([zeroFlow rangeOfString: @"<section data-type=\"ReportHeader\""].location != NSNotFound &&
			 [zeroFlow rangeOfString: @"Blue Rythm Fantasy"].location == NSNotFound,
			 "zero-row html-flow keeps its sections and has no detail data");
	NSData *zeroPDF = [NSData dataWithContentsOfURL: [outputDirectory URLByAppendingPathComponent: @"zero-pdf.out"]];
	MAD_PASS(zeroPDF.length > 8 && [MADExporterBytePrefix(zeroPDF) isEqualToString: @"%PDF-"],
			 "zero-row PDF is a PDF document");

	// A populated result exports with its actual values and structure.
	MADExporterRemovePredicate(document, predicate);
	refreshError = nil;
	MAD_PASS(MADExporterRefreshDocument(document, &refreshError), "populated refresh publishes: %s",
			 refreshError != nil ? [[refreshError description] UTF8String] : "ok");
	MAD_PASS(document.currentResult != nil && document.currentResult.numberOfRows == 76,
			 "populated execution publishes all rows");
	for (NSString *format in formats) {
		Class<MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: format];
		if (exporterClass == Nil || ![exporterClass isAvailable]) continue;
		NSURL *destination = [outputDirectory URLByAppendingPathComponent:
			[NSString stringWithFormat: @"populated-%@.out", format]];
		NSError *error = nil;
		id<MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
		BOOL exported = [exporter exportDocument: document toURL: destination
										 options: MADReportExportOptionsNone error: &error];
		MAD_PASS(exported && error == nil, "%s exports a populated result: %s", [format UTF8String],
				 error != nil ? [[error description] UTF8String] : "ok");
		[exporter release];
	}
	NSDictionary *populatedJSON = [NSJSONSerialization JSONObjectWithData:
		[NSData dataWithContentsOfURL: [outputDirectory URLByAppendingPathComponent: @"populated-json.out"]]
		options: 0 error: NULL];
	MAD_PASS([populatedJSON isKindOfClass: [NSDictionary class]] &&
			 [populatedJSON[@"query"][@"rowCount"] isEqual: @76] &&
			 [populatedJSON[@"rows"] count] == 76,
			 "populated JSON keeps the 76 rows and its declared rowCount");
	NSDictionary *populatedReport = [NSJSONSerialization JSONObjectWithData:
		[NSData dataWithContentsOfURL: [outputDirectory URLByAppendingPathComponent: @"populated-json-report.out"]]
		options: 0 error: NULL];
	MAD_PASS([populatedReport isKindOfClass: [NSDictionary class]] &&
			 [populatedReport[@"rows"] count] == 76 &&
			 [populatedReport[@"report"][@"pages"] count] == 5,
			 "populated json-report keeps its rows and five rendered pages");
	NSString *populatedCSV = MADExporterReadText([outputDirectory URLByAppendingPathComponent: @"populated-csv.out"]);
	MAD_PASS(populatedCSV != nil && [[populatedCSV componentsSeparatedByString: @"\r\n"] count] == 78 &&
			 [populatedCSV rangeOfString: @"London"].location != NSNotFound,
			 "populated CSV keeps its header and 76 data rows");
	NSString *populatedTSV = MADExporterReadText([outputDirectory URLByAppendingPathComponent: @"populated-tsv.out"]);
	MAD_PASS(populatedTSV != nil && [populatedTSV rangeOfString: @"London"].location != NSNotFound,
			 "populated TSV keeps its data");
	NSString *populatedText = MADExporterReadText([outputDirectory URLByAppendingPathComponent: @"populated-text.out"]);
	MAD_PASS(populatedText != nil && [populatedText rangeOfString: @"76 rows"].location != NSNotFound,
			 "populated text table reports 76 rows");
	NSString *populatedHTML = MADExporterReadText([outputDirectory URLByAppendingPathComponent: @"populated-html.out"]);
	MAD_PASS([populatedHTML hasPrefix: @"<!doctype html>"] &&
			 [populatedHTML rangeOfString: @"data-kind=\"LabelDynamic\""].location != NSNotFound &&
			 [populatedHTML rangeOfString: @"Sales Report"].location != NSNotFound,
			 "populated HTML keeps rendered dynamic lines and static text");
	NSString *populatedFlow = MADExporterReadText([outputDirectory URLByAppendingPathComponent: @"populated-html-flow.out"]);
	MAD_PASS([populatedFlow rangeOfString: @"Blue Rythm Fantasy"].location != NSNotFound,
			 "populated html-flow keeps the row data");
	NSData *populatedPDF = [NSData dataWithContentsOfURL: [outputDirectory URLByAppendingPathComponent: @"populated-pdf.out"]];
	MAD_PASS([MADExporterBytePrefix(populatedPDF) isEqualToString: @"%PDF-"],
			 "populated PDF is a PDF document");
	{
		NSURL *exactURL = [outputDirectory URLByAppendingPathComponent: @"populated-exact-json.out"];
		NSError *error = nil;
		id<MADReportExporting> exporter = [[MADReportExporterJSON alloc] init];
		BOOL exported = [exporter exportDocument: document toURL: exactURL
										 options: MADReportExportOptionsExactValues error: &error];
		NSDictionary *object = exported ? [NSJSONSerialization JSONObjectWithData: [NSData dataWithContentsOfURL: exactURL]
																		  options: 0 error: NULL] : nil;
		MAD_PASS(exported && [object[@"format"] isEqualToString: @"mad.report/2"] && [object[@"rows"] count] == 76,
				 "populated exact JSON exports mad.report/2 with its 76 rows");
		[exporter release];
	}
	[[NSFileManager defaultManager] removeItemAtPath: outputDirectory.path error: NULL];
	[[NSFileManager defaultManager] removeItemAtPath: documentDirectory error: NULL];
}

MAD_TEST_MAIN("MADReportExporterTests",
	MAD_TEST(testTheFormatsAreRegistered),
	MAD_TEST(testTheRenderSideFormatsRegisterHere),
	MAD_TEST(testThePDFFormatRunsHere),
	MAD_TEST(testNumbersAreSpelledInOneRoundTripForm),
	MAD_TEST(testDatesAreISO8601InUTC),
	MAD_TEST(testTheFormatterComparesStringGroupKeysByTheDefinedOrder),
	MAD_TEST(testRowReaderMatchesTheFullEnumeratorOrderAndSlice),
	MAD_TEST(testExportWriterStagesAtomicallyAndPreservesDestination),
	MAD_TEST(testStreamingExportsUseTheSliceReaderAndFailClosed),
	MAD_TEST(testTextExportStreamsTwoPassPaddedRows),
	MAD_TEST(testTextExportMeasuresUnicodeWidthsByUTF16Units),
	MAD_TEST(testTextExportEscapesAndElidesAtMaximumValueLength),
	MAD_TEST(testTextExportEmptyResultAndReportedRowCount),
	MAD_TEST(testTextExportNullsNumbersAndDeclaredDecimalScale),
	MAD_TEST(testTextExportReadFailuresPreserveDestinationAndCleanStaging),
	MAD_TEST(testTextExportStdoutAndAtomicReplacement),
	MAD_TEST(testTextExportStreamsAcrossChunkBoundaries),
	MAD_TEST(testTheTextExportIsATableOfTheRows),
	MAD_TEST(testTheCSVExportIsTheRowsAndTheColumnKeys),
	MAD_TEST(testTheTSVExportIsTheRowsAndTheColumnKeys),
	MAD_TEST(testTheJSONExportIsTheSchemaAndTheRows),
	MAD_TEST(testTheJSONReportAddsTheRenderedReport),
	MAD_TEST(testTheHTMExportIsAFacsimileOfThePages),
	MAD_TEST(testTheHTMLFlowExportIsTheSectionsAndRows),
	MAD_TEST(testSuccessfulRefreshPublishesOneCompleteResult),
	MAD_TEST(testZeroRowRefreshPublishesTheProjectedColumns),
	MAD_TEST(testFailedPublicationLeavesTheLastResultUsable),
	MAD_TEST(testFailedFirstRefreshThenRetryPublishes),
	MAD_TEST(testRenderOperationPinsOneGeneration),
	MAD_TEST(testRootRenderPreparationPinsOneGenerationAcrossAPublish),
	MAD_TEST(testCompositionAttachGuards),
	MAD_TEST(testCompositionAttachUnicodeReservedPathAndAlias),
	MAD_TEST(testCompositionAttachmentLimitAndSQLiteVersion),
	MAD_TEST(testComposedThreeLeafRootJoinsAllThree),
	MAD_TEST(testComposedNestedComposerRunsChildrenBeforeParents),
	MAD_TEST(testComposedSharedChildRunsOnce),
	MAD_TEST(testComposedRefreshUsesMaterializedChildrenAfterSourcesAreGone),
	MAD_TEST(testGroupedRenderingGroupKeyNestedNullsAndTotals),
	MAD_TEST(testComposedRootWithMoreThanTenChildrenIsRejected),
	MAD_TEST(testComposedMixedNodeIsRejected),
	MAD_TEST(testComposedCredentialMapPrefersQueryIdentifier),
	MAD_TEST(testComposedRefreshUsesPerSourceCredentialsAndNamesTheFailingSource),
	MAD_TEST(testComposedRefreshClosesAndReopensSqliteSources),
	MAD_TEST(testCompositionEmptyExpressionKeepsKnownType),
	MAD_TEST(testNodeScopedHTMLRendersTheNodeLayout),
	MAD_TEST(testRefreshTelemetryAndSidecar),
	MAD_TEST(testOrdinaryCancelBeforeCommitKeepsGenerationAndCleansStaging),
	MAD_TEST(testOrdinaryLateCancelDuringCommitIsIgnored),
	MAD_TEST(testSuccessfulPublicationsPruneSupersededGenerationsKeepingPin),
	MAD_TEST(testGenerationPruneSkipsCliOwnedCacheAndForeignFiles),
	MAD_TEST(testOrdinaryPublicationFailurePreservesAndCleans),
	MAD_TEST(testSupersededStagedResultRefused),
	MAD_TEST(testCleanupFailureSurfacedAfterPrimaryOutcome),
	MAD_TEST(testComposedRefreshTelemetryAndCommitment),
	MAD_TEST(testComposedEarlyLeafCancelCleansBeforeObserversRun),
	MAD_TEST(testDatabaseIdentityCanonicalizationAndSidecarValidation),
	MAD_TEST(testRenderedExportsRejectFailedAggregateAndPreserveDestination),
	MAD_TEST(testRenderedExportsShowValidNegativeZeroAndNullAggregates),
	MAD_TEST(testElementBaselineTextValuesFormattingStyleAndRepeatedExports),
	MAD_TEST(testElementBaselineSaveReopenAndUnsupportedPreservation),
	MAD_TEST(testElementBaselineGroupedPaginationAndTotals),
	MAD_TEST(testElementBaselineNodeScopedDuplicateAliases),
	MAD_TEST(testElementBaselineImagesReusePlacementAndMissingControl),
	MAD_TEST(testImageMixedSectionsOverlapTransparencyAndPages),
	MAD_TEST(testImageDecodeFailureAfterGoodRowsPreservesDestination),
	MAD_TEST(testPDFMissingCairoSurfaceFailsStructuredAndPreservesDestination),
	MAD_TEST(testConcurrentImageExportsStayIndependentAndRejectStaleBytes),
	MAD_TEST(testElementBaselineComposedBarcodeUsesExplicitOutputKeys),
	MAD_TEST(testElementDataSourceErrorAfterGoodRowsPreservesDestination),
	MAD_TEST(testFormatterEnumerationErrorAfterGoodRowsPreservesDestination),
	MAD_TEST(testElementBarcodeDataSourceErrorPreservesDestination),
	MAD_TEST(testElementMixedReportReadCountsWithPageBuilder),
	MAD_TEST(testPageBuilderPreparedDefinitionsTrackDefinitionChanges),
	MAD_TEST(testPageBuilderPreparedFieldMetadataAndScopeInvalidation),
	MAD_TEST(testEscapingRunsMatchPriorBehaviorAcrossOutputs),
	MAD_TEST(testFormatterPageIndexBuilderSnapshotsMembershipAndTotals),
	MAD_TEST(testLayoutCacheIdentityInvalidatesAndReusesByDependency),
	MAD_TEST(testLayoutCacheCorruptionRecoversOfflineAndMatchesCleanOutput),
	MAD_TEST(testLayoutCacheUnrecoverableFailurePreservesDestination),
	MAD_TEST(testExportEligibilityContract));
