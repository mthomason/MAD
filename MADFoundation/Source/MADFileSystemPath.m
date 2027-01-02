//
//  MADFileSystemPath.m
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADFileSystemPath.h"
#import "MADURLFactory.h"

#import <Foundation/NSArray.h>
#import <MADFoundation/madlog.h>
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
#include <sys/stat.h>
#include <unistd.h>
#endif
#if defined(__linux__)
#include <sys/syscall.h>
#endif

#if defined(_WIN32)
#include "MADWindowsSecurity.h"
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

@interface MADFileSystemOwnedFile ()
- (BOOL)mad_writeData:(NSData *)data errorPath:(NSString *)errorPath error:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (BOOL)mad_synchronizeWithErrorPath:(NSString *)errorPath error:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (BOOL)mad_applyPermissionPolicyForDestination:(NSString *)destinationPath
										privacy:(MADFileSystemWritePrivacy)privacy
										  error:(NSError * _Nullable __autoreleasing * _Nullable)error;
@end

#if defined(_WIN32)
typedef struct {
	BOOLEAN ReplaceIfExists;
	BYTE reserved[3];
	HANDLE RootDirectory;
	DWORD FileNameLength;
	WCHAR FileName[1];
} MADFileSystemRenameInfo;

typedef struct {
	BOOLEAN DeleteFile;
} MADFileSystemDispositionInfo;

static BOOL MADFileSystemWindowsIdentityOfHandle(HANDLE handle,
												 DWORD *volumeSerial,
												 DWORD *fileIndexHigh,
												 DWORD *fileIndexLow) {
	BY_HANDLE_FILE_INFORMATION info;
	if (handle == INVALID_HANDLE_VALUE || handle == NULL) return NO;
	if (!GetFileInformationByHandle(handle, &info)) return NO;
	if (volumeSerial != NULL) *volumeSerial = info.dwVolumeSerialNumber;
	if (fileIndexHigh != NULL) *fileIndexHigh = info.nFileIndexHigh;
	if (fileIndexLow != NULL) *fileIndexLow = info.nFileIndexLow;
	return YES;
}

static BOOL MADFileSystemWindowsMarkDeleted(HANDLE handle) {
	if (handle == INVALID_HANDLE_VALUE || handle == NULL) return NO;
	MADFileSystemDispositionInfo disposition;
	disposition.DeleteFile = TRUE;
	return SetFileInformationByHandle(handle, FileDispositionInfo,
									   &disposition, sizeof(disposition)) != 0;
}

static BOOL MADFileSystemWindowsRenameHandle(HANDLE handle,
											 NSString *destinationPath,
											 BOOL replaceExisting,
											 DWORD *outCode) {
	if (outCode != NULL) *outCode = 0;
	if (handle == INVALID_HANDLE_VALUE || handle == NULL || destinationPath.length == 0) {
		if (outCode != NULL) *outCode = ERROR_INVALID_PARAMETER;
		return NO;
	}
	wchar_t *wide = MADWinLongPathCopy(destinationPath);
	if (wide == NULL) {
		if (outCode != NULL) *outCode = ERROR_INVALID_PARAMETER;
		return NO;
	}
	size_t nameLength = wcslen(wide);
	size_t nameBytes = nameLength * sizeof(WCHAR);
	size_t bufferSize = offsetof(MADFileSystemRenameInfo, FileName) + nameBytes + sizeof(WCHAR) + 8;
	MADFileSystemRenameInfo *info = calloc(1, bufferSize);
	if (info == NULL) {
		free(wide);
		if (outCode != NULL) *outCode = ERROR_NOT_ENOUGH_MEMORY;
		return NO;
	}
	info->ReplaceIfExists = replaceExisting ? TRUE : FALSE;
	info->RootDirectory = NULL;
	info->FileNameLength = (DWORD)nameBytes;
	memcpy(info->FileName, wide, nameBytes);
	BOOL renamed = SetFileInformationByHandle(handle, FileRenameInfo, info, (DWORD)bufferSize) != 0;
	DWORD code = renamed ? 0 : GetLastError();
	free(info);
	free(wide);
	if (outCode != NULL) *outCode = code;
	return renamed;
}

/// 0 = path absent, 1 = path is this owned object, 2 = path is a different
/// object, -1 = the path could not be inspected (outError has the code).
static int MADFileSystemWindowsPathRelation(HANDLE handle,
											 DWORD volumeSerial,
											 DWORD fileIndexHigh,
											 DWORD fileIndexLow,
											 NSString *path,
											 DWORD *outError) {
	if (outError != NULL) *outError = 0;
	wchar_t *wide = MADWinLongPathCopy(path);
	if (wide == NULL) {
		if (outError != NULL) *outError = ERROR_INVALID_PARAMETER;
		return -1;
	}
	HANDLE probe = CreateFileW(wide, FILE_READ_ATTRIBUTES,
							   FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
							   NULL, OPEN_EXISTING,
							   FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
	DWORD code = probe == INVALID_HANDLE_VALUE ? GetLastError() : 0;
	free(wide);
	if (probe == INVALID_HANDLE_VALUE) {
		if (code == ERROR_FILE_NOT_FOUND || code == ERROR_PATH_NOT_FOUND || code == ERROR_INVALID_NAME) {
			return 0;
		}
		if (outError != NULL) *outError = code;
		return -1;
	}
	DWORD probeVolume = 0, probeHigh = 0, probeLow = 0;
	BOOL identified = MADFileSystemWindowsIdentityOfHandle(probe, &probeVolume, &probeHigh, &probeLow);
	DWORD identifyError = identified ? 0 : GetLastError();
	CloseHandle(probe);
	if (!identified) {
		if (outError != NULL) *outError = identifyError;
		return -1;
	}
	if (probeVolume == volumeSerial && probeHigh == fileIndexHigh && probeLow == fileIndexLow) {
		return 1;
	}
	return 2;
}
#else
static BOOL MADFileSystemPOSIXPathMatchesDescriptor(int descriptor, NSString *path) {
	struct stat descriptorStat;
	struct stat pathStat;
	if (descriptor < 0 || path.length == 0) return NO;
	if (fstat(descriptor, &descriptorStat) != 0 || !S_ISREG(descriptorStat.st_mode)) return NO;
	const char *filesystemPath = path.fileSystemRepresentation;
	if (filesystemPath == NULL || lstat(filesystemPath, &pathStat) != 0) return NO;
	return S_ISREG(pathStat.st_mode) &&
		pathStat.st_dev == descriptorStat.st_dev &&
		pathStat.st_ino == descriptorStat.st_ino;
}

static BOOL MADFileSystemPOSIXRemoveIfMatchesDescriptor(int descriptor, const char *filesystemPath) {
	struct stat descriptorStat;
	struct stat pathStat;
	if (descriptor < 0 || filesystemPath == NULL) return NO;
	if (fstat(descriptor, &descriptorStat) != 0 || !S_ISREG(descriptorStat.st_mode)) return NO;
	if (lstat(filesystemPath, &pathStat) != 0) return NO;
	if (!S_ISREG(pathStat.st_mode) ||
		pathStat.st_dev != descriptorStat.st_dev || pathStat.st_ino != descriptorStat.st_ino) {
		return NO;
	}
	return unlink(filesystemPath) == 0;
}

#if defined(MAD_TEST_HOOKS) && MAD_TEST_HOOKS
static BOOL MADFileSystemTestHookEnabled(const char *name) {
	const char *value = getenv(name);
	return value != NULL && value[0] != '\0' && strcmp(value, "0") != 0;
}
#endif

/// Publishes the retained descriptor as an exclusive no-replace destination.
/// The link/unlink fallback rolls back the destination only while it still is
/// the hard link to our retained inode; an intervening replacement is
/// preserved.  Returns 0 on success or -1 with errno set.
static int MADFileSystemPOSIXPublishExclusive(int descriptor,
											  NSString *sourcePath,
											  NSString *destinationPath) {
	const char *from = sourcePath.fileSystemRepresentation;
	const char *to = destinationPath.fileSystemRepresentation;
	if (from == NULL || to == NULL) { errno = EINVAL; return -1; }
	struct stat sourceStat;
	if (fstat(descriptor, &sourceStat) != 0) return -1;
#if defined(__APPLE__)
	BOOL forceFallback = NO;
#if defined(MAD_TEST_HOOKS) && MAD_TEST_HOOKS
	forceFallback = MADFileSystemTestHookEnabled("MAD_TEST_EXCLUSIVE_FALLBACK");
#endif
	if (!forceFallback) {
		if (renamex_np(from, to, RENAME_EXCL) == 0) return 0;
		int code = errno;
		if (code == EEXIST) { errno = EEXIST; return -1; }
		if (code != ENOSYS && code != EINVAL && code != ENOTSUP && code != EOPNOTSUPP) {
			errno = code;
			return -1;
		}
	}
#elif defined(__linux__) && defined(SYS_renameat2) && defined(AT_FDCWD)
	BOOL forceFallback = NO;
#if defined(MAD_TEST_HOOKS) && MAD_TEST_HOOKS
	forceFallback = MADFileSystemTestHookEnabled("MAD_TEST_EXCLUSIVE_FALLBACK");
#endif
	if (!forceFallback) {
		if (syscall(SYS_renameat2, AT_FDCWD, from, AT_FDCWD, to, 1) == 0) return 0;
		int code = errno;
		if (code == EEXIST) { errno = EEXIST; return -1; }
		if (code != ENOSYS && code != EINVAL && code != ENOTSUP && code != EOPNOTSUPP) {
			errno = code;
			return -1;
		}
	}
#endif
	if (link(from, to) != 0) return -1;
#if defined(MAD_TEST_HOOKS) && MAD_TEST_HOOKS
	const char *replacement = getenv("MAD_TEST_EXCLUSIVE_FALLBACK_REPLACEMENT");
	if (replacement != NULL && replacement[0] != '\0' &&
		MADFileSystemTestHookEnabled("MAD_TEST_EXCLUSIVE_FALLBACK_REPLACE_DEST")) {
		// Deterministic test intervention: replace the destination hard link
		// with a distinct object after link() and before source unlink().
		(void)rename(replacement, to);
	}
#endif
	BOOL failSourceUnlink = NO;
#if defined(MAD_TEST_HOOKS) && MAD_TEST_HOOKS
	failSourceUnlink = MADFileSystemTestHookEnabled("MAD_TEST_EXCLUSIVE_FALLBACK_FAIL_SOURCE_UNLINK");
#endif
	int sourceUnlinkError = 0;
	if (failSourceUnlink) {
		sourceUnlinkError = EACCES;
	} else if (unlink(from) != 0) {
		sourceUnlinkError = errno;
	}
	if (sourceUnlinkError != 0) {
		// Roll back only the exact inode link this call created.  If the
		// destination was replaced, leave the replacement untouched.
		struct stat destinationStat;
		if (lstat(to, &destinationStat) == 0 &&
			S_ISREG(destinationStat.st_mode) &&
			destinationStat.st_dev == sourceStat.st_dev &&
			destinationStat.st_ino == sourceStat.st_ino) {
			(void)unlink(to);
		}
		errno = sourceUnlinkError;
		return -1;
	}
	return 0;
}
#endif

static NSError *MADFileSystemOwnedFileError(NSString *path, NSInteger code, NSString *message) {
	return [NSError errorWithDomain: NSCocoaErrorDomain
							   code: code
						   userInfo: @{ NSLocalizedDescriptionKey: message ?: @"The file operation failed.",
										NSFilePathErrorKey: path ?: @"" }];
}

BOOL MADFileSystemCaptureFileIdentityForDescriptor(int descriptor,
														 MADFileSystemFileIdentity *identity) {
	if (identity == NULL || descriptor < 0) return NO;
	memset(identity, 0, sizeof(*identity));
#if defined(_WIN32)
	intptr_t raw = _get_osfhandle(descriptor);
	if (raw == -1) return NO;
	HANDLE handle = (HANDLE)raw;
	BY_HANDLE_FILE_INFORMATION info;
	if (!GetFileInformationByHandle(handle, &info)) return NO;
	if ((info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) != 0) return NO;
	identity->volume = (uint64_t)info.dwVolumeSerialNumber;
	identity->fileIndex = ((uint64_t)info.nFileIndexHigh << 32) | (uint64_t)info.nFileIndexLow;
	return YES;
#else
	struct stat info;
	if (fstat(descriptor, &info) != 0 || !S_ISREG(info.st_mode)) return NO;
	identity->volume = (uint64_t)info.st_dev;
	identity->fileIndex = (uint64_t)info.st_ino;
	return YES;
#endif
}

BOOL MADFileSystemRemoveSingleFileIfIdentityMatches(NSString *path,
													  MADFileSystemFileIdentity identity,
													  NSError * _Nullable __autoreleasing * _Nullable error) {
	if (error != NULL) *error = nil;
	if (path.length == 0) return YES;
#if defined(_WIN32)
	wchar_t *wide = MADWinLongPathCopy(path);
	if (wide == NULL) {
		if (error != NULL) *error = MADFileSystemOwnedFileError(path, 512,
			@"The staging path could not be encoded.");
		return NO;
	}
	HANDLE handle = CreateFileW(wide, DELETE | FILE_READ_ATTRIBUTES | SYNCHRONIZE,
								FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
								NULL, OPEN_EXISTING,
								FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
	DWORD code = handle == INVALID_HANDLE_VALUE ? GetLastError() : 0;
	free(wide);
	if (handle == INVALID_HANDLE_VALUE) {
		if (code == ERROR_FILE_NOT_FOUND || code == ERROR_PATH_NOT_FOUND) return YES;
		if (error != NULL) {
			*error = MADFileSystemOwnedFileError(path, 512,
				[NSString stringWithFormat: @"The staging file could not be inspected; it was preserved (Windows error %lu).",
					(unsigned long)code]);
		}
		return NO;
	}
	BY_HANDLE_FILE_INFORMATION info;
	BOOL identified = GetFileInformationByHandle(handle, &info);
	DWORD identityError = identified ? 0 : GetLastError();
	if (!identified ||
		(info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) != 0 ||
		(uint64_t)info.dwVolumeSerialNumber != identity.volume ||
		(((uint64_t)info.nFileIndexHigh << 32) | (uint64_t)info.nFileIndexLow) != identity.fileIndex) {
		CloseHandle(handle);
		if (error != NULL) {
			NSString *message = identified
				? @"The staging file was replaced; it was preserved."
				: [NSString stringWithFormat: @"The staging file could not be identified; it was preserved (Windows error %lu).",
					(unsigned long)identityError];
			*error = MADFileSystemOwnedFileError(path, 512, message);
		}
		return NO;
	}
	MADFileSystemDispositionInfo disposition;
	disposition.DeleteFile = TRUE;
	BOOL deleted = SetFileInformationByHandle(handle, FileDispositionInfo, &disposition, sizeof(disposition)) != 0;
	DWORD deleteError = deleted ? 0 : GetLastError();
	CloseHandle(handle);
	if (!deleted) {
		if (error != NULL) {
			*error = MADFileSystemOwnedFileError(path, 512,
				[NSString stringWithFormat: @"The staging file could not be removed (Windows error %lu).",
					(unsigned long)deleteError]);
		}
		return NO;
	}
	return YES;
#else
	const char *filesystemPath = path.fileSystemRepresentation;
	if (filesystemPath == NULL) {
		if (error != NULL) *error = MADFileSystemOwnedFileError(path, 512,
			@"The staging path could not be encoded.");
		return NO;
	}
	struct stat info;
	if (lstat(filesystemPath, &info) != 0) {
		int code = errno;
		if (code == ENOENT || code == ENOTDIR) return YES;
		if (error != NULL) {
			*error = MADFileSystemOwnedFileError(path, 512,
				[NSString stringWithFormat: @"The staging file could not be inspected: %s.", strerror(code)]);
		}
		return NO;
	}
	if (!S_ISREG(info.st_mode) ||
		(uint64_t)info.st_dev != identity.volume ||
		(uint64_t)info.st_ino != identity.fileIndex) {
		if (error != NULL) *error = MADFileSystemOwnedFileError(path, 512,
			@"The staging file was replaced; it was preserved.");
		return NO;
	}
	if (unlink(filesystemPath) != 0) {
		int code = errno;
		if (error != NULL) {
			*error = MADFileSystemOwnedFileError(path, 512,
				[NSString stringWithFormat: @"The staging file could not be removed: %s.", strerror(code)]);
		}
		return NO;
	}
	return YES;
#endif
}

@implementation MADFileSystemOwnedFile {
	NSString *_path;
	BOOL _finished;
#if defined(_WIN32)
	HANDLE _handle;
	DWORD _volumeSerial;
	DWORD _fileIndexHigh;
	DWORD _fileIndexLow;
#else
	int _descriptor;
	dev_t _device;
	ino_t _inode;
#endif
}

- (instancetype)init {
	if ((self = [super init])) {
#if defined(_WIN32)
		_handle = INVALID_HANDLE_VALUE;
#else
		_descriptor = -1;
#endif
	}
	return self;
}

- (void)dealloc {
	[self close];
}

- (NSString *)path {
	return _path ?: @"";
}

+ (nullable instancetype)createExclusiveEmptyFileAtPath:(NSString *)path
												privacy:(MADFileSystemWritePrivacy)privacy
												  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (path.length == 0) {
		if (error != NULL) *error = MADFileSystemOwnedFileError(path, 512, @"The staging path is missing.");
		return nil;
	}
	if (privacy != MADFileSystemWritePrivacyOrdinary &&
		privacy != MADFileSystemWritePrivacyOwnerOnly) {
		if (error != NULL) *error = MADFileSystemOwnedFileError(path, 512, @"The file privacy policy is invalid.");
		return nil;
	}
#if defined(_WIN32)
	MADWinIdentity identity;
	PSECURITY_DESCRIPTOR securityDescriptor = NULL;
	SECURITY_ATTRIBUTES securityAttributes;
	LPSECURITY_ATTRIBUTES attributesPointer = NULL;
	BOOL haveIdentity = NO;
	if (privacy == MADFileSystemWritePrivacyOwnerOnly) {
		if (!MADWinIdentityInit(&identity)) {
			if (error != NULL) *error = MADFileSystemOwnedFileError(path, 512,
				@"The current Windows user identity could not be read.");
			return nil;
		}
		haveIdentity = YES;
		if (!MADWinMakePrivateSecurityDescriptor(&identity, NO, &securityDescriptor, NULL)) {
			MADWinIdentityFree(&identity);
			if (error != NULL) *error = MADFileSystemOwnedFileError(path, 512,
				@"The private file security could not be prepared.");
			return nil;
		}
		securityAttributes.nLength = sizeof(SECURITY_ATTRIBUTES);
		securityAttributes.lpSecurityDescriptor = securityDescriptor;
		securityAttributes.bInheritHandle = FALSE;
		attributesPointer = &securityAttributes;
	}
	wchar_t *wide = MADWinLongPathCopy(path);
	HANDLE handle = INVALID_HANDLE_VALUE;
	DWORD code = 0;
	if (wide != NULL) {
		handle = CreateFileW(wide, GENERIC_READ | GENERIC_WRITE | DELETE | SYNCHRONIZE,
							 FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
							 attributesPointer, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
		code = handle == INVALID_HANDLE_VALUE ? GetLastError() : 0;
	} else {
		code = ERROR_INVALID_PARAMETER;
	}
	free(wide);
	if (securityDescriptor != NULL) LocalFree(securityDescriptor);
	if (haveIdentity) MADWinIdentityFree(&identity);
	if (handle == INVALID_HANDLE_VALUE) {
		if (error != NULL) {
			BOOL exists = (code == ERROR_FILE_EXISTS || code == ERROR_ALREADY_EXISTS);
			NSString *message = exists
				? [NSString stringWithFormat: @"The destination '%@' already exists.", path]
				: [NSString stringWithFormat: @"The staging file could not be created (Windows error %lu).", (unsigned long)code];
			*error = MADFileSystemOwnedFileError(path, exists ? 516 : 512, message);
		}
		return nil;
	}
	DWORD volume = 0, high = 0, low = 0;
	if (!MADFileSystemWindowsIdentityOfHandle(handle, &volume, &high, &low)) {
		DWORD identityError = GetLastError();
		MADFileSystemWindowsMarkDeleted(handle);
		CloseHandle(handle);
		if (error != NULL) {
			*error = MADFileSystemOwnedFileError(path, 512,
				[NSString stringWithFormat: @"The staging file identity could not be read (Windows error %lu).",
					(unsigned long)identityError]);
		}
		return nil;
	}
	MADFileSystemOwnedFile *file = [[self alloc] init];
	file->_path = [path copy];
	file->_handle = handle;
	file->_volumeSerial = volume;
	file->_fileIndexHigh = high;
	file->_fileIndexLow = low;
	return file;
#else
	int descriptor = -1;
	mode_t mode = privacy == MADFileSystemWritePrivacyOwnerOnly
		? (S_IRUSR | S_IWUSR) : (S_IRUSR | S_IWUSR | S_IRGRP | S_IWGRP | S_IROTH | S_IWOTH);
	const char *filesystemPath = path.fileSystemRepresentation;
	if (filesystemPath == NULL) {
		if (error != NULL) *error = MADFileSystemOwnedFileError(path, 512, @"The staging path could not be encoded.");
		return nil;
	}
	do {
		descriptor = open(filesystemPath,
						  O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, mode);
	} while (descriptor < 0 && errno == EINTR);
	if (descriptor < 0) {
		int code = errno;
		if (error != NULL) {
			if (code == EEXIST) {
				*error = MADFileSystemOwnedFileError(path, 516,
					[NSString stringWithFormat: @"The destination '%@' already exists.", path]);
			} else {
				*error = MADFileSystemOwnedFileError(path, 512,
					[NSString stringWithFormat: @"The staging file could not be created: %s.", strerror(code)]);
			}
		}
		return nil;
	}
	BOOL enforcePrivate = privacy == MADFileSystemWritePrivacyOwnerOnly &&
		fchmod(descriptor, S_IRUSR | S_IWUSR) != 0;
#if defined(MAD_TEST_HOOKS) && MAD_TEST_HOOKS
	if (privacy == MADFileSystemWritePrivacyOwnerOnly &&
		MADFileSystemTestHookEnabled("MAD_TEST_PRIVATE_FCHMOD_FAIL")) {
		errno = EPERM;
		enforcePrivate = YES;
	}
#endif
	if (enforcePrivate) {
		int code = errno;
		(void)MADFileSystemPOSIXRemoveIfMatchesDescriptor(descriptor, filesystemPath);
		close(descriptor);
		if (error != NULL) {
			*error = MADFileSystemOwnedFileError(path, 512,
				[NSString stringWithFormat: @"The staging file permissions could not be established: %s.", strerror(code)]);
		}
		return nil;
	}
	struct stat info;
	if (fstat(descriptor, &info) != 0 || !S_ISREG(info.st_mode)) {
		int code = errno;
		(void)MADFileSystemPOSIXRemoveIfMatchesDescriptor(descriptor, filesystemPath);
		close(descriptor);
		if (error != NULL) {
			*error = MADFileSystemOwnedFileError(path, 512,
				[NSString stringWithFormat: @"The staging file identity could not be read: %s.", strerror(code)]);
		}
		return nil;
	}
	MADFileSystemOwnedFile *file = [[self alloc] init];
	file->_path = [path copy];
	file->_descriptor = descriptor;
	file->_device = info.st_dev;
	file->_inode = info.st_ino;
	return file;
#endif
}

+ (nullable instancetype)openExistingRegularFileAtPath:(NSString *)path
												  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (path.length == 0) {
		if (error != NULL) *error = MADFileSystemOwnedFileError(path, 512, @"The staging path is missing.");
		return nil;
	}
#if defined(_WIN32)
	wchar_t *wide = MADWinLongPathCopy(path);
	if (wide == NULL) {
		if (error != NULL) *error = MADFileSystemOwnedFileError(path, 512, @"The staging path could not be encoded.");
		return nil;
	}
	HANDLE handle = CreateFileW(wide, GENERIC_READ | DELETE | SYNCHRONIZE,
								FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
								NULL, OPEN_EXISTING,
								FILE_ATTRIBUTE_NORMAL | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
	DWORD code = handle == INVALID_HANDLE_VALUE ? GetLastError() : 0;
	free(wide);
	if (handle == INVALID_HANDLE_VALUE) {
		if (error != NULL) {
			*error = MADFileSystemOwnedFileError(path, 512,
				[NSString stringWithFormat: @"The staging file could not be opened (Windows error %lu).",
					(unsigned long)code]);
		}
		return nil;
	}
	BY_HANDLE_FILE_INFORMATION info;
	if (!GetFileInformationByHandle(handle, &info)) {
		DWORD infoError = GetLastError();
		CloseHandle(handle);
		if (error != NULL) {
			*error = MADFileSystemOwnedFileError(path, 512,
				[NSString stringWithFormat: @"The staging file identity could not be read (Windows error %lu).",
					(unsigned long)infoError]);
		}
		return nil;
	}
	if ((info.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) != 0 ||
		(info.dwFileAttributes & FILE_ATTRIBUTE_DEVICE) != 0) {
		CloseHandle(handle);
		if (error != NULL) *error = MADFileSystemOwnedFileError(path, 512,
			@"The staging path is not a regular file.");
		return nil;
	}
	MADFileSystemOwnedFile *file = [[self alloc] init];
	file->_path = [path copy];
	file->_handle = handle;
	file->_volumeSerial = info.dwVolumeSerialNumber;
	file->_fileIndexHigh = info.nFileIndexHigh;
	file->_fileIndexLow = info.nFileIndexLow;
	return file;
#else
	struct stat pathStat;
	const char *filesystemPath = path.fileSystemRepresentation;
	if (filesystemPath == NULL) {
		if (error != NULL) *error = MADFileSystemOwnedFileError(path, 512, @"The staging path could not be encoded.");
		return nil;
	}
	if (lstat(filesystemPath, &pathStat) != 0) {
		int code = errno;
		if (error != NULL) {
			*error = MADFileSystemOwnedFileError(path, 512,
				[NSString stringWithFormat: @"The staging file could not be opened: %s.", strerror(code)]);
		}
		return nil;
	}
	if (!S_ISREG(pathStat.st_mode)) {
		if (error != NULL) *error = MADFileSystemOwnedFileError(path, 512,
			@"The staging path is not a regular file.");
		return nil;
	}
	int descriptor = -1;
	do {
		descriptor = open(filesystemPath, O_RDONLY | O_CLOEXEC | O_NOFOLLOW);
	} while (descriptor < 0 && errno == EINTR);
	if (descriptor < 0) {
		int code = errno;
		if (error != NULL) {
			*error = MADFileSystemOwnedFileError(path, 512,
				[NSString stringWithFormat: @"The staging file could not be opened: %s.", strerror(code)]);
		}
		return nil;
	}
	struct stat descriptorStat;
	if (fstat(descriptor, &descriptorStat) != 0 || !S_ISREG(descriptorStat.st_mode) ||
		descriptorStat.st_dev != pathStat.st_dev || descriptorStat.st_ino != pathStat.st_ino) {
		int code = errno != 0 ? errno : EIO;
		close(descriptor);
		if (error != NULL) {
			*error = MADFileSystemOwnedFileError(path, 512,
				[NSString stringWithFormat: @"The staging file could not be verified: %s.", strerror(code)]);
		}
		return nil;
	}
	MADFileSystemOwnedFile *file = [[self alloc] init];
	file->_path = [path copy];
	file->_descriptor = descriptor;
	file->_device = descriptorStat.st_dev;
	file->_inode = descriptorStat.st_ino;
	return file;
#endif
}

- (BOOL)mad_writeData:(NSData *)data
			errorPath:(NSString *)errorPath
				error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (_finished || data == nil) {
		if (error != NULL) *error = MADFileSystemAtomicWriteError(errorPath, EINVAL, MADFileSystemWinInvalidParameter);
		return NO;
	}
	const uint8_t *bytes = data.bytes;
	NSUInteger remaining = data.length;
#if defined(_WIN32)
	if (_handle == INVALID_HANDLE_VALUE) {
		if (error != NULL) *error = MADFileSystemAtomicWriteError(errorPath, EBADF, 0);
		return NO;
	}
	LARGE_INTEGER zero;
	zero.QuadPart = 0;
	if (!SetFilePointerEx(_handle, zero, NULL, FILE_BEGIN) || !SetEndOfFile(_handle)) {
		DWORD code = GetLastError();
		if (error != NULL) *error = MADFileSystemAtomicWriteError(errorPath, EIO, code);
		return NO;
	}
	while (remaining > 0) {
		DWORD chunk = remaining > 65536 ? 65536 : (DWORD)remaining;
		DWORD written = 0;
		if (!WriteFile(_handle, bytes, chunk, &written, NULL) || written == 0) {
			DWORD code = GetLastError();
			if (code == 0) code = ERROR_WRITE_FAULT;
			if (error != NULL) *error = MADFileSystemAtomicWriteError(errorPath, EIO, code);
			return NO;
		}
		bytes += written;
		remaining -= (NSUInteger)written;
	}
	return YES;
#else
	if (_descriptor < 0) {
		if (error != NULL) *error = MADFileSystemAtomicWriteError(errorPath, EBADF, 0);
		return NO;
	}
	if (ftruncate(_descriptor, 0) != 0 || lseek(_descriptor, 0, SEEK_SET) < 0) {
		int code = errno;
		if (error != NULL) *error = MADFileSystemAtomicWriteError(errorPath, code, 0);
		return NO;
	}
	while (remaining > 0) {
		ssize_t written = write(_descriptor, bytes, remaining);
		if (written < 0) {
			if (errno == EINTR) continue;
			int code = errno;
			if (error != NULL) *error = MADFileSystemAtomicWriteError(errorPath, code, 0);
			return NO;
		}
		if (written == 0) {
			if (error != NULL) *error = MADFileSystemAtomicWriteError(errorPath, EIO, 0);
			return NO;
		}
		bytes += written;
		remaining -= (NSUInteger)written;
	}
	return YES;
#endif
}

- (BOOL)mad_synchronizeWithErrorPath:(NSString *)errorPath
								error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (_finished) {
		if (error != NULL) *error = MADFileSystemAtomicWriteError(errorPath, EBADF, 0);
		return NO;
	}
#if defined(_WIN32)
	if (_handle == INVALID_HANDLE_VALUE || !FlushFileBuffers(_handle)) {
		DWORD code = GetLastError();
		if (code == 0) code = ERROR_WRITE_FAULT;
		if (error != NULL) *error = MADFileSystemAtomicWriteError(errorPath, EIO, code);
		return NO;
	}
	return YES;
#else
	if (_descriptor < 0 || fsync(_descriptor) != 0) {
		int code = errno != 0 ? errno : EIO;
		if (error != NULL) *error = MADFileSystemAtomicWriteError(errorPath, code, 0);
		return NO;
	}
	return YES;
#endif
}

- (BOOL)mad_applyPermissionPolicyForDestination:(NSString *)destinationPath
										privacy:(MADFileSystemWritePrivacy)privacy
										  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
#if defined(_WIN32)
	(void)destinationPath;
	(void)privacy;
	return YES;
#else
	if (_finished || _descriptor < 0) {
		if (error != NULL) *error = MADFileSystemAtomicWriteError(destinationPath, EBADF, 0);
		return NO;
	}
	if (privacy == MADFileSystemWritePrivacyOwnerOnly) {
		// The staging file was already created and checked owner-only before
		// any bytes were written; confirm the mode still holds after the write.
		if (fchmod(_descriptor, S_IRUSR | S_IWUSR) != 0) {
			int code = errno;
			if (error != NULL) {
				*error = MADFileSystemOwnedFileError(destinationPath, 512,
					[NSString stringWithFormat: @"The private file permissions could not be established: %s.", strerror(code)]);
			}
			return NO;
		}
		return YES;
	}
	struct stat existing;
	if (lstat(destinationPath.fileSystemRepresentation, &existing) == 0 &&
		S_ISREG(existing.st_mode)) {
		// Called before and after the content write: the pre-write call keeps
		// restrictive/private modes on the staging file while bytes are written;
		// the post-write call restores set-user-ID/set-group-ID mode bits that
		// an unprivileged write clears.  The result is verified because the
		// filesystem may silently drop a special bit the caller cannot set.
		mode_t existingMode = existing.st_mode & 07777;
		if (fchmod(_descriptor, existingMode) != 0) {
			int code = errno;
			if (error != NULL) {
				*error = MADFileSystemOwnedFileError(destinationPath, 512,
					[NSString stringWithFormat: @"The destination permissions could not be preserved: %s.", strerror(code)]);
			}
			return NO;
		}
		struct stat applied;
		if (fstat(_descriptor, &applied) != 0) {
			int code = errno;
			if (error != NULL) {
				*error = MADFileSystemOwnedFileError(destinationPath, 512,
					[NSString stringWithFormat: @"The destination permissions could not be verified: %s.", strerror(code)]);
			}
			return NO;
		}
		if ((applied.st_mode & 07777) != existingMode) {
			if (error != NULL) {
				*error = MADFileSystemOwnedFileError(destinationPath, 512,
					[NSString stringWithFormat: @"The destination permissions could not be preserved: the filesystem retained mode %04o instead of %04o.",
						(unsigned)(applied.st_mode & 07777), (unsigned)existingMode]);
			}
			return NO;
		}
	}
	return YES;
#endif
}

- (BOOL)publishExclusivelyToPath:(NSString *)destinationPath
							error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (_finished || destinationPath.length == 0) {
		if (error != NULL) {
			*error = MADFileSystemOwnedFileError(destinationPath, 512,
				NSLocalizedString(@"The publish path is missing.", @"Exclusive publish error when no path is supplied."));
		}
		return NO;
	}
#if defined(_WIN32)
	if (_handle == INVALID_HANDLE_VALUE) {
		if (error != NULL) *error = MADFileSystemAtomicWriteError(destinationPath, EBADF, 0);
		return NO;
	}
	DWORD code = 0;
	if (!MADFileSystemWindowsRenameHandle(_handle, destinationPath, NO, &code)) {
		BOOL exists = (code == ERROR_ALREADY_EXISTS || code == ERROR_FILE_EXISTS);
		if (error != NULL) {
			NSString *message = exists
				? [NSString stringWithFormat: @"The destination '%@' already exists.", destinationPath]
				: [NSString stringWithFormat: @"The output could not be published (Windows error %lu).", (unsigned long)code];
			*error = MADFileSystemOwnedFileError(destinationPath, exists ? 516 : 512, message);
		}
		return NO;
	}
	CloseHandle(_handle);
	_handle = INVALID_HANDLE_VALUE;
	_finished = YES;
	_path = [destinationPath copy];
	return YES;
#else
	if (_descriptor < 0) {
		if (error != NULL) *error = MADFileSystemAtomicWriteError(destinationPath, EBADF, 0);
		return NO;
	}
	if (!MADFileSystemPOSIXPathMatchesDescriptor(_descriptor, _path)) {
		if (error != NULL) {
			*error = MADFileSystemOwnedFileError(destinationPath, 512,
				@"The staging file was replaced; it was preserved.");
		}
		return NO;
	}
	if (MADFileSystemPOSIXPublishExclusive(_descriptor, _path, destinationPath) != 0) {
		int failure = errno;
		if (error != NULL) {
			BOOL exists = (failure == EEXIST);
			NSString *message = exists
				? [NSString stringWithFormat: @"The destination '%@' already exists.", destinationPath]
				: [NSString stringWithFormat: @"The output could not be published at '%@': %s.",
					destinationPath, failure != 0 ? strerror(failure) : "unknown error"];
			*error = MADFileSystemOwnedFileError(destinationPath, exists ? 516 : 512, message);
		}
		return NO;
	}
	close(_descriptor);
	_descriptor = -1;
	_finished = YES;
	_path = [destinationPath copy];
	return YES;
#endif
}

- (BOOL)publishReplacingPath:(NSString *)destinationPath
					   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (_finished || destinationPath.length == 0) {
		if (error != NULL) *error = MADFileSystemAtomicWriteError(destinationPath, EINVAL, MADFileSystemWinInvalidParameter);
		return NO;
	}
#if defined(_WIN32)
	if (_handle == INVALID_HANDLE_VALUE) {
		if (error != NULL) *error = MADFileSystemAtomicWriteError(destinationPath, EBADF, 0);
		return NO;
	}
	DWORD code = 0;
	if (!MADFileSystemWindowsRenameHandle(_handle, destinationPath, YES, &code)) {
		if (error != NULL) *error = MADFileSystemAtomicWriteError(destinationPath, EIO, code);
		return NO;
	}
	CloseHandle(_handle);
	_handle = INVALID_HANDLE_VALUE;
	_finished = YES;
	_path = [destinationPath copy];
	return YES;
#else
	if (_descriptor < 0) {
		if (error != NULL) *error = MADFileSystemAtomicWriteError(destinationPath, EBADF, 0);
		return NO;
	}
	if (!MADFileSystemPOSIXPathMatchesDescriptor(_descriptor, _path)) {
		if (error != NULL) {
			*error = MADFileSystemOwnedFileError(destinationPath, 512,
				@"The staging file was replaced; it was preserved.");
		}
		return NO;
	}
	const char *from = _path.fileSystemRepresentation;
	const char *to = destinationPath.fileSystemRepresentation;
	if (from == NULL || to == NULL) {
		if (error != NULL) *error = MADFileSystemAtomicWriteError(destinationPath, EINVAL, 0);
		return NO;
	}
	if (rename(from, to) != 0) {
		int code = errno;
		if (error != NULL) *error = MADFileSystemAtomicWriteError(destinationPath, code, 0);
		return NO;
	}
	close(_descriptor);
	_descriptor = -1;
	_finished = YES;
	_path = [destinationPath copy];
	return YES;
#endif
}

- (BOOL)removeOwnedFileWithError:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (_finished) {
		if (error != NULL) *error = nil;
		return YES;
	}
#if defined(_WIN32)
	if (_handle == INVALID_HANDLE_VALUE) {
		MADFileSystemFileIdentity savedIdentity;
		savedIdentity.volume = (uint64_t)_volumeSerial;
		savedIdentity.fileIndex = ((uint64_t)_fileIndexHigh << 32) | (uint64_t)_fileIndexLow;
		_finished = YES;
		return MADFileSystemRemoveSingleFileIfIdentityMatches(_path, savedIdentity, error);
	}
	DWORD code = 0;
	int relation = MADFileSystemWindowsPathRelation(_handle, _volumeSerial, _fileIndexHigh,
													_fileIndexLow, _path, &code);
	if (relation == 0) {
		// The owned file is no longer linked at the pathname.  Never touch
		// whatever might appear there later; release only this handle (marking
		// it deleted is harmless for the already-detached object).
		(void)MADFileSystemWindowsMarkDeleted(_handle);
		CloseHandle(_handle);
		_handle = INVALID_HANDLE_VALUE;
		_finished = YES;
		if (error != NULL) *error = nil;
		return YES;
	}
	if (relation < 0) {
		CloseHandle(_handle);
		_handle = INVALID_HANDLE_VALUE;
		_finished = YES;
		if (error != NULL) {
			*error = MADFileSystemOwnedFileError(_path, 512,
				[NSString stringWithFormat: @"The staging file could not be inspected; it was preserved (Windows error %lu).",
					(unsigned long)code]);
		}
		return NO;
	}
	if (relation == 2) {
		CloseHandle(_handle);
		_handle = INVALID_HANDLE_VALUE;
		_finished = YES;
		if (error != NULL) *error = MADFileSystemOwnedFileError(_path, 512,
			@"The staging file was replaced; it was preserved.");
		return NO;
	}
	if (!MADFileSystemWindowsMarkDeleted(_handle)) {
		DWORD deleteError = GetLastError();
		CloseHandle(_handle);
		_handle = INVALID_HANDLE_VALUE;
		_finished = YES;
		if (error != NULL) {
			*error = MADFileSystemOwnedFileError(_path, 512,
				[NSString stringWithFormat: @"The staging file could not be removed (Windows error %lu).",
					(unsigned long)deleteError]);
		}
		return NO;
	}
	CloseHandle(_handle);
	_handle = INVALID_HANDLE_VALUE;
	_finished = YES;
	if (error != NULL) *error = nil;
	return YES;
#else
	if (_descriptor < 0) {
		MADFileSystemFileIdentity savedIdentity;
		savedIdentity.volume = (uint64_t)_device;
		savedIdentity.fileIndex = (uint64_t)_inode;
		_finished = YES;
		return MADFileSystemRemoveSingleFileIfIdentityMatches(_path, savedIdentity, error);
	}
	struct stat descriptorStat;
	struct stat pathStat;
	const char *filesystemPath = _path.fileSystemRepresentation;
	if (fstat(_descriptor, &descriptorStat) != 0 || filesystemPath == NULL) {
		int code = errno != 0 ? errno : EIO;
		close(_descriptor);
		_descriptor = -1;
		_finished = YES;
		if (error != NULL) {
			*error = MADFileSystemOwnedFileError(_path, 512,
				[NSString stringWithFormat: @"The staging file could not be inspected: %s.", strerror(code)]);
		}
		return NO;
	}
	if (lstat(filesystemPath, &pathStat) != 0) {
		int code = errno;
		if (code == ENOENT || code == ENOTDIR) {
			close(_descriptor);
			_descriptor = -1;
			_finished = YES;
			if (error != NULL) *error = nil;
			return YES;
		}
		close(_descriptor);
		_descriptor = -1;
		_finished = YES;
		if (error != NULL) {
			*error = MADFileSystemOwnedFileError(_path, 512,
				[NSString stringWithFormat: @"The staging file could not be inspected: %s.", strerror(code)]);
		}
		return NO;
	}
	if (!S_ISREG(pathStat.st_mode) ||
		pathStat.st_dev != descriptorStat.st_dev || pathStat.st_ino != descriptorStat.st_ino) {
		close(_descriptor);
		_descriptor = -1;
		_finished = YES;
		if (error != NULL) {
			*error = MADFileSystemOwnedFileError(_path, 512,
				@"The staging file was replaced; it was preserved.");
		}
		return NO;
	}
	if (unlink(filesystemPath) != 0) {
		int code = errno;
		close(_descriptor);
		_descriptor = -1;
		_finished = YES;
		if (error != NULL) {
			*error = MADFileSystemOwnedFileError(_path, 512,
				[NSString stringWithFormat: @"The staging file could not be removed: %s.", strerror(code)]);
		}
		return NO;
	}
	close(_descriptor);
	_descriptor = -1;
	_finished = YES;
	if (error != NULL) *error = nil;
	return YES;
#endif
}

- (void)releaseHandlePreservingOwnership {
	if (_finished) return;
#if defined(_WIN32)
	if (_handle != INVALID_HANDLE_VALUE) {
		CloseHandle(_handle);
		_handle = INVALID_HANDLE_VALUE;
	}
#else
	if (_descriptor >= 0) {
		close(_descriptor);
		_descriptor = -1;
	}
#endif
}

- (void)close {
	if (_finished) return;
	_finished = YES;
#if defined(_WIN32)
	if (_handle != INVALID_HANDLE_VALUE) {
		CloseHandle(_handle);
		_handle = INVALID_HANDLE_VALUE;
	}
#else
	if (_descriptor >= 0) {
		close(_descriptor);
		_descriptor = -1;
	}
#endif
}

@end

BOOL MADFileSystemWriteDataAtomicallyToPathWithPrivacy(NSString *path,
														 NSData *data,
														 MADFileSystemWritePrivacy privacy,
														 NSError * _Nullable __autoreleasing *error) {
	if (path.length == 0 || data == nil ||
		(privacy != MADFileSystemWritePrivacyOrdinary && privacy != MADFileSystemWritePrivacyOwnerOnly)) {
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
		NSError *createError = nil;
		MADFileSystemOwnedFile *staging = [MADFileSystemOwnedFile createExclusiveEmptyFileAtPath:stagingURL.path
																						 privacy:privacy
																						   error:&createError];
		if (staging == nil) {
			if (createError.code == 516) continue;
			if (error) *error = createError ?: MADFileSystemAtomicWriteError(path, EIO, 0);
			return NO;
		}
		NSError *failure = nil;
		// Establish the destination's restrictive/private mode before any bytes
		// reach the staging file, then apply it again after the content write:
		// an unprivileged write clears set-user-ID/set-group-ID bits, so only
		// the post-write application can retain them on the published file.
		BOOL ok = [staging mad_applyPermissionPolicyForDestination:path privacy:privacy error:&failure] &&
			[staging mad_writeData:data errorPath:path error:&failure] &&
			[staging mad_applyPermissionPolicyForDestination:path privacy:privacy error:&failure] &&
			[staging mad_synchronizeWithErrorPath:path error:&failure];
#if defined(MAD_TEST_HOOKS) && MAD_TEST_HOOKS
		if (ok) {
			const char *replacement = getenv("MAD_TEST_ATOMIC_REPLACE_STAGING");
			if (replacement != NULL && replacement[0] != '\0') {
				NSString *replacementPath = [NSString stringWithUTF8String:replacement];
				NSString *stagingPath = staging.path;
#if defined(_WIN32)
				wchar_t *wideFrom = MADWinLongPathCopy(replacementPath);
				wchar_t *wideTo = MADWinLongPathCopy(stagingPath);
				if (wideFrom != NULL && wideTo != NULL) {
					(void)MoveFileExW(wideFrom, wideTo, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH);
				}
				free(wideFrom);
				free(wideTo);
#else
				if (replacementPath.length > 0 && stagingPath.length > 0) {
					(void)rename(replacementPath.fileSystemRepresentation, stagingPath.fileSystemRepresentation);
				}
#endif
			}
		}
#endif
		if (ok) ok = [staging publishReplacingPath:path error:&failure];
		if (!ok) {
			NSError *cleanupError = nil;
			(void)[staging removeOwnedFileWithError:&cleanupError];
			if (cleanupError != nil) {
				// Preserve the original failure and its error identity; the
				// cleanup result is recorded in the underlying error when no
				// other underlying detail exists.
				os_log_error(OS_LOG_DEFAULT, "Error: staging cleanup: %s",
						 cleanupError.localizedDescription.UTF8String);
			}
			if (error) *error = failure ?: MADFileSystemAtomicWriteError(path, EIO, 0);
			return NO;
		}
		[staging close];
		if (error) *error = nil;
		return YES;
	}
	if (error) *error = MADFileSystemAtomicWriteError(path, EEXIST, MADFileSystemWinAlreadyExists);
	return NO;
}

BOOL MADFileSystemWriteDataAtomicallyToPath(NSString *path, NSData *data, NSError * _Nullable __autoreleasing *error) {
	return MADFileSystemWriteDataAtomicallyToPathWithPrivacy(path, data, MADFileSystemWritePrivacyOrdinary, error);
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
	NSError *openError = nil;
	MADFileSystemOwnedFile *owned = [MADFileSystemOwnedFile openExistingRegularFileAtPath:sourcePath
																					error:&openError];
	if (owned == nil) {
		if (error) {
			*error = openError ?: [NSError errorWithDomain: NSCocoaErrorDomain code: 512
													 userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"The publish path could not be encoded.", @"Exclusive publish error when a path cannot be encoded."),
																  NSFilePathErrorKey: destinationPath }];
		}
		return NO;
	}
	NSError *publishError = nil;
	BOOL published = [owned publishExclusivelyToPath:destinationPath error:&publishError];
	if (!published) {
		// A failed exclusive publish leaves the source pathname untouched.
		[owned close];
		if (error) *error = publishError;
		return NO;
	}
	[owned close];
	return YES;
}
