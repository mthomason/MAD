//
//  MADOperationRefresh.m
//  MAD Designer
//
//  Created by Michael Thomason on 3/15/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADOperationRefresh.h"
#if defined(MAD_TEST_HOOKS)
#import "MADReceiptV3Writer.h"
#import "MADReceiptV3WriterInternal.h"
#endif
#import "MADOperationRefreshInitialize.h"
#import "MADOperationRefreshInitalizeMainDataTable.h"
#import <MADFoundation/madlog.h>

#import <MADAPI/MADDatabaseConnection.h>
#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseDataBinding.h>
#import <MADAPI/MADQuery.h>
#import <MADAPI/MADConnectionsPropertiesProtocol.h>

#import <MADFoundation/MADCredential.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADPrivateStorage.h>

#import <MADSqlite3/MADDataTableFast.h>

#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADDocumentExecution.h>
#import <MAD/MADPublication.h>
#import <MAD/MADQLError.h>
#import <MAD/RptqStoreContext.h>
#import <MAD/MADConstants.h>
#import <MAD/MADOperationHoldsCredentialsProtocol.h>
#import <MAD/MADQueryFull.h>

#import "MADQueryPredicate.h"
#import "MADDatabase+Constructor.h"
#import "MADDatabaseConnection+Constructor.h"
#import "RptqDocument+Extras.h"
#import "RptqDocument.h"
#import "RptqQuery.h"
#import "RptqQuery+Extras.h"
#import "RptqQueryTable+Extras.h"
#import "RptqQueryTable.h"
#import "RptqQueryLinks.h"
#import "RptqQueryField.h"
#import "RptqQueryPredicate.h"
#import "RptqDatabase.h"
#import "RptqDatabaseSchemaField.h"
#import "RptqDatabaseSchemaTable.h"
#import "RptqDatabaseCredentals+Extras.h"

#import <MADDataStructures/MTGraph.h>
#import <MADDataStructures/MTVertex.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>

#import <sqlite3.h>

#import <Foundation/NSFileManager.h>
#import <Foundation/NSLock.h>
#import <Foundation/NSUUID.h>


// The operation's own domain.  It used to borrow @"MADCache" for a missing
// credential, which reads as a fault in the result cache rather than in the
// credentials the caller never supplied.
NSString * const MADOperationRefreshErrorDomain = @"com.everydayapps.operation.refresh";

NSString * const MADOperationRefreshSourceNameKey = @"MADOperationRefreshSourceName";
NSString * const MADOperationRefreshSourceConnectionStringKey = @"MADOperationRefreshSourceConnectionString";
NSString * const MADOperationRefreshSourceQueryIdentifierKey = @"MADOperationRefreshSourceQueryIdentifier";

static const short errNoDocument = 3842;

static NSString *MADRefreshNewGenerationIdentifier(id document) {
#if defined(MAD_TEST_HOOKS)
	if (MADReceiptV3WriterDocumentUsesReceiptV3Generations(document)) {
		return MADReceiptV3WriterCanonicalUUID();
	}
#else
	(void)document;
#endif
	return NSUUID.UUID.UUIDString;
}

static NSError *MADOperationRefreshCancelledError(void) {
	return [NSError errorWithDomain: MADOperationRefreshErrorDomain
							   code: MADOperationRefreshErrorCancelled
						   userInfo: @{
		NSLocalizedDescriptionKey : NSLocalizedString(@"The refresh was cancelled before publication.", @"Refresh cancelled before publication."),
		NSLocalizedFailureReasonErrorKey : NSLocalizedString(@"Cancellation took effect before the new result was committed; the previous result was left unchanged.", @"Refresh cancellation reason."),
		@"code": @"E_CANCELLED"
	}];
}

/// Translate a publication-layer stale staging refusal into the refresh
/// operation's stable error contract (the same code the pre-execution
/// adapter returned), preserving the descriptive message.
static NSError *MADOperationRefreshPublicationError(NSError *publishError) {
	if (publishError == nil) return nil;
	if ([publishError.domain isEqualToString: MADDocumentExecutionErrorDomain] &&
		publishError.code == MADDocumentExecutionErrorStaleResult) {
		return [NSError errorWithDomain: MADOperationRefreshErrorDomain
								   code: MADOperationRefreshErrorStale
							   userInfo: @{ NSLocalizedDescriptionKey:
			publishError.localizedDescription ?: NSLocalizedString(@"A newer refresh superseded the staged result; it was not published.", @"Stale publication refused.") }];
	}
	return publishError;
}

static BOOL MADOperationRefreshIsCancellationError(id error) {
	return [error isKindOfClass: [NSError class]] &&
		[((NSError *)error).domain isEqualToString: MADOperationRefreshErrorDomain] &&
		((NSError *)error).code == MADOperationRefreshErrorCancelled;
}

static BOOL MADOperationRefreshErrorsContainCancellation(NSArray *errors) {
	for (id error in errors) {
		if (MADOperationRefreshIsCancellationError(error)) return YES;
	}
	return NO;
}

/// The one place the cancellation-versus-publication decision is made.  A
/// cancellation requested before -enterCommitForOperation: wins; one requested
/// once that returns YES is late and ignored, so a committed publication always
/// reports its own success or failure.  The lock covers only the small state
/// transition, never network calls, staging I/O or callbacks.
@interface MADRefreshCommitGate : NSObject
@property (nonatomic, readonly) BOOL commitReached;
@property (nonatomic, readonly) BOOL cancelledBeforeCommit;
@property (nonatomic, readonly) BOOL lateCancellationIgnored;
- (BOOL)requestCancel;
- (BOOL)cancellationRequestedForOperation:(NSOperation *)operation;
- (BOOL)enterCommitForOperation:(NSOperation *)operation;
- (void)close;
@end

@implementation MADRefreshCommitGate {
	NSLock *_lock;
	BOOL _commitReached;
	BOOL _cancelRequested;
	BOOL _lateCancelIgnored;
	BOOL _closed;
}

- (instancetype)init {
	if (self = [super init]) {
		_lock = [[NSLock alloc] init];
	}
	return self;
}

- (BOOL)requestCancel {
	[_lock lock];
	if (_commitReached || _closed) {
		if (_commitReached) _lateCancelIgnored = YES;
		[_lock unlock];
		return NO;
	}
	_cancelRequested = YES;
	[_lock unlock];
	return YES;
}

- (BOOL)cancellationRequestedForOperation:(NSOperation *)operation {
	[_lock lock];
	BOOL requested = _cancelRequested;
	[_lock unlock];
	return requested || operation.isCancelled;
}

- (BOOL)enterCommitForOperation:(NSOperation *)operation {
	[_lock lock];
	if (_cancelRequested || _closed || operation.isCancelled) {
		_cancelRequested = YES;
		[_lock unlock];
		return NO;
	}
	_commitReached = YES;
	[_lock unlock];
	return YES;
}

- (void)close {
	[_lock lock];
	_closed = YES;
	[_lock unlock];
}

- (BOOL)commitReached {
	[_lock lock];
	BOOL value = _commitReached;
	[_lock unlock];
	return value;
}

- (BOOL)cancelledBeforeCommit {
	[_lock lock];
	BOOL value = _cancelRequested && !_commitReached;
	[_lock unlock];
	return value;
}

- (BOOL)lateCancellationIgnored {
	[_lock lock];
	BOOL value = _lateCancelIgnored;
	[_lock unlock];
	return value;
}

@end

// The portable store context is main-queue-owned.  Marshal store reads onto
// the main queue (inline when already there) rather than taking a lock in
// every accessor.  See docs/project/registers/BUGS.md "The refresh path reads the shared store
// context from operation-queue threads".
static void MADOperationRefreshRunOnMain(dispatch_block_t block) {
	if ([NSThread isMainThread]) block();
	else dispatch_sync(dispatch_get_main_queue(), block);
}

@interface MADDataResult ()
@property (nonatomic, copy, readwrite) NSString *identifier;
@property (nonatomic, strong, readwrite) MADDataTableFast *dataTable;
@property (nonatomic, copy, readwrite) NSURL *rowDatabaseURL;
@property (nonatomic, copy, readwrite) NSURL *columnMapURL;
@end

@implementation MADDataResult

- (instancetype)initWithIdentifier:(NSString *)identifier
                         dataTable:(MADDataTableFast *)dataTable
                    rowDatabaseURL:(NSURL *)rowDatabaseURL
                      columnMapURL:(NSURL *)columnMapURL {
	if (self = [super init]) {
		_identifier = [identifier copy];
		_dataTable = dataTable;
		_rowDatabaseURL = [rowDatabaseURL copy];
		_columnMapURL = [columnMapURL copy];
	}
	return self;
}

+ (instancetype)resultWithDataTable:(MADDataTableFast *)dataTable
					   columnMapURL:(NSURL *)columnMapURL {
	if (dataTable == nil) return nil;
	NSURL *rowDatabaseURL = dataTable.rowDatabaseURL;
	NSString *identifier = rowDatabaseURL.lastPathComponent.stringByDeletingPathExtension ?: @"";
	return [[self alloc] initWithIdentifier:identifier
								  dataTable:dataTable
							 rowDatabaseURL:rowDatabaseURL
							   columnMapURL:columnMapURL];
}

- (NSArray<NSString *> *)columnKeys {
	NSMutableArray<NSString *> *keys = [NSMutableArray arrayWithCapacity:self.dataTable.columnKeys.count];
	for (NSString *physicalKey in self.dataTable.columnKeys) {
		MADDataColumn *column = self.dataTable.columns[physicalKey];
		[keys addObject:column.identifier ?: physicalKey];
	}
	return keys;
}

- (NSDictionary<NSString *, MADDataColumn *> *)columns {
	NSMutableDictionary<NSString *, MADDataColumn *> *columns =
		[NSMutableDictionary dictionaryWithCapacity:self.dataTable.columns.count];
	for (MADDataColumn *column in self.dataTable.columns.allValues) {
		NSString *key = column.identifier ?: column.fieldName;
		if (key != nil) columns[key] = column;
	}
	return columns;
}

- (NSUInteger)numberOfRows {
	return self.dataTable.numberOfRows;
}

@end

static void MADApplyDocumentTransport(id<MADDocumentDataProtocol> document,
									  MADDatabaseConnection *connection,
									  int64_t queryIdentifier) {
	if (connection == nil ||
		![document respondsToSelector: @selector(transportConfigurationForQueryIdentifier:)] ||
		![connection conformsToProtocol: @protocol(MADDatabaseTransportConfiguration)]) {
		return;
	}
	NSDictionary<NSString *, id> *configuration =
		[(id<MADDocumentTransportConfiguration>)document transportConfigurationForQueryIdentifier: queryIdentifier];
	if (configuration.count == 0) return;
	id<MADDatabaseTransportConfiguration> transport = (id)connection;
	transport.transportMode = configuration[@"mode"];
	transport.transportServerName = configuration[@"serverName"];
	transport.transportTrustPolicy = configuration[@"trust"];
	transport.transportCAPath = configuration[@"ca"];
	transport.transportCAContentSha256 = configuration[@"caSha256"];
}

/// A report may not silently turn a non-finite source value into NULL or a
/// numeric string.  Scan the staged table before publication; the first such
/// value fails the whole refresh with E_UNREPRESENTABLE.
static BOOL MADRefreshStringIsNonFinite(NSString *value) {
	NSString *trimmed = [value stringByTrimmingCharactersInSet:
		[NSCharacterSet whitespaceAndNewlineCharacterSet]];
	NSString *lower = trimmed.lowercaseString;
	return [lower isEqualToString: @"nan"] || [lower isEqualToString: @"+nan"] ||
		[lower isEqualToString: @"-nan"] || [lower isEqualToString: @"inf"] ||
		[lower isEqualToString: @"+inf"] || [lower isEqualToString: @"-inf"] ||
		[lower isEqualToString: @"infinity"] || [lower isEqualToString: @"+infinity"] ||
		[lower isEqualToString: @"-infinity"];
}

static BOOL MADRefreshErrorIsUnrepresentable(NSError *error, NSString **reasonOut) {
	if (reasonOut != NULL) *reasonOut = nil;
	NSError *current = error;
	for (NSUInteger depth = 0; current != nil && depth < 10; depth++) {
		if ([current.domain isEqualToString: MADDatabaseDataBindingErrorDomain]) {
			NSString *reason = @"unrepresentable_value";
			switch (current.code) {
				case MADDatabaseDataBindingErrorUnrepresentableIntegerValue:
					reason = @"numeric_loss";
					break;
				case MADDatabaseDataBindingErrorUnrepresentableFloatingValue: {
					NSString *detail = current.localizedFailureReason ?: current.localizedDescription ?: @"";
					if ([detail rangeOfString: @"finite" options: NSCaseInsensitiveSearch].location != NSNotFound) {
						reason = @"non_finite";
					} else {
						reason = @"numeric_loss";
					}
					break;
				}
				default:
					break;
			}
			if (reasonOut != NULL) *reasonOut = reason;
			return YES;
		}
		if ([current.domain isEqualToString: MADDatabaseSqlite3ErrorDomain] &&
			current.code == MADDatabaseSqlite3ErrorValueUnrepresentable) {
			if (reasonOut != NULL && *reasonOut == nil) *reasonOut = @"numeric_loss";
		}
		NSString *coded = current.userInfo[@"code"];
		if ([coded isKindOfClass: [NSString class]] && [coded isEqualToString: @"E_UNREPRESENTABLE"]) {
			if (reasonOut != NULL && *reasonOut == nil) {
				NSString *reason = current.userInfo[@"reason"];
				*reasonOut = [reason isKindOfClass: [NSString class]] && reason.length > 0 ? reason : @"non_finite";
			}
			return YES;
		}
		id nested = current.userInfo[NSUnderlyingErrorKey];
		current = [nested isKindOfClass: [NSError class]] ? nested : nil;
	}
	return NO;
}

static NSError *MADRefreshErrorClassifyingUnrepresentable(NSError *error) {
	NSString *reason = nil;
	if (!MADRefreshErrorIsUnrepresentable(error, &reason)) return error;
	NSMutableDictionary *info = [error.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
	info[@"code"] = @"E_UNREPRESENTABLE";
	if (reason.length > 0 && info[@"reason"] == nil) info[@"reason"] = reason;
	return [NSError errorWithDomain: error.domain code: error.code userInfo: info];
}

static BOOL MADRefreshTableHasNonFiniteValue(MADDataTable *table, NSString **detail, BOOL *incomplete) {
	if (incomplete != NULL) *incomplete = NO;
	NSUInteger rows = [table numberOfRows];
	if (rows == 0) return NO;
	if ([table isKindOfClass: [MADDataTableFast class]]) {
		BOOL handled = NO;
		BOOL found = [(MADDataTableFast *)table containsNonFiniteNumericValueWithDetail: detail
																			  incomplete: incomplete
																				 handled: &handled];
		if (handled) return found;
		if (incomplete != NULL) *incomplete = NO;
	}
	NSArray<NSString *> *columnKeys = table.columnKeys;

	// Only numeric/decimal columns can carry NaN or infinity.  Resolve them once
	// and read every row through one sequential cursor: the previous per-cell
	// -objectAtRow:column: issued a fresh SELECT ... OFFSET for every value, which
	// made a 100,000-row refresh quadratic.
	NSMutableArray<NSDictionary *> *checked = [NSMutableArray array];
	for (NSUInteger index = 0; index < columnKeys.count; index++) {
		NSString *physicalKey = columnKeys[index];
		MADDataColumn *column = table.columns[physicalKey];
		if (column == nil) continue;
		switch (column.type) {
			case MADDataTypeFloat:
			case MADDataTypeDouble:
			case MADDataTypeNumber:
			case MADDataTypeDecimal:
				break;
			default:
				continue;
		}
		NSMutableDictionary *entry = [NSMutableDictionary dictionary];
		entry[@"key"] = physicalKey;
		entry[@"column"] = column;
		[checked addObject:entry];
	}
	if (checked.count == 0) return NO;

	NSEnumerator *enumerator = [table respondsToSelector:@selector(objectEnumerator)] ? [table objectEnumerator] : nil;
	if (enumerator != nil) {
		BOOL sequential = YES;
		BOOL foundBad = NO;
		NSUInteger seen = 0;
		NSString *badIdentifier = nil;
		NSString *badCaption = nil;
		NSString *badShown = nil;
		id candidate = nil;
		while (!foundBad && (candidate = [enumerator nextObject]) != nil) {
			@autoreleasepool {
				if (![candidate isKindOfClass:[NSDictionary class]]) {
					sequential = NO;
					break;
				}
				NSDictionary *row = (NSDictionary *)candidate;
				for (NSDictionary *entry in checked) {
					NSString *physicalKey = entry[@"key"];
					MADDataColumn *column = entry[@"column"];
					id value = column.identifier != nil ? row[column.identifier] : nil;
					if (value == nil) value = row[physicalKey];
					if (value == nil) continue;
					BOOL bad = NO;
					NSString *shown = nil;
					if ([value isKindOfClass: [NSNumber class]]) {
						double number = [(NSNumber *)value doubleValue];
						if (!isfinite(number)) { bad = YES; shown = [(NSNumber *)value stringValue]; }
					} else if ([value isKindOfClass: [NSString class]]) {
						bad = MADRefreshStringIsNonFinite((NSString *)value);
						shown = value;
					}
					if (bad) {
						foundBad = YES;
						badIdentifier = [(column.identifier ?: @"numeric") copy];
						badCaption = [(column.caption ?: column.identifier ?: @"") copy];
						badShown = [shown copy];
						break;
					}
				}
				seen++;
			}
		}
		if (sequential) {
			if (foundBad) {
				if (detail != NULL) {
					*detail = [NSString stringWithFormat: @"the %@ column '%@' returned '%@'",
							   badIdentifier ?: @"numeric", badCaption ?: @"", badShown ?: @""];
				}
				return YES;
			}
			if (seen != rows) {
				if (incomplete != NULL) *incomplete = YES;
				return NO;
			}
			return NO;
		}
	}

	// Fallback for a table type with no sequential enumerator.
	for (NSUInteger r = 0; r < rows; r++) {
		for (NSDictionary *entry in checked) {
			NSUInteger index = [columnKeys indexOfObject:entry[@"key"]];
			MADDataColumn *column = entry[@"column"];
			id value = [table objectAtRow: r column: index];
			if (value == nil) {
				if (incomplete != NULL) *incomplete = YES;
				return NO;
			}
			BOOL bad = NO;
			NSString *shown = nil;
			if ([value isKindOfClass: [NSNumber class]]) {
				double number = [(NSNumber *)value doubleValue];
				if (!isfinite(number)) { bad = YES; shown = [(NSNumber *)value stringValue]; }
			} else if ([value isKindOfClass: [NSString class]]) {
				bad = MADRefreshStringIsNonFinite((NSString *)value);
				shown = value;
			}
			if (bad) {
				if (detail != NULL) {
					*detail = [NSString stringWithFormat: @"the %@ column '%@' returned '%@'",
							   column.identifier ?: @"numeric", column.caption ?: column.identifier ?: @"", shown ?: @""];
				}
				return YES;
			}
		}
	}
	return NO;
}

static NSError *MADRemoveStagedLeafFiles(MADDataTableFast *table, NSURL *columnMapURL) {
	if (table == nil) return nil;
	NSUInteger tag = table.tag;
	NSURL *rowURL = table.rowDatabaseURL;
	NSURL *directory = rowURL.URLByDeletingLastPathComponent ?: columnMapURL.URLByDeletingLastPathComponent;
	NSString *identifier = table.cacheFileIdentifier ?: rowURL.lastPathComponent.stringByDeletingPathExtension;
	[table closeConnections];
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSError *removeError = nil;
	NSError *firstFailure = nil;
	if (rowURL != nil && [fileManager fileExistsAtPath: rowURL.path]) {
		if (![fileManager removeItemAtURL: rowURL error: &removeError]) firstFailure = removeError;
	}
	if (columnMapURL != nil && [fileManager fileExistsAtPath: columnMapURL.path]) {
		if (![fileManager removeItemAtURL: columnMapURL error: &removeError] && firstFailure == nil) {
			firstFailure = removeError;
		}
	}
	if (directory != nil) {
		NSURL *tagURL = [directory URLByAppendingPathComponent:
			[[NSString stringWithFormat: @"%lu", (unsigned long)tag] stringByAppendingPathExtension: @"maddb"]];
		if ([fileManager fileExistsAtPath: tagURL.path] &&
			![fileManager removeItemAtURL: tagURL error: &removeError] && firstFailure == nil) {
			firstFailure = removeError;
		}
	}
	if (directory != nil && identifier.length > 0) {
		MADPublicationEndStaging(directory, identifier);
	}
	return firstFailure;
}

@interface MADOperationRefresh ()
@property (nonatomic, weak) id <MADDocumentDataProtocol> document;
@property (nonatomic, strong) MADRefreshCommitGate *commitGate;
@property (nonatomic, strong) NSMutableArray<NSError *> *mutableCleanupErrors;
@property (nonatomic, readwrite, strong, nullable) MADDataResult *stagedResult;
@property (nonatomic, readwrite, strong, nullable) MADRefreshTelemetry *publishedTelemetry;
@property (nonatomic, strong, nullable) MADRefreshTelemetryBuilder *telemetryBuilder;
@property (nonatomic) NSTimeInterval startedUptime;
@property (nonatomic) BOOL stagingDiscarded;
@property (nonatomic) BOOL finishPrepared;
@end

@implementation MADOperationRefresh

+ (BOOL)documentUsesComposedRefresh:(id <MADDocumentDataProtocol>)document {
	return document.activeDocumentModel.rootQuery != nil;
}

- (instancetype)initWithDocument:(id <MADDocumentDataProtocol>)document {
	if (self = [super init]) {
		_document = document;
		_commitGate = [[MADRefreshCommitGate alloc] init];
		_mutableCleanupErrors = [NSMutableArray array];
	}
	return self;
}

- (BOOL)isAsynchronous { return YES; }

- (BOOL)cancelledBeforeCommit {
	return self.commitGate.cancelledBeforeCommit;
}

- (BOOL)lateCancellationIgnored {
	return self.commitGate.lateCancellationIgnored;
}

- (NSArray<NSError *> *)cleanupErrors {
	return [self.mutableCleanupErrors copy];
}

- (void)cancel {
	if (![self.commitGate requestCancel]) {
		os_log_debug(GetMadLog(), "Refresh cancel ignored after publication commitment (%p).", self);
		return;
	}
	[super cancel];
}

- (BOOL)cancellationRequested {
	return [self.commitGate cancellationRequestedForOperation: self];
}

- (nullable MADDataResult *)stagedResultFromDependency {
	for (NSOperation *dependency in self.dependencies) {
		if ([dependency conformsToProtocol: @protocol(MADOperationRefreshInitializeMainDataTableProtocol)] &&
			[dependency respondsToSelector: @selector(stagedResult)]) {
			MADDataResult *result = ((id <MADOperationRefreshInitializeMainDataTableProtocol>)dependency).stagedResult;
			if (result != nil) return result;
		}
	}
	return nil;
}

/// Discards staging this operation owns, at most once, and reports any removal
/// failure without changing the caller's outcome.
- (NSArray<NSError *> *)discardOwnedStaging:(nullable MADDataResult *)staged {
	if (staged == nil || self.stagingDiscarded) return @[];
	self.stagingDiscarded = YES;
	id <MADDocumentDataProtocol> document = self.document;
	if (document == nil) return @[];
	NSError *cleanupError = staged != nil ? [document discardPendingResult: (MADDataResult *)staged] : nil;
	if (cleanupError == nil) return @[];
	[self.mutableCleanupErrors addObject: cleanupError];
	return @[cleanupError];
}

- (NSArray<NSError *> *)recordCleanupErrorsFromArray:(nullable NSArray<NSError *> *)errors {
	if (errors.count == 0) return @[];
	NSMutableArray<NSError *> *recorded = [NSMutableArray array];
	for (NSError *error in errors) {
		if (error == nil) continue;
		[self.mutableCleanupErrors addObject: error];
		[recorded addObject: error];
	}
	return [recorded copy];
}

- (void)completeFinishedWithErrors:(NSArray<NSError *> *)errors {
	if (self.finishPrepared) return;
	self.finishPrepared = YES;
	[self.commitGate close];
	[super finish: errors];
}

- (void)completeWithError:(nullable NSError *)primary cleanupErrors:(nullable NSArray<NSError *> *)cleanup {
	NSMutableArray<NSError *> *errors = [NSMutableArray array];
	if (primary != nil) [errors addObject: (NSError *)primary];
	[errors addObjectsFromArray: cleanup ?: @[]];
	[self completeFinishedWithErrors: errors];
}

- (void)finishCancelledWithCleanup:(nullable NSArray<NSError *> *)cleanup {
	NSMutableArray<NSError *> *errors = [NSMutableArray arrayWithObject: MADOperationRefreshCancelledError()];
	[errors addObjectsFromArray: cleanup ?: @[]];
	[self completeFinishedWithErrors: errors];
}

/// Override point for test-only synchronization before the commitment boundary.
/// A test subclass or swizzle may pause at entry; a cancel requested while it is
/// paused still wins because the boundary below has not been crossed.  Once this
/// method's superclass implementation enters the commit, cancellation is late.
- (BOOL)commitStagedPublicationWithError:(NSError * __autoreleasing *)error {
	if (![self.commitGate enterCommitForOperation: self]) {
		if (error != NULL) *error = MADOperationRefreshCancelledError();
		return NO;
	}
	MADRefreshTelemetry *telemetry = nil;
	if (self.telemetryBuilder != nil) {
		NSTimeInterval elapsed = [NSProcessInfo processInfo].systemUptime - self.startedUptime;
		if (elapsed < 0 || !isfinite(elapsed)) elapsed = 0;
		[self.telemetryBuilder setTotalRefreshSeconds: elapsed];
		telemetry = [self.telemetryBuilder telemetry];
	}
	NSError *publishError = nil;
	id <MADDocumentDataProtocol> document = self.document;
	MADDataResult *staged = self.stagedResult;
	if (staged == nil) {
		if (error != NULL) *error = [NSError errorWithDomain: MADOperationRefreshErrorDomain code: MADOperationRefreshErrorStale userInfo: @{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The refresh result was not staged.", @"No staged result to publish.") }];
		return NO;
	}
	BOOL published = [document publishPendingResult: staged
							  installingNodeResults: nil
								   refreshTelemetry: telemetry
											  error: &publishError];
	if (!published) {
		if (error != NULL) {
			*error = MADOperationRefreshPublicationError(publishError) ?: [NSError errorWithDomain: MADOperationRefreshErrorDomain
														code: MADOperationRefreshErrorCache
													userInfo: @{ NSLocalizedDescriptionKey:
						NSLocalizedString(@"The refresh result could not be published.", @"Refresh publication failure without a detail.") }];
		}
		return NO;
	}
	self.publishedTelemetry = staged.refreshTelemetry ?: telemetry;
	return YES;
}

/// Base -main calls -finish when the operation was cancelled before execution
/// (or when conditions failed); clean up the staging owned by this refresh chain
/// before observers are notified.
- (void)finish:(nullable NSArray<NSError *> *)errors {
	if (self.finishPrepared) {
		[super finish: errors];
		return;
	}
	self.finishPrepared = YES;
	NSMutableArray<NSError *> *all = [NSMutableArray arrayWithArray: errors ?: @[]];
	if (!self.commitGate.commitReached && (self.isCancelled || all.count > 0)) {
		if (!self.stagingDiscarded) {
			MADDataResult *staged = self.stagedResult ?: [self stagedResultFromDependency];
			if (staged != nil) {
				NSArray<NSError *> *cleanup = [self discardOwnedStaging: staged];
				[all addObjectsFromArray: cleanup];
			}
		}
	}
	if (self.isCancelled && !self.commitGate.commitReached &&
		!MADOperationRefreshErrorsContainCancellation(all)) {
		[all addObject: MADOperationRefreshCancelledError()];
	}
	[self.commitGate close];
	[super finish: all];
}

- (void)execute {
	self.startedUptime = [NSProcessInfo processInfo].systemUptime;
	id <MADDocumentDataProtocol> document = self.document;

	if (self.cancellationRequested) {
		MADDataResult *staged = [self stagedResultFromDependency];
		self.stagedResult = staged;
		[self finishCancelledWithCleanup: [self discardOwnedStaging: staged]];
		return;
	}

	if (!document) {
		NSError *docNullError = [[NSError alloc] initWithDomain: MADOperationRefreshErrorDomain
														   code: errNoDocument
													   userInfo: nil];
		[self completeWithError: docNullError cleanupErrors: nil];
		return;
	}

	MADDataResult *staged = [self stagedResultFromDependency];
	self.stagedResult = staged;
	// Never write into the live result: the initializer must have staged one.
	if (staged == nil) {
		NSError *dependencyError = nil;
		for (NSOperation *dependency in self.dependencies) {
			if ([dependency respondsToSelector:@selector(errors)]) {
				NSArray<NSError *> *dependencyErrors = ((MADOperation *)dependency).errors;
				if (dependencyErrors.count > 0) {
					dependencyError = dependencyErrors.firstObject;
					break;
				}
			}
		}
		NSError *error = dependencyError ?: [NSError errorWithDomain: MADOperationRefreshErrorDomain
											code: MADOperationRefreshErrorNoPendingResult
										userInfo: @{
			NSLocalizedDescriptionKey : NSLocalizedString(@"The refresh result was not staged.", @"No staged result to fill."),
			NSLocalizedFailureReasonErrorKey : NSLocalizedString(@"The refresh's initializer did not create a pending result.", @"The refresh's initializer did not create a pending result.")
		}];
		[self completeWithError: error cleanupErrors: nil];
		return;
	}
	if (document.pendingResult != staged) {
		NSError *stale = [NSError errorWithDomain: MADOperationRefreshErrorDomain
											code: MADOperationRefreshErrorStale
										userInfo: @{
			NSLocalizedDescriptionKey : NSLocalizedString(@"A newer refresh superseded this refresh's staged result; it was not published.", @"Stale refresh refused."),
			NSLocalizedFailureReasonErrorKey : NSLocalizedString(@"Another refresh staged a new result before this one could publish.", @"Stale refresh reason."),
		}];
		[self completeWithError: stale cleanupErrors: [self discardOwnedStaging: staged]];
		return;
	}

	MADCredential *credientals = nil;
	if (document.database.delegate == nil) {
		document.database.delegate = (id <MADDatabaseResultsProtocol>)document;
	}

	if ([document.database.databaseConnection requiresCredentials]) {
		for (NSOperation *dependency in self.dependencies) {
			if ([dependency conformsToProtocol:@protocol(MADOperationHoldsCredentialsProtocol)] &&
				((id <MADOperationHoldsCredentialsProtocol>)dependency).gotCredentials) {
				credientals = ((id <MADOperationHoldsCredentialsProtocol>)dependency).credentials;
			}
		}
		if (credientals == nil) {
			NSError *error = [NSError errorWithDomain: MADOperationRefreshErrorDomain
												 code: MADOperationRefreshErrorMissingCredentials
											 userInfo: @{
				NSLocalizedDescriptionKey : NSLocalizedString(@"Credentials required", @"Credentials required"),
				NSLocalizedFailureReasonErrorKey : NSLocalizedString(@"The database requires credentials and none were supplied.", @"The database requires credentials and none were supplied.")
			}];
			[self completeWithError: error cleanupErrors: [self discardOwnedStaging: staged]];
			return;
		}
	}

	if (self.cancellationRequested) {
		[self finishCancelledWithCleanup: [self discardOwnedStaging: staged]];
		return;
	}
	NSError * __autoreleasing eerror = NULL;
	MADDatabaseConnection *connectionSettings = (document.database).databaseConnection;
	id dbconn = [document.database connectWithConnection: connectionSettings
											  credentals: credientals
										 connectionError: &eerror];
	if (eerror != nil) {
		NSError *error = [eerror copy];
		[self completeWithError: error cleanupErrors: [self discardOwnedStaging: staged]];
		return;
	}
	if (self.cancellationRequested) {
		[self finishCancelledWithCleanup: [self discardOwnedStaging: staged]];
		return;
	}

	// The SQL build walks the whole query graph, so it runs on main with the
	// rest of the store reads; only the built string and the field keys cross
	// back to this operation thread.
	__block NSString *queryString = nil;
	__block NSArray *fieldKeys = nil;
	__block NSError *compileError = nil;
	MADOperationRefreshRunOnMain(^{
		RptqStoreContext *private = document.storeContext;
		MADQueryFull *query = document.mainQuery;
		NSError *sqlError = nil;
		queryString = [query copySQLWithManagedObjectContext: private error: &sqlError];
		if (sqlError != nil) {
			os_log_error(OS_LOG_DEFAULT, "Error: %@", sqlError);
		}
		fieldKeys = query.fieldKeys;
		compileError = sqlError;
	});
	[document dataTableSetDataDelegate:document];

	if (self.cancellationRequested) {
		[self finishCancelledWithCleanup: [self discardOwnedStaging: staged]];
		return;
	}
	if (compileError != nil) {
		[self completeWithError: compileError cleanupErrors: [self discardOwnedStaging: staged]];
		return;
	}
	// Stage the rows in the refresh's own table; the current result stays the
	// one consumers read until -publishPendingResult:... succeeds.
	MADDataTableFast *resultTable = staged.dataTable;
	if ([document.database respondsToSelector: @selector(setQueryCancellationCheck:)]) {
		__weak MADOperationRefresh *weakSelf = self;
		[document.database setQueryCancellationCheck: ^BOOL {
			__strong MADOperationRefresh *strongSelf = weakSelf;
			return strongSelf != nil ? [strongSelf cancellationRequested] : YES;
		}];
	}
	NSTimeInterval executeStart = [NSProcessInfo processInfo].systemUptime;
	NSError *executeError = nil;
	BOOL success = [document.database executeSQL: queryString
									   fieldKeys: fieldKeys
									onConnection: dbconn
								 intoResultTable: (MADDataTable *)resultTable
									   withError: &executeError];
	NSTimeInterval executeDuration = [NSProcessInfo processInfo].systemUptime - executeStart;
	if (executeDuration < 0 || !isfinite(executeDuration)) executeDuration = 0;
	if ([document.database respondsToSelector: @selector(setQueryCancellationCheck:)]) {
		[document.database setQueryCancellationCheck: nil];
	}
	if (self.cancellationRequested) {
		[self finishCancelledWithCleanup: [self discardOwnedStaging: staged]];
		return;
	}

	if (executeError != nil) {
		os_log_error(OS_LOG_DEFAULT, "Error: %@", executeError);
	}

	if (!success) {
		NSError *error = MADRefreshErrorClassifyingUnrepresentable(executeError);
		if (error == nil) {
			error = [NSError errorWithDomain: MADOperationRefreshErrorDomain
										code: MADOperationRefreshErrorExecute
									userInfo: @{
				NSLocalizedDescriptionKey : NSLocalizedString(@"The query failed", @"The query failed"),
				NSLocalizedFailureReasonErrorKey : NSLocalizedString(@"The database driver reported no error.", @"The database driver reported no error.")
			}];
		}
		[self completeWithError: error cleanupErrors: [self discardOwnedStaging: staged]];
		return;
	}

	NSString *nonFiniteDetail = nil;
	BOOL validationIncomplete = NO;
	BOOL nonFinite = MADRefreshTableHasNonFiniteValue((MADDataTable *)resultTable, &nonFiniteDetail, &validationIncomplete);
	if (validationIncomplete) {
		NSError *error = [NSError errorWithDomain: MADOperationRefreshErrorDomain
											 code: MADOperationRefreshErrorExecute
										 userInfo: @{
			NSLocalizedDescriptionKey : NSLocalizedString(@"The result rows could not be validated.", @"Refresh validation read failure."),
			NSLocalizedFailureReasonErrorKey : NSLocalizedString(@"The staged result table could not be read completely for non-finite validation.", @"Refresh validation read failure detail.") }];
		[self completeWithError: error cleanupErrors: [self discardOwnedStaging: staged]];
		return;
	}
	if (nonFinite) {
		NSError *error = [NSError errorWithDomain: MADOperationRefreshErrorDomain
											 code: MADOperationRefreshErrorExecute
										 userInfo: @{
			NSLocalizedDescriptionKey : NSLocalizedString(@"The report contains a non-finite number.", @"Non-finite refresh value."),
			NSLocalizedFailureReasonErrorKey : [NSString stringWithFormat:
				NSLocalizedString(@"%@; a report cannot represent NaN or infinity.", @"Non-finite value detail."), nonFiniteDetail ?: @""],
			@"code": @"E_UNREPRESENTABLE" }];
		[self completeWithError: error cleanupErrors: [self discardOwnedStaging: staged]];
		return;
	}
	if (self.cancellationRequested) {
		[self finishCancelledWithCleanup: [self discardOwnedStaging: staged]];
		return;
	}

	MADRefreshTelemetryBuilder *builder =
		[[MADRefreshTelemetryBuilder alloc] initWithGenerationIdentifier: staged.identifier];
	if (document.database.databaseConnection != nil) {
		MADRefreshDatabaseIdentity *identity =
			MADRefreshDatabaseIdentityForConnection(document.database.databaseConnection);
		if (identity != nil) [builder recordDatabaseQueried: identity];
	}
	[builder addSourceRowsReceived: (unsigned long long)resultTable.numberOfRows];
	[builder addSourceExecutionSeconds: executeDuration];
	self.telemetryBuilder = builder;

	NSError *commitError = nil;
	if (![self commitStagedPublicationWithError: &commitError]) {
		NSArray<NSError *> *cleanup = [self discardOwnedStaging: staged];
		if (commitError != nil && MADOperationRefreshIsCancellationError(commitError)) {
			[self finishCancelledWithCleanup: cleanup];
		} else {
			[self completeWithError: commitError cleanupErrors: cleanup];
		}
		return;
	}
	document.refreshed = YES;
	[self completeFinishedWithErrors: @[]];
}

@end

#pragma mark - Composed refresh

// MADocument and MADHeadlessDocument both expose -fileURL; the data protocol does
// not, so the coordinator reaches it through this declaration (the same selector
// MADOperationRefreshInitialize uses to resolve a source's connection).
@interface NSObject (MADComposedRefreshDocumentURL)
- (NSURL *)fileURL;
@end

/// One node in the composition graph, captured as plain data on the store's owning
/// queue so the database I/O that follows runs without touching the store.
@interface MADComposedNodePlan : NSObject
@property (nonatomic) int64_t identifier;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, assign) BOOL composing;                    // YES when it joins children, NO for a leaf
@property (nonatomic, strong) RptqQuery *query;                  // held for a composing compile
@property (nonatomic, strong) MADDatabase *database;             // a leaf's own dialect; a composing node's scratch SQLite
@property (nonatomic, copy) NSArray<RptqQueryField *> *requiredFields; // a leaf's required projection fields
@property (nonatomic, copy) NSString *sql;                       // a leaf's SELECT, compiled on its live session
@property (nonatomic, copy) NSArray<NSString *> *fieldKeys;      // a leaf's projection keys, in order
@property (nonatomic, copy) NSArray<NSNumber *> *childIdentifiers; // a composing node's children, in attach order
@property (nonatomic, strong) MADDataResult *result;             // the published node result, after it runs
@end

@implementation MADComposedNodePlan
@end

@implementation MADOperationRefreshComposed {
	id <MADDocumentDataProtocol> _document;
	NSMutableArray<NSString *> *_executedNodeNames;
	MADRefreshCommitGate *_commitGate;
	NSMutableArray<NSError *> *_mutableCleanupErrors;
	MADRefreshTelemetryBuilder *_telemetryBuilder;
	MADDataResult *_stagedResult;
	NSDictionary<NSNumber *, MADDataResult *> *_stagedNodeResults;
	MADRefreshTelemetry *_publishedTelemetry;
	NSError *_lastNodeError;
	NSError *_lastNodeCleanupError;
	BOOL _lastNodeCancelled;
	NSTimeInterval _startedUptime;
	BOOL _finishPrepared;
	BOOL _stagingDiscarded;
}

- (instancetype)initWithDocument:(id <MADDocumentDataProtocol>)document {
	if (self = [super init]) {
		_document = document;
		_executedNodeNames = [NSMutableArray array];
		_commitGate = [[MADRefreshCommitGate alloc] init];
		_mutableCleanupErrors = [NSMutableArray array];
	}
	return self;
}

- (NSArray<NSString *> *)executedNodeNames {
	return [_executedNodeNames copy];
}

- (BOOL)isAsynchronous { return YES; }

- (BOOL)cancelledBeforeCommit {
	return _commitGate.cancelledBeforeCommit;
}

- (BOOL)lateCancellationIgnored {
	return _commitGate.lateCancellationIgnored;
}

- (NSArray<NSError *> *)cleanupErrors {
	return [_mutableCleanupErrors copy];
}

- (MADRefreshTelemetry *)publishedTelemetry {
	return _publishedTelemetry;
}

- (MADDataResult *)stagedResult {
	return _stagedResult;
}

- (void)cancel {
	if (![_commitGate requestCancel]) {
		os_log_debug(GetMadLog(), "Composed refresh cancel ignored after publication commitment (%p).", self);
		return;
	}
	[super cancel];
}

- (BOOL)cancellationRequested {
	return [_commitGate cancellationRequestedForOperation: self];
}

- (void)recordCleanupError:(nullable NSError *)error into:(NSMutableArray<NSError *> *)errors {
	if (error == nil) return;
	[_mutableCleanupErrors addObject: (NSError *)error];
	[errors addObject: (NSError *)error];
}

- (NSArray<NSError *> *)registerCleanupErrors:(nullable NSArray<NSError *> *)errors {
	if (errors.count == 0) return @[];
	for (NSError *error in errors) {
		if (error != nil) [_mutableCleanupErrors addObject: error];
	}
	return [errors copy];
}

- (void)completeFinishedWithErrors:(NSArray<NSError *> *)errors {
	if (_finishPrepared) return;
	_finishPrepared = YES;
	[_commitGate close];
	[super finish: errors];
}

- (void)completeWithError:(nullable NSError *)primary cleanupErrors:(nullable NSArray<NSError *> *)cleanup {
	NSMutableArray<NSError *> *errors = [NSMutableArray array];
	if (primary != nil) [errors addObject: (NSError *)primary];
	[errors addObjectsFromArray: cleanup ?: @[]];
	[self completeFinishedWithErrors: errors];
}

- (void)finishCancelledWithCleanup:(nullable NSArray<NSError *> *)cleanup {
	NSMutableArray<NSError *> *errors = [NSMutableArray arrayWithObject: MADOperationRefreshCancelledError()];
	[errors addObjectsFromArray: cleanup ?: @[]];
	[self completeFinishedWithErrors: errors];
}

/// Override point for test-only synchronization before the commitment boundary
/// (same contract as MADOperationRefresh's method of this name).
- (BOOL)commitStagedPublicationWithError:(NSError * __autoreleasing *)error {
	if (![_commitGate enterCommitForOperation: self]) {
		if (error != NULL) *error = MADOperationRefreshCancelledError();
		return NO;
	}
	MADRefreshTelemetry *telemetry = nil;
	if (_telemetryBuilder != nil) {
		NSTimeInterval elapsed = [NSProcessInfo processInfo].systemUptime - _startedUptime;
		if (elapsed < 0 || !isfinite(elapsed)) elapsed = 0;
		[_telemetryBuilder setTotalRefreshSeconds: elapsed];
		telemetry = [_telemetryBuilder telemetry];
	}
	NSError *publishError = nil;
	MADDataResult *staged = _stagedResult;
	if (staged == nil) {
		if (error != NULL) *error = [NSError errorWithDomain: MADOperationRefreshErrorDomain code: MADOperationRefreshErrorStale userInfo: @{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The composed result was not staged.", @"No staged composed result to publish.") }];
		return NO;
	}
	BOOL published = [_document publishPendingResult: staged
							  installingNodeResults: _stagedNodeResults
								   refreshTelemetry: telemetry
											  error: &publishError];
	if (!published) {
		if (error != NULL) {
			*error = MADOperationRefreshPublicationError(publishError) ?: [NSError errorWithDomain: MADOperationRefreshErrorDomain
														code: MADOperationRefreshErrorCache
													userInfo: @{ NSLocalizedDescriptionKey:
						NSLocalizedString(@"The composed result could not be published.", @"Composed refresh publication failure without a detail.") }];
		}
		return NO;
	}
	_publishedTelemetry = staged.refreshTelemetry ?: telemetry;
	return YES;
}

- (void)finish:(nullable NSArray<NSError *> *)errors {
	if (_finishPrepared) {
		[super finish: errors];
		return;
	}
	_finishPrepared = YES;
	NSMutableArray<NSError *> *all = [NSMutableArray arrayWithArray: errors ?: @[]];
	if (self.isCancelled && !_commitGate.commitReached &&
		!MADOperationRefreshErrorsContainCancellation(all)) {
		[all addObject: MADOperationRefreshCancelledError()];
	}
	[_commitGate close];
	[super finish: all];
}

- (void)execute {
	_startedUptime = [NSProcessInfo processInfo].systemUptime;
	id <MADDocumentDataProtocol> document = _document;
	if ([self cancellationRequested]) {
		[self finishCancelledWithCleanup: nil];
		return;
	}
	for (NSOperation *dependency in self.dependencies) {
		if ([dependency respondsToSelector:@selector(errors)]) {
			NSArray<NSError *> *dependencyErrors = ((MADOperation *)dependency).errors;
			if (dependencyErrors.count > 0) {
				[self completeWithError:dependencyErrors.firstObject cleanupErrors:nil];
				return;
			}
		}
	}
	if (document == nil) {
		[self completeWithError: [NSError errorWithDomain: MADOperationRefreshErrorDomain
													 code: errNoDocument
												 userInfo: nil] cleanupErrors: nil];
		return;
	}
	_telemetryBuilder = [[MADRefreshTelemetryBuilder alloc] initWithGenerationIdentifier: @""];

	NSURL *documentURL = [document respondsToSelector:@selector(fileURL)] ? [(id)document fileURL] : nil;
	NSURL *cacheDirectory = document.urlDataTableCache.URLByDeletingLastPathComponent;

	// Resolve the graph on the store's owning queue, capturing everything the
	// database I/O below needs as plain data.
	__block NSArray<MADComposedNodePlan *> *orderedPlans = nil;
	__block NSDictionary<NSNumber *, MADComposedNodePlan *> *plansByIdentifier = nil;
	__block NSError *resolveError = nil;
	MADOperationRefreshRunOnMain(^{
		RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
		if (![model validateCompositionGraphWithError: &resolveError]) return;

		// Collect every reachable node by following upstream references.
		NSMutableDictionary<NSNumber *, RptqQuery *> *nodesByIdentifier = [NSMutableDictionary dictionary];
		NSMutableArray<RptqQuery *> *stack = [NSMutableArray arrayWithObject: model.rootQuery];
		while (stack.count > 0) {
			RptqQuery *node = [stack lastObject];
			[stack removeLastObject];
			NSNumber *key = @(node.identifier);
			if (nodesByIdentifier[key] != nil) continue;
			nodesByIdentifier[key] = node;
			for (RptqQueryTable *table in node.hasQueryTables) {
				if (table.upstreamQuery != nil) [stack addObject: table.upstreamQuery];
			}
		}

		NSArray<RptqQuery *> *orderedNodes = [self topologicalOrderOfNodes: nodesByIdentifier error: &resolveError];
		if (orderedNodes == nil) return;

		// The fields each leaf must project: every field a composing parent references
		// through its outputs, links, and predicates.
		NSMutableDictionary<NSNumber *, NSMutableSet<NSNumber *> *> *requiredSchemaIds = [NSMutableDictionary dictionary];
		void (^requireField)(RptqQueryField *) = ^(RptqQueryField *field) {
			if (field == nil) return;
			RptqQuery *upstream = field.inQueryTable.upstreamQuery;
			if (upstream == nil || field.databaseSchemaField == nil) return;
			NSNumber *childKey = @(upstream.identifier);
			NSMutableSet<NSNumber *> *ids = requiredSchemaIds[childKey];
			if (ids == nil) { ids = [NSMutableSet set]; requiredSchemaIds[childKey] = ids; }
			[ids addObject: @(field.databaseSchemaField.identifier)];
		};
		for (RptqQuery *node in orderedNodes) {
			if (node.hasQueryTables.anyObject.upstreamQuery == nil) continue;
			NSArray<RptqQueryField *> *outputs = [node orderedOutputFieldsWithError: NULL];
			for (RptqQueryField *output in outputs) requireField(output);
			for (RptqQueryLinks *link in node.hasQueryLinks) {
				requireField(link.hasLeftField);
				requireField(link.hasRightField);
			}
			for (RptqQueryPredicate *predicate in node.hasQueryPredicate) {
				requireField(predicate.hasLeftField);
				requireField(predicate.hasRightField);
			}
		}

		NSMutableArray<MADComposedNodePlan *> *plans = [NSMutableArray arrayWithCapacity: orderedNodes.count];
		NSMutableDictionary<NSNumber *, MADComposedNodePlan *> *byId = [NSMutableDictionary dictionaryWithCapacity: orderedNodes.count];
		for (RptqQuery *node in orderedNodes) {
			MADComposedNodePlan *plan = [[MADComposedNodePlan alloc] init];
			plan.identifier = node.identifier;
			plan.name = node.name;
			plan.query = node;
			plan.composing = node.hasQueryTables.anyObject.upstreamQuery != nil;

			if (plan.composing) {
				NSMutableArray<NSNumber *> *childIdentifiers = [NSMutableArray array];
				NSMutableSet<NSNumber *> *seen = [NSMutableSet set];
				for (RptqQueryTable *table in node.hasQueryTables) {
					if (table.upstreamQuery == nil) continue;
					NSNumber *childKey = @(table.upstreamQuery.identifier);
					if (![seen containsObject: childKey]) {
						[seen addObject: childKey];
						[childIdentifiers addObject: childKey];
					}
				}
				[childIdentifiers sortUsingComparator: ^NSComparisonResult(NSNumber *a, NSNumber *b) {
					return [a compare: b];
				}];
				plan.childIdentifiers = childIdentifiers;
			} else {
				RptqDatabase *rptqDatabase = node.inDatabase;
				NSObject <MADConnectionsPropertiesProtocol> *user = (NSObject <MADConnectionsPropertiesProtocol> *)rptqDatabase.ownedByUser;
				// A session-only endpoint override replaces the stored connection for
				// this run; it is held by the document, not written into the store.
				MADDatabaseConnection *connection = nil;
				if ([document respondsToSelector: @selector(sessionConnectionForQueryIdentifier:)]) {
					connection = [(id <MADDocumentSessionConnectionConfiguration>)document
								  sessionConnectionForQueryIdentifier: node.identifier];
				}
				if (connection == nil) {
					connection = [MADDatabaseConnection newDatabaseConnection: user documentURL: documentURL];
				}
				MADApplyDocumentTransport(document, connection, node.identifier);
				MADDatabase *database = [MADDatabase newDatabaseWithConnection: connection];
				plan.database = database;

				NSSet<NSNumber *> *ids = requiredSchemaIds[@(node.identifier)];
				NSMutableArray<RptqQueryField *> *requiredFields = [NSMutableArray array];
				for (RptqQueryTable *table in node.hasQueryTables) {
					for (RptqQueryField *field in table.hasQueryFields) {
						if (ids != nil && [ids containsObject: @(field.databaseSchemaField.identifier)]) {
							[requiredFields addObject: field];
						}
					}
				}

				// The SELECT is compiled after this leaf connects, so a driver whose
				// literal escaping depends on the live session escapes for the session
				// that will execute it.  Only the projection requirement is planned here.
				plan.requiredFields = requiredFields.count > 0 ? requiredFields : nil;
			}
			[plans addObject: plan];
			byId[@(node.identifier)] = plan;
		}
		orderedPlans = plans;
		plansByIdentifier = byId;
	});

	if (resolveError != nil) {
		[self completeWithError: resolveError cleanupErrors: nil];
		return;
	}
	if (orderedPlans == nil || orderedPlans.count == 0) {
		[self completeWithError: [NSError errorWithDomain: MADOperationRefreshErrorDomain code: MADOperationRefreshErrorExecute userInfo: @{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The composed document could not be resolved.", @"Composition resolution failure.") }] cleanupErrors: nil];
		return;
	}

	MADCredential *credentials = nil;
	for (NSOperation *dependency in self.dependencies) {
		if ([dependency conformsToProtocol:@protocol(MADOperationHoldsCredentialsProtocol)] &&
			((id <MADOperationHoldsCredentialsProtocol>)dependency).gotCredentials) {
			credentials = ((id <MADOperationHoldsCredentialsProtocol>)dependency).credentials;
		}
	}

	// Run every non-root node once, in order, keeping each result for its parents.
	NSMutableDictionary<NSNumber *, MADDataResult *> *resultsByIdentifier = [NSMutableDictionary dictionary];
	MADComposedNodePlan *rootPlan = orderedPlans.lastObject;
	for (MADComposedNodePlan *plan in orderedPlans) {
		if (plan == rootPlan) continue;
		if ([self cancellationRequested]) {
			NSArray<NSError *> *cleanup = [self registerCleanupErrors: [self discardIntermediateResults: resultsByIdentifier]];
			[self finishCancelledWithCleanup: cleanup];
			return;
		}
		[_executedNodeNames addObject: plan.name ?: NSLocalizedString(@"<unnamed>", @"Unnamed query in a composition error.")];
		MADDataResult *result = nil;
		_lastNodeError = nil;
		_lastNodeCleanupError = nil;
		_lastNodeCancelled = NO;
		if (plan.composing) {
			NSString *identifier = MADRefreshNewGenerationIdentifier(_document);
			NSError *leaseError = nil;
			if (!MADPublicationBeginStaging(cacheDirectory, identifier, &leaseError)) {
				NSArray<NSError *> *cleanup = [self registerCleanupErrors: [self discardIntermediateResults: resultsByIdentifier]];
				[self completeWithError: leaseError ?: [NSError errorWithDomain: MADOperationRefreshErrorDomain code: MADOperationRefreshErrorCache userInfo: @{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The composition staging lease could not be written.", @"Composition staging lease failure.") }]
						   cleanupErrors: cleanup];
				return;
			}
			MADDataTableFast *table = [[MADDataTableFast alloc] initWithId: identifier.hash
																		cacheFileIdentifier: identifier
																			cacheDirectory: cacheDirectory];
			NSURL *columnMap = [cacheDirectory URLByAppendingPathComponent: [identifier stringByAppendingString: @".mdcache"]];
			if (![self refreshComposingNode: plan
					   resultsByIdentifier: resultsByIdentifier
						  plansByIdentifier: plansByIdentifier
								   document: document
								  intoTable: table
							 cacheDirectory: cacheDirectory]) {
				NSError *tableCleanup = MADRemoveStagedLeafFiles(table, columnMap);
				NSMutableArray<NSError *> *cleanup = [NSMutableArray arrayWithArray:
					[self registerCleanupErrors: [self discardIntermediateResults: resultsByIdentifier]]];
				[self recordCleanupError: tableCleanup into: cleanup];
				[self recordCleanupError: _lastNodeCleanupError into: cleanup];
				if (_lastNodeCancelled || [self cancellationRequested]) {
					[self finishCancelledWithCleanup: cleanup];
				} else {
					[self completeWithError: _lastNodeError ?: [NSError errorWithDomain: MADOperationRefreshErrorDomain code: MADOperationRefreshErrorExecute userInfo: @{
						NSLocalizedDescriptionKey: NSLocalizedString(@"The composition join failed.", @"Composition join failure.") }]
							   cleanupErrors: cleanup];
				}
				return;
			}
			NSError *cacheError = nil;
			if (![table cacheWithUrl: columnMap error: &cacheError]) {
				NSError *tableCleanup = MADRemoveStagedLeafFiles(table, columnMap);
				NSMutableArray<NSError *> *cleanup = [NSMutableArray arrayWithArray:
					[self registerCleanupErrors: [self discardIntermediateResults: resultsByIdentifier]]];
				[self recordCleanupError: tableCleanup into: cleanup];
				[self recordCleanupError: _lastNodeCleanupError into: cleanup];
				[self completeWithError: cacheError ?: [NSError errorWithDomain: MADOperationRefreshErrorDomain code: MADOperationRefreshErrorCache userInfo: @{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The composed result could not be cached.", @"Composed cache failure.") }]
						   cleanupErrors: cleanup];
				return;
			}
			NSURL *rowDatabaseURL = table.rowDatabaseURL;
			if (rowDatabaseURL == nil) {
				NSError *tableCleanup = MADRemoveStagedLeafFiles(table, columnMap);
				NSMutableArray<NSError *> *cleanup = [NSMutableArray arrayWithArray:
					[self registerCleanupErrors: [self discardIntermediateResults: resultsByIdentifier]]];
				[self recordCleanupError: tableCleanup into: cleanup];
				[self completeWithError: [NSError errorWithDomain: MADOperationRefreshErrorDomain code: MADOperationRefreshErrorCache userInfo: @{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The composed result could not be cached.", @"Composed cache failure.") }]
						   cleanupErrors: cleanup];
				return;
			}
			result = [[MADDataResult alloc] initWithIdentifier: identifier
													 dataTable: table
												rowDatabaseURL: rowDatabaseURL
												  columnMapURL: columnMap];
		} else {
			result = [self refreshLeafNode: plan credentials: credentials cacheDirectory: cacheDirectory];
			if (result == nil) {
				NSMutableArray<NSError *> *cleanup = [NSMutableArray arrayWithArray:
					[self registerCleanupErrors: [self discardIntermediateResults: resultsByIdentifier]]];
				[self recordCleanupError: _lastNodeCleanupError into: cleanup];
				if (_lastNodeCancelled || [self cancellationRequested]) {
					[self finishCancelledWithCleanup: cleanup];
				} else {
					[self completeWithError: _lastNodeError ?: [NSError errorWithDomain: MADOperationRefreshErrorDomain code: MADOperationRefreshErrorExecute userInfo: @{
						NSLocalizedDescriptionKey: NSLocalizedString(@"A source query failed.", @"Composed source failure without a detail.") }]
							   cleanupErrors: cleanup];
				}
				return;
			}
		}
		plan.result = result;
		resultsByIdentifier[@(plan.identifier)] = result;
	}
	if ([self cancellationRequested]) {
		NSArray<NSError *> *cleanup = [self registerCleanupErrors: [self discardIntermediateResults: resultsByIdentifier]];
		[self finishCancelledWithCleanup: cleanup];
		return;
	}

	// The root stages through the document, composes into it, then publishes.
	[_executedNodeNames addObject: rootPlan.name ?: NSLocalizedString(@"<unnamed>", @"Unnamed query in a composition error.")];
	NSError *beginError = nil;
	MADDataResult *pending = [document beginRefreshResultWithError: &beginError];
	if (pending == nil) {
		NSArray<NSError *> *cleanup = [self registerCleanupErrors: [self discardIntermediateResults: resultsByIdentifier]];
		[self completeWithError: beginError ?: [NSError errorWithDomain: MADOperationRefreshErrorDomain code: MADOperationRefreshErrorNoPendingResult userInfo: @{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The refresh result was not staged.", @"No staged result to fill.") }]
				   cleanupErrors: cleanup];
		return;
	}
	_stagedResult = pending;
	[_telemetryBuilder setGenerationIdentifier: pending.identifier];

	if ([self cancellationRequested]) {
		NSError *pendingCleanup = [document discardPendingResult: pending];
		_stagingDiscarded = YES;
		NSMutableArray<NSError *> *cleanup = [NSMutableArray arrayWithArray:
			[self registerCleanupErrors: [self discardIntermediateResults: resultsByIdentifier]]];
		[self recordCleanupError: pendingCleanup into: cleanup];
		[self finishCancelledWithCleanup: cleanup];
		return;
	}
	_lastNodeError = nil;
	_lastNodeCleanupError = nil;
	_lastNodeCancelled = NO;
	if (![self refreshComposingNode: rootPlan
				resultsByIdentifier: resultsByIdentifier
				   plansByIdentifier: plansByIdentifier
							document: document
						   intoTable: pending.dataTable
					  cacheDirectory: cacheDirectory]) {
		NSError *pendingCleanup = [document discardPendingResult: pending];
		_stagingDiscarded = YES;
		NSMutableArray<NSError *> *cleanup = [NSMutableArray arrayWithArray:
			[self registerCleanupErrors: [self discardIntermediateResults: resultsByIdentifier]]];
		[self recordCleanupError: pendingCleanup into: cleanup];
		[self recordCleanupError: _lastNodeCleanupError into: cleanup];
		if (_lastNodeCancelled || [self cancellationRequested]) {
			[self finishCancelledWithCleanup: cleanup];
		} else {
			[self completeWithError: _lastNodeError ?: [NSError errorWithDomain: MADOperationRefreshErrorDomain code: MADOperationRefreshErrorExecute userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The composition join failed.", @"Composition join failure.") }]
					   cleanupErrors: cleanup];
		}
		return;
	}
	_stagedNodeResults = [resultsByIdentifier copy];

	if ([self cancellationRequested]) {
		NSError *pendingCleanup = [document discardPendingResult: pending];
		_stagingDiscarded = YES;
		NSMutableArray<NSError *> *cleanup = [NSMutableArray arrayWithArray:
			[self registerCleanupErrors: [self discardIntermediateResults: resultsByIdentifier]]];
		[self recordCleanupError: pendingCleanup into: cleanup];
		[self finishCancelledWithCleanup: cleanup];
		return;
	}

	NSError *commitError = nil;
	if (![self commitStagedPublicationWithError: &commitError]) {
		BOOL preserveRollback = [commitError.userInfo[@"MADCLIPublicationRollbackFailed"] boolValue];
		NSError *pendingCleanup = [document discardPendingResult: pending];
		_stagingDiscarded = YES;
		NSMutableArray<NSError *> *cleanup = [NSMutableArray array];
		if (!preserveRollback) {
			[cleanup addObjectsFromArray:
				[self registerCleanupErrors: [self discardIntermediateResults: resultsByIdentifier]]];
		}
		[self recordCleanupError: pendingCleanup into: cleanup];
		if (commitError != nil && MADOperationRefreshIsCancellationError(commitError)) {
			[self finishCancelledWithCleanup: cleanup];
		} else {
			[self completeWithError: commitError ?: [NSError errorWithDomain: MADOperationRefreshErrorDomain code: MADOperationRefreshErrorCache userInfo: nil]
					   cleanupErrors: cleanup];
		}
		return;
	}
	document.refreshed = YES;
	// The node results were installed atomically by the publication commit; they
	// are now the document's retained results and must not be discarded.
	[self completeFinishedWithErrors: @[]];
}

/// Topologically order the reachable nodes with edges child -> parent, so the sort
/// emits every child before its parents and the root last.
- (NSArray<RptqQuery *> *)topologicalOrderOfNodes:(NSDictionary<NSNumber *, RptqQuery *> *)nodes
											error:(NSError * __autoreleasing *)error {
	MTGraph *graph = [[MTGraph alloc] init];
	for (NSNumber *key in [nodes.allKeys sortedArrayUsingSelector: @selector(compare:)]) {
		[graph addVertexWithObject: key];
	}
	for (RptqQuery *node in nodes.allValues) {
		MTVertex *parent = [graph vertexForObject: @(node.identifier)];
		for (RptqQueryTable *table in node.hasQueryTables) {
			if (table.upstreamQuery == nil) continue;
			MTVertex *child = [graph vertexForObject: @(table.upstreamQuery.identifier)];
			[graph addEdgeWithOrigin: child destination: parent object: @(table.identifier) andWeight: @1];
		}
	}

	NSError *sortError = nil;
	NSArray<MTVertex *> *sorted = [graph standardTopologicalSortWithError: &sortError];
	if (sorted == nil) {
		if (error != NULL) {
			*error = sortError ?: [NSError errorWithDomain: MADOperationRefreshErrorDomain code: MADOperationRefreshErrorExecute userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The composition graph could not be ordered.", @"Composition ordering failure.") }];
		}
		return nil;
	}

	NSMutableArray<RptqQuery *> *ordered = [NSMutableArray arrayWithCapacity: sorted.count];
	for (MTVertex *vertex in sorted) {
		RptqQuery *node = nodes[vertex.object];
		if (node != nil) [ordered addObject: node];
	}
	return ordered;
}

- (nullable MADCredential *)credentialForQueryIdentifier:(int64_t)queryIdentifier
										   connectionString:(nullable NSString *)connectionString
										 fallbackCredential:(nullable MADCredential *)fallbackCredential {
	if (queryIdentifier != 0) {
		MADCredential *byQuery = self.credentialsByQueryIdentifier[@(queryIdentifier)];
		if (byQuery != nil) return byQuery;
	}
	if (connectionString.length > 0) {
		MADCredential *byConnection = self.credentialsByConnectionString[connectionString];
		if (byConnection != nil) return byConnection;
	}
	return fallbackCredential;
}

- (nullable MADDataResult *)refreshLeafNode:(MADComposedNodePlan *)plan
								credentials:(MADCredential *)credentials
							 cacheDirectory:(NSURL *)cacheDirectory {
	_lastNodeError = nil;
	_lastNodeCleanupError = nil;
	_lastNodeCancelled = NO;
	if ([self cancellationRequested]) {
		// A cancellation recorded before the leaf starts (for example after a
		// cancelled credential wait) stops before opening any source session.
		_lastNodeCancelled = YES;
		return nil;
	}
	MADDatabase *database = plan.database;
	MADDatabaseConnection *leafConnection = database.databaseConnection;
	NSString *connectionString = leafConnection.connectionString;
	// Each source resolves its own credential first — by query id, so two sources on
	// one connection string can hold different credentials, then by connection string,
	// then the single credential a legacy caller supplied.
	MADCredential *leafCredentials = [self credentialForQueryIdentifier: plan.identifier
													   connectionString: connectionString
													 fallbackCredential: credentials];
	BOOL hasCredentials = (leafCredentials.username.length > 0 || leafCredentials.password.length > 0);
	if ([leafConnection requiresCredentials] && !hasCredentials) {
		NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
		userInfo[NSLocalizedDescriptionKey] = [NSString stringWithFormat:
			NSLocalizedString(@"The source '%@' requires credentials and none were supplied.", @"Missing credentials for a source."), plan.name];
		if (plan.name.length > 0) userInfo[MADOperationRefreshSourceNameKey] = plan.name;
		if (connectionString.length > 0) userInfo[MADOperationRefreshSourceConnectionStringKey] = connectionString;
		userInfo[MADOperationRefreshSourceQueryIdentifierKey] = @(plan.identifier);
		_lastNodeError = [NSError errorWithDomain: MADOperationRefreshErrorDomain
											 code: MADOperationRefreshErrorMissingCredentials
										 userInfo: userInfo];
		return nil;
	}

	NSError *connectError = nil;
	id dbconn = [database connectWithConnection: leafConnection credentals: leafCredentials connectionError: &connectError];
	if (connectError != nil) {
		NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
		NSString *detail = connectError.userInfo[NSLocalizedFailureReasonErrorKey]
			?: connectError.localizedFailureReason ?: connectError.localizedDescription ?: @"unknown error";
		userInfo[NSLocalizedDescriptionKey] = [NSString stringWithFormat:
			NSLocalizedString(@"The source '%1$@' could not connect: %2$@", @"Source connection failure."),
			plan.name, detail];
		if (plan.name.length > 0) userInfo[MADOperationRefreshSourceNameKey] = plan.name;
		if (connectionString.length > 0) userInfo[MADOperationRefreshSourceConnectionStringKey] = connectionString;
		userInfo[MADOperationRefreshSourceQueryIdentifierKey] = @(plan.identifier);
		if (connectError != nil) userInfo[NSUnderlyingErrorKey] = connectError;
		// Keep the driver's policy signal; the CLI classifies on the key before
		// falling back to message text.
		if (connectError.userInfo[MADDatabaseTransportUnsupportedErrorKey] != nil) {
			userInfo[MADDatabaseTransportUnsupportedErrorKey] = connectError.userInfo[MADDatabaseTransportUnsupportedErrorKey];
		}
		if (connectError.userInfo[MADQLReasonErrorKey] != nil) {
			userInfo[MADQLReasonErrorKey] = connectError.userInfo[MADQLReasonErrorKey];
		}
		_lastNodeError = [NSError errorWithDomain: MADOperationRefreshErrorDomain
											 code: MADOperationRefreshErrorExecute
										 userInfo: userInfo];
		return nil;
	}

	if ([self cancellationRequested]) {
		[database closeConnection: dbconn];
		_lastNodeCancelled = YES;
		return nil;
	}

	// Compile the SELECT now that the session is open: MySQL and PostgreSQL
	// escape a literal through the live connection, so a filter value has to be
	// escaped the way the session that executes it reads.  Compiling during the
	// planning pass would use the driver's sessionless fallback for every leaf.
	// The store context is main-queue-owned, so the compile runs on main.
	__block NSString *sql = nil;
	__block NSArray<NSString *> *leafFieldKeys = nil;
	__block NSError *sqlError = nil;
	MADOperationRefreshRunOnMain(^{
		NSError *compileFailure = nil;
		MADQueryFull *compiler = [[MADQueryFull alloc] initWithQuery: plan.query andQueryLimit: NSUIntegerMax];
		compiler.database = database;
		compiler.requiredQueryFields = plan.requiredFields;
		sql = [compiler copySQLWithManagedObjectContext: _document.storeContext error: &compileFailure];
		leafFieldKeys = compiler.fieldKeys;
		sqlError = compileFailure;
	});
	if (sqlError != nil || sql.length == 0) {
		[database closeConnection: dbconn];
		NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
		userInfo[NSLocalizedDescriptionKey] = [NSString stringWithFormat:
			NSLocalizedString(@"The source '%1$@' failed: %2$@", @"Source query failure."),
			plan.name, (sqlError.localizedDescription ?: NSLocalizedString(@"the query could not be compiled", @"Query compilation failure."))];
		if (plan.name.length > 0) userInfo[MADOperationRefreshSourceNameKey] = plan.name;
		if (connectionString.length > 0) userInfo[MADOperationRefreshSourceConnectionStringKey] = connectionString;
		userInfo[MADOperationRefreshSourceQueryIdentifierKey] = @(plan.identifier);
		if (sqlError != nil) userInfo[NSUnderlyingErrorKey] = sqlError;
		_lastNodeError = [NSError errorWithDomain: MADOperationRefreshErrorDomain
											 code: MADOperationRefreshErrorExecute
										 userInfo: userInfo];
		return nil;
	}
	plan.sql = sql;
	plan.fieldKeys = leafFieldKeys;

	NSString *identifier = MADRefreshNewGenerationIdentifier(_document);
	NSError *leaseError = nil;
	if (!MADPublicationBeginStaging(cacheDirectory, identifier, &leaseError)) {
		_lastNodeError = leaseError;
		return nil;
	}
	MADDataTableFast *table = [[MADDataTableFast alloc] initWithId: identifier.hash
																cacheFileIdentifier: identifier
																	cacheDirectory: cacheDirectory];

	if ([database respondsToSelector: @selector(setQueryCancellationCheck:)]) {
		__weak MADOperationRefreshComposed *weakSelf = self;
		[database setQueryCancellationCheck: ^BOOL {
			__strong MADOperationRefreshComposed *strongSelf = weakSelf;
			return strongSelf != nil ? [strongSelf cancellationRequested] : YES;
		}];
	}
	NSTimeInterval executeStart = [NSProcessInfo processInfo].systemUptime;
	NSError *executeError = nil;
	BOOL success = [database executeSQL: plan.sql
							  fieldKeys: plan.fieldKeys
						   onConnection: dbconn
						intoResultTable: (MADDataTable *)table
							  withError: &executeError];
	NSTimeInterval executeDuration = [NSProcessInfo processInfo].systemUptime - executeStart;
	if (executeDuration < 0 || !isfinite(executeDuration)) executeDuration = 0;
	if ([database respondsToSelector: @selector(setQueryCancellationCheck:)]) {
		[database setQueryCancellationCheck: nil];
	}
	// SQL Server's -executeSQL: closes the process it was given (its -runSQL: owns
	// the DBPROCESS); the other drivers leave the connection to the caller.  A
	// second dbclose here frees the TDS process out from under tds_close_socket.
	if (leafConnection.databaseType != MADDatabaseTypeTDS) {
		[database closeConnection: dbconn];
	}
	if ([self cancellationRequested]) {
		_lastNodeCleanupError = MADRemoveStagedLeafFiles(table, nil);
		_lastNodeCancelled = YES;
		return nil;
	}
	if (!success || executeError != nil) {
		_lastNodeCleanupError = MADRemoveStagedLeafFiles(table, nil);
		NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
		userInfo[NSLocalizedDescriptionKey] = [NSString stringWithFormat:
			NSLocalizedString(@"The source '%1$@' failed: %2$@", @"Source query failure."),
			plan.name, (executeError.localizedDescription ?: NSLocalizedString(@"the query reported no error", @"No driver error."))];
		if (plan.name.length > 0) userInfo[MADOperationRefreshSourceNameKey] = plan.name;
		if (connectionString.length > 0) userInfo[MADOperationRefreshSourceConnectionStringKey] = connectionString;
		userInfo[MADOperationRefreshSourceQueryIdentifierKey] = @(plan.identifier);
		NSString *unrepresentableReason = nil;
		if (MADRefreshErrorIsUnrepresentable(executeError, &unrepresentableReason)) {
			userInfo[@"code"] = @"E_UNREPRESENTABLE";
			if (unrepresentableReason.length > 0) userInfo[@"reason"] = unrepresentableReason;
		}
		_lastNodeError = [NSError errorWithDomain: MADOperationRefreshErrorDomain
											 code: MADOperationRefreshErrorExecute
										 userInfo: userInfo];
		return nil;
	}

	NSString *nonFiniteDetail = nil;
	BOOL validationIncomplete = NO;
	BOOL nonFinite = MADRefreshTableHasNonFiniteValue((MADDataTable *)table, &nonFiniteDetail, &validationIncomplete);
	if (validationIncomplete) {
		_lastNodeCleanupError = MADRemoveStagedLeafFiles(table, nil);
		_lastNodeError = [NSError errorWithDomain: MADOperationRefreshErrorDomain
											 code: MADOperationRefreshErrorExecute
										 userInfo: @{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The source rows could not be validated.", @"Composed source validation read failure."),
			NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"The source result table could not be read completely for non-finite validation.", @"Composed source validation read failure detail.") }];
		return nil;
	}
	if (nonFinite) {
		_lastNodeCleanupError = MADRemoveStagedLeafFiles(table, nil);
		_lastNodeError = [NSError errorWithDomain: MADOperationRefreshErrorDomain
											 code: MADOperationRefreshErrorExecute
										 userInfo: @{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The source contains a non-finite number.", @"Non-finite composed source value."),
			NSLocalizedFailureReasonErrorKey: [NSString stringWithFormat:
				NSLocalizedString(@"%@; a report cannot represent NaN or infinity.", @"Non-finite value detail."), nonFiniteDetail ?: @""],
			@"code": @"E_UNREPRESENTABLE" }];
		return nil;
	}
	NSURL *columnMap = [cacheDirectory URLByAppendingPathComponent: [identifier stringByAppendingString: @".mdcache"]];
	NSError *cacheError = nil;
	if (![table cacheWithUrl: columnMap error: &cacheError]) {
		_lastNodeCleanupError = MADRemoveStagedLeafFiles(table, columnMap);
		_lastNodeError = cacheError ?: [NSError errorWithDomain: MADOperationRefreshErrorDomain code: MADOperationRefreshErrorCache userInfo: @{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The source result could not be cached.", @"Composed source cache failure.") }];
		return nil;
	}
	if (_telemetryBuilder != nil) {
		MADRefreshDatabaseIdentity *identity = MADRefreshDatabaseIdentityForConnection(leafConnection);
		if (identity != nil) [_telemetryBuilder recordDatabaseQueried: identity];
		[_telemetryBuilder addSourceRowsReceived: (unsigned long long)table.numberOfRows];
		[_telemetryBuilder addSourceExecutionSeconds: executeDuration];
	}
	NSURL *rowDatabaseURL = table.rowDatabaseURL;
	if (rowDatabaseURL == nil) {
		_lastNodeCleanupError = MADRemoveStagedLeafFiles(table, columnMap);
		_lastNodeError = [NSError errorWithDomain: MADOperationRefreshErrorDomain code: MADOperationRefreshErrorCache userInfo: @{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The source result could not be cached.", @"Composed source cache failure.") }];
		return nil;
	}
	return [[MADDataResult alloc] initWithIdentifier: identifier
										   dataTable: table
									  rowDatabaseURL: rowDatabaseURL
										columnMapURL: columnMap];
}

/// Compile a composing node against a scratch SQLite connection with its children
/// attached read-only, and execute it into `intoTable`.  Returns NO with the owned
/// scratch cleaned up and the reason in `_lastNodeError` / `_lastNodeCancelled`;
/// it never finishes the operation, so the caller can discard every intermediate
/// before observers are notified.
- (BOOL)refreshComposingNode:(MADComposedNodePlan *)plan
		 resultsByIdentifier:(NSDictionary<NSNumber *, MADDataResult *> *)results
			plansByIdentifier:(NSDictionary<NSNumber *, MADComposedNodePlan *> *)plans
					 document:(id <MADDocumentDataProtocol>)document
					intoTable:(MADDataTableFast *)intoTable
			   cacheDirectory:(NSURL *)cacheDirectory {
	_lastNodeError = nil;
	_lastNodeCleanupError = nil;
	_lastNodeCancelled = NO;
	NSMutableArray<MADComposingChild *> *children = [NSMutableArray arrayWithCapacity: plan.childIdentifiers.count];
	for (NSUInteger i = 0; i < plan.childIdentifiers.count; i++) {
		NSNumber *childKey = plan.childIdentifiers[i];
		MADComposedNodePlan *childPlan = plans[childKey];
		MADComposingChild *child = [[MADComposingChild alloc] init];
		child.queryIdentifier = childPlan.identifier;
		child.attachAlias = [NSString stringWithFormat: @"att%lu", (unsigned long)i];
		child.query = childPlan.query;
		child.database = childPlan.database;
		child.result = results[childKey];
		if (childPlan == nil || child.result == nil) {
			_lastNodeError = [NSError errorWithDomain: MADOperationRefreshErrorDomain code: MADOperationRefreshErrorExecute userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"A composed input result is unavailable.", @"Composed child result missing.") }];
			return NO;
		}
		[children addObject: child];
	}
	MADComposingResolver *resolver = [[MADComposingResolver alloc] initWithChildren: children];

	NSString *scratchIdentifier = NSUUID.UUID.UUIDString;
	NSURL *scratchURL = [cacheDirectory URLByAppendingPathComponent: [scratchIdentifier stringByAppendingString: @"-composer.maddb"]];
	NSError *scratchPrivacyError = nil;
	if (![MADPrivateStorage prepareManagedFileAtURL: scratchURL createIfMissing: YES error: &scratchPrivacyError]) {
		_lastNodeError = scratchPrivacyError ?: [NSError errorWithDomain: MADOperationRefreshErrorDomain code: MADOperationRefreshErrorCache userInfo: @{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The composed result could not be cached.", @"Composed cache failure.") }];
		return NO;
	}
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl: scratchURL];
	MADDatabaseSqlite3 *composer = [[MADDatabaseSqlite3 alloc] init];
	composer.databaseConnection = connection;
	[composer openDatabaseWithFlags: SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX | SQLITE_OPEN_URI];

	__block NSString *sql = nil;
	__block NSArray<NSString *> *fieldKeys = nil;
	__block NSDictionary<NSString *, RptqDatabaseSchemaField *> *outputFields = nil;
	__block NSError *compileError = nil;
	MADOperationRefreshRunOnMain(^{
		MADQueryFull *compiler = [[MADQueryFull alloc] initWithQuery: plan.query andQueryLimit: NSUIntegerMax];
		compiler.database = composer;
		compiler.composingResolver = resolver;
		sql = [compiler copySQLWithManagedObjectContext: document.storeContext error: &compileError];
		fieldKeys = compiler.fieldKeys;
		outputFields = [compiler.fields copy];
	});

	NSError *error = compileError;
	if (compileError != nil || sql.length == 0) {
		[composer closeDatabaseConnectionIfOpen];
		if (![[NSFileManager defaultManager] removeItemAtURL: scratchURL error: NULL] &&
			[[NSFileManager defaultManager] fileExistsAtPath: scratchURL.path]) {
			_lastNodeCleanupError = [NSError errorWithDomain: MADOperationRefreshErrorDomain code: MADOperationRefreshErrorCache userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The composition scratch file could not be removed.", @"Composed scratch cleanup failure.") }];
		}
		_lastNodeError = error ?: [NSError errorWithDomain: MADOperationRefreshErrorDomain code: MADOperationRefreshErrorExecute userInfo: @{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The composed query could not be compiled.", @"Composition compilation failure.") }];
		return NO;
	}

	for (MADComposingChild *child in children) {
		if (![composer attachReadOnlyDatabaseAtURL: child.result.rowDatabaseURL asName: child.attachAlias error: &error]) {
			[composer closeDatabaseConnectionIfOpen];
			if (![[NSFileManager defaultManager] removeItemAtURL: scratchURL error: NULL] &&
				[[NSFileManager defaultManager] fileExistsAtPath: scratchURL.path]) {
				_lastNodeCleanupError = [NSError errorWithDomain: MADOperationRefreshErrorDomain code: MADOperationRefreshErrorCache userInfo: @{
					NSLocalizedDescriptionKey: NSLocalizedString(@"The composition scratch file could not be removed.", @"Composed scratch cleanup failure.") }];
			}
			_lastNodeError = error;
			return NO;
		}
	}

	if ([composer respondsToSelector: @selector(setQueryCancellationCheck:)]) {
		__weak MADOperationRefreshComposed *weakSelf = self;
		[composer setQueryCancellationCheck: ^BOOL {
			__strong MADOperationRefreshComposed *strongSelf = weakSelf;
			return strongSelf != nil ? [strongSelf cancellationRequested] : YES;
		}];
	}
	NSTimeInterval executeStart = [NSProcessInfo processInfo].systemUptime;
	NSError *executeError = nil;
	BOOL success = [composer executeSQL: sql
							 fieldKeys: fieldKeys
						  onConnection: nil
					   intoResultTable: (MADDataTable *)intoTable
						transactionSet: NO
						returnsResults: YES
						binaryBindings: nil
							 withError: &executeError];
	NSTimeInterval executeDuration = [NSProcessInfo processInfo].systemUptime - executeStart;
	if (executeDuration < 0 || !isfinite(executeDuration)) executeDuration = 0;
	if ([composer respondsToSelector: @selector(setQueryCancellationCheck:)]) {
		[composer setQueryCancellationCheck: nil];
	}

	[composer closeDatabaseConnectionIfOpen];
	if (![[NSFileManager defaultManager] removeItemAtURL: scratchURL error: NULL] &&
		[[NSFileManager defaultManager] fileExistsAtPath: scratchURL.path]) {
		_lastNodeCleanupError = [NSError errorWithDomain: MADOperationRefreshErrorDomain code: MADOperationRefreshErrorCache userInfo: @{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The composition scratch file could not be removed.", @"Composed scratch cleanup failure.") }];
	}

	if ([self cancellationRequested]) {
		_lastNodeCancelled = YES;
		return NO;
	}
	if (!success) {
		NSError *failureError = executeError ?: [NSError errorWithDomain: MADOperationRefreshErrorDomain code: MADOperationRefreshErrorExecute userInfo: @{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The composition join failed.", @"Composition join failure.") }];
		_lastNodeError = MADRefreshErrorClassifyingUnrepresentable(failureError);
		return NO;
	}
	// SQLite cannot infer DECIMAL from an attached cache column's TEXT affinity.
	// Restore each output column's declared MAD type and scale from the output
	// schema so composed decimal columns stay Decimal for reads, aggregates,
	// ordering and exports.
	for (MADDataColumn *column in intoTable.columns.allValues) {
		NSString *outputKey = column.identifier ?: column.fieldName;
		RptqDatabaseSchemaField *schemaField = outputFields[outputKey];
		if (column == nil || schemaField == nil) continue;
		MADDataType declaredType = (MADDataType)schemaField.dataType;
		if (declaredType != MADDataTypeUnknown && declaredType != MADDataTypeNull) {
			column.type = declaredType;
		}
		if (schemaField.decimals > 0) column.dataPercision = schemaField.decimals;
	}
	NSString *nonFiniteDetail = nil;
	BOOL validationIncomplete = NO;
	BOOL nonFinite = MADRefreshTableHasNonFiniteValue((MADDataTable *)intoTable, &nonFiniteDetail, &validationIncomplete);
	if (validationIncomplete) {
		_lastNodeError = [NSError errorWithDomain: MADOperationRefreshErrorDomain
											 code: MADOperationRefreshErrorExecute
										 userInfo: @{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The composed rows could not be validated.", @"Composed validation read failure."),
			NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"The composed result table could not be read completely for non-finite validation.", @"Composed validation read failure detail.") }];
		return NO;
	}
	if (nonFinite) {
		_lastNodeError = [NSError errorWithDomain: MADOperationRefreshErrorDomain
											 code: MADOperationRefreshErrorExecute
										 userInfo: @{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The composed result contains a non-finite number.", @"Non-finite composed result."),
			NSLocalizedFailureReasonErrorKey: [NSString stringWithFormat:
				NSLocalizedString(@"%@; a report cannot represent NaN or infinity.", @"Non-finite value detail."), nonFiniteDetail ?: @""],
			@"code": @"E_UNREPRESENTABLE" }];
		return NO;
	}
	if (_telemetryBuilder != nil) {
		[_telemetryBuilder addLocalCompositionSeconds: executeDuration];
	}
	return YES;
}

- (NSArray<NSError *> *)discardIntermediateResults:(NSDictionary<NSNumber *, MADDataResult *> *)results {
	NSMutableArray<NSError *> *errors = [NSMutableArray array];
	NSFileManager *fileManager = [NSFileManager defaultManager];
	for (MADDataResult *result in results.allValues) {
		MADDataTableFast *table = result.dataTable;
		NSUInteger tag = table.tag;
		NSURL *rowURL = result.rowDatabaseURL;
		NSURL *columnMapURL = result.columnMapURL;
		[table closeConnections];
		if (rowURL != nil && [fileManager fileExistsAtPath: rowURL.path]) {
			NSError *removeError = nil;
			if (![fileManager removeItemAtURL: rowURL error: &removeError]) [errors addObject: removeError];
		}
		if (columnMapURL != nil && [fileManager fileExistsAtPath: columnMapURL.path]) {
			NSError *removeError = nil;
			if (![fileManager removeItemAtURL: columnMapURL error: &removeError]) [errors addObject: removeError];
		}
		NSURL *tagURL = [[rowURL URLByDeletingLastPathComponent] URLByAppendingPathComponent:
			[[NSString stringWithFormat: @"%lu", (unsigned long)tag] stringByAppendingPathExtension: @"maddb"]];
		if (tagURL != nil && [fileManager fileExistsAtPath: tagURL.path]) {
			NSError *removeError = nil;
			if (![fileManager removeItemAtURL: tagURL error: &removeError]) [errors addObject: removeError];
		}
		NSURL *directory = rowURL.URLByDeletingLastPathComponent ?: columnMapURL.URLByDeletingLastPathComponent;
		NSString *identifier = result.identifier ?: table.cacheFileIdentifier;
		if (directory != nil && identifier.length > 0) {
			MADPublicationEndStaging(directory, identifier);
		}
	}
	return [errors copy];
}

@end
