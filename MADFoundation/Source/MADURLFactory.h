//
//  MADURLFactory.h
//  MADFileManager
//
//  Created by Michael Thomason on 5/31/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  The one authoritative policy for MAD-managed locations.  Location methods
//  are pure calculations: they never create, tighten, prepare or delete a file
//  or directory.  Callers prepare or validate a managed location through
//  MADPrivateStorage (or own it through MADTemporaryWorkspace) before any read
//  or write, and fail closed when that preparation fails.  The explicit
//  reservation helpers below publish empty files by private staging and
//  exclusive no-replace move (never replacing an existing object); callers
//  that write content use MADFileReservation so writes and failure cleanup
//  stay on the owned staging object rather than a destination pathname.
//  Filename suggestions stay advisory.
//

#ifndef MADDesigner_MADFoundation_MADURL_h
#define MADDesigner_MADFoundation_MADURL_h

#import <Foundation/NSURL.h>
#import <Foundation/NSData.h>
#import <Foundation/NSError.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const MADURLFactoryErrorDomain;

typedef NS_ENUM(NSInteger, MADURLFactoryErrorCode) {
	MADURLFactoryErrorInvalidPath = 1,
	MADURLFactoryErrorReservationFailed,
	MADURLFactoryErrorTooManyCollisions,
	MADURLFactoryErrorAlreadyExists,
};

@interface MADURLFactory : NSObject

+ (NSURL *)newURLLocalDocumentWithName:(NSString *)name
							 extention:(NSString *)extention
							 fileGroup:(NSString *)fileGroup;

/// The derived result-cache namespace for a filename identity (a stable key the
/// caller supplies; the document store passes its canonical document key).
+ (nullable NSURL *)newURLCacheFilesDirectoryForFilename:(NSString *)filename;

/// The thumbnail location for a document: keyed by a stable full-document path
/// digest (case preserved), never by basename alone.  Retina suffix follows
/// the current screen.  Pure: the caller prepares the leaf directory and fails
/// safely when it cannot.
+ (nullable NSURL *)newURLThumbnailForURL:(NSURL *)madUrl;

/// A filename suggestion for a copy of `originalURL`: the name itself, then
/// " name 1", " name 2", ...  The suggestion is not reserved; use
/// +reserveUniqueFileURLForDesiredURL:error: or
/// +reserveUniqueDirectoryURLForDesiredURL:error: where an operation creates.
+ (nullable NSURL *)newURLWithUniqueFilenameForURL:(NSURL *)originalURL;

/// Atomically publishes an empty file at the first free " name N" path using
/// private staging and exclusive no-replace publication.  A sibling or
/// sentinel with any candidate name is never overwritten.  This is an
/// empty-file creation helper, not a writable reservation lease; callers that
/// write content must use MADFileReservation below so writes, truncation and
/// failure cleanup operate on the owned staging handle rather than a pathname.
+ (nullable NSURL *)reserveUniqueFileURLForDesiredURL:(NSURL *)desiredURL
												error:(NSError * _Nullable __autoreleasing * _Nullable)error;
/// Atomically publishes an empty file at exactly `desiredURL` using private
/// staging and exclusive no-replace publication.  Unlike the unique-name
/// helper it never chooses a suffixed name: an existing file, symlink or
/// directory is refused with MADURLFactoryErrorAlreadyExists and left
/// untouched.  This is not a writable reservation lease; see
/// MADFileReservation for content creation.
+ (nullable NSURL *)reserveFileURLForDesiredURL:(NSURL *)desiredURL
										  error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Atomically reserves a unique directory path by creating it exclusively with
/// owner-private permissions, using the same numbering.
+ (nullable NSURL *)reserveUniqueDirectoryURLForDesiredURL:(NSURL *)desiredURL
													 error:(NSError * _Nullable __autoreleasing * _Nullable)error;

+ (NSURL *)newURLForLocalDirectoryForGroupIdentifier:(NSString *)groupIdentifier
									   pathComponent:(NSString *)pathComponent
								 alternativeSelector:(SEL)alternativeSelector;

+ (NSURL *)newURLForURLSelector:(SEL)selector;
+ (NSURL *)newURLForLocalCacheDirectoryForGroupIdentifier:(NSString *)groupIdentifier
													handle:(NSString *)handle;
+ (NSURL *)newURLForLocalDocumentsDirectory;
+ (NSURL *)newURLLocalTemporaryDirectory;
+ (nullable NSURL *)newURLForLocalCacheDirectory;
+ (NSURL *)newURLForLocalDataDirectory;
+ (NSURL *)newURLForLocalApplicationSupportDirectory;

+ (NSURL *)newURLLocalDocumentsDirectoryForGroupIdentifier:(NSString *)groupIdentifier;

+ (NSURL *)newURLForLocalDataDirectoryForGroupIdentifier:(NSString *)groupIdentifier;
+ (NSURL *)newURLForLocalCacheDirectoryForGroupIdentifier:(NSString *)groupIdentifier;
+ (NSURL *)newURLLocalApplicationSupportDirectoryForGroupID:(NSString *)groupIdentifier;
+ (nullable NSURL *)newURLForLocalCacheDirectoryNamed:(NSString *)handle;
+ (NSURL *)newURLApplicationSupportFile:(NSString *)filename
							  extension:(NSString *)extension;
/// The application-support base for a group identifier: the app-group
/// container on iOS when available, otherwise the platform per-user
/// application-support directory (never the app-group fallback path when the
/// entitlement is absent).
+ (NSURL *)newURLForApplicationSupportBaseDirectoryForGroupIdentifier:(NSString *)groupIdentifier;

/// YES when `path` is the platform temporary root or lies inside it.  This is
/// the single temporary-root predicate used by the result-cache storage
/// policy; the legacy ~/tmp location is not included.
+ (BOOL)isPathUnderTemporaryRoot:(NSString *)path;

#pragma mark - Purpose-specific locations and naming policy

// Every MAD-owned runtime location is derived here from a semantic purpose and
// caller-supplied identifiers.  Each method is a pure calculation: it never
// creates, prepares or removes anything, and the returned path is a logical
// path (no Windows extended-length spelling).  Operation owners keep
// validation, exclusive creation, privacy, publication and cleanup.
//
//  Purpose                         Root      Name
//  ---------------------------------------------------------------------------
//  temporary directory             temp      mad-<purpose>-<identifier>
//  temporary file                  temp      mad-<purpose>-<identifier>.<ext>
//  document session cache          temp      mad-session-<identifier>
//  verified result snapshot dir    temp      mad-verified-<identifier>
//  verified TLS trust bundle dir   temp      mad-verified-ca-<identifier>
//  staging sibling (see enum)      dest dir  hidden prefix/suffix per purpose
//  export staging sibling          dest dir  .mad-export-<pid>-<token>-<id>.part
//  archive staging (extract/body)  parent    .mex-<id> / .madb-<id> / .mads-<id>
//  private-storage atomic staging  dest dir  .mad-private-<id>.tmp
//  publication manifest            cache     generation.json
//  publication format marker       cache     publication-format.json
//  publication lock                cache     .publication.lock
//  publication parameter key       cache     .publication-param.key
//  publication stage lease         cache     .mad-stage-<generation>
//  publication pin marker          cache     .mad-serve-pin-<gen>-<pid>-<owner>
//  publication stable staging      cache     .mad-stable-<gen>-<id>.tmp
//  result row database             cache     <generation>.maddb
//  result column map               cache     <generation>.mdcache
//  result telemetry sidecar        cache     <generation>.telemetry.json
//  result SQLite sidecars          cache     <generation>.maddb-{journal,wal,shm}
//  credential index                config    credentials-v2/index.json
//  credential index staging/lock   config    .<index name>.<id>.tmp / .lock
//  recovery root                   state     platform recovery location
//  recovery session files          session   session.json, owner.json, ...
//  layout cache scratch/shared     cache     <id><side><size>[_<gen>]

/// The default local recovery root (MAD_RECOVERY_DIR override first, then the
/// platform per-user recovery location).  Discovery of a legacy Windows
/// %LOCALAPPDATA% tree stays available through
/// +newURLForLegacyLocalRecoveryDirectory.
+ (NSURL *)newURLForLocalRecoveryDirectory;
+ (nullable NSURL *)newURLForLegacyLocalRecoveryDirectory;
/// Fixed recovery session leaf names (sessions own their lifetime).
+ (NSString *)recoverySessionMetadataFileName;
+ (NSString *)recoveryOwnerFileName;
+ (NSString *)recoveryOwnerLockFileName;
+ (NSString *)recoveryDiscardMarkerFileName;
+ (NSString *)recoveryCheckpointFileNameWithSequence:(NSUInteger)sequence;
+ (NSString *)recoveryRevisionFileNameWithSequence:(NSUInteger)sequence;
+ (NSString *)recoveryCheckpointStagingFileNameWithIdentifier:(NSString *)identifier;
/// System and user containers that are never treated as a MAD-managed result
/// namespace leaf (used by MADPrivateStorage's protection check).
+ (NSArray<NSString *> *)protectedSystemContainerPaths;

/// The credential service-map index file for `clientName` and its fixed leaf
/// directory/file names.  The caller validates `clientName` and owns creation
/// and privacy.
+ (nullable NSURL *)newURLForCredentialIndexFileForClientName:(NSString *)clientName;
+ (NSString *)credentialIndexDirectoryName;
+ (NSString *)credentialIndexFileName;
+ (nullable NSURL *)newURLForCredentialIndexStagingFileBesideIndexURL:(NSURL *)indexURL
														   identifier:(NSString *)identifier;
+ (nullable NSURL *)newURLForCredentialIndexLockFileBesideIndexURL:(NSURL *)indexURL;
/// The systemd CREDENTIALS_DIRECTORY root when set to an absolute path; this
/// is an externally supplied system location, not a MAD-managed root.  The raw
/// spelling is exposed so the provider can report unset versus non-absolute.
+ (nullable NSURL *)newURLForSystemCredentialDirectory;
+ (nullable NSString *)systemCredentialDirectoryPath;
/// The service-map secret file name derived from a source logical name
/// (mad-<sanitized>-v1).
+ (NSString *)credentialSecretFileNameForSourceName:(NSString *)sourceName;

/// Temporary item naming.  The purpose is sanitized with the same rules
/// MADTemporaryWorkspace has always used (lowercase letters, digits, hyphens,
/// 24 characters, "workspace" when empty).
+ (NSString *)sanitizedTemporaryPurpose:(NSString *)purpose;
+ (nullable NSURL *)newURLForTemporaryDirectoryWithPurpose:(NSString *)purpose
												identifier:(NSString *)identifier;
+ (nullable NSURL *)newURLForTemporaryFileWithPurpose:(NSString *)purpose
										   identifier:(NSString *)identifier
										pathExtension:(nullable NSString *)pathExtension;
+ (nullable NSURL *)newURLForSessionCacheDirectoryWithIdentifier:(NSString *)identifier;
/// The single shared preview PDF in the temporary root (the deterministic
/// document-interaction/activity preview location).
+ (nullable NSURL *)newURLForPDFPreviewFile;
/// The Mac app's cache subdirectory inside a document's cache namespace (the
/// documented app-owned `mac-designer` directory).
+ (NSString *)macDesignerCacheSubdirectoryName;
/// YES when `directoryURL` is a temporary session cache (mad-session-* or the
/// Mac Designer mad-mac-designer-* form) under the platform temporary root.
+ (BOOL)isTemporarySessionCacheDirectoryURL:(NSURL *)directoryURL;
+ (nullable NSURL *)newURLForVerifiedSnapshotDirectoryWithIdentifier:(NSString *)identifier;
+ (nullable NSURL *)newURLForVerifiedTrustBundleDirectoryWithIdentifier:(NSString *)identifier;
+ (NSString *)verifiedTrustBundleFileName;
+ (BOOL)isVerifiedTrustBundleDirectoryURL:(NSURL *)directoryURL;
+ (NSString *)temporaryWorkspaceDatabaseFileName;

/// Sibling staging names derive from the destination URL, a semantic purpose
/// and a caller-supplied collision token.  The name is always in the same
/// directory as the destination so publication stays an atomic same-volume
/// rename; the caller creates it exclusively and retries with a new token.
typedef NS_ENUM(NSInteger, MADStagingSiblingPurpose) {
	MADStagingSiblingPurposeDocumentBuild = 1,   // .mad-build-<id>.mad
	MADStagingSiblingPurposeDocumentApply,       // .mad-apply-<id>.mad
	MADStagingSiblingPurposeDocumentCreate,      // .mad-create-<id>.mad
	MADStagingSiblingPurposeDocumentLayout,      // .mad-layout-<id>.mad
	MADStagingSiblingPurposeDocumentSources,     // .mad-sources-<id>.mad
	MADStagingSiblingPurposeDocumentCompose,     // .mad-compose-<id>.mad
	MADStagingSiblingPurposeDocumentRun,         // .mad-run-<id>.part
	MADStagingSiblingPurposeExportProbe,         // .mad-export-probe-<id>
	MADStagingSiblingPurposePDFExport,           // .mad-pdf-<id>.part
	MADStagingSiblingPurposeAtomicWrite,         // .mad-write-<id>.tmp
};
+ (nullable NSURL *)newStagingSiblingURLBesideURL:(NSURL *)destinationURL
										  purpose:(MADStagingSiblingPurpose)purpose
									   identifier:(NSString *)identifier;

/// Archive staging sibling names in a parent directory (the archive manager
/// chooses the collision token).
+ (nullable NSURL *)newArchiveExtractionStagingURLInDirectory:(NSURL *)directory
												   identifier:(NSString *)identifier;
+ (nullable NSURL *)newArchiveBodyStagingURLInDirectory:(NSURL *)directory
											 identifier:(NSString *)identifier;
+ (nullable NSURL *)newArchiveOutputStagingURLInDirectory:(NSURL *)directory
											   identifier:(NSString *)identifier;
+ (nullable NSURL *)newArchiveBackupStagingURLInDirectory:(NSURL *)directory
											   identifier:(NSString *)identifier;
+ (NSString *)archiveRequirementsFileName;

/// Publication and export staging conventions.
/// Owned staging object beside a destination for MADFileReservation:
/// `.mad-file-stage-<identifier>.tmp`.  The reservation creates it exclusively.
+ (NSString *)fileReservationStagingFileNameWithIdentifier:(NSString *)identifier;
+ (NSString *)privateStorageStagingFileNameWithIdentifier:(NSString *)identifier;
+ (NSString *)privateStorageStagingFilePrefix;
+ (NSString *)publicationStableStagingPrefix;
+ (NSString *)publicationPromotePrefix;
+ (NSArray<NSString *> *)managedArtifactFileNameSuffixes;
/// Compact export staging sibling: .mad-export-<pid>-<token8>-<id16>.part.
+ (NSString *)exportStagingFileNameWithIdentifier:(NSString *)identifier
								processIdentifier:(long long)processIdentifier
								 processStartToken:(NSString *)processStartToken;
+ (NSString *)exportStagingFileNamePrefix;
+ (NSString *)exportStagingFileNameSuffix;
/// Parses the compact export staging form and the historical
/// .mad-export-<uuid>-<pid>-<token16>.part form.  Returns NO for names that do
/// not belong to the export staging convention (including unrelated
/// .mad-export-*.part sentinels).
+ (BOOL)parseExportStagingFileName:(NSString *)name
				 processIdentifier:(long long * _Nullable)processIdentifier
				 processStartToken:(NSString * _Nullable * _Nullable)processStartToken;

/// Publication result/cache file names.
+ (NSString *)publicationManifestFileName;
+ (NSString *)publicationFormatFileName;
+ (NSString *)publicationLockFileName;
+ (NSString *)publicationParameterKeyFileName;
+ (NSString *)publicationStageLeaseFileNameWithGeneration:(NSString *)generation;
+ (NSString *)publicationStageLeasePrefix;
+ (NSString *)publicationPinFileNameWithGeneration:(NSString *)generation
								 processIdentifier:(long long)processIdentifier
											 owner:(NSString *)owner;
+ (NSString *)publicationPinPrefix;
+ (NSString *)publicationStableStagingFileNameWithGeneration:(NSString *)generation
												  identifier:(NSString *)identifier;
+ (NSString *)publicationReceiptStagingFileNameWithPublicationIdentifier:(NSString *)publicationIdentifier
													   processIdentifier:(long long)processIdentifier;
+ (NSString *)publicationReceiptStagingPrefix;
+ (NSString *)composerScratchRowFileNameWithIdentifier:(NSString *)identifier;
+ (NSString *)resultRowFileNameWithGeneration:(NSString *)generation;
+ (NSString *)resultColumnMapFileNameWithGeneration:(NSString *)generation;
+ (NSString *)resultTelemetryFileNameWithGeneration:(NSString *)generation;
+ (NSArray<NSString *> *)resultDatabaseSidecarFileNamesWithGeneration:(NSString *)generation;

/// Formatter layout-cache file name.  `side` is the cache kind ("ih" index or
/// "lh" layout); `sizeText` is the page-size text; `generation` is nil for a
/// per-operation scratch cache and the published generation for the shared
/// document cache.  The caller appends the versioned `_v2_<digest>.madac`
/// namespace through the array-caching owner.
+ (NSString *)layoutCacheFileNameWithIdentifier:(NSUInteger)layoutIdentifier
										   side:(NSString *)side
									   sizeText:(NSString *)sizeText
									 generation:(nullable NSString *)generation;
/// The versioned layout-cache database name (`<base>_v2_<digest>.madac`).
+ (NSString *)layoutCacheVersionedFileNameWithBaseIdentifier:(NSString *)baseIdentifier
											  identityDigest:(NSString *)digest;
+ (NSString *)layoutCacheLegacyFileNameWithBaseIdentifier:(NSString *)baseIdentifier;
/// The SQLite sidecar suffixes (-journal, -wal, -shm) used by MAD databases.
+ (NSArray<NSString *> *)sqliteSidecarSuffixes;

/// Internal working-copy and document format member names.  These are
/// serialized-format contracts; centralizing them keeps the inventory in one
/// place without changing any bytes.
+ (NSString *)workingCopyDirectoryName;
+ (NSString *)headlessDocumentDirectoryName;
+ (NSString *)cliDocumentDirectoryName;
+ (NSString *)storeContentDirectoryName;
+ (NSString *)portableStoreFileName;
+ (NSString *)documentMetadataFileName;
+ (NSString *)cliLegacyStoreFileName;
+ (NSString *)additionalContentDirectoryName;

/// The canonical identity path for a document URL (used for its derived cache
/// namespace and publication lock): on Windows the resolved long path with
/// forward slashes normalized to backslashes and case folded; on POSIX the
/// resolved path with the existing case-insensitive-volume folding.  Pure.
+ (NSString *)canonicalIdentityPathForDocumentURL:(NSURL *)documentURL;

@end

/// Owned private staging reservation for creating a new file without ever
/// exposing a writable destination pathname.  Content is written or copied
/// through the reservation's retained platform handle into a private sibling
/// staging file; publication is an atomic exclusive no-replace move to the
/// exact or uniquely numbered destination.  An existing destination (or a
/// replacement created while the reservation is being filled) is never
/// modified or deleted, and cancellation removes only this reservation's own
/// staging object.  Source-to-destination duplication opens the source first,
/// rejects a missing or non-regular source without creating a destination, and
/// copies from the retained source handle.
@interface MADFileReservation : NSObject

/// Exact-name reservation: publication succeeds only if no object exists at
/// `desiredURL`, otherwise it fails with MADURLFactoryErrorAlreadyExists.
+ (nullable instancetype)reservationForExactFileURL:(NSURL *)desiredURL
											   error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Unique-name reservation using the " name N" numbering.  If `excludedURL` is
/// supplied, its pathname is never chosen as the destination (used for
/// duplication/paste so a removed source pathname is not recreated as the
/// destination).
+ (nullable instancetype)reservationForUniqueFileURL:(NSURL *)desiredURL
										 excludingURL:(nullable NSURL *)excludedURL
											   error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Opens `sourceURL` first (a missing or non-regular source fails without
/// creating any destination), creates a unique reservation beside it, copies
/// the source bytes and file metadata through the retained handles, and
/// returns a reservation ready to publish with a unique destination that never
/// reuses the source pathname.
+ (nullable instancetype)reservationForDuplicateOfURL:(NSURL *)sourceURL
												 error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Writes or truncates the staging object through its retained handle.  Only
/// this reservation's staging object is affected, never any replacement
/// destination pathname.
- (BOOL)writeData:(NSData *)data error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Applies the hidden-file-extension attribute to this reservation's owned
/// staging object before publication, so no destination pathname is modified
/// after publication.  Best-effort file metadata: returns NO and fills `error`
/// when the supported platform cannot apply the attribute.
- (BOOL)setFileExtensionHiddenWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Publishes the completed staging object at the reserved exact or unique
/// destination using an exclusive no-replace operation.  Returns the final
/// URL on success.  Any failure cancels the reservation (removing only its own
/// staging object) and leaves existing destinations/replacements untouched.
/// After success the reservation is finished and later cancel calls are no-ops.
- (nullable NSURL *)publishWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Releases the retained handle and removes only this reservation's own
/// staging object.  A replaced or otherwise different object at the staging
/// path is never deleted.  Safe to call repeatedly and after publication.
- (void)cancel;

@end

NS_ASSUME_NONNULL_END

#endif
