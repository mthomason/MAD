//
//  NSURL+CommonURLs.m
//  MADFileManager
//
//  Created by Michael Thomason on 5/31/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADURLFactory.h"
#import "MADSHA256.h"
#import "MADFileSystemPath.h"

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

+ (NSURL *)newURLForApplicationSupportBaseDirectoryForGroupIdentifier:(NSString *)groupIdentifier {
#if defined(__APPLE__) && TARGET_OS_IPHONE
	NSURL *groupURL = [[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:groupIdentifier ?: @""];
	if (groupURL != nil) {
		return [groupURL URLByAppendingPathComponent:MADPathComponentAppSupport isDirectory:YES];
	}
#endif
	(void)groupIdentifier;
	return [MADURLFactory newURLForLocalApplicationSupportDirectory];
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

#pragma mark - Purpose-specific locations and naming

static BOOL MADURLPurposeValid(NSString *purpose) {
	if (purpose.length == 0 || purpose.length > 24) return NO;
	for (NSUInteger i = 0; i < purpose.length; i++) {
		unichar c = [purpose characterAtIndex:i];
		if (!((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9') || c == '-')) return NO;
	}
	return YES;
}

static BOOL MADURLIdentifierValid(NSString *identifier) {
	if (identifier.length == 0 || identifier.length > 128) return NO;
	if ([identifier isEqualToString:@"."] || [identifier isEqualToString:@".."]) return NO;
	for (NSUInteger i = 0; i < identifier.length; i++) {
		unichar c = [identifier characterAtIndex:i];
		BOOL okay = (c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
			(c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.';
		if (!okay) return NO;
	}
	return YES;
}

static NSString * _Nullable MADURLTemporaryRootPath(void) {
	return [MADURLFactory newURLLocalTemporaryDirectory].path;
}

static NSString * _Nullable MADURLRecoveryOverridePath(void) {
	NSString *override = MADURLEnvironmentValue(@"MAD_RECOVERY_DIR");
	if (override.length > 0 && MADURLAbsolutePath(override)) return override;
	return nil;
}

+ (NSString *)sanitizedTemporaryPurpose:(NSString *)purpose {
	NSString *lower = purpose.lowercaseString ?: @"";
	NSMutableString *clean = [NSMutableString stringWithCapacity:MIN(lower.length, (NSUInteger)24)];
	for (NSUInteger i = 0; i < lower.length && clean.length < 24; i++) {
		unichar c = [lower characterAtIndex:i];
		if ((c >= 'a' && c <= 'z') || (c >= '0' && c <= '9')) {
			[clean appendFormat:@"%C", c];
		} else if (c == '-' || c == '_' || c == ' ') {
			if (clean.length > 0 && [clean characterAtIndex:clean.length - 1] != '-') {
				[clean appendString:@"-"];
			}
		}
	}
	while (clean.length > 0 && [clean characterAtIndex:clean.length - 1] == '-') {
		[clean deleteCharactersInRange:NSMakeRange(clean.length - 1, 1)];
	}
	return clean.length > 0 ? clean : @"workspace";
}

+ (nullable NSURL *)newURLForTemporaryDirectoryWithPurpose:(NSString *)purpose
												identifier:(NSString *)identifier {
	// The workspace-facing purpose goes through the same sanitizer the
	// workspace API has always applied; a purpose that sanitizes to empty is
	// still rejected by the caller's validation, while an already-clean purpose
	// such as "run" or "verified-ca" is used as supplied.
	if (purpose.length == 0) return nil;
	NSString *clean = [self sanitizedTemporaryPurpose:purpose];
	if (!MADURLPurposeValid(clean) || !MADURLIdentifierValid(identifier)) return nil;
	NSString *root = MADURLTemporaryRootPath();
	if (root.length == 0) return nil;
	NSString *name = [NSString stringWithFormat:@"mad-%@-%@", clean, identifier];
	return [[NSURL fileURLWithPath:root isDirectory:YES] URLByAppendingPathComponent:name isDirectory:YES];
}

+ (nullable NSURL *)newURLForTemporaryFileWithPurpose:(NSString *)purpose
										   identifier:(NSString *)identifier
										pathExtension:(nullable NSString *)pathExtension {
	if (purpose.length == 0) return nil;
	NSString *clean = [self sanitizedTemporaryPurpose:purpose];
	if (!MADURLPurposeValid(clean) || !MADURLIdentifierValid(identifier)) return nil;
	if (pathExtension.length > 0) {
		if (pathExtension.length > 16 || !MADURLIdentifierValid(pathExtension) ||
			[pathExtension rangeOfString:@"."].location != NSNotFound) return nil;
	}
	NSString *root = MADURLTemporaryRootPath();
	if (root.length == 0) return nil;
	NSString *name = [NSString stringWithFormat:@"mad-%@-%@", clean, identifier];
	if (pathExtension.length > 0) name = [name stringByAppendingPathExtension:pathExtension];
	return [[NSURL fileURLWithPath:root isDirectory:YES] URLByAppendingPathComponent:name isDirectory:NO];
}

+ (nullable NSURL *)newURLForSessionCacheDirectoryWithIdentifier:(NSString *)identifier {
	return [self newURLForTemporaryDirectoryWithPurpose:@"session" identifier:identifier];
}

+ (nullable NSURL *)newURLForPDFPreviewFile {
	NSString *root = MADURLTemporaryRootPath();
	if (root.length == 0) return nil;
	return [[NSURL fileURLWithPath:root isDirectory:YES] URLByAppendingPathComponent:@"preview.pdf" isDirectory:NO];
}

+ (NSString *)macDesignerCacheSubdirectoryName { return @"mac-designer"; }

+ (BOOL)isTemporarySessionCacheDirectoryURL:(NSURL *)directoryURL {
	if (directoryURL == nil || !directoryURL.isFileURL) return NO;
	NSString *path = directoryURL.path;
	NSString *name = path.lastPathComponent;
	if (![name hasPrefix:@"mad-session-"] && ![name hasPrefix:@"mad-mac-designer-"]) return NO;
	NSString *temporary = MADURLTemporaryRootPath();
	if (temporary.length == 0) return NO;
	NSString *logicalPath = MADFileSystemLogicalPath(path);
	NSString *logicalRoot = MADFileSystemLogicalPath(temporary);
#if defined(_WIN32)
	logicalPath = [logicalPath stringByReplacingOccurrencesOfString:@"/" withString:@"\\"];
	logicalRoot = [logicalRoot stringByReplacingOccurrencesOfString:@"/" withString:@"\\"];
#endif
	while (logicalRoot.length > 1 &&
		   ([logicalRoot hasSuffix:@"/"] || [logicalRoot hasSuffix:@"\\"])) {
		logicalRoot = [logicalRoot substringToIndex: logicalRoot.length - 1];
	}
	if (logicalRoot.length == 0 || logicalPath.length <= logicalRoot.length) return NO;
	NSString *separator = @"/";
#if defined(_WIN32)
	logicalPath = logicalPath.lowercaseString;
	logicalRoot = logicalRoot.lowercaseString;
	separator = @"\\";
#endif
	NSString *prefix = [logicalRoot hasSuffix:separator] ? logicalRoot : [logicalRoot stringByAppendingString:separator];
	return [logicalPath hasPrefix: prefix];
}

+ (nullable NSURL *)newURLForVerifiedSnapshotDirectoryWithIdentifier:(NSString *)identifier {
	return [self newURLForTemporaryDirectoryWithPurpose:@"verified" identifier:identifier];
}

+ (nullable NSURL *)newURLForVerifiedTrustBundleDirectoryWithIdentifier:(NSString *)identifier {
	return [self newURLForTemporaryDirectoryWithPurpose:@"verified-ca" identifier:identifier];
}

+ (NSString *)verifiedTrustBundleFileName {
	return @"ca.pem";
}

+ (BOOL)isVerifiedTrustBundleDirectoryURL:(NSURL *)directoryURL {
	if (directoryURL == nil || !directoryURL.isFileURL) return NO;
	NSString *root = MADURLTemporaryRootPath();
	if (root.length == 0) return NO;
	NSURL *parent = [directoryURL URLByDeletingLastPathComponent];
	if (parent == nil) return NO;
	if (!MADFileSystemPathsEqual(parent.path, root)) return NO;
	return [directoryURL.path.lastPathComponent hasPrefix:@"mad-verified-ca-"];
}

+ (NSString *)temporaryWorkspaceDatabaseFileName {
	return @"rows.sqlite3";
}

+ (NSURL *)newURLForLocalRecoveryDirectory {
	NSString *override = MADURLRecoveryOverridePath();
	if (override != nil) return [NSURL fileURLWithPath:override isDirectory:YES];
#if defined(_WIN32)
	NSString *known = nil;
	wchar_t *widePath = MADWinCopyLocalAppDataPath();
	if (widePath != NULL) {
		known = [[NSString alloc] initWithCharacters:widePath length:wcslen(widePath)];
		free(widePath);
	}
	NSString *legacy = MADURLEnvironmentValue(@"LOCALAPPDATA");
	if (legacy.length > 0 && !MADURLAbsolutePath(legacy)) legacy = nil;
	if (known.length > 0) {
		return [[NSURL fileURLWithPath: known isDirectory: YES]
				URLByAppendingPathComponent: @"MAD Designer/Recovery" isDirectory: YES];
	}
	if (legacy.length > 0) {
		return [[NSURL fileURLWithPath: legacy isDirectory: YES]
				URLByAppendingPathComponent: @"MAD Designer/Recovery" isDirectory: YES];
	}
	return [[NSURL fileURLWithPath: NSHomeDirectory() isDirectory: YES]
			URLByAppendingPathComponent: @"MAD Designer/Recovery" isDirectory: YES];
#elif defined(__linux__)
	// XDG_STATE_HOME must be absolute; a relative value is ignored and the
	// standard per-user fallback is used.
	NSString *base = MADURLEnvironmentValue(@"XDG_STATE_HOME");
	if (base.length == 0 || !MADURLAbsolutePath(base)) {
		// GNUstep's NSHomeDirectory() uses the account database rather than
		// HOME; honour an absolute HOME first so isolated automation reaches
		// the standard per-user state fallback inside its own namespace.
		NSString *home = MADURLEnvironmentValue(@"HOME");
		if (home.length == 0 || !MADURLAbsolutePath(home)) home = NSHomeDirectory();
		base = [home stringByAppendingPathComponent: @".local/state"];
	}
	return [[NSURL fileURLWithPath: base isDirectory: YES]
			URLByAppendingPathComponent: @"mad/recovery" isDirectory: YES];
#else
	NSArray<NSString *> *paths = NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
																	 NSUserDomainMask, YES);
	NSString *base = paths.firstObject ?: NSHomeDirectory();
	return [[NSURL fileURLWithPath: base isDirectory: YES]
			URLByAppendingPathComponent: @"MAD Designer/Recovery" isDirectory: YES];
#endif
}

+ (nullable NSURL *)newURLForLegacyLocalRecoveryDirectory {
	if (MADURLRecoveryOverridePath() != nil) return nil;
#if defined(_WIN32)
	NSString *legacy = MADURLEnvironmentValue(@"LOCALAPPDATA");
	if (legacy.length == 0 || !MADURLAbsolutePath(legacy)) return nil;
	return [[NSURL fileURLWithPath: legacy isDirectory: YES]
			URLByAppendingPathComponent: @"MAD Designer/Recovery" isDirectory: YES];
#else
	return nil;
#endif
}

+ (NSString *)recoverySessionMetadataFileName { return @"session.json"; }
+ (NSString *)recoveryOwnerFileName { return @"owner.json"; }
+ (NSString *)recoveryOwnerLockFileName { return @".owner.lock"; }
+ (NSString *)recoveryDiscardMarkerFileName { return @".discard"; }
+ (NSString *)recoveryCheckpointFileNameWithSequence:(NSUInteger)sequence {
	return [NSString stringWithFormat:@"checkpoint-%lu.mad", (unsigned long)sequence];
}
+ (NSString *)recoveryRevisionFileNameWithSequence:(NSUInteger)sequence {
	return [NSString stringWithFormat:@"checkpoint-%lu.revision", (unsigned long)sequence];
}
+ (NSString *)recoveryCheckpointStagingFileNameWithIdentifier:(NSString *)identifier {
	return [NSString stringWithFormat:@".checkpoint-%@.mad", identifier ?: @""];
}

+ (NSArray<NSString *> *)protectedSystemContainerPaths {
	NSMutableArray<NSString *> *protected = [NSMutableArray array];
	void (^add)(NSString *) = ^(NSString *path) {
		if (path.length > 0) [protected addObject:path];
	};
	add(NSHomeDirectory());
	add([MADURLFactory newURLLocalTemporaryDirectory].path);
	add([MADURLFactory newURLForLocalCacheDirectory].path);
	add([NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) firstObject]);
	add([NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) firstObject]);
	add([NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject]);
#if defined(_WIN32)
	for (NSString *name in @[@"USERPROFILE", @"APPDATA", @"LOCALAPPDATA", @"TEMP", @"TMP",
							 @"SystemRoot", @"ProgramData", @"SystemDrive"]) {
		add(MADURLEnvironmentValue(name));
	}
	add([NSHomeDirectory() stringByAppendingPathComponent:@"Library"]);
#else
	for (NSString *path in @[@"/tmp", @"/private/tmp", @"/var/tmp", @"/private/var/tmp",
							 @"/Users", @"/Volumes", @"/System", @"/Library", @"/Applications"]) {
		add(path);
	}
#endif
	return protected;
}

+ (nullable NSURL *)newURLForCredentialIndexFileForClientName:(NSString *)clientName {
	if (clientName.length == 0) return nil;
	if ([clientName rangeOfString:@"/"].location != NSNotFound ||
		[clientName rangeOfString:@"\\"].location != NSNotFound ||
		[clientName rangeOfString:@":"].location != NSNotFound) return nil;
	NSString *base = nil;
	NSString *configHome = MADURLEnvironmentValue(@"MAD_CONFIG_HOME");
	if (configHome.length > 0 && MADURLAbsolutePath(configHome)) {
		base = configHome;
	} else {
		NSString *xdgConfigHome = MADURLEnvironmentValue(@"XDG_CONFIG_HOME");
		if (xdgConfigHome.length > 0 && MADURLAbsolutePath(xdgConfigHome)) {
			base = [xdgConfigHome stringByAppendingPathComponent:@"mad"];
		}
	}
#if __APPLE__
	if (base == nil) {
		NSString *applicationSupport =
			[NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
												 NSUserDomainMask, YES) firstObject];
		if (applicationSupport.length == 0) {
			applicationSupport = [NSHomeDirectory() stringByAppendingPathComponent:
								  @"Library/Application Support"];
		}
		base = [applicationSupport stringByAppendingPathComponent:clientName];
	}
#else
	if (base == nil) {
		base = [NSHomeDirectory() stringByAppendingPathComponent:@".config/mad"];
	}
#endif
	if (base.length == 0) return nil;
	NSString *path = [[base stringByAppendingPathComponent:[self credentialIndexDirectoryName]]
					  stringByAppendingPathComponent:[self credentialIndexFileName]];
	return [NSURL fileURLWithPath:path isDirectory:NO];
}

+ (NSString *)credentialIndexDirectoryName {
	return @"credentials-v2";
}

+ (NSString *)credentialIndexFileName {
	return @"index.json";
}

+ (nullable NSURL *)newURLForCredentialIndexStagingFileBesideIndexURL:(NSURL *)indexURL
														   identifier:(NSString *)identifier {
	if (indexURL == nil || indexURL.path.length == 0 || !MADURLIdentifierValid(identifier)) return nil;
	NSString *name = [NSString stringWithFormat:@".%@.%@.tmp", indexURL.path.lastPathComponent, identifier];
	return [[indexURL URLByDeletingLastPathComponent] URLByAppendingPathComponent:name isDirectory:NO];
}

+ (nullable NSURL *)newURLForCredentialIndexLockFileBesideIndexURL:(NSURL *)indexURL {
	if (indexURL == nil || indexURL.path.length == 0) return nil;
	return [NSURL fileURLWithPath:[indexURL.path stringByAppendingString:@".lock"] isDirectory:NO];
}

+ (nullable NSString *)systemCredentialDirectoryPath {
	return MADURLEnvironmentValue(@"CREDENTIALS_DIRECTORY");
}

+ (nullable NSURL *)newURLForSystemCredentialDirectory {
	NSString *value = [self systemCredentialDirectoryPath];
	if (value.length == 0 || !MADURLAbsolutePath(value)) return nil;
	return [NSURL fileURLWithPath:value isDirectory:YES];
}

+ (NSString *)credentialSecretFileNameForSourceName:(NSString *)sourceName {
	NSString *name = sourceName ?: @"";
	NSCharacterSet *unsafe = [NSCharacterSet characterSetWithCharactersInString:@" /\\:."];
	NSString *safe = [[name componentsSeparatedByCharactersInSet:unsafe] componentsJoinedByString:@"-"];
	return [NSString stringWithFormat:@"mad-%@-v1", safe];
}

#pragma mark Sibling staging and archive staging

+ (nullable NSURL *)newStagingSiblingURLBesideURL:(NSURL *)destinationURL
										  purpose:(MADStagingSiblingPurpose)purpose
									   identifier:(NSString *)identifier {
	if (destinationURL == nil || destinationURL.path.length == 0 || !MADURLIdentifierValid(identifier)) return nil;
	NSString *directory = destinationURL.path.stringByDeletingLastPathComponent;
	NSString *leaf = destinationURL.path.lastPathComponent;
	if (directory.length == 0 || leaf.length == 0) return nil;
	NSString *name = nil;
	switch (purpose) {
		case MADStagingSiblingPurposeDocumentBuild:
			name = [NSString stringWithFormat:@".mad-build-%@.mad", identifier]; break;
		case MADStagingSiblingPurposeDocumentApply:
			name = [NSString stringWithFormat:@".mad-apply-%@.mad", identifier]; break;
		case MADStagingSiblingPurposeDocumentCreate:
			name = [NSString stringWithFormat:@".mad-create-%@.mad", identifier]; break;
		case MADStagingSiblingPurposeDocumentLayout:
			name = [NSString stringWithFormat:@".mad-layout-%@.mad", identifier]; break;
		case MADStagingSiblingPurposeDocumentSources:
			name = [NSString stringWithFormat:@".mad-sources-%@.mad", identifier]; break;
		case MADStagingSiblingPurposeDocumentCompose:
			name = [NSString stringWithFormat:@".mad-compose-%@.mad", identifier]; break;
		case MADStagingSiblingPurposeDocumentRun:
			name = [NSString stringWithFormat:@".mad-run-%@.part", identifier]; break;
		case MADStagingSiblingPurposeExportProbe:
			name = [NSString stringWithFormat:@".mad-export-probe-%@", identifier]; break;
		case MADStagingSiblingPurposePDFExport:
			name = [NSString stringWithFormat:@".mad-pdf-%@.part", identifier]; break;
		case MADStagingSiblingPurposeAtomicWrite:
			name = [NSString stringWithFormat:@".mad-write-%@.tmp", identifier]; break;
		default:
			return nil;
	}
	return [[NSURL fileURLWithPath:directory isDirectory:YES] URLByAppendingPathComponent:name isDirectory:NO];
}

+ (nullable NSURL *)newArchiveExtractionStagingURLInDirectory:(NSURL *)directory
												   identifier:(NSString *)identifier {
	if (directory == nil || directory.path.length == 0 || !MADURLIdentifierValid(identifier)) return nil;
	NSString *name = [NSString stringWithFormat:@".mex-%@", identifier.lowercaseString];
	return [directory URLByAppendingPathComponent:name isDirectory:YES];
}

+ (nullable NSURL *)newArchiveBodyStagingURLInDirectory:(NSURL *)directory
											 identifier:(NSString *)identifier {
	if (directory == nil || directory.path.length == 0 || !MADURLIdentifierValid(identifier)) return nil;
	NSString *name = [NSString stringWithFormat:@".madb-%@", identifier.lowercaseString];
	return [directory URLByAppendingPathComponent:name isDirectory:NO];
}

+ (nullable NSURL *)newArchiveOutputStagingURLInDirectory:(NSURL *)directory
											   identifier:(NSString *)identifier {
	if (directory == nil || directory.path.length == 0 || !MADURLIdentifierValid(identifier)) return nil;
	NSString *name = [NSString stringWithFormat:@".mads-%@", identifier.lowercaseString];
	return [directory URLByAppendingPathComponent:name isDirectory:NO];
}

+ (nullable NSURL *)newArchiveBackupStagingURLInDirectory:(NSURL *)directory
											   identifier:(NSString *)identifier {
	if (directory == nil || directory.path.length == 0 || !MADURLIdentifierValid(identifier)) return nil;
	NSString *name = [NSString stringWithFormat:@".mbk-%@", identifier.lowercaseString];
	return [directory URLByAppendingPathComponent:name isDirectory:YES];
}

+ (NSString *)archiveRequirementsFileName { return @"requirements.plist"; }

+ (NSString *)privateStorageStagingFilePrefix { return @".mad-private-"; }
+ (NSString *)privateStorageStagingFileNameWithIdentifier:(NSString *)identifier {
	return [NSString stringWithFormat:@".mad-private-%@.tmp", identifier.lowercaseString];
}

+ (NSString *)fileReservationStagingFileNameWithIdentifier:(NSString *)identifier {
	return [NSString stringWithFormat:@".mad-file-stage-%@.tmp", identifier];
}
+ (NSString *)publicationStableStagingPrefix { return @".mad-stable-"; }
+ (NSString *)publicationPromotePrefix { return @".mad-promote-"; }
+ (NSArray<NSString *> *)managedArtifactFileNameSuffixes {
	return @[@".maddb", @".mdcache", @".madac", @".telemetry.json",
			 @".maddb-journal", @".maddb-wal", @".maddb-shm"];
}

+ (NSString *)exportStagingFileNamePrefix {
	return @".mad-export-";
}

+ (NSString *)exportStagingFileNameSuffix {
	return @".part";
}

static BOOL MADURLExportTokenIsHex(NSString *text, NSUInteger minimumLength, NSUInteger maximumLength) {
	if (text.length < minimumLength || text.length > maximumLength) return NO;
	for (NSUInteger i = 0; i < text.length; i++) {
		unichar c = [text characterAtIndex:i];
		if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'))) return NO;
	}
	return YES;
}

static BOOL MADURLExportPidIsDecimal(NSString *text) {
	if (text.length == 0 || text.length > 12) return NO;
	for (NSUInteger i = 0; i < text.length; i++) {
		unichar c = [text characterAtIndex:i];
		if (c < '0' || c > '9') return NO;
	}
	char *end = NULL;
	long long value = strtoll(text.UTF8String ?: "", &end, 10);
	return end != NULL && *end == '\0' && value > 0;
}

+ (NSString *)exportStagingFileNameWithIdentifier:(NSString *)identifier
								processIdentifier:(long long)processIdentifier
								 processStartToken:(NSString *)processStartToken {
	// Compact private sibling: the 36-character publication UUID is gone; the
	// owner identity (pid + an 8-hex prefix of the boot/start token) remains for
	// stale-file reclamation, and the 16-hex random identifier keeps concurrent
	// reservations distinct.  Callers retry with a fresh identifier on EEXIST.
	if (!MADURLIdentifierValid(identifier) || processIdentifier <= 0 || processStartToken.length == 0) return nil;
	NSString *tokenPrefix = processStartToken.lowercaseString;
	if (tokenPrefix.length > 8) tokenPrefix = [tokenPrefix substringToIndex:8];
	return [NSString stringWithFormat:@".mad-export-%lld-%@-%@.part",
			processIdentifier, tokenPrefix, identifier.lowercaseString];
}

static BOOL MADPublicationTokenIsUUIDStringForPolicy(NSString *token);

+ (BOOL)parseExportStagingFileName:(NSString *)name
				 processIdentifier:(long long *)processIdentifier
				 processStartToken:(NSString **)processStartToken {
	if (processIdentifier != NULL) *processIdentifier = 0;
	if (processStartToken != NULL) *processStartToken = nil;
	NSString *prefix = [self exportStagingFileNamePrefix];
	NSString *suffix = [self exportStagingFileNameSuffix];
	if (![name hasPrefix:prefix] || ![name hasSuffix:suffix] ||
		name.length <= prefix.length + suffix.length) return NO;
	NSString *middle = [name substringWithRange:NSMakeRange(prefix.length,
		name.length - prefix.length - suffix.length)];
	// Historical form: <uuid36>-<pid>-<token16>.
	if (middle.length >= 36 + 1 + 1 + 1 + 16) {
		NSString *uuid = [middle substringToIndex:36];
		if (MADPublicationTokenIsUUIDStringForPolicy(uuid) &&
			[middle characterAtIndex:36] == '-') {
			NSString *rest = [middle substringFromIndex:37];
			NSRange lastDash = [rest rangeOfString:@"-" options:NSBackwardsSearch];
			if (lastDash.location != NSNotFound && lastDash.location > 0 &&
				lastDash.location + 1 < rest.length) {
				NSString *pidText = [rest substringToIndex:lastDash.location];
				NSString *token = [rest substringFromIndex:lastDash.location + 1];
				if (MADURLExportPidIsDecimal(pidText) && MADURLExportTokenIsHex(token, 16, 16)) {
					if (processIdentifier != NULL) {
						*processIdentifier = strtoll(pidText.UTF8String ?: "", NULL, 10);
					}
					if (processStartToken != NULL) *processStartToken = token.lowercaseString;
					return YES;
				}
			}
		}
	}
	// Compact form: <pid>-<token8>-<identifier16>
	NSRange firstDash = [middle rangeOfString:@"-"];
	if (firstDash.location == NSNotFound) return NO;
	NSString *pidText = [middle substringToIndex:firstDash.location];
	NSString *rest = [middle substringFromIndex:firstDash.location + 1];
	NSRange secondDash = [rest rangeOfString:@"-"];
	if (secondDash.location == NSNotFound) return NO;
	NSString *token = [rest substringToIndex:secondDash.location];
	NSString *identifier = [rest substringFromIndex:secondDash.location + 1];
	if (!MADURLExportPidIsDecimal(pidText) ||
		!MADURLExportTokenIsHex(token, 8, 8) ||
		!MADURLExportTokenIsHex(identifier, 16, 16)) return NO;
	if (processIdentifier != NULL) {
		*processIdentifier = strtoll(pidText.UTF8String ?: "", NULL, 10);
	}
	if (processStartToken != NULL) *processStartToken = token.lowercaseString;
	return YES;
}

static BOOL MADPublicationTokenIsUUIDStringForPolicy(NSString *token) {
	if (token.length != 36) return NO;
	for (NSUInteger index = 0; index < 36; index++) {
		unichar c = [token characterAtIndex:index];
		if (index == 8 || index == 13 || index == 18 || index == 23) {
			if (c != '-') return NO;
		} else if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'))) {
			return NO;
		}
	}
	return YES;
}

#pragma mark Publication and cache names

+ (NSString *)publicationManifestFileName { return @"generation.json"; }
+ (NSString *)publicationFormatFileName { return @"publication-format.json"; }
+ (NSString *)publicationLockFileName { return @".publication.lock"; }
+ (NSString *)publicationParameterKeyFileName { return @".publication-param.key"; }

+ (NSString *)publicationStageLeasePrefix { return @".mad-stage-"; }
+ (NSString *)publicationStageLeaseFileNameWithGeneration:(NSString *)generation {
	return [[self publicationStageLeasePrefix] stringByAppendingString:generation ?: @""];
}
+ (NSString *)publicationPinPrefix { return @".mad-serve-pin-"; }
+ (NSString *)publicationPinFileNameWithGeneration:(NSString *)generation
								 processIdentifier:(long long)processIdentifier
											 owner:(NSString *)owner {
	return [NSString stringWithFormat:@"%@%@-%lld-%@",
			[self publicationPinPrefix], generation ?: @"", processIdentifier, owner ?: @""];
}
+ (NSString *)publicationStableStagingFileNameWithGeneration:(NSString *)generation
												  identifier:(NSString *)identifier {
	return [[[self publicationStableStagingPrefix] stringByAppendingFormat:@"%@-%@.tmp",
			 generation ?: @"", identifier ?: @""] copy];
}
+ (NSString *)publicationReceiptStagingPrefix { return @".mad-receipt-"; }
+ (NSString *)publicationReceiptStagingFileNameWithPublicationIdentifier:(NSString *)publicationIdentifier
													   processIdentifier:(long long)processIdentifier {
	return [[self publicationReceiptStagingPrefix] stringByAppendingFormat:@"%@-%lld.tmp",
			publicationIdentifier ?: @"", processIdentifier];
}
+ (NSString *)composerScratchRowFileNameWithIdentifier:(NSString *)identifier {
	return [NSString stringWithFormat:@"%@-composer.maddb", identifier ?: @""];
}
+ (NSString *)resultRowFileNameWithGeneration:(NSString *)generation {
	return [(generation ?: @"") stringByAppendingPathExtension:@"maddb"];
}
+ (NSString *)resultColumnMapFileNameWithGeneration:(NSString *)generation {
	return [(generation ?: @"") stringByAppendingPathExtension:@"mdcache"];
}
+ (NSString *)resultTelemetryFileNameWithGeneration:(NSString *)generation {
	return [(generation ?: @"") stringByAppendingString:@".telemetry.json"];
}
+ (NSArray<NSString *> *)resultDatabaseSidecarFileNamesWithGeneration:(NSString *)generation {
	NSString *row = [self resultRowFileNameWithGeneration:generation];
	return @[[row stringByAppendingString:@"-journal"],
			 [row stringByAppendingString:@"-wal"],
			 [row stringByAppendingString:@"-shm"]];
}

+ (NSString *)layoutCacheFileNameWithIdentifier:(NSUInteger)layoutIdentifier
										   side:(NSString *)side
									   sizeText:(NSString *)sizeText
									 generation:(nullable NSString *)generation {
	NSString *base = [[NSString alloc] initWithFormat:@"%lu%@%@",
					  (unsigned long)layoutIdentifier, side ?: @"", sizeText ?: @""];
	if (generation.length > 0) {
		return [[NSString alloc] initWithFormat:@"%@_%@", base, generation];
	}
	return base;
}

+ (NSString *)layoutCacheLegacyFileNameWithBaseIdentifier:(NSString *)baseIdentifier {
	return [(baseIdentifier ?: @"") stringByAppendingPathExtension:@"madac"];
}

+ (NSString *)layoutCacheVersionedFileNameWithBaseIdentifier:(NSString *)baseIdentifier
											  identityDigest:(NSString *)digest {
	NSString *base = [NSString stringWithFormat:@"%@_v2_%@", baseIdentifier ?: @"", digest ?: @""];
	return [base stringByAppendingPathExtension:@"madac"];
}

+ (NSArray<NSString *> *)sqliteSidecarSuffixes {
	return @[@"-journal", @"-wal", @"-shm"];
}

+ (NSString *)workingCopyDirectoryName { return @"WorkingCopy"; }
+ (NSString *)headlessDocumentDirectoryName { return @"Document.mada"; }
+ (NSString *)cliDocumentDirectoryName { return @"Contents"; }
+ (NSString *)storeContentDirectoryName { return @"StoreContent"; }
+ (NSString *)portableStoreFileName { return @"store.sqlite"; }
+ (NSString *)documentMetadataFileName { return @"meta.plist"; }
+ (NSString *)cliLegacyStoreFileName { return @"analyitics"; }
+ (NSString *)additionalContentDirectoryName { return @"AdditionalContent"; }

#pragma mark Canonical document identity

#if defined(_WIN32)
static NSString *MADURLCanonicalWindowsPath(NSString *path) {
	if (path.length == 0) return path;
	wchar_t *wide = MADWinLongPathCopy(path);
	if (wide == NULL) return path;
	NSString *resolved = nil;
	HANDLE handle = CreateFileW(wide, FILE_READ_ATTRIBUTES,
								FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
								NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
	if (handle != INVALID_HANDLE_VALUE) {
		DWORD needed = GetFinalPathNameByHandleW(handle, NULL, 0,
			FILE_NAME_NORMALIZED | VOLUME_NAME_DOS);
		if (needed > 0) {
			wchar_t *buffer = calloc((size_t)needed + 2, sizeof(wchar_t));
			if (buffer != NULL) {
				DWORD length = GetFinalPathNameByHandleW(handle, buffer, needed + 2,
					FILE_NAME_NORMALIZED | VOLUME_NAME_DOS);
				if (length > 0 && length <= needed + 1) {
					resolved = MADWinLogicalPathFromWide(buffer, length);
				}
				free(buffer);
			}
		}
		CloseHandle(handle);
	}
	if (resolved.length == 0) {
		DWORD needed = GetFullPathNameW(wide, 0, NULL, NULL);
		if (needed > 0) {
			size_t capacity = (size_t)needed + 2;
			wchar_t *buffer = calloc(capacity, sizeof(wchar_t));
			if (buffer != NULL) {
				DWORD length = GetFullPathNameW(wide, (DWORD)capacity, buffer, NULL);
				if (length > 0 && length < capacity) {
					DWORD longNeeded = GetLongPathNameW(buffer, NULL, 0);
					if (longNeeded > 0) {
						wchar_t *longBuffer = calloc((size_t)longNeeded + 2, sizeof(wchar_t));
						if (longBuffer != NULL) {
							DWORD longLength = GetLongPathNameW(buffer, longBuffer, longNeeded + 2);
							if (longLength > 0) {
								resolved = MADWinLogicalPathFromWide(longBuffer, longLength);
							}
							free(longBuffer);
						}
					}
					if (resolved.length == 0) {
						resolved = MADWinLogicalPathFromWide(buffer, length);
					}
				}
				free(buffer);
			}
		}
	}
	free(wide);
	if (resolved.length == 0) return path;
	return resolved;
}
#else
static NSString *MADURLToggleASCIICase(NSString *component) {
	const char *bytes = component.UTF8String;
	if (bytes == NULL) return component;
	NSMutableData *data = [NSMutableData dataWithBytes: bytes length: strlen(bytes)];
	uint8_t *mutableBytes = data.mutableBytes;
	for (NSUInteger index = 0; index < data.length; index++) {
		uint8_t c = mutableBytes[index];
		if (c >= 'a' && c <= 'z') {
			mutableBytes[index] = (uint8_t)(c - 'a' + 'A');
			return [[NSString alloc] initWithData: data encoding: NSUTF8StringEncoding] ?: component;
		}
		if (c >= 'A' && c <= 'Z') {
			mutableBytes[index] = (uint8_t)(c - 'A' + 'a');
			return [[NSString alloc] initWithData: data encoding: NSUTF8StringEncoding] ?: component;
		}
	}
	return component;
}

static int MADURLProbeCaseComponent(NSString *existing) {
	NSString *component = existing.lastPathComponent;
	NSString *toggled = MADURLToggleASCIICase(component);
	if ([toggled isEqualToString: component]) return -1;
	NSString *alternate = [existing.stringByDeletingLastPathComponent
		stringByAppendingPathComponent: toggled];
	struct stat originalInfo, alternateInfo;
	if (stat(existing.fileSystemRepresentation, &originalInfo) == 0 &&
		stat(alternate.fileSystemRepresentation, &alternateInfo) == 0) {
		return (originalInfo.st_dev == alternateInfo.st_dev &&
				originalInfo.st_ino == alternateInfo.st_ino) ? 1 : 0;
	}
	return 0;
}

static BOOL MADURLDeviceForPath(NSString *path, dev_t *outDevice) {
	struct stat info;
	if (path.length == 0 || stat(path.fileSystemRepresentation, &info) != 0) return NO;
	if (outDevice != NULL) *outDevice = info.st_dev;
	return YES;
}

static BOOL MADURLVolumeIsCaseInsensitive(NSString *path) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSString *existing = path;
	while (existing.length > 1 && ![fileManager fileExistsAtPath: existing]) {
		NSString *parent = existing.stringByDeletingLastPathComponent;
		if (parent.length == 0 || [parent isEqualToString: existing]) return NO;
		existing = parent;
	}
	BOOL existingIsDirectory = NO;
	[fileManager fileExistsAtPath: existing isDirectory: &existingIsDirectory];
	NSString *directory = existingIsDirectory ? existing : existing.stringByDeletingLastPathComponent;
	dev_t targetDevice = 0;
	if (!MADURLDeviceForPath(directory, &targetDevice)) return NO;
	while (directory.length > 1) {
		NSString *parent = directory.stringByDeletingLastPathComponent;
		if (parent.length == 0 || [parent isEqualToString: directory]) break;
		dev_t parentDevice = 0;
		if (!MADURLDeviceForPath(parent, &parentDevice) || parentDevice != targetDevice) break;
		int probe = MADURLProbeCaseComponent(directory);
		if (probe >= 0) return probe == 1;
		directory = parent;
	}
	if (!existingIsDirectory) {
		NSString *fileParent = existing.stringByDeletingLastPathComponent;
		dev_t fileParentDevice = 0;
		if (MADURLDeviceForPath(fileParent, &fileParentDevice) &&
			fileParentDevice == targetDevice) {
			int probe = MADURLProbeCaseComponent(existing);
			if (probe >= 0) return probe == 1;
		}
	}
	return NO;
}

static NSString *MADURLCanonicalPosixPath(NSString *path) {
	if (path.length == 0) return path;
	char resolved[PATH_MAX];
	if (realpath(path.fileSystemRepresentation, resolved) != NULL) {
		NSString *canonical = [NSString stringWithUTF8String: resolved] ?: path;
		return MADURLVolumeIsCaseInsensitive(canonical) ? canonical.lowercaseString : canonical;
	}
	NSMutableArray<NSString *> *tail = [NSMutableArray array];
	NSString *existing = path;
	while (existing.length > 1) {
		NSString *parent = existing.stringByDeletingLastPathComponent;
		NSString *last = existing.lastPathComponent;
		if (parent.length == 0 || [parent isEqualToString: existing]) break;
		if ([[NSFileManager defaultManager] fileExistsAtPath: existing]) break;
		if (last.length > 0) [tail insertObject: last atIndex: 0];
		existing = parent;
	}
	NSString *canonical = existing;
	if (realpath(existing.fileSystemRepresentation, resolved) != NULL) {
		canonical = [NSString stringWithUTF8String: resolved] ?: existing;
	}
	for (NSString *component in tail) {
		canonical = [canonical stringByAppendingPathComponent: component];
	}
	return MADURLVolumeIsCaseInsensitive(canonical) ? canonical.lowercaseString : canonical;
}
#endif

+ (NSString *)canonicalIdentityPathForDocumentURL:(NSURL *)documentURL {
	if (documentURL == nil) return @"";
	NSString *path = documentURL.standardizedURL.path;
	if (path.length == 0) path = documentURL.path;
	if (path.length == 0) return documentURL.absoluteString ?: @"";
#if defined(_WIN32)
	// Windows accepts both separators and compares paths case-insensitively.  The
	// same file reached as `C:/Reports/Sales.mad`, `C:\Reports\Sales.mad`, a
	// different case, a short 8.3 path or a link must name one cache and one
	// publication.
	path = MADURLCanonicalWindowsPath(path);
	path = [path stringByReplacingOccurrencesOfString: @"/" withString: @"\\"];
	path = path.lowercaseString;
#else
	path = MADURLCanonicalPosixPath(path);
#endif
	return path.length > 0 ? path : (documentURL.absoluteString ?: @"");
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
			NSString *name = [MADURLFactory fileReservationStagingFileNameWithIdentifier:NSUUID.UUID.UUIDString];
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
			NSString *name = [MADURLFactory fileReservationStagingFileNameWithIdentifier:NSUUID.UUID.UUIDString];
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
