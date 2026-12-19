//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADHeadlessDocument.m
//  MAD
//
//  See MADHeadlessDocument.h.  Each accessor here is MADocument's own, without the
//  document lifecycle around it: where MADocument defers to UIDocument for when to
//  read and save, this reads when it is opened and never writes.
//
//  The state is written as ivars and accessors rather than as readwrite
//  redeclarations of MADDocumentDataProtocol's properties, which a class extension
//  may not do -- the protocol is the only declaration of them.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADHeadlessDocument.h"

#import "MADArchiveManager.h"
#import "MADConstants.h"
#import "MADPublication.h"
#import "MADPublicationReceipt.h"
#import "MADDatabase+Constructor.h"
#import "MADDatabaseConnection+Constructor.h"
#import "MADDocumentRenderDataSource.h"
#import "MADQueryFull.h"
#import "MADRefreshTelemetry.h"
#import "MADReportFormatter.h"
#import "MTPaper.h"
#import "RptqDatabase+Extras.h"
#import "RptqDatabase.h"
#import "RptqDatabaseCredentals.h"
#import "RptqDatabaseCredentals+Extras.h"
#import "RptqDatabaseCredentals+MADDatabaseConnection.h"
#import "RptqDocument+Extras.h"
#import "RptqDocument.h"
#import "RptqQuery+Extras.h"
#import "RptqQuery.h"
#import "RptqStoreContext.h"
#import "RptqQueryGroup.h"
#import "RptqQueryGroup+Extras.h"
#import "RptqQueryField.h"
#import "RptqQueryTable.h"
#import "RptqQueryLinks.h"
#import "RptqQueryPredicate.h"
#import "RptqDocumentElement.h"
#import "RptqDocumentElementLabelDataField.h"
#import "RptqDocumentElementImage.h"
#import "RptqDocumentElementAggregate.h"
#import "RptqDocumentSection.h"
#import "RptqDocumentSection+Extras.h"
#import "RptqDocumentSectionRows.h"
#import "RptqDocumentSectionRows+Extras.h"
#import "MADocumentSectionType.h"
#import "MADSortOrder.h"
#import "MADSQLQueryCompiler.h"

#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseConnection.h>
#import <MADAPI/MADDatabaseConnectionsPropertiesURLProtocol.h>
#import <MADAPI/MADDatabaseField.h>
#import <MADAPI/MADDatabaseTable.h>
#import <MADAPI/MADErrorContainer.h>
#import <MADAPI/MADQuery.h>
#import <MADFoundation/MADCredential.h>
#import <MADFoundation/MADDataTable.h>
#import <MADFoundation/madlog.h>
#import <MADSqlite3/MADDataTableFast.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>

#import <Foundation/NSFileManager.h>
#import <Foundation/NSLock.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSURL.h>

// A headless document is opened by one process at a time, and two processes may
// read the same document at once.  A guts directory named by the document alone
// would make them extract into -- and delete -- one another's working tree; on
// Windows an unlink of the other reader's open store is an error, not the POSIX
// no-op.  One private directory per instance keeps the reads independent.
static NSURL *MADHeadlessDocumentGutsURL(NSURL *documentURL) {
	NSString *key = documentURL.standardizedURL.path ?: documentURL.absoluteString;
	NSString *name = [NSString stringWithFormat: @"mad-headless-%lu-%@.%@",
					  (unsigned long)key.hash,
					  NSUUID.UUID.UUIDString,
					  MADFileExtentionMobleApplicationDocumentArchive];
	NSURL *temporaryDirectory = [NSURL fileURLWithPath: NSTemporaryDirectory() isDirectory: YES];
	return [temporaryDirectory URLByAppendingPathComponent: name isDirectory: YES];
}

@interface MADHeadlessDocument ()
@property (nonatomic, assign) BOOL suppressCacheLoad;
- (BOOL)workingDefinitionIsComposed;
- (BOOL)archiveWorkingStoreToURL:(NSURL *)url reproducible:(BOOL)reproducible
						  composed:(BOOL)composed error:(NSError * _Nullable __autoreleasing *)error;
@end

@implementation MADHeadlessDocument {
	RptqStoreContext *_storeContext;
	RptqDocument *_activeDocumentModel;
	MADQueryFull *_mainQuery;
	MADDatabase *_database;
	MADDataTableFast *_dataTable;
	MADDataResult *_currentResult;
	MADDataResult *_pendingResult;
	NSDictionary<NSNumber *, MADDataResult *> *_nodeResults;
	int64_t _renderQueryIdentifier;
	BOOL _refreshed;
	NSMutableDictionary<NSNumber *, NSDictionary<NSString *, id> *> *_transportConfigurations;
	NSMutableDictionary<NSNumber *, MADDatabaseConnection *> *_sessionConnections;
	NSURL *_sessionCacheDirectory;
	BOOL _limitResultsDesignMode;
	MADReportFormatter *_reportFormatter;
	MADDocumentRenderDataSource *_renderDataSource;
	MTPaper *_paper;
	BOOL _hasExplicitPaperType;
	MTPaperType _explicitPaperType;
	NSRecursiveLock *_publicationGateLock;
	NSRecursiveLock *_publicationStateLock;
	NSDictionary<NSString *, id> *_publicationParameterValues;
	MADHeadlessPublicationCommitValidator _publicationCommitValidator;
	MADHeadlessPublicationCommitObserver _publicationCommitObserver;
	NSMutableSet<NSString *> *_preservedStagedIdentifiers;
}

+ (instancetype)documentWithContentsOfURL:(NSURL *)url error:(NSError * __autoreleasing *)error {
	MADHeadlessDocument *document = [[self alloc] initWithFileURL: url];
	if (![document readFromURL: url error: error]) {
		return nil;	// ! nil returned from a method that is expected to return a non-null value
	}
	return document;
}

+ (nullable instancetype)createDocumentAtURL:(NSURL *)url
					  withDatabaseConnection:(MADDatabaseConnection *)databaseConnection
								 credentials:(nullable MADCredential *)credentials
									   error:(NSError * _Nullable __autoreleasing *)outError {
	if (url == nil || databaseConnection == nil) {
		if (outError != NULL) {
			*outError = [NSError errorWithDomain:@"MADHeadlessDocument"
											code:10
										userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"A file URL and database connection are required to create a document.", @"Error when a headless document is created without its inputs.") }];
		}
		return nil;
	}

	MADHeadlessDocument *document = [[self alloc] initWithFileURL:url];
	[[NSFileManager defaultManager] removeItemAtURL:document.documentStore.gutsURL error:NULL];
	if (![document.documentStore openWithError:outError]) {
		return nil;
	}

	[document updateDatabaseWithConnection:databaseConnection];
	RptqStoreContext *context = document.storeContext;
	RptqDocument *rptqDocument = [RptqDocument newDocumentForManagedObjectContext:context];
	if (rptqDocument == nil) {
		if (outError != NULL) {
			*outError = [NSError errorWithDomain:@"MADHeadlessDocument"
											code:11
										userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"Could not initialize the document model in the portable store.", @"Error when the portable store cannot be initialized.") }];
		}
		return nil;
	}

	[rptqDocument storeDatabaseConnectionDefination:document.database forManagedObjectContext:context];

	NSError *dbConnectionError = nil;
	id actualDBConnection = [document.database connectWithConnection:databaseConnection
														  credentals:credentials
													 connectionError:&dbConnectionError];
	if (dbConnectionError != nil || actualDBConnection == nil) {
		if (outError != NULL) {
			*outError = dbConnectionError ?: [NSError errorWithDomain:@"MADHeadlessDocument"
																 code:12
															 userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"Failed to connect to the source database.", @"Error when a headless document cannot reach its database.") }];
		}
		return nil;
	}

	NSError *getTableErr = nil;
	NSArray <MADDatabaseTable *> *resultTables = [document.database getTablesFromConnection:actualDBConnection
																					  error:&getTableErr];
	if (getTableErr != nil) {
		[document.database closeConnection:actualDBConnection];
		if (outError != NULL) {
			*outError = getTableErr;
		}
		return nil;
	}

	NSMutableDictionary <NSString *, NSArray <MADDatabaseField *> *> *tablesAndFields =
		[[NSMutableDictionary alloc] initWithCapacity:resultTables.count];
	for (MADDatabaseTable *databaseTable in resultTables) {
		NSString *tableName = [databaseTable.name copy];
		if (tableName.length == 0) continue;
		NSError *getFieldsError = nil;
		NSArray <MADDatabaseField *> *fieldsForTable = [document.database fieldsForTable:tableName
																			  connection:actualDBConnection
																				   error:&getFieldsError];
		if (fieldsForTable != nil) {
			tablesAndFields[tableName] = fieldsForTable;
		}
	}

	[rptqDocument storeTablesAndFieldsForTables:resultTables
								  fieldsByTable:tablesAndFields
						andManagedObjectContext:context];
	[document.database closeConnection:actualDBConnection];

	if (![document writeToURL:url reproducible:NO error:outError]) {
		return nil;
	}
	return document;
}

+ (nullable instancetype)createEmptyDocumentAtURL:(NSURL *)url
											error:(NSError * _Nullable __autoreleasing *)outError {
	if (url == nil) {
		if (outError != NULL) {
			*outError = [NSError errorWithDomain:@"MADHeadlessDocument"
											 code:13
										userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"A file URL is required to create a document.", @"Error when an empty document is created without a URL.") }];
		}
		return nil;
	}

	MADHeadlessDocument *document = [[self alloc] initWithFileURL:url];
	[[NSFileManager defaultManager] removeItemAtURL:document.documentStore.gutsURL error:NULL];
	if (![document.documentStore openWithError:outError]) {
		return nil;
	}

	RptqDocument *rptqDocument = [RptqDocument newDocumentForManagedObjectContext:document.storeContext];
	if (rptqDocument == nil) {
		if (outError != NULL) {
			*outError = [NSError errorWithDomain:@"MADHeadlessDocument"
											 code:14
										userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"Could not initialize the document model in the portable store.", @"Error when the portable store cannot be initialized.") }];
		}
		return nil;
	}

	if (![document writeToURL:url reproducible:NO error:outError]) {
		return nil;
	}
	return document;
}

- (instancetype)initWithFileURL:(NSURL *)url {
	if (self = [super init]) {
		_fileURL = [url copy];
		_documentStore = [MADDocumentStore storeForDocumentURL: url
													   gutsURL: MADHeadlessDocumentGutsURL(url)];

		MADDataTableFast *dataTable = [[MADDataTableFast alloc] initWithId: self.documentStore.cacheNamespaceHash];
		[dataTable prepareForReadOnlyCache];
		dataTable.cacheDelegate = self;
		_dataTable = dataTable;
		_publicationGateLock = [[NSRecursiveLock alloc] init];
		_publicationStateLock = [[NSRecursiveLock alloc] init];
	}
	return self;
}

- (void)dealloc {
	[_documentStore close];
	[[NSFileManager defaultManager] removeItemAtURL: _documentStore.gutsURL error: NULL];
}

- (NSString *)filename {
	return self.fileURL.lastPathComponent.stringByDeletingPathExtension;
}

#pragma mark - Reading

- (BOOL)readFromURL:(NSURL *)url error:(NSError * __autoreleasing *)error {

	if (url.pathExtension.length == 0 ||
		[url.pathExtension caseInsensitiveCompare: MADFileExtentionMobleApplicationDocument] != NSOrderedSame) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADHeadlessDocument"
										 code: 1
									 userInfo: @{ NSLocalizedDescriptionKey:
						 [NSString stringWithFormat: @"%@ is not a .mad document.", url.lastPathComponent] }];
		}
		return NO;
	}

	MADArchiveManager *archiveManager = [[MADArchiveManager alloc] initWithFileWrapperURL: self.documentStore.gutsURL
																			   archiveURL: url];
	NSError *archiveError = nil;
	if (![archiveManager unarchiveWithError:&archiveError]) {
		os_log_error(GetMadLog(), "%s: Document unarchive failed.", __PRETTY_FUNCTION__);
		if (error != NULL) {
			*error = archiveError ?: [NSError errorWithDomain: @"MADHeadlessDocument"
														 code: 2
													 userInfo: @{ NSLocalizedDescriptionKey:
								 [NSString stringWithFormat: @"Could not unpack %@.", url.lastPathComponent] }];
		}
		return NO;
	}
	return [self.documentStore openWithError: error];
}

#pragma mark - Writing

- (BOOL)writeToURL:(NSURL *)url reproducible:(BOOL)reproducible error:(NSError * __autoreleasing *)outError {
	RptqStoreContext *context = self.storeContext;
	if (context == nil) {
		if (outError != NULL) {
			*outError = [NSError errorWithDomain: @"MADHeadlessDocument"
											code: 3
										userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"The document is not open; nothing to write.", @"Error when saving a closed headless document.") }];
		}
		return NO;
	}

	// The store as it stands.  A document that was only read has nothing dirty, so
	// this writes nothing -- the same call the app's save makes.  A composed
	// document (one with an explicit root) saves at store revision 3.  Check the
	// document row directly rather than through -activeDocumentModel, which
	// asserts when the document has not been inserted yet.
	BOOL composed = [self workingDefinitionIsComposed];
	NSError *storeError = nil;
	if (!(composed ? [context saveComposed: &storeError] : [context save: &storeError])) {
		if (outError != NULL) {
			*outError = storeError;
		}
		return NO;
	}
	return [self archiveWorkingStoreToURL: url reproducible: reproducible composed: composed error: outError];
}

- (BOOL)writeCheckpointToURL:(NSURL *)url error:(NSError * __autoreleasing *)outError {
	RptqStoreContext *context = self.storeContext;
	if (context == nil) {
		if (outError != NULL) {
			*outError = [NSError errorWithDomain: @"MADHeadlessDocument"
											code: 3
										userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"The document is not open; nothing to write.", @"Error when saving a closed headless document.") }];
		}
		return NO;
	}
	BOOL composed = [self workingDefinitionIsComposed];
	NSError *storeError = nil;
	// The checkpoint is a copy of unsaved work, not a save.  Write the pending
	// rows without clearing them, so the editing session stays dirty relative to
	// the saved file (serve, the Save prompt and the preview rule all depend on
	// that).
	if (![context checkpointComposed: composed error: &storeError]) {
		if (outError != NULL) *outError = storeError;
		return NO;
	}
	return [self archiveWorkingStoreToURL: url reproducible: NO composed: composed error: outError];
}

- (BOOL)validateCheckpointAtURL:(NSURL *)url error:(NSError **)outError {
	MADHeadlessDocument *probe = nil;
	@try {
		probe = [MADHeadlessDocument documentWithContentsOfURL: url error: outError];
	} @catch (NSException *exception) {
		if (outError != NULL) {
			*outError = [NSError errorWithDomain: @"MADHeadlessDocument" code: 19 userInfo: @{
				NSLocalizedDescriptionKey: exception.reason ?: @"The checkpoint is not a readable MAD archive." }];
		}
		probe = nil;
	}
	if (probe == nil) return NO;
	// Opening loaded the archive's portable store.  Release it now; the store
	// removes its private extraction directory on deallocation.
	return YES;
}

- (BOOL)workingDefinitionIsComposed {
	RptqStoreContext *context = self.storeContext;
	if (context == nil) return NO;
	NSArray *documents = [context objectsForEntity:@"RptqDocument"];
	return documents.count > 0 && [documents.lastObject valueForKey:@"rootQuery"] != nil;
}

- (BOOL)archiveWorkingStoreToURL:(NSURL *)url reproducible:(BOOL)reproducible composed:(BOOL)composed
						   error:(NSError * __autoreleasing *)outError {
	// The portable store runs journal_mode = DELETE (MADStore.m), so its guts carry no
	// WAL and the checkpoint flag is honestly 1; a guts that does carry one -- nothing
	// writes one today -- gets a real checkpoint attempt and records what happened.
	BOOL checkpointed = YES;
	NSString *storePath = self.documentStore.portableStoreURL.path;
	if (storePath != nil &&
		[[NSFileManager defaultManager] fileExistsAtPath: [storePath stringByAppendingString: @"-wal"]]) {
		checkpointed = [MADDatabaseSqlite3 checkpointStoreAtURL: self.documentStore.portableStoreURL];
	}

	MADArchiveManager *archiveManager = [[MADArchiveManager alloc] initWithFileWrapperURL: self.documentStore.gutsURL
																		   archiveURL: url];
	archiveManager.checkpointed = checkpointed;
	archiveManager.reproducible = reproducible;
	archiveManager.composed = composed;
	archiveManager.madql = self.storeContext.store.isMADQLStore;
	archiveManager.madqlExtended = self.storeContext.store.isMADQLExtendedStore;
	archiveManager.fieldImage = [self.storeContext hasFieldImageElements];
	archiveManager.canonicalBarcode = [self.storeContext hasCanonicalBarcodeElements];
	NSError *archiveError = nil;
	if (![archiveManager archive: YES error: &archiveError]) {
		if (outError != NULL) {
			*outError = archiveError ?: [NSError errorWithDomain: @"MADHeadlessDocument"
															code: 4
														userInfo: @{ NSLocalizedDescriptionKey:
						 [NSString stringWithFormat: @"Could not write %@.", url.lastPathComponent] }];
		}
		return NO;
	}
	return YES;
}

- (void)adoptWorkingSourceURL:(NSURL *)url {
	// A recovered checkpoint was read from the recovery directory, but it is the
	// unsaved working copy of `url`: relative sources and a later save resolve
	// against the original, while the store keeps working from its private guts.
	[_publicationGateLock lock];
	NSURL *previous = _fileURL;
	_fileURL = [url copy];
	if (url == nil || _documentStore == nil) {
		[_publicationGateLock unlock];
		return;
	}
	if (previous != nil &&
		[previous.path.stringByStandardizingPath isEqualToString: url.path.stringByStandardizingPath]) {
		[_publicationGateLock unlock];
		return;
	}
	// The cache/publication namespace follows the document identity.  A result
	// materialized under the old identity must not be published under another
	// document's namespace (and a cache left under the new identity may belong to
	// the previous file at that path); reset to a fresh table for the new identity.
	[self discardPendingResult];
	MADDataTableFast *oldTable = nil;
	[_publicationStateLock lock];
	oldTable = _dataTable;
	[_publicationStateLock unlock];
	[oldTable closeConnections];
	[self.documentStore rebindDocumentURL: url];
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId: self.documentStore.cacheNamespaceHash];
	[table prepareForReadOnlyCache];
	table.cacheDelegate = self;
	[_publicationStateLock lock];
	_dataTable = table;
	_currentResult = nil;
	_nodeResults = nil;
	[_publicationStateLock unlock];
	[_renderDataSource clearImplicitPin];
	_sessionCacheDirectory = nil;
	_database = nil;
	_mainQuery = nil;
	_activeDocumentModel = nil;
	_refreshed = NO;
	_suppressCacheLoad = YES;
	[_publicationGateLock unlock];
}

#pragma mark - The definition

- (RptqStoreContext *)storeContext {
	return self.documentStore.context;
}

- (RptqDocument *)activeDocumentModel {
	if (_activeDocumentModel == nil) {
		_activeDocumentModel = [RptqDocument newDocumentReadFromManagedObjectContext: self.storeContext];
	}
	return _activeDocumentModel;
}

- (MADQueryFull *)mainQuery {
	if (_mainQuery == nil) {
		RptqQuery *query = self.activeDocumentModel.defaultDatabase.defaultQuery;
		if (query != nil) {
			MADQueryFull *mainQuery = [[MADQueryFull alloc] initWithQuery: query
															andQueryLimit: self.limitResultsDesignMode ? 50 : NSUIntegerMax];
			mainQuery.dataDelegate = self;
			// The query compiles with the dialect of the database it runs against,
			// not whatever database the delegate happens to hand back.
			mainQuery.database = self.database;
			// The table's group indexes are built from the query's sort order, so it
			// is applied once here, as MADocument applies it.
			[self.dataTable sortUsingDescriptors: [self readCurrentSortDescriptors]];
			_mainQuery = mainQuery;
		}
	}
	return _mainQuery;
}

- (BOOL)didRefresh {
	return _refreshed;
}

- (void)setRefreshed:(BOOL)refreshed {
	_refreshed = refreshed;
}

- (BOOL)limitResultsDesignMode {
	return _limitResultsDesignMode;
}

- (void)setLimitResultsDesignMode:(BOOL)limitResultsDesignMode {
	_limitResultsDesignMode = limitResultsDesignMode;
}

- (NSDictionary<NSString *, id> *)publicationParameterValues {
	[_publicationStateLock lock];
	NSDictionary<NSString *, id> *values = _publicationParameterValues;
	[_publicationStateLock unlock];
	return values;
}

- (void)setPublicationParameterValues:(NSDictionary<NSString *, id> *)publicationParameterValues {
	[_publicationStateLock lock];
	_publicationParameterValues = [publicationParameterValues copy];
	[_publicationStateLock unlock];
}

- (MADHeadlessPublicationCommitValidator)publicationCommitValidator {
	[_publicationStateLock lock];
	MADHeadlessPublicationCommitValidator validator = _publicationCommitValidator;
	[_publicationStateLock unlock];
	return validator;
}

- (void)setPublicationCommitValidator:(MADHeadlessPublicationCommitValidator)validator {
	[_publicationStateLock lock];
	_publicationCommitValidator = [validator copy];
	[_publicationStateLock unlock];
}

- (MADHeadlessPublicationCommitObserver)publicationCommitObserver {
	[_publicationStateLock lock];
	MADHeadlessPublicationCommitObserver observer = _publicationCommitObserver;
	[_publicationStateLock unlock];
	return observer;
}

- (void)setPublicationCommitObserver:(MADHeadlessPublicationCommitObserver)observer {
	[_publicationStateLock lock];
	_publicationCommitObserver = [observer copy];
	[_publicationStateLock unlock];
}

- (NSURL *)urlDataTableCache {
	NSString *cacheName = [self.dataTable newFilenameMDCache];
	return [self.cachedFilesDirectory URLByAppendingPathComponent: cacheName isDirectory: NO];
}

- (NSURL *)cachedFilesDirectory {
	// A session refresh stages its files in the caller's private directory, so a
	// preview of unsaved work cannot replace the saved definition's publication.
	return _sessionCacheDirectory ?: self.documentStore.cacheDirectory;
}

#pragma mark - The source database

- (MADDatabase *)database {
	if (_database == nil) {
		RptqDatabase *database = self.activeDocumentModel.hasDatabaseSchemas.anyObject;
		// An empty document -- a composition before any child is imported -- has
		// no database, so there is no source to build a connection for.
		if (database == nil) return nil;
		MADDatabaseConnection *connection = [self sessionConnectionForQueryIdentifier: 0];
		if (connection == nil) {
			RptqQuery *defaultQuery = self.activeDocumentModel.defaultDatabase.defaultQuery;
			if (defaultQuery != nil) {
				connection = [self sessionConnectionForQueryIdentifier: defaultQuery.identifier];
			}
		}
		if (connection == nil) {
			// The credential row conforms through its category
			// (RptqDatabaseCredentals+MADDatabaseConnection.h), which the compiler
			// cannot see from the class alone -- the same cast the app makes.
			NSObject <MADConnectionsPropertiesProtocol> *user = (NSObject <MADConnectionsPropertiesProtocol> *)database.ownedByUser;
			connection = [MADDatabaseConnection newDatabaseConnection: user documentURL: self.fileURL];
		}
		MADDatabase *db = [MADDatabase newDatabaseWithConnection: connection];
		db.delegate = self;
		self.database = db;
	}
	return _database;
}

#pragma mark - Session overrides

- (void)setSessionConnection:(MADDatabaseConnection *)connection
		  forQueryIdentifier:(int64_t)queryIdentifier {
	if (_sessionConnections == nil) _sessionConnections = [NSMutableDictionary dictionary];
	NSNumber *key = @(queryIdentifier);
	if (connection == nil) {
		[_sessionConnections removeObjectForKey: key];
	} else {
		_sessionConnections[key] = connection;
	}
	// Rebuild the document-level database lazily so the next compile and refresh
	// use the session connection.  The definition itself is untouched.
	_database = nil;
	self.mainQuery.database = nil;
}

- (MADDatabaseConnection *)sessionConnectionForQueryIdentifier:(int64_t)queryIdentifier {
	return _sessionConnections[@(queryIdentifier)];
}

- (BOOL)hasSessionConnectionOverrides {
	return _sessionConnections.count > 0;
}

- (NSURL *)sessionCacheDirectory {
	return _sessionCacheDirectory;
}

- (void)setSessionCacheDirectory:(NSURL *)sessionCacheDirectory {
	BOOL changed = (_sessionCacheDirectory != sessionCacheDirectory) &&
		![_sessionCacheDirectory.path isEqualToString: sessionCacheDirectory.path];
	_sessionCacheDirectory = [sessionCacheDirectory copy];
	if (changed) {
		// A new location invalidates the loaded table so the next read resolves
		// its files from the new directory.  The shared publication is not read
		// into a session; a failed session refresh must not present it as the
		// result of the working definition.
		_refreshed = NO;
		[self resetCache];
	}
}

- (void)setDatabase:(MADDatabase *)database {
	if (_database != database) {
		_database = database;
		_database.delegate = self;
		// The cached query compiles with the source's dialect; keep it in step
		// when the document reconnects through -updateDatabaseWithConnection:.
		_mainQuery.database = database;
	}
}

- (void)updateDatabaseWithConnection:(MADDatabaseConnection *)databaseConnection {
	self.database = [MADDatabase newDatabaseWithConnection: databaseConnection];
}

- (void)applyDatabaseConnection:(MADDatabaseConnection *)databaseConnection {
	if (databaseConnection == nil) {
		return;
	}
	[self updateDatabaseWithConnection: databaseConnection];

	RptqDocument *docModel = self.activeDocumentModel;
	RptqDatabase *rptqDB = docModel.defaultDatabase ?: docModel.hasDatabaseSchemas.anyObject;
	[self applyDatabaseConnection: databaseConnection toDatabase: rptqDB];
}

- (BOOL)applyDatabaseConnection:(MADDatabaseConnection *)databaseConnection
             forQueryIdentifier:(int64_t)queryIdentifier
                           error:(NSError * _Nullable __autoreleasing *)error {
	if (databaseConnection == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADHeadlessDocument"
										 code: 20
									 userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"A database connection is required.", @"Error when a query connection is applied without one.") }];
		}
		return NO;
	}

	RptqDocument *docModel = self.activeDocumentModel;
	RptqQuery *query = nil;
	for (RptqDatabase *database in docModel.hasDatabaseSchemas) {
		for (RptqQuery *candidate in database.hasQueries) {
			if (candidate.identifier == queryIdentifier) {
				query = candidate;
				break;
			}
		}
		if (query != nil) break;
	}
	RptqDatabase *rptqDB = query.inDatabase;
	if (query == nil || rptqDB == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADHeadlessDocument"
										 code: 21
									 userInfo: @{ NSLocalizedDescriptionKey: [NSString stringWithFormat:
										 NSLocalizedString(@"No source database for query %lld.", @"Error when a query-scoped connection names an unknown or connection-less query."),
										 (long long)queryIdentifier] }];
		}
		return NO;
	}

	[self applyDatabaseConnection: databaseConnection toDatabase: rptqDB];
	[self invalidateQueryAndModelCaches];
	return YES;
}

/// Writes `databaseConnection` over one database's persisted credential row, creating
/// the row when the database has none.  Shared by the document-level reconnect and the
/// per-source reconnect so the two cannot describe a connection differently.
- (void)applyDatabaseConnection:(MADDatabaseConnection *)databaseConnection
					 toDatabase:(RptqDatabase *)rptqDB {
	if (databaseConnection == nil || rptqDB == nil) {
		return;
	}
	RptqDatabaseCredentals *credentals = rptqDB.ownedByUser;
	if (credentals == nil && self.storeContext != nil) {
		credentals = [RptqDatabaseCredentals newDatabaseCredental: self.storeContext];
		rptqDB.ownedByUser = credentals;
	}
	rptqDB.databaseDriverTypeEnum = databaseConnection.databaseType;
	if (credentals == nil) {
		return;
	}
	credentals.driverID = [databaseConnection.identifier copy];
	credentals.key = [databaseConnection.connectionString copy];
	switch (databaseConnection.databaseType) {
		case MADDatabaseTypeSqlite3: {
			NSURL *sqliteURL = ((id <MADDatabaseConnectionsPropertiesURL>)databaseConnection).databaseUrl;
			credentals.dbname = [sqliteURL.path.lastPathComponent copy];
			credentals.host = [sqliteURL.path copy];
			credentals.server = nil;
			credentals.port = 0;
			break;
		}
		case MADDatabaseTypeMySQL:
		case MADDatabaseTypePostgres:
		case MADDatabaseTypeTDS: {
			MADDatabaseConnection <MADConnectionsPropertiesProtocol> *conn =
				(MADDatabaseConnection <MADConnectionsPropertiesProtocol> *)databaseConnection;
			credentals.port = conn.port;
			credentals.host = conn.host.length > 0 ? [conn.host copy] : [conn.server copy];
			credentals.server = [conn.server copy];
			credentals.dbname = [conn.database copy];
			break;
		}
		default:
			break;
	}
}

- (NSArray *)sortDescriptors {
	return [self readCurrentSortDescriptors];
}

- (NSArray *)readCurrentSortDescriptors {
	RptqDocument *document = self.activeDocumentModel;
	// A composed document's grouping lives on its explicit root, whose fields
	// persist output keys; an ordinary document's lives on its single default
	// query.  Both feed the same sort-descriptor builder.
	RptqQuery *query = document.rootQuery ?: document.defaultDatabase.defaultQuery;
	return [query sortDescriptorsForDatabase: self.database];
}

#pragma mark - The rows

- (MADDataTableFast *)dataTable {
	[_publicationStateLock lock];
	MADDataTableFast *table = _dataTable;
	[_publicationStateLock unlock];
	return table;
}

- (void)setTransportConfiguration:(NSDictionary<NSString *, id> *)configuration
			   forQueryIdentifier:(int64_t)queryIdentifier {
	if (_transportConfigurations == nil) _transportConfigurations = [NSMutableDictionary dictionary];
	_transportConfigurations[@(queryIdentifier)] = [configuration copy] ?: @{};
}

- (NSDictionary<NSString *, id> *)transportConfigurationForQueryIdentifier:(int64_t)queryIdentifier {
	return _transportConfigurations[@(queryIdentifier)];
}

- (void)resetCache {
	[_publicationGateLock lock];
	MADDataTableFast *dataTable = [[MADDataTableFast alloc] initWithId: self.documentStore.cacheNamespaceHash];
	[dataTable prepareForReadOnlyCache];
	dataTable.cacheDelegate = self;
	if (_suppressCacheLoad) {
		[_publicationStateLock lock];
		_dataTable = dataTable;
		_currentResult = nil;
		_nodeResults = nil;
		[_publicationStateLock unlock];
		[_renderDataSource clearImplicitPin];
		[_publicationGateLock unlock];
		return;
	}
	NSError *error = nil;
	BOOL loaded = [dataTable loadFromCacheWithUrl: self.urlDataTableCache error: &error];
	// -215 is "no cache file yet", which is the normal state of a document that has
	// never been refreshed where this runs; MADocument filters it the same way.
	if (error != nil && error.code != -215) {
		os_log_error(GetMadLog(), "Error: %@", error);
	}
	MADDataResult *loadedResult = loaded ? [MADDataResult resultWithDataTable: dataTable
																columnMapURL: self.urlDataTableCache] : nil;
	if (loadedResult != nil) {
		MADRefreshTelemetry *telemetry = MADRefreshTelemetryReadSidecar(loadedResult.identifier,
			loadedResult.columnMapURL.URLByDeletingLastPathComponent);
		if (telemetry != nil && [telemetry.generationIdentifier isEqualToString: loadedResult.identifier]) {
			loadedResult.refreshTelemetry = telemetry;
		}
	}
	[_publicationStateLock lock];
	_dataTable = dataTable;
	_currentResult = loadedResult;
	_nodeResults = nil;
	[_publicationStateLock unlock];
	[_renderDataSource clearImplicitPin];
	[_publicationGateLock unlock];
}

#pragma mark - Publication

- (MADDataResult *)loadResultFromColumnMapURL:(NSURL *)columnMapURL error:(NSError **)error {
	if (columnMapURL == nil) {
		if (error) *error = [NSError errorWithDomain: @"MADHeadlessDocument" code: 17 userInfo: @{
			NSLocalizedDescriptionKey: NSLocalizedString(@"No generation column map was supplied.", @"Error when a pinned generation read is asked for without a column map.") }];
		return nil;
	}
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId: self.documentStore.cacheNamespaceHash];
	[table prepareForReadOnlyCache];
	table.cacheDelegate = self;
	if (![table loadFromCacheWithUrl: columnMapURL error: error]) return nil;
	MADDataResult *result = [MADDataResult resultWithDataTable: table columnMapURL: columnMapURL];
	MADRefreshTelemetry *telemetry = MADRefreshTelemetryReadSidecarForResult(result.identifier,
		columnMapURL.URLByDeletingLastPathComponent);
	if (telemetry != nil &&
		([telemetry.generationIdentifier isEqualToString: result.identifier] ||
		 [telemetry.nodeGenerationIdentifiers containsObject: result.identifier])) {
		result.refreshTelemetry = telemetry;
	}
	return result;
}

- (BOOL)installResult:(MADDataResult *)result
   forQueryIdentifier:(int64_t)queryIdentifier
			   isRoot:(BOOL)isRoot
				error:(NSError **)error {
	if (result == nil) {
		if (error) *error = [NSError errorWithDomain: @"MADHeadlessDocument" code: 18 userInfo: @{
			NSLocalizedDescriptionKey: NSLocalizedString(@"No result generation was supplied.", @"Error when a pinned result is installed without one.") }];
		return NO;
	}
	if (isRoot) {
		[_publicationStateLock lock];
		_dataTable = result.dataTable;
		_currentResult = result;
		[_publicationStateLock unlock];
		return YES;
	}
	[_publicationStateLock lock];
	NSMutableDictionary<NSNumber *, MADDataResult *> *nodes =
		[_nodeResults mutableCopy] ?: [NSMutableDictionary dictionary];
	nodes[@(queryIdentifier)] = result;
	_nodeResults = nodes;
	[_publicationStateLock unlock];
	return YES;
}

- (MADDataResult *)currentResult {
	[_publicationStateLock lock];
	MADDataResult *result = _currentResult;
	[_publicationStateLock unlock];
	return result;
}

- (MADDataResult *)pendingResult {
	[_publicationStateLock lock];
	MADDataResult *result = _pendingResult;
	[_publicationStateLock unlock];
	return result;
}

- (NSDictionary<NSNumber *, MADDataResult *> *)nodeResults {
	[_publicationStateLock lock];
	NSDictionary<NSNumber *, MADDataResult *> *results = _nodeResults;
	[_publicationStateLock unlock];
	return results;
}

- (void)setNodeResults:(NSDictionary<NSNumber *, MADDataResult *> *)results {
	[_publicationStateLock lock];
	_nodeResults = [results copy];
	[_publicationStateLock unlock];
}

- (int64_t)renderQueryIdentifier {
	return _renderQueryIdentifier;
}

- (void)setRenderQueryIdentifier:(int64_t)renderQueryIdentifier {
	_renderQueryIdentifier = renderQueryIdentifier;
}

- (MADDataResult *)beginRefreshResultWithError:(NSError * __autoreleasing *)error {
	// Hold the publication gate across establishing the prior cache and staging
	// the new result so this cannot overwrite a concurrent first publication.
	[_publicationGateLock lock];
	// Establish the last published result from the cache before staging the next
	// one, so a failed refresh has something to leave usable.
	if (self.currentResult == nil) {
		[self resetCache];
	}

	NSString *generation = NSUUID.UUID.UUIDString;
	NSURL *stagingDirectory = self.cachedFilesDirectory;
	NSError *leaseError = nil;
	if (!MADPublicationBeginStaging(stagingDirectory, generation, &leaseError)) {
		[_publicationGateLock unlock];
		if (error) *error = leaseError;
		return nil;
	}
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId: self.documentStore.cacheNamespaceHash];
	table.cacheFileIdentifier = generation;
	table.cacheDelegate = self;
	NSURL *columnMapURL = [stagingDirectory URLByAppendingPathComponent:
		[generation stringByAppendingPathExtension:@"mdcache"]];

	MADDataResult *pending = [[MADDataResult alloc] initWithIdentifier: generation
															dataTable: table
													   rowDatabaseURL: table.rowDatabaseURL
														 columnMapURL: columnMapURL];
	[_publicationStateLock lock];
	_pendingResult = pending;
	[_publicationStateLock unlock];
	[_publicationGateLock unlock];
	return pending;
}

- (BOOL)publishPendingResultWithError:(NSError * __autoreleasing *)error {
	return [self publishPendingResult: self.pendingResult
				installingNodeResults: nil
					 refreshTelemetry: nil
								error: error];
}

- (BOOL)publishPendingResult:(MADDataResult *)pendingResult
		   installingNodeResults:(NSDictionary<NSNumber *, MADDataResult *> *)nodeResults
				refreshTelemetry:(MADRefreshTelemetry *)telemetry
						   error:(NSError * __autoreleasing *)error {
	if (pendingResult == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: NSStringFromClass([self class])
										  code: 1
									  userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"There is no pending refresh result.", @"No result to publish.") }];
		}
		return NO;
	}
	[_publicationStateLock lock];
	BOOL stillStaged = (_pendingResult == pendingResult);
	[_publicationStateLock unlock];
	if (!stillStaged) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: NSStringFromClass([self class])
										  code: 7
									  userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"A newer refresh superseded the staged result; it was not published.", @"Stale publication refused.") }];
		}
		return NO;
	}
	if (telemetry != nil && telemetry.generationIdentifier.length > 0 &&
		![telemetry.generationIdentifier isEqualToString: pendingResult.identifier]) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: NSStringFromClass([self class])
										  code: 6
									  userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"The refresh telemetry does not belong to the staged generation.", @"Telemetry/generation mismatch on publication.") }];
		}
		return NO;
	}

	NSMutableSet<NSString *> *protectedIdentifiers = [NSMutableSet set];
	void (^protectResult)(MADDataResult *) = ^(MADDataResult *result) {
		if (result.identifier.length > 0) [protectedIdentifiers addObject: result.identifier];
	};
	protectResult(self.currentResult);
	protectResult(self.renderDataSource.result);
	for (MADDataResult *node in self.nodeResults.allValues) protectResult(node);
	__block NSError *publishError = nil;
	MADHeadlessPublicationCommitValidator validator = self.publicationCommitValidator;
	MADHeadlessPublicationCommitObserver observer = self.publicationCommitObserver;
	[_publicationGateLock lock];
	BOOL published = MADPublicationCommitPendingResultWithHooks(self,
		pendingResult,
		nodeResults,
		telemetry,
		^BOOL(NSData *columnMapData, NSURL *stableURL, NSError **mapError) {
			return [self writePublishedColumnMapData: columnMapData toURL: stableURL error: mapError];
		},
		^(MADDataResult *publishedResult, MADRefreshTelemetry *publishedTelemetry) {
			(void)publishedTelemetry;
			[_publicationStateLock lock];
			_dataTable = publishedResult.dataTable;
			_currentResult = publishedResult;
			if (nodeResults != nil) {
				_nodeResults = [nodeResults copy];
			}
			_pendingResult = nil;
			_suppressCacheLoad = NO;
			[_publicationStateLock unlock];
		},
		[protectedIdentifiers copy],
		validator,
		observer,
		&publishError);
	[_publicationGateLock unlock];
	if (!published) {
		if ([publishError.userInfo[@"MADCLIPublicationRollbackFailed"] boolValue]) {
			[self preserveStagedFilesForResult: pendingResult nodeResults: nodeResults];
		}
		if (error != NULL) *error = publishError ?: [NSError errorWithDomain: NSStringFromClass([self class]) code: 5 userInfo: nil];
		return NO;
	}
	return YES;
}

- (void)preserveStagedFilesForResult:(MADDataResult *)pending
						 nodeResults:(nullable NSDictionary<NSNumber *, MADDataResult *> *)nodes {
	if (pending == nil) return;
	[_publicationStateLock lock];
	if (_preservedStagedIdentifiers == nil) _preservedStagedIdentifiers = [NSMutableSet set];
	if (pending.identifier.length > 0) [_preservedStagedIdentifiers addObject: pending.identifier];
	for (MADDataResult *node in nodes.allValues) {
		if (node.identifier.length > 0) [_preservedStagedIdentifiers addObject: node.identifier];
	}
	[_publicationStateLock unlock];
}

- (void)discardPendingResult {
	MADDataResult *pending = nil;
	[_publicationGateLock lock];
	[_publicationStateLock lock];
	pending = _pendingResult;
	_pendingResult = nil;
	[_publicationStateLock unlock];
	[_publicationGateLock unlock];
	(void)[self removeStagedResultFiles: pending];
}

- (BOOL)resultIsInstalledGenerationLocked:(MADDataResult *)candidate {
	if (candidate == nil) return NO;
	NSString *identifier = candidate.identifier;
	NSString *rowPath = candidate.rowDatabaseURL.path;
	MADDataResult *current = _currentResult;
	if (current == candidate ||
		(identifier.length > 0 && [current.identifier isEqualToString: identifier]) ||
		(rowPath.length > 0 && [current.rowDatabaseURL.path isEqualToString: rowPath])) {
		return YES;
	}
	for (MADDataResult *node in _nodeResults.allValues) {
		if (node == candidate ||
			(identifier.length > 0 && [node.identifier isEqualToString: identifier]) ||
			(rowPath.length > 0 && [node.rowDatabaseURL.path isEqualToString: rowPath])) {
			return YES;
		}
	}
	return NO;
}

- (NSError *)discardPendingResult:(MADDataResult *)pendingResult {
	if (pendingResult == nil) return nil;
	BOOL wasPending = NO;
	BOOL isInstalledGeneration = NO;
	[_publicationGateLock lock];
	[_publicationStateLock lock];
	if (_pendingResult == pendingResult) {
		_pendingResult = nil;
		wasPending = YES;
	} else {
		// A superseded staging result still belongs to this cleanup path, but a
		// result that has become the document's current generation (or a node
		// result) must never be closed or deleted by a stale discard.
		isInstalledGeneration = [self resultIsInstalledGenerationLocked: pendingResult];
	}
	[_publicationStateLock unlock];
	[_publicationGateLock unlock];
	if (!wasPending && isInstalledGeneration) return nil;
	return [self removeStagedResultFiles: pendingResult];
}

- (NSError *)removeStagedResultFiles:(MADDataResult *)pending {
	if (pending == nil) return nil;
	NSURL *rowDatabaseURL = pending.rowDatabaseURL;
	NSURL *columnMapURL = pending.columnMapURL;
	NSString *stagedIdentifier = [pending.identifier copy];
	NSURL *stagedDirectory = columnMapURL.URLByDeletingLastPathComponent ?: rowDatabaseURL.URLByDeletingLastPathComponent;
	MADDataTableFast *table = pending.dataTable;
	// Close the staged table's handles before removing its files: Windows cannot
	// delete a file whose handle is still open, and the reader otherwise stays open
	// for the table's whole lifetime (holding the space on Apple).
	[table closeConnections];
	pending = nil;
	// A publication whose rollback failed may be committed; never delete its
	// generation files from a cleanup path.
	[_publicationStateLock lock];
	BOOL preserved = stagedIdentifier.length > 0 &&
		[_preservedStagedIdentifiers containsObject: stagedIdentifier];
	[_publicationStateLock unlock];
	if (preserved) return nil;

	// A removal failure is observable but must not clobber the refresh's own error;
	// the discard is a cleanup, so its result is logged, not returned.
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSError *removeError = nil;
	NSError *firstFailure = nil;
	if (rowDatabaseURL != nil && [fileManager fileExistsAtPath: rowDatabaseURL.path]) {
		if (![fileManager removeItemAtURL: rowDatabaseURL error: &removeError]) {
			os_log_error(GetMadLog(), "Failed to remove the staged row file %@: %@",
						 rowDatabaseURL.lastPathComponent, removeError.localizedDescription);
			firstFailure = removeError;
		}
	}
	if (columnMapURL != nil && [fileManager fileExistsAtPath: columnMapURL.path]) {
		if (![fileManager removeItemAtURL: columnMapURL error: &removeError]) {
			os_log_error(GetMadLog(), "Failed to remove the staged column map %@: %@",
						 columnMapURL.lastPathComponent, removeError.localizedDescription);
			if (firstFailure == nil) firstFailure = removeError;
		}
	}
	if (stagedIdentifier.length > 0 && stagedDirectory != nil) {
		MADPublicationEndStaging(stagedDirectory, stagedIdentifier);
	}
	return firstFailure;
}

- (MADRefreshTelemetry *)refreshTelemetryForResult:(MADDataResult *)result {
	if (result == nil) return nil;
	if (result.refreshTelemetry != nil) return result.refreshTelemetry;
	NSURL *mapURL = result.columnMapURL;
	NSURL *cacheDirectory = mapURL.URLByDeletingLastPathComponent ?: [self cachedFilesDirectory];
	MADRefreshTelemetry *telemetry = MADRefreshTelemetryReadSidecarForResult(result.identifier, cacheDirectory);
	if (telemetry != nil &&
		([telemetry.generationIdentifier isEqualToString: result.identifier] ||
		 [telemetry.nodeGenerationIdentifiers containsObject: result.identifier])) {
		result.refreshTelemetry = telemetry;
		return telemetry;
	}
	return nil;
}

- (BOOL)writePublishedColumnMapData:(NSData *)data toURL:(NSURL *)url error:(NSError * __autoreleasing *)error {
#if defined(__APPLE__) && TARGET_OS_IPHONE
	NSDataWritingOptions options = (NSDataWritingAtomic | NSDataWritingFileProtectionCompleteUnlessOpen);
#else
	NSUInteger options = NSDataWritingAtomic;
#endif
	return [data writeToURL: url options: options error: error];
}

- (void)dataTableSetDataDelegate:(id <MADDataProtocol>)delegate {
	[_publicationStateLock lock];
	MADDataTableFast *table = _pendingResult.dataTable ?: _dataTable;
	[_publicationStateLock unlock];
	table.dataDelegate = delegate;
}

- (void)dataTableSort:(RptqQuery *)query {
	[_publicationStateLock lock];
	MADDataTableFast *table = _pendingResult.dataTable ?: _dataTable;
	[_publicationStateLock unlock];
	[table sortUsingDescriptors: [query sortDescriptorsForDatabase: self.database]];
}

- (BOOL)dataTableMakeCache {
	NSError *error = nil;
	BOOL result = [self.dataTable cacheWithUrl: self.urlDataTableCache error: &error];
	if (error != nil) {
		os_log_error(GetMadLog(), "Error: %@", error);
	}
	return result;
}

- (NSUInteger)numberOfResults {
	return self.dataTable.rowCounter;
}

#pragma mark - The render half

// MADDocumentRenderProtocol, the same half MADocument carries and the same code:
// -prepareForQuery and -format are the sequence the viewer's reload runs, the
// formatter is the one MADReportFormatter, and every read below is
// MADDocumentRenderDataSource's (docs/developers/build/linux.md §9 Phase E).  What is absent is what
// only a document with a window has -- the designer's section layout managers, and
// the printing formatter the app's print dialog builds.

- (void)prepareForQuery {
	NSArray *sortDescriptors = [self readCurrentSortDescriptors];
	[self.dataTable sortUsingDescriptors:sortDescriptors];
}

- (void)format {
	[self.reportFormatter format: self.paperSize contentChanged: NO];
}

- (MTPaper *)paper {
	if (_paper == nil) {
		MTPaperType paperType = _hasExplicitPaperType ? _explicitPaperType : self.activeDocumentModel.paperType;
		_paper = [[MTPaper alloc] initWithType: paperType];
	}
	return _paper;
}

- (void)setPaperType:(MTPaperType)paperType {
	_hasExplicitPaperType = YES;
	_explicitPaperType = paperType;
	_paper = [[MTPaper alloc] initWithType: paperType];
}

- (CGSize)paperSize {
	return self.paper.paperSize;
}

- (MADReportFormatter *)reportFormatter {
	if (_reportFormatter == nil) {
		_reportFormatter = [[MADReportFormatter alloc] initWithDocument: self
																options: MADReportFormatterOptionsNone];
	}
	return _reportFormatter;
}

- (void)setReportFormatter:(MADReportFormatter *)reportFormatter {
	_reportFormatter = reportFormatter;
}

- (void)resetSectionLayoutManagers {
	// The designer's per-section collection-view layout managers have no headless
	// counterpart; the formatter asks for the reset so a re-pagination cannot be
	// drawn from a stale layout, and there is nothing here to be stale.
}

- (MADDocumentRenderDataSource *)renderDataSource {
	if (_renderDataSource == nil) {
		_renderDataSource = [[MADDocumentRenderDataSource alloc] initWithDocument: self];
	}
	return _renderDataSource;
}

- (void)pinRenderResultToCurrentResult {
	[self.renderDataSource pinResult:self.currentResult explicitly:NO];
}

- (void)pinRenderResult:(MADDataResult *)result {
	[self.renderDataSource pinResult:result explicitly:YES];
}

- (void)unpinRenderResult {
	[self.renderDataSource pinResult:nil explicitly:NO];
}

- (void)makeRenderResultPinImplicit {
	[self.renderDataSource makePinImplicit];
}

- (MADDataResult *)pinnedRenderResult {
	return self.renderDataSource.result;
}

- (BOOL)isRenderResultExplicitlyPinned {
	return self.renderDataSource.resultPinnedExplicitly;
}

- (void)beginReadTransaction { [self.renderDataSource beginReadTransaction]; }

- (void)commitReadTransaction { [self.renderDataSource commitReadTransaction]; }

#pragma mark MADReportFormatterDataSource

- (NSEnumerator *)enumeratorForReportData { return [self.renderDataSource enumeratorForReportData]; }

- (BOOL)cacheExist { return [self.renderDataSource cacheExist]; }

- (NSDictionary *)dataForRow:(NSUInteger)rowID { return [self.renderDataSource dataForRow: rowID]; }

#pragma mark MADPrintPageRendererDataSourceProtocol

- (NSDictionary *)dataForRow:(NSUInteger)rowID error:(NSError *__autoreleasing *)outError {
	return [self.renderDataSource dataForRow: rowID error: outError];
}

- (NSDictionary *)dataForRow:(NSUInteger)rowID
					  column:(NSString *)columnKey
					   error:(NSError * __autoreleasing *)error {
	return [self.renderDataSource dataForRow: rowID column: columnKey error: error];
}

- (NSArray <NSString *> *)groupLevelKeyNames { return [self.renderDataSource groupLevelKeyNames]; }

- (NSArray <MADResult *> *)groupLevelKeys:(int64_t)rowID { return [self.renderDataSource groupLevelKeys: rowID]; }

- (NSArray <MADResult *> *)groupKeys:(int64_t)rowID groupNumber:(int64_t)groupNumber {
	return [self.renderDataSource groupKeys: rowID groupNumber: groupNumber];
}

- (NSArray <__kindof NSDictionary *> *)dataForGroups:(NSArray *)groupKeys groupID:(int64_t)groupID {
	return [self.renderDataSource dataForGroups: groupKeys groupID: groupID];
}

- (MADResult *)dataForRows:(NSArray *)rowIDs column:(NSString *)columnKey groups:(NSArray *)groupKeys
				  function:(MTAggregateFunctionType)function groupBy:(MTAggregateGroupByType)groupBy {
	return [self.renderDataSource dataForRows: rowIDs column: columnKey groups: groupKeys function: function groupBy: groupBy];
}

- (MADResult *)dataForRows:(NSArray *)rowIDs column:(NSString *)columnKey groups:(NSArray *)groupKeys
				  function:(MTAggregateFunctionType)function groupBy:(MTAggregateGroupByType)groupBy
					 error:(NSError * __autoreleasing *)error {
	return [self.renderDataSource dataForRows: rowIDs column: columnKey groups: groupKeys
									 function: function groupBy: groupBy error: error];
}

- (NSArray <__kindof NSDictionary *> *)dataForGroups:(NSArray *)groupKeys
											 groupID:(int64_t)groupID
											   error:(NSError * __autoreleasing *)error {
	return [self.renderDataSource dataForGroups: groupKeys groupID: groupID error: error];
}

- (NSArray <MADResult *> *)groupKeys:(int64_t)rowID
						 groupNumber:(int64_t)groupNumber
							   error:(NSError * __autoreleasing *)error {
	return [self.renderDataSource groupKeys: rowID groupNumber: groupNumber error: error];
}

- (NSDictionary *)dataForRowReportFirst:(NSError * __autoreleasing *)error {
	return [self.renderDataSource dataForRowReportFirst: error];
}

- (NSDictionary *)dataForRowReportLast:(NSError * __autoreleasing *)error {
	return [self.renderDataSource dataForRowReportLast: error];
}

- (NSDictionary *)dataForRowPageFirst:(NSUInteger)pageIndex error:(NSError * __autoreleasing *)error {
	return [self.renderDataSource dataForRowPageFirst: pageIndex error: error];
}

- (NSDictionary *)dataForRowPageLast:(NSUInteger)pageIndex error:(NSError * __autoreleasing *)error {
	return [self.renderDataSource dataForRowPageLast: pageIndex error: error];
}

- (NSUInteger)rowIDFirstOfReport { return [self.renderDataSource rowIDFirstOfReport]; }

- (NSUInteger)rowIDLastOfReport { return [self.renderDataSource rowIDLastOfReport]; }

- (NSUInteger)rowIDFirstOfPage:(NSUInteger)page { return [self.renderDataSource rowIDFirstOfPage: page]; }

- (NSUInteger)rowIDLastOfPage:(NSUInteger)page { return [self.renderDataSource rowIDLastOfPage: page]; }

- (NSDictionary *)dataForRowReportFirst { return [self.renderDataSource dataForRowReportFirst]; }

- (NSDictionary *)dataForRowReportLast { return [self.renderDataSource dataForRowReportLast]; }

- (NSDictionary *)dataForRowPageFirst:(NSUInteger)pageIndex { return [self.renderDataSource dataForRowPageFirst: pageIndex]; }

- (NSDictionary *)dataForRowPageLast:(NSUInteger)pageIndex { return [self.renderDataSource dataForRowPageLast: pageIndex]; }

- (NSArray <NSNumber *> *)rowIDsForPage:(NSUInteger)pageIndex { return [self.renderDataSource rowIDsForPage: pageIndex]; }

- (void)updatePrintingReportFormatter {
	// The app's print dialog builds a second formatter through this.  There is no
	// dialog headless, and nothing here prints.
}

#pragma mark - The query designer's helpers (MADSQLQueryDocument)

// MADocument's versions of these, minus what only a windowed document has: the
// section layout managers, the change count and the autosave.  The rows written
// are the same definition rows, so a document an apply built on one platform
// reads the same on the other (docs/developers/sql-entry.md §6.4, decision 3).

- (void)addQueryGroupWithQueryField:(int64_t)queryFieldObjectID
					   andSortOrder:(MADSortOrder)sortOrder {
	RptqStoreContext *context = self.storeContext;

	RptqQueryField *queryField = (RptqQueryField *)[context objectForEntity:NSStringFromClass([RptqQueryField class]) identifier:queryFieldObjectID];
	RptqQueryGroup *queryGroup = [RptqQueryGroup newQueryGroupQueryWithSortOrder:sortOrder andManagedObjectContext:context];
	queryGroup.hasField = queryField;

	RptqDocumentSection *headerSection = [RptqDocumentSection newDocumentSectionOfType:MADDocumentSectionTypeGroupHeader forManagedObjectContext:context];
	RptqDocumentSectionRows *headerRow = [RptqDocumentSectionRows newDocumentSectionRowsForManagedObjectContext:context];
	headerRow.inSection = headerSection;
	headerSection.hasRows = [NSMutableOrderedSet orderedSetWithObject:headerRow];
	[queryGroup addHasSectionObject:headerSection];

	RptqDocumentSection *footerSection = [RptqDocumentSection newDocumentSectionOfType:MADDocumentSectionTypeGroupFooter forManagedObjectContext:context];
	RptqDocumentSectionRows *footerRow = [RptqDocumentSectionRows newDocumentSectionRowsForManagedObjectContext:context];
	footerRow.inSection = footerSection;
	footerSection.hasRows = [NSMutableOrderedSet orderedSetWithObject:footerRow];
	[queryGroup addHasSectionObject:footerSection];

	RptqDocument *document = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	[document.hasDatabaseSchemas.anyObject.hasQueries.anyObject addHasQueryGroupsObject:queryGroup];
}

- (void)removeGroupWitObjectID:(int64_t)groupID
	 fromManagedObjectContext:(RptqStoreContext *)managedObjectContext {
	RptqQueryGroup *group = (RptqQueryGroup *)[managedObjectContext objectForEntity:NSStringFromClass([RptqQueryGroup class]) identifier:groupID];
	if (group == nil) return;

	RptqQuery *query = group.inQuery;
	for (RptqDocumentSection *section in group.hasSection.allObjects) {
		[group removeHasSectionObject:section];
	}
	[query removeHasQueryGroupsObject:group];
	[managedObjectContext deleteObject:group error:NULL];

	NSSortDescriptor *sort = [NSSortDescriptor sortDescriptorWithKey:NSStringFromSelector(@selector(weight)) ascending:YES];
	int16_t counter = 0;
	for (RptqQueryGroup *sortedGroup in [query.hasQueryGroups sortedArrayUsingDescriptors:@[sort]]) {
		sortedGroup.weight = counter;
		counter++;
	}
}

- (void)deleteDatafieldsRelatedToTable:(int64_t)deleatedTableObjectID
							 inContent:(RptqStoreContext *)context {
	for (RptqDocumentElement *documentObject in [context objectsForEntity:NSStringFromClass([RptqDocumentElement class])]) {
		RptqQueryField *boundField = nil;
		if ([documentObject isKindOfClass:[RptqDocumentElementLabelDataField class]]) {
			boundField = ((RptqDocumentElementLabelDataField *)documentObject).referencesQueryField;
		} else if ([documentObject isKindOfClass:[RptqDocumentElementImage class]]) {
			boundField = ((RptqDocumentElementImage *)documentObject).referencesField;
		} else {
			continue;
		}
		if (boundField.inQueryTable.identifier != deleatedTableObjectID) continue;
		RptqDocumentSectionRows *sectionRow = documentObject.inSectionRow;
		NSMutableOrderedSet *hasObjects = sectionRow.hasObjects.mutableCopy;
		[hasObjects removeObject:documentObject];
		sectionRow.hasObjects = hasObjects;
		[context deleteObject:documentObject error:NULL];
	}
}

- (void)deleteAggregateFieldRelatedToTable:(int64_t)deleatedTableObjectID
								 inContent:(RptqStoreContext *)context {
	for (RptqDocumentElement *documentObject in [context objectsForEntity:NSStringFromClass([RptqDocumentElement class])]) {
		if (![documentObject isKindOfClass:[RptqDocumentElementAggregate class]]) continue;
		if (((RptqDocumentElementAggregate *)documentObject).aggregateField.inQueryTable.identifier != deleatedTableObjectID) continue;
		RptqDocumentSectionRows *sectionRow = documentObject.inSectionRow;
		NSMutableOrderedSet *hasObjects = sectionRow.hasObjects.mutableCopy;
		[hasObjects removeObject:documentObject];
		sectionRow.hasObjects = hasObjects;
		[context deleteObject:documentObject error:NULL];
	}
}

- (void)deleteAllQueryLinksInContent:(RptqStoreContext *)context {
	RptqDocument *document = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqQuery *query = document.hasDatabaseSchemas.anyObject.hasQueries.anyObject;
	for (RptqQueryLinks *link in query.hasQueryLinks.allObjects) {
		[query removeHasQueryLinksObject:link];
		[context deleteObject:link error:NULL];
	}
}

- (void)deleteAllQueryPredicatesInContent:(RptqStoreContext *)context {
	RptqDocument *document = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqQuery *query = document.hasDatabaseSchemas.anyObject.hasQueries.anyObject;
	for (RptqQueryPredicate *predicate in query.hasQueryPredicate.allObjects) {
		[query removeHasQueryPredicateObject:predicate];
		[context deleteObject:predicate error:NULL];
	}
}

- (void)invalidateQueryAndModelCaches {
	_mainQuery = nil;
	_activeDocumentModel = nil;
	if (!_hasExplicitPaperType) {
		_paper = nil;
	}
}

@end
