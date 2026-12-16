//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

#import "MADCLIPublication.h"
#import "MADCLIGenerations.h"

#import <MAD/MADQLError.h>
#import <MAD/MADRefreshTelemetry.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>

#import <Foundation/NSData.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSPathUtilities.h>
#import <Foundation/NSString.h>
#import <Foundation/NSPropertyList.h>

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#include <io.h>
#include <process.h>
#include <windows.h>
#define MADCLICloseDescriptor _close
#else
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>
#define MADCLICloseDescriptor close
#endif

BOOL MADCLIPathIsSameFile(NSString *left, NSString *right) {
	if (left.length == 0 || right.length == 0) return NO;
#if defined(_WIN32)
	const char *leftUTF8 = left.UTF8String;
	const char *rightUTF8 = right.UTF8String;
	if (leftUTF8 == NULL || rightUTF8 == NULL) return NO;
	int leftLength = MultiByteToWideChar(CP_UTF8, 0, leftUTF8, -1, NULL, 0);
	int rightLength = MultiByteToWideChar(CP_UTF8, 0, rightUTF8, -1, NULL, 0);
	if (leftLength <= 0 || rightLength <= 0) return NO;
	wchar_t *leftWide = calloc((size_t)leftLength, sizeof(wchar_t));
	wchar_t *rightWide = calloc((size_t)rightLength, sizeof(wchar_t));
	if (leftWide == NULL || rightWide == NULL) { free(leftWide); free(rightWide); return NO; }
	MultiByteToWideChar(CP_UTF8, 0, leftUTF8, -1, leftWide, leftLength);
	MultiByteToWideChar(CP_UTF8, 0, rightUTF8, -1, rightWide, rightLength);
	// Open the target of a symbolic link: FILE_FLAG_OPEN_REPARSE_POINT would
	// identify the link itself, so a link to the document would look unrelated.
	HANDLE leftHandle = CreateFileW(leftWide, FILE_READ_ATTRIBUTES,
									FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
									NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
	HANDLE rightHandle = CreateFileW(rightWide, FILE_READ_ATTRIBUTES,
									 FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
									 NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
	free(leftWide); free(rightWide);
	if (leftHandle == INVALID_HANDLE_VALUE || rightHandle == INVALID_HANDLE_VALUE) {
		if (leftHandle != INVALID_HANDLE_VALUE) CloseHandle(leftHandle);
		if (rightHandle != INVALID_HANDLE_VALUE) CloseHandle(rightHandle);
		return NO;
	}
	BY_HANDLE_FILE_INFORMATION leftInfo = {0}, rightInfo = {0};
	BOOL same = GetFileInformationByHandle(leftHandle, &leftInfo) &&
				GetFileInformationByHandle(rightHandle, &rightInfo) &&
				leftInfo.dwVolumeSerialNumber == rightInfo.dwVolumeSerialNumber &&
				leftInfo.nFileIndexHigh == rightInfo.nFileIndexHigh &&
				leftInfo.nFileIndexLow == rightInfo.nFileIndexLow;
	CloseHandle(leftHandle);
	CloseHandle(rightHandle);
	return same;
#else
	struct stat leftStat;
	struct stat rightStat;
	if (stat(left.fileSystemRepresentation, &leftStat) != 0 ||
		stat(right.fileSystemRepresentation, &rightStat) != 0) {
		return NO;
	}
	return leftStat.st_dev == rightStat.st_dev && leftStat.st_ino == rightStat.st_ino;
#endif
}

static BOOL MADCLIDestinationPathComponentsAreValid(NSString *path, NSError **error) {
#if defined(_WIN32)
	static const char * const reservedNames[] = {
		"CON", "PRN", "AUX", "NUL",
		"COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9",
		"LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9",
	};
#endif
	NSArray<NSString *> *components = path.pathComponents;
	for (NSString *component in components) {
		if (component.length == 0 || [component isEqualToString: @"/"]) continue;
#if defined(_WIN32)
		if (component.length == 2 && [component characterAtIndex: 1] == ':') continue;
		if (component.length == 3 && [component characterAtIndex: 1] == ':' &&
			([component characterAtIndex: 2] == '/' || [component characterAtIndex: 2] == '\\')) continue;
		if (component.length > 255) {
			if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
				[NSString stringWithFormat: @"The destination path component '%@' is too long.", component],
				@"output", nil, nil);
			return NO;
		}
		if ([component hasSuffix: @" "] || [component hasSuffix: @"."]) {
			if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
				[NSString stringWithFormat: @"The destination path component '%@' cannot be created on Windows.", component],
				@"output", nil, nil);
			return NO;
		}
		for (NSUInteger index = 0; index < component.length; index++) {
			unichar character = [component characterAtIndex: index];
			if (character < 32 || character == '<' || character == '>' || character == ':' ||
				character == '"' || character == '|' || character == '?' || character == '*') {
				if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
					[NSString stringWithFormat: @"The destination path component '%@' contains a character Windows does not allow.", component],
					@"output", nil, nil);
				return NO;
			}
		}
		NSString *stem = component;
		NSRange dot = [stem rangeOfString: @"."];
		if (dot.location != NSNotFound) stem = [stem substringToIndex: dot.location];
		const char *stemC = stem.uppercaseString.UTF8String ?: "";
		for (size_t i = 0; i < sizeof(reservedNames) / sizeof(reservedNames[0]); i++) {
			if (strcmp(stemC, reservedNames[i]) == 0) {
				if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
					[NSString stringWithFormat: @"The destination path component '%@' is a reserved Windows device name.", component],
					@"output", nil, nil);
				return NO;
			}
		}
#else
		if ([component lengthOfBytesUsingEncoding: NSUTF8StringEncoding] > NAME_MAX) {
			if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
				[NSString stringWithFormat: @"The destination path component '%@' is too long.", component],
				@"output", nil, nil);
			return NO;
		}
#endif
	}
#if !defined(_WIN32)
	const char *fs = path.fileSystemRepresentation;
	if (fs == NULL || strlen(fs) >= PATH_MAX) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
			@"The destination path is too long.", @"output", nil, nil);
		return NO;
	}
#endif
	return YES;
}

BOOL MADCLIPreflightExportDestination(NSURL *outURL, NSURL *documentURL, NSError **error) {
	if (outURL == nil) return YES;
	NSString *outPath = outURL.path.stringByStandardizingPath;
	NSString *documentPath = documentURL.path.stringByStandardizingPath;
	if (outPath.length == 0) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_USAGE",
										   @"export needs a destination path.", @"output", nil, nil);
		return NO;
	}
	// A directory is a knowable failure, and on Windows the underlying atomic
	// write would replace an empty one with a regular file instead of failing.
	BOOL isDirectory = NO;
	if ([[NSFileManager defaultManager] fileExistsAtPath: outPath isDirectory: &isDirectory] && isDirectory) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
										   @"export needs a file path; the destination is a directory.",
										   @"output", nil, nil);
		return NO;
	}
	if (documentPath.length > 0 && [outPath isEqualToString: documentPath]) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_USAGE",
										   @"export refuses to overwrite its input document.", @"output", nil, nil);
		return NO;
	}
	if (documentPath.length > 0 && MADCLIPathIsSameFile(outPath, documentPath)) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_USAGE",
										   @"export refuses a destination that is a hard link to its input document.",
										   @"output", nil, nil);
		return NO;
	}
	if (!MADCLIDestinationPathComponentsAreValid(outPath, error)) return NO;
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSDictionary *destinationAttributes = [fileManager attributesOfItemAtPath: outPath error: NULL];
	if (destinationAttributes != nil) {
		if ([destinationAttributes[NSFileImmutable] boolValue]
#if defined(_WIN32)
			|| ![fileManager isWritableFileAtPath: outPath]
#endif
			) {
			if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
				[NSString stringWithFormat: @"The destination '%@' cannot be replaced.", outPath],
				@"output", nil, nil);
			return NO;
		}
	}
	// Check that the nearest existing ancestor is a writable directory without
	// creating anything: a later validation or refresh refusal must not leave new
	// directories behind.  The caller creates the destination directory only when
	// the export is ready to write.
	NSString *directory = outPath.stringByDeletingLastPathComponent;
	if (directory.length == 0) directory = @"/";
	NSString *ancestor = directory;
	BOOL ancestorIsDirectory = NO;
	while (ancestor.length > 0 && ![fileManager fileExistsAtPath: ancestor]) {
		NSString *parent = ancestor.stringByDeletingLastPathComponent;
		if (parent.length == 0 || [parent isEqualToString: ancestor]) break;
		ancestor = parent;
	}
	if (ancestor.length == 0 ||
		![fileManager fileExistsAtPath: ancestor isDirectory: &ancestorIsDirectory] ||
		!ancestorIsDirectory) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
										   [NSString stringWithFormat: @"The destination directory '%@' cannot be created.",
											directory], @"output", nil, nil);
		return NO;
	}
	NSURL *probe = [[NSURL fileURLWithPath: ancestor isDirectory: YES] URLByAppendingPathComponent:
					 [NSString stringWithFormat: @".mad-export-probe-%@", NSUUID.UUID.UUIDString]];
	NSError *probeError = nil;
	if (![[NSData data] writeToURL: probe options: NSDataWritingAtomic error: &probeError]) {
		if (error) *error = probeError;
		return NO;
	}
	[fileManager removeItemAtURL: probe error: NULL];
	return YES;
}

@protocol MADCLIPublicationFileURLProvider <NSObject>
- (NSURL *)fileURL;
@end

NSString * const MADCLIPublicationCommittedGenerationErrorKey = @"MADCLIPublicationCommittedGeneration";
NSString * const MADCLIPublicationPreviousGenerationErrorKey = @"MADCLIPublicationPreviousGeneration";
NSString * const MADCLIPublicationRollbackFailedErrorKey = @"MADCLIPublicationRollbackFailed";

static int MADCLIOpenPublicationLock(NSString *cacheDirectory) {
	NSString *lockPath = [cacheDirectory stringByAppendingPathComponent: @".publication.lock"];
#if defined(_WIN32)
	const char *utf8 = lockPath.UTF8String;
	if (utf8 == NULL) return -1;
	int length = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (length <= 0) return -1;
	wchar_t *wide = calloc((size_t)length, sizeof(wchar_t));
	if (wide == NULL) return -1;
	MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, length);
	int descriptor = _wopen(wide, _O_CREAT | _O_RDWR | _O_BINARY, _S_IREAD | _S_IWRITE);
	free(wide);
	return descriptor;
#else
	return open(lockPath.fileSystemRepresentation, O_CREAT | O_RDWR, 0600);
#endif
}

static BOOL MADCLILockPublication(int descriptor) {
#if defined(_WIN32)
	HANDLE handle = (HANDLE)_get_osfhandle(descriptor);
	if (handle == INVALID_HANDLE_VALUE) return NO;
	OVERLAPPED overlapped = {0};
	return LockFileEx(handle, LOCKFILE_EXCLUSIVE_LOCK, 0, 1, 0, &overlapped) != 0;
#else
	return flock(descriptor, LOCK_EX) == 0;
#endif
}

static void MADCLIUnlockPublication(int descriptor) {
#if defined(_WIN32)
	HANDLE handle = (HANDLE)_get_osfhandle(descriptor);
	if (handle == INVALID_HANDLE_VALUE) return;
	OVERLAPPED overlapped = {0};
	UnlockFileEx(handle, 0, 1, 0, &overlapped);
#else
	flock(descriptor, LOCK_UN);
#endif
}

static NSError *MADCLIPublicationError(NSString *message,
									   NSString *committedGeneration,
									   NSString *previousGeneration,
									   NSError *underlying,
									   BOOL rollbackFailed) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = message;
	userInfo[MADQLDiagnosticCodeErrorKey] = @"E_GENERATION";
	userInfo[MADQLPhaseErrorKey] = @"refresh";
	if (underlying != nil) userInfo[NSUnderlyingErrorKey] = underlying;
	if (committedGeneration.length > 0) {
		userInfo[MADCLIPublicationCommittedGenerationErrorKey] = committedGeneration;
	}
	if (previousGeneration.length > 0) {
		userInfo[MADCLIPublicationPreviousGenerationErrorKey] = previousGeneration;
	}
	if (rollbackFailed) userInfo[MADCLIPublicationRollbackFailedErrorKey] = @YES;
	return [NSError errorWithDomain: MADQLErrorDomain code: MADQLErrorOutput userInfo: userInfo];
}

static BOOL MADCLIRestoreData(NSURL *url, NSData *data, BOOL existed, NSError **error) {
	if (existed) {
		if (data == nil) {
			if (error) *error = [NSError errorWithDomain: NSPOSIXErrorDomain code: EIO userInfo: @{
				NSLocalizedDescriptionKey: @"The previous publication snapshot could not be read." }];
			return NO;
		}
		return [data writeToURL: url options: NSDataWritingAtomic error: error];
	}
	if (![[NSFileManager defaultManager] removeItemAtURL: url error: error] &&
		[[NSFileManager defaultManager] fileExistsAtPath: url.path]) {
		return NO;
	}
	if (error) *error = nil;
	return YES;
}

static BOOL MADCLIStableUnchanged(NSURL *stableURL, NSData *snapshot, BOOL existed) {
	BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath: stableURL.path];
	if (existed != exists) return NO;
	if (!existed) return YES;
	NSData *current = [NSData dataWithContentsOfURL: stableURL options: 0 error: NULL];
	return current != nil && [current isEqualToData: snapshot];
}

static BOOL MADCLIStableReferencesGeneration(NSURL *stableURL, NSString *generation) {
	if (generation.length == 0) return NO;
	NSDictionary *map = MADCLIColumnMapAtURL(stableURL);
	NSString *row = map[@"urlFastCache"];
	return [row isKindOfClass: [NSString class]] && [row isEqualToString:
		[generation stringByAppendingPathExtension: @"maddb"]];
}

static void MADCLIRemoveGenerationFiles(NSURL *cacheDirectory, NSArray<NSString *> *generations) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	for (NSString *generation in generations) {
		if (generation.length == 0) continue;
		[fileManager removeItemAtURL: [cacheDirectory URLByAppendingPathComponent:
			[generation stringByAppendingPathExtension: @"maddb"]] error: NULL];
		[fileManager removeItemAtURL: [cacheDirectory URLByAppendingPathComponent:
			[generation stringByAppendingPathExtension: @"mdcache"]] error: NULL];
		[fileManager removeItemAtURL: [cacheDirectory URLByAppendingPathComponent:
			[generation stringByAppendingString: @".telemetry.json"]] error: NULL];
		for (NSString *suffix in @[@".maddb-journal", @".maddb-wal", @".maddb-shm"]) {
			[fileManager removeItemAtURL: [cacheDirectory URLByAppendingPathComponent:
				[generation stringByAppendingString: suffix]] error: NULL];
		}
	}
}

static BOOL MADCLIProtectedContainsGenerationToken(NSSet<NSString *> *protected, NSString *token) {
	if (token.length == 0) return NO;
	return [protected containsObject: [token stringByAppendingPathExtension: @"maddb"]] ||
		[protected containsObject: [token stringByAppendingPathExtension: @"mdcache"]] ||
		[protected containsObject: [token stringByAppendingString: @".telemetry.json"]];
}

/// Adds the files a manifest names (root and nodes) to the protected set.
static void MADCLIProtectManifestFiles(NSDictionary *manifest, NSMutableSet<NSString *> *protected) {
	if (![manifest isKindOfClass: [NSDictionary class]]) return;
	void (^addEntry)(NSDictionary *) = ^(NSDictionary *entry) {
		if (![entry isKindOfClass: [NSDictionary class]]) return;
		NSString *generation = [entry[@"generation"] isKindOfClass: [NSString class]] ? entry[@"generation"] : nil;
		if (generation.length > 0 && [generation rangeOfString: @"/"].location == NSNotFound) {
			[protected addObject: [generation stringByAppendingPathExtension: @"maddb"]];
			[protected addObject: [generation stringByAppendingPathExtension: @"mdcache"]];
			[protected addObject: [generation stringByAppendingString: @".telemetry.json"]];
		}
		for (NSString *key in @[@"rowFile", @"columnMapFile"]) {
			NSString *name = [entry[key] isKindOfClass: [NSString class]] ? entry[key] : nil;
			if (name.length > 0 && [name rangeOfString: @"/"].location == NSNotFound) {
				[protected addObject: name];
			}
		}
	};
	addEntry(manifest);
	NSDictionary *nodes = manifest[@"nodes"];
	if ([nodes isKindOfClass: [NSDictionary class]]) {
		for (NSString *key in nodes) addEntry(nodes[key]);
	}
}

/// Names referenced by the previous stable map or receipt, which a rollback
/// must never remove even when a promoted generation reused the same token.
static NSSet<NSString *> *MADCLIProtectedPublicationNames(NSURL *stableURL,
														 NSData *stableSnapshot,
														 BOOL hadStable,
														 NSData *manifestSnapshot) {
	NSMutableSet<NSString *> *protected = [NSMutableSet set];
	NSString *stableName = stableURL.lastPathComponent;
	if (stableName.length > 0) [protected addObject: stableName];
	if (manifestSnapshot.length > 0) {
		id previous = [NSJSONSerialization JSONObjectWithData: manifestSnapshot options: 0 error: NULL];
		if ([previous isKindOfClass: [NSDictionary class]]) {
			MADCLIProtectManifestFiles(previous, protected);
		}
	}
	if (hadStable && stableSnapshot.length > 0) {
		id map = [NSPropertyListSerialization propertyListWithData: stableSnapshot
														   options: NSPropertyListImmutable
															format: NULL
															 error: NULL];
		if ([map isKindOfClass: [NSDictionary class]]) {
			NSString *row = map[@"urlFastCache"];
			if ([row isKindOfClass: [NSString class]] && row.length > 0 &&
				[row rangeOfString: @"/"].location == NSNotFound) {
				[protected addObject: row];
			}
		}
	}
	return protected;
}

static void MADCLIRemoveAttemptedGenerationFiles(NSURL *cacheDirectory,
												  NSArray<NSString *> *attemptedGenerations,
												  NSSet<NSString *> *protectedNames) {
	NSMutableArray<NSString *> *removable = [NSMutableArray array];
	for (NSString *generation in attemptedGenerations) {
		if (generation.length == 0) continue;
		if (MADCLIProtectedContainsGenerationToken(protectedNames, generation)) continue;
		[removable addObject: generation];
	}
	MADCLIRemoveGenerationFiles(cacheDirectory, removable);
}

static BOOL MADCLIPinProcessAlive(long pid) {
	if (pid <= 0) return NO;
#if defined(_WIN32)
	HANDLE handle = OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, (DWORD)pid);
	if (handle == NULL) return GetLastError() == ERROR_ACCESS_DENIED;
	DWORD code = 0;
	BOOL ok = GetExitCodeProcess(handle, &code);
	CloseHandle(handle);
	return ok && code == STILL_ACTIVE;
#else
	if (kill((pid_t)pid, 0) == 0) return YES;
	return errno == EPERM;
#endif
}

static BOOL MADCLIGenerationTokenIsUUID(NSString *token) {
	if (token.length != 36) return NO;
	for (NSUInteger index = 0; index < token.length; index++) {
		unichar c = [token characterAtIndex: index];
		if (index == 8 || index == 13 || index == 18 || index == 23) {
			if (c != '-') return NO;
		} else if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'))) {
			return NO;
		}
	}
	return YES;
}

/// Drops cache generations that no publication references any longer.  The new
/// receipt and the immediately previous receipt are kept as a one-publication
/// grace for an in-flight reader; a generation older than both is unreachable
/// from every receipt and its pin is required to fail closed, so its row file,
/// retained map and telemetry sidecar are removed.  The stable map and its row
/// file are always kept.  Failures are cleanup-only and never change the
/// publication outcome.
static void MADCLIProtectStableSnapshotRow(NSData *stableSnapshot, NSMutableSet<NSString *> *protected) {
	if (stableSnapshot.length == 0) return;
	id map = [NSPropertyListSerialization propertyListWithData: stableSnapshot
													   options: NSPropertyListImmutable
														format: NULL
														 error: NULL];
	if (![map isKindOfClass: [NSDictionary class]]) return;
	NSString *row = map[@"urlFastCache"];
	if ([row isKindOfClass: [NSString class]] && row.length > 0 &&
		[row rangeOfString: @"/"].location == NSNotFound) {
		[protected addObject: row];
	}
}

static void MADCLIPruneUnreferencedGenerationFiles(NSURL *cacheDirectory,
												   NSData *previousManifestData,
												   NSDictionary *currentManifest,
												   NSURL *stableURL,
												   NSData *previousStableSnapshot) {
	NSMutableSet<NSString *> *protected = [NSMutableSet set];
	NSString *stableName = stableURL.lastPathComponent;
	if (stableName.length > 0) [protected addObject: stableName];
	NSDictionary *stableMap = MADCLIColumnMapAtURL(stableURL);
	NSString *stableRow = [stableMap[@"urlFastCache"] isKindOfClass: [NSString class]]
		? stableMap[@"urlFastCache"] : nil;
	if (stableRow.length > 0 && [stableRow rangeOfString: @"/"].location == NSNotFound) {
		[protected addObject: stableRow];
	}
	// Keep the row file the previous stable map referenced as the previous
	// generation for one publication: an AppKit reader may still hold that
	// reviewed result while a CLI publisher replaces the stable map.
	MADCLIProtectStableSnapshotRow(previousStableSnapshot, protected);
	MADCLIProtectManifestFiles(currentManifest, protected);
	for (NSString *pin in [MADRefreshProtectedGenerationIdentifiers() allObjects]) {
		if (pin.length == 0 || [pin rangeOfString: @"/"].location != NSNotFound) continue;
		[protected addObject: [pin stringByAppendingPathExtension: @"maddb"]];
		[protected addObject: [pin stringByAppendingPathExtension: @"mdcache"]];
		[protected addObject: [pin stringByAppendingString: @".telemetry.json"]];
	}
	if (previousManifestData.length > 0) {
		id previous = [NSJSONSerialization JSONObjectWithData: previousManifestData options: 0 error: NULL];
		if (![previous isKindOfClass: [NSDictionary class]]) return;
		MADCLIProtectManifestFiles(previous, protected);
	}
	NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath: cacheDirectory.path
																							 error: NULL];
	NSFileManager *fileManager = [NSFileManager defaultManager];
	static NSString * const pinPrefix = @".mad-serve-pin-";
	// Read every live serve pin before deleting anything: directory enumeration
	// order is unspecified, so a generation file can precede the marker that
	// protects it.
	for (NSString *name in names) {
		if (![name hasPrefix: pinPrefix]) continue;
		NSString *rest = [name substringFromIndex: pinPrefix.length];
		if (rest.length <= 37) continue;
		NSString *token = [rest substringToIndex: 36];
		NSString *ownerText = [rest substringFromIndex: 37];
		NSString *ownerPID = ownerText;
		BOOL validSuffix = YES;
		NSRange dash = [ownerText rangeOfString: @"-"];
		if (dash.location != NSNotFound) {
			ownerPID = [ownerText substringToIndex: dash.location];
			NSString *ownerSuffix = [ownerText substringFromIndex: dash.location + 1];
			validSuffix = MADCLIGenerationTokenIsUUID(ownerSuffix);
		}
		BOOL digits = [rest characterAtIndex: 36] == '-' && ownerPID.length > 0 && validSuffix;
		for (NSUInteger k = 0; digits && k < ownerPID.length; k++) {
			unichar c = [ownerPID characterAtIndex: k];
			if (c < '0' || c > '9') digits = NO;
		}
		if (!digits || !MADCLIGenerationTokenIsUUID(token)) continue;
		long pid = strtol(ownerPID.UTF8String ?: "", NULL, 10);
		NSString *pinPath = [cacheDirectory.path stringByAppendingPathComponent: name];
		if (!MADCLIPinProcessAlive(pid)) {
			[fileManager removeItemAtPath: pinPath error: NULL];
		} else {
			[protected addObject: [token stringByAppendingPathExtension: @"maddb"]];
			[protected addObject: [token stringByAppendingPathExtension: @"mdcache"]];
			[protected addObject: [token stringByAppendingString: @".telemetry.json"]];
		}
	}
	for (NSString *name in names) {
		if ([name hasPrefix: pinPrefix]) continue;
		if ([protected containsObject: name]) continue;
		NSString *token = nil;
		BOOL auxiliary = NO;
		if ([name hasSuffix: @".telemetry.json"]) {
			token = [name substringToIndex: name.length - @".telemetry.json".length];
		} else {
			for (NSString *suffix in @[@".maddb-journal", @".maddb-wal", @".maddb-shm"]) {
				if ([name hasSuffix: suffix]) {
					token = [name substringToIndex: name.length - suffix.length];
					auxiliary = YES;
					break;
				}
			}
			if (token == nil) {
				if ([[name pathExtension] isEqualToString: @"maddb"] ||
					[[name pathExtension] isEqualToString: @"mdcache"]) {
					token = name.stringByDeletingPathExtension;
				}
			}
		}
		const char *bytes = token.length > 0 ? token.UTF8String : NULL;
		if (bytes == NULL) continue;
		BOOL digits = token.length > 0 && token.length <= 32;
		BOOL uuid = token.length == 36;
		for (NSUInteger k = 0; bytes[k] != '\0'; k++) {
			char c = bytes[k];
			if (c < '0' || c > '9') digits = NO;
			if (k >= 36) { uuid = NO; continue; }
			if (k == 8 || k == 13 || k == 18 || k == 23) {
				if (c != '-') uuid = NO;
			} else if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F'))) {
				uuid = NO;
			}
		}
		if (!digits && !uuid) continue;
		if (auxiliary && MADCLIProtectedContainsGenerationToken(protected, token)) continue;
		NSString *path = [cacheDirectory.path stringByAppendingPathComponent: name];
		BOOL directory = NO;
		if ([fileManager fileExistsAtPath: path isDirectory: &directory] && directory) continue;
		[fileManager removeItemAtURL: [cacheDirectory URLByAppendingPathComponent: name] error: NULL];
	}
}

static NSMutableArray<NSString *> *MADCLISessionCleanupPaths;
static NSObject *MADCLISessionLock;

/// Process-exit cleanup for session caches.  A session result is a purgeable
/// preview, not recoverable work: a crash may leave the directory in the
/// system temporary directory, and the next ordinary exit or the platform's
/// temporary-directory policy reclaims it.
static void MADCLICleanupSessionCaches(void) {
	@synchronized (MADCLISessionLock) {
		for (NSString *path in MADCLISessionCleanupPaths) {
			[[NSFileManager defaultManager] removeItemAtPath: path error: NULL];
		}
		[MADCLISessionCleanupPaths removeAllObjects];
	}
}

static void MADCLIRegisterSessionCache(NSString *path) {
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		MADCLISessionCleanupPaths = [NSMutableArray array];
		MADCLISessionLock = [[NSObject alloc] init];
		atexit(MADCLICleanupSessionCaches);
	});
	@synchronized (MADCLISessionLock) {
		[MADCLISessionCleanupPaths addObject: path];
	}
}

NSURL *MADCLICreateSessionCache(id<MADDocumentDataProtocol> document, NSError **error) {
	if (![document conformsToProtocol: @protocol(MADDocumentSessionCacheConfiguration)]) {
		if (error) *error = [NSError errorWithDomain: MADQLErrorDomain code: MADQLErrorUnsupported userInfo: @{
			NSLocalizedDescriptionKey: @"This document type cannot keep a session-only result.",
			MADQLDiagnosticCodeErrorKey: @"E_UNSUPPORTED" }];
		return nil;
	}
	NSString *name = [NSString stringWithFormat: @"mad-session-%@", NSUUID.UUID.UUIDString];
	NSURL *directory = [NSURL fileURLWithPath: [NSTemporaryDirectory() stringByAppendingPathComponent: name]
								  isDirectory: YES];
	if (![[NSFileManager defaultManager] createDirectoryAtURL: directory
								 withIntermediateDirectories: YES
												  attributes: @{ NSFilePosixPermissions: @(0700) }
													   error: error]) {
		return nil;
	}
	[(id <MADDocumentSessionCacheConfiguration>)document setSessionCacheDirectory: directory];
	MADCLIRegisterSessionCache(directory.path);
	return directory;
}

BOOL MADCLIRemoveSessionCache(NSURL *directory) {
	if (directory == nil) return YES;
	NSFileManager *fileManager = [NSFileManager defaultManager];
	[fileManager removeItemAtURL: directory error: NULL];
	BOOL removed = ![[NSFileManager defaultManager] fileExistsAtPath: directory.path];
	if (removed) {
		@synchronized (MADCLISessionLock) {
			[MADCLISessionCleanupPaths removeObject: directory.path];
		}
	}
	return removed;
}

/// Stages a result that was computed in a session cache into the shared cache
/// under its generation name.  The row database is checkpointed and both files
/// are copied before the receipt transaction starts; the receipt names the
/// cached copy, never the soon-to-be-removed session directory.
static BOOL MADCLIStageExistingResultFiles(MADDataResult *result,
										   NSURL *cacheDirectory,
										   NSError **error) {
	if (result == nil || result.identifier.length == 0) return YES;
	NSURL *sourceRow = result.rowDatabaseURL;
	NSURL *sourceMap = result.columnMapURL;
	if (sourceRow == nil || sourceMap == nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
										   @"The session result has no row database or column map.",
										   @"refresh", nil, nil);
		return NO;
	}
	[MADDatabaseSqlite3 checkpointStoreAtURL: sourceRow];
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *destinationRow = [cacheDirectory URLByAppendingPathComponent:
		[result.identifier stringByAppendingPathExtension: @"maddb"]];
	NSURL *destinationMap = [cacheDirectory URLByAppendingPathComponent:
		[result.identifier stringByAppendingPathExtension: @"mdcache"]];
	if (![sourceRow.path isEqualToString: destinationRow.path] &&
		![fileManager fileExistsAtPath: destinationRow.path]) {
		if (![fileManager copyItemAtURL: sourceRow toURL: destinationRow error: error]) return NO;
	}
	if (![sourceMap.path isEqualToString: destinationMap.path] &&
		![fileManager fileExistsAtPath: destinationMap.path]) {
		if (![fileManager copyItemAtURL: sourceMap toURL: destinationMap error: error]) return NO;
	}
	NSString *sidecarName = [result.identifier stringByAppendingString: @".telemetry.json"];
	NSURL *sourceSidecar = [sourceMap.URLByDeletingLastPathComponent URLByAppendingPathComponent: sidecarName];
	NSURL *destinationSidecar = [cacheDirectory URLByAppendingPathComponent: sidecarName];
	if ([fileManager fileExistsAtPath: sourceSidecar.path] &&
		![fileManager fileExistsAtPath: destinationSidecar.path]) {
		if (![fileManager copyItemAtURL: sourceSidecar toURL: destinationSidecar error: error]) return NO;
	}
	if (![fileManager fileExistsAtPath: destinationRow.path] ||
		![fileManager fileExistsAtPath: destinationMap.path]) {
		return NO;
	}
	// The receipt is the commit point and is flushed before publication reports
	// success; the copied row, map and sidecar must be durable before it.
	if (!MADCLISyncPublicationPath(destinationRow.path, NO) ||
		!MADCLISyncPublicationPath(destinationMap.path, NO)) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
										   @"The staged publication files could not be flushed.",
										   @"refresh", nil, nil);
		return NO;
	}
	if ([fileManager fileExistsAtPath: destinationSidecar.path] &&
		!MADCLISyncPublicationPath(destinationSidecar.path, NO)) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
										   @"The staged publication telemetry could not be flushed.",
										   @"refresh", nil, nil);
		return NO;
	}
	if (!MADCLISyncPublicationParentDirectory(destinationRow.path)) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
										   @"The staged publication directory could not be flushed.",
										   @"refresh", nil, nil);
		return NO;
	}
	return YES;
}

/// Makes the promoted generation the stable column map a reopened or legacy
/// reader loads.  The map is the commit point of the refresh publication, so
/// promotion writes the same map atomically before the receipt is committed.
static BOOL MADCLIWriteStableMapForPromotedGeneration(MADDataResult *root,
													  NSURL *cacheDirectory,
													  NSURL *stableURL,
													  NSError **error) {
	if (root == nil || root.identifier.length == 0 || stableURL == nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
										   @"The promoted generation has no stable column map.",
										   @"refresh", nil, nil);
		return NO;
	}
	NSString *generation = root.identifier;
	NSURL *stagedMap = [cacheDirectory URLByAppendingPathComponent:
		[generation stringByAppendingPathExtension: @"mdcache"]];
	NSString *expectedRow = [generation stringByAppendingPathExtension: @"maddb"];
	NSDictionary *map = MADCLIColumnMapAtURL(stagedMap);
	NSString *mappedRow = map[@"urlFastCache"];
	if (![map isKindOfClass: [NSDictionary class]] ||
		![mappedRow isKindOfClass: [NSString class]] || ![mappedRow isEqualToString: expectedRow]) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
										   @"The promoted generation's column map is missing or inconsistent.",
										   @"refresh", nil, nil);
		return NO;
	}
	NSData *data = [NSData dataWithContentsOfURL: stagedMap options: 0 error: error];
	if (data == nil) return NO;
	if (![data writeToURL: stableURL options: NSDataWritingAtomic error: error]) return NO;
	if (!MADCLISyncPublicationPath(stableURL.path, NO)) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
										   @"The promoted generation's stable map could not be flushed.",
										   @"refresh", nil, nil);
		return NO;
	}
	if (!MADCLISyncPublicationParentDirectory(stableURL.path)) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
										   @"The promoted generation's stable map directory could not be flushed.",
										   @"refresh", nil, nil);
		return NO;
	}
	return YES;
}

BOOL MADCLIPublishExistingResultWithReceipt(id<MADDocumentDataProtocol> document,
											NSString *definitionFingerprint,
											NSError **error) {
	if (document == nil) {
		if (error) *error = MADCLIPublicationError(@"The publication has no document.", nil, nil, nil, NO);
		return NO;
	}
	if (!MADCLIDocumentSupportsGenerationReceipts(document)) {
		if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
										   @"This document cannot retain a generation receipt.", @"refresh", nil, nil);
		return NO;
	}
	if ([document conformsToProtocol: @protocol(MADDocumentSessionCacheConfiguration)] &&
		[(id <MADDocumentSessionCacheConfiguration>)document sessionCacheDirectory] != nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorInternal, @"E_INTERNAL",
										   @"Promotion was asked to publish with a session cache installed.",
										   @"refresh", nil, nil);
		return NO;
	}
	MADDataResult *root = document.currentResult;
	if (root == nil || root.identifier.length == 0) {
		if (error) *error = MADCLIPublicationError(@"The session result has no generation to promote.", nil, nil, nil, NO);
		return NO;
	}
	NSURL *stableURL = document.urlDataTableCache;
	if (stableURL == nil) {
		if (error) *error = MADCLIPublicationError(@"The document has no cache location.", nil, nil, nil, NO);
		return NO;
	}
	NSURL *cacheDirectory = [stableURL URLByDeletingLastPathComponent];
	NSURL *manifestURL = [cacheDirectory URLByAppendingPathComponent: @"generation.json"];
	if (![[NSFileManager defaultManager] createDirectoryAtURL: cacheDirectory
								  withIntermediateDirectories: YES
												   attributes: @{ NSFilePosixPermissions: @(0700) }
														error: error]) {
		return NO;
	}
	int lockDescriptor = MADCLIOpenPublicationLock(cacheDirectory.path);
	if (lockDescriptor < 0 || !MADCLILockPublication(lockDescriptor)) {
		if (lockDescriptor >= 0) MADCLICloseDescriptor(lockDescriptor);
		if (error) *error = MADCLIPublicationError(@"The document publication lock could not be acquired.", nil, nil, nil, NO);
		return NO;
	}
	NSFileManager *fileManager = [NSFileManager defaultManager];
	BOOL hadStable = [fileManager fileExistsAtPath: stableURL.path];
	BOOL hadManifest = [fileManager fileExistsAtPath: manifestURL.path];
	NSURL *markerURL = [cacheDirectory URLByAppendingPathComponent: @"publication-format.json"];
	BOOL hadMarker = [fileManager fileExistsAtPath: markerURL.path];
	NSData *stableSnapshot = hadStable ? [NSData dataWithContentsOfURL: stableURL options: 0 error: NULL] : nil;
	NSData *manifestSnapshot = hadManifest ? [NSData dataWithContentsOfURL: manifestURL options: 0 error: NULL] : nil;
	NSData *markerSnapshot = hadMarker ? [NSData dataWithContentsOfURL: markerURL options: 0 error: NULL] : nil;
	if ((hadStable && stableSnapshot == nil) || (hadManifest && manifestSnapshot == nil) ||
		(hadMarker && markerSnapshot == nil)) {
		MADCLIUnlockPublication(lockDescriptor);
		MADCLICloseDescriptor(lockDescriptor);
		if (error) *error = MADCLIPublicationError(@"The previous publication could not be snapshotted; nothing was promoted.",
												   nil, nil, nil, NO);
		return NO;
	}
	NSMutableArray<NSString *> *attemptedGenerations = [NSMutableArray array];
	[attemptedGenerations addObject: root.identifier];
	for (NSNumber *identifier in document.nodeResults) {
		MADDataResult *node = document.nodeResults[identifier];
		if (node.identifier.length > 0) [attemptedGenerations addObject: node.identifier];
	}
	NSString *previousGeneration = document.currentResult.identifier;
	if (manifestSnapshot.length > 0) {
		id previous = [NSJSONSerialization JSONObjectWithData: manifestSnapshot options: 0 error: NULL];
		if ([previous isKindOfClass: [NSDictionary class]] &&
			[previous[@"generation"] isKindOfClass: [NSString class]]) {
			previousGeneration = previous[@"generation"];
		}
	}
	NSString *fingerprint = definitionFingerprint;
	if (fingerprint == nil) {
		NSURL *definitionURL = [document respondsToSelector: @selector(fileURL)]
			? [(id<MADCLIPublicationFileURLProvider>)document fileURL] : nil;
		fingerprint = MADCLIDocumentFingerprint(definitionURL, error);
	}
	if (fingerprint == nil) {
		MADCLIUnlockPublication(lockDescriptor);
		MADCLICloseDescriptor(lockDescriptor);
		return NO;
	}
	BOOL retainedModern = MADCLICacheHasRetainedModernGeneration(document);
	NSString *previousFormat = (hadManifest || retainedModern) ? @"modern" : (hadStable ? @"legacy" : @"none");
	// Mark the transition before any promoted file enters the shared cache, so an
	// interrupted promotion leaves a prior legacy publication readable through the
	// pending marker's unchanged stable digest, and a prior modern one through its
	// existing receipt.
	NSError *markerError = nil;
	if (!MADCLIWritePublicationFormatMarker(document, @"pending", previousFormat,
											hadStable ? MADCLIFileSHA256(stableURL) : nil, &markerError)) {
		NSError *markerRestoreError = nil;
		BOOL markerRestored = MADCLIRestoreData(markerURL, markerSnapshot, hadMarker, &markerRestoreError);
		MADCLIUnlockPublication(lockDescriptor);
		MADCLICloseDescriptor(lockDescriptor);
		if (error) *error = MADCLIPublicationError(markerRestored
			? @"The publication-format marker could not be written; nothing was promoted."
			: @"The publication-format marker could not be written and the previous marker could not be restored; nothing was promoted.",
			nil, previousGeneration, markerError ?: markerRestoreError, !markerRestored);
		return NO;
	}
	// The session result's rows live in the session cache.  Copy them under the
	// generation names the receipt will validate.  Any failure here restores the
	// marker snapshot and leaves the previous publication untouched.
	NSError *stageError = nil;
	BOOL staged = MADCLIStageExistingResultFiles(root, cacheDirectory, &stageError);
	for (NSNumber *identifier in document.nodeResults) {
		if (!staged) break;
		staged = MADCLIStageExistingResultFiles(document.nodeResults[identifier], cacheDirectory, &stageError);
	}
	if (!staged) {
		MADCLIRemoveAttemptedGenerationFiles(cacheDirectory, attemptedGenerations, MADCLIProtectedPublicationNames(stableURL, stableSnapshot, hadStable, manifestSnapshot));
		NSError *markerRestoreError = nil;
		BOOL markerRestored = MADCLIRestoreData(markerURL, markerSnapshot, hadMarker, &markerRestoreError);
		MADCLIUnlockPublication(lockDescriptor);
		MADCLICloseDescriptor(lockDescriptor);
		if (error) *error = MADCLIPublicationError(markerRestored
			? @"The session result could not be staged for publication."
			: @"The session result could not be staged for publication and the previous marker could not be restored.",
			nil, previousGeneration, stageError ?: markerRestoreError, !markerRestored);
		return NO;
	}
	NSError *stableWriteError = nil;
	if (!MADCLIWriteStableMapForPromotedGeneration(root, cacheDirectory, stableURL, &stableWriteError)) {
		NSError *stableRestoreError = nil;
		NSError *markerRestoreError = nil;
		BOOL stableRestored = MADCLIRestoreData(stableURL, stableSnapshot, hadStable, &stableRestoreError);
		BOOL markerRestored = MADCLIRestoreData(markerURL, markerSnapshot, hadMarker, &markerRestoreError);
		BOOL rollbackFailed = !stableRestored || !markerRestored;
		if (!rollbackFailed) MADCLIRemoveAttemptedGenerationFiles(cacheDirectory, attemptedGenerations, MADCLIProtectedPublicationNames(stableURL, stableSnapshot, hadStable, manifestSnapshot));
		MADCLIUnlockPublication(lockDescriptor);
		MADCLICloseDescriptor(lockDescriptor);
		NSString *message = rollbackFailed
			? [NSString stringWithFormat: @"The promoted result's stable map failed (%@) and the previous publication could not be restored; generation %@ may be committed.",
			   stableWriteError.localizedDescription ?: @"unknown error", root.identifier ?: @"?"]
			: [NSString stringWithFormat: @"The promoted result's stable map could not be committed (%@); the previous publication was restored.",
			   stableWriteError.localizedDescription ?: @"unknown error"];
		if (error) *error = MADCLIPublicationError(message,
			rollbackFailed ? root.identifier : nil,
			previousGeneration,
			stableWriteError ?: stableRestoreError ?: markerRestoreError,
			rollbackFailed);
		return NO;
	}
	NSError *receiptError = nil;
	BOOL receiptWritten = MADCLIWriteGenerationManifest(document, fingerprint, &receiptError);
	if (receiptWritten) {
		NSDictionary *receipt = nil;
		MADCLIReceiptState state = MADCLIReadReceipt(document, &receipt, &receiptError);
		receiptWritten = state == MADCLIReceiptStateValid;
	}
	if (receiptWritten) {
		if (!MADCLIWritePublicationFormatMarker(document, @"committed", nil, nil, &receiptError)) {
			receiptWritten = NO;
		}
	}
	if (receiptWritten) {
		NSDictionary *currentManifest = nil;
		if (MADCLIReadReceipt(document, &currentManifest, NULL) == MADCLIReceiptStateValid) {
			MADCLIPruneUnreferencedGenerationFiles(cacheDirectory, manifestSnapshot, currentManifest, stableURL, stableSnapshot);
		}
		MADCLIUnlockPublication(lockDescriptor);
		MADCLICloseDescriptor(lockDescriptor);
		return YES;
	}
	NSError *stableRestoreError = nil;
	NSError *manifestRestoreError = nil;
	NSError *markerRestoreError = nil;
	BOOL stableRestored = MADCLIRestoreData(stableURL, stableSnapshot, hadStable, &stableRestoreError);
	BOOL manifestRestored = MADCLIRestoreData(manifestURL, manifestSnapshot, hadManifest, &manifestRestoreError);
	BOOL markerRestored = MADCLIRestoreData(markerURL, markerSnapshot, hadMarker, &markerRestoreError);
	BOOL rollbackFailed = !stableRestored || !manifestRestored || !markerRestored;
	if (!rollbackFailed) {
		MADCLIRemoveAttemptedGenerationFiles(cacheDirectory, attemptedGenerations, MADCLIProtectedPublicationNames(stableURL, stableSnapshot, hadStable, manifestSnapshot));
	}
	MADCLIUnlockPublication(lockDescriptor);
	MADCLICloseDescriptor(lockDescriptor);
	NSString *message = rollbackFailed
		? [NSString stringWithFormat: @"The promoted result's receipt failed (%@) and the previous publication could not be restored; generation %@ may be committed.",
		   receiptError.localizedDescription ?: @"unknown error", root.identifier ?: @"?"]
		: [NSString stringWithFormat: @"The promoted result's receipt could not be committed (%@); the previous publication was restored.",
		   receiptError.localizedDescription ?: @"unknown error"];
	if (error) *error = MADCLIPublicationError(message,
											   rollbackFailed ? root.identifier : nil,
											   previousGeneration,
											   receiptError,
											   rollbackFailed);
	return NO;
}

BOOL MADCLIRefreshWithReceipt(id<MADDocumentDataProtocol> document,
							  MADCLIRefreshPublication mode,
							  BOOL (^refreshBlock)(NSError **error),
							  NSError **error) {
	if (document == nil || refreshBlock == nil) {
		if (error) *error = MADCLIPublicationError(@"The refresh has no document or refresh block.", nil, nil, nil, NO);
		return NO;
	}
	// A session result is deliberately unpublished: no lock, no receipt, and no
	// change to the stable map that independent readers load.
	if (mode == MADCLIRefreshPublicationSession ||
		!MADCLIDocumentSupportsGenerationReceipts(document)) {
		return refreshBlock(error);
	}
	// A publication must go to the document's shared cache.  A document still
	// pointed at a session directory would write its receipt and rows where no
	// independent reader looks, and would report success for a publication that
	// never happened.
	if ([document conformsToProtocol: @protocol(MADDocumentSessionCacheConfiguration)] &&
		[(id <MADDocumentSessionCacheConfiguration>)document sessionCacheDirectory] != nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorInternal, @"E_INTERNAL",
										   @"A publication refresh was asked to write into a session cache.",
										   @"refresh", nil, nil);
		return NO;
	}

	NSURL *stableURL = document.urlDataTableCache;
	if (stableURL == nil) {
		if (error) *error = MADCLIPublicationError(@"The document has no cache location.", nil, nil, nil, NO);
		return NO;
	}
	NSURL *cacheDirectory = [stableURL URLByDeletingLastPathComponent];
	NSURL *manifestURL = [cacheDirectory URLByAppendingPathComponent: @"generation.json"];
	if (![[NSFileManager defaultManager] createDirectoryAtURL: cacheDirectory
								  withIntermediateDirectories: YES
												   attributes: @{ NSFilePosixPermissions: @(0700) }
														error: error]) {
		return NO;
	}

	int lockDescriptor = MADCLIOpenPublicationLock(cacheDirectory.path);
	if (lockDescriptor < 0 || !MADCLILockPublication(lockDescriptor)) {
		if (lockDescriptor >= 0) MADCLICloseDescriptor(lockDescriptor);
		if (error) *error = MADCLIPublicationError(@"The document publication lock could not be acquired.", nil, nil, nil, NO);
		return NO;
	}

	NSFileManager *fileManager = [NSFileManager defaultManager];
	BOOL hadStable = [fileManager fileExistsAtPath: stableURL.path];
	BOOL hadManifest = [fileManager fileExistsAtPath: manifestURL.path];
	NSURL *markerURL = [cacheDirectory URLByAppendingPathComponent: @"publication-format.json"];
	BOOL hadMarker = [fileManager fileExistsAtPath: markerURL.path];
	NSError *snapshotError = nil;
	NSData *stableSnapshot = hadStable ? [NSData dataWithContentsOfURL: stableURL options: 0 error: &snapshotError] : nil;
	NSData *manifestSnapshot = hadManifest ? [NSData dataWithContentsOfURL: manifestURL options: 0 error: &snapshotError] : nil;
	NSData *markerSnapshot = hadMarker ? [NSData dataWithContentsOfURL: markerURL options: 0 error: &snapshotError] : nil;
	if (snapshotError != nil || (hadStable && stableSnapshot == nil) || (hadManifest && manifestSnapshot == nil) ||
		(hadMarker && markerSnapshot == nil)) {
		MADCLIUnlockPublication(lockDescriptor);
		MADCLICloseDescriptor(lockDescriptor);
		if (error) *error = MADCLIPublicationError(@"The previous publication could not be snapshotted; nothing was refreshed.",
												   nil, nil, snapshotError, NO);
		return NO;
	}
	NSString *previousGeneration = document.currentResult.identifier;
	NSError *fingerprintError = nil;
	NSURL *definitionURL = [document respondsToSelector: @selector(fileURL)]
		? [(id<MADCLIPublicationFileURLProvider>)document fileURL] : nil;
	NSString *definitionFingerprint = MADCLIDocumentFingerprint(definitionURL, &fingerprintError);
	if (definitionFingerprint == nil) {
		MADCLIUnlockPublication(lockDescriptor);
		MADCLICloseDescriptor(lockDescriptor);
		if (error) *error = fingerprintError ?: MADQLErrorMake(MADQLErrorInput, @"E_INPUT",
															   @"The document definition could not be fingerprinted.",
															   @"refresh", nil, nil);
		return NO;
	}

	// Mark the transition before the engine can replace the stable map.  The
	// marker names the format the transition started from, so a crash during an
	// upgrade still leaves a readable legacy publication while a crash during a
	// modern refresh fails closed instead of masquerading as legacy.
	BOOL retainedModern = MADCLICacheHasRetainedModernGeneration(document);
	NSString *previousFormat = (hadManifest || retainedModern) ? @"modern" : (hadStable ? @"legacy" : @"none");
	NSError *markerError = nil;
	if (!MADCLIWritePublicationFormatMarker(document, @"pending", previousFormat,
											hadStable ? MADCLIFileSHA256(stableURL) : nil, &markerError)) {
		MADCLIUnlockPublication(lockDescriptor);
		MADCLICloseDescriptor(lockDescriptor);
		if (error) *error = MADCLIPublicationError(@"The publication-format marker could not be written; nothing was refreshed.",
												   nil, previousGeneration, markerError, NO);
		return NO;
	}

	NSError *refreshError = nil;
	if (!refreshBlock(&refreshError)) {
		// The engine reports a failed refresh before publication, but a partial
		// publish can still have replaced the stable map.  Put the snapshotted
		// pair back so every reader keeps the prior generation.
		NSError *stableRestoreError = nil;
		NSError *manifestRestoreError = nil;
		NSError *markerRestoreError = nil;
		BOOL stableRestored = YES;
		BOOL manifestRestored = YES;
		BOOL markerRestored = YES;
		NSString *attempted = document.currentResult.identifier;
		BOOL foreignPublication = !MADCLIStableUnchanged(stableURL, stableSnapshot, hadStable) &&
								  (attempted.length == 0 ||
								   !MADCLIStableReferencesGeneration(stableURL, attempted));
		if (!foreignPublication) {
			stableRestored = MADCLIRestoreData(stableURL, stableSnapshot, hadStable, &stableRestoreError);
			manifestRestored = MADCLIRestoreData(manifestURL, manifestSnapshot, hadManifest, &manifestRestoreError);
			markerRestored = MADCLIRestoreData(markerURL, markerSnapshot, hadMarker, &markerRestoreError);
		}
		BOOL rollbackFailed = !stableRestored || !manifestRestored || !markerRestored;
		MADCLIUnlockPublication(lockDescriptor);
		MADCLICloseDescriptor(lockDescriptor);
		if (error) {
			*error = rollbackFailed
				? MADCLIPublicationError(@"The refresh failed and the prior publication could not be restored.",
										  nil, previousGeneration,
										  refreshError ?: stableRestoreError ?: manifestRestoreError, YES)
				: (refreshError ?: MADQLErrorMake(MADQLErrorSource, @"E_SOURCE",
												  @"The refresh failed without an error.", @"refresh", nil, nil));
		}
		return NO;
	}

	NSMutableArray<NSString *> *attemptedGenerations = [NSMutableArray array];
	MADDataResult *root = document.currentResult;
	if (root.identifier.length > 0) [attemptedGenerations addObject: root.identifier];
	for (NSNumber *identifier in document.nodeResults) {
		MADDataResult *node = document.nodeResults[identifier];
		if (node.identifier.length > 0) [attemptedGenerations addObject: node.identifier];
	}

	NSError *receiptError = nil;
	NSDictionary *receipt = nil;
	BOOL receiptWritten = MADCLIWriteGenerationManifest(document, definitionFingerprint, &receiptError);
	if (receiptWritten) {
		MADCLIReceiptState state = MADCLIReadReceipt(document, &receipt, &receiptError);
		receiptWritten = state == MADCLIReceiptStateValid;
	}
	if (receiptWritten) {
		// The committed marker is part of the publication, not a convenience: a
		// later missing receipt must fail closed rather than look like a cache
		// that predates receipts.
		if (!MADCLIWritePublicationFormatMarker(document, @"committed", nil, nil, &receiptError)) {
			receiptWritten = NO;
		}
	}
	if (receiptWritten) {
		NSDictionary *currentManifest = nil;
		if (MADCLIReadReceipt(document, &currentManifest, NULL) == MADCLIReceiptStateValid) {
			MADCLIPruneUnreferencedGenerationFiles(cacheDirectory, manifestSnapshot, currentManifest, stableURL, stableSnapshot);
		}
		MADCLIUnlockPublication(lockDescriptor);
		MADCLICloseDescriptor(lockDescriptor);
		return YES;
	}

	// The engine committed rows, but the receipt is not a valid publication.
	// Restore the prior stable map and receipt so readers and the app see the
	// same previous publication, then remove the unreferenced new files.  If the
	// restore fails, report the committed generation rather than pretending the
	// refresh did not happen.
	NSError *rollbackError = nil;
	NSError *stableRestoreError = nil;
	NSError *manifestRestoreError = nil;
	NSError *markerRestoreError = nil;
	BOOL stableRestored = YES;
	BOOL manifestRestored = YES;
	BOOL markerRestored = YES;
	BOOL foreignPublication = !MADCLIStableUnchanged(stableURL, stableSnapshot, hadStable) &&
							  !MADCLIStableReferencesGeneration(stableURL, root.identifier);
	if (foreignPublication) {
		// A non-cooperating writer (serve or the app) published while this refresh
		// held the lock.  Restoring our snapshot would discard that publication.
		stableRestored = NO;
		manifestRestored = NO;
		markerRestored = NO;
	} else {
		stableRestored = MADCLIRestoreData(stableURL, stableSnapshot, hadStable, &stableRestoreError);
		manifestRestored = MADCLIRestoreData(manifestURL, manifestSnapshot, hadManifest, &manifestRestoreError);
		markerRestored = MADCLIRestoreData(markerURL, markerSnapshot, hadMarker, &markerRestoreError);
	}
	rollbackError = stableRestoreError ?: manifestRestoreError ?: markerRestoreError;
	BOOL rollbackFailed = !stableRestored || !manifestRestored || !markerRestored;
	if (!rollbackFailed) {
		[document resetCache];
		MADCLIRemoveAttemptedGenerationFiles(cacheDirectory, attemptedGenerations, MADCLIProtectedPublicationNames(stableURL, stableSnapshot, hadStable, manifestSnapshot));
	}

	MADCLIUnlockPublication(lockDescriptor);
	MADCLICloseDescriptor(lockDescriptor);
	NSString *message = rollbackFailed
		? [NSString stringWithFormat: @"The result was written, but its generation receipt failed (%@) and the previous publication could not be restored; generation %@ may be committed.",
		   receiptError.localizedDescription ?: @"unknown error", root.identifier ?: @"?"]
		: [NSString stringWithFormat: @"The generation receipt could not be committed (%@); the previous publication was restored.",
		   receiptError.localizedDescription ?: @"unknown error"];
	if (error) *error = MADCLIPublicationError(message,
											   rollbackFailed ? root.identifier : nil,
											   previousGeneration,
											   receiptError,
											   rollbackFailed);
	return NO;
}
