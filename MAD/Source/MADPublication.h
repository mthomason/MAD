//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADPublication.h
//  MAD
//
//  The shared publication locking, generation ownership, durable pin and
//  staging-lease contract used by the CLI, `mad serve` and direct engine
//  clients sharing a document's derived cache directory.
//
//  The lock is an advisory OS lock (<cacheDir>/.publication.lock): POSIX
//  flock(2) on an O_CLOEXEC descriptor, or LockFileEx on a non-inheritable
//  Windows handle.  It is never unlinked.  Every critical section is bounded
//  and cancellable; slow source fetches, execution, materialization, export
//  serialization and promotion staging copies stay outside it.
//
//  A durable pin marker keeps an actively read generation alive beyond the
//  one-publication grace while its owner is alive.  Markers are versioned and
//  record the owner's PID plus process-start and boot identities so a reused
//  PID does not protect stale data.  The marker file name keeps the legacy
//  `.mad-serve-pin-<generation>-<pid>[-<owner>]` shape so older builds still
//  recognise it and migration can honour their markers.
//
//  A staging lease marks a generation a publisher is still writing so a
//  concurrent prune cannot delete in-progress staged rows or maps.
//

#ifndef MAD_MADPublication_h
#define MAD_MADPublication_h

#import <Foundation/Foundation.h>

@class MADFileSystemOwnedFile;

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const MADPublicationErrorDomain;

typedef NS_ENUM(NSInteger, MADPublicationErrorCode) {
	MADPublicationErrorLockUnavailable = 1,
	MADPublicationErrorLockTimeout,
	MADPublicationErrorLockCancelled,
	MADPublicationErrorInvalidMarker,
	MADPublicationErrorStagingFailed,
};

/// The default bounded lock wait (seconds).  `MAD_PUBLICATION_LOCK_TIMEOUT_SECONDS`
/// may override it for unattended deployments and tests.
FOUNDATION_EXPORT NSTimeInterval MADPublicationDefaultLockTimeout(void);

/// YES for a private per-process preview session cache created under the
/// system temporary directory (`mad-session-*` / `mad-mac-designer-*`).  Those
/// caches are unpublished and stay lockless and owner-private.
FOUNDATION_EXPORT BOOL MADPublicationDirectoryIsUnpublished(NSURL * _Nullable cacheDirectory);

/// YES when `token` is a canonical UUID generation token (36 characters with
/// hex digits at the UUID positions, either letter case).
FOUNDATION_EXPORT BOOL MADPublicationTokenIsUUID(NSString * _Nullable token);

#pragma mark - Lock

/// One held publication lock.  Prefer +withCacheDirectory:... which handles
/// reentrancy on the same thread and always releases on every return path.
@interface MADPublicationLock : NSObject

/// Acquires the lock for `cacheDirectory` and returns the held lock, or nil
/// with a bounded-wait/cancellation error.  `timeout` < 0 uses the default;
/// 0 makes one non-blocking attempt.  `cancellation` is polled while waiting.
+ (nullable instancetype)lockForCacheDirectory:(NSURL *)cacheDirectory
									   timeout:(NSTimeInterval)timeout
								  cancellation:(nullable BOOL (^)(void))cancellation
										 error:(NSError * _Nullable * _Nullable)error;

- (void)unlock;

@end

/// Runs `block` while holding the shared publication lock for `cacheDirectory`.
/// Nested calls on the same thread for the same directory reuse the held lock
/// (the nested caller must still only do critical-section work).  Unpublished
/// session directories run the block without creating a lock file.
FOUNDATION_EXPORT BOOL MADPublicationWithLock(NSURL * _Nullable cacheDirectory,
											  NSTimeInterval timeout,
											  NSError * _Nullable * _Nullable error,
											  BOOL (^block)(NSError * _Nullable * _Nullable error));

/// Fills `buffer` from the platform CSPRNG.  Returns NO when no secure source
/// is available; callers must fail closed rather than write a weak key.
FOUNDATION_EXPORT BOOL MADPublicationSecureRandomBytes(uint8_t *buffer, size_t length);

#pragma mark - Process identity

FOUNDATION_EXPORT long long MADPublicationCurrentProcessIdentifier(void);
FOUNDATION_EXPORT NSString *MADPublicationOwnerToken(void);
FOUNDATION_EXPORT NSString *MADPublicationCurrentProcessStartIdentity(void);
FOUNDATION_EXPORT NSString *MADPublicationCurrentBootIdentity(void);

/// Whether the process recorded by a marker is still that same live process.
/// A legacy marker with an empty start/boot identity is checked by PID only
/// (migration compatibility); a new marker rejects a reused PID or a changed
/// boot.  When the live process exists but its start identity cannot be read
/// (permission boundary), the answer is conservative: alive.
FOUNDATION_EXPORT BOOL MADPublicationRecordedProcessIsAlive(long long pid,
															NSString * _Nullable processStart,
															NSString * _Nullable bootIdentity);

#pragma mark - Durable pins

@interface MADPublicationPin : NSObject

@property (readonly, nonatomic, copy) NSString *generation;
@property (readonly, nonatomic, copy) NSString *cacheDirectoryPath;
@property (readonly, nonatomic, copy) NSString *ownerToken;
@property (readonly, nonatomic, copy, nullable) NSString *markerPath;

/// Acquires a durable pin for `generation` in `cacheDirectory`.  When
/// `alreadyLocked` is YES the caller already holds the shared lock for that
/// directory (the atomic selection+pin contract); otherwise this acquires the
/// lock itself.  Writes a versioned marker atomically and protects the
/// generation in-process until -releasePin.
+ (nullable instancetype)pinGeneration:(NSString *)generation
					  inCacheDirectory:(NSURL *)cacheDirectory
						 alreadyLocked:(BOOL)alreadyLocked
								 error:(NSError * _Nullable * _Nullable)error;

/// Removes this pin's marker and balances the in-process protection.  Safe to
/// call more than once and from -dealloc.
- (void)releasePin;

@end

#pragma mark - Staging leases

/// Marks `generation` as actively staged by this process.  Must be called
/// before the staged row/map file is created.  Prune protects an active lease
/// and reclaims a dead owner's lease and files.
FOUNDATION_EXPORT BOOL MADPublicationBeginStaging(NSURL *cacheDirectory,
												  NSString *generation,
												  NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT void MADPublicationEndStaging(NSURL *cacheDirectory, NSString *generation);

#pragma mark - Prune

/// Removes unreferenced generated files from `cacheDirectory` while holding
/// the shared publication lock.  Protects the stable map/row, the manifest
/// generations (current and previous), the previous stable snapshot, durable
/// pins of live owners, active staging leases, in-process pins and explicit
/// `protectedIdentifiers`.  Foreign files and directories (including
/// `mac-designer`) are untouched.  Deletion is ordered map-first and is
/// idempotent; a failed unlink (for example a Windows open handle) leaves the
/// file for the next prune.  Cleanup never changes a publication outcome.
FOUNDATION_EXPORT void MADPublicationPruneCache(NSURL *cacheDirectory,
												NSSet<NSString *> * _Nullable protectedIdentifiers,
												NSData * _Nullable previousManifestData,
												NSDictionary * _Nullable currentManifest,
												NSURL * _Nullable stableURL,
												NSData * _Nullable previousStableSnapshot,
												BOOL legacyNumericTokens);

#pragma mark - Sync helpers

/// Flushes a regular file (or, with `directory` YES, a directory) so staged
/// rows, maps, receipts and rename parents are durable before a commit point.
FOUNDATION_EXPORT BOOL MADPublicationSyncPath(NSString *path, BOOL directory);
FOUNDATION_EXPORT BOOL MADPublicationSyncParentDirectory(NSString *path);

#pragma mark - Export staging ownership

/// A uniquely named sibling staging file for an export destination directory,
/// with this process's identity encoded in the name.  Format:
/// `.mad-export-<uuid>-<pid>-<startToken>.part` (legacy `.mad-export-<uuid>.part`
/// names are left untouched).
FOUNDATION_EXPORT NSString *MADPublicationNewExportStagingFileName(void);

/// Reserves an empty, uniquely named export staging sibling in `directory`
/// with exclusive creation and retry on collision, after reclaiming stale
/// staging files owned by dead processes.  Returns nil when no staging file
/// can be created.
FOUNDATION_EXPORT NSURL * _Nullable MADPublicationReserveExportStagingURLInDirectory(NSURL * _Nullable directory);

/// Like +ReserveExportStagingURLInDirectory: but returns an owned single-file
/// reservation with a retained handle/descriptor so failure cleanup removes
/// only this reservation's staging object and never an intervening
/// replacement at the pathname.  The caller writes through the export
/// pipeline to `file.path`, then either republishes it (closing/reopening the
/// produced output as an owned file) or removes this reservation on failure.
FOUNDATION_EXPORT MADFileSystemOwnedFile * _Nullable MADPublicationReserveExportStagingFileInDirectory(NSURL * _Nullable directory,
																									   NSError * _Nullable __autoreleasing * _Nullable error);

/// Removes stale `.mad-export-*-<pid>-<startToken>.part` files in `directory`
/// owned by a dead or reused process.  Foreign files and legacy untagged
/// staging names are preserved.
FOUNDATION_EXPORT void MADPublicationCleanupStaleExportStagingFiles(NSURL * _Nullable directory);

NS_ASSUME_NONNULL_END

#endif
