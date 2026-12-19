//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADPublicationReceipt.h
//  MAD
//
//  The generation receipt (`generation.json`) and publication-format marker
//  schema, strict validation, parameter identity and parameter-value keying.
//
//  Version 1 is the unparameterized receipt emitted for documents that declare
//  no parameters, so older readers can still read those publications.
//  Version 2 adds `parameterDeclarationDigest` (lowercase hex SHA-256 over the
//  canonical declaration rows) and `parameterValueFingerprint`:
//
//    {"scheme":"MAD-PARAM-VALUES-V1",
//     "algorithm":"hmac-sha256",
//     "keyId":"<64 lowercase hex>",
//     "digest":"<64 lowercase hex>"}
//
//  The value digest is HMAC-SHA256 over a domain-separated, length-prefixed
//  canonical typed-value encoding, keyed by a random 32-byte per-cache secret
//  stored in `<cacheDir>/.publication-param.key` (mode 0600, never in a
//  document or receipt).  No plaintext parameter value or unkeyed low-entropy
//  hash is written anywhere.  A v2 receipt whose key is unavailable or whose
//  keyId differs fails closed with E_GENERATION.  A version-1 receipt against
//  a document that now declares parameters is refused with an actionable
//  message to refresh under this build.
//

#ifndef MAD_MADPublicationReceipt_h
#define MAD_MADPublicationReceipt_h

#import <Foundation/Foundation.h>
#import <MAD/MADDocumentDataProtocol.h>

@class MADQLParameterDeclaration, MADQLStatement, MADRefreshTelemetry;

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MADPublicationReceiptState) {
	/// No receipt: a genuine pre-receipt cache.  A modern marker or retained
	/// generation still invalidates this state to Invalid.
	MADPublicationReceiptStateLegacy = 0,
	MADPublicationReceiptStateValid,
	MADPublicationReceiptStateInvalid,
};

/// One computed parameter identity for a document's declarations and values.
@interface MADPublicationParameterIdentity : NSObject

/// YES when the document declares at least one parameter.
@property (readonly, nonatomic) BOOL parameterized;
/// Lowercase 64-hex SHA-256 of the canonical declaration rows (always present
/// when the identity is computed; the empty declaration list has a stable
/// digest too).
@property (readonly, nonatomic, copy) NSString *declarationDigest;
/// The versioned keyed value fingerprint object, or nil for an unparameterized
/// identity that did not compute one.
@property (readonly, nonatomic, copy, nullable) NSDictionary<NSString *, id> *valueFingerprint;

@end

#pragma mark - Document and file helpers

FOUNDATION_EXPORT NSString * _Nullable MADPublicationDocumentFingerprint(NSURL * _Nullable documentURL,
																		 NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT NSString * _Nullable MADPublicationFileSHA256(NSURL * _Nullable fileURL);
/// Lowercase hex SHA-256 of `data`, or nil when data is nil.
FOUNDATION_EXPORT NSString * _Nullable MADPublicationSHA256HexForData(NSData * _Nullable data);

/// The parameter declarations and parsed statement of `document`.  Non-MADQL
/// documents return an empty declaration list and a statement with no
/// parameters.  A malformed revision-5 definition returns nil with its error.
FOUNDATION_EXPORT BOOL MADPublicationParameterDeclarationsForDocument(
		id<MADDocumentDataProtocol> document,
		NSArray<MADQLParameterDeclaration *> * _Nullable * _Nullable outDeclarations,
		MADQLStatement * _Nullable * _Nullable outStatement,
		NSError * _Nullable * _Nullable error);

/// Normalizes runtime values for `declarations` through the shared MADQL
/// validator into canonical typed values keyed by declaration name.  Missing,
/// unknown, duplicate, mismatched and out-of-range values fail with the
/// validator's diagnostic; no value is echoed in an error.
FOUNDATION_EXPORT BOOL MADPublicationNormalizeParameterValues(
		NSArray<MADQLParameterDeclaration *> *declarations,
		NSDictionary<NSString *, id> * _Nullable values,
		BOOL requireAllDeclared,
		NSDictionary<NSString *, id> * _Nullable * _Nullable outNormalized,
		NSError * _Nullable * _Nullable error);

/// Lowercase 64-hex declaration digest over ordered canonical declaration rows.
FOUNDATION_EXPORT NSString *MADPublicationParameterDeclarationDigest(
		NSArray<MADQLParameterDeclaration *> *declarations);

/// Computes the parameter identity for already-normalized values.  When
/// `alwaysFingerprint` is YES (or declarations are non-empty) the per-cache
/// secret key is read, or created when `createKeyIfMissing` is YES; an absent
/// key with creation disallowed fails closed.  `normalizedValues` must contain
/// every declaration when `alwaysFingerprint` is YES and declarations exist.
FOUNDATION_EXPORT MADPublicationParameterIdentity * _Nullable MADPublicationParameterIdentityForDeclarations(
		NSArray<MADQLParameterDeclaration *> *declarations,
		NSDictionary<NSString *, id> * _Nullable normalizedValues,
		NSURL *cacheDirectory,
		BOOL createKeyIfMissing,
		BOOL alwaysFingerprint,
		NSError * _Nullable * _Nullable error);

/// Convenience: reads declarations and normalizes supplied values (requiring
/// all when `requireAll`) and computes the identity.
FOUNDATION_EXPORT MADPublicationParameterIdentity * _Nullable MADPublicationComputeParameterIdentity(
		id<MADDocumentDataProtocol> document,
		NSDictionary<NSString *, id> * _Nullable values,
		BOOL requireAll,
		BOOL createKeyIfMissing,
		BOOL alwaysFingerprint,
		NSError * _Nullable * _Nullable error);

#pragma mark - Receipt

FOUNDATION_EXPORT BOOL MADPublicationDocumentSupportsReceipts(id<MADDocumentDataProtocol> document);

/// Writes and validates `generation.json` for the document's current result.
/// `definitionFingerprint` may be supplied; nil computes it from the document
/// file.  `parameterValues` are normalized and recorded only as a keyed
/// fingerprint (never written).  Retained maps and rows are flushed first.
FOUNDATION_EXPORT BOOL MADPublicationWriteReceipt(id<MADDocumentDataProtocol> document,
												  NSString * _Nullable definitionFingerprint,
												  NSDictionary<NSString *, id> * _Nullable parameterValues,
												  NSError * _Nullable * _Nullable error);

/// Writes and validates the receipt for an explicitly supplied root and node
/// results (used while an engine publication transaction is committing before
/// the new result is installed on the document).
FOUNDATION_EXPORT BOOL MADPublicationWriteReceiptForResult(
		id<MADDocumentDataProtocol> document,
		MADDataResult *rootResult,
		NSDictionary<NSNumber *, MADDataResult *> * _Nullable nodeResults,
		NSString * _Nullable definitionFingerprint,
		NSDictionary<NSString *, id> * _Nullable parameterValues,
		NSError * _Nullable * _Nullable error);

/// Optional commit hooks for a caller sharing a cache namespace with other
/// publishers.  `validate` runs while the shared publication lock is held,
/// before any marker/stable-map/receipt mutation; returning NO refuses the
/// commit with the previous publication unchanged.  `didCommit` runs under the
/// same lock after the publication commits, before the lock is released.  Both
/// blocks must stay short and must not perform source queries or acquire the
/// same publication lock recursively.
typedef BOOL (^MADPublicationCommitValidationBlock)(NSURL *cacheDirectory,
													NSString * _Nullable definitionFingerprint,
													NSError * _Nullable * _Nullable error);
typedef void (^MADPublicationCommitObserverBlock)(NSURL *cacheDirectory, NSString *rootGeneration);

/// Commits a staged engine refresh result through the shared publication
/// transaction: writes the staged map, acquires the shared lock for the
/// stable-map/receipt/marker commit and prune, rolls back the previous
/// publication on failure, and removes pending staged files.  Slow source
/// work has already happened before this call.
FOUNDATION_EXPORT BOOL MADPublicationCommitPendingResult(
		id<MADDocumentDataProtocol> document,
		MADDataResult *pendingResult,
		NSDictionary<NSNumber *, MADDataResult *> * _Nullable nodeResults,
		MADRefreshTelemetry * _Nullable telemetry,
		BOOL (^writeStableMap)(NSData *columnMapData, NSURL *stableURL, NSError * _Nullable * _Nullable error),
		void (^ _Nullable updateState)(MADDataResult *publishedResult, MADRefreshTelemetry * _Nullable publishedTelemetry),
		NSSet<NSString *> * _Nullable protectedIdentifiers,
		NSError * _Nullable * _Nullable error);

/// Same transaction with optional commit-time validation and post-commit
/// observation executed inside the shared publication lock.  The validator
/// receives the definition fingerprint computed for this result (nil for an
/// unpublished/session cache).
FOUNDATION_EXPORT BOOL MADPublicationCommitPendingResultWithHooks(
		id<MADDocumentDataProtocol> document,
		MADDataResult *pendingResult,
		NSDictionary<NSNumber *, MADDataResult *> * _Nullable nodeResults,
		MADRefreshTelemetry * _Nullable telemetry,
		BOOL (^writeStableMap)(NSData *columnMapData, NSURL *stableURL, NSError * _Nullable * _Nullable error),
		void (^ _Nullable updateState)(MADDataResult *publishedResult, MADRefreshTelemetry * _Nullable publishedTelemetry),
		NSSet<NSString *> * _Nullable protectedIdentifiers,
		MADPublicationCommitValidationBlock _Nullable validateCommit,
		MADPublicationCommitObserverBlock _Nullable didCommit,
		NSError * _Nullable * _Nullable error);

/// Structurally validates the receipt and the document's declaration digest.
/// For a parameterized document this does not verify the value fingerprint
/// (no values are supplied); use the parameter-aware variant for reads.
FOUNDATION_EXPORT MADPublicationReceiptState MADPublicationReadReceipt(
		id<MADDocumentDataProtocol> document,
		NSDictionary<NSString *, id> * _Nullable * _Nullable manifestOut,
		NSError * _Nullable * _Nullable error);

/// Reads, structurally validates and verifies the keyed value fingerprint
/// against `parameterValues` (validated against the document's declarations).
/// A parameterized document with missing values fails with the validator's
/// missing-parameter error; mismatched values fail E_GENERATION.
FOUNDATION_EXPORT MADPublicationReceiptState MADPublicationReadReceiptWithParameters(
		id<MADDocumentDataProtocol> document,
		NSDictionary<NSString *, id> * _Nullable parameterValues,
		NSDictionary<NSString *, id> * _Nullable * _Nullable manifestOut,
		NSError * _Nullable * _Nullable error);

FOUNDATION_EXPORT NSArray<NSString *> *MADPublicationManifestGenerationTokens(NSDictionary *manifest);
/// Verifies that `generation` belongs to `manifest`, its map/rows match the
/// retained digests, the document definition is unchanged and parameter
/// identity matches. Callers sharing a cache directory must hold
/// `MADPublicationWithLock` and a durable `MADPublicationPin` for the
/// generation across selection, verification, installation and reading.
FOUNDATION_EXPORT BOOL MADPublicationVerifyGeneration(NSDictionary * _Nullable manifest,
													   id<MADDocumentDataProtocol> document,
													   NSString *generation,
													   NSDictionary<NSString *, id> * _Nullable parameterValues,
													   NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT NSURL * _Nullable MADPublicationColumnMapURLForGeneration(NSDictionary *manifest,
																			 id<MADDocumentDataProtocol> document,
																			 NSString *generation);
FOUNDATION_EXPORT int64_t MADPublicationQueryIdentifierForGeneration(NSDictionary *manifest,
																	  NSString *generation);
/// Loads a retained generation map and installs it on the document without
/// refreshing or contacting sources. The caller must hold the shared
/// publication lock and a durable pin for `generation` across selection,
/// verification, installation and reading (the CLI, serve and render/export
/// paths do); installing an unpinned generation can race a concurrent prune.
FOUNDATION_EXPORT BOOL MADPublicationInstallGeneration(id<MADDocumentDataProtocol> document,
														NSDictionary *manifest,
														NSString *generation,
														NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT NSDate * _Nullable MADPublicationManifestPublishedAt(NSDictionary *manifest);

/// Canonical, length-prefixed SHA-256 fingerprint of the parts of a document
/// definition that determine which rows a refresh returns, their order,
/// grouping and source binding: selected query, databases and credentials,
/// custom SQL, tables, joins, predicates, groups, sort, query limit mode and the
/// typed runtime parameter bindings.  Selected display columns are omitted so a
/// projection-only edit keeps the same fingerprint.  Values are typed so two
/// bindings with identical display text never collide, and every field is
/// length-prefixed so delimiters inside SQL or text cannot collide.  Returns nil
/// when `document` is nil.
FOUNDATION_EXPORT NSString * _Nullable MADPublicationRowSemanticsFingerprint(id<MADDocumentDataProtocol> document,
																				  NSDictionary<NSString *, id> * _Nullable parameterValues);

/// Strict, deterministic parameter declaration digest and value fingerprint
/// helpers for the CLI app's 2-parameter identity record (documented contract).
FOUNDATION_EXPORT NSString * const MADPublicationParameterFingerprintScheme;
FOUNDATION_EXPORT NSString * const MADPublicationParameterFingerprintAlgorithm;

#pragma mark - Format marker

FOUNDATION_EXPORT BOOL MADPublicationWriteFormatMarker(id<MADDocumentDataProtocol> document,
													   NSString *state,
													   NSString * _Nullable previousFormat,
													   NSString * _Nullable previousStableSha256,
													   NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable MADPublicationReadFormatMarker(
		id<MADDocumentDataProtocol> document,
		BOOL * _Nullable exists,
		NSError * _Nullable * _Nullable error);
/// YES when the cache directory holds a retained modern generation map.  The
/// commit path supplies the exact pending map names produced by its own
/// transaction so its just-staged `.mdcache` is not mistaken for a foreign
/// retained generation; readers pass nil and count every non-stable map.
FOUNDATION_EXPORT BOOL MADPublicationCacheHasRetainedModernGeneration(id<MADDocumentDataProtocol> document);
FOUNDATION_EXPORT BOOL MADPublicationCacheHasRetainedModernGenerationIgnoring(id<MADDocumentDataProtocol> document,
																							  NSSet<NSString *> * _Nullable ignoredFileNames);

NS_ASSUME_NONNULL_END

#endif
