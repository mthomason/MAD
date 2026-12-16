//
//  MADMacDocument.m
//  MAD Designer (macOS)
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADMacDocument.h"
#import <os/log.h>
#import <MAD/MADDocumentRecoveryStore.h>
#import <MAD/MADQLDocumentPersistence.h>
#import <MAD/MADQLDocumentAuthoring.h>
#import <MAD/MADQLDocumentRefresh.h>
#import <MAD/MADStore.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabaseCredentals.h>
#import <MADFoundation/MADSHA256.h>
#import "MADMacWindowController.h"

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

NSNotificationName const MADMacDocumentDidMutateNotification = @"MADMacDocumentDidMutateNotification";
NSNotificationName const MADMacDocumentDidRefreshNotification = @"MADMacDocumentDidRefreshNotification";
NSNotificationName const MADMacDocumentDidSelectQueryNotification = @"MADMacDocumentDidSelectQueryNotification";
NSString * const MADMacDocumentAutomaticSavePreferenceKey = @"MADMacAutomaticSaveNamedDocuments";
NSString * const MADMacDocumentRefreshGenerationKey = @"MADMacDocumentRefreshGeneration";
NSString * const MADMacDocumentRefreshErrorKey = @"MADMacDocumentRefreshError";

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

@interface MADMacDocument () {
	RptqQuery *_selectedQuery;
	NSUInteger _selectionVersion;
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
@property (nonatomic, copy, nullable) NSString *refreshSourceDigest;
@property (nonatomic) NSUInteger refreshGeneration;
@property (nonatomic) NSUInteger activeRefreshGeneration;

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

@implementation MADMacDocument

- (instancetype)init {
	if (self = [super init]) {
		_designerLayout = [[MADDesignerLayout alloc] init];
		_designerLayout.delegate = self;
		_refreshQueue = [[MADOperationQueue alloc] init];
		_refreshQueue.maxConcurrentOperationCount = 1;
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
}

+ (BOOL)autosavesInPlace {
	return NO;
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
	[query ensureStructuralSectionsInContext:context];
	if (query.hasLayoutSections.count == before) return;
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
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *directory = [shared URLByAppendingPathComponent:@"mac-designer" isDirectory:YES];
	NSError *createError = nil;
	if ([fileManager createDirectoryAtURL:directory withIntermediateDirectories:YES attributes:nil error:&createError]) {
		return directory;
	}
	// A failed cache subdirectory must never fall back to the shared CLI cache.
	// Use a private directory in the temporary area when the cache root cannot be
	// written; a refresh still fails closed if that cannot be created either.
	NSString *fallbackName = [NSString stringWithFormat:@"mad-mac-designer-%@", NSUUID.UUID.UUIDString];
	NSURL *fallback = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
					   URLByAppendingPathComponent:fallbackName isDirectory:YES];
	NSError *fallbackError = nil;
	if ([fileManager createDirectoryAtURL:fallback withIntermediateDirectories:YES attributes:nil error:&fallbackError]) {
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
	for (NSString *marker in @[@"generation.json", @"publication-format.json"]) {
		if ([nameSet containsObject:marker]) return YES;
	}
	return NO;
}

- (BOOL)configureIsolatedCacheForDocument:(MADHeadlessDocument *)document error:(NSError **)error {
	if (document == nil) return YES;
	// Preserve a result that was already materialized (for example a headless
	// document handed to the app after a refresh); the next refresh uses the
	// isolated directory only for fresh publications.
	if (document.refreshed || document.currentResult != nil || document.nodeResults.count > 0) return YES;
	NSError *detectError = nil;
	BOOL hasCLI = MADMacDocumentSharedCacheHasCLIPublication(document, &detectError);
	if (detectError != nil) {
		if (error) *error = detectError;
		return NO;
	}
	if (!hasCLI) return YES;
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
	if (document.sessionCacheDirectory != nil) return YES;
	NSError *detectError = nil;
	BOOL hasCLI = MADMacDocumentSharedCacheHasCLIPublication(document, &detectError);
	if (detectError != nil) {
		if (error) *error = detectError;
		return NO;
	}
	if (!hasCLI) return YES;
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

- (void)adoptHeadlessDocument:(MADHeadlessDocument *)headlessDocument {
	[self invalidateRefreshForDocumentChange];
	_headlessDocument = headlessDocument;
	NSError *cacheError = nil;
	if (![self configureIsolatedCacheForDocument: headlessDocument error:&cacheError]) {
		os_log_error(OS_LOG_DEFAULT, "Could not isolate the AppKit cache for the adopted document: %@",
					 cacheError.localizedDescription ?: @"unknown error");
	}
	_selectedQuery = nil;
	self.hasRefreshSnapshot = NO;
	if (headlessDocument.fileURL != nil) {
		self.fileURL = headlessDocument.fileURL;
		[self noteRecentDocumentURL:headlessDocument.fileURL];
	}
	if (headlessDocument.refreshed &&
		(headlessDocument.currentResult != nil || headlessDocument.nodeResults.count > 0)) {
		[self captureRefreshSnapshotForDocument: headlessDocument];
	}
	[self rebuildSectionsLayout];
	[self updateWindowRepresentations];
	[self beginRecoverySession];
	[[NSNotificationCenter defaultCenter] postNotificationName:@"MADMacDocumentDidReplaceHeadlessNotification"
														object:self];
}

- (BOOL)readFromURL:(NSURL *)url ofType:(NSString *) __unused typeName error:(NSError * __autoreleasing *)outError {
	[self invalidateRefreshForDocumentChange];
	MADHeadlessDocument *doc = [MADHeadlessDocument documentWithContentsOfURL:url error:outError];
	if (doc == nil) {
		return NO;
	}
	_headlessDocument = doc;
	if (![self configureIsolatedCacheForDocument: doc error:outError]) {
		_headlessDocument = nil;
		return NO;
	}
	_selectedQuery = nil;
	self.hasRefreshSnapshot = NO;
	self.sourceDigestAtOpen = MADMacDocumentDigest(url);
	self.recoveredWorkingCopy = NO;
	self.automaticSavePaused = NO;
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

- (BOOL)writeToURL:(NSURL *)url
			ofType:(NSString *) __unused typeName
  forSaveOperation:(NSSaveOperationType) __unused saveOperation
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
	// Writing the file the session was opened from must not discard an edit made
	// by another process.  File identity (inode or file number), not spelling,
	// decides whether this is the source.
	BOOL writingSource = self.fileURL != nil &&
		([url.path.stringByStandardizingPath isEqualToString: self.fileURL.path.stringByStandardizingPath] ||
		 MADMacDocumentURLsAreSameFile(url, self.fileURL));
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
	[_headlessDocument invalidateQueryAndModelCaches];
	BOOL wrote = [_headlessDocument writeToURL:url reproducible:NO error:outError];
	if (wrote) {
		[self noteRecentDocumentURL:url];
		NSString *savedDigest = MADMacDocumentDigest(url);
		self.sourceDigestAtOpen = savedDigest;
		self.recoveredWorkingCopy = NO;
		self.automaticSavePaused = NO;
		// Rebind the headless store/cache identity to the destination, including a
		// recovered working copy that had no original URL yet.  A same-path save is
		// a no-op in -adoptWorkingSourceURL:.
		[self.headlessDocument adoptWorkingSourceURL: url];
		NSError *isolateError = nil;
		if (![self configureIsolatedCacheForDocument: self.headlessDocument error:&isolateError]) {
			// The save itself succeeded (the bytes are on disk).  Leave the cache
			// unisolated so the next refresh fails closed rather than overwriting a
			// shared CLI publication.
			os_log_error(OS_LOG_DEFAULT, "Saved %@ but could not isolate the AppKit cache: %@",
						 url.lastPathComponent, isolateError.localizedDescription ?: @"unknown error");
		}
		if (self.hasRefreshSnapshot) {
			self.refreshSourceDigest = savedDigest;
		}
		// The explicit save owns the new bytes; the session covering the
		// unsaved work is retired only after a clean session for the destination
		// exists.  A Save As must bind the checkpoint to the file it wrote, not
		// to the old fileURL.
		[self beginRecoverySessionForURL:url];
	}
	return wrote;
}

#pragma mark - Rename & Recent Documents

- (void)noteRecentDocumentURL:(nullable NSURL *)url {
	if (url == nil || !url.isFileURL) return;
	NSURL *recentURL = url;
	[[NSDocumentController sharedDocumentController] noteNewRecentDocumentURL:recentURL];
}

/// Keeps the window title bar and its proxy icon in step with the document's file URL.
- (void)updateWindowRepresentations {
	NSURL * _Nullable url = self.fileURL;
	NSString *title = self.displayName;
	NSString *subtitle = @"";
	if (self.recoveryError != nil) {
		subtitle = [NSString stringWithFormat:
			NSLocalizedString(@"Recovery unavailable: %@", @"Window subtitle when a recovery checkpoint failed. %@ is the error."),
			self.recoveryError.localizedDescription ?: @""];
	} else if (self.recoveredWorkingCopy) {
		subtitle = NSLocalizedString(@"Recovered unsaved work", @"Window subtitle for a working copy adopted from recovery.");
	}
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
	NSString *refreshDigest = self.fileURL != nil ? MADMacDocumentDigest(self.fileURL) : nil;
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
			if (ok) {
				doc.refreshed = YES;
				if (doc.storeContext != nil) {
					strongSelf.refreshQueryChangeRevision = refreshQueryRevision;
					strongSelf.refreshSourceDigest = refreshDigest;
					strongSelf.hasRefreshSnapshot = YES;
				}
			} else {
				doc.refreshed = hadPriorResult ? priorRefreshed : NO;
			}
			NSError *finalError = ok ? nil : refreshError ?: [NSError errorWithDomain: @"MADMacDocument" code: 3 userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"Could not refresh report data. Check the query and database connection settings.", @"Error: the report refresh failed with no more specific reason.") }];
			[strongSelf postRefreshNotificationForGeneration: generation error: finalError];
			if (completion) completion(ok, finalError);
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

	NSError *isolationError = nil;
	if (![self isolateCacheBeforeRefreshForDocument:doc error:&isolationError]) {
		self.activeRefreshGeneration = 0;
		[self postRefreshNotificationForGeneration:generation error:isolationError];
		if (completion) completion(NO, isolationError);
		return;
	}
	[doc invalidateQueryAndModelCaches];
	doc.refreshed = NO;
	NSUInteger refreshQueryRevision = doc.storeContext != nil ? doc.storeContext.queryChangeRevision : 0;
	NSString *refreshDigest = self.fileURL != nil ? MADMacDocumentDigest(self.fileURL) : nil;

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
				if (doc.storeContext != nil) {
					strongSelf.refreshQueryChangeRevision = refreshQueryRevision;
					strongSelf.refreshSourceDigest = refreshDigest;
					strongSelf.hasRefreshSnapshot = YES;
				}
			} else {
				doc.refreshed = hadPriorResult ? priorRefreshed : NO;
			}
			[strongSelf postRefreshNotificationForGeneration:generation error:(ok ? nil : err)];
			if (completion) {
				completion(ok, ok ? nil : err);
			}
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
	if (![self isolateCacheBeforeRefreshForDocument:doc error:&isolationError]) {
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
	NSString *refreshDigest = self.fileURL != nil ? MADMacDocumentDigest(self.fileURL) : nil;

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
				if (doc.storeContext != nil) {
					strongSelf.refreshQueryChangeRevision = refreshQueryRevision;
					strongSelf.refreshSourceDigest = refreshDigest;
					strongSelf.hasRefreshSnapshot = YES;
				}
			} else {
				doc.refreshed = hadPriorResult ? priorRefreshed : NO;
			}
			[strongSelf postRefreshNotificationForGeneration:generation error:(ok ? nil : err)];
			if (completion) {
				completion(ok, ok ? nil : err);
			}
		});
	};

	[_refreshQueue addOperation:refreshOp];
}

- (void)captureRefreshSnapshotForDocument:(MADHeadlessDocument *)document {
	if (document == nil || document.storeContext == nil) {
		self.hasRefreshSnapshot = NO;
		return;
	}
	self.refreshQueryChangeRevision = document.storeContext.queryChangeRevision;
	self.refreshSourceDigest = self.fileURL != nil ? MADMacDocumentDigest(self.fileURL) : nil;
	self.hasRefreshSnapshot = YES;
}

- (BOOL)isResultCurrentForQuery:(nullable RptqQuery *)query
						  error:(NSError * _Nullable __autoreleasing *)error {
	MADHeadlessDocument *doc = self.headlessDocument;
	RptqQuery *node = query ?: self.selectedQuery;
	if (doc == nil || node == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"There is no report result to export.", @"Export refusal when no document or query is selected.") }];
		}
		return NO;
	}
	if (!self.hasRefreshSnapshot) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"This result has no reviewed refresh identity; refresh it before exporting.", @"Export refusal when the result's definition identity is unknown.") }];
		}
		return NO;
	}
	RptqStoreContext *context = doc.storeContext;
	if (context == nil || context.queryChangeRevision != self.refreshQueryChangeRevision) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The query definition changed after this result was refreshed; refresh it before exporting.", @"Export refusal after a query edit made the result stale.") }];
		}
		return NO;
	}
	if (self.refreshSourceDigest.length > 0 && self.fileURL != nil) {
		NSString *current = MADMacDocumentDigest(self.fileURL);
		if (current == nil || ![current isEqualToString: self.refreshSourceDigest]) {
			if (error != NULL) {
				*error = [NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The document on disk changed after this result was refreshed; refresh it before exporting.", @"Export refusal after the saved document changed.") }];
			}
			return NO;
		}
	}
	MADDataResult *result = [self resultForQuery: node];
	if (result == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The selected query has no refreshed result to export.", @"Export refusal when the selected node has no materialized result.") }];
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
				NSLocalizedDescriptionKey: NSLocalizedString(@"There is no report result to export.", @"Export refusal when no document or query is selected.") }];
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
	if (current == nil || reviewedResult == nil || current != reviewedResult ||
		![current.identifier isEqualToString: reviewedResult.identifier]) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADMacDocument" code: 22 userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The result changed while the export panel was open; review the current result before exporting.", @"Export refusal when a refresh or another publisher replaced the reviewed result before the save panel completed.") }];
		}
		return NO;
	}
	return YES;
}

- (BOOL)exportToURL:(NSURL *)url
			 format:(NSString *)format
			  error:(NSError * _Nullable __autoreleasing *)error {
	NSError *freshnessError = nil;
	if (![self isResultCurrentForQuery: self.selectedQuery error: &freshnessError]) {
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
	return [exporter exportDocument:_headlessDocument
							  toURL:url
							options:MADReportExportOptionsNone
							  error:error];
}

#pragma mark - Recovery

static NSString *MADMacDocumentDigest(NSURL *url) {
	NSData *data = url != nil ? [NSData dataWithContentsOfURL: url options: 0 error: NULL] : nil;
	return data != nil ? [MADSHA256 hexStringForDigest: [MADSHA256 digestOfData: data]] : nil;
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
	[_headlessDocument adoptWorkingSourceURL: working.sourceURL];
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

- (void)considerAutomaticSave {
	if (![[NSUserDefaults standardUserDefaults] boolForKey: MADMacDocumentAutomaticSavePreferenceKey]) return;
	if (self.automaticSavePaused || self.recoveredWorkingCopy) return;
	if (self.fileURL == nil || !self.isDocumentEdited) return;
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
	// The save path discards the recovery session only after writeToURL succeeds.
	[self saveDocument: nil];
	if (self.isDocumentEdited) {
		self.automaticSavePaused = YES;
	}
}

- (void)close {
	[self invalidateRefreshForDocumentChange];
	[self discardRecoverySession];
	[super close];
}

@end
