//
//  MADFileSystemPath.h
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  The platform path boundary for MAD's filesystem policy.  MAD keeps logical
//  paths everywhere (URLs, messages, cache identities, report metadata); this
//  unit converts a logical path only at the point where it reaches a native
//  file API, and provides long-path-safe wrappers around the Foundation file
//  operations MAD performs on user-selected and MAD-managed locations.
//
//  On Windows the conversion produces an extended-length path with backslash
//  separators (`\\?\C:\...`, or `\\?\UNC\server\share\...` for a UNC path)
//  once the resolved path reaches the directory-length threshold where the
//  ordinary Win32 path parser is no longer guaranteed.  Ordinary short paths
//  pass through unchanged, so existing error text and relative-path resolution
//  stay exactly as before.  Device paths (`\\.\`, `\??\`) and paths already in
//  extended syntax are left in their native namespace; they are never prefixed
//  twice.  On POSIX every conversion is the identity.
//

#ifndef MAD_MADFileSystemPath_h
#define MAD_MADFileSystemPath_h

#import <Foundation/Foundation.h>
#include <stddef.h>
#include <stdint.h>
#include <wchar.h>

NS_ASSUME_NONNULL_BEGIN

#pragma mark - Native-boundary path conversion

/// Returns the path spelling to pass to a native file API for `path`.
/// Pure: resolves relative paths against the current directory on Windows when
/// needed but never creates, inspects (other than the current-directory query)
/// or modifies a file.  Returns `path` unchanged on POSIX.
FOUNDATION_EXPORT NSString * _Nullable MADFileSystemNativePath(NSString * _Nullable path);

/// Returns the logical path spelling for a native path: strips a Windows
/// extended-length (`\\?\`, `\\?\UNC\`, `//?/`) prefix and maps the UNC form
/// back to `\\server\share\...`.  POSIX paths are returned unchanged.
FOUNDATION_EXPORT NSString * _Nullable MADFileSystemLogicalPath(NSString * _Nullable path);

/// YES when `left` and `right` name the same location under platform path
/// rules (Windows: separators normalized, extended prefix equivalent,
/// case-insensitive; POSIX: standardized spelling equality).  Pure.
FOUNDATION_EXPORT BOOL MADFileSystemPathsEqual(NSString * _Nullable left, NSString * _Nullable right);

/// Returns an error that no longer leaks a native Windows extended-length
/// spelling of `logicalPath` through its localized description.  On POSIX, or
/// when no rewrite applies, returns `error` unchanged (still `nil`-safe).
FOUNDATION_EXPORT NSError * _Nullable MADFileSystemErrorSanitizingPath(NSError * _Nullable error,
																	  NSString * _Nullable logicalPath);

/// The path bytes passed to SQLite (UTF-8).  On Windows this is the
/// extended-length spelling for an ordinary file path; SQLite's `:memory:` and
/// `file:` URI forms are passed through unchanged.  The pointer is valid while
/// the argument is alive (and, for Windows, within the current autorelease
/// pool).  POSIX returns the filesystem representation unchanged.
FOUNDATION_EXPORT const char * _Nullable MADFileSystemSQLitePath(NSString *path);

#if defined(_WIN32)
/// Converts a UTF-8 path to a newly allocated, NUL-terminated wide string for
/// a Win32 or CRT call, applying the same long-path conversion as
/// MADFileSystemNativePath.  Returns NULL for an empty or unencodable path.
/// The caller frees the result with free().
FOUNDATION_EXPORT wchar_t * _Nullable MADWinLongPathCopy(NSString * _Nullable path);
FOUNDATION_EXPORT wchar_t * _Nullable MADWinLongPathCopyUTF8(const char * _Nullable utf8Path);

/// Returns the logical path for a wide path reported by a Win32 API (for
/// example GetFinalPathNameByHandleW or GetLongPathNameW).  `length` is the
/// number of wide characters, or 0 to measure the NUL-terminated string.
FOUNDATION_EXPORT NSString * _Nullable MADWinLogicalPathFromWide(const wchar_t * _Nullable widePath,
																size_t length);
#endif

#pragma mark - Long-path-safe Foundation file operations

/// Each wrapper converts its logical path through MADFileSystemNativePath and
/// then performs the same Foundation operation, with identical return and
/// error semantics.  They are the operations MAD uses on user-selected and
/// MAD-managed locations; internal format/bundle locations stay on the direct
/// Foundation calls because their paths are short.

FOUNDATION_EXPORT BOOL MADFileSystemPathExists(NSString *path, BOOL * _Nullable isDirectory);
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable MADFileSystemAttributesAtPath(NSString *path);
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable MADFileSystemAttributesAtPathWithError(NSString *path,
																								NSError * _Nullable __autoreleasing * _Nullable error);
FOUNDATION_EXPORT NSArray<NSString *> * _Nullable MADFileSystemContentsOfDirectoryAtPath(NSString *path,
																						 NSError * _Nullable __autoreleasing * _Nullable error);
FOUNDATION_EXPORT NSArray<NSURL *> * _Nullable MADFileSystemContentsOfDirectoryAtURL(NSURL *url,
																					 NSError * _Nullable __autoreleasing * _Nullable error);
/// Recursive relative item paths below `path`, including directories, with the
/// same contract as -[NSFileManager subpathsAtPath:] but long-path-safe on
/// Windows.  Returns nil when the directory cannot be listed.
FOUNDATION_EXPORT NSArray<NSString *> * _Nullable MADFileSystemSubpathsAtPath(NSString *path);
FOUNDATION_EXPORT BOOL MADFileSystemCreateDirectoryAtPath(NSString *path,
														  BOOL withIntermediateDirectories,
														  NSDictionary<NSString *, id> * _Nullable attributes,
														  NSError * _Nullable __autoreleasing * _Nullable error);
FOUNDATION_EXPORT BOOL MADFileSystemRemoveItemAtPath(NSString *path,
													 NSError * _Nullable __autoreleasing * _Nullable error);
FOUNDATION_EXPORT BOOL MADFileSystemCopyItemAtPath(NSString *source,
												   NSString *destination,
												   NSError * _Nullable __autoreleasing * _Nullable error);
FOUNDATION_EXPORT BOOL MADFileSystemMoveItemAtPath(NSString *source,
												   NSString *destination,
												   NSError * _Nullable __autoreleasing * _Nullable error);
FOUNDATION_EXPORT BOOL MADFileSystemSetAttributesAtPath(NSString *path,
														 NSDictionary<NSString *, id> *attributes,
														 NSError * _Nullable __autoreleasing * _Nullable error);
FOUNDATION_EXPORT NSData * _Nullable MADFileSystemReadDataAtPath(NSString *path,
																 NSError * _Nullable __autoreleasing * _Nullable error);
FOUNDATION_EXPORT BOOL MADFileSystemWriteDataToPath(NSString *path,
													NSData *data,
													NSError * _Nullable __autoreleasing * _Nullable error);
/// Writes `data` to a private sibling staging file created exclusively and
/// then atomically replaces `path` (rename on POSIX; MoveFileExW with replace
/// and write-through on Windows).  Any failure removes only the staging file
/// and leaves an existing destination byte-for-byte unchanged.  This replaces
/// NSAttributedString/NSData's atomic writer, which fails on Windows
/// extended-length paths.
typedef NS_ENUM(NSInteger, MADFileSystemWritePrivacy) {
	/// Ordinary user-selected output: a new file honors the process umask
	/// (0666 on POSIX); replacing an existing regular file preserves its
	/// ordinary access permissions through 0777 and does not carry or restore
	/// set-user-ID, set-group-ID or sticky bits onto newly generated content;
	/// Windows uses the destination directory's inherited security.
	MADFileSystemWritePrivacyOrdinary = 0,
	/// Private output such as a credential map: created owner-only (0600 on
	/// POSIX from creation, enforced with fchmod; Windows current-user
	/// protected DACL from creation) and published with that protection.
	MADFileSystemWritePrivacyOwnerOnly = 1,
};

FOUNDATION_EXPORT BOOL MADFileSystemWriteDataAtomicallyToPath(NSString *path,
															  NSData *data,
															  NSError * _Nullable __autoreleasing * _Nullable error);
/// Atomic write with an explicit privacy contract established on the staging
/// file before any contents are written and retained on publication.  On
/// failure only the owned staging file is removed (by its retained handle /
/// descriptor identity), the original destination is preserved byte-for-byte
/// and an error is filled.  Ordinary output preserves the existing file's
/// ordinary access permissions through 0777 and discards special bits, otherwise
/// honors umask, and fails cleanly if the filesystem does not retain the
/// requested access mode.  Restrictive access is established before content is written.
FOUNDATION_EXPORT BOOL MADFileSystemWriteDataAtomicallyToPathWithPrivacy(NSString *path,
																		 NSData *data,
																		 MADFileSystemWritePrivacy privacy,
																		 NSError * _Nullable __autoreleasing * _Nullable error);
/// Atomically replaces `destinationPath` with the completed sibling staging
/// file `sourcePath` (rename on POSIX; MoveFileExW with replace and
/// write-through on Windows, using long-path-safe native spellings).  On
/// failure the previous destination is untouched.
FOUNDATION_EXPORT BOOL MADFileSystemReplaceFileAtomicallyFromPath(NSString *sourcePath,
																 NSString *destinationPath,
																 NSError * _Nullable __autoreleasing * _Nullable error);
/// Atomically publishes a completed file by moving `sourcePath` to
/// `destinationPath` only when no object exists at the destination.  Never
/// replaces an existing destination; a collision returns NO with an
/// NSFileWriteFileExistsError (516) error and leaves both paths untouched.
FOUNDATION_EXPORT BOOL MADFileSystemPublishFileExclusivelyFromPath(NSString *sourcePath,
																  NSString *destinationPath,
																  NSError * _Nullable __autoreleasing * _Nullable error);
/// Native file identity (volume + file index on Windows; device + inode on
/// POSIX), captured from an open descriptor or compared before single-file
/// staging cleanup.
typedef struct {
	uint64_t volume;
	uint64_t fileIndex;
} MADFileSystemFileIdentity;

/// Captures the identity of the regular file behind `descriptor` (a POSIX file
/// descriptor or a CRT file descriptor on Windows).  Returns NO when the
/// descriptor is invalid, not a regular file or cannot be identified.
FOUNDATION_EXPORT BOOL MADFileSystemCaptureFileIdentityForDescriptor(int descriptor,
																	 MADFileSystemFileIdentity * _Nullable identity);

/// Removes only the single regular file at `path` when its identity still
/// matches `identity`.  An absent file is already removed (YES); a replaced,
/// directory, symlink/reparse or otherwise different object is preserved and
/// returns NO with an ownership error.  Never recursive.  Used by streaming
/// exporters whose staging object was created exclusively and closed before
/// the final move.
FOUNDATION_EXPORT BOOL MADFileSystemRemoveSingleFileIfIdentityMatches(NSString *path,
																	  MADFileSystemFileIdentity identity,
																	  NSError * _Nullable __autoreleasing * _Nullable error);

/// An owned single regular file backed by a retained native handle (Windows)
/// or descriptor (POSIX).  Used for staging files whose clean-up must remove
/// only the file object this operation created: a replaced, renamed or
/// otherwise substituted pathname is preserved and reported as an ownership
/// error.  Publication moves this retained file object exclusively or with
/// atomic replacement; the destination is never replaced on a failed
/// exclusive publication.
@interface MADFileSystemOwnedFile : NSObject

/// Creates a new empty regular file exclusively at `path` (CreateNew /
/// O_CREAT|O_EXCL).  The file remains owned until publishExclusively,
/// publishReplacing, removeOwnedFile or close.  Collision returns
/// NSFileWriteFileExistsError (516); other failures return 512.
+ (nullable instancetype)createExclusiveEmptyFileAtPath:(NSString *)path
												privacy:(MADFileSystemWritePrivacy)privacy
												  error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Opens an existing regular file (rejecting directories, symbolic links and
/// other reparse points) with a retained handle/descriptor for ownership-safe
/// publication or cleanup.
+ (nullable instancetype)openExistingRegularFileAtPath:(NSString *)path
												  error:(NSError * _Nullable __autoreleasing * _Nullable)error;

@property (nonatomic, readonly, copy) NSString *path;

/// Publishes the owned file at `destinationPath` without replacing any
/// existing object.  Collision returns NSFileWriteFileExistsError (516) and
/// leaves both the owned file and the destination untouched.  On failure the
/// caller retains ownership and cancels with removeOwnedFileWithError:.
- (BOOL)publishExclusivelyToPath:(NSString *)destinationPath
							error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Atomically replaces `destinationPath` with the owned file.  On failure the
/// destination is untouched and the caller still owns the staging file.
- (BOOL)publishReplacingPath:(NSString *)destinationPath
					   error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Removes only this owned file object when it is still the object linked at
/// its pathname.  If the pathname was replaced, detached or is otherwise not
/// this owned object, the replacement is preserved and NO is returned with an
/// error.  A missing owned file is treated as already removed.  Do not use
/// recursive or directory removal: this operation is for one staging file.
- (BOOL)removeOwnedFileWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Closes the retained handle/descriptor while retaining this object's
/// recorded file identity, so a later removeOwnedFileWithError: removes the
/// file only if it is still this reservation's object.  Used immediately
/// before an external writer (archive/exporter/engine) atomically replaces the
/// staging pathname; the reopened completed output is adopted separately with
/// openExistingRegularFileAtPath:error:.
- (void)releaseHandlePreservingOwnership;

/// Releases the retained handle/descriptor without removing the file.  Safe
/// to call repeatedly and after publication.
- (void)close;

@end

FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable MADFileSystemDictionaryWithContentsOfFile(NSString *path);
FOUNDATION_EXPORT BOOL MADFileSystemWriteDictionaryToFile(NSDictionary<NSString *, id> *dictionary,
														  NSString *path);
FOUNDATION_EXPORT BOOL MADFileSystemCreateEmptyFileAtPath(NSString *path);
FOUNDATION_EXPORT BOOL MADFileSystemPathIsDirectory(NSString *path);
/// YES when an existing object at `path` can be written by this process
/// (reads the Windows read-only attribute/opens with write access on the
/// long-path-safe spelling; delegates to Foundation on POSIX).  Pure
/// query: creates and modifies nothing.
FOUNDATION_EXPORT BOOL MADFileSystemPathIsWritable(NSString *path);

NS_ASSUME_NONNULL_END

#endif /* MAD_MADFileSystemPath_h */
