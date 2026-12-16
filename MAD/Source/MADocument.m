//
//  MADocument.m
//  Reports
//
//  Created by Michael Thomason on 11/9/12.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#include <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <Foundation/NSLock.h>
#import "MADocument.h"
#import <MAD/RptqStoreContext.h>
#import "MADModel.h"
#import "MADModelDocument.h"
#import "MADModelDatabase.h"
#import "MADImageThumbnail.h"
#import "MADArchiveManager.h"
#import "MADDocumentStore.h"
#import "RptqStoreContext.h"
#import "MADNotificationFileUpdate.h"
#import "RptqDataHelper.h"
#import "MADDesignerViewer.h"
#import "MADDesignerLayout.h"
#import "MADDesignerQuery.h"
#import "MADDocumentProtocol.h"
#import "MADocumentDesignerProtocol.h"
#import "MADSectionLayoutManager.h"
#import "MADQueryFull.h"
#import "MADRefreshTelemetry.h"
#import "MADConstants.h"
#import "MADocumentState.h"
#import "MADReportFormatter.h"
#import "MADDocumentRenderDataSource.h"
#import "MADNotificationDidFormatPage.h"
#import "RptqDocument.h"
#import "RptqBorder.h"
#import "RptqAlignment.h"
#import "RptqDocument+Extras.h"
#import "RptqQueryLinks.h"
#import "RptqQueryPredicate.h"
#import "RptqDatabase.h"
#import "RptqDatabase+Extras.h"
#import "RptqDocumentSection.h"
#import "RptqDocumentSection+Extras.h"
#import "RptqDocumentSectionRows.h"
#import "RptqDocumentSectionRows+Extras.h"
#import "RptqDatabaseSchemaTable.h"
#import "RptqDatabaseSchemaTable+Extras.h"
#import "RptqDatabaseSchemaField.h"
#import "RptqDatabaseSchemaField+Extras.h"
#import "RptqDatabaseCredentals.h"
#import "RptqDatabaseCredentals+Extras.h"
#import "RptqDocumentElementLabelDataField.h"
#import "RptqQuery.h"
#import "RptqQuery+Extras.h"
#import "RptqTextStyle.h"
#import "RptqQueryGroup.h"
#import "RptqQueryGroup+Extras.h"
#import "RptqQueryTable.h"
#import "RptqQueryTable+Extras.h"
#import "RptqQueryField.h"
#import "RptqQueryField+Extras.h"
#import "RptqDocumentElementLabel.h"
#import "RptqDocumentElementAggregate.h"
#import "RptqDocumentElement+Extras.h"
#import "RptqDocumentSectionEnumerator.h"
#import "RptqDocumentSectionRows.h"
#import "MADParameters+QueryCacheAggregate.h"
#import "NSPredicate+Creators.h"
#import "MADDatabase+Constructor.h"
#import "MADDatabaseConnection+Constructor.h"
#import "MADQuery+Extras.h"
#import <MADFoundation/madlog.h>

#import <MADFoundation/MADDataTableType.h>
#import <MADFoundation/MADDataTable.h>
#import <MADFoundation/MADCredential.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/MADStringUtilities.h>

#import <MADAPI/MADQuery.h>
#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADQueryType.h>
#import <MADAPI/MADAliases.h>
#import <MADAPI/MADDatabaseResultsProtocol.h>
#import <MADAPI/MADDatabaseConnection.h>

#import <MADFileManager/MADFileUtilities.h>

#import <MADSqlite3/MADArrayCaching.h>
#import <MADSqlite3/MADDataTableFast.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>

#import <MADCocoaExtensions/NSError+Constructors.h>
#import <MADCocoaExtensions/CGGeometry+Extras.h>

#import <Foundation/NSEnumerator.h>

#import <UIKit/UIPrintPaper.h>

#import <setjmp.h>

typedef void (^MTCompletionHandlerSuccess)(BOOL success);


NSString * const MADMimeType									= @"application/vnd.everydayapps.mad";
NSString * const MADDocumentInfoKeyThumbnail					= @"thumbnail";

static NSString * const MADDocumentInfoKeyVersion				= @"version";
static NSString * const MADDocumentInfoKeyGenerator				= @"generator";

static NSString * const MADDocumentTypeUtiMad					= @"com.everydayapps.productivity.mad";

void fail(char *, const char *, int);
void msg(const char *);
void madwarn(char *,  const char *);

void fail(char *__unused err, const char *__unused err2, int __unused n) { }
void msg(const char *__unused err) { }
void madwarn(char *__unused err,  const char *__unused err2) { }

@interface MADocument () <MADReportFormatterDataSource, MADCacheProtocol, MADDatabaseResultsProtocol, MADocumentDesignerProtocol>

@property (readwrite, nonatomic, strong) MADReportFormatter *printingReportFormatter;

// The render half's reads, held once and shared with MADHeadlessDocument.
@property (nonatomic, strong) MADDocumentRenderDataSource *renderDataSource;

@property (nonatomic, readwrite, strong) RptqDocument *activeDocumentModel;
@property (nonatomic, readwrite, strong) RptqStoreContext *storeContext;

@property (nonatomic, readwrite, strong) NSMutableDictionary *extraInformation;
@property (nonatomic, readwrite, strong) UIImage *thumbnail;

@property (nonatomic, readwrite, strong) MADDataTableFast *dataTable;
@property (nonatomic, assign) BOOL suppressCacheLoad;
@property (nonatomic, readwrite, strong, nullable) MADDataResult *currentResult;
@property (nonatomic, readwrite, strong, nullable) MADDataResult *pendingResult;
@property (nonatomic, readwrite, copy) NSDictionary<NSNumber *, MADDataResult *> *nodeResults;
@property (nonatomic, readwrite, strong) MADDatabase *database;
@property (nonatomic, readwrite, strong) MADQueryFull *mainQuery;

@property (nonatomic, readwrite, strong) NSMutableDictionary <NSNumber *, MADSectionLayoutManager *> *sectionLayoutManagers;

@property (nonatomic, readwrite, strong) MADModelDocument *documentModel;
@property (nonatomic, readwrite, strong) MTPaper *paper;
@property (nonatomic, readwrite, assign) BOOL hasExplicitPaperType;
@property (nonatomic, readwrite, assign) MTPaperType explicitPaperType;

@property (nonatomic, readwrite, copy) NSURL *urlDataTableCache;
// The latest explicitly saved destination.  UIDocument's fileURL is readonly and
// this document owns its own writing, so Save As records its target here for a
// later save or close.
@property (nonatomic, readwrite, copy, nullable) NSURL *saveTargetURL;
// Where this document's files are (the guts, the store inside them, the cache): the
// same layout MADHeadlessDocument uses, stated once in MADDocumentStore.
@property (nonatomic, readwrite, strong) MADDocumentStore *documentStore;

@property (nonatomic, readwrite, strong) MADDesignerQuery *designerQuery;
@property (nonatomic, readwrite, strong) MADDesignerLayout *designerLayout;
@property (nonatomic, readwrite, strong) MADDesignerViewer *designerViewer;
@property (nonatomic, strong) NSRecursiveLock *publicationGateLock;
@property (nonatomic, strong) NSRecursiveLock *publicationStateLock;

@end

@implementation MADocument
@synthesize renderQueryIdentifier = _renderQueryIdentifier;

@dynamic filename;
@dynamic refreshed;

@synthesize sectionLayoutManagers = _sectionLayoutManagers;
@synthesize database = _database;
@synthesize dataTable = _dataTable;
@synthesize reportFormatter = _reportFormatter;
@synthesize cachedData = _cachedData;
@synthesize currentResult = _currentResult;
@synthesize pendingResult = _pendingResult;
@synthesize nodeResults = _nodeResults;

#pragma mark -
#pragma mark Adjust

- (NSUInteger)numberOfPages {
	return _reportFormatter != nil ? _reportFormatter.numberOfPages : 0;
}

- (MADDataTableFast *)dataTable {
	[_publicationStateLock lock];
	MADDataTableFast *table = _dataTable;
	[_publicationStateLock unlock];
	return table;
}

- (void)setDataTable:(MADDataTableFast *)dataTable {
	[_publicationStateLock lock];
	_dataTable = dataTable;
	[_publicationStateLock unlock];
}

- (NSUInteger)numberOfResults {
	MADDataTableFast *table = self.dataTable;
	return table != nil ? table.rowCounter : 0;
}

// -paper, not _paper.  The ivar stays nil until the lazy -paper accessor builds it from
// activeDocumentModel.paperType, so reading the ivar answered {0, 0} to whoever asked first.
// A zero layout size makes PrintableHeightForPage negative and the formatter starts a new
// page on every row -- 3503 rows produced 11602 pages for the CLI, which is the only caller
// that asks before something else has touched -paper.  See docs/project/registers/BUGS.md.
- (CGSize)paperSize {
	return self.paper.paperSize;
}

- (BOOL)didRefresh {
	return _reportFormatter.didRefresh;
}

- (void)setRefreshed:(BOOL)refreshed {
	os_log_debug(OS_LOG_DEFAULT, "%s: refreshed=%d formatter=%p",
				 __PRETTY_FUNCTION__, refreshed, _reportFormatter);
	_reportFormatter.didRefresh = refreshed;
}

- (void)formatContentChange {
	[self.reportFormatter format:self.paperSize contentChanged:YES];
}

- (void)format {
	[self.reportFormatter format:self.paperSize contentChanged:NO];
}

#pragma mark -
#pragma mark NSObject

- (void)dealloc {
	[RptqDataHelper cleanup];
	_thumbnail = nil;
}

- (void)resetCache {
	[_publicationGateLock lock];
	MADDataTableFast *datatable = [[MADDataTableFast alloc] initWithId:self.documentStore.cacheNamespaceHash];
	datatable.cacheDelegate = self;
	if (self.suppressCacheLoad) {
		self.dataTable = datatable;
		self.currentResult = nil;
		self.nodeResults = nil;
		[_renderDataSource clearImplicitPin];
		[_publicationGateLock unlock];
		return;
	}
	NSError *error = nil;
	NSURL *cacheURL = self.urlDataTableCache;
	BOOL loaded = [datatable loadFromCacheWithUrl:cacheURL error:&error];
	if (error != nil && error.code != -215) {
		os_log_error(GetMadLog(), "Error: %@", error);
	}
	MADDataResult *loadedResult = loaded ? [MADDataResult resultWithDataTable: datatable
																columnMapURL: cacheURL] : nil;
	if (loadedResult != nil) {
		MADRefreshTelemetry *telemetry = MADRefreshTelemetryReadSidecar(loadedResult.identifier,
			cacheURL.URLByDeletingLastPathComponent);
		if (telemetry != nil && [telemetry.generationIdentifier isEqualToString: loadedResult.identifier]) {
			loadedResult.refreshTelemetry = telemetry;
		}
	}
	self.dataTable = datatable;
	self.currentResult = loadedResult;
	self.nodeResults = nil;
	[_renderDataSource clearImplicitPin];
	[_publicationGateLock unlock];
}

#pragma mark - Publication

- (MADDataResult *)currentResult {
	[_publicationStateLock lock];
	MADDataResult *result = _currentResult;
	[_publicationStateLock unlock];
	return result;
}

- (void)setCurrentResult:(MADDataResult *)result {
	[_publicationStateLock lock];
	_currentResult = result;
	[_publicationStateLock unlock];
}

- (MADDataResult *)pendingResult {
	[_publicationStateLock lock];
	MADDataResult *result = _pendingResult;
	[_publicationStateLock unlock];
	return result;
}

- (void)setPendingResult:(MADDataResult *)result {
	[_publicationStateLock lock];
	_pendingResult = result;
	[_publicationStateLock unlock];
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

- (MADDataResult *)beginRefreshResultWithError:(NSError * __autoreleasing *)error {
	[_publicationGateLock lock];
	// Establish the last published result from the cache before staging the next
	// one, so a failed refresh has something to leave usable.
	if (self.currentResult == nil) {
		[self resetCache];
	}

	NSString *generation = NSUUID.UUID.UUIDString;
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId: self.documentStore.cacheNamespaceHash];
	table.cacheFileIdentifier = generation;
	table.cacheDelegate = self;
	NSURL *columnMapURL = [self.cachedFilesDirectory URLByAppendingPathComponent:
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

	NSError *writeError = nil;
	if (![pendingResult.dataTable cacheWithUrl: pendingResult.columnMapURL error: &writeError]) {
		if (error != NULL) *error = writeError ?: [NSError errorWithDomain: NSStringFromClass([self class]) code: 2 userInfo: nil];
		return NO;
	}

	NSData *columnMap = [NSData dataWithContentsOfURL: pendingResult.columnMapURL options: 0 error: &writeError];
	if (columnMap == nil) {
		if (error != NULL) *error = writeError ?: [NSError errorWithDomain: NSStringFromClass([self class]) code: 3 userInfo: nil];
		return NO;
	}

	NSURL *rowDatabaseURL = pendingResult.rowDatabaseURL;
	if (rowDatabaseURL == nil || ![[NSFileManager defaultManager] fileExistsAtPath: rowDatabaseURL.path]) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: NSStringFromClass([self class])
										  code: 4
									  userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"The refreshed row table was not written.", @"The staged row file is missing.") }];
		}
		return NO;
	}

	NSDate *publishedAt = [NSDate date];
	MADRefreshTelemetry *publishedTelemetry = nil;
	NSURL *telemetryDirectory = pendingResult.columnMapURL.URLByDeletingLastPathComponent;
	if (telemetry != nil) {
		NSMutableArray<NSString *> *nodeIdentifiers = [NSMutableArray array];
		NSArray<NSNumber *> *nodeKeys = [[nodeResults allKeys] sortedArrayUsingSelector: @selector(compare:)];
		for (NSNumber *key in nodeKeys) {
			MADDataResult *node = nodeResults[key];
			if (node.identifier.length > 0) [nodeIdentifiers addObject: node.identifier];
		}
		publishedTelemetry = [[telemetry telemetryBySettingPublishedAt: publishedAt]
			telemetryBySettingNodeGenerationIdentifiers: [nodeIdentifiers copy]];
		NSError *telemetryError = nil;
		if (!MADRefreshTelemetryWriteSidecar(publishedTelemetry, telemetryDirectory, &telemetryError)) {
			if (error != NULL) {
				*error = telemetryError ?: [NSError errorWithDomain: NSStringFromClass([self class]) code: 8 userInfo: nil];
			}
			return NO;
		}
	}

	[_publicationGateLock lock];
	[_publicationStateLock lock];
	BOOL isStaged = (_pendingResult == pendingResult);
	[_publicationStateLock unlock];
	if (!isStaged) {
		if (publishedTelemetry != nil) {
			MADRefreshTelemetryRemoveSidecar(pendingResult.identifier, telemetryDirectory);
		}
		[_publicationGateLock unlock];
		if (error != NULL) {
			*error = [NSError errorWithDomain: NSStringFromClass([self class])
										  code: 7
									  userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"A newer refresh superseded the staged result; it was not published.", @"Stale publication refused.") }];
		}
		return NO;
	}

	// The commit point: the stable column map now points at the staged row file.
	if (![self writePublishedColumnMapData: columnMap
									toURL: self.urlDataTableCache
									error: &writeError]) {
		if (publishedTelemetry != nil) {
			MADRefreshTelemetryRemoveSidecar(pendingResult.identifier, telemetryDirectory);
		}
		[_publicationGateLock unlock];
		if (error != NULL) *error = writeError ?: [NSError errorWithDomain: NSStringFromClass([self class]) code: 5 userInfo: nil];
		return NO;
	}

	pendingResult.refreshTelemetry = publishedTelemetry;
	for (NSNumber *key in nodeResults) {
		nodeResults[key].refreshTelemetry = publishedTelemetry;
	}
	MADDataResult *published = [[MADDataResult alloc] initWithIdentifier: pendingResult.identifier
																dataTable: pendingResult.dataTable
														   rowDatabaseURL: pendingResult.rowDatabaseURL
															 columnMapURL: self.urlDataTableCache];
	published.refreshTelemetry = publishedTelemetry;

	[_publicationStateLock lock];
	MADDataResult *previousResult = _currentResult;
	NSDictionary<NSNumber *, MADDataResult *> *previousNodes = _nodeResults;
	_dataTable = pendingResult.dataTable;
	_currentResult = published;
	if (nodeResults != nil) {
		_nodeResults = [nodeResults copy];
	}
	_pendingResult = nil;
	_suppressCacheLoad = NO;
	[_publicationStateLock unlock];

	[[NSFileManager defaultManager] removeItemAtURL: pendingResult.columnMapURL error: NULL];
	NSMutableSet<NSString *> *protectedIdentifiers = [NSMutableSet set];
	void (^protectResult)(MADDataResult *) = ^(MADDataResult *result) {
		if (result.identifier.length > 0) [protectedIdentifiers addObject: result.identifier];
	};
	protectResult(previousResult);
	protectResult(published);
	protectResult(self.renderDataSource.result);
	for (MADDataResult *node in previousNodes.allValues) protectResult(node);
	for (MADDataResult *node in self.nodeResults.allValues) protectResult(node);
	MADRefreshPruneSupersededGenerationFiles(telemetryDirectory, [protectedIdentifiers copy]);
	[_publicationGateLock unlock];
	return YES;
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
	MADDataTableFast *table = pending.dataTable;
	[table closeConnections];
	pending = nil;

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

- (void)updateDatabaseWithConnection:(MADDatabaseConnection *)databaseConnection {
	MADDatabase *database = [MADDatabase newDatabaseWithConnection:databaseConnection];
	self.database = database;
}

- (void)removeObservers {
	
	[[NSNotificationCenter defaultCenter] removeObserver: self
													name: RptqStoreContextObjectsDidChangeNotification
												  object: self.managedObjectContext];
	
	[[NSNotificationCenter defaultCenter] removeObserver: self
													name: RptqStoreContextDidSaveNotification
												  object: self.managedObjectContext];
	
	[[NSNotificationCenter defaultCenter] removeObserver: self
													name: RptqStoreContextWillSaveNotification
												  object: self];
	
	[[NSNotificationCenter defaultCenter] removeObserver: self
													name: UIDocumentStateChangedNotification
												  object: self];
	
}

#pragma mark -
#pragma mark Initalization

+ (instancetype)newManagedDocumentForURL:(NSURL *)url {
	id document = [[self alloc] initWithFileURL:url];
	return document;
}

- (instancetype)initWithFileURL:(NSURL *)url {
	return [self initWithFileURL:url andDatabaseConnection:nil];
}

- (instancetype)initWithFileURL:(NSURL *)url andDatabaseConnection:(MADDatabaseConnection *)databaseConnection {
	if (self = [super initWithFileURL:url]) {
		
		_autosaveEnabled = YES;
		_saveTargetURL = url.copy;
		_documentStore = [MADDocumentStore storeForDocumentURL: url];
		_publicationGateLock = [[NSRecursiveLock alloc] init];
		_publicationStateLock = [[NSRecursiveLock alloc] init];
		
		NSUInteger dataTableIdHash = self.documentStore.cacheNamespaceHash;
		
		MADDataTableFast *datatable = [[MADDataTableFast alloc] initWithId:dataTableIdHash];
		datatable.cacheDelegate = self;
		
		NSString *cacheName = [datatable newFilenameMDCache];
		NSURL *cacheUrl = [self newUrlCacheForFilename:cacheName];
		self.urlDataTableCache = cacheUrl;
		
		NSError *error = nil;
		BOOL loaded = [datatable loadFromCacheWithUrl:cacheUrl error:&error];
		if (error != nil) {
			os_log_error(GetMadLog(), "Error: %@", error);
		}
		self.dataTable = datatable;
		MADDataResult *loadedResult = loaded ? [MADDataResult resultWithDataTable: datatable
																	columnMapURL: cacheUrl] : nil;
		if (loadedResult != nil) {
			MADRefreshTelemetry *telemetry = MADRefreshTelemetryReadSidecar(loadedResult.identifier,
				cacheUrl.URLByDeletingLastPathComponent);
			if (telemetry != nil && [telemetry.generationIdentifier isEqualToString: loadedResult.identifier]) {
				loadedResult.refreshTelemetry = telemetry;
			}
		}
		self.currentResult = loadedResult;
		
		MADocumentState *documentState = [[MADocumentState alloc] init];
		self.documentStatus = documentState;
		
		NSMutableDictionary *extraInfo = [[NSMutableDictionary alloc] initWithCapacity: 3];
		self.extraInformation = extraInfo;
		
		if (databaseConnection != nil) {
			_database = [MADDatabase newDatabaseWithConnection: databaseConnection];
		}
		_database.delegate = self;
		// These Core Data notifications are not posted by the portable store yet, and
		// `object:` used to name the managed-object context -- which opened the store
		// lazily during init, right before the create flow's cleanup deleted it out
		// from under the open handle.  Register against nil and let the handlers
		// filter on the document's own store context, so a Core Data context in
		// another part of the process (a legacy conversion, say) cannot mark this
		// document dirty.
		[[NSNotificationCenter defaultCenter] addObserver: self
												 selector: @selector(handleManagedObjectContextDidChange:)
													 name: RptqStoreContextObjectsDidChangeNotification
												   object: nil];

		[[NSNotificationCenter defaultCenter] addObserver: self
												 selector: @selector(handleManagedObjectContextDidSave:)
													 name: RptqStoreContextDidSaveNotification
												   object: nil];

		[[NSNotificationCenter defaultCenter] addObserver: self
												 selector: @selector(handleManagedObjectContextWillSave:)
													 name: RptqStoreContextWillSaveNotification
												   object: nil];
		
		[[NSNotificationCenter defaultCenter] addObserver: self
												 selector: @selector(handleDocumentStateChanged:)
													 name: UIDocumentStateChangedNotification
												   object: self];
	}
	return self;
}

- (MADDesignerQuery *)designerQuery {
	if (_designerQuery == nil) {
		MADDesignerQuery *designerQuery = [[MADDesignerQuery alloc] init];
		designerQuery.delegate = self;
		_designerQuery = designerQuery;
	}
	return _designerQuery;
}
- (MADDesignerLayout *)designerLayout {
	if (_designerLayout == nil) {
		MADDesignerLayout *designerLayout = [[MADDesignerLayout alloc] init];
		designerLayout.delegate = self;
		_designerLayout = designerLayout;
	}
	return _designerLayout;
}
- (MADDesignerViewer *)designerViewer {
	if (_designerViewer == nil) {
		MADDesignerViewer *designerViewer = [[MADDesignerViewer alloc] init];
		designerViewer.delegate = self;
		_designerViewer = designerViewer;
	}
	return _designerViewer;
}

#pragma mark -
#pragma mark Static Helpers

+ (void)close:(MADocument *)document
   completion:(void (^)(BOOL success, NSURL *fileURL, NSURL *cleanupURL))completion  {
	
	MADocument *strongDocument = document;
	
	[strongDocument removeObservers];
	
	NSURL *fileURL = strongDocument.fileURL.copy;
	NSURL *gutsUrl = strongDocument.urlGuts.copy;
	
	if (strongDocument != nil) {
		void (^finishClose)(BOOL) = ^(BOOL successClose) {
			if (completion != nil) {
				completion(successClose, fileURL, gutsUrl);
			}
		};
		if (![NSThread isMainThread]) {
			[[NSOperationQueue mainQueue] addOperationWithBlock:^{
				[strongDocument closeWithCompletionHandler:^(BOOL successClose) {
					finishClose(successClose);
				}];
			}];
		} else {
			[strongDocument closeWithCompletionHandler:^(BOOL successClose) {
				finishClose(successClose);
			}];
		}
	} else {
		if (completion != nil) {
			completion(YES, fileURL, gutsUrl);
		}
	}
}

// Helpers

- (MADModelDocument *)documentModel {
	if (!_documentModel) {
		MADModelDocument *documentModel;
		documentModel = [[MADModelDocument alloc] initWithContext:self.storeContext];
		_documentModel = documentModel;
	}
	return _documentModel;
}

- (NSURL *)thumbnailURL {
	NSString *name = self.fileURL.lastPathComponent.stringByDeletingPathExtension;
	return [MADURLFactory newURLThumbnailForHandle: name
								  andRetinaDisplay: YES];
}

- (NSURL *)urlDataTableCache {
	NSString *cacheName = [self.dataTable newFilenameMDCache];
	return [self newUrlCacheForFilename:cacheName];
}

- (NSURL *)newUrlCacheForFilename:(NSString *)filename {
	return [self.cachedFilesDirectory URLByAppendingPathComponent: filename
													  isDirectory: NO];
}

- (NSURL *)urlGuts {
	return self.documentStore.gutsURL;
}

- (NSURL *)urlMetaPlaylist {
	return self.documentStore.metadataURL;
}

#pragma mark -
#pragma mark MADCacheProtocol

- (NSURL *)cachedFilesDirectory {
	return self.documentStore.cacheDirectory;
}

#pragma mark -
#pragma mark UIDocument

- (NSDictionary <NSNumber *, NSNumber *> *)layoutHeightsBySectionKey {
	NSMutableDictionary *layoutHeights = [[NSMutableDictionary alloc] initWithCapacity:self.sectionLayoutManagers.count];
	[self.sectionLayoutManagers enumerateKeysAndObjectsUsingBlock: ^(NSNumber *key, MADSectionLayoutManager *manager, BOOL *__unused stop) {
		layoutHeights[key] = @(manager.size.height);
		
	}];
	return layoutHeights;
}

#pragma mark -
#pragma mark Reading

/// Reading MADocument has the following steps:
/// 1. Unarchive the MAD file; it's a bzip2 tar.
/// 2. Read the document definition: the portable store, converting a legacy Core Data
///    store on first open.
/// 3. Read the metadata beside it (meta.plist and the thumbnail).
///
/// UIDocument calls this from -openWithCompletionHandler:, which is how the app and
/// the CLI open a document.

- (BOOL)readFromURL:(NSURL *)url error:(NSError * __autoreleasing *)outError {

	BOOL success = NO;
	if (url.pathExtension.length > 0 &&
		[url.pathExtension caseInsensitiveCompare: MADFileExtentionMobleApplicationDocument] == NSOrderedSame) {
		MADArchiveManager *archiveManager = [[MADArchiveManager alloc] initWithFileWrapperURL: self.urlGuts
																				   archiveURL: url];
		NSError *archiveError = nil;
		success = [archiveManager unarchiveWithError:&archiveError];
		if (!success) {
			os_log_error(GetMadLog(), "%s: Document unarchive failed.", __PRETTY_FUNCTION__);
			if (archiveError != nil && outError != NULL) {
				*outError = archiveError;
			}
		}
	}

	// The document definition lives in the portable store; a legacy document still holds
	// a Core Data store, which is converted to the portable form on first open.
	if (success) {
		NSError *error = nil;
		success = [self openPortableStoreWithError:&error];
		if (success) [self readDocumentMetadata];
		if (!success && error != nil && outError != NULL) {
			*outError = error;
		}
	}
	return success;
}

/// The metadata UIDocument does not know about: the thumbnail, and the small
/// version/generator plist UIManagedDocument used to read as "additional content".
- (void)readDocumentMetadata {

	NSData *imageData = nil;
	NSString *thumbnailPath = self.thumbnailURL.path;
	if (thumbnailPath != nil && [[NSFileManager defaultManager] fileExistsAtPath:thumbnailPath]) {
		imageData = [NSData dataWithContentsOfURL:self.thumbnailURL
										  options:NSDataReadingUncached
											error:NULL];
	}
	if (imageData != nil) {
		self.extraInformation[@"thumbnail@2x.png"] = [UIImage imageWithData:imageData];
	}

	NSDictionary *metadata = [[NSDictionary alloc] initWithContentsOfURL:self.urlMetaPlaylist];
	NSString *generator = metadata[MADDocumentInfoKeyGenerator];
	NSNumber *version = metadata[MADDocumentInfoKeyVersion];
	self.extraInformation[MADDocumentInfoKeyGenerator] = generator ?: @"MAD Designer";
	self.extraInformation[MADDocumentInfoKeyVersion] = version ?: @1.0;
}

- (BOOL)openPortableStoreWithError:(NSError * __autoreleasing *)error {
	return [self.documentStore openWithError: error];
}

#pragma mark -
#pragma mark Error handling

- (void)handleError:(NSError *)error userInteractionPermitted:(BOOL)userInteractionPermitted {
	[super handleError:error userInteractionPermitted:userInteractionPermitted];
	
	os_log_error(GetMadLog(), "MADocument Error (Show UI %s): %s\n\t%s", userInteractionPermitted ? "YES" : "NO", error.localizedFailureReason.UTF8String, error.localizedDescription.UTF8String);

	// NSDetailedErrorsKey is Core Data's; the framework no longer links it, and the
	// key is just this string.  Errors that do not carry it simply log nothing more.
	NSArray *detailErrors = [error.userInfo objectForKey:@"NSDetailedErrors"];
	if (detailErrors.count > 0) {
		for (NSError *detailError in detailErrors) {
			os_log_error(GetMadLog(), "  Error: %@\n\t%@", detailError.localizedFailureReason, detailError.localizedDescription);
		}
	}
}

#pragma mark -
#pragma mark Writing

// UIDocument's file-wrapper save is replaced by the store-and-archive path: the
// document definition lives in the portable store, and everything else in the guts
// directory.  `contents` is the file-wrapper contents UIDocument's machinery would
// carry, which the portable store does not have; it is ignored, and the store write
// below is the save.
static BOOL MADocumentURLsReferToSamePath(NSURL *left, NSURL *right) {
	if (left == nil || right == nil) return NO;
	return [left.path.stringByStandardizingPath isEqualToString: right.path.stringByStandardizingPath];
}

// UIDocument's fileURL is readonly and stays on the URL the document was opened
// from even after a Save As.  An internal overwrite request naming the stale
// original URL is redirected to the saved-as target; an explicit destination
// (including a deliberate Save As back to the original) is honored.
- (NSURL *)resolvedSaveTargetForRequestedURL:(NSURL *)requestedURL
								   operation:(UIDocumentSaveOperation)operation {
	NSURL *savedTarget = self.saveTargetURL;
	if (requestedURL == nil) return savedTarget ?: self.fileURL;
	if (operation == UIDocumentSaveForOverwriting && savedTarget != nil && self.fileURL != nil &&
		!MADocumentURLsReferToSamePath(savedTarget, self.fileURL) &&
		MADocumentURLsReferToSamePath(requestedURL, self.fileURL)) {
		return savedTarget;
	}
	return requestedURL;
}

- (BOOL)writeContents:(id)__unused contents
			  toURL:(NSURL *)absoluteURL
	forSaveOperation:(UIDocumentSaveOperation)saveOperation
 originalContentsURL:(NSURL *)__unused absoluteOriginalContentsURL
			   error:(NSError * __autoreleasing *)outError {
	NSURL *target = [self resolvedSaveTargetForRequestedURL:absoluteURL operation:saveOperation];
	return [self writeStoreAndArchiveToURL:target error:outError];
}

- (BOOL)writeContents:(id)__unused contents
		andAttributes:(NSDictionary *)__unused additionalFileAttributes
		  safelyToURL:(NSURL *)url
	 forSaveOperation:(UIDocumentSaveOperation)saveOperation
				error:(NSError * __autoreleasing *)outError {
	NSURL *target = [self resolvedSaveTargetForRequestedURL:url operation:saveOperation];
	return [self writeStoreAndArchiveToURL:target error:outError];
}

// UIDocument's save machinery is built around the file-wrapper model; the document's
// persistence is the portable store plus the archive, so the save is that, directly.
- (void)saveToURL:(NSURL *)url
 forSaveOperation:(UIDocumentSaveOperation)__unused saveOperation
completionHandler:(void (^ __nullable)(BOOL))completionHandler {
	NSURL *target = url ?: (self.saveTargetURL ?: self.fileURL);
	BOOL success = [self writeStoreAndArchiveToURL:target error:NULL];
	if (success) {
		self.saveTargetURL = target;
		// UIDocument's own save machinery records the write this way; without the
		// modification date the document state stays Closed and the close flow
		// treats it as already closed, skipping its save.
		[self setFileModificationDate:[NSDate date]];
		[self updateChangeCount:UIDocumentChangeCleared];
	}
	if (completionHandler != nil) completionHandler(success);
}

// Closing is the final save (if anything changed), releasing the store, and then
// UIDocument's own bookkeeping: the state transitions, the autosave timer and the
// file presenter UIDocument registers while open.  The document's persistence is the
// portable store plus the archive, so the save is done here rather than through
// UIDocument's file-wrapper machinery.
- (void)closeWithCompletionHandler:(void (^ __nullable)(BOOL))completionHandler {
	BOOL success = YES;
	if (self.hasUnsavedChanges) {
		NSError *error = nil;
		success = [self writeStoreAndArchiveToURL:(self.saveTargetURL ?: self.fileURL) error:&error];
		if (!success) {
			os_log_error(GetMadLog(), "Error saving before close: %s", (error.localizedDescription ?: @"unknown error").UTF8String);
		} else {
			[self setFileModificationDate:[NSDate date]];
			[self updateChangeCount:UIDocumentChangeCleared];
		}
	}
	[self.documentStore close];

	// A document that was never opened through UIDocument (or is already closed) has
	// no file presenter to release and no state to move, and UIDocument's close
	// machinery does not call back for it.  Report the close directly; the state is
	// already Closed.
	if (self.documentState == UIDocumentStateClosed) {
		if (completionHandler != nil) completionHandler(success);
		return;
	}

	[super closeWithCompletionHandler:^(BOOL superSuccess) {
		if (completionHandler != nil) completionHandler(success && superSuccess);
	}];
}

/// The document's one write: save the store context, write the metadata plist, and
/// archive the guts directory to the requested destination.  A composed document
/// (one with an explicit root) saves at store revision 3 and archives as container
/// 1.1, the same as the headless writer.  Save As names a different URL; the
/// previous document is never written by it.
- (BOOL)writeStoreAndArchiveToURL:(NSURL *)destinationURL
							error:(NSError * __autoreleasing *)outError {
	// A composed document has an explicit root query.  Check the document row
	// directly rather than through -activeDocumentModel, which asserts when the
	// document has not been inserted yet (the create flow saves before it does).
	NSArray *documents = [self.storeContext objectsForEntity:@"RptqDocument"];
	BOOL composed = (documents.count > 0 && [documents.lastObject valueForKey:@"rootQuery"] != nil);
	NSError *error = nil;
	BOOL saved = composed ? [self.storeContext saveComposed:&error] : [self.storeContext save:&error];
	if (!saved) {
		if (outError != nil) {
			*outError = error.copy;
		}
		return NO;
	}

	NSError *directoryError = nil;
	if (![[NSFileManager defaultManager] createDirectoryAtURL: self.urlGuts
											withIntermediateDirectories: YES
															 attributes: nil
																  error: &directoryError]) {
		if (outError != nil) { *outError = directoryError; }
		return NO;
	}
	[self writeDocumentMetadata];

	NSURL *target = destinationURL ?: (self.saveTargetURL ?: self.fileURL);
	if (target == nil) {
		if (outError != nil) {
			*outError = [NSError errorWithDomain: NSStringFromClass([self class])
											code: 20
										userInfo: @{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The document has no destination to save to.", @"Save error when no destination URL is available.") }];
		}
		return NO;
	}
	MADArchiveManager *archiveManager = [[MADArchiveManager alloc] initWithFileWrapperURL:self.urlGuts
																		   archiveURL:target];
	archiveManager.checkpointed = YES;
	archiveManager.composed = composed;
	archiveManager.madql = self.storeContext.store.isMADQLStore;
	NSError *archiveError = nil;
	if (![archiveManager archive:YES error:&archiveError]) {
		if (outError != nil) {
			*outError = archiveError ?: [NSError errorWithDomain: NSStringFromClass([self class])
															code: 21
														userInfo: @{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The document could not be written.", @"Save error when archiving fails without a detailed error.") }];
		}
		return NO;
	}
	BOOL targetChanged = self.saveTargetURL != nil &&
		!MADocumentURLsReferToSamePath(self.saveTargetURL, target);
	self.saveTargetURL = target;
	if (targetChanged) {
		[_publicationGateLock lock];
		// Relative sources resolve against the saved document's directory, so a
		// Save As to another location must rebuild the connection from the new
		// target on the next use.  The cache/publication namespace follows the new
		// document identity; a result from the old identity is not published under
		// it (and a cache at the destination may belong to the previous file there).
		[self discardPendingResult];
		self.database = nil;
		[self resetMainQuery];
		MADDataTableFast *oldTable = self.dataTable;
		[oldTable closeConnections];
		[self.documentStore rebindDocumentURL: target];
		MADDataTableFast *datatable = [[MADDataTableFast alloc] initWithId:self.documentStore.cacheNamespaceHash];
		datatable.cacheDelegate = self;
		self.urlDataTableCache = [self newUrlCacheForFilename:[datatable newFilenameMDCache]];
		self.dataTable = datatable;
		self.currentResult = nil;
		self.nodeResults = nil;
		[_renderDataSource clearImplicitPin];
		self.suppressCacheLoad = YES;
		[_publicationGateLock unlock];
	}
	return YES;
}

/// The version/generator plist that lives beside the store in the guts directory.
/// UIManagedDocument wrote this through -writeAdditionalContent:…; now the document
/// writes it as part of the save.  A failed write is logged and does not fail the
/// save, matching the old path's behaviour.
- (void)writeDocumentMetadata {

	if (self.extraInformation == nil) {
		self.extraInformation = [[NSMutableDictionary alloc] initWithCapacity:3];
	}
	NSNumber *version = self.extraInformation[MADDocumentInfoKeyVersion] ?: @1.0;
	NSString *generator = self.extraInformation[MADDocumentInfoKeyGenerator] ?: @"MAD Designer";
	self.extraInformation[MADDocumentInfoKeyVersion] = version;
	self.extraInformation[MADDocumentInfoKeyGenerator] = generator;

	NSDictionary<NSString *, id> *metadata = @{ MADDocumentInfoKeyVersion: version,
												MADDocumentInfoKeyGenerator: generator };
	if (![metadata writeToURL: self.urlMetaPlaylist atomically:NO]) {
		os_log_error(GetMadLog(), "Write to %@ failed", self.urlMetaPlaylist);
	}
}

- (NSDictionary *)fileAttributesToWriteToURL: (NSURL *)url
							forSaveOperation: (UIDocumentSaveOperation)saveOperation
									   error: (NSError * __autoreleasing *)outError {
	NSDictionary *fileAttributes;
	// The viewer's page view writes the thumbnail to the cache beside the
	// document; the Core Data-era -thumbnail property has no writer.  Read the
	// file when the property is empty so the Files app's icon is not always
	// blank.  The deprecated attribute keys stay behind the pragma below.
	UIImage *thumbnail = self.thumbnail;
	if (thumbnail == nil) {
		NSData *imageData = [NSData dataWithContentsOfURL:self.thumbnailURL
												  options:NSDataReadingUncached
													error:NULL];
		if (imageData != nil) thumbnail = [UIImage imageWithData:imageData];
	}
	if (thumbnail != nil) {
		thumbnail = thumbnail.copy;
		// NSThumbnail1024x1024SizeKey / NSURLThumbnailDictionaryKey are deprecated in
		// iOS 15; the replacement is a QuickLook thumbnail extension, which is a new
		// target rather than a substitution, so the attribute-based thumbnail is kept
		// for now.  See docs/project/registers/BUGS.md "The document thumbnail uses the deprecated QuickLook
		// file-attribute keys".
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
		NSDictionary *thumbnails = [[NSDictionary alloc] initWithObjectsAndKeys:
									thumbnail, NSThumbnail1024x1024SizeKey, nil];
		thumbnail = nil;

		fileAttributes = [[NSDictionary alloc] initWithObjectsAndKeys:
								thumbnails, NSURLThumbnailDictionaryKey, nil];
#pragma clang diagnostic pop
	} else {
		fileAttributes = @{};
	}
	
	
	return fileAttributes;
}


- (NSString *)fileNameExtensionForType: (NSString *)typeName
						 saveOperation: (UIDocumentSaveOperation)saveOperation {
	return MADFileExtentionMobleApplicationDocument;
}

- (void)autosaveWithCompletionHandler:(void (^ __nullable)(BOOL success))completion {
	if (!self.isAutosaveEnabled) {
		if (completion != nil) completion(NO);
		return;
	}
	// UIDocument's own autosave targets its readonly fileURL, which stays on the
	// original after Save As.  Save explicitly to the document's current target.
	NSURL *target = self.saveTargetURL ?: self.fileURL;
	if (target == nil) {
		if (completion != nil) completion(NO);
		return;
	}
	[self saveToURL:target forSaveOperation:UIDocumentSaveForOverwriting completionHandler:completion];
}

#pragma mark -
#pragma mark MADocument Overrides

- (void)setDatabase:(MADDatabase *)database {
	if (_database != database) {
		_database = database;
		_database.delegate = self;
		// The cached query compiles with the source's dialect; keep it in step
		// when the document reconnects through -updateDatabaseWithConnection:.
		_mainQuery.database = database;
	}
}

#pragma mark -
#pragma mark UIPrintInteractionControllerDelegate

- (void)printInteractionControllerWillPresentPrinterOptions:(UIPrintInteractionController *)ic { }
- (void)printInteractionControllerWillDismissPrinterOptions:(UIPrintInteractionController *)ic { }
- (void)printInteractionControllerDidPresentPrinterOptions:(UIPrintInteractionController *)ic { }
- (void)printInteractionControllerDidDismissPrinterOptions:(UIPrintInteractionController *)ic { }

- (void)printInteractionControllerWillStartJob:(UIPrintInteractionController *)controller {
	self.printingReportFormatter.dataDelegate = self;
	self.printingReportFormatter.layoutSize = controller.printPaper.paperSize;
	self.printingReportFormatter.marginUsingPrintableRect = controller.printPaper.printableRect;
	self.printingReportFormatter.didRefresh = YES;
	[self.printingReportFormatter format: controller.printPaper.paperSize
						  contentChanged: NO];
}

- (void)printInteractionControllerDidFinishJob:(UIPrintInteractionController *)controller {
	self.printingReportFormatter = nil;
}

- (void)updatePrintingReportFormatter {
	MADReportFormatter *reportFormatter = [MADReportFormatter newReportFormatterWithLayout: self
																				   options: MADReportFormatterOptionsMargin];
	reportFormatter.overrideIdentifier = @"madprinter";
	self.printingReportFormatter = reportFormatter;
}

#pragma mark -
#pragma mark Query Building

- (void)addQueryGroupWithQueryField: (int64_t)queryFieldObjectID
					   andSortOrder: (MADSortOrder)sortOrder; {

	RptqStoreContext *context = self.storeContext;
		
		RptqQueryField *queryField = (RptqQueryField *)[context objectForEntity:NSStringFromClass([RptqQueryField class]) identifier:queryFieldObjectID];
		RptqDocument *rptqDocument = [RptqDocument newDocumentReadFromManagedObjectContext: context];
		
		
		RptqQueryGroup *queryGroup = [RptqQueryGroup newQueryGroupQueryWithSortOrder: sortOrder
															 andManagedObjectContext: context];
		
		queryGroup.hasField = queryField;   //Retain cycle
		
		//Create group header (contains a retain cycle)
		RptqDocumentSection *headerSection = [RptqDocumentSection newDocumentSectionOfType: MADDocumentSectionTypeGroupHeader
																   forManagedObjectContext: context];

		RptqDocumentSectionRows *headerSectionRow = [RptqDocumentSectionRows newDocumentSectionRowsForManagedObjectContext:context];
		headerSectionRow.inSection = headerSection;
		
		NSMutableOrderedSet *headerSectionRows = [[NSMutableOrderedSet alloc] initWithObject: headerSectionRow];
		headerSection.hasRows = headerSectionRows;
		
		[queryGroup addHasSectionObject:headerSection];
		
		//Create group footer (contains a retain cycle)
		RptqDocumentSection *footerSection;
		footerSection = [RptqDocumentSection newDocumentSectionOfType: MADDocumentSectionTypeGroupFooter
											  forManagedObjectContext: context];
		RptqDocumentSectionRows *footerSectionRow;
		footerSectionRow = [RptqDocumentSectionRows newDocumentSectionRowsForManagedObjectContext: context];
		footerSectionRow.inSection = footerSection;
		
		NSMutableOrderedSet *footerSectionRows;
		footerSectionRows = [[NSMutableOrderedSet alloc] initWithObject: footerSectionRow];
		footerSection.hasRows = footerSectionRows;
		
		[queryGroup addHasSectionObject:footerSection];
		
		
		MADSectionLayoutManager *layoutManagerHeader;
		layoutManagerHeader = [[MADSectionLayoutManager alloc] initWithDocumentSection:headerSection];
		NSNumber *key = @(headerSection.identifier);
		self.sectionLayoutManagers[key] = layoutManagerHeader;
		
		MADSectionLayoutManager *layoutManagerFooter;
		layoutManagerFooter = [[MADSectionLayoutManager alloc] initWithDocumentSection:footerSection];
		key = @(footerSection.identifier);
		self.sectionLayoutManagers[key] = layoutManagerFooter;


		RptqDatabase *database = rptqDocument.hasDatabaseSchemas.anyObject;
		RptqQuery *query = database.hasQueries.anyObject;
		[query addHasQueryGroupsObject: queryGroup];

		NSError *error = NULL;
		BOOL saved = [context save:&error];
		if (!saved && error != nil) {
			os_log_error(GetMadLog(), "Error saving managed object: %@", error);
		}
		
	[self updateChangeCount: UIDocumentChangeDone];
	[self autosaveWithCompletionHandler:^(BOOL __unused success) { }];
}

#pragma mark -
#pragma mark Store Context Notifications

- (void)handleManagedObjectContextDidChange:(NSNotification *)notification {
	if (notification.object != self.storeContext) return;
	self.documentStatus.needsSave = YES;
	self.documentStatus.contextChagned = YES;
}

- (void)handleManagedObjectContextDidSave:(NSNotification *)notification {
	if (notification.object != self.storeContext) return;
	self.documentStatus.saveInProgress = NO;
	self.documentStatus.needsSave = NO;
}

- (void)handleManagedObjectContextWillSave:(NSNotification *)notification {
	if (notification.object != self.storeContext) return;
	self.documentStatus.saveInProgress = YES;
}

#pragma mark - UIDocument Notifications

- (void)handleDocumentStateChanged:(NSNotification *)notification {
	if (notification.object != nil) {
		switch (((MADocument *)notification.object).documentState) {
			case UIDocumentStateClosed:
				os_log_debug(GetMadLog(), "Document state closed.");
				break;
			case UIDocumentStateEditingDisabled:
				os_log_debug(GetMadLog(), "Document state editing disabled.");
				break;
			case UIDocumentStateInConflict:
				os_log_debug(GetMadLog(), "Document state in conflict.");
				break;
			case UIDocumentStateNormal:
				os_log_debug(GetMadLog(), "Document state normal.");
				break;
			case UIDocumentStateSavingError:
				os_log_debug(GetMadLog(), "Document state saving error.");
				break;
			case UIDocumentStateProgressAvailable:
				os_log_debug(GetMadLog(), "Document progress: %@", notification);
				break;
			default:
				break;
		}
	}
}

#pragma mark - Report Notifications

- (void)reportFormatterDidFormatPage:(NSNotification *)sender {
	NSDictionary *parameters = sender.userInfo;
	NSNumber *pageNumber = parameters[MTDatabaseNumberOfPagesFormattedKey];
	
	NSString *decimalString = [NSNumberFormatter localizedStringFromNumber: pageNumber
															   numberStyle: NSNumberFormatterDecimalStyle];
	NSString *formatString = NSLocalizedString(@"Formatted page %@.", @"Formatted page %@.");
	NSString *readRecords = [[NSString alloc] initWithFormat: formatString, decimalString];
	[self.documentStatusProtocol performSelectorOnMainThread: @selector(setStatusText:)
												  withObject: readRecords
											   waitUntilDone: NO];
}

#pragma mark -
#pragma mark MADDatabaseResultsProtocol

- (MADCredential *)getCredentialsForKey:(NSString *)key {
	MADCredential *credentials = [self.documentDelegate getCredentialsForKey:key];
	return credentials;
}

- (MADDataTable *)dataTableForQuery:(MADQuery *)query {
	if ([query isKindOfClass:[MADQueryFull class]]) {
		self.dataTable.dataDelegate = self;
		return self.dataTable;
	} else {
		return nil;	// ! nil returned from a method that is expected to return a non-null value
	}
}

#pragma mark -
#pragma mark The render half's reads

// Every read the renderer, the element references and the formatter's data source ask
// for is MADDocumentRenderDataSource's, one implementation shared with the headless
// document (docs/developers/build/linux.md §9 Phase E).  These forward, so the app's callers keep asking
// the document and the answers stay exactly what they were.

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

#pragma mark MADReportFormatterDataSource Protocol

- (NSEnumerator *)enumeratorForReportData { return [self.renderDataSource enumeratorForReportData]; }

- (BOOL)cacheExist { return [self.renderDataSource cacheExist]; }

- (NSDictionary *)dataForRow:(NSUInteger)rowID { return [self.renderDataSource dataForRow: rowID]; }

- (NSDictionary *)dataForRow:(NSUInteger)rowID error:(NSError *__autoreleasing *)outError {
	return [self.renderDataSource dataForRow: rowID error: outError];
}

#pragma mark MADPrintPageRendererDataSourceProtocol

// -database, -dataTable and -reportFormatter are the document's own state (they are
// what the shared reads ask it for), so they stay where they were.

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

#pragma mark -
#pragma mark Helpers

- (void)dataTableSetDataDelegate:(id <MADDataProtocol>)delegage {
	MADDataTableFast *table = self.pendingResult.dataTable ?: self.dataTable;
	table.dataDelegate = delegage;
}

- (BOOL)dataTableMakeCache {
	return [self dataTableMakeCache:self.urlDataTableCache];
}

- (BOOL)dataTableMakeCache:(NSURL *)url {
	NSError *error = nil;
	BOOL result = [self.dataTable cacheWithUrl:url error:&error];
	if (error != nil) {
		os_log_error(GetMadLog(), "Error: %@", error);
	}
	return result;
}

- (void)dataTableSort:(RptqQuery *)query {
	NSArray *sortDescriptors = [query sortDescriptorsForDatabase:self.database];
	MADDataTableFast *table = self.pendingResult.dataTable ?: self.dataTable;
	[table sortUsingDescriptors:sortDescriptors];
}

- (BOOL)hasCachedData {
	return _cachedData;
}

- (void)setCachedData:(BOOL)cachedData {
	_cachedData = cachedData;
}

- (void)saveContext {
	NSError *error = nil;
	if (self.storeContext != nil && ![self.storeContext save:&error]) {
		os_log_error(GetMadLog(), "Error saving the portable store: %s", error.localizedDescription.UTF8String);
	}
}

- (MTPaper *)paper {
	if (_paper == nil) {
		MTPaperType paperType = self.hasExplicitPaperType ? self.explicitPaperType : [self activeDocumentModel].paperType;
		MTPaper *paper = [[MTPaper alloc] initWithType: paperType];
		self.paper = paper;
	}
	return _paper;
}

- (void)setPaperType:(MTPaperType)paperType {
	self.hasExplicitPaperType = YES;
	self.explicitPaperType = paperType;
	self.paper = [[MTPaper alloc] initWithType: paperType];
}

- (void)resetPaper {
	if (!self.hasExplicitPaperType) {
		self.paper = nil;
	}
}

- (NSURL *)portableStoreURL {
	return self.documentStore.portableStoreURL;
}

- (RptqStoreContext *)storeContext {
	// UIDocument's save machinery and the create chain both reach this from
	// background threads, and a new document has no guts directory until the store
	// creates one -- MADDocumentStore owns both of those facts.
	[self.documentStore openWithError: NULL];
	return self.documentStore.context;
}

/// The context is MADDocumentStore's.  A caller that hands one over -- the test
/// harness injects one, nothing in the app does -- replaces it wholesale, which is
/// what the KVC this responds to has always meant.
- (void)setStoreContext:(RptqStoreContext *)storeContext {
	self.documentStore.context = storeContext;
}

- (RptqStoreContext *)managedObjectContext {
	return self.storeContext;
}

// UIDocument's save machinery asks for the file wrapper here, and UIManagedDocument's
// implementation walks a Core Data stack that no longer exists.  The portable store
// is written by writeContents:andAttributes:safelyToURL:..., so there is nothing to
// hand back.
- (id)contentsForType:(NSString *)typeName error:(NSError * __autoreleasing *)outError {
	return nil;
}

// UIDocument's undoManager is nil until someone sets one; the designer registers
// every edit against it, so hand back a live manager and keep it across saves.
- (NSUndoManager *)undoManager {
	NSUndoManager *undoManager = [super undoManager];
	if (undoManager == nil) {
		undoManager = [[NSUndoManager alloc] init];
		[super setUndoManager:undoManager];
	}
	return undoManager;
}

- (RptqDocument *)activeDocumentModel {

	if (_activeDocumentModel == nil) {

		RptqDocument *document = [RptqDocument newDocumentReadFromManagedObjectContext: self.storeContext];

		[self resetPaper];
		[self resetMainQuery];
		[self resetSectionLayoutManagers];
		[self resetReportFormatter];

		_activeDocumentModel = document;

	}
	return _activeDocumentModel;
}

- (NSMutableDictionary <NSNumber *, MADSectionLayoutManager *> *)sectionLayoutManagers {
	if (_sectionLayoutManagers.count == 0) {
		NSMutableDictionary <NSNumber *, MADSectionLayoutManager *> *sectionLayoutManagers = [[NSMutableDictionary alloc] init];
		RptqDocumentSectionEnumerator *sections = [[RptqDocumentSectionEnumerator alloc] initWithDocument:self.activeDocumentModel];
		for (RptqDocumentSection *reportSection in sections) {
			MADSectionLayoutManager *layoutManager = [[MADSectionLayoutManager alloc] initWithDocumentSection:reportSection];
			sectionLayoutManagers[@(reportSection.identifier)] = layoutManager;
		}
		_sectionLayoutManagers = sectionLayoutManagers;
	}
	return _sectionLayoutManagers;
}

- (void)resetSectionLayoutManagers {
	[_sectionLayoutManagers removeAllObjects];
}

- (void)removeDocumentObjectWithObjectID:(int64_t)objectID {

	RptqStoreContext *context = self.storeContext;
	RptqDocumentElement *element;
	element = [RptqDocumentElement newDocumentElementWithIdentifier:objectID
												  fromObjectContext:context];
	RptqDocumentSection *parentSection = element.inSectionRow.inSection;
	MADSectionLayoutManager *layoutManager;
	NSNumber *key = @(parentSection.identifier);
	layoutManager = self.sectionLayoutManagers[key];
	[RptqDocumentElement removeDocumentObject: element
							fromParentSection: parentSection
							withLayoutManager: layoutManager];

	NSError *error = NULL;
	BOOL saved = [context save:&error];
	if (!saved && error != nil) {
		os_log_error(GetMadLog(), "Error saving managed object: %@", error);
	}
	[self updateChangeCount: UIDocumentChangeDone];

}

- (void)deleteAggregateFieldRelatedToTable: (int64_t)deleatedTableObjectID
								 inContent: (RptqStoreContext *)managedObjectContext {
	NSArray *objectsToDelete = [managedObjectContext objectsForEntity:NSStringFromClass([RptqDocumentElement class])];
	for (RptqDocumentElement *documentObject in objectsToDelete) {
		if (![documentObject isKindOfClass:[RptqDocumentElementAggregate class]]) continue;
		if (((RptqDocumentElementAggregate *)documentObject).aggregateField.inQueryTable.identifier != deleatedTableObjectID) continue;
		RptqDocumentSection *parentSection = documentObject.inSectionRow.inSection;
		MADSectionLayoutManager *layoutManager = self.sectionLayoutManagers[@(parentSection.identifier)];
		[RptqDocumentElement removeDocumentObject:documentObject
								fromParentSection:parentSection
								withLayoutManager:layoutManager];
		[managedObjectContext deleteObject:documentObject error:NULL];
	}
}

- (void)deleteDatafieldsRelatedToTable: (int64_t)deleatedTableObjectID
							 inContent: (RptqStoreContext *)managedObjectContext {
	NSArray *objectsToDelete = [managedObjectContext objectsForEntity:NSStringFromClass([RptqDocumentElement class])];
	for (RptqDocumentElement *documentObject in objectsToDelete) {
		if (![documentObject isKindOfClass:[RptqDocumentElementLabelDataField class]]) continue;
		if (((RptqDocumentElementLabelDataField *)documentObject).referencesQueryField.inQueryTable.identifier != deleatedTableObjectID) continue;
		RptqDocumentSection *parentSection = documentObject.inSectionRow.inSection;
		MADSectionLayoutManager *layoutManager = self.sectionLayoutManagers[@(parentSection.identifier)];
		[RptqDocumentElement removeDocumentObject: documentObject
								fromParentSection: parentSection
								withLayoutManager: layoutManager];
		[managedObjectContext deleteObject:documentObject error:NULL];
	}
}

- (void)removeGroupWitObjectID:(int64_t)groupID
	  fromManagedObjectContext:(RptqStoreContext *)managedObjectContext {
	
	
	
	RptqQueryGroup *group = (RptqQueryGroup *)[managedObjectContext objectForEntity:NSStringFromClass([RptqQueryGroup class]) identifier:groupID];
	if (group != nil) {
		RptqQuery *query = group.inQuery;
		
		NSArray *sections = group.hasSection.allObjects;
		NSAssert(sections.count == 2, @"Expecting a header and footer.");
		
		RptqDocumentSection *section0 = sections[0];
		RptqDocumentSection *section1 = sections[1];
		[self.sectionLayoutManagers removeObjectForKey:@(section0.identifier)];
		[self.sectionLayoutManagers removeObjectForKey:@(section1.identifier)];
		
		[group removeHasSectionObject: section0];
		[group removeHasSectionObject: section1];
		
		[query.storeContext deleteObject: group error:NULL];
		[query removeHasQueryGroupsObject: group];
		
		NSSortDescriptor *sort = [NSSortDescriptor sortDescriptorWithKey: NSStringFromSelector(@selector(weight))
															   ascending: YES];
		
		NSArray <RptqQueryGroup *> *sortedGroups = [query.hasQueryGroups sortedArrayUsingDescriptors:@[sort]];
		
		int16_t counter = 0;
		for (RptqQueryGroup *sortedGroup in sortedGroups) {
			sortedGroup.weight = counter;
			counter++;
		}
		
	}
		
	NSError *error = NULL;
	BOOL saved = [managedObjectContext save:&error];
	if (!saved && error != nil) {
		os_log_error(GetMadLog(), "Error saving managed object: %@", error);
	}
}

// The replace path's symmetrical helpers (MADSQLQueryCompiler): every link of
// the document's query goes, whatever table it touches.  Links carry no layout
// managers, so the store-level delete is the whole removal.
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

- (MADQuery *)mainQuery {
	if (!_mainQuery) {
		RptqDocument *document = [self activeDocumentModel];
		RptqDatabase *database = document.defaultDatabase;
		if (database) {
			
			RptqQuery *rquery = database.defaultQuery;
			MADQueryFull *mainQuery;
			mainQuery = [[MADQueryFull alloc] initWithQuery: rquery
											 andQueryLimit: self.limitResultsDesignMode ?
																	50 : NSUIntegerMax];
			mainQuery.dataDelegate = self;
			// The query compiles with the dialect of the database it runs against,
			// not whatever database the delegate happens to hand back.
			mainQuery.database = self.database;

			NSArray *sortDescriptors = [self readCurrentSortDescriptors];
			[self.dataTable sortUsingDescriptors:sortDescriptors];
			
			_mainQuery = mainQuery;
		}
	}
	return _mainQuery;
}

- (void)resetMainQuery {
	self.mainQuery = nil;
}

- (MADReportFormatter *)reportFormatter {
	if (!_reportFormatter) {
		MADReportFormatter *formatter = [[MADReportFormatter alloc] initWithDocument: self
																			 options: MADReportFormatterOptionsNone];
		_reportFormatter = formatter;
	}
	return _reportFormatter;
}

- (void)resetReportFormatter {
	self.reportFormatter = nil;
}

- (MADDatabase *)database {
	if (!_database) {
		RptqDocument *document = [self activeDocumentModel];
		[self initializeMainDatabase:document];
	}
	return _database;
}

- (void)initializeMainDatabase:(RptqDocument *)document {
	RptqDatabase *database = document.hasDatabaseSchemas.anyObject;
	MADDatabaseConnection *connection = [MADDatabaseConnection newDatabaseConnection: database.ownedByUser documentURL: (self.saveTargetURL ?: self.fileURL)];
	MADDatabase *db = [MADDatabase newDatabaseWithConnection:connection];
	db.delegate = self;
	self.database = db;
}

- (void)prepareForQuery {
	NSArray *sortDescriptors = [self readCurrentSortDescriptors];
	[self.dataTable sortUsingDescriptors:sortDescriptors];
}

- (void)notifyThumbnailUpdated {
	MADNotificationFileUpdate *fileUpdate = [[MADNotificationFileUpdate alloc] initWithURL:self.thumbnailURL];
	[fileUpdate notify];
}

- (NSArray *)sortDescriptors{
	return [self readCurrentSortDescriptors];
}

- (NSArray *)readCurrentSortDescriptors {
	RptqDocument *document = self.activeDocumentModel;
	if (self.database == nil) {
		[self initializeMainDatabase:document];        // FIXME: I doubt this ever runs.
	}
	// A composed document's grouping lives on its explicit root, whose fields
	// persist output keys; an ordinary document's lives on its single default
	// query.  Both feed the same sort-descriptor builder.
	RptqQuery *query = document.rootQuery ?: document.defaultDatabase.defaultQuery;
	return [query sortDescriptorsForDatabase:self.database];
}

- (NSURL *)copyPersistentStoreURL {
	return self.portableStoreURL;
}

#pragma mark -
#pragma mark Public

- (void)archiveAndRemoveFileWrapper {
	// The store may already be open -- the observers registered in -init reach the
	// store context lazily -- so close it before the removal; deleting a live
	// database out from under an open sqlite handle makes every later save fail
	// with SQLITE_READONLY.  The removal itself must be synchronous: the
	// file-coordinated variant deletes on a coordination queue, and the create flow
	// reopens the store immediately after this call, racing that queue's delete.
	[self.documentStore close];
	// The synchronous, uncoordinated delete: the file-coordinated variant runs on a
	// coordination queue and would race the store reopen the create flow performs
	// right after this call.
	[[NSFileManager defaultManager] removeItemAtURL:self.urlGuts error:NULL];
}

#pragma mark -
#pragma mark Helper

- (NSString *)filename {
	NSString *filename = self.fileURL.lastPathComponent.stringByDeletingPathExtension;
	return filename;
}

#pragma mark -
#pragma mark Debugging

- (id)debugQuickLookObject {
	NSMutableString *debug = [[NSMutableString alloc] init];
	[debug appendString:@"-------------------------------\n"];
	[debug appendFormat:@"Class %@", NSStringFromClass(self.class)];
	[debug appendFormat:@"Filename:\t%@\n", [self filename]];
	[debug appendFormat:@"Status:\t%@\n", [self documentStatus]];
	[debug appendFormat:@"State:\t%lu\n", (unsigned long)[self documentState]];
	[debug appendFormat:@"Delegate:\t%@\n", [self documentDelegate]];
	[debug appendString:@"-------------------------------\n"];
	return debug;
}

@end
#endif
