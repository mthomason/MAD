//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADDocumentStore.m
//  MAD
//
//  See MADDocumentStore.h.  The code here is MADocument's, moved: the document's
//  init built these URLs, -openPortableStoreWithError: opened the store and
//  -cachedFilesDirectory named the cache, and the headless document needs all three
//  to be the same three.
//

#import "MADDocumentStore.h"

#import "MADStore.h"
#import "RptqStoreContext.h"
#import "MADLegacyStoreConversion.h"
#import "MADConstants.h"

#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/MADPrivateStorage.h>
#import <MADFoundation/MADTemporaryWorkspace.h>
#import <MADFoundation/madlog.h>

#import <Foundation/NSData.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSString.h>
#import <Foundation/NSURL.h>
#include <stdint.h>
#include <string.h>

#if defined(_WIN32)
#include <stdlib.h>
#include <windows.h>
#else
#include <limits.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

static NSString * const MADDocumentStoreContentDirectory	= @"StoreContent";
static NSString * const MADDocumentStoreFileName			= @"store.sqlite";

@interface MADDocumentStore ()
@property (nonatomic, copy, readwrite) NSURL *documentURL;
@property (nonatomic, copy, readwrite) NSURL *gutsURL;
@property (nonatomic, copy, readwrite) NSURL *metadataURL;
@property (nonatomic, strong, nullable) MADTemporaryWorkspace *ownedWorkspace;
@end

@implementation MADDocumentStore

+ (instancetype)storeForDocumentURL:(NSURL *)documentURL gutsURL:(NSURL *)gutsURL {
	MADDocumentStore *store = [[self alloc] init];
	store.documentURL = documentURL;
	store.gutsURL = gutsURL;
	store.metadataURL = [gutsURL URLByAppendingPathComponent: @"meta.plist"];
	return store;
}

+ (nullable instancetype)storeForDocumentURL:(NSURL *)documentURL {
	MADTemporaryWorkspace *workspace = [MADTemporaryWorkspace workspaceWithPurpose:@"document" error:NULL];
	if (workspace == nil) return nil;
	// The workspace is the stable owned container; the guts directory is a
	// child so archive replacement (extraction installs a new directory at the
	// guts path) never replaces the workspace identity itself.
	NSURL *gutsURL = [workspace.URL URLByAppendingPathComponent:@"WorkingCopy" isDirectory:YES];
	MADDocumentStore *store = [self storeForDocumentURL: documentURL gutsURL: gutsURL];
	store.ownedWorkspace = workspace;
	return store;
}

- (void)dealloc {
	[self close];
	[_ownedWorkspace relinquishWithError:NULL];
}

- (BOOL)ensureWorkingDirectoryWithError:(NSError * __autoreleasing *)error {
	if (self.ownedWorkspace != nil) {
		if (![self.ownedWorkspace ensureDirectoryWithError:error]) return NO;
	}
	if (![MADPrivateStorage prepareManagedDirectoryAtURL:self.gutsURL
										   createIfMissing:YES
													 error:error]) {
		return NO;
	}
	NSURL *contentDirectory = [self.gutsURL URLByAppendingPathComponent: MADDocumentStoreContentDirectory isDirectory: YES];
	return [MADPrivateStorage prepareManagedDirectoryAtURL:contentDirectory
										   createIfMissing:YES
													 error:error];
}

- (BOOL)clearWorkingCopyContentsWithError:(NSError * __autoreleasing *)error {
	[self close];
	if (self.ownedWorkspace != nil) {
		return [self.ownedWorkspace clearContentsWithError:error];
	}
	NSFileManager *manager = [NSFileManager defaultManager];
	NSArray<NSURL *> *children = [manager contentsOfDirectoryAtURL:self.gutsURL
										  includingPropertiesForKeys:nil
															 options:0
															   error:error];
	if (children == nil) return NO;
	for (NSURL *child in children) {
		if (![manager removeItemAtURL:child error:error]) return NO;
	}
	return YES;
}

- (NSURL *)portableStoreURL {
	return [[self.gutsURL URLByAppendingPathComponent: MADDocumentStoreContentDirectory isDirectory: YES]
			URLByAppendingPathComponent: MADDocumentStoreFileName];
}

#if defined(_WIN32)
/// Resolves a Windows path to one canonical spelling before it names a cache:
/// symlinks/junctions and 8.3 short names resolve to the long target path and
/// relative or `..` components are made absolute.  A path that does not exist
/// falls back to the longest existing spelling Win32 can provide.
static NSString *MADDocumentStoreCanonicalWindowsPath(NSString *path) {
	const char *utf8 = path.UTF8String;
	if (utf8 == NULL) return path;
	int wideLength = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (wideLength <= 0) return path;
	wchar_t *wide = calloc((size_t)wideLength, sizeof(wchar_t));
	if (wide == NULL) return path;
	MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, wideLength);

	NSString *resolved = nil;
	HANDLE handle = CreateFileW(wide, FILE_READ_ATTRIBUTES,
								FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
								NULL, OPEN_EXISTING, FILE_FLAG_BACKUP_SEMANTICS, NULL);
	if (handle != INVALID_HANDLE_VALUE) {
		DWORD needed = GetFinalPathNameByHandleW(handle, NULL, 0,
			FILE_NAME_NORMALIZED | VOLUME_NAME_DOS);
		if (needed > 0) {
			wchar_t *buffer = calloc((size_t)needed + 1, sizeof(wchar_t));
			if (buffer != NULL) {
				DWORD length = GetFinalPathNameByHandleW(handle, buffer, needed + 1,
					FILE_NAME_NORMALIZED | VOLUME_NAME_DOS);
				if (length > 0 && length <= needed) {
					resolved = [[NSString alloc] initWithCharacters: buffer length: length];
				}
				free(buffer);
			}
		}
		CloseHandle(handle);
	}
	if (resolved.length == 0) {
		DWORD needed = GetFullPathNameW(wide, 0, NULL, NULL);
		if (needed > 0) {
			wchar_t *buffer = calloc((size_t)needed + 1, sizeof(wchar_t));
			if (buffer != NULL) {
				DWORD length = GetFullPathNameW(wide, needed + 1, buffer, NULL);
				if (length > 0) {
					DWORD longNeeded = GetLongPathNameW(buffer, NULL, 0);
					if (longNeeded > 0) {
						wchar_t *longBuffer = calloc((size_t)longNeeded + 1, sizeof(wchar_t));
						if (longBuffer != NULL) {
							DWORD longLength = GetLongPathNameW(buffer, longBuffer, longNeeded + 1);
							if (longLength > 0) {
								resolved = [[NSString alloc] initWithCharacters: longBuffer length: longLength];
							}
							free(longBuffer);
						}
					}
					if (resolved.length == 0) {
						resolved = [[NSString alloc] initWithCharacters: buffer length: length];
					}
				}
				free(buffer);
			}
		}
	}
	free(wide);
	if (resolved.length == 0) return path;
	if ([resolved hasPrefix: @"\\\\?\\UNC\\"]) {
		resolved = [@"\\\\" stringByAppendingString: [resolved substringFromIndex: 8]];
	} else if ([resolved hasPrefix: @"\\\\?\\"] || [resolved hasPrefix: @"\\??\\"]) {
		resolved = [resolved substringFromIndex: 4];
	}
	return resolved;
}
#endif

#if !defined(_WIN32)
static NSString *MADDocumentStoreToggleASCIICase(NSString *component) {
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

/// Probes one path component by stat-ing its case-toggled sibling spelling.
/// Returns 1 for the same inode (case-insensitive), 0 for a distinct inode or
/// an absent alternate spelling (case-sensitive), or -1 when the component has
/// no ASCII letters to toggle.
static int MADDocumentStoreProbeCaseComponent(NSString *existing) {
	NSString *component = existing.lastPathComponent;
	NSString *toggled = MADDocumentStoreToggleASCIICase(component);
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

/// Probes the volume holding the nearest existing ancestor by stat-ing a
/// case-toggled sibling spelling.  Same inode means the volume is
/// case-insensitive, so cache namespaces should fold case.
///
/// Directory components are probed before the file component: a document is
/// replaced atomically on same-path save, and filesystems that cache
/// alternate-case dentries (for example a case-insensitive volume mounted
/// through a FUSE-style layer) can then answer the alternate spelling of the
/// replaced file with its old inode.  Directory inodes are not changed by that
/// replacement, so the namespace identity stays stable across the save.  The
/// file component remains the fallback when no directory component has letters.
///
/// A final path component is looked up in its parent directory, so probing a
/// mount point's own name observes the parent volume's case policy, not the
/// mounted volume's.  Probe only components whose lookup parent is on the same
/// volume device as the target, and stop at a mount boundary.  A report placed
/// directly in a mounted volume then probes its file name inside that volume
/// (or a descendant directory when one exists), never the parent of the mount.
static BOOL MADDocumentStoreDeviceForPath(NSString *path, dev_t *outDevice) {
	struct stat info;
	if (path.length == 0 || stat(path.fileSystemRepresentation, &info) != 0) return NO;
	if (outDevice != NULL) *outDevice = info.st_dev;
	return YES;
}

static BOOL MADDocumentStoreVolumeIsCaseInsensitive(NSString *path) {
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
	if (!MADDocumentStoreDeviceForPath(directory, &targetDevice)) return NO;
	while (directory.length > 1) {
		NSString *parent = directory.stringByDeletingLastPathComponent;
		if (parent.length == 0 || [parent isEqualToString: directory]) break;
		dev_t parentDevice = 0;
		// If the lookup parent is on another device, `directory` is a mount
		// boundary (or lies beyond one); its own spelling belongs to the parent
		// volume and must not influence the mounted volume's policy.
		if (!MADDocumentStoreDeviceForPath(parent, &parentDevice) || parentDevice != targetDevice) break;
		int probe = MADDocumentStoreProbeCaseComponent(directory);
		if (probe >= 0) return probe == 1;
		directory = parent;
	}
	if (!existingIsDirectory) {
		NSString *fileParent = existing.stringByDeletingLastPathComponent;
		dev_t fileParentDevice = 0;
		if (MADDocumentStoreDeviceForPath(fileParent, &fileParentDevice) &&
			fileParentDevice == targetDevice) {
			int probe = MADDocumentStoreProbeCaseComponent(existing);
			if (probe >= 0) return probe == 1;
		}
	}
	return NO;
}

/// Resolves an existing path with realpath(3), or the longest existing
/// ancestor followed by the remaining components.  On a case-insensitive
/// volume the result is case-folded so every spelling of one file names one
/// cache and one lock.  A cache written under the old spelling is disposable:
/// a refresh regenerates it.
static NSString *MADDocumentStoreCanonicalPosixPath(NSString *path) {
	if (path.length == 0) return path;
	char resolved[PATH_MAX];
	if (realpath(path.fileSystemRepresentation, resolved) != NULL) {
		NSString *canonical = [NSString stringWithUTF8String: resolved] ?: path;
		return MADDocumentStoreVolumeIsCaseInsensitive(canonical) ? canonical.lowercaseString : canonical;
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
	return MADDocumentStoreVolumeIsCaseInsensitive(canonical) ? canonical.lowercaseString : canonical;
}
#endif

// The stable identity a document's derived files are named by.  The app used the
// document's basename, so two same-named documents (different folders, or a Save As
// under the same name) collided on one `<hash>.mdcache` and one `t<hash>` row table;
// the last publisher won and reopening the other read its rows.  The full, normalized
// file path names the file itself, so a reopen finds the same cache while two
// same-named documents stay apart.  A cache written under the old basename key is
// simply not found and is disposable -- a refresh regenerates it.
- (NSString *)cacheNamespace {
	NSString *path = self.documentURL.standardizedURL.path;
#if defined(_WIN32)
	// Windows accepts both separators and compares paths case-insensitively.  The
	// same file reached as `C:/Reports/Sales.mad`, `C:\Reports\Sales.mad`, a
	// different case, a short 8.3 path or a link must name one cache and one
	// publication; otherwise a refresh through one spelling is invisible to a
	// read through another.
	path = MADDocumentStoreCanonicalWindowsPath(path);
	path = [path stringByReplacingOccurrencesOfString: @"/" withString: @"\\"];
	path = path.lowercaseString;
#else
	// POSIX resolves symlinks (`/tmp` vs `/private/tmp`) and folds case only on
	// a case-insensitive volume, so one file reached through different spellings
	// names one cache directory and one publication lock.
	path = MADDocumentStoreCanonicalPosixPath(path);
#endif
	return path.length > 0 ? path : (self.documentURL.absoluteString ?: @"");
}

- (NSUInteger)cacheNamespaceHash {
	return self.cacheNamespace.hash;
}

- (NSURL *)cacheDirectory {
	return [MADURLFactory newURLCacheFilesDirectoryForFilename: self.cacheNamespace];
}

#pragma mark - Opening

- (BOOL)openWithError:(NSError * __autoreleasing *)error {

	// UIDocument's save machinery and the create chain both reach a document as it
	// opens, and so do the CLI's verbs; one open per document.
	@synchronized (self) {

		if (self.context != nil) {
			return YES;
		}

		NSURL *storeURL = [self portableStoreURL];
		NSFileManager *fileManager = [NSFileManager defaultManager];

		// The guts and StoreContent directories are owner-private working-copy
		// storage (0700 dirs, 0600 files; protected current-user DACL on Windows),
		// created before anything reads or writes the store.
		NSError *directoryError = nil;
		if (![self ensureWorkingDirectoryWithError:&directoryError]) {
			os_log_error(GetMadLog(), "Error creating the portable store directory: %s",
						 directoryError.localizedDescription.UTF8String);
			if (error != NULL) *error = directoryError;
			return NO;
		}

		// A document written before the portable store still holds a Core Data store,
		// which is converted on first open.  Conversion needs Core Data, which this
		// framework does not link -- the converter is supplied from outside and
		// reached through the registry (MAD_LegacyStoreConversion.h), so a build with
		// no converter reports that plainly.
		NSURL *legacyStoreURL = [[self.gutsURL URLByAppendingPathComponent: MADLegacyStoreDirectory isDirectory: YES]
								 URLByAppendingPathComponent: MADLegacyStoreName];
		BOOL convertedLegacyStore = NO;
		if (![fileManager fileExistsAtPath: storeURL.path] &&
			[fileManager fileExistsAtPath: legacyStoreURL.path]) {
			if (![self convertLegacyStoreAtURL: legacyStoreURL toStoreAtURL: storeURL error: error]) {
				return NO;
			}
			convertedLegacyStore = YES;
		}
		(void)convertedLegacyStore;
		NSError *storePrivacyError = nil;
		if (![MADPrivateStorage prepareManagedFileAtURL:storeURL
										createIfMissing:YES
												  error:&storePrivacyError]) {
			if (error != NULL) *error = storePrivacyError;
			return NO;
		}

		MADStore *store = [MADStore storeWithURL: storeURL];
		if (![store openWithError: error]) return NO;

		RptqStoreContext *context = [RptqStoreContext contextWithStore: store];
		if (![context loadAllWithError: error]) return NO;

		self.context = context;
		return YES;
	}
}

- (void)rebindDocumentURL:(NSURL *)documentURL {
	if (documentURL == nil) return;
	@synchronized (self) {
		self.documentURL = documentURL.copy;
	}
}

- (void)close {
	@synchronized (self) {
		[self.context.store close];
		self.context = nil;
	}
}

- (BOOL)convertLegacyStoreAtURL:(NSURL *)legacyStoreURL
				   toStoreAtURL:(NSURL *)storeURL
						  error:(NSError * __autoreleasing *)error {

	id<MADDocumentLegacyStoreConverting> converter = [MADLegacyStoreConversion converter];
	if (converter == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: MADLegacyStoreConversionErrorDomain
										 code: MADLegacyStoreConversionErrorConverterUnavailable
									 userInfo: @{ NSLocalizedDescriptionKey:
						 NSLocalizedString(@"This document was written before the portable store and no legacy converter is available in this build.", @"Error opening a legacy document when this build has no converter.") }];
		}
		return NO;
	}
	if (![converter convertLegacyStoreAtURL: legacyStoreURL toStoreAtURL: storeURL error: error]) {
		return NO;
	}
	[self removeLegacyStoreFilesAtURL: legacyStoreURL];
	return YES;
}

/// The legacy store's SQLite file and its journal siblings.  The directory itself is
/// left in place; it is the same StoreContent directory the portable store lives in.
- (void)removeLegacyStoreFilesAtURL:(NSURL *)legacyStoreURL {
	NSString *storePath = legacyStoreURL.path;
	if (storePath == nil) return;
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSArray <NSString *> *paths = @[ storePath,
									 [storePath stringByAppendingString: @"-wal"],
									 [storePath stringByAppendingString: @"-shm"] ];
	for (NSString *path in paths) {
		if ([fileManager fileExistsAtPath: path]) {
			[fileManager removeItemAtPath: path error: NULL];
		}
	}
}

@end
