//
//  MADDatabaseSqlite3SourceFile.h
//  MADSqlite3
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Read-only inspection of a configured SQLite source path (BUG-112).
//
//  A configured source file is user property: inspecting it must never remove,
//  truncate, recreate or replace it.  This helper only reads metadata with the
//  platform's 64-bit file-length interface (GetFileAttributesExW on Windows,
//  stat/fstat elsewhere) so a >2 GiB source is classified correctly instead of
//  misreporting its length as zero when Foundation's attributes lookup cannot
//  represent it.  Callers decide the user-facing error and must not delete the
//  path on any state.
//
//  The function is a header-only static inline so both MADSqlite3 translation
//  units share one implementation without adding a compiled source file.
//

#ifndef MADSqlite3_MADDatabaseSqlite3SourceFile_h
#define MADSqlite3_MADDatabaseSqlite3SourceFile_h

#import <Foundation/Foundation.h>

#include <errno.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#include <windows.h>
#else
#include <sys/stat.h>
#endif

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MADSQLiteSourceFileState) {
	/// The path names an existing regular file with a non-zero length.
	MADSQLiteSourceFileStateReadable = 0,
	/// No path is configured, or no directory entry exists at the path.
	MADSQLiteSourceFileStateMissing,
	/// The path names an existing regular file of zero bytes.
	MADSQLiteSourceFileStateEmpty,
	/// The path's metadata could not be read (permissions, I/O error,
	/// unrepresentable path, or the test-only metadata failure seam).
	MADSQLiteSourceFileStateInaccessible,
	/// Something exists at the path but it is not a regular file.
	MADSQLiteSourceFileStateNotRegular,
};

/// Inspects `path` without modifying it.  When a non-zero length is observed,
/// `outByteLength` receives it; for every other state it receives 0.  When the
/// state is `MADSQLiteSourceFileStateInaccessible` and the failure can be
/// described, `outFailureDetail` receives a short diagnostic naming the system
/// error; it is nil otherwise.
static inline MADSQLiteSourceFileState MADSQLiteInspectSourceFile(NSString * _Nullable path,
	unsigned long long * _Nullable outByteLength,
	NSString * _Nullable * _Nullable outFailureDetail) {
	if (outByteLength != NULL) *outByteLength = 0;
	if (outFailureDetail != NULL) *outFailureDetail = nil;
	if (path.length == 0) return MADSQLiteSourceFileStateMissing;

#if defined(MAD_TEST_HOOKS)
	// Deterministic seam for tests only: simulate unavailable metadata for
	// every path ("all") or for paths containing the value.  Compiled out of
	// shipping builds, so the environment variable name never reaches them.
	const char *metadataHook = getenv("MAD_TEST_FAIL_SOURCE_FILE_METADATA");
	if (metadataHook != NULL && metadataHook[0] != '\0') {
		const char *utf8Path = path.UTF8String;
		if (strcmp(metadataHook, "all") == 0 ||
			(utf8Path != NULL && strstr(utf8Path, metadataHook) != NULL)) {
			if (outFailureDetail != NULL) *outFailureDetail = @"injected source metadata failure";
			return MADSQLiteSourceFileStateInaccessible;
		}
	}
#endif

	unsigned long long byteLength = 0;

#if defined(_WIN32)
	const char *utf8 = path.UTF8String;
	if (utf8 == NULL) {
		if (outFailureDetail != NULL) *outFailureDetail = @"the path is not valid UTF-8";
		return MADSQLiteSourceFileStateInaccessible;
	}
	int wideCount = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (wideCount <= 0) {
		if (outFailureDetail != NULL) *outFailureDetail = @"the path could not be converted for inspection";
		return MADSQLiteSourceFileStateInaccessible;
	}
	wchar_t *wide = (wchar_t *)malloc(sizeof(wchar_t) * (size_t)wideCount);
	if (wide == NULL) {
		if (outFailureDetail != NULL) *outFailureDetail = @"inspection buffer allocation failed";
		return MADSQLiteSourceFileStateInaccessible;
	}
	if (MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, wideCount) <= 0) {
		free(wide);
		if (outFailureDetail != NULL) *outFailureDetail = @"the path could not be converted for inspection";
		return MADSQLiteSourceFileStateInaccessible;
	}
	WIN32_FILE_ATTRIBUTE_DATA attributeData;
	memset(&attributeData, 0, sizeof(attributeData));
	BOOL inspected = GetFileAttributesExW(wide, GetFileExInfoStandard, &attributeData);
	DWORD inspectionError = inspected ? 0 : GetLastError();
	if (inspected) {
		if ((attributeData.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0 &&
			(attributeData.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) == 0) {
			// Resolve a file symbolic link through its target rather than
			// interpreting the link's own zero length as an empty source.
			HANDLE handle = CreateFileW(wide, 0, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
										NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
			DWORD openError = (handle == INVALID_HANDLE_VALUE) ? GetLastError() : 0;
			if (handle != INVALID_HANDLE_VALUE) {
				BY_HANDLE_FILE_INFORMATION information;
				memset(&information, 0, sizeof(information));
				BOOL gotInfo = GetFileInformationByHandle(handle, &information);
				DWORD infoError = gotInfo ? 0 : GetLastError();
				CloseHandle(handle);
				free(wide);
				if (!gotInfo) {
					if (outFailureDetail != NULL) {
						*outFailureDetail = [NSString stringWithFormat: @"Windows error %lu", (unsigned long)infoError];
					}
					return MADSQLiteSourceFileStateInaccessible;
				}
				if ((information.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
					return MADSQLiteSourceFileStateNotRegular;
				}
				byteLength = ((unsigned long long)information.nFileSizeHigh << 32) | (unsigned long long)information.nFileSizeLow;
				if (outByteLength != NULL) *outByteLength = byteLength;
				return byteLength == 0 ? MADSQLiteSourceFileStateEmpty : MADSQLiteSourceFileStateReadable;
			}
			if (openError != ERROR_FILE_NOT_FOUND && openError != ERROR_PATH_NOT_FOUND) {
				free(wide);
				if (outFailureDetail != NULL) {
					*outFailureDetail = [NSString stringWithFormat: @"Windows error %lu", (unsigned long)openError];
				}
				return MADSQLiteSourceFileStateInaccessible;
			}
			free(wide);
			return MADSQLiteSourceFileStateMissing;
		}
		free(wide);
		if ((attributeData.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
			return MADSQLiteSourceFileStateNotRegular;
		}
		byteLength = ((unsigned long long)attributeData.nFileSizeHigh << 32) | (unsigned long long)attributeData.nFileSizeLow;
	} else {
		free(wide);
		if (inspectionError == ERROR_FILE_NOT_FOUND || inspectionError == ERROR_PATH_NOT_FOUND ||
			inspectionError == ERROR_INVALID_NAME) {
			return MADSQLiteSourceFileStateMissing;
		}
		if (outFailureDetail != NULL) {
			*outFailureDetail = [NSString stringWithFormat: @"Windows error %lu", (unsigned long)inspectionError];
		}
		return MADSQLiteSourceFileStateInaccessible;
	}
#else
	const char *cpath = path.fileSystemRepresentation;
	if (cpath == NULL) {
		if (outFailureDetail != NULL) *outFailureDetail = @"the path could not be converted for inspection";
		return MADSQLiteSourceFileStateInaccessible;
	}
	struct stat fileStat;
	memset(&fileStat, 0, sizeof(fileStat));
	int inspected = -1;
	int inspectionError = 0;
	// Verified-result bindings expose an open descriptor path (/dev/fd/N on
	// Apple, /proc/self/fd/N on Linux).  Inspect that descriptor with fstat
	// instead of a pathname stat, which races on shared /dev/fd nodes.
	const char *fdDigits = NULL;
	if (strncmp(cpath, "/dev/fd/", 8) == 0) fdDigits = cpath + 8;
	else if (strncmp(cpath, "/proc/self/fd/", 14) == 0) fdDigits = cpath + 14;
	if (fdDigits != NULL && fdDigits[0] >= '0' && fdDigits[0] <= '9') {
		char *end = NULL;
		long descriptor = strtol(fdDigits, &end, 10);
		if (end != NULL && *end == '\0' && descriptor >= 0 && descriptor <= INT_MAX) {
			inspected = fstat((int)descriptor, &fileStat);
			if (inspected != 0) inspectionError = errno;
			fdDigits = NULL; // handled as a descriptor; never fall back to pathname stat
			if (inspected != 0) {
				if (outFailureDetail != NULL) {
					*outFailureDetail = [NSString stringWithFormat: @"%s (errno %d)", strerror(inspectionError), inspectionError];
				}
				return MADSQLiteSourceFileStateInaccessible;
			}
		}
	}
	if (fdDigits != NULL || inspected != 0) {
		if (inspected != 0) {
			inspected = stat(cpath, &fileStat);
			if (inspected != 0) inspectionError = errno;
		}
		if (inspected != 0) {
			if (inspectionError == ENOENT || inspectionError == ENOTDIR) {
				return MADSQLiteSourceFileStateMissing;
			}
			if (outFailureDetail != NULL) {
				*outFailureDetail = [NSString stringWithFormat: @"%s (errno %d)", strerror(inspectionError), inspectionError];
			}
			return MADSQLiteSourceFileStateInaccessible;
		}
	}
	if (!S_ISREG(fileStat.st_mode)) {
		return MADSQLiteSourceFileStateNotRegular;
	}
	if (fileStat.st_size < 0) {
		if (outFailureDetail != NULL) *outFailureDetail = @"the file length is negative";
		return MADSQLiteSourceFileStateInaccessible;
	}
	byteLength = (unsigned long long)fileStat.st_size;
#endif

	if (outByteLength != NULL) *outByteLength = byteLength;
	return byteLength == 0 ? MADSQLiteSourceFileStateEmpty : MADSQLiteSourceFileStateReadable;
}

NS_ASSUME_NONNULL_END

#endif
