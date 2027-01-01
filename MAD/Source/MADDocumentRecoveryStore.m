//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADDocumentRecoveryStore.m
//  MAD
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import <MAD/MADDocumentRecoveryStore.h>
#import <MAD/MADHeadlessDocument.h>

#import <Foundation/NSData.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSJSONSerialization.h>
#import <Foundation/NSPathUtilities.h>
#import <Foundation/NSProcessInfo.h>

#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

#if defined(_WIN32)
#include <direct.h>
#include <fcntl.h>
#include <io.h>
#include <process.h>
#include <sys/stat.h>
#include <windows.h>
#import <MADFoundation/MADWindowsSecurity.h>
#else
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/file.h>
#include <unistd.h>
#endif

NSString * const MADDocumentRecoveryErrorDomain = @"com.everydayapps.mad.recovery";

static NSDate *MADRecoveryDate(NSString *text);
static BOOL MADRecoveryWriteAtomic(NSData *data, NSURL *url, NSError **error);

static NSError *MADRecoveryError(MADDocumentRecoveryErrorCode code, NSString *message) {
	return [NSError errorWithDomain: MADDocumentRecoveryErrorDomain
							   code: code
						   userInfo: @{ NSLocalizedDescriptionKey: message ?: @"Recovery failed." }];
}

static long long MADRecoveryProcessIdentifier(void) {
#if defined(_WIN32)
	return (long long)_getpid();
#else
	return (long long)getpid();
#endif
}

static NSString *MADRecoveryHostName(void) {
#if defined(_WIN32)
	wchar_t buffer[256];
	DWORD length = 256;
	if (GetComputerNameW(buffer, &length)) {
		return [[NSString alloc] initWithBytes: buffer length: length * sizeof(wchar_t)
									 encoding: NSUTF16LittleEndianStringEncoding] ?: @"";
	}
	return @"";
#else
	char buffer[256] = {0};
	if (gethostname(buffer, sizeof(buffer) - 1) == 0) {
		return [[NSString alloc] initWithUTF8String: buffer] ?: @"";
	}
	return @"";
#endif
}

static BOOL MADRecoveryProcessIsAlive(long long identifier) {
	if (identifier <= 0) return NO;
#if defined(_WIN32)
	HANDLE process = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, (DWORD)identifier);
	if (process == NULL) return NO;
	DWORD exitCode = 0;
	BOOL alive = GetExitCodeProcess(process, &exitCode) && exitCode == STILL_ACTIVE;
	CloseHandle(process);
	return alive;
#else
	if (kill((pid_t)identifier, 0) == 0) return YES;
	return errno == EPERM;
#endif
}

/// The lease is a report from one process, not a heartbeat deadline.  On this
/// host the process table is authoritative: a live process stays the owner for
/// as long as it runs, including after sleep and long idle periods.  Only a
/// lease from another host falls back to the timestamp, because its process
/// cannot be inspected here.
static BOOL MADRecoveryLeaseIsLive(NSDictionary *lease) {
	if (![lease isKindOfClass: [NSDictionary class]]) return NO;
	NSString *host = lease[@"host"];
	NSNumber *pid = lease[@"pid"];
	if (![host isKindOfClass: [NSString class]] || ![pid isKindOfClass: [NSNumber class]]) return NO;
	BOOL sameHost = [host isEqualToString: MADRecoveryHostName()];
	if (sameHost) return MADRecoveryProcessIsAlive(pid.longLongValue);
	NSDate *updated = MADRecoveryDate(lease[@"updatedAt"]);
	return updated != nil && [[NSDate date] timeIntervalSinceDate: updated] < 300.0;
}

static NSString *MADRecoveryLeaseOwnerToken(NSDictionary *lease) {
	NSString *token = [lease isKindOfClass: [NSDictionary class]] ? lease[@"owner"] : nil;
	return [token isKindOfClass: [NSString class]] ? token : nil;
}

/// Ownership is per client handle, not per process: two handles in one serve
/// process have different tokens, so a live lease owned by the other handle is
/// a competing claim rather than a retry.
static BOOL MADRecoveryLeaseIsOwnedBySession(NSDictionary *lease, MADRecoverySession *session) {
	if (![lease isKindOfClass: [NSDictionary class]] || session == nil) return NO;
	NSString *host = lease[@"host"];
	NSNumber *pid = lease[@"pid"];
	if (![host isKindOfClass: [NSString class]] || ![host isEqualToString: MADRecoveryHostName()] ||
		![pid isKindOfClass: [NSNumber class]] || pid.longLongValue != MADRecoveryProcessIdentifier()) {
		return NO;
	}
	NSString *leaseToken = MADRecoveryLeaseOwnerToken(lease);
	NSString *sessionToken = session.ownerToken;
	if (leaseToken.length == 0) return sessionToken.length > 0;
	return sessionToken.length > 0 && [leaseToken isEqualToString: sessionToken];
}

static NSURL *MADRecoveryTombstoneURL(NSURL *directory) {
	return [directory URLByAppendingPathComponent: @".discard"];
}

static BOOL MADRecoverySessionIsTombstoned(NSURL *directory) {
	return [[NSFileManager defaultManager] fileExistsAtPath: MADRecoveryTombstoneURL(directory).path];
}

static NSUInteger MADRecoverySequenceFromName(NSString *name) {
	if (![name hasPrefix: @"checkpoint-"] || ![name.pathExtension isEqualToString: @"mad"]) return 0;
	NSRange dash = [name rangeOfString: @"checkpoint-"];
	NSRange dot = [name rangeOfString: @"." options: NSBackwardsSearch];
	if (dash.location != 0 || dot.location == NSNotFound || dot.location <= dash.length) return 0;
	NSString *digits = [name substringWithRange: NSMakeRange(dash.length, dot.location - dash.length)];
	if (digits.length == 0) return 0;
	NSCharacterSet *notDigits = [[NSCharacterSet decimalDigitCharacterSet] invertedSet];
	if ([digits rangeOfCharacterFromSet: notDigits].location != NSNotFound) return 0;
	unsigned long long value = digits.longLongValue;
	return value > NSUIntegerMax ? NSUIntegerMax : (NSUInteger)value;
}

static NSURL *MADRecoveryRevisionURL(NSURL *directory, NSUInteger sequence) {
	return [directory URLByAppendingPathComponent:
		[NSString stringWithFormat: @"checkpoint-%lu.revision", (unsigned long)sequence]];
}

static BOOL MADRecoveryWriteRevision(NSInteger revision, NSURL *directory, NSUInteger sequence) {
	NSData *data = [[NSString stringWithFormat: @"%ld\n", (long)revision]
		dataUsingEncoding: NSUTF8StringEncoding];
	return MADRecoveryWriteAtomic(data, MADRecoveryRevisionURL(directory, sequence), NULL);
}

static BOOL MADRecoveryReadRevision(NSURL *directory, NSUInteger sequence, NSInteger *revision) {
	NSData *data = [NSData dataWithContentsOfURL: MADRecoveryRevisionURL(directory, sequence)
										 options: 0 error: NULL];
	if (data.length == 0) return NO;
	NSString *text = [[NSString alloc] initWithData: data encoding: NSUTF8StringEncoding];
	if (revision != NULL) *revision = text.integerValue;
	return YES;
}

static BOOL MADRecoveryWriteTombstone(NSURL *directory) {
	return MADRecoveryWriteAtomic([NSData data], MADRecoveryTombstoneURL(directory), NULL);
}

#if defined(_WIN32)
static wchar_t *MADRecoveryWidePath(NSString *path) {
	const char *utf8 = path.UTF8String;
	if (utf8 == NULL) return NULL;
	int length = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (length <= 0) return NULL;
	wchar_t *wide = calloc((size_t)length, sizeof(wchar_t));
	if (wide == NULL) return NULL;
	MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, length);
	return wide;
}
#endif

/// A per-session advisory lock serializes checkpoint, claim, touch and discard
/// across processes.  The lock file carries no state; it only orders the
/// readers of owner.json and the checkpoint directory.
static int MADRecoveryOpenSessionLock(NSURL *sessionDirectory) {
	NSString *path = [sessionDirectory.path stringByAppendingPathComponent: @".owner.lock"];
#if defined(_WIN32)
	wchar_t *wide = MADRecoveryWidePath(path);
	if (wide == NULL) return -1;
	int descriptor = _wopen(wide, _O_CREAT | _O_RDWR | _O_BINARY, _S_IREAD | _S_IWRITE);
	free(wide);
	return descriptor;
#else
	return open(path.fileSystemRepresentation, O_CREAT | O_RDWR, 0600);
#endif
}

static BOOL MADRecoveryLockSession(int descriptor) {
	if (descriptor < 0) return NO;
#if defined(_WIN32)
	HANDLE handle = (HANDLE)_get_osfhandle(descriptor);
	if (handle == INVALID_HANDLE_VALUE) return NO;
	OVERLAPPED overlapped = {0};
	return LockFileEx(handle, LOCKFILE_EXCLUSIVE_LOCK, 0, 1, 0, &overlapped) != 0;
#else
	int result;
	do {
		result = flock(descriptor, LOCK_EX);
	} while (result != 0 && errno == EINTR);
	return result == 0;
#endif
}

static void MADRecoveryUnlockSession(int descriptor) {
	if (descriptor < 0) return;
#if defined(_WIN32)
	HANDLE handle = (HANDLE)_get_osfhandle(descriptor);
	if (handle == INVALID_HANDLE_VALUE) return;
	OVERLAPPED overlapped = {0};
	UnlockFileEx(handle, 0, 1, 0, &overlapped);
#else
	flock(descriptor, LOCK_UN);
#endif
}

static void MADRecoveryCloseSessionLock(int descriptor) {
	if (descriptor < 0) return;
#if defined(_WIN32)
	_close(descriptor);
#else
	close(descriptor);
#endif
}

static BOOL MADRecoveryWriteAtomic(NSData *data, NSURL *url, NSError **error) {
	// A short unique suffix keeps the atomic sidecar below MAX_PATH for deep
	// recovery roots: the destination's revision sidecar is the longest generated
	// name, and a full UUID temp could add 41 characters to it.  The session lock
	// serializes the durable writes for one session; the 8 hex digits only have to
	// keep unrelated same-directory publications apart.
	NSString *token = [[[NSUUID UUID] UUIDString] substringToIndex: 8];
	NSString *temporary = [url.path stringByAppendingFormat: @".tmp-%@", token];
#if defined(_WIN32)
	wchar_t wideTemporary[32768], wideDestination[32768];
	if (MultiByteToWideChar(CP_UTF8, 0, temporary.UTF8String, -1, wideTemporary, 32768) <= 0 ||
		MultiByteToWideChar(CP_UTF8, 0, url.path.UTF8String, -1, wideDestination, 32768) <= 0) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			@"A recovery path cannot be represented on this system.");
		return NO;
	}
	int descriptor = _wopen(wideTemporary, _O_WRONLY | _O_CREAT | _O_EXCL | _O_BINARY,
							_S_IREAD | _S_IWRITE);
	if (descriptor < 0) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			@"A recovery temporary file could not be created.");
		return NO;
	}
	BOOL written = _write(descriptor, data.bytes, (unsigned int)data.length) == (int)data.length;
	if (written) written = _commit(descriptor) == 0;
	_close(descriptor);
	if (written) written = MoveFileExW(wideTemporary, wideDestination, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
	if (!written) _wunlink(wideTemporary);
#else
	int descriptor = open(temporary.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL, 0600);
	if (descriptor < 0) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			@"A recovery temporary file could not be created.");
		return NO;
	}
	BOOL written = YES;
	const uint8_t *bytes = data.bytes;
	NSUInteger remaining = data.length;
	while (remaining > 0) {
		ssize_t count = write(descriptor, bytes, remaining);
		if (count < 0) {
			if (errno == EINTR) continue;
			written = NO;
			break;
		}
		bytes += count;
		remaining -= (NSUInteger)count;
	}
	if (written) written = fsync(descriptor) == 0;
	close(descriptor);
	if (written) written = rename(temporary.fileSystemRepresentation, url.path.fileSystemRepresentation) == 0;
	if (!written) unlink(temporary.fileSystemRepresentation);
#endif
	if (!written) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			[NSString stringWithFormat: @"The recovery file '%@' could not be published.", url.path]);
		return NO;
	}
	return YES;
}

/// GNUstep's -removeItemAtURL: can report "The data is invalid" after it has
/// already removed every entry of an empty Windows directory.  Finish the
/// directory removal through the platform call rather than leaving an empty
/// session behind.
static BOOL MADRecoveryRemoveEmptyDirectory(NSURL *url) {
	const char *utf8 = url.path.UTF8String;
	if (utf8 == NULL) return NO;
#if defined(_WIN32)
	int length = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (length <= 1) return NO;
	wchar_t *wide = calloc((size_t)length, sizeof(wchar_t));
	if (wide == NULL) return NO;
	BOOL ok = NO;
	if (MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, length) > 0) {
		size_t end = wcslen(wide);
		while (end > 3 && (wide[end - 1] == L'/' || wide[end - 1] == L'\\')) wide[--end] = L'\0';
		for (size_t i = 0; i < end; i++) {
			if (wide[i] == L'/') wide[i] = L'\\';
		}
		ok = _wrmdir(wide) == 0 || errno == ENOENT;
	}
	free(wide);
	return ok;
#else
	return rmdir(utf8) == 0 || errno == ENOENT;
#endif
}

static BOOL MADRecoveryDirectoryIsEmpty(NSURL *url) {
	NSArray<NSString *> *contents = [[NSFileManager defaultManager] contentsOfDirectoryAtPath: url.path
																						 error: NULL];
	return contents != nil && contents.count == 0;
}

/// Removes every entry of a discarded session except the discard marker.  The
/// marker is deleted last, after the contents are gone, because Windows refuses
/// to delete a checkpoint another handle still holds: a recursive directory
/// removal can delete the marker first and expose the held checkpoint on the
/// next listing.  Answers YES only when every other entry was removed.
static BOOL MADRecoveryRemoveSessionContents(NSURL *directory) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSArray<NSString *> *names = [manager contentsOfDirectoryAtPath: directory.path error: NULL] ?: @[];
	BOOL removedEverything = YES;
	for (NSString *name in names) {
		if ([name isEqualToString: @".discard"]) continue;
		NSURL *entry = [directory URLByAppendingPathComponent: name];
		if (![manager removeItemAtURL: entry error: NULL]) removedEverything = NO;
	}
	return removedEverything;
}

static NSData *MADRecoveryJSON(id object, NSError **error) {
#if defined(__APPLE__)
	// Sorted keys make the session metadata byte-stable for a given revision.
	// GNUstep Base does not declare the option; its object order is used there.
	NSJSONWritingOptions options = NSJSONWritingSortedKeys;
#else
	NSJSONWritingOptions options = 0;
#endif
	NSData *data = [NSJSONSerialization dataWithJSONObject: object
												   options: options
													 error: error];
	if (data == nil) return nil;
	NSMutableData *line = [data mutableCopy];
	uint8_t newline = '\n';
	[line appendBytes: &newline length: 1];
	return line;
}

static NSString *MADRecoveryISO(NSDate *date) {
	static NSDateFormatter *formatter;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		formatter = [[NSDateFormatter alloc] init];
		formatter.locale = [NSLocale localeWithLocaleIdentifier: @"en_US_POSIX"];
		formatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT: 0];
		formatter.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss'Z'";
	});
	return [formatter stringFromDate: date ?: [NSDate date]];
}

static NSDate *MADRecoveryDate(NSString *text) {
	static NSDateFormatter *formatter;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		formatter = [[NSDateFormatter alloc] init];
		formatter.locale = [NSLocale localeWithLocaleIdentifier: @"en_US_POSIX"];
		formatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT: 0];
		formatter.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss'Z'";
	});
	return [formatter dateFromString: text ?: @""] ?: [NSDate dateWithTimeIntervalSince1970: 0];
}

@interface MADRecoverySession ()
@property (copy, nonatomic, readwrite) NSString *sessionID;
@property (copy, nonatomic, readwrite) NSString *displayName;
@property (strong, nonatomic, readwrite, nullable) NSURL *sourceURL;
@property (copy, nonatomic, readwrite, nullable) NSString *baseDigest;
@property (nonatomic, readwrite) NSInteger revision;
@property (nonatomic, readwrite) NSUInteger sequence;
@property (nonatomic, readwrite) BOOL dirty;
@property (strong, nonatomic, readwrite) NSDate *updatedAt;
@property (nonatomic, readwrite) unsigned long long byteCount;
@property (strong, nonatomic, readwrite, nullable) NSURL *checkpointURL;
@property (nonatomic, readwrite) BOOL live;
@property (copy, nonatomic, readwrite, nullable) NSString *ownerToken;
@property (copy, nonatomic, readwrite, nullable) NSString *recoveredFromSessionID;
@property (strong, nonatomic) NSURL *directory;
@end

@implementation MADRecoverySession
@end

@interface MADDocumentRecoveryStore ()
@property (readwrite, copy, nonatomic) NSURL *directory;
- (void)pruneSessionDirectory:(NSURL *)directory;
- (nullable MADRecoverySession *)sessionWithMetadataAtURL:(NSURL *)metadataURL directory:(NSURL *)directory;
- (nullable NSDictionary *)leaseAtDirectory:(NSURL *)directory;
- (BOOL)ensureSessionDirectory:(NSURL *)directory isOwnedWithSession:(MADRecoverySession *)session
						 error:(NSError **)error;
- (nullable NSURL *)newestValidCheckpointAtDirectory:(NSURL *)directory sequence:(NSUInteger *)sequence;
- (NSUInteger)nextSequenceForDirectory:(NSURL *)directory session:(MADRecoverySession *)session;
- (BOOL)markSessionDiscarded:(NSURL *)directory;
- (void)releaseLeaseAtDirectory:(NSURL *)directory;
- (nullable MADRecoverySession *)claimSessionWithIdentifier:(NSString *)sessionID
												 ownerToken:(nullable NSString *)ownerToken
													  error:(NSError **)error;
@end

@implementation MADDocumentRecoveryStore

static NSString * _Nullable MADRecoveryEnvironment(NSString *name) {
	const char *raw = getenv(name.UTF8String);
	if (raw == NULL || raw[0] == '\0') return nil;
	return [NSString stringWithUTF8String:raw];
}

static BOOL MADRecoveryAbsolutePath(NSString *path) {
	if (path.length == 0) return NO;
#if defined(_WIN32)
	if (path.length >= 3 && [path characterAtIndex:1] == ':') {
		unichar slash = [path characterAtIndex:2];
		return slash == '/' || slash == '\\';
	}
	return [path hasPrefix:@"\\\\"] || [path hasPrefix:@"/"];
#else
	return [path hasPrefix:@"/"];
#endif
}

#if defined(_WIN32)
static BOOL MADRecoveryWindowsDaclIsPrivate(PSID owner, PACL dacl,
												SECURITY_DESCRIPTOR_CONTROL control,
												const MADWinIdentity *identity) {
	if (owner == NULL || dacl == NULL || identity == NULL) return NO;
	if ((control & SE_DACL_PROTECTED) == 0) return NO;
	return MADWinVisitDacl(dacl, ^BOOL(ACE_HEADER *header, PSID sid, ACCESS_MASK mask) {
		(void)mask;
		if (header->AceType == ACCESS_ALLOWED_ACE_TYPE) {
			if (MADWinSidIsAllowedForOwner(sid, owner, identity, YES)) return YES;
			// CREATOR OWNER (S-1-3-0) is the inherit-only placeholder older
			// Windows profiles leave on user-owned directories; it names the
			// verified owner accepted by the existing ownership policy.
			return IsWellKnownSid(sid, WinCreatorOwnerSid) && MADWinOwnerIsAcceptable(owner, identity);
		}
		if (header->AceType == ACCESS_DENIED_ACE_TYPE) return sid != NULL;
		return NO;
	});
}

/// Opens exactly the directory object at `path` without following reparse
/// points and validates ownership/type (and optionally private DACL) on that
/// handle.  When `allowRepair` is YES the private DACL is applied to the same
/// opened handle, so a pathname replacement after validation cannot redirect
/// the permission change to a different object.
static BOOL MADRecoveryWindowsCheckDirectory(NSString *path,
											 BOOL requirePrivate,
											 BOOL allowRepair,
											 NSError **error) {
	wchar_t *wide = MADWinWidePath(path);
	DWORD access = READ_CONTROL | FILE_READ_ATTRIBUTES | (allowRepair ? WRITE_DAC : 0);
	HANDLE handle = wide != NULL ? CreateFileW(wide, access,
		FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
		FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL) : INVALID_HANDLE_VALUE;
	free(wide);
	if (handle == INVALID_HANDLE_VALUE) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			@"The recovery directory could not be opened safely.");
		return NO;
	}
	BY_HANDLE_FILE_INFORMATION information;
	memset(&information, 0, sizeof(information));
	BOOL gotInfo = GetFileInformationByHandle(handle, &information);
	BOOL realDirectory = gotInfo &&
		(information.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0 &&
		(information.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) == 0;
	if (!realDirectory) {
		CloseHandle(handle);
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			@"The recovery directory is not a real directory.");
		return NO;
	}
	MADWinIdentity identity;
	BOOL identityReady = MADWinIdentityInit(&identity);
	BOOL ownerOK = NO;
	BOOL privateOK = !requirePrivate;
	for (int pass = 0; pass < 2; pass++) {
		PSID owner = NULL;
		PACL dacl = NULL;
		PSECURITY_DESCRIPTOR descriptor = NULL;
		DWORD status = GetSecurityInfo(handle, SE_FILE_OBJECT,
			OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
			&owner, NULL, &dacl, NULL, &descriptor);
		SECURITY_DESCRIPTOR_CONTROL control = 0;
		DWORD revision = 0;
		BOOL controlOK = descriptor != NULL && GetSecurityDescriptorControl(descriptor, &control, &revision);
		ownerOK = status == ERROR_SUCCESS && owner != NULL && identityReady &&
			MADWinOwnerIsAcceptable(owner, &identity);
		if (ownerOK && requirePrivate) {
			privateOK = controlOK && MADRecoveryWindowsDaclIsPrivate(owner, dacl, control, &identity);
		}
		if (!ownerOK || !requirePrivate || privateOK || !allowRepair || pass != 0) {
			if (descriptor != NULL) LocalFree(descriptor);
			break;
		}
		// Not private yet: apply the private protected DACL to the same handle.
		PSECURITY_DESCRIPTOR privateDescriptor = NULL;
		DWORD descriptorCode = 0;
		if (!MADWinMakePrivateSecurityDescriptor(&identity, YES, &privateDescriptor, &descriptorCode)) {
			if (descriptor != NULL) LocalFree(descriptor);
			if (identityReady) MADWinIdentityFree(&identity);
			CloseHandle(handle);
			if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
				@"The recovery directory access control could not be prepared.");
			return NO;
		}
		BOOL present = NO, defaulted = NO;
		PACL privateDACL = NULL;
		BOOL extracted = GetSecurityDescriptorDacl(privateDescriptor, &present, &privateDACL, &defaulted) &&
			present && privateDACL != NULL;
		DWORD setStatus = extracted ? SetSecurityInfo(handle, SE_FILE_OBJECT,
			DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION,
			NULL, NULL, privateDACL, NULL) : ERROR_INVALID_ACL;
		LocalFree(privateDescriptor);
		if (descriptor != NULL) LocalFree(descriptor);
		if (setStatus != ERROR_SUCCESS) {
			if (identityReady) MADWinIdentityFree(&identity);
			CloseHandle(handle);
			if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
				@"The recovery directory could not be made owner-private.");
			return NO;
		}
	}
	CloseHandle(handle);
	if (identityReady) MADWinIdentityFree(&identity);
	if (!ownerOK) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			@"The recovery directory is owned by another account; it was left unchanged.");
		return NO;
	}
	if (requirePrivate && !privateOK) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			@"The recovery directory is not owner-private; it was left unchanged.");
		return NO;
	}
	return YES;
}

static BOOL MADRecoveryWindowsEnsureDirectoryPrivate(NSString *path, NSError **error) {
	return MADRecoveryWindowsCheckDirectory(path, YES, YES, error);
}
#endif

static BOOL MADRecoveryDirectoryHasManagedArtifacts(NSString *directoryPath) {
	NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:directoryPath error:NULL];
	if (names == nil) return NO;
	for (NSString *name in names) {
		if ([name isEqualToString:@"session.json"] || [name isEqualToString:@"owner.json"] ||
			[name isEqualToString:@".owner.lock"] || [name isEqualToString:@".discard"]) return YES;
		if ([name hasPrefix:@"checkpoint-"] &&
			([name.pathExtension isEqualToString:@"mad"] || [name.pathExtension isEqualToString:@"revision"])) return YES;
		if ([name hasPrefix:@".checkpoint-"] && [name.pathExtension isEqualToString:@"mad"]) return YES;
	}
	return NO;
}

#if !defined(_WIN32)
static BOOL MADRecoveryPOSIXPathMatchesFD(NSString *path, const struct stat *fdInfo) {
	struct stat pathInfo;
	if (lstat(path.fileSystemRepresentation, &pathInfo) != 0) return NO;
	return pathInfo.st_dev == fdInfo->st_dev && pathInfo.st_ino == fdInfo->st_ino;
}

/// Opens `path` with O_NOFOLLOW, verifies it is a real directory owned by the
/// effective user on the same object as the pathname, and optionally tightens
/// that opened descriptor to 0700.  Permission changes happen only through
/// fchmod on this verified descriptor and only when `tighten` is YES.
static BOOL MADRecoveryPOSIXSecureDirectory(NSString *path, BOOL tighten, NSError **error) {
	const char *fsPath = path.fileSystemRepresentation;
	if (fsPath == NULL) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			@"The recovery directory path is empty.");
		return NO;
	}
	int descriptor = -1;
	do {
		descriptor = open(fsPath, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
	} while (descriptor < 0 && errno == EINTR);
	if (descriptor < 0) {
		int code = errno;
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			code == ENOENT ? @"The recovery directory does not exist."
			: @"The recovery directory is not a real directory owned by the current user.");
		return NO;
	}
	struct stat info;
	if (fstat(descriptor, &info) != 0 || !S_ISDIR(info.st_mode) || info.st_uid != geteuid() ||
		!MADRecoveryPOSIXPathMatchesFD(path, &info)) {
		close(descriptor);
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			@"The recovery directory is not a real directory owned by the current user.");
		return NO;
	}
	if (tighten && (info.st_mode & 0777) != 0700) {
		if (fchmod(descriptor, 0700) != 0 || fstat(descriptor, &info) != 0 ||
			!S_ISDIR(info.st_mode) || info.st_uid != geteuid() ||
			(info.st_mode & 0777) != 0700 ||
			!MADRecoveryPOSIXPathMatchesFD(path, &info)) {
			close(descriptor);
			if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
				@"The recovery directory could not be made owner-private.");
			return NO;
		}
	}
	close(descriptor);
	return YES;
}

/// Creates the missing recovery directory chain with 0700 from creation.  A
/// concurrently created component (EEXIST) is validated as a real current-user
/// directory but is never chmod'ed here; only the final recovery boundary is
/// tightened by MADRecoveryPOSIXSecureDirectory.
static BOOL MADRecoveryPOSIXCreateDirectoryChain(NSString *path, NSError **error) {
	NSMutableArray<NSString *> *missing = [NSMutableArray array];
	NSString *cursor = path;
	while (cursor.length > 1) {
		struct stat probe;
		if (lstat(cursor.fileSystemRepresentation, &probe) == 0) break;
		if (errno != ENOENT) {
			if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
				@"The recovery directory could not be inspected.");
			return NO;
		}
		[missing insertObject:cursor atIndex:0];
		NSString *parent = cursor.stringByDeletingLastPathComponent;
		if (parent.length == 0 || [parent isEqualToString:cursor]) break;
		cursor = parent;
	}
	for (NSString *component in missing) {
		if (mkdir(component.fileSystemRepresentation, 0700) == 0) {
			// We created this component; verify and establish 0700 through its
			// opened descriptor (never a pathname chmod after an EEXIST race).
			if (!MADRecoveryPOSIXSecureDirectory(component, YES, error)) return NO;
			continue;
		}
		if (errno != EEXIST) {
			if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
				@"The recovery directory could not be created.");
			return NO;
		}
		// A concurrent creator won this component.  Validate the real
		// current-user directory without modifying its permissions; the final
		// recovery root is validated and tightened below on its own descriptor.
		if (!MADRecoveryPOSIXSecureDirectory(component, NO, error)) return NO;
	}
	(void)path;
	return YES;
}
#endif

+ (instancetype)defaultStore {
	// Tests, the serve process and embedders may isolate recovery storage.  The
	// override is a directory the caller owns; it never changes what a document
	// or credential provider treats as the user's storage.
	NSString *override = MADRecoveryEnvironment(@"MAD_RECOVERY_DIR");
	if (override.length > 0) {
		return [[self alloc] initWithDirectory: [NSURL fileURLWithPath: override isDirectory: YES]];
	}
#if defined(_WIN32)
	// The Known Folder is authoritative for new sessions; if a prior session
	// tree exists only at the legacy %LOCALAPPDATA% spelling (a redirected or
	// environment-only profile), keep discovering it rather than stranding it.
	NSString *known = nil;
	wchar_t *widePath = MADWinCopyLocalAppDataPath();
	if (widePath != NULL) {
		known = [[NSString alloc] initWithCharacters:widePath length:wcslen(widePath)];
		free(widePath);
	}
	NSString *legacy = MADRecoveryEnvironment(@"LOCALAPPDATA");
	if (legacy.length > 0 && !MADRecoveryAbsolutePath(legacy)) legacy = nil;
	NSURL *knownDirectory = known.length > 0
		? [[NSURL fileURLWithPath: known isDirectory: YES] URLByAppendingPathComponent: @"MAD Designer/Recovery" isDirectory: YES]
		: nil;
	NSURL *legacyDirectory = legacy.length > 0
		? [[NSURL fileURLWithPath: legacy isDirectory: YES] URLByAppendingPathComponent: @"MAD Designer/Recovery" isDirectory: YES]
		: nil;
	BOOL knownExists = knownDirectory != nil &&
		[[NSFileManager defaultManager] fileExistsAtPath:knownDirectory.path];
	BOOL legacyExists = legacyDirectory != nil &&
		[[NSFileManager defaultManager] fileExistsAtPath:legacyDirectory.path];
	if (!knownExists && legacyExists) return [[self alloc] initWithDirectory: legacyDirectory];
	if (knownDirectory != nil) return [[self alloc] initWithDirectory: knownDirectory];
	if (legacyDirectory != nil) return [[self alloc] initWithDirectory: legacyDirectory];
	return [[self alloc] initWithDirectory:
		[[NSURL fileURLWithPath: NSHomeDirectory() isDirectory: YES] URLByAppendingPathComponent: @"MAD Designer/Recovery" isDirectory: YES]];
#elif defined(__linux__)
	// XDG_STATE_HOME must be absolute; a relative value is ignored and the
	// standard per-user fallback is used.
	NSString *base = MADRecoveryEnvironment(@"XDG_STATE_HOME");
	if (base.length == 0 || !MADRecoveryAbsolutePath(base)) {
		// GNUstep's NSHomeDirectory() uses the account database rather than
		// HOME; honour an absolute HOME first so isolated automation reaches
		// the standard per-user state fallback inside its own namespace.
		NSString *home = MADRecoveryEnvironment(@"HOME");
		if (home.length == 0 || !MADRecoveryAbsolutePath(home)) home = NSHomeDirectory();
		base = [home stringByAppendingPathComponent: @".local/state"];
	}
	return [[self alloc] initWithDirectory:
		[[NSURL fileURLWithPath: base] URLByAppendingPathComponent: @"mad/recovery"]];
#else
	NSArray<NSString *> *paths = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
																	 NSUserDomainMask, YES);
	NSString *base = paths.firstObject ?: NSHomeDirectory();
	return [[self alloc] initWithDirectory:
		[[NSURL fileURLWithPath: base] URLByAppendingPathComponent: @"MAD Designer/Recovery"]];
#endif
}

- (instancetype)initWithDirectory:(NSURL *)directory {
	if (self = [super init]) {
		_directory = [directory copy];
		_retainedCheckpoints = 2;
		_byteBudget = 64ULL * 1024ULL * 1024ULL;
	}
	return self;
}

- (BOOL)hardenManagedSessionChildrenOfURL:(NSURL *)url error:(NSError **)error {
	// Only direct children that are recognizably MAD recovery sessions are
	// candidates: valid UUID directory name with MAD recovery artifacts.  The
	// caller-provided recovery root may contain unrelated sibling or nested
	// directories; those are never chmod'ed or hardened recursively.
	NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:url.path error:NULL];
	for (NSString *name in names) {
		if ([[NSUUID alloc] initWithUUIDString:name] == nil) continue;
		NSString *childPath = [url.path stringByAppendingPathComponent:name];
		if (!MADRecoveryDirectoryHasManagedArtifacts(childPath)) continue;
		if (![self ensureDirectory:[NSURL fileURLWithPath:childPath isDirectory:YES] error:error]) return NO;
	}
	return YES;
}

/// Prepares one recovery directory owner-privately without stranding prior
/// sessions: an existing directory is validated (current-user owner, real
/// directory, no link/reparse point, only trusted principals) and, on POSIX,
/// tightened to 0700.  A missing directory is created privately from the
/// start.  Existing session files are never moved or removed here.
- (BOOL)ensureDirectory:(NSURL *)url error:(NSError **)error {
	NSString *path = url.path;
	if (path.length == 0) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			@"The recovery directory path is empty.");
		return NO;
	}
	// Every session directory is a direct child of the store's recovery root.
	// Revalidate the root first so a root replaced by a symbolic link, reparse
	// point or foreign directory after the session began cannot redirect session
	// directory creation or hardening into another tree.
	if (![path isEqualToString:self.directory.path] &&
		![self ensureDirectory:self.directory error:error]) {
		return NO;
	}
#if defined(_WIN32)
	wchar_t *wideTarget = MADWinWidePath(path);
	if (wideTarget == NULL) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			@"The recovery directory path cannot be represented.");
		return NO;
	}
	DWORD targetAttributes = GetFileAttributesW(wideTarget);
	DWORD missingCode = targetAttributes == INVALID_FILE_ATTRIBUTES ? GetLastError() : 0;
	free(wideTarget);
	if (targetAttributes == INVALID_FILE_ATTRIBUTES) {
		if (missingCode != ERROR_FILE_NOT_FOUND && missingCode != ERROR_PATH_NOT_FOUND) {
			if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
				@"The recovery directory could not be inspected.");
			return NO;
		}
		// Create only the missing chain, each level privately; existing
		// ancestors (for example the user's AppData) are never retightened.
		NSMutableArray<NSString *> *missing = [NSMutableArray array];
		NSString *cursor = path;
		while (cursor.length > 1) {
			wchar_t *wideCursor = MADWinWidePath(cursor);
			DWORD attributes = wideCursor != NULL ? GetFileAttributesW(wideCursor) : INVALID_FILE_ATTRIBUTES;
			free(wideCursor);
			if (attributes != INVALID_FILE_ATTRIBUTES) break;
			[missing insertObject:cursor atIndex:0];
			NSString *parent = cursor.stringByDeletingLastPathComponent;
			if (parent.length == 0 || [parent isEqualToString:cursor]) break;
			cursor = parent;
		}
		MADWinIdentity identity;
		if (!MADWinIdentityInit(&identity)) {
			if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
				@"The current Windows user identity could not be read for recovery storage.");
			return NO;
		}
		for (NSString *component in missing) {
			wchar_t *wide = MADWinWidePath(component);
			PSECURITY_DESCRIPTOR descriptor = NULL;
			SECURITY_ATTRIBUTES security;
			security.nLength = sizeof(SECURITY_ATTRIBUTES);
			security.lpSecurityDescriptor = NULL;
			security.bInheritHandle = FALSE;
			BOOL ready = wide != NULL && MADWinMakePrivateSecurityDescriptor(&identity, YES, &descriptor, NULL);
			BOOL created = NO;
			if (ready) {
				security.lpSecurityDescriptor = descriptor;
				created = CreateDirectoryW(wide, &security) != 0;
			}
			DWORD code = created ? 0 : GetLastError();
			if (descriptor != NULL) LocalFree(descriptor);
			free(wide);
			if (created) {
				// Verify the object we created is the private directory; if it
				// was replaced before validation, fail without repairing it.
				if (!MADRecoveryWindowsCheckDirectory(component, YES, NO, error)) {
					MADWinIdentityFree(&identity);
					return NO;
				}
			} else if (code == ERROR_ALREADY_EXISTS) {
				// A concurrent creator won this component.  Validate the real
				// directory/owner without changing its permissions; only the
				// final recovery boundary is hardened.
				if (!MADRecoveryWindowsCheckDirectory(component, NO, NO, error)) {
					MADWinIdentityFree(&identity);
					return NO;
				}
			} else {
				MADWinIdentityFree(&identity);
				if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
					[NSString stringWithFormat:@"The recovery directory could not be created (Windows error %lu).",
						(unsigned long)code]);
				return NO;
			}
		}
		MADWinIdentityFree(&identity);
	}
	if (!MADRecoveryWindowsEnsureDirectoryPrivate(path, error)) return NO;
	return YES;
#else
	struct stat probe;
	if (lstat(path.fileSystemRepresentation, &probe) != 0) {
		if (errno != ENOENT) {
			if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
				@"The recovery directory could not be inspected.");
			return NO;
		}
		if (!MADRecoveryPOSIXCreateDirectoryChain(path, error)) return NO;
	}
	return MADRecoveryPOSIXSecureDirectory(path, YES, error);
#endif
}

- (NSURL *)sessionURL:(NSString *)sessionID {
	return [self.directory URLByAppendingPathComponent: sessionID isDirectory: YES];
}

- (NSURL *)metadataURLForSession:(NSString *)sessionID {
	return [[self sessionURL: sessionID] URLByAppendingPathComponent: @"session.json"];
}

- (NSURL *)leaseURLForSession:(NSString *)sessionID {
	return [[self sessionURL: sessionID] URLByAppendingPathComponent: @"owner.json"];
}

- (BOOL)writeLeaseForSession:(MADRecoverySession *)session error:(NSError **)error {
	NSDictionary *lease = @{
		@"version": @1,
		@"pid": @(MADRecoveryProcessIdentifier()),
		@"host": MADRecoveryHostName() ?: @"",
		@"owner": session.ownerToken ?: @"",
		@"updatedAt": MADRecoveryISO([NSDate date]),
	};
	NSError *jsonError = nil;
	NSData *data = MADRecoveryJSON(lease, &jsonError);
	if (data == nil || !MADRecoveryWriteAtomic(data, [self leaseURLForSession: session.sessionID], &jsonError)) {
		if (error) *error = jsonError ?: MADRecoveryError(MADDocumentRecoveryErrorLeaseFailed,
			@"The session owner lease could not be written.");
		return NO;
	}
	return YES;
}

- (BOOL)writeMetadataForSession:(MADRecoverySession *)session error:(NSError **)error {
	NSMutableDictionary *metadata = [@{
		@"version": @1,
		@"sessionId": session.sessionID,
		@"name": session.displayName ?: @"Untitled",
		@"revision": @(session.revision),
		@"sequence": @(session.sequence),
		@"dirty": @(session.dirty),
		@"updatedAt": MADRecoveryISO(session.updatedAt ?: [NSDate date]),
		@"byteCount": @(session.byteCount),
		@"untitled": @(session.sourceURL == nil),
	} mutableCopy];
	if (session.sourceURL != nil) metadata[@"sourcePath"] = session.sourceURL.path;
	if (session.baseDigest.length > 0) metadata[@"baseDigest"] = session.baseDigest;
	if (session.recoveredFromSessionID.length > 0) metadata[@"recoveredFrom"] = session.recoveredFromSessionID;
	if (session.checkpointURL != nil) metadata[@"checkpoint"] = session.checkpointURL.lastPathComponent;
	NSError *jsonError = nil;
	NSData *data = MADRecoveryJSON(metadata, &jsonError);
	if (data == nil || !MADRecoveryWriteAtomic(data, [self metadataURLForSession: session.sessionID], &jsonError)) {
		if (error) *error = jsonError ?: MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			@"The recovery metadata could not be written.");
		return NO;
	}
	return YES;
}

- (MADRecoverySession *)beginSessionForDocumentURL:(NSURL *)sourceURL
											   name:(NSString *)name
										 baseDigest:(NSString *)baseDigest
											  error:(NSError **)error {
	NSString *sessionID = [[NSUUID UUID] UUIDString];
	NSURL *directory = [self sessionURL: sessionID];
	if (![self ensureDirectory: self.directory error: error] ||
		![self hardenManagedSessionChildrenOfURL: self.directory error: error] ||
		![self ensureDirectory: directory error: error]) {
		return nil;
	}
	MADRecoverySession *session = [[MADRecoverySession alloc] init];
	session.sessionID = sessionID;
	session.displayName = name.length > 0 ? name : @"Untitled";
	session.sourceURL = sourceURL;
	session.baseDigest = baseDigest;
	session.updatedAt = [NSDate date];
	session.dirty = NO;
	session.revision = 0;
	session.sequence = 0;
	session.ownerToken = [[NSUUID UUID] UUIDString];
	session.live = YES;
	session.directory = directory;
	if (![self writeLeaseForSession: session error: error] ||
		![self writeMetadataForSession: session error: error]) {
		[[NSFileManager defaultManager] removeItemAtURL: directory error: NULL];
		return nil;
	}
	return session;
}

- (BOOL)checkpointDocument:(id<MADRecoveryWritableDocument>)document
				   session:(MADRecoverySession *)session
				  revision:(NSInteger)revision
					 dirty:(BOOL)dirty
					 error:(NSError **)error {
	if (document == nil || session == nil || session.sessionID.length == 0) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorInvalidSession, @"No session is open.");
		return NO;
	}
	NSURL *directory = [self sessionURL: session.sessionID];
	if (![self ensureDirectory: directory error: error]) return NO;
	int lock = MADRecoveryOpenSessionLock(directory);
	if (!MADRecoveryLockSession(lock)) {
		MADRecoveryCloseSessionLock(lock);
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorLeaseFailed,
			@"The recovery session lock could not be acquired.");
		return NO;
	}
	if (![self ensureSessionDirectory: directory isOwnedWithSession: session error: error]) {
		MADRecoveryUnlockSession(lock);
		MADRecoveryCloseSessionLock(lock);
		return NO;
	}
	// The filename order is durable and store-allocated: it never derives from
	// the caller's process-local edit revision, so a recovered context starting
	// below its predecessor's revisions cannot collide with or sort beneath it.
	NSUInteger sequence = [self nextSequenceForDirectory: directory session: session];
	NSString *name = [NSString stringWithFormat: @"checkpoint-%lu.mad", (unsigned long)sequence];
	NSURL *destination = [directory URLByAppendingPathComponent: name];
	// Use the same short unique token as the atomic sidecar writer: the
	// session lock already serializes durable writes, and a full UUID here
	// pushed deep Unicode recovery roots past Windows MAX_PATH.
	NSString *temporaryToken = [[[NSUUID UUID] UUIDString] substringToIndex: 8];
	NSURL *temporary = [directory URLByAppendingPathComponent:
		[NSString stringWithFormat: @".checkpoint-%@.mad", temporaryToken]];
	NSError *writeError = nil;
	if (![document writeCheckpointToURL: temporary error: &writeError]) {
		[[NSFileManager defaultManager] removeItemAtURL: temporary error: NULL];
		MADRecoveryUnlockSession(lock);
		MADRecoveryCloseSessionLock(lock);
		if (error) *error = writeError ?: MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			@"The working document could not be checkpointed.");
		return NO;
	}
	if ([document respondsToSelector: @selector(validateCheckpointAtURL:error:)]) {
		NSError *validationError = nil;
		if (![document validateCheckpointAtURL: temporary error: &validationError]) {
			[[NSFileManager defaultManager] removeItemAtURL: temporary error: NULL];
			MADRecoveryUnlockSession(lock);
			MADRecoveryCloseSessionLock(lock);
			if (error) *error = validationError ?: MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
				@"The checkpoint is not a reopenable MAD archive.");
			return NO;
		}
	}
	NSData *bytes = [NSData dataWithContentsOfURL: temporary options: 0 error: NULL];
	[[NSFileManager defaultManager] removeItemAtURL: temporary error: NULL];
	if (bytes.length == 0) {
		MADRecoveryUnlockSession(lock);
		MADRecoveryCloseSessionLock(lock);
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			@"The checkpoint bytes could not be read back.");
		return NO;
	}
	// The sidecar records what the caller's revision meant for this durable
	// sequence.  It is written first so a checkpoint never exists without the
	// revision that produced it; a failed checkpoint removes it again.
	if (!MADRecoveryWriteRevision(revision, directory, sequence)) {
		MADRecoveryUnlockSession(lock);
		MADRecoveryCloseSessionLock(lock);
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			@"The checkpoint revision could not be recorded.");
		return NO;
	}
	if (!MADRecoveryWriteAtomic(bytes, destination, &writeError)) {
		[[NSFileManager defaultManager] removeItemAtURL: MADRecoveryRevisionURL(directory, sequence) error: NULL];
		MADRecoveryUnlockSession(lock);
		MADRecoveryCloseSessionLock(lock);
		if (error) *error = writeError;
		return NO;
	}
	session.revision = revision;
	session.sequence = sequence;
	session.dirty = dirty;
	session.updatedAt = [NSDate date];
	session.byteCount = bytes.length;
	session.checkpointURL = destination;
	// The checkpoint is committed.  A metadata failure does not discard that
	// work: the listing reconstructs a session from the validated checkpoint.
	BOOL metadata = [self writeMetadataForSession: session error: error];
	BOOL lease = [self writeLeaseForSession: session error: NULL];
	[self pruneSessionDirectory: directory];
	MADRecoveryUnlockSession(lock);
	MADRecoveryCloseSessionLock(lock);
	if (!metadata) return NO;
	if (!lease) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorLeaseFailed,
			@"The checkpoint was written, but its owner lease could not be renewed.");
		return NO;
	}
	return YES;
}

- (nullable NSDictionary *)leaseAtDirectory:(NSURL *)directory {
	NSData *data = [NSData dataWithContentsOfURL:
		[directory URLByAppendingPathComponent: @"owner.json"] options: 0 error: NULL];
	if (data == nil) return nil;
	id object = [NSJSONSerialization JSONObjectWithData: data options: 0 error: NULL];
	return [object isKindOfClass: [NSDictionary class]] ? object : nil;
}

- (BOOL)ensureSessionDirectory:(NSURL *)directory isOwnedWithSession:(MADRecoverySession *)session
						 error:(NSError **)error {
	if (![self ensureDirectory:self.directory error:error]) return NO;
	if (MADRecoverySessionIsTombstoned(directory)) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorConflict,
			@"The recovery session is being discarded.");
		return NO;
	}
	NSDictionary *lease = [self leaseAtDirectory: directory];
	if (MADRecoveryLeaseIsLive(lease) && !MADRecoveryLeaseIsOwnedBySession(lease, session)) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorConflict,
			@"The recovery session is in use by another handle or process.");
		return NO;
	}
	// Taking over an abandoned session writes our lease before any checkpoint
	// bytes, so a second client that locks after us sees a live owner and stops.
	if (![self writeLeaseForSession: session error: error]) return NO;
	session.live = YES;
	return YES;
}

- (nullable NSURL *)newestValidCheckpointAtDirectory:(NSURL *)directory sequence:(NSUInteger *)sequence {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSArray<NSString *> *names = [manager contentsOfDirectoryAtPath: directory.path error: NULL] ?: @[];
	NSMutableArray<NSString *> *checkpoints = [NSMutableArray array];
	for (NSString *name in names) {
		if (![name hasPrefix: @"checkpoint-"] || ![name.pathExtension isEqualToString: @"mad"]) continue;
		[checkpoints addObject: name];
	}
	[checkpoints sortUsingComparator: ^NSComparisonResult(NSString *a, NSString *b) {
		NSUInteger left = MADRecoverySequenceFromName(a);
		NSUInteger right = MADRecoverySequenceFromName(b);
		if (left != right) return left > right ? NSOrderedAscending : NSOrderedDescending;
		return [b compare: a];
	}];
	for (NSString *name in checkpoints) {
		NSURL *url = [directory URLByAppendingPathComponent: name];
		MADHeadlessDocument *probe = nil;
		@try {
			probe = [MADHeadlessDocument documentWithContentsOfURL: url error: NULL];
		} @catch (__unused NSException *exception) {
			// A truncated or corrupt archive is not recoverable; the previous
			// complete checkpoint is.
			probe = nil;
		}
		if (probe == nil) continue;
		if (sequence != NULL) *sequence = MADRecoverySequenceFromName(name);
		return url;
	}
	return nil;
}

- (NSUInteger)nextSequenceForDirectory:(NSURL *)directory session:(MADRecoverySession *)session {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSArray<NSString *> *names = [manager contentsOfDirectoryAtPath: directory.path error: NULL] ?: @[];
	NSUInteger maximum = session.sequence;
	for (NSString *name in names) {
		if (![name hasPrefix: @"checkpoint-"] || ![name.pathExtension isEqualToString: @"mad"]) continue;
		maximum = MAX(maximum, MADRecoverySequenceFromName(name));
	}
	return maximum + 1;
}

- (BOOL)markSessionDiscarded:(NSURL *)directory {
	// The tombstone is written under the session lock.  A claimant that locks
	// after this point sees it and refuses; the directory removal may then
	// proceed without a window in which the session is both claimable and gone.
	return MADRecoveryWriteTombstone(directory);
}

- (void)releaseLeaseAtDirectory:(NSURL *)directory {
	// A failed recovery must not leave an abandoned source owned by a handle
	// token the caller never received.  The checkpoint bytes are untouched.
	[[NSFileManager defaultManager] removeItemAtURL:
		[directory URLByAppendingPathComponent: @"owner.json"] error: NULL];
}

- (MADRecoverySession *)claimSessionWithIdentifier:(NSString *)sessionID error:(NSError **)error {
	return [self claimSessionWithIdentifier: sessionID ownerToken: nil error: error];
}

- (MADRecoverySession *)claimSessionWithIdentifier:(NSString *)sessionID
										ownerToken:(NSString *)ownerToken
											 error:(NSError **)error {
	if (sessionID.length == 0 || [[NSUUID alloc] initWithUUIDString: sessionID] == nil) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorInvalidSession, @"No valid recovery session was named.");
		return nil;
	}
	NSURL *directory = [self sessionURL: sessionID];
	if (![[NSFileManager defaultManager] fileExistsAtPath: directory.path]) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorInvalidSession, @"No such recovery session.");
		return nil;
	}
	int lock = MADRecoveryOpenSessionLock(directory);
	if (!MADRecoveryLockSession(lock)) {
		MADRecoveryCloseSessionLock(lock);
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorLeaseFailed, @"The recovery session lock could not be acquired.");
		return nil;
	}
	if (MADRecoverySessionIsTombstoned(directory)) {
		MADRecoveryUnlockSession(lock);
		MADRecoveryCloseSessionLock(lock);
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorConflict, @"The recovery session is being discarded.");
		return nil;
	}
	MADRecoverySession *session = [self sessionWithMetadataAtURL:
		[directory URLByAppendingPathComponent: @"session.json"] directory: directory];
	if (session == nil) {
		MADRecoveryUnlockSession(lock);
		MADRecoveryCloseSessionLock(lock);
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorReadFailed, @"The recovery session has no readable checkpoint.");
		return nil;
	}
	NSDictionary *lease = [self leaseAtDirectory: directory];
	BOOL live = MADRecoveryLeaseIsLive(lease);
	NSString *leaseToken = MADRecoveryLeaseOwnerToken(lease);
	if (live) {
		BOOL sameHandle = ownerToken.length > 0 && [leaseToken isEqualToString: ownerToken];
		BOOL legacySameProcess = leaseToken.length == 0 && ownerToken.length == 0 &&
			[lease[@"host"] isEqual: MADRecoveryHostName()] &&
			[lease[@"pid"] longLongValue] == MADRecoveryProcessIdentifier();
		if (!sameHandle && !legacySameProcess) {
			MADRecoveryUnlockSession(lock);
			MADRecoveryCloseSessionLock(lock);
			if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorConflict,
				@"The recovery session is owned by another live handle.");
			return nil;
		}
		session.ownerToken = leaseToken.length > 0 ? leaseToken
			: (ownerToken.length > 0 ? ownerToken : [[NSUUID UUID] UUIDString]);
	} else {
		session.ownerToken = ownerToken.length > 0 ? ownerToken : [[NSUUID UUID] UUIDString];
	}
	if (![self writeLeaseForSession: session error: error]) {
		MADRecoveryUnlockSession(lock);
		MADRecoveryCloseSessionLock(lock);
		return nil;
	}
	session.live = YES;
	MADRecoveryUnlockSession(lock);
	MADRecoveryCloseSessionLock(lock);
	return session;
}

- (MADRecoverySession *)beginRecoveredSessionFromSession:(MADRecoverySession *)session
												   name:(NSString *)name
												  error:(NSError **)error {
	if (session == nil || session.sessionID.length == 0) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorInvalidSession, @"No recovery session was supplied.");
		return nil;
	}
	BOOL claimedForRecovery = session.ownerToken.length == 0;
	MADRecoverySession *claimed = session;
	if (claimed.ownerToken.length == 0) {
		claimed = [self claimSessionWithIdentifier: session.sessionID error: error];
		if (claimed == nil) return nil;
	}
	NSURL *oldDirectory = [self sessionURL: claimed.sessionID];
	int lock = MADRecoveryOpenSessionLock(oldDirectory);
	if (!MADRecoveryLockSession(lock)) {
		MADRecoveryCloseSessionLock(lock);
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorLeaseFailed, @"The recovery session lock could not be acquired.");
		return nil;
	}
	if (MADRecoverySessionIsTombstoned(oldDirectory) ||
		![self ensureSessionDirectory: oldDirectory isOwnedWithSession: claimed error: error]) {
		MADRecoveryUnlockSession(lock);
		MADRecoveryCloseSessionLock(lock);
		return nil;
	}
	NSUInteger oldSequence = 0;
	NSURL *oldCheckpoint = [self newestValidCheckpointAtDirectory: oldDirectory sequence: &oldSequence];
	if (oldCheckpoint == nil) {
		if (claimedForRecovery) [self releaseLeaseAtDirectory: oldDirectory];
		MADRecoveryUnlockSession(lock);
		MADRecoveryCloseSessionLock(lock);
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorReadFailed,
			@"The recovery session has no valid checkpoint to seed the working session.");
		return nil;
	}
	NSData *seedBytes = [NSData dataWithContentsOfURL: oldCheckpoint options: 0 error: NULL];
	if (seedBytes.length == 0) {
		if (claimedForRecovery) [self releaseLeaseAtDirectory: oldDirectory];
		MADRecoveryUnlockSession(lock);
		MADRecoveryCloseSessionLock(lock);
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorReadFailed,
			@"The recovery checkpoint could not be read.");
		return nil;
	}
	MADHeadlessDocument *probe = nil;
	@try {
		probe = [MADHeadlessDocument documentWithContentsOfURL: oldCheckpoint error: NULL];
	} @catch (__unused NSException *exception) {
		probe = nil;
	}
	if (probe == nil) {
		if (claimedForRecovery) [self releaseLeaseAtDirectory: oldDirectory];
		MADRecoveryUnlockSession(lock);
		MADRecoveryCloseSessionLock(lock);
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorReadFailed,
			@"The recovery checkpoint is not a reopenable MAD archive.");
		return nil;
	}

	// A separate working session: new identity, token and sequence, seeded with
	// the validated old bytes.  The old session stays intact until the seed and
	// its metadata are durable.
	MADRecoverySession *working = [self beginSessionForDocumentURL: claimed.sourceURL
															 name: name.length > 0 ? name : claimed.displayName
													   baseDigest: claimed.baseDigest
															error: error];
	if (working == nil) {
		if (claimedForRecovery) [self releaseLeaseAtDirectory: oldDirectory];
		MADRecoveryUnlockSession(lock);
		MADRecoveryCloseSessionLock(lock);
		return nil;
	}
	working.recoveredFromSessionID = claimed.sessionID;
	working.revision = claimed.revision;
	working.sequence = 1;
	working.dirty = YES;
	NSURL *workingDirectory = [self sessionURL: working.sessionID];
	NSURL *seedURL = [workingDirectory URLByAppendingPathComponent: @"checkpoint-1.mad"];
	working.checkpointURL = seedURL;
	working.byteCount = seedBytes.length;
	working.updatedAt = [NSDate date];
	NSError *writeError = nil;
	// The metadata that names the replacement is durable before its checkpoint
	// exists.  A crash between the two then leaves the old session as the only
	// offered recovery; a crash after the seed leaves only the replacement.
	BOOL seeded = [self writeMetadataForSession: working error: &writeError] &&
		[self writeLeaseForSession: working error: &writeError];
	if (seeded) {
		seeded = MADRecoveryWriteRevision(working.revision, workingDirectory, 1);
	}
	if (seeded) {
		seeded = MADRecoveryWriteAtomic(seedBytes, seedURL, &writeError);
	}
	if (seeded) {
		NSData *readBack = [NSData dataWithContentsOfURL: seedURL options: 0 error: NULL];
		seeded = readBack.length == seedBytes.length && [readBack isEqualToData: seedBytes];
		if (!seeded) {
			writeError = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
				@"The recovered working checkpoint did not read back intact.");
		}
	}
	if (!seeded) {
		[[NSFileManager defaultManager] removeItemAtURL: workingDirectory error: NULL];
		if (claimedForRecovery) [self releaseLeaseAtDirectory: oldDirectory];
		MADRecoveryUnlockSession(lock);
		MADRecoveryCloseSessionLock(lock);
		if (error) *error = writeError ?: MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			@"The recovered working session could not be seeded.");
		return nil;
	}
	// The replacement is durable.  Hide the old session atomically and remove
	// it after releasing the lock (Windows cannot delete an open lock file).
	BOOL tombstoned = [self markSessionDiscarded: oldDirectory];
	MADRecoveryUnlockSession(lock);
	MADRecoveryCloseSessionLock(lock);
	if (tombstoned) {
		// Remove the old files before the marker so a held checkpoint cannot be
		// offered again after a partial Windows removal.
		if (MADRecoveryRemoveSessionContents(oldDirectory)) {
			[[NSFileManager defaultManager] removeItemAtURL: MADRecoveryTombstoneURL(oldDirectory) error: NULL];
			if (![[NSFileManager defaultManager] removeItemAtURL: oldDirectory error: NULL]) {
				MADRecoveryRemoveEmptyDirectory(oldDirectory);
			}
		}
	}
	// Even if the old directory could not be tombstoned, the working session's
	// metadata names it as recoveredFrom, so the listing offers only the new one.
	return working;
}

- (void)pruneSessionDirectory:(NSURL *)directory {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSArray<NSString *> *names = [manager contentsOfDirectoryAtPath: directory.path error: NULL] ?: @[];
	NSMutableArray<NSURL *> *checkpoints = [NSMutableArray array];
	for (NSString *name in names) {
		if (![name hasPrefix: @"checkpoint-"] || ![name.pathExtension isEqualToString: @"mad"]) continue;
		[checkpoints addObject: [directory URLByAppendingPathComponent: name]];
	}
	[checkpoints sortUsingComparator: ^NSComparisonResult(NSURL *a, NSURL *b) {
		NSUInteger left = MADRecoverySequenceFromName(a.lastPathComponent);
		NSUInteger right = MADRecoverySequenceFromName(b.lastPathComponent);
		if (left != right) return left > right ? NSOrderedAscending : NSOrderedDescending;
		return [b.lastPathComponent compare: a.lastPathComponent];
	}];
	// A corrupt newest file must not consume the retained-valid slots.  Keep the
	// newest valid checkpoint always, then at most one more valid one; a corrupt
	// file is removed only when at least one valid checkpoint remains.
	NSMutableArray<NSNumber *> *valid = [NSMutableArray arrayWithCapacity: checkpoints.count];
	BOOL anyValid = NO;
	for (NSURL *checkpoint in checkpoints) {
		MADHeadlessDocument *probe = nil;
		@try {
			probe = [MADHeadlessDocument documentWithContentsOfURL: checkpoint error: NULL];
		} @catch (__unused NSException *exception) {
			probe = nil;
		}
		[valid addObject: @(probe != nil)];
		if (probe != nil) anyValid = YES;
	}
	NSUInteger keep = MAX((NSUInteger)1, self.retainedCheckpoints);
	NSUInteger keptValid = 0;
	unsigned long long total = 0;
	for (NSUInteger i = 0; i < checkpoints.count; i++) {
		BOOL isValid = valid[i].boolValue;
		NSDictionary *attributes = [manager attributesOfItemAtPath: checkpoints[i].path error: NULL];
		unsigned long long bytes = [attributes[NSFileSize] unsignedLongLongValue];
		if (!isValid) {
			if (anyValid) {
				NSUInteger sequence = MADRecoverySequenceFromName(checkpoints[i].lastPathComponent);
				[manager removeItemAtURL: MADRecoveryRevisionURL(directory, sequence) error: NULL];
				[manager removeItemAtURL: checkpoints[i] error: NULL];
			}
			continue;
		}
		BOOL overCount = keptValid >= keep;
		BOOL overBudget = total + bytes > self.byteBudget && total > 0;
		if ((overCount || overBudget) && keptValid >= 1) {
			NSUInteger sequence = MADRecoverySequenceFromName(checkpoints[i].lastPathComponent);
			[manager removeItemAtURL: MADRecoveryRevisionURL(directory, sequence) error: NULL];
			[manager removeItemAtURL: checkpoints[i] error: NULL];
			continue;
		}
		keptValid++;
		total += bytes;
	}
}

- (BOOL)touchSession:(MADRecoverySession *)session error:(NSError **)error {
	if (session == nil || session.sessionID.length == 0) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorInvalidSession, @"No session is open.");
		return NO;
	}
	NSURL *directory = [self sessionURL: session.sessionID];
	if (![self ensureDirectory: directory error: error]) return NO;
	int lock = MADRecoveryOpenSessionLock(directory);
	if (!MADRecoveryLockSession(lock)) {
		MADRecoveryCloseSessionLock(lock);
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorLeaseFailed, @"The recovery session lock could not be acquired.");
		return NO;
	}
	session.updatedAt = [NSDate date];
	BOOL ok = [self ensureSessionDirectory: directory isOwnedWithSession: session error: error] &&
		[self writeMetadataForSession: session error: error];
	MADRecoveryUnlockSession(lock);
	MADRecoveryCloseSessionLock(lock);
	return ok;
}

- (MADRecoverySession *)sessionWithMetadataAtURL:(NSURL *)metadataURL directory:(NSURL *)directory {
	// The directory name is the identity a discard removes.  Metadata may be
	// missing or damaged after a crash; it is evidence, not the thing recovered.
	NSString *directoryName = directory.lastPathComponent;
	if ([[NSUUID alloc] initWithUUIDString: directoryName] == nil) return nil;

	NSDictionary *metadata = nil;
	NSData *data = [NSData dataWithContentsOfURL: metadataURL options: 0 error: NULL];
	id object = data != nil ? [NSJSONSerialization JSONObjectWithData: data options: 0 error: NULL] : nil;
	if ([object isKindOfClass: [NSDictionary class]]) {
		NSDictionary *candidate = object;
		NSString *sessionID = candidate[@"sessionId"];
		if ([candidate[@"version"] isEqual: @1] && [sessionID isKindOfClass: [NSString class]] &&
			[sessionID isEqualToString: directoryName]) {
			metadata = candidate;
		}
	}

	// The newest valid checkpoint wins even when the metadata still names an
	// older revision: the metadata write follows the checkpoint commit, so a
	// failure between them must not hide the work that was committed.
	NSUInteger sequence = 0;
	NSURL *checkpoint = [self newestValidCheckpointAtDirectory: directory sequence: &sequence];
	if (checkpoint == nil) return nil;

	MADRecoverySession *session = [[MADRecoverySession alloc] init];
	session.sessionID = directoryName;
	session.displayName = [metadata[@"name"] isKindOfClass: [NSString class]] ? metadata[@"name"] : @"Untitled";
	if ([metadata[@"sourcePath"] isKindOfClass: [NSString class]]) {
		session.sourceURL = [NSURL fileURLWithPath: metadata[@"sourcePath"]];
	}
	session.baseDigest = [metadata[@"baseDigest"] isKindOfClass: [NSString class]] ? metadata[@"baseDigest"] : nil;
	NSInteger checkpointRevision = 0;
	BOOL hasCheckpointRevision = MADRecoveryReadRevision(directory, sequence, &checkpointRevision);
	if (hasCheckpointRevision) {
		session.revision = checkpointRevision;
	} else {
		NSString *named = [metadata[@"checkpoint"] isKindOfClass: [NSString class]]
			? metadata[@"checkpoint"] : nil;
		BOOL namesThisCheckpoint = named != nil && [named isEqualToString: checkpoint.lastPathComponent];
		session.revision = namesThisCheckpoint && [metadata[@"revision"] isKindOfClass: [NSNumber class]]
			? [metadata[@"revision"] integerValue] : (NSInteger)sequence;
	}
	session.sequence = sequence;
	session.recoveredFromSessionID = [metadata[@"recoveredFrom"] isKindOfClass: [NSString class]]
		? metadata[@"recoveredFrom"] : nil;
	// A recovered checkpoint always represents unsaved work.  Metadata may record
	// a clean state from a previous lifecycle; the checkpoint itself is still a
	// working copy that requires an explicit save.
	session.dirty = YES;
	session.checkpointURL = checkpoint;
	NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath: checkpoint.path error: NULL];
	session.byteCount = [attributes[NSFileSize] unsignedLongLongValue];
	NSDate *metadataDate = [metadata[@"updatedAt"] isKindOfClass: [NSString class]]
		? MADRecoveryDate(metadata[@"updatedAt"]) : nil;
	NSDate *fileDate = attributes[NSFileModificationDate];
	session.updatedAt = metadataDate != nil && fileDate != nil && [metadataDate compare: fileDate] != NSOrderedAscending
		? metadataDate : (fileDate ?: metadataDate ?: [NSDate date]);
	session.directory = directory;
	session.live = MADRecoveryLeaseIsLive([self leaseAtDirectory: directory]);
	// A listing never carries the owner token: only the handle that claimed or
	// began a session holds it.  A listed live session therefore cannot be
	// checkpointed or discarded by a competing handle in this process.
	return session;
}

- (NSArray<MADRecoverySession *> *)sessionsWithError:(NSError **)error {
	NSFileManager *manager = [NSFileManager defaultManager];
	if (![manager fileExistsAtPath: self.directory.path]) return @[];
	NSArray<NSString *> *names = [manager contentsOfDirectoryAtPath: self.directory.path error: error];
	if (names == nil) return @[];
	NSMutableArray<MADRecoverySession *> *sessions = [NSMutableArray array];
	for (NSString *name in names) {
		NSURL *directory = [self.directory URLByAppendingPathComponent: name isDirectory: YES];
		BOOL isDirectory = NO;
		if (![manager fileExistsAtPath: directory.path isDirectory: &isDirectory] || !isDirectory) continue;
		if (MADRecoverySessionIsTombstoned(directory)) {
			// The discard marker is the removal from the claimable set; the
			// directory bytes are cleaned up now or by a later listing.  The
			// marker itself goes only after every other file, so a checkpoint
			// still held by a closing handle cannot become visible again.
			if (MADRecoveryRemoveSessionContents(directory)) {
				[manager removeItemAtURL: MADRecoveryTombstoneURL(directory) error: NULL];
				if (![manager removeItemAtURL: directory error: NULL]) {
					MADRecoveryRemoveEmptyDirectory(directory);
				}
			}
			continue;
		}
		NSURL *metadata = [directory URLByAppendingPathComponent: @"session.json"];
		MADRecoverySession *session = [self sessionWithMetadataAtURL: metadata directory: directory];
		if (session != nil) {
			[sessions addObject: session];
		} else if (MADRecoveryDirectoryIsEmpty(directory)) {
			// A discarded session whose directory could not be removed while a
			// closing handle existed is cleaned up on the next listing.
			if (![manager removeItemAtURL: directory error: NULL]) {
				MADRecoveryRemoveEmptyDirectory(directory);
			}
		}
	}
	// A crash during adoption can leave both the seeded working session and its
	// source; the source names the replacement, so only the replacement is
	// offered.
	NSMutableSet<NSString *> *superseded = [NSMutableSet set];
	for (MADRecoverySession *session in sessions) {
		if (session.recoveredFromSessionID.length > 0) [superseded addObject: session.recoveredFromSessionID];
	}
	NSMutableArray<MADRecoverySession *> *visible = [NSMutableArray arrayWithCapacity: sessions.count];
	for (MADRecoverySession *session in sessions) {
		if (![superseded containsObject: session.sessionID]) [visible addObject: session];
	}
	sessions = visible;
	[sessions sortUsingComparator: ^NSComparisonResult(MADRecoverySession *a, MADRecoverySession *b) {
		return [b.updatedAt compare: a.updatedAt];
	}];
	return sessions;
}

- (BOOL)discardSession:(MADRecoverySession *)session error:(NSError **)error {
	if (session == nil || session.sessionID.length == 0 ||
		[[NSUUID alloc] initWithUUIDString: session.sessionID] == nil) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorInvalidSession, @"No valid session is open.");
		return NO;
	}
	NSURL *directory = [self sessionURL: session.sessionID];
	if (![[NSFileManager defaultManager] fileExistsAtPath: directory.path]) return YES;
	int lock = MADRecoveryOpenSessionLock(directory);
	if (!MADRecoveryLockSession(lock)) {
		MADRecoveryCloseSessionLock(lock);
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorLeaseFailed, @"The recovery session lock could not be acquired.");
		return NO;
	}
	if (MADRecoverySessionIsTombstoned(directory)) {
		MADRecoveryUnlockSession(lock);
		MADRecoveryCloseSessionLock(lock);
		if (!MADRecoveryRemoveSessionContents(directory)) {
			// The marker stays; the session remains out of the claimable set.
			if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
				@"The recovery session files are still in use.");
			return NO;
		}
		[[NSFileManager defaultManager] removeItemAtURL: MADRecoveryTombstoneURL(directory) error: NULL];
		if ([[NSFileManager defaultManager] removeItemAtURL: directory error: NULL]) return YES;
		if (MADRecoveryRemoveEmptyDirectory(directory)) return YES;
		if (MADRecoveryDirectoryIsEmpty(directory)) return YES;
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			@"The recovery session directory could not be removed.");
		return NO;
	}
	NSDictionary *lease = [self leaseAtDirectory: directory];
	if (MADRecoveryLeaseIsLive(lease) && !MADRecoveryLeaseIsOwnedBySession(lease, session)) {
		MADRecoveryUnlockSession(lock);
		MADRecoveryCloseSessionLock(lock);
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorConflict,
			@"The recovery session is in use by another handle or process.");
		return NO;
	}
	// The tombstone is written while the lock is held.  A claimant that waits on
	// this lock sees it and refuses; there is no gap in which the session is both
	// claimable and being deleted.
	if (![self markSessionDiscarded: directory]) {
		MADRecoveryUnlockSession(lock);
		MADRecoveryCloseSessionLock(lock);
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			@"The recovery session could not be removed from the claimable set.");
		return NO;
	}
	MADRecoveryUnlockSession(lock);
	MADRecoveryCloseSessionLock(lock);
	// The marker remains until every other file is gone.  Windows may hold a
	// closing handle on the last checkpoint for a few milliseconds; a partial
	// removal must leave the session tombstoned, never expose its checkpoint.
	if (!MADRecoveryRemoveSessionContents(directory)) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			@"The recovery session files are still in use.");
		return NO;
	}
	NSError *removeError = nil;
	[[NSFileManager defaultManager] removeItemAtURL: MADRecoveryTombstoneURL(directory) error: NULL];
	if ([[NSFileManager defaultManager] removeItemAtURL: directory error: &removeError]) {
		return YES;
	}
	if (MADRecoveryRemoveEmptyDirectory(directory)) return YES;
	// An empty directory holds no user work and is removed by the next listing,
	// so the session is already discarded.
	if (MADRecoveryDirectoryIsEmpty(directory)) return YES;
	if (error) {
		*error = removeError ?: MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			@"The recovery session directory could not be removed.");
	}
	return NO;
}

@end
