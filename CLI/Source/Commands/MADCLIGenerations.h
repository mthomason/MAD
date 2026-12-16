//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIGenerations.h
//  mad
//
//  The CLI's publication receipt: a non-secret manifest beside the document's
//  cache that names the generation a refresh published, its definition
//  fingerprint, its retained column map, and the same for every non-root node.
//  It makes `--generation` a real pin and lets a reopened document read a node
//  result offline (the engine's in-memory nodeResults do not survive a reopen).
//

#ifndef MAD_MADCLIGenerations_h
#define MAD_MADCLIGenerations_h

#import <Foundation/Foundation.h>
#import <MAD/MADDocumentDataProtocol.h>

NS_ASSUME_NONNULL_BEGIN

/// Holds the durable publication pins acquired for one CLI read/export.  Pins
/// are acquired while the shared publication lock is held (atomic selection +
/// pin) and removed when the command completes or the holder is released.
@interface MADCLIGenerationPins : NSObject

/// Pins `generation` in `cacheDirectory`.  `alreadyLocked` is YES when the
/// caller already holds the shared lock for that directory.  A non-UUID legacy
/// token cannot be pruned by generation ownership and is a no-op success.
- (BOOL)pinGeneration:(NSString *)generation
	 inCacheDirectory:(NSURL *)cacheDirectory
		alreadyLocked:(BOOL)alreadyLocked
				error:(NSError * _Nullable * _Nullable)error;

- (void)releaseAll;

@end

/// Write the receipt for the generation the document currently publishes.
/// A document with no current result cannot be receipted and fills `error`;
/// the caller rolls the publication back.  The write is atomic.
FOUNDATION_EXPORT BOOL MADCLIWriteGenerationManifest(id<MADDocumentDataProtocol> document,
													 NSString * _Nullable definitionFingerprint,
													 NSError * _Nullable * _Nullable error);

/// The same, with the effective typed runtime parameter values used for the
/// publication.  Only their keyed fingerprint is recorded (version-2 receipt).
FOUNDATION_EXPORT BOOL MADCLIWriteGenerationManifestWithParameters(
		id<MADDocumentDataProtocol> document,
		NSString * _Nullable definitionFingerprint,
		NSDictionary<NSString *, id> * _Nullable parameterValues,
		NSError * _Nullable * _Nullable error);

/// The column map at `url`, read through NSPropertyListSerialization.  The map
/// is written in the binary plist format, which GNUstep's
/// -dictionaryWithContentsOfURL: does not read.
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable MADCLIColumnMapAtURL(NSURL *url);

/// The manifest, or nil when none exists.  A malformed manifest fills `error`.
FOUNDATION_EXPORT NSDictionary * _Nullable
MADCLIReadGenerationManifest(id<MADDocumentDataProtocol> document,
							 NSError * _Nullable * _Nullable error);

/// Whether this document can retain and install generation maps.  The app's
/// MADocument cannot; the headless document on macOS, Linux and Windows can.
FOUNDATION_EXPORT BOOL MADCLIDocumentSupportsGenerationReceipts(id<MADDocumentDataProtocol> document);

typedef NS_ENUM(NSInteger, MADCLIReceiptState) {
	/// No receipt: a pre-receipt cache, including a release-era composed one with
	/// retained node maps.  Its root may be read as latest-only; pinned and node
	/// reads fail closed.
	MADCLIReceiptStateLegacy = 0,
	/// A receipt exists and passed schema, consistency and definition checks.
	MADCLIReceiptStateValid,
	/// A receipt or modern retained generation exists but is unusable.  The
	/// accompanying error says why; this state must never be read as legacy.
	MADCLIReceiptStateInvalid,
};

/// Reads and structurally validates the receipt.  A malformed, truncated,
/// unsupported, incomplete, or inconsistent receipt fills `error`; it is never
/// downgraded to a legacy cache.  A missing receipt is always the legacy state.
FOUNDATION_EXPORT MADCLIReceiptState MADCLIReadReceipt(id<MADDocumentDataProtocol> document,
													   NSDictionary * _Nullable * _Nullable manifest,
													   NSError * _Nullable * _Nullable error);

/// Reads, validates and verifies the receipt and its keyed parameter-value
/// fingerprint against the supplied typed values.  A parameterized document
/// with missing values fails with the validator's missing-parameter error;
/// mismatched values fail E_GENERATION.
FOUNDATION_EXPORT MADCLIReceiptState MADCLIReadReceiptWithParameters(
		id<MADDocumentDataProtocol> document,
		NSDictionary<NSString *, id> * _Nullable parameterValues,
		NSDictionary * _Nullable * _Nullable manifest,
		NSError * _Nullable * _Nullable error);

/// Every generation token the manifest knows: the root first, then nodes.
FOUNDATION_EXPORT NSArray<NSString *> *MADCLIManifestGenerationTokens(NSDictionary *manifest);

/// Verifies that `generation` is this document's reviewed publication: the
/// token matches, the definition hash still matches the file, and the retained
/// column map exists.  A mismatch is E_GENERATION; a changed definition is
/// E_STALE.
FOUNDATION_EXPORT BOOL MADCLIVerifyGeneration(NSDictionary *manifest,
											  id<MADDocumentDataProtocol> document,
											  NSString *generation,
											  NSError * _Nullable * _Nullable error);

FOUNDATION_EXPORT BOOL MADCLIVerifyGenerationWithParameters(
		NSDictionary *manifest,
		id<MADDocumentDataProtocol> document,
		NSString *generation,
		NSDictionary<NSString *, id> * _Nullable parameterValues,
		NSError * _Nullable * _Nullable error);

/// The retained column map for a generation (root or node), or nil.
FOUNDATION_EXPORT NSURL * _Nullable
MADCLIColumnMapURLForGeneration(NSDictionary *manifest,
								id<MADDocumentDataProtocol> document,
								NSString *generation);

/// The query identifier a node generation belongs to, or 0 for the root.
FOUNDATION_EXPORT int64_t MADCLIQueryIdentifierForGeneration(NSDictionary *manifest,
															 NSString *generation);

/// Loads a pinned generation and installs it on the document.  The caller may
/// then export it or read its rows.  Does not connect to a source.
FOUNDATION_EXPORT BOOL MADCLIInstallGeneration(id<MADDocumentDataProtocol> document,
											   NSDictionary *manifest,
											   NSString *generation,
											   NSError * _Nullable * _Nullable error);

/// The manifest's publication time as an NSDate, or nil.
FOUNDATION_EXPORT NSDate * _Nullable MADCLIManifestPublishedAt(NSDictionary *manifest);

/// The definition fingerprint of a document file, lowercase hex SHA-256.
FOUNDATION_EXPORT NSString * _Nullable MADCLIDocumentFingerprint(NSURL *documentURL,
																 NSError * _Nullable * _Nullable error);

/// The lowercase hex SHA-256 of a file's bytes, or nil when it cannot be read.
FOUNDATION_EXPORT NSString * _Nullable MADCLIFileSHA256(NSURL *fileURL);

/// Flushes a publication file (or its containing directory when `directory` is
/// YES) to durable storage.  Used to order staged rows/maps before the receipt.
FOUNDATION_EXPORT BOOL MADCLISyncPublicationPath(NSString *path, BOOL directory);
FOUNDATION_EXPORT BOOL MADCLISyncPublicationParentDirectory(NSString *path);

/// Writes the cache's durable publication-format marker.  `state` is
/// "pending" or "committed".  Pending names the format the transition started
/// from (legacy, modern or none) and the stable map it started from, so an
/// interrupted upgrade can still roll back to a readable legacy publication
/// while an interrupted modern publication fails closed.  The write is atomic
/// and flushed before it answers YES.
FOUNDATION_EXPORT BOOL MADCLIWritePublicationFormatMarker(id<MADDocumentDataProtocol> document,
														   NSString *state,
														   NSString * _Nullable previousFormat,
														   NSString * _Nullable previousStableSha256,
														   NSError * _Nullable * _Nullable error);

/// Reads and strictly validates the marker.  `exists` answers whether the file
/// is present; a malformed marker answers nil with `error` and `exists` YES.
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable
MADCLIReadPublicationFormatMarker(id<MADDocumentDataProtocol> document,
								  BOOL *exists,
								  NSError * _Nullable * _Nullable error);

/// YES when the cache directory holds a retained generation map, which only a
/// modern publication writes.  It is the fallback evidence for a cache that
/// was published before the marker existed.
FOUNDATION_EXPORT BOOL MADCLICacheHasRetainedModernGeneration(id<MADDocumentDataProtocol> document);

NS_ASSUME_NONNULL_END

#endif
