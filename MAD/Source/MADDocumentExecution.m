//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADDocumentExecution.h"
#import "MADDocumentDataProtocol.h"
#import "MADDocumentStore.h"
#import "MADExecutionDefinition.h"
#if defined(MAD_TEST_HOOKS)
#import "MADReceiptV3WriterInternal.h"
#endif
#import "MADRefreshTelemetry.h"
#import "MADReportExportSource.h"
#import "RptqDatabaseSchemaField.h"

#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADTemporaryWorkspace.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADPrivateStorage.h>
#import <MADFoundation/madlog.h>
#import <MADSqlite3/MADDataTableFast.h>

#import <Foundation/NSData.h>
#import <Foundation/NSDate.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSJSONSerialization.h>
#import <Foundation/NSPropertyList.h>
#import <Foundation/NSSet.h>
#import <Foundation/NSString.h>
#import <Foundation/NSURL.h>
#import <Foundation/NSNull.h>

NSString * const MADDocumentExecutionErrorDomain = @"com.everydayapps.mad.execution";

@interface MADDocumentExecution () {
	NSRecursiveLock *_publicationGateLock;
	NSRecursiveLock *_publicationStateLock;
	MADDataTableFast *_dataTable;
	MADDataResult *_currentResult;
	MADDataResult *_pendingResult;
	NSDictionary<NSNumber *, MADDataResult *> *_nodeResults;
	NSMutableSet<NSString *> *_preservedStagedIdentifiers;
	NSDictionary<NSString *, id> *_publicationParameterValues;
	MADPublicationPin *_currentResultPin;
	NSDictionary<NSNumber *, MADPublicationPin *> *_nodeResultPins;
	NSDictionary<NSString *, id> *_currentPublicationManifest;
	MADDocumentPublicationLoadState _publicationLoadState;
	NSError *_publicationLoadError;
	BOOL _suppressCacheLoad;
#if defined(MAD_TEST_HOOKS)
	MADReceiptV3WriterConfiguration *_receiptV3TestConfiguration;
	NSMutableDictionary<NSString *, MADReceiptV3CapturedExecution *> *_capturedReceiptV3Executions;
#endif
}
@end

@interface MADDocumentExecution ()
- (nullable NSError *)executionErrorWithCode:(MADDocumentExecutionErrorCode)code message:(NSString *)message;
- (void)releaseInstalledPins;
- (void)releaseStagedOwnershipForResult:(MADDataResult *)result
								  nodes:(nullable NSDictionary<NSNumber *, MADDataResult *> *)nodes;
@end

@implementation MADDocumentExecution {
	MADTemporaryWorkspace *_fallbackCacheWorkspace;
}
@synthesize host = _host;

- (instancetype)initWithHost:(id<MADDocumentExecutionHost>)host {
	if (self = [super init]) {
		_host = host;
		_publicationGateLock = [[NSRecursiveLock alloc] init];
		_publicationStateLock = [[NSRecursiveLock alloc] init];
		_nodeResults = @{};
		MADDataTableFast *table = [[MADDataTableFast alloc] initWithId: host.documentStore.cacheNamespaceHash];
		[table prepareForReadOnlyCache];
		table.cacheDelegate = host;
		_dataTable = table;
		_publicationLoadState = MADDocumentPublicationLoadStateMissing;
	}
	return self;
}

- (MADDocumentStore *)documentStore {
	return self.host.documentStore;
}

- (NSURL *)cacheDirectory {
	NSURL *directory = [self.host cachedFilesDirectory].copy;
	if (directory == nil) directory = self.documentStore.cacheDirectory;
	if (directory != nil) return directory;
	@synchronized (self) {
		if (_fallbackCacheWorkspace == nil) {
			_fallbackCacheWorkspace = [MADTemporaryWorkspace workspaceWithPurpose:@"session" error:NULL];
		}
		return _fallbackCacheWorkspace.URL;
	}
}

- (NSURL *)urlDataTableCache {
	NSString *cacheName = [self.dataTable newFilenameMDCache];
	if (cacheName.length == 0) return nil;
	return [self.cacheDirectory URLByAppendingPathComponent:cacheName isDirectory:NO];
}

- (MADDataTableFast *)dataTable {
	[_publicationStateLock lock];
	MADDataTableFast *table = _dataTable;
	[_publicationStateLock unlock];
	return table;
}

- (void)setDataTable:(nullable MADDataTableFast *)dataTable {
	[_publicationStateLock lock];
	_dataTable = dataTable;
	[_publicationStateLock unlock];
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
	_nodeResults = [results copy] ?: @{};
	[_publicationStateLock unlock];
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

- (BOOL)suppressCacheLoad {
	[_publicationStateLock lock];
	BOOL value = _suppressCacheLoad;
	[_publicationStateLock unlock];
	return value;
}

- (void)setSuppressCacheLoad:(BOOL)suppressCacheLoad {
	[_publicationStateLock lock];
	_suppressCacheLoad = suppressCacheLoad;
	[_publicationStateLock unlock];
}

- (MADDocumentPublicationLoadState)publicationLoadState {
	[_publicationStateLock lock];
	MADDocumentPublicationLoadState state = _publicationLoadState;
	[_publicationStateLock unlock];
	return state;
}

- (NSError *)publicationLoadError {
	[_publicationStateLock lock];
	NSError *error = _publicationLoadError;
	[_publicationStateLock unlock];
	return error;
}

- (NSDictionary<NSString *, id> *)currentPublicationManifest {
	[_publicationStateLock lock];
	NSDictionary<NSString *, id> *manifest = _currentPublicationManifest;
	[_publicationStateLock unlock];
	return manifest;
}

- (MADPublicationPin *)currentResultPin {
	[_publicationStateLock lock];
	MADPublicationPin *pin = _currentResultPin;
	[_publicationStateLock unlock];
	return pin;
}

- (NSDictionary<NSString *, id> *)effectiveParameterValues {
	id host = self.host;
	if ([host conformsToProtocol:@protocol(MADDocumentPublicationParameterConfiguration)]) {
		NSDictionary<NSString *, id> *values =
			((id<MADDocumentPublicationParameterConfiguration>)host).publicationParameterValues;
		return values.count > 0 ? [values copy] : nil;
	}
	NSDictionary<NSString *, id> *values = self.publicationParameterValues;
	return values.count > 0 ? [values copy] : nil;
}

#pragma mark - State helpers

- (void)clearImplicitRenderPinIfSupported {
	id host = self.host;
	if ([host respondsToSelector:@selector(executionClearImplicitRenderPin)]) {
		[(id)host executionClearImplicitRenderPin];
	}
}

- (void)releaseInstalledPins {
	[_publicationStateLock lock];
	MADPublicationPin *rootPin = _currentResultPin;
	NSDictionary<NSNumber *, MADPublicationPin *> *nodePins = _nodeResultPins;
	_currentResultPin = nil;
	_nodeResultPins = nil;
	[_publicationStateLock unlock];
	for (MADPublicationPin *pin in nodePins.allValues) [pin releasePin];
	[rootPin releasePin];
}

- (MADDataTableFast *)newReadOnlyTable {
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId: self.documentStore.cacheNamespaceHash];
	[table prepareForReadOnlyCache];
	table.cacheDelegate = self.host;
	return table;
}

- (void)installEmptyTableWithLoadState:(MADDocumentPublicationLoadState)state
								 error:(nullable NSError *)error {
	[self releaseInstalledPins];
	MADDataTableFast *table = [self newReadOnlyTable];
	[_publicationStateLock lock];
	_dataTable = table;
	_currentResult = nil;
	_nodeResults = @{};
	_currentPublicationManifest = nil;
	_publicationLoadState = state;
	_publicationLoadError = error;
	[_publicationStateLock unlock];
	[self clearImplicitRenderPinIfSupported];
}

#pragma mark - Cache compatibility read and rebind

/// Cross-checks loaded result column metadata against the declared schema of the
/// query that produced the result.  The shared validator lives in
/// MADReportExportSource so document loading and verified-result delivery apply
/// one canonical definition check.
- (BOOL)validateLoadedResultColumns:(MADDataTableFast *)table
					queryIdentifier:(int64_t)queryIdentifier
							  error:(NSError **)error {
	if (table == nil) return YES;
	id <MADDocumentDataProtocol> hostDocument = self.host;
	if (hostDocument == nil) return YES;
	return [MADReportExportSource validateResultTable: table
									 queryIdentifier: queryIdentifier
											document: hostDocument
											   error: error];
}

- (void)resetCache {
	[_publicationGateLock lock];
	[self releaseInstalledPins];
	MADDataTableFast *table = [self newReadOnlyTable];
	[_publicationStateLock lock];
	BOOL suppress = _suppressCacheLoad;
	[_publicationStateLock unlock];
	if (suppress) {
		[_publicationStateLock lock];
		_dataTable = table;
		_currentResult = nil;
		_nodeResults = @{};
		_currentPublicationManifest = nil;
		_publicationLoadState = MADDocumentPublicationLoadStateMissing;
		_publicationLoadError = nil;
		[_publicationStateLock unlock];
		[self clearImplicitRenderPinIfSupported];
		[_publicationGateLock unlock];
		return;
	}
	NSError *error = nil;
	NSURL *cacheURL = [self urlDataTableCache];
	BOOL loaded = [table loadFromCacheWithUrl:cacheURL error:&error];
	// -215 is "no cache file yet", the normal state of a never-refreshed document.
	if (error != nil && error.code != -215) {
		os_log_error(GetMadLog(), "Error: %@", error);
	}
	MADDataResult *loadedResult = loaded ? [MADDataResult resultWithDataTable:table columnMapURL:cacheURL] : nil;
	NSError *metadataError = nil;
	if (loadedResult != nil &&
		![self validateLoadedResultColumns:table queryIdentifier:0 error:&metadataError]) {
		loadedResult = nil;
		error = metadataError;
	}
	if (loadedResult != nil) {
		loadedResult.refreshTelemetry = [self refreshTelemetryForResult:loadedResult];
	}
	[_publicationStateLock lock];
	_dataTable = table;
	_currentResult = loadedResult;
	_nodeResults = @{};
	_currentPublicationManifest = nil;
	if (loadedResult != nil) {
		_publicationLoadState = MADDocumentPublicationLoadStateLegacy;
	} else if (loaded && metadataError != nil) {
		_publicationLoadState = MADDocumentPublicationLoadStateInvalid;
	} else {
		_publicationLoadState = MADDocumentPublicationLoadStateMissing;
	}
	_publicationLoadError = (error != nil && error.code != -215) ? error : nil;
	[_publicationStateLock unlock];
	[self clearImplicitRenderPinIfSupported];
	[_publicationGateLock unlock];
}

- (void)rebindCacheNamespace {
	[_publicationGateLock lock];
	MADDataTableFast *oldTable = self.dataTable;
	[oldTable closeConnections];
	[self releaseInstalledPins];
	MADDataTableFast *table = [self newReadOnlyTable];
	[_publicationStateLock lock];
	_dataTable = table;
	_currentResult = nil;
	_pendingResult = nil;
	_nodeResults = @{};
	_currentPublicationManifest = nil;
	_publicationLoadState = MADDocumentPublicationLoadStateMissing;
	_publicationLoadError = nil;
	_suppressCacheLoad = YES;
#if defined(MAD_TEST_HOOKS)
	[_capturedReceiptV3Executions removeAllObjects];
#endif
	[_publicationStateLock unlock];
	[self clearImplicitRenderPinIfSupported];
	[_publicationGateLock unlock];
}

- (void)clearInstalledResult {
	[_publicationGateLock lock];
	[self releaseInstalledPins];
	MADDataResult *pending = nil;
	[_publicationStateLock lock];
	pending = _pendingResult;
	_pendingResult = nil;
	_currentResult = nil;
	_nodeResults = @{};
	_currentPublicationManifest = nil;
	_publicationLoadState = MADDocumentPublicationLoadStateMissing;
	_publicationLoadError = nil;
#if defined(MAD_TEST_HOOKS)
	[_capturedReceiptV3Executions removeAllObjects];
#endif
	[_publicationStateLock unlock];
	[_publicationGateLock unlock];
	if (pending != nil) (void)[self removeStagedResultFiles:pending];
	[self clearImplicitRenderPinIfSupported];
}

#pragma mark - Test-only receipt-v3 writer state

#if defined(MAD_TEST_HOOKS)
- (MADReceiptV3WriterConfiguration *)receiptV3TestConfiguration {
	[_publicationStateLock lock];
	MADReceiptV3WriterConfiguration *configuration = _receiptV3TestConfiguration;
	[_publicationStateLock unlock];
	return configuration;
}

- (void)setReceiptV3TestConfiguration:(MADReceiptV3WriterConfiguration *)configuration {
	[_publicationStateLock lock];
	_receiptV3TestConfiguration = configuration;
	[_publicationStateLock unlock];
}

- (void)storeCapturedReceiptV3Execution:(MADReceiptV3CapturedExecution *)capture
					  forRootGeneration:(NSString *)rootGeneration {
	if (capture == nil || rootGeneration.length == 0) return;
	[_publicationStateLock lock];
	if (_capturedReceiptV3Executions == nil) _capturedReceiptV3Executions = [NSMutableDictionary dictionary];
	_capturedReceiptV3Executions[rootGeneration] = capture;
	[_publicationStateLock unlock];
}

- (MADReceiptV3CapturedExecution *)capturedReceiptV3ExecutionForRootGeneration:(NSString *)rootGeneration {
	if (rootGeneration.length == 0) return nil;
	[_publicationStateLock lock];
	MADReceiptV3CapturedExecution *capture = _capturedReceiptV3Executions[rootGeneration];
	[_publicationStateLock unlock];
	return capture;
}

- (void)forgetCapturedReceiptV3ExecutionForRootGeneration:(NSString *)rootGeneration {
	if (rootGeneration.length == 0) return;
	[_publicationStateLock lock];
	[_capturedReceiptV3Executions removeObjectForKey:rootGeneration];
	[_publicationStateLock unlock];
}

- (void)clearCapturedReceiptV3Executions {
	[_publicationStateLock lock];
	[_capturedReceiptV3Executions removeAllObjects];
	[_publicationStateLock unlock];
}
#endif

#pragma mark - Staging and publication

- (nullable MADDataResult *)beginRefreshResultWithError:(NSError * _Nullable * _Nullable)error {
	[_publicationGateLock lock];
	// Establish the last published result from the cache before staging the next
	// one, so a failed refresh has something to leave usable.  An adapter that
	// uses verified reads already loaded or rejected its cache explicitly; it
	// must not silently fall back to the compatibility reader here.
	BOOL verifiedReads = [self.host respondsToSelector:@selector(usesVerifiedPublicationReads)] &&
		[(id)self.host usesVerifiedPublicationReads];
	if (self.currentResult == nil && !verifiedReads) {
		[self resetCache];
	}
#if defined(MAD_TEST_HOOKS)
	NSString *generation = [self receiptV3TestConfiguration] != nil
		? MADReceiptV3WriterCanonicalUUID()
		: NSUUID.UUID.UUIDString;
	[self clearCapturedReceiptV3Executions];
#else
	NSString *generation = NSUUID.UUID.UUIDString;
#endif
	NSURL *stagingDirectory = self.cacheDirectory;
	NSError *leaseError = nil;
	if (!MADPublicationBeginStaging(stagingDirectory, generation, &leaseError)) {
		[_publicationGateLock unlock];
		if (error) *error = leaseError;
		return nil;
	}
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId: self.documentStore.cacheNamespaceHash];
	table.cacheFileIdentifier = generation;
	table.cacheDelegate = self.host;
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

- (BOOL)publishPendingResult:(MADDataResult *)pendingResult
	   installingNodeResults:(nullable NSDictionary<NSNumber *, MADDataResult *> *)nodeResults
			refreshTelemetry:(nullable MADRefreshTelemetry *)telemetry
					   error:(NSError * _Nullable * _Nullable)error {
	return [self publishPendingResult:pendingResult
				installingNodeResults:nodeResults
					 refreshTelemetry:telemetry
					   validateCommit:nil
						   didCommit:nil
								error:error];
}

- (BOOL)publishPendingResult:(MADDataResult *)pendingResult
	   installingNodeResults:(nullable NSDictionary<NSNumber *, MADDataResult *> *)nodeResults
			refreshTelemetry:(nullable MADRefreshTelemetry *)telemetry
			  validateCommit:(nullable MADPublicationCommitValidationBlock)validateCommit
				  didCommit:(nullable MADPublicationCommitObserverBlock)didCommit
					   error:(NSError * _Nullable * _Nullable)error {
	if (pendingResult == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:MADDocumentExecutionErrorDomain
										 code:MADDocumentExecutionErrorStagedResultMissing
									 userInfo:@{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"There is no pending refresh result.", @"No result to publish.") }];
		}
		return NO;
	}
	[_publicationStateLock lock];
	BOOL stillStaged = (_pendingResult == pendingResult);
	[_publicationStateLock unlock];
	if (!stillStaged) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:MADDocumentExecutionErrorDomain
										 code:MADDocumentExecutionErrorStaleResult
									 userInfo:@{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"A newer refresh superseded the staged result; it was not published.", @"Stale publication refused.") }];
		}
		return NO;
	}
	if (telemetry != nil && telemetry.generationIdentifier.length > 0 &&
		![telemetry.generationIdentifier isEqualToString: pendingResult.identifier]) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:MADDocumentExecutionErrorDomain
										 code:MADDocumentExecutionErrorTelemetryMismatch
									 userInfo:@{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The refresh telemetry does not belong to the staged generation.", @"Telemetry/generation mismatch on publication.") }];
		}
		return NO;
	}
	NSMutableSet<NSString *> *protectedIdentifiers = [NSMutableSet set];
#if defined(MAD_TEST_HOOKS)
	MADReceiptV3WriterConfiguration *v3Configuration = [self receiptV3TestConfiguration];
	BOOL v3Unpublished = MADPublicationDirectoryIsUnpublished(self.cacheDirectory);
	MADReceiptV3CapturedExecution *v3Capture = nil;
	if (v3Configuration != nil) {
		NSError *captureError = nil;
		v3Capture = MADReceiptV3WriterCaptureExecutionForDocument((id<MADDocumentDataProtocol>)self.host,
			[self.host fileURL], self.cacheDirectory, pendingResult, nodeResults, v3Configuration,
			!v3Unpublished, &captureError);
		if (!v3Unpublished && v3Capture == nil) {
			if (error != NULL) {
				*error = captureError ?: [self executionErrorWithCode:MADDocumentExecutionErrorPublicationFailed
					message:NSLocalizedString(@"The refreshed result could not be published with complete execution evidence.",
						@"Publication failure when execution evidence cannot be captured.")];
			}
			return NO;
		}
	}
#endif
	void (^protectResult)(MADDataResult *) = ^(MADDataResult *result) {
		if (result.identifier.length > 0) [protectedIdentifiers addObject: result.identifier];
	};
	protectResult(self.currentResult);
	id host = self.host;
	if ([host respondsToSelector:@selector(pinnedRenderResult)]) {
		protectResult([(id)host pinnedRenderResult]);
	}
	for (MADDataResult *node in self.nodeResults.allValues) protectResult(node);

	NSURL *cacheDirectory = self.cacheDirectory;
	NSMutableArray<MADPublicationPin *> *newPins = [NSMutableArray array];
	MADPublicationPin *rootPin = nil;
	NSMutableDictionary<NSNumber *, MADPublicationPin *> *nodePins = [NSMutableDictionary dictionary];
	BOOL pinsOK = YES;
	if (pendingResult.identifier.length > 0) {
		NSError *pinError = nil;
		rootPin = [MADPublicationPin pinGeneration:pendingResult.identifier
								   inCacheDirectory:cacheDirectory
									  alreadyLocked:NO
											  error:&pinError];
		if (rootPin == nil) pinsOK = NO;
		else [newPins addObject:rootPin];
	}
	if (pinsOK && nodeResults.count > 0) {
		for (NSNumber *key in nodeResults) {
			MADDataResult *node = nodeResults[key];
			if (node.identifier.length == 0) continue;
			NSError *pinError = nil;
			MADPublicationPin *pin = [MADPublicationPin pinGeneration:node.identifier
													  inCacheDirectory:cacheDirectory
														 alreadyLocked:NO
																 error:&pinError];
			if (pin == nil) { pinsOK = NO; break; }
			nodePins[key] = pin;
			[newPins addObject:pin];
		}
	}
	if (!pinsOK) {
		for (MADPublicationPin *pin in newPins) [pin releasePin];
		if (error != NULL) {
			*error = [self executionErrorWithCode:MADDocumentExecutionErrorPublicationFailed
				message:NSLocalizedString(@"The refreshed result could not be protected from cleanup.", @"Publication failure when the generation pin cannot be written.")];
		}
		return NO;
	}

	__block NSError *publishError = nil;
	__block BOOL installed = NO;
	__block MADPublicationPin *oldRootPin = nil;
	__block NSDictionary<NSNumber *, MADPublicationPin *> *oldNodePins = nil;
	[_publicationGateLock lock];
	// Revalidate supersession at the commit boundary.  The early check above ran
	// before pin preparation; another refresh may have staged a newer pending
	// result while this operation was pinning.  The gate serializes staging and
	// commit, so a pending identity that still matches here cannot change before
	// the shared publication transaction runs, and superseded work never commits
	// or clears the newer operation's pending state.
	[_publicationStateLock lock];
	BOOL stillPendingAtGate = (_pendingResult == pendingResult);
	[_publicationStateLock unlock];
	if (!stillPendingAtGate) {
		[_publicationGateLock unlock];
		for (MADPublicationPin *pin in newPins) [pin releasePin];
		if (error != NULL) {
			*error = [NSError errorWithDomain:MADDocumentExecutionErrorDomain
										 code:MADDocumentExecutionErrorStaleResult
									 userInfo:@{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"A newer refresh superseded the staged result; it was not published.", @"Stale publication refused.") }];
		}
		return NO;
	}
	BOOL published = NO;
#if defined(MAD_TEST_HOOKS)
	if (v3Configuration != nil && !v3Unpublished) {
		MADReceiptV3WriterResult *v3Result = nil;
		NSError *v3Error = nil;
		published = MADReceiptV3WriterPublishStagedResult((id<MADDocumentDataProtocol>)self.host,
			cacheDirectory, self.urlDataTableCache, pendingResult, nodeResults,
			v3Capture.provenance, telemetry, v3Configuration, validateCommit, &v3Result, &v3Error);
		if (published) {
			// Use the manifest carried by the committed outcome captured under
			// the publication lock.  Re-reading generation.json here could
			// observe a competing publication B and leave live A verified with
			// a nil manifest.
			NSDictionary<NSString *, id> *committedManifest = [v3Result.committedManifest copy];
			if (committedManifest == nil ||
				![committedManifest[@"generation"] isEqualToString:pendingResult.identifier] ||
				![committedManifest[@"publicationId"] isEqualToString:v3Result.publicationId]) {
				// A confirmed commit must always yield a coherent manifest.  If
				// that invariant is violated, do not claim verified live state;
				// preserve the committed files and report failure without
				// deleting either generation.
				NSMutableDictionary *info = [NSMutableDictionary dictionary];
				info[NSLocalizedDescriptionKey] = NSLocalizedString(
					@"The publication committed but its in-memory manifest could not be established; refresh the report.",
					@"Publication failure when the committed manifest is unavailable.");
				info[@"MADCLIPublicationRollbackFailed"] = @YES;
				publishError = [NSError errorWithDomain:MADDocumentExecutionErrorDomain
													code:MADDocumentExecutionErrorPublicationFailed
												userInfo:[info copy]];
				// Fall through to the common failure path with published=NO;
				// the candidate generation files remain preserved.
				published = NO;
				installed = NO;
			}
		}
		if (published) {
			NSDictionary<NSString *, id> *committedManifest = [v3Result.committedManifest copy];
			NSURL *retainedMapURL = pendingResult.columnMapURL ?: [cacheDirectory URLByAppendingPathComponent:
				[pendingResult.identifier stringByAppendingPathExtension:@"mdcache"]];
			MADDataResult *publishedResult = [[MADDataResult alloc] initWithIdentifier:pendingResult.identifier
																			 dataTable:pendingResult.dataTable
																		rowDatabaseURL:pendingResult.rowDatabaseURL
																		  columnMapURL:retainedMapURL];
			[self->_publicationStateLock lock];
			self->_dataTable = publishedResult.dataTable;
			self->_currentResult = publishedResult;
			if (nodeResults != nil) {
				self->_nodeResults = [nodeResults copy];
			}
			oldRootPin = self->_currentResultPin;
			oldNodePins = self->_nodeResultPins;
			self->_currentResultPin = rootPin;
			self->_nodeResultPins = nodePins.count > 0 ? [nodePins copy] : nil;
			if (self->_pendingResult == pendingResult) {
				self->_pendingResult = nil;
			}
			self->_suppressCacheLoad = NO;
			self->_publicationLoadState = MADDocumentPublicationLoadStateVerified;
			self->_publicationLoadError = nil;
			self->_currentPublicationManifest = committedManifest;
			installed = YES;
			[self->_publicationStateLock unlock];
			[self releaseStagedOwnershipForResult:pendingResult nodes:nodeResults];
			if (didCommit != NULL) didCommit(cacheDirectory, pendingResult.identifier);
		} else {
			if (publishError == nil) publishError = v3Error ?: v3Result.error;
			if (v3Result.possiblyCommitted && publishError != nil) {
				NSMutableDictionary *info = [publishError.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
				info[@"MADCLIPublicationRollbackFailed"] = @YES;
				publishError = [NSError errorWithDomain:publishError.domain code:publishError.code userInfo:[info copy]];
			}
		}
	} else
#endif
	{
		published = MADPublicationCommitPendingResultWithHooks(self.host,
			pendingResult,
			nodeResults,
			telemetry,
			^BOOL(NSData *columnMapData, NSURL *stableURL, NSError **mapError) {
				return [self.host writePublishedColumnMapData:columnMapData toURL:stableURL error:mapError];
			},
			^(MADDataResult *publishedResult, MADRefreshTelemetry *publishedTelemetry) {
				(void)publishedTelemetry;
				// Capture the committed manifest while the shared publication lock is
				// still held.  The receipt written by this transaction names the root
				// generation just installed; reading it later, after the locks are
				// released, could observe a second writer's receipt instead.
				NSDictionary<NSString *, id> *committedManifest = nil;
				BOOL unpublishedDirectory = MADPublicationDirectoryIsUnpublished(cacheDirectory);
				if (!unpublishedDirectory) {
					NSURL *manifestURL = [cacheDirectory URLByAppendingPathComponent:@"generation.json"];
					NSData *data = [NSData dataWithContentsOfURL:manifestURL options:0 error:NULL];
					id object = nil;
					if (data != nil) {
						@try {
							object = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
						} @catch (__unused NSException *exception) { object = nil; }
					}
					if ([object isKindOfClass:[NSDictionary class]] &&
						[((NSDictionary *)object)[@"generation"] isEqualToString:publishedResult.identifier]) {
						committedManifest = [object copy];
					}
				}
				[self->_publicationStateLock lock];
				self->_dataTable = publishedResult.dataTable;
				self->_currentResult = publishedResult;
				if (nodeResults != nil) {
					self->_nodeResults = [nodeResults copy];
				}
				oldRootPin = self->_currentResultPin;
				oldNodePins = self->_nodeResultPins;
				self->_currentResultPin = rootPin;
				self->_nodeResultPins = nodePins.count > 0 ? [nodePins copy] : nil;
				if (self->_pendingResult == pendingResult) {
					self->_pendingResult = nil;
				}
				self->_suppressCacheLoad = NO;
				if (!unpublishedDirectory) {
					self->_publicationLoadState = MADDocumentPublicationLoadStateVerified;
					self->_publicationLoadError = nil;
				} else {
					self->_publicationLoadState = MADDocumentPublicationLoadStateMissing;
					self->_publicationLoadError = nil;
				}
				self->_currentPublicationManifest = committedManifest;
				installed = YES;
				[self->_publicationStateLock unlock];
			},
			[protectedIdentifiers copy],
			validateCommit,
			didCommit,
			&publishError);
#if defined(MAD_TEST_HOOKS)
		if (v3Configuration != nil && v3Unpublished && v3Capture != nil) {
			if (published) {
				[self storeCapturedReceiptV3Execution:v3Capture forRootGeneration:pendingResult.identifier];
			} else {
				[self forgetCapturedReceiptV3ExecutionForRootGeneration:pendingResult.identifier];
			}
		}
#endif
	}
	[_publicationGateLock unlock];
	if (!published || !installed) {
		// A publication whose rollback failed may be committed; never delete its
		// generation files from a cleanup path.
		if (![publishError.userInfo[@"MADCLIPublicationRollbackFailed"] boolValue]) {
			for (MADPublicationPin *pin in newPins) [pin releasePin];
		}
		if ([publishError.userInfo[@"MADCLIPublicationRollbackFailed"] boolValue]) {
			[self preserveStagedFilesForResult:pendingResult nodeResults:nodeResults];
		}
		if (error != NULL) {
			*error = publishError ?: [NSError errorWithDomain:MADDocumentExecutionErrorDomain
														code:MADDocumentExecutionErrorPublicationFailed
													userInfo:nil];
		}
		return NO;
	}
	for (MADPublicationPin *pin in oldNodePins.allValues) [pin releasePin];
	[oldRootPin releasePin];
	return YES;
}

- (void)releaseStagedOwnershipForResult:(MADDataResult *)result
								  nodes:(nullable NSDictionary<NSNumber *, MADDataResult *> *)nodes {
	if (result == nil) return;
	NSMutableSet<NSString *> *generations = [NSMutableSet set];
	if (result.identifier.length > 0) [generations addObject:result.identifier];
	for (MADDataResult *node in nodes.allValues) {
		if (node.identifier.length > 0) [generations addObject:node.identifier];
	}
	NSURL *cacheDirectory = self.cacheDirectory;
	for (NSString *generation in generations) {
		MADPublicationEndStaging(cacheDirectory, generation);
	}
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
	(void)[self removeStagedResultFiles:pending];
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
		isInstalledGeneration = [self resultIsInstalledGenerationLocked:pendingResult];
	}
	[_publicationStateLock unlock];
	[_publicationGateLock unlock];
	if (!wasPending && isInstalledGeneration) return nil;
	return [self removeStagedResultFiles:pendingResult];
}

- (NSError *)removeStagedResultFiles:(MADDataResult *)pending {
	if (pending == nil) return nil;
	NSURL *rowDatabaseURL = pending.rowDatabaseURL;
	NSURL *columnMapURL = pending.columnMapURL;
	NSString *stagedIdentifier = [pending.identifier copy];
	NSURL *stagedDirectory = columnMapURL.URLByDeletingLastPathComponent ?: rowDatabaseURL.URLByDeletingLastPathComponent;
	MADDataTableFast *table = pending.dataTable;
	[table closeConnections];
	pending = nil;
	[_publicationStateLock lock];
	BOOL preserved = stagedIdentifier.length > 0 &&
		[_preservedStagedIdentifiers containsObject: stagedIdentifier];
	[_publicationStateLock unlock];
	if (preserved) return nil;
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

#pragma mark - Retained generation reads

- (NSError *)friendlyLoadErrorForState:(MADDocumentPublicationLoadState)state
							 underlying:(nullable NSError *)underlying {
	NSString *message = nil;
	if (underlying != nil && [underlying.domain isEqualToString:MADPrivateStorageErrorDomain]) {
		message = underlying.localizedDescription;
	} else {
		message = state == MADDocumentPublicationLoadStateLegacy
			? NSLocalizedString(@"The cached result uses an older format that this version cannot open. Refresh the report to rebuild it.",
				@"First-use status when an older cached result cannot be used; the user refreshes to rebuild.")
			: NSLocalizedString(@"The saved result could not be verified. Refresh the report to rebuild it.",
				@"First-use status when a cached result fails verification; the user refreshes to rebuild.");
	}
	NSMutableDictionary *info = [NSMutableDictionary dictionaryWithObject:message forKey:NSLocalizedDescriptionKey];
	if (underlying != nil) info[NSUnderlyingErrorKey] = underlying;
	return [NSError errorWithDomain:MADDocumentExecutionErrorDomain
							   code:state == MADDocumentPublicationLoadStateLegacy
									? MADDocumentExecutionErrorNotVerified
									: MADDocumentExecutionErrorNotVerified
						   userInfo:info];
}

- (nullable NSError *)executionErrorWithCode:(MADDocumentExecutionErrorCode)code
									 message:(NSString *)message {
	return [NSError errorWithDomain:MADDocumentExecutionErrorDomain
							   code:code
						   userInfo:@{ NSLocalizedDescriptionKey: message ?: @"" }];
}

- (nullable MADDataResult *)loadResultFromColumnMapURL:(NSURL *)columnMapURL
												 error:(NSError * _Nullable * _Nullable)error {
	return [self loadResultFromColumnMapURL: columnMapURL queryIdentifier: 0 error: error];
}

- (nullable MADDataResult *)loadResultFromColumnMapURL:(NSURL *)columnMapURL
									 queryIdentifier:(int64_t)queryIdentifier
												 error:(NSError * _Nullable * _Nullable)error {
	if (columnMapURL == nil) {
		if (error) *error = [self executionErrorWithCode:MADDocumentExecutionErrorNoResult
			message:NSLocalizedString(@"No generation column map was supplied.", @"Error when a pinned generation read is asked for without a column map.")];
		return nil;
	}
	NSURL *mapDirectory = columnMapURL.URLByDeletingLastPathComponent;
	NSError *privacyError = nil;
	if (mapDirectory != nil &&
		![MADPrivateStorage prepareManagedDirectoryAtURL: mapDirectory createIfMissing: NO error: &privacyError]) {
		if (error) *error = privacyError;
		return nil;
	}
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId: self.documentStore.cacheNamespaceHash];
	[table prepareForReadOnlyCache];
	table.cacheDelegate = self.host;
	if (![table loadFromCacheWithUrl: columnMapURL error: error]) return nil;
	NSError *metadataError = nil;
	if (![self validateLoadedResultColumns:table queryIdentifier: queryIdentifier error:&metadataError]) {
		[table closeConnections];
		if (error != NULL) *error = metadataError;
		return nil;
	}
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
				error:(NSError * _Nullable * _Nullable)error {
	if (result == nil) {
		if (error) *error = [self executionErrorWithCode:MADDocumentExecutionErrorNoResult
			message:NSLocalizedString(@"No result generation was supplied.", @"Error when a pinned result is installed without one.")];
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
	_nodeResults = [nodes copy];
	[_publicationStateLock unlock];
	return YES;
}

- (MADRefreshTelemetry *)refreshTelemetryForResult:(MADDataResult *)result {
	if (result == nil) return nil;
	if (result.refreshTelemetry != nil) return result.refreshTelemetry;
	NSURL *mapURL = result.columnMapURL;
	NSURL *cacheDirectory = mapURL.URLByDeletingLastPathComponent ?: self.cacheDirectory;
	MADRefreshTelemetry *telemetry = MADRefreshTelemetryReadSidecarForResult(result.identifier, cacheDirectory);
	if (telemetry != nil &&
		([telemetry.generationIdentifier isEqualToString: result.identifier] ||
		 [telemetry.nodeGenerationIdentifiers containsObject: result.identifier])) {
		result.refreshTelemetry = telemetry;
		return telemetry;
	}
	return nil;
}

- (NSDate *)publishedAtForResult:(MADDataResult *)result {
	if (result == nil) return nil;
	NSDate *publishedAt = [self refreshTelemetryForResult:result].publishedAt;
	if (publishedAt != nil) return publishedAt;
	NSDictionary *manifest = self.currentPublicationManifest;
	if (manifest == nil) {
		NSURL *dir = result.columnMapURL.URLByDeletingLastPathComponent;
		if (dir != nil) {
			NSData *data = [NSData dataWithContentsOfURL:[dir URLByAppendingPathComponent:@"generation.json"]
												 options:0 error:NULL];
			id object = nil;
			if (data != nil) {
				@try { object = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL]; }
				@catch (__unused NSException *exception) { object = nil; }
			}
			if ([object isKindOfClass:[NSDictionary class]]) manifest = object;
		}
	}
	if (manifest == nil) return nil;
	BOOL namesResult = NO;
	if ([manifest[@"generation"] isEqualToString:result.identifier]) namesResult = YES;
	if (!namesResult && [manifest[@"nodes"] isKindOfClass:[NSDictionary class]]) {
		for (NSString *key in manifest[@"nodes"]) {
			id entry = manifest[@"nodes"][key];
			if ([entry isKindOfClass:[NSDictionary class]] &&
				[entry[@"generation"] isEqualToString:result.identifier]) {
				namesResult = YES;
				break;
			}
		}
	}
	return namesResult ? MADPublicationManifestPublishedAt(manifest) : nil;
}

#pragma mark - Strict verified publication read

- (MADDocumentPublicationLoadState)loadPublishedResultWithParameters:(nullable NSDictionary<NSString *, id> *)parameterValues
															   error:(NSError * _Nullable * _Nullable)error {
	[_publicationGateLock lock];
	id<MADDocumentExecutionHost> host = self.host;
	if (host == nil) {
		[_publicationGateLock unlock];
		if (error) *error = [self executionErrorWithCode:MADDocumentExecutionErrorNoResult
			message:NSLocalizedString(@"The report is no longer available.", @"Publication read failure when the owning document has been released.")];
		return MADDocumentPublicationLoadStateInvalid;
	}
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *cacheDirectory = self.cacheDirectory;
	// A pure cache-root lookup can point at a leaf that has never been created
	// (a clean first use).  That is a missing result, not an invalid cache and
	// not an error: only an existing namespace is privacy-validated before a
	// read, and refresh prepares it before the first publication.
	BOOL directoryExists = cacheDirectory != nil && cacheDirectory.path.length > 0 &&
		[fileManager fileExistsAtPath:cacheDirectory.path];
	if (directoryExists) {
		NSError *privacyError = nil;
		if (![MADPrivateStorage prepareManagedDirectoryAtURL: cacheDirectory
											   createIfMissing: NO
														 error: &privacyError]) {
			[self installEmptyTableWithLoadState:MADDocumentPublicationLoadStateInvalid error:privacyError];
			[_publicationGateLock unlock];
			if (error) *error = privacyError;
			return MADDocumentPublicationLoadStateInvalid;
		}
	}
	NSURL *manifestURL = [cacheDirectory URLByAppendingPathComponent:@"generation.json"];
	__block NSError *loadError = nil;
	__block MADDocumentPublicationLoadState outcome = MADDocumentPublicationLoadStateMissing;
	__block NSDictionary<NSString *, id> *selectedManifest = nil;
	__block MADDataResult *loadedRoot = nil;
	__block NSDictionary<NSNumber *, MADDataResult *> *loadedNodes = nil;
	__block MADPublicationPin *rootPin = nil;
	__block NSMutableDictionary<NSNumber *, MADPublicationPin *> *nodePins = nil;

	if (!directoryExists) {
		outcome = MADDocumentPublicationLoadStateMissing;
	} else {
		BOOL markerExists = [fileManager fileExistsAtPath:
			[cacheDirectory URLByAppendingPathComponent:@"publication-format.json"].path];
		BOOL hasAnyPublicationFile = [fileManager fileExistsAtPath:manifestURL.path] || markerExists ||
			[fileManager fileExistsAtPath:[self urlDataTableCache].path];
		if (!hasAnyPublicationFile) {
			outcome = MADDocumentPublicationLoadStateMissing;
		} else {
			__block MADPublicationReceiptState receiptState = MADPublicationReceiptStateInvalid;
			__block NSError *readLockError = nil;
			BOOL ran = MADPublicationWithLock(cacheDirectory, -1, &readLockError, ^BOOL(NSError **blockError) {
				NSDictionary *manifest = nil;
				NSError *receiptError = nil;
				receiptState = MADPublicationReadReceiptWithParameters(host, parameterValues, &manifest, &receiptError);
				if (receiptState == MADPublicationReceiptStateLegacy) {
					// A pre-receipt stable map is an obsolete cache format for
					// UIKit.  Distinguish it from a genuinely missing result.
					NSURL *stable = [self urlDataTableCache];
					if (stable != nil && [fileManager fileExistsAtPath:stable.path]) {
						outcome = MADDocumentPublicationLoadStateLegacy;
						loadError = [self friendlyLoadErrorForState:MADDocumentPublicationLoadStateLegacy underlying:receiptError];
					} else {
						outcome = MADDocumentPublicationLoadStateMissing;
					}
					return NO;
				}
				if (receiptState != MADPublicationReceiptStateValid || manifest == nil) {
					outcome = MADDocumentPublicationLoadStateInvalid;
					loadError = [self friendlyLoadErrorForState:MADDocumentPublicationLoadStateInvalid underlying:receiptError];
					return NO;
				}
				NSString *generation = manifest[@"generation"];
				if (![generation isKindOfClass:[NSString class]] || generation.length == 0) {
					if (blockError) {
						*blockError = [self executionErrorWithCode:MADDocumentExecutionErrorNotVerified
							message:NSLocalizedString(@"The saved result could not be verified. Refresh the report to rebuild it.",
								@"First-use status when a cached result has no usable generation identity.")];
					}
					outcome = MADDocumentPublicationLoadStateInvalid;
					return NO;
				}
				NSError *pinError = nil;
				MADPublicationPin *pin = [MADPublicationPin pinGeneration:generation
														  inCacheDirectory:cacheDirectory
															 alreadyLocked:YES
																	 error:&pinError];
				if (pin == nil) {
					if (blockError) *blockError = pinError;
					outcome = MADDocumentPublicationLoadStateInvalid;
					return NO;
				}
				if (!MADPublicationVerifyGeneration(manifest, host, generation, parameterValues, blockError)) {
					[pin releasePin];
					outcome = MADDocumentPublicationLoadStateInvalid;
					return NO;
				}
				NSURL *mapURL = MADPublicationColumnMapURLForGeneration(manifest, host, generation);
				if (mapURL == nil) {
					[pin releasePin];
					if (blockError) {
						*blockError = [self executionErrorWithCode:MADDocumentExecutionErrorNotVerified
							message:NSLocalizedString(@"The saved result could not be verified. Refresh the report to rebuild it.",
								@"First-use status when a cached result has no column map.")];
					}
					outcome = MADDocumentPublicationLoadStateInvalid;
					return NO;
				}
				MADDataResult *root = [self loadResultFromColumnMapURL:mapURL queryIdentifier:0 error:blockError];
				if (root == nil) {
					[pin releasePin];
					outcome = MADDocumentPublicationLoadStateInvalid;
					return NO;
				}
				NSMutableDictionary<NSNumber *, MADDataResult *> *nodes = [NSMutableDictionary dictionary];
				NSMutableDictionary<NSNumber *, MADPublicationPin *> *pins = [NSMutableDictionary dictionary];
				NSDictionary *manifestNodes = [manifest[@"nodes"] isKindOfClass:[NSDictionary class]]
					? manifest[@"nodes"] : @{};
				BOOL nodesOK = YES;
				for (NSString *key in manifestNodes) {
					NSDictionary *entry = [manifestNodes[key] isKindOfClass:[NSDictionary class]]
						? manifestNodes[key] : nil;
					NSString *nodeGeneration = [entry[@"generation"] isKindOfClass:[NSString class]]
						? entry[@"generation"] : nil;
					if (nodeGeneration.length == 0) continue;
					NSError *nodePinError = nil;
					MADPublicationPin *nodePin = [MADPublicationPin pinGeneration:nodeGeneration
																	inCacheDirectory:cacheDirectory
																	   alreadyLocked:YES
																			   error:&nodePinError];
					if (nodePin == nil) {
						if (blockError) *blockError = nodePinError;
						nodesOK = NO;
						break;
					}
					NSURL *nodeMapURL = MADPublicationColumnMapURLForGeneration(manifest, host, nodeGeneration);
					MADDataResult *nodeResult = nodeMapURL != nil
						? [self loadResultFromColumnMapURL:nodeMapURL
										  queryIdentifier:key.longLongValue
													error:blockError] : nil;
					if (nodeResult == nil) {
						[nodePin releasePin];
						nodesOK = NO;
						break;
					}
					NSNumber *numberKey = @(key.longLongValue);
					nodes[numberKey] = nodeResult;
					pins[numberKey] = nodePin;
				}
				if (!nodesOK) {
					for (MADPublicationPin *nodePin in pins.allValues) [nodePin releasePin];
					[pin releasePin];
					outcome = MADDocumentPublicationLoadStateInvalid;
					if (blockError && *blockError == nil) {
						*blockError = [self executionErrorWithCode:MADDocumentExecutionErrorNotVerified
							message:NSLocalizedString(@"The saved result could not be verified. Refresh the report to rebuild it.",
								@"First-use status when a composed node generation could not be loaded.")];
					}
					return NO;
				}
				selectedManifest = [manifest copy];
				loadedRoot = root;
				loadedNodes = [nodes copy];
				rootPin = pin;
				nodePins = pins;
				outcome = MADDocumentPublicationLoadStateVerified;
				return YES;
			});
			if (!ran) {
				if (outcome != MADDocumentPublicationLoadStateLegacy &&
					outcome != MADDocumentPublicationLoadStateMissing) {
					outcome = MADDocumentPublicationLoadStateInvalid;
				}
				if (outcome == MADDocumentPublicationLoadStateInvalid ||
					outcome == MADDocumentPublicationLoadStateLegacy) {
					NSError *underlying = loadError ?: readLockError;
					if (underlying != nil && ![underlying.domain isEqualToString:MADDocumentExecutionErrorDomain]) {
						os_log_error(GetMadLog(), "Published result load refused: %@", underlying);
					}
					loadError = [self friendlyLoadErrorForState:outcome underlying:underlying];
				} else if (loadError == nil) {
					loadError = readLockError;
				}
				if (rootPin != nil) [rootPin releasePin];
				for (MADPublicationPin *nodePin in nodePins.allValues) [nodePin releasePin];
				rootPin = nil;
				nodePins = nil;
				loadedRoot = nil;
				loadedNodes = nil;
				selectedManifest = nil;
			}
		}
	}

	if (outcome == MADDocumentPublicationLoadStateVerified && loadedRoot != nil) {
		[self releaseInstalledPins];
		[_publicationStateLock lock];
		_dataTable = loadedRoot.dataTable;
		_currentResult = loadedRoot;
		_nodeResults = loadedNodes ?: @{};
		_currentPublicationManifest = selectedManifest;
		_currentResultPin = rootPin;
		_nodeResultPins = nodePins.count > 0 ? [nodePins copy] : nil;
		_publicationLoadState = MADDocumentPublicationLoadStateVerified;
		_publicationLoadError = nil;
		_suppressCacheLoad = NO;
		[_publicationStateLock unlock];
		[self clearImplicitRenderPinIfSupported];
		if (error) *error = nil;
	} else {
		[self installEmptyTableWithLoadState:outcome error:loadError];
		if (error) *error = (outcome == MADDocumentPublicationLoadStateMissing) ? nil : loadError;
	}
	[_publicationGateLock unlock];
	return outcome;
}

#pragma mark - Verification

- (BOOL)verifyResult:(MADDataResult *)result
	 queryIdentifier:(int64_t)queryIdentifier
		  parameters:(nullable NSDictionary<NSString *, id> *)parameterValues
			   error:(NSError * _Nullable * _Nullable)error {
	if (result == nil || result.identifier.length == 0) {
		if (error) *error = [self executionErrorWithCode:MADDocumentExecutionErrorNoResult
			message:NSLocalizedString(@"There is no report result to verify.", @"Verification failure when no result is present.")];
		return NO;
	}
	NSError *metadataError = nil;
	if (![self validateLoadedResultColumns:result.dataTable queryIdentifier:queryIdentifier error:&metadataError]) {
		if (error) *error = metadataError;
		return NO;
	}
	NSURL *rowURL = result.rowDatabaseURL;
	NSURL *mapURL = result.columnMapURL;
	NSURL *cacheDirectory = rowURL.URLByDeletingLastPathComponent ?: mapURL.URLByDeletingLastPathComponent;
	if (cacheDirectory == nil) {
		if (error) *error = [self executionErrorWithCode:MADDocumentExecutionErrorNotVerified
			message:NSLocalizedString(@"The saved result could not be verified. Refresh the report to rebuild it.", @"Verification failure without a cache directory.")];
		return NO;
	}
	if (MADPublicationDirectoryIsUnpublished(cacheDirectory)) {
		// Session-only result: no receipt exists.  Its materialized files must
		// still describe each other and be present, and must be owner-private.
		NSError *sessionPrivacyError = nil;
		if (![MADPrivateStorage prepareManagedDirectoryAtURL: cacheDirectory
											   createIfMissing: NO
														 error: &sessionPrivacyError] ||
			(mapURL != nil && ![[NSFileManager defaultManager] fileExistsAtPath: mapURL.path]) ||
			(mapURL != nil && ![MADPrivateStorage prepareManagedFileAtURL: mapURL createIfMissing: NO error: &sessionPrivacyError]) ||
			(rowURL != nil && ![[NSFileManager defaultManager] fileExistsAtPath: rowURL.path]) ||
			(rowURL != nil && ![MADPrivateStorage prepareManagedFileAtURL: rowURL createIfMissing: NO error: &sessionPrivacyError])) {
			if (error) {
				*error = sessionPrivacyError ?: [self executionErrorWithCode:MADDocumentExecutionErrorNotVerified
					message:NSLocalizedString(@"The result data is no longer available; refresh the report before exporting.",
						@"Verification failure when a session result's materialized files are missing.")];
				if (sessionPrivacyError != nil) {
					NSMutableDictionary *userInfo = [(*error).userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
					userInfo[NSUnderlyingErrorKey] = sessionPrivacyError;
					*error = [NSError errorWithDomain: (*error).domain code: (*error).code userInfo: userInfo];
				}
			}
			return NO;
		}
		NSFileManager *fm = [NSFileManager defaultManager];
		NSData *mapData = mapURL != nil ? [NSData dataWithContentsOfURL:mapURL options:0 error:NULL] : nil;
		id plist = mapData != nil
			? [NSPropertyListSerialization propertyListWithData:mapData options:NSPropertyListImmutable format:NULL error:NULL]
			: nil;
		NSString *rowName = [plist isKindOfClass:[NSDictionary class]] ? ((NSDictionary *)plist)[@"urlFastCache"] : nil;
		BOOL intact = rowURL != nil && [fm fileExistsAtPath:rowURL.path] &&
			mapURL != nil && [fm fileExistsAtPath:mapURL.path] &&
			[plist isKindOfClass:[NSDictionary class]] &&
			[rowName isEqualToString:rowURL.lastPathComponent];
		if (!intact) {
			if (error) *error = [self executionErrorWithCode:MADDocumentExecutionErrorNotVerified
				message:NSLocalizedString(@"The result data is no longer available; refresh the report before exporting.",
					@"Verification failure when a session result's materialized files are missing.")];
			return NO;
		}
		return YES;
	}
	id<MADDocumentExecutionHost> host = self.host;
	if (host == nil) {
		if (error) *error = [self executionErrorWithCode:MADDocumentExecutionErrorNotVerified
			message:NSLocalizedString(@"The report is no longer available.", @"Verification failure when the owning document has been released.")];
		return NO;
	}
	__block BOOL verified = NO;
	__block NSError *verifyError = nil;
	BOOL ran = MADPublicationWithLock(cacheDirectory, -1, &verifyError, ^BOOL(NSError **blockError) {
		NSDictionary *manifest = nil;
		MADPublicationReceiptState state = MADPublicationReadReceiptWithParameters(host, parameterValues, &manifest, blockError);
		if (state != MADPublicationReceiptStateValid || manifest == nil) {
			if (blockError && *blockError == nil) {
				*blockError = [self executionErrorWithCode:MADDocumentExecutionErrorNotVerified
					message:NSLocalizedString(@"The saved result could not be verified. Refresh the report to rebuild it.",
						@"Verification failure when the generation receipt is missing or invalid.")];
			}
			return NO;
		}
		NSString *expected = nil;
		if (queryIdentifier == 0) {
			id rootGeneration = manifest[@"generation"];
			if ([rootGeneration isKindOfClass:[NSString class]]) expected = rootGeneration;
		} else {
			id nodes = manifest[@"nodes"];
			if ([nodes isKindOfClass:[NSDictionary class]]) {
				id entry = nodes[[NSString stringWithFormat:@"%lld", (long long)queryIdentifier]];
				if ([entry isKindOfClass:[NSDictionary class]]) {
					id token = entry[@"generation"];
					if ([token isKindOfClass:[NSString class]]) expected = token;
				}
			}
		}
		if (expected.length == 0 || ![expected isEqualToString:result.identifier]) {
			if (blockError) {
				*blockError = [self executionErrorWithCode:MADDocumentExecutionErrorStaleResult
					message:NSLocalizedString(@"The result changed after it was refreshed. Refresh the report before exporting.",
						@"Verification failure when the installed result is not the receipt's generation.")];
			}
			return NO;
		}
		MADPublicationPin *pin = [MADPublicationPin pinGeneration:result.identifier
												   inCacheDirectory:cacheDirectory
													alreadyLocked:YES
															error:blockError];
		if (pin == nil) return NO;
		BOOL ok = MADPublicationVerifyGeneration(manifest, host, result.identifier, parameterValues, blockError);
		[pin releasePin];
		if (!ok && blockError && *blockError == nil) {
			*blockError = [self executionErrorWithCode:MADDocumentExecutionErrorNotVerified
				message:NSLocalizedString(@"The saved result could not be verified. Refresh the report to rebuild it.",
					@"Verification failure for a generation.")];
		}
		verified = ok;
		return ok;
	});
	if (!ran || !verified) {
		if (error) *error = verifyError ?: [self executionErrorWithCode:MADDocumentExecutionErrorNotVerified
			message:NSLocalizedString(@"The saved result could not be verified. Refresh the report to rebuild it.",
				@"Verification failure.")];
		return NO;
	}
	return YES;
}

#pragma mark - Receipt restamp after same-path save

- (BOOL)restampReceiptAfterSaveFromDigest:(NSString *)previousDigest
								 toDigest:(NSString *)committedDigest
	expectedExecutionDefinitionDigest:(NSString *)expectedExecutionDefinitionDigest
									error:(NSError * _Nullable * _Nullable)error {
	if (previousDigest.length != 64 || committedDigest.length != 64) {
		if (error) *error = [self executionErrorWithCode:MADDocumentExecutionErrorNotVerified
			message:NSLocalizedString(@"The saved result could not be verified for the saved report.", @"Restamp failure when archive digests are unavailable.")];
		return NO;
	}
	if ([previousDigest isEqualToString:committedDigest]) return YES;
	MADDataResult *current = self.currentResult;
	if (current == nil || current.identifier.length == 0) {
		if (error) *error = [self executionErrorWithCode:MADDocumentExecutionErrorNoResult
			message:NSLocalizedString(@"There is no refreshed result to bind to the saved report.", @"Restamp failure without a current result.")];
		return NO;
	}
	NSURL *cacheDirectory = self.cacheDirectory;
	if (MADPublicationDirectoryIsUnpublished(cacheDirectory)) {
		if (error) *error = [self executionErrorWithCode:MADDocumentExecutionErrorNotVerified
			message:NSLocalizedString(@"This result has not been saved for offline reuse yet.", @"Restamp failure for a session result.")];
		return NO;
	}
	id<MADDocumentExecutionHost> host = self.host;
	if (host == nil) {
		if (error) *error = [self executionErrorWithCode:MADDocumentExecutionErrorNotVerified
			message:NSLocalizedString(@"The saved result could not be verified for the saved report.", @"Restamp failure when the owning document has been released.")];
		return NO;
	}
	// Shared engine compatibility decision: the caller's captured execution
	// definition must match the independently obtained current definition before
	// any legacy receipt restamp can be considered.  This work runs outside the
	// publication lock.
	if (expectedExecutionDefinitionDigest.length != 64) {
		if (error) *error = [self executionErrorWithCode:MADDocumentExecutionErrorNotVerified
			message:NSLocalizedString(@"The saved result could not be verified for the saved report.", @"Restamp refusal when execution-definition evidence is unavailable.")];
		return NO;
	}
	NSError *definitionError = nil;
	MADExecutionDefinitionSnapshot *currentDefinition =
		[MADExecutionDefinitionSnapshot snapshotForDocument:(id<MADDocumentDataProtocol>)host error:&definitionError];
	if (currentDefinition == nil ||
		![currentDefinition.digest isEqualToString:expectedExecutionDefinitionDigest]) {
		if (error) *error = [self executionErrorWithCode:MADDocumentExecutionErrorStaleResult
			message:NSLocalizedString(@"The report definition changed after this result was refreshed. Refresh the report before reusing its result.",
				@"Restamp refusal when the execution definition is incompatible with the captured result.")];
		return NO;
	}
	NSDictionary *parameters = [self effectiveParameterValues];
	__block NSError *restampError = nil;
	__block NSDictionary *validatedManifest = nil;
	BOOL ok = MADPublicationWithLock(cacheDirectory, -1, &restampError, ^BOOL(NSError **blockError) {
		NSURL *manifestURL = [cacheDirectory URLByAppendingPathComponent:@"generation.json"];
		NSError *manifestPrivacyError = nil;
		if (![MADPrivateStorage prepareManagedFileAtURL:manifestURL createIfMissing:NO error:&manifestPrivacyError]) {
			if (blockError) *blockError = manifestPrivacyError;
			return NO;
		}
		NSData *data = [NSData dataWithContentsOfURL:manifestURL options:0 error:NULL];
		NSDictionary *object = nil;
		NSError *parseError = nil;
		if (!MADPublicationParseLegacyReceiptDataForRestamp(data, &object, &parseError)) {
			if (blockError) *blockError = parseError ?: [self executionErrorWithCode:MADDocumentExecutionErrorNotVerified
				message:NSLocalizedString(@"The saved result could not be verified for the saved report.", @"Restamp failure when the receipt cannot be read.")];
			return NO;
		}
		NSMutableDictionary *manifest = [object mutableCopy];
		// Validate the two original binding fields as strings before comparing
		// or mutating them: a present JSON null or number would raise on
		// -isEqualToString: instead of refusing the malformed receipt cleanly.
		id originalGeneration = [manifest[@"generation"] isKindOfClass:[NSString class]]
			? manifest[@"generation"] : nil;
		id originalDefinition = [manifest[@"definitionSha256"] isKindOfClass:[NSString class]]
			? manifest[@"definitionSha256"] : nil;
		if (originalGeneration == nil || originalDefinition == nil ||
			![originalGeneration isEqualToString:current.identifier] ||
			![originalDefinition isEqualToString:previousDigest]) {
			if (blockError) *blockError = [self executionErrorWithCode:MADDocumentExecutionErrorStaleResult
				message:NSLocalizedString(@"The saved report no longer matches this result. Refresh the report before exporting.",
					@"Restamp refusal when the receipt does not describe the pre-save bytes of this result.")];
			return NO;
		}
		manifest[@"definitionSha256"] = committedDigest;
		// Require an explicit supported legacy version/shape and full candidate
		// validity before replacing generation.json: v3, unknown and malformed
		// receipts are never written, even temporarily.
		NSError *candidateError = nil;
		if (!MADPublicationValidateLegacyRestampCandidate((id<MADDocumentDataProtocol>)host, manifest,
														  parameters, committedDigest, &candidateError)) {
			if (blockError) *blockError = candidateError ?: [self executionErrorWithCode:MADDocumentExecutionErrorNotVerified
				message:NSLocalizedString(@"The saved result could not be verified for the saved report.", @"Restamp candidate validation failed.")];
			return NO;
		}
		NSData *updated = [NSJSONSerialization dataWithJSONObject:manifest options:0 error:NULL];
		if (updated == nil) {
			if (blockError) *blockError = [self executionErrorWithCode:MADDocumentExecutionErrorNotVerified
				message:NSLocalizedString(@"The saved result could not be verified for the saved report.", @"Restamp failure when the receipt cannot be encoded.")];
			return NO;
		}
		NSMutableData *withNewline = [updated mutableCopy];
		uint8_t newline = '\n';
		[withNewline appendBytes:&newline length:1];
		NSError *writePrivacyError = nil;
		if (![MADPrivateStorage writePrivateData:withNewline toURL:manifestURL error:&writePrivacyError]) {
			if (blockError) *blockError = writePrivacyError;
			return NO;
		}
		NSDictionary *validated = nil;
		NSError *validationError = nil;
		MADPublicationReceiptState state = MADPublicationReadReceiptWithParameters(host, parameters, &validated, &validationError);
		if (state != MADPublicationReceiptStateValid || validated == nil) {
			// Only a concurrent change between candidate validation and write can
			// reach this restore path; restore the previously read legacy bytes.
			(void)[MADPrivateStorage writePrivateData:data toURL:manifestURL error:NULL];
			if (blockError) {
				*blockError = validationError ?: [self executionErrorWithCode:MADDocumentExecutionErrorNotVerified
					message:NSLocalizedString(@"The saved result could not be verified for the saved report.", @"Restamp validation failure.")];
			}
			return NO;
		}
		validatedManifest = validated;
		return YES;
	});
	if (!ok) {
		if (error) *error = restampError ?: [self executionErrorWithCode:MADDocumentExecutionErrorNotVerified
			message:NSLocalizedString(@"The saved result could not be verified for the saved report.", @"Restamp failure.")];
		return NO;
	}
	[_publicationStateLock lock];
	_currentPublicationManifest = validatedManifest;
	_publicationLoadState = MADDocumentPublicationLoadStateVerified;
	_publicationLoadError = nil;
	[_publicationStateLock unlock];
	return YES;
}


- (void)dealloc {
	[_fallbackCacheWorkspace relinquishWithError:NULL];
}

@end
