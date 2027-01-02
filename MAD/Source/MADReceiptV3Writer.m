//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADReceiptV3Writer.m
//  MAD
//
//  Internal receipt-v3 writer and publication lifecycle (R1.0D4).
//  See MADReceiptV3Writer.h for the scope, trusted configuration and commit
//  contract.  No shipping command selects this writer.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#if defined(MAD_TEST_HOOKS)

#import "MADReceiptV3Writer.h"
#import "MADReceiptV3WriterInternal.h"
#import "MADReceiptV3Internal.h"

#import "MADExecutionDefinition.h"
#import "MADDocumentDataProtocol.h"
#import "MADDocumentExecution.h"
#import "MADPublication.h"
#import "MADPublicationReceipt.h"
#import "MADRefreshTelemetry.h"
#import "MADQL/MADQLError.h"

#import <MADFoundation/MADPrivateStorage.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/MADFileSystemPath.h>
#import <MADFoundation/MADStreamingSHA256.h>
#import <MADFoundation/MADSHA256.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADSqlite3/MADDataTableFast.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>

#import <Foundation/NSArray.h>
#import <Foundation/NSData.h>
#import <Foundation/NSDate.h>
#import <Foundation/NSDateFormatter.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSException.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSJSONSerialization.h>
#import <Foundation/NSLocale.h>
#import <Foundation/NSNull.h>
#import <Foundation/NSValue.h>
#import <Foundation/NSPathUtilities.h>
#import <Foundation/NSProcessInfo.h>
#import <Foundation/NSPropertyList.h>
#import <Foundation/NSSet.h>
#import <Foundation/NSString.h>
#import <Foundation/NSTimeZone.h>
#import <Foundation/NSURL.h>

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#include <io.h>
#include <process.h>
#include <share.h>
#include <sys/stat.h>
#include <windows.h>
#define MADV3CloseDescriptor _close
#else
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#define MADV3CloseDescriptor close
#endif

NSString * const MADReceiptV3WriterErrorDomain = @"com.everydayapps.mad.receiptv3writer";
NSString * const MADReceiptV3WriterStageErrorKey = @"MADReceiptV3WriterStage";
NSString * const MADReceiptV3WriterReasonErrorKey = @"MADReceiptV3WriterReason";
NSString * const MADReceiptV3WriterFailureCategoryErrorKey = @"MADReceiptV3WriterFailureCategory";
NSString * const MADReceiptV3WriterPossiblyCommittedErrorKey = @"MADReceiptV3WriterPossiblyCommitted";

static NSString * const MADV3PlaceholderTimestamp = @"0000-00-00T00:00:00Z";
static NSString * const MADV3PlaceholderSHA256 = @"0000000000000000000000000000000000000000000000000000000000000000";

#pragma mark - Errors

static NSError *MADV3Error(MADReceiptV3WriterErrorCode code,
						   NSString *reason,
						   NSString * _Nullable stage,
						   NSString * _Nullable category,
						   NSString *message,
						   NSError * _Nullable underlying) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = message ?: @"The receipt publication could not be completed.";
	if (reason.length > 0) info[MADReceiptV3WriterReasonErrorKey] = reason;
	if (stage.length > 0) info[MADReceiptV3WriterStageErrorKey] = stage;
	if (category.length > 0) info[MADReceiptV3WriterFailureCategoryErrorKey] = category;
	if (underlying != nil) info[NSUnderlyingErrorKey] = underlying;
	return [NSError errorWithDomain:MADReceiptV3WriterErrorDomain code:code userInfo:info];
}

static NSError *MADV3UnconfirmedError(NSString *reason, NSString *stage) {
	NSError *error = MADV3Error(MADReceiptV3WriterErrorUnconfirmedCommit, reason, stage, nil,
		@"The receipt replacement may have been published, but its durability could not be confirmed; inspect the publication before retrying.",
		nil);
	NSMutableDictionary *info = [error.userInfo mutableCopy];
	info[MADReceiptV3WriterPossiblyCommittedErrorKey] = @YES;
	return [NSError errorWithDomain:error.domain code:error.code userInfo:[info copy]];
}

static NSError *MADV3CancelledError(NSString *stage) {
	return MADV3Error(MADReceiptV3WriterErrorCancelled, @"cancelled", stage, @"cancelled",
		@"The receipt publication was cancelled.", nil);
}

static BOOL MADV3EqualStrings(NSString * _Nullable a, NSString * _Nullable b) {
	if (a == nil || b == nil) return NO;
	return [a isEqual:b];
}

static BOOL MADV3EqualObjects(id _Nullable a, id _Nullable b) {
	if (a == nil || b == nil) return NO;
	return [a isEqual:b];
}

#pragma mark - Small helpers

static double MADV3MonotonicSeconds(void) {
#if defined(_WIN32)
	LARGE_INTEGER frequency;
	LARGE_INTEGER counter;
	if (QueryPerformanceFrequency(&frequency) && frequency.QuadPart > 0 &&
		QueryPerformanceCounter(&counter)) {
		return (double)counter.QuadPart / (double)frequency.QuadPart;
	}
	return [NSProcessInfo processInfo].systemUptime;
#else
	struct timespec now;
	if (clock_gettime(CLOCK_MONOTONIC, &now) == 0) {
		return (double)now.tv_sec + (double)now.tv_nsec / 1000000000.0;
	}
	return [NSProcessInfo processInfo].systemUptime;
#endif
}

NSString *MADReceiptV3WriterCanonicalUUID(void) {
	uint8_t bytes[16];
	if (MADPublicationSecureRandomBytes(bytes, sizeof(bytes))) {
		bytes[6] = (uint8_t)((bytes[6] & 0x0F) | 0x40);
		bytes[8] = (uint8_t)((bytes[8] & 0x3F) | 0x80);
		return [NSString stringWithFormat:
			@"%02x%02x%02x%02x-%02x%02x-%02x%02x-%02x%02x-%02x%02x%02x%02x%02x%02x",
			bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
			bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]];
	}
	// Last-resort normalization when the platform secure source is unavailable:
	// force the RFC 4122 version and variant nibbles of a platform UUID.
	NSMutableString *fallback = [NSUUID.UUID.UUIDString.lowercaseString mutableCopy];
	if (fallback.length != 36) return @"00000000-0000-4000-8000-000000000000";
	[fallback replaceCharactersInRange:NSMakeRange(14, 1) withString:@"4"];
	unichar variant = [fallback characterAtIndex:19];
	unichar mapped = (unichar)('8' + ((variant <= '9' ? variant - '0' : (variant | 0x20) - 'a' + 10) & 0x3));
	if (mapped < '8' || mapped > 'b') mapped = '8';
	[fallback replaceCharactersInRange:NSMakeRange(19, 1) withString:[NSString stringWithCharacters:&mapped length:1]];
	return fallback;
}

static NSString *MADV3NewLowercaseUUID(void) {
	return MADReceiptV3WriterCanonicalUUID();
}

static NSDateFormatter *MADV3UTCDateFormatter(void) {
	static NSDateFormatter *formatter;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		formatter = [[NSDateFormatter alloc] init];
		formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
		formatter.timeZone = [NSTimeZone timeZoneWithName:@"UTC"];
		formatter.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss'Z'";
	});
	return formatter;
}

static int64_t MADV3EpochSecondsForDate(NSDate *date) {
	double seconds = floor(date.timeIntervalSince1970);
	if (!isfinite(seconds) || seconds < 0) return -1;
	return (int64_t)seconds;
}

static NSString * _Nullable MADV3UTCStringForDate(NSDate *date) {
	int64_t epoch = MADV3EpochSecondsForDate(date);
	if (epoch < 0) return nil;
	NSDate *truncated = [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)epoch];
	return [MADV3UTCDateFormatter() stringFromDate:truncated];
}

static NSString *MADV3HexStringFromDigest(NSData *digest) {
	if (digest.length != 32) return @"";
	static const char hex[] = "0123456789abcdef";
	const uint8_t *bytes = digest.bytes;
	char out[65];
	for (NSUInteger i = 0; i < 32; i++) {
		out[i * 2] = hex[bytes[i] >> 4];
		out[i * 2 + 1] = hex[bytes[i] & 0x0F];
	}
	out[64] = '\0';
	return [[NSString alloc] initWithBytes:out length:64 encoding:NSASCIIStringEncoding] ?: @"";
}

static NSString *MADV3SHA256Hex(NSData *data) {
	if (data == nil) return @"";
	return MADV3HexStringFromDigest([MADSHA256 digestOfData:data]);
}

static MADReceiptV3JSONNumber *MADV3JSONInt(int64_t value) {
	return [[MADReceiptV3JSONNumber alloc] initWithToken:[NSString stringWithFormat:@"%lld", (long long)value]];
}

static void MADV3Interlock(MADReceiptV3WriterConfiguration *configuration, NSString *stage) {
	if (configuration.interlock != nil) configuration.interlock(stage);
}

static BOOL MADV3Fault(MADReceiptV3WriterConfiguration *configuration, NSString *stage, NSError **error) {
	if (configuration.faultInjector == nil) return NO;
	NSError *injected = nil;
	if (!configuration.faultInjector(stage, &injected)) return NO;
	if (error) {
		NSString *reason = injected.userInfo[MADReceiptV3WriterReasonErrorKey];
		if (![reason isKindOfClass:[NSString class]] || reason.length == 0) reason = @"injected_fault";
		*error = MADV3Error(MADReceiptV3WriterErrorStagingFailed, reason, stage, nil,
			@"An injected fault stopped the publication stage.", injected);
	}
	return YES;
}

static BOOL MADV3Cancelled(MADReceiptV3WriterConfiguration *configuration) {
	return configuration.cancellation != nil && configuration.cancellation();
}

static BOOL MADV3IsLowerHex64(id value) {
	return [value isKindOfClass:[NSString class]] && MADReceiptV3IsLowercaseSHA256Hex((NSString *)value);
}

#pragma mark - File identity and platform primitives

typedef struct {
	uint64_t size;
#if defined(_WIN32)
	uint64_t volumeSerial;
	uint64_t fileIndex;
	uint64_t lastWriteTime;
	uint64_t creationTime;
#else
	uint64_t dev;
	uint64_t ino;
	int64_t mtimeSec;
	int64_t mtimeNsec;
	int64_t ctimeSec;
	int64_t ctimeNsec;
#endif
	BOOL valid;
	BOOL regular;
} MADV3FileIdentity;

static BOOL MADV3IdentityEqual(const MADV3FileIdentity *a, const MADV3FileIdentity *b) {
	if (!a->valid || !b->valid || !a->regular || !b->regular) return NO;
	if (a->size != b->size) return NO;
#if defined(_WIN32)
	return a->volumeSerial == b->volumeSerial && a->fileIndex == b->fileIndex &&
		a->lastWriteTime == b->lastWriteTime && a->creationTime == b->creationTime;
#else
	return a->dev == b->dev && a->ino == b->ino &&
		a->mtimeSec == b->mtimeSec && a->mtimeNsec == b->mtimeNsec &&
		a->ctimeSec == b->ctimeSec && a->ctimeNsec == b->ctimeNsec;
#endif
}

#if defined(_WIN32)
static wchar_t * _Nullable MADV3WidePath(NSString *path) {
	return MADWinLongPathCopy(path);
}
#endif

static MADV3FileIdentity MADV3IdentityFromPathNoFollow(NSString *path);

/// Confirms that every retained map and row database named by the receipt is
/// present as a regular file of the recorded byte length.  Recovery uses this
/// only to refuse mutating auxiliary state for an incomplete publication; it
/// does not claim to verify row contents (readers hash and verify content).
static BOOL MADV3VerifyReferencedFilesPresent(NSURL *cacheDirectory,
											  MADReceiptV3Receipt *receipt,
											  NSError **error) {
	if (cacheDirectory == nil || receipt == nil) return NO;
	NSMutableArray<MADReceiptV3ResultEntry *> *entries = [NSMutableArray arrayWithObject:receipt.rootEntry];
	for (NSString *qid in receipt.nodeQueryIdentifiers) {
		MADReceiptV3ResultEntry *node = receipt.nodeEntries[qid];
		if (node != nil) [entries addObject:node];
	}
	for (MADReceiptV3ResultEntry *entry in entries) {
		for (NSString *name in @[entry.rowFile ?: @"", entry.columnMapFile ?: @""]) {
			if (name.length == 0 || [name rangeOfString:@"/"].location != NSNotFound ||
				[name rangeOfString:@"\\"].location != NSNotFound) {
				if (error) *error = MADV3Error(MADReceiptV3WriterErrorRecoveryRefused, @"referenced_data_missing",
					@"recovery", @"structural_damage",
					@"A receipt references an invalid result file name; auxiliary state was not modified.", nil);
				return NO;
			}
			NSString *path = [cacheDirectory.path stringByAppendingPathComponent:name];
			MADV3FileIdentity identity = MADV3IdentityFromPathNoFollow(path);
			uint64_t expectedSize = [name isEqualToString:entry.rowFile]
				? entry.integrity.rowFileBytes : entry.integrity.columnMapBytes;
			if (!identity.valid || !identity.regular || identity.size != expectedSize) {
				if (error) *error = MADV3Error(MADReceiptV3WriterErrorRecoveryRefused, @"referenced_data_missing",
					@"recovery", @"structural_damage",
					@"A result file referenced by the publication receipt is missing or has an unexpected size; auxiliary state was not modified.", nil);
				return NO;
			}
		}
	}
	return YES;
}

typedef NS_ENUM(NSInteger, MADV3ReceiptFileState) {
	MADV3ReceiptFileMissing = 0,
	MADV3ReceiptFilePresent,
	MADV3ReceiptFileUnreadable,
};

/// Distinguishes an absent receipt from an existing but unreadable or
/// non-regular receipt path.  Recovery and failed-replacement classification
/// must never treat a failed read as confirmation that a receipt is absent.
static MADV3ReceiptFileState MADV3ReadReceiptFile(NSString *path,
												  NSData * _Nullable * _Nullable outData,
												  NSError * _Nullable * _Nullable outError) {
	if (outData != NULL) *outData = nil;
	if (outError != NULL) *outError = nil;
	if (path.length == 0) {
		return MADV3ReceiptFileUnreadable;
	}
#if defined(_WIN32)
	wchar_t *wide = MADV3WidePath(path);
	if (wide == NULL) return MADV3ReceiptFileUnreadable;
	DWORD attributes = GetFileAttributesW(wide);
	free(wide);
	if (attributes == INVALID_FILE_ATTRIBUTES) {
		DWORD code = GetLastError();
		if (code == ERROR_FILE_NOT_FOUND || code == ERROR_PATH_NOT_FOUND) return MADV3ReceiptFileMissing;
		return MADV3ReceiptFileUnreadable;
	}
	if ((attributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) != 0) {
		return MADV3ReceiptFileUnreadable;
	}
#else
	struct stat st;
	if (lstat(path.fileSystemRepresentation, &st) != 0) {
		if (errno == ENOENT || errno == ENOTDIR) return MADV3ReceiptFileMissing;
		return MADV3ReceiptFileUnreadable;
	}
	if (!S_ISREG(st.st_mode)) return MADV3ReceiptFileUnreadable;
#endif
	NSError *readError = nil;
	NSData *data = [NSData dataWithContentsOfURL:[NSURL fileURLWithPath:path] options:0 error:&readError];
	if (data == nil) {
		if (outError != NULL) *outError = readError;
		return MADV3ReceiptFileUnreadable;
	}
	if (outData != NULL) *outData = data;
	return MADV3ReceiptFilePresent;
}

static MADV3FileIdentity MADV3IdentityFromFD(int fd) {
	MADV3FileIdentity identity;
	memset(&identity, 0, sizeof(identity));
#if defined(_WIN32)
	struct _stat64 st;
	if (_fstat64(fd, &st) == 0) {
		identity.size = (uint64_t)st.st_size;
		identity.regular = (st.st_mode & _S_IFREG) != 0;
		HANDLE handle = (HANDLE)_get_osfhandle(fd);
		if (handle != INVALID_HANDLE_VALUE) {
			BY_HANDLE_FILE_INFORMATION info;
			if (GetFileInformationByHandle(handle, &info)) {
				identity.volumeSerial = info.dwVolumeSerialNumber;
				identity.fileIndex = ((uint64_t)info.nFileIndexHigh << 32) | (uint64_t)info.nFileIndexLow;
				identity.lastWriteTime = ((uint64_t)info.ftLastWriteTime.dwHighDateTime << 32) | (uint64_t)info.ftLastWriteTime.dwLowDateTime;
				identity.creationTime = ((uint64_t)info.ftCreationTime.dwHighDateTime << 32) | (uint64_t)info.ftCreationTime.dwLowDateTime;
				identity.valid = YES;
			}
		}
	}
#else
	struct stat st;
	if (fstat(fd, &st) == 0) {
		identity.size = (uint64_t)st.st_size;
		identity.regular = S_ISREG(st.st_mode);
		identity.dev = (uint64_t)st.st_dev;
		identity.ino = (uint64_t)st.st_ino;
#if defined(__APPLE__)
		identity.mtimeSec = (int64_t)st.st_mtimespec.tv_sec;
		identity.mtimeNsec = (int64_t)st.st_mtimespec.tv_nsec;
		identity.ctimeSec = (int64_t)st.st_ctimespec.tv_sec;
		identity.ctimeNsec = (int64_t)st.st_ctimespec.tv_nsec;
#else
		identity.mtimeSec = (int64_t)st.st_mtim.tv_sec;
		identity.mtimeNsec = (int64_t)st.st_mtim.tv_nsec;
		identity.ctimeSec = (int64_t)st.st_ctim.tv_sec;
		identity.ctimeNsec = (int64_t)st.st_ctim.tv_nsec;
#endif
		identity.valid = YES;
	}
#endif
	return identity;
}

static MADV3FileIdentity MADV3IdentityFromPathNoFollow(NSString *path) {
	MADV3FileIdentity identity;
	memset(&identity, 0, sizeof(identity));
	if (path.length == 0) return identity;
#if defined(_WIN32)
	wchar_t *wide = MADV3WidePath(path);
	if (wide == NULL) return identity;
	DWORD attributes = GetFileAttributesW(wide);
	if (attributes == INVALID_FILE_ATTRIBUTES ||
		(attributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0 ||
		(attributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
		free(wide);
		return identity;
	}
	HANDLE handle = CreateFileW(wide, FILE_READ_ATTRIBUTES,
		FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
		NULL, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, NULL);
	free(wide);
	if (handle == INVALID_HANDLE_VALUE) return identity;
	BY_HANDLE_FILE_INFORMATION info;
	if (GetFileInformationByHandle(handle, &info)) {
		identity.size = ((uint64_t)info.nFileSizeHigh << 32) | (uint64_t)info.nFileSizeLow;
		identity.volumeSerial = info.dwVolumeSerialNumber;
		identity.fileIndex = ((uint64_t)info.nFileIndexHigh << 32) | (uint64_t)info.nFileIndexLow;
		identity.lastWriteTime = ((uint64_t)info.ftLastWriteTime.dwHighDateTime << 32) | (uint64_t)info.ftLastWriteTime.dwLowDateTime;
		identity.creationTime = ((uint64_t)info.ftCreationTime.dwHighDateTime << 32) | (uint64_t)info.ftCreationTime.dwLowDateTime;
		identity.regular = YES;
		identity.valid = YES;
	}
	CloseHandle(handle);
#else
	struct stat st;
	if (lstat(path.fileSystemRepresentation, &st) == 0 && S_ISREG(st.st_mode)) {
		identity.size = (uint64_t)st.st_size;
		identity.regular = YES;
		identity.dev = (uint64_t)st.st_dev;
		identity.ino = (uint64_t)st.st_ino;
#if defined(__APPLE__)
		identity.mtimeSec = (int64_t)st.st_mtimespec.tv_sec;
		identity.mtimeNsec = (int64_t)st.st_mtimespec.tv_nsec;
		identity.ctimeSec = (int64_t)st.st_ctimespec.tv_sec;
		identity.ctimeNsec = (int64_t)st.st_ctimespec.tv_nsec;
#else
		identity.mtimeSec = (int64_t)st.st_mtim.tv_sec;
		identity.mtimeNsec = (int64_t)st.st_mtim.tv_nsec;
		identity.ctimeSec = (int64_t)st.st_ctim.tv_sec;
		identity.ctimeNsec = (int64_t)st.st_ctim.tv_nsec;
#endif
		identity.valid = YES;
	}
#endif
	return identity;
}

static int MADV3OpenRegularReadOnly(NSString *path, MADV3FileIdentity *outIdentity, NSError **error) {
	if (outIdentity != NULL) memset(outIdentity, 0, sizeof(*outIdentity));
	if (path.length == 0) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorStagingFailed, @"invalid_path", nil, nil,
			@"A result file path is missing.", nil);
		return -1;
	}
#if defined(_WIN32)
	wchar_t *wide = MADV3WidePath(path);
	if (wide == NULL) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorStagingFailed, @"invalid_path", nil, nil,
			@"A result file path could not be encoded.", nil);
		return -1;
	}
	DWORD attributes = GetFileAttributesW(wide);
	if (attributes == INVALID_FILE_ATTRIBUTES) {
		free(wide);
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorStagingFailed, @"file_missing", nil, nil,
			@"A staged result file is missing.", nil);
		return -1;
	}
	if ((attributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
		free(wide);
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorStagingFailed, @"symbolic_link_refused", nil, nil,
			@"A staged result file is a link and cannot be published.", nil);
		return -1;
	}
	if ((attributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
		free(wide);
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorStagingFailed, @"file_not_regular", nil, nil,
			@"A staged result path is not a regular file.", nil);
		return -1;
	}
	int fd = -1;
	// Match POSIX semantics: the retained read descriptor does not block
	// external mutation; commit revalidation detects identity/stability changes.
	// Default _wopen sharing can deny writes on some CRT implementations.
	(void)_wsopen_s(&fd, wide, _O_RDONLY | _O_BINARY | _O_NOINHERIT, _SH_DENYNO, 0);
	free(wide);
	if (fd < 0) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorStagingFailed, @"file_open_failed", nil, nil,
			@"A staged result file could not be opened.", nil);
		return -1;
	}
#else
	int flags = O_RDONLY;
#ifdef O_CLOEXEC
	flags |= O_CLOEXEC;
#endif
#ifdef O_NOFOLLOW
	flags |= O_NOFOLLOW;
#endif
	int fd = -1;
	do {
		fd = open(path.fileSystemRepresentation, flags);
	} while (fd < 0 && errno == EINTR);
	if (fd < 0) {
		if (error) {
			NSString *reason = errno == ELOOP ? @"symbolic_link_refused" : (errno == ENOENT ? @"file_missing" : @"file_open_failed");
			*error = MADV3Error(MADReceiptV3WriterErrorStagingFailed, reason, nil, nil,
				@"A staged result file could not be opened.", nil);
		}
		return -1;
	}
#endif
	MADV3FileIdentity identity = MADV3IdentityFromFD(fd);
	if (!identity.valid || !identity.regular) {
		MADV3CloseDescriptor(fd);
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorStagingFailed, @"file_not_regular", nil, nil,
			@"A staged result file is not a regular file.", nil);
		return -1;
	}
	MADV3FileIdentity pathIdentity = MADV3IdentityFromPathNoFollow(path);
	if (!MADV3IdentityEqual(&identity, &pathIdentity)) {
		MADV3CloseDescriptor(fd);
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorStagingFailed, @"file_identity_changed", nil, nil,
			@"A staged result file changed while it was being opened.", nil);
		return -1;
	}
	if (outIdentity != NULL) *outIdentity = identity;
	return fd;
}

static BOOL MADV3PathHasSidecars(NSString *path, NSString **outSuffix) {
	if (outSuffix != NULL) *outSuffix = nil;
	if (path.length == 0) return NO;
	NSFileManager *fileManager = [NSFileManager defaultManager];
	for (NSString *suffix in @[@"-journal", @"-wal", @"-shm"]) {
		NSString *candidate = [path stringByAppendingString:suffix];
		if ([fileManager fileExistsAtPath:candidate]) {
			if (outSuffix != NULL) *outSuffix = suffix;
			return YES;
		}
	}
	return NO;
}

static BOOL MADV3AtomicReplacePath(NSString *sourcePath, NSString *destinationPath, NSError **error) {
	if (sourcePath.length == 0 || destinationPath.length == 0) return NO;
#if defined(_WIN32)
	wchar_t *source = MADV3WidePath(sourcePath);
	wchar_t *destination = MADV3WidePath(destinationPath);
	if (source == NULL || destination == NULL) {
		free(source);
		free(destination);
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorReceiptWriteFailed, @"path_encode_failed", @"receipt_rename", nil,
			@"The receipt path could not be encoded.", nil);
		return NO;
	}
	BOOL moved = MoveFileExW(source, destination, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
	DWORD moveError = moved ? 0 : GetLastError();
	free(source);
	free(destination);
	if (!moved) {
		if (error) {
			*error = MADV3Error(MADReceiptV3WriterErrorReceiptWriteFailed, @"rename_failed", @"receipt_rename", nil,
				[NSString stringWithFormat:@"The receipt could not be replaced (Windows error %lu).", (unsigned long)moveError], nil);
		}
		return NO;
	}
	return YES;
#else
	if (rename(sourcePath.fileSystemRepresentation, destinationPath.fileSystemRepresentation) != 0) {
		if (error) {
			*error = MADV3Error(MADReceiptV3WriterErrorReceiptWriteFailed, @"rename_failed", @"receipt_rename", nil,
				[NSString stringWithFormat:@"The receipt could not be replaced: %s.", strerror(errno)], nil);
		}
		return NO;
	}
	return YES;
#endif
}

static BOOL MADV3SyncDirectory(NSString *directoryPath, NSError **error) {
	if (!MADPublicationSyncPath(directoryPath, YES)) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorFinalizationFailed, @"directory_sync_failed", nil, nil,
			@"The publication directory could not be flushed.", nil);
		return NO;
	}
	return YES;
}

static BOOL MADV3LeasePathOwned(NSURL *cacheDirectory, NSString *generation) {
	if (cacheDirectory == nil || generation.length == 0) return NO;
	NSString *path = [cacheDirectory.path stringByAppendingPathComponent:
		[MADURLFactory publicationStageLeaseFileNameWithGeneration:generation]];
	NSData *data = [NSData dataWithContentsOfFile:path];
	if (data.length == 0) return NO;
	id object = nil;
	@try {
		object = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
	} @catch (__unused NSException *exception) {
		object = nil;
	}
	if (![object isKindOfClass:[NSDictionary class]]) return NO;
	NSDictionary *marker = object;
	NSString *format = marker[@"format"];
	NSString *gen = marker[@"generation"];
	NSNumber *pid = marker[@"pid"];
	if (![format isEqualToString:@"mad-stage"] || ![gen isEqualToString:generation]) return NO;
	if (![pid isKindOfClass:[NSNumber class]] || [pid longLongValue] != MADPublicationCurrentProcessIdentifier()) return NO;
	NSString *start = marker[@"processStart"];
	NSString *currentStart = MADPublicationCurrentProcessStartIdentity();
	if ([start isKindOfClass:[NSString class]] && start.length > 0 &&
		currentStart.length > 0 && ![start isEqualToString:currentStart]) return NO;
	NSString *boot = marker[@"bootId"];
	NSString *currentBoot = MADPublicationCurrentBootIdentity();
	if ([boot isKindOfClass:[NSString class]] && boot.length > 0 &&
		currentBoot.length > 0 && ![boot isEqualToString:currentBoot]) return NO;
	return YES;
}

static BOOL MADV3GenerationIsActiveInProcess(NSString *generation) {
	return generation.length > 0 &&
		[MADRefreshProtectedGenerationIdentifiers() containsObject:generation];
}

/// Releases only a staging lease owned by this process that is not backed by a
/// still-active in-process stage/pin.  Recovery uses this so an active writer in
/// the same process keeps its lease and candidate files until it finishes.
static void MADV3ReleaseOwnedOrphanLease(NSURL *cacheDirectory, NSString *generation) {
	if (generation.length == 0 || MADV3GenerationIsActiveInProcess(generation)) return;
	if (!MADV3LeasePathOwned(cacheDirectory, generation)) return;
	MADPublicationEndStaging(cacheDirectory, generation);
}

static BOOL MADV3BeginOwnedLease(NSURL *cacheDirectory,
								 NSString *generation,
								 BOOL *outAcquired,
								 NSError **error) {
	if (outAcquired != NULL) *outAcquired = NO;
	if (MADPublicationDirectoryIsUnpublished(cacheDirectory)) return YES;
	NSError *leaseError = nil;
	if (!MADPublicationBeginStaging(cacheDirectory, generation, &leaseError)) {
		if (error) {
			*error = MADV3Error(MADReceiptV3WriterErrorStagingFailed, @"lease_write_failed", @"staging_lease", nil,
				@"The publication staging lease could not be written.", leaseError);
		}
		return NO;
	}
	if (outAcquired != NULL) *outAcquired = YES;
	return YES;
}

#pragma mark - Configuration and value objects

@interface MADReceiptV3WriterConfiguration ()
@property (nonatomic, readwrite, copy) NSString *executionContextKeyId;
@property (nonatomic, readwrite, copy) NSString *executionContextBinding;
@property (nonatomic, readwrite, copy)
	NSArray<MADReceiptV3Source *> * _Nullable (^sourceIdentityProvider)(
		MADExecutionSourceContextSnapshot *sourceContext,
		NSError * _Nullable __autoreleasing * _Nullable error);
@end

@implementation MADReceiptV3WriterConfiguration

- (instancetype)initWithExecutionContextKeyId:(NSString *)executionContextKeyId
					   executionContextBinding:(NSString *)executionContextBinding
						sourceIdentityProvider:
							(NSArray<MADReceiptV3Source *> * _Nullable (^)(
								MADExecutionSourceContextSnapshot *sourceContext,
								NSError * _Nullable __autoreleasing * _Nullable error))sourceIdentityProvider {
	if (!MADReceiptV3IsLowercaseSHA256Hex(executionContextKeyId)) {
		[NSException raise:NSInvalidArgumentException format:@"The execution context key id must be a lowercase SHA-256 hex string."];
	}
	if (!MADReceiptV3IsLowercaseSHA256Hex(executionContextBinding)) {
		[NSException raise:NSInvalidArgumentException format:@"The execution context binding must be a lowercase SHA-256 hex string."];
	}
	if (self = [super init]) {
		_executionContextKeyId = [executionContextKeyId copy];
		_executionContextBinding = [executionContextBinding copy];
		_sourceIdentityProvider = [sourceIdentityProvider copy];
		_lockTimeout = -1;
	}
	return self;
}

@end

@interface MADReceiptV3CapturedExecution ()
@property (nonatomic, readwrite, copy) NSString *rootGeneration;
@property (nonatomic, readwrite, copy) NSDictionary<NSString *, NSString *> *nodeGenerationsByQueryIdentifier;
@property (nonatomic, readwrite, copy) NSString *documentURLPath;
@property (nonatomic, readwrite, copy) NSString *captureCacheDirectoryPath;
@property (nonatomic, readwrite, strong) MADExecutionProvenance *provenance;
@end

@implementation MADReceiptV3CapturedExecution
@end

@interface MADReceiptV3WriterResult ()
@property (nonatomic, readwrite) MADReceiptV3WriterOutcome outcome;
@property (nonatomic, readwrite) BOOL cancelled;
@property (nonatomic, readwrite, copy) NSString *publicationId;
@property (nonatomic, readwrite, copy) NSString *generation;
@property (nonatomic, readwrite, copy) NSString *publishedAt;
@property (nonatomic, readwrite, copy) NSString *executedAt;
@property (nonatomic, readwrite, copy) NSString *executionIdentifier;
@property (nonatomic, readwrite, copy) NSString *metadataSha256;
@property (nonatomic, readwrite, copy) NSString *previousPublicationId;
@property (nonatomic, readwrite, copy) NSDictionary<NSString *, id> *committedManifest;
@property (nonatomic, readwrite, copy) NSArray<NSString *> *maintenanceWarnings;
@property (nonatomic, readwrite) BOOL maintenancePending;
@property (nonatomic, readwrite, copy) NSError *error;
@property (nonatomic, readwrite) NSTimeInterval preparationSeconds;
@property (nonatomic, readwrite) NSTimeInterval lockWaitSeconds;
@property (nonatomic, readwrite) NSTimeInterval lockHoldSeconds;
@property (nonatomic, readwrite) uint64_t resultBytesDigested;
@end

@implementation MADReceiptV3WriterResult
- (instancetype)init {
	if (self = [super init]) {
		_outcome = MADReceiptV3WriterOutcomeFailedBeforeCommit;
		_maintenanceWarnings = @[];
	}
	return self;
}
- (BOOL)committed { return self.outcome == MADReceiptV3WriterOutcomeCommitted; }
- (BOOL)possiblyCommitted { return self.outcome == MADReceiptV3WriterOutcomeUnconfirmedPossiblyCommitted; }
- (BOOL)failedBeforeCommit { return self.outcome == MADReceiptV3WriterOutcomeFailedBeforeCommit; }
@end

@interface MADReceiptV3CacheInspection ()
@property (nonatomic, readwrite) MADReceiptV3CachePublicationState state;
@property (nonatomic, readwrite, copy) NSString *publicationId;
@property (nonatomic, readwrite, copy) NSString *generation;
@property (nonatomic, readwrite, copy) NSString *publishedAt;
@property (nonatomic, readwrite, copy) NSString *executedAt;
@property (nonatomic, readwrite, copy) NSString *executionIdentifier;
@property (nonatomic, readwrite, copy) NSString *metadataSha256;
@property (nonatomic, readwrite, copy) NSString *documentRevisionSha256;
@property (nonatomic, readwrite, copy) NSString *receiptSha256;
@property (nonatomic, readwrite, copy) NSString *failureReason;
@property (nonatomic, readwrite, copy) NSError *error;
@end

@implementation MADReceiptV3CacheInspection
- (instancetype)init {
	if (self = [super init]) {
		_state = MADReceiptV3CachePublicationStateAbsent;
	}
	return self;
}
@end

@interface MADReceiptV3RecoveryResult ()
@property (nonatomic, readwrite, strong) MADReceiptV3CacheInspection *inspection;
@property (nonatomic, readwrite) BOOL reconciled;
@property (nonatomic, readwrite, copy) NSArray<NSString *> *warnings;
@property (nonatomic, readwrite, copy) NSError *error;
@end

@implementation MADReceiptV3RecoveryResult
@end

#pragma mark - Receipt classification and base state

typedef NS_ENUM(NSInteger, MADV3ReceiptClassification) {
	MADV3ReceiptClassificationAbsent = 0,
	MADV3ReceiptClassificationValidV3,
	MADV3ReceiptClassificationLegacy,
	MADV3ReceiptClassificationInvalid,
};

static MADV3ReceiptClassification MADV3ClassifyReceiptData(NSData * _Nullable data,
															NSData **outBytes,
															MADReceiptV3Receipt * _Nullable * _Nullable outReceipt,
															NSDictionary * _Nullable * _Nullable outLegacyJSON,
															NSString **outFailureReason,
															NSError **outError) {
	if (outBytes != NULL) *outBytes = nil;
	if (outReceipt != NULL) *outReceipt = nil;
	if (outLegacyJSON != NULL) *outLegacyJSON = nil;
	if (outFailureReason != NULL) *outFailureReason = nil;
	if (outError != NULL) *outError = nil;
	if (data == nil) return MADV3ReceiptClassificationAbsent;
	NSData *receiptBytesInput = data;
	if (outBytes != NULL) *outBytes = [receiptBytesInput copy];
	if (receiptBytesInput.length == 0) {
		if (outFailureReason != NULL) *outFailureReason = @"empty_receipt";
		return MADV3ReceiptClassificationInvalid;
	}
	id object = nil;
	@try {
		object = [NSJSONSerialization JSONObjectWithData:receiptBytesInput options:0 error:NULL];
	} @catch (__unused NSException *exception) {
		object = nil;
	}
	if (![object isKindOfClass:[NSDictionary class]]) {
		if (outFailureReason != NULL) *outFailureReason = @"malformed_receipt";
		return MADV3ReceiptClassificationInvalid;
	}
	NSDictionary *dictionary = object;
	id versionValue = dictionary[@"version"];
	long long version = -1;
	if ([versionValue isKindOfClass:[NSNumber class]] && !MADNumberIsBoolean((NSNumber *)versionValue)) {
		// GNUstep JSON decodes every number as a floating NSNumber, while Apple
		// decodes integral values as integer NSNumber instances.  Route only an
		// exactly integral representation to the strict parser, which applies
		// the canonical integer rules to the receipt bytes themselves.
		double raw = [(NSNumber *)versionValue doubleValue];
		if (isfinite(raw) && raw >= -9007199254740992.0 && raw <= 9007199254740992.0) {
			long long candidate = (long long)raw;
			if ((double)candidate == raw) version = candidate;
		}
	}
	if (version == 3) {
		NSError *parseError = nil;
		MADReceiptV3Receipt *receipt = MADReceiptV3ParseReceipt(receiptBytesInput, &parseError);
		if (receipt == nil) {
			if (outFailureReason != NULL) {
				NSString *reason = parseError.userInfo[MADReceiptV3ReasonErrorKey];
				*outFailureReason = reason.length > 0 ? reason : @"malformed_receipt";
			}
			if (outError != NULL && parseError != nil) *outError = parseError;
			return MADV3ReceiptClassificationInvalid;
		}
		if (outReceipt != NULL) *outReceipt = receipt;
		return MADV3ReceiptClassificationValidV3;
	}
	if (version == 1 || version == 2) {
		NSDictionary *legacy = nil;
		NSError *legacyError = nil;
		if (!MADPublicationParseLegacyReceiptDataForRestamp(receiptBytesInput, &legacy, &legacyError) || legacy == nil ||
			![legacy[@"generation"] isKindOfClass:[NSString class]] ||
			![legacy[@"publishedAt"] isKindOfClass:[NSString class]] ||
			![legacy[@"definitionSha256"] isKindOfClass:[NSString class]] ||
			![legacy[@"columns"] isKindOfClass:[NSArray class]] ||
			![legacy[@"nodes"] isKindOfClass:[NSDictionary class]]) {
			if (outFailureReason != NULL) *outFailureReason = @"malformed_legacy_receipt";
			if (outError != NULL && legacyError != nil) *outError = legacyError;
			return MADV3ReceiptClassificationInvalid;
		}
		if (outLegacyJSON != NULL) *outLegacyJSON = legacy;
		return MADV3ReceiptClassificationLegacy;
	}
	if (outFailureReason != NULL) *outFailureReason = @"unsupported_version";
	return MADV3ReceiptClassificationInvalid;
}

@interface MADV3BaseState : NSObject
@property (nonatomic) MADV3ReceiptClassification classification;
@property (nonatomic, copy) NSString *token;
@property (nonatomic, copy) NSString *publicationId;
@property (nonatomic, copy) NSString *generation;
@property (nonatomic, copy) NSString *metadataSha256;
@property (nonatomic, strong) NSData *receiptBytes;
@property (nonatomic, copy) NSString *failureReason;
@property (nonatomic, strong) NSError *error;
@end

@implementation MADV3BaseState
@end

static MADV3BaseState *MADV3CaptureBaseState(NSURL *cacheDirectory) {
	MADV3BaseState *state = [[MADV3BaseState alloc] init];
	NSString *path = [cacheDirectory.path stringByAppendingPathComponent:[MADURLFactory publicationManifestFileName]];
	BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath:path];
	if (!exists) {
		state.classification = MADV3ReceiptClassificationAbsent;
		state.token = @"none";
		return state;
	}
	NSError *readError = nil;
	NSData *data = [NSData dataWithContentsOfURL:[NSURL fileURLWithPath:path] options:0 error:&readError];
	if (data == nil) {
		state.classification = MADV3ReceiptClassificationInvalid;
		state.failureReason = @"receipt_unreadable";
		state.error = readError;
		return state;
	}
	MADReceiptV3Receipt *receipt = nil;
	NSData *bytes = nil;
	NSString *reason = nil;
	NSError *classifyError = nil;
	MADV3ReceiptClassification classification = MADV3ClassifyReceiptData(data, &bytes, &receipt, NULL, &reason, &classifyError);
	state.classification = classification;
	state.receiptBytes = bytes;
	state.error = classifyError;
	if (classification == MADV3ReceiptClassificationValidV3 && receipt != nil) {
		state.publicationId = receipt.publicationId;
		state.generation = receipt.generation;
		state.metadataSha256 = receipt.metadataSha256;
		state.token = [NSString stringWithFormat:@"v3:%@:%@", receipt.publicationId, receipt.metadataSha256];
	} else if (classification == MADV3ReceiptClassificationLegacy) {
		state.token = [NSString stringWithFormat:@"legacy:%@", MADV3SHA256Hex(data)];
	} else if (classification == MADV3ReceiptClassificationAbsent) {
		state.token = @"none";
	} else {
		state.failureReason = reason ?: @"malformed_receipt";
	}
	return state;
}

#pragma mark - Parameter identity resolution

static BOOL MADV3ResolveTargetParameterIdentity(id<MADDocumentDataProtocol> document,
												NSURL *targetCacheDirectory,
												NSURL * _Nullable captureCacheDirectory,
												MADExecutionProvenance *provenance,
												NSDictionary<NSString *, id> * _Nullable suppliedValues,
												MADPublicationParameterIdentity * _Nullable * _Nullable outTargetIdentity,
												NSDictionary<NSString *, id> * _Nullable * _Nullable outNormalizedValues,
												NSError **error) {
	if (outTargetIdentity != NULL) *outTargetIdentity = nil;
	if (outNormalizedValues != NULL) *outNormalizedValues = nil;
	NSArray<MADQLParameterDeclaration *> *declarations = nil;
	NSError *declarationError = nil;
	if (!MADPublicationParameterDeclarationsForDocument(document, &declarations, NULL, &declarationError)) {
		if (error) {
			*error = MADV3Error(MADReceiptV3WriterErrorEvidenceUnavailable, @"parameter_declarations_unavailable",
				@"parameters", nil, @"The document's parameter declarations could not be read.", declarationError);
		}
		return NO;
	}
	BOOL declared = declarations.count > 0;
	NSNumber *provenanceDeclared = provenance.parameterDeclared;
	if (![provenanceDeclared isKindOfClass:[NSNumber class]] || provenanceDeclared.boolValue != declared) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorParameterMismatch, @"parameter_declaration_presence_mismatch",
			@"parameters", @"inconsistent_metadata", @"The effective parameter declarations no longer match the execution.", nil);
		return NO;
	}
	NSString *declarationDigest = MADPublicationParameterDeclarationDigest(declarations);
	if (declared) {
		NSString *provenanceDigest = provenance.parameterDeclarationDigest;
		if (provenanceDigest.length == 0 || ![provenanceDigest isEqualToString:declarationDigest]) {
			if (error) *error = MADV3Error(MADReceiptV3WriterErrorParameterMismatch, @"parameter_declaration_mismatch",
				@"parameters", @"inconsistent_metadata", @"The document's parameter declarations changed after execution.", nil);
			return NO;
		}
		if (provenance.parameterValueFingerprint == nil) {
			if (error) *error = MADV3Error(MADReceiptV3WriterErrorEvidenceUnavailable, @"parameter_value_fingerprint_unavailable",
				@"parameters", nil, @"The execution has no parameter value identity.", nil);
			return NO;
		}
		NSDictionary<NSString *, id> *normalized = nil;
		NSError *normalizeError = nil;
		if (!MADPublicationNormalizeParameterValues(declarations, suppliedValues, YES, &normalized, &normalizeError) ||
			normalized == nil) {
			if (error) {
				*error = MADV3Error(MADReceiptV3WriterErrorParameterMismatch, @"parameter_value_binding_invalid",
					@"parameters", nil, @"The effective parameter values could not be resolved for this document.", normalizeError);
			}
			return NO;
		}
		if (captureCacheDirectory != nil) {
			NSError *captureError = nil;
			NSURL *captureDirectory = captureCacheDirectory ?: targetCacheDirectory;
			MADPublicationParameterIdentity *capturedIdentity =
				MADPublicationParameterIdentityForDeclarations(declarations, normalized, captureDirectory, NO, YES, &captureError);
			if (capturedIdentity == nil) {
				if (error) {
					*error = MADV3Error(MADReceiptV3WriterErrorEvidenceUnavailable, @"parameter_key_unavailable",
						@"parameters", nil, @"The preview's parameter identity key is unavailable.", captureError);
				}
				return NO;
			}
			NSDictionary *captured = capturedIdentity.valueFingerprint;
			MADReceiptV3Fingerprint *expected = provenance.parameterValueFingerprint;
			if (![captured isKindOfClass:[NSDictionary class]] ||
				![captured[@"scheme"] isEqualToString:expected.scheme] ||
				![captured[@"algorithm"] isEqualToString:expected.algorithm] ||
				![captured[@"keyId"] isEqualToString:expected.keyId] ||
				![captured[@"digest"] isEqualToString:expected.digest]) {
				if (error) *error = MADV3Error(MADReceiptV3WriterErrorParameterMismatch, @"parameter_fingerprint_mismatch",
					@"parameters", @"inconsistent_metadata", @"The effective parameter values do not match the captured execution.", nil);
				return NO;
			}
		}
		NSError *targetError = nil;
		MADPublicationParameterIdentity *targetIdentity =
			MADPublicationParameterIdentityForDeclarations(declarations, normalized, targetCacheDirectory, YES, YES, &targetError);
		if (targetIdentity == nil) {
			if (error) {
				*error = MADV3Error(MADReceiptV3WriterErrorStagingFailed, @"parameter_identity_failed",
					@"parameters", nil, @"The publication parameter identity could not be computed.", targetError);
			}
			return NO;
		}
		if (![targetIdentity.declarationDigest isEqualToString:declarationDigest]) {
			if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"parameter_declaration_digest_mismatch",
				@"parameters", nil, @"The publication parameter declaration identity is inconsistent.", nil);
			return NO;
		}
		if (outTargetIdentity != NULL) *outTargetIdentity = targetIdentity;
		if (outNormalizedValues != NULL) *outNormalizedValues = normalized;
		return YES;
	}
	if (suppliedValues.count > 0) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorParameterMismatch, @"unexpected_parameter_values",
			@"parameters", nil, @"Parameter values were supplied for a document that declares none.", nil);
		return NO;
	}
	if (provenance.parameterValueFingerprint != nil) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorParameterMismatch, @"unexpected_parameter_fingerprint",
			@"parameters", nil, @"The execution records a parameter identity for an unparameterized document.", nil);
		return NO;
	}
	if (outTargetIdentity != NULL) *outTargetIdentity = nil;
	if (outNormalizedValues != NULL) *outNormalizedValues = nil;
	return YES;
}

#pragma mark - Staged entries and receipt construction

@interface MADV3StagedEntry : NSObject
@property (nonatomic, copy) NSString *queryIdentifier;
@property (nonatomic, copy) NSString *generation;
@property (nonatomic, copy) NSString *rowFile;
@property (nonatomic, copy) NSString *columnMapFile;
@property (nonatomic, copy) NSString *rowPath;
@property (nonatomic, copy) NSString *mapPath;
@property (nonatomic, strong) MADDataResult *result;
@property (nonatomic, strong) NSDictionary *mapPlist;
@property (nonatomic, strong) NSDictionary *entryDictionary;
@property (nonatomic, strong) MADReceiptV3MapMarker *marker;
@property (nonatomic) int rowFD;
@property (nonatomic) int mapFD;
@property (nonatomic) MADV3FileIdentity rowIdentity;
@property (nonatomic) MADV3FileIdentity mapIdentity;
@property (nonatomic) uint64_t rowBytes;
@property (nonatomic) uint64_t mapBytes;
@property (nonatomic, copy) NSString *rowSha256;
@property (nonatomic, copy) NSString *mapSha256;
@property (nonatomic) BOOL rowCreatedByWriter;
@property (nonatomic) BOOL mapCreatedByWriter;
@property (nonatomic) BOOL leaseAcquired;
@end

@implementation MADV3StagedEntry
- (instancetype)init {
	if (self = [super init]) {
		_rowFD = -1;
		_mapFD = -1;
	}
	return self;
}
- (void)closeDescriptors {
	if (self.rowFD >= 0) { MADV3CloseDescriptor(self.rowFD); self.rowFD = -1; }
	if (self.mapFD >= 0) { MADV3CloseDescriptor(self.mapFD); self.mapFD = -1; }
}
@end

static NSArray<NSDictionary *> *MADV3ColumnsFromMap(NSDictionary *map, MADDataResult *result, NSError **error) {
	if (![map isKindOfClass:[NSDictionary class]]) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"column_map_invalid", @"map_columns", nil,
			@"The staged column map is not a dictionary.", nil);
		return nil;
	}
	id keysObject = map[@"columnKeys"];
	id columnsObject = map[@"columns"];
	if (![keysObject isKindOfClass:[NSArray class]] || ![columnsObject isKindOfClass:[NSDictionary class]]) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"column_map_structure_invalid", @"map_columns", nil,
			@"The staged column map has an invalid column structure.", nil);
		return nil;
	}
	NSArray *columnKeys = (NSArray *)keysObject;
	NSDictionary *columns = (NSDictionary *)columnsObject;
	if (columnKeys.count != columns.count) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"column_map_structure_invalid", @"map_columns", nil,
			@"The staged column map column count is inconsistent.", nil);
		return nil;
	}
	NSArray<NSString *> *resultKeys = result.columnKeys;
	NSDictionary<NSString *, MADDataColumn *> *resultColumns = result.columns;
	if (resultKeys.count != columnKeys.count) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"result_map_column_mismatch", @"map_columns", nil,
			@"The staged result columns do not match its column map.", nil);
		return nil;
	}
	NSMutableArray<NSDictionary *> *output = [NSMutableArray arrayWithCapacity:columnKeys.count];
	NSMutableSet<NSString *> *seen = [NSMutableSet setWithCapacity:columnKeys.count];
	for (NSUInteger index = 0; index < columnKeys.count; index++) {
		id keyValue = columnKeys[index];
		if (![keyValue isKindOfClass:[NSString class]] || ((NSString *)keyValue).length == 0 ||
			[seen containsObject:keyValue]) {
			if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"column_map_structure_invalid", @"map_columns", nil,
				@"The staged column map has an invalid or duplicate column key.", nil);
			return nil;
		}
		NSString *physicalKey = (NSString *)keyValue;
		[seen addObject:physicalKey];
		id columnValue = columns[physicalKey];
		if (![columnValue isKindOfClass:[NSDictionary class]]) {
			if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"column_map_structure_invalid", @"map_columns", nil,
				@"The staged column map has no metadata for a column.", nil);
			return nil;
		}
		NSDictionary *column = columnValue;
		id identifier = column[@"identifier"];
		if (![identifier isKindOfClass:[NSString class]] || ((NSString *)identifier).length == 0) {
			if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"column_map_identifier_mismatch", @"map_columns", nil,
				@"The staged column map column identifier is invalid.", nil);
			return nil;
		}
		NSString *logicalKey = (NSString *)identifier;
		if (![logicalKey isEqualToString:resultKeys[index]]) {
			if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"result_map_column_order_mismatch", @"map_columns", nil,
				@"The staged result column order does not match its column map.", nil);
			return nil;
		}
		id typeValue = column[@"type"];
		if (![typeValue isKindOfClass:[NSNumber class]] || MADNumberIsBoolean((NSNumber *)typeValue)) {
			if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"column_map_structure_invalid", @"map_columns", nil,
				@"The staged column map column type is invalid.", nil);
			return nil;
		}
		long long rawType = [(NSNumber *)typeValue longLongValue];
		if (rawType < MADDataTypeBit || rawType > MADDataTypeNull) {
			if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"column_type_unknown", @"map_columns", nil,
				@"The staged column map uses an unknown logical type.", nil);
			return nil;
		}
		MADDataType logicalType = (MADDataType)rawType;
		MADDataColumn *resultColumn = resultColumns[logicalKey];
		if (resultColumn == nil || resultColumn.type != logicalType) {
			if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"result_map_type_mismatch", @"map_columns", nil,
				@"The staged result column type does not match its column map.", nil);
			return nil;
		}
		NSString *token = NSStringFromMADDataType(logicalType);
		NSString *encoding = token != nil ? MADReceiptV3EncodingForDataTypeToken(token) : nil;
		if (token == nil || encoding == nil || !MADReceiptV3IsKnownDataTypeToken(token)) {
			if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"column_type_unknown", @"map_columns", nil,
				@"The staged column map uses an unsupported logical type.", nil);
			return nil;
		}
		NSMutableDictionary *entry = [@{
			@"key": logicalKey,
			@"type": token,
			@"encoding": encoding,
		} mutableCopy];
		id precisionValue = column[@"dataPercision"];
		if (precisionValue != nil) {
			NSUInteger precision = 0;
			if (!MADNumberGetStrictUnsignedInteger(precisionValue, &precision) || precision > 2147483647UL) {
				if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"column_map_structure_invalid", @"map_columns", nil,
					@"The staged column map column scale is invalid.", nil);
				return nil;
			}
			BOOL numeric = logicalType == MADDataTypeDecimal || logicalType == MADDataTypeNumber;
			if (numeric) {
				if (precision > 38) {
					if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"column_scale_invalid", @"map_columns", nil,
						@"The staged decimal column scale is out of range.", nil);
					return nil;
				}
				if (precision > 0) entry[@"scale"] = MADV3JSONInt((int64_t)precision);
			}
		}
		[output addObject:[entry copy]];
	}
	return [output copy];
}

static NSDictionary * _Nullable MADV3EntryDictionary(MADV3StagedEntry *entry, NSError **error) {
	NSArray<NSDictionary *> *columns = MADV3ColumnsFromMap(entry.mapPlist, entry.result, error);
	if (columns == nil) return nil;
	id rowCounter = entry.mapPlist[@"rowCounter"];
	NSUInteger declaredRows = 0;
	if (!MADNumberGetStrictUnsignedInteger(rowCounter, &declaredRows) ||
		declaredRows != entry.result.numberOfRows) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"map_row_count_mismatch", @"map_columns", nil,
			@"The staged column map row count does not match the staged result.", nil);
		return nil;
	}
	if (declaredRows > 9007199254740991ULL) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"row_count_out_of_range", @"map_columns", nil,
			@"The staged result row count cannot be represented in receipt metadata.", nil);
		return nil;
	}
	if (entry.rowSha256.length != 64 || entry.mapSha256.length != 64 ||
		entry.rowBytes == 0 || entry.mapBytes == 0 ||
		entry.rowBytes > 9007199254740991ULL || entry.mapBytes > 9007199254740991ULL) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"integrity_unavailable", @"receipt_build", nil,
			@"The staged result integrity values are unavailable.", nil);
		return nil;
	}
	return @{
		@"generation": entry.generation,
		@"queryIdentifier": entry.queryIdentifier,
		@"rowFile": entry.rowFile,
		@"columnMapFile": entry.columnMapFile,
		@"rowCount": MADV3JSONInt((int64_t)declaredRows),
		@"columns": columns,
		@"integrity": @{
			@"rowFileSha256": entry.rowSha256,
			@"rowFileBytes": MADV3JSONInt((int64_t)entry.rowBytes),
			@"columnMapSha256": entry.mapSha256,
			@"columnMapBytes": MADV3JSONInt((int64_t)entry.mapBytes),
		},
	};
}

static NSDictionary *MADV3FingerprintDictionary(MADPublicationParameterIdentity *identity, NSError **error) {
	id fingerprint = identity.valueFingerprint;
	if (![fingerprint isKindOfClass:[NSDictionary class]]) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorParameterMismatch, @"parameter_fingerprint_unavailable",
			@"parameters", nil, @"The publication parameter value fingerprint is unavailable.", nil);
		return nil;
	}
	NSDictionary *dict = fingerprint;
	NSString *scheme = dict[@"scheme"];
	NSString *algorithm = dict[@"algorithm"];
	NSString *keyId = dict[@"keyId"];
	NSString *digest = dict[@"digest"];
	if (![scheme isEqualToString:MADPublicationParameterFingerprintScheme] ||
		![algorithm isEqualToString:MADPublicationParameterFingerprintAlgorithm] ||
		!MADV3IsLowerHex64(keyId) || !MADV3IsLowerHex64(digest)) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorParameterMismatch, @"parameter_fingerprint_invalid",
			@"parameters", nil, @"The publication parameter value fingerprint is malformed.", nil);
		return nil;
	}
	return @{
		@"scheme": scheme,
		@"algorithm": algorithm,
		@"keyId": keyId,
		@"digest": digest,
	};
}

static MADReceiptV3Fingerprint *MADV3FingerprintObject(MADPublicationParameterIdentity *identity) {
	NSDictionary *dict = identity.valueFingerprint;
	if (![dict isKindOfClass:[NSDictionary class]]) return nil;
	id scheme = dict[@"scheme"], algorithm = dict[@"algorithm"], keyId = dict[@"keyId"], digest = dict[@"digest"];
	if (![scheme isKindOfClass:[NSString class]] || ![algorithm isKindOfClass:[NSString class]] ||
		![keyId isKindOfClass:[NSString class]] || ![digest isKindOfClass:[NSString class]]) return nil;
	return [[MADReceiptV3Fingerprint alloc] initWithScheme:scheme algorithm:algorithm keyId:keyId digest:digest];
}

static NSDictionary * _Nullable MADV3BuildReceiptDictionary(MADExecutionProvenance *provenance,
															NSString *publicationId,
															NSString *publishedAt,
															NSString *metadataSha256,
															MADPublicationParameterIdentity * _Nullable parameterIdentity,
															NSArray<MADV3StagedEntry *> *entries,
															NSString *documentRevisionOverride,
															NSError **error) {
	if (entries.count == 0) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"missing_entries", @"receipt_build", nil,
			@"The publication has no result entries.", nil);
		return nil;
	}
	MADV3StagedEntry *root = entries.firstObject;
	NSMutableDictionary<NSString *, id> *rootEntry = nil;
	NSMutableDictionary<NSString *, NSDictionary *> *nodes = [NSMutableDictionary dictionary];
	for (MADV3StagedEntry *entry in entries) {
		NSDictionary *entryDict = MADV3EntryDictionary(entry, error);
		if (entryDict == nil) return nil;
		if ([entry.queryIdentifier isEqualToString:@"0"]) {
			rootEntry = [entryDict mutableCopy];
		} else {
			nodes[entry.queryIdentifier] = entryDict;
		}
	}
	id rootEntryGeneration = rootEntry != nil ? rootEntry[@"generation"] : nil;
	if (rootEntry == nil || ![rootEntryGeneration isKindOfClass:[NSString class]] ||
		![root.generation isEqualToString:(NSString *)rootEntryGeneration]) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"missing_root_entry", @"receipt_build", nil,
			@"The publication has no root result entry.", nil);
		return nil;
	}
	NSMutableArray *sources = [NSMutableArray arrayWithCapacity:provenance.sources.count];
	for (MADReceiptV3Source *source in provenance.sources) {
		[sources addObject:@{
			@"driver": source.driver,
			@"identity": @{
				@"scheme": source.identityScheme,
				@"algorithm": source.identityAlgorithm,
				@"keyId": source.identityKeyId,
				@"digest": source.identityDigest,
			},
		}];
	}
	NSArray<NSString *> *capabilities = [MADReceiptV3BaselineCapabilities() sortedArrayUsingComparator:
		^NSComparisonResult(NSString *a, NSString *b) {
			return MADReceiptV3CompareCodePoints(a, b);
		}];
	NSString *executionIdentifier = provenance.executionIdentifier ?: @"";
	NSString *executedAt = provenance.executedAt ?: @"";
	NSString *definitionDigest = provenance.definitionSnapshot.digest ?: @"";
	NSString *definitionScheme = provenance.definitionSnapshot.scheme ?: MADExecutionDefinitionScheme;
	NSString *contextKeyId = provenance.executionContextKeyId ?: @"";
	NSString *contextBinding = provenance.executionContextBinding ?: @"";
	NSMutableDictionary *receipt = [@{
		@"version": MADV3JSONInt(3),
		@"publication": @{ @"state": @"committed" },
		@"publicationId": publicationId,
		@"generation": root.generation,
		@"queryIdentifier": @"0",
		@"publishedAt": publishedAt,
		@"execution": @{
			@"id": executionIdentifier,
			@"executedAt": executedAt,
		},
		@"documentRevisionSha256": documentRevisionOverride ?: (provenance.documentRevisionSha256 ?: @""),
		@"executionDefinition": @{
			@"scheme": definitionScheme,
			@"digest": definitionDigest,
		},
		@"executionContext": @{
			@"scheme": @"MAD-EXECUTION-CONTEXT-V1",
			@"scope": @"user-local",
			@"keyId": contextKeyId,
			@"binding": contextBinding,
		},
		@"rowStorage": @{
			@"format": @"mad-sqlite-result",
			@"version": MADV3JSONInt(1),
		},
		@"requiredCapabilities": capabilities,
		@"integrityAlgorithm": @"sha-256",
		@"metadataSha256": metadataSha256,
		@"sources": [sources copy],
		@"nodes": [nodes copy],
	} mutableCopy];
	if (parameterIdentity != nil) {
		NSDictionary *fingerprint = MADV3FingerprintDictionary(parameterIdentity, error);
		if (fingerprint == nil) return nil;
		MADPublicationParameterIdentity *identity = parameterIdentity;
		receipt[@"parameter"] = @{
			@"declarationDigest": identity.declarationDigest ?: @"",
			@"valueFingerprint": fingerprint,
		};
	}
	for (NSString *key in @[@"generation", @"queryIdentifier", @"rowFile", @"columnMapFile",
							@"rowCount", @"columns", @"integrity"]) {
		receipt[key] = rootEntry[key];
	}
	return [receipt copy];
}

static NSData * _Nullable MADV3CanonicalFullReceiptData(NSDictionary *receipt, NSError **error) {
	NSData *full = MADReceiptV3CanonicalJSONDataForValue(receipt, nil, error);
	if (full == nil) return nil;
	NSMutableData *file = [full mutableCopy];
	uint8_t newline = '\n';
	[file appendBytes:&newline length:1];
	return [file copy];
}

static BOOL MADV3FinalizeReceiptBytes(NSDictionary *templateDictionary,
									  NSString *publishedAt,
									  NSData **outData,
									  NSString **outMetadataSha256,
									  NSError **error) {
	NSMutableDictionary *receipt = [templateDictionary mutableCopy];
	receipt[@"publishedAt"] = publishedAt;
	[receipt removeObjectForKey:@"metadataSha256"];
	NSError *canonicalError = nil;
	NSData *payload = MADReceiptV3CanonicalJSONDataForValue(receipt, nil, &canonicalError);
	if (payload == nil) {
		if (error) {
			*error = MADV3Error(MADReceiptV3WriterErrorReceiptWriteFailed, @"receipt_canonicalization_failed",
				@"receipt_finalize", nil, @"The receipt metadata could not be canonically serialized.", canonicalError);
		}
		return NO;
	}
	NSString *metadata = MADReceiptV3MetadataSHA256ForCanonicalPayloadData(payload);
	if (!MADV3IsLowerHex64(metadata)) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorReceiptWriteFailed, @"receipt_digest_failed",
			@"receipt_finalize", nil, @"The receipt metadata digest could not be computed.", nil);
		return NO;
	}
	receipt[@"metadataSha256"] = metadata;
	NSData *file = MADV3CanonicalFullReceiptData(receipt, &canonicalError);
	if (file == nil) {
		if (error) {
			*error = MADV3Error(MADReceiptV3WriterErrorReceiptWriteFailed, @"receipt_serialization_failed",
				@"receipt_finalize", nil, @"The receipt could not be serialized.", canonicalError);
		}
		return NO;
	}
	if (outData != NULL) *outData = file;
	if (outMetadataSha256 != NULL) *outMetadataSha256 = metadata;
	return YES;
}

static MADReceiptV3ValidationResult * _Nullable MADV3ValidateReceiptData(NSData *data,
																		 MADReceiptV3Expectations *expectations,
																		 NSError **error) {
	MADReceiptV3ValidationResult *validation = nil;
	NSError *validationError = nil;
	if (MADReceiptV3ValidateReceipt(data, expectations, &validation, &validationError)) {
		return validation;
	}
	if (error) {
		NSString *category = validation.failureCategoryToken ?: validationError.userInfo[MADReceiptV3FailureCategoryErrorKey];
		NSString *reason = validation.reasonToken ?: validationError.userInfo[MADReceiptV3ReasonErrorKey] ?: @"receipt_validation_failed";
		*error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, reason, @"receipt_validate", category,
			@"The candidate receipt failed metadata validation against the staged publication.", validationError);
	}
	return nil;
}

#pragma mark - Attempt object

@interface MADV3Attempt : NSObject
@property (nonatomic, strong) id<MADDocumentDataProtocol> document;
@property (nonatomic, strong) NSURL *documentURL;
@property (nonatomic, strong) NSURL *cacheDirectory;
@property (nonatomic, strong) NSURL *stableMapURL;
@property (nonatomic, strong) MADDataResult *rootResult;
@property (nonatomic, strong) NSDictionary<NSNumber *, MADDataResult *> *nodeResults;
@property (nonatomic, strong) MADExecutionProvenance *provenance;
@property (nonatomic, strong) MADReceiptV3WriterConfiguration *configuration;
@property (nonatomic, strong) MADRefreshTelemetry *telemetry;
@property (nonatomic, strong) MADRefreshTelemetry *publishedTelemetry;
@property (nonatomic, copy) MADPublicationCommitValidationBlock validateCommit;
@property (nonatomic, strong) NSArray<MADV3StagedEntry *> *entries;
@property (nonatomic, strong) MADPublicationParameterIdentity *targetParameterIdentity;
@property (nonatomic, strong) NSDictionary<NSString *, id> *parameterInputValues;
@property (nonatomic, strong) MADReceiptV3Expectations *expectations;
@property (nonatomic, strong) NSDictionary<NSString *, MADReceiptV3MapObservation *> *mapObservations;
@property (nonatomic, strong) NSDictionary *receiptTemplate;
@property (nonatomic, strong) NSData *receiptFileData;
@property (nonatomic, copy) NSString *publicationId;
@property (nonatomic, copy) NSString *publishedAt;
@property (nonatomic, strong) NSDate *publishedAtDate;
@property (nonatomic, copy) NSString *metadataSha256;
@property (nonatomic, copy) NSString *expectedBaseToken;
@property (nonatomic, strong) NSData *previousManifestData;
@property (nonatomic, copy) NSString *previousPublicationId;
@property (nonatomic, strong) NSURL *captureCacheDirectory;
@property (nonatomic, strong) MADReceiptV3WriterResult *result;
@property (nonatomic, strong) NSMutableArray<NSString *> *maintenanceWarnings;
@property (nonatomic) BOOL promotion;
@property (nonatomic) BOOL committedReceipt;
@property (nonatomic) BOOL candidatePrepared;
@end

@implementation MADV3Attempt

- (instancetype)init {
	if (self = [super init]) {
		_maintenanceWarnings = [NSMutableArray array];
		_result = [[MADReceiptV3WriterResult alloc] init];
	}
	return self;
}

- (void)dealloc {
	for (MADV3StagedEntry *entry in self.entries) [entry closeDescriptors];
}

@end

static void MADV3SetResultFailure(MADV3Attempt *attempt,
								  MADReceiptV3WriterOutcome outcome,
								  MADReceiptV3WriterErrorCode code,
								  NSString *reason,
								  NSString * _Nullable stage,
								  NSString * _Nullable category,
								  NSString *message,
								  NSError * _Nullable underlying) {
	NSError *error = nil;
	if (outcome == MADReceiptV3WriterOutcomeUnconfirmedPossiblyCommitted) {
		error = MADV3UnconfirmedError(reason, stage ?: @"receipt_commit");
	} else {
		error = MADV3Error(code, reason, stage, category, message, underlying);
	}
	attempt.result.outcome = outcome;
	if (code == MADReceiptV3WriterErrorCancelled || [reason isEqualToString:@"cancelled"] ||
		[reason isEqualToString:@"cancelled_after_replacement"]) {
		attempt.result.cancelled = YES;
	}
	attempt.result.error = error;
}

#pragma mark - Entry construction and preparation

static MADV3StagedEntry *MADV3StagedEntryForResult(MADDataResult *result, NSString *queryIdentifier, NSURL *cacheDirectory, NSError **error) {
	if (result == nil || result.dataTable == nil) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInvalidInput, @"missing_result", @"entries", nil,
			@"A staged result is missing.", nil);
		return nil;
	}
	NSString *generation = result.identifier ?: @"";
	if (!MADReceiptV3IsCanonicalUUID(generation)) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"invalid_generation_token", @"entries", nil,
			@"A staged result generation is not a canonical lowercase UUID.", nil);
		return nil;
	}
	MADV3StagedEntry *entry = [[MADV3StagedEntry alloc] init];
	entry.queryIdentifier = queryIdentifier;
	entry.generation = generation;
	entry.rowFile = [generation stringByAppendingPathExtension:@"maddb"];
	entry.columnMapFile = [generation stringByAppendingPathExtension:@"mdcache"];
	entry.rowPath = [cacheDirectory.path stringByAppendingPathComponent:entry.rowFile];
	entry.mapPath = [cacheDirectory.path stringByAppendingPathComponent:entry.columnMapFile];
	entry.result = result;
	return entry;
}

static BOOL MADV3FinalizeSourceRow(MADDataResult *result, NSString *path, NSError **error) {
	[result.dataTable closeConnections];
	NSString *walPath = [path stringByAppendingString:@"-wal"];
	if ([[NSFileManager defaultManager] fileExistsAtPath:walPath]) {
		if (![MADDatabaseSqlite3 checkpointStoreAtURL:[NSURL fileURLWithPath:path]]) {
			if (error) *error = MADV3Error(MADReceiptV3WriterErrorFinalizationFailed, @"sqlite_checkpoint_failed",
				@"finalize_row", nil, @"The staged row database could not be checkpointed into its final file.", nil);
			return NO;
		}
	}
	if (!MADPublicationSyncPath(path, NO)) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorFinalizationFailed, @"row_file_sync_failed",
			@"finalize_row", nil, @"The staged row database could not be flushed.", nil);
		return NO;
	}
	NSString *sidecar = nil;
	if (MADV3PathHasSidecars(path, &sidecar)) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorFinalizationFailed, @"sqlite_pending_state",
			@"finalize_row", nil, @"The staged row database still has pending SQLite sidecar state.", nil);
		return NO;
	}
	MADV3FileIdentity identity = MADV3IdentityFromPathNoFollow(path);
	if (!identity.valid || !identity.regular || identity.size == 0) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorFinalizationFailed, @"row_file_not_finalized",
			@"finalize_row", nil, @"The staged row database is missing or not a regular file.", nil);
		return NO;
	}
	return YES;
}

static BOOL MADV3PrepareMapForEntry(MADV3Attempt *attempt, MADV3StagedEntry *entry, NSError **error) {
	MADV3Interlock(attempt.configuration, @"map_prepare_before");
	if (MADV3Fault(attempt.configuration, @"map_prepare", error)) return NO;
	if (MADV3Cancelled(attempt.configuration)) {
		if (error) *error = MADV3CancelledError(@"map_prepare");
		return NO;
	}
	NSDictionary *basePlist = nil;
	@try {
		basePlist = [entry.result.dataTable copyPlist];
	} @catch (__unused NSException *exception) {
		basePlist = nil;
	}
	if (![basePlist isKindOfClass:[NSDictionary class]]) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorStagingFailed, @"column_map_unavailable", @"map_prepare", nil,
			@"The staged column map could not be prepared.", nil);
		return NO;
	}
	NSMutableDictionary *plist = [basePlist mutableCopy];
	id storedRow = plist[@"urlFastCache"];
	if (![storedRow isKindOfClass:[NSString class]] || ![storedRow isEqualToString:entry.rowFile]) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"column_map_row_name_mismatch", @"map_prepare", nil,
			@"The staged column map does not name its row database.", nil);
		return NO;
	}
	NSUInteger mapRowCount = 0;
	if (!MADNumberGetStrictUnsignedInteger(plist[@"rowCounter"], &mapRowCount) ||
		mapRowCount != entry.result.numberOfRows) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"map_row_count_mismatch", @"map_prepare", nil,
			@"The staged column map row count does not match the staged result.", nil);
		return NO;
	}
	plist[@"madPublication"] = @{
		MADReceiptV3MapMarkerSchemaField: MADReceiptV3MapMarkerSchemaName,
		MADReceiptV3MapMarkerPublicationIdField: attempt.publicationId,
		MADReceiptV3MapMarkerEntryGenerationField: entry.generation,
		MADReceiptV3MapMarkerQueryIdentifierField: entry.queryIdentifier,
		MADReceiptV3MapMarkerReceiptVersionField: @3,
	};
	entry.mapPlist = [plist copy];
	entry.marker = [[MADReceiptV3MapMarker alloc] initWithSchema:MADReceiptV3MapMarkerSchemaName
												   publicationId:attempt.publicationId
												 entryGeneration:entry.generation
												 queryIdentifier:entry.queryIdentifier
												  receiptVersion:3];
	NSError *plistError = nil;
	NSData *mapData = [NSPropertyListSerialization dataWithPropertyList:entry.mapPlist
																format:NSPropertyListBinaryFormat_v1_0
															   options:0
																 error:&plistError];
	if (mapData == nil) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorStagingFailed, @"column_map_serialization_failed", @"map_prepare", nil,
			@"The staged column map could not be serialized.", plistError);
		return NO;
	}
	if (MADV3Fault(attempt.configuration, @"map_write_before", error)) return NO;
	NSURL *mapURL = [NSURL fileURLWithPath:entry.mapPath];
	NSError *writeError = nil;
	if (![MADPrivateStorage writePrivateData:mapData toURL:mapURL error:&writeError]) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorStagingFailed, @"column_map_write_failed", @"map_write", nil,
			@"The staged column map could not be written.", writeError);
		return NO;
	}
	if (!MADPublicationSyncPath(entry.mapPath, NO)) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorFinalizationFailed, @"column_map_sync_failed", @"map_write", nil,
			@"The staged column map could not be flushed.", nil);
		return NO;
	}
	if (attempt.promotion) entry.mapCreatedByWriter = YES;
	MADV3Interlock(attempt.configuration, @"map_write_after");
	if (MADV3Fault(attempt.configuration, @"map_write_after", error)) return NO;
	return YES;
}

static BOOL MADV3DigestFileForEntry(MADV3Attempt *attempt,
									MADV3StagedEntry *entry,
									BOOL isRow,
									NSError **error) {
	NSString *stage = isRow ? @"digest_row" : @"digest_map";
	NSString *path = isRow ? entry.rowPath : entry.mapPath;
	MADV3Interlock(attempt.configuration, [stage stringByAppendingString:@"_before"]);
	if (MADV3Fault(attempt.configuration, stage, error)) return NO;
	if (MADV3Cancelled(attempt.configuration)) {
		if (error) *error = MADV3CancelledError(stage);
		return NO;
	}
	MADV3FileIdentity identity;
	NSError *openError = nil;
	int fd = MADV3OpenRegularReadOnly(path, &identity, &openError);
	if (fd < 0) {
		if (error) *error = openError ?: MADV3Error(MADReceiptV3WriterErrorFinalizationFailed, @"file_open_failed", stage, nil,
			@"A staged result file could not be opened for digesting.", nil);
		return NO;
	}
	if (identity.size == 0) {
		MADV3CloseDescriptor(fd);
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorFinalizationFailed, @"file_empty", stage, nil,
			@"A staged result file is empty.", nil);
		return NO;
	}
	MADReceiptV3WriterConfiguration *config = attempt.configuration;
	__block NSUInteger pollCount = 0;
	__block BOOL midHashNotified = NO;
	BOOL (^cancelBlock)(void) = (config.cancellation != nil || config.interlock != nil) ? ^BOOL{
		pollCount += 1;
		if (!midHashNotified && pollCount >= 8 && config.interlock != nil) {
			midHashNotified = YES;
			MADV3Interlock(config, [stage stringByAppendingString:@"_hashing"]);
		}
		return config.cancellation != nil ? config.cancellation() : NO;
	} : nil;
	uint64_t observed = 0;
	NSError *hashError = nil;
	NSData *digest = [MADStreamingSHA256 digestOfDescriptor:fd
											  expectedLength:identity.size
										   hasExpectedLength:YES
													  backend:MADStreamingSHA256BackendAutomatic
												 cancellation:cancelBlock
											observedByteCount:&observed
														error:&hashError];
	if (digest == nil) {
		MADV3CloseDescriptor(fd);
		if (hashError != nil &&
			[hashError.domain isEqualToString:MADStreamingSHA256ErrorDomain] &&
			hashError.code == MADStreamingSHA256ErrorCancelled) {
			if (error) *error = MADV3CancelledError(stage);
			return NO;
		}
		if (error) {
			*error = MADV3Error(MADReceiptV3WriterErrorFinalizationFailed, @"file_digest_failed", stage, nil,
				@"A staged result file could not be digested.", hashError);
		}
		return NO;
	}
	if (observed != identity.size) {
		MADV3CloseDescriptor(fd);
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorFinalizationFailed, @"file_length_changed", stage, nil,
			@"A staged result file length changed while it was being digested.", nil);
		return NO;
	}
	MADV3FileIdentity after = MADV3IdentityFromFD(fd);
	if (!MADV3IdentityEqual(&identity, &after)) {
		MADV3CloseDescriptor(fd);
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorFinalizationFailed, @"file_changed_during_digest", stage, nil,
			@"A staged result file changed while it was being digested.", nil);
		return NO;
	}
	NSString *hex = MADV3HexStringFromDigest(digest);
	if (!MADV3IsLowerHex64(hex)) {
		MADV3CloseDescriptor(fd);
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorFinalizationFailed, @"file_digest_failed", stage, nil,
			@"A staged result digest is malformed.", nil);
		return NO;
	}
	if (isRow) {
		entry.rowFD = fd;
		entry.rowIdentity = identity;
		entry.rowBytes = identity.size;
		entry.rowSha256 = hex;
	} else {
		entry.mapFD = fd;
		entry.mapIdentity = identity;
		entry.mapBytes = identity.size;
		entry.mapSha256 = hex;
	}
	attempt.result.resultBytesDigested += identity.size;
	MADV3Interlock(attempt.configuration, [stage stringByAppendingString:@"_after"]);
	if (MADV3Fault(attempt.configuration, [stage stringByAppendingString:@"_after"], error)) return NO;
	return YES;
}

static BOOL MADV3CopyPromotionRow(MADV3Attempt *attempt, MADV3StagedEntry *entry, NSError **error) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	if ([fileManager fileExistsAtPath:entry.rowPath] || [fileManager fileExistsAtPath:entry.mapPath]) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorPreconditionFailed, @"generation_collision", @"staging", nil,
			@"A candidate generation already exists in the publication cache.", nil);
		return NO;
	}
	NSURL *sourceURL = entry.result.rowDatabaseURL;
	NSString *sourcePath = sourceURL.path;
	if (sourcePath.length == 0 || ![fileManager fileExistsAtPath:sourcePath]) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorEvidenceUnavailable, @"preview_rows_unavailable", @"staging", nil,
			@"The preview result's row database is missing.", nil);
		return NO;
	}
	if (!MADV3FinalizeSourceRow(entry.result, sourcePath, error)) return NO;
	if (MADV3Fault(attempt.configuration, @"stage_row_copy_before", error)) return NO;
	NSError *copyError = nil;
	if (![MADDatabaseSqlite3 copyDatabaseAtURL:sourceURL toURL:[NSURL fileURLWithPath:entry.rowPath] durable:YES error:&copyError]) {
		if (error) {
			*error = MADV3Error(MADReceiptV3WriterErrorStagingFailed, @"row_copy_failed", @"staging", nil,
				@"The preview row database could not be staged for publication.", copyError);
		}
		return NO;
	}
	entry.rowCreatedByWriter = YES;
	MADV3FileIdentity identity = MADV3IdentityFromPathNoFollow(entry.rowPath);
	if (!identity.valid || !identity.regular || identity.size == 0) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorStagingFailed, @"row_copy_failed", @"staging", nil,
			@"The staged row database is missing or invalid.", nil);
		return NO;
	}
	NSString *sidecar = nil;
	if (MADV3PathHasSidecars(entry.rowPath, &sidecar)) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorFinalizationFailed, @"sqlite_pending_state", @"staging", nil,
			@"The staged row database has pending SQLite sidecar state.", nil);
		return NO;
	}
	if (MADV3Fault(attempt.configuration, @"stage_row_copy_after", error)) return NO;
	return YES;
}

static BOOL MADV3NodePlanMatches(NSArray<MADV3StagedEntry *> *entries,
								 NSArray<NSString *> *requiredNodes,
								 NSString **outReason) {
	NSMutableArray<NSString *> *candidate = [NSMutableArray array];
	for (MADV3StagedEntry *entry in entries) {
		if (![entry.queryIdentifier isEqualToString:@"0"]) [candidate addObject:entry.queryIdentifier];
	}
	[candidate sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
		return MADReceiptV3CompareCanonicalDecimalStrings(a, b);
	}];
	NSArray<NSString *> *sortedRequired = [requiredNodes sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
		return MADReceiptV3CompareCanonicalDecimalStrings(a, b);
	}];
	if (candidate.count != sortedRequired.count) {
		if (outReason != NULL) *outReason = candidate.count < sortedRequired.count ? @"missing_required_nodes" : @"unexpected_nodes";
		return NO;
	}
	for (NSUInteger i = 0; i < candidate.count; i++) {
		if (![candidate[i] isEqualToString:sortedRequired[i]]) {
			if (outReason != NULL) *outReason = @"missing_required_nodes";
			return NO;
		}
	}
	return YES;
}

static BOOL MADV3BuildExpectationsForAttempt(MADV3Attempt *attempt, NSError **error) {
	MADExecutionProvenance *provenance = attempt.provenance;
	NSMutableDictionary<NSString *, MADReceiptV3MapObservation *> *observations = [NSMutableDictionary dictionary];
	for (MADV3StagedEntry *entry in attempt.entries) {
		MADReceiptV3MapObservation *observation = [[MADReceiptV3MapObservation alloc]
			initWithMarkerState:MADReceiptV3MapMarkerStatePresent
						marker:entry.marker
		observedColumnMapSha256:entry.mapSha256
		 observedColumnMapBytes:@(entry.mapBytes)];
		observations[entry.generation] = observation;
	}
	attempt.mapObservations = [observations copy];
	BOOL declared = provenance.parameterDeclared.boolValue;
	NSString *declarationDigest = declared ? attempt.targetParameterIdentity.declarationDigest : nil;
	MADReceiptV3Fingerprint *fingerprint = declared ? MADV3FingerprintObject(attempt.targetParameterIdentity) : nil;
	if (declared && (declarationDigest.length != 64 || fingerprint == nil)) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorParameterMismatch, @"parameter_fingerprint_unavailable",
			@"expectations", nil, @"The publication parameter identity is incomplete.", nil);
		return NO;
	}
	MADReceiptV3Expectations *expectations = nil;
	@try {
		expectations = [[MADReceiptV3Expectations alloc]
			initWithExecutionDefinitionDigest:provenance.definitionSnapshot.digest
						executionContextKeyId:provenance.executionContextKeyId
					 executionContextBinding:provenance.executionContextBinding
								   expectedSources:provenance.sources
						  requiredNodeIdentifiers:provenance.definitionSnapshot.requiredNodeIdentifiers
								parameterDeclared:provenance.parameterDeclared
					   parameterDeclarationDigest:declarationDigest
					   parameterValueFingerprint:fingerprint
								 mapObservations:attempt.mapObservations
					   auxiliaryStableMapMarker:nil
					  currentDocumentRevision:nil];
	} @catch (__unused NSException *exception) {
		expectations = nil;
	}
	if (expectations == nil) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"expectations_invalid",
			@"expectations", nil, @"The captured execution evidence is incomplete or inconsistent.", nil);
		return NO;
	}
	attempt.expectations = expectations;
	return YES;
}

static BOOL MADV3PrepareAttempt(MADV3Attempt *attempt, NSError **error) {
	MADReceiptV3WriterConfiguration *config = attempt.configuration;
	MADV3Interlock(config, @"preparation_begin");
	if (MADV3Fault(config, @"preparation_begin", error)) return NO;
	if (MADV3Cancelled(config)) {
		if (error) *error = MADV3CancelledError(@"preparation_begin");
		return NO;
	}
	NSError *privacyError = nil;
	if (![MADPrivateStorage prepareManagedDirectoryAtURL:attempt.cacheDirectory createIfMissing:YES error:&privacyError]) {
		if (error) {
			*error = MADV3Error(MADReceiptV3WriterErrorStagingFailed, @"cache_directory_unavailable", @"preparation", nil,
				@"The publication cache directory could not be prepared privately.", privacyError);
		}
		return NO;
	}
	MADExecutionProvenance *provenance = attempt.provenance;
	NSArray<NSString *> *requiredNodes = provenance.definitionSnapshot.requiredNodeIdentifiers;
	NSString *planReason = nil;
	if (!MADV3NodePlanMatches(attempt.entries, requiredNodes, &planReason)) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorIncompleteNodes, planReason ?: @"node_plan_mismatch",
			@"node_plan", @"incomplete_publication", @"The staged result entries do not match the execution definition's required node plan.", nil);
		return NO;
	}
	for (MADV3StagedEntry *entry in attempt.entries) {
		if (MADV3Cancelled(config)) {
			if (error) *error = MADV3CancelledError(@"staging");
			return NO;
		}
		if (attempt.promotion) {
			BOOL acquired = NO;
			if (!MADV3BeginOwnedLease(attempt.cacheDirectory, entry.generation, &acquired, error)) return NO;
			entry.leaseAcquired = acquired;
		}
		MADV3Interlock(config, @"finalize_row_before_close");
		if (MADV3Fault(config, @"finalize_row_before_close", error)) return NO;
		if (attempt.promotion) {
			if (!MADV3CopyPromotionRow(attempt, entry, error)) return NO;
		} else {
			NSURL *expectedRow = [NSURL fileURLWithPath:entry.rowPath];
			NSURL *actualRow = entry.result.rowDatabaseURL;
			if (actualRow == nil ||
				!MADV3EqualStrings(actualRow.path.stringByStandardizingPath, expectedRow.path.stringByStandardizingPath)) {
				if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"staged_row_path_mismatch", @"finalize_row", nil,
					@"The staged row database is not in the publication cache.", nil);
				return NO;
			}
			if (!MADV3FinalizeSourceRow(entry.result, entry.rowPath, error)) return NO;
		}
		MADV3Interlock(config, @"finalize_row_after_sync");
		if (MADV3Fault(config, @"finalize_row_after_sync", error)) return NO;
		if (!MADV3PrepareMapForEntry(attempt, entry, error)) return NO;
	}
	if (MADV3Cancelled(config)) {
		if (error) *error = MADV3CancelledError(@"preparation_sync");
		return NO;
	}
	MADV3Interlock(config, @"preparation_sync_directory");
	if (MADV3Fault(config, @"preparation_sync_directory", error)) return NO;
	if (!MADV3SyncDirectory(attempt.cacheDirectory.path, error)) return NO;
	MADV3Interlock(config, @"preparation_before_digest");
	for (MADV3StagedEntry *entry in attempt.entries) {
		if (!MADV3DigestFileForEntry(attempt, entry, YES, error)) return NO;
		if (!MADV3DigestFileForEntry(attempt, entry, NO, error)) return NO;
	}
	if (!MADV3BuildExpectationsForAttempt(attempt, error)) return NO;
	NSMutableDictionary *template = [MADV3BuildReceiptDictionary(provenance,
		attempt.publicationId,
		MADV3PlaceholderTimestamp,
		MADV3PlaceholderSHA256,
		attempt.targetParameterIdentity,
		attempt.entries,
		nil,
		error) mutableCopy];
	if (template == nil) return NO;
	attempt.receiptTemplate = [template copy];
	MADV3Interlock(config, @"receipt_prepare_before");
	if (MADV3Fault(config, @"receipt_prepare", error)) return NO;
	// Provisional candidate validation outside the lock.  The final publishedAt
	// and metadataSha256 are finalized only under the publication lock.
	NSDate *now = [NSDate date];
	NSString *provisional = MADV3UTCStringForDate(now);
	int64_t executedEpoch = 0;
	if (!MADReceiptV3ParseUTCTimestamp(provenance.executedAt ?: @"", &executedEpoch)) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"invalid_executed_at", @"receipt_prepare", nil,
			@"The captured execution time is not a valid UTC timestamp.", nil);
		return NO;
	}
	int64_t nowEpoch = MADV3EpochSecondsForDate(now);
	if (provisional == nil || nowEpoch < executedEpoch) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"published_before_executed", @"receipt_prepare", nil,
			@"The publication time precedes the captured execution time.", nil);
		return NO;
	}
	NSData *provisionalData = nil;
	NSString *provisionalMetadata = nil;
	if (!MADV3FinalizeReceiptBytes(attempt.receiptTemplate, provisional, &provisionalData, &provisionalMetadata, error)) return NO;
	if (MADV3ValidateReceiptData(provisionalData, attempt.expectations, error) == nil) return NO;
	attempt.candidatePrepared = YES;
	MADV3Interlock(config, @"preparation_complete");
	return YES;
}

#pragma mark - Commit

static NSDictionary * _Nullable MADV3ParseReceiptDictionaryForManifest(NSData *data) {
	id object = nil;
	@try {
		object = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
	} @catch (__unused NSException *exception) {
		object = nil;
	}
	return [object isKindOfClass:[NSDictionary class]] ? object : nil;
}

static void MADV3CollectReceiptGenerations(MADReceiptV3Receipt * _Nullable receipt,
										   NSDictionary * _Nullable legacyJSON,
										   NSMutableSet<NSString *> *generations) {
	if (receipt != nil) {
		NSString *rootGenerationToken = receipt.generation ?: @"";
		if (rootGenerationToken.length > 0) [generations addObject:rootGenerationToken];
		for (NSString *key in receipt.nodeQueryIdentifiers) {
			MADReceiptV3ResultEntry *node = receipt.nodeEntries[key];
			if (node.generation.length > 0) [generations addObject:node.generation];
		}
	}
	if (legacyJSON != nil) {
		id generation = legacyJSON[@"generation"];
		if ([generation isKindOfClass:[NSString class]]) [generations addObject:generation];
		id nodes = legacyJSON[@"nodes"];
		if ([nodes isKindOfClass:[NSDictionary class]]) {
			for (id key in nodes) {
				id entry = ((NSDictionary *)nodes)[key];
				if ([entry isKindOfClass:[NSDictionary class]]) {
					id token = ((NSDictionary *)entry)[@"generation"];
					if ([token isKindOfClass:[NSString class]]) [generations addObject:token];
				}
			}
		}
	}
}

static BOOL MADV3RevalidateEntryFiles(MADV3StagedEntry *entry, NSError **error) {
	if (entry.rowFD < 0 || entry.mapFD < 0) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorPreconditionFailed, @"descriptor_missing", @"revalidate_files", nil,
			@"A staged result file descriptor is no longer held.", nil);
		return NO;
	}
	MADV3FileIdentity rowPath = MADV3IdentityFromPathNoFollow(entry.rowPath);
	MADV3FileIdentity mapPath = MADV3IdentityFromPathNoFollow(entry.mapPath);
	MADV3FileIdentity rowFD = MADV3IdentityFromFD(entry.rowFD);
	MADV3FileIdentity mapFD = MADV3IdentityFromFD(entry.mapFD);
	MADV3FileIdentity expectedRow = entry.rowIdentity;
	MADV3FileIdentity expectedMap = entry.mapIdentity;
	if (!MADV3IdentityEqual(&rowPath, &expectedRow) || !MADV3IdentityEqual(&rowFD, &expectedRow) ||
		!MADV3IdentityEqual(&mapPath, &expectedMap) || !MADV3IdentityEqual(&mapFD, &expectedMap)) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorPreconditionFailed, @"staged_file_identity_changed", @"revalidate_files", nil,
			@"A staged result file no longer has the identity captured by the digest descriptors.", nil);
		return NO;
	}
	NSString *suffix = nil;
	if (rowPath.size != entry.rowBytes || mapPath.size != entry.mapBytes ||
		MADV3PathHasSidecars(entry.rowPath, &suffix) || MADV3PathHasSidecars(entry.mapPath, &suffix)) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorPreconditionFailed, @"staged_file_metadata_changed", @"revalidate_files", nil,
			@"A staged result file changed size or gained SQLite sidecar state.", nil);
		return NO;
	}
	return YES;
}

static BOOL MADV3SourcesEqual(NSArray<MADReceiptV3Source *> *left, NSArray<MADReceiptV3Source *> *right) {
	if (left.count != right.count) return NO;
	for (NSUInteger i = 0; i < left.count; i++) {
		MADReceiptV3Source *a = left[i];
		MADReceiptV3Source *b = right[i];
		if (![a.driver isEqualToString:b.driver] ||
			![a.identityScheme isEqualToString:b.identityScheme] ||
			![a.identityAlgorithm isEqualToString:b.identityAlgorithm] ||
			![a.identityKeyId isEqualToString:b.identityKeyId] ||
			![a.identityDigest isEqualToString:b.identityDigest]) return NO;
	}
	return YES;
}

static NSDictionary<NSString *, id> * _Nullable MADV3CurrentParameterValues(id<MADDocumentDataProtocol> document) {
	if ([document conformsToProtocol:@protocol(MADDocumentPublicationParameterConfiguration)]) {
		return ((id<MADDocumentPublicationParameterConfiguration>)document).publicationParameterValues;
	}
	return nil;
}

static BOOL MADV3CommitLocked(MADV3Attempt *attempt, NSError **error) {
	MADReceiptV3WriterConfiguration *config = attempt.configuration;
	MADExecutionProvenance *provenance = attempt.provenance;
	NSFileManager *fileManager = [NSFileManager defaultManager];
	MADV3Interlock(config, @"lock_acquired_before_revalidate");
	// Revalidate the expected base publication state.
	if (MADV3Fault(config, @"revalidate_base", error)) return NO;
	NSString *manifestPath = [attempt.cacheDirectory.path stringByAppendingPathComponent:[MADURLFactory publicationManifestFileName]];
	NSData *currentData = [fileManager fileExistsAtPath:manifestPath]
		? [NSData dataWithContentsOfFile:manifestPath] : nil;
	if ([fileManager fileExistsAtPath:manifestPath] && currentData == nil) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorPreconditionFailed, @"base_publication_unreadable", @"revalidate_base", nil,
			@"The current generation receipt cannot be read.", nil);
		return NO;
	}
	MADReceiptV3Receipt *currentReceipt = nil;
	NSDictionary *legacyJSON = nil;
	NSData *currentBytes = nil;
	NSString *classifyReason = nil;
	NSError *classifyError = nil;
	MADV3ReceiptClassification currentClass = MADV3ClassifyReceiptData(currentData, &currentBytes, &currentReceipt,
		&legacyJSON, &classifyReason, &classifyError);
	if (currentClass == MADV3ReceiptClassificationInvalid) {
		if (error) {
			*error = MADV3Error(MADReceiptV3WriterErrorPreconditionFailed, @"base_publication_invalid", @"revalidate_base", nil,
				@"The current publication receipt is invalid or unsupported; it was not replaced.", classifyError);
		}
		return NO;
	}
	NSString *currentToken = @"none";
	if (currentClass == MADV3ReceiptClassificationValidV3 && currentReceipt != nil) {
		currentToken = [NSString stringWithFormat:@"v3:%@:%@", currentReceipt.publicationId, currentReceipt.metadataSha256];
	} else if (currentClass == MADV3ReceiptClassificationLegacy) {
		currentToken = [NSString stringWithFormat:@"legacy:%@", MADV3SHA256Hex(currentData)];
	}
	if (![currentToken isEqualToString:attempt.expectedBaseToken]) {
		NSString *reason = @"base_publication_changed";
		if ([attempt.expectedBaseToken isEqualToString:@"none"]) reason = @"newer_publication";
		else if ([attempt.expectedBaseToken hasPrefix:@"v3:"] && [currentToken hasPrefix:@"v3:"]) reason = @"superseded_publication";
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorStalePublication, reason, @"revalidate_base", nil,
			@"A newer or changed publication appeared while this publication was being prepared.", nil);
		return NO;
	}
	attempt.previousManifestData = currentBytes;
	if (currentClass == MADV3ReceiptClassificationValidV3 && currentReceipt != nil) {
		attempt.previousPublicationId = currentReceipt.publicationId;
	}
	NSMutableSet<NSString *> *currentGenerations = [NSMutableSet set];
	MADV3CollectReceiptGenerations(currentReceipt, legacyJSON, currentGenerations);
	attempt.result.previousPublicationId = attempt.previousPublicationId;
	// Revalidate leases, file identity, uniqueness and identifiers.
	if (MADV3Fault(config, @"revalidate_leases", error)) return NO;
	for (MADV3StagedEntry *entry in attempt.entries) {
		if (!MADV3LeasePathOwned(attempt.cacheDirectory, entry.generation)) {
			if (error) *error = MADV3Error(MADReceiptV3WriterErrorPreconditionFailed, @"staging_lease_lost", @"revalidate_leases", nil,
				@"A staging lease is no longer owned by this writer.", nil);
			return NO;
		}
		if ([currentGenerations containsObject:entry.generation]) {
			if (error) *error = MADV3Error(MADReceiptV3WriterErrorPreconditionFailed, @"generation_collision", @"revalidate_leases", nil,
				@"A candidate generation collides with the current publication.", nil);
			return NO;
		}
	}
	if (MADV3Fault(config, @"revalidate_files", error)) return NO;
	for (MADV3StagedEntry *entry in attempt.entries) {
		if (!MADV3RevalidateEntryFiles(entry, error)) return NO;
	}
	if (!MADReceiptV3IsCanonicalUUID(attempt.publicationId) ||
		[currentGenerations containsObject:attempt.publicationId] ||
		MADV3EqualStrings(attempt.publicationId, provenance.executionIdentifier)) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"publication_id_collision", @"revalidate_files", nil,
			@"The candidate publication identifier is invalid or collides with another identity.", nil);
		return NO;
	}
	if (currentClass == MADV3ReceiptClassificationValidV3 && currentReceipt != nil &&
		[currentReceipt.publicationId isEqualToString:attempt.publicationId]) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"publication_id_collision", @"revalidate_files", nil,
			@"The candidate publication identifier collides with the current publication.", nil);
		return NO;
	}
	// Revalidate definition, node plan and parameters against the captured snapshot.
	if (MADV3Fault(config, @"revalidate_definition", error)) return NO;
	NSError *snapshotError = nil;
	MADExecutionDefinitionSnapshot *currentDefinition =
		[MADExecutionDefinitionSnapshot snapshotForDocument:attempt.document error:&snapshotError];
	if (currentDefinition == nil ||
		!MADV3EqualStrings(currentDefinition.scheme, provenance.definitionSnapshot.scheme) ||
		!MADV3EqualStrings(currentDefinition.digest, provenance.definitionSnapshot.digest)) {
		if (error) {
			*error = MADV3Error(MADReceiptV3WriterErrorDefinitionIncompatible, @"execution_definition_mismatch", @"revalidate_definition",
				@"definition_incompatible", @"The document's execution definition changed after execution.", snapshotError);
		}
		return NO;
	}
	if (currentDefinition.parameterDeclared != provenance.parameterDeclared.boolValue) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorDefinitionIncompatible, @"parameter_declaration_mismatch",
			@"revalidate_definition", @"definition_incompatible", @"The document's parameter declarations changed after execution.", nil);
		return NO;
	}
	NSString *planReason = nil;
	if (!MADV3NodePlanMatches(attempt.entries, currentDefinition.requiredNodeIdentifiers, &planReason)) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorIncompleteNodes, planReason ?: @"node_plan_mismatch",
			@"revalidate_definition", @"incomplete_publication", @"The required node plan no longer matches the staged entries.", nil);
		return NO;
	}
	if (MADV3Fault(config, @"revalidate_context", error)) return NO;
	if (MADV3Cancelled(config)) {
		if (error) *error = MADV3CancelledError(@"revalidate_context");
		return NO;
	}
	MADExecutionSourceContextSnapshot *currentSource =
		[MADExecutionSourceContextSnapshot snapshotForDocument:attempt.document
												   documentURL:attempt.documentURL
														 error:&snapshotError];
	if (currentSource == nil || currentSource.observedSessionConnectionOverride ||
		provenance.sourceContextSnapshot == nil ||
		!MADV3EqualStrings(currentSource.digest, provenance.sourceContextSnapshot.digest)) {
		NSString *reason = (currentSource != nil && currentSource.observedSessionConnectionOverride)
			? @"session_source_override_evidence_unavailable"
			: (currentSource == nil ? @"source_context_evidence_unavailable" : @"source_context_mismatch");
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorContextIncompatible, reason, @"revalidate_context",
			@"context_incompatible", @"The effective source context no longer matches the captured execution.", snapshotError);
		return NO;
	}
	if (config.sourceIdentityProvider != nil) {
		NSError *providerError = nil;
		NSArray<MADReceiptV3Source *> *sourcesNow = nil;
		@try {
			sourcesNow = config.sourceIdentityProvider(currentSource, &providerError);
		} @catch (__unused NSException *exception) {
			sourcesNow = nil;
		}
		if (sourcesNow == nil || providerError != nil || provenance.sources == nil ||
			!MADV3SourcesEqual(sourcesNow, provenance.sources)) {
			if (error) *error = MADV3Error(MADReceiptV3WriterErrorContextIncompatible, @"source_identity_changed",
				@"revalidate_context", @"context_incompatible", @"The source identity evidence no longer matches the captured execution.", providerError);
			return NO;
		}
	}
	if (MADV3Fault(config, @"revalidate_parameters", error)) return NO;
	NSDictionary<NSString *, id> *rawValues = attempt.promotion
		? attempt.parameterInputValues : MADV3CurrentParameterValues(attempt.document);
	MADPublicationParameterIdentity *identityNow = nil;
	NSDictionary<NSString *, id> *normalizedNow = nil;
	NSError *parameterError = nil;
	if (!MADV3ResolveTargetParameterIdentity(attempt.document, attempt.cacheDirectory,
			attempt.captureCacheDirectory, provenance, rawValues, &identityNow, &normalizedNow, &parameterError)) {
		if (error) *error = parameterError;
		return NO;
	}
	BOOL parameterChanged = (identityNow == nil) != (attempt.targetParameterIdentity == nil);
	if (!parameterChanged && identityNow != nil) {
		if (!MADV3EqualStrings(identityNow.declarationDigest, attempt.targetParameterIdentity.declarationDigest) ||
			!MADV3EqualObjects(identityNow.valueFingerprint, attempt.targetParameterIdentity.valueFingerprint)) {
			parameterChanged = YES;
		}
	}
	if (parameterChanged) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorParameterMismatch, @"parameter_identity_changed",
			@"revalidate_parameters", nil, @"The effective parameter binding changed while the publication was being prepared.", nil);
		return NO;
	}
	if (attempt.validateCommit != NULL) {
		NSError *validationError = nil;
		if (!attempt.validateCommit(attempt.cacheDirectory, provenance.definitionSnapshot.digest, &validationError)) {
			if (error) {
				*error = validationError ?: MADV3Error(MADReceiptV3WriterErrorPreconditionFailed,
					@"commit_validation_refused", @"revalidate_document", nil,
					@"The document refused the publication at the commit boundary; nothing was published.", nil);
			}
			return NO;
		}
	}
	// Finalize the commit-attempt timestamp and receipt metadata digest under the lock.
	if (MADV3Fault(config, @"finalize_before_timestamp", error)) return NO;
	if (MADV3Cancelled(config)) {
		if (error) *error = MADV3CancelledError(@"finalize_before_timestamp");
		return NO;
	}
	NSDate *now = [NSDate date];
	NSString *publishedAt = MADV3UTCStringForDate(now);
	int64_t executedEpoch = 0;
	int64_t publishedEpoch = MADV3EpochSecondsForDate(now);
	if (publishedAt == nil || !MADReceiptV3ParseUTCTimestamp(provenance.executedAt ?: @"", &executedEpoch)) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"invalid_timestamp", @"finalize_receipt", nil,
			@"The publication or execution timestamp is invalid.", nil);
		return NO;
	}
	if (publishedEpoch < executedEpoch) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"published_before_executed", @"finalize_receipt", nil,
			@"The publication time precedes the captured execution time.", nil);
		return NO;
	}
	NSData *receiptData = nil;
	NSString *metadataSha256 = nil;
	NSError *finalizeError = nil;
	if (!MADV3FinalizeReceiptBytes(attempt.receiptTemplate, publishedAt, &receiptData, &metadataSha256, &finalizeError)) {
		if (error) *error = finalizeError;
		return NO;
	}
	attempt.publishedAt = publishedAt;
	attempt.publishedAtDate = [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)publishedEpoch];
	attempt.metadataSha256 = metadataSha256;
	if (MADV3ValidateReceiptData(receiptData, attempt.expectations, error) == nil) return NO;
	attempt.receiptFileData = receiptData;
	if (MADV3Fault(config, @"finalize_after_metadata", error)) return NO;
	// Prepare the receipt temporary file, flush it, then atomically replace the receipt.
	NSString *tempPath = [attempt.cacheDirectory.path stringByAppendingPathComponent:
		[MADURLFactory publicationReceiptStagingFileNameWithPublicationIdentifier:attempt.publicationId
																processIdentifier:(long long)MADPublicationCurrentProcessIdentifier()]];
	NSURL *tempURL = [NSURL fileURLWithPath:tempPath];
	[fileManager removeItemAtPath:tempPath error:NULL];
	if (MADV3Fault(config, @"receipt_write_temp", error)) return NO;
	NSError *tempWriteError = nil;
	if (![MADPrivateStorage writePrivateData:receiptData toURL:tempURL error:&tempWriteError]) {
		if (error) {
			*error = MADV3Error(MADReceiptV3WriterErrorReceiptWriteFailed, @"receipt_temp_write_failed", @"receipt_write_temp", nil,
				@"The prepared receipt could not be written.", tempWriteError);
		}
		return NO;
	}
	if (MADV3Fault(config, @"receipt_sync_temp", error) ||
		!MADPublicationSyncPath(tempPath, NO)) {
		[fileManager removeItemAtPath:tempPath error:NULL];
		if (error && *error == nil) {
			*error = MADV3Error(MADReceiptV3WriterErrorReceiptWriteFailed, @"receipt_temp_sync_failed", @"receipt_sync_temp", nil,
				@"The prepared receipt could not be flushed.", nil);
		}
		return NO;
	}
	if (MADV3Cancelled(config)) {
		[fileManager removeItemAtPath:tempPath error:NULL];
		if (error) *error = MADV3CancelledError(@"receipt_rename");
		return NO;
	}
	MADV3Interlock(config, @"receipt_before_rename");
	if (MADV3Cancelled(config)) {
		[fileManager removeItemAtPath:tempPath error:NULL];
		if (error) *error = MADV3CancelledError(@"receipt_rename");
		return NO;
	}
	NSError *renameError = nil;
	BOOL renamed = NO;
	NSError *injectedRenameError = nil;
	NSError *injectedVisibleFailure = nil;
	if (MADV3Fault(config, @"receipt_rename_visible_failure", &injectedVisibleFailure)) {
		// Test-only deterministic simulation: the replacement becomes visible
		// but the operation reports an error.  Classification below still runs
		// from the actual readback, exactly as for a real ambiguous rename.
		NSError *replacementError = nil;
		(void)MADV3AtomicReplacePath(tempPath, manifestPath, &replacementError);
		renameError = injectedVisibleFailure;
		renamed = NO;
	} else if (MADV3Fault(config, @"receipt_rename", &injectedRenameError)) {
		// Test-only failure reported at the replacement boundary.  Readback
		// establishes whether the previous state actually survived; unless it
		// does, this is conservatively unconfirmed rather than noncommit.
		renameError = injectedRenameError;
		renamed = NO;
	} else {
		renamed = MADV3AtomicReplacePath(tempPath, manifestPath, &renameError);
	}
	if (!renamed) {
		NSError *readbackFault = nil;
		BOOL readbackInjectedFailure = MADV3Fault(config, @"receipt_readback", &readbackFault);
		NSData *visible = nil;
		NSError *readError = nil;
		MADV3ReceiptFileState readState = readbackInjectedFailure
			? MADV3ReceiptFileUnreadable
			: MADV3ReadReceiptFile(manifestPath, &visible, &readError);
		BOOL previousExisted = attempt.previousManifestData != nil;
		BOOL confirmedPrevious = NO;
		BOOL confirmedAbsent = NO;
		NSString *unconfirmedReason = @"rename_ambiguous";
		if (readState == MADV3ReceiptFilePresent && visible != nil) {
			if ([visible isEqualToData:receiptData]) {
				unconfirmedReason = @"rename_ambiguous";
			} else if (previousExisted && [visible isEqualToData:attempt.previousManifestData]) {
				confirmedPrevious = YES;
			} else {
				unconfirmedReason = @"rename_readback_unexpected";
			}
		} else if (readState == MADV3ReceiptFileMissing) {
			if (!previousExisted) {
				confirmedAbsent = YES;
			} else {
				unconfirmedReason = @"rename_readback_missing_previous";
			}
		} else {
			unconfirmedReason = @"rename_readback_failed";
		}
		if (confirmedPrevious || confirmedAbsent) {
			BOOL tempExists = [fileManager fileExistsAtPath:tempPath];
			if (tempExists) [fileManager removeItemAtPath:tempPath error:NULL];
			if (injectedRenameError != nil) {
				if (error) *error = injectedRenameError;
			} else if (error) {
				*error = MADV3Error(MADReceiptV3WriterErrorReceiptWriteFailed, @"rename_failed", @"receipt_rename", nil,
					@"The receipt could not be replaced; the previous publication remains.", renameError);
			}
			return NO;
		}
		// Candidate visible, unexpected/missing/unreadable readback: noncommit
		// is not established.  Preserve both generations, their leases and the
		// prepared temporary receipt; callers must reconcile from disk.
		MADV3SetResultFailure(attempt, MADReceiptV3WriterOutcomeUnconfirmedPossiblyCommitted,
			MADReceiptV3WriterErrorUnconfirmedCommit, unconfirmedReason, @"receipt_rename", nil,
			@"The receipt replacement reported an error and the visible publication state could not be established as the previous state.", renameError);
		if (error) *error = attempt.result.error;
		return NO;
	}
	// The receipt replacement succeeded.  Confirmation failures are unconfirmed,
	// never "nothing published".
	MADV3Interlock(config, @"receipt_rename_after_before_fsync");
	if (MADV3Cancelled(config)) {
		MADV3SetResultFailure(attempt, MADReceiptV3WriterOutcomeUnconfirmedPossiblyCommitted,
			MADReceiptV3WriterErrorUnconfirmedCommit, @"cancelled_after_replacement", @"receipt_rename", nil,
			@"The publication was cancelled after its receipt replacement; durability is unconfirmed.", nil);
		if (error) *error = attempt.result.error;
		return NO;
	}
	if (MADV3Fault(config, @"receipt_fsync_file_after_rename", error) ||
		!MADPublicationSyncPath(manifestPath, NO)) {
		if (error && *error == nil) {
			*error = MADV3Error(MADReceiptV3WriterErrorUnconfirmedCommit, @"file_sync_failed", @"receipt_fsync", nil,
				@"The published receipt could not be flushed.", nil);
		}
		MADV3SetResultFailure(attempt, MADReceiptV3WriterOutcomeUnconfirmedPossiblyCommitted,
			MADReceiptV3WriterErrorUnconfirmedCommit, @"file_sync_failed", @"receipt_fsync", nil,
			@"The receipt was replaced but its durability could not be confirmed.", *error);
		if (error) *error = attempt.result.error;
		return NO;
	}
	if (MADV3Fault(config, @"receipt_fsync_dir_after_rename", error) ||
		!MADPublicationSyncParentDirectory(manifestPath)) {
		if (error && *error == nil) {
			*error = MADV3Error(MADReceiptV3WriterErrorUnconfirmedCommit, @"directory_sync_failed", @"receipt_fsync", nil,
				@"The published receipt directory could not be flushed.", nil);
		}
		MADV3SetResultFailure(attempt, MADReceiptV3WriterOutcomeUnconfirmedPossiblyCommitted,
			MADReceiptV3WriterErrorUnconfirmedCommit, @"directory_sync_failed", @"receipt_fsync", nil,
			@"The receipt was replaced but its directory durability could not be confirmed.", *error);
		if (error) *error = attempt.result.error;
		return NO;
	}
	attempt.committedReceipt = YES;
	attempt.result.outcome = MADReceiptV3WriterOutcomeCommitted;
	attempt.result.error = nil;
	// Carry the committed manifest in the outcome.  Readers must never re-read
	// generation.json after releasing the lock to learn what this attempt
	// committed: a competing writer may already have published a newer receipt.
	attempt.result.committedManifest = [MADV3ParseReceiptDictionaryForManifest(receiptData) copy];
	return YES;
}

static BOOL MADV3CommitAttempt(MADV3Attempt *attempt, NSError **error) {
	MADReceiptV3WriterConfiguration *config = attempt.configuration;
	NSError *lockError = nil;
	double waitStart = MADV3MonotonicSeconds();
	BOOL (^cancelBlock)(void) = config.cancellation != nil ? ^BOOL{
		return config.cancellation();
	} : nil;
	MADPublicationLock *lock = [MADPublicationLock lockForCacheDirectory:attempt.cacheDirectory
																  timeout:config.lockTimeout
															 cancellation:cancelBlock
																	error:&lockError];
	double waitEnd = MADV3MonotonicSeconds();
	attempt.result.lockWaitSeconds = waitEnd - waitStart;
	if (lock == nil) {
		BOOL cancelled = lockError != nil &&
			[lockError.domain isEqualToString:MADPublicationErrorDomain] &&
			lockError.code == MADPublicationErrorLockCancelled;
		if (cancelled) {
			attempt.result.outcome = MADReceiptV3WriterOutcomeFailedBeforeCommit;
			attempt.result.cancelled = YES;
			attempt.result.error = MADV3CancelledError(@"lock_wait");
		} else {
			NSString *reason = @"lock_unavailable";
			if (lockError != nil && [lockError.domain isEqualToString:MADPublicationErrorDomain] &&
				lockError.code == MADPublicationErrorLockTimeout) reason = @"lock_timeout";
			MADV3SetResultFailure(attempt, MADReceiptV3WriterOutcomeFailedBeforeCommit,
				MADReceiptV3WriterErrorLockFailed, reason, @"lock_wait", nil,
				@"The shared publication lock could not be acquired; nothing was published.", lockError);
		}
		if (error) *error = attempt.result.error;
		return NO;
	}
	double holdStart = MADV3MonotonicSeconds();
	BOOL committed = NO;
	NSError *bodyError = nil;
	@try {
		committed = MADV3CommitLocked(attempt, &bodyError);
	} @finally {
		[lock unlock];
		attempt.result.lockHoldSeconds = MADV3MonotonicSeconds() - holdStart;
	}
	if (!committed && attempt.result.outcome == MADReceiptV3WriterOutcomeFailedBeforeCommit &&
		attempt.result.error == nil) {
		attempt.result.outcome = MADReceiptV3WriterOutcomeFailedBeforeCommit;
		attempt.result.error = bodyError;
	}
	if (error && !committed) *error = attempt.result.error ?: bodyError;
	return committed;
}

#pragma mark - Failure cleanup

static void MADV3ReleaseAcquiredPromotionLeases(MADV3Attempt *attempt) {
	if (!attempt.promotion) return;
	for (MADV3StagedEntry *entry in attempt.entries) {
		if (!entry.leaseAcquired) continue;
		entry.leaseAcquired = NO;
		MADPublicationEndStaging(attempt.cacheDirectory, entry.generation);
	}
}

static void MADV3CleanupUncommittedCandidate(MADV3Attempt *attempt) {
	for (MADV3StagedEntry *entry in attempt.entries) [entry closeDescriptors];
	MADV3BaseState *current = MADV3CaptureBaseState(attempt.cacheDirectory);
	NSMutableSet<NSString *> *protected = [NSMutableSet set];
	if (current.classification == MADV3ReceiptClassificationValidV3) {
		MADReceiptV3Receipt *receipt = MADReceiptV3ParseReceipt(current.receiptBytes, NULL);
		MADV3CollectReceiptGenerations(receipt, nil, protected);
	} else if (current.classification == MADV3ReceiptClassificationLegacy) {
		MADReceiptV3Receipt *receipt = nil;
		NSDictionary *legacy = nil;
		MADV3ClassifyReceiptData(current.receiptBytes, NULL, &receipt, &legacy, NULL, NULL);
		MADV3CollectReceiptGenerations(receipt, legacy, protected);
	}
	NSFileManager *fileManager = [NSFileManager defaultManager];
	for (MADV3StagedEntry *entry in attempt.entries) {
		if (entry.generation.length == 0) continue;
		if (![protected containsObject:entry.generation]) {
			for (NSString *path in @[entry.mapPath ?: @"", entry.rowPath ?: @""]) {
				if (path.length == 0) continue;
				MADV3FileIdentity identity = MADV3IdentityFromPathNoFollow(path);
				if (identity.valid && identity.regular) [fileManager removeItemAtPath:path error:NULL];
			}
		}
	}
	MADV3ReleaseAcquiredPromotionLeases(attempt);
}

#pragma mark - Post-commit maintenance

static NSData *MADV3FormatMarkerCommittedData(void) {
	NSDictionary *marker = @{
		@"version": @1,
		@"format": @"mad-generation",
		@"state": @"committed",
	};
	NSData *encoded = [NSJSONSerialization dataWithJSONObject:marker options:0 error:NULL];
	if (encoded == nil) return nil;
	NSMutableData *data = [encoded mutableCopy];
	uint8_t newline = '\n';
	[data appendBytes:&newline length:1];
	return [data copy];
}

static BOOL MADV3WriteFormatMarkerCommitted(NSURL *cacheDirectory, NSError **error) {
	NSData *data = MADV3FormatMarkerCommittedData();
	if (data == nil) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorFinalizationFailed, @"marker_encode_failed", @"format_marker", nil,
			@"The publication-format marker could not be encoded.", nil);
		return NO;
	}
	NSURL *url = [cacheDirectory URLByAppendingPathComponent:[MADURLFactory publicationFormatFileName]];
	NSError *privacyError = nil;
	if (![MADPrivateStorage writePrivateData:data toURL:url error:&privacyError]) {
		if (error) {
			*error = MADV3Error(MADReceiptV3WriterErrorFinalizationFailed, @"format_marker_write_failed", @"format_marker", nil,
				@"The publication-format marker could not be written.", privacyError);
		}
		return NO;
	}
	NSString *markerPath = url.path ?: @"";
	if (!MADPublicationSyncPath(markerPath, NO) || !MADPublicationSyncParentDirectory(markerPath)) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorFinalizationFailed, @"format_marker_sync_failed", @"format_marker", nil,
			@"The publication-format marker could not be flushed.", nil);
		return NO;
	}
	return YES;
}

static void MADV3PerformMaintenance(MADV3Attempt *attempt) {
	MADReceiptV3WriterConfiguration *config = attempt.configuration;
	MADV3StagedEntry *rootEntry = attempt.entries.firstObject;
	__block NSString *stableTempPath = nil;
	NSURL *stableURL = attempt.stableMapURL;
	if (stableURL != nil && rootEntry != nil && rootEntry.mapPath != nil &&
		![stableURL.path.stringByStandardizingPath isEqualToString:rootEntry.mapPath.stringByStandardizingPath]) {
		stableTempPath = [attempt.cacheDirectory.path stringByAppendingPathComponent:
			[MADURLFactory publicationStableStagingFileNameWithGeneration:attempt.publicationId
				identifier:[NSString stringWithFormat:@"%lld-%@", (long long)MADPublicationCurrentProcessIdentifier(), MADV3NewLowercaseUUID()]]];
		NSError *copyError = nil;
		if (![MADPrivateStorage copyPrivateFileAtURL:[NSURL fileURLWithPath:rootEntry.mapPath]
												toURL:[NSURL fileURLWithPath:stableTempPath]
											  durable:YES
												error:&copyError]) {
			[attempt.maintenanceWarnings addObject:@"stable_map_prepare_failed"];
			stableTempPath = nil;
		}
	}
	NSError *telemetryFault = nil;
	if (MADV3Fault(config, @"maintenance_telemetry", &telemetryFault)) {
		[attempt.maintenanceWarnings addObject:@"telemetry_write_failed"];
	} else if (attempt.telemetry != nil && attempt.publishedAtDate != nil) {
		NSMutableArray<NSString *> *nodeIdentifiers = [NSMutableArray array];
		for (MADV3StagedEntry *entry in attempt.entries) {
			if (![entry.queryIdentifier isEqualToString:@"0"]) [nodeIdentifiers addObject:entry.generation];
		}
		MADRefreshTelemetry *published = [[attempt.telemetry telemetryBySettingPublishedAt:attempt.publishedAtDate]
			telemetryBySettingNodeGenerationIdentifiers:[nodeIdentifiers copy]];
		NSError *telemetryError = nil;
		if (!MADRefreshTelemetryWriteSidecar(published, attempt.cacheDirectory, &telemetryError)) {
			[attempt.maintenanceWarnings addObject:@"telemetry_write_failed"];
		} else {
			attempt.publishedTelemetry = published;
		}
	}
	MADV3Interlock(config, @"maintenance_before_lock");
	NSError *lockError = nil;
	__block BOOL maintenanceRan = NO;
	BOOL ran = MADPublicationWithLock(attempt.cacheDirectory, config.lockTimeout, &lockError, ^BOOL(NSError **blockError) {
		(void)blockError;
		NSData *currentData = [NSData dataWithContentsOfFile:
			[(attempt.cacheDirectory.path ?: @"") stringByAppendingPathComponent:[MADURLFactory publicationManifestFileName]]];
		MADReceiptV3Receipt *receipt = nil;
		MADV3ReceiptClassification classification = MADV3ClassifyReceiptData(currentData, NULL, &receipt, NULL, NULL, NULL);
		if (classification != MADV3ReceiptClassificationValidV3 || receipt == nil ||
			![receipt.publicationId isEqualToString:attempt.publicationId] ||
			![receipt.metadataSha256 isEqualToString:attempt.metadataSha256]) {
			[attempt.maintenanceWarnings addObject:@"maintenance_superseded"];
			if (stableTempPath != nil) [[NSFileManager defaultManager] removeItemAtPath:stableTempPath error:NULL];
			maintenanceRan = YES;
			return YES;
		}
		MADV3Interlock(config, @"maintenance_in_lock");
		// Stable compatibility map.
		if (stableTempPath != nil && stableURL != nil) {
			NSError *faultError = nil;
			if (MADV3Fault(config, @"maintenance_stable_map", &faultError)) {
				[attempt.maintenanceWarnings addObject:@"stable_map_write_failed"];
			} else {
				NSError *replaceError = nil;
				BOOL replaced = MADV3AtomicReplacePath(stableTempPath, stableURL.path, &replaceError);
				if (!replaced) {
					[attempt.maintenanceWarnings addObject:@"stable_map_write_failed"];
				} else if (!MADPublicationSyncPath(stableURL.path ?: @"", NO) ||
						   !MADPublicationSyncParentDirectory(stableURL.path ?: @"")) {
					[attempt.maintenanceWarnings addObject:@"stable_map_sync_failed"];
				}
			}
			[[NSFileManager defaultManager] removeItemAtPath:stableTempPath error:NULL];
			stableTempPath = nil;
		}
		// Publication-format marker.
		NSError *markerFault = nil;
		if (MADV3Fault(config, @"maintenance_format_marker", &markerFault)) {
			[attempt.maintenanceWarnings addObject:@"format_marker_write_failed"];
		} else {
			NSError *markerError = nil;
			if (!MADV3WriteFormatMarkerCommitted(attempt.cacheDirectory, &markerError)) {
				[attempt.maintenanceWarnings addObject:@"format_marker_write_failed"];
			}
		}
		// Prune unreferenced generations and obsolete telemetry.
		NSError *pruneFault = nil;
		if (MADV3Fault(config, @"maintenance_prune", &pruneFault)) {
			[attempt.maintenanceWarnings addObject:@"prune_failed"];
		} else {
			NSDictionary *currentManifest = MADV3ParseReceiptDictionaryForManifest(currentData);
			MADPublicationPruneCache(attempt.cacheDirectory, nil, attempt.previousManifestData,
				currentManifest, stableURL, nil, YES);
		}
		maintenanceRan = YES;
		return YES;
	});
	if (!ran || !maintenanceRan) {
		[attempt.maintenanceWarnings addObject:@"maintenance_lock_failed"];
		if (stableTempPath != nil) [[NSFileManager defaultManager] removeItemAtPath:stableTempPath error:NULL];
	}
	attempt.result.maintenanceWarnings = [attempt.maintenanceWarnings copy];
	attempt.result.maintenancePending = attempt.maintenanceWarnings.count > 0;
}

static BOOL MADV3ExecuteAttempt(MADV3Attempt *attempt, MADReceiptV3WriterResult * _Nullable * _Nullable resultOut, NSError **error) {
	MADReceiptV3WriterResult *result = attempt.result;
	result.publicationId = attempt.publicationId;
	result.generation = attempt.entries.firstObject.generation;
	result.executedAt = attempt.provenance.executedAt;
	result.executionIdentifier = attempt.provenance.executionIdentifier;
	double prepStart = MADV3MonotonicSeconds();
	NSError *prepError = nil;
	BOOL prepared = NO;
	@try {
		prepared = MADV3PrepareAttempt(attempt, &prepError);
	} @catch (NSException *exception) {
		prepared = NO;
		prepError = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"preparation_exception", @"preparation", nil,
			@"The publication preparation failed.", nil);
	}
	result.preparationSeconds = MADV3MonotonicSeconds() - prepStart;
	if (!prepared) {
		result.outcome = MADReceiptV3WriterOutcomeFailedBeforeCommit;
		result.error = prepError ?: MADV3Error(MADReceiptV3WriterErrorStagingFailed, @"preparation_failed", @"preparation", nil,
			@"The publication could not be prepared.", nil);
		result.cancelled = result.error.code == MADReceiptV3WriterErrorCancelled ||
			[result.error.userInfo[MADReceiptV3WriterReasonErrorKey] isEqualToString:@"cancelled"];
		MADV3CleanupUncommittedCandidate(attempt);
		if (attempt.configuration.publicationObserver != nil) attempt.configuration.publicationObserver(result);
		if (resultOut != NULL) *resultOut = result;
		if (error) *error = result.error;
		return NO;
	}
	NSError *commitError = nil;
	BOOL committed = NO;
	@try {
		committed = MADV3CommitAttempt(attempt, &commitError);
	} @catch (NSException *exception) {
		committed = NO;
		commitError = MADV3Error(MADReceiptV3WriterErrorPreconditionFailed, @"commit_exception", @"commit", nil,
			@"The publication commit failed.", nil);
	}
	result.publicationId = attempt.publicationId;
	result.publishedAt = attempt.publishedAt;
	result.metadataSha256 = attempt.metadataSha256;
	result.previousPublicationId = attempt.previousPublicationId;
	if (committed) {
		result.outcome = MADReceiptV3WriterOutcomeCommitted;
		result.error = nil;
		@try {
			MADV3PerformMaintenance(attempt);
		} @catch (NSException *exception) {
			[attempt.maintenanceWarnings addObject:@"maintenance_exception"];
		}
		MADV3ReleaseAcquiredPromotionLeases(attempt);
		result.maintenanceWarnings = [attempt.maintenanceWarnings copy];
		result.maintenancePending = attempt.maintenanceWarnings.count > 0;
	} else if (result.outcome == MADReceiptV3WriterOutcomeUnconfirmedPossiblyCommitted) {
		if (result.error == nil) {
			MADV3SetResultFailure(attempt, MADReceiptV3WriterOutcomeUnconfirmedPossiblyCommitted,
				MADReceiptV3WriterErrorUnconfirmedCommit, @"durability_unconfirmed", @"commit", nil,
				@"The receipt replacement may have been published, but its durability could not be confirmed.", commitError);
			result.error = attempt.result.error;
		}
	} else {
		result.outcome = MADReceiptV3WriterOutcomeFailedBeforeCommit;
		result.publishedAt = nil;
		result.metadataSha256 = nil;
		if (result.error == nil) {
			result.error = commitError ?: MADV3Error(MADReceiptV3WriterErrorPreconditionFailed, @"commit_failed", @"commit", nil,
				@"The publication commit was refused before replacement.", nil);
		}
		if (result.error.code == MADReceiptV3WriterErrorCancelled ||
			[result.error.userInfo[MADReceiptV3WriterReasonErrorKey] isEqualToString:@"cancelled"]) {
			result.cancelled = YES;
		}
		MADV3CleanupUncommittedCandidate(attempt);
	}
	if (attempt.configuration.publicationObserver != nil) attempt.configuration.publicationObserver(result);
	if (resultOut != NULL) *resultOut = result;
	if (error) *error = result.error;
	return committed;
}

#pragma mark - Capture and staging entry construction

static NSArray<MADV3StagedEntry *> * _Nullable MADV3BuildEntries(NSURL *cacheDirectory,
																MADDataResult *rootResult,
																NSDictionary<NSNumber *, MADDataResult *> *nodeResults,
																NSError **error) {
	MADV3StagedEntry *root = MADV3StagedEntryForResult(rootResult, @"0", cacheDirectory, error);
	if (root == nil) return nil;
	NSMutableArray<MADV3StagedEntry *> *entries = [NSMutableArray arrayWithObject:root];
	NSArray<NSNumber *> *keys = [[nodeResults allKeys] sortedArrayUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
		return [a compare:b];
	}];
	NSMutableSet<NSString *> *generations = [NSMutableSet setWithObject:root.generation];
	for (NSNumber *key in keys) {
		MADDataResult *node = nodeResults[key];
		if (node == nil || node.identifier.length == 0) continue;
		if (key.longLongValue <= 0) {
			if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"invalid_node_identifier", @"entries", nil,
				@"A node result has an invalid query identifier.", nil);
			return nil;
		}
		NSString *qid = [NSString stringWithFormat:@"%lld", (long long)key.longLongValue];
		MADV3StagedEntry *entry = MADV3StagedEntryForResult(node, qid, cacheDirectory, error);
		if (entry == nil) return nil;
		if ([generations containsObject:entry.generation]) {
			if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"duplicate_generation", @"entries", nil,
				@"Two staged results share a generation identifier.", nil);
			return nil;
		}
		[generations addObject:entry.generation];
		[entries addObject:entry];
	}
	return [entries copy];
}

#pragma mark - Capture

MADReceiptV3CapturedExecution * _Nullable MADReceiptV3WriterCaptureExecutionForDocument(
		id<MADDocumentDataProtocol> document,
		NSURL * _Nullable documentURL,
		NSURL *cacheDirectory,
		MADDataResult *rootResult,
		NSDictionary<NSNumber *, MADDataResult *> * _Nullable nodeResults,
		MADReceiptV3WriterConfiguration *configuration,
		BOOL requireComplete,
		NSError **error) {
	if (document == nil || cacheDirectory == nil || rootResult == nil || configuration == nil) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInvalidInput, @"invalid_input", @"capture", nil,
			@"The execution snapshot requires a document, cache directory, result and configuration.", nil);
		return nil;
	}
	NSString *rootGeneration = rootResult.identifier ?: @"";
	if (!MADReceiptV3IsCanonicalUUID(rootGeneration)) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"invalid_generation_token", @"capture", nil,
			@"The produced result generation is not a canonical lowercase UUID.", nil);
		return nil;
	}
	NSURL *effectiveURL = documentURL;
	if (effectiveURL == nil && [document respondsToSelector:@selector(fileURL)]) {
		effectiveURL = [(id)document fileURL];
	}
	NSString *revision = nil;
	if (effectiveURL != nil && [[NSFileManager defaultManager] fileExistsAtPath:effectiveURL.path ?: @""]) {
		NSError *readError = nil;
		revision = MADPublicationDocumentFingerprint(effectiveURL, &readError);
		if (revision == nil && requireComplete) {
			if (error) {
				*error = MADV3Error(MADReceiptV3WriterErrorEvidenceUnavailable, @"document_revision_unavailable", @"capture", nil,
					@"The document revision could not be captured for the execution.", readError);
			}
			return nil;
		}
	}
	NSDate *captureDate = [NSDate date];
	NSString *executedAt = MADV3UTCStringForDate(captureDate);
	if (executedAt == nil) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"invalid_executed_at", @"capture", nil,
			@"The execution time could not be captured.", nil);
		return nil;
	}
	NSString *executionIdentifier = MADV3NewLowercaseUUID();
	if (!MADReceiptV3IsCanonicalUUID(executionIdentifier)) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"invalid_execution_identity", @"capture", nil,
			@"A fresh execution identifier could not be generated.", nil);
		return nil;
	}
	NSArray<MADQLParameterDeclaration *> *declarations = nil;
	NSError *declarationError = nil;
	if (!MADPublicationParameterDeclarationsForDocument(document, &declarations, NULL, &declarationError)) {
		if (error) {
			*error = MADV3Error(MADReceiptV3WriterErrorEvidenceUnavailable, @"parameter_declarations_unavailable", @"capture", nil,
				@"The document's parameter declarations could not be read.", declarationError);
		}
		return nil;
	}
	BOOL declared = declarations.count > 0;
	NSString *declarationDigest = MADPublicationParameterDeclarationDigest(declarations);
	MADReceiptV3Fingerprint *valueFingerprint = nil;
	NSError *parameterError = nil;
	NSDictionary<NSString *, id> *rawValues = MADV3CurrentParameterValues(document);
	if (declared) {
		NSDictionary<NSString *, id> *normalized = nil;
		if (MADPublicationNormalizeParameterValues(declarations, rawValues, YES, &normalized, &parameterError) && normalized != nil) {
			MADPublicationParameterIdentity *identity = MADPublicationParameterIdentityForDeclarations(
				declarations, normalized, cacheDirectory, YES, YES, &parameterError);
			NSDictionary *fingerprint = identity.valueFingerprint;
			if ([fingerprint isKindOfClass:[NSDictionary class]]) {
				NSDictionary *fp = (NSDictionary *)fingerprint;
				id schemeValue = fp[@"scheme"];
				id algorithmValue = fp[@"algorithm"];
				id keyIdValue = fp[@"keyId"];
				id digestValue = fp[@"digest"];
				if ([schemeValue isKindOfClass:[NSString class]] &&
					[algorithmValue isKindOfClass:[NSString class]] &&
					[keyIdValue isKindOfClass:[NSString class]] &&
					[digestValue isKindOfClass:[NSString class]]) {
					valueFingerprint = [[MADReceiptV3Fingerprint alloc] initWithScheme:(NSString *)schemeValue
																			 algorithm:(NSString *)algorithmValue
																				 keyId:(NSString *)keyIdValue
																				digest:(NSString *)digestValue];
				}
			}
		}
		if (valueFingerprint == nil && requireComplete) {
			if (error) {
				*error = MADV3Error(MADReceiptV3WriterErrorParameterMismatch, @"parameter_value_binding_invalid", @"capture", nil,
					@"The effective parameter values could not be captured for the execution.", parameterError);
			}
			return nil;
		}
	} else if (rawValues.count > 0) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"unexpected_parameter_values", @"capture", nil,
			@"Parameter values are present for a document that declares none.", nil);
		return nil;
	}
	MADExecutionSourceContextSnapshot *sourceSnapshot =
		[MADExecutionSourceContextSnapshot snapshotForDocument:document documentURL:effectiveURL error:NULL];
	NSArray<MADReceiptV3Source *> *sources = nil;
	if (sourceSnapshot != nil && configuration.sourceIdentityProvider != nil) {
		NSError *providerError = nil;
		@try {
			sources = configuration.sourceIdentityProvider(sourceSnapshot, &providerError);
		} @catch (__unused NSException *exception) {
			sources = nil;
			providerError = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"source_identity_provider_failed", @"capture", nil,
				@"The trusted source identity provider failed.", nil);
		}
		if (providerError != nil) {
			if (error) *error = providerError;
			return nil;
		}
	}
	NSError *provenanceError = nil;
	MADExecutionProvenance *provenance = [MADExecutionProvenance provenanceForDocument:document
																		  documentURL:effectiveURL
															 documentRevisionSha256:revision
																  executionIdentifier:executionIdentifier
																		  executedAt:executedAt
															   executionContextKeyId:configuration.executionContextKeyId
															executionContextBinding:configuration.executionContextBinding
																	expectedSources:sources
																  parameterDeclared:@(declared)
														 parameterDeclarationDigest:(declared ? declarationDigest : nil)
														 parameterValueFingerprint:valueFingerprint
																			error:&provenanceError];
	if (provenance == nil) {
		if (error) {
			*error = MADV3Error(MADReceiptV3WriterErrorEvidenceUnavailable, @"execution_definition_evidence_unavailable", @"capture", nil,
				@"The execution definition could not be captured.", provenanceError);
		}
		return nil;
	}
	if (sourceSnapshot != nil && provenance.sourceContextSnapshot != nil &&
		!MADV3EqualStrings(sourceSnapshot.digest, provenance.sourceContextSnapshot.digest)) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"source_context_evidence_changed", @"capture", nil,
			@"The source context changed while the execution snapshot was being captured.", nil);
		return nil;
	}
	if (requireComplete && !provenance.completeForPublication) {
		NSString *reason = @"incomplete_execution_provenance";
		if (provenance.sourceContextSnapshot == nil) reason = @"source_context_evidence_unavailable";
		else if (provenance.sourceContextSnapshot.observedSessionConnectionOverride) reason = @"session_source_override_evidence_unavailable";
		else if (!MADV3IsLowerHex64(provenance.documentRevisionSha256)) reason = @"document_revision_unavailable";
		else if (provenance.sources == nil) reason = @"source_identity_unavailable";
		else if (declared && valueFingerprint == nil) reason = @"parameter_fingerprint_unavailable";
		if (error) {
			*error = MADV3Error(MADReceiptV3WriterErrorEvidenceUnavailable, reason, @"capture", nil,
				@"The execution snapshot lacks required publication evidence.", nil);
		}
		return nil;
	}
	MADReceiptV3CapturedExecution *capture = [[MADReceiptV3CapturedExecution alloc] init];
	capture.rootGeneration = rootGeneration;
	NSMutableDictionary<NSString *, NSString *> *nodeGenerations = [NSMutableDictionary dictionary];
	NSArray<NSNumber *> *keys = [[nodeResults allKeys] sortedArrayUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) {
		return [a compare:b];
	}];
	for (NSNumber *key in keys) {
		MADDataResult *node = nodeResults[key];
		if (node != nil && node.identifier.length > 0 && key.longLongValue > 0) {
			nodeGenerations[[NSString stringWithFormat:@"%lld", (long long)key.longLongValue]] = node.identifier;
		}
	}
	capture.nodeGenerationsByQueryIdentifier = [nodeGenerations copy];
	capture.documentURLPath = effectiveURL.path.stringByStandardizingPath ?: @"";
	capture.captureCacheDirectoryPath = cacheDirectory.path;
	capture.provenance = provenance;
	if (configuration.captureObserver != nil) configuration.captureObserver(capture);
	return capture;
}

#pragma mark - Staged result publication

BOOL MADReceiptV3WriterPublishStagedResult(id<MADDocumentDataProtocol> document,
											  NSURL *cacheDirectory,
											  NSURL *stableMapURL,
											  MADDataResult *rootResult,
											  NSDictionary<NSNumber *, MADDataResult *> * _Nullable nodeResults,
											  MADExecutionProvenance *provenance,
											  MADRefreshTelemetry * _Nullable telemetry,
											  MADReceiptV3WriterConfiguration *configuration,
											  MADPublicationCommitValidationBlock _Nullable validateCommit,
											  MADReceiptV3WriterResult * _Nullable * _Nullable resultOut,
											  NSError **error) {
	MADReceiptV3WriterResult *failedResult = [[MADReceiptV3WriterResult alloc] init];
	if (document == nil || cacheDirectory == nil || rootResult == nil || provenance == nil || configuration == nil) {
		NSError *inputError = MADV3Error(MADReceiptV3WriterErrorInvalidInput, @"invalid_input", @"publish", nil,
			@"The publication requires a document, cache directory, result, provenance and configuration.", nil);
		failedResult.error = inputError;
		if (resultOut != NULL) *resultOut = failedResult;
		if (error) *error = inputError;
		return NO;
	}
	NSError *buildError = nil;
	NSArray<MADV3StagedEntry *> *entries = MADV3BuildEntries(cacheDirectory, rootResult, nodeResults ?: @{}, &buildError);
	if (entries == nil) {
		failedResult.error = buildError;
		if (resultOut != NULL) *resultOut = failedResult;
		if (error) *error = buildError;
		return NO;
	}
	if (!provenance.completeForPublication) {
		NSError *evidenceError = MADV3Error(MADReceiptV3WriterErrorEvidenceUnavailable, @"incomplete_execution_provenance", @"publish", nil,
			@"The captured execution evidence is incomplete; nothing was published.", nil);
		failedResult.error = evidenceError;
		if (resultOut != NULL) *resultOut = failedResult;
		if (error) *error = evidenceError;
		return NO;
	}
	if (![provenance.executionContextKeyId isEqualToString:configuration.executionContextKeyId] ||
		![provenance.executionContextBinding isEqualToString:configuration.executionContextBinding]) {
		NSError *contextError = MADV3Error(MADReceiptV3WriterErrorContextIncompatible, @"execution_context_changed", @"publish",
			@"context_incompatible", @"The configured execution context no longer matches the captured execution.", nil);
		failedResult.error = contextError;
		if (resultOut != NULL) *resultOut = failedResult;
		if (error) *error = contextError;
		return NO;
	}
	NSDictionary<NSString *, id> *parameterValues = MADV3CurrentParameterValues(document);
	MADPublicationParameterIdentity *parameterIdentity = nil;
	NSDictionary<NSString *, id> *normalizedValues = nil;
	NSError *parameterError = nil;
	if (!MADV3ResolveTargetParameterIdentity(document, cacheDirectory, cacheDirectory, provenance,
			parameterValues, &parameterIdentity, &normalizedValues, &parameterError)) {
		failedResult.error = parameterError;
		if (resultOut != NULL) *resultOut = failedResult;
		if (error) *error = parameterError;
		return NO;
	}
	MADV3BaseState *base = MADV3CaptureBaseState(cacheDirectory);
	if (base.classification == MADV3ReceiptClassificationInvalid) {
		NSError *baseError = MADV3Error(MADReceiptV3WriterErrorPreconditionFailed, @"base_publication_invalid", @"base_capture", nil,
			@"The existing publication receipt is invalid or unsupported; it was not replaced.", base.error);
		failedResult.error = baseError;
		if (resultOut != NULL) *resultOut = failedResult;
		if (error) *error = baseError;
		return NO;
	}
	NSString *publicationId = MADV3NewLowercaseUUID();
	if (!MADReceiptV3IsCanonicalUUID(publicationId) ||
		MADV3EqualStrings(publicationId, provenance.executionIdentifier) ||
		MADV3EqualStrings(publicationId, rootResult.identifier)) {
		NSError *idError = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"publication_id_unavailable", @"publish", nil,
			@"A fresh publication identifier could not be generated.", nil);
		failedResult.error = idError;
		if (resultOut != NULL) *resultOut = failedResult;
		if (error) *error = idError;
		return NO;
	}
	MADV3Attempt *attempt = [[MADV3Attempt alloc] init];
	attempt.document = document;
	attempt.documentURL = [document respondsToSelector:@selector(fileURL)] ? [(id)document fileURL] : nil;
	attempt.cacheDirectory = cacheDirectory;
	attempt.stableMapURL = stableMapURL;
	attempt.rootResult = rootResult;
	attempt.nodeResults = nodeResults ?: @{};
	attempt.provenance = provenance;
	attempt.configuration = configuration;
	attempt.telemetry = telemetry;
	attempt.validateCommit = validateCommit;
	attempt.entries = entries;
	attempt.targetParameterIdentity = parameterIdentity;
	attempt.parameterInputValues = parameterValues ?: @{};
	attempt.publicationId = publicationId;
	attempt.expectedBaseToken = base.token;
	attempt.captureCacheDirectory = cacheDirectory;
	attempt.promotion = NO;
	attempt.result.publicationId = publicationId;
	attempt.result.generation = entries.firstObject.generation;
	attempt.result.executedAt = provenance.executedAt;
	attempt.result.executionIdentifier = provenance.executionIdentifier;
	BOOL committed = MADV3ExecuteAttempt(attempt, resultOut, error);
	if (!committed && resultOut == NULL && error != NULL && *error == nil) {
		*error = attempt.result.error;
	}
	return committed;
}

#pragma mark - Preview promotion

static NSError *MADV3PromotionErrorFromPlanError(NSError *planError) {
	NSString *category = planError.userInfo[MADReceiptV3FailureCategoryErrorKey];
	NSString *reason = planError.userInfo[MADExecutionDefinitionReasonErrorKey]
		?: planError.userInfo[MADReceiptV3ReasonErrorKey] ?: @"promotion_refused";
	if ([category isEqualToString:@"context_incompatible"]) {
		return MADV3Error(MADReceiptV3WriterErrorContextIncompatible, reason, @"promotion", category,
			@"The current effective sources no longer match the captured preview execution.", planError);
	}
	if ([reason rangeOfString:@"parameter"].location != NSNotFound) {
		return MADV3Error(MADReceiptV3WriterErrorParameterMismatch, reason, @"promotion", category,
			@"The current parameter declarations no longer match the captured preview execution.", planError);
	}
	if ([category isEqualToString:@"definition_incompatible"]) {
		return MADV3Error(MADReceiptV3WriterErrorDefinitionIncompatible, reason, @"promotion", category,
			@"The current execution definition no longer matches the captured preview execution.", planError);
	}
	if ([reason isEqualToString:@"missing_execution_provenance"] || [reason rangeOfString:@"evidence_unavailable"].location != NSNotFound) {
		return MADV3Error(MADReceiptV3WriterErrorEvidenceUnavailable, reason, @"promotion", category,
			@"The preview's execution evidence is missing or incomplete; an explicit refresh is required.", planError);
	}
	return MADV3Error(MADReceiptV3WriterErrorPreconditionFailed, reason, @"promotion", category,
		@"The preview cannot be promoted to a new publication.", planError);
}

BOOL MADReceiptV3WriterPromoteCapturedResult(id<MADDocumentDataProtocol> document,
												NSDictionary<NSString *, id> * _Nullable parameterValues,
												NSError **error) {
	if (document == nil) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInvalidInput, @"invalid_input", @"promotion", nil,
			@"A document is required to promote its preview.", nil);
		return NO;
	}
	MADReceiptV3WriterConfiguration *configuration = MADReceiptV3WriterTestConfigurationForDocument(document);
	MADDocumentExecution *execution = MADReceiptV3WriterExecutionForDocument(document);
	if (configuration == nil || execution == nil) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInvalidInput, @"missing_writer_configuration", @"promotion", nil,
			@"The document has no internal receipt-v3 writer configuration.", nil);
		return NO;
	}
	NSURL *documentURL = [document respondsToSelector:@selector(fileURL)] ? [(id)document fileURL] : nil;
	if (documentURL == nil) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorEvidenceUnavailable, @"document_url_unavailable", @"promotion", nil,
			@"The document location is unavailable for promotion.", nil);
		return NO;
	}
	MADDataResult *rootResult = document.currentResult;
	if (rootResult == nil || rootResult.identifier.length == 0) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorEvidenceUnavailable, @"preview_result_missing", @"promotion", nil,
			@"The session has no preview result to promote.", nil);
		return NO;
	}
	MADReceiptV3CapturedExecution *capture = [execution capturedReceiptV3ExecutionForRootGeneration:rootResult.identifier];
	if (capture == nil || capture.provenance == nil) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorEvidenceUnavailable, @"missing_execution_provenance", @"promotion", nil,
			@"The preview has no captured execution provenance; an explicit refresh is required before promotion.", nil);
		return NO;
	}
	if (!MADV3EqualStrings(capture.documentURLPath, documentURL.path.stringByStandardizingPath)) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorPreconditionFailed, @"save_as_requires_refresh", @"promotion", nil,
			@"A preview is not transferred to another document location by promotion; refresh the saved copy.", nil);
		return NO;
	}
	MADExecutionProvenance *provenance = capture.provenance;
	if (!provenance.completeForPublication) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorEvidenceUnavailable, @"missing_execution_provenance", @"promotion", nil,
			@"The preview's execution provenance is incomplete; an explicit refresh is required.", nil);
		return NO;
	}
	NSURL *stableURL = document.urlDataTableCache;
	NSURL *cacheDirectory = stableURL.URLByDeletingLastPathComponent;
	if (cacheDirectory == nil) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorEvidenceUnavailable, @"cache_location_unavailable", @"promotion", nil,
			@"The document has no publication cache location.", nil);
		return NO;
	}
	NSDate *now = [NSDate date];
	NSString *publicationId = MADV3NewLowercaseUUID();
	NSError *planError = nil;
	MADExecutionPreviewPromotionPlan *plan = MADExecutionPreviewPromotionCreate(provenance, document, documentURL,
		publicationId, now, &planError);
	if (plan == nil) {
		NSError *mapped = MADV3PromotionErrorFromPlanError(planError);
		if (error) *error = mapped;
		return NO;
	}
	if (!MADV3EqualStrings(plan.publicationIdentifier, publicationId) ||
		!MADV3EqualStrings(plan.executionIdentifier, provenance.executionIdentifier) ||
		!MADV3EqualStrings(plan.executedAt, provenance.executedAt)) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"promotion_plan_inconsistent", @"promotion", nil,
			@"The promotion plan did not preserve the captured execution identity.", nil);
		return NO;
	}
	NSDictionary<NSNumber *, MADDataResult *> *nodeResults = document.nodeResults ?: @{};
	NSError *entriesError = nil;
	NSArray<MADV3StagedEntry *> *entries = MADV3BuildEntries(cacheDirectory, rootResult, nodeResults, &entriesError);
	if (entries == nil) {
		if (error) *error = entriesError;
		return NO;
	}
	NSMutableDictionary<NSString *, NSString *> *candidateNodes = [NSMutableDictionary dictionary];
	for (MADV3StagedEntry *entry in entries) {
		if ([entry.queryIdentifier isEqualToString:@"0"]) {
			if (![entry.generation isEqualToString:capture.rootGeneration]) {
				if (error) *error = MADV3Error(MADReceiptV3WriterErrorInconsistentEvidence, @"preview_result_changed", @"promotion", nil,
					@"The preview root result changed after its execution snapshot was captured.", nil);
				return NO;
			}
		} else {
			candidateNodes[entry.queryIdentifier] = entry.generation;
		}
	}
	if (![candidateNodes isEqualToDictionary:capture.nodeGenerationsByQueryIdentifier]) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorIncompleteNodes, @"preview_nodes_changed", @"promotion", nil,
			@"The preview node results changed after the execution snapshot was captured.", nil);
		return NO;
	}
	NSURL *captureCacheURL = [NSURL fileURLWithPath:capture.captureCacheDirectoryPath isDirectory:YES];
	NSDictionary<NSString *, id> *rawValues = parameterValues ?: (MADV3CurrentParameterValues(document) ?: @{});
	MADPublicationParameterIdentity *parameterIdentity = nil;
	NSDictionary<NSString *, id> *normalizedValues = nil;
	NSError *parameterError = nil;
	if (!MADV3ResolveTargetParameterIdentity(document, cacheDirectory, captureCacheURL, provenance,
			rawValues, &parameterIdentity, &normalizedValues, &parameterError)) {
		if (error) *error = parameterError;
		return NO;
	}
	MADV3BaseState *base = MADV3CaptureBaseState(cacheDirectory);
	if (base.classification == MADV3ReceiptClassificationInvalid) {
		if (error) {
			*error = MADV3Error(MADReceiptV3WriterErrorPreconditionFailed, @"base_publication_invalid", @"base_capture", nil,
				@"The existing publication receipt is invalid or unsupported; it was not replaced.", base.error);
		}
		return NO;
	}
	MADV3Attempt *attempt = [[MADV3Attempt alloc] init];
	attempt.document = document;
	attempt.documentURL = documentURL;
	attempt.cacheDirectory = cacheDirectory;
	attempt.stableMapURL = stableURL;
	attempt.rootResult = rootResult;
	attempt.nodeResults = nodeResults;
	attempt.provenance = provenance;
	attempt.configuration = configuration;
	attempt.entries = entries;
	attempt.targetParameterIdentity = parameterIdentity;
	attempt.parameterInputValues = rawValues;
	attempt.publicationId = publicationId;
	attempt.expectedBaseToken = base.token;
	attempt.captureCacheDirectory = captureCacheURL;
	attempt.promotion = YES;
	attempt.result.publicationId = publicationId;
	attempt.result.generation = entries.firstObject.generation;
	attempt.result.executedAt = provenance.executedAt;
	attempt.result.executionIdentifier = provenance.executionIdentifier;
	NSError *publishError = nil;
	MADReceiptV3WriterResult *unusedResult = nil;
	BOOL committed = MADV3ExecuteAttempt(attempt, &unusedResult, &publishError);
	if (committed) {
		[execution forgetCapturedReceiptV3ExecutionForRootGeneration:rootResult.identifier];
		if (error) *error = nil;
		return YES;
	}
	if (error) *error = publishError ?: attempt.result.error;
	return NO;
}

#pragma mark - Cache inspection

static BOOL MADV3BinaryPlistDictionary(NSData *data, NSDictionary **outPlist) {
	if (outPlist != NULL) *outPlist = nil;
	if (data.length == 0) return NO;
	NSPropertyListFormat format = 0;
	id object = nil;
	@try {
		object = [NSPropertyListSerialization propertyListWithData:data
														   options:NSPropertyListImmutable
															format:&format
															 error:NULL];
	} @catch (__unused NSException *exception) {
		object = nil;
	}
	if (![object isKindOfClass:[NSDictionary class]]) return NO;
	if (outPlist != NULL) *outPlist = object;
	return YES;
}

static BOOL MADV3MapPlistHasV3Marker(NSDictionary *plist) {
	if (plist == nil) return NO;
	id marker = plist[@"madPublication"];
	if (marker == nil) return NO;
	return [marker isKindOfClass:[NSDictionary class]];
}

static MADReceiptV3CacheInspection *MADV3InspectCacheInternal(NSURL *cacheDirectory,
															  NSURL * _Nullable stableMapURL,
															  BOOL *outCandidateOrphans,
															  NSError **error) {
	if (outCandidateOrphans != NULL) *outCandidateOrphans = NO;
	MADReceiptV3CacheInspection *inspection = [[MADReceiptV3CacheInspection alloc] init];
	if (cacheDirectory == nil || cacheDirectory.path.length == 0) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInvalidInput, @"invalid_cache_directory", @"inspect", nil,
			@"A cache directory is required for publication inspection.", nil);
		return nil;
	}
	NSFileManager *fileManager = [NSFileManager defaultManager];
	BOOL isDirectory = NO;
	NSString *cachePath = cacheDirectory.path ?: @"";
	BOOL exists = [fileManager fileExistsAtPath:cachePath isDirectory:&isDirectory];
	if (!exists) return inspection;
	if (!isDirectory) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInvalidInput, @"cache_not_directory", @"inspect", nil,
			@"The publication cache path is not a directory.", nil);
		return nil;
	}
	NSString *manifestPath = [cacheDirectory.path stringByAppendingPathComponent:[MADURLFactory publicationManifestFileName]];
	if ([fileManager fileExistsAtPath:manifestPath]) {
		NSError *readError = nil;
		NSData *data = [NSData dataWithContentsOfURL:[NSURL fileURLWithPath:manifestPath] options:0 error:&readError];
		if (data == nil) {
			inspection.state = MADReceiptV3CachePublicationStateInvalidModern;
			inspection.failureReason = @"receipt_unreadable";
			inspection.error = readError;
			return inspection;
		}
		inspection.receiptSha256 = MADV3SHA256Hex(data);
		MADReceiptV3Receipt *receipt = nil;
		NSDictionary *legacy = nil;
		NSString *reason = nil;
		NSError *classifyError = nil;
		MADV3ReceiptClassification classification = MADV3ClassifyReceiptData(data, NULL, &receipt, &legacy, &reason, &classifyError);
		if (classification == MADV3ReceiptClassificationValidV3 && receipt != nil) {
			inspection.state = MADReceiptV3CachePublicationStateValidV3;
			inspection.publicationId = receipt.publicationId;
			inspection.generation = receipt.generation;
			inspection.publishedAt = receipt.publishedAt;
			inspection.executedAt = receipt.execution.executedAt;
			inspection.executionIdentifier = receipt.execution.identifier;
			inspection.metadataSha256 = receipt.metadataSha256;
			inspection.documentRevisionSha256 = receipt.documentRevisionSha256;
			return inspection;
		}
		if (classification == MADV3ReceiptClassificationLegacy && legacy != nil) {
			inspection.state = MADReceiptV3CachePublicationStateLegacy;
			inspection.generation = legacy[@"generation"];
			inspection.publishedAt = legacy[@"publishedAt"];
			return inspection;
		}
		inspection.state = MADReceiptV3CachePublicationStateInvalidModern;
		inspection.failureReason = reason ?: @"malformed_receipt";
		inspection.error = classifyError;
		return inspection;
	}
	// No receipt.  Modern evidence without a receipt is incomplete/stripped and
	// must fail closed; staged candidates with matching leases are orphan
	// candidates, not a stripped publication.
	NSString *formatPath = [cacheDirectory.path stringByAppendingPathComponent:[MADURLFactory publicationFormatFileName]];
	if ([fileManager fileExistsAtPath:formatPath]) {
		inspection.state = MADReceiptV3CachePublicationStateInvalidModern;
		inspection.failureReason = @"publication_not_committed";
		return inspection;
	}
	NSString *stableName = stableMapURL.lastPathComponent;
	NSArray<NSString *> *names = [[fileManager contentsOfDirectoryAtPath:(cacheDirectory.path ?: @"") error:NULL]
		sortedArrayUsingSelector:@selector(compare:)];
	BOOL orphanEvidence = NO;
	BOOL invalidEvidence = NO;
	NSString *invalidReason = nil;
	for (NSString *name in names) {
		if (![name.pathExtension isEqualToString:@"mdcache"]) continue;
		BOOL isStable = stableName.length > 0 && [name isEqualToString:stableName];
		NSData *mapData = [NSData dataWithContentsOfFile:[(cacheDirectory.path ?: @"") stringByAppendingPathComponent:name]];
		NSDictionary *plist = nil;
		BOOL hasMarker = MADV3BinaryPlistDictionary(mapData, &plist) && MADV3MapPlistHasV3Marker(plist);
		if (isStable) {
			if (hasMarker) {
				invalidEvidence = YES;
				invalidReason = @"stable_map_marker_without_receipt";
				break;
			}
			continue;
		}
		NSString *token = name.stringByDeletingPathExtension;
		BOOL leaseExists = [fileManager fileExistsAtPath:
			[(cacheDirectory.path ?: @"") stringByAppendingPathComponent:[MADURLFactory publicationStageLeaseFileNameWithGeneration:token]]];
		if (leaseExists) {
			orphanEvidence = YES;
		} else {
			invalidEvidence = YES;
			invalidReason = hasMarker ? @"retained_map_marker_without_receipt" : @"retained_map_without_receipt";
			break;
		}
	}
	if (invalidEvidence) {
		inspection.state = MADReceiptV3CachePublicationStateInvalidModern;
		inspection.failureReason = invalidReason ?: @"incomplete_publication";
		return inspection;
	}
	if (outCandidateOrphans != NULL) *outCandidateOrphans = orphanEvidence;
	inspection.state = MADReceiptV3CachePublicationStateAbsent;
	if (orphanEvidence) inspection.failureReason = @"orphaned_candidates";
	return inspection;
}

MADReceiptV3CacheInspection * _Nullable MADReceiptV3WriterInspectCache(NSURL *cacheDirectory,
																		 NSURL * _Nullable stableMapURL,
																		 NSError **error) {
	return MADV3InspectCacheInternal(cacheDirectory, stableMapURL, NULL, error);
}

#pragma mark - Stale temporary cleanup

static BOOL MADV3ParseDecimalIdentifier(NSString *text, long long *outValue) {
	if (text.length == 0 || outValue == NULL) return NO;
	NSCharacterSet *digits = [NSCharacterSet characterSetWithCharactersInString:@"0123456789"];
	if ([text rangeOfCharacterFromSet:[digits invertedSet]].location != NSNotFound) return NO;
	long long value = [text longLongValue];
	if (value <= 0) return NO;
	*outValue = value;
	return YES;
}

/// Parses the exact owned temporary filename forms:
///   .mad-receipt-<uuid-v4>-<decimal-pid>.tmp
///   .mad-stable-<uuid-v4>-<decimal-pid>-<uuid-v4>.tmp
/// Returns NO for malformed or unrecognized names so cleanup never guesses a
/// PID out of a UUID segment.
static BOOL MADV3ParseOwnedTemporaryPID(NSString *name, long long *outPID) {
	if (outPID != NULL) *outPID = -1;
	if (name.length < 10 || ![name hasSuffix:@".tmp"]) return NO;
	NSString *stem = [name substringToIndex:name.length - 4];
	if ([name hasPrefix:[MADURLFactory publicationReceiptStagingPrefix]]) {
		NSString *rest = [stem substringFromIndex:[MADURLFactory publicationReceiptStagingPrefix].length];
		if (rest.length < 36 + 1 + 1) return NO;
		NSString *publicationID = [rest substringToIndex:36];
		if (!MADReceiptV3IsCanonicalUUID(publicationID)) return NO;
		if ([rest characterAtIndex:36] != '-') return NO;
		NSString *pidText = [rest substringFromIndex:37];
		return MADV3ParseDecimalIdentifier(pidText, outPID);
	}
	if ([name hasPrefix:[MADURLFactory publicationStableStagingPrefix]]) {
		NSString *rest = [stem substringFromIndex:[MADURLFactory publicationStableStagingPrefix].length];
		if (rest.length < 36 + 1 + 1 + 1 + 36) return NO;
		NSString *publicationID = [rest substringToIndex:36];
		if (!MADReceiptV3IsCanonicalUUID(publicationID)) return NO;
		if ([rest characterAtIndex:36] != '-') return NO;
		NSString *tail = [rest substringFromIndex:37];
		// The trailing nonce is itself a hyphenated UUID, so locate the
		// separator by its fixed 37-character suffix rather than the last
		// hyphen (which would be inside the nonce).
		if (tail.length < 1 + 1 + 36) return NO;
		NSUInteger separator = tail.length - 37;
		if ([tail characterAtIndex:separator] != '-') return NO;
		NSString *pidText = [tail substringToIndex:separator];
		NSString *nonce = [tail substringFromIndex:separator + 1];
		if (!MADReceiptV3IsCanonicalUUID(nonce)) return NO;
		return MADV3ParseDecimalIdentifier(pidText, outPID);
	}
	return NO;
}

static void MADV3CleanupDeadTemporaryFiles(NSURL *cacheDirectory) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSArray<NSString *> *names = [fileManager contentsOfDirectoryAtPath:(cacheDirectory.path ?: @"") error:NULL];
	for (NSString *name in names) {
		long long pid = -1;
		if (!MADV3ParseOwnedTemporaryPID(name, &pid)) continue;
		if (!MADPublicationRecordedProcessIsAlive(pid, nil, nil)) {
			[fileManager removeItemAtPath:[(cacheDirectory.path ?: @"") stringByAppendingPathComponent:name] error:NULL];
		}
	}
}

#pragma mark - Restart reconciliation

static BOOL MADV3RootMapMatchesReceipt(NSURL *cacheDirectory,
									   MADReceiptV3Receipt *receipt,
									   NSData **outMapData,
									   NSError **error) {
	if (outMapData != NULL) *outMapData = nil;
	NSString *mapPath = [(cacheDirectory.path ?: @"") stringByAppendingPathComponent:receipt.rootEntry.columnMapFile];
	NSData *mapData = [NSData dataWithContentsOfFile:mapPath];
	if (mapData == nil) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorRecoveryRefused, @"root_map_missing", @"recovery", @"structural_damage",
			@"The publication's root retained map is missing; auxiliary state was not modified.", nil);
		return NO;
	}
	if (mapData.length != receipt.rootEntry.integrity.columnMapBytes ||
		![MADV3SHA256Hex(mapData) isEqualToString:receipt.rootEntry.integrity.columnMapSha256]) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorRecoveryRefused, @"root_map_digest_mismatch", @"recovery", @"content_digest_mismatch",
			@"The publication's root retained map does not match its receipt; auxiliary state was not modified.", nil);
		return NO;
	}
	NSDictionary *plist = nil;
	if (!MADV3BinaryPlistDictionary(mapData, &plist)) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorRecoveryRefused, @"root_map_malformed", @"recovery", @"structural_damage",
			@"The publication's root retained map is unreadable; auxiliary state was not modified.", nil);
		return NO;
	}
	MADReceiptV3MapObservation *observation = nil;
	NSError *markerError = nil;
	MADReceiptV3MapMarker *marker = nil;
	id rawMarker = plist[@"madPublication"];
	if ([rawMarker isKindOfClass:[NSDictionary class]]) {
		marker = [MADReceiptV3MapMarker markerWithDictionary:(NSDictionary *)rawMarker error:&markerError];
	}
	if (marker == nil ||
		![marker.schema isEqualToString:MADReceiptV3MapMarkerSchemaName] ||
		![marker.publicationId isEqualToString:receipt.publicationId] ||
		![marker.entryGeneration isEqualToString:receipt.rootEntry.generation] ||
		![marker.queryIdentifier isEqualToString:receipt.rootEntry.queryIdentifier] ||
		marker.receiptVersion != 3) {
		(void)observation;
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorRecoveryRefused, @"root_map_marker_mismatch", @"recovery", @"inconsistent_metadata",
			@"The publication's root retained map marker does not match its receipt; auxiliary state was not modified.", markerError);
		return NO;
	}
	if (outMapData != NULL) *outMapData = mapData;
	return YES;
}

static void MADV3RecoveryReleaseOwnedStageMarkers(NSURL *cacheDirectory,
												  NSSet<NSString *> * _Nullable onlyGenerations) {
	NSArray<NSString *> *names = [[NSFileManager defaultManager]
		contentsOfDirectoryAtPath:(cacheDirectory.path ?: @"") error:NULL];
	for (NSString *name in names) {
		if (![name hasPrefix:[MADURLFactory publicationStageLeasePrefix]]) continue;
		NSString *generation = [name substringFromIndex:[MADURLFactory publicationStageLeasePrefix].length];
		if (onlyGenerations != nil && ![onlyGenerations containsObject:generation]) continue;
		MADV3ReleaseOwnedOrphanLease(cacheDirectory, generation);
	}
}

#if defined(MAD_TEST_HOOKS)
static void (^MADV3RecoveryTestInterlock)(NSString *stage, NSUInteger attempt);

void MADReceiptV3WriterSetRecoveryInterlock(void (^ _Nullable block)(NSString *stage, NSUInteger attempt)) {
	@synchronized ([MADReceiptV3WriterConfiguration class]) {
		MADV3RecoveryTestInterlock = [block copy];
	}
}

static void MADV3InvokeRecoveryInterlock(NSString *stage, NSUInteger attempt) {
	void (^block)(NSString *, NSUInteger) = nil;
	@synchronized ([MADReceiptV3WriterConfiguration class]) {
		block = MADV3RecoveryTestInterlock;
	}
	if (block != nil) block(stage, attempt);
}
#else
static void MADV3InvokeRecoveryInterlock(NSString *stage, NSUInteger attempt) {
	(void)stage;
	(void)attempt;
}
#endif

BOOL MADReceiptV3WriterRecoverCache(NSURL *cacheDirectory,
									 NSURL * _Nullable stableMapURL,
									 id<MADDocumentDataProtocol> _Nullable document,
									 NSData * _Nullable previousManifestData,
									 NSSet<NSString *> * _Nullable protectedIdentifiers,
									 MADReceiptV3RecoveryResult * _Nullable * _Nullable resultOut,
									 NSError **error) {
	MADReceiptV3RecoveryResult *recovery = [[MADReceiptV3RecoveryResult alloc] init];
	recovery.warnings = @[];
	if (cacheDirectory == nil) {
		NSError *inputError = MADV3Error(MADReceiptV3WriterErrorInvalidInput, @"missing_cache_directory", @"recovery", nil,
			@"The cache directory is required.", nil);
		recovery.error = inputError;
		if (resultOut != NULL) *resultOut = recovery;
		if (error) *error = inputError;
		return NO;
	}
	if (stableMapURL == nil && document != nil && [document respondsToSelector:@selector(urlDataTableCache)]) {
		stableMapURL = document.urlDataTableCache;
	}
	NSString *manifestPath = [cacheDirectory.path stringByAppendingPathComponent:[MADURLFactory publicationManifestFileName]];
	const NSUInteger maximumAttempts = 8;
	for (NSUInteger attempt = 1; attempt <= maximumAttempts; attempt++) {
		BOOL candidateOrphans = NO;
		NSError *inspectError = nil;
		MADReceiptV3CacheInspection *inspection = MADV3InspectCacheInternal(cacheDirectory, stableMapURL, &candidateOrphans, &inspectError);
		if (inspection == nil) {
			recovery.error = inspectError;
			if (resultOut != NULL) *resultOut = recovery;
			if (error) *error = inspectError;
			return NO;
		}
		recovery.inspection = inspection;
		if (inspection.state == MADReceiptV3CachePublicationStateInvalidModern) {
			NSError *refused = MADV3Error(MADReceiptV3WriterErrorRecoveryRefused, @"invalid_modern_publication", @"recovery", nil,
				@"The cache holds an invalid or incomplete modern publication; it was not modified.", inspection.error);
			recovery.error = refused;
			if (resultOut != NULL) *resultOut = recovery;
			if (error) *error = refused;
			return NO;
		}
		if (inspection.state == MADReceiptV3CachePublicationStateLegacy) {
			recovery.reconciled = NO;
			recovery.warnings = @[];
			if (resultOut != NULL) *resultOut = recovery;
			if (error) *error = nil;
			return YES;
		}
		if (inspection.state == MADReceiptV3CachePublicationStateAbsent) {
			MADV3InvokeRecoveryInterlock(@"recovery_before_lock", attempt);
			__block BOOL changed = NO;
			__block BOOL pruned = NO;
			__block NSError *unreadableError = nil;
			NSMutableArray<NSString *> *warnings = [NSMutableArray array];
			NSError *lockError = nil;
			BOOL ran = MADPublicationWithLock(cacheDirectory, -1, &lockError, ^BOOL(NSError **blockError) {
				(void)blockError;
				NSData *currentData = nil;
				MADV3ReceiptFileState readState = MADV3ReadReceiptFile(manifestPath, &currentData, NULL);
				if (readState == MADV3ReceiptFileUnreadable) {
					unreadableError = MADV3Error(MADReceiptV3WriterErrorRecoveryRefused, @"receipt_unreadable", @"recovery", nil,
						@"The generation receipt exists but could not be read; the cache was not modified.", nil);
					return YES;
				}
				if (readState == MADV3ReceiptFilePresent) {
					changed = YES;
					return YES;
				}
				// Authoritative state is still absent under the lock: only now
				// perform dependent cleanup and pruning.
				MADV3CleanupDeadTemporaryFiles(cacheDirectory);
				MADV3RecoveryReleaseOwnedStageMarkers(cacheDirectory, nil);
				MADPublicationPruneCache(cacheDirectory, protectedIdentifiers, previousManifestData, nil,
					stableMapURL, nil, NO);
				pruned = YES;
				return YES;
			});
			if (!ran) {
				[warnings addObject:@"orphan_cleanup_lock_failed"];
			}
			if (unreadableError != nil) {
				recovery.error = unreadableError;
				recovery.reconciled = NO;
				recovery.warnings = [warnings copy];
				if (resultOut != NULL) *resultOut = recovery;
				if (error) *error = unreadableError;
				return NO;
			}
			if (changed) {
				if (attempt == maximumAttempts) {
					[warnings addObject:@"recovery_contended"];
					recovery.reconciled = NO;
					recovery.warnings = [warnings copy];
					if (resultOut != NULL) *resultOut = recovery;
					if (error) *error = nil;
					return YES;
				}
				continue;
			}
			if (!ran || !pruned) [warnings addObject:@"orphan_cleanup_lock_failed"];
			recovery.reconciled = warnings.count == 0;
			recovery.warnings = [warnings copy];
			if (resultOut != NULL) *resultOut = recovery;
			if (error) *error = nil;
			return YES;
		}
		// Valid v3 receipt: never roll back; prepare everything expensive
		// outside the lock, then revalidate the authoritative receipt under it.
		NSData *preparedReceiptData = nil;
		MADV3ReceiptFileState preparedRead = MADV3ReadReceiptFile(manifestPath, &preparedReceiptData, NULL);
		if (preparedRead != MADV3ReceiptFilePresent || preparedReceiptData == nil) {
			if (attempt == maximumAttempts) break;
			continue;
		}
		MADReceiptV3Receipt *preparedReceipt = MADReceiptV3ParseReceipt(preparedReceiptData, NULL);
		if (preparedReceipt == nil) {
			NSError *refused = MADV3Error(MADReceiptV3WriterErrorRecoveryRefused, @"receipt_parse_failed", @"recovery", nil,
				@"The current receipt could not be parsed for reconciliation.", nil);
			recovery.error = refused;
			if (resultOut != NULL) *resultOut = recovery;
			if (error) *error = refused;
			return NO;
		}
		NSData *rootMapData = nil;
		NSError *mapError = nil;
		BOOL preparedMapValid = MADV3RootMapMatchesReceipt(cacheDirectory, preparedReceipt, &rootMapData, &mapError);
		// A concurrent writer may be between its retained-map and receipt
		// replacements while we read outside the lock.  Do not declare damage
		// from that unlocked view: retry after the authoritative lock check if
		// the map later validates for the same receipt.
		NSMutableArray<NSString *> *warnings = [NSMutableArray array];
		NSError *preparedDataError = nil;
		BOOL preparedFilesOK = MADV3VerifyReferencedFilesPresent(cacheDirectory, preparedReceipt, &preparedDataError);
		__block NSString *stableTempPath = nil;
		if (preparedMapValid && preparedFilesOK && stableMapURL != nil) {
			stableTempPath = [cacheDirectory.path stringByAppendingPathComponent:
				[MADURLFactory publicationStableStagingFileNameWithGeneration:preparedReceipt.publicationId
					identifier:[NSString stringWithFormat:@"%lld-%@", (long long)MADPublicationCurrentProcessIdentifier(), MADV3NewLowercaseUUID()]]];
			NSError *privacyError = nil;
			if (![MADPrivateStorage writePrivateData:rootMapData toURL:[NSURL fileURLWithPath:stableTempPath] error:&privacyError] ||
				!MADPublicationSyncPath(stableTempPath, NO)) {
				[NSFileManager.defaultManager removeItemAtPath:stableTempPath error:NULL];
				stableTempPath = nil;
				[warnings addObject:@"stable_map_prepare_failed"];
			}
		}
		MADV3InvokeRecoveryInterlock(@"recovery_before_lock", attempt);
		__block BOOL changed = NO;
		__block NSError *recoveryRefusal = nil;
		__block BOOL maintenanceRan = NO;
		NSError *lockError = nil;
		BOOL ran = MADPublicationWithLock(cacheDirectory, -1, &lockError, ^BOOL(NSError **blockError) {
			(void)blockError;
			NSData *currentData = nil;
			MADV3ReceiptFileState readState = MADV3ReadReceiptFile(manifestPath, &currentData, NULL);
			if (readState == MADV3ReceiptFileUnreadable) {
				recoveryRefusal = MADV3Error(MADReceiptV3WriterErrorRecoveryRefused, @"receipt_unreadable", @"recovery", nil,
					@"The generation receipt could not be read under the publication lock; the cache was not modified.", nil);
				return YES;
			}
			if (readState != MADV3ReceiptFilePresent || currentData == nil ||
				![currentData isEqualToData:preparedReceiptData]) {
				changed = YES;
				return YES;
			}
			MADReceiptV3Receipt *authoritativeReceipt = MADReceiptV3ParseReceipt(currentData, NULL);
			if (authoritativeReceipt == nil) {
				recoveryRefusal = MADV3Error(MADReceiptV3WriterErrorRecoveryRefused, @"receipt_parse_failed", @"recovery", nil,
					@"The authoritative receipt could not be parsed for reconciliation.", nil);
				return YES;
			}
			NSData *authoritativeMap = nil;
			NSError *authoritativeMapError = nil;
			if (!MADV3RootMapMatchesReceipt(cacheDirectory, authoritativeReceipt, &authoritativeMap, &authoritativeMapError)) {
				recoveryRefusal = authoritativeMapError ?: MADV3Error(MADReceiptV3WriterErrorRecoveryRefused,
					@"root_map_missing", @"recovery", @"structural_damage",
					@"The publication's root retained map does not match the authoritative receipt; auxiliary state was not modified.", nil);
				return YES;
			}
			NSError *authoritativeDataError = nil;
			if (!MADV3VerifyReferencedFilesPresent(cacheDirectory, authoritativeReceipt, &authoritativeDataError)) {
				recoveryRefusal = authoritativeDataError ?: MADV3Error(MADReceiptV3WriterErrorRecoveryRefused,
					@"referenced_data_missing", @"recovery", @"structural_damage",
					@"A result file referenced by the publication receipt is missing; auxiliary state was not modified.", nil);
				return YES;
			}
			if (!preparedFilesOK || !preparedMapValid) {
				// The authoritative state is now complete; retry outside the
				// lock so preparing the stable compatibility copy stays off-lock.
				changed = YES;
				return YES;
			}
			if (rootMapData != nil && ![authoritativeMap isEqualToData:rootMapData]) {
				// The receipt bytes matched but the retained map changed after
				// preparation; retry preparation from the actual bytes.
				changed = YES;
				return YES;
			}
			NSMutableArray<NSString *> *inLockWarnings = [NSMutableArray array];
			MADV3CleanupDeadTemporaryFiles(cacheDirectory);
			NSMutableSet<NSString *> *generations = [NSMutableSet set];
			MADV3CollectReceiptGenerations(authoritativeReceipt, nil, generations);
			MADV3RecoveryReleaseOwnedStageMarkers(cacheDirectory, generations);
			if (stableTempPath != nil && stableMapURL != nil) {
				NSError *replaceError = nil;
				if (!MADV3AtomicReplacePath(stableTempPath, stableMapURL.path, &replaceError)) {
					[inLockWarnings addObject:@"stable_map_write_failed"];
				} else if (!MADPublicationSyncPath(stableMapURL.path ?: @"", NO) ||
						   !MADPublicationSyncParentDirectory(stableMapURL.path ?: @"")) {
					[inLockWarnings addObject:@"stable_map_sync_failed"];
				}
				[[NSFileManager defaultManager] removeItemAtPath:stableTempPath error:NULL];
				stableTempPath = nil;
			}
			NSError *markerError = nil;
			if (!MADV3WriteFormatMarkerCommitted(cacheDirectory, &markerError)) {
				[inLockWarnings addObject:@"format_marker_write_failed"];
			}
			NSDictionary *manifest = MADV3ParseReceiptDictionaryForManifest(currentData);
			MADPublicationPruneCache(cacheDirectory, protectedIdentifiers, previousManifestData, manifest,
				stableMapURL, nil, YES);
			for (NSString *warning in inLockWarnings) [warnings addObject:warning];
			maintenanceRan = YES;
			return YES;
		});
		if (stableTempPath != nil) {
			[NSFileManager.defaultManager removeItemAtPath:stableTempPath error:NULL];
			stableTempPath = nil;
		}
		if (recoveryRefusal != nil) {
			recovery.error = recoveryRefusal;
			recovery.reconciled = NO;
			recovery.warnings = [warnings copy];
			if (resultOut != NULL) *resultOut = recovery;
			if (error) *error = recoveryRefusal;
			return NO;
		}
		if (changed) {
			if (attempt == maximumAttempts) {
				[warnings addObject:@"recovery_contended"];
				recovery.reconciled = NO;
				recovery.warnings = [warnings copy];
				if (resultOut != NULL) *resultOut = recovery;
				if (error) *error = nil;
				return YES;
			}
			continue;
		}
		if (!ran || !maintenanceRan) [warnings addObject:@"maintenance_lock_failed"];
		recovery.reconciled = warnings.count == 0;
		recovery.warnings = [warnings copy];
		if (resultOut != NULL) *resultOut = recovery;
		if (error) *error = nil;
		return YES;
	}
	// Exhausted safe retries because the authoritative receipt kept changing.
	NSMutableArray<NSString *> *warnings = [NSMutableArray arrayWithObject:@"recovery_contended"];
	recovery.reconciled = NO;
	recovery.warnings = [warnings copy];
	if (resultOut != NULL) *resultOut = recovery;
	if (error) *error = nil;
	return YES;
}

#pragma mark - Document attachment helpers

@protocol MADV3ExecutionProviding <NSObject>
- (MADDocumentExecution *)execution;
@end

MADDocumentExecution * _Nullable MADReceiptV3WriterExecutionForDocument(id document) {
	if (document == nil || ![document respondsToSelector:@selector(execution)]) return nil;
	id execution = [(id<MADV3ExecutionProviding>)document execution];
	return [execution isKindOfClass:[MADDocumentExecution class]] ? (MADDocumentExecution *)execution : nil;
}

BOOL MADReceiptV3WriterAttachTestConfiguration(id document,
												MADReceiptV3WriterConfiguration *configuration,
												NSError **error) {
	if (configuration == nil) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInvalidInput, @"missing_configuration", @"attach", nil,
			@"A writer configuration is required.", nil);
		return NO;
	}
	MADDocumentExecution *execution = MADReceiptV3WriterExecutionForDocument(document);
	if (execution == nil) {
		if (error) *error = MADV3Error(MADReceiptV3WriterErrorInvalidInput, @"execution_unavailable", @"attach", nil,
			@"The document does not expose a shared execution.", nil);
		return NO;
	}
	[execution clearCapturedReceiptV3Executions];
	execution.receiptV3TestConfiguration = configuration;
	return YES;
}

MADReceiptV3WriterConfiguration * _Nullable MADReceiptV3WriterTestConfigurationForDocument(id document) {
	return MADReceiptV3WriterExecutionForDocument(document).receiptV3TestConfiguration;
}

BOOL MADReceiptV3WriterDocumentUsesReceiptV3Generations(id document) {
	return MADReceiptV3WriterTestConfigurationForDocument(document) != nil;
}

MADReceiptV3CapturedExecution * _Nullable MADReceiptV3WriterCapturedExecutionForRootGeneration(id document, NSString *rootGeneration) {
	if (rootGeneration.length == 0) return nil;
	return [MADReceiptV3WriterExecutionForDocument(document) capturedReceiptV3ExecutionForRootGeneration:rootGeneration];
}

void MADReceiptV3WriterForgetCapturedExecution(id document, NSString *rootGeneration) {
	if (rootGeneration.length == 0) return;
	[MADReceiptV3WriterExecutionForDocument(document) forgetCapturedReceiptV3ExecutionForRootGeneration:rootGeneration];
}

#endif /* defined(MAD_TEST_HOOKS) */
