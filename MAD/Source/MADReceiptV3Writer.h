//
//  MADReceiptV3Writer.h
//  MAD
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Internal receipt-v3 writer and publication lifecycle (R1.0D4).
//
//  This is an internal engine component exercised only through a test-only
//  trusted configuration attached by a dedicated test harness.  Shipping
//  commands, environment variables, preferences, runtime flags, applications
//  and ordinary service entry points never construct or attach a configuration:
//  production writers continue to emit v1/v2 receipts and production readers
//  continue to refuse v3.  Activation is a separate, explicitly approved
//  change.
//
//  The writer implements the design §4 commit lifecycle:
//
//    * preparation and whole-file streaming digests happen outside the shared
//      publication lock, retaining open read-only descriptors and file identity;
//    * the short publication critical section revalidates leases, file
//      identity, expected base publication, execution provenance, parameters
//      and node completeness, finalizes the commit-attempt `publishedAt` and
//      `metadataSha256`, and atomically replaces `generation.json`;
//    * committed outcomes are reported separately from failure before
//      replacement and from unconfirmed/possibly-committed replacement;
//    * post-commit maintenance (stable compatibility map, format marker,
//      telemetry, prune) revalidates the authoritative publication identity
//      before each auxiliary write and never rolls back a confirmed receipt.
//
//  Diagnostics never contain credentials, raw parameter values, raw source
//  endpoints or row values.  Trusted identity fixtures are explicit inputs
//  supplied by the internal caller; the engine never derives or persists a key
//  itself.
//

#ifndef MAD_MADReceiptV3Writer_h
#define MAD_MADReceiptV3Writer_h

#if defined(MAD_TEST_HOOKS)

#import <Foundation/Foundation.h>
#import <MAD/MADReceiptV3.h>

NS_ASSUME_NONNULL_BEGIN

@class MADExecutionProvenance;
@class MADExecutionSourceContextSnapshot;
@class MADReceiptV3CapturedExecution;
@class MADReceiptV3WriterResult;
@protocol MADDocumentDataProtocol;

FOUNDATION_EXPORT NSString * const MADReceiptV3WriterErrorDomain;

/// Keys in a writer-domain error's userInfo.  All values are safe machine
/// tokens, opaque identifiers or a nested error; never receipt values, row
/// data, parameter values, credentials or raw endpoints.
FOUNDATION_EXPORT NSString * const MADReceiptV3WriterStageErrorKey;
FOUNDATION_EXPORT NSString * const MADReceiptV3WriterReasonErrorKey;
FOUNDATION_EXPORT NSString * const MADReceiptV3WriterFailureCategoryErrorKey;
FOUNDATION_EXPORT NSString * const MADReceiptV3WriterPossiblyCommittedErrorKey;

typedef NS_ENUM(NSInteger, MADReceiptV3WriterErrorCode) {
	MADReceiptV3WriterErrorInvalidInput = 1,
	MADReceiptV3WriterErrorEvidenceUnavailable,
	MADReceiptV3WriterErrorInconsistentEvidence,
	MADReceiptV3WriterErrorStagingFailed,
	MADReceiptV3WriterErrorFinalizationFailed,
	MADReceiptV3WriterErrorCancelled,
	MADReceiptV3WriterErrorLockFailed,
	MADReceiptV3WriterErrorPreconditionFailed,
	MADReceiptV3WriterErrorStalePublication,
	MADReceiptV3WriterErrorDefinitionIncompatible,
	MADReceiptV3WriterErrorContextIncompatible,
	MADReceiptV3WriterErrorParameterMismatch,
	MADReceiptV3WriterErrorIncompleteNodes,
	MADReceiptV3WriterErrorReceiptWriteFailed,
	MADReceiptV3WriterErrorUnconfirmedCommit,
	MADReceiptV3WriterErrorRecoveryRefused,
};

/// Structured outcome of one v3 publication attempt.
typedef NS_ENUM(NSInteger, MADReceiptV3WriterOutcome) {
	/// Staging, preparation, precondition revalidation, validation or the
	/// receipt replacement itself failed before a new receipt became visible.
	/// The previous publication (or absence of one) remains authoritative.
	MADReceiptV3WriterOutcomeFailedBeforeCommit = 0,
	/// The receipt replacement and durability confirmation succeeded.  Any
	/// maintenance failures are reported as warnings without rolling back.
	MADReceiptV3WriterOutcomeCommitted = 1,
	/// A receipt replacement may have become visible, but durability could not
	/// be confirmed (post-rename flush failure, cancellation after rename or
	/// process interruption before confirmation).  Callers must inspect the
	/// actual receipt and reconcile; they must never report that nothing was
	/// published.
	MADReceiptV3WriterOutcomeUnconfirmedPossiblyCommitted = 2,
};

/// Test-only trusted configuration.  Constructed only by the dedicated test
/// harness from explicit, isolated synthetic identity fixtures.  No shipping
/// code path creates or attaches one.
@interface MADReceiptV3WriterConfiguration : NSObject

/// Lowercase SHA-256 hex opaque execution-context key identifier and binding
/// supplied by the trusted internal caller.  The engine never derives a key.
@property (nonatomic, readonly, copy) NSString *executionContextKeyId;
@property (nonatomic, readonly, copy) NSString *executionContextBinding;

/// Supplies the ordered opaque source identity tokens for the effective source
/// context observed by the engine.  The block must return one token per
/// observed source fact in the same order, with a driver matching the fact and
/// an identity key id equal to `executionContextKeyId`.  Returning nil with
/// `error:NULL` means the evidence is unavailable; returning nil with an error
/// refuses the capture/publication.
@property (nonatomic, readonly, copy)
	NSArray<MADReceiptV3Source *> * _Nullable (^sourceIdentityProvider)(
		MADExecutionSourceContextSnapshot *sourceContext,
		NSError * _Nullable __autoreleasing * _Nullable error);

/// Test-only deterministic coordination invoked synchronously at named writer
/// stages.  The hook cannot grant success or alter recorded state directly; it
/// only coordinates timing (for example pausing a writer to interleave another
/// publication).  Production never sets this.
@property (nonatomic, copy, nullable) void (^interlock)(NSString *stage);

/// Test-only deterministic fault injection invoked synchronously at named
/// writer stages (before the corresponding action).  Returning YES aborts the
/// stage with the supplied error.  Production never sets this.
@property (nonatomic, copy, nullable)
	BOOL (^faultInjector)(NSString *stage, NSError * _Nullable __autoreleasing * _Nullable error);

/// Cooperative cancellation polled between bounded reads and at stage
/// boundaries.  Returning YES cancels preparation; after a receipt rename it
/// makes the outcome unconfirmed rather than "nothing published".
@property (nonatomic, copy, nullable) BOOL (^cancellation)(void);

/// Called synchronously with the immutable structured result of each writer
/// publication attempt (refresh/promotion), before the caller resumes.
@property (nonatomic, copy, nullable) void (^publicationObserver)(MADReceiptV3WriterResult *result);

/// Called synchronously when an execution snapshot is captured for a produced
/// result (including an unpublished session preview).
@property (nonatomic, copy, nullable) void (^captureObserver)(MADReceiptV3CapturedExecution *capture);

/// Wait bound for the shared publication lock.  A negative value uses the
/// standard configured default (30 s or `MAD_PUBLICATION_LOCK_TIMEOUT_SECONDS`).
@property (nonatomic) NSTimeInterval lockTimeout;

- (instancetype)initWithExecutionContextKeyId:(NSString *)executionContextKeyId
					   executionContextBinding:(NSString *)executionContextBinding
						sourceIdentityProvider:
							(NSArray<MADReceiptV3Source *> * _Nullable (^)(
								MADExecutionSourceContextSnapshot *sourceContext,
								NSError * _Nullable __autoreleasing * _Nullable error))sourceIdentityProvider
	NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@end

/// Test-only trusted-caller interface for attaching writer configuration to
/// documents as the CLI/serve opens or creates them.  The ordinary CLI main
/// passes no provider, so no command option, environment variable or default
/// can reach this.
@protocol MADReceiptV3WriterProviding <NSObject>
@optional
- (nullable MADReceiptV3WriterConfiguration *)receiptV3WriterConfigurationForDocumentAtURL:(NSURL *)documentURL;
@end

/// Immutable execution snapshot captured when a result is produced.
@interface MADReceiptV3CapturedExecution : NSObject
@property (nonatomic, readonly, copy) NSString *rootGeneration;
/// Node generations keyed by canonical positive decimal query identifier.
@property (nonatomic, readonly, copy) NSDictionary<NSString *, NSString *> *nodeGenerationsByQueryIdentifier;
@property (nonatomic, readonly, copy) NSString *documentURLPath;
@property (nonatomic, readonly, copy) NSString *captureCacheDirectoryPath;
@property (nonatomic, readonly, strong) MADExecutionProvenance *provenance;
@end

/// Immutable structured outcome of one v3 publication attempt.
@interface MADReceiptV3WriterResult : NSObject
@property (nonatomic, readonly) MADReceiptV3WriterOutcome outcome;
/// YES only for a confirmed commit.  Maintenance warnings do not clear it.
@property (nonatomic, readonly) BOOL committed;
/// YES for unconfirmed/possibly committed replacement; inspect/recover.
@property (nonatomic, readonly) BOOL possiblyCommitted;
/// YES when no new receipt became visible and the previous publication (or
/// absence) remains authoritative.
@property (nonatomic, readonly) BOOL failedBeforeCommit;
@property (nonatomic, readonly, copy, nullable) NSString *publicationId;
@property (nonatomic, readonly, copy, nullable) NSString *generation;
@property (nonatomic, readonly, copy, nullable) NSString *publishedAt;
@property (nonatomic, readonly, copy, nullable) NSString *executedAt;
@property (nonatomic, readonly, copy, nullable) NSString *executionIdentifier;
@property (nonatomic, readonly, copy, nullable) NSString *metadataSha256;
@property (nonatomic, readonly, copy, nullable) NSString *previousPublicationId;
/// The exact generation manifest this attempt committed, captured from the
/// validated receipt before releasing the publication lock.  Present on a
/// committed outcome even when a later publication supersedes it on disk.
@property (nonatomic, readonly, copy, nullable) NSDictionary<NSString *, id> *committedManifest;
@property (nonatomic, readonly, copy) NSArray<NSString *> *maintenanceWarnings;
@property (nonatomic, readonly) BOOL maintenancePending;
@property (nonatomic, readonly) BOOL cancelled;
/// Failure or unconfirmed-commit diagnostic; nil for a confirmed commit.
@property (nonatomic, readonly, copy, nullable) NSError *error;
/// Measured preparation (outside lock) and lock wait/hold durations.
@property (nonatomic, readonly) NSTimeInterval preparationSeconds;
@property (nonatomic, readonly) NSTimeInterval lockWaitSeconds;
@property (nonatomic, readonly) NSTimeInterval lockHoldSeconds;
/// Exact row/map bytes streamed during preparation.
@property (nonatomic, readonly) uint64_t resultBytesDigested;
@end

#pragma mark - Cache inspection and restart reconciliation

typedef NS_ENUM(NSInteger, MADReceiptV3CachePublicationState) {
	/// No receipt exists (an empty or candidate-only cache).
	MADReceiptV3CachePublicationStateAbsent = 0,
	/// A structurally valid legacy v1/v2 receipt is present.
	MADReceiptV3CachePublicationStateLegacy,
	/// A valid v3 receipt is present and authoritative.
	MADReceiptV3CachePublicationStateValidV3,
	/// A receipt or modern publication artifact exists but cannot be parsed
	/// into a supported committed publication.  Fail closed; never fall back.
	MADReceiptV3CachePublicationStateInvalidModern,
};

@interface MADReceiptV3CacheInspection : NSObject
@property (nonatomic, readonly) MADReceiptV3CachePublicationState state;
@property (nonatomic, readonly, copy, nullable) NSString *publicationId;
@property (nonatomic, readonly, copy, nullable) NSString *generation;
@property (nonatomic, readonly, copy, nullable) NSString *publishedAt;
@property (nonatomic, readonly, copy, nullable) NSString *executedAt;
@property (nonatomic, readonly, copy, nullable) NSString *executionIdentifier;
@property (nonatomic, readonly, copy, nullable) NSString *metadataSha256;
@property (nonatomic, readonly, copy, nullable) NSString *documentRevisionSha256;
@property (nonatomic, readonly, copy, nullable) NSString *receiptSha256;
/// Machine failure token when the existing receipt is invalid/unsupported.
@property (nonatomic, readonly, copy, nullable) NSString *failureReason;
@property (nonatomic, readonly, copy, nullable) NSError *error;
@end

@interface MADReceiptV3RecoveryResult : NSObject
@property (nonatomic, readonly, strong) MADReceiptV3CacheInspection *inspection;
/// YES when auxiliary reconciliation (stable map, marker, prune) completed for
/// the visible valid v3 publication.  Never implies anything was rolled back.
@property (nonatomic, readonly) BOOL reconciled;
@property (nonatomic, readonly, copy) NSArray<NSString *> *warnings;
@property (nonatomic, readonly, copy, nullable) NSError *error;
@end

#pragma mark - Test-only attachment and operations

/// Attaches `configuration` to `document`'s shared execution.  Returns NO for
/// a document without a shared execution or invalid input.  Only the test
/// harness calls this.
FOUNDATION_EXPORT BOOL MADReceiptV3WriterAttachTestConfiguration(id document,
																  MADReceiptV3WriterConfiguration *configuration,
																  NSError * _Nullable __autoreleasing * _Nullable error);
FOUNDATION_EXPORT MADReceiptV3WriterConfiguration * _Nullable
	MADReceiptV3WriterTestConfigurationForDocument(id document);
/// YES when the document carries a test configuration (generation tokens are
/// then lowercase canonical UUIDs for receipt v3).
FOUNDATION_EXPORT BOOL MADReceiptV3WriterDocumentUsesReceiptV3Generations(id document);
/// The captured execution snapshot for `rootGeneration`, if one is retained
/// for an unpublished session preview.
FOUNDATION_EXPORT MADReceiptV3CapturedExecution * _Nullable
	MADReceiptV3WriterCapturedExecutionForRootGeneration(id document, NSString *rootGeneration);
/// Forgets a captured execution snapshot (after consumption/discard).
FOUNDATION_EXPORT void MADReceiptV3WriterForgetCapturedExecution(id document, NSString *rootGeneration);

/// Promotes the current session preview into a new v3 publication following
/// the §7 promotion contract: a new publication identity and commit-attempt
/// `publishedAt`, preserving the recorded execution identity/time, document
/// revision, execution definition, source context and parameter binding.  The
/// captured provenance must exist and be complete; the current definition,
/// source context and parameter declarations must match it; Save As (a
/// different document path) is refused and requires an explicit refresh.
/// A no-op returning NO for a document without a test configuration is not
/// supported: callers check the configuration first.
FOUNDATION_EXPORT BOOL MADReceiptV3WriterPromoteCapturedResult(id<MADDocumentDataProtocol> document,
																NSDictionary<NSString *, id> * _Nullable parameterValues,
																NSError * _Nullable __autoreleasing * _Nullable error);

/// Reads the actual receipt state of `cacheDirectory` without modifying it or
/// contacting any source.  `stableMapURL` identifies the stable compatibility
/// map (document.urlDataTableCache) so it is not mistaken for a retained map.
/// Always returns an inspection object; `error` is filled when the directory
/// cannot be inspected.
FOUNDATION_EXPORT MADReceiptV3CacheInspection * _Nullable
	MADReceiptV3WriterInspectCache(NSURL *cacheDirectory,
								   NSURL * _Nullable stableMapURL,
								   NSError * _Nullable __autoreleasing * _Nullable error);

/// Restart reconciliation for a cache directory.  Reads the receipt as
/// authority: a valid v3 receipt is never rolled back, and auxiliary state
/// (stable compatibility map, publication-format marker, prune, stale leases
/// for named generations) is best-effort reconciled from it.  Invalid modern
/// state is refused without modification.
FOUNDATION_EXPORT BOOL MADReceiptV3WriterRecoverCache(NSURL *cacheDirectory,
													   NSURL * _Nullable stableMapURL,
													   id<MADDocumentDataProtocol> _Nullable document,
													   NSData * _Nullable previousManifestData,
													   NSSet<NSString *> * _Nullable protectedIdentifiers,
													   MADReceiptV3RecoveryResult * _Nullable * _Nullable result,
													   NSError * _Nullable __autoreleasing * _Nullable error);

NS_ASSUME_NONNULL_END

#endif /* defined(MAD_TEST_HOOKS) */

#endif
