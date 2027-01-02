//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIServe.m
//  MAD Designer
//
//  `mad serve` -- the long-lived process boundary the Windows shell speaks (the
//  WPF app's engine; docs/developers/build/windows.md §Phase 4).  It reads newline-delimited
//  JSON requests on standard input and writes one newline-delimited JSON response
//  per request on standard output.  Standard output carries only the protocol;
//  every diagnostic already goes to standard error (madlog, MADCLIError), so the
//  two never mix.
//
//  The wire shape reuses the project's existing JSON contract rather than inventing
//  a parallel one.  `export` with `format` "json" returns the exact bytes
//  `mad export --format json` writes (the `mad.report/1` object, MADReportExporterJSON),
//  and `export` with "csv" the exact RFC 4180 bytes -- both through the export seam
//  (MADReportExporting / MADReportExporterRegistry) and MADReportExportSource, which
//  is the one place a document is read as columns and rows.  `describe` returns those
//  same columns plus the stored database schema (the tables/fields `mad schema`
//  prints), and `query`/`refresh`/`write` are the one-shot verbs' own data paths.
//
//  Request:   { "id": <int|string>, "method": "<name>", "params": { ... } }
//  Response:  { "id": <id>, "ok": true,  "result": { ... } }
//  Response:  { "id": <id>, "ok": false, "error": { "code": <int>, "message": "..." } }
//
//  Error `code` is the CLI's exit code (MADCLI.h): 1 usage/protocol, 2 bad document,
//  3 database unreachable, 4 query failed, 5 export failed.  A malformed request,
//  an unknown method, a missing parameter and an unexpected engine exception all
//  answer `ok: false` with a message -- never a traceback -- and the session keeps
//  running.  `shutdown` (or end-of-file on standard input) ends the session and the
//  process exits 0.
//

#import "MADCLI.h"
#import "MADCLIDocument.h"
#import "MADCLIGenerations.h"
#import "MADCLIPublication.h"
#import "MADCLIQueryCommands.h"
#import "MADCLIAuthoringSupport.h"
#import "MADCLIVerifiedDelivery.h"
#import "MADVerifiedRenderingInternal.h"

#import <MAD/MADDatabaseConnection+Constructor.h>
#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADDocumentRenderProtocol.h>
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADDocumentRecoveryStore.h>
#import <MAD/MADQLError.h>
#import <MAD/MADPublication.h>
#import <MAD/MADPublicationReceipt.h>
#import <MAD/MADQLDocumentRefresh.h>
#import <MAD/MADQLDocumentPersistence.h>
#import <MAD/MADQLDocumentAuthoring.h>
#import <MAD/MADQLSource.h>
#import <MAD/MADQLExecutor.h>
#import <MAD/MADOperationRefresh.h>
#import <MAD/MADQueryFull.h>
#import <MAD/MADReportExporting.h>
#import <MAD/MADReportFormatter.h>
#import <MAD/MADRefreshTelemetry.h>
#import <MAD/MADReportExporterRegistry.h>
#import <MAD/MADReportExportSource.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabaseCredentals.h>
#import <MAD/RptqDatabaseSchemaTable.h>
#import <MAD/RptqDatabaseSchemaTable+Extras.h>
#import <MAD/RptqDatabaseSchemaField+Extras.h>
#import <MAD/RptqDocumentSectionRows+Extras.h>
#import <MAD/RptqDatabaseSchemaField.h>
#import <MAD/RptqNumericFormat.h>
#import <MADSqlite3/MADDataTableFast.h>

#import <MADFoundation/MADCredential.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/MADFileSystemPath.h>

#include <errno.h>
#include <math.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#if defined(_WIN32)
#include <process.h>
#define MADCLIServeProcessIdentifier() ((long)_getpid())
#else
#include <unistd.h>
#define MADCLIServeProcessIdentifier() ((long)getpid())
#endif
#import <MADFoundation/MADDataType.h>

#import <MAD/MADDatabase+Constructor.h>
#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseTable.h>
#import <MADAPI/MADDatabaseField.h>
#import <MADAPI/MADConnectionsPropertiesProtocol.h>
#import <MADAPI/MADDatabaseConnectionsPropertiesURLProtocol.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>
#import <MADSqlite3/MADDataTableFast.h>
#import <MADMySQL/MADDatabaseConnectionMySql.h>
#import <MADTdsClient/MADDatabaseConnectionSQLServer.h>
#import <MADPostgres/MADDatabaseConnectionPostgres.h>

#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqDatabase+Extras.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQueryGroup.h>
#import <MAD/RptqQueryTable+Extras.h>
#import <MAD/RptqQueryField+Extras.h>
#import <MAD/RptqQueryLinks+Extras.h>
#import <MAD/RptqQueryPredicate+Extras.h>
#import <MAD/MADQueryLinkType.h>
#import <MAD/MADPredicateOperator.h>
#import <MAD/MADSortOrder.h>
#import <MAD/MADSQLParser.h>
#import <MAD/MADSQLStatementResolver.h>
#import <MAD/MADSQLQueryCompiler.h>

#import <MAD/RptqDocumentSection+Extras.h>
#import <MAD/RptqDocumentSectionRows.h>
#import <MAD/RptqDocumentElement.h>
#import <MAD/RptqDocumentElement+Extras.h>
#import <MAD/RptqDocumentElementLabel.h>
#import <MAD/RptqDocumentElementLabelDataField.h>
#import <MAD/RptqDocumentElementAggregate.h>
#import <MAD/RptqDocumentElementImage.h>
#import <MAD/RptqDocumentElementImage+Extras.h>
#import <MAD/RptqDocumentElementBarcode.h>
#import <MAD/RptqDocumentElementBarcode+Extras.h>
#import <MAD/RptqDocumentElementFormula.h>
#import <MAD/MADAggregateFunctionInputType.h>

#import <MADBarcodes/MADBarcode.h>
#import <MAD/RptqQueryGroup+Extras.h>
#import <MAD/RptqQuery+Extras.h>
#import <MAD/MADocumentSectionType.h>
#import <MAD/MADDocumentObjectType.h>
#import <MAD/MADAggregateFunctionType.h>
#import <MAD/MADAggregateFunctionGroupByType.h>
#import <MAD/MADAlignment.h>
#import <MAD/MTPaper.h>
#import <MAD/RptqRect.h>
#import <MAD/RptqPoint.h>
#import <MAD/RptqSize.h>
#import <MAD/RptqBorder.h>
#import <MAD/RptqDirectionalAsymmetry.h>
#import <MAD/RptqTextStyle.h>
#import <MAD/RptqAlignment.h>

#if defined(_WIN32)
#include <io.h>
#include <fcntl.h>
#include <windows.h>
#endif

static void MADCLIServeCloseResultConnections(MADDataResult *root,
											  NSDictionary<NSNumber *, MADDataResult *> *nodes);

static NSString * const MADCLIServeMethodOpen		= @"open";
static NSString * const MADCLIServeMethodDescribe	= @"describe";
static NSString * const MADCLIServeMethodQuery		= @"query";
static NSString * const MADCLIServeMethodRefresh	= @"refresh";
static NSString * const MADCLIServeMethodExport		= @"export";
static NSString * const MADCLIServeMethodNodeResult	= @"node-result";
static NSString * const MADCLIServeMethodWrite		= @"write";
static NSString * const MADCLIServeMethodShutdown	= @"shutdown";
static NSString * const MADCLIServeMethodClose		= @"close";
static NSString * const MADCLIServeMethodCreate			= @"create";
static NSString * const MADCLIServeMethodTestConnection	= @"test-connection";
static NSString * const MADCLIServeMethodConnection		= @"connection";
static NSString * const MADCLIServeMethodApplyConnection	= @"apply-connection";
static NSString * const MADCLIServeMethodQueryModel	= @"query-model";
static NSString * const MADCLIServeMethodAddTable		= @"add-table";
static NSString * const MADCLIServeMethodRemoveTable	= @"remove-table";
static NSString * const MADCLIServeMethodAddLink		= @"add-link";
static NSString * const MADCLIServeMethodSetLinkType	= @"set-link-type";
static NSString * const MADCLIServeMethodSwapLink		= @"swap-link";
static NSString * const MADCLIServeMethodDeleteLink	= @"delete-link";
static NSString * const MADCLIServeMethodAddPredicate	= @"add-predicate";
static NSString * const MADCLIServeMethodRemovePredicate = @"remove-predicate";
static NSString * const MADCLIServeMethodAddGroup		= @"add-group";
static NSString * const MADCLIServeMethodRemoveGroup	= @"remove-group";
static NSString * const MADCLIServeMethodValidateSQL	= @"validate-sql";
static NSString * const MADCLIServeMethodApplySQL		= @"apply-sql";
static NSString * const MADCLIServeMethodLayoutModel	= @"layout-model";
static NSString * const MADCLIServeMethodAddElement		= @"add-element";
static NSString * const MADCLIServeMethodRemoveElements	= @"remove-elements";
static NSString * const MADCLIServeMethodDuplicateElements = @"duplicate-elements";
static NSString * const MADCLIServeMethodMoveElements	= @"move-elements";
static NSString * const MADCLIServeMethodSetElementGeometry = @"set-element-geometry";
static NSString * const MADCLIServeMethodSetElementContent = @"set-element-content";
static NSString * const MADCLIServeMethodSetElementTypography = @"set-element-typography";
static NSString * const MADCLIServeMethodSetElementBoxModel = @"set-element-box-model";
static NSString * const MADCLIServeMethodSetElementNumericFormat = @"set-element-numeric-format";
static NSString * const MADCLIServeMethodSetSection		= @"set-section";
static NSString * const MADCLIServeMethodSetPaperSize	= @"set-paper-size";
static NSString * const MADCLIServeMethodBarcodeTypes	= @"barcode-types";
static NSString * const MADCLIServeMethodEngineInfo	= @"engine-info";
static NSString * const MADCLIServeMethodDocumentInfo	= @"document-info";
static NSString * const MADCLIServeMethodAddRoot			= @"add-root";
static NSString * const MADCLIServeMethodAddSource		= @"add-source";
static NSString * const MADCLIServeMethodAddUpstream	= @"add-upstream";
static NSString * const MADCLIServeMethodImportChild	= @"import-child";
static NSString * const MADCLIServeMethodConvert		= @"convert";
static NSString * const MADCLIServeMethodSetRootOutputs	= @"set-root-outputs";
static NSString * const MADCLIServeMethodCreateEmpty	= @"create-empty";
static NSString * const MADCLIServeMethodRecoveryList		= @"recovery-list";
static NSString * const MADCLIServeMethodRecoveryCheckpoint	= @"recovery-checkpoint";
static NSString * const MADCLIServeMethodRecoveryDiscard	= @"recovery-discard";
static NSString * const MADCLIServeMethodRecoveryClose		= @"recovery-close";
static NSString * const MADCLIServeMethodRecoveryRecover	= @"recovery-recover";
static NSString * const MADCLIServeMethodRecoveryAdopt		= @"recovery-adopt";

static void MADCLIServeWrite(id requestID, NSDictionary *response);

#pragma mark - Session state

/// Process-session monotonic handle allocator.  Handles are positive 32-bit
/// client-range identifiers that are never reused, so a stale request for a
/// closed handle can never reach a later document and no tombstone list is
/// needed: any valid identifier below the next allocation was issued and is
/// either live or closed.
static int64_t MADCLIServeNextHandle = 1;

static BOOL MADCLIServeHandleAllocatorHasCapacity(void) {
	return MADCLIServeNextHandle <= (int64_t)INT32_MAX;
}

static NSInteger MADCLIServeAllocateHandle(void) {
	NSInteger handle = (NSInteger)MADCLIServeNextHandle;
	MADCLIServeNextHandle += 1;
	return handle;
}

static BOOL MADCLIServeParseHandle(id raw, NSInteger *outHandle) {
	if (![raw isKindOfClass: [NSNumber class]]) return NO;
	NSNumber *number = (NSNumber *)raw;
	if (MADNumberIsBoolean(number)) return NO;
	double value = number.doubleValue;
	if (!isfinite(value) || value != floor(value) || value <= 0.0 || value > (double)INT32_MAX) return NO;
	long long integer = number.longLongValue;
	if ((double)integer != value || integer <= 0 || integer > INT32_MAX) return NO;
	if (outHandle != NULL) *outHandle = (NSInteger)integer;
	return YES;
}

static void MADCLIServeWriteStructuredError(id requestID, NSInteger code, NSString *reason, NSString *message) {
	NSMutableDictionary *errorObject = [NSMutableDictionary dictionary];
	errorObject[@"code"] = @(code);
	if (reason.length > 0) errorObject[@"reason"] = reason;
	errorObject[@"message"] = message ?: @"error";
	NSMutableDictionary *response = [NSMutableDictionary dictionary];
	response[@"id"] = requestID ?: [NSNull null];
	response[@"ok"] = @NO;
	response[@"error"] = errorObject;
	MADCLIServeWrite(requestID, response);
}

static void MADCLIServeWriteHandleExhausted(id requestID) {
	MADCLIServeWriteStructuredError(requestID, MADCLIExitUsage, @"handle_exhausted",
		@"The serve session has no handle identifiers left; restart the engine process.");
}

static void MADCLIServeWriteMissingHandleError(id requestID, NSInteger handle) {
	if (handle < MADCLIServeNextHandle) {
		MADCLIServeWriteStructuredError(requestID, MADCLIExitUsage, @"closed_handle",
			[NSString stringWithFormat: @"handle %ld is closed.", (long)handle]);
	} else {
		MADCLIServeWriteStructuredError(requestID, MADCLIExitUsage, @"unknown_handle",
			[NSString stringWithFormat: @"unknown handle %ld.", (long)handle]);
	}
}

@protocol MADCLIServeWritableDocument <NSObject>
- (BOOL)writeToURL:(NSURL *)url reproducible:(BOOL)reproducible error:(NSError **)error;
@end

/// One opened document, by integer handle.  The document is the same MADCLIDocument
/// the one-shot verbs use (MADHeadlessDocument underneath, off Apple); the source URL
/// is kept so `write` can re-open and copy the file the way `mad write` does.
@class MADCLIServeExportCleanup;

@interface MADCLIServeDocument : NSObject
@property (nonatomic, strong) MADCLIDocument *document;
/// The one in-flight serve export cleanup guard for this document, if any.
/// Weak: the export body's strong local owns the guard, so a normal return
/// releases it and its dealloc runs cleanup; if an exception unwinds through
/// the dispatcher's catch while the guard is still alive, the catch runs it
/// there.  Idempotent -run guarantees the cleanup happens exactly once.
@property (nonatomic, weak, nullable) MADCLIServeExportCleanup *activeExportCleanup;
@property (nonatomic, copy) NSURL *sourceURL;
/// The source archive's digest when this session opened it.  A save compares it
/// to the file on disk and refuses to overwrite a document another process
/// changed in the meantime.
@property (nonatomic, copy, nullable) NSString *sourceDigest;
/// The private cache holding this session's unpublished results.  Created on the
/// first refresh of an unsaved or session-overridden definition and removed when
/// the session ends.
@property (nonatomic, strong, nullable) NSURL *sessionCacheURL;
/// The saved archive's fingerprint when those rows were computed.  A published
/// result is stale when the file on disk no longer has this fingerprint.
@property (nonatomic, copy, nullable) NSString *definitionDigestAtRefresh;
@property (nonatomic) NSUInteger definitionRevisionAtRefresh;
@property (nonatomic) NSUInteger queryRevisionAtRefresh;
@property (nonatomic) BOOL hasDefinitionRevisionAtRefresh;
@property (nonatomic) BOOL sessionResultStale;
/// The preview was computed from a complete execution of the working
/// definition alone: no row cap, endpoint override or transport override.
/// Only such a preview may be promoted after an explicit save.
@property (nonatomic) BOOL sessionResultPromotable;
/// A relative SQLite source resolves against the document's directory, so a
/// Save As to another directory cannot prove the preview's effective endpoint.
@property (nonatomic) BOOL sessionResultUsesRelativeSQLite;
/// An explicit transport policy for this session, when the client supplied one.
/// nil leaves the driver's documented default (prefer) in place.
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> *transportConfiguration;
/// The session-only endpoint override installed at open, when there is one.
/// It follows the session across an explicit Save As.
@property (nonatomic, strong, nullable) MADDatabaseConnection *sessionConnection;
/// The durable recovery session for this handle.  A checkpoint is the working
/// store archived to the recovery directory; it is never the saved document.
@property (nonatomic, strong, nullable) MADRecoverySession *recoverySession;
@property (nonatomic, strong) MADDocumentRecoveryStore *recoveryStore;
@property (nonatomic, copy, nullable) NSString *recoveryError;
/// The session the current working session was recovered from, so a repeated
/// recovery-adopt is idempotent rather than creating a second working session.
@property (nonatomic, copy, nullable) NSString *recoveredFromSessionID;
/// The local revision covered by the last successful checkpoint.  It is
/// process-local on purpose: a recovered context's changeRevision is not
/// comparable with the previous process's counter.
@property (nonatomic) NSUInteger recoveryCheckpointRevision;
/// Result generations this open session still holds in memory, mapped to the
/// durable pin that keeps each until the session drops it or exits.
@property (nonatomic, strong, nullable) NSMutableDictionary<NSString *, MADPublicationPin *> *pinnedGenerations;
/// Every generation token named by the publication receipt (root and nodes).
/// Pinning them under the load lock makes a later node selection safe without
/// another race against prune.
@property (nonatomic, copy, nullable) NSArray<NSString *> *manifestGenerationTokens;
/// The receipt manifest this session selected and pinned.  A later external
/// publication with another parameter binding must not invalidate exports and
/// node reads of the generation this session already reviewed.
@property (nonatomic, copy, nullable) NSDictionary *loadedManifest;
/// Generation tokens this session has actually verified through a receipt and
/// retained-map installation (or a committed publication).  Node-result labels
/// consult this set instead of inferring verification from an identifier match.
@property (nonatomic, strong, nullable) NSMutableSet<NSString *> *verifiedGenerationTokens;
/// Publication times from the manifests that verified each generation token.
@property (nonatomic, strong, nullable) NSMutableDictionary<NSString *, NSString *> *verifiedPublishedAtByGeneration;
/// Parameter values supplied for this session and their canonical normalized
/// form.  Values stay in memory; the receipt records only the keyed identity.
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> *parameterValues;
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> *normalizedParameterValues;
@property (nonatomic, copy, nullable) NSString *parameterDeclarationDigest;
/// The parameter identity and source identity of the session preview eligible
/// for promotion.  Promotion verifies these against the saved definition.
@property (nonatomic, strong, nullable) MADPublicationParameterIdentity *previewParameterIdentity;
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> *previewNormalizedParameterValues;
@property (nonatomic, copy, nullable) NSString *previewSourceIdentity;
@property (nonatomic) BOOL previewParameterOverride;
/// Verified-result delivery provisioned by a trusted engine caller for this
/// document handle (R1.0D3B).  Ordinary public sessions never set either.
@property (nonatomic, strong, nullable) MADVerifiedResultDelivery *verifiedDelivery;
@property (nonatomic, strong, nullable) NSError *verifiedDeliveryError;
@end

@implementation MADCLIServeDocument

- (void)dealloc {
	[_verifiedDelivery closeWithError: NULL];
	_verifiedDelivery = nil;
	for (MADPublicationPin *pin in _pinnedGenerations.allValues) {
		[pin releasePin];
	}
	[_pinnedGenerations removeAllObjects];
}

@end

static void MADCLIServeMarkGenerationVerified(MADCLIServeDocument *entry,
											  NSString *generation,
											  NSDictionary *manifest) {
	if (entry == nil || generation.length == 0) return;
	if (entry.verifiedGenerationTokens == nil) {
		entry.verifiedGenerationTokens = [NSMutableSet set];
	}
	[entry.verifiedGenerationTokens addObject: generation];
	id publishedAt = manifest[@"publishedAt"];
	if ([publishedAt isKindOfClass: [NSString class]] && [(NSString *)publishedAt length] > 0) {
		if (entry.verifiedPublishedAtByGeneration == nil) {
			entry.verifiedPublishedAtByGeneration = [NSMutableDictionary dictionary];
		}
		entry.verifiedPublishedAtByGeneration[generation] = publishedAt;
	}
}

static void MADCLIServeClearVerifiedGenerations(MADCLIServeDocument *entry) {
	if (entry == nil) return;
	[entry.verifiedGenerationTokens removeAllObjects];
	[entry.verifiedPublishedAtByGeneration removeAllObjects];
}

/// Retires a verified delivery after a successful session transition.  An
/// ordinary session (neither delivery nor error set) is untouched; a verified
/// session closes its old handle and keeps an explicit refusal for this handle
/// until a trusted caller supplies a new selection, rather than falling
/// through to ordinary selection with another result.
static void MADCLIServeRetireVerifiedDelivery(MADCLIServeDocument *entry, NSString *message) {
	if (entry == nil) return;
	if (entry.verifiedDelivery == nil && entry.verifiedDeliveryError == nil) return;
	if (entry.verifiedDelivery != nil) {
		[entry.verifiedDelivery closeWithError: NULL];
		entry.verifiedDelivery = nil;
	}
	entry.verifiedDeliveryError = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
		message.length > 0 ? message : @"The verified result is no longer current for this session.",
		@"read", nil, nil);
}

static BOOL MADCLIServeHasEffectiveSourceOverride(MADCLIServeDocument *entry) {
	id <MADDocumentDataProtocol> document = entry.document.document;
	return [document respondsToSelector: @selector(hasSessionConnectionOverrides)] &&
		[(id <MADDocumentSessionConnectionConfiguration>)document hasSessionConnectionOverrides];
}

static BOOL MADCLIServePathIsInsideDirectory(NSString *path, NSString *directory) {
	if (path.length == 0 || directory.length == 0) return NO;
	NSString *standardPath = path.stringByStandardizingPath;
	NSString *standardDirectory = directory.stringByStandardizingPath;
	if ([standardPath isEqualToString: standardDirectory]) return NO;
	NSString *prefix = [standardDirectory hasSuffix: @"/"]
		? standardDirectory : [standardDirectory stringByAppendingString: @"/"];
	return [standardPath hasPrefix: prefix];
}

static BOOL MADCLIServeResultIsSessionOwned(MADCLIServeDocument *entry, MADDataResult *result) {
	if (entry.sessionCacheURL == nil || result == nil) return NO;
	NSString *directory = entry.sessionCacheURL.path;
	return MADCLIServePathIsInsideDirectory(result.columnMapURL.path, directory) ||
		MADCLIServePathIsInsideDirectory(result.rowDatabaseURL.path, directory);
}

/// The verification state for a result that this session actually holds.  A
/// published generation must have been verified through a receipt and retained
/// map by this session; an identifier match alone is never enough.  Session
/// results are recognized by their private cache ownership, and a pre-receipt
/// stable-map result remains legacy.  Any other held result fails closed rather
/// than being reported as a successful usable result.
static NSString * _Nullable MADCLIServeVerificationStructureForResult(MADCLIServeDocument *entry,
																	  id <MADDocumentDataProtocol> document,
																	  MADDataResult *result,
																	  id *publishedAtOut,
																	  NSError **error) {
	if (publishedAtOut != NULL) *publishedAtOut = [NSNull null];
	if (result == nil) {
		return entry.sessionCacheURL != nil ? @"session" : @"none";
	}
	if (MADCLIServeResultIsSessionOwned(entry, result)) {
		return @"session";
	}
	NSString *identifier = result.identifier;
	if (identifier.length > 0 && [entry.verifiedGenerationTokens containsObject: identifier]) {
		NSString *publishedAt = entry.verifiedPublishedAtByGeneration[identifier];
		if (publishedAt.length > 0 && publishedAtOut != NULL) *publishedAtOut = publishedAt;
		return @"verified";
	}
	NSURL *stableMap = [document urlDataTableCache];
	if (entry.loadedManifest == nil && stableMap != nil && result.columnMapURL != nil &&
		[result.columnMapURL.path.stringByStandardizingPath isEqualToString: stableMap.path.stringByStandardizingPath]) {
		return @"legacy";
	}
	if (error != NULL) {
		*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
			@"The requested result is not a verified generation of this document; refresh the report before reading it.",
			@"result", nil, nil);
	}
	return nil;
}

static void MADCLIServeSyncProtectedGenerationsLocked(MADCLIServeDocument *entry, BOOL alreadyLocked) {
	if (entry == nil) return;
	id <MADDocumentDataProtocol> document = entry.document.document;
	NSMutableSet<NSString *> *current = [NSMutableSet set];
	NSString *rootIdentifier = document.currentResult.identifier;
	if (rootIdentifier.length > 0) [current addObject: rootIdentifier];
	for (NSNumber *key in document.nodeResults) {
		NSString *identifier = document.nodeResults[key].identifier;
		if (identifier.length > 0) [current addObject: identifier];
	}
	for (NSString *identifier in entry.manifestGenerationTokens ?: @[]) {
		if (identifier.length > 0) [current addObject: identifier];
	}
	NSMutableDictionary<NSString *, MADPublicationPin *> *pinned = entry.pinnedGenerations;
	if (pinned == nil) {
		pinned = [NSMutableDictionary dictionary];
		entry.pinnedGenerations = pinned;
	}
	NSURL *cacheDirectory = document.urlDataTableCache.URLByDeletingLastPathComponent;
	NSString *directory = cacheDirectory.path;
	for (NSString *identifier in [pinned.allKeys copy]) {
		MADPublicationPin *pin = pinned[identifier];
		BOOL inCurrentDirectory = directory.length > 0 &&
			[pin.cacheDirectoryPath isEqualToString: directory];
		BOOL markerExists = pin.markerPath == nil || MADFileSystemPathExists(pin.markerPath, NULL);
		if ([current containsObject: identifier] && inCurrentDirectory && markerExists) continue;
		// Drop the generation, or move its marker when the session's cache
		// directory changed (preview promotion or Save As rebind) or the
		// marker disappeared; a stale path would not protect the new cache.
		[pin releasePin];
		[pinned removeObjectForKey: identifier];
	}
	if (cacheDirectory == nil || directory.length == 0) return;
	for (NSString *identifier in current) {
		if (pinned[identifier] != nil) continue;
		if (!MADPublicationTokenIsUUID(identifier)) continue;
		MADPublicationPin *pin = [MADPublicationPin pinGeneration: identifier
													 inCacheDirectory: cacheDirectory
														alreadyLocked: alreadyLocked
																error: NULL];
		if (pin != nil) pinned[identifier] = pin;
	}
}

static void MADCLIServeSyncProtectedGenerations(MADCLIServeDocument *entry) {
	if (entry == nil) return;
	NSURL *cacheDirectory = entry.document.document.urlDataTableCache.URLByDeletingLastPathComponent;
	if (cacheDirectory == nil) return;
	MADPublicationWithLock(cacheDirectory, -1, NULL, ^BOOL(NSError **error) {
		MADCLIServeSyncProtectedGenerationsLocked(entry, YES);
		return YES;
	});
}

static id _Nullable MADCLIServeParameterInput(NSDictionary *params, BOOL *present, NSError **error);
static BOOL MADCLIServeResolveParameterValues(MADCLIServeDocument *entry,
											  NSDictionary *requestParams,
											  BOOL useStored,
											  NSDictionary<NSString *, id> * _Nullable * _Nullable rawOut,
											  NSDictionary<NSString *, id> * _Nullable * _Nullable normalizedOut,
											  NSArray<MADQLParameterDeclaration *> * _Nullable * _Nullable declarationsOut,
											  NSError **error);
static void MADCLIServeAdoptParameterValues(MADCLIServeDocument *entry,
											NSDictionary<NSString *, id> *raw,
											NSDictionary<NSString *, id> *normalized,
											NSArray<MADQLParameterDeclaration *> *declarations);

static void MADCLIServeBeginRecovery(MADCLIServeDocument *entry) {
	if (entry.recoveryStore == nil) entry.recoveryStore = [MADDocumentRecoveryStore defaultStore];
	NSError *error = nil;
	NSString *name = entry.sourceURL.lastPathComponent.stringByDeletingPathExtension ?: @"Untitled";
	entry.recoverySession = [entry.recoveryStore beginSessionForDocumentURL: entry.sourceURL
																	 name: name
															   baseDigest: entry.sourceDigest
																	error: &error];
	entry.recoveryError = error.localizedDescription;
	entry.recoveryCheckpointRevision = entry.document.document.storeContext.changeRevision;
	entry.recoveredFromSessionID = nil;
}

static void MADCLIServeRestartRecovery(MADCLIServeDocument *entry) {
	if (entry.recoverySession != nil && entry.recoveryStore != nil) {
		[entry.recoveryStore discardSession: entry.recoverySession error: NULL];
	}
	entry.recoverySession = nil;
	entry.recoveryError = nil;
	entry.recoveredFromSessionID = nil;
	entry.recoveryCheckpointRevision = 0;
}

static NSDictionary *MADCLIServeRecoveryInfo(MADCLIServeDocument *entry) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[@"session"] = entry.recoverySession.sessionID ?: [NSNull null];
	info[@"revision"] = @(entry.recoverySession.revision);
	info[@"sequence"] = @(entry.recoverySession.sequence);
	info[@"checkpoint"] = entry.recoverySession.checkpointURL.path ?: [NSNull null];
	info[@"bytes"] = @(entry.recoverySession.byteCount);
	if (entry.recoveredFromSessionID.length > 0) info[@"recoveredFrom"] = entry.recoveredFromSessionID;
	if (entry.recoveryError.length > 0) info[@"error"] = entry.recoveryError;
	return info;
}

#pragma mark - Line and JSON plumbing

/// Reads one line from standard input, without the trailing newline.  Tolerates CRLF
/// (a bare CR is dropped).  Returns a malloc'd buffer, or NULL at end-of-file.
static char *MADCLIServeReadLine(void) {
	size_t capacity = 256;
	size_t length = 0;
	char *buffer = (char *)malloc(capacity);
	if (buffer == NULL) return NULL;
	int c;
	while ((c = fgetc(stdin)) != EOF) {
		if (c == '\n') break;
		if (c == '\r') continue;
		if (length + 1 >= capacity) {
			capacity *= 2;
			char *grown = (char *)realloc(buffer, capacity);
			if (grown == NULL) { free(buffer); return NULL; }
			buffer = grown;
		}
		buffer[length++] = (char)c;
	}
	if (c == EOF && length == 0) { free(buffer); return NULL; }
	buffer[length] = '\0';
	return buffer;
}

/// Serialize an object to compact JSON (no embedded newlines, so one response is one
/// line).  Falls back to a hand-written error when serialization itself fails.
static NSData *MADCLIServeJSONData(id object) {
	NSError *error = nil;
	NSData *data = [NSJSONSerialization dataWithJSONObject: object options: 0 error: &error];
	if (data != nil) return data;
	return [@"{\"ok\":false,\"error\":{\"code\":1,\"message\":\"could not encode the response\"}}"
			dataUsingEncoding: NSUTF8StringEncoding];
}

static void MADCLIServeRunActiveExportCleanup(void);
#if defined(MAD_TEST_HOOKS)
/// Test-only response-boundary observation for MADCLIServeExport cleanup
/// ordering; implemented after MADCLIServeExportCleanup so it can report the
/// active guard and its still-owned resources immediately before emission.
static void MADCLIServeTestObserveResponse(NSDictionary *response);
#endif

static void MADCLIServeWrite(id requestID, NSDictionary *response) {
	// Release every export-owned resource before the first response (success or
	// error) can be observed.  MADCLIServeExport also runs this guard explicitly
	// before a successful reply; the guard is idempotent, so this is a no-op
	// there and covers ordinary error returns, while the strong-local release and
	// dispatcher exception catch remain exactly-once bounds for every other exit.
	MADCLIServeRunActiveExportCleanup();
#if defined(MAD_TEST_HOOKS)
	MADCLIServeTestObserveResponse(response);
#endif
	NSData *data = MADCLIServeJSONData(response);
	fwrite(data.bytes, 1, data.length, stdout);
	fwrite("\n", 1, 1, stdout);
	fflush(stdout);
}

static void MADCLIServeWriteResult(id requestID, NSDictionary *result) {
	NSMutableDictionary *response = [NSMutableDictionary dictionary];
	response[@"id"] = requestID ?: [NSNull null];
	response[@"ok"] = @YES;
	response[@"result"] = result ?: @{};
	MADCLIServeWrite(requestID, response);
}

static void MADCLIServeWriteError(id requestID, NSInteger code, NSString *message) {
	NSMutableDictionary *response = [NSMutableDictionary dictionary];
	response[@"id"] = requestID ?: [NSNull null];
	response[@"ok"] = @NO;
	response[@"error"] = @{ @"code": @(code), @"message": message ?: @"error" };
	MADCLIServeWrite(requestID, response);
}

#pragma mark - Small helpers

/// The stored driver identifier ("Sqlite 3", "MySQL", "TDS"), the same first-schema
/// read MADReportExportSource.driverNameForDocument: performs.
static NSString *MADCLIServeDriverName(id <MADDocumentDataProtocol> document) {
	for (RptqDatabase *schema in document.activeDocumentModel.hasDatabaseSchemas) {
		if (schema.databaseDriverType.length > 0) {
			return schema.databaseDriverType;
		}
	}
	return @"";
}

/// The stored data type as a stable token ("String", "Integer"), never the localized
/// +dataTypeDisplay: (MADReportExportSource makes the same choice).
static NSString *MADCLIServeTypeName(MADDataType type) {
	NSString *name = NSStringFromMADDataType(type);
	static NSString * const prefix = @"MADDataType";
	if ([name hasPrefix: prefix]) {
		return [name substringFromIndex: prefix.length];
	}
	return name;
}

/// A parameter that must be a string; nil (with a filled error) when it is not.
static NSString *MADCLIServeStringParam(NSDictionary *params, NSString *key, NSError **error) {
	id value = params[key];
	if ([value isKindOfClass: [NSString class]]) return value;
	if (error) {
		*error = [NSError errorWithDomain: @"MADCLI"
									 code: MADCLIExitUsage
								 userInfo: @{ NSLocalizedDescriptionKey: [NSString stringWithFormat: @"%@ must be a string.", key] }];
	}
	return nil;
}

static NSError *MADCLIServeUsageError(NSString *message) {
	return [NSError errorWithDomain: @"MADCLI"
							   code: MADCLIExitUsage
						   userInfo: @{ NSLocalizedDescriptionKey: message }];
}

/// Parse "user:password" into a MADCredential, the same split the refresh verb makes.
static MADCredential *MADCLIServeCredential(NSString *credentials, NSError **error) {
	if (credentials.length == 0) return nil;
	NSRange colon = [credentials rangeOfString: @":"];
	if (colon.location == NSNotFound) {
		if (error) *error = MADCLIServeUsageError(@"credentials wants user:password.");
		return nil;
	}
	return [[MADCredential alloc]
			initWithUsername: [credentials substringToIndex: colon.location]
			andPassword: [credentials substringFromIndex: colon.location + 1]];
}

/// Parses `sourceCredentials`, an object keyed by a query id (as a decimal string)
/// whose value is that source's `user:password`.  It is the per-source form of
/// `refresh`; the single `credentials` member stays the fallback.  Answers nil with
/// no error when the member is absent, and nil with a usage error when it is malformed.
static NSDictionary<NSNumber *, MADCredential *> *MADCLIServeSourceCredentials(NSDictionary *params, NSError **error) {
	id raw = params[@"sourceCredentials"];
	if (raw == nil) return nil;
	if (![raw isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADCLIServeUsageError(@"sourceCredentials must be an object keyed by query id.");
		return nil;
	}
	NSMutableDictionary<NSNumber *, MADCredential *> *credentials = [NSMutableDictionary dictionary];
	for (id key in (NSDictionary *)raw) {
		if (![key isKindOfClass: [NSString class]] || [(NSString *)key longLongValue] <= 0) {
			if (error) *error = MADCLIServeUsageError(@"sourceCredentials keys must be decimal query ids.");
			return nil;
		}
		id value = ((NSDictionary *)raw)[key];
		if (![value isKindOfClass: [NSString class]]) {
			if (error) *error = MADCLIServeUsageError(@"sourceCredentials values must be user:password strings.");
			return nil;
		}
		MADCredential *credential = MADCLIServeCredential(value, error);
		if (credential == nil) return nil;
		credentials[@([(NSString *)key longLongValue])] = credential;
	}
	return credentials;
}

/// Maps the connection window's wire driver token to a MADDatabaseType.  "sqlserver"
/// is the wire name for the TDS driver (Microsoft SQL Server).
static MADDatabaseType MADCLIServeDatabaseTypeForToken(NSString *token) {
	if ([token isEqualToString: @"sqlite3"]) return MADDatabaseTypeSqlite3;
	if ([token isEqualToString: @"mysql"]) return MADDatabaseTypeMySQL;
	if ([token isEqualToString: @"sqlserver"]) return MADDatabaseTypeTDS;
	if ([token isEqualToString: @"postgres"]) return MADDatabaseTypePostgres;
	return MADDatabaseTypeNotSet;
}

static NSString *MADCLIServeTokenForDatabaseType(MADDatabaseType type) {
	switch (type) {
		case MADDatabaseTypeSqlite3: return @"sqlite3";
		case MADDatabaseTypeMySQL: return @"mysql";
		case MADDatabaseTypeTDS: return @"sqlserver";
		case MADDatabaseTypePostgres: return @"postgres";
		default: return @"";
	}
}

/// A trimmed, non-empty string parameter, or nil when absent/empty.
static NSString *MADCLIServeOptionalString(NSDictionary *params, NSString *key) {
	id value = params[key];
	if (![value isKindOfClass: [NSString class]]) return nil;
	NSString *string = [value stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceAndNewlineCharacterSet]];
	return string.length > 0 ? string : nil;
}

/// Builds a MADDatabaseConnection from the connection window's params, mirroring
/// MADMacConnectionWindowController -buildConnectionWithCredentials:error:.  Answers
/// nil and fills `error` (code 1) on invalid settings, and hands the parsed
/// `user:password` credential back through `outCredentials`.
static MADDatabaseConnection *MADCLIServeBuildConnection(NSDictionary *params, MADCredential **outCredentials, NSError **error) {
	NSString *driverToken = MADCLIServeOptionalString(params, @"driver");
	MADDatabaseType type = MADCLIServeDatabaseTypeForToken(driverToken);
	if (type == MADDatabaseTypeNotSet) {
		if (error) *error = MADCLIServeUsageError([NSString stringWithFormat: @"unknown driver '%@'.", driverToken ?: @""]);
		return nil;
	}

	if (type == MADDatabaseTypeSqlite3) {
		NSString *file = MADCLIServeOptionalString(params, @"file");
		if (file.length == 0) {
			if (error) *error = MADCLIServeUsageError(@"Please choose an existing SQLite database file.");
			return nil;
		}
		if (outCredentials) *outCredentials = nil;
		// The connect step (not this builder) reports a missing or 0-byte file as
		// a database-unreachable error, the way MADDatabaseSqlite3 does natively.
		return [[MADDatabaseConnectionSqlite3 alloc] initWithUrl: [NSURL fileURLWithPath: file isDirectory: NO]];
	}

	NSString *host = MADCLIServeOptionalString(params, @"host");
	NSString *database = MADCLIServeOptionalString(params, @"database");
	if (host.length == 0 || database.length == 0) {
		if (error) *error = MADCLIServeUsageError(@"Host and Database Name are required.");
		return nil;
	}

	MADCredential *credentials = nil;
	NSString *credentialsParam = MADCLIServeOptionalString(params, @"credentials");
	if (credentialsParam.length > 0) {
		credentials = MADCLIServeCredential(credentialsParam, error);
		if (credentials == nil) return nil;
	}
	if (outCredentials) *outCredentials = credentials;

	NSInteger port = [params[@"port"] isKindOfClass: [NSNumber class]] ? [params[@"port"] integerValue] : 0;

	switch (type) {
		case MADDatabaseTypeMySQL:
			return [[MADDatabaseConnectionMySql alloc] initWithHost: host database: database andPort: (port > 0 ? port : 3306)];
		case MADDatabaseTypeTDS: {
			NSString *server = MADCLIServeOptionalString(params, @"server");
			if (server.length == 0) server = host;
			return [[MADDatabaseConnectionSQLServer alloc] initWithHost: host server: server database: database andPort: (port > 0 ? port : 1433)];
		}
		case MADDatabaseTypePostgres:
			return [[MADDatabaseConnectionPostgres alloc] initWithHost: host database: database andPort: (port > 0 ? port : 5432)];
		default:
			return nil;
	}
}

#pragma mark - Method handlers

/// The column list for a document, in the exact shape the JSON export writes
/// (`mad.report/1`'s `columns`): key, name, table and type.  A document whose query
/// produces no SQL yields an empty list rather than an error -- it still has a stored
/// schema to describe.
static NSArray <NSDictionary *> *MADCLIServeColumnsForSource(MADReportExportSource *source) {
	NSMutableArray <NSDictionary *> *columns = [NSMutableArray array];
	for (NSString *key in source.columnKeys) {
		NSMutableDictionary *column = [NSMutableDictionary dictionary];
		column[@"key"] = key;
		column[@"name"] = [source columnName: key] ?: key;
		column[@"table"] = [source columnTable: key] ?: [NSNull null];
		column[@"type"] = [source columnType: key] ?: [NSNull null];
		[columns addObject: column];
	}
	return columns;
}

static NSArray <NSDictionary *> *MADCLIServeColumns(id <MADDocumentDataProtocol> document) {
	NSError *error = nil;
	MADReportExportSource *source = [MADReportExportSource sourceWithDocument: document error: &error];
	return source != nil ? MADCLIServeColumnsForSource(source) : @[];
}

/// A query's output columns, from its own fields rather than a materialized result:
/// a composing node's ordered outputs (by outputKey), a leaf's per-table fields.
/// This is what `describe` with a `query` returns, so it works before any refresh.
static NSArray <NSDictionary *> *MADCLIServeColumnsForQuery(RptqQuery *query) {
	NSMutableArray <NSDictionary *> *columns = [NSMutableArray array];
	if ([query isComposing]) {
		for (RptqQueryField *field in [query orderedOutputFieldsWithError:NULL] ?: @[]) {
			NSString *key = field.outputKey ?: (field.databaseSchemaField.name ?: @"");
			NSString *table = field.inQueryTable.upstreamQuery.name ?: @"";
			[columns addObject: @{
				@"key": key,
				@"name": field.databaseSchemaField.name ?: @"",
				@"table": table.length > 0 ? table : [NSNull null],
				@"type": MADCLIServeTypeName(field.databaseSchemaField.dataType),
			}];
		}
	} else {
		for (RptqQueryTable *table in [query.hasQueryTables allObjects]) {
			NSString *alias = table.alias.length > 0 ? table.alias : (table.databaseSchemaTable.name ?: @"");
			for (RptqQueryField *field in table.hasQueryFields) {
				NSString *name = field.databaseSchemaField.name ?: @"";
				NSString *key = alias.length > 0 ? [NSString stringWithFormat:@"%@.%@", alias, name] : name;
				[columns addObject: @{
					@"key": key,
					@"name": name,
					@"table": alias.length > 0 ? alias : [NSNull null],
					@"type": MADCLIServeTypeName(field.databaseSchemaField.dataType),
				}];
			}
		}
	}
	return columns;
}

/// One database's schema, the same tables/fields `mad schema` prints, as JSON.
static NSArray <NSDictionary *> *MADCLIServeTablesForDatabase(RptqDatabase *schema) {
	NSSortDescriptor *byName = [NSSortDescriptor sortDescriptorWithKey: @"name" ascending: YES];
	NSMutableArray <NSDictionary *> *tables = [NSMutableArray array];
	NSArray <RptqDatabaseSchemaTable *> *sorted =
		[[schema.hasTables allObjects] sortedArrayUsingDescriptors: @[byName]];
	for (RptqDatabaseSchemaTable *table in sorted) {
		NSMutableArray <NSDictionary *> *fields = [NSMutableArray array];
		for (RptqDatabaseSchemaField *field in table.hasFields) {
			[fields addObject: @{
				@"name": field.name ?: @"",
				@"type": MADCLIServeTypeName(field.dataType),
				@"primaryKey": @(field.primaryKey),
			}];
		}
		[tables addObject: @{ @"name": table.name ?: @"", @"fields": fields }];
	}
	return tables;
}

/// The stored database schema, the same tables/fields `mad schema` prints, as JSON.
static NSArray <NSDictionary *> *MADCLIServeTables(id <MADDocumentDataProtocol> document) {
	RptqDocument *model = document.activeDocumentModel;
	NSMutableArray <NSDictionary *> *tables = [NSMutableArray array];
	for (RptqDatabase *schema in model.hasDatabaseSchemas) {
		[tables addObjectsFromArray: MADCLIServeTablesForDatabase(schema)];
	}
	return tables;
}

/// A leaf query's own database schema (its `inDatabase` only -- not a sibling's).
static NSArray <NSDictionary *> *MADCLIServeTablesForQuery(RptqQuery *query) {
	RptqDatabase *database = query.inDatabase;
	return database != nil ? MADCLIServeTablesForDatabase(database) : @[];
}

/// Reads an explicit transport policy from a request.  Answers nil when the
/// request names none; the driver's documented default then applies.
static NSDictionary<NSString *, id> *MADCLIServeTransportFromParams(NSDictionary *params, NSError **error) {
	NSString *mode = [params[@"transport"] isKindOfClass: [NSString class]]
		? [params[@"transport"] lowercaseString] : nil;
	NSString *serverName = [params[@"serverName"] isKindOfClass: [NSString class]]
		? params[@"serverName"] : nil;
	NSString *trust = [params[@"trust"] isKindOfClass: [NSString class]]
		? [params[@"trust"] lowercaseString] : nil;
	NSString *caPath = [params[@"ca"] isKindOfClass: [NSString class]] ? params[@"ca"] : nil;
	if (mode.length == 0 && serverName.length == 0 && trust.length == 0 && caPath.length == 0) {
		return nil;
	}
	NSSet *modes = [NSSet setWithArray: @[ @"verify-full", @"verify-ca", @"require",
										   @"prefer", @"allow", @"disable", @"plaintext" ]];
	if (mode.length == 0) mode = @"verify-full";
	if (![modes containsObject: mode]) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_USAGE",
										   @"transport accepts verify-full, verify-ca, require, prefer, allow, disable or plaintext.",
										   @"bind", nil, nil);
		return nil;
	}
	if (trust.length > 0 && ![trust isEqualToString: @"system"]) {
		if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
										   @"This build enforces only the 'system' trust policy.",
										   @"bind", nil, nil);
		return nil;
	}
	NSMutableDictionary *configuration = [NSMutableDictionary dictionary];
	configuration[@"mode"] = mode;
	if (serverName.length > 0) configuration[@"serverName"] = serverName;
	if (caPath.length > 0) {
		NSString *resolved = MADCLIResolveArgumentPath(caPath);
		if (!MADFileSystemPathExists(resolved, NULL)) {
			if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_USAGE",
											   @"ca needs the path to an existing certificate file.",
											   @"bind", nil, nil);
			return nil;
		}
		configuration[@"ca"] = resolved;
		configuration[@"caSha256"] = MADCLIFileSHA256([NSURL fileURLWithPath: resolved]);
	}
	configuration[@"trust"] = @"system";
	return configuration;
}

static NSInteger MADCLIServeTransportRank(NSString *mode) {
	NSString *value = mode.lowercaseString;
	if ([value isEqualToString: @"verify-full"]) return 5;
	if ([value isEqualToString: @"verify-ca"]) return 4;
	if ([value isEqualToString: @"require"]) return 3;
	if ([value isEqualToString: @"prefer"]) return 2;
	if ([value isEqualToString: @"allow"]) return 1;
	if ([value isEqualToString: @"disable"] || [value isEqualToString: @"plaintext"]) return 0;
	return -1;
}

/// A refresh request may strengthen the session's trusted transport policy but
/// may not weaken it or substitute different trust material.  The session
/// policy is the one the client accepted after verifying the endpoint; a later
/// request is untrusted input relative to it.
static BOOL MADCLIServeTransportRequestMeetsTrustedPolicy(NSDictionary<NSString *, id> *request,
														  NSDictionary<NSString *, id> *trusted,
														  NSError **error) {
	NSString *trustedMode = [trusted[@"mode"] isKindOfClass: [NSString class]] ? trusted[@"mode"] : @"verify-full";
	NSString *requestMode = [request[@"mode"] isKindOfClass: [NSString class]] ? request[@"mode"] : @"verify-full";
	if (MADCLIServeTransportRank(requestMode) < MADCLIServeTransportRank(trustedMode)) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_DENIED",
			@"The refresh transport is weaker than the session's trusted transport policy.",
			@"bind", nil, nil);
		return NO;
	}
	NSString *trustedName = [trusted[@"serverName"] isKindOfClass: [NSString class]] ? trusted[@"serverName"] : nil;
	NSString *requestName = [request[@"serverName"] isKindOfClass: [NSString class]] ? request[@"serverName"] : nil;
	if (trustedName.length > 0 && ![requestName isEqualToString: trustedName]) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_DENIED",
			@"The refresh transport changes the server name the session trusted.",
			@"bind", nil, nil);
		return NO;
	}
	NSString *trustedCA = [trusted[@"caSha256"] isKindOfClass: [NSString class]] ? trusted[@"caSha256"] : nil;
	NSString *requestCA = [request[@"caSha256"] isKindOfClass: [NSString class]] ? request[@"caSha256"] : nil;
	if (trustedCA.length > 0 && ![requestCA isEqualToString: trustedCA]) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_DENIED",
			@"The refresh transport changes the certificate authority the session trusted.",
			@"bind", nil, nil);
		return NO;
	}
	return YES;
}

/// Installs the request's transport policy on every source this document can
/// reach.  A policy is a security guarantee: a document that cannot enforce one
/// on a network source is refused rather than connected with a weaker default.
static BOOL MADCLIServeApplyTransport(id <MADDocumentDataProtocol> document,
									  NSDictionary<NSString *, id> *configuration,
									  NSError **error) {
	if (configuration.count == 0) return YES;
	RptqDocument *model = document.activeDocumentModel;
	BOOL hasNetworkSource = NO;
	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		NSObject <MADConnectionsPropertiesProtocol> *stored =
			(NSObject <MADConnectionsPropertiesProtocol> *)database.ownedByUser;
		if (stored != nil && stored.databaseType != MADDatabaseTypeSqlite3) hasNetworkSource = YES;
		for (RptqQuery *query in database.hasQueries) {
			if (![document respondsToSelector: @selector(setTransportConfiguration:forQueryIdentifier:)]) {
				continue;
			}
			[(id <MADDocumentTransportConfiguration>)document setTransportConfiguration: configuration
																	 forQueryIdentifier: query.identifier];
		}
	}
	if (![document respondsToSelector: @selector(setTransportConfiguration:forQueryIdentifier:)]) {
		if (hasNetworkSource) {
			if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
											   @"This document type cannot apply a transport policy; use a headless document build for a network refresh.",
											   @"bind", nil, nil);
			return NO;
		}
		return YES;
	}
	// A standard document refreshes through one long-lived database, not the
	// per-leaf plan the composed path builds.  Install the same policy on that
	// connection now.
	if (model.rootQuery == nil) {
		MADDatabaseConnection *connection = document.database.databaseConnection;
		if (connection != nil && [connection conformsToProtocol: @protocol(MADDatabaseTransportConfiguration)]) {
			id <MADDatabaseTransportConfiguration> transport = (id)connection;
			transport.transportMode = configuration[@"mode"];
			transport.transportServerName = configuration[@"serverName"];
			transport.transportTrustPolicy = configuration[@"trust"];
			transport.transportCAPath = configuration[@"ca"];
			transport.transportCAContentSha256 = configuration[@"caSha256"];
		}
	}
	return YES;
}

/// Installs a session-only endpoint override.  The document's definition is not
/// touched, so a later save cannot persist the override and a credential
/// binding that pins the stored endpoint still fails closed.
static BOOL MADCLIServeApplySessionEndpoint(id <MADDocumentDataProtocol> document,
											NSString *host,
											NSString *databaseName,
											NSInteger port,
											NSError **error) {
	if (host.length == 0 && databaseName.length == 0 && port == 0) return YES;
	if (![document conformsToProtocol: @protocol(MADDocumentSessionConnectionConfiguration)]) {
		if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
										   @"This document type cannot take a session-only endpoint override.",
										   @"bind", nil, nil);
		return NO;
	}
	RptqDocument *model = document.activeDocumentModel;
	if (model.rootQuery != nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_USAGE",
										   @"A composed document takes its endpoint per source; this session override applies to a single-source document.",
										   @"bind", nil, nil);
		return NO;
	}
	RptqDatabase *storedDatabase = model.hasDatabaseSchemas.anyObject;
	NSObject <MADConnectionsPropertiesProtocol> *stored =
		(NSObject <MADConnectionsPropertiesProtocol> *)storedDatabase.ownedByUser;
	if (stored == nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_USAGE",
										   @"The document has no stored connection to override.",
										   @"bind", nil, nil);
		return NO;
	}
	if (stored.databaseType == MADDatabaseTypeSqlite3) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_USAGE",
										   @"--host, --port and --database only apply to a server database; this document uses Sqlite3.",
										   @"bind", nil, nil);
		return NO;
	}
	NSString *newHost = host.length > 0 ? host : stored.host;
	if (newHost.length == 0) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_USAGE",
										   @"The source has no host; give one with host.",
										   @"bind", nil, nil);
		return NO;
	}
	NSString *newDatabase = databaseName.length > 0 ? databaseName : stored.database;
	NSInteger newPort = port > 0 ? port : stored.port;
	MADDatabaseConnection *connection =
		[MADDatabaseConnection newDatabaseConnectionWithType: stored.databaseType
														host: newHost
													database: newDatabase
														port: newPort];
	if (connection == nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
										   @"Could not build a connection for this document's driver.",
										   @"bind", nil, nil);
		return NO;
	}
	[(id <MADDocumentSessionConnectionConfiguration>)document setSessionConnection: connection
															   forQueryIdentifier: 0];
	return YES;
}

static void MADCLIServeOpen(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID, id<MADCLIVerifiedDeliveryProviding> _Nullable provider) {
	NSError *error = nil;
	NSString *path = MADCLIServeStringParam(params, @"path", &error);
	if (path == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}

	if (!MADCLIServeHandleAllocatorHasCapacity()) {
		MADCLIServeWriteHandleExhausted(requestID);
		return;
	}
	NSURL *url = [NSURL fileURLWithPath: MADCLIResolveArgumentPath(path)];
	MADCLIDocument *cliDocument = [MADCLIDocument documentWithURL: url error: &error];
	if (cliDocument == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitBadDocument, MADCLIDescriptionForError(error));
		return;
	}
	#if defined(MAD_TEST_HOOKS)
	MADCLIAttachReceiptV3WriterConfiguration(provider, cliDocument.document, url);
	#endif

	// A host/port/database override is for this session only: it changes the
	// connection the session's queries use and is never written into the
	// document's definition.  One checked-in document can therefore run against
	// a different server without a save persisting it.
	NSString *host = [params[@"host"] isKindOfClass: [NSString class]] ? params[@"host"] : nil;
	NSString *databaseName = [params[@"database"] isKindOfClass: [NSString class]] ? params[@"database"] : nil;
	NSInteger port = [params[@"port"] isKindOfClass: [NSNumber class]] ? [params[@"port"] integerValue] : 0;

	if (!MADCLIServeApplySessionEndpoint(cliDocument.document, host, databaseName, port, &error)) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}
	NSDictionary<NSString *, id> *transportConfiguration = MADCLIServeTransportFromParams(params, &error);
	if (error != nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}

	MADCLIServeDocument *entry = [[MADCLIServeDocument alloc] init];
	entry.document = cliDocument;
	entry.sourceURL = url;
	entry.sourceDigest = MADCLIDocumentFingerprint(url, NULL);
	entry.definitionDigestAtRefresh = entry.sourceDigest;
	if (cliDocument.document.storeContext != nil) {
		entry.definitionRevisionAtRefresh = cliDocument.document.storeContext.changeRevision;
		entry.queryRevisionAtRefresh = cliDocument.document.storeContext.queryChangeRevision;
		entry.hasDefinitionRevisionAtRefresh = YES;
	}
	entry.transportConfiguration = transportConfiguration;
	if ([cliDocument.document conformsToProtocol: @protocol(MADDocumentSessionConnectionConfiguration)]) {
		entry.sessionConnection = [(id <MADDocumentSessionConnectionConfiguration>)cliDocument.document
								   sessionConnectionForQueryIdentifier: 0];
	}
	BOOL parameterInputPresent = NO;
	NSError *parameterInputError = nil;
	(void)MADCLIServeParameterInput(params, &parameterInputPresent, &parameterInputError);
	if (parameterInputError != nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(parameterInputError));
		return;
	}
	if (parameterInputPresent) {
		NSDictionary<NSString *, id> *rawValues = nil, *normalizedValues = nil;
		NSArray<MADQLParameterDeclaration *> *declarations = nil;
		NSError *parameterError = nil;
		if (!MADCLIServeResolveParameterValues(entry, params, NO, &rawValues, &normalizedValues, &declarations, &parameterError)) {
			MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(parameterError));
			return;
		}
		MADCLIServeAdoptParameterValues(entry, rawValues, normalizedValues, declarations);
	}
	if (provider != nil) {
		NSError *providerError = nil;
		MADVerifiedResultDelivery *delivery = [provider verifiedDeliveryForDocumentAtURL: url error: &providerError];
		if (delivery != nil || providerError != nil) {
			if (delivery == nil) {
				entry.verifiedDeliveryError = providerError;
			} else if (MADCLIServeHasEffectiveSourceOverride(entry)) {
				entry.verifiedDeliveryError = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
					@"The verified result cannot be bound while a session source override is active.",
					@"read", nil, nil);
				[delivery closeWithError: NULL];
			} else {
				NSError *bindError = nil;
				if (![delivery bindToDocumentAtURL: url document: cliDocument.document
						 normalizedParameterValues: entry.normalizedParameterValues
										  error: &bindError]) {
					entry.verifiedDeliveryError = bindError ?: MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
						@"The verified result could not be bound to this session.", @"read", nil, nil);
					[delivery closeWithError: NULL];
				} else {
					entry.verifiedDelivery = delivery;
				}
			}
		}
	}
	NSInteger handle = MADCLIServeAllocateHandle();
	documents[@(handle)] = entry;

	MADCLIServeWriteResult(requestID, @{
		@"handle": @(handle),
		@"filename": url.lastPathComponent ?: @"",
		@"driver": MADCLIServeDriverName(cliDocument.document),
	});
}

static void MADCLIServeTestConnection(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	(void)documents;

	NSError *error = nil;
	MADCredential *credentials = nil;
	MADDatabaseConnection *connection = MADCLIServeBuildConnection(params, &credentials, &error);
	if (connection == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}

	MADDatabase *database = [MADDatabase newDatabaseWithConnection: connection];
	id dbHandle = [database connectWithConnection: connection credentals: credentials connectionError: &error];
	if (dbHandle == nil || error != nil) {
		MADCLIServeWriteError(requestID, MADCLIExitDatabaseUnreachable, MADCLIDescriptionForError(error));
		return;
	}

	NSArray <MADDatabaseTable *> *tables = [database getTablesFromConnection: dbHandle error: &error];
	[database closeConnection: dbHandle];
	if (error != nil) {
		MADCLIServeWriteError(requestID, MADCLIExitDatabaseUnreachable, MADCLIDescriptionForError(error));
		return;
	}

	MADCLIServeWriteResult(requestID, @{ @"tableCount": @(tables.count) });
}

static void MADCLIServeCreate(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID, id<MADCLIVerifiedDeliveryProviding> _Nullable provider) {
	NSError *error = nil;
	NSString *path = MADCLIServeStringParam(params, @"path", &error);
	if (path == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}

	if (!MADCLIServeHandleAllocatorHasCapacity()) {
		MADCLIServeWriteHandleExhausted(requestID);
		return;
	}

	MADCredential *credentials = nil;
	MADDatabaseConnection *connection = MADCLIServeBuildConnection(params, &credentials, &error);
	if (connection == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}

	NSURL *url = [NSURL fileURLWithPath: MADCLIResolveArgumentPath(path)];
	NSError *directoryError = nil;
	if (!MADFileSystemCreateDirectoryAtPath([url URLByDeletingLastPathComponent].path, YES, nil, &directoryError)) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage,
			[NSString stringWithFormat: @"create: cannot create %@: %@",
				[url URLByDeletingLastPathComponent].path, directoryError.localizedDescription]);
		return;
	}

	MADHeadlessDocument *document = [MADHeadlessDocument createDocumentAtURL: url
													withDatabaseConnection: connection
															   credentials: credentials
																	 error: &error];
	if (document == nil) {
		// A failed create owns its per-instance private workspace; the document
		// closes its store and relinquishes that exact workspace on this return.
		// Reconstructing the old default factory path here would clean up a
		// different document's working copy, so this path never touches it.
		MADCLIServeWriteError(requestID, MADCLIExitDatabaseUnreachable, MADCLIDescriptionForError(error));
		return;
	}

	NSInteger handle = MADCLIServeAllocateHandle();

	MADCLIDocument *cliDocument = [[MADCLIDocument alloc] initWithDocument: document];
	MADCLIServeDocument *entry = [[MADCLIServeDocument alloc] init];
	#if defined(MAD_TEST_HOOKS)
	MADCLIAttachReceiptV3WriterConfiguration(provider, document, url);
	#endif
	entry.document = cliDocument;
	entry.sourceURL = url;
	entry.sourceDigest = MADCLIDocumentFingerprint(url, NULL);
	documents[@(handle)] = entry;

	MADCLIServeWriteResult(requestID, @{
		@"handle": @(handle),
		@"filename": url.lastPathComponent ?: @"",
		@"driver": MADCLIServeDriverName(document),
	});
}

static MADCLIServeDocument *MADCLIServeLookup(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID);

static void MADCLIServeConnection(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	id <MADDocumentDataProtocol> document = entry.document.document;
	MADDatabaseConnection *connection = document.database.databaseConnection;
	if (connection == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"the document has no source database connection.");
		return;
	}

	MADDatabaseType type = connection.databaseType;
	NSMutableDictionary *result = [NSMutableDictionary dictionary];
	result[@"driver"] = MADCLIServeTokenForDatabaseType(type);

	if (type == MADDatabaseTypeSqlite3) {
		NSString *file = @"";
		if ([connection conformsToProtocol: @protocol(MADDatabaseConnectionsPropertiesURL)]) {
			NSURL *databaseURL = ((id <MADDatabaseConnectionsPropertiesURL>)connection).databaseUrl;
			file = databaseURL.path ?: @"";
		}
		result[@"file"] = file;
	} else if ([connection conformsToProtocol: @protocol(MADConnectionsPropertiesProtocol)]) {
		id <MADConnectionsPropertiesProtocol> serverConnection = (id <MADConnectionsPropertiesProtocol>)connection;
		result[@"host"] = serverConnection.host ?: @"";
		result[@"port"] = @(serverConnection.port);
		result[@"database"] = serverConnection.database ?: @"";
		if (type == MADDatabaseTypeTDS) {
			result[@"server"] = serverConnection.server ?: @"";
		}
	}

	MADCLIServeWriteResult(requestID, result);
}

static void MADCLIServeApplyConnection(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	if (entry.verifiedDelivery != nil || entry.verifiedDeliveryError != nil) {
		MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
			@"The session source cannot be changed while a verified result selection is attached.");
		return;
	}

	NSError *error = nil;
	MADCredential *credentials = nil;
	MADDatabaseConnection *connection = MADCLIServeBuildConnection(params, &credentials, &error);
	if (connection == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}

	// Verify the new connection before applying it (the Mac's "Save & Refresh").
	MADDatabase *database = [MADDatabase newDatabaseWithConnection: connection];
	id dbHandle = [database connectWithConnection: connection credentals: credentials connectionError: &error];
	if (dbHandle == nil || error != nil) {
		MADCLIServeWriteError(requestID, MADCLIExitDatabaseUnreachable, MADCLIDescriptionForError(error));
		return;
	}
	[database closeConnection: dbHandle];

	id <MADDocumentDataProtocol> document = entry.document.document;
	// A composed source edits only its own database row; omitting `query` (a Standard
	// Report) reconnects the document as before.
	int64_t queryIdentifier = [params[@"query"] isKindOfClass: [NSNumber class]]
		? [params[@"query"] longLongValue] : 0;
	if (queryIdentifier > 0) {
		if (![document isKindOfClass: [MADHeadlessDocument class]]) {
			MADCLIServeWriteError(requestID, MADCLIExitUsage, @"query-scoped apply-connection requires a headless document.");
			return;
		}
		NSError *applyError = nil;
		if (![(MADHeadlessDocument *)document applyDatabaseConnection: connection
												  forQueryIdentifier: queryIdentifier
																error: &applyError]) {
			MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(applyError));
			return;
		}
	} else if ([document isKindOfClass: [MADHeadlessDocument class]]) {
		[(MADHeadlessDocument *)document applyDatabaseConnection: connection];
	} else {
		[document updateDatabaseWithConnection: connection];
	}

	MADCLIServeWriteResult(requestID, @{});
}

static MADCLIServeDocument *MADCLIServeLookup(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	NSInteger handle = 0;
	if (!MADCLIServeParseHandle(params[@"handle"], &handle)) {
		MADCLIServeWriteStructuredError(requestID, MADCLIExitUsage, @"invalid_handle",
			@"handle must be a positive integer identifier.");
		return nil;
	}
	MADCLIServeDocument *entry = documents[@(handle)];
	if (entry == nil) {
		MADCLIServeWriteMissingHandleError(requestID, handle);
		return nil;
	}
	return entry;
}


static void MADCLIServeClose(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	NSInteger handle = 0;
	if (!MADCLIServeParseHandle(params[@"handle"], &handle)) {
		MADCLIServeWriteStructuredError(requestID, MADCLIExitUsage, @"invalid_handle",
			@"handle must be a positive integer identifier.");
		return;
	}
	MADCLIServeDocument *entry = documents[@(handle)];
	if (entry == nil) {
		MADCLIServeWriteMissingHandleError(requestID, handle);
		return;
	}
	id <MADDocumentDataProtocol> document = entry.document.document;

	// Default close accepts a clean, idle document only.  Refuse without
	// mutating anything so the work stays usable; there is no force-close.
	if (document == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"the document is not loaded.");
		return;
	}
	if (document.pendingResult != nil) {
		MADCLIServeWriteStructuredError(requestID, MADCLIExitUsage, @"document_busy",
			@"The document has an operation in progress; close it after that operation completes.");
		return;
	}
	if (document.storeContext == nil || document.storeContext.hasChanges) {
		MADCLIServeWriteStructuredError(requestID, MADCLIExitUsage, @"dirty_document",
			@"The document has unsaved changes. Save the working definition explicitly with write before closing this handle.");
		return;
	}
	if (entry.recoverySession != nil || entry.recoveredFromSessionID.length > 0) {
		MADCLIServeWriteStructuredError(requestID, MADCLIExitUsage, @"recovery_active",
			@"The handle owns or has an unresolved recovery session. Save explicitly or discard that recovery session before closing this handle.");
		return;
	}
	if (entry.sourceURL == nil || entry.sourceURL.path.length == 0) {
		MADCLIServeWriteStructuredError(requestID, MADCLIExitUsage, @"untitled_document",
			@"The document is untitled. Save it to a file before closing this handle.");
		return;
	}

	// Release only resources this handle owns.  Result connections close first
	// so the temporary session directory can be removed on Windows; generation
	// pins are released under the publication lock so other handles' pins and
	// persisted caches are unaffected.
	MADCLIServeCloseResultConnections(document.currentResult, document.nodeResults);
	[document.dataTable closeConnections];
	[entry.verifiedDelivery closeWithError: NULL];
	entry.verifiedDelivery = nil;
	entry.verifiedDeliveryError = nil;
	if ([document conformsToProtocol: @protocol(MADDocumentRenderProtocol)]) {
		MADReportFormatter *formatter = ((id <MADDocumentRenderProtocol>)document).reportFormatter;
		[formatter discardScratchCaches];
	}
	NSURL *cacheDirectory = [document urlDataTableCache].URLByDeletingLastPathComponent;
	NSArray<MADPublicationPin *> *pins = entry.pinnedGenerations.allValues;
	if (pins.count > 0) {
		if (cacheDirectory != nil) {
			MADPublicationWithLock(cacheDirectory, -1, NULL, ^BOOL(NSError **lockError) {
				(void)lockError;
				for (MADPublicationPin *pin in pins) [pin releasePin];
				return YES;
			});
		} else {
			for (MADPublicationPin *pin in pins) [pin releasePin];
		}
	}
	[entry.pinnedGenerations removeAllObjects];
	entry.manifestGenerationTokens = nil;
	entry.loadedManifest = nil;
	MADCLIServeClearVerifiedGenerations(entry);
	if (entry.sessionCacheURL != nil) {
		MADCLIRemoveSessionCache(entry.sessionCacheURL);
		entry.sessionCacheURL = nil;
	}
	entry.sessionConnection = nil;
	entry.transportConfiguration = nil;
	entry.parameterValues = nil;
	entry.normalizedParameterValues = nil;
	entry.parameterDeclarationDigest = nil;
	entry.previewParameterIdentity = nil;
	entry.previewNormalizedParameterValues = nil;
	entry.previewSourceIdentity = nil;
	entry.previewParameterOverride = NO;
	[documents removeObjectForKey: @(handle)];
	document = nil;
	entry = nil;
	MADCLIServeWriteResult(requestID, @{ @"handle": @(handle), @"closed": @YES });
}

static RptqQuery *MADCLIServeResolveLayoutQuery(id <MADDocumentDataProtocol> document, NSDictionary *params, NSError **outError);

static void MADCLIServeDescribe(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	id <MADDocumentDataProtocol> document = entry.document.document;
	NSError *error = nil;
	RptqQuery *query = MADCLIServeResolveLayoutQuery(document, params, &error);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}
	BOOL explicitQuery = [params[@"query"] isKindOfClass: [NSNumber class]] && [params[@"query"] longLongValue] > 0;

	// `columns` come from the query's own fields (its ordered outputs for a composing
	// node, its per-table fields for a leaf), not a materialized result, so a scoped
	// describe works before any refresh.
	NSArray <NSDictionary *> *columns = nil;
	NSString *driver = nil;
	if (!explicitQuery) {
		columns = MADCLIServeColumns(document);
		driver = MADCLIServeDriverName(document);
	} else {
		columns = MADCLIServeColumnsForQuery(query);
		driver = [query isComposing] ? @"sqlite3"
			: (query.inDatabase != nil ? MADCLIServeTokenForDatabaseType((MADDatabaseType)query.inDatabase.databaseDriverTypeEnum) : @"");
	}

	NSArray <NSDictionary *> *tables = nil;
	if (!explicitQuery) {
		// No query: today's behavior, every database's schema concatenated.
		tables = MADCLIServeTables(document);
	} else if ([query isComposing]) {
		// A composing node's inputs are its children, not schema tables.
		tables = @[];
	} else {
		tables = MADCLIServeTablesForQuery(query);
	}

	MADCLIServeWriteResult(requestID, @{
		@"driver": driver,
		@"columns": columns,
		@"tables": tables,
	});
}

/// The query the report layout and data resolve against: the composed root when the
/// document has one, otherwise the document's single source query.
static RptqQuery *MADCLIServeReportQuery(id <MADDocumentDataProtocol> document) {
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	RptqQuery *root = model.rootQuery;
	return root ?: model.defaultDatabase.defaultQuery;
}

/// The generated SQL for a query, the way the Mac's Query workspace shows it: all
/// fields first (-SQLOnlyActiveFields:NO), falling back to the active-field select
/// when the query has no report elements to reference.  The composed root has no
/// single source statement (the refresh coordinator compiles it from its sources),
/// so it answers the empty string.  A leaf's dialect comes from the document's
/// database; for the SQLite sources this milestone authors, that is the source's own
/// dialect.
static NSString *MADCLIServeGeneratedSQLForQuery(id <MADDocumentDataProtocol> document, RptqQuery *query) {
	if (query == nil || [query isComposing]) return @"";
	MADQueryFull *compiler = [[MADQueryFull alloc] initWithQuery: query andQueryLimit: NSUIntegerMax];
	compiler.database = document.database;
	NSError *error = nil;
	NSString *generated = [compiler SQLOnlyActiveFields: NO managedObjectContext: document.storeContext error: &error];
	if (generated.length == 0) {
		generated = [compiler copySQLWithManagedObjectContext: document.storeContext error: &error];
	}
	return generated ?: @"";
}

static void MADCLIServeQuery(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	id <MADDocumentDataProtocol> document = entry.document.document;
	MADCLIServeWriteResult(requestID, @{ @"sql": MADCLIServeGeneratedSQLForQuery(document, MADCLIServeReportQuery(document)) });
}

/// A failed refresh, with the source that failed when the engine named one.  The
/// engine puts the leaf query's name, identifier and connection string in the
/// error's userInfo, which is what lets the WPF app prompt for that one source
/// instead of guessing.
static void MADCLIServeWriteRefreshError(id requestID, NSInteger code, NSError *error) {
	NSMutableDictionary *errorObject = [NSMutableDictionary dictionary];
	errorObject[@"code"] = @(code);
	errorObject[@"message"] = MADCLIDescriptionForError(error) ?: @"error";

	id name = error.userInfo[MADOperationRefreshSourceNameKey];
	id queryIdentifier = error.userInfo[MADOperationRefreshSourceQueryIdentifierKey];
	id connectionString = error.userInfo[MADOperationRefreshSourceConnectionStringKey];
	if (name != nil || queryIdentifier != nil || connectionString != nil) {
		NSMutableDictionary *source = [NSMutableDictionary dictionary];
		if ([name isKindOfClass: [NSString class]]) source[@"name"] = name;
		if ([queryIdentifier isKindOfClass: [NSNumber class]]) source[@"queryId"] = queryIdentifier;
		if ([connectionString isKindOfClass: [NSString class]]) source[@"connectionString"] = connectionString;
		errorObject[@"source"] = source;
	}

	NSMutableDictionary *response = [NSMutableDictionary dictionary];
	response[@"id"] = requestID ?: [NSNull null];
	response[@"ok"] = @NO;
	response[@"error"] = errorObject;
	MADCLIServeWrite(requestID, response);
}

/// Accepts the request's parameter object under the documented keys.  More
/// than one spelling in one request is ambiguous and refused.
static id _Nullable MADCLIServeParameterInput(NSDictionary *params, BOOL *present, NSError **error) {
	if (present != NULL) *present = NO;
	id found = nil;
	NSUInteger count = 0;
	for (NSString *key in @[ @"params", @"parameterValues", @"parameters" ]) {
		if (params[key] != nil) {
			found = params[key];
			count++;
		}
	}
	if (count == 0) return nil;
	if (count > 1) {
		if (error) *error = MADCLIServeUsageError(@"Supply parameter values under one key only.");
		return nil;
	}
	if (![found isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADCLIServeUsageError(@"Parameter values must be a JSON object keyed by declared parameter name.");
		return nil;
	}
	if (present != NULL) *present = YES;
	return found;
}

/// Validates and canonicalizes the request's parameter values (or the session's
/// stored values when `useStored` is YES) against the document's declarations.
static BOOL MADCLIServeResolveParameterValues(MADCLIServeDocument *entry,
											  NSDictionary *requestParams,
											  BOOL useStored,
											  NSDictionary<NSString *, id> * _Nullable * _Nullable rawOut,
											  NSDictionary<NSString *, id> * _Nullable * _Nullable normalizedOut,
											  NSArray<MADQLParameterDeclaration *> * _Nullable * _Nullable declarationsOut,
											  NSError **error) {
	BOOL present = NO;
	id rawInput = MADCLIServeParameterInput(requestParams, &present, error);
	if (present == NO && error != NULL && *error != nil) return NO;
	NSDictionary<NSString *, id> *raw = present
		? (NSDictionary *)rawInput
		: (useStored ? entry.parameterValues : nil);
	id <MADDocumentDataProtocol> document = entry.document.document;
	NSArray<MADQLParameterDeclaration *> *declarations = nil;
	if (!MADPublicationParameterDeclarationsForDocument(document, &declarations, NULL, error)) return NO;
	NSDictionary<NSString *, id> *normalized = nil;
	if (!MADPublicationNormalizeParameterValues(declarations, raw ?: @{}, YES, &normalized, error)) return NO;
	if (rawOut != NULL) *rawOut = raw ?: @{};
	if (normalizedOut != NULL) *normalizedOut = normalized ?: @{};
	if (declarationsOut != NULL) *declarationsOut = declarations ?: @[];
	return YES;
}

static void MADCLIServeAdoptParameterValues(MADCLIServeDocument *entry,
											NSDictionary<NSString *, id> *raw,
											NSDictionary<NSString *, id> *normalized,
											NSArray<MADQLParameterDeclaration *> *declarations) {
	entry.parameterValues = raw;
	entry.normalizedParameterValues = normalized;
	entry.parameterDeclarationDigest = MADPublicationParameterDeclarationDigest(declarations);
}

/// Validates a verified serve request's parameter selection against the trusted
/// binding through the existing resolver (aliases, declarations, normalization,
/// omitted values and malformed-input errors).  Runs before summary, row access
/// or export and never loads an ordinary publication.
static BOOL MADCLIServeValidateVerifiedRequestParameters(MADCLIServeDocument *entry,
														 MADVerifiedResultDelivery *delivery,
														 NSDictionary *params,
														 id requestID) {
	NSDictionary<NSString *, id> *normalized = nil;
	NSArray<MADQLParameterDeclaration *> *declarations = nil;
	NSError *parameterError = nil;
	if (!MADCLIServeResolveParameterValues(entry, params ?: @{}, YES, NULL, &normalized,
										   &declarations, &parameterError)) {
		MADCLIServeWriteError(requestID, MADCLIExitQueryFailed, MADCLIDescriptionForError(parameterError));
		return NO;
	}
	NSError *bindingError = nil;
	if (![delivery validateNormalizedParameterValues: normalized declarations: declarations
													 error: &bindingError]) {
		MADCLIServeWriteError(requestID, MADCLIExitQueryFailed, MADCLIDescriptionForError(bindingError));
		return NO;
	}
	return YES;
}

static void MADCLIServeIdentityAppend(NSMutableString *text, NSString *name, id value) {
	NSString *field = value == nil ? @"" : [value isKindOfClass: [NSString class]] ? value : [value description];
	[text appendFormat: @"%lu:%@=%lu:%@\n", (unsigned long)name.length, name, (unsigned long)field.length, field];
}

static NSString * _Nullable MADCLIServeResolvedSourcePath(NSString *path, NSURL *documentURL) {
	if (path.length == 0) return @"";
	if ([path hasPrefix: @"/"]) return path.stringByStandardizingPath;
	if (documentURL == nil) return path;
	NSURL *base = [documentURL URLByDeletingLastPathComponent];
	return [base URLByAppendingPathComponent: path].path.stringByStandardizingPath ?: path;
}

/// A deterministic identity over the effective sources (driver, endpoint, file
/// path) and any session transport/endpoint override.  Promotion requires the
/// saved definition's source identity to match the preview's.
static NSString * _Nullable MADCLIServeSourceIdentity(MADCLIServeDocument *entry,
													  id <MADDocumentDataProtocol> document,
													  NSURL *documentURL,
													  NSDictionary<NSString *, id> *transportConfiguration,
													  NSError **error) {
	RptqDocument *model = document.activeDocumentModel;
	NSMutableArray<NSDictionary *> *sources = [NSMutableArray array];
	if (document.storeContext.store.isMADQLStore) {
		MADQLDocumentStoredProgram *program = [MADQLDocumentPersistence readProgramFromStore: document.storeContext.store error: error];
		if (program == nil) return nil;
		NSDictionary<NSString *, MADQLSourceDescriptor *> *descriptors =
			[MADQLDocumentAuthoring sourceDescriptorsForModel: model
													 sources: program.sources
												 documentURL: documentURL
													   error: error];
		if (descriptors == nil) return nil;
		for (NSString *name in [descriptors.allKeys sortedArrayUsingSelector: @selector(compare:)]) {
			MADQLSourceDescriptor *descriptor = descriptors[name];
			[sources addObject: @{
				@"name": descriptor.logicalName ?: name,
				@"driver": descriptor.driverToken ?: @"",
				@"host": descriptor.host ?: @"",
				@"port": @(descriptor.port),
				@"database": descriptor.database ?: @"",
				@"instance": descriptor.instance ?: @"",
				@"file": descriptor.isSQLite ? (MADCLIServeResolvedSourcePath(descriptor.filePath, documentURL) ?: @"") : @"",
				@"transportMode": descriptor.transportMode ?: @"",
				@"serverName": descriptor.transportServerName ?: @"",
				@"trust": descriptor.transportTrustPolicy ?: @"",
				@"ca": MADCLIServeResolvedSourcePath(descriptor.transportCAPath, documentURL) ?: @"",
				@"caSha": descriptor.transportCAAnchorSha256 ?: @"",
			}];
		}
	} else {
		NSArray<RptqDatabase *> *databases = [model.hasDatabaseSchemas.allObjects sortedArrayUsingComparator: ^NSComparisonResult(RptqDatabase *a, RptqDatabase *b) {
			if (a.identifier < b.identifier) return NSOrderedAscending;
			if (a.identifier > b.identifier) return NSOrderedDescending;
			return NSOrderedSame;
		}];
		for (RptqDatabase *database in databases) {
			RptqDatabaseCredentals *stored = database.ownedByUser;
			NSString *urlPath = stored.url ?: @"";
			if ([[database.databaseDriverType lowercaseString] containsString: @"sqlite"] ||
				[urlPath hasPrefix: @"/"]) {
				if (urlPath.length > 0) urlPath = MADCLIServeResolvedSourcePath(urlPath, documentURL) ?: urlPath;
			}
			[sources addObject: @{
				@"identifier": [NSString stringWithFormat: @"%lld", (long long)database.identifier],
				@"driver": database.databaseDriverType ?: @"",
				@"driverID": stored.driverID ?: @"",
				@"host": stored.host ?: @"",
				@"port": @(stored.port),
				@"database": stored.dbname ?: @"",
				@"server": stored.server ?: @"",
				@"url": urlPath,
			}];
		}
	}
	BOOL sessionOverride = [document respondsToSelector: @selector(hasSessionConnectionOverrides)] &&
		[(id <MADDocumentSessionConnectionConfiguration>)document hasSessionConnectionOverrides];
	NSMutableString *canonical = [NSMutableString stringWithString: @"MAD-SOURCE-IDENTITY-V1\n"];
	MADCLIServeIdentityAppend(canonical, @"sourceCount", [NSString stringWithFormat: @"%lu", (unsigned long)sources.count]);
	for (NSDictionary *source in sources) {
		for (NSString *key in [source.allKeys sortedArrayUsingSelector: @selector(compare:)]) {
			MADCLIServeIdentityAppend(canonical, key, source[key]);
		}
		[canonical appendString: @"--\n"];
	}
	MADCLIServeIdentityAppend(canonical, @"sessionOverride", sessionOverride ? @"1" : @"0");
	for (NSString *key in [[transportConfiguration ?: @{} allKeys] sortedArrayUsingSelector: @selector(compare:)]) {
		MADCLIServeIdentityAppend(canonical, key, transportConfiguration[key]);
	}
	NSString *hash = MADPublicationSHA256HexForData([canonical dataUsingEncoding: NSUTF8StringEncoding]);
	if (hash == nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorInternal, @"E_INTERNAL",
			@"The source identity could not be computed.", @"bind", nil, nil);
	}
	return hash;
}

static BOOL MADCLIServeFingerprintsEqual(NSDictionary *a, NSDictionary *b) {
	if (![a isKindOfClass: [NSDictionary class]] || ![b isKindOfClass: [NSDictionary class]]) return NO;
	for (NSString *key in @[ @"scheme", @"algorithm", @"keyId", @"digest" ]) {
		if (![a[key] isKindOfClass: [NSString class]] || ![a[key] isEqual: b[key]]) return NO;
	}
	return YES;
}

/// YES when the supplied parameter values differ from the currently published
/// receipt's parameter identity.  That refresh is a parameter override and must
/// stay in the session preview cache rather than replace the publication.
static BOOL MADCLIServeParametersOverridePublication(MADCLIServeDocument *entry,
													 id <MADDocumentDataProtocol> document,
													 NSArray<MADQLParameterDeclaration *> *declarations,
													 NSDictionary<NSString *, id> *normalizedValues) {
	if (declarations.count == 0) return NO;
	NSURL *cacheDirectory = document.urlDataTableCache.URLByDeletingLastPathComponent;
	if (cacheDirectory == nil) return NO;
	NSURL *manifestURL = [cacheDirectory URLByAppendingPathComponent: [MADURLFactory publicationManifestFileName]];
	NSData *data = MADFileSystemReadDataAtPath(manifestURL.path, NULL);
	if (data.length == 0) return NO;
	id object = nil;
	@try { object = [NSJSONSerialization JSONObjectWithData: data options: 0 error: NULL]; }
	@catch (__unused NSException *exception) { object = nil; }
	if (![object isKindOfClass: [NSDictionary class]]) return NO;
	NSDictionary *manifest = object;
	// A receipt of another (older) definition is stale, not a parameter binding
	// override; a refresh may publish the new definition's identity.
	NSString *receiptDefinition = manifest[@"definitionSha256"];
	NSString *documentDefinition = MADPublicationDocumentFingerprint(entry.sourceURL, NULL);
	if (![receiptDefinition isKindOfClass: [NSString class]] || documentDefinition.length == 0 ||
		![receiptDefinition isEqualToString: documentDefinition]) {
		return NO;
	}
	id version = manifest[@"version"];
	if (![version isKindOfClass: [NSNumber class]]) return NO;
	if (!MADNumberIsBoolean((NSNumber *)version) && [(NSNumber *)version longLongValue] == 2) {
		NSString *existingDigest = manifest[@"parameterDeclarationDigest"];
		if (![existingDigest isKindOfClass: [NSString class]]) return NO;
		if (![existingDigest isEqualToString: MADPublicationParameterDeclarationDigest(declarations)]) return YES;
		NSError *identityError = nil;
		MADPublicationParameterIdentity *identity = MADPublicationParameterIdentityForDeclarations(
			declarations, normalizedValues, cacheDirectory, NO, YES, &identityError);
		if (identity == nil) return NO;
		NSDictionary *existing = manifest[@"parameterValueFingerprint"];
		if (![existing isKindOfClass: [NSDictionary class]]) return NO;
		if (![existing[@"keyId"] isEqual: identity.valueFingerprint[@"keyId"]]) return NO;
		return !MADCLIServeFingerprintsEqual(existing, identity.valueFingerprint);
	}
	return NO;
}

/// Runs a revision-5 MADQL document refresh with the same descriptors,
/// credential mapping and provider the CLI uses.
static BOOL MADCLIServeRefreshMADQLDocument(MADCLIServeDocument *entry,
											NSDictionary<NSString *, id> *parameterValues,
											NSDictionary<NSNumber *, MADCredential *> *sourceCredentials,
											MADCredential *singleCredential,
											NSDictionary<NSString *, id> *transportConfiguration,
											NSError **error) {
	id <MADDocumentDataProtocol> document = entry.document.document;
	MADStore *store = document.storeContext.store;
	MADQLDocumentStoredProgram *program = [MADQLDocumentPersistence readProgramFromStore: store error: error];
	if (program == nil) return NO;
	RptqDocument *model = document.activeDocumentModel;
	NSDictionary<NSString *, MADQLSourceDescriptor *> *descriptors =
		[MADQLDocumentAuthoring sourceDescriptorsForModel: model
												 sources: program.sources
											 documentURL: entry.sourceURL
												   error: error];
	if (descriptors == nil) return NO;
	NSMutableDictionary<NSString *, MADQLSourceDescriptor *> *effective = [NSMutableDictionary dictionary];
	for (NSString *name in descriptors) {
		MADQLSourceDescriptor *d = descriptors[name];
		if (transportConfiguration.count > 0 && !d.isSQLite) {
			d = [[MADQLSourceDescriptor alloc] initWithLogicalName: d.logicalName
													  driverToken: d.driverToken
															 host: d.host
															 port: d.port
														 database: d.database
														 instance: d.instance
														 filePath: d.filePath
													transportMode: transportConfiguration[@"mode"] ?: d.transportMode
													   serverName: transportConfiguration[@"serverName"] ?: d.transportServerName
													  trustPolicy: transportConfiguration[@"trust"] ?: d.transportTrustPolicy
														   caPath: transportConfiguration[@"ca"] ?: d.transportCAPath];
		}
		effective[name] = d;
	}
	NSMutableDictionary<NSString *, NSNumber *> *queryIDBySource = [NSMutableDictionary dictionary];
	for (MADQLDocumentSource *source in program.sources) {
		for (NSString *nodeID in program.queryIDByNodeID) {
			NSNumber *queryID = program.queryIDByNodeID[nodeID];
			RptqQuery *query = (RptqQuery *)[document.storeContext objectForEntity: @"RptqQuery"
																		 identifier: queryID.longLongValue];
			if (query == nil) continue;
			if (query.inDatabase == nil || query.inDatabase.identifier != source.databaseIdentifier) continue;
			queryIDBySource[source.logicalName] = queryID;
			break;
		}
	}
	NSMutableDictionary<NSString *, MADCredential *> *credentials = [NSMutableDictionary dictionary];
	for (MADQLDocumentSource *source in program.sources) {
		MADQLSourceDescriptor *descriptor = effective[source.logicalName];
		if (descriptor == nil || !descriptor.requiresCredentials) continue;
		NSNumber *queryID = queryIDBySource[source.logicalName];
		MADCredential *credential = queryID != nil ? sourceCredentials[queryID] : nil;
		if (credential == nil) credential = singleCredential;
		if (credential != nil) credentials[source.logicalName] = credential;
	}
	id <MADQLSourceConnectionProvider> provider = MADCLIQueryProviderCreate(effective, credentials);
	MADQLExecutionOptions *options = [[MADQLExecutionOptions alloc] init];
	return [MADQLDocumentRefresh refreshDocument: document
									 documentURL: entry.sourceURL
									 descriptors: effective
										provider: provider
								 parameterValues: parameterValues
								  executionOptions: options
											traceOut: NULL
											   error: error];
}

static void MADCLIServeRefresh(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	id <MADDocumentDataProtocol> document = entry.document.document;

	// A row cap is a preview, not the report's full result.  It applies to a
	// standard report's main query for exactly one refresh and is restored
	// afterwards, so a later refresh without `rows` publishes the whole result
	// rather than silently continuing to truncate.
	BOOL rowsPreview = NO;
	NSUInteger rowsLimit = 0;
	id rawRows = params[@"rows"];
	if (rawRows != nil) {
		BOOL malformedRows = ![rawRows isKindOfClass: [NSNumber class]];
		if (!malformedRows) {
			NSNumber *number = (NSNumber *)rawRows;
			if (MADNumberIsBoolean(number)) {
				malformedRows = YES;
			} else {
				double value = number.doubleValue;
				if (!isfinite(value) || value < 1.0 || value != floor(value) ||
					value > 9007199254740991.0) {
					malformedRows = YES;
				} else if (number.longLongValue <= 0 || (double)number.longLongValue != value) {
					malformedRows = YES;
				}
			}
		}
		if (malformedRows) {
			MADCLIServeWriteError(requestID, MADCLIExitUsage,
				@"rows must be a positive integer.");
			return;
		}
		NSInteger rows = [(NSNumber *)rawRows longLongValue];
		if (rows > 0) {
			RptqDocument *model = document.activeDocumentModel;
			if (model.rootQuery != nil) {
				MADCLIServeWriteError(requestID, MADCLIExitUsage,
					@"rows applies to a standard report; a composed document refreshes its whole graph.");
				return;
			}
			rowsPreview = YES;
			rowsLimit = (NSUInteger)rows;
		}
	}

	MADCredential *credentials = nil;
	NSError *error = nil;
	if ([params[@"credentials"] isKindOfClass: [NSString class]]) {
		credentials = MADCLIServeCredential(params[@"credentials"], &error);
		if (credentials == nil && params[@"credentials"] != nil && [params[@"credentials"] length] > 0) {
			MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
			return;
		}
	}

	NSDictionary<NSNumber *, MADCredential *> *sourceCredentials = MADCLIServeSourceCredentials(params, &error);
	if (sourceCredentials == nil && error != nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}

	NSDictionary<NSString *, id> *requestedTransport = MADCLIServeTransportFromParams(params, &error);
	if (error != nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}
	// The session's policy was accepted when the client verified the endpoint.
	// A later request may repeat it or strengthen it; it may never weaken the
	// mode or replace the server name or CA content the session trusted.
	if (requestedTransport != nil && entry.transportConfiguration != nil &&
		!MADCLIServeTransportRequestMeetsTrustedPolicy(requestedTransport, entry.transportConfiguration, &error)) {
		MADCLIServeWriteError(requestID, MADCLIExitQueryFailed, MADCLIDescriptionForError(error));
		return;
	}
	NSDictionary<NSString *, id> *transportConfiguration = requestedTransport ?: entry.transportConfiguration;
	if (!MADCLIServeApplyTransport(document, transportConfiguration, &error)) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}

	NSDictionary<NSString *, id> *rawParameterValues = nil;
	NSDictionary<NSString *, id> *normalizedParameterValues = nil;
	NSArray<MADQLParameterDeclaration *> *parameterDeclarations = nil;
	NSError *parameterError = nil;
	if (!MADCLIServeResolveParameterValues(entry, params, YES, &rawParameterValues, &normalizedParameterValues,
										   &parameterDeclarations, &parameterError)) {
		MADCLIServeWriteRefreshError(requestID, MADCLIExitUsage, parameterError);
		return;
	}
	BOOL parameterOverride = MADCLIServeParametersOverridePublication(entry, document, parameterDeclarations,
																	 normalizedParameterValues);

	// A refresh never saves the working definition.  A definition with unsaved
	// changes, a row cap, a parameter binding that differs from the publication,
	// or a session-only endpoint or transport override is previewed in a private
	// cache and the saved document's publication is left exactly as it was.  Only
	// a clean session with no override publishes.
	BOOL definitionDirty = document.storeContext.hasChanges;
	BOOL endpointOverride = [document respondsToSelector: @selector(hasSessionConnectionOverrides)] &&
		[(id <MADDocumentSessionConnectionConfiguration>)document hasSessionConnectionOverrides];
	BOOL transportOverride = transportConfiguration != nil;
	BOOL sessionOnly = definitionDirty || endpointOverride || transportOverride || rowsPreview || parameterOverride;
	if (sessionOnly && entry.sessionCacheURL == nil) {
		MADCLIServeClearVerifiedGenerations(entry);
		NSError *cacheError = nil;
		NSURL *cache = MADCLICreateSessionCache(document, &cacheError);
		if (cache == nil) {
			MADCLIServeWriteRefreshError(requestID, MADCLIExitQueryFailed, cacheError);
			return;
		}
		entry.sessionCacheURL = cache;
	} else if (!sessionOnly && entry.sessionCacheURL != nil) {
		// A clean, saved definition is back on the shared publication path.  Its
		// receipt must not be written into, or read from, the session directory.
		if ([document conformsToProtocol: @protocol(MADDocumentSessionCacheConfiguration)]) {
			[(id <MADDocumentSessionCacheConfiguration>)document setSessionCacheDirectory: nil];
		}
		MADCLIServeCloseResultConnections(document.currentResult, document.nodeResults);
		if (MADCLIRemoveSessionCache(entry.sessionCacheURL)) {
			entry.sessionCacheURL = nil;
		}
	}

	// The cap is a property of this refresh only; the stored definition keeps
	// its own limit.
	MADQueryFull *limitedQuery = rowsPreview ? document.mainQuery : nil;
	NSUInteger previousLimit = limitedQuery.limitResults;
	if (limitedQuery != nil) limitedQuery.limitResults = rowsLimit;

	NSDate *started = [NSDate date];
	BOOL refreshed = MADCLIRefreshWithReceipt(document,
								  sessionOnly ? MADCLIRefreshPublicationSession
											  : MADCLIRefreshPublicationPublish,
								  ^BOOL(NSError **refreshError) {
		if (document.storeContext.store.isMADQLStore) {
			return MADCLIServeRefreshMADQLDocument(entry, rawParameterValues, sourceCredentials,
												 credentials, transportConfiguration, refreshError);
		}
		return [entry.document refreshWithCredentials: credentials sourceCredentials: sourceCredentials error: refreshError];
	}, &error);
	if (limitedQuery != nil) limitedQuery.limitResults = previousLimit;
	if (!refreshed) {
		MADCLIServeWriteRefreshError(requestID, MADCLIExitQueryFailed, error);
		return;
	}
	NSTimeInterval elapsed = -[started timeIntervalSinceNow];
	entry.definitionDigestAtRefresh = MADCLIDocumentFingerprint(entry.sourceURL, NULL);
	entry.definitionRevisionAtRefresh = document.storeContext.changeRevision;
	entry.queryRevisionAtRefresh = document.storeContext.queryChangeRevision;
	entry.hasDefinitionRevisionAtRefresh = YES;
	entry.sessionResultStale = NO;
	MADCLIServeAdoptParameterValues(entry, rawParameterValues, normalizedParameterValues, parameterDeclarations);
	MADCLIServeRetireVerifiedDelivery(entry,
		@"The verified result was retired by a refresh; reopen the document or supply a new verified selection.");
	if (sessionOnly) {
		entry.manifestGenerationTokens = nil;
		entry.loadedManifest = nil;
		MADCLIServeClearVerifiedGenerations(entry);
	} else {
		NSDictionary *publishedManifest = nil;
		NSError *receiptError = nil;
		MADCLIServeClearVerifiedGenerations(entry);
		if (MADCLIReadReceiptWithParameters(document, entry.parameterValues, &publishedManifest, &receiptError) ==
			MADCLIReceiptStateValid) {
			entry.manifestGenerationTokens = MADCLIManifestGenerationTokens(publishedManifest);
			entry.loadedManifest = publishedManifest;
			id rootToken = publishedManifest[@"generation"];
			MADDataResult *rootResult = document.currentResult;
			if ([rootToken isKindOfClass: [NSString class]] && rootResult.identifier.length > 0 &&
				[rootToken isEqualToString: rootResult.identifier]) {
				MADCLIServeMarkGenerationVerified(entry, rootResult.identifier, publishedManifest);
			}
			NSDictionary *manifestNodes = [publishedManifest[@"nodes"] isKindOfClass: [NSDictionary class]]
				? publishedManifest[@"nodes"] : @{};
			for (NSNumber *key in document.nodeResults) {
				MADDataResult *nodeResult = document.nodeResults[key];
				id nodeEntry = manifestNodes[[NSString stringWithFormat: @"%lld", (long long)key.longLongValue]];
				id token = [nodeEntry isKindOfClass: [NSDictionary class]] ? nodeEntry[@"generation"] : nil;
				if ([token isKindOfClass: [NSString class]] && nodeResult.identifier.length > 0 &&
					[token isEqualToString: nodeResult.identifier]) {
					MADCLIServeMarkGenerationVerified(entry, nodeResult.identifier, publishedManifest);
				}
			}
		} else {
			entry.manifestGenerationTokens = nil;
			entry.loadedManifest = nil;
		}
	}
	MADCLIServeSyncProtectedGenerations(entry);
	// A complete preview of the working definition is the only preview safe to
	// promote after a save.  A capped, endpoint- or transport-overridden result
	// and any parameter override remain private session results.
	BOOL promotable = sessionOnly && definitionDirty && !endpointOverride &&
		!transportOverride && !rowsPreview && entry.sessionCacheURL != nil &&
		MADCLIDocumentSupportsGenerationReceipts(document);
	entry.previewParameterIdentity = nil;
	entry.previewNormalizedParameterValues = nil;
	entry.previewSourceIdentity = nil;
	entry.previewParameterOverride = parameterOverride;
	if (promotable) {
		NSError *identityError = nil;
		if (parameterDeclarations.count > 0) {
			MADPublicationParameterIdentity *identity = MADPublicationParameterIdentityForDeclarations(
				parameterDeclarations, normalizedParameterValues, entry.sessionCacheURL, YES, YES, &identityError);
			if (identity == nil) {
				promotable = NO;
			} else {
				entry.previewParameterIdentity = identity;
				entry.previewNormalizedParameterValues = normalizedParameterValues;
			}
		}
		if (promotable) {
			NSString *sourceIdentity = MADCLIServeSourceIdentity(entry, document, entry.sourceURL,
				transportConfiguration ?: entry.transportConfiguration, &identityError);
			if (sourceIdentity.length == 0) {
				promotable = NO;
			} else {
				entry.previewSourceIdentity = sourceIdentity;
			}
		}
	}
	entry.sessionResultPromotable = promotable;

	BOOL published = !sessionOnly && MADCLIDocumentSupportsGenerationReceipts(document);
	MADCLIServeWriteResult(requestID, @{
		@"rowCount": @(document.numberOfResults),
		@"elapsed": @(elapsed),
		@"published": published ? @YES : @NO,
		@"generation": document.currentResult.identifier ?: [NSNull null],
	});
}

/// Loads the saved publication into a freshly opened session.  The receipt is
/// checked first: a damaged modern cache fails closed with its reason rather
/// than presenting rows from a publication no reader can verify.  The receipt
/// names an immutable retained root map; the mutable stable map may belong to
/// an interrupted publication that has no receipt yet, so the receipt's own
/// generation is installed rather than `-resetCache`.  The receipt is returned
/// so a node read can install its own retained generation.
static BOOL MADCLIServeLoadPublicationIfNeeded(MADCLIServeDocument *entry,
											   NSDictionary *requestParams,
											   NSDictionary **manifestOut,
											   NSError **error) {
	if (manifestOut != NULL) *manifestOut = nil;
	id <MADDocumentDataProtocol> document = entry.document.document;
	NSDictionary<NSString *, id> *rawValues = nil;
	NSDictionary<NSString *, id> *normalizedValues = nil;
	NSArray<MADQLParameterDeclaration *> *declarations = nil;
	NSError *parameterError = nil;
	if (!MADCLIServeResolveParameterValues(entry, requestParams ?: @{}, YES,
										   &rawValues, &normalizedValues, &declarations, &parameterError)) {
		if (error) *error = parameterError;
		return NO;
	}
	// A session has one fixed parameter binding, whether it was set at open or
	// when a result was selected/reviewed (not only for a private session-preview
	// cache).  A caller supplying the binding of a later on-disk publication must
	// be refused here; otherwise the load below would adopt that new binding while
	// still serving previously installed rows, misreporting the binding that
	// produced them.
	if (entry.normalizedParameterValues != nil &&
		![normalizedValues isEqualToDictionary: entry.normalizedParameterValues]) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
			@"The session is bound to different parameter values; refresh it or supply the matching values.",
			@"read", nil, nil);
		return NO;
	}
	NSURL *cacheDirectory = document.urlDataTableCache.URLByDeletingLastPathComponent;
	__block NSDictionary *selectedManifest = nil;
	__block NSError *loadError = nil;
	BOOL wantsManifest = manifestOut != NULL;
	BOOL ok = MADPublicationWithLock(cacheDirectory, -1, &loadError, ^BOOL(NSError **lockError) {
		// A session preview owns a private unpublished cache.  It is self-contained
		// and must never borrow the saved publication's receipt or node maps.
		if (entry.sessionCacheURL != nil) {
			MADCLIServeSyncProtectedGenerationsLocked(entry, YES);
			return YES;
		}
		if (document.currentResult != nil) {
			if (!wantsManifest) {
				MADCLIServeSyncProtectedGenerationsLocked(entry, YES);
				return YES;
			}
			NSString *installed = document.currentResult.identifier;
			// A manifest this session already reviewed and verified remains the
			// snapshot for its installed generation even after another publication
			// replaces the on-disk receipt (same or different parameter binding).
			NSDictionary *reviewed = entry.loadedManifest;
			if (reviewed != nil) {
				id reviewedRootToken = reviewed[@"generation"];
				NSString *reviewedRoot = [reviewedRootToken isKindOfClass: [NSString class]]
					? (NSString *)reviewedRootToken : nil;
				if (reviewedRoot.length > 0 && [reviewedRoot isEqualToString: installed]) {
					NSError *reviewedError = nil;
					if (!MADPublicationVerifyGeneration(reviewed, document, installed, rawValues, &reviewedError)) {
						if (lockError) *lockError = reviewedError;
						return NO;
					}
					entry.manifestGenerationTokens = MADCLIManifestGenerationTokens(reviewed);
					MADCLIServeMarkGenerationVerified(entry, installed, reviewed);
					selectedManifest = reviewed;
					MADCLIServeSyncProtectedGenerationsLocked(entry, YES);
					return YES;
				}
			}
			NSDictionary *structural = nil;
			MADCLIReceiptState structuralState = MADCLIReadReceipt(document, &structural, lockError);
			if (structuralState == MADCLIReceiptStateInvalid) return NO;
			if (structuralState == MADCLIReceiptStateValid && MADCLIDocumentSupportsGenerationReceipts(document)) {
				NSDictionary *manifest = nil;
				NSError *valueError = nil;
				MADCLIReceiptState withValues = MADCLIReadReceiptWithParameters(document, rawValues, &manifest, &valueError);
				if (withValues == MADCLIReceiptStateValid) {
					id manifestRootToken = manifest[@"generation"];
					NSString *manifestRoot = [manifestRootToken isKindOfClass: [NSString class]]
						? (NSString *)manifestRootToken : nil;
					if (manifestRoot.length > 0 && [manifestRoot isEqualToString: installed]) {
						// The current result claims the publication root but was not
						// installed through this session's verification path (for
						// example a stable-map reload after promotion).  Install the
						// retained map so the served result is actually verified rather
						// than accepted from an identifier match.
						MADDataResult *previous = document.currentResult;
						NSError *installError = nil;
						if (!MADCLIInstallGeneration(document, manifest, manifestRoot, &installError)) {
							if (lockError) *lockError = installError;
							return NO;
						}
						if (previous != nil && previous.dataTable != document.currentResult.dataTable) {
							MADCLIServeCloseResultConnections(previous, nil);
						}
						entry.loadedManifest = manifest;
						entry.manifestGenerationTokens = MADCLIManifestGenerationTokens(manifest);
						MADCLIServeMarkGenerationVerified(entry, manifestRoot, manifest);
						selectedManifest = manifest;
					} else {
						// A legacy/pre-receipt or otherwise unreviewed result stays in
						// its compatibility state; a newer publication does not replace
						// it or turn it into an invalid result.
						entry.loadedManifest = nil;
						entry.manifestGenerationTokens = nil;
						selectedManifest = nil;
					}
				} else {
					// The publication now on disk is a different binding/generation.
					// If it still names the installed result, the receipt is unusable
					// for that result and the read fails closed.  Otherwise this session
					// keeps its already reviewed and pinned generation.
					NSString *installedGeneration = document.currentResult.identifier;
					BOOL samePublication = [structural[@"generation"] isEqualToString: installedGeneration];
					if (!samePublication) {
						NSDictionary *nodes = structural[@"nodes"];
						if ([nodes isKindOfClass: [NSDictionary class]]) {
							for (NSString *key in nodes) {
								if ([nodes[key][@"generation"] isEqualToString: installedGeneration]) {
									samePublication = YES;
									break;
								}
							}
						}
					}
					if (samePublication) {
						if (lockError) *lockError = valueError;
						return NO;
					}
					NSDictionary *reviewedManifest = entry.loadedManifest;
					if (reviewedManifest != nil) {
						NSString *tokenToVerify = nil;
						id rootToken = reviewedManifest[@"generation"];
						if ([rootToken isKindOfClass: [NSString class]] &&
							[rootToken isEqualToString: installedGeneration]) {
							tokenToVerify = rootToken;
						}
						if (tokenToVerify == nil) {
							NSDictionary *nodes = reviewedManifest[@"nodes"];
							if ([nodes isKindOfClass: [NSDictionary class]]) {
								for (NSString *key in nodes) {
									if ([nodes[key][@"generation"] isEqualToString: installedGeneration]) {
										tokenToVerify = installedGeneration;
										break;
									}
								}
							}
						}
						if (tokenToVerify != nil) {
							NSError *reviewedError = nil;
							if (!MADPublicationVerifyGeneration(reviewedManifest, document, tokenToVerify, rawValues, &reviewedError)) {
								if (lockError) *lockError = reviewedError;
								return NO;
							}
							entry.manifestGenerationTokens = MADCLIManifestGenerationTokens(reviewedManifest);
							MADCLIServeMarkGenerationVerified(entry, tokenToVerify, reviewedManifest);
							selectedManifest = reviewedManifest;
							MADCLIServeSyncProtectedGenerationsLocked(entry, YES);
							return YES;
						}
					}
					entry.manifestGenerationTokens = nil;
					selectedManifest = nil;
				}
			} else {
				entry.manifestGenerationTokens = nil;
				selectedManifest = nil;
			}
			MADCLIServeSyncProtectedGenerationsLocked(entry, YES);
			return YES;
		}
		NSDictionary *manifest = nil;
		MADCLIReceiptState state = MADCLIReadReceiptWithParameters(document, rawValues, &manifest, lockError);
		if (state == MADCLIReceiptStateInvalid) return NO;
		if (state == MADCLIReceiptStateValid && MADCLIDocumentSupportsGenerationReceipts(document)) {
			NSString *generation = manifest[@"generation"];
			if (![generation isKindOfClass: [NSString class]] ||
				!MADCLIInstallGeneration(document, manifest, generation, lockError)) {
				return NO;
			}
			entry.manifestGenerationTokens = MADCLIManifestGenerationTokens(manifest);
			entry.loadedManifest = manifest;
			MADCLIServeMarkGenerationVerified(entry, generation, manifest);
			selectedManifest = manifest;
		} else {
			[document resetCache];
			if (document.currentResult == nil) {
				NSError *legacyError = MADCLIPublicationLoadError(document);
				if (legacyError != nil) {
					if (lockError) *lockError = legacyError;
					return NO;
				}
			}
			entry.manifestGenerationTokens = nil;
			entry.loadedManifest = nil;
			MADCLIServeClearVerifiedGenerations(entry);
		}
		// Pin every generation named by the receipt under the same lock that
		// selected it: a competing publisher may prune only what is unpinned.
		MADCLIServeSyncProtectedGenerationsLocked(entry, YES);
		return YES;
	});
	if (!ok) {
		if (error) *error = loadError;
		return NO;
	}
	MADCLIServeAdoptParameterValues(entry, rawValues, normalizedValues, declarations);
	// The rows just loaded are the saved definition's.  Keep the definition
	// baseline captured when the session opened: an edit before the first load
	// must not be adopted as the loaded rows' identity.
	if (!entry.hasDefinitionRevisionAtRefresh) {
		entry.definitionDigestAtRefresh = MADCLIDocumentFingerprint(entry.sourceURL, NULL);
		entry.definitionRevisionAtRefresh = document.storeContext.changeRevision;
		entry.queryRevisionAtRefresh = document.storeContext.queryChangeRevision;
		entry.hasDefinitionRevisionAtRefresh = YES;
	}
	if (manifestOut != NULL) *manifestOut = selectedManifest;
	return YES;
}

/// YES when the rows a read would return still correspond to the working
/// definition: no edit came after the refresh or load, and a published result
/// still matches the archive on disk.  A stale result must fail rather than be
/// presented as the current definition's rows.
static BOOL MADCLIServeResultIsCurrent(MADCLIServeDocument *entry, NSError **error) {
	id <MADDocumentDataProtocol> document = entry.document.document;
	if (entry.sessionResultStale) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_STALE",
			@"This result was invalidated by a later save or refresh; refresh it before reading or exporting.",
			@"result", nil, nil);
		return NO;
	}
	BOOL definitionChanged = entry.hasDefinitionRevisionAtRefresh &&
		document.storeContext.queryChangeRevision != entry.queryRevisionAtRefresh;
	if (definitionChanged) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_STALE",
			@"The query definition was edited after this result was computed; refresh it.",
			@"result", nil, nil);
		return NO;
	}
	if (entry.definitionDigestAtRefresh.length > 0) {
		NSString *current = MADCLIDocumentFingerprint(entry.sourceURL, NULL);
		if (current == nil || ![current isEqualToString: entry.definitionDigestAtRefresh]) {
			if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_STALE",
				@"The saved document changed after this result was computed; refresh it.",
				@"result", nil, nil);
			return NO;
		}
	}
	return YES;
}

/// Installs the requested node's retained generation when the session only has
/// the root loaded.  A legacy cache has no node map, so the read stays "not
/// refreshed" rather than substituting the root's rows.  Returns NO and fills
/// `error` when the node generation exists but cannot be verified or read.
static BOOL MADCLIServeInstallNodeGeneration(MADCLIServeDocument *entry,
											 RptqQuery *query,
											 RptqDocument *model,
											 NSDictionary *manifest,
											 NSError **error) {
	if (manifest == nil || query == nil || [query isLayoutRootInDocument: model]) return YES;
	id <MADDocumentDataProtocol> document = entry.document.document;
	if (document.nodeResults[@(query.identifier)] != nil) return YES;
	NSDictionary *nodes = manifest[@"nodes"];
	if (![nodes isKindOfClass: [NSDictionary class]]) return YES;
	NSString *token = nodes[@(query.identifier).stringValue][@"generation"];
	if (![token isKindOfClass: [NSString class]] || token.length == 0) return YES;
	NSURL *cacheDirectory = document.urlDataTableCache.URLByDeletingLastPathComponent;
	if (cacheDirectory == nil) {
		if (error != NULL) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The reviewed node generation could not be located; refresh the report.", @"result", nil, nil);
		}
		return NO;
	}
	__block NSError *installFailure = nil;
	BOOL ok = MADPublicationWithLock(cacheDirectory, -1, &installFailure, ^BOOL(NSError **lockError) {
		if (document.nodeResults[@(query.identifier)] != nil) {
			MADCLIServeSyncProtectedGenerationsLocked(entry, YES);
			return YES;
		}
		NSMutableArray<NSString *> *tokens = [NSMutableArray arrayWithArray: entry.manifestGenerationTokens ?: @[]];
		if (![tokens containsObject: token]) [tokens addObject: token];
		entry.manifestGenerationTokens = tokens;
		// Acquire the pin before installing: the node map and row database must
		// remain selectable until the session releases the pin.
		MADCLIServeSyncProtectedGenerationsLocked(entry, YES);
		NSError *generationError = nil;
		if (!MADCLIInstallGeneration(document, manifest, token, &generationError)) {
			if (lockError) *lockError = generationError ?: MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The node generation could not be verified; refresh the report.", @"result", nil, nil);
			return NO;
		}
		MADCLIServeMarkGenerationVerified(entry, token, manifest);
		MADCLIServeSyncProtectedGenerationsLocked(entry, YES);
		return YES;
	});
	if (!ok) {
		if (error != NULL) *error = installFailure ?: MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
			@"The node generation could not be verified; refresh the report.", @"result", nil, nil);
		return NO;
	}
	return YES;
}

/// A node's materialized rows: the selected query's output columns and rows, read
/// from its retained result (the root's published result, or a non-root node's from
/// the per-node map).  `refresh` stays whole-document; this is the query-scoped read.
/// Reads the optional exact-values request.  Omitted is legacy behavior; a supplied
/// value must be a JSON boolean: true asks for the exact typed transport and false
/// keeps the legacy shape.  Anything else is a usage error rather than a guess.
static BOOL MADCLIServeExactValuesParam(NSDictionary *params, BOOL *outValue, NSError **error) {
	if (outValue != NULL) *outValue = NO;
	id raw = params[@"exact"];
	if (raw == nil) return YES;
	if (![raw isKindOfClass: [NSNumber class]] || !MADNumberIsBoolean((NSNumber *)raw)) {
		if (error != NULL) *error = MADCLIServeUsageError(@"exact must be a boolean.");
		return NO;
	}
	if (outValue != NULL) *outValue = [(NSNumber *)raw boolValue];
	return YES;
}

static void MADCLIServeCloseVerifiedSource(MADReportExportSource * _Nullable source) {
	if (source != nil) [source.fallbackTable closeConnections];
}

static void MADCLIServeCloseVerifiedExport(MADReportExportSource * _Nullable source,
										   MADVerifiedRenderBinding * _Nullable binding) {
	MADCLIServeCloseVerifiedSource(source);
	if (binding != nil) [binding unbind];
}

#if defined(MAD_TEST_HOOKS)
/// Test-only fault injection for serve export cleanup coverage.  Throws one
/// exception per process for the named stage ("after_install" or
/// "during_output"); ordinary runs never set the environment variable and
/// shipping builds compile this out.
static void MADCLIServeExportTestInjectException(NSString *stage) {
	const char *raw = getenv("MAD_TEST_SERVE_EXPORT_THROW_ONCE");
	if (raw == NULL || raw[0] == '\0') return;
	if (strcmp(raw, stage.UTF8String) != 0) return;
	static BOOL injected = NO;
	if (injected) return;
	injected = YES;
	@throw [NSException exceptionWithName:@"MADTestInjectedServeExportException"
								   reason:[NSString stringWithFormat:@"Injected serve export exception at %@.", stage]
								 userInfo:nil];
}
#endif

#if defined(MAD_TEST_HOOKS)
/// Test-only ordinary (non-exception) failure injection for serve export
/// cleanup ordering coverage: fails once per process for the named stage
/// ("publish" for destination finalization or "capture" for reading the
/// captured temporary output).  Compiled out of shipping builds.
static BOOL MADCLIServeExportTestFailOnce(NSString *stage) {
	const char *raw = getenv("MAD_TEST_SERVE_EXPORT_FAIL_ONCE");
	if (raw == NULL || raw[0] == '\0') return NO;
	if (strcmp(raw, stage.UTF8String) != 0) return NO;
	static BOOL injected = NO;
	if (injected) return NO;
	injected = YES;
	return YES;
}
#endif

/// Owns every transient resource of one serve export request: the verified
/// export source lease, the verified render binding installed on the live
/// session document, the capture temporary file, the destination staging file
/// and the operation-scoped formatter scratch.  -run is idempotent and is
/// released when MADCLIServeExport returns (or unwinds) and registered on the
/// session document so the request dispatcher's existing exception catch also
/// runs it; both paths reach the idempotent -run exactly once, preserving the
/// session delivery and the original destination.  No @try/@catch/@finally is
/// added to the export body, so it compiles and unwinds on Windows Clang.
@interface MADCLIServeExportCleanup : NSObject
@property (nonatomic, strong, nullable) MADReportExportSource *verifiedSource;
@property (nonatomic, strong, nullable) MADVerifiedRenderBinding *verifiedBinding;
@property (nonatomic, copy, nullable) NSURL *temporaryURL;
@property (nonatomic, copy, nullable) NSURL *stagedURL;
@property (nonatomic, strong, nullable) MADFileSystemOwnedFile *stagedFile;
@property (nonatomic, strong, nullable) id <MADDocumentRenderProtocol> renderDocument;
@property (nonatomic, weak, nullable) MADCLIServeDocument *ownerEntry;
@property (nonatomic, assign) BOOL discardFormatterScratch;
@property (nonatomic, assign) BOOL ran;
- (void)run;
@end

static __unsafe_unretained MADCLIServeExportCleanup *MADCLIServeActiveExportCleanup = nil;

static void MADCLIServeRunActiveExportCleanup(void) {
	[MADCLIServeActiveExportCleanup run];
}

@implementation MADCLIServeExportCleanup
- (void)dealloc {
	// ARC releases this strong local on every normal return from the export
	// body (and on the exception path after the dispatcher catch has run -run);
	// -run is idempotent, so cleanup happens exactly once on every exit without
	// relying on @finally, which the Windows Clang GNUstep ARC frontend can skip.
	[self run];
}

- (void)run {
	if (self.ran) return;
	self.ran = YES;
	MADCLIServeDocument *owner = self.ownerEntry;
	self.ownerEntry = nil;
	if (owner != nil) owner.activeExportCleanup = nil;
	NSURL *temporary = self.temporaryURL;
	self.temporaryURL = nil;
	if (temporary != nil) MADFileSystemRemoveItemAtPath(temporary.path, NULL);
	NSURL *staged = self.stagedURL;
	self.stagedURL = nil;
	MADFileSystemOwnedFile *ownedStaged = self.stagedFile;
	self.stagedFile = nil;
	if (ownedStaged != nil) {
		NSError *cleanupError = nil;
		if (![ownedStaged removeOwnedFileWithError:&cleanupError] && cleanupError != nil) {
			fprintf(stderr, "mad serve: warning: %s\n",
					cleanupError.localizedDescription.UTF8String ?: "the staging file was preserved");
		}
		[ownedStaged close];
		(void)staged;
	}
	MADReportExportSource *source = self.verifiedSource;
	MADVerifiedRenderBinding *binding = self.verifiedBinding;
	self.verifiedSource = nil;
	self.verifiedBinding = nil;
	MADCLIServeCloseVerifiedExport(source, binding);
	if (self.discardFormatterScratch) {
		self.discardFormatterScratch = NO;
		id <MADDocumentRenderProtocol> renderDocument = self.renderDocument;
		if (renderDocument != nil) {
			[renderDocument.reportFormatter discardScratchCaches];
		}
	}
	self.renderDocument = nil;
	if (MADCLIServeActiveExportCleanup == self) MADCLIServeActiveExportCleanup = nil;
}
@end

#if defined(MAD_TEST_HOOKS)
/// Test-only response-boundary observation for MADCLIServeExport cleanup
/// ordering.  When MAD_TEST_SERVE_EXPORT_OBSERVE names a file, each response is
/// appended immediately before it is emitted with the active guard state and
/// whether its owned binding/source/temporary/staged resources are still live.
/// Compiled out of shipping builds.
static void MADCLIServeTestObserveResponse(NSDictionary *response) {
	const char *path = getenv("MAD_TEST_SERVE_EXPORT_OBSERVE");
	if (path == NULL || path[0] == '\0') return;
	FILE *stream = fopen(path, "a");
	if (stream == NULL) return;
	MADCLIServeExportCleanup *cleanup = MADCLIServeActiveExportCleanup;
	NSFileManager *fileManager = [NSFileManager defaultManager];
	BOOL pending = (cleanup != nil && !cleanup.ran);
	BOOL binding = (cleanup != nil && cleanup.verifiedBinding != nil && cleanup.verifiedBinding.isActive);
	BOOL source = (cleanup != nil && cleanup.verifiedSource != nil);
	BOOL temporary = (cleanup != nil && cleanup.temporaryURL != nil &&
					  MADFileSystemPathExists(cleanup.temporaryURL.path, NULL));
	BOOL staged = (cleanup != nil && cleanup.stagedURL != nil &&
				   MADFileSystemPathExists(cleanup.stagedURL.path, NULL));
	id rawID = response[@"id"];
	long long identifier = [rawID isKindOfClass: [NSNumber class]] ? [rawID longLongValue] : -1;
	BOOL ok = [response[@"ok"] isKindOfClass: [NSNumber class]] && [response[@"ok"] boolValue];
	fprintf(stream, "id=%lld ok=%d cleanupPending=%d binding=%d source=%d temp=%d staged=%d\n",
			identifier, ok ? 1 : 0, pending ? 1 : 0, binding ? 1 : 0, source ? 1 : 0,
			temporary ? 1 : 0, staged ? 1 : 0);
	fclose(stream);
}
#endif

static NSMutableArray<NSDictionary *> *MADCLIServeSourceColumns(MADReportExportSource *source, BOOL exactValues) {
	NSMutableArray <NSDictionary *> *columns = [NSMutableArray arrayWithCapacity: source.columnKeys.count];
	for (NSString *key in source.columnKeys) {
		NSString *typeName = exactValues ? [source exactColumnType: key] : [source columnType: key];
		if (typeName == nil) typeName = [source columnType: key];
		NSMutableDictionary *column = [@{
			@"key": key,
			@"name": [source columnName: key] ?: key,
			@"table": [source columnTable: key] ?: [NSNull null],
			@"type": typeName ?: [NSNull null],
		} mutableCopy];
		if (exactValues) column[@"encoding"] = [source columnEncoding: key];
		[columns addObject: [column copy]];
	}
	return columns;
}

static NSMutableArray<NSArray *> *MADCLIServeSourceRows(MADReportExportSource *source,
														  BOOL exactValues,
														  NSError **rowFailureOut) {
	if (rowFailureOut != NULL) *rowFailureOut = nil;
	NSMutableArray <NSArray *> *rows = [NSMutableArray array];
	NSError *rowFailure = nil;
	MADReportRowReader *reader = [source rowReaderFromRow: 0 limit: NSNotFound error: &rowFailure];
	if (reader == nil && rowFailure == nil && source.numberOfRows > 0) {
		rowFailure = MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
			@"The result rows could not be read; refresh the report.", @"read", nil, nil);
	}
	while (rowFailure == nil && reader != nil) {
		@autoreleasepool {
			NSError *rowError = nil;
			NSDictionary <NSString *, id> *row = [reader nextRowWithError: &rowError];
			if (row == nil) {
				if (rowError != nil) rowFailure = rowError;
				break;
			}
			NSMutableArray *values = [NSMutableArray arrayWithCapacity: source.columnKeys.count];
			for (NSString *key in source.columnKeys) {
				if (exactValues) {
					NSError *valueError = nil;
					id exactValue = [source exactJSONValueForValue: row[key] columnKey: key error: &valueError];
					if (valueError != nil || exactValue == nil) {
						rowFailure = valueError ?: MADCLIServeUsageError([NSString stringWithFormat:
							@"The exact node result could not encode column '%@'.", key]);
						break;
					}
					[values addObject: exactValue];
				} else {
					id value = row[key];
					if (value == nil) value = [NSNull null];
					// Legacy node-result is a JSON transport.  Explicitly validate
					// the primitive classes so platforms refuse an unrepresentable
					// value (binary) with a structured error instead of emitting
					// malformed JSON.
					if (![value isKindOfClass: [NSNull class]] &&
						![value isKindOfClass: [NSNumber class]] &&
						![value isKindOfClass: [NSString class]]) {
						rowFailure = MADCLIServeUsageError([NSString stringWithFormat:
							@"The legacy node result cannot encode column '%@'; request exact values.", key]);
						break;
					}
					[values addObject: value];
				}
			}
			if (rowFailure != nil) break;
			[rows addObject: values];
		}
	}
	[reader close];
	if (rowFailureOut != NULL) *rowFailureOut = rowFailure;
	return rows;
}

static void MADCLIServeVerifiedNodeResult(MADCLIServeDocument *entry,
										  NSDictionary *params,
										  RptqQuery *query,
										  BOOL exactValues,
										  id requestID) {
	id <MADDocumentDataProtocol> document = entry.document.document;
	MADVerifiedResultDelivery *delivery = entry.verifiedDelivery;
	if (delivery == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
			MADCLIVerifiedDetailText(entry.verifiedDeliveryError));
		return;
	}
	if (!MADCLIServeValidateVerifiedRequestParameters(entry, delivery, params, requestID)) return;
	NSError *verifiedError = nil;
	BOOL rootNode = query.rootOfDocument != nil || query == MADCLIServeReportQuery(document);
	NSString *queryIdentifier = rootNode ? @"0"
		: [NSString stringWithFormat: @"%lld", (long long)query.identifier];
	RptqQuery *exportQuery = rootNode ? nil : query;
	if (![delivery hasEntryForQueryIdentifier: queryIdentifier]) {
		MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
			@"The requested result is not part of the verified publication.");
		return;
	}
	BOOL summary = [params[@"summary"] isKindOfClass: [NSNumber class]] &&
		[params[@"summary"] boolValue];
	if (summary) {
		MADVerifiedResultView *view = [delivery structureViewForQueryIdentifier: queryIdentifier
																	 freshContent: NO
																			error: &verifiedError];
		if (!view.structurallyAvailable || view.failureError != nil || view.cancelled) {
			MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
				MADCLIVerifiedDetailText(view.failureError ?: verifiedError));
			return;
		}
		MADReportExportSource *source = [delivery newPresentationSourceForQueryIdentifier: queryIdentifier
																				 document: document
																					query: exportQuery
																			structureView: view
																					error: &verifiedError];
		if (source == nil) {
			MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
				MADCLIVerifiedDetailText(verifiedError));
			return;
		}
		NSMutableArray <NSDictionary *> *columns = MADCLIServeSourceColumns(source, exactValues);
		NSUInteger rowCount = source.numberOfRows;
		NSError *revalidateError = nil;
		BOOL current = [delivery revalidateView: view error: &revalidateError];
		MADCLIServeCloseVerifiedSource(source);
		if (!current) {
			MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
				MADCLIVerifiedDetailText(revalidateError));
			return;
		}
		NSMutableDictionary *resultObject = [@{
			@"query": @(query.identifier),
			@"name": query.name ?: @"",
			@"rowCount": @(rowCount),
			@"columns": columns,
			@"rows": @[],
			@"generation": view.generation.length > 0 ? view.generation : [NSNull null],
			@"publishedAt": view.publishedAt.length > 0 ? view.publishedAt : [NSNull null],
			@"verification": MADCLIVerificationObjectForView(view, NO),
		} mutableCopy];
		if (exactValues) resultObject[@"valueEncoding"] = @"exact";
		MADCLIServeWriteResult(requestID, [resultObject copy]);
		return;
	}
	MADVerifiedResultView *view = [delivery consumeViewForQueryIdentifier: queryIdentifier
															   freshContent: YES
																	  error: &verifiedError];
	if (!view.mayConsumeRows || view.failureError != nil || view.cancelled) {
		MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
			MADCLIVerifiedDetailText(view.failureError ?: verifiedError));
		return;
	}
	MADReportExportSource *source = [delivery newExportSourceForQueryIdentifier: queryIdentifier
																	 document: document
																		query: exportQuery
																  consumeView: view
																		error: &verifiedError];
	if (source == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
			MADCLIVerifiedDetailText(verifiedError));
		return;
	}
	NSMutableArray <NSDictionary *> *columns = MADCLIServeSourceColumns(source, exactValues);
	NSUInteger rowCount = source.numberOfRows;
	NSError *rowFailure = nil;
	NSMutableArray <NSArray *> *rows = MADCLIServeSourceRows(source, exactValues, &rowFailure);
	if (rowFailure != nil) {
		MADCLIServeCloseVerifiedSource(source);
		MADCLIServeWriteError(requestID, MADCLIExitQueryFailed, MADCLIDescriptionForError(rowFailure));
		return;
	}
	NSError *revalidateError = nil;
	BOOL current = [delivery revalidateView: view error: &revalidateError];
	MADCLIServeCloseVerifiedSource(source);
	if (!current) {
		MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
			MADCLIVerifiedDetailText(revalidateError));
		return;
	}
	NSMutableDictionary *resultObject = [@{
		@"query": @(query.identifier),
		@"name": query.name ?: @"",
		@"rowCount": @(rowCount),
		@"columns": columns,
		@"rows": rows,
		@"generation": view.generation.length > 0 ? view.generation : [NSNull null],
		@"publishedAt": view.publishedAt.length > 0 ? view.publishedAt : [NSNull null],
		@"verification": MADCLIVerificationObjectForView(view, YES),
	} mutableCopy];
	if (exactValues) resultObject[@"valueEncoding"] = @"exact";
	MADCLIServeWriteResult(requestID, [resultObject copy]);
}

static void MADCLIServeNodeResult(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	id <MADDocumentDataProtocol> document = entry.document.document;
	NSError *error = nil;
	BOOL exactValues = NO;
	NSError *exactParamError = nil;
	if (!MADCLIServeExactValuesParam(params, &exactValues, &exactParamError)) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(exactParamError));
		return;
	}
	RptqQuery *query = MADCLIServeResolveLayoutQuery(document, params, &error);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}
	NSError *currentError = nil;
	if (!MADCLIServeResultIsCurrent(entry, &currentError)) {
		MADCLIServeWriteError(requestID, MADCLIExitQueryFailed, MADCLIDescriptionForError(currentError));
		return;
	}
	if (entry.verifiedDelivery != nil || entry.verifiedDeliveryError != nil) {
		MADCLIServeVerifiedNodeResult(entry, params, query, exactValues, requestID);
		return;
	}
	NSDictionary *manifest = nil;
	if (!MADCLIServeLoadPublicationIfNeeded(entry, params, &manifest, &error)) {
		MADCLIServeWriteError(requestID, MADCLIExitQueryFailed, MADCLIDescriptionForError(error));
		return;
	}
	NSError *nodeError = nil;
	if (!MADCLIServeInstallNodeGeneration(entry, query, document.activeDocumentModel, manifest, &nodeError)) {
		MADCLIServeWriteError(requestID, MADCLIExitQueryFailed, MADCLIDescriptionForError(nodeError));
		return;
	}
	if (!MADCLIServeResultIsCurrent(entry, &error)) {
		MADCLIServeWriteError(requestID, MADCLIExitQueryFailed, MADCLIDescriptionForError(error));
		return;
	}

	BOOL rootNode = query.rootOfDocument != nil || query == MADCLIServeReportQuery(document);
	MADDataResult *resultForQuery = rootNode ? document.currentResult : document.nodeResults[@(query.identifier)];
	id publishedAt = [NSNull null];
	NSError *verificationError = nil;
	NSString *verificationStructure = MADCLIServeVerificationStructureForResult(entry, document,
		resultForQuery, &publishedAt, &verificationError);
	if (verificationStructure == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
			MADCLIDescriptionForError(verificationError ?: MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
				@"The requested result is not a verified generation of this document; refresh the report before reading it.",
				@"result", nil, nil)));
		return;
	}

	MADReportExportSource *source = [MADReportExportSource sourceWithDocument: document query: query error: &error];
	if (source == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitQueryFailed, MADCLIDescriptionForError(error));
		return;
	}

	NSMutableArray <NSDictionary *> *columns = [NSMutableArray arrayWithCapacity: source.columnKeys.count];
	for (NSString *key in source.columnKeys) {
		NSString *typeName = exactValues ? [source exactColumnType: key] : [source columnType: key];
		if (typeName == nil) typeName = [source columnType: key];
		NSMutableDictionary *column = [@{
			@"key": key,
			@"name": [source columnName: key] ?: key,
			@"table": [source columnTable: key] ?: [NSNull null],
			@"type": typeName ?: [NSNull null],
		} mutableCopy];
		if (exactValues) column[@"encoding"] = [source columnEncoding: key];
		[columns addObject: [column copy]];
	}

	NSMutableArray <NSArray *> *rows = [NSMutableArray array];
	BOOL summary = [params[@"summary"] isKindOfClass: [NSNumber class]] &&
		[params[@"summary"] boolValue];
	if (!summary) {
		NSError *rowFailure = nil;
		MADReportRowReader *reader = [source rowReaderFromRow: 0 limit: NSNotFound error: &rowFailure];
		if (reader == nil && rowFailure == nil && source.numberOfRows > 0) {
			rowFailure = MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
				@"The result rows could not be read; refresh the report.", @"read", nil, nil);
		}
		while (rowFailure == nil && reader != nil) {
			@autoreleasepool {
				NSError *rowError = nil;
				NSDictionary <NSString *, id> *row = [reader nextRowWithError: &rowError];
				if (row == nil) {
					if (rowError != nil) rowFailure = rowError;
					break;
				}
				NSMutableArray *values = [NSMutableArray arrayWithCapacity: source.columnKeys.count];
				for (NSString *key in source.columnKeys) {
					if (exactValues) {
						NSError *valueError = nil;
						id exactValue = [source exactJSONValueForValue: row[key] columnKey: key error: &valueError];
						if (valueError != nil || exactValue == nil) {
							rowFailure = valueError ?: MADCLIServeUsageError([NSString stringWithFormat:
								@"The exact node result could not encode column '%@'.", key]);
							break;
						}
						[values addObject: exactValue];
					} else {
						id value = row[key];
						if (value == nil) value = [NSNull null];
						// Legacy node-result is a JSON transport.  Explicitly validate
						// the primitive classes so platforms refuse an unrepresentable
						// value (binary) with a structured error instead of emitting
						// malformed JSON.
						if (![value isKindOfClass: [NSNull class]] &&
							![value isKindOfClass: [NSNumber class]] &&
							![value isKindOfClass: [NSString class]]) {
							rowFailure = MADCLIServeUsageError([NSString stringWithFormat:
								@"The legacy node result cannot encode column '%@'; request exact values.", key]);
							break;
						}
						[values addObject: value];
					}
				}
				if (rowFailure != nil) break;
				[rows addObject: values];
			}
		}
		[reader close];
		if (rowFailure != nil) {
			MADCLIServeWriteError(requestID, MADCLIExitQueryFailed, MADCLIDescriptionForError(rowFailure));
			return;
		}
	}

	NSMutableDictionary *resultObject = [@{
		@"query": @(query.identifier),
		@"name": query.name ?: @"",
		@"rowCount": @(source.numberOfRows),
		@"columns": columns,
		@"rows": rows,
		@"generation": resultForQuery.identifier ?: [NSNull null],
		@"publishedAt": publishedAt,
		@"verification": MADCLIVerificationObject(verificationStructure, !summary),
	} mutableCopy];
	if (exactValues) resultObject[@"valueEncoding"] = @"exact";
	MADCLIServeWriteResult(requestID, [resultObject copy]);
}

/// Reads the optional reviewed generation.  An omitted key keeps ordinary export
/// semantics; a supplied value must be a non-empty string.  JSON null, numbers,
/// booleans, arrays and objects are refused rather than silently treated as an
/// ordinary export.
static BOOL MADCLIServeReviewedGeneration(NSDictionary *params, NSString **out, NSError **error) {
	if (out != NULL) *out = nil;
	id raw = params[@"generation"];
	if (raw == nil) return YES;
	if (![raw isKindOfClass: [NSString class]]) {
		if (error) *error = MADCLIServeUsageError(@"generation must be a string.");
		return NO;
	}
	NSString *value = (NSString *)raw;
	NSString *trimmed = [value stringByTrimmingCharactersInSet:
		[NSCharacterSet whitespaceAndNewlineCharacterSet]];
	if (trimmed.length == 0) {
		if (error) *error = MADCLIServeUsageError(@"generation must not be empty.");
		return NO;
	}
	if (out != NULL) *out = value;
	return YES;
}

/// Publishes a fully written export beside its destination.  The exporter never
/// writes the destination directly, so a failure leaves an existing file intact.
static BOOL MADCLIServePublishExportFile(MADFileSystemOwnedFile *staged, NSURL *destination, NSError **error) {
#if defined(MAD_TEST_HOOKS)
	if (MADCLIServeExportTestFailOnce(@"publish")) {
		if (error) *error = MADCLIServeUsageError(@"export: injected finalization failure.");
		return NO;
	}
#endif
	if ([staged publishReplacingPath:destination.path error:NULL]) return YES;
	if (error) *error = MADCLIServeUsageError(
		[NSString stringWithFormat: @"export: cannot replace %@.", destination.path]);
	return NO;
}

static void MADCLIServeExport(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	id <MADDocumentDataProtocol> document = entry.document.document;
	NSError *error = nil;
	NSString *requestedGeneration = nil;
	if (!MADCLIServeReviewedGeneration(params, &requestedGeneration, &error)) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}

	RptqQuery *query = MADCLIServeResolveLayoutQuery(document, params, &error);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}
	BOOL rootNode = query.rootOfDocument != nil || query == MADCLIServeReportQuery(document);

	// Validate the format and the output destination before loading a reviewed
	// generation or installing a retained result.  A malformed request must not
	// touch the document's result state, and a destination that cannot be written
	// must fail before the export runs.
	NSString *format = MADCLIServeStringParam(params, @"format", &error);
	if (format == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}
	format = format.lowercaseString;

	Class <MADReportExporting> exporterClass = [MADReportExporterRegistry exporterClassForFormat: format];
	if (exporterClass == Nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage,
			[NSString stringWithFormat: @"--format %@ is not a format this build has; it has %@.",
				format, [[MADReportExporterRegistry registeredFormatNames] componentsJoinedByString: @", "]]);
		return;
	}
	if (![exporterClass isAvailable]) {
		MADCLIServeWriteError(requestID, MADCLIExitExportFailed,
			[NSString stringWithFormat: @"--format %@ is not available in this build: %@",
				format, [exporterClass unavailableReason] ?: @"no reason given"]);
		return;
	}
	BOOL exactValues = NO;
	NSError *exactParamError = nil;
	if (!MADCLIServeExactValuesParam(params, &exactValues, &exactParamError)) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(exactParamError));
		return;
	}
	if (exactValues &&
		(![exporterClass respondsToSelector: @selector(supportsExactValues)] ||
		 ![exporterClass supportsExactValues])) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage,
			[NSString stringWithFormat: @"exact needs an exporter that produces exact typed values; --format %@ cannot.", format]);
		return;
	}

	// The exporter writes to a URL or to standard output.  Standard output is the
	// protocol channel here, so a run without a path writes to a private temporary
	// file and the bytes are returned in `data` -- still the exporter's own bytes,
	// identical to `mad export --format <format>`.  A file destination is never
	// opened by the exporter: it writes a sibling staging file that replaces the
	// destination only after the export succeeds, so a failure preserves the file.
	// A format whose exporter requires a path (PDF) cannot be captured inline.
	id rawPath = params[@"path"];
	if (rawPath != nil && ![rawPath isKindOfClass: [NSString class]]) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"export path must be a string.");
		return;
	}
	NSString *path = (NSString *)rawPath;
	NSURL *outURL = nil;
	NSURL *temporaryURL = nil;
	NSURL *stagedURL = nil;
	MADFileSystemOwnedFile *stagedFile = nil;
	NSURL *destinationURL = nil;
	BOOL capture = path.length == 0;
	if (capture && [exporterClass requiresOutputPath]) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage,
			[NSString stringWithFormat: @"--format %@ needs a path; it cannot be returned inline.", format]);
		return;
	}
	if (!capture) {
		destinationURL = [NSURL fileURLWithPath: MADCLIResolveArgumentPath(path)];
		// The serve surface writes through the same exporters; a destination that
		// is the document (or a hard link, a directory, or under a blocked parent)
		// is refused before it can destroy the publication's source.
		NSError *preflightError = nil;
		if (!MADCLIPreflightExportDestination(destinationURL, entry.sourceURL, &preflightError)) {
			MADCLIServeWriteError(requestID, MADCLIExitUsage,
				[NSString stringWithFormat: @"export: %@", MADCLIDescriptionForError(preflightError)]);
			return;
		}
	}

	// A stale working definition is refused before any publication, reviewed
	// generation or staging object is created; checking after installation would
	// mutate session result state or leave owned staging for a request that
	// cannot succeed.
	NSError *currentError = nil;
	if (!MADCLIServeResultIsCurrent(entry, &currentError)) {
		MADCLIServeWriteError(requestID, MADCLIExitQueryFailed, MADCLIDescriptionForError(currentError));
		return;
	}
	if (!capture) {
		NSURL *destinationDirectory = [destinationURL URLByDeletingLastPathComponent];
		stagedFile = MADPublicationReserveExportStagingFileInDirectory(destinationDirectory, NULL);
		if (stagedFile == nil) {
			MADCLIServeWriteError(requestID, MADCLIExitUsage,
				[NSString stringWithFormat: @"export: the staging file for %@ could not be created.",
					destinationURL.path]);
			return;
		}
		stagedURL = [NSURL fileURLWithPath:stagedFile.path isDirectory:NO];
		outURL = stagedURL;
	}

	NSDictionary *exportManifest = nil;
	NSError *cacheError = nil;
	MADVerifiedResultDelivery *verifiedDelivery = nil;
	MADVerifiedResultView *verifiedConsumeView = nil;
	MADVerifiedRenderBinding *verifiedRenderBinding = nil;
	MADReportExportSource *verifiedSource = nil;
	BOOL verifiedPath = NO;
	MADCLIServeExportCleanup *exportCleanup = [[MADCLIServeExportCleanup alloc] init];
	MADCLIServeActiveExportCleanup = exportCleanup;
	exportCleanup.ownerEntry = entry;
	entry.activeExportCleanup = exportCleanup;
	exportCleanup.stagedURL = stagedURL;
	exportCleanup.stagedFile = stagedFile;
	exportCleanup.temporaryURL = temporaryURL;
	if ([document conformsToProtocol: @protocol(MADDocumentRenderProtocol)]) {
		exportCleanup.renderDocument = (id <MADDocumentRenderProtocol>)document;
	}
	if (entry.verifiedDelivery != nil || entry.verifiedDeliveryError != nil) {
		verifiedDelivery = entry.verifiedDelivery;
		if (verifiedDelivery == nil) {
			MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
				MADCLIVerifiedDetailText(entry.verifiedDeliveryError));
			return;
		}
		if (!MADCLIServeValidateVerifiedRequestParameters(entry, verifiedDelivery, params, requestID)) return;
		verifiedPath = YES;
		NSError *verifiedError = nil;
		NSString *queryIdentifier = rootNode ? @"0"
			: [NSString stringWithFormat: @"%lld", (long long)query.identifier];
		RptqQuery *verifiedExportQuery = rootNode ? nil : query;
		if (![verifiedDelivery hasEntryForQueryIdentifier: queryIdentifier]) {
			MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
				@"The requested result is not part of the verified publication.");
			return;
		}
		if (requestedGeneration != nil &&
			![verifiedDelivery validateRequestedGeneration: requestedGeneration
										 forQueryIdentifier: queryIdentifier error: &verifiedError]) {
			MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
				MADCLIVerifiedDetailText(verifiedError));
			return;
		}
		BOOL supportsVerifiedData = [exporterClass respondsToSelector: @selector(supportsVerifiedDataExport)] &&
			[exporterClass supportsVerifiedDataExport];
		BOOL supportsVerifiedRender = MADVerifiedRenderingSupportsExporterClass(exporterClass);
		if (!supportsVerifiedData && !supportsVerifiedRender) {
			MADCLIServeWriteError(requestID, MADCLIExitExportFailed,
				[NSString stringWithFormat:
					@"export: verified delivery supports data and rendered report formats only; --format %@ is unavailable.", format]);
			return;
		}
		if (supportsVerifiedData) {
			verifiedConsumeView = [verifiedDelivery consumeViewForQueryIdentifier: queryIdentifier
																	freshContent: YES error: &verifiedError];
			if (!verifiedConsumeView.mayConsumeRows || verifiedConsumeView.failureError != nil ||
				verifiedConsumeView.cancelled) {
				MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
					MADCLIVerifiedDetailText(verifiedConsumeView.failureError ?: verifiedError));
				return;
			}
			verifiedSource = [verifiedDelivery newExportSourceForQueryIdentifier: queryIdentifier
																		document: document
																		   query: verifiedExportQuery
																	 consumeView: verifiedConsumeView
																		   error: &verifiedError];
			exportCleanup.verifiedSource = verifiedSource;
			if (verifiedSource == nil) {
				MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
					MADCLIVerifiedDetailText(verifiedError));
				return;
			}
		} else {
			verifiedRenderBinding = [verifiedDelivery newRenderBindingForQueryIdentifier: queryIdentifier
																			   document: document
																				  query: verifiedExportQuery
																				  error: &verifiedError];
			exportCleanup.verifiedBinding = verifiedRenderBinding;
			if (verifiedRenderBinding == nil) {
				MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
					MADCLIVerifiedDetailText(verifiedError));
				return;
			}
			verifiedConsumeView = verifiedRenderBinding.consumeView;
#if defined(MAD_TEST_HOOKS)
			MADCLIServeExportTestInjectException(@"after_install");
#endif
		}
	} else if (requestedGeneration != nil) {
		// A reviewed generation is exported as reviewed.  A session that already
		// selected and pinned this exact generation keeps it across a later
		// publication with another parameter binding; otherwise selection,
		// verification and pinning happen under the shared lock.
		MADDataResult *inMemoryReviewed = rootNode
			? document.currentResult : document.nodeResults[@(query.identifier)];
		if ([inMemoryReviewed.identifier isEqualToString: requestedGeneration]) {
			NSDictionary<NSString *, id> *reviewedRawValues = nil;
			NSDictionary<NSString *, id> *reviewedNormalizedValues = nil;
			NSArray<MADQLParameterDeclaration *> *reviewedDeclarations = nil;
			NSError *reviewedParameterError = nil;
			if (!MADCLIServeResolveParameterValues(entry, params, YES, &reviewedRawValues,
												   &reviewedNormalizedValues, &reviewedDeclarations,
												   &reviewedParameterError)) {
				MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
					MADCLIDescriptionForError(reviewedParameterError));
				return;
			}
			if (entry.normalizedParameterValues != nil &&
				![reviewedNormalizedValues isEqualToDictionary: entry.normalizedParameterValues]) {
				NSError *mismatch = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
					@"The reviewed generation was produced with different parameter values.",
					@"export", nil, nil);
				MADCLIServeWriteError(requestID, MADCLIExitQueryFailed, MADCLIDescriptionForError(mismatch));
				return;
			}
			NSURL *cacheDirectory = document.urlDataTableCache.URLByDeletingLastPathComponent;
			__block NSError *pinError = nil;
			__block BOOL pinned = NO;
			if (cacheDirectory != nil) {
				pinned = MADPublicationWithLock(cacheDirectory, -1, &pinError, ^BOOL(NSError **lockError) {
					MADCLIServeSyncProtectedGenerationsLocked(entry, YES);
					return entry.pinnedGenerations[requestedGeneration] != nil;
				});
			}
			NSArray<NSURL *> *files = @[
				inMemoryReviewed.rowDatabaseURL ?: [NSNull null],
				inMemoryReviewed.columnMapURL ?: [NSNull null],
			];
			BOOL filesPresent = YES;
			for (NSURL *fileURL in files) {
				if (![fileURL isKindOfClass: [NSURL class]]) continue;
				BOOL isDirectory = NO;
				if (!MADFileSystemPathExists(fileURL.path, &isDirectory) || isDirectory) {
					filesPresent = NO;
					break;
				}
			}
			if (!pinned || !filesPresent) {
				NSError *failure = pinError ?: MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
					@"The reviewed generation is no longer available.", @"export", nil, nil);
				MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
					MADCLIDescriptionForError(failure));
				return;
			}
			NSDictionary *storedManifest = entry.loadedManifest;
			if (storedManifest != nil) {
				NSString *matchedToken = rootNode
					? storedManifest[@"generation"]
					: storedManifest[@"nodes"][@(query.identifier).stringValue][@"generation"];
				if ([matchedToken isEqualToString: requestedGeneration]) {
					NSError *manifestError = nil;
					if (!MADPublicationVerifyGeneration(storedManifest, document, requestedGeneration,
														reviewedRawValues, &manifestError)) {
						MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
							MADCLIDescriptionForError(manifestError));
						return;
					}
					MADCLIServeMarkGenerationVerified(entry, requestedGeneration, storedManifest);
					exportManifest = storedManifest;
				}
			}
		} else if (entry.sessionCacheURL != nil) {
			MADDataResult *reviewed = rootNode
				? document.currentResult : document.nodeResults[@(query.identifier)];
			if (![reviewed.identifier isEqualToString: requestedGeneration]) {
				NSError *missingError = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
					@"The reviewed generation is no longer available.", @"export", nil, nil);
				MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
					MADCLIDescriptionForError(missingError));
				return;
			}
			MADCLIServeSyncProtectedGenerations(entry);
		} else if (entry.loadedManifest != nil &&
				   [MADPublicationManifestGenerationTokens(entry.loadedManifest) containsObject: requestedGeneration]) {
			// A generation from the manifest this session already reviewed and
			// pinned remains selectable after a newer publication replaces the
			// on-disk receipt.  Verify, pin and install it from that retained
			// manifest; never substitute the newer publication's generation.
			NSDictionary<NSString *, id> *rawParameterValues = nil;
			NSDictionary<NSString *, id> *normalizedParameterValues = nil;
			NSArray<MADQLParameterDeclaration *> *parameterDeclarations = nil;
			NSError *parameterError = nil;
			if (!MADCLIServeResolveParameterValues(entry, params, YES, &rawParameterValues,
												   &normalizedParameterValues, &parameterDeclarations, &parameterError)) {
				MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
					MADCLIDescriptionForError(parameterError));
				return;
			}
			if (entry.normalizedParameterValues != nil &&
				![normalizedParameterValues isEqualToDictionary: entry.normalizedParameterValues]) {
				NSError *mismatch = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
					@"The reviewed generation was produced with different parameter values.",
					@"export", nil, nil);
				MADCLIServeWriteError(requestID, MADCLIExitQueryFailed, MADCLIDescriptionForError(mismatch));
				return;
			}
			NSURL *cacheDirectory = document.urlDataTableCache.URLByDeletingLastPathComponent;
			__block NSDictionary *selectedManifest = nil;
			__block NSError *selectionError = nil;
			NSDictionary *reviewedManifest = entry.loadedManifest;
			BOOL selected = MADPublicationWithLock(cacheDirectory, -1, &cacheError, ^BOOL(NSError **lockError) {
				if (!MADCLIVerifyGenerationWithParameters(reviewedManifest, document, requestedGeneration,
														  rawParameterValues, lockError)) {
					selectionError = lockError != nil ? *lockError : nil;
					return NO;
				}
				int64_t tokenQuery = MADCLIQueryIdentifierForGeneration(reviewedManifest, requestedGeneration);
				int64_t expectedQuery = rootNode ? 0 : query.identifier;
				if (tokenQuery != expectedQuery) {
					selectionError = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
						@"The reviewed generation belongs to a different query; refresh and review this node again.",
						@"export", nil, nil);
					if (lockError) *lockError = selectionError;
					return NO;
				}
				entry.manifestGenerationTokens = MADCLIManifestGenerationTokens(reviewedManifest);
				MADCLIServeSyncProtectedGenerationsLocked(entry, YES);
				if (!MADCLIInstallGeneration(document, reviewedManifest, requestedGeneration, lockError)) {
					selectionError = lockError != nil ? *lockError : nil;
					return NO;
				}
				MADCLIServeMarkGenerationVerified(entry, requestedGeneration, reviewedManifest);
				MADCLIServeSyncProtectedGenerationsLocked(entry, YES);
				selectedManifest = reviewedManifest;
				return YES;
			});
			if (!selected) {
				NSError *failure = selectionError ?: cacheError ?:
					MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
						@"The reviewed generation is no longer available.", @"export", nil, nil);
				MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
					MADCLIDescriptionForError(failure));
				return;
			}
			MADCLIServeAdoptParameterValues(entry, rawParameterValues, normalizedParameterValues, parameterDeclarations);
			MADDataResult *reviewed = rootNode ? document.currentResult : document.nodeResults[@(query.identifier)];
			if (![reviewed.identifier isEqualToString: requestedGeneration]) {
				MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
					@"The reviewed generation could not be installed for this query.");
				return;
			}
			exportManifest = selectedManifest;
		} else {
			NSDictionary<NSString *, id> *rawParameterValues = nil;
			NSDictionary<NSString *, id> *normalizedParameterValues = nil;
			NSArray<MADQLParameterDeclaration *> *parameterDeclarations = nil;
			NSError *parameterError = nil;
			if (!MADCLIServeResolveParameterValues(entry, params, YES, &rawParameterValues,
												   &normalizedParameterValues, &parameterDeclarations, &parameterError)) {
				MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
					MADCLIDescriptionForError(parameterError));
				return;
			}
			NSURL *cacheDirectory = document.urlDataTableCache.URLByDeletingLastPathComponent;
			__block NSDictionary *selectedManifest = nil;
			__block NSError *selectionError = nil;
			BOOL selected = MADPublicationWithLock(cacheDirectory, -1, &cacheError, ^BOOL(NSError **lockError) {
				NSDictionary *manifest = nil;
				MADCLIReceiptState state = MADCLIReadReceiptWithParameters(document, rawParameterValues, &manifest, lockError);
				if (state == MADCLIReceiptStateInvalid) {
					selectionError = lockError != nil ? *lockError : nil;
					return NO;
				}
				if (state != MADCLIReceiptStateValid) {
					selectionError = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
						@"The reviewed generation is no longer available.", @"export", nil, nil);
					if (lockError) *lockError = selectionError;
					return NO;
				}
				if (!MADCLIVerifyGenerationWithParameters(manifest, document, requestedGeneration,
														  rawParameterValues, lockError)) {
					selectionError = lockError != nil ? *lockError : nil;
					return NO;
				}
				int64_t tokenQuery = MADCLIQueryIdentifierForGeneration(manifest, requestedGeneration);
				int64_t expectedQuery = rootNode ? 0 : query.identifier;
				if (tokenQuery != expectedQuery) {
					selectionError = MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
						@"The reviewed generation belongs to a different query; refresh and review this node again.",
						@"export", nil, nil);
					if (lockError) *lockError = selectionError;
					return NO;
				}
				entry.manifestGenerationTokens = MADCLIManifestGenerationTokens(manifest);
				MADCLIServeSyncProtectedGenerationsLocked(entry, YES);
				if (!MADCLIInstallGeneration(document, manifest, requestedGeneration, lockError)) {
					selectionError = lockError != nil ? *lockError : nil;
					return NO;
				}
				MADCLIServeMarkGenerationVerified(entry, requestedGeneration, manifest);
				MADCLIServeSyncProtectedGenerationsLocked(entry, YES);
				selectedManifest = manifest;
				return YES;
			});
			if (!selected) {
				NSError *failure = selectionError ?: cacheError ?:
					MADQLErrorMake(MADQLErrorInput, @"E_GENERATION",
						@"The reviewed generation is no longer available.", @"export", nil, nil);
				MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
					MADCLIDescriptionForError(failure));
				return;
			}
			entry.loadedManifest = selectedManifest;
			MADCLIServeAdoptParameterValues(entry, rawParameterValues, normalizedParameterValues, parameterDeclarations);
			MADDataResult *reviewed = rootNode ? document.currentResult : document.nodeResults[@(query.identifier)];
			if (![reviewed.identifier isEqualToString: requestedGeneration]) {
				MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
					@"The reviewed generation could not be installed for this query.");
				return;
			}
			exportManifest = selectedManifest;
		}
	} else {
		if (!MADCLIServeLoadPublicationIfNeeded(entry, params, &exportManifest, &cacheError)) {

			MADCLIServeWriteError(requestID, MADCLIExitQueryFailed, MADCLIDescriptionForError(cacheError));
			return;
		}
		NSError *nodeError = nil;
		if (!MADCLIServeInstallNodeGeneration(entry, query, document.activeDocumentModel, exportManifest, &nodeError)) {
			MADCLIServeWriteError(requestID, MADCLIExitQueryFailed, MADCLIDescriptionForError(nodeError));
			return;
		}
	}
	if (!MADCLIServeResultIsCurrent(entry, &cacheError)) {
		MADCLIServeWriteError(requestID, MADCLIExitQueryFailed, MADCLIDescriptionForError(cacheError));
		return;
	}
	if (capture) {
		temporaryURL = [MADURLFactory newURLForTemporaryFileWithPurpose:@"serve"
															  identifier:NSUUID.UUID.UUIDString
														   pathExtension:nil];
		exportCleanup.temporaryURL = temporaryURL;
		outURL = temporaryURL;
	} else if (destinationURL != nil) {
		NSError *directoryError = nil;
		if (!MADFileSystemCreateDirectoryAtPath([(destinationURL) URLByDeletingLastPathComponent].path, YES, nil, &directoryError)) {
			MADCLIServeWriteError(requestID, MADCLIExitUsage,
				[NSString stringWithFormat: @"export: cannot create %@: %@",
					destinationURL.URLByDeletingLastPathComponent.path, directoryError.localizedDescription]);
			return;
		}
	}

	if (exportCleanup.stagedFile != nil) {
		// Exporters replace the reserved staging pathname through their own
		// rename; retain identity for failure cleanup, not an open handle.
		[exportCleanup.stagedFile releaseHandlePreservingOwnership];
	}
	BOOL deterministic = [params[@"deterministic"] isKindOfClass: [NSNumber class]] && [params[@"deterministic"] boolValue];
	id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
	MADReportExportOptions exportOptions = deterministic ? MADReportExportOptionsDeterministic : MADReportExportOptionsNone;
	if (exactValues) exportOptions |= MADReportExportOptionsExactValues;
	BOOL ok = NO;
	exportCleanup.discardFormatterScratch = YES;
	if (verifiedPath) {
		if (verifiedSource != nil &&
			[exporter respondsToSelector: @selector(exportDocument:query:exportSource:toURL:options:error:)]) {
			ok = [exporter exportDocument: document
									query: rootNode ? nil : query
							 exportSource: verifiedSource
									toURL: outURL
								  options: exportOptions
									error: &error];
		} else if ([exporter respondsToSelector: @selector(exportDocument:query:toURL:options:error:)]) {
			ok = [exporter exportDocument: document
									query: rootNode ? nil : query
									toURL: outURL
								  options: exportOptions
									error: &error];
		} else if (!rootNode) {
			MADCLIServeWriteStructuredError(requestID, MADCLIExitUsage, MADReportExportReasonNodeUnsupported,
				[NSString stringWithFormat: @"--format %@ cannot export a specific node.", format]);
			return;
		} else if ([exporter respondsToSelector: @selector(exportDocument:toURL:options:error:)]) {
			ok = [exporter exportDocument: document toURL: outURL options: exportOptions error: &error];
		} else {
			error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
				@"This exporter cannot consume a verified result.", @"export", nil, nil);
			ok = NO;
		}
	} else if ([exporter respondsToSelector: @selector(exportDocument:query:toURL:options:error:)]) {
		ok = [exporter exportDocument: document query: query toURL: outURL options: exportOptions error: &error];
	} else if (!rootNode) {
		// A format that has not learned to render a specific node must not silently
		// render the root for a non-root query.
		MADCLIServeWriteStructuredError(requestID, MADCLIExitUsage, MADReportExportReasonNodeUnsupported,
			[NSString stringWithFormat: @"--format %@ cannot export a specific node.", format]);
		return;
	} else {
		ok = [exporter exportDocument: document toURL: outURL options: exportOptions error: &error];
	}
	if (ok && stagedURL != nil) {
		// The exporter replaced the reserved staging object with the complete
		// output.  Release the reservation handle and adopt the produced regular
		// file immediately, so cancellation, stale-generation and revalidation
		// failures below clean up the produced staging object by ownership.
		[exportCleanup.stagedFile close];
		exportCleanup.stagedFile = nil;
		NSError *adoptError = nil;
		MADFileSystemOwnedFile *produced = [MADFileSystemOwnedFile openExistingRegularFileAtPath:stagedURL.path
																						 error:&adoptError];
		if (produced == nil) {
			exportCleanup.stagedURL = nil;
			MADCLIServeWriteError(requestID, MADCLIExitExportFailed,
				adoptError.localizedDescription ?: @"export: the staged output could not be verified.");
			return;
		}
		exportCleanup.stagedFile = produced;
	}
#if defined(MAD_TEST_HOOKS)
	MADCLIServeExportTestInjectException(@"during_output");
#endif
	NSError *formatterError = nil;
	if ([document conformsToProtocol: @protocol(MADDocumentRenderProtocol)]) {
		MADReportFormatter *formatter = ((id <MADDocumentRenderProtocol>)document).reportFormatter;
		formatterError = formatter.renderError;
	}
	if (!ok) {
		if (error == nil && formatterError != nil) error = formatterError;
		if (error == nil && [document respondsToSelector: @selector(verifiedRenderFailure)]) {
			error = [(id <MADVerifiedRenderHostInspection>)document verifiedRenderFailure];
		}
		if (error == nil && verifiedRenderBinding.failureError != nil) error = verifiedRenderBinding.failureError;
		NSString *message = verifiedPath && error != nil
			? MADCLIVerifiedDetailText(error) : MADCLIDescriptionForError(error);
		id reason = (!verifiedPath && error != nil) ? error.userInfo[MADReportExportReasonErrorKey] : nil;
		if ([reason isKindOfClass: [NSString class]] && ((NSString *)reason).length > 0) {
			MADCLIServeWriteStructuredError(requestID, MADCLIExitExportFailed, reason, message);
		} else if (verifiedPath && verifiedRenderBinding != nil && error != nil &&
				   (MADCLIVerifiedErrorIsIntegrityFailure(error) || MADCLIVerifiedErrorIsCancellation(error))) {
			MADCLIServeWriteError(requestID, MADCLIExitQueryFailed, message);
		} else {
			MADCLIServeWriteError(requestID, MADCLIExitExportFailed, message);
		}
		return;
	}

	id exportedGeneration = [NSNull null];
	if (verifiedPath) {
		exportedGeneration = verifiedConsumeView.generation.length > 0
			? verifiedConsumeView.generation : (id)[NSNull null];
	} else {
		MADDataResult *exportedResult = rootNode ? document.currentResult : document.nodeResults[@(query.identifier)];
		exportedGeneration = exportedResult.identifier ?: [NSNull null];
	}
	if (requestedGeneration != nil &&
		(![exportedGeneration isKindOfClass: [NSString class]] ||
		 ![exportedGeneration isEqualToString: requestedGeneration])) {
		MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
			@"The reviewed generation changed while the export ran; export again.");
		return;
	}
	if (verifiedPath) {
		NSError *verifiedRevalidateError = nil;
		BOOL viewValid = [verifiedDelivery revalidateView: verifiedConsumeView error: &verifiedRevalidateError];
		if (viewValid && verifiedRenderBinding != nil) {
			viewValid = [verifiedRenderBinding revalidateWithError: &verifiedRevalidateError];
		}
		if (!viewValid) {
			MADCLIServeWriteError(requestID, MADCLIExitQueryFailed,
				MADCLIVerifiedDetailText(verifiedRevalidateError));
			return;
		}
	}
	if (stagedURL != nil) {
		MADFileSystemOwnedFile *produced = exportCleanup.stagedFile;
		NSError *publishError = nil;
		if (produced == nil || !MADCLIServePublishExportFile(produced, destinationURL, &publishError)) {
			MADCLIServeWriteError(requestID, MADCLIExitExportFailed,
				MADCLIDescriptionForError(publishError));
			return;
		}
		[produced close];
		exportCleanup.stagedFile = nil;
		stagedURL = nil;
		exportCleanup.stagedURL = nil;
	}

	id publishedAt = nil;
	if (verifiedPath) {
		publishedAt = verifiedConsumeView.publishedAt.length > 0
			? verifiedConsumeView.publishedAt : [NSNull null];
	} else {
		publishedAt = exportManifest[@"publishedAt"];
		if (![publishedAt isKindOfClass: [NSString class]]) publishedAt = [NSNull null];
	}
	NSDictionary *resultPayload = nil;
	if (capture) {
		NSData *bytes = nil;
#if defined(MAD_TEST_HOOKS)
		if (!MADCLIServeExportTestFailOnce(@"capture")) {
			bytes = MADFileSystemReadDataAtPath(temporaryURL.path, NULL);
		}
#else
		bytes = MADFileSystemReadDataAtPath(temporaryURL.path, NULL);
#endif
		NSString *data = bytes.length > 0
			? [[NSString alloc] initWithData: bytes encoding: NSUTF8StringEncoding] : @"";
		if (bytes == nil || data == nil) {
			MADCLIServeWriteError(requestID, MADCLIExitExportFailed,
				[NSString stringWithFormat: @"export: --format %@ did not produce readable text output.", format]);
			return;
		}
		resultPayload = @{ @"format": format, @"data": data,
						   @"generation": exportedGeneration,
						   @"publishedAt": publishedAt };
	} else {
		NSDictionary *attributes = MADFileSystemAttributesAtPath(destinationURL.path);
		resultPayload = @{
			@"format": format,
			@"path": path,
			@"bytes": attributes[NSFileSize] ?: @0,
			@"generation": exportedGeneration,
			@"publishedAt": publishedAt,
		};
	}
	// Finish the guard's idempotent cleanup before reporting success so a
	// client inspecting the session immediately after the response never
	// observes residual bindings, temporary files or formatter scratch; the
	// strong-local release and dispatcher catch still cover every other exit.
	[exportCleanup run];
	MADCLIServeWriteResult(requestID, resultPayload);
}

static BOOL MADCLIServePathIsAbsolute(NSString *path) {
	if (path.length == 0) return NO;
#if defined(_WIN32)
	if (path.length >= 3) {
		unichar letter = [path characterAtIndex: 0];
		unichar colon = [path characterAtIndex: 1];
		unichar slash = [path characterAtIndex: 2];
		BOOL asciiLetter = (letter >= 'A' && letter <= 'Z') || (letter >= 'a' && letter <= 'z');
		if (asciiLetter && colon == ':' && (slash == '/' || slash == '\\')) return YES;
	}
	if ([path hasPrefix: @"\\\\"]) return YES;
#endif
	return [path hasPrefix: @"/"];
}

/// A relative SQLite source resolves against the document's directory.  A Save
/// As to another directory changes its effective endpoint even when the stored
/// fields are identical, so the preview cannot be promoted there.
static BOOL MADCLIServeDocumentUsesRelativeSQLitePaths(id<MADDocumentDataProtocol> document) {
	for (RptqDatabase *database in document.activeDocumentModel.hasDatabaseSchemas) {
		if (database.databaseDriverTypeEnum != MADDatabaseTypeSqlite3) continue;
		RptqDatabaseCredentals *credential = database.ownedByUser;
		NSString *host = credential.host ?: @"";
		NSString *name = credential.dbname ?: @"";
		if (host.length == 0 && name.length == 0) continue;
		if (!MADCLIServePathIsAbsolute(host) && !MADCLIServePathIsAbsolute(name)) return YES;
	}
	return NO;
}

static BOOL MADCLIServeInstallCapturedResults(MADDataResult *root,
											  NSDictionary<NSNumber *, MADDataResult *> *nodes,
											  id<MADDocumentDataProtocol> destination,
											  NSError **error) {
	if (![destination respondsToSelector: @selector(installResult:forQueryIdentifier:isRoot:error:)]) return NO;
	if (root == nil) return NO;
	if (![(id)destination installResult: root forQueryIdentifier: 0 isRoot: YES error: error]) return NO;
	for (NSNumber *queryIdentifier in nodes) {
		MADDataResult *node = nodes[queryIdentifier];
		if (node == nil) continue;
		if (![(id)destination installResult: node
						 forQueryIdentifier: queryIdentifier.longLongValue
									 isRoot: NO
									  error: error]) {
			return NO;
		}
	}
	return YES;
}

static BOOL MADCLIServeInstallResults(id<MADDocumentDataProtocol> source,
									  id<MADDocumentDataProtocol> destination,
									  NSError **error) {
	return MADCLIServeInstallCapturedResults(source.currentResult, source.nodeResults, destination, error);
}

/// Closes the SQLite handles of a captured session result before its temporary
/// session directory is removed.  Windows cannot unlink a file an open handle
/// still owns; the published copies live in the shared cache.
static void MADCLIServeCloseResultConnections(MADDataResult *root,
											  NSDictionary<NSNumber *, MADDataResult *> *nodes) {
	[root.dataTable closeConnections];
	for (MADDataResult *node in nodes.allValues) [node.dataTable closeConnections];
}

/// Promotion verifies the saved definition's parameter declarations, the
/// preview's keyed value identity under its session namespace key, and the
/// effective source identity before any shared-cache commit.  Keys are per
/// cache namespace: the preview proves its canonical values under the session
/// key, and publication derives the shared-cache keyed fingerprint from those
/// verified values.
static BOOL MADCLIServeValidatePromotionIdentity(MADCLIServeDocument *entry,
												 id <MADDocumentDataProtocol> savedDocument,
												 NSURL *savedURL,
												 NSDictionary<NSString *, id> * _Nullable * _Nullable parameterValuesOut,
												 NSString **failure) {
	if (failure != NULL) *failure = nil;
	if (entry.previewParameterOverride) {
		if (failure != NULL) *failure =
			@"The preview used parameter values that differ from this document's published parameter binding; it cannot be promoted. Refresh with the published binding or publish explicitly.";
		return NO;
	}
	NSArray<MADQLParameterDeclaration *> *declarations = nil;
	NSError *error = nil;
	if (!MADPublicationParameterDeclarationsForDocument(savedDocument, &declarations, NULL, &error)) {
		if (failure != NULL) *failure = [NSString stringWithFormat:
			@"The saved definition's parameter declarations could not be verified for promotion: %@",
			MADCLIDescriptionForError(error) ?: @"unknown error"];
		return NO;
	}
	NSString *declarationDigest = MADPublicationParameterDeclarationDigest(declarations);
	if (entry.previewParameterIdentity != nil) {
		if (declarations.count == 0 ||
			![entry.previewParameterIdentity.declarationDigest isEqualToString: declarationDigest] ||
			entry.previewNormalizedParameterValues == nil || entry.sessionCacheURL == nil) {
			if (failure != NULL) *failure =
				@"The saved definition's parameter declarations changed after the preview; refresh it before promoting.";
			return NO;
		}
		NSError *identityError = nil;
		MADPublicationParameterIdentity *recheck = MADPublicationParameterIdentityForDeclarations(
			declarations, entry.previewNormalizedParameterValues, entry.sessionCacheURL, NO, YES, &identityError);
		if (recheck == nil || ![recheck.declarationDigest isEqualToString: entry.previewParameterIdentity.declarationDigest] ||
			!MADCLIServeFingerprintsEqual(recheck.valueFingerprint, entry.previewParameterIdentity.valueFingerprint)) {
			if (failure != NULL) *failure =
				@"The preview's parameter value identity no longer matches its verified preview; refresh it before promoting.";
			return NO;
		}
	} else {
		if (declarations.count > 0) {
			if (failure != NULL) *failure =
				@"The saved definition declares parameters but the preview has no verified parameter identity; refresh it before promoting.";
			return NO;
		}
		if (entry.previewNormalizedParameterValues.count > 0) {
			if (failure != NULL) *failure =
				@"The preview carries parameter values for a definition that declares none; refresh it before promoting.";
			return NO;
		}
	}
	NSString *sourceIdentity = MADCLIServeSourceIdentity(entry, savedDocument, savedURL, entry.transportConfiguration, &error);
	if (sourceIdentity.length == 0 ||
		entry.previewSourceIdentity.length == 0 ||
		![sourceIdentity isEqualToString: entry.previewSourceIdentity]) {
		if (failure != NULL) *failure =
			@"The saved definition's effective sources no longer match the preview; refresh it before promoting.";
		return NO;
	}
	if (parameterValuesOut != NULL) {
		*parameterValuesOut = entry.previewParameterIdentity != nil ? entry.previewNormalizedParameterValues : nil;
	}
	return YES;
}

static void MADCLIServeWriteCopy(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID, id<MADCLIVerifiedDeliveryProviding> _Nullable provider) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	NSError *error = nil;
	NSString *outPath = MADCLIServeStringParam(params, @"out", &error);
	if (outPath == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}

	// Write the live session document so an in-memory change is persisted.  On
	// Apple the session document is a UIDocument-backed MADocument, whose working
	// store this developer build cannot extract; a clean one can still be copied
	// by re-opening the file, but a dirty one would silently lose the edits.
	id <MADDocumentDataProtocol> protocolDocument = entry.document.document;
	BOOL headless = [protocolDocument isKindOfClass: [MADHeadlessDocument class]];
	if (!headless && protocolDocument.storeContext.hasChanges) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage,
			@"This build cannot save an in-memory app document with unsaved changes; use the native headless build.");
		return;
	}
	MADHeadlessDocument *document = headless
		? (MADHeadlessDocument *)protocolDocument
		: [MADHeadlessDocument documentWithContentsOfURL: entry.sourceURL error: &error];
	if (document == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitBadDocument, MADCLIDescriptionForError(error));
		return;
	}

	NSURL *outURL = [NSURL fileURLWithPath: MADCLIResolveArgumentPath(outPath)];
	// File identity, not path spelling: a hard link or symbolic link to the
	// source is the source for conflict detection and for the no-op rule.  The
	// standardized-path comparison also covers the same path once the file is
	// gone, when there is no inode left to compare.
	BOOL writingSource = MADCLIPathIsSameFile(outURL.path, entry.sourceURL.path) ||
		[outURL.path.stringByStandardizingPath isEqualToString: entry.sourceURL.path.stringByStandardizingPath];

	// Refuse to overwrite a document another process changed or removed after
	// this session opened it: that would silently discard their work, and a
	// no-op answer for a missing file would claim a save that did not happen.
	if (writingSource) {
		BOOL exists = MADFileSystemPathExists(entry.sourceURL.path, NULL);
		NSString *current = exists ? MADCLIDocumentFingerprint(entry.sourceURL, NULL) : nil;
		if (!exists || (entry.sourceDigest.length > 0 && current != nil &&
						![current isEqualToString: entry.sourceDigest])) {
			MADCLIServeWriteError(requestID, MADCLIExitUsage,
				@"The document changed on disk or disappeared since this session opened it; reopen it before saving.");
			return;
		}
	}

	// A save of an unchanged working definition must not rewrite the archive:
	// new timestamps would invalidate the generation receipt without changing the
	// definition, and the caller asked for persistence, not a new publication.
	// This holds for every document class, not only the headless one.
	if (writingSource && !protocolDocument.storeContext.hasChanges) {
		NSDictionary *attributes = MADFileSystemAttributesAtPath(outURL.path);
		MADCLIServeRestartRecovery(entry);
		MADCLIServeWriteResult(requestID, @{
			@"path": outPath,
			@"bytes": attributes[NSFileSize] ?: @0,
			@"unchanged": @YES,
		});
		return;
	}

	NSError *directoryError = nil;
	if (!MADFileSystemCreateDirectoryAtPath([outURL URLByDeletingLastPathComponent].path, YES, nil, &directoryError)) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage,
			[NSString stringWithFormat: @"write: cannot create %@: %@",
				[outURL URLByDeletingLastPathComponent].path, directoryError.localizedDescription]);
		return;
	}

	// A preview may be promoted only when it is a complete execution of exactly
	// the definition being written: no cap, no endpoint or transport override,
	// and no edit after the refresh.  A Save As to another directory changes
	// where a relative SQLite source resolves, so it cannot prove equivalence.
	NSUInteger revisionBeforeWrite = protocolDocument.storeContext.changeRevision;
	BOOL previewEligible = entry.sessionResultPromotable && entry.sessionCacheURL != nil &&
		!entry.sessionResultStale && entry.hasDefinitionRevisionAtRefresh &&
		revisionBeforeWrite == entry.definitionRevisionAtRefresh;
	if (!writingSource && previewEligible && MADCLIServeDocumentUsesRelativeSQLitePaths(document)) {
		previewEligible = NO;
	}
	BOOL promoted = NO;
	NSString *promotionFailure = nil;
	NSString *reloadFailure = nil;

	BOOL reproducible = [params[@"reproducible"] isKindOfClass: [NSNumber class]] && [params[@"reproducible"] boolValue];
	if (![document writeToURL: outURL reproducible: reproducible error: &error]) {
		MADCLIServeWriteError(requestID, MADCLIExitExportFailed, MADCLIDescriptionForError(error));
		return;
	}

	if (writingSource) {
		entry.sourceDigest = MADCLIDocumentFingerprint(entry.sourceURL, NULL);
		if (previewEligible) {
			// Clearing the session cache resets the document's loaded result, so
			// keep the captured result and reinstall it around the move.
			MADDataResult *previewRoot = document.currentResult;
			NSDictionary<NSNumber *, MADDataResult *> *previewNodes = document.nodeResults;
			previewEligible = previewRoot != nil && previewRoot.identifier.length > 0;
			NSString *savedFingerprint = entry.sourceDigest;
			NSDictionary<NSString *, id> *promotionParameterValues = nil;
			if (previewEligible) {
				NSString *identityFailure = nil;
				if (!MADCLIServeValidatePromotionIdentity(entry, document, entry.sourceURL,
															  &promotionParameterValues, &identityFailure)) {
					promotionFailure = identityFailure ?: @"The preview no longer matches the saved definition; refresh it.";
					previewEligible = NO;
				}
			}
			if (previewEligible) {
				if ([document conformsToProtocol: @protocol(MADDocumentSessionCacheConfiguration)]) {
					[(id <MADDocumentSessionCacheConfiguration>)document setSessionCacheDirectory: nil];
				}
				MADCLIServeInstallCapturedResults(previewRoot, previewNodes, document, NULL);
				NSError *promotionError = nil;
				promoted = MADCLIPublishExistingResultWithReceiptWithParameters(document, savedFingerprint,
																				  promotionParameterValues, &promotionError);
				if (promoted) {
					[document resetCache];
					NSError *reloadError = nil;
					BOOL reloaded = MADCLIServeLoadPublicationIfNeeded(entry, @{}, NULL, &reloadError);
					if (reloaded) {
						MADCLIServeCloseResultConnections(previewRoot, previewNodes);
						if (MADCLIRemoveSessionCache(entry.sessionCacheURL)) {
							entry.sessionCacheURL = nil;
						}
					} else {
						// The publication committed, but the session could not reload it.
						// Keep the still-readable preview and report both facts.
						reloadFailure = MADCLIDescriptionForError(reloadError) ?: @"The published result could not be reloaded.";
						if ([document conformsToProtocol: @protocol(MADDocumentSessionCacheConfiguration)]) {
							[(id <MADDocumentSessionCacheConfiguration>)document setSessionCacheDirectory: entry.sessionCacheURL];
						}
						MADCLIServeInstallCapturedResults(previewRoot, previewNodes, document, NULL);
					}
					entry.definitionDigestAtRefresh = savedFingerprint;
					entry.definitionRevisionAtRefresh = document.storeContext.changeRevision;
					entry.queryRevisionAtRefresh = document.storeContext.queryChangeRevision;
					entry.hasDefinitionRevisionAtRefresh = YES;
					entry.sessionResultStale = NO;
				} else {
					// The save succeeded; keep the preview readable under the session
					// cache rather than claiming a publication that did not commit.
					promotionFailure = promotionError.localizedDescription;
					if ([document conformsToProtocol: @protocol(MADDocumentSessionCacheConfiguration)]) {
						[(id <MADDocumentSessionCacheConfiguration>)document setSessionCacheDirectory: entry.sessionCacheURL];
					}
					MADCLIServeInstallCapturedResults(previewRoot, previewNodes, document, NULL);
					entry.definitionDigestAtRefresh = savedFingerprint;
					entry.definitionRevisionAtRefresh = document.storeContext.changeRevision;
					entry.queryRevisionAtRefresh = document.storeContext.queryChangeRevision;
					entry.hasDefinitionRevisionAtRefresh = YES;
					entry.sessionResultStale = NO;
				}
			} else if (promotionFailure.length > 0 && entry.sessionCacheURL != nil) {
				// The save succeeded but promotion was refused; keep the preview
				// readable under its session cache and report the refusal.
				entry.definitionDigestAtRefresh = savedFingerprint;
				entry.definitionRevisionAtRefresh = document.storeContext.changeRevision;
				entry.queryRevisionAtRefresh = document.storeContext.queryChangeRevision;
				entry.hasDefinitionRevisionAtRefresh = YES;
				entry.sessionResultStale = NO;
			} else {
				entry.sessionResultStale = entry.sessionCacheURL != nil;
			}
		} else {
			// The archive changed, so a result that is not a proven complete
			// execution of the new bytes is stale; a read answers E_STALE until
			// the next refresh.
			entry.sessionResultStale = entry.sessionCacheURL != nil;
		}
		entry.sessionResultPromotable = NO;
	} else {
		// Save As moves the session to the file it just wrote.  Continuing to
		// publish under the original path would attribute the new definition's
		// rows to a document the user is no longer editing.
		NSError *rebindError = nil;
		MADCLIDocument *rebound = [MADCLIDocument documentWithURL: outURL error: &rebindError];
		#if defined(MAD_TEST_HOOKS)
		if (rebound != nil) MADCLIAttachReceiptV3WriterConfiguration(provider, rebound.document, outURL);
		#endif
		if (rebound == nil) {
			MADCLIServeWriteError(requestID, MADCLIExitExportFailed,
				[NSString stringWithFormat:
					@"write: the document was saved to %@, but the session could not reopen it: %@; reopen the saved copy.",
					outPath, MADCLIDescriptionForError(rebindError)]);
			return;
		}
		MADDataResult *previewRoot = protocolDocument.currentResult;
		NSDictionary<NSNumber *, MADDataResult *> *previewNodes = [protocolDocument.nodeResults copy];
		NSDictionary<NSString *, id> *promotionParameterValues = nil;
		BOOL identityOK = YES;
		if (previewEligible) {
			NSString *identityFailure = nil;
			if (!MADCLIServeValidatePromotionIdentity(entry, rebound.document, outURL,
															  &promotionParameterValues, &identityFailure)) {
				promotionFailure = identityFailure ?: @"The preview no longer matches the saved definition; refresh it.";
				identityOK = NO;
			}
		}
		BOOL installed = previewEligible && MADCLIServeInstallResults(protocolDocument, rebound.document, NULL);
		NSString *savedFingerprint = MADCLIDocumentFingerprint(outURL, NULL);
		if (installed && identityOK) {
			NSError *promotionError = nil;
			promoted = MADCLIPublishExistingResultWithReceiptWithParameters(rebound.document, savedFingerprint,
																			 promotionParameterValues, &promotionError);
			if (!promoted) promotionFailure = promotionError.localizedDescription;
		}
		entry.document = rebound;
		entry.sourceURL = outURL;
		entry.sourceDigest = savedFingerprint;
		entry.definitionDigestAtRefresh = savedFingerprint;
		entry.definitionRevisionAtRefresh = rebound.document.storeContext.changeRevision;
		entry.queryRevisionAtRefresh = rebound.document.storeContext.queryChangeRevision;
		entry.hasDefinitionRevisionAtRefresh = YES;
		entry.sessionResultStale = NO;
		if (promoted) {
			[(id)rebound.document resetCache];
			NSError *reloadError = nil;
			BOOL reloaded = MADCLIServeLoadPublicationIfNeeded(entry, @{}, NULL, &reloadError);
			if (reloaded) {
				MADCLIServeCloseResultConnections(previewRoot, previewNodes);
				if (MADCLIRemoveSessionCache(entry.sessionCacheURL)) {
					entry.sessionCacheURL = nil;
				}
			} else {
				reloadFailure = MADCLIDescriptionForError(reloadError) ?: @"The published result could not be reloaded.";
				if ([rebound.document conformsToProtocol: @protocol(MADDocumentSessionCacheConfiguration)]) {
					[(id <MADDocumentSessionCacheConfiguration>)rebound.document setSessionCacheDirectory: entry.sessionCacheURL];
				}
				MADCLIServeInstallCapturedResults(previewRoot, previewNodes, rebound.document, NULL);
			}
		} else if (installed) {
			// The preview is complete and still readable; only its publication
			// failed.  Keep it in the session and require a refresh to publish.
			if ([rebound.document conformsToProtocol: @protocol(MADDocumentSessionCacheConfiguration)]) {
				[(id <MADDocumentSessionCacheConfiguration>)rebound.document setSessionCacheDirectory: entry.sessionCacheURL];
			}
		} else if (entry.sessionCacheURL != nil) {
			// An ineligible preview cannot be associated with the file under its
			// new path; the next refresh publishes the saved definition.
			MADCLIServeCloseResultConnections(previewRoot, previewNodes);
			if (MADCLIRemoveSessionCache(entry.sessionCacheURL)) {
				entry.sessionCacheURL = nil;
			}
		}
		entry.sessionResultPromotable = NO;
		// Session-only settings follow the session across an explicit Save As.
		if (entry.transportConfiguration != nil) {
			MADCLIServeApplyTransport(rebound.document, entry.transportConfiguration, NULL);
		}
		if (entry.sessionConnection != nil &&
			[rebound.document conformsToProtocol: @protocol(MADDocumentSessionConnectionConfiguration)]) {
			[(id <MADDocumentSessionConnectionConfiguration>)rebound.document
				setSessionConnection: entry.sessionConnection forQueryIdentifier: 0];
		}
	}

	if (promoted) {
		entry.previewParameterIdentity = nil;
		entry.previewNormalizedParameterValues = nil;
		entry.previewSourceIdentity = nil;
	}
	MADCLIServeRetireVerifiedDelivery(entry,
		@"The verified result was retired by a document write; reopen the document or supply a new verified selection.");
	// The save is the explicit persistence: the recovery session that covered
	// the unsaved work is retired, and a clean session follows the new file.
	MADCLIServeRestartRecovery(entry);
	NSDictionary *attributes = MADFileSystemAttributesAtPath(outURL.path) ?: @{};
	NSMutableDictionary *response = [@{ @"path": outPath,
										@"bytes": attributes[NSFileSize] ?: @0,
										@"promoted": @(promoted) } mutableCopy];
	if (promotionFailure.length > 0) response[@"promotionError"] = promotionFailure;
	if (reloadFailure.length > 0) response[@"reloadError"] = reloadFailure;
	MADCLIServeWriteResult(requestID, response);
}

#pragma mark - Query model (Phase 6b)

/// The document's main RptqQuery, read live from the store each call.  Reading through
/// -newDocumentReadFromManagedObjectContext: (rather than the cached activeDocumentModel)
/// means every mutation below is visible to the next read with no explicit invalidation --
/// the same way -copySQLWithManagedObjectContext: already re-reads the query.
static RptqQuery *MADCLIServeMainQuery(id <MADDocumentDataProtocol> document) {
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	return model.defaultDatabase.defaultQuery;
}

/// The query a request targets: the `query` parameter (an identifier) when present,
/// else the document's default query.  A `query` that does not resolve answers nil
/// and fills `outError` with an actionable message; the document is untouched.
static RptqQuery *MADCLIServeResolveQuery(id <MADDocumentDataProtocol> document,
										  NSDictionary *params,
										  NSError **outError) {
	int64_t queryID = [params[@"query"] isKindOfClass: [NSNumber class]] ? [params[@"query"] longLongValue] : 0;
	if (queryID > 0) {
		RptqQuery *query = (RptqQuery *)[document.storeContext objectForEntity: NSStringFromClass([RptqQuery class])
																	 identifier: queryID];
		if (query == nil && outError != NULL) {
			*outError = MADCLIServeUsageError([NSString stringWithFormat: @"no query %lld in this document.", queryID]);
		}
		return query;
	}
	return MADCLIServeMainQuery(document);
}

/// The query a layout/describe/result/export request targets: the `query` parameter
/// when present, else the report query (the composed root, or the single source).  An
/// unknown `query` answers nil and fills `outError`; the document is untouched.
static RptqQuery *MADCLIServeResolveLayoutQuery(id <MADDocumentDataProtocol> document,
												NSDictionary *params,
												NSError **outError) {
	id rawQuery = params[@"query"];
	if (rawQuery != nil) {
		BOOL malformed = ![rawQuery isKindOfClass: [NSNumber class]];
		if (!malformed) {
			NSNumber *number = (NSNumber *)rawQuery;
			if (MADNumberIsBoolean(number)) {
				malformed = YES;
			} else {
				double value = number.doubleValue;
				if (!(value >= 1.0) || value != floor(value) || value > 9223372036854775807.0) {
					malformed = YES;
				}
			}
		}
		if (malformed) {
			if (outError != NULL) {
				*outError = MADCLIServeUsageError(@"query must be a positive query identifier.");
			}
			return nil;
		}
		int64_t queryID = [(NSNumber *)rawQuery longLongValue];
		RptqQuery *query = (RptqQuery *)[document.storeContext objectForEntity: NSStringFromClass([RptqQuery class])
																	 identifier: queryID];
		if (query == nil && outError != NULL) {
			*outError = MADCLIServeUsageError([NSString stringWithFormat: @"no query %lld in this document.", queryID]);
		}
		return query;
	}
	RptqQuery *query = MADCLIServeReportQuery(document);
	if (query == nil && outError != NULL) {
		*outError = MADCLIServeUsageError(@"this document has no query.");
	}
	return query;
}

/// The document cast to the query-editing protocol (group/delete helpers) both the Mac and
/// headless documents conform to; nil when the document cannot edit its query.
static id <MADSQLQueryDocument> MADCLIServeQueryDocument(id <MADDocumentDataProtocol> document) {
	if ([document conformsToProtocol: @protocol(MADSQLQueryDocument)]) {
		return (id <MADSQLQueryDocument>)document;
	}
	return nil;
}

/// The full query model as JSON -- tables/fields/links/predicates/groups with their store
/// identifiers, the generated SQL, the entered SQL, and the driver token.  This is what the
/// WPF Query workspace round-trips: every mutation method below answers this same shape so
/// the client replaces its snapshot atomically.
static NSDictionary *MADCLIServeQueryModelDict(id <MADDocumentDataProtocol> document, RptqQuery *query) {
	RptqStoreContext *context = document.storeContext;

	NSString *driver = @"";
	if ([query isComposing]) {
		// A composing node (root or a non-root composer) compiles against the local
		// SQLite composer.
		driver = @"sqlite3";
	} else if (query.inDatabase != nil && query.inDatabase.databaseDriverTypeEnum != MADDatabaseTypeNotSet) {
		driver = MADCLIServeTokenForDatabaseType((MADDatabaseType)query.inDatabase.databaseDriverTypeEnum);
	}

	NSString *sql = MADCLIServeGeneratedSQLForQuery(document, query);

	NSSortDescriptor *byName = [NSSortDescriptor sortDescriptorWithKey: @"name" ascending: YES
															  selector: @selector(localizedCaseInsensitiveCompare:)];
	NSSortDescriptor *byID = [NSSortDescriptor sortDescriptorWithKey: @"id" ascending: YES];

	NSMutableArray <NSDictionary *> *tables = [NSMutableArray array];
	for (RptqQueryTable *table in query.hasQueryTables) {
		NSMutableArray <NSDictionary *> *fields = [NSMutableArray array];
		for (RptqQueryField *field in table.hasQueryFields) {
			[fields addObject: @{
				@"id": @(field.identifier),
				@"name": field.databaseSchemaField.name ?: @"",
				@"type": MADCLIServeTypeName(field.databaseSchemaField.dataType),
				@"outputKey": (field.outputKey.length > 0 ? field.outputKey : [NSNull null]),
				@"outputIndex": @(field.outputIndex),
			}];
		}
		[fields sortUsingDescriptors: @[byName]];
		BOOL isUpstream = (table.upstreamQuery != nil);
		[tables addObject: @{
			@"id": @(table.identifier),
			@"name": isUpstream ? (table.upstreamQuery.name ?: @"") : (table.databaseSchemaTable.name ?: @""),
			@"alias": table.alias ?: @"",
			@"dropIndex": @(table.dropIndex),
			@"upstreamQuery": @(isUpstream ? table.upstreamQuery.identifier : 0),
			@"fields": fields,
		}];
	}
	[tables sortUsingDescriptors: @[[NSSortDescriptor sortDescriptorWithKey: @"dropIndex" ascending: YES], byName]];

	NSMutableArray <NSDictionary *> *links = [NSMutableArray array];
	for (RptqQueryLinks *link in query.hasQueryLinks) {
		[links addObject: @{
			@"id": @(link.identifier),
			@"type": @(link.type),
			@"leftField": @(link.hasLeftField ? link.hasLeftField.identifier : 0),
			@"rightField": @(link.hasRightField ? link.hasRightField.identifier : 0),
		}];
	}
	[links sortUsingDescriptors: @[byID]];

	NSMutableArray <NSDictionary *> *predicates = [NSMutableArray array];
	for (RptqQueryPredicate *predicate in query.hasQueryPredicate) {
		[predicates addObject: @{
			@"id": @(predicate.identifier),
			@"operator": @(predicate.comparson),
			@"leftField": @(predicate.hasLeftField ? predicate.hasLeftField.identifier : 0),
			@"rightField": @(predicate.hasRightField ? predicate.hasRightField.identifier : 0),
			@"leftValue": (predicate.leftFieldID != nil ? predicate.leftFieldID : [NSNull null]),
			@"rightValue": (predicate.rightFieldID != nil ? predicate.rightFieldID : [NSNull null]),
		}];
	}
	[predicates sortUsingDescriptors: @[byID]];

	NSMutableArray <NSDictionary *> *groups = [NSMutableArray array];
	for (RptqQueryGroup *group in query.hasQueryGroups) {
		[groups addObject: @{
			@"id": @(group.identifier),
			@"field": @(group.hasField ? group.hasField.identifier : 0),
			@"sort": @(group.sort),
		}];
	}
	[groups sortUsingDescriptors: @[byID]];

	return @{
		@"queryId": @(query.identifier),
		@"isRoot": @(query.rootOfDocument != nil ? YES : NO),
		@"isComposing": @([query isComposing]),
		@"driver": driver,
		@"sql": sql,
		@"sqlSourceText": query.sqlSourceText ?: @"",
		@"tables": tables,
		@"links": links,
		@"predicates": predicates,
		@"groups": groups,
	};
}

static void MADCLIServeQueryModel(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;
	id <MADDocumentDataProtocol> document = entry.document.document;
	NSError *error = nil;
	RptqQuery *query = MADCLIServeResolveQuery(document, params, &error);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}
	MADCLIServeWriteResult(requestID, MADCLIServeQueryModelDict(document, query));
}

static void MADCLIServeAddTable(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	NSString *name = MADCLIServeOptionalString(params, @"table");
	if (name == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"table must be a non-empty string.");
		return;
	}

	id <MADDocumentDataProtocol> document = entry.document.document;
	RptqStoreContext *context = document.storeContext;
	NSError *error = nil;
	RptqQuery *query = MADCLIServeResolveQuery(document, params, &error);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}
	RptqDatabase *database = query.inDatabase;

	RptqDatabaseSchemaTable *schemaTable = nil;
	for (RptqDatabaseSchemaTable *candidate in database.hasTables) {
		if ([candidate.name isEqualToString: name]) {
			schemaTable = candidate;
			break;
		}
	}
	if (schemaTable == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, [NSString stringWithFormat: @"no schema table named '%@'.", name]);
		return;
	}

	// Mirrors MADMacQueryViewController -addSchemaTableToQuery: a query table plus one query
	// field per schema field.
	RptqQueryTable *queryTable = [RptqQueryTable newQueryTableForSchemaTable: schemaTable
																	   query: query
													 forManagedObjectContext: context];
	NSMutableSet <RptqQueryField *> *queryFields = [NSMutableSet setWithCapacity: schemaTable.hasFields.count];
	for (RptqDatabaseSchemaField *schemaField in schemaTable.hasFields) {
		RptqQueryField *field = [RptqQueryField newQueryField: context];
		field.inQueryTable = queryTable;
		field.databaseSchemaField = schemaField;
		[queryFields addObject: field];
	}
	queryTable.hasQueryFields = queryFields;
	[query addHasQueryTablesObject: queryTable];

	MADCLIServeWriteResult(requestID, MADCLIServeQueryModelDict(document, query));
}

static void MADCLIServeRemoveTable(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	if (![params[@"table"] isKindOfClass: [NSNumber class]]) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"table must be a number.");
		return;
	}

	id <MADDocumentDataProtocol> document = entry.document.document;
	id <MADSQLQueryDocument> qdoc = MADCLIServeQueryDocument(document);
	if (qdoc == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"the document cannot edit its query.");
		return;
	}
	RptqStoreContext *context = document.storeContext;
	NSError *error = nil;
	RptqQuery *query = MADCLIServeResolveQuery(document, params, &error);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}
	int64_t tableID = [params[@"table"] longLongValue];
	RptqQueryTable *table = (RptqQueryTable *)[context objectForEntity: NSStringFromClass([RptqQueryTable class]) identifier: tableID];
	if (table == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, [NSString stringWithFormat: @"unknown query table %lld.", tableID]);
		return;
	}

	// Mirrors MADMacQueryViewController -removeQueryTable: designer-element cleanup, then the
	// groups/links/predicates/fields that touch the table, then the table itself.
	[qdoc deleteDatafieldsRelatedToTable: tableID inContent: context];
	[qdoc deleteAggregateFieldRelatedToTable: tableID inContent: context];
	for (RptqQueryGroup *group in [query.hasQueryGroups allObjects]) {
		if (group.hasField.inQueryTable.identifier == tableID) {
			[qdoc removeGroupWitObjectID: group.identifier fromManagedObjectContext: context];
		}
	}
	for (RptqQueryLinks *link in [query.hasQueryLinks allObjects]) {
		if ([link isConnectedToTable: table]) {
			[query removeHasQueryLinksObject: link];
			[context deleteObject: link error: NULL];
		}
	}
	for (RptqQueryPredicate *predicate in [query.hasQueryPredicate allObjects]) {
		if (predicate.hasLeftField.inQueryTable.identifier == tableID ||
			predicate.hasRightField.inQueryTable.identifier == tableID) {
			[query removeHasQueryPredicateObject: predicate];
			[context deleteObject: predicate error: NULL];
		}
	}
	for (RptqQueryField *field in [table.hasQueryFields allObjects]) {
		[context deleteObject: field error: NULL];
	}
	[query removeHasQueryTablesObject: table];
	[context deleteObject: table error: NULL];

	MADCLIServeWriteResult(requestID, MADCLIServeQueryModelDict(document, query));
}

static void MADCLIServeAddLink(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	int64_t leftID = [params[@"leftField"] isKindOfClass: [NSNumber class]] ? [params[@"leftField"] longLongValue] : 0;
	int64_t rightID = [params[@"rightField"] isKindOfClass: [NSNumber class]] ? [params[@"rightField"] longLongValue] : 0;
	if (leftID == 0 || rightID == 0) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"leftField and rightField must be numbers.");
		return;
	}

	id <MADDocumentDataProtocol> document = entry.document.document;
	RptqStoreContext *context = document.storeContext;
	NSError *error = nil;
	RptqQuery *query = MADCLIServeResolveQuery(document, params, &error);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}
	RptqQueryField *left = (RptqQueryField *)[context objectForEntity: NSStringFromClass([RptqQueryField class]) identifier: leftID];
	RptqQueryField *right = (RptqQueryField *)[context objectForEntity: NSStringFromClass([RptqQueryField class]) identifier: rightID];
	if (left == nil || right == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"unknown query field.");
		return;
	}
	if (left.inQueryTable.identifier == right.inQueryTable.identifier) {
		MADCLIServeWriteResult(requestID, MADCLIServeQueryModelDict(document, query)); // no-op, like the Mac
		return;
	}

	for (RptqQueryLinks *existing in query.hasQueryLinks) {
		if ((existing.hasLeftField.identifier == leftID && existing.hasRightField.identifier == rightID) ||
			(existing.hasLeftField.identifier == rightID && existing.hasRightField.identifier == leftID)) {
			MADCLIServeWriteResult(requestID, MADCLIServeQueryModelDict(document, query)); // already linked
			return;
		}
	}

	RptqQueryLinks *link = [RptqQueryLinks newQueryLinksWithLeftField: left
														   rightField: right
															 joinType: MADLinkTypeLeftOuterJoin
												 managedObjectContext: context];
	[query addHasQueryLinksObject: link];

	MADCLIServeWriteResult(requestID, MADCLIServeQueryModelDict(document, query));
}

static void MADCLIServeSetLinkType(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	int64_t linkID = [params[@"link"] isKindOfClass: [NSNumber class]] ? [params[@"link"] longLongValue] : 0;
	if (linkID == 0 || ![params[@"type"] isKindOfClass: [NSNumber class]]) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"link and type must be numbers.");
		return;
	}

	id <MADDocumentDataProtocol> document = entry.document.document;
	NSError *error = nil;
	RptqQuery *query = MADCLIServeResolveQuery(document, params, &error);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}
	RptqQueryLinks *link = (RptqQueryLinks *)[document.storeContext objectForEntity: NSStringFromClass([RptqQueryLinks class]) identifier: linkID];
	if (link == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, [NSString stringWithFormat: @"unknown query link %lld.", linkID]);
		return;
	}
	link.type = (int16_t)[params[@"type"] integerValue];

	MADCLIServeWriteResult(requestID, MADCLIServeQueryModelDict(document, query));
}

static void MADCLIServeSwapLink(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	int64_t linkID = [params[@"link"] isKindOfClass: [NSNumber class]] ? [params[@"link"] longLongValue] : 0;
	if (linkID == 0) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"link must be a number.");
		return;
	}

	id <MADDocumentDataProtocol> document = entry.document.document;
	NSError *error = nil;
	RptqQuery *query = MADCLIServeResolveQuery(document, params, &error);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}
	RptqQueryLinks *link = (RptqQueryLinks *)[document.storeContext objectForEntity: NSStringFromClass([RptqQueryLinks class]) identifier: linkID];
	if (link == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, [NSString stringWithFormat: @"unknown query link %lld.", linkID]);
		return;
	}

	RptqQueryField *oldLeft = link.hasLeftField;
	RptqQueryField *oldRight = link.hasRightField;
	if (oldLeft != nil && oldRight != nil) {
		link.hasLeftField = oldRight;
		link.hasRightField = oldLeft;
		link.tableLeftID = oldRight.inQueryTable.alias.copy;
		link.fieldLeftID = oldRight.databaseSchemaField.name.copy;
		link.tableRightID = oldLeft.inQueryTable.alias.copy;
		link.fieldRightID = oldLeft.databaseSchemaField.name.copy;
	}

	MADCLIServeWriteResult(requestID, MADCLIServeQueryModelDict(document, query));
}

static void MADCLIServeDeleteLink(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	int64_t linkID = [params[@"link"] isKindOfClass: [NSNumber class]] ? [params[@"link"] longLongValue] : 0;
	if (linkID == 0) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"link must be a number.");
		return;
	}

	id <MADDocumentDataProtocol> document = entry.document.document;
	RptqStoreContext *context = document.storeContext;
	NSError *error = nil;
	RptqQuery *query = MADCLIServeResolveQuery(document, params, &error);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}
	RptqQueryLinks *link = (RptqQueryLinks *)[context objectForEntity: NSStringFromClass([RptqQueryLinks class]) identifier: linkID];
	if (link != nil) {
		[query removeHasQueryLinksObject: link];
		[context deleteObject: link error: NULL];
	}

	MADCLIServeWriteResult(requestID, MADCLIServeQueryModelDict(document, query));
}

static void MADCLIServeAddPredicate(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	int64_t leftID = [params[@"leftField"] isKindOfClass: [NSNumber class]] ? [params[@"leftField"] longLongValue] : 0;
	NSString *value = [params[@"value"] isKindOfClass: [NSString class]] ? params[@"value"] : nil;
	if (leftID == 0 || value.length == 0 || ![params[@"operator"] isKindOfClass: [NSNumber class]]) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"leftField, operator and a non-empty value are required.");
		return;
	}

	id <MADDocumentDataProtocol> document = entry.document.document;
	NSError *error = nil;
	RptqQuery *query = MADCLIServeResolveQuery(document, params, &error);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}
	RptqQueryPredicate *predicate = [RptqQueryPredicate newQueryPredicateFactoryWithLeftFieldID: leftID
																			comparsonOperator: (MADPredicateOperator)[params[@"operator"] integerValue]
																				andRightValue: value
																  forManagedObjectContext: document.storeContext
																						error: &error];
	if (predicate == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}
	[query addHasQueryPredicateObject: predicate];

	MADCLIServeWriteResult(requestID, MADCLIServeQueryModelDict(document, query));
}

static void MADCLIServeRemovePredicate(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	int64_t predicateID = [params[@"predicate"] isKindOfClass: [NSNumber class]] ? [params[@"predicate"] longLongValue] : 0;
	if (predicateID == 0) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"predicate must be a number.");
		return;
	}

	id <MADDocumentDataProtocol> document = entry.document.document;
	RptqStoreContext *context = document.storeContext;
	NSError *error = nil;
	RptqQuery *query = MADCLIServeResolveQuery(document, params, &error);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}
	RptqQueryPredicate *predicate = (RptqQueryPredicate *)[context objectForEntity: NSStringFromClass([RptqQueryPredicate class]) identifier: predicateID];
	if (predicate != nil) {
		[query removeHasQueryPredicateObject: predicate];
		[context deleteObject: predicate error: NULL];
	}

	MADCLIServeWriteResult(requestID, MADCLIServeQueryModelDict(document, query));
}

static void MADCLIServeAddGroup(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	int64_t fieldID = [params[@"field"] isKindOfClass: [NSNumber class]] ? [params[@"field"] longLongValue] : 0;
	if (fieldID == 0) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"field must be a number.");
		return;
	}

	id <MADDocumentDataProtocol> document = entry.document.document;
	RptqStoreContext *context = document.storeContext;
	NSError *error = nil;
	RptqQuery *query = MADCLIServeResolveQuery(document, params, &error);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}
	MADSortOrder sort = ([params[@"sort"] isKindOfClass: [NSNumber class]] && [params[@"sort"] integerValue] == 1)
		? MADSortOrderDecending : MADSortOrderAccending;

	// Mirrors MADHeadlessDocument -addQueryGroupWithQueryField:andSortOrder:, but the
	// group is added to the selected query rather than the document's default one.
	RptqQueryField *groupField = (RptqQueryField *)[context objectForEntity: NSStringFromClass([RptqQueryField class]) identifier: fieldID];
	if (groupField == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"unknown query field.");
		return;
	}
	RptqQueryGroup *group = [RptqQueryGroup newQueryGroupQueryWithSortOrder: sort andManagedObjectContext: context];
	group.hasField = groupField;
	RptqDocumentSection *header = [RptqDocumentSection newDocumentSectionOfType: MADDocumentSectionTypeGroupHeader forManagedObjectContext: context];
	RptqDocumentSectionRows *headerRow = [RptqDocumentSectionRows newDocumentSectionRowsForManagedObjectContext: context];
	headerRow.inSection = header;
	header.hasRows = [NSMutableOrderedSet orderedSetWithObject: headerRow];
	[group addHasSectionObject: header];
	RptqDocumentSection *footer = [RptqDocumentSection newDocumentSectionOfType: MADDocumentSectionTypeGroupFooter forManagedObjectContext: context];
	RptqDocumentSectionRows *footerRow = [RptqDocumentSectionRows newDocumentSectionRowsForManagedObjectContext: context];
	footerRow.inSection = footer;
	footer.hasRows = [NSMutableOrderedSet orderedSetWithObject: footerRow];
	[group addHasSectionObject: footer];
	[query addHasQueryGroupsObject: group];

	MADCLIServeWriteResult(requestID, MADCLIServeQueryModelDict(document, query));
}

static void MADCLIServeRemoveGroup(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	int64_t groupID = [params[@"group"] isKindOfClass: [NSNumber class]] ? [params[@"group"] longLongValue] : 0;
	if (groupID == 0) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"group must be a number.");
		return;
	}

	id <MADDocumentDataProtocol> document = entry.document.document;
	id <MADSQLQueryDocument> qdoc = MADCLIServeQueryDocument(document);
	if (qdoc == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"the document cannot edit its query.");
		return;
	}
	NSError *error = nil;
	RptqQuery *query = MADCLIServeResolveQuery(document, params, &error);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}
	[qdoc removeGroupWitObjectID: groupID fromManagedObjectContext: document.storeContext];

	MADCLIServeWriteResult(requestID, MADCLIServeQueryModelDict(document, query));
}

#pragma mark - Composition authoring (Phase 6g)

/// The source connection a query's persisted credential row describes, in the same
/// wire shape `connection` uses, plus `requiresCredentials` and the stored username
/// hint.  Answers nil for a query with no source database (a composing node), so a
/// client prompts only for real leaves.
static NSDictionary *MADCLIServeSourceConnectionDict(id <MADDocumentDataProtocol> document, RptqQuery *query) {
	RptqDatabase *database = query.inDatabase;
	RptqDatabaseCredentals *credRow = database.ownedByUser;
	if (credRow == nil) return nil;

	NSURL *documentURL = [document respondsToSelector: @selector(fileURL)] ? [(id)document fileURL] : nil;
	MADDatabaseConnection *connection = [MADDatabaseConnection newDatabaseConnection: credRow documentURL: documentURL];
	if (connection == nil) return nil;

	MADDatabaseType type = connection.databaseType;
	NSMutableDictionary *result = [NSMutableDictionary dictionary];
	result[@"driver"] = MADCLIServeTokenForDatabaseType(type);
	result[@"connectionString"] = connection.connectionString ?: @"";
	result[@"requiresCredentials"] = @([connection requiresCredentials]);
	if (credRow.domain.length > 0) result[@"usernameHint"] = credRow.domain;

	if (type == MADDatabaseTypeSqlite3) {
		if ([connection conformsToProtocol: @protocol(MADDatabaseConnectionsPropertiesURL)]) {
			NSURL *databaseURL = ((id <MADDatabaseConnectionsPropertiesURL>)connection).databaseUrl;
			result[@"file"] = databaseURL.path ?: @"";
		}
	} else if ([connection conformsToProtocol: @protocol(MADConnectionsPropertiesProtocol)]) {
		id <MADConnectionsPropertiesProtocol> serverConnection = (id <MADConnectionsPropertiesProtocol>)connection;
		result[@"host"] = serverConnection.host ?: @"";
		result[@"port"] = @(serverConnection.port);
		result[@"database"] = serverConnection.database ?: @"";
		if (type == MADDatabaseTypeTDS) {
			result[@"server"] = serverConnection.server ?: @"";
		}
	}
	return result;
}

/// One query in document-info: its identity, whether it is the root or a composer,
/// and, for a leaf, the source connection a client may need to configure or prompt
/// for.  A Standard Report's single query carries its connection here too.
static NSDictionary *MADCLIServeDocumentInfoQuery(id <MADDocumentDataProtocol> document,
												  RptqQuery *query,
												  BOOL isRoot) {
	BOOL isComposing = query.hasQueryTables.anyObject.upstreamQuery != nil;
	NSMutableDictionary *entry = [NSMutableDictionary dictionary];
	entry[@"id"] = @(query.identifier);
	entry[@"name"] = query.name ?: @"";
	entry[@"isRoot"] = @(isRoot);
	entry[@"isComposing"] = isComposing ? @YES : @NO;
	// Only a real source leaf has a connection to configure or prompt for.  A
	// composing node's `inDatabase` names its first source's database but this node
	// does not connect with it, and the root is never a source.
	if (!isRoot && !isComposing) {
		NSDictionary *connection = MADCLIServeSourceConnectionDict(document, query);
		if (connection != nil) entry[@"connection"] = connection;
	}
	return entry;
}

/// The document's type and its queries, in authoring order (the composed root first,
/// then each source).  A single-query document reports `composed == false` and one
/// query; an empty document reports no queries.
static NSDictionary *MADCLIServeDocumentInfoDict(id <MADDocumentDataProtocol> document) {
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	RptqQuery *root = model.rootQuery;
	NSMutableArray <NSDictionary *> *queries = [NSMutableArray array];
	if (root != nil) {
		[queries addObject: MADCLIServeDocumentInfoQuery(document, root, YES)];
	}
	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		for (RptqQuery *query in database.hasQueries) {
			if (query == root) continue;
			[queries addObject: MADCLIServeDocumentInfoQuery(document, query, NO)];
		}
	}
	if (queries.count == 0) {
		RptqQuery *single = model.defaultDatabase.defaultQuery;
		if (single != nil) [queries addObject: MADCLIServeDocumentInfoQuery(document, single, NO)];
	}
	return @{
		@"composed": (root != nil ? @YES : @NO),
		@"rootQuery": @(root != nil ? root.identifier : 0),
		@"queries": queries,
	};
}

static void MADCLIServeDocumentInfo(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;
	id <MADDocumentDataProtocol> document = entry.document.document;
	NSMutableDictionary *info = [MADCLIServeDocumentInfoDict(document) mutableCopy];
	// The working definition is not the saved one until it is written.  A session
	// result computed from it is a preview, and any result computed before a
	// later edit -- or before a save that changed the definition -- is stale;
	// neither may be presented as the saved document's publication.
	BOOL hasResult = document.currentResult != nil || document.nodeResults.count > 0;
	NSURL *stableMap = [document urlDataTableCache];
	BOOL hasPublishedCache = (stableMap.path.length > 0 &&
		MADFileSystemPathExists(stableMap.path, NULL)) ||
		MADCLICacheHasRetainedModernGeneration(document);
	info[@"dirty"] = document.storeContext.hasChanges ? @YES : @NO;
	info[@"sessionResult"] = entry.sessionCacheURL != nil ? @YES : @NO;
	BOOL resultStale = NO;
	if (hasResult || hasPublishedCache) {
		if (!MADCLIServeResultIsCurrent(entry, NULL)) {
			resultStale = YES;
		} else if (entry.hasDefinitionRevisionAtRefresh &&
				   document.storeContext.changeRevision != entry.definitionRevisionAtRefresh) {
			// Layout/paper edits do not stale query rows (reads and exports keep
			// using MADCLIServeResultIsCurrent), but document-info still reports
			// that the working definition moved after the last refresh.
			resultStale = YES;
		}
	}
	info[@"resultStale"] = @(resultStale);
	info[@"recovery"] = MADCLIServeRecoveryInfo(entry);
	MADCLIServeWriteResult(requestID, info);
}

static NSString *MADCLIServeRecoveryTimestamp(NSDate *date) {
#if defined(__APPLE__)
	return [[NSISO8601DateFormatter new] stringFromDate: date ?: [NSDate date]];
#else
	// GNUstep Base does not ship NSISO8601DateFormatter.  The machine field keeps
	// the same UTC ISO 8601 shape.
	static NSDateFormatter *formatter;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		formatter = [[NSDateFormatter alloc] init];
		formatter.locale = [NSLocale localeWithLocaleIdentifier: @"en_US_POSIX"];
		formatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT: 0];
		formatter.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss'Z'";
	});
	return [formatter stringFromDate: date ?: [NSDate date]];
#endif
}

static void MADCLIServeRecoveryList(NSDictionary *params, id requestID) {
	MADDocumentRecoveryStore *store = [MADDocumentRecoveryStore defaultStore];
	NSError *error = nil;
	NSArray<MADRecoverySession *> *sessions = [store sessionsWithError: &error];
	if (sessions == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitDatabaseUnreachable,
							  error.localizedDescription ?: @"The recovery directory could not be read.");
		return;
	}
	NSString *pathFilter = [params[@"path"] isKindOfClass: [NSString class]]
		? MADCLIResolveArgumentPath(params[@"path"]) : nil;
	NSMutableArray *objects = [NSMutableArray array];
	for (MADRecoverySession *session in sessions) {
		if (pathFilter.length > 0 && ![session.sourceURL.path isEqualToString: pathFilter]) continue;
		[objects addObject: @{
			@"session": session.sessionID,
			@"name": session.displayName ?: @"Untitled",
			@"untitled": @(session.sourceURL == nil),
			@"sourcePath": session.sourceURL.path ?: [NSNull null],
			@"revision": @(session.revision),
			@"sequence": @(session.sequence),
			@"dirty": @(session.dirty),
			@"updatedAt": MADCLIServeRecoveryTimestamp(session.updatedAt) ?: [NSNull null],
			@"bytes": @(session.byteCount),
			@"checkpoint": session.checkpointURL.path ?: [NSNull null],
			@"live": @(session.live),
		}];
	}
	MADCLIServeWriteResult(requestID, @{ @"sessions": objects });
}

static void MADCLIServeRecoveryCheckpoint(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;
	if (entry.recoverySession == nil) MADCLIServeBeginRecovery(entry);
	if (entry.recoverySession == nil) {
		entry.recoveryError = entry.recoveryError ?: @"The recovery session could not be opened.";
		MADCLIServeWriteError(requestID, MADCLIExitDatabaseUnreachable,
							  entry.recoveryError);
		return;
	}
	id <MADDocumentDataProtocol> document = entry.document.document;
	NSUInteger revision = document.storeContext.changeRevision;
	BOOL dirty = document.storeContext.hasChanges;
	// The revision names the working definition; a checkpoint at that revision is
	// current even while the definition remains unsaved (dirty).
	if (entry.recoverySession.checkpointURL != nil &&
		revision == entry.recoveryCheckpointRevision) {
		// An idle editor refreshes the session lease and metadata even when there
		// is no new revision to write, so another client never reads it as
		// abandoned.  A failed refresh is a recovery failure like any other; a
		// successful refresh clears an obsolete error from an earlier failure.
		NSError *touchError = nil;
		if (![entry.recoveryStore touchSession: entry.recoverySession error: &touchError]) {
			entry.recoveryError = touchError.localizedDescription ?:
				@"The recovery session could not be refreshed.";
			MADCLIServeWriteError(requestID, MADCLIExitDatabaseUnreachable,
								  entry.recoveryError);
			return;
		}
		entry.recoveryError = nil;
		MADCLIServeWriteResult(requestID, @{ @"unchanged": @YES,
											 @"session": entry.recoverySession.sessionID,
											 @"revision": @(revision) });
		return;
	}
	NSUInteger previousSequence = entry.recoverySession.sequence;
	NSString *previousCheckpointPath = entry.recoverySession.checkpointURL.path;
	NSError *error = nil;
	if (![entry.recoveryStore checkpointDocument: (id<MADRecoveryWritableDocument>)document
										 session: entry.recoverySession
										revision: (NSInteger)revision
										   dirty: dirty
										   error: &error]) {
		// The store commits the checkpoint archive and revision sidecar before
		// publishing metadata and renewing the lease; a later publication failure
		// returns NO after advancing the session.  Report that committed state
		// explicitly and retain the covered revision so a retry takes the
		// unchanged-refresh path instead of writing a duplicate checkpoint.
		BOOL committed = entry.recoverySession.sequence != previousSequence ||
			(entry.recoverySession.checkpointURL.path != nil &&
			 ![entry.recoverySession.checkpointURL.path isEqualToString:
				previousCheckpointPath ?: @""]);
		if (committed) {
			entry.recoveryCheckpointRevision = revision;
			NSString *detail = error.localizedDescription ?: @"unknown error";
			entry.recoveryError = [NSString stringWithFormat:
				@"The checkpoint '%@' was committed, but its recovery metadata or lease could not be updated: %@",
				entry.recoverySession.checkpointURL.lastPathComponent ?: @"checkpoint", detail];
		} else {
			entry.recoveryError = error.localizedDescription ?:
				@"The checkpoint could not be written.";
		}
		MADCLIServeWriteError(requestID, MADCLIExitDatabaseUnreachable,
							  entry.recoveryError);
		return;
	}
	entry.recoveryCheckpointRevision = revision;
	entry.recoveryError = nil;
	MADCLIServeWriteResult(requestID, @{ @"session": entry.recoverySession.sessionID,
										 @"revision": @(revision),
										 @"sequence": @(entry.recoverySession.sequence),
										 @"bytes": @(entry.recoverySession.byteCount),
										 @"checkpoint": entry.recoverySession.checkpointURL.path ?: @"" });
}

static void MADCLIServeRecoveryDiscard(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADDocumentRecoveryStore *store = [MADDocumentRecoveryStore defaultStore];
	NSString *sessionID = [params[@"session"] isKindOfClass: [NSString class]] ? params[@"session"] : nil;
	MADCLIServeDocument *entry = nil;
	if (sessionID.length == 0) {
		entry = MADCLIServeLookup(params, documents, requestID);
		if (entry == nil) return;
		sessionID = entry.recoverySession.sessionID;
	} else if (params[@"handle"] != nil) {
		NSInteger handle = 0;
		if (!MADCLIServeParseHandle(params[@"handle"], &handle)) {
			MADCLIServeWriteStructuredError(requestID, MADCLIExitUsage, @"invalid_handle",
				@"handle must be a positive integer identifier.");
			return;
		}
		entry = documents[@(handle)];
		if (entry == nil) {
			MADCLIServeWriteMissingHandleError(requestID, handle);
			return;
		}
	} else {
		// A session id alone is enough to close a session this process owns;
		// another process's session is refused below.
		for (NSNumber *key in documents) {
			MADCLIServeDocument *candidate = documents[key];
			if ([candidate.recoverySession.sessionID isEqualToString: sessionID]) {
				entry = candidate;
				break;
			}
		}
	}
	if (sessionID.length == 0) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"recovery-discard needs a session id.");
		return;
	}
	NSError *error = nil;
	NSArray<MADRecoverySession *> *sessions = [store sessionsWithError: NULL];
	MADRecoverySession *target = nil;
	for (MADRecoverySession *session in sessions) {
		if ([session.sessionID isEqualToString: sessionID]) { target = session; break; }
	}
	if (target == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitBadDocument, @"No such recovery session.");
		return;
	}
	// A live lease belongs to an editor that may still be writing.  Only the
	// session this serve process owns may be discarded while live.
	if (target.live && ![entry.recoverySession.sessionID isEqualToString: sessionID]) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage,
							  @"The recovery session is in use by another process.");
		return;
	}
	MADRecoverySession *ownedTarget = target;
	if (entry != nil && entry.recoverySession != nil &&
		[entry.recoverySession.sessionID isEqualToString: sessionID]) {
		ownedTarget = entry.recoverySession;
	}
	if (![store discardSession: ownedTarget error: &error]) {
		MADCLIServeWriteError(requestID, MADCLIExitDatabaseUnreachable,
							  error.localizedDescription ?: @"The recovery session could not be discarded.");
		return;
	}
	if ([entry.recoverySession.sessionID isEqualToString: sessionID]) {
		entry.recoverySession = nil;
		entry.recoveryError = nil;
		entry.recoveryCheckpointRevision = 0;
		entry.recoveredFromSessionID = nil;
	}
	MADCLIServeWriteResult(requestID, @{ @"discarded": @YES, @"session": sessionID });
}

static void MADCLIServeRecoveryRecover(NSDictionary *params, id requestID) {
	NSString *sessionID = [params[@"session"] isKindOfClass: [NSString class]] ? params[@"session"] : nil;
	if (sessionID.length == 0) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"recovery-recover needs a session id.");
		return;
	}
	MADDocumentRecoveryStore *store = [MADDocumentRecoveryStore defaultStore];
	NSArray<MADRecoverySession *> *sessions = [store sessionsWithError: NULL];
	for (MADRecoverySession *session in sessions) {
		if (![session.sessionID isEqualToString: sessionID]) continue;
		if (session.checkpointURL == nil) {
			MADCLIServeWriteError(requestID, MADCLIExitBadDocument, @"The session has no readable checkpoint.");
			return;
		}
		MADCLIServeWriteResult(requestID, @{
			@"session": session.sessionID,
			@"name": session.displayName,
			@"sourcePath": session.sourceURL.path ?: [NSNull null],
			@"checkpoint": session.checkpointURL.path,
			@"revision": @(session.revision),
			@"bytes": @(session.byteCount),
		});
		return;
	}
	MADCLIServeWriteError(requestID, MADCLIExitBadDocument, @"No such recovery session.");
}

static void MADCLIServeRecoveryAdopt(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;
	NSString *sessionID = [params[@"session"] isKindOfClass: [NSString class]] ? params[@"session"] : nil;
	if (sessionID.length == 0) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"recovery-adopt needs a session id.");
		return;
	}
	if (![entry.document.document isKindOfClass: [MADHeadlessDocument class]]) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"This document cannot adopt a recovery session.");
		return;
	}
	MADDocumentRecoveryStore *store = [MADDocumentRecoveryStore defaultStore];
	MADRecoverySession *listed = nil;
	for (MADRecoverySession *candidate in [store sessionsWithError: NULL]) {
		if ([candidate.sessionID isEqualToString: sessionID]) { listed = candidate; break; }
	}
	if (listed == nil || listed.checkpointURL == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitBadDocument, @"No such recovery session.");
		return;
	}
	// A repeated adopt of the same source is a legitimate retry, not a second
	// working session.
	if (entry.recoverySession != nil && [entry.recoveredFromSessionID isEqualToString: sessionID]) {
		MADCLIServeWriteResult(requestID, @{
			@"session": entry.recoverySession.sessionID,
			@"recoveredFrom": sessionID,
			@"sourcePath": entry.sourceURL.path ?: [NSNull null],
			@"checkpoint": entry.recoverySession.checkpointURL.path ?: @"",
			@"revision": @(entry.recoverySession.revision),
			@"sequence": @(entry.recoverySession.sequence),
			@"dirty": @YES,
		});
		return;
	}
	if (![entry.sourceURL.path isEqualToString: listed.checkpointURL.path]) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage,
			@"Open the session's checkpoint before adopting it.");
		return;
	}
	// Adoption creates a separate working session seeded from the validated
	// checkpoint; the source session stays until that seed is durable.
	NSError *claimError = nil;
	MADRecoverySession *session = [store beginRecoveredSessionFromSession: listed
																	name: listed.displayName
																   error: &claimError];
	if (session == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage,
			claimError.localizedDescription ?: @"The recovery session could not be adopted.");
		return;
	}
	MADHeadlessDocument *document = (MADHeadlessDocument *)entry.document.document;
	if (entry.recoverySession != nil &&
		![entry.recoverySession.sessionID isEqualToString: session.sessionID]) {
		[store discardSession: entry.recoverySession error: NULL];
	}
	[document adoptWorkingSourceURL: session.sourceURL];
	[document.storeContext markAllLoadedObjectsChanged];
	entry.sourceURL = session.sourceURL;
	entry.sourceDigest = session.baseDigest;
	entry.recoveryStore = store;
	entry.recoverySession = session;
	entry.recoveredFromSessionID = sessionID;
	entry.recoveryCheckpointRevision = document.storeContext.changeRevision;
	entry.recoveryError = nil;
	MADCLIServeWriteResult(requestID, @{
		@"session": session.sessionID,
		@"recoveredFrom": sessionID,
		@"sourcePath": session.sourceURL.path ?: [NSNull null],
		@"checkpoint": session.checkpointURL.path,
		@"revision": @(session.revision),
		@"sequence": @(session.sequence),
		@"dirty": @YES,
	});
}

static void MADCLIServeCreateEmpty(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	NSError *error = nil;
	NSString *path = MADCLIServeStringParam(params, @"path", &error);
	if (path == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}
	if (!MADCLIServeHandleAllocatorHasCapacity()) {
		MADCLIServeWriteHandleExhausted(requestID);
		return;
	}
	NSURL *url = [NSURL fileURLWithPath: MADCLIResolveArgumentPath(path)];
	NSError *directoryError = nil;
	if (!MADFileSystemCreateDirectoryAtPath([url URLByDeletingLastPathComponent].path, YES, nil, &directoryError)) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage,
			[NSString stringWithFormat: @"create: cannot create %@: %@",
				[url URLByDeletingLastPathComponent].path, directoryError.localizedDescription]);
		return;
	}
	MADHeadlessDocument *document = [MADHeadlessDocument createEmptyDocumentAtURL: url error: &error];
	if (document == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitBadDocument, MADCLIDescriptionForError(error));
		return;
	}
	NSInteger handle = MADCLIServeAllocateHandle();
	MADCLIDocument *cliDocument = [[MADCLIDocument alloc] initWithDocument: document];
	MADCLIServeDocument *entry = [[MADCLIServeDocument alloc] init];
	entry.document = cliDocument;
	entry.sourceURL = url;
	entry.sourceDigest = MADCLIDocumentFingerprint(url, NULL);
	documents[@(handle)] = entry;
	MADCLIServeWriteResult(requestID, @{
		@"handle": @(handle),
		@"filename": url.lastPathComponent ?: @"",
		@"driver": MADCLIServeDriverName(document),
	});
}

static void MADCLIServeAddRoot(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;
	NSString *name = MADCLIServeOptionalString(params, @"name");
	if (name == nil) name = @"root";

	id <MADDocumentDataProtocol> document = entry.document.document;
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	if (model.rootQuery != nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"this document already has a composed root.");
		return;
	}
	RptqQuery *root = (RptqQuery *)[context insertObjectForEntity: NSStringFromClass([RptqQuery class]) identifier: 0];
	root.name = name;
	root.inDatabase = model.hasDatabaseSchemas.anyObject; // a placeholder so ordinary accessors resolve
	model.rootQuery = root;

	MADCLIServeWriteResult(requestID, MADCLIServeDocumentInfoDict(document));
}

static void MADCLIServeAddSource(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;
	NSString *name = MADCLIServeOptionalString(params, @"name");
	if (name == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"name must be a non-empty string.");
		return;
	}

	NSError *error = nil;
	MADCredential *credentials = nil;
	MADDatabaseConnection *connection = MADCLIServeBuildConnection(params, &credentials, &error);
	if (connection == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}

	MADDatabase *database = [MADDatabase newDatabaseWithConnection: connection];
	id dbHandle = [database connectWithConnection: connection credentals: credentials connectionError: &error];
	if (dbHandle == nil || error != nil) {
		MADCLIServeWriteError(requestID, MADCLIExitDatabaseUnreachable, MADCLIDescriptionForError(error));
		return;
	}
	NSArray <MADDatabaseTable *> *tables = [database getTablesFromConnection: dbHandle error: &error];
	if (tables == nil || error != nil) {
		[database closeConnection: dbHandle];
		MADCLIServeWriteError(requestID, MADCLIExitDatabaseUnreachable, MADCLIDescriptionForError(error));
		return;
	}
	NSMutableDictionary <NSString *, NSArray <MADDatabaseField *> *> *fieldsByTable = [NSMutableDictionary dictionary];
	for (MADDatabaseTable *table in tables) {
		if (table.name.length == 0) continue;
		NSArray <MADDatabaseField *> *fields = [database fieldsForTable: table.name connection: dbHandle error: NULL];
		if (fields != nil) fieldsByTable[table.name] = fields;
	}
	[database closeConnection: dbHandle];

	id <MADDocumentDataProtocol> document = entry.document.document;
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	NSSet *before = [model.hasDatabaseSchemas copy];
	[model storeDatabaseConnectionDefination: database forManagedObjectContext: context];

	RptqDatabase *newDatabase = nil;
	for (RptqDatabase *candidate in model.hasDatabaseSchemas) {
		if (![before containsObject: candidate]) { newDatabase = candidate; break; }
	}
	if (newDatabase == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"could not register the new source database.");
		return;
	}
	RptqQuery *newQuery = newDatabase.hasQueries.anyObject;
	newQuery.name = name;
	// A new source query owns its five structural sections from the start, so the
	// designer can author it immediately (per-node layout, store revision 4).
	[RptqDocumentSection createStructuralSectionsForQuery: newQuery managedObjectContext: context];

	for (MADDatabaseTable *table in tables) {
		NSArray <MADDatabaseField *> *fields = fieldsByTable[table.name];
		if (fields.count == 0) continue;
		RptqDatabaseSchemaTable *schemaTable = [RptqDatabaseSchemaTable newDatabaseSchemaTableFactoryForManagedObjectContext: context andTable: table];
		[newDatabase addHasTablesObject: schemaTable];
		NSMutableArray <RptqDatabaseSchemaField *> *schemaFields = [NSMutableArray arrayWithCapacity: fields.count];
		for (MADDatabaseField *field in fields) {
			[schemaFields addObject: [RptqDatabaseSchemaField newDatabaseSchemaFieldFactoryForManagedObjectContext: context andField: field]];
		}
		schemaTable.hasFields = [NSOrderedSet orderedSetWithArray: schemaFields];
	}

	MADCLIServeWriteResult(requestID, MADCLIServeDocumentInfoDict(document));
}

static void MADCLIServeAddUpstream(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;
	int64_t childID = [params[@"query"] isKindOfClass: [NSNumber class]] ? [params[@"query"] longLongValue] : 0;
	if (childID == 0) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"query must be the child query's id.");
		return;
	}

	id <MADDocumentDataProtocol> document = entry.document.document;
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	RptqQuery *root = model.rootQuery;
	if (root == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"this document has no composed root.");
		return;
	}
	RptqQuery *child = (RptqQuery *)[context objectForEntity: NSStringFromClass([RptqQuery class]) identifier: childID];
	if (child == nil || child == root) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, [NSString stringWithFormat: @"no child query %lld.", childID]);
		return;
	}
	for (RptqQueryTable *existing in root.hasQueryTables) {
		if (existing.upstreamQuery == child) {
			MADCLIServeWriteResult(requestID, MADCLIServeQueryModelDict(document, root)); // already an input
			return;
		}
	}

	RptqQueryTable *table = (RptqQueryTable *)[context insertObjectForEntity: NSStringFromClass([RptqQueryTable class]) identifier: 0];
	table.inQuery = root;
	table.upstreamQuery = child;
	NSMutableSet <RptqQueryField *> *fields = [NSMutableSet set];
	for (RptqQueryTable *sourceTable in child.hasQueryTables) {
		for (RptqQueryField *sourceField in sourceTable.hasQueryFields) {
			if (sourceField.databaseSchemaField == nil) continue;
			RptqQueryField *qf = [RptqQueryField newQueryField: context];
			qf.inQueryTable = table;
			qf.databaseSchemaField = sourceField.databaseSchemaField;
			[fields addObject: qf];
		}
	}
	table.hasQueryFields = fields;
	[root addHasQueryTablesObject: table];

	MADCLIServeWriteResult(requestID, MADCLIServeQueryModelDict(document, root));
}

static void MADCLIServeImportChild(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;
	NSString *path = MADCLIServeOptionalString(params, @"path");
	if (path == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"path must be a non-empty string.");
		return;
	}
	NSString *name = MADCLIServeOptionalString(params, @"name");

	id <MADDocumentDataProtocol> document = entry.document.document;
	NSURL *sourceURL = [NSURL fileURLWithPath: MADCLIResolveArgumentPath(path)];
	NSError *error = nil;
	MADHeadlessDocument *source = [MADHeadlessDocument documentWithContentsOfURL: sourceURL error: &error];
	if (source == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitBadDocument, MADCLIDescriptionForError(error));
		return;
	}
	RptqStoreContext *sourceContext = source.storeContext;
	if (sourceContext == nil || ![sourceContext loadAllWithError: &error]) {
		MADCLIServeWriteError(requestID, MADCLIExitBadDocument, MADCLIDescriptionForError(error));
		return;
	}
	RptqQuery *imported = [document.storeContext importQueryGraphFromContext: sourceContext
														relativePathBaseURL: sourceURL
																	   error: &error];
	if (imported == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitBadDocument, MADCLIDescriptionForError(error));
		return;
	}
	if (name.length > 0) imported.name = name;

	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	RptqQuery *root = model.rootQuery;
	if (root == nil) {
		root = (RptqQuery *)[document.storeContext insertObjectForEntity: NSStringFromClass([RptqQuery class]) identifier: 0];
		root.name = @"root";
		root.inDatabase = model.hasDatabaseSchemas.anyObject;
		model.rootQuery = root;
	}
	RptqQueryTable *table = [model addChildQuery: imported error: &error];
	if (table == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}

	MADCLIServeWriteResult(requestID, MADCLIServeDocumentInfoDict(document));
}

static void MADCLIServeConvert(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;
	NSString *childName = MADCLIServeOptionalString(params, @"childName");
	id <MADDocumentDataProtocol> document = entry.document.document;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	NSError *error = nil;
	RptqQuery *root = [model convertToCompositionWithChildName: childName error: &error];
	if (root == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}
	MADCLIServeWriteResult(requestID, MADCLIServeDocumentInfoDict(document));
}

static void MADCLIServeSetRootOutputs(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;
	id <MADDocumentDataProtocol> document = entry.document.document;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	RptqQuery *root = model.rootQuery;
	if (root == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"this document has no composed root.");
		return;
	}
	NSArray *outputs = [params[@"outputs"] isKindOfClass: [NSArray class]] ? params[@"outputs"] : nil;
	if (outputs == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"outputs must be an array.");
		return;
	}

	for (RptqQueryTable *table in root.hasQueryTables) {
		for (RptqQueryField *field in table.hasQueryFields) {
			field.outputKey = nil;
			field.outputIndex = 0;
		}
	}

	int64_t index = 0;
	for (NSDictionary *item in outputs) {
		if (![item isKindOfClass: [NSDictionary class]]) continue;
		int64_t fieldID = [item[@"field"] isKindOfClass: [NSNumber class]] ? [item[@"field"] longLongValue] : 0;
		NSString *key = [item[@"key"] isKindOfClass: [NSString class]] ? item[@"key"] : nil;
		if (fieldID == 0 || key.length == 0) {
			MADCLIServeWriteError(requestID, MADCLIExitUsage, @"each output needs a field and a key.");
			return;
		}
		RptqQueryField *field = (RptqQueryField *)[document.storeContext objectForEntity: NSStringFromClass([RptqQueryField class]) identifier: fieldID];
		if (field == nil) {
			MADCLIServeWriteError(requestID, MADCLIExitUsage, [NSString stringWithFormat: @"unknown query field %lld.", (long long)fieldID]);
			return;
		}
		field.outputKey = key;
		field.outputIndex = index++;
	}

	MADCLIServeWriteResult(requestID, MADCLIServeQueryModelDict(document, root));
}

#pragma mark - SQL entry (Phase 6b)

/// Parses `sql` and resolves it against the document's schema (and, when `apply`, runs the
/// compiler).  Returns the plan, or nil with `outError` -- the same MADSQLParser →
/// MADSQLStatementResolver → MADSQLQueryCompiler path the Mac's SQL editor takes.
static MADSQLQueryPlan *MADCLIServeCompileSQL(id <MADDocumentDataProtocol> document, RptqQuery *query, NSString *sql, BOOL apply, NSError **outError) {
	if ([query isComposing]) {
		if (outError) *outError = MADCLIServeUsageError(@"SQL editing is not supported for a composed node.");
		return nil;
	}
	RptqStoreContext *context = document.storeContext;
	RptqDatabase *database = query.inDatabase;
	if (database == nil) {
		if (outError) *outError = MADCLIServeUsageError(@"this query has no source database to compile SQL against.");
		return nil;
	}

	NSMutableDictionary <NSString *, NSArray <NSString *> *> *schema = [NSMutableDictionary dictionary];
	for (RptqDatabaseSchemaTable *table in database.hasTables) {
		if (table.name.length == 0) continue;
		NSMutableArray <NSString *> *columns = [NSMutableArray array];
		for (RptqDatabaseSchemaField *field in table.hasFields) {
			if (field.name.length > 0) [columns addObject: field.name];
		}
		schema[table.name] = columns;
	}

	NSError *error = nil;
	MADSQLParser *parser = [[MADSQLParser alloc] initWithSQL: sql
									identifierQuoteCharacters: [MADDatabase identifierQuoteCharacters]
													   schema: schema];
	MADSQLStatement *statement = [parser parseStatement: &error];
	if (statement == nil) {
		if (outError) *outError = error;
		return nil;
	}

	MADSQLStatementResolver *resolver = [[MADSQLStatementResolver alloc] initWithStatement: statement database: database];
	MADSQLQueryPlan *plan = [resolver resolveWithError: &error];
	if (plan == nil) {
		if (outError) *outError = error;
		return nil;
	}

	if (apply) {
		id <MADSQLQueryDocument> qdoc = MADCLIServeQueryDocument(document);
		if (qdoc == nil) {
			if (outError) *outError = MADCLIServeUsageError(@"the document cannot edit its query.");
			return nil;
		}
		MADSQLQueryCompiler *compiler = [[MADSQLQueryCompiler alloc] initWithPlan: plan
																		  document: qdoc
																			 query: query
																		   context: context];
		if (![compiler applyWithError: &error]) {
			if (outError) *outError = error;
			return nil;
		}
	}

	return plan;
}

static NSDictionary *MADCLIServeCompileResult(MADSQLQueryPlan *plan) {
	return @{
		@"tables": @(plan.tables.count),
		@"links": @(plan.links.count),
		@"predicates": @(plan.predicates.count),
		@"groups": @(plan.groups.count),
	};
}

static void MADCLIServeValidateSQL(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	NSError *error = nil;
	NSString *sql = MADCLIServeStringParam(params, @"sql", &error);
	if (sql == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}

	id <MADDocumentDataProtocol> document = entry.document.document;
	NSError *resolveError = nil;
	RptqQuery *query = MADCLIServeResolveQuery(document, params, &resolveError);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(resolveError));
		return;
	}

	NSError *compileError = nil;
	MADSQLQueryPlan *plan = MADCLIServeCompileSQL(document, query, sql, NO, &compileError);
	if (plan == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitQueryFailed, MADCLIDescriptionForError(compileError));
		return;
	}
	MADCLIServeWriteResult(requestID, MADCLIServeCompileResult(plan));
}

static void MADCLIServeApplySQL(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	NSError *error = nil;
	NSString *sql = MADCLIServeStringParam(params, @"sql", &error);
	if (sql == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}

	id <MADDocumentDataProtocol> document = entry.document.document;
	NSError *resolveError = nil;
	RptqQuery *query = MADCLIServeResolveQuery(document, params, &resolveError);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(resolveError));
		return;
	}

	NSError *compileError = nil;
	MADSQLQueryPlan *plan = MADCLIServeCompileSQL(document, query, sql, YES, &compileError);
	if (plan == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitQueryFailed, MADCLIDescriptionForError(compileError));
		return;
	}
	MADCLIServeWriteResult(requestID, MADCLIServeCompileResult(plan));
}

#pragma mark - Report layout (Phase 6c)

/// The report's sections in the order the designer draws them — the same order
/// MADMacDocument -orderedSections yields: Report Header, Page Header, Group Headers,
/// Detail, Group Footers, Page Footer, Report Footer.
static NSArray <RptqDocumentSection *> *MADCLIServeOrderedSections(id <MADDocumentDataProtocol> document, RptqQuery *query) {
	RptqDocument *doc = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	if (query == nil) query = doc.rootQuery ?: doc.defaultDatabase.defaultQuery;
	return [query orderedLayoutSectionsForDocument: doc];
}

/// The English band title, matching MADMacDocument -displayTitleForSection: (localization is 6e).
static NSString *MADCLIServeSectionTitle(RptqDocumentSection *section) {
	switch (section.type) {
		case MADDocumentSectionTypeReportHeader: return @"Report Header";
		case MADDocumentSectionTypePageHeader: return @"Page Header";
		case MADDocumentSectionTypeBody: return @"Report Detail";
		case MADDocumentSectionTypePageFooter: return @"Page Footer";
		case MADDocumentSectionTypeReportFooter: return @"Report Footer";
		case MADDocumentSectionTypeGroupHeader: {
			NSString *field = [section.inGroup fieldNameNice];
			return field.length > 0 ? [NSString stringWithFormat: @"Group Header (%@)", field] : @"Group Header";
		}
		case MADDocumentSectionTypeGroupFooter: {
			NSString *field = [section.inGroup fieldNameNice];
			return field.length > 0 ? [NSString stringWithFormat: @"Group Footer (%@)", field] : @"Group Footer";
		}
		default: return @"Section";
	}
}

/// The designer's "interface height" — the value the inspector edits and that
/// setInterfaceHeight: stores as layoutHeight (height is layoutHeight + 44).
static double MADCLIServeSectionHeight(RptqDocumentSection *section) {
	double h = section.layoutHeight;
	if (h < 1.0) h = MAX(36.0, section.height - 44.0);
	return h;
}

/// The authoritative section-local frame, as the Mac's elementRectInSectionContent: reads it.
static CGRect MADCLIServeElementRect(RptqDocumentElement *element) {
	CGFloat x = 0.0, y = 0.0, w = 120.0, h = 22.0;
	if (element.rect && element.rect.origin) {
		x = element.rect.origin.x;
		y = element.rect.origin.y;
	}
	if (x == 0.0 && y == 0.0 && element.dropPoint && (element.dropPoint.x != 0.0 || element.dropPoint.y != 0.0)) {
		x = element.dropPoint.x;
		y = element.dropPoint.y;
	}
	if (element.rect && element.rect.size) {
		if (element.rect.size.width > 0.0) w = element.rect.size.width;
		if (element.rect.size.height > 0.0) h = element.rect.size.height;
	}
	return CGRectMake(x, y, w, h);
}

static void MADCLIServeSetElementOrigin(RptqDocumentElement *element, double x, double y) {
	[element setOriginPoint: CGPointMake(x, y)];
	if (element.dropPoint) {
		element.dropPoint.x = (float)x;
		element.dropPoint.y = (float)y;
	}
}

/// Grows the section's stored height when an element's bottom extends past it, mirroring the
/// Mac's attachElement:/moveElement:toSection:atOrigin: auto-grow so a low-placed element is
/// not clipped by the stored layout height.
static void MADCLIServeGrowSectionForElement(RptqDocumentSection *section, RptqDocumentElement *element) {
	CGRect rect = MADCLIServeElementRect(element);
	if (rect.origin.y + rect.size.height + 6.0 > section.layoutHeight) {
		[section setInterfaceHeight: ceil(rect.origin.y + rect.size.height + 8.0)];
	}
}

static RptqDocumentSection *MADCLIServeSectionForElement(id <MADDocumentDataProtocol> document, RptqQuery *query, RptqDocumentElement *element) {
	if (element.inSectionRow && element.inSectionRow.inSection) return element.inSectionRow.inSection;
	for (RptqDocumentSection *section in MADCLIServeOrderedSections(document, query)) {
		for (RptqDocumentSectionRows *row in section.hasRows) {
			if ([row.hasObjects containsObject: element]) return section;
		}
	}
	return nil;
}

/// YES when the section is part of the query's own layout (its five structural sections
/// or its group bands), so a cross-node section id cannot touch another node.
static BOOL MADCLIServeSectionBelongsToQuery(id <MADDocumentDataProtocol> document, RptqQuery *query, RptqDocumentSection *section) {
	if (section == nil || query == nil) return NO;
	RptqDocument *doc = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	for (RptqDocumentSection *candidate in [query orderedLayoutSectionsForDocument: doc]) {
		if (candidate == section) return YES;
	}
	return NO;
}

static BOOL MADCLIServeElementBelongsToQuery(id <MADDocumentDataProtocol> document, RptqQuery *query, RptqDocumentElement *element) {
	if (element == nil || query == nil) return NO;
	return MADCLIServeSectionBelongsToQuery(document, query, element.inSectionRow.inSection);
}

static RptqQueryField *MADCLIServeFirstQueryField(RptqQuery *query) {
	for (RptqQueryTable *table in query.hasQueryTables) {
		for (RptqQueryField *field in table.hasQueryFields) {
			return field;
		}
	}
	return nil;
}

static BOOL MADCLIServeNumericFormatLocaleIsValid(NSString *locale) {
	if (locale.length == 0 || locale.length > 128) return NO;
	NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
		@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_@.-;="];
	return [locale rangeOfCharacterFromSet: allowed.invertedSet].location == NSNotFound;
}

static BOOL MADCLIServeParseNumericFormat(id raw, BOOL *outReset, BOOL *outEnabled,
										 int64_t *outDecimalCount, NSString **outLocale, NSString **error) {
	if (outReset != NULL) *outReset = NO;
	if (outEnabled != NULL) *outEnabled = NO;
	if (outDecimalCount != NULL) *outDecimalCount = 0;
	if (outLocale != NULL) *outLocale = nil;
	if (raw == nil) {
		if (error != NULL) *error = @"numericFormat is required.";
		return NO;
	}
	if (raw == [NSNull null]) {
		if (outReset != NULL) *outReset = YES;
		return YES;
	}
	if (![raw isKindOfClass: [NSDictionary class]]) {
		if (error != NULL) *error = @"numericFormat must be an object or null.";
		return NO;
	}
	NSDictionary *dictionary = raw;
	NSSet *known = [NSSet setWithArray: @[ @"enabled", @"decimalCount", @"locale" ]];
	for (NSString *member in dictionary) {
		if (![known containsObject: member]) {
			if (error != NULL) *error = [NSString stringWithFormat: @"Unknown numericFormat member '%@'.", member];
			return NO;
		}
	}
	id enabledValue = dictionary[@"enabled"];
	if (enabledValue == nil || ![enabledValue isKindOfClass: [NSNumber class]] ||
		!MADNumberIsBoolean((NSNumber *)enabledValue)) {
		if (error != NULL) *error = @"numericFormat.enabled must be a boolean.";
		return NO;
	}
	id decimalCountValue = dictionary[@"decimalCount"];
	if (decimalCountValue == nil || ![decimalCountValue isKindOfClass: [NSNumber class]] ||
		MADNumberIsBoolean((NSNumber *)decimalCountValue)) {
		if (error != NULL) *error = @"numericFormat.decimalCount must be an integer from 0 to 38.";
		return NO;
	}
	double countValue = [(NSNumber *)decimalCountValue doubleValue];
	if (!isfinite(countValue) || countValue != floor(countValue) ||
		countValue < 0.0 || countValue > 38.0) {
		if (error != NULL) *error = @"numericFormat.decimalCount must be an integer from 0 to 38.";
		return NO;
	}
	id localeValue = dictionary[@"locale"];
	if (localeValue != nil) {
		if (![localeValue isKindOfClass: [NSString class]] ||
			!MADCLIServeNumericFormatLocaleIsValid((NSString *)localeValue)) {
			if (error != NULL) *error = @"numericFormat.locale must be a non-empty locale identifier.";
			return NO;
		}
	}
	if (outEnabled != NULL) *outEnabled = [(NSNumber *)enabledValue boolValue];
	if (outDecimalCount != NULL) *outDecimalCount = (int64_t)countValue;
	if (outLocale != NULL) *outLocale = localeValue != nil ? (NSString *)localeValue : nil;
	return YES;
}

static void MADCLIServeApplyNumericFormat(RptqDocumentElement *element, BOOL reset, BOOL enabled,
										  int64_t decimalCount, NSString *locale, RptqStoreContext *context) {
	if (element == nil) return;
	RptqNumericFormat *format = element.numericFormat;
	if (format == nil) {
		format = (RptqNumericFormat *)[context insertObjectForEntity:NSStringFromClass([RptqNumericFormat class]) identifier:0];
		element.numericFormat = format;
	}
	if (reset) {
		format.enabled = NO;
		format.decimalCount = 0;
		format.locale = nil;
		return;
	}
	format.enabled = enabled;
	format.decimalCount = decimalCount;
	format.locale = locale.length > 0 ? (id)locale : nil;
}

static id MADCLIServeNumericFormatObject(RptqNumericFormat *format) {
	if (format == nil) return [NSNull null];
	NSMutableDictionary *object = [NSMutableDictionary dictionary];
	object[@"enabled"] = @(format.enabled);
	object[@"decimalCount"] = @(format.decimalCount);
	id locale = format.locale;
	NSString *identifier = nil;
	if ([locale isKindOfClass: [NSString class]]) identifier = (NSString *)locale;
	else if ([locale isKindOfClass: [NSLocale class]]) identifier = ((NSLocale *)locale).localeIdentifier;
	if (identifier.length > 0) object[@"locale"] = identifier;
	return [object copy];
}

static NSDictionary *MADCLIServeElementDict(RptqDocumentElement *element, int64_t sectionId) {
	CGRect rect = MADCLIServeElementRect(element);

	NSString *text = @"";
	int64_t fieldID = 0;
	NSString *tableID = @"";
	NSString *columnID = @"";
	int16_t functionType = 0;
	int16_t groupType = 0;
	int32_t groupNumber = 0;
	NSInteger aggregateInputType = MTAggregateFunctionInputTypeField;
	NSDictionary *aggregateFormulaInfo = nil;
	NSDictionary *barcodeInfo = nil;
	NSDictionary *imageInfo = nil;

	if ([element isKindOfClass: [RptqDocumentElementLabel class]]) {
		text = ((RptqDocumentElementLabel *)element).text ?: @"";
	} else if ([element isKindOfClass: [RptqDocumentElementLabelDataField class]]) {
		RptqDocumentElementLabelDataField *df = (RptqDocumentElementLabelDataField *)element;
		text = df.text ?: @"";
		tableID = df.tableID ?: @"";
		columnID = df.fieldID ?: @"";
		if (df.referencesQueryField) fieldID = df.referencesQueryField.identifier;
	} else if ([element isKindOfClass: [RptqDocumentElementBarcode class]]) {
		RptqDocumentElementBarcode *bc = (RptqDocumentElementBarcode *)element;
		if (bc.useStaticInput1) text = bc.inputStatic1 ?: @"";
		if (bc.referencesField1) fieldID = bc.referencesField1.identifier;

		// A sample symbol for the designer's canvas, so the Windows composer shows
		// the barcode the options actually produce rather than a placeholder.
		NSString *sample = (bc.useStaticInput1 && bc.inputStatic1.length > 0)
			? bc.inputStatic1
			: (bc.referencesField1.databaseSchemaField.name ?: @"1234567890");
		MADBarcode *drawing = [MADBarcode newBarcode:bc input1:sample input2:@""];
		NSData *preview = [drawing renderedPNGData];
		barcodeInfo = @{
			@"type": @(bc.barcodeType),
			@"name": [MADBarcode newBarcodeNameForType: barcodeTypeForInt(bc.barcodeType)] ?: @"",
			@"humanReadable": @(bc.humanReadable),
			@"borderStyle": @(bc.barcodeBorderStyle),
			@"useStaticInput": @(bc.useStaticInput1),
			@"staticInput": bc.inputStatic1 ?: @"",
			@"field": @(bc.referencesField1 ? bc.referencesField1.identifier : 0),
			@"payloadMode": @(bc.payloadMode),
			@"useStaticInput2": @(bc.useStaticInput2),
			@"staticInput2": bc.inputStatic2 ?: @"",
			@"field2": @(bc.referencesField2 ? bc.referencesField2.identifier : 0),
			@"preview": [preview base64EncodedStringWithOptions: 0] ?: @"",
		};
	} else if ([element isKindOfClass: [RptqDocumentElementImage class]]) {
		// The picture itself, in the store's PNG wire format, so the designer's
		// canvas can show what will print. A field-backed PNG keeps its
		// presentation mode and field binding alongside the (empty) embedded bytes.
		RptqDocumentElementImage *img = (RptqDocumentElementImage *)element;
		NSData *png = img.pngData;
		if (img.referencesField) fieldID = img.referencesField.identifier;
		imageInfo = @{
			@"data": [png base64EncodedStringWithOptions: 0] ?: @"",
			@"presentation": @(img.presentation),
			@"field": @(img.referencesField ? img.referencesField.identifier : 0),
		};
	} else if ([element isKindOfClass: [RptqDocumentElementAggregate class]]) {
		RptqDocumentElementAggregate *agg = (RptqDocumentElementAggregate *)element;
		functionType = (int16_t)agg.functionType;
		groupType = (int16_t)agg.groupType;
		groupNumber = agg.groupNumber;
		if (agg.aggregateField) fieldID = agg.aggregateField.identifier;
		if (agg.aggregateField == nil && agg.aggregateFunction != nil) {
			aggregateInputType = MTAggregateFunctionInputTypeFormula;
			RptqDocumentElementFormula *formula = agg.aggregateFunction;
			aggregateFormulaInfo = @{
				@"id": @(formula.identifier),
				@"name": formula.name ?: @"",
				@"source": formula.source ?: @"",
				@"functionScope": @(formula.functionScope),
				@"functionType": @(formula.functionType),
				@"inputType": @(formula.inputType),
				@"resultType": @(formula.resultType),
			};
		}
	}

	CGFloat borderTop = 0.0, borderBottom = 0.0, borderLeft = 0.0, borderRight = 0.0;
	if (element.border && element.border.width) {
		RptqDirectionalAsymmetry *bw = element.border.width;
		borderTop = bw.top; borderBottom = bw.bottom; borderLeft = bw.left; borderRight = bw.right;
	}
	CGFloat padding = element.padding ? element.padding.left : 0.0;
	CGFloat margin = element.margin ? element.margin.left : 0.0;

	BOOL bold = NO, italic = NO, underline = NO, strikethrough = NO;
	if (element.textStyle) {
		bold = element.textStyle.bold;
		italic = element.textStyle.italic;
		underline = element.textStyle.underline;
		strikethrough = element.textStyle.strikethrough;
	}
	int16_t hAlign = element.alignment ? element.alignment.horizontal : MADHorizontalAlignmentLeft;
	int16_t vAlign = element.alignment ? element.alignment.vertical : MADVerticalAlignmentCenter;

	NSMutableDictionary *dictionary = [@{
		@"id": @(element.identifier),
		@"type": @(element.type),
		@"section": @(sectionId),
		@"x": @(rect.origin.x), @"y": @(rect.origin.y),
		@"w": @(rect.size.width), @"h": @(rect.size.height),
		@"text": text,
		@"field": @(fieldID),
		@"table": tableID,
		@"column": columnID,
		@"function": @(functionType),
		@"scope": @(groupType),
		@"group": @(groupNumber),
		@"fontname": element.fontname ?: @"",
		@"fontsize": @(element.fontsize),
		@"bold": @(bold), @"italic": @(italic), @"underline": @(underline), @"strikethrough": @(strikethrough),
		@"hAlign": @(hAlign), @"vAlign": @(vAlign),
		@"borderTop": @(borderTop), @"borderBottom": @(borderBottom),
		@"borderLeft": @(borderLeft), @"borderRight": @(borderRight),
		@"padding": @(padding), @"margin": @(margin),
	} mutableCopy];
	// Only a barcode, image or aggregate element carries its nested/input
	// member; every other element's shape is exactly what it was.
	if (barcodeInfo != nil) dictionary[@"barcode"] = barcodeInfo;
	if (imageInfo != nil) dictionary[@"image"] = imageInfo;
	if ([element isKindOfClass: [RptqDocumentElementAggregate class]]) {
		dictionary[@"inputType"] = @(aggregateInputType);
		dictionary[@"formula"] = aggregateFormulaInfo ?: [NSNull null];
	}
	dictionary[@"numericFormat"] = MADCLIServeNumericFormatObject(element.numericFormat);
	return dictionary;
}

static NSDictionary *MADCLIServeLayoutModelDict(id <MADDocumentDataProtocol> document, RptqQuery *query) {
	RptqDocument *doc = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	if (query == nil) query = doc.rootQuery ?: doc.defaultDatabase.defaultQuery;

	NSMutableArray <NSDictionary *> *sections = [NSMutableArray array];
	NSMutableArray <NSDictionary *> *elements = [NSMutableArray array];
	for (RptqDocumentSection *section in MADCLIServeOrderedSections(document, query)) {
		NSString *groupField = nil;
		if (section.type == MADDocumentSectionTypeGroupHeader || section.type == MADDocumentSectionTypeGroupFooter) {
			groupField = [section.inGroup fieldNameNice];
		}
		[sections addObject: @{
			@"id": @(section.identifier),
			@"type": @(section.type),
			@"title": MADCLIServeSectionTitle(section),
			@"height": @(MADCLIServeSectionHeight(section)),
			@"visible": @(section.visibility),
			@"pageBreak": @([section producesFormFeed]),
			@"groupField": groupField.length > 0 ? groupField : [NSNull null],
		}];
		for (RptqDocumentSectionRows *row in section.hasRows) {
			for (RptqDocumentElement *element in row.hasObjects) {
				[elements addObject: MADCLIServeElementDict(element, section.identifier)];
			}
		}
	}

	NSMutableArray <NSDictionary *> *fields = [NSMutableArray array];
	if ([query isComposing]) {
		// A composing node's (root or non-root composer) designer field list is its
		// ordered outputs (by outputKey), so a placed data field binds to a persisted
		// output key rather than a source alias.
		NSArray <RptqQueryField *> *outputs = [query orderedOutputFieldsWithError: NULL] ?: @[];
		for (RptqQueryField *field in outputs) {
			NSString *name = field.outputKey ?: (field.databaseSchemaField.name ?: @"");
			NSString *table = field.inQueryTable.upstreamQuery.name ?: @"";
			[fields addObject: @{ @"id": @(field.identifier), @"name": name, @"table": table, @"display": name }];
		}
	} else {
		NSMutableArray <RptqQueryTable *> *tables = [[query.hasQueryTables allObjects] mutableCopy];
		[tables sortUsingDescriptors: @[[NSSortDescriptor sortDescriptorWithKey: @"dropIndex" ascending: YES]]];
		NSSortDescriptor *byName = [NSSortDescriptor sortDescriptorWithKey: @"databaseSchemaField.name"
																 ascending: YES
																  selector: @selector(localizedCaseInsensitiveCompare:)];
		for (RptqQueryTable *table in tables) {
			NSString *alias = table.alias.length > 0 ? table.alias : (table.databaseSchemaTable.name ?: @"");
			NSArray <RptqQueryField *> *sorted = [[table.hasQueryFields allObjects] sortedArrayUsingDescriptors: @[byName]];
			for (RptqQueryField *field in sorted) {
				NSString *name = field.databaseSchemaField.name ?: @"";
				[fields addObject: @{
					@"id": @(field.identifier),
					@"name": name,
					@"table": alias,
					@"display": [NSString stringWithFormat: @"%@.%@", alias, name],
				}];
			}
		}
	}

	return @{
		@"paperSize": @(doc.papersize),
		@"sections": sections,
		@"elements": elements,
		@"fields": fields,
	};
}

static void MADCLIServeLayoutModel(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;
	NSError *error = nil;
	RptqQuery *query = MADCLIServeResolveLayoutQuery(entry.document.document, params, &error);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(error));
		return;
	}
	// A legacy revision-3 leaf has no sections; materialize its five empty sections so
	// the client always has section ids to author against (persisted by the next save).
	[query ensureStructuralSectionsInContext: entry.document.document.storeContext];
	MADCLIServeWriteResult(requestID, MADCLIServeLayoutModelDict(entry.document.document, query));
}

// The symbologies the designer's picker offers: MADBarcode's own name table, so
// the Windows composer cannot drift from the Apple one.
static void MADCLIServeBarcodeTypes(id requestID) {
	NSDictionary <NSNumber *, NSString *> *names = [MADBarcode newDictionaryNames] ?: @{};
	NSArray <NSNumber *> *keys = [names.allKeys sortedArrayUsingComparator: ^NSComparisonResult(NSNumber *a, NSNumber *b) {
		return [names[a] localizedCaseInsensitiveCompare: names[b]];
	}];

	NSMutableArray <NSDictionary *> *types = [NSMutableArray arrayWithCapacity: keys.count];
	for (NSNumber *key in keys) {
		[types addObject: @{ @"id": key, @"name": names[key] }];
	}
	MADCLIServeWriteResult(requestID, @{ @"types": types });
}

static void MADCLIServeEnsureFirstRow(RptqDocumentSection *section, RptqStoreContext *context) {
	if (section.hasRows.count > 0) return;
	RptqDocumentSectionRows *row = (RptqDocumentSectionRows *)[context insertObjectForEntity: NSStringFromClass([RptqDocumentSectionRows class]) identifier: 0];
	row.rowNumber = 0;
	row.layoutHeight = MAX(40.0, section.layoutHeight);
	row.inSection = section;
	[section addHasRowsFixed: row];
}

static void MADCLIServeAddElement(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	NSString *kind = MADCLIServeOptionalString(params, @"kind");
	int64_t sectionID = [params[@"section"] isKindOfClass: [NSNumber class]] ? [params[@"section"] longLongValue] : 0;
	double x = [params[@"x"] isKindOfClass: [NSNumber class]] ? [params[@"x"] doubleValue] : 0.0;
	double y = [params[@"y"] isKindOfClass: [NSNumber class]] ? [params[@"y"] doubleValue] : 0.0;
	if (kind == nil || sectionID == 0) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"add-element needs a kind and a section.");
		return;
	}

	id <MADDocumentDataProtocol> document = entry.document.document;
	NSError *queryError = nil;
	RptqQuery *query = MADCLIServeResolveLayoutQuery(document, params, &queryError);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(queryError));
		return;
	}
	[query ensureStructuralSectionsInContext: document.storeContext];
	RptqStoreContext *context = document.storeContext;
	RptqDocumentSection *section = (RptqDocumentSection *)[context objectForEntity: NSStringFromClass([RptqDocumentSection class]) identifier: sectionID];
	if (section == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, [NSString stringWithFormat: @"unknown section %lld.", sectionID]);
		return;
	}
	if (!MADCLIServeSectionBelongsToQuery(document, query, section)) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, [NSString stringWithFormat: @"section %lld is not part of query %lld's layout.", sectionID, query.identifier]);
		return;
	}
	RptqDocumentElement *element = nil;
	double w = 120.0, h = 22.0;
	if ([kind isEqualToString: @"label"]) {
		RptqDocumentElementLabel *lbl = (RptqDocumentElementLabel *)[context insertObjectForEntity: NSStringFromClass([RptqDocumentElementLabel class]) identifier: 0];
		lbl.type = (int16_t)MADPrintPageElementTypeLabelStatic;
		lbl.text = @"Static Label";
		w = 124.0; h = 22.0;
		element = lbl;
	} else if ([kind isEqualToString: @"data-field"]) {
		RptqDocumentElementLabelDataField *df = (RptqDocumentElementLabelDataField *)[context insertObjectForEntity: NSStringFromClass([RptqDocumentElementLabelDataField class]) identifier: 0];
		df.type = (int16_t)MADPrintPageElementTypeLabelDynamic;
		RptqQueryField *bound = MADCLIServeFirstQueryField(query);
		if (bound) {
			df.referencesQueryField = bound;
			df.fieldID = bound.databaseSchemaField.name;
			df.tableID = bound.inQueryTable.alias ?: bound.inQueryTable.databaseSchemaTable.name;
			df.text = [NSString stringWithFormat: @"[%@.%@]", df.tableID ?: @"", df.fieldID ?: @""];
		} else {
			df.text = @"[Data Field]";
		}
		w = 140.0; h = 22.0;
		element = df;
	} else if ([kind isEqualToString: @"aggregate"]) {
		MTAggregateGroupByType aggregateGroupType = MTAggregateGroupByTypeReport;
		int32_t aggregateGroupNumber = 0;
		if (section.type == MADDocumentSectionTypeGroupHeader || section.type == MADDocumentSectionTypeGroupFooter) {
			// The renderer addresses group levels from zero; a group section knows
			// its group, and the sorted order is the level order.  Reject an
			// unresolved owning group instead of silently choosing level zero.
			NSArray<RptqQueryGroup *> *groups = [query sortedQueryGroups];
			NSUInteger level = section.inGroup != nil ? [groups indexOfObject: section.inGroup] : NSNotFound;
			if (level == NSNotFound) {
				MADCLIServeWriteError(requestID, MADCLIExitUsage, @"The selected group band is not attached to a group of this query; restore the grouping before adding a group aggregate.");
				return;
			}
			aggregateGroupType = MTAggregateGroupByTypeSection;
			aggregateGroupNumber = (int32_t)level;
		} else if (section.type == MADDocumentSectionTypePageHeader || section.type == MADDocumentSectionTypePageFooter) {
			aggregateGroupType = MTAggregateGroupByTypePage;
		}
		RptqDocumentElementAggregate *agg = (RptqDocumentElementAggregate *)[context insertObjectForEntity: NSStringFromClass([RptqDocumentElementAggregate class]) identifier: 0];
		agg.type = (int16_t)MADPrintPageElementTypeAggregate;
		agg.functionType = MTAggregateFunctionTypeSum;
		agg.groupType = aggregateGroupType;
		agg.groupNumber = aggregateGroupNumber;
		agg.aggregateField = MADCLIServeFirstQueryField(query);
		w = 144.0; h = 22.0;
		element = agg;
	} else if ([kind isEqualToString: @"image"]) {
		// The PNG arrives as base64, the same encoding the snapshot uses; decode
		// before inserting so a malformed request leaves no half-made element.
		NSData *png = nil;
		NSString *dataString = MADCLIServeOptionalString(params, @"data");
		if (dataString.length > 0) {
			png = [[NSData alloc] initWithBase64EncodedString: dataString options: 0];
			if (png == nil) {
				MADCLIServeWriteError(requestID, MADCLIExitUsage, @"data is not valid base64.");
				return;
			}
		}
		RptqDocumentElementImage *img = (RptqDocumentElementImage *)[context insertObjectForEntity: NSStringFromClass([RptqDocumentElementImage class]) identifier: 0];
		img.type = (int16_t)MADPrintPageElementTypeImage;
		if (png != nil) [img setPngData: png];
		w = 96.0; h = 64.0;
		element = img;
	} else if ([kind isEqualToString: @"line"]) {
		RptqDocumentElementLabel *line = (RptqDocumentElementLabel *)[context insertObjectForEntity: NSStringFromClass([RptqDocumentElementLabel class]) identifier: 0];
		line.type = (int16_t)MADPrintPageElementTypeLabelStatic;
		line.text = @"";
		if (line.border && line.border.width) line.border.width.bottom = 1.5f;
		w = 320.0; h = 8.0;
		element = line;
	} else if ([kind isEqualToString: @"barcode"]) {
		RptqDocumentElementBarcode *bc = (RptqDocumentElementBarcode *)[context insertObjectForEntity: NSStringFromClass([RptqDocumentElementBarcode class]) identifier: 0];
		bc.type = (int16_t)MADPrintPageElementTypeBarcode;
		bc.barcodeType = (int16_t)MADBarcodeTypeCODE128;
		bc.humanReadable = YES;
		bc.useStaticInput1 = YES;
		bc.inputStatic1 = @"MAD-2026";
		bc.scale = 1.0f;
		bc.barcodeHeight = 40;
		w = 160.0; h = 48.0;
		element = bc;
	} else {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, [NSString stringWithFormat: @"unknown element kind '%@'.", kind]);
		return;
	}

	MADCLIServeEnsureFirstRow(section, context);
	[element setSizeWidth: (float)w height: (float)h];
	[section addDocumentObject: element withDropPoint: CGPointMake(x, y) managedObjectContext: context];
	MADCLIServeSetElementOrigin(element, x, y);
	element.inSectionRow = section.hasRows.firstObject;
	MADCLIServeGrowSectionForElement(section, element);

	MADCLIServeWriteResult(requestID, MADCLIServeLayoutModelDict(document, query));
}

static void MADCLIServeRemoveElements(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	if (![params[@"elements"] isKindOfClass: [NSArray class]]) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"elements must be an array.");
		return;
	}

	id <MADDocumentDataProtocol> document = entry.document.document;
	NSError *queryError = nil;
	RptqQuery *query = MADCLIServeResolveLayoutQuery(document, params, &queryError);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(queryError));
		return;
	}
	[query ensureStructuralSectionsInContext: document.storeContext];
	RptqStoreContext *context = document.storeContext;
	for (NSNumber *idNumber in params[@"elements"]) {
		RptqDocumentElement *element = (RptqDocumentElement *)[context objectForEntity: NSStringFromClass([RptqDocumentElement class]) identifier: [idNumber longLongValue]];
		if (element == nil) continue;
		if (!MADCLIServeElementBelongsToQuery(document, query, element)) continue;
		for (RptqDocumentSection *section in MADCLIServeOrderedSections(document, query)) {
			for (RptqDocumentSectionRows *row in section.hasRows) {
				if ([row.hasObjects containsObject: element]) {
					[row removeHasObjectsObject: element];
				}
			}
		}
		element.inSectionRow = nil;
	}

	MADCLIServeWriteResult(requestID, MADCLIServeLayoutModelDict(document, query));
}

static void MADCLIServeMoveElements(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	NSArray *ids = [params[@"elements"] isKindOfClass: [NSArray class]] ? params[@"elements"] : nil;
	int64_t targetSectionID = [params[@"section"] isKindOfClass: [NSNumber class]] ? [params[@"section"] longLongValue] : 0;
	if (ids == nil || targetSectionID == 0) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"move-elements needs an elements array and a section.");
		return;
	}

	id <MADDocumentDataProtocol> document = entry.document.document;
	NSError *queryError = nil;
	RptqQuery *query = MADCLIServeResolveLayoutQuery(document, params, &queryError);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(queryError));
		return;
	}
	[query ensureStructuralSectionsInContext: document.storeContext];
	RptqStoreContext *context = document.storeContext;
	RptqDocumentSection *target = (RptqDocumentSection *)[context objectForEntity: NSStringFromClass([RptqDocumentSection class]) identifier: targetSectionID];
	if (target == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, [NSString stringWithFormat: @"unknown section %lld.", targetSectionID]);
		return;
	}
	if (!MADCLIServeSectionBelongsToQuery(document, query, target)) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, [NSString stringWithFormat: @"section %lld is not part of query %lld's layout.", targetSectionID, query.identifier]);
		return;
	}
	MADCLIServeEnsureFirstRow(target, context);
	RptqDocumentSectionRows *targetRow = target.hasRows.firstObject;

	for (NSNumber *idNumber in ids) {
		RptqDocumentElement *element = (RptqDocumentElement *)[context objectForEntity: NSStringFromClass([RptqDocumentElement class]) identifier: [idNumber longLongValue]];
		if (element == nil) continue;
		if (!MADCLIServeElementBelongsToQuery(document, query, element)) continue;
		for (RptqDocumentSection *section in MADCLIServeOrderedSections(document, query)) {
			for (RptqDocumentSectionRows *row in section.hasRows) {
				if ([row.hasObjects containsObject: element]) {
					[row removeHasObjectsObject: element];
				}
			}
		}
		[targetRow addHasObjectsObject: element];
		element.inSectionRow = targetRow;
		MADCLIServeGrowSectionForElement(target, element);
	}

	MADCLIServeWriteResult(requestID, MADCLIServeLayoutModelDict(document, query));
}

static void MADCLIServeSetElementGeometry(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	NSArray *array = [params[@"elements"] isKindOfClass: [NSArray class]] ? params[@"elements"] : nil;
	if (array == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"elements must be an array.");
		return;
	}

	id <MADDocumentDataProtocol> document = entry.document.document;
	NSError *queryError = nil;
	RptqQuery *query = MADCLIServeResolveLayoutQuery(document, params, &queryError);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(queryError));
		return;
	}
	[query ensureStructuralSectionsInContext: document.storeContext];
	RptqStoreContext *context = document.storeContext;
	for (NSDictionary *item in array) {
		if (![item isKindOfClass: [NSDictionary class]]) continue;
		RptqDocumentElement *element = (RptqDocumentElement *)[context objectForEntity: NSStringFromClass([RptqDocumentElement class]) identifier: [item[@"id"] longLongValue]];
		if (element == nil) continue;
		if (!MADCLIServeElementBelongsToQuery(document, query, element)) continue;
		double x = [item[@"x"] isKindOfClass: [NSNumber class]] ? [item[@"x"] doubleValue] : 0.0;
		double y = [item[@"y"] isKindOfClass: [NSNumber class]] ? [item[@"y"] doubleValue] : 0.0;
		double w = [item[@"w"] isKindOfClass: [NSNumber class]] ? [item[@"w"] doubleValue] : 0.0;
		double h = [item[@"h"] isKindOfClass: [NSNumber class]] ? [item[@"h"] doubleValue] : 0.0;
		MADCLIServeSetElementOrigin(element, x, y);
		[element setSizeWidth: (float)w height: (float)h];
	}

	MADCLIServeWriteResult(requestID, MADCLIServeLayoutModelDict(document, query));
}

static void MADCLIServeSetElementContent(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	int64_t elementID = [params[@"element"] isKindOfClass: [NSNumber class]] ? [params[@"element"] longLongValue] : 0;
	NSDictionary *content = [params[@"content"] isKindOfClass: [NSDictionary class]] ? params[@"content"] : @{};
	if (elementID == 0) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"element must be a number.");
		return;
	}

	id <MADDocumentDataProtocol> document = entry.document.document;
	NSError *queryError = nil;
	RptqQuery *query = MADCLIServeResolveLayoutQuery(document, params, &queryError);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(queryError));
		return;
	}
	[query ensureStructuralSectionsInContext: document.storeContext];
	RptqStoreContext *context = document.storeContext;
	RptqDocumentElement *element = (RptqDocumentElement *)[context objectForEntity: NSStringFromClass([RptqDocumentElement class]) identifier: elementID];
	if (element == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, [NSString stringWithFormat: @"unknown element %lld.", elementID]);
		return;
	}
	if (!MADCLIServeElementBelongsToQuery(document, query, element)) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, [NSString stringWithFormat: @"element %lld is not part of query %lld's layout.", elementID, query.identifier]);
		return;
	}

	if ([element isKindOfClass: [RptqDocumentElementLabel class]]) {
		if ([content[@"text"] isKindOfClass: [NSString class]]) {
			((RptqDocumentElementLabel *)element).text = content[@"text"];
		}
	} else if ([element isKindOfClass: [RptqDocumentElementLabelDataField class]]) {
		RptqDocumentElementLabelDataField *df = (RptqDocumentElementLabelDataField *)element;
		if ([content[@"field"] isKindOfClass: [NSNumber class]]) {
			RptqQueryField *field = (RptqQueryField *)[context objectForEntity: NSStringFromClass([RptqQueryField class]) identifier: [content[@"field"] longLongValue]];
			if (field) {
				df.referencesQueryField = field;
				df.fieldID = field.databaseSchemaField.name;
				df.tableID = field.inQueryTable.alias ?: field.inQueryTable.databaseSchemaTable.name;
				df.text = [NSString stringWithFormat: @"[%@.%@]", df.tableID ?: @"", df.fieldID ?: @""];
			}
		} else if ([content[@"text"] isKindOfClass: [NSString class]]) {
			df.text = content[@"text"];
		}
	} else if ([element isKindOfClass: [RptqDocumentElementAggregate class]]) {
		RptqDocumentElementAggregate *agg = (RptqDocumentElementAggregate *)element;
		NSInteger inputType = agg.aggregateFunction != nil && agg.aggregateField == nil
			? MTAggregateFunctionInputTypeFormula : MTAggregateFunctionInputTypeField;
		BOOL inputTypeSupplied = NO;
		if ([content[@"inputType"] isKindOfClass: [NSNumber class]]) {
			inputType = [content[@"inputType"] integerValue];
			inputTypeSupplied = YES;
		}
		NSDictionary *formulaDict = [content[@"formula"] isKindOfClass: [NSDictionary class]] ? content[@"formula"] : nil;
		BOOL fieldSupplied = [content[@"field"] isKindOfClass: [NSNumber class]];
		int64_t fieldID = fieldSupplied ? [content[@"field"] longLongValue] : 0;
		RptqQueryField *requestedField = nil;
		if (fieldSupplied && fieldID != 0) {
			RptqObject *fieldObject = [context objectForEntity: NSStringFromClass([RptqQueryField class]) identifier: fieldID];
			if (![fieldObject isKindOfClass: [RptqQueryField class]]) {
				MADCLIServeWriteError(requestID, MADCLIExitUsage,
					[NSString stringWithFormat: @"unknown query field %lld.", (long long)fieldID]);
				return;
			}
			requestedField = (RptqQueryField *)fieldObject;
		}
		if (inputType != MTAggregateFunctionInputTypeField && inputType != MTAggregateFunctionInputTypeFormula) {
			MADCLIServeWriteError(requestID, MADCLIExitUsage,
				[NSString stringWithFormat: @"unsupported aggregate inputType %ld.", (long)inputType]);
			return;
		}
		BOOL wantsFormula = (inputType == MTAggregateFunctionInputTypeFormula) || formulaDict != nil;
		if (wantsFormula && inputTypeSupplied && inputType == MTAggregateFunctionInputTypeField) {
			MADCLIServeWriteError(requestID, MADCLIExitUsage,
				@"an aggregate cannot be bound to both a field and a formula.");
			return;
		}
		if (wantsFormula && fieldSupplied && fieldID != 0) {
			MADCLIServeWriteError(requestID, MADCLIExitUsage,
				@"an aggregate cannot be bound to both a field and a formula.");
			return;
		}
		// Validate the formula request fully before mutating the element or the store.
		RptqDocumentElementFormula *existingFormula = nil;
		BOOL createFormula = NO;
		NSString *formulaName = nil;
		NSString *formulaSource = nil;
		int16_t formulaFunctionScope = 0, formulaFunctionType = 0, formulaInputType = 0, formulaResultType = 0;
		if (wantsFormula) {
			if (formulaDict != nil) {
				if ([formulaDict[@"name"] isKindOfClass: [NSString class]] ||
					[formulaDict[@"source"] isKindOfClass: [NSString class]]) {
					formulaName = [formulaDict[@"name"] isKindOfClass: [NSString class]] ? formulaDict[@"name"] : @"";
					formulaSource = [formulaDict[@"source"] isKindOfClass: [NSString class]] ? formulaDict[@"source"] : @"";
					if ([formulaDict[@"functionScope"] isKindOfClass: [NSNumber class]]) formulaFunctionScope = (int16_t)[formulaDict[@"functionScope"] integerValue];
					if ([formulaDict[@"functionType"] isKindOfClass: [NSNumber class]]) formulaFunctionType = (int16_t)[formulaDict[@"functionType"] integerValue];
					if ([formulaDict[@"inputType"] isKindOfClass: [NSNumber class]]) formulaInputType = (int16_t)[formulaDict[@"inputType"] integerValue];
					if ([formulaDict[@"resultType"] isKindOfClass: [NSNumber class]]) formulaResultType = (int16_t)[formulaDict[@"resultType"] integerValue];
				}
				if ([formulaDict[@"id"] isKindOfClass: [NSNumber class]] && [formulaDict[@"id"] longLongValue] != 0) {
					int64_t formulaID = [formulaDict[@"id"] longLongValue];
					RptqObject *formulaObject = (RptqObject *)[context objectForEntity: NSStringFromClass([RptqDocumentElementFormula class]) identifier: formulaID];
					if (![formulaObject isKindOfClass: [RptqDocumentElementFormula class]]) {
						MADCLIServeWriteError(requestID, MADCLIExitUsage,
							[NSString stringWithFormat: @"unknown formula %lld.", (long long)formulaID]);
						return;
					}
					existingFormula = (RptqDocumentElementFormula *)formulaObject;
					RptqDocumentElementAggregate *owner = existingFormula.includedInAggregateObject;
					if (owner != nil && owner != agg) {
						if (formulaName == nil && formulaSource == nil) {
							MADCLIServeWriteError(requestID, MADCLIExitUsage,
								[NSString stringWithFormat: @"formula %lld belongs to another aggregate and no copy was supplied.", (long long)formulaID]);
							return;
						}
						// Never steal a formula from its original aggregate; a supplied
						// definition is copied into a fresh formula instead.
						existingFormula = nil;
						createFormula = YES;
					}
				} else if (formulaName == nil && formulaSource == nil) {
					MADCLIServeWriteError(requestID, MADCLIExitUsage,
						@"formula input needs an existing formula id or a name/source definition.");
					return;
				} else {
					createFormula = YES;
				}
			} else if (agg.aggregateFunction == nil) {
				MADCLIServeWriteError(requestID, MADCLIExitUsage,
					@"formula input needs a formula definition.");
				return;
			}
		}

		// Mutate only after the whole request validated.
		if ([content[@"function"] isKindOfClass: [NSNumber class]]) agg.functionType = (MTAggregateFunctionType)[content[@"function"] integerValue];
		if ([content[@"scope"] isKindOfClass: [NSNumber class]]) agg.groupType = (MTAggregateGroupByType)[content[@"scope"] integerValue];
		if ([content[@"group"] isKindOfClass: [NSNumber class]]) agg.groupNumber = (int32_t)[content[@"group"] integerValue];
		if (wantsFormula) {
			RptqDocumentElementFormula *formula = existingFormula;
			if (createFormula) {
				formula = (RptqDocumentElementFormula *)[context insertObjectForEntity: NSStringFromClass([RptqDocumentElementFormula class]) identifier: 0];
				formula.type = (int16_t)MADPrintPageElementTypeFormula;
				formula.name = formulaName;
				formula.source = formulaSource;
				formula.functionScope = formulaFunctionScope;
				formula.functionType = formulaFunctionType;
				formula.inputType = formulaInputType;
				formula.resultType = formulaResultType;
			}
			if (formula != nil) {
				agg.aggregateField = nil;
				agg.aggregateFunction = formula;
			}
		} else if (fieldSupplied) {
			agg.aggregateField = requestedField;
			agg.aggregateFunction = nil;
		}
	} else if ([element isKindOfClass: [RptqDocumentElementImage class]]) {
		RptqDocumentElementImage *img = (RptqDocumentElementImage *)element;
		// Validate the picture and field binding before mutating anything.
		BOOL dataSupplied = [content[@"data"] isKindOfClass: [NSString class]];
		NSData *png = nil;
		if (dataSupplied) {
			NSString *dataString = content[@"data"];
			if (dataString.length > 0) {
				png = [[NSData alloc] initWithBase64EncodedString: dataString options: 0];
				if (png == nil) {
					MADCLIServeWriteError(requestID, MADCLIExitUsage, @"data is not valid base64.");
					return;
				}
			}
		}
		BOOL presentationSupplied = [content[@"presentation"] isKindOfClass: [NSNumber class]];
		int16_t presentation = presentationSupplied ? (int16_t)[content[@"presentation"] integerValue] : img.presentation;
		if (presentation != MADImageElementPresentationEmbedded && presentation != MADImageElementPresentationFieldPNG) {
			MADCLIServeWriteError(requestID, MADCLIExitUsage,
				[NSString stringWithFormat: @"unsupported image presentation %d.", (int)presentation]);
			return;
		}
		BOOL fieldSupplied = [content[@"field"] isKindOfClass: [NSNumber class]];
		RptqQueryField *field = img.referencesField;
		if (fieldSupplied) {
			int64_t fieldID = [content[@"field"] longLongValue];
			field = nil;
			if (fieldID != 0) {
				RptqObject *fieldObject = [context objectForEntity: NSStringFromClass([RptqQueryField class]) identifier: fieldID];
				if (![fieldObject isKindOfClass: [RptqQueryField class]]) {
					MADCLIServeWriteError(requestID, MADCLIExitUsage,
						[NSString stringWithFormat: @"unknown query field %lld.", (long long)fieldID]);
					return;
				}
				field = (RptqQueryField *)fieldObject;
			}
		}
		if (presentation == MADImageElementPresentationFieldPNG && field == nil) {
			MADCLIServeWriteError(requestID, MADCLIExitUsage,
				@"a field-backed PNG image needs a query field.");
			return;
		}
		if (dataSupplied) [img setPngData: png];
		if (presentationSupplied) img.presentation = presentation;
		if (fieldSupplied) img.referencesField = field;
	} else if ([element isKindOfClass: [RptqDocumentElementBarcode class]]) {
		RptqDocumentElementBarcode *bc = (RptqDocumentElementBarcode *)element;
		// Validate slot bindings and payload mode before mutating anything.
		BOOL fieldSupplied = [content[@"field"] isKindOfClass: [NSNumber class]];
		RptqQueryField *field = bc.referencesField1;
		if (fieldSupplied) {
			int64_t fieldID = [content[@"field"] longLongValue];
			field = nil;
			if (fieldID != 0) {
				RptqObject *fieldObject = [context objectForEntity: NSStringFromClass([RptqQueryField class]) identifier: fieldID];
				if (![fieldObject isKindOfClass: [RptqQueryField class]]) {
					MADCLIServeWriteError(requestID, MADCLIExitUsage,
						[NSString stringWithFormat: @"unknown query field %lld.", (long long)fieldID]);
					return;
				}
				field = (RptqQueryField *)fieldObject;
			}
		}
		BOOL field2Supplied = [content[@"field2"] isKindOfClass: [NSNumber class]];
		RptqQueryField *field2 = bc.referencesField2;
		if (field2Supplied) {
			int64_t fieldID = [content[@"field2"] longLongValue];
			field2 = nil;
			if (fieldID != 0) {
				RptqObject *fieldObject = [context objectForEntity: NSStringFromClass([RptqQueryField class]) identifier: fieldID];
				if (![fieldObject isKindOfClass: [RptqQueryField class]]) {
					MADCLIServeWriteError(requestID, MADCLIExitUsage,
						[NSString stringWithFormat: @"unknown query field %lld.", (long long)fieldID]);
					return;
				}
				field2 = (RptqQueryField *)fieldObject;
			}
		}
		BOOL payloadModeSupplied = [content[@"payloadMode"] isKindOfClass: [NSNumber class]];
		int16_t payloadMode = bc.payloadMode;
		if (payloadModeSupplied) {
			payloadMode = (int16_t)[content[@"payloadMode"] integerValue];
			if (payloadMode != MADBarcodePayloadModeLegacy && payloadMode != MADBarcodePayloadModeCanonical) {
				MADCLIServeWriteError(requestID, MADCLIExitUsage,
					[NSString stringWithFormat: @"unsupported barcode payloadMode %d.", (int)payloadMode]);
				return;
			}
		}
		// Mutate after validation.
		if ([content[@"barcodeType"] isKindOfClass: [NSNumber class]]) {
			bc.barcodeType = (int16_t)[content[@"barcodeType"] integerValue];
		}
		if ([content[@"humanReadable"] isKindOfClass: [NSNumber class]]) {
			bc.humanReadable = [content[@"humanReadable"] boolValue];
		}
		if ([content[@"borderStyle"] isKindOfClass: [NSNumber class]]) {
			bc.barcodeBorderStyle = (int16_t)[content[@"borderStyle"] integerValue];
		}
		if (payloadModeSupplied) bc.payloadMode = payloadMode;
		// A field binds the input to the query; field 0 (or none) switches back to
		// the static string, which the text member edits. A field supplied together
		// with a text snapshot (WPF undo) keeps the field binding rather than being
		// clobbered by the element's empty display text.
		BOOL fieldBindingApplied = NO;
		if (fieldSupplied && field != nil) {
			bc.useStaticInput1 = NO;
			bc.referencesField1 = field;
			bc.inputField1 = field.databaseSchemaField.name;
			fieldBindingApplied = YES;
		}
		if ([content[@"text"] isKindOfClass: [NSString class]]) {
			NSString *text = content[@"text"];
			if (!(fieldBindingApplied && text.length == 0)) {
				bc.useStaticInput1 = YES;
				bc.referencesField1 = nil;
				bc.inputStatic1 = text;
			}
		} else if (fieldSupplied && field == nil) {
			bc.useStaticInput1 = YES;
			bc.referencesField1 = nil;
		}
		// The optional second slot: field2 or staticInput2.
		BOOL slot2FieldApplied = NO;
		if (field2Supplied && field2 != nil) {
			bc.useStaticInput2 = NO;
			bc.referencesField2 = field2;
			bc.inputField2 = field2.databaseSchemaField.name;
			slot2FieldApplied = YES;
		}
		if ([content[@"staticInput2"] isKindOfClass: [NSString class]]) {
			NSString *text2 = content[@"staticInput2"];
			BOOL useStatic2 = [content[@"useStaticInput2"] isKindOfClass: [NSNumber class]]
				? [content[@"useStaticInput2"] boolValue] : YES;
			if (useStatic2) {
				bc.useStaticInput2 = YES;
				bc.referencesField2 = nil;
				bc.inputStatic2 = text2;
				slot2FieldApplied = YES;
			}
		} else if ([content[@"useStaticInput2"] isKindOfClass: [NSNumber class]]) {
			if ([content[@"useStaticInput2"] boolValue]) {
				bc.useStaticInput2 = YES;
				bc.referencesField2 = nil;
				slot2FieldApplied = YES;
			} else {
				bc.useStaticInput2 = NO;
				bc.referencesField2 = field2;
				if (field2 != nil) bc.inputField2 = field2.databaseSchemaField.name;
				slot2FieldApplied = field2 != nil;
			}
		}
		if (!slot2FieldApplied && field2Supplied && field2 == nil) {
			bc.useStaticInput2 = NO;
			bc.referencesField2 = nil;
		}
	}

	MADCLIServeWriteResult(requestID, MADCLIServeLayoutModelDict(document, query));
}

static void MADCLIServeSetElementTypography(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	NSArray *ids = [params[@"elements"] isKindOfClass: [NSArray class]] ? params[@"elements"] : nil;
	if (ids == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"elements must be an array.");
		return;
	}

	id <MADDocumentDataProtocol> document = entry.document.document;
	NSError *queryError = nil;
	RptqQuery *query = MADCLIServeResolveLayoutQuery(document, params, &queryError);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(queryError));
		return;
	}
	[query ensureStructuralSectionsInContext: document.storeContext];
	RptqStoreContext *context = document.storeContext;
	for (NSNumber *idNumber in ids) {
		RptqDocumentElement *element = (RptqDocumentElement *)[context objectForEntity: NSStringFromClass([RptqDocumentElement class]) identifier: [idNumber longLongValue]];
		if (element == nil) continue;
		if (!MADCLIServeElementBelongsToQuery(document, query, element)) continue;
		if ([params[@"fontname"] isKindOfClass: [NSString class]]) element.fontname = params[@"fontname"];
		if ([params[@"fontsize"] isKindOfClass: [NSNumber class]]) element.fontsize = [params[@"fontsize"] doubleValue];
		if ([params[@"bold"] isKindOfClass: [NSNumber class]]) element.textStyle.bold = [params[@"bold"] boolValue];
		if ([params[@"italic"] isKindOfClass: [NSNumber class]]) element.textStyle.italic = [params[@"italic"] boolValue];
		if ([params[@"underline"] isKindOfClass: [NSNumber class]]) element.textStyle.underline = [params[@"underline"] boolValue];
		if ([params[@"strikethrough"] isKindOfClass: [NSNumber class]]) element.textStyle.strikethrough = [params[@"strikethrough"] boolValue];
		if ([params[@"hAlign"] isKindOfClass: [NSNumber class]]) element.alignment.horizontal = (int16_t)[params[@"hAlign"] integerValue];
		if ([params[@"vAlign"] isKindOfClass: [NSNumber class]]) element.alignment.vertical = (int16_t)[params[@"vAlign"] integerValue];
	}

	MADCLIServeWriteResult(requestID, MADCLIServeLayoutModelDict(document, query));
}

static void MADCLIServeSetElementBoxModel(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	NSArray *ids = [params[@"elements"] isKindOfClass: [NSArray class]] ? params[@"elements"] : nil;
	if (ids == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"elements must be an array.");
		return;
	}

	id <MADDocumentDataProtocol> document = entry.document.document;
	NSError *queryError = nil;
	RptqQuery *query = MADCLIServeResolveLayoutQuery(document, params, &queryError);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(queryError));
		return;
	}
	[query ensureStructuralSectionsInContext: document.storeContext];
	RptqStoreContext *context = document.storeContext;
	for (NSNumber *idNumber in ids) {
		RptqDocumentElement *element = (RptqDocumentElement *)[context objectForEntity: NSStringFromClass([RptqDocumentElement class]) identifier: [idNumber longLongValue]];
		if (element == nil) continue;
		if (!MADCLIServeElementBelongsToQuery(document, query, element)) continue;
		if ([params[@"borderTop"] isKindOfClass: [NSNumber class]]) element.border.width.top = (float)[params[@"borderTop"] doubleValue];
		if ([params[@"borderBottom"] isKindOfClass: [NSNumber class]]) element.border.width.bottom = (float)[params[@"borderBottom"] doubleValue];
		if ([params[@"borderLeft"] isKindOfClass: [NSNumber class]]) element.border.width.left = (float)[params[@"borderLeft"] doubleValue];
		if ([params[@"borderRight"] isKindOfClass: [NSNumber class]]) element.border.width.right = (float)[params[@"borderRight"] doubleValue];
		if ([params[@"padding"] isKindOfClass: [NSNumber class]]) {
			float pad = (float)[params[@"padding"] doubleValue];
			element.padding.top = pad; element.padding.bottom = pad; element.padding.left = pad; element.padding.right = pad;
		}
		if ([params[@"margin"] isKindOfClass: [NSNumber class]]) {
			float mar = (float)[params[@"margin"] doubleValue];
			element.margin.top = mar; element.margin.bottom = mar; element.margin.left = mar; element.margin.right = mar;
		}
	}

	MADCLIServeWriteResult(requestID, MADCLIServeLayoutModelDict(document, query));
}

static void MADCLIServeSetElementNumericFormat(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	NSArray *ids = [params[@"elements"] isKindOfClass: [NSArray class]] ? params[@"elements"] : nil;
	if (ids == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"elements must be an array.");
		return;
	}
	BOOL reset = NO, enabled = NO;
	int64_t decimalCount = 0;
	NSString *locale = nil;
	NSString *formatError = nil;
	if (!MADCLIServeParseNumericFormat(params[@"numericFormat"], &reset, &enabled,
									   &decimalCount, &locale, &formatError)) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, formatError ?: @"invalid numericFormat.");
		return;
	}
	id <MADDocumentDataProtocol> document = entry.document.document;
	NSError *queryError = nil;
	RptqQuery *query = MADCLIServeResolveLayoutQuery(document, params, &queryError);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(queryError));
		return;
	}
	[query ensureStructuralSectionsInContext: document.storeContext];
	RptqStoreContext *context = document.storeContext;
	for (id idNumber in ids) {
		if (![idNumber isKindOfClass: [NSNumber class]]) continue;
		RptqDocumentElement *element = (RptqDocumentElement *)[context objectForEntity: NSStringFromClass([RptqDocumentElement class]) identifier: [idNumber longLongValue]];
		if (element == nil) continue;
		if (!MADCLIServeElementBelongsToQuery(document, query, element)) continue;
		MADCLIServeApplyNumericFormat(element, reset, enabled, decimalCount, locale, context);
	}

	MADCLIServeWriteResult(requestID, MADCLIServeLayoutModelDict(document, query));
}

static void MADCLIServeSetSection(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	int64_t sectionID = [params[@"section"] isKindOfClass: [NSNumber class]] ? [params[@"section"] longLongValue] : 0;
	if (sectionID == 0) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"section must be a number.");
		return;
	}

	id <MADDocumentDataProtocol> document = entry.document.document;
	NSError *queryError = nil;
	RptqQuery *query = MADCLIServeResolveLayoutQuery(document, params, &queryError);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(queryError));
		return;
	}
	[query ensureStructuralSectionsInContext: document.storeContext];
	RptqStoreContext *context = document.storeContext;
	RptqDocumentSection *section = (RptqDocumentSection *)[context objectForEntity: NSStringFromClass([RptqDocumentSection class]) identifier: sectionID];
	if (section == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, [NSString stringWithFormat: @"unknown section %lld.", sectionID]);
		return;
	}
	if (!MADCLIServeSectionBelongsToQuery(document, query, section)) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, [NSString stringWithFormat: @"section %lld is not part of query %lld's layout.", sectionID, query.identifier]);
		return;
	}
	if ([params[@"height"] isKindOfClass: [NSNumber class]]) [section setInterfaceHeight: [params[@"height"] doubleValue]];
	if ([params[@"visible"] isKindOfClass: [NSNumber class]]) section.visibility = [params[@"visible"] boolValue];
	if ([params[@"pageBreak"] isKindOfClass: [NSNumber class]]) [section setProducesFormFeed: [params[@"pageBreak"] boolValue]];

	MADCLIServeWriteResult(requestID, MADCLIServeLayoutModelDict(document, query));
}

static void MADCLIServeSetPaperSize(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	if (![params[@"paperSize"] isKindOfClass: [NSNumber class]]) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"paperSize must be a number.");
		return;
	}

	id <MADDocumentDataProtocol> document = entry.document.document;
	RptqDocument *doc = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	int16_t paperSize = (int16_t)[params[@"paperSize"] integerValue];
	// Selecting the paper a report already uses is not an edit.  Assigning the same
	// value would mark the store changed and make a saved report dirty on every
	// Viewer render.  A stored 0 means no paper was chosen and renders as US Letter,
	// so choosing US Letter for it is also not a definition change.
	BOOL implicitLetter = doc.papersize == 0 && paperSize == MTPaperTypeLetter;
	if (!implicitLetter && doc.papersize != paperSize) doc.papersize = paperSize;

	// The layout model lives in the store, but a render document caches its MTPaper the
	// first time it lays a page out.  Set the paper on the render document too -- the call
	// the Mac viewer makes before it refreshes -- and re-format a report that is already
	// laid out, so the new size reaches an export that follows without another refresh.
	if ([document respondsToSelector: @selector(setPaperType:)]) {
		id <MADDocumentRenderProtocol> renderDocument = (id <MADDocumentRenderProtocol>)document;
		[renderDocument setPaperType: (MTPaperType)doc.papersize];
		if (document.didRefresh && [renderDocument respondsToSelector: @selector(format)]) {
			[renderDocument format];
			if (renderDocument.reportFormatter.renderError != nil) {
				MADCLIServeWriteError(requestID, MADCLIExitExportFailed,
					MADCLIDescriptionForError(renderDocument.reportFormatter.renderError));
				return;
			}
		}
	}

	MADCLIServeWriteResult(requestID, MADCLIServeLayoutModelDict(document, nil));
}

static BOOL MADCLIServeElementKindSupportsDuplicate(RptqDocumentElement *src) {
	return [src isKindOfClass: [RptqDocumentElementLabelDataField class]] ||
		[src isKindOfClass: [RptqDocumentElementLabel class]] ||
		[src isKindOfClass: [RptqDocumentElementAggregate class]] ||
		[src isKindOfClass: [RptqDocumentElementImage class]] ||
		[src isKindOfClass: [RptqDocumentElementBarcode class]];
}

static void MADCLIServeCopyElementStyle(RptqDocumentElement *dst, RptqDocumentElement *src) {
	dst.fontname = [src.fontname copy];
	dst.fontsize = src.fontsize;
	if (dst.textStyle && src.textStyle) {
		dst.textStyle.bold = src.textStyle.bold;
		dst.textStyle.italic = src.textStyle.italic;
		dst.textStyle.underline = src.textStyle.underline;
		dst.textStyle.strikethrough = src.textStyle.strikethrough;
	}
	if (dst.alignment && src.alignment) {
		dst.alignment.horizontal = src.alignment.horizontal;
		dst.alignment.vertical = src.alignment.vertical;
	}
	if (dst.border && dst.border.width && src.border && src.border.width) {
		dst.border.width.top = src.border.width.top;
		dst.border.width.bottom = src.border.width.bottom;
		dst.border.width.left = src.border.width.left;
		dst.border.width.right = src.border.width.right;
	}
	if (dst.padding && src.padding) {
		dst.padding.top = src.padding.top;
		dst.padding.bottom = src.padding.bottom;
		dst.padding.left = src.padding.left;
		dst.padding.right = src.padding.right;
	}
	if (dst.margin && src.margin) {
		dst.margin.top = src.margin.top;
		dst.margin.bottom = src.margin.bottom;
		dst.margin.left = src.margin.left;
		dst.margin.right = src.margin.right;
	}
}

static void MADCLIServeDuplicateElements(NSDictionary *params, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id requestID) {
	MADCLIServeDocument *entry = MADCLIServeLookup(params, documents, requestID);
	if (entry == nil) return;

	NSArray *ids = [params[@"elements"] isKindOfClass: [NSArray class]] ? params[@"elements"] : nil;
	if (ids == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"elements must be an array.");
		return;
	}

	id <MADDocumentDataProtocol> document = entry.document.document;
	NSError *queryError = nil;
	RptqQuery *query = MADCLIServeResolveLayoutQuery(document, params, &queryError);
	if (query == nil) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, MADCLIDescriptionForError(queryError));
		return;
	}
	[query ensureStructuralSectionsInContext: document.storeContext];
	RptqStoreContext *context = document.storeContext;
	// Validate the whole selection before changing anything: one unsupported or
	// inconsistent item refuses the request with no partial duplicates.
	NSMutableArray <NSDictionary *> *pending = [NSMutableArray arrayWithCapacity: ids.count];
	for (id idNumber in ids) {
		if (![idNumber isKindOfClass: [NSNumber class]]) {
			MADCLIServeWriteError(requestID, MADCLIExitUsage, @"elements must be an array of element ids.");
			return;
		}
		int64_t identifier = [idNumber longLongValue];
		RptqDocumentElement *src = (RptqDocumentElement *)[context objectForEntity: NSStringFromClass([RptqDocumentElement class]) identifier: identifier];
		if (src == nil) {
			MADCLIServeWriteError(requestID, MADCLIExitUsage,
				[NSString stringWithFormat: @"unknown element %lld.", (long long)identifier]);
			return;
		}
		if (!MADCLIServeElementBelongsToQuery(document, query, src)) {
			MADCLIServeWriteError(requestID, MADCLIExitUsage,
				[NSString stringWithFormat: @"element %lld is not part of query %lld's layout.", (long long)identifier, (long long)query.identifier]);
			return;
		}
		RptqDocumentSection *section = MADCLIServeSectionForElement(document, query, src);
		if (section == nil) {
			MADCLIServeWriteError(requestID, MADCLIExitUsage,
				[NSString stringWithFormat: @"element %lld is not placed in a layout section.", (long long)identifier]);
			return;
		}
		if (!MADCLIServeElementKindSupportsDuplicate(src)) {
			MADCLIServeWriteError(requestID, MADCLIExitUsage,
				[NSString stringWithFormat: @"element %lld (%@) cannot be duplicated losslessly.", (long long)identifier, NSStringFromClass([src class])]);
			return;
		}
		NSError *copyError = nil;
		if (![src canCreateDefinitionCopyWithError: &copyError]) {
			MADCLIServeWriteError(requestID, MADCLIExitUsage,
				[NSString stringWithFormat: @"element %lld cannot be duplicated losslessly: %@", (long long)identifier,
					copyError.localizedDescription ?: @"unsupported definition"]);
			return;
		}
		[pending addObject: @{ @"source": src, @"section": section }];
	}
	for (NSDictionary *item in pending) {
		RptqDocumentElement *src = item[@"source"];
		RptqDocumentSection *section = item[@"section"];
		MADCLIServeEnsureFirstRow(section, context);

		CGRect rect = MADCLIServeElementRect(src);
		NSError *copyError = nil;
		RptqDocumentElement *dup = [src newDefinitionCopyWithError: &copyError];
		if (dup == nil) {
			MADCLIServeWriteError(requestID, MADCLIExitUsage,
				copyError.localizedDescription ?: @"element duplication failed.");
			return;
		}
		MADCLIServeCopyElementStyle(dup, src);
		[dup setSizeWidth: (float)rect.size.width height: (float)rect.size.height];

		double nx = rect.origin.x + 16.0;
		double ny = rect.origin.y + 12.0;
		[section addDocumentObject: dup withDropPoint: CGPointMake(nx, ny) managedObjectContext: context];
		MADCLIServeSetElementOrigin(dup, nx, ny);
		dup.inSectionRow = section.hasRows.firstObject;
		MADCLIServeGrowSectionForElement(section, dup);
	}

	MADCLIServeWriteResult(requestID, MADCLIServeLayoutModelDict(document, query));
}

#pragma mark - Dispatch

/// Handles one parsed request.  Returns YES when the session should end (shutdown).
static BOOL MADCLIServeDispatch(NSDictionary *request, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id<MADCLIVerifiedDeliveryProviding> _Nullable provider) {
	id requestID = request[@"id"] ?: [NSNull null];
	NSString *method = [request[@"method"] isKindOfClass: [NSString class]] ? request[@"method"] : nil;
	NSDictionary *params = [request[@"params"] isKindOfClass: [NSDictionary class]] ? request[@"params"] : @{};

	if (method.length == 0) {
		MADCLIServeWriteError(requestID, MADCLIExitUsage, @"missing or invalid \"method\".");
		return NO;
	}

	@try {
		if ([method isEqualToString: MADCLIServeMethodEngineInfo]) {
			MADCLIServeWriteResult(requestID, MADCLIEngineInfoDictionary());
		} else if ([method isEqualToString: MADCLIServeMethodOpen]) {
			MADCLIServeOpen(params, documents, requestID, provider);
		} else if ([method isEqualToString: MADCLIServeMethodCreate]) {
			MADCLIServeCreate(params, documents, requestID, provider);
		} else if ([method isEqualToString: MADCLIServeMethodCreateEmpty]) {
			MADCLIServeCreateEmpty(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodRecoveryList]) {
			MADCLIServeRecoveryList(params, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodRecoveryCheckpoint]) {
			MADCLIServeRecoveryCheckpoint(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodRecoveryDiscard] ||
				   [method isEqualToString: MADCLIServeMethodRecoveryClose]) {
			MADCLIServeRecoveryDiscard(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodRecoveryRecover]) {
			MADCLIServeRecoveryRecover(params, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodRecoveryAdopt]) {
			MADCLIServeRecoveryAdopt(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodTestConnection]) {
			MADCLIServeTestConnection(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodConnection]) {
			MADCLIServeConnection(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodApplyConnection]) {
			MADCLIServeApplyConnection(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodDescribe]) {
			MADCLIServeDescribe(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodQuery]) {
			MADCLIServeQuery(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodQueryModel]) {
			MADCLIServeQueryModel(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodDocumentInfo]) {
			MADCLIServeDocumentInfo(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodAddRoot]) {
			MADCLIServeAddRoot(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodAddSource]) {
			MADCLIServeAddSource(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodAddUpstream]) {
			MADCLIServeAddUpstream(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodImportChild]) {
			MADCLIServeImportChild(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodConvert]) {
			MADCLIServeConvert(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodSetRootOutputs]) {
			MADCLIServeSetRootOutputs(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodAddTable]) {
			MADCLIServeAddTable(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodRemoveTable]) {
			MADCLIServeRemoveTable(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodAddLink]) {
			MADCLIServeAddLink(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodSetLinkType]) {
			MADCLIServeSetLinkType(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodSwapLink]) {
			MADCLIServeSwapLink(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodDeleteLink]) {
			MADCLIServeDeleteLink(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodAddPredicate]) {
			MADCLIServeAddPredicate(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodRemovePredicate]) {
			MADCLIServeRemovePredicate(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodAddGroup]) {
			MADCLIServeAddGroup(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodRemoveGroup]) {
			MADCLIServeRemoveGroup(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodValidateSQL]) {
			MADCLIServeValidateSQL(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodApplySQL]) {
			MADCLIServeApplySQL(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodBarcodeTypes]) {
			MADCLIServeBarcodeTypes(requestID);
		} else if ([method isEqualToString: MADCLIServeMethodLayoutModel]) {
			MADCLIServeLayoutModel(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodAddElement]) {
			MADCLIServeAddElement(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodRemoveElements]) {
			MADCLIServeRemoveElements(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodDuplicateElements]) {
			MADCLIServeDuplicateElements(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodMoveElements]) {
			MADCLIServeMoveElements(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodSetElementGeometry]) {
			MADCLIServeSetElementGeometry(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodSetElementContent]) {
			MADCLIServeSetElementContent(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodSetElementTypography]) {
			MADCLIServeSetElementTypography(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodSetElementBoxModel]) {
			MADCLIServeSetElementBoxModel(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodSetElementNumericFormat]) {
			MADCLIServeSetElementNumericFormat(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodSetSection]) {
			MADCLIServeSetSection(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodSetPaperSize]) {
			MADCLIServeSetPaperSize(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodRefresh]) {
			MADCLIServeRefresh(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodExport]) {
			MADCLIServeExport(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodNodeResult]) {
			MADCLIServeNodeResult(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodWrite]) {
			MADCLIServeWriteCopy(params, documents, requestID, provider);
		} else if ([method isEqualToString: MADCLIServeMethodClose]) {
			MADCLIServeClose(params, documents, requestID);
		} else if ([method isEqualToString: MADCLIServeMethodShutdown]) {
			MADCLIServeWriteResult(requestID, @{});
			return YES;
		} else {
			MADCLIServeWriteError(requestID, MADCLIExitUsage,
				[NSString stringWithFormat: @"unknown method '%@'.", method]);
		}
	} @catch (NSException *exception) {
		for (MADCLIServeDocument *entry in documents.allValues) {
			[entry.activeExportCleanup run];
		}
		MADCLIServeWriteError(requestID, MADCLIExitUsage,
			[NSString stringWithFormat: @"engine error: %@", exception.reason ?: exception.name]);
	}
	for (MADCLIServeDocument *entry in documents.allValues) {
		MADCLIServeSyncProtectedGenerations(entry);
	}

	return NO;
}

/// Parses one line and dispatches it.  Blank lines are ignored; a line that is not a
/// JSON object is answered with a malformed-request error and the session continues.
static BOOL MADCLIServeHandleLine(const char *line, NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents, id<MADCLIVerifiedDeliveryProviding> _Nullable provider) {
	NSString *trimmed = [[NSString stringWithUTF8String: line]
		stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceAndNewlineCharacterSet]];
	if (trimmed.length == 0) return NO;

	NSData *data = [trimmed dataUsingEncoding: NSUTF8StringEncoding];
	NSError *parseError = nil;
	// Use the strict JSON reader so integer parameters retain their exact
	// integer type on GNUstep as well as Apple (NSJSONSerialization returns
	// every number as a double on GNUstep, which fails INTEGER validation).
	id object = MADCLIStrictJSONObjectFromData(data, &parseError);
	if (object == nil || ![object isKindOfClass: [NSDictionary class]]) {
		MADCLIServeWriteError([NSNull null], MADCLIExitUsage,
			[NSString stringWithFormat: @"malformed request: %@",
				parseError.localizedDescription ?: @"the request is not a JSON object"]);
		return NO;
	}

	return MADCLIServeDispatch((NSDictionary *)object, documents, provider);
}

static MADCLIExitCode MADCLIRunServe(id<MADCLIVerifiedDeliveryProviding> _Nullable provider) {
	// The client and the engine share standard input/output as raw bytes; without
	// binary mode the Windows CRT would translate newlines on the protocol stream.
#if defined(_WIN32)
	_setmode(_fileno(stdin), _O_BINARY);
	_setmode(_fileno(stdout), _O_BINARY);
#endif

	NSMutableDictionary <NSNumber *, MADCLIServeDocument *> *documents = [NSMutableDictionary dictionary];
	MADCLIServeNextHandle = 1;

	char *line = NULL;
	while ((line = MADCLIServeReadLine()) != NULL) {
		BOOL stop = NO;
		@autoreleasepool {
			stop = MADCLIServeHandleLine(line, documents, provider);
		}
		free(line);
		line = NULL;
		if (stop) break;
	}

	// End-of-file or shutdown: leave nothing running behind the process.  A
	// session result is a purgeable preview and is removed with its session.
	for (MADCLIServeDocument *entry in documents.allValues) {
		[entry.verifiedDelivery closeWithError: NULL];
		entry.verifiedDelivery = nil;
		if (entry.sessionCacheURL != nil) {
			id <MADDocumentDataProtocol> document = entry.document.document;
			MADCLIServeCloseResultConnections(document.currentResult, document.nodeResults);
		}
		MADCLIRemoveSessionCache(entry.sessionCacheURL);
	}
	[documents removeAllObjects];
	return MADCLIExitSuccess;
}

MADCLIOutcome *MADCLIServeCommand(MADCLIContext *context, NSError **error) {
	// The protocol owns stdout; a command envelope would be a second response.
	// --json is therefore a usage error before any request is read.
	if (context.jsonRequested) {
		if (error) *error = MADCLIUsageError(@"serve speaks JSON on stdout; --json is not applicable.");
		return nil;
	}
	if (MADCLIRunServe(context.verifiedDeliveryProvider) == MADCLIExitSuccess) return [MADCLIOutcome success];
	if (error) *error = MADCLIUsageError(@"The serve session could not be completed.");
	return nil;
}
