//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADDocumentExecution.h
//  MAD
//
//  One portable execution state for every document adapter.  MADocument (UIKit)
//  and MADHeadlessDocument (AppKit, the CLI, Linux and Windows) both own one of
//  these and forward their cache and publication members to it.  The staging
//  lease, atomic publication transaction, generation receipt read/write,
//  pinned generation verification and cleanup rules live here once.
//
//  The adapter keeps only what a platform lifecycle owns: file coordination,
//  windows, save panels, printing and UI.  It never holds a second row store.
//

#ifndef MAD_MADDocumentExecution_h
#define MAD_MADDocumentExecution_h

#import <Foundation/Foundation.h>
#import <MAD/MADPublication.h>
#import <MAD/MADPublicationReceipt.h>

@class MADDataResult, MADDataTableFast, MADDocumentStore, MADRefreshTelemetry;
@protocol MADDocumentDataProtocol;

NS_ASSUME_NONNULL_BEGIN

/// The cache location holds no published result.
FOUNDATION_EXPORT NSString * const MADDocumentExecutionErrorDomain;

typedef NS_ENUM(NSInteger, MADDocumentExecutionErrorCode) {
	MADDocumentExecutionErrorNoResult = 1,
	MADDocumentExecutionErrorNoCacheLocation = 2,
	MADDocumentExecutionErrorStagedResultMissing = 3,
	MADDocumentExecutionErrorStaleResult = 4,
	MADDocumentExecutionErrorTelemetryMismatch = 5,
	MADDocumentExecutionErrorPublicationFailed = 6,
	MADDocumentExecutionErrorNotVerified = 7,
};

/// What a strict publication read found.  UIKit reads only Verified results;
/// Legacy names a pre-receipt cache that it refuses rather than revives, Missing
/// is an ordinary first use, and Invalid covers a damaged, incomplete or foreign
/// modern publication.
typedef NS_ENUM(NSInteger, MADDocumentPublicationLoadState) {
	MADDocumentPublicationLoadStateMissing = 0,
	MADDocumentPublicationLoadStateLegacy,
	MADDocumentPublicationLoadStateVerified,
	MADDocumentPublicationLoadStateInvalid,
};

/// The adapter supplies paths and platform-specific file writing; the execution
/// owns the document's row table, results, publication gate and receipts.
@protocol MADDocumentExecutionHost <MADDocumentDataProtocol>

@required
- (nullable NSURL *)fileURL;
- (MADDocumentStore *)documentStore;
/// The directory where this session's derived files go: the document's shared
/// cache namespace, or its private unpublished session directory.
- (NSURL *)cachedFilesDirectory;
/// The platform's write options for a published column map.
- (BOOL)writePublishedColumnMapData:(NSData *)data
							  toURL:(NSURL *)url
							  error:(NSError * _Nullable * _Nullable)error;

@optional
/// A render or export result the document is currently pinning, so a publication
/// prune does not remove it while it is being read.
- (nullable MADDataResult *)pinnedRenderResult;
/// YES when the adapter only accepts receipt-verified publications and never
/// wants the legacy stable-map compatibility reload on the refresh path.
- (BOOL)usesVerifiedPublicationReads;
/// Clears the adapter's implicit render pin when the installed result changes.
- (void)executionClearImplicitRenderPin;

@end

@interface MADDocumentExecution : NSObject

- (instancetype)initWithHost:(id<MADDocumentExecutionHost>)host NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@property (nonatomic, weak, readonly, nullable) id<MADDocumentExecutionHost> host;

/// The cache directory for the current session (unpublished session cache or
/// the document's shared namespace).
@property (readonly, nonatomic, copy) NSURL *cacheDirectory;
/// The stable column map path for the current row table.
@property (readonly, nonatomic, copy, nullable) NSURL *urlDataTableCache;

@property (readonly, nonatomic, strong, nullable) MADDataTableFast *dataTable;
/// Adapter/test compatibility: installs a table without changing publication state.
- (void)setDataTable:(nullable MADDataTableFast *)dataTable;
@property (readonly, nonatomic, strong, nullable) MADDataResult *currentResult;
@property (readonly, nonatomic, strong, nullable) MADDataResult *pendingResult;
@property (readonly, nonatomic, copy) NSDictionary<NSNumber *, MADDataResult *> *nodeResults;
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> *publicationParameterValues;

/// Set while a Save As rebind drops the loaded result without loading any cache.
@property (nonatomic, assign) BOOL suppressCacheLoad;

/// The outcome and error of the last strict offline publication read.
@property (readonly, nonatomic, assign) MADDocumentPublicationLoadState publicationLoadState;
@property (readonly, nonatomic, strong, nullable) NSError *publicationLoadError;
/// The verified generation held for the current result, when one was loaded.
@property (readonly, nonatomic, copy, nullable) NSDictionary<NSString *, id> *currentPublicationManifest;
/// The durable pin protecting the installed current result, if any.
@property (readonly, nonatomic, strong, nullable) MADPublicationPin *currentResultPin;

/// Installs results atomically on the refresh-completion path.
- (void)setNodeResults:(nullable NSDictionary<NSNumber *, MADDataResult *> *)results;

/// Clears the table and reloads whatever stable cache exists.  This is the
/// compatibility read the headless CLI and Mac use around their own receipt
/// verification; it does not validate receipts by itself.
- (void)resetCache;

/// Drops the current table/result/pin and creates a fresh empty table for the
/// document's new cache namespace, without loading anything (Save As / rebind).
- (void)rebindCacheNamespace;

/// Stages a new generation without touching the current result.
- (nullable MADDataResult *)beginRefreshResultWithError:(NSError * _Nullable * _Nullable)error;

/// Atomically publishes a staged result through the shared publication
/// transaction.  The hooks run under the shared publication lock.
- (BOOL)publishPendingResult:(MADDataResult *)pendingResult
	   installingNodeResults:(nullable NSDictionary<NSNumber *, MADDataResult *> *)nodeResults
			refreshTelemetry:(nullable MADRefreshTelemetry *)telemetry
			  validateCommit:(nullable MADPublicationCommitValidationBlock)validateCommit
				  didCommit:(nullable MADPublicationCommitObserverBlock)didCommit
					   error:(NSError * _Nullable * _Nullable)error;

- (BOOL)publishPendingResult:(MADDataResult *)pendingResult
	   installingNodeResults:(nullable NSDictionary<NSNumber *, MADDataResult *> *)nodeResults
			refreshTelemetry:(nullable MADRefreshTelemetry *)telemetry
					   error:(NSError * _Nullable * _Nullable)error;

/// Discards the staged result, or only the given staged result if it is still
/// the current pending one.
- (void)discardPendingResult;
- (nullable NSError *)discardPendingResult:(nullable MADDataResult *)pendingResult;

/// Drops the current result and any pending result (close/rebind).
- (void)clearInstalledResult;

/// Loads a retained generation's column map into a fresh table and returns its
/// result.  No source is contacted.
- (nullable MADDataResult *)loadResultFromColumnMapURL:(NSURL *)columnMapURL
												 error:(NSError * _Nullable * _Nullable)error;

/// Installs a loaded result as the root or a node result.
- (BOOL)installResult:(MADDataResult *)result
   forQueryIdentifier:(int64_t)queryIdentifier
			   isRoot:(BOOL)isRoot
				error:(NSError * _Nullable * _Nullable)error;

/// Reads and verifies the published result for offline use under the shared
/// publication lock.  A verified receipt names the retained root generation,
/// which is checked against the document definition and parameter binding,
/// pinned, loaded and installed atomically.  Missing, legacy (obsolete), corrupt
/// or foreign publications are reported without changing any file.
- (MADDocumentPublicationLoadState)loadPublishedResultWithParameters:(nullable NSDictionary<NSString *, id> *)parameterValues
															   error:(NSError * _Nullable * _Nullable)error;

/// Verifies an installed or retained result against the receipt and its files.
/// `queryIdentifier` selects the root (0) or a non-root node generation.
- (BOOL)verifyResult:(MADDataResult *)result
   queryIdentifier:(int64_t)queryIdentifier
		  parameters:(nullable NSDictionary<NSString *, id> *)parameterValues
			   error:(NSError * _Nullable * _Nullable)error;

/// Telemetry sidecar for a result, attaching it to the result when found.
- (nullable MADRefreshTelemetry *)refreshTelemetryForResult:(nullable MADDataResult *)result;

/// The verified publication timestamp of a result: sidecar first, then the
/// generation receipt.
- (nullable NSDate *)publishedAtForResult:(nullable MADDataResult *)result;

/// Rewrites the generation receipt's definition fingerprint after an explicit
/// same-path save of an unchanged refreshed definition, preserving the original
/// publication time and verifying the prior fingerprint first.
- (BOOL)restampReceiptAfterSaveFromDigest:(NSString *)previousDigest
							   toDigest:(NSString *)committedDigest
								  error:(NSError * _Nullable * _Nullable)error;

/// Read-only parameter binding used to verify parameterized receipts.
- (nullable NSDictionary<NSString *, id> *)effectiveParameterValues;

@end

NS_ASSUME_NONNULL_END

#endif
