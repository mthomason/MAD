//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADDocumentRecoveryStore.m
//  MAD
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import <MAD/MADDocumentRecoveryStore.h>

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
#include <unistd.h>
#endif

NSString * const MADDocumentRecoveryErrorDomain = @"com.everydayapps.mad.recovery";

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
	NSString *name = [NSString stringWithFormat: @"checkpoint-%lld.mad", (long long)revision];
	NSURL *destination = [directory URLByAppendingPathComponent: name];
	NSURL *temporary = [directory URLByAppendingPathComponent:
		[NSString stringWithFormat: @".checkpoint-%@.mad", [[NSUUID UUID] UUIDString]]];
	NSError *writeError = nil;
	if (![document writeCheckpointToURL: temporary error: &writeError]) {
		[[NSFileManager defaultManager] removeItemAtURL: temporary error: NULL];
		if (error) *error = writeError ?: MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			@"The working document could not be checkpointed.");
		return NO;
	}
	NSData *bytes = [NSData dataWithContentsOfURL: temporary options: 0 error: NULL];
	[[NSFileManager defaultManager] removeItemAtURL: temporary error: NULL];
	if (bytes == nil) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorWriteFailed,
			@"The checkpoint bytes could not be read back.");
		return NO;
	}
	if (!MADRecoveryWriteAtomic(bytes, destination, &writeError)) {
		if (error) *error = writeError;
		return NO;
	}
	session.revision = revision;
	session.dirty = dirty;
	session.updatedAt = [NSDate date];
	session.byteCount = bytes.length;
	session.checkpointURL = destination;
	if (![self writeMetadataForSession: session error: error] ||
		![self writeLeaseForSession: session error: error]) {
		return NO;
	}
	[self pruneSessionDirectory: directory];
	return YES;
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
	if (session == nil) {
		if (error) *error = MADRecoveryError(MADDocumentRecoveryErrorInvalidSession, @"No session is open.");
		return NO;
	}
	session.updatedAt = [NSDate date];
	return [self writeLeaseForSession: session error: error] &&
		[self writeMetadataForSession: session error: error];
}

- (MADRecoverySession *)sessionWithMetadataAtURL:(NSURL *)metadataURL directory:(NSURL *)directory {
	NSData *data = [NSData dataWithContentsOfURL: metadataURL options: 0 error: NULL];
	if (data == nil) return nil;
	id object = [NSJSONSerialization JSONObjectWithData: data options: 0 error: NULL];
	if (![object isKindOfClass: [NSDictionary class]]) return nil;
	NSDictionary *metadata = object;
	if (![metadata[@"version"] isEqual: @1] || ![metadata[@"sessionId"] isKindOfClass: [NSString class]]) {
		return nil;
	}
	NSString *sessionID = metadata[@"sessionId"];
	// The session identifier names the directory a discard removes.  Accept only
	// a UUID that matches this directory, never a path read from the file.
	if ([[NSUUID alloc] initWithUUIDString: sessionID] == nil ||
		![sessionID isEqualToString: directory.lastPathComponent]) {
		return nil;
	}
	MADRecoverySession *session = [[MADRecoverySession alloc] init];
	session.sessionID = sessionID;
	session.displayName = [metadata[@"name"] isKindOfClass: [NSString class]] ? metadata[@"name"] : @"Untitled";
	if ([metadata[@"sourcePath"] isKindOfClass: [NSString class]]) {
		session.sourceURL = [NSURL fileURLWithPath: metadata[@"sourcePath"]];
	}
	session.baseDigest = [metadata[@"baseDigest"] isKindOfClass: [NSString class]] ? metadata[@"baseDigest"] : nil;
	session.revision = [metadata[@"revision"] isKindOfClass: [NSNumber class]] ? [metadata[@"revision"] integerValue] : 0;
	session.dirty = [metadata[@"dirty"] isKindOfClass: [NSNumber class]] ? [metadata[@"dirty"] boolValue] : NO;
	session.updatedAt = MADRecoveryDate(metadata[@"updatedAt"]);
	session.byteCount = [metadata[@"byteCount"] isKindOfClass: [NSNumber class]] ? [metadata[@"byteCount"] unsignedLongLongValue] : 0;
	if ([metadata[@"checkpoint"] isKindOfClass: [NSString class]]) {
		NSURL *checkpoint = [directory URLByAppendingPathComponent: metadata[@"checkpoint"]];
		if ([[NSFileManager defaultManager] fileExistsAtPath: checkpoint.path]) session.checkpointURL = checkpoint;
	}
	session.directory = directory;
	session.live = NO;
	NSData *leaseData = [NSData dataWithContentsOfURL: [directory URLByAppendingPathComponent: @"owner.json"] options: 0 error: NULL];
	id leaseObject = leaseData != nil ? [NSJSONSerialization JSONObjectWithData: leaseData options: 0 error: NULL] : nil;
	if ([leaseObject isKindOfClass: [NSDictionary class]]) {
		NSDictionary *lease = leaseObject;
		NSString *host = lease[@"host"];
		NSNumber *pid = lease[@"pid"];
		NSDate *leaseDate = MADRecoveryDate(lease[@"updatedAt"]);
		BOOL sameHost = [host isKindOfClass: [NSString class]] && [host isEqualToString: MADRecoveryHostName()];
		BOOL recent = leaseDate != nil && [[NSDate date] timeIntervalSinceDate: leaseDate] < 300.0;
		BOOL ownProcess = [pid isKindOfClass: [NSNumber class]] &&
			pid.longLongValue == MADRecoveryProcessIdentifier();
		// A session owned by this process is live by definition; one owned by
		// another process is live only while its lease is recent and the process
		// still exists.
		if (sameHost && ownProcess) {
			session.live = YES;
		} else if (sameHost && [pid isKindOfClass: [NSNumber class]] && recent &&
				   MADRecoveryProcessIsAlive(pid.longLongValue)) {
			session.live = YES;
		}
	}
	return session.checkpointURL != nil ? session : nil;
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
