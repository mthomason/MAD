//
//  MADVerifiedResult.h
//  MAD
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Engine-internal verified-result handle and connection factory (R1.0D2B).
//
//  A verified result selects and pins one coherent receipt v3 publication
//  under the shared publication lock, validates its metadata against
//  independently supplied evidence, verifies the exact retained-map bytes and
//  finalized row-database bytes of the selected entries, and exposes SQLite
//  connections/enumerators only through leases bound to those verified bytes
//  (descriptor-bound POSIX connections or an owner-private verified snapshot).
//
//  This is an internal engine component.  Production writers still emit v1/v2
//  receipts, ordinary readers still refuse v3 receipts, and no CLI/serve/UI
//  consumption contract is changed here (R1.0D3).  A normal pathname open
//  never inherits verified status.
//

#ifndef MAD_MADVerifiedResult_h
#define MAD_MADVerifiedResult_h

#import <Foundation/Foundation.h>
#import <MAD/MADReceiptV3.h>

NS_ASSUME_NONNULL_BEGIN

@class MADDataTableFast, MADReportExportSource;

FOUNDATION_EXPORT NSString * const MADVerifiedResultErrorDomain;

/// Derived-layout verification-class tokens (R1.0D5, MAD-LAYOUT-DEPENDENCY-V2).
/// Only `content-verified` identifies rows verified through this handle; every
/// shipping v1/v2/legacy/session/historical read stays `unbound`.
FOUNDATION_EXPORT NSString * const MADVerifiedLayoutVerificationClassContentVerified;
FOUNDATION_EXPORT NSString * const MADVerifiedLayoutVerificationClassUnbound;

/// Keys in MADVerifiedResultErrorDomain errors.  Values are opaque diagnostic
/// tokens or generation/publication identifiers; never credentials, parameter
/// values, raw endpoints or row values.
FOUNDATION_EXPORT NSString * const MADVerifiedResultFailureCategoryErrorKey;
FOUNDATION_EXPORT NSString * const MADVerifiedResultReasonErrorKey;
FOUNDATION_EXPORT NSString * const MADVerifiedResultEntryGenerationErrorKey;
FOUNDATION_EXPORT NSString * const MADVerifiedResultVerificationStateErrorKey;

typedef NS_ENUM(NSInteger, MADVerifiedResultErrorCode) {
	MADVerifiedResultErrorCancelled = 1,
	MADVerifiedResultErrorReceiptUnavailable,
	MADVerifiedResultErrorReceiptInvalid,
	MADVerifiedResultErrorUnsupportedPublication,
	MADVerifiedResultErrorVerificationEvidenceUnavailable,
	MADVerifiedResultErrorDefinitionIncompatible,
	MADVerifiedResultErrorContextIncompatible,
	MADVerifiedResultErrorStructuralDamage,
	MADVerifiedResultErrorContentDigestMismatch,
	MADVerifiedResultErrorUnverifiedHistorical,
	MADVerifiedResultErrorDatabaseInUse,
	MADVerifiedResultErrorPublicationChanged,
	MADVerifiedResultErrorInvalidated,
	MADVerifiedResultErrorAdapterUnavailable,
	MADVerifiedResultErrorPermission,
	MADVerifiedResultErrorIO,
	MADVerifiedResultErrorInvalidRequest,
	MADVerifiedResultErrorCloseTimedOut,
};

/// Adapter used to bind SQLite consumption to verified row-database bytes.
typedef NS_ENUM(NSInteger, MADVerifiedResultAdapter) {
	/// Descriptor-bound POSIX connections where supported, otherwise an
	/// owner-private verified snapshot.
	MADVerifiedResultAdapterAutomatic = 0,
	/// Descriptor-bound POSIX connections only; refuses where unavailable.
	MADVerifiedResultAdapterDescriptorPath = 1,
	/// Owner-private verified snapshot copy for every verified row entry.
	MADVerifiedResultAdapterPrivateSnapshot = 2,
};

/// Operation for which a verified-result observation answers what was checked,
/// structural availability/observed count and whether rows may be consumed.
typedef NS_ENUM(NSInteger, MADVerifiedResultOperation) {
	/// Metadata-only inspection: validates receipt metadata and retained maps
	/// against independently supplied evidence; performs no additional row
	/// hashing, snapshot copying or SQLite structure observation.  Exposes no
	/// rows and never consumes rows.
	MADVerifiedResultOperationInspectMetadata = 0,
	/// Structural inspection: observes the receipt, retained map and actual
	/// SQLite table through verified bytes/connections (count, ordinary rowid
	/// table kind, ordered physical schema and declared types).  Depending on
	/// the platform adapter a previously unverified entry may require the
	/// existing whole-file row hash or verified private snapshot copy; report
	/// it through the observation's work counters.  Exposes no rows and never
	/// consumes rows.
	MADVerifiedResultOperationInspectStructure,
	/// Row consumption: requires validated metadata, successful structural
	/// observation, verified content and current owner-bound selection for the
	/// requested entries.
	MADVerifiedResultOperationConsumeRows,
};

/// Structural observation state for one entry.
typedef NS_ENUM(NSInteger, MADVerifiedResultStructureState) {
	/// No structural observation has completed for the entry's current
	/// verification epoch.
	MADVerifiedResultStructureStateUnobserved = 0,
	/// Receipt, retained map and actual SQLite table agreed on row count,
	/// ordinary rowid table kind, ordered physical schema and declared types.
	/// Does not claim that every cell value was validated.
	MADVerifiedResultStructureStateValid,
	/// A confirmed structural mismatch or damage refused observation (row
	/// count or schema mismatch, missing/sidecar file, header integrity or
	/// binding failure).  The entry is unusable.
	MADVerifiedResultStructureStateInvalid,
	/// Structure could not be observed because of cancellation, contention,
	/// permission or a storage/resource failure.  This is not a corruption
	/// claim; the entry was not marked damaged and a later attempt may retry.
	MADVerifiedResultStructureStateUnavailable,
};

/// Consumer-facing content verification state for one entry.  Kept distinct
/// from the internal digest fact `rowContentDigestVerified`.
typedef NS_ENUM(NSInteger, MADVerifiedResultContentState) {
	/// No current verified content epoch exists for the entry (not verified,
	/// or the selection/handle epoch is no longer current).
	MADVerifiedResultContentStateUnchecked = 0,
	/// Metadata and structure are valid, the whole row file length/SHA-256
	/// matched the receipt and the owner-bound selection is current.
	MADVerifiedResultContentStateVerified,
	/// Confirmed content, identity, structural or binding damage; unusable.
	MADVerifiedResultContentStateInvalid,
};

/// Verification depth requested at open.
typedef NS_ENUM(NSInteger, MADVerifiedResultVerificationDepth) {
	/// Existing D2B behavior (default): validate metadata and retained maps,
	/// then content-verify the selected entries during open.
	MADVerifiedResultVerificationDepthContentVerified = 0,
	/// Validate metadata and retained maps against independent evidence and
	/// acquire durable pins, but do not hash/copy row bytes or open SQLite
	/// during open.  Selected entries remain content-unchecked and cannot be
	/// consumed until a structure/content observation or verified table/export
	/// source acquisition succeeds.
	MADVerifiedResultVerificationDepthMetadataOnly = 1,
};

/// Independently supplied current facts compared with the receipt v3 metadata.
/// Nil fields mean the evidence is unavailable: the handle must refuse with
/// `verification_evidence_unavailable` rather than fabricate or take the
/// receipt's own claims as corroboration.  A complete verified open currently
/// requires all execution-definition, execution-context, source, node-plan and
/// parameter facts; execution-definition/context/source identity capture is a
/// future writer/consumer boundary (D3/D4) and is supplied explicitly by the
/// engine caller.
@interface MADVerifiedResultEvidence : NSObject

@property (nonatomic, readonly, copy, nullable) NSString *executionDefinitionDigest;
@property (nonatomic, readonly, copy, nullable) NSString *executionContextKeyId;
@property (nonatomic, readonly, copy, nullable) NSString *executionContextBinding;
@property (nonatomic, readonly, copy, nullable) NSArray<MADReceiptV3Source *> *expectedSources;
@property (nonatomic, readonly, copy, nullable) NSArray<NSString *> *requiredNodeIdentifiers;
/// NSNumber boolean: YES when the definition declares parameters, NO otherwise.
@property (nonatomic, readonly, copy, nullable) NSNumber *parameterDeclared;
@property (nonatomic, readonly, copy, nullable) NSString *parameterDeclarationDigest;
@property (nonatomic, readonly, nullable) MADReceiptV3Fingerprint *parameterValueFingerprint;
/// Optional current saved-document revision (provenance warning only).
@property (nonatomic, readonly, copy, nullable) NSString *currentDocumentRevisionSha256;

- (instancetype)initWithExecutionDefinitionDigest:(nullable NSString *)executionDefinitionDigest
							executionContextKeyId:(nullable NSString *)executionContextKeyId
						 executionContextBinding:(nullable NSString *)executionContextBinding
								   expectedSources:(nullable NSArray<MADReceiptV3Source *> *)expectedSources
						  requiredNodeIdentifiers:(nullable NSArray<NSString *> *)requiredNodeIdentifiers
								parameterDeclared:(nullable NSNumber *)parameterDeclared
					   parameterDeclarationDigest:(nullable NSString *)parameterDeclarationDigest
					   parameterValueFingerprint:(nullable MADReceiptV3Fingerprint *)parameterValueFingerprint
					   currentDocumentRevision:(nullable NSString *)currentDocumentRevisionSha256 NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

/// Captures only facts available without the future execution-definition,
/// execution-context and source-identity capture boundaries.  The returned
/// evidence leaves those facts nil and therefore cannot by itself grant
/// verification.
+ (MADVerifiedResultEvidence *)evidenceCapturingDocumentRevision:(nullable NSString *)documentRevisionSha256
												parameterDeclared:(nullable NSNumber *)parameterDeclared
									   parameterDeclarationDigest:(nullable NSString *)parameterDeclarationDigest
									   parameterValueFingerprint:(nullable MADReceiptV3Fingerprint *)parameterValueFingerprint;

@end

/// Selection and verification options.  The default selects the root entry of
/// the current publication with automatic adapter selection.
@interface MADVerifiedResultOptions : NSObject
@property (nonatomic) MADVerifiedResultAdapter adapter;
/// When non-nil the selected receipt must carry this publicationId; a
/// different current publication is refused, never silently substituted.
@property (nonatomic, copy, nullable) NSString *expectedPublicationId;
/// Optional exact generation expectations keyed by canonical query identifier
/// ("0" for root).  A missing identifier or a different generation refuses.
@property (nonatomic, copy, nullable) NSDictionary<NSString *, NSString *> *expectedGenerationsByQueryIdentifier;
/// Query identifiers eagerly content-verified at open (and the default
/// observation selection).  Nil or empty means the root entry ("0") only.
/// Explicit observations and verified table/export factories may name other
/// entries of the pinned publication and verify them per entry.
@property (nonatomic, copy, nullable) NSArray<NSString *> *selectedQueryIdentifiers;
/// Passed to MADPublicationLock; < 0 uses the default timeout.
@property (nonatomic) NSTimeInterval lockTimeout;
/// Bounded wait for dependent leases during close/invalidation.
@property (nonatomic) NSTimeInterval closeTimeout;
/// Verification depth performed during open.  Defaults to the existing
/// content-verified behavior; metadata-only defers selected row hashing/copy
/// and SQLite observation to an explicit observation or row-consuming call.
@property (nonatomic) MADVerifiedResultVerificationDepth verificationDepth;
@end

/// Immutable description of one verified publication entry.  Whole-publication
/// metadata validation covers every entry's retained map; row content
/// verification is per entry and reported only by `rowContentVerified`.
@interface MADVerifiedResultEntry : NSObject
@property (nonatomic, readonly, copy) NSString *queryIdentifier;
@property (nonatomic, readonly, copy) NSString *generation;
@property (nonatomic, readonly, copy) NSString *rowFile;
@property (nonatomic, readonly, copy) NSString *columnMapFile;
/// Declared row count from the receipt (metadata label only; never an observed
/// SQLite count).  Retained for D2B compatibility; see `declaredRowCount` and
/// `observedRowCount` for the explicit count provenance.
@property (nonatomic, readonly) uint64_t rowCount;
/// Declared row count from the receipt; same value as `rowCount`.
@property (nonatomic, readonly) uint64_t declaredRowCount;
/// Observed SQLite row count after structural observation for the current
/// epoch.  nil means unknown/not observed; `@0` is an observed empty table.
/// Preserved when a count-mismatch refusal observed a different count.
@property (nonatomic, readonly, copy, nullable) NSNumber *observedRowCount;
/// Structural observation state for this entry.
@property (nonatomic, readonly) MADVerifiedResultStructureState structureState;
/// YES only when `structureState` is Valid for a live, non-invalidated entry.
/// Does not claim every cell value was validated.
@property (nonatomic, readonly) BOOL structurallyAvailable;
/// YES only after structural observation verified the ordinary rowid table
/// kind and the complete ordered physical schema against the column map.
@property (nonatomic, readonly) BOOL tableKindVerified;
/// YES only after structural observation verified ordered physical columns and
/// applicable declared SQLite types against the map/receipt column contract.
@property (nonatomic, readonly) BOOL physicalSchemaVerified;
@property (nonatomic, readonly, copy) NSArray<MADReceiptV3Column *> *columns;
/// YES only after the exact row-database bytes were streamed and matched the
/// receipt integrity digest/length for this entry's verified epoch and the
/// entry has not been invalidated.  A stale success is cleared on confirmed
/// content/binding/structural failure.
@property (nonatomic, readonly) BOOL rowContentVerified;
/// Internal D2B digest fact: YES when the exact row-database bytes matched the
/// receipt length/SHA-256 for this entry's verified epoch.  Remains YES when a
/// later structural check fails; clears on content digest/identity failure or
/// invalidation.  Not a consumer all-clear by itself.
@property (nonatomic, readonly) BOOL rowContentDigestVerified;
/// Consumer-facing content verification state for this entry.
@property (nonatomic, readonly) MADVerifiedResultContentState contentVerificationState;
/// The exact verified retained-map bytes (nil for an entry whose row was never
/// verified and whose map bytes were not retained after whole-publication
/// metadata validation).
@property (nonatomic, readonly, copy, nullable) NSData *verifiedColumnMapData;
@property (nonatomic, readonly, copy, nullable) NSString *observedRowFileSha256;
@property (nonatomic, readonly) uint64_t observedRowFileBytes;
@property (nonatomic, readonly, copy, nullable) NSString *observedColumnMapSha256;
@property (nonatomic, readonly) uint64_t observedColumnMapBytes;
@end

/// Immutable authoritative dependency identity for one verified publication
/// entry, used as a framed input to MAD-LAYOUT-DEPENDENCY-V2 (R1.0D5).
/// Carries opaque digests/lengths, storage/column/capability contract tokens
/// and the verification class only; never credentials, raw parameter values or
/// private context keys.
@interface MADVerifiedEntryIdentity : NSObject
@property (nonatomic, readonly, copy) NSString *queryIdentifier;
@property (nonatomic, readonly, copy) NSString *generation;
@property (nonatomic, readonly, copy, nullable) NSString *rowFileSha256;
@property (nonatomic, readonly) uint64_t rowFileBytes;
@property (nonatomic, readonly, copy, nullable) NSString *columnMapSha256;
@property (nonatomic, readonly) uint64_t columnMapBytes;
@property (nonatomic, readonly, copy, nullable) NSString *publicationId;
@property (nonatomic, readonly, copy, nullable) NSString *metadataSha256;
@property (nonatomic, readonly, copy, nullable) NSString *rowStorageFormat;
@property (nonatomic, readonly) NSInteger rowStorageVersion;
@property (nonatomic, readonly, copy) NSArray<NSString *> *requiredCapabilities;
@property (nonatomic, readonly, copy) NSArray<NSString *> *columnContractTokens;
@property (nonatomic, readonly, copy, nullable) NSString *parameterDeclarationDigest;
@property (nonatomic, readonly, copy, nullable) NSString *parameterValueFingerprintDigest;
/// One of MADVerifiedLayoutVerificationClassContentVerified /
/// MADVerifiedLayoutVerificationClassUnbound.
@property (nonatomic, readonly, copy) NSString *verificationClass;
- (instancetype)initWithQueryIdentifier:(NSString *)queryIdentifier
                             generation:(NSString *)generation
                          rowFileSha256:(nullable NSString *)rowFileSha256
                           rowFileBytes:(uint64_t)rowFileBytes
                        columnMapSha256:(nullable NSString *)columnMapSha256
                         columnMapBytes:(uint64_t)columnMapBytes
                          publicationId:(nullable NSString *)publicationId
                         metadataSha256:(nullable NSString *)metadataSha256
                       rowStorageFormat:(nullable NSString *)rowStorageFormat
                      rowStorageVersion:(NSInteger)rowStorageVersion
                   requiredCapabilities:(nullable NSArray<NSString *> *)requiredCapabilities
                 columnContractTokens:(nullable NSArray<NSString *> *)columnContractTokens
           parameterDeclarationDigest:(nullable NSString *)parameterDeclarationDigest
        parameterValueFingerprintDigest:(nullable NSString *)parameterValueFingerprintDigest
                     verificationClass:(NSString *)verificationClass NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// Immutable observation of one selected entry for a specific operation.
@interface MADVerifiedResultEntryObservation : NSObject
@property (nonatomic, readonly, copy) NSString *queryIdentifier;
@property (nonatomic, readonly, copy) NSString *generation;
/// Declared count from the receipt; nil only when the identifier was invalid.
@property (nonatomic, readonly, copy, nullable) NSNumber *declaredRowCount;
/// Observed SQLite count; nil means unknown/not observed, `@0` is observed zero.
@property (nonatomic, readonly, copy, nullable) NSNumber *observedRowCount;
@property (nonatomic, readonly) MADVerifiedResultStructureState structureState;
/// YES only when metadata validated, selection is current, structureState is
/// Valid and the entry is not invalidated.  Does not claim cell validation.
@property (nonatomic, readonly) BOOL structurallyAvailable;
@property (nonatomic, readonly) BOOL tableKindVerified;
@property (nonatomic, readonly) BOOL physicalSchemaVerified;
@property (nonatomic, readonly) BOOL rowContentDigestVerified;
@property (nonatomic, readonly) MADVerifiedResultContentState contentVerificationState;
/// First failure for this entry (damage, unavailable resource, cancellation or
/// stale selection), or nil when this entry's checks completed.
@property (nonatomic, readonly, copy, nullable) NSError *failureError;
/// YES only for a ConsumeRows observation when metadata validated, the handle
/// selection is current, every selected entry is structurally available and
/// content-verified, no entry failed and the aggregate operation is permitted.
/// For a combined selection a bad required entry makes every entry's flag NO
/// so no partial success is returned; healthy entries remain individually
/// observable/consumable through their own selection.
@property (nonatomic, readonly) BOOL rowConsumptionPermitted;
@end

/// Immutable engine answer to: what was checked for this selection; is the
/// result structurally available and which count was observed; may this
/// operation consume rows now?  Produced by a live `MADVerifiedResult` handle
/// and bound to its publication, requested entries, selection and state epoch.
/// Revalidate with `-validateObservation:error:` at an operation boundary
/// before acting on a previously produced observation.
@interface MADVerifiedResultObservation : NSObject
@property (nonatomic, readonly) MADVerifiedResultOperation operation;
@property (nonatomic, readonly, copy) NSString *publicationId;
@property (nonatomic, readonly, copy) NSString *metadataSha256;
/// Requested query identifiers in deterministic observation order, captured as
/// immutable canonical strings; nil/empty requests resolve to the handle's
/// ordered eager-selection entries.
@property (nonatomic, readonly, copy) NSArray<NSString *> *selectedQueryIdentifiers;
@property (nonatomic, readonly, copy) NSArray<MADVerifiedResultEntryObservation *> *entries;
/// YES only after a complete metadata validation with required evidence.
@property (nonatomic, readonly) BOOL metadataValidated;
@property (nonatomic, readonly) BOOL wholePublicationMapsVerified;
/// Completed checks from metadata validation; see MADReceiptV3CheckedFacts.
@property (nonatomic, readonly) MADReceiptV3CheckedFacts checkedFacts;
@property (nonatomic, readonly, copy) NSArray<NSString *> *warnings;
/// YES when the handle was live and owned this requested selection when the
/// observation was produced and the observation's epoch is still current.
/// Invalidation/close/cancelled state makes this NO.
@property (nonatomic, readonly) BOOL selectionCurrent;
/// Aggregate structural availability: metadata validated, selection current,
/// non-empty selection and every selected entry structureState Valid.
@property (nonatomic, readonly) BOOL structurallyAvailable;
/// Aggregate content verification: every selected entry contentVerificationState
/// Verified.  A digest-fact-only state (for example default-open digest success
/// without structural observation) is not an all-clear and reports NO here.
@property (nonatomic, readonly) BOOL contentVerified;
/// YES only for MADVerifiedResultOperationConsumeRows when metadata validated,
/// selection is current, every selected entry is structurally available and
/// content-verified and no entry failed.  False for inspection operations even
/// when the entry is verified; inspections expose no rows.
@property (nonatomic, readonly) BOOL mayConsumeRows;
/// Deterministic refusal token when `mayConsumeRows` is NO, else nil.  Priority
/// order: `invalid_selection`, `cancelled`/`selection_invalidated`,
/// `metadata_unvalidated`, `inspection_only`, `structure_invalid`,
/// `structure_unavailable`, `structure_unobserved`, `content_invalid`,
/// `content_unchecked`, `operation_failed`, `not_ready`.
@property (nonatomic, readonly, copy, nullable) NSString *rowConsumptionRefusalReason;
/// Primary failure (first failed selected entry in selection order, or the
/// operation failure), or nil when all requested checks completed.
@property (nonatomic, readonly, copy, nullable) NSError *failureError;
/// YES when the failure was cancellation; cancellation never claims damage.
@property (nonatomic, readonly) BOOL cancelled;
/// Cumulative handle-wide completed verification/copy counters captured when
/// the observation was produced; may include concurrent operations on the same
/// handle.
@property (nonatomic, readonly) uint64_t totalMapBytesVerified;
@property (nonatomic, readonly) uint64_t totalRowBytesHashed;
@property (nonatomic, readonly) uint64_t totalSnapshotBytesCopied;
/// Completed verified/copied bytes attributed to this observation call on the
/// calling thread (zero on reuse).  Concurrent operations on other entries do
/// not contribute.  Only completed verified/copied bytes are counted; partial
/// attempted work from a failed read or hash and table/SQL decoding work are
/// not included.
@property (nonatomic, readonly) uint64_t mapBytesVerifiedDuringObservation;
@property (nonatomic, readonly) uint64_t rowBytesHashedDuringObservation;
@property (nonatomic, readonly) uint64_t snapshotBytesCopiedDuringObservation;
- (nullable MADVerifiedResultEntryObservation *)entryObservationForQueryIdentifier:(NSString *)queryIdentifier;
@end

@interface MADVerifiedResult : NSObject

@property (nonatomic, readonly, copy) NSString *publicationId;
/// Root generation token.
@property (nonatomic, readonly, copy) NSString *generation;
/// Publication time from the validated receipt metadata (commit/audit time).
@property (nonatomic, readonly, copy) NSString *publishedAt;
/// Execution time from the validated receipt metadata (when the data was
/// produced; the age of the result).  Always a validated UTC timestamp.
@property (nonatomic, readonly, copy) NSString *executedAt;
@property (nonatomic, readonly, copy) NSString *metadataSha256;
@property (nonatomic, readonly) MADReceiptV3VerificationState verificationState;
@property (nonatomic, readonly, copy) NSString *verificationStateToken;
@property (nonatomic, readonly) BOOL metadataValidated;
@property (nonatomic, readonly) BOOL wholePublicationMapsVerified;
@property (nonatomic, readonly, copy) NSArray<NSString *> *warnings;
@property (nonatomic, readonly) MADReceiptV3CheckedFacts checkedFacts;
/// The adapter that actually bound the verified row bytes.
@property (nonatomic, readonly) MADVerifiedResultAdapter adapterUsed;
/// Non-nil when the verified private snapshot fallback is in use; owned by the
/// handle and removed on close/invalidation after all leases end.
@property (nonatomic, readonly, copy, nullable) NSURL *snapshotDirectoryURL;
/// Entry generations whose row content is currently verified.
@property (nonatomic, readonly, copy) NSArray<NSString *> *rowContentVerifiedEntryGenerations;
@property (nonatomic, readonly) BOOL isClosed;
@property (nonatomic, readonly) BOOL isInvalidated;
/// Cumulative verification work for diagnostics/benchmarking.
@property (nonatomic, readonly) uint64_t totalMapBytesVerified;
@property (nonatomic, readonly) uint64_t totalRowBytesVerified;
@property (nonatomic, readonly) uint64_t totalSnapshotBytesCopied;
/// Current/peak retained map-budget usage for diagnostics; bounded by the
/// configured retained-map limit and reset to zero after cleanup.
@property (nonatomic, readonly) uint64_t retainedMapBytes;
@property (nonatomic, readonly) uint64_t peakRetainedMapBytes;
/// Number of outstanding consumer/connection leases and bound connections.
@property (nonatomic, readonly) NSUInteger activeLeaseCount;
@property (nonatomic, readonly) NSUInteger leasedConnectionCount;
@property (nonatomic, readonly) NSUInteger pendingConnectionCount;
@property (nonatomic, readonly) BOOL hasActivePins;

/// Selects, pins, verifies and returns a handle for a receipt v3 publication.
/// Expensive digest work runs outside the publication lock; the selected
/// entries are revalidated before the handle is returned.  Returns nil and
/// fills `error` on refusal, cancellation or missing evidence.  `error` may be
/// NULL; transitions never depend on the error slot.
+ (nullable instancetype)openVerifiedResultInCacheDirectory:(NSURL *)cacheDirectory
												   evidence:(MADVerifiedResultEvidence *)evidence
													options:(nullable MADVerifiedResultOptions *)options
											   cancellation:(nullable BOOL (^)(void))cancellation
													  error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// The immutable verified metadata for any entry of the publication.  Returns
/// nil for an unknown identifier; rowContentVerified is NO until that entry's
/// row bytes have been verified.
- (nullable MADVerifiedResultEntry *)entryForQueryIdentifier:(NSString *)queryIdentifier;
- (nullable MADVerifiedResultEntry *)entryForGeneration:(NSString *)generation;

/// Authoritative dependency identity for a consumed entry (R1.0D5). Returns nil
/// for an unknown identifier or an unusable handle. The entry's verification
/// class is `content-verified` only while its current structural/content epoch
/// is verified and the handle is live; otherwise `unbound`. Performs no hashing
/// or verification work.
- (nullable MADVerifiedEntryIdentity *)layoutEntryIdentityForQueryIdentifier:(NSString *)queryIdentifier;

/// Freshly verifies selected entries (all row-content-verified entries when
/// `queryIdentifiers` is nil).  A digest or identity mismatch invalidates the
/// affected entry and its leases.
- (BOOL)verifyFreshForQueryIdentifiers:(nullable NSArray<NSString *> *)queryIdentifiers
								 error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Creates a verified-mode table whose map bytes are the retained verified map
/// buffer and whose every SQLite connection/enumerator goes through this
/// handle.  `fresh` re-verifies the entry's whole-file digest first.
- (nullable MADDataTableFast *)newVerifiedTableForQueryIdentifier:(NSString *)queryIdentifier
										  freshContentVerification:(BOOL)fresh
															error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Creates an export source backed exclusively by a verified table entry
/// (fresh whole-entry verification is performed when the full row stream is
/// acquired).  No independent publication pin or pathname lookup is used.
- (nullable MADReportExportSource *)newVerifiedExportSourceForQueryIdentifier:(NSString *)queryIdentifier
																		error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Identity/epoch revalidation for an operation boundary without a full digest
/// unless `fresh` is YES.
- (BOOL)revalidateEntryForQueryIdentifier:(NSString *)queryIdentifier
									fresh:(BOOL)fresh
									error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Produces one immutable observation for the requested operation and a subset
/// (or nil/empty for the handle's eagerly selected entries) of this handle's
/// pinned publication entries.  Requested entries are verified per entry;
/// unrequested entries never inherit verified status.  Never returns nil;
/// invalid requests and refusals are reported in the observation and, when
/// supplied, through `error`.  `error:NULL` never changes state or
/// classification.  Inspection operations perform no row output; a row-
/// consuming operation must be chosen to obtain `mayConsumeRows == YES`.
/// `freshContent:YES` re-hashes selected row bytes and re-observes structure;
/// `NO` reuses a current verified epoch without whole-file hashing.
/// An operation-scoped `MADReportExportCancellation` token installed on the
/// calling thread (an export operation's token) cancels this observation
/// between bounded reads without invalidating the handle or its previously
/// verified entries; the cancelled view reports `cancelled` and retry remains
/// allowed.  The open-time cancellation callback still invalidates the handle.
- (MADVerifiedResultObservation *)observeOperation:(MADVerifiedResultOperation)operation
								  queryIdentifiers:(nullable NSArray<NSString *> *)queryIdentifiers
									 freshContent:(BOOL)freshContent
											error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Revalidates that `observation` belongs to this handle, names its current
/// publication and entries in ordered correspondence with the recorded entry
/// facts (including generation), and that the handle is still live at the
/// observation's state epoch.  Cheap (no whole-file hashing).  A stale,
/// foreign or selection-mismatched observation is refused; its immutable
/// recorded facts are unchanged.  Validation alone never authorizes row
/// consumption (check the operation and recorded decision separately).
- (BOOL)validateObservation:(MADVerifiedResultObservation *)observation
					   error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Explicitly invalidates the handle: cancels every leased enumerator and
/// connection, refuses further acquisitions, and releases descriptors, snapshot
/// files and pins once dependent resources have closed.  Idempotent.
- (void)invalidateWithReason:(nullable NSString *)reason;

/// Cancels/invalidates outstanding leases, waits within the timeout for them
/// to close, then releases descriptors, snapshot files and pins.  Fails without
/// releasing pins when dependent resources do not close in time.
- (BOOL)closeWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (BOOL)closeWithTimeout:(NSTimeInterval)timeout
			cancellation:(nullable BOOL (^)(void))cancellation
				   error:(NSError * _Nullable __autoreleasing * _Nullable)error;

@end

/// Test-only deterministic coordination (R1.0D2B).  Production never sets this
/// callback.  Tests may install a block invoked synchronously at named
/// verification stages (for example `map_hashed_before_parse`,
/// `row_open_before_hash`, `row_hashed_before_store`) to interleave a
/// deterministic file replacement, mutation or cancellation request.  The hook
/// cannot grant verified status or alter results directly; it only coordinates
/// timing.  Pass nil to clear.
FOUNDATION_EXPORT void MADVerifiedResultSetTestInterlock(void (^ _Nullable block)(NSString *stage));

/// Test-only map-limit override (pass 0 for both to restore production defaults
/// of 64 MiB per map and 256 MiB retained in aggregate).  Production never calls
/// this; tests use reduced bounds to exercise boundary success/overflow refusal
/// and bounded peak retention.
FOUNDATION_EXPORT void MADVerifiedResultSetTestMapLimits(uint64_t maximumColumnMapBytes,
														  uint64_t maximumRetainedMapBytes);

/// Test-only deterministic snapshot finalization fault injection: when enabled,
/// the next successful snapshot file close reports failure after the descriptor
/// is actually closed exactly once.  Used to exercise write/finalization error
/// rollback and cleanup.  Production never calls this.
FOUNDATION_EXPORT void MADVerifiedResultSetTestSnapshotCloseFailure(BOOL failNextClose);

/// Test-only deterministic column-map read fault injection: when enabled, the
/// next descriptor-backed column-map read reports the same IO /
/// `column_map_read_failed` error as a failed raw read without altering the
/// file.  Used to exercise lazy-map retry and classification.  Production never
/// calls this.
FOUNDATION_EXPORT void MADVerifiedResultSetTestMapReadFailure(BOOL failNextRead);

NS_ASSUME_NONNULL_END

#endif
