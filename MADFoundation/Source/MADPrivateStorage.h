//
//  MADPrivateStorage.h
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Owner-private storage for MAD-managed published results and their
//  associated sensitive artifacts (BUG-083).  This is filesystem privacy for
//  the current OS user only; it is not execution-context binding and does not
//  implement authorization between database accounts, profiles or sessions.
//
//  Contract
//  --------
//  - POSIX/Apple managed directories are owner-only (mode 0700, no effective
//    allow ACL for another principal); managed files are owner-only (mode
//    0600 in effect).  Creation establishes the restriction at creation and
//    validates inherited ACLs before any sensitive content is written.
//    Windows uses a protected DACL granting only the current user, SYSTEM and
//    Administrators (owners of the file), on volumes with persistent ACLs;
//    network/UNC/mapped and non-ACL filesystems are refused.  Privileged
//    administrators/SYSTEM are trusted by the platform and are not isolated
//    from by this contract.
//  - Managed result directories and files must lie below a supported
//    MAD-managed root (the per-user cache directory, the temporary directory or
//    an Apple application-group container's own Cache leaf); arbitrary
//    home/document/export/system paths are refused without modification.
//    Every path component below the trusted root anchor is checked for real
//    directory type, current-user ownership, no symbolic link or Windows
//    reparse point and the same filesystem; a file's parent must be at least
//    one managed directory below the anchor, and managed files are refused when
//    they are hard links.  An existing managed leaf directory that is not
//    private may be tightened in place only when the path has managed-namespace
//    provenance (the first component below the anchor is a recognizably
//    MAD-managed namespace name: numeric hash/handle, UUID workspace, `mad-*`
//    workspace or the app-group `Cache` leaf; nested names are `mac-designer`
//    or other managed names) and the leaf itself is recognized; new names may
//    be created under supported roots.  Tightening removes group/other access
//    only; it never adds owner permissions or grants.  For a repaired
//    directory, direct recognisable MAD result artifacts (and the
//    `mac-designer` cache subdirectory) are tightened one level; unrelated
//    files and directories are preserved untouched.  Children are repaired
//    before their parent is tightened so a failure is never hidden by a later
//    retry.  There is no recursive migration and no automatic deletion or
//    rewriting of result content.
//  - File operations distinguish creation-time protection, validation-only
//    inspection and repair of existing files.  Updating the permissions of an
//    existing file (repair) requires the full managed-namespace and recognized
//    artifact provenance; a regular current-user-owned file elsewhere under a
//    supported root may be validated and read only if it is already private,
//    and is never tightened merely because a stored cache map names it.
//  - Active SQLite databases are coordinated through
//    +registerActiveDatabaseAtURL: / +unregisterActiveDatabaseAtURL:.  While a
//    database file (or its `-journal`/`-wal`/`-shm` sidecars) is registered,
//    these helpers never open and close it independently: validation uses
//    metadata-only checks, and permission repair is refused with
//    MADPrivateStorageErrorDatabaseInUse.  This prevents POSIX advisory locks
//    held by an active connection from being released by closing an unrelated
//    file descriptor.  The registry is process-local and reference counted;
//    callers must pair every register with an unregister when the connection
//    actually closes (including failure paths).  All operations return NO and
//    fill `error` when supplied; `error` may be NULL.
//  - Symbolic links, reparse points, unexpected file types, ownership
//    mismatches, unexpected hard links and unsupported/remote locations are
//    refused with a structured error; no link target is followed or modified.
//  - Apple application-group cache namespaces remain reachable by sandboxed
//    apps in the same group (iOS apps share the `mobile` POSIX user); sandbox
//    and file-protection semantics are preserved.
//  - `error` may be NULL.  Errors use MADPrivateStorageErrorDomain and carry
//    a recovery-oriented localized description; they never include result
//    row data, credentials or parameter values.
//

#ifndef MAD_MADPrivateStorage_h
#define MAD_MADPrivateStorage_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const MADPrivateStorageErrorDomain;

typedef NS_ENUM(NSInteger, MADPrivateStorageErrorCode) {
	MADPrivateStorageErrorInvalidPath = 1,
	MADPrivateStorageErrorNotDirectory,
	MADPrivateStorageErrorUnexpectedFileType,
	MADPrivateStorageErrorSymbolicLink,
	MADPrivateStorageErrorOwnershipMismatch,
	MADPrivateStorageErrorUnsupportedLocation,
	MADPrivateStorageErrorInsecurePermissions,
	MADPrivateStorageErrorIO,
	MADPrivateStorageErrorNotFound = 9,
	MADPrivateStorageErrorDatabaseInUse,
	MADPrivateStorageErrorUnexpectedHardLink,
};

/// A process-local verified-reader claim on one existing database file.  While
/// one or more claims are held the privacy helpers refuse path-based access and
/// +registerActiveDatabaseAtURL:error: refuses new path-based SQLite connections
/// for that file; several verified readers may hold concurrent claims.
/// Releasing every claim restores ordinary behavior.  Keep the claim for the
/// lifetime of the verified descriptor/snapshot and its leased connections so
/// no descriptor is opened or closed independently while they are alive.
@interface MADPrivateVerifiedReaderClaim : NSObject
@property (nonatomic, readonly, copy) NSURL *databaseURL;
/// Releases this claim exactly once; idempotent.  -dealloc also releases it.
- (void)releaseClaim;
@end

@interface MADPrivateStorage : NSObject

/// Prepares a MAD-managed result directory for use.
///
/// A missing leaf is created owner-private when `createIfMissing` is YES; when
/// it is NO an absent directory is not an error and nothing is created.  An
/// existing leaf must be a current-user-owned real directory.  If it is not
/// already owner-private, only that leaf is tightened (and, once, recognised
/// direct MAD artifacts inside it), never an independently owned container.
/// Returns NO with an error when privacy cannot be established safely;
/// existing files and directories are preserved.
+ (BOOL)prepareManagedDirectoryAtURL:(NSURL *)directoryURL
					 createIfMissing:(BOOL)createIfMissing
							   error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Prepares a MAD-managed result file (row database, retained column map,
/// receipt, telemetry, marker, layout store).  A missing file is created
/// empty with owner-private permissions when `createIfMissing` is YES, before
/// SQLite or Foundation writes through it.  An existing path must be a
/// regular current-user-owned file; if it has group/other access, only that
/// file is tightened when the path has managed-namespace provenance and the
/// file has a recognised managed artifact name.  An existing file outside a
/// recognized managed namespace is accepted only when it is already private;
/// otherwise it is refused unchanged.  Active SQLite database files are
/// validated metadata-only and are never repaired (DatabaseInUse).  Links,
/// reparse points, hard links, directories and devices are refused.  This
/// does not create the parent directory.
+ (BOOL)prepareManagedFileAtURL:(NSURL *)fileURL
				createIfMissing:(BOOL)createIfMissing
						  error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Read-only validation of an existing managed file (no creation, repair,
/// permission change or content access).  Checks the safe managed path,
/// current-user ownership, regular file type, hard links and owner-private
/// permissions/ACL/protected DACL.  Returns NO with NotFound when the file is
/// absent, or with a structured error when the path is unsafe or the file is
/// not owner-private.  This operation never opens a POSIX file descriptor for
/// the file, so it is safe while an active SQLite connection holds locks.
+ (BOOL)validateManagedFileAtURL:(NSURL *)fileURL
						   error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Registers a repository-managed SQLite database file (its main file; the
/// helper also recognizes its `-journal`, `-wal` and `-shm` sidecars) as active
/// in this process.  Reference counted; pair with +unregisterActiveDatabaseAtURL:
/// when the SQLite connection actually closes.  The registry is process-local
/// lifecycle coordination, not serialization or authorization.
+ (void)registerActiveDatabaseAtURL:(NSURL *)databaseURL;
+ (void)unregisterActiveDatabaseAtURL:(NSURL *)databaseURL;

/// Checked form of +registerActiveDatabaseAtURL:.  Fails with
/// MADPrivateStorageErrorDatabaseInUse (and registers nothing) while a verified
/// reader claim is held for the same database path, sidecar or file identity,
/// so a pathname-based SQLite connection cannot race an engine-owned verified
/// result over the same inode.  The void form registers only when allowed.
+ (BOOL)registerActiveDatabaseAtURL:(NSURL *)databaseURL
							  error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Acquires a verified-reader claim for the existing database at `databaseURL`.
/// Fails with MADPrivateStorageErrorDatabaseInUse when an active SQLite
/// connection (including one whose wrapper closed while a stepped statement or
/// blob still holds the SQLite handle) is registered for the same path, sidecar
/// or file identity.  `error` may be NULL.
+ (nullable MADPrivateVerifiedReaderClaim *)acquireVerifiedReaderClaimAtURL:(NSURL *)databaseURL
																	 error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// YES when any active SQLite connection registration or verified-reader claim
/// covers `databaseURL` (or its sidecars/file identity).
+ (BOOL)databaseIsActiveOrClaimedAtURL:(NSURL *)databaseURL;

/// Writer callback for +writePrivateFileAtURL:durable:error:writer:.  It receives
/// the URL of an owner-private temporary sibling already created in the managed
/// destination directory and must close every file handle/connection it opens on
/// that temporary file before returning.  Return YES on success; the helper
/// validates the temporary file and atomically replaces `fileURL`.
typedef BOOL (^MADPrivateStorageWriterBlock)(NSURL *temporaryURL, NSError * _Nullable __autoreleasing * _Nullable error);

/// Atomically replaces `fileURL` with the bytes written by `writer` into an
/// owner-private temporary sibling in the validated managed destination
/// directory.  The temporary file is created privately before the writer runs,
/// revalidated (regular, current-user-owned, single-link, owner-private) after
/// it returns, optionally fsynced, and renamed into place.  The writer must not
/// leave a SQLite connection open on the temporary path.  Existing destination
/// checks and active-database refusal match +writePrivateData:toURL:error:.
+ (BOOL)writePrivateFileAtURL:(NSURL *)fileURL
					  durable:(BOOL)durable
						error:(NSError * _Nullable __autoreleasing * _Nullable)error
					   writer:(MADPrivateStorageWriterBlock)writer;

/// Atomically replaces `fileURL` with `data` using an owner-private sibling
/// temporary file created with its final permissions inside a validated managed
/// directory.  The destination must be absent or a regular current-user-owned
/// file; links, reparse points, hard links, active SQLite files and unrelated
/// file types are refused and left untouched.  The caller owns durability
/// flushing where the publication contract requires it.
+ (BOOL)writePrivateData:(NSData *)data
				   toURL:(NSURL *)fileURL
				   error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Atomically copies a regular current-user-owned file to `destinationURL`
/// with streaming I/O through an owner-private sibling temporary file inside a
/// validated managed directory, so large files are never loaded into memory and
/// never exist with permissive permissions.  The destination must be absent or
/// a regular current-user-owned file; links/reparse points/hard links/unexpected
/// types are refused.  A source that is an active SQLite database is refused
/// (DatabaseInUse) rather than opened and closed independently; SQLite-aware
/// callers must use a SQLite backup/copy path.
+ (BOOL)copyPrivateFileAtURL:(NSURL *)sourceURL
					   toURL:(NSURL *)destinationURL
					   error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Same as +copyPrivateFileAtURL:toURL:error:, flushing the private temporary
/// file before the atomic rename when `durable` is YES (callers that own a
/// publication durability ordering use this).
+ (BOOL)copyPrivateFileAtURL:(NSURL *)sourceURL
					   toURL:(NSURL *)destinationURL
					 durable:(BOOL)durable
					   error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// YES when `path` is the platform temporary root or lies inside it.  This is
/// the single caller-temporary predicate used by the cache consumers; the
/// legacy ~/tmp location is not part of it.
+ (BOOL)isCallerTemporaryPath:(NSString *)path;

/// Read-only diagnostics (create nothing, repair nothing, no POSIX descriptor
/// opened for the entry): YES only for an existing current-user-owned real
/// directory with no effective group/other access under the same path,
/// ownership and ACL rules used by +prepareManagedDirectoryAtURL:....
+ (BOOL)managedDirectoryIsPrivateAtURL:(NSURL *)directoryURL;

/// Read-only diagnostics (create nothing, repair nothing, no POSIX descriptor
/// opened for the file): YES only for an existing current-user-owned regular
/// file with no group/other access, no link/reparse point, no hard link and no
/// unsupported ACL.  Equivalent to +validateManagedFileAtURL:error: with a
/// discarded error.
+ (BOOL)managedFileIsPrivateAtURL:(NSURL *)fileURL;

@end

NS_ASSUME_NONNULL_END

#endif
