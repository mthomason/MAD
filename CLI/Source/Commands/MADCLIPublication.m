//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

#import "MADCLIPublication.h"
#import "MADCLIGenerations.h"

#import <MAD/MADPublication.h>
#import <MAD/MADPublicationReceipt.h>
#if defined(MAD_TEST_HOOKS)
#import <MAD/MADReceiptV3Writer.h>
#endif
#import <MADFoundation/MADPrivateStorage.h>
#import <MADFoundation/MADURLFactory.h>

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
	if (committedGeneration.length > 0) userInfo[MADCLIPublicationCommittedGenerationErrorKey] = committedGeneration;
	if (previousGeneration.length > 0) userInfo[MADCLIPublicationPreviousGenerationErrorKey] = previousGeneration;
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
		return [MADPrivateStorage writePrivateData: data toURL: url error: error];
	}
	NSFileManager *fileManager = [NSFileManager defaultManager];
	if ([fileManager fileExistsAtPath: url.path]) {
		if (![fileManager removeItemAtURL: url error: error]) return NO;
	}
	if (error) *error = nil;
	return YES;
}

static BOOL MADCLISnapshotFile(NSString *path, BOOL *existed, NSData **data, NSError **error) {
	if (existed) *existed = NO;
	if (data) *data = nil;
	BOOL present = [[NSFileManager defaultManager] fileExistsAtPath: path];
	if (existed) *existed = present;
	if (!present) return YES;
	if (![MADPrivateStorage prepareManagedFileAtURL: [NSURL fileURLWithPath: path]
									 createIfMissing: NO
											   error: error]) {
		return NO;
	}
	NSData *loaded = [NSData dataWithContentsOfURL: [NSURL fileURLWithPath: path] options: 0 error: error];
	if (loaded == nil) return NO;
	if (data) *data = loaded;
	return YES;
}

static void MADCLIProtectManifestFiles(NSDictionary *manifest, NSMutableSet<NSString *> *protected) {
	if (![manifest isKindOfClass: [NSDictionary class]]) return;
	void (^addEntry)(NSDictionary *) = ^(NSDictionary *entry) {
		if (![entry isKindOfClass: [NSDictionary class]]) return;
		NSString *generation = [entry[@"generation"] isKindOfClass: [NSString class]] ? entry[@"generation"] : nil;
		if (generation.length > 0 && [generation rangeOfString: @"/"].location == NSNotFound) {
			[protected addObject: [generation stringByAppendingPathExtension: @"maddb"]];
			[protected addObject: [generation stringByAppendingPathExtension: @"mdcache"]];
			[protected addObject: [generation stringByAppendingString: @".telemetry.json"]];
			for (NSString *suffix in @[@".maddb-journal", @".maddb-wal", @".maddb-shm"]) {
				[protected addObject: [generation stringByAppendingString: suffix]];
			}
		}
		for (NSString *key in @[@"rowFile", @"columnMapFile"]) {
			NSString *name = [entry[key] isKindOfClass: [NSString class]] ? entry[key] : nil;
			if (name.length > 0 && [name rangeOfString: @"/"].location == NSNotFound) [protected addObject: name];
		}
	};
	addEntry(manifest);
	NSDictionary *nodes = manifest[@"nodes"];
	if ([nodes isKindOfClass: [NSDictionary class]]) {
		for (NSString *key in nodes) addEntry(nodes[key]);
	}
}

static NSSet<NSString *> *MADCLIProtectedPublicationNames(NSURL *stableURL,
														  NSData *stableSnapshot,
														  BOOL hadStable,
														  NSData *manifestSnapshot) {
	NSMutableSet<NSString *> *protected = [NSMutableSet set];
	if (stableURL.lastPathComponent.length > 0) [protected addObject: stableURL.lastPathComponent];
	if (manifestSnapshot.length > 0) {
		id previous = nil;
		@try {
			previous = [NSJSONSerialization JSONObjectWithData: manifestSnapshot options: 0 error: NULL];
		} @catch (__unused NSException *exception) {
			previous = nil;
		}
		if ([previous isKindOfClass: [NSDictionary class]]) MADCLIProtectManifestFiles(previous, protected);
	}
	if (hadStable && stableSnapshot.length > 0) {
		id map = [NSPropertyListSerialization propertyListWithData: stableSnapshot
														   options: NSPropertyListImmutable
															format: NULL
															 error: NULL];
		if ([map isKindOfClass: [NSDictionary class]]) {
			NSString *row = ((NSDictionary *)map)[@"urlFastCache"];
			if ([row isKindOfClass: [NSString class]] && row.length > 0 &&
				[row rangeOfString: @"/"].location == NSNotFound) {
				[protected addObject: row];
			}
		}
	}
	return protected;
}

static BOOL MADCLIPathIsRegularFile(NSString *path) {
	NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath: path error: NULL];
	return attributes != nil && [attributes[NSFileType] isEqualToString: NSFileTypeRegular];
}

static void MADCLIRemoveAttemptedGenerationFiles(NSURL *cacheDirectory,
												  NSArray<NSString *> *generations,
												  NSSet<NSString *> *protectedNames) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	for (NSString *generation in generations) {
		if (generation.length == 0 || [generation rangeOfString: @"/"].location != NSNotFound) continue;
		NSString *mapName = [generation stringByAppendingPathExtension: @"mdcache"];
		if (![protectedNames containsObject: mapName]) {
			NSString *mapPath = [cacheDirectory.path stringByAppendingPathComponent: mapName];
			if (MADCLIPathIsRegularFile(mapPath)) {
				if (![fileManager removeItemAtPath: mapPath error: NULL] &&
					[fileManager fileExistsAtPath: mapPath]) {
					continue;
				}
			}
		}
		NSArray<NSString *> *names = @[
			[generation stringByAppendingString: @".maddb-journal"],
			[generation stringByAppendingString: @".maddb-wal"],
			[generation stringByAppendingString: @".maddb-shm"],
			[generation stringByAppendingPathExtension: @"maddb"],
			[generation stringByAppendingString: @".telemetry.json"],
		];
		for (NSString *name in names) {
			if ([protectedNames containsObject: name]) continue;
			NSString *path = [cacheDirectory.path stringByAppendingPathComponent: name];
			if (MADCLIPathIsRegularFile(path)) [fileManager removeItemAtPath: path error: NULL];
		}
	}
}

static NSMutableArray<NSString *> *MADCLIAttemptedGenerationsForDocument(id<MADDocumentDataProtocol> document) {
	NSMutableArray<NSString *> *attempted = [NSMutableArray array];
	MADDataResult *root = document.currentResult;
	if (root.identifier.length > 0) [attempted addObject: root.identifier];
	for (NSNumber *identifier in document.nodeResults) {
		MADDataResult *node = document.nodeResults[identifier];
		if (node.identifier.length > 0 && ![attempted containsObject: node.identifier]) {
			[attempted addObject: node.identifier];
		}
	}
	return attempted;
}

static void MADCLIEndStagingLeases(NSURL *cacheDirectory, NSArray<NSString *> *generations) {
	for (NSString *generation in generations) {
		MADPublicationEndStaging(cacheDirectory, generation);
	}
}

// Processes exit cleanup for session caches ...
static NSMutableArray<NSString *> *MADCLISessionCleanupPaths;
static NSObject *MADCLISessionLock;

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
	NSURL *directory = [[MADURLFactory newURLLocalTemporaryDirectory] URLByAppendingPathComponent: name
																				isDirectory: YES];
	if (![MADPrivateStorage prepareManagedDirectoryAtURL: directory
										 createIfMissing: YES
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

/// Copies one staged publication file into place atomically so a retried
/// promotion never reuses a truncated file left by an interrupted attempt.
/// The copy is written through an owner-private sibling temporary (0600 /
/// private DACL) and flushed before the atomic replacement.
static BOOL MADCLICopyPublicationFileAtomically(NSURL *source,
												NSURL *destination,
												NSError **error) {
	if (source == nil || destination == nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
										   @"The publication file path is missing.", @"refresh", nil, nil);
		return NO;
	}
	if ([source.path isEqualToString: destination.path]) return YES;
	NSError *copyError = nil;
	if (![MADPrivateStorage copyPrivateFileAtURL: source toURL: destination durable: YES error: &copyError]) {
		if (error) *error = copyError ?: MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
			@"The staged publication file could not be copied privately.", @"refresh", nil, nil);
		return NO;
	}
	if (!MADPublicationSyncParentDirectory(destination.path)) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
										   @"The staged publication directory could not be flushed.", @"refresh", nil, nil);
		return NO;
	}
	return YES;
}

/// Copies a result row database with SQLite's online backup API so an active
/// session connection's POSIX locks are preserved (the generic byte copy opens
/// and closes the source descriptor independently).  The destination is still
/// written through an owner-private temporary and atomic replacement.
static BOOL MADCLICopyPublicationDatabaseAtomically(NSURL *source,
												   NSURL *destination,
												   NSError **error) {
	if (source == nil || destination == nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
										   @"The publication database path is missing.", @"refresh", nil, nil);
		return NO;
	}
	if ([source.path isEqualToString: destination.path]) return YES;
	NSError *copyError = nil;
	if (![MADDatabaseSqlite3 copyDatabaseAtURL: source toURL: destination durable: YES error: &copyError]) {
		if (error) *error = copyError ?: MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
			@"The staged publication database could not be copied privately.", @"refresh", nil, nil);
		return NO;
	}
	if (!MADPublicationSyncParentDirectory(destination.path)) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
										   @"The staged publication directory could not be flushed.", @"refresh", nil, nil);
		return NO;
	}
	return YES;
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
	if (!MADCLICopyPublicationDatabaseAtomically(sourceRow, destinationRow, error)) return NO;
	if (!MADCLICopyPublicationFileAtomically(sourceMap, destinationMap, error)) return NO;
	NSString *sidecarName = [result.identifier stringByAppendingString: @".telemetry.json"];
	NSURL *sourceSidecar = [sourceMap.URLByDeletingLastPathComponent URLByAppendingPathComponent: sidecarName];
	NSURL *destinationSidecar = [cacheDirectory URLByAppendingPathComponent: sidecarName];
	if ([fileManager fileExistsAtPath: sourceSidecar.path]) {
		if (!MADCLICopyPublicationFileAtomically(sourceSidecar, destinationSidecar, error)) return NO;
	}
	if (![fileManager fileExistsAtPath: destinationRow.path] ||
		![fileManager fileExistsAtPath: destinationMap.path]) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_GENERATION",
										   @"The staged publication files are missing.",
										   @"refresh", nil, nil);
		return NO;
	}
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
	if (![MADPrivateStorage writePrivateData: data toURL: stableURL error: error]) return NO;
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

BOOL MADCLIPublishExistingResultWithReceiptWithParameters(id<MADDocumentDataProtocol> document,
														  NSString *definitionFingerprint,
														  NSDictionary<NSString *, id> *parameterValues,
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
	NSURL *markerURL = [cacheDirectory URLByAppendingPathComponent: @"publication-format.json"];
	if (![MADPrivateStorage prepareManagedDirectoryAtURL: cacheDirectory
										 createIfMissing: YES
												   error: error]) {
		return NO;
	}
	NSDictionary<NSString *, id> *effectiveParameterValues = parameterValues;
	if (effectiveParameterValues == nil &&
		[document conformsToProtocol: @protocol(MADDocumentPublicationParameterConfiguration)]) {
		effectiveParameterValues = ((id<MADDocumentPublicationParameterConfiguration>)document).publicationParameterValues;
	}
	// Verify the saved definition identity the promotion claims to publish.
	NSString *fingerprint = definitionFingerprint;
	NSURL *documentURL = nil;
	if ([document respondsToSelector: @selector(fileURL)]) {
		documentURL = [(id<MADCLIPublicationFileURLProvider>)document fileURL];
	}
	if (documentURL != nil) {
		NSError *actualError = nil;
		NSString *actual = MADCLIDocumentFingerprint(documentURL, &actualError);
		if (actual == nil) {
			if (error) *error = actualError;
			return NO;
		}
		if (fingerprint.length == 0) fingerprint = actual;
		if (![fingerprint isEqualToString: actual]) {
			if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_STALE",
				@"The document definition changed before its preview could be promoted; refresh it.",
				@"result", nil, nil);
			return NO;
		}
	}
	if (fingerprint.length == 0) {
		if (error) *error = MADCLIPublicationError(@"The document definition could not be fingerprinted.", nil, nil, nil, NO);
		return NO;
	}
#if defined(MAD_TEST_HOOKS)
	if (MADReceiptV3WriterTestConfigurationForDocument(document) != nil) {
		NSError *v3Error = nil;
		if (!MADReceiptV3WriterPromoteCapturedResult(document, effectiveParameterValues, &v3Error)) {
			if (error) *error = v3Error ?: MADCLIPublicationError(@"The preview could not be promoted to a receipt-v3 publication.", nil, nil, nil, NO);
			return NO;
		}
		if (error) *error = nil;
		return YES;
	}
#endif
	NSMutableArray<NSString *> *attemptedGenerations = MADCLIAttemptedGenerationsForDocument(document);
	NSMutableArray<NSString *> *leasesBegun = [NSMutableArray array];
	for (NSString *generation in attemptedGenerations) {
		NSError *leaseError = nil;
		if (!MADPublicationBeginStaging(cacheDirectory, generation, &leaseError)) {
			MADCLIEndStagingLeases(cacheDirectory, leasesBegun);
			if (error) *error = leaseError ?: MADCLIPublicationError(@"The publication staging lease could not be written.", nil, nil, nil, NO);
			return NO;
		}
		[leasesBegun addObject: generation];
	}
	// Stage the copies OUTSIDE the shared lock; the staging leases keep a
	// concurrent prune from deleting them while they are copied.
	NSError *stageError = nil;
	BOOL staged = MADCLIStageExistingResultFiles(root, cacheDirectory, &stageError);
	NSMutableDictionary<NSNumber *, MADDataResult *> *nodeResults = document.nodeResults ?: @{};
	for (NSNumber *identifier in nodeResults) {
		if (!staged) break;
		staged = MADCLIStageExistingResultFiles(nodeResults[identifier], cacheDirectory, &stageError);
	}
	if (!staged) {
		MADCLIRemoveAttemptedGenerationFiles(cacheDirectory, attemptedGenerations, [NSSet set]);
		MADCLIEndStagingLeases(cacheDirectory, leasesBegun);
		if (error) *error = MADCLIPublicationError(@"The session result could not be staged for publication.",
												   nil, document.currentResult.identifier, stageError, NO);
		return NO;
	}
	NSError *lockError = nil;
	__block NSError *promotionError = nil;
	BOOL ok = MADPublicationWithLock(cacheDirectory, -1, &lockError, ^BOOL(NSError **blockError) {
		BOOL hadStable = NO, hadManifest = NO, hadMarker = NO;
		NSData *stableSnapshot = nil, *manifestSnapshot = nil, *markerSnapshot = nil;
		NSError *snapshotError = nil;
		if (!MADCLISnapshotFile(stableURL.path, &hadStable, &stableSnapshot, &snapshotError) ||
			!MADCLISnapshotFile(manifestURL.path, &hadManifest, &manifestSnapshot, &snapshotError) ||
			!MADCLISnapshotFile(markerURL.path, &hadMarker, &markerSnapshot, &snapshotError)) {
			MADCLIRemoveAttemptedGenerationFiles(cacheDirectory, attemptedGenerations,
				MADCLIProtectedPublicationNames(stableURL, stableSnapshot, hadStable, manifestSnapshot));
			if (blockError) *blockError = MADCLIPublicationError(@"The previous publication could not be snapshotted; nothing was promoted.",
																 nil, nil, snapshotError, NO);
			return NO;
		}
		NSString *previousGeneration = document.currentResult.identifier;
		if (manifestSnapshot.length > 0) {
			id previous = nil;
			@try {
				previous = [NSJSONSerialization JSONObjectWithData: manifestSnapshot options: 0 error: NULL];
			} @catch (__unused NSException *exception) {
				previous = nil;
			}
			if ([previous isKindOfClass: [NSDictionary class]] &&
				[previous[@"generation"] isKindOfClass: [NSString class]]) {
				previousGeneration = previous[@"generation"];
			}
		}
		BOOL retainedModern = MADCLICacheHasRetainedModernGeneration(document);
		NSString *previousFormat = (hadManifest || retainedModern) ? @"modern" : (hadStable ? @"legacy" : @"none");
		NSError *markerError = nil;
		if (!MADCLIWritePublicationFormatMarker(document, @"pending", previousFormat,
											   hadStable ? MADCLIFileSHA256(stableURL) : nil, &markerError)) {
			NSError *markerRestoreError = nil;
			BOOL markerRestored = MADCLIRestoreData(markerURL, markerSnapshot, hadMarker, &markerRestoreError);
			MADCLIRemoveAttemptedGenerationFiles(cacheDirectory, attemptedGenerations,
				MADCLIProtectedPublicationNames(stableURL, stableSnapshot, hadStable, manifestSnapshot));
			if (blockError) *blockError = MADCLIPublicationError(markerRestored
				? @"The publication-format marker could not be written; nothing was promoted."
				: @"The publication-format marker could not be written and the previous marker could not be restored; nothing was promoted.",
				nil, previousGeneration, markerError ?: markerRestoreError, !markerRestored);
			return NO;
		}
		NSError *stableWriteError = nil;
		if (!MADCLIWriteStableMapForPromotedGeneration(root, cacheDirectory, stableURL, &stableWriteError)) {
			NSError *stableRestoreError = nil, *markerRestoreError = nil;
			BOOL stableRestored = MADCLIRestoreData(stableURL, stableSnapshot, hadStable, &stableRestoreError);
			BOOL markerRestored = MADCLIRestoreData(markerURL, markerSnapshot, hadMarker, &markerRestoreError);
			BOOL rollbackFailed = !stableRestored || !markerRestored;
			if (!rollbackFailed) {
				MADCLIRemoveAttemptedGenerationFiles(cacheDirectory, attemptedGenerations,
					MADCLIProtectedPublicationNames(stableURL, stableSnapshot, hadStable, manifestSnapshot));
			}
			if (blockError) *blockError = MADCLIPublicationError(
				rollbackFailed
				? [NSString stringWithFormat: @"The promoted result's stable map failed (%@) and the previous publication could not be restored; generation %@ may be committed.",
				   stableWriteError.localizedDescription ?: @"unknown error", root.identifier ?: @"?"]
				: [NSString stringWithFormat: @"The promoted result's stable map could not be committed (%@); the previous publication was restored.",
				   stableWriteError.localizedDescription ?: @"unknown error"],
				rollbackFailed ? root.identifier : nil, previousGeneration,
				stableWriteError ?: stableRestoreError ?: markerRestoreError, rollbackFailed);
			return NO;
		}
		NSError *receiptError = nil;
		BOOL receiptWritten = MADPublicationWriteReceiptForResult(document, root, nodeResults,
			fingerprint, effectiveParameterValues, &receiptError);
		if (receiptWritten) {
			receiptWritten = MADCLIWritePublicationFormatMarker(document, @"committed", nil, nil, &receiptError);
		}
		if (!receiptWritten) {
			NSError *stableRestoreError = nil, *manifestRestoreError = nil, *markerRestoreError = nil;
			BOOL stableRestored = MADCLIRestoreData(stableURL, stableSnapshot, hadStable, &stableRestoreError);
			BOOL manifestRestored = MADCLIRestoreData(manifestURL, manifestSnapshot, hadManifest, &manifestRestoreError);
			BOOL markerRestored = MADCLIRestoreData(markerURL, markerSnapshot, hadMarker, &markerRestoreError);
			BOOL rollbackFailed = !stableRestored || !manifestRestored || !markerRestored;
			if (!rollbackFailed) {
				MADCLIRemoveAttemptedGenerationFiles(cacheDirectory, attemptedGenerations,
					MADCLIProtectedPublicationNames(stableURL, stableSnapshot, hadStable, manifestSnapshot));
			}
			if (blockError) *blockError = MADCLIPublicationError(
				rollbackFailed
				? [NSString stringWithFormat: @"The promoted result's receipt failed (%@) and the previous publication could not be restored; generation %@ may be committed.",
				   receiptError.localizedDescription ?: @"unknown error", root.identifier ?: @"?"]
				: [NSString stringWithFormat: @"The promoted result's receipt could not be committed (%@); the previous publication was restored.",
				   receiptError.localizedDescription ?: @"unknown error"],
				rollbackFailed ? root.identifier : nil, previousGeneration,
				receiptError, rollbackFailed);
			return NO;
		}
		NSDictionary *currentManifest = nil;
		NSData *manifestData = [NSData dataWithContentsOfURL: manifestURL options: 0 error: NULL];
		if (manifestData.length > 0) {
			id parsed = nil;
			@try {
				parsed = [NSJSONSerialization JSONObjectWithData: manifestData options: 0 error: NULL];
			} @catch (__unused NSException *exception) {
				parsed = nil;
			}
			if ([parsed isKindOfClass: [NSDictionary class]]) currentManifest = parsed;
		}
		MADPublicationPruneCache(cacheDirectory, nil, manifestSnapshot, currentManifest,
								 stableURL, stableSnapshot, YES);
		if (blockError) *blockError = nil;
		return YES;
	});
	if (!ok) {
		BOOL rollbackFailed = [lockError.userInfo[MADCLIPublicationRollbackFailedErrorKey] boolValue];
		// Failed attempts were removed under the publication lock when the
		// rollback succeeded.  A failed rollback may have committed the new
		// generation, so its files and staging leases must stay untouched.
		if (!rollbackFailed) MADCLIEndStagingLeases(cacheDirectory, leasesBegun);
		if (error) *error = promotionError ?: lockError ?: MADCLIPublicationError(@"The promoted result could not be published.", nil, nil, nil, NO);
		return NO;
	}
	MADCLIEndStagingLeases(cacheDirectory, leasesBegun);
	if (error) *error = nil;
	return YES;
}

BOOL MADCLIPublishExistingResultWithReceipt(id<MADDocumentDataProtocol> document,
											NSString *definitionFingerprint,
											NSError **error) {
	return MADCLIPublishExistingResultWithReceiptWithParameters(document, definitionFingerprint, nil, error);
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
	if (document.urlDataTableCache == nil) {
		if (error) *error = MADCLIPublicationError(@"The document has no cache location.", nil, nil, nil, NO);
		return NO;
	}
	// The engine's publication transaction acquires the shared lock only for the
	// stable-map/receipt/format-marker commit and prune; slow source work in
	// refreshBlock runs outside it.
	return refreshBlock(error);
}
