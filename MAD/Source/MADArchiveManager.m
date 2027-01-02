//
//  MADArchiveManager.m
//  MAD
//
//  Created by Michael Thomason on 6/24/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADArchiveManager.h"

#import <stdlib.h>
#import <string.h>
#import <errno.h>
#import <locale.h>
#include <sys/stat.h>
#ifndef LC_CTYPE_MASK
#define LC_CTYPE_MASK (1 << LC_CTYPE)
#endif
#if defined(_WIN32)
#import <windows.h>
#import <MADFoundation/MADWindowsSecurity.h>
#endif
#import <MADFoundation/madlog.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/MADFileSystemPath.h>

#import <Foundation/NSURL.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSData.h>
#import <Foundation/NSException.h>
#import <Foundation/NSFileWrapper.h>
#import <Foundation/NSUUID.h>
#import <Foundation/NSError.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSPropertyList.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSArray.h>

#import "MADConstants.h"
#import "madtar.h"

NSString * const MADArchiveErrorDomain = @"com.everydayapps.mad.archive";

/// Whether this build supports a required capability, keyed to the requirements
/// record names and consistent with `engine-info`.
static BOOL MADEngineSupportsCapability(NSString *capability) {
	return [capability isEqualToString: MADDocumentCapabilityQueryComposition] ||
		[capability isEqualToString: MADDocumentCapabilityMADQL] ||
		[capability isEqualToString: MADDocumentCapabilityMADQLExtended] ||
		[capability isEqualToString: MADDocumentCapabilityFieldImagePNG] ||
		[capability isEqualToString: MADDocumentCapabilityCanonicalBarcode];
}

static void MADArchiveAssignError(NSError * __autoreleasing *error, NSInteger code,
								  NSString *description, NSError *underlying) {
	if (error == NULL) return;
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = description ?: @"The archive operation failed.";
	if (underlying != nil) info[NSUnderlyingErrorKey] = underlying;
	*error = [NSError errorWithDomain: MADArchiveErrorDomain code: code userInfo: info];
}

static BOOL MADIsAbsolutePath(NSString *path) {
	if (path.length == 0) return NO;
#if defined(_WIN32)
	if (path.length >= 3) {
		unichar drive = [path characterAtIndex: 0];
		unichar colon = [path characterAtIndex: 1];
		unichar slash = [path characterAtIndex: 2];
		BOOL asciiLetter = (drive >= 'A' && drive <= 'Z') || (drive >= 'a' && drive <= 'z');
		if (asciiLetter && colon == ':' && (slash == '/' || slash == '\\')) return YES;
	}
	if ([path hasPrefix: @"\\\\"] || [path hasPrefix: @"//"]) return YES;
#endif
	return [path hasPrefix: @"/"];
}

/// Resolves a possibly relative path against the current working directory once,
/// without changing that directory.
static NSString *MADResolvePath(NSString *path) {
	if (path.length == 0) return nil;
	NSString *resolved = path;
	if (!MADIsAbsolutePath(resolved)) {
		NSString *cwd = [[NSFileManager defaultManager] currentDirectoryPath];
		if (cwd.length == 0) return nil;
		resolved = [cwd stringByAppendingPathComponent: resolved];
	}
	return resolved.stringByStandardizingPath;
}

/// UTF-8 on Windows (GNUstep's fileSystemRepresentation is not UTF-8 there), the
/// filesystem representation elsewhere.  Caller frees.
static char *MADCopySourcePath(NSString *path) {
	if (path == nil) return NULL;
#if defined(_WIN32)
	return strdup(path.UTF8String ?: "");
#else
	return strdup(path.fileSystemRepresentation ?: "");
#endif
}

static NSString *MADTakeReason(char **reason) {
	if (reason == NULL || *reason == NULL) return nil;
	NSString *text = [NSString stringWithUTF8String: *reason];
	free(*reason);
	*reason = NULL;
	return text;
}

static NSString *MADArchiveNewStagingToken(void) {
	for (int attempt = 0; attempt < 8; attempt++) {
		NSString *token = [[[NSUUID UUID].UUIDString stringByReplacingOccurrencesOfString:@"-"
																				withString:@""] lowercaseString];
		if (token.length >= 12) return [token substringToIndex:12];
	}
	return nil;
}

static NSString * _Nullable MADArchiveFreeStagingPath(NSURL *directoryURL, NSURL * _Nullable (^makeURL)(NSString *token)) {
	if (directoryURL == nil || makeURL == nil) return nil;
	for (int attempt = 0; attempt < 32; attempt++) {
		NSString *token = MADArchiveNewStagingToken();
		if (token.length < 12) continue;
		NSURL *candidate = makeURL(token);
		if (candidate == nil || candidate.path.length == 0) continue;
		if (!MADFileSystemPathExists(candidate.path, NULL)) return candidate.path;
	}
	return nil;
}

// The v1 document header, per docs/project/MAD_FORMAT.md section 7.1: 8 magic bytes, two
// little-endian version words, then four flags bytes (bit 0 records whether the store
// was checkpointed).  It sits ahead of the bzip2 stream so a document is identified by
// content, not by its extension.  The minor word is 0 for an ordinary report and 1 for
// a composed one.
static NSData *MADFileFormatHeader(BOOL checkpointed, uint16_t minorVersion) {
	uint8_t bytes[MADFileFormatHeaderLength] = { 0 };
	memcpy(bytes, MADFileFormatMagic, 8);
	bytes[8]  = (uint8_t)(MADFileFormatMajorVersion & 0xFF);
	bytes[9]  = (uint8_t)((MADFileFormatMajorVersion >> 8) & 0xFF);
	bytes[10] = (uint8_t)(minorVersion & 0xFF);
	bytes[11] = (uint8_t)((minorVersion >> 8) & 0xFF);
	bytes[12] = (uint8_t)(checkpointed ? 1 : 0);
	return [NSData dataWithBytes: bytes length: sizeof(bytes)];
}

#if defined(_WIN32)
static wchar_t *MADCopyWidePath(NSString *path) {
	return MADWinLongPathCopy(path);
}
#endif

/// Renames a file or directory.  POSIX rename replaces an existing file or empty
/// directory target; Windows MoveFileExW without MOVEFILE_REPLACE_EXISTING refuses
/// an existing target.  Callers only move to paths they have checked or reserved.
static BOOL MADMovePath(NSString *fromPath, NSString *toPath, NSError * __autoreleasing *error) {
#if defined(_WIN32)
	wchar_t *from = MADCopyWidePath(fromPath);
	wchar_t *to = MADCopyWidePath(toPath);
	BOOL moved = from != NULL && to != NULL && MoveFileExW(from, to, 0) != 0;
	DWORD code = moved ? 0 : GetLastError();
	free(from);
	free(to);
	if (!moved) {
		MADArchiveAssignError(error, MADArchiveErrorWriteFailed,
			[NSString stringWithFormat: @"Could not move '%@' to '%@' (Windows error %lu).",
				fromPath.lastPathComponent, toPath.lastPathComponent, (unsigned long)code], nil);
		return NO;
	}
	return YES;
#else
	if (rename(fromPath.fileSystemRepresentation, toPath.fileSystemRepresentation) != 0) {
		MADArchiveAssignError(error, MADArchiveErrorWriteFailed,
			[NSString stringWithFormat: @"Could not move '%@' to '%@': %s.",
				fromPath.lastPathComponent, toPath.lastPathComponent, strerror(errno)], nil);
		return NO;
	}
	return YES;
#endif
}

/// Creates `directory` and any missing ancestors, recording what was created so a
/// failed operation can remove only those directories.
static BOOL MADPrepareDirectory(NSString *directory, NSMutableArray<NSString *> *created,
								NSError * __autoreleasing *error) {
	if (directory.length == 0) {
		MADArchiveAssignError(error, MADArchiveErrorInvalidInput, @"The directory path is empty.", nil);
		return NO;
	}
	BOOL isDirectory = NO;
	if (MADFileSystemPathExists(directory, &isDirectory)) {
		if (!isDirectory) {
			MADArchiveAssignError(error, MADArchiveErrorInvalidInput,
				[NSString stringWithFormat: @"'%@' is not a directory.", directory], nil);
			return NO;
		}
		return YES;
	}
	NSMutableArray<NSString *> *missing = [NSMutableArray array];
	NSString *cursor = directory;
	while (cursor.length > 1 && !MADFileSystemPathExists(cursor, NULL)) {
		[missing insertObject: cursor atIndex: 0];
		NSString *parent = cursor.stringByDeletingLastPathComponent;
		if (parent.length == 0 || [parent isEqualToString: cursor]) break;
		cursor = parent;
	}
	for (NSString *path in missing) {
		NSError *createError = nil;
#if defined(_WIN32)
		BOOL createdOK = MADWinCreatePrivateDirectory(path, &createError);
#else
		BOOL createdOK = MADFileSystemCreateDirectoryAtPath(path, NO, nil, &createError);
#endif
		if (!createdOK) {
			MADArchiveAssignError(error, MADArchiveErrorWriteFailed,
				[NSString stringWithFormat: @"Could not create '%@': %@", path,
					createError.localizedDescription ?: @"unknown error"], createError);
			for (NSString *createdPath in created.reverseObjectEnumerator) {
				MADFileSystemRemoveItemAtPath(createdPath, NULL);
			}
			[created removeAllObjects];
			return NO;
		}
		[created addObject: path];
	}
	return YES;
}

static void MADRemoveCreatedDirectories(NSMutableArray<NSString *> *created) {
	for (NSString *path in created.reverseObjectEnumerator) {
		MADFileSystemRemoveItemAtPath(path, NULL);
	}
	[created removeAllObjects];
}

static BOOL MADMakeStagingDirectory(NSString *parent, NSString **outPath,
									NSError * __autoreleasing *error) {
	NSURL *parentURL = [NSURL fileURLWithPath:parent isDirectory:YES];
	for (int attempt = 0; attempt < 32; attempt++) {
		NSString *token = MADArchiveNewStagingToken();
		NSURL *candidate = [MADURLFactory newArchiveExtractionStagingURLInDirectory:parentURL identifier:token];
		NSString *path = candidate.path;
		if (path == nil) break;
		NSError *createError = nil;
#if defined(_WIN32)
		BOOL createdOK = MADWinCreatePrivateDirectory(path, &createError);
		if (createdOK) {
			if (outPath) *outPath = path;
			return YES;
		}
#else
		NSDictionary *privateAttributes = @{ NSFilePosixPermissions: @0700 };
		if (MADFileSystemCreateDirectoryAtPath(path, NO, privateAttributes, &createError)) {
			(void)chmod(path.fileSystemRepresentation, 0700);
			if (outPath) *outPath = path;
			return YES;
		}
#endif
		if (!MADFileSystemPathExists(path, NULL)) {
			MADArchiveAssignError(error, MADArchiveErrorWriteFailed,
				[NSString stringWithFormat: @"Could not create the private staging directory in '%@': %@",
					parent, createError.localizedDescription ?: @"unknown error"], createError);
			return NO;
		}
	}
	MADArchiveAssignError(error, MADArchiveErrorWriteFailed,
		@"Could not reserve a private staging directory.", nil);
	return NO;
}

#pragma mark - Requirements

/// Reads the requirements record in the extracted wrapper at `wrapperPath` and
/// checks every required capability against this build.
static BOOL MADCheckRequirementsAtPath(NSString *wrapperPath, NSError * __autoreleasing *error) {
	NSDictionary *record = MADFileSystemDictionaryWithContentsOfFile(
		[wrapperPath stringByAppendingPathComponent: [MADURLFactory archiveRequirementsFileName]]);
	if (record == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: MADFileFormatErrorDomain code: 2 userInfo: @{
				NSLocalizedDescriptionKey:
					NSLocalizedString(@"This document requires capabilities this build cannot read (its requirements record is missing). Upgrade MAD Designer to open it.", @"Requirements record missing error.") }];
		}
		return NO;
	}
	NSDictionary *dictionary = [record isKindOfClass:[NSDictionary class]] ? (NSDictionary *)record : nil;
	id format = dictionary[@"format"];
	NSArray *required = dictionary[@"requiredCapabilities"];
	BOOL formatValid = NO;
	if ([format isKindOfClass:[NSNumber class]] && ![format isKindOfClass:[NSString class]]) {
		BOOL isBoolean = MADNumberIsBoolean((NSNumber *)format);
		formatValid = !isBoolean && [(NSNumber *)format longLongValue] == 1 &&
			(double)[(NSNumber *)format longLongValue] == [(NSNumber *)format doubleValue];
	}
	BOOL capabilitiesValid = [required isKindOfClass:[NSArray class]] && required.count > 0;
	if (!formatValid || !capabilitiesValid) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: MADFileFormatErrorDomain code: 3 userInfo: @{
				NSLocalizedDescriptionKey:
					NSLocalizedString(@"This document's requirements record is malformed. Upgrade MAD Designer to open it.", @"Requirements record malformed error.") }];
		}
		return NO;
	}
	for (id capability in required) {
		if (![capability isKindOfClass:[NSString class]]) {
			if (error != NULL) {
				*error = [NSError errorWithDomain: MADFileFormatErrorDomain code: 3 userInfo: @{
					NSLocalizedDescriptionKey:
						NSLocalizedString(@"This document's requirements record is malformed. Upgrade MAD Designer to open it.", @"Requirements record malformed error.") }];
			}
			return NO;
		}
		if (!MADEngineSupportsCapability(capability)) {
			if (error != NULL) {
				*error = [NSError errorWithDomain: MADFileFormatErrorDomain code: 4 userInfo: @{
					NSLocalizedDescriptionKey: [[NSString alloc] initWithFormat:
						@"This document requires the %@ capability, which this version of MAD Designer does not support. Upgrade MAD Designer to open it.", capability] }];
			}
			return NO;
		}
	}
	return YES;
}

#pragma mark - Legacy NSFileWrapper fallback

/// Writes the children of a legacy serialized NSFileWrapper into the private
/// staging directory.  Names are validated, links and unknown entry kinds are
/// refused, and duplicates collide before anything reaches the destination.
static BOOL MADWriteLegacyWrapper(NSFileWrapper *wrapper, NSString *directoryPath,
								  NSString *relativePrefix,
								  NSMutableSet<NSString *> *seen,
								  NSError * __autoreleasing *error) {
	NSDictionary *children = wrapper.fileWrappers;
	NSArray<NSString *> *keys = [[children allKeys] sortedArrayUsingSelector: @selector(compare:)];
	for (NSString *key in keys) {
		NSFileWrapper *child = children[key];
		NSString *name = child.preferredFilename ?: key;
		if (name.length == 0 || [name isEqualToString: @"."] || [name isEqualToString: @".."] ||
			[name rangeOfString: @"/"].location != NSNotFound ||
			[name rangeOfString: @"\\"].location != NSNotFound) {
			MADArchiveAssignError(error, MADArchiveErrorUnsupportedContent,
				[NSString stringWithFormat: @"The legacy document contains an invalid member name: %@.", name], nil);
			return NO;
		}
		NSString *relative = relativePrefix.length > 0
			? [relativePrefix stringByAppendingPathComponent: name] : name;
		char *reason = NULL;
		if (mad_archive_validate_member_path(relative.UTF8String, &reason) != ARCHIVE_OK) {
			NSString *text = MADTakeReason(&reason) ?: @"invalid member path";
			MADArchiveAssignError(error, MADArchiveErrorUnsupportedContent, text, nil);
			return NO;
		}
#if defined(_WIN32)
		NSString *seenKey = relative.lowercaseString;
#else
		NSString *seenKey = relative;
#endif
		if ([seen containsObject: seenKey]) {
			MADArchiveAssignError(error, MADArchiveErrorInvalidArchive,
				[NSString stringWithFormat: @"The legacy document contains the member '%@' twice.", relative], nil);
			return NO;
		}
		[seen addObject: seenKey];
		NSString *targetPath = [directoryPath stringByAppendingPathComponent: relative];
		if (MADFileSystemPathExists(targetPath, NULL)) {
			MADArchiveAssignError(error, MADArchiveErrorInvalidArchive,
				[NSString stringWithFormat: @"The legacy member '%@' collides with existing content.", relative], nil);
			return NO;
		}
		if (child.isDirectory) {
			NSError *createError = nil;
#if defined(_WIN32)
			BOOL createdDir = MADWinCreatePrivateDirectory(targetPath, &createError);
#else
			NSDictionary *privateAttributes = @{ NSFilePosixPermissions: @0700 };
			BOOL createdDir = MADFileSystemCreateDirectoryAtPath(targetPath, NO, privateAttributes, &createError);
#endif
			if (!createdDir) {
				MADArchiveAssignError(error, MADArchiveErrorWriteFailed,
					[NSString stringWithFormat: @"Could not create '%@': %@", targetPath,
						createError.localizedDescription ?: @"unknown error"], createError);
				return NO;
			}
			if (!MADWriteLegacyWrapper(child, directoryPath, relative, seen, error)) return NO;
		} else if (child.isSymbolicLink || !child.isRegularFile) {
			MADArchiveAssignError(error, MADArchiveErrorUnsupportedContent,
				[NSString stringWithFormat: @"The legacy document member '%@' is not a regular file or directory.", relative], nil);
			return NO;
		} else {
			NSData *contents = child.regularFileContents;
			if (contents == nil) {
				MADArchiveAssignError(error, MADArchiveErrorUnsupportedContent,
					[NSString stringWithFormat: @"The legacy document member '%@' is not a regular file or directory.", relative], nil);
				return NO;
			}
			NSError *writeError = nil;
			// Legacy extraction writes report content; establish owner privacy
			// before the bytes are written (0600 / private Windows DACL).
			if (!MADFileSystemWriteDataAtomicallyToPathWithPrivacy(targetPath, contents,
																   MADFileSystemWritePrivacyOwnerOnly, &writeError)) {
				MADArchiveAssignError(error, MADArchiveErrorWriteFailed,
					[NSString stringWithFormat: @"Could not write '%@': %@", targetPath,
						writeError.localizedDescription ?: @"unknown error"], writeError);
				return NO;
			}
		}
	}
	return YES;
}

static BOOL MADWriteLegacyArchive(NSString *archivePath, NSString *stagingPath,
								  NSError * __autoreleasing *error) {
	NSData *data = MADFileSystemReadDataAtPath(archivePath, NULL);
	if (data == nil) {
		MADArchiveAssignError(error, MADArchiveErrorInvalidArchive,
			[NSString stringWithFormat: @"The legacy document '%@' could not be read.",
				archivePath.lastPathComponent], nil);
		return NO;
	}
	BOOL success = NO;
	@try {
		NSFileWrapper *wrapper = [[NSFileWrapper alloc] initWithSerializedRepresentation: data];
		if (wrapper == nil || !wrapper.isDirectory || wrapper.fileWrappers.count == 0) {
			MADArchiveAssignError(error, MADArchiveErrorInvalidArchive,
				[NSString stringWithFormat: @"'%@' is not a readable MAD document archive.",
					archivePath.lastPathComponent], nil);
			return NO;
		}
		NSMutableSet<NSString *> *seen = [NSMutableSet set];
		success = MADWriteLegacyWrapper(wrapper, stagingPath, @"", seen, error);
	} @catch (NSException *exception) {
		MADArchiveAssignError(error, MADArchiveErrorInvalidArchive,
			[NSString stringWithFormat: @"The legacy document '%@' is malformed: %@",
				archivePath.lastPathComponent, exception.reason ?: @"parse failed"], nil);
		success = NO;
	}
	return success;
}

#pragma mark - Destination replacement

#if defined(DEBUG) && DEBUG
/// Test-only fault injection for the window between the two replacement moves.
/// The seam is compiled only when DEBUG is enabled (the Apple Debug test build,
/// and the repository's Linux/Windows developer builds); Release builds omit it.
/// It is armed only by an explicit MADArchiveManagerSetTestReplacementFault call
/// from a test harness and never reads the environment or process configuration.
static NSString *MADArchiveInjectedReplacementFault;

void MADArchiveManagerSetTestReplacementFault(NSString * _Nullable fault);

void MADArchiveManagerSetTestReplacementFault(NSString * _Nullable fault) {
	MADArchiveInjectedReplacementFault = [fault copy];
}

static NSString *MADArchiveTestReplacementFault(void) {
	return MADArchiveInjectedReplacementFault;
}
#else
static NSString *MADArchiveTestReplacementFault(void) {
	return nil;
}
#endif

/// Installs `stagingPath` at `destinationPath` by moving an existing destination
/// aside and then moving the staged directory into place.  These are two ordinary
/// renames, not one atomic directory exchange: an interruption between them can
/// leave the old directory at a `.mbk-*` sibling and the destination absent.
/// The destination is a disposable extracted working directory (the caller
/// regenerates it from the durable archive), never the saved `.mad` file; the
/// archive's own save path is the separate atomic file replacement.  A reported
/// install failure restores the previous directory; the test-only injected
/// interruption models abrupt termination between the renames.  The previous
/// directory is deleted only after the new one is in place.
static BOOL MADReplaceDirectory(NSString *stagingPath, NSString *destinationPath,
								NSError * __autoreleasing *error) {
	if (MADFileSystemPathExists(destinationPath, NULL)) {
		NSString *parent = destinationPath.stringByDeletingLastPathComponent;
		NSURL *parentURL = [NSURL fileURLWithPath:parent isDirectory:YES];
		NSString *backupPath = MADArchiveFreeStagingPath(parentURL, ^NSURL *(NSString *token) {
			return [MADURLFactory newArchiveBackupStagingURLInDirectory:parentURL identifier:token];
		});
		if (backupPath == nil) {
			MADArchiveAssignError(error, MADArchiveErrorWriteFailed,
				@"Could not reserve a backup name for the existing document.", nil);
			return NO;
		}
		if (!MADMovePath(destinationPath, backupPath, error)) return NO;
		NSString *fault = MADArchiveTestReplacementFault();
		if ([fault isEqualToString: @"interrupt-between-moves"]) {
			// Simulate sudden termination after the destination was moved aside:
			// leave the backup in place and do not restore or install staging.
			MADArchiveAssignError(error, MADArchiveErrorWriteFailed,
				@"Injected interruption between archive replacement moves.", nil);
			return NO;
		}
		NSError *installError = nil;
		BOOL installFailed = [fault isEqualToString: @"fail-install"];
		if (installFailed || !MADMovePath(stagingPath, destinationPath, &installError)) {
			if (installFailed) {
				MADArchiveAssignError(&installError, MADArchiveErrorWriteFailed,
					@"Injected staging move failure.", nil);
			}
			NSError *restoreError = nil;
			if (!MADMovePath(backupPath, destinationPath, &restoreError)) {
				os_log_error(OS_LOG_DEFAULT, "Archive install failed and the previous document could not be restored: %s",
					(restoreError.localizedDescription ?: @"unknown error").UTF8String);
				MADArchiveAssignError(error, MADArchiveErrorWriteFailed,
					[NSString stringWithFormat: @"The new document could not be installed (%@) and the previous document remains at '%@'.",
						installError.localizedDescription ?: @"unknown error", backupPath], restoreError);
			} else if (error != NULL && installError != nil) {
				*error = installError;
			}
			return NO;
		}
		NSError *removeError = nil;
		if (!MADFileSystemRemoveItemAtPath(backupPath, &removeError)) {
			os_log_error(OS_LOG_DEFAULT, "The new document was installed, but its previous copy at %s could not be removed: %s",
				backupPath.UTF8String, (removeError.localizedDescription ?: @"unknown error").UTF8String);
		}
		return YES;
	}
	return MADMovePath(stagingPath, destinationPath, error);
}

#if !defined(_WIN32)
static void MADMakeTreeRemovable(NSString *path) {
	NSDictionary *attributes = MADFileSystemAttributesAtPath(path);
	if (attributes == nil) return;
	chmod(path.fileSystemRepresentation, 0700);
	if ([attributes[NSFileType] isEqualToString: NSFileTypeDirectory]) {
		for (NSString *child in MADFileSystemContentsOfDirectoryAtPath(path, NULL)) {
			MADMakeTreeRemovable([path stringByAppendingPathComponent: child]);
		}
	}
}
#endif

static void MADRemoveStagingTree(NSString *path) {
	if (path == nil) return;
#if !defined(_WIN32)
	MADMakeTreeRemovable(path);
#endif
	MADFileSystemRemoveItemAtPath(path, NULL);
}

static BOOL MADUnarchiveIntoDestination(NSString *archivePath, long long headerOffset,
										BOOL hasHeader, BOOL requiresRequirements,
										NSString *destinationPath,
										NSError * __autoreleasing *error) {
	NSString *parent = destinationPath.stringByDeletingLastPathComponent;
	NSMutableArray<NSString *> *createdParents = [NSMutableArray array];
	if (!MADPrepareDirectory(parent, createdParents, error)) return NO;

	NSString *stagingPath = nil;
	if (!MADMakeStagingDirectory(parent, &stagingPath, error)) {
		MADRemoveCreatedDirectories(createdParents);
		return NO;
	}

	char *sourceC = MADCopySourcePath(archivePath);
	char *rootC = MADCopySourcePath(stagingPath);
	char *reason = NULL;
	BOOL extracted = NO;
	NSString *failureMessage = nil;
	if (sourceC == NULL || rootC == NULL) {
		failureMessage = @"Memory for the archive paths could not be allocated.";
	} else {
		int status = mad_extract_root(sourceC, rootC, headerOffset, &reason);
		extracted = (status == ARCHIVE_OK);
		if (extracted) {
			free(reason);
			reason = NULL;
		}
	}
	if (!extracted && !hasHeader && sourceC != NULL) {
		NSString *modernReason = MADTakeReason(&reason) ?:
			@"the archive is not a readable bzip2 tar stream";
		free(rootC);
		rootC = NULL;
		MADRemoveStagingTree(stagingPath);
		stagingPath = nil;
		NSError *stageError = nil;
		if (!MADMakeStagingDirectory(parent, &stagingPath, &stageError)) {
			free(sourceC);
			MADRemoveCreatedDirectories(createdParents);
			if (error != NULL) *error = stageError;
			return NO;
		}
		rootC = MADCopySourcePath(stagingPath);
		NSError *legacyError = nil;
		if (rootC != NULL && MADWriteLegacyArchive(archivePath, stagingPath, &legacyError)) {
			extracted = YES;
		} else {
			extracted = NO;
			failureMessage = [NSString stringWithFormat:
				@"'%@' is not a readable MAD document archive (%@; legacy format: %@).",
				archivePath.lastPathComponent, modernReason,
				legacyError.localizedDescription ?: failureMessage ?: @"unreadable"];
		}
	} else if (!extracted) {
		NSString *modernReason = MADTakeReason(&reason) ?:
			@"the archive is truncated, corrupt or uses an unsupported entry type";
		failureMessage = [NSString stringWithFormat:
			@"'%@' could not be read: %@", archivePath.lastPathComponent, modernReason];
	}
	free(reason);
	free(sourceC);
	free(rootC);

	if (!extracted) {
		if (stagingPath != nil) MADRemoveStagingTree(stagingPath);
		MADRemoveCreatedDirectories(createdParents);
		MADArchiveAssignError(error, MADArchiveErrorInvalidArchive,
			failureMessage ?: @"The document archive could not be read.", nil);
		return NO;
	}

	if (requiresRequirements) {
		NSError *requirementsError = nil;
		if (!MADCheckRequirementsAtPath(stagingPath, &requirementsError)) {
			MADRemoveStagingTree(stagingPath);
			MADRemoveCreatedDirectories(createdParents);
			if (error != NULL) {
				*error = requirementsError ?: [NSError errorWithDomain: MADFileFormatErrorDomain
																   code: 4
															   userInfo: @{ NSLocalizedDescriptionKey:
					NSLocalizedString(@"This document requires capabilities this build does not support. Upgrade MAD Designer to open it.", @"Archive requirements error when checking a staged archive.") }];
			}
			return NO;
		}
	}

	NSError *installError = nil;
	if (!MADReplaceDirectory(stagingPath, destinationPath, &installError)) {
		MADRemoveStagingTree(stagingPath);
		MADRemoveCreatedDirectories(createdParents);
		if (error != NULL) {
			*error = installError ?: [NSError errorWithDomain: MADArchiveErrorDomain
														  code: MADArchiveErrorWriteFailed
													  userInfo: @{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The document could not be installed at its destination.", @"Archive error when the extracted document cannot replace the destination.") }];
		}
		return NO;
	}
	return YES;
}

#pragma mark - Writing

/// Opens the archive's output file with the platform's widest path API.
/// libarchive's narrow form converts the name through the current code page on
/// Windows, so a Unicode document path fails there; the wide form takes the
/// UTF-8 path converted explicitly.
static int MADArchiveOpenOutput(struct archive *archive, NSURL *url) {
#if defined(_WIN32)
	wchar_t *wide = MADWinLongPathCopy(url.path);
	if (wide == NULL) return ARCHIVE_FATAL;
	int result = archive_write_open_filename_w(archive, wide);
	free(wide);
	return result;
#else
	return archive_write_open_filename(archive, url.path.fileSystemRepresentation);
#endif
}

// The old walk skipped hidden members (NSDirectoryEnumerationSkipsHiddenFiles) and
// this one keeps that: docs/project/MAD_FORMAT.md §6 H4 records that a hidden member is dropped
// silently, which is a hazard to be decided, not a behaviour to change by rewriting
// the walk.
static int mad_path_is_hidden(NSString *relativePath) {
	for (NSString *component in relativePath.pathComponents) {
		if ([component hasPrefix: @"."]) return 1;
	}
	return 0;
}

static int MADWriteArchiveBody(NSURL *outURL, NSURL *filewrapper, int reproducible) {
	int r = 0;
	struct archive *archive = archive_write_new();
	if (archive == NULL) return ARCHIVE_FATAL;

	if ((r = archive_write_set_format_pax_restricted(archive)) != ARCHIVE_OK) {
		os_log_error(OS_LOG_DEFAULT, "Error: archive_write_set_format_pax_restricted() returned %d: %s.",
					 r, archive_error_string(archive) ?: "no error string");
		archive_write_free(archive);
		return r;
	}

	if ((r = archive_write_add_filter_bzip2(archive)) != ARCHIVE_OK) {
		os_log_error(OS_LOG_DEFAULT, "Error: archive_write_add_filter_bzip2() returned %d: %s.",
					 r, archive_error_string(archive) ?: "no error string");
		archive_write_free(archive);
		return r;
	}

	// A failed open leaves the archive in its new state.  Carrying on writes every
	// member into that state and fails every time; on Apple that error storm has
	// taken the caller down (a document save whose directory was removed while the
	// save was still pending).  Stop here and report the failure instead.
	if ((r = MADArchiveOpenOutput(archive, outURL)) != ARCHIVE_OK) {
		os_log_error(OS_LOG_DEFAULT, "Error: archive_write_open_filename() returned %d: %s.",
					 r, archive_error_string(archive) ?: "no error string");
		archive_write_free(archive);
		return r;
	}

	// The members are the files below the directory, named by their paths relative to
	// it, and they are read with -subpathsAtPath: rather than a URL enumerator:
	// GNUstep's -enumeratorAtURL: yields URLs with the containing directory stripped,
	// which is what used to send the old walk-up loop to "/" and never let it return
	// (docs/project/registers/BUGS.md, the byte-identity entry; Linux/README.md).
	NSString *basePath = filewrapper.path;
	NSMutableArray <NSString *> *relativePaths = [NSMutableArray array];
	NSArray<NSString *> *discovered = MADFileSystemSubpathsAtPath(basePath);
	int archive_status;
	BOOL failed = NO;
	if (discovered == nil) {
		os_log_error(OS_LOG_DEFAULT, "Error: the archive source directory could not be listed.");
		r = ARCHIVE_FATAL;
		failed = YES;
	} else {
		for (NSString *relativePath in discovered) {
			if (!mad_path_is_hidden(relativePath)) {
				[relativePaths addObject: relativePath];
			}
		}
	}

	// A reproducible archive walks its members in one order.  The enumerator's is the
	// filesystem's, and two filesystems do not have to agree on it.
	if (reproducible) {
		[relativePaths sortUsingSelector: @selector(compare:)];
	}

	for (NSString *relativePath in relativePaths) {
		NSString *absolutePath = [basePath stringByAppendingPathComponent: relativePath];

		// UTF8String, not -fileSystemRepresentation: GNUstep's NSString spelling
		// returns GSNativeChar (UTF-16) on Windows, which strdup would truncate at
		// the first NUL.  Windows-only; the Apple/Linux spelling is unchanged.
#if defined(_WIN32)
		char *source_filepath_fsr = strdup(absolutePath.UTF8String);
		char *source_path_relative_fsr = strdup(relativePath.UTF8String);
#else
		char *source_filepath_fsr = strdup(absolutePath.fileSystemRepresentation);
		char *source_path_relative_fsr = strdup(relativePath.fileSystemRepresentation);
#endif
		if (source_filepath_fsr == NULL || source_path_relative_fsr == NULL) {
			r = ARCHIVE_FATAL;
			failed = YES;
		} else if ((archive_status = mad_archive_write_file(archive, source_filepath_fsr,
														 source_path_relative_fsr, reproducible)) < 0) {
			os_log_error(OS_LOG_DEFAULT, "Error %d in archive.", archive_status);
			r = archive_status;
			failed = YES;
		}
		free(source_path_relative_fsr); free(source_filepath_fsr);
		if (failed) break;
	}

	int closeStatus = archive_write_close(archive);
	if (!failed && closeStatus != ARCHIVE_OK) {
		os_log_error(OS_LOG_DEFAULT, "Error closing archive (%d): %s", closeStatus,
					 archive_error_string(archive) ?: "no error string");
		r = closeStatus;
		failed = YES;
	}
	int freeStatus = archive_write_free(archive);
	if (!failed && freeStatus != ARCHIVE_OK) {
		r = freeStatus;
	}
	return r;
}

/// libarchive's pax writer converts pathnames through the current locale.
/// Under the C/POSIX locale a UTF-8 member name fails or aborts, so the write
/// runs under a thread-local UTF-8 locale and the caller's locale is restored.
int write_archive(NSURL *outURL, NSURL *filewrapper, int reproducible) {
#if defined(_WIN32)
	int previousMode = _configthreadlocale(_ENABLE_PER_THREAD_LOCALE);
	const char *current = setlocale(LC_CTYPE, NULL);
	char *saved = current ? _strdup(current) : NULL;
	BOOL changed = setlocale(LC_CTYPE, ".UTF-8") != NULL;
	int result = MADWriteArchiveBody(outURL, filewrapper, reproducible);
	if (changed && saved != NULL) setlocale(LC_CTYPE, saved);
	free(saved);
	if (previousMode != -1) _configthreadlocale(previousMode);
	return result;
#else
	locale_t utf8Locale = newlocale(LC_CTYPE_MASK, "C.UTF-8", (locale_t)0);
	if (utf8Locale == (locale_t)0) utf8Locale = newlocale(LC_CTYPE_MASK, "C.utf8", (locale_t)0);
	if (utf8Locale == (locale_t)0) utf8Locale = newlocale(LC_CTYPE_MASK, "en_US.UTF-8", (locale_t)0);
	if (utf8Locale == (locale_t)0) utf8Locale = newlocale(LC_CTYPE_MASK, "UTF-8", (locale_t)0);
	if (utf8Locale == (locale_t)0) return MADWriteArchiveBody(outURL, filewrapper, reproducible);
	locale_t previousLocale = uselocale(utf8Locale);
	int result = MADWriteArchiveBody(outURL, filewrapper, reproducible);
	if (previousLocale != (locale_t)0) uselocale(previousLocale);
	freelocale(utf8Locale);
	return result;
#endif
}

@interface MADArchiveManager ()

	@property (nonatomic, copy) NSURL *filewrapper;
	@property (nonatomic, copy) NSURL *archive;

@end

@implementation MADArchiveManager

- (instancetype)initWithFileWrapperURL:(NSURL *)fileWrapper archiveURL:(NSURL *)archive {
	if (self = [super init]) {
		_filewrapper = fileWrapper.copy;
		_archive = archive.copy;
	}
	return self;
}

#pragma mark - Required capabilities

/// Writes the versioned requirements record into the guts directory, so the
/// archive walk carries it like any other member.
- (BOOL)writeRequirementsRecordWithError:(NSError * __autoreleasing *)error {
	NSString *wrapperPath = MADResolvePath(self.filewrapper.path);
	if (wrapperPath.length == 0) {
		MADArchiveAssignError(error, MADArchiveErrorInvalidInput,
			@"The document working directory has no readable path.", nil);
		return NO;
	}
	NSMutableArray *requiredCapabilities = [NSMutableArray array];
	if (self.composed) [requiredCapabilities addObject: MADDocumentCapabilityQueryComposition];
	if (self.madql) [requiredCapabilities addObject: MADDocumentCapabilityMADQL];
	if (self.madqlExtended) [requiredCapabilities addObject: MADDocumentCapabilityMADQLExtended];
	if (self.fieldImage) [requiredCapabilities addObject: MADDocumentCapabilityFieldImagePNG];
	if (self.canonicalBarcode) [requiredCapabilities addObject: MADDocumentCapabilityCanonicalBarcode];
	NSDictionary *record = @{ @"format": @1,
							  @"requiredCapabilities": [requiredCapabilities copy] };
	NSString *path = [wrapperPath stringByAppendingPathComponent: [MADURLFactory archiveRequirementsFileName]];
	NSError *serializationError = nil;
	NSData *plist = [NSPropertyListSerialization dataWithPropertyList: record
															   format: NSPropertyListXMLFormat_v1_0
															  options: 0
																error: &serializationError];
	if (plist == nil || !MADFileSystemWriteDataAtomicallyToPathWithPrivacy(path, plist, MADFileSystemWritePrivacyOwnerOnly, &serializationError)) {
		MADArchiveAssignError(error, MADArchiveErrorWriteFailed,
			@"The document's requirements record could not be written.", serializationError);
		return NO;
	}
	return YES;
}

/// Reads the requirements record in the (already-extracted) file wrapper and
/// checks every required capability against this build.  A missing or malformed
/// record, or an unknown required capability, fills `error`.  Called by
/// -unarchiveWithError: for a 1.1 container.
- (BOOL)checkRequirementsWithError:(NSError * __autoreleasing *)error {
	NSString *wrapperPath = MADResolvePath(self.filewrapper.path);
	if (wrapperPath.length == 0) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: MADFileFormatErrorDomain code: 2 userInfo: @{
				NSLocalizedDescriptionKey:
					NSLocalizedString(@"This document requires capabilities this build cannot read (its requirements record is missing). Upgrade MAD Designer to open it.", @"Requirements record missing error.") }];
		}
		return NO;
	}
	return MADCheckRequirementsAtPath(wrapperPath, error);
}

- (BOOL)archive:(BOOL)overwrite {
	return [self archive: overwrite error: NULL];
}

- (BOOL)archive:(BOOL)overwrite error:(NSError * __autoreleasing *)error {
	(void)overwrite;
	if (error != NULL) *error = nil;

	NSString *wrapperPath = MADResolvePath(self.filewrapper.path);
	NSString *archivePath = MADResolvePath(self.archive.path);
	if (wrapperPath.length == 0 || archivePath.length == 0) {
		MADArchiveAssignError(error, MADArchiveErrorInvalidInput,
			@"The document working or archive path is empty.", nil);
		return NO;
	}
	BOOL isDirectory = NO;
	if (!MADFileSystemPathExists(wrapperPath, &isDirectory) || !isDirectory) {
		MADArchiveAssignError(error, MADArchiveErrorWriteFailed,
			[NSString stringWithFormat: @"The document working directory '%@' is missing.",
				wrapperPath.lastPathComponent], nil);
		return NO;
	}
	NSString *parent = archivePath.stringByDeletingLastPathComponent;
	BOOL parentIsDirectory = NO;
	if (parent.length == 0 || !MADFileSystemPathExists(parent, &parentIsDirectory) ||
		!parentIsDirectory) {
		MADArchiveAssignError(error, MADArchiveErrorWriteFailed,
			[NSString stringWithFormat: @"The directory for '%@' is missing.",
				archivePath.lastPathComponent], nil);
		return NO;
	}

	// A composed document carries a requirements record and a 1.1 header; an
	// ordinary one is 1.0 and must not carry a stale record left from an earlier
	// composed save.
	NSString *requirementsPath = [wrapperPath stringByAppendingPathComponent: [MADURLFactory archiveRequirementsFileName]];
	if (self.composed || self.madql || self.madqlExtended || self.fieldImage || self.canonicalBarcode) {
		NSError *requirementsError = nil;
		if (![self writeRequirementsRecordWithError: &requirementsError]) {
			if (error != NULL) *error = requirementsError;
			return NO;
		}
	} else if (MADFileSystemPathExists(requirementsPath, NULL)) {
		NSError *removeError = nil;
		if (!MADFileSystemRemoveItemAtPath(requirementsPath, &removeError)) {
			MADArchiveAssignError(error, MADArchiveErrorWriteFailed,
				[NSString stringWithFormat: @"A stale requirements record could not be removed: %@",
					removeError.localizedDescription ?: @"unknown error"], removeError);
			return NO;
		}
	}

	NSURL *parentURL = [NSURL fileURLWithPath:parent isDirectory:YES];
	NSString *bodyPath = MADArchiveFreeStagingPath(parentURL, ^NSURL *(NSString *token) {
		return [MADURLFactory newArchiveBodyStagingURLInDirectory:parentURL identifier:token];
	});
	NSString *stagePath = nil;
	for (int attempt = 0; attempt < 32 && stagePath == nil; attempt++) {
		NSString *candidate = MADArchiveFreeStagingPath(parentURL, ^NSURL *(NSString *token) {
			return [MADURLFactory newArchiveOutputStagingURLInDirectory:parentURL identifier:token];
		});
		if (candidate != nil && ![candidate isEqualToString:bodyPath]) stagePath = candidate;
	}
	if (bodyPath == nil || stagePath == nil) {
		MADArchiveAssignError(error, MADArchiveErrorWriteFailed,
			@"Could not reserve temporary archive names.", nil);
		return NO;
	}
	NSURL *wrapperURL = [NSURL fileURLWithPath: wrapperPath isDirectory: YES];
	NSURL *bodyURL = [NSURL fileURLWithPath: bodyPath isDirectory: NO];
	int status = write_archive(bodyURL, wrapperURL, self.reproducible);
	if (status != ARCHIVE_OK) {
		MADFileSystemRemoveItemAtPath(bodyPath, NULL);
		MADFileSystemRemoveItemAtPath(stagePath, NULL);
		MADArchiveAssignError(error, MADArchiveErrorWriteFailed,
			[NSString stringWithFormat: @"Could not write the document archive body (status %d).", status], nil);
		return NO;
	}

	uint16_t minorVersion = (self.composed || self.madql || self.madqlExtended ||
							 self.fieldImage || self.canonicalBarcode)
		? MADFileFormatCompositionMinorVersion : MADFileFormatMinorVersion;
	NSData *header = MADFileFormatHeader(self.checkpointed, minorVersion);
	char *archiveC = MADCopySourcePath(archivePath);
	char *bodyC = MADCopySourcePath(bodyPath);
	char *stageC = MADCopySourcePath(stagePath);
	char *reason = NULL;
	int writeStatus = ARCHIVE_FAILED;
	if (archiveC != NULL && bodyC != NULL && stageC != NULL) {
		writeStatus = mad_write_archive_file(archiveC, bodyC, header.bytes, header.length,
											 stageC, &reason);
	}
	NSString *reasonText = MADTakeReason(&reason);
	free(archiveC);
	free(bodyC);
	free(stageC);
	MADFileSystemRemoveItemAtPath(bodyPath, NULL);
	if (writeStatus != ARCHIVE_OK) {
		MADFileSystemRemoveItemAtPath(stagePath, NULL);
		MADArchiveAssignError(error, MADArchiveErrorWriteFailed,
			[NSString stringWithFormat: @"Could not write the document '%@'%@.",
				archivePath.lastPathComponent,
				reasonText.length > 0 ? [@" — " stringByAppendingString: reasonText] : @""], nil);
		return NO;
	}
	return YES;
}

- (BOOL)unarchive {
	return [self unarchiveWithError: NULL];
}

- (BOOL)unarchiveWithError:(NSError * __autoreleasing *)error {
	if (error != NULL) *error = nil;

	NSString *archivePath = MADResolvePath(self.archive.path);
	if (archivePath.length == 0) {
		MADArchiveAssignError(error, MADArchiveErrorInvalidInput,
			@"The document archive path is empty.", nil);
		return NO;
	}
	BOOL isDirectory = NO;
	if (!MADFileSystemPathExists(archivePath, &isDirectory) || isDirectory) {
		MADArchiveAssignError(error, MADArchiveErrorUnreadable,
			[NSString stringWithFormat: @"The document '%@' is missing or is not a file.",
				archivePath.lastPathComponent], nil);
		return NO;
	}

	// Refuse a newer container before any extraction.  A v0 document has no
	// header and is accepted; a 1.x newer than this build is not.
	NSURL *archiveURL = [NSURL fileURLWithPath: archivePath isDirectory: NO];
	NSError *headerError = nil;
	NSData *header = MADFileFormatReadHeaderAtURL(archiveURL, &headerError);
	if (header == nil) {
		if (error != NULL) {
			*error = headerError ?: [NSError errorWithDomain: MADArchiveErrorDomain
													   code: MADArchiveErrorUnreadable
												   userInfo: @{ NSLocalizedDescriptionKey:
				[NSString stringWithFormat: @"The document '%@' could not be opened.",
					archivePath.lastPathComponent] }];
		}
		return NO;
	}
	if (!MADFileFormatHeaderIsSupported(header.bytes, header.length, error)) return NO;

	const uint8_t *bytes = header.bytes;
	BOOL hasHeader = header.length >= MADFileFormatHeaderLength &&
		memcmp(bytes, MADFileFormatMagic, 8) == 0;
	uint16_t minorVersion = hasHeader
		? (uint16_t)(bytes[10] | (((uint16_t)bytes[11]) << 8)) : 0;
	long long headerOffset = hasHeader ? (long long)MADFileFormatHeaderLength : 0;
	BOOL requiresRequirements = hasHeader &&
		minorVersion == MADFileFormatCompositionMinorVersion;

	NSString *destinationPath = MADResolvePath(self.filewrapper.path);
	NSString *destinationParent = destinationPath.stringByDeletingLastPathComponent;
	if (destinationPath.length == 0 || [destinationPath isEqualToString: @"/"] ||
		[destinationParent isEqualToString: destinationPath]) {
		MADArchiveAssignError(error, MADArchiveErrorInvalidInput,
			@"The document destination directory is invalid.", nil);
		return NO;
	}
	NSDictionary *destinationAttributes = MADFileSystemAttributesAtPath(destinationPath);
	if (destinationAttributes != nil) {
		NSString *type = destinationAttributes[NSFileType];
		if ([type isEqualToString: NSFileTypeSymbolicLink] ||
			! [type isEqualToString: NSFileTypeDirectory]) {
			MADArchiveAssignError(error, MADArchiveErrorInvalidInput,
				[NSString stringWithFormat: @"The document destination '%@' is not a directory.",
					destinationPath.lastPathComponent], nil);
			return NO;
		}
	}

	return MADUnarchiveIntoDestination(archivePath, headerOffset, hasHeader,
									  requiresRequirements, destinationPath, error);
}

@end
