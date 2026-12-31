//
//  MADPrivateStorage.m
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADPrivateStorage.h"

#import <Foundation/NSArray.h>
#import <Foundation/NSData.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSPathUtilities.h>
#import <Foundation/NSString.h>
#import <Foundation/NSURL.h>
#import <Foundation/NSUUID.h>

#include <errno.h>
#include <limits.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>

#if defined(_WIN32)
#include <aclapi.h>
#include <accctrl.h>
#include <io.h>
#include <sddl.h>
#include <stdio.h>
#include <wchar.h>
#include <windows.h>
#else
#include <dirent.h>
#include <fcntl.h>
#include <unistd.h>
#if defined(__APPLE__)
#include <TargetConditionals.h>
#include <membership.h>
#include <sys/acl.h>
#include <sys/mount.h>
#else
#include <sys/vfs.h>
#endif
#ifndef O_CLOEXEC
#define O_CLOEXEC 0
#endif
#ifndef O_NOFOLLOW
#define O_NOFOLLOW 0
#endif
#ifndef O_DIRECTORY
#define O_DIRECTORY 0
#endif
#endif

NSString * const MADPrivateStorageErrorDomain = @"com.everydayapps.mad.privatestorage";

#if defined(_WIN32)
static NSString * const MADPrivateStorageWin32ErrorDomain = @"com.everydayapps.mad.privatestorage.win32";
#endif

static NSError *MADPrivateError(MADPrivateStorageErrorCode code,
								NSString *message,
								NSString * _Nullable path,
								NSError * _Nullable underlying) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = message ?: @"The MAD result cache could not be protected.";
	if (path.length > 0) userInfo[NSFilePathErrorKey] = path;
	if (underlying != nil) userInfo[NSUnderlyingErrorKey] = underlying;
	return [NSError errorWithDomain: MADPrivateStorageErrorDomain code: code userInfo: userInfo];
}

#if defined(_WIN32)
static NSError *MADPrivateSystemError(NSString *message, NSString *path, int code) {
	NSError *underlying = code != 0 ? [NSError errorWithDomain: MADPrivateStorageWin32ErrorDomain
														  code: code
													  userInfo: @{ NSLocalizedDescriptionKey:
		[NSString stringWithFormat: @"Windows error %d.", code] }] : nil;
	return MADPrivateError(MADPrivateStorageErrorIO, message, path, underlying);
}
#else
static NSError *MADPrivateSystemError(NSString *message, NSString *path, int code) {
	NSError *underlying = nil;
	if (code != 0) {
		const char *text = strerror(code);
		NSString *description = text != NULL ? [NSString stringWithUTF8String: text] : nil;
		if (description == nil) description = @"unknown error";
		underlying = [NSError errorWithDomain: NSPOSIXErrorDomain
										 code: code
									 userInfo: @{ NSLocalizedDescriptionKey: description }];
	}
	return MADPrivateError(MADPrivateStorageErrorIO, message, path, underlying);
}
#endif

static BOOL MADPrivateValidateURL(NSURL * _Nullable url, NSString * _Nullable * _Nullable outPath,
								  NSError * _Nullable __autoreleasing * _Nullable error) {
	if (url == nil || !url.isFileURL) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache location is not a local file location.", nil, nil);
		return NO;
	}
	NSString *raw = url.path;
	if (raw.length == 0) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache location has no path.", nil, nil);
		return NO;
	}
	NSString *path = [raw stringByStandardizingPath];
	NSString *last = path.lastPathComponent;
	if (path.length == 0 || last.length == 0 || [last isEqualToString: @"."] || [last isEqualToString: @".."]) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache location is not a managed leaf path.", path.length > 0 ? path : nil, nil);
		return NO;
	}
	if (outPath != NULL) *outPath = path;
	return YES;
}

static NSString *MADPrivateComparablePath(NSString *path) {
	NSString *standard = path.stringByStandardizingPath;
#if defined(_WIN32)
	standard = [standard stringByReplacingOccurrencesOfString: @"/" withString: @"\\"];
	while (standard.length > 3 && [standard hasSuffix: @"\\"]) {
		standard = [standard substringToIndex: standard.length - 1];
	}
	return standard.lowercaseString;
#else
	return standard;
#endif
}

static void MADPrivateAddProtectedPath(NSMutableArray<NSString *> *paths, NSString * _Nullable path) {
	if (path.length == 0) return;
	NSString *standard = MADPrivateComparablePath(path);
	if (standard.length > 0) [paths addObject: standard];
}

/// Independently owned or system containers that must never be tightened as if
/// they were a MAD result namespace.  Only exact matches are refused; a leaf
/// inside one of them is a candidate namespace.
static BOOL MADPrivatePathIsProtectedContainer(NSString *path) {
	NSString *standard = MADPrivateComparablePath(path);
	if (standard.length == 0 || [standard isEqualToString: @"/"]) return YES;
#if defined(_WIN32)
	if (standard.length <= 3 &&
		([standard characterAtIndex: 1] == ':' || [standard characterAtIndex: 1] == '\\')) return YES;
	if ([standard hasPrefix: @"\\\\"]) return YES;
	if (standard.pathComponents.count <= 1) return YES;
#else
	if (standard.pathComponents.count <= 1) return YES;
#endif
	NSMutableArray<NSString *> *protected = [NSMutableArray array];
	MADPrivateAddProtectedPath(protected, NSHomeDirectory());
	MADPrivateAddProtectedPath(protected, NSTemporaryDirectory());
	MADPrivateAddProtectedPath(protected, [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) firstObject]);
	MADPrivateAddProtectedPath(protected, [NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory, NSUserDomainMask, YES) firstObject]);
	MADPrivateAddProtectedPath(protected, [NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES) firstObject]);
	MADPrivateAddProtectedPath(protected, @"/tmp");
	MADPrivateAddProtectedPath(protected, @"/private/tmp");
	MADPrivateAddProtectedPath(protected, @"/var/tmp");
	MADPrivateAddProtectedPath(protected, @"/private/var/tmp");
	MADPrivateAddProtectedPath(protected, @"/Users");
	MADPrivateAddProtectedPath(protected, @"/Volumes");
	MADPrivateAddProtectedPath(protected, @"/System");
	MADPrivateAddProtectedPath(protected, @"/Library");
	MADPrivateAddProtectedPath(protected, @"/Applications");
#if defined(_WIN32)
	const char *envNames[] = { "USERPROFILE", "APPDATA", "LOCALAPPDATA", "TEMP", "TMP",
		"SystemRoot", "ProgramData", "SystemDrive" };
	for (size_t i = 0; i < sizeof(envNames) / sizeof(envNames[0]); i++) {
		char *value = NULL;
		size_t valueLength = 0;
		if (_dupenv_s(&value, &valueLength, envNames[i]) == 0 && value != NULL) {
			if (*value != '\0') {
				MADPrivateAddProtectedPath(protected, [NSString stringWithUTF8String: value]);
			}
			free(value);
		}
	}
	MADPrivateAddProtectedPath(protected, [NSHomeDirectory() stringByAppendingPathComponent: @"Library"]);
#endif
	return [protected containsObject: standard];
}

static BOOL MADPrivateNameHasSuffix(NSString *name, NSArray<NSString *> *suffixes) {
	for (NSString *suffix in suffixes) {
		if ([name hasSuffix: suffix]) return YES;
	}
	return NO;
}

/// Names of MAD-managed result artifacts that may be tightened in place when
/// an existing namespace is repaired.  Anything else is unrelated and kept
/// untouched.  The parameter identity key is deliberately absent: an existing
/// inadequately protected key is untrusted and must never be silently tightened
/// and then accepted (owner policy for BUG-083 correction).
static BOOL MADPrivateIsManagedArtifactName(NSString *name) {
	if (name.length == 0) return NO;
	if ([name isEqualToString: @"generation.json"] ||
		[name isEqualToString: @"publication-format.json"] ||
		[name isEqualToString: @".publication.lock"]) return YES;
	if ([name hasPrefix: @".mad-serve-pin-"] || [name hasPrefix: @".mad-stage-"] ||
		[name hasPrefix: @".mad-stable-"] || [name hasPrefix: @".mad-promote-"] ||
		[name hasPrefix: @".mad-private-"]) return YES;
	if (MADPrivateNameHasSuffix(name, @[ @".maddb", @".mdcache", @".madac",
			@".telemetry.json", @".maddb-journal", @".maddb-wal", @".maddb-shm" ])) return YES;
	if ([name isEqualToString: @"rows.sqlite3"]) return YES;
	return NO;
}

static BOOL MADPrivateIsManagedSubdirectoryName(NSString *name) {
	return [name isEqualToString: @"mac-designer"];
}

/// Recognised MAD-managed result namespace names.  This is only one part of
/// the provenance decision: the path must also resolve inside a validated
/// supported root with real, current-user-owned, link-free directory
/// components below the anchor.  New names may be created under supported
/// roots; an unrecognised existing directory is never modified.
static BOOL MADPrivateIsRecognizedManagedDirectoryName(NSString *name) {
	if (name.length == 0) return NO;
	if ([name isEqualToString: @"mac-designer"] || [name isEqualToString: @"Cache"]) return YES;
	if ([name hasPrefix: @"mad-"] && name.length > 4) return YES;
	BOOL allDigits = YES;
	for (NSUInteger i = 0; i < name.length; i++) {
		unichar c = [name characterAtIndex: i];
		if (c < '0' || c > '9') { allDigits = NO; break; }
	}
	if (allDigits) return YES;
	if (name.length == 36) {
		for (NSUInteger i = 0; i < 36; i++) {
			unichar c = [name characterAtIndex: i];
			BOOL dash = (i == 8 || i == 13 || i == 18 || i == 23);
			if (dash) {
				if (c != '-') return NO;
			} else if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'))) {
				return NO;
			}
		}
		return YES;
	}
	return NO;
}

static NSArray<NSString *> *MADPrivatePathParts(NSString *path) {
	if (path.length == 0) return @[];
#if defined(_WIN32)
	NSString *normalized = [path stringByReplacingOccurrencesOfString: @"/" withString: @"\\"];
#else
	NSString *normalized = path;
#endif
	NSMutableArray<NSString *> *parts = [NSMutableArray array];
	for (NSString *part in [normalized componentsSeparatedByCharactersInSet:
#if defined(_WIN32)
			[NSCharacterSet characterSetWithCharactersInString: @"\\"]
#else
			[NSCharacterSet characterSetWithCharactersInString: @"/"]
#endif
		]) {
		if (part.length > 0 && ![part isEqualToString: @"."] && ![part isEqualToString: @".."]) {
			[parts addObject: part];
		}
	}
	return parts;
}

static BOOL MADPrivatePathPartEqual(NSString *a, NSString *b) {
#if defined(_WIN32)
	return [a caseInsensitiveCompare: b] == NSOrderedSame;
#else
	return [a isEqualToString: b];
#endif
}

static BOOL MADPrivateRelativePathComponents(NSString *path,
											 NSString *root,
											 NSArray<NSString *> * _Nullable * _Nullable outRelative) {
	NSArray<NSString *> *pathParts = MADPrivatePathParts(path);
	NSArray<NSString *> *rootParts = MADPrivatePathParts(root);
	if (pathParts.count <= rootParts.count) return NO;
	for (NSUInteger i = 0; i < rootParts.count; i++) {
		if (!MADPrivatePathPartEqual(pathParts[i], rootParts[i])) return NO;
	}
	if (outRelative != NULL) {
		*outRelative = [pathParts subarrayWithRange: NSMakeRange(rootParts.count, pathParts.count - rootParts.count)];
	}
	return YES;
}

static NSArray<NSString *> *MADPrivateSupportedRoots(void) {
	static NSArray<NSString *> *roots = nil;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		NSMutableArray<NSString *> *cached = [NSMutableArray array];
		MADPrivateAddProtectedPath(cached, NSTemporaryDirectory());
		MADPrivateAddProtectedPath(cached, [NSHomeDirectory() stringByAppendingPathComponent: @"tmp"]);
		MADPrivateAddProtectedPath(cached, [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES) firstObject]);
		roots = [cached copy];
	});
	return roots;
}

// A caller may explicitly create a single managed artifact directly inside a
// per-user temporary root (for example a scratch cache map); this exempts
// only the temporary anchors, not the Caches root or app-group containers.
static BOOL MADPrivateAnchorIsCallerTemporary(NSString *anchor) {
	if (anchor.length == 0) return NO;
	static NSArray<NSString *> *temps = nil;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		NSMutableArray<NSString *> *cached = [NSMutableArray array];
		NSString *temporary = NSTemporaryDirectory();
		if (temporary.length > 0) [cached addObject: MADPrivateComparablePath(temporary)];
		NSString *homeTemporary = [NSHomeDirectory() stringByAppendingPathComponent: @"tmp"];
		if (homeTemporary.length > 0) [cached addObject: MADPrivateComparablePath(homeTemporary)];
		temps = [cached copy];
	});
	NSString *normalized = MADPrivateComparablePath(anchor);
	for (NSString *temp in temps) {
		if ([normalized isEqualToString: temp]) return YES;
	}
	return NO;
}

#if defined(__APPLE__)
static NSArray<NSString *> *MADPrivatePathPartsWithLeadingSlash(NSString *path) {
	NSString *standard = path.stringByStandardizingPath;
	if (![standard hasPrefix: @"/"]) return @[];
	return MADPrivatePathParts(standard);
}

static NSString *MADPrivatePathFromAbsoluteParts(NSArray<NSString *> *parts) {
	NSString *joined = [parts componentsJoinedByString: @"/"];
	return [@"/" stringByAppendingString: joined ?: @""];
}
#endif

/// Resolves `path` to a validated supported managed anchor.  Ordinary roots
/// are the per-user cache directory, NSTemporaryDirectory and ~/tmp.  Apple
/// application-group containers are recognised only by their exact structural
/// path (Library/Group Containers/<group-id> or
/// Containers/Shared/AppGroup/<UUID>) plus a `Cache` component — never by a
/// substring search — and only the container's Cache leaf is managed storage.
static BOOL MADPrivateManagedAnchorForPath(NSString *path,
										   NSString * _Nullable * _Nullable outAnchor,
										   NSArray<NSString *> * _Nullable * _Nullable outRelative,
										   BOOL * _Nullable outAppGroup) {
	if (path.length == 0) return NO;
	NSString *bestAnchor = nil;
	NSArray<NSString *> *bestRelative = nil;
	NSUInteger bestDepth = 0;
	for (NSString *root in MADPrivateSupportedRoots()) {
		NSArray<NSString *> *relative = nil;
		if (MADPrivateRelativePathComponents(path, root, &relative)) {
			NSUInteger depth = MADPrivatePathParts(root).count;
			if (bestAnchor == nil || depth > bestDepth) {
				bestAnchor = root.stringByStandardizingPath;
				bestRelative = relative;
				bestDepth = depth;
			}
		}
	}
	BOOL appGroup = NO;
#if defined(__APPLE__)
	NSArray<NSString *> *absolute = MADPrivatePathPartsWithLeadingSlash(path);
	if (absolute.count >= 5) {
		// macOS: Library/Group Containers/<group-id>/Cache/...
		for (NSUInteger i = 1; i + 2 < absolute.count; i++) {
			if ([absolute[i] isEqualToString: @"Library"] &&
				[absolute[i + 1] isEqualToString: @"Group Containers"] &&
				absolute[i + 2].length > 0 &&
				absolute.count > i + 3 &&
				[absolute[i + 3] isEqualToString: @"Cache"]) {
				NSArray<NSString *> *anchorParts = [absolute subarrayWithRange: NSMakeRange(0, i + 3)];
				NSArray<NSString *> *relative = [absolute subarrayWithRange: NSMakeRange(i + 3, absolute.count - (i + 3))];
				NSString *anchor = MADPrivatePathFromAbsoluteParts(anchorParts);
				if (relative.count > 0 && anchor.length > 0) {
					bestAnchor = anchor;
					bestRelative = relative;
					bestDepth = anchorParts.count;
					appGroup = YES;
				}
				break;
			}
		}
	}
	// iOS/simulator: .../Containers/Shared/AppGroup/<UUID>/Cache/...
	for (NSUInteger i = 0; !appGroup && i + 4 < absolute.count; i++) {
		if ([absolute[i] isEqualToString: @"Containers"] &&
			[absolute[i + 1] isEqualToString: @"Shared"] &&
			[absolute[i + 2] isEqualToString: @"AppGroup"] &&
			absolute[i + 3].length > 0 &&
			absolute.count > i + 4 &&
			[absolute[i + 4] isEqualToString: @"Cache"]) {
			NSArray<NSString *> *anchorParts = [absolute subarrayWithRange: NSMakeRange(0, i + 4)];
			NSArray<NSString *> *relative = [absolute subarrayWithRange: NSMakeRange(i + 4, absolute.count - (i + 4))];
			NSString *anchor = MADPrivatePathFromAbsoluteParts(anchorParts);
			if (relative.count > 0 && anchor.length > 0) {
				bestAnchor = anchor;
				bestRelative = relative;
				bestDepth = anchorParts.count;
				appGroup = YES;
			}
			break;
		}
	}
#endif
	if (bestAnchor == nil || bestRelative.count == 0) return NO;
	if (outAnchor != NULL) *outAnchor = bestAnchor;
	if (outRelative != NULL) *outRelative = bestRelative;
	if (outAppGroup != NULL) *outAppGroup = appGroup;
	return YES;
}

static BOOL MADPrivatePathHasManagedProvenance(NSArray<NSString *> *relative, BOOL appGroup) {
	if (relative.count == 0) return NO;
	NSString *first = relative.firstObject;
	if (appGroup && ![first isEqualToString: @"Cache"]) return NO;
	return MADPrivateIsRecognizedManagedDirectoryName(first);
}

static BOOL MADPrivateValidateManagedPath(NSString *path,
										  NSString **outAnchor,
										  NSArray<NSString *> **outRelative,
										  BOOL *outAppGroup,
										  NSError **error) {
	if (MADPrivatePathIsProtectedContainer(path)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache location is not a managed namespace leaf; it was not modified.", path, nil);
		return NO;
	}
	NSString *anchor = nil;
	NSArray<NSString *> *relative = nil;
	BOOL appGroup = NO;
	if (!MADPrivateManagedAnchorForPath(path, &anchor, &relative, &appGroup)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
			@"The MAD result cache path is not inside a supported MAD-managed cache, temporary or app-group Cache root; it was not modified.", path, nil);
		return NO;
	}
	if (outAnchor != NULL) *outAnchor = anchor;
	if (outRelative != NULL) *outRelative = relative;
	if (outAppGroup != NULL) *outAppGroup = appGroup;
	return YES;
}

/// Process-local, reference-counted active SQLite database registry.  Storage
/// helpers consult it under the same mutex that guards their independent
/// open/close windows, so an active connection's POSIX advisory locks are
/// never released by a helper descriptor being closed.
static NSObject *MADPrivateRegistryLockObject(void) {
	static NSObject *object = nil;
	if (object == nil) {
		@synchronized([MADPrivateStorage class]) {
			if (object == nil) object = [[NSObject alloc] init];
		}
	}
	return object;
}

static NSMutableDictionary<NSString *, NSMutableDictionary *> *MADPrivateActiveDatabaseRegistryLocked(void) {
	static NSMutableDictionary<NSString *, NSMutableDictionary *> *registry = nil;
	if (registry == nil) registry = [NSMutableDictionary dictionary];
	return registry;
}

typedef NS_OPTIONS(NSUInteger, MADPrivateRegistryMatch) {
	MADPrivateRegistryMatchNone = 0,
	MADPrivateRegistryMatchActiveSqlite = 1 << 0,
	MADPrivateRegistryMatchReaderClaims = 1 << 1,
	MADPrivateRegistryMatchAny = MADPrivateRegistryMatchActiveSqlite | MADPrivateRegistryMatchReaderClaims,
};

static BOOL MADPrivateRegistryEntryMatchesLocked(NSDictionary *entry,
												 NSString *normalized,
												 NSString *mainPath,
												 BOOL haveStat,
												 uint64_t dev,
												 uint64_t ino,
												 MADPrivateRegistryMatch match) {
	if (match == MADPrivateRegistryMatchNone) return NO;
	NSUInteger active = [entry[@"count"] unsignedIntegerValue];
	NSUInteger claims = [entry[@"claims"] unsignedIntegerValue];
	BOOL qualifies = ((match & MADPrivateRegistryMatchActiveSqlite) && active > 0) ||
		((match & MADPrivateRegistryMatchReaderClaims) && claims > 0);
	if (!qualifies) return NO;
	if ([normalized isEqualToString: mainPath]) return YES;
	for (NSString *suffix in @[ @"-journal", @"-wal", @"-shm" ]) {
		if ([normalized isEqualToString: [mainPath stringByAppendingString: suffix]]) return YES;
	}
#if !defined(_WIN32)
	if (haveStat && [entry[@"hasIdentity"] boolValue] &&
		dev == [entry[@"dev"] unsignedLongLongValue] &&
		ino == [entry[@"ino"] unsignedLongLongValue]) {
		return YES;
	}
#else
	(void)haveStat;
	(void)dev;
	(void)ino;
#endif
	return NO;
}

static BOOL MADPrivateRegistryHasMatchingEntryLocked(NSString *path, MADPrivateRegistryMatch match) {
	if (path.length == 0) return NO;
	NSString *normalized = MADPrivateComparablePath(path);
	NSMutableDictionary<NSString *, NSMutableDictionary *> *registry = MADPrivateActiveDatabaseRegistryLocked();
	if (registry.count == 0) return NO;
	struct stat st;
	BOOL haveStat = NO;
	uint64_t dev = 0;
	uint64_t ino = 0;
#if !defined(_WIN32)
	if (stat(path.fileSystemRepresentation, &st) == 0) {
		haveStat = YES;
		dev = (uint64_t)st.st_dev;
		ino = (uint64_t)st.st_ino;
	}
#endif
	for (NSString *mainPath in registry) {
		if (MADPrivateRegistryEntryMatchesLocked(registry[mainPath], normalized, mainPath,
												  haveStat, dev, ino, match)) {
			return YES;
		}
	}
	return NO;
}

static BOOL MADPrivatePathIsActiveDatabaseLocked(NSString *path) {
	return MADPrivateRegistryHasMatchingEntryLocked(path, MADPrivateRegistryMatchAny);
}

static BOOL MADPrivatePathIsActiveDatabase(NSString *path) {
	if (path.length == 0) return NO;
	@synchronized(MADPrivateRegistryLockObject()) {
		return MADPrivatePathIsActiveDatabaseLocked(path);
	}
}

static BOOL MADPrivateDatabasePathIsActive(NSString *path) {
	return MADPrivatePathIsActiveDatabase(path);
}

static NSMutableDictionary *MADPrivateRegistryEnsureEntryLocked(NSString *path,
																NSString *normalized,
																NSMutableDictionary *registry) {
	NSMutableDictionary *entry = registry[normalized];
	if (entry == nil) {
		entry = [NSMutableDictionary dictionaryWithDictionary: @{ @"count": @0, @"claims": @0 }];
#if !defined(_WIN32)
		struct stat st;
		if (stat(path.fileSystemRepresentation, &st) == 0) {
			entry[@"hasIdentity"] = @YES;
			entry[@"dev"] = @((unsigned long long)st.st_dev);
			entry[@"ino"] = @((unsigned long long)st.st_ino);
		} else {
			entry[@"hasIdentity"] = @NO;
		}
#endif
		registry[normalized] = entry;
	}
	return entry;
}

static void MADPrivateRegistryRemoveIfEmptyLocked(NSString *normalized, NSMutableDictionary *registry) {
	NSMutableDictionary *entry = registry[normalized];
	if (entry == nil) return;
	if ([entry[@"count"] unsignedIntegerValue] == 0 && [entry[@"claims"] unsignedIntegerValue] == 0) {
		[registry removeObjectForKey: normalized];
	}
}

/// Registers an active SQLite connection unless a verified-reader claim covers
/// the database.  Returns NO with DatabaseInUse and changes nothing on refusal.
static BOOL MADPrivateRegisterActiveDatabase(NSString *path, NSError **error) {
	if (path.length == 0) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The active SQLite database path is empty.", nil, nil);
		return NO;
	}
	NSString *normalized = MADPrivateComparablePath(path);
	if (normalized.length == 0) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The active SQLite database path is empty.", path, nil);
		return NO;
	}
	@synchronized(MADPrivateRegistryLockObject()) {
		if (MADPrivateRegistryHasMatchingEntryLocked(path, MADPrivateRegistryMatchReaderClaims)) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorDatabaseInUse,
				@"The MAD result database is owned by a verified result; a pathname-based SQLite connection was refused.", path, nil);
			return NO;
		}
		NSMutableDictionary *registry = MADPrivateActiveDatabaseRegistryLocked();
		NSMutableDictionary *entry = MADPrivateRegistryEnsureEntryLocked(path, normalized, registry);
		entry[@"count"] = @([entry[@"count"] unsignedIntegerValue] + 1);
	}
	return YES;
}

static void MADPrivateUnregisterActiveDatabase(NSString *path) {
	if (path.length == 0) return;
	NSString *normalized = MADPrivateComparablePath(path);
	if (normalized.length == 0) return;
	@synchronized(MADPrivateRegistryLockObject()) {
		NSMutableDictionary *registry = MADPrivateActiveDatabaseRegistryLocked();
		NSMutableDictionary *entry = registry[normalized];
		if (entry == nil) return;
		NSUInteger count = [entry[@"count"] unsignedIntegerValue];
		if (count > 0) entry[@"count"] = @(count - 1);
		MADPrivateRegistryRemoveIfEmptyLocked(normalized, registry);
	}
}

/// Acquires a verified-reader claim unless an active SQLite connection (or
/// deferred-close handle with outstanding statements) covers the database.
static BOOL MADPrivateAcquireReaderClaim(NSString *path, NSError **error) {
	if (path.length == 0) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The verified result database path is empty.", nil, nil);
		return NO;
	}
	NSString *normalized = MADPrivateComparablePath(path);
	if (normalized.length == 0) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The verified result database path is empty.", path, nil);
		return NO;
	}
	@synchronized(MADPrivateRegistryLockObject()) {
		if (MADPrivateRegistryHasMatchingEntryLocked(path, MADPrivateRegistryMatchActiveSqlite)) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorDatabaseInUse,
				@"The MAD result database is in use by an active SQLite connection; a verified read cannot begin until that connection closes.", path, nil);
			return NO;
		}
		NSMutableDictionary *registry = MADPrivateActiveDatabaseRegistryLocked();
		NSMutableDictionary *entry = MADPrivateRegistryEnsureEntryLocked(path, normalized, registry);
		entry[@"claims"] = @([entry[@"claims"] unsignedIntegerValue] + 1);
	}
	return YES;
}

static void MADPrivateReleaseReaderClaim(NSString *path) {
	if (path.length == 0) return;
	NSString *normalized = MADPrivateComparablePath(path);
	if (normalized.length == 0) return;
	@synchronized(MADPrivateRegistryLockObject()) {
		NSMutableDictionary *registry = MADPrivateActiveDatabaseRegistryLocked();
		NSMutableDictionary *entry = registry[normalized];
		if (entry == nil) return;
		NSUInteger claims = [entry[@"claims"] unsignedIntegerValue];
		if (claims > 0) entry[@"claims"] = @(claims - 1);
		MADPrivateRegistryRemoveIfEmptyLocked(normalized, registry);
	}
}

#pragma mark - POSIX

#if !defined(_WIN32)

#if defined(__APPLE__)
static BOOL MADAppleOwnerGUID(uuid_t outGUID) {
	memset(outGUID, 0, sizeof(uuid_t));
	return mbr_uid_to_uuid(geteuid(), outGUID) == 0;
}

/// Returns the number of entries in a macOS extended ACL.  macOS
/// acl_get_entry() returns 0 on success and -1 with errno EINVAL when no
/// further entry exists (the POSIX.1e Linux convention is 1/0).
static int MADAppleACLEntryCount(acl_t acl, BOOL *outError) {
	if (outError != NULL) *outError = NO;
	acl_entry_t entry = NULL;
	int count = 0;
	errno = 0;
	int result = acl_get_entry(acl, ACL_FIRST_ENTRY, &entry);
	if (result == 0) {
		count = 1;
		for (;;) {
			errno = 0;
			result = acl_get_entry(acl, ACL_NEXT_ENTRY, &entry);
			if (result == 0) {
				count++;
				continue;
			}
			if (result == -1 && errno == EINVAL) break;
			if (outError != NULL) *outError = YES;
			break;
		}
	} else if (!(result == -1 && errno == EINVAL)) {
		if (outError != NULL) *outError = YES;
	}
	return count;
}

/// Iterates a macOS extended ACL.  Calls `visitor` for each entry and stops
/// when the visitor returns NO or on an error.  Returns NO if the ACL could
/// not be traversed completely.
static BOOL MADAppleACLIterate(acl_t acl, BOOL (^visitor)(acl_entry_t entry)) {
	acl_entry_t entry = NULL;
	errno = 0;
	int result = acl_get_entry(acl, ACL_FIRST_ENTRY, &entry);
	if (result == -1 && errno == EINVAL) return YES;
	if (result != 0) return NO;
	for (;;) {
		if (!visitor(entry)) return YES;
		errno = 0;
		result = acl_get_entry(acl, ACL_NEXT_ENTRY, &entry);
		if (result == 0) continue;
		if (result == -1 && errno == EINVAL) return YES;
		return NO;
	}
}

/// Inspects an extended ACL on an open descriptor.  With `tighten` YES it
/// removes ALLOW entries for any principal other than the owner user, keeps
/// DENY entries and owner ALLOW entries, and verifies the result.  Unknown
/// entry tags/qualifiers are refused rather than guessed at.
static BOOL MADAppleACLCheck(int fd, NSString *path, BOOL tighten, BOOL *outPrivate, NSError **error) {
	if (outPrivate != NULL) *outPrivate = NO;
	errno = 0;
	acl_t current = acl_get_fd(fd);
	if (current == NULL) {
		int code = errno;
		if (code == ENOENT || code == ENOTSUP || code == EOPNOTSUPP) {
			if (outPrivate != NULL) *outPrivate = YES;
			return YES;
		}
		if (error) *error = MADPrivateSystemError(
			@"The result cache's access-control list could not be inspected.", path, code);
		return NO;
	}
	uuid_t ownerGUID;
	if (!MADAppleOwnerGUID(ownerGUID)) {
		acl_free(current);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
			@"The current user identity is unavailable for the cache access check.", path, nil);
		return NO;
	}
	NSData *ownerGUIDData = [NSData dataWithBytes: ownerGUID length: sizeof(uuid_t)];
	BOOL countError = NO;
	int count = MADAppleACLEntryCount(current, &countError);
	if (countError) {
		acl_free(current);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
			@"The result cache's access-control list could not be read.", path, nil);
		return NO;
	}
	__block acl_t rebuilt = NULL;
	if (tighten) {
		rebuilt = acl_init(count + 1);
		if (rebuilt == NULL) {
			acl_free(current);
			if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
				@"The result cache's reduced access-control list could not be allocated.", path, nil);
			return NO;
		}
	}
	__block BOOL foreignAllow = NO;
	__block BOOL unsupported = NO;
	BOOL traversed = MADAppleACLIterate(current, ^BOOL(acl_entry_t entry) {
		acl_tag_t tag = ACL_UNDEFINED_TAG;
		if (acl_get_tag_type(entry, &tag) != 0 ||
			(tag != ACL_EXTENDED_ALLOW && tag != ACL_EXTENDED_DENY)) {
			unsupported = YES;
			return NO;
		}
		void *qualifier = acl_get_qualifier(entry);
		if (qualifier == NULL) {
			unsupported = YES;
			return NO;
		}
		BOOL isOwner = tag == ACL_EXTENDED_ALLOW &&
			memcmp(qualifier, ownerGUIDData.bytes, sizeof(uuid_t)) == 0;
		acl_free(qualifier);
		BOOL keep = tag == ACL_EXTENDED_DENY || isOwner;
		if (!keep) foreignAllow = YES;
		if (tighten && keep) {
			acl_entry_t copy = NULL;
			if (acl_create_entry(&rebuilt, &copy) != 0 || acl_copy_entry(copy, entry) != 0) {
				unsupported = YES;
				return NO;
			}
		}
		return YES;
	});
	if (!traversed) unsupported = YES;
	BOOL ok = YES;
	if (unsupported) {
		ok = NO;
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
			@"The result cache has an access-control list that cannot be reduced to the current user.", path, nil);
	} else if (!tighten) {
		if (outPrivate != NULL) *outPrivate = !foreignAllow;
	} else {
		if (foreignAllow) {
			if (rebuilt == NULL || acl_set_fd(fd, rebuilt) != 0) {
				ok = NO;
				if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
					@"The result cache's access-control list could not be restricted to the current user.", path, nil);
			}
		}
		if (ok) {
			errno = 0;
			acl_t verify = acl_get_fd(fd);
			if (verify == NULL) {
				int code = errno;
				if (code != ENOENT && code != ENOTSUP && code != EOPNOTSUPP) {
					ok = NO;
					if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
						@"The result cache's restricted access-control list could not be verified.", path, nil);
				}
			} else {
				__block BOOL stillForeign = NO;
				BOOL verified = MADAppleACLIterate(verify, ^BOOL(acl_entry_t entry) {
					acl_tag_t tag = ACL_UNDEFINED_TAG;
					if (acl_get_tag_type(entry, &tag) != 0 ||
						(tag != ACL_EXTENDED_ALLOW && tag != ACL_EXTENDED_DENY)) {
						stillForeign = YES;
						return NO;
					}
					if (tag != ACL_EXTENDED_ALLOW) return YES;
					void *qualifier = acl_get_qualifier(entry);
					if (qualifier == NULL) {
						stillForeign = YES;
						return NO;
					}
					BOOL isOwner = memcmp(qualifier, ownerGUIDData.bytes, sizeof(uuid_t)) == 0;
					acl_free(qualifier);
					if (!isOwner) stillForeign = YES;
					return !stillForeign;
				});
				if (!verified) stillForeign = YES;
				acl_free(verify);
				if (stillForeign) {
					ok = NO;
					if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
						@"The result cache's access-control list still grants another principal access.", path, nil);
				}
			}
		}
		if (outPrivate != NULL) *outPrivate = ok;
	}
	acl_free(current);
	if (rebuilt != NULL) acl_free(rebuilt);
	return ok;
}

/// Read-only path-based ACL check used for active SQLite files: it must not
/// open a descriptor for the file (closing one would release POSIX locks held
/// by the active connection).  acl_get_file() is a path syscall and does not
/// release the process's advisory locks (verified on macOS in the BUG-083
/// correction evidence).
static BOOL MADAppleACLPathIsPrivate(NSString *path, BOOL *outPrivate, NSError **error) {
	if (outPrivate != NULL) *outPrivate = NO;
	errno = 0;
	acl_t current = acl_get_file(path.fileSystemRepresentation, ACL_TYPE_EXTENDED);
	if (current == NULL) {
		int code = errno;
		if (code == ENOENT || code == ENOTSUP || code == EOPNOTSUPP) {
			if (outPrivate != NULL) *outPrivate = YES;
			return YES;
		}
		if (error) *error = MADPrivateSystemError(
			@"The result cache's access-control list could not be inspected.", path, code);
		return NO;
	}
	uuid_t ownerGUID;
	if (!MADAppleOwnerGUID(ownerGUID)) {
		acl_free(current);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
			@"The current user identity is unavailable for the cache access check.", path, nil);
		return NO;
	}
	NSData *ownerGUIDData = [NSData dataWithBytes: ownerGUID length: sizeof(uuid_t)];
	__block BOOL foreignAllow = NO;
	__block BOOL unsupported = NO;
	BOOL traversed = MADAppleACLIterate(current, ^BOOL(acl_entry_t entry) {
		acl_tag_t tag = ACL_UNDEFINED_TAG;
		if (acl_get_tag_type(entry, &tag) != 0 ||
			(tag != ACL_EXTENDED_ALLOW && tag != ACL_EXTENDED_DENY)) {
			unsupported = YES;
			return NO;
		}
		if (tag == ACL_EXTENDED_DENY) return YES;
		void *qualifier = acl_get_qualifier(entry);
		if (qualifier == NULL) {
			unsupported = YES;
			return NO;
		}
		BOOL isOwner = memcmp(qualifier, ownerGUIDData.bytes, sizeof(uuid_t)) == 0;
		acl_free(qualifier);
		if (!isOwner) foreignAllow = YES;
		return YES;
	});
	acl_free(current);
	if (!traversed) unsupported = YES;
	if (unsupported) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
			@"The result cache's access-control list cannot be reduced to the current user.", path, nil);
		return NO;
	}
	if (outPrivate != NULL) *outPrivate = !foreignAllow;
	return YES;
}
#endif

static BOOL MADPosixFilesystemIsSupported(int fd, NSString *path, NSError **error) {
	struct statfs fs;
	if (fstatfs(fd, &fs) != 0) {
		if (error) *error = MADPrivateSystemError(
			@"The storage filesystem of the result cache could not be inspected.", path, errno);
		return NO;
	}
#if defined(__APPLE__)
	if ((fs.f_flags & MNT_LOCAL) == 0) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
			@"MAD result storage must be on a local filesystem; network, shared and roamed locations are refused.", path, nil);
		return NO;
	}
	char typeName[sizeof(fs.f_fstypename) + 1];
	memset(typeName, 0, sizeof(typeName));
	strncpy(typeName, fs.f_fstypename, sizeof(fs.f_fstypename));
	for (char *p = typeName; *p != '\0'; p++) {
		if (*p >= 'A' && *p <= 'Z') *p = (char)(*p - 'A' + 'a');
	}
	const char *networkTypes[] = { "nfs", "smbfs", "afpfs", "webdav", "cifs", "osxfuse",
		"macfuse", "fuse", "fusefs", "9p", "ncpfs", "cddafs", "acfs" };
	for (size_t i = 0; i < sizeof(networkTypes) / sizeof(networkTypes[0]); i++) {
		if (strcmp(typeName, networkTypes[i]) == 0) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
				@"MAD result storage must be on a local filesystem; network, shared and roamed locations are refused.", path, nil);
			return NO;
		}
	}
	return YES;
#else
	unsigned long type = (unsigned long)fs.f_type;
	switch (type) {
		case 0x6969UL:      // NFS
		case 0x517BUL:      // SMB
		case 0xFF534D42UL:  // CIFS
		case 0x5346414FUL:  // AFS
		case 0x73757245UL:  // CODA
		case 0x01021997UL:  // 9P
		case 0x65735546UL:  // FUSE (conservatively treated as ambiguous)
		case 0x786F4256UL:  // virtual shared folders
		case 0x00C36400UL:  // CEPH
		case 0x7461636FUL:  // OCFS2
		case 0x01161970UL:  // GFS2
		case 0x564CUL:      // NCP
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
				@"MAD result storage must be on a local filesystem; network, shared and roamed locations are refused.", path, nil);
			return NO;
		default:
			return YES;
	}
#endif
}

#if defined(__APPLE__) && TARGET_OS_IPHONE
static BOOL MADPrivateApplyAppleFileProtection(NSString *path, NSError **error) {
	NSError *attributeError = nil;
	if (![[NSFileManager defaultManager] setAttributes: @{ NSFileProtectionKey: NSFileProtectionCompleteUnlessOpen }
											ofItemAtPath: path error: &attributeError]) {
		if (error) *error = attributeError ?: MADPrivateError(MADPrivateStorageErrorIO,
			@"The MAD result cache file protection class could not be applied.", path, nil);
		return NO;
	}
	return YES;
}
#else
static BOOL MADPrivateApplyAppleFileProtection(NSString *path, NSError **error) {
	(void)path;
	(void)error;
	return YES;
}
#endif

static BOOL MADPosixValidateFilesystemFD(int fd, NSString *path, NSError **error) {
	if (!MADPosixFilesystemIsSupported(fd, path, error)) return NO;
	return YES;
}

/// Inspects an open descriptor without changing anything.  outWasPrivate
/// reports mode and ACL privacy (Apple extended ACLs are inspected on the fd).
static BOOL MADPosixInspectFD(int fd,
							  NSString *path,
							  BOOL isDirectory,
							  BOOL *outWasPrivate,
							  NSError **error) {
	if (outWasPrivate != NULL) *outWasPrivate = NO;
	struct stat st;
	if (fstat(fd, &st) != 0) {
		if (error) *error = MADPrivateSystemError(@"The result cache entry could not be inspected.", path, errno);
		return NO;
	}
	if (isDirectory ? !S_ISDIR(st.st_mode) : !S_ISREG(st.st_mode)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
			isDirectory ? @"The MAD result cache path is not a directory; it was left unchanged."
						: @"The MAD result cache entry is not a regular file; it was left unchanged.", path, nil);
		return NO;
	}
	if (st.st_uid != geteuid()) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorOwnershipMismatch,
			@"The MAD result cache is owned by another user and cannot be made owner-private safely.", path, nil);
		return NO;
	}
	if (!isDirectory && st.st_nlink != 1) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedHardLink,
			@"The MAD result cache file has an unexpected hard link; it was refused without modifying any linked file.", path, nil);
		return NO;
	}
	BOOL modePrivate = (st.st_mode & 0077) == 0;
#if defined(__APPLE__)
	BOOL aclPrivate = YES;
	if (!MADAppleACLCheck(fd, path, NO, &aclPrivate, error)) return NO;
#else
	BOOL aclPrivate = YES;
#endif
	if (outWasPrivate != NULL) *outWasPrivate = modePrivate && aclPrivate;
	return YES;
}

/// Tightens an open descriptor: removes group/other mode bits (never adding
/// owner permissions) and strips foreign Apple ALLOW ACL entries, then verifies.
static BOOL MADPosixTightenFD(int fd, NSString *path, BOOL isDirectory, NSError **error) {
	struct stat st;
	if (fstat(fd, &st) != 0) {
		if (error) *error = MADPrivateSystemError(@"The result cache entry could not be inspected.", path, errno);
		return NO;
	}
	if (isDirectory ? !S_ISDIR(st.st_mode) : !S_ISREG(st.st_mode)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
			@"The MAD result cache path changed type and was refused.", path, nil);
		return NO;
	}
	if (st.st_uid != geteuid()) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorOwnershipMismatch,
			@"The MAD result cache is owned by another user and cannot be made owner-private safely.", path, nil);
		return NO;
	}
	if (!isDirectory && st.st_nlink != 1) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedHardLink,
			@"The MAD result cache file has an unexpected hard link; it was refused without modifying any linked file.", path, nil);
		return NO;
	}
	BOOL modePrivate = (st.st_mode & 0077) == 0;
#if defined(__APPLE__)
	BOOL aclPrivate = YES;
	if (!MADAppleACLCheck(fd, path, NO, &aclPrivate, error)) return NO;
#endif
	if (!modePrivate) {
		mode_t target = (st.st_mode & 0777) & (isDirectory ? 0700 : 0600);
		if (fchmod(fd, target) != 0) {
			if (error) *error = MADPrivateSystemError(
				@"The MAD result cache permissions could not be restricted to the current user; existing files were preserved.",
				path, errno);
			return NO;
		}
	}
#if defined(__APPLE__)
	if (!aclPrivate) {
		BOOL nowPrivate = NO;
		if (!MADAppleACLCheck(fd, path, YES, &nowPrivate, error)) return NO;
		if (!nowPrivate) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
				@"The MAD result cache access-control list could not be restricted to the current user.", path, nil);
			return NO;
		}
	}
#endif
	struct stat after;
	if (fstat(fd, &after) != 0 || after.st_uid != geteuid() || (after.st_mode & 0077) != 0) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
			@"The MAD result cache could not be verified as owner-private.", path, nil);
		return NO;
	}
	return YES;
}

/// Metadata-only privacy validation (no descriptor opened for the entry).
static BOOL MADPosixMetadataIsPrivate(NSString *path,
									  const struct stat *st,
									  BOOL isDirectory,
									  BOOL *outPrivate,
									  NSError **error) {
	if (outPrivate != NULL) *outPrivate = NO;
	if (isDirectory ? !S_ISDIR(st->st_mode) : !S_ISREG(st->st_mode)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
			isDirectory ? @"The MAD result cache path is not a directory; it was left unchanged."
						: @"The MAD result cache entry is not a regular file; it was left unchanged.", path, nil);
		return NO;
	}
	if (st->st_uid != geteuid()) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorOwnershipMismatch,
			@"The MAD result cache is owned by another user and cannot be made owner-private safely.", path, nil);
		return NO;
	}
	if (!isDirectory && st->st_nlink != 1) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedHardLink,
			@"The MAD result cache file has an unexpected hard link; it was refused without modifying any linked file.", path, nil);
		return NO;
	}
	BOOL modePrivate = (st->st_mode & 0077) == 0;
#if defined(__APPLE__)
	BOOL aclPrivate = YES;
	if (!MADAppleACLPathIsPrivate(path, &aclPrivate, error)) return NO;
#else
	BOOL aclPrivate = YES;
#endif
	if (outPrivate != NULL) *outPrivate = modePrivate && aclPrivate;
	return YES;
}

static BOOL MADPosixOpenAnchor(NSString *anchor, BOOL appGroup, BOOL createMissingAnchor, int *outFD, dev_t *outDev, NSError **error) {
	if (outFD != NULL) *outFD = -1;
	int fd = -1;
	if (!appGroup) {
		fd = open(anchor.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
		if (fd < 0 && errno == ENOENT && createMissingAnchor) {
			// A per-user cache root may not exist on a fresh GNUstep/headless
			// account (for example ~/GNUstep/Library/Caches).  Never modify an
			// existing root; create only the missing per-user chain privately.
			NSError *createError = nil;
			if (![[NSFileManager defaultManager] createDirectoryAtPath: anchor
										   withIntermediateDirectories: YES
															attributes: @{ NSFilePosixPermissions: @0700 }
																 error: &createError]) {
				if (error) *error = createError ?: MADPrivateError(MADPrivateStorageErrorIO,
					@"The per-user managed result cache root could not be created.", anchor, nil);
				return NO;
			}
			fd = open(anchor.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
		}
		if (fd < 0) {
			int code = errno;
			if (error) {
				*error = (code == ENOENT)
					? MADPrivateError(MADPrivateStorageErrorNotFound, @"The managed result cache root does not exist yet.", anchor, nil)
					: MADPrivateSystemError(@"The managed result cache root could not be opened.", anchor, code);
			}
			return NO;
		}
	} else {
		NSArray<NSString *> *parts = MADPrivatePathParts(anchor);
		fd = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC);
		if (fd < 0) {
			if (error) *error = MADPrivateSystemError(@"The managed application-group container could not be inspected.", anchor, errno);
			return NO;
		}
		for (NSString *part in parts) {
			struct stat st;
			if (fstatat(fd, part.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW) != 0) {
				int code = errno;
				close(fd);
				if (error) *error = MADPrivateSystemError(@"The application-group container path could not be inspected.", anchor, code);
				return NO;
			}
			if (S_ISLNK(st.st_mode)) {
				close(fd);
				if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
					@"The application-group container path contains a symbolic link; it was refused.", anchor, nil);
				return NO;
			}
			if (!S_ISDIR(st.st_mode)) {
				close(fd);
				if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
					@"The application-group container path contains a non-directory entry.", anchor, nil);
				return NO;
			}
			int next = openat(fd, part.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
			if (next < 0) {
				int code = errno;
				close(fd);
				if (error) *error = (code == ELOOP)
					? MADPrivateError(MADPrivateStorageErrorSymbolicLink,
						@"The application-group container path contains a symbolic link; it was refused.", anchor, nil)
					: MADPrivateSystemError(@"The application-group container path could not be opened.", anchor, code);
				return NO;
			}
			close(fd);
			fd = next;
		}
	}
	struct stat st;
	if (fstat(fd, &st) != 0 || !S_ISDIR(st.st_mode)) {
		int code = errno;
		close(fd);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
			@"The managed result cache root is not a directory.", anchor, nil);
		(void)code;
		return NO;
	}
	if (st.st_uid != geteuid()) {
		close(fd);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorOwnershipMismatch,
			@"The managed result cache root is owned by another user.", anchor, nil);
		return NO;
	}
	if (outFD != NULL) *outFD = fd; else close(fd);
	if (outDev != NULL) *outDev = st.st_dev;
	return YES;
}

typedef struct {
	int parentFD;
	NSString *leaf;
	NSArray<NSString *> *relative;
	BOOL provenance;
	BOOL appGroup;
	dev_t anchorDev;
} MADPosixPathContext;

/// Validates the path from its supported anchor to the parent directory using
/// openat()/fstatat() with O_NOFOLLOW at every component.  `createMissingParents`
/// creates missing recognized intermediate directories owner-private (0700).
static BOOL MADPosixResolveParent(NSString *path,
								  BOOL createMissingParents,
								  BOOL requireParentNamespace,
								  MADPosixPathContext *outContext,
								  NSError **error) {
	outContext->parentFD = -1;
	outContext->leaf = nil;
	outContext->relative = nil;
	outContext->provenance = NO;
	outContext->appGroup = NO;
	outContext->anchorDev = 0;
	NSString *anchor = nil;
	NSArray<NSString *> *relative = nil;
	BOOL appGroup = NO;
	NSError *localError = nil;
	if (!MADPrivateValidateManagedPath(path, &anchor, &relative, &appGroup, &localError)) {
		if (error) *error = localError;
		return NO;
	}
	if (relative.count == 0) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache location is not a managed namespace leaf.", path, nil);
		return NO;
	}
	if (requireParentNamespace && relative.count < 2 &&
		!(relative.count == 1 && MADPrivateAnchorIsCallerTemporary(anchor))) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
			@"The MAD result cache file is not inside a managed namespace directory; it was not modified.", path, nil);
		return NO;
	}
	int currentFD = -1;
	dev_t anchorDev = 0;
	if (!MADPosixOpenAnchor(anchor, appGroup, createMissingParents, &currentFD, &anchorDev, &localError)) {
		if (error) *error = localError;
		return NO;
	}
	NSUInteger parentCount = relative.count - 1;
	for (NSUInteger i = 0; i < parentCount; i++) {
		NSString *part = relative[i];
		if (part.length == 0 || [part isEqualToString: @"."] || [part isEqualToString: @".."]) {
			close(currentFD);
			if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
				@"The MAD result cache path contains an invalid component.", path, nil);
			return NO;
		}
		struct stat st;
		if (fstatat(currentFD, part.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW) != 0) {
			int code = errno;
			if (code == ENOENT) {
				if (!createMissingParents) {
					close(currentFD);
					if (error) *error = MADPrivateError(MADPrivateStorageErrorNotFound,
						@"The parent directory for the MAD result cache path does not exist.", path, nil);
					return NO;
				}
				if (!MADPrivateIsRecognizedManagedDirectoryName(part)) {
					close(currentFD);
					if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
						@"A missing parent directory is not a recognized MAD-managed namespace; nothing was created.", path, nil);
					return NO;
				}
				if (mkdirat(currentFD, part.fileSystemRepresentation, 0700) != 0 && errno != EEXIST) {
					int mkCode = errno;
					close(currentFD);
					if (error) *error = MADPrivateSystemError(@"A managed result cache directory could not be created privately.", path, mkCode);
					return NO;
				}
				if (fstatat(currentFD, part.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW) != 0) {
					int statCode = errno;
					close(currentFD);
					if (error) *error = MADPrivateSystemError(@"A managed result cache directory could not be inspected.", path, statCode);
					return NO;
				}
			} else {
				close(currentFD);
				if (error) *error = MADPrivateSystemError(@"A managed result cache path component could not be inspected.", path, code);
				return NO;
			}
		}
		if (S_ISLNK(st.st_mode)) {
			close(currentFD);
			if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
				@"The MAD result cache path contains an intermediate symbolic link; it was refused without following or modifying its target.", path, nil);
			return NO;
		}
		if (!S_ISDIR(st.st_mode)) {
			close(currentFD);
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
				@"An intermediate component of the MAD result cache path is not a directory.", path, nil);
			return NO;
		}
		if (st.st_uid != geteuid()) {
			close(currentFD);
			if (error) *error = MADPrivateError(MADPrivateStorageErrorOwnershipMismatch,
				@"An intermediate MAD result cache directory is owned by another user.", path, nil);
			return NO;
		}
		if (st.st_dev != anchorDev) {
			close(currentFD);
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
				@"The MAD result cache path crosses a mount point or volume boundary; it was refused.", path, nil);
			return NO;
		}
		int nextFD = openat(currentFD, part.fileSystemRepresentation,
							O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
		if (nextFD < 0) {
			int openCode = errno;
			close(currentFD);
			if (error) *error = (openCode == ELOOP)
				? MADPrivateError(MADPrivateStorageErrorSymbolicLink,
					@"The MAD result cache path contains an intermediate symbolic link; it was refused.", path, nil)
				: MADPrivateSystemError(@"A managed result cache directory could not be opened safely.", path, openCode);
			return NO;
		}
		close(currentFD);
		currentFD = nextFD;
		struct stat opened;
		if (fstat(currentFD, &opened) != 0 || !S_ISDIR(opened.st_mode) ||
			opened.st_uid != geteuid() || opened.st_dev != anchorDev) {
			close(currentFD);
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
				@"A managed result cache directory changed type or ownership during validation.", path, nil);
			return NO;
		}
	}
	outContext->parentFD = currentFD;
	outContext->leaf = relative.lastObject;
	outContext->relative = relative;
	outContext->provenance = MADPrivatePathHasManagedProvenance(relative, appGroup);
	outContext->appGroup = appGroup;
	outContext->anchorDev = anchorDev;
	return YES;
}

static BOOL MADPosixStatLeaf(MADPosixPathContext *context,
							 struct stat *outStat,
							 BOOL *outExists,
							 NSError **error) {
	if (outExists != NULL) *outExists = NO;
	if (fstatat(context->parentFD, context->leaf.fileSystemRepresentation, outStat, AT_SYMLINK_NOFOLLOW) == 0) {
		if (outExists != NULL) *outExists = YES;
		return YES;
	}
	int code = errno;
	if (code == ENOENT) return YES;
	if (error) *error = MADPrivateSystemError(@"A MAD result cache entry could not be inspected.", context->leaf, code);
	return NO;
}

static BOOL MADPosixOpenExistingRegularAt(int parentFD,
										  NSString *leaf,
										  NSString *path,
										  int *outFD,
										  NSError **error) {
	if (outFD != NULL) *outFD = -1;
	int fd = openat(parentFD, leaf.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
	if (fd < 0 && (errno == EACCES || errno == EPERM)) {
		fd = openat(parentFD, leaf.fileSystemRepresentation, O_WRONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
	}
	if (fd >= 0) {
		if (outFD != NULL) *outFD = fd; else close(fd);
		return YES;
	}
	int code = errno;
	struct stat st;
	if (fstatat(parentFD, leaf.fileSystemRepresentation, &st, AT_SYMLINK_NOFOLLOW) == 0) {
		if (S_ISLNK(st.st_mode)) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
				@"The MAD result cache file is a symbolic link; it was refused without following or modifying its target.", path, nil);
		} else if (!S_ISREG(st.st_mode)) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
				@"A non-regular file occupies a MAD result cache file path; it was left unchanged.", path, nil);
		} else {
			if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be opened.", path, code);
		}
	} else if (errno == ENOENT) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorNotFound, @"The MAD result cache file does not exist.", path, nil);
	} else {
		if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be inspected.", path, errno);
	}
	return NO;
}

static BOOL MADPosixValidateExistingRegularDescriptor(int fd,
													  NSString *path,
													  dev_t expectedDev,
													  BOOL *outWasPrivate,
													  NSError **error) {
	if (outWasPrivate != NULL) *outWasPrivate = NO;
	struct stat st;
	if (fstat(fd, &st) != 0) {
		if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be inspected.", path, errno);
		return NO;
	}
	if (!S_ISREG(st.st_mode)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
			@"The MAD result cache entry is not a regular file; it was left unchanged.", path, nil);
		return NO;
	}
	if (st.st_uid != geteuid()) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorOwnershipMismatch,
			@"The MAD result cache file is owned by another user and cannot be made owner-private safely.", path, nil);
		return NO;
	}
	if (st.st_nlink != 1) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedHardLink,
			@"The MAD result cache file has an unexpected hard link; it was refused without modifying any linked file.", path, nil);
		return NO;
	}
	if (expectedDev != 0 && st.st_dev != expectedDev) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
			@"The MAD result cache file is a mount point or on another volume; it was refused.", path, nil);
		return NO;
	}
	if (!MADPosixValidateFilesystemFD(fd, path, error)) return NO;
	return MADPosixInspectFD(fd, path, NO, outWasPrivate, error);
}

static BOOL MADPosixValidateFileMetadata(NSString *path, const struct stat *st, BOOL *outPrivate, NSError **error) {
	return MADPosixMetadataIsPrivate(path, st, NO, outPrivate, error);
}

// Writing or copying over an existing permissive destination is a permission
// transition: like in-place repair it requires demonstrable managed namespace
// and artifact provenance.  An already-private destination retains the
// caller-provided storage contract, and new files may be created in a
// validated caller directory under a supported root.
static BOOL MADPosixValidateExistingWriteDestination(NSString *path,
													 const struct stat *st,
													 BOOL provenance,
													 NSString *leaf,
													 NSError **error) {
	BOOL wasPrivate = NO;
	if (!MADPosixMetadataIsPrivate(path, st, NO, &wasPrivate, error)) return NO;
	if (!wasPrivate && !(provenance && MADPrivateIsManagedArtifactName(leaf))) {
		if (error) {
			*error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
				@"The existing file is not in a recognized MAD-managed namespace with a managed artifact name; it was left unchanged.",
				path, nil);
		}
		return NO;
	}
	return YES;
}

static BOOL MADPosixActiveFileValidation(NSString *path,
										 const struct stat *st,
										 BOOL requirePrivate,
										 BOOL *outPrivate,
										 NSError **error) {
	BOOL wasPrivate = NO;
	if (!MADPosixValidateFileMetadata(path, st, &wasPrivate, error)) return NO;
	if (outPrivate != NULL) *outPrivate = wasPrivate;
	if (requirePrivate && !wasPrivate) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorDatabaseInUse,
			@"The MAD result cache file is in use by an active SQLite connection and is not owner-private; it cannot be repaired while open. Close the connection or refresh the result.", path, nil);
		return NO;
	}
	return YES;
}

static BOOL MADPosixPrepareFile(NSString *path, BOOL create, NSError **error) {
	MADPosixPathContext context;
	NSError *localError = nil;
	if (!MADPosixResolveParent(path, NO, YES, &context, &localError)) {
		if (!create && [localError.domain isEqualToString: MADPrivateStorageErrorDomain] &&
			localError.code == MADPrivateStorageErrorNotFound) {
			return YES;
		}
		if (create && [localError.domain isEqualToString: MADPrivateStorageErrorDomain] &&
			localError.code == MADPrivateStorageErrorNotFound) {
			localError = MADPrivateError(MADPrivateStorageErrorNotDirectory,
				@"The parent directory for a MAD result cache file does not exist.", path, nil);
		}
		if (error) *error = localError;
		return NO;
	}
	@try {
		for (;;) {
			struct stat lst;
			BOOL exists = NO;
			if (!MADPosixStatLeaf(&context, &lst, &exists, &localError)) {
				if (error) *error = localError;
				return NO;
			}
			if (!exists) {
				if (!create) return YES;
				BOOL created = NO;
				int fd = -1;
				@synchronized(MADPrivateRegistryLockObject()) {
					if (MADPrivatePathIsActiveDatabaseLocked(path)) {
						localError = MADPrivateError(MADPrivateStorageErrorDatabaseInUse,
							@"A managed file path is registered as an active SQLite database; it was not created or modified.", path, nil);
						fd = -2;
					} else {
						fd = openat(context.parentFD, context.leaf.fileSystemRepresentation,
									O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
						if (fd >= 0) {
							created = YES;
							struct stat st;
							BOOL wasPrivate = NO;
							if (fstat(fd, &st) != 0) {
								localError = MADPrivateSystemError(@"The new MAD result cache file could not be inspected.", path, errno);
							} else if (!S_ISREG(st.st_mode) || st.st_uid != geteuid() || st.st_nlink != 1) {
								localError = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
									@"The created MAD result cache file is not an owner-private regular file.", path, nil);
							} else if (st.st_dev != context.anchorDev) {
								localError = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
									@"The MAD result cache file is on another volume; it was refused.", path, nil);
							} else if (!MADPosixValidateFilesystemFD(fd, path, &localError)) {
								/* localError set */
							} else if (!MADPosixInspectFD(fd, path, NO, &wasPrivate, &localError)) {
								/* localError set */
							} else if (!wasPrivate && !MADPosixTightenFD(fd, path, NO, &localError)) {
								/* localError set */
							} else {
								close(fd);
								fd = -1;
								return YES;
							}
							if (fd >= 0) {
								close(fd);
								fd = -1;
							}
						} else {
							int code = errno;
							if (code == EEXIST) {
								/* retry as an existing file below */
								fd = -3;
							} else {
								localError = MADPrivateSystemError(@"The MAD result cache file could not be created privately.", path, code);
							}
						}
					}
				}
				if (created && fd != -1) {
					/* failure path inside synchronized; unlink our own created entry */
				}
				if (created) {
					(void)unlinkat(context.parentFD, context.leaf.fileSystemRepresentation, 0);
					if (error) *error = localError ?: MADPrivateError(MADPrivateStorageErrorIO,
						@"The MAD result cache file could not be prepared privately.", path, nil);
					return NO;
				}
				if (fd == -3) continue;
				if (error) *error = localError;
				return NO;
			}
			if (S_ISLNK(lst.st_mode)) {
				if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
					@"The MAD result cache file is a symbolic link; it was refused without following or modifying its target.", path, nil);
				return NO;
			}
			if (!S_ISREG(lst.st_mode)) {
				if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
					@"A non-regular file occupies a MAD result cache file path; it was left unchanged.", path, nil);
				return NO;
			}
			BOOL active = MADPrivateDatabasePathIsActive(path);
			if (active) {
				BOOL wasPrivate = NO;
				if (!MADPosixActiveFileValidation(path, &lst, YES, &wasPrivate, &localError)) {
					if (error) *error = localError;
					return NO;
				}
				return YES;
			}
			BOOL ok = NO;
			@synchronized(MADPrivateRegistryLockObject()) {
				if (MADPrivatePathIsActiveDatabaseLocked(path)) {
					BOOL wasPrivate = NO;
					if (!MADPosixActiveFileValidation(path, &lst, YES, &wasPrivate, &localError)) {
						ok = NO;
					} else {
						ok = YES;
					}
				} else {
					int fd = -1;
					if (!MADPosixOpenExistingRegularAt(context.parentFD, context.leaf, path, &fd, &localError)) {
						ok = NO;
					} else {
						BOOL wasPrivate = NO;
						if (!MADPosixValidateExistingRegularDescriptor(fd, path, context.anchorDev, &wasPrivate, &localError)) {
							close(fd);
							ok = NO;
						} else if (wasPrivate) {
							close(fd);
							ok = YES;
						} else if (!(context.provenance && MADPrivateIsManagedArtifactName(context.leaf))) {
							close(fd);
							localError = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
								@"The existing file is not in a recognized MAD-managed namespace with a managed artifact name; it was left unchanged.",
								path, nil);
							ok = NO;
						} else if (!MADPosixTightenFD(fd, path, NO, &localError)) {
							close(fd);
							ok = NO;
						} else {
							close(fd);
							ok = YES;
						}
					}
				}
			}
			if (!ok) {
				if (error) *error = localError;
				return NO;
			}
			return YES;
		}
	} @finally {
		if (context.parentFD >= 0) close(context.parentFD);
	}
}

static BOOL MADPosixValidateFile(NSString *path, NSError **error) {
	MADPosixPathContext context;
	NSError *localError = nil;
	if (!MADPosixResolveParent(path, NO, YES, &context, &localError)) {
		if ([localError.domain isEqualToString: MADPrivateStorageErrorDomain] &&
			localError.code == MADPrivateStorageErrorNotFound) {
			localError = MADPrivateError(MADPrivateStorageErrorNotFound,
				@"The MAD result cache file does not exist.", path, nil);
		}
		if (error) *error = localError;
		return NO;
	}
	struct stat lst;
	BOOL exists = NO;
	BOOL ok = NO;
	if (!MADPosixStatLeaf(&context, &lst, &exists, &localError)) {
		if (error) *error = localError;
	} else if (!exists) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorNotFound,
			@"The MAD result cache file does not exist.", path, nil);
	} else if (S_ISLNK(lst.st_mode)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
			@"The MAD result cache file is a symbolic link; it was refused without following or modifying its target.", path, nil);
	} else if (!S_ISREG(lst.st_mode)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
			@"The MAD result cache entry is not a regular file; it was left unchanged.", path, nil);
	} else if (lst.st_dev != context.anchorDev) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
			@"The MAD result cache file is on another volume; it was refused.", path, nil);
	} else {
		BOOL wasPrivate = NO;
		if (!MADPosixValidateFileMetadata(path, &lst, &wasPrivate, &localError)) {
			if (error) *error = localError;
		} else if (!wasPrivate) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
				@"The MAD result cache file is not owner-private; it was left unchanged and cannot be trusted.", path, nil);
		} else {
			ok = YES;
		}
	}
	close(context.parentFD);
	return ok;
}

static BOOL MADPosixPrepareDirectoryFD(int fd,
									   NSString *path,
									   BOOL provenance,
									   BOOL allowSubdirectory,
									   BOOL scanChildren,
									   NSError **error);

static BOOL MADPosixTightenEntryAt(int dirfd,
								   NSString *name,
								   NSString *directoryPath,
								   BOOL allowSubdirectory,
								   BOOL provenance,
								   NSError **error) {
	NSString *entryPath = [directoryPath stringByAppendingPathComponent: name];
	BOOL subdirName = MADPrivateIsManagedSubdirectoryName(name);
	struct stat lst;
	if (fstatat(dirfd, name.fileSystemRepresentation, &lst, AT_SYMLINK_NOFOLLOW) != 0) {
		if (errno == ENOENT) return YES;
		if (error) *error = MADPrivateSystemError(@"A MAD result cache entry could not be inspected.", entryPath, errno);
		return NO;
	}
	if (S_ISLNK(lst.st_mode)) {
		// Leave an unexpected link untouched; any active use as a managed
		// artifact is refused by the file validation before read or write.
		return YES;
	}
	if (subdirName) {
		if (!S_ISDIR(lst.st_mode)) return YES;
		if (!allowSubdirectory) return YES;
		if (lst.st_uid != geteuid()) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorOwnershipMismatch,
				@"A nested managed result cache directory is owned by another user.", entryPath, nil);
			return NO;
		}
		int subfd = openat(dirfd, name.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
		if (subfd < 0) {
			int code = errno;
			if (code == ENOENT) return YES;
			if (error) *error = (code == ELOOP)
				? MADPrivateError(MADPrivateStorageErrorSymbolicLink,
					@"A nested managed result cache directory is a symbolic link; it was refused.", entryPath, nil)
				: MADPrivateSystemError(@"A nested managed result cache directory could not be opened.", entryPath, code);
			return NO;
		}
		BOOL ok = MADPosixPrepareDirectoryFD(subfd, entryPath, provenance, NO, YES, error);
		close(subfd);
		return ok;
	}
	if (!S_ISREG(lst.st_mode)) {
		// An unrelated non-regular entry that merely shares an artifact
		// filename shape is preserved untouched.
		return YES;
	}
	NSString *fullPath = entryPath;
	if (MADPrivateDatabasePathIsActive(fullPath)) {
		BOOL wasPrivate = NO;
		return MADPosixActiveFileValidation(fullPath, &lst, YES, &wasPrivate, error);
	}
	BOOL ok = NO;
	@synchronized(MADPrivateRegistryLockObject()) {
		if (MADPrivatePathIsActiveDatabaseLocked(fullPath)) {
			BOOL wasPrivate = NO;
			ok = MADPosixActiveFileValidation(fullPath, &lst, YES, &wasPrivate, error);
		} else {
			int fd = -1;
			NSError *localError = nil;
			if (!MADPosixOpenExistingRegularAt(dirfd, name, fullPath, &fd, &localError)) {
				if (localError != nil && error) *error = localError;
				ok = NO;
			} else {
				struct stat parentStat;
				dev_t expectedDev = 0;
				if (fstat(dirfd, &parentStat) == 0) expectedDev = parentStat.st_dev;
				BOOL wasPrivate = NO;
				if (!MADPosixValidateExistingRegularDescriptor(fd, fullPath, expectedDev, &wasPrivate, &localError)) {
					if (localError != nil && error) *error = localError;
					ok = NO;
				} else if (wasPrivate) {
					ok = YES;
				} else if (!(provenance && MADPrivateIsManagedArtifactName(name))) {
					if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
						@"A managed cache entry is not in a recognized MAD-managed namespace; it was left unchanged.",
						fullPath, nil);
					ok = NO;
				} else {
					ok = MADPosixTightenFD(fd, fullPath, NO, &localError);
					if (!ok && localError != nil && error) *error = localError;
				}
				close(fd);
			}
		}
	}
	return ok;
}

static BOOL MADPosixScanDirectoryEntries(int dirfd,
										 NSString *directoryPath,
										 BOOL allowSubdirectory,
										 BOOL provenance,
										 NSError **error) {
	int dupfd = dup(dirfd);
	if (dupfd < 0) {
		if (error) *error = MADPrivateSystemError(@"The result cache directory could not be inspected.", directoryPath, errno);
		return NO;
	}
	DIR *dir = fdopendir(dupfd);
	if (dir == NULL) {
		int code = errno;
		close(dupfd);
		if (error) *error = MADPrivateSystemError(@"The result cache directory could not be inspected.", directoryPath, code);
		return NO;
	}
	BOOL ok = YES;
	rewinddir(dir);
	for (;;) {
		errno = 0;
		struct dirent *ent = readdir(dir);
		if (ent == NULL) {
			if (errno != 0 && ok) {
				if (error) *error = MADPrivateSystemError(@"The result cache directory could not be enumerated.", directoryPath, errno);
				ok = NO;
			}
			break;
		}
		NSString *name = [NSString stringWithUTF8String: ent->d_name];
		if (name.length == 0 || [name isEqualToString: @"."] || [name isEqualToString: @".."]) continue;
		if (!MADPrivateIsManagedArtifactName(name) && !MADPrivateIsManagedSubdirectoryName(name)) continue;
		NSError *entryError = nil;
		if (!MADPosixTightenEntryAt(dirfd, name, directoryPath, allowSubdirectory, provenance, &entryError)) {
			if (error && *error == nil) *error = entryError ?: MADPrivateError(MADPrivateStorageErrorIO,
				@"A managed result cache entry could not be protected; existing files were preserved.", directoryPath, nil);
			ok = NO;
			break;
		}
	}
	closedir(dir);
	return ok;
}

/// Repairs an existing directory descriptor.  The directory is tightened only
/// after all requested child repairs succeed, so a failed attempt leaves the
/// parent non-private and a retry still performs the child checks.
static BOOL MADPosixPrepareDirectoryFD(int fd,
									   NSString *path,
									   BOOL provenance,
									   BOOL allowSubdirectory,
									   BOOL scanChildren,
									   NSError **error) {
	struct stat st;
	if (fstat(fd, &st) != 0) {
		if (error) *error = MADPrivateSystemError(@"The result cache directory could not be inspected.", path, errno);
		return NO;
	}
	if (!S_ISDIR(st.st_mode)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
			@"A non-directory file occupies the MAD result cache directory path; it was left unchanged.", path, nil);
		return NO;
	}
	if (st.st_uid != geteuid()) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorOwnershipMismatch,
			@"The MAD result cache directory is owned by another user and cannot be made owner-private safely.", path, nil);
		return NO;
	}
	if (!MADPosixValidateFilesystemFD(fd, path, error)) return NO;
	BOOL wasPrivate = NO;
	if (!MADPosixInspectFD(fd, path, YES, &wasPrivate, error)) return NO;
	if (wasPrivate) return YES;
	if (!(provenance && MADPrivateIsRecognizedManagedDirectoryName(path.lastPathComponent))) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
			@"The existing directory is not a recognized MAD-managed result namespace; it was left unchanged.", path, nil);
		return NO;
	}
	if (scanChildren) {
		NSError *scanError = nil;
		if (!MADPosixScanDirectoryEntries(fd, path, allowSubdirectory, provenance, &scanError)) {
			if (error) *error = scanError ?: MADPrivateError(MADPrivateStorageErrorIO,
				@"A managed result cache entry could not be protected; the directory was left unchanged.", path, nil);
			return NO;
		}
	}
	if (!MADPosixTightenFD(fd, path, YES, error)) return NO;
	BOOL nowPrivate = NO;
	if (!MADPosixInspectFD(fd, path, YES, &nowPrivate, error)) return NO;
	if (!nowPrivate) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
			@"The MAD result cache directory could not be verified as owner-private.", path, nil);
		return NO;
	}
	return YES;
}

static BOOL MADPosixPrepareDirectory(NSString *path, BOOL create, NSError **error) {
	MADPosixPathContext context;
	NSError *localError = nil;
	if (!MADPosixResolveParent(path, create, NO, &context, &localError)) {
		if (!create && [localError.domain isEqualToString: MADPrivateStorageErrorDomain] &&
			localError.code == MADPrivateStorageErrorNotFound) {
			return YES;
		}
		if (error) *error = localError;
		return NO;
	}
	@try {
		struct stat lst;
		BOOL exists = NO;
		if (!MADPosixStatLeaf(&context, &lst, &exists, &localError)) {
			if (error) *error = localError;
			return NO;
		}
		if (!exists) {
			if (!create) return YES;
			BOOL created = NO;
			if (mkdirat(context.parentFD, context.leaf.fileSystemRepresentation, 0700) == 0) {
				created = YES;
			} else if (errno != EEXIST) {
				int code = errno;
				if (error) *error = MADPrivateSystemError(@"The MAD result cache directory could not be created privately.", path, code);
				return NO;
			}
			if (created) {
				struct stat createdStat;
				if (fstatat(context.parentFD, context.leaf.fileSystemRepresentation, &createdStat, AT_SYMLINK_NOFOLLOW) != 0) {
					int code = errno;
					(void)unlinkat(context.parentFD, context.leaf.fileSystemRepresentation, AT_REMOVEDIR);
					if (error) *error = MADPrivateSystemError(@"The new MAD result cache directory could not be inspected.", path, code);
					return NO;
				}
				int dirFD = openat(context.parentFD, context.leaf.fileSystemRepresentation,
								   O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
				if (dirFD < 0) {
					int code = errno;
					(void)unlinkat(context.parentFD, context.leaf.fileSystemRepresentation, AT_REMOVEDIR);
					if (error) *error = MADPrivateSystemError(@"The new MAD result cache directory could not be opened.", path, code);
					return NO;
				}
				struct stat fst;
				BOOL createdPrivate = NO;
				BOOL ok = YES;
				if (fstat(dirFD, &fst) != 0 || !S_ISDIR(fst.st_mode) ||
					fst.st_uid != geteuid() || fst.st_dev != context.anchorDev) {
					ok = NO;
					localError = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
						@"The created MAD result cache directory is not an owner-private directory.", path, nil);
				} else if (!MADPosixValidateFilesystemFD(dirFD, path, &localError)) {
					ok = NO;
				} else if (!MADPosixInspectFD(dirFD, path, YES, &createdPrivate, &localError)) {
					ok = NO;
				} else if (!createdPrivate && !MADPosixTightenFD(dirFD, path, YES, &localError)) {
					ok = NO;
				} else if (!MADPosixInspectFD(dirFD, path, YES, &createdPrivate, &localError)) {
					ok = NO;
				} else if (!createdPrivate) {
					ok = NO;
					localError = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
						@"The new MAD result cache directory could not be verified as owner-private.", path, nil);
				}
				close(dirFD);
				if (!ok) {
					(void)unlinkat(context.parentFD, context.leaf.fileSystemRepresentation, AT_REMOVEDIR);
					if (error) *error = localError;
					return NO;
				}
				return YES;
			}
			/* another creator won the race: fall through to existing path */
			if (!MADPosixStatLeaf(&context, &lst, &exists, &localError)) {
				if (error) *error = localError;
				return NO;
			}
			if (!exists) {
				if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
					@"The new MAD result cache directory could not be inspected.", path, nil);
				return NO;
			}
		}
		if (S_ISLNK(lst.st_mode)) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
				@"The MAD result cache directory is a symbolic link; it was refused without following or modifying its target.", path, nil);
			return NO;
		}
		if (!S_ISDIR(lst.st_mode)) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
				@"A non-directory file occupies the MAD result cache directory path; it was left unchanged.", path, nil);
			return NO;
		}
		if (lst.st_uid != geteuid()) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorOwnershipMismatch,
				@"The MAD result cache directory is owned by another user and cannot be made owner-private safely.", path, nil);
			return NO;
		}
		if (lst.st_dev != context.anchorDev) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
				@"The MAD result cache directory is a mount point or another volume; it was refused rather than modified.", path, nil);
			return NO;
		}
		struct stat parentStat;
		if (fstat(context.parentFD, &parentStat) == 0 && parentStat.st_dev != lst.st_dev) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
				@"The MAD result cache directory is a mount point or another volume; it was refused rather than modified.", path, nil);
			return NO;
		}
		int dirFD = openat(context.parentFD, context.leaf.fileSystemRepresentation,
						   O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
		if (dirFD < 0) {
			int code = errno;
			if (error) *error = (code == ELOOP)
				? MADPrivateError(MADPrivateStorageErrorSymbolicLink,
					@"The MAD result cache directory is a symbolic link; it was refused.", path, nil)
				: MADPrivateSystemError(@"The MAD result cache directory could not be opened safely.", path, code);
			return NO;
		}
		BOOL ok = MADPosixPrepareDirectoryFD(dirFD, path, context.provenance, YES, YES, &localError);
		close(dirFD);
		if (!ok) {
			if (error) *error = localError;
			return NO;
		}
		return YES;
	} @finally {
		if (context.parentFD >= 0) close(context.parentFD);
	}
}

static BOOL MADPosixWriteDataPrivate(NSData *data, NSString *path, NSError **error) {
	MADPosixPathContext context;
	NSError *localError = nil;
	if (!MADPosixResolveParent(path, NO, YES, &context, &localError)) {
		if ([localError.domain isEqualToString: MADPrivateStorageErrorDomain] &&
			localError.code == MADPrivateStorageErrorNotFound) {
			localError = MADPrivateError(MADPrivateStorageErrorNotDirectory,
				@"The parent directory for a MAD result cache file does not exist.", path, nil);
		}
		if (error) *error = localError;
		return NO;
	}
	@try {
		struct stat existingStat;
		BOOL existed = NO;
		if (!MADPosixStatLeaf(&context, &existingStat, &existed, &localError)) {
			if (error) *error = localError;
			return NO;
		}
		if (existed) {
			if (S_ISLNK(existingStat.st_mode)) {
				if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
					@"The MAD result cache file destination is a symbolic link; it was refused without following its target.", path, nil);
				return NO;
			}
			if (!S_ISREG(existingStat.st_mode)) {
				if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
					@"A non-regular file occupies the MAD result cache file destination; it was left unchanged.", path, nil);
				return NO;
			}
			if (existingStat.st_uid != geteuid()) {
				if (error) *error = MADPrivateError(MADPrivateStorageErrorOwnershipMismatch,
					@"The MAD result cache file destination is owned by another user.", path, nil);
				return NO;
			}
			if (existingStat.st_nlink != 1) {
				if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedHardLink,
					@"The MAD result cache file destination has an unexpected hard link; it was left unchanged.", path, nil);
				return NO;
			}
		}
		if (MADPrivateDatabasePathIsActive(path)) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorDatabaseInUse,
				@"The MAD result cache destination is an active SQLite database; it was not replaced.", path, nil);
			return NO;
		}
		if (existed && !MADPosixValidateExistingWriteDestination(path, &existingStat,
																 context.provenance, context.leaf, error)) {
			return NO;
		}
		NSString *tempName = [NSString stringWithFormat: @".mad-private-%@.tmp", NSUUID.UUID.UUIDString.lowercaseString];
		int fd = openat(context.parentFD, tempName.UTF8String, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
		if (fd < 0) {
			int code = errno;
			if (error) *error = MADPrivateSystemError(@"A private temporary file could not be created for the result cache.", path, code);
			return NO;
		}
		BOOL ok = YES;
		struct stat tempStat;
		BOOL tempPrivate = NO;
		if (fstat(fd, &tempStat) != 0 || !S_ISREG(tempStat.st_mode) ||
			tempStat.st_uid != geteuid() || tempStat.st_nlink != 1) {
			localError = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
				@"The private temporary result cache file is not an owner-private regular file.", path, nil);
			ok = NO;
		} else if (tempStat.st_dev != context.anchorDev) {
			localError = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
				@"The private temporary result cache file is on another volume.", path, nil);
			ok = NO;
		} else if (!MADPosixValidateFilesystemFD(fd, path, &localError)) {
			ok = NO;
		} else if (!MADPosixInspectFD(fd, path, NO, &tempPrivate, &localError)) {
			ok = NO;
		} else if (!tempPrivate && !MADPosixTightenFD(fd, path, NO, &localError)) {
			ok = NO;
		}
		if (ok) {
			NSString *tempPath = [path.stringByDeletingLastPathComponent stringByAppendingPathComponent: tempName];
			ok = MADPrivateApplyAppleFileProtection(tempPath, &localError);
		}
		const uint8_t *bytes = data.bytes;
		NSUInteger total = data.length;
		NSUInteger written = 0;
		while (ok && written < total) {
			ssize_t chunk = write(fd, bytes + written, total - written);
			if (chunk < 0) {
				if (errno == EINTR) continue;
				int code = errno;
				localError = MADPrivateSystemError(@"The MAD result cache file could not be written.", path, code);
				ok = NO;
				break;
			}
			if (chunk == 0) {
				localError = MADPrivateError(MADPrivateStorageErrorIO,
					@"The MAD result cache file write made no progress.", path, nil);
				ok = NO;
				break;
			}
			written += (NSUInteger)chunk;
		}
		if (close(fd) != 0 && ok) {
			int code = errno;
			localError = MADPrivateSystemError(@"The MAD result cache file could not be closed.", path, code);
			ok = NO;
		}
		if (ok) {
			@synchronized(MADPrivateRegistryLockObject()) {
				if (MADPrivatePathIsActiveDatabaseLocked(path)) {
					localError = MADPrivateError(MADPrivateStorageErrorDatabaseInUse,
						@"The MAD result cache destination became an active SQLite database; it was not replaced.", path, nil);
					ok = NO;
				} else {
					struct stat currentStat;
					BOOL stillSame = YES;
					int statResult = fstatat(context.parentFD, context.leaf.fileSystemRepresentation,
											 &currentStat, AT_SYMLINK_NOFOLLOW);
					if (existed) {
						stillSame = statResult == 0 &&
							currentStat.st_dev == existingStat.st_dev &&
							currentStat.st_ino == existingStat.st_ino;
					} else {
						stillSame = statResult != 0 && errno == ENOENT;
					}
					if (!stillSame) {
						localError = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
							@"The MAD result cache destination changed while it was being replaced; it was left unchanged.", path, nil);
						ok = NO;
					} else if (renameat(context.parentFD, tempName.UTF8String, context.parentFD,
										context.leaf.UTF8String) != 0) {
						int code = errno;
						localError = MADPrivateSystemError(@"The MAD result cache file could not be replaced atomically.", path, code);
						ok = NO;
					}
				}
			}
		}
		if (!ok) (void)unlinkat(context.parentFD, tempName.UTF8String, 0);
		if (!ok) {
			if (error) *error = localError;
			return NO;
		}
		return YES;
	} @finally {
		if (context.parentFD >= 0) close(context.parentFD);
	}
}

static BOOL MADPosixWriteFileCustom(NSString *path,
									 BOOL durable,
									 NSError **error,
									 BOOL (^writer)(NSURL *temporaryURL, NSError **error)) {
	MADPosixPathContext context;
	NSError *localError = nil;
	if (!MADPosixResolveParent(path, NO, YES, &context, &localError)) {
		if ([localError.domain isEqualToString: MADPrivateStorageErrorDomain] &&
			localError.code == MADPrivateStorageErrorNotFound) {
			localError = MADPrivateError(MADPrivateStorageErrorNotDirectory,
				@"The parent directory for a MAD result cache file does not exist.", path, nil);
		}
		if (error) *error = localError;
		return NO;
	}
	@try {
		struct stat existingStat;
		BOOL existed = NO;
		if (!MADPosixStatLeaf(&context, &existingStat, &existed, &localError)) {
			if (error) *error = localError;
			return NO;
		}
		if (existed) {
			if (S_ISLNK(existingStat.st_mode)) {
				if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
					@"The MAD result cache file destination is a symbolic link; it was refused without following its target.", path, nil);
				return NO;
			}
			if (!S_ISREG(existingStat.st_mode)) {
				if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
					@"A non-regular file occupies the MAD result cache file destination; it was left unchanged.", path, nil);
				return NO;
			}
			if (existingStat.st_uid != geteuid()) {
				if (error) *error = MADPrivateError(MADPrivateStorageErrorOwnershipMismatch,
					@"The MAD result cache file destination is owned by another user.", path, nil);
				return NO;
			}
			if (existingStat.st_nlink != 1) {
				if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedHardLink,
					@"The MAD result cache file destination has an unexpected hard link; it was left unchanged.", path, nil);
				return NO;
			}
		}
		if (MADPrivateDatabasePathIsActive(path)) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorDatabaseInUse,
				@"The MAD result cache destination is an active SQLite database; it was not replaced.", path, nil);
			return NO;
		}
		if (existed && !MADPosixValidateExistingWriteDestination(path, &existingStat,
																 context.provenance, context.leaf, error)) {
			return NO;
		}
		NSString *tempName = [NSString stringWithFormat: @".mad-private-%@.tmp", NSUUID.UUID.UUIDString.lowercaseString];
		NSString *tempPath = [path.stringByDeletingLastPathComponent stringByAppendingPathComponent: tempName];
		int fd = openat(context.parentFD, tempName.UTF8String, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
		if (fd < 0) {
			int code = errno;
			if (error) *error = MADPrivateSystemError(@"A private temporary file could not be created for the result cache.", path, code);
			return NO;
		}
		struct stat tempStat;
		memset(&tempStat, 0, sizeof(tempStat));
		BOOL tempPrivate = NO;
		BOOL ok = YES;
		if (fstat(fd, &tempStat) != 0 || !S_ISREG(tempStat.st_mode) ||
			tempStat.st_uid != geteuid() || tempStat.st_nlink != 1) {
			localError = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
				@"The private temporary result cache file is not an owner-private regular file.", path, nil);
			ok = NO;
		} else if (tempStat.st_dev != context.anchorDev) {
			localError = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
				@"The private temporary result cache file is on another volume.", path, nil);
			ok = NO;
		} else if (!MADPosixValidateFilesystemFD(fd, path, &localError)) {
			ok = NO;
		} else if (!MADPosixInspectFD(fd, path, NO, &tempPrivate, &localError)) {
			ok = NO;
		} else if (!tempPrivate && !MADPosixTightenFD(fd, path, NO, &localError)) {
			ok = NO;
		}
		if (ok) ok = MADPrivateApplyAppleFileProtection(tempPath, &localError);
		if (close(fd) != 0 && ok) {
			int code = errno;
			localError = MADPrivateSystemError(@"The private temporary result cache file could not be closed.", path, code);
			ok = NO;
		}
		if (!ok) {
			(void)unlinkat(context.parentFD, tempName.UTF8String, 0);
			if (error) *error = localError;
			return NO;
		}
		NSError *writerError = nil;
		BOOL wrote = writer ? writer([NSURL fileURLWithPath: tempPath], &writerError) : NO;
		if (!wrote) {
			(void)unlinkat(context.parentFD, tempName.UTF8String, 0);
			for (NSString *suffix in @[ @"-journal", @"-wal", @"-shm" ]) {
				(void)unlinkat(context.parentFD, [tempName stringByAppendingString: suffix].UTF8String, 0);
			}
			if (error) *error = writerError ?: MADPrivateError(MADPrivateStorageErrorIO,
				@"The private result cache file could not be produced.", path, nil);
			return NO;
		}
		// The writer must have closed its handles; validate the temporary file is
		// still the private regular inode we created before publishing it.
		struct stat afterStat;
		if (fstatat(context.parentFD, tempName.UTF8String, &afterStat, AT_SYMLINK_NOFOLLOW) != 0 ||
			!S_ISREG(afterStat.st_mode) || afterStat.st_uid != geteuid() || afterStat.st_nlink != 1 ||
			afterStat.st_dev != tempStat.st_dev || afterStat.st_ino != tempStat.st_ino ||
			(afterStat.st_mode & 0077) != 0) {
			localError = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
				@"The private temporary result cache file changed while it was being written; it was discarded.", path, nil);
			(void)unlinkat(context.parentFD, tempName.UTF8String, 0);
			if (error) *error = localError;
			return NO;
		}
#if defined(__APPLE__)
		BOOL tempAclPrivate = YES;
		if (!MADAppleACLPathIsPrivate(tempPath, &tempAclPrivate, &localError) || !tempAclPrivate) {
			(void)unlinkat(context.parentFD, tempName.UTF8String, 0);
			if (error) *error = localError ?: MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
				@"The private temporary result cache file is no longer owner-private; it was discarded.", path, nil);
			return NO;
		}
#endif
		for (NSString *suffix in @[ @"-journal", @"-wal", @"-shm" ]) {
			struct stat sidecar;
			if (fstatat(context.parentFD, [tempName stringByAppendingString: suffix].UTF8String,
						&sidecar, AT_SYMLINK_NOFOLLOW) == 0) {
				localError = MADPrivateError(MADPrivateStorageErrorIO,
					@"The temporary result database left a journal or WAL sidecar behind; it was not published.", path, nil);
				(void)unlinkat(context.parentFD, tempName.UTF8String, 0);
				for (NSString *cleanup in @[ @"-journal", @"-wal", @"-shm" ]) {
					(void)unlinkat(context.parentFD, [tempName stringByAppendingString: cleanup].UTF8String, 0);
				}
				if (error) *error = localError;
				return NO;
			}
		}
		if (durable) {
			int syncFD = openat(context.parentFD, tempName.UTF8String, O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
			if (syncFD < 0 || fsync(syncFD) != 0) {
				int code = errno;
				if (syncFD >= 0) close(syncFD);
				(void)unlinkat(context.parentFD, tempName.UTF8String, 0);
				if (error) *error = MADPrivateSystemError(@"The copied MAD result cache file could not be flushed durably.", path, code);
				return NO;
			}
			close(syncFD);
		}
		BOOL renamed = NO;
		@synchronized(MADPrivateRegistryLockObject()) {
			if (MADPrivatePathIsActiveDatabaseLocked(path)) {
				localError = MADPrivateError(MADPrivateStorageErrorDatabaseInUse,
					@"The MAD result cache destination became an active SQLite database; it was not replaced.", path, nil);
			} else {
				struct stat currentStat;
				BOOL stillSame = YES;
				int statResult = fstatat(context.parentFD, context.leaf.fileSystemRepresentation,
										 &currentStat, AT_SYMLINK_NOFOLLOW);
				if (existed) {
					stillSame = statResult == 0 &&
						currentStat.st_dev == existingStat.st_dev &&
						currentStat.st_ino == existingStat.st_ino;
				} else {
					stillSame = statResult != 0 && errno == ENOENT;
				}
				if (!stillSame) {
					localError = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
						@"The MAD result cache destination changed while it was being replaced; it was left unchanged.", path, nil);
				} else if (renameat(context.parentFD, tempName.UTF8String, context.parentFD,
									context.leaf.UTF8String) != 0) {
					int code = errno;
					localError = MADPrivateSystemError(@"The MAD result cache file could not be replaced atomically.", path, code);
				} else {
					renamed = YES;
				}
			}
		}
		if (!renamed) {
			(void)unlinkat(context.parentFD, tempName.UTF8String, 0);
			if (error) *error = localError;
			return NO;
		}
		return YES;
	} @finally {
		if (context.parentFD >= 0) close(context.parentFD);
	}
}

static BOOL MADPosixCopyFilePrivate(NSString *sourcePath, NSString *destinationPath, BOOL durable, NSError **error) {
	MADPosixPathContext sourceContext;
	MADPosixPathContext destinationContext;
	sourceContext.parentFD = -1;
	sourceContext.leaf = nil;
	sourceContext.relative = nil;
	sourceContext.provenance = NO;
	sourceContext.appGroup = NO;
	sourceContext.anchorDev = 0;
	destinationContext.parentFD = -1;
	destinationContext.leaf = nil;
	destinationContext.relative = nil;
	destinationContext.provenance = NO;
	destinationContext.appGroup = NO;
	destinationContext.anchorDev = 0;
	NSError *localError = nil;
	BOOL haveSource = MADPosixResolveParent(sourcePath, NO, NO, &sourceContext, &localError);
	if (!haveSource) {
		if (error) *error = localError;
		return NO;
	}
	if (!MADPosixResolveParent(destinationPath, NO, YES, &destinationContext, &localError)) {
		if ([localError.domain isEqualToString: MADPrivateStorageErrorDomain] &&
			localError.code == MADPrivateStorageErrorNotFound) {
			localError = MADPrivateError(MADPrivateStorageErrorNotDirectory,
				@"The parent directory for a MAD result cache file does not exist.", destinationPath, nil);
		}
		if (sourceContext.parentFD >= 0) close(sourceContext.parentFD);
		if (error) *error = localError;
		return NO;
	}
	@try {
		struct stat sourceStat;
		BOOL sourceExists = NO;
		if (!MADPosixStatLeaf(&sourceContext, &sourceStat, &sourceExists, &localError)) {
			if (error) *error = localError;
			return NO;
		}
		if (!sourceExists) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorNotFound,
				@"The source result file does not exist.", sourcePath, nil);
			return NO;
		}
		if (S_ISLNK(sourceStat.st_mode)) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
				@"The source result file is a symbolic link; it was refused without following its target.", sourcePath, nil);
			return NO;
		}
		if (!S_ISREG(sourceStat.st_mode)) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
				@"The source result file is not a regular file.", sourcePath, nil);
			return NO;
		}
		if (sourceStat.st_uid != geteuid()) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorOwnershipMismatch,
				@"The source result file is not owned by the current user.", sourcePath, nil);
			return NO;
		}
		if (sourceStat.st_nlink != 1) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedHardLink,
				@"The source result file has an unexpected hard link; it was refused.", sourcePath, nil);
			return NO;
		}
		if (sourceStat.st_dev != sourceContext.anchorDev) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
				@"The source result file is on another volume; it was refused.", sourcePath, nil);
			return NO;
		}
		struct stat existingStat;
		BOOL existed = NO;
		if (!MADPosixStatLeaf(&destinationContext, &existingStat, &existed, &localError)) {
			if (error) *error = localError;
			return NO;
		}
		if (existed) {
			if (S_ISLNK(existingStat.st_mode)) {
				if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
					@"The MAD result cache file destination is a symbolic link; it was refused without following its target.", destinationPath, nil);
				return NO;
			}
			if (!S_ISREG(existingStat.st_mode)) {
				if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
					@"A non-regular file occupies the MAD result cache file destination; it was left unchanged.", destinationPath, nil);
				return NO;
			}
			if (existingStat.st_uid != geteuid()) {
				if (error) *error = MADPrivateError(MADPrivateStorageErrorOwnershipMismatch,
					@"The MAD result cache file destination is owned by another user.", destinationPath, nil);
				return NO;
			}
			if (existingStat.st_nlink != 1) {
				if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedHardLink,
					@"The MAD result cache file destination has an unexpected hard link; it was left unchanged.", destinationPath, nil);
				return NO;
			}
		}
		if (MADPrivateDatabasePathIsActive(sourcePath)) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorDatabaseInUse,
				@"The source result file is an active SQLite database and cannot be copied through an independent descriptor; close it or use SQLite backup.", sourcePath, nil);
			return NO;
		}
		if (MADPrivateDatabasePathIsActive(destinationPath)) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorDatabaseInUse,
				@"The MAD result cache destination is an active SQLite database; it was not replaced.", destinationPath, nil);
			return NO;
		}
		if (existed && !MADPosixValidateExistingWriteDestination(destinationPath, &existingStat,
																 destinationContext.provenance,
																 destinationContext.leaf, error)) {
			return NO;
		}
		BOOL ok = NO;
		NSString *tempName = [NSString stringWithFormat: @".mad-private-%@.tmp", NSUUID.UUID.UUIDString.lowercaseString];
		@synchronized(MADPrivateRegistryLockObject()) {
			if (MADPrivatePathIsActiveDatabaseLocked(sourcePath) ||
				MADPrivatePathIsActiveDatabaseLocked(destinationPath)) {
				localError = MADPrivateError(MADPrivateStorageErrorDatabaseInUse,
					@"The source or destination is an active SQLite database; the copy was refused.", destinationPath, nil);
				ok = NO;
			} else {
				int sourceFD = -1;
				if (!MADPosixOpenExistingRegularAt(sourceContext.parentFD, sourceContext.leaf, sourcePath, &sourceFD, &localError)) {
					ok = NO;
				} else {
					struct stat openedSource;
					memset(&openedSource, 0, sizeof(openedSource));
					int sourceStatResult = fstat(sourceFD, &openedSource);
					if (sourceStatResult != 0 || !S_ISREG(openedSource.st_mode) ||
						openedSource.st_uid != geteuid() || openedSource.st_nlink != 1) {
						localError = MADPrivateError((sourceStatResult != 0 || !S_ISREG(openedSource.st_mode))
							? MADPrivateStorageErrorUnexpectedFileType
							: (openedSource.st_uid != geteuid() ? MADPrivateStorageErrorOwnershipMismatch : MADPrivateStorageErrorUnexpectedHardLink),
							@"The source result file changed or is not a current-user-owned regular file.", sourcePath, nil);
						close(sourceFD);
						ok = NO;
					} else {
						int fd = openat(destinationContext.parentFD, tempName.UTF8String,
										O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
						if (fd < 0) {
							int code = errno;
							localError = MADPrivateSystemError(@"A private temporary file could not be created for the result copy.", destinationPath, code);
							close(sourceFD);
							ok = NO;
						} else {
							struct stat tempStat;
							BOOL tempPrivate = NO;
							BOOL tempOK = YES;
							if (fstat(fd, &tempStat) != 0 || !S_ISREG(tempStat.st_mode) ||
								tempStat.st_uid != geteuid() || tempStat.st_nlink != 1) {
								localError = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
									@"The private temporary result copy is not an owner-private regular file.", destinationPath, nil);
								tempOK = NO;
							} else if (tempStat.st_dev != destinationContext.anchorDev) {
								localError = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
									@"The private temporary result copy is on another volume.", destinationPath, nil);
								tempOK = NO;
							} else if (!MADPosixValidateFilesystemFD(fd, destinationPath, &localError)) {
								tempOK = NO;
							} else if (!MADPosixInspectFD(fd, destinationPath, NO, &tempPrivate, &localError)) {
								tempOK = NO;
							} else if (!tempPrivate && !MADPosixTightenFD(fd, destinationPath, NO, &localError)) {
								tempOK = NO;
							}
							if (tempOK) {
								NSString *tempPath = [destinationPath.stringByDeletingLastPathComponent stringByAppendingPathComponent: tempName];
								tempOK = MADPrivateApplyAppleFileProtection(tempPath, &localError);
							}
							const size_t bufferSize = 256 * 1024;
							uint8_t *buffer = tempOK ? malloc(bufferSize) : NULL;
							if (tempOK && buffer == NULL) {
								localError = MADPrivateError(MADPrivateStorageErrorIO,
									@"A copy buffer for the MAD result cache file could not be allocated.", destinationPath, nil);
								tempOK = NO;
							}
							while (tempOK) {
								ssize_t readCount = read(sourceFD, buffer, bufferSize);
								if (readCount < 0) {
									if (errno == EINTR) continue;
									int code = errno;
									localError = MADPrivateSystemError(@"The source result file could not be read.", sourcePath, code);
									tempOK = NO;
									break;
								}
								if (readCount == 0) break;
								size_t offset = 0;
								while (offset < (size_t)readCount) {
									ssize_t chunk = write(fd, buffer + offset, (size_t)readCount - offset);
									if (chunk < 0) {
										if (errno == EINTR) continue;
										int code = errno;
										localError = MADPrivateSystemError(@"The copied MAD result cache file could not be written.", destinationPath, code);
										tempOK = NO;
										break;
									}
									if (chunk == 0) {
										localError = MADPrivateError(MADPrivateStorageErrorIO,
											@"The MAD result cache file copy made no progress.", destinationPath, nil);
										tempOK = NO;
										break;
									}
									offset += (size_t)chunk;
								}
							}
							free(buffer);
							close(sourceFD);
							if (tempOK && durable && fsync(fd) != 0) {
								int code = errno;
								localError = MADPrivateSystemError(@"The copied MAD result cache file could not be flushed durably.", destinationPath, code);
								tempOK = NO;
							}
							if (close(fd) != 0 && tempOK) {
								int code = errno;
								localError = MADPrivateSystemError(@"The copied MAD result cache file could not be closed.", destinationPath, code);
								tempOK = NO;
							}
							if (tempOK) {
								struct stat currentStat;
								BOOL stillSame = YES;
								int statResult = fstatat(destinationContext.parentFD, destinationContext.leaf.fileSystemRepresentation,
														 &currentStat, AT_SYMLINK_NOFOLLOW);
								if (existed) {
									stillSame = statResult == 0 &&
										currentStat.st_dev == existingStat.st_dev &&
										currentStat.st_ino == existingStat.st_ino;
								} else {
									stillSame = statResult != 0 && errno == ENOENT;
								}
								if (!stillSame) {
									localError = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
										@"The MAD result cache destination changed while it was being replaced; it was left unchanged.", destinationPath, nil);
									tempOK = NO;
								} else if (renameat(destinationContext.parentFD, tempName.UTF8String,
													destinationContext.parentFD, destinationContext.leaf.UTF8String) != 0) {
									int code = errno;
									localError = MADPrivateSystemError(@"The MAD result cache file could not be replaced atomically.", destinationPath, code);
									tempOK = NO;
								}
							}
							if (!tempOK) (void)unlinkat(destinationContext.parentFD, tempName.UTF8String, 0);
							ok = tempOK;
						}
					}
				}
			}
		}
		if (!ok) {
			if (error) *error = localError;
			return NO;
		}
		return YES;
	} @finally {
		if (sourceContext.parentFD >= 0) close(sourceContext.parentFD);
		if (destinationContext.parentFD >= 0) close(destinationContext.parentFD);
	}
}

static BOOL MADPosixDirectoryIsPrivate(NSString *path) {
	MADPosixPathContext context;
	NSError *ignored = nil;
	if (!MADPosixResolveParent(path, NO, NO, &context, &ignored)) return NO;
	struct stat lst;
	BOOL exists = NO;
	if (!MADPosixStatLeaf(&context, &lst, &exists, &ignored) || !exists) {
		close(context.parentFD);
		return NO;
	}
	if (S_ISLNK(lst.st_mode) || !S_ISDIR(lst.st_mode)) {
		close(context.parentFD);
		return NO;
	}
	int dirFD = openat(context.parentFD, context.leaf.fileSystemRepresentation,
					   O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
	close(context.parentFD);
	if (dirFD < 0) return NO;
	BOOL ok = NO;
	BOOL wasPrivate = NO;
	if (MADPosixValidateFilesystemFD(dirFD, path, &ignored) &&
		MADPosixInspectFD(dirFD, path, YES, &wasPrivate, &ignored) && wasPrivate) {
		ok = YES;
	}
	close(dirFD);
	return ok;
}



#pragma mark - Windows

#else

typedef struct {
	BYTE *buffer;
	PSID sid;
} MADWinSidBuffer;

static void MADWinSidBufferFree(MADWinSidBuffer *buffer) {
	if (buffer == NULL) return;
	free(buffer->buffer);
	buffer->buffer = NULL;
	buffer->sid = NULL;
}

static BOOL MADWinCopyTokenSid(TOKEN_INFORMATION_CLASS infoClass, MADWinSidBuffer *outSID) {
	memset(outSID, 0, sizeof(*outSID));
	HANDLE token = NULL;
	if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return NO;
	DWORD needed = 0;
	GetTokenInformation(token, infoClass, NULL, 0, &needed);
	if (needed == 0) {
		CloseHandle(token);
		return NO;
	}
	BYTE *buffer = calloc(1, needed);
	if (buffer == NULL) {
		CloseHandle(token);
		return NO;
	}
	if (!GetTokenInformation(token, infoClass, buffer, needed, &needed)) {
		free(buffer);
		CloseHandle(token);
		return NO;
	}
	CloseHandle(token);
	outSID->buffer = buffer;
	if (infoClass == TokenUser) outSID->sid = ((TOKEN_USER *)buffer)->User.Sid;
	else if (infoClass == TokenOwner) outSID->sid = ((TOKEN_OWNER *)buffer)->Owner;
	else {
		free(buffer);
		memset(outSID, 0, sizeof(*outSID));
		return NO;
	}
	return outSID->sid != NULL;
}

static BOOL MADWinTokenIsAdministratorsMember(PSID administrators) {
	HANDLE token = NULL;
	if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) return NO;
	DWORD needed = 0;
	GetTokenInformation(token, TokenGroups, NULL, 0, &needed);
	BOOL member = NO;
	if (needed > 0) {
		BYTE *buffer = calloc(1, needed);
		if (buffer != NULL) {
			if (GetTokenInformation(token, TokenGroups, buffer, needed, &needed)) {
				TOKEN_GROUPS *groups = (TOKEN_GROUPS *)buffer;
				for (DWORD i = 0; i < groups->GroupCount; i++) {
					if (EqualSid(groups->Groups[i].Sid, administrators)) {
						member = YES;
						break;
					}
				}
			}
			free(buffer);
		}
	}
	CloseHandle(token);
	return member;
}

typedef struct {
	MADWinSidBuffer user;
	MADWinSidBuffer defaultOwner;
	BYTE systemStorage[SECURITY_MAX_SID_SIZE];
	PSID system;
	BYTE adminStorage[SECURITY_MAX_SID_SIZE];
	PSID administrators;
	BOOL userIsAdministratorMember;
} MADWinIdentity;

static BOOL MADWinIdentityInit(MADWinIdentity *identity) {
	memset(identity, 0, sizeof(*identity));
	identity->system = identity->systemStorage;
	identity->administrators = identity->adminStorage;
	if (!MADWinCopyTokenSid(TokenUser, &identity->user)) return NO;
	if (!MADWinCopyTokenSid(TokenOwner, &identity->defaultOwner)) {
		MADWinSidBufferFree(&identity->user);
		return NO;
	}
	DWORD size = (DWORD)sizeof(identity->systemStorage);
	if (!CreateWellKnownSid(WinLocalSystemSid, NULL, identity->system, &size)) {
		MADWinSidBufferFree(&identity->defaultOwner);
		MADWinSidBufferFree(&identity->user);
		return NO;
	}
	size = (DWORD)sizeof(identity->adminStorage);
	if (!CreateWellKnownSid(WinBuiltinAdministratorsSid, NULL, identity->administrators, &size)) {
		MADWinSidBufferFree(&identity->defaultOwner);
		MADWinSidBufferFree(&identity->user);
		return NO;
	}
	identity->userIsAdministratorMember = MADWinTokenIsAdministratorsMember(identity->administrators);
	return YES;
}

static void MADWinIdentityFree(MADWinIdentity *identity) {
	if (identity == NULL) return;
	MADWinSidBufferFree(&identity->defaultOwner);
	MADWinSidBufferFree(&identity->user);
}

static BOOL MADWinSidIsAllowed(PSID sid, const MADWinIdentity *identity) {
	return sid != NULL &&
		(EqualSid(sid, identity->user.sid) ||
		 EqualSid(sid, identity->system) ||
		 EqualSid(sid, identity->administrators));
}

static BOOL MADWinOwnerIsAcceptable(PSID owner, const MADWinIdentity *identity) {
	if (owner == NULL) return NO;
	if (EqualSid(owner, identity->user.sid)) return YES;
	if (EqualSid(owner, identity->defaultOwner.sid) &&
		(EqualSid(identity->defaultOwner.sid, identity->user.sid) ||
		 EqualSid(identity->defaultOwner.sid, identity->administrators))) return YES;
	if (identity->userIsAdministratorMember && EqualSid(owner, identity->administrators)) return YES;
	return NO;
}

static wchar_t *MADWinWidePath(NSString *path) {
	if (path.length == 0) return NULL;
	const char *utf8 = path.UTF8String;
	if (utf8 == NULL) return NULL;
	int length = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (length <= 0) return NULL;
	wchar_t *wide = calloc((size_t)length, sizeof(wchar_t));
	if (wide == NULL) return NULL;
	if (MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, length) <= 0) {
		free(wide);
		return NULL;
	}
	for (wchar_t *p = wide; *p != L'\0'; p++) {
		if (*p == L'/') *p = L'\\';
	}
	return wide;
}

static BOOL MADWinEnsureLocalAclVolume(const wchar_t *wideProbePath, NSString *errorPath, NSError **error) {
	if (wideProbePath == NULL || wideProbePath[0] == L'\0') {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache path cannot be represented.", errorPath, nil);
		return NO;
	}
	if (wideProbePath[0] == L'\\' && wideProbePath[1] == L'\\') {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
			@"MAD result storage must be on a local filesystem; UNC and network locations are refused.", errorPath, nil);
		return NO;
	}
	wchar_t volumeRoot[MAX_PATH + 1];
	memset(volumeRoot, 0, sizeof(volumeRoot));
	if (!GetVolumePathNameW(wideProbePath, volumeRoot, MAX_PATH)) {
		DWORD code = GetLastError();
		if (error) *error = MADPrivateSystemError(@"The result cache volume could not be resolved.", errorPath, (int)code);
		return NO;
	}
	UINT driveType = GetDriveTypeW(volumeRoot);
	if (driveType == DRIVE_REMOTE || driveType == DRIVE_UNKNOWN || driveType == DRIVE_NO_ROOT_DIR) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
			@"MAD result storage must be on a local filesystem; network, mapped and roamed locations are refused.", errorPath, nil);
		return NO;
	}
	DWORD fileSystemFlags = 0;
	if (!GetVolumeInformationW(volumeRoot, NULL, 0, NULL, NULL, &fileSystemFlags, NULL, 0)) {
		DWORD code = GetLastError();
		if (error) *error = MADPrivateSystemError(@"The result cache filesystem capabilities could not be read.", errorPath, (int)code);
		return NO;
	}
	if ((fileSystemFlags & FILE_PERSISTENT_ACLS) == 0) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
			@"The result cache filesystem does not enforce persistent Windows ACLs; MAD refuses to store results there.", errorPath, nil);
		return NO;
	}
	return YES;
}

static BOOL MADWinMakePrivateSecurityAttributes(const MADWinIdentity *identity,
												BOOL isDirectory,
												SECURITY_ATTRIBUTES *outAttributes,
												PSECURITY_DESCRIPTOR *outDescriptor,
												NSError **error,
												NSString *path) {
	LPWSTR userString = NULL;
	if (!ConvertSidToStringSidW(identity->user.sid, &userString)) {
		DWORD code = GetLastError();
		if (error) *error = MADPrivateSystemError(@"The current user SID could not be formatted for cache protection.", path, (int)code);
		return NO;
	}
	wchar_t sddl[1024];
	int count = isDirectory
		? swprintf(sddl, 1024, L"O:%lsG:%lsD:P(A;OICI;FA;;;%ls)(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)",
			userString, userString, userString)
		: swprintf(sddl, 1024, L"O:%lsG:%lsD:P(A;;FA;;;%ls)(A;;FA;;;SY)(A;;FA;;;BA)",
			userString, userString, userString);
	LocalFree(userString);
	if (count < 0 || count >= 1024) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
			@"The MAD result cache security descriptor could not be formatted.", path, nil);
		return NO;
	}
	PSECURITY_DESCRIPTOR descriptor = NULL;
	if (!ConvertStringSecurityDescriptorToSecurityDescriptorW(sddl, SDDL_REVISION_1, &descriptor, NULL)) {
		DWORD code = GetLastError();
		if (error) *error = MADPrivateSystemError(@"The private access control for the result cache could not be prepared.", path, (int)code);
		return NO;
	}
	outAttributes->nLength = sizeof(SECURITY_ATTRIBUTES);
	outAttributes->lpSecurityDescriptor = descriptor;
	outAttributes->bInheritHandle = FALSE;
	if (outDescriptor != NULL) *outDescriptor = descriptor;
	return YES;
}

static NSString *MADWinLongComparablePath(NSString *path) {
	if (path.length == 0) return MADPrivateComparablePath(path);
	wchar_t *wide = MADWinWidePath(path);
	if (wide == NULL) return MADPrivateComparablePath(path);
	NSString *longPath = nil;
	DWORD needed = GetLongPathNameW(wide, NULL, 0);
	if (needed > 0) {
		wchar_t *buffer = calloc((size_t)needed + 2, sizeof(wchar_t));
		if (buffer != NULL) {
			DWORD length = GetLongPathNameW(wide, buffer, needed + 1);
			if (length > 0 && length <= needed) {
				longPath = [[NSString alloc] initWithCharacters: buffer length: length];
			}
			free(buffer);
		}
	}
	free(wide);
	return MADPrivateComparablePath(longPath ?: path);
}

static BOOL MADWinHandleFinalPathMatches(HANDLE handle, NSString *expectedPath, NSString *errorPath, NSError **error) {
	DWORD needed = GetFinalPathNameByHandleW(handle, NULL, 0, FILE_NAME_NORMALIZED | VOLUME_NAME_DOS);
	if (needed == 0) {
		DWORD code = GetLastError();
		if (error) *error = MADPrivateSystemError(@"The result cache entry's resolved location could not be inspected.", errorPath, (int)code);
		return NO;
	}
	DWORD capacity = needed + 2;
	wchar_t *buffer = calloc((size_t)capacity, sizeof(wchar_t));
	if (buffer == NULL) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
			@"The result cache path verification could not be allocated.", errorPath, nil);
		return NO;
	}
	DWORD written = GetFinalPathNameByHandleW(handle, buffer, capacity, FILE_NAME_NORMALIZED | VOLUME_NAME_DOS);
	if (written == 0 || written >= capacity) {
		DWORD code = GetLastError();
		free(buffer);
		if (error) *error = MADPrivateSystemError(@"The result cache entry's resolved location could not be read.", errorPath, (int)code);
		return NO;
	}
	NSString *resolved = [[NSString alloc] initWithCharacters: buffer length: written];
	free(buffer);
	if ([resolved hasPrefix: @"\\\\?\\"]) resolved = [resolved substringFromIndex: 4];
	if ([resolved hasPrefix: @"\\\\?\\UNC\\"]) resolved = [@"\\\\" stringByAppendingString: [resolved substringFromIndex: 8]];
	NSString *resolvedComparable = MADPrivateComparablePath(resolved);
	NSString *expectedComparable = MADWinLongComparablePath(expectedPath);
	if (![resolvedComparable isEqualToString: expectedComparable]) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
			@"The result cache path resolves through a symbolic link, junction or reparse point; it was refused without following or modifying its target.",
			errorPath, nil);
		return NO;
	}
	return YES;
}

static HANDLE MADWinOpenExistingObject(const wchar_t *widePath,
									   NSString *path,
									   BOOL isDirectory,
									   BOOL writeDACL,
									   BOOL *outAccessDenied,
									   NSError **error) {
	if (outAccessDenied != NULL) *outAccessDenied = NO;
	DWORD attributes = GetFileAttributesW(widePath);
	if (attributes == INVALID_FILE_ATTRIBUTES) {
		DWORD code = GetLastError();
		if (error) *error = MADPrivateSystemError(@"The MAD result cache entry could not be inspected.", path, (int)code);
		return INVALID_HANDLE_VALUE;
	}
	if (attributes & FILE_ATTRIBUTE_REPARSE_POINT) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
			@"The MAD result cache entry is a reparse point; it was refused without following or modifying its target.", path, nil);
		return INVALID_HANDLE_VALUE;
	}
	if (isDirectory != ((attributes & FILE_ATTRIBUTE_DIRECTORY) != 0)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
			isDirectory ? @"A non-directory file occupies the MAD result cache directory path; it was left unchanged."
						: @"A non-regular file occupies the MAD result cache file path; it was left unchanged.", path, nil);
		return INVALID_HANDLE_VALUE;
	}
	DWORD access = READ_CONTROL | (writeDACL ? WRITE_DAC : 0);
	HANDLE handle = CreateFileW(widePath, access,
		FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
		FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
	if (handle == INVALID_HANDLE_VALUE) {
		DWORD code = GetLastError();
		if (writeDACL && (code == ERROR_ACCESS_DENIED || code == ERROR_PRIVILEGE_NOT_HELD)) {
			if (outAccessDenied != NULL) *outAccessDenied = YES;
		}
		if (error) *error = MADPrivateSystemError(@"The MAD result cache entry could not be opened.", path, (int)code);
		return INVALID_HANDLE_VALUE;
	}
	BY_HANDLE_FILE_INFORMATION info;
	memset(&info, 0, sizeof(info));
	if (!GetFileInformationByHandle(handle, &info)) {
		DWORD code = GetLastError();
		CloseHandle(handle);
		if (error) *error = MADPrivateSystemError(@"The MAD result cache entry could not be inspected.", path, (int)code);
		return INVALID_HANDLE_VALUE;
	}
	if ((info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) ||
		(isDirectory != ((info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0)) ||
		GetFileType(handle) != FILE_TYPE_DISK) {
		CloseHandle(handle);
		if (error) *error = MADPrivateError((info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT)
			? MADPrivateStorageErrorSymbolicLink : MADPrivateStorageErrorUnexpectedFileType,
			@"The MAD result cache entry changed type or became a reparse point; it was refused.", path, nil);
		return INVALID_HANDLE_VALUE;
	}
	return handle;
}

/// Evaluates an owner/DACL pair from any source (open handle or path query)
/// without changing it.  A file is private when its DACL grants only the allowed
/// principals; a directory additionally needs a protected DACL.
static BOOL MADWinEvaluateSecurityDescriptor(PSID owner,
											 PACL dacl,
											 SECURITY_DESCRIPTOR_CONTROL control,
											 BOOL isDirectory,
											 const MADWinIdentity *identity,
											 NSString *path,
											 BOOL *outWasPrivate,
											 BOOL *outNeedsRepair,
											 BOOL *outUnsupported,
											 NSError **error) {
	if (outWasPrivate != NULL) *outWasPrivate = NO;
	if (outNeedsRepair != NULL) *outNeedsRepair = NO;
	if (outUnsupported != NULL) *outUnsupported = NO;
	if (!MADWinOwnerIsAcceptable(owner, identity)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorOwnershipMismatch,
			@"The MAD result cache is owned by another account and cannot be made owner-private safely.", path, nil);
		return NO;
	}
	BOOL protectedDACL = (control & SE_DACL_PROTECTED) != 0;
	BOOL needsRepair = NO;
	BOOL unsupported = NO;
	if (dacl == NULL) {
		needsRepair = YES;
	} else if (dacl->AceCount == 0) {
		if (outWasPrivate != NULL) *outWasPrivate = YES;
		return YES;
	} else {
		for (WORD i = 0; i < dacl->AceCount; i++) {
			PVOID acePointer = NULL;
			if (!GetAce(dacl, i, &acePointer) || acePointer == NULL) {
				unsupported = YES;
				break;
			}
			PACE_HEADER header = (PACE_HEADER)acePointer;
			if (header->AceType == ACCESS_ALLOWED_ACE_TYPE) {
				PSID sid = (PSID)&((ACCESS_ALLOWED_ACE *)acePointer)->SidStart;
				if (!MADWinSidIsAllowed(sid, identity)) needsRepair = YES;
			} else if (header->AceType == ACCESS_DENIED_ACE_TYPE) {
				PSID sid = (PSID)&((ACCESS_DENIED_ACE *)acePointer)->SidStart;
				if (sid == NULL) unsupported = YES;
			} else {
				unsupported = YES;
			}
		}
	}
	if (unsupported) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
			@"The MAD result cache has an access-control entry that cannot be examined safely.", path, nil);
		return NO;
	}
	BOOL wasPrivate = !needsRepair && (isDirectory ? protectedDACL : YES);
	if (outWasPrivate != NULL) *outWasPrivate = wasPrivate;
	if (outNeedsRepair != NULL) *outNeedsRepair = needsRepair;
	if (outUnsupported != NULL) *outUnsupported = unsupported;
	return YES;
}

static BOOL MADWinInspectPathSecurity(NSString *path,
									  BOOL isDirectory,
									  const MADWinIdentity *identity,
									  BOOL *outWasPrivate,
									  NSError **error) {
	if (outWasPrivate != NULL) *outWasPrivate = NO;
	wchar_t *wide = MADWinWidePath(path);
	if (wide == NULL) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache path cannot be represented.", path, nil);
		return NO;
	}
	DWORD attributes = GetFileAttributesW(wide);
	if (attributes == INVALID_FILE_ATTRIBUTES) {
		DWORD code = GetLastError();
		free(wide);
		if (code == ERROR_FILE_NOT_FOUND || code == ERROR_PATH_NOT_FOUND) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorNotFound,
				@"The MAD result cache path does not exist.", path, nil);
		} else {
			if (error) *error = MADPrivateSystemError(@"The MAD result cache entry could not be inspected.", path, (int)code);
		}
		return NO;
	}
	if (attributes & FILE_ATTRIBUTE_REPARSE_POINT) {
		free(wide);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
			@"The MAD result cache entry is a reparse point; it was refused without following or modifying its target.", path, nil);
		return NO;
	}
	if (isDirectory != ((attributes & FILE_ATTRIBUTE_DIRECTORY) != 0)) {
		free(wide);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
			isDirectory ? @"A non-directory file occupies the MAD result cache directory path; it was left unchanged."
						: @"A non-regular file occupies the MAD result cache file path; it was left unchanged.", path, nil);
		return NO;
	}
	PSID owner = NULL;
	PACL dacl = NULL;
	PSECURITY_DESCRIPTOR sd = NULL;
	DWORD result = GetNamedSecurityInfoW(wide, SE_FILE_OBJECT,
		OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
		&owner, NULL, &dacl, NULL, &sd);
	free(wide);
	if (result != ERROR_SUCCESS || sd == NULL) {
		if (error) *error = MADPrivateSystemError(@"The MAD result cache security descriptor could not be read.", path, (int)result);
		return NO;
	}
	SECURITY_DESCRIPTOR_CONTROL control = 0;
	DWORD revision = 0;
	if (!GetSecurityDescriptorControl(sd, &control, &revision)) {
		DWORD code = GetLastError();
		LocalFree(sd);
		if (error) *error = MADPrivateSystemError(@"The MAD result cache security controls could not be read.", path, (int)code);
		return NO;
	}
	BOOL ok = MADWinEvaluateSecurityDescriptor(owner, dacl, control, isDirectory, identity, path,
											   outWasPrivate, NULL, NULL, error);
	LocalFree(sd);
	return ok;
}

static BOOL MADWinCheckOrTightenHandle(HANDLE handle,
									   NSString *path,
									   BOOL isDirectory,
									   BOOL tighten,
									   const MADWinIdentity *identity,
									   BOOL *outWasPrivate,
									   NSError **error) {
	if (outWasPrivate != NULL) *outWasPrivate = NO;
	PSID owner = NULL;
	PACL dacl = NULL;
	PSECURITY_DESCRIPTOR sd = NULL;
	DWORD result = GetSecurityInfo(handle, SE_FILE_OBJECT,
		OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
		&owner, NULL, &dacl, NULL, &sd);
	if (result != ERROR_SUCCESS) {
		if (error) *error = MADPrivateSystemError(@"The MAD result cache security descriptor could not be read.", path, (int)result);
		return NO;
	}
	SECURITY_DESCRIPTOR_CONTROL control = 0;
	DWORD revision = 0;
	if (!GetSecurityDescriptorControl(sd, &control, &revision)) {
		DWORD code = GetLastError();
		LocalFree(sd);
		if (error) *error = MADPrivateSystemError(@"The MAD result cache security controls could not be read.", path, (int)code);
		return NO;
	}
	BOOL wasPrivate = NO;
	BOOL needsRepair = NO;
	BOOL unsupported = NO;
	if (!MADWinEvaluateSecurityDescriptor(owner, dacl, control, isDirectory, identity, path,
										  &wasPrivate, &needsRepair, &unsupported, error)) {
		LocalFree(sd);
		return NO;
	}
	if (outWasPrivate != NULL) *outWasPrivate = wasPrivate;
	if (!tighten || wasPrivate) {
		LocalFree(sd);
		return YES;
	}
	if (isDirectory && !MADPrivateIsRecognizedManagedDirectoryName(path.lastPathComponent)) {
		LocalFree(sd);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
			@"The existing directory is not a recognized MAD-managed result namespace; it was left unchanged.", path, nil);
		return NO;
	}
	DWORD maxEntries = 4;
	if (dacl != NULL) {
		ACL_SIZE_INFORMATION aclInfo;
		memset(&aclInfo, 0, sizeof(aclInfo));
		if (GetAclInformation(dacl, &aclInfo, sizeof(aclInfo), AclSizeInformation)) {
			maxEntries = (DWORD)aclInfo.AceCount + 3;
		}
	}
	EXPLICIT_ACCESS_W *entries = calloc((size_t)maxEntries, sizeof(EXPLICIT_ACCESS_W));
	if (entries == NULL) {
		LocalFree(sd);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
			@"The reduced access control for the result cache could not be allocated.", path, nil);
		return NO;
	}
	size_t entryCount = 0;
	if (dacl == NULL) {
		PSID sids[3] = { identity->user.sid, identity->system, identity->administrators };
		for (size_t i = 0; i < 3; i++) {
			EXPLICIT_ACCESS_W *entry = &entries[entryCount++];
			entry->grfAccessPermissions = FILE_ALL_ACCESS;
			entry->grfAccessMode = GRANT_ACCESS;
			entry->grfInheritance = isDirectory ? (OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE) : NO_INHERITANCE;
			entry->Trustee.TrusteeForm = TRUSTEE_IS_SID;
			entry->Trustee.TrusteeType = (i == 0) ? TRUSTEE_IS_USER : TRUSTEE_IS_WELL_KNOWN_GROUP;
			entry->Trustee.ptstrName = (LPWSTR)sids[i];
		}
	} else {
		for (WORD i = 0; i < dacl->AceCount; i++) {
			PVOID acePointer = NULL;
			if (!GetAce(dacl, i, &acePointer) || acePointer == NULL) continue;
			PACE_HEADER header = (PACE_HEADER)acePointer;
			PSID sid = NULL;
			DWORD mask = 0;
			ACCESS_MODE mode = GRANT_ACCESS;
			if (header->AceType == ACCESS_ALLOWED_ACE_TYPE) {
				ACCESS_ALLOWED_ACE *ace = (ACCESS_ALLOWED_ACE *)acePointer;
				sid = (PSID)&ace->SidStart;
				mask = ace->Mask;
				mode = GRANT_ACCESS;
				if (!MADWinSidIsAllowed(sid, identity)) continue;
			} else if (header->AceType == ACCESS_DENIED_ACE_TYPE) {
				ACCESS_DENIED_ACE *ace = (ACCESS_DENIED_ACE *)acePointer;
				sid = (PSID)&ace->SidStart;
				mask = ace->Mask;
				mode = DENY_ACCESS;
			} else {
				continue;
			}
			DWORD inheritance = header->AceFlags &
				(OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE | NO_PROPAGATE_INHERIT_ACE | INHERIT_ONLY_ACE);
			if (isDirectory && mode == GRANT_ACCESS && inheritance == 0) {
				inheritance = OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE;
			}
			if (!isDirectory) inheritance = 0;
			EXPLICIT_ACCESS_W *entry = &entries[entryCount++];
			entry->grfAccessPermissions = mask;
			entry->grfAccessMode = mode;
			entry->grfInheritance = inheritance;
			entry->Trustee.TrusteeForm = TRUSTEE_IS_SID;
			entry->Trustee.TrusteeType = TRUSTEE_IS_UNKNOWN;
			entry->Trustee.ptstrName = (LPWSTR)sid;
		}
		if (entryCount == 0) {
			PSID sids[3] = { identity->user.sid, identity->system, identity->administrators };
			for (size_t i = 0; i < 3; i++) {
				EXPLICIT_ACCESS_W *entry = &entries[entryCount++];
				entry->grfAccessPermissions = FILE_ALL_ACCESS;
				entry->grfAccessMode = GRANT_ACCESS;
				entry->grfInheritance = isDirectory ? (OBJECT_INHERIT_ACE | CONTAINER_INHERIT_ACE) : NO_INHERITANCE;
				entry->Trustee.TrusteeForm = TRUSTEE_IS_SID;
				entry->Trustee.TrusteeType = (i == 0) ? TRUSTEE_IS_USER : TRUSTEE_IS_WELL_KNOWN_GROUP;
				entry->Trustee.ptstrName = (LPWSTR)sids[i];
			}
		}
	}
	PACL newDACL = NULL;
	result = SetEntriesInAclW((ULONG)entryCount, entries, NULL, &newDACL);
	free(entries);
	if (result != ERROR_SUCCESS || newDACL == NULL) {
		if (newDACL != NULL) LocalFree(newDACL);
		LocalFree(sd);
		if (error) *error = MADPrivateSystemError(@"The reduced access-control list for the result cache could not be built.", path, (int)result);
		return NO;
	}
	SECURITY_DESCRIPTOR absoluteDACL;
	BOOL setOK = InitializeSecurityDescriptor(&absoluteDACL, SECURITY_DESCRIPTOR_REVISION) &&
		SetSecurityDescriptorDacl(&absoluteDACL, TRUE, newDACL, FALSE) &&
		SetSecurityDescriptorControl(&absoluteDACL, SE_DACL_PROTECTED, SE_DACL_PROTECTED);
	DWORD setError = setOK ? 0 : GetLastError();
	BYTE *relativeDACL = NULL;
	if (setOK) {
		DWORD relativeSize = 0;
		if (!MakeSelfRelativeSD(&absoluteDACL, NULL, &relativeSize) &&
			GetLastError() != ERROR_INSUFFICIENT_BUFFER) {
			setOK = NO;
			setError = GetLastError();
		} else if (relativeSize == 0) {
			setOK = NO;
			setError = ERROR_INVALID_PARAMETER;
		} else {
			relativeDACL = (BYTE *)malloc((size_t)relativeSize);
			if (relativeDACL == NULL) {
				setOK = NO;
				setError = ERROR_NOT_ENOUGH_MEMORY;
			} else if (!MakeSelfRelativeSD(&absoluteDACL, (PSECURITY_DESCRIPTOR)relativeDACL, &relativeSize)) {
				setOK = NO;
				setError = GetLastError();
			}
		}
	}
	if (setOK) {
		if (!SetKernelObjectSecurity(handle,
			DACL_SECURITY_INFORMATION | PROTECTED_DACL_SECURITY_INFORMATION,
			(PSECURITY_DESCRIPTOR)relativeDACL)) {
			setOK = NO;
			setError = GetLastError();
		}
	}
	free(relativeDACL);
	LocalFree(newDACL);
	if (!setOK) {
		LocalFree(sd);
		if (error) *error = MADPrivateSystemError(
			@"The MAD result cache permissions could not be restricted to the current user; existing files were preserved.",
			path, (int)setError);
		return NO;
	}
	PSID verifyOwner = NULL;
	PACL verifyDACL = NULL;
	PSECURITY_DESCRIPTOR verifySD = NULL;
	result = GetSecurityInfo(handle, SE_FILE_OBJECT,
		OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
		&verifyOwner, NULL, &verifyDACL, NULL, &verifySD);
	BOOL verified = (result == ERROR_SUCCESS) && MADWinOwnerIsAcceptable(verifyOwner, identity) &&
		verifyDACL != NULL;
	if (verified) {
		SECURITY_DESCRIPTOR_CONTROL verifyControl = 0;
		DWORD verifyRevision = 0;
		if (!GetSecurityDescriptorControl(verifySD, &verifyControl, &verifyRevision) ||
			(verifyControl & SE_DACL_PROTECTED) == 0) verified = NO;
		for (WORD i = 0; verified && i < verifyDACL->AceCount; i++) {
			PVOID acePointer = NULL;
			if (!GetAce(verifyDACL, i, &acePointer) || acePointer == NULL) {
				verified = NO;
				break;
			}
			PACE_HEADER header = (PACE_HEADER)acePointer;
			if (header->AceType == ACCESS_ALLOWED_ACE_TYPE) {
				PSID sid = (PSID)&((ACCESS_ALLOWED_ACE *)acePointer)->SidStart;
				if (!MADWinSidIsAllowed(sid, identity)) {
					verified = NO;
					break;
				}
			} else if (header->AceType != ACCESS_DENIED_ACE_TYPE) {
				verified = NO;
				break;
			}
		}
	}
	if (verifySD != NULL) LocalFree(verifySD);
	LocalFree(sd);
	if (!verified) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
			@"The MAD result cache could not be verified as owner-private.", path, nil);
		return NO;
	}
	if (outWasPrivate != NULL) *outWasPrivate = NO;
	return YES;
}

/// Ensures the supported per-user root used as an anchor exists, mirroring the
/// missing-anchor creation in MADPosixOpenAnchor.  A fresh Windows profile may
/// not have ~/GNUstep/Library/Caches yet; create only missing components with
/// the private security descriptor and never modify an existing root.
static BOOL MADWinPrepareAnchorDirectory(NSString *anchor,
										 BOOL create,
										 NSString *errorPath,
										 NSError **error) {
	NSArray<NSString *> *parts = MADPrivatePathParts(anchor);
	if (parts.count == 0) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The managed result cache root path cannot be represented.", errorPath, nil);
		return NO;
	}
	MADWinIdentity identity;
	if (!MADWinIdentityInit(&identity)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
			@"The current Windows user identity could not be read for cache protection.", errorPath, nil);
		return NO;
	}
	NSError *localError = nil;
	BOOL ok = NO;
	NSString *current = nil;
	for (NSUInteger i = 0; i < parts.count; i++) {
		NSString *part = parts[i];
		if (i == 0 && part.length == 2 && [part characterAtIndex: 1] == ':') {
			current = [part stringByAppendingString: @"\\"];
		} else if (current == nil) {
			current = part;
		} else {
			current = [current stringByAppendingPathComponent: part];
		}
		wchar_t *wide = MADWinWidePath(current);
		if (wide == NULL) {
			localError = MADPrivateError(MADPrivateStorageErrorInvalidPath,
				@"The managed result cache root path cannot be represented.", errorPath, nil);
			break;
		}
		DWORD attributes = GetFileAttributesW(wide);
		if (attributes != INVALID_FILE_ATTRIBUTES) {
			if (attributes & FILE_ATTRIBUTE_REPARSE_POINT) {
				localError = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
					@"The managed result cache root path contains a symbolic link, junction or reparse point; it was refused without following or modifying its target.", errorPath, nil);
			} else if ((attributes & FILE_ATTRIBUTE_DIRECTORY) == 0) {
				localError = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
					@"A non-directory file occupies part of the managed result cache root path; it was left unchanged.", errorPath, nil);
			} else {
				free(wide);
				continue;
			}
			free(wide);
			break;
		}
		DWORD code = GetLastError();
		if (code != ERROR_FILE_NOT_FOUND && code != ERROR_PATH_NOT_FOUND) {
			localError = MADPrivateSystemError(@"The managed result cache root could not be inspected.", errorPath, (int)code);
			free(wide);
			break;
		}
		if (!create) {
			localError = MADPrivateError(MADPrivateStorageErrorNotFound,
				@"The managed result cache root does not exist yet.", errorPath, nil);
			free(wide);
			break;
		}
		SECURITY_ATTRIBUTES sa;
		PSECURITY_DESCRIPTOR descriptor = NULL;
		if (!MADWinMakePrivateSecurityAttributes(&identity, YES, &sa, &descriptor, &localError, errorPath)) {
			free(wide);
			break;
		}
		BOOL created = CreateDirectoryW(wide, &sa) != 0;
		DWORD createCode = created ? 0 : GetLastError();
		LocalFree(descriptor);
		if (!created && createCode != ERROR_ALREADY_EXISTS) {
			localError = MADPrivateSystemError(@"The managed result cache root could not be created privately.", errorPath, (int)createCode);
			free(wide);
			break;
		}
		if (created) {
			HANDLE handle = MADWinOpenExistingObject(wide, errorPath, YES, NO, NULL, &localError);
			if (handle == INVALID_HANDLE_VALUE) {
				RemoveDirectoryW(wide);
				free(wide);
				break;
			}
			BOOL finalOK = MADWinHandleFinalPathMatches(handle, current, errorPath, &localError);
			BOOL wasPrivate = NO;
			BOOL privateOK = finalOK && MADWinCheckOrTightenHandle(handle, errorPath, YES, NO, &identity, &wasPrivate, &localError);
			CloseHandle(handle);
			if (!finalOK || !privateOK || !wasPrivate) {
				if (finalOK && privateOK && !wasPrivate && localError == nil) {
					localError = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
						@"The managed result cache root could not be verified as owner-private.", errorPath, nil);
				}
				RemoveDirectoryW(wide);
				free(wide);
				break;
			}
		}
		free(wide);
	}
	if (localError == nil) {
		wchar_t *wideAnchor = MADWinWidePath(anchor);
		if (wideAnchor == NULL) {
			localError = MADPrivateError(MADPrivateStorageErrorInvalidPath,
				@"The managed result cache root path cannot be represented.", errorPath, nil);
		} else {
			HANDLE handle = MADWinOpenExistingObject(wideAnchor, errorPath, YES, NO, NULL, &localError);
			free(wideAnchor);
			if (handle == INVALID_HANDLE_VALUE) {
				localError = localError ?: MADPrivateError(MADPrivateStorageErrorIO,
					@"The managed result cache root could not be opened.", errorPath, nil);
			} else {
				PSID owner = NULL;
				PSECURITY_DESCRIPTOR sd = NULL;
				DWORD result = GetSecurityInfo(handle, SE_FILE_OBJECT, OWNER_SECURITY_INFORMATION,
					&owner, NULL, NULL, NULL, &sd);
				BOOL ownerOK = result == ERROR_SUCCESS && MADWinOwnerIsAcceptable(owner, &identity);
				BOOL finalOK = MADWinHandleFinalPathMatches(handle, anchor, errorPath, &localError);
				CloseHandle(handle);
				if (sd != NULL) LocalFree(sd);
				if (!ownerOK) {
					localError = MADPrivateError(MADPrivateStorageErrorOwnershipMismatch,
						@"The managed result cache root is owned by another account.", errorPath, nil);
				} else if (!finalOK) {
					localError = localError ?: MADPrivateError(MADPrivateStorageErrorSymbolicLink,
						@"The managed result cache root resolves through a symbolic link, junction or reparse point.", errorPath, nil);
				} else {
					ok = YES;
				}
			}
		}
	}
	MADWinIdentityFree(&identity);
	if (!ok && error) *error = localError;
	return ok;
}

/// Validates the safe path chain from a supported anchor to the leaf's parent.
/// `createMissingParents` creates missing intermediate directories with the
/// private security descriptor (only recognized managed names).
static BOOL MADWinResolveParent(NSString *path,
								BOOL createMissingParents,
								BOOL requireParentNamespace,
								NSString **outParentPath,
								NSString **outLeaf,
								NSArray<NSString *> **outRelative,
								BOOL *outProvenance,
								NSError **error) {
	NSString *anchor = nil;
	NSArray<NSString *> *relative = nil;
	BOOL appGroup = NO;
	NSError *localError = nil;
	if (!MADPrivateValidateManagedPath(path, &anchor, &relative, &appGroup, &localError)) {
		if (error) *error = localError;
		return NO;
	}
	if (relative.count == 0) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache location is not a managed namespace leaf.", path, nil);
		return NO;
	}
	if (requireParentNamespace && relative.count < 2 &&
		!(relative.count == 1 && MADPrivateAnchorIsCallerTemporary(anchor))) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
			@"The MAD result cache file is not inside a managed namespace directory; it was not modified.", path, nil);
		return NO;
	}
	if (!MADWinPrepareAnchorDirectory(anchor, createMissingParents, path, &localError)) {
		if (error) *error = localError;
		return NO;
	}
	NSString *current = anchor;
	NSUInteger parentCount = relative.count - 1;
	MADWinIdentity identity;
	BOOL identityReady = NO;
	for (NSUInteger i = 0; i < parentCount; i++) {
		NSString *part = relative[i];
		if (part.length == 0 || [part isEqualToString: @"."] || [part isEqualToString: @".."]) {
			if (identityReady) MADWinIdentityFree(&identity);
			if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
				@"The MAD result cache path contains an invalid component.", path, nil);
			return NO;
		}
		current = [current stringByAppendingPathComponent: part];
		wchar_t *wide = MADWinWidePath(current);
		if (wide == NULL) {
			if (identityReady) MADWinIdentityFree(&identity);
			if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
				@"The MAD result cache path cannot be represented.", path, nil);
			return NO;
		}
		DWORD attributes = GetFileAttributesW(wide);
		if (attributes == INVALID_FILE_ATTRIBUTES) {
			DWORD code = GetLastError();
			if (code == ERROR_FILE_NOT_FOUND || code == ERROR_PATH_NOT_FOUND) {
				free(wide);
				if (!createMissingParents) {
					if (identityReady) MADWinIdentityFree(&identity);
					if (error) *error = MADPrivateError(MADPrivateStorageErrorNotFound,
						@"The parent directory for the MAD result cache path does not exist.", path, nil);
					return NO;
				}
				if (!MADPrivateIsRecognizedManagedDirectoryName(part)) {
					if (identityReady) MADWinIdentityFree(&identity);
					if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
						@"A missing parent directory is not a recognized MAD-managed namespace; nothing was created.", path, nil);
					return NO;
				}
				if (!identityReady) {
					if (!MADWinIdentityInit(&identity)) {
						if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
							@"The current Windows user identity could not be read for cache protection.", path, nil);
						return NO;
					}
					identityReady = YES;
				}
				NSString *parentOfMissing = current.stringByDeletingLastPathComponent;
				wchar_t *wideParent = MADWinWidePath(parentOfMissing);
				BOOL volumeOK = MADWinEnsureLocalAclVolume(wideParent != NULL ? wideParent : wide, path, &localError);
				free(wideParent);
				if (!volumeOK) {
					if (error) *error = localError;
					return NO;
				}
				SECURITY_ATTRIBUTES sa;
				PSECURITY_DESCRIPTOR descriptor = NULL;
				if (!MADWinMakePrivateSecurityAttributes(&identity, YES, &sa, &descriptor, &localError, path)) {
					if (error) *error = localError;
					return NO;
				}
				wchar_t *wideCreate = MADWinWidePath(current);
				BOOL created = wideCreate != NULL && CreateDirectoryW(wideCreate, &sa) != 0;
				DWORD createCode = created ? 0 : GetLastError();
				free(wideCreate);
				LocalFree(descriptor);
				if (!created && createCode != ERROR_ALREADY_EXISTS) {
					if (error) *error = MADPrivateSystemError(@"A managed result cache directory could not be created privately.", path, (int)createCode);
					return NO;
				}
				if (created) {
					wchar_t *wideVerify = MADWinWidePath(current);
					BOOL accessDenied = NO;
					HANDLE handle = MADWinOpenExistingObject(wideVerify, current, YES, YES, &accessDenied, &localError);
					free(wideVerify);
					if (handle == INVALID_HANDLE_VALUE) {
						if (error) *error = localError;
						return NO;
					}
					BOOL wasPrivate = NO;
					BOOL ok = MADWinHandleFinalPathMatches(handle, current, current, &localError) &&
						MADWinCheckOrTightenHandle(handle, current, YES, YES, &identity, &wasPrivate, &localError);
					CloseHandle(handle);
					if (!ok) {
						RemoveDirectoryW(wide);
						if (error) *error = localError;
						return NO;
					}
					continue;
				}
				attributes = GetFileAttributesW(wide);
				if (attributes == INVALID_FILE_ATTRIBUTES) {
					DWORD attrCode = GetLastError();
					free(wide);
					if (error) *error = MADPrivateSystemError(@"A managed result cache directory could not be inspected.", path, (int)attrCode);
					return NO;
				}
			} else {
				free(wide);
				if (identityReady) MADWinIdentityFree(&identity);
				if (error) *error = MADPrivateSystemError(@"A managed result cache path component could not be inspected.", path, (int)code);
				return NO;
			}
		}
		if (attributes & FILE_ATTRIBUTE_REPARSE_POINT) {
			free(wide);
			if (identityReady) MADWinIdentityFree(&identity);
			if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
				@"The MAD result cache path contains an intermediate reparse point; it was refused without following or modifying its target.", path, nil);
			return NO;
		}
		if ((attributes & FILE_ATTRIBUTE_DIRECTORY) == 0) {
			free(wide);
			if (identityReady) MADWinIdentityFree(&identity);
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
				@"An intermediate component of the MAD result cache path is not a directory.", path, nil);
			return NO;
		}
		if (!identityReady) {
			if (!MADWinIdentityInit(&identity)) {
				free(wide);
				if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
					@"The current Windows user identity could not be read for cache protection.", path, nil);
				return NO;
			}
			identityReady = YES;
		}
		BOOL accessDenied = NO;
		HANDLE handle = MADWinOpenExistingObject(wide, path, YES, NO, &accessDenied, &localError);
		free(wide);
		if (handle == INVALID_HANDLE_VALUE) {
			MADWinIdentityFree(&identity);
			if (error) *error = localError;
			return NO;
		}
		PSID owner = NULL;
		PSECURITY_DESCRIPTOR sd = NULL;
		DWORD result = GetSecurityInfo(handle, SE_FILE_OBJECT, OWNER_SECURITY_INFORMATION,
			&owner, NULL, NULL, NULL, &sd);
		BOOL ownerOK = result == ERROR_SUCCESS && MADWinOwnerIsAcceptable(owner, &identity);
		BOOL finalOK = MADWinHandleFinalPathMatches(handle, current, path, &localError);
		CloseHandle(handle);
		if (sd != NULL) LocalFree(sd);
		if (!ownerOK) {
			MADWinIdentityFree(&identity);
			if (error) *error = MADPrivateError(MADPrivateStorageErrorOwnershipMismatch,
				@"An intermediate MAD result cache directory is owned by another account.", path, nil);
			return NO;
		}
		if (!finalOK) {
			MADWinIdentityFree(&identity);
			if (error) *error = localError;
			return NO;
		}
	}
	if (identityReady) MADWinIdentityFree(&identity);
	if (outParentPath != NULL) *outParentPath = current;
	if (outLeaf != NULL) *outLeaf = relative.lastObject;
	if (outRelative != NULL) *outRelative = relative;
	if (outProvenance != NULL) *outProvenance = MADPrivatePathHasManagedProvenance(relative, NO);
	return YES;
}

static BOOL MADWinPathProvenance(NSString *path, BOOL *outProvenance, NSError **error) {
	NSString *anchor = nil;
	NSArray<NSString *> *relative = nil;
	BOOL appGroup = NO;
	if (!MADPrivateValidateManagedPath(path, &anchor, &relative, &appGroup, error)) return NO;
	if (outProvenance != NULL) *outProvenance = MADPrivatePathHasManagedProvenance(relative, NO);
	return YES;
}

static BOOL MADWinPrepareFileWithIdentity(NSString *path, const MADWinIdentity *identity,
										  BOOL create, BOOL provenance, NSError **error);

static BOOL MADWinPrepareDirectoryInternal(NSString *path,
										   BOOL create,
										   BOOL allowSubdirectory,
										   BOOL scanChildren,
										   const MADWinIdentity *identity,
										   NSError **error) {
	NSString *parentPath = nil;
	NSString *leaf = nil;
	NSArray<NSString *> *relative = nil;
	BOOL provenance = NO;
	NSError *localError = nil;
	if (!MADWinResolveParent(path, create, NO, &parentPath, &leaf, &relative, &provenance, &localError)) {
		if (!create && [localError.domain isEqualToString: MADPrivateStorageErrorDomain] &&
			localError.code == MADPrivateStorageErrorNotFound) {
			return YES;
		}
		if (error) *error = localError;
		return NO;
	}
	if (MADPrivatePathIsProtectedContainer(path)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache location is not a managed namespace leaf; it was not modified.", path, nil);
		return NO;
	}
	wchar_t *wide = MADWinWidePath(path);
	if (wide == NULL) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache path cannot be represented.", path, nil);
		return NO;
	}
	DWORD attributes = GetFileAttributesW(wide);
	BOOL created = NO;
	if (attributes == INVALID_FILE_ATTRIBUTES) {
		DWORD attrCode = GetLastError();
		if (attrCode == ERROR_FILE_NOT_FOUND || attrCode == ERROR_PATH_NOT_FOUND) {
			if (!create) {
				free(wide);
				return YES;
			}
			wchar_t *wideParent = MADWinWidePath(parentPath);
			BOOL volumeOK = MADWinEnsureLocalAclVolume(wideParent != NULL ? wideParent : wide, path, &localError);
			free(wideParent);
			if (!volumeOK) {
				free(wide);
				if (error) *error = localError;
				return NO;
			}
			SECURITY_ATTRIBUTES sa;
			PSECURITY_DESCRIPTOR descriptor = NULL;
			if (!MADWinMakePrivateSecurityAttributes(identity, YES, &sa, &descriptor, &localError, path)) {
				free(wide);
				if (error) *error = localError;
				return NO;
			}
			created = CreateDirectoryW(wide, &sa) != 0;
			DWORD createCode = created ? 0 : GetLastError();
			LocalFree(descriptor);
			if (!created) {
				if (createCode == ERROR_ALREADY_EXISTS) {
					attributes = GetFileAttributesW(wide);
					if (attributes == INVALID_FILE_ATTRIBUTES) {
						DWORD code = GetLastError();
						free(wide);
						if (error) *error = MADPrivateSystemError(@"The MAD result cache directory could not be inspected.", path, (int)code);
						return NO;
					}
					created = NO;
				} else {
					free(wide);
					if (error) *error = MADPrivateSystemError(@"The MAD result cache directory could not be created privately.", path, (int)createCode);
					return NO;
				}
			}
		} else {
			free(wide);
			if (error) *error = MADPrivateSystemError(@"The MAD result cache directory could not be inspected.", path, (int)attrCode);
			return NO;
		}
	} else {
		if (attributes & FILE_ATTRIBUTE_REPARSE_POINT) {
			free(wide);
			if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
				@"The MAD result cache directory is a reparse point; it was refused without following or modifying its target.", path, nil);
			return NO;
		}
		if ((attributes & FILE_ATTRIBUTE_DIRECTORY) == 0) {
			free(wide);
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
				@"A non-directory file occupies the MAD result cache directory path; it was left unchanged.", path, nil);
			return NO;
		}
	}
	wchar_t *wideParent = MADWinWidePath(parentPath);
	BOOL volumeOK = MADWinEnsureLocalAclVolume(wideParent != NULL ? wideParent : wide, path, &localError);
	free(wideParent);
	if (!volumeOK) {
		free(wide);
		if (error) *error = localError;
		return NO;
	}
	BOOL accessDenied = NO;
	HANDLE handle = MADWinOpenExistingObject(wide, path, YES, YES, &accessDenied, &localError);
	if (handle == INVALID_HANDLE_VALUE && accessDenied) {
		NSError *ignored = nil;
		HANDLE readHandle = MADWinOpenExistingObject(wide, path, YES, NO, NULL, &ignored);
		free(wide);
		if (readHandle != INVALID_HANDLE_VALUE) {
			BOOL wasPrivate = NO;
			BOOL privateOK = MADWinCheckOrTightenHandle(readHandle, path, YES, NO, identity, &wasPrivate, &ignored);
			CloseHandle(readHandle);
			if (privateOK && wasPrivate) return YES;
		}
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
			@"The MAD result cache directory is not owner-private and its permissions cannot be changed.", path, nil);
		return NO;
	}
	if (handle == INVALID_HANDLE_VALUE) {
		free(wide);
		if (error) *error = localError;
		return NO;
	}
	if (!MADWinHandleFinalPathMatches(handle, path, path, &localError)) {
		CloseHandle(handle);
		if (created) RemoveDirectoryW(wide);
		free(wide);
		if (error) *error = localError;
		return NO;
	}
	BOOL wasPrivate = NO;
	BOOL ok = MADWinCheckOrTightenHandle(handle, path, YES, NO, identity, &wasPrivate, &localError);
	if (!ok) {
		CloseHandle(handle);
		free(wide);
		if (error) *error = localError;
		return NO;
	}
	if (wasPrivate) {
		CloseHandle(handle);
		free(wide);
		return YES;
	}
	if (created) {
		BOOL nowPrivate = NO;
		ok = MADWinCheckOrTightenHandle(handle, path, YES, YES, identity, &nowPrivate, &localError);
		CloseHandle(handle);
		if (!ok) {
			RemoveDirectoryW(wide);
			free(wide);
			if (error) *error = localError;
			return NO;
		}
		free(wide);
		return YES;
	}
	if (!(provenance && MADPrivateIsRecognizedManagedDirectoryName(leaf))) {
		CloseHandle(handle);
		free(wide);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
			@"The existing directory is not a recognized MAD-managed result namespace; it was left unchanged.", path, nil);
		return NO;
	}
	if (scanChildren) {
		NSString *pattern = [path stringByAppendingPathComponent: @"*"];
		wchar_t *widePattern = MADWinWidePath(pattern);
		if (widePattern == NULL) {
			CloseHandle(handle);
			free(wide);
			if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
				@"The MAD result cache directory could not be enumerated.", path, nil);
			return NO;
		}
		WIN32_FIND_DATAW findData;
		HANDLE findHandle = FindFirstFileW(widePattern, &findData);
		DWORD findStartError = findHandle == INVALID_HANDLE_VALUE ? GetLastError() : 0;
		free(widePattern);
		if (findHandle != INVALID_HANDLE_VALUE) {
			BOOL failed = NO;
			do {
				NSString *name = [[NSString alloc] initWithCharacters: findData.cFileName
															   length: wcslen(findData.cFileName)];
				if (name.length == 0 || [name isEqualToString: @"."] || [name isEqualToString: @".."]) continue;
				BOOL isDirectoryEntry = (findData.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
				BOOL isReparseEntry = (findData.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0;
				if (isReparseEntry) continue;
				if (isDirectoryEntry) {
					if (MADPrivateIsManagedSubdirectoryName(name)) {
						if (!allowSubdirectory) continue;
						NSString *childPath = [path stringByAppendingPathComponent: name];
						NSError *childError = nil;
						if (!MADWinPrepareDirectoryInternal(childPath, NO, NO, YES, identity, &childError)) {
							if (error && *error == nil) *error = childError ?: MADPrivateError(MADPrivateStorageErrorIO,
								@"A nested managed result cache directory could not be protected; the parent was left unchanged.", childPath, nil);
							failed = YES;
							break;
						}
					}
					continue;
				}
				if (MADPrivateIsManagedArtifactName(name)) {
					NSString *childPath = [path stringByAppendingPathComponent: name];
					if (MADPrivateDatabasePathIsActive(childPath)) {
						BOOL activePrivate = NO;
						NSError *activeError = nil;
						if (!MADWinInspectPathSecurity(childPath, NO, identity, &activePrivate, &activeError)) {
							if (error && *error == nil) *error = activeError;
							failed = YES;
							break;
						}
						if (!activePrivate) {
							if (error && *error == nil) *error = MADPrivateError(MADPrivateStorageErrorDatabaseInUse,
								@"A managed result cache file is an active SQLite database and is not owner-private; it cannot be repaired while open. Close the connection or refresh the result.",
								childPath, nil);
							failed = YES;
							break;
						}
						continue;
					}
					NSError *childError = nil;
					if (!MADWinPrepareFileWithIdentity(childPath, identity, NO, provenance, &childError)) {
						if (error && *error == nil) *error = childError ?: MADPrivateError(MADPrivateStorageErrorIO,
							@"A managed result cache file could not be protected; the parent was left unchanged.", childPath, nil);
						failed = YES;
						break;
					}
				}
			} while (FindNextFileW(findHandle, &findData));
			DWORD findError = GetLastError();
			FindClose(findHandle);
			if (!failed && findError != ERROR_NO_MORE_FILES) {
				if (error && *error == nil) *error = MADPrivateSystemError(@"The MAD result cache directory could not be enumerated.", path, (int)findError);
				failed = YES;
			}
			if (failed) {
				CloseHandle(handle);
				free(wide);
				return NO;
			}
		} else if (findStartError != ERROR_FILE_NOT_FOUND && findStartError != ERROR_NO_MORE_FILES) {
			CloseHandle(handle);
			free(wide);
			if (error) *error = MADPrivateSystemError(@"The MAD result cache directory could not be enumerated.", path, (int)findStartError);
			return NO;
		}
	}
	BOOL nowPrivate = NO;
	ok = MADWinCheckOrTightenHandle(handle, path, YES, YES, identity, &nowPrivate, &localError);
	CloseHandle(handle);
	free(wide);
	if (!ok) {
		if (error) *error = localError;
		return NO;
	}
	return YES;
}

static BOOL MADWinPrepareDirectory(NSString *path, BOOL create, NSError **error) {
	MADWinIdentity identity;
	if (!MADWinIdentityInit(&identity)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
			@"The current Windows user identity could not be read for cache protection.", path, nil);
		return NO;
	}
	BOOL ok = MADWinPrepareDirectoryInternal(path, create, YES, YES, &identity, error);
	MADWinIdentityFree(&identity);
	return ok;
}

static BOOL MADWinPrepareFileWithIdentity(NSString *path,
										  const MADWinIdentity *identity,
										  BOOL create,
										  BOOL provenance,
										  NSError **error) {
	NSString *parentPath = nil;
	NSString *leaf = nil;
	NSArray<NSString *> *relative = nil;
	BOOL resolvedProvenance = NO;
	NSError *localError = nil;
	if (!MADWinResolveParent(path, NO, YES, &parentPath, &leaf, &relative, &resolvedProvenance, &localError)) {
		if (!create && [localError.domain isEqualToString: MADPrivateStorageErrorDomain] &&
			localError.code == MADPrivateStorageErrorNotFound) {
			return YES;
		}
		if (create && [localError.domain isEqualToString: MADPrivateStorageErrorDomain] &&
			localError.code == MADPrivateStorageErrorNotFound) {
			localError = MADPrivateError(MADPrivateStorageErrorNotDirectory,
				@"The parent directory for a MAD result cache file does not exist.", path, nil);
		}
		if (error) *error = localError;
		return NO;
	}
	provenance = provenance || resolvedProvenance;
	wchar_t *wide = MADWinWidePath(path);
	if (wide == NULL) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache path cannot be represented.", path, nil);
		return NO;
	}
	DWORD attributes = GetFileAttributesW(wide);
	if (attributes == INVALID_FILE_ATTRIBUTES) {
		DWORD attrCode = GetLastError();
		if (attrCode != ERROR_FILE_NOT_FOUND && attrCode != ERROR_PATH_NOT_FOUND) {
			free(wide);
			if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be inspected.", path, (int)attrCode);
			return NO;
		}
		if (!create) {
			free(wide);
			return YES;
		}
		wchar_t *wideParent = MADWinWidePath(parentPath);
		BOOL volumeOK = MADWinEnsureLocalAclVolume(wideParent != NULL ? wideParent : wide, path, &localError);
		free(wideParent);
		if (!volumeOK) {
			free(wide);
			if (error) *error = localError;
			return NO;
		}
		if (MADPrivateDatabasePathIsActive(path)) {
			free(wide);
			if (error) *error = MADPrivateError(MADPrivateStorageErrorDatabaseInUse,
				@"A managed file path is registered as an active SQLite database; it was not created or modified.", path, nil);
			return NO;
		}
		SECURITY_ATTRIBUTES sa;
		PSECURITY_DESCRIPTOR descriptor = NULL;
		if (!MADWinMakePrivateSecurityAttributes(identity, NO, &sa, &descriptor, &localError, path)) {
			free(wide);
			if (error) *error = localError;
			return NO;
		}
		HANDLE created = CreateFileW(wide, GENERIC_WRITE | READ_CONTROL,
			FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, &sa, CREATE_NEW,
			FILE_ATTRIBUTE_NORMAL, NULL);
		DWORD createCode = created == INVALID_HANDLE_VALUE ? GetLastError() : 0;
		LocalFree(descriptor);
		if (created == INVALID_HANDLE_VALUE) {
			if (createCode == ERROR_FILE_EXISTS || createCode == ERROR_ALREADY_EXISTS) {
				free(wide);
				return MADWinPrepareFileWithIdentity(path, identity, NO, provenance, error);
			}
			free(wide);
			if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be created privately.", path, (int)createCode);
			return NO;
		}
		BOOL ok = MADWinHandleFinalPathMatches(created, path, path, &localError) &&
			MADWinCheckOrTightenHandle(created, path, NO, YES, identity, NULL, &localError);
		CloseHandle(created);
		if (!ok) {
			DeleteFileW(wide);
			free(wide);
			if (error) *error = localError;
			return NO;
		}
		free(wide);
		return YES;
	}
	if (attributes & FILE_ATTRIBUTE_REPARSE_POINT) {
		free(wide);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
			@"The MAD result cache file is a reparse point; it was refused without following or modifying its target.", path, nil);
		return NO;
	}
	if ((attributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
		free(wide);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
			@"A non-regular file occupies a MAD result cache file path; it was left unchanged.", path, nil);
		return NO;
	}
	wchar_t *wideParent = MADWinWidePath(parentPath);
	BOOL volumeOK = MADWinEnsureLocalAclVolume(wideParent != NULL ? wideParent : wide, path, &localError);
	free(wideParent);
	if (!volumeOK) {
		free(wide);
		if (error) *error = localError;
		return NO;
	}
	if (MADPrivateDatabasePathIsActive(path)) {
		BOOL wasPrivate = NO;
		if (!MADWinInspectPathSecurity(path, NO, identity, &wasPrivate, &localError)) {
			free(wide);
			if (error) *error = localError;
			return NO;
		}
		free(wide);
		if (!wasPrivate) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorDatabaseInUse,
				@"The MAD result cache file is in use by an active SQLite connection and is not owner-private; it cannot be repaired while open. Close the connection or refresh the result.", path, nil);
			return NO;
		}
		return YES;
	}
	BOOL accessDenied = NO;
	HANDLE handle = MADWinOpenExistingObject(wide, path, NO, YES, &accessDenied, &localError);
	if (handle == INVALID_HANDLE_VALUE && accessDenied) {
		NSError *ignored = nil;
		HANDLE readHandle = MADWinOpenExistingObject(wide, path, NO, NO, NULL, &ignored);
		free(wide);
		if (readHandle != INVALID_HANDLE_VALUE) {
			BOOL wasPrivate = NO;
			BOOL privateOK = MADWinCheckOrTightenHandle(readHandle, path, NO, NO, identity, &wasPrivate, &ignored);
			CloseHandle(readHandle);
			if (privateOK && wasPrivate) return YES;
		}
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
			@"The MAD result cache file is not owner-private and its permissions cannot be changed.", path, nil);
		return NO;
	}
	if (handle == INVALID_HANDLE_VALUE) {
		free(wide);
		if (error) *error = localError;
		return NO;
	}
	BY_HANDLE_FILE_INFORMATION info;
	memset(&info, 0, sizeof(info));
	if (!GetFileInformationByHandle(handle, &info)) {
		DWORD code = GetLastError();
		CloseHandle(handle);
		free(wide);
		if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be inspected.", path, (int)code);
		return NO;
	}
	if (info.nNumberOfLinks > 1) {
		CloseHandle(handle);
		free(wide);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedHardLink,
			@"The MAD result cache file has an unexpected hard link; it was refused without modifying any linked file.", path, nil);
		return NO;
	}
	if (!MADWinHandleFinalPathMatches(handle, path, path, &localError)) {
		CloseHandle(handle);
		free(wide);
		if (error) *error = localError;
		return NO;
	}
	BOOL wasPrivate = NO;
	BOOL ok = MADWinCheckOrTightenHandle(handle, path, NO, NO, identity, &wasPrivate, &localError);
	if (!ok) {
		CloseHandle(handle);
		free(wide);
		if (error) *error = localError;
		return NO;
	}
	if (wasPrivate) {
		CloseHandle(handle);
		free(wide);
		return YES;
	}
	if (!(provenance && MADPrivateIsManagedArtifactName(leaf))) {
		CloseHandle(handle);
		free(wide);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
			@"The existing file is not in a recognized MAD-managed namespace with a managed artifact name; it was left unchanged.", path, nil);
		return NO;
	}
	ok = MADWinCheckOrTightenHandle(handle, path, NO, YES, identity, NULL, &localError);
	CloseHandle(handle);
	free(wide);
	if (!ok) {
		if (error) *error = localError;
		return NO;
	}
	return YES;
}

static BOOL MADWinPrepareFile(NSString *path, BOOL create, NSError **error) {
	MADWinIdentity identity;
	if (!MADWinIdentityInit(&identity)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
			@"The current Windows user identity could not be read for cache protection.", path, nil);
		return NO;
	}
	BOOL ok = MADWinPrepareFileWithIdentity(path, &identity, create, NO, error);
	MADWinIdentityFree(&identity);
	return ok;
}

static BOOL MADWinValidateFile(NSString *path, NSError **error) {
	NSString *parentPath = nil;
	NSString *leaf = nil;
	NSArray<NSString *> *relative = nil;
	BOOL provenance = NO;
	NSError *localError = nil;
	if (!MADWinResolveParent(path, NO, YES, &parentPath, &leaf, &relative, &provenance, &localError)) {
		if ([localError.domain isEqualToString: MADPrivateStorageErrorDomain] &&
			localError.code == MADPrivateStorageErrorNotFound) {
			localError = MADPrivateError(MADPrivateStorageErrorNotFound,
				@"The MAD result cache file does not exist.", path, nil);
		}
		if (error) *error = localError;
		return NO;
	}
	wchar_t *wide = MADWinWidePath(path);
	if (wide == NULL) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache path cannot be represented.", path, nil);
		return NO;
	}
	DWORD attributes = GetFileAttributesW(wide);
	if (attributes == INVALID_FILE_ATTRIBUTES) {
		DWORD code = GetLastError();
		free(wide);
		if (code == ERROR_FILE_NOT_FOUND || code == ERROR_PATH_NOT_FOUND) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorNotFound,
				@"The MAD result cache file does not exist.", path, nil);
		} else {
			if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be inspected.", path, (int)code);
		}
		return NO;
	}
	if (attributes & FILE_ATTRIBUTE_REPARSE_POINT) {
		free(wide);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
			@"The MAD result cache file is a reparse point; it was refused without following or modifying its target.", path, nil);
		return NO;
	}
	if ((attributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
		free(wide);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
			@"The MAD result cache entry is not a regular file; it was left unchanged.", path, nil);
		return NO;
	}
	HANDLE metadataHandle = MADWinOpenExistingObject(wide, path, NO, NO, NULL, &localError);
	if (metadataHandle == INVALID_HANDLE_VALUE) {
		free(wide);
		if (error) *error = localError;
		return NO;
	}
	BY_HANDLE_FILE_INFORMATION metadataInfo;
	memset(&metadataInfo, 0, sizeof(metadataInfo));
	BOOL metadataOK = GetFileInformationByHandle(metadataHandle, &metadataInfo) != 0;
	DWORD metadataCode = metadataOK ? 0 : GetLastError();
	BOOL pathOK = metadataOK && MADWinHandleFinalPathMatches(metadataHandle, path, path, &localError);
	CloseHandle(metadataHandle);
	if (!metadataOK) {
		free(wide);
		if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be inspected.", path, (int)metadataCode);
		return NO;
	}
	if (metadataInfo.nNumberOfLinks > 1) {
		free(wide);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedHardLink,
			@"The MAD result cache file has an unexpected hard link; it was left unchanged.", path, nil);
		return NO;
	}
	if (!pathOK) {
		free(wide);
		if (error) *error = localError;
		return NO;
	}
	wchar_t *wideParent = MADWinWidePath(parentPath);
	BOOL volumeOK = MADWinEnsureLocalAclVolume(wideParent != NULL ? wideParent : wide, path, &localError);
	free(wideParent);
	free(wide);
	if (!volumeOK) {
		if (error) *error = localError;
		return NO;
	}
	MADWinIdentity identity;
	if (!MADWinIdentityInit(&identity)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
			@"The current Windows user identity could not be read for cache protection.", path, nil);
		return NO;
	}
	BOOL wasPrivate = NO;
	BOOL ok = MADWinInspectPathSecurity(path, NO, &identity, &wasPrivate, &localError);
	MADWinIdentityFree(&identity);
	if (!ok) {
		if (error) *error = localError;
		return NO;
	}
	if (!wasPrivate) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
			@"The MAD result cache file is not owner-private; it was left unchanged and cannot be trusted.", path, nil);
		return NO;
	}
	return YES;
}

static BOOL MADWinValidateDestination(NSString *path, const MADWinIdentity *identity, NSError **error) {
	NSString *parentPath = nil;
	NSString *leaf = nil;
	NSArray<NSString *> *relative = nil;
	BOOL provenance = NO;
	NSError *localError = nil;
	if (!MADWinResolveParent(path, NO, YES, &parentPath, &leaf, &relative, &provenance, &localError)) {
		if ([localError.domain isEqualToString: MADPrivateStorageErrorDomain] &&
			localError.code == MADPrivateStorageErrorNotFound) {
			localError = MADPrivateError(MADPrivateStorageErrorNotDirectory,
				@"The parent directory for a MAD result cache file does not exist.", path, nil);
		}
		if (error) *error = localError;
		return NO;
	}
	if (MADPrivateDatabasePathIsActive(path)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorDatabaseInUse,
			@"The MAD result cache destination is an active SQLite database; it was not modified.", path, nil);
		return NO;
	}
	wchar_t *wide = MADWinWidePath(path);
	if (wide == NULL) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache path cannot be represented.", path, nil);
		return NO;
	}
	DWORD attributes = GetFileAttributesW(wide);
	if (attributes != INVALID_FILE_ATTRIBUTES) {
		if (attributes & FILE_ATTRIBUTE_REPARSE_POINT) {
			free(wide);
			if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
				@"The MAD result cache file destination is a reparse point; it was refused without following its target.", path, nil);
			return NO;
		}
		if (attributes & FILE_ATTRIBUTE_DIRECTORY) {
			free(wide);
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
				@"A non-regular file occupies the MAD result cache file destination; it was left unchanged.", path, nil);
			return NO;
		}
		BOOL accessDenied = NO;
		HANDLE handle = MADWinOpenExistingObject(wide, path, NO, NO, &accessDenied, &localError);
		free(wide);
		if (handle == INVALID_HANDLE_VALUE) {
			if (error) *error = localError;
			return NO;
		}
		BY_HANDLE_FILE_INFORMATION info;
		memset(&info, 0, sizeof(info));
		BOOL infoOK = GetFileInformationByHandle(handle, &info) != 0;
		if (!infoOK) {
			DWORD code = GetLastError();
			CloseHandle(handle);
			if (error) *error = MADPrivateSystemError(@"The MAD result cache file destination could not be inspected.", path, (int)code);
			return NO;
		}
		if (info.nNumberOfLinks > 1) {
			CloseHandle(handle);
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedHardLink,
				@"The MAD result cache file destination has an unexpected hard link; it was left unchanged.", path, nil);
			return NO;
		}
		PSID owner = NULL;
		PSECURITY_DESCRIPTOR sd = NULL;
		DWORD result = GetSecurityInfo(handle, SE_FILE_OBJECT, OWNER_SECURITY_INFORMATION,
			&owner, NULL, NULL, NULL, &sd);
		BOOL finalOK = MADWinHandleFinalPathMatches(handle, path, path, &localError);
		CloseHandle(handle);
		BOOL ownerOK = result == ERROR_SUCCESS && MADWinOwnerIsAcceptable(owner, identity);
		if (sd != NULL) LocalFree(sd);
		if (!ownerOK) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorOwnershipMismatch,
				@"The MAD result cache file destination is owned by another account.", path, nil);
			return NO;
		}
		if (!finalOK) {
			if (error) *error = localError;
			return NO;
		}
		BOOL wasPrivate = NO;
		if (!MADWinInspectPathSecurity(path, NO, identity, &wasPrivate, &localError)) {
			if (error) *error = localError;
			return NO;
		}
		if (!wasPrivate && !(provenance && MADPrivateIsManagedArtifactName(leaf))) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorUnsupportedLocation,
				@"The existing file is not in a recognized MAD-managed namespace with a managed artifact name; it was left unchanged.", path, nil);
			return NO;
		}
	} else {
		DWORD code = GetLastError();
		free(wide);
		if (code != ERROR_FILE_NOT_FOUND) {
			if (error) *error = MADPrivateSystemError(@"The MAD result cache file destination could not be inspected.", path, (int)code);
			return NO;
		}
	}
	wchar_t *wideParent = MADWinWidePath(parentPath);
	BOOL volumeOK = MADWinEnsureLocalAclVolume(wideParent, path, &localError);
	free(wideParent);
	if (!volumeOK) {
		if (error) *error = localError;
		return NO;
	}
	return YES;
}

static BOOL MADWinWriteDataPrivate(NSData *data, NSString *path, NSError **error) {
	MADWinIdentity identity;
	if (!MADWinIdentityInit(&identity)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
			@"The current Windows user identity could not be read for cache protection.", path, nil);
		return NO;
	}
	if (!MADWinValidateDestination(path, &identity, error)) {
		MADWinIdentityFree(&identity);
		return NO;
	}
	NSString *parent = path.stringByDeletingLastPathComponent;
	NSString *tempName = [NSString stringWithFormat: @".mad-private-%@.tmp", NSUUID.UUID.UUIDString.lowercaseString];
	NSString *tempPath = [parent stringByAppendingPathComponent: tempName];
	wchar_t *wideTemp = MADWinWidePath(tempPath);
	wchar_t *wideDest = MADWinWidePath(path);
	if (wideTemp == NULL || wideDest == NULL) {
		free(wideTemp);
		free(wideDest);
		MADWinIdentityFree(&identity);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache file path cannot be represented.", path, nil);
		return NO;
	}
	SECURITY_ATTRIBUTES sa;
	PSECURITY_DESCRIPTOR descriptor = NULL;
	if (!MADWinMakePrivateSecurityAttributes(&identity, NO, &sa, &descriptor, error, path)) {
		free(wideTemp);
		free(wideDest);
		MADWinIdentityFree(&identity);
		return NO;
	}
	HANDLE handle = CreateFileW(wideTemp, GENERIC_WRITE | READ_CONTROL, 0, &sa, CREATE_NEW,
		FILE_ATTRIBUTE_NORMAL, NULL);
	DWORD createCode = handle == INVALID_HANDLE_VALUE ? GetLastError() : 0;
	LocalFree(descriptor);
	if (handle == INVALID_HANDLE_VALUE) {
		free(wideTemp);
		free(wideDest);
		MADWinIdentityFree(&identity);
		if (error) *error = MADPrivateSystemError(@"A private temporary file could not be created for the result cache.", path, (int)createCode);
		return NO;
	}
	BOOL ok = MADWinCheckOrTightenHandle(handle, tempPath, NO, YES, &identity, NULL, error);
	const uint8_t *bytes = data.bytes;
	NSUInteger total = data.length;
	NSUInteger written = 0;
	while (ok && written < total) {
		DWORD chunk = (DWORD)((total - written) > 0x10000000UL ? 0x10000000UL : (total - written));
		DWORD wrote = 0;
		if (!WriteFile(handle, bytes + written, chunk, &wrote, NULL) || wrote == 0) {
			DWORD code = GetLastError();
			if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be written.", path, (int)code);
			ok = NO;
			break;
		}
		written += wrote;
	}
	if (!CloseHandle(handle) && ok) {
		if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be closed.", path, (int)GetLastError());
		ok = NO;
	}
	if (ok) {
		@synchronized(MADPrivateRegistryLockObject()) {
			if (MADPrivatePathIsActiveDatabaseLocked(path)) {
				if (error) *error = MADPrivateError(MADPrivateStorageErrorDatabaseInUse,
					@"The MAD result cache destination became an active SQLite database; it was not replaced.", path, nil);
				ok = NO;
			} else if (!MoveFileExW(wideTemp, wideDest, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
				DWORD code = GetLastError();
				if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be replaced atomically.", path, (int)code);
				ok = NO;
			}
		}
	}
	if (!ok) DeleteFileW(wideTemp);
	free(wideTemp);
	free(wideDest);
	MADWinIdentityFree(&identity);
	return ok;
}

static BOOL MADWinWriteFileCustom(NSString *path,
								  BOOL durable,
								  NSError **error,
								  BOOL (^writer)(NSURL *temporaryURL, NSError **error)) {
	MADWinIdentity identity;
	if (!MADWinIdentityInit(&identity)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
			@"The current Windows user identity could not be read for cache protection.", path, nil);
		return NO;
	}
	if (!MADWinValidateDestination(path, &identity, error)) {
		MADWinIdentityFree(&identity);
		return NO;
	}
	NSString *parent = path.stringByDeletingLastPathComponent;
	NSString *tempName = [NSString stringWithFormat: @".mad-private-%@.tmp", NSUUID.UUID.UUIDString.lowercaseString];
	NSString *tempPath = [parent stringByAppendingPathComponent: tempName];
	wchar_t *wideTemp = MADWinWidePath(tempPath);
	wchar_t *wideDest = MADWinWidePath(path);
	if (wideTemp == NULL || wideDest == NULL) {
		free(wideTemp);
		free(wideDest);
		MADWinIdentityFree(&identity);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache file path cannot be represented.", path, nil);
		return NO;
	}
	SECURITY_ATTRIBUTES sa;
	PSECURITY_DESCRIPTOR descriptor = NULL;
	if (!MADWinMakePrivateSecurityAttributes(&identity, NO, &sa, &descriptor, error, path)) {
		free(wideTemp);
		free(wideDest);
		MADWinIdentityFree(&identity);
		return NO;
	}
	HANDLE handle = CreateFileW(wideTemp, GENERIC_READ | GENERIC_WRITE | READ_CONTROL, 0, &sa, CREATE_NEW,
		FILE_ATTRIBUTE_NORMAL, NULL);
	DWORD createCode = handle == INVALID_HANDLE_VALUE ? GetLastError() : 0;
	LocalFree(descriptor);
	if (handle == INVALID_HANDLE_VALUE) {
		free(wideTemp);
		free(wideDest);
		MADWinIdentityFree(&identity);
		if (error) *error = MADPrivateSystemError(@"A private temporary file could not be created for the result cache.", path, (int)createCode);
		return NO;
	}
	BY_HANDLE_FILE_INFORMATION tempInfo;
	memset(&tempInfo, 0, sizeof(tempInfo));
	BOOL ok = MADWinHandleFinalPathMatches(handle, tempPath, path, error) &&
		GetFileInformationByHandle(handle, &tempInfo) &&
		MADWinCheckOrTightenHandle(handle, tempPath, NO, YES, &identity, NULL, error);
	if (!CloseHandle(handle) && ok) {
		if (error) *error = MADPrivateSystemError(@"The private temporary result cache file could not be closed.", path, (int)GetLastError());
		ok = NO;
	}
	if (!ok) {
		DeleteFileW(wideTemp);
		free(wideTemp);
		free(wideDest);
		MADWinIdentityFree(&identity);
		return NO;
	}
	NSError *writerError = nil;
	BOOL wrote = writer ? writer([NSURL fileURLWithPath: tempPath], &writerError) : NO;
	if (!wrote) {
		DeleteFileW(wideTemp);
		for (NSString *suffix in @[ @"-journal", @"-wal", @"-shm" ]) {
			wchar_t *sidewide = MADWinWidePath([tempPath stringByAppendingString: suffix]);
			if (sidewide != NULL) { DeleteFileW(sidewide); free(sidewide); }
		}
		free(wideTemp);
		free(wideDest);
		MADWinIdentityFree(&identity);
		if (error) *error = writerError ?: MADPrivateError(MADPrivateStorageErrorIO,
			@"The private result cache file could not be produced.", path, nil);
		return NO;
	}
	// Revalidate the temporary file after the writer closes its handles.
	DWORD attributes = GetFileAttributesW(wideTemp);
	BY_HANDLE_FILE_INFORMATION afterInfo;
	memset(&afterInfo, 0, sizeof(afterInfo));
	BOOL afterOK = attributes != INVALID_FILE_ATTRIBUTES && !(attributes & FILE_ATTRIBUTE_REPARSE_POINT) &&
		!(attributes & FILE_ATTRIBUTE_DIRECTORY);
	HANDLE verifyHandle = afterOK ? CreateFileW(wideTemp, GENERIC_READ | READ_CONTROL | (durable ? GENERIC_WRITE : 0),
		FILE_SHARE_READ | FILE_SHARE_WRITE, NULL, OPEN_EXISTING,
		FILE_FLAG_OPEN_REPARSE_POINT, NULL) : INVALID_HANDLE_VALUE;
	if (verifyHandle != INVALID_HANDLE_VALUE) {
		afterOK = MADWinHandleFinalPathMatches(verifyHandle, tempPath, path, error) &&
			GetFileInformationByHandle(verifyHandle, &afterInfo) &&
			afterInfo.nNumberOfLinks == 1 &&
			afterInfo.dwVolumeSerialNumber == tempInfo.dwVolumeSerialNumber &&
			afterInfo.nFileIndexHigh == tempInfo.nFileIndexHigh &&
			afterInfo.nFileIndexLow == tempInfo.nFileIndexLow &&
			MADWinCheckOrTightenHandle(verifyHandle, tempPath, NO, NO, &identity, NULL, error);
		if (afterOK && durable && !FlushFileBuffers(verifyHandle)) {
			if (error) *error = MADPrivateSystemError(@"The copied MAD result cache file could not be flushed durably.", path, (int)GetLastError());
			afterOK = NO;
		}
		CloseHandle(verifyHandle);
	} else {
		afterOK = NO;
		if (error && *error == nil) {
			*error = MADPrivateError(MADPrivateStorageErrorInsecurePermissions,
				@"The private temporary result cache file disappeared or changed while it was being written.", path, nil);
		}
	}
	for (NSString *suffix in @[ @"-journal", @"-wal", @"-shm" ]) {
		NSString *sidecar = [tempPath stringByAppendingString: suffix];
		wchar_t *sidewide = MADWinWidePath(sidecar);
		BOOL sidecarExists = sidewide != NULL && GetFileAttributesW(sidewide) != INVALID_FILE_ATTRIBUTES;
		free(sidewide);
		if (sidecarExists) {
			afterOK = NO;
			if (error && *error == nil) {
				*error = MADPrivateError(MADPrivateStorageErrorIO,
					@"The temporary result database left a journal or WAL sidecar behind; it was not published.", path, nil);
			}
		}
	}
	if (!afterOK) {
		DeleteFileW(wideTemp);
		for (NSString *suffix in @[ @"-journal", @"-wal", @"-shm" ]) {
			wchar_t *sidewide = MADWinWidePath([tempPath stringByAppendingString: suffix]);
			if (sidewide != NULL) { DeleteFileW(sidewide); free(sidewide); }
		}
		free(wideTemp);
		free(wideDest);
		MADWinIdentityFree(&identity);
		return NO;
	}
	BOOL renamed = NO;
	@synchronized(MADPrivateRegistryLockObject()) {
		if (MADPrivatePathIsActiveDatabaseLocked(path)) {
			if (error) *error = MADPrivateError(MADPrivateStorageErrorDatabaseInUse,
				@"The MAD result cache destination became an active SQLite database; it was not replaced.", path, nil);
		} else if (!MoveFileExW(wideTemp, wideDest, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
			DWORD code = GetLastError();
			if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be replaced atomically.", path, (int)code);
		} else {
			renamed = YES;
		}
	}
	if (!renamed) DeleteFileW(wideTemp);
	free(wideTemp);
	free(wideDest);
	MADWinIdentityFree(&identity);
	return renamed;
}

static BOOL MADWinCopyFilePrivate(NSString *sourcePath, NSString *destinationPath, BOOL durable, NSError **error) {
	MADWinIdentity identity;
	if (!MADWinIdentityInit(&identity)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
			@"The current Windows user identity could not be read for cache protection.", sourcePath, nil);
		return NO;
	}
	if (MADPrivateDatabasePathIsActive(sourcePath)) {
		MADWinIdentityFree(&identity);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorDatabaseInUse,
			@"The source result file is an active SQLite database and cannot be copied through an independent descriptor; close it or use SQLite backup.", sourcePath, nil);
		return NO;
	}
	NSString *sourceParent = nil;
	NSString *sourceLeaf = nil;
	NSArray<NSString *> *sourceRelative = nil;
	BOOL sourceProvenance = NO;
	NSError *localError = nil;
	if (!MADWinResolveParent(sourcePath, NO, NO, &sourceParent, &sourceLeaf, &sourceRelative, &sourceProvenance, &localError)) {
		if ([localError.domain isEqualToString: MADPrivateStorageErrorDomain] &&
			localError.code == MADPrivateStorageErrorNotFound) {
			localError = MADPrivateError(MADPrivateStorageErrorNotFound,
				@"The source result file does not exist.", sourcePath, nil);
		}
		MADWinIdentityFree(&identity);
		if (error) *error = localError;
		return NO;
	}
	wchar_t *wideSource = MADWinWidePath(sourcePath);
	if (wideSource == NULL) {
		MADWinIdentityFree(&identity);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The source result file path cannot be represented.", sourcePath, nil);
		return NO;
	}
	DWORD sourceAttributes = GetFileAttributesW(wideSource);
	if (sourceAttributes == INVALID_FILE_ATTRIBUTES) {
		DWORD code = GetLastError();
		free(wideSource);
		MADWinIdentityFree(&identity);
		if (error) *error = MADPrivateSystemError(@"The source result file could not be inspected.", sourcePath, (int)code);
		return NO;
	}
	if (sourceAttributes & FILE_ATTRIBUTE_REPARSE_POINT) {
		free(wideSource);
		MADWinIdentityFree(&identity);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorSymbolicLink,
			@"The source result file is a reparse point; it was refused without following its target.", sourcePath, nil);
		return NO;
	}
	if (sourceAttributes & FILE_ATTRIBUTE_DIRECTORY) {
		free(wideSource);
		MADWinIdentityFree(&identity);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorUnexpectedFileType,
			@"The source result file is not a regular file.", sourcePath, nil);
		return NO;
	}
	wchar_t *wideSourceParent = MADWinWidePath(sourceParent);
	BOOL sourceVolumeOK = MADWinEnsureLocalAclVolume(wideSourceParent != NULL ? wideSourceParent : wideSource, sourcePath, &localError);
	free(wideSourceParent);
	if (!sourceVolumeOK) {
		free(wideSource);
		MADWinIdentityFree(&identity);
		if (error) *error = localError;
		return NO;
	}
	HANDLE sourceHandle = CreateFileW(wideSource, GENERIC_READ | READ_CONTROL,
		FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
		FILE_FLAG_OPEN_REPARSE_POINT, NULL);
	free(wideSource);
	if (sourceHandle == INVALID_HANDLE_VALUE) {
		DWORD code = GetLastError();
		MADWinIdentityFree(&identity);
		if (error) *error = MADPrivateSystemError(@"The source result file could not be opened.", sourcePath, (int)code);
		return NO;
	}
	BY_HANDLE_FILE_INFORMATION sourceInfo;
	memset(&sourceInfo, 0, sizeof(sourceInfo));
	BOOL sourceOK = GetFileInformationByHandle(sourceHandle, &sourceInfo) &&
		!(sourceInfo.dwFileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY)) &&
		GetFileType(sourceHandle) == FILE_TYPE_DISK &&
		MADWinHandleFinalPathMatches(sourceHandle, sourcePath, sourcePath, &localError);
	if (sourceOK && sourceInfo.nNumberOfLinks > 1) {
		sourceOK = NO;
		localError = MADPrivateError(MADPrivateStorageErrorUnexpectedHardLink,
			@"The source result file has an unexpected hard link; it was refused.", sourcePath, nil);
	}
	if (sourceOK) {
		PSID sourceOwner = NULL;
		PSECURITY_DESCRIPTOR sourceSD = NULL;
		DWORD result = GetSecurityInfo(sourceHandle, SE_FILE_OBJECT, OWNER_SECURITY_INFORMATION,
			&sourceOwner, NULL, NULL, NULL, &sourceSD);
		sourceOK = result == ERROR_SUCCESS && MADWinOwnerIsAcceptable(sourceOwner, &identity);
		if (sourceSD != NULL) LocalFree(sourceSD);
		if (!sourceOK && localError == nil) {
			localError = MADPrivateError(MADPrivateStorageErrorOwnershipMismatch,
				@"The source result file is not owned by the current account.", sourcePath, nil);
		}
	}
	if (!sourceOK) {
		CloseHandle(sourceHandle);
		MADWinIdentityFree(&identity);
		if (error) *error = localError ?: MADPrivateError(MADPrivateStorageErrorOwnershipMismatch,
			@"The source result file is not a current-user-owned regular file.", sourcePath, nil);
		return NO;
	}
	if (!MADWinValidateDestination(destinationPath, &identity, error)) {
		CloseHandle(sourceHandle);
		MADWinIdentityFree(&identity);
		return NO;
	}
	NSString *parent = destinationPath.stringByDeletingLastPathComponent;
	NSString *tempName = [NSString stringWithFormat: @".mad-private-%@.tmp", NSUUID.UUID.UUIDString.lowercaseString];
	NSString *tempPath = [parent stringByAppendingPathComponent: tempName];
	wchar_t *wideTemp = MADWinWidePath(tempPath);
	wchar_t *wideDest = MADWinWidePath(destinationPath);
	if (wideTemp == NULL || wideDest == NULL) {
		free(wideTemp);
		free(wideDest);
		CloseHandle(sourceHandle);
		MADWinIdentityFree(&identity);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache file path cannot be represented.", destinationPath, nil);
		return NO;
	}
	SECURITY_ATTRIBUTES sa;
	PSECURITY_DESCRIPTOR descriptor = NULL;
	if (!MADWinMakePrivateSecurityAttributes(&identity, NO, &sa, &descriptor, error, destinationPath)) {
		free(wideTemp);
		free(wideDest);
		CloseHandle(sourceHandle);
		MADWinIdentityFree(&identity);
		return NO;
	}
	HANDLE handle = CreateFileW(wideTemp, GENERIC_WRITE | READ_CONTROL, 0, &sa, CREATE_NEW,
		FILE_ATTRIBUTE_NORMAL, NULL);
	DWORD createCode = handle == INVALID_HANDLE_VALUE ? GetLastError() : 0;
	LocalFree(descriptor);
	if (handle == INVALID_HANDLE_VALUE) {
		free(wideTemp);
		free(wideDest);
		CloseHandle(sourceHandle);
		MADWinIdentityFree(&identity);
		if (error) *error = MADPrivateSystemError(@"A private temporary file could not be created for the result copy.", destinationPath, (int)createCode);
		return NO;
	}
	BOOL ok = MADWinCheckOrTightenHandle(handle, tempPath, NO, YES, &identity, NULL, error);
	const size_t bufferSize = 256 * 1024;
	uint8_t *buffer = ok ? malloc(bufferSize) : NULL;
	if (ok && buffer == NULL) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
			@"A copy buffer for the MAD result cache file could not be allocated.", destinationPath, nil);
		ok = NO;
	}
	while (ok) {
		DWORD got = 0;
		if (!ReadFile(sourceHandle, buffer, (DWORD)bufferSize, &got, NULL)) {
			DWORD code = GetLastError();
			if (error) *error = MADPrivateSystemError(@"The source result file could not be read.", sourcePath, (int)code);
			ok = NO;
			break;
		}
		if (got == 0) break;
		DWORD offset = 0;
		while (offset < got) {
			DWORD wrote = 0;
			if (!WriteFile(handle, buffer + offset, got - offset, &wrote, NULL) || wrote == 0) {
				DWORD code = GetLastError();
				if (error) *error = MADPrivateSystemError(@"The copied MAD result cache file could not be written.", destinationPath, (int)code);
				ok = NO;
				break;
			}
			offset += wrote;
		}
	}
	free(buffer);
	CloseHandle(sourceHandle);
	if (ok && durable && !FlushFileBuffers(handle)) {
		DWORD code = GetLastError();
		if (error) *error = MADPrivateSystemError(@"The copied MAD result cache file could not be flushed durably.", destinationPath, (int)code);
		ok = NO;
	}
	if (!CloseHandle(handle) && ok) {
		if (error) *error = MADPrivateSystemError(@"The copied MAD result cache file could not be closed.", destinationPath, (int)GetLastError());
		ok = NO;
	}
	if (ok) {
		@synchronized(MADPrivateRegistryLockObject()) {
			if (MADPrivatePathIsActiveDatabaseLocked(destinationPath)) {
				if (error) *error = MADPrivateError(MADPrivateStorageErrorDatabaseInUse,
					@"The MAD result cache destination became an active SQLite database; it was not replaced.", destinationPath, nil);
				ok = NO;
			} else if (!MoveFileExW(wideTemp, wideDest, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
				DWORD code = GetLastError();
				if (error) *error = MADPrivateSystemError(@"The MAD result cache file could not be replaced atomically.", destinationPath, (int)code);
				ok = NO;
			}
		}
	}
	if (!ok) DeleteFileW(wideTemp);
	free(wideTemp);
	free(wideDest);
	MADWinIdentityFree(&identity);
	return ok;
}

static BOOL MADWinDirectoryIsPrivate(NSString *path) {
	NSError *ignored = nil;
	NSString *parentPath = nil;
	NSString *leaf = nil;
	NSArray<NSString *> *relative = nil;
	BOOL provenance = NO;
	if (!MADWinResolveParent(path, NO, NO, &parentPath, &leaf, &relative, &provenance, &ignored)) return NO;
	MADWinIdentity identity;
	if (!MADWinIdentityInit(&identity)) return NO;
	BOOL ok = NO;
	BOOL wasPrivate = NO;
	if (MADWinInspectPathSecurity(path, YES, &identity, &wasPrivate, &ignored) && wasPrivate) {
		wchar_t *wide = MADWinWidePath(path);
		if (wide != NULL) {
			DWORD attributes = GetFileAttributesW(wide);
			if (attributes != INVALID_FILE_ATTRIBUTES && (attributes & FILE_ATTRIBUTE_DIRECTORY)) {
				HANDLE handle = CreateFileW(wide, READ_CONTROL,
					FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
					FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
				if (handle != INVALID_HANDLE_VALUE) {
					if (MADWinHandleFinalPathMatches(handle, path, path, &ignored)) ok = YES;
					CloseHandle(handle);
				}
			}
			free(wide);
		}
	}
	MADWinIdentityFree(&identity);
	return ok;
}


#endif
#pragma mark - Public surface

@interface MADPrivateVerifiedReaderClaim ()
@property (nonatomic, readwrite, copy) NSURL *databaseURL;
@property (nonatomic) BOOL released;
- (instancetype)initWithDatabaseURL:(NSURL *)databaseURL;
@end

@implementation MADPrivateStorage

+ (BOOL)prepareManagedDirectoryAtURL:(NSURL *)directoryURL
					 createIfMissing:(BOOL)createIfMissing
							   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	NSError *localError = nil;
	NSString *path = nil;
	if (!MADPrivateValidateURL(directoryURL, &path, &localError)) {
		if (error) *error = localError;
		return NO;
	}
	if (MADPrivatePathIsProtectedContainer(path)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache location is not a managed namespace leaf; it was not modified.", path, nil);
		return NO;
	}
#if defined(_WIN32)
	BOOL ok = MADWinPrepareDirectory(path, createIfMissing, &localError);
#else
	BOOL ok = MADPosixPrepareDirectory(path, createIfMissing, &localError);
#endif
	if (!ok) {
		if (error) *error = localError ?: MADPrivateError(MADPrivateStorageErrorIO,
			@"The MAD result cache directory could not be verified as owner-private.", path, nil);
		return NO;
	}
	return YES;
}

+ (BOOL)prepareManagedFileAtURL:(NSURL *)fileURL
				createIfMissing:(BOOL)createIfMissing
						  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	NSError *localError = nil;
	NSString *path = nil;
	if (!MADPrivateValidateURL(fileURL, &path, &localError)) {
		if (error) *error = localError;
		return NO;
	}
	if (MADPrivatePathIsProtectedContainer(path)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache file location is not managed storage; it was not modified.", path, nil);
		return NO;
	}
#if defined(_WIN32)
	BOOL ok = MADWinPrepareFile(path, createIfMissing, &localError);
#else
	BOOL ok = MADPosixPrepareFile(path, createIfMissing, &localError);
#endif
	if (!ok) {
		if (error) *error = localError ?: MADPrivateError(MADPrivateStorageErrorIO,
			@"The MAD result cache file could not be verified as owner-private.", path, nil);
		return NO;
	}
	return YES;
}

+ (BOOL)validateManagedFileAtURL:(NSURL *)fileURL
						   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	NSError *localError = nil;
	NSString *path = nil;
	if (!MADPrivateValidateURL(fileURL, &path, &localError)) {
		if (error) *error = localError;
		return NO;
	}
	if (MADPrivatePathIsProtectedContainer(path)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache file location is not managed storage; it was not modified.", path, nil);
		return NO;
	}
#if defined(_WIN32)
	BOOL ok = MADWinValidateFile(path, &localError);
#else
	BOOL ok = MADPosixValidateFile(path, &localError);
#endif
	if (!ok) {
		if (error) *error = localError ?: MADPrivateError(MADPrivateStorageErrorIO,
			@"The MAD result cache file could not be validated as owner-private.", path, nil);
		return NO;
	}
	return YES;
}

+ (void)registerActiveDatabaseAtURL:(NSURL *)databaseURL {
	(void)[self registerActiveDatabaseAtURL: databaseURL error: NULL];
}

+ (BOOL)registerActiveDatabaseAtURL:(NSURL *)databaseURL
							  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (databaseURL == nil || !databaseURL.isFileURL) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The active SQLite database location is not a local file location.", nil, nil);
		return NO;
	}
	NSString *path = databaseURL.path;
	if (path.length == 0) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The active SQLite database location has no path.", nil, nil);
		return NO;
	}
	return MADPrivateRegisterActiveDatabase(path.stringByStandardizingPath, error);
}

+ (void)unregisterActiveDatabaseAtURL:(NSURL *)databaseURL {
	if (databaseURL == nil || !databaseURL.isFileURL) return;
	NSString *path = databaseURL.path;
	if (path.length == 0) return;
	MADPrivateUnregisterActiveDatabase(path.stringByStandardizingPath);
}

+ (nullable MADPrivateVerifiedReaderClaim *)acquireVerifiedReaderClaimAtURL:(NSURL *)databaseURL
																	 error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (databaseURL == nil || !databaseURL.isFileURL) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The verified result database location is not a local file location.", nil, nil);
		return nil;
	}
	NSString *path = databaseURL.path;
	if (path.length == 0) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The verified result database location has no path.", nil, nil);
		return nil;
	}
	NSString *standardized = path.stringByStandardizingPath;
	if (!MADPrivateAcquireReaderClaim(standardized, error)) return nil;
	MADPrivateVerifiedReaderClaim *claim = [[MADPrivateVerifiedReaderClaim alloc] initWithDatabaseURL: databaseURL];
	if (claim == nil) {
		MADPrivateReleaseReaderClaim(standardized);
		if (error) *error = MADPrivateError(MADPrivateStorageErrorIO,
			@"The verified reader claim could not be allocated.", path, nil);
		return nil;
	}
	return claim;
}

+ (BOOL)databaseIsActiveOrClaimedAtURL:(NSURL *)databaseURL {
	if (databaseURL == nil || !databaseURL.isFileURL) return NO;
	NSString *path = databaseURL.path;
	if (path.length == 0) return NO;
	return MADPrivatePathIsActiveDatabase(path.stringByStandardizingPath);
}

+ (BOOL)writePrivateFileAtURL:(NSURL *)fileURL
					  durable:(BOOL)durable
						error:(NSError * _Nullable __autoreleasing * _Nullable)error
					   writer:(MADPrivateStorageWriterBlock)writer {
	NSError *localError = nil;
	NSString *path = nil;
	if (writer == nil) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"No writer was supplied for the private result cache file.", nil, nil);
		return NO;
	}
	if (!MADPrivateValidateURL(fileURL, &path, &localError)) {
		if (error) *error = localError;
		return NO;
	}
	if (MADPrivatePathIsProtectedContainer(path)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache file location is not managed storage; it was not modified.", path, nil);
		return NO;
	}
#if defined(_WIN32)
	BOOL ok = MADWinWriteFileCustom(path, durable, &localError, writer);
#else
	BOOL ok = MADPosixWriteFileCustom(path, durable, &localError, writer);
#endif
	if (!ok) {
		if (error) *error = localError ?: MADPrivateError(MADPrivateStorageErrorIO,
			@"The MAD result cache file could not be written privately.", path, nil);
		return NO;
	}
	return YES;
}

+ (BOOL)writePrivateData:(NSData *)data
				   toURL:(NSURL *)fileURL
				   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	NSError *localError = nil;
	NSString *path = nil;
	if (data == nil) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"No data was supplied for the private result cache file.", nil, nil);
		return NO;
	}
	if (!MADPrivateValidateURL(fileURL, &path, &localError)) {
		if (error) *error = localError;
		return NO;
	}
	if (MADPrivatePathIsProtectedContainer(path)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache file location is not managed storage; it was not modified.", path, nil);
		return NO;
	}
#if defined(_WIN32)
	BOOL ok = MADWinWriteDataPrivate(data, path, &localError);
#else
	BOOL ok = MADPosixWriteDataPrivate(data, path, &localError);
#endif
	if (!ok) {
		if (error) *error = localError ?: MADPrivateError(MADPrivateStorageErrorIO,
			@"The MAD result cache file could not be written privately.", path, nil);
		return NO;
	}
	return YES;
}

+ (BOOL)copyPrivateFileAtURL:(NSURL *)sourceURL
					   toURL:(NSURL *)destinationURL
					   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	return [self copyPrivateFileAtURL: sourceURL toURL: destinationURL durable: NO error: error];
}

+ (BOOL)copyPrivateFileAtURL:(NSURL *)sourceURL
					   toURL:(NSURL *)destinationURL
					 durable:(BOOL)durable
					   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	NSError *localError = nil;
	NSString *sourcePath = nil;
	NSString *destinationPath = nil;
	if (!MADPrivateValidateURL(sourceURL, &sourcePath, &localError) ||
		!MADPrivateValidateURL(destinationURL, &destinationPath, &localError)) {
		if (error) *error = localError;
		return NO;
	}
	if (MADPrivatePathIsProtectedContainer(destinationPath)) {
		if (error) *error = MADPrivateError(MADPrivateStorageErrorInvalidPath,
			@"The MAD result cache file destination is not managed storage; it was not modified.", destinationPath, nil);
		return NO;
	}
#if defined(_WIN32)
	BOOL ok = MADWinCopyFilePrivate(sourcePath, destinationPath, durable, &localError);
#else
	BOOL ok = MADPosixCopyFilePrivate(sourcePath, destinationPath, durable, &localError);
#endif
	if (!ok) {
		if (error) *error = localError ?: MADPrivateError(MADPrivateStorageErrorIO,
			@"The MAD result cache file could not be copied privately.", destinationPath, nil);
		return NO;
	}
	return YES;
}

+ (BOOL)managedDirectoryIsPrivateAtURL:(NSURL *)directoryURL {
	NSString *path = nil;
	if (!MADPrivateValidateURL(directoryURL, &path, NULL)) return NO;
	if (MADPrivatePathIsProtectedContainer(path)) return NO;
#if defined(_WIN32)
	return MADWinDirectoryIsPrivate(path);
#else
	return MADPosixDirectoryIsPrivate(path);
#endif
}

+ (BOOL)managedFileIsPrivateAtURL:(NSURL *)fileURL {
	return [self validateManagedFileAtURL: fileURL error: NULL];
}

@end

@implementation MADPrivateVerifiedReaderClaim

- (instancetype)initWithDatabaseURL:(NSURL *)databaseURL {
	if (self = [super init]) {
		_databaseURL = [databaseURL copy];
	}
	return self;
}

- (void)releaseClaim {
	@synchronized (self) {
		if (_released) return;
		_released = YES;
	}
	NSString *path = _databaseURL.path;
	if (path.length > 0) MADPrivateReleaseReaderClaim(path.stringByStandardizingPath);
}

- (void)dealloc {
	[self releaseClaim];
}

@end
