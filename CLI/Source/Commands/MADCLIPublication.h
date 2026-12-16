//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

#ifndef MAD_MADCLIPublication_h
#define MAD_MADCLIPublication_h

#import <Foundation/Foundation.h>
#import <MAD/MADDocumentDataProtocol.h>

NS_ASSUME_NONNULL_BEGIN

/// The generation whose receipt failed after the engine had written it.  The
/// error's userInfo states whether the previous publication was restored.
FOUNDATION_EXPORT NSString * const MADCLIPublicationCommittedGenerationErrorKey;
FOUNDATION_EXPORT NSString * const MADCLIPublicationPreviousGenerationErrorKey;
FOUNDATION_EXPORT NSString * const MADCLIPublicationRollbackFailedErrorKey;

/// Refuses an export destination that is the input document, a hard link to it,
/// or a path whose parent cannot accept a file.  This runs before a live refresh
/// so a destination failure cannot leave a newly committed generation behind.
FOUNDATION_EXPORT BOOL MADCLIPreflightExportDestination(NSURL * _Nullable outURL,
														NSURL * _Nullable documentURL,
														NSError * _Nullable * _Nullable error);

/// YES when both paths name the same file: the same inode on POSIX, or the same
/// volume and file index on Windows.  A hard link or symbolic link to the
/// document is the document for save-conflict and overwrite purposes.
FOUNDATION_EXPORT BOOL MADCLIPathIsSameFile(NSString *left, NSString *right);

typedef NS_ENUM(NSInteger, MADCLIRefreshPublication) {
	/// Publish the result as the document's named generation.
	MADCLIRefreshPublicationPublish = 0,
	/// Keep the result in the caller's session cache.  Nothing is written to the
	/// document's shared publication: a working definition or a session-only
	/// endpoint is not the saved definition, and a preview must not replace the
	/// generation an independent reader sees.
	MADCLIRefreshPublicationSession = 1,
};

/// Runs a refresh as one publication transaction in `mode`:
///
/// 1. takes the document's publication lock (publish only);
/// 2. snapshots the stable column map and receipt (publish only);
/// 3. runs `refreshBlock` (the engine stages rows and only commits on success);
/// 4. writes and verifies the generation receipt (publish only);
/// 5. if the receipt cannot be committed, restores the previous stable map and
///    receipt and removes the uncommitted generation files (publish only).
///
/// A YES answer in publish mode means the receipt and the rows it names are both
/// present and consistent.  A NO answer preserves the previous publication when
/// rollback succeeds; if rollback itself fails, the error carries the committed
/// generation and the rollback failure.  Session mode answers whatever the
/// engine's own refresh answered and leaves the shared publication untouched.
FOUNDATION_EXPORT BOOL MADCLIRefreshWithReceipt(id<MADDocumentDataProtocol> document,
											   MADCLIRefreshPublication mode,
											   BOOL (^refreshBlock)(NSError * _Nullable * _Nullable error),
											   NSError * _Nullable * _Nullable error);

/// Publishes the result already installed on `document` through the same
/// snapshot, receipt and format-marker transaction as a refresh, without
/// running the refresh block or reading a source.  `document` must point at
/// the shared cache (a nil session cache) and its currentResult/nodeResults
/// must name the staged rows; the receipt's maps are copied into the shared
/// cache.  Used to promote a complete session preview after an explicit save.
FOUNDATION_EXPORT BOOL MADCLIPublishExistingResultWithReceipt(id<MADDocumentDataProtocol> document,
															 NSString * _Nullable definitionFingerprint,
															 NSError * _Nullable * _Nullable error);

/// The same promotion with the effective runtime parameter values used for the
/// complete preview; only their keyed fingerprint is written to a version-2
/// receipt.  Promotion verifies the supplied definition fingerprint matches
/// the saved document before any shared-cache file is committed.
FOUNDATION_EXPORT BOOL MADCLIPublishExistingResultWithReceiptWithParameters(
		id<MADDocumentDataProtocol> document,
		NSString * _Nullable definitionFingerprint,
		NSDictionary<NSString *, id> * _Nullable parameterValues,
		NSError * _Nullable * _Nullable error);

/// Creates a private session cache directory and installs it on `document`.
/// The caller owns the returned directory and removes it when the session ends.
FOUNDATION_EXPORT NSURL * _Nullable MADCLICreateSessionCache(id<MADDocumentDataProtocol> document,
															 NSError * _Nullable * _Nullable error);

/// Removes a directory created by MADCLICreateSessionCache.
FOUNDATION_EXPORT BOOL MADCLIRemoveSessionCache(NSURL * _Nullable directory);

NS_ASSUME_NONNULL_END

#endif
