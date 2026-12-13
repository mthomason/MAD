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
#else
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <sys/file.h>
#include <unistd.h>
#endif

NSString * const MADDocumentRecoveryErrorDomain = @"com.everydayapps.mad.recovery";

static NSDate *MADRecoveryDate(NSString *text);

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

static BOOL MADRecoveryLeaseIsOwnedByCurrentProcess(NSDictionary *lease) {
	NSNumber *pid = [lease isKindOfClass: [NSDictionary class]] ? lease[@"pid"] : nil;
	NSString *host = [lease isKindOfClass: [NSDictionary class]] ? lease[@"host"] : nil;
	return [host isKindOfClass: [NSString class]] && [host isEqualToString: MADRecoveryHostName()] &&
		[pid isKindOfClass: [NSNumber class]] && pid.longLongValue == MADRecoveryProcessIdentifier();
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
	NSString *temporary = [url.path stringByAppendingFormat: @".tmp-%@", [[NSUUID UUID] UUIDString]];
#if defined(_WIN32)
	wchar_t wideTemporary[32768], wideDestination[32768];
	MultiByteToWideChar(CP_UTF8, 0, temporary.UTF8String, -1, wideTemporary, 32768);
	MultiByteToWideChar(CP_UTF8, 0, url.path.UTF8String, -1, wideDestination, 32768);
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
@property (nonatomic, readwrite) BOOL dirty;
@property (strong, nonatomic, readwrite) NSDate *updatedAt;
@property (nonatomic, readwrite) unsigned long long byteCount;
@property (strong, nonatomic, readwrite, nullable) NSURL *checkpointURL;
@property (nonatomic, readwrite) BOOL live;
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
- (nullable NSURL *)newestValidCheckpointAtDirectory:(NSURL *)directory revision:(NSInteger *)revision;
@end

@implementation MADDocumentRecoveryStore

+ (instancetype)defaultStore {
	// Tests, the serve process and embedders may isolate recovery storage.  The
	// override is a directory the caller owns; it never changes what a document
	// or credential provider treats as the user's storage.
	NSString *override = [NSProcessInfo processInfo].environment[@"MAD_RECOVERY_DIR"];
	if (override.length > 0) {
		return [[self alloc] initWithDirectory: [NSURL fileURLWithPath: override isDirectory: YES]];
	}
	NSString *base = nil;
#if defined(_WIN32)
	base = [NSProcessInfo processInfo].environment[@"LOCALAPPDATA"];
	if (base.length == 0) base = NSHomeDirectory();
	return [[self alloc] initWithDirectory:
		[[NSURL fileURLWithPath: base] URLByAppendingPathComponent: @"MAD Designer/Recovery"]];
#elif defined(__linux__)
	base = [NSProcessInfo processInfo].environment[@"XDG_STATE_HOME"];
	if (base.length == 0) {
		base = [NSHomeDirectory() stringByAppendingPathComponent: @".local/state"];
	}
	return [[self alloc] initWithDirectory:
		[[NSURL fileURLWithPath: base] URLByAppendingPathComponent: @"mad/recovery"]];
#else
	NSArray<NSString *> *paths = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
																	 NSUserDomainMask, YES);
	base = paths.firstObject ?: NSHomeDirectory();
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

- (BOOL)ensureDirectory:(NSURL *)url error:(NSError **)error {
	NSFileManager *manager = [NSFileManager defaultManager];
	BOOL directory = NO;
	if ([manager fileExistsAtPath: url.path isDirectory: &directory]) {
		return directory ? YES : NO;
	}
	NSError *createError = nil;
#if defined(_WIN32)
	BOOL created = [manager createDirectoryAtURL: url withIntermediateDirectories: YES attributes: nil error: &createError];
#else
	BOOL created = [manager createDirectoryAtURL: url
					 withIntermediateDirectories: YES
									  attributes: @{ NSFilePosixPermissions: @0700 }
										   error: &createError];
#endif
	if (!created) {
		if (error) *error = createError ?: MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			@"The recovery directory could not be created.");
	}
	return created;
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
		@"dirty": @(session.dirty),
		@"updatedAt": MADRecoveryISO(session.updatedAt ?: [NSDate date]),
		@"byteCount": @(session.byteCount),
		@"untitled": @(session.sourceURL == nil),
	} mutableCopy];
	if (session.sourceURL != nil) metadata[@"sourcePath"] = session.sourceURL.path;
	if (session.baseDigest.length > 0) metadata[@"baseDigest"] = session.baseDigest;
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
	NSString *name = [NSString stringWithFormat: @"checkpoint-%lld.mad", (long long)revision];
	NSURL *destination = [directory URLByAppendingPathComponent: name];
	NSURL *temporary = [directory URLByAppendingPathComponent:
		[NSString stringWithFormat: @".checkpoint-%@.mad", [[NSUUID UUID] UUIDString]]];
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
	if (!MADRecoveryWriteAtomic(bytes, destination, &writeError)) {
		MADRecoveryUnlockSession(lock);
		MADRecoveryCloseSessionLock(lock);
		if (error) *error = writeError;
		return NO;
	}
	session.revision = revision;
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
	NSDictionary *lease = [self leaseAtDirectory: directory];
	if (MADRecoveryLeaseIsLive(lease) && !MADRecoveryLeaseIsOwnedByCurrentProcess(lease)) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorConflict,
			@"The recovery session is in use by another process.");
		return NO;
	}
	// Taking over an abandoned session writes our lease before any checkpoint
	// bytes, so a second client that locks after us sees a live owner and stops.
	if (![self writeLeaseForSession: session error: error]) return NO;
	session.live = YES;
	return YES;
}

- (nullable NSURL *)newestValidCheckpointAtDirectory:(NSURL *)directory revision:(NSInteger *)revision {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSArray<NSString *> *names = [manager contentsOfDirectoryAtPath: directory.path error: NULL] ?: @[];
	NSMutableArray<NSString *> *checkpoints = [NSMutableArray array];
	for (NSString *name in names) {
		if (![name hasPrefix: @"checkpoint-"] || ![name.pathExtension isEqualToString: @"mad"]) continue;
		NSRange dash = [name rangeOfString: @"checkpoint-"];
		NSRange dot = [name rangeOfString: @"." options: NSBackwardsSearch];
		if (dash.location != 0 || dot.location == NSNotFound || dot.location <= dash.length) continue;
		NSString *digits = [name substringWithRange: NSMakeRange(dash.length, dot.location - dash.length)];
		if (digits.length == 0 || digits.longLongValue < 0) continue;
		NSCharacterSet *digitsSet = [NSCharacterSet decimalDigitCharacterSet];
		NSCharacterSet *notDigits = [digitsSet invertedSet];
		if ([digits rangeOfCharacterFromSet: notDigits].location != NSNotFound) continue;
		[checkpoints addObject: name];
	}
	[checkpoints sortUsingComparator: ^NSComparisonResult(NSString *a, NSString *b) {
		return [b compare: a options: NSNumericSearch];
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
		if (revision != NULL) {
			NSRange dash = [name rangeOfString: @"checkpoint-"];
			NSRange dot = [name rangeOfString: @"." options: NSBackwardsSearch];
			NSString *digits = [name substringWithRange: NSMakeRange(dash.length, dot.location - dash.length)];
			*revision = (NSInteger)digits.longLongValue;
		}
		return url;
	}
	return nil;
}

- (MADRecoverySession *)claimSessionWithIdentifier:(NSString *)sessionID error:(NSError **)error {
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
	MADRecoverySession *session = [self sessionWithMetadataAtURL:
		[directory URLByAppendingPathComponent: @"session.json"] directory: directory];
	if (session == nil) {
		MADRecoveryUnlockSession(lock);
		MADRecoveryCloseSessionLock(lock);
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorReadFailed, @"The recovery session has no readable checkpoint.");
		return nil;
	}
	if (![self ensureSessionDirectory: directory isOwnedWithSession: session error: error]) {
		MADRecoveryUnlockSession(lock);
		MADRecoveryCloseSessionLock(lock);
		return nil;
	}
	MADRecoveryUnlockSession(lock);
	MADRecoveryCloseSessionLock(lock);
	return session;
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
		return [b.lastPathComponent compare: a.lastPathComponent options: NSNumericSearch];
	}];
	NSUInteger keep = MAX((NSUInteger)1, self.retainedCheckpoints);
	unsigned long long total = 0;
	for (NSUInteger i = 0; i < checkpoints.count; i++) {
		NSDictionary *attributes = [manager attributesOfItemAtPath: checkpoints[i].path error: NULL];
		unsigned long long bytes = [attributes[NSFileSize] unsignedLongLongValue];
		BOOL overCount = i >= keep;
		BOOL overBudget = total + bytes > self.byteBudget && total > 0;
		if (overCount || overBudget) {
			// Never remove the newest complete checkpoint.
			if (i == 0) { total += bytes; continue; }
			[manager removeItemAtURL: checkpoints[i] error: NULL];
			continue;
		}
		total += bytes;
	}
}

- (BOOL)touchSession:(MADRecoverySession *)session error:(NSError **)error {
	if (session == nil || session.sessionID.length == 0) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorInvalidSession, @"No session is open.");
		return NO;
	}
	NSURL *directory = [self sessionURL: session.sessionID];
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
	NSInteger revision = 0;
	NSURL *checkpoint = [self newestValidCheckpointAtDirectory: directory revision: &revision];
	if (checkpoint == nil) return nil;

	MADRecoverySession *session = [[MADRecoverySession alloc] init];
	session.sessionID = directoryName;
	session.displayName = [metadata[@"name"] isKindOfClass: [NSString class]] ? metadata[@"name"] : @"Untitled";
	if ([metadata[@"sourcePath"] isKindOfClass: [NSString class]]) {
		session.sourceURL = [NSURL fileURLWithPath: metadata[@"sourcePath"]];
	}
	session.baseDigest = [metadata[@"baseDigest"] isKindOfClass: [NSString class]] ? metadata[@"baseDigest"] : nil;
	session.revision = revision;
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
	NSDictionary *lease = [self leaseAtDirectory: directory];
	BOOL foreignLive = MADRecoveryLeaseIsLive(lease) && !MADRecoveryLeaseIsOwnedByCurrentProcess(lease);
	MADRecoveryUnlockSession(lock);
	MADRecoveryCloseSessionLock(lock);
	if (foreignLive) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorConflict,
			@"The recovery session is in use by another process.");
		return NO;
	}
	NSError *removeError = nil;
	if ([[NSFileManager defaultManager] removeItemAtURL: directory error: &removeError]) {
		return YES;
	}
	if (MADRecoveryRemoveEmptyDirectory(directory)) return YES;
	// Windows may hold a closing handle on the last checkpoint file for a few
	// milliseconds; an empty directory holds no user work and is removed by the
	// next listing, so the session is already discarded.
	if (MADRecoveryDirectoryIsEmpty(directory)) return YES;
	if (error) {
		*error = removeError ?: MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			@"The recovery session directory could not be removed.");
	}
	return NO;
}

@end
