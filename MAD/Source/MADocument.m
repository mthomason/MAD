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
#include <errno.h>
#include <stdio.h>
#include <unistd.h>
#import <Foundation/NSLock.h>
#import "MADocument.h"
#import <MAD/RptqStoreContext.h>
#import "MADModel.h"
#import "MADModelDocument.h"
#import "MADModelDatabase.h"
#import "MADImageThumbnail.h"
#import "MADArchiveManager.h"
#import "MADDocumentStore.h"
#import "MADPublication.h"
#import "MADPublicationReceipt.h"
#import "MADDocumentExecution.h"
#import "MADExecutionDefinition.h"
#import "MADocumentResult.h"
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
#import "MADQueryActiveQueryFields.h"
#import "MADRefreshTelemetry.h"
#import "MADConstants.h"
#import "MADocumentState.h"
#import "MADReportFormatter.h"
#import "MADDocumentRenderDataSource.h"
#import <MAD/MADVerifiedResultDelivery.h>
#import "MADVerifiedRenderingInternal.h"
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
#import "RptqDocumentElementImage.h"
#import "RptqQuery.h"
#import "RptqQuery+Extras.h"
#import "RptqTextStyle.h"
#import "RptqQueryGroup.h"
#import "RptqQuerySort.h"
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
#import <MADFoundation/MADPrivateStorage.h>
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

NSString * const MADocumentErrorDomain = @"com.everydayapps.mad.document";

static NSString * const MADDocumentInfoKeyVersion				= @"version";
static NSString * const MADDocumentInfoKeyGenerator				= @"generator";

static NSString * const MADDocumentTypeUtiMad					= @"com.everydayapps.productivity.mad";

void fail(char *, const char *, int);
void msg(const char *);
void madwarn(char *,  const char *);

void fail(char *__unused err, const char *__unused err2, int __unused n) { }
void msg(const char *__unused err) { }
void madwarn(char *__unused err,  const char *__unused err2) { }

@interface MADocument () <MADReportFormatterDataSource, MADCacheProtocol, MADDatabaseResultsProtocol, MADocumentDesignerProtocol, MADDocumentExecutionHost>

@property (readwrite, nonatomic, strong) MADReportFormatter *printingReportFormatter;

// The render half's reads, held once and shared with MADHeadlessDocument.
@property (nonatomic, strong) MADDocumentRenderDataSource *renderDataSource;

@property (nonatomic, readwrite, strong) RptqDocument *activeDocumentModel;
@property (nonatomic, readwrite, strong) RptqStoreContext *storeContext;

@property (nonatomic, readwrite, strong) NSMutableDictionary *extraInformation;
@property (nonatomic, readwrite, strong) UIImage *thumbnail;

@property (nonatomic, strong, readonly) MADDocumentExecution *execution;
@property (nonatomic, copy, nullable) NSString *sourceDigestAtOpen;
@property (nonatomic, assign) NSUInteger resultQueryChangeRevision;
@property (nonatomic, assign) BOOL resultVerified;
@property (nonatomic, copy, nullable) NSString *resultExecutionDefinitionDigest;
@property (nonatomic, copy, nullable) NSString *resultExpectedDiskDigest;
@property (nonatomic, copy, nullable) NSString *resultRowSemanticsSnapshot;
@property (nonatomic, copy, nullable) NSString *resultRowSemanticsFingerprint;
@property (nonatomic, copy, nullable) NSString *refreshExpectedRowSemanticsSnapshot;
@property (nonatomic, assign) NSUInteger publicationParameterRevision;
@property (nonatomic, assign) BOOL previewStateCacheValid;
@property (nonatomic, assign) NSUInteger previewStateChangeRevision;
@property (nonatomic, assign) NSUInteger previewStateQueryRevision;
@property (nonatomic, assign) NSUInteger previewStateParameterRevision;
@property (nonatomic, assign) NSUInteger previewStateResultIdentifierHash;
@property (nonatomic, assign) BOOL previewStateSnapshotMatches;
@property (nonatomic, assign) BOOL previewStateDefinitionAvailable;
@property (nonatomic, assign) BOOL previewStateDefinitionMatches;
@property (nonatomic, assign) BOOL previewStateFieldsIncomplete;
@property (nonatomic, copy, nullable) NSURL *sessionCacheDirectory;
@property (nonatomic, copy, nullable) NSURL *ownedSessionCacheDirectory;
@property (nonatomic, copy, nullable) NSString *refreshExpectedDefinitionDigest;
@property (nonatomic, assign) NSUInteger refreshExpectedQueryRevision;
@property (nonatomic, assign) NSUInteger refreshExpectedDefinitionRevision;
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> *refreshExpectedParameters;
@property (nonatomic, assign) BOOL refreshSessionOnly;
@property (nonatomic, assign) BOOL refreshPrepared;
@property (nonatomic, readwrite, strong) MADDatabase *database;
@property (nonatomic, readwrite, strong) MADQueryFull *mainQuery;

@property (nonatomic, readwrite, strong) NSMutableDictionary <NSNumber *, MADSectionLayoutManager *> *sectionLayoutManagers;

@property (nonatomic, readwrite, strong) MADModelDocument *documentModel;
@property (nonatomic, readwrite, strong) MTPaper *paper;
@property (nonatomic, readwrite, assign) BOOL hasExplicitPaperType;
@property (nonatomic, readwrite, assign) MTPaperType explicitPaperType;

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

@end

static NSString * _Nullable MADocumentExecutionDefinitionDigest(MADocument *document) {
	if (document == nil) return nil;
	RptqStoreContext *context = document.storeContext;
	if (context == nil || [context objectsForEntity:NSStringFromClass([RptqDocument class])].count == 0) {
		return nil;
	}
	MADExecutionDefinitionSnapshot *snapshot = [MADExecutionDefinitionSnapshot snapshotForDocument:document error:NULL];
	return snapshot.digest;
}

static NSString *MADocumentRowSemanticsFingerprintForDocument(MADocument *document) {
	if (document == nil) return @"";
	return MADPublicationRowSemanticsFingerprint(document, [document publicationParameterValues]) ?: @"";
}

static NSString *MADocumentRowSemanticsSnapshot(MADocument *document) {
	if (document == nil) return @"";
	NSString *fingerprint = MADocumentRowSemanticsFingerprintForDocument(document);
	NSString *definitionDigest = MADocumentExecutionDefinitionDigest(document);
	if (fingerprint.length == 0 || definitionDigest.length != 64) return @"";
	return [NSString stringWithFormat:@"MAD-ROW-SEMANTICS-SNAPSHOT-V3\n%@\n%@", fingerprint, definitionDigest];
}

@implementation MADocument
{
	NSUInteger _thumbnailRevision;
}
@synthesize renderQueryIdentifier = _renderQueryIdentifier;

@dynamic filename;
@dynamic refreshed;

@synthesize sectionLayoutManagers = _sectionLayoutManagers;
@synthesize database = _database;
@synthesize reportFormatter = _reportFormatter;
@synthesize cachedData = _cachedData;
@synthesize execution = _execution;

#pragma mark -
#pragma mark Adjust

- (NSUInteger)numberOfPages {
	return _reportFormatter != nil ? _reportFormatter.numberOfPages : 0;
}

- (NSUInteger)numberOfResults {
	MADDataTableFast *table = self.dataTable;
	return table != nil ? table.rowCounter : 0;
}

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
	if (refreshed) _thumbnailRevision++;
}

- (NSUInteger)thumbnailRevision {
	return _thumbnailRevision;
}

- (void)formatContentChange {
	[self.reportFormatter format:self.paperSize contentChanged:YES];
}

- (void)format {
	[self.reportFormatter format:self.paperSize contentChanged:NO];
}

- (void)dealloc {
	[_execution clearInstalledResult];
	if (_ownedSessionCacheDirectory != nil) {
		[[NSFileManager defaultManager] removeItemAtURL:_ownedSessionCacheDirectory error:NULL];
	}
	[RptqDataHelper cleanup];
	_thumbnail = nil;
}

- (MADDataTableFast *)dataTable {
	return self.execution.dataTable;
}

- (void)setDataTable:(MADDataTableFast *)dataTable {
	[self.execution setDataTable:dataTable];
}

#pragma mark - Publication and cache state (shared execution)

- (void)resetCache {
	_thumbnailRevision++;
	if (self.execution.suppressCacheLoad) {
		[self.execution resetCache];
		return;
	}
	NSError *error = nil;
	[self.execution loadPublishedResultWithParameters:self.effectivePublicationParameterValues error:&error];
	if (error != nil) {
		os_log_error(GetMadLog(), "Publication read: %@", error);
	}
	[self captureLoadedResultIdentity];
}

- (NSDictionary<NSString *, id> *)effectivePublicationParameterValues {
	id host = self;
	if ([host conformsToProtocol:@protocol(MADDocumentPublicationParameterConfiguration)]) {
		NSDictionary<NSString *, id> *values =
			((id<MADDocumentPublicationParameterConfiguration>)host).publicationParameterValues;
		return values.count > 0 ? [values copy] : nil;
	}
	return nil;
}

- (void)captureLoadedResultIdentity {
	RptqStoreContext *context = self.documentStore.context;
	self.resultQueryChangeRevision = context != nil ? context.queryChangeRevision : 0;
	self.resultExecutionDefinitionDigest = MADocumentExecutionDefinitionDigest(self);
	self.resultRowSemanticsSnapshot = self.currentResult != nil ? MADocumentRowSemanticsSnapshot(self) : nil;
	self.resultRowSemanticsFingerprint = self.currentResult != nil
		? MADocumentRowSemanticsFingerprintForDocument(self) : nil;
	self.previewStateCacheValid = NO;
	self.resultVerified = (self.execution.publicationLoadState == MADDocumentPublicationLoadStateVerified &&
						   self.currentResult != nil &&
						   self.resultExecutionDefinitionDigest.length == 64);
	self.resultExpectedDiskDigest = [self.fileURL.path length] > 0 && self.execution.publicationLoadState == MADDocumentPublicationLoadStateVerified
		? MADPublicationFileSHA256(self.fileURL) : nil;
	if (self.execution.publicationLoadState == MADDocumentPublicationLoadStateVerified) {
		// The current definition bytes must equal the receipt's fingerprint; a
		// failure here leaves the result unverified rather than blessing it.
		NSError *verifyError = nil;
		if (![self.execution verifyResult:self.currentResult
						   queryIdentifier:0
								parameters:self.effectivePublicationParameterValues
									 error:&verifyError]) {
			self.resultVerified = NO;
			self.resultExpectedDiskDigest = nil;
		}
	}
}

- (MADDocumentPublicationLoadState)publicationLoadState {
	return self.execution.publicationLoadState;
}

- (NSError *)publicationLoadError {
	return self.execution.publicationLoadError;
}

#pragma mark - Design preview and field availability state

- (nullable NSString *)resultColumnKeyForQueryField:(nullable RptqQueryField *)field {
	if (field == nil) return nil;
	NSString *outputKey = field.outputKey;
	if (outputKey.length > 0) return outputKey;
	RptqDatabaseSchemaField *schemaField = field.databaseSchemaField;
	RptqQueryTable *queryTable = field.inQueryTable;
	NSString *fieldName = schemaField.name;
	NSString *queryAlias = [queryTable queryAlias];
	if (fieldName.length == 0 || queryAlias.length == 0) return nil;
	RptqQuery *query = queryTable.inQuery;
	MADDatabase *database = [self.reportFormatter databaseForQuery:query] ?: self.database;
	if (database == nil) return nil;
	return [database queryKey:fieldName table:queryAlias];
}

/// YES when the installed rows do not contain every field the current layout
/// and query projection require.  This is a structural check on bindings and
/// materialized columns only: SQL NULL, empty strings, numeric zero and empty
/// results all keep their values and are not missing fields.
- (BOOL)computeFieldsIncompleteForResult:(MADDataResult *)result {
	RptqStoreContext *context = self.storeContext;
	RptqDocument *model = self.activeDocumentModel;
	if (context == nil || model == nil || result == nil) return NO;
	RptqQuery *renderedQuery = model.rootQuery ?: model.defaultDatabase.defaultQuery;
	if (renderedQuery == nil) return NO;
	NSSet<NSString *> *availableKeys = [NSSet setWithArray:result.columnKeys ?: @[]];
	for (RptqDocumentElementLabelDataField *label in
		 [context objectsForEntity:NSStringFromClass([RptqDocumentElementLabelDataField class])]) {
		RptqQueryField *field = label.referencesQueryField;
		if (field == nil) {
			// An unbound dynamic label cannot be satisfied by any refresh.  Composed
			// documents may keep per-node layouts, so only refuse an ordinary report.
			if (model.rootQuery == nil) return YES;
			continue;
		}
		RptqQuery *owner = field.inQueryTable.inQuery;
		if (owner != nil && owner.identifier != renderedQuery.identifier) continue;
		NSString *key = [self resultColumnKeyForQueryField:field];
		if (key.length == 0 || ![availableKeys containsObject:key]) return YES;
	}
	MADQueryActiveQueryFields *active = [[MADQueryActiveQueryFields alloc] initWithContext:context
																				 query:renderedQuery
																		  requiredFields:nil];
	for (RptqQueryField *field in active.queryFields) {
		NSString *key = [self resultColumnKeyForQueryField:field];
		if (key.length == 0 || ![availableKeys containsObject:key]) return YES;
	}
	return NO;
}

- (void)updatePreviewStateIfNeeded {
	@synchronized (self) {
		RptqStoreContext *context = self.storeContext;
		NSUInteger changeRevision = context != nil ? context.changeRevision : 0;
		NSUInteger queryRevision = context != nil ? context.queryChangeRevision : 0;
		NSUInteger parameterRevision = self.publicationParameterRevision;
		MADDataResult *result = self.currentResult;
		NSUInteger resultHash = [result.identifier hash];
		if (self.previewStateCacheValid &&
			self.previewStateChangeRevision == changeRevision &&
			self.previewStateQueryRevision == queryRevision &&
			self.previewStateParameterRevision == parameterRevision &&
			self.previewStateResultIdentifierHash == resultHash) {
			return;
		}
		BOOL matches = NO;
		BOOL definitionAvailable = NO;
		BOOL definitionMatches = NO;
		BOOL incomplete = NO;
		if (result != nil) {
			// Preview/stale eligibility follows query, source and parameter row
			// semantics; execution-definition identity is tracked separately so a
			// layout-only field reference can still produce the UX.3 incomplete
			// design preview while exact definition identity blocks restamp/export.
			NSString *storedFingerprint = self.resultRowSemanticsFingerprint;
			NSString *currentFingerprint = MADocumentRowSemanticsFingerprintForDocument(self);
			matches = storedFingerprint.length > 0 && currentFingerprint.length > 0 &&
				[currentFingerprint isEqualToString:storedFingerprint];
			NSString *storedDefinition = self.resultExecutionDefinitionDigest;
			NSString *currentDefinition = MADocumentExecutionDefinitionDigest(self);
			definitionAvailable = storedDefinition.length == 64 && currentDefinition.length == 64;
			definitionMatches = definitionAvailable &&
				[currentDefinition isEqualToString:storedDefinition];
			incomplete = [self computeFieldsIncompleteForResult:result];
		}
		self.previewStateSnapshotMatches = matches;
		self.previewStateDefinitionAvailable = definitionAvailable;
		self.previewStateDefinitionMatches = definitionMatches;
		self.previewStateFieldsIncomplete = incomplete;
		self.previewStateChangeRevision = changeRevision;
		self.previewStateQueryRevision = queryRevision;
		self.previewStateParameterRevision = parameterRevision;
		self.previewStateResultIdentifierHash = resultHash;
		self.previewStateCacheValid = YES;
	}
}

- (BOOL)isCurrentResultStaleForQueryChange {
	RptqStoreContext *context = self.storeContext;
	if (context != nil && context.queryChangeRevision != self.resultQueryChangeRevision) return YES;
	if (self.currentResult == nil) return NO;
	[self updatePreviewStateIfNeeded];
	return !self.previewStateSnapshotMatches;
}

- (BOOL)isCurrentResultIncompleteForCurrentLayout {
	if (self.currentResult == nil) return NO;
	[self updatePreviewStateIfNeeded];
	return self.previewStateFieldsIncomplete;
}

- (BOOL)resultVerified {
	// A query, parameter or source change after the refresh makes the installed
	// rows describe a definition or binding that no longer exists.  The rows may
	// still be previewed under a clearly labelled previous/design state, but they
	// are never verified for the changed query.  An incomplete layout that adds
	// only missing materialized fields keeps the prior verified rows under the
	// UX.3 design-preview contract; export still refuses incomplete and the
	// exact execution-definition identity still gates legacy restamp.
	if (!_resultVerified || self.isCurrentResultStaleForQueryChange) return NO;
	if (self.currentResult == nil) return NO;
	[self updatePreviewStateIfNeeded];
	if (self.previewStateDefinitionMatches) return YES;
	return self.previewStateDefinitionAvailable && self.previewStateFieldsIncomplete;
}

- (BOOL)canDesignPreviewCurrentResult {
	if (self.currentResult == nil) return NO;
	[self updatePreviewStateIfNeeded];
	return self.previewStateSnapshotMatches;
}

- (BOOL)isDesignPreviewMode {
	if (self.currentResult == nil) return NO;
	[self updatePreviewStateIfNeeded];
	BOOL staleOrIncomplete = self.isCurrentResultStaleForQueryChange ||
		self.previewStateFieldsIncomplete;
	return staleOrIncomplete && self.previewStateSnapshotMatches;
}

- (nullable NSURL *)ensureOwnedSessionCacheDirectoryWithError:(NSError * _Nullable * _Nullable)error {
	if (self.ownedSessionCacheDirectory != nil &&
		[[NSFileManager defaultManager] fileExistsAtPath:self.ownedSessionCacheDirectory.path]) {
		return self.ownedSessionCacheDirectory;
	}
	NSURL *directory = [[MADURLFactory newURLLocalTemporaryDirectory]
		URLByAppendingPathComponent:
			[NSString stringWithFormat:@"mad-session-%@", NSUUID.UUID.UUIDString] isDirectory:YES];
	NSError *createError = nil;
	if (![MADPrivateStorage prepareManagedDirectoryAtURL:directory
										 createIfMissing:YES
												   error:&createError]) {
		if (error) *error = createError;
		return nil;
	}
	self.ownedSessionCacheDirectory = directory;
	return directory;
}

- (void)removeOwnedSessionCacheDirectory {
	NSURL *owned = self.ownedSessionCacheDirectory;
	self.ownedSessionCacheDirectory = nil;
	if (owned != nil) {
		[[NSFileManager defaultManager] removeItemAtURL:owned error:NULL];
	}
}

- (BOOL)prepareForRefreshWithError:(NSError * _Nullable * _Nullable)error {
	@synchronized (self) {
		NSFileManager *fileManager = [NSFileManager defaultManager];
		NSURL *target = self.saveTargetURL ?: self.fileURL;
		RptqStoreContext *context = self.storeContext;
		BOOL fileExists = target != nil && [fileManager fileExistsAtPath:target.path];
		BOOL cleanSaved = target != nil && fileExists && !self.hasUnsavedChanges &&
			(context == nil || !context.hasChanges);
		if (cleanSaved) {
			if (self.sourceDigestAtOpen.length == 0) {
				self.sourceDigestAtOpen = MADPublicationFileSHA256(target);
			}
			NSString *currentDigest = MADPublicationFileSHA256(target);
			if (currentDigest == nil ||
				(self.sourceDigestAtOpen.length > 0 &&
				 ![currentDigest isEqualToString:self.sourceDigestAtOpen])) {
				if (error) {
					*error = [NSError errorWithDomain:MADocumentErrorDomain
												 code:MADocumentErrorSourceChanged
											 userInfo:@{ NSLocalizedDescriptionKey:
						NSLocalizedString(@"The report changed on disk since it was opened. Reopen it before refreshing.",
							@"Refresh refusal when the saved report was replaced or removed externally.") }];
				}
				self.refreshExpectedDefinitionDigest = nil;
				return NO;
			}
			self.sessionCacheDirectory = nil;
			self.refreshExpectedDefinitionDigest = currentDigest;
		} else {
			NSError *sessionError = nil;
			NSURL *owned = [self ensureOwnedSessionCacheDirectoryWithError:&sessionError];
			if (owned == nil) {
				if (error) *error = sessionError ?: [NSError errorWithDomain:MADocumentErrorDomain
																		 code:MADocumentErrorRefreshPreparationFailed
																	 userInfo:nil];
				return NO;
			}
			self.sessionCacheDirectory = owned;
			self.refreshExpectedDefinitionDigest = nil;
		}
		self.refreshPrepared = YES;
		self.refreshSessionOnly = !cleanSaved;
		self.refreshExpectedQueryRevision = context != nil ? context.queryChangeRevision : 0;
		self.refreshExpectedDefinitionRevision = context != nil ? context.changeRevision : 0;
		self.refreshExpectedParameters = [self.effectivePublicationParameterValues copy];
		self.refreshExpectedRowSemanticsSnapshot = MADocumentRowSemanticsSnapshot(self);
		return YES;
	}
}

- (BOOL)verifyCurrentResultForExportWithError:(NSError * _Nullable * _Nullable)error {
	MADDataResult *result = self.currentResult;
	if (result == nil) {
		if (error) *error = [NSError errorWithDomain:MADocumentErrorDomain
												code:MADocumentErrorResultMissing
											userInfo:@{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"There is no report result to print or export. Refresh the report first.",
				@"Export refusal when no result is installed.") }];
		return NO;
	}
	if ([self isCurrentResultStaleForQueryChange]) {
		if (error) *error = [NSError errorWithDomain:MADocumentErrorDomain
												code:MADocumentErrorResultStale
											userInfo:@{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"The query changed after this result was refreshed. Refresh the report before printing or exporting.",
				@"Export refusal after a query edit made the result stale.") }];
		return NO;
	}
	if ([self isCurrentResultIncompleteForCurrentLayout]) {
		if (error) *error = [NSError errorWithDomain:MADocumentErrorDomain
												code:MADocumentErrorResultIncomplete
											userInfo:@{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"The report layout uses fields that are not in the current result. Refresh the report before printing or exporting.",
				@"Export refusal when a newly placed label references a field absent from the materialized rows.") }];
		return NO;
	}
	// A definition change that keeps the layout complete (for example a field
	// binding that drops a materialized column, or a filter/source change that
	// did not advance the store's query revision) still invalidates the rows.
	// Incomplete-layout design previews return ResultIncomplete above.
	[self updatePreviewStateIfNeeded];
	if (!self.previewStateDefinitionMatches) {
		if (error) *error = [NSError errorWithDomain:MADocumentErrorDomain
												code:MADocumentErrorResultStale
											userInfo:@{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"The query changed after this result was refreshed. Refresh the report before printing or exporting.",
				@"Export refusal after a query edit made the result stale.") }];
		return NO;
	}
	NSError *verifyError = nil;
	NSDictionary<NSString *, id> *parameters = self.resultVerified
		? self.effectivePublicationParameterValues : nil;
	BOOL verified = [self.execution verifyResult:result
								 queryIdentifier:0
									  parameters:parameters
										   error:&verifyError];
	if (!verified) {
		if (error) {
			NSMutableDictionary *info = [NSMutableDictionary dictionary];
			info[NSLocalizedDescriptionKey] = NSLocalizedString(@"The saved result could not be verified. Refresh the report before printing or exporting.",
				@"Export refusal when a cached or prior result fails verification.");
			if (verifyError != nil) {
				info[NSLocalizedFailureReasonErrorKey] = verifyError.localizedDescription;
				info[NSUnderlyingErrorKey] = verifyError;
			}
			*error = [NSError errorWithDomain:MADocumentErrorDomain
										 code:MADocumentErrorResultNotVerified
									 userInfo:info];
		}
		return NO;
	}
	return YES;
}

- (NSDictionary<NSString *, id> *)publicationParameterValues {
	return self.execution.publicationParameterValues;
}

- (void)setPublicationParameterValues:(NSDictionary<NSString *, id> *)publicationParameterValues {
	@synchronized (self) {
		self.publicationParameterRevision += 1;
		self.previewStateCacheValid = NO;
		self.execution.publicationParameterValues = publicationParameterValues;
	}
}

- (MADDataResult *)currentResult {
	return self.execution.currentResult;
}

- (MADDataResult *)pendingResult {
	return self.execution.pendingResult;
}

- (NSDictionary<NSNumber *, MADDataResult *> *)nodeResults {
	return self.execution.nodeResults;
}

- (void)setNodeResults:(NSDictionary<NSNumber *, MADDataResult *> *)results {
	[self.execution setNodeResults:results];
}

- (MADDataResult *)beginRefreshResultWithError:(NSError * __autoreleasing *)error {
	return [self.execution beginRefreshResultWithError:error];
}

- (BOOL)publishPendingResultWithError:(NSError * __autoreleasing *)error {
	return [self publishPendingResult:self.pendingResult
				installingNodeResults:nil
					 refreshTelemetry:nil
								error:error];
}

- (BOOL)publishPendingResult:(MADDataResult *)pendingResult
	   installingNodeResults:(NSDictionary<NSNumber *, MADDataResult *> *)nodeResults
			refreshTelemetry:(MADRefreshTelemetry *)telemetry
					   error:(NSError * __autoreleasing *)error {
	MADPublicationCommitValidationBlock validator = nil;
	NSString *expectedDigest = self.refreshExpectedDefinitionDigest;
	NSString *expectedRowSemantics = self.refreshExpectedRowSemanticsSnapshot;
	if (expectedDigest.length > 0 || expectedRowSemantics.length > 0) {
		__weak typeof(self) weakSelf = self;
		validator = ^BOOL(NSURL *__unused cacheDirectory, NSString *definitionFingerprint, NSError **validationError) {
			MADocument *strongSelf = weakSelf;
			NSString *currentExpected = nil;
			@synchronized (strongSelf) {
				currentExpected = strongSelf.refreshExpectedDefinitionDigest;
			}
			if (currentExpected.length > 0 && definitionFingerprint != nil &&
				![definitionFingerprint isEqualToString:currentExpected]) {
				if (validationError) {
					*validationError = [NSError errorWithDomain:MADocumentErrorDomain
														   code:MADocumentErrorSourceChanged
													   userInfo:@{ NSLocalizedDescriptionKey:
						NSLocalizedString(@"The report changed on disk while it was refreshing. Refresh the report again to publish a verified result.",
							@"Refresh refusal when the saved report changed between preparation and publication.") }];
				}
				return NO;
			}
			if (expectedRowSemantics.length > 0) {
				// A query, source or parameter binding edit made while the refresh
				// ran would publish rows that describe the earlier binding.  Refuse
				// rather than letting those rows become the verified result.
				NSString *currentSemantics = MADocumentRowSemanticsSnapshot(strongSelf);
				if (![currentSemantics isEqualToString:expectedRowSemantics]) {
					if (validationError) {
						*validationError = [NSError errorWithDomain:MADocumentErrorDomain
															   code:MADocumentErrorResultStale
														   userInfo:@{ NSLocalizedDescriptionKey:
							NSLocalizedString(@"The query or its parameters changed while the report was refreshing. Refresh the report again.",
								@"Refresh refusal when query semantics or parameters changed between preparation and publication.") }];
					}
					return NO;
				}
			}
			return YES;
		};
	}
	BOOL published = [self.execution publishPendingResult:pendingResult
								 installingNodeResults:nodeResults
										  refreshTelemetry:telemetry
											validateCommit:validator
												didCommit:nil
													 error:error];
	if (published) {
		[self captureCommittedResultIdentity];
	}
	return published;
}

- (void)captureCommittedResultIdentity {
	RptqStoreContext *context = self.storeContext;
	NSUInteger queryRevision = context != nil ? context.queryChangeRevision : 0;
	NSUInteger expectedQueryRevision = self.refreshExpectedQueryRevision;
	NSDictionary<NSString *, id> *expectedParameters = self.refreshExpectedParameters;
	BOOL sessionOnly = self.refreshSessionOnly;
	self.resultQueryChangeRevision = expectedQueryRevision;
	self.resultRowSemanticsSnapshot = self.refreshExpectedRowSemanticsSnapshot
		?: MADocumentRowSemanticsSnapshot(self);
	self.resultRowSemanticsFingerprint = MADocumentRowSemanticsFingerprintForDocument(self);
	self.previewStateCacheValid = NO;
	self.resultVerified = NO;
	self.resultExecutionDefinitionDigest = MADocumentExecutionDefinitionDigest(self);
	self.resultExpectedDiskDigest = nil;
	MADDataResult *current = self.currentResult;
	if (current == nil) return;
	if (queryRevision != expectedQueryRevision) {
		// The query definition changed while the refresh ran; the materialized
		// rows describe the earlier definition and must not be treated as current.
		return;
	}
	if (sessionOnly) {
		// A session result is not a durable publication; its files are still
		// checked when used, and the next clean refresh publishes durably.
		return;
	}
	if (self.resultExecutionDefinitionDigest.length != 64) return;
	NSError *verifyError = nil;
	if ([self.execution verifyResult:current
						 queryIdentifier:0
							  parameters:expectedParameters ?: self.effectivePublicationParameterValues
								   error:&verifyError]) {
		self.resultVerified = YES;
		NSURL *diskURL = self.saveTargetURL ?: self.fileURL;
		self.resultExpectedDiskDigest = diskURL != nil ? MADPublicationFileSHA256(diskURL) : nil;
	} else {
		os_log_error(GetMadLog(), "Committed result failed verification: %@", verifyError);
	}
}

- (void)discardPendingResult {
	[self.execution discardPendingResult];
}

- (NSError *)discardPendingResult:(MADDataResult *)pendingResult {
	return [self.execution discardPendingResult:pendingResult];
}

- (MADDataResult *)loadResultFromColumnMapURL:(NSURL *)columnMapURL error:(NSError **)error {
	return [self.execution loadResultFromColumnMapURL:columnMapURL error:error];
}

- (MADDataResult *)loadResultFromColumnMapURL:(NSURL *)columnMapURL
							  queryIdentifier:(int64_t)queryIdentifier
										error:(NSError **)error {
	return [self.execution loadResultFromColumnMapURL:columnMapURL queryIdentifier:queryIdentifier error:error];
}

- (BOOL)installResult:(MADDataResult *)result
   forQueryIdentifier:(int64_t)queryIdentifier
			   isRoot:(BOOL)isRoot
				error:(NSError **)error {
	return [self.execution installResult:result
					 forQueryIdentifier:queryIdentifier
								  isRoot:isRoot
								   error:error];
}

- (MADRefreshTelemetry *)refreshTelemetryForResult:(MADDataResult *)result {
	return [self.execution refreshTelemetryForResult:result];
}

- (nullable NSDate *)publishedAtForResult:(nullable MADDataResult *)result {
	return [self.execution publishedAtForResult:result];
}

- (BOOL)writePublishedColumnMapData:(NSData *)data toURL:(NSURL *)url error:(NSError * __autoreleasing *)error {
	return [MADPrivateStorage writePrivateData: data toURL: url error: error];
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
		if (_documentStore == nil) {
			os_log_error(GetMadLog(), "Could not create an owner-private working copy for %s",
						 url.path.UTF8String);
			return nil;
		}
		_execution = [[MADDocumentExecution alloc] initWithHost:self];
		
		MADocumentState *documentState = [[MADocumentState alloc] init];
		self.documentStatus = documentState;
		
		NSMutableDictionary *extraInfo = [[NSMutableDictionary alloc] initWithCapacity: 3];
		self.extraInformation = extraInfo;
		
		if (databaseConnection != nil) {
			_database = [MADDatabase newDatabaseWithConnection: databaseConnection];
		}
		_database.delegate = self;
		// `object:` used to name the managed-object context -- which opened the store
		// lazily during init, right before the create flow's cleanup deleted it out
		// from under the open handle.  Register against nil and let the handlers
		// filter on the document's already-open store context (never the lazy
		// `storeContext` getter), so a pending notification from another context
		// -- the fixture writer, another open document, a legacy conversion -- cannot
		// open this document's store or mark it dirty.  Opening a store before the
		// archive is extracted creates an empty working copy stub that would then be
		// reused by the real open.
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
	// Keyed by the full document identity, never just the basename: two
	// same-named documents in different folders (and a Save As under a new
	// name) each get their own thumbnail path.  The document store's URL is
	// rebound on Save As, so the reader follows the current identity.
	NSURL *documentURL = self.documentStore.documentURL ?: (self.saveTargetURL ?: self.fileURL);
	if (documentURL == nil) return nil;
	return [MADURLFactory newURLThumbnailForURL: documentURL];
}

- (NSURL *)urlDataTableCache {
	return self.execution.urlDataTableCache;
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
	return self.sessionCacheDirectory ?: self.documentStore.cacheDirectory;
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

	// The extracted archive is the authoritative definition.  If the working-copy
	// store was opened before extraction -- for example by a caller reaching the
	// model before UIDocument finished opening -- that context describes a
	// placeholder store, not this document, and SQLite must not keep the old file
	// open while extraction replaces the working copy.  Closing drops any such
	// context (a no-op when none is open) and the cached model so the open below
	// loads the extracted store.
	[self.documentStore close];
	_activeDocumentModel = nil;
	_documentModel = nil;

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
		if (success) {
			[self readDocumentMetadata];
			self.sessionCacheDirectory = nil;
			[self removeOwnedSessionCacheDirectory];
			self.sourceDigestAtOpen = MADPublicationFileSHA256(url);
			self.resultQueryChangeRevision = self.storeContext.queryChangeRevision;
			self.resultVerified = NO;
			self.resultExpectedDiskDigest = nil;
			self.refreshPrepared = NO;
			self.refreshExpectedDefinitionDigest = nil;
			[self resetCache];
		}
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
	NSURL *thumbnailURL = self.thumbnailURL;
	NSString *thumbnailPath = thumbnailURL.path;
	// A thumbnail is an optional derived artifact: read it only from an
	// owner-private managed cache file; a failed privacy check yields a
	// placeholder and never blocks opening the document.
	if (thumbnailPath != nil &&
		[MADPrivateStorage managedDirectoryIsPrivateAtURL:thumbnailURL.URLByDeletingLastPathComponent] &&
		[MADPrivateStorage managedFileIsPrivateAtURL:thumbnailURL] &&
		[[NSFileManager defaultManager] fileExistsAtPath:thumbnailPath]) {
		imageData = [NSData dataWithContentsOfURL:thumbnailURL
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
/// Publishes a completed archive at a new document path without replacing an
/// object created by another operation.  RENAME_EXCL fails with EEXIST on an
/// existing target, so a racing creator's bytes stay intact and the caller can
/// report the refusal or retry with the next unique name.
static BOOL MADocumentPublishArchiveExclusively(NSURL *temporaryURL, NSURL *destinationURL, NSError **outError) {
	if (temporaryURL.path.length == 0 || destinationURL.path.length == 0) {
		if (outError != NULL) {
			*outError = [NSError errorWithDomain:MADocumentErrorDomain
											 code:MADocumentErrorSaveDestinationUnavailable
										 userInfo:@{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The document has no destination to save to.", @"Save error when no destination URL is available.") }];
		}
		return NO;
	}
	if (renamex_np(temporaryURL.path.fileSystemRepresentation,
				   destinationURL.path.fileSystemRepresentation, RENAME_EXCL) == 0) {
		return YES;
	}
	int code = errno;
	if (outError != NULL) {
		NSString *message = code == EEXIST
			? NSLocalizedString(@"A file already exists at the document destination.", @"Save error when creating a document whose destination already exists.")
			: [NSString stringWithFormat: NSLocalizedString(@"The document could not be saved at its destination: %s.", @"Save error when publishing the new archive fails."), strerror(code)];
		*outError = [NSError errorWithDomain:NSCocoaErrorDomain
										code:code == EEXIST ? NSFileWriteFileExistsError : NSFileWriteUnknownError
									userInfo:@{ NSLocalizedDescriptionKey: message,
												NSFilePathErrorKey: destinationURL.path ?: @"" }];
	}
	return NO;
}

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

/// Exclusive creation entry used by the create-document operation.  Unlike an
/// explicit Save As through -saveToURL:forSaveOperation: (which may deliberately
/// overwrite an existing destination), a brand-new document must not replace an
/// intervening file claimed at the same name; the caller reports the refusal
/// and retries with a fresh unique suggestion.
- (void)saveNewDocumentExclusivelyToURL:(NSURL *)url
					  completionHandler:(void (^ __nullable)(BOOL))completionHandler {
	NSURL *target = url ?: (self.saveTargetURL ?: self.fileURL);
	BOOL success = [self writeStoreAndArchiveToURL:target exclusiveCreation:YES error:NULL];
	if (success) {
		self.saveTargetURL = target;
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
	[self.execution clearInstalledResult];
	self.sessionCacheDirectory = nil;
	[self removeOwnedSessionCacheDirectory];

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
	return [self writeStoreAndArchiveToURL:destinationURL exclusiveCreation:NO error:outError];
}

- (BOOL)writeStoreAndArchiveToURL:(NSURL *)destinationURL
				exclusiveCreation:(BOOL)exclusiveCreation
							error:(NSError * __autoreleasing *)outError {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *target = destinationURL ?: (self.saveTargetURL ?: self.fileURL);
	if (target == nil) {
		if (outError != nil) {
			*outError = [NSError errorWithDomain:MADocumentErrorDomain
											code:MADocumentErrorSaveDestinationUnavailable
										userInfo:@{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The document has no destination to save to.", @"Save error when no destination URL is available.") }];
		}
		return NO;
	}
	if (exclusiveCreation && [fileManager fileExistsAtPath:target.path]) {
		if (outError != NULL) {
			*outError = [NSError errorWithDomain:NSCocoaErrorDomain
											code:NSFileWriteFileExistsError
										userInfo:@{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"A file already exists at the document destination.", @"Save error when creating a document whose destination already exists."),
				NSFilePathErrorKey: target.path ?: @"" }];
		}
		return NO;
	}
	NSURL *previousTarget = self.saveTargetURL ?: self.fileURL;
	BOOL pathChanged = previousTarget == nil || !MADocumentURLsReferToSamePath(previousTarget, target);
	BOOL refreshInFlight = self.pendingResult != nil;
	if (pathChanged && refreshInFlight) {
		if (outError != nil) {
			*outError = [NSError errorWithDomain:MADocumentErrorDomain
											code:MADocumentErrorSaveDuringRefresh
										userInfo:@{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"Wait for the current refresh to finish before saving under a different name.",
					@"Save As refusal while a refresh is still running.") }];
		}
		return NO;
	}
	NSString *previousDigest = (previousTarget != nil && [fileManager fileExistsAtPath:previousTarget.path])
		? MADPublicationFileSHA256(previousTarget) : nil;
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
	if (![self.documentStore ensureWorkingDirectoryWithError:&directoryError]) {
		if (outError != nil) { *outError = directoryError; }
		return NO;
	}
	[self writeDocumentMetadata];

	NSURL *archiveDestination = target;
	NSURL *temporaryArchiveURL = nil;
	if (exclusiveCreation) {
		temporaryArchiveURL = [target.URLByDeletingLastPathComponent URLByAppendingPathComponent:
			[NSString stringWithFormat:@".mad-create-%@.mad", NSUUID.UUID.UUIDString]];
		archiveDestination = temporaryArchiveURL;
	}
	MADArchiveManager *archiveManager = [[MADArchiveManager alloc] initWithFileWrapperURL:self.urlGuts
																		   archiveURL:archiveDestination];
	archiveManager.checkpointed = YES;
	archiveManager.composed = composed;
	archiveManager.madql = self.storeContext.store.isMADQLStore;
	archiveManager.madqlExtended = self.storeContext.store.isMADQLExtendedStore;
	archiveManager.fieldImage = [self.storeContext hasFieldImageElements];
	archiveManager.canonicalBarcode = [self.storeContext hasCanonicalBarcodeElements];
	NSError *archiveError = nil;
	if (![archiveManager archive:YES error:&archiveError]) {
		if (temporaryArchiveURL != nil) [fileManager removeItemAtURL:temporaryArchiveURL error:NULL];
		if (outError != nil) {
			*outError = archiveError ?: [NSError errorWithDomain: NSStringFromClass([self class])
															code: 21
														userInfo: @{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The document could not be written.", @"Save error when archiving fails without a detailed error.") }];
		}
		return NO;
	}
	if (exclusiveCreation) {
		NSError *publishError = nil;
		if (!MADocumentPublishArchiveExclusively(temporaryArchiveURL, target, &publishError)) {
			[fileManager removeItemAtURL:temporaryArchiveURL error:NULL];
			if (outError != NULL) *outError = publishError;
			return NO;
		}
	}
	NSString *committedDigest = MADPublicationFileSHA256(target);
	self.saveTargetURL = target;
	if (pathChanged) {
		// Relative sources resolve against the saved document's directory, so a
		// Save As to another location must rebuild the connection from the new
		// target on the next use.  The cache/publication namespace follows the new
		// document identity; a result from the old identity is not published under
		// it (and a cache at the destination may belong to the previous file there).
		self.database = nil;
		[self resetMainQuery];
		[self.documentStore rebindDocumentURL: target];
		[self.execution rebindCacheNamespace];
		self.sessionCacheDirectory = nil;
		[self removeOwnedSessionCacheDirectory];
		self.sourceDigestAtOpen = committedDigest;
		self.resultQueryChangeRevision = self.storeContext.queryChangeRevision;
		self.resultVerified = NO;
		self.resultExecutionDefinitionDigest = nil;
		self.resultExpectedDiskDigest = nil;
		self.refreshPrepared = NO;
		@synchronized (self) {
			self.refreshExpectedDefinitionDigest = nil;
		}
		return YES;
	}
	self.sourceDigestAtOpen = committedDigest;
	RptqStoreContext *context = self.storeContext;
	NSUInteger queryRevision = context != nil ? context.queryChangeRevision : 0;
	NSUInteger definitionRevision = context != nil ? context.changeRevision : 0;
	if (refreshInFlight && self.refreshPrepared) {
		// A same-path save during an in-flight refresh may update the bytes the
		// commit expects only when the definition the refresh is testing is the
		// one that was saved.  Otherwise the commit validator keeps the earlier
		// digest and the refresh fails closed.
		@synchronized (self) {
			if (self.pendingResult != nil &&
				queryRevision == self.refreshExpectedQueryRevision &&
				definitionRevision == self.refreshExpectedDefinitionRevision) {
				self.refreshExpectedDefinitionDigest = committedDigest;
			}
		}
	}
	NSString *currentDefinitionDigest = MADocumentExecutionDefinitionDigest(self);
	BOOL queryCompatible = (queryRevision == self.resultQueryChangeRevision);
	BOOL definitionCompatible = currentDefinitionDigest.length == 64 &&
		self.resultExecutionDefinitionDigest.length == 64 &&
		[currentDefinitionDigest isEqualToString:self.resultExecutionDefinitionDigest];
	if (self.resultVerified && queryCompatible && definitionCompatible &&
		previousDigest.length > 0 && committedDigest.length > 0 &&
		![previousDigest isEqualToString:committedDigest]) {
		NSError *restampError = nil;
		if ([self.execution restampReceiptAfterSaveFromDigest:previousDigest
													 toDigest:committedDigest
						   expectedExecutionDefinitionDigest:self.resultExecutionDefinitionDigest
														error:&restampError]) {
			self.resultExpectedDiskDigest = committedDigest;
		} else {
			os_log_error(GetMadLog(), "Could not bind the saved result to the new archive bytes: %@", restampError);
			self.resultVerified = NO;
			self.resultExpectedDiskDigest = nil;
		}
	} else if (_resultVerified && (!queryCompatible || !definitionCompatible || self.isCurrentResultStaleForQueryChange)) {
		self.resultVerified = NO;
		self.resultExpectedDiskDigest = nil;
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
		NSURL *thumbnailURL = self.thumbnailURL;
		if (thumbnailURL != nil &&
			[MADPrivateStorage managedDirectoryIsPrivateAtURL:thumbnailURL.URLByDeletingLastPathComponent] &&
			[MADPrivateStorage managedFileIsPrivateAtURL:thumbnailURL]) {
			NSData *imageData = [NSData dataWithContentsOfURL:thumbnailURL
													  options:NSDataReadingUncached
														error:NULL];
			if (imageData != nil) thumbnail = [UIImage imageWithData:imageData];
		}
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

// These handlers must never call the lazy -storeContext getter: a notification
// posted by a different context while this document is opening would open an
// empty working-copy store before -readFromURL:error: extracts the archive, and
// the real open would then keep that empty context.  Only an already-open
// document store context can be the sender we care about.

- (void)handleManagedObjectContextDidChange:(NSNotification *)notification {
	RptqStoreContext *openContext = self.documentStore.context;
	if (openContext == nil || notification.object != openContext) return;
	self.documentStatus.needsSave = YES;
	self.documentStatus.contextChagned = YES;
}

- (void)handleManagedObjectContextDidSave:(NSNotification *)notification {
	RptqStoreContext *openContext = self.documentStore.context;
	if (openContext == nil || notification.object != openContext) return;
	self.documentStatus.saveInProgress = NO;
	self.documentStatus.needsSave = NO;
}

- (void)handleManagedObjectContextWillSave:(NSNotification *)notification {
	RptqStoreContext *openContext = self.documentStore.context;
	if (openContext == nil || notification.object != openContext) return;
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

- (BOOL)usesVerifiedPublicationReads {
	return YES;
}

- (void)executionClearImplicitRenderPin {
	[_renderDataSource clearImplicitPin];
}

- (MADDocumentRenderDataSource *)renderDataSource {
	if (_renderDataSource == nil) {
		_renderDataSource = [[MADDocumentRenderDataSource alloc] initWithDocument: self];
	}
	return _renderDataSource;
}

- (nullable MADVerifiedRenderBinding *)verifiedRenderBinding {
	id<MADVerifiedRenderHostInspection> host = (id<MADVerifiedRenderHostInspection>)self.renderDataSource;
	if (![host respondsToSelector:@selector(verifiedRenderBinding)]) return nil;
	return [host verifiedRenderBinding];
}

- (nullable NSError *)verifiedRenderFailure {
	id<MADVerifiedRenderHostInspection> host = (id<MADVerifiedRenderHostInspection>)self.renderDataSource;
	if (![host respondsToSelector:@selector(verifiedRenderFailure)]) return nil;
	return [host verifiedRenderFailure];
}

- (void)noteVerifiedRenderFailure:(NSError *)error {
	id<MADVerifiedRenderHostInspection> host = (id<MADVerifiedRenderHostInspection>)self.renderDataSource;
	if ([host respondsToSelector:@selector(noteVerifiedRenderFailure:)]) {
		[host noteVerifiedRenderFailure:error];
	}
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

- (nullable MADVisiblePageAggregateScheduler *)visiblePageAggregateScheduler {
	return self.renderDataSource.visiblePageAggregateScheduler;
}

- (void)setVisiblePageAggregateScheduler:(nullable MADVisiblePageAggregateScheduler *)visiblePageAggregateScheduler {
	self.renderDataSource.visiblePageAggregateScheduler = visiblePageAggregateScheduler;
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

- (nullable __kindof NSObject <NSCopying, NSSecureCoding> *)firstLastAggregateValueForField:(NSString *)columnKey
	function:(MTAggregateFunctionType)function
	scope:(MTAggregateGroupByType)scope
	groupKeys:(nullable NSArray *)groupKeys
	groupNumber:(int64_t)groupNumber
	pageIndex:(NSUInteger)pageIndex
	error:(NSError * _Nullable __autoreleasing *)error {
	return [self.renderDataSource firstLastAggregateValueForField:columnKey
		function:function scope:scope groupKeys:groupKeys groupNumber:groupNumber
		pageIndex:pageIndex error:error];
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
		RptqQueryField *boundField = nil;
		if ([documentObject isKindOfClass:[RptqDocumentElementLabelDataField class]]) {
			boundField = ((RptqDocumentElementLabelDataField *)documentObject).referencesQueryField;
		} else if ([documentObject isKindOfClass:[RptqDocumentElementImage class]]) {
			boundField = ((RptqDocumentElementImage *)documentObject).referencesField;
		} else {
			continue;
		}
		if (boundField.inQueryTable.identifier != deleatedTableObjectID) continue;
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
	// Keep the owner-private workspace root and clear its working-copy contents
	// while the store is closed: the create flow reopens and writes a new store
	// into the same private workspace.
	NSError *clearError = nil;
	if (![self.documentStore clearWorkingCopyContentsWithError:&clearError]) {
		os_log_error(GetMadLog(), "Could not clear the document working copy: %s",
					 clearError.localizedDescription.UTF8String);
	}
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
