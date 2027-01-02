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
#import <MADFoundation/MADFileSystemPath.h>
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
	store.metadataURL = [gutsURL URLByAppendingPathComponent: [MADURLFactory documentMetadataFileName]];
	return store;
}

+ (nullable instancetype)storeForDocumentURL:(NSURL *)documentURL {
	MADTemporaryWorkspace *workspace = [MADTemporaryWorkspace workspaceWithPurpose:@"document" error:NULL];
	if (workspace == nil) return nil;
	// The workspace is the stable owned container; the guts directory is a
	// child so archive replacement (extraction installs a new directory at the
	// guts path) never replaces the workspace identity itself.
	NSURL *gutsURL = [workspace.URL URLByAppendingPathComponent:[MADURLFactory workingCopyDirectoryName] isDirectory:YES];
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
	NSURL *contentDirectory = [self.gutsURL URLByAppendingPathComponent: [MADURLFactory storeContentDirectoryName] isDirectory: YES];
	return [MADPrivateStorage prepareManagedDirectoryAtURL:contentDirectory
										   createIfMissing:YES
													 error:error];
}

- (BOOL)clearWorkingCopyContentsWithError:(NSError * __autoreleasing *)error {
	[self close];
	if (self.ownedWorkspace != nil) {
		return [self.ownedWorkspace clearContentsWithError:error];
	}
	NSArray<NSURL *> *children = MADFileSystemContentsOfDirectoryAtURL(self.gutsURL, error);
	if (children == nil) return NO;
	for (NSURL *child in children) {
		if (!MADFileSystemRemoveItemAtPath(child.path, error)) return NO;
	}
	return YES;
}

- (NSURL *)portableStoreURL {
	return [[self.gutsURL URLByAppendingPathComponent: [MADURLFactory storeContentDirectoryName] isDirectory: YES]
			URLByAppendingPathComponent: [MADURLFactory portableStoreFileName]];
}

// The stable identity a document's derived files are named by.  The app used the
// document's basename, so two same-named documents (different folders, or a Save As
// under the same name) collided on one `<hash>.mdcache` and one `t<hash>` row table;
// the last publisher won and reopening the other read its rows.  The full, normalized
// file path names the file itself, so a reopen finds the same cache while two
// same-named documents stay apart.  A cache written under the old basename key is
// simply not found and is disposable -- a refresh regenerates it.
- (NSString *)cacheNamespace {
	return [MADURLFactory canonicalIdentityPathForDocumentURL:self.documentURL];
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
		if (!MADFileSystemPathExists(storeURL.path, NULL) &&
			MADFileSystemPathExists(legacyStoreURL.path, NULL)) {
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
	NSArray <NSString *> *paths = @[ storePath,
									 [storePath stringByAppendingString: @"-wal"],
									 [storePath stringByAppendingString: @"-shm"] ];
	for (NSString *path in paths) {
		if (MADFileSystemPathExists(path, NULL)) {
			MADFileSystemRemoveItemAtPath(path, NULL);
		}
	}
}

@end
