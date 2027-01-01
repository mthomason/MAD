//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADDocumentStore.h
//  MAD
//
//  Where a .mad document's definition lives, and how it is opened: the guts
//  directory the archive unpacks into, the metadata plist beside the store, the
//  portable store itself -- converting a legacy Core Data store on first open
//  through the registry -- and the directory the row cache goes in.
//
//  MADocument and MADHeadlessDocument each hold one, so the two cannot disagree
//  about the document's own layout.  That layout is the format (docs/project/MAD_FORMAT.md §2),
//  which is why it is stated once rather than twice.
//

#ifndef MAD_MADDocumentStore_h
#define MAD_MADDocumentStore_h

#import <Foundation/Foundation.h>

@class RptqStoreContext;

NS_ASSUME_NONNULL_BEGIN

@interface MADDocumentStore : NSObject

/// The layout of `documentURL` in a fresh, owner-private per-instance
/// workspace under the platform temporary root.  The store owns that workspace
/// and removes it on deallocation after closing the store.  Returns nil when
/// the private workspace cannot be created.
+ (nullable instancetype)storeForDocumentURL:(NSURL *)documentURL;

/// The layout of `documentURL` with an explicit guts directory.  A headless
/// document passes a private directory: two processes reading the same document
/// must not unpack into, or delete, one another's extraction.
+ (instancetype)storeForDocumentURL:(NSURL *)documentURL gutsURL:(NSURL *)gutsURL;

@property (readonly, nonatomic, copy) NSURL *documentURL;

/// The directory the container unpacks into: a document's guts, on disk.
@property (readonly, nonatomic, copy) NSURL *gutsURL;

/// `guts/meta.plist` -- the generator and version the document was written with.
@property (readonly, nonatomic, copy) NSURL *metadataURL;

/// Guts/StoreContent/store.sqlite.  A document written before the portable store
/// holds a Core Data store named `analyitics` in the same directory instead; the
/// misspelling is on disk in every document ever written and is load-bearing.
@property (readonly, nonatomic, copy) NSURL *portableStoreURL;

/// Where this document's derived files go -- the row cache, the rendered-page
/// cache.  Named for the document, via MADURLFactory, as the app has always named it.
@property (readonly, nonatomic, copy) NSURL *cacheDirectory;

/// The document's derived-file namespace, as the `NSUInteger` the row table and
/// cache files are keyed by.  Derived from the full file URL, not the basename, so
/// two same-named documents in different folders keep separate caches.
@property (readonly, nonatomic) NSUInteger cacheNamespaceHash;

/// The opened store, nil until -openWithError: has answered YES.  Settable so a
/// caller that already has one -- the tests, which inject a context instead of
/// unarchiving a document -- can hand it over; the app always lets -openWithError:
/// do it.
@property (nonatomic, strong, nullable) RptqStoreContext *context;

/// Creates the store directory, converts a legacy store when the portable one is
/// absent and a legacy one is present, opens the portable store and loads its
/// object graph.  Idempotent: a second call answers the first call's result.
- (BOOL)openWithError:(NSError * _Nullable __autoreleasing *)error;

/// Rebinds the document identity used for the derived-file namespace (row cache,
/// publication directory) while leaving the private working store and guts where
/// they are.  Used after an explicit Save As or recovery adoption so cache and
/// publication files are never written under another document's namespace.
- (void)rebindDocumentURL:(NSURL *)documentURL;

/// Closes the store and drops the context; the next -openWithError: opens it again.
- (void)close;

/// Ensures the guts directory and StoreContent directory exist owner-private
/// (creating the owned workspace again privately if it was removed).
- (BOOL)ensureWorkingDirectoryWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Closes the store and removes the working copy's contents while keeping the
/// private workspace root (used by the document create flow).
- (BOOL)clearWorkingCopyContentsWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;

@end

NS_ASSUME_NONNULL_END

#endif
