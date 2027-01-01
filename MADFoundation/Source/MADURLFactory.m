//
//  NSURL+CommonURLs.m
//  MADFileManager
//
//  Created by Michael Thomason on 5/31/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADURLFactory.h"
#import "MADSHA256.h"

#import <MADFoundation/MADApplication.h>
#import <MADFoundation/MADStringUtilities.h>

#import <Foundation/NSFileManager.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSException.h>
#import <Foundation/NSPathUtilities.h>
#import <Foundation/NSProcessInfo.h>
#import <Foundation/NSError.h>
#import <Foundation/FoundationErrors.h>
#import <Foundation/NSArray.h>
#import <Foundation/NSData.h>
#import <Foundation/NSString.h>
#import <Foundation/NSURL.h>
#import <Foundation/NSUUID.h>
#include <errno.h>
#include <limits.h>
#include <stddef.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#if !defined(_WIN32)
#include <fcntl.h>
#include <unistd.h>
#if defined(__linux__)
#include <sys/syscall.h>
#endif
#endif
#if __APPLE__
#import <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIScreen.h>
#elif TARGET_OS_OSX
#import <AppKit/NSScreen.h>
#endif
#elif defined(_WIN32)
#include <fcntl.h>
#include <io.h>
#include <windows.h>
#include "MADWindowsSecurity.h"
#else
#include <fcntl.h>
#include <unistd.h>
#endif
#import "madlog.h"

NSString * const MADURLFactoryErrorDomain = @"com.everydayapps.mad.urlfactory";

static NSString * const MADPathComponentData       = @"Data";
static NSString * const MADPathComponentDocuments  = @"Documents";
static NSString * const MADPathComponentCache      = @"Cache";
static NSString * const MADPathComponentAppSupport = @"Application Support";

static BOOL MADURLAbsolutePath(NSString *path) {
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

static NSString * _Nullable MADURLEnvironmentValue(NSString *name) {
	if (name.length == 0) return nil;
	const char *raw = getenv(name.UTF8String);
	if (raw == NULL || raw[0] == '\0') return nil;
	return [NSString stringWithUTF8String:raw];
}

static NSString * _Nullable MADURLTestRoot(NSString *name) {
	// Test-only root injection is compiled only into the explicit test-hooks
	// configuration (MAD_TEST_HOOKS=1); shipping/default builds ignore these
	// environment variables.  GNUstep itself passes -DDEBUG even to Release
	// builds, so DEBUG cannot serve as the isolation gate.
#if defined(MAD_TEST_HOOKS) && MAD_TEST_HOOKS
	NSString *value = MADURLEnvironmentValue(name);
	if (value.length > 0 && MADURLAbsolutePath(value)) {
		return value.stringByStandardizingPath;
	}
#else
	(void)name;
#endif
	return nil;
}

@implementation MADURLFactory

+ (BOOL)isRetinaDisplay {
#if defined(TARGET_OS_IPHONE) && TARGET_OS_IPHONE
	return [UIScreen mainScreen].scale > 1.0;
#elif defined(TARGET_OS_OSX) && TARGET_OS_OSX
	NSScreen *screen = [NSScreen mainScreen];
	return screen ? (screen.backingScaleFactor > 1.0) : YES;
#else
	// No screen to ask off Apple; the @2x thumbnail name is what the Apple
	// targets write, so the headless build reads the same file.
	return YES;
#endif
}

+ (NSString *)filenameID:(NSUInteger)tag {
	return [NSString stringWithFormat:@"%lu", (unsigned long)tag];
}

#pragma mark - Stable document key

// A stable full-document key for derived names: SHA-256 over the UTF-8 bytes
// of the standardized absolute path (or absolute URL string), preserving
// case.  Unlike NSString.hash it is the same in every process and platform,
// and unlike a basename it cannot make two same-named documents share a
// thumbnail.  No path is lowercased: a case-sensitive filesystem keeps
// distinct documents distinct; on a case-insensitive filesystem a different
// spelling simply yields a cache miss for an optional thumbnail.
static NSString *MADURLDocumentKey(NSURL *documentURL) {
	NSString *identity = documentURL.standardizedURL.path ?: documentURL.absoluteString ?: @"";
	NSData *bytes = [identity dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
	return [MADSHA256 hexStringForDigest:[MADSHA256 digestOfData:bytes]];
}

#pragma mark - Documents and caches

+ (NSURL *)newURLLocalDocumentWithName:(NSString *)name
							 extention:(NSString *)extention
							 fileGroup:(NSString *)fileGroup {
	NSURL *url = [MADURLFactory newURLLocalDocumentsDirectoryForGroupIdentifier:fileGroup];
	NSURL *documentURLWithoutExtension = [url URLByAppendingPathComponent:name];
	return [documentURLWithoutExtension URLByAppendingPathExtension:extention];
}

+ (nullable NSURL *)newURLCacheFilesDirectoryForFilename:(NSString *)filename {
	if (filename == nil) return nil;
	return [MADURLFactory newURLForLocalCacheDirectoryNamed:[MADURLFactory filenameID:filename.hash]];
}

+ (nullable NSURL *)newURLThumbnailForURL:(NSURL *)madUrl {
	if (madUrl == nil) return nil;
	NSString *key = MADURLDocumentKey(madUrl);
	NSURL *cacheDirectory = [MADURLFactory newURLForLocalCacheDirectoryNamed:
		[@"mad-thumb-" stringByAppendingString:key]];
	if (cacheDirectory == nil) return nil;
	NSString *handle = madUrl.lastPathComponent.stringByDeletingPathExtension ?: @"";
	NSString *name = [self isRetinaDisplay] ? [handle stringByAppendingString:@"@2x"] : handle;
	NSString *filename = [name stringByAppendingPathExtension:@"png"];
	return [cacheDirectory URLByAppendingPathComponent:filename isDirectory:NO];
}

#pragma mark - Unique filename suggestions and reservations

static NSURL * _Nullable MADURLUniqueCandidate(NSURL *originalURL, NSInteger counter) {
	if (originalURL == nil) return nil;
	NSString *directoryPath = originalURL.URLByDeletingLastPathComponent.path;
	if (directoryPath.length == 0) return nil;
	NSString *baseName = originalURL.lastPathComponent.stringByDeletingPathExtension;
	NSString *extension = originalURL.pathExtension;
	if (baseName.length == 0) return nil;
	NSString *filename = (counter == 0) ? baseName
		: [NSString stringWithFormat:@"%@ %ld", baseName, (long)counter];
	if (extension.length > 0) {
		filename = [filename stringByAppendingPathExtension:extension];
	}
	return [NSURL fileURLWithPathComponents:@[directoryPath, filename]];
}

+ (nullable NSURL *)newURLWithUniqueFilenameForURL:(NSURL *)originalURL {
	if (originalURL == nil) return nil;
	NSFileManager *manager = [NSFileManager defaultManager];
	for (NSInteger counter = 0; counter < 100000; counter++) {
		NSURL *candidate = MADURLUniqueCandidate(originalURL, counter);
		if (candidate == nil) return nil;
		if (![manager fileExistsAtPath:candidate.path]) return candidate;
	}
	return nil;
}

static NSString *MADURLNoFreeFilenameMessage(void) { return NSLocalizedString(@"No free filename could be reserved.", @"Reservation error after all filename collisions."); }
static NSString *MADURLNoFreeDirectoryMessage(void) { return NSLocalizedString(@"No free directory name could be reserved.", @"Reservation error after all directory collisions."); }

static NSError *MADURLReservationError(NSString *message) {
	return [NSError errorWithDomain: MADURLFactoryErrorDomain
							   code: MADURLFactoryErrorReservationFailed
						   userInfo: @{ NSLocalizedDescriptionKey: message }];
}

+ (nullable NSURL *)reserveUniqueFileURLForDesiredURL:(NSURL *)desiredURL
												error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	MADFileReservation *reservation = [MADFileReservation reservationForUniqueFileURL:desiredURL
																	   excludingURL:nil
																			  error:error];
	if (reservation == nil) return nil;
	return [reservation publishWithError:error];
}

+ (nullable NSURL *)reserveFileURLForDesiredURL:(NSURL *)desiredURL
										  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	MADFileReservation *reservation = [MADFileReservation reservationForExactFileURL:desiredURL error:error];
	if (reservation == nil) return nil;
	return [reservation publishWithError:error];
}

+ (nullable NSURL *)reserveUniqueDirectoryURLForDesiredURL:(NSURL *)desiredURL
													 error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (desiredURL == nil || desiredURL.path.length == 0) {
		if (error) *error = MADURLReservationError(NSLocalizedString(@"A directory destination path is required.", @"Reservation error when no directory path is supplied."));
		return nil;
	}
#if defined(_WIN32)
	MADWinIdentity identity;
	if (!MADWinIdentityInit(&identity)) {
		if (error) *error = MADURLReservationError(NSLocalizedString(@"The current Windows user identity could not be read.", @"Reservation error when Windows identity is unavailable."));
		return nil;
	}
	PSECURITY_DESCRIPTOR descriptor = NULL;
	if (!MADWinMakePrivateSecurityDescriptor(&identity, YES, &descriptor, NULL)) {
		MADWinIdentityFree(&identity);
		if (error) *error = MADURLReservationError(NSLocalizedString(@"The private directory security could not be prepared.", @"Reservation error when private directory security cannot be created."));
		return nil;
	}
	SECURITY_ATTRIBUTES attributes;
	attributes.nLength = sizeof(SECURITY_ATTRIBUTES);
	attributes.lpSecurityDescriptor = descriptor;
	attributes.bInheritHandle = FALSE;
	for (NSInteger counter = 0; counter < 100000; counter++) {
		NSURL *candidate = MADURLUniqueCandidate(desiredURL, counter);
		if (candidate == nil) break;
		wchar_t *wide = MADWinWidePath(candidate.path);
		if (wide == NULL) break;
		BOOL created = CreateDirectoryW(wide, &attributes) != 0;
		DWORD code = created ? 0 : GetLastError();
		free(wide);
		if (created) {
			LocalFree(descriptor);
			MADWinIdentityFree(&identity);
			return candidate;
		}
		if (code == ERROR_ALREADY_EXISTS) continue;
		LocalFree(descriptor);
		MADWinIdentityFree(&identity);
		if (error) *error = [NSError errorWithDomain: MADURLFactoryErrorDomain
												code: MADURLFactoryErrorReservationFailed
											userInfo: @{ NSLocalizedDescriptionKey:
			[NSString stringWithFormat: NSLocalizedString(@"The directory could not be reserved (Windows error %lu).", @"Directory reservation error with Windows error code."), (unsigned long)code] }];
		return nil;
	}
	LocalFree(descriptor);
	MADWinIdentityFree(&identity);
	if (error) *error = [NSError errorWithDomain: MADURLFactoryErrorDomain
											code: MADURLFactoryErrorTooManyCollisions
										userInfo: @{ NSLocalizedDescriptionKey: MADURLNoFreeDirectoryMessage() }];
	return nil;
#else
	for (NSInteger counter = 0; counter < 100000; counter++) {
		NSURL *candidate = MADURLUniqueCandidate(desiredURL, counter);
		if (candidate == nil) break;
		const char *path = candidate.path.fileSystemRepresentation;
		if (path == NULL) break;
		if (mkdir(path, 0700) == 0) {
			chmod(path, 0700);
			return candidate;
		}
		if (errno == EEXIST) continue;
		int code = errno;
		if (error) *error = [NSError errorWithDomain: MADURLFactoryErrorDomain
												code: MADURLFactoryErrorReservationFailed
											userInfo: @{ NSLocalizedDescriptionKey:
			[NSString stringWithFormat: NSLocalizedString(@"The directory could not be reserved: %s.", @"Directory reservation error with POSIX error text."), strerror(code)] }];
		return nil;
	}
	if (error) *error = [NSError errorWithDomain: MADURLFactoryErrorDomain
											code: MADURLFactoryErrorTooManyCollisions
										userInfo: @{ NSLocalizedDescriptionKey: MADURLNoFreeDirectoryMessage() }];
	return nil;
#endif
}

#pragma mark - Managed directories (pure selection)

+ (nullable NSURL *)newURLForLocalCacheDirectoryNamed:(NSString *)handle {
	if (handle.length == 0) return nil;
	NSURL *cacheRoot = [MADURLFactory newURLForLocalCacheDirectory];
	if (cacheRoot == nil) return nil;
	return [cacheRoot URLByAppendingPathComponent:handle isDirectory:YES];
}

+ (NSURL *)newURLForLocalDirectoryForGroupIdentifier:(NSString *)groupID
									   pathComponent:(NSString *)pathComponent
								 alternativeSelector:(SEL)alternativeSelector {
#if defined(__APPLE__) && TARGET_OS_IPHONE
	NSURL *groupUrl = [[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier: groupID];
	NSAssert(groupUrl != nil, @"containerURLForSecurityApplicationGroupIdentifier returned nil "
							  @"for %@.  Check the App Group entitlement.", groupID);
	if (groupUrl == nil) return [self newURLForURLSelector:alternativeSelector];
	return [groupUrl URLByAppendingPathComponent: pathComponent isDirectory: YES];
#else
	// No app-group containers off iOS (or on macOS), so the per-user directory
	// the Apple path falls back to is the only answer here.
	(void)groupID;
	(void)pathComponent;
	return [self newURLForURLSelector:alternativeSelector];
#endif
}

+ (NSURL *)newURLForURLSelector:(SEL)selector {
	IMP imp = [self methodForSelector:selector];
	id (*func)(id, SEL) = (void *)imp;
	return func(self, selector);
}

+ (NSURL *)newURLForLocalCacheDirectoryForGroupIdentifier:(NSString *)groupIdentifier
													handle:(NSString *)handle {
	NSURL *cacheDirectory = [MADURLFactory newURLForLocalCacheDirectoryForGroupIdentifier:groupIdentifier];
	if (cacheDirectory == nil || handle.length == 0) return cacheDirectory;
	return [cacheDirectory URLByAppendingPathComponent:handle isDirectory:YES];
}

+ (NSURL *)newURLForLocalDocumentsDirectory {
	NSArray *documentsDirectories = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
	NSString *firstObject = documentsDirectories.firstObject ?: [NSHomeDirectory() stringByAppendingPathComponent:MADPathComponentDocuments];
	// A path makes a file URL, not a scheme-less one: GNUstep's file APIs
	// (-contentsOfDirectoryAtURL:, -writeToURL:) quietly do nothing with the
	// latter (measured 2026-10-10), and file:// is the honest answer either way.
	return [NSURL fileURLWithPath:firstObject isDirectory:YES];
}

+ (NSURL *)newURLLocalTemporaryDirectory {
	NSString *override = MADURLTestRoot(@"MAD_TEST_TEMP_ROOT");
	if (override != nil) return [NSURL fileURLWithPath:override isDirectory:YES];
#if defined(_WIN32)
	typedef DWORD (WINAPI *MADGetTempPath2WFunction)(DWORD, LPWSTR);
	MADGetTempPath2WFunction tempPath2 = (MADGetTempPath2WFunction)
		GetProcAddress(GetModuleHandleW(L"kernel32.dll"), "GetTempPath2W");
	wchar_t buffer[MAX_PATH + 1];
	DWORD length = 0;
	if (tempPath2 != NULL) length = tempPath2(MAX_PATH + 1, buffer);
	if (length == 0 || length > MAX_PATH) length = GetTempPathW(MAX_PATH + 1, buffer);
	if (length > 0 && length <= MAX_PATH) {
		NSString *path = [[NSString alloc] initWithCharacters:buffer length:length];
		while (path.length > 1 && ([path hasSuffix:@"\\"] || [path hasSuffix:@"/"])) {
			if (path.length == 3 && [path characterAtIndex:1] == ':') break;
			path = [path substringToIndex:path.length - 1];
		}
		if (path.length > 0) return [NSURL fileURLWithPath:path isDirectory:YES];
	}
	for (NSString *key in @[@"TEMP", @"TMP"]) {
		NSString *value = MADURLEnvironmentValue(key);
		if (value.length > 0 && MADURLAbsolutePath(value)) {
			return [NSURL fileURLWithPath:value isDirectory:YES];
		}
	}
	return [NSURL fileURLWithPath:@"C:\\Windows\\Temp" isDirectory:YES];
#elif defined(__linux__)
	// Linux honors an absolute TMPDIR as the explicit platform temporary root,
	// including a missing or unusable path: workspace creation then fails closed
	// with a structured error instead of silently relocating scratch.  Without
	// an absolute TMPDIR use the GNUstep per-user temporary directory, then /tmp.
	NSString *environment = MADURLEnvironmentValue(@"TMPDIR");
	if (environment.length > 0 && MADURLAbsolutePath(environment)) {
		return [NSURL fileURLWithPath:environment isDirectory:YES];
	}
	NSString *temporary = NSTemporaryDirectory();
	if (temporary.length == 0 || !MADURLAbsolutePath(temporary)) temporary = @"/tmp";
	return [NSURL fileURLWithPath:temporary isDirectory:YES];
#else
	NSString *temporary = NSTemporaryDirectory();
	if (temporary.length == 0 || !MADURLAbsolutePath(temporary)) temporary = @"/tmp";
	return [NSURL fileURLWithPath:temporary isDirectory:YES];
#endif
}

+ (nullable NSURL *)newURLForLocalCacheDirectory {
	NSString *override = MADURLTestRoot(@"MAD_TEST_CACHE_ROOT");
	if (override != nil) return [NSURL fileURLWithPath:override isDirectory:YES];
#if defined(_WIN32)
	// Windows LocalAppData with a MAD-owned namespace.  An absolute
	// LOCALAPPDATA redirection is honoured first (the standard profile
	// variable normally equals the Known Folder and lets isolated automation
	// keep its cache out of the user's profile); otherwise use the Known
	// Folder API.  Neither source is assumed safe: MADPrivateStorage validates
	// the local volume, persistent ACLs and privacy before use.
	NSString *base = MADURLEnvironmentValue(@"LOCALAPPDATA");
	if (base.length == 0 || !MADURLAbsolutePath(base)) {
		base = nil;
		wchar_t *widePath = MADWinCopyLocalAppDataPath();
		if (widePath != NULL) {
			base = [[NSString alloc] initWithCharacters:widePath length:wcslen(widePath)];
			free(widePath);
		}
	}
	if (base.length == 0) {
		NSArray<NSString *> *paths = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
		if (paths.firstObject.length > 0) {
			return [NSURL fileURLWithPath:paths.firstObject isDirectory:YES];
		}
		return nil;
	}
	NSURL *local = [NSURL fileURLWithPath:base isDirectory:YES];
	return [[local URLByAppendingPathComponent:@"MAD" isDirectory:YES]
			URLByAppendingPathComponent:@"Cache" isDirectory:YES];
#elif defined(__linux__)
	// Linux XDG Base Directory: an absolute XDG_CACHE_HOME, else the standard
	// per-user fallback ~/.cache.  The MAD namespace lives inside it; the old
	// GNUstep Library/Caches caches are disposable and simply not found.
	NSString *base = MADURLEnvironmentValue(@"XDG_CACHE_HOME");
	if (base.length == 0 || !MADURLAbsolutePath(base)) {
		// GNUstep's NSHomeDirectory() reads the account database rather than
		// HOME; honour an absolute HOME first so automation and tests isolate
		// the XDG fallback the same way they isolate TMPDIR.
		NSString *home = MADURLEnvironmentValue(@"HOME");
		if (home.length == 0 || !MADURLAbsolutePath(home)) home = NSHomeDirectory();
		base = [home stringByAppendingPathComponent:@".cache"];
	}
	return [[NSURL fileURLWithPath:base isDirectory:YES] URLByAppendingPathComponent:@"mad" isDirectory:YES];
#else
	NSArray<NSString *> *paths = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES);
	NSString *firstObject = paths.firstObject;
	if (firstObject.length == 0) return nil;
	return [NSURL fileURLWithPath:firstObject isDirectory:YES];
#endif
}

+ (NSURL *)newURLForLocalDataDirectory {
	return [[NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES] URLByAppendingPathComponent:MADPathComponentData isDirectory:YES];
}

+ (NSURL *)newURLForLocalApplicationSupportDirectory {
	NSArray <NSURL *> *possibleUrls = [[NSFileManager defaultManager] URLsForDirectory: NSApplicationSupportDirectory
																			 inDomains: NSUserDomainMask];
	NSURL *appSupportDirectory = possibleUrls.firstObject;
	if (appSupportDirectory == nil) {
		appSupportDirectory = [NSURL fileURLWithPath:
			[NSHomeDirectory() stringByAppendingPathComponent:MADPathComponentAppSupport] isDirectory:YES];
	}
	NSString *bundleIdentifier = [NSBundle mainBundle].bundleIdentifier.copy;
#if __APPLE__
	if (bundleIdentifier.length == 0) {
		bundleIdentifier = [MADApplication groupIdentifier];
	}
#endif
	return (bundleIdentifier.length > 0)
		? [appSupportDirectory URLByAppendingPathComponent:bundleIdentifier isDirectory:YES]
		: appSupportDirectory;
}

+ (NSURL *)newURLApplicationSupportFile:(NSString *)filename extension:(NSString *)extension {
	NSString *groupID = [MADApplication groupIdentifier];
	NSURL *appSupportDirectory = [MADURLFactory newURLLocalApplicationSupportDirectoryForGroupID: groupID];
	NSString *fileHandle = [MADStringUtilities stringByAppendingKeyPath: extension
															   toString: filename];
	return [appSupportDirectory URLByAppendingPathComponent:fileHandle
												isDirectory:NO];
}

+ (NSURL *)newURLLocalDocumentsDirectoryForGroupIdentifier:(NSString *)groupIdentifier {
	return [self newURLForLocalDirectoryForGroupIdentifier: groupIdentifier
											 pathComponent: MADPathComponentDocuments
									   alternativeSelector: @selector(newURLForLocalDocumentsDirectory)];
}

+ (NSURL *)newURLForLocalDataDirectoryForGroupIdentifier:(NSString *)groupIdentifier {
	return [self newURLForLocalDirectoryForGroupIdentifier: groupIdentifier
											 pathComponent: MADPathComponentData
									   alternativeSelector: @selector(newURLForLocalDataDirectory)];
}

+ (NSURL *)newURLForLocalCacheDirectoryForGroupIdentifier:(NSString *)groupIdentifier {
	return [self newURLForLocalDirectoryForGroupIdentifier: groupIdentifier
											 pathComponent: MADPathComponentCache
									   alternativeSelector: @selector(newURLForLocalCacheDirectory)];
}

+ (NSURL *)newURLLocalApplicationSupportDirectoryForGroupID:(NSString *)groupIdentifier {
	return [self newURLForLocalDirectoryForGroupIdentifier: groupIdentifier
											 pathComponent: MADPathComponentAppSupport
									   alternativeSelector: @selector(newURLForLocalApplicationSupportDirectory)];
}

#pragma mark - Temporary-root predicate

+ (BOOL)isPathUnderTemporaryRoot:(NSString *)path {
	if (path.length == 0) return NO;
	NSURL *rootURL = [MADURLFactory newURLLocalTemporaryDirectory];
	NSString *root = rootURL.path.stringByStandardizingPath;
	NSString *candidate = path.stringByStandardizingPath;
	if (root.length == 0 || candidate.length == 0) return NO;
#if defined(_WIN32)
	NSString *normalizedRoot = [root stringByReplacingOccurrencesOfString:@"/" withString:@"\\"];
	NSString *normalizedCandidate = [candidate stringByReplacingOccurrencesOfString:@"/" withString:@"\\"];
	while (normalizedRoot.length > 3 && [normalizedRoot hasSuffix:@"\\"]) {
		normalizedRoot = [normalizedRoot substringToIndex:normalizedRoot.length - 1];
	}
	if ([normalizedCandidate caseInsensitiveCompare:normalizedRoot] == NSOrderedSame) return YES;
	NSString *prefix = [normalizedRoot hasSuffix:@"\\"] ? normalizedRoot : [normalizedRoot stringByAppendingString:@"\\"];
	return [normalizedCandidate length] > prefix.length &&
		[[normalizedCandidate substringToIndex:prefix.length] caseInsensitiveCompare:prefix] == NSOrderedSame;
#else
	while (root.length > 1 && [root hasSuffix:@"/"]) root = [root substringToIndex:root.length - 1];
	if ([candidate isEqualToString:root]) return YES;
	NSString *prefix = [root isEqualToString:@"/"] ? @"/" : [root stringByAppendingString:@"/"];
	return [candidate hasPrefix:prefix];
#endif
}

@end

#pragma mark - MADFileReservation

@interface MADFileReservation ()
- (nullable instancetype)initWithDesiredURL:(NSURL *)desiredURL
								  uniqueName:(BOOL)uniqueName
								 excludingURL:(nullable NSURL *)excludedURL
									   error:(NSError * _Nullable __autoreleasing * _Nullable)error;
@end

static NSError *MADReservationErrorWithCode(NSInteger code, NSString *message, NSURL * _Nullable url) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = message ?: @"";
	if (url.path.length > 0) userInfo[NSFilePathErrorKey] = url.path;
	return [NSError errorWithDomain: MADURLFactoryErrorDomain code: code userInfo: userInfo];
}

static NSError *MADReservationAlreadyExistsError(NSURL *url) {
	return [NSError errorWithDomain: MADURLFactoryErrorDomain
							   code: MADURLFactoryErrorAlreadyExists
						   userInfo: @{ NSLocalizedDescriptionKey:
		NSLocalizedString(@"A file already exists at the destination path.", @"Reservation error when a destination already exists."),
		NSFilePathErrorKey: url.path ?: @"" }];
}

static BOOL MADReservationPathsMatch(NSURL *left, NSURL *right) {
	if (left == nil || right == nil) return NO;
	NSString *a = left.path.stringByStandardizingPath;
	NSString *b = right.path.stringByStandardizingPath;
	if (a.length == 0 || b.length == 0) return NO;
#if defined(_WIN32)
	return [a caseInsensitiveCompare:b] == NSOrderedSame;
#else
	return [a isEqualToString:b];
#endif
}

#if defined(_WIN32)
typedef struct {
	BOOLEAN ReplaceIfExists;
	BYTE reserved[3];
	HANDLE RootDirectory;
	DWORD FileNameLength;
	WCHAR FileName[1];
} MADReservationRenameInfo;

typedef struct {
	BOOLEAN DeleteFile;
} MADReservationDispositionInfo;

static NSError *MADReservationWindowsError(NSURL *url, DWORD code, NSString *messageKey) {
	NSString *message = messageKey ?: [NSString stringWithFormat:
		NSLocalizedString(@"The file could not be reserved (Windows error %lu).", @"Reservation error with Windows error code."),
		(unsigned long)code];
	NSError *underlying = [NSError errorWithDomain:NSPOSIXErrorDomain code:(NSInteger)code
										  userInfo:@{ NSLocalizedDescriptionKey: message }];
	return [NSError errorWithDomain: MADURLFactoryErrorDomain
							   code: MADURLFactoryErrorReservationFailed
						   userInfo: @{ NSLocalizedDescriptionKey: message,
										NSFilePathErrorKey: url.path ?: @"",
										NSUnderlyingErrorKey: underlying }];
}

static NSError *MADReservationWindowsSourceError(NSURL *url, DWORD code) {
	if (code == ERROR_FILE_NOT_FOUND || code == ERROR_PATH_NOT_FOUND) {
		NSString *message = NSLocalizedString(@"The file does not exist.", @"Error when a file to remove is missing.");
		return [NSError errorWithDomain: NSCocoaErrorDomain
								   code: NSFileReadNoSuchFileError
							   userInfo: @{ NSLocalizedDescriptionKey: message,
											NSFilePathErrorKey: url.path ?: @"" }];
	}
	NSString *message = NSLocalizedString(@"The source or reserved destination could not be opened for copying.", @"Copy error when source or destination cannot be opened.");
	NSInteger cocoaCode = (code == ERROR_ACCESS_DENIED) ? NSFileReadNoPermissionError : NSFileReadUnknownError;
	return [NSError errorWithDomain: NSCocoaErrorDomain
							   code: cocoaCode
						   userInfo: @{ NSLocalizedDescriptionKey: message,
										NSFilePathErrorKey: url.path ?: @"",
										NSUnderlyingErrorKey: MADReservationWindowsError(url, code, message) }];
}

static NSError *MADReservationCopyFailure(NSURL *sourceURL) {
	return [NSError errorWithDomain: NSCocoaErrorDomain
							   code: NSFileWriteUnknownError
						   userInfo: @{ NSLocalizedDescriptionKey:
		NSLocalizedString(@"The file copy failed while reading or writing.", @"Copy error fallback when no exception reason exists."),
		NSFilePathErrorKey: sourceURL.path ?: @"" }];
}

static BOOL MADReservationWindowsMarkDeleted(HANDLE handle) {
	if (handle == INVALID_HANDLE_VALUE || handle == NULL) return NO;
	MADReservationDispositionInfo disposition;
	disposition.DeleteFile = TRUE;
	return SetFileInformationByHandle(handle, FileDispositionInfo, &disposition, sizeof(disposition)) != 0;
}

static BOOL MADReservationWindowsRename(HANDLE handle, NSURL *destinationURL, DWORD *outCode) {
	wchar_t *wide = MADWinWidePath(destinationURL.path);
	if (wide == NULL) {
		if (outCode != NULL) *outCode = ERROR_INVALID_PARAMETER;
		return NO;
	}
	size_t nameLength = wcslen(wide);
	size_t nameBytes = nameLength * sizeof(WCHAR);
	size_t bufferSize = offsetof(MADReservationRenameInfo, FileName) + nameBytes + sizeof(WCHAR) + 8;
	MADReservationRenameInfo *info = calloc(1, bufferSize);
	if (info == NULL) {
		free(wide);
		if (outCode != NULL) *outCode = ERROR_NOT_ENOUGH_MEMORY;
		return NO;
	}
	info->ReplaceIfExists = FALSE;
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

static BOOL MADReservationWindowsIdentity(HANDLE handle, DWORD *volume, DWORD *indexHigh, DWORD *indexLow) {
	BY_HANDLE_FILE_INFORMATION info;
	if (!GetFileInformationByHandle(handle, &info)) return NO;
	if (volume != NULL) *volume = info.dwVolumeSerialNumber;
	if (indexHigh != NULL) *indexHigh = info.nFileIndexHigh;
	if (indexLow != NULL) *indexLow = info.nFileIndexLow;
	return YES;
}
#else
static NSError *MADReservationPOSIXIOError(NSURL *url, int code) {
	NSString *message = [NSString stringWithFormat:
		NSLocalizedString(@"The file operation failed: %s.", @"File operation error with POSIX error text."),
		strerror(code)];
	return [NSError errorWithDomain: NSPOSIXErrorDomain
							   code: code
						   userInfo: @{ NSLocalizedDescriptionKey: message,
										NSFilePathErrorKey: url.path ?: @"" }];
}

static NSError *MADReservationPOSIXSourceError(NSURL *url, int code) {
	if (code == ENOENT || code == ENOTDIR) {
		NSString *message = NSLocalizedString(@"The file does not exist.", @"Error when a file to remove is missing.");
		return [NSError errorWithDomain: NSCocoaErrorDomain
								   code: NSFileReadNoSuchFileError
							   userInfo: @{ NSLocalizedDescriptionKey: message,
											NSFilePathErrorKey: url.path ?: @"" }];
	}
	NSString *message = NSLocalizedString(@"The source or reserved destination could not be opened for copying.", @"Copy error when source or destination cannot be opened.");
	NSInteger cocoaCode = (code == EACCES || code == EPERM) ? NSFileReadNoPermissionError : NSFileReadUnknownError;
	return [NSError errorWithDomain: NSCocoaErrorDomain
							   code: cocoaCode
						   userInfo: @{ NSLocalizedDescriptionKey: message,
										NSFilePathErrorKey: url.path ?: @"",
										NSUnderlyingErrorKey: MADReservationPOSIXIOError(url, code) }];
}

static NSError *MADReservationCopyFailure(NSURL *sourceURL) {
	return [NSError errorWithDomain: NSCocoaErrorDomain
							   code: NSFileWriteUnknownError
						   userInfo: @{ NSLocalizedDescriptionKey:
		NSLocalizedString(@"The file copy failed while reading or writing.", @"Copy error fallback when no exception reason exists."),
		NSFilePathErrorKey: sourceURL.path ?: @"" }];
}

static BOOL MADReservationPOSIXStagingMatches(int descriptor, NSString *stagingPath) {
	struct stat descriptorStat;
	struct stat pathStat;
	if (descriptor < 0 || stagingPath.length == 0) return NO;
	if (fstat(descriptor, &descriptorStat) != 0 || !S_ISREG(descriptorStat.st_mode)) return NO;
	const char *path = stagingPath.fileSystemRepresentation;
	if (path == NULL || lstat(path, &pathStat) != 0) return NO;
	return pathStat.st_dev == descriptorStat.st_dev && pathStat.st_ino == descriptorStat.st_ino;
}

static BOOL MADReservationPOSIXRemoveIfMatches(int descriptor, const char *path) {
	if (descriptor < 0 || path == NULL) return NO;
	struct stat descriptorStat;
	struct stat pathStat;
	if (fstat(descriptor, &descriptorStat) != 0 || !S_ISREG(descriptorStat.st_mode)) return NO;
	if (lstat(path, &pathStat) != 0) return NO;
	if (pathStat.st_dev != descriptorStat.st_dev || pathStat.st_ino != descriptorStat.st_ino) return NO;
	return unlink(path) == 0;
}

static int MADReservationPOSIXPublish(int descriptor, NSString *stagingPath, NSURL *destinationURL, BOOL *alreadyExists) {
	if (alreadyExists != NULL) *alreadyExists = NO;
	const char *from = stagingPath.fileSystemRepresentation;
	const char *to = destinationURL.path.fileSystemRepresentation;
	if (from == NULL || to == NULL) { errno = EINVAL; return -1; }
#if defined(__APPLE__)
	(void)descriptor;
	if (renamex_np(from, to, RENAME_EXCL) == 0) return 0;
	if (errno == EEXIST) { if (alreadyExists != NULL) *alreadyExists = YES; return -1; }
	return -1;
#else
#if defined(__linux__) && defined(SYS_renameat2) && defined(AT_FDCWD)
	(void)descriptor;
	if (syscall(SYS_renameat2, AT_FDCWD, from, AT_FDCWD, to, 1) == 0) return 0;
	int code = errno;
	if (code == EEXIST) { if (alreadyExists != NULL) *alreadyExists = YES; errno = EEXIST; return -1; }
	if (code != ENOSYS && code != EINVAL && code != ENOTSUP && code != EOPNOTSUPP) return -1;
#endif
	if (link(from, to) == 0) {
		if (unlink(from) != 0) {
			int unlinkCode = errno;
			(void)MADReservationPOSIXRemoveIfMatches(descriptor, to);
			errno = unlinkCode;
			return -1;
		}
		return 0;
	}
	if (errno == EEXIST && alreadyExists != NULL) *alreadyExists = YES;
	return -1;
#endif
}

static BOOL MADReservationPOSIXCopy(int sourceFD, const struct stat *sourceStat,
									int destinationFD, NSURL *sourceURL, NSError **error) {
	uint8_t buffer[65536];
	for (;;) {
		ssize_t got;
		do { got = read(sourceFD, buffer, sizeof(buffer)); } while (got < 0 && errno == EINTR);
		if (got < 0) {
			if (error) *error = MADReservationPOSIXIOError(sourceURL, errno);
			return NO;
		}
		if (got == 0) break;
		ssize_t offset = 0;
		while (offset < got) {
			ssize_t put = write(destinationFD, buffer + offset, (size_t)(got - offset));
			if (put < 0 && errno == EINTR) continue;
			if (put <= 0) {
				if (error) *error = MADReservationCopyFailure(sourceURL);
				return NO;
			}
			offset += put;
		}
	}
#if defined(__APPLE__)
	struct timespec times[2] = { sourceStat->st_atimespec, sourceStat->st_mtimespec };
#else
	struct timespec times[2] = { sourceStat->st_atim, sourceStat->st_mtim };
#endif
	(void)fchmod(destinationFD, sourceStat->st_mode & 0777);
	(void)futimens(destinationFD, times);
	return YES;
}
#endif

@implementation MADFileReservation {
	NSURL *_desiredURL;
	NSURL *_stagingURL;
	NSURL *_excludedURL;
	BOOL _uniqueName;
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
	[self cancel];
}

- (nullable instancetype)initWithDesiredURL:(NSURL *)desiredURL
								  uniqueName:(BOOL)uniqueName
								 excludingURL:(nullable NSURL *)excludedURL
									   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (desiredURL == nil || desiredURL.path.length == 0) {
		if (error) *error = MADURLReservationError(NSLocalizedString(@"A file destination path is required.", @"Reservation error when no file path is supplied."));
		return nil;
	}
	NSString *directoryPath = desiredURL.URLByDeletingLastPathComponent.path;
	if (directoryPath.length == 0) {
		if (error) *error = MADURLReservationError(NSLocalizedString(@"The destination path could not be encoded.", @"Reservation error when a path cannot be encoded."));
		return nil;
	}
	if ((self = [self init])) {
		_desiredURL = [desiredURL copy];
		_excludedURL = [excludedURL copy];
		_uniqueName = uniqueName;
#if defined(_WIN32)
		MADWinIdentity identity;
		if (!MADWinIdentityInit(&identity)) {
			if (error) *error = MADURLReservationError(NSLocalizedString(@"The current Windows user identity could not be read.", @"Reservation error when Windows identity is unavailable."));
			return nil;
		}
		PSECURITY_DESCRIPTOR descriptor = NULL;
		if (!MADWinMakePrivateSecurityDescriptor(&identity, NO, &descriptor, NULL)) {
			MADWinIdentityFree(&identity);
			if (error) *error = MADURLReservationError(NSLocalizedString(@"The private file security could not be prepared.", @"Reservation error when private file security cannot be created."));
			return nil;
		}
		SECURITY_ATTRIBUTES attributes;
		attributes.nLength = sizeof(SECURITY_ATTRIBUTES);
		attributes.lpSecurityDescriptor = descriptor;
		attributes.bInheritHandle = FALSE;
		BOOL created = NO;
		for (NSUInteger attempt = 0; attempt < 32; attempt++) {
			NSString *name = [NSString stringWithFormat:@".mad-file-stage-%@.tmp", NSUUID.UUID.UUIDString];
			NSURL *staging = [NSURL fileURLWithPathComponents:@[directoryPath, name]];
			wchar_t *wide = MADWinWidePath(staging.path);
			if (wide == NULL) {
				if (error) *error = MADURLReservationError(NSLocalizedString(@"The destination path could not be encoded.", @"Reservation error when a path cannot be encoded."));
				break;
			}
			HANDLE handle = CreateFileW(wide, GENERIC_READ | GENERIC_WRITE | DELETE, 0, &attributes,
										CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
			DWORD code = handle == INVALID_HANDLE_VALUE ? GetLastError() : 0;
			free(wide);
			if (handle != INVALID_HANDLE_VALUE) {
				DWORD volume = 0, high = 0, low = 0;
				if (!MADReservationWindowsIdentity(handle, &volume, &high, &low)) {
					DWORD identityCode = GetLastError();
					MADReservationWindowsMarkDeleted(handle);
					CloseHandle(handle);
					if (error) *error = MADReservationWindowsError(staging, identityCode, nil);
					break;
				}
				_handle = handle;
				_stagingURL = [staging copy];
				_volumeSerial = volume;
				_fileIndexHigh = high;
				_fileIndexLow = low;
				created = YES;
				break;
			}
			if (code == ERROR_FILE_EXISTS || code == ERROR_ALREADY_EXISTS) continue;
			if (error) *error = MADReservationWindowsError(staging, code, nil);
			break;
		}
		LocalFree(descriptor);
		MADWinIdentityFree(&identity);
		if (!created) {
			if (error && *error == nil) {
				*error = MADReservationErrorWithCode(MADURLFactoryErrorTooManyCollisions, MADURLNoFreeFilenameMessage(), desiredURL);
			}
			return nil;
		}
#else
		BOOL created = NO;
		for (NSUInteger attempt = 0; attempt < 32; attempt++) {
			NSString *name = [NSString stringWithFormat:@".mad-file-stage-%@.tmp", NSUUID.UUID.UUIDString];
			NSURL *staging = [NSURL fileURLWithPathComponents:@[directoryPath, name]];
			const char *path = staging.path.fileSystemRepresentation;
			if (path == NULL) {
				if (error) *error = MADURLReservationError(NSLocalizedString(@"The destination path could not be encoded.", @"Reservation error when a path cannot be encoded."));
				break;
			}
			int descriptor = -1;
			do {
				descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
			} while (descriptor < 0 && errno == EINTR);
			if (descriptor < 0) {
				int code = errno;
				if (code == EEXIST) continue;
				if (error) *error = [NSError errorWithDomain: MADURLFactoryErrorDomain
														code: MADURLFactoryErrorReservationFailed
													userInfo: @{ NSLocalizedDescriptionKey:
					[NSString stringWithFormat: NSLocalizedString(@"The file could not be reserved: %s.", @"Reservation error with POSIX error text."), strerror(code)],
					NSFilePathErrorKey: desiredURL.path ?: @"" }];
				break;
			}
			if (fchmod(descriptor, 0600) != 0) {
				int code = errno;
				(void)MADReservationPOSIXRemoveIfMatches(descriptor, path);
				close(descriptor);
				if (error) *error = [NSError errorWithDomain: MADURLFactoryErrorDomain
														code: MADURLFactoryErrorReservationFailed
													userInfo: @{ NSLocalizedDescriptionKey:
					[NSString stringWithFormat: NSLocalizedString(@"The reserved file could not be made owner-private: %s.", @"Reservation error when file permissions cannot be set."), strerror(code)],
					NSFilePathErrorKey: desiredURL.path ?: @"" }];
				break;
			}
			struct stat info;
			if (fstat(descriptor, &info) != 0) {
				int code = errno;
				(void)MADReservationPOSIXRemoveIfMatches(descriptor, path);
				close(descriptor);
				if (error) *error = MADReservationPOSIXIOError(desiredURL, code);
				break;
			}
			_descriptor = descriptor;
			_stagingURL = [staging copy];
			_device = info.st_dev;
			_inode = info.st_ino;
			created = YES;
			break;
		}
		if (!created) {
			if (error && *error == nil) {
				*error = MADReservationErrorWithCode(MADURLFactoryErrorTooManyCollisions, MADURLNoFreeFilenameMessage(), desiredURL);
			}
			return nil;
		}
#endif
	}
	return self;
}

+ (nullable instancetype)reservationForExactFileURL:(NSURL *)desiredURL
											   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	return [[self alloc] initWithDesiredURL:desiredURL uniqueName:NO excludingURL:nil error:error];
}

+ (nullable instancetype)reservationForUniqueFileURL:(NSURL *)desiredURL
										 excludingURL:(nullable NSURL *)excludedURL
											   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	return [[self alloc] initWithDesiredURL:desiredURL uniqueName:YES excludingURL:excludedURL error:error];
}

+ (nullable instancetype)reservationForDuplicateOfURL:(NSURL *)sourceURL
												 error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (sourceURL == nil || sourceURL.path.length == 0) {
		if (error) *error = MADURLReservationError(NSLocalizedString(@"A source URL is required.", @"Duplicate error when source is missing."));
		return nil;
	}
#if defined(_WIN32)
	wchar_t *wide = MADWinWidePath(sourceURL.path);
	if (wide == NULL) {
		if (error) *error = MADURLReservationError(NSLocalizedString(@"The destination path could not be encoded.", @"Reservation error when a path cannot be encoded."));
		return nil;
	}
	DWORD attributes = GetFileAttributesW(wide);
	if (attributes == INVALID_FILE_ATTRIBUTES) {
		DWORD code = GetLastError();
		free(wide);
		if (error) *error = MADReservationWindowsSourceError(sourceURL, code);
		return nil;
	}
	if (attributes & FILE_ATTRIBUTE_DIRECTORY) {
		free(wide);
		if (error) *error = [NSError errorWithDomain: NSCocoaErrorDomain code: NSFileWriteUnsupportedSchemeError
											userInfo: @{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"Only regular files can be duplicated without replacing an existing destination.", @"Duplicate error for non-regular files."),
			NSFilePathErrorKey: sourceURL.path ?: @"" }];
		return nil;
	}
	HANDLE sourceHandle = CreateFileW(wide, GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
									  NULL, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL);
	DWORD openCode = sourceHandle == INVALID_HANDLE_VALUE ? GetLastError() : 0;
	free(wide);
	if (sourceHandle == INVALID_HANDLE_VALUE) {
		if (error) *error = MADReservationWindowsSourceError(sourceURL, openCode);
		return nil;
	}
	BY_HANDLE_FILE_INFORMATION sourceInfo;
	if (!GetFileInformationByHandle(sourceHandle, &sourceInfo)) {
		DWORD code = GetLastError();
		CloseHandle(sourceHandle);
		if (error) *error = MADReservationWindowsSourceError(sourceURL, code);
		return nil;
	}
	if ((sourceInfo.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
		CloseHandle(sourceHandle);
		if (error) *error = [NSError errorWithDomain: NSCocoaErrorDomain code: NSFileWriteUnsupportedSchemeError
											userInfo: @{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"Only regular files can be duplicated without replacing an existing destination.", @"Duplicate error for non-regular files."),
			NSFilePathErrorKey: sourceURL.path ?: @"" }];
		return nil;
	}
	NSError *reservationError = nil;
	MADFileReservation *reservation = [[self alloc] initWithDesiredURL:sourceURL uniqueName:YES
														 excludingURL:sourceURL error:&reservationError];
	if (reservation == nil) {
		CloseHandle(sourceHandle);
		if (error) *error = reservationError;
		return nil;
	}
	if (reservation->_volumeSerial == sourceInfo.dwVolumeSerialNumber &&
		reservation->_fileIndexHigh == sourceInfo.nFileIndexHigh &&
		reservation->_fileIndexLow == sourceInfo.nFileIndexLow) {
		CloseHandle(sourceHandle);
		[reservation cancel];
		if (error) *error = MADReservationCopyFailure(sourceURL);
		return nil;
	}
	uint8_t buffer[65536];
	BOOL copied = YES;
	NSError *copyError = nil;
	for (;;) {
		DWORD got = 0;
		if (!ReadFile(sourceHandle, buffer, sizeof(buffer), &got, NULL)) {
			copied = NO;
			copyError = MADReservationCopyFailure(sourceURL);
			break;
		}
		if (got == 0) break;
		DWORD offset = 0;
		while (offset < got) {
			DWORD put = 0;
			if (!WriteFile(reservation->_handle, buffer + offset, got - offset, &put, NULL) || put == 0) {
				copied = NO;
				copyError = MADReservationCopyFailure(sourceURL);
				break;
			}
			offset += put;
		}
		if (!copied) break;
	}
	if (copied) {
		(void)SetFileTime(reservation->_handle, NULL, NULL, &sourceInfo.ftLastWriteTime);
	}
	CloseHandle(sourceHandle);
	if (!copied) {
		[reservation cancel];
		if (error) *error = copyError;
		return nil;
	}
	return reservation;
#else
	const char *path = sourceURL.path.fileSystemRepresentation;
	if (path == NULL) {
		if (error) *error = MADURLReservationError(NSLocalizedString(@"The destination path could not be encoded.", @"Reservation error when a path cannot be encoded."));
		return nil;
	}
	int sourceFD = -1;
	do { sourceFD = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC); } while (sourceFD < 0 && errno == EINTR);
	if (sourceFD < 0) {
		if (error) *error = MADReservationPOSIXSourceError(sourceURL, errno);
		return nil;
	}
	struct stat sourceStat;
	if (fstat(sourceFD, &sourceStat) != 0) {
		int code = errno;
		close(sourceFD);
		if (error) *error = MADReservationPOSIXSourceError(sourceURL, code);
		return nil;
	}
	if (!S_ISREG(sourceStat.st_mode)) {
		close(sourceFD);
		if (error) *error = [NSError errorWithDomain: NSCocoaErrorDomain code: NSFileWriteUnsupportedSchemeError
											userInfo: @{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"Only regular files can be duplicated without replacing an existing destination.", @"Duplicate error for non-regular files."),
			NSFilePathErrorKey: sourceURL.path ?: @"" }];
		return nil;
	}
	NSError *reservationError = nil;
	MADFileReservation *reservation = [[self alloc] initWithDesiredURL:sourceURL uniqueName:YES
														 excludingURL:sourceURL error:&reservationError];
	if (reservation == nil) {
		close(sourceFD);
		if (error) *error = reservationError;
		return nil;
	}
	if (reservation->_device == sourceStat.st_dev && reservation->_inode == sourceStat.st_ino) {
		close(sourceFD);
		[reservation cancel];
		if (error) *error = MADReservationCopyFailure(sourceURL);
		return nil;
	}
	NSError *copyError = nil;
	if (!MADReservationPOSIXCopy(sourceFD, &sourceStat, reservation->_descriptor, sourceURL, &copyError)) {
		close(sourceFD);
		[reservation cancel];
		if (error) *error = copyError;
		return nil;
	}
	close(sourceFD);
	return reservation;
#endif
}

- (BOOL)writeData:(NSData *)data error:(NSError * _Nullable __autoreleasing * _Nullable)error {
#if defined(_WIN32)
	if (_handle == INVALID_HANDLE_VALUE || _finished) {
		if (error) *error = [NSError errorWithDomain: NSCocoaErrorDomain code: NSFileWriteUnknownError
											userInfo: @{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"The file contents could not be prepared.", @"Create error when initial contents cannot be archived.") }];
		return NO;
	}
	LARGE_INTEGER zero;
	zero.QuadPart = 0;
	if (!SetFilePointerEx(_handle, zero, NULL, FILE_BEGIN) || !SetEndOfFile(_handle)) {
		if (error) *error = [NSError errorWithDomain: NSCocoaErrorDomain code: NSFileWriteUnknownError
											userInfo: @{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"The file copy failed while reading or writing.", @"Copy error fallback when no exception reason exists."),
			NSFilePathErrorKey: _desiredURL.path ?: @"" }];
		return NO;
	}
	const uint8_t *bytes = data.bytes;
	NSUInteger remaining = data.length;
	while (remaining > 0) {
		DWORD chunk = remaining > 65536 ? 65536 : (DWORD)remaining;
		DWORD written = 0;
		if (!WriteFile(_handle, bytes, chunk, &written, NULL) || written == 0) {
			if (error) *error = [NSError errorWithDomain: NSCocoaErrorDomain code: NSFileWriteUnknownError
												userInfo: @{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The file copy failed while reading or writing.", @"Copy error fallback when no exception reason exists."),
				NSFilePathErrorKey: _desiredURL.path ?: @"" }];
			return NO;
		}
		bytes += written;
		remaining -= written;
	}
	return YES;
#else
	if (_descriptor < 0 || _finished) {
		if (error) *error = [NSError errorWithDomain: NSCocoaErrorDomain code: NSFileWriteUnknownError
											userInfo: @{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"The file contents could not be prepared.", @"Create error when initial contents cannot be archived.") }];
		return NO;
	}
	if (ftruncate(_descriptor, 0) != 0 || lseek(_descriptor, 0, SEEK_SET) < 0) {
		if (error) *error = MADReservationPOSIXIOError(_desiredURL, errno);
		return NO;
	}
	const uint8_t *bytes = data.bytes;
	NSUInteger remaining = data.length;
	while (remaining > 0) {
		size_t chunk = remaining > 1048576 ? 1048576 : (size_t)remaining;
		ssize_t written = write(_descriptor, bytes, chunk);
		if (written < 0 && errno == EINTR) continue;
		if (written <= 0) {
			if (error) *error = MADReservationCopyFailure(_desiredURL);
			return NO;
		}
		bytes += written;
		remaining -= (NSUInteger)written;
	}
	return YES;
#endif
}

- (BOOL)setFileExtensionHiddenWithError:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (_finished || _stagingURL == nil) {
		if (error) *error = MADReservationErrorWithCode(MADURLFactoryErrorReservationFailed,
			[NSString stringWithFormat: NSLocalizedString(@"The file operation failed: %s.", @"File operation error with POSIX error text."), "invalid reservation state"], _desiredURL);
		return NO;
	}
#if defined(_WIN32)
	if (_handle == INVALID_HANDLE_VALUE) {
		if (error) *error = MADReservationErrorWithCode(MADURLFactoryErrorReservationFailed,
			[NSString stringWithFormat: NSLocalizedString(@"The file operation failed: %s.", @"File operation error with POSIX error text."), "invalid reservation state"], _stagingURL);
		return NO;
	}
#else
	if (_descriptor < 0 || !MADReservationPOSIXStagingMatches(_descriptor, _stagingURL.path)) {
		if (error) *error = MADReservationPOSIXIOError(_stagingURL, EIO);
		return NO;
	}
#endif
	NSError *attributeError = nil;
	BOOL applied = [[NSFileManager defaultManager] setAttributes:@{ NSFileExtensionHidden: @YES }
													ofItemAtPath:_stagingURL.path error:&attributeError];
	if (!applied) {
		if (error) {
			*error = attributeError ?: MADReservationErrorWithCode(MADURLFactoryErrorReservationFailed,
				[NSString stringWithFormat: NSLocalizedString(@"The file operation failed: %s.", @"File operation error with POSIX error text."), "attribute update failed"], _stagingURL);
		}
		return NO;
	}
	return YES;
}

- (nullable NSURL *)publishWithError:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (_finished || _desiredURL == nil) {
		if (error) *error = MADURLReservationError([NSString stringWithFormat: NSLocalizedString(@"The file operation failed: %s.", @"File operation error with POSIX error text."), "invalid reservation state"]);
		return nil;
	}
	NSInteger maximum = _uniqueName ? 100000 : 1;
	for (NSInteger counter = 0; counter < maximum; counter++) {
		NSURL *candidate = _uniqueName ? MADURLUniqueCandidate(_desiredURL, counter) : _desiredURL;
		if (candidate == nil) break;
		if (_uniqueName && _excludedURL != nil && MADReservationPathsMatch(candidate, _excludedURL)) continue;
#if defined(_WIN32)
		if (_handle == INVALID_HANDLE_VALUE) {
			if (error) *error = MADReservationErrorWithCode(MADURLFactoryErrorReservationFailed,
				[NSString stringWithFormat: NSLocalizedString(@"The file operation failed: %s.", @"File operation error with POSIX error text."), "invalid reservation state"], candidate);
			[self cancel];
			return nil;
		}
		DWORD code = 0;
		if (MADReservationWindowsRename(_handle, candidate, &code)) {
			CloseHandle(_handle);
			_handle = INVALID_HANDLE_VALUE;
			_stagingURL = nil;
			_finished = YES;
			return candidate;
		}
		if (code == ERROR_ALREADY_EXISTS || code == ERROR_FILE_EXISTS) {
			if (!_uniqueName) {
				if (error) *error = MADReservationAlreadyExistsError(candidate);
				[self cancel];
				return nil;
			}
			continue;
		}
		if (error) *error = MADReservationWindowsError(candidate, code, nil);
		[self cancel];
		return nil;
#else
		if (_descriptor < 0 || !MADReservationPOSIXStagingMatches(_descriptor, _stagingURL.path)) {
			if (error) *error = MADReservationPOSIXIOError(candidate, EIO);
			[self cancel];
			return nil;
		}
		BOOL alreadyExists = NO;
		if (MADReservationPOSIXPublish(_descriptor, _stagingURL.path, candidate, &alreadyExists) == 0) {
			close(_descriptor);
			_descriptor = -1;
			_stagingURL = nil;
			_finished = YES;
			return candidate;
		}
		int code = errno;
		if (alreadyExists) {
			if (!_uniqueName) {
				if (error) *error = MADReservationAlreadyExistsError(candidate);
				[self cancel];
				return nil;
			}
			continue;
		}
		if (error) *error = MADReservationPOSIXIOError(candidate, code);
		[self cancel];
		return nil;
#endif
	}
	if (error) {
		*error = (maximum == 1)
			? MADReservationErrorWithCode(MADURLFactoryErrorInvalidPath,
				NSLocalizedString(@"A file destination path is required.", @"Reservation error when no file path is supplied."), _desiredURL)
			: MADReservationErrorWithCode(MADURLFactoryErrorTooManyCollisions, MADURLNoFreeFilenameMessage(), _desiredURL);
	}
	[self cancel];
	return nil;
}

- (void)cancel {
	if (_finished) return;
	_finished = YES;
#if defined(_WIN32)
	if (_handle != INVALID_HANDLE_VALUE) {
		MADReservationWindowsMarkDeleted(_handle);
		CloseHandle(_handle);
		_handle = INVALID_HANDLE_VALUE;
	}
#else
	if (_descriptor >= 0) {
		NSString *stagingPath = _stagingURL.path;
		if (stagingPath.length > 0 && MADReservationPOSIXStagingMatches(_descriptor, stagingPath)) {
			const char *path = stagingPath.fileSystemRepresentation;
			if (path != NULL) unlink(path);
		}
		close(_descriptor);
		_descriptor = -1;
	}
#endif
	_stagingURL = nil;
	_excludedURL = nil;
}

@end
