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
#import <Foundation/NSArray.h>
#import <Foundation/NSData.h>
#import <Foundation/NSString.h>
#import <Foundation/NSURL.h>
#include <errno.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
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
	if (desiredURL == nil || desiredURL.path.length == 0) {
		if (error) *error = MADURLReservationError(NSLocalizedString(@"A file destination path is required.", @"Reservation error when no file path is supplied."));
		return nil;
	}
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
	for (NSInteger counter = 0; counter < 100000; counter++) {
		NSURL *candidate = MADURLUniqueCandidate(desiredURL, counter);
		if (candidate == nil) break;
		wchar_t *wide = MADWinWidePath(candidate.path);
		if (wide == NULL) {
			LocalFree(descriptor);
			MADWinIdentityFree(&identity);
			if (error) *error = MADURLReservationError(NSLocalizedString(@"The destination path could not be encoded.", @"Reservation error when a path cannot be encoded."));
			return nil;
		}
		HANDLE handle = CreateFileW(wide, GENERIC_WRITE, 0, &attributes, CREATE_NEW,
								   FILE_ATTRIBUTE_NORMAL, NULL);
		DWORD code = handle == INVALID_HANDLE_VALUE ? GetLastError() : 0;
		free(wide);
		if (handle != INVALID_HANDLE_VALUE) {
			CloseHandle(handle);
			LocalFree(descriptor);
			MADWinIdentityFree(&identity);
			return candidate;
		}
		if (code == ERROR_FILE_EXISTS || code == ERROR_ALREADY_EXISTS) continue;
		LocalFree(descriptor);
		MADWinIdentityFree(&identity);
		if (error) *error = [NSError errorWithDomain: MADURLFactoryErrorDomain
												code: MADURLFactoryErrorReservationFailed
											userInfo: @{ NSLocalizedDescriptionKey:
			[NSString stringWithFormat: NSLocalizedString(@"The file could not be reserved (Windows error %lu).", @"Reservation error with Windows error code."), (unsigned long)code] }];
		return nil;
	}
	LocalFree(descriptor);
	MADWinIdentityFree(&identity);
	if (error) *error = [NSError errorWithDomain: MADURLFactoryErrorDomain
											code: MADURLFactoryErrorTooManyCollisions
										userInfo: @{ NSLocalizedDescriptionKey: MADURLNoFreeFilenameMessage() }];
	return nil;
#else
	for (NSInteger counter = 0; counter < 100000; counter++) {
		NSURL *candidate = MADURLUniqueCandidate(desiredURL, counter);
		if (candidate == nil) break;
		const char *path = candidate.path.fileSystemRepresentation;
		if (path == NULL) break;
		int descriptor = -1;
		do {
			descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
		} while (descriptor < 0 && errno == EINTR);
		if (descriptor >= 0) {
			if (fchmod(descriptor, 0600) != 0) {
				int code = errno;
				close(descriptor);
				unlink(path);
				if (error) *error = [NSError errorWithDomain: MADURLFactoryErrorDomain
														code: MADURLFactoryErrorReservationFailed
													userInfo: @{ NSLocalizedDescriptionKey:
					[NSString stringWithFormat: NSLocalizedString(@"The reserved file could not be made owner-private: %s.", @"Reservation error when file permissions cannot be set."), strerror(code)] }];
				return nil;
			}
			close(descriptor);
			return candidate;
		}
		if (errno == EEXIST) continue;
		int code = errno;
		if (error) *error = [NSError errorWithDomain: MADURLFactoryErrorDomain
												code: MADURLFactoryErrorReservationFailed
											userInfo: @{ NSLocalizedDescriptionKey:
			[NSString stringWithFormat: NSLocalizedString(@"The file could not be reserved: %s.", @"Reservation error with POSIX error text."), strerror(code)] }];
		return nil;
	}
	if (error) *error = [NSError errorWithDomain: MADURLFactoryErrorDomain
											code: MADURLFactoryErrorTooManyCollisions
										userInfo: @{ NSLocalizedDescriptionKey: MADURLNoFreeFilenameMessage() }];
	return nil;
#endif
}

+ (nullable NSURL *)reserveFileURLForDesiredURL:(NSURL *)desiredURL
										  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (desiredURL == nil || desiredURL.path.length == 0) {
		if (error) *error = MADURLReservationError(NSLocalizedString(@"A file destination path is required.", @"Reservation error when no file path is supplied."));
		return nil;
	}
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
	wchar_t *wide = MADWinWidePath(desiredURL.path);
	if (wide == NULL) {
		LocalFree(descriptor);
		MADWinIdentityFree(&identity);
		if (error) *error = MADURLReservationError(NSLocalizedString(@"The destination path could not be encoded.", @"Reservation error when a path cannot be encoded."));
		return nil;
	}
	HANDLE handle = CreateFileW(wide, GENERIC_WRITE, 0, &attributes, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, NULL);
	DWORD code = handle == INVALID_HANDLE_VALUE ? GetLastError() : 0;
	if (handle != INVALID_HANDLE_VALUE) CloseHandle(handle);
	free(wide);
	LocalFree(descriptor);
	MADWinIdentityFree(&identity);
	if (handle != INVALID_HANDLE_VALUE) return desiredURL;
	if (code == ERROR_FILE_EXISTS || code == ERROR_ALREADY_EXISTS) {
		if (error) *error = [NSError errorWithDomain: MADURLFactoryErrorDomain
												code: MADURLFactoryErrorAlreadyExists
											userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"A file already exists at the destination path.", @"Reservation error when a destination already exists.") }];
		return nil;
	}
	if (error) *error = [NSError errorWithDomain: MADURLFactoryErrorDomain
											code: MADURLFactoryErrorReservationFailed
										userInfo: @{ NSLocalizedDescriptionKey:
		[NSString stringWithFormat: NSLocalizedString(@"The file could not be reserved (Windows error %lu).", @"Reservation error with Windows error code."), (unsigned long)code] }];
	return nil;
#else
	const char *path = desiredURL.path.fileSystemRepresentation;
	if (path == NULL) {
		if (error) *error = MADURLReservationError(NSLocalizedString(@"The destination path could not be encoded.", @"Reservation error when a path cannot be encoded."));
		return nil;
	}
	int descriptor = -1;
	do {
		descriptor = open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0600);
	} while (descriptor < 0 && errno == EINTR);
	if (descriptor < 0) {
		int code = errno;
		if (code == EEXIST) {
			if (error) *error = [NSError errorWithDomain: MADURLFactoryErrorDomain
													code: MADURLFactoryErrorAlreadyExists
												userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"A file already exists at the destination path.", @"Reservation error when a destination already exists.") }];
			return nil;
		}
		if (error) *error = [NSError errorWithDomain: MADURLFactoryErrorDomain
												code: MADURLFactoryErrorReservationFailed
											userInfo: @{ NSLocalizedDescriptionKey:
			[NSString stringWithFormat: NSLocalizedString(@"The file could not be reserved: %s.", @"Reservation error with POSIX error text."), strerror(code)] }];
		return nil;
	}
	if (fchmod(descriptor, 0600) != 0) {
		int code = errno;
		close(descriptor);
		unlink(path);
		if (error) *error = [NSError errorWithDomain: MADURLFactoryErrorDomain
												code: MADURLFactoryErrorReservationFailed
											userInfo: @{ NSLocalizedDescriptionKey:
			[NSString stringWithFormat: NSLocalizedString(@"The reserved file could not be made owner-private: %s.", @"Reservation error when file permissions cannot be set."), strerror(code)] }];
		return nil;
	}
	close(descriptor);
	return desiredURL;
#endif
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
