//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADPublication.m
//  MAD
//
//  See MADPublication.h.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADPublication.h"
#import "MADQL/MADQLError.h"
#import "MADRefreshTelemetry.h"

#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/MADFileSystemPath.h>
#import <MADFoundation/MADSHA256.h>
#import <MADFoundation/MADPrivateStorage.h>
#import <MADFoundation/madlog.h>

#import <Foundation/NSArray.h>
#import <Foundation/NSData.h>
#import <Foundation/NSDate.h>
#import <Foundation/NSDateFormatter.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSJSONSerialization.h>
#import <Foundation/NSLocale.h>
#import <Foundation/NSValue.h>
#import <Foundation/NSObject.h>
#import <Foundation/NSPathUtilities.h>
#import <Foundation/NSPropertyList.h>
#import <Foundation/NSSet.h>
#import <Foundation/NSString.h>
#import <Foundation/NSThread.h>
#import <Foundation/NSTimeZone.h>
#import <Foundation/NSURL.h>

#include <errno.h>
#include <limits.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#include <bcrypt.h>
#include <io.h>
#include <process.h>
#include <windows.h>
#define MADPubCloseDescriptor _close
#else
#include <fcntl.h>
#include <signal.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#if defined(__APPLE__)
#include <sys/sysctl.h>
#endif
#endif

NSString * const MADPublicationErrorDomain = @"com.everydayapps.mad.publication";

static NSString * const MADPublicationUnknownMarkerGraceEnv = @"MAD_PUBLICATION_UNKNOWN_MARKER_GRACE_SECONDS";
static const double MADPublicationUnknownMarkerDefaultGrace = 86400.0;

#pragma mark - Small helpers

static NSError *MADPublicationMakeError(MADPublicationErrorCode code,
										NSString *diagnostic,
										NSString *reason,
										NSString *message,
										NSError * _Nullable underlying) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = message;
	if (diagnostic.length > 0) userInfo[MADQLDiagnosticCodeErrorKey] = diagnostic;
	if (reason.length > 0) userInfo[MADQLReasonErrorKey] = reason;
	if (underlying != nil) userInfo[NSUnderlyingErrorKey] = underlying;
	return [NSError errorWithDomain: MADPublicationErrorDomain code: code userInfo: userInfo];
}

static BOOL MADPublicationTokenIsUUIDString(NSString *token) {
	if (![token isKindOfClass: [NSString class]] || token.length != 36) return NO;
	for (NSUInteger index = 0; index < 36; index++) {
		unichar c = [token characterAtIndex: index];
		if (index == 8 || index == 13 || index == 18 || index == 23) {
			if (c != '-') return NO;
		} else if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'))) {
			return NO;
		}
	}
	return YES;
}

BOOL MADPublicationTokenIsUUID(NSString *token) {
	return MADPublicationTokenIsUUIDString(token);
}

static BOOL MADPublicationTokenIsLegacyDigits(NSString *token) {
	if (token.length == 0 || token.length > 32) return NO;
	for (NSUInteger index = 0; index < token.length; index++) {
		unichar c = [token characterAtIndex: index];
		if (c < '0' || c > '9') return NO;
	}
	return YES;
}

static NSString *MADPublicationUUIDString(void) {
	return NSUUID.UUID.UUIDString;
}

static NSDateFormatter *MADPublicationISODateFormatter(void) {
	static NSDateFormatter *formatter;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		formatter = [[NSDateFormatter alloc] init];
		formatter.locale = [NSLocale localeWithLocaleIdentifier: @"en_US_POSIX"];
		formatter.timeZone = [NSTimeZone timeZoneWithName: @"UTC"];
		formatter.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss'Z'";
	});
	return formatter;
}

static BOOL MADPublicationJSONIntegerValue(id value, long long *outValue) {
	if (![value isKindOfClass: [NSNumber class]]) return NO;
#if defined(__APPLE__)
	BOOL isBoolean = CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
	if (isBoolean) return NO;
#else
	if (MADNumberIsBoolean(value)) return NO;
#endif
	const char *type = [(NSNumber *)value objCType];
	if (type != NULL && (*type == 'd' || *type == 'f')) {
		// GNUstep's JSON parser decodes every number as a floating NSNumber.
		// Accept an exactly integral representation; the marker bytes remain
		// validated by the caller's field rules.
		double raw = [(NSNumber *)value doubleValue];
		if (!isfinite(raw) || raw < -9007199254740992.0 || raw > 9007199254740992.0) return NO;
		long long candidate = (long long)raw;
		if ((double)candidate != raw) return NO;
		if (outValue != NULL) *outValue = candidate;
		return YES;
	}
	if (outValue != NULL) *outValue = [(NSNumber *)value longLongValue];
	return YES;
}

static BOOL MADPublicationPathIsRegularFile(NSString *path) {
	if (path.length == 0) return NO;
#if defined(_WIN32)
	wchar_t *wide = MADWinLongPathCopy(path);
	if (wide == NULL) return NO;
	DWORD attributes = GetFileAttributesW(wide);
	free(wide);
	if (attributes == INVALID_FILE_ATTRIBUTES) return NO;
	if (attributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) return NO;
	return YES;
#else
	struct stat info;
	if (lstat(path.fileSystemRepresentation, &info) != 0) return NO;
	return S_ISREG(info.st_mode);
#endif
}

static BOOL MADPublicationWriteAtomicFile(NSString *path, NSData *data, NSError **error) {
	if (path.length == 0) return NO;
	NSURL *url = [NSURL fileURLWithPath: path];
	return [MADPrivateStorage writePrivateData: data toURL: url error: error];
}

BOOL MADPublicationSecureRandomBytes(uint8_t *buffer, size_t length) {
	if (buffer == NULL && length > 0) return NO;
	if (length == 0) return YES;
#if defined(_WIN32)
	NTSTATUS status = BCryptGenRandom(NULL, buffer, (ULONG)length, BCRYPT_USE_SYSTEM_PREFERRED_RNG);
	return status == 0;
#elif defined(__APPLE__)
	arc4random_buf(buffer, length);
	return YES;
#else
	int descriptor = open("/dev/urandom", O_RDONLY);
	if (descriptor < 0) return NO;
	size_t offset = 0;
	BOOL ok = YES;
	while (offset < length) {
		ssize_t count = read(descriptor, buffer + offset, length - offset);
		if (count < 0) {
			if (errno == EINTR) continue;
			ok = NO;
			break;
		}
		if (count == 0) { ok = NO; break; }
		offset += (size_t)count;
	}
	close(descriptor);
	return ok;
#endif
}

#pragma mark - Process identity

#if defined(__linux__)
static BOOL MADPublicationReadTrimmedFile(NSString *path, NSString **outText) {
	if (outText != NULL) *outText = nil;
	NSData *data = MADFileSystemReadDataAtPath(path, NULL);
	if (data == nil || data.length == 0) return NO;
	NSString *text = [[NSString alloc] initWithData: data encoding: NSUTF8StringEncoding];
	if (text == nil) return NO;
	text = [text stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceAndNewlineCharacterSet]];
	if (outText != NULL) *outText = text;
	return text.length > 0;
}
#endif

#if defined(__linux__)
static BOOL MADPublicationReadLinuxStat(long long pid, char *outState, NSString **outStartTicks) {
	if (outState != NULL) *outState = '\0';
	if (outStartTicks != NULL) *outStartTicks = nil;
	NSString *path = [NSString stringWithFormat: @"/proc/%lld/stat", pid];
	NSData *data = MADFileSystemReadDataAtPath(path, NULL);
	if (data == nil || data.length == 0) return NO;
	NSString *text = [[NSString alloc] initWithData: data encoding: NSUTF8StringEncoding];
	if (text == nil) return NO;
	// The command name is parenthesized and may itself contain spaces or ')'.
	NSRange close = [text rangeOfString: @")" options: NSBackwardsSearch];
	if (close.location == NSNotFound) return NO;
	NSUInteger cursor = close.location + 1;
	NSUInteger length = text.length;
	NSUInteger tokenIndex = 0;
	char state = '\0';
	NSString *startTicks = nil;
	while (cursor < length) {
		while (cursor < length) {
			unichar c = [text characterAtIndex: cursor];
			if (c != ' ' && c != '\t' && c != '\n') break;
			cursor++;
		}
		if (cursor >= length) break;
		NSUInteger start = cursor;
		while (cursor < length) {
			unichar c = [text characterAtIndex: cursor];
			if (c == ' ' || c == '\t' || c == '\n') break;
			cursor++;
		}
		NSString *token = [text substringWithRange: NSMakeRange(start, cursor - start)];
		if (tokenIndex == 0) {
			if (token.length > 0) state = (char)[token characterAtIndex: 0];
		} else if (tokenIndex == 19) {
			startTicks = token;
			break;
		}
		tokenIndex++;
	}
	if (outState != NULL) *outState = state;
	if (outStartTicks != NULL) *outStartTicks = startTicks;
	return state != '\0' && startTicks.length > 0;
}
#endif

static void MADPublicationQueryProcess(long long pid,
										BOOL *outAlive,
										NSString **outStart,
										NSString **outBoot) {
	if (outAlive != NULL) *outAlive = NO;
	if (outStart != NULL) *outStart = nil;
	if (outBoot != NULL) *outBoot = nil;
	if (pid <= 0) return;
#if defined(_WIN32)
	HANDLE handle = NULL;
	if (pid == (long long)GetCurrentProcessId()) {
		handle = GetCurrentProcess();
	} else {
		handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, (DWORD)pid);
	}
	if (handle == NULL) {
		if (GetLastError() == ERROR_ACCESS_DENIED) {
			if (outAlive != NULL) *outAlive = YES;
		}
		return;
	}
	DWORD exitCode = 0;
	BOOL active = GetExitCodeProcess(handle, &exitCode) && exitCode == STILL_ACTIVE;
	FILETIME creation, exitTime, kernel, user;
	BOOL hasTimes = GetProcessTimes(handle, &creation, &exitTime, &kernel, &user);
	if (handle != GetCurrentProcess()) CloseHandle(handle);
	if (!active) return;
	if (outAlive != NULL) *outAlive = YES;
	NSString *boot = @"windows";
	if (outBoot != NULL) *outBoot = boot;
	if (hasTimes && outStart != NULL) {
		unsigned long long ticks = ((unsigned long long)creation.dwHighDateTime << 32) |
			(unsigned long long)creation.dwLowDateTime;
		*outStart = [NSString stringWithFormat: @"windows:%@:%llu", boot, ticks];
	}
#elif defined(__linux__)
	NSString *boot = nil;
	if (outBoot != NULL) {
		MADPublicationReadTrimmedFile(@"/proc/sys/kernel/random/boot_id", &boot);
		*outBoot = boot ?: @"";
	} else {
		MADPublicationReadTrimmedFile(@"/proc/sys/kernel/random/boot_id", NULL);
	}
	char state = '\0';
	NSString *startTicks = nil;
	BOOL readable = MADPublicationReadLinuxStat(pid, &state, &startTicks);
	if (!readable) {
		if (kill((pid_t)pid, 0) == 0) {
			if (outAlive != NULL) *outAlive = YES;
		} else if (errno == EPERM) {
			if (outAlive != NULL) *outAlive = YES;
		}
		return;
	}
	if (state == 'Z' || state == 'X' || state == 'x') return;
	if (outAlive != NULL) *outAlive = YES;
	if (outStart != NULL) {
		NSString *bootForStart = boot ?: @"";
		*outStart = [NSString stringWithFormat: @"linux:%@:%@", bootForStart, startTicks];
	}
#elif defined(__APPLE__)
	NSString *boot = nil;
	struct timeval bootTime = {0, 0};
	size_t bootSize = sizeof(bootTime);
	int bootMib[2] = { CTL_KERN, KERN_BOOTTIME };
	if (sysctl(bootMib, 2, &bootTime, &bootSize, NULL, 0) == 0) {
		boot = [NSString stringWithFormat: @"darwin:%lld", (long long)bootTime.tv_sec];
	}
	if (outBoot != NULL) *outBoot = boot ?: @"";
	if (pid == (long long)getpid()) {
		if (outAlive != NULL) *outAlive = YES;
		if (outStart != NULL) {
			NSString *start = nil;
			int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, (int)pid };
			struct kinfo_proc info;
			size_t size = sizeof(info);
			if (sysctl(mib, 4, &info, &size, NULL, 0) == 0 && size > 0) {
				start = [NSString stringWithFormat: @"darwin:%@:%lld.%06d", boot ?: @"",
					(long long)info.kp_proc.p_starttime.tv_sec, (int)info.kp_proc.p_starttime.tv_usec];
			}
			*outStart = start;
		}
		return;
	}
	int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, (int)pid };
	struct kinfo_proc info;
	size_t size = sizeof(info);
	memset(&info, 0, sizeof(info));
	if (sysctl(mib, 4, &info, &size, NULL, 0) != 0) {
		if (errno == EPERM) {
			if (outAlive != NULL) *outAlive = YES;
		}
		return;
	}
	if (size == 0) return;
	if (info.kp_proc.p_stat == SZOMB) return;
	if (outAlive != NULL) *outAlive = YES;
	if (outStart != NULL) {
		*outStart = [NSString stringWithFormat: @"darwin:%@:%lld.%06d", boot ?: @"",
			(long long)info.kp_proc.p_starttime.tv_sec, (int)info.kp_proc.p_starttime.tv_usec];
	}
#else
	if (kill((pid_t)pid, 0) == 0 || errno == EPERM) {
		if (outAlive != NULL) *outAlive = YES;
	}
#endif
}

long long MADPublicationCurrentProcessIdentifier(void) {
#if defined(_WIN32)
	return (long long)GetCurrentProcessId();
#else
	return (long long)getpid();
#endif
}

NSString *MADPublicationOwnerToken(void) {
	return MADPublicationUUIDString();
}

NSString *MADPublicationCurrentProcessStartIdentity(void) {
	BOOL alive = NO;
	NSString *start = nil;
	NSString *boot = nil;
	MADPublicationQueryProcess(MADPublicationCurrentProcessIdentifier(), &alive, &start, &boot);
	return start ?: @"";
}

NSString *MADPublicationCurrentBootIdentity(void) {
	BOOL alive = NO;
	NSString *start = nil;
	NSString *boot = nil;
	MADPublicationQueryProcess(MADPublicationCurrentProcessIdentifier(), &alive, &start, &boot);
	return boot ?: @"";
}

BOOL MADPublicationRecordedProcessIsAlive(long long pid,
											NSString *processStart,
											NSString *bootIdentity) {
	if (pid <= 0) return NO;
	BOOL live = NO;
	NSString *liveStart = nil;
	NSString *liveBoot = nil;
	MADPublicationQueryProcess(pid, &live, &liveStart, &liveBoot);
	if (!live) return NO;
	BOOL hasRecordedIdentity = processStart.length > 0 || bootIdentity.length > 0;
	if (!hasRecordedIdentity) return YES; // legacy pid-only marker
	if (bootIdentity.length > 0 && liveBoot.length > 0 && ![bootIdentity isEqualToString: liveBoot]) {
		return NO;
	}
	if (processStart.length > 0 && liveStart.length > 0 &&
		![processStart isEqualToString: liveStart]) {
		return NO;
	}
	// If the live process's start identity could not be read (for example a
	// different user's process), stay conservative and keep protecting it.
	return YES;
}

#pragma mark - Lock

static NSString *MADPublicationLockPath(NSURL *cacheDirectory) {
	return [cacheDirectory.path stringByAppendingPathComponent: [MADURLFactory publicationLockFileName]];
}

static NSTimeInterval MADPublicationConfiguredLockTimeout(void) {
	const char *env = getenv("MAD_PUBLICATION_LOCK_TIMEOUT_SECONDS");
	if (env != NULL && *env != '\0') {
		char *end = NULL;
		double value = strtod(env, &end);
		if (end != env && *end == '\0' && isfinite(value) && value >= 0) return value;
	}
	return 30.0;
}

NSTimeInterval MADPublicationDefaultLockTimeout(void) {
	return MADPublicationConfiguredLockTimeout();
}

static void MADPublicationSleepMilliseconds(int milliseconds) {
#if defined(_WIN32)
	Sleep((DWORD)milliseconds);
#else
	struct timespec request;
	request.tv_sec = milliseconds / 1000;
	request.tv_nsec = (long)(milliseconds % 1000) * 1000000L;
	nanosleep(&request, NULL);
#endif
}

@interface MADPublicationLock ()
@property (nonatomic, copy) NSString *lockPath;
#if defined(_WIN32)
@property (nonatomic) int descriptor;
#else
@property (nonatomic) int descriptor;
#endif
@property (nonatomic) BOOL held;
@end

@implementation MADPublicationLock

+ (nullable instancetype)lockForCacheDirectory:(NSURL *)cacheDirectory
									   timeout:(NSTimeInterval)timeout
								  cancellation:(nullable BOOL (^)(void))cancellation
										 error:(NSError * _Nullable * _Nullable)error {
	if (cacheDirectory == nil || cacheDirectory.path.length == 0) {
		if (error) *error = MADPublicationMakeError(MADPublicationErrorLockUnavailable, @"E_GENERATION",
			@"publication_lock_unavailable", @"The document publication lock has no cache directory.", nil);
		return nil;
	}
	if (MADPublicationDirectoryIsUnpublished(cacheDirectory)) {
		MADPublicationLock *lock = [[MADPublicationLock alloc] init];
		lock.lockPath = @"";
		lock.descriptor = -1;
		lock.held = YES;
		return lock;
	}
	NSError *privacyError = nil;
	// MADURLFactory is a pure location resolver, so the cache directory may not
	// exist yet on a first read.  Acquiring the publication lock is the point
	// where the namespace must exist privately (the lock file below is created
	// in it); prepare it here instead of relying on a factory side effect.
	if (![MADPrivateStorage prepareManagedDirectoryAtURL: cacheDirectory
										 createIfMissing: YES
												   error: &privacyError]) {
		if (error) *error = MADPublicationMakeError(MADPublicationErrorLockUnavailable, @"E_GENERATION",
			@"private_storage_unavailable", privacyError.localizedDescription, privacyError);
		return nil;
	}
	NSString *lockPath = MADPublicationLockPath(cacheDirectory);
	if (![MADPrivateStorage prepareManagedFileAtURL: [NSURL fileURLWithPath: lockPath]
									   createIfMissing: YES
												 error: &privacyError]) {
		if (error) *error = MADPublicationMakeError(MADPublicationErrorLockUnavailable, @"E_GENERATION",
			@"private_storage_unavailable", privacyError.localizedDescription, privacyError);
		return nil;
	}
	int descriptor = -1;
#if defined(_WIN32)
	wchar_t *wide = MADWinLongPathCopy(lockPath);
	if (wide == NULL) {
		if (error) *error = MADPublicationMakeError(MADPublicationErrorLockUnavailable, @"E_GENERATION",
			@"publication_lock_unavailable", @"The document publication lock path cannot be represented.", nil);
		return nil;
	}
	descriptor = _wopen(wide, _O_RDWR | _O_BINARY | _O_NOINHERIT, _S_IREAD | _S_IWRITE);
	free(wide);
#else
	int flags = O_RDWR;
#ifdef O_CLOEXEC
	flags |= O_CLOEXEC;
#endif
	descriptor = open(lockPath.fileSystemRepresentation, flags, 0600);
	if (descriptor >= 0) fcntl(descriptor, F_SETFD, FD_CLOEXEC);
#endif
	if (descriptor < 0) {
		if (error) *error = MADPublicationMakeError(MADPublicationErrorLockUnavailable, @"E_GENERATION",
			@"publication_lock_unavailable",
			[NSString stringWithFormat: @"The document publication lock could not be opened: %s.", strerror(errno)], nil);
		return nil;
	}
	NSTimeInterval effectiveTimeout = timeout < 0 ? MADPublicationConfiguredLockTimeout() : timeout;
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow: effectiveTimeout];
	BOOL acquired = NO;
	BOOL cancelled = NO;
	int lockFailureCode = 0;
	for (;;) {
		if (cancellation != NULL && cancellation()) { cancelled = YES; break; }
#if defined(_WIN32)
		HANDLE handle = (HANDLE)_get_osfhandle(descriptor);
		if (handle == INVALID_HANDLE_VALUE) { lockFailureCode = -1; break; }
		SetHandleInformation(handle, HANDLE_FLAG_INHERIT, 0);
		OVERLAPPED overlapped;
		memset(&overlapped, 0, sizeof(overlapped));
		if (LockFileEx(handle, LOCKFILE_EXCLUSIVE_LOCK | LOCKFILE_FAIL_IMMEDIATELY, 0, 1, 0, &overlapped)) {
			acquired = YES;
			break;
		}
		DWORD lockError = GetLastError();
		if (lockError != ERROR_LOCK_VIOLATION && lockError != ERROR_SHARING_VIOLATION) {
			lockFailureCode = (int)lockError;
			break;
		}
#else
		if (flock(descriptor, LOCK_EX | LOCK_NB) == 0) {
			acquired = YES;
			break;
		}
		int lockError = errno;
		if (lockError != EWOULDBLOCK && lockError != EAGAIN && lockError != EINTR) {
			lockFailureCode = lockError;
			break;
		}
#endif
		if (effectiveTimeout <= 0 || [deadline timeIntervalSinceNow] <= 0) break;
		MADPublicationSleepMilliseconds(10);
	}
	if (!acquired) {
#if defined(_WIN32)
		MADPubCloseDescriptor(descriptor);
#else
		close(descriptor);
#endif
		if (error) {
			if (cancelled) {
				*error = MADPublicationMakeError(MADPublicationErrorLockCancelled, @"E_CANCELLED",
					@"publication_lock_cancelled", @"The document publication lock wait was cancelled.", nil);
			} else if (lockFailureCode != 0) {
				*error = MADPublicationMakeError(MADPublicationErrorLockUnavailable, @"E_GENERATION",
					@"publication_lock_unavailable",
					[NSString stringWithFormat: @"The document publication lock could not be acquired (system error %d).", lockFailureCode],
					nil);
			} else {
				*error = MADPublicationMakeError(MADPublicationErrorLockTimeout, @"E_TIMEOUT",
					@"publication_lock_timeout", @"The document publication lock could not be acquired in time.", nil);
			}
		}
		return nil;
	}
	MADPublicationLock *lock = [[MADPublicationLock alloc] init];
	lock.lockPath = lockPath;
	lock.descriptor = descriptor;
	lock.held = YES;
	return lock;
}

- (void)unlock {
	if (!self.held) return;
	self.held = NO;
	if (self.descriptor < 0) return;
#if defined(_WIN32)
	HANDLE handle = (HANDLE)_get_osfhandle(self.descriptor);
	if (handle != INVALID_HANDLE_VALUE) {
		OVERLAPPED overlapped;
		memset(&overlapped, 0, sizeof(overlapped));
		UnlockFileEx(handle, 0, 1, 0, &overlapped);
	}
	MADPubCloseDescriptor(self.descriptor);
#else
	flock(self.descriptor, LOCK_UN);
	close(self.descriptor);
#endif
	self.descriptor = -1;
}

- (void)dealloc {
	[self unlock];
}

@end

static NSString * const MADPublicationHeldLocksThreadKey = @"MADPublicationHeldLocks";

BOOL MADPublicationWithLock(NSURL *cacheDirectory,
							NSTimeInterval timeout,
							NSError **error,
							BOOL (^block)(NSError **error)) {
	if (block == nil) return NO;
	if (cacheDirectory == nil || cacheDirectory.path.length == 0) {
		if (error) *error = MADPublicationMakeError(MADPublicationErrorLockUnavailable, @"E_GENERATION",
			@"publication_lock_unavailable", @"The document publication lock has no cache directory.", nil);
		return NO;
	}
	if (MADPublicationDirectoryIsUnpublished(cacheDirectory)) {
		return block(error);
	}
	NSString *key = cacheDirectory.path.stringByStandardizingPath;
	NSMutableDictionary *thread = NSThread.currentThread.threadDictionary;
	NSMutableDictionary *held = thread[MADPublicationHeldLocksThreadKey];
	if (held == nil) {
		held = [NSMutableDictionary dictionary];
		thread[MADPublicationHeldLocksThreadKey] = held;
	}
	if (held[key] != nil) {
		// Nested critical section on the same thread for the same directory:
		// the outer acquisition owns the OS lock and releases it.
		return block(error);
	}
	MADPublicationLock *lock = [MADPublicationLock lockForCacheDirectory: cacheDirectory
																  timeout: timeout
															 cancellation: NULL
																	error: error];
	if (lock == nil) return NO;
	held[key] = @YES;
	BOOL result = NO;
	@try {
		result = block(error);
	} @finally {
		[held removeObjectForKey: key];
		[lock unlock];
	}
	return result;
}

BOOL MADPublicationDirectoryIsUnpublished(NSURL *cacheDirectory) {
	if (cacheDirectory == nil) return NO;
	return [MADURLFactory isTemporarySessionCacheDirectoryURL:cacheDirectory];
}

#pragma mark - Durable pins and staging leases

static NSString *MADPublicationStageMarkerPath(NSURL *cacheDirectory, NSString *generation) {
	return [cacheDirectory.path stringByAppendingPathComponent:
		[MADURLFactory publicationStageLeaseFileNameWithGeneration:generation]];
}

static NSString *MADPublicationPinMarkerPath(NSURL *cacheDirectory,
											 NSString *generation,
											 long long pid,
											 NSString *owner) {
	NSString *name = [MADURLFactory publicationPinFileNameWithGeneration:generation
														processIdentifier:pid
																	owner:owner];
	return [cacheDirectory.path stringByAppendingPathComponent: name];
}

static NSData *MADPublicationJSONData(id object) {
	if (![NSJSONSerialization isValidJSONObject: object]) return nil;
	NSData *encoded = [NSJSONSerialization dataWithJSONObject: object options: 0 error: NULL];
	if (encoded == nil) return nil;
	NSMutableData *data = [NSMutableData dataWithCapacity: encoded.length + 1];
	const uint8_t *bytes = encoded.bytes;
	BOOL inString = NO;
	BOOL escaped = NO;
	for (NSUInteger i = 0; i < encoded.length; i++) {
		uint8_t byte = bytes[i];
		if (inString) {
			[data appendBytes: &byte length: 1];
			if (escaped) { escaped = NO; continue; }
			if (byte == '\\') { escaped = YES; continue; }
			if (byte == '"') inString = NO;
			continue;
		}
		if (byte == '"') { inString = YES; [data appendBytes: &byte length: 1]; continue; }
		if (byte == ' ' || byte == '\t' || byte == '\r' || byte == '\n') continue;
		[data appendBytes: &byte length: 1];
	}
	uint8_t newline = '\n';
	[data appendBytes: &newline length: 1];
	return data;
}

static NSDictionary *MADPublicationMarkerContent(NSString *format,
												 NSString *generation,
												 NSString *owner,
												 long long pid) {
	NSString *start = MADPublicationCurrentProcessStartIdentity();
	NSString *boot = MADPublicationCurrentBootIdentity();
	NSString *created = [MADPublicationISODateFormatter() stringFromDate: [NSDate date]];
	return @{
		@"version": @1,
		@"format": format,
		@"generation": generation ?: @"",
		@"owner": owner ?: @"",
		@"pid": @(pid),
		@"processStart": start ?: @"",
		@"bootId": boot ?: @"",
		@"createdAt": created ?: @"",
	};
}

@interface MADPublicationPin ()
@property (nonatomic, readwrite, copy) NSString *generation;
@property (nonatomic, readwrite, copy) NSString *cacheDirectoryPath;
@property (nonatomic, readwrite, copy) NSString *ownerToken;
@property (nonatomic, readwrite, copy, nullable) NSString *markerPath;
@property (nonatomic) BOOL released;
@property (nonatomic) BOOL retainedInProcess;
@end

static BOOL MADPublicationAcquirePinLocked(NSString *generation,
										   NSURL *cacheDirectory,
										   NSString *ownerToken,
										   NSString **outMarkerPath,
										   NSError **error) {
	if (!MADPublicationTokenIsUUIDString(generation)) {
		if (error) *error = MADPublicationMakeError(MADPublicationErrorInvalidMarker, @"E_GENERATION",
			@"invalid_generation_token", @"The generation token cannot be pinned.", nil);
		return NO;
	}
	if (cacheDirectory == nil || cacheDirectory.path.length == 0) {
		if (error) *error = MADPublicationMakeError(MADPublicationErrorInvalidMarker, @"E_GENERATION",
			@"invalid_cache_directory", @"The cache directory cannot hold a generation pin.", nil);
		return NO;
	}
	if (![MADPrivateStorage prepareManagedDirectoryAtURL: cacheDirectory
										 createIfMissing: YES
												   error: error]) {
		return NO;
	}
	NSString *owner = ownerToken.length > 0 ? ownerToken : MADPublicationOwnerToken();
	long long pid = MADPublicationCurrentProcessIdentifier();
	NSString *markerPath = MADPublicationPinMarkerPath(cacheDirectory, generation, pid, owner);
	NSDictionary *content = MADPublicationMarkerContent(@"mad-pin", generation, owner, pid);
	NSData *data = MADPublicationJSONData(content);
	if (data == nil || !MADPublicationWriteAtomicFile(markerPath, data, error)) {
		if (error && *error == nil) {
			*error = MADPublicationMakeError(MADPublicationErrorStagingFailed, @"E_GENERATION",
				@"pin_write_failed", @"The generation pin marker could not be written.", nil);
		}
		return NO;
	}
	if (outMarkerPath != NULL) *outMarkerPath = markerPath;
	return YES;
}

@implementation MADPublicationPin

+ (nullable instancetype)pinGeneration:(NSString *)generation
					  inCacheDirectory:(NSURL *)cacheDirectory
						 alreadyLocked:(BOOL)alreadyLocked
								 error:(NSError * _Nullable * _Nullable)error {
	if (MADPublicationDirectoryIsUnpublished(cacheDirectory)) {
		MADPublicationPin *pin = [[MADPublicationPin alloc] init];
		pin.generation = generation ?: @"";
		pin.cacheDirectoryPath = cacheDirectory.path ?: @"";
		pin.ownerToken = @"";
		pin.markerPath = nil;
		pin.retainedInProcess = YES;
		MADRefreshRetainProtectedGeneration(pin.generation);
		return pin;
	}
	NSString *owner = MADPublicationOwnerToken();
	NSString *markerPath = nil;
	NSError *localError = nil;
	BOOL ok = NO;
	if (alreadyLocked) {
		ok = MADPublicationAcquirePinLocked(generation, cacheDirectory, owner, &markerPath, &localError);
	} else {
		__block NSString *lockedMarker = nil;
		__block NSError *lockedError = nil;
		NSError *waitError = nil;
		ok = MADPublicationWithLock(cacheDirectory, -1, &waitError, ^BOOL(NSError **blockError) {
			BOOL acquired = MADPublicationAcquirePinLocked(generation, cacheDirectory, owner, &lockedMarker, &lockedError);
			if (!acquired && blockError != NULL) *blockError = lockedError;
			return acquired;
		});
		if (ok) markerPath = lockedMarker;
		if (lockedError != nil) localError = lockedError;
		else if (!ok && waitError != nil) {
			localError = MADPublicationMakeError(MADPublicationErrorStagingFailed,
				@"E_GENERATION", @"pin_write_failed",
				@"The generation pin marker could not be written.", waitError);
		}
	}
	if (!ok) {
		if (error) *error = localError ?: MADPublicationMakeError(MADPublicationErrorStagingFailed,
			@"E_GENERATION", @"pin_write_failed", @"The generation pin marker could not be written.", nil);
		return nil;
	}
	MADPublicationPin *pin = [[MADPublicationPin alloc] init];
	pin.generation = generation;
	pin.cacheDirectoryPath = cacheDirectory.path;
	pin.ownerToken = owner;
	pin.markerPath = markerPath;
	pin.retainedInProcess = YES;
	MADRefreshRetainProtectedGeneration(generation);
	return pin;
}

- (void)releasePin {
	if (self.released) return;
	self.released = YES;
	if (self.retainedInProcess) {
		MADRefreshReleaseProtectedGeneration(self.generation);
		self.retainedInProcess = NO;
	}
	if (self.markerPath.length > 0 && MADPublicationPathIsRegularFile(self.markerPath)) {
		MADFileSystemRemoveItemAtPath(self.markerPath, NULL);
	}
}

- (void)dealloc {
	[self releasePin];
}

@end

#pragma mark - Active staging leases in this process

static NSMutableDictionary<NSString *, NSNumber *> *MADPublicationActiveStageCounts;
static NSObject *MADPublicationActiveStageLock;

static void MADPublicationActiveStageSetup(void) {
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		MADPublicationActiveStageCounts = [NSMutableDictionary dictionary];
		MADPublicationActiveStageLock = [[NSObject alloc] init];
	});
}

static NSString *MADPublicationActiveStageKey(NSURL *cacheDirectory, NSString *generation) {
	NSString *path = cacheDirectory.path.stringByStandardizingPath ?: cacheDirectory.path ?: @"";
	return [NSString stringWithFormat: @"%@\n%@", path, generation ?: @""];
}

static void MADPublicationRetainActiveStage(NSURL *cacheDirectory, NSString *generation) {
	if (cacheDirectory.path.length == 0 || generation.length == 0) return;
	MADPublicationActiveStageSetup();
	NSString *key = MADPublicationActiveStageKey(cacheDirectory, generation);
	@synchronized (MADPublicationActiveStageLock) {
		NSNumber *count = MADPublicationActiveStageCounts[key] ?: @0;
		MADPublicationActiveStageCounts[key] = @(count.unsignedIntegerValue + 1);
		if (count.unsignedIntegerValue == 0) MADRefreshRetainProtectedGeneration(generation);
	}
}

static BOOL MADPublicationReleaseActiveStage(NSURL *cacheDirectory,
											  NSString *generation,
											  BOOL *outHadRegistration) {
	if (outHadRegistration != NULL) *outHadRegistration = NO;
	if (cacheDirectory.path.length == 0 || generation.length == 0) return YES;
	MADPublicationActiveStageSetup();
	NSString *key = MADPublicationActiveStageKey(cacheDirectory, generation);
	BOOL finalRelease = NO;
	BOOL hadRegistration = NO;
	@synchronized (MADPublicationActiveStageLock) {
		NSNumber *count = MADPublicationActiveStageCounts[key];
		if (count == nil) {
			// No in-process registration remains: preserve legacy cleanup of a
			// physical marker when callers release an already-ended lease.
			finalRelease = YES;
		} else {
			hadRegistration = YES;
			if (count.unsignedIntegerValue <= 1) {
				[MADPublicationActiveStageCounts removeObjectForKey: key];
				finalRelease = YES;
			} else {
				MADPublicationActiveStageCounts[key] = @(count.unsignedIntegerValue - 1);
				finalRelease = NO;
			}
		}
	}
	if (outHadRegistration != NULL) *outHadRegistration = hadRegistration;
	return finalRelease;
}

static BOOL MADPublicationBeginStagingLocked(NSURL *cacheDirectory, NSString *generation, NSError **error) {
	if (!MADPublicationTokenIsUUIDString(generation)) {
		if (error) *error = MADPublicationMakeError(MADPublicationErrorInvalidMarker, @"E_GENERATION",
			@"invalid_generation_token", @"The staged generation token is invalid.", nil);
		return NO;
	}
	if (![MADPrivateStorage prepareManagedDirectoryAtURL: cacheDirectory
										 createIfMissing: YES
												   error: error]) {
		return NO;
	}
	NSString *path = MADPublicationStageMarkerPath(cacheDirectory, generation);
	NSDictionary *content = MADPublicationMarkerContent(@"mad-stage", generation,
		MADPublicationOwnerToken(), MADPublicationCurrentProcessIdentifier());
	NSData *data = MADPublicationJSONData(content);
	if (data == nil || !MADPublicationWriteAtomicFile(path, data, error)) {
		if (error && *error == nil) {
			*error = MADPublicationMakeError(MADPublicationErrorStagingFailed, @"E_GENERATION",
				@"stage_lease_failed", @"The publication staging lease could not be written.", nil);
		}
		return NO;
	}
	return YES;
}

BOOL MADPublicationBeginStaging(NSURL *cacheDirectory,
								NSString *generation,
								NSError * _Nullable * _Nullable error) {
	if (cacheDirectory == nil) return YES;
	if (MADPublicationDirectoryIsUnpublished(cacheDirectory)) {
		MADPublicationRetainActiveStage(cacheDirectory, generation);
		return YES;
	}
	BOOL begun = MADPublicationBeginStagingLocked(cacheDirectory, generation, error);
	if (begun) MADPublicationRetainActiveStage(cacheDirectory, generation);
	return begun;
}

void MADPublicationEndStaging(NSURL *cacheDirectory, NSString *generation) {
	if (cacheDirectory == nil || generation.length == 0) return;
	BOOL hadRegistration = NO;
	BOOL finalRelease = MADPublicationReleaseActiveStage(cacheDirectory, generation, &hadRegistration);
	if (!finalRelease) return;
	BOOL unpublished = MADPublicationDirectoryIsUnpublished(cacheDirectory);
	if (!unpublished) {
		NSString *path = MADPublicationStageMarkerPath(cacheDirectory, generation);
		if (MADPublicationPathIsRegularFile(path)) {
			MADFileSystemRemoveItemAtPath(path, NULL);
		}
	}
	if (hadRegistration) MADRefreshReleaseProtectedGeneration(generation);
}

#if defined(MAD_TEST_HOOKS)
NSDictionary<NSString *, NSNumber *> *MADPublicationActiveStageRegistrationsForTesting(void) {
	MADPublicationActiveStageSetup();
	@synchronized (MADPublicationActiveStageLock) {
		return [MADPublicationActiveStageCounts copy] ?: @{};
	}
}

NSArray<NSString *> *MADPublicationProtectedGenerationsForTesting(void) {
	NSSet<NSString *> *protected = MADRefreshProtectedGenerationIdentifiers() ?: [NSSet set];
	return [[protected allObjects] sortedArrayUsingSelector: @selector(compare:)];
}
#endif

#pragma mark - Marker parsing and prune

typedef NS_ENUM(NSInteger, MADPublicationMarkerParse) {
	MADPublicationMarkerParseValid = 0,
	MADPublicationMarkerParseMalformed,
};

static BOOL MADPublicationReadJSONObject(NSString *path, NSDictionary **outObject) {
	if (outObject != NULL) *outObject = nil;
	NSData *data = MADFileSystemReadDataAtPath(path, NULL);
	if (data == nil || data.length == 0) return NO;
	id object = nil;
	@try {
		object = [NSJSONSerialization JSONObjectWithData: data options: 0 error: NULL];
	} @catch (__unused NSException *exception) {
		object = nil;
	}
	if (![object isKindOfClass: [NSDictionary class]]) return NO;
	if (outObject != NULL) *outObject = object;
	return YES;
}

static BOOL MADPublicationValidateMarkerObject(NSDictionary *object,
											   NSString *expectedFormat,
											   NSString *expectedGeneration,
											   NSString *expectedOwner,
											   long long expectedPid,
											   long long *outPid,
											   NSString **outStart,
											   NSString **outBoot) {
	NSArray<NSString *> *expectedKeys = @[@"version", @"format", @"generation", @"owner",
		@"pid", @"processStart", @"bootId", @"createdAt"];
	if (object.count != expectedKeys.count) return NO;
	for (NSString *key in expectedKeys) {
		if (object[key] == nil) return NO;
	}
	long long version = 0;
	if (!MADPublicationJSONIntegerValue(object[@"version"], &version) || version != 1) return NO;
	if (![object[@"format"] isKindOfClass: [NSString class]] ||
		![object[@"format"] isEqualToString: expectedFormat]) return NO;
	if (![object[@"generation"] isKindOfClass: [NSString class]] ||
		![object[@"generation"] isEqualToString: expectedGeneration]) return NO;
	NSString *owner = object[@"owner"];
	if (![owner isKindOfClass: [NSString class]] || !MADPublicationTokenIsUUIDString(owner)) return NO;
	if (expectedOwner.length > 0 && ![owner isEqualToString: expectedOwner]) return NO;
	long long pid = 0;
	if (!MADPublicationJSONIntegerValue(object[@"pid"], &pid) || pid <= 0) return NO;
	if (expectedPid > 0 && pid != expectedPid) return NO;
	NSString *start = object[@"processStart"];
	NSString *boot = object[@"bootId"];
	if (![start isKindOfClass: [NSString class]] || ![boot isKindOfClass: [NSString class]]) return NO;
	NSString *created = object[@"createdAt"];
	if (![created isKindOfClass: [NSString class]]) return NO;
	if ([MADPublicationISODateFormatter() dateFromString: created] == nil) return NO;
	if (outPid != NULL) *outPid = pid;
	if (outStart != NULL) *outStart = start;
	if (outBoot != NULL) *outBoot = boot;
	return YES;
}

static double MADPublicationUnknownMarkerGrace(void) {
	const char *env = getenv(MADPublicationUnknownMarkerGraceEnv.UTF8String);
	if (env != NULL && *env != '\0') {
		char *end = NULL;
		double value = strtod(env, &end);
		if (end != env && *end == '\0' && isfinite(value) && value >= 0) return value;
	}
	return MADPublicationUnknownMarkerDefaultGrace;
}

static BOOL MADPublicationMarkerWithinUnknownGrace(NSString *path) {
	NSDictionary *attributes = MADFileSystemAttributesAtPath(path);
	NSDate *modified = attributes[NSFileModificationDate];
	if (modified == nil) return YES;
	double age = -[modified timeIntervalSinceNow];
	if (!isfinite(age) || age < 0) return YES;
	return age <= MADPublicationUnknownMarkerGrace();
}

static void MADPublicationRemoveMarkerIfFile(NSString *path) {
	if (MADPublicationPathIsRegularFile(path)) {
		MADFileSystemRemoveItemAtPath(path, NULL);
	}
}

/// Parses `.mad-serve-pin-<generation>-<pid>[-<owner>]`.
/// Returns the generation token when the name begins with a valid token; sets
/// `recognized` only when the whole name is a legacy/current marker shape.
static NSString * _Nullable MADPublicationParsePinName(NSString *name,
													   long long *outPid,
													   NSString **outOwner,
													   BOOL *outRecognized,
													   BOOL *outHasToken) {
	if (outPid != NULL) *outPid = 0;
	if (outOwner != NULL) *outOwner = nil;
	if (outRecognized != NULL) *outRecognized = NO;
	if (outHasToken != NULL) *outHasToken = NO;
	if (![name hasPrefix: [MADURLFactory publicationPinPrefix]]) return nil;
	NSString *rest = [name substringFromIndex: [MADURLFactory publicationPinPrefix].length];
	if (rest.length < 36) return nil;
	NSString *token = [rest substringToIndex: 36];
	if (!MADPublicationTokenIsUUIDString(token)) return nil;
	if (outHasToken != NULL) *outHasToken = YES;
	if (rest.length <= 37) return token;
	if ([rest characterAtIndex: 36] != '-') return token;
	NSString *tail = [rest substringFromIndex: 37];
	if (tail.length == 0) return token;
	NSRange dash = [tail rangeOfString: @"-"];
	NSString *pidText = dash.location == NSNotFound ? tail : [tail substringToIndex: dash.location];
	NSString *owner = nil;
	BOOL valid = pidText.length > 0;
	for (NSUInteger i = 0; valid && i < pidText.length; i++) {
		unichar c = [pidText characterAtIndex: i];
		if (c < '0' || c > '9') valid = NO;
	}
	char *end = NULL;
	long long pid = valid ? strtoll(pidText.UTF8String ?: "", &end, 10) : 0;
	if (valid && (end == NULL || *end != '\0' || pid <= 0)) valid = NO;
	if (dash.location != NSNotFound) {
		if (!valid || dash.location + 1 >= tail.length) return token;
		owner = [tail substringFromIndex: dash.location + 1];
		if (!MADPublicationTokenIsUUIDString(owner)) return token;
	}
	if (!valid) return token;
	if (outRecognized != NULL) *outRecognized = YES;
	if (outPid != NULL) *outPid = pid;
	if (outOwner != NULL) *outOwner = owner;
	return token;
}

static NSString * _Nullable MADPublicationParseStageName(NSString *name, BOOL *outHasToken) {
	if (outHasToken != NULL) *outHasToken = NO;
	if (![name hasPrefix: [MADURLFactory publicationStageLeasePrefix]]) return nil;
	NSString *token = [name substringFromIndex: [MADURLFactory publicationStageLeasePrefix].length];
	if (!MADPublicationTokenIsUUIDString(token)) return nil;
	if (outHasToken != NULL) *outHasToken = YES;
	return token;
}

static void MADPublicationProtectToken(NSString *token,
									   NSMutableSet<NSString *> *protectedTokens,
									   NSMutableSet<NSString *> *protectedNames) {
	if (token.length == 0) return;
	[protectedTokens addObject: token];
	[protectedNames addObject: [MADURLFactory resultRowFileNameWithGeneration:token]];
	[protectedNames addObject: [MADURLFactory resultColumnMapFileNameWithGeneration:token]];
	[protectedNames addObject: [MADURLFactory resultTelemetryFileNameWithGeneration:token]];
	for (NSString *name in [MADURLFactory resultDatabaseSidecarFileNamesWithGeneration:token]) {
		[protectedNames addObject: name];
	}
}

static void MADPublicationProtectManifestEntry(NSDictionary *entry,
											   NSMutableSet<NSString *> *protectedTokens,
											   NSMutableSet<NSString *> *protectedNames) {
	if (![entry isKindOfClass: [NSDictionary class]]) return;
	NSString *generation = [entry[@"generation"] isKindOfClass: [NSString class]] ? entry[@"generation"] : nil;
	if (generation.length > 0 && [generation rangeOfString: @"/"].location == NSNotFound) {
		MADPublicationProtectToken(generation, protectedTokens, protectedNames);
	}
	for (NSString *key in @[@"rowFile", @"columnMapFile"]) {
		NSString *name = [entry[key] isKindOfClass: [NSString class]] ? entry[key] : nil;
		if (name.length > 0 && [name rangeOfString: @"/"].location == NSNotFound) {
			[protectedNames addObject: name];
		}
	}
}

static void MADPublicationProtectManifest(NSDictionary *manifest,
										  NSMutableSet<NSString *> *protectedTokens,
										  NSMutableSet<NSString *> *protectedNames) {
	if (![manifest isKindOfClass: [NSDictionary class]]) return;
	MADPublicationProtectManifestEntry(manifest, protectedTokens, protectedNames);
	NSDictionary *nodes = manifest[@"nodes"];
	if ([nodes isKindOfClass: [NSDictionary class]]) {
		for (NSString *key in nodes) {
			MADPublicationProtectManifestEntry(nodes[key], protectedTokens, protectedNames);
		}
	}
}

static void MADPublicationProtectStableSnapshot(NSData *snapshot,
												NSMutableSet<NSString *> *protectedNames) {
	if (snapshot.length == 0) return;
	id map = [NSPropertyListSerialization propertyListWithData: snapshot
													   options: NSPropertyListImmutable
														format: NULL
														 error: NULL];
	if (![map isKindOfClass: [NSDictionary class]]) return;
	NSString *row = ((NSDictionary *)map)[@"urlFastCache"];
	if ([row isKindOfClass: [NSString class]] && row.length > 0 &&
		[row rangeOfString: @"/"].location == NSNotFound) {
		[protectedNames addObject: row];
	}
}

static BOOL MADPublicationTokenFromFileName(NSString *name,
											NSString **outToken,
											BOOL *outAuxiliary) {
	if (outToken != NULL) *outToken = nil;
	if (outAuxiliary != NULL) *outAuxiliary = NO;
	// A token is any non-empty stem; the result names are matched through the
	// policy's suffixes so a renamed convention cannot silently orphan pruning.
	NSString *telemetryExample = [MADURLFactory resultTelemetryFileNameWithGeneration:@"token"];
	NSString *telemetrySuffix = [telemetryExample substringFromIndex:@"token".length];
	if ([name hasSuffix: telemetrySuffix]) {
		if (outToken != NULL) *outToken = [name substringToIndex: name.length - telemetrySuffix.length];
		return YES;
	}
	NSString *sidecarRow = [MADURLFactory resultRowFileNameWithGeneration:@"token"];
	NSString *sidecarSuffix = [sidecarRow substringFromIndex:@"token".length];
	for (NSString *suffix in [MADURLFactory sqliteSidecarSuffixes]) {
		NSString *full = [sidecarSuffix stringByAppendingString:suffix];
		if ([name hasSuffix: full]) {
			if (outToken != NULL) *outToken = [name substringToIndex: name.length - full.length];
			if (outAuxiliary != NULL) *outAuxiliary = YES;
			return YES;
		}
	}
	NSString *rowFull = [MADURLFactory resultRowFileNameWithGeneration:@"token"];
	NSString *mapFull = [MADURLFactory resultColumnMapFileNameWithGeneration:@"token"];
	NSString *rowSuffix = [rowFull substringFromIndex:@"token".length];
	NSString *mapSuffix = [mapFull substringFromIndex:@"token".length];
	if (name.length > rowSuffix.length && [name hasSuffix: rowSuffix]) {
		if (outToken != NULL) *outToken = [name substringToIndex: name.length - rowSuffix.length];
		return YES;
	}
	if (name.length > mapSuffix.length && [name hasSuffix: mapSuffix]) {
		if (outToken != NULL) *outToken = [name substringToIndex: name.length - mapSuffix.length];
		return YES;
	}
	return NO;
}

/// Returns YES when the marker was handled as a pin (live protects, stale
/// removes); NO for malformed markers handled by the bounded grace policy.
static void MADPublicationProcessMarkerFile(NSString *name,
											NSString *cacheDirectoryPath,
											NSMutableSet<NSString *> *protectedTokens,
											NSMutableSet<NSString *> *protectedNames) {
	NSString *path = [cacheDirectoryPath stringByAppendingPathComponent: name];
	BOOL isPin = [name hasPrefix: [MADURLFactory publicationPinPrefix]];
	BOOL isStage = [name hasPrefix: [MADURLFactory publicationStageLeasePrefix]];
	if (!isPin && !isStage) return;
	NSString *token = nil;
	BOOL hasToken = NO;
	BOOL recognized = NO;
	long long pid = 0;
	NSString *owner = nil;
	if (isPin) {
		token = MADPublicationParsePinName(name, &pid, &owner, &recognized, &hasToken);
	} else {
		token = MADPublicationParseStageName(name, &hasToken);
		recognized = hasToken;
	}
	if (!hasToken || token.length == 0) {
		// A malformed marker that names no generation protects nothing and
		// cannot belong to a live reader's generation.  Clean it up.
		MADPublicationRemoveMarkerIfFile(path);
		return;
	}
	NSDictionary *object = nil;
	BOOL exists = MADFileSystemPathExists(path, NULL);
	if (!exists) {
		// The owner removed its own marker between directory enumeration and
		// inspection; a missing file protects nothing.
		return;
	}
	NSData *markerData = MADFileSystemReadDataAtPath(path, NULL);
	BOOL hasContent = markerData.length > 0;
	if (!hasContent) {
		if (recognized && isPin) {
			// Legacy pid-only or c4090 owner-token marker with no versioned
			// content: migrate by PID liveness only.
			if (MADPublicationRecordedProcessIsAlive(pid, nil, nil)) {
				MADPublicationProtectToken(token, protectedTokens, protectedNames);
			} else {
				MADPublicationRemoveMarkerIfFile(path);
			}
			return;
		}
		// A staging lease always carries versioned content; an empty staging
		// marker is malformed.
		if (MADPublicationMarkerWithinUnknownGrace(path)) {
			MADPublicationProtectToken(token, protectedTokens, protectedNames);
		} else {
			MADPublicationRemoveMarkerIfFile(path);
		}
		return;
	}
	if (MADPublicationReadJSONObject(path, &object)) {
		NSString *format = isPin ? @"mad-pin" : @"mad-stage";
		long long contentPid = 0;
		NSString *start = nil;
		NSString *boot = nil;
		BOOL validObject = MADPublicationValidateMarkerObject(object, format, token,
			owner, isPin ? pid : 0, &contentPid, &start, &boot);
		if (validObject) {
			if (MADPublicationRecordedProcessIsAlive(contentPid, start, boot)) {
				MADPublicationProtectToken(token, protectedTokens, protectedNames);
			} else {
				MADPublicationRemoveMarkerIfFile(path);
			}
			return;
		}
	}
	// Malformed content or unknown version: protect conservatively for a
	// bounded grace, then reclaim.  Never forever, and never delete a live
	// reader's generation while the marker could still be its lease.
	if (MADPublicationMarkerWithinUnknownGrace(path)) {
		MADPublicationProtectToken(token, protectedTokens, protectedNames);
	} else {
		MADPublicationRemoveMarkerIfFile(path);
	}
}

void MADPublicationPruneCache(NSURL *cacheDirectory,
							  NSSet<NSString *> *protectedIdentifiers,
							  NSData *previousManifestData,
							  NSDictionary *currentManifest,
							  NSURL *stableURL,
							  NSData *previousStableSnapshot,
							  BOOL legacyNumericTokens) {
	if (cacheDirectory == nil || cacheDirectory.path.length == 0) return;
	NSError *lockError = nil;
	BOOL ran = MADPublicationWithLock(cacheDirectory, -1, &lockError, ^BOOL(NSError **error) {
		(void)error;
		NSMutableSet<NSString *> *protectedTokens = [NSMutableSet set];
		NSMutableSet<NSString *> *protectedNames = [NSMutableSet set];
		if (stableURL.lastPathComponent.length > 0) {
			[protectedNames addObject: stableURL.lastPathComponent];
		}
		NSDictionary *stableMap = nil;
		if (stableURL != nil) {
			NSData *mapData = MADFileSystemReadDataAtPath(stableURL.path, NULL);
			if (mapData.length > 0) {
				id plist = [NSPropertyListSerialization propertyListWithData: mapData
																	options: NSPropertyListImmutable
																	 format: NULL
																	  error: NULL];
				if ([plist isKindOfClass: [NSDictionary class]]) stableMap = plist;
			}
		}
		NSString *stableRow = [stableMap[@"urlFastCache"] isKindOfClass: [NSString class]]
			? stableMap[@"urlFastCache"] : nil;
		if (stableRow.length > 0 && [stableRow rangeOfString: @"/"].location == NSNotFound) {
			[protectedNames addObject: stableRow];
		}
		MADPublicationProtectStableSnapshot(previousStableSnapshot, protectedNames);
		MADPublicationProtectManifest(currentManifest, protectedTokens, protectedNames);
		if (previousManifestData.length > 0) {
			id previous = nil;
			@try {
				previous = [NSJSONSerialization JSONObjectWithData: previousManifestData options: 0 error: NULL];
			} @catch (__unused NSException *exception) {
				previous = nil;
			}
			if ([previous isKindOfClass: [NSDictionary class]]) {
				MADPublicationProtectManifest(previous, protectedTokens, protectedNames);
			}
		}
		for (NSString *identifier in protectedIdentifiers) {
			if (![identifier isKindOfClass: [NSString class]] || identifier.length == 0) continue;
			if ([identifier rangeOfString: @"/"].location != NSNotFound) continue;
			[protectedNames addObject: identifier];
			NSString *token = nil;
			BOOL auxiliary = NO;
			if (MADPublicationTokenFromFileName(identifier, &token, &auxiliary) && token.length > 0) {
				[protectedTokens addObject: token];
			} else if (MADPublicationTokenIsUUIDString(identifier)) {
				MADPublicationProtectToken(identifier, protectedTokens, protectedNames);
			}
		}
		for (NSString *identifier in MADRefreshProtectedGenerationIdentifiers()) {
			if (identifier.length == 0 || [identifier rangeOfString: @"/"].location != NSNotFound) continue;
			MADPublicationProtectToken(identifier, protectedTokens, protectedNames);
		}
		NSArray<NSString *> *names = [MADFileSystemContentsOfDirectoryAtPath(cacheDirectory.path, NULL)
			sortedArrayUsingSelector: @selector(compare:)];
		if (names == nil) return YES;
		// Read every marker before deleting anything: directory order is
		// unspecified, so a marker may follow the generation it protects.
		for (NSString *name in names) {
			if ([name hasPrefix: [MADURLFactory publicationPinPrefix]] || [name hasPrefix: [MADURLFactory publicationStageLeasePrefix]]) {
				MADPublicationProcessMarkerFile(name, cacheDirectory.path, protectedTokens, protectedNames);
			}
		}
		NSMutableDictionary<NSString *, NSMutableArray<NSString *> *> *filesByToken =
			[NSMutableDictionary dictionary];
		for (NSString *name in names) {
			if ([name hasPrefix: [MADURLFactory publicationPinPrefix]] || [name hasPrefix: [MADURLFactory publicationStageLeasePrefix]]) continue;
			if ([protectedNames containsObject: name]) continue;
			NSString *token = nil;
			BOOL auxiliary = NO;
			if (!MADPublicationTokenFromFileName(name, &token, &auxiliary)) continue;
			BOOL uuid = MADPublicationTokenIsUUIDString(token);
			BOOL legacy = legacyNumericTokens && MADPublicationTokenIsLegacyDigits(token);
			if (!uuid && !legacy) continue;
			if ([protectedTokens containsObject: token]) continue;
			NSString *path = [cacheDirectory.path stringByAppendingPathComponent: name];
			if (!MADPublicationPathIsRegularFile(path)) continue;
			NSMutableArray<NSString *> *list = filesByToken[token];
			if (list == nil) {
				list = [NSMutableArray array];
				filesByToken[token] = list;
			}
			[list addObject: name];
		}
		for (NSString *token in [filesByToken.allKeys sortedArrayUsingSelector: @selector(compare:)]) {
			NSArray<NSString *> *files = filesByToken[token];
			NSString *mapName = [MADURLFactory resultColumnMapFileNameWithGeneration:token];
			BOOL mapFailed = NO;
			if ([files containsObject: mapName]) {
				NSString *mapPath = [cacheDirectory.path stringByAppendingPathComponent: mapName];
				if (MADPublicationPathIsRegularFile(mapPath)) {
					if (!MADFileSystemRemoveItemAtPath(mapPath, NULL) &&
						MADFileSystemPathExists(mapPath, NULL)) {
						mapFailed = YES;
					}
				}
			}
			if (mapFailed) {
				// Keep the row/map pair intact; retry the whole token next prune.
				continue;
			}
			NSMutableArray<NSString *> *ordered = [NSMutableArray arrayWithArray:
				[MADURLFactory resultDatabaseSidecarFileNamesWithGeneration:token]];
			[ordered addObject:[MADURLFactory resultRowFileNameWithGeneration:token]];
			[ordered addObject:[MADURLFactory resultTelemetryFileNameWithGeneration:token]];
			for (NSString *name in ordered) {
				if (![files containsObject: name]) continue;
				NSString *path = [cacheDirectory.path stringByAppendingPathComponent: name];
				if (!MADPublicationPathIsRegularFile(path)) continue;
				MADFileSystemRemoveItemAtPath(path, NULL);
			}
		}
		return YES;
	});
	if (!ran) {
		os_log_debug(GetMadLog(), "Publication prune skipped: %@", lockError.localizedDescription);
	}
}

#pragma mark - Export staging ownership

static NSString *MADPublicationProcessStartToken(NSString *start, NSString *boot) {
	NSString *material = [NSString stringWithFormat: @"MAD-EXPORT-OWNER-V1\n%@\n%@", boot ?: @"", start ?: @""];
	NSData *digest = [MADSHA256 digestOfString: material];
	const uint8_t *bytes = digest.bytes;
	if (digest.length < 8) return @"0000000000000000";
	NSMutableString *token = [NSMutableString stringWithCapacity: 16];
	for (NSUInteger i = 0; i < 8; i++) {
		[token appendFormat: @"%02x", bytes[i]];
	}
	return token;
}

static BOOL MADPublicationStartTokenForPID(long long pid, NSString **outToken) {
	if (outToken != NULL) *outToken = nil;
	BOOL live = NO;
	NSString *start = nil;
	NSString *boot = nil;
	MADPublicationQueryProcess(pid, &live, &start, &boot);
	if (!live) return NO;
	if (start.length == 0) return NO;
	if (outToken != NULL) *outToken = MADPublicationProcessStartToken(start, boot);
	return YES;
}

NSString *MADPublicationNewExportStagingFileName(void) {
	NSString *start = MADPublicationCurrentProcessStartIdentity();
	NSString *boot = MADPublicationCurrentBootIdentity();
	NSString *token = MADPublicationProcessStartToken(start, boot);
	// Compact private sibling: 16 hex digits of random identity (retried by the
	// caller's exclusive creation on collision) plus the pid and an 8-hex prefix
	// of the boot/start token for stale-file reclamation.  The historical
	// 36-character UUID name is still parsed by the cleanup with
	// MADURLFactory +parseExportStagingFileName:.
	NSString *random = [[[NSUUID UUID].UUIDString stringByReplacingOccurrencesOfString:@"-"
																			withString:@""] lowercaseString];
	NSString *identifier = random.length >= 16 ? [random substringToIndex:16] : random;
	NSString *name = [MADURLFactory exportStagingFileNameWithIdentifier:identifier
													  processIdentifier:MADPublicationCurrentProcessIdentifier()
													   processStartToken:token];
	return name ?: @"";
}

MADFileSystemOwnedFile * _Nullable MADPublicationReserveExportStagingFileInDirectory(NSURL *directory,
																					  NSError * _Nullable __autoreleasing * _Nullable error) {
	if (error != NULL) *error = nil;
	if (directory == nil || directory.path.length == 0) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: NSCocoaErrorDomain code: 512
									 userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"The export destination directory is missing.", @"Export staging error when no destination directory is available.") }];
		}
		return nil;
	}
	MADPublicationCleanupStaleExportStagingFiles(directory);
	NSError *lastError = nil;
	for (int attempt = 0; attempt < 32; attempt++) {
		NSString *name = MADPublicationNewExportStagingFileName();
		if (name.length == 0) break;
		NSURL *candidate = [directory URLByAppendingPathComponent:name isDirectory:NO];
		NSString *path = candidate.path;
		if (path.length == 0) break;
		NSError *createError = nil;
		MADFileSystemOwnedFile *reserved = [MADFileSystemOwnedFile createExclusiveEmptyFileAtPath:path
																						privacy:MADFileSystemWritePrivacyOrdinary
																						  error:&createError];
		if (reserved != nil) return reserved;
		lastError = createError;
		if (createError.code != 516) break;
	}
	if (error != NULL) {
		*error = lastError ?: [NSError errorWithDomain: NSCocoaErrorDomain code: 512
												userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"The export staging file could not be created.", @"Export staging error when no staging sibling could be reserved.") }];
	}
	return nil;
}

NSURL * _Nullable MADPublicationReserveExportStagingURLInDirectory(NSURL *directory) {
	MADFileSystemOwnedFile *reserved = MADPublicationReserveExportStagingFileInDirectory(directory, NULL);
	NSString *path = reserved.path;
	if (path.length == 0) return nil;
	[reserved close];
	return [NSURL fileURLWithPath:path isDirectory:NO];
}

static BOOL MADPublicationParseExportStagingName(NSString *name,
												 long long *outPid,
												 NSString **outStartToken) {
	return [MADURLFactory parseExportStagingFileName:name
								   processIdentifier:outPid
								   processStartToken:outStartToken];
}

void MADPublicationCleanupStaleExportStagingFiles(NSURL *directory) {
	if (directory == nil || directory.path.length == 0) return;
	NSArray<NSString *> *names = MADFileSystemContentsOfDirectoryAtPath(directory.path, NULL);
	if (names == nil) return;
	for (NSString *name in names) {
		if (![name hasPrefix: [MADURLFactory exportStagingFileNamePrefix]] ||
			![name hasSuffix: [MADURLFactory exportStagingFileNameSuffix]]) continue;
		long long pid = 0;
		NSString *storedToken = nil;
		if (!MADPublicationParseExportStagingName(name, &pid, &storedToken)) continue;
		NSString *path = [directory.path stringByAppendingPathComponent: name];
		if (!MADPublicationPathIsRegularFile(path)) continue;
		NSString *liveToken = nil;
		BOOL knownLive = MADPublicationStartTokenForPID(pid, &liveToken);
		if (!knownLive) {
			// No live process owns this pid; reclaim the dead owner's staging
			// file.  A permission-limited live owner returns NO from the query
			// only when kill says dead; the API above returns NO for both dead
			// and unreadable identities, so check liveness conservatively first.
			BOOL alive = NO;
			NSString *start = nil;
			NSString *boot = nil;
			MADPublicationQueryProcess(pid, &alive, &start, &boot);
			if (alive) {
				if (start.length > 0) {
					NSString *live = MADPublicationProcessStartToken(start, boot);
					BOOL sameOwner = [live isEqualToString: storedToken] ||
						(storedToken.length > 0 && storedToken.length < live.length &&
						 [live hasPrefix: storedToken]);
					if (sameOwner) continue; // same live owner
				} else {
					continue; // live but unreadable start: preserve
				}
			}
			MADFileSystemRemoveItemAtPath(path, NULL);
			continue;
		}
		BOOL staleToken = liveToken != nil && ![liveToken isEqualToString: storedToken] &&
			!(storedToken.length > 0 && storedToken.length < liveToken.length &&
			  [liveToken hasPrefix: storedToken]);
		if (staleToken) {
			// The pid was reused by another process; the recorded owner is gone.
			MADFileSystemRemoveItemAtPath(path, NULL);
		}
	}
}

#pragma mark - Sync helpers

BOOL MADPublicationSyncPath(NSString *path, BOOL directory) {
	if (path.length == 0) return NO;
#if defined(_WIN32)
	wchar_t *wide = MADWinLongPathCopy(path);
	if (wide == NULL) return NO;
	HANDLE handle = CreateFileW(wide, GENERIC_READ | GENERIC_WRITE,
								FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
								NULL, OPEN_EXISTING,
								directory ? FILE_FLAG_BACKUP_SEMANTICS : FILE_ATTRIBUTE_NORMAL, NULL);
	free(wide);
	if (handle == INVALID_HANDLE_VALUE) return NO;
	BOOL flushed = FlushFileBuffers(handle) != 0;
	CloseHandle(handle);
	return flushed;
#else
	int descriptor = open(path.fileSystemRepresentation, O_RDONLY);
	if (descriptor < 0) return NO;
	BOOL synced = fsync(descriptor) == 0;
	close(descriptor);
	return synced;
#endif
}

BOOL MADPublicationSyncParentDirectory(NSString *path) {
	if (path.length == 0) return NO;
	NSString *parent = path.stringByDeletingLastPathComponent;
	if (parent.length == 0) return NO;
	return MADPublicationSyncPath(parent, YES);
}
