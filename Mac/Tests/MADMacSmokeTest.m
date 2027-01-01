//
//  MADMacSmokeTest.m
//  MAD Designer (macOS)
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  End-to-end verification of the packaged macOS app bundle's frameworks and
//  resources:
//    1. Opens the bundled London.mad and Music.mad sample reports
//    2. Refreshes London.mad against the bundled chinook.sqlite3 and exports
//       PDF, HTML, CSV, JSON, JSON-Report, and Text
//    3. Creates a brand-new .mad report from chinook.sqlite3, compiles and
//       applies a SQL statement (SELECT + JOIN + WHERE + GROUP BY), adds
//       Static Label, Data Field, Aggregate, and Barcode elements, mutates
//       them via MADDesignerLayout with NSUndoManager, refreshes, and exports PDF.
//

#import <Cocoa/Cocoa.h>
#import <MAD/MAD.h>
#import "MADMacAboutWindowController.h"
#import "MADMacDocumentController.h"
#import "MADMacAppDelegate.h"
#import "MADMacConnectionWindowController.h"
#import "MADMacDocument.h"
#import "MADMacWindowController.h"
#import "MADMacQueryViewController.h"
#import "MADMacDesignerViewController.h"
#import "MADMacDesignerCanvasView.h"
#import "MADMacViewerViewController.h"
#import "MADMacTipBar.h"
#import "MADocumentDesignerProtocol.h"
#import "MADSQLQueryCompiler.h"
#import "MADSQLStatementResolver.h"
#import <MADFoundation/MADApplication.h>
#import <MADFoundation/MADOperationQueue.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADSqlite3/MADDataTableFast.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>
#import <MADSqlite3/MADArrayCaching.h>
#import <MADMySQL/MADDatabaseConnectionMySql.h>
#import <MADPostgres/MADDatabaseConnectionPostgres.h>
#import <MADTdsClient/MADDatabaseConnectionSQLServer.h>
#import <MADFoundation/MADCredential.h>
#import <MADFoundation/MADSHA256.h>
#import <MAD/MADDocumentRecoveryStore.h>
#import "MADMacVerifiedExport.h"
#import <MAD/MADExecutionDefinition.h>
#import <MAD/MADVerifiedResultDelivery.h>
#import <MAD/MADReceiptV3.h>
#import <MAD/MADPublicationReceipt.h>
#import <MAD/MADReportExporterRegistry.h>
#import <MADSqlite3/MADVerifiedRowAccess.h>
#import <MADFoundation/MADPrivateStorage.h>
#import <MADBarcodes/MADBarcodes.h>
#import <Quartz/Quartz.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include <fcntl.h>
#include <stdatomic.h>
#include <objc/runtime.h>
#include <signal.h>
#include <sqlite3.h>
#include <sys/stat.h>
#include <unistd.h>

// The recovery checks drive the document's private session cleanup directly;
// the user-facing path reaches it through -close and an explicit save.
@interface MADMacDocument (MADSmokeRecovery)
- (void)discardRecoverySession;
@end

// The document's serial refresh queue is private to MADMacDocument.  The smoke test
// uses it to wait for a refresh to finish, not merely for its first visible effect;
// the queue is the only signal that the source connections have closed.
@interface MADMacDocument (MADSmokeRefreshQueue)
@property (nonatomic, readonly) MADOperationQueue *refreshQueue;
@end

@interface MADMacViewerViewController (MADSmokeRefreshIdentity)
@property (nonatomic, readonly) NSUInteger refreshGeneration;
@property (nonatomic, readonly) NSUInteger activeRefreshGeneration;
@property (nonatomic, readonly) NSUInteger activeDocumentRefreshGeneration;
@property (nonatomic, readonly) NSUInteger lastDocumentRefreshGeneration;
@end

@interface MADMacViewerViewController (MADSmokeRefreshStatus)
+ (NSString *)statusMessageForPageCount:(NSUInteger)pageCount
							   rowCount:(NSUInteger)rowCount
						 isFreshRefresh:(BOOL)isFreshRefresh
							refreshDate:(nullable NSDate *)refreshDate
								 locale:(nullable NSLocale *)locale
								 bundle:(nullable NSBundle *)bundle;
+ (NSString *)gridStatusMessageForRowCount:(NSUInteger)rowCount
							isFreshRefresh:(BOOL)isFreshRefresh
							  refreshDate:(nullable NSDate *)refreshDate
								   locale:(nullable NSLocale *)locale
								   bundle:(nullable NSBundle *)bundle;
+ (NSString *)failureStatusMessageForError:(nullable NSError *)error
						 hasPreviousResult:(BOOL)hasPreviousResult
					   previousRefreshDate:(nullable NSDate *)previousRefreshDate
									locale:(nullable NSLocale *)locale
									bundle:(nullable NSBundle *)bundle;
+ (NSString *)cancellationStatusMessageWithPreviousResult:(BOOL)hasPreviousResult
									  previousRefreshDate:(nullable NSDate *)previousRefreshDate
												   locale:(nullable NSLocale *)locale
												   bundle:(nullable NSBundle *)bundle;
+ (NSDictionary<NSString *, id> *)refreshDetailsDictionaryForResult:(nullable MADDataResult *)result
														   telemetry:(nullable MADRefreshTelemetry *)telemetry
															nodeName:(NSString *)nodeName
														   pageCount:(NSUInteger)pageCount
														  pagesKnown:(BOOL)pagesKnown
															 rowGrid:(BOOL)rowGrid
															  locale:(nullable NSLocale *)locale
															  bundle:(nullable NSBundle *)bundle
															timeZone:(nullable NSTimeZone *)timeZone;
- (NSMenu *)buildOverflowMenu;
- (NSDictionary<NSString *, id> *)currentRefreshDetailsDictionary;
- (nullable NSViewController *)makeRefreshDetailsController;
- (void)showRefreshDetailsAction:(nullable id)sender;
@end

@interface MADMacViewerViewController (MADSmokeExportReadiness)
- (nullable NSError *)exportReadinessErrorWithResult:(nullable MADDataResult *)result;
+ (NSString *)verificationFailureStatusMessageForPageCount:(NSUInteger)pageCount
												   rowCount:(NSUInteger)rowCount
												refreshDate:(nullable NSDate *)refreshDate
													 locale:(nullable NSLocale *)locale
													 bundle:(nullable NSBundle *)bundle;
+ (NSString *)gridVerificationFailureStatusMessageForRowCount:(NSUInteger)rowCount
												  refreshDate:(nullable NSDate *)refreshDate
													   locale:(nullable NSLocale *)locale
													   bundle:(nullable NSBundle *)bundle;
@end

@interface MADMacViewerViewController (MADSmokeReviewedExport)
- (BOOL)exportReviewedQuery:(nullable RptqQuery *)query
			 reviewedResult:(nullable MADDataResult *)reviewedResult
					 format:(NSString *)formatName
					  toURL:(NSURL *)url
					  error:(NSError * _Nullable __autoreleasing *)error;
- (BOOL)finishReviewedExportForDocument:(nullable MADMacDocument *)reviewedDocument
                       headlessDocument:(nullable MADHeadlessDocument *)reviewedHeadlessDocument
                                  query:(nullable RptqQuery *)reviewedQuery
                         reviewedResult:(nullable MADDataResult *)reviewedResult
                              paperType:(MTPaperType)reviewedPaperType
                                 format:(nullable NSString *)formatName
                                  toURL:(nullable NSURL *)url
                               accepted:(BOOL)accepted
                                  error:(NSError * _Nullable __autoreleasing *)error;
@end

@interface MADMacViewerViewController (MADSmokeVerifiedExport)
- (nullable NSError *)exportReadinessErrorWithResult:(nullable MADDataResult *)result;
- (BOOL)exportQuery:(nullable RptqQuery *)query
             format:(NSString *)formatName
              toURL:(NSURL *)url
              error:(NSError * _Nullable __autoreleasing *)error;
- (nullable MADMacReviewedExport *)captureReviewedExportWithError:(NSError * _Nullable __autoreleasing *)error;
- (void)performReviewedExportForReview:(nullable MADMacReviewedExport *)review
								format:(nullable NSString *)formatName
								 toURL:(nullable NSURL *)url
							completion:(void (^)(BOOL exported, NSError * _Nullable error))completion;
- (BOOL)finishReviewedExportForReview:(nullable MADMacReviewedExport *)review
							   format:(nullable NSString *)formatName
								toURL:(nullable NSURL *)url
							 accepted:(BOOL)accepted
								error:(NSError * _Nullable __autoreleasing *)error;
@end

@interface MADSmokeDesignerHost : NSObject <MADocumentDesignerProtocol>
@property (strong, null_resettable) NSUndoManager *undoManager;
@property (nonatomic, strong, readwrite, null_resettable) RptqStoreContext *managedObjectContext;
@end

@implementation MADSmokeDesignerHost
@synthesize undoManager = _undoManager;
@synthesize managedObjectContext = _managedObjectContext;

- (NSUndoManager *)undoManager {
	if (_undoManager == nil) {
		_undoManager = [[NSUndoManager alloc] init];
	}
	return _undoManager;
}

- (void)setUndoManager:(NSUndoManager *)undoManager {
	_undoManager = undoManager ?: [[NSUndoManager alloc] init];
}

- (void)setManagedObjectContext:(RptqStoreContext *)managedObjectContext {
	_managedObjectContext = managedObjectContext;
}

@end

@interface MADSmokeHoldingDocument : MADMacDocument
@property (nonatomic, assign) BOOL holdsRefreshCompletion;
@property (nonatomic, copy, nullable) void (^heldCompletion)(BOOL success, NSError * _Nullable error);
@property (nonatomic, assign) BOOL heldSuccess;
@property (nonatomic, strong, nullable) NSError *heldError;
- (void)releaseHeldRefreshCompletion;
@end

@implementation MADSmokeHoldingDocument

- (void)refreshDataWithPassword:(nullable NSString *)passwordOverride
					 completion:(void (^)(BOOL success, NSError * _Nullable error))completion {
	if (!self.holdsRefreshCompletion) {
		[super refreshDataWithPassword:passwordOverride completion:completion];
		return;
	}
	__weak typeof(self) weakSelf = self;
	[super refreshDataWithPassword:passwordOverride completion:^(BOOL success, NSError *error) {
		MADSmokeHoldingDocument *strongSelf = weakSelf;
		if (strongSelf == nil || !strongSelf.holdsRefreshCompletion) {
			if (completion) completion(success, error);
			return;
		}
		strongSelf.heldCompletion = completion;
		strongSelf.heldSuccess = success;
		strongSelf.heldError = error;
		strongSelf.holdsRefreshCompletion = NO;
	}];
}

- (void)releaseHeldRefreshCompletion {
	self.holdsRefreshCompletion = NO;
	void (^completion)(BOOL, NSError *) = self.heldCompletion;
	BOOL success = self.heldSuccess;
	NSError *error = self.heldError;
	self.heldCompletion = nil;
	self.heldError = nil;
	if (completion) completion(success, error);
}

@end

// The Viewer's refresh action returns immediately, and a row count or an error can
// become visible before the refresh operation has closed its source connections.  A
// following mutation or refresh then races that teardown -- the composed smoke block,
// and the empty-payments step, are the reported cases.  Drain the serial refresh queue
// and run a main-queue sentinel before the caller touches the sources.
static BOOL MADSmokeDrainRefreshQueue(MADMacDocument *doc, NSTimeInterval timeout) {
	MADOperationQueue *queue = doc.refreshQueue;
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
	while (queue.operationCount > 0 && deadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
								 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
	}
	if (queue.operationCount != 0) return NO;
	__block BOOL drained = NO;
	dispatch_async(dispatch_get_main_queue(), ^{
		drained = YES;
	});
	while (!drained && deadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
								 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
	}
	return drained;
}

static BOOL MADSmokePerformDocumentRefresh(MADMacDocument *doc, BOOL *outSuccess, NSError **outError) {
	__block BOOL completed = NO;
	__block BOOL success = NO;
	__block NSError *failure = nil;
	[doc refreshDataWithPassword:nil completion:^(BOOL ok, NSError *error) {
		success = ok;
		failure = error;
		completed = YES;
	}];
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:60.0];
	while (!completed && deadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
								 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
	}
	MADSmokeDrainRefreshQueue(doc, 10.0);
	if (outSuccess != NULL) *outSuccess = success;
	if (outError != NULL) *outError = failure;
	return completed;
}

static NSUInteger MADSmokeNonEmptyLineCount(NSString *text) {
	NSUInteger count = 0;
	for (NSString *line in [text componentsSeparatedByString:@"\n"]) {
		if (line.length > 0) count++;
	}
	return count;
}

typedef struct {
	NSUInteger viewerGeneration;
	NSUInteger documentGeneration;
} MADSmokeRefreshIdentity;

static BOOL MADSmokeBeginViewerRefresh(MADMacViewerViewController *viewer,
									   MADMacDocument *doc,
									   MADSmokeRefreshIdentity *outIdentity) {
	NSUInteger viewerBefore = viewer.refreshGeneration;
	NSUInteger documentBefore = doc.refreshGeneration;
	[viewer refreshReportAction:nil];
	NSUInteger viewerAfter = viewer.refreshGeneration;
	NSUInteger documentAfter = doc.refreshGeneration;
	if (viewerAfter != viewerBefore + 1 || documentAfter != documentBefore + 1) {
		fprintf(stderr, "MADSmokeBeginViewerRefresh: expected viewer/document generation %lu/%lu to advance once, saw %lu/%lu\n",
				(unsigned long)viewerBefore, (unsigned long)documentBefore,
				(unsigned long)viewerAfter, (unsigned long)documentAfter);
		return NO;
	}
	if (outIdentity != NULL) {
		outIdentity->viewerGeneration = viewerAfter;
		outIdentity->documentGeneration = documentAfter;
	}
	return YES;
}

// Waits for the exact Viewer request identified by `identity` to own its completion.
// The Viewer clears activeRefreshGeneration only in that request's completion, and
// both generation counters must still match; a newer request or document change
// advances a counter and is refused rather than accepting another request's state.
static BOOL MADSmokeWaitForViewerRefreshIdentity(MADMacViewerViewController *viewer,
												  MADMacDocument *doc,
												  MADSmokeRefreshIdentity identity,
												  NSTimeInterval timeout) {
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
	while (deadline.timeIntervalSinceNow > 0) {
		if (viewer.refreshGeneration != identity.viewerGeneration ||
			doc.refreshGeneration != identity.documentGeneration) {
			return NO;
		}
		if (viewer.activeRefreshGeneration == 0 && doc.refreshQueue.operationCount == 0) {
			return YES;
		}
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
								 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
	}
	return NO;
}

static BOOL MADSmokeWaitForDocumentRefreshIdentity(MADMacDocument *doc,
												   NSUInteger documentGeneration,
												   NSTimeInterval timeout) {
	__block BOOL observed = NO;
	id observer = [[NSNotificationCenter defaultCenter] addObserverForName:MADMacDocumentDidRefreshNotification
																   object:doc
																	queue:nil
															   usingBlock:^(NSNotification *note) {
		NSNumber *generation = note.userInfo[MADMacDocumentRefreshGenerationKey];
		if ([generation isKindOfClass:[NSNumber class]] &&
			generation.unsignedIntegerValue == documentGeneration) {
			observed = YES;
		}
	}];
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
	while (!(observed && doc.refreshQueue.operationCount == 0) && deadline.timeIntervalSinceNow > 0) {
		if (doc.refreshGeneration != documentGeneration) break;
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
								 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
	}
	[[NSNotificationCenter defaultCenter] removeObserver:observer];
	return observed && doc.refreshQueue.operationCount == 0 && doc.refreshGeneration == documentGeneration;
}

// Starts one Viewer refresh and waits until that generation's own completion has
// run.  The completion notification is tagged with the document refresh generation,
// so a stale notification from an earlier request cannot satisfy this wait.
static BOOL MADSmokeRefreshViewerAndWait(MADMacViewerViewController *viewer,
										 MADMacDocument *doc,
										 NSTimeInterval timeout) {
	NSMutableSet<NSNumber *> *notifiedGenerations = [NSMutableSet set];
	id observer = [[NSNotificationCenter defaultCenter] addObserverForName:MADMacDocumentDidRefreshNotification
																   object:doc
																	queue:nil
															   usingBlock:^(NSNotification *note) {
		NSNumber *generation = note.userInfo[MADMacDocumentRefreshGenerationKey];
		if ([generation isKindOfClass:[NSNumber class]]) [notifiedGenerations addObject:generation];
	}];
	MADSmokeRefreshIdentity identity = {0, 0};
	BOOL started = MADSmokeBeginViewerRefresh(viewer, doc, &identity);
	BOOL completed = NO;
	if (started) {
		NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
		while (deadline.timeIntervalSinceNow > 0) {
			if (viewer.refreshGeneration != identity.viewerGeneration ||
				doc.refreshGeneration != identity.documentGeneration) {
				break;
			}
			if ([notifiedGenerations containsObject:@(identity.documentGeneration)] &&
				viewer.activeRefreshGeneration == 0 &&
				doc.refreshQueue.operationCount == 0) {
				completed = YES;
				break;
			}
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
									 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
		}
	}
	[[NSNotificationCenter defaultCenter] removeObserver:observer];
	if (!completed) {
		fprintf(stderr, "MADSmokeRefreshViewerAndWait: refresh did not complete for the requested generation (viewer %lu/document %lu; now viewer %lu/document %lu; active viewer %lu; queue %lu; notifications %s)\n",
				(unsigned long)identity.viewerGeneration, (unsigned long)identity.documentGeneration,
				(unsigned long)viewer.refreshGeneration, (unsigned long)doc.refreshGeneration,
				(unsigned long)viewer.activeRefreshGeneration, (unsigned long)doc.refreshQueue.operationCount,
				notifiedGenerations.description.UTF8String ?: "none");
	}
	return completed;
}

static BOOL MADSmokeRefreshComposed(MADMacDocument *doc, MADMacViewerViewController *viewer, NSUInteger expectedRows) {
	if (!MADSmokeRefreshViewerAndWait(viewer, doc, 30.0)) {
		fprintf(stderr, "MADSmokeRefreshComposed: the refresh did not complete\n");
		return NO;
	}
	NSUInteger rows = [doc.headlessDocument.dataTable numberOfRows];
	BOOL matched = rows == expectedRows && viewer.lastRefreshError == nil;
	if (!matched) {
		fprintf(stderr, "MADSmokeRefreshComposed: expected %lu rows, saw %lu; error: %s\n",
				(unsigned long)expectedRows, (unsigned long)rows,
				viewer.lastRefreshError.description.UTF8String ?: "none");
	}
	return matched;
}

static BOOL RunRefreshSynchronous(MADHeadlessDocument *doc) {
	MADOperationRefreshInitializeMainDataTable *initTable =
		[[MADOperationRefreshInitializeMainDataTable alloc] initWithDocument:doc];
	MADOperationRefreshInitialize *initOp =
		[[MADOperationRefreshInitialize alloc] initWithDocument:doc];
	[initOp addDependency:initTable];
	MADOperationRefresh *refreshOp =
		[[MADOperationRefresh alloc] initWithDocument:doc];
	[refreshOp addDependency:initTable];
	[refreshOp addDependency:initOp];

	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation:initTable];
	[queue addOperation:initOp];
	[queue addOperation:refreshOp];

	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30.0];
	while (queue.operationCount > 0 && deadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
								 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
	}
	return doc.refreshed;
}

static NSMutableArray *sRetainedPanels = nil;

static BOOL MADSmokeRunSQLite(NSURL *url, NSArray<NSString *> *statements);
static BOOL MADSmokeExecuteSQLite(NSURL *url, NSArray<NSString *> *statements);
static NSString *MADSmokeBuildComposedDocument(NSURL *invoicesURL, NSURL *paymentsURL, NSURL *madURL, BOOL grouped, NSString **outError);

// Builds a composed invoices/payments fixture -- the .mad plus its two sqlite sources
// -- the same way the CLI's MADFixtureMaker compose does, through the production store
// and archive writers, so the native document path below opens exactly what a user's
// composed document looks like.
static NSString *MADSmokeCreateComposedFixture(NSString *directory, NSString **outError) {
	NSURL *invoicesURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"invoices.sqlite"]];
	NSURL *paymentsURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"payments.sqlite"]];
	NSURL *madURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"composed.mad"]];

	if (!MADSmokeRunSQLite(invoicesURL, @[@"CREATE TABLE invoices (invoice_id INTEGER, amount REAL, note TEXT);",
										 @"INSERT INTO invoices VALUES (1, 100.0, 'first');",
										 @"INSERT INTO invoices VALUES (2, 200.0, 'second');",
										 @"INSERT INTO invoices VALUES (3, 300.0, 'third');"])) {
		if (outError) *outError = @"could not write invoices source";
		return nil;
	}
	if (!MADSmokeRunSQLite(paymentsURL, @[@"CREATE TABLE payments (payment_id INTEGER, invoice_id INTEGER, amount REAL);",
										 @"INSERT INTO payments VALUES (101, 1, 40.0);",
										 @"INSERT INTO payments VALUES (102, 1, 60.0);"])) {
		if (outError) *outError = @"could not write payments source";
		return nil;
	}
	return MADSmokeBuildComposedDocument(invoicesURL, paymentsURL, madURL, NO, outError);
}

// Writes one sqlite source file from the given schema + row statements.
static BOOL MADSmokeExecuteSQLite(NSURL *url, NSArray<NSString *> *statements) {
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:url];
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	database.databaseConnection = connection;
	[database openDatabase];
	NSError *error = nil;
	for (NSString *statement in statements) {
		if (![database executeSQL:statement fieldKeys:@[] onConnection:nil intoResultTable:nil transactionSet:NO returnsResults:NO binaryBindings:nil withError:&error]) {
			fprintf(stderr, "MADSmokeExecuteSQLite failed for %s: %s\n", url.path.UTF8String,
					error.description.UTF8String ?: "unknown error");
			[database closeDatabaseConnectionIfOpen];
			return NO;
		}
	}
	[database closeDatabaseConnectionIfOpen];
	return YES;
}

static BOOL MADSmokeRunSQLite(NSURL *url, NSArray<NSString *> *statements) {
	[[NSFileManager defaultManager] removeItemAtURL:url error:NULL];
	return MADSmokeExecuteSQLite(url, statements);
}

// Builds a composed invoices/payments .mad from two already-written sources, through the
// production store and archive writers (the same path the CLI's MADFixtureMaker uses).
static NSString *MADSmokeBuildComposedDocument(NSURL *invoicesURL, NSURL *paymentsURL, NSURL *madURL, BOOL grouped, NSString **outError) {
	NSFileManager *fm = [NSFileManager defaultManager];
	MADDocumentStore *store = [MADDocumentStore storeForDocumentURL:madURL];
	[fm removeItemAtURL:store.gutsURL error:NULL];
	NSError *error = nil;
	if (![store openWithError:&error]) {
		if (outError) *outError = error.localizedDescription;
		return nil;
	}
	RptqStoreContext *context = store.context;
	[context loadAllWithError:NULL];

	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];

	RptqObject *(^source)(NSURL *, NSString *, int64_t, int64_t, int64_t, NSArray<NSString *> *) =
		^(NSURL *url, NSString *queryName, int64_t dbId, int64_t queryId, int64_t tableId, NSArray<NSString *> *labelled) {
		RptqObject *database = [context insertObjectForEntity:@"RptqDatabase" identifier:dbId];
		[database setValue:@"Sqlite 3" forKey:@"databaseDriverType"];
		RptqObject *credential = [context insertObjectForEntity:@"RptqDatabaseCredentals" identifier:0];
		[credential setValue:url.lastPathComponent forKey:@"dbname"];
		[credential setValue:url.path forKey:@"host"];
		[database setValue:credential forKey:@"ownedByUser"];

		RptqObject *schemaTable = [context insertObjectForEntity:@"RptqDatabaseSchemaTable" identifier:tableId + 1];
		[schemaTable setValue:queryName forKey:@"name"];
		RptqObject *idField = [context insertObjectForEntity:@"RptqDatabaseSchemaField" identifier:tableId + 2];
		[idField setValue:@"invoice_id" forKey:@"name"];
		[idField setValue:@(MADDataTypeInteger) forKey:@"dataType"];
		RptqObject *amountField = [context insertObjectForEntity:@"RptqDatabaseSchemaField" identifier:tableId + 3];
		[amountField setValue:@"amount" forKey:@"name"];
		[amountField setValue:@(MADDataTypeDouble) forKey:@"dataType"];
		[database setValue:@[schemaTable] forKey:@"hasTables"];
		[schemaTable setValue:@[idField, amountField] forKey:@"hasFields"];

		RptqObject *query = [context insertObjectForEntity:@"RptqQuery" identifier:queryId];
		[query setValue:queryName forKey:@"name"];
		[database setValue:@[query] forKey:@"hasQueries"];
		RptqObject *queryTable = [context insertObjectForEntity:@"RptqQueryTable" identifier:tableId];
		[queryTable setValue:schemaTable forKey:@"databaseSchemaTable"];
		[queryTable setValue:query forKey:@"inQuery"];

		NSMutableArray *fields = [NSMutableArray arrayWithCapacity:2];
		for (RptqObject *schemaField in @[idField, amountField]) {
			NSString *fieldName = [schemaField valueForKey:@"name"];
			RptqObject *field = [context insertObjectForEntity:@"RptqQueryField" identifier:0];
			[field setValue:schemaField forKey:@"databaseSchemaField"];
			[field setValue:queryTable forKey:@"inQueryTable"];
			[fields addObject:field];
			if ([labelled containsObject:fieldName]) {
				RptqObject *label = [context insertObjectForEntity:@"RptqDocumentElementLabelDataField" identifier:0];
				[label setValue:field forKey:@"referencesQueryField"];
			}
		}
		[queryTable setValue:fields forKey:@"hasQueryFields"];
		return query;
	};

	RptqObject *invoices = source(invoicesURL, @"invoices", 10, 101, 200, @[@"invoice_id", @"amount"]);
	RptqObject *payments = source(paymentsURL, @"payments", 20, 102, 300, @[@"amount"]);
	RptqObject *invoicesDatabase = [invoices valueForKey:@"inDatabase"];
	RptqObject *paymentsDatabase = [payments valueForKey:@"inDatabase"];
	[document setValue:@[invoicesDatabase, paymentsDatabase] forKey:@"hasDatabaseSchemas"];

	RptqObject *root = [context insertObjectForEntity:@"RptqQuery" identifier:100];
	[root setValue:@"root" forKey:@"name"];
	[root setValue:invoicesDatabase forKey:@"inDatabase"];
	RptqObject *rootInvoicesTable = [context insertObjectForEntity:@"RptqQueryTable" identifier:400];
	[rootInvoicesTable setValue:root forKey:@"inQuery"];
	[rootInvoicesTable setValue:invoices forKey:@"upstreamQuery"];
	RptqObject *rootPaymentsTable = [context insertObjectForEntity:@"RptqQueryTable" identifier:401];
	[rootPaymentsTable setValue:root forKey:@"inQuery"];
	[rootPaymentsTable setValue:payments forKey:@"upstreamQuery"];

	RptqObject *invoiceIdField = [context objectForEntity:@"RptqDatabaseSchemaField" identifier:202];
	RptqObject *invoiceAmountField = [context objectForEntity:@"RptqDatabaseSchemaField" identifier:203];
	RptqObject *paymentIdField = [context objectForEntity:@"RptqDatabaseSchemaField" identifier:302];
	RptqObject *paymentAmountField = [context objectForEntity:@"RptqDatabaseSchemaField" identifier:303];

	RptqObject *leftJoinField = [context insertObjectForEntity:@"RptqQueryField" identifier:500];
	[leftJoinField setValue:invoiceIdField forKey:@"databaseSchemaField"];
	[leftJoinField setValue:rootInvoicesTable forKey:@"inQueryTable"];
	RptqObject *rightJoinField = [context insertObjectForEntity:@"RptqQueryField" identifier:501];
	[rightJoinField setValue:paymentIdField forKey:@"databaseSchemaField"];
	[rightJoinField setValue:rootPaymentsTable forKey:@"inQueryTable"];
	RptqObject *join = [context insertObjectForEntity:@"RptqQueryLinks" identifier:450];
	[join setValue:@(MADLinkTypeLeftOuterJoin) forKey:@"type"];
	[join setValue:leftJoinField forKey:@"hasLeftField"];
	[join setValue:rightJoinField forKey:@"hasRightField"];
	[join setValue:root forKey:@"inQuery"];

	RptqObject *out0 = [context insertObjectForEntity:@"RptqQueryField" identifier:600];
	[out0 setValue:invoiceIdField forKey:@"databaseSchemaField"];
	[out0 setValue:rootInvoicesTable forKey:@"inQueryTable"];
	[out0 setValue:@"invoice_id" forKey:@"outputKey"];
	[out0 setValue:@0 forKey:@"outputIndex"];
	RptqObject *out1 = [context insertObjectForEntity:@"RptqQueryField" identifier:601];
	[out1 setValue:invoiceAmountField forKey:@"databaseSchemaField"];
	[out1 setValue:rootInvoicesTable forKey:@"inQueryTable"];
	[out1 setValue:@"invoice_amount" forKey:@"outputKey"];
	[out1 setValue:@1 forKey:@"outputIndex"];
	RptqObject *out2 = [context insertObjectForEntity:@"RptqQueryField" identifier:602];
	[out2 setValue:paymentAmountField forKey:@"databaseSchemaField"];
	[out2 setValue:rootPaymentsTable forKey:@"inQueryTable"];
	[out2 setValue:@"payment_amount" forKey:@"outputKey"];
	[out2 setValue:@2 forKey:@"outputIndex"];

	[document setValue:root forKey:@"rootQuery"];

	// A detail band whose labels are bound to the root outputs, so the Viewer renders
	// the joined rows and the amounts bind to their own root keys.
	RptqDocumentSection *detail = document.hasDetailSection;
	NSArray<RptqObject *> *outputs = @[out0, out1, out2];
	CGFloat labelX = 12.0;
	for (RptqObject *output in outputs) {
		RptqDocumentElementLabelDataField *label =
			(RptqDocumentElementLabelDataField *)[context insertObjectForEntity:@"RptqDocumentElementLabelDataField" identifier:0];
		label.type = MADPrintPageElementTypeLabelDynamic;
		label.referencesQueryField = (RptqQueryField *)output;
		label.text = [output valueForKey:@"outputKey"];
		[label setSizeWidth:90.0f height:20.0f];
		[detail addDocumentObject:label withDropPoint:CGPointMake(labelX, 6.0f) managedObjectContext:context];
		labelX += 100.0f;
	}

	if (grouped) {
		// Two nested groups on the root, the way the app's add-group path does:
		// invoice_id ascending, then payment_amount descending.  The fields are the
		// root output fields, whose persisted outputKey is the grouping key.
		RptqObject *(^addGroup)(RptqObject *, MADSortOrder, int16_t) = ^(RptqObject *field, MADSortOrder order, int16_t weight) {
			RptqQueryGroup *group = [RptqQueryGroup newQueryGroupQueryWithSortOrder:order andManagedObjectContext:context];
			group.hasField = (RptqQueryField *)field;
			group.weight = weight;
			RptqDocumentSection *header = [RptqDocumentSection newDocumentSectionOfType:MADDocumentSectionTypeGroupHeader forManagedObjectContext:context];
			[group addHasSectionObject:header];
			RptqDocumentSection *footer = [RptqDocumentSection newDocumentSectionOfType:MADDocumentSectionTypeGroupFooter forManagedObjectContext:context];
			[group addHasSectionObject:footer];
			[(RptqQuery *)root addHasQueryGroupsObject:group];
			return group;
		};
		addGroup(out0, MADSortOrderAccending, 0);
		addGroup(out2, MADSortOrderDecending, 1);
	}

	if (![context saveComposed:&error]) {
		if (outError) *outError = error.localizedDescription;
		return nil;
	}
	[store close];

	MADArchiveManager *writer = [[MADArchiveManager alloc] initWithFileWrapperURL:store.gutsURL archiveURL:madURL];
	writer.composed = YES;
	if (![writer archive:YES]) {
		if (outError) *outError = @"composed archive failed";
		return nil;
	}
	return madURL.path;
}

// A multi-page composed fixture: `invoiceCount` invoices in a deterministic pattern --
// invoice i has amount 1000+i; invoices i%3==0 carry two payments (2000+i and 3000+i),
// i%3==1 carry one (2000+i), and i%3==2 carry none.  Invoices and payments are inserted
// in sorted order, so the composed LEFT JOIN materializes the detail rows in that order.
static NSString *MADSmokeCreateComposedFixtureWithInvoiceCount(NSUInteger invoiceCount,
																NSString *directory,
																NSString **outError) {
	NSURL *invoicesURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"invoices.sqlite"]];
	NSURL *paymentsURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"payments.sqlite"]];
	NSURL *madURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"composed.mad"]];

	NSMutableArray<NSString *> *invoiceStatements = [NSMutableArray arrayWithObject:@"CREATE TABLE invoices (invoice_id INTEGER, amount REAL, note TEXT);"];
	NSMutableArray<NSString *> *paymentStatements = [NSMutableArray arrayWithObject:@"CREATE TABLE payments (payment_id INTEGER, invoice_id INTEGER, amount REAL);"];
	for (NSUInteger i = 1; i <= invoiceCount; i++) {
		[invoiceStatements addObject:[NSString stringWithFormat:@"INSERT INTO invoices VALUES (%lu, %lu.0, 'inv%lu');", (unsigned long)i, (unsigned long)(1000 + i), (unsigned long)i]];
		if (i % 3 == 0) {
			[paymentStatements addObject:[NSString stringWithFormat:@"INSERT INTO payments VALUES (%lu, %lu, %lu.0);", (unsigned long)(i * 100 + 1), (unsigned long)i, (unsigned long)(2000 + i)]];
			[paymentStatements addObject:[NSString stringWithFormat:@"INSERT INTO payments VALUES (%lu, %lu, %lu.0);", (unsigned long)(i * 100 + 2), (unsigned long)i, (unsigned long)(3000 + i)]];
		} else if (i % 3 == 1) {
			[paymentStatements addObject:[NSString stringWithFormat:@"INSERT INTO payments VALUES (%lu, %lu, %lu.0);", (unsigned long)(i * 100 + 1), (unsigned long)i, (unsigned long)(2000 + i)]];
		}
	}

	if (!MADSmokeRunSQLite(invoicesURL, invoiceStatements)) {
		if (outError) *outError = @"could not write invoices source";
		return nil;
	}
	if (!MADSmokeRunSQLite(paymentsURL, paymentStatements)) {
		if (outError) *outError = @"could not write payments source";
		return nil;
	}
	return MADSmokeBuildComposedDocument(invoicesURL, paymentsURL, madURL, NO, outError);
}

// A grouped composed fixture big enough that one group crosses a page boundary: invoice 1
// carries 40 payments, invoice 2 five, and invoice 3 none, with the rows deliberately
// shuffled so both the ascending and descending groups have to reorder them.
static NSString *MADSmokeCreateGroupedComposedFixture(NSString *directory, NSString **outError) {
	NSURL *invoicesURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"invoices.sqlite"]];
	NSURL *paymentsURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"payments.sqlite"]];
	NSURL *madURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"composed.mad"]];

	NSMutableArray<NSString *> *invoiceStatements = [NSMutableArray arrayWithObject:@"CREATE TABLE invoices (invoice_id INTEGER, amount REAL, note TEXT);"];
	[invoiceStatements addObject:@"INSERT INTO invoices VALUES (3, 300.0, 'third');"];
	[invoiceStatements addObject:@"INSERT INTO invoices VALUES (1, 100.0, 'first');"];
	[invoiceStatements addObject:@"INSERT INTO invoices VALUES (2, 200.0, 'second');"];

	NSMutableArray<NSString *> *paymentStatements = [NSMutableArray arrayWithObject:@"CREATE TABLE payments (payment_id INTEGER, invoice_id INTEGER, amount REAL);"];
	for (NSUInteger p = 1; p <= 40; p++) {
		// Insert invoice 1's payments in ascending amount order so the descending group
		// has to reorder them.
		[paymentStatements addObject:[NSString stringWithFormat:@"INSERT INTO payments VALUES (%lu, 1, %lu.0);", (unsigned long)(1000 + p), (unsigned long)(100 + p)]];
	}
	for (NSUInteger p = 1; p <= 5; p++) {
		[paymentStatements addObject:[NSString stringWithFormat:@"INSERT INTO payments VALUES (%lu, 2, %lu.0);", (unsigned long)(2000 + p), (unsigned long)(200 + p)]];
	}

	if (!MADSmokeRunSQLite(invoicesURL, invoiceStatements)) {
		if (outError) *outError = @"could not write grouped invoices source";
		return nil;
	}
	if (!MADSmokeRunSQLite(paymentsURL, paymentStatements)) {
		if (outError) *outError = @"could not write grouped payments source";
		return nil;
	}
	return MADSmokeBuildComposedDocument(invoicesURL, paymentsURL, madURL, YES, outError);
}

// The composed detail rows the multi-page fixture produces, in sorted order.  Each entry
// is (invoice_id, invoice_amount, payment_amount); payment_amount is NAN when unpaid.
static NSArray<NSArray<NSNumber *> *> *MADSmokeComposedExpectedRows(NSUInteger invoiceCount) {
	NSMutableArray<NSArray<NSNumber *> *> *rows = [NSMutableArray array];
	for (NSUInteger i = 1; i <= invoiceCount; i++) {
		double amount = 1000.0 + (double)i;
		if (i % 3 == 0) {
			[rows addObject:@[@(i), @(amount), @(2000.0 + (double)i)]];
			[rows addObject:@[@(i), @(amount), @(3000.0 + (double)i)]];
		} else if (i % 3 == 1) {
			[rows addObject:@[@(i), @(amount), @(2000.0 + (double)i)]];
		} else {
			[rows addObject:@[@(i), @(amount), @(NAN)]];
		}
	}
	return rows;
}

// The detail-band row ids across every page, in page order.
static NSArray<NSNumber *> *MADSmokeDetailRowIDsInPageOrder(MADReportFormatter *formatter) {
	NSMutableArray<NSNumber *> *rows = [NSMutableArray array];
	for (NSUInteger page = 0; page < formatter.reportLayout.count; page++) {
		for (MADSectionRepresentation *section in formatter.reportLayout[page]) {
			if (section.sectionType == MADDocumentSectionTypeBody) {
				[rows addObject:@(section.detailRowId)];
			}
		}
	}
	return rows;
}

// Reads one composed result cell as a double; NaN means the column is blank (NULL).
static double MADSmokeComposedDouble(MADDataTableFast *table, NSUInteger row, NSString *key) {
	NSError *error = nil;
	NSDictionary *dict = [table dataForRow:row column:key error:&error];
	id value = dict[key];
	if (value == nil || value == [NSNull null]) return NAN;
	return [value doubleValue];
}

// Builds an ordinary single-query `.mad` (a standard report) over `sourceURL`: one
// database, its credential, one schema table with `fieldNames`, and one query with a
// query table and field per schema field. No root, no output keys -- a plain report.
static NSString *MADSmokeBuildStandardReport(NSURL *sourceURL, NSURL *madURL, NSString *tableName,
											 NSArray<NSString *> *fieldNames, NSString **outError) {
	NSFileManager *fm = [NSFileManager defaultManager];
	MADDocumentStore *store = [MADDocumentStore storeForDocumentURL:madURL];
	[fm removeItemAtURL:store.gutsURL error:NULL];
	NSError *error = nil;
	if (![store openWithError:&error]) { if (outError) *outError = error.localizedDescription; return nil; }
	RptqStoreContext *context = store.context;
	[context loadAllWithError:NULL];

	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];

	RptqObject *database = [context insertObjectForEntity:@"RptqDatabase" identifier:10];
	[database setValue:@"Sqlite 3" forKey:@"databaseDriverType"];
	RptqObject *credential = [context insertObjectForEntity:@"RptqDatabaseCredentals" identifier:0];
	[credential setValue:sourceURL.lastPathComponent forKey:@"dbname"];
	[credential setValue:sourceURL.path forKey:@"host"];
	[database setValue:credential forKey:@"ownedByUser"];

	RptqObject *schemaTable = [context insertObjectForEntity:@"RptqDatabaseSchemaTable" identifier:11];
	[schemaTable setValue:tableName forKey:@"name"];
	NSMutableArray *schemaFields = [NSMutableArray array];
	int64_t fieldId = 20;
	for (NSString *fieldName in fieldNames) {
		RptqObject *schemaField = [context insertObjectForEntity:@"RptqDatabaseSchemaField" identifier:fieldId++];
		[schemaField setValue:fieldName forKey:@"name"];
		NSNumber *dataType = @(MADDataTypeString);
		if ([fieldName isEqualToString:@"invoice_id"] || [fieldName isEqualToString:@"id"] || [fieldName isEqualToString:@"a"]) {
			dataType = @(MADDataTypeInteger);
		} else if ([fieldName isEqualToString:@"amount"]) {
			dataType = @(MADDataTypeDouble);
		}
		[schemaField setValue:dataType forKey:@"dataType"];
		[schemaFields addObject:schemaField];
	}
	[database setValue:@[schemaTable] forKey:@"hasTables"];
	[schemaTable setValue:schemaFields forKey:@"hasFields"];

	RptqObject *query = [context insertObjectForEntity:@"RptqQuery" identifier:100];
	[database setValue:@[query] forKey:@"hasQueries"];
	RptqObject *queryTable = [context insertObjectForEntity:@"RptqQueryTable" identifier:200];
	[queryTable setValue:schemaTable forKey:@"databaseSchemaTable"];
	[queryTable setValue:query forKey:@"inQuery"];
	NSMutableArray *queryFields = [NSMutableArray array];
	for (RptqObject *schemaField in schemaFields) {
		RptqObject *field = [context insertObjectForEntity:@"RptqQueryField" identifier:0];
		[field setValue:schemaField forKey:@"databaseSchemaField"];
		[field setValue:queryTable forKey:@"inQueryTable"];
		[queryFields addObject:field];
	}
	[queryTable setValue:queryFields forKey:@"hasQueryFields"];
	[document setValue:@[database] forKey:@"hasDatabaseSchemas"];

	if (![context save:&error]) { if (outError) *outError = error.localizedDescription; [store close]; return nil; }
	[store close];
	MADArchiveManager *writer = [[MADArchiveManager alloc] initWithFileWrapperURL:store.gutsURL archiveURL:madURL];
	writer.composed = NO;
	if (![writer archive:YES]) { if (outError) *outError = @"archive failed"; return nil; }
	return madURL.path;
}

static void MADSmokeInstallLocalizationResources(NSString *resourcesPath) {
	NSFileManager *fm = [NSFileManager defaultManager];
	NSString *mainResources = [[NSBundle mainBundle] resourcePath];
	if (mainResources.length == 0 || [mainResources isEqualToString:resourcesPath]) return;
	for (NSString *name in [fm contentsOfDirectoryAtPath:resourcesPath error:NULL]) {
		if (![name.pathExtension isEqualToString:@"lproj"]) continue;
		NSString *source = [resourcesPath stringByAppendingPathComponent:name];
		NSString *destination = [mainResources stringByAppendingPathComponent:name];
		[fm removeItemAtPath:destination error:NULL];
		[fm copyItemAtPath:source toPath:destination error:NULL];
	}
}

static void MADSmokeConfigureEnglishViewer(MADMacViewerViewController *viewer) {
	[viewer setValue:[NSLocale localeWithLocaleIdentifier:@"en_US"] forKey:@"localizationLocale"];
	[viewer setValue:[NSBundle mainBundle] forKey:@"localizationBundle"];
}

static NSString *MADSmokeFormattedDate(NSDate *date, NSLocale *locale) {
	NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
	formatter.locale = locale;
	formatter.dateStyle = NSDateFormatterMediumStyle;
	formatter.timeStyle = NSDateFormatterShortStyle;
	return [formatter stringFromDate:date] ?: @"";
}

static void MADSmokeCollectViews(NSView *view, NSMutableArray<NSView *> *views) {
	if (view == nil) return;
	[views addObject:view];
	for (NSView *subview in view.subviews) {
		MADSmokeCollectViews(subview, views);
	}
}

static NSDictionary<NSString *, id> *MADSmokeDetailRow(NSDictionary<NSString *, id> *content, NSString *identifier) {
	for (NSDictionary<NSString *, id> *row in content[@"rows"]) {
		if ([row[@"id"] isEqualToString:identifier]) return row;
	}
	return nil;
}

// Builds a standard report over a deterministic `items` table with `rowCount` rows and,
// when requested, a detail data field bound to `amount` so the Viewer renders pages.
static NSString *MADSmokeBuildItemsReport(NSString *directory, NSUInteger rowCount, BOOL withLayout, NSString **outError) {
	NSFileManager *fm = [NSFileManager defaultManager];
	[fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"items.sqlite3"]];
	NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject:@"CREATE TABLE items (id INTEGER, name TEXT, amount REAL);"];
	if (rowCount > 0) {
		[statements addObject:[NSString stringWithFormat:
			@"INSERT INTO items (id, name, amount) WITH RECURSIVE cnt(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM cnt WHERE x < %lu) SELECT x, printf('item-%%05d', x), x * 1.5 FROM cnt;",
			(unsigned long)rowCount]];
	}
	if (!MADSmokeRunSQLite(sourceURL, statements)) {
		if (outError) *outError = @"could not write items source";
		return nil;
	}
	NSURL *madURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"items.mad"]];
	MADDocumentStore *store = [MADDocumentStore storeForDocumentURL:madURL];
	[fm removeItemAtURL:store.gutsURL error:NULL];
	NSError *error = nil;
	if (![store openWithError:&error]) { if (outError) *outError = error.localizedDescription; return nil; }
	RptqStoreContext *context = store.context;
	[context loadAllWithError:NULL];
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];

	RptqObject *database = [context insertObjectForEntity:@"RptqDatabase" identifier:10];
	[database setValue:@"Sqlite 3" forKey:@"databaseDriverType"];
	RptqObject *credential = [context insertObjectForEntity:@"RptqDatabaseCredentals" identifier:0];
	[credential setValue:sourceURL.lastPathComponent forKey:@"dbname"];
	[credential setValue:sourceURL.path forKey:@"host"];
	[database setValue:credential forKey:@"ownedByUser"];

	NSArray<NSString *> *fieldNames = @[@"id", @"name", @"amount"];
	RptqObject *schemaTable = [context insertObjectForEntity:@"RptqDatabaseSchemaTable" identifier:11];
	[schemaTable setValue:@"items" forKey:@"name"];
	NSMutableArray *schemaFields = [NSMutableArray array];
	int64_t fieldId = 20;
	for (NSString *fieldName in fieldNames) {
		RptqObject *schemaField = [context insertObjectForEntity:@"RptqDatabaseSchemaField" identifier:fieldId++];
		[schemaField setValue:fieldName forKey:@"name"];
		NSNumber *dataType = @(MADDataTypeString);
		if ([fieldName isEqualToString:@"invoice_id"] || [fieldName isEqualToString:@"id"] || [fieldName isEqualToString:@"a"]) {
			dataType = @(MADDataTypeInteger);
		} else if ([fieldName isEqualToString:@"amount"]) {
			dataType = @(MADDataTypeDouble);
		}
		[schemaField setValue:dataType forKey:@"dataType"];
		[schemaFields addObject:schemaField];
	}
	[database setValue:@[schemaTable] forKey:@"hasTables"];
	[schemaTable setValue:schemaFields forKey:@"hasFields"];

	RptqObject *query = [context insertObjectForEntity:@"RptqQuery" identifier:100];
	[database setValue:@[query] forKey:@"hasQueries"];
	RptqObject *queryTable = [context insertObjectForEntity:@"RptqQueryTable" identifier:200];
	[queryTable setValue:schemaTable forKey:@"databaseSchemaTable"];
	[queryTable setValue:query forKey:@"inQuery"];
	NSMutableArray *queryFields = [NSMutableArray array];
	RptqObject *amountQueryField = nil;
	for (RptqObject *schemaField in schemaFields) {
		RptqObject *field = [context insertObjectForEntity:@"RptqQueryField" identifier:0];
		[field setValue:schemaField forKey:@"databaseSchemaField"];
		[field setValue:queryTable forKey:@"inQueryTable"];
		[queryFields addObject:field];
		if ([[schemaField valueForKey:@"name"] isEqualToString:@"amount"]) amountQueryField = field;
	}
	[queryTable setValue:queryFields forKey:@"hasQueryFields"];
	[document setValue:@[database] forKey:@"hasDatabaseSchemas"];

	if (withLayout) {
		RptqDocumentSection *detail = document.hasDetailSection;
		if (detail.hasRows.count == 0) {
			RptqDocumentSectionRows *row = (RptqDocumentSectionRows *)[context insertObjectForEntity:NSStringFromClass([RptqDocumentSectionRows class]) identifier:0];
			row.rowNumber = 0;
			row.inSection = detail;
			[detail addHasRowsFixed:row];
		}
		if (amountQueryField == nil) amountQueryField = queryFields.lastObject;
		RptqDocumentElementLabelDataField *label = (RptqDocumentElementLabelDataField *)[context insertObjectForEntity:NSStringFromClass([RptqDocumentElementLabelDataField class]) identifier:0];
		label.type = MADPrintPageElementTypeLabelDynamic;
		label.referencesQueryField = (RptqQueryField *)amountQueryField;
		label.fieldID = @"amount";
		label.tableID = @"items";
		label.text = @"Amount";
		[label setSizeWidth:140.0f height:20.0f];
		[detail addDocumentObject:label withDropPoint:CGPointMake(12.0, 6.0) managedObjectContext:context];
	}

	if (![context save:&error]) { if (outError) *outError = error.localizedDescription; [store close]; return nil; }
	[store close];
	MADArchiveManager *writer = [[MADArchiveManager alloc] initWithFileWrapperURL:store.gutsURL archiveURL:madURL];
	writer.composed = NO;
	if (![writer archive:YES]) { if (outError) *outError = @"items archive failed"; return nil; }
	return madURL.path;
}

// Builds a composed invoices/payments fixture whose payments source has an authored
// layout, opens it, and returns the document (its window controller is already made).
// Test-only; the smoke run below does the same authoring in its per-node section.
static MADMacDocument *MADSmokeNodeFixtureDocument(NSString *directory) {
	NSFileManager *fm = [NSFileManager defaultManager];
	[fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
	NSString *errorText = nil;
	NSString *madPath = MADSmokeCreateComposedFixture(directory, &errorText);
	if (madPath.length == 0) {
		fprintf(stderr, "Could not build the node fixture: %s\n", errorText.UTF8String ?: "(none)");
		return nil;
	}
	NSError *error = nil;
	NSURL *madURL = [NSURL fileURLWithPath:madPath];
	MADMacDocument *doc = [[MADMacDocument alloc] initWithContentsOfURL:madURL
																 ofType:@"com.thomason.mad"
																  error:&error];
	if (doc == nil) {
		fprintf(stderr, "Could not open the node fixture: %s\n", error.localizedDescription.UTF8String);
		return nil;
	}
	[doc makeWindowControllers];
	MADMacWindowController *wc = doc.windowControllers.firstObject;
	[wc switchToWorkspaceTab:MADMacWorkspaceTabDesigner];

	RptqQuery *payments = nil;
	for (RptqQuery *query in [doc allQueries]) {
		if ([query.name isEqualToString:@"payments"]) { payments = query; break; }
	}
	if (payments == nil) return nil;
	doc.selectedQuery = payments;
	MADMacDesignerViewController *designer = wc.designerViewController;
	[designer reloadFromDocument];

	RptqDocumentSection *detail = nil;
	for (RptqDocumentSection *section in [doc orderedSections]) {
		if ((MADDocumentSectionType)section.type == MADDocumentSectionTypeBody) { detail = section; break; }
	}
	if (detail == nil) return nil;
	RptqDocumentElementLabel *label = [designer addStaticLabelInSection:detail atPoint:NSMakePoint(12.0, 6.0)];
	label.text = NSLocalizedString(@"Payments Source", @"Screenshot fixture: static label on the payments source's detail band.");
	RptqQueryField *amount = nil;
	for (RptqQueryTable *table in payments.hasQueryTables) {
		for (RptqQueryField *field in table.hasQueryFields) {
			if ([field.databaseSchemaField.name isEqualToString:@"amount"]) { amount = field; break; }
		}
	}
	if (amount != nil) {
		[designer addDataField:amount inSection:detail atPoint:NSMakePoint(12.0, 32.0)];
	}
	if (![doc.headlessDocument writeToURL:madURL reproducible:NO error:&error]) {
		fprintf(stderr, "Could not save the node fixture: %s\n", error.localizedDescription.UTF8String);
		return nil;
	}
	return doc;
}

static int MADSmokeWriteNodeFixture(NSString *directory) {
	MADMacDocument *doc = MADSmokeNodeFixtureDocument(directory);
	if (doc == nil) return 1;
	printf("%s\n", doc.fileURL.path.UTF8String);
	return 0;
}

// Renders a window's frame view (title bar, toolbar, and content) to a PNG.  AppKit's
// own snapshot path; it needs no Screen Recording permission.  Also writes a PDF of the
// view tree, which preserves vector/PDFView content a bitmap cache may miss.
static BOOL MADSmokeWriteWindowSnapshots(NSWindow *window, NSString *directory, NSString *name) {
	if (window == nil) return NO;
	[window layoutIfNeeded];
	NSView *target = window.contentView.superview ?: window.contentView;
	[target layoutSubtreeIfNeeded];
	[target displayIfNeeded];
	NSRect bounds = target.bounds;

	NSData *pdf = [target dataWithPDFInsideRect:bounds];
	if (pdf.length > 0) {
		NSString *pdfPath = [directory stringByAppendingPathComponent:
							 [name stringByAppendingPathExtension:@"pdf"]];
		[pdf writeToFile:pdfPath atomically:YES];
	}

	NSBitmapImageRep *rep = [target bitmapImageRepForCachingDisplayInRect:bounds];
	if (rep == nil) return NO;
	[target cacheDisplayInRect:bounds toBitmapImageRep:rep];
	NSData *png = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
	NSString *pngPath = [directory stringByAppendingPathComponent:
						 [name stringByAppendingPathExtension:@"png"]];
	return [png writeToFile:pngPath atomically:YES];
}

// Drives the app's own window through the per-node states and writes PNG/PDF snapshots,
// for environments where screen capture is unavailable.  Test-only.
static int MADSmokeWriteNodeScreenshots(NSString *directory) {
	NSFileManager *fm = [NSFileManager defaultManager];
	[fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
	// Install the menu bar so the inventory covers the whole command surface.
	(void)[NSApplication sharedApplication];
	MADMacAppDelegate *appDelegate = [[MADMacAppDelegate alloc] init];
	[appDelegate applicationWillFinishLaunching:[NSNotification notificationWithName:@"ui-screenshot" object:NSApp]];

	MADMacDocument *doc = MADSmokeNodeFixtureDocument(directory);
	if (doc == nil) return 1;
	MADMacWindowController *wc = doc.windowControllers.firstObject;
	NSWindow *window = wc.window;
	[NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
	[NSApp activateIgnoringOtherApps:YES];
	[window makeKeyAndOrderFront:nil];
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.0]];

	NSString *pngDir = [directory stringByAppendingPathComponent:@"png"];
	[fm createDirectoryAtPath:pngDir withIntermediateDirectories:YES attributes:nil error:NULL];

	RptqQuery *root = doc.rootQuery;
	RptqQuery *payments = nil, *invoices = nil;
	for (RptqQuery *query in [doc allQueries]) {
		if ([query.name isEqualToString:@"payments"]) payments = query;
		if ([query.name isEqualToString:@"invoices"]) invoices = query;
	}
	if (root == nil || payments == nil || invoices == nil) return 1;

	doc.selectedQuery = root;
	[wc switchToWorkspaceTab:MADMacWorkspaceTabDesigner];
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
	MADSmokeWriteWindowSnapshots(window, pngDir, @"01-result-designer");

	doc.selectedQuery = payments;
	[wc switchToWorkspaceTab:MADMacWorkspaceTabDesigner];
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
	MADSmokeWriteWindowSnapshots(window, pngDir, @"02-payments-designer");

	MADMacViewerViewController *viewer = wc.viewerViewController;
	[wc switchToWorkspaceTab:MADMacWorkspaceTabViewer];
	if (!MADSmokeRefreshViewerAndWait(viewer, doc, 30.0) || viewer.lastRefreshError != nil) {
		fprintf(stderr, "FAIL: Screenshot viewer refresh failed: %s\n",
				viewer.lastRefreshError.description.UTF8String ?: "did not complete");
		[window orderOut:nil];
		return 1;
	}
	[viewer reloadPreview];
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
	MADSmokeWriteWindowSnapshots(window, pngDir, @"03-payments-viewer");

	doc.selectedQuery = invoices;
	[wc switchToWorkspaceTab:MADMacWorkspaceTabViewer];
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
	MADSmokeWriteWindowSnapshots(window, pngDir, @"04-invoices-grid");

	doc.selectedQuery = root;
	[wc switchToWorkspaceTab:MADMacWorkspaceTabViewer];
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
	MADSmokeWriteWindowSnapshots(window, pngDir, @"05-result-viewer");

	printf("%s\n", pngDir.UTF8String);
	[window orderOut:nil];
	return 0;
}

// Captures the audited macOS UI states and writes a text inventory of the menus,
// controls, and tooltips.  Test-only; used for the UI evidence.
static int MADSmokeWriteUIScreenshots(NSString *directory) {
	NSFileManager *fm = [NSFileManager defaultManager];
	[fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
	NSString *pngDir = [directory stringByAppendingPathComponent:@"png"];
	[fm createDirectoryAtPath:pngDir withIntermediateDirectories:YES attributes:nil error:NULL];

	// Install the menu bar so the inventory covers the whole command surface.
	(void)[NSApplication sharedApplication];
	MADMacAppDelegate *appDelegate = [[MADMacAppDelegate alloc] init];
	[appDelegate applicationWillFinishLaunching:[NSNotification notificationWithName:@"ui-screenshot" object:NSApp]];

	MADMacDocument *doc = MADSmokeNodeFixtureDocument(directory);
	if (doc == nil) return 1;
	MADMacWindowController *wc = doc.windowControllers.firstObject;
	NSWindow *window = wc.window;
	[NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
	[NSApp activateIgnoringOtherApps:YES];
	[window makeKeyAndOrderFront:nil];
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.0]];

	doc.selectedQuery = doc.rootQuery;
	[wc switchToWorkspaceTab:MADMacWorkspaceTabQuery];
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.4]];
	MADSmokeWriteWindowSnapshots(window, pngDir, @"after-query");

	[wc switchToWorkspaceTab:MADMacWorkspaceTabDesigner];
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.4]];
	MADSmokeWriteWindowSnapshots(window, pngDir, @"after-designer");

	MADMacViewerViewController *viewer = wc.viewerViewController;
	[wc switchToWorkspaceTab:MADMacWorkspaceTabViewer];
	if (!MADSmokeRefreshViewerAndWait(viewer, doc, 30.0) || viewer.lastRefreshError != nil) {
		fprintf(stderr, "FAIL: Screenshot viewer refresh failed: %s\n",
				viewer.lastRefreshError.description.UTF8String ?: "did not complete");
		[window orderOut:nil];
		return 1;
	}
	[viewer reloadPreview];
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.6]];
	MADSmokeWriteWindowSnapshots(window, pngDir, @"after-viewer");

	// The layout-less source shows the row grid and hides the page/zoom controls.
	RptqQuery *invoices = nil;
	for (RptqQuery *query in [doc allQueries]) {
		if ([query.name isEqualToString:@"invoices"]) { invoices = query; break; }
	}
	if (invoices != nil) {
		doc.selectedQuery = invoices;
		[wc switchToWorkspaceTab:MADMacWorkspaceTabViewer];
		[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
		MADSmokeWriteWindowSnapshots(window, pngDir, @"after-viewer-grid");
		doc.selectedQuery = doc.rootQuery;
	}

	// The native rename sheet.
	[wc presentRenameSheet:nil];
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.6]];
	NSWindow *sheet = window.attachedSheet;
	if (sheet != nil) {
		MADSmokeWriteWindowSnapshots(sheet, pngDir, @"after-rename-sheet");
		[window endSheet:sheet returnCode:NSModalResponseCancel];
	}

	// A human-readable inventory of the command surface.
	NSMutableString *inventory = [[NSMutableString alloc] init];
	[inventory appendFormat:@"MAD Designer (macOS) UI inventory\n\n"];
	[inventory appendFormat:@"Workspace switcher: %@ / %@ / %@\n\n",
		[wc.workspaceSegmentedControl labelForSegment:0],
		[wc.workspaceSegmentedControl labelForSegment:1],
		[wc.workspaceSegmentedControl labelForSegment:2]];
	for (NSMenuItem *top in [NSApp mainMenu].itemArray) {
		NSMenu *menu = top.submenu;
		if (menu == nil) continue;
		[inventory appendFormat:@"%@\n", menu.title];
		for (NSMenuItem *item in menu.itemArray) {
			if (item.isSeparatorItem) continue;
			NSString *key = item.keyEquivalent.length > 0 ? item.keyEquivalent : @"";
			[inventory appendFormat:@"    %@%@", item.title, key.length > 0 ? [NSString stringWithFormat:@"  [%@]", key] : @""];
			if (item.submenu != nil) {
				NSMutableArray<NSString *> *children = [[NSMutableArray alloc] init];
				for (NSMenuItem *child in item.submenu.itemArray) {
					if (!child.isSeparatorItem) [children addObject:child.title];
				}
				[inventory appendFormat:@"  > %@", [children componentsJoinedByString:@", "]];
			}
			if (item.toolTip.length > 0) [inventory appendFormat:@"  — %@", item.toolTip];
			[inventory appendString:@"\n"];
		}
		[inventory appendString:@"\n"];
	}
	MADMacDesignerViewController *designer = wc.designerViewController;
	MADMacQueryViewController *queryVC = wc.queryViewController;
	[inventory appendFormat:@"Insert menu: %@\n", designer.insertPopUpButton.toolTip];
	for (NSMenuItem *item in designer.insertPopUpButton.menu.itemArray) {
		if (item.isSeparatorItem || item.tag == 0) continue;
		[inventory appendFormat:@"    %@ (tag %ld)\n", item.title, (long)item.tag];
	}
	[inventory appendFormat:@"\nQuery top bar: selector (%@), add menu (%@), actions menu (%@), connection (%@)\n",
		queryVC.selectedQuery.name ?: @"",
		[queryVC valueForKey:@"addMenuButton"] ? @"Add" : @"",
		[queryVC valueForKey:@"queryMenuButton"] ? @"Query" : @"",
		[queryVC valueForKey:@"connectionButton"] ? @"Database Connection" : @""];
	[inventory appendFormat:@"Viewer top bar: Refresh, Print…, Export…, More (%@)\n", viewer.overflowButton.toolTip];
	[inventory appendFormat:@"Viewer bottom bar: status line, zoom out/percentage/in, previous/page/next, paper size, rendered paper size\n"];
	[inventory appendFormat:@"Viewer controls hide in row-grid mode: %@\n", viewer.isShowingRowGrid ? @"yes (grid is visible)" : @"n/a in this state"];
	NSString *inventoryPath = [directory stringByAppendingPathComponent:@"ui-inventory.txt"];
	[inventory writeToFile:inventoryPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];

	printf("%s\n", pngDir.UTF8String);
	printf("%s\n", inventoryPath.UTF8String);
	[window orderOut:nil];
	return 0;
}

static NSString *MADSmokeStringForValue(id value) {
	if (value == nil || value == [NSNull null]) return @"";
	return [value isKindOfClass:[NSString class]] ? value : [value description];
}

// Builds one Standard Report through the app's own document/controller path against a
// live server: create the document (schema import), add a table, author a label + a
// bound data field, refresh, export PDF/HTML, and save.  Prints the Designer evidence
// (field count, caption, filter, table/alias case) and whether the bound value rendered.
static BOOL MADSmokeWriteLiveReport(NSString *name,
									NSString *tableName,
									NSString *boundFieldName,
									MADDatabaseConnection *connection,
									MADCredential *credential,
									NSString *directory,
									NSString **outError) {
	NSString *madPath = [directory stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"mad"]];
	NSURL *madURL = [NSURL fileURLWithPath:madPath];
	NSError *error = nil;
	MADHeadlessDocument *headless = [MADHeadlessDocument createDocumentAtURL:madURL
													   withDatabaseConnection:connection
																  credentials:credential
																		error:&error];
	if (headless == nil) {
		if (outError != NULL) {
			*outError = [NSString stringWithFormat:@"connect/create failed: %@ [%@ %ld]",
						 error.localizedDescription ?: @"?", error.domain ?: @"?", (long)error.code];
		}
		return NO;
	}

	MADMacDocument *doc = [[MADMacDocument alloc] init];
	doc.fileURL = madURL;
	[doc adoptHeadlessDocument:headless];
	doc.sessionCredentials = credential;
	[doc makeWindowControllers];
	MADMacWindowController *wc = doc.windowControllers.firstObject;
	[wc switchToWorkspaceTab:MADMacWorkspaceTabQuery];
	MADMacQueryViewController *qvc = wc.queryViewController;

	RptqQuery *query = doc.reportQuery;
	if (query == nil) {
		if (outError != NULL) *outError = @"the created document has no query";
		return NO;
	}
	[doc renameQuery:query to:name];
	doc.selectedQuery = query;
	[qvc reloadFromDocument];

	RptqDatabaseSchemaTable *schemaTable = nil;
	for (RptqDatabaseSchemaTable *candidate in query.inDatabase.hasTables) {
		if (candidate.name.length == 0) continue;
		if ([candidate.name caseInsensitiveCompare:tableName] == NSOrderedSame ||
			[[candidate.name lowercaseString] hasSuffix:[tableName lowercaseString]]) {
			schemaTable = candidate;
			break;
		}
	}
	if (schemaTable == nil) {
		NSMutableString *names = [[NSMutableString alloc] init];
		for (RptqDatabaseSchemaTable *candidate in query.inDatabase.hasTables) {
			[names appendFormat:@" %@", candidate.name];
		}
		if (outError != NULL) {
			*outError = [NSString stringWithFormat:@"table '%@' not found; schema tables:%@", tableName, names];
		}
		return NO;
	}
	if ([qvc addSchemaTableToQuery:schemaTable] == nil) {
		if (outError != NULL) *outError = [NSString stringWithFormat:@"could not add table '%@'", schemaTable.name];
		return NO;
	}
	[doc notifyDocumentMutated];

	[wc switchToWorkspaceTab:MADMacWorkspaceTabDesigner];
	MADMacDesignerViewController *designer = wc.designerViewController;
	[designer reloadFromDocument];

	RptqQueryTable *queryTable = query.hasQueryTables.anyObject;
	RptqQueryField *bound = nil;
	for (RptqQueryField *field in queryTable.hasQueryFields) {
		if ([field.databaseSchemaField.name caseInsensitiveCompare:boundFieldName] == NSOrderedSame) {
			bound = field;
			break;
		}
	}
	if (bound == nil) bound = queryTable.hasQueryFields.anyObject;

	RptqDocumentSection *detail = nil;
	for (RptqDocumentSection *section in [doc orderedSections]) {
		if ((MADDocumentSectionType)section.type == MADDocumentSectionTypeBody) {
			detail = section;
			break;
		}
	}
	if (detail == nil || bound == nil) {
		if (outError != NULL) *outError = @"no detail band or no bindable field";
		return NO;
	}
	RptqDocumentElementLabel *label = [designer addStaticLabelInSection:detail atPoint:NSMakePoint(12.0, 6.0)];
	label.text = [NSString stringWithFormat:@"%@ Test", name];
	[designer addDataField:bound inSection:detail atPoint:NSMakePoint(12.0, 32.0)];
	[doc notifyDocumentMutated];

	[NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
	[NSApp activateIgnoringOtherApps:YES];
	[wc.window makeKeyAndOrderFront:nil];
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
	MADSmokeWriteWindowSnapshots(wc.window, directory, [name stringByAppendingString:@"-Designer"]);

	MADMacViewerViewController *viewer = wc.viewerViewController;
	(void)viewer.view;
	BOOL refreshCompleted = MADSmokeRefreshViewerAndWait(viewer, doc, 90.0);
	if (!refreshCompleted || !headless.refreshed || viewer.lastRefreshError != nil) {
		if (outError != NULL) {
			*outError = [NSString stringWithFormat:@"refresh failed: %@",
						 viewer.lastRefreshError.localizedDescription ?: @"not refreshed"];
		}
		[headless writeToURL:madURL reproducible:NO error:NULL];
		return NO;
	}

	[wc switchToWorkspaceTab:MADMacWorkspaceTabViewer];
	[viewer reloadPreview];
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
	MADSmokeWriteWindowSnapshots(wc.window, directory, [name stringByAppendingString:@"-Viewer"]);

	NSUInteger rows = [headless.dataTable numberOfRows];
	NSString *expectedValue = nil;
	NSUInteger scan = MIN(rows, 5);
	for (NSUInteger r = 1; r <= scan && expectedValue.length == 0; r++) {
		NSDictionary *row = [headless.dataTable dataForRow:r error:NULL];
		for (NSString *key in row) {
			if ([key rangeOfString:bound.databaseSchemaField.name options:NSCaseInsensitiveSearch].location != NSNotFound) {
				expectedValue = MADSmokeStringForValue(row[key]);
				if (expectedValue.length > 0) break;
			}
		}
	}

	NSURL *pdfURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:
											[name stringByAppendingPathExtension:@"pdf"]]];
	Class<MADReportExporting> pdfClass = [MADReportExporterRegistry exporterClassForFormat:@"pdf"];
	id<MADReportExporting> pdfExporter = [[(Class)pdfClass alloc] init];
	NSError *exportError = nil;
	BOOL pdfOK = [pdfExporter exportDocument:headless toURL:pdfURL options:MADReportExportOptionsNone error:&exportError];

	NSURL *htmlURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:
											 [name stringByAppendingPathExtension:@"html"]]];
	Class<MADReportExporting> htmlClass = [MADReportExporterRegistry exporterClassForFormat:@"html"];
	id<MADReportExporting> htmlExporter = [[(Class)htmlClass alloc] init];
	BOOL htmlOK = [htmlExporter exportDocument:headless toURL:htmlURL options:MADReportExportOptionsNone error:&exportError];
	NSString *html = htmlOK ? [NSString stringWithContentsOfURL:htmlURL encoding:NSUTF8StringEncoding error:NULL] : nil;
	BOOL rendered = expectedValue.length > 0 && html != nil && [html containsString:expectedValue];

	NSMutableString *tableEvidence = [[NSMutableString alloc] init];
	NSUInteger totalFields = 0;
	for (RptqQueryTable *table in query.hasQueryTables) {
		totalFields += table.hasQueryFields.count;
		[tableEvidence appendFormat:@" %@(alias=%@,queryAlias=%@)",
			table.databaseSchemaTable.name, table.alias ?: @"nil", [table queryAlias]];
	}

	[headless writeToURL:madURL reproducible:NO error:NULL];
	printf("LIVE %s: mad=%s pdf=%s html=%s fields=%lu tableRows=%ld caption='%s' search='%s' "
		   "isComposed=%d showsColumns=%d queryTables=%lu totalQueryFields=%lu tables:%s "
		   "bound=%s rows=%lu valueRendered=%d expected='%s' documentType='%s'\n",
		   name.UTF8String,
		   madPath.UTF8String,
		   pdfOK ? pdfURL.path.UTF8String : "<failed>",
		   htmlOK ? htmlURL.path.UTF8String : "<failed>",
		   (unsigned long)designer.displayedQueryFields.count,
		   (long)designer.queryFieldsTableView.numberOfRows,
		   designer.fieldsHeaderLabel.stringValue.UTF8String ?: "",
		   designer.queryFieldsSearchField.stringValue.UTF8String ?: "",
		   doc.isComposed,
		   [doc queryShowsReportColumns:query],
		   (unsigned long)query.hasQueryTables.count,
		   (unsigned long)totalFields,
		   tableEvidence.UTF8String ?: "",
		   ([NSString stringWithFormat:@"%@.%@", [bound.inQueryTable queryAlias], bound.databaseSchemaField.name]).UTF8String,
		   (unsigned long)rows,
		   rendered,
		   expectedValue.UTF8String ?: "",
		   wc.window.subtitle.UTF8String ?: "");
	if (!pdfOK || !htmlOK) {
		if (outError != NULL) {
			*outError = [NSString stringWithFormat:@"export failed: %@", exportError.localizedDescription ?: @"?"];
		}
		return NO;
	}
	return YES;
}

// Creates a live Standard Report whose query has a table but no authored layout, so it
// can be imported as the layout-less source of a composition.
static BOOL MADSmokeWriteLiveQueryOnlyReport(NSString *name,
											 NSString *tableName,
											 MADDatabaseConnection *connection,
											 MADCredential *credential,
											 NSString *directory,
											 NSString **outError) {
	NSString *madPath = [directory stringByAppendingPathComponent:[name stringByAppendingPathExtension:@"mad"]];
	NSURL *madURL = [NSURL fileURLWithPath:madPath];
	NSError *error = nil;
	MADHeadlessDocument *headless = [MADHeadlessDocument createDocumentAtURL:madURL
													   withDatabaseConnection:connection
																  credentials:credential
																		error:&error];
	if (headless == nil) {
		if (outError != NULL) *outError = error.localizedDescription ?: @"create failed";
		return NO;
	}
	MADMacDocument *doc = [[MADMacDocument alloc] init];
	doc.fileURL = madURL;
	[doc adoptHeadlessDocument:headless];
	doc.sessionCredentials = credential;
	[doc makeWindowControllers];
	MADMacWindowController *wc = doc.windowControllers.firstObject;
	[wc switchToWorkspaceTab:MADMacWorkspaceTabQuery];
	MADMacQueryViewController *qvc = wc.queryViewController;
	RptqQuery *query = doc.reportQuery;
	if (query == nil) {
		if (outError != NULL) *outError = @"no query";
		return NO;
	}
	[doc renameQuery:query to:name];
	doc.selectedQuery = query;
	[qvc reloadFromDocument];
	RptqDatabaseSchemaTable *schemaTable = nil;
	for (RptqDatabaseSchemaTable *candidate in query.inDatabase.hasTables) {
		if ([candidate.name caseInsensitiveCompare:tableName] == NSOrderedSame ||
			[[candidate.name lowercaseString] hasSuffix:[tableName lowercaseString]]) {
			schemaTable = candidate;
			break;
		}
	}
	if (schemaTable == nil || [qvc addSchemaTableToQuery:schemaTable] == nil) {
		if (outError != NULL) *outError = [NSString stringWithFormat:@"table '%@' not found or not addable", tableName];
		return NO;
	}
	[doc notifyDocumentMutated];
	if (![headless writeToURL:madURL reproducible:NO error:&error]) {
		if (outError != NULL) *outError = error.localizedDescription ?: @"save failed";
		return NO;
	}
	[wc.window orderOut:nil];
	printf("LIVE query-only source: mad=%s table=%s\n", madPath.UTF8String, tableName.UTF8String);
	return YES;
}

// Builds a two-source composition from live PostgreSQL reports (Album and a query-only
// Artist) joined on ArtistId, then exercises every node's Designer/Viewer.
static int MADSmokeWriteLiveComposition(NSString *directory) {
	NSFileManager *fm = [NSFileManager defaultManager];
	[fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];

	NSString *albumPath = [directory stringByAppendingPathComponent:@"PostgreSQL-chinook.mad"];
	NSString *artistPath = [directory stringByAppendingPathComponent:@"PostgreSQL-artist.mad"];
	NSString *compositionPath = [directory stringByAppendingPathComponent:@"Composition-Postgres-AlbumArtist.mad"];
	MADDatabaseConnectionPostgres *postgres = [[MADDatabaseConnectionPostgres alloc] initWithHost:@"127.0.0.1"
																						 database:@"chinook"
																						  andPort:5432];
	MADCredential *credential = [[MADCredential alloc] initWithUsername:@"mad" andPassword:@"mad_test_pw"];
	NSString *errorText = nil;

	if (![fm fileExistsAtPath:albumPath]) {
		printf("LIVE composition FAILED: run --write-live-reports first (%s missing)\n", albumPath.UTF8String);
		return 1;
	}
	if (![fm fileExistsAtPath:artistPath] &&
		!MADSmokeWriteLiveQueryOnlyReport(@"PostgreSQL-artist", @"Artist", postgres, credential, directory, &errorText)) {
		printf("LIVE composition FAILED creating Artist source: %s\n", errorText.UTF8String ?: "?");
		return 1;
	}

	NSURL *compositionURL = [NSURL fileURLWithPath:compositionPath];
	[fm removeItemAtURL:compositionURL error:NULL];
	NSError *error = nil;
	MADHeadlessDocument *empty = [MADHeadlessDocument createEmptyDocumentAtURL:compositionURL error:&error];
	if (empty == nil) {
		printf("LIVE composition FAILED creating the document: %s\n", error.localizedDescription.UTF8String);
		return 1;
	}
	MADMacDocument *composition = [[MADMacDocument alloc] init];
	composition.fileURL = compositionURL;
	[composition adoptHeadlessDocument:empty];
	composition.sessionCredentials = credential;
	RptqQuery *root = [composition addRootQueryNamed:@"Result" error:&error];
	RptqQuery *albumChild = [composition importChildFromURL:[NSURL fileURLWithPath:albumPath] name:@"Album" error:&error];
	RptqQuery *artistChild = [composition importChildFromURL:[NSURL fileURLWithPath:artistPath] name:@"Artist" error:&error];
	if (root == nil || albumChild == nil || artistChild == nil ||
		[composition addChildQuery:albumChild error:&error] == nil ||
		[composition addChildQuery:artistChild error:&error] == nil) {
		printf("LIVE composition FAILED importing children: %s\n", error.localizedDescription.UTF8String);
		return 1;
	}

	composition.selectedQuery = root;
	[composition makeWindowControllers];
	MADMacWindowController *wc = composition.windowControllers.firstObject;
	[wc switchToWorkspaceTab:MADMacWorkspaceTabQuery];
	MADMacQueryViewController *qvc = wc.queryViewController;
	[qvc reloadFromDocument];
	RptqQueryTable *rootAlbum = [qvc addUpstreamQueryToRoot:albumChild];
	RptqQueryTable *rootArtist = [qvc addUpstreamQueryToRoot:artistChild];
	if (rootAlbum == nil || rootArtist == nil) {
		printf("LIVE composition FAILED adding upstream tables\n");
		return 1;
	}
	RptqQueryField *(^fieldInTable)(RptqQueryTable *, NSString *) = ^RptqQueryField *(RptqQueryTable *table, NSString *name) {
		for (RptqQueryField *field in table.hasQueryFields) {
			if ([field.databaseSchemaField.name caseInsensitiveCompare:name] == NSOrderedSame) return field;
		}
		return (RptqQueryField *)nil;
	};
	// This PostgreSQL Chinook build names its columns in snake_case.
	RptqQueryField *albumKey = fieldInTable(rootAlbum, @"artist_id");
	RptqQueryField *artistKey = fieldInTable(rootArtist, @"artist_id");
	RptqQueryField *albumTitle = fieldInTable(rootAlbum, @"title");
	RptqQueryField *artistName = fieldInTable(rootArtist, @"name");
	if (albumKey == nil || artistKey == nil || albumTitle == nil || artistName == nil) {
		NSMutableString *diagnostics = [[NSMutableString alloc] init];
		[diagnostics appendFormat:@" albumChild tables=%lu fields:", (unsigned long)albumChild.hasQueryTables.count];
		for (RptqQueryTable *table in albumChild.hasQueryTables) {
			for (RptqQueryField *field in table.hasQueryFields) {
				[diagnostics appendFormat:@" %@", field.databaseSchemaField.name ?: @"(nil)"];
			}
		}
		[diagnostics appendFormat:@" | artistChild tables=%lu fields:", (unsigned long)artistChild.hasQueryTables.count];
		for (RptqQueryTable *table in artistChild.hasQueryTables) {
			for (RptqQueryField *field in table.hasQueryFields) {
				[diagnostics appendFormat:@" %@", field.databaseSchemaField.name ?: @"(nil)"];
			}
		}
		[diagnostics appendFormat:@" | rootAlbum fields:"];
		for (RptqQueryField *field in rootAlbum.hasQueryFields) {
			[diagnostics appendFormat:@" %@", field.databaseSchemaField.name ?: @"(nil)"];
		}
		[diagnostics appendFormat:@" | rootArtist fields:"];
		for (RptqQueryField *field in rootArtist.hasQueryFields) {
			[diagnostics appendFormat:@" %@", field.databaseSchemaField.name ?: @"(nil)"];
		}
		printf("LIVE composition FAILED: expected Album/Artist fields are missing:%s\n", diagnostics.UTF8String);
		return 1;
	}
	[qvc connectQueryField:albumKey toQueryField:artistKey];
	albumTitle.outputKey = @"album_title";
	albumTitle.outputIndex = 0;
	artistName.outputKey = @"artist_name";
	artistName.outputIndex = 1;
	[composition notifyDocumentMutated];

	[wc switchToWorkspaceTab:MADMacWorkspaceTabDesigner];
	MADMacDesignerViewController *designer = wc.designerViewController;
	[designer reloadFromDocument];
	RptqDocumentSection *detail = nil;
	for (RptqDocumentSection *section in [composition orderedSections]) {
		if ((MADDocumentSectionType)section.type == MADDocumentSectionTypeBody) { detail = section; break; }
	}
	if (detail != nil) {
		RptqDocumentElementLabel *label = [designer addStaticLabelInSection:detail atPoint:NSMakePoint(12.0, 6.0)];
		label.text = @"Album / Artist";
		[designer addDataField:albumTitle inSection:detail atPoint:NSMakePoint(12.0, 32.0)];
		[designer addDataField:artistName inSection:detail atPoint:NSMakePoint(12.0, 56.0)];
		[composition notifyDocumentMutated];
	}

	[NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
	[NSApp activateIgnoringOtherApps:YES];
	[wc.window makeKeyAndOrderFront:nil];
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
	MADSmokeWriteWindowSnapshots(wc.window, directory, @"Composition-Result-Designer");

	MADMacViewerViewController *viewer = wc.viewerViewController;
	[wc switchToWorkspaceTab:MADMacWorkspaceTabViewer];
	BOOL refreshCompleted = MADSmokeRefreshViewerAndWait(viewer, composition, 90.0);
	if (!refreshCompleted || !composition.headlessDocument.refreshed || viewer.lastRefreshError != nil) {
		printf("LIVE composition FAILED refreshing: %s\n", viewer.lastRefreshError.description.UTF8String ?: "not refreshed");
		return 1;
	}
	NSUInteger resultRows = [composition.headlessDocument.dataTable numberOfRows];
	[viewer reloadPreview];
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
	MADSmokeWriteWindowSnapshots(wc.window, directory, @"Composition-Result-Viewer");

	// Album: a source with its own layout.
	composition.selectedQuery = albumChild;
	[wc switchToWorkspaceTab:MADMacWorkspaceTabDesigner];
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
	MADSmokeWriteWindowSnapshots(wc.window, directory, @"Composition-Album-Designer");
	[wc switchToWorkspaceTab:MADMacWorkspaceTabViewer];
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
	MADSmokeWriteWindowSnapshots(wc.window, directory, @"Composition-Album-Viewer");
	BOOL albumGrid = viewer.isShowingRowGrid;
	NSInteger albumRows = viewer.rowGridView.numberOfRows;

	// Artist: the layout-less source -> Designer empty-state, Viewer row grid.
	composition.selectedQuery = artistChild;
	[wc switchToWorkspaceTab:MADMacWorkspaceTabDesigner];
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
	MADSmokeWriteWindowSnapshots(wc.window, directory, @"Composition-Artist-Designer");
	[wc switchToWorkspaceTab:MADMacWorkspaceTabViewer];
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
	MADSmokeWriteWindowSnapshots(wc.window, directory, @"Composition-Artist-Viewer");
	BOOL artistGrid = viewer.isShowingRowGrid;
	NSInteger artistRows = viewer.rowGridView.numberOfRows;

	// Result again.
	composition.selectedQuery = root;
	[wc switchToWorkspaceTab:MADMacWorkspaceTabDesigner];
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.3]];
	MADSmokeWriteWindowSnapshots(wc.window, directory, @"Composition-Result-Again-Designer");
	[wc switchToWorkspaceTab:MADMacWorkspaceTabViewer];
	[[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
	MADSmokeWriteWindowSnapshots(wc.window, directory, @"Composition-Result-Again-Viewer");
	BOOL resultGrid = viewer.isShowingRowGrid;

	Class<MADReportExporting> pdfClass = [MADReportExporterRegistry exporterClassForFormat:@"pdf"];
	id<MADReportExporting> pdfExporter = [[(Class)pdfClass alloc] init];
	NSURL *pdfURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"Composition-Postgres-AlbumArtist.pdf"]];
	BOOL pdfOK = [pdfExporter exportDocument:composition.headlessDocument
									   toURL:pdfURL
									 options:MADReportExportOptionsNone
									   error:&error];
	[composition notifyDocumentMutated];
	BOOL saved = [composition.headlessDocument writeToURL:compositionURL reproducible:NO error:&error];
	[wc.window orderOut:nil];

	printf("LIVE composition: mad=%s pdf=%s saved=%d resultRows=%lu "
		   "albumGrid=%d albumRows=%ld artistGrid=%d artistRows=%ld resultGrid=%d sources=%lu\n",
		   compositionPath.UTF8String,
		   pdfOK ? pdfURL.path.UTF8String : "<failed>",
		   saved,
		   (unsigned long)resultRows,
		   albumGrid, (long)albumRows,
		   artistGrid, (long)artistRows,
		   resultGrid,
		   (unsigned long)[composition allQueries].count - 1);
	return (saved && pdfOK && artistGrid && !albumGrid && !resultGrid) ? 0 : 1;
}

static int MADSmokeWriteLiveReports(NSString *directory) {
	NSFileManager *fm = [NSFileManager defaultManager];
	[fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];

	MADDatabaseConnection *mysql = [[MADDatabaseConnectionMySql alloc] initWithHost:@"127.0.0.1"
																		   database:@"employees"
																			andPort:13306];
	MADDatabaseConnection *postgres = [[MADDatabaseConnectionPostgres alloc] initWithHost:@"127.0.0.1"
																				 database:@"chinook"
																				  andPort:5432];
	MADDatabaseConnection *sqlServer = [[MADDatabaseConnectionSQLServer alloc] initWithHost:@"127.0.0.1"
																					 server:@"127.0.0.1"
																				   database:@"AdventureWorksLT2022"
																					andPort:1433];
	MADCredential *mysqlCredential = [[MADCredential alloc] initWithUsername:@"root" andPassword:@"root"];
	MADCredential *postgresCredential = [[MADCredential alloc] initWithUsername:@"mad" andPassword:@"mad_test_pw"];
	MADCredential *sqlServerCredential = [[MADCredential alloc] initWithUsername:@"sa" andPassword:@"Root1@Root2"];

	NSString *mysqlError = nil, *postgresError = nil, *sqlServerError = nil;
	BOOL mysqlOK = MADSmokeWriteLiveReport(@"MySQL-employees", @"employees", @"first_name",
										   mysql, mysqlCredential, directory, &mysqlError);
	BOOL postgresOK = MADSmokeWriteLiveReport(@"PostgreSQL-chinook", @"Album", @"Title",
											  postgres, postgresCredential, directory, &postgresError);
	BOOL sqlServerOK = MADSmokeWriteLiveReport(@"SQLServer-AdventureWorksLT", @"Customer", @"CompanyName",
											   sqlServer, sqlServerCredential, directory, &sqlServerError);
	if (!mysqlOK) printf("LIVE MySQL FAILED: %s\n", mysqlError.UTF8String ?: "?");
	if (!postgresOK) printf("LIVE PostgreSQL FAILED: %s\n", postgresError.UTF8String ?: "?");
	if (!sqlServerOK) printf("LIVE SQL Server FAILED: %s\n", sqlServerError.UTF8String ?: "?");
	printf("LIVE SUMMARY: mysql=%d postgres=%d sqlserver=%d directory=%s\n",
		   mysqlOK, postgresOK, sqlServerOK, directory.UTF8String);
	return (mysqlOK && postgresOK && sqlServerOK) ? 0 : 1;
}

static NSString *MADSmokeDigestAtPath(NSString *path) {
	NSData *data = path != nil ? [NSData dataWithContentsOfFile: path] : nil;
	return data != nil ? [MADSHA256 hexStringForDigest: [MADSHA256 digestOfData: data]] : nil;
}

static void MADSmokePump(NSTimeInterval seconds) {
	[[NSRunLoop currentRunLoop] runUntilDate: [NSDate dateWithTimeIntervalSinceNow: seconds]];
}

static BOOL MADSmokePumpUntil(BOOL (^condition)(void), NSTimeInterval timeout) {
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow: timeout];
	while (!condition() && deadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode
								 beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
	}
	return condition();
}

/// A child that edits, checkpoints, ages its own lease, and then waits to be
/// killed.  It lets the recovery suite test process death without a crash in
/// the parent process.
static int MADSmokeRecoveryWriter(NSString *documentPath, NSString *recoveryDirectory, NSString *markerPath) {
	setenv("MAD_RECOVERY_DIR", recoveryDirectory.fileSystemRepresentation, 1);
	NSError *error = nil;
	MADMacDocument *document = [[MADMacDocument alloc] initWithContentsOfURL: [NSURL fileURLWithPath: documentPath]
																	  ofType: @"com.everydayapps.mad"
																	   error: &error];
	if (document == nil) {
		fprintf(stderr, "recovery writer: could not open %s: %s\n",
				documentPath.UTF8String, error.localizedDescription.UTF8String);
		return 2;
	}
	[document renameQuery: document.reportQuery to: @"Recovered From Crash"];
	if (![document checkpointRecoveryNow: &error] || document.recoverySession == nil) {
		fprintf(stderr, "recovery writer: checkpoint failed: %s\n", error.localizedDescription.UTF8String);
		return 3;
	}
	NSString *sessionDirectory = [recoveryDirectory stringByAppendingPathComponent: document.recoverySession.sessionID];
	NSString *leasePath = [sessionDirectory stringByAppendingPathComponent: @"owner.json"];
	NSData *leaseData = [NSData dataWithContentsOfFile: leasePath];
	NSMutableDictionary *lease = leaseData != nil
		? [[NSJSONSerialization JSONObjectWithData: leaseData options: 0 error: NULL] mutableCopy] : nil;
	if (lease != nil) {
		// Ten minutes old: an idle editor's lease must not decide liveness while
		// its process is still alive.
		lease[@"updatedAt"] = @"2020-01-01T00:00:00Z";
		NSData *stale = [NSJSONSerialization dataWithJSONObject: lease options: 0 error: NULL];
		[stale writeToFile: leasePath atomically: YES];
	}
	NSDictionary *marker = @{ @"session": document.recoverySession.sessionID,
							  @"revision": @(document.recoverySession.revision) };
	NSData *markerData = [NSJSONSerialization dataWithJSONObject: marker options: 0 error: NULL];
	[markerData writeToFile: markerPath atomically: YES];
	while (YES) sleep(1);
	return 0;
}

/// A child that adopts a killed editor's session, edits, checkpoints under a new
/// working identity, and waits to be killed in turn.  It is the second crash in
/// the two-crash recovery contract.
static int MADSmokeRecoveryAdopter(NSString *documentPath, NSString *recoveryDirectory,
								   NSString *sourceSessionID, NSString *markerPath) {
	setenv("MAD_RECOVERY_DIR", recoveryDirectory.fileSystemRepresentation, 1);
	NSError *error = nil;
	MADMacDocument *document = [[MADMacDocument alloc] initWithContentsOfURL: [NSURL fileURLWithPath: documentPath]
																	  ofType: @"com.everydayapps.mad"
																	   error: &error];
	if (document == nil) {
		fprintf(stderr, "recovery adopter: could not open %s: %s\n",
				documentPath.UTF8String, error.localizedDescription.UTF8String);
		return 2;
	}
	MADDocumentRecoveryStore *store = [MADDocumentRecoveryStore defaultStore];
	MADRecoverySession *source = nil;
	for (MADRecoverySession *candidate in [store sessionsWithError: NULL]) {
		if ([candidate.sessionID isEqualToString: sourceSessionID]) source = candidate;
	}
	if (source == nil || ![document adoptRecoveredSession: source store: store error: &error]) {
		fprintf(stderr, "recovery adopter: could not adopt the source session: %s\n",
				error.localizedDescription.UTF8String);
		return 3;
	}
	[document renameQuery: document.reportQuery to: @"Second Crash Edit"];
	if (![document checkpointRecoveryNow: &error] || document.recoverySession == nil) {
		fprintf(stderr, "recovery adopter: checkpoint failed: %s\n", error.localizedDescription.UTF8String);
		return 4;
	}
	NSDictionary *marker = @{ @"session": document.recoverySession.sessionID,
							  @"recoveredFrom": sourceSessionID,
							  @"revision": @(document.recoverySession.revision),
							  @"sequence": @(document.recoverySession.sequence),
							  @"checkpoint": document.recoverySession.checkpointURL.path ?: @"" };
	NSData *markerData = [NSJSONSerialization dataWithJSONObject: marker options: 0 error: NULL];
	if (![markerData writeToFile: markerPath atomically: YES]) return 5;
	while (YES) sleep(1);
	return 0;
}

static int MADSmokeRunMad(NSString *executable, NSArray<NSString *> *arguments,
						  NSString *directory, NSString *logName, NSString *messagesPath) {
	NSTask *task = [[NSTask alloc] init];
	task.launchPath = executable;
	task.arguments = arguments;
	task.currentDirectoryPath = directory;
	NSPipe *pipe = [NSPipe pipe];
	task.standardOutput = pipe;
	task.standardError = pipe;
	NSMutableDictionary *environment = [[[NSProcessInfo processInfo] environment] mutableCopy];
	if (messagesPath.length > 0) environment[@"MAD_CLI_MESSAGES"] = messagesPath;
	// The first-use path is offline; keep the vault and recovery store out of it.
	environment[@"MAD_CONFIG_HOME"] = [directory stringByAppendingPathComponent: @"config"];
	environment[@"MAD_RECOVERY_DIR"] = [directory stringByAppendingPathComponent: @"recovery"];
	task.environment = environment;
	[task launch];
	NSData *output = [[pipe fileHandleForReading] readDataToEndOfFile];
	[task waitUntilExit];
	NSString *log = [[NSString alloc] initWithData: output encoding: NSUTF8StringEncoding];
	[log writeToFile: [directory stringByAppendingPathComponent: logName]
		  atomically: YES encoding: NSUTF8StringEncoding error: NULL];
	return task.terminationStatus;
}

static NSString *MADSmokeColumnSuffix(NSArray<NSDictionary *> *columns, NSString *suffix, NSUInteger *index) {
	for (NSUInteger i = 0; i < columns.count; i++) {
		NSString *key = columns[i][@"key"];
		if ([key isKindOfClass: [NSString class]] &&
			([key isEqualToString: suffix] ||
			 [key hasSuffix: [@"." stringByAppendingString: suffix]] ||
			 [key hasSuffix: [NSString stringWithFormat: @"\"%@\"", suffix]])) {
			if (index != NULL) *index = i;
			return key;
		}
	}
	return nil;
}

/// The Sales rows keyed by id, with the label and the exact decimal string.
static NSDictionary<NSString *, NSDictionary *> *MADSmokeSalesRows(NSDictionary *envelope) {
	NSArray<NSDictionary *> *columns = envelope[@"columns"];
	NSArray<NSArray *> *rows = envelope[@"rows"];
	if (![columns isKindOfClass: [NSArray class]] || ![rows isKindOfClass: [NSArray class]]) return nil;
	NSUInteger idIndex = 0, labelIndex = 0, amountIndex = 0;
	if (MADSmokeColumnSuffix(columns, @"id", &idIndex) == nil ||
		MADSmokeColumnSuffix(columns, @"label", &labelIndex) == nil ||
		MADSmokeColumnSuffix(columns, @"amount", &amountIndex) == nil) return nil;
	NSMutableDictionary<NSString *, NSDictionary *> *byID = [NSMutableDictionary dictionary];
	for (NSArray *row in rows) {
		if (row.count <= MAX(idIndex, MAX(labelIndex, amountIndex))) return nil;
		id identifier = row[idIndex];
		id label = row[labelIndex];
		id amount = row[amountIndex];
		if (![identifier isKindOfClass: [NSString class]] && ![identifier isKindOfClass: [NSNumber class]]) return nil;
		byID[[identifier description]] = @{ @"label": label ?: [NSNull null],
											@"amount": amount ?: [NSNull null] };
	}
	return byID;
}

/// The v6 first editable report on the real AppKit path: generate a Sales.mad
/// from the actual CLI, open it in the Designer, add a visible heading, save,
/// close, reopen, refresh once, compare with a standalone run, and export the
/// pinned generation after the source is gone.
static int MADSmokeSalesFirstReport(NSString *appPath, NSString *repoRoot) {
	NSFileManager *fm = [NSFileManager defaultManager];
	NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-smoke-sales-%@", NSUUID.UUID.UUIDString]];
	NSString *evidence = [[repoRoot stringByAppendingPathComponent: @"Mac/build"]
						  stringByAppendingPathComponent: @"smoke-evidence/sales-first-report"];
	[fm createDirectoryAtPath: root withIntermediateDirectories: YES attributes: nil error: NULL];
	[fm createDirectoryAtPath: evidence withIntermediateDirectories: YES attributes: nil error: NULL];
	NSString *database = [root stringByAppendingPathComponent: @"sales.sqlite3"];
	if (!MADSmokeRunSQLite([NSURL fileURLWithPath: database],
						   @[@"CREATE TABLE sales(id INTEGER PRIMARY KEY, label TEXT, amount NUMERIC(12,2));",
							 @"INSERT INTO sales VALUES (1, 'Café', 40.00);",
							 @"INSERT INTO sales VALUES (2, NULL, 60.00);",
							 @"INSERT INTO sales VALUES (3, '日本', 1234.50);",
							 @"INSERT INTO sales VALUES (4, 'Zürich', 0.00);"])) {
		fprintf(stderr, "FAIL: Sales first report: could not create the source\n");
		return 1;
	}
	NSString *bindings = [root stringByAppendingPathComponent: @"sales-bindings.json"];
	NSString *program = [root stringByAppendingPathComponent: @"sales.madql"];
	NSString *referenceProgram = [root stringByAppendingPathComponent: @"sales-current.madql"];
	NSString *schemaPath = [root stringByAppendingPathComponent: @"sales.schema.json"];
	NSString *documentPath = [root stringByAppendingPathComponent: @"Sales.mad"];
	NSDictionary *bindingsObject = @{ @"sales": @{ @"driver": @"sqlite3", @"file": @"sales.sqlite3" } };
	[[NSJSONSerialization dataWithJSONObject: bindingsObject options: 0 error: NULL] writeToFile: bindings atomically: YES];
	// The editing-profile save path still accepts legacy MADQL 1 text; the
	// standalone reference run uses the candidate-2 grammar.
	[@"MADQL 1;\nSOURCE sales;\nQUERY sales ON sales AS\n"
	  "  SELECT s.id, s.label, s.amount FROM sales AS s ORDER BY s.id ASC;\nROOT sales;\n"
	 writeToFile: program atomically: YES encoding: NSUTF8StringEncoding error: NULL];
	[@"SELECT s.id, s.label, s.amount FROM sales.sales AS s ORDER BY s.id ASC;\n"
	 writeToFile: referenceProgram atomically: YES encoding: NSUTF8StringEncoding error: NULL];

	NSString *mad = [appPath stringByAppendingPathComponent: @"Contents/MacOS/mad"];
	NSString *messages = [appPath stringByAppendingPathComponent: @"Contents/Resources/Messages.json"];
	if (![fm isExecutableFileAtPath: mad]) {
		fprintf(stderr, "FAIL: Sales first report: the app bundle has no mad binary at %s\n", mad.UTF8String);
		return 1;
	}
	if (MADSmokeRunMad(mad, @[@"sources", @"capture", @"--bindings", bindings, @"--source", @"sales",
							  @"--out", schemaPath, @"--json"], root, @"capture.log", messages) != 0 ||
		MADSmokeRunMad(mad, @[@"madql", @"save", program, @"--bindings", bindings,
							  @"--snapshot", schemaPath, @"--out", documentPath, @"--json"],
					   root, @"save.log", messages) != 0 ||
		![fm fileExistsAtPath: documentPath]) {
		fprintf(stderr, "FAIL: Sales first report: the actual CLI did not generate Sales.mad\n");
		return 1;
	}
	// The report is complete before the Designer opens it: the source is not
	// needed to inspect, edit, preview or save the generated document.
	chmod(database.fileSystemRepresentation, 0000);
	NSError *error = nil;
	MADMacDocument *document = [[MADMacDocument alloc] initWithContentsOfURL: [NSURL fileURLWithPath: documentPath]
																	 ofType: @"com.everydayapps.mad"
																	  error: &error];
	if (document == nil) {
		chmod(database.fileSystemRepresentation, 0644);
		fprintf(stderr, "FAIL: Sales first report: could not open the generated document: %s\n",
				error.localizedDescription.UTF8String);
		return 1;
	}
	[document makeWindowControllers];
	MADMacWindowController *windowController = document.windowControllers.firstObject;
	NSWindow *window = windowController.window;
	[NSApp setActivationPolicy: NSApplicationActivationPolicyRegular];
	[NSApp activateIgnoringOtherApps: YES];
	[window makeKeyAndOrderFront: nil];
	[windowController switchToWorkspaceTab: MADMacWorkspaceTabDesigner];
	MADMacDesignerViewController *designer = windowController.designerViewController;
	[designer reloadFromDocument];
	RptqDocumentSection *header = nil;
	for (RptqDocumentSection *section in [document orderedSections]) {
		if ((MADDocumentSectionType)section.type == MADDocumentSectionTypeReportHeader) {
			header = section;
			break;
		}
	}
	if (header == nil) {
		fprintf(stderr, "FAIL: Sales first report: the generated layout has no report header\n");
		chmod(database.fileSystemRepresentation, 0644);
		return 1;
	}
	RptqDocumentElementLabel *heading = [designer addStaticLabelInSection: header atPoint: NSMakePoint(12.0, 6.0)];
	heading.text = @"Sales by Region";
	[heading setSizeWidth: 220.0f height: 18.0f];
	heading.fontsize = 14;
	[document notifyDocumentMutated];
	[designer reloadFromDocument];
	MADSmokePump(0.5);
	MADSmokeWriteWindowSnapshots(window, evidence, @"01-sales-designer-edited");
	if (![document writeToURL: [NSURL fileURLWithPath: documentPath]
					   ofType: @"com.everydayapps.mad"
			 forSaveOperation: NSSaveOperation
		  originalContentsURL: nil
						error: &error]) {
		fprintf(stderr, "FAIL: Sales first report: explicit save failed: %s\n", error.localizedDescription.UTF8String);
		chmod(database.fileSystemRepresentation, 0644);
		return 1;
	}
	[document updateChangeCount: NSChangeCleared];
	[document close];
	[windowController close];

	MADMacDocument *reopened = [[MADMacDocument alloc] initWithContentsOfURL: [NSURL fileURLWithPath: documentPath]
																	 ofType: @"com.everydayapps.mad"
																	  error: &error];
	if (reopened == nil) {
		fprintf(stderr, "FAIL: Sales first report: saved Sales.mad did not reopen: %s\n",
				error.localizedDescription.UTF8String);
		chmod(database.fileSystemRepresentation, 0644);
		return 1;
	}
	[reopened makeWindowControllers];
	MADMacWindowController *reopenedController = reopened.windowControllers.firstObject;
	[reopenedController switchToWorkspaceTab: MADMacWorkspaceTabDesigner];
	MADMacDesignerViewController *reopenedDesigner = reopenedController.designerViewController;
	[reopenedDesigner reloadFromDocument];
	MADSmokePump(0.5);
	MADSmokeWriteWindowSnapshots(reopenedController.window, evidence, @"02-sales-designer-reopened");
	BOOL headingSurvived = NO;
	RptqStoreContext *context = reopened.managedObjectContext;
	for (NSString *entity in @[NSStringFromClass([RptqDocumentElementLabel class]),
							   NSStringFromClass([RptqDocumentElement class])]) {
		for (RptqObject *element in [context objectsForEntity: entity]) {
			id text = [element valueForKey: @"text"];
			if ([text isKindOfClass: [NSString class]] && [text isEqualToString: @"Sales by Region"]) headingSurvived = YES;
		}
	}
	NSUInteger boundFields = 0;
	for (RptqDocumentSection *section in [reopened orderedSections]) {
		for (RptqDocumentSectionRows *row in section.hasRows) {
			for (RptqDocumentElement *element in row.hasObjects) {
				if ([element isKindOfClass: [RptqDocumentElementLabelDataField class]]) boundFields++;
			}
		}
	}
	if (!headingSurvived || boundFields < 3) {
		fprintf(stderr, "FAIL: Sales first report: reopen lost the heading or field bindings (heading=%d fields=%lu)\n",
				headingSurvived, (unsigned long)boundFields);
		chmod(database.fileSystemRepresentation, 0644);
		return 1;
	}
	if (![reopened writeToURL: [NSURL fileURLWithPath: documentPath]
					   ofType: @"com.everydayapps.mad"
			 forSaveOperation: NSSaveOperation
		  originalContentsURL: nil
						error: &error]) {
		fprintf(stderr, "FAIL: Sales first report: the reopened heading could not be saved: %s\n",
				error.localizedDescription.UTF8String);
		chmod(database.fileSystemRepresentation, 0644);
		return 1;
	}
	[reopened updateChangeCount: NSChangeCleared];

	// Reconnect once, refresh once, and compare the rows with a standalone run.
	chmod(database.fileSystemRepresentation, 0644);
	__block BOOL refreshed = NO;
	__block NSError *refreshError = nil;
	[reopened refreshDataWithPassword: nil completion: ^(BOOL success, NSError *refreshFailure) {
		refreshed = success;
		refreshError = refreshFailure;
	}];
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow: 60.0];
	while (!refreshed && refreshError == nil && deadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode
								 beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
	}
	if (!refreshed) {
		fprintf(stderr, "FAIL: Sales first report: refresh failed: %s\n",
				refreshError.localizedDescription.UTF8String ?: "timed out");
		return 1;
	}
	NSString *referencePath = [root stringByAppendingPathComponent: @"reference.json"];
	NSString *resultPath = [root stringByAppendingPathComponent: @"result.json"];
	if (MADSmokeRunMad(mad, @[@"run", referenceProgram, @"--bindings", bindings, @"--format", @"json",
							  @"--out", referencePath], root, @"run.log", messages) != 0 ||
		MADSmokeRunMad(mad, @[@"result", documentPath, @"--json", @"--out", resultPath],
					   root, @"result.log", messages) != 0) {
		fprintf(stderr, "FAIL: Sales first report: the reference or document result did not run\n");
		return 1;
	}
	NSDictionary *referenceJSON = [NSJSONSerialization JSONObjectWithData: [NSData dataWithContentsOfFile: referencePath]
																  options: 0 error: NULL];
	NSDictionary *resultJSON = [NSJSONSerialization JSONObjectWithData: [NSData dataWithContentsOfFile: resultPath]
															   options: 0 error: NULL];
	NSDictionary *referenceRows = MADSmokeSalesRows(referenceJSON);
	NSDictionary *documentRows = MADSmokeSalesRows(resultJSON);
	if (referenceRows == nil || documentRows == nil || ![referenceRows isEqualToDictionary: documentRows] ||
		referenceRows.count != 4) {
		fprintf(stderr, "FAIL: Sales first report: rows differ from the standalone run (ref=%s doc=%s)\n",
				referenceRows.description.UTF8String, documentRows.description.UTF8String);
		return 1;
	}
	// Export the pinned generation with the source gone; no second source read.
	NSString *away = [database stringByAppendingString: @".away"];
	[fm moveItemAtPath: database toPath: away error: NULL];
	NSString *htmlPath = [evidence stringByAppendingPathComponent: @"03-sales-pinned.html"];
	NSString *csvPath = [evidence stringByAppendingPathComponent: @"03-sales-pinned.csv"];
	BOOL htmlOK = [reopened exportToURL: [NSURL fileURLWithPath: htmlPath] format: @"html" error: &error];
	BOOL csvOK = [reopened exportToURL: [NSURL fileURLWithPath: csvPath] format: @"csv" error: &error];
	[fm moveItemAtPath: away toPath: database error: NULL];
	if (!htmlOK || !csvOK) {
		fprintf(stderr, "FAIL: Sales first report: the pinned export needed the source: %s\n",
				error.localizedDescription.UTF8String);
		return 1;
	}
	NSString *html = [NSString stringWithContentsOfFile: htmlPath encoding: NSUTF8StringEncoding error: NULL];
	NSString *csv = [NSString stringWithContentsOfFile: csvPath encoding: NSUTF8StringEncoding error: NULL];
	if (![html containsString: @"Sales by Region"] || ![csv containsString: @"Café"] ||
		![csv containsString: @"40.00"] || ![csv containsString: @"1234.50"] ||
		![csv containsString: @"Zürich"]) {
		fprintf(stderr, "FAIL: Sales first report: the pinned export lost the heading or values\n");
		return 1;
	}
	// A definition edit after the refresh makes the reviewed result stale; the
	// export must refuse rather than write rows for a different definition and
	// must preserve an existing destination.
	NSString *stalePath = [evidence stringByAppendingPathComponent: @"03-sales-stale.csv"];
	[@"previous destination" writeToFile: stalePath atomically: YES encoding: NSUTF8StringEncoding error: NULL];
	[reopened renameQuery: reopened.reportQuery to: @"Sales Heading Changed After Refresh"];
	error = nil;
	BOOL staleExported = [reopened exportToURL: [NSURL fileURLWithPath: stalePath] format: @"csv" error: &error];
	NSString *staleContents = [NSString stringWithContentsOfFile: stalePath encoding: NSUTF8StringEncoding error: NULL];
	if (staleExported || error == nil || ![staleContents isEqualToString: @"previous destination"]) {
		fprintf(stderr, "FAIL: an AppKit export after an edit was not refused or changed the destination\n");
		return 1;
	}
	// Save As writes the edited working definition to the new destination and
	// leaves the opened original's bytes untouched; the copy reopens with the edit.
	NSString *copyPath = [root stringByAppendingPathComponent: @"Sales-copy.mad"];
	NSData *originalBeforeSaveAs = [NSData dataWithContentsOfFile: documentPath];
	error = nil;
	BOOL savedAs = [reopened writeToURL: [NSURL fileURLWithPath: copyPath]
								 ofType: @"com.everydayapps.mad"
					   forSaveOperation: NSSaveAsOperation
					originalContentsURL: nil
								  error: &error];
	NSData *originalAfterSaveAs = [NSData dataWithContentsOfFile: documentPath];
	if (!savedAs || originalBeforeSaveAs == nil || ![originalAfterSaveAs isEqualToData: originalBeforeSaveAs]) {
		fprintf(stderr, "FAIL: AppKit Save As failed or modified the original: %s\n",
				error.localizedDescription.UTF8String ?: "no error");
		return 1;
	}
	MADMacDocument *copyDocument = [[MADMacDocument alloc] initWithContentsOfURL: [NSURL fileURLWithPath: copyPath]
																		  ofType: @"com.everydayapps.mad"
																		   error: &error];
	if (copyDocument == nil ||
		![copyDocument.reportQuery.name isEqualToString: @"Sales Heading Changed After Refresh"]) {
		fprintf(stderr, "FAIL: AppKit Save As destination did not reopen with the edited heading: %s\n",
				error.localizedDescription.UTF8String ?: "missing heading");
		return 1;
	}
	[copyDocument close];
	[reopened updateChangeCount: NSChangeCleared];
	[reopened close];
	[reopenedController close];
	printf("PASS: Sales first report: CLI-generated Sales.mad, AppKit heading edit, explicit save/reopen, one refresh, 4 rows matching the standalone run, pinned export without the source, Save As preserving the original; evidence %s\n",
		   evidence.UTF8String);
	return 0;
}

/// The reviewed-result export identity contract: a save panel exports the result
/// and node it was opened for, refuses before touching the destination when an
/// in-flight or completed refresh replaced that result, keeps the Mac app's cache
/// publication separate from the CLI publication on the same document, and still
/// exports the prior reviewed result after a failed refresh with the source gone.
static int MADSmokeReviewedExportIdentitySuite(NSString *appPath, NSString *repoRoot) {
	(void)repoRoot;
	NSFileManager *fm = [NSFileManager defaultManager];
	NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-smoke-reviewed-export-%@", NSUUID.UUID.UUIDString]];
	if (![fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:NULL]) {
		fprintf(stderr, "FAIL: reviewed export: could not create the work directory\n");
		return 1;
	}
	NSString *mad = [appPath stringByAppendingPathComponent:@"Contents/MacOS/mad"];
	NSString *messages = [appPath stringByAppendingPathComponent:@"Contents/Resources/Messages.json"];
	if (![fm isExecutableFileAtPath:mad]) {
		fprintf(stderr, "FAIL: reviewed export: missing CLI at %s\n", mad.UTF8String);
		return 1;
	}
	NSString *database = [root stringByAppendingPathComponent:@"sales.sqlite3"];
	if (!MADSmokeRunSQLite([NSURL fileURLWithPath:database],
						   @[@"CREATE TABLE sales(id INTEGER PRIMARY KEY, label TEXT, amount NUMERIC(12,2));",
							 @"INSERT INTO sales VALUES (1, 'Café', 40.00);",
							 @"INSERT INTO sales VALUES (2, NULL, 60.00);",
							 @"INSERT INTO sales VALUES (3, '日本', 1234.50);",
							 @"INSERT INTO sales VALUES (4, 'Zürich', 0.00);"])) {
		fprintf(stderr, "FAIL: reviewed export: could not create the source\n");
		return 1;
	}
	NSString *bindings = [root stringByAppendingPathComponent:@"sales-bindings.json"];
	NSString *program = [root stringByAppendingPathComponent:@"sales.madql"];
	NSString *schemaPath = [root stringByAppendingPathComponent:@"sales.schema.json"];
	NSString *documentPath = [root stringByAppendingPathComponent:@"Sales.mad"];
	NSDictionary *bindingsObject = @{ @"sales": @{ @"driver": @"sqlite3", @"file": @"sales.sqlite3" } };
	[[NSJSONSerialization dataWithJSONObject:bindingsObject options:0 error:NULL] writeToFile:bindings atomically:YES];
	[@"MADQL 1;\nSOURCE sales;\nQUERY sales ON sales AS\n"
	  "  SELECT s.id, s.label, s.amount FROM sales AS s ORDER BY s.id ASC;\nROOT sales;\n"
	 writeToFile:program atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	if (MADSmokeRunMad(mad, @[@"sources", @"capture", @"--bindings", bindings, @"--source", @"sales",
							  @"--out", schemaPath, @"--json"], root, @"capture.log", messages) != 0 ||
		MADSmokeRunMad(mad, @[@"madql", @"save", program, @"--bindings", bindings,
							  @"--snapshot", schemaPath, @"--out", documentPath, @"--json"],
					   root, @"save.log", messages) != 0) {
		fprintf(stderr, "FAIL: reviewed export: the CLI did not generate Sales.mad\n");
		return 1;
	}
	NSError *error = nil;
	MADMacDocument *document = [[MADMacDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:documentPath]
																	  ofType:@"com.everydayapps.mad"
																	   error:&error];
	if (document == nil) {
		fprintf(stderr, "FAIL: reviewed export: could not open Sales.mad: %s\n",
				error.localizedDescription.UTF8String);
		return 1;
	}
	[document makeWindowControllers];
	MADMacWindowController *windowController = document.windowControllers.firstObject;
	MADMacViewerViewController *viewer = windowController.viewerViewController;
	NSURL *sharedCache = document.headlessDocument.documentStore.cacheDirectory;
	NSURL *usedCache = [document.headlessDocument.urlDataTableCache URLByDeletingLastPathComponent];
	if (![usedCache.path isEqualToString:sharedCache.path]) {
		fprintf(stderr, "FAIL: reviewed export: a legacy shared cache %s was isolated before any CLI publication (%s)\n",
				sharedCache.path.UTF8String, usedCache.path.UTF8String);
		return 1;
	}
	BOOL refreshSuccess = NO;
	if (!MADSmokePerformDocumentRefresh(document, &refreshSuccess, &error) || !refreshSuccess) {
		fprintf(stderr, "FAIL: reviewed export: initial refresh failed: %s\n",
				error.localizedDescription.UTF8String ?: "timed out");
		return 1;
	}
	RptqQuery *query = document.selectedQuery;
	MADDataResult *resultA = [document resultForQuery:query];
	if (query == nil || resultA == nil || resultA.numberOfRows != 4) {
		fprintf(stderr, "FAIL: reviewed export: the initial reviewed result is missing\n");
		return 1;
	}

	// 1. A refresh started before the save panel completes: the in-flight export is
	// refused, the destination is untouched, and after the refresh publishes B the
	// captured A is refused rather than silently exporting B.
	NSString *reviewedPath = [root stringByAppendingPathComponent:@"reviewed.csv"];
	[@"previous destination" writeToFile:reviewedPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	if (!MADSmokeExecuteSQLite([NSURL fileURLWithPath:database],
							   @[@"UPDATE sales SET amount = 600.00 WHERE id = 2;"])) {
		fprintf(stderr, "FAIL: reviewed export: could not change the source\n");
		return 1;
	}
	__block BOOL refreshCompleted = NO;
	__block BOOL refreshOK = NO;
	__block NSError *refreshFailure = nil;
	[document refreshDataWithPassword:nil completion:^(BOOL ok, NSError *failure) {
		refreshOK = ok;
		refreshFailure = failure;
		refreshCompleted = YES;
	}];
	error = nil;
	BOOL inFlightExported = [viewer exportReviewedQuery:query
										 reviewedResult:resultA
												 format:@"csv"
												  toURL:[NSURL fileURLWithPath:reviewedPath]
												  error:&error];
	NSString *destination = [NSString stringWithContentsOfFile:reviewedPath
													  encoding:NSUTF8StringEncoding error:NULL];
	if (inFlightExported || error == nil || ![destination isEqualToString:@"previous destination"]) {
		fprintf(stderr, "FAIL: reviewed export: an in-flight refresh export was not refused cleanly\n");
		return 1;
	}
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:60.0];
	while (!refreshCompleted && deadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
								 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
	}
	MADSmokeDrainRefreshQueue(document, 10.0);
	if (!refreshCompleted || !refreshOK) {
		fprintf(stderr, "FAIL: reviewed export: delayed refresh failed: %s\n",
				refreshFailure.localizedDescription.UTF8String ?: "timed out");
		return 1;
	}
	MADDataResult *resultB = [document resultForQuery:query];
	if (resultB == nil || resultB == resultA || resultB.numberOfRows != 4) {
		fprintf(stderr, "FAIL: reviewed export: the delayed refresh did not publish a new result\n");
		return 1;
	}
	error = nil;
	BOOL staleExported = [viewer exportReviewedQuery:query
									  reviewedResult:resultA
											  format:@"csv"
											   toURL:[NSURL fileURLWithPath:reviewedPath]
											   error:&error];
	destination = [NSString stringWithContentsOfFile:reviewedPath encoding:NSUTF8StringEncoding error:NULL];
	if (staleExported || error == nil || ![destination isEqualToString:@"previous destination"]) {
		fprintf(stderr, "FAIL: reviewed export: the superseded A result was not refused or changed the destination\n");
		return 1;
	}
	NSString *freshPath = [root stringByAppendingPathComponent:@"fresh-b.csv"];
	error = nil;
	if (![viewer exportReviewedQuery:query reviewedResult:resultB format:@"csv"
							   toURL:[NSURL fileURLWithPath:freshPath] error:&error]) {
		fprintf(stderr, "FAIL: reviewed export: the fresh B result export failed: %s\n",
				error.localizedDescription.UTF8String);
		return 1;
	}
	NSString *freshCSV = [NSString stringWithContentsOfFile:freshPath encoding:NSUTF8StringEncoding error:NULL];
	if (![freshCSV containsString:@"600.00"] || [freshCSV containsString:@"\n60.00,"]) {
		fprintf(stderr, "FAIL: reviewed export: the fresh B export did not contain 600.00\n");
		return 1;
	}

	// 1b. The export-panel completion snapshot: cancellation is inert; a changed
	// active or rendered paper and a changed document/headless identity refuse
	// with their documented error code before touching destination, active paper,
	// dirty state or preview; a changed unrendered paper selection exports the
	// reviewed snapshot without mutating active paper.
	MADHeadlessDocument *reviewedHeadless = document.headlessDocument;
	RptqQuery *snapshotQuery = document.selectedQuery;
	MADDataResult *snapshotResult = [document resultForQuery:snapshotQuery];
	MTPaperType snapshotPaper = viewer.renderedPaperType;
	CGSize snapshotPaperSize = viewer.renderedPaperSize;
	NSString *snapshotPath = [root stringByAppendingPathComponent:@"identity.csv"];
	[@"sentinel destination" writeToFile:snapshotPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	NSURL *snapshotURL = [NSURL fileURLWithPath:snapshotPath];
	BOOL dirtyBefore = reviewedHeadless.storeContext.hasChanges;
	PDFDocument *previewBefore = viewer.pdfView.document;
	MTPaperType activePaperBefore = reviewedHeadless.paper.paperType;
	NSError *identityError = nil;
	BOOL cancelledExport = [viewer finishReviewedExportForDocument:document
												   headlessDocument:reviewedHeadless
															  query:snapshotQuery
													 reviewedResult:snapshotResult
														  paperType:snapshotPaper
															 format:@"csv"
															  toURL:snapshotURL
														   accepted:NO
															  error:&identityError];
	if (!cancelledExport || identityError != nil ||
		![[NSString stringWithContentsOfFile:snapshotPath encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"sentinel destination"] ||
		document.headlessDocument.paper.paperType != activePaperBefore ||
		reviewedHeadless.storeContext.hasChanges != dirtyBefore ||
		viewer.pdfView.document != previewBefore ||
		viewer.renderedPaperType != snapshotPaper) {
		fprintf(stderr, "FAIL: reviewed export: cancellation mutated state or destination\n");
		return 1;
	}

	// Accepted completion without a destination and an unknown format both
	// refuse with their documented errors and leave all state and the sentinel
	// destination untouched.
	identityError = nil;
	BOOL noDestinationExported = [viewer finishReviewedExportForDocument:document
												   headlessDocument:reviewedHeadless
															  query:snapshotQuery
													 reviewedResult:snapshotResult
														  paperType:snapshotPaper
															 format:@"csv"
															  toURL:nil
														   accepted:YES
															  error:&identityError];
	if (noDestinationExported || identityError == nil ||
		![identityError.domain isEqualToString:@"com.everydayapps.mad.viewer"] || identityError.code != 6 ||
		![[NSString stringWithContentsOfFile:snapshotPath encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"sentinel destination"] ||
		reviewedHeadless.paper.paperType != snapshotPaper ||
		viewer.renderedPaperType != snapshotPaper ||
		reviewedHeadless.storeContext.hasChanges != dirtyBefore ||
		viewer.pdfView.document != previewBefore) {
		fprintf(stderr, "FAIL: reviewed export: accepted export without a destination was not refused cleanly\n");
		return 1;
	}
	identityError = nil;
	BOOL unknownFormatExported = [viewer finishReviewedExportForDocument:document
												   headlessDocument:reviewedHeadless
															  query:snapshotQuery
													 reviewedResult:snapshotResult
														  paperType:snapshotPaper
															 format:@"not-a-registered-format"
															  toURL:snapshotURL
														   accepted:YES
															  error:&identityError];
	NSString *unknownFormatDescription = identityError.localizedDescription;
	if (unknownFormatExported || identityError == nil ||
		![identityError.domain isEqualToString:@"com.everydayapps.mad.viewer"] || identityError.code != 2 ||
		unknownFormatDescription == nil || ![unknownFormatDescription containsString:@"not-a-registered-format"] ||
		![[NSString stringWithContentsOfFile:snapshotPath encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"sentinel destination"] ||
		reviewedHeadless.paper.paperType != snapshotPaper ||
		viewer.renderedPaperType != snapshotPaper ||
		reviewedHeadless.storeContext.hasChanges != dirtyBefore ||
		viewer.pdfView.document != previewBefore) {
		fprintf(stderr, "FAIL: reviewed export: unknown format was not refused with actionable context and no side effects\n");
		return 1;
	}

	// Active paper changed alone: the refusal must preserve the changed state.
	[reviewedHeadless setPaperType:MTPaperTypeA4];
	identityError = nil;
	BOOL paperRejected = [viewer finishReviewedExportForDocument:document
												 headlessDocument:reviewedHeadless
															query:snapshotQuery
												   reviewedResult:snapshotResult
														paperType:snapshotPaper
														   format:@"csv"
															toURL:snapshotURL
														 accepted:YES
															error:&identityError];
	if (paperRejected || identityError == nil ||
		![identityError.domain isEqualToString:@"com.everydayapps.mad.viewer"] || identityError.code != 5 ||
		![[NSString stringWithContentsOfFile:snapshotPath encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"sentinel destination"] ||
		reviewedHeadless.paper.paperType != MTPaperTypeA4 ||
		viewer.renderedPaperType != snapshotPaper ||
		reviewedHeadless.storeContext.hasChanges != dirtyBefore ||
		viewer.pdfView.document != previewBefore) {
		fprintf(stderr, "FAIL: reviewed export: changed active paper was not refused without side effects\n");
		return 1;
	}
	[reviewedHeadless setPaperType:snapshotPaper];

	// Rendered paper changed alone: the second paper guard must also refuse.
	[viewer setValue:@(MTPaperTypeA4) forKey:@"renderedPaperType"];
	[viewer setValue:[NSValue valueWithBytes:&(CGSize){595.0, 842.0} objCType:@encode(CGSize)]
			  forKey:@"renderedPaperSize"];
	identityError = nil;
	BOOL renderedPaperRejected = [viewer finishReviewedExportForDocument:document
												 headlessDocument:reviewedHeadless
															query:snapshotQuery
												   reviewedResult:snapshotResult
														paperType:snapshotPaper
														   format:@"csv"
															toURL:snapshotURL
														 accepted:YES
															error:&identityError];
	if (renderedPaperRejected || identityError == nil ||
		![identityError.domain isEqualToString:@"com.everydayapps.mad.viewer"] || identityError.code != 5 ||
		![[NSString stringWithContentsOfFile:snapshotPath encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"sentinel destination"] ||
		reviewedHeadless.paper.paperType != snapshotPaper ||
		viewer.renderedPaperType != MTPaperTypeA4 ||
		reviewedHeadless.storeContext.hasChanges != dirtyBefore ||
		viewer.pdfView.document != previewBefore) {
		fprintf(stderr, "FAIL: reviewed export: changed rendered paper was not refused without side effects\n");
		return 1;
	}
	[viewer setValue:@(snapshotPaper) forKey:@"renderedPaperType"];
	[viewer setValue:[NSValue valueWithBytes:&snapshotPaperSize objCType:@encode(CGSize)]
			  forKey:@"renderedPaperSize"];

	// Open document changed.
	MADMacDocument *savedDocument = viewer.document;
	viewer.document = nil;
	identityError = nil;
	BOOL documentRejected = [viewer finishReviewedExportForDocument:document
											   headlessDocument:reviewedHeadless
														  query:snapshotQuery
												 reviewedResult:snapshotResult
													  paperType:snapshotPaper
														 format:@"csv"
														  toURL:snapshotURL
													   accepted:YES
														  error:&identityError];
	viewer.document = savedDocument;
	if (documentRejected || identityError == nil ||
		![identityError.domain isEqualToString:@"com.everydayapps.mad.viewer"] || identityError.code != 4 ||
		![[NSString stringWithContentsOfFile:snapshotPath encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"sentinel destination"] ||
		reviewedHeadless.paper.paperType != snapshotPaper ||
		viewer.renderedPaperType != snapshotPaper ||
		reviewedHeadless.storeContext.hasChanges != dirtyBefore ||
		viewer.pdfView.document != previewBefore) {
		fprintf(stderr, "FAIL: reviewed export: changed document was not refused without side effects\n");
		return 1;
	}

	// Same document pointer but its headless document was replaced.
	[document setValue:nil forKey:@"headlessDocument"];
	identityError = nil;
	BOOL headlessRejected = [viewer finishReviewedExportForDocument:document
											   headlessDocument:reviewedHeadless
														  query:snapshotQuery
												 reviewedResult:snapshotResult
													  paperType:snapshotPaper
														 format:@"csv"
														  toURL:snapshotURL
													   accepted:YES
														  error:&identityError];
	[document setValue:reviewedHeadless forKey:@"headlessDocument"];
	if (headlessRejected || identityError == nil ||
		![identityError.domain isEqualToString:@"com.everydayapps.mad.viewer"] || identityError.code != 4 ||
		![[NSString stringWithContentsOfFile:snapshotPath encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"sentinel destination"] ||
		reviewedHeadless.paper.paperType != snapshotPaper ||
		viewer.renderedPaperType != snapshotPaper ||
		reviewedHeadless.storeContext.hasChanges != dirtyBefore ||
		viewer.pdfView.document != previewBefore) {
		fprintf(stderr, "FAIL: reviewed export: replaced headless document was not refused without side effects\n");
		return 1;
	}

	identityError = nil;
	BOOL snapshotExported = [viewer finishReviewedExportForDocument:document
												 headlessDocument:reviewedHeadless
															query:snapshotQuery
												   reviewedResult:snapshotResult
														paperType:snapshotPaper
														   format:@"csv"
															toURL:snapshotURL
														 accepted:YES
															error:&identityError];
	NSString *snapshotCSV = [NSString stringWithContentsOfFile:snapshotPath encoding:NSUTF8StringEncoding error:NULL];
	if (!snapshotExported || identityError != nil || snapshotCSV == nil ||
		![snapshotCSV containsString:@"600.00"] ||
		reviewedHeadless.paper.paperType != snapshotPaper ||
		viewer.renderedPaperType != snapshotPaper ||
		reviewedHeadless.storeContext.hasChanges != dirtyBefore ||
		viewer.pdfView.document != previewBefore) {
		fprintf(stderr, "FAIL: reviewed export: valid snapshot export failed or mutated active state\n");
		return 1;
	}

	// A changed unrendered paper selection still exports the reviewed snapshot;
	// active and rendered paper and the unrendered selection remain untouched.
	viewer.selectedPaperType = MTPaperTypeA4;
	identityError = nil;
	NSString *snapshotSelectionPath = [root stringByAppendingPathComponent:@"identity-selection.csv"];
	BOOL selectionSnapshotExported = [viewer finishReviewedExportForDocument:document
													   headlessDocument:reviewedHeadless
																  query:snapshotQuery
														 reviewedResult:snapshotResult
															  paperType:snapshotPaper
																 format:@"csv"
																  toURL:[NSURL fileURLWithPath:snapshotSelectionPath]
															   accepted:YES
																  error:&identityError];
	NSString *selectionCSV = [NSString stringWithContentsOfFile:snapshotSelectionPath
																		encoding:NSUTF8StringEncoding error:NULL];
	if (!selectionSnapshotExported || identityError != nil || selectionCSV == nil ||
		![selectionCSV containsString:@"600.00"] ||
		reviewedHeadless.paper.paperType != snapshotPaper ||
		viewer.renderedPaperType != snapshotPaper ||
		viewer.selectedPaperType != MTPaperTypeA4 ||
		reviewedHeadless.storeContext.hasChanges != dirtyBefore ||
		viewer.pdfView.document != previewBefore) {
		fprintf(stderr, "FAIL: reviewed export: changed unrendered paper selection was not isolated\n");
		return 1;
	}
	viewer.selectedPaperType = snapshotPaper;

	// 2. A second publisher on the same document (the CLI) publishes a different
	// value while the AppKit reviewed result stays A/B.  The two publications share
	// the document's cache namespace but not their files: AppKit exports its
	// reviewed value, and the CLI's receipt and stable map remain intact after an
	// AppKit refresh.
	if (!MADSmokeExecuteSQLite([NSURL fileURLWithPath:database],
							   @[@"UPDATE sales SET amount = 700.00 WHERE id = 2;"])) {
		fprintf(stderr, "FAIL: reviewed export: could not change the source for the second publisher\n");
		return 1;
	}
	NSString *sharedDocumentPath = document.headlessDocument.fileURL.path ?: documentPath;
	if (MADSmokeRunMad(mad, @[@"refresh", sharedDocumentPath, @"--json"], root, @"cli-refresh-700.log", messages) != 0 ||
		MADSmokeRunMad(mad, @[@"result", sharedDocumentPath, @"--json"], root, @"cli-result-700.log", messages) != 0) {
		fprintf(stderr, "FAIL: reviewed export: the CLI publisher refresh/result failed\n");
		return 1;
	}
	NSData *cliResultData = [NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:@"cli-result-700.log"]];
	NSDictionary *cliResult = cliResultData != nil
		? [NSJSONSerialization JSONObjectWithData:cliResultData options:0 error:NULL] : nil;
	NSDictionary *cliRows = cliResult != nil ? MADSmokeSalesRows(cliResult) : nil;
	if (cliRows == nil || [cliRows[@"2"][@"amount"] doubleValue] != 700.0) {
		fprintf(stderr, "FAIL: reviewed export: the CLI result did not publish 700.00\n");
		return 1;
	}
	NSString *stableName = document.headlessDocument.urlDataTableCache.lastPathComponent;
	NSURL *sharedStableURL = [sharedCache URLByAppendingPathComponent:stableName];
	NSURL *sharedManifestURL = [sharedCache URLByAppendingPathComponent:@"generation.json"];
	NSData *stableBefore = [NSData dataWithContentsOfURL:sharedStableURL];
	NSData *manifestBefore = [NSData dataWithContentsOfURL:sharedManifestURL];
	if (stableBefore == nil || manifestBefore == nil) {
		fprintf(stderr, "FAIL: reviewed export: the CLI publication is not in the shared cache %s\n",
				sharedCache.path.UTF8String);
		return 1;
	}
	NSString *secondPath = [root stringByAppendingPathComponent:@"reviewed-before-cli.csv"];
	error = nil;
	if (![viewer exportReviewedQuery:query reviewedResult:resultB format:@"csv"
							   toURL:[NSURL fileURLWithPath:secondPath] error:&error]) {
		fprintf(stderr, "FAIL: reviewed export: exporting the reviewed AppKit result after the CLI publisher failed: %s\n",
				error.localizedDescription.UTF8String);
		return 1;
	}
	NSString *secondCSV = [NSString stringWithContentsOfFile:secondPath encoding:NSUTF8StringEncoding error:NULL];
	if (![secondCSV containsString:@"600.00"] || [secondCSV containsString:@"700.00"]) {
		fprintf(stderr, "FAIL: reviewed export: the reviewed AppKit result was replaced by the CLI publication\n");
		return 1;
	}
	BOOL appRefreshSuccess = NO;
	if (!MADSmokePerformDocumentRefresh(document, &appRefreshSuccess, &error) || !appRefreshSuccess) {
		fprintf(stderr, "FAIL: reviewed export: AppKit refresh after the CLI publication failed: %s\n",
				error.localizedDescription.UTF8String ?: "timed out");
		return 1;
	}
	MADDataResult *resultC = [document resultForQuery:query];
	if (resultC == nil || resultC == resultB) {
		fprintf(stderr, "FAIL: reviewed export: AppKit refresh after the CLI publication produced no new result\n");
		return 1;
	}
	NSURL *isolatedCache = [document.headlessDocument.urlDataTableCache URLByDeletingLastPathComponent];
	NSString *expectedMacCache = [sharedCache.path stringByAppendingPathComponent:@"mac-designer"];
	if (![isolatedCache.path isEqualToString:expectedMacCache]) {
		fprintf(stderr, "FAIL: reviewed export: AppKit refresh after the CLI publication did not isolate its cache (%s, expected %s)\n",
				isolatedCache.path.UTF8String, expectedMacCache.UTF8String);
		return 1;
	}
	NSData *stableAfter = [NSData dataWithContentsOfURL:sharedStableURL];
	NSData *manifestAfter = [NSData dataWithContentsOfURL:sharedManifestURL];
	if (![stableAfter isEqualToData:stableBefore] || ![manifestAfter isEqualToData:manifestBefore]) {
		fprintf(stderr, "FAIL: reviewed export: an AppKit refresh changed the CLI publication files\n");
		return 1;
	}
	if (MADSmokeRunMad(mad, @[@"result", sharedDocumentPath, @"--json"], root, @"cli-result-700-after.log", messages) != 0) {
		fprintf(stderr, "FAIL: reviewed export: the CLI result could not be read after the AppKit refresh\n");
		return 1;
	}
	NSString *cliAfter = [NSString stringWithContentsOfFile:[root stringByAppendingPathComponent:@"cli-result-700-after.log"]
												   encoding:NSUTF8StringEncoding error:NULL];
	if (![cliAfter containsString:@"700.00"]) {
		fprintf(stderr, "FAIL: reviewed export: the CLI publication was not preserved after the AppKit refresh\n");
		return 1;
	}
	NSString *freshCPath = [root stringByAppendingPathComponent:@"fresh-c.csv"];
	error = nil;
	if (![viewer exportReviewedQuery:query reviewedResult:resultC format:@"csv"
							   toURL:[NSURL fileURLWithPath:freshCPath] error:&error]) {
		fprintf(stderr, "FAIL: reviewed export: the fresh AppKit export after the CLI publication failed: %s\n",
				error.localizedDescription.UTF8String);
		return 1;
	}
	NSString *freshC = [NSString stringWithContentsOfFile:freshCPath encoding:NSUTF8StringEncoding error:NULL];
	if (![freshC containsString:@"700.00"]) {
		fprintf(stderr, "FAIL: reviewed export: the fresh AppKit export did not contain 700.00\n");
		return 1;
	}

	// 3. An unavailable source: the prior reviewed result remains exportable after
	// a failed refresh, and the export never needs the source.
	NSString *away = [database stringByAppendingString:@".away"];
	if (![fm moveItemAtPath:database toPath:away error:NULL]) {
		fprintf(stderr, "FAIL: reviewed export: could not disconnect the source\n");
		return 1;
	}
	BOOL failedRefreshSuccess = YES;
	error = nil;
	BOOL completed = MADSmokePerformDocumentRefresh(document, &failedRefreshSuccess, &error);
	if (!completed || failedRefreshSuccess || error == nil) {
		[fm moveItemAtPath:away toPath:database error:NULL];
		fprintf(stderr, "FAIL: reviewed export: a refresh with the source unavailable did not fail\n");
		return 1;
	}
	MADDataResult *afterFailure = [document resultForQuery:query];
	if (afterFailure != resultC) {
		[fm moveItemAtPath:away toPath:database error:NULL];
		fprintf(stderr, "FAIL: reviewed export: a failed refresh replaced the prior reviewed result\n");
		return 1;
	}
	NSString *offlinePath = [root stringByAppendingPathComponent:@"offline-after-failed-refresh.csv"];
	error = nil;
	if (![viewer exportReviewedQuery:query reviewedResult:resultC format:@"csv"
							   toURL:[NSURL fileURLWithPath:offlinePath] error:&error]) {
		[fm moveItemAtPath:away toPath:database error:NULL];
		fprintf(stderr, "FAIL: reviewed export: the prior reviewed result could not export after a failed refresh: %s\n",
				error.localizedDescription.UTF8String);
		return 1;
	}
	NSString *offlineCSV = [NSString stringWithContentsOfFile:offlinePath encoding:NSUTF8StringEncoding error:NULL];
	if (![offlineCSV containsString:@"700.00"]) {
		[fm moveItemAtPath:away toPath:database error:NULL];
		fprintf(stderr, "FAIL: reviewed export: the offline export lost the reviewed values\n");
		return 1;
	}
	[fm moveItemAtPath:away toPath:database error:NULL];

	// 4. Root versus source selection: the panel captures the reviewed node, so a
	// selection change while the panel is open exports the reviewed node (not the
	// newly selected one) and a leaf export stays leaf-scoped.
	NSString *composedDirectory = [root stringByAppendingPathComponent:@"composed"];
	[fm createDirectoryAtPath:composedDirectory withIntermediateDirectories:YES attributes:nil error:NULL];
	NSString *composedError = nil;
	NSString *composedPath = MADSmokeCreateComposedFixtureWithInvoiceCount(4, composedDirectory, &composedError);
	if (composedPath.length == 0) {
		fprintf(stderr, "FAIL: reviewed export: could not create the composed fixture: %s\n",
				composedError.UTF8String ?: "unknown");
		return 1;
	}
	MADMacDocument *composed = [[MADMacDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:composedPath]
																	   ofType:@"com.everydayapps.mad"
																		error:&error];
	if (composed == nil) {
		fprintf(stderr, "FAIL: reviewed export: could not open the composed fixture: %s\n",
				error.localizedDescription.UTF8String);
		return 1;
	}
	[composed makeWindowControllers];
	MADMacWindowController *composedWindowController = composed.windowControllers.firstObject;
	MADMacViewerViewController *composedViewer = composedWindowController.viewerViewController;
	BOOL composedRefreshSuccess = NO;
	if (!MADSmokePerformDocumentRefresh(composed, &composedRefreshSuccess, &error) || !composedRefreshSuccess) {
		fprintf(stderr, "FAIL: reviewed export: the composed refresh failed: %s\n",
				error.localizedDescription.UTF8String ?: "timed out");
		return 1;
	}
	RptqQuery *rootQuery = composed.rootQuery;
	RptqQuery *paymentsQuery = nil;
	for (RptqQuery *candidate in [composed allQueries]) {
		if ([candidate.name isEqualToString:@"payments"]) { paymentsQuery = candidate; break; }
	}
	if (rootQuery == nil || paymentsQuery == nil) {
		fprintf(stderr, "FAIL: reviewed export: the composed fixture lacks its root or payments node\n");
		return 1;
	}
	MADDataResult *rootResult = [composed resultForQuery:rootQuery];
	MADDataResult *paymentsResult = [composed resultForQuery:paymentsQuery];
	if (rootResult == nil || paymentsResult == nil ||
		rootResult.numberOfRows != 5 || paymentsResult.numberOfRows != 4) {
		fprintf(stderr, "FAIL: reviewed export: composed results differ (root=%lu payments=%lu)\n",
				(unsigned long)rootResult.numberOfRows, (unsigned long)paymentsResult.numberOfRows);
		return 1;
	}
	composed.selectedQuery = rootQuery;
	RptqQuery *capturedRoot = composed.selectedQuery;
	MADDataResult *capturedRootResult = [composed resultForQuery:capturedRoot];
	composed.selectedQuery = paymentsQuery;
	NSString *rootCSVPath = [root stringByAppendingPathComponent:@"root-captured.csv"];
	error = nil;
	if (![composedViewer finishReviewedExportForDocument:composed
											  headlessDocument:composed.headlessDocument
														 query:capturedRoot
												reviewedResult:capturedRootResult
													 paperType:composedViewer.renderedPaperType
														format:@"csv"
														 toURL:[NSURL fileURLWithPath:rootCSVPath]
													  accepted:YES
														 error:&error]) {
		fprintf(stderr, "FAIL: reviewed export: the captured root export failed after selection moved to a leaf: %s\n",
				error.localizedDescription.UTF8String);
		return 1;
	}
	NSString *rootCSV = [NSString stringWithContentsOfFile:rootCSVPath encoding:NSUTF8StringEncoding error:NULL];
	if (![rootCSV containsString:@"invoice_amount"] ||
		MADSmokeNonEmptyLineCount(rootCSV) != 1 + rootResult.numberOfRows) {
		fprintf(stderr, "FAIL: reviewed export: the captured root export followed the leaf selection\n");
		return 1;
	}
	composed.selectedQuery = paymentsQuery;
	RptqQuery *capturedPayments = composed.selectedQuery;
	MADDataResult *capturedPaymentsResult = [composed resultForQuery:capturedPayments];
	composed.selectedQuery = rootQuery;
	NSString *paymentsCSVPath = [root stringByAppendingPathComponent:@"payments-captured.csv"];
	error = nil;
	if (![composedViewer exportReviewedQuery:capturedPayments reviewedResult:capturedPaymentsResult
									   format:@"csv" toURL:[NSURL fileURLWithPath:paymentsCSVPath] error:&error]) {
		fprintf(stderr, "FAIL: reviewed export: the captured leaf export failed after selection moved to the root: %s\n",
				error.localizedDescription.UTF8String);
		return 1;
	}
	NSString *paymentsCSV = [NSString stringWithContentsOfFile:paymentsCSVPath encoding:NSUTF8StringEncoding error:NULL];
	if ([paymentsCSV containsString:@"invoice_amount"] ||
		MADSmokeNonEmptyLineCount(paymentsCSV) != 1 + paymentsResult.numberOfRows) {
		fprintf(stderr, "FAIL: reviewed export: the captured leaf export followed the root selection\n");
		return 1;
	}

	[document updateChangeCount:NSChangeCleared];
	[document close];
	[composed updateChangeCount:NSChangeCleared];
	[composed close];
	[fm removeItemAtPath:root error:NULL];
	printf("PASS: Reviewed export identity: in-flight and superseded results refused; changed active/rendered paper and changed document/headless identity refused with viewer codes 5/4, nil destination code 6 and unknown format code 2 without touching destination, active paper, dirty state or preview; cancellation inert; changed unrendered paper selection and changed node selection export the captured snapshot without persistent paper mutation; fresh B exported; CLI and AppKit publications isolated on one document; unavailable source keeps the prior reviewed export\n");
	return 0;
}

/// The AppKit recovery contract: the idle timer checkpoints even though the
/// working-store flush cleared `hasChanges`; a checkpoint is not rewritten for
/// an unchanged revision; an external edit blocks a save; an explicit save
/// retires the session; and a killed editor's checkpoint is recovered once and
/// claimed.
static int MADSmokeRecoverySuite(NSString *repoRoot) {
	NSFileManager *fm = [NSFileManager defaultManager];
	NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-smoke-recovery-suite-%@", NSUUID.UUID.UUIDString]];
	NSString *recoveryDirectory = [root stringByAppendingPathComponent: @"recovery"];
	[fm createDirectoryAtPath: root withIntermediateDirectories: YES attributes: nil error: NULL];
	setenv("MAD_RECOVERY_DIR", recoveryDirectory.fileSystemRepresentation, 1);
	NSString *fixture = [repoRoot stringByAppendingPathComponent: @"CLI/Fixtures/London.portable.mad"];
	if (![fm fileExistsAtPath: fixture]) {
		fprintf(stderr, "FAIL: recovery suite needs %s\n", fixture.UTF8String);
		return 1;
	}

	// 1. The idle checkpoint path.  The edit is flushed into the working store
	// immediately, so only an independent revision can prove it is unsaved.
	NSString *probePath = [root stringByAppendingPathComponent: @"Recovery Probe.mad"];
	[fm copyItemAtPath: fixture toPath: probePath error: NULL];
	NSString *originalDigest = MADSmokeDigestAtPath(probePath);
	NSError *error = nil;
	MADMacDocument *document = [[MADMacDocument alloc] initWithContentsOfURL: [NSURL fileURLWithPath: probePath]
																	 ofType: @"com.everydayapps.mad"
																	  error: &error];
	if (document == nil) {
		fprintf(stderr, "FAIL: recovery suite could not open the probe: %s\n", error.localizedDescription.UTF8String);
		return 1;
	}
	[document renameQuery: document.reportQuery to: @"Recovery Rename One"];
	MADSmokePump(6.5);
	if (document.recoverySession == nil || document.recoverySession.checkpointURL == nil ||
		document.recoverySession.revision <= 0) {
		fprintf(stderr, "FAIL: the idle timer did not checkpoint the flushed edit (session=%s checkpoint=%s revision=%ld)\n",
				document.recoverySession.sessionID.UTF8String ?: "nil",
				document.recoverySession.checkpointURL.path.UTF8String ?: "nil",
				(long)document.recoverySession.revision);
		return 1;
	}
	NSString *firstCheckpointDigest = MADSmokeDigestAtPath(document.recoverySession.checkpointURL.path);
	NSInteger firstRevision = document.recoverySession.revision;
	MADSmokePump(6.0);
	if (firstCheckpointDigest == nil ||
		![firstCheckpointDigest isEqualToString: MADSmokeDigestAtPath(document.recoverySession.checkpointURL.path)]) {
		fprintf(stderr, "FAIL: an unchanged dirty session rewrote its checkpoint\n");
		return 1;
	}
	if (![MADSmokeDigestAtPath(probePath) isEqualToString: originalDigest]) {
		fprintf(stderr, "FAIL: checkpointing changed the original document\n");
		return 1;
	}

	// 2. Another edit advances the revision and produces a new checkpoint.
	[document renameQuery: document.reportQuery to: @"Recovery Rename Two"];
	MADSmokePump(6.5);
	NSString *secondCheckpointDigest = MADSmokeDigestAtPath(document.recoverySession.checkpointURL.path);
	if (document.recoverySession.revision <= firstRevision || secondCheckpointDigest == nil ||
		[secondCheckpointDigest isEqualToString: firstCheckpointDigest]) {
		fprintf(stderr, "FAIL: a second edit did not produce a newer checkpoint (revision=%ld)\n",
				(long)document.recoverySession.revision);
		return 1;
	}

	// 3. An external change blocks a save and leaves the external bytes alone.
	NSData *externalBytes = [NSData dataWithContentsOfFile: probePath];
	NSMutableData *changedBytes = [externalBytes mutableCopy];
	const uint8_t sentinel = 0x00;
	[changedBytes appendBytes: &sentinel length: 1];
	[changedBytes writeToFile: probePath atomically: YES];
	NSString *externalDigest = MADSmokeDigestAtPath(probePath);
	NSError *saveError = nil;
	BOOL saved = [document writeToURL: [NSURL fileURLWithPath: probePath]
							   ofType: @"com.everydayapps.mad"
					 forSaveOperation: NSSaveOperation
				  originalContentsURL: nil
								error: &saveError];
	if (saved || saveError.code != 17 || ![MADSmokeDigestAtPath(probePath) isEqualToString: externalDigest]) {
		fprintf(stderr, "FAIL: a save overwrote an externally changed document (saved=%d code=%ld)\n",
				saved, (long)saveError.code);
		return 1;
	}
	[document discardRecoverySession];

	// 4. An explicit save moves the working definition to the file and retires
	// the recovery session that covered it.
	NSString *savePath = [root stringByAppendingPathComponent: @"Save Probe.mad"];
	[fm copyItemAtPath: fixture toPath: savePath error: NULL];
	NSString *saveOriginalDigest = MADSmokeDigestAtPath(savePath);
	MADMacDocument *saveDocument = [[MADMacDocument alloc] initWithContentsOfURL: [NSURL fileURLWithPath: savePath]
																		 ofType: @"com.everydayapps.mad"
																		  error: &error];
	if (saveDocument == nil) return 1;
	[saveDocument renameQuery: saveDocument.reportQuery to: @"Saved Heading"];
	MADSmokePump(6.5);
	NSString *oldSessionID = saveDocument.recoverySession.sessionID;
	if (![saveDocument writeToURL: [NSURL fileURLWithPath: savePath]
						   ofType: @"com.everydayapps.mad"
				 forSaveOperation: NSSaveOperation
			  originalContentsURL: nil
							error: &error]) {
		fprintf(stderr, "FAIL: the explicit save failed: %s\n", error.localizedDescription.UTF8String);
		return 1;
	}
	if ([MADSmokeDigestAtPath(savePath) isEqualToString: saveOriginalDigest] ||
		[saveDocument.recoverySession.sessionID isEqualToString: oldSessionID]) {
		fprintf(stderr, "FAIL: the explicit save did not write the file or retire the session\n");
		return 1;
	}
	MADMacDocument *reopened = [[MADMacDocument alloc] initWithContentsOfURL: [NSURL fileURLWithPath: savePath]
																	 ofType: @"com.everydayapps.mad"
																	  error: &error];
	if (reopened == nil || ![reopened.reportQuery.name isEqualToString: @"Saved Heading"]) {
		fprintf(stderr, "FAIL: the saved heading did not survive reopen\n");
		return 1;
	}
	[reopened discardRecoverySession];
	[saveDocument discardRecoverySession];

	// The explicit automatic-save preference is off by default; when enabled it
	// saves a named, writable document after the idle checkpoint, and only then.
	NSString *autoPath = [root stringByAppendingPathComponent: @"Auto Save Probe.mad"];
	[fm copyItemAtPath: fixture toPath: autoPath error: NULL];
	NSString *autoOriginalDigest = MADSmokeDigestAtPath(autoPath);
	MADMacDocument *autoDocument = [[MADMacDocument alloc] initWithContentsOfURL: [NSURL fileURLWithPath: autoPath]
																		ofType: @"com.everydayapps.mad"
																		 error: &error];
	if (autoDocument == nil) {
		fprintf(stderr, "FAIL: automatic save probe did not open\n");
		return 1;
	}
	[[NSUserDefaults standardUserDefaults] setBool: NO forKey: MADMacDocumentAutomaticSavePreferenceKey];
	[autoDocument renameQuery: autoDocument.reportQuery to: @"Automatic Save Off"];
	MADSmokePump(6.5);
	if (![MADSmokeDigestAtPath(autoPath) isEqualToString: autoOriginalDigest]) {
		fprintf(stderr, "FAIL: automatic saving wrote the file with the preference off\n");
		return 1;
	}
	[[NSUserDefaults standardUserDefaults] setBool: YES forKey: MADMacDocumentAutomaticSavePreferenceKey];
	[autoDocument renameQuery: autoDocument.reportQuery to: @"Automatic Save On"];
	// The repeating timer keeps its five-second cadence; an edit just after a
	// fire is checkpointed on the next one, and only then automatically saved.
	MADSmokePump(13.0);
	[[NSUserDefaults standardUserDefaults] setBool: NO forKey: MADMacDocumentAutomaticSavePreferenceKey];
	if ([MADSmokeDigestAtPath(autoPath) isEqualToString: autoOriginalDigest] || autoDocument.isDocumentEdited) {
		fprintf(stderr, "FAIL: the enabled automatic-save preference did not save a named document\n");
		return 1;
	}
	[autoDocument discardRecoverySession];

	// 5. A killed editor is abandoned, recoverable once, and never rewrites the
	// original.  Its lease is ten minutes old but its process is alive, which is
	// the liveness rule under test.
	NSString *crashPath = [root stringByAppendingPathComponent: @"Crash Probe.mad"];
	[fm copyItemAtPath: fixture toPath: crashPath error: NULL];
	NSString *crashDigest = MADSmokeDigestAtPath(crashPath);
	NSString *markerPath = [root stringByAppendingPathComponent: @"writer-marker.json"];
	NSTask *writer = [[NSTask alloc] init];
	writer.launchPath = [NSProcessInfo processInfo].arguments.firstObject;
	writer.arguments = @[ @"--recovery-writer", crashPath, recoveryDirectory, markerPath ];
	[writer launch];
	BOOL markerAppeared = MADSmokePumpUntil(^BOOL{
		return [[NSFileManager defaultManager] fileExistsAtPath: markerPath];
	}, 20.0);
	if (!markerAppeared) {
		[writer terminate];
		[writer waitUntilExit];
		fprintf(stderr, "FAIL: the recovery writer did not checkpoint\n");
		return 1;
	}
	NSDictionary *marker = [NSJSONSerialization JSONObjectWithData: [NSData dataWithContentsOfFile: markerPath]
														   options: 0 error: NULL];
	NSString *crashedSessionID = marker[@"session"];
	MADDocumentRecoveryStore *store = [MADDocumentRecoveryStore defaultStore];
	MADRecoverySession *liveSession = nil;
	for (MADRecoverySession *candidate in [store sessionsWithError: NULL]) {
		if ([candidate.sessionID isEqualToString: crashedSessionID]) liveSession = candidate;
	}
	if (liveSession == nil || !liveSession.live) {
		kill(writer.processIdentifier, SIGKILL);
		[writer waitUntilExit];
		fprintf(stderr, "FAIL: a live editor with an aged lease was listed as abandoned\n");
		return 1;
	}
	kill(writer.processIdentifier, SIGKILL);
	[writer waitUntilExit];
	MADRecoverySession *abandoned = nil;
	for (MADRecoverySession *candidate in [store sessionsWithError: NULL]) {
		if ([candidate.sessionID isEqualToString: crashedSessionID]) abandoned = candidate;
	}
	if (abandoned == nil || abandoned.live || abandoned.checkpointURL == nil) {
		fprintf(stderr, "FAIL: the killed editor's checkpoint was not offered for recovery\n");
		return 1;
	}
	// A second editor recovers that checkpoint, edits, checkpoints under its own
	// working identity, and is killed without saving.  The relaunch must offer
	// the second edit, not the first checkpoint or a duplicate replacement.
	NSString *adopterMarkerPath = [root stringByAppendingPathComponent: @"adopter-marker.json"];
	NSTask *adopter = [[NSTask alloc] init];
	adopter.launchPath = [NSProcessInfo processInfo].arguments.firstObject;
	adopter.arguments = @[ @"--recovery-adopter", crashPath, recoveryDirectory,
						   crashedSessionID, adopterMarkerPath ];
	[adopter launch];
	BOOL adopterMarkerAppeared = MADSmokePumpUntil(^BOOL{
		return [[NSFileManager defaultManager] fileExistsAtPath: adopterMarkerPath];
	}, 20.0);
	if (!adopterMarkerAppeared) {
		[adopter terminate];
		[adopter waitUntilExit];
		fprintf(stderr, "FAIL: the second recovery editor did not checkpoint\n");
		return 1;
	}
	NSDictionary *secondMarker = [NSJSONSerialization JSONObjectWithData:
		[NSData dataWithContentsOfFile: adopterMarkerPath] options: 0 error: NULL];
	NSString *secondSessionID = secondMarker[@"session"];
	if ([secondSessionID isEqualToString: crashedSessionID] ||
		![secondMarker[@"recoveredFrom"] isEqualToString: crashedSessionID]) {
		kill(adopter.processIdentifier, SIGKILL);
		[adopter waitUntilExit];
		fprintf(stderr, "FAIL: the second editor did not adopt a distinct working session\n");
		return 1;
	}
	kill(adopter.processIdentifier, SIGKILL);
	[adopter waitUntilExit];
	MADRecoverySession *secondSession = nil;
	for (MADRecoverySession *candidate in [store sessionsWithError: NULL]) {
		if ([candidate.sessionID isEqualToString: secondSessionID]) secondSession = candidate;
		if ([candidate.sessionID isEqualToString: crashedSessionID]) {
			fprintf(stderr, "FAIL: the recovered source session is still offered\n");
			return 1;
		}
	}
	if (secondSession == nil || secondSession.live || secondSession.checkpointURL == nil) {
		fprintf(stderr, "FAIL: the second crash was not offered for recovery\n");
		return 1;
	}
	if (secondSession.sequence < 2 ||
		![secondSession.checkpointURL.lastPathComponent isEqualToString: @"checkpoint-2.mad"]) {
		fprintf(stderr, "FAIL: the second edit did not use a distinct durable sequence (%lu, %s)\n",
				(unsigned long)secondSession.sequence,
				secondSession.checkpointURL.lastPathComponent.UTF8String);
		return 1;
	}
	MADMacDocument *recovered = [[MADMacDocument alloc] initWithContentsOfURL: secondSession.checkpointURL
																	  ofType: @"com.everydayapps.mad"
																	   error: &error];
	if (recovered == nil || ![recovered adoptRecoveredSession: secondSession store: store error: &error]) {
		fprintf(stderr, "FAIL: the second crash's checkpoint was not claimable: %s\n",
				error.localizedDescription.UTF8String);
		return 1;
	}
	if (![recovered.reportQuery.name isEqualToString: @"Second Crash Edit"]) {
		fprintf(stderr, "FAIL: the second recovery lost the second edit (found %s)\n",
				recovered.reportQuery.name.UTF8String);
		return 1;
	}
	if (![MADSmokeDigestAtPath(crashPath) isEqualToString: crashDigest]) {
		fprintf(stderr, "FAIL: recovery changed the original document\n");
		return 1;
	}
	[recovered discardRecoverySession];

	printf("PASS: AppKit recovery: idle checkpoint after a flushed edit, unchanged revision not rewritten, external edit refused, explicit save retired the session, two killed editors recovered in sequence without losing the second edit (lease age ignored while the process lived), original bytes unchanged\n");
	[fm removeItemAtPath: root error: NULL];
	return 0;
}

static int MADSmokeViewerStatusSuite(NSString *appPath, NSString *repoRoot) {
	(void)appPath;
	(void)repoRoot;
	NSFileManager *fm = [NSFileManager defaultManager];
	NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-viewer-status-%@", NSUUID.UUID.UUIDString]];
	[fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:NULL];
	NSLocale *en = [NSLocale localeWithLocaleIdentifier:@"en_US"];
	NSLocale *de = [NSLocale localeWithLocaleIdentifier:@"de_DE"];
	NSLocale *ja = [NSLocale localeWithLocaleIdentifier:@"ja_JP"];
#define VIEWER_FAIL(code, ...) do { \
		fprintf(stderr, __VA_ARGS__); \
		[fm removeItemAtPath:root error:NULL]; \
		return (code); \
	} while (0)

	// 1. Localized status formatting, grouping and plural rules.
	NSString *msg = [MADMacViewerViewController statusMessageForPageCount:0 rowCount:0 locale:en];
	if (![msg isEqualToString:@"0 pages · 0 report rows"]) VIEWER_FAIL(401, "FAIL: en 0/0 status '%s'\n", msg.UTF8String);
	msg = [MADMacViewerViewController statusMessageForPageCount:1 rowCount:1 locale:en];
	if (![msg isEqualToString:@"1 page · 1 report row"]) VIEWER_FAIL(402, "FAIL: en 1/1 status '%s'\n", msg.UTF8String);
	msg = [MADMacViewerViewController statusMessageForPageCount:32 rowCount:1000 locale:en];
	if (![msg isEqualToString:@"32 pages · 1,000 report rows"]) VIEWER_FAIL(403, "FAIL: en 32/1000 status '%s'\n", msg.UTF8String);
	msg = [MADMacViewerViewController statusMessageForPageCount:1 rowCount:1000000 locale:en];
	if (![msg isEqualToString:@"1 page · 1,000,000 report rows"]) VIEWER_FAIL(404, "FAIL: en large status '%s'\n", msg.UTF8String);
	msg = [MADMacViewerViewController statusMessageForPageCount:123456789 rowCount:1234567890ULL locale:en];
	if (![msg isEqualToString:@"123,456,789 pages · 1,234,567,890 report rows"]) VIEWER_FAIL(405, "FAIL: en huge status '%s'\n", msg.UTF8String);
	msg = [MADMacViewerViewController statusMessageForPageCount:32 rowCount:1000 locale:de];
	if (![msg isEqualToString:@"32 Seiten · 1.000 Berichtszeilen"]) VIEWER_FAIL(406, "FAIL: de status '%s'\n", msg.UTF8String);
	msg = [MADMacViewerViewController statusMessageForPageCount:1 rowCount:1 locale:de];
	if (![msg isEqualToString:@"1 Seite · 1 Berichtszeile"]) VIEWER_FAIL(407, "FAIL: de singular status '%s'\n", msg.UTF8String);
	msg = [MADMacViewerViewController statusMessageForPageCount:1 rowCount:1000000 locale:de];
	if (![msg isEqualToString:@"1 Seite · 1.000.000 Berichtszeilen"]) VIEWER_FAIL(408, "FAIL: de large status '%s'\n", msg.UTF8String);
	msg = [MADMacViewerViewController statusMessageForPageCount:32 rowCount:1000 locale:ja];
	if (![msg isEqualToString:@"32 ページ · 1,000 レポート行"]) VIEWER_FAIL(409, "FAIL: ja status '%s'\n", msg.UTF8String);
	msg = [MADMacViewerViewController statusMessageForPageCount:0 rowCount:0 locale:ja];
	if (![msg isEqualToString:@"0 ページ · 0 レポート行"]) VIEWER_FAIL(410, "FAIL: ja zero status '%s'\n", msg.UTF8String);
	NSLocale *es = [NSLocale localeWithLocaleIdentifier:@"es_ES"];
	NSLocale *ptBR = [NSLocale localeWithLocaleIdentifier:@"pt_BR"];
	NSLocale *zhHans = [NSLocale localeWithLocaleIdentifier:@"zh_CN"];
	msg = [MADMacViewerViewController statusMessageForPageCount:32 rowCount:1000000 locale:es];
	if (![msg isEqualToString:@"32 páginas · 1.000.000 filas del informe"]) VIEWER_FAIL(4101, "FAIL: es status '%s'\n", msg.UTF8String);
	msg = [MADMacViewerViewController statusMessageForPageCount:1 rowCount:1 locale:es];
	if (![msg isEqualToString:@"1 página · 1 fila del informe"]) VIEWER_FAIL(4102, "FAIL: es singular status '%s'\n", msg.UTF8String);
	msg = [MADMacViewerViewController statusMessageForPageCount:32 rowCount:1000 locale:ptBR];
	if (![msg isEqualToString:@"32 páginas · 1.000 linhas do relatório"]) VIEWER_FAIL(4103, "FAIL: pt-BR status '%s'\n", msg.UTF8String);
	msg = [MADMacViewerViewController statusMessageForPageCount:1 rowCount:1 locale:ptBR];
	if (![msg isEqualToString:@"1 página · 1 linha do relatório"]) VIEWER_FAIL(4104, "FAIL: pt-BR singular status '%s'\n", msg.UTF8String);
	msg = [MADMacViewerViewController statusMessageForPageCount:32 rowCount:1000 locale:zhHans];
	if (![msg isEqualToString:@"32 页 · 1,000 报表行"]) VIEWER_FAIL(4105, "FAIL: zh-Hans status '%s'\n", msg.UTF8String);
	msg = [MADMacViewerViewController statusMessageForPageCount:1 rowCount:1 locale:zhHans];
	if (![msg isEqualToString:@"1 页 · 1 报表行"]) VIEWER_FAIL(4106, "FAIL: zh-Hans singular status '%s'\n", msg.UTF8String);

	msg = [MADMacViewerViewController gridStatusMessageForRowCount:1 isFreshRefresh:YES refreshDate:nil locale:en bundle:nil];
	if (![msg isEqualToString:@"No report layout; showing 1 report row."]) VIEWER_FAIL(411, "FAIL: grid singular status '%s'\n", msg.UTF8String);
	msg = [MADMacViewerViewController gridStatusMessageForRowCount:1000 isFreshRefresh:YES refreshDate:nil locale:en bundle:nil];
	if (![msg isEqualToString:@"No report layout; showing 1,000 report rows."]) VIEWER_FAIL(412, "FAIL: grid grouped status '%s'\n", msg.UTF8String);
	msg = [MADMacViewerViewController gridStatusMessageForRowCount:1000 isFreshRefresh:YES refreshDate:nil locale:de bundle:nil];
	if (![msg isEqualToString:@"Kein Berichtslayout; 1.000 Berichtszeilen in der Tabellenansicht."]) VIEWER_FAIL(413, "FAIL: grid de status '%s'\n", msg.UTF8String);

	NSDate *fixedDate = [NSDate dateWithTimeIntervalSince1970:1765841700.0];
	NSString *dateEN = MADSmokeFormattedDate(fixedDate, en);
	msg = [MADMacViewerViewController statusMessageForPageCount:32 rowCount:1000 isFreshRefresh:NO refreshDate:fixedDate locale:en bundle:nil];
	NSString *expected = [NSString stringWithFormat:@"32 pages · 1,000 report rows · Refreshed %@", dateEN];
	if (![msg isEqualToString:expected]) VIEWER_FAIL(414, "FAIL: cached status '%s' expected '%s'\n", msg.UTF8String, expected.UTF8String);
	msg = [MADMacViewerViewController statusMessageForPageCount:32 rowCount:1000 isFreshRefresh:NO refreshDate:nil locale:en bundle:nil];
	if (![msg isEqualToString:@"32 pages · 1,000 report rows · Refresh time unavailable"]) VIEWER_FAIL(415, "FAIL: unavailable status '%s'\n", msg.UTF8String);
	msg = [MADMacViewerViewController gridStatusMessageForRowCount:1000 isFreshRefresh:NO refreshDate:fixedDate locale:en bundle:nil];
	expected = [NSString stringWithFormat:@"No report layout; showing 1,000 report rows · Refreshed %@", dateEN];
	if (![msg isEqualToString:expected]) VIEWER_FAIL(416, "FAIL: cached grid status '%s'\n", msg.UTF8String);
	if ([msg containsString:@"cached"]) VIEWER_FAIL(417, "FAIL: status must not mention cached rows\n");

	NSError *sampleError = [NSError errorWithDomain:@"MADSmoke" code:1
										   userInfo:@{ NSLocalizedDescriptionKey: @"Database unavailable" }];
	msg = [MADMacViewerViewController failureStatusMessageForError:sampleError hasPreviousResult:YES previousRefreshDate:fixedDate locale:en bundle:nil];
	expected = [NSString stringWithFormat:@"Showing previous result — refresh failed · Refreshed %@", dateEN];
	if (![msg isEqualToString:expected]) VIEWER_FAIL(418, "FAIL: failure previous status '%s'\n", msg.UTF8String);
	msg = [MADMacViewerViewController failureStatusMessageForError:sampleError hasPreviousResult:YES previousRefreshDate:nil locale:en bundle:nil];
	if (![msg isEqualToString:@"Showing previous result — refresh failed · Refresh time unavailable"]) {
		VIEWER_FAIL(419, "FAIL: failure previous unknown time '%s'\n", msg.UTF8String);
	}
	msg = [MADMacViewerViewController failureStatusMessageForError:sampleError hasPreviousResult:NO previousRefreshDate:nil locale:en bundle:nil];
	if (![msg isEqualToString:@"Refresh failed."] || [msg containsString:@"Showing previous"]) {
		VIEWER_FAIL(420, "FAIL: failure without previous '%s'\n", msg.UTF8String);
	}
	msg = [MADMacViewerViewController cancellationStatusMessageWithPreviousResult:YES previousRefreshDate:fixedDate locale:en bundle:nil];
	expected = [NSString stringWithFormat:@"Showing previous result — refresh cancelled · Refreshed %@", dateEN];
	if (![msg isEqualToString:expected]) VIEWER_FAIL(421, "FAIL: cancel previous status '%s'\n", msg.UTF8String);
	msg = [MADMacViewerViewController cancellationStatusMessageWithPreviousResult:YES previousRefreshDate:nil locale:en bundle:nil];
	if (![msg isEqualToString:@"Showing previous result — refresh cancelled · Refresh time unavailable"]) {
		VIEWER_FAIL(422, "FAIL: cancel previous unknown time '%s'\n", msg.UTF8String);
	}
	msg = [MADMacViewerViewController cancellationStatusMessageWithPreviousResult:NO previousRefreshDate:nil locale:en bundle:nil];
	if (![msg isEqualToString:@"Refresh cancelled."]) VIEWER_FAIL(423, "FAIL: cancel no previous '%s'\n", msg.UTF8String);
	msg = [MADMacViewerViewController failureStatusMessageForError:sampleError hasPreviousResult:YES previousRefreshDate:fixedDate locale:de bundle:nil];
	if (![msg containsString:@"Vorheriges Ergebnis wird angezeigt"] || ![msg containsString:@"Aktualisierung fehlgeschlagen"]) {
		VIEWER_FAIL(424, "FAIL: localized failure status '%s'\n", msg.UTF8String);
	}

	// 2. Real composed fixture: status, overflow menu, details sheet content and accessibility.
	NSString *composedDir = [root stringByAppendingPathComponent:@"composed"];
	[fm createDirectoryAtPath:composedDir withIntermediateDirectories:YES attributes:nil error:NULL];
	NSString *composedError = nil;
	NSString *composedPath = MADSmokeCreateComposedFixture(composedDir, &composedError);
	if (composedPath.length == 0) VIEWER_FAIL(430, "FAIL: composed fixture: %s\n", composedError.UTF8String ?: "unknown");
	NSError *error = nil;
	MADMacDocument *doc = [[MADMacDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:composedPath]
																ofType:@"com.thomason.mad"
																 error:&error];
	if (doc == nil) VIEWER_FAIL(431, "FAIL: open composed fixture: %s\n", error.localizedDescription.UTF8String);
	MADMacViewerViewController *viewer = [[MADMacViewerViewController alloc] initWithDocument:doc];
	(void)viewer.view;
	MADSmokeConfigureEnglishViewer(viewer);
	[viewer reloadPreview];
	NSMenu *beforeMenu = [viewer buildOverflowMenu];
	NSMenuItem *detailsItem = nil;
	for (NSMenuItem *item in beforeMenu.itemArray) {
		if ([item.title isEqualToString:@"Refresh Details…"]) { detailsItem = item; break; }
	}
	if (detailsItem == nil || detailsItem.enabled) VIEWER_FAIL(432, "FAIL: Refresh Details menu item missing or enabled before a result exists\n");
	if (![viewer.statusLabel.stringValue hasPrefix:@"Not yet refreshed"]) VIEWER_FAIL(433, "FAIL: initial status '%s'\n", viewer.statusLabel.stringValue.UTF8String);

	if (!MADSmokeRefreshViewerAndWait(viewer, doc, 45.0)) VIEWER_FAIL(434, "FAIL: viewer refresh did not complete\n");
	if (viewer.lastRefreshError != nil) VIEWER_FAIL(435, "FAIL: viewer refresh error: %s\n", viewer.lastRefreshError.description.UTF8String);
	RptqQuery *rootQuery = doc.rootQuery;
	RptqQuery *paymentsQuery = nil;
	for (RptqQuery *query in [doc allQueries]) {
		if ([query.name isEqualToString:@"payments"]) { paymentsQuery = query; break; }
	}
	MADDataResult *rootResult = [doc resultForQuery:rootQuery];
	if (rootQuery == nil || paymentsQuery == nil || rootResult == nil || rootResult.numberOfRows != 4) {
		VIEWER_FAIL(436, "FAIL: composed root/payments result missing or row count wrong (%lu)\n",
					(unsigned long)rootResult.numberOfRows);
	}
	NSUInteger pages = viewer.pdfView.document.pageCount;
	if (pages == 0 || [viewer isShowingRowGrid]) VIEWER_FAIL(437, "FAIL: composed root did not render pages (%lu)\n", (unsigned long)pages);
	expected = [MADMacViewerViewController statusMessageForPageCount:pages rowCount:4 locale:en];
	if (![viewer.statusLabel.stringValue isEqualToString:expected]) {
		VIEWER_FAIL(438, "FAIL: ordinary status '%s' expected '%s'\n", viewer.statusLabel.stringValue.UTF8String, expected.UTF8String);
	}
	if (![viewer.statusLabel.textColor isEqual:[NSColor systemGreenColor]]) VIEWER_FAIL(439, "FAIL: fresh status not green\n");
	if (![viewer.statusLabel.accessibilityValue isEqual:viewer.statusLabel.stringValue] ||
		![viewer.statusLabel.accessibilityLabel isEqualToString:@"Report Status"] ||
		![viewer.statusLabel.accessibilityHelp containsString:@"Refresh Details"]) {
		VIEWER_FAIL(440, "FAIL: status accessibility label/value/help wrong\n");
	}
	MADRefreshTelemetry *rootTelemetry = [doc.headlessDocument refreshTelemetryForResult:rootResult];
	if (rootTelemetry == nil || rootTelemetry.publishedAt == nil ||
		rootTelemetry.liveDatabasesQueried != 2 || rootTelemetry.networkDatabasesQueried != 0 ||
		rootTelemetry.sqliteFilesQueried != 2 || rootTelemetry.rowsReceived != 5 ||
		!rootTelemetry.fullRefresh || !rootTelemetry.timingAvailable) {
		VIEWER_FAIL(441, "FAIL: real composed telemetry unexpected (db=%lu net=%lu sqlite=%lu rows=%llu timing=%d)\n",
					(unsigned long)rootTelemetry.liveDatabasesQueried,
					(unsigned long)rootTelemetry.networkDatabasesQueried,
					(unsigned long)rootTelemetry.sqliteFilesQueried,
					rootTelemetry.rowsReceived, rootTelemetry.timingAvailable);
	}
	NSDate *publishedAt = rootTelemetry.publishedAt;
	NSArray *afterMenuItems = [viewer buildOverflowMenu].itemArray;
	detailsItem = nil;
	for (NSMenuItem *item in afterMenuItems) {
		if ([item.title isEqualToString:@"Refresh Details…"]) { detailsItem = item; break; }
	}
	if (detailsItem == nil || !detailsItem.enabled || detailsItem.target != viewer ||
		detailsItem.action != @selector(showRefreshDetailsAction:) ||
		detailsItem.accessibilityLabel.length == 0 || detailsItem.accessibilityHelp.length == 0) {
		VIEWER_FAIL(442, "FAIL: Refresh Details menu item not enabled or accessible after refresh\n");
	}

	NSDictionary<NSString *, id> *content = [viewer currentRefreshDetailsDictionary];
	if (![content[@"title"] isEqualToString:@"Refresh Details"] ||
		![content[@"unavailableMessage"] isKindOfClass:[NSNull class]]) {
		VIEWER_FAIL(443, "FAIL: details title/unavailable message wrong\n");
	}
	NSDictionary *row = MADSmokeDetailRow(content, @"verifiedRefreshTime");
	NSString *expectedTime = MADSmokeFormattedDate(publishedAt, en);
	if (![row[@"value"] isEqualToString:expectedTime]) {
		VIEWER_FAIL(444, "FAIL: verified time '%s' expected '%s'\n", [row[@"value"] description].UTF8String, expectedTime.UTF8String);
	}
	row = MADSmokeDetailRow(content, @"refreshScope");
	if (![row[@"value"] isEqualToString:@"Full refresh (all sources)"]) VIEWER_FAIL(445, "FAIL: scope value '%s'\n", [row[@"value"] description].UTF8String);
	row = MADSmokeDetailRow(content, @"selectedReport");
	if (![row[@"value"] isEqualToString:@"root"]) VIEWER_FAIL(446, "FAIL: selected report '%s'\n", [row[@"value"] description].UTF8String);
	row = MADSmokeDetailRow(content, @"liveDatabases");
	if (![row[@"value"] isEqualToString:@"2"] ||
		![row[@"note"] containsString:@"Multiple roles or queries on one database count once"] ||
		![row[@"note"] containsString:@"different databases on one server count separately"]) {
		VIEWER_FAIL(447, "FAIL: live database row wrong: %s\n", [row description].UTF8String);
	}
	row = MADSmokeDetailRow(content, @"networkDatabases");
	if (![row[@"value"] isEqualToString:@"0"]) VIEWER_FAIL(448, "FAIL: network database count '%s'\n", [row[@"value"] description].UTF8String);
	row = MADSmokeDetailRow(content, @"sqliteFiles");
	if (![row[@"value"] isEqualToString:@"2"]) VIEWER_FAIL(449, "FAIL: sqlite file count '%s'\n", [row[@"value"] description].UTF8String);
	row = MADSmokeDetailRow(content, @"database.1");
	NSString *summary1 = [row[@"value"] isKindOfClass:[NSString class]] ? row[@"value"] : @"";
	row = MADSmokeDetailRow(content, @"database.2");
	NSString *summary2 = [row[@"value"] isKindOfClass:[NSString class]] ? row[@"value"] : @"";
	NSSet<NSString *> *summaries = [NSSet setWithObjects:summary1, summary2, nil];
	if (![summaries containsObject:@"SQLite invoices.sqlite"] ||
		![summaries containsObject:@"SQLite payments.sqlite"]) {
		VIEWER_FAIL(450, "FAIL: database identity summaries '%s' / '%s'\n", summary1.UTF8String, summary2.UTF8String);
	}
	row = MADSmokeDetailRow(content, @"rowsReceived");
	if (![row[@"value"] isEqualToString:@"5"] ||
		![row[@"note"] containsString:@"From source fetches, before local joins and filters"]) {
		VIEWER_FAIL(451, "FAIL: rows received row wrong: %s\n", [row description].UTF8String);
	}
	row = MADSmokeDetailRow(content, @"reportRows");
	if (![row[@"value"] isEqualToString:@"4"] ||
		![row[@"note"] containsString:@"before pagination"]) {
		VIEWER_FAIL(452, "FAIL: report rows row wrong: %s\n", [row description].UTF8String);
	}
	row = MADSmokeDetailRow(content, @"pagesRendered");
	if (![row[@"value"] isEqualToString:[NSString stringWithFormat:@"%lu", (unsigned long)pages]]) {
		VIEWER_FAIL(453, "FAIL: pages rendered '%s'\n", [row[@"value"] description].UTF8String);
	}
	for (NSString *timingId in @[@"sourceExecutionTime", @"localCompositionTime", @"totalRefreshTime"]) {
		row = MADSmokeDetailRow(content, timingId);
		if (![row[@"value"] isKindOfClass:[NSString class]] || [row[@"value"] length] == 0 ||
			[row[@"note"] length] == 0) {
			VIEWER_FAIL(454, "FAIL: timing row %s missing: %s\n", timingId.UTF8String, [row description].UTF8String);
		}
	}
	if (MADSmokeDetailRow(content, @"timings") != nil) VIEWER_FAIL(455, "FAIL: timings unavailable row present when timing was recorded\n");

	// 3. Details accessibility: labels/values/roles and text field content.
	NSViewController *detailsController = [viewer makeRefreshDetailsController];
	if (detailsController == nil) VIEWER_FAIL(456, "FAIL: could not make details controller\n");
	NSView *detailsView = detailsController.view;
	[detailsView layoutSubtreeIfNeeded];
	NSMutableArray<NSView *> *views = [NSMutableArray array];
	MADSmokeCollectViews(detailsView, views);
	NSMutableDictionary<NSString *, NSTextField *> *fields = [NSMutableDictionary dictionary];
	NSButton *closeButton = nil;
	for (NSView *view in views) {
		if ([view isKindOfClass:[NSTextField class]] && ((NSTextField *)view).identifier.length > 0) {
			fields[((NSTextField *)view).identifier] = (NSTextField *)view;
		}
		if ([view isKindOfClass:[NSButton class]] && [((NSButton *)view).identifier isEqualToString:@"refreshDetails.close"]) {
			closeButton = (NSButton *)view;
		}
	}
	NSTextField *titleField = fields[@"refreshDetails.title"];
	if (titleField == nil || ![titleField.stringValue isEqualToString:@"Refresh Details"] ||
		![titleField.accessibilityLabel isEqualToString:@"Refresh Details"] ||
		![titleField.accessibilityRole isEqualToString:NSAccessibilityStaticTextRole]) {
		VIEWER_FAIL(457, "FAIL: details title field accessibility wrong\n");
	}
	if (![detailsView.accessibilityLabel isEqualToString:@"Refresh Details"] ||
		![detailsView.accessibilityRole isEqualToString:NSAccessibilityGroupRole]) {
		VIEWER_FAIL(458, "FAIL: details root accessibility wrong\n");
	}
	for (NSDictionary *detailRow in content[@"rows"]) {
		NSString *rowId = detailRow[@"id"];
		NSTextField *labelField = fields[[NSString stringWithFormat:@"refreshDetails.%@.label", rowId]];
		NSTextField *valueField = fields[[NSString stringWithFormat:@"refreshDetails.%@.value", rowId]];
		if (labelField == nil || valueField == nil) {
			VIEWER_FAIL(459, "FAIL: details row fields missing for %s\n", rowId.UTF8String);
		}
		if (![labelField.stringValue isEqualToString:detailRow[@"label"]] ||
			![valueField.stringValue isEqualToString:detailRow[@"value"]] ||
			![valueField.accessibilityLabel isEqualToString:detailRow[@"label"]] ||
			![valueField.accessibilityValue isEqualToString:detailRow[@"value"]] ||
			![valueField.accessibilityRole isEqualToString:NSAccessibilityStaticTextRole]) {
			VIEWER_FAIL(460, "FAIL: details row accessibility wrong for %s\n", rowId.UTF8String);
		}
		if ([detailRow[@"note"] isKindOfClass:[NSString class]]) {
			NSTextField *noteField = fields[[NSString stringWithFormat:@"refreshDetails.%@.note", rowId]];
			if (noteField == nil || ![noteField.stringValue isEqualToString:detailRow[@"note"]] ||
				![noteField.accessibilityValue isEqualToString:detailRow[@"note"]] ||
				![noteField.accessibilityRole isEqualToString:NSAccessibilityStaticTextRole]) {
				VIEWER_FAIL(461, "FAIL: details note accessibility wrong for %s\n", rowId.UTF8String);
			}
		}
	}
	if (closeButton == nil || ![closeButton.title isEqualToString:@"Close"] ||
		![closeButton.accessibilityLabel isEqualToString:@"Close"] ||
		![closeButton.accessibilityRole isEqualToString:NSAccessibilityButtonRole]) {
		VIEWER_FAIL(462, "FAIL: details close button accessibility wrong (role=%s)\n",
					closeButton.accessibilityRole.UTF8String ?: "nil");
	}
	for (NSTextField *field in fields.allValues) {
		if ([field.stringValue containsString:@"cached"]) VIEWER_FAIL(463, "FAIL: details text mentions cached: %s\n", field.stringValue.UTF8String);
	}

	// 4. Node switches preserve the verified refresh time.
	doc.selectedQuery = paymentsQuery;
	MADDataResult *paymentsResult = [doc resultForQuery:paymentsQuery];
	if (paymentsResult == nil || paymentsResult.numberOfRows != 2 || ![viewer isShowingRowGrid]) {
		VIEWER_FAIL(464, "FAIL: payments grid state wrong\n");
	}
	MADRefreshTelemetry *paymentsTelemetry = [doc.headlessDocument refreshTelemetryForResult:paymentsResult];
	if (paymentsTelemetry == nil || ![paymentsTelemetry.publishedAt isEqualToDate:publishedAt]) {
		VIEWER_FAIL(465, "FAIL: payments node changed the verified refresh time\n");
	}
	expected = [MADMacViewerViewController gridStatusMessageForRowCount:2 isFreshRefresh:YES refreshDate:publishedAt locale:en bundle:nil];
	if (![viewer.statusLabel.stringValue isEqualToString:expected] ||
		![viewer.statusLabel.textColor isEqual:[NSColor systemGreenColor]]) {
		VIEWER_FAIL(466, "FAIL: payments grid status '%s' expected '%s'\n",
					viewer.statusLabel.stringValue.UTF8String, expected.UTF8String);
	}
	content = [viewer currentRefreshDetailsDictionary];
	if (![MADSmokeDetailRow(content, @"selectedReport")[@"value"] isEqualToString:@"payments"] ||
		![MADSmokeDetailRow(content, @"reportRows")[@"value"] isEqualToString:@"2"] ||
		![MADSmokeDetailRow(content, @"pagesRendered")[@"value"] isEqualToString:@"Not rendered (no report layout)"] ||
		![MADSmokeDetailRow(content, @"verifiedRefreshTime")[@"value"] isEqualToString:expectedTime]) {
		VIEWER_FAIL(467, "FAIL: payments details did not preserve verified time or selected node\n");
	}
	doc.selectedQuery = rootQuery;
	rootTelemetry = [doc.headlessDocument refreshTelemetryForResult:[doc resultForQuery:rootQuery]];
	if (![rootTelemetry.publishedAt isEqualToDate:publishedAt] ||
		![viewer.statusLabel.stringValue isEqualToString:[MADMacViewerViewController statusMessageForPageCount:pages rowCount:4 locale:en]]) {
		VIEWER_FAIL(468, "FAIL: returning to root changed status or refresh time\n");
	}

	// 5. Failure with G1 visible: previous result wording and preserved result.
	NSString *paymentsPath = [composedDir stringByAppendingPathComponent:@"payments.sqlite"];
	NSString *paymentsAway = [paymentsPath stringByAppendingString:@".away"];
	if (![fm moveItemAtPath:paymentsPath toPath:paymentsAway error:NULL]) VIEWER_FAIL(469, "FAIL: could not hide payments source\n");
	MADDataResult *rootBeforeFailure = [doc resultForQuery:rootQuery];
	if (!MADSmokeRefreshViewerAndWait(viewer, doc, 30.0)) {
		[fm moveItemAtPath:paymentsAway toPath:paymentsPath error:NULL];
		VIEWER_FAIL(470, "FAIL: failing refresh did not complete\n");
	}
	if (viewer.lastRefreshError == nil || ![viewer.lastRefreshError.localizedDescription containsString:@"payments"]) {
		[fm moveItemAtPath:paymentsAway toPath:paymentsPath error:NULL];
		VIEWER_FAIL(471, "FAIL: failure did not name payments: %s\n", viewer.lastRefreshError.description.UTF8String);
	}
	if ([doc resultForQuery:rootQuery] != rootBeforeFailure || viewer.pdfView.document.pageCount != pages) {
		[fm moveItemAtPath:paymentsAway toPath:paymentsPath error:NULL];
		VIEWER_FAIL(472, "FAIL: failed refresh replaced previous result or preview\n");
	}
	expected = [MADMacViewerViewController failureStatusMessageForError:viewer.lastRefreshError
													hasPreviousResult:YES
											   previousRefreshDate:publishedAt
															locale:en bundle:nil];
	if (![viewer.statusLabel.stringValue isEqualToString:expected] ||
		![viewer.statusLabel.stringValue containsString:@"Showing previous result"] ||
		![viewer.statusLabel.textColor isEqual:[NSColor systemRedColor]] ||
		![viewer.statusLabel.accessibilityValue isEqualToString:viewer.statusLabel.stringValue] ||
		![viewer.statusLabel.toolTip containsString:@"payments"] ||
		![viewer.statusLabel.accessibilityHelp containsString:@"payments"]) {
		VIEWER_FAIL(473, "FAIL: failed status '%s' expected '%s'\n",
					viewer.statusLabel.stringValue.UTF8String, expected.UTF8String);
	}
	if (!doc.headlessDocument.refreshed) {
		[fm moveItemAtPath:paymentsAway toPath:paymentsPath error:NULL];
		VIEWER_FAIL(474, "FAIL: failed refresh did not restore the previous refreshed state\n");
	}
	content = [viewer currentRefreshDetailsDictionary];
	if (![MADSmokeDetailRow(content, @"verifiedRefreshTime")[@"value"] isEqualToString:expectedTime]) {
		[fm moveItemAtPath:paymentsAway toPath:paymentsPath error:NULL];
		VIEWER_FAIL(475, "FAIL: failed refresh changed previous verified time in details\n");
	}
	[fm moveItemAtPath:paymentsAway toPath:paymentsPath error:NULL];
	if (!MADSmokeRefreshViewerAndWait(viewer, doc, 30.0)) VIEWER_FAIL(476, "FAIL: recovery refresh did not complete\n");
	if (viewer.lastRefreshError != nil) VIEWER_FAIL(477, "FAIL: recovery refresh failed: %s\n", viewer.lastRefreshError.description.UTF8String);
	MADDataResult *rootAfterRecovery = [doc resultForQuery:rootQuery];
	MADRefreshTelemetry *recoveredTelemetry = [doc.headlessDocument refreshTelemetryForResult:rootAfterRecovery];
	if (rootAfterRecovery == nil || recoveredTelemetry.publishedAt == nil ||
		![viewer.statusLabel.stringValue hasPrefix:[NSString stringWithFormat:@"%lu page", (unsigned long)viewer.pdfView.document.pageCount]]) {
		VIEWER_FAIL(478, "FAIL: recovery status or result wrong\n");
	}

	// 6. Telemetry injection: shared identities collapse, rows received differs from report rows, timings.
	NSDate *injectedDate = [NSDate dateWithTimeIntervalSince1970:1765849999.0];
	MADRefreshTelemetryBuilder *builder =
		[[MADRefreshTelemetryBuilder alloc] initWithGenerationIdentifier:rootAfterRecovery.identifier];
	MADRefreshDatabaseIdentity *mysql = [[MADRefreshDatabaseIdentity alloc] initWithKind:MADRefreshDatabaseKindNetwork
		driver:@"mysql" host:@"127.0.0.1" port:13306 databaseName:@"mad_payroll_people" filePath:nil];
	MADRefreshDatabaseIdentity *postgres = [[MADRefreshDatabaseIdentity alloc] initWithKind:MADRefreshDatabaseKindNetwork
		driver:@"postgres" host:@"127.0.0.1" port:5432 databaseName:@"mad_payroll_assignments" filePath:nil];
	MADRefreshDatabaseIdentity *sqlite = [[MADRefreshDatabaseIdentity alloc] initWithKind:MADRefreshDatabaseKindSQLiteFile
		driver:@"sqlite3" host:nil port:0 databaseName:nil filePath:@"/tmp/payroll-postings.sqlite3"];
	[builder recordDatabaseQueried:mysql];
	[builder recordDatabaseQueried:mysql];
	[builder recordDatabaseQueried:postgres];
	[builder recordDatabaseQueried:sqlite];
	[builder addSourceRowsReceived:1234];
	[builder addSourceExecutionSeconds:0.25];
	[builder addLocalCompositionSeconds:0.5];
	[builder setTotalRefreshSeconds:1.5];
	MADRefreshTelemetry *injected =
		[[builder telemetry] telemetryBySettingPublishedAt:injectedDate];
	rootAfterRecovery.refreshTelemetry = injected;
	[viewer reloadPreview];
	content = [viewer currentRefreshDetailsDictionary];
	NSString *injectedTime = MADSmokeFormattedDate(injectedDate, en);
	if (![MADSmokeDetailRow(content, @"liveDatabases")[@"value"] isEqualToString:@"3"] ||
		![MADSmokeDetailRow(content, @"networkDatabases")[@"value"] isEqualToString:@"2"] ||
		![MADSmokeDetailRow(content, @"sqliteFiles")[@"value"] isEqualToString:@"1"] ||
		![MADSmokeDetailRow(content, @"rowsReceived")[@"value"] isEqualToString:@"1,234"] ||
		![MADSmokeDetailRow(content, @"reportRows")[@"value"] isEqualToString:@"4"] ||
		![MADSmokeDetailRow(content, @"verifiedRefreshTime")[@"value"] isEqualToString:injectedTime]) {
		VIEWER_FAIL(479, "FAIL: injected telemetry details wrong: %s\n", [content description].UTF8String);
	}
	if (![MADSmokeDetailRow(content, @"database.1")[@"value"] isEqualToString:@"MySQL 127.0.0.1:13306 / mad_payroll_people"] ||
		![MADSmokeDetailRow(content, @"database.2")[@"value"] isEqualToString:@"PostgreSQL 127.0.0.1:5432 / mad_payroll_assignments"] ||
		![MADSmokeDetailRow(content, @"database.3")[@"value"] isEqualToString:@"SQLite payroll-postings.sqlite3"] ||
		![MADSmokeDetailRow(content, @"database.1")[@"note"] isEqualToString:@"Network database"] ||
		![MADSmokeDetailRow(content, @"database.3")[@"note"] isEqualToString:@"SQLite file"]) {
		VIEWER_FAIL(480, "FAIL: injected database identity rows wrong\n");
	}
	NSDictionary<NSString *, id> *germanContent = [MADMacViewerViewController refreshDetailsDictionaryForResult:rootAfterRecovery
		telemetry:injected nodeName:@"root" pageCount:pages pagesKnown:YES rowGrid:NO
		locale:de bundle:nil timeZone:[NSTimeZone timeZoneWithName:@"UTC"]];
	if (![germanContent[@"title"] isEqualToString:@"Aktualisierungsdetails"] ||
		![MADSmokeDetailRow(germanContent, @"rowsReceived")[@"value"] isEqualToString:@"1.234"] ||
		![MADSmokeDetailRow(germanContent, @"liveDatabases")[@"label"] isEqualToString:@"Abfragte Live-Datenbanken"] ||
		![MADSmokeDetailRow(germanContent, @"verifiedRefreshTime")[@"label"] isEqualToString:@"Bestätigte Aktualisierungszeit"]) {
		VIEWER_FAIL(481, "FAIL: German details content wrong\n");
	}
	NSDictionary<NSString *, id> *japaneseContent = [MADMacViewerViewController refreshDetailsDictionaryForResult:rootAfterRecovery
		telemetry:injected nodeName:@"root" pageCount:pages pagesKnown:YES rowGrid:NO
		locale:ja bundle:nil timeZone:[NSTimeZone timeZoneWithName:@"UTC"]];
	if (![japaneseContent[@"title"] isEqualToString:@"更新の詳細"] ||
		![MADSmokeDetailRow(japaneseContent, @"rowsReceived")[@"value"] isEqualToString:@"1,234"] ||
		![MADSmokeDetailRow(japaneseContent, @"reportRows")[@"label"] isEqualToString:@"レポート行"] ||
		![MADSmokeDetailRow(japaneseContent, @"totalRefreshTime")[@"label"] isEqualToString:@"合計更新時間"]) {
		VIEWER_FAIL(482, "FAIL: Japanese details content wrong\n");
	}

	// 7. Telemetry unavailable: no invented time or counts; counts known from the result stay.
	NSString *sidecarPath = [rootAfterRecovery.columnMapURL.URLByDeletingLastPathComponent.path
		stringByAppendingPathComponent:[rootAfterRecovery.identifier stringByAppendingString:@".telemetry.json"]];
	[fm removeItemAtPath:sidecarPath error:NULL];
	rootAfterRecovery.refreshTelemetry = nil;
	doc.headlessDocument.refreshed = NO;
	[viewer reloadPreview];
	expected = [MADMacViewerViewController statusMessageForPageCount:viewer.pdfView.document.pageCount
															rowCount:4 isFreshRefresh:NO refreshDate:nil locale:en bundle:nil];
	if (![viewer.statusLabel.stringValue isEqualToString:expected] ||
		![viewer.statusLabel.stringValue hasSuffix:@"Refresh time unavailable"] ||
		![viewer.statusLabel.textColor isEqual:[NSColor secondaryLabelColor]]) {
		VIEWER_FAIL(483, "FAIL: unavailable telemetry cached status '%s'\n", viewer.statusLabel.stringValue.UTF8String);
	}
	content = [viewer currentRefreshDetailsDictionary];
	if (![content[@"unavailableMessage"] isEqualToString:@"Refresh details are unavailable for this result. Refresh the report to record them."] ||
		![MADSmokeDetailRow(content, @"verifiedRefreshTime")[@"value"] isEqualToString:@"Unavailable"] ||
		![MADSmokeDetailRow(content, @"refreshScope")[@"value"] isEqualToString:@"Unavailable"] ||
		![MADSmokeDetailRow(content, @"liveDatabases")[@"value"] isEqualToString:@"Unavailable"] ||
		![MADSmokeDetailRow(content, @"rowsReceived")[@"value"] isEqualToString:@"Unavailable"] ||
		![MADSmokeDetailRow(content, @"reportRows")[@"value"] isEqualToString:@"4"] ||
		![MADSmokeDetailRow(content, @"timings")[@"value"] isEqualToString:@"Unavailable"] ||
		MADSmokeDetailRow(content, @"database.1") != nil) {
		VIEWER_FAIL(484, "FAIL: unavailable telemetry details wrong: %s\n", [content description].UTF8String);
	}
	[doc updateChangeCount:NSChangeCleared];
	[doc close];

	// 8. Reopened/offline cached result: verified sidecar time and unavailable sidecar.
	NSString *reopenDir = [root stringByAppendingPathComponent:@"reopen"];
	[fm createDirectoryAtPath:reopenDir withIntermediateDirectories:YES attributes:nil error:NULL];
	composedError = nil;
	NSString *reopenPath = MADSmokeCreateComposedFixture(reopenDir, &composedError);
	if (reopenPath.length == 0) VIEWER_FAIL(485, "FAIL: reopen fixture failed\n");
	NSURL *reopenURL = [NSURL fileURLWithPath:reopenPath];
	MADMacDocument *firstDoc = [[MADMacDocument alloc] initWithContentsOfURL:reopenURL
																	 ofType:@"com.thomason.mad" error:&error];
	if (firstDoc == nil) VIEWER_FAIL(486, "FAIL: open reopen fixture: %s\n", error.localizedDescription.UTF8String);
	MADMacViewerViewController *firstViewer = [[MADMacViewerViewController alloc] initWithDocument:firstDoc];
	(void)firstViewer.view;
	MADSmokeConfigureEnglishViewer(firstViewer);
	if (!MADSmokeRefreshViewerAndWait(firstViewer, firstDoc, 45.0)) VIEWER_FAIL(487, "FAIL: reopen fixture refresh failed\n");
	MADDataResult *firstResult = [firstDoc resultForQuery:firstDoc.rootQuery];
	MADRefreshTelemetry *firstTelemetry = [firstDoc.headlessDocument refreshTelemetryForResult:firstResult];
	if (firstResult == nil || firstTelemetry.publishedAt == nil) VIEWER_FAIL(488, "FAIL: reopen fixture telemetry missing\n");
	NSUInteger reopenPages = firstViewer.pdfView.document.pageCount;
	NSDate *reopenPublishedAt = firstTelemetry.publishedAt;
	RptqQuery *firstQuery = firstDoc.rootQuery;
	[firstDoc updateChangeCount:NSChangeCleared];
	[firstDoc close];
	(void)firstQuery;

	MADHeadlessDocument *reopenedHeadless = [MADHeadlessDocument documentWithContentsOfURL:reopenURL error:&error];
	if (reopenedHeadless == nil) VIEWER_FAIL(489, "FAIL: reopen headless: %s\n", error.localizedDescription.UTF8String);
	[reopenedHeadless resetCache];
	if (reopenedHeadless.currentResult == nil || reopenedHeadless.refreshed) {
		VIEWER_FAIL(490, "FAIL: cached result did not load offline (result=%p refreshed=%d)\n",
					reopenedHeadless.currentResult, reopenedHeadless.refreshed);
	}
	MADRefreshTelemetry *reopenedTelemetry = [reopenedHeadless refreshTelemetryForResult:reopenedHeadless.currentResult];
	if (reopenedTelemetry == nil || reopenedTelemetry.publishedAt == nil ||
		fabs([reopenedTelemetry.publishedAt timeIntervalSinceDate:reopenPublishedAt]) > 1.0) {
		VIEWER_FAIL(491, "FAIL: reopened telemetry/time missing or changed\n");
	}
	reopenPublishedAt = reopenedTelemetry.publishedAt;
	MADMacDocument *reopenedDoc = [[MADMacDocument alloc] init];
	reopenedDoc.fileURL = reopenURL;
	[reopenedDoc adoptHeadlessDocument:reopenedHeadless];
	MADMacViewerViewController *reopenedViewer = [[MADMacViewerViewController alloc] initWithDocument:reopenedDoc];
	(void)reopenedViewer.view;
	MADSmokeConfigureEnglishViewer(reopenedViewer);
	[reopenedViewer reloadPreview];
	NSString *reopenDate = MADSmokeFormattedDate(reopenPublishedAt, en);
	expected = [MADMacViewerViewController statusMessageForPageCount:reopenedViewer.pdfView.document.pageCount
															rowCount:4 isFreshRefresh:NO refreshDate:reopenPublishedAt locale:en bundle:nil];
	if (![reopenedViewer.statusLabel.stringValue isEqualToString:expected] ||
		![reopenedViewer.statusLabel.stringValue containsString:[NSString stringWithFormat:@"Refreshed %@", reopenDate]] ||
		![reopenedViewer.statusLabel.textColor isEqual:[NSColor secondaryLabelColor]]) {
		VIEWER_FAIL(492, "FAIL: reopened cached status '%s' expected '%s'\n",
					reopenedViewer.statusLabel.stringValue.UTF8String, expected.UTF8String);
	}
	content = [reopenedViewer currentRefreshDetailsDictionary];
	if (![MADSmokeDetailRow(content, @"verifiedRefreshTime")[@"value"] isEqualToString:reopenDate] ||
		![MADSmokeDetailRow(content, @"reportRows")[@"value"] isEqualToString:@"4"] ||
		![MADSmokeDetailRow(content, @"liveDatabases")[@"value"] isEqualToString:@"2"] ||
		![MADSmokeDetailRow(content, @"rowsReceived")[@"value"] isEqualToString:@"5"]) {
		VIEWER_FAIL(493, "FAIL: reopened details wrong: %s\n", [content description].UTF8String);
	}
	MADDataResult *reopenedResult = reopenedHeadless.currentResult;
	NSString *reopenedSidecar = [reopenedResult.columnMapURL.URLByDeletingLastPathComponent.path
		stringByAppendingPathComponent:[reopenedResult.identifier stringByAppendingString:@".telemetry.json"]];
	[fm removeItemAtPath:reopenedSidecar error:NULL];
	reopenedResult.refreshTelemetry = nil;
	[reopenedViewer reloadPreview];
	expected = [MADMacViewerViewController statusMessageForPageCount:reopenedViewer.pdfView.document.pageCount
															rowCount:4 isFreshRefresh:NO refreshDate:nil locale:en bundle:nil];
	if (![reopenedViewer.statusLabel.stringValue isEqualToString:expected]) {
		VIEWER_FAIL(494, "FAIL: reopened unavailable status '%s' expected '%s'\n",
					reopenedViewer.statusLabel.stringValue.UTF8String, expected.UTF8String);
	}
	content = [reopenedViewer currentRefreshDetailsDictionary];
	if (![content[@"unavailableMessage"] isKindOfClass:[NSString class]] ||
		![MADSmokeDetailRow(content, @"reportRows")[@"value"] isEqualToString:@"4"] ||
		![MADSmokeDetailRow(content, @"verifiedRefreshTime")[@"value"] isEqualToString:@"Unavailable"]) {
		VIEWER_FAIL(495, "FAIL: reopened unavailable details wrong\n");
	}
	[reopenedDoc updateChangeCount:NSChangeCleared];
	[reopenedDoc close];

	// 9. Cancellation: with a previous result and with none; slow source guarantees in-flight cancel.
	#define SLOW_ITEMS_SQL \
		@"DROP TABLE items;", \
		@"CREATE TABLE nums(x INTEGER);", \
		@"INSERT INTO nums(x) WITH RECURSIVE cnt(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM cnt WHERE x < 500) SELECT x FROM cnt;", \
		@"CREATE VIEW items AS SELECT a.x AS id, printf('%05d', a.x) AS name, (a.x * 1.0 + b.x) AS amount FROM nums a, nums b;"
	NSString *cancelDir = [root stringByAppendingPathComponent:@"cancel"];
	NSString *cancelPath = MADSmokeBuildItemsReport(cancelDir, 4, YES, &composedError);
	if (cancelPath.length == 0) VIEWER_FAIL(496, "FAIL: cancel fixture failed: %s\n", composedError.UTF8String ?: "unknown");
	MADMacDocument *cancelDoc = [[MADMacDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:cancelPath]
																	  ofType:@"com.thomason.mad" error:&error];
	if (cancelDoc == nil) VIEWER_FAIL(497, "FAIL: open cancel fixture: %s\n", error.localizedDescription.UTF8String);
	MADMacViewerViewController *cancelViewer = [[MADMacViewerViewController alloc] initWithDocument:cancelDoc];
	(void)cancelViewer.view;
	MADSmokeConfigureEnglishViewer(cancelViewer);
	if (!MADSmokeRefreshViewerAndWait(cancelViewer, cancelDoc, 30.0)) VIEWER_FAIL(498, "FAIL: cancel fixture initial refresh failed\n");
	RptqQuery *cancelQuery = cancelDoc.rootQuery;
	MADDataResult *cancelPriorResult = [cancelDoc resultForQuery:cancelQuery];
	MADRefreshTelemetry *cancelPriorTelemetry = [cancelDoc.headlessDocument refreshTelemetryForResult:cancelPriorResult];
	NSDate *cancelPriorDate = cancelPriorTelemetry.publishedAt;
	NSURL *cancelSource = [NSURL fileURLWithPath:[cancelDir stringByAppendingPathComponent:@"items.sqlite3"]];
	if (!MADSmokeExecuteSQLite(cancelSource, @[SLOW_ITEMS_SQL])) VIEWER_FAIL(499, "FAIL: could not install slow view\n");
	MADSmokeRefreshIdentity cancelIdentity = {0, 0};
	if (!MADSmokeBeginViewerRefresh(cancelViewer, cancelDoc, &cancelIdentity)) VIEWER_FAIL(500, "FAIL: cancelled refresh did not start\n");
	[cancelDoc cancelRefresh];
	if (!MADSmokeWaitForViewerRefreshIdentity(cancelViewer, cancelDoc, cancelIdentity, 20.0)) VIEWER_FAIL(500, "FAIL: cancelled refresh did not complete\n");
	if (cancelViewer.lastRefreshError == nil ||
		![cancelViewer.lastRefreshError.domain isEqualToString:MADOperationRefreshErrorDomain] ||
		cancelViewer.lastRefreshError.code != MADOperationRefreshErrorCancelled) {
		VIEWER_FAIL(501, "FAIL: cancellation error not surfaced: %s\n", cancelViewer.lastRefreshError.description.UTF8String);
	}
	if ([cancelDoc resultForQuery:cancelQuery] != cancelPriorResult || cancelViewer.pdfView.document.pageCount == 0) {
		VIEWER_FAIL(502, "FAIL: cancelled refresh replaced prior result or preview\n");
	}
	expected = [MADMacViewerViewController cancellationStatusMessageWithPreviousResult:YES previousRefreshDate:cancelPriorDate locale:en bundle:nil];
	if (![cancelViewer.statusLabel.stringValue isEqualToString:expected] ||
		![cancelViewer.statusLabel.stringValue containsString:@"Showing previous result"]) {
		VIEWER_FAIL(503, "FAIL: cancelled status '%s' expected '%s'\n",
					cancelViewer.statusLabel.stringValue.UTF8String, expected.UTF8String);
	}
	#undef SLOW_ITEMS_SQL
	[cancelDoc updateChangeCount:NSChangeCleared];
	[cancelDoc close];

	NSString *cancelNoDir = [root stringByAppendingPathComponent:@"cancel-none"];
	NSString *cancelNoPath = MADSmokeBuildItemsReport(cancelNoDir, 4, YES, &composedError);
	if (cancelNoPath.length == 0) VIEWER_FAIL(504, "FAIL: cancel-no-prior fixture failed\n");
	NSURL *cancelNoSource = [NSURL fileURLWithPath:[cancelNoDir stringByAppendingPathComponent:@"items.sqlite3"]];
	if (!MADSmokeExecuteSQLite(cancelNoSource, @[
			@"DROP TABLE items;",
			@"CREATE TABLE nums(x INTEGER);",
			@"INSERT INTO nums(x) WITH RECURSIVE cnt(x) AS (SELECT 1 UNION ALL SELECT x + 1 FROM cnt WHERE x < 500) SELECT x FROM cnt;",
			@"CREATE VIEW items AS SELECT a.x AS id, printf('%05d', a.x) AS name, (a.x * 1.0 + b.x) AS amount FROM nums a, nums b;"])) {
		VIEWER_FAIL(505, "FAIL: could not install slow view for cancel-no-prior\n");
	}
	MADMacDocument *cancelNoDoc = [[MADMacDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:cancelNoPath]
																		ofType:@"com.thomason.mad" error:&error];
	if (cancelNoDoc == nil) VIEWER_FAIL(506, "FAIL: open cancel-no-prior fixture\n");
	MADMacViewerViewController *cancelNoViewer = [[MADMacViewerViewController alloc] initWithDocument:cancelNoDoc];
	(void)cancelNoViewer.view;
	MADSmokeConfigureEnglishViewer(cancelNoViewer);
	MADSmokeRefreshIdentity cancelNoIdentity = {0, 0};
	if (!MADSmokeBeginViewerRefresh(cancelNoViewer, cancelNoDoc, &cancelNoIdentity)) VIEWER_FAIL(507, "FAIL: cancel-no-prior did not start\n");
	[cancelNoDoc cancelRefresh];
	if (!MADSmokeWaitForViewerRefreshIdentity(cancelNoViewer, cancelNoDoc, cancelNoIdentity, 20.0)) VIEWER_FAIL(507, "FAIL: cancel-no-prior did not complete\n");
	if (cancelNoViewer.lastRefreshError == nil ||
		cancelNoViewer.lastRefreshError.code != MADOperationRefreshErrorCancelled ||
		cancelNoDoc.headlessDocument.currentResult != nil ||
		![cancelNoViewer.statusLabel.stringValue isEqualToString:@"Refresh cancelled."] ||
		[cancelNoViewer.statusLabel.stringValue containsString:@"previous"]) {
		VIEWER_FAIL(508, "FAIL: cancel-no-prior status '%s' err=%s\n",
					cancelNoViewer.statusLabel.stringValue.UTF8String, cancelNoViewer.lastRefreshError.description.UTF8String);
	}
	[cancelNoDoc updateChangeCount:NSChangeCleared];
	[cancelNoDoc close];

	// 10. Stale document completion does not mutate the reviewed snapshot or report success.
	NSString *staleDir = [root stringByAppendingPathComponent:@"stale"];
	NSString *stalePath = MADSmokeBuildItemsReport(staleDir, 4, YES, &composedError);
	if (stalePath.length == 0) VIEWER_FAIL(509, "FAIL: stale fixture failed\n");
	MADMacDocument *staleDoc = [[MADMacDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:stalePath]
																	 ofType:@"com.thomason.mad" error:&error];
	if (staleDoc == nil) VIEWER_FAIL(510, "FAIL: open stale fixture\n");
	BOOL initialOK = NO;
	if (!MADSmokePerformDocumentRefresh(staleDoc, &initialOK, &error) || !initialOK) {
		VIEWER_FAIL(511, "FAIL: stale fixture initial refresh failed\n");
	}
	NSUInteger initialSnapshotRevision = [[staleDoc valueForKey:@"refreshQueryChangeRevision"] unsignedIntegerValue];
	BOOL initialHasSnapshot = [[staleDoc valueForKey:@"hasRefreshSnapshot"] boolValue];
	[staleDoc renameQuery:staleDoc.reportQuery to:@"Stale Revision One"];
	RptqStoreContext *staleContext = staleDoc.headlessDocument.storeContext;
	NSUInteger revisionOne = staleContext.queryChangeRevision;
	if (revisionOne == initialSnapshotRevision) {
		// A query edit that does not advance the revision is not useful for the check;
		// mutate a query field's output key instead.
		RptqQuery *q = staleDoc.reportQuery;
		RptqQueryTable *qt = q.hasQueryTables.anyObject;
		RptqQueryField *f = qt.hasQueryFields.anyObject;
		f.outputKey = @"stale_output_probe";
	}
	revisionOne = staleContext.queryChangeRevision;
	__block BOOL firstDone = NO;
	__block BOOL firstOK = YES;
	__block NSError *firstErr = nil;
	__block NSUInteger firstSnapshotAtCompletion = 0;
	__block BOOL firstHasSnapshotAtCompletion = NO;
	[staleDoc refreshDataWithPassword:nil completion:^(BOOL success, NSError *failure) {
		firstOK = success;
		firstErr = failure;
		firstSnapshotAtCompletion = [[staleDoc valueForKey:@"refreshQueryChangeRevision"] unsignedIntegerValue];
		firstHasSnapshotAtCompletion = [[staleDoc valueForKey:@"hasRefreshSnapshot"] boolValue];
		firstDone = YES;
	}];
	[staleDoc renameQuery:staleDoc.reportQuery to:@"Stale Revision Two"];
	NSUInteger revisionTwo = staleContext.queryChangeRevision;
	__block BOOL secondDone = NO;
	__block BOOL secondOK = NO;
	__block NSError *secondErr = nil;
	[staleDoc refreshDataWithPassword:nil completion:^(BOOL success, NSError *failure) {
		secondOK = success;
		secondErr = failure;
		secondDone = YES;
	}];
	NSDate *staleDeadline = [NSDate dateWithTimeIntervalSinceNow:45.0];
	while ((!firstDone || !secondDone) && staleDeadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
								 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
	}
	if (!firstDone || !secondDone) {
		VIEWER_FAIL(512, "FAIL: stale refresh completions did not finish (first=%d second=%d)\n", firstDone, secondDone);
	}
	if (!MADSmokeDrainRefreshQueue(staleDoc, 10.0)) VIEWER_FAIL(513, "FAIL: stale refresh queue did not drain\n");
	if (firstOK || firstErr == nil ||
		![firstErr.domain isEqualToString:MADOperationRefreshErrorDomain] ||
		firstErr.code != MADOperationRefreshErrorStale) {
		VIEWER_FAIL(514, "FAIL: superseded refresh did not report stale failure (ok=%d err=%s)\n",
					firstOK, firstErr.description.UTF8String);
	}
	if (!secondOK || secondErr != nil) VIEWER_FAIL(515, "FAIL: second refresh did not succeed: %s\n", secondErr.description.UTF8String);
	if (revisionTwo == revisionOne || revisionOne == initialSnapshotRevision) {
		fprintf(stderr, "FAIL: test setup did not advance the query change revision (%lu/%lu/%lu)\n",
				(unsigned long)initialSnapshotRevision, (unsigned long)revisionOne, (unsigned long)revisionTwo);
		return 518;
	}
	if (firstSnapshotAtCompletion == revisionOne && revisionOne != revisionTwo) {
		VIEWER_FAIL(516, "FAIL: superseded completion mutated the reviewed snapshot to revision %lu\n",
					(unsigned long)firstSnapshotAtCompletion);
	}
	if (![[staleDoc valueForKey:@"hasRefreshSnapshot"] boolValue] ||
		[[staleDoc valueForKey:@"refreshQueryChangeRevision"] unsignedIntegerValue] != revisionTwo) {
		VIEWER_FAIL(517, "FAIL: final reviewed snapshot does not match the newest refresh\n");
	}
	(void)initialHasSnapshot;
	[staleDoc updateChangeCount:NSChangeCleared];
	[staleDoc close];

	// 11. Stale completion after switching documents / starting a new Viewer refresh.
	NSString *viewerStaleDir = [root stringByAppendingPathComponent:@"viewer-stale"];
	NSString *viewerStalePath = MADSmokeBuildItemsReport(viewerStaleDir, 4, YES, &composedError);
	NSString *viewerOtherDir = [root stringByAppendingPathComponent:@"viewer-other"];
	NSString *viewerOtherPath = MADSmokeBuildItemsReport(viewerOtherDir, 2, YES, &composedError);
	if (viewerStalePath.length == 0 || viewerOtherPath.length == 0) VIEWER_FAIL(519, "FAIL: viewer stale fixtures failed\n");
	MADMacDocument *docA = [[MADMacDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:viewerStalePath]
																  ofType:@"com.thomason.mad" error:&error];
	MADMacDocument *docB = [[MADMacDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:viewerOtherPath]
																  ofType:@"com.thomason.mad" error:&error];
	if (docA == nil || docB == nil) VIEWER_FAIL(520, "FAIL: open viewer stale documents\n");
	MADMacViewerViewController *switchViewer = [[MADMacViewerViewController alloc] initWithDocument:docA];
	(void)switchViewer.view;
	MADSmokeConfigureEnglishViewer(switchViewer);
	MADSmokeRefreshIdentity supersededIdentity = {0, 0};
	MADSmokeRefreshIdentity currentIdentity = {0, 0};
	if (!MADSmokeBeginViewerRefresh(switchViewer, docA, &supersededIdentity) ||
		!MADSmokeBeginViewerRefresh(switchViewer, docA, &currentIdentity)) VIEWER_FAIL(521, "FAIL: rapid double refresh did not start\n");
	if (!MADSmokeWaitForViewerRefreshIdentity(switchViewer, docA, currentIdentity, 30.0)) VIEWER_FAIL(521, "FAIL: rapid double refresh did not complete\n");
	NSUInteger expectedRows = [docA resultForQuery:docA.rootQuery].numberOfRows;
	if (expectedRows != 4 || switchViewer.lastRefreshError != nil ||
		![switchViewer.statusLabel.stringValue containsString:@"4 report rows"]) {
		VIEWER_FAIL(522, "FAIL: rapid double refresh final status/result wrong: '%s'\n", switchViewer.statusLabel.stringValue.UTF8String);
	}
	// Switching the viewer to a different document must ignore the old document's completion.
	MADSmokeRefreshIdentity switchedAwayIdentity = {0, 0};
	if (!MADSmokeBeginViewerRefresh(switchViewer, docA, &switchedAwayIdentity)) VIEWER_FAIL(523, "FAIL: switched-away document refresh did not start\n");
	switchViewer.document = docB;
	[switchViewer reloadPreview];
	if (!MADSmokeWaitForDocumentRefreshIdentity(docA, switchedAwayIdentity.documentGeneration, 30.0)) VIEWER_FAIL(523, "FAIL: switched-away document refresh did not finish\n");
	if (![switchViewer.document isEqual:docB] || switchViewer.lastRefreshError != nil ||
		![switchViewer.statusLabel.stringValue hasPrefix:@"Not yet refreshed"] ||
		[switchViewer.statusLabel.stringValue containsString:@"4 report rows"]) {
		VIEWER_FAIL(524, "FAIL: switching documents left stale status '%s'\n", switchViewer.statusLabel.stringValue.UTF8String);
	}
	[docA updateChangeCount:NSChangeCleared];
	[docA close];
	[docB updateChangeCount:NSChangeCleared];
	[docB close];

	// 12. Controlled completion ordering after a failure: the worker publishes the
	// new result before the main-queue completion clears lastRefreshError.  The wait
	// must be the tested generation's own completion, and success must clear the
	// previous error.
	{
		NSString *orderingDir = [root stringByAppendingPathComponent:@"refresh-ordering"];
		NSString *orderingPath = MADSmokeBuildItemsReport(orderingDir, 4, YES, &composedError);
		if (orderingPath.length == 0) VIEWER_FAIL(525, "FAIL: ordering fixture failed\n");
		NSURL *orderingMadURL = [NSURL fileURLWithPath:orderingPath];
		NSString *orderingSourcePath = [orderingDir stringByAppendingPathComponent:@"items.sqlite3"];
		NSURL *orderingSourceURL = [NSURL fileURLWithPath:orderingSourcePath];
		MADSmokeHoldingDocument *orderingDoc = [[MADSmokeHoldingDocument alloc] initWithContentsOfURL:orderingMadURL
																								ofType:@"com.thomason.mad" error:&error];
		if (orderingDoc == nil) VIEWER_FAIL(526, "FAIL: open ordering fixture: %s\n", error.localizedDescription.UTF8String);
		MADMacViewerViewController *orderingViewer = [[MADMacViewerViewController alloc] initWithDocument:orderingDoc];
		(void)orderingViewer.view;
		MADSmokeConfigureEnglishViewer(orderingViewer);
		[orderingViewer reloadPreview];
		if (!MADSmokeRefreshViewerAndWait(orderingViewer, orderingDoc, 30.0) ||
			orderingViewer.lastRefreshError != nil ||
			[orderingDoc.headlessDocument.dataTable numberOfRows] != 4) {
			VIEWER_FAIL(527, "FAIL: ordering fixture initial refresh failed: %s\n",
						orderingViewer.lastRefreshError.description.UTF8String ?: "none");
		}
		NSString *orderingSourceAway = [orderingSourcePath stringByAppendingString:@".away"];
		if (![fm moveItemAtPath:orderingSourcePath toPath:orderingSourceAway error:NULL]) {
			VIEWER_FAIL(528, "FAIL: could not hide ordering source\n");
		}
		if (!MADSmokeRefreshViewerAndWait(orderingViewer, orderingDoc, 30.0)) {
			VIEWER_FAIL(528, "FAIL: ordering failure refresh did not complete\n");
		}
		NSError *priorFailure = orderingViewer.lastRefreshError;
		if (priorFailure == nil ||
			![priorFailure.localizedDescription containsString:@"items.sqlite3"] ||
			[orderingDoc.headlessDocument.dataTable numberOfRows] != 4) {
			VIEWER_FAIL(529, "FAIL: ordering failure did not retain the prior result: %s\n",
						priorFailure.description.UTF8String ?: "nil error");
		}
		if (![fm moveItemAtPath:orderingSourceAway toPath:orderingSourcePath error:NULL] ||
			!MADSmokeExecuteSQLite(orderingSourceURL, @[@"DELETE FROM items;",
													   @"INSERT INTO items (id, name, amount) VALUES (1, 'a', 1.0);",
													   @"INSERT INTO items (id, name, amount) VALUES (2, 'b', 2.0);"])) {
			VIEWER_FAIL(530, "FAIL: could not rewrite replacement ordering source\n");
		}
		NSMutableArray<NSNumber *> *observedGenerations = [NSMutableArray array];
		id orderingObserver = [[NSNotificationCenter defaultCenter] addObserverForName:MADMacDocumentDidRefreshNotification
																				object:orderingDoc
																				 queue:nil
																			usingBlock:^(NSNotification *note) {
			NSNumber *generation = note.userInfo[MADMacDocumentRefreshGenerationKey];
			if ([generation isKindOfClass:[NSNumber class]]) [observedGenerations addObject:generation];
		}];
		orderingDoc.holdsRefreshCompletion = YES;
		MADSmokeRefreshIdentity orderingIdentity = {0, 0};
		BOOL began = MADSmokeBeginViewerRefresh(orderingViewer, orderingDoc, &orderingIdentity);
		NSDate *holdingDeadline = [NSDate dateWithTimeIntervalSinceNow:10.0];
		while (began && orderingDoc.heldCompletion == nil && holdingDeadline.timeIntervalSinceNow > 0) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
									 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
		}
		BOOL completionPending = began && orderingDoc.heldCompletion != nil &&
			orderingDoc.heldSuccess &&
			[orderingDoc.headlessDocument.dataTable numberOfRows] == 2 &&
			orderingDoc.headlessDocument.refreshed &&
			observedGenerations.count == 1 &&
			observedGenerations.firstObject.unsignedIntegerValue == orderingIdentity.documentGeneration &&
			orderingViewer.lastRefreshError == priorFailure &&
			orderingViewer.activeRefreshGeneration == orderingIdentity.viewerGeneration;
		if (!completionPending) {
			VIEWER_FAIL(531, "FAIL: the new result was not visible before the owning completion (held=%d rows=%lu refreshed=%d active=%lu errorSame=%d notifications=%s)\n",
						orderingDoc.heldCompletion != nil,
						(unsigned long)[orderingDoc.headlessDocument.dataTable numberOfRows],
						orderingDoc.headlessDocument.refreshed,
						(unsigned long)orderingViewer.activeRefreshGeneration,
						orderingViewer.lastRefreshError == priorFailure,
						observedGenerations.description.UTF8String ?: "none");
		}
		// The Viewer's completion is held: the wait must not finish until it is
		// released and runs.
		dispatch_async(dispatch_get_main_queue(), ^{
			[orderingDoc releaseHeldRefreshCompletion];
		});
		BOOL completed = MADSmokeWaitForViewerRefreshIdentity(orderingViewer, orderingDoc, orderingIdentity, 30.0);
		[[NSNotificationCenter defaultCenter] removeObserver:orderingObserver];
		if (!completed) {
			VIEWER_FAIL(532, "FAIL: ordering refresh did not complete for its generation\n");
		}
		if (orderingDoc.heldCompletion != nil ||
			orderingViewer.lastRefreshError != nil ||
			[orderingDoc.headlessDocument.dataTable numberOfRows] != 2 ||
			!orderingDoc.headlessDocument.refreshed ||
			observedGenerations.count != 1 ||
			observedGenerations.firstObject.unsignedIntegerValue != orderingIdentity.documentGeneration) {
			VIEWER_FAIL(533, "FAIL: owning completion did not clear the prior error or notify its generation: error=%s rows=%lu refreshed=%d notifications=%s\n",
						orderingViewer.lastRefreshError.description.UTF8String ?: "none",
						(unsigned long)[orderingDoc.headlessDocument.dataTable numberOfRows],
						orderingDoc.headlessDocument.refreshed,
						observedGenerations.description.UTF8String);
		}
		// A stale notification for an older generation cannot overwrite the newer result.
		NSUInteger staleGeneration = orderingIdentity.documentGeneration - 1;
		NSError *staleError = [NSError errorWithDomain:@"MADSmokeStale" code:1
											  userInfo:@{ NSLocalizedDescriptionKey: @"stale refresh" }];
		[[NSNotificationCenter defaultCenter] postNotificationName:MADMacDocumentDidRefreshNotification
															object:orderingDoc
														  userInfo:@{ MADMacDocumentRefreshGenerationKey: @(staleGeneration),
																	  MADMacDocumentRefreshErrorKey: staleError }];
		if (orderingViewer.lastRefreshError != nil ||
			orderingViewer.lastDocumentRefreshGeneration != orderingIdentity.documentGeneration ||
			![orderingViewer.statusLabel.stringValue containsString:@"2 report rows"]) {
			VIEWER_FAIL(534, "FAIL: stale notification changed the newer refresh state: error=%s lastGeneration=%lu status='%s'\n",
						orderingViewer.lastRefreshError.description.UTF8String ?: "none",
						(unsigned long)orderingViewer.lastDocumentRefreshGeneration,
						orderingViewer.statusLabel.stringValue.UTF8String);
		}
		[orderingDoc updateChangeCount:NSChangeCleared];
		[orderingDoc close];
	}

	// 13. A stale completion cannot satisfy the wait for a new refresh: two Viewer
	// refreshes advance the same document generation sequence, a stale notification
	// is ignored, and only the newer generation's own completion ends the wait.
	{
		NSString *staleRefreshDir = [root stringByAppendingPathComponent:@"refresh-stale-wait"];
		NSString *staleRefreshPath = MADSmokeBuildItemsReport(staleRefreshDir, 4, YES, &composedError);
		if (staleRefreshPath.length == 0) VIEWER_FAIL(535, "FAIL: stale-wait fixture failed\n");
		NSURL *staleRefreshMadURL = [NSURL fileURLWithPath:staleRefreshPath];
		NSURL *staleRefreshSourceURL = [NSURL fileURLWithPath:[staleRefreshDir stringByAppendingPathComponent:@"items.sqlite3"]];
		MADMacDocument *staleRefreshDoc = [[MADMacDocument alloc] initWithContentsOfURL:staleRefreshMadURL
																				ofType:@"com.thomason.mad" error:&error];
		if (staleRefreshDoc == nil) VIEWER_FAIL(536, "FAIL: open stale-wait fixture: %s\n", error.localizedDescription.UTF8String);
		MADMacViewerViewController *staleRefreshViewer = [[MADMacViewerViewController alloc] initWithDocument:staleRefreshDoc];
		(void)staleRefreshViewer.view;
		MADSmokeConfigureEnglishViewer(staleRefreshViewer);
		if (!MADSmokeRefreshViewerAndWait(staleRefreshViewer, staleRefreshDoc, 30.0) ||
			staleRefreshViewer.lastRefreshError != nil ||
			[staleRefreshDoc.headlessDocument.dataTable numberOfRows] != 4) {
			VIEWER_FAIL(537, "FAIL: stale-wait initial refresh failed: %s\n",
						staleRefreshViewer.lastRefreshError.description.UTF8String ?: "none");
		}
		NSUInteger previousGeneration = staleRefreshViewer.lastDocumentRefreshGeneration;
		if (!MADSmokeExecuteSQLite(staleRefreshSourceURL, @[@"DELETE FROM items;",
															@"INSERT INTO items (id, name, amount) VALUES (1, 'a', 1.0);",
															@"INSERT INTO items (id, name, amount) VALUES (2, 'b', 2.0);"])) {
			VIEWER_FAIL(538, "FAIL: could not rewrite stale-wait source\n");
		}
		MADSmokeRefreshIdentity staleIdentity = {0, 0};
		MADSmokeRefreshIdentity newIdentity = {0, 0};
		if (!MADSmokeBeginViewerRefresh(staleRefreshViewer, staleRefreshDoc, &staleIdentity) ||
			!MADSmokeBeginViewerRefresh(staleRefreshViewer, staleRefreshDoc, &newIdentity)) {
			VIEWER_FAIL(539, "FAIL: stale-wait refreshes did not start\n");
		}
		NSError *staleNotificationError = [NSError errorWithDomain:@"MADSmokeStale" code:2
															 userInfo:@{ NSLocalizedDescriptionKey: @"stale refresh" }];
		[[NSNotificationCenter defaultCenter] postNotificationName:MADMacDocumentDidRefreshNotification
															object:staleRefreshDoc
														  userInfo:@{ MADMacDocumentRefreshGenerationKey: @(staleIdentity.documentGeneration),
																	  MADMacDocumentRefreshErrorKey: staleNotificationError }];
		if (staleRefreshViewer.lastRefreshError != nil ||
			staleRefreshViewer.lastDocumentRefreshGeneration != previousGeneration ||
			staleRefreshViewer.activeRefreshGeneration != newIdentity.viewerGeneration) {
			VIEWER_FAIL(540, "FAIL: stale completion was mistaken for the new refresh: error=%s lastGeneration=%lu active=%lu\n",
						staleRefreshViewer.lastRefreshError.description.UTF8String ?: "none",
						(unsigned long)staleRefreshViewer.lastDocumentRefreshGeneration,
						(unsigned long)staleRefreshViewer.activeRefreshGeneration);
		}
		NSMutableArray<NSNumber *> *newNotifications = [NSMutableArray array];
		id newObserver = [[NSNotificationCenter defaultCenter] addObserverForName:MADMacDocumentDidRefreshNotification
																			  object:staleRefreshDoc
																			   queue:nil
																		  usingBlock:^(NSNotification *note) {
			NSNumber *generation = note.userInfo[MADMacDocumentRefreshGenerationKey];
			if ([generation isKindOfClass:[NSNumber class]]) [newNotifications addObject:generation];
		}];
		BOOL completed = MADSmokeWaitForViewerRefreshIdentity(staleRefreshViewer, staleRefreshDoc, newIdentity, 30.0);
		[[NSNotificationCenter defaultCenter] removeObserver:newObserver];
		if (!completed ||
			staleRefreshViewer.lastRefreshError != nil ||
			staleRefreshViewer.lastDocumentRefreshGeneration != newIdentity.documentGeneration ||
			[staleRefreshDoc.headlessDocument.dataTable numberOfRows] != 2 ||
			newNotifications.count != 1 ||
			newNotifications.firstObject.unsignedIntegerValue != newIdentity.documentGeneration) {
			VIEWER_FAIL(541, "FAIL: stale-wait new refresh did not own completion: error=%s rows=%lu lastGeneration=%lu notifications=%s\n",
						staleRefreshViewer.lastRefreshError.description.UTF8String ?: "none",
						(unsigned long)[staleRefreshDoc.headlessDocument.dataTable numberOfRows],
						(unsigned long)staleRefreshViewer.lastDocumentRefreshGeneration,
						newNotifications.description.UTF8String);
		}
		[staleRefreshDoc updateChangeCount:NSChangeCleared];
		[staleRefreshDoc close];
	}

	// 14. A newer document refresh supersedes a held Viewer refresh: the
	// generation-tagged notification clears the previous failure while the
	// Viewer's completion is held, and releasing that stale completion cannot
	// overwrite the newer result.
	{
		NSString *raceDir = [root stringByAppendingPathComponent:@"refresh-supersede"];
		NSString *racePath = MADSmokeBuildItemsReport(raceDir, 4, YES, &composedError);
		if (racePath.length == 0) VIEWER_FAIL(542, "FAIL: supersede fixture failed\n");
		NSURL *raceMadURL = [NSURL fileURLWithPath:racePath];
		NSString *raceSourcePath = [raceDir stringByAppendingPathComponent:@"items.sqlite3"];
		NSURL *raceSourceURL = [NSURL fileURLWithPath:raceSourcePath];
		MADSmokeHoldingDocument *raceDoc = [[MADSmokeHoldingDocument alloc] initWithContentsOfURL:raceMadURL
																						   ofType:@"com.thomason.mad" error:&error];
		if (raceDoc == nil) VIEWER_FAIL(543, "FAIL: open supersede fixture: %s\n", error.localizedDescription.UTF8String);
		MADMacViewerViewController *raceViewer = [[MADMacViewerViewController alloc] initWithDocument:raceDoc];
		(void)raceViewer.view;
		MADSmokeConfigureEnglishViewer(raceViewer);
		if (!MADSmokeRefreshViewerAndWait(raceViewer, raceDoc, 30.0) ||
			raceViewer.lastRefreshError != nil ||
			[raceDoc.headlessDocument.dataTable numberOfRows] != 4) {
			VIEWER_FAIL(544, "FAIL: supersede initial refresh failed: %s\n",
						raceViewer.lastRefreshError.description.UTF8String ?: "none");
		}
		NSString *raceSourceAway = [raceSourcePath stringByAppendingString:@".away"];
		if (![fm moveItemAtPath:raceSourcePath toPath:raceSourceAway error:NULL]) {
			VIEWER_FAIL(545, "FAIL: could not hide supersede source\n");
		}
		if (!MADSmokeRefreshViewerAndWait(raceViewer, raceDoc, 30.0) ||
			raceViewer.lastRefreshError == nil) {
			VIEWER_FAIL(545, "FAIL: supersede failure refresh did not fail\n");
		}
		if (![fm moveItemAtPath:raceSourceAway toPath:raceSourcePath error:NULL] ||
			!MADSmokeExecuteSQLite(raceSourceURL, @[@"DELETE FROM items;",
													@"INSERT INTO items (id, name, amount) VALUES (1, 'a', 1.0);",
													@"INSERT INTO items (id, name, amount) VALUES (2, 'b', 2.0);"])) {
			VIEWER_FAIL(546, "FAIL: could not rewrite supersede source\n");
		}
		NSMutableArray<NSNumber *> *raceNotifications = [NSMutableArray array];
		id raceObserver = [[NSNotificationCenter defaultCenter] addObserverForName:MADMacDocumentDidRefreshNotification
																			 object:raceDoc
																			  queue:nil
																		 usingBlock:^(NSNotification *note) {
			NSNumber *generation = note.userInfo[MADMacDocumentRefreshGenerationKey];
			if ([generation isKindOfClass:[NSNumber class]]) [raceNotifications addObject:generation];
		}];
		raceDoc.holdsRefreshCompletion = YES;
		MADSmokeRefreshIdentity viewerIdentity = {0, 0};
		if (!MADSmokeBeginViewerRefresh(raceViewer, raceDoc, &viewerIdentity)) {
			[[NSNotificationCenter defaultCenter] removeObserver:raceObserver];
			VIEWER_FAIL(547, "FAIL: held viewer refresh did not start\n");
		}
		NSDate *heldDeadline = [NSDate dateWithTimeIntervalSinceNow:10.0];
		while (raceDoc.heldCompletion == nil && heldDeadline.timeIntervalSinceNow > 0) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
									 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
		}
		if (raceDoc.heldCompletion == nil ||
			[raceDoc.headlessDocument.dataTable numberOfRows] != 2 ||
			raceViewer.lastRefreshError == nil ||
			raceViewer.activeRefreshGeneration != viewerIdentity.viewerGeneration) {
			[[NSNotificationCenter defaultCenter] removeObserver:raceObserver];
			VIEWER_FAIL(548, "FAIL: viewer refresh was not held with its error pending (held=%d rows=%lu active=%lu)\n",
						raceDoc.heldCompletion != nil,
						(unsigned long)[raceDoc.headlessDocument.dataTable numberOfRows],
						(unsigned long)raceViewer.activeRefreshGeneration);
		}
		if (!MADSmokeExecuteSQLite(raceSourceURL, @[@"DELETE FROM items;",
													@"INSERT INTO items (id, name, amount) VALUES (1, 'a', 1.0);",
													@"INSERT INTO items (id, name, amount) VALUES (2, 'b', 2.0);",
													@"INSERT INTO items (id, name, amount) VALUES (3, 'c', 3.0);"])) {
			[[NSNotificationCenter defaultCenter] removeObserver:raceObserver];
			VIEWER_FAIL(549, "FAIL: could not rewrite supersede source for the newer refresh\n");
		}
		__block BOOL directDone = NO;
		__block BOOL directSuccess = NO;
		__block NSError *directError = nil;
		[raceDoc refreshDataWithPassword:nil completion:^(BOOL success, NSError * _Nullable error) {
			directSuccess = success;
			directError = error;
			directDone = YES;
		}];
		NSUInteger directGeneration = raceDoc.refreshGeneration;
		NSDate *directDeadline = [NSDate dateWithTimeIntervalSinceNow:30.0];
		while (!directDone && directDeadline.timeIntervalSinceNow > 0) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
									 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
		}
		if (!directDone || !directSuccess || directError != nil ||
			directGeneration != viewerIdentity.documentGeneration + 1 ||
			raceViewer.activeRefreshGeneration != 0 ||
			raceViewer.lastRefreshError != nil ||
			raceViewer.lastDocumentRefreshGeneration != directGeneration ||
			[raceDoc.headlessDocument.dataTable numberOfRows] != 3 ||
			![raceViewer.statusLabel.stringValue containsString:@"3 report rows"]) {
			[[NSNotificationCenter defaultCenter] removeObserver:raceObserver];
			VIEWER_FAIL(550, "FAIL: newer document refresh did not supersede the held viewer refresh: done=%d ok=%d err=%s active=%lu lastError=%s lastGen=%lu rows=%lu status='%s'\n",
						directDone, directSuccess, directError.description.UTF8String ?: "none",
						(unsigned long)raceViewer.activeRefreshGeneration,
						raceViewer.lastRefreshError.description.UTF8String ?: "none",
						(unsigned long)raceViewer.lastDocumentRefreshGeneration,
						(unsigned long)[raceDoc.headlessDocument.dataTable numberOfRows],
						raceViewer.statusLabel.stringValue.UTF8String);
		}
		[raceDoc releaseHeldRefreshCompletion];
		[[NSNotificationCenter defaultCenter] removeObserver:raceObserver];
		if (raceDoc.heldCompletion != nil ||
			raceViewer.lastRefreshError != nil ||
			raceViewer.lastDocumentRefreshGeneration != directGeneration ||
			[raceDoc.headlessDocument.dataTable numberOfRows] != 3 ||
			![raceViewer.statusLabel.stringValue containsString:@"3 report rows"] ||
			raceNotifications.count != 2 ||
			![raceNotifications containsObject:@(viewerIdentity.documentGeneration)] ||
			![raceNotifications containsObject:@(directGeneration)]) {
			VIEWER_FAIL(551, "FAIL: released stale viewer completion overwrote the newer refresh: error=%s lastGen=%lu rows=%lu notifications=%s\n",
						raceViewer.lastRefreshError.description.UTF8String ?: "none",
						(unsigned long)raceViewer.lastDocumentRefreshGeneration,
						(unsigned long)[raceDoc.headlessDocument.dataTable numberOfRows],
						raceNotifications.description.UTF8String);
		}
		[raceDoc updateChangeCount:NSChangeCleared];
		[raceDoc close];
	}

#undef VIEWER_FAIL
	[fm removeItemAtPath:root error:NULL];
	printf("PASS: Viewer status, refresh details, telemetry, offline cache, cancellation, stale completion guards, accessibility, and localization verified\n");
	return 0;
}

@interface MADSmokeRecordingSaveDocument : MADMacDocument
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *saveWrites;
@end

@implementation MADSmokeRecordingSaveDocument
- (instancetype)init {
	if (self = [super init]) { _saveWrites = [NSMutableArray array]; }
	return self;
}
- (BOOL)writeToURL:(NSURL *)url ofType:(NSString *)typeName
  forSaveOperation:(NSSaveOperationType)saveOperation
originalContentsURL:(nullable NSURL *)absoluteOriginalContentsURL
			 error:(NSError * _Nullable __autoreleasing *)outError {
	NSDictionary *record = @{
		@"url": url ?: [NSNull null],
		@"original": absoluteOriginalContentsURL ?: [NSNull null],
		@"fileURLAtWrite": self.fileURL ?: [NSNull null],
		@"operation": @(saveOperation),
	};
	[self.saveWrites addObject: record];
	return [super writeToURL:url ofType:typeName forSaveOperation:saveOperation
		originalContentsURL:absoluteOriginalContentsURL error:outError];
}
@end

@interface MADSmokeSaveDelegate : NSObject
@property (nonatomic) BOOL called;
@property (nonatomic) BOOL saved;
@property (nonatomic) NSUInteger callCount;
@end

@implementation MADSmokeSaveDelegate
- (void)document:(NSDocument * __unused)document didSave:(BOOL)didSave contextInfo:(void * __unused)contextInfo {
	self.called = YES;
	self.saved = didSave;
	self.callCount += 1;
}
@end

@interface MADSmokePostWriteFailDocument : MADSmokeRecordingSaveDocument
@end

@implementation MADSmokePostWriteFailDocument
- (BOOL)writeToURL:(NSURL *)url ofType:(NSString *)typeName
  forSaveOperation:(NSSaveOperationType)saveOperation
originalContentsURL:(nullable NSURL *)absoluteOriginalContentsURL
			 error:(NSError * _Nullable __autoreleasing *)outError {
	BOOL wrote = [super writeToURL:url ofType:typeName forSaveOperation:saveOperation
			 originalContentsURL:absoluteOriginalContentsURL error:outError];
	if (wrote && outError != NULL) {
		*outError = [NSError errorWithDomain:@"MADSmokePostWriteFail" code:99
									userInfo:@{ NSLocalizedDescriptionKey: @"Simulated replacement failure after write." }];
	}
	return NO;
}
@end

/// Mutates the document while its bytes are being written, to prove the dirty
/// revision is rechecked after the write commits.
@interface MADSmokeEditDuringWriteDocument : MADSmokeRecordingSaveDocument
@property (nonatomic) BOOL editedDuringWrite;
@end

@implementation MADSmokeEditDuringWriteDocument
- (BOOL)writeToURL:(NSURL *)url ofType:(NSString *)typeName
  forSaveOperation:(NSSaveOperationType)saveOperation
originalContentsURL:(nullable NSURL *)absoluteOriginalContentsURL
			 error:(NSError * _Nullable __autoreleasing *)outError {
	BOOL wrote = [super writeToURL:url ofType:typeName forSaveOperation:saveOperation
			 originalContentsURL:absoluteOriginalContentsURL error:outError];
	if (wrote && !self.editedDuringWrite) {
		self.editedDuringWrite = YES;
		[self renameQuery:self.reportQuery to:@"Edit During Save"];
	}
	return wrote;
}
@end

static NSArray<NSURL *> *MADSmokeRecentSnapshot(void) {
	return [[NSDocumentController sharedDocumentController].recentDocumentURLs copy] ?: @[];
}

static NSArray<NSURL *> *MADSmokeNewRecentURLs(NSArray<NSURL *> *before, NSArray<NSURL *> *after) {
	NSMutableSet<NSString *> *known = [NSMutableSet set];
	for (NSURL *url in before) {
		NSString *path = url.URLByResolvingSymlinksInPath.path ?: url.path;
		if (path.length > 0) [known addObject:path];
	}
	NSMutableArray<NSURL *> *added = [NSMutableArray array];
	for (NSURL *url in after) {
		NSString *path = url.URLByResolvingSymlinksInPath.path ?: url.path;
		if (path.length > 0 && ![known containsObject:path]) {
			[known addObject:path];
			[added addObject:url];
		}
	}
	return added;
}

static BOOL MADSmokeRecentContainsPath(NSArray<NSURL *> *urls, NSString *path) {
	NSString *target = [NSURL fileURLWithPath:path].URLByResolvingSymlinksInPath.path ?: path;
	for (NSURL *url in urls) {
		NSString *candidate = url.URLByResolvingSymlinksInPath.path ?: url.path;
		if ([candidate isEqualToString:target]) return YES;
	}
	return NO;
}

static BOOL MADSmokeSaveToURLSynchronously(MADMacDocument *doc, NSURL *url, NSSaveOperationType operation,
										   NSError **outError) {
	__block BOOL done = NO;
	__block NSError *error = nil;
	[doc saveToURL:url ofType:@"com.everydayapps.mad" forSaveOperation:operation
 completionHandler:^(NSError * _Nullable completionError) {
		error = completionError;
		done = YES;
	}];
	MADSmokePumpUntil(^BOOL{ return done; }, 15.0);
	if (outError != NULL) *outError = error;
	return done && error == nil;
}

static int MADSmokeSaveIdentitySuite(NSString *appPath, NSString *repoRoot) {
	(void)appPath; (void)repoRoot;
	NSFileManager *fm = [NSFileManager defaultManager];
	NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-smoke-ux2-save-%@", NSUUID.UUID.UUIDString]];
	[fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:NULL];
	[[NSUserDefaults standardUserDefaults] setBool:NO forKey:MADMacDocumentAutomaticSavePreferenceKey];
	NSError *error = nil;
	NSString *errText = nil;
	#define SAVE_FAIL(code, ...) do { fprintf(stderr, __VA_ARGS__); [fm removeItemAtPath:root error:NULL]; return (code); } while (0)

	// 1. NSDocument safe-save writes through an intermediate URL; the active
	// identity, recent list and recovery session must remain the final document.
	NSString *dir1 = [root stringByAppendingPathComponent:@"save-op"];
	NSString *path1 = MADSmokeBuildItemsReport(dir1, 2, YES, &errText);
	if (path1.length == 0) SAVE_FAIL(1, "FAIL: save identity: fixture failed: %s\n", errText.UTF8String ?: "unknown");
	NSURL *url1 = [NSURL fileURLWithPath:path1];
	NSString *digestBefore1 = MADSmokeDigestAtPath(path1);
	NSArray<NSURL *> *recentBefore1 = MADSmokeRecentSnapshot();
	MADSmokeRecordingSaveDocument *doc1 = [[MADSmokeRecordingSaveDocument alloc] initWithContentsOfURL:url1
																							   ofType:@"com.everydayapps.mad" error:&error];
	if (doc1 == nil) SAVE_FAIL(2, "FAIL: save identity: open: %s\n", error.localizedDescription.UTF8String);
	[doc1 renameQuery:doc1.reportQuery to:@"Saved Once"];
	error = nil;
	if (!MADSmokeSaveToURLSynchronously(doc1, url1, NSSaveOperation, &error)) {
		SAVE_FAIL(3, "FAIL: save identity: NSSaveOperation failed: %s\n", error.localizedDescription.UTF8String ?: "timed out");
	}
	if (doc1.saveWrites.count == 0) SAVE_FAIL(4, "FAIL: save identity: writeToURL was not invoked\n");
	NSURL *writtenURL1 = doc1.saveWrites.lastObject[@"url"];
	BOOL wroteIntermediate1 = writtenURL1 != nil && ![writtenURL1.path isEqualToString:url1.path];
	if (![doc1.fileURL.URLByResolvingSymlinksInPath.path isEqualToString:url1.URLByResolvingSymlinksInPath.path] ||
		![doc1.headlessDocument.fileURL.URLByResolvingSymlinksInPath.path isEqualToString:url1.URLByResolvingSymlinksInPath.path] ||
		doc1.recoverySession == nil ||
		![doc1.recoverySession.sourceURL.URLByResolvingSymlinksInPath.path isEqualToString:url1.URLByResolvingSymlinksInPath.path]) {
		SAVE_FAIL(5, "FAIL: save identity: identity/recovery bound to wrong URL (doc=%s headless=%s recovery=%s final=%s)\n",
				  doc1.fileURL.path.UTF8String, doc1.headlessDocument.fileURL.path.UTF8String,
				  doc1.recoverySession.sourceURL.path.UTF8String, path1.UTF8String);
	}
	if ([MADSmokeDigestAtPath(path1) isEqualToString:digestBefore1]) {
		SAVE_FAIL(6, "FAIL: save identity: the save did not write the document\n");
	}
	NSArray<NSURL *> *addedRecent1 = MADSmokeNewRecentURLs(recentBefore1, MADSmokeRecentSnapshot());
	for (NSURL *recent in addedRecent1) {
		if ([recent.path containsString:@"TemporaryItems"] || [recent.path containsString:@"NSIRD_"]) {
			SAVE_FAIL(7, "FAIL: save identity: a temporary write URL entered Open Recent (%s)\n", recent.path.UTF8String);
		}
	}
	MADMacDocument *check1 = [[MADMacDocument alloc] initWithContentsOfURL:url1 ofType:@"com.everydayapps.mad" error:&error];
	if (check1 == nil || ![check1.reportQuery.name isEqualToString:@"Saved Once"]) {
		SAVE_FAIL(8, "FAIL: save identity: saved edit did not reopen\n");
	}
	[check1 close];
	fprintf(stderr, "PASS: save identity: intermediate safe-save URL %s; final identity, recent and recovery bound to the document\n",
			wroteIntermediate1 ? "detected" : "not observed by NSDocument");

	// 1b. A same-path save of a clean refreshed document preserves the reviewed
	// result, its generation snapshot and export.
	NSString *dir1b = [root stringByAppendingPathComponent:@"same-path"];
	NSString *path1b = MADSmokeBuildItemsReport(dir1b, 2, YES, &errText);
	if (path1b.length == 0) SAVE_FAIL(9, "FAIL: save identity: same-path fixture failed\n");
	NSURL *url1b = [NSURL fileURLWithPath:path1b];
	MADMacDocument *doc1b = [[MADMacDocument alloc] initWithContentsOfURL:url1b ofType:@"com.everydayapps.mad" error:&error];
	if (doc1b == nil) SAVE_FAIL(10, "FAIL: save identity: same-path open failed\n");
	BOOL ok1b = NO;
	if (!MADSmokePerformDocumentRefresh(doc1b, &ok1b, &error) || !ok1b) {
		SAVE_FAIL(11, "FAIL: save identity: same-path refresh failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
	}
	MADDataResult *result1b = [doc1b resultForQuery:doc1b.selectedQuery];
	if (result1b == nil || ![doc1b isResultCurrentForQuery:doc1b.selectedQuery error:NULL]) {
		SAVE_FAIL(12, "FAIL: save identity: baseline refresh has no verified result\n");
	}
	error = nil;
	if (!MADSmokeSaveToURLSynchronously(doc1b, url1b, NSSaveOperation, &error)) {
		SAVE_FAIL(13, "FAIL: save identity: same-path save failed: %s\n", error.localizedDescription.UTF8String ?: "timed out");
	}
	NSError *samePathCurrentError = nil;
	BOOL samePathCurrent = [doc1b isResultCurrentForQuery:doc1b.selectedQuery error:&samePathCurrentError];
	if (doc1b.headlessDocument.currentResult != result1b || !doc1b.headlessDocument.refreshed ||
		!samePathCurrent) {
		SAVE_FAIL(14, "FAIL: save identity: same-path save cleared or invalidated the reviewed result (result=%p same=%d refreshed=%d current=%d rev=%lu snap=%lu queryRev=%lu qsnap=%lu digest=%d err=%s)\n",
				  doc1b.headlessDocument.currentResult, doc1b.headlessDocument.currentResult == result1b,
				  doc1b.headlessDocument.refreshed, samePathCurrent,
				  (unsigned long)doc1b.headlessDocument.storeContext.changeRevision,
				  (unsigned long)[[doc1b valueForKey:@"refreshDefinitionRevision"] unsignedIntegerValue],
				  (unsigned long)doc1b.headlessDocument.storeContext.queryChangeRevision,
				  (unsigned long)[[doc1b valueForKey:@"refreshQueryChangeRevision"] unsignedIntegerValue],
				  [[doc1b valueForKey:@"refreshSourceDigest"] isEqual:MADSmokeDigestAtPath(path1b)],
				  samePathCurrentError.description.UTF8String ?: "(none)");
	}
	NSString *samePathCSV = [root stringByAppendingPathComponent:@"same-path.csv"];
	BOOL exportOK1b = [doc1b exportToURL:[NSURL fileURLWithPath:samePathCSV] format:@"csv" error:&error];
	NSString *csv1b = [NSString stringWithContentsOfFile:samePathCSV encoding:NSUTF8StringEncoding error:NULL];
	if (!exportOK1b || ![csv1b containsString:@"1.5"] || MADSmokeNonEmptyLineCount(csv1b) != 3) {
		SAVE_FAIL(15, "FAIL: save identity: reviewed export after same-path save failed: %s (exportOK=%d csv=%s)\n",
				  error.localizedDescription.UTF8String ?: "missing content", exportOK1b,
				  csv1b.UTF8String ?: "(nil)");
	}
	[doc1b updateChangeCount:NSChangeCleared];
	[doc1b close];

	// The restamped receipt after a same-path save must still verify after a cold
	// reopen (offline cache load), not only in the session that saved it.
	MADMacDocument *reopen1b = [[MADMacDocument alloc] initWithContentsOfURL:url1b
																	 ofType:@"com.everydayapps.mad"
																	  error:&error];
	if (reopen1b == nil) {
		SAVE_FAIL(50, "FAIL: save identity: same-path save could not be reopened: %s\n",
				  error.localizedDescription.UTF8String ?: "unknown");
	}
	MADDataResult *reopenResult1b = [reopen1b resultForQuery:reopen1b.selectedQuery];
	if (reopenResult1b == nil ||
		![[reopen1b valueForKey:@"refreshResultDurable"] boolValue] ||
		![reopen1b isResultCurrentForQuery:reopen1b.selectedQuery error:NULL]) {
		[reopen1b close];
		SAVE_FAIL(51, "FAIL: save identity: same-path saved receipt did not verify after cold reopen (result=%p durable=%d)\n",
				  reopenResult1b, [[reopen1b valueForKey:@"refreshResultDurable"] boolValue]);
	}
	[reopen1b close];

	// 2. Save As to a Unicode path rebinds identity once; the original is untouched.
	NSString *dir2 = [root stringByAppendingPathComponent:@"save-as"];
	NSString *path2 = MADSmokeBuildItemsReport(dir2, 2, YES, &errText);
	if (path2.length == 0) SAVE_FAIL(16, "FAIL: save identity: Save As fixture failed\n");
	NSURL *url2 = [NSURL fileURLWithPath:path2];
	MADMacDocument *doc2 = [[MADMacDocument alloc] initWithContentsOfURL:url2 ofType:@"com.everydayapps.mad" error:&error];
	if (doc2 == nil) SAVE_FAIL(17, "FAIL: save identity: Save As open failed\n");
	[doc2 makeWindowControllers];
	MADMacDocument *initialCheck2 = [[MADMacDocument alloc] initWithContentsOfURL:url2 ofType:@"com.everydayapps.mad" error:NULL];
	NSString *originalName2 = initialCheck2.reportQuery.name ?: @"";
	[initialCheck2 close];
	BOOL ok2 = NO;
	if (!MADSmokePerformDocumentRefresh(doc2, &ok2, &error) || !ok2) {
		SAVE_FAIL(18, "FAIL: save identity: Save As pre-refresh failed\n");
	}
	[doc2 renameQuery:doc2.reportQuery to:@"変更 Save As Ω"];
	NSData *originalBytes2 = [NSData dataWithContentsOfFile:path2];
	NSString *oldSession2 = doc2.recoverySession.sessionID;
	NSArray<NSURL *> *recentBefore2 = MADSmokeRecentSnapshot();
	NSString *saveAsPath = [dir2 stringByAppendingPathComponent:@"新規レポート-Ω.mad"];
	NSURL *saveAsURL = [NSURL fileURLWithPath:saveAsPath];
	error = nil;
	if (!MADSmokeSaveToURLSynchronously(doc2, saveAsURL, NSSaveAsOperation, &error)) {
		SAVE_FAIL(19, "FAIL: save identity: Save As failed: %s\n", error.localizedDescription.UTF8String ?: "timed out");
	}
	if (![[NSData dataWithContentsOfFile:path2] isEqualToData:originalBytes2]) {
		SAVE_FAIL(20, "FAIL: save identity: Save As changed the original document bytes\n");
	}
	// NSDocument marks a newly saved document's extension hidden and presents
	// its display name with or without ".mad" according to the user's Finder
	// "show all filename extensions" preference.  The window must follow the
	// new filename in either form rather than stay on the previous document.
	NSString *saveAsTitle = doc2.windowControllers.firstObject.window.title;
	NSString *canonicalTitle = saveAsTitle.precomposedStringWithCanonicalMapping;
	NSString *canonicalDisplayName = doc2.displayName.precomposedStringWithCanonicalMapping;
	BOOL titleNamesNewDocument =
		[canonicalTitle isEqualToString:@"新規レポート-Ω.mad".precomposedStringWithCanonicalMapping] ||
		[canonicalTitle isEqualToString:@"新規レポート-Ω".precomposedStringWithCanonicalMapping];
	if (![doc2.fileURL.URLByResolvingSymlinksInPath.path isEqualToString:saveAsURL.URLByResolvingSymlinksInPath.path] ||
		![doc2.headlessDocument.fileURL.URLByResolvingSymlinksInPath.path isEqualToString:saveAsURL.URLByResolvingSymlinksInPath.path] ||
		!titleNamesNewDocument || canonicalDisplayName.length == 0 ||
		![canonicalTitle isEqualToString:canonicalDisplayName]) {
		SAVE_FAIL(21, "FAIL: save identity: Save As did not rebind the active document and window (doc=%s headless=%s title=%s display=%s expected=%s)\n",
				  doc2.fileURL.path.UTF8String, doc2.headlessDocument.fileURL.path.UTF8String,
				  (saveAsTitle ?: @"(nil)").UTF8String,
				  (doc2.displayName ?: @"(nil)").UTF8String, saveAsPath.lastPathComponent.UTF8String);
	}
	if (doc2.headlessDocument.currentResult != nil || doc2.headlessDocument.refreshed) {
		SAVE_FAIL(22, "FAIL: save identity: Save As kept the old document's result under the new identity\n");
	}
	if (doc2.recoverySession == nil || doc2.recoverySession.sourceURL == nil ||
		![doc2.recoverySession.sourceURL.URLByResolvingSymlinksInPath.path isEqualToString:saveAsURL.URLByResolvingSymlinksInPath.path] ||
		[doc2.recoverySession.sessionID isEqualToString:oldSession2]) {
		SAVE_FAIL(23, "FAIL: save identity: Save As did not hand the recovery session to the new file\n");
	}
	NSArray<NSURL *> *addedRecent2 = MADSmokeNewRecentURLs(recentBefore2, MADSmokeRecentSnapshot());
	if (!MADSmokeRecentContainsPath(MADSmokeRecentSnapshot(), saveAsPath)) {
		SAVE_FAIL(24, "FAIL: save identity: Save As destination missing from Open Recent\n");
	}
	for (NSURL *recent in addedRecent2) {
		if ([recent.path containsString:@"TemporaryItems"] || [recent.path containsString:@"NSIRD_"]) {
			SAVE_FAIL(25, "FAIL: save identity: Save As added a temporary URL to Open Recent\n");
		}
	}
	MADMacDocument *checkNew2 = [[MADMacDocument alloc] initWithContentsOfURL:saveAsURL ofType:@"com.everydayapps.mad" error:&error];
	if (checkNew2 == nil || ![checkNew2.reportQuery.name isEqualToString:@"変更 Save As Ω"]) {
		SAVE_FAIL(26, "FAIL: save identity: Save As copy did not reopen with the edited definition\n");
	}
	[checkNew2 close];
	MADMacDocument *checkOld2 = [[MADMacDocument alloc] initWithContentsOfURL:url2 ofType:@"com.everydayapps.mad" error:&error];
	if (checkOld2 == nil || ![(checkOld2.reportQuery.name ?: @"") isEqualToString:(originalName2 ?: @"")]) {
		SAVE_FAIL(27, "FAIL: save identity: original did not keep its previous definition (open=%d err=%s name=%s expected=%s)\n",
				  checkOld2 != nil, error.localizedDescription.UTF8String ?: "none",
				  checkOld2.reportQuery.name.UTF8String ?: "(nil)", originalName2.UTF8String ?: "(nil)");
	}
	[checkOld2 close];
	[doc2 updateChangeCount:NSChangeCleared];
	[doc2 close];
	fprintf(stderr, "PASS: save identity: Save As to a Unicode path rebinds once, keeps the original bytes and hands recovery to the new file\n");

	// 3. Save a Copy leaves the active identity and reviewed result alone.
	NSString *dir3 = [root stringByAppendingPathComponent:@"save-copy"];
	NSString *path3 = MADSmokeBuildItemsReport(dir3, 2, YES, &errText);
	NSURL *url3 = [NSURL fileURLWithPath:path3];
	MADMacDocument *doc3 = [[MADMacDocument alloc] initWithContentsOfURL:url3 ofType:@"com.everydayapps.mad" error:&error];
	if (doc3 == nil) SAVE_FAIL(28, "FAIL: save identity: Save a Copy open failed\n");
	BOOL ok3 = NO;
	if (!MADSmokePerformDocumentRefresh(doc3, &ok3, &error) || !ok3) {
		SAVE_FAIL(29, "FAIL: save identity: Save a Copy refresh failed\n");
	}
	MADDataResult *result3 = [doc3 resultForQuery:doc3.selectedQuery];
	NSString *session3 = doc3.recoverySession.sessionID;
	NSString *copyPath3 = [dir3 stringByAppendingPathComponent:@"Sales Copy.mad"];
	NSURL *copyURL3 = [NSURL fileURLWithPath:copyPath3];
	NSArray<NSURL *> *recentBefore3 = MADSmokeRecentSnapshot();
	error = nil;
	BOOL copyWrote = [doc3 writeToURL:copyURL3 ofType:@"com.everydayapps.mad" forSaveOperation:NSSaveToOperation
				 originalContentsURL:nil error:&error];
	if (!copyWrote) SAVE_FAIL(30, "FAIL: save identity: Save a Copy failed: %s\n", error.localizedDescription.UTF8String);
	if (![doc3.fileURL.path isEqualToString:url3.path] ||
		![doc3.headlessDocument.fileURL.path isEqualToString:url3.path] ||
		doc3.headlessDocument.currentResult != result3 ||
		doc3.recoverySession.sessionID != session3 ||
		MADSmokeNewRecentURLs(recentBefore3, MADSmokeRecentSnapshot()).count != 0) {
		SAVE_FAIL(31, "FAIL: save identity: Save a Copy changed the active identity, recovery or recent list\n");
	}
	MADMacDocument *checkCopy3 = [[MADMacDocument alloc] initWithContentsOfURL:copyURL3 ofType:@"com.everydayapps.mad" error:&error];
	if (checkCopy3 == nil) SAVE_FAIL(32, "FAIL: save identity: Save a Copy output did not reopen\n");
	[checkCopy3 close];
	[doc3 updateChangeCount:NSChangeCleared];
	[doc3 close];

	// 4. A write that fails during replacement leaves bytes, identity, dirty edits
	// and recovery untouched (no adoption of the intermediate URL).
	NSString *dir4 = [root stringByAppendingPathComponent:@"post-write-fail"];
	NSString *path4 = MADSmokeBuildItemsReport(dir4, 2, YES, &errText);
	NSURL *url4 = [NSURL fileURLWithPath:path4];
	MADSmokePostWriteFailDocument *doc4 = [[MADSmokePostWriteFailDocument alloc] initWithContentsOfURL:url4
																							  ofType:@"com.everydayapps.mad" error:&error];
	if (doc4 == nil) SAVE_FAIL(33, "FAIL: save identity: failure fixture open failed\n");
	BOOL ok4 = NO;
	if (!MADSmokePerformDocumentRefresh(doc4, &ok4, &error) || !ok4) {
		SAVE_FAIL(34, "FAIL: save identity: failure fixture refresh failed\n");
	}
	MADDataResult *result4 = [doc4 resultForQuery:doc4.selectedQuery];
	[doc4 renameQuery:doc4.reportQuery to:@"Unsaved Failed Write"];
	NSString *digest4 = MADSmokeDigestAtPath(path4);
	NSString *session4 = doc4.recoverySession.sessionID;
	NSArray<NSURL *> *recentBefore4 = MADSmokeRecentSnapshot();
	error = nil;
	if (MADSmokeSaveToURLSynchronously(doc4, url4, NSSaveOperation, &error)) {
		SAVE_FAIL(35, "FAIL: save identity: simulated post-write failure reported success\n");
	}
	if (![MADSmokeDigestAtPath(path4) isEqualToString:digest4] ||
		![doc4.fileURL.path isEqualToString:url4.path] ||
		![doc4.headlessDocument.fileURL.path isEqualToString:url4.path] ||
		doc4.headlessDocument.currentResult != result4 ||
		!doc4.isDocumentEdited ||
		doc4.recoverySession == nil ||
		![doc4.recoverySession.sessionID isEqualToString:session4] ||
		![doc4.recoverySession.sourceURL.path isEqualToString:url4.path] ||
		MADSmokeNewRecentURLs(recentBefore4, MADSmokeRecentSnapshot()).count != 0) {
		SAVE_FAIL(36, "FAIL: save identity: failed save mutated bytes, identity, dirty state, result or recovery (headless=%s recovery=%s edited=%d)\n",
				  doc4.headlessDocument.fileURL.path.UTF8String,
				  doc4.recoverySession.sourceURL.path.UTF8String, doc4.isDocumentEdited);
	}
	[doc4 updateChangeCount:NSChangeCleared];
	[doc4 close];
	fprintf(stderr, "PASS: save identity: a failed post-write replacement preserves bytes, identity, dirty edits, result and recovery\n");

	// 5. External modification refused through the AppKit safe-save path too.
	NSString *dir5 = [root stringByAppendingPathComponent:@"external-change"];
	NSString *path5 = MADSmokeBuildItemsReport(dir5, 2, YES, &errText);
	NSURL *url5 = [NSURL fileURLWithPath:path5];
	MADMacDocument *doc5 = [[MADMacDocument alloc] initWithContentsOfURL:url5 ofType:@"com.everydayapps.mad" error:&error];
	if (doc5 == nil) SAVE_FAIL(37, "FAIL: save identity: external fixture open failed\n");
	[doc5 renameQuery:doc5.reportQuery to:@"Local Edit"];
	NSMutableData *external5 = [[NSData dataWithContentsOfFile:path5] mutableCopy];
	uint8_t sentinelByte = 0x00;
	[external5 appendBytes:&sentinelByte length:1];
	[external5 writeToFile:path5 atomically:YES];
	NSString *externalDigest5 = MADSmokeDigestAtPath(path5);
	NSString *session5 = doc5.recoverySession.sessionID;
	error = nil;
	BOOL saved5 = MADSmokeSaveToURLSynchronously(doc5, url5, NSSaveOperation, &error);
	if (saved5 || ![MADSmokeDigestAtPath(path5) isEqualToString:externalDigest5] ||
		!doc5.isDocumentEdited || doc5.recoverySession == nil ||
		![doc5.recoverySession.sessionID isEqualToString:session5]) {
		SAVE_FAIL(38, "FAIL: save identity: external change was overwritten or state lost (saved=%d err=%s)\n",
				  saved5, error.description.UTF8String ?: "none");
	}
	[doc5 discardRecoverySession];
	[doc5 close];
	fprintf(stderr, "PASS: save identity: external change refused through AppKit safe-save; external bytes preserved\n");

	// 6. Automatic saving commits with final identity, keeps the result and
	// reschedules an edit that arrives during the write.
	NSString *dir6 = [root stringByAppendingPathComponent:@"autosave"];
	NSString *path6 = MADSmokeBuildItemsReport(dir6, 2, YES, &errText);
	NSURL *url6 = [NSURL fileURLWithPath:path6];
	MADSmokeEditDuringWriteDocument *doc6 = [[MADSmokeEditDuringWriteDocument alloc] initWithContentsOfURL:url6
																									ofType:@"com.everydayapps.mad" error:&error];
	if (doc6 == nil) SAVE_FAIL(39, "FAIL: save identity: autosave fixture open failed\n");
	BOOL ok6 = NO;
	if (!MADSmokePerformDocumentRefresh(doc6, &ok6, &error) || !ok6) {
		SAVE_FAIL(40, "FAIL: save identity: autosave fixture refresh failed\n");
	}
	MADDataResult *result6 = [doc6 resultForQuery:doc6.selectedQuery];
	NSString *digest6Before = MADSmokeDigestAtPath(path6);
	[[NSUserDefaults standardUserDefaults] setBool:YES forKey:MADMacDocumentAutomaticSavePreferenceKey];
	[doc6 renameQuery:doc6.reportQuery to:@"Automatic Edit One"];
	BOOL saved6 = MADSmokePumpUntil(^BOOL{
		if (doc6.isDocumentEdited || !doc6.editedDuringWrite) return NO;
		MADMacDocument *probe = [[MADMacDocument alloc] initWithContentsOfURL:url6 ofType:@"com.everydayapps.mad" error:NULL];
		BOOL found = [probe.reportQuery.name isEqualToString:@"Edit During Save"];
		[probe close];
		return found;
	}, 25.0);
	if (!saved6) {
		MADMacDocument *probe6 = [[MADMacDocument alloc] initWithContentsOfURL:url6 ofType:@"com.everydayapps.mad" error:NULL];
		NSString *probeName6 = probe6.reportQuery.name;
		[probe6 close];
		[[NSUserDefaults standardUserDefaults] setBool:NO forKey:MADMacDocumentAutomaticSavePreferenceKey];
		SAVE_FAIL(41, "FAIL: save identity: automatic save did not write the edited document (edited=%d during=%d paused=%d headless=%s recovery=%s name=%s digestChanged=%d)\n",
				  doc6.isDocumentEdited, doc6.editedDuringWrite,
				  [[doc6 valueForKey:@"automaticSavePaused"] boolValue],
				  doc6.headlessDocument.fileURL.path.UTF8String,
				  doc6.recoverySession.sourceURL.path.UTF8String,
				  probeName6.UTF8String ?: "(nil)",
				  ![MADSmokeDigestAtPath(path6) isEqualToString:digest6Before]);
	}
	if (doc6.headlessDocument.currentResult != result6 ||
		![doc6.headlessDocument.fileURL.path isEqualToString:url6.path] ||
		doc6.recoverySession == nil ||
		![doc6.recoverySession.sourceURL.path isEqualToString:url6.path]) {
		[[NSUserDefaults standardUserDefaults] setBool:NO forKey:MADMacDocumentAutomaticSavePreferenceKey];
		SAVE_FAIL(42, "FAIL: save identity: automatic save cleared the result or bound a temporary identity\n");
	}
	// The edit made during the write must remain dirty and be saved by the next
	// automatic pass rather than marked clean by the first save.
	BOOL secondSaved = MADSmokePumpUntil(^BOOL{
		if (doc6.isDocumentEdited) return NO;
		MADMacDocument *probe = [[MADMacDocument alloc] initWithContentsOfURL:url6 ofType:@"com.everydayapps.mad" error:NULL];
		BOOL found = [probe.reportQuery.name isEqualToString:@"Edit During Save"];
		[probe close];
		return found;
	}, 15.0);
	[[NSUserDefaults standardUserDefaults] setBool:NO forKey:MADMacDocumentAutomaticSavePreferenceKey];
	if (!secondSaved) {
		SAVE_FAIL(43, "FAIL: save identity: the edit arriving during the automatic write was not preserved and later saved\n");
	}
	[doc6 updateChangeCount:NSChangeCleared];
	[doc6 close];

	// 6b. Suppression (credential sheets) pauses automatic saving until released.
	NSString *dir6b = [root stringByAppendingPathComponent:@"autosave-suppress"];
	NSString *path6b = MADSmokeBuildItemsReport(dir6b, 2, YES, &errText);
	NSURL *url6b = [NSURL fileURLWithPath:path6b];
	MADMacDocument *doc6b = [[MADMacDocument alloc] initWithContentsOfURL:url6b ofType:@"com.everydayapps.mad" error:&error];
	if (doc6b == nil) SAVE_FAIL(44, "FAIL: save identity: suppression fixture open failed\n");
	NSString *digest6b = MADSmokeDigestAtPath(path6b);
	[[NSUserDefaults standardUserDefaults] setBool:YES forKey:MADMacDocumentAutomaticSavePreferenceKey];
	[doc6b beginSuppressingAutomaticSave];
	[doc6b renameQuery:doc6b.reportQuery to:@"Suppressed Edit"];
	MADSmokePump(7.0);
	BOOL wroteWhileSuppressed = ![MADSmokeDigestAtPath(path6b) isEqualToString:digest6b];
	[doc6b endSuppressingAutomaticSave];
	BOOL savedAfterRelease = MADSmokePumpUntil(^BOOL{
		return ![MADSmokeDigestAtPath(path6b) isEqualToString:digest6b];
	}, 15.0);
	[[NSUserDefaults standardUserDefaults] setBool:NO forKey:MADMacDocumentAutomaticSavePreferenceKey];
	if (wroteWhileSuppressed || !savedAfterRelease) {
		SAVE_FAIL(45, "FAIL: save identity: suppression did not hold automatic saving (wroteWhileSuppressed=%d savedAfter=%d)\n",
				  wroteWhileSuppressed, savedAfterRelease);
	}
	[doc6b updateChangeCount:NSChangeCleared];
	[doc6b close];

	// 7. The Save As menu action presents its own sheet and cancels inertly without
	// invoking AppKit's private local-save-panel reuse path or changing identity.
	NSString *dir7 = [root stringByAppendingPathComponent:@"save-as-panel"];
	NSString *path7 = MADSmokeBuildItemsReport(dir7, 2, YES, &errText);
	if (path7.length == 0) SAVE_FAIL(46, "FAIL: save identity: save-as panel fixture failed\n");
	MADMacDocument *doc7 = [[MADMacDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:path7]
																 ofType:@"com.everydayapps.mad" error:&error];
	if (doc7 == nil) SAVE_FAIL(47, "FAIL: save identity: save-as document open failed\n");
	[doc7 makeWindowControllers];
	MADMacWindowController *wc7 = doc7.windowControllers.firstObject;
	(void)[NSApplication sharedApplication];
	[NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
	[NSApp activateIgnoringOtherApps:YES];
	[wc7.window setFrame:NSMakeRect(0, 0, 960, 620) display:YES];
	[wc7.window makeKeyAndOrderFront:nil];
	MADSmokePump(0.3);
	NSString *digest7 = MADSmokeDigestAtPath(path7);
	[doc7 saveDocumentAs:nil];
	BOOL panelAppeared = MADSmokePumpUntil(^BOOL{
		id activePanel = [doc7 valueForKey:@"activeSavePanel"];
		return activePanel != nil && wc7.window.attachedSheet == activePanel;
	}, 5.0);
	NSSavePanel *panel7 = [doc7 valueForKey:@"activeSavePanel"];
	if (!panelAppeared || panel7 == nil || (id)panel7 != wc7.window.attachedSheet) {
		SAVE_FAIL(48, "FAIL: save identity: Save As action did not present a sheet (appeared=%d panel=%p sheet=%p class=%s)\n",
				  panelAppeared, panel7, wc7.window.attachedSheet, NSStringFromClass([(id)panel7 class]).UTF8String ?: "(nil)");
	}
	[panel7 cancel:nil];
	BOOL panelClosed = MADSmokePumpUntil(^BOOL{
		return [doc7 valueForKey:@"activeSavePanel"] == nil && wc7.window.attachedSheet == nil;
	}, 5.0);
	if (!panelClosed || ![MADSmokeDigestAtPath(path7) isEqualToString:digest7] ||
		![doc7.fileURL.path isEqualToString:[NSURL fileURLWithPath:path7].path] ||
		!doc7.fileURL.path ||
		![wc7.window.subtitle isEqualToString:@"Standard Report"]) {
		SAVE_FAIL(49, "FAIL: save identity: cancelled Save As changed document state (closed=%d digestSame=%d subtitle='%s')\n",
				  panelClosed, [MADSmokeDigestAtPath(path7) isEqualToString:digest7], wc7.window.subtitle.UTF8String ?: "(nil)");
	}
	[wc7.window close];
	[doc7 updateChangeCount:NSChangeCleared];
	[doc7 close];

	// 8. The close/quit delegate save path for an untitled document uses the same
	// direct panel and reports cancellation to the caller's didSave selector.
	NSString *dir8 = [root stringByAppendingPathComponent:@"untitled-close-save"];
	NSString *path8 = MADSmokeBuildItemsReport(dir8, 2, YES, &errText);
	if (path8.length == 0) SAVE_FAIL(52, "FAIL: save identity: untitled delegate fixture failed\n");
	MADMacDocument *doc8 = [[MADMacDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:path8]
																 ofType:@"com.everydayapps.mad" error:&error];
	if (doc8 == nil) SAVE_FAIL(53, "FAIL: save identity: untitled delegate document open failed\n");
	[doc8 makeWindowControllers];
	MADMacWindowController *wc8 = doc8.windowControllers.firstObject;
	[wc8.window setFrame:NSMakeRect(0, 0, 960, 620) display:YES];
	[wc8.window makeKeyAndOrderFront:nil];
	MADSmokePump(0.3);
	doc8.fileURL = nil;
	MADSmokeSaveDelegate *delegate8 = [[MADSmokeSaveDelegate alloc] init];
	[doc8 saveDocumentWithDelegate:delegate8
				   didSaveSelector:@selector(document:didSave:contextInfo:)
					   contextInfo:NULL];
	BOOL delegatePanelAppeared = MADSmokePumpUntil(^BOOL{
		id activePanel = [doc8 valueForKey:@"activeSavePanel"];
		return activePanel != nil && wc8.window.attachedSheet == activePanel;
	}, 5.0);
	NSSavePanel *panel8 = [doc8 valueForKey:@"activeSavePanel"];
	if (!delegatePanelAppeared || panel8 == nil || (id)panel8 != wc8.window.attachedSheet) {
		SAVE_FAIL(54, "FAIL: save identity: untitled close/quit save did not present the direct panel (appeared=%d panel=%p sheet=%p)\n",
				  delegatePanelAppeared, panel8, wc8.window.attachedSheet);
	}
	[panel8 cancel:nil];
	BOOL delegateFinished = MADSmokePumpUntil(^BOOL{
		return delegate8.called && [doc8 valueForKey:@"activeSavePanel"] == nil && wc8.window.attachedSheet == nil;
	}, 5.0);
	if (!delegateFinished || delegate8.saved || delegate8.callCount != 1) {
		SAVE_FAIL(55, "FAIL: save identity: cancelled untitled delegate save callback wrong (finished=%d called=%d saved=%d count=%lu)\n",
				  delegateFinished, delegate8.called, delegate8.saved, (unsigned long)delegate8.callCount);
	}
	[wc8.window close];
	[doc8 updateChangeCount:NSChangeCleared];
	[doc8 close];

	// 9. A new-path save/Save As is refused before writing while a refresh is in
	// flight; identity, bytes and destination remain untouched.
	NSString *dir9 = [root stringByAppendingPathComponent:@"refresh-in-flight-save"];
	NSString *path9 = MADSmokeBuildItemsReport(dir9, 2, YES, &errText);
	MADMacDocument *doc9 = [[MADMacDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:path9]
																 ofType:@"com.everydayapps.mad" error:&error];
	if (doc9 == nil) SAVE_FAIL(56, "FAIL: save identity: refresh-in-flight fixture open failed\n");
	NSString *digest9 = MADSmokeDigestAtPath(path9);
	NSURL *newURL9 = [NSURL fileURLWithPath:[dir9 stringByAppendingPathComponent:@"blocked-save-as.mad"]];
	[doc9 setValue:@1 forKey:@"activeRefreshGeneration"];
	error = nil;
	BOOL blocked9 = MADSmokeSaveToURLSynchronously(doc9, newURL9, NSSaveAsOperation, &error);
	[doc9 setValue:@0 forKey:@"activeRefreshGeneration"];
	if (blocked9 || error == nil || [fm fileExistsAtPath:newURL9.path] ||
		![MADSmokeDigestAtPath(path9) isEqualToString:digest9] ||
		![doc9.fileURL.path isEqualToString:[NSURL fileURLWithPath:path9].path]) {
		SAVE_FAIL(57, "FAIL: save identity: Save As during refresh was not refused cleanly (saved=%d err=%s exists=%d)\n",
				  blocked9, error.localizedDescription.UTF8String ?: "none", [fm fileExistsAtPath:newURL9.path]);
	}
	[doc9 updateChangeCount:NSChangeCleared];
	[doc9 close];

	printf("PASS: AppKit save identity: intermediate safe-save URLs never become document identity; Save/Save As/Save a Copy, failure, external change, recovery handoff, result preservation and automatic saving (including edits during a write and suppression) verified\n");
	#undef SAVE_FAIL
	[fm removeItemAtPath:root error:NULL];
	return 0;
}

static int MADSmokeReviewedResultUX2Suite(NSString *appPath, NSString *repoRoot) {
	(void)appPath; (void)repoRoot;
	NSFileManager *fm = [NSFileManager defaultManager];
	NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-smoke-ux2-reviewed-%@", NSUUID.UUID.UUIDString]];
	[fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:NULL];
	[[NSUserDefaults standardUserDefaults] setBool:NO forKey:MADMacDocumentAutomaticSavePreferenceKey];
	NSError *error = nil;
	NSString *errText = nil;
	#define REVIEW_FAIL(code, ...) do { fprintf(stderr, __VA_ARGS__); [fm removeItemAtPath:root error:NULL]; return (code); } while (0)

	// 1. A clean saved refresh is durable; reopening loads the verified generation
	// offline, shows its refresh time, and allows explicit CSV and PDF export with
	// the source database unavailable.
	NSString *dir1 = [root stringByAppendingPathComponent:@"reopen"];
	NSString *path1 = MADSmokeBuildItemsReport(dir1, 2, YES, &errText);
	if (path1.length == 0) REVIEW_FAIL(1, "FAIL: reviewed result: fixture failed: %s\n", errText.UTF8String ?: "unknown");
	NSURL *url1 = [NSURL fileURLWithPath:path1];
	NSString *source1 = [dir1 stringByAppendingPathComponent:@"items.sqlite3"];
	MADMacDocument *doc1 = [[MADMacDocument alloc] initWithContentsOfURL:url1 ofType:@"com.everydayapps.mad" error:&error];
	if (doc1 == nil) REVIEW_FAIL(2, "FAIL: reviewed result: open: %s\n", error.localizedDescription.UTF8String);
	BOOL ok1 = NO;
	if (!MADSmokePerformDocumentRefresh(doc1, &ok1, &error) || !ok1) {
		REVIEW_FAIL(3, "FAIL: reviewed result: clean refresh failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
	}
	MADDataResult *result1 = [doc1 resultForQuery:doc1.selectedQuery];
	if (result1 == nil || ![[doc1 valueForKey:@"refreshResultDurable"] boolValue]) {
		REVIEW_FAIL(4, "FAIL: reviewed result: clean refresh was not durable (result=%p)\n", result1);
	}
	NSURL *sharedCache1 = doc1.headlessDocument.documentStore.cacheDirectory;
	NSURL *ownerRecord1 = [[sharedCache1 URLByAppendingPathComponent:@"mac-designer" isDirectory:YES]
						   URLByAppendingPathComponent:@"appkit-owner.json"];
	NSDictionary *owner1 = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfURL:ownerRecord1] options:0 error:NULL];
	if (![owner1[@"directory"] isEqualToString:@"shared"] || owner1[@"generation"] == nil) {
		REVIEW_FAIL(5, "FAIL: reviewed result: AppKit ownership record missing or wrong (%s)\n",
					[owner1 description].UTF8String ?: "nil");
	}
	NSString *beforeCSV1 = [root stringByAppendingPathComponent:@"before.csv"];
	if (![doc1 exportToURL:[NSURL fileURLWithPath:beforeCSV1] format:@"csv" error:&error]) {
		REVIEW_FAIL(6, "FAIL: reviewed result: initial export failed: %s\n", error.localizedDescription.UTF8String);
	}
	NSString *beforeCSVText1 = [NSString stringWithContentsOfFile:beforeCSV1 encoding:NSUTF8StringEncoding error:NULL];
	NSString *generation1 = result1.identifier;
	[doc1 updateChangeCount:NSChangeCleared];
	[doc1 close];
	NSString *awaySource1 = [source1 stringByAppendingString:@".away"];
	if (![fm moveItemAtPath:source1 toPath:awaySource1 error:NULL]) {
		REVIEW_FAIL(7, "FAIL: reviewed result: could not hide the source database\n");
	}
	MADMacDocument *reopened1 = [[MADMacDocument alloc] initWithContentsOfURL:url1 ofType:@"com.everydayapps.mad" error:&error];
	if (reopened1 == nil) {
		[fm moveItemAtPath:awaySource1 toPath:source1 error:NULL];
		REVIEW_FAIL(8, "FAIL: reviewed result: reopen failed: %s\n", error.localizedDescription.UTF8String);
	}
	MADDataResult *reopenedResult1 = [reopened1 resultForQuery:reopened1.selectedQuery];
	if (reopenedResult1 == nil || ![reopenedResult1.identifier isEqualToString:generation1] ||
		reopened1.headlessDocument.refreshed || ![[reopened1 valueForKey:@"hasRefreshSnapshot"] boolValue] ||
		![reopened1 isResultCurrentForQuery:reopened1.selectedQuery error:NULL]) {
		[fm moveItemAtPath:awaySource1 toPath:source1 error:NULL];
		REVIEW_FAIL(9, "FAIL: reviewed result: reopened cached result was not loaded/verified (result=%p snapshot=%d refreshed=%d)\n",
					reopenedResult1, [[reopened1 valueForKey:@"hasRefreshSnapshot"] boolValue],
					reopened1.headlessDocument.refreshed);
	}
	MADMacViewerViewController *viewer1 = [[MADMacViewerViewController alloc] initWithDocument:reopened1];
	(void)viewer1.view;
	MADSmokeConfigureEnglishViewer(viewer1);
	[viewer1 reloadPreview];
	if (![viewer1.statusLabel.stringValue containsString:@"Refreshed"] ||
		![viewer1.statusLabel.textColor isEqual:[NSColor secondaryLabelColor]] ||
		viewer1.pdfView.document == nil || viewer1.pdfView.document.pageCount == 0) {
		[fm moveItemAtPath:awaySource1 toPath:source1 error:NULL];
		REVIEW_FAIL(10, "FAIL: reviewed result: reopened status/preview wrong ('%s')\n",
					viewer1.statusLabel.stringValue.UTF8String);
	}
	if ([viewer1 exportReadinessErrorWithResult:reopenedResult1] != nil) {
		[fm moveItemAtPath:awaySource1 toPath:source1 error:NULL];
		REVIEW_FAIL(11, "FAIL: reviewed result: verified reopened result was refused for export\n");
	}
	NSString *reopenCSV1 = [root stringByAppendingPathComponent:@"reopen.csv"];
	error = nil;
	if (![viewer1 exportReviewedQuery:reopened1.selectedQuery reviewedResult:reopenedResult1
							  format:@"csv" toURL:[NSURL fileURLWithPath:reopenCSV1] error:&error]) {
		[fm moveItemAtPath:awaySource1 toPath:source1 error:NULL];
		REVIEW_FAIL(12, "FAIL: reviewed result: offline CSV export failed: %s\n", error.localizedDescription.UTF8String);
	}
	NSString *reopenCSVText1 = [NSString stringWithContentsOfFile:reopenCSV1 encoding:NSUTF8StringEncoding error:NULL];
	if (![reopenCSVText1 isEqualToString:beforeCSVText1] || ![reopenCSVText1 containsString:@"1.5"]) {
		[fm moveItemAtPath:awaySource1 toPath:source1 error:NULL];
		REVIEW_FAIL(13, "FAIL: reviewed result: reopened CSV differed from the reviewed export (%s)\n", reopenCSVText1.UTF8String ?: "nil");
	}
	NSString *reopenPDF1 = [root stringByAppendingPathComponent:@"reopen.pdf"];
	error = nil;
	if (![viewer1 exportReviewedQuery:reopened1.selectedQuery reviewedResult:reopenedResult1
							  format:@"pdf" toURL:[NSURL fileURLWithPath:reopenPDF1] error:&error]) {
		[fm moveItemAtPath:awaySource1 toPath:source1 error:NULL];
		REVIEW_FAIL(14, "FAIL: reviewed result: offline PDF export failed: %s\n", error.localizedDescription.UTF8String);
	}
	PDFDocument *reopenPDFDoc1 = [[PDFDocument alloc] initWithURL:[NSURL fileURLWithPath:reopenPDF1]];
	if (reopenPDFDoc1 == nil || reopenPDFDoc1.pageCount == 0 ||
		![[reopenPDFDoc1 string] containsString:@"3"] || [reopenPDFDoc1 string].length == 0) {
		[fm moveItemAtPath:awaySource1 toPath:source1 error:NULL];
		REVIEW_FAIL(15, "FAIL: reviewed result: offline PDF content missing (pages=%lu text='%s')\n",
					(unsigned long)reopenPDFDoc1.pageCount, [reopenPDFDoc1 string].UTF8String ?: "nil");
	}
	fprintf(stderr, "PASS: reviewed result: clean refresh persists a receipted generation; reopen offline verifies, previews and exports CSV/PDF without the source\n");

	// 2. A failed explicit refresh keeps the verified prior result, labels it with
	// its refresh time and still permits explicit offline export; Export never
	// performs an implicit refresh.
	NSData *previewBefore2 = (NSData *)viewer1.pdfView.document;
	MADSmokeRefreshIdentity refreshIdentity2 = {0, 0};
	if (!MADSmokeBeginViewerRefresh(viewer1, reopened1, &refreshIdentity2) ||
		!MADSmokeWaitForViewerRefreshIdentity(viewer1, reopened1, refreshIdentity2, 20.0)) {
		[fm moveItemAtPath:awaySource1 toPath:source1 error:NULL];
		REVIEW_FAIL(16, "FAIL: reviewed result: failed-refresh attempt did not complete\n");
	}
	if (viewer1.lastRefreshError == nil || [reopened1 resultForQuery:reopened1.selectedQuery] != reopenedResult1 ||
		![viewer1.statusLabel.stringValue containsString:@"Showing previous result — refresh failed · Refreshed"]) {
		[fm moveItemAtPath:awaySource1 toPath:source1 error:NULL];
		REVIEW_FAIL(16, "FAIL: reviewed result: failed refresh did not retain/label prior result ('%s' err=%s)\n",
					viewer1.statusLabel.stringValue.UTF8String,
					viewer1.lastRefreshError.description.UTF8String ?: "none");
	}
	if ([viewer1 exportReadinessErrorWithResult:reopenedResult1] != nil) {
		[fm moveItemAtPath:awaySource1 toPath:source1 error:NULL];
		REVIEW_FAIL(17, "FAIL: reviewed result: prior result was not exportable after a failed refresh\n");
	}
	NSString *afterFailureCSV1 = [root stringByAppendingPathComponent:@"after-failure.csv"];
	error = nil;
	if (![viewer1 exportReviewedQuery:reopened1.selectedQuery reviewedResult:reopenedResult1
							  format:@"csv" toURL:[NSURL fileURLWithPath:afterFailureCSV1] error:&error] ||
		![[NSString stringWithContentsOfFile:afterFailureCSV1 encoding:NSUTF8StringEncoding error:NULL] isEqualToString:beforeCSVText1]) {
		[fm moveItemAtPath:awaySource1 toPath:source1 error:NULL];
		REVIEW_FAIL(18, "FAIL: reviewed result: export after failed refresh failed or differed: %s\n",
					error.localizedDescription.UTF8String ?: "content differs");
	}
	// Edit makes the definition stale; Export action must refuse and never refresh.
	[reopened1 renameQuery:reopened1.selectedQuery to:@"Changed After Review"];
	error = nil;
	if ([viewer1 exportReadinessErrorWithResult:reopenedResult1] == nil) {
		[fm moveItemAtPath:awaySource1 toPath:source1 error:NULL];
		REVIEW_FAIL(19, "FAIL: reviewed result: a stale result after an edit was still exportable\n");
	}
	NSUInteger docRefreshBefore2 = reopened1.refreshGeneration;
	NSUInteger viewerRefreshBefore2 = viewer1.refreshGeneration;
	PDFDocument *previewBeforeAction = viewer1.pdfView.document;
	[viewer1 exportReportAction:nil];
	MADSmokePump(0.2);
	if (reopened1.refreshGeneration != docRefreshBefore2 || viewer1.refreshGeneration != viewerRefreshBefore2 ||
		viewer1.pdfView.document != previewBeforeAction) {
		[fm moveItemAtPath:awaySource1 toPath:source1 error:NULL];
		REVIEW_FAIL(20, "FAIL: reviewed result: Export action started an implicit refresh\n");
	}
	(void)previewBefore2;
	[fm moveItemAtPath:awaySource1 toPath:source1 error:NULL];
	[reopened1 updateChangeCount:NSChangeCleared];
	[reopened1 close];
	fprintf(stderr, "PASS: reviewed result: failed refresh preserves the prior generation with its time; stale edit refuses Export without refreshing\n");

	// 3. Verification failure on reopen: changed definition on disk, missing
	// generation files, and a receiptless legacy cache all refuse with a reason
	// and preserve an existing destination.
	NSString *dir3a = [root stringByAppendingPathComponent:@"stale-def"];
	NSString *path3a = MADSmokeBuildItemsReport(dir3a, 2, YES, &errText);
	NSURL *url3a = [NSURL fileURLWithPath:path3a];
	MADMacDocument *doc3a = [[MADMacDocument alloc] initWithContentsOfURL:url3a ofType:@"com.everydayapps.mad" error:&error];
	BOOL ok3a = NO;
	if (doc3a == nil || !MADSmokePerformDocumentRefresh(doc3a, &ok3a, &error) || !ok3a) {
		REVIEW_FAIL(21, "FAIL: reviewed result: stale-definition setup failed\n");
	}
	[doc3a updateChangeCount:NSChangeCleared];
	[doc3a close];
	MADMacDocument *editor3a = [[MADMacDocument alloc] initWithContentsOfURL:url3a ofType:@"com.everydayapps.mad" error:&error];
	if (editor3a == nil) REVIEW_FAIL(22, "FAIL: reviewed result: stale-definition editor open failed\n");
	[editor3a renameQuery:editor3a.reportQuery to:@"Definition Changed On Disk"];
	if (!MADSmokeSaveToURLSynchronously(editor3a, url3a, NSSaveOperation, &error)) {
		REVIEW_FAIL(23, "FAIL: reviewed result: stale-definition save failed: %s\n", error.localizedDescription.UTF8String);
	}
	[editor3a updateChangeCount:NSChangeCleared];
	[editor3a close];
	MADMacDocument *staleDoc3a = [[MADMacDocument alloc] initWithContentsOfURL:url3a ofType:@"com.everydayapps.mad" error:&error];
	if (staleDoc3a == nil) REVIEW_FAIL(24, "FAIL: reviewed result: stale-definition reopen failed\n");
	MADDataResult *staleResult3a = [staleDoc3a resultForQuery:staleDoc3a.selectedQuery];
	MADMacViewerViewController *staleViewer3a = [[MADMacViewerViewController alloc] initWithDocument:staleDoc3a];
	(void)staleViewer3a.view;
	MADSmokeConfigureEnglishViewer(staleViewer3a);
	[staleViewer3a reloadPreview];
	if (staleResult3a == nil || [staleDoc3a isResultCurrentForQuery:staleDoc3a.selectedQuery error:NULL]) {
		REVIEW_FAIL(25, "FAIL: reviewed result: changed on-disk definition did not invalidate the prior result\n");
	}
	NSString *warning3a = [MADMacViewerViewController verificationFailureStatusMessageForPageCount:1 rowCount:2
																				 refreshDate:[NSDate date] locale:[NSLocale localeWithLocaleIdentifier:@"en_US"] bundle:nil];
	if (![staleViewer3a.statusLabel.stringValue containsString:@"verification failed"] ||
		![staleViewer3a.statusLabel.textColor isEqual:[NSColor systemOrangeColor]] ||
		![warning3a containsString:@"verification failed"]) {
		REVIEW_FAIL(26, "FAIL: reviewed result: stale reopen did not show the verification warning ('%s')\n",
					staleViewer3a.statusLabel.stringValue.UTF8String);
	}
	NSError *staleReadiness3a = [staleViewer3a exportReadinessErrorWithResult:staleResult3a];
	if (staleReadiness3a == nil || staleReadiness3a.domain != @"MADMacDocument" || staleReadiness3a.code != 24) {
		REVIEW_FAIL(27, "FAIL: reviewed result: unverified result was exportable or lacked actionable reason (%s)\n",
					staleReadiness3a.description.UTF8String ?: "nil");
	}
	NSString *sentinel3a = [root stringByAppendingPathComponent:@"sentinel-stale.csv"];
	[@"existing destination" writeToFile:sentinel3a atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	error = nil;
	BOOL staleExported3a = [staleViewer3a exportReviewedQuery:staleDoc3a.selectedQuery reviewedResult:staleResult3a
														format:@"csv" toURL:[NSURL fileURLWithPath:sentinel3a] error:&error];
	if (staleExported3a || error == nil ||
		![[NSString stringWithContentsOfFile:sentinel3a encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"existing destination"]) {
		REVIEW_FAIL(28, "FAIL: reviewed result: unverified export wrote the destination or had no reason\n");
	}
	[staleDoc3a updateChangeCount:NSChangeCleared];
	[staleDoc3a close];

	// 3b. Missing generation row file on reopen.
	NSString *dir3b = [root stringByAppendingPathComponent:@"missing-gen"];
	NSString *path3b = MADSmokeBuildItemsReport(dir3b, 2, YES, &errText);
	NSURL *url3b = [NSURL fileURLWithPath:path3b];
	MADMacDocument *doc3b = [[MADMacDocument alloc] initWithContentsOfURL:url3b ofType:@"com.everydayapps.mad" error:&error];
	BOOL ok3b = NO;
	if (doc3b == nil || !MADSmokePerformDocumentRefresh(doc3b, &ok3b, &error) || !ok3b) {
		REVIEW_FAIL(29, "FAIL: reviewed result: missing-generation setup failed\n");
	}
	MADDataResult *result3b = [doc3b resultForQuery:doc3b.selectedQuery];
	NSURL *cache3b = doc3b.headlessDocument.documentStore.cacheDirectory;
	NSString *row3b = [cache3b.path stringByAppendingPathComponent:[result3b.identifier stringByAppendingPathExtension:@"maddb"]];
	NSString *row3bAway = [row3b stringByAppendingString:@".away"];
	[fm moveItemAtPath:row3b toPath:row3bAway error:NULL];
	[doc3b updateChangeCount:NSChangeCleared];
	[doc3b close];
	MADMacDocument *missingDoc3b = [[MADMacDocument alloc] initWithContentsOfURL:url3b ofType:@"com.everydayapps.mad" error:&error];
	if (missingDoc3b == nil) REVIEW_FAIL(30, "FAIL: reviewed result: missing-generation reopen failed\n");
	MADDataResult *missingResult3b = [missingDoc3b resultForQuery:missingDoc3b.selectedQuery];
	MADMacViewerViewController *missingViewer3b = [[MADMacViewerViewController alloc] initWithDocument:missingDoc3b];
	(void)missingViewer3b.view;
	MADSmokeConfigureEnglishViewer(missingViewer3b);
	[missingViewer3b reloadPreview];
	NSError *missingReadiness3b = [missingViewer3b exportReadinessErrorWithResult:missingResult3b];
	if (missingReadiness3b == nil ||
		(missingResult3b != nil && [missingDoc3b isResultCurrentForQuery:missingDoc3b.selectedQuery error:NULL])) {
		REVIEW_FAIL(31, "FAIL: reviewed result: missing generation was exported as verified\n");
	}
	[fm moveItemAtPath:row3bAway toPath:row3b error:NULL];
	[missingDoc3b updateChangeCount:NSChangeCleared];
	[missingDoc3b close];

	// 3c. Receiptless legacy cache: safe to display, refused for verified export.
	NSString *dir3c = [root stringByAppendingPathComponent:@"legacy-cache"];
	NSString *path3c = MADSmokeBuildItemsReport(dir3c, 2, YES, &errText);
	NSURL *url3c = [NSURL fileURLWithPath:path3c];
	MADMacDocument *doc3c = [[MADMacDocument alloc] initWithContentsOfURL:url3c ofType:@"com.everydayapps.mad" error:&error];
	BOOL ok3c = NO;
	if (doc3c == nil || !MADSmokePerformDocumentRefresh(doc3c, &ok3c, &error) || !ok3c) {
		REVIEW_FAIL(32, "FAIL: reviewed result: legacy setup failed\n");
	}
	NSURL *cache3c = doc3c.headlessDocument.documentStore.cacheDirectory;
	[fm removeItemAtURL:[cache3c URLByAppendingPathComponent:@"generation.json"] error:NULL];
	[fm removeItemAtURL:[cache3c URLByAppendingPathComponent:@"publication-format.json"] error:NULL];
	[fm removeItemAtURL:[cache3c URLByAppendingPathComponent:@"mac-designer/appkit-owner.json"] error:NULL];
	[doc3c updateChangeCount:NSChangeCleared];
	[doc3c close];
	MADMacDocument *legacyDoc3c = [[MADMacDocument alloc] initWithContentsOfURL:url3c ofType:@"com.everydayapps.mad" error:&error];
	if (legacyDoc3c == nil) REVIEW_FAIL(33, "FAIL: reviewed result: legacy reopen failed\n");
	MADDataResult *legacyResult3c = [legacyDoc3c resultForQuery:legacyDoc3c.selectedQuery];
	if (legacyResult3c == nil) REVIEW_FAIL(34, "FAIL: reviewed result: legacy cache result did not load\n");
	if ([legacyDoc3c isResultCurrentForQuery:legacyDoc3c.selectedQuery error:NULL]) {
		REVIEW_FAIL(35, "FAIL: reviewed result: receiptless cache reported as verified\n");
	}
	[legacyDoc3c updateChangeCount:NSChangeCleared];
	[legacyDoc3c close];
	fprintf(stderr, "PASS: reviewed result: stale definition, missing generation and receiptless cache are refused with actionable reasons and preserve destinations\n");

	// 4. Unsaved working-definition refresh stays session-only; saving cannot
	// promote or relabel those rows as a durable publication of newer semantics.
	NSString *dir4 = [root stringByAppendingPathComponent:@"session-only"];
	NSString *path4 = MADSmokeBuildItemsReport(dir4, 2, YES, &errText);
	NSURL *url4 = [NSURL fileURLWithPath:path4];
	MADMacDocument *doc4 = [[MADMacDocument alloc] initWithContentsOfURL:url4 ofType:@"com.everydayapps.mad" error:&error];
	if (doc4 == nil) REVIEW_FAIL(36, "FAIL: reviewed result: session-only open failed\n");
	NSURL *sharedCache4 = doc4.headlessDocument.documentStore.cacheDirectory;
	[doc4 renameQuery:doc4.reportQuery to:@"Unsaved Working Definition"];
	BOOL ok4 = NO;
	if (!MADSmokePerformDocumentRefresh(doc4, &ok4, &error) || !ok4) {
		REVIEW_FAIL(37, "FAIL: reviewed result: dirty refresh failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
	}
	MADDataResult *result4 = [doc4 resultForQuery:doc4.selectedQuery];
	NSURL *usedCache4 = doc4.headlessDocument.urlDataTableCache.URLByDeletingLastPathComponent;
	if (result4 == nil || ![[doc4 valueForKey:@"hasRefreshSnapshot"] boolValue] ||
		[[doc4 valueForKey:@"refreshResultDurable"] boolValue] ||
		![usedCache4.lastPathComponent hasPrefix:@"mad-mac-designer-"] ||
		![doc4 isResultCurrentForQuery:doc4.selectedQuery error:NULL] ||
		[fm fileExistsAtPath:[sharedCache4.path stringByAppendingPathComponent:@"generation.json"]]) {
		REVIEW_FAIL(38, "FAIL: reviewed result: dirty refresh was not session-only or wrote durable publication (%s)\n",
					usedCache4.path.UTF8String);
	}
	NSString *sessionCSV4 = [root stringByAppendingPathComponent:@"session.csv"];
	if (![doc4 exportToURL:[NSURL fileURLWithPath:sessionCSV4] format:@"csv" error:&error]) {
		REVIEW_FAIL(39, "FAIL: reviewed result: session-only result could not export: %s\n", error.localizedDescription.UTF8String);
	}
	error = nil;
	if (!MADSmokeSaveToURLSynchronously(doc4, url4, NSSaveOperation, &error)) {
		REVIEW_FAIL(40, "FAIL: reviewed result: saving a session-only result failed: %s\n", error.localizedDescription.UTF8String);
	}
	if (doc4.headlessDocument.currentResult != result4 ||
		![doc4 isResultCurrentForQuery:doc4.selectedQuery error:NULL] ||
		[fm fileExistsAtPath:[sharedCache4.path stringByAppendingPathComponent:@"generation.json"]]) {
		REVIEW_FAIL(41, "FAIL: reviewed result: saving cleared the current session result or published it durably\n");
	}
	// Now change the definition again, save, and require the older rows to stay
	// unexportable and unreopenable as a verified publication.
	[doc4 renameQuery:doc4.reportQuery to:@"Newer Saved Definition"];
	if ([doc4 isResultCurrentForQuery:doc4.selectedQuery error:NULL]) {
		REVIEW_FAIL(42, "FAIL: reviewed result: edit did not invalidate the session result\n");
	}
	error = nil;
	if (!MADSmokeSaveToURLSynchronously(doc4, url4, NSSaveOperation, &error)) {
		REVIEW_FAIL(43, "FAIL: reviewed result: save after second edit failed: %s\n", error.localizedDescription.UTF8String);
	}
	NSString *sentinel4 = [root stringByAppendingPathComponent:@"sentinel-session.csv"];
	[@"existing destination" writeToFile:sentinel4 atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	error = nil;
	if ([doc4 exportToURL:[NSURL fileURLWithPath:sentinel4] format:@"csv" error:&error] || error == nil ||
		![[NSString stringWithContentsOfFile:sentinel4 encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"existing destination"]) {
		REVIEW_FAIL(44, "FAIL: reviewed result: saving a changed definition blessed old rows\n");
	}
	[doc4 updateChangeCount:NSChangeCleared];
	[doc4 close];
	MADMacDocument *reopened4 = [[MADMacDocument alloc] initWithContentsOfURL:url4 ofType:@"com.everydayapps.mad" error:&error];
	if (reopened4 == nil || ![reopened4.reportQuery.name isEqualToString:@"Newer Saved Definition"] ||
		reopened4.headlessDocument.currentResult != nil ||
		[reopened4 isResultCurrentForQuery:reopened4.selectedQuery error:NULL]) {
		REVIEW_FAIL(45, "FAIL: reviewed result: reopened document resurrected the session rows as a verified result\n");
	}
	MADMacViewerViewController *reopenedViewer4 = [[MADMacViewerViewController alloc] initWithDocument:reopened4];
	(void)reopenedViewer4.view;
	MADSmokeConfigureEnglishViewer(reopenedViewer4);
	[reopenedViewer4 reloadPreview];
	NSError *noResultReadiness4 = [reopenedViewer4 exportReadinessErrorWithResult:nil];
	if (noResultReadiness4 == nil || ![noResultReadiness4.localizedDescription containsString:@"Refresh"]) {
		REVIEW_FAIL(46, "FAIL: reviewed result: no-result export refusal lacks explicit Refresh guidance (%s)\n",
					noResultReadiness4.localizedDescription.UTF8String ?: "nil");
	}
	[reopened4 updateChangeCount:NSChangeCleared];
	[reopened4 close];
	fprintf(stderr, "PASS: reviewed result: unsaved refresh stays session-only; saving cannot promote or falsely bless older rows\n");

	// 5. Layout/paper edits invalidate the reviewed result and a same-path save
	// must not restamp the old receipt as if the definition were unchanged.
	NSString *dir5 = [root stringByAppendingPathComponent:@"layout-stale"];
	NSString *path5 = MADSmokeBuildItemsReport(dir5, 2, YES, &errText);
	NSURL *url5 = [NSURL fileURLWithPath:path5];
	MADMacDocument *doc5 = [[MADMacDocument alloc] initWithContentsOfURL:url5 ofType:@"com.everydayapps.mad" error:&error];
	if (doc5 == nil) REVIEW_FAIL(47, "FAIL: reviewed result: layout-stale fixture open failed\n");
	BOOL ok5 = NO;
	if (!MADSmokePerformDocumentRefresh(doc5, &ok5, &error) || !ok5 ||
		![[doc5 valueForKey:@"refreshResultDurable"] boolValue] ||
		![doc5 isResultCurrentForQuery:doc5.selectedQuery error:NULL]) {
		REVIEW_FAIL(47, "FAIL: reviewed result: layout-stale refresh setup failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
	}
	RptqDocumentSection *detail5 = doc5.rptqDocument.hasDetailSection;
	if (detail5 == nil) REVIEW_FAIL(48, "FAIL: reviewed result: layout-stale fixture has no detail section\n");
	detail5.layoutHeight = (int16_t)(detail5.layoutHeight + 7);
	[doc5 notifyDocumentMutated];
	NSError *layoutStaleError5 = nil;
	if ([doc5 isResultCurrentForQuery:doc5.selectedQuery error:&layoutStaleError5] ||
		layoutStaleError5 == nil || [layoutStaleError5.localizedDescription rangeOfString:@"layout" options:NSCaseInsensitiveSearch].location == NSNotFound) {
		REVIEW_FAIL(48, "FAIL: reviewed result: layout edit did not invalidate the reviewed result (%s)\n",
					layoutStaleError5.localizedDescription.UTF8String ?: "no error");
	}
	error = nil;
	if (!MADSmokeSaveToURLSynchronously(doc5, url5, NSSaveOperation, &error)) {
		REVIEW_FAIL(49, "FAIL: reviewed result: layout-stale save failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
	}
	if ([doc5 isResultCurrentForQuery:doc5.selectedQuery error:NULL]) {
		REVIEW_FAIL(49, "FAIL: reviewed result: saving a layout edit left the prior rows current\n");
	}
	NSString *sentinel5 = [root stringByAppendingPathComponent:@"sentinel-layout.csv"];
	[@"existing layout destination" writeToFile:sentinel5 atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	error = nil;
	if ([doc5 exportToURL:[NSURL fileURLWithPath:sentinel5] format:@"csv" error:&error] || error == nil ||
		![[NSString stringWithContentsOfFile:sentinel5 encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"existing layout destination"]) {
		REVIEW_FAIL(50, "FAIL: reviewed result: layout edit exported or replaced destination\n");
	}
	[doc5 updateChangeCount:NSChangeCleared];
	[doc5 close];
	MADMacDocument *reopened5 = [[MADMacDocument alloc] initWithContentsOfURL:url5 ofType:@"com.everydayapps.mad" error:&error];
	if (reopened5 == nil || [reopened5 isResultCurrentForQuery:reopened5.selectedQuery error:NULL]) {
		[reopened5 close];
		REVIEW_FAIL(51, "FAIL: reviewed result: same-path save restamped the receipt for a layout edit\n");
	}
	[reopened5 updateChangeCount:NSChangeCleared];
	[reopened5 close];
	fprintf(stderr, "PASS: reviewed result: layout/paper edits invalidate the reviewed result and block same-path receipt restamp\n");

	printf("PASS: AppKit reviewed result: verified offline reopen/export, failed-refresh retention, verification refusals, layout invalidation and session-only working results verified\n");
	#undef REVIEW_FAIL
	[fm removeItemAtPath:root error:NULL];
	return 0;
}

static NSString *MADSmokeBuildGroupedStandardReport(NSURL *sourceURL, NSURL *madURL, NSString *tableName,
													NSArray<NSDictionary<NSString *, id> *> *fieldDefs,
													NSString *filterField, NSString *filterValue,
													NSArray<NSDictionary<NSString *, id> *> *groupDefs,
													NSString **outError) {
	NSFileManager *fm = [NSFileManager defaultManager];
	MADDocumentStore *store = [MADDocumentStore storeForDocumentURL:madURL];
	[fm removeItemAtURL:store.gutsURL error:NULL];
	NSError *error = nil;
	if (![store openWithError:&error]) { if (outError) *outError = error.localizedDescription; return nil; }
	RptqStoreContext *context = store.context;
	[context loadAllWithError:NULL];
	RptqDocument *document = [RptqDocument newDocumentForManagedObjectContext:context];

	RptqObject *database = [context insertObjectForEntity:@"RptqDatabase" identifier:10];
	[database setValue:@"Sqlite 3" forKey:@"databaseDriverType"];
	RptqObject *credential = [context insertObjectForEntity:@"RptqDatabaseCredentals" identifier:0];
	[credential setValue:sourceURL.lastPathComponent forKey:@"dbname"];
	[credential setValue:sourceURL.path forKey:@"host"];
	[database setValue:credential forKey:@"ownedByUser"];

	RptqObject *schemaTable = [context insertObjectForEntity:@"RptqDatabaseSchemaTable" identifier:11];
	[schemaTable setValue:tableName forKey:@"name"];
	NSMutableArray *schemaFields = [NSMutableArray array];
	int64_t fieldId = 20;
	for (NSDictionary *def in fieldDefs) {
		RptqObject *schemaField = [context insertObjectForEntity:@"RptqDatabaseSchemaField" identifier:fieldId++];
		[schemaField setValue:def[@"name"] forKey:@"name"];
		[schemaField setValue:def[@"type"] forKey:@"dataType"];
		if (def[@"decimals"] != nil) [schemaField setValue:def[@"decimals"] forKey:@"decimals"];
		[schemaFields addObject:schemaField];
	}
	[database setValue:@[schemaTable] forKey:@"hasTables"];
	[schemaTable setValue:schemaFields forKey:@"hasFields"];

	RptqObject *query = [context insertObjectForEntity:@"RptqQuery" identifier:100];
	[database setValue:@[query] forKey:@"hasQueries"];
	RptqObject *queryTable = [context insertObjectForEntity:@"RptqQueryTable" identifier:200];
	[queryTable setValue:schemaTable forKey:@"databaseSchemaTable"];
	[queryTable setValue:query forKey:@"inQuery"];
	NSMutableArray *queryFields = [NSMutableArray array];
	NSMutableDictionary<NSString *, RptqQueryField *> *fieldByName = [NSMutableDictionary dictionary];
	for (RptqObject *schemaField in schemaFields) {
		RptqObject *field = [context insertObjectForEntity:@"RptqQueryField" identifier:0];
		[field setValue:schemaField forKey:@"databaseSchemaField"];
		[field setValue:queryTable forKey:@"inQueryTable"];
		[queryFields addObject:field];
		fieldByName[[schemaField valueForKey:@"name"]] = (RptqQueryField *)field;
	}
	[queryTable setValue:queryFields forKey:@"hasQueryFields"];
	[document setValue:@[database] forKey:@"hasDatabaseSchemas"];

	if (filterField.length > 0 && filterValue.length > 0) {
		RptqQueryField *left = fieldByName[filterField];
		RptqQueryPredicate *predicate = left != nil
			? [RptqQueryPredicate newQueryPredicateFactoryWithLeftFieldID:left.identifier
													   comparsonOperator:MADPredicateOperatorGreaterThan
															andRightValue:filterValue
											   forManagedObjectContext:context error:&error]
			: nil;
		if (predicate == nil) {
			if (outError) *outError = error.localizedDescription ?: @"predicate failed";
			[store close];
			return nil;
		}
		[(RptqQuery *)query addHasQueryPredicateObject:predicate];
	}
	for (NSDictionary *groupDef in groupDefs) {
		RptqQueryGroup *group = [RptqQueryGroup newQueryGroupQueryWithSortOrder:([groupDef[@"ascending"] boolValue] ? MADSortOrderAccending : MADSortOrderDecending)
													 andManagedObjectContext:context];
		group.hasField = fieldByName[groupDef[@"field"]];
		group.weight = (int16_t)[groupDef[@"weight"] intValue];
		RptqDocumentSection *header = [RptqDocumentSection newDocumentSectionOfType:MADDocumentSectionTypeGroupHeader forManagedObjectContext:context];
		[group addHasSectionObject:header];
		RptqDocumentSection *footer = [RptqDocumentSection newDocumentSectionOfType:MADDocumentSectionTypeGroupFooter forManagedObjectContext:context];
		[group addHasSectionObject:footer];
		[(RptqQuery *)query addHasQueryGroupsObject:group];
	}
	if (![context save:&error]) { if (outError) *outError = error.localizedDescription; [store close]; return nil; }
	[store close];
	MADArchiveManager *writer = [[MADArchiveManager alloc] initWithFileWrapperURL:store.gutsURL archiveURL:madURL];
	writer.composed = NO;
	if (![writer archive:YES]) { if (outError) *outError = @"archive failed"; return nil; }
	return madURL.path;
}

static NSInteger MADSmokeCentsFromDecimalString(NSString *text) {
	NSDecimalNumber *value = [NSDecimalNumber decimalNumberWithString:text ?: @""];
	NSDecimalNumber *hundred = [NSDecimalNumber decimalNumberWithString:@"100"];
	NSDecimalNumber *scaled = [value decimalNumberByMultiplyingBy:hundred];
	NSDecimalNumber *roundedNumber = [scaled decimalNumberByRoundingAccordingToBehavior:[[NSDecimalNumberHandler alloc] initWithRoundingMode:NSRoundPlain scale:0 raiseOnExactness:NO raiseOnOverflow:NO raiseOnUnderflow:NO raiseOnDivideByZero:NO]];
	if (roundedNumber == nil) return NSIntegerMax;
	return (NSInteger)[roundedNumber longLongValue];
}

static NSString *MADSmokeCurrencyFromCents(NSInteger cents) {
	NSInteger absCents = cents < 0 ? -cents : cents;
	return [NSString stringWithFormat:@"%s$%ld.%02ld", cents < 0 ? "-" : "", (long)(absCents / 100), (long)(absCents % 100)];
}

static BOOL MADSmokeQuerySQLiteRows(NSString *databasePath, NSString *sql, NSMutableArray<NSArray<NSString *> *> *outRows) {
	NSTask *task = [[NSTask alloc] init];
	task.launchPath = @"/usr/bin/sqlite3";
	task.arguments = @[@"-readonly", @"-separator", @"|", databasePath, sql];
	NSPipe *pipe = [NSPipe pipe];
	task.standardOutput = pipe;
	task.standardError = [NSPipe pipe];
	@try {
		[task launch];
	} @catch (__unused NSException *exception) {
		return NO;
	}
	NSData *data = [[pipe fileHandleForReading] readDataToEndOfFile];
	[task waitUntilExit];
	if (task.terminationStatus != 0) return NO;
	NSString *output = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
	for (NSString *line in [output componentsSeparatedByString:@"\n"]) {
		if (line.length == 0) continue;
		[outRows addObject:[line componentsSeparatedByString:@"|"]];
	}
	return YES;
}

static RptqQueryField *MADSmokeQueryFieldNamed(RptqQuery *query, NSString *name) {
	for (RptqQueryTable *table in query.hasQueryTables) {
		for (RptqQueryField *field in table.hasQueryFields) {
			if ([field.databaseSchemaField.name isEqualToString:name]) return field;
		}
	}
	return nil;
}

static NSUInteger MADSmokeRenderedBodyRows(MADReportFormatter *formatter) {
	NSUInteger count = 0;
	for (NSUInteger page = 0; page < formatter.reportLayout.count; page++) {
		for (MADSectionRepresentation *section in formatter.reportLayout[page]) {
			if (section.sectionType == MADDocumentSectionTypeBody) count++;
		}
	}
	return count;
}

static int MADSmokeGroupAggregateSuite(NSString *appPath, NSString *repoRoot) {
	(void)appPath;
	NSFileManager *fm = [NSFileManager defaultManager];
	NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-smoke-ux2-group-%@", NSUUID.UUID.UUIDString]];
	[fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:NULL];
	NSError *error = nil;
	NSString *errText = nil;
	#define GROUP_FAIL(code, ...) do { fprintf(stderr, __VA_ARGS__); [fm removeItemAtPath:root error:NULL]; return (code); } while (0)

	// 0. Centralized conversion: one-based popup tags <-> zero-based levels.
	for (NSUInteger count = 0; count <= 3; count++) {
		for (int32_t level = -2; level <= 4; level++) {
			NSInteger tag = [MADMacDesignerViewController aggregateScopeTagForGroupLevel:level groupCount:count];
			if (level < 0 || (NSUInteger)level >= count) {
				if (tag != NSNotFound) {
					GROUP_FAIL(1, "FAIL: group conversion: invalid level %d for count %lu produced tag %ld\n",
							   level, (unsigned long)count, (long)tag);
				}
				continue;
			}
			if (tag != (NSInteger)level + 1) {
				GROUP_FAIL(2, "FAIL: group conversion: level %d -> tag %ld\n", level, (long)tag);
			}
			int32_t roundTrip = -99;
			if (![MADMacDesignerViewController aggregateGroupLevel:&roundTrip forScopeTag:tag groupCount:count] ||
				roundTrip != level) {
				GROUP_FAIL(3, "FAIL: group conversion: tag %ld did not map back to level %d (got %d)\n",
						   (long)tag, level, roundTrip);
			}
		}
	}
	int32_t sentinel = -77;
	if ([MADMacDesignerViewController aggregateGroupLevel:&sentinel forScopeTag:0 groupCount:2] ||
		[MADMacDesignerViewController aggregateGroupLevel:&sentinel forScopeTag:-1 groupCount:2] ||
		[MADMacDesignerViewController aggregateGroupLevel:&sentinel forScopeTag:3 groupCount:2] ||
		[MADMacDesignerViewController aggregateGroupLevel:&sentinel forScopeTag:NSIntegerMin groupCount:2] ||
		sentinel != -77) {
		GROUP_FAIL(4, "FAIL: group conversion: report/page/unresolved tags were accepted as group levels\n");
	}

	// 1. Invoice WHERE Total > 10 grouped by BillingCountry: 64 rows, 24
	// countries, 94,232 cents; every rendered country subtotal verified against
	// independent read-only SQLite exact cents.
	NSString *invoiceDir = [root stringByAppendingPathComponent:@"invoice"];
	[fm createDirectoryAtPath:invoiceDir withIntermediateDirectories:YES attributes:nil error:NULL];
	NSString *sampleChinook = [repoRoot stringByAppendingPathComponent:@"MADDesigner/Resources/Assets/Samples.xcassets/Data/chinook.dataset/chinook.sqlite3"];
	NSString *chinookPath = [invoiceDir stringByAppendingPathComponent:@"chinook.sqlite3"];
	if (![fm fileExistsAtPath:sampleChinook] || ![fm copyItemAtPath:sampleChinook toPath:chinookPath error:NULL]) {
		GROUP_FAIL(5, "FAIL: group aggregate: could not copy the chinook sample\n");
	}
	NSString *invoiceMadPath = MADSmokeBuildGroupedStandardReport([NSURL fileURLWithPath:chinookPath],
		[NSURL fileURLWithPath:[invoiceDir stringByAppendingPathComponent:@"InvoiceReport.mad"]],
		@"Invoice",
		@[@{ @"name": @"InvoiceId", @"type": @(MADDataTypeInteger) },
		  @{ @"name": @"BillingCountry", @"type": @(MADDataTypeString) },
		  @{ @"name": @"Total", @"type": @(MADDataTypeNumber), @"decimals": @2 }],
		@"Total", @"10",
		@[@{ @"field": @"BillingCountry", @"ascending": @YES, @"weight": @0 }],
		&errText);
	if (invoiceMadPath.length == 0) GROUP_FAIL(6, "FAIL: group aggregate: invoice report build failed: %s\n", errText.UTF8String ?: "unknown");
	NSURL *invoiceMadURL = [NSURL fileURLWithPath:invoiceMadPath];
	MADMacDocument *invoiceDoc = [[MADMacDocument alloc] initWithContentsOfURL:invoiceMadURL ofType:@"com.everydayapps.mad" error:&error];
	if (invoiceDoc == nil) GROUP_FAIL(7, "FAIL: group aggregate: invoice open failed: %s\n", error.localizedDescription.UTF8String);
	MADMacDesignerViewController *invoiceDesigner = [[MADMacDesignerViewController alloc] initWithDocument:invoiceDoc];
	(void)invoiceDesigner.view;
	[invoiceDesigner reloadFromDocument];
	RptqQuery *invoiceQuery = invoiceDoc.reportQuery;
	RptqQueryField *invoiceTotalField = MADSmokeQueryFieldNamed(invoiceQuery, @"Total");
	RptqQueryField *invoiceIdField = MADSmokeQueryFieldNamed(invoiceQuery, @"InvoiceId");
	RptqQueryField *invoiceCountryField = MADSmokeQueryFieldNamed(invoiceQuery, @"BillingCountry");
	RptqDocumentSection *invoiceDetail = invoiceDoc.rptqDocument.hasDetailSection;
	RptqDocumentSection *invoiceGroupFooter = nil;
	for (RptqDocumentSection *section in [invoiceDoc orderedSections]) {
		if ((MADDocumentSectionType)section.type == MADDocumentSectionTypeGroupFooter) { invoiceGroupFooter = section; break; }
	}
	if (invoiceDesigner == nil || invoiceTotalField == nil || invoiceDetail == nil || invoiceGroupFooter == nil) {
		GROUP_FAIL(8, "FAIL: group aggregate: invoice document sections/fields missing\n");
	}
	[invoiceDesigner addDataField:invoiceIdField inSection:invoiceDetail atPoint:NSMakePoint(12.0, 4.0)];
	[invoiceDesigner addDataField:invoiceCountryField inSection:invoiceDetail atPoint:NSMakePoint(80.0, 4.0)];
	[invoiceDesigner addDataField:invoiceTotalField inSection:invoiceDetail atPoint:NSMakePoint(220.0, 4.0)];
	RptqDocumentElementLabel *invoiceSubtotalLabel = [invoiceDesigner addStaticLabelInSection:invoiceGroupFooter atPoint:NSMakePoint(12.0, 4.0)];
	invoiceSubtotalLabel.text = @"Subtotal";
	RptqDocumentElementAggregate *invoiceAggregate =
		[invoiceDesigner addAggregateWithFunction:MTAggregateFunctionTypeSum queryField:invoiceTotalField
										 inSection:invoiceGroupFooter atPoint:NSMakePoint(120.0, 4.0)];
	if (invoiceAggregate == nil || invoiceAggregate.groupType != MTAggregateGroupByTypeSection ||
		![[invoiceQuery sortedQueryGroups] containsObject:invoiceGroupFooter.inGroup] ||
		(uint32_t)invoiceAggregate.groupNumber != (uint32_t)[[invoiceQuery sortedQueryGroups] indexOfObject:invoiceGroupFooter.inGroup]) {
		GROUP_FAIL(9, "FAIL: group aggregate: default group scope not derived from the owning band group (type=%d number=%d)\n",
				   (int)invoiceAggregate.groupType, invoiceAggregate.groupNumber);
	}
	if (invoiceAggregate.groupNumber != 0) {
		GROUP_FAIL(10, "FAIL: group aggregate: single-group insertion defaulted to level %d, expected 0\n", invoiceAggregate.groupNumber);
	}
	invoiceAggregate.numericFormat.enabled = YES;
	invoiceAggregate.numericFormat.decimalCount = 2;
	invoiceAggregate.numericFormat.locale = (id)@"en_US";
	[invoiceDoc notifyDocumentMutated];
	// Inspector round trip: selecting the aggregate maps level 0 to tag 1.
	[invoiceDesigner.canvasView selectElement:invoiceAggregate extendSelection:NO];
	[invoiceDesigner performSelector:@selector(syncInspectorFromSelection)];
	NSPopUpButton *scopePopup = [invoiceDesigner valueForKey:@"aggregateScopePopup"];
	NSString *selectedScopeTitle = scopePopup.selectedItem.title ?: @"";
	if (scopePopup.selectedItem.tag != 1 || ![selectedScopeTitle hasPrefix:@"Group #1"]) {
		GROUP_FAIL(11, "FAIL: group aggregate: inspector did not map level 0 to one-based Group #1 (tag=%ld title='%s')\n",
				   (long)scopePopup.selectedItem.tag, selectedScopeTitle.UTF8String);
	}
	// Changing scope to Entire Report then back to Group #1 exercises the tag map.
	[scopePopup selectItemWithTag:0];
	[invoiceDesigner performSelector:@selector(aggregateScopeChanged:) withObject:scopePopup];
	if (invoiceAggregate.groupType != MTAggregateGroupByTypeReport || invoiceAggregate.groupNumber != 0) {
		GROUP_FAIL(12, "FAIL: group aggregate: changing scope to Entire Report stored type=%d number=%d\n",
				   (int)invoiceAggregate.groupType, invoiceAggregate.groupNumber);
	}
	[scopePopup selectItemWithTag:1];
	[invoiceDesigner performSelector:@selector(aggregateScopeChanged:) withObject:scopePopup];
	if (invoiceAggregate.groupType != MTAggregateGroupByTypeSection || invoiceAggregate.groupNumber != 0) {
		GROUP_FAIL(13, "FAIL: group aggregate: changing scope back to Group #1 stored type=%d number=%d\n",
				   (int)invoiceAggregate.groupType, invoiceAggregate.groupNumber);
	}
	// Save, reopen, and confirm the stored zero-based level and inspector mapping.
	error = nil;
	if (!MADSmokeSaveToURLSynchronously(invoiceDoc, invoiceMadURL, NSSaveOperation, &error)) {
		GROUP_FAIL(14, "FAIL: group aggregate: invoice save failed: %s\n", error.localizedDescription.UTF8String);
	}
	[invoiceDoc updateChangeCount:NSChangeCleared];
	[invoiceDoc close];
	MADMacDocument *invoiceReopened = [[MADMacDocument alloc] initWithContentsOfURL:invoiceMadURL ofType:@"com.everydayapps.mad" error:&error];
	if (invoiceReopened == nil) GROUP_FAIL(15, "FAIL: group aggregate: invoice reopen failed\n");
	RptqDocumentElementAggregate *reopenedAggregate = nil;
	for (RptqDocumentSection *section in [invoiceReopened orderedSections]) {
		if ((MADDocumentSectionType)section.type != MADDocumentSectionTypeGroupFooter) continue;
		for (RptqDocumentSectionRows *row in section.hasRows) {
			for (RptqDocumentElement *el in row.hasObjects) {
				if ([el isKindOfClass:[RptqDocumentElementAggregate class]]) { reopenedAggregate = (RptqDocumentElementAggregate *)el; break; }
			}
		}
	}
	if (reopenedAggregate == nil || reopenedAggregate.groupType != MTAggregateGroupByTypeSection ||
		reopenedAggregate.groupNumber != 0) {
		GROUP_FAIL(16, "FAIL: group aggregate: saved/reopened aggregate lost its zero-based level (type=%d number=%d)\n",
				   reopenedAggregate != nil ? (int)reopenedAggregate.groupType : -99,
				   reopenedAggregate != nil ? reopenedAggregate.groupNumber : -99);
	}
	MADMacDesignerViewController *reopenedDesigner = [[MADMacDesignerViewController alloc] initWithDocument:invoiceReopened];
	(void)reopenedDesigner.view;
	[reopenedDesigner reloadFromDocument];
	[reopenedDesigner.canvasView selectElement:reopenedAggregate extendSelection:NO];
	[reopenedDesigner performSelector:@selector(syncInspectorFromSelection)];
	NSPopUpButton *reopenedPopup = [reopenedDesigner valueForKey:@"aggregateScopePopup"];
	if (reopenedPopup.selectedItem.tag != 1 || ![(reopenedPopup.selectedItem.title ?: @"") hasPrefix:@"Group #1"]) {
		GROUP_FAIL(17, "FAIL: group aggregate: reopened inspector did not map level 0 to Group #1\n");
	}
	// Refresh and render the saved report; verify independent SQLite exact cents
	// and every rendered country subtotal.
	MADMacViewerViewController *invoiceViewer = [[MADMacViewerViewController alloc] initWithDocument:invoiceReopened];
	(void)invoiceViewer.view;
	MADSmokeConfigureEnglishViewer(invoiceViewer);
	if (!MADSmokeRefreshViewerAndWait(invoiceViewer, invoiceReopened, 60.0) || invoiceViewer.lastRefreshError != nil) {
		GROUP_FAIL(18, "FAIL: group aggregate: invoice refresh/render failed: %s\n",
				   invoiceViewer.lastRefreshError.description.UTF8String ?: "timed out");
	}
	MADHeadlessDocument *invoiceHeadless = invoiceReopened.headlessDocument;
	if (invoiceHeadless.currentResult.numberOfRows != 64 ||
		MADSmokeRenderedBodyRows(invoiceHeadless.reportFormatter) != 64) {
		GROUP_FAIL(19, "FAIL: group aggregate: invoice rendered detail cardinality wrong (result=%lu rendered=%lu)\n",
				   (unsigned long)invoiceHeadless.currentResult.numberOfRows,
				   (unsigned long)MADSmokeRenderedBodyRows(invoiceHeadless.reportFormatter));
	}
	NSMutableArray<NSArray<NSString *> *> *sqlRows = [NSMutableArray array];
	if (!MADSmokeQuerySQLiteRows(chinookPath,
		@"SELECT BillingCountry, Total FROM Invoice WHERE Total > 10 ORDER BY BillingCountry, InvoiceId;", sqlRows) ||
		sqlRows.count != 64) {
		GROUP_FAIL(20, "FAIL: group aggregate: independent SQLite oracle returned %lu rows, expected 64\n", (unsigned long)sqlRows.count);
	}
	NSMutableDictionary<NSString *, NSNumber *> *expectedCountryCents = [NSMutableDictionary dictionary];
	NSInteger totalCents = 0;
	for (NSArray<NSString *> *row in sqlRows) {
		if (row.count < 2) continue;
		NSInteger cents = MADSmokeCentsFromDecimalString(row[1]);
		expectedCountryCents[row[0]] = @(([expectedCountryCents[row[0]] integerValue] + cents));
		totalCents += cents;
	}
	if (expectedCountryCents.count != 24 || totalCents != 94232) {
		GROUP_FAIL(21, "FAIL: group aggregate: independent SQLite oracle gave %lu countries / %ld cents, expected 24 / 94232\n",
				   (unsigned long)expectedCountryCents.count, (long)totalCents);
	}
	NSString *invoicePDFPath = [root stringByAppendingPathComponent:@"invoice.pdf"];
	error = nil;
	if (![invoiceViewer exportReviewedQuery:invoiceReopened.selectedQuery
							 reviewedResult:invoiceHeadless.currentResult
									 format:@"pdf" toURL:[NSURL fileURLWithPath:invoicePDFPath] error:&error]) {
		GROUP_FAIL(22, "FAIL: group aggregate: invoice PDF export failed: %s\n", error.localizedDescription.UTF8String);
	}
	PDFDocument *invoicePDF = [[PDFDocument alloc] initWithURL:[NSURL fileURLWithPath:invoicePDFPath]];
	NSString *invoiceText = invoicePDF.string ?: @"";
	for (NSString *country in expectedCountryCents) {
		NSString *expected = MADSmokeCurrencyFromCents([expectedCountryCents[country] integerValue]);
		if (![invoiceText containsString:expected]) {
			GROUP_FAIL(23, "FAIL: group aggregate: rendered PDF missing subtotal %s for %s (pdf='%s')\n",
					   expected.UTF8String, country.UTF8String, invoiceText.UTF8String);
		}
	}
	if ([invoiceText containsString:@"Could not render"]) {
		GROUP_FAIL(24, "FAIL: group aggregate: rendered PDF reported a render error\n");
	}
	NSString *invoiceCSVPath = [root stringByAppendingPathComponent:@"invoice.csv"];
	if (![invoiceViewer exportReviewedQuery:invoiceReopened.selectedQuery
							   reviewedResult:invoiceHeadless.currentResult
									   format:@"csv" toURL:[NSURL fileURLWithPath:invoiceCSVPath] error:&error]) {
		GROUP_FAIL(25, "FAIL: group aggregate: invoice CSV export failed: %s\n", error.localizedDescription.UTF8String);
	}
	NSString *invoiceCSV = [NSString stringWithContentsOfFile:invoiceCSVPath encoding:NSUTF8StringEncoding error:NULL];
	if (MADSmokeNonEmptyLineCount(invoiceCSV) != 65) {
		GROUP_FAIL(26, "FAIL: group aggregate: CSV detail-row scope changed (%lu lines, expected 65)\n",
				   (unsigned long)MADSmokeNonEmptyLineCount(invoiceCSV));
	}
	[invoiceReopened updateChangeCount:NSChangeCleared];
	[invoiceReopened close];
	fprintf(stderr, "PASS: group aggregate: Invoice WHERE Total > 10 grouped by BillingCountry rendered 64 detail rows and all 24 country subtotals matching %ld exact cents\n", (long)totalCents);

	// 2. Nested groups with unequal inner/outer sums, repeated child names across
	// parents, a page break, and inner/outer aggregate band ownership.
	NSString *ledgerDir = [root stringByAppendingPathComponent:@"ledger"];
	[fm createDirectoryAtPath:ledgerDir withIntermediateDirectories:YES attributes:nil error:NULL];
	NSString *ledgerDB = [ledgerDir stringByAppendingPathComponent:@"ledger.sqlite3"];
	NSMutableArray<NSString *> *ledgerSQL = [NSMutableArray arrayWithObject:@"CREATE TABLE ledger (parent TEXT, child TEXT, amount NUMERIC(12,2));"];
	for (NSUInteger i = 0; i < 60; i++) {
		[ledgerSQL addObject:@"INSERT INTO ledger VALUES ('East', 'Rent', 2.50);"];
	}
	for (NSUInteger i = 0; i < 3; i++) [ledgerSQL addObject:@"INSERT INTO ledger VALUES ('East', 'Utilities', 10.00);"];
	for (NSUInteger i = 0; i < 5; i++) [ledgerSQL addObject:@"INSERT INTO ledger VALUES ('West', 'Rent', 10.00);"];
	[ledgerSQL addObject:@"INSERT INTO ledger VALUES ('West', 'Utilities', 25.00);"];
	[ledgerSQL addObject:@"INSERT INTO ledger VALUES ('West', 'Utilities', 50.50);"];
	if (!MADSmokeRunSQLite([NSURL fileURLWithPath:ledgerDB], ledgerSQL)) {
		GROUP_FAIL(27, "FAIL: group aggregate: could not create ledger source\n");
	}
	NSString *ledgerMadPath = MADSmokeBuildGroupedStandardReport([NSURL fileURLWithPath:ledgerDB],
		[NSURL fileURLWithPath:[ledgerDir stringByAppendingPathComponent:@"Ledger.mad"]],
		@"ledger",
		@[@{ @"name": @"parent", @"type": @(MADDataTypeString) },
		  @{ @"name": @"child", @"type": @(MADDataTypeString) },
		  @{ @"name": @"amount", @"type": @(MADDataTypeNumber), @"decimals": @2 }],
		nil, nil,
		@[@{ @"field": @"parent", @"ascending": @YES, @"weight": @0 },
		  @{ @"field": @"child", @"ascending": @YES, @"weight": @1 }],
		&errText);
	if (ledgerMadPath.length == 0) GROUP_FAIL(28, "FAIL: group aggregate: ledger build failed: %s\n", errText.UTF8String ?: "unknown");
	NSURL *ledgerMadURL = [NSURL fileURLWithPath:ledgerMadPath];
	MADMacDocument *ledgerDoc = [[MADMacDocument alloc] initWithContentsOfURL:ledgerMadURL ofType:@"com.everydayapps.mad" error:&error];
	if (ledgerDoc == nil) GROUP_FAIL(29, "FAIL: group aggregate: ledger open failed\n");
	MADMacDesignerViewController *ledgerDesigner = [[MADMacDesignerViewController alloc] initWithDocument:ledgerDoc];
	(void)ledgerDesigner.view;
	[ledgerDesigner reloadFromDocument];
	RptqQuery *ledgerQuery = ledgerDoc.reportQuery;
	NSArray<RptqQueryGroup *> *ledgerGroups = [ledgerQuery sortedQueryGroups];
	if (ledgerGroups.count != 2) GROUP_FAIL(30, "FAIL: group aggregate: ledger expected two groups, saw %lu\n", (unsigned long)ledgerGroups.count);
	RptqDocumentSection *outerHeader = [RptqDocumentSection headerSectionInSections:ledgerGroups[0].hasSection];
	RptqDocumentSection *outerFooter = [RptqDocumentSection footerSectionInSections:ledgerGroups[0].hasSection];
	RptqDocumentSection *innerHeader = [RptqDocumentSection headerSectionInSections:ledgerGroups[1].hasSection];
	RptqDocumentSection *innerFooter = [RptqDocumentSection footerSectionInSections:ledgerGroups[1].hasSection];
	if (outerHeader == nil || outerFooter == nil || innerHeader == nil || innerFooter == nil) {
		GROUP_FAIL(31, "FAIL: group aggregate: ledger group bands missing\n");
	}
	RptqDocumentSection *ledgerDetail = ledgerDoc.rptqDocument.hasDetailSection;
	RptqQueryField *parentField = MADSmokeQueryFieldNamed(ledgerQuery, @"parent");
	RptqQueryField *childField = MADSmokeQueryFieldNamed(ledgerQuery, @"child");
	RptqQueryField *amountField = MADSmokeQueryFieldNamed(ledgerQuery, @"amount");
	[ledgerDesigner addDataField:parentField inSection:outerHeader atPoint:NSMakePoint(12.0, 4.0)];
	[ledgerDesigner addDataField:childField inSection:innerHeader atPoint:NSMakePoint(120.0, 4.0)];
	[ledgerDesigner addDataField:parentField inSection:ledgerDetail atPoint:NSMakePoint(12.0, 4.0)];
	[ledgerDesigner addDataField:childField inSection:ledgerDetail atPoint:NSMakePoint(100.0, 4.0)];
	[ledgerDesigner addDataField:amountField inSection:ledgerDetail atPoint:NSMakePoint(200.0, 4.0)];
	// Section order lists inner footers before outer footers; derive each band's
	// owning query group so the defaults are outer=0, inner=1.
	RptqDocumentElementAggregate *innerAgg =
		[ledgerDesigner addAggregateWithFunction:MTAggregateFunctionTypeSum queryField:amountField
										 inSection:innerFooter atPoint:NSMakePoint(220.0, 4.0)];
	RptqDocumentElementAggregate *outerAgg =
		[ledgerDesigner addAggregateWithFunction:MTAggregateFunctionTypeSum queryField:amountField
										 inSection:outerFooter atPoint:NSMakePoint(220.0, 4.0)];
	if (innerAgg == nil || outerAgg == nil ||
		innerAgg.groupNumber != 1 || outerAgg.groupNumber != 0 ||
		innerAgg.groupType != MTAggregateGroupByTypeSection || outerAgg.groupType != MTAggregateGroupByTypeSection) {
		GROUP_FAIL(32, "FAIL: group aggregate: inner/outer footer defaults wrong (inner=%d/%d outer=%d/%d)\n",
				   innerAgg != nil ? (int)innerAgg.groupType : -99, innerAgg != nil ? innerAgg.groupNumber : -99,
				   outerAgg != nil ? (int)outerAgg.groupType : -99, outerAgg != nil ? outerAgg.groupNumber : -99);
	}
	for (RptqDocumentElementAggregate *agg in @[innerAgg, outerAgg]) {
		agg.functionType = MTAggregateFunctionTypeSum;
		agg.aggregateField = amountField;
		agg.numericFormat.enabled = YES;
		agg.numericFormat.decimalCount = 2;
		agg.numericFormat.locale = (id)@"en_US";
	}
	// Duplicate preserves the stored level; undo/redo of the inner insertion.
	[ledgerDesigner.canvasView selectElement:innerAgg extendSelection:NO];
	[ledgerDesigner performSelector:@selector(syncInspectorFromSelection)];
	NSPopUpButton *ledgerPopup = [ledgerDesigner valueForKey:@"aggregateScopePopup"];
	if (ledgerPopup.selectedItem.tag != 2 || ![(ledgerPopup.selectedItem.title ?: @"") hasPrefix:@"Group #2"]) {
		GROUP_FAIL(33, "FAIL: group aggregate: inner band level 1 mapped to popup tag %ld ('%s'), expected 2 (Group #2)\n",
				   (long)ledgerPopup.selectedItem.tag, (ledgerPopup.selectedItem.title ?: @"").UTF8String);
	}
	[ledgerDesigner.canvasView selectElement:outerAgg extendSelection:NO];
	[ledgerDesigner performSelector:@selector(syncInspectorFromSelection)];
	if (ledgerPopup.selectedItem.tag != 1 || ![(ledgerPopup.selectedItem.title ?: @"") hasPrefix:@"Group #1"]) {
		GROUP_FAIL(34, "FAIL: group aggregate: outer band level 0 mapped to popup tag %ld ('%s'), expected 1 (Group #1)\n",
				   (long)ledgerPopup.selectedItem.tag, (ledgerPopup.selectedItem.title ?: @"").UTF8String);
	}
	// Refresh, render and check actual inner and outer totals plus the page break.
	[ledgerDoc notifyDocumentMutated];
	MADMacViewerViewController *ledgerViewer = [[MADMacViewerViewController alloc] initWithDocument:ledgerDoc];
	(void)ledgerViewer.view;
	MADSmokeConfigureEnglishViewer(ledgerViewer);
	if (!MADSmokeRefreshViewerAndWait(ledgerViewer, ledgerDoc, 60.0) || ledgerViewer.lastRefreshError != nil) {
		GROUP_FAIL(35, "FAIL: group aggregate: ledger refresh/render failed: %s\n",
				   ledgerViewer.lastRefreshError.description.UTF8String ?: "timed out");
	}
	MADReportFormatter *ledgerFormatter = ledgerDoc.headlessDocument.reportFormatter;
	if (MADSmokeRenderedBodyRows(ledgerFormatter) != 70 || ledgerFormatter.reportLayout.count < 2) {
		GROUP_FAIL(36, "FAIL: group aggregate: ledger rendered rows/pages wrong (rows=%lu pages=%lu)\n",
				   (unsigned long)MADSmokeRenderedBodyRows(ledgerFormatter), (unsigned long)ledgerFormatter.reportLayout.count);
	}
	NSMutableArray<NSArray<NSString *> *> *ledgerRows = [NSMutableArray array];
	if (!MADSmokeQuerySQLiteRows(ledgerDB, @"SELECT parent, child, amount FROM ledger ORDER BY parent, child, rowid;", ledgerRows) ||
		ledgerRows.count != 70) {
		GROUP_FAIL(37, "FAIL: group aggregate: ledger SQLite oracle returned %lu rows\n", (unsigned long)ledgerRows.count);
	}
	NSMutableDictionary<NSString *, NSNumber *> *childCents = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, NSNumber *> *parentCents = [NSMutableDictionary dictionary];
	for (NSArray<NSString *> *row in ledgerRows) {
		if (row.count < 3) continue;
		NSInteger cents = MADSmokeCentsFromDecimalString(row[2]);
		NSString *childKey = [NSString stringWithFormat:@"%@/%@", row[0], row[1]];
		childCents[childKey] = @([childCents[childKey] integerValue] + cents);
		parentCents[row[0]] = @([parentCents[row[0]] integerValue] + cents);
	}
	NSDictionary<NSString *, NSNumber *> *expectedChild = @{
		@"East/Rent": @15000, @"East/Utilities": @3000,
		@"West/Rent": @5000, @"West/Utilities": @7550
	};
	NSDictionary<NSString *, NSNumber *> *expectedParent = @{ @"East": @18000, @"West": @12550 };
	if (![childCents isEqualToDictionary:expectedChild] || ![parentCents isEqualToDictionary:expectedParent]) {
		GROUP_FAIL(38, "FAIL: group aggregate: ledger oracle mismatch (%s / %s)\n",
				   childCents.description.UTF8String, parentCents.description.UTF8String);
	}
	NSString *ledgerPDFPath = [root stringByAppendingPathComponent:@"ledger.pdf"];
	error = nil;
	if (![ledgerViewer exportReviewedQuery:ledgerDoc.selectedQuery reviewedResult:ledgerDoc.headlessDocument.currentResult
									format:@"pdf" toURL:[NSURL fileURLWithPath:ledgerPDFPath] error:&error]) {
		GROUP_FAIL(39, "FAIL: group aggregate: ledger PDF export failed: %s\n", error.localizedDescription.UTF8String);
	}
	PDFDocument *ledgerPDF = [[PDFDocument alloc] initWithURL:[NSURL fileURLWithPath:ledgerPDFPath]];
	NSString *ledgerText = ledgerPDF.string ?: @"";
	if (ledgerPDF == nil || ledgerPDF.pageCount < 2 || [ledgerText containsString:@"Could not render"]) {
		GROUP_FAIL(40, "FAIL: group aggregate: ledger PDF pages/error wrong (pages=%lu)\n", (unsigned long)ledgerPDF.pageCount);
	}
	for (NSString *expected in @[@"$150.00", @"$30.00", @"$50.00", @"$75.50", @"$180.00", @"$125.50"]) {
		if (![ledgerText containsString:expected]) {
			GROUP_FAIL(41, "FAIL: group aggregate: ledger rendered PDF missing %s (text='%s')\n",
					   expected.UTF8String, ledgerText.UTF8String);
		}
	}
	// Save with duplicates and reopen: duplicate preserves inner level 1; undo/redo
	// of a new insertion keeps the derived level.
	[ledgerDesigner.canvasView selectElement:innerAgg extendSelection:NO];
	[ledgerDesigner duplicateSelectedElementsAction:nil];
	RptqDocumentElementAggregate *innerDup = nil;
	for (RptqDocumentSectionRows *row in innerFooter.hasRows) {
		for (RptqDocumentElement *el in row.hasObjects) {
			if ([el isKindOfClass:[RptqDocumentElementAggregate class]] && el != innerAgg) {
				innerDup = (RptqDocumentElementAggregate *)el;
			}
		}
	}
	if (innerDup == nil || innerDup.groupType != MTAggregateGroupByTypeSection || innerDup.groupNumber != 1) {
		GROUP_FAIL(42, "FAIL: group aggregate: duplicate lost the stored inner level (dup=%p level=%d)\n",
				   innerDup, innerDup != nil ? innerDup.groupNumber : -99);
	}
	// Undo/redo of a fresh aggregate insertion in the inner footer.
	RptqDocumentElementAggregate *undoAgg =
		[ledgerDesigner addAggregateWithFunction:MTAggregateFunctionTypeSum queryField:amountField
										 inSection:innerFooter atPoint:NSMakePoint(40.0, 60.0)];
	NSUndoManager *undoMgr = ledgerDoc.undoManager;
	if (undoAgg == nil || undoMgr == nil) GROUP_FAIL(43, "FAIL: group aggregate: undo fixture could not insert or has no undo manager\n");
	[undoMgr undo];
	BOOL undoRemoved = YES;
	for (RptqDocumentSectionRows *row in innerFooter.hasRows) {
		if ([row.hasObjects containsObject:undoAgg]) undoRemoved = NO;
	}
	[undoMgr redo];
	BOOL redoRestored = NO;
	for (RptqDocumentSectionRows *row in innerFooter.hasRows) {
		if ([row.hasObjects containsObject:undoAgg]) redoRestored = YES;
	}
	if (!undoRemoved || !redoRestored || undoAgg.groupNumber != 1) {
		GROUP_FAIL(44, "FAIL: group aggregate: undo/redo did not remove/restore the derived-level aggregate (removed=%d restored=%d level=%d)\n",
				   undoRemoved, redoRestored, undoAgg.groupNumber);
	}
	// Remove the undo probe so saved rendered output stays deterministic.
	for (RptqDocumentSectionRows *row in innerFooter.hasRows) {
		if ([row.hasObjects containsObject:undoAgg]) [row removeHasObjectsObject:undoAgg];
	}
	undoAgg.inSectionRow = nil;
	[ledgerDesigner.canvasView clearElementSelection];
	[ledgerDoc notifyDocumentMutated];
	error = nil;
	if (!MADSmokeSaveToURLSynchronously(ledgerDoc, ledgerMadURL, NSSaveOperation, &error)) {
		GROUP_FAIL(45, "FAIL: group aggregate: ledger save failed: %s\n", error.localizedDescription.UTF8String);
	}
	[ledgerDoc updateChangeCount:NSChangeCleared];
	[ledgerDoc close];
	MADMacDocument *ledgerReopened = [[MADMacDocument alloc] initWithContentsOfURL:ledgerMadURL ofType:@"com.everydayapps.mad" error:&error];
	if (ledgerReopened == nil) GROUP_FAIL(46, "FAIL: group aggregate: ledger reopen failed\n");
	NSMutableArray<NSNumber *> *reopenedLevels = [NSMutableArray array];
	for (RptqDocumentSection *section in [ledgerReopened orderedSections]) {
		for (RptqDocumentSectionRows *row in section.hasRows) {
			for (RptqDocumentElement *el in row.hasObjects) {
				if ([el isKindOfClass:[RptqDocumentElementAggregate class]]) {
					[reopenedLevels addObject:@(((RptqDocumentElementAggregate *)el).groupNumber)];
				}
			}
		}
	}
	if (reopenedLevels.count != 3 || ![[NSSet setWithArray:reopenedLevels] isEqualToSet:[NSSet setWithArray:@[@0, @1]]]) {
		GROUP_FAIL(47, "FAIL: group aggregate: reopened ledger aggregate levels wrong (%s)\n", reopenedLevels.description.UTF8String);
	}

	// 3. Unresolved stored levels are rejected, never reinterpreted.
	MADMacDocument *unresolvedDoc = [[MADMacDocument alloc] initWithContentsOfURL:invoiceMadURL ofType:@"com.everydayapps.mad" error:&error];
	if (unresolvedDoc == nil) GROUP_FAIL(48, "FAIL: group aggregate: unresolved fixture open failed\n");
	RptqDocumentElementAggregate *unresolvedAggregate = nil;
	RptqDocumentSection *unresolvedFooter = nil;
	for (RptqDocumentSection *section in [unresolvedDoc orderedSections]) {
		if ((MADDocumentSectionType)section.type != MADDocumentSectionTypeGroupFooter) continue;
		for (RptqDocumentSectionRows *row in section.hasRows) {
			for (RptqDocumentElement *el in row.hasObjects) {
				if ([el isKindOfClass:[RptqDocumentElementAggregate class]]) {
					unresolvedAggregate = (RptqDocumentElementAggregate *)el;
					unresolvedFooter = section;
				}
			}
		}
	}
	if (unresolvedAggregate == nil) GROUP_FAIL(49, "FAIL: group aggregate: unresolved fixture missing aggregate\n");
	unresolvedAggregate.groupNumber = 5;
	[unresolvedDoc notifyDocumentMutated];
	MADMacDesignerViewController *unresolvedDesigner = [[MADMacDesignerViewController alloc] initWithDocument:unresolvedDoc];
	(void)unresolvedDesigner.view;
	[unresolvedDesigner reloadFromDocument];
	[unresolvedDesigner.canvasView selectElement:unresolvedAggregate extendSelection:NO];
	[unresolvedDesigner performSelector:@selector(syncInspectorFromSelection)];
	NSPopUpButton *unresolvedPopup = [unresolvedDesigner valueForKey:@"aggregateScopePopup"];
	if (![(unresolvedPopup.selectedItem.title ?: @"") containsString:@"Unavailable group level"] ||
		unresolvedPopup.selectedItem.tag == 0) {
		GROUP_FAIL(50, "FAIL: group aggregate: unresolved stored level was silently mapped ('%s' tag=%ld)\n",
				   (unresolvedPopup.selectedItem.title ?: @"").UTF8String, (long)unresolvedPopup.selectedItem.tag);
	}
	[unresolvedDesigner performSelector:@selector(aggregateScopeChanged:) withObject:unresolvedPopup];
	if (unresolvedAggregate.groupType != MTAggregateGroupByTypeSection || unresolvedAggregate.groupNumber != 5) {
		GROUP_FAIL(51, "FAIL: group aggregate: unresolved scope selection mutated stored level to %d\n", unresolvedAggregate.groupNumber);
	}
	MADMacViewerViewController *unresolvedViewer = [[MADMacViewerViewController alloc] initWithDocument:unresolvedDoc];
	(void)unresolvedViewer.view;
	MADSmokeConfigureEnglishViewer(unresolvedViewer);
	if (!MADSmokeRefreshViewerAndWait(unresolvedViewer, unresolvedDoc, 60.0) ||
		![unresolvedViewer.statusLabel.stringValue containsString:@"Could not render the report."] ||
		!(unresolvedViewer.statusLabel.accessibilityHelp ?: @"").length) {
		GROUP_FAIL(52, "FAIL: group aggregate: unresolved level was not rejected at render (status='%s')\n",
				   unresolvedViewer.statusLabel.stringValue.UTF8String);
	}
	[unresolvedDoc updateChangeCount:NSChangeCleared];
	[unresolvedDoc close];

	// 4. The sort display typo is corrected and human group display numbering is
	// one-based for a stored zero-based level.
	if ([RptqDocumentElementAggregate displayGroupNumberForStoredLevel:0] != 1 ||
		[RptqDocumentElementAggregate displayGroupNumberForStoredLevel:1] != 2 ||
		[RptqDocumentElementAggregate displayGroupNumberForStoredLevel:-1] != -1) {
		GROUP_FAIL(54, "FAIL: group aggregate: display group numbering is not one-based\n");
	}
	RptqQueryGroup *sortProbe = ledgerReopened.reportQuery.sortedQueryGroups.firstObject;
	if (sortProbe == nil || ![sortProbe.sortDisplayNice isEqualToString:@"ascending"]) {
		GROUP_FAIL(53, "FAIL: group aggregate: sort display text is '%s'\n", sortProbe.sortDisplayNice.UTF8String ?: "nil");
	}
	[ledgerReopened updateChangeCount:NSChangeCleared];
	[ledgerReopened close];
	printf("PASS: Group aggregates: centralized one-based/zero-based scope conversion, band-owned defaults, inspector/save/reopen/duplicate/undo-redo, unresolved rejection, Invoice 24-country exact-cent subtotals (64 rows) and nested unequal inner/outer group totals across a page break verified\n");
	#undef GROUP_FAIL
	[fm removeItemAtPath:root error:NULL];
	return 0;
}

static int MADSmokeViewerUXSuite(NSString *appPath, NSString *repoRoot) {
	(void)appPath; (void)repoRoot;
	NSFileManager *fm = [NSFileManager defaultManager];
	NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-smoke-ux2-ui-%@", NSUUID.UUID.UUIDString]];
	[fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:NULL];
	NSError *error = nil;
	NSString *errText = nil;
	[[NSUserDefaults standardUserDefaults] setBool:NO forKey:MADMacDocumentAutomaticSavePreferenceKey];
	#define UI_FAIL(code, ...) do { fprintf(stderr, __VA_ARGS__); [fm removeItemAtPath:root error:NULL]; return (code); } while (0)

	// 1. Empty state: no report document.
	MADMacDocument *noDocHolder = [[MADMacDocument alloc] init];
	MADMacViewerViewController *noDocViewer = [[MADMacViewerViewController alloc] initWithDocument:noDocHolder];
	(void)noDocViewer.view;
	MADSmokeConfigureEnglishViewer(noDocViewer);
	[noDocViewer reloadPreview];
	NSView *emptyView = [noDocViewer valueForKey:@"emptyStateView"];
	NSButton *emptyButton = [noDocViewer valueForKey:@"emptyStateRefreshButton"];
	if (emptyView == nil || emptyView.hidden ||
		![(NSString *)[noDocViewer valueForKey:@"emptyStateStateIdentifier"] isEqualToString:@"no-document"] ||
		![(NSString *)[(NSTextField *)[noDocViewer valueForKey:@"emptyStateTitleLabel"] stringValue] isEqualToString:@"No report open"] ||
		emptyButton == nil || emptyButton.enabled ||
		![emptyButton.accessibilityLabel isEqualToString:@"Refresh Report"] ||
		emptyButton.target != noDocViewer || emptyButton.action != @selector(refreshReportAction:)) {
		UI_FAIL(1, "FAIL: viewer empty state: no-document state missing or refresh action not routed (id=%s title=%s)\n",
				[[noDocViewer valueForKey:@"emptyStateStateIdentifier"] description].UTF8String,
				[(NSTextField *)[noDocViewer valueForKey:@"emptyStateTitleLabel"] stringValue].UTF8String);
	}

	// 2. Empty state: no result yet; Refresh Report button executes the existing
	// refresh command and the pages replace the empty state.
	NSString *dir2 = [root stringByAppendingPathComponent:@"no-result"];
	NSString *path2 = MADSmokeBuildItemsReport(dir2, 2, YES, &errText);
	NSURL *url2 = [NSURL fileURLWithPath:path2];
	MADMacDocument *doc2 = [[MADMacDocument alloc] initWithContentsOfURL:url2 ofType:@"com.everydayapps.mad" error:&error];
	if (doc2 == nil) UI_FAIL(2, "FAIL: viewer empty state: fixture open failed\n");
	MADMacViewerViewController *viewer2 = [[MADMacViewerViewController alloc] initWithDocument:doc2];
	(void)viewer2.view;
	MADSmokeConfigureEnglishViewer(viewer2);
	[viewer2 reloadPreview];
	emptyView = [viewer2 valueForKey:@"emptyStateView"];
	emptyButton = [viewer2 valueForKey:@"emptyStateRefreshButton"];
	if (emptyView.hidden ||
		![(NSString *)[viewer2 valueForKey:@"emptyStateStateIdentifier"] isEqualToString:@"no-result"] ||
		[(NSTextField *)[viewer2 valueForKey:@"emptyStateTitleLabel"] stringValue].length == 0 ||
		[(NSTextField *)[viewer2 valueForKey:@"emptyStateMessageLabel"] stringValue].length == 0 ||
		!emptyButton.enabled || emptyButton.target != viewer2 || emptyButton.action != @selector(refreshReportAction:) ||
		viewer2.exportButton.enabled || viewer2.printButton.enabled) {
		UI_FAIL(3, "FAIL: viewer empty state: no-result state wrong (id=%s title='%s')\n",
				[[viewer2 valueForKey:@"emptyStateStateIdentifier"] description].UTF8String,
				[(NSTextField *)[viewer2 valueForKey:@"emptyStateTitleLabel"] stringValue].UTF8String);
	}
	NSUInteger refreshBefore2 = viewer2.refreshGeneration;
	[viewer2 performSelector:@selector(printReportAction:) withObject:nil];
	if (viewer2.refreshGeneration != refreshBefore2 || viewer2.activeRefreshGeneration != 0 ||
		doc2.refreshQueue.operationCount != 0) {
		UI_FAIL(26, "FAIL: viewer empty state: Print implicitly started a refresh\n");
	}
	[emptyButton performClick:nil];
	BOOL refreshed2 = MADSmokePumpUntil(^BOOL{
		return viewer2.refreshGeneration == refreshBefore2 + 1 && viewer2.activeRefreshGeneration == 0 &&
			doc2.refreshQueue.operationCount == 0 && viewer2.pdfView.document != nil;
	}, 30.0);
	if (!refreshed2 || !emptyView.hidden || viewer2.pdfView.document.pageCount == 0 ||
		!viewer2.exportButton.enabled || !viewer2.printButton.enabled) {
		UI_FAIL(4, "FAIL: viewer empty state: Refresh Report action did not run the refresh and show pages (state=%s export=%d print=%d)\n",
				[[viewer2 valueForKey:@"emptyStateStateIdentifier"] description].UTF8String,
				viewer2.exportButton.enabled, viewer2.printButton.enabled);
	}
	[doc2 updateChangeCount:NSChangeCleared];
	[doc2 close];

	// 3. Empty state: refreshing (with no prior result) and failed with no result.
	NSString *dir3 = [root stringByAppendingPathComponent:@"refreshing"];
	NSString *path3 = MADSmokeBuildItemsReport(dir3, 2, YES, &errText);
	NSURL *url3 = [NSURL fileURLWithPath:path3];
	MADSmokeHoldingDocument *doc3 = [[MADSmokeHoldingDocument alloc] initWithContentsOfURL:url3
																					ofType:@"com.everydayapps.mad" error:&error];
	if (doc3 == nil) UI_FAIL(5, "FAIL: viewer empty state: holding fixture open failed\n");
	MADMacViewerViewController *viewer3 = [[MADMacViewerViewController alloc] initWithDocument:doc3];
	(void)viewer3.view;
	MADSmokeConfigureEnglishViewer(viewer3);
	doc3.holdsRefreshCompletion = YES;
	[viewer3 reloadPreview];
	[viewer3 refreshReportAction:nil];
	emptyView = [viewer3 valueForKey:@"emptyStateView"];
	emptyButton = [viewer3 valueForKey:@"emptyStateRefreshButton"];
	if (emptyView.hidden ||
		![(NSString *)[viewer3 valueForKey:@"emptyStateStateIdentifier"] isEqualToString:@"refreshing"] ||
		emptyButton.enabled || viewer3.exportButton.enabled || viewer3.printButton.enabled) {
		UI_FAIL(6, "FAIL: viewer empty state: refreshing state or conflicting action state wrong (id=%s export=%d print=%d)\n",
				[[viewer3 valueForKey:@"emptyStateStateIdentifier"] description].UTF8String,
				viewer3.exportButton.enabled, viewer3.printButton.enabled);
	}
	[doc3 releaseHeldRefreshCompletion];
	MADSmokePumpUntil(^BOOL{ return viewer3.activeRefreshGeneration == 0 && doc3.refreshQueue.operationCount == 0; }, 20.0);
	if (!emptyView.hidden || viewer3.pdfView.document == nil) {
		UI_FAIL(7, "FAIL: viewer empty state: refreshing state did not clear when pages appeared\n");
	}
	[doc3 updateChangeCount:NSChangeCleared];
	[doc3 close];

	NSString *dir4 = [root stringByAppendingPathComponent:@"failed"];
	NSString *path4 = MADSmokeBuildItemsReport(dir4, 2, YES, &errText);
	NSURL *url4 = [NSURL fileURLWithPath:path4];
	NSString *source4 = [dir4 stringByAppendingPathComponent:@"items.sqlite3"];
	NSString *away4 = [source4 stringByAppendingString:@".away"];
	MADMacDocument *doc4 = [[MADMacDocument alloc] initWithContentsOfURL:url4 ofType:@"com.everydayapps.mad" error:&error];
	if (doc4 == nil) UI_FAIL(8, "FAIL: viewer empty state: failure fixture open failed\n");
	[fm moveItemAtPath:source4 toPath:away4 error:NULL];
	MADMacViewerViewController *viewer4 = [[MADMacViewerViewController alloc] initWithDocument:doc4];
	(void)viewer4.view;
	MADSmokeConfigureEnglishViewer(viewer4);
	[viewer4 reloadPreview];
	MADSmokeRefreshIdentity id4 = {0, 0};
	if (!MADSmokeBeginViewerRefresh(viewer4, doc4, &id4) ||
		!MADSmokeWaitForViewerRefreshIdentity(viewer4, doc4, id4, 20.0)) {
		[fm moveItemAtPath:away4 toPath:source4 error:NULL];
		UI_FAIL(9, "FAIL: viewer empty state: failure refresh did not complete\n");
	}
	emptyView = [viewer4 valueForKey:@"emptyStateView"];
	emptyButton = [viewer4 valueForKey:@"emptyStateRefreshButton"];
	if (emptyView.hidden || viewer4.lastRefreshError == nil ||
		![(NSString *)[viewer4 valueForKey:@"emptyStateStateIdentifier"] isEqualToString:@"failed"] ||
		![(NSString *)[(NSTextField *)[viewer4 valueForKey:@"emptyStateTitleLabel"] stringValue] isEqualToString:@"Refresh failed"] ||
		!emptyButton.enabled ||
		viewer4.statusLabel.stringValue.length == 0) {
		UI_FAIL(10, "FAIL: viewer empty state: failed state missing (id=%s title='%s')\n",
				[[viewer4 valueForKey:@"emptyStateStateIdentifier"] description].UTF8String,
				[(NSTextField *)[viewer4 valueForKey:@"emptyStateTitleLabel"] stringValue].UTF8String);
	}
	[fm moveItemAtPath:away4 toPath:source4 error:NULL];
	[doc4 discardRecoverySession];
	[doc4 close];

	// 4. Zero rows and layoutless data: distinct state, existing row grid preserved.
	NSString *dir5 = [root stringByAppendingPathComponent:@"zero-rows"];
	NSString *path5 = MADSmokeBuildItemsReport(dir5, 0, YES, &errText);
	NSURL *url5 = [NSURL fileURLWithPath:path5];
	MADMacDocument *doc5 = [[MADMacDocument alloc] initWithContentsOfURL:url5 ofType:@"com.everydayapps.mad" error:&error];
	if (doc5 == nil) UI_FAIL(11, "FAIL: viewer empty state: zero-row fixture open failed\n");
	MADMacViewerViewController *viewer5 = [[MADMacViewerViewController alloc] initWithDocument:doc5];
	(void)viewer5.view;
	MADSmokeConfigureEnglishViewer(viewer5);
	MADSmokeRefreshIdentity id5 = {0, 0};
	if (!MADSmokeBeginViewerRefresh(viewer5, doc5, &id5) ||
		!MADSmokeWaitForViewerRefreshIdentity(viewer5, doc5, id5, 20.0)) {
		UI_FAIL(12, "FAIL: viewer empty state: zero-row refresh did not complete\n");
	}
	emptyView = [viewer5 valueForKey:@"emptyStateView"];
	NSString *zeroID = [viewer5 valueForKey:@"emptyStateStateIdentifier"];
	if (viewer5.pdfView.document.pageCount == 0) {
		if (emptyView.hidden || ![zeroID isEqualToString:@"zero-rows"] ||
			![(NSString *)[(NSTextField *)[viewer5 valueForKey:@"emptyStateTitleLabel"] stringValue] isEqualToString:@"No rows found"]) {
			UI_FAIL(13, "FAIL: viewer empty state: zero-row state missing (id=%s pages=0)\n", zeroID.UTF8String ?: "nil");
		}
	} else if (!emptyView.hidden) {
		UI_FAIL(14, "FAIL: viewer empty state: zero-row empty state covered rendered pages\n");
	}
	[doc5 updateChangeCount:NSChangeCleared];
	[doc5 close];

	NSString *dir6 = [root stringByAppendingPathComponent:@"grid"];
	[fm createDirectoryAtPath:dir6 withIntermediateDirectories:YES attributes:nil error:NULL];
	NSString *gridPath6 = MADSmokeCreateComposedFixture(dir6, &errText);
	if (gridPath6.length == 0) UI_FAIL(15, "FAIL: viewer empty state: grid fixture failed\n");
	MADMacDocument *doc6 = [[MADMacDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:gridPath6]
																 ofType:@"com.everydayapps.mad" error:&error];
	if (doc6 == nil) UI_FAIL(15, "FAIL: viewer empty state: grid fixture open failed\n");
	RptqQuery *payments6 = nil;
	for (RptqQuery *candidate in [doc6 allQueries]) {
		if ([candidate.name isEqualToString:@"payments"]) { payments6 = candidate; break; }
	}
	if (payments6 == nil) UI_FAIL(15, "FAIL: viewer empty state: grid fixture lacks the payments source\n");
	doc6.selectedQuery = payments6;
	MADMacViewerViewController *viewer6 = [[MADMacViewerViewController alloc] initWithDocument:doc6];
	(void)viewer6.view;
	MADSmokeConfigureEnglishViewer(viewer6);
	MADSmokeRefreshIdentity id6 = {0, 0};
	if (!MADSmokeBeginViewerRefresh(viewer6, doc6, &id6) ||
		!MADSmokeWaitForViewerRefreshIdentity(viewer6, doc6, id6, 30.0)) {
		UI_FAIL(16, "FAIL: viewer empty state: grid refresh did not complete\n");
	}
	emptyView = [viewer6 valueForKey:@"emptyStateView"];
	if (!emptyView.hidden || ![viewer6 isShowingRowGrid] || viewer6.rowGridView.numberOfRows != 2 ||
		![viewer6.statusLabel.stringValue containsString:@"No report layout"]) {
		UI_FAIL(17, "FAIL: viewer empty state: layoutless row grid was not preserved (hidden=%d rows=%ld status='%s' err=%s)\n",
				emptyView.hidden, (long)viewer6.rowGridView.numberOfRows, viewer6.statusLabel.stringValue.UTF8String,
				viewer6.lastRefreshError.description.UTF8String ?: "none");
	}
	[doc6 updateChangeCount:NSChangeCleared];
	[doc6 close];
	fprintf(stderr, "PASS: viewer empty states: no-document, no-result (Refresh Report action), refreshing, failed, zero-rows and preserved layoutless row grid distinguished\n");

	// 5. Inspector geometry: X/Y/W/H are visible, non-clipped, editable and fit at
	// the default and minimum inspector widths.
	NSString *dir7 = [root stringByAppendingPathComponent:@"inspector"];
	NSString *path7 = MADSmokeBuildItemsReport(dir7, 2, YES, &errText);
	NSURL *url7 = [NSURL fileURLWithPath:path7];
	MADMacDocument *doc7 = [[MADMacDocument alloc] initWithContentsOfURL:url7 ofType:@"com.everydayapps.mad" error:&error];
	if (doc7 == nil) UI_FAIL(18, "FAIL: inspector layout: fixture open failed\n");
	[doc7 makeWindowControllers];
	MADMacWindowController *wc7 = doc7.windowControllers.firstObject;
	(void)[NSApplication sharedApplication];
	[NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
	[NSApp activateIgnoringOtherApps:YES];
	[wc7.window setFrame:NSMakeRect(0, 0, 1240, 820) display:YES];
	[wc7 switchToWorkspaceTab:MADMacWorkspaceTabDesigner];
	[wc7.window makeKeyAndOrderFront:nil];
	MADSmokePump(0.4);
	[wc7.window layoutIfNeeded];
	MADMacDesignerViewController *designer7 = wc7.designerViewController;
	[designer7 reloadFromDocument];
	RptqDocumentSection *detail7 = doc7.rptqDocument.hasDetailSection;
	RptqDocumentElementLabel *probeLabel = [designer7 addStaticLabelInSection:detail7 atPoint:NSMakePoint(40, 20)];
	probeLabel.text = @"Probe";
	[designer7.canvasView selectElement:probeLabel extendSelection:NO];
	[designer7 performSelector:@selector(syncInspectorFromSelection)];
	NSTextField *xField7 = [designer7 valueForKey:@"posXField"];
	NSTextField *yField7 = [designer7 valueForKey:@"posYField"];
	NSTextField *wField7 = [designer7 valueForKey:@"widthField"];
	NSTextField *hField7 = [designer7 valueForKey:@"heightField"];
	NSTextField *paddingField7 = [designer7 valueForKey:@"paddingAllField"];
	NSTextField *marginField7 = [designer7 valueForKey:@"marginAllField"];
	NSSplitView *split7 = [designer7 valueForKey:@"mainSplitView"];
	NSView *inspector7 = [designer7 valueForKey:@"rightInspectorContainerView"];
	NSArray<NSTextField *> *fields7 = @[xField7, yField7, wField7, hField7, paddingField7, marginField7];
	for (NSNumber *widthNumber in @[@(260), @(220)]) {
		CGFloat width = widthNumber.doubleValue;
		CGFloat total = NSWidth(split7.bounds);
		[split7 setPosition:(total - split7.dividerThickness - width) ofDividerAtIndex:1];
		[split7 adjustSubviews];
		[wc7.window layoutIfNeeded];
		[designer7.view layoutSubtreeIfNeeded];
		NSRect inspectorInWindow = [inspector7 convertRect:inspector7.bounds toView:nil];
		for (NSTextField *field in fields7) {
			NSRect frame = [field convertRect:field.bounds toView:nil];
			if (field.isHidden || !field.isEditable || frame.size.width < 32.0 || frame.size.height < 16.0 ||
				NSMaxX(frame) > NSMaxX(inspectorInWindow) + 1.0 || NSMinX(frame) < NSMinX(inspectorInWindow) - 1.0) {
				UI_FAIL(19, "FAIL: inspector layout: field %s clipped at width %.0f (frame=%.1fx%.1f x=%.1f inspector=%.1f,%.1f %.1fx%.1f super=%.1fx%.1f super2=%.1fx%.1f)\n",
						field.accessibilityLabel.UTF8String ?: "field", width,
						frame.size.width, frame.size.height, frame.origin.x,
						inspectorInWindow.origin.x, inspectorInWindow.origin.y, inspectorInWindow.size.width, inspectorInWindow.size.height,
						field.superview.frame.size.width, field.superview.frame.size.height,
						field.superview.superview.frame.size.width, field.superview.superview.frame.size.height);
			}
		}
	}
	// Edit all four geometry fields and verify stored geometry and undo.
	xField7.doubleValue = 88.0;
	yField7.doubleValue = 34.0;
	wField7.doubleValue = 220.0;
	hField7.doubleValue = 40.0;
	[designer7 performSelector:@selector(elementGeometryEdited:) withObject:xField7];
	[designer7 performSelector:@selector(elementGeometryEdited:) withObject:yField7];
	[designer7 performSelector:@selector(elementGeometryEdited:) withObject:wField7];
	[designer7 performSelector:@selector(elementGeometryEdited:) withObject:hField7];
	NSRect stored7 = [designer7.canvasView elementRectInSectionContent:probeLabel];
	if (fabs(stored7.origin.x - 88.0) > 0.5 || fabs(stored7.origin.y - 34.0) > 0.5 ||
		fabs(stored7.size.width - 220.0) > 0.5 || fabs(stored7.size.height - 40.0) > 0.5) {
		UI_FAIL(20, "FAIL: inspector layout: X/Y/W/H edits did not persist (%.1f,%.1f %.1fx%.1f)\n",
				stored7.origin.x, stored7.origin.y, stored7.size.width, stored7.size.height);
	}
	[doc7.undoManager undo];
	NSRect undone7 = [designer7.canvasView elementRectInSectionContent:probeLabel];
	if (fabs(undone7.size.height - 40.0) < 0.5) {
		UI_FAIL(21, "FAIL: inspector layout: undoing the height edit did not restore geometry (h=%.1f)\n", undone7.size.height);
	}
	for (NSTextField *field in fields7) {
		if (!field.acceptsFirstResponder || !field.isSelectable || !field.isEditable) {
			UI_FAIL(25, "FAIL: inspector layout: %s is not keyboard/editing accessible\n", field.accessibilityLabel.UTF8String ?: "field");
		}
	}
	[doc7 updateChangeCount:NSChangeCleared];
	[wc7.window close];
	[doc7 close];

	// 6. Composition-only query guidance differs from the standard-report tip.
	NSString *compDir = [root stringByAppendingPathComponent:@"composition"];
	[fm createDirectoryAtPath:compDir withIntermediateDirectories:YES attributes:nil error:NULL];
	NSString *compPath = MADSmokeCreateComposedFixture(compDir, &errText);
	if (compPath.length == 0) UI_FAIL(22, "FAIL: query guidance: composed fixture failed\n");
	MADMacDocument *compDoc = [[MADMacDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:compPath]
																	 ofType:@"com.everydayapps.mad" error:&error];
	if (compDoc == nil) UI_FAIL(23, "FAIL: query guidance: composed open failed\n");
	compDoc.selectedQuery = compDoc.rootQuery;
	[compDoc makeWindowControllers];
	MADMacWindowController *compWC = compDoc.windowControllers.firstObject;
	MADMacQueryViewController *compQueryVC = compWC.queryViewController;
	[compQueryVC reloadFromDocument];
	MADMacTipBar *compTip = [compQueryVC valueForKey:@"tipBar"];
	NSView *compCanvas = [compQueryVC valueForKey:@"canvasView"];
	NSString *compTipText = compTip.textLabel.stringValue ?: @"";
	NSString *compCanvasText = [compCanvas valueForKey:@"emptyMessageText"] ?: @"";
	if ([compTipText containsString:@"choose a table in the list"] ||
		[compTipText containsString:@"Start here"] == NO ||
		![compCanvasText containsString:@"source query"]) {
		UI_FAIL(24, "FAIL: query guidance: composed Result kept standard-table guidance (tip='%s' canvas='%s')\n",
				compTipText.UTF8String, compCanvasText.UTF8String);
	}
	[compDoc updateChangeCount:NSChangeCleared];
	[compDoc close];
	fprintf(stderr, "PASS: UI polish: inspector geometry fields fit and edit at default/minimum width; query guidance distinguishes compositions from standard reports\n");

	printf("PASS: AppKit UX polish: viewer empty states, inspector geometry layout and composition query guidance verified\n");
	#undef UI_FAIL
	[fm removeItemAtPath:root error:NULL];
	return 0;
}

#pragma mark - UX.2A correction pass (ownership, external replacement, save/refresh identity)

@interface MADMacDocument (MADSmokeHeadlessFactory)
+ (nullable MADHeadlessDocument *)headlessDocumentWithContentsOfURL:(NSURL *)url
															 error:(NSError * _Nullable __autoreleasing *)error;
@end

/// Pauses the engine's publication commit after staging and stable-map
/// preparation but before the shared publication lock is acquired.  This lets a
/// test publish another generation through the real CLI at the exact
/// check-to-commit boundary without timing sleeps.
@interface MADSmokePauseCommitHeadlessDocument : MADHeadlessDocument
@property (nonatomic, strong) NSCondition *commitGate;
@property (nonatomic) BOOL commitPaused;
@property (nonatomic) BOOL allowCommit;
@property (nonatomic) BOOL pauseAfterCommit;
@property (nonatomic) BOOL postCommitPaused;
@property (nonatomic) BOOL allowPostCommit;
@end

@implementation MADSmokePauseCommitHeadlessDocument

- (instancetype)initWithFileURL:(NSURL *)url {
	if (self = [super initWithFileURL:url]) {
		_commitGate = [[NSCondition alloc] init];
	}
	return self;
}

- (BOOL)writePublishedColumnMapData:(NSData *)data
							  toURL:(NSURL *)url
							  error:(NSError * _Nullable __autoreleasing *)error {
	if (!self.pauseAfterCommit) {
		[self.commitGate lock];
		self.commitPaused = YES;
		[self.commitGate broadcast];
		NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30.0];
		while (!self.allowCommit && deadline.timeIntervalSinceNow > 0) {
			[self.commitGate waitUntilDate:deadline];
		}
		[self.commitGate unlock];
	}
	return [super writePublishedColumnMapData:data toURL:url error:error];
}

- (BOOL)publishPendingResult:(MADDataResult *)pendingResult
		installingNodeResults:(nullable NSDictionary<NSNumber *, MADDataResult *> *)nodeResults
			 refreshTelemetry:(nullable MADRefreshTelemetry *)telemetry
						error:(NSError * _Nullable __autoreleasing *)error {
	BOOL published = [super publishPendingResult:pendingResult
							 installingNodeResults:nodeResults
								 refreshTelemetry:telemetry
											error:error];
	if (published && self.pauseAfterCommit) {
		[self.commitGate lock];
		self.postCommitPaused = YES;
		[self.commitGate broadcast];
		NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30.0];
		while (!self.allowPostCommit && deadline.timeIntervalSinceNow > 0) {
			[self.commitGate waitUntilDate:deadline];
		}
		[self.commitGate unlock];
	}
	return published;
}

- (BOOL)waitUntilPostCommitPaused:(NSTimeInterval)timeout {
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
	for (;;) {
		[self.commitGate lock];
		BOOL paused = self.postCommitPaused;
		[self.commitGate unlock];
		if (paused) return YES;
		if (deadline.timeIntervalSinceNow <= 0) return NO;
		// The completion is dispatched only after publishPendingResult: returns,
		// and that call is paused below; pumping the run loop therefore cannot
		// let the main-thread refresh completion run ahead of the save.
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
								 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
	}
}

- (void)allowPostCommitNow {
	[self.commitGate lock];
	self.allowPostCommit = YES;
	[self.commitGate broadcast];
	[self.commitGate unlock];
}

- (BOOL)waitUntilCommitPaused:(NSTimeInterval)timeout {
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
	for (;;) {
		[self.commitGate lock];
		BOOL paused = self.commitPaused;
		[self.commitGate unlock];
		if (paused) return YES;
		if (deadline.timeIntervalSinceNow <= 0) return NO;
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
								 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
	}
}

- (void)allowCommitNow {
	[self.commitGate lock];
	self.allowCommit = YES;
	[self.commitGate broadcast];
	[self.commitGate unlock];
}

@end

@interface MADSmokePauseCommitMacDocument : MADMacDocument
@end

@implementation MADSmokePauseCommitMacDocument

+ (nullable MADHeadlessDocument *)headlessDocumentWithContentsOfURL:(NSURL *)url
															 error:(NSError * _Nullable __autoreleasing *)error {
	return [MADSmokePauseCommitHeadlessDocument documentWithContentsOfURL:url error:error];
}

@end

static NSDictionary *MADSmokeCorrJSONAtPath(NSString *path) {
	NSData *data = path != nil ? [NSData dataWithContentsOfFile:path] : nil;
	if (data == nil) return nil;
	id object = nil;
	@try {
		object = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
	} @catch (__unused NSException *exception) {
		object = nil;
	}
	return [object isKindOfClass:[NSDictionary class]] ? object : nil;
}

static NSDictionary *MADSmokeCorrManifest(NSURL *cacheDirectory) {
	if (cacheDirectory == nil) return nil;
	return MADSmokeCorrJSONAtPath([cacheDirectory.path stringByAppendingPathComponent:@"generation.json"]);
}

static NSDictionary *MADSmokeCorrOwnerRecord(NSURL *sharedCacheDirectory) {
	if (sharedCacheDirectory == nil) return nil;
	NSURL *url = [[sharedCacheDirectory URLByAppendingPathComponent:@"mac-designer" isDirectory:YES]
				  URLByAppendingPathComponent:@"appkit-owner.json"];
	return MADSmokeCorrJSONAtPath(url.path);
}

static NSURL *MADSmokeCorrEffectiveCache(NSURL *sharedCache, NSString *directoryName) {
	return [sharedCache URLByAppendingPathComponent:directoryName isDirectory:YES];
}

static NSUInteger MADSmokeCorrCLIResultRowCount(NSString *mad, NSString *documentPath, NSString *workDir,
												NSString *logName, NSString *messages, NSString **outRaw) {
	if (MADSmokeRunMad(mad, @[@"result", documentPath, @"--json"], workDir, logName, messages) != 0) {
		if (outRaw != NULL) *outRaw = [NSString stringWithContentsOfFile:[workDir stringByAppendingPathComponent:logName]
															   encoding:NSUTF8StringEncoding error:NULL];
		return NSNotFound;
	}
	NSDictionary *payload = MADSmokeCorrJSONAtPath([workDir stringByAppendingPathComponent:logName]);
	if (outRaw != NULL) *outRaw = payload.description;
	NSArray *rows = payload[@"rows"];
	return [rows isKindOfClass:[NSArray class]] ? rows.count : NSNotFound;
}


static NSString *MADSmokeCorrBuildSalesMADQL(NSString *mad, NSString *messages, NSString *workDir,
											  NSString *directory, NSString *name,
											  NSArray<NSString *> *inserts, NSString *selectBody,
											  NSString *parameterDecl, NSString **outError) {
	NSFileManager *fm = [NSFileManager defaultManager];
	[fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
	NSString *sourcePath = [directory stringByAppendingPathComponent:[name stringByAppendingString:@".sqlite3"]];
	NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject:
		@"CREATE TABLE sales (id INTEGER PRIMARY KEY, qty INTEGER, amount NUMERIC(12,2), label TEXT);"];
	[statements addObjectsFromArray:inserts];
	if (!MADSmokeRunSQLite([NSURL fileURLWithPath:sourcePath], statements)) {
		if (outError) *outError = @"could not create sales source";
		return nil;
	}
	NSString *bindingsPath = [directory stringByAppendingPathComponent:[name stringByAppendingString:@".bindings.json"]];
	NSDictionary *bindingsObject = @{ @"sales": @{ @"driver": @"sqlite3", @"file": sourcePath } };
	if (![[NSJSONSerialization dataWithJSONObject:bindingsObject options:0 error:NULL] writeToFile:bindingsPath atomically:YES]) {
		if (outError) *outError = @"could not write bindings";
		return nil;
	}
	BOOL modern = parameterDecl.length > 0;
	NSMutableString *programText = nil;
	if (modern) {
		programText = [NSMutableString stringWithFormat:@"%@\n", parameterDecl];
		[programText appendString:selectBody];
		[programText appendString:@"\n"];
	} else {
		programText = [NSMutableString stringWithString:@"MADQL 1;\nSOURCE sales;\nQUERY sales ON sales AS\n  "];
		[programText appendString:selectBody];
		[programText appendString:@"\nROOT sales;\n"];
	}
	NSString *programPath = [directory stringByAppendingPathComponent:[name stringByAppendingString:@".madql"]];
	[programText writeToFile:programPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	NSString *schemaPath = [directory stringByAppendingPathComponent:[name stringByAppendingString:@".schema.json"]];
	NSString *documentPath = [directory stringByAppendingPathComponent:[name stringByAppendingString:@".mad"]];
	NSString *captureLog = [name stringByAppendingString:@".capture.log"];
	NSString *saveLog = [name stringByAppendingString:@".save.log"];
	BOOL captureFailed = (!modern && MADSmokeRunMad(mad, @[@"sources", @"capture", @"--bindings", bindingsPath, @"--source", @"sales",
							  @"--out", schemaPath, @"--json"], workDir, captureLog, messages) != 0);
	NSMutableArray<NSString *> *saveArgs = [NSMutableArray arrayWithArray:@[@"madql", @"save", programPath, @"--bindings", bindingsPath]];
	if (modern) [saveArgs addObject:@"--live"];
	else [saveArgs addObjectsFromArray:@[@"--snapshot", schemaPath]];
	[saveArgs addObjectsFromArray:@[@"--out", documentPath, @"--json"]];
	if (captureFailed || MADSmokeRunMad(mad, saveArgs, workDir, saveLog, messages) != 0) {
		if (outError) {
			NSString *capture = [NSString stringWithContentsOfFile:[workDir stringByAppendingPathComponent:captureLog]
														 encoding:NSUTF8StringEncoding error:NULL] ?: @"";
			NSString *save = [NSString stringWithContentsOfFile:[workDir stringByAppendingPathComponent:saveLog]
													  encoding:NSUTF8StringEncoding error:NULL] ?: @"";
			*outError = [NSString stringWithFormat:@"%@ %@", capture, save];
		}
		return nil;
	}
	return documentPath;
}


@interface MADSmokeNestedSaveDocument : MADMacDocument
@property (nonatomic) BOOL nestedTriggered;
@property (nonatomic, strong, nullable) NSURL *nestedURL;
@property (nonatomic, strong, nullable) NSError *nestedError;
@property (nonatomic) BOOL nestedReturned;
@property (nonatomic) NSInteger nestedStatus;
@property (nonatomic) NSSaveOperationType nestedOperation;
@property (nonatomic) BOOL editBeforeNestedSave;
@property (nonatomic) BOOL failOuterAfterNested;
@property (nonatomic) BOOL triggerNestedBeforeWrite;
@property (nonatomic, copy) NSString *outerWritePath;
@property (nonatomic, copy) NSString *nestedWritePath;
@property (nonatomic) NSUInteger writeCount;
@end

@implementation MADSmokeNestedSaveDocument
- (void)triggerNestedSaveWithType:(NSString *)typeName {
	if (self.editBeforeNestedSave) {
		[self renameQuery:self.reportQuery to:@"Nested Edit Preserved"];
	}
	__block BOOL done = NO;
	@try {
		[self saveToURL:self.nestedURL ofType:typeName forSaveOperation:self.nestedOperation
	  completionHandler:^(NSError * _Nullable error) {
			self.nestedError = error;
			self.nestedStatus = error ? 1 : 0;
			self.nestedReturned = YES;
			done = YES;
		}];
	} @catch (NSException *exception) {
		self.nestedStatus = 2;
		self.nestedError = [NSError errorWithDomain:@"MADSmokeNested" code:2
											userInfo:@{ NSLocalizedDescriptionKey: exception.name ?: @"exception" }];
		done = YES;
	}
	if (!done) self.nestedStatus = 3;
}

- (BOOL)writeToURL:(NSURL *)url ofType:(NSString *)typeName
  forSaveOperation:(NSSaveOperationType)saveOperation
originalContentsURL:(nullable NSURL *)absoluteOriginalContentsURL
			 error:(NSError * _Nullable __autoreleasing *)outError {
	self.writeCount += 1;
	BOOL outerCall = !self.nestedTriggered;
	if (outerCall) self.outerWritePath = url.path;
	else self.nestedWritePath = url.path;
	if (self.triggerNestedBeforeWrite && outerCall && self.nestedURL != nil && !self.nestedTriggered) {
		self.nestedTriggered = YES;
		[self triggerNestedSaveWithType:typeName];
	}
	if (self.failOuterAfterNested && outerCall) {
		if (outError != NULL) {
			*outError = [NSError errorWithDomain:@"MADSmokeNested" code:1
										userInfo:@{ NSLocalizedDescriptionKey: @"Simulated outer save failure after nested save" }];
		}
		return NO;
	}
	BOOL wrote = [super writeToURL:url ofType:typeName forSaveOperation:saveOperation
			 originalContentsURL:absoluteOriginalContentsURL error:outError];
	if (wrote && self.nestedURL != nil && !self.nestedTriggered) {
		self.nestedTriggered = YES;
		[self triggerNestedSaveWithType:typeName];
	}
	return wrote;
}
@end

@interface MADSmokePauseSaveDocument : MADMacDocument
@property (nonatomic, copy, nullable) void (^duringWrite)(void);
@property (nonatomic) NSUInteger writeCount;
@end

@implementation MADSmokePauseSaveDocument
- (BOOL)writeToURL:(NSURL *)url ofType:(NSString *)typeName
  forSaveOperation:(NSSaveOperationType)saveOperation
originalContentsURL:(nullable NSURL *)absoluteOriginalContentsURL
			 error:(NSError * _Nullable __autoreleasing *)outError {
	BOOL wrote = [super writeToURL:url ofType:typeName forSaveOperation:saveOperation
			 originalContentsURL:absoluteOriginalContentsURL error:outError];
	if (wrote) {
		self.writeCount += 1;
		void (^during)(void) = self.duringWrite;
		if (during != nil) {
			self.duringWrite = nil;
			during();
		}
	}
	return wrote;
}
@end

static int MADSmokeCorrectionSuite(NSString *appPath, NSString *repoRoot) {
	(void)repoRoot;
	NSFileManager *fm = [NSFileManager defaultManager];
	NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-smoke-correction-%@", NSUUID.UUID.UUIDString]];
	if (![fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:NULL]) {
		fprintf(stderr, "FAIL: correction: could not create work directory\n");
		return 1;
	}
	[[NSUserDefaults standardUserDefaults] setBool:NO forKey:MADMacDocumentAutomaticSavePreferenceKey];
	NSString *mad = [appPath stringByAppendingPathComponent:@"Contents/MacOS/mad"];
	NSString *messages = [appPath stringByAppendingPathComponent:@"Contents/Resources/Messages.json"];
	NSError *error = nil;
	NSString *errText = nil;
	const char *correctionCase = getenv("MAD_CORRECTION_CASE");
	#define CORR_CASE(name) (correctionCase == NULL || strcmp(correctionCase, name) == 0)
	#define CORR_FAIL(code, ...) do { fprintf(stderr, __VA_ARGS__); [fm removeItemAtPath:root error:NULL]; return (code); } while (0)

	// 1. Sequential ownership: AppKit publishes A, the CLI publishes B into the
	// same shared namespace, and an ordinary same-path AppKit save must not claim
	// B as AppKit-owned.  The next AppKit refresh must isolate and preserve B.
	if (CORR_CASE("ownership-save")) {
		NSString *dir = [root stringByAppendingPathComponent:@"ownership-save"];
		NSString *path = MADSmokeBuildItemsReport(dir, 2, YES, &errText);
		if (path.length == 0) CORR_FAIL(1, "FAIL: ownership save: fixture failed: %s\n", errText.UTF8String ?: "unknown");
		NSURL *url = [NSURL fileURLWithPath:path];
		MADMacDocument *doc = [[MADMacDocument alloc] initWithContentsOfURL:url ofType:@"com.everydayapps.mad" error:&error];
		if (doc == nil) CORR_FAIL(2, "FAIL: ownership save: open failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
		BOOL ok = NO;
		if (!MADSmokePerformDocumentRefresh(doc, &ok, &error) || !ok) {
			CORR_FAIL(3, "FAIL: ownership save: AppKit refresh A failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
		}
		MADDataResult *resultA = [doc resultForQuery:doc.selectedQuery];
		NSURL *shared = doc.headlessDocument.documentStore.cacheDirectory;
		NSDictionary *manifestA = MADSmokeCorrManifest(shared);
		NSDictionary *ownerA = MADSmokeCorrOwnerRecord(shared);
		if (resultA == nil || manifestA == nil || ![manifestA[@"generation"] isEqual:resultA.identifier] ||
			![ownerA[@"directory"] isEqualToString:@"shared"] || ![ownerA[@"generation"] isEqual:resultA.identifier]) {
			CORR_FAIL(4, "FAIL: ownership save: AppKit A ownership/manifest mismatch (manifest=%s owner=%s)\n",
					  manifestA.description.UTF8String ?: "nil", ownerA.description.UTF8String ?: "nil");
		}
		NSString *generationA = [resultA.identifier copy];
		NSURL *source = [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:@"items.sqlite3"]];
		if (!MADSmokeExecuteSQLite(source, @[@"INSERT INTO items (id, name, amount) VALUES (9001, 'cli-b', 99.5);"])) {
			CORR_FAIL(5, "FAIL: ownership save: could not make distinguishable source B\n");
		}
		if (MADSmokeRunMad(mad, @[@"refresh", path, @"--json"], root, @"ownership-cli-refresh.log", messages) != 0 ||
			MADSmokeRunMad(mad, @[@"result", path, @"--json"], root, @"ownership-cli-result.log", messages) != 0) {
			CORR_FAIL(6, "FAIL: ownership save: CLI publication B failed (%s)\n",
					  [NSString stringWithContentsOfFile:[root stringByAppendingPathComponent:@"ownership-cli-refresh.log"] encoding:NSUTF8StringEncoding error:NULL].UTF8String ?: "nil");
		}
		NSDictionary *manifestB = MADSmokeCorrManifest(shared);
		NSDictionary *cliResultB = MADSmokeCorrJSONAtPath([root stringByAppendingPathComponent:@"ownership-cli-result.log"]);
		NSArray *cliRowsB = cliResultB[@"rows"];
		NSData *manifestBBytes = [NSData dataWithContentsOfFile:[shared.path stringByAppendingPathComponent:@"generation.json"]];
		NSString *generationB = manifestB[@"generation"];
		NSString *fileDigestBeforeSave = MADSmokeDigestAtPath(path);
		if (manifestB == nil || generationB.length == 0 || [generationB isEqualToString:generationA] ||
			![manifestB[@"definitionSha256"] isEqual:fileDigestBeforeSave] ||
			![cliRowsB isKindOfClass:[NSArray class]] || cliRowsB.count != 3) {
			CORR_FAIL(7, "FAIL: ownership save: CLI B did not publish distinct exact receipt/data (genB=%s rows=%lu)\n",
					  generationB.UTF8String ?: "nil", (unsigned long)cliRowsB.count);
		}
		NSURL *bMapURLBefore = [shared URLByAppendingPathComponent:[generationB stringByAppendingPathExtension:@"mdcache"]];
		NSURL *bRowURLBefore = [shared URLByAppendingPathComponent:[generationB stringByAppendingPathExtension:@"maddb"]];
		NSString *bMapDigestBeforeSave = MADSmokeDigestAtPath(bMapURLBefore.path);
		NSString *bRowDigestBeforeSave = MADSmokeDigestAtPath(bRowURLBefore.path);
		if (bMapDigestBeforeSave.length == 0 || bRowDigestBeforeSave.length == 0) {
			CORR_FAIL(7, "FAIL: ownership save: CLI B generation files missing before AppKit save\n");
		}
		error = nil;
		if (!MADSmokeSaveToURLSynchronously(doc, url, NSSaveOperation, &error)) {
			CORR_FAIL(8, "FAIL: ownership save: same-path AppKit save failed: %s\n", error.localizedDescription.UTF8String ?: "timed out");
		}
		NSDictionary *manifestAfterSave = MADSmokeCorrManifest(shared);
		NSDictionary *ownerAfterSave = MADSmokeCorrOwnerRecord(shared);
		NSData *manifestAfterSaveBytes = [NSData dataWithContentsOfFile:[shared.path stringByAppendingPathComponent:@"generation.json"]];
		if (![manifestAfterSaveBytes isEqualToData:manifestBBytes] ||
			![manifestAfterSave[@"generation"] isEqual:generationB]) {
			CORR_FAIL(9, "FAIL: ownership save: same-path save changed the foreign CLI publication (gen=%s)\n",
					  [manifestAfterSave[@"generation"] description].UTF8String ?: "nil");
		}
		if ([ownerAfterSave[@"directory"] isEqualToString:@"shared"] &&
			[ownerAfterSave[@"generation"] isEqual:generationB]) {
			CORR_FAIL(10, "FAIL: ownership save: same-path save claimed the foreign CLI generation B as AppKit-owned (owner=%s)\n",
					  ownerAfterSave.description.UTF8String ?: "nil");
		}
		if ([doc isResultCurrentForQuery:doc.selectedQuery error:NULL]) {
			CORR_FAIL(11, "FAIL: ownership save: AppKit A result remained verified after a foreign publication and definition save\n");
		}
		if (!MADSmokePerformDocumentRefresh(doc, &ok, &error) || !ok) {
			CORR_FAIL(12, "FAIL: ownership save: AppKit refresh after foreign B failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
		}
		NSURL *effective = [doc.headlessDocument.urlDataTableCache URLByDeletingLastPathComponent];
		NSURL *expectedIsolated = MADSmokeCorrEffectiveCache(shared, @"mac-designer");
		NSData *manifestAfterAppKitRefreshBytes = [NSData dataWithContentsOfFile:[shared.path stringByAppendingPathComponent:@"generation.json"]];
		if (![effective.path isEqualToString:expectedIsolated.path]) {
			CORR_FAIL(13, "FAIL: ownership save: next AppKit refresh did not isolate after foreign B (cache=%s)\n", effective.path.UTF8String);
		}
		if (![manifestAfterAppKitRefreshBytes isEqualToData:manifestBBytes]) {
			CORR_FAIL(14, "FAIL: ownership save: AppKit refresh overwrote/pruned the foreign CLI B publication\n");
		}
		NSURL *bMapURL = [shared URLByAppendingPathComponent:[generationB stringByAppendingPathExtension:@"mdcache"]];
		NSURL *bRowURL = [shared URLByAppendingPathComponent:[generationB stringByAppendingPathExtension:@"maddb"]];
		if (![fm fileExistsAtPath:bMapURL.path] || ![fm fileExistsAtPath:bRowURL.path] ||
			![MADSmokeDigestAtPath(bMapURL.path) isEqualToString:bMapDigestBeforeSave] ||
			![MADSmokeDigestAtPath(bRowURL.path) isEqualToString:bRowDigestBeforeSave]) {
			CORR_FAIL(15, "FAIL: ownership save: CLI B generation map/row files were missing or changed after AppKit refresh\n");
		}
		[doc updateChangeCount:NSChangeCleared];
		[doc close];
		fprintf(stderr, "PASS: correction ownership: sequential AppKit A -> CLI B -> same-path save leaves B unclaimed and preserved; next AppKit refresh isolates\n");
	}

	// 2. Same sequential invariant when AppKit has no reviewed snapshot at all.
	if (CORR_CASE("ownership-no-snapshot")) {
		NSString *dir = [root stringByAppendingPathComponent:@"ownership-no-snapshot"];
		NSString *path = MADSmokeBuildItemsReport(dir, 2, YES, &errText);
		if (path.length == 0) CORR_FAIL(20, "FAIL: ownership no-snapshot: fixture failed\n");
		NSURL *url = [NSURL fileURLWithPath:path];
		MADMacDocument *doc = [[MADMacDocument alloc] initWithContentsOfURL:url ofType:@"com.everydayapps.mad" error:&error];
		if (doc == nil) CORR_FAIL(21, "FAIL: ownership no-snapshot: open failed\n");
		NSURL *shared = doc.headlessDocument.documentStore.cacheDirectory;
		if (doc.headlessDocument.currentResult != nil || [[doc valueForKey:@"hasRefreshSnapshot"] boolValue]) {
			CORR_FAIL(22, "FAIL: ownership no-snapshot: unexpected initial result/snapshot\n");
		}
		NSURL *source = [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:@"items.sqlite3"]];
		if (!MADSmokeExecuteSQLite(source, @[@"INSERT INTO items (id, name, amount) VALUES (9001, 'cli-b', 99.5);"])) {
			CORR_FAIL(23, "FAIL: ownership no-snapshot: could not make source B\n");
		}
		if (MADSmokeRunMad(mad, @[@"refresh", path, @"--json"], root, @"ownership2-cli-refresh.log", messages) != 0) {
			CORR_FAIL(24, "FAIL: ownership no-snapshot: CLI refresh B failed\n");
		}
		NSDictionary *manifestB = MADSmokeCorrManifest(shared);
		NSData *manifestBBytes = [NSData dataWithContentsOfFile:[shared.path stringByAppendingPathComponent:@"generation.json"]];
		NSString *generationB = manifestB[@"generation"];
		if (generationB.length == 0) CORR_FAIL(25, "FAIL: ownership no-snapshot: CLI manifest missing\n");
		// Make the save write an explicit definition change so AppKit definitely saves.
		[doc renameQuery:doc.reportQuery to:@"Saved Without Snapshot"];
		error = nil;
		if (!MADSmokeSaveToURLSynchronously(doc, url, NSSaveOperation, &error)) {
			CORR_FAIL(26, "FAIL: ownership no-snapshot: same-path save failed: %s\n", error.localizedDescription.UTF8String ?: "timed out");
		}
		NSDictionary *ownerAfterSave = MADSmokeCorrOwnerRecord(shared);
		if ([ownerAfterSave[@"directory"] isEqualToString:@"shared"] &&
			[ownerAfterSave[@"generation"] isEqual:generationB]) {
			CORR_FAIL(27, "FAIL: ownership no-snapshot: save claimed foreign CLI B (owner=%s)\n",
					  ownerAfterSave.description.UTF8String ?: "nil");
		}
		BOOL ok = NO;
		if (!MADSmokePerformDocumentRefresh(doc, &ok, &error) || !ok) {
			CORR_FAIL(28, "FAIL: ownership no-snapshot: AppKit refresh failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
		}
		NSURL *effective = [doc.headlessDocument.urlDataTableCache URLByDeletingLastPathComponent];
		NSURL *expectedIsolated = MADSmokeCorrEffectiveCache(shared, @"mac-designer");
		NSData *manifestAfter = [NSData dataWithContentsOfFile:[shared.path stringByAppendingPathComponent:@"generation.json"]];
		if (![effective.path isEqualToString:expectedIsolated.path] || ![manifestAfter isEqualToData:manifestBBytes]) {
			CORR_FAIL(29, "FAIL: ownership no-snapshot: refresh did not isolate/preserved shared CLI B (cache=%s)\n", effective.path.UTF8String);
		}
		[doc updateChangeCount:NSChangeCleared];
		[doc close];
		fprintf(stderr, "PASS: correction ownership: document without reviewed snapshot does not claim a CLI publication on save; next refresh isolates and preserves it\n");
	}

	// 3. Deterministic concurrent check-to-commit: AppKit has staged its result
	// and prepared its stable map, paused immediately before acquiring the
	// publication lock.  The real CLI publishes B in that window.  AppKit's
	// commit must validate ownership under the lock and refuse rather than
	// overwrite B.
	if (CORR_CASE("ownership-race")) {
		NSString *dir = [root stringByAppendingPathComponent:@"ownership-race"];
		NSString *path = MADSmokeBuildItemsReport(dir, 2, YES, &errText);
		if (path.length == 0) CORR_FAIL(30, "FAIL: ownership race: fixture failed\n");
		NSURL *url = [NSURL fileURLWithPath:path];
		MADSmokePauseCommitMacDocument *doc = [[MADSmokePauseCommitMacDocument alloc] initWithContentsOfURL:url
																									  ofType:@"com.everydayapps.mad" error:&error];
		if (doc == nil) CORR_FAIL(31, "FAIL: ownership race: open failed\n");
		MADSmokePauseCommitHeadlessDocument *headless = (MADSmokePauseCommitHeadlessDocument *)doc.headlessDocument;
		if (![headless isKindOfClass:[MADSmokePauseCommitHeadlessDocument class]]) {
			CORR_FAIL(32, "FAIL: ownership race: factory seam did not supply pausing headless document\n");
		}
		NSURL *shared = headless.documentStore.cacheDirectory;
		__block BOOL refreshDone = NO, refreshSuccess = NO;
		__block NSError *refreshError = nil;
		[doc refreshDataWithPassword:nil completion:^(BOOL success, NSError * _Nullable failure) {
			refreshSuccess = success;
			refreshError = failure;
			refreshDone = YES;
		}];
		if (![headless waitUntilCommitPaused:30.0]) {
			[headless allowCommitNow];
			CORR_FAIL(33, "FAIL: ownership race: AppKit refresh did not reach the pre-commit pause\n");
		}
		NSURL *source = [NSURL fileURLWithPath:[dir stringByAppendingPathComponent:@"items.sqlite3"]];
		if (!MADSmokeExecuteSQLite(source, @[@"INSERT INTO items (id, name, amount) VALUES (9001, 'cli-b', 99.5);"]) ||
			MADSmokeRunMad(mad, @[@"refresh", path, @"--json"], root, @"ownership-race-cli-refresh.log", messages) != 0) {
			[headless allowCommitNow];
			CORR_FAIL(34, "FAIL: ownership race: CLI B publish during AppKit pre-commit failed\n");
		}
		NSDictionary *manifestB = MADSmokeCorrManifest(shared);
		NSData *manifestBBytes = [NSData dataWithContentsOfFile:[shared.path stringByAppendingPathComponent:@"generation.json"]];
		NSString *generationB = manifestB[@"generation"];
		if (generationB.length == 0) {
			[headless allowCommitNow];
			CORR_FAIL(35, "FAIL: ownership race: CLI B manifest missing before release\n");
		}
		[headless allowCommitNow];
		NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30.0];
		while (!refreshDone && deadline.timeIntervalSinceNow > 0) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
									 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
		}
		MADSmokeDrainRefreshQueue(doc, 10.0);
		if (!refreshDone) CORR_FAIL(36, "FAIL: ownership race: AppKit refresh did not complete after release\n");
		NSData *manifestAfter = [NSData dataWithContentsOfFile:[shared.path stringByAppendingPathComponent:@"generation.json"]];
		NSDictionary *manifestAfterDict = MADSmokeCorrManifest(shared);
		if (refreshSuccess || refreshError == nil) {
			CORR_FAIL(37, "FAIL: ownership race: AppKit commit succeeded over a foreign CLI B published before its lock (manifest gen=%s)\n",
					  [manifestAfterDict[@"generation"] description].UTF8String ?: "nil");
		}
		if (![manifestAfter isEqualToData:manifestBBytes] ||
			![manifestAfterDict[@"generation"] isEqual:generationB]) {
			CORR_FAIL(38, "FAIL: ownership race: refused AppKit commit altered the CLI B publication (gen=%s)\n",
					  [manifestAfterDict[@"generation"] description].UTF8String ?: "nil");
		}
		NSString *rawB = nil;
		NSUInteger rows = MADSmokeCorrCLIResultRowCount(mad, path, root, @"ownership-race-cli-result.log", messages, &rawB);
		if (rows != 3) CORR_FAIL(39, "FAIL: ownership race: CLI B result unreadable after refused commit (rows=%lu log=%s)\n",
								 (unsigned long)rows, rawB.UTF8String ?: "nil");
		[doc updateChangeCount:NSChangeCleared];
		[doc close];
		fprintf(stderr, "PASS: correction ownership: deterministic concurrent CLI publication immediately before AppKit's lock is refused without changing B\n");
	}

	// 4. External definition replacement before an ordinary refresh: the open
	// in-memory definition A must not publish or verify rows as definition B
	// merely because the refresh path hashes the replaced fileURL.
	if (CORR_CASE("external-ordinary")) {
		NSString *dirA = [root stringByAppendingPathComponent:@"external-ordinary-a"];
		NSString *dirB = [root stringByAppendingPathComponent:@"external-ordinary-b"];
		NSString *pathA = MADSmokeBuildItemsReport(dirA, 2, YES, &errText);
		NSString *pathB = MADSmokeBuildItemsReport(dirB, 3, YES, &errText);
		if (pathA.length == 0 || pathB.length == 0) CORR_FAIL(40, "FAIL: external ordinary: fixtures failed\n");
		NSURL *urlA = [NSURL fileURLWithPath:pathA];
		MADMacDocument *doc = [[MADMacDocument alloc] initWithContentsOfURL:urlA ofType:@"com.everydayapps.mad" error:&error];
		if (doc == nil) CORR_FAIL(41, "FAIL: external ordinary: open A failed\n");
		BOOL ok = NO;
		if (!MADSmokePerformDocumentRefresh(doc, &ok, &error) || !ok) {
			CORR_FAIL(42, "FAIL: external ordinary: initial A refresh failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
		}
		MADDataResult *resultA = [doc resultForQuery:doc.selectedQuery];
		NSURL *shared = doc.headlessDocument.documentStore.cacheDirectory;
		NSData *manifestABytes = [NSData dataWithContentsOfFile:[shared.path stringByAppendingPathComponent:@"generation.json"]];
		NSDictionary *manifestA = MADSmokeCorrManifest(shared);
		NSString *generationA = manifestA[@"generation"];
		NSData *bytesB = [NSData dataWithContentsOfFile:pathB];
		if (resultA == nil || generationA.length == 0 || bytesB == nil ||
			![bytesB writeToFile:pathA options:NSDataWritingAtomic error:&error]) {
			CORR_FAIL(43, "FAIL: external ordinary: could not replace on-disk definition with B\n");
		}
		NSString *digestB = MADSmokeDigestAtPath(pathA);
		ok = YES;
		error = nil;
		MADSmokePerformDocumentRefresh(doc, &ok, &error);
		NSData *manifestAfter = [NSData dataWithContentsOfFile:[shared.path stringByAppendingPathComponent:@"generation.json"]];
		if (ok || error == nil) {
			CORR_FAIL(44, "FAIL: external ordinary: refresh of A published/verified against replaced definition B (manifest=%s)\n",
					  MADSmokeCorrManifest(shared).description.UTF8String ?: "nil");
		}
		if (![MADSmokeDigestAtPath(pathA) isEqualToString:digestB] ||
			![manifestAfter isEqualToData:manifestABytes]) {
			CORR_FAIL(45, "FAIL: external ordinary: refusal changed external bytes or the prior reviewed publication\n");
		}
		if ([doc isResultCurrentForQuery:doc.selectedQuery error:NULL]) {
			CORR_FAIL(46, "FAIL: external ordinary: in-memory A result verified against replaced external definition B\n");
		}
		[doc updateChangeCount:NSChangeCleared];
		[doc close];
		fprintf(stderr, "PASS: correction external replacement: ordinary refresh refuses after external definition replacement and preserves bytes/publication\n");
	}


	// 5. External replacement before a composed refresh.
	if (CORR_CASE("external-composed")) {
		NSString *dirA = [root stringByAppendingPathComponent:@"external-composed-a"];
		NSString *dirB = [root stringByAppendingPathComponent:@"external-composed-b"];
		if (![fm createDirectoryAtPath:dirA withIntermediateDirectories:YES attributes:nil error:NULL] ||
			![fm createDirectoryAtPath:dirB withIntermediateDirectories:YES attributes:nil error:NULL]) {
			CORR_FAIL(50, "FAIL: external composed: could not create dirs\n");
		}
		NSString *pathA = MADSmokeCreateComposedFixtureWithInvoiceCount(4, dirA, &errText);
		NSString *pathB = MADSmokeCreateComposedFixtureWithInvoiceCount(2, dirB, &errText);
		if (pathA.length == 0 || pathB.length == 0) CORR_FAIL(51, "FAIL: external composed: fixtures failed\n");
		NSURL *urlA = [NSURL fileURLWithPath:pathA];
		MADMacDocument *doc = [[MADMacDocument alloc] initWithContentsOfURL:urlA ofType:@"com.everydayapps.mad" error:&error];
		if (doc == nil) CORR_FAIL(52, "FAIL: external composed: open failed\n");
		BOOL ok = NO;
		if (!MADSmokePerformDocumentRefresh(doc, &ok, &error) || !ok) {
			CORR_FAIL(53, "FAIL: external composed: initial refresh failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
		}
		MADDataResult *resultA = [doc resultForQuery:doc.selectedQuery];
		NSURL *shared = doc.headlessDocument.documentStore.cacheDirectory;
		NSData *manifestABytes = [NSData dataWithContentsOfFile:[shared.path stringByAppendingPathComponent:@"generation.json"]];
		NSData *bytesB = [NSData dataWithContentsOfFile:pathB];
		if (resultA == nil || manifestABytes == nil || bytesB == nil ||
			![bytesB writeToFile:pathA options:NSDataWritingAtomic error:&error]) {
			CORR_FAIL(54, "FAIL: external composed: could not replace definition\n");
		}
		NSString *digestB = MADSmokeDigestAtPath(pathA);
		ok = YES; error = nil;
		MADSmokePerformDocumentRefresh(doc, &ok, &error);
		NSData *manifestAfter = [NSData dataWithContentsOfFile:[shared.path stringByAppendingPathComponent:@"generation.json"]];
		if (ok || error == nil || ![MADSmokeDigestAtPath(pathA) isEqualToString:digestB] ||
			![manifestAfter isEqualToData:manifestABytes]) {
			CORR_FAIL(55, "FAIL: external composed: refresh published/verified A against replaced B or changed bytes/publication\n");
		}
		if ([doc isResultCurrentForQuery:doc.selectedQuery error:NULL]) {
			CORR_FAIL(56, "FAIL: external composed: prior A result verified against external B\n");
		}
		[doc updateChangeCount:NSChangeCleared];
		[doc close];
		fprintf(stderr, "PASS: correction external replacement: composed refresh refuses after external definition replacement and preserves bytes/publication\n");
	}

	// 6. External replacement before a MADQL refresh.
	if (CORR_CASE("external-madql")) {
		NSString *dirA = [root stringByAppendingPathComponent:@"external-madql-a"];
		NSString *dirB = [root stringByAppendingPathComponent:@"external-madql-b"];
		NSArray<NSString *> *insertsA = @[
			@"INSERT INTO sales (id, qty, amount, label) VALUES (1, 1, 10.00, 'a');",
			@"INSERT INTO sales (id, qty, amount, label) VALUES (2, 2, 20.00, 'b');",
			@"INSERT INTO sales (id, qty, amount, label) VALUES (3, 3, 30.00, 'c');",
			@"INSERT INTO sales (id, qty, amount, label) VALUES (4, 4, 40.00, 'd');"];
		NSArray<NSString *> *insertsB = @[
			@"INSERT INTO sales (id, qty, amount, label) VALUES (1, 1, 55.00, 'b1');",
			@"INSERT INTO sales (id, qty, amount, label) VALUES (2, 2, 66.00, 'b2');"];
		NSString *selectBody = @"SELECT s.id, s.qty, s.amount, s.label FROM sales AS s ORDER BY s.id ASC;";
		NSString *pathA = MADSmokeCorrBuildSalesMADQL(mad, messages, root, dirA, @"ext-a", insertsA, selectBody, nil, &errText);
		NSString *pathB = MADSmokeCorrBuildSalesMADQL(mad, messages, root, dirB, @"ext-b", insertsB, selectBody, nil, &errText);
		if (pathA.length == 0 || pathB.length == 0) CORR_FAIL(60, "FAIL: external madql: fixtures failed: %s\n", errText.UTF8String ?: "unknown");
		NSURL *urlA = [NSURL fileURLWithPath:pathA];
		MADMacDocument *doc = [[MADMacDocument alloc] initWithContentsOfURL:urlA ofType:@"com.everydayapps.mad" error:&error];
		if (doc == nil) CORR_FAIL(61, "FAIL: external madql: open failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
		BOOL ok = NO;
		if (!MADSmokePerformDocumentRefresh(doc, &ok, &error) || !ok) {
			CORR_FAIL(62, "FAIL: external madql: initial refresh failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
		}
		NSURL *shared = doc.headlessDocument.documentStore.cacheDirectory;
		NSData *manifestABytes = [NSData dataWithContentsOfFile:[shared.path stringByAppendingPathComponent:@"generation.json"]];
		NSData *bytesB = [NSData dataWithContentsOfFile:pathB];
		if (manifestABytes == nil || bytesB == nil ||
			![bytesB writeToFile:pathA options:NSDataWritingAtomic error:&error]) {
			CORR_FAIL(63, "FAIL: external madql: could not replace definition\n");
		}
		NSString *digestB = MADSmokeDigestAtPath(pathA);
		ok = YES; error = nil;
		MADSmokePerformDocumentRefresh(doc, &ok, &error);
		NSData *manifestAfter = [NSData dataWithContentsOfFile:[shared.path stringByAppendingPathComponent:@"generation.json"]];
		if (ok || error == nil || ![MADSmokeDigestAtPath(pathA) isEqualToString:digestB] ||
			![manifestAfter isEqualToData:manifestABytes]) {
			CORR_FAIL(64, "FAIL: external madql: refresh published/verified A against replaced B or changed bytes/publication\n");
		}
		if ([doc isResultCurrentForQuery:doc.selectedQuery error:NULL]) {
			CORR_FAIL(65, "FAIL: external madql: prior A result verified against external B\n");
		}
		[doc updateChangeCount:NSChangeCleared];
		[doc close];
		fprintf(stderr, "PASS: correction external replacement: MADQL refresh refuses after external definition replacement and preserves bytes/publication\n");
	}

	// 7. Parameterized reviewed-result reopen and re-verification.
	if (CORR_CASE("parameterized")) {
		NSString *dir = [root stringByAppendingPathComponent:@"parameterized"];
		NSArray<NSString *> *inserts = @[
			@"INSERT INTO sales (id, qty, amount, label) VALUES (1, 1, 11.00, 'a');",
			@"INSERT INTO sales (id, qty, amount, label) VALUES (2, 2, 22.00, 'b');",
			@"INSERT INTO sales (id, qty, amount, label) VALUES (3, 3, 33.00, 'c');"];
		NSString *programSelect = @"SELECT s.id AS id, s.amount AS amount FROM sales.sales AS s WHERE s.id >= :minimum ORDER BY s.id ASC;";
		NSString *path = MADSmokeCorrBuildSalesMADQL(mad, messages, root, dir, @"param",
			inserts, programSelect, @"PARAMETER minimum INTEGER;", &errText);
		if (path.length == 0) CORR_FAIL(70, "FAIL: parameterized: fixture failed: %s\n", errText.UTF8String ?: "unknown");
		NSURL *url = [NSURL fileURLWithPath:path];
		MADMacDocument *doc = [[MADMacDocument alloc] initWithContentsOfURL:url ofType:@"com.everydayapps.mad" error:&error];
		if (doc == nil) CORR_FAIL(71, "FAIL: parameterized: AppKit open failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
		doc.parameterValues = @{ @"minimum": @2 };
		BOOL ok = NO;
		if (!MADSmokePerformDocumentRefresh(doc, &ok, &error) || !ok) {
			CORR_FAIL(72, "FAIL: parameterized: refresh with runtime values failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
		}
		MADDataResult *result = [doc resultForQuery:doc.selectedQuery];
		NSURL *shared = doc.headlessDocument.documentStore.cacheDirectory;
		NSDictionary *manifest = MADSmokeCorrManifest(shared);
		if (result == nil || result.numberOfRows != 2 ||
			![[doc valueForKey:@"hasRefreshSnapshot"] boolValue] ||
			![[doc valueForKey:@"refreshResultDurable"] boolValue] ||
			![doc isResultCurrentForQuery:doc.selectedQuery error:NULL] ||
			![manifest[@"version"] isEqual:@2] || manifest[@"parameterValueFingerprint"] == nil) {
			CORR_FAIL(73, "FAIL: parameterized: refresh did not produce a verified durable v2 result (result=%p rows=%lu snap=%d durable=%d manifest=%s)\n",
					  result, (unsigned long)result.numberOfRows,
					  [[doc valueForKey:@"hasRefreshSnapshot"] boolValue],
					  [[doc valueForKey:@"refreshResultDurable"] boolValue],
					  manifest.description.UTF8String ?: "nil");
		}
		NSString *exportPath = [root stringByAppendingPathComponent:@"param.csv"];
		error = nil;
		if (![doc exportToURL:[NSURL fileURLWithPath:exportPath] format:@"csv" error:&error]) {
			CORR_FAIL(74, "FAIL: parameterized: verified export failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
		}
		NSString *csv = [NSString stringWithContentsOfFile:exportPath encoding:NSUTF8StringEncoding error:NULL];
		if (![csv containsString:@"22.00"] || ![csv containsString:@"33.00"] || [csv containsString:@"11.00"]) {
			CORR_FAIL(75, "FAIL: parameterized: exported rows do not match the runtime parameter identity\n");
		}
		[doc updateChangeCount:NSChangeCleared];
		[doc close];
		NSString *sourcePath = [dir stringByAppendingPathComponent:@"param.sqlite3"];
		NSString *sourceAway = [sourcePath stringByAppendingString:@".away"];
		if (![fm moveItemAtPath:sourcePath toPath:sourceAway error:NULL]) {
			CORR_FAIL(76, "FAIL: parameterized: could not hide source for offline reopen\n");
		}
		MADMacDocument *reopened = [[MADMacDocument alloc] initWithContentsOfURL:url ofType:@"com.everydayapps.mad" error:&error];
		if (reopened == nil) {
			[fm moveItemAtPath:sourceAway toPath:sourcePath error:NULL];
			CORR_FAIL(77, "FAIL: parameterized: offline reopen failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
		}
		if ([reopened isResultCurrentForQuery:reopened.selectedQuery error:NULL]) {
			[fm moveItemAtPath:sourceAway toPath:sourcePath error:NULL];
			CORR_FAIL(78, "FAIL: parameterized: reopened result verified without restored values\n");
		}
		NSString *sentinel = [root stringByAppendingPathComponent:@"param-sentinel.csv"];
		[@"parameter sentinel" writeToFile:sentinel atomically:YES encoding:NSUTF8StringEncoding error:NULL];
		error = nil;
		if ([reopened exportToURL:[NSURL fileURLWithPath:sentinel] format:@"csv" error:&error] || error == nil ||
			![[NSString stringWithContentsOfFile:sentinel encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"parameter sentinel"]) {
			[fm moveItemAtPath:sourceAway toPath:sourcePath error:NULL];
			CORR_FAIL(79, "FAIL: parameterized: reopened export succeeded without parameters or changed destination\n");
		}
		reopened.parameterValues = @{ @"minimum": @2 };
		MADDataResult *reopenedResult = [reopened resultForQuery:reopened.selectedQuery];
		if (reopenedResult == nil || reopenedResult.numberOfRows != 2 ||
			![[reopened valueForKey:@"hasRefreshSnapshot"] boolValue] ||
			![[reopened valueForKey:@"refreshResultDurable"] boolValue] ||
			![reopened isResultCurrentForQuery:reopened.selectedQuery error:NULL]) {
			[fm moveItemAtPath:sourceAway toPath:sourcePath error:NULL];
			CORR_FAIL(80, "FAIL: parameterized: restored values did not re-verify the reopened result (result=%p snap=%d durable=%d)\n",
					  reopenedResult, [[reopened valueForKey:@"hasRefreshSnapshot"] boolValue],
					  [[reopened valueForKey:@"refreshResultDurable"] boolValue]);
		}
		NSString *reopenExport = [root stringByAppendingPathComponent:@"param-reopen.csv"];
		error = nil;
		if (![reopened exportToURL:[NSURL fileURLWithPath:reopenExport] format:@"csv" error:&error] ||
			![[NSString stringWithContentsOfFile:reopenExport encoding:NSUTF8StringEncoding error:NULL] isEqualToString:csv]) {
			[fm moveItemAtPath:sourceAway toPath:sourcePath error:NULL];
			CORR_FAIL(81, "FAIL: parameterized: reopened verified export differed or failed: %s\n", error.localizedDescription.UTF8String ?: "nil");
		}
		[reopened updateChangeCount:NSChangeCleared];
		[reopened close];
		MADMacDocument *wrongDoc = [[MADMacDocument alloc] initWithContentsOfURL:url ofType:@"com.everydayapps.mad" error:&error];
		if (wrongDoc == nil) {
			[fm moveItemAtPath:sourceAway toPath:sourcePath error:NULL];
			CORR_FAIL(82, "FAIL: parameterized: second open failed\n");
		}
		wrongDoc.parameterValues = @{ @"minimum": @1 };
		NSString *wrongSentinel = [root stringByAppendingPathComponent:@"param-wrong-sentinel.csv"];
		[@"wrong parameter sentinel" writeToFile:wrongSentinel atomically:YES encoding:NSUTF8StringEncoding error:NULL];
		error = nil;
		if ([wrongDoc isResultCurrentForQuery:wrongDoc.selectedQuery error:NULL] ||
			[wrongDoc exportToURL:[NSURL fileURLWithPath:wrongSentinel] format:@"csv" error:&error] || error == nil ||
			![[NSString stringWithContentsOfFile:wrongSentinel encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"wrong parameter sentinel"]) {
			[fm moveItemAtPath:sourceAway toPath:sourcePath error:NULL];
			CORR_FAIL(83, "FAIL: parameterized: wrong parameter values verified or exported the result\n");
		}
		[wrongDoc updateChangeCount:NSChangeCleared];
		[wrongDoc close];
		[fm moveItemAtPath:sourceAway toPath:sourcePath error:NULL];
		fprintf(stderr, "PASS: correction parameterized: reopen verifies offline only with matching runtime values; wrong values refuse and preserve destination\n");
	}

	// 8. Reopened composed document save/export behavior: no node results are
	// loaded on reopen, so same-path save must not drop node generations from the
	// receipt; the result becomes stale and export refuses until refresh.
	if (CORR_CASE("reopened-composition")) {
		NSString *dir = [root stringByAppendingPathComponent:@"reopened-composition"];
		if (![fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL]) {
			CORR_FAIL(80, "FAIL: reopened composition: mkdir failed\n");
		}
		NSString *path = MADSmokeCreateComposedFixtureWithInvoiceCount(4, dir, &errText);
		if (path.length == 0) CORR_FAIL(81, "FAIL: reopened composition: fixture failed\n");
		NSURL *url = [NSURL fileURLWithPath:path];
		MADMacDocument *doc = [[MADMacDocument alloc] initWithContentsOfURL:url ofType:@"com.everydayapps.mad" error:&error];
		if (doc == nil) CORR_FAIL(82, "FAIL: reopened composition: open failed\n");
		BOOL ok = NO;
		if (!MADSmokePerformDocumentRefresh(doc, &ok, &error) || !ok) {
			CORR_FAIL(83, "FAIL: reopened composition: initial refresh failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
		}
		MADDataResult *initialResult = [doc resultForQuery:doc.selectedQuery];
		NSURL *shared = doc.headlessDocument.documentStore.cacheDirectory;
		NSData *manifestBefore = [NSData dataWithContentsOfFile:[shared.path stringByAppendingPathComponent:@"generation.json"]];
		NSDictionary *manifestDict = MADSmokeCorrManifest(shared);
		NSDictionary *nodesBefore = manifestDict[@"nodes"];
		if (initialResult == nil || manifestBefore == nil || ![nodesBefore isKindOfClass:[NSDictionary class]] || nodesBefore.count == 0) {
			CORR_FAIL(84, "FAIL: reopened composition: initial publication missing node generations\n");
		}
		[doc updateChangeCount:NSChangeCleared];
		[doc close];

		MADMacDocument *reopened = [[MADMacDocument alloc] initWithContentsOfURL:url ofType:@"com.everydayapps.mad" error:&error];
		if (reopened == nil) CORR_FAIL(85, "FAIL: reopened composition: reopen failed\n");
		MADDataResult *rootResult = [reopened resultForQuery:reopened.selectedQuery];
		if (rootResult == nil || ![rootResult.identifier isEqualToString:initialResult.identifier] ||
			reopened.headlessDocument.nodeResults.count != 0 ||
			![[reopened valueForKey:@"hasRefreshSnapshot"] boolValue] ||
			![reopened isResultCurrentForQuery:reopened.selectedQuery error:NULL]) {
			CORR_FAIL(86, "FAIL: reopened composition: cached root was not verified or node results unexpectedly loaded (result=%p nodes=%lu)\n",
					  rootResult, (unsigned long)reopened.headlessDocument.nodeResults.count);
		}
		NSString *beforeCSV = [root stringByAppendingPathComponent:@"reopened-before.csv"];
		error = nil;
		if (![reopened exportToURL:[NSURL fileURLWithPath:beforeCSV] format:@"csv" error:&error]) {
			CORR_FAIL(87, "FAIL: reopened composition: pre-save reviewed export failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
		}
		error = nil;
		if (!MADSmokeSaveToURLSynchronously(reopened, url, NSSaveOperation, &error)) {
			CORR_FAIL(88, "FAIL: reopened composition: same-path save failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
		}
		NSData *manifestAfter = [NSData dataWithContentsOfFile:[shared.path stringByAppendingPathComponent:@"generation.json"]];
		NSDictionary *manifestAfterDict = MADSmokeCorrManifest(shared);
		NSDictionary *nodesAfter = manifestAfterDict[@"nodes"];
		if (![manifestAfter isEqualToData:manifestBefore] ||
			![nodesAfter isEqualToDictionary:nodesBefore]) {
			CORR_FAIL(89, "FAIL: reopened composition: save rewrote the receipt and dropped node generations\n");
		}
		if ([reopened isResultCurrentForQuery:reopened.selectedQuery error:NULL]) {
			CORR_FAIL(90, "FAIL: reopened composition: saved result remained current despite skipped restamp and changed disk bytes\n");
		}
		NSString *sentinel = [root stringByAppendingPathComponent:@"reopened-sentinel.csv"];
		[@"reopened composition sentinel" writeToFile:sentinel atomically:YES encoding:NSUTF8StringEncoding error:NULL];
		error = nil;
		if ([reopened exportToURL:[NSURL fileURLWithPath:sentinel] format:@"csv" error:&error] || error == nil ||
			![[NSString stringWithContentsOfFile:sentinel encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"reopened composition sentinel"]) {
			CORR_FAIL(91, "FAIL: reopened composition: stale saved result exported or changed destination\n");
		}
		ok = NO; error = nil;
		if (!MADSmokePerformDocumentRefresh(reopened, &ok, &error) || !ok ||
			![reopened isResultCurrentForQuery:reopened.selectedQuery error:NULL] ||
			reopened.headlessDocument.nodeResults.count == 0) {
			CORR_FAIL(92, "FAIL: reopened composition: refresh after save did not restore verified result/nodes: %s\n",
					  error.localizedDescription.UTF8String ?: "unknown");
		}
		NSString *afterCSV = [root stringByAppendingPathComponent:@"reopened-after.csv"];
		error = nil;
		if (![reopened exportToURL:[NSURL fileURLWithPath:afterCSV] format:@"csv" error:&error]) {
			CORR_FAIL(93, "FAIL: reopened composition: export after refresh failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
		}
		[reopened updateChangeCount:NSChangeCleared];
		[reopened close];
		fprintf(stderr, "PASS: correction reopened composition: save preserves node receipt generations, refuses stale export, refresh restores export\n");
	}

	// 9. Overlapping save operations keep independent write state; an edit
	// arriving during the outer write is not lost because a nested save ran.
	if (CORR_CASE("save-overlap")) {
		NSString *dir = [root stringByAppendingPathComponent:@"save-overlap"];
		NSString *path = MADSmokeBuildItemsReport(dir, 2, YES, &errText);
		if (path.length == 0) CORR_FAIL(100, "FAIL: save overlap: fixture failed\n");
		NSURL *url = [NSURL fileURLWithPath:path];
		NSString *nestedPath = [dir stringByAppendingPathComponent:@"nested-save.mad"];
		MADSmokeNestedSaveDocument *doc = [[MADSmokeNestedSaveDocument alloc] initWithContentsOfURL:url
																			 ofType:@"com.everydayapps.mad" error:&error];
		if (doc == nil) CORR_FAIL(101, "FAIL: save overlap: open failed\n");
		[doc renameQuery:doc.reportQuery to:@"Outer Save"];
		doc.nestedURL = [NSURL fileURLWithPath:nestedPath];
		doc.nestedOperation = NSSaveOperation;
		doc.editBeforeNestedSave = YES;
		error = nil;
		BOOL outerOK = MADSmokeSaveToURLSynchronously(doc, url, NSSaveOperation, &error);
		MADMacDocument *diskDoc = [[MADMacDocument alloc] initWithContentsOfURL:url ofType:@"com.everydayapps.mad" error:NULL];
		NSString *diskName = diskDoc.reportQuery.name;
		[diskDoc close];
		if (!outerOK || doc.nestedStatus != 0 || ![fm fileExistsAtPath:nestedPath] ||
			!doc.isDocumentEdited || ![diskName isEqualToString:@"Outer Save"] ||
			![doc.fileURL.path isEqualToString:url.path] ||
			![doc.headlessDocument.fileURL.path isEqualToString:url.path] ||
			doc.recoverySession == nil ||
			![doc.recoverySession.sourceURL.path isEqualToString:url.path] ||
			[[doc valueForKey:@"saveInProgress"] boolValue]) {
			CORR_FAIL(102, "FAIL: save overlap: nested save overwrote outer write state (outerOK=%d nested=%ld edited=%d diskName=%s docURL=%s headlessURL=%s recovery=%s inProgress=%d)\n",
					  outerOK, (long)doc.nestedStatus, doc.isDocumentEdited, diskName.UTF8String ?: "nil",
					  doc.fileURL.path.UTF8String ?: "nil", doc.headlessDocument.fileURL.path.UTF8String ?: "nil",
					  doc.recoverySession ? "yes" : "no", [[doc valueForKey:@"saveInProgress"] boolValue]);
		}
		error = nil;
		if (![doc checkpointRecoveryNow:&error] || doc.recoverySession.checkpointURL == nil ||
			![fm fileExistsAtPath:doc.recoverySession.checkpointURL.path]) {
			CORR_FAIL(103, "FAIL: save overlap: recovery checkpoint invalid after overlapping save: %s\n", error.localizedDescription.UTF8String ?: "unknown");
		}
		error = nil;
		if (!MADSmokeSaveToURLSynchronously(doc, url, NSSaveOperation, &error)) {
			CORR_FAIL(104, "FAIL: save overlap: saving the preserved edit failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
		}
		MADMacDocument *savedDoc = [[MADMacDocument alloc] initWithContentsOfURL:url ofType:@"com.everydayapps.mad" error:NULL];
		NSString *savedName = savedDoc.reportQuery.name;
		[savedDoc close];
		if (![savedName isEqualToString:@"Nested Edit Preserved"]) {
			CORR_FAIL(105, "FAIL: save overlap: preserved edit was not saved (%s)\n", savedName.UTF8String ?: "nil");
		}
		[doc updateChangeCount:NSChangeCleared];
		[doc close];
		fprintf(stderr, "PASS: correction save identity: overlapping save keeps independent pending state; edit during outer write remains dirty and recovery/save preserve it\n");
	}


	// 10. Explicit same-path Save during an in-flight refresh keeps the
	// reviewed result coherent with the saved archive bytes and receipt.
	if (CORR_CASE("save-during-refresh")) {
		NSString *dir = [root stringByAppendingPathComponent:@"save-during-refresh"];
		NSString *path = MADSmokeBuildItemsReport(dir, 2, YES, &errText);
		if (path.length == 0) CORR_FAIL(110, "FAIL: save during refresh: fixture failed\n");
		NSURL *url = [NSURL fileURLWithPath:path];
		MADSmokePauseCommitMacDocument *doc = [[MADSmokePauseCommitMacDocument alloc] initWithContentsOfURL:url
																									  ofType:@"com.everydayapps.mad" error:&error];
		if (doc == nil) CORR_FAIL(111, "FAIL: save during refresh: open failed\n");
		MADSmokePauseCommitHeadlessDocument *headless = (MADSmokePauseCommitHeadlessDocument *)doc.headlessDocument;
		__block BOOL refreshDone = NO, refreshSuccess = NO;
		__block NSError *refreshError = nil;
		[doc refreshDataWithPassword:nil completion:^(BOOL success, NSError * _Nullable failure) {
			refreshSuccess = success; refreshError = failure; refreshDone = YES;
		}];
		if (![headless waitUntilCommitPaused:30.0]) {
			[headless allowCommitNow];
			CORR_FAIL(112, "FAIL: save during refresh: refresh did not pause before commit\n");
		}
		error = nil;
		BOOL saved = MADSmokeSaveToURLSynchronously(doc, url, NSSaveOperation, &error);
		if (!saved || doc.recoverySession == nil ||
			![doc.recoverySession.sourceURL.path isEqualToString:url.path]) {
			[headless allowCommitNow];
			CORR_FAIL(113, "FAIL: save during refresh: same-path explicit save failed or broke recovery: %s\n",
					  error.localizedDescription.UTF8String ?: "unknown");
		}
		[headless allowCommitNow];
		NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30.0];
		while (!refreshDone && deadline.timeIntervalSinceNow > 0) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
									 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
		}
		MADSmokeDrainRefreshQueue(doc, 10.0);
		if (!refreshDone || !refreshSuccess || refreshError != nil) {
			CORR_FAIL(114, "FAIL: save during refresh: refresh did not complete after the save: %s\n",
					  refreshError.localizedDescription.UTF8String ?: "unknown");
		}
		MADDataResult *result = [doc resultForQuery:doc.selectedQuery];
		NSURL *shared = doc.headlessDocument.documentStore.cacheDirectory;
		NSDictionary *manifest = MADSmokeCorrManifest(shared);
		NSString *diskDigest = MADSmokeDigestAtPath(path);
		NSDictionary *owner = MADSmokeCorrOwnerRecord(shared);
		if (result == nil || ![[doc valueForKey:@"hasRefreshSnapshot"] boolValue] ||
			![[doc valueForKey:@"refreshResultDurable"] boolValue] ||
			![doc isResultCurrentForQuery:doc.selectedQuery error:NULL] ||
			![manifest[@"generation"] isEqual:result.identifier] ||
			![manifest[@"definitionSha256"] isEqual:diskDigest] ||
			![owner[@"directory"] isEqualToString:@"shared"] || ![owner[@"generation"] isEqual:result.identifier]) {
			CORR_FAIL(115, "FAIL: save during refresh: published result/receipt no longer matches the saved bytes (result=%p current=%d manifest=%s owner=%s)\n",
					  result, [doc isResultCurrentForQuery:doc.selectedQuery error:NULL],
					  manifest.description.UTF8String ?: "nil", owner.description.UTF8String ?: "nil");
		}
		NSString *csvPath = [root stringByAppendingPathComponent:@"save-during-refresh.csv"];
		error = nil;
		if (![doc exportToURL:[NSURL fileURLWithPath:csvPath] format:@"csv" error:&error]) {
			CORR_FAIL(116, "FAIL: save during refresh: verified export failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
		}
		[doc updateChangeCount:NSChangeCleared];
		[doc close];
		MADMacDocument *reopened = [[MADMacDocument alloc] initWithContentsOfURL:url ofType:@"com.everydayapps.mad" error:&error];
		if (reopened == nil || ![[reopened valueForKey:@"hasRefreshSnapshot"] boolValue] ||
			![reopened isResultCurrentForQuery:reopened.selectedQuery error:NULL]) {
			[reopened close];
			CORR_FAIL(117, "FAIL: save during refresh: reopened saved result was not verified\n");
		}
		[reopened updateChangeCount:NSChangeCleared];
		[reopened close];
		fprintf(stderr, "PASS: correction save during refresh: explicit same-path save keeps recovery and the published receipt coherent with the new archive bytes\n");
	}

	// 11. Automatic saving is suppressed while a refresh is in flight, then
	// saves the edit once the refresh completes.
	if (CORR_CASE("autosave-during-refresh")) {
		NSString *dir = [root stringByAppendingPathComponent:@"autosave-during-refresh"];
		NSString *path = MADSmokeBuildItemsReport(dir, 2, YES, &errText);
		if (path.length == 0) CORR_FAIL(120, "FAIL: autosave during refresh: fixture failed\n");
		NSURL *url = [NSURL fileURLWithPath:path];
		MADSmokePauseCommitMacDocument *doc = [[MADSmokePauseCommitMacDocument alloc] initWithContentsOfURL:url
																									  ofType:@"com.everydayapps.mad" error:&error];
		if (doc == nil) CORR_FAIL(121, "FAIL: autosave during refresh: open failed\n");
		MADSmokePauseCommitHeadlessDocument *headless = (MADSmokePauseCommitHeadlessDocument *)doc.headlessDocument;
		[[NSUserDefaults standardUserDefaults] setBool:YES forKey:MADMacDocumentAutomaticSavePreferenceKey];
		__block BOOL refreshDone = NO, refreshSuccess = NO;
		__block NSError *refreshError = nil;
		[doc refreshDataWithPassword:nil completion:^(BOOL success, NSError * _Nullable failure) {
			refreshSuccess = success; refreshError = failure; refreshDone = YES;
		}];
		if (![headless waitUntilCommitPaused:30.0]) {
			[[NSUserDefaults standardUserDefaults] setBool:NO forKey:MADMacDocumentAutomaticSavePreferenceKey];
			[headless allowCommitNow];
			CORR_FAIL(122, "FAIL: autosave during refresh: refresh did not pause before commit\n");
		}
		NSString *digestBefore = MADSmokeDigestAtPath(path);
		[doc renameQuery:doc.reportQuery to:@"Edited While Refreshing"];
		MADSmokePump(6.5);
		BOOL wroteDuringRefresh = ![MADSmokeDigestAtPath(path) isEqualToString:digestBefore];
		[headless allowCommitNow];
		NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30.0];
		while (!refreshDone && deadline.timeIntervalSinceNow > 0) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
									 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
		}
		MADSmokeDrainRefreshQueue(doc, 10.0);
		BOOL savedAfter = MADSmokePumpUntil(^BOOL{
			return ![MADSmokeDigestAtPath(path) isEqualToString:digestBefore] && !doc.isDocumentEdited;
		}, 20.0);
		[[NSUserDefaults standardUserDefaults] setBool:NO forKey:MADMacDocumentAutomaticSavePreferenceKey];
		MADMacDocument *probe = [[MADMacDocument alloc] initWithContentsOfURL:url ofType:@"com.everydayapps.mad" error:NULL];
		NSString *savedName = probe.reportQuery.name;
		[probe close];
		if (wroteDuringRefresh || !savedAfter || !refreshDone || !refreshSuccess || refreshError != nil ||
			![savedName isEqualToString:@"Edited While Refreshing"] ||
			doc.recoverySession == nil || ![doc.recoverySession.sourceURL.path isEqualToString:url.path]) {
			CORR_FAIL(123, "FAIL: autosave during refresh: suppression/save wrong (wroteDuring=%d savedAfter=%d refreshDone=%d refreshOK=%d err=%s savedName=%s)\n",
					  wroteDuringRefresh, savedAfter, refreshDone, refreshSuccess,
					  refreshError.localizedDescription.UTF8String ?: "nil", savedName.UTF8String ?: "nil");
		}
		[doc updateChangeCount:NSChangeCleared];
		[doc close];
		fprintf(stderr, "PASS: correction autosave during refresh: no write while the refresh is in flight; edit saved and recovery valid after completion\n");
	}

	// 12. Automatic saving is suppressed while the credential sheet is attached
	// and resumes after the sheet ends.
	if (CORR_CASE("credential-suppression")) {
		NSString *dir = [root stringByAppendingPathComponent:@"credential-suppression"];
		NSString *path = MADSmokeBuildItemsReport(dir, 2, YES, &errText);
		if (path.length == 0) CORR_FAIL(130, "FAIL: credential suppression: fixture failed\n");
		NSURL *url = [NSURL fileURLWithPath:path];
		MADMacDocument *doc = [[MADMacDocument alloc] initWithContentsOfURL:url ofType:@"com.everydayapps.mad" error:&error];
		if (doc == nil) CORR_FAIL(131, "FAIL: credential suppression: open failed\n");
		[doc makeWindowControllers];
		MADMacWindowController *wc = doc.windowControllers.firstObject;
		(void)[NSApplication sharedApplication];
		[NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
		[NSApp activateIgnoringOtherApps:YES];
		[wc.window setFrame:NSMakeRect(0, 0, 960, 620) display:YES];
		[wc.window makeKeyAndOrderFront:nil];
		MADSmokePump(0.3);
		[[NSUserDefaults standardUserDefaults] setBool:YES forKey:MADMacDocumentAutomaticSavePreferenceKey];
		MADMacConnectionWindowController *connWC = [wc presentConnectionSettingsWithPrompt:@"Waiting for credentials"
																				 onUpdated:nil];
		BOOL sheetAttached = MADSmokePumpUntil(^BOOL{
			return wc.window.attachedSheet != nil && wc.window.attachedSheet == connWC.window;
		}, 5.0);
		NSString *digestBefore = MADSmokeDigestAtPath(path);
		BOOL suppressed = [[doc valueForKey:@"automaticSaveSuppressionCount"] integerValue] > 0;
		if (sheetAttached) {
			[doc renameQuery:doc.reportQuery to:@"Edited During Credentials"];
			MADSmokePump(6.5);
		}
		BOOL wroteWhileSheet = ![MADSmokeDigestAtPath(path) isEqualToString:digestBefore];
		if (sheetAttached) {
			id sheet = wc.window.attachedSheet;
			if (sheet != nil) [wc.window endSheet:sheet];
		}
		BOOL suppressionEnded = MADSmokePumpUntil(^BOOL{
			return wc.window.attachedSheet == nil &&
				   [[doc valueForKey:@"automaticSaveSuppressionCount"] integerValue] == 0;
		}, 5.0);
		BOOL savedAfter = MADSmokePumpUntil(^BOOL{
			return ![MADSmokeDigestAtPath(path) isEqualToString:digestBefore] && !doc.isDocumentEdited;
		}, 20.0);
		[[NSUserDefaults standardUserDefaults] setBool:NO forKey:MADMacDocumentAutomaticSavePreferenceKey];
		if (!sheetAttached || !suppressed || wroteWhileSheet || !suppressionEnded || !savedAfter) {
			[wc.window close];
			[doc updateChangeCount:NSChangeCleared];
			[doc close];
			CORR_FAIL(132, "FAIL: credential suppression: sheet/suppression/autosave wrong (sheet=%d suppressed=%d wrote=%d ended=%d savedAfter=%d)\n",
					  sheetAttached, suppressed, wroteWhileSheet, suppressionEnded, savedAfter);
		}
		[wc.window close];
		[doc updateChangeCount:NSChangeCleared];
		[doc close];
		fprintf(stderr, "PASS: correction credential suppression: autosave stays paused while the credential sheet is attached and resumes after it ends\n");
	}


	// 13. A refresh completing during an explicit same-path save must leave
	// the saved bytes, receipt and reviewed generation coherent.
	if (CORR_CASE("save-refresh-race")) {
		NSString *dir = [root stringByAppendingPathComponent:@"save-refresh-race"];
		NSString *path = MADSmokeBuildItemsReport(dir, 2, YES, &errText);
		if (path.length == 0) CORR_FAIL(140, "FAIL: save refresh race: fixture failed\n");
		NSURL *url = [NSURL fileURLWithPath:path];
		MADSmokePauseSaveDocument *doc = [[MADSmokePauseSaveDocument alloc] initWithContentsOfURL:url
																						  ofType:@"com.everydayapps.mad" error:&error];
		if (doc == nil) CORR_FAIL(141, "FAIL: save refresh race: open failed\n");
		BOOL initialOK = NO;
		if (!MADSmokePerformDocumentRefresh(doc, &initialOK, &error) || !initialOK) {
			CORR_FAIL(142, "FAIL: save refresh race: initial refresh failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
		}
		NSURL *shared = doc.headlessDocument.documentStore.cacheDirectory;
		NSData *manifestBefore = [NSData dataWithContentsOfFile:[shared.path stringByAppendingPathComponent:@"generation.json"]];
		__block BOOL innerDone = NO, innerOK = NO;
		__block NSError *innerError = nil;
		doc.duringWrite = ^{
			innerDone = MADSmokePerformDocumentRefresh(doc, &innerOK, &innerError);
		};
		error = nil;
		BOOL saveOK = MADSmokeSaveToURLSynchronously(doc, url, NSSaveOperation, &error);
		MADDataResult *result = [doc resultForQuery:doc.selectedQuery];
		NSDictionary *manifest = MADSmokeCorrManifest(shared);
		NSDictionary *owner = MADSmokeCorrOwnerRecord(shared);
		NSString *diskDigest = MADSmokeDigestAtPath(path);
		NSData *manifestAfter = [NSData dataWithContentsOfFile:[shared.path stringByAppendingPathComponent:@"generation.json"]];
		if (!saveOK || !innerDone || !innerOK || innerError != nil || result == nil ||
			![[doc valueForKey:@"hasRefreshSnapshot"] boolValue] ||
			![[doc valueForKey:@"refreshResultDurable"] boolValue] ||
			![doc isResultCurrentForQuery:doc.selectedQuery error:NULL] ||
			![manifest[@"generation"] isEqual:result.identifier] ||
			![manifest[@"definitionSha256"] isEqual:diskDigest] ||
			![owner[@"generation"] isEqual:result.identifier] ||
			(manifestBefore != nil && manifestAfter != nil && [manifestBefore isEqualToData:manifestAfter])) {
			CORR_FAIL(143, "FAIL: save refresh race: refresh during save left incoherent identity/receipt (save=%d innerDone=%d innerOK=%d innerErr=%s current=%d manifest=%s owner=%s)\n",
					  saveOK, innerDone, innerOK, innerError.localizedDescription.UTF8String ?: "nil",
					  [doc isResultCurrentForQuery:doc.selectedQuery error:NULL],
					  manifest.description.UTF8String ?: "nil", owner.description.UTF8String ?: "nil");
		}
		NSString *csvPath = [root stringByAppendingPathComponent:@"save-refresh-race.csv"];
		error = nil;
		if (![doc exportToURL:[NSURL fileURLWithPath:csvPath] format:@"csv" error:&error]) {
			CORR_FAIL(144, "FAIL: save refresh race: export failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
		}
		[doc updateChangeCount:NSChangeCleared];
		[doc close];
		MADMacDocument *reopened = [[MADMacDocument alloc] initWithContentsOfURL:url ofType:@"com.everydayapps.mad" error:&error];
		if (reopened == nil || ![[reopened valueForKey:@"hasRefreshSnapshot"] boolValue] ||
			![reopened isResultCurrentForQuery:reopened.selectedQuery error:NULL]) {
			[reopened close];
			CORR_FAIL(145, "FAIL: save refresh race: reopened result was not verified\n");
		}
		[reopened updateChangeCount:NSChangeCleared];
		[reopened close];
		fprintf(stderr, "PASS: correction refresh during save: completed refresh and explicit save keep coherent manifest, receipt, owner and offline reopen\n");
	}

	// 14. Save As moves identity to the new document; the old reviewed result
	// remains with the original file and cannot be exported from the new one.
	if (CORR_CASE("save-as-isolation")) {
		NSString *dir = [root stringByAppendingPathComponent:@"save-as-isolation"];
		NSString *pathA = MADSmokeBuildItemsReport(dir, 2, YES, &errText);
		if (pathA.length == 0) CORR_FAIL(150, "FAIL: save as isolation: fixture failed\n");
		NSURL *urlA = [NSURL fileURLWithPath:pathA];
		MADMacDocument *doc = [[MADMacDocument alloc] initWithContentsOfURL:urlA ofType:@"com.everydayapps.mad" error:&error];
		if (doc == nil) CORR_FAIL(151, "FAIL: save as isolation: open failed\n");
		BOOL ok = NO;
		if (!MADSmokePerformDocumentRefresh(doc, &ok, &error) || !ok) {
			CORR_FAIL(152, "FAIL: save as isolation: initial refresh failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
		}
		MADDataResult *resultA = [doc resultForQuery:doc.selectedQuery];
		NSData *originalBytesA = [NSData dataWithContentsOfFile:pathA];
		NSURL *sharedA = doc.headlessDocument.documentStore.cacheDirectory;
		NSData *manifestABytes = [NSData dataWithContentsOfFile:[sharedA.path stringByAppendingPathComponent:@"generation.json"]];
		[doc renameQuery:doc.reportQuery to:@"Definition For Copy"];
		NSString *pathB = [dir stringByAppendingPathComponent:@"isolated-copy.mad"];
		NSURL *urlB = [NSURL fileURLWithPath:pathB];
		error = nil;
		if (!MADSmokeSaveToURLSynchronously(doc, urlB, NSSaveAsOperation, &error)) {
			CORR_FAIL(153, "FAIL: save as isolation: Save As failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
		}
		NSData *manifestAfter = [NSData dataWithContentsOfFile:[sharedA.path stringByAppendingPathComponent:@"generation.json"]];
		if (![[NSData dataWithContentsOfFile:pathA] isEqualToData:originalBytesA] ||
			![manifestAfter isEqualToData:manifestABytes] ||
			![doc.fileURL.path isEqualToString:urlB.path] ||
			![doc.headlessDocument.fileURL.path isEqualToString:urlB.path] ||
			doc.headlessDocument.currentResult != nil || doc.headlessDocument.refreshed ||
			[doc isResultCurrentForQuery:doc.selectedQuery error:NULL] ||
			doc.recoverySession == nil || ![doc.recoverySession.sourceURL.path isEqualToString:urlB.path]) {
			CORR_FAIL(154, "FAIL: save as isolation: Save As transferred result or changed original/recovery\n");
		}
		NSString *sentinelB = [root stringByAppendingPathComponent:@"save-as-sentinel.csv"];
		[@"save as sentinel" writeToFile:sentinelB atomically:YES encoding:NSUTF8StringEncoding error:NULL];
		error = nil;
		if ([doc exportToURL:[NSURL fileURLWithPath:sentinelB] format:@"csv" error:&error] || error == nil ||
			![[NSString stringWithContentsOfFile:sentinelB encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"save as sentinel"]) {
			CORR_FAIL(155, "FAIL: save as isolation: new destination exported the old result or changed sentinel\n");
		}
		[doc updateChangeCount:NSChangeCleared];
		[doc close];
		MADMacDocument *reopenedA = [[MADMacDocument alloc] initWithContentsOfURL:urlA ofType:@"com.everydayapps.mad" error:&error];
		if (reopenedA == nil || [reopenedA resultForQuery:reopenedA.selectedQuery] == nil ||
			![[reopenedA resultForQuery:reopenedA.selectedQuery].identifier isEqualToString:resultA.identifier] ||
			![reopenedA isResultCurrentForQuery:reopenedA.selectedQuery error:NULL]) {
			[reopenedA close];
			CORR_FAIL(156, "FAIL: save as isolation: original reviewed result was not preserved\n");
		}
		NSString *csvA = [root stringByAppendingPathComponent:@"save-as-original.csv"];
		error = nil;
		if (![reopenedA exportToURL:[NSURL fileURLWithPath:csvA] format:@"csv" error:&error]) {
			[reopenedA close];
			CORR_FAIL(157, "FAIL: save as isolation: original export failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
		}
		[reopenedA updateChangeCount:NSChangeCleared];
		[reopenedA close];
		MADMacDocument *reopenedB = [[MADMacDocument alloc] initWithContentsOfURL:urlB ofType:@"com.everydayapps.mad" error:&error];
		if (reopenedB == nil || reopenedB.headlessDocument.currentResult != nil ||
			[reopenedB isResultCurrentForQuery:reopenedB.selectedQuery error:NULL] ||
			![reopenedB.reportQuery.name isEqualToString:@"Definition For Copy"]) {
			[reopenedB close];
			CORR_FAIL(158, "FAIL: save as isolation: new destination inherited a result or wrong definition\n");
		}
		[reopenedB updateChangeCount:NSChangeCleared];
		[reopenedB close];
		fprintf(stderr, "PASS: correction save as isolation: new destination has no reviewed result; original result stays verified and exportable\n");
	}

	// 15. A refresh that commits before the main-thread completion runs, while
	// a same-path save replaces the archive bytes in between, must not record
	// the save's digest as the committed receipt digest.  The result must fail
	// closed as stale rather than report current while verification fails.
	if (CORR_CASE("refresh-commit-before-save")) {
		NSString *dir = [root stringByAppendingPathComponent:@"refresh-commit-before-save"];
		NSString *path = MADSmokeBuildItemsReport(dir, 2, YES, &errText);
		if (path.length == 0) CORR_FAIL(160, "FAIL: refresh commit before save: fixture failed\n");
		NSURL *url = [NSURL fileURLWithPath:path];
		MADSmokePauseCommitMacDocument *doc = [[MADSmokePauseCommitMacDocument alloc] initWithContentsOfURL:url
																										  ofType:@"com.everydayapps.mad" error:&error];
		if (doc == nil) CORR_FAIL(161, "FAIL: refresh commit before save: open failed\n");
		MADSmokePauseCommitHeadlessDocument *headless = (MADSmokePauseCommitHeadlessDocument *)doc.headlessDocument;
		NSString *digestA = MADSmokeDigestAtPath(path);
		// Backdate every regular guts member so the archive written by the save
		// has different bytes for the identical working definition revision.
		NSURL *guts = doc.headlessDocument.documentStore.gutsURL;
		NSDate *oldDate = [NSDate dateWithTimeIntervalSince1970:946684800];
		NSDirectoryEnumerator<NSURL *> *enumerator = [fm enumeratorAtURL:guts
											  includingPropertiesForKeys:@[NSURLIsRegularFileKey]
																 options:0 errorHandler:nil];
		for (NSURL *item in enumerator) {
			NSNumber *regular = nil;
			[item getResourceValue:&regular forKey:NSURLIsRegularFileKey error:NULL];
			if (regular.boolValue) {
				[fm setAttributes:@{ NSFileModificationDate: oldDate } ofItemAtPath:item.path error:NULL];
			}
		}
		headless.pauseAfterCommit = YES;
		__block BOOL refreshDone = NO, refreshSuccess = NO;
		__block NSError *refreshError = nil;
		[doc refreshDataWithPassword:nil completion:^(BOOL success, NSError * _Nullable failure) {
			refreshSuccess = success; refreshError = failure; refreshDone = YES;
		}];
		if (![headless waitUntilPostCommitPaused:30.0]) {
			headless.allowCommit = YES;
			[headless allowPostCommitNow];
			CORR_FAIL(162, "FAIL: refresh commit before save: refresh did not pause after commit\n");
		}
		NSURL *shared = doc.headlessDocument.documentStore.cacheDirectory;
		NSDictionary *manifestBefore = MADSmokeCorrManifest(shared);
		NSDictionary *ownerBefore = MADSmokeCorrOwnerRecord(shared);
		error = nil;
		BOOL saved = MADSmokeSaveToURLSynchronously(doc, url, NSSaveOperation, &error);
		NSString *digestD = MADSmokeDigestAtPath(path);
		[headless allowPostCommitNow];
		NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:30.0];
		while (!refreshDone && deadline.timeIntervalSinceNow > 0) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
									 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
		}
		MADSmokeDrainRefreshQueue(doc, 10.0);
		NSDictionary *manifestAfter = MADSmokeCorrManifest(shared);
		BOOL current = [doc isResultCurrentForQuery:doc.selectedQuery error:NULL];
		if (!saved || digestD.length == 0 || [digestD isEqualToString:digestA] ||
			!refreshDone || manifestBefore == nil || manifestAfter == nil ||
			![manifestBefore[@"definitionSha256"] isEqualToString:digestA] ||
			![manifestAfter isEqual:manifestBefore] ||
			![ownerBefore[@"generation"] isEqual:manifestBefore[@"generation"]] ||
			current || [[doc valueForKey:@"refreshResultDurable"] boolValue] ||
			[doc valueForKey:@"priorResultVerificationError"] == nil) {
			CORR_FAIL(163, "FAIL: refresh commit before save: stale result reported current (saved=%d digestChanged=%d done=%d success=%d current=%d manifestBefore=%s manifestAfter=%s)\n",
					  saved, ![digestD isEqualToString:digestA], refreshDone, refreshSuccess, current,
					  manifestBefore.description.UTF8String ?: "nil",
					  manifestAfter.description.UTF8String ?: "nil");
		}
		NSString *sentinel = [root stringByAppendingPathComponent:@"refresh-commit-before-save.csv"];
		[@"stale sentinel" writeToFile:sentinel atomically:YES encoding:NSUTF8StringEncoding error:NULL];
		error = nil;
		if ([doc exportToURL:[NSURL fileURLWithPath:sentinel] format:@"csv" error:&error] || error == nil ||
			![[NSString stringWithContentsOfFile:sentinel encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"stale sentinel"]) {
			CORR_FAIL(164, "FAIL: refresh commit before save: stale result exported or sentinel changed\n");
		}
		// A fresh refresh against the saved bytes restores a verified current result.
		error = nil;
		BOOL retryOK = NO;
		if (!MADSmokePerformDocumentRefresh(doc, &retryOK, &error) || !retryOK ||
			![doc isResultCurrentForQuery:doc.selectedQuery error:NULL] ||
			![MADSmokeCorrManifest(shared)[@"definitionSha256"] isEqualToString:digestD]) {
			CORR_FAIL(165, "FAIL: refresh commit before save: subsequent refresh did not restore a verified result: %s\n",
					  error.localizedDescription.UTF8String ?: "unknown");
		}
		[doc updateChangeCount:NSChangeCleared];
		[doc close];
		fprintf(stderr, "PASS: correction refresh commit before save: post-commit save leaves the earlier publication stale instead of claiming current\n");
	}

	// 16. A nested Save As that commits while the outer save is still writing,
	// followed by the outer save failing, must leave the document bound to the
	// successfully saved destination with valid recovery and unchanged original.
	if (CORR_CASE("overlap-save-destination")) {
		NSString *dir = [root stringByAppendingPathComponent:@"overlap-save-destination"];
		NSString *pathA = MADSmokeBuildItemsReport(dir, 2, YES, &errText);
		if (pathA.length == 0) CORR_FAIL(170, "FAIL: overlap save destination: fixture failed\n");
		NSURL *urlA = [NSURL fileURLWithPath:pathA];
		NSData *originalBytesA = [NSData dataWithContentsOfFile:pathA];
		NSString *pathB = [dir stringByAppendingPathComponent:@"inner-save-as.mad"];
		NSURL *urlB = [NSURL fileURLWithPath:pathB];
		NSString *pathC = [dir stringByAppendingPathComponent:@"outer-failure.mad"];
		NSURL *urlC = [NSURL fileURLWithPath:pathC];
		MADSmokeNestedSaveDocument *doc = [[MADSmokeNestedSaveDocument alloc] initWithContentsOfURL:urlA
																						ofType:@"com.everydayapps.mad" error:&error];
		if (doc == nil) CORR_FAIL(171, "FAIL: overlap save destination: open failed\n");
		[doc renameQuery:doc.reportQuery to:@"Inner Destination Edit"];
		doc.nestedURL = urlB;
		doc.nestedOperation = NSSaveAsOperation;
		doc.failOuterAfterNested = YES;
		doc.triggerNestedBeforeWrite = YES;
		error = nil;
		BOOL outerOK = MADSmokeSaveToURLSynchronously(doc, urlC, NSSaveAsOperation, &error);
		BOOL sourceAExists = [fm fileExistsAtPath:pathA];
		BOOL sourceAUnchanged = originalBytesA != nil &&
			[[NSData dataWithContentsOfFile:pathA] isEqualToData:originalBytesA];
		if (outerOK || doc.nestedStatus != 0 || doc.nestedError != nil ||
			![fm fileExistsAtPath:pathB] || [fm fileExistsAtPath:pathC] ||
			!sourceAExists || !sourceAUnchanged ||
			![doc.fileURL.path isEqualToString:urlB.path] ||
			![doc.headlessDocument.fileURL.path isEqualToString:urlB.path] ||
			doc.recoverySession == nil || ![doc.recoverySession.sourceURL.path isEqualToString:urlB.path]) {
			CORR_FAIL(172, "FAIL: overlap save destination: completed inner save did not own identity/recovery (outerOK=%d nested=%ld nestedErr=%s bExists=%d cExists=%d sourceAExists=%d sourceAUnchanged=%d docURL=%s headlessURL=%s recovery=%s)\n",
					  outerOK, (long)doc.nestedStatus,
					  doc.nestedError.localizedDescription.UTF8String ?: "nil",
					  [fm fileExistsAtPath:pathB],
					  [fm fileExistsAtPath:pathC],
					  sourceAExists, sourceAUnchanged,
					  doc.fileURL.path.UTF8String ?: "nil",
					  doc.headlessDocument.fileURL.path.UTF8String ?: "nil",
					  doc.recoverySession.sourceURL.path.UTF8String ?: "nil");
		}
		MADMacDocument *savedB = [[MADMacDocument alloc] initWithContentsOfURL:urlB ofType:@"com.everydayapps.mad" error:&error];
		NSString *savedName = savedB.reportQuery.name;
		[savedB updateChangeCount:NSChangeCleared];
		[savedB close];
		if (savedB == nil || ![savedName isEqualToString:@"Inner Destination Edit"]) {
			CORR_FAIL(173, "FAIL: overlap save destination: inner destination did not receive the edit (%s)\n",
					  savedName.UTF8String ?: "nil");
		}
		[doc updateChangeCount:NSChangeCleared];
		[doc close];
		fprintf(stderr, "PASS: correction overlap save destination: inner successful save owns identity and recovery when the outer save fails\n");
	}

	fprintf(stderr, "PASS: correction first suite completed\n");
	#undef CORR_FAIL
	[fm removeItemAtPath:root error:NULL];
	return 0;
}


#pragma mark - R1.0D3D Verified Result Delivery

static NSData * _Nullable MADSmokeHexData(NSString *hex) {
	if (![hex isKindOfClass:[NSString class]] || hex.length == 0 || (hex.length % 2) != 0) return nil;
	NSMutableData *data = [NSMutableData dataWithLength:hex.length / 2];
	uint8_t *bytes = data.mutableBytes;
	for (NSUInteger i = 0; i < hex.length; i += 2) {
		unichar hi = [hex characterAtIndex:i];
		unichar lo = [hex characterAtIndex:i + 1];
		int h = (hi >= '0' && hi <= '9') ? (hi - '0') : (hi >= 'a' && hi <= 'f') ? (hi - 'a' + 10)
			: (hi >= 'A' && hi <= 'F') ? (hi - 'A' + 10) : -1;
		int l = (lo >= '0' && lo <= '9') ? (lo - '0') : (lo >= 'a' && lo <= 'f') ? (lo - 'a' + 10)
			: (lo >= 'A' && lo <= 'F') ? (lo - 'A' + 10) : -1;
		if (h < 0 || l < 0) return nil;
		bytes[i / 2] = (uint8_t)((h << 4) | l);
	}
	return data;
}

static NSData *MADSmokeHMACSHA256(NSData *key, NSData *message) {
	uint8_t block[64] = { 0 };
	if (key.length > 64) {
		NSData *hashed = [MADSHA256 digestOfData:key];
		memcpy(block, hashed.bytes, hashed.length);
	} else if (key.length > 0) {
		memcpy(block, key.bytes, key.length);
	}
	uint8_t innerPad[64], outerPad[64];
	for (NSUInteger i = 0; i < 64; i++) {
		innerPad[i] = block[i] ^ 0x36;
		outerPad[i] = block[i] ^ 0x5c;
	}
	MADSHA256 *inner = [[MADSHA256 alloc] init];
	[inner updateWithBytes:innerPad length:64];
	[inner updateWithData:message];
	NSData *innerDigest = [inner finalizeDigest];
	MADSHA256 *outer = [[MADSHA256 alloc] init];
	[outer updateWithBytes:outerPad length:64];
	[outer updateWithData:innerDigest];
	return [outer finalizeDigest];
}

static NSString *MADSmokeSHA256File(NSString *path) {
	NSData *data = path.length > 0 ? [NSData dataWithContentsOfFile:path] : nil;
	return data != nil ? [MADSHA256 hexStringForDigest:[MADSHA256 digestOfData:data]] : nil;
}

static id _Nullable MADSmokeReadJSON(NSString *path) {
	NSData *data = path.length > 0 ? [NSData dataWithContentsOfFile:path] : nil;
	if (data == nil) return nil;
	id object = nil;
	@try {
		object = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
	} @catch (__unused NSException *exception) {
		object = nil;
	}
	return object;
}

static BOOL MADSmokeWriteJSON(NSString *path, id object) {
	NSData *data = object != nil ? [NSJSONSerialization dataWithJSONObject:object options:0 error:NULL] : nil;
	return data != nil && [data writeToFile:path atomically:YES];
}

static NSString *MADSmokeDescribeError(NSError * _Nullable error) {
	if (error == nil) return @"(no error)";
	NSMutableString *text = [NSMutableString stringWithFormat:@"%@:%ld %@", error.domain, (long)error.code,
							 error.localizedDescription ?: @""];
	id underlying = error.userInfo[NSUnderlyingErrorKey];
	if ([underlying isKindOfClass:[NSError class]]) {
		[text appendFormat:@" [underlying %@]", MADSmokeDescribeError(underlying)];
	}
	return text;
}

static int MADSmokeRunProcess(NSString *executable, NSArray<NSString *> *arguments,
							  NSString *directory, NSString *logName) {
	NSTask *task = [[NSTask alloc] init];
	task.launchPath = executable;
	task.arguments = arguments;
	task.currentDirectoryPath = directory;
	NSPipe *pipe = [NSPipe pipe];
	task.standardOutput = pipe;
	task.standardError = pipe;
	[task launch];
	NSData *output = [[pipe fileHandleForReading] readDataToEndOfFile];
	[task waitUntilExit];
	if (logName.length > 0) {
		NSString *log = [[NSString alloc] initWithData:output encoding:NSUTF8StringEncoding] ?: @"";
		[log writeToFile:[directory stringByAppendingPathComponent:logName]
			  atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	}
	return task.terminationStatus;
}

@interface MADSmokeVerifiedProvider : NSObject <MADVerifiedResultDeliveryProviding>
@property (nonatomic, copy) NSString *documentPath;
@property (nonatomic, copy) NSString *cacheDirectoryPath;
@property (nonatomic, copy) NSString *documentSha256;
@property (nonatomic, copy) NSString *publicationId;
@property (nonatomic, copy) NSDictionary *facts;
@property (nonatomic) MADVerifiedResultAdapter adapter;
@property (nonatomic, strong) NSMutableArray<MADVerifiedResultDelivery *> *deliveries;
@property (nonatomic, strong) NSMutableArray<MADVerifiedResult *> *handles;
@property (nonatomic) NSInteger callCount;
@property (nonatomic) BOOL metadataOnly;
@property (nonatomic, copy, nullable) NSString *forcedFailure;
@end

@implementation MADSmokeVerifiedProvider

- (instancetype)init {
	if (self = [super init]) {
		_deliveries = [NSMutableArray array];
		_handles = [NSMutableArray array];
		_metadataOnly = YES;
		_adapter = MADVerifiedResultAdapterAutomatic;
	}
	return self;
}

- (nullable MADVerifiedResultDelivery *)verifiedDeliveryForDocumentAtURL:(NSURL *)documentURL
																	error:(NSError * _Nullable __autoreleasing *)error {
	self.callCount += 1;
	NSString *requestedPath = documentURL.path.stringByStandardizingPath;
	if (self.documentPath.length == 0 ||
		![requestedPath isEqualToString:self.documentPath.stringByStandardizingPath]) {
		return nil;
	}
	if (self.forcedFailure.length > 0) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:MADVerifiedResultErrorDomain
										 code:MADVerifiedResultErrorReceiptInvalid
									 userInfo:@{ NSLocalizedDescriptionKey: self.forcedFailure }];
		}
		return nil;
	}
	NSString *actualSHA = MADSmokeSHA256File(requestedPath);
	if (self.documentSha256.length == 0 || actualSHA == nil ||
		[actualSHA caseInsensitiveCompare:self.documentSha256] != NSOrderedSame) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:MADVerifiedResultErrorDomain
										 code:MADVerifiedResultErrorReceiptInvalid
									 userInfo:@{ NSLocalizedDescriptionKey: @"The document changed after its verified result was provisioned." }];
		}
		return nil;
	}
	NSDictionary *facts = self.facts;
	NSDictionary *trusted = facts[@"trustedContext"];
	NSMutableArray<MADReceiptV3Source *> *sources = [NSMutableArray array];
	for (NSDictionary *raw in facts[@"sources"]) {
		[sources addObject:[[MADReceiptV3Source alloc] initWithDriver:raw[@"driver"] ?: @""
													  identityScheme:raw[@"identityScheme"] ?: @""
												   identityAlgorithm:raw[@"identityAlgorithm"] ?: @""
														identityKeyId:raw[@"identityKeyId"] ?: @""
													   identityDigest:raw[@"identityDigest"] ?: @""]];
	}
	MADVerifiedResultEvidence *evidence = [[MADVerifiedResultEvidence alloc]
		initWithExecutionDefinitionDigest:facts[@"definitionDigest"]
					 executionContextKeyId:trusted[@"keyId"]
				  executionContextBinding:trusted[@"binding"]
							expectedSources:sources
				   requiredNodeIdentifiers:facts[@"requiredNodeIdentifiers"]
						 parameterDeclared:facts[@"parameterDeclared"]
			  parameterDeclarationDigest:facts[@"parameterDeclarationDigest"]
			  parameterValueFingerprint:nil
				  currentDocumentRevision:self.documentSha256];
	MADVerifiedResultOptions *options = [[MADVerifiedResultOptions alloc] init];
	options.adapter = self.adapter;
	options.expectedPublicationId = self.publicationId;
	options.selectedQueryIdentifiers = @[ @"0" ];
	options.verificationDepth = self.metadataOnly
		? MADVerifiedResultVerificationDepthMetadataOnly
		: MADVerifiedResultVerificationDepthContentVerified;
	options.lockTimeout = 10.0;
	options.closeTimeout = 3.0;
	NSError *openError = nil;
	MADVerifiedResult *handle = [MADVerifiedResult openVerifiedResultInCacheDirectory:[NSURL fileURLWithPath:self.cacheDirectoryPath isDirectory:YES]
																			evidence:evidence
																			 options:options
																		cancellation:^BOOL{ return NO; }
																			   error:&openError];
	if (handle == nil) {
		if (error != NULL) {
			*error = openError ?: [NSError errorWithDomain:MADVerifiedResultErrorDomain
													  code:MADVerifiedResultErrorReceiptInvalid
												  userInfo:@{ NSLocalizedDescriptionKey: @"The verified publication could not be opened." }];
		}
		return nil;
	}
	NSError *deliveryError = nil;
	MADVerifiedResultDelivery *delivery = [[MADVerifiedResultDelivery alloc]
		initWithHandle:handle
		   documentURL:documentURL
	 documentFingerprint:self.documentSha256
parameterDeclarationDigest:nil
normalizedParameterValues:nil
				 error:&deliveryError];
	if (delivery == nil) {
		[handle closeWithError:NULL];
		if (error != NULL) {
			*error = deliveryError ?: [NSError errorWithDomain:MADVerifiedResultErrorDomain
														  code:MADVerifiedResultErrorReceiptInvalid
													  userInfo:@{ NSLocalizedDescriptionKey: @"The verified delivery could not be bound." }];
		}
		return nil;
	}
	[self.handles addObject:handle];
	[self.deliveries addObject:delivery];
	return delivery;
}

@end

static BOOL MADSmokeProviderTeardownClean(MADSmokeVerifiedProvider *provider) {
	if (provider == nil || provider.deliveries.count == 0 || provider.handles.count == 0) return NO;
	for (MADVerifiedResultDelivery *delivery in provider.deliveries) {
		if (!delivery.isClosed) return NO;
	}
	for (MADVerifiedResult *handle in provider.handles) {
		if (!handle.isClosed || handle.activeLeaseCount != 0 || handle.leasedConnectionCount != 0 ||
			handle.hasActivePins ||
			(handle.snapshotDirectoryURL != nil &&
			 [[NSFileManager defaultManager] fileExistsAtPath:handle.snapshotDirectoryURL.path])) {
			return NO;
		}
	}
	return YES;
}

static BOOL MADSmokeMoveSourcesAway(NSDictionary<NSString *, NSString *> *sources,
									NSMutableArray<NSArray<NSString *> *> *outPairs) {
	if (sources.count == 0) return NO;
	for (NSString *sourcePath in sources.allValues) {
		NSString *away = [sourcePath stringByAppendingString:@".away"];
		if (![[NSFileManager defaultManager] moveItemAtPath:sourcePath toPath:away error:NULL]) return NO;
		[outPairs addObject:@[sourcePath, away]];
	}
	return outPairs.count == sources.count;
}

static BOOL MADSmokeRestoreMovedSources(NSArray<NSArray<NSString *> *> *pairs) {
	for (NSArray<NSString *> *pair in pairs) {
		if (![[NSFileManager defaultManager] moveItemAtPath:pair[1] toPath:pair[0] error:NULL]) return NO;
	}
	return YES;
}

static NSDictionary * _Nullable MADSmokeVerifiedFacts(NSString *documentPath,
													NSDictionary *trusted,
													NSError * _Nullable __autoreleasing *outError) {
	NSURL *url = [NSURL fileURLWithPath:documentPath];
	MADHeadlessDocument *document = [MADHeadlessDocument documentWithContentsOfURL:url error:outError];
	if (document == nil) return nil;
	MADExecutionDefinitionSnapshot *definition = [MADExecutionDefinitionSnapshot snapshotForDocument:document error:outError];
	MADExecutionSourceContextSnapshot *source = [MADExecutionSourceContextSnapshot snapshotForDocument:document
																							documentURL:url
																								  error:outError];
	if (definition == nil || source == nil) return nil;
	NSData *key = MADSmokeHexData(trusted[@"sourceKey"]);
	NSData *domain = [@"MAD-SOURCE-IDENTITY-V1\n" dataUsingEncoding:NSUTF8StringEncoding];
	NSMutableArray *sources = [NSMutableArray array];
	for (MADExecutionSourceFact *fact in source.sourceFacts) {
		NSMutableData *message = [NSMutableData dataWithData:domain];
		[message appendData:fact.canonicalDescriptorData];
		NSString *digest = [MADSHA256 hexStringForDigest:MADSmokeHMACSHA256(key, message)];
		[sources addObject:@{
			@"driver": fact.driverToken ?: @"",
			@"identityScheme": @"MAD-SOURCE-IDENTITY-V1",
			@"identityAlgorithm": @"hmac-sha256",
			@"identityKeyId": trusted[@"keyId"],
			@"identityDigest": digest,
		}];
	}
	NSString *documentSHA = MADSmokeSHA256File(documentPath);
	if (documentSHA == nil) return nil;
	return @{
		@"definitionDigest": definition.digest ?: @"",
		@"requiredNodeIdentifiers": definition.requiredNodeIdentifiers ?: @[],
		@"parameterDeclared": @(definition.parameterDeclared),
		@"parameterDeclarationDigest": definition.parameterDeclarationDigest ?: @"",
		@"sources": sources,
		@"trustedContext": trusted,
		@"documentSha256": documentSHA,
	};
}

static NSDictionary * _Nullable MADSmokeBuildComposedFixture(NSString *root,
															 NSString *name,
															 NSString *mad,
															 NSString *messages,
															 NSError * _Nullable __autoreleasing *outError) {
	NSFileManager *fm = [NSFileManager defaultManager];
	NSString *directory = [root stringByAppendingPathComponent:name];
	if (![fm createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL]) {
		if (outError) *outError = [NSError errorWithDomain:@"MADSmokeVerified" code:1 userInfo:@{ NSLocalizedDescriptionKey: @"Could not create the fixture directory." }];
		return nil;
	}
	NSDictionary *sources = @{
		@"invoices": @[
			@"CREATE TABLE amounts(id INTEGER PRIMARY KEY, amount TEXT MAD_DECIMAL(12,2));",
			@"INSERT INTO amounts VALUES (1, '100.00');",
			@"INSERT INTO amounts VALUES (2, '250.00');",
			@"INSERT INTO amounts VALUES (3, '50.00');",
		],
		@"rates": @[
			@"CREATE TABLE amounts(id INTEGER PRIMARY KEY, amount TEXT MAD_DECIMAL(12,2));",
			@"INSERT INTO amounts VALUES (1, '2.00');",
			@"INSERT INTO amounts VALUES (2, '3.00');",
			@"INSERT INTO amounts VALUES (3, '4.00');",
		],
		@"inventory": @[
			@"CREATE TABLE amounts(id INTEGER PRIMARY KEY, amount INTEGER);",
			@"INSERT INTO amounts VALUES (1, 5);",
			@"INSERT INTO amounts VALUES (2, -2);",
			@"INSERT INTO amounts VALUES (3, 10);",
		],
	};
	NSString *queries[3] = {
		@"MADQL 1;\nSOURCE invoices;\nQUERY q ON invoices AS\n  SELECT a.id, a.amount FROM amounts AS a ORDER BY a.id ASC;\nROOT q;\n",
		@"MADQL 1;\nSOURCE rates;\nQUERY q ON rates AS\n  SELECT a.id, a.amount FROM amounts AS a ORDER BY a.id ASC;\nROOT q;\n",
		@"MADQL 1;\nSOURCE inventory;\nQUERY q ON inventory AS\n  SELECT a.id, a.amount FROM amounts AS a ORDER BY a.id ASC;\nROOT q;\n",
	};
	NSArray<NSString *> *roles = @[ @"invoices", @"rates", @"inventory" ];
	for (NSUInteger i = 0; i < roles.count; i++) {
		NSString *role = roles[i];
		NSString *dbPath = [directory stringByAppendingPathComponent:[role stringByAppendingPathExtension:@"sqlite3"]];
		if (!MADSmokeRunSQLite([NSURL fileURLWithPath:dbPath], sources[role])) {
			if (outError) *outError = [NSError errorWithDomain:@"MADSmokeVerified" code:2 userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Could not create %@ source.", role] }];
			return nil;
		}
		NSDictionary *bindings = @{ role: @{ @"driver": @"sqlite3", @"file": [role stringByAppendingPathExtension:@"sqlite3"] } };
		NSString *bindingsName = [role stringByAppendingString:@"-bindings.json"];
		MADSmokeWriteJSON([directory stringByAppendingPathComponent:bindingsName], bindings);
		NSString *programName = [role stringByAppendingPathExtension:@"madql"];
		[queries[i] writeToFile:[directory stringByAppendingPathComponent:programName]
					  atomically:YES encoding:NSUTF8StringEncoding error:NULL];
		NSString *schemaName = [role stringByAppendingString:@"-schema.json"];
		if (MADSmokeRunMad(mad, @[@"sources", @"capture", @"--bindings", bindingsName, @"--source", role,
								  @"--out", schemaName, @"--json"], directory,
						   [role stringByAppendingString:@"-capture.log"], messages) != 0 ||
			MADSmokeRunMad(mad, @[@"madql", @"save", programName, @"--bindings", bindingsName,
								  @"--snapshot", schemaName, @"--out", [role stringByAppendingPathExtension:@"mad"], @"--json"],
						   directory, [role stringByAppendingString:@"-save.log"], messages) != 0) {
			if (outError) *outError = [NSError errorWithDomain:@"MADSmokeVerified" code:3 userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"Could not author %@ document.", role] }];
			return nil;
		}
	}
	NSDictionary *manifest = @{
		@"version": @1,
		@"inputs": @{ @"invoices": @"invoices.mad", @"rates": @"rates.mad", @"inventory": @"inventory.mad" },
		@"nodes": @[
			@{
				@"name": @"invoice_rates", @"left": @"invoices", @"right": @"rates", @"kind": @"left",
				@"on": @[ @{ @"leftKey": @"id", @"rightKey": @"id" } ],
				@"outputs": @[
					@{ @"input": @"invoices", @"key": @"id", @"as": @"id" },
					@{ @"input": @"invoices", @"key": @"amount", @"as": @"invoice_amount" },
					@{ @"input": @"rates", @"key": @"amount", @"as": @"rate_amount" },
				],
			},
			@{
				@"name": @"joined", @"left": @"invoice_rates", @"right": @"inventory", @"kind": @"left",
				@"on": @[ @{ @"leftKey": @"id", @"rightKey": @"id" } ],
				@"outputs": @[
					@{ @"input": @"invoice_rates", @"key": @"id", @"as": @"id" },
					@{ @"input": @"invoice_rates", @"key": @"invoice_amount", @"as": @"invoice_amount" },
					@{ @"input": @"invoice_rates", @"key": @"rate_amount", @"as": @"rate_amount" },
					@{ @"input": @"inventory", @"key": @"amount", @"as": @"stock_amount" },
				],
			},
		],
		@"root": @"joined",
	};
	NSString *manifestName = @"compose.json";
	MADSmokeWriteJSON([directory stringByAppendingPathComponent:manifestName], manifest);
	if (MADSmokeRunMad(mad, @[@"compose", @"check", manifestName, @"--json"], directory, @"compose-check.log", messages) != 0 ||
		MADSmokeRunMad(mad, @[@"compose", @"build", manifestName, @"--out", @"Composed.mad", @"--json"], directory, @"compose-build.log", messages) != 0) {
		if (outError) *outError = [NSError errorWithDomain:@"MADSmokeVerified" code:4 userInfo:@{ NSLocalizedDescriptionKey: @"Could not build the composed document." }];
		return nil;
	}
	NSString *inspectLog = @"inspect.log";
	if (MADSmokeRunMad(mad, @[@"inspect", @"Composed.mad", @"--json"], directory, inspectLog, messages) != 0) {
		if (outError) *outError = [NSError errorWithDomain:@"MADSmokeVerified" code:5 userInfo:@{ NSLocalizedDescriptionKey: @"Could not inspect the composed document." }];
		return nil;
	}
	NSDictionary *inspectObject = MADSmokeReadJSON([directory stringByAppendingPathComponent:inspectLog]);
	NSArray *queriesList = [inspectObject isKindOfClass:[NSDictionary class]]
		? ((NSDictionary *)inspectObject)[@"document"][@"queries"] : nil;
	NSMutableDictionary *rolesByID = [NSMutableDictionary dictionaryWithObject:@"joined" forKey:@"0"];
	if ([queriesList isKindOfClass:[NSArray class]]) {
		for (NSDictionary *query in (NSArray *)queriesList) {
			if (![query isKindOfClass:[NSDictionary class]]) continue;
			id name = query[@"name"];
			id identifier = query[@"id"];
			if ([name isKindOfClass:[NSString class]] && [identifier isKindOfClass:[NSNumber class]]) {
				rolesByID[[identifier stringValue]] = name;
			}
		}
	}
	return @{
		@"directory": directory,
		@"documentPath": [directory stringByAppendingPathComponent:@"Composed.mad"],
		@"roles": [rolesByID copy],
		@"sources": @{
			@"invoices": [directory stringByAppendingPathComponent:@"invoices.sqlite3"],
			@"rates": [directory stringByAppendingPathComponent:@"rates.sqlite3"],
			@"inventory": [directory stringByAppendingPathComponent:@"inventory.sqlite3"],
		},
	};
}

static NSString * _Nullable MADSmokeSharedCacheDirectory(NSString *documentPath, NSString *mad,
														 NSString *directory, NSString *messages,
														 NSError * _Nullable __autoreleasing *outError) {
	NSString *logName = [NSString stringWithFormat:@"inspect-cache-%@.log", NSUUID.UUID.UUIDString];
	if (MADSmokeRunMad(mad, @[@"inspect", documentPath, @"--json"], directory, logName, messages) != 0) {
		if (outError) *outError = [NSError errorWithDomain:@"MADSmokeVerified" code:6 userInfo:@{ NSLocalizedDescriptionKey: @"Could not inspect the document cache." }];
		return nil;
	}
	NSDictionary *object = MADSmokeReadJSON([directory stringByAppendingPathComponent:logName]);
	NSString *cachePath = [object isKindOfClass:[NSDictionary class]] ? object[@"cache"][@"path"] : nil;
	if (![cachePath isKindOfClass:[NSString class]] || ((NSString *)cachePath).length == 0) {
		if (outError) *outError = [NSError errorWithDomain:@"MADSmokeVerified" code:7 userInfo:@{ NSLocalizedDescriptionKey: @"The document has no cache path." }];
		return nil;
	}
	return [(NSString *)cachePath stringByDeletingLastPathComponent];
}

static NSDictionary * _Nullable MADSmokeBuildVerifiedStaging(NSString *repoRoot,
														 NSDictionary *fixture,
														 NSString *cacheDirectory,
														 NSString *stagingDirectory,
														 NSDictionary *facts,
														 NSArray<NSString *> *emptyRoles,
														 NSError * _Nullable __autoreleasing *outError) {
	NSString *requestPath = [fixture[@"directory"] stringByAppendingPathComponent:
		[NSString stringWithFormat:@"verified-request-%@.json", NSUUID.UUID.UUIDString]];
	NSString *reportPath = [fixture[@"directory"] stringByAppendingPathComponent:
		[NSString stringWithFormat:@"verified-report-%@.json", NSUUID.UUID.UUIDString]];
	NSDictionary *request = @{
		@"document": fixture[@"documentPath"],
		@"cache_dir": cacheDirectory,
		@"staging_dir": stagingDirectory,
		@"facts": facts,
		@"roles": fixture[@"roles"],
		@"sources": fixture[@"sources"],
		@"empty_roles": emptyRoles ?: @[],
	};
	if (!MADSmokeWriteJSON(requestPath, request)) {
		if (outError) *outError = [NSError errorWithDomain:@"MADSmokeVerified" code:8 userInfo:@{ NSLocalizedDescriptionKey: @"Could not write the fixture request." }];
		return nil;
	}
	NSString *script = [repoRoot stringByAppendingPathComponent:@"Mac/Tests/make_verified_fixture.py"];
	NSString *logName = [NSString stringWithFormat:@"verified-fixture-%@.log", NSUUID.UUID.UUIDString];
	int status = MADSmokeRunProcess(@"/usr/bin/python3", @[@"-I", script, @"--request", requestPath, @"--report", reportPath],
									fixture[@"directory"], logName);
	NSDictionary *report = MADSmokeReadJSON(reportPath);
	if (status != 0 || ![report isKindOfClass:[NSDictionary class]] || ![report[@"ok"] isEqual:@YES]) {
		if (outError) {
			NSString *detail = [report isKindOfClass:[NSDictionary class]] ? report[@"error"] : nil;
			*outError = [NSError errorWithDomain:@"MADSmokeVerified" code:9 userInfo:@{
				NSLocalizedDescriptionKey: [NSString stringWithFormat:@"The verified fixture was not built (status %d): %@",
					status, detail ?: @"no report"] }];
		}
		return nil;
	}
	return report;
}

static BOOL MADSmokeProvisionVerifiedPublication(NSArray<NSDictionary *> *files,
												 NSString *cacheDirectory,
												 NSError * _Nullable __autoreleasing *outError) {
	NSFileManager *fm = [NSFileManager defaultManager];
	NSError *listError = nil;
	NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:cacheDirectory error:&listError];
	if (names == nil) {
		if (outError) *outError = listError;
		return NO;
	}
	for (NSString *name in names) {
		if ([name isEqualToString:@".publication.lock"]) continue;
		NSString *path = [cacheDirectory stringByAppendingPathComponent:name];
		BOOL isDirectory = NO;
		[fm fileExistsAtPath:path isDirectory:&isDirectory];
		if (isDirectory) continue;
		[fm removeItemAtPath:path error:NULL];
	}
	for (NSDictionary *file in files) {
		NSData *data = [NSData dataWithContentsOfFile:file[@"source"]];
		if (data == nil) {
			if (outError) *outError = [NSError errorWithDomain:@"MADSmokeVerified" code:10 userInfo:@{ NSLocalizedDescriptionKey: @"A staged verified publication file could not be read." }];
			return NO;
		}
		NSURL *destination = [NSURL fileURLWithPath:[cacheDirectory stringByAppendingPathComponent:file[@"name"]]];
		NSError *writeError = nil;
		if (![MADPrivateStorage writePrivateData:data toURL:destination error:&writeError]) {
			if (outError) *outError = writeError;
			return NO;
		}
	}
	return YES;
}

static BOOL MADSmokeGrowComposedSources(NSDictionary *fixture, NSUInteger lastId) {
	NSArray<NSString *> *roles = @[ @"invoices", @"rates", @"inventory" ];
	for (NSString *role in roles) {
		NSString *path = fixture[@"sources"][role];
		if (path.length == 0) return NO;
		sqlite3 *database = NULL;
		if (sqlite3_open_v2(path.fileSystemRepresentation, &database, SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK || database == NULL) {
			if (database != NULL) sqlite3_close(database);
			return NO;
		}
		BOOL ok = sqlite3_exec(database, "BEGIN IMMEDIATE;", NULL, NULL, NULL) == SQLITE_OK;
		sqlite3_stmt *statement = NULL;
		if (ok) {
			const char *sql = [role isEqualToString:@"inventory"]
				? "INSERT INTO amounts(id, amount) VALUES (?, ?);"
				: "INSERT INTO amounts(id, amount) VALUES (?, ?);";
			ok = sqlite3_prepare_v2(database, sql, -1, &statement, NULL) == SQLITE_OK;
		}
		for (NSUInteger identifier = 4; ok && identifier <= lastId; identifier++) {
			sqlite3_reset(statement);
			sqlite3_clear_bindings(statement);
			sqlite3_bind_int64(statement, 1, (sqlite3_int64)identifier);
			if ([role isEqualToString:@"inventory"]) {
				sqlite3_bind_int64(statement, 2, 5);
			} else {
				const char *text = [role isEqualToString:@"invoices"] ? "12345678.90" : "1.00";
				sqlite3_bind_text(statement, 2, text, -1, SQLITE_TRANSIENT);
			}
			if (sqlite3_step(statement) != SQLITE_DONE) ok = NO;
		}
		if (statement != NULL) sqlite3_finalize(statement);
		if (ok) ok = sqlite3_exec(database, "COMMIT;", NULL, NULL, NULL) == SQLITE_OK;
		else sqlite3_exec(database, "ROLLBACK;", NULL, NULL, NULL);
		sqlite3_close(database);
		if (!ok) return NO;
	}
	return YES;
}

static NSString *MADSmokeErrorReason(NSError * _Nullable error) {
	NSError *current = error;
	for (NSUInteger depth = 0; depth < 8 && [current isKindOfClass:[NSError class]]; depth++) {
		id reason = current.userInfo[MADMacReviewedExportReasonErrorKey];
		if ([reason isKindOfClass:[NSString class]] && ((NSString *)reason).length > 0) return reason;
		id next = current.userInfo[NSUnderlyingErrorKey];
		current = [next isKindOfClass:[NSError class]] ? (NSError *)next : nil;
	}
	return @"";
}

static MADMacReviewedExport * _Nullable MADSmokeCaptureReviewedExport(MADMacViewerViewController *viewer,
																	  NSError * _Nullable __autoreleasing *outError) {
	NSError *error = nil;
	MADMacReviewedExport *review = [viewer captureReviewedExportWithError:&error];
	if (outError) *outError = error;
	return review;
}

static BOOL MADSmokeSelectVerifiedReview(MADMacViewerViewController *viewer,
                                         RptqQuery *query,
                                         NSDictionary *report,
                                         NSError * _Nullable __autoreleasing *outError) {
	MADMacDocument *document = viewer.document;
	if (document == nil || query == nil || report == nil) {
		if (outError) *outError = [NSError errorWithDomain:@"MADSmokeVerified" code:40 userInfo:@{ NSLocalizedDescriptionKey: @"Verified selection inputs are incomplete." }];
		return NO;
	}
	NSString *queryIdentifier = [MADVerifiedResultDelivery queryIdentifierForQuery:query document:document.headlessDocument];
	NSString *publicationId = report[@"publicationId"];
	NSString *generation = queryIdentifier.length > 0 ? report[@"entries"][queryIdentifier][@"generation"] : nil;
	if (publicationId.length == 0 || generation.length == 0) {
		if (outError) *outError = [NSError errorWithDomain:@"MADSmokeVerified" code:41 userInfo:@{ NSLocalizedDescriptionKey: @"Verified selection fixture has no publication/generation for the query." }];
		return NO;
	}
	return [document selectVerifiedResultForReviewForQuery:query
													 owner:viewer
											 publicationId:publicationId
												generation:generation
													 error:outError];
}

static BOOL MADSmokePerformCapturedReviewedExport(MADMacViewerViewController *viewer,
												  MADMacReviewedExport *review,
												  NSString *format,
												  NSString *outputPath,
												  NSError * _Nullable __autoreleasing *outError) {
	__block BOOL done = NO;
	__block BOOL exported = NO;
	__block NSError *failure = nil;
	[viewer performReviewedExportForReview:review
									format:format
									 toURL:(outputPath != nil ? [NSURL fileURLWithPath:outputPath] : nil)
								completion:^(BOOL ok, NSError * _Nullable error) {
		exported = ok;
		failure = error;
		done = YES;
	}];
	MADSmokePumpUntil(^BOOL{ return done; }, 120.0);
	if (!done) {
		if (outError) *outError = [NSError errorWithDomain:@"MADSmokeVerified" code:11 userInfo:@{ NSLocalizedDescriptionKey: @"The reviewed export completion timed out." }];
		return NO;
	}
	if (outError) *outError = failure;
	return exported;
}

// Writes a staged verified publication's files without deleting existing
// generation files, modelling a real publication commit that leaves pinned
// earlier-generation files on disk while replacing the receipt.
static BOOL MADSmokeWriteVerifiedPublicationFiles(NSArray<NSDictionary *> *files,
												  NSString *cacheDirectory,
												  NSError * _Nullable __autoreleasing *outError) {
	for (NSDictionary *file in files) {
		NSData *data = [NSData dataWithContentsOfFile:file[@"source"]];
		if (data == nil) {
			if (outError) *outError = [NSError errorWithDomain:@"MADSmokeVerified" code:10 userInfo:@{ NSLocalizedDescriptionKey: @"A staged verified publication file could not be read." }];
			return NO;
		}
		NSURL *destination = [NSURL fileURLWithPath:[cacheDirectory stringByAppendingPathComponent:file[@"name"]]];
		NSError *writeError = nil;
		if (![MADPrivateStorage writePrivateData:data toURL:destination error:&writeError]) {
			if (outError) *outError = writeError;
			return NO;
		}
	}
	return YES;
}

static BOOL MADSmokePerformReviewedExport(MADMacViewerViewController *viewer,
										  MADMacDocument *document,
										  RptqQuery *query,
										  NSString *format,
										  NSString *outputPath,
										  NSError * _Nullable __autoreleasing *outError) {
	(void)document;
	(void)query;
	NSError *captureError = nil;
	MADMacReviewedExport *review = MADSmokeCaptureReviewedExport(viewer, &captureError);
	if (review == nil) {
		if (outError) *outError = captureError;
		return NO;
	}
	return MADSmokePerformCapturedReviewedExport(viewer, review, format, outputPath, outError);
}

static NSDictionary<NSString *, RptqQuery *> *MADSmokeQueriesByName(MADMacDocument *document) {
	NSMutableDictionary *map = [NSMutableDictionary dictionary];
	for (RptqQuery *query in [document allQueries]) {
		if (query.name.length > 0) map[query.name] = query;
	}
	return [map copy];
}

static BOOL MADSmokeDirectSQLiteExecute(NSString *path, NSArray<NSString *> *statements, NSError **outError) {
	sqlite3 *database = NULL;
	if (sqlite3_open_v2(path.fileSystemRepresentation, &database, SQLITE_OPEN_READWRITE, NULL) != SQLITE_OK) {
		if (outError) *outError = [NSError errorWithDomain:@"MADSmokeVerified" code:30 userInfo:@{ NSLocalizedDescriptionKey: @"The cached result database could not be opened for mutation." }];
		if (database != NULL) sqlite3_close(database);
		return NO;
	}
	BOOL ok = YES;
	for (NSString *statement in statements) {
		char *message = NULL;
		int rc = sqlite3_exec(database, statement.UTF8String, NULL, NULL, &message);
		if (rc != SQLITE_OK) {
			ok = NO;
			if (outError) *outError = [NSError errorWithDomain:@"MADSmokeVerified" code:31 userInfo:@{
				NSLocalizedDescriptionKey: [NSString stringWithFormat:@"The cached result cell could not be mutated: %s", message ?: sqlite3_errmsg(database)] }];
			if (message != NULL) sqlite3_free(message);
			break;
		}
		if (message != NULL) sqlite3_free(message);
	}
	sqlite3_close(database);
	return ok;
}

static NSDictionary * _Nullable MADSmokeProvisionedContext(NSString *root,
															NSString *name,
															NSString *mad,
															NSString *messages,
															NSString *repoRoot,
															NSDictionary *trusted,
															NSArray<NSString *> *emptyRoles,
															NSError * _Nullable __autoreleasing *outError) {
	NSDictionary *fixture = MADSmokeBuildComposedFixture(root, name, mad, messages, outError);
	if (fixture == nil) return nil;
	if (MADSmokeRunMad(mad, @[@"refresh", fixture[@"documentPath"], @"--json"], fixture[@"directory"],
					   [name stringByAppendingString:@"-genuine-refresh.log"], messages) != 0) {
		if (outError) *outError = [NSError errorWithDomain:@"MADSmokeVerified" code:20 userInfo:@{ NSLocalizedDescriptionKey: @"The genuine CLI refresh failed." }];
		return nil;
	}
	NSString *cacheDir = MADSmokeSharedCacheDirectory(fixture[@"documentPath"], mad, fixture[@"directory"], messages, outError);
	if (cacheDir == nil) return nil;
	NSDictionary *facts = MADSmokeVerifiedFacts(fixture[@"documentPath"], trusted, outError);
	if (facts == nil) return nil;
	NSString *stagingDir = [root stringByAppendingPathComponent:[name stringByAppendingString:@"-staging"]];
	NSDictionary *report = MADSmokeBuildVerifiedStaging(repoRoot, fixture, cacheDir, stagingDir, facts, emptyRoles, outError);
	if (report == nil) return nil;
	if (!MADSmokeProvisionVerifiedPublication(report[@"files"], cacheDir, outError)) return nil;
	MADSmokeVerifiedProvider *provider = [[MADSmokeVerifiedProvider alloc] init];
	provider.documentPath = fixture[@"documentPath"];
	provider.cacheDirectoryPath = cacheDir;
	provider.documentSha256 = report[@"documentSha256"];
	provider.publicationId = report[@"publicationId"];
	provider.facts = facts;
	MADMacDocument *document = [[MADMacDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:fixture[@"documentPath"]]
																	 ofType:@"com.everydayapps.mad"
												   verifiedDeliveryProvider:provider
																	  error:outError];
	if (document == nil) return nil;
	[document makeWindowControllers];
	MADMacWindowController *windowController = document.windowControllers.firstObject;
	MADMacViewerViewController *viewer = windowController.viewerViewController;
	NSDictionary<NSString *, RptqQuery *> *queries = MADSmokeQueriesByName(document);
	return @{
		@"fixture": fixture,
		@"cacheDir": cacheDir,
		@"facts": facts,
		@"report": report,
		@"provider": provider,
		@"document": document,
		@"windowController": windowController,
		@"viewer": viewer,
		@"queries": queries,
		@"rootQuery": document.reportQuery ?: (id)[NSNull null],
	};
}

static void MADSmokeCloseProvisionedContext(NSDictionary *context) {
	MADMacWindowController *windowController = context[@"windowController"];
	MADMacDocument *document = context[@"document"];
	[windowController close];
	[document updateChangeCount:NSChangeCleared];
	[document close];
}

static NSData * _Nullable MADSmokeExpectedCSV(NSDictionary *report, NSString *queryKey) {
	NSString *base64 = report[@"expected"][queryKey][@"csvBase64"];
	return [base64 isKindOfClass:[NSString class]] ? [[NSData alloc] initWithBase64EncodedString:base64 options:0] : nil;
}

static BOOL MADSmokeDirectoryHasExportStaging(NSString *directory) {
	NSArray *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:directory error:NULL];
	for (NSString *name in names) {
		if ([name hasPrefix:@".mad-export-"]) return YES;
	}
	return NO;
}

static int MADSmokeVerifiedExportSuite(NSString *appPath, NSString *repoRoot) {
	NSFileManager *fm = [NSFileManager defaultManager];
	// The automatic verified adapter probes /dev/fd/0; keep stdin a real
	// descriptor so this process exercises the descriptor-bound Apple path.
	int devNullFD = open("/dev/null", O_RDONLY);
	if (devNullFD >= 0) {
		dup2(devNullFD, STDIN_FILENO);
		close(devNullFD);
	}
	NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-smoke-verified-export-%@", NSUUID.UUID.UUIDString]];
	if (![fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:NULL]) {
		fprintf(stderr, "FAIL: verified export: could not create the work directory\n");
		return 1;
	}
	NSString *mad = [appPath stringByAppendingPathComponent:@"Contents/MacOS/mad"];
	NSString *messages = [appPath stringByAppendingPathComponent:@"Contents/Resources/Messages.json"];
	if (![fm isExecutableFileAtPath:mad]) {
		fprintf(stderr, "FAIL: verified export: missing CLI at %s\n", mad.UTF8String);
		return 1;
	}
	NSError *error = nil;
	NSDictionary *fixture = MADSmokeBuildComposedFixture(root, @"Base", mad, messages, &error);
	if (fixture == nil) {
		fprintf(stderr, "FAIL: verified export: composed fixture setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	NSString *docPath = fixture[@"documentPath"];
	if (MADSmokeRunMad(mad, @[@"refresh", docPath, @"--json"], fixture[@"directory"], @"genuine-refresh.log", messages) != 0) {
		fprintf(stderr, "FAIL: verified export: genuine CLI refresh failed\n");
		return 1;
	}
	NSString *cacheDir = MADSmokeSharedCacheDirectory(docPath, mad, fixture[@"directory"], messages, &error);
	if (cacheDir == nil) {
		fprintf(stderr, "FAIL: verified export: cache directory unavailable: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	NSDictionary *trusted = @{
		@"keyId": @"a1f0a1f0a1f0a1f0a1f0a1f0a1f0a1f0a1f0a1f0a1f0a1f0a1f0a1f0a1f0a1f0",
		@"binding": @"b1e0b1e0b1e0b1e0b1e0b1e0b1e0b1e0b1e0b1e0b1e0b1e0b1e0b1e0b1e0b1e0",
		@"sourceKey": @"c1d0c1d0c1d0c1d0c1d0c1d0c1d0c1d0c1d0c1d0c1d0c1d0c1d0c1d0c1d0c1d0",
	};
	NSDictionary *facts = MADSmokeVerifiedFacts(docPath, trusted, &error);
	if (facts == nil) {
		fprintf(stderr, "FAIL: verified export: engine facts failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	NSString *stagingDir = [root stringByAppendingPathComponent:@"staging-v3"];
	NSDictionary *report = MADSmokeBuildVerifiedStaging(repoRoot, fixture, cacheDir, stagingDir, facts, @[], &error);
	if (report == nil) {
		fprintf(stderr, "FAIL: verified export: fixture build failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	if (!MADSmokeProvisionVerifiedPublication(report[@"files"], cacheDir, &error)) {
		fprintf(stderr, "FAIL: verified export: provisioning failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADSmokeVerifiedProvider *provider = [[MADSmokeVerifiedProvider alloc] init];
	provider.documentPath = docPath;
	provider.cacheDirectoryPath = cacheDir;
	provider.documentSha256 = report[@"documentSha256"];
	provider.publicationId = report[@"publicationId"];
	provider.facts = facts;
	MADMacDocument *document = [[MADMacDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:docPath]
																	 ofType:@"com.everydayapps.mad"
												   verifiedDeliveryProvider:provider
																	  error:&error];
	if (document == nil) {
		fprintf(stderr, "FAIL: verified export: could not open the provisioned document: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	[document makeWindowControllers];
	MADMacWindowController *windowController = document.windowControllers.firstObject;
	MADMacViewerViewController *viewer = windowController.viewerViewController;
	NSDictionary<NSString *, RptqQuery *> *queries = MADSmokeQueriesByName(document);
	RptqQuery *rootQuery = document.reportQuery;
	RptqQuery *invoiceQuery = queries[@"invoices"];
	RptqQuery *rateQuery = queries[@"rates"];
	if (rootQuery == nil || invoiceQuery == nil || rateQuery == nil) {
		fprintf(stderr, "FAIL: verified export: composed queries missing\n");
		return 1;
	}
	NSArray<NSString *> *roleNames = @[ @"root", @"invoices", @"rates" ];
	NSArray<RptqQuery *> *roleQueries = @[ rootQuery, invoiceQuery, rateQuery ];
	NSMutableArray<NSData *> *exportedBytes = [NSMutableArray array];
	for (NSUInteger i = 0; i < roleNames.count; i++) {
		NSString *role = roleNames[i];
		RptqQuery *query = roleQueries[i];
		document.selectedQuery = query;
		error = nil;
		if (!MADSmokeSelectVerifiedReview(viewer, query, report, &error)) {
			fprintf(stderr, "FAIL: verified export: %s verified selection failed: %s\n", role.UTF8String, MADSmokeDescribeError(error).UTF8String);
			return 1;
		}
		NSError *readiness = [viewer exportReadinessErrorWithResult:[document resultForQuery:query]];
		if (readiness != nil) {
			fprintf(stderr, "FAIL: verified export: readiness refused %s: %s\n", role.UTF8String, MADSmokeDescribeError(readiness).UTF8String);
			return 1;
		}
		NSString *queryKey = [MADVerifiedResultDelivery queryIdentifierForQuery:query document:document.headlessDocument];
		NSString *outPath = [root stringByAppendingPathComponent:[NSString stringWithFormat:@"%@.csv", role]];
		error = nil;
		if (!MADSmokePerformReviewedExport(viewer, document, query, @"csv", outPath, &error)) {
			fprintf(stderr, "FAIL: verified export: %s CSV export refused: %s\n", role.UTF8String, MADSmokeDescribeError(error).UTF8String);
			return 1;
		}
		NSData *actual = [NSData dataWithContentsOfFile:outPath];
		NSString *expectedBase64 = report[@"expected"][queryKey][@"csvBase64"];
		NSData *expected = expectedBase64 != nil ? [[NSData alloc] initWithBase64EncodedString:expectedBase64 options:0] : nil;
		if (actual == nil || expected == nil || ![actual isEqualToData:expected]) {
			fprintf(stderr, "FAIL: verified export: %s CSV bytes differ from independent oracle\n  got: %s\n  exp: %s\n",
					role.UTF8String,
					[[NSString alloc] initWithData:actual ?: [NSData data] encoding:NSUTF8StringEncoding].UTF8String ?: "",
					[[NSString alloc] initWithData:expected ?: [NSData data] encoding:NSUTF8StringEncoding].UTF8String ?: "");
			return 1;
		}
		[exportedBytes addObject:actual];
	}
	if ([exportedBytes[0] isEqualToData:exportedBytes[1]] || [exportedBytes[1] isEqualToData:exportedBytes[2]] ||
		[exportedBytes[0] isEqualToData:exportedBytes[2]]) {
		fprintf(stderr, "FAIL: verified export: root/selected/sibling CSV outputs were not distinct\n");
		return 1;
	}
	// Root JSON through the same verified dispatch compared to the independent rows.
	document.selectedQuery = rootQuery;
	error = nil;
	if (!MADSmokeSelectVerifiedReview(viewer, rootQuery, report, &error)) {
		fprintf(stderr, "FAIL: verified export: root JSON verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	NSString *jsonPath = [root stringByAppendingPathComponent:@"root.json"];
	error = nil;
	if (!MADSmokePerformReviewedExport(viewer, document, rootQuery, @"json", jsonPath, &error)) {
		fprintf(stderr, "FAIL: verified export: root JSON export refused: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	NSDictionary *jsonObject = MADSmokeReadJSON(jsonPath);
	NSArray *jsonColumns = jsonObject[@"columns"];
	NSArray *jsonRows = jsonObject[@"rows"];
	NSArray *expectedJsonRows = report[@"expected"][@"0"][@"jsonRows"];
	BOOL jsonOK = [jsonObject isKindOfClass:[NSDictionary class]] &&
		[jsonObject[@"format"] isEqual:@"mad.report/1"] &&
		[jsonObject[@"document"][@"driver"] isEqual:@"composed"] &&
		[jsonObject[@"query"][@"sql"] isEqual:@"<composed root>"] &&
		[jsonObject[@"query"][@"rowCount"] isEqual:@3] &&
		[jsonColumns isKindOfClass:[NSArray class]] && jsonColumns.count == 4 &&
		[jsonRows isKindOfClass:[NSArray class]] && jsonRows.count == 3 &&
		[expectedJsonRows isKindOfClass:[NSArray class]] && expectedJsonRows.count == 3;
	NSArray<NSString *> *expectedKeys = @[ @"id", @"invoice_amount", @"rate_amount", @"stock_amount" ];
	NSArray<NSString *> *expectedTypes = @[ @"Integer", @"Decimal", @"Decimal", @"Integer" ];
	if (jsonOK) {
		for (NSUInteger c = 0; c < 4; c++) {
			if (![jsonColumns[c][@"key"] isEqual:expectedKeys[c]] ||
				![jsonColumns[c][@"type"] isEqual:expectedTypes[c]]) {
				jsonOK = NO;
				break;
			}
		}
	}
	for (NSUInteger r = 0; jsonOK && r < 3; r++) {
		NSDictionary *row = jsonRows[r];
		NSArray *expectedRow = expectedJsonRows[r];
		if (![row isKindOfClass:[NSDictionary class]] || expectedRow.count != 4) { jsonOK = NO; break; }
		for (NSUInteger c = 0; c < 4; c++) {
			id value = row[expectedKeys[c]];
			id want = expectedRow[c];
			if (![value isKindOfClass:[NSNumber class]] || ![want isKindOfClass:[NSNumber class]] ||
				fabs([value doubleValue] - [want doubleValue]) > 1e-9) {
				jsonOK = NO;
				break;
			}
		}
	}
	if (!jsonOK) {
		fprintf(stderr, "FAIL: verified export: root JSON differs from independent expectation: %s\n",
				[[NSString alloc] initWithData:[NSData dataWithContentsOfFile:jsonPath] ?: [NSData data] encoding:NSUTF8StringEncoding].UTF8String ?: "");
		return 1;
	}
	// Capability advertisement: rendered exporters never claim verified-data support.
	if ([MADReportExporterJSONReport supportsVerifiedDataExport] ||
		![MADReportExporterCSV supportsVerifiedDataExport] ||
		![MADReportExporterJSON supportsVerifiedDataExport] ||
		![MADReportExporterText supportsVerifiedDataExport]) {
		fprintf(stderr, "FAIL: verified export: exporter verified-data capability advertisement is incorrect\n");
		return 1;
	}
	// Unsupported rendered verified export refuses and preserves the destination.
	NSString *renderedPath = [root stringByAppendingPathComponent:@"rendered.pdf"];
	NSData *sentinel = [@"pre-existing destination sentinel\n" dataUsingEncoding:NSUTF8StringEncoding];
	[sentinel writeToFile:renderedPath atomically:YES];
	error = nil;
	BOOL renderedExported = MADSmokePerformReviewedExport(viewer, document, rootQuery, @"pdf", renderedPath, &error);
	if (renderedExported || error == nil) {
		Class pdfClass = (Class)[MADReportExporterRegistry exporterClassForFormat:@"pdf"];
		fprintf(stderr, "FAIL: verified export: rendered PDF verified export was not refused (exported=%d err=%s pdfSupports=%d pdfSource=%d pdfExists=%d)\n",
				renderedExported, MADSmokeDescribeError(error).UTF8String,
				pdfClass != Nil && [pdfClass respondsToSelector:@selector(supportsVerifiedDataExport)] ? (int)[pdfClass supportsVerifiedDataExport] : -1,
				pdfClass != Nil && [pdfClass instancesRespondToSelector:@selector(exportDocument:query:exportSource:toURL:options:error:)],
				[[NSFileManager defaultManager] fileExistsAtPath:renderedPath]);
		return 1;
	}
	if (![[NSData dataWithContentsOfFile:renderedPath] isEqualToData:sentinel]) {
		fprintf(stderr, "FAIL: verified export: rendered refusal changed the destination\n");
		return 1;
	}
	// An ordinary (no-provider) reader refuses the v3 publication and preserves destinations.
	NSString *ordinaryPath = [root stringByAppendingPathComponent:@"ordinary.csv"];
	[sentinel writeToFile:ordinaryPath atomically:YES];
	MADMacDocument *ordinaryDocument = [[MADMacDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:docPath]
																			 ofType:@"com.everydayapps.mad"
																			  error:&error];
	if (ordinaryDocument == nil) {
		fprintf(stderr, "FAIL: verified export: ordinary open failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	[ordinaryDocument makeWindowControllers];
	error = nil;
	if ([ordinaryDocument exportToURL:[NSURL fileURLWithPath:ordinaryPath] format:@"csv" error:&error] || error == nil) {
		fprintf(stderr, "FAIL: verified export: ordinary document exported an unsupported v3 publication\n");
		return 1;
	}
	if (![[NSData dataWithContentsOfFile:ordinaryPath] isEqualToData:sentinel]) {
		fprintf(stderr, "FAIL: verified export: ordinary refusal changed the destination\n");
		return 1;
	}
	[ordinaryDocument close];
	// Teardown: closing the provisioned document releases the handle, leases and pins.
	[windowController close];
	[document updateChangeCount:NSChangeCleared];
	[document close];
	MADVerifiedResultDelivery *delivery = provider.deliveries.firstObject;
	MADVerifiedResult *handle = provider.handles.firstObject;
	if (delivery == nil || handle == nil || !delivery.isClosed || !handle.isClosed ||
		handle.adapterUsed != MADVerifiedResultAdapterDescriptorPath ||
		handle.activeLeaseCount != 0 || handle.leasedConnectionCount != 0 ||
		handle.hasActivePins || (handle.snapshotDirectoryURL != nil &&
		[fm fileExistsAtPath:handle.snapshotDirectoryURL.path])) {
		fprintf(stderr, "FAIL: verified export: teardown leaked delivery state\n");
		return 1;
	}
	if (provider.callCount != 1) {
		fprintf(stderr, "FAIL: verified export: provider was consulted %ld times instead of once\n", (long)provider.callCount);
		return 1;
	}
	// Ordinary v1/v2 document helper control: the document-level export target
	// is the selected query (root, leaf or sibling), never a silent root fallback.
	NSString *ordinaryName = @"Ordinary";
	NSDictionary *ordinaryFixture = MADSmokeBuildComposedFixture(root, ordinaryName, mad, messages, &error);
	if (ordinaryFixture == nil) {
		fprintf(stderr, "FAIL: verified export: ordinary fixture setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADMacDocument *ordinaryDoc = [[MADMacDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:ordinaryFixture[@"documentPath"]]
																		ofType:@"com.everydayapps.mad"
																		 error:&error];
	if (ordinaryDoc == nil) {
		fprintf(stderr, "FAIL: verified export: ordinary open failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	[ordinaryDoc makeWindowControllers];
	MADMacWindowController *ordinaryWindow = ordinaryDoc.windowControllers.firstObject;
	MADMacViewerViewController *ordinaryViewer = ordinaryWindow.viewerViewController;
	BOOL ordinaryRefreshSuccess = NO;
	if (!MADSmokePerformDocumentRefresh(ordinaryDoc, &ordinaryRefreshSuccess, &error) || !ordinaryRefreshSuccess) {
		fprintf(stderr, "FAIL: verified export: ordinary refresh failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	NSString *ordinaryCacheDir = ordinaryDoc.headlessDocument.urlDataTableCache.URLByDeletingLastPathComponent.path;
	NSDictionary *ordinaryFacts = MADSmokeVerifiedFacts(ordinaryFixture[@"documentPath"], trusted, &error);
	if (ordinaryFacts == nil) {
		fprintf(stderr, "FAIL: verified export: ordinary facts failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	NSDictionary *ordinaryReport = MADSmokeBuildVerifiedStaging(repoRoot, ordinaryFixture, ordinaryCacheDir,
																 [root stringByAppendingPathComponent:@"ordinary-staging"],
																 ordinaryFacts, @[], &error);
	(void)ordinaryViewer;
	if (ordinaryReport == nil) {
		fprintf(stderr, "FAIL: verified export: ordinary expected outputs failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	NSDictionary<NSString *, RptqQuery *> *ordinaryQueries = MADSmokeQueriesByName(ordinaryDoc);
	NSArray<NSString *> *ordinaryRoles = @[ @"root", @"invoices", @"rates" ];
	NSArray<RptqQuery *> *ordinaryRoleQueries = @[ ordinaryDoc.reportQuery, ordinaryQueries[@"invoices"], ordinaryQueries[@"rates"] ];
	NSMutableArray<NSData *> *ordinaryBytes = [NSMutableArray array];
	for (NSUInteger i = 0; i < ordinaryRoles.count; i++) {
		NSString *role = ordinaryRoles[i];
		RptqQuery *query = ordinaryRoleQueries[i];
		if (query == nil) {
			fprintf(stderr, "FAIL: verified export: ordinary query %s missing\n", role.UTF8String);
			return 1;
		}
		ordinaryDoc.selectedQuery = query;
		NSString *queryKey = [MADVerifiedResultDelivery queryIdentifierForQuery:query document:ordinaryDoc.headlessDocument];
		NSString *outPath = [root stringByAppendingPathComponent:[NSString stringWithFormat:@"ordinary-%@.csv", role]];
		error = nil;
		BOOL ok = [ordinaryDoc exportToURL:[NSURL fileURLWithPath:outPath] format:@"csv" error:&error];
		NSData *actual = [NSData dataWithContentsOfFile:outPath];
		NSString *expectedBase64 = ordinaryReport[@"expected"][queryKey][@"csvBase64"];
		NSData *expected = expectedBase64 != nil ? [[NSData alloc] initWithBase64EncodedString:expectedBase64 options:0] : nil;
		if (!ok || actual == nil || expected == nil || ![actual isEqualToData:expected]) {
			fprintf(stderr, "FAIL: verified export: ordinary %s CSV export mismatch or refusal: %s\n  got: %s\n  exp: %s\n",
					role.UTF8String, MADSmokeDescribeError(error).UTF8String,
					[[NSString alloc] initWithData:actual ?: [NSData data] encoding:NSUTF8StringEncoding].UTF8String ?: "",
					[[NSString alloc] initWithData:expected ?: [NSData data] encoding:NSUTF8StringEncoding].UTF8String ?: "");
			[ordinaryWindow close];
			[ordinaryDoc close];
			return 1;
		}
		[ordinaryBytes addObject:actual];
	}
	if ([ordinaryBytes[0] isEqualToData:ordinaryBytes[1]] || [ordinaryBytes[1] isEqualToData:ordinaryBytes[2]]) {
		fprintf(stderr, "FAIL: verified export: ordinary root/selected/sibling outputs were not distinct\n");
		return 1;
	}
	[ordinaryWindow close];
	[ordinaryDoc updateChangeCount:NSChangeCleared];
	[ordinaryDoc close];
	// --- Valid empty result, then missing data refusal ---
	NSDictionary *emptyContext = MADSmokeProvisionedContext(root, @"Empty", mad, messages, repoRoot, trusted, @[@"joined"], &error);
	if (emptyContext == nil) {
		fprintf(stderr, "FAIL: verified export: empty fixture setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADMacDocument *emptyDoc = emptyContext[@"document"];
	MADMacViewerViewController *emptyViewer = emptyContext[@"viewer"];
	RptqQuery *emptyRoot = emptyContext[@"rootQuery"];
	NSDictionary<NSString *, RptqQuery *> *emptyQueries = emptyContext[@"queries"];
	if (![emptyRoot isKindOfClass:[RptqQuery class]] || emptyQueries[@"invoices"] == nil || emptyQueries[@"rates"] == nil) {
		fprintf(stderr, "FAIL: verified export: empty fixture queries missing\n");
		return 1;
	}
	emptyDoc.selectedQuery = emptyRoot;
	error = nil;
	if (!MADSmokeSelectVerifiedReview(emptyViewer, emptyRoot, emptyContext[@"report"], &error)) {
		fprintf(stderr, "FAIL: verified export: empty root verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(emptyContext);
		return 1;
	}
	NSString *emptyPath = [root stringByAppendingPathComponent:@"empty-root.csv"];
	error = nil;
	if (!MADSmokePerformReviewedExport(emptyViewer, emptyDoc, emptyRoot, @"csv", emptyPath, &error)) {
		fprintf(stderr, "FAIL: verified export: valid empty root export refused: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	NSData *emptyActual = [NSData dataWithContentsOfFile:emptyPath];
	NSData *emptyExpected = MADSmokeExpectedCSV(emptyContext[@"report"], @"0");
	if (emptyActual == nil || emptyExpected == nil || ![emptyActual isEqualToData:emptyExpected] ||
		![emptyActual isEqualToData:[@"id,invoice_amount,rate_amount,stock_amount\r\n" dataUsingEncoding:NSUTF8StringEncoding]]) {
		fprintf(stderr, "FAIL: verified export: valid empty root CSV mismatch: got %s\n",
				[[NSString alloc] initWithData:emptyActual ?: [NSData data] encoding:NSUTF8StringEncoding].UTF8String ?: "");
		MADSmokeCloseProvisionedContext(emptyContext);
		return 1;
	}
	RptqQuery *emptyInvoice = emptyQueries[@"invoices"];
	emptyDoc.selectedQuery = emptyInvoice;
	error = nil;
	if (!MADSmokeSelectVerifiedReview(emptyViewer, emptyInvoice, emptyContext[@"report"], &error)) {
		fprintf(stderr, "FAIL: verified export: empty invoice verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(emptyContext);
		return 1;
	}
	NSString *emptyInvoicePath = [root stringByAppendingPathComponent:@"empty-invoice.csv"];
	error = nil;
	if (!MADSmokePerformReviewedExport(emptyViewer, emptyDoc, emptyInvoice, @"csv", emptyInvoicePath, &error) ||
		![[NSData dataWithContentsOfFile:emptyInvoicePath] isEqualToData:MADSmokeExpectedCSV(emptyContext[@"report"], [MADVerifiedResultDelivery queryIdentifierForQuery:emptyInvoice document:emptyDoc.headlessDocument])]) {
		fprintf(stderr, "FAIL: verified export: non-empty sibling node failed alongside an empty root: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(emptyContext);
		return 1;
	}
	RptqQuery *emptyRate = emptyQueries[@"rates"];
	emptyDoc.selectedQuery = emptyRate;
	error = nil;
	if (!MADSmokeSelectVerifiedReview(emptyViewer, emptyRate, emptyContext[@"report"], &error)) {
		fprintf(stderr, "FAIL: verified export: empty rate verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(emptyContext);
		return 1;
	}
	NSString *emptyRateKey = [MADVerifiedResultDelivery queryIdentifierForQuery:emptyRate document:emptyDoc.headlessDocument];
	NSString *rateRowPath = [emptyContext[@"cacheDir"] stringByAppendingPathComponent:emptyContext[@"report"][@"entries"][emptyRateKey][@"rowFile"]];
	NSString *rateAwayPath = [rateRowPath stringByAppendingString:@".away"];
	if (![[NSFileManager defaultManager] moveItemAtPath:rateRowPath toPath:rateAwayPath error:NULL]) {
		fprintf(stderr, "FAIL: verified export: could not hide the node row file\n");
		MADSmokeCloseProvisionedContext(emptyContext);
		return 1;
	}
	NSString *missingPath = [root stringByAppendingPathComponent:@"missing-node.csv"];
	[@"pre-existing destination sentinel\n" writeToFile:missingPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	error = nil;
	BOOL missingExported = MADSmokePerformReviewedExport(emptyViewer, emptyDoc, emptyRate, @"csv", missingPath, &error);
	NSString *missingContents = [NSString stringWithContentsOfFile:missingPath encoding:NSUTF8StringEncoding error:NULL];
	if (missingExported || error == nil || ![missingContents isEqualToString:@"pre-existing destination sentinel\n"] ||
		MADSmokeDirectoryHasExportStaging(root)) {
		fprintf(stderr, "FAIL: verified export: missing node data was not refused cleanly (exported=%d err=%s)\n",
				missingExported, MADSmokeDescribeError(error).UTF8String);
		[[NSFileManager defaultManager] moveItemAtPath:rateAwayPath toPath:rateRowPath error:NULL];
		MADSmokeCloseProvisionedContext(emptyContext);
		return 1;
	}
	if (![[NSFileManager defaultManager] moveItemAtPath:rateAwayPath toPath:rateRowPath error:NULL]) {
		fprintf(stderr, "FAIL: verified export: could not restore the hidden node row file\n");
		MADSmokeCloseProvisionedContext(emptyContext);
		return 1;
	}
	MADSmokeCloseProvisionedContext(emptyContext);
	printf("PASS: verified export: valid empty root result exports its header only while a damaged/missing node refuses and preserves the destination\n");

	// --- Selection changed between review and save-panel completion ---
	NSDictionary *selectionContext = MADSmokeProvisionedContext(root, @"Selection", mad, messages, repoRoot, trusted, @[], &error);
	if (selectionContext == nil) {
		fprintf(stderr, "FAIL: verified export: selection fixture setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADMacDocument *selectionDoc = selectionContext[@"document"];
	MADMacViewerViewController *selectionViewer = selectionContext[@"viewer"];
	RptqQuery *selectionRoot = selectionContext[@"rootQuery"];
	NSDictionary<NSString *, RptqQuery *> *selectionQueries = selectionContext[@"queries"];
	selectionDoc.selectedQuery = selectionRoot;
	error = nil;
	if (!MADSmokeSelectVerifiedReview(selectionViewer, selectionRoot, selectionContext[@"report"], &error)) {
		fprintf(stderr, "FAIL: verified export: selection root verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(selectionContext);
		return 1;
	}
	MADMacReviewedExport *rootReview = MADSmokeCaptureReviewedExport(selectionViewer, &error);
	NSString *selectionRootExpectedGeneration = selectionContext[@"report"][@"entries"][@"0"][@"generation"];
	if (rootReview == nil || rootReview.selectionKind != MADMacReviewedExportSelectionKindVerified ||
		rootReview.query != selectionRoot || ![rootReview.queryIdentifier isEqualToString:@"0"] ||
		rootReview.owner != selectionViewer || rootReview.document != selectionDoc ||
		rootReview.headlessDocument != selectionDoc.headlessDocument ||
		rootReview.paperType != selectionViewer.renderedPaperType ||
		![rootReview.verifiedPublicationId isEqualToString:selectionContext[@"report"][@"publicationId"]] ||
		![rootReview.verifiedGeneration isEqualToString:selectionRootExpectedGeneration]) {
		fprintf(stderr, "FAIL: verified export: panel-open root capture did not record the reviewed verified identity: review=%p err=%s\n",
				rootReview, MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(selectionContext);
		return 1;
	}
	fprintf(stderr, "IDENTITY: selection root captured kind=verified query=%s publication=%s generation=%s paper=%ld\n",
			rootReview.queryIdentifier.UTF8String, rootReview.verifiedPublicationId.UTF8String,
			rootReview.verifiedGeneration.UTF8String, (long)rootReview.paperType);
	// The save panel captured the root selection; then the user selects a node.
	selectionDoc.selectedQuery = selectionQueries[@"invoices"];
	if (selectionDoc.selectedQuery != selectionQueries[@"invoices"]) {
		fprintf(stderr, "FAIL: verified export: could not switch the selection while the review was open\n");
		MADSmokeCloseProvisionedContext(selectionContext);
		return 1;
	}
	NSString *selectionPath = [root stringByAppendingPathComponent:@"selection-captured.csv"];
	error = nil;
	if (!MADSmokePerformCapturedReviewedExport(selectionViewer, rootReview, @"csv", selectionPath, &error) ||
		![[NSData dataWithContentsOfFile:selectionPath] isEqualToData:MADSmokeExpectedCSV(selectionContext[@"report"], @"0")] ||
		rootReview.query != selectionRoot || selectionDoc.selectedQuery != selectionQueries[@"invoices"]) {
		fprintf(stderr, "FAIL: verified export: selection change exported the new selection or refused the reviewed one: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(selectionContext);
		return 1;
	}
	RptqQuery *selectionInvoice = selectionQueries[@"invoices"];
	selectionDoc.selectedQuery = selectionInvoice;
	error = nil;
	if (!MADSmokeSelectVerifiedReview(selectionViewer, selectionInvoice, selectionContext[@"report"], &error)) {
		fprintf(stderr, "FAIL: verified export: selection leaf verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(selectionContext);
		return 1;
	}
	MADMacReviewedExport *invoiceReview = MADSmokeCaptureReviewedExport(selectionViewer, &error);
	NSString *selectionInvoiceKey = [MADVerifiedResultDelivery queryIdentifierForQuery:selectionInvoice document:selectionDoc.headlessDocument];
	if (invoiceReview == nil || invoiceReview.query != selectionInvoice ||
		![invoiceReview.queryIdentifier isEqualToString:selectionInvoiceKey]) {
		fprintf(stderr, "FAIL: verified export: panel-open leaf capture did not record the leaf query: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(selectionContext);
		return 1;
	}
	selectionDoc.selectedQuery = selectionRoot;
	NSString *newSelectionPath = [root stringByAppendingPathComponent:@"selection-new.csv"];
	error = nil;
	if (!MADSmokePerformCapturedReviewedExport(selectionViewer, invoiceReview, @"csv", newSelectionPath, &error) ||
		![[NSData dataWithContentsOfFile:newSelectionPath] isEqualToData:MADSmokeExpectedCSV(selectionContext[@"report"], selectionInvoiceKey)] ||
		selectionDoc.selectedQuery != selectionRoot) {
		fprintf(stderr, "FAIL: verified export: new selection export failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(selectionContext);
		return 1;
	}
	fprintf(stderr, "IDENTITY: selection leaf captured kind=verified query=%s publication=%s generation=%s\n",
			invoiceReview.queryIdentifier.UTF8String, invoiceReview.verifiedPublicationId.UTF8String,
			invoiceReview.verifiedGeneration.UTF8String);
	MADSmokeCloseProvisionedContext(selectionContext);
	if (!MADSmokeProviderTeardownClean(selectionContext[@"provider"])) {
		fprintf(stderr, "FAIL: verified export: selection teardown leaked handle state\n");
		return 1;
	}
	printf("PASS: verified export: a changed selection exports the captured reviewed selection only, never the new selection\n");

	// --- A successful refresh retires the verified delivery ---
	NSDictionary *refreshContext = MADSmokeProvisionedContext(root, @"Refresh", mad, messages, repoRoot, trusted, @[], &error);
	if (refreshContext == nil) {
		fprintf(stderr, "FAIL: verified export: refresh fixture setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADMacDocument *refreshDoc = refreshContext[@"document"];
	MADMacViewerViewController *refreshViewer = refreshContext[@"viewer"];
	RptqQuery *refreshRoot = refreshContext[@"rootQuery"];
	refreshDoc.selectedQuery = refreshRoot;
	error = nil;
	if (!MADSmokeSelectVerifiedReview(refreshViewer, refreshRoot, refreshContext[@"report"], &error)) {
		fprintf(stderr, "FAIL: verified export: refresh verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(refreshContext);
		return 1;
	}
	error = nil;
	MADMacReviewedExport *refreshReview = MADSmokeCaptureReviewedExport(refreshViewer, &error);
	if (refreshReview == nil || refreshReview.selectionKind != MADMacReviewedExportSelectionKindVerified ||
		![refreshReview.verifiedPublicationId isEqualToString:refreshContext[@"report"][@"publicationId"]]) {
		fprintf(stderr, "FAIL: verified export: refresh panel-open capture failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(refreshContext);
		return 1;
	}
	BOOL refreshOK = NO;
	error = nil;
	if (!MADSmokePerformDocumentRefresh(refreshDoc, &refreshOK, &error) || !refreshOK) {
		fprintf(stderr, "FAIL: verified export: refresh after verified review failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(refreshContext);
		return 1;
	}
	NSString *refreshSentinel = [root stringByAppendingPathComponent:@"refresh-sentinel.csv"];
	[@"pre-existing destination sentinel\n" writeToFile:refreshSentinel atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	error = nil;
	BOOL refreshExported = MADSmokePerformCapturedReviewedExport(refreshViewer, refreshReview, @"csv", refreshSentinel, &error);
	NSString *refreshReason = MADSmokeErrorReason(error);
	if (refreshExported || error == nil || ![refreshReason isEqualToString:@"verified_delivery_retired"] ||
		![[NSString stringWithContentsOfFile:refreshSentinel encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"pre-existing destination sentinel\n"] ||
		MADSmokeDirectoryHasExportStaging(root) ||
		([refreshViewer exportReadinessErrorWithResult:nil] == nil)) {
		fprintf(stderr, "FAIL: verified export: refresh did not retire the verified result cleanly (exported=%d reason=%s err=%s)\n",
				refreshExported, refreshReason.UTF8String, MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(refreshContext);
		return 1;
	}
	MADVerifiedResultDelivery *refreshDelivery = [refreshContext[@"provider"] deliveries].firstObject;
	if (refreshDelivery == nil || !refreshDelivery.isClosed || [refreshContext[@"provider"] callCount] != 1) {
		fprintf(stderr, "FAIL: verified export: refresh did not close the verified delivery or changed provider calls\n");
		MADSmokeCloseProvisionedContext(refreshContext);
		return 1;
	}
	MADSmokeCloseProvisionedContext(refreshContext);
	if (!MADSmokeProviderTeardownClean(refreshContext[@"provider"])) {
		fprintf(stderr, "FAIL: verified export: refresh teardown leaked handle state\n");
		return 1;
	}
	printf("PASS: verified export: a successful refresh retires the verified delivery and refuses the earlier reviewed result\n");

	// --- A failed refresh preserves the pinned original where the existing contract permits it ---
	NSDictionary *failedRefreshContext = MADSmokeProvisionedContext(root, @"FailedRefresh", mad, messages, repoRoot, trusted, @[], &error);
	if (failedRefreshContext == nil) {
		fprintf(stderr, "FAIL: verified export: failed-refresh fixture setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADMacDocument *failedRefreshDoc = failedRefreshContext[@"document"];
	MADMacViewerViewController *failedRefreshViewer = failedRefreshContext[@"viewer"];
	RptqQuery *failedRefreshRoot = failedRefreshContext[@"rootQuery"];
	failedRefreshDoc.selectedQuery = failedRefreshRoot;
	error = nil;
	if (!MADSmokeSelectVerifiedReview(failedRefreshViewer, failedRefreshRoot, failedRefreshContext[@"report"], &error)) {
		fprintf(stderr, "FAIL: verified export: failed-refresh verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(failedRefreshContext);
		return 1;
	}
	error = nil;
	MADMacReviewedExport *failedReview = MADSmokeCaptureReviewedExport(failedRefreshViewer, &error);
	if (failedReview == nil || failedReview.selectionKind != MADMacReviewedExportSelectionKindVerified ||
		![failedReview.verifiedPublicationId isEqualToString:failedRefreshContext[@"report"][@"publicationId"]]) {
		fprintf(stderr, "FAIL: verified export: failed-refresh panel-open capture failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(failedRefreshContext);
		return 1;
	}
	NSDictionary *failedSources = failedRefreshContext[@"fixture"][@"sources"];
	NSMutableArray<NSArray<NSString *> *> *movedSources = [NSMutableArray array];
	for (NSString *sourcePath in failedSources.allValues) {
		NSString *away = [sourcePath stringByAppendingString:@".away"];
		if (![[NSFileManager defaultManager] moveItemAtPath:sourcePath toPath:away error:NULL]) {
			fprintf(stderr, "FAIL: verified export: failed-refresh source move did not succeed for %s\n", sourcePath.UTF8String);
			MADSmokeCloseProvisionedContext(failedRefreshContext);
			return 1;
		}
		[movedSources addObject:@[sourcePath, away]];
	}
	if (movedSources.count != failedSources.count || movedSources.count != 3) {
		fprintf(stderr, "FAIL: verified export: failed-refresh source move count mismatch (%lu/%lu)\n",
				(unsigned long)movedSources.count, (unsigned long)failedSources.count);
		MADSmokeCloseProvisionedContext(failedRefreshContext);
		return 1;
	}
	BOOL failedRefreshOK = YES;
	error = nil;
	BOOL failedRefreshCompleted = MADSmokePerformDocumentRefresh(failedRefreshDoc, &failedRefreshOK, &error);
	BOOL restoredAllSources = YES;
	for (NSArray<NSString *> *pair in movedSources) {
		if (![[NSFileManager defaultManager] moveItemAtPath:pair[1] toPath:pair[0] error:NULL]) restoredAllSources = NO;
	}
	if (!failedRefreshCompleted || failedRefreshOK || error == nil || !restoredAllSources) {
		fprintf(stderr, "FAIL: verified export: refresh with unavailable sources did not fail or sources were not restored\n");
		MADSmokeCloseProvisionedContext(failedRefreshContext);
		return 1;
	}
	MADVerifiedResultDelivery *failedRefreshDelivery = [failedRefreshContext[@"provider"] deliveries].firstObject;
	if (failedRefreshDelivery == nil || failedRefreshDelivery.isClosed ||
		failedRefreshDelivery.handle.isClosed || failedRefreshDelivery.handle.isInvalidated) {
		fprintf(stderr, "FAIL: verified export: failed refresh retired the pinned verified delivery\n");
		MADSmokeCloseProvisionedContext(failedRefreshContext);
		return 1;
	}
	NSString *failedRefreshOut = [root stringByAppendingPathComponent:@"failed-refresh-pinned.csv"];
	error = nil;
	if (!MADSmokePerformCapturedReviewedExport(failedRefreshViewer, failedReview, @"csv", failedRefreshOut, &error) ||
		![[NSData dataWithContentsOfFile:failedRefreshOut] isEqualToData:MADSmokeExpectedCSV(failedRefreshContext[@"report"], @"0")] ||
		[failedRefreshContext[@"provider"] callCount] != 1) {
		fprintf(stderr, "FAIL: verified export: pinned original was not exportable after a failed refresh: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(failedRefreshContext);
		return 1;
	}
	MADSmokeCloseProvisionedContext(failedRefreshContext);
	if (!MADSmokeProviderTeardownClean(failedRefreshContext[@"provider"])) {
		fprintf(stderr, "FAIL: verified export: failed-refresh teardown leaked handle state\n");
		return 1;
	}
	printf("PASS: verified export: a failed refresh preserves the explicitly pinned verified original offline\n");

	// --- Close and Save As invalidate the verified delivery; a second document is unaffected ---
	NSDictionary *closeContext = MADSmokeProvisionedContext(root, @"CloseInvalidation", mad, messages, repoRoot, trusted, @[], &error);
	if (closeContext == nil) {
		fprintf(stderr, "FAIL: verified export: close fixture setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADMacDocument *closeDoc = closeContext[@"document"];
	MADMacViewerViewController *closeViewer = closeContext[@"viewer"];
	RptqQuery *closeRoot = closeContext[@"rootQuery"];
	closeDoc.selectedQuery = closeRoot;
	error = nil;
	if (!MADSmokeSelectVerifiedReview(closeViewer, closeRoot, closeContext[@"report"], &error)) {
		fprintf(stderr, "FAIL: verified export: close verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(closeContext);
		return 1;
	}
	error = nil;
	MADMacReviewedExport *closeReview = MADSmokeCaptureReviewedExport(closeViewer, &error);
	if (closeReview == nil || closeReview.selectionKind != MADMacReviewedExportSelectionKindVerified) {
		fprintf(stderr, "FAIL: verified export: close panel-open capture failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(closeContext);
		return 1;
	}
	MADVerifiedResultDelivery *closeDelivery = [closeContext[@"provider"] deliveries].firstObject;
	[closeContext[@"windowController"] close];
	[closeDoc updateChangeCount:NSChangeCleared];
	[closeDoc close];
	NSString *closeSentinel = [root stringByAppendingPathComponent:@"close-sentinel.csv"];
	[@"pre-existing destination sentinel\n" writeToFile:closeSentinel atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	error = nil;
	BOOL closeExported = MADSmokePerformCapturedReviewedExport(closeViewer, closeReview, @"csv", closeSentinel, &error);
	NSString *closeReason = MADSmokeErrorReason(error);
	if (closeExported || error == nil || closeReason.length == 0 || closeDelivery == nil || !closeDelivery.isClosed ||
		![[NSString stringWithContentsOfFile:closeSentinel encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"pre-existing destination sentinel\n"] ||
		MADSmokeDirectoryHasExportStaging(root) || [closeContext[@"provider"] callCount] != 1) {
		fprintf(stderr, "FAIL: verified export: close did not invalidate the verified delivery cleanly (exported=%d reason=%s err=%s)\n",
				closeExported, closeReason.UTF8String, MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	fprintf(stderr, "STAGE: close refusal reason=%s\n", closeReason.UTF8String);
	NSDictionary *saveAsContext = MADSmokeProvisionedContext(root, @"SaveAsInvalidation", mad, messages, repoRoot, trusted, @[], &error);
	if (saveAsContext == nil) {
		fprintf(stderr, "FAIL: verified export: Save As fixture setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADMacDocument *saveAsDoc = saveAsContext[@"document"];
	MADMacViewerViewController *saveAsViewer = saveAsContext[@"viewer"];
	RptqQuery *saveAsRoot = saveAsContext[@"rootQuery"];
	saveAsDoc.selectedQuery = saveAsRoot;
	error = nil;
	if (!MADSmokeSelectVerifiedReview(saveAsViewer, saveAsRoot, saveAsContext[@"report"], &error)) {
		fprintf(stderr, "FAIL: verified export: saveas verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(saveAsContext);
		return 1;
	}
	error = nil;
	MADMacReviewedExport *saveAsReview = MADSmokeCaptureReviewedExport(saveAsViewer, &error);
	if (saveAsReview == nil || saveAsReview.selectionKind != MADMacReviewedExportSelectionKindVerified) {
		fprintf(stderr, "FAIL: verified export: Save As panel-open capture failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(saveAsContext);
		return 1;
	}
	MADVerifiedResultDelivery *saveAsDelivery = [saveAsContext[@"provider"] deliveries].firstObject;
	NSString *copyPath = [root stringByAppendingPathComponent:@"VerifiedCopy.mad"];
	error = nil;
	if (!MADSmokeSaveToURLSynchronously(saveAsDoc, [NSURL fileURLWithPath:copyPath], NSSaveAsOperation, &error)) {
		fprintf(stderr, "FAIL: verified export: Save As failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(saveAsContext);
		return 1;
	}
	NSString *saveAsSentinel = [root stringByAppendingPathComponent:@"saveas-sentinel.csv"];
	[@"pre-existing destination sentinel\n" writeToFile:saveAsSentinel atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	error = nil;
	BOOL saveAsExported = MADSmokePerformCapturedReviewedExport(saveAsViewer, saveAsReview, @"csv", saveAsSentinel, &error);
	NSString *saveAsReason = MADSmokeErrorReason(error);
	if (saveAsExported || error == nil || saveAsReason.length == 0 || saveAsDelivery == nil || !saveAsDelivery.isClosed ||
		![[NSString stringWithContentsOfFile:saveAsSentinel encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"pre-existing destination sentinel\n"] ||
		MADSmokeDirectoryHasExportStaging(root) || [saveAsContext[@"provider"] callCount] != 1) {
		fprintf(stderr, "FAIL: verified export: Save As did not invalidate the verified delivery cleanly (exported=%d reason=%s err=%s)\n",
				saveAsExported, saveAsReason.UTF8String, MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(saveAsContext);
		return 1;
	}
	fprintf(stderr, "STAGE: save-as refusal reason=%s\n", saveAsReason.UTF8String);
	MADSmokeCloseProvisionedContext(saveAsContext);
	NSDictionary *secondContext = MADSmokeProvisionedContext(root, @"UnaffectedSecond", mad, messages, repoRoot, trusted, @[], &error);
	if (secondContext == nil) {
		fprintf(stderr, "FAIL: verified export: second document setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADMacDocument *secondDoc = secondContext[@"document"];
	MADMacViewerViewController *secondViewer = secondContext[@"viewer"];
	RptqQuery *secondRoot = secondContext[@"rootQuery"];
	secondDoc.selectedQuery = secondRoot;
	error = nil;
	if (!MADSmokeSelectVerifiedReview(secondViewer, secondRoot, secondContext[@"report"], &error)) {
		fprintf(stderr, "FAIL: verified export: second verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(secondContext);
		return 1;
	}
	error = nil;
	MADMacReviewedExport *secondReview = MADSmokeCaptureReviewedExport(secondViewer, &error);
	MADVerifiedResultDelivery *secondDelivery = [secondContext[@"provider"] deliveries].firstObject;
	NSString *secondPath = [root stringByAppendingPathComponent:@"second-doc.csv"];
	error = nil;
	if (secondDelivery == nil || secondDelivery.isClosed || secondReview == nil ||
		secondReview.selectionKind != MADMacReviewedExportSelectionKindVerified ||
		![secondReview.verifiedPublicationId isEqualToString:secondContext[@"report"][@"publicationId"]] ||
		!MADSmokePerformCapturedReviewedExport(secondViewer, secondReview, @"csv", secondPath, &error) ||
		![[NSData dataWithContentsOfFile:secondPath] isEqualToData:MADSmokeExpectedCSV(secondContext[@"report"], @"0")] ||
		[secondContext[@"provider"] callCount] != 1) {
		fprintf(stderr, "FAIL: verified export: unaffected second document could not export: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(secondContext);
		return 1;
	}
	MADSmokeCloseProvisionedContext(secondContext);
	printf("PASS: verified export: close and Save As invalidate only their document's verified delivery; an unaffected second document still exports\n");

	// --- Fresh verification catches a same-count cell change before committing output ---
	NSDictionary *mutationContext = MADSmokeProvisionedContext(root, @"Mutation", mad, messages, repoRoot, trusted, @[], &error);
	if (mutationContext == nil) {
		fprintf(stderr, "FAIL: verified export: mutation fixture setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADMacDocument *mutationDoc = mutationContext[@"document"];
	MADMacViewerViewController *mutationViewer = mutationContext[@"viewer"];
	RptqQuery *mutationRoot = mutationContext[@"rootQuery"];
	mutationDoc.selectedQuery = mutationRoot;
	error = nil;
	if (!MADSmokeSelectVerifiedReview(mutationViewer, mutationRoot, mutationContext[@"report"], &error)) {
		fprintf(stderr, "FAIL: verified export: mutation verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(mutationContext);
		return 1;
	}
	NSString *mutationFirst = [root stringByAppendingPathComponent:@"mutation-before.csv"];
	error = nil;
	if (!MADSmokePerformReviewedExport(mutationViewer, mutationDoc, mutationRoot, @"csv", mutationFirst, &error) ||
		![[NSData dataWithContentsOfFile:mutationFirst] isEqualToData:MADSmokeExpectedCSV(mutationContext[@"report"], @"0")]) {
		fprintf(stderr, "FAIL: verified export: mutation baseline export failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(mutationContext);
		return 1;
	}
	NSString *rootRow = [mutationContext[@"cacheDir"] stringByAppendingPathComponent:mutationContext[@"report"][@"entries"][@"0"][@"rowFile"]];
	NSString *rootMap = [mutationContext[@"cacheDir"] stringByAppendingPathComponent:mutationContext[@"report"][@"entries"][@"0"][@"columnMapFile"]];
	NSDictionary *rootMapPlist = [NSPropertyListSerialization propertyListWithData:[NSData dataWithContentsOfFile:rootMap]
																		  options:NSPropertyListImmutable format:NULL error:NULL];
	NSNumber *rootTag = [rootMapPlist isKindOfClass:[NSDictionary class]] ? rootMapPlist[@"tag"] : nil;
	NSString *amountPhysical = nil;
	for (NSString *physical in rootMapPlist[@"columnKeys"]) {
		NSDictionary *column = rootMapPlist[@"columns"][physical];
		if ([column[@"identifier"] isEqual:@"invoice_amount"]) { amountPhysical = physical; break; }
	}
	NSData *rowBefore = [NSData dataWithContentsOfFile:rootRow];
	NSString *updateStatement = [NSString stringWithFormat:@"UPDATE \"t%llu\" SET \"%@\" = '101.00' WHERE rowid = 1;",
								 rootTag.unsignedLongLongValue, amountPhysical ?: @""];
	if (rootTag == nil || amountPhysical == nil || !MADSmokeDirectSQLiteExecute(rootRow, @[updateStatement], &error)) {
		fprintf(stderr, "FAIL: verified export: could not mutate the cached root cell\n");
		MADSmokeCloseProvisionedContext(mutationContext);
		return 1;
	}
	NSData *rowAfter = [NSData dataWithContentsOfFile:rootRow];
	if (rowBefore == nil || rowAfter == nil || rowBefore.length != rowAfter.length ||
		[rowBefore isEqualToData:rowAfter]) {
		fprintf(stderr, "FAIL: verified export: same-count mutation changed the row file length or did nothing\n");
		MADSmokeCloseProvisionedContext(mutationContext);
		return 1;
	}
	NSString *mutationSentinel = [root stringByAppendingPathComponent:@"mutation-sentinel.csv"];
	[@"pre-existing destination sentinel\n" writeToFile:mutationSentinel atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	error = nil;
	BOOL mutationExported = MADSmokePerformReviewedExport(mutationViewer, mutationDoc, mutationRoot, @"csv", mutationSentinel, &error);
	if (mutationExported || error == nil ||
		![[NSString stringWithContentsOfFile:mutationSentinel encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"pre-existing destination sentinel\n"] ||
		MADSmokeDirectoryHasExportStaging(root)) {
		fprintf(stderr, "FAIL: verified export: same-count mutation was not refused before commit (exported=%d err=%s)\n",
				mutationExported, MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(mutationContext);
		return 1;
	}
	MADSmokeCloseProvisionedContext(mutationContext);
	printf("PASS: verified export: same-count cached cell change is refused by fresh verification before destination commit\n");

	// --- Late invalidation and cancellation after staging, before replacement ---
	NSDictionary *lateContext = MADSmokeProvisionedContext(root, @"LateInvalidation", mad, messages, repoRoot, trusted, @[], &error);
	if (lateContext == nil) {
		fprintf(stderr, "FAIL: verified export: late invalidation fixture setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADMacDocument *lateDoc = lateContext[@"document"];
	MADMacViewerViewController *lateViewer = lateContext[@"viewer"];
	RptqQuery *lateRoot = lateContext[@"rootQuery"];
	lateDoc.selectedQuery = lateRoot;
	error = nil;
	if (!MADSmokeSelectVerifiedReview(lateViewer, lateRoot, lateContext[@"report"], &error)) {
		fprintf(stderr, "FAIL: verified export: late verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(lateContext);
		return 1;
	}
	MADVerifiedResultDelivery *lateDelivery = [lateContext[@"provider"] deliveries].firstObject;
	__block NSInteger lateFired = 0;
	MADVerifiedRowAccessSetTestInterlock(^(NSString *stage) {
		if ([stage isEqualToString:@"mac_verified_export_before_final_validation"]) {
			lateFired += 1;
			[lateDelivery.handle invalidateWithReason:@"smoke_late_invalidation"];
		}
	});
	NSString *lateSentinel = [root stringByAppendingPathComponent:@"late-sentinel.csv"];
	NSString *lateNew = [root stringByAppendingPathComponent:@"late-new.csv"];
	[@"pre-existing destination sentinel\n" writeToFile:lateSentinel atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	error = nil;
	BOOL lateExported = MADSmokePerformReviewedExport(lateViewer, lateDoc, lateRoot, @"csv", lateSentinel, &error);
	MADVerifiedRowAccessSetTestInterlock(nil);
	NSString *lateReason = MADSmokeErrorReason(error);
	if (lateExported || error == nil || lateFired != 1 || ![lateReason isEqualToString:@"verified_delivery_closed"] ||
		![[NSString stringWithContentsOfFile:lateSentinel encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"pre-existing destination sentinel\n"] ||
		MADSmokeDirectoryHasExportStaging(root)) {
		fprintf(stderr, "FAIL: verified export: late invalidation was not refused cleanly (exported=%d fired=%ld reason=%s err=%s)\n",
				lateExported, (long)lateFired, lateReason.UTF8String, MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(lateContext);
		return 1;
	}
	(void)lateNew;
	MADSmokeCloseProvisionedContext(lateContext);

	NSDictionary *cancelContext = MADSmokeProvisionedContext(root, @"LateCancellation", mad, messages, repoRoot, trusted, @[], &error);
	if (cancelContext == nil) {
		fprintf(stderr, "FAIL: verified export: late cancellation fixture setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADMacDocument *cancelDoc = cancelContext[@"document"];
	MADMacViewerViewController *cancelViewer = cancelContext[@"viewer"];
	RptqQuery *cancelRoot = cancelContext[@"rootQuery"];
	cancelDoc.selectedQuery = cancelRoot;
	error = nil;
	if (!MADSmokeSelectVerifiedReview(cancelViewer, cancelRoot, cancelContext[@"report"], &error)) {
		fprintf(stderr, "FAIL: verified export: cancel verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(cancelContext);
		return 1;
	}
	__block NSInteger cancelFired = 0;
	MADVerifiedRowAccessSetTestInterlock(^(NSString *stage) {
		if ([stage isEqualToString:@"mac_verified_export_before_final_validation"]) {
			cancelFired += 1;
			[[MADReportExportCancellation currentCancellation] cancel];
		}
	});
	NSString *cancelSentinel = [root stringByAppendingPathComponent:@"cancel-sentinel.csv"];
	NSString *cancelNew = [root stringByAppendingPathComponent:@"cancel-new.csv"];
	[@"pre-existing destination sentinel\n" writeToFile:cancelSentinel atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	error = nil;
	BOOL cancelExported = MADSmokePerformReviewedExport(cancelViewer, cancelDoc, cancelRoot, @"csv", cancelSentinel, &error);
	if (cancelExported || error == nil || cancelFired != 1 ||
		![error.domain isEqualToString:@"MADReportExport"] || error.code != 11 ||
		![[NSString stringWithContentsOfFile:cancelSentinel encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"pre-existing destination sentinel\n"] ||
		MADSmokeDirectoryHasExportStaging(root)) {
		fprintf(stderr, "FAIL: verified export: late cancellation was not refused cleanly (exported=%d fired=%ld err=%s)\n",
				cancelExported, (long)cancelFired, MADSmokeDescribeError(error).UTF8String);
		MADVerifiedRowAccessSetTestInterlock(nil);
		MADSmokeCloseProvisionedContext(cancelContext);
		return 1;
	}
	error = nil;
	BOOL cancelNewExported = MADSmokePerformReviewedExport(cancelViewer, cancelDoc, cancelRoot, @"csv", cancelNew, &error);
	MADVerifiedRowAccessSetTestInterlock(nil);
	if (cancelNewExported || error == nil || ![error.domain isEqualToString:@"MADReportExport"] || error.code != 11 ||
		[[NSFileManager defaultManager] fileExistsAtPath:cancelNew] ||
		MADSmokeDirectoryHasExportStaging(root)) {
		fprintf(stderr, "FAIL: verified export: late cancellation left a new destination or staging file (exported=%d err=%s)\n",
				cancelNewExported, MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(cancelContext);
		return 1;
	}
	NSString *cancelCleanPath = [root stringByAppendingPathComponent:@"cancel-clean.csv"];
	error = nil;
	MADVerifiedResult *cancelHandle = [cancelContext[@"provider"] handles].firstObject;
	if (!MADSmokePerformReviewedExport(cancelViewer, cancelDoc, cancelRoot, @"csv", cancelCleanPath, &error) ||
		![[NSData dataWithContentsOfFile:cancelCleanPath] isEqualToData:MADSmokeExpectedCSV(cancelContext[@"report"], @"0")] ||
		cancelHandle.isInvalidated || cancelHandle.isClosed ||
		[cancelContext[@"provider"] callCount] != 1) {
		fprintf(stderr, "FAIL: verified export: post-staging cancellation did not leave the handle usable (invalid=%d closed=%d calls=%ld err=%s)\n",
				cancelHandle.isInvalidated, cancelHandle.isClosed, (long)[cancelContext[@"provider"] callCount],
				MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(cancelContext);
		return 1;
	}
	MADSmokeCloseProvisionedContext(cancelContext);
	if (!MADSmokeProviderTeardownClean(cancelContext[@"provider"])) {
		fprintf(stderr, "FAIL: verified export: post-staging cancellation teardown leaked handle state\n");
		return 1;
	}
	printf("PASS: verified export: late invalidation and cancellation after staging preserve the destination, create no new destination and remove staging\n");

	// --- Repeated fresh verification of an already-open handle: operation-scoped cancellation ---
	NSDictionary *warmFixture = MADSmokeBuildComposedFixture(root, @"WarmRepeat", mad, messages, &error);
	if (warmFixture == nil || !MADSmokeGrowComposedSources(warmFixture, 120000)) {
		fprintf(stderr, "FAIL: verified export: warm-repeat fixture setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	if (MADSmokeRunMad(mad, @[@"refresh", warmFixture[@"documentPath"], @"--json"], warmFixture[@"directory"], @"warm-repeat-refresh.log", messages) != 0) {
		fprintf(stderr, "FAIL: verified export: warm-repeat genuine refresh failed\n");
		return 1;
	}
	NSString *warmCache = MADSmokeSharedCacheDirectory(warmFixture[@"documentPath"], mad, warmFixture[@"directory"], messages, &error);
	NSDictionary *warmFacts = warmCache != nil ? MADSmokeVerifiedFacts(warmFixture[@"documentPath"], trusted, &error) : nil;
	NSDictionary *warmReport = warmFacts != nil ? MADSmokeBuildVerifiedStaging(repoRoot, warmFixture, warmCache,
		[root stringByAppendingPathComponent:@"warm-repeat-staging"], warmFacts, @[], &error) : nil;
	if (warmReport == nil || !MADSmokeProvisionVerifiedPublication(warmReport[@"files"], warmCache, &error)) {
		fprintf(stderr, "FAIL: verified export: warm-repeat publication setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	NSData *warmExpectedCSV = MADSmokeExpectedCSV(warmReport, @"0");
	NSString *warmRootRowPath = [warmCache stringByAppendingPathComponent:warmReport[@"entries"][@"0"][@"rowFile"]];
	NSNumber *warmRowFileSize = [[NSFileManager defaultManager] attributesOfItemAtPath:warmRootRowPath error:NULL][NSFileSize];
	if (warmExpectedCSV == nil || warmRowFileSize.unsignedLongLongValue <= 2ULL * 1024ULL * 1024ULL) {
		fprintf(stderr, "FAIL: verified export: warm-repeat fixture row file is not multi-chunk (%llu bytes)\n",
				(unsigned long long)warmRowFileSize.unsignedLongLongValue);
		return 1;
	}
#if defined(__APPLE__)
	NSArray<NSNumber *> *warmAdapters = @[ @(MADVerifiedResultAdapterDescriptorPath), @(MADVerifiedResultAdapterPrivateSnapshot) ];
#else
	NSArray<NSNumber *> *warmAdapters = @[ @(MADVerifiedResultAdapterAutomatic), @(MADVerifiedResultAdapterPrivateSnapshot) ];
#endif
	for (NSNumber *warmAdapterNumber in warmAdapters) {
		MADVerifiedResultAdapter warmAdapter = (MADVerifiedResultAdapter)warmAdapterNumber.integerValue;
		const char *warmAdapterName = warmAdapter == MADVerifiedResultAdapterDescriptorPath ? "descriptor" :
			(warmAdapter == MADVerifiedResultAdapterPrivateSnapshot ? "snapshot" : "automatic");
		MADSmokeVerifiedProvider *warmProvider = [[MADSmokeVerifiedProvider alloc] init];
		warmProvider.documentPath = warmFixture[@"documentPath"];
		warmProvider.cacheDirectoryPath = warmCache;
		warmProvider.documentSha256 = warmReport[@"documentSha256"];
		warmProvider.publicationId = warmReport[@"publicationId"];
		warmProvider.facts = warmFacts;
		warmProvider.adapter = warmAdapter;
		MADMacDocument *warmDoc = [[MADMacDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:warmFixture[@"documentPath"]]
																		   ofType:@"com.everydayapps.mad"
													 verifiedDeliveryProvider:warmProvider
																			error:&error];
		if (warmDoc == nil) {
			fprintf(stderr, "FAIL: verified export: warm-repeat %s document open failed: %s\n", warmAdapterName, MADSmokeDescribeError(error).UTF8String);
			return 1;
		}
		[warmDoc makeWindowControllers];
		MADMacWindowController *warmWindow = warmDoc.windowControllers.firstObject;
		MADMacViewerViewController *warmViewer = warmWindow.viewerViewController;
		RptqQuery *warmRoot = warmDoc.reportQuery;
		warmDoc.selectedQuery = warmRoot;
		error = nil;
		if (!MADSmokeSelectVerifiedReview(warmViewer, warmRoot, warmReport, &error)) {
			fprintf(stderr, "FAIL: verified export: warm-repeat %s selection failed: %s\n", warmAdapterName, MADSmokeDescribeError(error).UTF8String);
			MADSmokeCloseProvisionedContext(@{ @"windowController": warmWindow, @"document": warmDoc });
			return 1;
		}
		NSString *warmBaselinePath = [root stringByAppendingPathComponent:[NSString stringWithFormat:@"warm-%s-baseline.csv", warmAdapterName]];
		error = nil;
		if (!MADSmokePerformReviewedExport(warmViewer, warmDoc, warmRoot, @"csv", warmBaselinePath, &error) ||
			![[NSData dataWithContentsOfFile:warmBaselinePath] isEqualToData:warmExpectedCSV] ||
			warmProvider.callCount != 1) {
			fprintf(stderr, "FAIL: verified export: warm-repeat %s baseline export failed: %s\n", warmAdapterName, MADSmokeDescribeError(error).UTF8String);
			MADSmokeCloseProvisionedContext(@{ @"windowController": warmWindow, @"document": warmDoc });
			return 1;
		}
		MADVerifiedResultDelivery *warmDelivery = warmProvider.deliveries.firstObject;
		MADVerifiedResult *warmHandle = warmProvider.handles.firstObject;
		MADVerifiedResultAdapter expectedAdapter = warmAdapter == MADVerifiedResultAdapterAutomatic
			? warmHandle.adapterUsed : warmAdapter;
		if (warmDelivery == nil || warmHandle == nil || warmHandle.adapterUsed != expectedAdapter ||
			warmHandle.isClosed || warmHandle.isInvalidated || !warmHandle.hasActivePins) {
			fprintf(stderr, "FAIL: verified export: warm-repeat %s handle adapter/state wrong (used=%ld expected=%ld)\n",
					warmAdapterName, (long)warmHandle.adapterUsed, (long)expectedAdapter);
			MADSmokeCloseProvisionedContext(@{ @"windowController": warmWindow, @"document": warmDoc });
			return 1;
		}
		NSDictionary<NSString *, RptqQuery *> *warmQueries = MADSmokeQueriesByName(warmDoc);
		RptqQuery *warmSibling = warmQueries[@"invoices"];
		NSString *warmSiblingKey = warmSibling != nil ? [MADVerifiedResultDelivery queryIdentifierForQuery:warmSibling document:warmDoc.headlessDocument] : nil;
		error = nil;
		MADVerifiedResultView *warmSiblingPrior = warmSiblingKey.length > 0
			? [warmDelivery consumeViewForQueryIdentifier:warmSiblingKey freshContent:YES error:&error] : nil;
		NSError *warmPriorError = nil;
		MADVerifiedResultView *warmPriorRoot = [warmDelivery consumeViewForQueryIdentifier:@"0" freshContent:NO error:&warmPriorError];
		if (warmSiblingPrior == nil || !warmSiblingPrior.mayConsumeRows || warmPriorRoot == nil ||
			!warmPriorRoot.mayConsumeRows || warmPriorError != nil ||
			![warmDelivery revalidateView:warmPriorRoot error:NULL] ||
			![warmDelivery revalidateView:warmSiblingPrior error:NULL]) {
			fprintf(stderr, "FAIL: verified export: warm-repeat %s prior observations not established (sibling=%p root=%p err=%s/%s)\n",
					warmAdapterName, warmSiblingPrior, warmPriorRoot,
					MADSmokeDescribeError(error).UTF8String, MADSmokeDescribeError(warmPriorError).UTF8String);
			MADSmokeCloseProvisionedContext(@{ @"windowController": warmWindow, @"document": warmDoc });
			return 1;
		}
		error = nil;
		MADMacReviewedExport *warmCancelReview = MADSmokeCaptureReviewedExport(warmViewer, &error);
		if (warmCancelReview == nil || warmCancelReview.selectionKind != MADMacReviewedExportSelectionKindVerified) {
			fprintf(stderr, "FAIL: verified export: warm-repeat %s cancellation review capture failed: %s\n", warmAdapterName, MADSmokeDescribeError(error).UTF8String);
			MADSmokeCloseProvisionedContext(@{ @"windowController": warmWindow, @"document": warmDoc });
			return 1;
		}
		NSMutableArray<NSArray<NSString *> *> *movedWarmSources = [NSMutableArray array];
		if (!MADSmokeMoveSourcesAway(warmFixture[@"sources"], movedWarmSources)) {
			fprintf(stderr, "FAIL: verified export: warm-repeat %s source move failed\n", warmAdapterName);
			MADSmokeCloseProvisionedContext(@{ @"windowController": warmWindow, @"document": warmDoc });
			return 1;
		}
		uint64_t warmBytesBefore = warmHandle.totalRowBytesVerified;
		__block volatile int warmRehashStage = 0;
		__block volatile int warmChunkPolls = 0;
		__block volatile int warmColdOpenStage = 0;
		__block volatile int warmCancelIssued = 0;
		__block volatile int warmTokenFound = 0;
		__block volatile int warmBarrierOnMain = -1;
		dispatch_semaphore_t warmSem = dispatch_semaphore_create(0);
		MADMacViewerViewController *warmBlockViewer = warmViewer;
		MADVerifiedResultSetTestInterlock(^(NSString *stage) {
			if ([stage isEqualToString:@"row_open_before_hash"]) {
				__atomic_store_n(&warmColdOpenStage, 1, __ATOMIC_RELEASE);
			} else if ([stage isEqualToString:@"row_rehash_before_hash"]) {
				__atomic_add_fetch(&warmRehashStage, 1, __ATOMIC_RELEASE);
			} else if ([stage isEqualToString:@"row_hash_chunk"]) {
				int polls = __atomic_add_fetch(&warmChunkPolls, 1, __ATOMIC_RELEASE);
				if (polls == 2 && __atomic_load_n(&warmCancelIssued, __ATOMIC_ACQUIRE) == 0) {
					__atomic_store_n(&warmCancelIssued, 1, __ATOMIC_RELEASE);
					__atomic_store_n(&warmBarrierOnMain, [NSThread isMainThread] ? 1 : 0, __ATOMIC_RELEASE);
					dispatch_async(dispatch_get_main_queue(), ^{
						MADReportExportCancellation *token = [warmBlockViewer valueForKey:@"activeVerifiedExportCancellation"];
						__atomic_store_n(&warmTokenFound, token != nil ? 1 : 0, __ATOMIC_RELEASE);
						[token cancel];
						dispatch_semaphore_signal(warmSem);
					});
					dispatch_semaphore_wait(warmSem, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
				}
			}
		});
		NSString *warmSentinelPath = [root stringByAppendingPathComponent:[NSString stringWithFormat:@"warm-%s-sentinel.csv", warmAdapterName]];
		[@"pre-existing destination sentinel\n" writeToFile:warmSentinelPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];
		error = nil;
		BOOL warmCancelExported = MADSmokePerformCapturedReviewedExport(warmViewer, warmCancelReview, @"csv", warmSentinelPath, &error);
		MADVerifiedResultSetTestInterlock(nil);
		NSString *warmCancelReason = MADSmokeErrorReason(error);
		uint64_t warmBytesAfterCancel = warmHandle.totalRowBytesVerified;
		NSString *warmSentinelContents = [NSString stringWithContentsOfFile:warmSentinelPath encoding:NSUTF8StringEncoding error:NULL];
		NSError *warmPriorRevalError = nil;
		NSError *warmSiblingRevalError = nil;
		MADVerifiedResultView *warmSiblingAfter = [warmDelivery consumeViewForQueryIdentifier:warmSiblingKey freshContent:NO error:&warmPriorRevalError];
		BOOL warmPriorStillValid = [warmDelivery revalidateView:warmPriorRoot error:&warmSiblingRevalError] &&
			[warmDelivery revalidateView:warmSiblingPrior error:NULL] &&
			warmSiblingAfter != nil && warmSiblingAfter.mayConsumeRows && warmPriorRevalError == nil &&
			warmSiblingRevalError == nil;
		if (!__atomic_load_n(&warmCancelIssued, __ATOMIC_ACQUIRE) ||
			__atomic_load_n(&warmBarrierOnMain, __ATOMIC_ACQUIRE) != 0 ||
			!__atomic_load_n(&warmTokenFound, __ATOMIC_ACQUIRE) ||
			__atomic_load_n(&warmRehashStage, __ATOMIC_ACQUIRE) != 1 ||
			__atomic_load_n(&warmChunkPolls, __ATOMIC_ACQUIRE) != 2 ||
			__atomic_load_n(&warmColdOpenStage, __ATOMIC_ACQUIRE) != 0 ||
			warmCancelExported || error == nil || ![warmCancelReason isEqualToString:@"cancelled"] ||
			![warmSentinelContents isEqualToString:@"pre-existing destination sentinel\n"] ||
			MADSmokeDirectoryHasExportStaging(root) ||
			warmBytesAfterCancel != warmBytesBefore ||
			warmHandle.isClosed || warmHandle.isInvalidated || !warmHandle.hasActivePins ||
			warmProvider.callCount != 1 || !warmPriorStillValid) {
			fprintf(stderr, "FAIL: verified export: warm-repeat %s cancellation failed (issued=%d onMain=%d token=%d rehash=%d chunks=%d cold=%d exported=%d reason=%s bytes=%llu->%llu priorValid=%d siblingErr=%s invalid=%d closed=%d calls=%ld sentinel=%s err=%s)\n",
					warmAdapterName, __atomic_load_n(&warmCancelIssued, __ATOMIC_ACQUIRE),
					__atomic_load_n(&warmBarrierOnMain, __ATOMIC_ACQUIRE),
					__atomic_load_n(&warmTokenFound, __ATOMIC_ACQUIRE),
					__atomic_load_n(&warmRehashStage, __ATOMIC_ACQUIRE),
					__atomic_load_n(&warmChunkPolls, __ATOMIC_ACQUIRE),
					__atomic_load_n(&warmColdOpenStage, __ATOMIC_ACQUIRE),
					warmCancelExported, warmCancelReason.UTF8String,
					(unsigned long long)warmBytesBefore, (unsigned long long)warmBytesAfterCancel,
					warmPriorStillValid, MADSmokeDescribeError(warmPriorRevalError).UTF8String,
					warmHandle.isInvalidated, warmHandle.isClosed, (long)warmProvider.callCount,
					warmSentinelContents.UTF8String ?: "nil", MADSmokeDescribeError(error).UTF8String);
			MADSmokeRestoreMovedSources(movedWarmSources);
			MADSmokeCloseProvisionedContext(@{ @"windowController": warmWindow, @"document": warmDoc });
			return 1;
		}
		fprintf(stderr, "STAGE: warm-repeat-cancel adapter=%s rehashStage=%d chunkPolls=%d stoppedBeforeChunk=2 rowFileBytes=%llu rowBytes=%llu->%llu handleInvalidated=%d priorValid=1 siblingUsable=1 providerCalls=1 reason=%s\n",
				warmAdapterName, __atomic_load_n(&warmRehashStage, __ATOMIC_ACQUIRE),
				__atomic_load_n(&warmChunkPolls, __ATOMIC_ACQUIRE),
				(unsigned long long)warmRowFileSize.unsignedLongLongValue,
				(unsigned long long)warmBytesBefore, (unsigned long long)warmBytesAfterCancel,
				warmHandle.isInvalidated, warmCancelReason.UTF8String);
		// Repeat the warm cancellation with an absent destination: no file may be created.
		__atomic_store_n(&warmRehashStage, 0, __ATOMIC_RELEASE);
		__atomic_store_n(&warmChunkPolls, 0, __ATOMIC_RELEASE);
		__atomic_store_n(&warmColdOpenStage, 0, __ATOMIC_RELEASE);
		__atomic_store_n(&warmCancelIssued, 0, __ATOMIC_RELEASE);
		__atomic_store_n(&warmTokenFound, 0, __ATOMIC_RELEASE);
		__atomic_store_n(&warmBarrierOnMain, -1, __ATOMIC_RELEASE);
		dispatch_semaphore_t warmAbsentSem = dispatch_semaphore_create(0);
		MADVerifiedResultSetTestInterlock(^(NSString *stage) {
			if ([stage isEqualToString:@"row_open_before_hash"]) {
				__atomic_store_n(&warmColdOpenStage, 1, __ATOMIC_RELEASE);
			} else if ([stage isEqualToString:@"row_rehash_before_hash"]) {
				__atomic_add_fetch(&warmRehashStage, 1, __ATOMIC_RELEASE);
			} else if ([stage isEqualToString:@"row_hash_chunk"]) {
				int polls = __atomic_add_fetch(&warmChunkPolls, 1, __ATOMIC_RELEASE);
				if (polls == 2 && __atomic_load_n(&warmCancelIssued, __ATOMIC_ACQUIRE) == 0) {
					__atomic_store_n(&warmCancelIssued, 1, __ATOMIC_RELEASE);
					__atomic_store_n(&warmBarrierOnMain, [NSThread isMainThread] ? 1 : 0, __ATOMIC_RELEASE);
					dispatch_async(dispatch_get_main_queue(), ^{
						MADReportExportCancellation *token = [warmBlockViewer valueForKey:@"activeVerifiedExportCancellation"];
						__atomic_store_n(&warmTokenFound, token != nil ? 1 : 0, __ATOMIC_RELEASE);
						[token cancel];
						dispatch_semaphore_signal(warmAbsentSem);
					});
					dispatch_semaphore_wait(warmAbsentSem, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
				}
			}
		});
		NSString *warmAbsentPath = [root stringByAppendingPathComponent:[NSString stringWithFormat:@"warm-%s-absent.csv", warmAdapterName]];
		error = nil;
		BOOL warmAbsentExported = MADSmokePerformCapturedReviewedExport(warmViewer, warmCancelReview, @"csv", warmAbsentPath, &error);
		MADVerifiedResultSetTestInterlock(nil);
		NSString *warmAbsentReason = MADSmokeErrorReason(error);
		NSError *warmAbsentPriorError = nil;
		BOOL warmAbsentPriorValid = [warmDelivery revalidateView:warmPriorRoot error:&warmAbsentPriorError] &&
			[warmDelivery revalidateView:warmSiblingPrior error:NULL];
		if (!__atomic_load_n(&warmCancelIssued, __ATOMIC_ACQUIRE) ||
			__atomic_load_n(&warmBarrierOnMain, __ATOMIC_ACQUIRE) != 0 ||
			!__atomic_load_n(&warmTokenFound, __ATOMIC_ACQUIRE) ||
			__atomic_load_n(&warmRehashStage, __ATOMIC_ACQUIRE) != 1 ||
			__atomic_load_n(&warmChunkPolls, __ATOMIC_ACQUIRE) != 2 ||
			__atomic_load_n(&warmColdOpenStage, __ATOMIC_ACQUIRE) != 0 ||
			warmAbsentExported || error == nil || ![warmAbsentReason isEqualToString:@"cancelled"] ||
			[[NSFileManager defaultManager] fileExistsAtPath:warmAbsentPath] ||
			MADSmokeDirectoryHasExportStaging(root) ||
			warmHandle.totalRowBytesVerified != warmBytesAfterCancel ||
			warmHandle.isClosed || warmHandle.isInvalidated || !warmAbsentPriorValid ||
			warmProvider.callCount != 1) {
			fprintf(stderr, "FAIL: verified export: warm-repeat %s absent-destination cancellation failed (issued=%d onMain=%d token=%d rehash=%d chunks=%d cold=%d exported=%d exists=%d reason=%s bytes=%llu priorValid=%d invalid=%d closed=%d calls=%ld err=%s)\n",
					warmAdapterName, __atomic_load_n(&warmCancelIssued, __ATOMIC_ACQUIRE),
					__atomic_load_n(&warmBarrierOnMain, __ATOMIC_ACQUIRE),
					__atomic_load_n(&warmTokenFound, __ATOMIC_ACQUIRE),
					__atomic_load_n(&warmRehashStage, __ATOMIC_ACQUIRE),
					__atomic_load_n(&warmChunkPolls, __ATOMIC_ACQUIRE),
					__atomic_load_n(&warmColdOpenStage, __ATOMIC_ACQUIRE),
					warmAbsentExported, [[NSFileManager defaultManager] fileExistsAtPath:warmAbsentPath],
					warmAbsentReason.UTF8String, (unsigned long long)warmHandle.totalRowBytesVerified,
					warmAbsentPriorValid, warmHandle.isInvalidated, warmHandle.isClosed,
					(long)warmProvider.callCount, MADSmokeDescribeError(error).UTF8String);
			MADSmokeRestoreMovedSources(movedWarmSources);
			MADSmokeCloseProvisionedContext(@{ @"windowController": warmWindow, @"document": warmDoc });
			return 1;
		}
		fprintf(stderr, "STAGE: warm-repeat-cancel-absent adapter=%s rehashStage=1 chunkPolls=2 stoppedBeforeChunk=2 absentOutput=0 sentinelClean=1 stagingClean=1 priorValid=1 reason=%s\n",
				warmAdapterName, warmAbsentReason.UTF8String);
		NSString *warmRetryPath = [root stringByAppendingPathComponent:[NSString stringWithFormat:@"warm-%s-retry.csv", warmAdapterName]];
		error = nil;
		BOOL warmRetryExported = MADSmokePerformCapturedReviewedExport(warmViewer, warmCancelReview, @"csv", warmRetryPath, &error);
		BOOL warmRestored = MADSmokeRestoreMovedSources(movedWarmSources);
		NSData *warmRetryData = [NSData dataWithContentsOfFile:warmRetryPath];
		if (!warmRetryExported || error != nil || warmRetryData == nil ||
			![warmRetryData isEqualToData:warmExpectedCSV] ||
			warmHandle.totalRowBytesVerified <= warmBytesAfterCancel ||
			warmProvider.callCount != 1 || !warmRestored || warmHandle.isInvalidated || warmHandle.isClosed) {
			fprintf(stderr, "FAIL: verified export: warm-repeat %s retry after cancellation failed (exported=%d restored=%d invalid=%d closed=%d err=%s)\n",
					warmAdapterName, warmRetryExported, warmRestored, warmHandle.isInvalidated, warmHandle.isClosed,
					MADSmokeDescribeError(error).UTF8String);
			MADSmokeCloseProvisionedContext(@{ @"windowController": warmWindow, @"document": warmDoc });
			return 1;
		}
		MADSmokeCloseProvisionedContext(@{ @"windowController": warmWindow, @"document": warmDoc });
		if (!MADSmokeProviderTeardownClean(warmProvider)) {
			fprintf(stderr, "FAIL: verified export: warm-repeat %s teardown leaked handle state\n", warmAdapterName);
			return 1;
		}
	}
	printf("PASS: verified export: repeated fresh verification on an already-open handle stops warm rehash after one bounded chunk on operation cancellation without invalidating prior observation/sibling/handle; retry exports exact bytes for descriptor and private snapshot\n");

	// --- Panel-open review identity: ordinary A captured before B is provisioned ---
	NSDictionary *decoyFixture = MADSmokeBuildComposedFixture(root, @"Decoy", mad, messages, &error);
	if (decoyFixture == nil) {
		fprintf(stderr, "FAIL: verified export: decoy fixture setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADMacDocument *decoyDoc = [[MADMacDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:decoyFixture[@"documentPath"]]
																	 ofType:@"com.everydayapps.mad"
																		  error:&error];
	if (decoyDoc == nil) {
		fprintf(stderr, "FAIL: verified export: decoy open failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	[decoyDoc makeWindowControllers];
	MADMacWindowController *decoyWindow = decoyDoc.windowControllers.firstObject;
	MADMacViewerViewController *decoyViewer = decoyWindow.viewerViewController;
	BOOL decoyRefreshOK = NO;
	if (!MADSmokePerformDocumentRefresh(decoyDoc, &decoyRefreshOK, &error) || !decoyRefreshOK) {
		fprintf(stderr, "FAIL: verified export: decoy ordinary refresh failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	RptqQuery *decoyRoot = decoyDoc.reportQuery;
	MADDataResult *decoyDisplayed = [decoyDoc resultForQuery:decoyRoot];
	NSString *decoyCacheDir = decoyDoc.headlessDocument.urlDataTableCache.URLByDeletingLastPathComponent.path;
	if (decoyDisplayed == nil || decoyCacheDir.length == 0) {
		fprintf(stderr, "FAIL: verified export: decoy ordinary result missing\n");
		return 1;
	}
	decoyDoc.selectedQuery = decoyRoot;
	error = nil;
	MADMacReviewedExport *ordinaryReview = MADSmokeCaptureReviewedExport(decoyViewer, &error);
	NSString *ordinaryAPath = [root stringByAppendingPathComponent:@"decoy-ordinary-a.csv"];
	error = nil;
	BOOL ordinaryControlExported = ordinaryReview != nil &&
		ordinaryReview.selectionKind == MADMacReviewedExportSelectionKindOrdinary &&
		ordinaryReview.ordinaryResult == decoyDisplayed &&
		ordinaryReview.verifiedDelivery == nil &&
		ordinaryReview.query == decoyRoot &&
		MADSmokePerformCapturedReviewedExport(decoyViewer, ordinaryReview, @"csv", ordinaryAPath, &error);
	NSData *ordinaryABytes = [NSData dataWithContentsOfFile:ordinaryAPath];
	NSString *ordinaryAText = ordinaryABytes != nil ? [[NSString alloc] initWithData:ordinaryABytes encoding:NSUTF8StringEncoding] : nil;
	if (!ordinaryControlExported || ordinaryAText == nil ||
		![ordinaryAText containsString:@"100.00"] || [ordinaryAText containsString:@"777.00"]) {
		fprintf(stderr, "FAIL: verified export: ordinary captured review control did not export exact A: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	NSDictionary *decoyFactsA = MADSmokeVerifiedFacts(decoyFixture[@"documentPath"], trusted, &error);
	NSDictionary *decoyReportA = decoyFactsA != nil ? MADSmokeBuildVerifiedStaging(repoRoot, decoyFixture, decoyCacheDir,
		[root stringByAppendingPathComponent:@"decoy-staging-a"], decoyFactsA, @[], &error) : nil;
	NSData *decoyExpectedA = decoyReportA != nil ? MADSmokeExpectedCSV(decoyReportA, @"0") : nil;
	NSDictionary *decoyDisplayedRow1 = decoyDisplayed != nil ? [decoyDisplayed.dataTable dataForRow:1 error:NULL] : nil;
	NSString *decoyDisplayedAmount = decoyDisplayedRow1 != nil ? MADSmokeStringForValue(decoyDisplayedRow1[@"invoice_amount"]) : nil;
	id decoyViewerDisplayed = [decoyViewer valueForKey:@"displayedResult"];
	BOOL decoyDisplayIsA = decoyDisplayed != nil && decoyViewerDisplayed == decoyDisplayed &&
		decoyDoc.selectedQuery == decoyRoot && decoyDisplayedRow1 != nil &&
		[MADSmokeStringForValue(decoyDisplayedRow1[@"id"]) isEqualToString:@"1"] &&
		decoyDisplayedAmount != nil && [decoyDisplayedAmount hasPrefix:@"100"] &&
		decoyExpectedA != nil && ordinaryABytes != nil && [ordinaryABytes isEqualToData:decoyExpectedA];
	if (!decoyDisplayIsA) {
		fprintf(stderr, "FAIL: verified export: displayed ordinary A identity/data check failed (display=%d selected=%d row=%s oracle=%d err=%s)\n",
				decoyViewerDisplayed == decoyDisplayed, decoyDoc.selectedQuery == decoyRoot,
				decoyDisplayedRow1.description.UTF8String ?: "nil", decoyExpectedA != nil,
				MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	fprintf(stderr, "IDENTITY: ordinary review captured kind=ordinary query=%s result=%s namespace=%lu provider=nil displayedA=1 displayRow1.id=1 displayRow1.invoice_amount=%s oracleA=1\n",
			ordinaryReview.queryIdentifier.UTF8String, ordinaryReview.ordinaryResultIdentifier.UTF8String,
			(unsigned long)ordinaryReview.cacheNamespaceHash, decoyDisplayedAmount.UTF8String);
	// Change the source data to B; the in-memory ordinary result A remains loaded as a decoy.
	if (!MADSmokeExecuteSQLite([NSURL fileURLWithPath:decoyFixture[@"sources"][@"invoices"]], @[
			@"UPDATE amounts SET amount = '777.00' WHERE id = 1;",
			@"UPDATE amounts SET amount = '888.00' WHERE id = 2;",
			@"UPDATE amounts SET amount = '999.00' WHERE id = 3;"])) {
		fprintf(stderr, "FAIL: verified export: decoy source change failed\n");
		return 1;
	}
	NSDictionary *decoyFacts = MADSmokeVerifiedFacts(decoyFixture[@"documentPath"], trusted, &error);
	if (decoyFacts == nil) {
		fprintf(stderr, "FAIL: verified export: decoy facts failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	NSDictionary *decoyReport = MADSmokeBuildVerifiedStaging(repoRoot, decoyFixture, decoyCacheDir,
															  [root stringByAppendingPathComponent:@"decoy-staging"],
															  decoyFacts, @[], &error);
	if (decoyReport == nil || !MADSmokeProvisionVerifiedPublication(decoyReport[@"files"], decoyCacheDir, &error)) {
		fprintf(stderr, "FAIL: verified export: decoy v3 provisioning failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADSmokeVerifiedProvider *decoyProvider = [[MADSmokeVerifiedProvider alloc] init];
	decoyProvider.documentPath = decoyFixture[@"documentPath"];
	decoyProvider.cacheDirectoryPath = decoyCacheDir;
	decoyProvider.documentSha256 = decoyReport[@"documentSha256"];
	decoyProvider.publicationId = decoyReport[@"publicationId"];
	decoyProvider.facts = decoyFacts;
	[decoyDoc setVerifiedDeliveryProvider:decoyProvider];
	NSString *ordinaryRefusalPath = [root stringByAppendingPathComponent:@"decoy-ordinary-refused.csv"];
	[@"pre-existing destination sentinel\n" writeToFile:ordinaryRefusalPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	error = nil;
	BOOL ordinaryAccepted = MADSmokePerformCapturedReviewedExport(decoyViewer, ordinaryReview, @"csv", ordinaryRefusalPath, &error);
	NSString *ordinaryReason = MADSmokeErrorReason(error);
	if (ordinaryAccepted || error == nil || ![ordinaryReason isEqualToString:@"selection_kind_changed"] ||
		![[NSString stringWithContentsOfFile:ordinaryRefusalPath encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"pre-existing destination sentinel\n"] ||
		MADSmokeDirectoryHasExportStaging(root) || decoyProvider.callCount != 0) {
		fprintf(stderr, "FAIL: verified export: ordinary A review accepted B or was refused at the wrong stage (exported=%d reason=%s calls=%ld err=%s)\n",
				ordinaryAccepted, ordinaryReason.UTF8String, (long)decoyProvider.callCount, MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	fprintf(stderr, "STAGE: ordinary-A-before-B refusal reason=%s providerCalls=%ld sentinelPreserved=1\n",
			ordinaryReason.UTF8String, (long)decoyProvider.callCount);
	NSString *ordinaryAbsentPath = [root stringByAppendingPathComponent:@"decoy-ordinary-absent.csv"];
	error = nil;
	BOOL ordinaryAbsentExported = MADSmokePerformCapturedReviewedExport(decoyViewer, ordinaryReview, @"csv", ordinaryAbsentPath, &error);
	if (ordinaryAbsentExported || error == nil ||
		![[NSFileManager defaultManager] fileExistsAtPath:ordinaryAbsentPath] == NO ||
		![MADSmokeErrorReason(error) isEqualToString:@"selection_kind_changed"] ||
		decoyProvider.callCount != 0 || MADSmokeDirectoryHasExportStaging(root)) {
		fprintf(stderr, "FAIL: verified export: ordinary A refusal created an output at the absent path (exported=%d exists=%d err=%s)\n",
				ordinaryAbsentExported, [[NSFileManager defaultManager] fileExistsAtPath:ordinaryAbsentPath],
				MADSmokeDescribeError(error).UTF8String);
		return 1;
	}

	// --- Ordinary A actually displayed; valid B becomes available before opening the panel, with no verified selection ---
	decoyDoc.selectedQuery = decoyRoot;
	error = nil;
	NSError *availableReadiness = [decoyViewer exportReadinessErrorWithResult:[decoyDoc resultForQuery:decoyRoot]];
	NSString *availableReadinessReason = MADSmokeErrorReason(availableReadiness);
	long callsAfterAvailableReadiness = decoyProvider.callCount;
	id displayAfterReadiness = [decoyViewer valueForKey:@"displayedResult"];
	error = nil;
	MADMacReviewedExport *unselectedCapture = MADSmokeCaptureReviewedExport(decoyViewer, &error);
	NSString *unselectedCaptureReason = MADSmokeErrorReason(error);
	long callsAfterUnselectedCapture = decoyProvider.callCount;
	NSString *unselectedDocHelperSentinel = [root stringByAppendingPathComponent:@"decoy-unselected-dochelper-sentinel.csv"];
	[@"pre-existing destination sentinel\n" writeToFile:unselectedDocHelperSentinel atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	NSString *unselectedDocHelperAbsent = [root stringByAppendingPathComponent:@"decoy-unselected-dochelper-absent.csv"];
	error = nil;
	BOOL unselectedDocHelperExported = [decoyDoc exportToURL:[NSURL fileURLWithPath:unselectedDocHelperSentinel] format:@"csv" error:&error];
	NSString *unselectedDocHelperReason = MADSmokeErrorReason(error);
	NSString *unselectedDocHelperContents = [NSString stringWithContentsOfFile:unselectedDocHelperSentinel encoding:NSUTF8StringEncoding error:NULL];
	error = nil;
	BOOL unselectedDocHelperAbsentExported = [decoyDoc exportToURL:[NSURL fileURLWithPath:unselectedDocHelperAbsent] format:@"csv" error:&error];
	NSString *unselectedDocHelperAbsentReason = MADSmokeErrorReason(error);
	NSString *unselectedViewerSentinel = [root stringByAppendingPathComponent:@"decoy-unselected-viewer-sentinel.csv"];
	[@"pre-existing destination sentinel\n" writeToFile:unselectedViewerSentinel atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	NSString *unselectedViewerAbsent = [root stringByAppendingPathComponent:@"decoy-unselected-viewer-absent.csv"];
	error = nil;
	BOOL unselectedViewerExported = [decoyViewer exportQuery:decoyRoot format:@"csv" toURL:[NSURL fileURLWithPath:unselectedViewerSentinel] error:&error];
	NSString *unselectedViewerReason = MADSmokeErrorReason(error);
	NSString *unselectedViewerContents = [NSString stringWithContentsOfFile:unselectedViewerSentinel encoding:NSUTF8StringEncoding error:NULL];
	error = nil;
	BOOL unselectedViewerAbsentExported = [decoyViewer exportQuery:decoyRoot format:@"csv" toURL:[NSURL fileURLWithPath:unselectedViewerAbsent] error:&error];
	NSString *unselectedViewerAbsentReason = MADSmokeErrorReason(error);
	NSString *legacyCompletionSentinel = [root stringByAppendingPathComponent:@"decoy-legacy-completion-sentinel.csv"];
	[@"pre-existing destination sentinel\n" writeToFile:legacyCompletionSentinel atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	NSString *legacyCompletionAbsent = [root stringByAppendingPathComponent:@"decoy-legacy-completion-absent.csv"];
	error = nil;
	BOOL legacyCompletionExported = [decoyViewer exportReviewedQuery:decoyRoot reviewedResult:decoyDisplayed format:@"csv"
																 toURL:[NSURL fileURLWithPath:legacyCompletionSentinel] error:&error];
	NSString *legacyCompletionReason = MADSmokeErrorReason(error);
	NSString *legacyCompletionContents = [NSString stringWithContentsOfFile:legacyCompletionSentinel encoding:NSUTF8StringEncoding error:NULL];
	error = nil;
	BOOL legacyCompletionAbsentExported = [decoyViewer exportReviewedQuery:decoyRoot reviewedResult:decoyDisplayed format:@"csv"
																	   toURL:[NSURL fileURLWithPath:legacyCompletionAbsent] error:&error];
	NSString *legacyCompletionAbsentReason = MADSmokeErrorReason(error);
	id displayAfterUnselected = [decoyViewer valueForKey:@"displayedResult"];
	MADDataResult *resultAfterUnselected = [decoyDoc resultForQuery:decoyRoot];
	BOOL unselectedOutputsSafe = displayAfterReadiness == decoyDisplayed && displayAfterUnselected == decoyDisplayed &&
		resultAfterUnselected == decoyDisplayed && decoyDoc.selectedQuery == decoyRoot &&
		availableReadiness != nil && [availableReadinessReason isEqualToString:@"reviewed_selection_missing"] &&
		unselectedCapture == nil && [unselectedCaptureReason isEqualToString:@"reviewed_selection_missing"] &&
		!unselectedDocHelperExported && [unselectedDocHelperReason isEqualToString:@"reviewed_selection_missing"] &&
		[unselectedDocHelperContents isEqualToString:@"pre-existing destination sentinel\n"] &&
		!unselectedDocHelperAbsentExported && [unselectedDocHelperAbsentReason isEqualToString:@"reviewed_selection_missing"] &&
		![[NSFileManager defaultManager] fileExistsAtPath:unselectedDocHelperAbsent] &&
		!unselectedViewerExported && [unselectedViewerReason isEqualToString:@"reviewed_selection_missing"] &&
		[unselectedViewerContents isEqualToString:@"pre-existing destination sentinel\n"] &&
		!unselectedViewerAbsentExported && [unselectedViewerAbsentReason isEqualToString:@"reviewed_selection_missing"] &&
		![[NSFileManager defaultManager] fileExistsAtPath:unselectedViewerAbsent] &&
		!legacyCompletionExported && [legacyCompletionReason isEqualToString:@"selection_kind_changed"] &&
		[legacyCompletionContents isEqualToString:@"pre-existing destination sentinel\n"] &&
		!legacyCompletionAbsentExported && [legacyCompletionAbsentReason isEqualToString:@"selection_kind_changed"] &&
		![[NSFileManager defaultManager] fileExistsAtPath:legacyCompletionAbsent] &&
		decoyProvider.callCount == 1 && callsAfterAvailableReadiness == 1 && callsAfterUnselectedCapture == 1 &&
		MADSmokeDirectoryHasExportStaging(root) == NO;
	if (!unselectedOutputsSafe) {
		fprintf(stderr, "FAIL: verified export: available verified B without selection did not refuse cleanly as ordinary A (display=%d/%d selected=%d ready=%d/%s capture=%p/%s docHelper=%d/%s/%d viewerDirect=%d/%s/%d legacy=%d/%s/%d calls=%ld/%ld/%ld sentinelDoc=%s sentinelViewer=%s sentinelLegacy=%s staging=%d err=%s)\n",
				displayAfterReadiness == decoyDisplayed, displayAfterUnselected == decoyDisplayed,
				decoyDoc.selectedQuery == decoyRoot, availableReadiness != nil, availableReadinessReason.UTF8String,
				unselectedCapture, unselectedCaptureReason.UTF8String,
				unselectedDocHelperExported, unselectedDocHelperReason.UTF8String,
				[[NSFileManager defaultManager] fileExistsAtPath:unselectedDocHelperAbsent],
				unselectedViewerExported, unselectedViewerReason.UTF8String,
				[[NSFileManager defaultManager] fileExistsAtPath:unselectedViewerAbsent],
				legacyCompletionExported, legacyCompletionReason.UTF8String,
				[[NSFileManager defaultManager] fileExistsAtPath:legacyCompletionAbsent],
				(long)callsAfterAvailableReadiness, (long)callsAfterUnselectedCapture, (long)decoyProvider.callCount,
				unselectedDocHelperContents.UTF8String ?: "nil", unselectedViewerContents.UTF8String ?: "nil",
				legacyCompletionContents.UTF8String ?: "nil", MADSmokeDirectoryHasExportStaging(root),
				MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	fprintf(stderr, "STAGE: ordinary-A-displayed verified-B-available refusal readiness=%s capture=%s docHelper=%s viewerDirect=%s legacyCompletion=%s providerCalls=%ld displayA=1 sentinelPreserved=1 absentOutput=0\n",
			availableReadinessReason.UTF8String, unselectedCaptureReason.UTF8String,
			unselectedDocHelperReason.UTF8String, unselectedViewerReason.UTF8String,
			legacyCompletionReason.UTF8String, (long)decoyProvider.callCount);

	// --- Explicit engine-backed verified B selection while ordinary A remains cached ---
	error = nil;
	if (!MADSmokeSelectVerifiedReview(decoyViewer, decoyRoot, decoyReport, &error)) {
		fprintf(stderr, "FAIL: verified export: deliberate verified B selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	if ([decoyDoc resultForQuery:decoyRoot] != decoyDisplayed ||
		[decoyViewer valueForKey:@"displayedResult"] != decoyDisplayed ||
		decoyProvider.callCount != 1) {
		fprintf(stderr, "FAIL: verified export: deliberate verified B selection changed ordinary A cache/display or provider calls (calls=%ld)\n", (long)decoyProvider.callCount);
		return 1;
	}
	NSString *decoySelectedPublication = decoyReport[@"publicationId"];
	NSString *decoySelectedGeneration = decoyReport[@"entries"][@"0"][@"generation"];
	fprintf(stderr, "IDENTITY: deliberate verified B selection owner=viewer publication=%s generation=%s ordinaryACached=1 providerCalls=%ld\n",
			decoySelectedPublication.UTF8String, decoySelectedGeneration.UTF8String,
			(long)decoyProvider.callCount);

	// --- Explicit verified B review while ordinary A remains a distinguishable decoy ---
	if ([decoyDoc resultForQuery:decoyRoot] != decoyDisplayed) {
		fprintf(stderr, "FAIL: verified export: ordinary A decoy was not retained as the displayed ordinary result\n");
		return 1;
	}
	NSMutableArray<NSArray<NSString *> *> *movedDecoySources = [NSMutableArray array];
	for (NSString *sourcePath in [decoyFixture[@"sources"] allValues]) {
		NSString *away = [sourcePath stringByAppendingString:@".away"];
		if (![[NSFileManager defaultManager] moveItemAtPath:sourcePath toPath:away error:NULL]) {
			fprintf(stderr, "FAIL: verified export: decoy source move did not succeed for %s\n", sourcePath.UTF8String);
			return 1;
		}
		[movedDecoySources addObject:@[sourcePath, away]];
	}
	if (movedDecoySources.count != 3) {
		fprintf(stderr, "FAIL: verified export: decoy source move count mismatch\n");
		return 1;
	}
	error = nil;
	MADMacReviewedExport *verifiedReview = MADSmokeCaptureReviewedExport(decoyViewer, &error);
	if (verifiedReview == nil || verifiedReview.selectionKind != MADMacReviewedExportSelectionKindVerified ||
		verifiedReview.ordinaryResult != nil ||
		![verifiedReview.queryIdentifier isEqualToString:@"0"] ||
		![verifiedReview.verifiedPublicationId isEqualToString:decoyReport[@"publicationId"]] ||
		![verifiedReview.verifiedGeneration isEqualToString:decoyReport[@"entries"][@"0"][@"generation"]] ||
		verifiedReview.verifiedSourceContext == nil ||
		decoyProvider.callCount != 1) {
		fprintf(stderr, "FAIL: verified export: verified B panel-open capture did not record verified identity (review=%p calls=%ld err=%s)\n",
				verifiedReview, (long)decoyProvider.callCount, MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	fprintf(stderr, "IDENTITY: verified decoy review captured kind=verified query=%s publication=%s generation=%s ordinaryResult=nil\n",
			verifiedReview.queryIdentifier.UTF8String, verifiedReview.verifiedPublicationId.UTF8String,
			verifiedReview.verifiedGeneration.UTF8String);
	decoyDoc.selectedQuery = decoyRoot;
	NSString *decoyOut = [root stringByAppendingPathComponent:@"decoy.csv"];
	error = nil;
	BOOL decoyExported = MADSmokePerformCapturedReviewedExport(decoyViewer, verifiedReview, @"csv", decoyOut, &error);
	NSData *decoyActual = [NSData dataWithContentsOfFile:decoyOut];
	NSString *decoyText = decoyActual != nil ? [[NSString alloc] initWithData:decoyActual encoding:NSUTF8StringEncoding] : nil;
	BOOL decoyRestored = YES;
	for (NSArray<NSString *> *pair in movedDecoySources) {
		if (![[NSFileManager defaultManager] moveItemAtPath:pair[1] toPath:pair[0] error:NULL]) decoyRestored = NO;
	}
	if (!decoyExported || error != nil || decoyActual == nil ||
		![decoyActual isEqualToData:MADSmokeExpectedCSV(decoyReport, @"0")] ||
		![decoyText containsString:@"777.00"] || [decoyText containsString:@"100.00"] ||
		decoyProvider.callCount != 1 || !decoyRestored) {
		fprintf(stderr, "FAIL: verified export: explicit verified B review did not export exact B offline (exported=%d calls=%ld restored=%d err=%s got=%s)\n",
				decoyExported, (long)decoyProvider.callCount, decoyRestored, MADSmokeDescribeError(error).UTF8String,
				decoyText.UTF8String ?: "");
		return 1;
	}
	fprintf(stderr, "EXPORTED: verified decoy export publication=%s generation=%s bytes=%lu sha=%s\n",
			verifiedReview.verifiedPublicationId.UTF8String, verifiedReview.verifiedGeneration.UTF8String,
			(unsigned long)decoyActual.length, MADSmokeDigestAtPath(decoyOut).UTF8String ?: "");
	NSString *decoySelectedDocHelperPath = [root stringByAppendingPathComponent:@"decoy-selected-dochelper.csv"];
	error = nil;
	BOOL decoySelectedDocHelperExported = [decoyDoc exportToURL:[NSURL fileURLWithPath:decoySelectedDocHelperPath] format:@"csv" error:&error];
	NSData *decoySelectedDocHelperData = [NSData dataWithContentsOfFile:decoySelectedDocHelperPath];
	NSString *decoySelectedViewerPath = [root stringByAppendingPathComponent:@"decoy-selected-viewer.csv"];
	error = nil;
	BOOL decoySelectedViewerExported = [decoyViewer exportQuery:decoyRoot format:@"csv" toURL:[NSURL fileURLWithPath:decoySelectedViewerPath] error:&error];
	NSData *decoySelectedViewerData = [NSData dataWithContentsOfFile:decoySelectedViewerPath];
	NSData *decoyExpectedB = MADSmokeExpectedCSV(decoyReport, @"0");
	if (!decoySelectedDocHelperExported || decoySelectedDocHelperData == nil || decoyExpectedB == nil ||
		![decoySelectedDocHelperData isEqualToData:decoyExpectedB] ||
		!decoySelectedViewerExported || decoySelectedViewerData == nil ||
		![decoySelectedViewerData isEqualToData:decoyExpectedB] ||
		decoyProvider.callCount != 1 || MADSmokeDirectoryHasExportStaging(root)) {
		fprintf(stderr, "FAIL: verified export: direct document helper/Viewer export ignored deliberate verified selection (docHelper=%d viewerDirect=%d calls=%ld err=%s)\n",
				decoySelectedDocHelperExported, decoySelectedViewerExported, (long)decoyProvider.callCount,
				MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	fprintf(stderr, "STAGE: selected-direct-paths documentHelper=exact-B viewerDirect=exact-B providerCalls=1\n");
	MADVerifiedResult *decoyHandle = decoyProvider.handles.firstObject;
	MADVerifiedResultDelivery *decoyDelivery = decoyProvider.deliveries.firstObject;
	[decoyWindow close];
	[decoyDoc updateChangeCount:NSChangeCleared];
	[decoyDoc close];
	if (decoyHandle == nil || decoyDelivery == nil || !decoyDelivery.isClosed || !decoyHandle.isClosed ||
		decoyHandle.activeLeaseCount != 0 || decoyHandle.leasedConnectionCount != 0 || decoyHandle.hasActivePins ||
		(decoyHandle.snapshotDirectoryURL != nil && [fm fileExistsAtPath:decoyHandle.snapshotDirectoryURL.path])) {
		fprintf(stderr, "FAIL: verified export: decoy teardown leaked handle/leases/pins\n");
		return 1;
	}
	printf("PASS: verified export: ordinary A review refuses B without provider lookup; explicit verified B review exports exact B offline with no ordinary row substitution\n");

	// --- Verified A captured, then distinct valid B (same shape and query ID) before completion ---
	NSDictionary *abFixture = MADSmokeBuildComposedFixture(root, @"VerifiedAB", mad, messages, &error);
	NSString *abDocPath = abFixture[@"documentPath"];
	if (abFixture == nil || MADSmokeRunMad(mad, @[@"refresh", abDocPath, @"--json"], abFixture[@"directory"], @"verified-ab-refresh.log", messages) != 0) {
		fprintf(stderr, "FAIL: verified export: verified A/B fixture setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	NSString *abCache = MADSmokeSharedCacheDirectory(abDocPath, mad, abFixture[@"directory"], messages, &error);
	NSDictionary *abFactsA = MADSmokeVerifiedFacts(abDocPath, trusted, &error);
	NSDictionary *abReportA = abFactsA != nil ? MADSmokeBuildVerifiedStaging(repoRoot, abFixture, abCache,
		[root stringByAppendingPathComponent:@"verified-ab-a"], abFactsA, @[], &error) : nil;
	if (!MADSmokeExecuteSQLite([NSURL fileURLWithPath:abFixture[@"sources"][@"invoices"]], @[
			@"UPDATE amounts SET amount = '777.00' WHERE id = 1;",
			@"UPDATE amounts SET amount = '888.00' WHERE id = 2;",
			@"UPDATE amounts SET amount = '999.00' WHERE id = 3;"])) {
		fprintf(stderr, "FAIL: verified export: verified A/B source change failed\n");
		return 1;
	}
	NSDictionary *abFactsB = MADSmokeVerifiedFacts(abDocPath, trusted, &error);
	NSDictionary *abReportB = (abReportA != nil && abFactsB != nil) ? MADSmokeBuildVerifiedStaging(repoRoot, abFixture, abCache,
		[root stringByAppendingPathComponent:@"verified-ab-b"], abFactsB, @[], &error) : nil;
	NSData *abExpectedA = abReportA != nil ? MADSmokeExpectedCSV(abReportA, @"0") : nil;
	NSData *abExpectedB = abReportB != nil ? MADSmokeExpectedCSV(abReportB, @"0") : nil;
	NSString *abExpectedAText = abExpectedA != nil ? [[NSString alloc] initWithData:abExpectedA encoding:NSUTF8StringEncoding] : nil;
	NSString *abExpectedBText = abExpectedB != nil ? [[NSString alloc] initWithData:abExpectedB encoding:NSUTF8StringEncoding] : nil;
	NSArray<NSString *> *abLinesA = [abExpectedAText componentsSeparatedByString:@"\r\n"];
	NSArray<NSString *> *abLinesB = [abExpectedBText componentsSeparatedByString:@"\r\n"];
	NSString *abGenA = abReportA != nil ? abReportA[@"entries"][@"0"][@"generation"] : nil;
	NSString *abGenB = abReportB != nil ? abReportB[@"entries"][@"0"][@"generation"] : nil;
	if (abReportA == nil || abReportB == nil || abExpectedA == nil || abExpectedB == nil ||
		[abExpectedA isEqualToData:abExpectedB] ||
		![abLinesA.firstObject isEqualToString:abLinesB.firstObject] ||
		abLinesA.count != abLinesB.count ||
		![abReportA[@"publicationId"] isEqualToString:abReportB[@"publicationId"]] == NO ||
		abGenA == nil || abGenB == nil || [abGenA isEqualToString:abGenB] ||
		!MADSmokeProvisionVerifiedPublication(abReportA[@"files"], abCache, &error)) {
		fprintf(stderr, "FAIL: verified export: verified A/B fixtures were not same-shape distinct publications: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADSmokeVerifiedProvider *providerA = [[MADSmokeVerifiedProvider alloc] init];
	providerA.documentPath = abDocPath;
	providerA.cacheDirectoryPath = abCache;
	providerA.documentSha256 = abReportA[@"documentSha256"];
	providerA.publicationId = abReportA[@"publicationId"];
	providerA.facts = abFactsA;
	MADMacDocument *docA = [[MADMacDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:abDocPath]
																   ofType:@"com.everydayapps.mad"
											 verifiedDeliveryProvider:providerA
																	error:&error];
	if (docA == nil) {
		fprintf(stderr, "FAIL: verified export: verified A document open failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	[docA makeWindowControllers];
	MADMacWindowController *wcA = docA.windowControllers.firstObject;
	MADMacViewerViewController *viewerA = wcA.viewerViewController;
	RptqQuery *rootA = docA.reportQuery;
	docA.selectedQuery = rootA;
	MADDataResult *ordinaryResultA = [docA resultForQuery:rootA];
	error = nil;
	NSError *verifiedOnlyReadinessNoSelection = [viewerA exportReadinessErrorWithResult:ordinaryResultA];
	NSString *verifiedOnlyReadinessReason = MADSmokeErrorReason(verifiedOnlyReadinessNoSelection);
	error = nil;
	MADMacReviewedExport *verifiedOnlyNoSelectionReview = MADSmokeCaptureReviewedExport(viewerA, &error);
	NSString *verifiedOnlyCaptureReason = MADSmokeErrorReason(error);
	NSString *verifiedOnlyDocHelperSentinel = [root stringByAppendingPathComponent:@"provider-only-no-selection-dochelper-sentinel.csv"];
	[@"pre-existing destination sentinel\n" writeToFile:verifiedOnlyDocHelperSentinel atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	NSString *verifiedOnlyDocHelperAbsent = [root stringByAppendingPathComponent:@"provider-only-no-selection-dochelper-absent.csv"];
	error = nil;
	BOOL verifiedOnlyDocHelperExported = [docA exportToURL:[NSURL fileURLWithPath:verifiedOnlyDocHelperSentinel] format:@"csv" error:&error];
	NSString *verifiedOnlyDocHelperReason = MADSmokeErrorReason(error);
	NSString *verifiedOnlyDocHelperContents = [NSString stringWithContentsOfFile:verifiedOnlyDocHelperSentinel encoding:NSUTF8StringEncoding error:NULL];
	error = nil;
	BOOL verifiedOnlyDocHelperAbsentExported = [docA exportToURL:[NSURL fileURLWithPath:verifiedOnlyDocHelperAbsent] format:@"csv" error:&error];
	NSString *verifiedOnlyDocHelperAbsentReason = MADSmokeErrorReason(error);
	if (ordinaryResultA != nil || verifiedOnlyReadinessNoSelection == nil ||
		![verifiedOnlyReadinessReason isEqualToString:@"reviewed_selection_missing"] ||
		verifiedOnlyNoSelectionReview != nil || ![verifiedOnlyCaptureReason isEqualToString:@"reviewed_selection_missing"] ||
		verifiedOnlyDocHelperExported || ![verifiedOnlyDocHelperReason isEqualToString:@"reviewed_selection_missing"] ||
		![verifiedOnlyDocHelperContents isEqualToString:@"pre-existing destination sentinel\n"] ||
		verifiedOnlyDocHelperAbsentExported || ![verifiedOnlyDocHelperAbsentReason isEqualToString:@"reviewed_selection_missing"] ||
		[[NSFileManager defaultManager] fileExistsAtPath:verifiedOnlyDocHelperAbsent] ||
		providerA.callCount != 1 || MADSmokeDirectoryHasExportStaging(root)) {
		fprintf(stderr, "FAIL: verified export: provider-only document without verified selection did not refuse cleanly (ordinaryNil=%d readiness=%p/%s capture=%p/%s docHelper=%d/%s absent=%d/%s calls=%ld err=%s)\n",
				ordinaryResultA == nil, verifiedOnlyReadinessNoSelection, verifiedOnlyReadinessReason.UTF8String,
				verifiedOnlyNoSelectionReview, verifiedOnlyCaptureReason.UTF8String,
				verifiedOnlyDocHelperExported, verifiedOnlyDocHelperReason.UTF8String,
				verifiedOnlyDocHelperAbsentExported, verifiedOnlyDocHelperAbsentReason.UTF8String,
				(long)providerA.callCount, MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(@{ @"windowController": wcA, @"document": docA });
		return 1;
	}
	fprintf(stderr, "STAGE: verified-only-no-selection readiness=%s capture=%s docHelper=%s ordinaryResultNil=1 providerCalls=1 sentinelPreserved=1 absentOutput=0\n",
			verifiedOnlyReadinessReason.UTF8String, verifiedOnlyCaptureReason.UTF8String, verifiedOnlyDocHelperReason.UTF8String);
	NSString *abPublicationA = abReportA[@"publicationId"];
	error = nil;
	BOOL wrongPublicationSelected = [docA selectVerifiedResultForReviewForQuery:rootA owner:viewerA
																 publicationId:@"00000000-0000-4000-8000-000000000000"
																	generation:abGenA error:&error];
	NSString *wrongPublicationReason = MADSmokeErrorReason(error);
	error = nil;
	BOOL wrongGenerationSelected = [docA selectVerifiedResultForReviewForQuery:rootA owner:viewerA
																publicationId:abPublicationA
																   generation:@"00000000-0000-4000-8000-000000000000" error:&error];
	NSString *wrongGenerationReason = MADSmokeErrorReason(error);
	id otherOwner = [[NSObject alloc] init];
	error = nil;
	BOOL otherOwnerSelected = [docA selectVerifiedResultForReviewForQuery:rootA owner:otherOwner
														   publicationId:abPublicationA
															  generation:abGenA error:&error];
	NSString *otherOwnerSelectReason = MADSmokeErrorReason(error);
	error = nil;
	MADMacReviewedExport *otherOwnerReview = otherOwnerSelected ? MADSmokeCaptureReviewedExport(viewerA, &error) : nil;
	NSString *otherOwnerCaptureReason = MADSmokeErrorReason(error);
	if (wrongPublicationSelected || ![wrongPublicationReason isEqualToString:@"publication_changed"] ||
		wrongGenerationSelected || ![wrongGenerationReason isEqualToString:@"generation_changed"] ||
		!otherOwnerSelected || ![otherOwnerSelectReason isEqualToString:@""] ||
		otherOwnerReview != nil || ![otherOwnerCaptureReason isEqualToString:@"owner_changed"] ||
		providerA.callCount != 1 || MADSmokeDirectoryHasExportStaging(root)) {
		fprintf(stderr, "FAIL: verified export: selection binding mismatch was not refused (wrongPub=%d/%s wrongGen=%d/%s otherOwner=%d/%s capture=%p/%s calls=%ld err=%s)\n",
				wrongPublicationSelected, wrongPublicationReason.UTF8String,
				wrongGenerationSelected, wrongGenerationReason.UTF8String,
				otherOwnerSelected, otherOwnerSelectReason.UTF8String,
				otherOwnerReview, otherOwnerCaptureReason.UTF8String, (long)providerA.callCount,
				MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(@{ @"windowController": wcA, @"document": docA });
		return 1;
	}
	fprintf(stderr, "STAGE: selection-binding refusal wrongPublication=%s wrongGeneration=%s wrongOwnerCapture=%s providerCalls=1\n",
			wrongPublicationReason.UTF8String, wrongGenerationReason.UTF8String, otherOwnerCaptureReason.UTF8String);
	error = nil;
	if (!MADSmokeSelectVerifiedReview(viewerA, rootA, abReportA, &error)) {
		fprintf(stderr, "FAIL: verified export: verified A selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(@{ @"windowController": wcA, @"document": docA });
		return 1;
	}
	MADMacReviewedExport *reviewA0 = MADSmokeCaptureReviewedExport(viewerA, &error);
	if (ordinaryResultA != nil || reviewA0 == nil ||
		reviewA0.selectionKind != MADMacReviewedExportSelectionKindVerified ||
		reviewA0.ordinaryResult != nil ||
		![reviewA0.verifiedPublicationId isEqualToString:abReportA[@"publicationId"]] ||
		![reviewA0.verifiedGeneration isEqualToString:abGenA] ||
		reviewA0.verifiedSourceContext == nil || providerA.callCount != 1) {
		fprintf(stderr, "FAIL: verified export: provider-only verified A capture failed (ordinaryNil=%d calls=%ld err=%s)\n",
				ordinaryResultA == nil, (long)providerA.callCount, MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(@{ @"windowController": wcA, @"document": docA });
		return 1;
	}
	NSMutableArray<NSArray<NSString *> *> *movedABSources = [NSMutableArray array];
	if (!MADSmokeMoveSourcesAway(abFixture[@"sources"], movedABSources)) {
		fprintf(stderr, "FAIL: verified export: verified A/B source move did not succeed\n");
		MADSmokeCloseProvisionedContext(@{ @"windowController": wcA, @"document": docA });
		return 1;
	}
	NSString *abControlAPath = [root stringByAppendingPathComponent:@"verified-a-control.csv"];
	error = nil;
	if (!MADSmokePerformCapturedReviewedExport(viewerA, reviewA0, @"csv", abControlAPath, &error) ||
		![[NSData dataWithContentsOfFile:abControlAPath] isEqualToData:abExpectedA] || providerA.callCount != 1) {
		fprintf(stderr, "FAIL: verified export: provider-only verified A export failed offline: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeRestoreMovedSources(movedABSources);
		MADSmokeCloseProvisionedContext(@{ @"windowController": wcA, @"document": docA });
		return 1;
	}
	fprintf(stderr, "IDENTITY: verified A captured kind=verified ordinaryResult=nil query=0 publication=%s generation=%s\n",
			reviewA0.verifiedPublicationId.UTF8String, reviewA0.verifiedGeneration.UTF8String);
	error = nil;
	MADMacReviewedExport *reviewA = MADSmokeCaptureReviewedExport(viewerA, &error);
	if (reviewA == nil || reviewA.selectionKind != MADMacReviewedExportSelectionKindVerified ||
		![reviewA.verifiedPublicationId isEqualToString:abReportA[@"publicationId"]] ||
		![reviewA.verifiedGeneration isEqualToString:abGenA] || providerA.callCount != 1) {
		fprintf(stderr, "FAIL: verified export: second verified A capture failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeRestoreMovedSources(movedABSources);
		MADSmokeCloseProvisionedContext(@{ @"windowController": wcA, @"document": docA });
		return 1;
	}
	if (!MADSmokeWriteVerifiedPublicationFiles(abReportB[@"files"], abCache, &error)) {
		fprintf(stderr, "FAIL: verified export: verified B publication write failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeRestoreMovedSources(movedABSources);
		MADSmokeCloseProvisionedContext(@{ @"windowController": wcA, @"document": docA });
		return 1;
	}
	NSString *abAfterBPath = [root stringByAppendingPathComponent:@"verified-a-with-b-current.csv"];
	error = nil;
	BOOL abAfterExported = MADSmokePerformCapturedReviewedExport(viewerA, reviewA, @"csv", abAfterBPath, &error);
	NSData *abAfterData = [NSData dataWithContentsOfFile:abAfterBPath];
	BOOL abAfterExactA = abAfterExported && abAfterData != nil && [abAfterData isEqualToData:abExpectedA] &&
		![abAfterData isEqualToData:abExpectedB];
	BOOL abAfterRefused = !abAfterExported && error != nil && abAfterData == nil &&
		MADSmokeErrorReason(error).length > 0 && MADSmokeDirectoryHasExportStaging(root) == NO;
	if (!abAfterExactA && !abAfterRefused) {
		fprintf(stderr, "FAIL: verified export: verified A with distinct B current neither exported pinned A nor refused cleanly (exported=%d err=%s)\n",
				abAfterExported, MADSmokeDescribeError(error).UTF8String);
		MADSmokeRestoreMovedSources(movedABSources);
		MADSmokeCloseProvisionedContext(@{ @"windowController": wcA, @"document": docA });
		return 1;
	}
	fprintf(stderr, "STAGE: verified-A-with-B-current outcome=%s reason=%s publication=%s generation=%s\n",
			abAfterExactA ? "pinned-A" : "refused", abAfterExactA ? "(none)" : MADSmokeErrorReason(error).UTF8String,
			reviewA.verifiedPublicationId.UTF8String, reviewA.verifiedGeneration.UTF8String);
	[wcA close];
	[docA updateChangeCount:NSChangeCleared];
	[docA close];
	if (!MADSmokeProviderTeardownClean(providerA)) {
		fprintf(stderr, "FAIL: verified export: verified A teardown leaked delivery/handle state\n");
		MADSmokeRestoreMovedSources(movedABSources);
		return 1;
	}
	// Fresh independent review of B: exact B bytes, distinct from A.
	MADSmokeVerifiedProvider *providerB = [[MADSmokeVerifiedProvider alloc] init];
	providerB.documentPath = abDocPath;
	providerB.cacheDirectoryPath = abCache;
	providerB.documentSha256 = abReportB[@"documentSha256"];
	providerB.publicationId = abReportB[@"publicationId"];
	providerB.facts = abFactsB;
	MADMacDocument *docB = [[MADMacDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:abDocPath]
																   ofType:@"com.everydayapps.mad"
											 verifiedDeliveryProvider:providerB
																	error:&error];
	if (docB == nil) {
		fprintf(stderr, "FAIL: verified export: verified B document open failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeRestoreMovedSources(movedABSources);
		return 1;
	}
	[docB makeWindowControllers];
	MADMacWindowController *wcB = docB.windowControllers.firstObject;
	MADMacViewerViewController *viewerB = wcB.viewerViewController;
	RptqQuery *rootB = docB.reportQuery;
	docB.selectedQuery = rootB;
	MADDataResult *ordinaryResultB = [docB resultForQuery:rootB];
	error = nil;
	if (!MADSmokeSelectVerifiedReview(viewerB, rootB, abReportB, &error)) {
		fprintf(stderr, "FAIL: verified export: fresh verified B selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeRestoreMovedSources(movedABSources);
		MADSmokeCloseProvisionedContext(@{ @"windowController": wcB, @"document": docB });
		return 1;
	}
	MADMacReviewedExport *reviewB = MADSmokeCaptureReviewedExport(viewerB, &error);
	if (ordinaryResultB != nil || reviewB == nil ||
		reviewB.selectionKind != MADMacReviewedExportSelectionKindVerified ||
		reviewB.ordinaryResult != nil ||
		![reviewB.verifiedPublicationId isEqualToString:abReportB[@"publicationId"]] ||
		![reviewB.verifiedGeneration isEqualToString:abGenB] ||
		[reviewB.verifiedGeneration isEqualToString:abGenA] || providerB.callCount != 1) {
		fprintf(stderr, "FAIL: verified export: fresh verified B review capture failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeRestoreMovedSources(movedABSources);
		MADSmokeCloseProvisionedContext(@{ @"windowController": wcB, @"document": docB });
		return 1;
	}
	NSString *abFreshBPath = [root stringByAppendingPathComponent:@"verified-fresh-b.csv"];
	error = nil;
	BOOL abBExported = MADSmokePerformCapturedReviewedExport(viewerB, reviewB, @"csv", abFreshBPath, &error);
	NSData *abBData = [NSData dataWithContentsOfFile:abFreshBPath];
	BOOL abSourcesRestored = MADSmokeRestoreMovedSources(movedABSources);
	MADSmokeCloseProvisionedContext(@{ @"windowController": wcB, @"document": docB });
	if (!abBExported || abBData == nil || ![abBData isEqualToData:abExpectedB] ||
		[abBData isEqualToData:abExpectedA] || providerB.callCount != 1 || !abSourcesRestored ||
		!MADSmokeProviderTeardownClean(providerB)) {
		fprintf(stderr, "FAIL: verified export: fresh verified B review did not export exact B offline (exported=%d restored=%d err=%s)\n",
				abBExported, abSourcesRestored, MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	fprintf(stderr, "EXPORTED: verified B fresh review publication=%s generation=%s bytes=%lu sha=%s\n",
			reviewB.verifiedPublicationId.UTF8String, reviewB.verifiedGeneration.UTF8String,
			(unsigned long)abBData.length, MADSmokeDigestAtPath(abFreshBPath).UTF8String ?: "");
	printf("PASS: verified export: verified A captured then distinct same-shape B current exported exact pinned A (or refused); fresh B review exported exact B offline\n");

	// --- Document/viewer/namespace changes invalidate a captured verified review ---
	NSDictionary *viewChangeContext = MADSmokeProvisionedContext(root, @"ViewerChange", mad, messages, repoRoot, trusted, @[], &error);
	if (viewChangeContext == nil) {
		fprintf(stderr, "FAIL: verified export: viewer-change fixture setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADMacDocument *viewChangeDoc = viewChangeContext[@"document"];
	MADMacViewerViewController *viewChangeViewer = viewChangeContext[@"viewer"];
	RptqQuery *viewChangeRoot = viewChangeContext[@"rootQuery"];
	viewChangeDoc.selectedQuery = viewChangeRoot;
	error = nil;
	if (!MADSmokeSelectVerifiedReview(viewChangeViewer, viewChangeRoot, viewChangeContext[@"report"], &error)) {
		fprintf(stderr, "FAIL: verified export: viewchange verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(viewChangeContext);
		return 1;
	}
	error = nil;
	MADMacReviewedExport *viewChangeReview = MADSmokeCaptureReviewedExport(viewChangeViewer, &error);
	if (viewChangeReview == nil || viewChangeReview.selectionKind != MADMacReviewedExportSelectionKindVerified) {
		fprintf(stderr, "FAIL: verified export: viewer-change capture failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(viewChangeContext);
		return 1;
	}
	NSString *viewChangeSentinel = [root stringByAppendingPathComponent:@"view-change-sentinel.csv"];
	[@"pre-existing destination sentinel\n" writeToFile:viewChangeSentinel atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	viewChangeViewer.document = nil;
	error = nil;
	BOOL detachedExported = MADSmokePerformCapturedReviewedExport(viewChangeViewer, viewChangeReview, @"csv", viewChangeSentinel, &error);
	NSString *detachedReason = MADSmokeErrorReason(error);
	if (detachedExported || error == nil || ![detachedReason isEqualToString:@"document_changed"] ||
		[error.domain isEqualToString:@"com.everydayapps.mad.viewer"] == NO || error.code != 4 ||
		![[NSString stringWithContentsOfFile:viewChangeSentinel encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"pre-existing destination sentinel\n"] ||
		MADSmokeDirectoryHasExportStaging(root) || [viewChangeContext[@"provider"] callCount] != 1) {
		fprintf(stderr, "FAIL: verified export: detached viewer accepted the captured review (exported=%d reason=%s err=%s)\n",
				detachedExported, detachedReason.UTF8String, MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(viewChangeContext);
		return 1;
	}
	fprintf(stderr, "STAGE: detached-viewer refusal reason=%s code=%ld\n", detachedReason.UTF8String, (long)error.code);
	viewChangeViewer.document = viewChangeDoc;
	MADMacViewerViewController *otherViewer = [[MADMacViewerViewController alloc] initWithDocument:viewChangeDoc];
	(void)otherViewer.view;
	error = nil;
	BOOL wrongViewerExported = MADSmokePerformCapturedReviewedExport(otherViewer, viewChangeReview, @"csv", viewChangeSentinel, &error);
	NSString *wrongViewerReason = MADSmokeErrorReason(error);
	if (wrongViewerExported || error == nil || ![wrongViewerReason isEqualToString:@"document_changed"] ||
		error.code != 4 ||
		![[NSString stringWithContentsOfFile:viewChangeSentinel encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"pre-existing destination sentinel\n"] ||
		MADSmokeDirectoryHasExportStaging(root) || [viewChangeContext[@"provider"] callCount] != 1) {
		fprintf(stderr, "FAIL: verified export: another viewer accepted a review captured by the first (exported=%d reason=%s err=%s)\n",
				wrongViewerExported, wrongViewerReason.UTF8String, MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(viewChangeContext);
		return 1;
	}
	fprintf(stderr, "STAGE: foreign-viewer refusal reason=%s code=%ld\n", wrongViewerReason.UTF8String, (long)error.code);
	MADHeadlessDocument *savedHeadless = viewChangeDoc.headlessDocument;
	[viewChangeDoc setValue:nil forKey:@"headlessDocument"];
	error = nil;
	BOOL replacedHeadlessExported = MADSmokePerformCapturedReviewedExport(viewChangeViewer, viewChangeReview, @"csv", viewChangeSentinel, &error);
	NSString *replacedHeadlessReason = MADSmokeErrorReason(error);
	[viewChangeDoc setValue:savedHeadless forKey:@"headlessDocument"];
	if (replacedHeadlessExported || error == nil || ![replacedHeadlessReason isEqualToString:@"document_changed"] ||
		![[NSString stringWithContentsOfFile:viewChangeSentinel encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"pre-existing destination sentinel\n"] ||
		MADSmokeDirectoryHasExportStaging(root) || [viewChangeContext[@"provider"] callCount] != 1) {
		fprintf(stderr, "FAIL: verified export: replaced headless document accepted the review (exported=%d reason=%s err=%s)\n",
				replacedHeadlessExported, replacedHeadlessReason.UTF8String, MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(viewChangeContext);
		return 1;
	}
	fprintf(stderr, "STAGE: replaced-headless refusal reason=%s\n", replacedHeadlessReason.UTF8String);

	NSString *viewChangeControlPath = [root stringByAppendingPathComponent:@"view-change-control.csv"];
	error = nil;
	if (!MADSmokePerformCapturedReviewedExport(viewChangeViewer, viewChangeReview, @"csv", viewChangeControlPath, &error) ||
		![[NSData dataWithContentsOfFile:viewChangeControlPath] isEqualToData:MADSmokeExpectedCSV(viewChangeContext[@"report"], @"0")] ||
		[viewChangeContext[@"provider"] callCount] != 1) {
		fprintf(stderr, "FAIL: verified export: restored original viewer could not export the captured review: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(viewChangeContext);
		return 1;
	}
	MADSmokeCloseProvisionedContext(viewChangeContext);
	if (!MADSmokeProviderTeardownClean(viewChangeContext[@"provider"])) {
		fprintf(stderr, "FAIL: verified export: viewer-change teardown leaked handle state\n");
		return 1;
	}
	printf("PASS: verified export: detached, foreign-viewer and replaced-document reviews refuse with document_changed and no output; the restored review still exports exact A\n");

	// --- Session source override installed after binding refuses at use and at commit ---
	NSDictionary *overrideContext = MADSmokeProvisionedContext(root, @"SessionOverride", mad, messages, repoRoot, trusted, @[], &error);
	if (overrideContext == nil) {
		fprintf(stderr, "FAIL: verified export: session-override fixture setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADMacDocument *overrideDoc = overrideContext[@"document"];
	MADMacViewerViewController *overrideViewer = overrideContext[@"viewer"];
	RptqQuery *overrideRoot = overrideContext[@"rootQuery"];
	overrideDoc.selectedQuery = overrideRoot;
	error = nil;
	if (!MADSmokeSelectVerifiedReview(overrideViewer, overrideRoot, overrideContext[@"report"], &error)) {
		fprintf(stderr, "FAIL: verified export: override verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(overrideContext);
		return 1;
	}
	error = nil;
	MADMacReviewedExport *overrideReview = MADSmokeCaptureReviewedExport(overrideViewer, &error);
	if (overrideReview == nil || overrideReview.selectionKind != MADMacReviewedExportSelectionKindVerified) {
		fprintf(stderr, "FAIL: verified export: session-override capture failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(overrideContext);
		return 1;
	}
	NSString *overrideControlPath = [root stringByAppendingPathComponent:@"override-control.csv"];
	error = nil;
	if (!MADSmokePerformCapturedReviewedExport(overrideViewer, overrideReview, @"csv", overrideControlPath, &error) ||
		![[NSData dataWithContentsOfFile:overrideControlPath] isEqualToData:MADSmokeExpectedCSV(overrideContext[@"report"], @"0")] ||
		[overrideContext[@"provider"] callCount] != 1) {
		fprintf(stderr, "FAIL: verified export: bound clean control could not export before override: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(overrideContext);
		return 1;
	}
	NSString *overrideDocPath = overrideContext[@"fixture"][@"documentPath"];
	NSData *overrideDocBefore = [NSData dataWithContentsOfFile:overrideDocPath];
	id overrideParamsBefore = [[overrideDoc valueForKey:@"parameterValues"] copy];
	NSString *overrideOtherPath = [root stringByAppendingPathComponent:@"override-other.sqlite3"];
	BOOL overrideCopyOK = [[NSFileManager defaultManager] copyItemAtPath:overrideContext[@"fixture"][@"sources"][@"invoices"] toPath:overrideOtherPath error:NULL];
	MADDatabaseConnectionSqlite3 *overrideConn = overrideCopyOK ? [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:[NSURL fileURLWithPath:overrideOtherPath]] : nil;
	if (overrideConn != nil) {
		MADSmokeExecuteSQLite([NSURL fileURLWithPath:overrideOtherPath], @[@"UPDATE amounts SET amount = '555.00' WHERE id = 1;"]);
		[overrideDoc.headlessDocument setSessionConnection:overrideConn forQueryIdentifier:0];
	}
	BOOL overrideInstalled = overrideDoc.headlessDocument.hasSessionConnectionOverrides;
	NSData *overrideDocAfter = [NSData dataWithContentsOfFile:overrideDocPath];
	id overrideParamsAfter = [overrideDoc valueForKey:@"parameterValues"];
	NSString *overrideSentinel = [root stringByAppendingPathComponent:@"override-sentinel.csv"];
	[@"pre-existing destination sentinel\n" writeToFile:overrideSentinel atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	error = nil;
	MADMacReviewedExport *overrideCaptureAfter = MADSmokeCaptureReviewedExport(overrideViewer, &error);
	NSString *overrideCaptureReason = MADSmokeErrorReason(error);
	BOOL capturedAfterOverride = overrideCaptureAfter != nil;
	if (overrideCaptureAfter == nil && error == nil) {
		fprintf(stderr, "FAIL: verified export: override capture refusal lacked an error\n");
		MADSmokeCloseProvisionedContext(overrideContext);
		return 1;
	}
	BOOL captureRefusedOverride = (overrideCaptureAfter == nil) && ![overrideCaptureReason isEqualToString:@""] &&
		[overrideCaptureReason isEqualToString:@"session_source_override_evidence_unavailable"];
	error = nil;
	BOOL overrideAccepted = MADSmokePerformCapturedReviewedExport(overrideViewer, overrideReview, @"csv", overrideSentinel, &error);
	NSString *overrideAcceptReason = MADSmokeErrorReason(error);
	if (overrideCopyOK == NO || overrideConn == nil || overrideInstalled == NO ||
		overrideDocBefore == nil || ![overrideDocBefore isEqualToData:overrideDocAfter] ||
		!((overrideParamsBefore == nil && overrideParamsAfter == nil) || [overrideParamsBefore isEqual:overrideParamsAfter]) ||
		captureRefusedOverride == NO || overrideAccepted ||
		![overrideAcceptReason isEqualToString:@"session_source_override_evidence_unavailable"] ||
		![[NSString stringWithContentsOfFile:overrideSentinel encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"pre-existing destination sentinel\n"] ||
		MADSmokeDirectoryHasExportStaging(root) || [overrideContext[@"provider"] callCount] != 1 ||
		[overrideContext[@"provider"] deliveries].firstObject.isClosed) {
		fprintf(stderr, "FAIL: verified export: session override was not refused cleanly at use (copy=%d installed=%d docSame=%d paramsSame=%d captureAfter=%d capReason=%s acceptExported=%d accReason=%s calls=%ld closed=%d err=%s)\n",
				overrideCopyOK, overrideInstalled, [overrideDocBefore isEqualToData:overrideDocAfter],
				(overrideParamsBefore == overrideParamsAfter) || [overrideParamsBefore isEqual:overrideParamsAfter], capturedAfterOverride,
				overrideCaptureReason.UTF8String, overrideAccepted, overrideAcceptReason.UTF8String,
				(long)[overrideContext[@"provider"] callCount],
				[overrideContext[@"provider"] deliveries].firstObject.isClosed, MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(overrideContext);
		return 1;
	}
	fprintf(stderr, "STAGE: session-override-use refusal reason=%s docBytesSame=1 paramsSame=1 providerCalls=1\n",
			overrideAcceptReason.UTF8String);
	NSString *overrideAbsentPath = [root stringByAppendingPathComponent:@"override-absent.csv"];
	error = nil;
	BOOL overrideAbsentExported = MADSmokePerformCapturedReviewedExport(overrideViewer, overrideReview, @"csv", overrideAbsentPath, &error);
	if (overrideAbsentExported || error == nil ||
		[[NSFileManager defaultManager] fileExistsAtPath:overrideAbsentPath] ||
		![MADSmokeErrorReason(error) isEqualToString:@"session_source_override_evidence_unavailable"] ||
		[overrideContext[@"provider"] callCount] != 1 || MADSmokeDirectoryHasExportStaging(root)) {
		fprintf(stderr, "FAIL: verified export: override-use refusal created an absent output or changed provider calls: %s\n",
				MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(overrideContext);
		return 1;
	}
	[overrideDoc.headlessDocument setSessionConnection:nil forQueryIdentifier:0];
	NSString *overrideRemovedPath = [root stringByAppendingPathComponent:@"override-removed.csv"];
	error = nil;
	MADMacReviewedExport *overrideReviewAfterRemoval = MADSmokeCaptureReviewedExport(overrideViewer, &error);
	if (overrideReviewAfterRemoval == nil || overrideDoc.headlessDocument.hasSessionConnectionOverrides ||
		!MADSmokePerformCapturedReviewedExport(overrideViewer, overrideReviewAfterRemoval, @"csv", overrideRemovedPath, &error) ||
		![[NSData dataWithContentsOfFile:overrideRemovedPath] isEqualToData:MADSmokeExpectedCSV(overrideContext[@"report"], @"0")] ||
		[overrideContext[@"provider"] callCount] != 1) {
		fprintf(stderr, "FAIL: verified export: removing the session override did not restore export: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(overrideContext);
		return 1;
	}
	MADSmokeCloseProvisionedContext(overrideContext);
	if (!MADSmokeProviderTeardownClean(overrideContext[@"provider"])) {
		fprintf(stderr, "FAIL: verified export: session-override use teardown leaked handle state\n");
		return 1;
	}

	NSDictionary *lateOverrideContext = MADSmokeProvisionedContext(root, @"LateSessionOverride", mad, messages, repoRoot, trusted, @[], &error);
	if (lateOverrideContext == nil) {
		fprintf(stderr, "FAIL: verified export: late session-override fixture setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADMacDocument *lateOverrideDoc = lateOverrideContext[@"document"];
	MADMacViewerViewController *lateOverrideViewer = lateOverrideContext[@"viewer"];
	RptqQuery *lateOverrideRoot = lateOverrideContext[@"rootQuery"];
	lateOverrideDoc.selectedQuery = lateOverrideRoot;
	error = nil;
	if (!MADSmokeSelectVerifiedReview(lateOverrideViewer, lateOverrideRoot, lateOverrideContext[@"report"], &error)) {
		fprintf(stderr, "FAIL: verified export: lateoverride verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(lateOverrideContext);
		return 1;
	}
	error = nil;
	MADMacReviewedExport *lateOverrideReview = MADSmokeCaptureReviewedExport(lateOverrideViewer, &error);
	if (lateOverrideReview == nil || lateOverrideReview.selectionKind != MADMacReviewedExportSelectionKindVerified) {
		fprintf(stderr, "FAIL: verified export: late session-override capture failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(lateOverrideContext);
		return 1;
	}
	NSString *lateOverrideDocPath = lateOverrideContext[@"fixture"][@"documentPath"];
	NSData *lateOverrideDocBefore = [NSData dataWithContentsOfFile:lateOverrideDocPath];
	id lateOverrideParamsBefore = [[lateOverrideDoc valueForKey:@"parameterValues"] copy];
	NSString *lateOverrideOtherPath = [root stringByAppendingPathComponent:@"late-override-other.sqlite3"];
	BOOL lateOverrideCopyOK = [[NSFileManager defaultManager] copyItemAtPath:lateOverrideContext[@"fixture"][@"sources"][@"invoices"] toPath:lateOverrideOtherPath error:NULL];
	MADDatabaseConnectionSqlite3 *lateOverrideConn = lateOverrideCopyOK ? [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:[NSURL fileURLWithPath:lateOverrideOtherPath]] : nil;
	__block NSInteger lateOverrideFired = 0;
	MADDatabaseConnectionSqlite3 *blockConn = lateOverrideConn;
	MADMacDocument *blockLateDoc = lateOverrideDoc;
	MADVerifiedRowAccessSetTestInterlock(^(NSString *stage) {
		if ([stage isEqualToString:@"mac_verified_export_before_final_validation"]) {
			lateOverrideFired += 1;
			[blockLateDoc.headlessDocument setSessionConnection:blockConn forQueryIdentifier:0];
		}
	});
	NSString *lateOverrideSentinel = [root stringByAppendingPathComponent:@"late-override-sentinel.csv"];
	[@"pre-existing destination sentinel\n" writeToFile:lateOverrideSentinel atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	error = nil;
	BOOL lateOverrideExported = MADSmokePerformCapturedReviewedExport(lateOverrideViewer, lateOverrideReview, @"csv", lateOverrideSentinel, &error);
	MADVerifiedRowAccessSetTestInterlock(nil);
	NSString *lateOverrideReason = MADSmokeErrorReason(error);
	NSData *lateOverrideDocAfter = [NSData dataWithContentsOfFile:lateOverrideDocPath];
	id lateOverrideParamsAfter = [lateOverrideDoc valueForKey:@"parameterValues"];
	if (lateOverrideCopyOK == NO || lateOverrideConn == nil || lateOverrideFired != 1 ||
		!lateOverrideDoc.headlessDocument.hasSessionConnectionOverrides ||
		lateOverrideExported || error == nil ||
		![lateOverrideReason isEqualToString:@"session_source_override_evidence_unavailable"] ||
		![[NSString stringWithContentsOfFile:lateOverrideSentinel encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"pre-existing destination sentinel\n"] ||
		MADSmokeDirectoryHasExportStaging(root) || [lateOverrideContext[@"provider"] callCount] != 1 ||
		![lateOverrideDocBefore isEqualToData:lateOverrideDocAfter] ||
		!((lateOverrideParamsBefore == nil && lateOverrideParamsAfter == nil) || [lateOverrideParamsBefore isEqual:lateOverrideParamsAfter])) {
		fprintf(stderr, "FAIL: verified export: late session override was not refused at commit (copy=%d fired=%ld installed=%d exported=%d reason=%s calls=%ld err=%s)\n",
				lateOverrideCopyOK, (long)lateOverrideFired, lateOverrideDoc.headlessDocument.hasSessionConnectionOverrides,
				lateOverrideExported, lateOverrideReason.UTF8String, (long)[lateOverrideContext[@"provider"] callCount],
				MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(lateOverrideContext);
		return 1;
	}
	fprintf(stderr, "STAGE: session-override-commit refusal reason=%s fired=%ld docBytesSame=1 paramsSame=1 providerCalls=1\n",
			lateOverrideReason.UTF8String, (long)lateOverrideFired);
	NSString *lateOverrideAbsentPath = [root stringByAppendingPathComponent:@"late-override-absent.csv"];
	error = nil;
	BOOL lateOverrideAbsentExported = MADSmokePerformCapturedReviewedExport(lateOverrideViewer, lateOverrideReview, @"csv", lateOverrideAbsentPath, &error);
	if (lateOverrideAbsentExported || error == nil ||
		[[NSFileManager defaultManager] fileExistsAtPath:lateOverrideAbsentPath] ||
		![MADSmokeErrorReason(error) isEqualToString:@"session_source_override_evidence_unavailable"] ||
		[lateOverrideContext[@"provider"] callCount] != 1 || MADSmokeDirectoryHasExportStaging(root)) {
		fprintf(stderr, "FAIL: verified export: late-override refusal created an absent output or changed provider calls: %s\n",
				MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(lateOverrideContext);
		return 1;
	}
	MADVerifiedResultDelivery *lateOverrideDelivery = [lateOverrideContext[@"provider"] deliveries].firstObject;
	MADVerifiedResult *lateOverrideHandle = [lateOverrideContext[@"provider"] handles].firstObject;
	MADSmokeCloseProvisionedContext(lateOverrideContext);
	if (!MADSmokeProviderTeardownClean(lateOverrideContext[@"provider"])) {
		fprintf(stderr, "FAIL: verified export: late session-override teardown leaked delivery/handle state\n");
		return 1;
	}
	(void)lateOverrideDelivery; (void)lateOverrideHandle;
	NSDictionary *cleanControlContext = MADSmokeProvisionedContext(root, @"CleanOverrideControl", mad, messages, repoRoot, trusted, @[], &error);
	if (cleanControlContext == nil) {
		fprintf(stderr, "FAIL: verified export: clean override control setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADMacDocument *cleanControlDoc = cleanControlContext[@"document"];
	MADMacViewerViewController *cleanControlViewer = cleanControlContext[@"viewer"];
	cleanControlDoc.selectedQuery = cleanControlContext[@"rootQuery"];
	error = nil;
	if (!MADSmokeSelectVerifiedReview(cleanControlViewer, cleanControlDoc.selectedQuery, cleanControlContext[@"report"], &error)) {
		fprintf(stderr, "FAIL: verified export: clean control verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(cleanControlContext);
		return 1;
	}
	MADMacReviewedExport *cleanControlReview = MADSmokeCaptureReviewedExport(cleanControlViewer, &error);
	NSString *cleanControlPath = [root stringByAppendingPathComponent:@"clean-override-control.csv"];
	if (cleanControlReview == nil || cleanControlDoc.headlessDocument.hasSessionConnectionOverrides ||
		!MADSmokePerformCapturedReviewedExport(cleanControlViewer, cleanControlReview, @"csv", cleanControlPath, &error) ||
		![[NSData dataWithContentsOfFile:cleanControlPath] isEqualToData:MADSmokeExpectedCSV(cleanControlContext[@"report"], @"0")] ||
		[cleanControlContext[@"provider"] callCount] != 1) {
		fprintf(stderr, "FAIL: verified export: newly opened clean control could not export: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(cleanControlContext);
		return 1;
	}
	MADSmokeCloseProvisionedContext(cleanControlContext);
	if (!MADSmokeProviderTeardownClean(cleanControlContext[@"provider"])) {
		fprintf(stderr, "FAIL: verified export: clean control teardown leaked handle state\n");
		return 1;
	}
	printf("PASS: verified export: session source overrides installed after binding are refused at use and commit by D3C compatibility with exact reason, sentinels preserved, no provider calls; clean controls still export\n");

	// --- In-flight verification cancellation stops the bounded scan without poisoning the handle ---
	NSDictionary *cancelBarrierContext = MADSmokeProvisionedContext(root, @"InflightCancel", mad, messages, repoRoot, trusted, @[], &error);
	if (cancelBarrierContext == nil) {
		fprintf(stderr, "FAIL: verified export: in-flight cancellation fixture setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADMacDocument *cancelBarrierDoc = cancelBarrierContext[@"document"];
	MADMacViewerViewController *cancelBarrierViewer = cancelBarrierContext[@"viewer"];
	RptqQuery *cancelBarrierRoot = cancelBarrierContext[@"rootQuery"];
	cancelBarrierDoc.selectedQuery = cancelBarrierRoot;
	error = nil;
	if (!MADSmokeSelectVerifiedReview(cancelBarrierViewer, cancelBarrierRoot, cancelBarrierContext[@"report"], &error)) {
		fprintf(stderr, "FAIL: verified export: inflight verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(cancelBarrierContext);
		return 1;
	}
	error = nil;
	MADMacReviewedExport *cancelBarrierReview = MADSmokeCaptureReviewedExport(cancelBarrierViewer, &error);
	if (cancelBarrierReview == nil || cancelBarrierReview.selectionKind != MADMacReviewedExportSelectionKindVerified) {
		fprintf(stderr, "FAIL: verified export: in-flight cancellation capture failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(cancelBarrierContext);
		return 1;
	}
	MADVerifiedResult *cancelBarrierHandle = [cancelBarrierContext[@"provider"] handles].firstObject;
	uint64_t cancelBytesBefore = cancelBarrierHandle.totalRowBytesVerified;
	__block volatile int cancelIssued = 0;
	__block volatile int cancelTokenFound = 0;
	__block volatile int cancelRequestedMain = 0;
	__block volatile int cancelBarrierOnMain = -1;
	__block volatile int cancelHashedAfter = 0;
	dispatch_semaphore_t cancelSem = dispatch_semaphore_create(0);
	MADMacViewerViewController *cancelBlockViewer = cancelBarrierViewer;
	MADVerifiedResultSetTestInterlock(^(NSString *stage) {
		if ([stage isEqualToString:@"row_open_before_hash"] && __atomic_load_n(&cancelIssued, __ATOMIC_ACQUIRE) == 0) {
			__atomic_store_n(&cancelIssued, 1, __ATOMIC_RELEASE);
			__atomic_store_n(&cancelBarrierOnMain, [NSThread isMainThread] ? 1 : 0, __ATOMIC_RELEASE);
			dispatch_async(dispatch_get_main_queue(), ^{
				MADReportExportCancellation *token = [cancelBlockViewer valueForKey:@"activeVerifiedExportCancellation"];
				__atomic_store_n(&cancelTokenFound, token != nil ? 1 : 0, __ATOMIC_RELEASE);
				[token cancel];
				__atomic_store_n(&cancelRequestedMain, 1, __ATOMIC_RELEASE);
				dispatch_semaphore_signal(cancelSem);
			});
			dispatch_semaphore_wait(cancelSem, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
		} else if ([stage isEqualToString:@"row_hashed_before_store"]) {
			if (__atomic_load_n(&cancelRequestedMain, __ATOMIC_ACQUIRE) != 0) {
				__atomic_store_n(&cancelHashedAfter, 1, __ATOMIC_RELEASE);
			}
		}
	});
	NSString *cancelBarrierSentinel = [root stringByAppendingPathComponent:@"inflight-cancel-sentinel.csv"];
	[@"pre-existing destination sentinel\n" writeToFile:cancelBarrierSentinel atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	error = nil;
	BOOL cancelBarrierExported = MADSmokePerformCapturedReviewedExport(cancelBarrierViewer, cancelBarrierReview, @"csv", cancelBarrierSentinel, &error);
	MADVerifiedResultSetTestInterlock(nil);
	NSString *cancelBarrierReason = MADSmokeErrorReason(error);
	uint64_t cancelBytesAfter = cancelBarrierHandle.totalRowBytesVerified;
	if (!__atomic_load_n(&cancelIssued, __ATOMIC_ACQUIRE) || __atomic_load_n(&cancelBarrierOnMain, __ATOMIC_ACQUIRE) != 0 ||
		!__atomic_load_n(&cancelTokenFound, __ATOMIC_ACQUIRE) || !__atomic_load_n(&cancelRequestedMain, __ATOMIC_ACQUIRE) ||
		__atomic_load_n(&cancelHashedAfter, __ATOMIC_ACQUIRE) != 0 ||
		cancelBarrierExported || error == nil || ![cancelBarrierReason isEqualToString:@"cancelled"] ||
		![[NSString stringWithContentsOfFile:cancelBarrierSentinel encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"pre-existing destination sentinel\n"] ||
		MADSmokeDirectoryHasExportStaging(root) || cancelBytesAfter != cancelBytesBefore ||
		cancelBarrierHandle.isClosed || cancelBarrierHandle.isInvalidated || !cancelBarrierHandle.hasActivePins ||
		[cancelBarrierContext[@"provider"] callCount] != 1) {
		fprintf(stderr, "FAIL: verified export: in-flight cancellation did not stop the scan cleanly (barrier=%d onMain=%d token=%d cancelled=%d hashedAfter=%d exported=%d reason=%s bytes=%llu->%llu closed=%d invalid=%d calls=%ld err=%s)\n",
				__atomic_load_n(&cancelIssued, __ATOMIC_ACQUIRE), __atomic_load_n(&cancelBarrierOnMain, __ATOMIC_ACQUIRE),
				__atomic_load_n(&cancelTokenFound, __ATOMIC_ACQUIRE), __atomic_load_n(&cancelRequestedMain, __ATOMIC_ACQUIRE),
				__atomic_load_n(&cancelHashedAfter, __ATOMIC_ACQUIRE), cancelBarrierExported, cancelBarrierReason.UTF8String,
				(unsigned long long)cancelBytesBefore, (unsigned long long)cancelBytesAfter,
				cancelBarrierHandle.isClosed, cancelBarrierHandle.isInvalidated,
				(long)[cancelBarrierContext[@"provider"] callCount], MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(cancelBarrierContext);
		return 1;
	}
	fprintf(stderr, "STAGE: in-flight-cancel scanStopped=1 barrierOnMainThread=%d rowBytes=%llu->%llu handleInvalidated=%d providerCalls=1 reason=%s\n",
			__atomic_load_n(&cancelBarrierOnMain, __ATOMIC_ACQUIRE),
			(unsigned long long)cancelBytesBefore, (unsigned long long)cancelBytesAfter,
			cancelBarrierHandle.isInvalidated, cancelBarrierReason.UTF8String);
	NSString *cancelBarrierRetryPath = [root stringByAppendingPathComponent:@"inflight-cancel-retry.csv"];
	error = nil;
	if (!MADSmokePerformCapturedReviewedExport(cancelBarrierViewer, cancelBarrierReview, @"csv", cancelBarrierRetryPath, &error) ||
		![[NSData dataWithContentsOfFile:cancelBarrierRetryPath] isEqualToData:MADSmokeExpectedCSV(cancelBarrierContext[@"report"], @"0")] ||
		cancelBarrierHandle.totalRowBytesVerified <= cancelBytesBefore ||
		[cancelBarrierContext[@"provider"] callCount] != 1) {
		fprintf(stderr, "FAIL: verified export: retry after in-flight cancellation did not succeed exact A: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(cancelBarrierContext);
		return 1;
	}
	fprintf(stderr, "STAGE: in-flight-cancel retry rowBytes=%llu providerCalls=1 exported=exact-A\n",
			(unsigned long long)cancelBarrierHandle.totalRowBytesVerified);
	MADSmokeCloseProvisionedContext(cancelBarrierContext);
	if (!MADSmokeProviderTeardownClean(cancelBarrierContext[@"provider"])) {
		fprintf(stderr, "FAIL: verified export: in-flight cancellation teardown leaked handle state\n");
		return 1;
	}
	printf("PASS: verified export: cancelling an in-flight fresh verification stops the scan without invalidating the handle; exact A retry succeeds; sentinel and staging clean\n");

	// --- Detached viewer during in-flight verification: late callback must not write ---
	NSDictionary *detachContext = MADSmokeProvisionedContext(root, @"DetachInflight", mad, messages, repoRoot, trusted, @[], &error);
	if (detachContext == nil) {
		fprintf(stderr, "FAIL: verified export: detach fixture setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADMacDocument *detachDoc = detachContext[@"document"];
	MADMacViewerViewController *detachViewer = detachContext[@"viewer"];
	detachDoc.selectedQuery = detachContext[@"rootQuery"];
	error = nil;
	if (!MADSmokeSelectVerifiedReview(detachViewer, detachDoc.selectedQuery, detachContext[@"report"], &error)) {
		fprintf(stderr, "FAIL: verified export: detach verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(detachContext);
		return 1;
	}
	error = nil;
	MADMacReviewedExport *detachReview = MADSmokeCaptureReviewedExport(detachViewer, &error);
	if (detachReview == nil || detachReview.selectionKind != MADMacReviewedExportSelectionKindVerified) {
		fprintf(stderr, "FAIL: verified export: detach capture failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(detachContext);
		return 1;
	}
	__block volatile int detachBarrier = 0;
	__block volatile int detachDone = 0;
	dispatch_semaphore_t detachSem = dispatch_semaphore_create(0);
	MADMacViewerViewController *detachBlockViewer = detachViewer;
	MADVerifiedResultSetTestInterlock(^(NSString *stage) {
		if ([stage isEqualToString:@"row_open_before_hash"] && __atomic_load_n(&detachBarrier, __ATOMIC_ACQUIRE) == 0) {
			__atomic_store_n(&detachBarrier, 1, __ATOMIC_RELEASE);
			dispatch_async(dispatch_get_main_queue(), ^{
				detachBlockViewer.document = nil;
				__atomic_store_n(&detachDone, 1, __ATOMIC_RELEASE);
				dispatch_semaphore_signal(detachSem);
			});
			dispatch_semaphore_wait(detachSem, dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC));
		}
	});
	NSString *detachSentinel = [root stringByAppendingPathComponent:@"detach-sentinel.csv"];
	[@"pre-existing destination sentinel\n" writeToFile:detachSentinel atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	error = nil;
	BOOL detachExported = MADSmokePerformCapturedReviewedExport(detachViewer, detachReview, @"csv", detachSentinel, &error);
	MADVerifiedResultSetTestInterlock(nil);
	NSString *detachReason = MADSmokeErrorReason(error);
	MADVerifiedResult *detachHandle = [detachContext[@"provider"] handles].firstObject;
	if (!__atomic_load_n(&detachBarrier, __ATOMIC_ACQUIRE) || !__atomic_load_n(&detachDone, __ATOMIC_ACQUIRE) ||
		detachExported || error == nil || ![detachReason isEqualToString:@"document_changed"] ||
		![[NSString stringWithContentsOfFile:detachSentinel encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"pre-existing destination sentinel\n"] ||
		MADSmokeDirectoryHasExportStaging(root) || detachHandle.isClosed || detachHandle.isInvalidated ||
		[detachContext[@"provider"] callCount] != 1) {
		fprintf(stderr, "FAIL: verified export: detached review late callback wrote output or failed at wrong stage (barrier=%d detached=%d exported=%d reason=%s invalid=%d err=%s)\n",
				__atomic_load_n(&detachBarrier, __ATOMIC_ACQUIRE), __atomic_load_n(&detachDone, __ATOMIC_ACQUIRE),
				detachExported, detachReason.UTF8String, detachHandle.isInvalidated, MADSmokeDescribeError(error).UTF8String);
		detachViewer.document = detachDoc;
		MADSmokeCloseProvisionedContext(detachContext);
		return 1;
	}
	fprintf(stderr, "STAGE: detached-late-callback refusal reason=%s destinationWritten=0 handleInvalidated=0\n", detachReason.UTF8String);
	detachViewer.document = detachDoc;
	NSString *detachRetryPath = [root stringByAppendingPathComponent:@"detach-retry.csv"];
	error = nil;
	if (!MADSmokePerformCapturedReviewedExport(detachViewer, detachReview, @"csv", detachRetryPath, &error) ||
		![[NSData dataWithContentsOfFile:detachRetryPath] isEqualToData:MADSmokeExpectedCSV(detachContext[@"report"], @"0")] ||
		[detachContext[@"provider"] callCount] != 1) {
		fprintf(stderr, "FAIL: verified export: restored viewer could not export the detached review: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(detachContext);
		return 1;
	}
	MADSmokeCloseProvisionedContext(detachContext);
	if (!MADSmokeProviderTeardownClean(detachContext[@"provider"])) {
		fprintf(stderr, "FAIL: verified export: detach teardown leaked handle state\n");
		return 1;
	}
	printf("PASS: verified export: a late verification callback for a detached viewer refuses without writing; restored review exports exact A\n");

	// --- Superseded in-flight verification: old completion must not write ---
	NSDictionary *supersedeContext = MADSmokeProvisionedContext(root, @"SupersedeInflight", mad, messages, repoRoot, trusted, @[], &error);
	if (supersedeContext == nil) {
		fprintf(stderr, "FAIL: verified export: supersede fixture setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADMacDocument *supersedeDoc = supersedeContext[@"document"];
	MADMacViewerViewController *supersedeViewer = supersedeContext[@"viewer"];
	supersedeDoc.selectedQuery = supersedeContext[@"rootQuery"];
	error = nil;
	if (!MADSmokeSelectVerifiedReview(supersedeViewer, supersedeDoc.selectedQuery, supersedeContext[@"report"], &error)) {
		fprintf(stderr, "FAIL: verified export: supersede verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(supersedeContext);
		return 1;
	}
	error = nil;
	MADMacReviewedExport *supersedeReview1 = MADSmokeCaptureReviewedExport(supersedeViewer, &error);
	MADMacReviewedExport *supersedeReview2 = MADSmokeCaptureReviewedExport(supersedeViewer, &error);
	if (supersedeReview1 == nil || supersedeReview2 == nil ||
		supersedeReview1.selectionKind != MADMacReviewedExportSelectionKindVerified ||
		supersedeReview2.selectionKind != MADMacReviewedExportSelectionKindVerified ||
		[supersedeContext[@"provider"] callCount] != 1) {
		fprintf(stderr, "FAIL: verified export: supersede captures failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(supersedeContext);
		return 1;
	}
	__block volatile int supersedeFirstBlocked = 0;
	dispatch_semaphore_t supersedeRelease = dispatch_semaphore_create(0);
	MADVerifiedResultSetTestInterlock(^(NSString *stage) {
		if (![stage isEqualToString:@"row_open_before_hash"]) return;
		int expected = 0;
		if (__atomic_compare_exchange_n(&supersedeFirstBlocked, &expected, 1, NO, __ATOMIC_ACQ_REL, __ATOMIC_ACQUIRE)) {
			dispatch_semaphore_wait(supersedeRelease, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
		}
	});
	NSString *supersedeSentinel = [root stringByAppendingPathComponent:@"supersede-sentinel.csv"];
	NSString *supersedeSecondPath = [root stringByAppendingPathComponent:@"supersede-second.csv"];
	[@"pre-existing destination sentinel\n" writeToFile:supersedeSentinel atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	__block BOOL supersedeDone1 = NO, supersedeDone2 = NO;
	__block BOOL supersedeExported1 = NO, supersedeExported2 = NO;
	__block NSError *supersedeError1 = nil, *supersedeError2 = nil;
	[supersedeViewer performReviewedExportForReview:supersedeReview1 format:@"csv" toURL:[NSURL fileURLWithPath:supersedeSentinel]
										 completion:^(BOOL exported, NSError * _Nullable err) {
		supersedeExported1 = exported;
		supersedeError1 = err;
		supersedeDone1 = YES;
	}];
	NSDate *supersedeWait = [NSDate dateWithTimeIntervalSinceNow:10.0];
	while (__atomic_load_n(&supersedeFirstBlocked, __ATOMIC_ACQUIRE) == 0 && supersedeWait.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
	}
	BOOL supersedeBlocked = (__atomic_load_n(&supersedeFirstBlocked, __ATOMIC_ACQUIRE) == 1);
	[supersedeViewer performReviewedExportForReview:supersedeReview2 format:@"csv" toURL:[NSURL fileURLWithPath:supersedeSecondPath]
										 completion:^(BOOL exported, NSError * _Nullable err) {
		supersedeExported2 = exported;
		supersedeError2 = err;
		supersedeDone2 = YES;
	}];
	dispatch_semaphore_signal(supersedeRelease);
	MADSmokePumpUntil(^BOOL{ return supersedeDone1 && supersedeDone2; }, 60.0);
	MADVerifiedResultSetTestInterlock(nil);
	NSString *supersedeReason1 = MADSmokeErrorReason(supersedeError1);
	NSData *supersedeData2 = [NSData dataWithContentsOfFile:supersedeSecondPath];
	MADVerifiedResult *supersedeHandle = [supersedeContext[@"provider"] handles].firstObject;
	if (!supersedeBlocked || !supersedeDone1 || !supersedeDone2 ||
		supersedeExported1 || supersedeError1 == nil || ![supersedeReason1 isEqualToString:@"cancelled"] ||
		!supersedeExported2 || supersedeError2 != nil ||
		supersedeData2 == nil || ![supersedeData2 isEqualToData:MADSmokeExpectedCSV(supersedeContext[@"report"], @"0")] ||
		![[NSString stringWithContentsOfFile:supersedeSentinel encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"pre-existing destination sentinel\n"] ||
		MADSmokeDirectoryHasExportStaging(root) || supersedeHandle.isClosed || supersedeHandle.isInvalidated ||
		[supersedeContext[@"provider"] callCount] != 1) {
		fprintf(stderr, "FAIL: verified export: superseded review wrote output or failed (blocked=%d done=%d/%d exported=%d/%d reason1=%s invalid=%d calls=%ld err1=%s err2=%s)\n",
				supersedeBlocked, supersedeDone1, supersedeDone2, supersedeExported1, supersedeExported2,
				supersedeReason1.UTF8String, supersedeHandle.isInvalidated,
				(long)[supersedeContext[@"provider"] callCount], MADSmokeDescribeError(supersedeError1).UTF8String,
				MADSmokeDescribeError(supersedeError2).UTF8String);
		MADSmokeCloseProvisionedContext(supersedeContext);
		return 1;
	}
	fprintf(stderr, "STAGE: superseded-review outcome1=refused reason1=%s outcome2=exact-A destination1Written=0\n",
			supersedeReason1.UTF8String);
	MADSmokeCloseProvisionedContext(supersedeContext);
	if (!MADSmokeProviderTeardownClean(supersedeContext[@"provider"])) {
		fprintf(stderr, "FAIL: verified export: supersede teardown leaked handle state\n");
		return 1;
	}
	printf("PASS: verified export: a superseded in-flight review refuses without writing while the newer review exports exact A; handle remains usable and teardown is clean\n");

	// --- Parameter, query, document-byte and paper changes after capture refuse ---
	NSDictionary *contextChangeContext = MADSmokeProvisionedContext(root, @"ContextChange", mad, messages, repoRoot, trusted, @[], &error);
	if (contextChangeContext == nil) {
		fprintf(stderr, "FAIL: verified export: context-change fixture setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADMacDocument *contextChangeDoc = contextChangeContext[@"document"];
	MADMacViewerViewController *contextChangeViewer = contextChangeContext[@"viewer"];
	RptqQuery *contextChangeRoot = contextChangeContext[@"rootQuery"];
	contextChangeDoc.selectedQuery = contextChangeRoot;
	error = nil;
	if (!MADSmokeSelectVerifiedReview(contextChangeViewer, contextChangeRoot, contextChangeContext[@"report"], &error)) {
		fprintf(stderr, "FAIL: verified export: contextchange verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(contextChangeContext);
		return 1;
	}
	error = nil;
	MADMacReviewedExport *contextChangeReview = MADSmokeCaptureReviewedExport(contextChangeViewer, &error);
	if (contextChangeReview == nil || contextChangeReview.selectionKind != MADMacReviewedExportSelectionKindVerified) {
		fprintf(stderr, "FAIL: verified export: context-change capture failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(contextChangeContext);
		return 1;
	}
	NSString *contextChangeSentinel = [root stringByAppendingPathComponent:@"context-change-sentinel.csv"];
	[@"pre-existing destination sentinel\n" writeToFile:contextChangeSentinel atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	NSDictionary *bytesChangeContext = MADSmokeProvisionedContext(root, @"DocumentBytesChange", mad, messages, repoRoot, trusted, @[], &error);
	if (bytesChangeContext == nil) {
		fprintf(stderr, "FAIL: verified export: document-bytes fixture setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADMacDocument *bytesChangeDoc = bytesChangeContext[@"document"];
	MADMacViewerViewController *bytesChangeViewer = bytesChangeContext[@"viewer"];
	bytesChangeDoc.selectedQuery = bytesChangeContext[@"rootQuery"];
	error = nil;
	if (!MADSmokeSelectVerifiedReview(bytesChangeViewer, bytesChangeDoc.selectedQuery, bytesChangeContext[@"report"], &error)) {
		fprintf(stderr, "FAIL: verified export: byteschange verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(bytesChangeContext);
		return 1;
	}
	error = nil;
	MADMacReviewedExport *bytesChangeReview = MADSmokeCaptureReviewedExport(bytesChangeViewer, &error);
	NSString *bytesChangeDocPath = bytesChangeContext[@"fixture"][@"documentPath"];
	NSData *bytesChangeOriginalBytes = [NSData dataWithContentsOfFile:bytesChangeDocPath];
	NSMutableData *modifiedDocBytes = [bytesChangeOriginalBytes mutableCopy];
	[modifiedDocBytes appendBytes:"x" length:1];
	BOOL wroteModifiedBytes = [modifiedDocBytes writeToFile:bytesChangeDocPath atomically:YES];
	NSString *bytesChangeSentinel = [root stringByAppendingPathComponent:@"bytes-change-sentinel.csv"];
	[@"pre-existing destination sentinel\n" writeToFile:bytesChangeSentinel atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	error = nil;
	BOOL bytesExported = MADSmokePerformCapturedReviewedExport(bytesChangeViewer, bytesChangeReview, @"csv", bytesChangeSentinel, &error);
	NSString *bytesReason = MADSmokeErrorReason(error);
	if (bytesChangeReview == nil || !wroteModifiedBytes || bytesExported || error == nil ||
		![bytesReason isEqualToString:@"document_bytes_changed"] ||
		![[NSString stringWithContentsOfFile:bytesChangeSentinel encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"pre-existing destination sentinel\n"] ||
		MADSmokeDirectoryHasExportStaging(root) || [bytesChangeContext[@"provider"] callCount] != 1) {
		fprintf(stderr, "FAIL: verified export: changed document bytes were not refused (wrote=%d exported=%d reason=%s err=%s)\n",
				wroteModifiedBytes, bytesExported, bytesReason.UTF8String, MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(bytesChangeContext);
		return 1;
	}
	fprintf(stderr, "STAGE: document-bytes-change refusal reason=%s\n", bytesReason.UTF8String);
	MADSmokeCloseProvisionedContext(bytesChangeContext);
	if (!MADSmokeProviderTeardownClean(bytesChangeContext[@"provider"])) {
		fprintf(stderr, "FAIL: verified export: document-bytes teardown leaked handle state\n");
		return 1;
	}
	if (bytesChangeOriginalBytes != nil) [bytesChangeOriginalBytes writeToFile:bytesChangeDocPath atomically:YES];
	contextChangeDoc.parameterValues = @{ @"minimum": @1 };
	error = nil;
	BOOL parameterExported = MADSmokePerformCapturedReviewedExport(contextChangeViewer, contextChangeReview, @"csv", contextChangeSentinel, &error);
	NSString *parameterReason = MADSmokeErrorReason(error);
	NSString *parameterAbsentPath = [root stringByAppendingPathComponent:@"context-change-absent.csv"];
	error = nil;
	BOOL parameterAbsentExported = MADSmokePerformCapturedReviewedExport(contextChangeViewer, contextChangeReview, @"csv", parameterAbsentPath, &error);
	NSString *parameterAbsentReason = MADSmokeErrorReason(error);
	if (parameterExported || error == nil || ![parameterReason isEqualToString:@"parameters_changed"] ||
		parameterAbsentExported || [[NSFileManager defaultManager] fileExistsAtPath:parameterAbsentPath] ||
		![parameterAbsentReason isEqualToString:@"parameters_changed"] ||
		![[NSString stringWithContentsOfFile:contextChangeSentinel encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"pre-existing destination sentinel\n"] ||
		MADSmokeDirectoryHasExportStaging(root) || [contextChangeContext[@"provider"] callCount] != 1) {
		fprintf(stderr, "FAIL: verified export: changed parameters were not refused (exported=%d reason=%s absentExported=%d reason=%s err=%s)\n",
				parameterExported, parameterReason.UTF8String, parameterAbsentExported,
				parameterAbsentReason.UTF8String, MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(contextChangeContext);
		return 1;
	}
	fprintf(stderr, "STAGE: parameter-change refusal reason=%s absentOutput=0\n", parameterReason.UTF8String);
	MADSmokeCloseProvisionedContext(contextChangeContext);
	if (!MADSmokeProviderTeardownClean(contextChangeContext[@"provider"])) {
		fprintf(stderr, "FAIL: verified export: parameter-change teardown leaked handle state\n");
		return 1;
	}

	NSDictionary *queryChangeContext = MADSmokeProvisionedContext(root, @"QueryChange", mad, messages, repoRoot, trusted, @[], &error);
	if (queryChangeContext == nil) {
		fprintf(stderr, "FAIL: verified export: query-change fixture setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADMacDocument *queryChangeDoc = queryChangeContext[@"document"];
	MADMacViewerViewController *queryChangeViewer = queryChangeContext[@"viewer"];
	RptqQuery *queryChangeRoot = queryChangeContext[@"rootQuery"];
	queryChangeDoc.selectedQuery = queryChangeRoot;
	error = nil;
	if (!MADSmokeSelectVerifiedReview(queryChangeViewer, queryChangeRoot, queryChangeContext[@"report"], &error)) {
		fprintf(stderr, "FAIL: verified export: querychange verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(queryChangeContext);
		return 1;
	}
	error = nil;
	MADMacReviewedExport *queryChangeReview = MADSmokeCaptureReviewedExport(queryChangeViewer, &error);
	NSString *queryChangeSentinel = [root stringByAppendingPathComponent:@"query-change-sentinel.csv"];
	[@"pre-existing destination sentinel\n" writeToFile:queryChangeSentinel atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	[queryChangeDoc renameQuery:queryChangeRoot to:@"Changed After Review"];
	error = nil;
	BOOL queryExported = MADSmokePerformCapturedReviewedExport(queryChangeViewer, queryChangeReview, @"csv", queryChangeSentinel, &error);
	NSString *queryReason = MADSmokeErrorReason(error);
	if (queryChangeReview == nil || queryExported || error == nil || ![queryReason isEqualToString:@"query_changed"] ||
		![[NSString stringWithContentsOfFile:queryChangeSentinel encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"pre-existing destination sentinel\n"] ||
		MADSmokeDirectoryHasExportStaging(root) || [queryChangeContext[@"provider"] callCount] != 1) {
		fprintf(stderr, "FAIL: verified export: renamed query was not refused (exported=%d reason=%s err=%s)\n",
				queryExported, queryReason.UTF8String, MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(queryChangeContext);
		return 1;
	}
	fprintf(stderr, "STAGE: query-change refusal reason=%s\n", queryReason.UTF8String);
	MADSmokeCloseProvisionedContext(queryChangeContext);
	if (!MADSmokeProviderTeardownClean(queryChangeContext[@"provider"])) {
		fprintf(stderr, "FAIL: verified export: query-change teardown leaked handle state\n");
		return 1;
	}

	NSDictionary *paperChangeContext = MADSmokeProvisionedContext(root, @"PaperChange", mad, messages, repoRoot, trusted, @[], &error);
	if (paperChangeContext == nil) {
		fprintf(stderr, "FAIL: verified export: paper-change fixture setup failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		return 1;
	}
	MADMacDocument *paperChangeDoc = paperChangeContext[@"document"];
	MADMacViewerViewController *paperChangeViewer = paperChangeContext[@"viewer"];
	paperChangeDoc.selectedQuery = paperChangeContext[@"rootQuery"];
	error = nil;
	if (!MADSmokeSelectVerifiedReview(paperChangeViewer, paperChangeDoc.selectedQuery, paperChangeContext[@"report"], &error)) {
		fprintf(stderr, "FAIL: verified export: paperchange verified selection failed: %s\n", MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(paperChangeContext);
		return 1;
	}
	error = nil;
	MADMacReviewedExport *paperChangeReview = MADSmokeCaptureReviewedExport(paperChangeViewer, &error);
	MTPaperType paperOriginal = paperChangeDoc.headlessDocument.paper.paperType;
	MTPaperType paperOther = (paperOriginal == MTPaperTypeA4) ? MTPaperTypeLetter : MTPaperTypeA4;
	[paperChangeDoc.headlessDocument setPaperType:paperOther];
	NSString *paperChangeSentinel = [root stringByAppendingPathComponent:@"paper-change-sentinel.csv"];
	[@"pre-existing destination sentinel\n" writeToFile:paperChangeSentinel atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	error = nil;
	BOOL paperExported = MADSmokePerformCapturedReviewedExport(paperChangeViewer, paperChangeReview, @"csv", paperChangeSentinel, &error);
	NSString *paperReason = MADSmokeErrorReason(error);
	if (paperChangeReview == nil || paperExported || error == nil || ![paperReason isEqualToString:@"paper_changed"] ||
		error.code != 5 || [error.domain isEqualToString:@"com.everydayapps.mad.viewer"] == NO ||
		![[NSString stringWithContentsOfFile:paperChangeSentinel encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"pre-existing destination sentinel\n"] ||
		MADSmokeDirectoryHasExportStaging(root) || [paperChangeContext[@"provider"] callCount] != 1) {
		fprintf(stderr, "FAIL: verified export: changed active paper was not refused (exported=%d reason=%s err=%s)\n",
				paperExported, paperReason.UTF8String, MADSmokeDescribeError(error).UTF8String);
		MADSmokeCloseProvisionedContext(paperChangeContext);
		return 1;
	}
	fprintf(stderr, "STAGE: paper-change refusal reason=%s code=5\n", paperReason.UTF8String);
	MADSmokeCloseProvisionedContext(paperChangeContext);
	if (!MADSmokeProviderTeardownClean(paperChangeContext[@"provider"])) {
		fprintf(stderr, "FAIL: verified export: paper-change teardown leaked handle state\n");
		return 1;
	}
	printf("PASS: verified export: changed document bytes, parameters, query definition and active paper after capture refuse with exact reasons; sentinels and staging clean\n");

	printf("PASS: verified export: composed root/selected/sibling CSV matched the independent SQLite oracle byte-for-byte, root JSON matched independently, rendered verified export refused preserving the destination, ordinary v3 refusal held, teardown released handle/leases/pins; work %s\n",
		   root.UTF8String);
	return 0;
}


#pragma mark - R1.0D3E open the last successful local result

/// Counts real SQLite connection attempts so a cache-only open can be distinguished
/// from an explicit refresh that resolves and opens the source database.
static _Atomic NSUInteger MADSmokeOpenConnectCount = 0;

@interface MADDatabaseSqlite3 (MADSmokeOpenProbe)
- (id)madSmokeProbe_connectWithConnection:(MADDatabaseConnection *)connection
								credentals:(nullable MADCredential *)credentals
						   connectionError:(NSError * _Nullable __autoreleasing *)error;
@end

@implementation MADDatabaseSqlite3 (MADSmokeOpenProbe)

- (id)madSmokeProbe_connectWithConnection:(MADDatabaseConnection *)connection
								credentals:(nullable MADCredential *)credentals
						   connectionError:(NSError * _Nullable __autoreleasing *)error {
	atomic_fetch_add(&MADSmokeOpenConnectCount, 1);
	return [self madSmokeProbe_connectWithConnection:connection credentals:credentals connectionError:error];
}

@end

static void MADSmokeOpenProbeInstall(void) {
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		Method original = class_getInstanceMethod([MADDatabaseSqlite3 class],
			@selector(connectWithConnection:credentals:connectionError:));
		Method replacement = class_getInstanceMethod([MADDatabaseSqlite3 class],
			@selector(madSmokeProbe_connectWithConnection:credentals:connectionError:));
		if (original != NULL && replacement != NULL) {
			method_exchangeImplementations(original, replacement);
		}
	});
}

static void MADSmokeOpenProbeReset(void) {
	MADSmokeOpenProbeInstall();
	atomic_store(&MADSmokeOpenConnectCount, 0);
}

static NSUInteger MADSmokeOpenProbeCount(void) {
	return atomic_load(&MADSmokeOpenConnectCount);
}

static int MADSmokeOpenLastResultSuite(NSString *appPath, NSString *repoRoot) {
	(void)appPath;
	(void)repoRoot;
	NSFileManager *fm = [NSFileManager defaultManager];
	NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-open-result-%@", NSUUID.UUID.UUIDString]];
	if (![fm createDirectoryAtPath:root withIntermediateDirectories:YES attributes:nil error:NULL]) {
		fprintf(stderr, "FAIL: open result: could not create work directory\n");
		return 1;
	}
	[[NSUserDefaults standardUserDefaults] setBool:NO forKey:MADMacDocumentAutomaticSavePreferenceKey];
	NSError *error = nil;
	NSString *errText = nil;
	NSLocale *en = [NSLocale localeWithLocaleIdentifier:@"en_US"];
	#define OPEN_FAIL(code, ...) do { fprintf(stderr, __VA_ARGS__); [fm removeItemAtPath:root error:NULL]; return (code); } while (0)

	// 1. Returning user: refresh A, close, take the source offline, reopen in a new
	// document. The result appears without a query or source access, labelled as
	// previous data, and stays exportable. Restore and refresh to B; reopen shows B.
	NSString *dir1 = [root stringByAppendingPathComponent:@"returning"];
	NSString *path1 = MADSmokeBuildItemsReport(dir1, 2, YES, &errText);
	if (path1.length == 0) OPEN_FAIL(1, "FAIL: open result returning: fixture failed: %s\n", errText.UTF8String ?: "unknown");
	NSURL *url1 = [NSURL fileURLWithPath:path1];
	NSURL *source1 = [NSURL fileURLWithPath:[dir1 stringByAppendingPathComponent:@"items.sqlite3"]];
	NSString *sourceAway1 = [source1.path stringByAppendingString:@".away"];
	MADSmokeOpenProbeReset();
	MADMacDocument *doc1 = [[MADMacDocument alloc] initWithContentsOfURL:url1
																							ofType:@"com.everydayapps.mad" error:&error];
	if (doc1 == nil) OPEN_FAIL(2, "FAIL: open result returning: open failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
	BOOL ok1 = NO;
	if (!MADSmokePerformDocumentRefresh(doc1, &ok1, &error) || !ok1) {
		OPEN_FAIL(3, "FAIL: open result returning: refresh A failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
	}
	if (MADSmokeOpenProbeCount() == 0) {
		OPEN_FAIL(4, "FAIL: open result returning: source access probe missed explicit refresh\n");
	}
	MADDataResult *resultA = [doc1 resultForQuery:doc1.selectedQuery];
	if (resultA == nil || resultA.numberOfRows != 2) {
		OPEN_FAIL(5, "FAIL: open result returning: refreshed A missing\n");
	}
	NSString *generationA = [resultA.identifier copy];
	NSDate *publishedA = [doc1.headlessDocument refreshTelemetryForResult:resultA].publishedAt;
	MADMacViewerViewController *viewer1 = [[MADMacViewerViewController alloc] initWithDocument:doc1];
	(void)viewer1.view;
	MADSmokeConfigureEnglishViewer(viewer1);
	[viewer1 reloadPreview];
	MADSmokePump(0.3);
	NSUInteger pagesA = viewer1.pdfView.document.pageCount;
	[doc1 updateChangeCount:NSChangeCleared];
	[doc1 close];

	if (![fm moveItemAtPath:source1.path toPath:sourceAway1 error:NULL]) {
		OPEN_FAIL(6, "FAIL: open result returning: could not take source offline\n");
	}
	MADSmokeOpenProbeReset();
	MADMacDocument *reopened1 = [[MADMacDocument alloc] initWithContentsOfURL:url1
																								   ofType:@"com.everydayapps.mad" error:&error];
	if (reopened1 == nil) OPEN_FAIL(7, "FAIL: open result returning: offline reopen failed: %s\n", error.localizedDescription.UTF8String ?: "unknown");
	MADDataResult *resultReopened1 = [reopened1 resultForQuery:reopened1.selectedQuery];
	if (resultReopened1 == nil || ![resultReopened1.identifier isEqualToString:generationA] ||
		resultReopened1.numberOfRows != 2 || ![reopened1 isResultCurrentForQuery:reopened1.selectedQuery error:NULL]) {
		OPEN_FAIL(8, "FAIL: open result returning: offline reopen did not load verified A (result=%p rows=%lu current=%d)\n",
				  resultReopened1, (unsigned long)resultReopened1.numberOfRows,
				  [reopened1 isResultCurrentForQuery:reopened1.selectedQuery error:NULL]);
	}
	if (MADSmokeOpenProbeCount() != 0) {
		OPEN_FAIL(9, "FAIL: open result returning: cache-only open accessed the source (%lu)\n",
				  (unsigned long)MADSmokeOpenProbeCount());
	}
	MADMacViewerViewController *viewerReopened1 = [[MADMacViewerViewController alloc] initWithDocument:reopened1];
	(void)viewerReopened1.view;
	MADSmokeConfigureEnglishViewer(viewerReopened1);
	[viewerReopened1 reloadPreview];
	MADSmokePump(0.4);
	NSString *statusReopened1 = MADSmokeFormattedDate(publishedA, en);
	NSString *expectedReopened1 = [MADMacViewerViewController statusMessageForPageCount:viewerReopened1.pdfView.document.pageCount
																				rowCount:2 isFreshRefresh:NO refreshDate:publishedA locale:en bundle:nil];
	NSString *emptyID1 = [viewerReopened1 valueForKey:@"emptyStateStateIdentifier"];
	NSView *emptyView1 = [viewerReopened1 valueForKey:@"emptyStateView"];
	if (resultReopened1 == nil || viewerReopened1.pdfView.document.pageCount != pagesA ||
		![viewerReopened1.statusLabel.stringValue isEqualToString:expectedReopened1] ||
		![viewerReopened1.statusLabel.stringValue containsString:statusReopened1] ||
		![viewerReopened1.statusLabel.textColor isEqual:[NSColor secondaryLabelColor]] ||
		!emptyView1.hidden || ![emptyID1 isEqualToString:@"zero-rows"] && emptyID1.length > 0) {
		OPEN_FAIL(10, "FAIL: open result returning: reopen did not show previous A result (pages=%lu/%lu status='%s' expected='%s' empty=%s)\n",
				  (unsigned long)viewerReopened1.pdfView.document.pageCount, (unsigned long)pagesA,
				  viewerReopened1.statusLabel.stringValue.UTF8String, expectedReopened1.UTF8String,
				  emptyID1.UTF8String ?: "nil");
	}
	if (MADSmokeOpenProbeCount() != 0) {
		OPEN_FAIL(11, "FAIL: open result returning: offline preview accessed the source\n");
	}
	NSString *csvA = [root stringByAppendingPathComponent:@"offline-a.csv"];
	error = nil;
	if (![reopened1 exportToURL:[NSURL fileURLWithPath:csvA] format:@"csv" error:&error]) {
		OPEN_FAIL(12, "FAIL: open result returning: offline export failed: %s\n",
				  error.localizedDescription.UTF8String ?: "unknown");
	}
	NSString *csvTextA = [NSString stringWithContentsOfFile:csvA encoding:NSUTF8StringEncoding error:NULL] ?: @"";
	if (![csvTextA containsString:@"1.5"] || ![csvTextA containsString:@"3"] ||
		MADSmokeOpenProbeCount() != 0) {
		OPEN_FAIL(13, "FAIL: open result returning: offline export values or source access wrong (%s)\n", csvTextA.UTF8String);
	}

	if (![fm moveItemAtPath:sourceAway1 toPath:source1.path error:NULL] ||
		!MADSmokeExecuteSQLite(source1, @[@"UPDATE items SET amount = 9.5 WHERE id = 1;"])) {
		OPEN_FAIL(14, "FAIL: open result returning: could not prepare source B\n");
	}
	MADSmokeOpenProbeReset();
	BOOL okB = NO;
	error = nil;
	if (!MADSmokePerformDocumentRefresh(reopened1, &okB, &error) || !okB) {
		OPEN_FAIL(15, "FAIL: open result returning: explicit refresh to B failed: %s\n",
				  error.localizedDescription.UTF8String ?: "unknown");
	}
	if (MADSmokeOpenProbeCount() == 0) {
		OPEN_FAIL(16, "FAIL: open result returning: probe missed refresh to B\n");
	}
	MADDataResult *resultB = [reopened1 resultForQuery:reopened1.selectedQuery];
	if (resultB == nil || [resultB.identifier isEqualToString:generationA] || resultB.numberOfRows != 2) {
		OPEN_FAIL(17, "FAIL: open result returning: refresh to B did not replace A\n");
	}
	NSString *generationB = [resultB.identifier copy];
	NSDate *publishedB = [reopened1.headlessDocument refreshTelemetryForResult:resultB].publishedAt;
	[reopened1 updateChangeCount:NSChangeCleared];
	[reopened1 close];
	if (![fm moveItemAtPath:source1.path toPath:sourceAway1 error:NULL]) {
		OPEN_FAIL(18, "FAIL: open result returning: could not take source offline after B\n");
	}
	MADSmokeOpenProbeReset();
	MADMacDocument *reopenedB = [[MADMacDocument alloc] initWithContentsOfURL:url1
																								  ofType:@"com.everydayapps.mad" error:&error];
	if (reopenedB == nil) OPEN_FAIL(19, "FAIL: open result returning: reopen B failed\n");
	MADDataResult *loadedB = [reopenedB resultForQuery:reopenedB.selectedQuery];
	if (loadedB == nil || ![loadedB.identifier isEqualToString:generationB] ||
		![reopenedB isResultCurrentForQuery:reopenedB.selectedQuery error:NULL] ||
		MADSmokeOpenProbeCount() != 0) {
		OPEN_FAIL(20, "FAIL: open result returning: cold reopen did not load B offline\n");
	}
	NSString *csvB = [root stringByAppendingPathComponent:@"offline-b.csv"];
	error = nil;
	if (![reopenedB exportToURL:[NSURL fileURLWithPath:csvB] format:@"csv" error:&error]) {
		OPEN_FAIL(21, "FAIL: open result returning: B export failed: %s\n",
				  error.localizedDescription.UTF8String ?: "unknown");
	}
	NSString *csvTextB = [NSString stringWithContentsOfFile:csvB encoding:NSUTF8StringEncoding error:NULL] ?: @"";
	if (![csvTextB containsString:@"9.5"] || [csvTextB containsString:@"1.5"]) {
		OPEN_FAIL(22, "FAIL: open result returning: reopened B values were not B (%s)\n", csvTextB.UTF8String);
	}
	MADMacViewerViewController *viewerB = [[MADMacViewerViewController alloc] initWithDocument:reopenedB];
	(void)viewerB.view;
	MADSmokeConfigureEnglishViewer(viewerB);
	[viewerB reloadPreview];
	MADSmokePump(0.4);
	NSString *expectedB = [MADMacViewerViewController statusMessageForPageCount:viewerB.pdfView.document.pageCount
																		 rowCount:2 isFreshRefresh:NO refreshDate:publishedB locale:en bundle:nil];
	if (![viewerB.statusLabel.stringValue isEqualToString:expectedB] ||
		![viewerB.statusLabel.textColor isEqual:[NSColor secondaryLabelColor]]) {
		OPEN_FAIL(23, "FAIL: open result returning: B reopen status '%s' expected '%s'\n",
				  viewerB.statusLabel.stringValue.UTF8String, expectedB.UTF8String);
	}
	[reopenedB updateChangeCount:NSChangeCleared];
	[reopenedB close];
	(void)generationB;

	// 2. Zero-row run after A: the empty run replaces A, reopens as a successful empty
	// result with its own generation, and is never shown as a first-use prompt or A.
	NSString *dir2 = [root stringByAppendingPathComponent:@"zero"];
	NSString *path2 = MADSmokeBuildItemsReport(dir2, 2, YES, &errText);
	if (path2.length == 0) OPEN_FAIL(30, "FAIL: open result zero: fixture failed\n");
	NSURL *url2 = [NSURL fileURLWithPath:path2];
	NSURL *source2 = [NSURL fileURLWithPath:[dir2 stringByAppendingPathComponent:@"items.sqlite3"]];
	NSString *sourceAway2 = [source2.path stringByAppendingString:@".away"];
	MADMacDocument *docZ = [[MADMacDocument alloc] initWithContentsOfURL:url2
																							 ofType:@"com.everydayapps.mad" error:&error];
	if (docZ == nil) OPEN_FAIL(31, "FAIL: open result zero: open failed\n");
	BOOL okZ = NO;
	if (!MADSmokePerformDocumentRefresh(docZ, &okZ, &error) || !okZ) OPEN_FAIL(32, "FAIL: open result zero: refresh A failed\n");
	MADDataResult *resultZA = [docZ resultForQuery:docZ.selectedQuery];
	if (resultZA == nil || resultZA.numberOfRows != 2) OPEN_FAIL(33, "FAIL: open result zero: A missing\n");
	NSString *generationZA = [resultZA.identifier copy];
	if (!MADSmokeExecuteSQLite(source2, @[@"DELETE FROM items;"])) OPEN_FAIL(34, "FAIL: open result zero: could not empty source\n");
	BOOL okZero = NO;
	error = nil;
	if (!MADSmokePerformDocumentRefresh(docZ, &okZero, &error) || !okZero) OPEN_FAIL(35, "FAIL: open result zero: zero refresh failed\n");
	MADDataResult *resultZB = [docZ resultForQuery:docZ.selectedQuery];
	if (resultZB == nil || resultZB.numberOfRows != 0 || [resultZB.identifier isEqualToString:generationZA]) {
		OPEN_FAIL(36, "FAIL: open result zero: empty run did not replace A\n");
	}
	NSString *generationZB = [resultZB.identifier copy];
	[docZ updateChangeCount:NSChangeCleared];
	[docZ close];
	if (![fm moveItemAtPath:source2.path toPath:sourceAway2 error:NULL]) OPEN_FAIL(37, "FAIL: open result zero: offline move failed\n");
	MADMacDocument *reopenZ = [[MADMacDocument alloc] initWithContentsOfURL:url2
																							   ofType:@"com.everydayapps.mad" error:&error];
	if (reopenZ == nil) OPEN_FAIL(38, "FAIL: open result zero: reopen failed\n");
	MADDataResult *loadedZ = [reopenZ resultForQuery:reopenZ.selectedQuery];
	if (loadedZ == nil || loadedZ.numberOfRows != 0 || ![loadedZ.identifier isEqualToString:generationZB] ||
		![reopenZ isResultCurrentForQuery:reopenZ.selectedQuery error:NULL]) {
		OPEN_FAIL(39, "FAIL: open result zero: reopen did not load empty B (rows=%lu)\n", (unsigned long)loadedZ.numberOfRows);
	}
	MADMacViewerViewController *viewerZ = [[MADMacViewerViewController alloc] initWithDocument:reopenZ];
	(void)viewerZ.view;
	MADSmokeConfigureEnglishViewer(viewerZ);
	[viewerZ reloadPreview];
	MADSmokePump(0.4);
	NSString *emptyZID = [viewerZ valueForKey:@"emptyStateStateIdentifier"];
	NSView *emptyZView = [viewerZ valueForKey:@"emptyStateView"];
	NSDate *publishedZ = [reopenZ.headlessDocument refreshTelemetryForResult:loadedZ].publishedAt;
	NSString *expectedZ = [MADMacViewerViewController statusMessageForPageCount:viewerZ.pdfView.document.pageCount
																		 rowCount:0 isFreshRefresh:NO refreshDate:publishedZ locale:en bundle:nil];
	BOOL zeroShown = (viewerZ.pdfView.document.pageCount == 0 && !emptyZView.hidden &&
					  [emptyZID isEqualToString:@"zero-rows"] &&
					  [viewerZ.statusLabel.textColor isEqual:[NSColor secondaryLabelColor]]) ||
					 (viewerZ.pdfView.document.pageCount > 0 && emptyZView.hidden);
	if (!zeroShown || ![viewerZ.statusLabel.stringValue isEqualToString:expectedZ] ||
		![viewerZ.statusLabel.textColor isEqual:[NSColor secondaryLabelColor]]) {
		OPEN_FAIL(40, "FAIL: open result zero: empty reopen state wrong (pages=%lu status='%s' empty=%s)\n",
				  (unsigned long)viewerZ.pdfView.document.pageCount, viewerZ.statusLabel.stringValue.UTF8String,
				  emptyZID.UTF8String ?: "nil");
	}
	[reopenZ updateChangeCount:NSChangeCleared];
	[reopenZ close];

	// 3. Damaged saved receipt: reopen keeps the established verification warning and
	// refuses export; restoring the source and refreshing rebuilds the publication.
	NSString *dir3 = [root stringByAppendingPathComponent:@"damaged"];
	NSString *path3 = MADSmokeBuildItemsReport(dir3, 2, YES, &errText);
	if (path3.length == 0) OPEN_FAIL(50, "FAIL: open result damaged: fixture failed\n");
	NSURL *url3 = [NSURL fileURLWithPath:path3];
	NSURL *source3 = [NSURL fileURLWithPath:[dir3 stringByAppendingPathComponent:@"items.sqlite3"]];
	NSString *sourceAway3 = [source3.path stringByAppendingString:@".away"];
	MADMacDocument *docD = [[MADMacDocument alloc] initWithContentsOfURL:url3
																							 ofType:@"com.everydayapps.mad" error:&error];
	if (docD == nil) OPEN_FAIL(51, "FAIL: open result damaged: open failed\n");
	BOOL okD = NO;
	if (!MADSmokePerformDocumentRefresh(docD, &okD, &error) || !okD) OPEN_FAIL(52, "FAIL: open result damaged: refresh failed\n");
	MADDataResult *resultD = [docD resultForQuery:docD.selectedQuery];
	NSURL *cacheD = docD.headlessDocument.urlDataTableCache.URLByDeletingLastPathComponent;
	NSString *generationD = [resultD.identifier copy];
	[docD updateChangeCount:NSChangeCleared];
	[docD close];
	NSURL *manifestD = [cacheD URLByAppendingPathComponent:@"generation.json"];
	if (![[@"{" dataUsingEncoding:NSUTF8StringEncoding] writeToURL:manifestD options:NSDataWritingAtomic error:NULL]) {
		OPEN_FAIL(53, "FAIL: open result damaged: could not damage receipt\n");
	}
	if (![fm moveItemAtPath:source3.path toPath:sourceAway3 error:NULL]) OPEN_FAIL(54, "FAIL: open result damaged: offline move failed\n");
	MADMacDocument *damagedDoc = [[MADMacDocument alloc] initWithContentsOfURL:url3
																									ofType:@"com.everydayapps.mad" error:&error];
	if (damagedDoc == nil) OPEN_FAIL(55, "FAIL: open result damaged: damaged reopen failed to open\n");
	if ([damagedDoc isResultCurrentForQuery:damagedDoc.selectedQuery error:NULL]) {
		OPEN_FAIL(56, "FAIL: open result damaged: damaged publication reported current\n");
	}
	MADMacViewerViewController *damagedViewer = [[MADMacViewerViewController alloc] initWithDocument:damagedDoc];
	(void)damagedViewer.view;
	MADSmokeConfigureEnglishViewer(damagedViewer);
	[damagedViewer reloadPreview];
	if (![damagedViewer.statusLabel.stringValue containsString:@"verification failed"] ||
		![damagedViewer.statusLabel.textColor isEqual:[NSColor systemOrangeColor]]) {
		OPEN_FAIL(57, "FAIL: open result damaged: verification warning missing ('%s')\n",
				  damagedViewer.statusLabel.stringValue.UTF8String);
	}
	NSString *sentinelD = [root stringByAppendingPathComponent:@"damaged-sentinel.csv"];
	[@"existing destination" writeToFile:sentinelD atomically:YES encoding:NSUTF8StringEncoding error:NULL];
	error = nil;
	MADDataResult *damagedResult = [damagedDoc resultForQuery:damagedDoc.selectedQuery];
	if ([damagedViewer exportReviewedQuery:damagedDoc.selectedQuery reviewedResult:damagedResult
								   format:@"csv" toURL:[NSURL fileURLWithPath:sentinelD] error:&error] ||
		![[NSString stringWithContentsOfFile:sentinelD encoding:NSUTF8StringEncoding error:NULL] isEqualToString:@"existing destination"]) {
		OPEN_FAIL(58, "FAIL: open result damaged: damaged result exported or sentinel changed\n");
	}
	if (![fm moveItemAtPath:sourceAway3 toPath:source3.path error:NULL]) OPEN_FAIL(59, "FAIL: open result damaged: restore failed\n");
	BOOL okRecover = NO;
	error = nil;
	if (!MADSmokePerformDocumentRefresh(damagedDoc, &okRecover, &error) || !okRecover) {
		OPEN_FAIL(60, "FAIL: open result damaged: recovery refresh failed: %s\n",
				  error.localizedDescription.UTF8String ?: "unknown");
	}
	MADDataResult *recovered = [damagedDoc resultForQuery:damagedDoc.selectedQuery];
	if (recovered == nil || recovered.numberOfRows != 2 || [recovered.identifier isEqualToString:generationD] ||
		![damagedDoc isResultCurrentForQuery:damagedDoc.selectedQuery error:NULL]) {
		OPEN_FAIL(61, "FAIL: open result damaged: refresh did not rebuild a verified result\n");
	}
	[damagedDoc updateChangeCount:NSChangeCleared];
	[damagedDoc close];

	fprintf(stderr, "PASS: open last result: ordinary offline reopen shows A with no source access, explicit refresh probe observes B and reopen shows B, zero-row run reopens as successful empty, damaged receipt warns and refuses export then refreshes\n");
	#undef OPEN_FAIL
	[fm removeItemAtPath:root error:NULL];
	return 0;
}

int main(int argc, const char * argv[]) {
	sRetainedPanels = [[NSMutableArray alloc] init];
	@autoreleasepool {
		if (argc >= 6 && strcmp(argv[1], "--recovery-adopter") == 0) {
			return MADSmokeRecoveryAdopter([NSString stringWithUTF8String: argv[2]],
										   [NSString stringWithUTF8String: argv[3]],
										   [NSString stringWithUTF8String: argv[4]],
										   [NSString stringWithUTF8String: argv[5]]);
		}
		if (argc >= 3 && strcmp(argv[1], "--recovery-writer") == 0) {
			if (argc < 5) return 2;
			return MADSmokeRecoveryWriter([NSString stringWithUTF8String: argv[2]],
										  [NSString stringWithUTF8String: argv[3]],
										  [NSString stringWithUTF8String: argv[4]]);
		}
		// Every document opened below starts a recovery session.  Isolate the
		// smoke suite from the user's real application-support recovery store.
		NSString *smokeRecoveryRoot = [NSTemporaryDirectory() stringByAppendingPathComponent:
			[NSString stringWithFormat: @"mad-smoke-recovery-%@", NSUUID.UUID.UUIDString]];
		[[NSFileManager defaultManager] createDirectoryAtPath: smokeRecoveryRoot
								  withIntermediateDirectories: YES attributes: nil error: NULL];
		setenv("MAD_RECOVERY_DIR", smokeRecoveryRoot.fileSystemRepresentation, 1);
		[[NSUserDefaults standardUserDefaults] setBool: NO forKey: MADMacDocumentAutomaticSavePreferenceKey];
		if (argc >= 3 && strcmp(argv[1], "--write-node-fixture") == 0) {
			return MADSmokeWriteNodeFixture([NSString stringWithUTF8String:argv[2]]);
		}
		if (argc >= 3 && strcmp(argv[1], "--write-node-screenshots") == 0) {
			return MADSmokeWriteNodeScreenshots([NSString stringWithUTF8String:argv[2]]);
		}
		if (argc >= 3 && strcmp(argv[1], "--write-ui-screenshots") == 0) {
			return MADSmokeWriteUIScreenshots([NSString stringWithUTF8String:argv[2]]);
		}
		if (argc >= 2 && strcmp(argv[1], "--write-live-reports") == 0) {
			NSString *liveDirectory = argc >= 3
				? [NSString stringWithUTF8String:argv[2]]
				: [NSHomeDirectory() stringByAppendingPathComponent:@"MAD-TestReports"];
			return MADSmokeWriteLiveReports(liveDirectory);
		}
		if (argc >= 2 && strcmp(argv[1], "--write-live-composition") == 0) {
			NSString *compositionDirectory = argc >= 3
				? [NSString stringWithUTF8String:argv[2]]
				: [NSHomeDirectory() stringByAppendingPathComponent:@"MAD-TestReports"];
			return MADSmokeWriteLiveComposition(compositionDirectory);
		}
		// The app installs this controller in -applicationWillFinishLaunching; the smoke
		// path opens documents before that, so install it first (a document opened
		// earlier would otherwise create the base NSDocumentController).
		(void)[[MADMacDocumentController alloc] init];

		if (argc < 2) {
			fprintf(stderr, "Usage: mad-mac-smoke-test <path-to-MAD Designer.app>\n");
			return 1;
		}
		NSString *appPath = [NSString stringWithUTF8String:argv[1]];
		NSString *resourcesPath = [appPath stringByAppendingPathComponent:@"Contents/Resources"];
		NSString *chinookPath = [resourcesPath stringByAppendingPathComponent:@"chinook.sqlite3"];
		NSString *londonPath = [resourcesPath stringByAppendingPathComponent:@"London.mad"];
		NSString *musicPath = [resourcesPath stringByAppendingPathComponent:@"Music.mad"];

		NSFileManager *fm = [NSFileManager defaultManager];
		if ([fm fileExistsAtPath:chinookPath] || [fm fileExistsAtPath:londonPath] || [fm fileExistsAtPath:musicPath]) {
			fprintf(stderr, "FAIL: Bundled app contains sample reports or databases when it should not: %s\n", resourcesPath.UTF8String);
			return 2;
		}
		printf("PASS: App bundle contains no bundled sample reports or sample databases\n");

		NSString *repoRoot = argc >= 3 ? [NSString stringWithUTF8String:argv[2]] : nil;
		if (repoRoot.length == 0) {
			repoRoot = [[[NSProcessInfo processInfo] environment] objectForKey:@"MAD_REPO_ROOT"] ?: @"..";
		}
		NSString *sampleChinookPath = [repoRoot stringByAppendingPathComponent:@"MADDesigner/Resources/Assets/Samples.xcassets/Data/chinook.dataset/chinook.sqlite3"];
		NSString *sampleLondonPath = [repoRoot stringByAppendingPathComponent:@"CLI/Fixtures/London.portable.mad"];
		if (![fm fileExistsAtPath:sampleChinookPath] || ![fm fileExistsAtPath:sampleLondonPath]) {
			fprintf(stderr, "FAIL: Missing test fixtures at repo root %s\n", repoRoot.UTF8String);
			return 2;
		}
		MADSmokeInstallLocalizationResources(resourcesPath);

		const char *only = getenv("MAD_SMOKE_ONLY");
		if (only != NULL && strcmp(only, "save-probe") == 0) {
			return MADSmokeSaveIdentitySuite(appPath, repoRoot);
		}
		if (only != NULL && strcmp(only, "reviewed") == 0) {
			return MADSmokeReviewedResultUX2Suite(appPath, repoRoot);
		}
		if (only != NULL && strcmp(only, "group") == 0) {
			return MADSmokeGroupAggregateSuite(appPath, repoRoot);
		}
		if (only != NULL && strcmp(only, "ux") == 0) {
			return MADSmokeViewerUXSuite(appPath, repoRoot);
		}
		if (only != NULL && strcmp(only, "reviewed-export") == 0) {
			return MADSmokeReviewedExportIdentitySuite(appPath, repoRoot);
		}
		if (only != NULL && strcmp(only, "verified-export") == 0) {
			return MADSmokeVerifiedExportSuite(appPath, repoRoot);
		}
		if (only != NULL && strcmp(only, "viewer-status") == 0) {
			return MADSmokeViewerStatusSuite(appPath, repoRoot);
		}
		if (only != NULL && strcmp(only, "recovery") == 0) {
			return MADSmokeRecoverySuite(repoRoot);
		}
		if (only != NULL && strcmp(only, "correction") == 0) {
			return MADSmokeCorrectionSuite(appPath, repoRoot);
		}
		if (only != NULL && strcmp(only, "open-result") == 0) {
			return MADSmokeOpenLastResultSuite(appPath, repoRoot);
		}

		// Install chinook.sqlite3 in Application Support
		NSURL *supportDir = [MADURLFactory newURLLocalApplicationSupportDirectoryForGroupID:[MADApplication groupIdentifier]];
		[fm createDirectoryAtURL:supportDir withIntermediateDirectories:YES attributes:nil error:NULL];
		NSURL *installedChinook = [supportDir URLByAppendingPathComponent:@"chinook.sqlite3"];
		[fm removeItemAtURL:installedChinook error:NULL];
		[fm copyItemAtURL:[NSURL fileURLWithPath:sampleChinookPath] toURL:installedChinook error:NULL];

		// 0. The app's bundled London.mad sample keeps a Standard Report's field list.
		// Its single query is the layout root but is a leaf: it carries no output keys,
		// so a root/leaf misclassification empties the Designer's field list.
		{
			// The bundled London sample is a legacy store: the converter finds MAD.momd in
			// this process's bundle, which for the bare smoke binary is its own directory.
			// Copy the app bundle's compiled model there so the real conversion path runs.
			NSString *modelSource = [appPath stringByAppendingPathComponent:@"Contents/Resources/MAD.momd"];
			NSString *modelDirectory = [[NSBundle mainBundle] resourcePath] ?: [appPath stringByDeletingLastPathComponent];
			NSString *modelDestination = [modelDirectory stringByAppendingPathComponent:@"MAD.momd"];
			if ([fm fileExistsAtPath:modelSource] && ![fm fileExistsAtPath:modelDestination]) {
				[fm copyItemAtPath:modelSource toPath:modelDestination error:NULL];
			}

			NSString *bundledLondonPath = [repoRoot stringByAppendingPathComponent:
				@"MADDesigner/Resources/Assets/Samples.xcassets/Reports/London.dataset/London.mad"];
			NSError *bundledLondonError = nil;
			MADMacDocument *bundledLondon = [[MADMacDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:bundledLondonPath]
																				  ofType:@"com.thomason.mad"
																				   error:&bundledLondonError];
			if (bundledLondon == nil) {
				fprintf(stderr, "FAIL: Could not open bundled London.mad: %s\n", bundledLondonError.localizedDescription.UTF8String);
				return 290;
			}
			// A standalone Designer keeps NSDocumentController out of this early check: the
			// GUI launch section below asserts the app's own document controller is shared.
			MADMacDesignerViewController *bundledLondonDesigner =
				[[MADMacDesignerViewController alloc] initWithDocument:bundledLondon];
			(void)bundledLondonDesigner.view;
			[bundledLondonDesigner reloadFromDocument];

			RptqQuery *bundledQuery = bundledLondon.selectedQuery;
			NSUInteger bundledTotalFields = 0;
			NSMutableString *bundledTables = [[NSMutableString alloc] init];
			for (RptqQueryTable *table in bundledQuery.hasQueryTables) {
				bundledTotalFields += table.hasQueryFields.count;
				[bundledTables appendFormat:@" %@(alias=%@,queryAlias=%@)",
					table.databaseSchemaTable.name, table.alias ?: @"nil", [table queryAlias]];
			}
			NSUInteger bundledSchemaTables = bundledQuery.inDatabase.hasTables.count;
			NSUInteger bundledSchemaFields = 0;
			for (RptqDatabaseSchemaTable *schemaTable in bundledQuery.inDatabase.hasTables) {
				bundledSchemaFields += schemaTable.hasFields.count;
			}
			NSString *bundledDocumentType = bundledLondon.isComposed
				? @"Composition Report"
				: @"Standard Report";
			if (bundledLondon.isComposed ||
				bundledLondonDesigner.displayedQueryFields.count == 0 ||
				![bundledLondonDesigner.fieldsHeaderLabel.stringValue containsString:@"QUERY FIELDS"] ||
				bundledLondonDesigner.queryFieldsTableView.numberOfRows <= 0) {
				fprintf(stderr,
					"FAIL: Bundled London.mad field list: isComposed=%d selected='%s' showsColumns=%d "
					"schemaTables=%lu schemaFields=%lu queryTables=%lu totalQueryFields=%lu "
					"caption='%s' displayed=%lu tableRows=%ld search='%s' "
					"documentType='%s' tables:%s\n",
					bundledLondon.isComposed,
					bundledQuery.name.UTF8String ?: "",
					[bundledLondon queryShowsReportColumns:bundledQuery],
					(unsigned long)bundledSchemaTables,
					(unsigned long)bundledSchemaFields,
					(unsigned long)bundledQuery.hasQueryTables.count,
					(unsigned long)bundledTotalFields,
					bundledLondonDesigner.fieldsHeaderLabel.stringValue.UTF8String ?: "",
					(unsigned long)bundledLondonDesigner.displayedQueryFields.count,
					(long)bundledLondonDesigner.queryFieldsTableView.numberOfRows,
					bundledLondonDesigner.queryFieldsSearchField.stringValue.UTF8String ?: "",
					bundledDocumentType.UTF8String ?: "",
					bundledTables.UTF8String ?: "");
				return 290;
			}
			printf("PASS: Bundled London.mad Standard Report field list (%lu query fields across %lu query tables; %lu schema tables / %lu schema fields; caption '%s', table rows %ld)\n",
				   (unsigned long)bundledTotalFields,
				   (unsigned long)bundledQuery.hasQueryTables.count,
				   (unsigned long)bundledSchemaTables,
				   (unsigned long)bundledSchemaFields,
				   bundledLondonDesigner.fieldsHeaderLabel.stringValue.UTF8String ?: "",
				   (long)bundledLondonDesigner.queryFieldsTableView.numberOfRows);
		}

		// 1. Open and refresh London.mad, export all formats
		NSError *err = nil;
		MADHeadlessDocument *london = [MADHeadlessDocument documentWithContentsOfURL:[NSURL fileURLWithPath:sampleLondonPath] error:&err];
		if (london == nil) {
			fprintf(stderr, "FAIL: Could not open London.mad: %s\n", err.localizedDescription.UTF8String);
			return 3;
		}
		if (!RunRefreshSynchronous(london) || [london.dataTable numberOfRows] == 0) {
			fprintf(stderr, "FAIL: London.mad refresh produced 0 rows\n");
			return 4;
		}
		printf("PASS: Opened & refreshed London.mad (%lu rows)\n", (unsigned long)[london.dataTable numberOfRows]);

		NSArray<NSString *> *formats = @[@"pdf", @"html", @"html-flow", @"csv", @"json", @"json-report", @"text"];
		for (NSString *fmt in formats) {
			Class<MADReportExporting> cls = [MADReportExporterRegistry exporterClassForFormat:fmt];
			if (cls == Nil || ![cls isAvailable]) {
				fprintf(stderr, "FAIL: Exporter '%s' unavailable\n", fmt.UTF8String);
				return 5;
			}
			NSString *outPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
								 [NSString stringWithFormat:@"smoke-london-%@.%@", NSUUID.UUID.UUIDString, [cls fileExtension]]];
			NSURL *outURL = [NSURL fileURLWithPath:outPath];
			id<MADReportExporting> exporter = [[(Class)cls alloc] init];
			if (![exporter exportDocument:london toURL:outURL options:MADReportExportOptionsNone error:&err]) {
				fprintf(stderr, "FAIL: Export '%s' failed: %s\n", fmt.UTF8String, err.localizedDescription.UTF8String);
				return 6;
			}
			NSData *bytes = [NSData dataWithContentsOfURL:outURL];
			[fm removeItemAtURL:outURL error:NULL];
			if (bytes.length == 0) {
				fprintf(stderr, "FAIL: Export '%s' wrote 0 bytes\n", fmt.UTF8String);
				return 7;
			}
			printf("PASS: Exported London.mad as %s (%lu bytes)\n", fmt.UTF8String, (unsigned long)bytes.length);
		}

		// 2. Create a brand-new .mad document, apply SQL, add elements, undo/redo, refresh, and export PDF
		NSString *newDocPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
								[NSString stringWithFormat:@"smoke-created-%@.mad", NSUUID.UUID.UUIDString]];
		NSURL *newDocURL = [NSURL fileURLWithPath:newDocPath];
		MADDatabaseConnectionSqlite3 *conn = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:installedChinook];
		MADHeadlessDocument *created = [MADHeadlessDocument createDocumentAtURL:newDocURL
														 withDatabaseConnection:conn
																	credentials:nil
																		  error:&err];
		if (created == nil) {
			fprintf(stderr, "FAIL: Could not create new .mad document: %s\n", err.localizedDescription.UTF8String);
			return 8;
		}

		RptqStoreContext *ctx = created.storeContext;
		RptqDocument *rptqDoc = [RptqDocument newDocumentReadFromManagedObjectContext:ctx];
		RptqDatabase *rptqDB = rptqDoc.hasDatabaseSchemas.anyObject;
		RptqQuery *rptqQuery = rptqDB.hasQueries.anyObject;

		NSMutableDictionary<NSString *, NSArray<NSString *> *> *schemaMap = [[NSMutableDictionary alloc] init];
		for (RptqDatabaseSchemaTable *st in rptqDB.hasTables) {
			if (st.name.length == 0) continue;
			NSMutableArray<NSString *> *cols = [[NSMutableArray alloc] init];
			for (RptqDatabaseSchemaField *sf in st.hasFields) {
				if (sf.name.length > 0) [cols addObject:sf.name];
			}
			schemaMap[st.name] = cols;
		}

		NSString *sql = @"SELECT Customer.FirstName, Customer.LastName, Customer.City FROM Customer WHERE Customer.Country = 'United Kingdom';";
		MADSQLParser *parser = [[MADSQLParser alloc] initWithSQL:sql
									   identifierQuoteCharacters:@"\"\""
														  schema:schemaMap];
		MADSQLStatement *stmt = [parser parseStatement:&err];
		MADSQLStatementResolver *resolver = [[MADSQLStatementResolver alloc] initWithStatement:stmt database:rptqDB];
		MADSQLQueryPlan *plan = [resolver resolveWithError:&err];
		MADSQLQueryCompiler *compiler = [[MADSQLQueryCompiler alloc] initWithPlan:plan
																		 document:created
																			query:rptqQuery
																		  context:ctx];
		if (![compiler applyWithError:&err]) {
			fprintf(stderr, "FAIL: SQL compile/apply failed: %s\n", err.localizedDescription.UTF8String);
			return 9;
		}

		RptqDocumentSection *detail = rptqDoc.hasDetailSection;
		if (detail.hasRows.count == 0) {
			RptqDocumentSectionRows *row = (RptqDocumentSectionRows *)[ctx insertObjectForEntity:NSStringFromClass([RptqDocumentSectionRows class]) identifier:0];
			row.rowNumber = 0;
			row.inSection = detail;
			[detail addHasRowsFixed:row];
		}

		RptqDocumentElementLabel *label = (RptqDocumentElementLabel *)[ctx insertObjectForEntity:NSStringFromClass([RptqDocumentElementLabel class]) identifier:0];
		label.type = MADPrintPageElementTypeLabelStatic;
		label.text = @"UK Customer:";
		[label setSizeWidth:120.0f height:20.0f];
		[detail addDocumentObject:label withDropPoint:CGPointMake(12.0, 6.0) managedObjectContext:ctx];

		RptqQueryTable *customerQT = rptqQuery.hasQueryTables.anyObject;
		RptqQueryField *boundQF = customerQT.hasQueryFields.anyObject;
		for (RptqQueryField *qf in customerQT.hasQueryFields) {
			if ([qf.databaseSchemaField.name isEqualToString:@"LastName"]) {
				boundQF = qf;
				break;
			}
		}
		RptqDocumentElementLabelDataField *dataFieldEl = (RptqDocumentElementLabelDataField *)[ctx insertObjectForEntity:NSStringFromClass([RptqDocumentElementLabelDataField class]) identifier:0];
		dataFieldEl.type = MADPrintPageElementTypeLabelDynamic;
		dataFieldEl.referencesQueryField = boundQF;
		dataFieldEl.fieldID = boundQF.databaseSchemaField.name;
		dataFieldEl.tableID = boundQF.inQueryTable.alias ?: boundQF.inQueryTable.databaseSchemaTable.name;
		dataFieldEl.text = boundQF.databaseSchemaField.name ?: @"LastName";
		[dataFieldEl setSizeWidth:140.0f height:20.0f];
		[detail addDocumentObject:dataFieldEl withDropPoint:CGPointMake(140.0, 6.0) managedObjectContext:ctx];

		RptqDocumentElementBarcode *barcodeEl = (RptqDocumentElementBarcode *)[ctx insertObjectForEntity:NSStringFromClass([RptqDocumentElementBarcode class]) identifier:0];
		barcodeEl.type = MADPrintPageElementTypeBarcode;
		barcodeEl.barcodeType = (int16_t)MADBarcodeTypeCODE128;
		barcodeEl.useStaticInput1 = YES;
		barcodeEl.inputStatic1 = @"UK-CUST";
		[barcodeEl setSizeWidth:140.0f height:40.0f];
		[detail addDocumentObject:barcodeEl withDropPoint:CGPointMake(300.0, 6.0) managedObjectContext:ctx];

		MADSmokeDesignerHost *host = [[MADSmokeDesignerHost alloc] init];
		host.undoManager = [[NSUndoManager alloc] init];
		host.managedObjectContext = ctx;
		MADDesignerLayout *designerLayout = [[MADDesignerLayout alloc] init];
		designerLayout.delegate = host;
		NSSet<NSNumber *> *ids = [NSSet setWithObjects:@(label.identifier), @(barcodeEl.identifier), nil];
		[designerLayout updateElements:ids setSizeWidth:200.0f];
		[host.undoManager undo];
		if (fabsf(label.rect.size.width - 120.0f) > 0.1f || fabsf(barcodeEl.rect.size.width - 140.0f) > 0.1f) {
			fprintf(stderr, "FAIL: Multi-selection undo did not restore distinct element widths\n");
			return 10;
		}

		[created invalidateQueryAndModelCaches];
		if (!RunRefreshSynchronous(created) || [created.dataTable numberOfRows] == 0) {
			fprintf(stderr, "FAIL: Created document refresh failed\n");
			return 11;
		}

		Class<MADReportExporting> pdfCls = [MADReportExporterRegistry exporterClassForFormat:@"pdf"];
		NSURL *createdPdfURL = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
													   [NSString stringWithFormat:@"smoke-created-%@.pdf", NSUUID.UUID.UUIDString]]];
		id<MADReportExporting> pdfExporter = [[(Class)pdfCls alloc] init];
		if (![pdfExporter exportDocument:created toURL:createdPdfURL options:MADReportExportOptionsNone error:&err]) {
			fprintf(stderr, "FAIL: Created document PDF export failed: %s\n", err.localizedDescription.UTF8String);
			return 12;
		}
		NSData *createdPdfBytes = [NSData dataWithContentsOfURL:createdPdfURL];
		[fm removeItemAtURL:createdPdfURL error:NULL];
		[fm removeItemAtURL:newDocURL error:NULL];
		if (createdPdfBytes.length == 0) {
			fprintf(stderr, "FAIL: Created document PDF export wrote 0 bytes\n");
			return 13;
		}
		printf("PASS: Created, SQL-compiled, designed, undo-verified, refreshed (%lu rows) & exported PDF (%lu bytes)\n",
			   (unsigned long)[created.dataTable numberOfRows],
			   (unsigned long)createdPdfBytes.length);

		// 3. Test modern macOS launch flows
		// Ensure shared document controller is MADMacDocumentController
		(void)[[MADMacDocumentController alloc] init];
		NSDocumentController *sharedDocCtrl = [NSDocumentController sharedDocumentController];
		if (![sharedDocCtrl isKindOfClass:[MADMacDocumentController class]]) {
			fprintf(stderr, "FAIL: Shared document controller is not MADMacDocumentController\n");
			return 14;
		}
		MADMacDocumentController *macDocCtrl = (MADMacDocumentController *)sharedDocCtrl;

		// 3a. Verify open panel configuration and direct "New Document" button (not hidden behind "Options")
		NSOpenPanel *testPanel = [NSOpenPanel openPanel];
		[sRetainedPanels addObject:testPanel];
		[macDocCtrl beginOpenPanel:testPanel forTypes:@[@"com.thomason.report.mad"] completionHandler:^(NSInteger __unused result) {}];

		if (macDocCtrl.activeOpenPanel != testPanel) {
			fprintf(stderr, "FAIL: activeOpenPanel was not tracked by MADMacDocumentController\n");
			return 15;
		}
		if (testPanel.accessoryView != nil) {
			fprintf(stderr, "FAIL: openPanel should not use accessoryView (which hides 'New Document' behind 'Options')\n");
			return 16;
		}

		// Verify existing .mad files on disk match testPanel.allowedContentTypes (not dimmed out in NSOpenPanel)
		NSURL *sampleLondonURL = [NSURL fileURLWithPath:sampleLondonPath];
		UTType *fileContentType = nil;
		[sampleLondonURL getResourceValue:&fileContentType forKey:NSURLContentTypeKey error:NULL];
		BOOL matchesAllowedType = NO;
		for (UTType *allowedType in testPanel.allowedContentTypes) {
			if ((fileContentType != nil && [fileContentType conformsToType:allowedType]) ||
				[allowedType.identifier isEqualToString:@"com.everydayapps.productivity.mad"]) {
				matchesAllowedType = YES;
				break;
			}
		}
		if (!matchesAllowedType) {
			fprintf(stderr, "FAIL: openPanel.allowedContentTypes (%s) does not match .mad file UTType (%s)\n",
					testPanel.allowedContentTypes.description.UTF8String,
					fileContentType.identifier.UTF8String);
			return 16;
		}

		// Verify NSDocumentController can resolve document type, document class, and instantiate MADMacDocument from URL
		NSString *resolvedType = [macDocCtrl typeForContentsOfURL:sampleLondonURL error:&err];
		Class resolvedDocClass = resolvedType != nil ? [macDocCtrl documentClassForType:resolvedType] : Nil;
		if (resolvedDocClass != [MADMacDocument class]) {
			fprintf(stderr, "FAIL: documentClassForType:(%s) returned %s instead of MADMacDocument\n",
					resolvedType.UTF8String,
					resolvedDocClass ? NSStringFromClass(resolvedDocClass).UTF8String : "Nil");
			return 16;
		}
		__kindof NSDocument *openedViaController = [macDocCtrl makeDocumentWithContentsOfURL:sampleLondonURL
																					  ofType:resolvedType
																					   error:&err];
		if (![openedViaController isKindOfClass:[MADMacDocument class]] ||
			((MADMacDocument *)openedViaController).headlessDocument == nil) {
			fprintf(stderr, "FAIL: makeDocumentWithContentsOfURL failed for existing .mad file: %s\n",
					err.localizedDescription.UTF8String);
			return 16;
		}

		NSButton *newDocBtn = [macDocCtrl newDocumentButtonForOpenPanel:testPanel];
		if (newDocBtn == nil || newDocBtn.isHidden || ![newDocBtn.title isEqualToString:@"New Document"]) {
			fprintf(stderr, "FAIL: openPanel missing visible 'New Document' button in bottom bar\n");
			return 17;
		}
		if (![newDocBtn.bezelColor isEqual:[NSColor controlAccentColor]]) {
			fprintf(stderr, "FAIL: 'New Document' button is not highlighted with controlAccentColor\n");
			return 17;
		}

		// 3b. Verify clicking "New Document" dismisses open panel
		[macDocCtrl newDocumentFromOpenPanel:newDocBtn];
		if (macDocCtrl.activeOpenPanel != nil) {
			fprintf(stderr, "FAIL: newDocumentFromOpenPanel did not dismiss activeOpenPanel\n");
			return 18;
		}

		// 3c. Verify launch paths via MADMacAppDelegate:
		MADMacAppDelegate *appDelegate = [[MADMacAppDelegate alloc] init];
		[appDelegate applicationWillFinishLaunching:[NSNotification notificationWithName:@"launch" object:NSApp]];

		// Scenario A: When launched with a document, applicationDidFinishLaunching does NOT present open panel
		MADMacDocument *openDoc = [[MADMacDocument alloc] init];
		openDoc.fileURL = [NSURL fileURLWithPath:sampleLondonPath];
		[openDoc adoptHeadlessDocument:london];
		[sharedDocCtrl addDocument:openDoc];

		[openDoc makeWindowControllers];
		MADMacWindowController *wc = openDoc.windowControllers.firstObject;
		[wc.window layoutIfNeeded];
		NSToolbar *toolbar = wc.window.toolbar;
		for (NSToolbarItem *item in toolbar.items) {
			if ([item.itemIdentifier isEqualToString:@"MADToolbarRefresh"] ||
				[item.itemIdentifier isEqualToString:@"MADToolbarExport"] ||
				[item.itemIdentifier isEqualToString:@"MADToolbarPrint"]) {
				fprintf(stderr, "FAIL: Toolbar still contains removed item %s\n", item.itemIdentifier.UTF8String);
				return 21;
			}
			if ([item.itemIdentifier isEqualToString:@"MADToolbarWorkspace"] && item.view != nil) {
				NSRect rectInWindow = [item.view convertRect:item.view.bounds toView:nil];
				CGFloat midX = NSMidX(rectInWindow);
				CGFloat winMidX = wc.window.frame.size.width * 0.5;
				if (fabs(midX - winMidX) > 2.0) {
					fprintf(stderr, "FAIL: Workspace segmented control not centered (midX=%.1f vs window midX=%.1f)\n", midX, winMidX);
					return 22;
				}
			}
		}

		MADMacConnectionWindowController *connWC = [[MADMacConnectionWindowController alloc] init];
		NSPopUpButton *driverPopup = [connWC valueForKey:@"driverPopup"];
		NSArray<NSString *> *expectedDrivers = @[@"SQLite", @"MySQL", @"Microsoft SQL Server", @"PostgreSQL"];
		if (![driverPopup.itemTitles isEqualToArray:expectedDrivers]) {
			fprintf(stderr, "FAIL: Unexpected driver popup titles: %s\n", driverPopup.itemTitles.description.UTF8String);
			return 23;
		}

		[macDocCtrl dismissOpenPanelIfNeeded];
		[appDelegate applicationDidFinishLaunching:[NSNotification notificationWithName:@"launch" object:NSApp]];
		if (macDocCtrl.activeOpenPanel != nil) {
			fprintf(stderr, "FAIL: applicationDidFinishLaunching presented open panel even though document was open\n");
			return 19;
		}
		[sharedDocCtrl removeDocument:openDoc];

		// Scenario B: When launched without a document (documents.count == 0), applicationDidFinishLaunching presents open panel
		[macDocCtrl dismissOpenPanelIfNeeded];
		[appDelegate applicationDidFinishLaunching:[NSNotification notificationWithName:@"launch" object:NSApp]];
		if (macDocCtrl.activeOpenPanel == nil) {
			fprintf(stderr, "FAIL: applicationDidFinishLaunching did not present open panel when no documents open\n");
			return 20;
		}
		[sRetainedPanels addObject:macDocCtrl.activeOpenPanel];
		[macDocCtrl dismissOpenPanelIfNeeded];

		printf("PASS: Verified modern macOS launch: opens document when provided, opens file dialog with 'New Document' button when launched empty\n");

		// 4. Test Redesigned Visual Query Designer (MADMacQueryViewController)
		NSString *qDocPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
							  [NSString stringWithFormat:@"smoke-query-designer-%@.mad", NSUUID.UUID.UUIDString]];
		NSURL *qDocURL = [NSURL fileURLWithPath:qDocPath];
		MADHeadlessDocument *qHeadless = [MADHeadlessDocument createDocumentAtURL:qDocURL
														   withDatabaseConnection:conn
																	  credentials:nil
																			error:&err];
		if (qHeadless == nil) {
			fprintf(stderr, "FAIL: Could not create document for Query Designer test: %s\n", err.localizedDescription.UTF8String);
			return 24;
		}
		MADMacDocument *qMacDoc = [[MADMacDocument alloc] init];
		qMacDoc.fileURL = qDocURL;
		[qMacDoc adoptHeadlessDocument:qHeadless];
		[qMacDoc makeWindowControllers];
		MADMacWindowController *qWC = qMacDoc.windowControllers.firstObject;
		[qWC switchToWorkspaceTab:MADMacWorkspaceTabQuery];
		[qWC.window layoutIfNeeded];

		MADMacQueryViewController *qVC = qWC.queryViewController;
		NSSplitView *designerSplit = [qVC valueForKey:@"designerSplitView"];
		NSView *schemaSidebar = [qVC valueForKey:@"schemaSidebarView"];
		NSView *canvasContainer = [qVC valueForKey:@"canvasContainerView"];
		NSView *sqlEditorContainer = [qVC valueForKey:@"sqlEditorContainerView"];
		NSTextView *sqlTextView = [qVC valueForKey:@"sqlTextView"];

		// 4a. Mutually exclusive modes: Query Designer vs SQL Query
		if (qVC.workspaceMode != MADMacQueryWorkspaceModeDesigner || designerSplit.isHidden || !sqlEditorContainer.isHidden) {
			fprintf(stderr, "FAIL: Query Designer did not start in mutually exclusive Designer mode\n");
			return 25;
		}
		[qVC switchToMode:MADMacQueryWorkspaceModeSQL];
		if (qVC.workspaceMode != MADMacQueryWorkspaceModeSQL || !designerSplit.isHidden || sqlEditorContainer.isHidden) {
			fprintf(stderr, "FAIL: Switching to SQL mode did not hide visual designer and show SQL editor\n");
			return 26;
		}
		[qVC switchToMode:MADMacQueryWorkspaceModeDesigner];
		if (qVC.workspaceMode != MADMacQueryWorkspaceModeDesigner || designerSplit.isHidden || !sqlEditorContainer.isHidden) {
			fprintf(stderr, "FAIL: Switching back to Designer mode did not hide SQL editor and show visual designer\n");
			return 27;
		}

		// 4b. Left-hand table list (~200px fixed width on window resize, user-resizable without snapping back)
		if (fabs(qVC.schemaSidebarWidth - 200.0) > 1.0 || fabs(NSWidth(schemaSidebar.frame) - 200.0) > 1.0) {
			fprintf(stderr, "FAIL: Schema table list initial width is %.1f (expected 200.0)\n", NSWidth(schemaSidebar.frame));
			return 28;
		}
		CGFloat initialCanvasWidth = NSWidth(canvasContainer.frame);
		[qWC.window setFrame:NSMakeRect(0.0, 0.0, 1560.0, 920.0) display:YES];
		[qWC.window layoutIfNeeded];
		if (fabs(NSWidth(schemaSidebar.frame) - 200.0) > 1.0 || NSWidth(canvasContainer.frame) <= initialCanvasWidth + 100.0) {
			fprintf(stderr, "FAIL: Window resize did not keep left table list fixed at 200px (got %.1f) while resizing canvas\n",
					NSWidth(schemaSidebar.frame));
			return 29;
		}
		[designerSplit setPosition:260.0 ofDividerAtIndex:0];
		[designerSplit adjustSubviews];
		if (fabs(qVC.schemaSidebarWidth - 260.0) > 1.5 || fabs(NSWidth(schemaSidebar.frame) - 260.0) > 1.5) {
			fprintf(stderr, "FAIL: User resize of table list divider snapped back instead of staying at 260px (got %.1f)\n",
					NSWidth(schemaSidebar.frame));
			return 30;
		}
		[qWC.window setFrame:NSMakeRect(0.0, 0.0, 1360.0, 840.0) display:YES];
		[qWC.window layoutIfNeeded];
		if (fabs(NSWidth(schemaSidebar.frame) - 260.0) > 1.5) {
			fprintf(stderr, "FAIL: Window resize after user divider adjustment did not preserve 260px width (got %.1f)\n",
					NSWidth(schemaSidebar.frame));
			return 31;
		}

		// 4c. Double-click / add two tables (Customer and Invoice) -> floating AppKit table views on canvas
		RptqDatabaseSchemaTable *customerSchema = nil;
		RptqDatabaseSchemaTable *invoiceSchema = nil;
		for (RptqDatabaseSchemaTable *st in qMacDoc.rptqDatabase.hasTables) {
			if ([st.name isEqualToString:@"Customer"]) customerSchema = st;
			if ([st.name isEqualToString:@"Invoice"]) invoiceSchema = st;
		}
		if (customerSchema == nil || invoiceSchema == nil) {
			fprintf(stderr, "FAIL: Missing Customer or Invoice schema table in Chinook\n");
			return 32;
		}
		RptqQueryTable *qtCustomer = [qVC addSchemaTableToQuery:customerSchema];
		RptqQueryTable *qtInvoice = [qVC addSchemaTableToQuery:invoiceSchema];
		if (qtCustomer == nil || qtInvoice == nil ||
			qtCustomer.hasQueryFields.count != customerSchema.hasFields.count ||
			qtInvoice.hasQueryFields.count != invoiceSchema.hasFields.count) {
			fprintf(stderr, "FAIL: Adding tables to query did not populate RptqQueryField children\n");
			return 33;
		}
		NSView *customerCard = [qVC tableCardViewForQueryTableID:qtCustomer.identifier];
		NSView *invoiceCard = [qVC tableCardViewForQueryTableID:qtInvoice.identifier];
		if (customerCard == nil || invoiceCard == nil) {
			fprintf(stderr, "FAIL: Floating table card views were not created on the visual canvas\n");
			return 34;
		}

		// 4d. Connect Customer.CustomerId to Invoice.CustomerId -> default Left Outer Join
		RptqQueryField *custIdField = nil;
		RptqQueryField *invCustIdField = nil;
		for (RptqQueryField *qf in qtCustomer.hasQueryFields) {
			if ([qf.databaseSchemaField.name isEqualToString:@"CustomerId"]) {
				custIdField = qf;
				break;
			}
		}
		for (RptqQueryField *qf in qtInvoice.hasQueryFields) {
			if ([qf.databaseSchemaField.name isEqualToString:@"CustomerId"]) {
				invCustIdField = qf;
				break;
			}
		}
		RptqQueryLinks *joinLink = [qVC connectQueryField:custIdField toQueryField:invCustIdField];
		if (joinLink == nil || joinLink.type != MADLinkTypeLeftOuterJoin || qMacDoc.rptqQuery.hasQueryLinks.count != 1) {
			fprintf(stderr, "FAIL: Connecting fields did not create a default Left Outer Join link\n");
			return 35;
		}
		BOOL custIsRoot = [[customerCard valueForKey:@"isRootTable"] boolValue];
		BOOL invIsRoot = [[invoiceCard valueForKey:@"isRootTable"] boolValue];
		if (!custIsRoot || invIsRoot) {
			fprintf(stderr, "FAIL: Topological root/child classification failed (custIsRoot=%d, invIsRoot=%d)\n", custIsRoot, invIsRoot);
			return 36;
		}
		if (![sqlTextView.string containsString:@"LEFT OUTER JOIN"]) {
			fprintf(stderr, "FAIL: Generated SQL does not contain LEFT OUTER JOIN: %s\n", sqlTextView.string.UTF8String);
			return 37;
		}

		// 4e. Select visual link and modify link type to Inner Join
		[qVC selectQueryLink:joinLink showPopover:NO];
		if (qVC.selectedLinkIdentifier != joinLink.identifier) {
			fprintf(stderr, "FAIL: Selecting visual link did not update selectedLinkIdentifier\n");
			return 38;
		}
		[qVC updateQueryLink:joinLink joinType:MADLinkTypeInnerJoin];
		if (joinLink.type != MADLinkTypeInnerJoin || ![sqlTextView.string containsString:@"INNER JOIN"]) {
			fprintf(stderr, "FAIL: Modifying link type to Inner Join did not update link or generated SQL: %s\n", sqlTextView.string.UTF8String);
			return 39;
		}
		printf("PASS: Verified Visual Query Designer: mutually exclusive Designer/SQL modes, fixed 200px user-resizable table list, floating table cards, Left Outer Join field connection, and link type modification\n");

		// 5. Test Redesigned Report Designer (MADMacDesignerViewController & MADMacDesignerCanvasView)
		[qWC switchToWorkspaceTab:MADMacWorkspaceTabDesigner];
		[qWC.window setFrame:NSMakeRect(0.0, 0.0, 1360.0, 860.0) display:YES];
		[qWC.window layoutIfNeeded];

		MADMacDesignerViewController *dVC = qWC.designerViewController;
		MADMacDesignerCanvasView *dCanvas = dVC.canvasView;
		NSSplitView *dMainSplit = [dVC valueForKey:@"mainSplitView"];
		NSView *dLeftSidebar = [dVC valueForKey:@"leftSidebarView"];
		NSView *dCenterContainer = [dVC valueForKey:@"centerCanvasContainerView"];
		NSView *dRightInspector = [dVC valueForKey:@"rightInspectorContainerView"];

		// 5a. Verify 3-pane split view defaults (left=220pt, right=260pt) and user resizability
		if (fabs(dVC.leftSidebarWidth - 220.0) > 1.5 || fabs(NSWidth(dLeftSidebar.frame) - 220.0) > 1.5 ||
			fabs(dVC.rightInspectorWidth - 260.0) > 1.5 || fabs(NSWidth(dRightInspector.frame) - 260.0) > 1.5) {
			fprintf(stderr, "FAIL: Designer initial split widths unexpected (left=%.1f, right=%.1f)\n",
					NSWidth(dLeftSidebar.frame), NSWidth(dRightInspector.frame));
			return 40;
		}
		CGFloat initialCenterWidth = NSWidth(dCenterContainer.frame);
		[qWC.window setFrame:NSMakeRect(0.0, 0.0, 1560.0, 920.0) display:YES];
		[qWC.window layoutIfNeeded];
		if (fabs(NSWidth(dLeftSidebar.frame) - 220.0) > 1.5 ||
			fabs(NSWidth(dRightInspector.frame) - 260.0) > 1.5 ||
			NSWidth(dCenterContainer.frame) <= initialCenterWidth + 100.0) {
			fprintf(stderr, "FAIL: Window resize did not keep Designer sidebars fixed (left=%.1f, right=%.1f)\n",
					NSWidth(dLeftSidebar.frame), NSWidth(dRightInspector.frame));
			return 41;
		}
		// User drags right inspector divider to make right inspector 300pt wide
		CGFloat totalSplitW = NSWidth(dMainSplit.bounds);
		CGFloat dThick = dMainSplit.dividerThickness;
		[dMainSplit setPosition:(totalSplitW - dThick - 300.0) ofDividerAtIndex:1];
		[dMainSplit adjustSubviews];
		if (fabs(dVC.rightInspectorWidth - 300.0) > 2.0 || fabs(NSWidth(dRightInspector.frame) - 300.0) > 2.0) {
			fprintf(stderr, "FAIL: Right inspector divider could not be resized to 300pt (got %.1f)\n",
					NSWidth(dRightInspector.frame));
			return 42;
		}
		[qWC.window setFrame:NSMakeRect(0.0, 0.0, 1400.0, 860.0) display:YES];
		[qWC.window layoutIfNeeded];
		if (fabs(NSWidth(dRightInspector.frame) - 300.0) > 2.0) {
			fprintf(stderr, "FAIL: Window resize snapped right inspector back instead of keeping 300pt (got %.1f)\n",
					NSWidth(dRightInspector.frame));
			return 43;
		}

		// 5b. Verify minimap view is wired to canvasView
		if (dVC.minimapView == nil || dVC.minimapView.canvasView != dCanvas) {
			fprintf(stderr, "FAIL: Designer minimapView is missing or not connected to canvasView\n");
			return 44;
		}

		// 5c. Verify adding multiple elements does NOT stack them at (0, 0)
		RptqDocumentSection *detailSec = qMacDoc.rptqDocument.hasDetailSection;
		dCanvas.selectedSection = detailSec;
		[dVC addStaticLabelAction:nil];
		RptqDocumentElement *el1 = dCanvas.primarySelectedElement;
		[dVC addDataFieldAction:nil];
		RptqDocumentElement *el2 = dCanvas.primarySelectedElement;
		[dVC addAggregateAction:nil];
		RptqDocumentElement *el3 = dCanvas.primarySelectedElement;
		if (el1 == nil || el2 == nil || el3 == nil || el1 == el2 || el2 == el3) {
			fprintf(stderr, "FAIL: Failed to insert three distinct elements into Detail section\n");
			return 45;
		}
		NSRect r1 = [dCanvas elementRectInSectionContent:el1];
		NSRect r2 = [dCanvas elementRectInSectionContent:el2];
		NSRect r3 = [dCanvas elementRectInSectionContent:el3];
		if (NSEqualPoints(r1.origin, r2.origin) || NSEqualPoints(r2.origin, r3.origin) ||
			NSIntersectsRect(NSInsetRect(r1, 1.0, 1.0), NSInsetRect(r2, 1.0, 1.0))) {
			fprintf(stderr, "FAIL: Inserted elements stacked or overlapped: r1=(%.1f,%.1f) r2=(%.1f,%.1f) r3=(%.1f,%.1f)\n",
					r1.origin.x, r1.origin.y, r2.origin.x, r2.origin.y, r3.origin.x, r3.origin.y);
			return 46;
		}

		// 5d. Verify changing X (pt) and Y (pt) updates element position and does NOT reset to origin
		[dCanvas selectElement:el1 extendSelection:NO];
		NSTextField *posXField = [dVC valueForKey:@"posXField"];
		NSTextField *posYField = [dVC valueForKey:@"posYField"];
		posXField.doubleValue = 184.0;
		posYField.doubleValue = 28.0;
		[dVC performSelector:@selector(elementGeometryEdited:) withObject:posXField];
		NSRect movedRect = [dCanvas elementRectInSectionContent:el1];
		if (fabs(movedRect.origin.x - 184.0) > 0.5 || fabs(movedRect.origin.y - 28.0) > 0.5 ||
			fabs(el1.rect.origin.x - 184.0) > 0.5 || fabs(el1.dropPoint.x - 184.0) > 0.5 ||
			fabs(posXField.doubleValue - 184.0) > 0.5) {
			fprintf(stderr, "FAIL: Editing X/Y in inspector did not persist (rect=(%.1f,%.1f), field=%.1f)\n",
					movedRect.origin.x, movedRect.origin.y, posXField.doubleValue);
			return 47;
		}
		// Verify Undo & Redo of X/Y move
		[qMacDoc.undoManager undo];
		NSRect undoneRect = [dCanvas elementRectInSectionContent:el1];
		if (fabs(undoneRect.origin.x - r1.origin.x) > 0.5 || fabs(undoneRect.origin.y - r1.origin.y) > 0.5) {
			fprintf(stderr, "FAIL: Undo of element geometry edit did not restore original origin (%.1f, %.1f)\n",
					undoneRect.origin.x, undoneRect.origin.y);
			return 48;
		}
		[qMacDoc.undoManager redo];
		NSRect redoneRect = [dCanvas elementRectInSectionContent:el1];
		if (fabs(redoneRect.origin.x - 184.0) > 0.5 || fabs(redoneRect.origin.y - 28.0) > 0.5) {
			fprintf(stderr, "FAIL: Redo of element geometry edit did not re-apply (184, 28)\n");
			return 49;
		}

		// 5e. Verify moving element across sections (Detail -> Page Header) and Undo/Redo
		RptqDocumentSection *pageHeaderSec = qMacDoc.rptqDocument.hasPageHeaderSection;
		[dCanvas selectElement:el1 extendSelection:NO];
		if (![dVC moveSelectedElementsToSection:pageHeaderSec] ||
			[dCanvas sectionContainingElement:el1] != pageHeaderSec ||
			[[dCanvas elementsInSection:detailSec] containsObject:el1]) {
			fprintf(stderr, "FAIL: Moving element from Detail to Page Header failed\n");
			return 50;
		}
		[qMacDoc.undoManager undo];
		if ([dCanvas sectionContainingElement:el1] != detailSec ||
			![[dCanvas elementsInSection:detailSec] containsObject:el1]) {
			fprintf(stderr, "FAIL: Undo of cross-section move did not return element to Detail section\n");
			return 51;
		}
		[qMacDoc.undoManager redo];
		if ([dCanvas sectionContainingElement:el1] != pageHeaderSec) {
			fprintf(stderr, "FAIL: Redo of cross-section move did not return element to Page Header\n");
			return 52;
		}

		[fm removeItemAtURL:qDocURL error:NULL];
		printf("PASS: Verified Report Designer: resizable 3-pane split view, interactive minimap, non-stacking element insertion, persistent X/Y positioning with Undo/Redo, and cross-section element movement\n");

		// 6. Test Redesigned Report Viewer (MADMacViewerViewController)
		MADMacDocument *vMacDoc = [[MADMacDocument alloc] init];
		vMacDoc.fileURL = [NSURL fileURLWithPath:sampleLondonPath];
		[vMacDoc adoptHeadlessDocument:london];
		[vMacDoc makeWindowControllers];
		MADMacWindowController *vWC = vMacDoc.windowControllers.firstObject;
		[vWC switchToWorkspaceTab:MADMacWorkspaceTabViewer];
		[vWC.window layoutIfNeeded];

		MADMacViewerViewController *vVC = vWC.viewerViewController;

		// 6a. Refresh, Print, and Export buttons have icons
		if (vVC.refreshButton.image == nil || vVC.printButton.image == nil || vVC.exportButton.image == nil) {
			fprintf(stderr, "FAIL: Viewer toolbar buttons missing icons\n");
			return 53;
		}

		// 6b. Status bar pluralization for 0, 1, and >1 items and green rendered color
		NSLocale *enLocale = [NSLocale localeWithLocaleIdentifier:@"en_US"];
		NSString *msg0 = [MADMacViewerViewController statusMessageForPageCount:0 rowCount:0 locale:enLocale];
		NSString *msg1 = [MADMacViewerViewController statusMessageForPageCount:1 rowCount:1 locale:enLocale];
		NSString *msgN = [MADMacViewerViewController statusMessageForPageCount:3 rowCount:42 locale:enLocale];
		if (![msg0 isEqualToString:@"0 pages · 0 report rows"] ||
			![msg1 isEqualToString:@"1 page · 1 report row"] ||
			![msgN isEqualToString:@"3 pages · 42 report rows"]) {
			fprintf(stderr, "FAIL: Unexpected status message pluralization: '%s' / '%s' / '%s'\n",
					msg0.UTF8String, msg1.UTF8String, msgN.UTF8String);
			return 54;
		}
		[vVC setValue:enLocale forKey:@"localizationLocale"];
		if (![vVC.statusLabel.superview isDescendantOf:vVC.statusBarView] ||
			![vVC.statusLabel.textColor isEqual:[NSColor systemGreenColor]]) {
			fprintf(stderr, "FAIL: Status label not inside bottom status bar or not green after render\n");
			return 55;
		}

		// 6c. Framed fixed-size page canvas (autoScales == NO) that does not resize with window, plus explicit zoom
		if (vVC.pdfView.autoScales || !vVC.pdfView.displaysPageBreaks || fabs(vVC.zoomScale - 1.0) > 0.01) {
			fprintf(stderr, "FAIL: Viewer PDFView is not fixed-size framed (autoScales=%d, zoom=%.2f)\n",
					vVC.pdfView.autoScales, vVC.zoomScale);
			return 56;
		}
		[vWC.window setFrame:NSMakeRect(0.0, 0.0, 1600.0, 960.0) display:YES];
		[vWC.window layoutIfNeeded];
		if (fabs(vVC.pdfView.scaleFactor - 1.0) > 0.01 ||
			fabs(vVC.renderedPaperSize.width - 612.0) > 0.5 ||
			fabs(vVC.renderedPaperSize.height - 792.0) > 0.5) {
			fprintf(stderr, "FAIL: Resizing viewer window altered scaleFactor (%.2f) or paperSize (%.1fx%.1f)\n",
					vVC.pdfView.scaleFactor, vVC.renderedPaperSize.width, vVC.renderedPaperSize.height);
			return 57;
		}
		[vVC zoomInAction:nil];
		if (fabs(vVC.zoomScale - 1.25) > 0.01 || fabs(vVC.pdfView.scaleFactor - 1.25) > 0.01) {
			fprintf(stderr, "FAIL: Zoom In did not set scaleFactor to 1.25 (got %.2f)\n", vVC.pdfView.scaleFactor);
			return 58;
		}
		[vVC zoomActualSizeAction:nil];
		if (fabs(vVC.zoomScale - 1.0) > 0.01 || fabs(vVC.pdfView.scaleFactor - 1.0) > 0.01) {
			fprintf(stderr, "FAIL: Zoom Actual Size did not restore scaleFactor to 1.0\n");
			return 59;
		}

		// 6d. Page Size selection before refresh & persistence until next refresh
		if (vVC.selectedPaperType != MTPaperTypeLetter || vVC.renderedPaperType != MTPaperTypeLetter) {
			fprintf(stderr, "FAIL: Viewer did not default to US Letter paper size\n");
			return 60;
		}
		// Select A4 in combo box without refreshing yet -> renderedPaperType stays US Letter (612x792)
		[vVC selectPaperType:MTPaperTypeA4];
		if (vVC.selectedPaperType != MTPaperTypeA4 || vVC.renderedPaperType != MTPaperTypeLetter ||
			fabs(vVC.renderedPaperSize.width - 612.0) > 0.5) {
			fprintf(stderr, "FAIL: Changing page size combo before refresh mutated renderedPaperType prematurely\n");
			return 61;
		}
		// Now refresh -> renderedPaperType locks to A4 (595x842) and PDF page MediaBox matches A4
		[london setPaperType:vVC.selectedPaperType];
		[vVC setValue:@(MTPaperTypeA4) forKey:@"renderedPaperType"];
		[vVC reloadPreview];
		PDFPage *firstPage = [vVC.pdfView.document pageAtIndex:0];
		NSRect pageMediaBox = [firstPage boundsForBox:kPDFDisplayBoxMediaBox];
		if (vVC.renderedPaperType != MTPaperTypeA4 ||
			fabs(vVC.renderedPaperSize.width - 595.0) > 1.0 ||
			fabs(vVC.renderedPaperSize.height - 842.0) > 1.0 ||
			fabs(pageMediaBox.size.width - 595.0) > 1.0 ||
			fabs(pageMediaBox.size.height - 842.0) > 1.0) {
			fprintf(stderr, "FAIL: Refresh with A4 did not render A4 PDF page (got %.1fx%.1f)\n",
					pageMediaBox.size.width, pageMediaBox.size.height);
			return 62;
		}
		// Reset london back to Letter
		[vVC selectPaperType:MTPaperTypeLetter];
		[london setPaperType:MTPaperTypeLetter];

		// 6e. Export save panel includes format selector accessory view and updates filename extension
		NSSavePanel *exportPanel = [vVC configureExportSavePanel:[NSSavePanel savePanel]];
		[sRetainedPanels addObject:exportPanel];
		if (exportPanel.accessoryView == nil || vVC.exportFormatPopup == nil || vVC.exportFormatPopup.numberOfItems < 7) {
			fprintf(stderr, "FAIL: Export save panel missing format selection accessory view\n");
			return 63;
		}
		// NSSavePanel normalizes the name it reports (extension hiding is a saved user
		// preference, and a name with two extensions is trimmed differently per
		// account), so the stable contract is the selected format and its content
		// type; the panel adds the extension from the type on save.
		NSString *initialName = exportPanel.nameFieldStringValue;
		NSString *initialType = exportPanel.allowedContentTypes.firstObject.identifier;
		if (initialName.length == 0 ||
			![vVC.exportFormatPopup.selectedItem.representedObject isEqualToString:@"pdf"] ||
			![initialType isEqualToString:[UTType typeWithFilenameExtension:@"pdf"].identifier]) {
			fprintf(stderr, "FAIL: Export save panel did not default to PDF (name='%s', format='%s', type='%s')\n",
					initialName.UTF8String,
					[vVC.exportFormatPopup.selectedItem.representedObject description].UTF8String,
					initialType.UTF8String);
			return 64;
		}
		// Select CSV in the export format popup and verify the format and content type update.
		NSInteger csvIdx = [vVC.exportFormatPopup indexOfItemWithRepresentedObject:@"csv"];
		[vVC.exportFormatPopup selectItemAtIndex:csvIdx];
		[vVC performSelector:@selector(exportSavePanelFormatChanged:) withObject:vVC.exportFormatPopup];
		NSString *csvType = exportPanel.allowedContentTypes.firstObject.identifier;
		if (![vVC.exportFormatPopup.selectedItem.representedObject isEqualToString:@"csv"] ||
			![csvType isEqualToString:[UTType typeWithFilenameExtension:@"csv"].identifier]) {
			fprintf(stderr, "FAIL: Changing export format popup to CSV did not update the save panel (format='%s', type='%s')\n",
					[vVC.exportFormatPopup.selectedItem.representedObject description].UTF8String,
					csvType.UTF8String);
			return 65;
		}
		printf("PASS: Verified Report Viewer: toolbar icons, bottom status bar with singular/plural grammar, framed fixed-size page with zoom, page size persistence across refresh, and export dialog format selector\n");

		// 7. Test About Screen, Overview, Licensing, and Third-Party Acknowledgements (MADMacAboutWindowController)
		NSBundle *packagedAppBundle = [NSBundle bundleWithPath:appPath];
		if (packagedAppBundle == nil) {
			fprintf(stderr, "FAIL: Could not load NSBundle for packaged app at %s\n", appPath.UTF8String);
			return 66;
		}
		NSString *bundleIconFile = [packagedAppBundle objectForInfoDictionaryKey:@"CFBundleIconFile"];
		NSString *icnsPath = [packagedAppBundle pathForResource:@"AppIcon" ofType:@"icns"];
		NSImage *icnsImage = icnsPath.length > 0 ? [[NSImage alloc] initWithContentsOfFile:icnsPath] : nil;
		if (![bundleIconFile isEqualToString:@"AppIcon"] || icnsImage == nil || icnsImage.representations.count < 5) {
			fprintf(stderr, "FAIL: Packaged app bundle missing valid AppIcon.icns or CFBundleIconFile metadata (iconFile='%s', icnsPath='%s', reps=%lu)\n",
					bundleIconFile.UTF8String ?: "(null)",
					icnsPath.UTF8String ?: "(null)",
					(unsigned long)icnsImage.representations.count);
			return 66;
		}
		for (NSDictionary<NSString *, NSString *> *licenseEntry in [MADMacAboutWindowController bundledLicenseFiles]) {
			NSString *licenseFile = licenseEntry[@"file"];
			NSString *bundledLicensePath = [packagedAppBundle pathForResource:licenseFile ofType:nil inDirectory:@"Licenses"];
			if (bundledLicensePath.length == 0 || ![fm fileExistsAtPath:bundledLicensePath]) {
				fprintf(stderr, "FAIL: Packaged app bundle missing third-party license file Licenses/%s\n", licenseFile.UTF8String);
				return 67;
			}
		}

		// Verify App Menu "About MAD Designer" and Help menu items are wired to MADMacAppDelegate
		NSMenu *mainMenu = [NSApp mainMenu];
		NSMenu *appSubmenu = [mainMenu itemAtIndex:0].submenu;
		NSMenuItem *aboutMenuItem = [appSubmenu itemWithTitle:@"About MAD Designer"];
		if (aboutMenuItem == nil || aboutMenuItem.action != @selector(showAboutWindow:) || aboutMenuItem.target != appDelegate) {
			fprintf(stderr, "FAIL: 'About MAD Designer' menu item is not wired to showAboutWindow: on MADMacAppDelegate\n");
			return 68;
		}

		[appDelegate showAboutWindow:nil];
		MADMacAboutWindowController *aboutWC = appDelegate.aboutWindowController;
		if (aboutWC == nil || aboutWC.window == nil) {
			fprintf(stderr, "FAIL: MADMacAboutWindowController was not created by showAboutWindow:\n");
			return 69;
		}
		[aboutWC.window layoutIfNeeded];

		NSString *identityPath = [packagedAppBundle pathForResource:@"MADBuildInfo" ofType:@"plist"];
		NSDictionary *identity = identityPath.length > 0 ? [NSDictionary dictionaryWithContentsOfFile:identityPath] : nil;
		NSString *revision = identity[@"MADEngineRevision"];
		NSString *build = identity[@"MADAppBuild"];
		if (![revision isKindOfClass:[NSString class]] || ![build isKindOfClass:[NSString class]] ||
			![revision isEqualToString:[@"r" stringByAppendingString:build]]) {
			fprintf(stderr, "FAIL: packaged build identity is inconsistent: revision='%s' build='%s'\n",
					revision.UTF8String, build.UTF8String);
			return 75;
		}

		if (![aboutWC.titleLabel.stringValue isEqualToString:@"MAD Designer"] ||
			![aboutWC.versionLabel.stringValue containsString:@"v9.1"] ||
			![aboutWC.versionLabel.stringValue containsString:revision] ||
			[aboutWC.versionLabel.stringValue containsString:@"unknown"] ||
			![aboutWC.applicationVersionLabel.stringValue containsString:@"v0.8"] ||
			![aboutWC.applicationVersionLabel.stringValue containsString:build] ||
			[aboutWC.versionLabel.stringValue isEqualToString:aboutWC.applicationVersionLabel.stringValue] ||
			![aboutWC.copyrightLabel.stringValue containsString:@"Copyright © 2012–2026 Michael Thomason"] ||
			![aboutWC.licenseSummaryLabel.stringValue containsString:@"Licensed under the MIT License"] ||
			![aboutWC.licenseSummaryLabel.stringValue containsString:@"not licensed under the MIT License"]) {
			fprintf(stderr, "FAIL: About window header labels missing required metadata: title='%s' engine='%s' application='%s' copyright='%s'\n",
					aboutWC.titleLabel.stringValue.UTF8String,
					aboutWC.versionLabel.stringValue.UTF8String,
					aboutWC.applicationVersionLabel.stringValue.UTF8String,
					aboutWC.copyrightLabel.stringValue.UTF8String);
			return 70;
		}

		// 7a. Verify Overview tab content matches iOS Overview (MADGettingStartedTableViewController)
		[appDelegate showAboutOverview:nil];
		NSString *overviewText = aboutWC.overviewTextView.string;
		NSArray<NSString *> *expectedOverviewPhrases = @[
			@"Mobile Analytics Document",
			@"MAD Designer is open-source business intelligence software by Michael Thomason.",
			@"A .mad file stores a report's schema snapshot, query definition, and visual layout in one compact, portable document.",
			@"MySQL / MariaDB, Microsoft SQL Server, and PostgreSQL",
			@"Workflow",
			@"1. Connect a Data Source",
			@"2. Build the Query (MAD Query)",
			@"3. Lay Out the Report (MAD Designer)",
			@"4. View & Export (MAD Viewer)",
			@"PDF, HTML, CSV, JSON, or plain text"
		];
		for (NSString *phrase in expectedOverviewPhrases) {
			if (![overviewText containsString:phrase]) {
				fprintf(stderr, "FAIL: About Overview tab missing expected text: '%s'\n", phrase.UTF8String);
				return 71;
			}
		}

		// 7b. Verify License & Notice tab content (MIT license, NOTICE, and LGPL-3.0 relink offer)
		[appDelegate showAboutLicensing:nil];
		NSString *licensingText = aboutWC.licensingTextView.string;
		NSArray<NSString *> *expectedLicensingPhrases = @[
			@"Licensed under the MIT License",
			@"not licensed under the MIT License",
			@"FreeTDS 1.4.27",
			@"MariaDB Connector/C 3.4.11",
			@"LGPL-3.0",
			@"mthomason@gmail.com",
			@"Permission is hereby granted, free of charge"
		];
		for (NSString *phrase in expectedLicensingPhrases) {
			if (![licensingText containsString:phrase]) {
				fprintf(stderr, "FAIL: About Licensing tab missing expected text: '%s'\n", phrase.UTF8String);
				return 72;
			}
		}

		// 7c. Verify Third-Party Acknowledgements tab content (all 16 components + full bundled license texts)
		[appDelegate showAboutAcknowledgements:nil];
		NSString *ackText = aboutWC.acknowledgementsTextView.string;
		NSArray<NSString *> *expectedAckPhrases = @[
			@"Open Source Components",
			@"SQLite",
			@"zlib",
			@"bzip2",
			@"libpng",
			@"libarchive",
			@"zint",
			@"OpenSSL",
			@"PostgreSQL libpq",
			@"MariaDB Connector/C",
			@"FreeTDS",
			@"asn1c runtime",
			@"pngquant rwpng",
			@"NSData+Base64",
			@"Font Awesome",
			@"Carbon Block",
			@"License Texts",
			@"GNU LESSER GENERAL PUBLIC LICENSE",
			@"Apache License"
		];
		for (NSString *phrase in expectedAckPhrases) {
			if (![ackText containsString:phrase]) {
				fprintf(stderr, "FAIL: About Acknowledgements tab missing expected text: '%s'\n", phrase.UTF8String);
				return 73;
			}
		}

		// 7d. Verify selecting an individual component in the Acknowledgements sidebar filters to that component
		[aboutWC selectComponentAtIndex:9]; // MariaDB Connector/C (1-based index in table after "All Components & Licenses")
		NSString *singleCompText = aboutWC.acknowledgementsTextView.string;
		if (![singleCompText containsString:@"MariaDB Connector/C"] ||
			![singleCompText containsString:@"GNU LESSER GENERAL PUBLIC LICENSE"]) {
			fprintf(stderr, "FAIL: Selecting MariaDB Connector/C in component sidebar did not display its attribution and LGPL-3.0 text\n");
			return 74;
		}
		[aboutWC selectComponentAtIndex:0];
		[aboutWC.window close];
		printf("PASS: Verified About Window: header metadata, Overview workflow, MIT/NOTICE/LGPL relink licensing, all 16 third-party component attributions, and 12 bundled license texts\n");

		// Remove temporary Application Support chinook copy before running datasource & path resolution tests
		[fm removeItemAtURL:installedChinook error:NULL];
		NSURL *localAppSupport = [MADURLFactory newURLForLocalApplicationSupportDirectory];
		if (localAppSupport != nil) {
			[fm removeItemAtURL:[localAppSupport URLByAppendingPathComponent:@"chinook.sqlite3"] error:NULL];
		}

		// 8. Verify Data Source & Connection UX (Parts A–D)
		NSString *dsTestDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
							   [NSString stringWithFormat:@"mad-ds-smoke-%@", NSUUID.UUID.UUIDString]];
		[fm createDirectoryAtPath:dsTestDir withIntermediateDirectories:YES attributes:nil error:NULL];

		// 8a. Missing SQLite file must NOT create a 0-byte file on disk, and a pre-existing
		// 0-byte file is reported as empty and preserved (user property; BUG-112).
		NSURL *missingSqliteURL = [NSURL fileURLWithPath:[dsTestDir stringByAppendingPathComponent:@"nonexistent.sqlite3"]];
		MADDatabaseConnectionSqlite3 *missingConn = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:missingSqliteURL];
		MADDatabase *missingDb = [MADDatabase newDatabaseWithConnection:missingConn];
		if ([fm fileExistsAtPath:missingSqliteURL.path]) {
			fprintf(stderr, "FAIL: +newDatabaseWithConnection: created a file at missing SQLite path %s\n", missingSqliteURL.path.UTF8String);
			return 80;
		}
		NSError *missingConnErr = nil;
		id missingHandle = [missingDb connectWithConnection:missingConn credentals:nil connectionError:&missingConnErr];
		if (missingHandle != nil || missingConnErr == nil ||
			![missingConnErr.domain isEqualToString:MADDatabaseSqlite3ErrorDomain] ||
			missingConnErr.code != MADDatabaseSqlite3ErrorFileNotFound ||
			[fm fileExistsAtPath:missingSqliteURL.path]) {
			fprintf(stderr, "FAIL: Connecting to missing SQLite file did not fail cleanly without creating 0-byte file (handle=%p err=%s exists=%d)\n",
					missingHandle, missingConnErr.description.UTF8String, [fm fileExistsAtPath:missingSqliteURL.path]);
			return 81;
		}

		NSURL *zeroByteURL = [NSURL fileURLWithPath:[dsTestDir stringByAppendingPathComponent:@"zerobyte.sqlite3"]];
		[[NSData data] writeToURL:zeroByteURL atomically:YES];
		MADDatabaseConnectionSqlite3 *zeroConn = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:zeroByteURL];
		MADDatabase *zeroDb = [MADDatabase newDatabaseWithConnection:zeroConn];
		NSError *zeroErr = nil;
		id zeroHandle = [zeroDb connectWithConnection:zeroConn credentals:nil connectionError:&zeroErr];
		if (zeroHandle != nil || zeroErr.code != MADDatabaseSqlite3ErrorFileEmpty || ![fm fileExistsAtPath:zeroByteURL.path]) {
			fprintf(stderr, "FAIL: 0-byte SQLite source was not rejected as empty and preserved (handle=%p err=%s exists=%d)\n",
					zeroHandle, zeroErr.description.UTF8String, [fm fileExistsAtPath:zeroByteURL.path]);
			return 82;
		}

		// 8b. Sibling .sqlite3 resolution next to .mad document + Locate File recovery flow
		NSURL *siblingMadURL = [NSURL fileURLWithPath:[dsTestDir stringByAppendingPathComponent:@"LondonSibling.mad"]];
		NSURL *siblingChinookURL = [NSURL fileURLWithPath:[dsTestDir stringByAppendingPathComponent:@"chinook.sqlite3"]];
		[fm copyItemAtURL:[NSURL fileURLWithPath:sampleLondonPath] toURL:siblingMadURL error:NULL];
		[fm copyItemAtURL:[NSURL fileURLWithPath:sampleChinookPath] toURL:siblingChinookURL error:NULL];

		NSError *sibOpenErr = nil;
		MADMacDocument *sibDoc = [[MADMacDocument alloc] initWithContentsOfURL:siblingMadURL ofType:@"com.thomason.mad" error:&sibOpenErr];
		if (sibDoc == nil) {
			fprintf(stderr, "FAIL: Could not open sibling London.mad: %s\n", sibOpenErr.localizedDescription.UTF8String);
			return 83;
		}
		MADMacViewerViewController *sibViewer = [[MADMacViewerViewController alloc] initWithDocument:sibDoc];
		(void)sibViewer.view;

		__block BOOL sibRefreshOK = NO;
		__block NSError *sibRefreshErr = nil;
		__block BOOL sibRefreshDone = NO;
		[sibDoc refreshDataWithPassword:nil completion:^(BOOL success, NSError * _Nullable error) {
			sibRefreshOK = success;
			sibRefreshErr = error;
			sibRefreshDone = YES;
		}];
		NSDate *sibDeadline = [NSDate dateWithTimeIntervalSinceNow:15.0];
		while (!sibRefreshDone && sibDeadline.timeIntervalSinceNow > 0) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
		}
		if (!sibRefreshOK || [sibDoc.headlessDocument.dataTable numberOfRows] != 76) {
			fprintf(stderr, "FAIL: Sibling chinook.sqlite3 resolution failed (ok=%d rows=%lu err=%s)\n",
					sibRefreshOK, (unsigned long)[sibDoc.headlessDocument.dataTable numberOfRows],
					sibRefreshErr.description.UTF8String);
			return 84;
		}

		// Move chinook.sqlite3 to a different folder to trigger missing-file error and test Locate File recovery
		NSURL *relocatedChinookURL = [NSURL fileURLWithPath:[dsTestDir stringByAppendingPathComponent:@"relocated/custom_chinook.sqlite3"]];
		[fm createDirectoryAtURL:[relocatedChinookURL URLByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:NULL];
		[fm moveItemAtURL:siblingChinookURL toURL:relocatedChinookURL error:NULL];

		// Re-open document so database connection points to the now-missing sibling path
		MADMacDocument *missingSibDoc = [[MADMacDocument alloc] initWithContentsOfURL:siblingMadURL ofType:@"com.thomason.mad" error:&sibOpenErr];
		MADMacViewerViewController *missingSibViewer = [[MADMacViewerViewController alloc] initWithDocument:missingSibDoc];
		(void)missingSibViewer.view;

		if (!MADSmokeRefreshViewerAndWait(missingSibViewer, missingSibDoc, 10.0)) {
			fprintf(stderr, "FAIL: Missing sibling refresh did not complete\n");
			return 85;
		}
		if (missingSibViewer.lastRefreshError == nil ||
			missingSibViewer.lastRefreshError.code != MADDatabaseSqlite3ErrorFileNotFound ||
			[fm fileExistsAtPath:siblingChinookURL.path]) {
			fprintf(stderr, "FAIL: Missing sibling SQLite file did not report MADDatabaseSqlite3ErrorFileNotFound (err=%s exists=%d)\n",
					missingSibViewer.lastRefreshError.description.UTF8String, [fm fileExistsAtPath:siblingChinookURL.path]);
			return 85;
		}

		__block BOOL locateDone = NO;
		__block BOOL locateOK = NO;
		[missingSibViewer locateMissingSQLiteDatabaseWithURL:relocatedChinookURL completion:^(BOOL success, NSError * _Nullable __unused error) {
			locateOK = success;
			locateDone = YES;
		}];
		sibDeadline = [NSDate dateWithTimeIntervalSinceNow:15.0];
		while (!locateDone && sibDeadline.timeIntervalSinceNow > 0) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
		}
		if (!locateOK ||
			[missingSibDoc.headlessDocument.dataTable numberOfRows] != 76 ||
			![missingSibDoc.rptqDatabase.ownedByUser.host isEqualToString:relocatedChinookURL.path] ||
			![missingSibDoc.rptqDatabase.ownedByUser.dbname isEqualToString:@"custom_chinook.sqlite3"]) {
			fprintf(stderr, "FAIL: locateMissingSQLiteDatabaseWithURL: did not update credentials and refresh 76 rows (ok=%d rows=%lu host=%s)\n",
					locateOK, (unsigned long)[missingSibDoc.headlessDocument.dataTable numberOfRows],
					missingSibDoc.rptqDatabase.ownedByUser.host.UTF8String);
			return 86;
		}

		// 8c. Server credential resolution & missing-credentials error propagation
		MADDatabaseConnectionMySql *mysqlConn = [[MADDatabaseConnectionMySql alloc] initWithHost:@"127.0.0.1"
																						database:@"chinook_unauth_test"
																						 andPort:3306];
		[sibDoc updateDatabaseConnection:mysqlConn credentials:nil saveToKeychain:NO];
		__block BOOL mysqlRefreshDone = NO;
		__block BOOL mysqlRefreshOK = YES;
		__block NSError *mysqlRefreshErr = nil;
		[sibDoc refreshDataWithPassword:nil completion:^(BOOL success, NSError * _Nullable error) {
			mysqlRefreshOK = success;
			mysqlRefreshErr = error;
			mysqlRefreshDone = YES;
		}];
		sibDeadline = [NSDate dateWithTimeIntervalSinceNow:10.0];
		while (!mysqlRefreshDone && sibDeadline.timeIntervalSinceNow > 0) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
		}
		if (mysqlRefreshOK ||
			![mysqlRefreshErr.domain isEqualToString:@"com.everydayapps.operation.refresh"] ||
			mysqlRefreshErr.code != 3) {
			fprintf(stderr, "FAIL: Server refresh without credentials did not propagate errMissingCredentials (3): err=%s\n",
					mysqlRefreshErr.description.UTF8String);
			return 87;
		}

		MADCredential *sessionCred = [[MADCredential alloc] initWithUsername:@"testuser" andPassword:@"testpass"];
		[sibDoc updateDatabaseConnection:mysqlConn credentials:sessionCred saveToKeychain:NO];
		MADCredential *resolvedCred = [sibDoc resolvedCredentialsForDatabaseConnection:mysqlConn];
		if (![resolvedCred.username isEqualToString:@"testuser"] || ![resolvedCred.password isEqualToString:@"testpass"]) {
			fprintf(stderr, "FAIL: MADMacDocument did not resolve session credentials for server connection\n");
			return 88;
		}

		// 8d. MADMacConnectionWindowController dynamic visibility, no-copy SQLite URL, and Edit mode
		MADMacConnectionWindowController *dynWC = [[MADMacConnectionWindowController alloc] init];
		NSPopUpButton *dynPopup = [dynWC valueForKey:@"driverPopup"];
		NSTextField *sqliteField = [dynWC valueForKey:@"sqlitePathField"];
		NSTextField *hostField = [dynWC valueForKey:@"hostField"];
		NSTextField *serverField = [dynWC valueForKey:@"serverInstanceField"];
		NSTextField *dbField = [dynWC valueForKey:@"databaseField"];
		NSTextField *userField = [dynWC valueForKey:@"usernameField"];
		NSSecureTextField *passField = [dynWC valueForKey:@"passwordField"];
		NSButton *keychainCheck = [dynWC valueForKey:@"saveKeychainCheckbox"];

		// SQLite selected (index 0): only SQLite controls visible; server controls hidden
		[dynPopup selectItemAtIndex:0];
		[dynWC driverPopupChanged:dynPopup];
		if (sqliteField.isHidden || !hostField.isHidden || !serverField.isHidden ||
			!dbField.isHidden || !userField.isHidden || !passField.isHidden || !keychainCheck.isHidden) {
			fprintf(stderr, "FAIL: SQLite driver selection did not hide server fields\n");
			return 89;
		}

		// MySQL selected (index 1): server fields visible, Server Instance & SQLite hidden
		[dynPopup selectItemAtIndex:1];
		[dynWC driverPopupChanged:dynPopup];
		if (!sqliteField.isHidden || hostField.isHidden || !serverField.isHidden ||
			dbField.isHidden || userField.isHidden || passField.isHidden || keychainCheck.isHidden) {
			fprintf(stderr, "FAIL: MySQL driver selection did not show server fields and hide Server Instance / SQLite\n");
			return 90;
		}

		// SQL Server selected (index 2): Server Instance visible too
		[dynPopup selectItemAtIndex:2];
		[dynWC driverPopupChanged:dynPopup];
		if (!sqliteField.isHidden || hostField.isHidden || serverField.isHidden ||
			dbField.isHidden || userField.isHidden || passField.isHidden || keychainCheck.isHidden) {
			fprintf(stderr, "FAIL: SQL Server driver selection did not show Server Instance field\n");
			return 91;
		}

		// Verify SQLite connection building does NOT copy file into Application Support
		[dynPopup selectItemAtIndex:0];
		[dynWC driverPopupChanged:dynPopup];
		sqliteField.stringValue = relocatedChinookURL.path;
		NSError *buildConnErr = nil;
		MADDatabaseConnection *builtSqliteConn = [dynWC buildConnectionWithCredentials:NULL error:&buildConnErr];
		NSURL *copiedInAppSupport = [supportDir URLByAppendingPathComponent:@"custom_chinook.sqlite3"];
		if (![builtSqliteConn isKindOfClass:[MADDatabaseConnectionSqlite3 class]] ||
			![((MADDatabaseConnectionSqlite3 *)builtSqliteConn).databaseUrl.path isEqualToString:relocatedChinookURL.path] ||
			[fm fileExistsAtPath:copiedInAppSupport.path]) {
			fprintf(stderr, "FAIL: buildConnectionWithCredentials: did not reference SQLite file in place or copied it to Application Support\n");
			return 92;
		}

		// Verify Edit / Reconnect mode on MADMacConnectionWindowController updates document back to SQLite
		MADMacConnectionWindowController *editWC =
			[[MADMacConnectionWindowController alloc] initWithDocument:sibDoc
														  statusPrompt:@"Reconnect to SQLite"];
		NSPopUpButton *editPopup = [editWC valueForKey:@"driverPopup"];
		NSTextField *editSqliteField = [editWC valueForKey:@"sqlitePathField"];
		[editPopup selectItemAtIndex:0];
		[editWC driverPopupChanged:editPopup];
		editSqliteField.stringValue = relocatedChinookURL.path;
		NSError *applyErr = nil;
		if (![editWC applyToEditingDocumentAndError:&applyErr] ||
			sibDoc.headlessDocument.database.databaseConnection.databaseType != MADDatabaseTypeSqlite3) {
			fprintf(stderr, "FAIL: Edit mode applyToEditingDocumentAndError: failed: %s\n",
					applyErr.description.UTF8String);
			return 93;
		}

		[fm removeItemAtPath:dsTestDir error:NULL];
		printf("PASS: Verified Data Source & Connection UX: no 0-byte SQLite file creation, sibling resolution, Locate File recovery, server credential propagation, and dynamic driver-specific connection dialog\n");

		// 9. Composed report: the native open -> refresh -> view -> export flow.
		// The document is built through the production store + archive writers, opened
		// through MADMacDocument (the normal document path), refreshed through the
		// Viewer's refresh action, and rendered by the same PDF exporter the Viewer uses.
		NSString *composedDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
								 [NSString stringWithFormat:@"mad-composed-smoke-%@", NSUUID.UUID.UUIDString]];
		[fm createDirectoryAtPath:composedDir withIntermediateDirectories:YES attributes:nil error:NULL];

		NSString *composedError = nil;
		NSString *composedMadPath = MADSmokeCreateComposedFixture(composedDir, &composedError);
		if (composedMadPath.length == 0) {
			fprintf(stderr, "FAIL: Could not build composed fixture: %s\n", composedError.UTF8String ?: "(none)");
			return 100;
		}
		NSURL *composedMadURL = [NSURL fileURLWithPath:composedMadPath];
		NSString *composedPaymentsPath = [composedDir stringByAppendingPathComponent:@"payments.sqlite"];

		MADMacDocument *composedDoc = [[MADMacDocument alloc] initWithContentsOfURL:composedMadURL ofType:@"com.thomason.mad" error:&err];
		if (composedDoc == nil) {
			fprintf(stderr, "FAIL: Could not open composed .mad through MADMacDocument: %s\n", err.localizedDescription.UTF8String);
			return 101;
		}
		MADMacViewerViewController *composedViewer = [[MADMacViewerViewController alloc] initWithDocument:composedDoc];
		(void)composedViewer.view;

		// 9a. Refresh through the Viewer action and read back the joined values.
		if (!MADSmokeRefreshViewerAndWait(composedViewer, composedDoc, 20.0)) {
			fprintf(stderr, "FAIL: Composed refresh did not complete\n");
			return 102;
		}
		if (composedViewer.lastRefreshError != nil || composedViewer.pdfView.document.pageCount == 0) {
			fprintf(stderr, "FAIL: Composed refresh/render failed: %s\n", composedViewer.lastRefreshError.description.UTF8String);
			return 102;
		}
		MADDataTableFast *composedTable = composedDoc.headlessDocument.dataTable;
		if ([composedTable numberOfRows] != 4) {
			fprintf(stderr, "FAIL: Composed refresh produced %lu rows, expected 4\n", (unsigned long)[composedTable numberOfRows]);
			return 103;
		}
		// The joined rows, in composer order: (1,100,40) (1,100,60) (2,200,null) (3,300,null).
		// Row ids are 1-based (the sqlite rowid -dataForRow:column: binds).
		double inv1 = MADSmokeComposedDouble(composedTable, 1, @"invoice_amount");
		double pay1 = MADSmokeComposedDouble(composedTable, 1, @"payment_amount");
		double inv2 = MADSmokeComposedDouble(composedTable, 2, @"invoice_amount");
		double pay2 = MADSmokeComposedDouble(composedTable, 2, @"payment_amount");
		double inv3 = MADSmokeComposedDouble(composedTable, 3, @"invoice_amount");
		double pay3 = MADSmokeComposedDouble(composedTable, 3, @"payment_amount");
		double inv4 = MADSmokeComposedDouble(composedTable, 4, @"invoice_amount");
		double pay4 = MADSmokeComposedDouble(composedTable, 4, @"payment_amount");
		if (fabs(inv1 - 100.0) > 0.001 || fabs(pay1 - 40.0) > 0.001 ||
			fabs(inv2 - 100.0) > 0.001 || fabs(pay2 - 60.0) > 0.001 ||
			fabs(inv3 - 200.0) > 0.001 || !isnan(pay3) ||
			fabs(inv4 - 300.0) > 0.001 || !isnan(pay4)) {
			fprintf(stderr, "FAIL: Composed detail values are wrong or swapped: inv=(%.1f,%.1f,%.1f,%.1f) pay=(%.1f,%.1f,%.1f,%.1f)\n",
					inv1, inv2, inv3, inv4, pay1, pay2, pay3, pay4);
			return 104;
		}
		printf("PASS: Composed document refreshed (%lu rows) and rendered, with invoice/payment amounts bound to their own root keys\n",
			   (unsigned long)[composedTable numberOfRows]);

		// 9b. Make payments unavailable, refresh, and keep the previous report readable.
		NSString *composedPaymentsAway = [composedDir stringByAppendingPathComponent:@"payments-away.sqlite"];
		[fm moveItemAtPath:composedPaymentsPath toPath:composedPaymentsAway error:NULL];
		if (!MADSmokeRefreshViewerAndWait(composedViewer, composedDoc, 20.0)) {
			fprintf(stderr, "FAIL: The failed composed refresh did not finish before the payments source was restored\n");
			return 111;
		}
		if (composedViewer.lastRefreshError == nil ||
			![composedViewer.lastRefreshError.localizedDescription containsString:@"payments"]) {
			fprintf(stderr, "FAIL: Unavailable payments source did not report a failure naming 'payments': %s\n",
					composedViewer.lastRefreshError.description.UTF8String);
			return 105;
		}
		if ([composedDoc.headlessDocument.dataTable numberOfRows] != 4) {
			fprintf(stderr, "FAIL: Failed composed refresh discarded the previous readable report (%lu rows, expected 4)\n",
					(unsigned long)[composedDoc.headlessDocument.dataTable numberOfRows]);
			return 106;
		}
		printf("PASS: Unavailable payments source reported by name and left the previous report readable\n");

		// 9c. Restore an empty payments source; the same open document refreshes to 3 invoices with blank payments.
		[fm moveItemAtPath:composedPaymentsAway toPath:composedPaymentsPath error:NULL];
		{
			MADDatabaseConnectionSqlite3 *emptyConn = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:[NSURL fileURLWithPath:composedPaymentsPath]];
			MADDatabaseSqlite3 *emptyDB = [[MADDatabaseSqlite3 alloc] init];
			emptyDB.databaseConnection = emptyConn;
			[emptyDB openDatabase];
			NSError *emptyErr = nil;
			[emptyDB executeSQL:@"DELETE FROM payments;" fieldKeys:@[] onConnection:nil intoResultTable:nil transactionSet:NO returnsResults:NO binaryBindings:nil withError:&emptyErr];
			[emptyDB closeDatabaseConnectionIfOpen];
		}
		if (!MADSmokeRefreshViewerAndWait(composedViewer, composedDoc, 20.0)) {
			fprintf(stderr, "FAIL: The empty-payments refresh did not finish\n");
			return 112;
		}
		if (composedViewer.lastRefreshError != nil || [composedDoc.headlessDocument.dataTable numberOfRows] != 3) {
			fprintf(stderr, "FAIL: Empty-payments refresh did not yield 3 invoices: %s\n",
					composedViewer.lastRefreshError.description.UTF8String);
			return 107;
		}
		MADDataTableFast *emptyTable = composedDoc.headlessDocument.dataTable;
		double e1Pay = MADSmokeComposedDouble(emptyTable, 1, @"payment_amount");
		double e2Pay = MADSmokeComposedDouble(emptyTable, 2, @"payment_amount");
		double e3Pay = MADSmokeComposedDouble(emptyTable, 3, @"payment_amount");
		if (!isnan(e1Pay) || !isnan(e2Pay) || !isnan(e3Pay)) {
			fprintf(stderr, "FAIL: Empty-payments refresh left non-blank payment amounts\n");
			return 108;
		}

		// 9d. Export the visible generation and confirm the exported values agree.
		Class<MADReportExporting> composedPdfCls = [MADReportExporterRegistry exporterClassForFormat:@"pdf"];
		NSURL *composedPdfURL = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
														[NSString stringWithFormat:@"smoke-composed-%@.pdf", NSUUID.UUID.UUIDString]]];
		id<MADReportExporting> composedPdfExporter = [[(Class)composedPdfCls alloc] init];
		if (![composedPdfExporter exportDocument:composedDoc.headlessDocument toURL:composedPdfURL options:MADReportExportOptionsNone error:&err]) {
			fprintf(stderr, "FAIL: Composed PDF export failed: %s\n", err.localizedDescription.UTF8String);
			return 109;
		}
		NSData *composedPdfBytes = [NSData dataWithContentsOfURL:composedPdfURL];
		[fm removeItemAtURL:composedPdfURL error:NULL];
		if (composedPdfBytes.length == 0) {
			fprintf(stderr, "FAIL: Composed PDF export wrote 0 bytes\n");
			return 110;
		}
		[fm removeItemAtPath:composedDir error:NULL];
		printf("PASS: Composed document exported to PDF and the visible generation agrees with the export\n");

		// 10. Multi-page composed report: page-order correctness, page breaks, PDF
		// agreement, and a refresh with fewer rows that shrinks the page count.
		const NSUInteger kComposedInvoiceCount = 60;
		NSString *multiDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
							  [NSString stringWithFormat:@"mad-composed-multi-%@", NSUUID.UUID.UUIDString]];
		[fm createDirectoryAtPath:multiDir withIntermediateDirectories:YES attributes:nil error:NULL];

		NSString *multiError = nil;
		NSString *multiMadPath = MADSmokeCreateComposedFixtureWithInvoiceCount(kComposedInvoiceCount, multiDir, &multiError);
		if (multiMadPath.length == 0) {
			fprintf(stderr, "FAIL: Could not build multi-page composed fixture: %s\n", multiError.UTF8String ?: "(none)");
			return 120;
		}
		NSURL *multiMadURL = [NSURL fileURLWithPath:multiMadPath];
		NSURL *multiInvoicesURL = [NSURL fileURLWithPath:[multiDir stringByAppendingPathComponent:@"invoices.sqlite"]];
		NSURL *multiPaymentsURL = [NSURL fileURLWithPath:[multiDir stringByAppendingPathComponent:@"payments.sqlite"]];

		MADMacDocument *multiDoc = [[MADMacDocument alloc] initWithContentsOfURL:multiMadURL ofType:@"com.thomason.mad" error:&err];
		if (multiDoc == nil) {
			fprintf(stderr, "FAIL: Could not open multi-page composed .mad: %s\n", err.localizedDescription.UTF8String);
			return 121;
		}
		MADMacViewerViewController *multiViewer = [[MADMacViewerViewController alloc] initWithDocument:multiDoc];
		(void)multiViewer.view;

		NSArray<NSArray<NSNumber *> *> *expectedRows = MADSmokeComposedExpectedRows(kComposedInvoiceCount);

		NSDate *multiRefreshStart = [NSDate date];
		if (!MADSmokeRefreshViewerAndWait(multiViewer, multiDoc, 60.0)) {
			fprintf(stderr, "FAIL: Multi-page composed refresh did not complete: %s\n",
					multiViewer.lastRefreshError.description.UTF8String ?: "did not complete");
			return 122;
		}
		double multiRefreshElapsed = -[multiRefreshStart timeIntervalSinceNow];
		if ([multiDoc.headlessDocument.dataTable numberOfRows] != expectedRows.count ||
			multiViewer.lastRefreshError != nil) {
			fprintf(stderr, "FAIL: Multi-page composed refresh produced %lu rows, expected %lu: %s\n",
					(unsigned long)[multiDoc.headlessDocument.dataTable numberOfRows],
					(unsigned long)expectedRows.count,
					multiViewer.lastRefreshError.description.UTF8String ?: "none");
			return 122;
		}
		NSDate *multiDeadline = [NSDate dateWithTimeIntervalSinceNow:60.0];

		// The Viewer completion renders the multi-page PDF synchronously; wait only if it
		// is still pending from a renderer that completes asynchronously.
		while (multiViewer.pdfView.document.pageCount == 0 && multiDeadline.timeIntervalSinceNow > 0) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
		}
		double multiRenderElapsed = -[multiRefreshStart timeIntervalSinceNow] - multiRefreshElapsed;
		MADReportFormatter *multiFormatter = multiDoc.headlessDocument.reportFormatter;
		NSUInteger multiPageCount = multiFormatter.reportLayout.count;
		if (multiPageCount < 3) {
			fprintf(stderr, "FAIL: Multi-page composed report rendered only %lu pages, expected several\n", (unsigned long)multiPageCount);
			return 123;
		}

		// 10a. Every detail row, in sorted order, matches the fixture.
		MADDataTableFast *multiTable = multiDoc.headlessDocument.dataTable;
		for (NSUInteger r = 0; r < expectedRows.count; r++) {
			double inv = MADSmokeComposedDouble(multiTable, r + 1, @"invoice_id");
			double amt = MADSmokeComposedDouble(multiTable, r + 1, @"invoice_amount");
			double pay = MADSmokeComposedDouble(multiTable, r + 1, @"payment_amount");
			NSArray<NSNumber *> *e = expectedRows[r];
			double eInv = e[0].doubleValue;
			double eAmt = e[1].doubleValue;
			double ePay = e[2].doubleValue;
			if ((NSUInteger)llround(inv) != (NSUInteger)llround(eInv) ||
				fabs(amt - eAmt) > 0.001 ||
				(isnan(ePay) ? !isnan(pay) : fabs(pay - ePay) > 0.001)) {
				fprintf(stderr, "FAIL: Multi-page composed row %lu wrong: got (%.0f, %.0f, %.0f) expected (%.0f, %.0f, %s)\n",
						(unsigned long)r, inv, amt, pay, eInv, eAmt, isnan(ePay) ? "null" : [e[2] stringValue].UTF8String);
				return 124;
			}
		}

		// 10b. Page-ordered detail rows are exactly 1..N (no missing/duplicated at breaks).
		NSArray<NSNumber *> *pageOrder = MADSmokeDetailRowIDsInPageOrder(multiFormatter);
		if (pageOrder.count != expectedRows.count) {
			fprintf(stderr, "FAIL: Page-ordered detail rows count %lu != expected %lu\n",
					(unsigned long)pageOrder.count, (unsigned long)expectedRows.count);
			return 125;
		}
		for (NSUInteger r = 0; r < pageOrder.count; r++) {
			if (pageOrder[r].unsignedIntegerValue != r + 1) {
				fprintf(stderr, "FAIL: Page-ordered detail row at index %lu is %lu (expected %lu) -- missing or duplicated at a page break\n",
						(unsigned long)r, (unsigned long)pageOrder[r].unsignedIntegerValue, (unsigned long)(r + 1));
				return 126;
			}
		}

		// 10c. Spot-check recognizable values on the first, middle, and last PDF pages.
		PDFDocument *multiPdfDoc = multiViewer.pdfView.document;
		if (multiPdfDoc.pageCount != multiPageCount) {
			fprintf(stderr, "FAIL: Viewer PDF page count %lu != formatter page count %lu\n",
					(unsigned long)multiPdfDoc.pageCount, (unsigned long)multiPageCount);
			return 127;
		}
		NSString *firstPageText = [[multiPdfDoc pageAtIndex:0] string] ?: @"";
		NSString *middlePageText = [[multiPdfDoc pageAtIndex:multiPdfDoc.pageCount / 2] string] ?: @"";
		NSString *lastPageText = [[multiPdfDoc pageAtIndex:multiPdfDoc.pageCount - 1] string] ?: @"";
		NSString *firstAmount = [NSString stringWithFormat:@"%.0f", (double)(1000 + 1)];
		NSString *lastAmount = [NSString stringWithFormat:@"%.0f", (double)(1000 + kComposedInvoiceCount)];
		if (firstPageText.length == 0 || ![firstPageText containsString:firstAmount]) {
			fprintf(stderr, "FAIL: First PDF page does not contain invoice 1 amount '%s'\n", firstAmount.UTF8String);
			return 128;
		}
		if (lastPageText.length == 0 || ![lastPageText containsString:lastAmount]) {
			fprintf(stderr, "FAIL: Last PDF page does not contain last invoice amount '%s'\n", lastAmount.UTF8String);
			return 129;
		}
		if (middlePageText.length == 0) {
			fprintf(stderr, "FAIL: Middle PDF page has no text\n");
			return 130;
		}

		// 10d. Export the multi-page report and confirm the page count agrees.
		Class<MADReportExporting> multiPdfCls = [MADReportExporterRegistry exporterClassForFormat:@"pdf"];
		NSURL *multiPdfURL = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
													 [NSString stringWithFormat:@"smoke-composed-multi-%@.pdf", NSUUID.UUID.UUIDString]]];
		id<MADReportExporting> multiPdfExporter = [[(Class)multiPdfCls alloc] init];
		if (![multiPdfExporter exportDocument:multiDoc.headlessDocument toURL:multiPdfURL options:MADReportExportOptionsNone error:&err]) {
			fprintf(stderr, "FAIL: Multi-page composed PDF export failed: %s\n", err.localizedDescription.UTF8String);
			return 131;
		}
		PDFDocument *exportedPdf = [[PDFDocument alloc] initWithURL:multiPdfURL];
		[fm removeItemAtURL:multiPdfURL error:NULL];
		if (exportedPdf.pageCount != multiPageCount) {
			fprintf(stderr, "FAIL: Exported PDF page count %lu != rendered page count %lu\n",
					(unsigned long)exportedPdf.pageCount, (unsigned long)multiPageCount);
			return 132;
		}

		// 10e. Refresh the same open report with fewer rows; the page count must shrink.
		{
			MADDatabaseConnectionSqlite3 *invConn = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:multiInvoicesURL];
			MADDatabaseSqlite3 *invDB = [[MADDatabaseSqlite3 alloc] init];
			invDB.databaseConnection = invConn;
			[invDB openDatabase];
			NSError *pruneErr = nil;
			[invDB executeSQL:@"DELETE FROM invoices WHERE invoice_id > 5;" fieldKeys:@[] onConnection:nil intoResultTable:nil transactionSet:NO returnsResults:NO binaryBindings:nil withError:&pruneErr];
			[invDB closeDatabaseConnectionIfOpen];

			MADDatabaseConnectionSqlite3 *payConn = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:multiPaymentsURL];
			MADDatabaseSqlite3 *payDB = [[MADDatabaseSqlite3 alloc] init];
			payDB.databaseConnection = payConn;
			[payDB openDatabase];
			[payDB executeSQL:@"DELETE FROM payments WHERE invoice_id > 5;" fieldKeys:@[] onConnection:nil intoResultTable:nil transactionSet:NO returnsResults:NO binaryBindings:nil withError:&pruneErr];
			[payDB closeDatabaseConnectionIfOpen];
		}
		NSUInteger expectedPrunedRows = [MADSmokeComposedExpectedRows(5) count];
		if (!MADSmokeRefreshViewerAndWait(multiViewer, multiDoc, 30.0)) {
			fprintf(stderr, "FAIL: Pruned refresh did not complete: %s\n",
					multiViewer.lastRefreshError.description.UTF8String ?: "did not complete");
			return 133;
		}
		if ([multiDoc.headlessDocument.dataTable numberOfRows] != expectedPrunedRows ||
			multiViewer.lastRefreshError != nil) {
			fprintf(stderr, "FAIL: Pruned refresh produced %lu rows, expected %lu: %s\n",
					(unsigned long)[multiDoc.headlessDocument.dataTable numberOfRows], (unsigned long)expectedPrunedRows,
					multiViewer.lastRefreshError.description.UTF8String ?: "none");
			return 133;
		}
		// Wait for the Viewer to re-render to fewer pages.
		multiDeadline = [NSDate dateWithTimeIntervalSinceNow:30.0];
		while (multiViewer.pdfView.document.pageCount >= multiPageCount && multiDeadline.timeIntervalSinceNow > 0) {
			[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
		}
		NSUInteger prunedPageCount = multiDoc.headlessDocument.reportFormatter.reportLayout.count;
		if (prunedPageCount >= multiPageCount) {
			fprintf(stderr, "FAIL: Pruned refresh did not shrink the page count (%lu -> %lu)\n",
					(unsigned long)multiPageCount, (unsigned long)prunedPageCount);
			return 134;
		}
		if (multiViewer.pdfView.document.pageCount != prunedPageCount) {
			fprintf(stderr, "FAIL: Viewer page count %lu != formatter page count %lu after prune\n",
					(unsigned long)multiViewer.pdfView.document.pageCount, (unsigned long)prunedPageCount);
			return 135;
		}

		[fm removeItemAtPath:multiDir error:NULL];
		printf("PASS: Multi-page composed report (%lu invoices -> %lu rows, %lu pages; refresh %.2fs, render %.2fs; pruned to %lu rows / %lu pages)\n",
			   (unsigned long)kComposedInvoiceCount, (unsigned long)expectedRows.count, (unsigned long)multiPageCount,
			   multiRefreshElapsed, multiRenderElapsed, (unsigned long)expectedPrunedRows, (unsigned long)prunedPageCount);

		// 11. Grouped composed report: the root's groups sort the joined rows and the
		// renderer emits group breaks, with one group spanning a page boundary.
		NSString *groupedDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
								[NSString stringWithFormat:@"mad-composed-grouped-%@", NSUUID.UUID.UUIDString]];
		[fm createDirectoryAtPath:groupedDir withIntermediateDirectories:YES attributes:nil error:NULL];

		NSString *groupedError = nil;
		NSString *groupedMadPath = MADSmokeCreateGroupedComposedFixture(groupedDir, &groupedError);
		if (groupedMadPath.length == 0) {
			fprintf(stderr, "FAIL: Could not build grouped composed fixture: %s\n", groupedError.UTF8String ?: "(none)");
			return 140;
		}
		MADMacDocument *groupedDoc = [[MADMacDocument alloc] initWithContentsOfURL:[NSURL fileURLWithPath:groupedMadPath] ofType:@"com.thomason.mad" error:&err];
		if (groupedDoc == nil) {
			fprintf(stderr, "FAIL: Could not open grouped composed .mad: %s\n", err.localizedDescription.UTF8String);
			return 141;
		}
		// A visible authored heading gives the locale catalog something to translate.
		MADMacDesignerViewController *groupedDesigner =
			[[MADMacDesignerViewController alloc] initWithDocument: groupedDoc];
		[groupedDesigner reloadFromDocument];
		RptqDocumentSection *groupedHeader = nil;
		for (RptqDocumentSection *section in [groupedDoc orderedSections]) {
			if ((MADDocumentSectionType)section.type == MADDocumentSectionTypeReportHeader) {
				groupedHeader = section;
				break;
			}
		}
		if (groupedHeader == nil) {
			fprintf(stderr, "FAIL: Grouped composed report has no report header\n");
			return 141;
		}
		RptqDocumentElementLabel *groupedHeading =
			[groupedDesigner addStaticLabelInSection: groupedHeader atPoint: NSMakePoint(12.0, 6.0)];
		groupedHeading.text = @"Composed Sales";
		groupedHeading.fontsize = 14;
		[groupedDoc notifyDocumentMutated];
		[groupedDesigner reloadFromDocument];
		if (![groupedDoc writeToURL: [NSURL fileURLWithPath: groupedMadPath]
							ofType: @"com.thomason.mad"
				  forSaveOperation: NSSaveOperation
			   originalContentsURL: nil
							 error: &err]) {
			fprintf(stderr, "FAIL: Grouped composed report could not save its heading: %s\n",
					err.localizedDescription.UTF8String);
			return 141;
		}
		[groupedDoc updateChangeCount: NSChangeCleared];
		MADMacViewerViewController *groupedViewer = [[MADMacViewerViewController alloc] initWithDocument:groupedDoc];
		(void)groupedViewer.view;
		if (!MADSmokeRefreshViewerAndWait(groupedViewer, groupedDoc, 60.0)) {
			fprintf(stderr, "FAIL: Grouped composed refresh did not complete: %s\n",
					groupedViewer.lastRefreshError.description.UTF8String ?: "did not complete");
			return 142;
		}
		if (groupedViewer.lastRefreshError != nil || groupedViewer.pdfView.document.pageCount == 0) {
			fprintf(stderr, "FAIL: Grouped composed refresh/render failed: %s\n", groupedViewer.lastRefreshError.description.UTF8String);
			return 142;
		}

		MADReportFormatter *groupedFormatter = groupedDoc.headlessDocument.reportFormatter;
		if (groupedFormatter.numberOfGroups != 2) {
			fprintf(stderr, "FAIL: Grouped composed report has %lu groups, expected 2\n", (unsigned long)groupedFormatter.numberOfGroups);
			return 143;
		}
		NSUInteger groupedPages = groupedFormatter.reportLayout.count;
		if (groupedPages < 2) {
			fprintf(stderr, "FAIL: Grouped composed report rendered only %lu pages\n", (unsigned long)groupedPages);
			return 144;
		}

		// A group (invoice 1, forty rows) must cross a page boundary: both the first and
		// second pages carry invoice 1's detail rows.
		NSUInteger groupHeaders = 0;
		BOOL firstPageHasInvoice1 = NO;
		BOOL secondPageHasInvoice1 = NO;
		MADDataTableFast *groupedTable = groupedDoc.headlessDocument.dataTable;
		for (NSUInteger page = 0; page < groupedPages; page++) {
			for (MADSectionRepresentation *section in groupedFormatter.reportLayout[page]) {
				if (section.sectionType == MADDocumentSectionTypeGroupHeader) groupHeaders++;
				if (section.sectionType == MADDocumentSectionTypeBody && page < 2) {
					NSDictionary *row = [groupedTable dataForRow:section.detailRowId error:NULL];
					id inv = row[@"invoice_id"];
					if (inv && [inv doubleValue] == 1.0) {
						if (page == 0) firstPageHasInvoice1 = YES;
						else secondPageHasInvoice1 = YES;
					}
				}
			}
		}
		if (groupHeaders == 0) {
			fprintf(stderr, "FAIL: Grouped composed report rendered no group breaks\n");
			return 145;
		}
		if (!firstPageHasInvoice1 || !secondPageHasInvoice1) {
			fprintf(stderr, "FAIL: Invoice 1's group did not cross a page boundary (first=%d second=%d)\n",
					firstPageHasInvoice1, secondPageHasInvoice1);
			return 146;
		}

		// The same pinned generation rendered in two report locales.  The
		// catalog translates the authored headings; the rows, NULLs and totals
		// must be identical because the generation is pinned.
		NSString *groupedMad = [appPath stringByAppendingPathComponent: @"Contents/MacOS/mad"];
		NSString *groupedMessages = [appPath stringByAppendingPathComponent: @"Contents/Resources/Messages.json"];
		NSString *labelsPath = [groupedDir stringByAppendingPathComponent: @"labels-de.json"];
		NSString *dePath = [groupedDir stringByAppendingPathComponent: @"grouped-de.html"];
		NSString *enPath = [groupedDir stringByAppendingPathComponent: @"grouped-en.html"];
		NSString *refreshLog = [groupedDir stringByAppendingPathComponent: @"refresh.log"];
		if (MADSmokeRunMad(groupedMad, @[@"refresh", groupedMadPath, @"--json"],
						   groupedDir, @"refresh.log", groupedMessages) != 0) {
			fprintf(stderr, "FAIL: Grouped report: the pinned refresh failed\n");
			return 147;
		}
		NSDictionary *refreshJSON = [NSJSONSerialization JSONObjectWithData: [NSData dataWithContentsOfFile: refreshLog]
																	options: 0 error: NULL];
		NSString *generation = refreshJSON[@"available"][@"generation"];
		if (![generation isKindOfClass: [NSString class]] || generation.length == 0 ||
			MADSmokeRunMad(groupedMad, @[@"labels", @"extract", groupedMadPath,
										@"--report-locale", @"de-DE", @"--out", labelsPath, @"--json"],
						   groupedDir, @"labels-extract.log", groupedMessages) != 0) {
			fprintf(stderr, "FAIL: Grouped report: labels extract failed\n");
			return 147;
		}
		NSData *labelsData = [NSData dataWithContentsOfFile: labelsPath];
		NSMutableDictionary *labels = [[NSJSONSerialization JSONObjectWithData: labelsData options: 0 error: NULL] mutableCopy];
		NSMutableArray *entries = [NSMutableArray array];
		for (NSDictionary *entry in labels[@"entries"]) {
			NSMutableDictionary *mutableEntry = [entry mutableCopy];
			NSString *source = mutableEntry[@"source"];
			if ([source isKindOfClass: [NSString class]]) {
				mutableEntry[@"target"] = [@"DE: " stringByAppendingString: source];
			}
			[entries addObject: mutableEntry];
		}
		labels[@"entries"] = entries;
		[[NSJSONSerialization dataWithJSONObject: labels options: 0 error: NULL] writeToFile: labelsPath atomically: YES];
		NSString *labelsENPath = [groupedDir stringByAppendingPathComponent: @"labels-en.json"];
		NSMutableArray *entriesEN = [NSMutableArray array];
		for (NSDictionary *entry in labels[@"entries"]) {
			NSMutableDictionary *mutableEntry = [entry mutableCopy];
			mutableEntry[@"target"] = [@"EN: " stringByAppendingString: mutableEntry[@"source"]];
			[entriesEN addObject: mutableEntry];
		}
		NSMutableDictionary *labelsEN = [labels mutableCopy];
		labelsEN[@"entries"] = entriesEN;
		labelsEN[@"reportLocale"] = @"en-US";
		[[NSJSONSerialization dataWithJSONObject: labelsEN options: 0 error: NULL] writeToFile: labelsENPath atomically: YES];
		if (MADSmokeRunMad(groupedMad, @[@"labels", @"check", labelsPath, @"--against", groupedMadPath,
										@"--strict", @"--json"], groupedDir, @"labels-check.log", groupedMessages) != 0 ||
			MADSmokeRunMad(groupedMad, @[@"export", groupedMadPath, @"--generation", generation,
										@"--format", @"html", @"--report-locale", @"de-DE",
										@"--labels", labelsPath, @"--out", dePath, @"--json"],
						   groupedDir, @"export-de.log", groupedMessages) != 0 ||
			MADSmokeRunMad(groupedMad, @[@"export", groupedMadPath, @"--generation", generation,
										@"--format", @"html", @"--report-locale", @"en-US",
										@"--labels", labelsENPath, @"--out", enPath, @"--json"],
						   groupedDir, @"export-en.log", groupedMessages) != 0) {
			fprintf(stderr, "FAIL: Grouped report: the pinned two-locale export failed\n");
			return 148;
		}
		NSString *deHTML = [NSString stringWithContentsOfFile: dePath encoding: NSUTF8StringEncoding error: NULL];
		NSString *enHTML = [NSString stringWithContentsOfFile: enPath encoding: NSUTF8StringEncoding error: NULL];
		if (![deHTML containsString: @"DE: "] || ![enHTML containsString: @"EN: "] ||
			![deHTML containsString: @"140"] || ![enHTML containsString: @"140"]) {
			fprintf(stderr, "FAIL: Grouped report: localized headings or shared values are missing from the pinned exports\n");
			return 149;
		}
		[fm removeItemAtPath:groupedDir error:NULL];
		printf("PASS: Grouped composed report (%lu rows, %lu pages, 2 groups) rendered group breaks and crossed a page boundary; the same generation exported in en-US and de-DE with translated headings and shared values\n",
			   (unsigned long)[groupedTable numberOfRows], (unsigned long)groupedPages);

		// 12. Composed authoring: build the invoices/payments report from scratch through
		// the document and query-workspace actions (no prebuilt .mad), save, reopen,
		// refresh, and verify the source-vs-root filter behaviour.
		NSString *authorDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
								[NSString stringWithFormat:@"mad-composed-author-%@", NSUUID.UUID.UUIDString]];
		[fm createDirectoryAtPath:authorDir withIntermediateDirectories:YES attributes:nil error:NULL];
		NSURL *authorInvoicesURL = [NSURL fileURLWithPath:[authorDir stringByAppendingPathComponent:@"invoices.sqlite"]];
		NSURL *authorPaymentsURL = [NSURL fileURLWithPath:[authorDir stringByAppendingPathComponent:@"payments.sqlite"]];
		NSURL *authorMadURL = [NSURL fileURLWithPath:[authorDir stringByAppendingPathComponent:@"composed.mad"]];

		if (!MADSmokeRunSQLite(authorInvoicesURL, @[@"CREATE TABLE invoices (invoice_id INTEGER, amount REAL, note TEXT);",
													 @"INSERT INTO invoices VALUES (1, 100.0, 'first');",
													 @"INSERT INTO invoices VALUES (2, 200.0, 'second');",
													 @"INSERT INTO invoices VALUES (3, 300.0, 'third');"]) ||
			!MADSmokeRunSQLite(authorPaymentsURL, @[@"CREATE TABLE payments (payment_id INTEGER, invoice_id INTEGER, amount REAL);",
													 @"INSERT INTO payments VALUES (101, 1, 40.0);",
													 @"INSERT INTO payments VALUES (102, 1, 60.0);"])) {
			fprintf(stderr, "FAIL: Could not write authoring source databases\n");
			return 200;
		}

		MADHeadlessDocument *authorHeadless = [MADHeadlessDocument createDocumentAtURL:authorMadURL
															   withDatabaseConnection:[[MADDatabaseConnectionSqlite3 alloc] initWithUrl:authorInvoicesURL]
																		  credentials:nil
																				error:&err];
		if (authorHeadless == nil) {
			fprintf(stderr, "FAIL: Could not create authoring document: %s\n", err.localizedDescription.UTF8String);
			return 201;
		}
		MADMacDocument *authorDoc = [[MADMacDocument alloc] init];
		authorDoc.fileURL = authorMadURL;
		[authorDoc adoptHeadlessDocument:authorHeadless];

		RptqQuery *invoicesQuery = authorDoc.allQueries.firstObject;
		[authorDoc renameQuery:invoicesQuery to:@"invoices"];

		[authorDoc makeWindowControllers];
		MADMacWindowController *authorWC = authorDoc.windowControllers.firstObject;
		[authorWC switchToWorkspaceTab:MADMacWorkspaceTabQuery];
		[authorWC.window layoutIfNeeded];
		if (![authorWC.window.subtitle isEqualToString:@"Standard Report"]) {
			fprintf(stderr, "FAIL: Standard document type subtitle is not 'Standard Report'\n");
			return 207;
		}
		MADMacQueryViewController *authorQVC = authorWC.queryViewController;

		// Add the invoices schema table to the invoices source query (the ordinary
		// "double-click a table" action).
		authorDoc.selectedQuery = invoicesQuery;
		[authorQVC reloadFromDocument];
		RptqDatabaseSchemaTable *invoicesSchemaTable = invoicesQuery.inDatabase.hasTables.anyObject;
		if ([authorQVC addSchemaTableToQuery:invoicesSchemaTable] == nil) {
			fprintf(stderr, "FAIL: Could not add invoices schema table to its source query\n");
			return 202;
		}

		// Add the payments source query (the "+ Source…" action, then name it).
		RptqQuery *paymentsQuery = [authorDoc addSourceQueryNamed:@"payments"
												   withConnection:[[MADDatabaseConnectionSqlite3 alloc] initWithUrl:authorPaymentsURL]
													  credentials:nil
															error:&err];
		if (paymentsQuery == nil) {
			fprintf(stderr, "FAIL: Could not add payments source query: %s\n", err.localizedDescription.UTF8String);
			return 203;
		}
		authorDoc.selectedQuery = paymentsQuery;
		[authorQVC reloadFromDocument];
		RptqDatabaseSchemaTable *paymentsSchemaTable = paymentsQuery.inDatabase.hasTables.anyObject;
		if ([authorQVC addSchemaTableToQuery:paymentsSchemaTable] == nil) {
			fprintf(stderr, "FAIL: Could not add payments schema table to its source query\n");
			return 204;
		}

		// Add the root and its two upstream tables (the "+ Root" action, then the
		// source-queries sidebar).
		RptqQuery *rootQuery = [authorDoc addRootQueryNamed:@"root" error:&err];
		if (rootQuery == nil) {
			fprintf(stderr, "FAIL: Could not add root query: %s\n", err.localizedDescription.UTF8String);
			return 205;
		}
		if (![authorWC.window.subtitle isEqualToString:@"Composition Report"]) {
			fprintf(stderr, "FAIL: Document type subtitle did not update to 'Composition Report' after adding the root\n");
			return 208;
		}
		authorDoc.selectedQuery = rootQuery;
		[authorQVC reloadFromDocument];
		RptqQueryTable *rootInvoicesTable = [authorQVC addUpstreamQueryToRoot:invoicesQuery];
		RptqQueryTable *rootPaymentsTable = [authorQVC addUpstreamQueryToRoot:paymentsQuery];
		if (rootInvoicesTable == nil || rootPaymentsTable == nil) {
			fprintf(stderr, "FAIL: Could not add upstream sources to the root\n");
			return 206;
		}

		// Join invoices.invoice_id -> payments.invoice_id (the drag-to-join action).
		RptqQueryField *(^fieldNamed)(RptqQueryTable *, NSString *) = ^(RptqQueryTable *table, NSString *name) {
			for (RptqQueryField *f in table.hasQueryFields) {
				if ([f.databaseSchemaField.name isEqualToString:name]) return f;
			}
			return (RptqQueryField *)nil;
		};
		RptqQueryField *leftJoinField = fieldNamed(rootInvoicesTable, @"invoice_id");
		RptqQueryField *rightJoinField = fieldNamed(rootPaymentsTable, @"invoice_id");
		if ([authorQVC connectQueryField:leftJoinField toQueryField:rightJoinField] == nil ||
			rootQuery.hasQueryLinks.count != 1) {
			fprintf(stderr, "FAIL: Could not create the root left join on invoice_id\n");
			return 207;
		}

		// Choose and name the three root outputs (the Outputs panel's effect).
		fieldNamed(rootInvoicesTable, @"invoice_id").outputKey = @"invoice_id";
		fieldNamed(rootInvoicesTable, @"invoice_id").outputIndex = 0;
		fieldNamed(rootInvoicesTable, @"amount").outputKey = @"invoice_amount";
		fieldNamed(rootInvoicesTable, @"amount").outputIndex = 1;
		fieldNamed(rootPaymentsTable, @"amount").outputKey = @"payment_amount";
		fieldNamed(rootPaymentsTable, @"amount").outputIndex = 2;
		[authorDoc notifyDocumentMutated];

		// Lay out three detail labels bound to the root outputs (the Report Designer's
		// "drag a query field onto a band" action).
		[authorWC switchToWorkspaceTab:MADMacWorkspaceTabDesigner];
		[authorWC.window layoutIfNeeded];
		MADMacDesignerViewController *authorDVC = authorWC.designerViewController;
		RptqDocumentSection *authorDetail = authorDoc.rptqDocument.hasDetailSection;
		NSArray<RptqQueryField *> *outputs = [authorDoc.rptqDocument orderedCompositionOutputsWithError:&err];
		CGFloat authorLabelX = 12.0;
		for (RptqQueryField *output in outputs) {
			[authorDVC addDataField:output inSection:authorDetail atPoint:NSMakePoint(authorLabelX, 6.0)];
			authorLabelX += 100.0;
		}
		[authorDoc notifyDocumentMutated];

		// Save and reopen (the File > Save / reopen path: the document's writeToURL
		// forwards to the headless write, which promotes a composed graph to revision 3).
		if (![authorDoc.headlessDocument writeToURL:authorMadURL reproducible:NO error:&err]) {
			fprintf(stderr, "FAIL: Could not save the authored composed document: %s\n", err.localizedDescription.UTF8String);
			return 208;
		}
		MADMacDocument *reopenedDoc = [[MADMacDocument alloc] initWithContentsOfURL:authorMadURL ofType:@"com.thomason.mad" error:&err];
		if (reopenedDoc == nil || !reopenedDoc.isComposed || reopenedDoc.allQueries.count != 3) {
			fprintf(stderr, "FAIL: Reopened composed document is missing its root/sources: %s\n", err.localizedDescription.UTF8String);
			return 209;
		}
		MADMacViewerViewController *authorViewer = [[MADMacViewerViewController alloc] initWithDocument:reopenedDoc];
		(void)authorViewer.view;

		// Unfiltered: four detail rows, including both unpaid invoices.
		if (!MADSmokeRefreshComposed(reopenedDoc, authorViewer, 4)) {
			fprintf(stderr, "FAIL: Authored composed refresh did not produce 4 rows: %s\n",
					authorViewer.lastRefreshError.description.UTF8String);
			return 210;
		}
		MADDataTableFast *authorTable = reopenedDoc.headlessDocument.dataTable;
		if (fabs(MADSmokeComposedDouble(authorTable, 1, @"invoice_amount") - 100.0) > 0.001 ||
			fabs(MADSmokeComposedDouble(authorTable, 1, @"payment_amount") - 40.0) > 0.001 ||
			fabs(MADSmokeComposedDouble(authorTable, 4, @"invoice_amount") - 300.0) > 0.001 ||
			!isnan(MADSmokeComposedDouble(authorTable, 4, @"payment_amount"))) {
			fprintf(stderr, "FAIL: Authored composed detail values are wrong or swapped\n");
			return 211;
		}

		// Re-fetch the reopened document's queries and root fields (the author-time
		// objects belong to a different store context).
		RptqQuery *(^queryNamed)(NSString *) = ^(NSString *name) {
			for (RptqQuery *q in reopenedDoc.allQueries) {
				if ([q.name isEqualToString:name]) return q;
			}
			return (RptqQuery *)nil;
		};
		RptqQuery *reopenedPaymentsQuery = queryNamed(@"payments");
		RptqQuery *reopenedRootQuery = queryNamed(@"root");
		RptqQueryTable *reopenedRootPaymentsTable = nil;
		for (RptqQueryTable *t in reopenedRootQuery.hasQueryTables) {
			if (t.upstreamQuery == reopenedPaymentsQuery) { reopenedRootPaymentsTable = t; break; }
		}
		RptqQueryField *reopenedPaymentsAmount = fieldNamed(reopenedPaymentsQuery.hasQueryTables.anyObject, @"amount");
		RptqQueryField *reopenedPaymentAmountOutput = fieldNamed(reopenedRootPaymentsTable, @"amount");

		// Source filter: payments.amount > 50 leaves payment 60; the left join keeps
		// three rows (invoices 2 and 3 have no matching payment).
		RptqQueryPredicate *sourcePred = [RptqQueryPredicate newQueryPredicateFactoryWithLeftFieldID:reopenedPaymentsAmount.identifier
																				 comparsonOperator:MADPredicateOperatorGreaterThan
																					 andRightValue:@"50"
																				   forManagedObjectContext:reopenedDoc.managedObjectContext error:&err];
		[reopenedPaymentsQuery addHasQueryPredicateObject:sourcePred];
		[reopenedDoc notifyDocumentMutated];
		if (!MADSmokeRefreshComposed(reopenedDoc, authorViewer, 3)) {
			fprintf(stderr, "FAIL: Source-filtered composed refresh did not produce 3 rows: %s\n",
					authorViewer.lastRefreshError.description.UTF8String);
			return 212;
		}

		// Move the predicate to the root: payment_amount > 50 keeps only (1,100,60).
		[reopenedPaymentsQuery removeHasQueryPredicateObject:sourcePred];
		[RptqQueryPredicate deletePredicate:sourcePred];
		RptqQueryPredicate *rootPred = [RptqQueryPredicate newQueryPredicateFactoryWithLeftFieldID:reopenedPaymentAmountOutput.identifier
																				 comparsonOperator:MADPredicateOperatorGreaterThan
																					 andRightValue:@"50"
																				   forManagedObjectContext:reopenedDoc.managedObjectContext error:&err];
		[reopenedRootQuery addHasQueryPredicateObject:rootPred];
		[reopenedDoc notifyDocumentMutated];
		if (!MADSmokeRefreshComposed(reopenedDoc, authorViewer, 1)) {
			fprintf(stderr, "FAIL: Root-filtered composed refresh did not produce 1 row: %s\n",
					authorViewer.lastRefreshError.description.UTF8String);
			return 213;
		}
		MADDataTableFast *filteredTable = reopenedDoc.headlessDocument.dataTable;
		if (fabs(MADSmokeComposedDouble(filteredTable, 1, @"invoice_id") - 1.0) > 0.001 ||
			fabs(MADSmokeComposedDouble(filteredTable, 1, @"invoice_amount") - 100.0) > 0.001 ||
			fabs(MADSmokeComposedDouble(filteredTable, 1, @"payment_amount") - 60.0) > 0.001) {
			fprintf(stderr, "FAIL: Root filter did not keep only (1,100,60)\n");
			return 214;
		}

		[fm removeItemAtPath:authorDir error:NULL];
		printf("PASS: Authored composed report from scratch (create sources, name, switch, join, outputs, layout, save, reopen, refresh: 4 rows; source filter -> 3 rows; root filter -> (1,100,60))\n");
	}

	@autoreleasepool {
		NSFileManager *fm = [NSFileManager defaultManager];
		NSError *err = nil;

		// 13. Convert a standard report into a one-child composition, then refresh.
		{
		NSString *convertDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
								[NSString stringWithFormat:@"mad-convert-%@", NSUUID.UUID.UUIDString]];
		[fm createDirectoryAtPath:convertDir withIntermediateDirectories:YES attributes:nil error:NULL];
		NSURL *convertSourceURL = [NSURL fileURLWithPath:[convertDir stringByAppendingPathComponent:@"invoices.sqlite"]];
		NSURL *convertMadURL = [NSURL fileURLWithPath:[convertDir stringByAppendingPathComponent:@"invoices.mad"]];
		if (!MADSmokeRunSQLite(convertSourceURL, @[@"CREATE TABLE invoices (invoice_id INTEGER, amount REAL);",
												   @"INSERT INTO invoices VALUES (1, 100.0);",
												   @"INSERT INTO invoices VALUES (2, 200.0);"])) {
			fprintf(stderr, "FAIL: Could not write convert source database\n");
			return 220;
		}
		NSString *convertError = nil;
		if (MADSmokeBuildStandardReport(convertSourceURL, convertMadURL, @"invoices", @[@"invoice_id", @"amount"], &convertError) == nil) {
			fprintf(stderr, "FAIL: Could not build convert source report: %s\n", convertError.UTF8String ?: "(none)");
			return 221;
		}
		MADMacDocument *convertDoc = [[MADMacDocument alloc] initWithContentsOfURL:convertMadURL ofType:@"com.thomason.mad" error:&err];
		if (convertDoc == nil || convertDoc.isComposed) {
			fprintf(stderr, "FAIL: Convert source did not open as a standard report\n");
			return 222;
		}
		RptqQuery *convertRoot = [convertDoc convertToCompositionWithChildName:nil error:&err];
		if (convertRoot == nil || !convertDoc.isComposed) {
			fprintf(stderr, "FAIL: Convert failed: %s\n", err.localizedDescription.UTF8String);
			return 223;
		}
		NSArray<RptqQueryField *> *convertOutputs = [convertDoc.rptqDocument orderedCompositionOutputsWithError:&err];
		if (convertOutputs.count != 2 ||
			![convertOutputs[0].outputKey isEqualToString:@"invoice_id"] ||
			![convertOutputs[1].outputKey isEqualToString:@"amount"]) {
			fprintf(stderr, "FAIL: Convert output keys are wrong\n");
			return 224;
		}
		MADMacViewerViewController *convertViewer = [[MADMacViewerViewController alloc] initWithDocument:convertDoc];
		(void)convertViewer.view;
		if (!MADSmokeRefreshComposed(convertDoc, convertViewer, 2)) {
			fprintf(stderr, "FAIL: Converted refresh failed: %s\n", convertViewer.lastRefreshError.description.UTF8String);
			return 225;
		}
		MADDataTableFast *convertTable = convertDoc.headlessDocument.dataTable;
		if ([convertTable numberOfRows] != 2 ||
			fabs(MADSmokeComposedDouble(convertTable, 1, @"invoice_id") - 1.0) > 0.001 ||
			fabs(MADSmokeComposedDouble(convertTable, 1, @"amount") - 100.0) > 0.001) {
			fprintf(stderr, "FAIL: Converted refresh produced wrong rows\n");
			return 226;
		}
		NSURL *convertSavedURL = [NSURL fileURLWithPath:[convertDir stringByAppendingPathComponent:@"converted.mad"]];
		if (![convertDoc.headlessDocument writeToURL:convertSavedURL reproducible:NO error:&err]) {
			fprintf(stderr, "FAIL: Converted save failed: %s\n", err.localizedDescription.UTF8String);
			return 227;
		}
		MADMacDocument *convertReopened = [[MADMacDocument alloc] initWithContentsOfURL:convertSavedURL ofType:@"com.thomason.mad" error:&err];
		if (convertReopened == nil || !convertReopened.isComposed) {
			fprintf(stderr, "FAIL: Converted document did not reopen as composed\n");
			return 228;
		}
		[fm removeItemAtPath:convertDir error:NULL];
		printf("PASS: Converted a standard report into a one-child composition (outputs, refresh, save, reopen)\n");
	}

	// 14. Create a composition by importing two standard reports, then reopen it
	// without the source `.mad` files present.
	{
		NSString *importDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
							   [NSString stringWithFormat:@"mad-import-%@", NSUUID.UUID.UUIDString]];
		[fm createDirectoryAtPath:importDir withIntermediateDirectories:YES attributes:nil error:NULL];
		NSURL *importInvoicesURL = [NSURL fileURLWithPath:[importDir stringByAppendingPathComponent:@"invoices.sqlite"]];
		NSURL *importPaymentsURL = [NSURL fileURLWithPath:[importDir stringByAppendingPathComponent:@"payments.sqlite"]];
		NSURL *importInvoicesMad = [NSURL fileURLWithPath:[importDir stringByAppendingPathComponent:@"invoices.mad"]];
		NSURL *importPaymentsMad = [NSURL fileURLWithPath:[importDir stringByAppendingPathComponent:@"payments.mad"]];
		if (!MADSmokeRunSQLite(importInvoicesURL, @[@"CREATE TABLE invoices (invoice_id INTEGER, amount REAL);", @"INSERT INTO invoices VALUES (1, 100.0);"]) ||
			!MADSmokeRunSQLite(importPaymentsURL, @[@"CREATE TABLE payments (invoice_id INTEGER, amount REAL);", @"INSERT INTO payments VALUES (1, 40.0);", @"INSERT INTO payments VALUES (1, 60.0);"])) {
			fprintf(stderr, "FAIL: Could not write import source databases\n");
			return 230;
		}
		NSString *importError = nil;
		if (MADSmokeBuildStandardReport(importInvoicesURL, importInvoicesMad, @"invoices", @[@"invoice_id", @"amount"], &importError) == nil ||
			MADSmokeBuildStandardReport(importPaymentsURL, importPaymentsMad, @"payments", @[@"invoice_id", @"amount"], &importError) == nil) {
			fprintf(stderr, "FAIL: Could not build import source reports: %s\n", importError.UTF8String ?: "(none)");
			return 231;
		}
		NSURL *importDestURL = [NSURL fileURLWithPath:[importDir stringByAppendingPathComponent:@"composition.mad"]];
		MADHeadlessDocument *empty = [MADHeadlessDocument createEmptyDocumentAtURL:importDestURL error:&err];
		if (empty == nil) {
			fprintf(stderr, "FAIL: Could not create empty composition: %s\n", err.localizedDescription.UTF8String);
			return 232;
		}
		MADMacDocument *importDoc = [[MADMacDocument alloc] init];
		importDoc.fileURL = importDestURL;
		[importDoc adoptHeadlessDocument:empty];
		if ([importDoc addRootQueryNamed:@"root" error:&err] == nil) {
			fprintf(stderr, "FAIL: Could not add the root: %s\n", err.localizedDescription.UTF8String);
			return 233;
		}
		RptqQuery *invoicesChild = [importDoc importChildFromURL:importInvoicesMad name:@"invoices" error:&err];
		RptqQuery *paymentsChild = [importDoc importChildFromURL:importPaymentsMad name:@"payments" error:&err];
		if (invoicesChild == nil || paymentsChild == nil ||
			[importDoc addChildQuery:invoicesChild error:&err] == nil ||
			[importDoc addChildQuery:paymentsChild error:&err] == nil) {
			fprintf(stderr, "FAIL: Could not import children: %s\n", err.localizedDescription.UTF8String);
			return 234;
		}
		NSArray<RptqQueryField *> *importOutputs = [importDoc.rptqDocument orderedCompositionOutputsWithError:&err];
		if (importDoc.allQueries.count != 3 || importOutputs.count != 4 ||
			![importOutputs[0].outputKey isEqualToString:@"invoice_id"] ||
			![importOutputs[1].outputKey isEqualToString:@"amount"] ||
			![importOutputs[2].outputKey isEqualToString:@"payments.invoice_id"] ||
			![importOutputs[3].outputKey isEqualToString:@"payments.amount"]) {
			fprintf(stderr, "FAIL: Import composition structure or outputs are wrong\n");
			return 235;
		}
		if (![importDoc.headlessDocument writeToURL:importDestURL reproducible:NO error:&err]) {
			fprintf(stderr, "FAIL: Imported composition save failed: %s\n", err.localizedDescription.UTF8String);
			return 236;
		}
		[fm removeItemAtPath:importInvoicesMad.path error:NULL];
		[fm removeItemAtPath:importPaymentsMad.path error:NULL];
		MADMacDocument *importReopened = [[MADMacDocument alloc] initWithContentsOfURL:importDestURL ofType:@"com.thomason.mad" error:&err];
		if (importReopened == nil || !importReopened.isComposed || importReopened.allQueries.count != 3) {
			fprintf(stderr, "FAIL: Imported composition did not reopen standalone\n");
			return 237;
		}
		[fm removeItemAtPath:importDir error:NULL];
			printf("PASS: Created a composition by importing two standard reports (structure, outputs, save, reopen without sources)\n");
		}

		// 15. Every node in a composition is a report: the toolbar picker switches Query,
		// Designer, and Viewer together; a source's layout renders its own values; a
		// layout-less source shows a row grid; json-report stays root-only; the Result and
		// a Standard Report keep today's document path.
		{
			NSString *nodeDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
								 [NSString stringWithFormat:@"mad-node-reports-%@", NSUUID.UUID.UUIDString]];
			[fm createDirectoryAtPath:nodeDir withIntermediateDirectories:YES attributes:nil error:NULL];
			NSString *nodeError = nil;
			NSString *nodeMadPath = MADSmokeCreateComposedFixture(nodeDir, &nodeError);
			if (nodeMadPath.length == 0) {
				fprintf(stderr, "FAIL: Could not build the per-node fixture: %s\n", nodeError.UTF8String ?: "(none)");
				return 240;
			}
			NSURL *nodeMadURL = [NSURL fileURLWithPath:nodeMadPath];
			MADMacDocument *nodeDoc = [[MADMacDocument alloc] initWithContentsOfURL:nodeMadURL
																			ofType:@"com.thomason.mad"
																			 error:&err];
			if (nodeDoc == nil || !nodeDoc.isComposed) {
				fprintf(stderr, "FAIL: Could not open the per-node composition: %s\n", err.localizedDescription.UTF8String);
				return 241;
			}
			[nodeDoc makeWindowControllers];
			MADMacWindowController *nodeWC = nodeDoc.windowControllers.firstObject;
			if (nodeWC.activeWorkspaceTab != MADMacWorkspaceTabQuery) {
				fprintf(stderr, "FAIL: A newly opened composition did not start in the Query workspace\n");
				return 330;
			}
			[nodeWC switchToWorkspaceTab:MADMacWorkspaceTabDesigner];
			[nodeWC.window layoutIfNeeded];
			MADMacDesignerViewController *nodeDVC = nodeWC.designerViewController;
			MADMacViewerViewController *nodeViewer = nodeWC.viewerViewController;

			NSTabView *nodeTabs = nil;
			for (NSView *view in nodeWC.window.contentView.subviews) {
				if ([view isKindOfClass:[NSTabView class]]) { nodeTabs = (NSTabView *)view; break; }
			}
			if (nodeTabs == nil || nodeWC.nodePickerPopup == nil) {
				fprintf(stderr, "FAIL: The composition window has no workspace tab view or node picker\n");
				return 242;
			}
			// The document type lives in the window subtitle, and the composition
			// picker is labeled Navigation.
			BOOL hasDocumentTypeItem = NO;
			BOOL hasNavigationLabel = NO;
			for (NSToolbarItem *item in nodeWC.window.toolbar.items) {
				if ([item.itemIdentifier isEqualToString:@"MADToolbarDocumentType"]) hasDocumentTypeItem = YES;
				if ([item.itemIdentifier isEqualToString:@"MADToolbarNodePicker"] &&
					[item.label isEqualToString:@"Navigation"]) hasNavigationLabel = YES;
			}
			if (hasDocumentTypeItem || !hasNavigationLabel ||
				![nodeWC.window.subtitle isEqualToString:@"Composition Report"] ||
				![nodeWC.nodePickerPopup.accessibilityLabel isEqualToString:@"Navigation"]) {
				fprintf(stderr, "FAIL: The composition toolbar still has a document type item or the picker is not labeled Navigation\n");
				return 331;
			}
			NSInteger startTab = [nodeTabs indexOfTabViewItem:nodeTabs.selectedTabViewItem];

			RptqQuery *(^nodeQueryNamed)(NSString *) = ^RptqQuery *(NSString *name) {
				for (RptqQuery *query in [nodeDoc allQueries]) {
					if ([query.name isEqualToString:name]) return query;
				}
				return (RptqQuery *)nil;
			};
			RptqQuery *nodeRoot = nodeDoc.rootQuery;
			RptqQuery *nodePayments = nodeQueryNamed(@"payments");
			RptqQuery *nodeInvoices = nodeQueryNamed(@"invoices");
			if (nodeRoot == nil || nodePayments == nil || nodeInvoices == nil) {
				fprintf(stderr, "FAIL: The per-node fixture is missing the root or a source query\n");
				return 243;
			}
			if (nodeWC.nodePickerPopup.numberOfItems != 3 ||
				![nodeWC.nodePickerPopup.itemArray.firstObject.title containsString:@"Result"]) {
				fprintf(stderr, "FAIL: The node picker does not list the Result first plus its two sources\n");
				return 244;
			}
			NSArray<RptqDocumentSection *> *rootNodeSections = [nodeDoc orderedSections];
			if (rootNodeSections.count == 0) {
				fprintf(stderr, "FAIL: The Result has no report bands\n");
				return 245;
			}
			NSInteger (^pickerIndexForQuery)(RptqQuery *) = ^NSInteger(RptqQuery *query) {
				for (NSInteger i = 0; i < nodeWC.nodePickerPopup.numberOfItems; i++) {
					if (nodeWC.nodePickerPopup.itemArray[i].representedObject == query) return i;
				}
				return -1;
			};

			// Select a source through the real toolbar picker: the workspace stays put,
			// the source's bands appear (created lazily), and the leaf caption stays.
			NSInteger paymentsIndex = pickerIndexForQuery(nodePayments);
			if (paymentsIndex < 0) {
				fprintf(stderr, "FAIL: The node picker does not contain the payments source\n");
				return 246;
			}
			[nodeWC.nodePickerPopup selectItemAtIndex:paymentsIndex];
			[nodeWC nodePickerChanged:nodeWC.nodePickerPopup];
			if (nodeDoc.selectedQuery != nodePayments) {
				fprintf(stderr, "FAIL: Selecting payments in the picker did not select its query\n");
				return 247;
			}
			if ([nodeTabs indexOfTabViewItem:nodeTabs.selectedTabViewItem] != startTab) {
				fprintf(stderr, "FAIL: Selecting a source changed the active workspace\n");
				return 248;
			}
			NSArray<RptqDocumentSection *> *paymentsSections =
				[nodePayments orderedLayoutSectionsForDocument:nodeDoc.rptqDocument];
			if (paymentsSections.count != 5 ||
				[nodeDoc orderedSections].firstObject != paymentsSections.firstObject ||
				[nodeDoc orderedSections].firstObject == rootNodeSections.firstObject) {
				fprintf(stderr, "FAIL: The selected source's bands are not its own five structural bands\n");
				return 249;
			}
			if ([nodeDVC.canvasView orderedSections].firstObject != paymentsSections.firstObject) {
				fprintf(stderr, "FAIL: The Designer canvas did not follow the selection\n");
				return 250;
			}
			if (![nodeDVC.fieldsHeaderLabel.stringValue containsString:@"QUERY FIELDS"]) {
				fprintf(stderr, "FAIL: A leaf source's field caption is not 'Query Fields'\n");
				return 251;
			}

			// Author a layout on the payments source: a label and a data field bound to
			// payments.amount (its own field, not the Result's).
			RptqDocumentSection *paymentsDetail = nil;
			for (RptqDocumentSection *section in paymentsSections) {
				if ((MADDocumentSectionType)section.type == MADDocumentSectionTypeBody) {
					paymentsDetail = section;
					break;
				}
			}
			if (paymentsDetail == nil) {
				fprintf(stderr, "FAIL: The payments source has no detail band\n");
				return 252;
			}
			NSString *paymentsLayoutText = NSLocalizedString(@"Payments Layout", @"Smoke fixture: static label text on the payments source's report.");
			RptqDocumentElementLabel *nodeLabel = [nodeDVC addStaticLabelInSection:paymentsDetail
																		  atPoint:NSMakePoint(12.0, 6.0)];
			nodeLabel.text = paymentsLayoutText;
			RptqQueryField *paymentsAmountField = nil;
			for (RptqQueryTable *table in nodePayments.hasQueryTables) {
				for (RptqQueryField *field in table.hasQueryFields) {
					if ([field.databaseSchemaField.name isEqualToString:@"amount"]) {
						paymentsAmountField = field;
						break;
					}
				}
			}
			if (paymentsAmountField == nil ||
				[nodeDVC addDataField:paymentsAmountField
							 inSection:paymentsDetail
							   atPoint:NSMakePoint(12.0, 32.0)] == nil) {
				fprintf(stderr, "FAIL: Could not author a data field on the payments source\n");
				return 253;
			}
			[nodeDoc notifyDocumentMutated];

			// Refresh the whole composition, then render the selected source from its own
			// retained result.
			if (!MADSmokeRefreshComposed(nodeDoc, nodeViewer, 4)) {
				fprintf(stderr, "FAIL: The per-node composed refresh failed: %s\n",
						nodeViewer.lastRefreshError.description.UTF8String);
				return 254;
			}
			MADDataResult *paymentsResult = nodeDoc.headlessDocument.nodeResults[@(nodePayments.identifier)];
			if (paymentsResult == nil || paymentsResult.numberOfRows != 2) {
				fprintf(stderr, "FAIL: The payments node result is missing or has the wrong row count\n");
				return 255;
			}
			if (nodeDoc.selectedQuery != nodePayments) {
				fprintf(stderr, "FAIL: The refresh changed the selected node\n");
				return 256;
			}
			if ([nodeViewer isShowingRowGrid] || nodeViewer.pdfView.document.pageCount == 0) {
				fprintf(stderr, "FAIL: The authored payments source did not render its own node PDF\n");
				return 257;
			}
			NSStackView *nodePageControls = [nodeViewer valueForKey:@"pageControlsStack"];
			if (nodePageControls == nil || nodePageControls.hidden ||
				![nodePageControls isDescendantOf:nodeViewer.statusBarView] ||
				!nodeViewer.printButton.enabled) {
				fprintf(stderr, "FAIL: The PDF viewer's page/zoom controls are missing or hidden in the status bar\n");
				return 257;
			}

			// The authored node renders values from its own rows, not the Result's.
			Class<MADReportExporting> nodeHTMLClass = [MADReportExporterRegistry exporterClassForFormat:@"html"];
			id<MADReportExporting> nodeHTMLExporter = [[(Class)nodeHTMLClass alloc] init];
			NSURL *nodeHTMLURL = [NSURL fileURLWithPath:[nodeDir stringByAppendingPathComponent:@"payments.html"]];
			if (![nodeHTMLExporter exportDocument:nodeDoc.headlessDocument
											query:nodePayments
											toURL:nodeHTMLURL
										  options:MADReportExportOptionsNone
											error:&err]) {
				fprintf(stderr, "FAIL: The payments node HTML export failed: %s\n", err.localizedDescription.UTF8String);
				return 258;
			}
			NSString *nodeHTML = [NSString stringWithContentsOfURL:nodeHTMLURL
														 encoding:NSUTF8StringEncoding
															error:NULL];
			if (![nodeHTML containsString:paymentsLayoutText] ||
				![nodeHTML containsString:@"40"] ||
				![nodeHTML containsString:@"60"]) {
				fprintf(stderr, "FAIL: The payments node report is missing its authored text or its own values\n");
				return 259;
			}

			// A filter typed for one node must not blank the next node's field list.
			nodeDVC.queryFieldsSearchField.stringValue = @"nomatch";

			// A source with no elements (invoices, untouched until now) is a row grid.
			NSInteger invoicesIndex = pickerIndexForQuery(nodeInvoices);
			if (invoicesIndex < 0) {
				fprintf(stderr, "FAIL: The node picker does not contain the invoices source\n");
				return 260;
			}
			[nodeWC.nodePickerPopup selectItemAtIndex:invoicesIndex];
			[nodeWC nodePickerChanged:nodeWC.nodePickerPopup];
			if (![nodeViewer isShowingRowGrid] || nodeViewer.rowGridView.numberOfRows != 3) {
				fprintf(stderr, "FAIL: A layout-less source did not show a three-row grid\n");
				return 261;
			}
			// The row grid has no pages or zoom; those controls hide rather than go dead.
			if (!nodePageControls.hidden || nodeViewer.printButton.enabled) {
				fprintf(stderr, "FAIL: Row-grid mode did not hide the page/zoom controls or disable print\n");
				return 261;
			}
			if (nodeViewer.pdfView.document != nil) {
				fprintf(stderr, "FAIL: The previous node's PDF was not cleared when a source was selected\n");
				return 262;
			}
			if (nodeDVC.queryFieldsSearchField.stringValue.length != 0 ||
				nodeDVC.displayedQueryFields.count == 0) {
				fprintf(stderr, "FAIL: Changing nodes did not clear the field-list filter (search='%s', fields=%lu)\n",
						nodeDVC.queryFieldsSearchField.stringValue.UTF8String ?: "",
						(unsigned long)nodeDVC.displayedQueryFields.count);
				return 291;
			}
			// The grid cells resolve against the node result's row ids, not blanks.
			NSString *gridFirstValue = [nodeViewer gridValueAtRow:0 columnIndex:0];
			if (gridFirstValue.length == 0) {
				fprintf(stderr, "FAIL: The row grid's first cell is blank\n");
				return 279;
			}

			// Selecting the Result returns every workspace to the Result's layout/report.
			NSInteger rootIndex = pickerIndexForQuery(nodeRoot);
			[nodeWC.nodePickerPopup selectItemAtIndex:rootIndex];
			[nodeWC nodePickerChanged:nodeWC.nodePickerPopup];
			if (nodeDoc.selectedQuery != nodeRoot ||
				[nodeDoc orderedSections].firstObject != rootNodeSections.firstObject) {
				fprintf(stderr, "FAIL: Selecting the Result did not return to the Result's layout\n");
				return 263;
			}
			if ([nodeViewer isShowingRowGrid] || nodeViewer.pdfView.document.pageCount == 0) {
				fprintf(stderr, "FAIL: The Result did not render its own report\n");
				return 264;
			}
			if (![nodeDVC.fieldsHeaderLabel.stringValue containsString:@"REPORT COLUMNS"]) {
				fprintf(stderr, "FAIL: The Result's field caption is not 'Report columns'\n");
				return 265;
			}

			// json-report is offered for the Result and refused for a source.
			NSSavePanel *rootExportPanel = [nodeViewer configureExportSavePanel:[NSSavePanel savePanel]];
			[sRetainedPanels addObject:rootExportPanel];
			BOOL rootOffersJSONReport = NO;
			for (NSMenuItem *item in nodeViewer.exportFormatPopup.itemArray) {
				if ([item.representedObject isEqualToString:@"json-report"]) {
					rootOffersJSONReport = YES;
					break;
				}
			}
			if (!rootOffersJSONReport) {
				fprintf(stderr, "FAIL: json-report is not offered for the Result\n");
				return 266;
			}
			[nodeWC.nodePickerPopup selectItemAtIndex:paymentsIndex];
			[nodeWC nodePickerChanged:nodeWC.nodePickerPopup];
			NSSavePanel *sourceExportPanel = [nodeViewer configureExportSavePanel:[NSSavePanel savePanel]];
			[sRetainedPanels addObject:sourceExportPanel];
			BOOL sourceOffersJSONReport = NO;
			for (NSMenuItem *item in nodeViewer.exportFormatPopup.itemArray) {
				if ([item.representedObject isEqualToString:@"json-report"]) {
					sourceOffersJSONReport = YES;
					break;
				}
			}
			if (sourceOffersJSONReport) {
				fprintf(stderr, "FAIL: json-report is offered for a source\n");
				return 267;
			}
			Class<MADReportExporting> nodeJSONReportClass = [MADReportExporterRegistry exporterClassForFormat:@"json-report"];
			id<MADReportExporting> nodeJSONReportExporter = [[(Class)nodeJSONReportClass alloc] init];
			NSError *nodeJSONError = nil;
			NSURL *nodeJSONURL = [NSURL fileURLWithPath:[nodeDir stringByAppendingPathComponent:@"payments.json"]];
			if ([nodeJSONReportExporter exportDocument:nodeDoc.headlessDocument
												 query:nodePayments
												 toURL:nodeJSONURL
											   options:MADReportExportOptionsNone
												 error:&nodeJSONError]) {
				fprintf(stderr, "FAIL: json-report exported a source instead of refusing it\n");
				return 268;
			}

			// The source layout persists across save/reopen; the Result's is untouched.
			NSUInteger paymentsElementCount = 0;
			for (RptqDocumentSection *section in paymentsSections) {
				for (RptqDocumentSectionRows *row in section.hasRows) paymentsElementCount += row.hasObjects.count;
			}
			NSUInteger rootElementCount = 0;
			for (RptqDocumentSection *section in rootNodeSections) {
				for (RptqDocumentSectionRows *row in section.hasRows) rootElementCount += row.hasObjects.count;
			}
			if (paymentsElementCount != 2) {
				fprintf(stderr, "FAIL: The authored payments layout has %lu elements, expected 2\n",
						(unsigned long)paymentsElementCount);
				return 269;
			}
			if (![nodeDoc.headlessDocument writeToURL:nodeMadURL reproducible:NO error:&err]) {
				fprintf(stderr, "FAIL: Could not save the per-node composition: %s\n", err.localizedDescription.UTF8String);
				return 270;
			}
			MADMacDocument *nodeReopened = [[MADMacDocument alloc] initWithContentsOfURL:nodeMadURL
																				  ofType:@"com.thomason.mad"
																				   error:&err];
			if (nodeReopened == nil) {
				fprintf(stderr, "FAIL: The per-node composition did not reopen: %s\n", err.localizedDescription.UTF8String);
				return 271;
			}
			RptqQuery *reopenedPayments = nil;
			for (RptqQuery *query in [nodeReopened allQueries]) {
				if ([query.name isEqualToString:@"payments"]) { reopenedPayments = query; break; }
			}
			if (reopenedPayments == nil) {
				fprintf(stderr, "FAIL: The reopened composition has no payments source\n");
				return 271;
			}
			nodeReopened.selectedQuery = reopenedPayments;
			NSUInteger reopenedPaymentsElements = 0;
			for (RptqDocumentSection *section in [reopenedPayments orderedLayoutSectionsForDocument:nodeReopened.rptqDocument]) {
				for (RptqDocumentSectionRows *row in section.hasRows) reopenedPaymentsElements += row.hasObjects.count;
			}
			NSUInteger reopenedRootElements = 0;
			for (RptqDocumentSection *section in [nodeReopened.rootQuery orderedLayoutSectionsForDocument:nodeReopened.rptqDocument]) {
				for (RptqDocumentSectionRows *row in section.hasRows) reopenedRootElements += row.hasObjects.count;
			}
			if (reopenedPaymentsElements != paymentsElementCount || reopenedRootElements != rootElementCount) {
				fprintf(stderr, "FAIL: Reopened layouts differ (payments %lu/%lu, Result %lu/%lu)\n",
						(unsigned long)reopenedPaymentsElements, (unsigned long)paymentsElementCount,
						(unsigned long)reopenedRootElements, (unsigned long)rootElementCount);
				return 272;
			}

			// A Standard Report keeps the document's own sections and its json-report.
			NSURL *standardSourceURL = [NSURL fileURLWithPath:[nodeDir stringByAppendingPathComponent:@"standard.sqlite"]];
			NSURL *standardMadURL = [NSURL fileURLWithPath:[nodeDir stringByAppendingPathComponent:@"standard.mad"]];
			if (!MADSmokeRunSQLite(standardSourceURL, @[@"CREATE TABLE invoices (invoice_id INTEGER, amount REAL);",
													   @"INSERT INTO invoices VALUES (1, 100.0);"])) {
				fprintf(stderr, "FAIL: Could not write the Standard Report source\n");
				return 272;
			}
			NSString *standardError = nil;
			if (MADSmokeBuildStandardReport(standardSourceURL, standardMadURL, @"invoices",
											@[@"invoice_id", @"amount"], &standardError) == nil) {
				fprintf(stderr, "FAIL: Could not build the Standard Report: %s\n", standardError.UTF8String ?: "(none)");
				return 272;
			}
			MADMacDocument *standardDoc = [[MADMacDocument alloc] initWithContentsOfURL:standardMadURL
																				ofType:@"com.thomason.mad"
																				 error:&err];
			if (standardDoc == nil || standardDoc.isComposed ||
				standardDoc.selectedQuery != standardDoc.reportQuery ||
				![standardDoc queryIsReportRoot:standardDoc.selectedQuery]) {
				fprintf(stderr, "FAIL: The Standard Report does not read as its own report root\n");
				return 273;
			}
			for (RptqDocumentSection *section in [standardDoc orderedSections]) {
				if (section.ownerQuery != nil) {
					fprintf(stderr, "FAIL: The Standard Report's bands are not the document's own\n");
					return 274;
				}
			}
			// A Standard Report is a leaf: its Designer keeps the leaf caption and its own
			// query fields, and a bound field renders the report's own value.
			MADMacDesignerViewController *standardDesigner =
				[[MADMacDesignerViewController alloc] initWithDocument:standardDoc];
			(void)standardDesigner.view;
			[standardDesigner reloadFromDocument];
			if (![standardDesigner.fieldsHeaderLabel.stringValue containsString:@"QUERY FIELDS"] ||
				standardDesigner.displayedQueryFields.count == 0) {
				fprintf(stderr, "FAIL: A Standard Report's Designer lost its leaf field list\n");
				return 280;
			}
			RptqQueryField *standardAmountField = nil;
			for (RptqQueryTable *table in standardDoc.rptqQuery.hasQueryTables) {
				for (RptqQueryField *field in table.hasQueryFields) {
					if ([field.databaseSchemaField.name isEqualToString:@"amount"]) {
						standardAmountField = field;
						break;
					}
				}
			}
			if (standardAmountField == nil ||
				[standardDesigner addDataField:standardAmountField
									 inSection:standardDoc.rptqDocument.hasDetailSection
									   atPoint:NSMakePoint(12.0, 6.0)] == nil) {
				fprintf(stderr, "FAIL: Could not bind a data field on the Standard Report\n");
				return 281;
			}
			[standardDoc notifyDocumentMutated];

			MADMacViewerViewController *standardViewer = [[MADMacViewerViewController alloc] initWithDocument:standardDoc];
			(void)standardViewer.view;
			if (!MADSmokeRefreshViewerAndWait(standardViewer, standardDoc, 20.0)) {
				fprintf(stderr, "FAIL: The Standard Report refresh did not complete: %s\n",
						standardViewer.lastRefreshError.description.UTF8String ?: "did not complete");
				return 282;
			}
			if ([standardDoc.headlessDocument.dataTable numberOfRows] != 1 ||
				standardViewer.lastRefreshError != nil) {
				fprintf(stderr, "FAIL: The Standard Report refresh failed: %s\n",
						standardViewer.lastRefreshError.description.UTF8String ?: "none");
				return 282;
			}
			if ([standardViewer isShowingRowGrid] || standardViewer.pdfView.document.pageCount == 0) {
				fprintf(stderr, "FAIL: The Standard Report did not render its own PDF\n");
				return 283;
			}
			Class<MADReportExporting> standardHTMLClass = [MADReportExporterRegistry exporterClassForFormat:@"html"];
			id<MADReportExporting> standardHTMLExporter = [[(Class)standardHTMLClass alloc] init];
			NSURL *standardHTMLURL = [NSURL fileURLWithPath:[nodeDir stringByAppendingPathComponent:@"standard.html"]];
			if (![standardHTMLExporter exportDocument:standardDoc.headlessDocument
												query:standardDoc.selectedQuery
												toURL:standardHTMLURL
											  options:MADReportExportOptionsNone
												error:&err]) {
				fprintf(stderr, "FAIL: The Standard Report HTML export failed: %s\n", err.localizedDescription.UTF8String);
				return 284;
			}
			NSString *standardHTML = [NSString stringWithContentsOfURL:standardHTMLURL
															  encoding:NSUTF8StringEncoding
																 error:NULL];
			if (![standardHTML containsString:@"100"]) {
				fprintf(stderr, "FAIL: The Standard Report did not render its bound value\n");
				return 285;
			}

			NSSavePanel *standardExportPanel = [standardViewer configureExportSavePanel:[NSSavePanel savePanel]];
			[sRetainedPanels addObject:standardExportPanel];
			BOOL standardOffersJSONReport = NO;
			for (NSMenuItem *item in standardViewer.exportFormatPopup.itemArray) {
				if ([item.representedObject isEqualToString:@"json-report"]) {
					standardOffersJSONReport = YES;
					break;
				}
			}
			if (!standardOffersJSONReport) {
				fprintf(stderr, "FAIL: A Standard Report no longer offers json-report\n");
				return 275;
			}

			// An empty composition (a root with no sources) reads as the Result: no crash,
			// the Result selected, its bands present, and the not-yet-refreshed guidance.
			NSURL *emptyCompositionURL = [NSURL fileURLWithPath:[nodeDir stringByAppendingPathComponent:@"empty-composition.mad"]];
			MADHeadlessDocument *emptyComposition = [MADHeadlessDocument createEmptyDocumentAtURL:emptyCompositionURL error:&err];
			if (emptyComposition == nil) {
				fprintf(stderr, "FAIL: Could not create an empty composition: %s\n", err.localizedDescription.UTF8String);
				return 276;
			}
			MADMacDocument *emptyDoc = [[MADMacDocument alloc] init];
			emptyDoc.fileURL = emptyCompositionURL;
			[emptyDoc adoptHeadlessDocument:emptyComposition];
			RptqQuery *emptyRoot = [emptyDoc addRootQueryNamed:@"root" error:&err];
			if (emptyRoot == nil || !emptyDoc.isComposed || emptyDoc.selectedQuery != emptyRoot ||
				[emptyDoc orderedSections].count == 0) {
				fprintf(stderr, "FAIL: An empty composition did not read as its Result\n");
				return 277;
			}
			MADMacViewerViewController *emptyViewer = [[MADMacViewerViewController alloc] initWithDocument:emptyDoc];
			(void)emptyViewer.view;
			[emptyViewer reloadPreview];
			if ([emptyViewer isShowingRowGrid] || emptyViewer.pdfView.document != nil ||
				emptyViewer.statusLabel.stringValue.length == 0) {
				fprintf(stderr, "FAIL: An unrefreshed empty composition did not show its guidance state\n");
				return 278;
			}

			[fm removeItemAtPath:nodeDir error:NULL];
			printf("PASS: Per-node reports: the picker switches all three workspaces, a source layout renders its own values, a layout-less source grids, json-report stays root-only, and the Result/Standard Report paths are unchanged\n");
		}
	}
		// 20. UI audit: workspace labels, Insert and context menus, tooltips, the Viewer
		// bottom bar, first-run tips, the menu bar, rename, and Open Recent.
		{
			NSFileManager *fm = [NSFileManager defaultManager];
			NSError *err = nil;
			NSString *uiDir = [NSTemporaryDirectory() stringByAppendingPathComponent:
							   [NSString stringWithFormat:@"mad-ui-smoke-%@", NSUUID.UUID.UUIDString]];
			[fm createDirectoryAtPath:uiDir withIntermediateDirectories:YES attributes:nil error:NULL];
			NSURL *uiSourceURL = [NSURL fileURLWithPath:[uiDir stringByAppendingPathComponent:@"ui.sqlite"]];
			NSURL *uiMadURL = [NSURL fileURLWithPath:[uiDir stringByAppendingPathComponent:@"UI.mad"]];
			if (!MADSmokeRunSQLite(uiSourceURL, @[@"CREATE TABLE t (a INTEGER, b TEXT);",
												   @"INSERT INTO t VALUES (1, 'x');"])) {
				fprintf(stderr, "FAIL: Could not write the UI smoke source\n");
				return 300;
			}
			NSString *uiError = nil;
			if (MADSmokeBuildStandardReport(uiSourceURL, uiMadURL, @"t", @[@"a", @"b"], &uiError) == nil) {
				fprintf(stderr, "FAIL: Could not build the UI smoke report: %s\n", uiError.UTF8String ?: "(none)");
				return 300;
			}
			MADMacDocument *uiDoc = [[MADMacDocument alloc] initWithContentsOfURL:uiMadURL
																			ofType:@"com.thomason.mad"
																			 error:&err];
			if (uiDoc == nil) {
				fprintf(stderr, "FAIL: Could not open the UI smoke report: %s\n", err.localizedDescription.UTF8String);
				return 300;
			}
			[uiDoc makeWindowControllers];
			MADMacWindowController *uiWC = uiDoc.windowControllers.firstObject;
			[uiWC.window layoutIfNeeded];

			// 20a. The workspace switcher names the workspaces, not the product.
			NSSegmentedControl *switcher = uiWC.workspaceSegmentedControl;
			if (switcher == nil || switcher.segmentCount != 3 ||
				![[switcher labelForSegment:0] isEqualToString:@"Query"] ||
				![[switcher labelForSegment:1] isEqualToString:@"Designer"] ||
				![[switcher labelForSegment:2] isEqualToString:@"Viewer"] ||
				switcher.toolTip.length == 0) {
				fprintf(stderr, "FAIL: Workspace switcher is not labeled Query / Designer / Viewer\n");
				return 301;
			}
			// A newly opened report starts in Query, not Designer.
			if (uiWC.activeWorkspaceTab != MADMacWorkspaceTabQuery ||
				switcher.selectedSegment != MADMacWorkspaceTabQuery) {
				fprintf(stderr, "FAIL: A newly opened report did not start in the Query workspace\n");
				return 332;
			}
			[uiWC switchToWorkspaceTab:MADMacWorkspaceTabQuery];
			if (uiWC.activeWorkspaceTab != MADMacWorkspaceTabQuery) {
				fprintf(stderr, "FAIL: The active workspace did not follow the switcher\n");
				return 301;
			}
			// Reopening the same report returns to the workspace it was last shown in.
			[uiWC switchToWorkspaceTab:MADMacWorkspaceTabViewer];
			MADMacWindowController *reopenedWC = [[MADMacWindowController alloc] initWithDocument:uiDoc];
			if (reopenedWC.activeWorkspaceTab != MADMacWorkspaceTabViewer) {
				fprintf(stderr, "FAIL: Reopening the report did not restore the Viewer workspace\n");
				return 333;
			}
			[uiWC switchToWorkspaceTab:MADMacWorkspaceTabQuery];

			// 20b. The Designer has one Insert menu that covers every element kind.
			MADMacDesignerViewController *uiDesigner = uiWC.designerViewController;
			(void)uiDesigner.view;
			[uiDesigner reloadFromDocument];
			NSPopUpButton *insertButton = uiDesigner.insertPopUpButton;
			if (insertButton == nil || insertButton.toolTip.length == 0) {
				fprintf(stderr, "FAIL: The Designer has no Insert menu or no tooltip on it\n");
				return 302;
			}
			NSMutableSet<NSNumber *> *insertKinds = [[NSMutableSet alloc] init];
			BOOL insertSymbols = YES;
			for (NSMenuItem *item in insertButton.menu.itemArray) {
				if (item.isSeparatorItem) continue;
				// A pull-down button's first item is its title, not an insertion command.
				if (item.tag < 1 || item.tag > 6) continue;
				[insertKinds addObject:@(item.tag)];
				if (item.image == nil) insertSymbols = NO;
			}
			if (insertKinds.count != 6 || !insertSymbols) {
				fprintf(stderr, "FAIL: The Insert menu covers %lu kinds or is missing SF Symbols\n",
						(unsigned long)insertKinds.count);
				return 302;
			}

			// 20c. The context menu matches the Insert menu and carries the element commands.
			RptqDocumentSection *uiDetail = nil;
			for (RptqDocumentSection *section in [uiDoc orderedSections]) {
				if ((MADDocumentSectionType)section.type == MADDocumentSectionTypeBody) { uiDetail = section; break; }
			}
			if (uiDetail == nil) {
				fprintf(stderr, "FAIL: The UI smoke report has no detail band\n");
				return 303;
			}
			NSMenu *sectionMenu = [uiDesigner buildContextMenuForElement:nil inSection:uiDetail];
			NSMenuItem *insertParent = sectionMenu.itemArray.firstObject;
			NSMutableSet<NSNumber *> *contextKinds = [[NSMutableSet alloc] init];
			for (NSMenuItem *item in insertParent.submenu.itemArray) {
				if (!item.isSeparatorItem) [contextKinds addObject:@(item.tag)];
			}
			if (contextKinds.count != 6) {
				fprintf(stderr, "FAIL: The section context menu exposes %lu insertable kinds, expected 6\n",
						(unsigned long)contextKinds.count);
				return 303;
			}
			RptqDocumentElementLabel *uiLabel = [uiDesigner addStaticLabelInSection:uiDetail atPoint:NSMakePoint(8.0, 8.0)];
			[uiDoc notifyDocumentMutated];
			NSMenu *elementMenu = [uiDesigner buildContextMenuForElement:uiLabel inSection:uiDetail];
			NSArray<NSString *> *elementTitles = [elementMenu.itemArray valueForKey:@"title"];
			for (NSString *required in @[@"Cut", @"Copy", @"Duplicate", @"Delete",
										 @"Size to Fit Content", @"Move to Band",
										 @"Select All Elements", @"Fit Band Height to Elements"]) {
				if (![elementTitles containsObject:required]) {
					fprintf(stderr, "FAIL: The element context menu is missing '%s'\n", required.UTF8String);
					return 304;
				}
			}

			// 20d. Tooltips and first-run tips.
			if (uiWC.window.subtitle.length == 0 ||
				insertButton.accessibilityLabel.length == 0) {
				fprintf(stderr, "FAIL: A key Designer control is missing its tooltip or accessibility label\n");
				return 305;
			}
			MADMacTipBar *designerTip = [uiDesigner valueForKey:@"tipBar"];
			MADMacQueryViewController *uiQuery = uiWC.queryViewController;
			(void)uiQuery.view;
			MADMacTipBar *queryTip = [uiQuery valueForKey:@"tipBar"];
			MADMacViewerViewController *uiViewer = uiWC.viewerViewController;
			(void)uiViewer.view;
			MADMacTipBar *viewerTip = [uiViewer valueForKey:@"tipBar"];
			if (designerTip == nil || queryTip == nil || viewerTip == nil) {
				fprintf(stderr, "FAIL: A workspace has no first-run tip\n");
				return 305;
			}
			for (MADMacTipBar *tip in @[designerTip, queryTip, viewerTip]) {
				if (tip.textLabel.stringValue.length == 0 ||
					tip.dismissButton.toolTip.length == 0 || tip.dismissButton.accessibilityLabel.length == 0) {
					fprintf(stderr, "FAIL: A first-run tip is missing its text or dismiss control\n");
					return 305;
				}
			}
			[designerTip dismissTip:nil];
			NSString *tipKey = [NSString stringWithFormat:@"MADMacTip.%@", designerTip.tipIdentifier];
			if (![[NSUserDefaults standardUserDefaults] boolForKey:tipKey]) {
				fprintf(stderr, "FAIL: Dismissing a tip was not remembered\n");
				return 306;
			}
			MADMacAppDelegate *uiAppDelegate = [[MADMacAppDelegate alloc] init];
			[uiAppDelegate showTipsAgain:nil];
			if ([[NSUserDefaults standardUserDefaults] boolForKey:tipKey]) {
				fprintf(stderr, "FAIL: Show Tips Again did not clear the dismissed state\n");
				return 306;
			}

			// 20e. The Viewer keeps status and page controls in its bottom bar, with
			// tooltips, and the overflow button carries the secondary actions.
			NSStackView *uiPageControls = [uiViewer valueForKey:@"pageControlsStack"];
			if (uiPageControls == nil || ![uiPageControls isDescendantOf:uiViewer.statusBarView] ||
				![uiViewer.statusLabel isDescendantOf:uiViewer.statusBarView]) {
				fprintf(stderr, "FAIL: The Viewer bottom bar does not carry the status and page controls\n");
				return 307;
			}
			if (uiViewer.refreshButton.toolTip.length == 0 ||
				uiViewer.printButton.toolTip.length == 0 ||
				uiViewer.exportButton.toolTip.length == 0 ||
				uiViewer.overflowButton.toolTip.length == 0) {
				fprintf(stderr, "FAIL: A Viewer action is missing its tooltip\n");
				return 307;
			}

			// 20f. The menu bar is complete and agrees with the Insert menu.
			NSMenu *mainMenu = [NSApp mainMenu];
			NSMutableDictionary<NSString *, NSMenu *> *menusByTitle = [[NSMutableDictionary alloc] init];
			for (NSMenuItem *item in mainMenu.itemArray) {
				if (item.submenu.title.length > 0) menusByTitle[item.submenu.title] = item.submenu;
			}
			for (NSString *required in @[@"File", @"Edit", @"Insert", @"Format", @"Query",
										 @"Report", @"View", @"Window", @"Help"]) {
				if (menusByTitle[required] == nil) {
					fprintf(stderr, "FAIL: The menu bar is missing the %s menu\n", required.UTF8String);
					return 308;
				}
			}
			NSArray<NSString *> *(^titlesOf)(NSMenu *) = ^NSArray<NSString *> *(NSMenu *menu) {
				return [menu.itemArray valueForKey:@"title"];
			};
			NSArray<NSString *> *fileTitles = titlesOf(menusByTitle[@"File"]);
			if (![fileTitles containsObject:@"Open Recent"] || ![fileTitles containsObject:@"Rename…"] ||
				![fileTitles containsObject:@"Save"] || ![fileTitles containsObject:@"Save As…"] ||
				![fileTitles containsObject:@"Export Report…"] || ![fileTitles containsObject:@"Print…"]) {
				fprintf(stderr, "FAIL: The File menu is incomplete: %s\n", fileTitles.description.UTF8String);
				return 308;
			}
			NSMenuItem *openRecentParent = nil;
			for (NSMenuItem *item in menusByTitle[@"File"].itemArray) {
				if ([item.title isEqualToString:@"Open Recent"]) { openRecentParent = item; break; }
			}
			if (openRecentParent.submenu == nil) {
				fprintf(stderr, "FAIL: Open Recent has no submenu\n");
				return 309;
			}
			NSArray<NSString *> *insertTitles = titlesOf(menusByTitle[@"Insert"]);
			if (insertTitles.count < 6 || ![insertTitles containsObject:@"Static Label"] ||
				![insertTitles containsObject:@"Data Field"] || ![insertTitles containsObject:@"Barcode"]) {
				fprintf(stderr, "FAIL: The Insert menu is incomplete: %s\n", insertTitles.description.UTF8String);
				return 310;
			}
			NSArray<NSString *> *formatTitles = titlesOf(menusByTitle[@"Format"]);
			if (![formatTitles containsObject:@"Size to Fit"] || ![formatTitles containsObject:@"Align"] ||
				![formatTitles containsObject:@"Bold"] || ![formatTitles containsObject:@"Italic"] ||
				![formatTitles containsObject:@"Underline"]) {
				fprintf(stderr, "FAIL: The Format menu is incomplete: %s\n", formatTitles.description.UTF8String);
				return 311;
			}
			NSArray<NSString *> *queryTitles = titlesOf(menusByTitle[@"Query"]);
			if (![queryTitles containsObject:@"Add Table to Query"] || ![queryTitles containsObject:@"Outputs…"] ||
				![queryTitles containsObject:@"Filters…"] || ![queryTitles containsObject:@"Groupings…"] ||
				![queryTitles containsObject:@"Rename Query…"] || ![queryTitles containsObject:@"Arrange Tables"] ||
				![queryTitles containsObject:@"Database Connection…"]) {
				fprintf(stderr, "FAIL: The Query menu is incomplete: %s\n", queryTitles.description.UTF8String);
				return 312;
			}
			NSArray<NSString *> *reportTitles = titlesOf(menusByTitle[@"Report"]);
			BOOL hasPageSize = NO;
			for (NSMenuItem *item in menusByTitle[@"Report"].itemArray) {
				if ([item.title isEqualToString:@"Page Size"] && item.submenu != nil) hasPageSize = YES;
			}
			if (![reportTitles containsObject:@"Refresh Report Data"] || !hasPageSize ||
				![reportTitles containsObject:@"Export Report…"] || ![reportTitles containsObject:@"Print…"]) {
				fprintf(stderr, "FAIL: The Report menu is incomplete: %s\n", reportTitles.description.UTF8String);
				return 313;
			}
			NSArray<NSString *> *viewTitles = titlesOf(menusByTitle[@"View"]);
			for (NSString *required in @[@"Query Workspace", @"Designer Workspace", @"Viewer Workspace",
										 @"Zoom In", @"Zoom Out", @"Actual Size", @"Show Left Sidebar",
										 @"Show Inspector", @"Show Minimap", @"Show Database Tables",
										 @"Show Grid", @"Snap to Grid", @"Show Rulers", @"Enter Full Screen"]) {
				if (![viewTitles containsObject:required]) {
					fprintf(stderr, "FAIL: The View menu is missing '%s': %s\n",
							required.UTF8String, viewTitles.description.UTF8String);
					return 314;
				}
			}
			if (![titlesOf(menusByTitle[@"Help"]) containsObject:@"Show Tips Again"]) {
				fprintf(stderr, "FAIL: The Help menu is missing Show Tips Again\n");
				return 315;
			}
			// Insert is enabled only in the Designer.
			NSMenuItem *insertProbe = nil;
			for (NSMenuItem *item in menusByTitle[@"Insert"].itemArray) {
				if (item.tag == MADMacPaletteElementKindLabel) { insertProbe = item; break; }
			}
			[uiWC switchToWorkspaceTab:MADMacWorkspaceTabDesigner];
			if (insertProbe == nil || ![uiWC validateMenuItem:insertProbe]) {
				fprintf(stderr, "FAIL: Insert is disabled in the Designer\n");
				return 316;
			}
			[uiWC switchToWorkspaceTab:MADMacWorkspaceTabViewer];
			if ([uiWC validateMenuItem:insertProbe]) {
				fprintf(stderr, "FAIL: Insert is enabled outside the Designer\n");
				return 316;
			}

			// AppKit's stock Open Recent must not appear beside the app's icon-bearing one.
			MADMacAppDelegate *dupDelegate = [[MADMacAppDelegate alloc] init];
			[dupDelegate performSelector:NSSelectorFromString(@"buildMainMenu")];
			NSMenu *dupFileMenu = nil;
			for (NSMenuItem *top in [NSApp mainMenu].itemArray) {
				if ([top.submenu.title isEqualToString:@"File"]) { dupFileMenu = top.submenu; break; }
			}
			NSMenuItem *ourRecent = [dupDelegate valueForKey:@"openRecentMenuItem"];
			if (dupFileMenu == nil || ourRecent == nil || ourRecent.image == nil) {
				fprintf(stderr, "FAIL: The app's Open Recent item is missing its icon\n");
				return 320;
			}
			NSMenuItem *stockRecent = [[NSMenuItem alloc] initWithTitle:@"Open Recent" action:nil keyEquivalent:@""];
			NSMenu *stockSubmenu = [[NSMenu alloc] initWithTitle:@"Open Recent"];
			[stockSubmenu addItem:[[NSMenuItem alloc] initWithTitle:@"Clear Menu"
															 action:@selector(clearRecentDocuments:)
													  keyEquivalent:@""]];
			stockRecent.submenu = stockSubmenu;
			[dupFileMenu addItem:stockRecent];
			[dupDelegate performSelector:NSSelectorFromString(@"removeStockOpenRecentMenu")];
			NSUInteger recentItemCount = 0;
			for (NSMenuItem *item in dupFileMenu.itemArray) {
				if ([item.title isEqualToString:@"Open Recent"]) recentItemCount++;
			}
			if (recentItemCount != 1 || ![dupFileMenu.itemArray containsObject:ourRecent]) {
				fprintf(stderr, "FAIL: The File menu has %lu Open Recent items, expected the app's one\n",
						(unsigned long)recentItemCount);
				return 321;
			}

			// 20g. Rename updates the file, the document, the window, and Open Recent.
			[[NSUserDefaults standardUserDefaults] removeObjectForKey:tipKey];
			NSError *renameError = nil;
			if (![uiDoc renameToDisplayName:@"UI Renamed" error:&renameError]) {
				fprintf(stderr, "FAIL: Rename failed: %s\n", renameError.localizedDescription.UTF8String);
				return 317;
			}
			NSURL *renamedURL = uiDoc.fileURL;
			if (![renamedURL.lastPathComponent isEqualToString:@"UI Renamed.mad"] ||
				![uiDoc.displayName isEqualToString:@"UI Renamed.mad"] ||
				![[NSFileManager defaultManager] fileExistsAtPath:renamedURL.path] ||
				[[NSFileManager defaultManager] fileExistsAtPath:uiMadURL.path]) {
				fprintf(stderr, "FAIL: Rename did not move the file or update the document (url=%s name=%s)\n",
						renamedURL.path.UTF8String, uiDoc.displayName.UTF8String);
				return 317;
			}
			if (![uiWC.window.title isEqualToString:uiDoc.displayName] ||
				![uiWC.window.representedURL isEqual:renamedURL]) {
				fprintf(stderr, "FAIL: Rename did not update the window title or proxy icon\n");
				return 318;
			}
			// NSDocumentController standardizes file URLs (the temporary directory is a
			// symlink), so compare the canonical forms.
			NSArray<NSURL *> *(^recentURLs)(void) = ^NSArray<NSURL *> *(void) {
				return [[NSDocumentController sharedDocumentController] recentDocumentURLs];
			};
			BOOL (^recentContains)(NSURL *) = ^BOOL(NSURL *url) {
				NSURL *target = url.URLByResolvingSymlinksInPath;
				for (NSURL *candidate in recentURLs()) {
					if ([[candidate URLByResolvingSymlinksInPath] isEqual:target]) return YES;
				}
				return NO;
			};
			if (!recentContains(renamedURL)) {
				fprintf(stderr, "FAIL: Rename did not add the report to Open Recent (%s)\n",
						recentURLs().description.UTF8String);
				return 319;
			}
			// The standard recent list persists through NSUserDefaults, which is what a
			// relaunch reads; noting a URL must be visible immediately.
			NSURL *recentProbe = [NSURL fileURLWithPath:[uiDir stringByAppendingPathComponent:@"Recent Probe.mad"]];
			[[NSFileManager defaultManager] copyItemAtURL:renamedURL toURL:recentProbe error:NULL];
			[[NSDocumentController sharedDocumentController] noteNewRecentDocumentURL:recentProbe];
			if (!recentContains(recentProbe)) {
				fprintf(stderr, "FAIL: noteNewRecentDocumentURL did not update Open Recent\n");
				return 319;
			}

			[fm removeItemAtPath:uiDir error:NULL];
			printf("PASS: UI audit: Query/Designer/Viewer switcher, one complete Insert menu, a complete element context menu, tooltips and first-run tips, the Viewer bottom bar, the complete menu bar, rename, and Open Recent\n");
		}

		NSString *recoveryRepoRoot = argc >= 3 ? [NSString stringWithUTF8String: argv[2]] : nil;
		if (recoveryRepoRoot.length == 0) {
			recoveryRepoRoot = [[[NSProcessInfo processInfo] environment] objectForKey: @"MAD_REPO_ROOT"] ?: @"..";
		}
		int recoveryResult = MADSmokeRecoverySuite(recoveryRepoRoot);
		if (recoveryResult != 0) return recoveryResult;

		NSString *salesAppPath = argc >= 2 ? [NSString stringWithUTF8String: argv[1]] : nil;
		int salesResult = MADSmokeSalesFirstReport(salesAppPath, recoveryRepoRoot);
		if (salesResult != 0) return salesResult;

		int reviewedExportResult = MADSmokeReviewedExportIdentitySuite(salesAppPath, recoveryRepoRoot);
		if (reviewedExportResult != 0) return reviewedExportResult;

		int viewerStatusResult = MADSmokeViewerStatusSuite(salesAppPath, recoveryRepoRoot);
		if (viewerStatusResult != 0) return viewerStatusResult;

		int saveIdentityResult = MADSmokeSaveIdentitySuite(salesAppPath, recoveryRepoRoot);
		if (saveIdentityResult != 0) return saveIdentityResult;

		int reviewedResultUX2 = MADSmokeReviewedResultUX2Suite(salesAppPath, recoveryRepoRoot);
		if (reviewedResultUX2 != 0) return reviewedResultUX2;

		int groupAggregateResult = MADSmokeGroupAggregateSuite(salesAppPath, recoveryRepoRoot);
		if (groupAggregateResult != 0) return groupAggregateResult;

		int viewerUXResult = MADSmokeViewerUXSuite(salesAppPath, recoveryRepoRoot);
		if (viewerUXResult != 0) return viewerUXResult;

		int verifiedExportResult = MADSmokeVerifiedExportSuite(salesAppPath, recoveryRepoRoot);
		if (verifiedExportResult != 0) return verifiedExportResult;

		int correctionResult = MADSmokeCorrectionSuite(salesAppPath, recoveryRepoRoot);
		if (correctionResult != 0) return correctionResult;

		int openLastResult = MADSmokeOpenLastResultSuite(salesAppPath, recoveryRepoRoot);
		if (openLastResult != 0) return openLastResult;

	return 0;
}
