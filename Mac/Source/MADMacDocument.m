//
//  MADMacDocument.m
//  MAD Designer (macOS)
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADMacDocument.h"
#import "MADMacVerifiedExport.h"
#import <os/log.h>
#import <MAD/MADDocumentRecoveryStore.h>
#import <MAD/MADExecutionDefinition.h>
#import <MAD/MADVerifiedResultDelivery.h>
#import <MAD/MADReportExporting.h>
#import <MAD/MADReportExporterRegistry.h>
#import <MAD/MADReportExportSource.h>
#import <MAD/MADReceiptV3.h>
#import <MAD/MADQLDocumentPersistence.h>
#import <MAD/MADQLDocumentAuthoring.h>
#import <MAD/MADQLDocumentRefresh.h>
#import <MAD/MADStore.h>
#import <MAD/MADPublication.h>
#import <MAD/MADPublicationReceipt.h>
#import <MAD/MADRefreshTelemetry.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabaseCredentals.h>
#import <MADFoundation/MADSHA256.h>
#import <MADFoundation/MADPrivateStorage.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/MADFileSystemPath.h>
#import <MADFoundation/madlog.h>
#import "MADMacWindowController.h"
#import "MADMacDocumentController.h"

#import <MADFoundation/MADCredential.h>
#import <MADFoundation/MADKeyChain.h>
#import <MADFoundation/MADOperation.h>
#import <MADFoundation/MADOperationQueue.h>
#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseConnection.h>
#import <MADAPI/MADDatabaseTable.h>
#import <MADAPI/MADDatabaseField.h>
#import <MADAPI/MADConnectionsPropertiesProtocol.h>
#import <MADAPI/MADDatabaseConnectionsPropertiesURLProtocol.h>
#import <MADSqlite3/MADDataTableFast.h>
#import <MADSqlite3/MADVerifiedRowAccess.h>

#include <errno.h>
#include <stdio.h>
#include <string.h>

NSNotificationName const MADMacDocumentDidMutateNotification = @"MADMacDocumentDidMutateNotification";
NSNotificationName const MADMacDocumentDidRefreshNotification = @"MADMacDocumentDidRefreshNotification";
NSNotificationName const MADMacDocumentDidSelectQueryNotification = @"MADMacDocumentDidSelectQueryNotification";
NSString * const MADMacDocumentAutomaticSavePreferenceKey = @"MADMacAutomaticSaveNamedDocuments";
NSString * const MADMacDocumentRefreshGenerationKey = @"MADMacDocumentRefreshGeneration";
NSString * const MADMacDocumentRefreshErrorKey = @"MADMacDocumentRefreshError";
NSString * const MADMacReviewedExportReasonErrorKey = @"MADMacReviewedExportReason";

@interface MADMacCredentialsOperation : MADOperation <MADOperationHoldsCredentialsProtocol>
@property (nonatomic, strong, nullable) MADCredential *credentials;
@property (nonatomic, assign) BOOL gotCredentials;
@property (nonatomic, assign) BOOL manuallyInputtedCredentials;
- (instancetype)initWithCredentials:(nullable MADCredential *)credentials;
@end

@implementation MADMacCredentialsOperation

- (instancetype)initWithCredentials:(nullable MADCredential *)credentials {
	if (self = [super init]) {
		_credentials = [credentials copy];
		_gotCredentials = (credentials != nil && (credentials.username.length > 0 || credentials.password.length > 0));
		_manuallyInputtedCredentials = NO;
	}
	return self;
}

- (void)execute {
	[self finish];
}

@end

static NSString *MADMacDocumentDigest(NSURL *url);
static BOOL MADMacDocumentURLsAreSameFile(NSURL *left, NSURL *right);
static NSString *MADMacReviewedStandardPath(NSURL *url);

static NSError *MADMacReviewedErrorAddingReason(NSError *error, NSString *reason) {
	if (error == nil || reason.length == 0) return error;
	NSDictionary *info = error.userInfo ?: @{};
	if (info[MADMacReviewedExportReasonErrorKey] != nil) return error;
	NSMutableDictionary *mutable = [info mutableCopy];
	mutable[MADMacReviewedExportReasonErrorKey] = reason;
	return [NSError errorWithDomain:error.domain code:error.code userInfo:mutable];
}

@interface MADMacReviewedExport ()
@property (nonatomic, readwrite, weak, nullable) id owner;
@property (nonatomic, readwrite, weak, nullable) MADMacDocument *document;
@property (nonatomic, readwrite, strong, nullable) MADHeadlessDocument *headlessDocument;
@property (nonatomic, readwrite, strong, nullable) RptqQuery *query;
@property (nonatomic, readwrite, copy) NSString *queryIdentifier;
@property (nonatomic, readwrite) MADMacReviewedExportSelectionKind selectionKind;
@property (nonatomic, readwrite, strong, nullable) MADDataResult *ordinaryResult;
@property (nonatomic, readwrite, copy, nullable) NSString *ordinaryResultIdentifier;
@property (nonatomic, readwrite, weak, nullable) MADVerifiedResultDelivery *verifiedDelivery;
@property (nonatomic, readwrite, weak, nullable) MADVerifiedResult *verifiedHandle;
@property (nonatomic, readwrite, copy, nullable) NSString *verifiedPublicationId;
@property (nonatomic, readwrite, copy, nullable) NSString *verifiedGeneration;
@property (nonatomic, readwrite, copy, nullable) NSString *verifiedDocumentFingerprint;
@property (nonatomic, readwrite, copy, nullable) NSString *sourceDigest;
@property (nonatomic, readwrite, strong, nullable) MADExecutionSourceContextSnapshot *verifiedSourceContext;
@property (nonatomic, readwrite, weak, nullable) RptqStoreContext *storeContext;
@property (nonatomic, readwrite, copy, nullable) NSDictionary<NSString *, id> *parameterValues;
@property (nonatomic, readwrite, copy, nullable) NSString *documentPath;
@property (nonatomic, readwrite, copy, nullable) NSString *cacheDirectoryPath;
@property (nonatomic, readwrite) NSUInteger cacheNamespaceHash;
@property (nonatomic, readwrite) NSUInteger definitionRevision;
@property (nonatomic, readwrite) NSUInteger queryChangeRevision;
@property (nonatomic, readwrite) MTPaperType paperType;
@property (nonatomic, readwrite, weak, nullable) id<MADVerifiedResultDeliveryProviding> verifiedProvider;
@end

@implementation MADMacReviewedExport
@end

/// Internal record of a deliberate verified-result selection for native review.
/// The selection is authoritative only while its owner, query, delivery/handle,
/// provider, publication and generation all still match the live document state.
@interface MADMacVerifiedReviewSelection : NSObject
@property (nonatomic, weak, nullable) id owner;
@property (nonatomic, strong, nullable) RptqQuery *query;
@property (nonatomic, copy) NSString *queryIdentifier;
@property (nonatomic, weak, nullable) MADVerifiedResultDelivery *delivery;
@property (nonatomic, weak, nullable) MADVerifiedResult *handle;
@property (nonatomic, weak, nullable) id<MADVerifiedResultDeliveryProviding> provider;
@property (nonatomic, copy) NSString *publicationId;
@property (nonatomic, copy) NSString *generation;
@end

@implementation MADMacVerifiedReviewSelection
@end

@class MADMacPublicationCommitExpectation;
@class MADMacSaveContext;

@interface MADMacDocument () {
	RptqQuery *_selectedQuery;
	NSUInteger _selectionVersion;
	id<MADVerifiedResultDeliveryProviding> _verifiedDeliveryProvider;
}

@property (nonatomic, strong, readwrite, nullable) MADHeadlessDocument *headlessDocument;
@property (nonatomic, strong, readwrite) MADDesignerLayout *designerLayout;
@property (nonatomic, strong, readwrite, nullable) MADSectionsLayout *sectionsLayout;
@property (nonatomic, strong) MADOperationQueue *refreshQueue;
/// In-memory credentials for individual composition sources, keyed by connection
/// string.  Kept apart from `sessionCredentials` so one source's password is never
/// offered to another source.
@property (nonatomic, strong) NSMutableDictionary<NSString *, MADCredential *> *sourceSessionCredentials;
@property (nonatomic, strong) MADDocumentRecoveryStore *recoveryStore;
@property (nonatomic, strong, nullable) NSTimer *recoveryTimer;
@property (nonatomic, strong, nullable) NSDate *lastMutatedAt;
@property (nonatomic, strong, nullable) NSDate *dirtySince;
/// The working-store revision the recovery directory already covers.  It is
/// independent of -hasChanges: the in-memory flush clears that on every edit.
@property (nonatomic) NSUInteger lastCheckpointRevision;
@property (nonatomic) BOOL checkpointInFlight;
@property (nonatomic, strong, readwrite, nullable) NSError *recoveryError;
/// The saved digest at open (or the recovered session's base digest).  A save
/// to this file is refused when the file changed underneath the session.
@property (nonatomic, copy, nullable) NSString *sourceDigestAtOpen;
@property (nonatomic) BOOL recoveredWorkingCopy;
@property (nonatomic) BOOL automaticSavePaused;
/// The query-definition revision and file digest the current result corresponds to.
@property (nonatomic) BOOL hasRefreshSnapshot;
@property (nonatomic) NSUInteger refreshQueryChangeRevision;
/// Every working-definition edit revision (query and layout) at the refresh.
@property (nonatomic) NSUInteger refreshDefinitionRevision;
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> *refreshParameterValues;
/// YES when the reviewed result came from a durable publication tied to the
/// saved document bytes on disk (receipt-backed); NO for a session-only result
/// of unsaved working work.
@property (nonatomic) BOOL refreshResultDurable;
@property (nonatomic, copy, nullable) NSString *refreshGenerationIdentifier;
@property (nonatomic, copy, nullable) NSDictionary<NSNumber *, NSString *> *refreshGenerationIdentifiersByQuery;
@property (nonatomic, copy, nullable) NSString *refreshSourceDigest;
@property (nonatomic, copy, nullable) NSError *priorResultVerificationError;
@property (nonatomic) NSUInteger refreshGeneration;
@property (nonatomic) NSUInteger activeRefreshGeneration;

@property (nonatomic, strong, nullable) MADMacPublicationCommitExpectation *activePublicationExpectation;
@property (nonatomic, strong) NSMutableArray<MADMacSaveContext *> *saveContexts;
@property (nonatomic, readonly) BOOL saveInProgress;
@property (nonatomic) BOOL automaticSaveRequested;
@property (nonatomic) NSUInteger automaticSaveRevisionBefore;
@property (nonatomic) NSUInteger automaticSaveSuppressionCount;
@property (nonatomic, copy, nullable) NSURL *ownedSessionCacheDirectory;
@property (nonatomic, weak, nullable) NSSavePanel *activeSavePanel;
@property (nonatomic) BOOL closing;

/// Engine-owned verified-result delivery (R1.0D3D).  A provider is attached
/// only by a test or a future trusted activation boundary; the shipping app
/// never sets one.  A provisioned refusal/retirement is retained so exports
/// never silently fall back to an ordinary result lookup.
@property (nonatomic, strong, nullable) id<MADVerifiedResultDeliveryProviding> verifiedDeliveryProvider;
@property (nonatomic, strong, nullable) MADVerifiedResultDelivery *verifiedDelivery;
@property (nonatomic, copy, nullable) NSError *verifiedDeliveryError;
@property (nonatomic) BOOL hasVerifiedSnapshot;
@property (nonatomic) NSUInteger verifiedDefinitionRevision;
@property (nonatomic) NSUInteger verifiedQueryChangeRevision;
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> *verifiedParameterValues;
@property (nonatomic, copy, nullable) NSString *verifiedSourceDigest;
@property (nonatomic, copy, nullable) NSString *verifiedPublicationId;
@property (nonatomic, strong, nullable) MADExecutionSourceContextSnapshot *verifiedSourceContextSnapshot;
@property (nonatomic) BOOL verifiedDeliveryClosed;
@property (nonatomic, strong, nullable) MADMacVerifiedReviewSelection *reviewedVerifiedSelection;

- (void)retireVerifiedDeliveryWithReason:(nullable NSString *)reason closeOnly:(BOOL)closeOnly;
- (BOOL)isVerifiedSelectionCurrentForQuery:(nullable RptqQuery *)query
									  error:(NSError * _Nullable __autoreleasing *)error;
- (BOOL)isVerifiedSelectionCurrentForQuery:(nullable RptqQuery *)query
			 precomputedDocumentDigest:(nullable NSString *)precomputedDigest
									  error:(NSError * _Nullable __autoreleasing *)error;
- (NSError *)verifiedExportErrorWithCode:(NSInteger)code underlying:(nullable NSError *)underlying;
- (nullable NSError *)verifiedSourceContextRefusalForCapturedSnapshot:(nullable MADExecutionSourceContextSnapshot *)capturedSnapshot;
- (NSError *)reviewedExportRefusalWithCode:(NSInteger)code reason:(NSString *)reason message:(NSString *)message underlying:(nullable NSError *)underlying;
- (BOOL)isOrdinaryResultCurrentForQuery:(nullable RptqQuery *)query error:(NSError * _Nullable __autoreleasing *)error;
- (BOOL)exportVerifiedQuery:(nullable RptqQuery *)query
                       review:(nullable MADMacReviewedExport *)review
                     format:(NSString *)format
                      toURL:(NSURL *)url
                    options:(MADReportExportOptions)options
                consumeView:(MADVerifiedResultView *)consumeView
               cancellation:(nullable MADReportExportCancellation *)cancellation
                      error:(NSError * _Nullable __autoreleasing *)error;
- (nullable MADMacVerifiedReviewSelection *)reviewedVerifiedSelectionSnapshot;
- (NSError *)reviewedSelectionMissingRefusal;
- (nullable NSError *)selectionIdentityRefusalForQuery:(nullable RptqQuery *)query
                                                  owner:(nullable id)owner
                                              selection:(nullable MADMacVerifiedReviewSelection *)selection
                                          requireOwner:(BOOL)requireOwner;
- (BOOL)readReviewedSelectionForQuery:(nullable RptqQuery *)query
                                owner:(nullable id)owner
                    verifiedSelection:(MADMacVerifiedReviewSelection * _Nullable * _Nullable)outSelection
                       ordinaryResult:(MADDataResult * _Nullable * _Nullable)outOrdinaryResult
                                error:(NSError * _Nullable __autoreleasing *)error;
- (nullable MADMacReviewedExport *)buildReviewedExportRecordForQuery:(nullable RptqQuery *)query
                                                               owner:(nullable id)owner
                                                           paperType:(MTPaperType)paperType
                                                  verifiedSelection:(nullable MADMacVerifiedReviewSelection *)verifiedSelection
                                                     ordinaryResult:(nullable MADDataResult *)ordinaryResult
                                                               error:(NSError * _Nullable __autoreleasing *)error;

- (void)refreshComposedDataWithDocument:(MADHeadlessDocument *)document
							generation:(NSUInteger)generation
						priorRefreshed:(BOOL)priorRefreshed
						 hadPriorResult:(BOOL)hadPriorResult
							completion:(void (^)(BOOL success, NSError * _Nullable error))completion;
- (void)captureRefreshSnapshotForDocument:(MADHeadlessDocument *)document;
- (void)invalidateRefreshForDocumentChange;
- (NSError *)staleRefreshError;
- (void)postRefreshNotificationForGeneration:(NSUInteger)generation
									   error:(nullable NSError *)error;
- (void)completeEarlyRefreshFailureForDocument:(MADHeadlessDocument *)document
									 generation:(NSUInteger)generation
								 priorRefreshed:(BOOL)priorRefreshed
								  hadPriorResult:(BOOL)hadPriorResult
										  error:(NSError *)error
									 completion:(void (^)(BOOL success, NSError * _Nullable error))completion;
- (BOOL)prepareCacheForRefreshForDocument:(MADHeadlessDocument *)document
									error:(NSError * _Nullable __autoreleasing *)error;
- (void)reconcileSuccessfulSaveToURL:(nullable NSURL *)finalURL
						   operation:(NSSaveOperationType)operation
					   writtenDigest:(nullable NSString *)writtenDigest
			preservesReviewedResult:(BOOL)preservesReviewedResult;
- (void)presentSavePanelForOperation:(NSSaveOperationType)operation
						  completion:(nullable void (^)(BOOL saved))completion;
- (void)presentSavePanelForOperation:(NSSaveOperationType)operation;
- (void)showSaveDuringRefreshRefusal;
- (void)clearReviewedSnapshot;
- (void)captureReviewedSnapshotForDocument:(MADHeadlessDocument *)document
								  revision:(NSUInteger)definitionRevision
							 queryRevision:(NSUInteger)queryRevision
								   durable:(BOOL)durable
								diskDigest:(nullable NSString *)diskDigest
								parameters:(nullable NSDictionary<NSString *, id> *)parameters;
- (BOOL)verifyLoadedResultForDocument:(MADHeadlessDocument *)document
								error:(NSError * _Nullable __autoreleasing *)error;
- (BOOL)verifyLoadedResultForDocument:(MADHeadlessDocument *)document
                           parameters:(nullable NSDictionary<NSString *, id> *)parameters
            committedDefinitionDigest:(NSString * _Nullable * _Nullable)committedDefinitionDigest
                                error:(NSError * _Nullable __autoreleasing *)error;
- (void)captureSuccessfulRefreshSnapshotForDocument:(MADHeadlessDocument *)document
                                 definitionRevision:(NSUInteger)definitionRevision
                                    queryRevision:(NSUInteger)queryRevision
                                       parameters:(nullable NSDictionary<NSString *, id> *)parameters
                                      sessionOnly:(BOOL)sessionOnly;
- (BOOL)verifyGenerationForResult:(MADDataResult *)result
							query:(RptqQuery *)node
							error:(NSError * _Nullable __autoreleasing *)error;
- (nullable NSDictionary<NSString *, id> *)currentEffectiveParameterValues;
- (void)removeOwnedSessionCacheDirectory;
- (void)finishAutomaticSaveRequestWithError:(nullable NSError *)error;
- (BOOL)isUsingOwnedSessionCacheForDocument:(MADHeadlessDocument *)document;
- (void)attachPublicationHooksForDocument:(MADHeadlessDocument *)document;
- (void)installPublicationCommitValidatorForDocument:(MADHeadlessDocument *)document
										   expectation:(MADMacPublicationCommitExpectation *)expectation;
- (void)scheduleAutomaticSaveReconsideration;

- (void)prepareSelectedQueryLayout;
- (void)persistAfterLayoutCreation;
- (void)noteRecentDocumentURL:(nullable NSURL *)url;
- (void)updateWindowRepresentations;
- (void)beginRecoverySession;
- (void)scheduleRecoveryCheckpoint;
- (void)recoveryTimerFired:(NSTimer *)timer;
- (BOOL)writeRecoveryCheckpoint:(NSError * _Nullable __autoreleasing *)error;
- (void)discardRecoverySession;
- (void)beginRecoverySessionForURL:(nullable NSURL *)url;
- (void)applicationWillSleep:(NSNotification *)notification;
- (void)applicationDidResignActive:(NSNotification *)notification;
- (void)considerAutomaticSave;

@end

@interface MADMacPublicationCommitExpectation : NSObject
@property (nonatomic, copy, readonly) NSURL *sourceURL;
@property (nonatomic, readonly) BOOL requiresSourceDigest;
@property (nonatomic, readonly) NSUInteger definitionRevision;
- (instancetype)initWithSourceURL:(nullable NSURL *)sourceURL
				  expectedDigest:(nullable NSString *)digest
			requiresSourceDigest:(BOOL)requiresSourceDigest
			  definitionRevision:(NSUInteger)definitionRevision;
- (nullable NSString *)expectedSourceDigest;
- (void)updateExpectedSourceDigest:(nullable NSString *)digest;
@end

@implementation MADMacPublicationCommitExpectation {
	NSLock *_lock;
	NSString *_expectedSourceDigest;
}
- (instancetype)initWithSourceURL:(NSURL *)sourceURL
				  expectedDigest:(NSString *)digest
			requiresSourceDigest:(BOOL)requiresSourceDigest
			  definitionRevision:(NSUInteger)definitionRevision {
	if (self = [super init]) {
		_sourceURL = [sourceURL copy];
		_expectedSourceDigest = [digest copy];
		_requiresSourceDigest = requiresSourceDigest;
		_definitionRevision = definitionRevision;
		_lock = [[NSLock alloc] init];
	}
	return self;
}
- (NSString *)expectedSourceDigest {
	[_lock lock];
	NSString *value = _expectedSourceDigest;
	[_lock unlock];
	return value;
}
- (void)updateExpectedSourceDigest:(NSString *)digest {
	[_lock lock];
	_expectedSourceDigest = [digest copy];
	[_lock unlock];
}
@end

@interface MADMacSaveContext : NSObject
@property (nonatomic, strong, nullable) NSURL *destinationURL;
@property (nonatomic) NSSaveOperationType operation;
@property (nonatomic) BOOL reconcilesIdentity;
@property (nonatomic) BOOL hasWritten;
@property (nonatomic) BOOL preservesReviewedResult;
@property (nonatomic) NSUInteger writtenRevision;
@property (nonatomic, copy, nullable) NSString *writtenDigest;
@end

@implementation MADMacSaveContext
@end

@implementation MADMacDocument

- (instancetype)init {
	if (self = [super init]) {
		_designerLayout = [[MADDesignerLayout alloc] init];
		_designerLayout.delegate = self;
		_refreshQueue = [[MADOperationQueue alloc] init];
		_refreshQueue.maxConcurrentOperationCount = 1;
		_saveContexts = [NSMutableArray array];
		_sourceSessionCredentials = [NSMutableDictionary dictionary];
		[[NSUserDefaults standardUserDefaults] registerDefaults:@{ MADMacDocumentAutomaticSavePreferenceKey: @NO }];
		// Recovery is on by default.  A checkpoint on sleep or deactivation
		// protects the last few seconds of work even when the idle timer has not
		// fired yet.
		[[NSNotificationCenter defaultCenter] addObserver: self
												 selector: @selector(applicationDidResignActive:)
													 name: NSApplicationDidResignActiveNotification
												   object: nil];
		[[[NSWorkspace sharedWorkspace] notificationCenter] addObserver: self
															   selector: @selector(applicationWillSleep:)
																   name: NSWorkspaceWillSleepNotification
																 object: nil];
	}
	return self;
}

- (void)dealloc {
	[[NSNotificationCenter defaultCenter] removeObserver: self];
	[[[NSWorkspace sharedWorkspace] notificationCenter] removeObserver: self];
	[_recoveryTimer invalidate];
	[_verifiedDelivery closeWithError:NULL];
	_verifiedDelivery = nil;
	if (_ownedSessionCacheDirectory != nil) {
		[[NSFileManager defaultManager] removeItemAtURL:_ownedSessionCacheDirectory error:NULL];
	}
}

+ (BOOL)autosavesInPlace {
	return NO;
}

// Test seam: a smoke subclass may supply a headless document whose publication
// commit point can be paused without changing the production open path.
+ (nullable MADHeadlessDocument *)headlessDocumentWithContentsOfURL:(NSURL *)url
															 error:(NSError * _Nullable __autoreleasing *)error {
	return [MADHeadlessDocument documentWithContentsOfURL:url error:error];
}

- (nullable instancetype)initWithContentsOfURL:(NSURL *)url
										ofType:(nullable NSString *)typeName
				  verifiedDeliveryProvider:(nullable id<MADVerifiedResultDeliveryProviding>)provider
										 error:(NSError * _Nullable __autoreleasing *)error {
	self = [super initWithContentsOfURL:url ofType:typeName error:error];
	if (self == nil) return nil;
	[self setVerifiedDeliveryProvider:provider];
	if (provider != nil) {
		NSError *resolveError = nil;
		if (![self resolveVerifiedDeliveryIfProvisionedWithError:&resolveError]) {
			// A provisioned refusal is retained for export; the document can still
			// be opened for ordinary viewing and editing.
			(void)resolveError;
		}
	}
	return self;
}

#pragma mark - MADocumentDesignerProtocol

- (RptqStoreContext *)managedObjectContext {
	return _headlessDocument.storeContext;
}

#pragma mark - Model Accessors

- (RptqDocument *)rptqDocument {
	RptqStoreContext *context = self.managedObjectContext;
	if (context == nil) return nil;
	RptqDocument *doc = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	if (doc == nil) {
		doc = [RptqDocument newDocumentForManagedObjectContext:context];
	}
	return doc;
}

- (RptqDatabase *)rptqDatabase {
	return [self databaseForQuery:self.reportQuery];
}

- (RptqQuery *)rptqQuery {
	return self.reportQuery;
}

- (BOOL)isComposed {
	return self.rptqDocument.rootQuery != nil;
}

- (RptqQuery *)rootQuery {
	return self.rptqDocument.rootQuery;
}

- (RptqQuery *)reportQuery {
	RptqQuery *root = self.rptqDocument.rootQuery;
	if (root != nil) return root;
	return self.rptqDocument.defaultDatabase.hasQueries.anyObject;
}

- (NSArray<RptqQuery *> *)allQueries {
	RptqDocument *doc = self.rptqDocument;
	if (doc == nil) return @[];
	NSMutableArray<RptqQuery *> *queries = [[NSMutableArray alloc] init];
	RptqQuery *root = doc.rootQuery;
	if (root != nil) {
		[queries addObject:root];
	}
	// Sources in a stable order: their databases in hasDatabaseSchemas order, each
	// database's single query.  The root's placeholder database is skipped (it carries
	// no source query).
	for (RptqDatabase *database in doc.hasDatabaseSchemas) {
		for (RptqQuery *query in database.hasQueries) {
			if (query == root) continue;
			if (![queries containsObject:query]) {
				[queries addObject:query];
			}
		}
	}
	// A legacy/ordinary document with no named queries still has one query.
	if (queries.count == 0) {
		RptqQuery *single = doc.defaultDatabase.hasQueries.anyObject;
		if (single != nil) [queries addObject:single];
	}
	return queries;
}

- (RptqQuery *)selectedQuery {
	if (_selectedQuery != nil) return _selectedQuery;
	return self.reportQuery;
}

- (void)setSelectedQuery:(RptqQuery *)query {
	if (query != nil) {
		// A query from another store context is not a selection this document can honour.
		if (self.managedObjectContext == nil || ![self.allQueries containsObject:query]) return;
	}
	RptqQuery *oldEffective = _selectedQuery ?: self.reportQuery;
	_selectedQuery = query;
	RptqQuery *newEffective = query ?: self.reportQuery;
	if (oldEffective == newEffective) {
		return;
	}

	_selectionVersion++;

	// A source query imported from an earlier store has no structural bands until its
	// Designer is first opened.  Creating them is a real store mutation, so it persists;
	// it is not a *selection* mutation, so it does not post the mutate notification.
	[self prepareSelectedQueryLayout];
	[self rebuildSectionsLayout];

	[[NSNotificationCenter defaultCenter] postNotificationName:MADMacDocumentDidSelectQueryNotification
														object:self];
}

- (NSUInteger)selectionVersion {
	return _selectionVersion;
}

- (BOOL)queryIsReportRoot:(nullable RptqQuery *)query {
	RptqQuery *node = query ?: self.selectedQuery;
	if (node == nil) return NO;
	return [node isLayoutRootInDocument:self.rptqDocument];
}

- (BOOL)queryShowsReportColumns:(nullable RptqQuery *)query {
	RptqQuery *node = query ?: self.selectedQuery;
	if (node == nil) return NO;
	// `isComposing` is upstream-table based, so an empty Result reads as a leaf; a
	// composition's root identity covers that case.  A Standard Report's single query is
	// also the layout root, but it is a leaf: its fields carry no output keys.
	return (self.isComposed && [self queryIsReportRoot:node]) || [node isComposing];
}

- (nullable MADDataResult *)resultForQuery:(nullable RptqQuery *)query {
	RptqQuery *node = query ?: self.selectedQuery;
	if (node == nil || _headlessDocument == nil) return nil;
	if ([self queryIsReportRoot:node]) {
		return _headlessDocument.currentResult;
	}
	return _headlessDocument.nodeResults[@(node.identifier)];
}

- (void)prepareSelectedQueryLayout {
	RptqStoreContext *context = self.managedObjectContext;
	RptqQuery *query = self.selectedQuery;
	if (context == nil || query == nil) return;
	if ([self queryIsReportRoot:query]) return;

	NSUInteger before = query.hasLayoutSections.count;
	NSUInteger revisionBefore = context.changeRevision;
	[query ensureStructuralSectionsInContext:context];
	if (query.hasLayoutSections.count == before) return;
	// Selection-time structural provisioning for a source is not a user layout
	// edit; keep a current reviewed snapshot current for its row result.
	if (self.hasRefreshSnapshot && self.refreshDefinitionRevision == revisionBefore) {
		self.refreshDefinitionRevision = context.changeRevision;
	}
	if (self.hasVerifiedSnapshot && self.verifiedDefinitionRevision == revisionBefore) {
		self.verifiedDefinitionRevision = context.changeRevision;
	}
	[self persistAfterLayoutCreation];
}

- (void)persistAfterLayoutCreation {
	[self updateChangeCount:NSChangeDone];
	[self scheduleRecoveryCheckpoint];
	[_headlessDocument invalidateQueryAndModelCaches];
	NSError *saveError = nil;
	if ([self requiresComposedStore]) {
		[self.managedObjectContext saveComposed:&saveError];
	} else {
		[self.managedObjectContext save:&saveError];
	}
}

- (nullable RptqDatabase *)databaseForQuery:(nullable RptqQuery *)query {
	if (query == nil) return nil;
	return query.inDatabase;
}

- (BOOL)requiresComposedStore {
	RptqDocument *doc = self.rptqDocument;
	if (doc == nil) return NO;
	if (doc.rootQuery != nil) return YES;
	if (doc.hasDatabaseSchemas.count > 1) return YES;
	for (RptqDatabase *database in doc.hasDatabaseSchemas) {
		for (RptqQuery *query in database.hasQueries) {
			if (query.name.length > 0) return YES;
		}
	}
	return NO;
}

#pragma mark - Composition Authoring

- (nullable RptqQuery *)addSourceQueryNamed:(NSString *)name
							 withConnection:(MADDatabaseConnection *)connection
								credentials:(nullable MADCredential *)credentials
									  error:(NSError * _Nullable __autoreleasing *)error {
	if (name.length == 0 || connection == nil || _headlessDocument == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:@"MADMacDocument"
										  code:7
									  userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"A query name and a database connection are required to add a source query.", @"Error: a source query was added without its name or connection.") }];
		}
		return nil;
	}

	RptqStoreContext *context = self.managedObjectContext;
	RptqDocument *doc = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	if (context == nil || doc == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:@"MADMacDocument"
										  code:8
									  userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"No open report store to add a source query to.", @"Error: a source query was added with no open store.") }];
		}
		return nil;
	}

	MADDatabase *database = [MADDatabase newDatabaseWithConnection:connection];
	NSError *connectError = nil;
	id handle = [database connectWithConnection:connection credentals:credentials connectionError:&connectError];
	if (handle == nil || connectError != nil) {
		if (error != NULL) *error = connectError;
		return nil;
	}

	NSError *tablesError = nil;
	NSArray<MADDatabaseTable *> *tables = [database getTablesFromConnection:handle error:&tablesError];
	if (tables == nil || tablesError != nil) {
		[database closeConnection:handle];
		if (error != NULL) *error = tablesError;
		return nil;
	}

	NSMutableDictionary<NSString *, NSArray<MADDatabaseField *> *> *fieldsByTable = [[NSMutableDictionary alloc] init];
	for (MADDatabaseTable *table in tables) {
		if (table.name.length == 0) continue;
		NSArray<MADDatabaseField *> *fields = [database fieldsForTable:table.name connection:handle error:NULL];
		if (fields != nil) fieldsByTable[table.name] = fields;
	}
	[database closeConnection:handle];

	NSSet<RptqDatabase *> *before = [doc.hasDatabaseSchemas copy];
	[doc storeDatabaseConnectionDefination:database forManagedObjectContext:context];

	RptqDatabase *newDatabase = nil;
	for (RptqDatabase *candidate in doc.hasDatabaseSchemas) {
		if (![before containsObject:candidate]) {
			newDatabase = candidate;
			break;
		}
	}
	if (newDatabase == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:@"MADMacDocument"
										  code:9
									  userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"Could not register the new source database.", @"Error: a source query's database was not added to the document.") }];
		}
		return nil;
	}

	RptqQuery *newQuery = newDatabase.hasQueries.anyObject;
	newQuery.name = name;

	for (MADDatabaseTable *table in tables) {
		NSArray<MADDatabaseField *> *fields = fieldsByTable[table.name];
		if (fields.count == 0) continue;
		RptqDatabaseSchemaTable *schemaTable =
			[RptqDatabaseSchemaTable newDatabaseSchemaTableFactoryForManagedObjectContext:context andTable:table];
		[newDatabase addHasTablesObject:schemaTable];
		NSMutableArray<RptqDatabaseSchemaField *> *schemaFields = [[NSMutableArray alloc] initWithCapacity:fields.count];
		for (MADDatabaseField *field in fields) {
			RptqDatabaseSchemaField *schemaField =
				[RptqDatabaseSchemaField newDatabaseSchemaFieldFactoryForManagedObjectContext:context andField:field];
			[schemaFields addObject:schemaField];
		}
		schemaTable.hasFields = [NSOrderedSet orderedSetWithArray:schemaFields];
	}

	[self notifyDocumentMutated];
	return newQuery;
}

- (nullable RptqQuery *)addRootQueryNamed:(NSString *)name
									error:(NSError * _Nullable __autoreleasing *)error {
	RptqStoreContext *context = self.managedObjectContext;
	RptqDocument *doc = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	if (context == nil || doc == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:@"MADMacDocument"
										  code:10
									  userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"No open report store to add a root query to.", @"Error: a root query was added with no open store.") }];
		}
		return nil;
	}

	RptqQuery *root = (RptqQuery *)[context insertObjectForEntity:NSStringFromClass([RptqQuery class]) identifier:0];
	root.name = (name.length > 0 ? name : @"root");
	// The root's database is a placeholder (the refresh coordinator resolves each source
	// from its own inDatabase); point it at the first source so ordinary accessors that
	// walk query.inDatabase still resolve.
	root.inDatabase = doc.hasDatabaseSchemas.anyObject;
	doc.rootQuery = root;

	[self notifyDocumentMutated];
	return root;
}

- (void)renameQuery:(RptqQuery *)query to:(NSString *)name {
	if (query == nil) return;
	query.name = name;
	[self notifyDocumentMutated];
}

- (nullable RptqQuery *)importChildFromURL:(NSURL *)sourceURL
									  name:(nullable NSString *)name
									  error:(NSError * _Nullable __autoreleasing *)error {
	if (sourceURL == nil || _headlessDocument == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:@"MADMacDocument"
										  code:11
									  userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"A source report is required to import a child.", @"Import error: no source report.") }];
		}
		return nil;
	}
	MADHeadlessDocument *source = [MADHeadlessDocument documentWithContentsOfURL:sourceURL error:error];
	if (source == nil) return nil;
	RptqStoreContext *sourceContext = source.storeContext;
	if (sourceContext == nil || ![sourceContext loadAllWithError:error]) return nil;
	RptqQuery *imported = [self.managedObjectContext importQueryGraphFromContext:sourceContext
														   relativePathBaseURL:sourceURL
																		  error:error];
	if (imported == nil) return nil;
	if (name.length > 0) imported.name = name;
	[self notifyDocumentMutated];
	return imported;
}

- (nullable RptqQuery *)convertToCompositionWithChildName:(nullable NSString *)childName
													 error:(NSError * _Nullable __autoreleasing *)error {
	RptqDocument *document = [RptqDocument newDocumentReadFromManagedObjectContext:self.managedObjectContext];
	if (document == nil) return nil;
	RptqQuery *root = [document convertToCompositionWithChildName:childName error:error];
	if (root != nil) [self notifyDocumentMutated];
	return root;
}

- (nullable RptqQueryTable *)addChildQuery:(RptqQuery *)child
									  error:(NSError * _Nullable __autoreleasing *)error {
	RptqDocument *document = [RptqDocument newDocumentReadFromManagedObjectContext:self.managedObjectContext];
	if (document == nil) return nil;
	RptqQueryTable *table = [document addChildQuery:child error:error];
	if (table != nil) [self notifyDocumentMutated];
	return table;
}

#pragma mark - NSDocument Lifecycle

- (void)makeWindowControllers {
	MADMacWindowController *windowController = [[MADMacWindowController alloc] initWithDocument:self];
	[self addWindowController:windowController];
}

/// The macOS app keeps its own publication in a private subdirectory of the
/// document's cache namespace once a CLI/serve modern publication occupies the
/// shared directory (a generation receipt or format marker).  Without that separation an AppKit refresh would overwrite
/// the CLI's stable map while leaving its receipt pointing at another generation
/// (and vice versa).  A legacy shared cache with only the stable map stays in
/// the shared directory, so `mad result` can still read an AppKit-refreshed
/// standard report offline.  The app only checks whether the CLI receipt/marker
/// files exist to select its cache directory; it never parses, writes or deletes them.
static NSURL *MADMacDocumentIsolatedCacheDirectory(MADHeadlessDocument *document, NSError **error) {
	if (document == nil) return nil;
	NSURL *shared = document.documentStore.cacheDirectory;
	if (shared == nil) {
		if (error) *error = [NSError errorWithDomain:@"MADMacDocument" code:23 userInfo:@{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The document cache directory is unavailable; cannot isolate the AppKit cache from a CLI publication.", @"Error when the AppKit cache namespace cannot be resolved.") }];
		return nil;
	}
	NSURL *directory = [shared URLByAppendingPathComponent:[MADURLFactory macDesignerCacheSubdirectoryName] isDirectory:YES];
	NSError *createError = nil;
	if ([MADPrivateStorage prepareManagedDirectoryAtURL:directory createIfMissing:YES error:&createError]) {
		return directory;
	}
	// A failed cache subdirectory must never fall back to the shared CLI cache.
	// Use a private directory in the temporary area when the cache root cannot be
	// written; a refresh still fails closed if that cannot be created either.
	NSURL *fallback = [MADURLFactory newURLForTemporaryDirectoryWithPurpose:[MADURLFactory macDesignerCacheSubdirectoryName]
																  identifier:NSUUID.UUID.UUIDString];
	NSError *fallbackError = nil;
	if ([MADPrivateStorage prepareManagedDirectoryAtURL:fallback createIfMissing:YES error:&fallbackError]) {
		os_log_error(OS_LOG_DEFAULT, "Could not create the Mac document cache directory %@ (%@); using private temporary cache %@.",
					 directory.path, createError.localizedDescription ?: @"unknown error", fallback.path);
		return fallback;
	}
	if (error) {
		NSString *detail = fallbackError.localizedDescription ?: createError.localizedDescription ?: @"unknown error";
		*error = [NSError errorWithDomain:@"MADMacDocument" code:23 userInfo:@{
			NSLocalizedDescriptionKey: [NSString stringWithFormat:
				NSLocalizedString(@"The private AppKit cache directory could not be created: %@", @"Error when isolating the AppKit cache from a CLI publication fails. %@ is the system error."),
				detail] }];
	}
	return nil;
}

static BOOL MADMacDocumentSharedCacheHasCLIPublication(MADHeadlessDocument *document, NSError **error) {
	if (document == nil) return NO;
	NSURL *shared = document.documentStore.cacheDirectory;
	if (shared == nil) return NO;
	NSFileManager *fileManager = [NSFileManager defaultManager];
	BOOL isDirectory = NO;
	if (![fileManager fileExistsAtPath:shared.path isDirectory:&isDirectory] || !isDirectory) return NO;
	NSError *listError = nil;
	NSArray<NSString *> *names = [fileManager contentsOfDirectoryAtPath:shared.path error:&listError];
	if (names == nil) {
		if (error) {
			*error = [NSError errorWithDomain:@"MADMacDocument" code:23 userInfo:@{
				NSLocalizedDescriptionKey: [NSString stringWithFormat:
					NSLocalizedString(@"The document cache directory could not be inspected to protect CLI publications: %@", @"Error when the AppKit cannot inspect a document cache directory. %@ is the system error."),
					listError.localizedDescription ?: @"unknown error"] }];
		}
		return NO;
	}
	// Only CLI/serve markers identify a CLI modern publication.  AppKit's own
	// composed refresh also writes generation-named `.mdcache` node maps into the
	// shared cache, so a bare `.mdcache` file is not evidence of a CLI publisher.
	NSSet<NSString *> *nameSet = [NSSet setWithArray:names];
	for (NSString *marker in @[[MADURLFactory publicationManifestFileName], [MADURLFactory publicationFormatFileName]]) {
		if ([nameSet containsObject:marker]) return YES;
	}
	return NO;
}

/// The app marks its own durable publication in the cache namespace it used, so a
/// later open can tell the app's receipt from a CLI/serve receipt in the shared
/// directory without parsing or changing the publication receipt format.  The
/// record lives in the app-owned `mac-designer` subdirectory, which the shared
/// publication pruner leaves untouched.
static NSString * const MADMacAppKitOwnerFileName = @"appkit-owner.json";

static NSURL *MADMacAppKitOwnerRecordURL(MADHeadlessDocument *document) {
	if (document == nil) return nil;
	NSURL *shared = document.documentStore.cacheDirectory;
	if (shared == nil) return nil;
	return [[shared URLByAppendingPathComponent:[MADURLFactory macDesignerCacheSubdirectoryName] isDirectory:YES]
			URLByAppendingPathComponent: MADMacAppKitOwnerFileName isDirectory:NO];
}

static NSDictionary<NSString *, id> *MADMacReadAppKitOwnerRecord(MADHeadlessDocument *document) {
	NSURL *url = MADMacAppKitOwnerRecordURL(document);
	NSData *data = url != nil ? [NSData dataWithContentsOfURL:url options:0 error:NULL] : nil;
	if (data == nil) return nil;
	id object = nil;
	@try {
		object = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
	} @catch (__unused NSException *exception) {
		object = nil;
	}
	if (![object isKindOfClass:[NSDictionary class]]) return nil;
	NSDictionary *record = (NSDictionary *)object;
	if (![record[@"version"] isEqual:@1] ||
		![record[@"directory"] isKindOfClass:[NSString class]] ||
		![record[@"generation"] isKindOfClass:[NSString class]]) {
		return nil;
	}
	return record;
}

static void MADMacWriteAppKitOwnerRecord(MADHeadlessDocument *document, NSString *directoryToken, NSString *generation) {
	if (document == nil || directoryToken.length == 0 || generation.length == 0) return;
	NSURL *url = MADMacAppKitOwnerRecordURL(document);
	if (url == nil) return;
	NSURL *directory = url.URLByDeletingLastPathComponent;
	if (![MADPrivateStorage prepareManagedDirectoryAtURL:directory createIfMissing:YES error:NULL]) return;
	NSDictionary *record = @{ @"version": @1, @"directory": directoryToken, @"generation": generation };
	NSData *data = [NSJSONSerialization dataWithJSONObject:record options:0 error:NULL];
	if (data != nil) {
		(void)[MADPrivateStorage writePrivateData:data toURL:url error:NULL];
	}
}

static NSString *MADMacManifestGenerationAtDirectory(NSURL *directory) {
	if (directory == nil) return nil;
	NSURL *manifestURL = [directory URLByAppendingPathComponent:[MADURLFactory publicationManifestFileName] isDirectory:NO];
	NSData *data = [NSData dataWithContentsOfURL:manifestURL options:0 error:NULL];
	if (data == nil) return nil;
	id object = nil;
	@try {
		object = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
	} @catch (__unused NSException *exception) {
		object = nil;
	}
	if (![object isKindOfClass:[NSDictionary class]]) return nil;
	id generation = ((NSDictionary *)object)[@"generation"];
	return [generation isKindOfClass:[NSString class]] ? generation : nil;
}

static NSDictionary<NSString *, id> *MADMacReadManifestDictionary(NSURL *manifestURL) {
	if (manifestURL == nil) return nil;
	NSData *data = [NSData dataWithContentsOfURL:manifestURL options:0 error:NULL];
	if (data == nil) return nil;
	id object = nil;
	@try {
		object = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
	} @catch (__unused NSException *exception) {
		object = nil;
	}
	return [object isKindOfClass:[NSDictionary class]] ? object : nil;
}

static BOOL MADMacDirectoryHasPublicationMarkers(NSURL *directory) {
	if (directory == nil) return NO;
	NSFileManager *fileManager = [NSFileManager defaultManager];
	BOOL isDirectory = NO;
	if (![fileManager fileExistsAtPath:directory.path isDirectory:&isDirectory] || !isDirectory) return NO;
	for (NSString *marker in @[[MADURLFactory publicationManifestFileName], [MADURLFactory publicationFormatFileName]]) {
		if ([fileManager fileExistsAtPath:[directory.path stringByAppendingPathComponent:marker]]) return YES;
	}
	return NO;
}

static BOOL MADMacAppKitOwnsDirectory(MADHeadlessDocument *document, NSString *directoryToken, NSURL *directory) {
	if (document == nil || directory == nil) return NO;
	NSDictionary *record = MADMacReadAppKitOwnerRecord(document);
	if (record == nil) return NO;
	NSString *manifestGeneration = MADMacManifestGenerationAtDirectory(directory);
	return manifestGeneration.length > 0 &&
		[record[@"directory"] isEqualToString:directoryToken] &&
		[record[@"generation"] isEqualToString:manifestGeneration];
}

// A damaged receipt cannot prove which generation it belongs to. If the app's
// owner record names this namespace and publication markers remain, keep using
// it so validation reports the damaged publication instead of treating it as a
// foreign CLI cache and exposing an empty or older namespace. A readable
// generation that differs from the owner record still indicates another writer.
static BOOL MADMacAppKitOwnsDirectoryOrDamagedPublication(MADHeadlessDocument *document,
														 NSString *directoryToken,
														 NSURL *directory) {
	if (MADMacAppKitOwnsDirectory(document, directoryToken, directory)) return YES;
	if (document == nil || directory == nil) return NO;
	NSDictionary *record = MADMacReadAppKitOwnerRecord(document);
	if (![record[@"directory"] isEqualToString:directoryToken]) return NO;
	if (!MADMacDirectoryHasPublicationMarkers(directory)) return NO;
	return MADMacManifestGenerationAtDirectory(directory).length == 0;
}

static BOOL MADMacValidatePublicationCommit(MADHeadlessDocument *document,
											NSURL *sharedDirectory,
											NSURL *cacheDirectory,
											NSString *definitionFingerprint,
											MADMacPublicationCommitExpectation *expectation,
											NSError **error) {
	if (document == nil || cacheDirectory == nil) {
		if (error) *error = [NSError errorWithDomain:@"MADMacDocument" code:32 userInfo:@{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The report cache could not be verified before publishing; refresh the report again.",
				@"Refresh refusal when the publication's cache namespace cannot be verified.") }];
		return NO;
	}
	NSString *token = nil;
	if (sharedDirectory != nil &&
		[cacheDirectory.path.stringByStandardizingPath isEqualToString:sharedDirectory.path.stringByStandardizingPath]) {
		token = @"shared";
	} else if ([cacheDirectory.lastPathComponent isEqualToString:[MADURLFactory macDesignerCacheSubdirectoryName]] &&
			   sharedDirectory != nil &&
			   [cacheDirectory.URLByDeletingLastPathComponent.path.stringByStandardizingPath
				isEqualToString:sharedDirectory.path.stringByStandardizingPath]) {
		token = [MADURLFactory macDesignerCacheSubdirectoryName];
	}
	if (token == nil && !MADPublicationDirectoryIsUnpublished(cacheDirectory)) {
		if (error) *error = [NSError errorWithDomain:@"MADMacDocument" code:32 userInfo:@{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The report cache could not be verified before publishing; refresh the report again.",
				@"Refresh refusal when the publication's cache namespace cannot be verified.") }];
		return NO;
	}
	if ([token isEqualToString:@"shared"]) {
		NSURL *manifestURL = [cacheDirectory URLByAppendingPathComponent:[MADURLFactory publicationManifestFileName] isDirectory:NO];
		NSDictionary *manifest = MADMacReadManifestDictionary(manifestURL);
		BOOL hasMarker = [[NSFileManager defaultManager] fileExistsAtPath:
			[cacheDirectory.path stringByAppendingPathComponent:[MADURLFactory publicationFormatFileName]]];
		if (manifest != nil) {
			id generation = manifest[@"generation"];
			NSDictionary *owner = MADMacReadAppKitOwnerRecord(document);
			if (![generation isKindOfClass:[NSString class]] || ((NSString *)generation).length == 0 ||
				![owner[@"directory"] isEqualToString:@"shared"] ||
				![owner[@"generation"] isEqualToString:generation]) {
				if (error) *error = [NSError errorWithDomain:@"MADMacDocument" code:32 userInfo:@{
					NSLocalizedDescriptionKey: NSLocalizedString(@"Another process published this report's cache before the refresh could be committed. Refresh again to load the current result.",
						@"Refresh refusal when a foreign publication appeared before AppKit could commit its own result.") }];
				return NO;
			}
		} else if (hasMarker) {
			if (error) *error = [NSError errorWithDomain:@"MADMacDocument" code:32 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"Another process published this report's cache before the refresh could be committed. Refresh again to load the current result.",
					@"Refresh refusal when a foreign publication appeared before AppKit could commit its own result.") }];
			return NO;
		}
	}
	if (expectation != nil && expectation.requiresSourceDigest) {
		NSString *expected = [expectation expectedSourceDigest];
		NSURL *documentURL = document.fileURL;
		BOOL sameSource = documentURL != nil && expectation.sourceURL != nil &&
			[documentURL.path.stringByStandardizingPath isEqualToString:
				expectation.sourceURL.path.stringByStandardizingPath];
		NSString *message = NSLocalizedString(@"The report changed on disk since it was opened. Reopen it before refreshing.",
			@"Refresh refusal when the saved report was replaced externally before the in-memory definition could be refreshed.");
		if (expected.length == 0 || !sameSource || definitionFingerprint.length == 0 ||
			![definitionFingerprint isEqualToString:expected]) {
			if (error) *error = [NSError errorWithDomain:@"MADMacDocument" code:30 userInfo:@{
				NSLocalizedDescriptionKey: message }];
			return NO;
		}
	}
	return YES;
}

- (void)attachPublicationHooksForDocument:(MADHeadlessDocument *)document {
	if (document == nil) return;
	__weak MADHeadlessDocument *weakDocument = document;
	document.publicationCommitObserver = ^(NSURL *cacheDirectory, NSString *rootGeneration) {
		MADHeadlessDocument *strongDocument = weakDocument;
		if (strongDocument == nil || cacheDirectory == nil || rootGeneration.length == 0) return;
		NSURL *sharedDirectory = strongDocument.documentStore.cacheDirectory;
		if (sharedDirectory == nil) return;
		NSString *token = nil;
		if ([cacheDirectory.path.stringByStandardizingPath isEqualToString:sharedDirectory.path.stringByStandardizingPath]) {
			token = @"shared";
		} else if ([cacheDirectory.lastPathComponent isEqualToString:[MADURLFactory macDesignerCacheSubdirectoryName]] &&
				   [cacheDirectory.URLByDeletingLastPathComponent.path.stringByStandardizingPath
					isEqualToString:sharedDirectory.path.stringByStandardizingPath]) {
			token = [MADURLFactory macDesignerCacheSubdirectoryName];
		}
		if (token == nil) return;
		// Record only the exact generation this transaction just committed:
		// verify the manifest while the publication lock is still held.
		NSDictionary *manifest = MADMacReadManifestDictionary(
			[cacheDirectory URLByAppendingPathComponent:[MADURLFactory publicationManifestFileName] isDirectory:NO]);
		if (![manifest[@"generation"] isEqualToString:rootGeneration]) return;
		MADMacWriteAppKitOwnerRecord(strongDocument, token, rootGeneration);
	};
}

- (void)installPublicationCommitValidatorForDocument:(MADHeadlessDocument *)document
										   expectation:(MADMacPublicationCommitExpectation *)expectation {
	if (document == nil) return;
	__weak MADHeadlessDocument *weakDocument = document;
	NSURL *sharedDirectory = document.documentStore.cacheDirectory;
	document.publicationCommitValidator = ^BOOL(NSURL *cacheDirectory, NSString *definitionFingerprint, NSError **error) {
		MADHeadlessDocument *strongDocument = weakDocument;
		if (strongDocument == nil) return NO;
		return MADMacValidatePublicationCommit(strongDocument, sharedDirectory, cacheDirectory,
											   definitionFingerprint, expectation, error);
	};
}

- (BOOL)configureIsolatedCacheForDocument:(MADHeadlessDocument *)document error:(NSError **)error {
	if (document == nil) return YES;
	// Preserve a result that was already materialized (for example a headless
	// document handed to the app after a refresh); the next refresh uses the
	// isolated directory only for fresh publications.
	if (document.refreshed || document.currentResult != nil || document.nodeResults.count > 0) return YES;
	NSURL *shared = document.documentStore.cacheDirectory;
	if (shared == nil) return YES;
	NSURL *isolated = [shared URLByAppendingPathComponent:[MADURLFactory macDesignerCacheSubdirectoryName] isDirectory:YES];
	// Prefer the app's own namespace when it holds the app's verified publication.
	if (MADMacDirectoryHasPublicationMarkers(isolated) &&
		MADMacAppKitOwnsDirectoryOrDamagedPublication(document, [MADURLFactory macDesignerCacheSubdirectoryName], isolated)) {
		NSURL *directory = MADMacDocumentIsolatedCacheDirectory(document, error);
		if (directory == nil) return NO;
		document.sessionCacheDirectory = directory;
		return YES;
	}
	NSError *detectError = nil;
	BOOL hasCLI = MADMacDocumentSharedCacheHasCLIPublication(document, &detectError);
	if (detectError != nil) {
		if (error) *error = detectError;
		return NO;
	}
	if (!hasCLI) return YES;
	// A receipt written by this app into the shared cache remains the app's own
	// publication; a receipt written by the CLI/serve stays isolated.
	if (MADMacAppKitOwnsDirectoryOrDamagedPublication(document, @"shared", shared)) return YES;
	NSURL *directory = MADMacDocumentIsolatedCacheDirectory(document, error);
	if (directory == nil) return NO;
	document.sessionCacheDirectory = directory;
	return YES;
}

/// Before a refresh publishes, move this session to the private directory if a
/// CLI/serve modern publication has appeared in the shared cache since the app
/// opened the document.  The prior reviewed results stay installed so a failed
/// refresh still leaves them readable and exportable.  Returns NO without
/// publishing if the CLI publication cannot be inspected or the private cache
/// cannot be created.
- (BOOL)isolateCacheBeforeRefreshForDocument:(MADHeadlessDocument *)document error:(NSError **)error {
	if (document == nil) return YES;
	NSURL *shared = document.documentStore.cacheDirectory;
	if (document.sessionCacheDirectory != nil) {
		// A private session cache keeps its unpublished session result; an isolated
		// mac-designer namespace already belongs to the app.
		return YES;
	}
	NSError *detectError = nil;
	BOOL hasCLI = MADMacDocumentSharedCacheHasCLIPublication(document, &detectError);
	if (detectError != nil) {
		if (error) *error = detectError;
		return NO;
	}
	if (!hasCLI) return YES;
	if (shared != nil && MADMacAppKitOwnsDirectory(document, @"shared", shared)) return YES;
	NSURL *directory = MADMacDocumentIsolatedCacheDirectory(document, error);
	if (directory == nil) return NO;
	MADDataResult *priorRoot = document.currentResult;
	NSDictionary<NSNumber *, MADDataResult *> *priorNodes = [document.nodeResults copy];
	document.sessionCacheDirectory = directory;
	if (priorRoot != nil) {
		[document installResult:priorRoot forQueryIdentifier:0 isRoot:YES error:NULL];
	}
	if (priorNodes.count > 0) {
		[document setNodeResults:priorNodes];
	}
	return YES;
}

/// Chooses where the next refresh may publish.  A saved, unmodified document
/// publishes durably into its cache namespace (and is isolated from a CLI
/// publication as before).  Unsaved or edited working definitions have no proven
/// definition fingerprint, so their results stay in an unpublished per-session
/// temporary cache: no receipt can bind them to older saved bytes on disk.
- (BOOL)isUsingOwnedSessionCacheForDocument:(MADHeadlessDocument *)document {
	return document != nil && self.ownedSessionCacheDirectory != nil && document.sessionCacheDirectory != nil &&
		[document.sessionCacheDirectory.path isEqualToString:self.ownedSessionCacheDirectory.path];
}

- (BOOL)prepareCacheForRefreshForDocument:(MADHeadlessDocument *)document
									error:(NSError * _Nullable __autoreleasing *)error {
	if (document == nil) return YES;
	BOOL cleanSaved = (self.fileURL != nil && !self.isDocumentEdited && !self.recoveredWorkingCopy);
	if (!cleanSaved) {
		NSURL *owned = self.ownedSessionCacheDirectory;
		if (owned == nil) {
			owned = [MADURLFactory newURLForTemporaryDirectoryWithPurpose:[MADURLFactory macDesignerCacheSubdirectoryName]
																identifier:NSUUID.UUID.UUIDString];
			NSError *createError = nil;
			if (![MADPrivateStorage prepareManagedDirectoryAtURL:owned
												   createIfMissing:YES
															 error:&createError]) {
				if (error) *error = createError;
				return NO;
			}
			self.ownedSessionCacheDirectory = owned;
		}
		if (document.sessionCacheDirectory == nil ||
			![document.sessionCacheDirectory.path isEqualToString:owned.path]) {
			MADDataResult *priorRoot = document.currentResult;
			NSDictionary<NSNumber *, MADDataResult *> *priorNodes = [document.nodeResults copy];
			document.sessionCacheDirectory = owned;
			if (priorRoot != nil) {
				[document installResult:priorRoot forQueryIdentifier:0 isRoot:YES error:NULL];
			}
			if (priorNodes.count > 0) {
				[document setNodeResults:priorNodes];
			}
		}
		return YES;
	}
	// A saved document that still keeps a session-only result from before its
	// save moves to its durable namespace for the next publication, retaining the
	// prior result in memory if that refresh fails.
	if (self.ownedSessionCacheDirectory != nil && document.sessionCacheDirectory != nil &&
		[document.sessionCacheDirectory.path isEqualToString:self.ownedSessionCacheDirectory.path]) {
		NSURL *shared = document.documentStore.cacheDirectory;
		BOOL useIsolated = NO;
		if (shared != nil) {
			NSURL *isolated = [shared URLByAppendingPathComponent:[MADURLFactory macDesignerCacheSubdirectoryName] isDirectory:YES];
			if (MADMacDirectoryHasPublicationMarkers(isolated) &&
				MADMacAppKitOwnsDirectory(document, [MADURLFactory macDesignerCacheSubdirectoryName], isolated)) {
				useIsolated = YES;
			} else {
				NSError *detectError = nil;
				BOOL hasCLI = MADMacDocumentSharedCacheHasCLIPublication(document, &detectError);
				if (detectError != nil) {
					if (error) *error = detectError;
					return NO;
				}
				if (hasCLI && !MADMacAppKitOwnsDirectory(document, @"shared", shared)) useIsolated = YES;
			}
		}
		NSURL *target = nil;
		if (useIsolated) {
			target = MADMacDocumentIsolatedCacheDirectory(document, error);
			if (target == nil) return NO;
		}
		MADDataResult *priorRoot = document.currentResult;
		NSDictionary<NSNumber *, MADDataResult *> *priorNodes = [document.nodeResults copy];
		document.sessionCacheDirectory = target;
		if (priorRoot != nil) {
			[document installResult:priorRoot forQueryIdentifier:0 isRoot:YES error:NULL];
		}
		if (priorNodes.count > 0) {
			[document setNodeResults:priorNodes];
		}
		return YES;
	}
	return [self isolateCacheBeforeRefreshForDocument:document error:error];
}

- (void)removeOwnedSessionCacheDirectory {
	NSURL *owned = self.ownedSessionCacheDirectory;
	self.ownedSessionCacheDirectory = nil;
	if (owned != nil) {
		[[NSFileManager defaultManager] removeItemAtURL:owned error:NULL];
	}
}

- (void)setParameterValues:(nullable NSDictionary<NSString *, id> *)parameterValues {
	BOOL same = (parameterValues == _parameterValues) ||
		(parameterValues != nil && _parameterValues != nil && [parameterValues isEqualToDictionary:_parameterValues]);
	if (same) return;
	_parameterValues = [parameterValues copy];
	if (self.verifiedDelivery != nil || self.verifiedDeliveryError != nil) {
		[self retireVerifiedDeliveryWithReason:nil closeOnly:NO];
		return;
	}
	if (self.hasRefreshSnapshot || self.isRefreshInFlight) return;
	MADHeadlessDocument *doc = _headlessDocument;
	if (doc == nil || doc.storeContext == nil ||
		(doc.currentResult == nil && doc.nodeResults.count == 0)) return;
	NSError *verifyError = nil;
	if ([self verifyLoadedResultForDocument:doc error:&verifyError]) {
		NSUInteger revision = doc.storeContext.changeRevision;
		NSUInteger queryRevision = doc.storeContext.queryChangeRevision;
		[self captureReviewedSnapshotForDocument:doc
										revision:revision
								   queryRevision:queryRevision
										 durable:YES
									  diskDigest:self.fileURL != nil ? MADMacDocumentDigest(self.fileURL) : nil
									  parameters:[self currentEffectiveParameterValues]];
	} else {
		self.priorResultVerificationError = [self reviewedResultVerificationErrorForUnderlying:verifyError];
	}
}

- (nullable NSDictionary<NSString *, id> *)currentEffectiveParameterValues {
	if (self.parameterValues != nil) return [self.parameterValues copy];
	MADHeadlessDocument *doc = _headlessDocument;
	if (doc != nil && [doc respondsToSelector:@selector(publicationParameterValues)]) {
		NSDictionary<NSString *, id> *values = ((id<MADDocumentPublicationParameterConfiguration>)doc).publicationParameterValues;
		return values.count > 0 ? [values copy] : nil;
	}
	return nil;
}

- (void)clearReviewedSnapshot {
	self.hasRefreshSnapshot = NO;
	self.refreshQueryChangeRevision = 0;
	self.refreshDefinitionRevision = 0;
	self.refreshParameterValues = nil;
	self.refreshResultDurable = NO;
	self.refreshSourceDigest = nil;
	self.refreshGenerationIdentifier = nil;
	self.refreshGenerationIdentifiersByQuery = nil;
	self.priorResultVerificationError = nil;
}

- (void)captureReviewedSnapshotForDocument:(MADHeadlessDocument *)document
								  revision:(NSUInteger)definitionRevision
							 queryRevision:(NSUInteger)queryRevision
								   durable:(BOOL)durable
								diskDigest:(nullable NSString *)diskDigest
								parameters:(nullable NSDictionary<NSString *, id> *)parameters {
	if (document == nil || document.storeContext == nil) {
		[self clearReviewedSnapshot];
		return;
	}
	[self clearReviewedSnapshot];
	MADDataResult *rootResult = document.currentResult;
	NSMutableDictionary<NSNumber *, NSString *> *generations = [NSMutableDictionary dictionary];
	if (rootResult.identifier.length > 0) generations[@0] = rootResult.identifier;
	for (NSNumber *key in document.nodeResults) {
		MADDataResult *nodeResult = document.nodeResults[key];
		if (nodeResult.identifier.length > 0) generations[key] = nodeResult.identifier;
	}
	self.refreshQueryChangeRevision = queryRevision;
	self.refreshDefinitionRevision = definitionRevision;
	self.refreshParameterValues = parameters != nil ? [parameters copy] : nil;
	self.refreshResultDurable = durable;
	self.refreshSourceDigest = durable ? [diskDigest copy] : nil;
	self.refreshGenerationIdentifier = rootResult.identifier;
	self.refreshGenerationIdentifiersByQuery = [generations copy];
	self.hasRefreshSnapshot = YES;
}

- (NSError *)reviewedResultVerificationErrorForUnderlying:(nullable NSError *)underlying {
	NSString *message = NSLocalizedString(@"The saved result could not be verified for this report. Refresh the report before exporting.",
		@"Export refusal when a cached or prior result fails publication verification. Refreshing is the recovery action.");
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = message;
	NSString *reason = underlying.localizedDescription;
	if (reason.length > 0 && ![reason isEqualToString:message]) {
		userInfo[NSLocalizedFailureReasonErrorKey] = reason;
	}
	return [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:userInfo];
}

/// Verifies the loaded durable result against its generation receipt, the
/// document bytes on disk, the node generation and the parameter binding.
- (BOOL)verifyLoadedResultForDocument:(MADHeadlessDocument *)document
								error:(NSError * _Nullable __autoreleasing *)error {
	return [self verifyLoadedResultForDocument:document
									parameters:[self currentEffectiveParameterValues]
					 committedDefinitionDigest:NULL
										 error:error];
}

- (BOOL)verifyLoadedResultForDocument:(MADHeadlessDocument *)document
                           parameters:(nullable NSDictionary<NSString *, id> *)parameters
            committedDefinitionDigest:(NSString * _Nullable * _Nullable)committedDefinitionDigest
                                error:(NSError * _Nullable __autoreleasing *)error {
	if (committedDefinitionDigest != NULL) *committedDefinitionDigest = nil;
	if (document == nil || document.currentResult == nil ||
		document.currentResult.identifier.length == 0) {
		if (error) *error = [self reviewedResultVerificationErrorForUnderlying:nil];
		return NO;
	}
	if (!MADPublicationDocumentSupportsReceipts(document)) {
		if (error) *error = [self reviewedResultVerificationErrorForUnderlying:nil];
		return NO;
	}
	NSDictionary<NSString *, id> *manifest = nil;
	NSError *receiptError = nil;
	MADPublicationReceiptState state = MADPublicationReadReceiptWithParameters(document, parameters, &manifest, &receiptError);
	if (state != MADPublicationReceiptStateValid || manifest == nil) {
		if (error) *error = [self reviewedResultVerificationErrorForUnderlying:receiptError];
		return NO;
	}
	MADDataResult *rootResult = document.currentResult;
	NSString *manifestGeneration = manifest[@"generation"];
	if (![manifestGeneration isKindOfClass:[NSString class]] ||
		![manifestGeneration isEqualToString:rootResult.identifier]) {
		if (error) *error = [self reviewedResultVerificationErrorForUnderlying:nil];
		return NO;
	}
	NSURL *cacheDirectory = rootResult.columnMapURL.URLByDeletingLastPathComponent
		?: document.urlDataTableCache.URLByDeletingLastPathComponent;
	NSError *verifyError = nil;
	BOOL valid = MADPublicationWithLock(cacheDirectory, -1, &verifyError, ^BOOL(NSError **blockError) {
		MADPublicationPin *pin = [MADPublicationPin pinGeneration:rootResult.identifier
												   inCacheDirectory:cacheDirectory
													alreadyLocked:YES
															error:blockError];
		if (pin == nil) return NO;
		BOOL generationOK = MADPublicationVerifyGeneration(manifest, document, rootResult.identifier,
														   parameters, blockError);
		[pin releasePin];
		return generationOK;
	});
	if (!valid) {
		if (error) *error = [self reviewedResultVerificationErrorForUnderlying:verifyError];
		return NO;
	}
	if (committedDefinitionDigest != NULL) {
		id fingerprint = manifest[@"definitionSha256"];
		if (![fingerprint isKindOfClass:[NSString class]] || ((NSString *)fingerprint).length == 0) {
			if (error) *error = [self reviewedResultVerificationErrorForUnderlying:nil];
			return NO;
		}
		*committedDefinitionDigest = [fingerprint copy];
	}
	return YES;
}

/// Captures the reviewed snapshot only after the published result verifies
/// against the manifest that is actually on disk.  A same-path save can land
/// between the background publication commit and this main-thread completion;
/// the snapshot must then record the committed receipt digest (not a mutable
/// expectation), or fail closed as stale.
- (void)captureSuccessfulRefreshSnapshotForDocument:(MADHeadlessDocument *)document
                                 definitionRevision:(NSUInteger)definitionRevision
                                    queryRevision:(NSUInteger)queryRevision
                                       parameters:(nullable NSDictionary<NSString *, id> *)parameters
                                      sessionOnly:(BOOL)sessionOnly {
	// A successful refresh publishes a new result/publication; an attached
	// verified delivery is retired and never switched silently to ordinary rows.
	if (self.verifiedDelivery != nil || self.verifiedDeliveryError != nil) {
		[self retireVerifiedDeliveryWithReason:nil closeOnly:NO];
	}
	if (sessionOnly) {
		[self captureReviewedSnapshotForDocument:document
										revision:definitionRevision
								   queryRevision:queryRevision
										 durable:NO
									  diskDigest:nil
									  parameters:parameters];
		return;
	}
	NSError *verifyError = nil;
	NSString *committedDigest = nil;
	if ([self verifyLoadedResultForDocument:document
								 parameters:parameters
				  committedDefinitionDigest:&committedDigest
									  error:&verifyError] &&
		committedDigest.length > 0) {
		[self captureReviewedSnapshotForDocument:document
										revision:definitionRevision
								   queryRevision:queryRevision
										 durable:YES
									  diskDigest:committedDigest
									  parameters:parameters];
		return;
	}
	[self clearReviewedSnapshot];
	self.priorResultVerificationError = [self reviewedResultVerificationErrorForUnderlying:verifyError];
	MADLogError("refresh result failed publication verification code=%ld", (long)verifyError.code);
}

- (void)scheduleAutomaticSaveReconsideration {
	__weak typeof(self) weakSelf = self;
	dispatch_async(dispatch_get_main_queue(), ^{
		__strong typeof(weakSelf) strongSelf = weakSelf;
		[strongSelf considerAutomaticSave];
	});
}

- (BOOL)verifyGenerationForResult:(MADDataResult *)result
							query:(RptqQuery *)node
							error:(NSError * _Nullable __autoreleasing *)error {
	MADHeadlessDocument *document = _headlessDocument;
	if (document == nil || node == nil || result == nil || result.identifier.length == 0) {
		if (error) *error = [self reviewedResultVerificationErrorForUnderlying:nil];
		return NO;
	}
	NSDictionary<NSString *, id> *parameters = self.refreshParameterValues ?: [self currentEffectiveParameterValues];
	NSDictionary<NSString *, id> *manifest = nil;
	NSError *receiptError = nil;
	MADPublicationReceiptState state = MADPublicationReadReceiptWithParameters(document, parameters, &manifest, &receiptError);
	if (state != MADPublicationReceiptStateValid || manifest == nil) {
		if (error) *error = [self reviewedResultVerificationErrorForUnderlying:receiptError];
		return NO;
	}
	NSString *expectedToken = nil;
	if ([self queryIsReportRoot:node]) {
		id generation = manifest[@"generation"];
		expectedToken = [generation isKindOfClass:[NSString class]] ? generation : nil;
	} else {
		id nodes = manifest[@"nodes"];
		if ([nodes isKindOfClass:[NSDictionary class]]) {
			id entry = ((NSDictionary *)nodes)[[NSString stringWithFormat:@"%lld", (long long)node.identifier]];
			if ([entry isKindOfClass:[NSDictionary class]]) {
				id generation = ((NSDictionary *)entry)[@"generation"];
				if ([generation isKindOfClass:[NSString class]]) expectedToken = generation;
			}
		}
	}
	if (expectedToken.length == 0 || ![expectedToken isEqualToString:result.identifier]) {
		// Another publisher (for example the CLI in the shared cache namespace)
		// may have replaced the receipt since this AppKit result was produced.
		// The reviewed result was verified then; confirm its own materialized
		// generation files are intact without importing the other publication.
		NSFileManager *fileManager = [NSFileManager defaultManager];
		NSURL *rowURL = result.rowDatabaseURL;
		NSURL *cacheDirectory = result.columnMapURL.URLByDeletingLastPathComponent
			?: document.urlDataTableCache.URLByDeletingLastPathComponent;
		NSURL *retainedMapURL = (cacheDirectory != nil && result.identifier.length > 0)
			? [cacheDirectory URLByAppendingPathComponent:[result.identifier stringByAppendingPathExtension:@"mdcache"]]
			: nil;
		NSURL *mapURL = (retainedMapURL != nil && [fileManager fileExistsAtPath:retainedMapURL.path])
			? retainedMapURL : result.columnMapURL;
		NSDictionary *rowAttributes = rowURL != nil ? [fileManager attributesOfItemAtPath:rowURL.path error:NULL] : nil;
		NSData *mapData = mapURL != nil ? [NSData dataWithContentsOfURL:mapURL options:0 error:NULL] : nil;
		id mapPlist = mapData != nil
			? [NSPropertyListSerialization propertyListWithData:mapData options:NSPropertyListImmutable format:NULL error:NULL]
			: nil;
		NSString *rowName = [mapPlist isKindOfClass:[NSDictionary class]] ? ((NSDictionary *)mapPlist)[@"urlFastCache"] : nil;
		BOOL intact = rowAttributes != nil &&
			[rowAttributes[NSFileSize] unsignedLongLongValue] > 0 &&
			rowURL.lastPathComponent.length > 0 &&
			[mapPlist isKindOfClass:[NSDictionary class]] &&
			[rowName isEqualToString:rowURL.lastPathComponent];
		if (!intact) {
			if (error) {
				*error = [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The result's published generation is no longer available; refresh the report before exporting.",
						@"Export refusal when the reviewed result's materialized generation files are missing or inconsistent.") }];
			}
			return NO;
		}
		return YES;
	}
	NSURL *cacheDirectory = result.columnMapURL.URLByDeletingLastPathComponent
		?: document.urlDataTableCache.URLByDeletingLastPathComponent;
	NSError *verifyError = nil;
	BOOL valid = MADPublicationWithLock(cacheDirectory, -1, &verifyError, ^BOOL(NSError **blockError) {
		MADPublicationPin *pin = [MADPublicationPin pinGeneration:result.identifier
												   inCacheDirectory:cacheDirectory
													alreadyLocked:YES
															error:blockError];
		if (pin == nil) return NO;
		BOOL ok = MADPublicationVerifyGeneration(manifest, document, result.identifier, parameters, blockError);
		[pin releasePin];
		return ok;
	});
	if (!valid) {
		if (error) *error = [self reviewedResultVerificationErrorForUnderlying:verifyError];
		return NO;
	}
	return YES;
}

- (void)adoptHeadlessDocument:(MADHeadlessDocument *)headlessDocument {
	self.verifiedDeliveryClosed = NO;
	[self retireVerifiedDeliveryWithReason:nil closeOnly:YES];
	[self invalidateRefreshForDocumentChange];
	_headlessDocument = headlessDocument;
	[self attachPublicationHooksForDocument:headlessDocument];
	[self clearReviewedSnapshot];
	NSError *cacheError = nil;
	if (![self configureIsolatedCacheForDocument: headlessDocument error:&cacheError]) {
		os_log_error(OS_LOG_DEFAULT, "Could not isolate the AppKit cache for the adopted document: %@",
					 cacheError.localizedDescription ?: @"unknown error");
	}
	_selectedQuery = nil;
	if (headlessDocument.fileURL != nil) {
		self.fileURL = headlessDocument.fileURL;
		[self noteRecentDocumentURL:headlessDocument.fileURL];
	}
	if (self.fileURL != nil) {
		self.sourceDigestAtOpen = MADMacDocumentDigest(self.fileURL);
	}
	BOOL hasResult = headlessDocument.currentResult != nil || headlessDocument.nodeResults.count > 0;
	if (hasResult && headlessDocument.storeContext != nil) {
		NSUInteger changeRevision = headlessDocument.storeContext.changeRevision;
		NSUInteger queryRevision = headlessDocument.storeContext.queryChangeRevision;
		NSDictionary<NSString *, id> *parameters = [self currentEffectiveParameterValues];
		if (headlessDocument.refreshed) {
			BOOL durable = NO;
			NSString *diskDigest = nil;
			if (self.fileURL != nil) {
				NSError *verifyError = nil;
				if ([self verifyLoadedResultForDocument:headlessDocument error:&verifyError]) {
					durable = YES;
					diskDigest = self.sourceDigestAtOpen ?: MADMacDocumentDigest(self.fileURL);
				} else {
					NSURL *cacheDirectory = headlessDocument.urlDataTableCache.URLByDeletingLastPathComponent;
					if (MADMacDirectoryHasPublicationMarkers(cacheDirectory)) {
						// A published result that fails verification must fail closed, not
						// masquerade as a valid session-only result.
						self.priorResultVerificationError = [self reviewedResultVerificationErrorForUnderlying:verifyError];
					} else {
						[self captureReviewedSnapshotForDocument:headlessDocument
														revision:changeRevision
												   queryRevision:queryRevision
														 durable:NO
													  diskDigest:nil
													  parameters:parameters];
					}
					goto adoptedVerificationDone;
				}
			}
			[self captureReviewedSnapshotForDocument:headlessDocument
											revision:changeRevision
									   queryRevision:queryRevision
											 durable:durable
										  diskDigest:diskDigest
										  parameters:parameters];
		} else {
			NSError *verifyError = nil;
			if ([self verifyLoadedResultForDocument:headlessDocument error:&verifyError]) {
				[self captureReviewedSnapshotForDocument:headlessDocument
												revision:changeRevision
										   queryRevision:queryRevision
												 durable:YES
											  diskDigest:self.fileURL != nil ? MADMacDocumentDigest(self.fileURL) : nil
											  parameters:parameters];
			} else {
				self.priorResultVerificationError = [self reviewedResultVerificationErrorForUnderlying:verifyError];
			}
		}
	adoptedVerificationDone:;
	}
	[self rebuildSectionsLayout];
	[self updateWindowRepresentations];
	[self beginRecoverySession];
	[[NSNotificationCenter defaultCenter] postNotificationName:@"MADMacDocumentDidReplaceHeadlessNotification"
														object:self];
	if (self.verifiedDeliveryProvider != nil) {
		(void)[self resolveVerifiedDeliveryIfProvisionedWithError:NULL];
	}
}

- (BOOL)readFromURL:(NSURL *)url ofType:(NSString *) __unused typeName error:(NSError * __autoreleasing *)outError {
	self.verifiedDeliveryClosed = NO;
	[self retireVerifiedDeliveryWithReason:nil closeOnly:YES];
	[self invalidateRefreshForDocumentChange];
	MADHeadlessDocument *doc = [[self class] headlessDocumentWithContentsOfURL:url error:outError];
	if (doc == nil) {
		return NO;
	}
	_headlessDocument = doc;
	if (![self configureIsolatedCacheForDocument: doc error:outError]) {
		_headlessDocument = nil;
		return NO;
	}
	[self attachPublicationHooksForDocument:doc];
	_selectedQuery = nil;
	[self clearReviewedSnapshot];
	self.sourceDigestAtOpen = MADMacDocumentDigest(url);
	self.recoveredWorkingCopy = NO;
	self.automaticSavePaused = NO;
	self.automaticSaveSuppressionCount = 0;
	self.closing = NO;
	[doc resetCache];
	if (doc.currentResult != nil || doc.nodeResults.count > 0) {
		NSError *verifyError = nil;
		if ([self verifyLoadedResultForDocument:doc error:&verifyError]) {
			NSUInteger changeRevision = doc.storeContext.changeRevision;
			NSUInteger queryRevision = doc.storeContext.queryChangeRevision;
			[self captureReviewedSnapshotForDocument:doc
											revision:changeRevision
									   queryRevision:queryRevision
											 durable:YES
										  diskDigest:self.sourceDigestAtOpen
										  parameters:[self currentEffectiveParameterValues]];
		} else {
			self.priorResultVerificationError = [self reviewedResultVerificationErrorForUnderlying:verifyError];
		}
	}
	[self rebuildSectionsLayout];
	[self noteRecentDocumentURL:url];
	[self updateWindowRepresentations];
	if (![url.path containsString:@"/Recovery/"]) {
		[self beginRecoverySession];
	}
	[[NSNotificationCenter defaultCenter] postNotificationName:@"MADMacDocumentDidReplaceHeadlessNotification"
														object:self];
	return YES;
}

// NSDocument's default Save As / untitled Save panel path calls a private
// NSSavePanel reuse method that NSLocalSavePanel (the panel used while the app
// keeps NSUseRemoteSavePanel off for its custom Open panel) does not implement
// on macOS 26.  Present the panel directly and route the accepted URL through
// the same saveToURL: contract as every other save.
- (IBAction)saveDocument:(nullable id)sender {
	if (self.fileURL == nil) {
		[self presentSavePanelForOperation:NSSaveOperation completion:nil];
		return;
	}
	[super saveDocument:sender];
}

- (IBAction)saveDocumentAs:(nullable id)sender {
	[self presentSavePanelForOperation:NSSaveAsOperation completion:nil];
}

- (void)saveDocumentWithDelegate:(nullable id)delegate
				 didSaveSelector:(nullable SEL)didSaveSelector
					 contextInfo:(nullable void *)contextInfo {
	if (self.fileURL != nil) {
		[super saveDocumentWithDelegate:delegate didSaveSelector:didSaveSelector contextInfo:contextInfo];
		return;
	}
	[self presentSavePanelForOperation:NSSaveOperation completion:^(BOOL saved) {
		if (delegate != nil && didSaveSelector != NULL && [delegate respondsToSelector:didSaveSelector]) {
			typedef void (*MADSavePanelDelegateCallback)(id, SEL, NSDocument *, BOOL, void *);
			MADSavePanelDelegateCallback callback = (MADSavePanelDelegateCallback)[delegate methodForSelector:didSaveSelector];
			if (callback != NULL) callback(delegate, didSaveSelector, self, saved, contextInfo);
		}
	}];
}

- (void)presentSavePanelForOperation:(NSSaveOperationType)operation {
	[self presentSavePanelForOperation:operation completion:nil];
}

- (void)presentSavePanelForOperation:(NSSaveOperationType)operation
						  completion:(nullable void (^)(BOOL saved))completion {
	if (self.isRefreshInFlight && (operation == NSSaveAsOperation || self.fileURL == nil)) {
		[self showSaveDuringRefreshRefusal];
		if (completion) completion(NO);
		return;
	}
	if (self.activeSavePanel != nil) {
		[self.activeSavePanel makeKeyAndOrderFront:nil];
		if (completion) completion(NO);
		return;
	}
	NSSavePanel *panel = [NSSavePanel savePanel];
	panel.title = operation == NSSaveAsOperation
		? NSLocalizedString(@"Save As…", @"File menu item that saves the report under a new name.")
		: NSLocalizedString(@"Save", @"File menu item that saves the report.");
	panel.prompt = NSLocalizedString(@"Save", @"File menu item that saves the report.");
	panel.canCreateDirectories = YES;
	panel.allowedContentTypes = [MADMacDocumentController allowedMadContentTypes];
	if (self.fileURL != nil) {
		panel.directoryURL = self.fileURL.URLByDeletingLastPathComponent;
		panel.nameFieldStringValue = self.fileURL.lastPathComponent;
	} else {
		NSString *displayName = self.displayName.length > 0
			? self.displayName : NSLocalizedString(@"Untitled", @"An unnamed report.");
		panel.nameFieldStringValue = [NSString stringWithFormat:@"%@.mad", displayName];
	}
	NSString *typeName = self.fileType ?: @"com.everydayapps.productivity.mad";
	self.activeSavePanel = panel;
	__weak typeof(self) weakSelf = self;
	void (^handler)(NSModalResponse) = ^(NSModalResponse response) {
		MADMacDocument *strongSelf = weakSelf;
		if (strongSelf == nil) {
			if (completion) completion(NO);
			return;
		}
		strongSelf.activeSavePanel = nil;
		if (response != NSModalResponseOK || panel.URL == nil) {
			if (completion) completion(NO);
			return;
		}
		[strongSelf saveToURL:panel.URL
					   ofType:typeName
			 forSaveOperation:operation
			completionHandler:^(NSError * _Nullable error) {
				if (error != nil) [strongSelf presentError:error];
				if (completion) completion(error == nil);
			}];
	};
	NSWindow *window = self.windowForSheet;
	if (window != nil) {
		[panel beginSheetModalForWindow:window completionHandler:handler];
	} else {
		NSModalResponse response = [panel runModal];
		handler(response);
	}
}

- (void)showSaveDuringRefreshRefusal {
	NSString *message = NSLocalizedString(@"Wait for the current refresh to finish before saving under a different name.",
		@"Save/Save As refusal while a refresh is still running.");
	NSWindow *window = self.windowForSheet;
	if (window != nil && window.isVisible) {
		NSAlert *alert = [[NSAlert alloc] init];
		alert.alertStyle = NSAlertStyleWarning;
		alert.messageText = NSLocalizedString(@"Cannot Save While Refreshing", @"Alert title when Save or Save As is attempted during a refresh.");
		alert.informativeText = message;
		[alert addButtonWithTitle:NSLocalizedString(@"OK", @"Default acknowledgement button title.")];
		[alert beginSheetModalForWindow:window completionHandler:nil];
	} else {
		[self presentError:[NSError errorWithDomain:@"MADMacDocument" code:29 userInfo:@{ NSLocalizedDescriptionKey: message }]];
	}
}

- (nullable MADMacSaveContext *)currentSaveContext {
	@synchronized(self) {
		return self.saveContexts.lastObject;
	}
}

- (BOOL)saveInProgress {
	@synchronized(self) {
		return self.saveContexts.count > 0;
	}
}

- (void)saveToURL:(NSURL *)url
		   ofType:(NSString *)typeName
 forSaveOperation:(NSSaveOperationType)saveOperation
completionHandler:(void (^)(NSError * _Nullable))completionHandler {
	MADMacSaveContext *saveContext = [[MADMacSaveContext alloc] init];
	saveContext.destinationURL = url;
	saveContext.operation = saveOperation;
	@synchronized(self) {
		saveContext.reconcilesIdentity = (self.saveContexts.count == 0);
		[self.saveContexts addObject:saveContext];
	}
	__weak typeof(self) weakSelf = self;
	[super saveToURL:url ofType:typeName forSaveOperation:saveOperation completionHandler:^(NSError * _Nullable error) {
		typeof(self) strongSelf = weakSelf;
		if (strongSelf == nil) {
			if (completionHandler) completionHandler(error);
			return;
		}
		@synchronized(strongSelf) {
			[strongSelf.saveContexts removeObjectIdenticalTo:saveContext];
		}
		BOOL firstSaveContext = saveContext.reconcilesIdentity;
		NSURL *destination = saveContext.destinationURL ?: url;
		NSSaveOperationType operation = saveContext.operation;
		BOOL didWrite = saveContext.hasWritten;
		BOOL preservesReviewed = saveContext.preservesReviewedResult;
		NSString *writtenDigest = saveContext.writtenDigest;
		NSUInteger writtenRevision = saveContext.writtenRevision;
		__block void (^finish)(void) = ^{
			if (error == nil && didWrite) {
				// Every completed write owns its destination's identity, recovery
				// and snapshot.  A nested or overlapping save that completes first
				// must not leave the document bound to an outer operation's path.
				[strongSelf reconcileSuccessfulSaveToURL:destination operation:operation writtenDigest:writtenDigest preservesReviewedResult:preservesReviewed];
				RptqStoreContext *context = strongSelf.managedObjectContext;
				if (context != nil && context.changeRevision != writtenRevision) {
					// An edit arrived after the archive snapshot was written.  The
					// save must not mark that newer revision clean.
					if (!strongSelf.isDocumentEdited) [strongSelf updateChangeCount:NSChangeDone];
					[strongSelf scheduleRecoveryCheckpoint];
					MADLogInfo("save kept newer uncommitted edit");
				}
			}
			if (firstSaveContext) [strongSelf finishAutomaticSaveRequestWithError:error];
			if (completionHandler) completionHandler(error);
		};
		if ([NSThread isMainThread]) {
			finish();
		} else {
			dispatch_async(dispatch_get_main_queue(), finish);
		}
	}];
}

- (void)reconcileSuccessfulSaveToURL:(nullable NSURL *)finalURL
						   operation:(NSSaveOperationType)operation
					   writtenDigest:(nullable NSString *)writtenDigest
			preservesReviewedResult:(BOOL)preservesReviewedResult {
	if (finalURL == nil || operation == NSSaveToOperation || _headlessDocument == nil) return;
	// A document write changes the saved bytes (and on Save As the namespace);
	// an attached verified delivery is retired rather than rebound silently.
	if (self.verifiedDelivery != nil || self.verifiedDeliveryError != nil) {
		[self retireVerifiedDeliveryWithReason:nil closeOnly:NO];
	}
	NSString *digest = MADMacDocumentDigest(finalURL) ?: writtenDigest;
	NSURL *previousHeadlessURL = _headlessDocument.fileURL;
	BOOL samePath = previousHeadlessURL != nil &&
		[previousHeadlessURL.path.stringByStandardizingPath isEqualToString: finalURL.path.stringByStandardizingPath];
	BOOL sameFile = samePath || MADMacDocumentURLsAreSameFile(previousHeadlessURL, finalURL);
	self.sourceDigestAtOpen = digest;
	self.recoveredWorkingCopy = NO;
	self.automaticSavePaused = NO;
	if (sameFile && self.activePublicationExpectation != nil && self.isRefreshInFlight) {
		RptqStoreContext *revisionContext = _headlessDocument.storeContext;
		NSUInteger savedRevision = revisionContext != nil ? revisionContext.changeRevision : 0;
		if (savedRevision == self.activePublicationExpectation.definitionRevision) {
			[self.activePublicationExpectation updateExpectedSourceDigest:digest];
		}
	}
	if (!sameFile) {
		// Genuine Save As / untitled or recovered first-save rebinding.
		[self invalidateRefreshForDocumentChange];
		[self clearReviewedSnapshot];
		[_headlessDocument adoptWorkingSourceURL: finalURL];
		[self removeOwnedSessionCacheDirectory];
		NSError *isolateError = nil;
		if (![self configureIsolatedCacheForDocument: _headlessDocument error: &isolateError]) {
			os_log_error(OS_LOG_DEFAULT, "Saved %@ but could not isolate the AppKit cache: %@",
						 finalURL.lastPathComponent, isolateError.localizedDescription ?: @"unknown error");
		}
	} else if (self.hasRefreshSnapshot && self.refreshResultDurable && preservesReviewedResult) {
		// A same-path save re-serializes the unchanged working definition.  The
		// durable publication still describes exactly this definition (its edit
		// revision and parameters matched before the write), so update the
		// receipt's definition fingerprint to the committed bytes rather than
		// leaving the reviewed result falsely stale or blessing an edited one.
		// A reopened composed document may not have loaded node results; rewriting
		// the receipt from only the root would drop node generations, so leave the
		// result stale rather than corrupting the publication.
		NSURL *cacheDirectory = _headlessDocument.urlDataTableCache.URLByDeletingLastPathComponent;
		NSURL *sharedDirectory = _headlessDocument.documentStore.cacheDirectory;
		NSString *token = nil;
		if (cacheDirectory != nil && sharedDirectory != nil) {
			if ([cacheDirectory.path isEqualToString: sharedDirectory.path]) token = @"shared";
			else if ([cacheDirectory.lastPathComponent isEqualToString:[MADURLFactory macDesignerCacheSubdirectoryName]]) token = [MADURLFactory macDesignerCacheSubdirectoryName];
		}
		NSError *restampError = nil;
		BOOL restamped = NO;
		if (token == nil) {
			restampError = [NSError errorWithDomain:@"MADMacDocument" code:28 userInfo:nil];
		} else if (self.isComposed && _headlessDocument.nodeResults.count == 0) {
			restampError = [NSError errorWithDomain:@"MADMacDocument" code:27 userInfo:nil];
		} else {
			restamped = MADPublicationWithLock(cacheDirectory, -1, &restampError, ^BOOL(NSError **blockError) {
				if (!MADMacAppKitOwnsDirectory(_headlessDocument, token, cacheDirectory)) {
					if (blockError) *blockError = [NSError errorWithDomain:@"MADMacDocument" code:25 userInfo:nil];
					return NO;
				}
				NSString *manifestGeneration = MADMacManifestGenerationAtDirectory(cacheDirectory);
				if (self.refreshGenerationIdentifier.length > 0 &&
					![manifestGeneration isEqualToString:self.refreshGenerationIdentifier]) {
					if (blockError) *blockError = [NSError errorWithDomain:@"MADMacDocument" code:26 userInfo:nil];
					return NO;
				}
				NSURL *manifestURL = [cacheDirectory URLByAppendingPathComponent:[MADURLFactory publicationManifestFileName] isDirectory:NO];
				NSData *manifestData = [NSData dataWithContentsOfURL:manifestURL options:0 error:NULL];
				id manifestObject = nil;
				if (manifestData != nil) {
					@try { manifestObject = [NSJSONSerialization JSONObjectWithData:manifestData options:0 error:NULL]; }
					@catch (__unused NSException *exception) { manifestObject = nil; }
				}
				NSString *existingDefinition = [manifestObject isKindOfClass:[NSDictionary class]]
					? ((NSDictionary *)manifestObject)[@"definitionSha256"] : nil;
				if (self.refreshSourceDigest.length > 0 &&
					![existingDefinition isEqualToString:self.refreshSourceDigest]) {
					if (blockError) *blockError = [NSError errorWithDomain:@"MADMacDocument" code:31 userInfo:nil];
					return NO;
				}
				return MADPublicationWriteReceipt(_headlessDocument, digest, self.refreshParameterValues, blockError);
			});
		}
		if (restamped) {
			self.refreshSourceDigest = digest;
			MADLogInfo("save refreshed the publication definition identity");
		} else {
			MADLogError("save could not refresh the publication identity code=%ld", (long)restampError.code);
		}
	}
	[self noteRecentDocumentURL: finalURL];
	[self updateWindowRepresentations];
	[self beginRecoverySessionForURL: finalURL];
	MADLogInfo("save committed operation=%ld sameFile=%d durable=%d", (long)operation, sameFile,
			   self.hasRefreshSnapshot && self.refreshResultDurable);
}

- (BOOL)writeToURL:(NSURL *)url
			ofType:(NSString *) __unused typeName
  forSaveOperation:(NSSaveOperationType)saveOperation
originalContentsURL:(NSURL *) __unused absoluteOriginalContentsURL
			 error:(NSError * __autoreleasing *)outError {
	if (_headlessDocument == nil) {
		if (outError != NULL) {
			*outError = [NSError errorWithDomain:@"MADMacDocument"
											code:1
										userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"No active report store to write.", @"Error: the document has no open report store.") }];
		}
		return NO;
	}
	MADMacSaveContext *saveContext = self.currentSaveContext;
	BOOL insideDocumentSave = saveContext != nil;
	NSURL *finalDestination = insideDocumentSave ? saveContext.destinationURL : url;
	// NSDocument safe-saving passes an intermediate temporary write URL.  The
	// external-change check compares the document's own saved source, not that
	// intermediate path; the source digest is refreshed only after the AppKit
	// save operation commits the final destination.
	BOOL writingSource = NO;
	if (self.fileURL != nil && finalDestination != nil) {
		if ([finalDestination.path.stringByStandardizingPath isEqualToString: self.fileURL.path.stringByStandardizingPath] ||
			MADMacDocumentURLsAreSameFile(finalDestination, self.fileURL)) {
			writingSource = YES;
		}
	}
	if (!writingSource && self.isRefreshInFlight) {
		if (outError != NULL) {
			*outError = [NSError errorWithDomain:@"MADMacDocument"
											code:29
										userInfo:@{ NSLocalizedDescriptionKey:
														NSLocalizedString(@"Wait for the current refresh to finish before saving under a different name.",
																		  @"Save/Save As refusal while a refresh is still running.") }];
		}
		return NO;
	}
	if (writingSource && self.sourceDigestAtOpen.length > 0) {
		NSString *current = MADMacDocumentDigest(self.fileURL);
		if (current == nil || ![current isEqualToString: self.sourceDigestAtOpen]) {
			if (outError != NULL) {
				*outError = [NSError errorWithDomain:@"MADMacDocument"
												code:17
											userInfo:@{ NSLocalizedDescriptionKey:
															NSLocalizedString(@"The report changed on disk since it was opened. Save a copy or reopen it before saving.",
																			  @"Error: an explicit save found the source document changed or removed.") }];
			}
			return NO;
		}
	}
	BOOL preservesReviewed = (self.hasRefreshSnapshot && self.refreshResultDurable &&
		[self isResultCurrentForQuery:self.selectedQuery error:NULL]);
	[_headlessDocument invalidateQueryAndModelCaches];
	BOOL wrote = [_headlessDocument writeToURL:url reproducible:NO error:outError];
	if (!wrote) return NO;
	NSString *writtenDigest = MADMacDocumentDigest(url);
	if (insideDocumentSave) {
		// Writing bytes is separate from committing identity: AppKit still has to
		// move this intermediate file to the final destination.  Each save call
		// owns its context, so a nested/overlapping operation cannot overwrite
		// another operation's write state.
		saveContext.hasWritten = YES;
		saveContext.writtenDigest = writtenDigest;
		saveContext.preservesReviewedResult = preservesReviewed;
		RptqStoreContext *context = _headlessDocument.storeContext;
		saveContext.writtenRevision = context != nil ? context.changeRevision : 0;
		return YES;
	}
	// A direct writeToURL caller writes the destination itself.
	if (saveOperation != NSSaveToOperation) {
		[self reconcileSuccessfulSaveToURL:(finalDestination ?: url)
								 operation:saveOperation
							 writtenDigest:writtenDigest
				  preservesReviewedResult:preservesReviewed];
	} else {
		MADLogInfo("save copy written");
	}
	return YES;
}

#pragma mark - Rename & Recent Documents

- (void)noteRecentDocumentURL:(nullable NSURL *)url {
	if (url == nil || !url.isFileURL) return;
	NSURL *recentURL = url;
	[[NSDocumentController sharedDocumentController] noteNewRecentDocumentURL:recentURL];
}

- (NSString *)windowSubtitle {
	if (self.recoveryError != nil) {
		return [NSString stringWithFormat:
			NSLocalizedString(@"Recovery unavailable: %@", @"Window subtitle when a recovery checkpoint failed. %@ is the error."),
			self.recoveryError.localizedDescription ?: @""];
	}
	if (self.recoveredWorkingCopy) {
		return NSLocalizedString(@"Recovered unsaved work", @"Window subtitle for a working copy adopted from recovery.");
	}
	return self.isComposed
		? NSLocalizedString(@"Composition Report", @"Window subtitle: a report that combines one or more child reports.")
		: NSLocalizedString(@"Standard Report", @"Window subtitle: an ordinary single-source report.");
}

/// Keeps the window title bar and its proxy icon in step with the document's file URL.
- (void)updateWindowRepresentations {
	NSURL * _Nullable url = self.fileURL;
	NSString *title = self.displayName;
	NSString *subtitle = [self windowSubtitle];
	for (NSWindowController *controller in self.windowControllers) {
		NSWindow *window = controller.window;
		if (window == nil) continue;
		if (url != nil) {
			window.representedURL = url;
		}
		if (title.length > 0) {
			window.title = title;
		}
		if (@available(macOS 11.0, *)) {
			window.subtitle = subtitle;
		}
	}
}

- (BOOL)renameToURL:(NSURL *)newURL error:(NSError * _Nullable __autoreleasing *)outError {
	if (newURL == nil || !newURL.isFileURL) {
		if (outError != NULL) {
			*outError = [NSError errorWithDomain:@"MADMacDocument"
											code:12
										userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"The new name is not a valid file location.", @"Rename error: the destination is not a file URL.") }];
		}
		return NO;
	}
	NSURL *oldURL = self.fileURL;
	if (oldURL == nil) {
		if (outError != NULL) {
			*outError = [NSError errorWithDomain:@"MADMacDocument"
											code:13
										userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"This report has not been saved yet, so it cannot be renamed.", @"Rename error: the document has no file on disk.") }];
		}
		return NO;
	}
	if ([newURL isEqual:oldURL]) {
		return YES;
	}
	NSString *destinationPath = newURL.path;
	if (destinationPath.length > 0 && [[NSFileManager defaultManager] fileExistsAtPath:destinationPath]) {
		if (outError != NULL) {
			*outError = [NSError errorWithDomain:@"MADMacDocument"
											code:14
										userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"A file with that name already exists. Choose a different name.", @"Rename error: the destination file exists.") }];
		}
		return NO;
	}
	if (_headlessDocument == nil) {
		if (outError != NULL) {
			*outError = [NSError errorWithDomain:@"MADMacDocument"
											code:15
										userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"There is no open report to rename.", @"Rename error: the document has no open store.") }];
		}
		return NO;
	}

	// Write the current contents at the new location first; only then remove the old
	// file, so a failed write leaves the document exactly where it was.
	NSError *writeError = nil;
	NSString *fileType = self.fileType ?: @"";
	if (![self writeToURL:newURL ofType:fileType forSaveOperation:NSSaveOperation originalContentsURL:nil error:&writeError]) {
		if (outError != NULL) *outError = writeError;
		return NO;
	}
	[[NSFileManager defaultManager] removeItemAtURL:oldURL error:NULL];

	self.fileURL = newURL;
	self.displayName = newURL.lastPathComponent;
	[self updateChangeCount:NSChangeCleared];
	[self noteRecentDocumentURL:newURL];
	[self updateWindowRepresentations];
	return YES;
}

- (BOOL)renameToDisplayName:(nullable NSString *)displayName error:(NSError * _Nullable __autoreleasing *)outError {
	NSString *trimmed = [displayName stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
	if (trimmed.length == 0) {
		if (outError != NULL) {
			*outError = [NSError errorWithDomain:@"MADMacDocument"
											code:16
										userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"Enter a name for the report.", @"Rename error: the new name is empty.") }];
		}
		return NO;
	}
	NSURL *current = self.fileURL;
	if (current == nil) {
		if (outError != NULL) {
			*outError = [NSError errorWithDomain:@"MADMacDocument"
											code:13
										userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"This report has not been saved yet, so it cannot be renamed.", @"Rename error: the document has no file on disk.") }];
		}
		return NO;
	}
	NSString *extension = current.pathExtension.length > 0 ? current.pathExtension : @"mad";
	NSString *file = trimmed.lastPathComponent;
	if (![[file.pathExtension lowercaseString] isEqualToString:[extension lowercaseString]]) {
		file = [file stringByAppendingPathExtension:extension];
	}
	NSURL *destination = [[current URLByDeletingLastPathComponent] URLByAppendingPathComponent:file];
	return [self renameToURL:destination error:outError];
}

- (IBAction)renameDocument:(nullable id)sender {
	MADMacWindowController *controller = (MADMacWindowController *)self.windowControllers.firstObject;
	if ([controller respondsToSelector:@selector(presentRenameSheet:)]) {
		[controller presentRenameSheet:sender];
		return;
	}
	[super renameDocument:sender];
}

#pragma mark - Sections & Mutation

- (void)rebuildSectionsLayout {
	RptqStoreContext *context = self.managedObjectContext;
	if (context == nil) return;
	Class dbClass = _headlessDocument.database ? [_headlessDocument.database class] : Nil;
	int64_t queryIdentifier = self.selectedQuery != nil ? self.selectedQuery.identifier : 0;
	_sectionsLayout = [[MADSectionsLayout alloc] initWithManagedObjectContext:context
																databaseClass:dbClass
															  queryIdentifier:queryIdentifier];
}

- (void)notifyDocumentMutated {
	if (self.verifiedDelivery != nil || self.verifiedDeliveryError != nil) {
		[self retireVerifiedDeliveryWithReason:nil closeOnly:NO];
	}
	[self updateChangeCount:NSChangeDone];
	[self scheduleRecoveryCheckpoint];
	[_headlessDocument invalidateQueryAndModelCaches];
	[self rebuildSectionsLayout];
	NSError *saveError = nil;
	if ([self requiresComposedStore]) {
		[self.managedObjectContext saveComposed:&saveError];
	} else {
		[self.managedObjectContext save:&saveError];
	}
	[[NSNotificationCenter defaultCenter] postNotificationName:MADMacDocumentDidMutateNotification
														object:self];
}

- (NSArray<RptqDocumentSection *> *)orderedSections {
	RptqDocument *doc = self.rptqDocument;
	RptqQuery *query = self.selectedQuery;
	if (doc == nil || query == nil) return @[];
	// The selected node's bands.  For the report root (the explicit composed root, or a
	// Standard Report's single query) this is the document's five sections plus its groups,
	// so the ordinary report path is unchanged.
	return [query orderedLayoutSectionsForDocument:doc] ?: @[];
}

- (NSString *)displayTitleForSection:(RptqDocumentSection *)section {
	if (section == nil) return @"";
	switch (section.type) {
		case MADDocumentSectionTypeReportHeader:
			return NSLocalizedString(@"Report Header", @"Report band name; matches the designer's band list.");
		case MADDocumentSectionTypePageHeader:
			return NSLocalizedString(@"Page Header", @"Report band name; matches the designer's band list.");
		case MADDocumentSectionTypeBody:
			return NSLocalizedString(@"Report Detail", @"Report band name; the repeated detail band.");
		case MADDocumentSectionTypePageFooter:
			return NSLocalizedString(@"Page Footer", @"Report band name; matches the designer's band list.");
		case MADDocumentSectionTypeReportFooter:
			return NSLocalizedString(@"Report Footer", @"Report band name; matches the designer's band list.");
		case MADDocumentSectionTypeGroupHeader: {
			NSString *field = [section.inGroup fieldNameNice];
			return field.length > 0
				? [[NSString alloc] initWithFormat:NSLocalizedString(@"Group Header (%@)", @"Report band name with the grouping field, e.g. Group Header (Region)."), field]
				: NSLocalizedString(@"Group Header", @"Report band name; matches the designer's band list.");
		}
		case MADDocumentSectionTypeGroupFooter: {
			NSString *field = [section.inGroup fieldNameNice];
			return field.length > 0
				? [[NSString alloc] initWithFormat:NSLocalizedString(@"Group Footer (%@)", @"Report band name with the grouping field, e.g. Group Footer (Region)."), field]
				: NSLocalizedString(@"Group Footer", @"Report band name; matches the designer's band list.");
		}
		default:
			return [section localizedDisplayName] ?: NSLocalizedString(@"Section", @"Generic report band name.");
	}
}

#pragma mark - Connection & Credentials

- (void)updateDatabaseConnection:(MADDatabaseConnection *)connection
					 credentials:(nullable MADCredential *)credentials
				  saveToKeychain:(BOOL)saveToKeychain {
	if (connection == nil || _headlessDocument == nil) {
		return;
	}
	[_headlessDocument applyDatabaseConnection:connection];
	self.sessionCredentials = credentials;

	if ([connection requiresCredentials] && credentials != nil) {
		NSString *key = connection.connectionString;
		if (saveToKeychain && key.length > 0) {
			if (credentials.username.length > 0 && credentials.password.length > 0) {
				[MADKeyChain saveUsername:credentials.username andPassword:credentials.password forKey:key];
			} else if (credentials.username.length > 0) {
				[MADKeyChain saveUsername:credentials.username forKey:key];
			}
		}
	}
	[self notifyDocumentMutated];
}

- (void)updateDatabaseConnection:(MADDatabaseConnection *)connection
						forQuery:(nullable RptqQuery *)query
					  credentials:(nullable MADCredential *)credentials
					saveToKeychain:(BOOL)saveToKeychain {
	RptqDatabase *rptqDB = [self databaseForQuery:query];
	if (connection == nil || rptqDB == nil) {
		return;
	}

	RptqStoreContext *context = self.managedObjectContext;
	RptqDatabaseCredentals *credRow = rptqDB.ownedByUser;
	if (credRow == nil) {
		credRow = [RptqDatabaseCredentals newDatabaseCredental:context];
		rptqDB.ownedByUser = credRow;
	}
	rptqDB.databaseDriverTypeEnum = connection.databaseType;
	credRow.driverID = [connection.identifier copy];
	credRow.key = [connection.connectionString copy];
	switch (connection.databaseType) {
		case MADDatabaseTypeSqlite3: {
			NSURL *sqliteURL = ((id<MADDatabaseConnectionsPropertiesURL>)connection).databaseUrl;
			credRow.dbname = [sqliteURL.path.lastPathComponent copy];
			credRow.host = [sqliteURL.path copy];
			credRow.server = nil;
			credRow.port = 0;
			break;
		}
		case MADDatabaseTypeMySQL:
		case MADDatabaseTypePostgres:
		case MADDatabaseTypeTDS: {
			MADDatabaseConnection<MADConnectionsPropertiesProtocol> *conn =
				(MADDatabaseConnection<MADConnectionsPropertiesProtocol> *)connection;
			credRow.port = conn.port;
			credRow.host = conn.host.length > 0 ? [conn.host copy] : [conn.server copy];
			credRow.server = [conn.server copy];
			credRow.dbname = [conn.database copy];
			break;
		}
		default:
			break;
	}

	// A source's credential is remembered against its own connection string, so the
	// next source the user is asked for is never offered this source's password.  A
	// non-composed document keeps the document-wide session credential as before.
	NSString *sessionKey = connection.connectionString;
	if (credentials != nil && sessionKey.length > 0) {
		self.sourceSessionCredentials[sessionKey] = credentials;
	}
	RptqQuery *reportRoot = self.rootQuery;
	if (!self.isComposed || query == nil || query == reportRoot) {
		self.sessionCredentials = credentials;
	}
	if ([connection requiresCredentials] && credentials != nil) {
		NSString *key = connection.connectionString;
		if (saveToKeychain && key.length > 0) {
			if (credentials.username.length > 0 && credentials.password.length > 0) {
				[MADKeyChain saveUsername:credentials.username andPassword:credentials.password forKey:key];
			} else if (credentials.username.length > 0) {
				[MADKeyChain saveUsername:credentials.username forKey:key];
			}
		}
	}
	[self notifyDocumentMutated];
}

- (nullable MADCredential *)resolvedCredentialsForDatabaseConnection:(nullable MADDatabaseConnection *)connection {
	return [self resolvedCredentialsForDatabaseConnection:connection
													query:nil
									   allowGlobalSession:YES];
}

- (nullable MADCredential *)resolvedCredentialsForQuery:(nullable RptqQuery *)query {
	if (query == nil) {
		return [self resolvedCredentialsForDatabaseConnection:nil];
	}
	RptqDatabase *database = query.inDatabase;
	MADDatabaseConnection *connection = database.ownedByUser != nil
		? [MADDatabaseConnection newDatabaseConnection:database.ownedByUser documentURL:self.fileURL]
		: nil;
	return [self resolvedCredentialsForDatabaseConnection:connection
													query:query
									   allowGlobalSession:NO];
}

- (nullable MADCredential *)resolvedCredentialsForDatabaseConnection:(nullable MADDatabaseConnection *)connection
																query:(nullable RptqQuery *)query
												   allowGlobalSession:(BOOL)allowGlobalSession {
	MADDatabaseConnection *conn = connection ?: _headlessDocument.database.databaseConnection;
	RptqDatabase *database = query.inDatabase ?: self.rptqDatabase;
	RptqDatabaseCredentals *credRow = database.ownedByUser;

	// A composed leaf resolves only its own session credential; the document-wide one
	// belongs to whichever source the user last configured and must not leak across.
	if (!allowGlobalSession && query != nil) {
		MADCredential *session = [self sourceSessionCredentialForConnection:conn credentialRow:credRow];
		if (session != nil && (session.username.length > 0 || session.password.length > 0)) {
			return session;
		}
	}

	NSString *username = allowGlobalSession ? self.sessionCredentials.username : nil;
	NSString *password = allowGlobalSession ? self.sessionCredentials.password : nil;

	NSMutableArray<NSString *> *candidateKeys = [[NSMutableArray alloc] init];
	NSString *connectionString = conn.connectionString;
	if (connectionString.length > 0) {
		[candidateKeys addObject:connectionString];
	}
	NSString *credentialKey = credRow.key;
	if (credentialKey.length > 0 && ![candidateKeys containsObject:credentialKey]) {
		[candidateKeys addObject:credentialKey];
	}
	NSString *connectionIdentifier = conn.identifier;
	if (connectionIdentifier.length > 0 && ![candidateKeys containsObject:connectionIdentifier]) {
		[candidateKeys addObject:connectionIdentifier];
	}

	for (NSString *key in candidateKeys) {
		if (username.length == 0) {
			NSString *savedUser = [MADKeyChain usernameForKey:key];
			if (savedUser.length > 0) {
				username = savedUser;
			}
		}
		if (password.length == 0) {
			NSString *savedPass = [MADKeyChain passwordForKey:key];
			if (savedPass.length > 0) {
				password = savedPass;
			}
		}
		if (username.length > 0 && password.length > 0) {
			break;
		}
	}

	if (username.length == 0 && password.length == 0) {
		return nil;
	}
	return [[MADCredential alloc] initWithUsername:username ?: @"" andPassword:password ?: @""];
}

- (nullable MADCredential *)sourceSessionCredentialForConnection:(nullable MADDatabaseConnection *)connection
												   credentialRow:(nullable RptqDatabaseCredentals *)credRow {
	NSMutableArray<NSString *> *keys = [NSMutableArray array];
	NSString *connectionString = connection.connectionString;
	if (connectionString.length > 0) [keys addObject:connectionString];
	if (credRow.key.length > 0 && ![keys containsObject:credRow.key]) [keys addObject:credRow.key];
	if (connection.identifier.length > 0 && ![keys containsObject:connection.identifier]) {
		[keys addObject:connection.identifier];
	}
	for (NSString *key in keys) {
		MADCredential *credential = self.sourceSessionCredentials[key];
		if (credential != nil) return credential;
	}
	return nil;
}

#pragma mark - Composition source credentials

- (NSArray<RptqQuery *> *)leafSourceQueries {
	RptqQuery *root = self.rootQuery;
	if (root == nil) return @[];
	NSMutableArray<RptqQuery *> *leaves = [NSMutableArray array];
	NSMutableSet<NSNumber *> *seen = [NSMutableSet set];
	NSMutableArray<RptqQuery *> *stack = [NSMutableArray array];
	for (RptqQueryTable *table in root.hasQueryTables) {
		if (table.upstreamQuery != nil) [stack addObject:table.upstreamQuery];
	}
	while (stack.count > 0) {
		RptqQuery *node = stack.lastObject;
		[stack removeLastObject];
		NSNumber *key = @(node.identifier);
		if ([seen containsObject:key]) continue;
		[seen addObject:key];
		if (node.isComposing) {
			for (RptqQueryTable *table in node.hasQueryTables) {
				if (table.upstreamQuery != nil) [stack addObject:table.upstreamQuery];
			}
		} else {
			[leaves addObject:node];
		}
	}
	return leaves;
}

- (NSArray<RptqQuery *> *)sourceQueriesRequiringCredentials {
	NSMutableArray<RptqQuery *> *sources = [NSMutableArray array];
	for (RptqQuery *leaf in [self leafSourceQueries]) {
		RptqDatabase *database = leaf.inDatabase;
		if (database == nil) continue;
		MADDatabaseConnection *connection = database.ownedByUser != nil
			? [MADDatabaseConnection newDatabaseConnection:database.ownedByUser documentURL:self.fileURL]
			: nil;
		if (connection != nil && [connection requiresCredentials]) {
			[sources addObject:leaf];
		}
	}
	return sources;
}

- (NSArray<RptqQuery *> *)sourceQueriesMissingCredentials {
	NSMutableArray<RptqQuery *> *missing = [NSMutableArray array];
	for (RptqQuery *source in [self sourceQueriesRequiringCredentials]) {
		MADCredential *credential = [self resolvedCredentialsForQuery:source];
		if (credential.username.length == 0 || credential.password.length == 0) {
			[missing addObject:source];
		}
	}
	return missing;
}

- (NSDictionary<NSString *, MADCredential *> *)resolvedCredentialsByConnectionStringForSources {
	NSMutableDictionary<NSString *, MADCredential *> *byKey = [NSMutableDictionary dictionary];
	for (RptqQuery *source in [self sourceQueriesRequiringCredentials]) {
		RptqDatabase *database = source.inDatabase;
		MADDatabaseConnection *connection = database.ownedByUser != nil
			? [MADDatabaseConnection newDatabaseConnection:database.ownedByUser documentURL:self.fileURL]
			: nil;
		NSString *key = connection.connectionString;
		MADCredential *credential = [self resolvedCredentialsForQuery:source];
		if (key.length > 0 && credential != nil) {
			byKey[key] = credential;
		}
	}
	return byKey;
}

- (NSDictionary<NSNumber *, MADCredential *> *)resolvedCredentialsByQueryIdentifierForSources {
	NSMutableDictionary<NSNumber *, MADCredential *> *byIdentifier = [NSMutableDictionary dictionary];
	for (RptqQuery *source in [self sourceQueriesRequiringCredentials]) {
		MADCredential *credential = [self resolvedCredentialsForQuery:source];
		if (credential != nil) {
			byIdentifier[@(source.identifier)] = credential;
		}
	}
	return byIdentifier;
}

#pragma mark - Refresh & Export

- (NSError *)staleRefreshError {
	return [NSError errorWithDomain:MADOperationRefreshErrorDomain
							   code:MADOperationRefreshErrorStale
						   userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"A newer refresh or document change superseded this refresh.", @"Error: a refresh completion arrived after a newer refresh or document change.") }];
}

- (void)postRefreshNotificationForGeneration:(NSUInteger)generation
									   error:(nullable NSError *)error {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[MADMacDocumentRefreshGenerationKey] = @(generation);
	if (error != nil) {
		userInfo[MADMacDocumentRefreshErrorKey] = error;
	}
	[[NSNotificationCenter defaultCenter] postNotificationName:MADMacDocumentDidRefreshNotification
														object:self
													  userInfo:userInfo];
}

- (void)invalidateRefreshForDocumentChange {
	self.refreshGeneration += 1;
	self.activeRefreshGeneration = 0;
	if (self.refreshQueue.operationCount > 0) {
		[self.refreshQueue cancelAllOperations];
	}
}

- (void)cancelRefresh {
	for (NSOperation *operation in self.refreshQueue.operations) {
		[operation cancel];
	}
}

- (BOOL)isRefreshInFlight {
	return self.activeRefreshGeneration != 0 || self.refreshQueue.operationCount > 0 ||
		_headlessDocument.pendingResult != nil;
}

- (void)completeEarlyRefreshFailureForDocument:(MADHeadlessDocument *)document
									 generation:(NSUInteger)generation
								 priorRefreshed:(BOOL)priorRefreshed
								  hadPriorResult:(BOOL)hadPriorResult
										  error:(NSError *)error
									 completion:(void (^)(BOOL success, NSError * _Nullable error))completion {
	__weak typeof(self) weakSelf = self;
	dispatch_async(dispatch_get_main_queue(), ^{
		typeof(self) strongSelf = weakSelf;
		if (strongSelf == nil) return;
		if (strongSelf.headlessDocument != document || strongSelf.refreshGeneration != generation) {
			if (completion) completion(NO, [strongSelf staleRefreshError]);
			return;
		}
		strongSelf.activeRefreshGeneration = 0;
		document.refreshed = hadPriorResult ? priorRefreshed : NO;
		[strongSelf postRefreshNotificationForGeneration:generation error:error];
		if (completion) completion(NO, error);
	});
}


- (void)refreshMADQLDataWithDocument:(MADHeadlessDocument *)doc
						  generation:(NSUInteger)generation
					  priorRefreshed:(BOOL)priorRefreshed
					 hadPriorResult:(BOOL)hadPriorResult
						   completion:(void (^)(BOOL success, NSError * _Nullable error))completion {
	NSError *prepError = nil;
	MADQLDocumentStoredProgram *program = [MADQLDocumentPersistence readProgramFromStore: doc.storeContext.store error: &prepError];
	if (program == nil) {
		[self completeEarlyRefreshFailureForDocument: doc
										  generation: generation
									  priorRefreshed: priorRefreshed
									   hadPriorResult: hadPriorResult
											   error: prepError
										  completion: completion];
		return;
	}
	RptqDocument *model = doc.activeDocumentModel;
	NSDictionary<NSString *, MADQLSourceDescriptor *> *descriptors =
		[MADQLDocumentAuthoring sourceDescriptorsForModel: model
												 sources: program.sources
											 documentURL: self.fileURL
												   error: &prepError];
	if (descriptors == nil) {
		[self completeEarlyRefreshFailureForDocument: doc
										  generation: generation
									  priorRefreshed: priorRefreshed
									   hadPriorResult: hadPriorResult
											   error: prepError
										  completion: completion];
		return;
	}
	NSMutableDictionary<NSString *, MADCredential *> *credentials = [NSMutableDictionary dictionary];
	for (MADQLDocumentSource *source in program.sources) {
		RptqQuery *representative = nil;
		for (NSString *nodeID in program.queryIDByNodeID) {
			NSNumber *queryID = program.queryIDByNodeID[nodeID];
			RptqQuery *query = (RptqQuery *)[doc.storeContext objectForEntity: @"RptqQuery"
																	identifier: queryID.longLongValue];
			if (query != nil && query.inDatabase != nil &&
				query.inDatabase.identifier == source.databaseIdentifier) {
				representative = query;
				break;
			}
		}
		MADQLSourceDescriptor *descriptor = descriptors[source.logicalName];
		if (descriptor.requiresCredentials) {
			MADCredential *credential = representative != nil ? [self resolvedCredentialsForQuery: representative] : nil;
			if (credential == nil || credential.username.length == 0 || credential.password.length == 0) {
				NSString *connectionString = representative.inDatabase.ownedByUser != nil
					? [MADDatabaseConnection newDatabaseConnection: representative.inDatabase.ownedByUser
													  documentURL: self.fileURL].connectionString : nil;
				NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
				userInfo[NSLocalizedDescriptionKey] = NSLocalizedString(@"Credentials required", @"Credentials required");
				userInfo[NSLocalizedFailureReasonErrorKey] = [[NSString alloc] initWithFormat:
					NSLocalizedString(@"Enter the password for the '%@' source.", @"Composition prompt reason naming the source that needs a password."), source.logicalName];
				userInfo[MADOperationRefreshSourceNameKey] = source.logicalName ?: @"";
				if (connectionString.length > 0) {
					userInfo[MADOperationRefreshSourceConnectionStringKey] = connectionString;
				}
				NSError *error = [NSError errorWithDomain: @"com.everydayapps.operation.refresh"
													 code: 3 userInfo: userInfo];
				[self completeEarlyRefreshFailureForDocument: doc
												  generation: generation
											  priorRefreshed: priorRefreshed
											   hadPriorResult: hadPriorResult
													   error: error
												  completion: completion];
				return;
			}
			credentials[source.logicalName] = credential;
		}
	}
	NSUInteger refreshQueryRevision = doc.storeContext != nil ? doc.storeContext.queryChangeRevision : 0;
	NSUInteger refreshDefinitionRevision = doc.storeContext != nil ? doc.storeContext.changeRevision : 0;
	BOOL refreshSessionOnly = [self isUsingOwnedSessionCacheForDocument:doc];
	NSDictionary<NSString *, id> *parameterValues = self.parameterValues;
	if (parameterValues == nil &&
		[doc conformsToProtocol: @protocol(MADDocumentPublicationParameterConfiguration)]) {
		parameterValues = ((id <MADDocumentPublicationParameterConfiguration>)doc).publicationParameterValues;
	}
	__weak typeof(self) weakSelf = self;
	NSBlockOperation *operation = [NSBlockOperation blockOperationWithBlock:^{
		MADQLDocumentProvider *provider = [[MADQLDocumentProvider alloc] initWithSources: descriptors
																			   credentials: credentials];
		NSError *refreshError = nil;
		BOOL ok = [MADQLDocumentRefresh refreshDocument: doc
										  documentURL: weakSelf.fileURL
										  descriptors: descriptors
											 provider: provider
									  parameterValues: parameterValues
									   executionOptions: nil
											 traceOut: NULL
												error: &refreshError];
		[provider closeAll];
		dispatch_async(dispatch_get_main_queue(), ^{
			typeof(self) strongSelf = weakSelf;
			if (strongSelf == nil) return;
			if (strongSelf.headlessDocument != doc || strongSelf.refreshGeneration != generation) {
				if (strongSelf.headlessDocument == doc && strongSelf.activeRefreshGeneration != 0) {
					doc.refreshed = NO;
				}
				if (completion) completion(NO, [strongSelf staleRefreshError]);
				return;
			}
			strongSelf.activeRefreshGeneration = 0;
			NSError *finalError = ok ? nil : refreshError ?: [NSError errorWithDomain: @"MADMacDocument" code: 3 userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"Could not refresh report data. Check the query and database connection settings.", @"Error: the report refresh failed with no more specific reason.") }];
			if (ok) {
				doc.refreshed = YES;
				[strongSelf captureSuccessfulRefreshSnapshotForDocument:doc
													 definitionRevision:refreshDefinitionRevision
														queryRevision:refreshQueryRevision
														   parameters:parameterValues
														  sessionOnly:refreshSessionOnly];
				MADLogInfo("refresh succeeded durable=%d", !refreshSessionOnly);
			} else {
				doc.refreshed = hadPriorResult ? priorRefreshed : NO;
				MADLogError("refresh failed code=%ld", (long)finalError.code);
			}
			[strongSelf postRefreshNotificationForGeneration: generation error: finalError];
			if (completion) completion(ok, finalError);
			[strongSelf scheduleAutomaticSaveReconsideration];
		});
	}];
	[self.refreshQueue addOperation: operation];
}

- (void)refreshDataWithPassword:(nullable NSString *)passwordOverride
					 completion:(void (^)(BOOL success, NSError * _Nullable error))completion {
	MADHeadlessDocument *doc = _headlessDocument;
	if (doc == nil) {
		if (completion) {
			NSError *err = [NSError errorWithDomain:@"MADMacDocument"
											   code:2
										   userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"No document is open.", @"Error: an action needs an open report.") }];
			completion(NO, err);
		}
		return;
	}

	if (self.refreshQueue.operationCount > 0) {
		[self.refreshQueue cancelAllOperations];
	}
	self.refreshGeneration += 1;
	NSUInteger generation = self.refreshGeneration;
	self.activeRefreshGeneration = generation;
	BOOL priorRefreshed = doc.refreshed;
	BOOL hadPriorResult = (doc.currentResult != nil || doc.nodeResults.count > 0);
	BOOL cleanSaved = (self.fileURL != nil && !self.isDocumentEdited && !self.recoveredWorkingCopy);
	if (cleanSaved && self.sourceDigestAtOpen.length > 0) {
		NSString *current = MADMacDocumentDigest(self.fileURL);
		if (current == nil || ![current isEqualToString:self.sourceDigestAtOpen]) {
			NSError *changedError = [NSError errorWithDomain:@"MADMacDocument" code:30 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The report changed on disk since it was opened. Reopen it before refreshing.",
					@"Refresh refusal when the saved report was replaced externally before the in-memory definition could be refreshed.") }];
			self.activeRefreshGeneration = 0;
			self.activePublicationExpectation = nil;
			[self postRefreshNotificationForGeneration:generation error:changedError];
			if (completion) completion(NO, changedError);
			[self scheduleAutomaticSaveReconsideration];
			return;
		}
	}

	NSError *isolationError = nil;
	if (![self prepareCacheForRefreshForDocument:doc error:&isolationError]) {
		self.activeRefreshGeneration = 0;
		[self postRefreshNotificationForGeneration:generation error:isolationError];
		if (completion) completion(NO, isolationError);
		[self scheduleAutomaticSaveReconsideration];
		return;
	}
	[doc invalidateQueryAndModelCaches];
	doc.refreshed = NO;
	NSUInteger refreshQueryRevision = doc.storeContext != nil ? doc.storeContext.queryChangeRevision : 0;
	NSUInteger refreshDefinitionRevision = doc.storeContext != nil ? doc.storeContext.changeRevision : 0;
	BOOL refreshSessionOnly = self.ownedSessionCacheDirectory != nil && doc.sessionCacheDirectory != nil &&
		[doc.sessionCacheDirectory.path isEqualToString:self.ownedSessionCacheDirectory.path];
	NSString *expectedDigest = (!refreshSessionOnly && cleanSaved)
		? (self.sourceDigestAtOpen ?: MADMacDocumentDigest(self.fileURL)) : nil;
	MADMacPublicationCommitExpectation *expectation =
		[[MADMacPublicationCommitExpectation alloc] initWithSourceURL:self.fileURL
													   expectedDigest:expectedDigest
												 requiresSourceDigest:(expectedDigest.length > 0)
												   definitionRevision:refreshDefinitionRevision];
	self.activePublicationExpectation = expectation;
	[self installPublicationCommitValidatorForDocument:doc expectation:expectation];
	NSDictionary<NSString *, id> *refreshParameters = [self currentEffectiveParameterValues];

	if (doc.storeContext != nil && doc.storeContext.store.isMADQLStore) {
		[self refreshMADQLDataWithDocument: doc
								generation: generation
							priorRefreshed: priorRefreshed
						   hadPriorResult: hadPriorResult
							  completion: completion];
		return;
	}

	// A composed document (one with an explicit root) refreshes through the engine's
	// multi-source coordinator, and only after every credential-taking source has a
	// credential of its own.  Refusing here (rather than refreshing and failing on the
	// first source that lacks one) lets the caller prompt for each source in turn.
	if ([MADOperationRefresh documentUsesComposedRefresh: doc]) {
		NSArray<RptqQuery *> *missing = [self sourceQueriesMissingCredentials];
		if (missing.count > 0) {
			RptqQuery *source = missing.firstObject;
			RptqDatabase *database = source.inDatabase;
			NSString *connectionString = database.ownedByUser != nil
				? [MADDatabaseConnection newDatabaseConnection:database.ownedByUser documentURL:self.fileURL].connectionString
				: nil;
			NSString *name = source.name.length > 0 ? source.name : NSLocalizedString(@"source", @"Fallback name for a composition source.");
			NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
			userInfo[NSLocalizedDescriptionKey] = NSLocalizedString(@"Credentials required", @"Credentials required");
			userInfo[NSLocalizedFailureReasonErrorKey] = [[NSString alloc] initWithFormat:
				NSLocalizedString(@"Enter the password for the '%@' source.", @"Composition prompt reason naming the source that needs a password."), name];
			userInfo[MADOperationRefreshSourceNameKey] = source.name ?: @"";
			if (connectionString.length > 0) {
				userInfo[MADOperationRefreshSourceConnectionStringKey] = connectionString;
			}
			NSError *error = [NSError errorWithDomain:@"com.everydayapps.operation.refresh"
												 code:3
											 userInfo:userInfo];
			[self completeEarlyRefreshFailureForDocument:doc
											  generation:generation
										  priorRefreshed:priorRefreshed
										   hadPriorResult:hadPriorResult
												   error:error
											  completion:completion];
			return;
		}
		[self refreshComposedDataWithDocument:doc
								   generation:generation
							   priorRefreshed:priorRefreshed
								hadPriorResult:hadPriorResult
								   completion:completion];
		return;
	}

	// Ensure doc.database is initialized before checking requiresCredentials.
	MADDatabase *db = doc.database;
	MADDatabaseConnection *conn = db.databaseConnection;
	RptqQuery *query = self.rptqQuery;
	RptqDatabaseCredentals *credRow = query.inDatabase.ownedByUser ?: self.rptqDatabase.ownedByUser;

	MADCredential *resolvedCred = nil;
	if ([conn requiresCredentials]) {
		resolvedCred = [self resolvedCredentialsForDatabaseConnection:conn];
		if (passwordOverride.length > 0) {
			NSString *user = resolvedCred.username ?: @"";
			resolvedCred = [[MADCredential alloc] initWithUsername:user andPassword:passwordOverride];
			self.sessionCredentials = resolvedCred;
			NSString *key = conn.connectionString.length > 0 ? conn.connectionString : credRow.key;
			if (key.length > 0) {
				if (user.length > 0) {
					[MADKeyChain saveUsername:user andPassword:passwordOverride forKey:key];
				} else {
					[MADKeyChain savePassword:passwordOverride forKey:key];
				}
			}
		}
	}

	MADOperationRefreshInitializeMainDataTable *initTable =
		[[MADOperationRefreshInitializeMainDataTable alloc] initWithDocument:doc];
	MADOperationRefreshInitialize *initOp =
		[[MADOperationRefreshInitialize alloc] initWithDocument:doc];
	[initOp addDependency:initTable];

	MADOperationRefresh *refreshOp =
		[[MADOperationRefresh alloc] initWithDocument:doc];
	[refreshOp addDependency:initTable];
	[refreshOp addDependency:initOp];

	MADMacCredentialsOperation *credOp = nil;
	if ([conn requiresCredentials] && resolvedCred != nil &&
		(resolvedCred.username.length > 0 || resolvedCred.password.length > 0)) {
		credOp = [[MADMacCredentialsOperation alloc] initWithCredentials:resolvedCred];
		[refreshOp addDependency:credOp];
	}

	__weak typeof(self) weakSelf = self;
	__weak MADOperationRefresh *weakRefreshOp = refreshOp;
	__weak MADOperationRefreshInitialize *weakInitOp = initOp;
	__weak MADOperationRefreshInitializeMainDataTable *weakInitTable = initTable;
	refreshOp.completionBlock = ^{
		MADOperationRefresh *strongRefreshOp = weakRefreshOp;
		MADOperationRefreshInitialize *strongInitOp = weakInitOp;
		MADOperationRefreshInitializeMainDataTable *strongInitTable = weakInitTable;
		NSArray<NSError *> *refreshErrors = [strongRefreshOp.errors copy];
		NSError *firstErr = refreshErrors.firstObject
			?: strongInitOp.errors.firstObject
			?: strongInitTable.errors.firstObject;
		dispatch_async(dispatch_get_main_queue(), ^{
			typeof(self) strongSelf = weakSelf;
			if (strongSelf == nil) return;
			if (strongSelf.headlessDocument != doc || strongSelf.refreshGeneration != generation) {
				if (strongSelf.headlessDocument == doc && strongSelf.activeRefreshGeneration != 0) {
					doc.refreshed = NO;
				}
				if (completion) completion(NO, [strongSelf staleRefreshError]);
				return;
			}
			strongSelf.activeRefreshGeneration = 0;
			BOOL ok = refreshErrors.count == 0 && firstErr == nil &&
				strongRefreshOp != nil && strongRefreshOp.publishedTelemetry != nil;
			NSError *err = firstErr;
			if (!ok && err == nil) {
				err = [NSError errorWithDomain:@"MADMacDocument"
										  code:3
									  userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"Could not refresh report data. Check the query and database connection settings.", @"Error: the report refresh failed with no more specific reason.") }];
			}
			if (ok) {
				doc.refreshed = YES;
				[strongSelf captureSuccessfulRefreshSnapshotForDocument:doc
													 definitionRevision:refreshDefinitionRevision
														queryRevision:refreshQueryRevision
														   parameters:refreshParameters
														  sessionOnly:refreshSessionOnly];
				MADLogInfo("refresh succeeded durable=%d", !refreshSessionOnly);
			} else {
				doc.refreshed = hadPriorResult ? priorRefreshed : NO;
				MADLogError("refresh failed code=%ld", (long)err.code);
			}
			[strongSelf postRefreshNotificationForGeneration:generation error:(ok ? nil : err)];
			if (completion) {
				completion(ok, ok ? nil : err);
			}
			[strongSelf scheduleAutomaticSaveReconsideration];
		});
	};

	[_refreshQueue addOperation:initTable];
	[_refreshQueue addOperation:initOp];
	if (credOp != nil) {
		[_refreshQueue addOperation:credOp];
	}
	[_refreshQueue addOperation:refreshOp];
}

- (void)refreshComposedDataWithDocument:(MADHeadlessDocument *)doc
							 generation:(NSUInteger)generation
						 priorRefreshed:(BOOL)priorRefreshed
						  hadPriorResult:(BOOL)hadPriorResult
							 completion:(void (^)(BOOL success, NSError * _Nullable error))completion {
	NSError *isolationError = nil;
	if (![self prepareCacheForRefreshForDocument:doc error:&isolationError]) {
		[self completeEarlyRefreshFailureForDocument:doc
										  generation:generation
									  priorRefreshed:priorRefreshed
									   hadPriorResult:hadPriorResult
											   error:isolationError
										  completion:completion];
		return;
	}
	MADOperationRefreshComposed *refreshOp =
		[[MADOperationRefreshComposed alloc] initWithDocument:doc];
	// Each source carries its own credential; no single credential is handed to every
	// source, so two sources on different servers (or different logins) both connect.
	// The query-id map is preferred, so even two sources on one connection string can
	// carry different credentials; the connection-string map stays for older callers.
	refreshOp.credentialsByQueryIdentifier = [self resolvedCredentialsByQueryIdentifierForSources];
	refreshOp.credentialsByConnectionString = [self resolvedCredentialsByConnectionStringForSources];
	NSUInteger refreshQueryRevision = doc.storeContext != nil ? doc.storeContext.queryChangeRevision : 0;
	NSUInteger refreshDefinitionRevision = doc.storeContext != nil ? doc.storeContext.changeRevision : 0;
	BOOL refreshSessionOnly = [self isUsingOwnedSessionCacheForDocument:doc];
	NSDictionary<NSString *, id> *refreshParameters = [self currentEffectiveParameterValues];

	__weak typeof(self) weakSelf = self;
	__weak MADOperationRefreshComposed *weakRefreshOp = refreshOp;
	refreshOp.completionBlock = ^{
		MADOperationRefreshComposed *strongRefreshOp = weakRefreshOp;
		NSArray<NSError *> *refreshErrors = [strongRefreshOp.errors copy];
		NSError *firstErr = refreshErrors.firstObject;
		dispatch_async(dispatch_get_main_queue(), ^{
			typeof(self) strongSelf = weakSelf;
			if (strongSelf == nil) return;
			if (strongSelf.headlessDocument != doc || strongSelf.refreshGeneration != generation) {
				if (strongSelf.headlessDocument == doc && strongSelf.activeRefreshGeneration != 0) {
					doc.refreshed = NO;
				}
				if (completion) completion(NO, [strongSelf staleRefreshError]);
				return;
			}
			strongSelf.activeRefreshGeneration = 0;
			BOOL ok = refreshErrors.count == 0 && firstErr == nil &&
				strongRefreshOp != nil && strongRefreshOp.publishedTelemetry != nil;
			NSError *err = firstErr;
			if (!ok && err == nil) {
				err = [NSError errorWithDomain:@"MADMacDocument"
										  code:3
									  userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"Could not refresh report data. Check the query and database connection settings.", @"Error: the report refresh failed with no more specific reason.") }];
			}
			if (ok) {
				doc.refreshed = YES;
				[strongSelf captureSuccessfulRefreshSnapshotForDocument:doc
													 definitionRevision:refreshDefinitionRevision
														queryRevision:refreshQueryRevision
														   parameters:refreshParameters
														  sessionOnly:refreshSessionOnly];
				MADLogInfo("refresh succeeded durable=%d", !refreshSessionOnly);
			} else {
				doc.refreshed = hadPriorResult ? priorRefreshed : NO;
				MADLogError("refresh failed code=%ld", (long)err.code);
			}
			[strongSelf postRefreshNotificationForGeneration:generation error:(ok ? nil : err)];
			if (completion) {
				completion(ok, ok ? nil : err);
			}
			[strongSelf scheduleAutomaticSaveReconsideration];
		});
	};

	[_refreshQueue addOperation:refreshOp];
}

- (void)captureRefreshSnapshotForDocument:(MADHeadlessDocument *)document {
	if (document == nil || document.storeContext == nil) {
		[self clearReviewedSnapshot];
		return;
	}
	BOOL durable = NO;
	NSString *digest = nil;
	if (self.fileURL != nil) {
		NSError *verifyError = nil;
		if ([self verifyLoadedResultForDocument:document error:&verifyError]) {
			durable = YES;
			digest = MADMacDocumentDigest(self.fileURL);
		}
	}
	[self captureReviewedSnapshotForDocument:document
									revision:document.storeContext.changeRevision
							   queryRevision:document.storeContext.queryChangeRevision
									 durable:durable
								  diskDigest:digest
								  parameters:[self currentEffectiveParameterValues]];
}

- (BOOL)isResultCurrentForQuery:(nullable RptqQuery *)query
							  error:(NSError * _Nullable __autoreleasing *)error {
	MADMacVerifiedReviewSelection *selection = nil;
	MADDataResult *ordinaryResult = nil;
	if (![self readReviewedSelectionForQuery:query
									   owner:nil
						   verifiedSelection:&selection
							  ordinaryResult:&ordinaryResult
									   error:error]) {
		return NO;
	}
	if (selection != nil) {
		return [self isVerifiedSelectionCurrentForQuery:query error:error];
	}
	return [self isOrdinaryResultCurrentForQuery:query error:error];
}

- (BOOL)isOrdinaryResultCurrentForQuery:(nullable RptqQuery *)query
								  error:(NSError * _Nullable __autoreleasing *)error {
	MADHeadlessDocument *doc = self.headlessDocument;
	RptqQuery *node = query ?: self.selectedQuery;
	if (doc == nil || node == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"There is no report result to export.", @"Export refusal when no document or query is selected."),
				MADMacReviewedExportReasonErrorKey: @"no_result" }];
		}
		return NO;
	}
	if (!self.hasRefreshSnapshot) {
		if (error != NULL) {
			*error = self.priorResultVerificationError ?:
				[NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
					NSLocalizedDescriptionKey: NSLocalizedString(@"This result has no reviewed refresh identity; refresh it before exporting.", @"Export refusal when the result's definition identity is unknown."),
						MADMacReviewedExportReasonErrorKey: @"no_refresh_identity" }];
		}
		return NO;
	}
	RptqStoreContext *context = doc.storeContext;
	if (context == nil || context.queryChangeRevision != self.refreshQueryChangeRevision) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The query definition changed after this result was refreshed; refresh it before exporting.", @"Export refusal after a query edit made the result stale."),
					MADMacReviewedExportReasonErrorKey: @"query_changed" }];
		}
		return NO;
	}
	if (context.changeRevision != self.refreshDefinitionRevision) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The report layout or paper size changed after this result was refreshed; refresh it before exporting.", @"Export refusal after a layout or paper edit made the result stale."),
					MADMacReviewedExportReasonErrorKey: @"definition_changed" }];
		}
		return NO;
	}
	NSDictionary<NSString *, id> *currentParameters = [self currentEffectiveParameterValues];
	NSDictionary<NSString *, id> *snapshotParameters = self.refreshParameterValues ?: @{};
	NSDictionary<NSString *, id> *effectiveParameters = currentParameters ?: @{};
	if (![snapshotParameters isEqualToDictionary: effectiveParameters]) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The report parameters changed after this result was refreshed; refresh it before exporting.", @"Export refusal when runtime parameter bindings differ from the reviewed result."),
				MADMacReviewedExportReasonErrorKey: @"parameters_changed" }];
		}
		return NO;
	}
	if (self.refreshSourceDigest.length > 0 && self.fileURL != nil) {
		NSString *current = MADMacDocumentDigest(self.fileURL);
		if (current == nil || ![current isEqualToString: self.refreshSourceDigest]) {
			if (error != NULL) {
				*error = [NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The document on disk changed after this result was refreshed; refresh it before exporting.", @"Export refusal after the saved document changed."),
					MADMacReviewedExportReasonErrorKey: @"document_bytes_changed" }];
			}
			return NO;
		}
	}
	MADDataResult *result = [self resultForQuery: node];
	if (result == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The selected query has no refreshed result to export.", @"Export refusal when the selected node has no materialized result."),
				MADMacReviewedExportReasonErrorKey: @"no_result" }];
		}
		return NO;
	}
	NSNumber *generationKey = [self queryIsReportRoot:node] ? @0 : @(node.identifier);
	NSString *expectedGeneration = self.refreshGenerationIdentifiersByQuery[generationKey];
	if (expectedGeneration.length > 0 && ![expectedGeneration isEqualToString: result.identifier]) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The result changed after it was refreshed; review the current result before exporting.", @"Export refusal when the installed result is not the reviewed generation."),
				MADMacReviewedExportReasonErrorKey: @"result_changed" }];
		}
		return NO;
	}
	return YES;
}

- (BOOL)isReviewedResult:(nullable MADDataResult *)reviewedResult
		  currentForQuery:(nullable RptqQuery *)query
					error:(NSError * _Nullable __autoreleasing *)error {
	if (![self isResultCurrentForQuery: query error: error]) return NO;
	MADHeadlessDocument *doc = self.headlessDocument;
	RptqQuery *node = query ?: self.selectedQuery;
	if (doc == nil || node == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"There is no report result to export.", @"Export refusal when no document or query is selected."),
				MADMacReviewedExportReasonErrorKey: @"no_result" }];
		}
		return NO;
	}
	if (doc.pendingResult != nil || self.refreshQueue.operationCount > 0) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"A refresh is in progress; wait for it to finish and review the new result before exporting.", @"Export refusal when a refresh is still running while the save panel is open.") }];
		}
		return NO;
	}
	MADDataResult *current = [self resultForQuery: node];
	if (self.verifiedDelivery != nil) {
		if (reviewedResult == nil) {
			if (current != nil) {
				if (error != NULL) {
					*error = [NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
						NSLocalizedDescriptionKey: NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.", @"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") }];
				}
				return NO;
			}
			return YES;
		}
		if (current == nil || current != reviewedResult ||
			![current.identifier isEqualToString: reviewedResult.identifier]) {
			if (error != NULL) {
				*error = [NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.", @"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") }];
			}
			return NO;
		}
		return YES;
	}
	if (current == nil || reviewedResult == nil || current != reviewedResult ||
		![current.identifier isEqualToString: reviewedResult.identifier]) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.", @"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") }];
		}
		return NO;
	}
	if (self.refreshResultDurable) {
		NSError *verifyError = nil;
		if (![self verifyGenerationForResult:current query:node error:&verifyError]) {
			if (error != NULL) *error = verifyError;
			return NO;
		}
	} else {
		NSFileManager *fileManager = [NSFileManager defaultManager];
		if ((current.rowDatabaseURL != nil && ![fileManager fileExistsAtPath:current.rowDatabaseURL.path]) ||
			(current.columnMapURL != nil && ![fileManager fileExistsAtPath:current.columnMapURL.path])) {
			if (error != NULL) {
				*error = [NSError errorWithDomain: @"MADMacDocument" code: 24 userInfo: @{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The result data is no longer available; refresh the report before exporting.",
						@"Export refusal when a session result's materialized files are missing.") }];
			}
			return NO;
		}
	}
	return YES;
}

- (BOOL)exportToURL:(NSURL *)url
			 format:(NSString *)format
			  error:(NSError * _Nullable __autoreleasing *)error {
	NSError *verifiedResolveError = nil;
	if (![self resolveVerifiedDeliveryIfProvisionedWithError:&verifiedResolveError]) {
		if (error != NULL) *error = verifiedResolveError;
		return NO;
	}
	NSError *freshnessError = nil;
	MADDataResult *selectedResult = [self resultForQuery: self.selectedQuery];
	if (![self isReviewedResult:selectedResult currentForQuery:self.selectedQuery error:&freshnessError]) {
		if (error != NULL) *error = freshnessError;
		return NO;
	}
	if (_headlessDocument == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:@"MADMacDocument"
										 code:4
									 userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"No active document to export.", @"Error: an export was requested with no open report.") }];
		}
		return NO;
	}
	if (self.verifiedDelivery != nil) {
		return [self exportVerifiedQuery:self.selectedQuery
								  format:format
								   toURL:url
								 options:MADReportExportOptionsNone
							cancellation:nil
								   error:error];
	}
	Class<MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat:format];
	if (exporterClass == Nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:@"MADMacDocument"
										 code:5
									 userInfo:@{ NSLocalizedDescriptionKey: [[NSString alloc] initWithFormat:NSLocalizedString(@"Unknown export format '%@'.", @"Error: the export format identifier is not registered. %@ is the identifier."), format] }];
		}
		return NO;
	}
	if (![exporterClass isAvailable]) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:@"MADMacDocument"
										 code:6
									 userInfo:@{ NSLocalizedDescriptionKey: [exporterClass unavailableReason] ?: NSLocalizedString(@"Exporter unavailable.", @"Error: the chosen export format is not available on this system.") }];
		}
		return NO;
	}
	id<MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
	RptqQuery *node = self.selectedQuery;
	BOOL isReportRoot = [self queryIsReportRoot:node];
	// A selected non-root node is exported as that node; an exporter that only
	// reads the report root refuses instead of silently writing the root's rows.
	if ([exporter respondsToSelector:@selector(exportDocument:query:toURL:options:error:)]) {
		return [exporter exportDocument:_headlessDocument
								  query:node
								  toURL:url
								options:MADReportExportOptionsNone
								  error:error];
	}
	if (isReportRoot) {
		return [exporter exportDocument:_headlessDocument
								  toURL:url
								options:MADReportExportOptionsNone
								  error:error];
	}
	if (error != NULL) {
		*error = [NSError errorWithDomain:@"MADMacDocument"
									 code:33
								 userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"This format cannot export a specific node.", @"Error when a node-scoped export format does not support selecting the node.") }];
	}
	return NO;
}

#pragma mark - Reviewed Export Identity (R1.0D3D correction)

- (NSError *)reviewedExportRefusalWithCode:(NSInteger)code reason:(NSString *)reason message:(NSString *)message underlying:(nullable NSError *)underlying {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = message ?: NSLocalizedString(@"The report could not be exported.", @"Fallback error when an exporter reports failure without an error object.");
	if (reason.length > 0) info[MADMacReviewedExportReasonErrorKey] = reason;
	if (underlying != nil) info[NSUnderlyingErrorKey] = underlying;
	return [NSError errorWithDomain:@"MADMacDocument" code:code userInfo:info];
}

- (nullable NSError *)verifiedSourceContextRefusalForCapturedSnapshot:(nullable MADExecutionSourceContextSnapshot *)capturedSnapshot {
	MADHeadlessDocument *doc = _headlessDocument;
	if (doc == nil) {
		return [self reviewedExportRefusalWithCode:24 reason:@"source_context_evidence_unavailable"
										   message:NSLocalizedString(@"The saved result could not be verified for this report. Refresh the report before exporting.",
											  @"Export refusal when a cached or prior result fails publication verification. Refreshing is the recovery action.")
										underlying:nil];
	}
	NSURL *url = self.fileURL ?: doc.fileURL;
	NSError *captureError = nil;
	MADExecutionSourceContextSnapshot *current = [MADExecutionSourceContextSnapshot snapshotForDocument:doc
																							 documentURL:url
																								   error:&captureError];
	if (current == nil) {
		NSString *token = @"source_context_evidence_unavailable";
		NSError *detail = captureError ?: [NSError errorWithDomain:MADExecutionDefinitionErrorDomain
															  code:MADExecutionDefinitionErrorSourceContextIncompatible
														  userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"The current effective sources could not be captured.", @"Export refusal when the current effective source context snapshot cannot be captured."),
																	  MADReceiptV3ReasonErrorKey: token }];
		NSError *wrapped = [self verifiedExportErrorWithCode:24 underlying:detail];
		return MADMacReviewedErrorAddingReason(wrapped, token);
	}
	MADExecutionSourceContextSnapshot *baseline = capturedSnapshot ?: self.verifiedSourceContextSnapshot ?: current;
	MADExecutionCompatibilityResult *compat = [MADExecutionCompatibility evaluateCapturedSourceContext:baseline
																					currentSourceContext:current];
	if (compat.compatible) return nil;
	NSString *token = compat.reasonToken.length > 0 ? compat.reasonToken
		: (compat.categoryToken.length > 0 ? compat.categoryToken : @"source_context_mismatch");
	NSMutableDictionary *detailInfo = [NSMutableDictionary dictionary];
	detailInfo[NSLocalizedDescriptionKey] = NSLocalizedString(@"The current effective sources no longer match the reviewed result.",
		@"Export refusal when the effective source context no longer matches the reviewed verified result.");
	if (compat.categoryToken.length > 0) detailInfo[MADReceiptV3FailureCategoryErrorKey] = compat.categoryToken;
	detailInfo[MADReceiptV3ReasonErrorKey] = token;
	detailInfo[MADExecutionDefinitionReasonErrorKey] = token;
	NSError *detail = [NSError errorWithDomain:MADExecutionDefinitionErrorDomain
										  code:MADExecutionDefinitionErrorSourceContextIncompatible
									  userInfo:detailInfo];
	NSError *wrapped = [self verifiedExportErrorWithCode:24 underlying:detail];
	return MADMacReviewedErrorAddingReason(wrapped, token);
}

- (nullable MADMacVerifiedReviewSelection *)reviewedVerifiedSelectionSnapshot {
	@synchronized (self) {
		return self.reviewedVerifiedSelection;
	}
}

- (NSError *)reviewedSelectionMissingRefusal {
	return [self reviewedExportRefusalWithCode:24 reason:@"reviewed_selection_missing"
		message:NSLocalizedString(@"A verified result is available for this report, but no verified result has been selected for review. Review and select the verified result before exporting.",
			@"Export refusal when a verified result is provisioned but no verified result has been selected for review.") underlying:nil];
}

- (nullable NSError *)selectionIdentityRefusalForQuery:(nullable RptqQuery *)query
                                                  owner:(nullable id)owner
                                              selection:(nullable MADMacVerifiedReviewSelection *)selection
                                          requireOwner:(BOOL)requireOwner {
	if (selection == nil) return [self reviewedSelectionMissingRefusal];
	if (selection.owner == nil || (requireOwner && selection.owner != owner)) {
		return [self reviewedExportRefusalWithCode:22 reason:@"owner_changed"
			message:NSLocalizedString(@"The document changed while the export panel was open; reopen it and review the result before exporting.",
				@"Export refusal after the open document changed while the save panel was open.") underlying:nil];
	}
	if ([selection.owner respondsToSelector:NSSelectorFromString(@"document")]) {
		id ownerDocument = nil;
		@try {
			ownerDocument = [selection.owner valueForKey:@"document"];
		} @catch (NSException * __unused exception) {
			ownerDocument = nil;
		}
		if (ownerDocument != self) {
			return [self reviewedExportRefusalWithCode:22 reason:@"document_changed"
				message:NSLocalizedString(@"The document changed while the export panel was open; reopen it and review the result before exporting.",
					@"Export refusal after the open document changed while the save panel was open.") underlying:nil];
		}
	}
	MADHeadlessDocument *doc = _headlessDocument;
	RptqQuery *node = query ?: self.selectedQuery;
	if (doc == nil || node == nil || selection.query == nil || selection.query != node) {
		return [self reviewedSelectionMissingRefusal];
	}
	NSString *queryIdentifierNow = [MADVerifiedResultDelivery queryIdentifierForQuery:node document:doc];
	if (queryIdentifierNow.length == 0 || ![queryIdentifierNow isEqualToString:(selection.queryIdentifier ?: @"")]) {
		return [self reviewedExportRefusalWithCode:22 reason:@"query_changed"
			message:NSLocalizedString(@"The query definition changed after this result was refreshed; refresh it before exporting.",
				@"Export refusal after a query edit made the result stale.") underlying:nil];
	}
	if (selection.provider == nil || selection.provider != self.verifiedDeliveryProvider) {
		return [self reviewedExportRefusalWithCode:24 reason:@"provider_changed"
			message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
				@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil];
	}
	MADVerifiedResultDelivery *delivery = self.verifiedDelivery;
	if (delivery == nil || delivery.isClosed || delivery.handle.isClosed || delivery.handle.isInvalidated) {
		return [self reviewedExportRefusalWithCode:24 reason:@"verified_delivery_closed"
			message:NSLocalizedString(@"The verified result is no longer available. Reopen the report before exporting.",
				@"Export refusal when a provisioned verified result was retired by refresh, save, edit or close.") underlying:nil];
	}
	if (selection.delivery == nil || selection.delivery != delivery) {
		return [self reviewedExportRefusalWithCode:24 reason:@"verified_delivery_changed"
			message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
				@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil];
	}
	if (selection.handle == nil || selection.handle != delivery.handle) {
		return [self reviewedExportRefusalWithCode:24 reason:@"verified_handle_changed"
			message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
				@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil];
	}
	if (![delivery.publicationId isEqualToString:(selection.publicationId ?: @"")]) {
		return [self reviewedExportRefusalWithCode:24 reason:@"publication_changed"
			message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
				@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil];
	}
	NSString *generationNow = [delivery generationForQueryIdentifier:queryIdentifierNow];
	if (generationNow.length == 0) {
		return [self reviewedExportRefusalWithCode:24 reason:@"query_not_in_publication"
			message:NSLocalizedString(@"The selected query is not part of the verified result.", @"Export refusal when the selected query has no entry in the verified publication.") underlying:nil];
	}
	if (![generationNow isEqualToString:(selection.generation ?: @"")]) {
		return [self reviewedExportRefusalWithCode:24 reason:@"generation_changed"
			message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
				@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil];
	}
	return nil;
}

- (BOOL)readReviewedSelectionForQuery:(nullable RptqQuery *)query
                                owner:(nullable id)owner
                    verifiedSelection:(MADMacVerifiedReviewSelection * _Nullable * _Nullable)outSelection
                       ordinaryResult:(MADDataResult * _Nullable * _Nullable)outOrdinaryResult
                                error:(NSError * _Nullable __autoreleasing *)error {
	if (outSelection != NULL) *outSelection = nil;
	if (outOrdinaryResult != NULL) *outOrdinaryResult = nil;
	MADHeadlessDocument *doc = _headlessDocument;
	RptqQuery *node = query ?: self.selectedQuery;
	if (doc == nil || node == nil) {
		if (error != NULL) *error = [self reviewedExportRefusalWithCode:22 reason:@"no_result"
			message:NSLocalizedString(@"There is no report result to export.", @"Export refusal when no document or query is selected.") underlying:nil];
		return NO;
	}
	if (self.closing) {
		if (error != NULL) *error = [self reviewedExportRefusalWithCode:24 reason:@"document_closed"
			message:NSLocalizedString(@"The verified result is no longer available. Reopen the report before exporting.",
				@"Export refusal when a provisioned verified result was retired by refresh, save, edit or close.") underlying:nil];
		return NO;
	}
	NSError *resolveError = nil;
	if (![self resolveVerifiedDeliveryIfProvisionedWithError:&resolveError]) {
		if (error != NULL) {
			NSError *failure = resolveError ?: [self reviewedExportRefusalWithCode:24 reason:@"verified_delivery_unavailable"
				message:NSLocalizedString(@"The verified result is no longer available. Reopen the report before exporting.",
					@"Export refusal when a provisioned verified result was retired by refresh, save, edit or close.") underlying:nil];
			*error = MADMacReviewedErrorAddingReason(failure, self.verifiedDeliveryClosed ? @"verified_delivery_closed" : @"verified_delivery_unavailable");
		}
		return NO;
	}
	MADMacVerifiedReviewSelection *selection = [self reviewedVerifiedSelectionSnapshot];
	MADVerifiedResultDelivery *delivery = self.verifiedDelivery;
	if (delivery != nil || selection != nil) {
		NSError *selectionRefusal = [self selectionIdentityRefusalForQuery:node owner:owner selection:selection requireOwner:(owner != nil)];
		if (selectionRefusal != nil) {
			if (error != NULL) *error = selectionRefusal;
			return NO;
		}
		if (outSelection != NULL) *outSelection = selection;
		return YES;
	}
	MADDataResult *ordinary = [self resultForQuery:node];
	if (ordinary == nil) {
		if (error != NULL) *error = [self reviewedExportRefusalWithCode:22 reason:@"no_result"
			message:NSLocalizedString(@"The selected query has no refreshed result to export.", @"Export refusal when the selected node has no materialized result.") underlying:nil];
		return NO;
	}
	if (outOrdinaryResult != NULL) *outOrdinaryResult = ordinary;
	return YES;
}

- (nullable MADMacReviewedExport *)buildReviewedExportRecordForQuery:(nullable RptqQuery *)query
                                                               owner:(nullable id)owner
                                                           paperType:(MTPaperType)paperType
                                                  verifiedSelection:(nullable MADMacVerifiedReviewSelection *)verifiedSelection
                                                     ordinaryResult:(nullable MADDataResult *)ordinaryResult
                                                               error:(NSError * _Nullable __autoreleasing *)error {
	MADHeadlessDocument *doc = _headlessDocument;
	RptqQuery *effectiveQuery = query ?: self.selectedQuery;
	if (doc == nil || effectiveQuery == nil) {
		if (error != NULL) *error = [self reviewedExportRefusalWithCode:22 reason:@"no_result"
			message:NSLocalizedString(@"There is no report result to export.", @"Export refusal when no document or query is selected.") underlying:nil];
		return nil;
	}
	MADVerifiedResultDelivery *delivery = nil;
	if (verifiedSelection != nil) {
		delivery = self.verifiedDelivery;
		if (delivery == nil) {
			if (error != NULL) *error = [self reviewedExportRefusalWithCode:24 reason:@"verified_delivery_unavailable"
				message:NSLocalizedString(@"The verified result is no longer available. Reopen the report before exporting.",
					@"Export refusal when a provisioned verified result was retired by refresh, save, edit or close.") underlying:nil];
			return nil;
		}
	} else if (ordinaryResult == nil) {
		if (error != NULL) *error = [self reviewedExportRefusalWithCode:22 reason:@"no_result"
			message:NSLocalizedString(@"The selected query has no refreshed result to export.", @"Export refusal when the selected node has no materialized result.") underlying:nil];
		return nil;
	}
	MADMacReviewedExport *review = [[MADMacReviewedExport alloc] init];
	MADDocumentStore *store = doc.documentStore;
	RptqStoreContext *context = doc.storeContext;
	NSString *queryIdentifier = verifiedSelection != nil
		? (verifiedSelection.queryIdentifier ?: @"")
		: ([MADVerifiedResultDelivery queryIdentifierForQuery:effectiveQuery document:doc] ?: @"");
	review.owner = owner;
	review.document = self;
	review.headlessDocument = doc;
	review.query = effectiveQuery;
	review.queryIdentifier = queryIdentifier;
	review.storeContext = context;
	review.parameterValues = [[self currentEffectiveParameterValues] copy] ?: @{};
	review.documentPath = MADMacReviewedStandardPath(self.fileURL);
	review.cacheDirectoryPath = MADMacReviewedStandardPath(store.cacheDirectory);
	review.cacheNamespaceHash = store.cacheNamespaceHash;
	review.definitionRevision = context != nil ? context.changeRevision : 0;
	review.queryChangeRevision = context != nil ? context.queryChangeRevision : 0;
	review.paperType = paperType;
	review.verifiedProvider = self.verifiedDeliveryProvider;
	review.sourceDigest = self.fileURL != nil ? MADMacDocumentDigest(self.fileURL) : nil;
	if (verifiedSelection != nil) {
		review.selectionKind = MADMacReviewedExportSelectionKindVerified;
		review.verifiedDelivery = delivery;
		review.verifiedHandle = delivery.handle;
		review.verifiedPublicationId = verifiedSelection.publicationId ?: delivery.publicationId;
		review.verifiedGeneration = verifiedSelection.generation;
		review.verifiedDocumentFingerprint = delivery.documentFingerprint;
		MADExecutionSourceContextSnapshot *sourceContext = self.verifiedSourceContextSnapshot;
		if (sourceContext == nil) {
			NSURL *url = self.fileURL ?: doc.fileURL;
			sourceContext = [MADExecutionSourceContextSnapshot snapshotForDocument:doc documentURL:url error:NULL];
		}
		review.verifiedSourceContext = sourceContext;
		return review;
	}
	review.selectionKind = MADMacReviewedExportSelectionKindOrdinary;
	review.ordinaryResult = ordinaryResult;
	review.ordinaryResultIdentifier = ordinaryResult.identifier;
	return review;
}

- (BOOL)selectVerifiedResultForReviewForQuery:(nullable RptqQuery *)query
                                         owner:(nullable id)owner
                                 publicationId:(nullable NSString *)publicationId
                                    generation:(nullable NSString *)generation
                                         error:(NSError * _Nullable __autoreleasing *)error {
	MADHeadlessDocument *doc = _headlessDocument;
	RptqQuery *node = query ?: self.selectedQuery;
	if (doc == nil || self.closing) {
		if (error != NULL) *error = [self reviewedExportRefusalWithCode:22 reason:@"no_result"
			message:NSLocalizedString(@"There is no report result to export.", @"Export refusal when no document or query is selected.") underlying:nil];
		return NO;
	}
	if (node == nil || owner == nil || publicationId.length == 0 || generation.length == 0) {
		if (error != NULL) *error = [self reviewedExportRefusalWithCode:22 reason:@"invalid_review"
			message:NSLocalizedString(@"The document changed while the export panel was open; reopen it and review the result before exporting.",
				@"Export refusal after the open document changed while the save panel was open.") underlying:nil];
		return NO;
	}
	NSError *resolveError = nil;
	if (![self resolveVerifiedDeliveryIfProvisionedWithError:&resolveError]) {
		if (error != NULL) {
			NSError *failure = resolveError ?: [self reviewedExportRefusalWithCode:24 reason:@"verified_delivery_unavailable"
				message:NSLocalizedString(@"The verified result is no longer available. Reopen the report before exporting.",
					@"Export refusal when a provisioned verified result was retired by refresh, save, edit or close.") underlying:nil];
			*error = MADMacReviewedErrorAddingReason(failure, @"verified_delivery_unavailable");
		}
		return NO;
	}
	MADVerifiedResultDelivery *delivery = self.verifiedDelivery;
	if (delivery == nil) {
		if (error != NULL) *error = [self reviewedExportRefusalWithCode:24 reason:@"verified_delivery_unavailable"
			message:NSLocalizedString(@"The verified result is no longer available. Reopen the report before exporting.",
				@"Export refusal when a provisioned verified result was retired by refresh, save, edit or close.") underlying:nil];
		return NO;
	}
	if (delivery.isClosed || delivery.handle.isClosed || delivery.handle.isInvalidated) {
		if (error != NULL) *error = [self reviewedExportRefusalWithCode:24 reason:@"verified_delivery_closed"
			message:NSLocalizedString(@"The verified result is no longer available. Reopen the report before exporting.",
				@"Export refusal when a provisioned verified result was retired by refresh, save, edit or close.") underlying:nil];
		return NO;
	}
	if (![delivery.publicationId isEqualToString:publicationId]) {
		if (error != NULL) *error = [self reviewedExportRefusalWithCode:24 reason:@"publication_changed"
			message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
				@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil];
		return NO;
	}
	NSString *queryIdentifier = [MADVerifiedResultDelivery queryIdentifierForQuery:node document:doc];
	if (queryIdentifier.length == 0 || ![delivery hasEntryForQueryIdentifier:queryIdentifier]) {
		if (error != NULL) *error = [self reviewedExportRefusalWithCode:24 reason:@"query_not_in_publication"
			message:NSLocalizedString(@"The selected query is not part of the verified result.", @"Export refusal when the selected query has no entry in the verified publication.") underlying:nil];
		return NO;
	}
	NSString *currentGeneration = [delivery generationForQueryIdentifier:queryIdentifier] ?: @"";
	if (![currentGeneration isEqualToString:generation]) {
		if (error != NULL) *error = [self reviewedExportRefusalWithCode:24 reason:@"generation_changed"
			message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
				@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil];
		return NO;
	}
	NSError *stateError = nil;
	if (![self isVerifiedSelectionCurrentForQuery:node precomputedDocumentDigest:nil error:&stateError]) {
		if (error != NULL) {
			NSError *failure = stateError ?: [self reviewedExportRefusalWithCode:24 reason:@"verified_delivery_unavailable"
				message:NSLocalizedString(@"The verified result is no longer available. Reopen the report before exporting.",
					@"Export refusal when a provisioned verified result was retired by refresh, save, edit or close.") underlying:nil];
			*error = MADMacReviewedErrorAddingReason(failure, @"verified_selection_unavailable");
		}
		return NO;
	}
	NSError *viewError = nil;
	MADVerifiedResultView *view = [delivery metadataViewForQueryIdentifier:queryIdentifier error:&viewError];
	if (view == nil || !view.metadataValidated || view.failureError != nil || view.cancelled ||
		view.rawObservation == nil || !view.rawObservation.selectionCurrent ||
		![view.queryIdentifier isEqualToString:queryIdentifier] ||
		![view.generation isEqualToString:currentGeneration]) {
		NSError *underlying = view.failureError ?: viewError;
		if (underlying == nil) {
			underlying = [self reviewedExportRefusalWithCode:24 reason:@"verified_selection_unavailable"
				message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
					@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil];
		}
		NSError *failure = [self verifiedExportErrorWithCode:24 underlying:underlying];
		if (error != NULL) *error = MADMacReviewedErrorAddingReason(failure, @"verified_selection_unavailable");
		return NO;
	}
	MADMacVerifiedReviewSelection *selection = [[MADMacVerifiedReviewSelection alloc] init];
	selection.owner = owner;
	selection.query = node;
	selection.queryIdentifier = [queryIdentifier copy];
	selection.delivery = delivery;
	selection.handle = delivery.handle;
	selection.provider = self.verifiedDeliveryProvider;
	selection.publicationId = [delivery.publicationId copy];
	selection.generation = [currentGeneration copy];
	@synchronized (self) {
		self.reviewedVerifiedSelection = selection;
	}
	return YES;
}

- (nullable MADMacReviewedExport *)captureReviewedExportForQuery:(nullable RptqQuery *)query
                                                           owner:(nullable id)owner
                                                       paperType:(MTPaperType)paperType
                                                           error:(NSError * _Nullable __autoreleasing *)error {
	if (_headlessDocument == nil || self.closing || query == nil) {
		if (error != NULL) *error = [self reviewedExportRefusalWithCode:22 reason:@"no_result"
			message:NSLocalizedString(@"There is no report result to export.", @"Export refusal when no document or query is selected.") underlying:nil];
		return nil;
	}
	NSError *selectionError = nil;
	MADMacVerifiedReviewSelection *selection = nil;
	MADDataResult *ordinaryResult = nil;
	if (![self readReviewedSelectionForQuery:query owner:owner verifiedSelection:&selection ordinaryResult:&ordinaryResult error:&selectionError]) {
		if (error != NULL) *error = selectionError ?: [self reviewedExportRefusalWithCode:24 reason:@"verified_delivery_unavailable"
			message:NSLocalizedString(@"The verified result is no longer available. Reopen the report before exporting.",
				@"Export refusal when a provisioned verified result was retired by refresh, save, edit or close.") underlying:nil];
		return nil;
	}
	NSError *buildError = nil;
	MADMacReviewedExport *review = [self buildReviewedExportRecordForQuery:query
																	 owner:owner
																 paperType:paperType
														verifiedSelection:selection
														   ordinaryResult:ordinaryResult
																	 error:&buildError];
	if (review == nil) {
		if (error != NULL) *error = buildError;
		return nil;
	}
	NSError *refusal = [self refusalForReviewedExport:review owner:owner];
	if (refusal != nil) {
		if (error != NULL) *error = refusal;
		return nil;
	}
	return review;
}

- (nullable MADMacReviewedExport *)legacyReviewedExportForQuery:(nullable RptqQuery *)query
                                                            owner:(nullable id)owner
                                                   ordinaryResult:(nullable MADDataResult *)ordinaryResult
                                                        paperType:(MTPaperType)paperType
                                                            error:(NSError * _Nullable __autoreleasing *)error {
	RptqQuery *effectiveQuery = query ?: self.selectedQuery;
	if (ordinaryResult != nil) {
		return [self buildReviewedExportRecordForQuery:effectiveQuery
												 owner:owner
											 paperType:paperType
									verifiedSelection:nil
									   ordinaryResult:ordinaryResult
												 error:error];
	}
	NSError *selectionError = nil;
	MADMacVerifiedReviewSelection *selection = nil;
	MADDataResult *resolvedOrdinary = nil;
	if (![self readReviewedSelectionForQuery:effectiveQuery owner:owner verifiedSelection:&selection ordinaryResult:&resolvedOrdinary error:&selectionError]) {
		if (error != NULL) *error = selectionError;
		return nil;
	}
	if (selection == nil) {
		if (error != NULL) *error = [self reviewedSelectionMissingRefusal];
		return nil;
	}
	return [self buildReviewedExportRecordForQuery:effectiveQuery
											 owner:owner
										 paperType:paperType
								verifiedSelection:selection
								   ordinaryResult:nil
											 error:error];
}

- (nullable NSError *)refusalForReviewedExport:(nullable MADMacReviewedExport *)review
                                         owner:(nullable id)owner {
	if (review == nil) {
		return [self reviewedExportRefusalWithCode:22 reason:@"invalid_review"
			message:NSLocalizedString(@"The document changed while the export panel was open; reopen it and review the result before exporting.",
				@"Export refusal after the open document changed while the save panel was open.") underlying:nil];
	}
	if (review.owner == nil || (owner != nil && review.owner != owner)) {
		return [self reviewedExportRefusalWithCode:22 reason:@"owner_changed"
			message:NSLocalizedString(@"The document changed while the export panel was open; reopen it and review the result before exporting.",
				@"Export refusal after the open document changed while the save panel was open.") underlying:nil];
	}
	if (review.document == nil || review.document != self) {
		return [self reviewedExportRefusalWithCode:22 reason:@"document_changed"
			message:NSLocalizedString(@"The document changed while the export panel was open; reopen it and review the result before exporting.",
				@"Export refusal after the open document changed while the save panel was open.") underlying:nil];
	}
	MADHeadlessDocument *doc = _headlessDocument;
	if (doc == nil || review.headlessDocument == nil || doc != review.headlessDocument) {
		return [self reviewedExportRefusalWithCode:22 reason:@"document_changed"
			message:NSLocalizedString(@"The document changed while the export panel was open; reopen it and review the result before exporting.",
				@"Export refusal after the open document changed while the save panel was open.") underlying:nil];
	}
	if (self.closing) {
		return [self reviewedExportRefusalWithCode:24 reason:@"document_closed"
			message:NSLocalizedString(@"The verified result is no longer available. Reopen the report before exporting.",
				@"Export refusal when a provisioned verified result was retired by refresh, save, edit or close.") underlying:nil];
	}
	RptqStoreContext *context = doc.storeContext;
	if (review.storeContext == nil || context == nil || review.storeContext != context) {
		return [self reviewedExportRefusalWithCode:22 reason:@"context_changed"
			message:NSLocalizedString(@"The document changed while the export panel was open; reopen it and review the result before exporting.",
				@"Export refusal after the open document changed while the save panel was open.") underlying:nil];
	}
	MADDocumentStore *store = doc.documentStore;
	if (store == nil ||
		review.cacheNamespaceHash != store.cacheNamespaceHash ||
		![(review.cacheDirectoryPath ?: @"") isEqualToString:(MADMacReviewedStandardPath(store.cacheDirectory) ?: @"")]) {
		return [self reviewedExportRefusalWithCode:22 reason:@"namespace_changed"
			message:NSLocalizedString(@"The document changed while the export panel was open; reopen it and review the result before exporting.",
				@"Export refusal after the open document changed while the save panel was open.") underlying:nil];
	}
	if (![(review.documentPath ?: @"") isEqualToString:(MADMacReviewedStandardPath(self.fileURL) ?: @"")]) {
		return [self reviewedExportRefusalWithCode:22 reason:@"document_path_changed"
			message:NSLocalizedString(@"The document changed while the export panel was open; reopen it and review the result before exporting.",
				@"Export refusal after the open document changed while the save panel was open.") underlying:nil];
	}
	RptqQuery *query = review.query;
	if (query == nil) {
		return [self reviewedExportRefusalWithCode:22 reason:@"query_missing"
			message:NSLocalizedString(@"There is no report result to export.", @"Export refusal when no document or query is selected.") underlying:nil];
	}
	if (![[self allQueries] containsObject:query]) {
		return [self reviewedExportRefusalWithCode:22 reason:@"query_changed"
			message:NSLocalizedString(@"The query definition changed after this result was refreshed; refresh it before exporting.",
				@"Export refusal after a query edit made the result stale.") underlying:nil];
	}
	NSUInteger currentQueryRevision = context.queryChangeRevision;
	if (currentQueryRevision != review.queryChangeRevision) {
		return [self reviewedExportRefusalWithCode:22 reason:@"query_changed"
			message:NSLocalizedString(@"The query definition changed after this result was refreshed; refresh it before exporting.",
				@"Export refusal after a query edit made the result stale.") underlying:nil];
	}
	NSDictionary<NSString *, id> *currentParameters = [self currentEffectiveParameterValues] ?: @{};
	NSDictionary<NSString *, id> *reviewParameters = review.parameterValues ?: @{};
	if (![currentParameters isEqualToDictionary:reviewParameters]) {
		return [self reviewedExportRefusalWithCode:22 reason:@"parameters_changed"
			message:NSLocalizedString(@"The report parameters changed after this result was refreshed; refresh it before exporting.",
				@"Export refusal when runtime parameter bindings differ from the reviewed result.") underlying:nil];
	}
	NSString *currentDigest = self.fileURL != nil ? MADMacDocumentDigest(self.fileURL) : nil;
	if (!((review.sourceDigest.length == 0 && currentDigest == nil) ||
		  (review.sourceDigest.length > 0 && currentDigest != nil && [review.sourceDigest isEqualToString:currentDigest]))) {
		return [self reviewedExportRefusalWithCode:22 reason:@"document_bytes_changed"
			message:NSLocalizedString(@"The document on disk changed after this result was refreshed; refresh it before exporting.",
				@"Export refusal after the saved document changed.") underlying:nil];
	}
	NSUInteger currentDefinitionRevision = context.changeRevision;
	if (review.selectionKind == MADMacReviewedExportSelectionKindVerified) {
		if (review.verifiedProvider != self.verifiedDeliveryProvider) {
			return [self reviewedExportRefusalWithCode:24 reason:@"provider_changed"
				message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
					@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil];
		}
		if (self.verifiedDeliveryClosed) {
			return [self reviewedExportRefusalWithCode:24 reason:@"verified_delivery_closed"
				message:NSLocalizedString(@"The verified result is no longer available. Reopen the report before exporting.",
					@"Export refusal when a provisioned verified result was retired by refresh, save, edit or close.") underlying:nil];
		}
		if (self.verifiedDelivery == nil && self.verifiedDeliveryError != nil) {
			return MADMacReviewedErrorAddingReason(self.verifiedDeliveryError, @"verified_delivery_retired");
		}
		MADVerifiedResultDelivery *delivery = self.verifiedDelivery;
		if (delivery == nil) {
			return [self reviewedExportRefusalWithCode:24 reason:@"verified_delivery_unavailable"
				message:NSLocalizedString(@"The verified result is no longer available. Reopen the report before exporting.",
					@"Export refusal when a provisioned verified result was retired by refresh, save, edit or close.") underlying:nil];
		}
		if (review.verifiedDelivery == nil || delivery != review.verifiedDelivery) {
			return [self reviewedExportRefusalWithCode:24 reason:@"verified_delivery_changed"
				message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
					@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil];
		}
		if (delivery.isClosed || delivery.handle.isClosed || delivery.handle.isInvalidated) {
			return [self reviewedExportRefusalWithCode:24 reason:@"verified_delivery_closed"
				message:NSLocalizedString(@"The verified result is no longer available. Reopen the report before exporting.",
					@"Export refusal when a provisioned verified result was retired by refresh, save, edit or close.") underlying:nil];
		}
		if (review.verifiedHandle == nil || delivery.handle != review.verifiedHandle) {
			return [self reviewedExportRefusalWithCode:24 reason:@"verified_handle_changed"
				message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
					@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil];
		}
		if (![delivery.publicationId isEqualToString:(review.verifiedPublicationId ?: @"")]) {
			return [self reviewedExportRefusalWithCode:24 reason:@"publication_changed"
				message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
					@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil];
		}
		NSString *queryIdentifierNow = [MADVerifiedResultDelivery queryIdentifierForQuery:query document:doc];
		if (![queryIdentifierNow isEqualToString:review.queryIdentifier]) {
			return [self reviewedExportRefusalWithCode:24 reason:@"query_changed"
				message:NSLocalizedString(@"The selected query is not part of the verified result.", @"Export refusal when the selected query has no entry in the verified publication.") underlying:nil];
		}
		NSString *generationNow = [delivery generationForQueryIdentifier:review.queryIdentifier];
		if (generationNow.length == 0) {
			return [self reviewedExportRefusalWithCode:24 reason:@"query_not_in_publication"
				message:NSLocalizedString(@"The selected query is not part of the verified result.", @"Export refusal when the selected query has no entry in the verified publication.") underlying:nil];
		}
		if (![generationNow isEqualToString:(review.verifiedGeneration ?: @"")]) {
			return [self reviewedExportRefusalWithCode:24 reason:@"generation_changed"
				message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
					@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil];
		}
		if (currentDefinitionRevision != review.definitionRevision &&
			currentDefinitionRevision != self.verifiedDefinitionRevision) {
			return [self reviewedExportRefusalWithCode:22 reason:@"definition_changed"
				message:NSLocalizedString(@"The report layout or paper size changed after this result was refreshed; refresh it before exporting.",
					@"Export refusal after a layout or paper edit made the result stale.") underlying:nil];
		}
		if (self.verifiedQueryChangeRevision != review.queryChangeRevision) {
			return [self reviewedExportRefusalWithCode:22 reason:@"query_changed"
				message:NSLocalizedString(@"The query definition changed after this result was refreshed; refresh it before exporting.",
					@"Export refusal after a query edit made the result stale.") underlying:nil];
		}
		NSError *stale = nil;
		if (![self isVerifiedSelectionCurrentForQuery:query precomputedDocumentDigest:currentDigest error:&stale]) {
			return stale ?: [self reviewedExportRefusalWithCode:24 reason:@"verified_delivery_unavailable"
				message:NSLocalizedString(@"The verified result is no longer available. Reopen the report before exporting.",
					@"Export refusal when a provisioned verified result was retired by refresh, save, edit or close.") underlying:nil];
		}
		NSError *contextRefusal = [self verifiedSourceContextRefusalForCapturedSnapshot:review.verifiedSourceContext];
		if (contextRefusal != nil) return contextRefusal;
		if (review.verifiedDocumentFingerprint.length == 0 || currentDigest == nil ||
			[currentDigest caseInsensitiveCompare:review.verifiedDocumentFingerprint] != NSOrderedSame) {
			return [self reviewedExportRefusalWithCode:24 reason:@"document_bytes_changed"
				message:NSLocalizedString(@"The document changed after its verified result was provisioned.",
					@"Export refusal when the document bytes no longer match the trusted verified delivery fingerprint.") underlying:nil];
		}
		MADMacVerifiedReviewSelection *selection = [self reviewedVerifiedSelectionSnapshot];
		NSError *selectionRefusal = [self selectionIdentityRefusalForQuery:query
																	 owner:review.owner
																 selection:selection
															 requireOwner:YES];
		if (selectionRefusal != nil) return selectionRefusal;
		return nil;
	}
	// Ordinary review identity.
	MADMacVerifiedReviewSelection *ordinarySelection = [self reviewedVerifiedSelectionSnapshot];
	if ([self isVerifiedDeliveryProvisioned] || self.verifiedDeliveryClosed ||
		ordinarySelection != nil || review.verifiedProvider != self.verifiedDeliveryProvider) {
		return [self reviewedExportRefusalWithCode:22 reason:@"selection_kind_changed"
			message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
				@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil];
	}
	if (doc.pendingResult != nil || self.refreshQueue.operationCount > 0) {
		return [self reviewedExportRefusalWithCode:22 reason:@"refresh_in_progress"
			message:NSLocalizedString(@"A refresh is in progress; wait for it to finish and review the new result before exporting.",
				@"Export refusal when a refresh is still running while the save panel is open.") underlying:nil];
	}
	if (!self.hasRefreshSnapshot) {
		if (self.priorResultVerificationError != nil) return self.priorResultVerificationError;
		return [self reviewedExportRefusalWithCode:22 reason:@"no_refresh_identity"
			message:NSLocalizedString(@"This result has no reviewed refresh identity; refresh it before exporting.",
				@"Export refusal when the result's definition identity is unknown.") underlying:nil];
	}
	if (self.refreshQueryChangeRevision != review.queryChangeRevision) {
		return [self reviewedExportRefusalWithCode:22 reason:@"query_changed"
			message:NSLocalizedString(@"The query definition changed after this result was refreshed; refresh it before exporting.",
				@"Export refusal after a query edit made the result stale.") underlying:nil];
	}
	if (currentDefinitionRevision != review.definitionRevision &&
		currentDefinitionRevision != self.refreshDefinitionRevision) {
		return [self reviewedExportRefusalWithCode:22 reason:@"definition_changed"
			message:NSLocalizedString(@"The report layout or paper size changed after this result was refreshed; refresh it before exporting.",
				@"Export refusal after a layout or paper edit made the result stale.") underlying:nil];
	}
	NSError *ordinaryStale = nil;
	if (![self isOrdinaryResultCurrentForQuery:query error:&ordinaryStale]) {
		return ordinaryStale ?: [self reviewedExportRefusalWithCode:22 reason:@"result_changed"
			message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
				@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil];
	}
	MADDataResult *current = [self resultForQuery:query];
	if (review.ordinaryResult == nil || current == nil || current != review.ordinaryResult ||
		![current.identifier isEqualToString:(review.ordinaryResultIdentifier ?: @"")]) {
		return [self reviewedExportRefusalWithCode:22 reason:@"result_changed"
			message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
				@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil];
	}
	if (self.refreshResultDurable) {
		NSError *verifyError = nil;
		if (![self verifyGenerationForResult:current query:query error:&verifyError]) {
			return verifyError ?: [self reviewedExportRefusalWithCode:22 reason:@"result_generation_unverified"
				message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
					@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil];
		}
	} else {
		NSFileManager *fileManager = [NSFileManager defaultManager];
		if ((current.rowDatabaseURL != nil && ![fileManager fileExistsAtPath:current.rowDatabaseURL.path]) ||
			(current.columnMapURL != nil && ![fileManager fileExistsAtPath:current.columnMapURL.path])) {
			return [self reviewedExportRefusalWithCode:24 reason:@"result_data_missing"
				message:NSLocalizedString(@"The result data is no longer available; refresh the report before exporting.",
					@"Export refusal when a session result's materialized files are missing.") underlying:nil];
		}
	}
	return nil;
}

- (void)verifyReviewedQueryForExport:(nullable MADMacReviewedExport *)review
                        cancellation:(nullable MADReportExportCancellation *)cancellation
                          completion:(void (^)(MADVerifiedResultView * _Nullable view, NSError * _Nullable error))completion {
	NSError *refusal = [self refusalForReviewedExport:review owner:review.owner];
	if (refusal == nil && (review == nil || review.selectionKind != MADMacReviewedExportSelectionKindVerified)) {
		refusal = [self reviewedExportRefusalWithCode:22 reason:@"selection_kind_changed"
			message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
				@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil];
	}
	if (refusal != nil) {
		if (completion) completion(nil, refusal);
		return;
	}
	MADVerifiedResultDelivery *delivery = self.verifiedDelivery;
	MADHeadlessDocument *doc = _headlessDocument;
	if (delivery == nil || doc == nil) {
		if (completion) completion(nil, [self reviewedExportRefusalWithCode:24 reason:@"verified_delivery_unavailable"
			message:NSLocalizedString(@"The verified result is no longer available. Reopen the report before exporting.",
				@"Export refusal when a provisioned verified result was retired by refresh, save, edit or close.") underlying:nil]);
		return;
	}
	if (cancellation.isCancelled) {
		NSError *cancelled = [self verifiedExportErrorWithCode:24 underlying:[cancellation cancelledError]];
		if (completion) completion(nil, MADMacReviewedErrorAddingReason(cancelled, @"cancelled"));
		return;
	}
	NSURL *documentURL = self.fileURL ?: doc.fileURL;
	NSError *bindError = nil;
	if (documentURL == nil ||
		![delivery bindToDocumentAtURL:documentURL
							  document:doc
			 normalizedParameterValues:[self currentEffectiveParameterValues]
								 error:&bindError]) {
		if (completion) completion(nil, [self verifiedExportErrorWithCode:24 underlying:bindError]);
		return;
	}
	NSString *queryIdentifier = review.queryIdentifier;
	NSString *generation = review.verifiedGeneration;
	if (![delivery hasEntryForQueryIdentifier:queryIdentifier] ||
		![generation isEqualToString:([delivery generationForQueryIdentifier:queryIdentifier] ?: @"")]) {
		if (completion) completion(nil, [self reviewedExportRefusalWithCode:24 reason:@"generation_changed"
			message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
				@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil]);
		return;
	}
	__weak MADMacDocument *weakSelf = self;
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
		NSError *viewError = nil;
		MADVerifiedResultView *view = nil;
		if (cancellation != nil) [MADReportExportCancellation pushCurrentCancellation:cancellation];
		@try {
			view = [delivery consumeViewForQueryIdentifier:queryIdentifier freshContent:YES error:&viewError];
		} @finally {
			if (cancellation != nil) [MADReportExportCancellation popCurrentCancellation];
		}
		NSError *failure = nil;
		if (cancellation.isCancelled || view == nil || !view.mayConsumeRows || view.failureError != nil ||
			view.cancelled || view.rawObservation == nil) {
			NSError *underlying = view.failureError ?: viewError;
			if (underlying == nil && cancellation.isCancelled) underlying = [cancellation cancelledError];
			if (underlying == nil) {
				underlying = [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The saved result could not be verified for this report. Refresh the report before exporting.",
						@"Export refusal when a cached or prior result fails publication verification. Refreshing is the recovery action.") }];
			}
			MADMacDocument *strongSelf = weakSelf;
			if (strongSelf != nil) {
				failure = [strongSelf verifiedExportErrorWithCode:24 underlying:underlying];
				if (cancellation.isCancelled) failure = MADMacReviewedErrorAddingReason(failure, @"cancelled");
			} else {
				failure = underlying;
			}
		}
		dispatch_async(dispatch_get_main_queue(), ^{
			MADMacDocument *strongSelf = weakSelf;
			if (strongSelf == nil) {
				if (completion) completion(nil, failure ?: [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The verified result is no longer available. Reopen the report before exporting.",
						@"Export refusal when a provisioned verified result was retired by refresh, save, edit or close.") }]);
				return;
			}
			if (failure == nil) {
				NSError *lateRefusal = [strongSelf refusalForReviewedExport:review owner:review.owner];
				if (lateRefusal == nil && (![view.queryIdentifier isEqualToString:review.queryIdentifier] ||
										   ![view.generation isEqualToString:(review.verifiedGeneration ?: @"")])) {
					lateRefusal = [strongSelf reviewedExportRefusalWithCode:24 reason:@"generation_changed"
						message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
							@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil];
				}
				if (lateRefusal == nil && cancellation.isCancelled) {
					NSError *cancelled = [strongSelf verifiedExportErrorWithCode:24 underlying:[cancellation cancelledError]];
					lateRefusal = MADMacReviewedErrorAddingReason(cancelled, @"cancelled");
				}
				if (lateRefusal != nil) {
					if (completion) completion(nil, lateRefusal);
					return;
				}
			}
			if (completion) completion(failure != nil ? nil : view, failure);
		});
	});
}

- (BOOL)exportVerifiedReviewSynchronously:(nullable MADMacReviewedExport *)review
                                   format:(NSString *)format
                                    toURL:(NSURL *)url
                                    error:(NSError * _Nullable __autoreleasing *)error {
	if (review == nil || review.selectionKind != MADMacReviewedExportSelectionKindVerified) {
		if (error != NULL) *error = [self reviewedExportRefusalWithCode:22 reason:@"selection_kind_changed"
			message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
				@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil];
		return NO;
	}
	NSError *refusal = [self refusalForReviewedExport:review owner:review.owner];
	if (refusal != nil) {
		if (error != NULL) *error = refusal;
		return NO;
	}
	MADVerifiedResultDelivery *delivery = self.verifiedDelivery;
	MADHeadlessDocument *doc = _headlessDocument;
	if (delivery == nil || doc == nil) {
		if (error != NULL) *error = [self reviewedExportRefusalWithCode:24 reason:@"verified_delivery_unavailable"
			message:NSLocalizedString(@"The verified result is no longer available. Reopen the report before exporting.",
				@"Export refusal when a provisioned verified result was retired by refresh, save, edit or close.") underlying:nil];
		return NO;
	}
	NSURL *documentURL = self.fileURL ?: doc.fileURL;
	NSError *bindError = nil;
	if (documentURL == nil ||
		![delivery bindToDocumentAtURL:documentURL
							  document:doc
			 normalizedParameterValues:[self currentEffectiveParameterValues]
								 error:&bindError]) {
		if (error != NULL) *error = [self verifiedExportErrorWithCode:24 underlying:bindError];
		return NO;
	}
	NSError *viewError = nil;
	MADVerifiedResultView *view = [delivery consumeViewForQueryIdentifier:review.queryIdentifier
															freshContent:YES
																   error:&viewError];
	if (view == nil || !view.mayConsumeRows || view.failureError != nil || view.cancelled ||
		view.rawObservation == nil) {
		if (error != NULL) *error = [self verifiedExportErrorWithCode:24 underlying:view.failureError ?: viewError];
		return NO;
	}
	return [self exportVerifiedQueryForReview:review format:format toURL:url consumeView:view cancellation:nil error:error];
}

- (BOOL)exportVerifiedQueryForReview:(nullable MADMacReviewedExport *)review
                              format:(NSString *)format
                               toURL:(NSURL *)url
                         consumeView:(MADVerifiedResultView *)consumeView
                        cancellation:(nullable MADReportExportCancellation *)cancellation
                               error:(NSError * _Nullable __autoreleasing *)error {
	if (review == nil || review.selectionKind != MADMacReviewedExportSelectionKindVerified) {
		if (error != NULL) *error = [self reviewedExportRefusalWithCode:22 reason:@"selection_kind_changed"
			message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
				@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil];
		return NO;
	}
	NSError *refusal = [self refusalForReviewedExport:review owner:review.owner];
	if (refusal != nil) {
		if (error != NULL) *error = refusal;
		return NO;
	}
	if (consumeView == nil || ![consumeView.queryIdentifier isEqualToString:review.queryIdentifier] ||
		![consumeView.generation isEqualToString:(review.verifiedGeneration ?: @"")]) {
		if (error != NULL) *error = [self reviewedExportRefusalWithCode:24 reason:@"generation_changed"
			message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
				@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil];
		return NO;
	}
	return [self exportVerifiedQuery:review.query
							   review:review
							   format:format
								toURL:url
							  options:MADReportExportOptionsNone
						  consumeView:consumeView
						 cancellation:cancellation
								error:error];
}

#pragma mark - Verified Result Delivery (R1.0D3D)

- (void)setVerifiedDeliveryProvider:(nullable id<MADVerifiedResultDeliveryProviding>)provider {
	@synchronized (self) {
		_verifiedDeliveryProvider = provider;
	}
}

- (nullable id<MADVerifiedResultDeliveryProviding>)verifiedDeliveryProvider {
	@synchronized (self) {
		return _verifiedDeliveryProvider;
	}
}

- (BOOL)isVerifiedDeliveryProvisioned {
	@synchronized (self) {
		return self.verifiedDelivery != nil || self.verifiedDeliveryError != nil;
	}
}

- (BOOL)resolveVerifiedDeliveryIfProvisionedWithError:(NSError * _Nullable __autoreleasing *)error {
	if (self.verifiedDeliveryClosed) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The verified result is no longer available. Reopen the report before exporting.",
					@"Export refusal when a provisioned verified result was retired by refresh, save, edit or close.") }];
		}
		return NO;
	}
	id<MADVerifiedResultDeliveryProviding> provider = nil;
	MADVerifiedResultDelivery *existing = nil;
	NSError *existingError = nil;
	@synchronized (self) {
		provider = self.verifiedDeliveryProvider;
		existing = self.verifiedDelivery;
		existingError = self.verifiedDeliveryError;
	}
	if (existingError != nil) {
		if (error != NULL) *error = existingError;
		return NO;
	}
	if (existing != nil) {
		if (existing.isClosed || existing.handle.isClosed || existing.handle.isInvalidated ||
			!existing.handle.metadataValidated) {
			[self retireVerifiedDeliveryWithReason:nil closeOnly:NO];
			if (error != NULL) *error = self.verifiedDeliveryError;
			return NO;
		}
		NSError *contextRefusal = [self verifiedSourceContextRefusalForCapturedSnapshot:self.verifiedSourceContextSnapshot];
		if (contextRefusal != nil) {
			if (error != NULL) *error = contextRefusal;
			return NO;
		}
		@synchronized (self) {
			self.verifiedDelivery = existing;
		}
		return YES;
	}
	if (provider == nil) return YES;
	MADHeadlessDocument *doc = _headlessDocument;
	NSURL *url = self.fileURL ?: doc.fileURL;
	if (url == nil || doc == nil) return YES;
	if ([doc conformsToProtocol:@protocol(MADDocumentSessionConnectionConfiguration)] &&
		((id<MADDocumentSessionConnectionConfiguration>)doc).hasSessionConnectionOverrides) {
		NSError *overrideError = [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The saved result could not be verified for this report. Refresh the report before exporting.",
				@"Export refusal when a cached or prior result fails publication verification. Refreshing is the recovery action."),
			MADMacReviewedExportReasonErrorKey: @"session_source_override_evidence_unavailable" }];
		@synchronized (self) {
			self.verifiedDeliveryError = overrideError;
		}
		if (error != NULL) *error = overrideError;
		return NO;
	}
	NSError *providerError = nil;
	MADVerifiedResultDelivery *delivery = nil;
	@try {
		delivery = [provider verifiedDeliveryForDocumentAtURL:url error:&providerError];
	} @catch (NSException * __unused exception) {
		delivery = nil;
		providerError = [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The saved result could not be verified for this report. Refresh the report before exporting.",
				@"Export refusal when a cached or prior result fails publication verification. Refreshing is the recovery action.") }];
	}
	if (delivery == nil && providerError == nil) return YES;
	if (delivery == nil) {
		NSError *refusal = [self verifiedExportErrorWithCode:24 underlying:providerError];
		@synchronized (self) {
			self.verifiedDeliveryError = refusal;
		}
		if (error != NULL) *error = refusal;
		return NO;
	}
	NSError *bindError = nil;
	if (![delivery bindToDocumentAtURL:url
							  document:doc
			 normalizedParameterValues:[self currentEffectiveParameterValues]
								 error:&bindError]) {
		[delivery closeWithError:NULL];
		NSError *refusal = [self verifiedExportErrorWithCode:24 underlying:bindError];
		@synchronized (self) {
			self.verifiedDeliveryError = refusal;
		}
		if (error != NULL) *error = refusal;
		return NO;
	}
	MADExecutionSourceContextSnapshot *sourceContext =
		[MADExecutionSourceContextSnapshot snapshotForDocument:doc documentURL:url error:NULL];
	if (sourceContext == nil || sourceContext.observedSessionConnectionOverride) {
		[delivery closeWithError:NULL];
		NSString *token = sourceContext == nil
			? @"source_context_evidence_unavailable" : @"session_source_override_evidence_unavailable";
		NSError *detail = [NSError errorWithDomain:MADExecutionDefinitionErrorDomain
											  code:MADExecutionDefinitionErrorSourceContextIncompatible
										  userInfo:@{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The saved result could not be verified for this report. Refresh the report before exporting.",
				@"Export refusal when a cached or prior result fails publication verification. Refreshing is the recovery action."),
			MADReceiptV3ReasonErrorKey: token }];
		NSError *refusal = [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The saved result could not be verified for this report. Refresh the report before exporting.",
				@"Export refusal when a cached or prior result fails publication verification. Refreshing is the recovery action."),
			MADMacReviewedExportReasonErrorKey: token,
			NSUnderlyingErrorKey: detail }];
		@synchronized (self) {
			self.verifiedDeliveryError = refusal;
		}
		if (error != NULL) *error = refusal;
		return NO;
	}
	RptqStoreContext *context = doc.storeContext;
	@synchronized (self) {
		if (self.verifiedDeliveryError == nil && self.verifiedDelivery == nil) {
			self.verifiedDelivery = delivery;
			self.verifiedPublicationId = delivery.publicationId;
			self.hasVerifiedSnapshot = YES;
			self.verifiedDefinitionRevision = context != nil ? context.changeRevision : 0;
			self.verifiedQueryChangeRevision = context != nil ? context.queryChangeRevision : 0;
			self.verifiedParameterValues = [[self currentEffectiveParameterValues] copy] ?: @{};
			self.verifiedSourceDigest = MADMacDocumentDigest(url);
			self.verifiedSourceContextSnapshot = sourceContext;
		} else if (self.verifiedDelivery != delivery) {
			[delivery closeWithError:NULL];
		}
	}
	return YES;
}

- (void)retireVerifiedDeliveryWithReason:(nullable NSString *)reason closeOnly:(BOOL)closeOnly {
	MADVerifiedResultDelivery *delivery = nil;
	BOOL wasProvisioned = NO;
	@synchronized (self) {
		delivery = self.verifiedDelivery;
		wasProvisioned = (delivery != nil || self.verifiedDeliveryError != nil);
		self.verifiedDelivery = nil;
		self.hasVerifiedSnapshot = NO;
		self.verifiedDefinitionRevision = 0;
		self.verifiedQueryChangeRevision = 0;
		self.verifiedParameterValues = nil;
		self.verifiedSourceDigest = nil;
		self.verifiedPublicationId = nil;
		self.verifiedSourceContextSnapshot = nil;
		self.reviewedVerifiedSelection = nil;
		if (closeOnly) {
			self.verifiedDeliveryError = nil;
		} else if (wasProvisioned && self.verifiedDeliveryError == nil) {
			self.verifiedDeliveryError = [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
				NSLocalizedDescriptionKey: reason.length > 0 ? reason : NSLocalizedString(@"The verified result is no longer available. Reopen the report before exporting.",
					@"Export refusal when a provisioned verified result was retired by refresh, save, edit or close.") }];
		}
	}
	if (delivery != nil) [delivery closeWithError:NULL];
}

- (NSError *)verifiedExportErrorWithCode:(NSInteger)code underlying:(nullable NSError *)underlying {
	NSString *message = NSLocalizedString(@"The saved result could not be verified for this report. Refresh the report before exporting.",
		@"Export refusal when a cached or prior result fails publication verification. Refreshing is the recovery action.");
	NSString *category = nil;
	NSString *reasonToken = nil;
	NSError *current = underlying;
	for (NSUInteger depth = 0; depth < 8 && [current isKindOfClass:[NSError class]]; depth++) {
		NSDictionary *info = current.userInfo;
		if (category == nil) {
			for (NSString *key in @[ MADVerifiedResultFailureCategoryErrorKey, MADReceiptV3FailureCategoryErrorKey ]) {
				id value = info[key];
				if ([value isKindOfClass:[NSString class]] && ((NSString *)value).length > 0) {
					category = (NSString *)value;
					break;
				}
			}
		}
		if (reasonToken == nil) {
			for (NSString *key in @[ MADVerifiedResultReasonErrorKey, MADReceiptV3ReasonErrorKey ]) {
				id value = info[key];
				if ([value isKindOfClass:[NSString class]] && ((NSString *)value).length > 0) {
					reasonToken = (NSString *)value;
					break;
				}
			}
		}
		id next = info[NSUnderlyingErrorKey];
		if (![next isKindOfClass:[NSError class]]) break;
		current = (NSError *)next;
	}
	BOOL cancelled = ((underlying.domain.length > 0 && [underlying.domain isEqualToString:@"MADReportExport"] &&
					   underlying.code == MADReportExportErrorCancelled) ||
					  (underlying.domain.length > 0 && [underlying.domain isEqualToString:MADVerifiedResultErrorDomain] &&
					   underlying.code == MADVerifiedResultErrorCancelled) ||
					  [category isEqualToString:@"cancelled"] || [reasonToken isEqualToString:@"cancelled"]);
	if (cancelled) {
		NSString *cancelText = underlying.localizedDescription;
		if (cancelText.length > 0 && ![cancelText isEqualToString:@"The export was cancelled."]) {
			message = NSLocalizedString(@"The export was cancelled.", @"Error when a cooperative cancellation interrupts an export.");
		} else if (cancelText.length > 0) {
			message = cancelText;
		} else {
			message = NSLocalizedString(@"The export was cancelled.", @"Error when a cooperative cancellation interrupts an export.");
		}
	}
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = message;
	if (underlying != nil) info[NSUnderlyingErrorKey] = underlying;
	return [NSError errorWithDomain:@"MADMacDocument" code:code userInfo:info];
}

- (BOOL)isVerifiedSelectionCurrentForQuery:(nullable RptqQuery *)query
									  error:(NSError * _Nullable __autoreleasing *)error {
	return [self isVerifiedSelectionCurrentForQuery:query precomputedDocumentDigest:nil error:error];
}

- (BOOL)isVerifiedSelectionCurrentForQuery:(nullable RptqQuery *)query
			 precomputedDocumentDigest:(nullable NSString *)precomputedDigest
									  error:(NSError * _Nullable __autoreleasing *)error {
	MADHeadlessDocument *doc = _headlessDocument;
	RptqQuery *node = query ?: self.selectedQuery;
	if (doc == nil || node == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"There is no report result to export.", @"Export refusal when no document or query is selected."),
				MADMacReviewedExportReasonErrorKey: @"no_result" }];
		}
		return NO;
	}
	MADVerifiedResultDelivery *delivery = self.verifiedDelivery;
	if (delivery == nil || delivery.isClosed || delivery.handle.isClosed || delivery.handle.isInvalidated) {
		[self retireVerifiedDeliveryWithReason:nil closeOnly:NO];
		if (error != NULL) {
			NSError *failure = self.verifiedDeliveryError ?: [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The verified result is no longer available. Reopen the report before exporting.",
					@"Export refusal when a provisioned verified result was retired by refresh, save, edit or close.") }];
			*error = MADMacReviewedErrorAddingReason(failure, @"verified_delivery_unavailable");
		}
		return NO;
	}
	if (doc.pendingResult != nil || self.refreshQueue.operationCount > 0) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"A refresh is in progress; wait for it to finish and review the new result before exporting.", @"Export refusal when a refresh is still running while the save panel is open."),
				MADMacReviewedExportReasonErrorKey: @"refresh_in_progress" }];
		}
		return NO;
	}
	NSError *sourceContextRefusal = [self verifiedSourceContextRefusalForCapturedSnapshot:self.verifiedSourceContextSnapshot];
	if (sourceContextRefusal != nil) {
		if (error != NULL) *error = sourceContextRefusal;
		return NO;
	}
	RptqStoreContext *context = doc.storeContext;
	if (self.hasVerifiedSnapshot && context != nil) {
		if (context.queryChangeRevision != self.verifiedQueryChangeRevision) {
			if (error != NULL) {
				*error = [NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The query definition changed after this result was refreshed; refresh it before exporting.", @"Export refusal after a query edit made the result stale."),
					MADMacReviewedExportReasonErrorKey: @"query_changed" }];
			}
			return NO;
		}
		if (context.changeRevision != self.verifiedDefinitionRevision) {
			if (error != NULL) {
				*error = [NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The report layout or paper size changed after this result was refreshed; refresh it before exporting.", @"Export refusal after a layout or paper edit made the result stale."),
					MADMacReviewedExportReasonErrorKey: @"definition_changed" }];
			}
			return NO;
		}
	}
	NSDictionary<NSString *, id> *currentParameters = [self currentEffectiveParameterValues] ?: @{};
	NSDictionary<NSString *, id> *verifiedParameters = self.verifiedParameterValues ?: @{};
	if (![currentParameters isEqualToDictionary:verifiedParameters]) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The report parameters changed after this result was refreshed; refresh it before exporting.", @"Export refusal when runtime parameter bindings differ from the reviewed result."),
				MADMacReviewedExportReasonErrorKey: @"parameters_changed" }];
		}
		return NO;
	}
	if (self.verifiedSourceDigest.length > 0 && self.fileURL != nil) {
		NSString *currentDigest = precomputedDigest;
		if (currentDigest == nil) currentDigest = MADMacDocumentDigest(self.fileURL);
		if (currentDigest == nil || ![currentDigest isEqualToString:self.verifiedSourceDigest]) {
			if (error != NULL) {
				*error = [NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The document on disk changed after this result was refreshed; refresh it before exporting.", @"Export refusal after the saved document changed."),
					MADMacReviewedExportReasonErrorKey: @"document_bytes_changed" }];
			}
			return NO;
		}
	}
	if (self.verifiedPublicationId.length > 0 &&
		![self.verifiedPublicationId isEqualToString:delivery.publicationId]) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADMacDocument" code: 24 userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The verified result is no longer available. Reopen the report before exporting.",
					@"Export refusal when a provisioned verified result was retired by refresh, save, edit or close."),
				MADMacReviewedExportReasonErrorKey: @"publication_changed" }];
		}
		return NO;
	}
	NSString *queryIdentifier = [MADVerifiedResultDelivery queryIdentifierForQuery:node document:doc];
	if (![delivery hasEntryForQueryIdentifier:queryIdentifier]) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADMacDocument" code: 24 userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The selected query is not part of the verified result.", @"Export refusal when the selected query has no entry in the verified publication."),
				MADMacReviewedExportReasonErrorKey: @"query_not_in_publication" }];
		}
		return NO;
	}
	return YES;
}

static void MADMacDiscardOwnedStagingFile(MADFileSystemOwnedFile *file) {
	if (file == nil) return;
	NSError *cleanupError = nil;
	if (![file removeOwnedFileWithError:&cleanupError] && cleanupError != nil) {
		os_log_error(OS_LOG_DEFAULT, "The verified export staging file was preserved: %@", cleanupError.localizedDescription);
	}
	[file close];
}

static BOOL MADMacReplaceStagedExportFile(MADFileSystemOwnedFile *stagedFile, NSURL *destinationURL, NSError **error) {
	if (stagedFile == nil || destinationURL.path.length == 0) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The exported file could not replace the destination.", @"Export error when the staged verified output could not be moved into place.") }];
		}
		return NO;
	}
	NSError *publishError = nil;
	if (![stagedFile publishReplacingPath:destinationURL.path error:&publishError]) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The exported file could not replace the destination.", @"Export error when the staged verified output could not be moved into place."),
				NSLocalizedFailureReasonErrorKey: publishError.localizedDescription ?: @"unknown error" }];
		}
		return NO;
	}
	return YES;
}

- (nullable NSError *)verifiedExportFormatRefusalForClass:(Class)exporterClass format:(NSString *)format {
	if (exporterClass == Nil) {
		return [NSError errorWithDomain:@"MADMacDocument"
								   code:5
							   userInfo:@{ NSLocalizedDescriptionKey: [[NSString alloc] initWithFormat:NSLocalizedString(@"Unknown export format '%@'.", @"Error: the export format identifier is not registered. %@ is the identifier."), format] }];
	}
	if (![exporterClass isAvailable]) {
		return [NSError errorWithDomain:@"MADMacDocument"
								   code:6
							   userInfo:@{ NSLocalizedDescriptionKey: [exporterClass unavailableReason] ?: NSLocalizedString(@"Exporter unavailable.", @"Error: the chosen export format is not available on this system.") }];
	}
	BOOL supportsVerified = [exporterClass respondsToSelector:@selector(supportsVerifiedDataExport)] &&
		[exporterClass supportsVerifiedDataExport];
	BOOL implementsSourceExport = [exporterClass instancesRespondToSelector:
		@selector(exportDocument:query:exportSource:toURL:options:error:)];
	if (!supportsVerified || !implementsSourceExport) {
		return [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
			NSLocalizedDescriptionKey: NSLocalizedString(@"This format cannot export a verified result. Verified export supports data formats only.",
				@"Export refusal when the selected exporter cannot consume an engine-owned verified result source.") }];
	}
	return nil;
}

- (BOOL)exportVerifiedQuery:(nullable RptqQuery *)query
					 format:(NSString *)format
					  toURL:(NSURL *)url
					options:(MADReportExportOptions)options
			   cancellation:(nullable MADReportExportCancellation *)cancellation
					  error:(NSError * _Nullable __autoreleasing *)error {
	NSError *resolveError = nil;
	MADMacVerifiedReviewSelection *selection = nil;
	MADDataResult *ordinaryResult = nil;
	RptqQuery *node = query ?: self.selectedQuery;
	if (![self readReviewedSelectionForQuery:node
									   owner:nil
						   verifiedSelection:&selection
							  ordinaryResult:&ordinaryResult
									   error:&resolveError]) {
		if (error != NULL) *error = resolveError;
		return NO;
	}
	if (selection == nil) {
		if (error != NULL) *error = [self reviewedExportRefusalWithCode:24 reason:@"verified_delivery_unavailable"
			message:NSLocalizedString(@"The verified result is no longer available. Reopen the report before exporting.",
				@"Export refusal when a provisioned verified result was retired by refresh, save, edit or close.") underlying:nil];
		return NO;
	}
	MADVerifiedResultDelivery *delivery = self.verifiedDelivery;
	MADHeadlessDocument *doc = _headlessDocument;
	if (delivery == nil || doc == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The saved result could not be verified for this report. Refresh the report before exporting.",
					@"Export refusal when a cached or prior result fails publication verification. Refreshing is the recovery action.") }];
		}
		return NO;
	}
	if (![self isVerifiedSelectionCurrentForQuery:node error:&resolveError]) {
		if (error != NULL) *error = resolveError;
		return NO;
	}
	Class exporterClassObj = (Class)[MADReportExporterRegistry exporterClassForFormat:format];
	NSError *formatRefusal = [self verifiedExportFormatRefusalForClass:exporterClassObj format:format];
	if (formatRefusal != nil) {
		if (error != NULL) *error = formatRefusal;
		return NO;
	}
	NSURL *documentURL = self.fileURL ?: doc.fileURL;
	if (documentURL == nil ||
		![delivery bindToDocumentAtURL:documentURL
							  document:doc
			 normalizedParameterValues:[self currentEffectiveParameterValues]
								 error:&resolveError]) {
		if (error != NULL) *error = [self verifiedExportErrorWithCode:24 underlying:resolveError];
		return NO;
	}
	NSString *queryIdentifier = [MADVerifiedResultDelivery queryIdentifierForQuery:node document:doc];
	if (![delivery hasEntryForQueryIdentifier:queryIdentifier]) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The selected query is not part of the verified result.", @"Export refusal when the selected query has no entry in the verified publication.") }];
		}
		return NO;
	}
	MADVerifiedResultView *view = [delivery consumeViewForQueryIdentifier:queryIdentifier
															 freshContent:YES
																	error:&resolveError];
	if (view == nil || !view.mayConsumeRows || view.failureError != nil || view.cancelled ||
		view.rawObservation == nil) {
		if (error != NULL) *error = [self verifiedExportErrorWithCode:24 underlying:view.failureError ?: resolveError];
		return NO;
	}
	return [self exportVerifiedQuery:node
							  format:format
							   toURL:url
							 options:options
						 consumeView:view
						cancellation:cancellation
							   error:error];
}

- (BOOL)exportVerifiedQuery:(nullable RptqQuery *)query
					 format:(NSString *)format
					  toURL:(NSURL *)url
					options:(MADReportExportOptions)options
				consumeView:(MADVerifiedResultView *)consumeView
			   cancellation:(nullable MADReportExportCancellation *)cancellation
					  error:(NSError * _Nullable __autoreleasing *)error {
	return [self exportVerifiedQuery:query
							  review:nil
							  format:format
							   toURL:url
							 options:options
						 consumeView:consumeView
						cancellation:cancellation
							   error:error];
}

- (BOOL)exportVerifiedQuery:(nullable RptqQuery *)query
					 review:(nullable MADMacReviewedExport *)review
					 format:(NSString *)format
					  toURL:(NSURL *)url
					options:(MADReportExportOptions)options
				consumeView:(MADVerifiedResultView *)consumeView
			   cancellation:(nullable MADReportExportCancellation *)cancellation
					  error:(NSError * _Nullable __autoreleasing *)error {
	NSError *resolveError = nil;
	if (review != nil) {
		resolveError = [self refusalForReviewedExport:review owner:review.owner];
		if (resolveError != nil) {
			if (error != NULL) *error = resolveError;
			return NO;
		}
	} else if (![self resolveVerifiedDeliveryIfProvisionedWithError:&resolveError]) {
		if (error != NULL) *error = resolveError;
		return NO;
	}
	MADVerifiedResultDelivery *delivery = self.verifiedDelivery;
	MADHeadlessDocument *doc = _headlessDocument;
	if (delivery == nil || doc == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The saved result could not be verified for this report. Refresh the report before exporting.",
					@"Export refusal when a cached or prior result fails publication verification. Refreshing is the recovery action.") }];
		}
		return NO;
	}
	RptqQuery *node = review != nil ? review.query : (query ?: self.selectedQuery);
	if (review != nil) {
		if (review.selectionKind != MADMacReviewedExportSelectionKindVerified || node == nil ||
			delivery != review.verifiedDelivery) {
			if (error != NULL) *error = [self reviewedExportRefusalWithCode:24 reason:@"verified_delivery_changed"
				message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
					@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil];
			return NO;
		}
	} else {
		NSError *selectionRefusal = [self selectionIdentityRefusalForQuery:node
																	 owner:nil
																 selection:[self reviewedVerifiedSelectionSnapshot]
															 requireOwner:NO];
		if (selectionRefusal != nil) {
			if (error != NULL) *error = selectionRefusal;
			return NO;
		}
		if (![self isVerifiedSelectionCurrentForQuery:node error:&resolveError]) {
			if (error != NULL) *error = resolveError;
			return NO;
		}
	}
	Class exporterClassObj = (Class)[MADReportExporterRegistry exporterClassForFormat:format];
	NSError *formatRefusal = [self verifiedExportFormatRefusalForClass:exporterClassObj format:format];
	if (formatRefusal != nil) {
		if (error != NULL) *error = formatRefusal;
		return NO;
	}
	if (consumeView == nil || consumeView.operation != MADVerifiedResultOperationConsumeRows ||
		!consumeView.mayConsumeRows || consumeView.failureError != nil || consumeView.cancelled ||
		consumeView.rawObservation == nil) {
		if (error != NULL) *error = [self verifiedExportErrorWithCode:24 underlying:consumeView.failureError];
		return NO;
	}
	NSURL *documentURL = self.fileURL ?: doc.fileURL;
	if (documentURL == nil ||
		![delivery bindToDocumentAtURL:documentURL
							  document:doc
			 normalizedParameterValues:[self currentEffectiveParameterValues]
								 error:&resolveError]) {
		if (error != NULL) *error = [self verifiedExportErrorWithCode:24 underlying:resolveError];
		return NO;
	}
	NSString *queryIdentifier = [MADVerifiedResultDelivery queryIdentifierForQuery:node document:doc];
	if (![queryIdentifier isEqualToString:consumeView.queryIdentifier] ||
		![delivery hasEntryForQueryIdentifier:queryIdentifier] ||
		(review != nil && ![queryIdentifier isEqualToString:review.queryIdentifier])) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The selected query is not part of the verified result.", @"Export refusal when the selected query has no entry in the verified publication."),
				MADMacReviewedExportReasonErrorKey: @"query_not_in_publication" }];
		}
		return NO;
	}
	NSString *verifiedGeneration = [delivery generationForQueryIdentifier:queryIdentifier];
	if (verifiedGeneration.length == 0 || ![verifiedGeneration isEqualToString:consumeView.generation] ||
		(review != nil && ![verifiedGeneration isEqualToString:(review.verifiedGeneration ?: @"")])) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
					@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed."),
				MADMacReviewedExportReasonErrorKey: @"generation_changed" }];
		}
		return NO;
	}
	if (url == nil || !url.isFileURL || url.path.length == 0) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The exported file could not replace the destination.", @"Export error when the staged verified output could not be moved into place.") }];
		}
		return NO;
	}
	if (self.fileURL != nil && MADMacDocumentURLsAreSameFile(url, self.fileURL)) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The export destination cannot be the report document itself.", @"Export error when the destination is the open document.") }];
		}
		return NO;
	}
	MADReportExportSource *source = [delivery newExportSourceForQueryIdentifier:queryIdentifier
																	   document:doc
																		  query:([self queryIsReportRoot:node] ? nil : node)
																	consumeView:consumeView
																		  error:&resolveError];
	if (source == nil) {
		if (error != NULL) *error = [self verifiedExportErrorWithCode:24 underlying:resolveError];
		return NO;
	}
	NSURL *destinationDirectory = url.URLByDeletingLastPathComponent;
	if (destinationDirectory == nil) {
		[source.fallbackTable closeConnections];
		if (error != NULL) {
			*error = [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The exported file could not replace the destination.", @"Export error when the staged verified output could not be moved into place.") }];
		}
		return NO;
	}
	NSError *directoryError = nil;
	if (![[NSFileManager defaultManager] createDirectoryAtURL:destinationDirectory
									withIntermediateDirectories:YES
													 attributes:nil
														  error:&directoryError]) {
		[source.fallbackTable closeConnections];
		if (error != NULL) *error = directoryError;
		return NO;
	}
	MADFileSystemOwnedFile *stagedFile = MADPublicationReserveExportStagingFileInDirectory(destinationDirectory, NULL);
	NSURL *stagedURL = stagedFile != nil ? [NSURL fileURLWithPath:stagedFile.path isDirectory:NO] : nil;
	if (stagedFile == nil || stagedURL == nil) {
		[source.fallbackTable closeConnections];
		if (error != NULL) {
			*error = [NSError errorWithDomain:@"MADMacDocument" code:24 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The exported file could not be staged.", @"Export error when a staging file for the verified export could not be named.") }];
		}
		return NO;
	}
	BOOL exported = NO;
	// The exporter replaces this reserved staging pathname through its own
	// rename; retain the reservation identity instead of an open handle.
	[stagedFile releaseHandlePreservingOwnership];
	if (cancellation != nil) [MADReportExportCancellation pushCurrentCancellation:cancellation];
	@try {
		id<MADReportExporting> exporter = [[exporterClassObj alloc] init];
		NSError *exportError = nil;
		BOOL wrote = [exporter exportDocument:doc
										query:([self queryIsReportRoot:node] ? nil : node)
								 exportSource:source
										toURL:stagedURL
									  options:options
										error:&exportError];
		NSError *failure = nil;
		if (!wrote) {
			failure = [self verifiedExportErrorWithCode:24 underlying:exportError];
		} else {
			// The exporter replaced the reserved empty staging object with the
			// completed output.  Release the reservation handle without
			// deleting, then adopt the produced regular file before any
			// cancellation, validation or publication decision.
			[stagedFile close];
			stagedFile = nil;
			NSError *adoptError = nil;
			stagedFile = [MADFileSystemOwnedFile openExistingRegularFileAtPath:stagedURL.path error:&adoptError];
			if (stagedFile == nil) {
				failure = [self verifiedExportErrorWithCode:24 underlying:adoptError];
			}
		}
		if (failure != nil) {
			// handled below
		} else if ([MADReportExportCancellation isCurrentCancelled]) {
			failure = [MADReportExportCancellation currentCancellationError] ?:
				(cancellation != nil ? [cancellation cancelledError] : nil);
			if (failure == nil) failure = [self verifiedExportErrorWithCode:24 underlying:nil];
		} else {
			// Test-only coordination point (no-op in production) immediately
			// before the final identity validation and destination replacement.
			MADVerifiedRowAccessRunTestInterlock(@"mac_verified_export_before_final_validation");
			if ([MADReportExportCancellation isCurrentCancelled]) {
				failure = [MADReportExportCancellation currentCancellationError] ?:
					(cancellation != nil ? [cancellation cancelledError] : nil);
				if (failure == nil) failure = [self verifiedExportErrorWithCode:24 underlying:nil];
			} else {
				NSError *finalError = nil;
				if (review != nil) {
					finalError = [self refusalForReviewedExport:review owner:review.owner];
					if (finalError == nil && delivery != review.verifiedDelivery) {
						finalError = [self reviewedExportRefusalWithCode:24 reason:@"verified_delivery_changed"
							message:NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.",
								@"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") underlying:nil];
					}
					if (finalError != nil) failure = finalError;
				}
				if (failure == nil && review == nil) {
					NSError *selectionRefusal = [self selectionIdentityRefusalForQuery:node
																				 owner:nil
																			 selection:[self reviewedVerifiedSelectionSnapshot]
																		 requireOwner:NO];
					if (selectionRefusal != nil) {
						failure = selectionRefusal;
					} else if (![self isVerifiedSelectionCurrentForQuery:node error:&finalError]) {
						failure = finalError;
					}
				}
				if (failure == nil &&
					![delivery bindToDocumentAtURL:documentURL
										  document:doc
						 normalizedParameterValues:[self currentEffectiveParameterValues]
											  error:&finalError]) {
					failure = [self verifiedExportErrorWithCode:24 underlying:finalError];
				} else if (failure == nil && ![delivery revalidateView:consumeView error:&finalError]) {
					failure = [self verifiedExportErrorWithCode:24 underlying:finalError];
				} else if (failure == nil && review != nil) {
					NSError *lateReview = [self refusalForReviewedExport:review owner:review.owner];
					if (lateReview != nil) failure = lateReview;
				}
				if (failure == nil && [MADReportExportCancellation isCurrentCancelled]) {
					failure = [MADReportExportCancellation currentCancellationError] ?:
						(cancellation != nil ? [cancellation cancelledError] : nil);
					if (failure == nil) failure = [self verifiedExportErrorWithCode:24 underlying:nil];
				}
				if (failure == nil && !MADMacReplaceStagedExportFile(stagedFile, url, &finalError)) {
					failure = finalError;
				}
			}
		}
		if (failure != nil) {
			MADMacDiscardOwnedStagingFile(stagedFile);
			stagedFile = nil;
			stagedURL = nil;
			if (error != NULL) *error = failure;
		} else {
			[stagedFile close];
			stagedFile = nil;
			stagedURL = nil;
			exported = YES;
		}
	} @finally {
		if (stagedFile != nil) {
			MADMacDiscardOwnedStagingFile(stagedFile);
			stagedFile = nil;
		}
		if (cancellation != nil) [MADReportExportCancellation popCurrentCancellation];
		[source.fallbackTable closeConnections];
	}
	return exported;
}

#pragma mark - Recovery

static NSString *MADMacDocumentDigest(NSURL *url) {
	NSData *data = url != nil ? [NSData dataWithContentsOfURL: url options: 0 error: NULL] : nil;
	return data != nil ? [MADSHA256 hexStringForDigest: [MADSHA256 digestOfData: data]] : nil;
}

static NSString *MADMacReviewedStandardPath(NSURL *url) {
	if (url == nil) return nil;
	NSURL *standard = [url URLByStandardizingPath];
	return standard.path ?: url.path;
}

static BOOL MADMacDocumentURLsAreSameFile(NSURL *left, NSURL *right) {
	if (left == nil || right == nil) return NO;
	NSDictionary *leftAttributes = [[NSFileManager defaultManager] attributesOfItemAtPath: left.path error: NULL];
	NSDictionary *rightAttributes = [[NSFileManager defaultManager] attributesOfItemAtPath: right.path error: NULL];
	return leftAttributes != nil && rightAttributes != nil &&
		[leftAttributes[NSFileSystemFileNumber] isEqual: rightAttributes[NSFileSystemFileNumber]] &&
		[leftAttributes[NSFileSystemNumber] isEqual: rightAttributes[NSFileSystemNumber]];
}

- (void)beginRecoverySession {
	[self beginRecoverySessionForURL: self.fileURL];
}

- (void)beginRecoverySessionForURL:(nullable NSURL *)url {
	if (_headlessDocument == nil) return;
	if (self.recoveryStore == nil) self.recoveryStore = [MADDocumentRecoveryStore defaultStore];
	MADDocumentRecoveryStore *store = self.recoveryStore;
	MADRecoverySession *previous = self.recoverySession;
	NSString *name = url.lastPathComponent.stringByDeletingPathExtension;
	if (name.length == 0) name = NSLocalizedString(@"Untitled", @"An unnamed report.");
	NSString *digest = url != nil ? (self.sourceDigestAtOpen ?: MADMacDocumentDigest(url)) : nil;
	MADRecoverySession *session = [store beginSessionForDocumentURL: url
															   name: name
														 baseDigest: digest
															  error: NULL];
	if (session == nil) {
		self.recoveryError = [NSError errorWithDomain: MADDocumentRecoveryErrorDomain
												 code: MADDocumentRecoveryErrorWriteFailed
											 userInfo: @{ NSLocalizedDescriptionKey:
															 NSLocalizedString(@"The recovery session could not be opened.",
																				@"Error: recovery storage is unavailable.") }];
		return;
	}
	self.recoverySession = session;
	self.lastCheckpointRevision = self.managedObjectContext.changeRevision;
	self.lastMutatedAt = nil;
	self.dirtySince = nil;
	self.recoveryError = nil;
	// The new session exists before the old one is retired, so a failed begin
	// never removes the only recoverable copy of the unsaved work.
	if (previous != nil && ![previous.sessionID isEqualToString: session.sessionID]) {
		[store discardSession: previous error: NULL];
	}
	if (self.managedObjectContext.hasChanges) [self scheduleRecoveryCheckpoint];
	[self updateWindowRepresentations];
}

- (void)scheduleRecoveryCheckpoint {
	if (self.recoverySession == nil) [self beginRecoverySession];
	NSDate *now = [NSDate date];
	self.lastMutatedAt = now;
	if (self.dirtySince == nil) self.dirtySince = now;
	// One repeating timer covers both policies: five seconds without an edit,
	// or sixty seconds of continuous editing since the last checkpoint.  It is
	// not restarted per edit, or continuous work would never reach the second.
	if (self.recoveryTimer != nil) return;
	self.recoveryTimer = [NSTimer scheduledTimerWithTimeInterval: 5.0
														  target: self
														selector: @selector(recoveryTimerFired:)
														userInfo: nil
														 repeats: YES];
}

- (void)recoveryTimerFired:(NSTimer *)timer {
	RptqStoreContext *context = self.managedObjectContext;
	if (context == nil) {
		[timer invalidate];
		self.recoveryTimer = nil;
		self.dirtySince = nil;
		return;
	}
	NSUInteger revision = context.changeRevision;
	BOOL covered = self.recoverySession.checkpointURL != nil &&
		revision == self.lastCheckpointRevision;
	if (covered) {
		// The checkpoint already holds this revision.  Refresh the lease so an
		// idle editor is not mistaken for an abandoned one, then stop the timer;
		// the next mutation restarts it.
		if (self.recoverySession != nil) {
			[self.recoveryStore touchSession: self.recoverySession error: NULL];
		}
		[timer invalidate];
		self.recoveryTimer = nil;
		self.dirtySince = nil;
		[self considerAutomaticSave];
		return;
	}
	NSDate *now = [NSDate date];
	NSTimeInterval idle = now.timeIntervalSince1970 - self.lastMutatedAt.timeIntervalSince1970;
	NSTimeInterval dirtyFor = now.timeIntervalSince1970 - self.dirtySince.timeIntervalSince1970;
	if (idle >= 5.0 || dirtyFor >= 60.0) {
		[self writeRecoveryCheckpoint: NULL];
		self.lastMutatedAt = now;
		self.dirtySince = now;
	}
}

- (BOOL)writeRecoveryCheckpoint:(NSError **)error {
	if (self.recoverySession == nil) [self beginRecoverySession];
	if (self.recoverySession == nil || _headlessDocument == nil) {
		if (error) *error = [NSError errorWithDomain: MADDocumentRecoveryErrorDomain
												code: MADDocumentRecoveryErrorInvalidSession
											userInfo: @{ NSLocalizedDescriptionKey:
															 NSLocalizedString(@"No recovery session is open.",
																@"Error: a recovery checkpoint was requested with no session.") }];
		return NO;
	}
	RptqStoreContext *context = self.managedObjectContext;
	NSUInteger revision = context.changeRevision;
	if (self.recoverySession.checkpointURL != nil &&
		revision == self.lastCheckpointRevision) {
		[self.recoveryStore touchSession: self.recoverySession error: NULL];
		return YES;
	}
	// A clean document that has never been edited has no unsaved work to keep.
	if (self.recoverySession.checkpointURL == nil && revision == self.lastCheckpointRevision &&
		!context.hasChanges && !self.isDocumentEdited) {
		return YES;
	}
	if (self.checkpointInFlight) return YES;
	self.checkpointInFlight = YES;
	NSError *checkpointError = nil;
	BOOL ok = [self.recoveryStore checkpointDocument: (id<MADRecoveryWritableDocument>)_headlessDocument
											 session: self.recoverySession
											revision: (NSInteger)revision
											   dirty: self.isDocumentEdited || context.hasChanges
											   error: &checkpointError];
	self.checkpointInFlight = NO;
	if (ok) {
		self.lastCheckpointRevision = revision;
		self.recoveryError = nil;
		[self updateWindowRepresentations];
		[self considerAutomaticSave];
		return YES;
	}
	self.recoveryError = checkpointError;
	// A live foreign owner is not a transient write failure; retrying would
	// fight the other editor.  Other failures keep the timer alive and retry.
	if (checkpointError.code == MADDocumentRecoveryErrorConflict) {
		[self.recoveryTimer invalidate];
		self.recoveryTimer = nil;
	}
	[self updateWindowRepresentations];
	if (error) *error = checkpointError;
	return NO;
}

- (BOOL)checkpointRecoveryNow:(NSError **)error {
	return [self writeRecoveryCheckpoint: error];
}

- (void)discardRecoverySession {
	[self.recoveryTimer invalidate];
	self.recoveryTimer = nil;
	if (self.recoverySession != nil && self.recoveryStore != nil) {
		[self.recoveryStore discardSession: self.recoverySession error: NULL];
	}
	self.recoverySession = nil;
	self.lastMutatedAt = nil;
	self.dirtySince = nil;
}

- (BOOL)adoptRecoveredSession:(MADRecoverySession *)session
						store:(MADDocumentRecoveryStore *)store
						error:(NSError **)error {
	MADRecoverySession *working = [store beginRecoveredSessionFromSession: session
																	name: session.displayName
																   error: error];
	if (working == nil) return NO;
	if (self.recoverySession != nil &&
		![self.recoverySession.sessionID isEqualToString: working.sessionID]) {
		[self.recoveryStore discardSession: self.recoverySession error: NULL];
	}
	self.recoveryStore = store;
	self.recoverySession = working;
	// The checkpoint is the unsaved working copy of the saved document, not a new
	// document that lives in the recovery directory.  A later save must write the
	// original (or prompt Save As for an untitled session), never overwrite and
	// then delete its own checkpoint.
	self.fileURL = working.sourceURL;
	self.sourceDigestAtOpen = working.baseDigest;
	self.recoveredWorkingCopy = YES;
	self.automaticSavePaused = NO;
	if (self.verifiedDelivery != nil || self.verifiedDeliveryError != nil) {
		[self retireVerifiedDeliveryWithReason:nil closeOnly:NO];
	}
	[self clearReviewedSnapshot];
	[_headlessDocument adoptWorkingSourceURL: working.sourceURL];
	[self removeOwnedSessionCacheDirectory];
	[self.managedObjectContext markAllLoadedObjectsChanged];
	[self updateChangeCount: NSChangeDone];
	// The claimed checkpoint already contains the recovered state; further
	// checkpoints wait for the next edit.
	self.lastCheckpointRevision = self.managedObjectContext.changeRevision;
	self.lastMutatedAt = [NSDate date];
	self.dirtySince = [NSDate date];
	self.recoveryError = nil;
	[self scheduleRecoveryCheckpoint];
	[self updateWindowRepresentations];
	return YES;
}

- (void)applicationWillSleep:(NSNotification *)__unused notification {
	if (self.recoverySession != nil &&
		self.managedObjectContext.changeRevision != self.lastCheckpointRevision) {
		[self writeRecoveryCheckpoint: NULL];
	}
}

- (void)applicationDidResignActive:(NSNotification *)__unused notification {
	if (self.recoverySession != nil &&
		self.managedObjectContext.changeRevision != self.lastCheckpointRevision) {
		[self writeRecoveryCheckpoint: NULL];
	}
}

- (void)beginSuppressingAutomaticSave {
	self.automaticSaveSuppressionCount += 1;
}

- (void)endSuppressingAutomaticSave {
	if (self.automaticSaveSuppressionCount > 0) self.automaticSaveSuppressionCount -= 1;
	if (self.automaticSaveSuppressionCount == 0) [self scheduleAutomaticSaveReconsideration];
}

- (void)finishAutomaticSaveRequestWithError:(nullable NSError *)error {
	if (!self.automaticSaveRequested) return;
	self.automaticSaveRequested = NO;
	if (error != nil) {
		self.automaticSavePaused = YES;
		MADLogError("automatic save failed code=%ld", (long)error.code);
		return;
	}
	RptqStoreContext *context = self.managedObjectContext;
	BOOL stillDirty = self.isDocumentEdited ||
		(context != nil && context.changeRevision != self.automaticSaveRevisionBefore);
	if (stillDirty) {
		// An edit arrived while the bytes were written.  Keep it dirty and let the
		// next recovery idle interval retry; never mark the newer edit clean.
		[self scheduleRecoveryCheckpoint];
		MADLogInfo("automatic save committed with a newer edit pending");
	} else {
		MADLogInfo("automatic save committed");
	}
}

- (void)considerAutomaticSave {
	if (![[NSUserDefaults standardUserDefaults] boolForKey: MADMacDocumentAutomaticSavePreferenceKey]) return;
	if (self.automaticSavePaused || self.recoveredWorkingCopy || self.closing) return;
	if (self.fileURL == nil || !self.isDocumentEdited) return;
	if (self.saveInProgress) return;
	if (self.activeRefreshGeneration != 0 || self.refreshQueue.operationCount > 0) return;
	if (self.automaticSaveSuppressionCount > 0) return;
	NSString *current = MADMacDocumentDigest(self.fileURL);
	if (self.sourceDigestAtOpen.length > 0 &&
		(current == nil || ![current isEqualToString: self.sourceDigestAtOpen])) {
		// The file changed underneath the session.  Automatic saving must pause
		// and leave the choice to the user; it never overwrites an external edit.
		self.automaticSavePaused = YES;
		self.recoveryError = [NSError errorWithDomain: @"MADMacDocument"
												 code: 17
											 userInfo: @{ NSLocalizedDescriptionKey:
															 NSLocalizedString(@"The report changed on disk. Automatic saving is paused; save a copy or reopen the report.",
																				@"Error: an automatic save found the document changed by another application.") }];
		[self updateWindowRepresentations];
		return;
	}
	if (![[NSFileManager defaultManager] isWritableFileAtPath: self.fileURL.path]) {
		self.automaticSavePaused = YES;
		return;
	}
	RptqStoreContext *context = self.managedObjectContext;
	self.automaticSaveRevisionBefore = context != nil ? context.changeRevision : 0;
	self.automaticSaveRequested = YES;
	MADLogDebug("automatic save attempt revision=%lu", (unsigned long)self.automaticSaveRevisionBefore);
	// The save path discards the recovery session only after writeToURL succeeds.
	[self saveDocument: nil];
	if (self.automaticSaveRequested && !self.saveInProgress) {
		self.automaticSaveRequested = NO;
		if (self.isDocumentEdited) self.automaticSavePaused = YES;
	}
}

- (void)close {
	self.closing = YES;
	self.automaticSaveRequested = NO;
	self.automaticSaveSuppressionCount = 0;
	[self retireVerifiedDeliveryWithReason:nil closeOnly:YES];
	self.verifiedDeliveryClosed = YES;
	[self invalidateRefreshForDocumentChange];
	[self discardRecoverySession];
	[super close];
	[self removeOwnedSessionCacheDirectory];
}

@end
