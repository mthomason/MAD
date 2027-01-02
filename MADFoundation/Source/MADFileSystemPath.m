//
//  MADFileSystemPath.m
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADFileSystemPath.h"
#import "MADURLFactory.h"

#import <Foundation/NSArray.h>
#import <Foundation/NSData.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSString.h>
#import <Foundation/NSURL.h>
#import <Foundation/NSUUID.h>

#include <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#include <string.h>
#if !defined(_WIN32)
#include <unistd.h>
#endif
#if defined(__linux__)
#include <sys/syscall.h>
#endif

#if defined(_WIN32)
#include <windows.h>
#include <io.h>
#include <sys/stat.h>
#endif

#if defined(_WIN32)
/// Below this length an ordinary Win32 path is passed through unchanged; the
/// classic directory limit is MAX_PATH-12 (248 characters) and the file limit
/// is 259.  Converting only longer paths leaves short-path behaviour, error
/// text and relative resolution byte-for-byte identical.
static const NSUInteger MADFileSystemWindowsExtendedThreshold = 248;
#endif

#if defined(_WIN32)
static wchar_t *MADWinWideFromUTF8(const char *utf8) {
	if (utf8 == NULL || utf8[0] == '\0') return NULL;
	int length = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (length <= 0) return NULL;
	wchar_t *wide = calloc((size_t)length, sizeof(wchar_t));
	if (wide == NULL) return NULL;
	if (MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, length) <= 0) {
		free(wide);
		return NULL;
	}
	return wide;
}

static NSString *MADWinNormalizeSeparators(NSString *path) {
	if (path.length == 0) return path;
	if ([path rangeOfString:@"/"].location == NSNotFound) return path;
	return [path stringByReplacingOccurrencesOfString:@"/" withString:@"\\"];
}

static BOOL MADWinHasNativePrefix(NSString *normalized) {
	return [normalized hasPrefix:@"\\\\?\\"] ||
		[normalized hasPrefix:@"\\??\\"] ||
		[normalized hasPrefix:@"\\\\.\\"];
}

static BOOL MADWinIsDriveAbsolute(NSString *path) {
	if (path.length < 3) return NO;
	unichar drive = [path characterAtIndex:0];
	if (!((drive >= 'A' && drive <= 'Z') || (drive >= 'a' && drive <= 'z'))) return NO;
	if ([path characterAtIndex:1] != ':') return NO;
	return [path characterAtIndex:2] == '\\';
}

static BOOL MADWinIsUNC(NSString *path) {
	return path.length >= 3 && [path hasPrefix:@"\\\\"] &&
		[path characterAtIndex:2] != '?' && [path characterAtIndex:2] != '.';
}

/// Resolves a normal Windows path through GetFullPathNameW, which accepts
/// long normal paths and returns the absolute spelling.  Pure with respect to
/// the filesystem (the current-directory query is the only ambient input).
static NSString * _Nullable MADWinFullPathString(NSString *path) {
	if (path.length == 0) return nil;
	wchar_t *input = MADWinWideFromUTF8(path.UTF8String);
	if (input == NULL) return nil;
	DWORD needed = GetFullPathNameW(input, 0, NULL, NULL);
	if (needed == 0) {
		free(input);
		return nil;
	}
	size_t capacity = (size_t)needed + 2;
	wchar_t *buffer = calloc(capacity, sizeof(wchar_t));
	if (buffer == NULL) {
		free(input);
		return nil;
	}
	DWORD length = GetFullPathNameW(input, (DWORD)capacity, buffer, NULL);
	if (length >= capacity) {
		// The first query can return the size including the terminator; grow
		// once more for unusual path forms.
		wchar_t *larger = realloc(buffer, ((size_t)length + 2) * sizeof(wchar_t));
		if (larger != NULL) {
			buffer = larger;
			capacity = (size_t)length + 2;
			memset(buffer, 0, capacity * sizeof(wchar_t));
			length = GetFullPathNameW(input, (DWORD)capacity, buffer, NULL);
		}
	}
	free(input);
	NSString *result = nil;
	if (length > 0 && length < capacity) {
		result = [[NSString alloc] initWithCharacters: buffer length: length];
	}
	free(buffer);
	return result;
}

static NSString *MADWinExtendedPathForResolvedNormal(NSString *resolved) {
	if (resolved.length == 0) return resolved;
	if (MADWinHasNativePrefix(resolved)) return resolved;
	if (MADWinIsUNC(resolved)) {
		NSString *rest = [resolved substringFromIndex:2];
		if (rest.length == 0) return resolved;
		return [@"\\\\?\\UNC\\" stringByAppendingString:rest];
	}
	if (MADWinIsDriveAbsolute(resolved)) {
		return [@"\\\\?\\" stringByAppendingString:resolved];
	}
	return resolved;
}
#endif

NSString *MADFileSystemNativePath(NSString *path) {
	if (path.length == 0) return path ?: @"";
#if defined(_WIN32)
	NSString *normalized = MADWinNormalizeSeparators(path);
	if (MADWinHasNativePrefix(normalized)) return normalized;
	BOOL absolute = MADWinIsDriveAbsolute(normalized) || MADWinIsUNC(normalized) ||
		(normalized.length > 0 && [normalized characterAtIndex:0] == '\\');
	if (!absolute) {
		// Resolve relative input against the current directory only to decide
		// whether the absolute target crosses the ordinary-path threshold.
		NSString *resolved = MADWinFullPathString(normalized);
		if (resolved == nil) return path;
		NSString *resolvedNormal = MADWinNormalizeSeparators(resolved);
		if (resolvedNormal.length < MADFileSystemWindowsExtendedThreshold) return path;
		return MADWinExtendedPathForResolvedNormal(resolvedNormal);
	}
	if (normalized.length < MADFileSystemWindowsExtendedThreshold) return path;
	// Extended syntax disables lexical normalization, so resolve `.`/`..`
	// under ordinary rules before adding the prefix.
	NSString *resolved = MADWinFullPathString(normalized) ?: normalized;
	resolved = MADWinNormalizeSeparators(resolved);
	return MADWinExtendedPathForResolvedNormal(resolved);
#else
	return path;
#endif
}

NSString *MADFileSystemLogicalPath(NSString *path) {
	if (path.length == 0) return path ?: @"";
#if defined(_WIN32)
	NSString *normalized = MADWinNormalizeSeparators(path);
	if ([normalized hasPrefix:@"\\\\?\\UNC\\"]) {
		return [@"\\\\" stringByAppendingString:[normalized substringFromIndex:8]];
	}
	if ([normalized hasPrefix:@"\\\\?\\"]) {
		return [normalized substringFromIndex:4];
	}
	if ([normalized hasPrefix:@"\\??\\"]) {
		return [normalized substringFromIndex:4];
	}
	return path;
#else
	return path;
#endif
}

BOOL MADFileSystemPathsEqual(NSString *left, NSString *right) {
	if (left.length == 0 || right.length == 0) return left.length == right.length;
#if defined(_WIN32)
	NSString *a = MADWinNormalizeSeparators(MADFileSystemLogicalPath(left) ?: @"");
	NSString *b = MADWinNormalizeSeparators(MADFileSystemLogicalPath(right) ?: @"");
	a = MADWinFullPathString(a) ?: a;
	b = MADWinFullPathString(b) ?: b;
	while (a.length > 3 && [a hasSuffix:@"\\"]) a = [a substringToIndex:a.length - 1];
	while (b.length > 3 && [b hasSuffix:@"\\"]) b = [b substringToIndex:b.length - 1];
	return [a caseInsensitiveCompare:b] == NSOrderedSame;
#else
	return [[left stringByStandardizingPath] isEqualToString:[right stringByStandardizingPath]];
#endif
}

NSError *MADFileSystemErrorSanitizingPath(NSError *error, NSString *logicalPath) {
	if (error == nil) return nil;
#if defined(_WIN32)
	if (logicalPath.length == 0) return error;
	NSString *native = MADFileSystemNativePath(logicalPath);
	if (native.length == 0 || [native isEqualToString:logicalPath]) return error;
	NSString *description = error.localizedDescription;
	BOOL changed = NO;
	NSMutableDictionary *info = [error.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
	if (description.length > 0 && [description rangeOfString:native].location != NSNotFound) {
		info[NSLocalizedDescriptionKey] = [description stringByReplacingOccurrencesOfString:native
																			withString:logicalPath];
		changed = YES;
	}
	id pathValue = info[NSFilePathErrorKey];
	if ([pathValue isKindOfClass:[NSString class]] &&
		[(NSString *)pathValue rangeOfString:native].location != NSNotFound) {
		info[NSFilePathErrorKey] = [(NSString *)pathValue stringByReplacingOccurrencesOfString:native
																				 withString:logicalPath];
		changed = YES;
	}
	if (!changed) return error;
	return [NSError errorWithDomain: error.domain code: error.code userInfo: info];
#else
	(void)logicalPath;
	return error;
#endif
}

const char *MADFileSystemSQLitePath(NSString *path) {
	if (path.length == 0) return NULL;
	if ([path hasPrefix:@":"] || [path hasPrefix:@"file:"]) {
#if defined(_WIN32)
		return path.UTF8String;
#else
		return path.fileSystemRepresentation;
#endif
	}
#if defined(_WIN32)
	return MADFileSystemNativePath(path).UTF8String;
#else
	return path.fileSystemRepresentation;
#endif
}

#if defined(_WIN32)
wchar_t *MADWinLongPathCopy(NSString *path) {
	if (path.length == 0) return NULL;
	NSString *native = MADFileSystemNativePath(path);
	if (native.length == 0) return NULL;
	if ([native rangeOfString:@"/"].location != NSNotFound) {
		native = [native stringByReplacingOccurrencesOfString:@"/" withString:@"\\"];
	}
	return MADWinWideFromUTF8(native.UTF8String);
}

wchar_t *MADWinLongPathCopyUTF8(const char *utf8Path) {
	if (utf8Path == NULL || utf8Path[0] == '\0') return NULL;
	NSString *path = [[NSString alloc] initWithBytes:utf8Path
											  length:strlen(utf8Path)
											encoding:NSUTF8StringEncoding];
	if (path == nil) return NULL;
	return MADWinLongPathCopy(path);
}

NSString *MADWinLogicalPathFromWide(const wchar_t *widePath, size_t length) {
	if (widePath == NULL) return nil;
	if (length == 0) length = wcslen(widePath);
	if (length == 0) return @"";
	NSString *string = [[NSString alloc] initWithCharacters:widePath length:length];
	if (string == nil) return nil;
	return MADFileSystemLogicalPath(string);
}
#endif

#pragma mark - Long-path-safe Foundation wrappers

BOOL MADFileSystemPathExists(NSString *path, BOOL *isDirectory) {
	if (isDirectory != NULL) *isDirectory = NO;
	if (path.length == 0) return NO;
	NSString *native = MADFileSystemNativePath(path);
	return [[NSFileManager defaultManager] fileExistsAtPath:native isDirectory:isDirectory];
}

BOOL MADFileSystemPathIsDirectory(NSString *path) {
	BOOL isDirectory = NO;
	return MADFileSystemPathExists(path, &isDirectory) && isDirectory;
}

BOOL MADFileSystemPathIsWritable(NSString *path) {
	if (path.length == 0) return NO;
#if defined(_WIN32)
	wchar_t *wide = MADWinLongPathCopy(path);
	if (wide == NULL) return NO;
	DWORD attributes = GetFileAttributesW(wide);
	if (attributes == INVALID_FILE_ATTRIBUTES || (attributes & FILE_ATTRIBUTE_READONLY) != 0) {
		free(wide);
		return NO;
	}
	HANDLE handle = CreateFileW(wide, GENERIC_WRITE,
								FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
								NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
	free(wide);
	if (handle == INVALID_HANDLE_VALUE) return NO;
	CloseHandle(handle);
	return YES;
#else
	return [[NSFileManager defaultManager] isWritableFileAtPath:path];
#endif
}

NSDictionary<NSString *, id> *MADFileSystemAttributesAtPath(NSString *path) {
	return MADFileSystemAttributesAtPathWithError(path, NULL);
}

NSDictionary<NSString *, id> *MADFileSystemAttributesAtPathWithError(NSString *path,
																	 NSError * _Nullable __autoreleasing *error) {
	if (path.length == 0) return nil;
	NSError *localError = nil;
	NSDictionary<NSString *, id> *attributes =
		[[NSFileManager defaultManager] attributesOfItemAtPath: MADFileSystemNativePath(path)
														 error: &localError];
	if (error != NULL) *error = MADFileSystemErrorSanitizingPath(localError, path);
	return attributes;
}

NSArray<NSString *> *MADFileSystemContentsOfDirectoryAtPath(NSString *path,
															 NSError * _Nullable __autoreleasing *error) {
	if (path.length == 0) return nil;
	NSError *localError = nil;
	NSArray<NSString *> *names =
		[[NSFileManager defaultManager] contentsOfDirectoryAtPath: MADFileSystemNativePath(path)
															error: &localError];
	if (error != NULL) *error = MADFileSystemErrorSanitizingPath(localError, path);
	return names;
}

#if defined(_WIN32)
static BOOL MADWinCollectSubpaths(NSString *base, NSString *prefix, NSMutableArray<NSString *> *out) {
	NSString *directory = prefix.length > 0 ? [base stringByAppendingPathComponent:prefix] : base;
	NSArray<NSString *> *names = MADFileSystemContentsOfDirectoryAtPath(directory, NULL);
	if (names == nil) return NO;
	for (NSString *name in names) {
		NSString *relative = prefix.length > 0 ? [prefix stringByAppendingPathComponent:name] : name;
		[out addObject:relative];
		NSString *full = [base stringByAppendingPathComponent:relative];
		NSDictionary<NSString *, id> *attributes = MADFileSystemAttributesAtPath(full);
		if ([attributes[NSFileType] isEqualToString:NSFileTypeDirectory]) {
			if (!MADWinCollectSubpaths(base, relative, out)) return NO;
		}
	}
	return YES;
}
#endif

NSArray<NSString *> *MADFileSystemSubpathsAtPath(NSString *path) {
	if (path.length == 0) return nil;
#if defined(_WIN32)
	NSMutableArray<NSString *> *out = [NSMutableArray array];
	if (!MADWinCollectSubpaths(path, @"", out)) return nil;
	return out;
#else
	return [[NSFileManager defaultManager] subpathsAtPath: MADFileSystemNativePath(path)];
#endif
}

NSArray<NSURL *> *MADFileSystemContentsOfDirectoryAtURL(NSURL *url,
														NSError * _Nullable __autoreleasing *error) {
	if (url == nil || !url.isFileURL || url.path.length == 0) return nil;
	NSError *localError = nil;
	NSArray<NSString *> *names = MADFileSystemContentsOfDirectoryAtPath(url.path, &localError);
	if (names == nil) {
		if (error != NULL) *error = localError;
		return nil;
	}
	NSMutableArray<NSURL *> *children = [NSMutableArray arrayWithCapacity:names.count];
	for (NSString *name in names) {
		NSURL *child = [url URLByAppendingPathComponent:name isDirectory:NO];
		if (child != nil) [children addObject:child];
	}
	return children;
}

BOOL MADFileSystemCreateDirectoryAtPath(NSString *path,
										BOOL withIntermediateDirectories,
										NSDictionary<NSString *, id> *attributes,
										NSError * _Nullable __autoreleasing *error) {
	if (path.length == 0) return NO;
	NSError *localError = nil;
	BOOL created = [[NSFileManager defaultManager] createDirectoryAtPath: MADFileSystemNativePath(path)
											 withIntermediateDirectories: withIntermediateDirectories
															  attributes: attributes
																   error: &localError];
	if (error != NULL) *error = MADFileSystemErrorSanitizingPath(localError, path);
	return created;
}

#if defined(_WIN32)
static BOOL MADWinRemoveTree(NSString *logicalPath, DWORD *outError) {
	wchar_t *wide = MADWinLongPathCopy(logicalPath);
	if (wide == NULL) {
		*outError = ERROR_INVALID_PARAMETER;
		return NO;
	}
	DWORD attributes = GetFileAttributesW(wide);
	if (attributes == INVALID_FILE_ATTRIBUTES) {
		*outError = GetLastError();
		free(wide);
		return NO;
	}
	BOOL isDirectory = (attributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
	BOOL isReparse = (attributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0;
	if (!isDirectory || isReparse) {
		BOOL ok = isDirectory ? RemoveDirectoryW(wide) : DeleteFileW(wide);
		if (!ok) *outError = GetLastError();
		free(wide);
		return ok;
	}
	size_t length = wcslen(wide);
	wchar_t *pattern = calloc(length + 4, sizeof(wchar_t));
	if (pattern == NULL) {
		free(wide);
		*outError = ERROR_NOT_ENOUGH_MEMORY;
		return NO;
	}
	swprintf(pattern, length + 4, L"%ls\\*", wide);
	WIN32_FIND_DATAW entry;
	HANDLE find = FindFirstFileW(pattern, &entry);
	if (find == INVALID_HANDLE_VALUE) {
		DWORD code = GetLastError();
		if (code != ERROR_FILE_NOT_FOUND) {
			free(pattern);
			free(wide);
			*outError = code;
			return NO;
		}
	} else {
		BOOL ok = YES;
		do {
			if (wcscmp(entry.cFileName, L".") == 0 || wcscmp(entry.cFileName, L"..") == 0) continue;
			NSString *name = [[NSString alloc] initWithCharacters:entry.cFileName
														   length:wcslen(entry.cFileName)];
			NSString *child = name != nil ? [logicalPath stringByAppendingPathComponent:name] : nil;
			if (child == nil || !MADWinRemoveTree(child, outError)) {
				if (child == nil) *outError = ERROR_INVALID_NAME;
				ok = NO;
				break;
			}
		} while (FindNextFileW(find, &entry));
		if (ok) {
			DWORD nextError = GetLastError();
			if (nextError != ERROR_NO_MORE_FILES) {
				*outError = nextError;
				ok = NO;
			}
		}
		FindClose(find);
		if (!ok) {
			free(pattern);
			free(wide);
			return NO;
		}
	}
	free(pattern);
	BOOL removed = RemoveDirectoryW(wide) != 0;
	if (!removed) *outError = GetLastError();
	free(wide);
	return removed;
}
#endif

BOOL MADFileSystemRemoveItemAtPath(NSString *path, NSError * _Nullable __autoreleasing *error) {
	if (path.length == 0) return NO;
#if defined(_WIN32)
	DWORD code = 0;
	if (!MADWinRemoveTree(path, &code)) {
		if (error != NULL) {
			NSString *message = code == ERROR_FILE_NOT_FOUND || code == ERROR_PATH_NOT_FOUND
				? [NSString stringWithFormat:@"\"%@\" couldn't be removed because it doesn't exist.", path]
				: [NSString stringWithFormat:@"\"%@\" couldn't be removed. (Windows error %lu.)",
					path, (unsigned long)code];
			*error = [NSError errorWithDomain: NSCocoaErrorDomain
										 code: (code == ERROR_FILE_NOT_FOUND || code == ERROR_PATH_NOT_FOUND)
											   ? 4 : 512
									 userInfo: @{ NSLocalizedDescriptionKey: message,
												  NSFilePathErrorKey: path }];
		}
		return NO;
	}
	if (error != NULL) *error = nil;
	return YES;
#else
	NSError *localError = nil;
	BOOL removed = [[NSFileManager defaultManager] removeItemAtPath: MADFileSystemNativePath(path)
															  error: &localError];
	if (error != NULL) *error = MADFileSystemErrorSanitizingPath(localError, path);
	return removed;
#endif
}

BOOL MADFileSystemCopyItemAtPath(NSString *source,
								 NSString *destination,
								 NSError * _Nullable __autoreleasing *error) {
	if (source.length == 0 || destination.length == 0) return NO;
	NSError *localError = nil;
	BOOL copied = [[NSFileManager defaultManager] copyItemAtPath: MADFileSystemNativePath(source)
														  toPath: MADFileSystemNativePath(destination)
														   error: &localError];
	if (error != NULL) {
		*error = MADFileSystemErrorSanitizingPath(
			MADFileSystemErrorSanitizingPath(localError, source), destination);
	}
	return copied;
}

BOOL MADFileSystemMoveItemAtPath(NSString *source,
								 NSString *destination,
								 NSError * _Nullable __autoreleasing *error) {
	if (source.length == 0 || destination.length == 0) return NO;
	NSError *localError = nil;
	BOOL moved = [[NSFileManager defaultManager] moveItemAtPath: MADFileSystemNativePath(source)
														 toPath: MADFileSystemNativePath(destination)
														  error: &localError];
	if (error != NULL) {
		*error = MADFileSystemErrorSanitizingPath(
			MADFileSystemErrorSanitizingPath(localError, source), destination);
	}
	return moved;
}

BOOL MADFileSystemSetAttributesAtPath(NSString *path,
									  NSDictionary<NSString *, id> *attributes,
									  NSError * _Nullable __autoreleasing *error) {
	if (path.length == 0) return NO;
	NSError *localError = nil;
	BOOL applied = [[NSFileManager defaultManager] setAttributes: attributes
													ofItemAtPath: MADFileSystemNativePath(path)
														   error: &localError];
	if (error != NULL) *error = MADFileSystemErrorSanitizingPath(localError, path);
	return applied;
}

NSData *MADFileSystemReadDataAtPath(NSString *path, NSError * _Nullable __autoreleasing *error) {
	if (path.length == 0) return nil;
	NSError *localError = nil;
	NSURL *nativeURL = [NSURL fileURLWithPath: MADFileSystemNativePath(path) isDirectory: NO];
	NSData *data = [NSData dataWithContentsOfURL: nativeURL options: 0 error: &localError];
	if (error != NULL) *error = MADFileSystemErrorSanitizingPath(localError, path);
	return data;
}

BOOL MADFileSystemWriteDataToPath(NSString *path, NSData *data, NSError * _Nullable __autoreleasing *error) {
	if (path.length == 0 || data == nil) return NO;
	NSError *localError = nil;
	BOOL written = [data writeToFile: MADFileSystemNativePath(path) options: 0 error: &localError];
	if (error != NULL) *error = MADFileSystemErrorSanitizingPath(localError, path);
	return written;
}

NSDictionary<NSString *, id> *MADFileSystemDictionaryWithContentsOfFile(NSString *path) {
	if (path.length == 0) return nil;
	id object = [NSDictionary dictionaryWithContentsOfFile: MADFileSystemNativePath(path)];
	return [object isKindOfClass: [NSDictionary class]] ? object : nil;
}

BOOL MADFileSystemWriteDictionaryToFile(NSDictionary<NSString *, id> *dictionary, NSString *path) {
	if (dictionary == nil || path.length == 0) return NO;
	return [dictionary writeToFile: MADFileSystemNativePath(path) atomically: NO];
}

BOOL MADFileSystemCreateEmptyFileAtPath(NSString *path) {
	if (path.length == 0) return NO;
#if defined(_WIN32)
	wchar_t *wide = MADWinLongPathCopy(path);
	if (wide == NULL) return NO;
	int descriptor = _wopen(wide, _O_WRONLY | _O_CREAT | _O_TRUNC | _O_BINARY, _S_IREAD | _S_IWRITE);
	free(wide);
	if (descriptor < 0) return NO;
	_close(descriptor);
	return YES;
#else
	return [[NSFileManager defaultManager] createFileAtPath: MADFileSystemNativePath(path)
												  contents: nil
												attributes: nil];
#endif
}

static const unsigned long MADFileSystemWinInvalidParameter = 87;
static const unsigned long MADFileSystemWinAlreadyExists = 183;

static NSError *MADFileSystemAtomicWriteError(NSString *path, int code, unsigned long windowsCode) {
	NSString *message = nil;
#if defined(_WIN32)
	if (windowsCode != 0) {
		message = [NSString stringWithFormat:@"The file could not be written (Windows error %lu).", windowsCode];
	}
#else
	(void)windowsCode;
	if (code != 0) {
		message = [NSString stringWithFormat:@"The file could not be written: %s.", strerror(code)];
	}
#endif
	if (message == nil) message = @"The file could not be written.";
	return [NSError errorWithDomain: NSCocoaErrorDomain
							   code: 512
						   userInfo: @{ NSLocalizedDescriptionKey: message,
										NSFilePathErrorKey: path ?: @"" }];
}

BOOL MADFileSystemWriteDataAtomicallyToPath(NSString *path, NSData *data, NSError * _Nullable __autoreleasing *error) {
	if (path.length == 0 || data == nil) {
		if (error) *error = MADFileSystemAtomicWriteError(path, EINVAL, MADFileSystemWinInvalidParameter);
		return NO;
	}
	NSURL *destinationURL = [NSURL fileURLWithPath:path isDirectory:NO];
	if (destinationURL == nil) {
		if (error) *error = MADFileSystemAtomicWriteError(path, EINVAL, MADFileSystemWinInvalidParameter);
		return NO;
	}
	for (int attempt = 0; attempt < 32; attempt++) {
		NSURL *stagingURL = [MADURLFactory newStagingSiblingURLBesideURL:destinationURL
																  purpose:MADStagingSiblingPurposeAtomicWrite
															   identifier:NSUUID.UUID.UUIDString];
		if (stagingURL == nil || stagingURL.path.length == 0) {
			if (error) *error = MADFileSystemAtomicWriteError(path, EINVAL, MADFileSystemWinInvalidParameter);
			return NO;
		}
		NSString *stagingPath = stagingURL.path;
#if defined(_WIN32)
		wchar_t *wideStaging = MADWinLongPathCopy(stagingPath);
		if (wideStaging == NULL) {
			if (error) *error = MADFileSystemAtomicWriteError(path, EINVAL, MADFileSystemWinInvalidParameter);
			return NO;
		}
		int descriptor = _wopen(wideStaging, _O_WRONLY | _O_CREAT | _O_EXCL | _O_BINARY,
								_S_IREAD | _S_IWRITE);
		int openError = descriptor < 0 ? errno : 0;
		DWORD openWindowsError = descriptor < 0 ? (DWORD)GetLastError() : 0;
		if (descriptor < 0) {
			free(wideStaging);
			if (openError == EEXIST || openWindowsError == ERROR_FILE_EXISTS ||
				openWindowsError == ERROR_ALREADY_EXISTS) continue;
			if (error) *error = MADFileSystemAtomicWriteError(path, openError, openWindowsError);
			return NO;
		}
		const uint8_t *bytes = data.bytes;
		NSUInteger remaining = data.length;
		BOOL ok = YES;
		int writeErrno = 0;
		while (remaining > 0) {
			unsigned int chunk = (unsigned int)MIN(remaining, (NSUInteger)0x7fffffff);
			int written = _write(descriptor, bytes, chunk);
			if (written <= 0) { ok = NO; writeErrno = errno; break; }
			bytes += written;
			remaining -= (NSUInteger)written;
		}
		if (ok && _commit(descriptor) != 0) { ok = NO; writeErrno = errno; }
		if (_close(descriptor) != 0 && ok) { ok = NO; writeErrno = errno; }
		if (!ok) {
			_wunlink(wideStaging);
			free(wideStaging);
			if (error) *error = MADFileSystemAtomicWriteError(path, writeErrno, 0);
			return NO;
		}
		wchar_t *wideDestination = MADWinLongPathCopy(path);
		if (wideDestination == NULL) {
			_wunlink(wideStaging);
			free(wideStaging);
			if (error) *error = MADFileSystemAtomicWriteError(path, EINVAL, MADFileSystemWinInvalidParameter);
			return NO;
		}
		BOOL replaced = MoveFileExW(wideStaging, wideDestination,
									MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
		DWORD replaceError = replaced ? 0 : GetLastError();
		free(wideStaging);
		free(wideDestination);
		if (!replaced) {
			if (error) *error = MADFileSystemAtomicWriteError(path, EIO, replaceError);
			return NO;
		}
		return YES;
#else
		int descriptor = -1;
		do {
			descriptor = open(stagingPath.fileSystemRepresentation,
							  O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0666);
		} while (descriptor < 0 && errno == EINTR);
		if (descriptor < 0) {
			int openError = errno;
			if (openError == EEXIST) continue;
			if (error) *error = MADFileSystemAtomicWriteError(path, openError, 0);
			return NO;
		}
		const uint8_t *bytes = data.bytes;
		NSUInteger remaining = data.length;
		BOOL ok = YES;
		int writeErrno = 0;
		while (remaining > 0) {
			ssize_t written = write(descriptor, bytes, remaining);
			if (written < 0) {
				if (errno == EINTR) continue;
				ok = NO; writeErrno = errno; break;
			}
			if (written == 0) { ok = NO; writeErrno = EIO; break; }
			bytes += written;
			remaining -= (NSUInteger)written;
		}
		if (ok && fsync(descriptor) != 0) { ok = NO; writeErrno = errno; }
		if (close(descriptor) != 0 && ok) { ok = NO; writeErrno = errno; }
		if (!ok) {
			unlink(stagingPath.fileSystemRepresentation);
			if (error) *error = MADFileSystemAtomicWriteError(path, writeErrno, 0);
			return NO;
		}
		if (rename(stagingPath.fileSystemRepresentation, path.fileSystemRepresentation) != 0) {
			int replaceError = errno;
			unlink(stagingPath.fileSystemRepresentation);
			if (error) *error = MADFileSystemAtomicWriteError(path, replaceError, 0);
			return NO;
		}
		return YES;
#endif
	}
	if (error) *error = MADFileSystemAtomicWriteError(path, EEXIST, MADFileSystemWinAlreadyExists);
	return NO;
}

BOOL MADFileSystemReplaceFileAtomicallyFromPath(NSString *sourcePath,
												 NSString *destinationPath,
												 NSError * _Nullable __autoreleasing * _Nullable error) {
	if (sourcePath.length == 0 || destinationPath.length == 0) {
		if (error) *error = MADFileSystemAtomicWriteError(destinationPath, EINVAL, MADFileSystemWinInvalidParameter);
		return NO;
	}
#if defined(_WIN32)
	wchar_t *source = MADWinLongPathCopy(sourcePath);
	wchar_t *destination = MADWinLongPathCopy(destinationPath);
	if (source == NULL || destination == NULL) {
		free(source);
		free(destination);
		if (error) *error = MADFileSystemAtomicWriteError(destinationPath, EINVAL, MADFileSystemWinInvalidParameter);
		return NO;
	}
	BOOL replaced = MoveFileExW(source, destination,
								MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
	unsigned long code = replaced ? 0 : (unsigned long)GetLastError();
	free(source);
	free(destination);
	if (!replaced) {
		if (error) {
			*error = [NSError errorWithDomain: NSCocoaErrorDomain
										 code: 512
									 userInfo: @{ NSLocalizedDescriptionKey:
				[NSString stringWithFormat: @"The output could not replace the destination (Windows error %lu).", code],
				NSFilePathErrorKey: destinationPath ?: @"" }];
		}
		return NO;
	}
	return YES;
#else
	if (rename(sourcePath.fileSystemRepresentation, destinationPath.fileSystemRepresentation) != 0) {
		int code = errno;
		if (error) *error = MADFileSystemAtomicWriteError(destinationPath, code, 0);
		return NO;
	}
	return YES;
#endif
}


BOOL MADFileSystemPublishFileExclusivelyFromPath(NSString *sourcePath,
												 NSString *destinationPath,
												 NSError * _Nullable __autoreleasing * _Nullable error) {
	if (sourcePath.length == 0 || destinationPath.length == 0) {
		if (error) {
			*error = [NSError errorWithDomain: NSCocoaErrorDomain code: 512
									 userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"The publish path is missing.", @"Exclusive publish error when no path is supplied."),
												  NSFilePathErrorKey: destinationPath ?: @"" }];
		}
		return NO;
	}
#if defined(_WIN32)
	wchar_t *source = MADWinLongPathCopy(sourcePath);
	wchar_t *destination = MADWinLongPathCopy(destinationPath);
	BOOL published = source != NULL && destination != NULL &&
		MoveFileExW(source, destination, MOVEFILE_WRITE_THROUGH) != 0;
	DWORD code = published ? 0 : GetLastError();
	free(source);
	free(destination);
	if (!published) {
		if (error) {
			BOOL exists = (code == ERROR_ALREADY_EXISTS || code == ERROR_FILE_EXISTS);
			NSString *message = exists
				? [NSString stringWithFormat: @"The destination '%@' already exists.", destinationPath]
				: [NSString stringWithFormat: @"The output could not be published (Windows error %lu).", (unsigned long)code];
			*error = [NSError errorWithDomain: NSCocoaErrorDomain code: exists ? 516 : 512
									 userInfo: @{ NSLocalizedDescriptionKey: message,
												  NSFilePathErrorKey: destinationPath }];
		}
		return NO;
	}
	return YES;
#else
	const char *from = sourcePath.fileSystemRepresentation;
	const char *to = destinationPath.fileSystemRepresentation;
	if (from == NULL || to == NULL) {
		if (error) {
			*error = [NSError errorWithDomain: NSCocoaErrorDomain code: 512
									 userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"The publish path could not be encoded.", @"Exclusive publish error when a path cannot be encoded."),
												  NSFilePathErrorKey: destinationPath }];
		}
		return NO;
	}
	BOOL published = NO;
	int failure = 0;
#if defined(__APPLE__)
	if (renamex_np(from, to, RENAME_EXCL) == 0) published = YES;
	else failure = errno;
#elif defined(__linux__) && defined(SYS_renameat2) && defined(AT_FDCWD)
	if (syscall(SYS_renameat2, AT_FDCWD, from, AT_FDCWD, to, 1) == 0) published = YES;
	else {
		failure = errno;
		if (failure == ENOSYS || failure == EINVAL || failure == ENOTSUP || failure == EOPNOTSUPP) {
			if (link(from, to) == 0) {
				if (unlink(from) == 0) {
					published = YES;
				} else {
					failure = errno;
					(void)unlink(to);
				}
			} else {
				failure = errno;
			}
		}
	}
#else
	if (link(from, to) == 0) {
		if (unlink(from) == 0) {
			published = YES;
		} else {
			failure = errno;
			(void)unlink(to);
		}
	} else {
		failure = errno;
	}
#endif
	if (!published) {
		if (error) {
			BOOL exists = (failure == EEXIST);
			NSString *message = exists
				? [NSString stringWithFormat: @"The destination '%@' already exists.", destinationPath]
				: [NSString stringWithFormat: @"The output could not be published at '%@': %s.",
					destinationPath, failure != 0 ? strerror(failure) : "unknown error"];
			*error = [NSError errorWithDomain: NSCocoaErrorDomain code: exists ? 516 : 512
									 userInfo: @{ NSLocalizedDescriptionKey: message,
												  NSFilePathErrorKey: destinationPath }];
		}
		return NO;
	}
	return YES;
#endif
}
