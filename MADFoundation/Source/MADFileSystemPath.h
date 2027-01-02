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
FOUNDATION_EXPORT BOOL MADFileSystemWriteDataAtomicallyToPath(NSString *path,
															  NSData *data,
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
