//
//  MADURLFactory.h
//  MADFileManager
//
//  Created by Michael Thomason on 5/31/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  The one authoritative policy for MAD-managed locations.  Location methods
//  are pure calculations: they never create, tighten, prepare or delete a file
//  or directory.  Callers prepare or validate a managed location through
//  MADPrivateStorage (or own it through MADTemporaryWorkspace) before any read
//  or write, and fail closed when that preparation fails.  The explicit
//  reservation helpers below publish empty files by private staging and
//  exclusive no-replace move (never replacing an existing object); callers
//  that write content use MADFileReservation so writes and failure cleanup
//  stay on the owned staging object rather than a destination pathname.
//  Filename suggestions stay advisory.
//

#ifndef MADDesigner_MADFoundation_MADURL_h
#define MADDesigner_MADFoundation_MADURL_h

#import <Foundation/NSURL.h>
#import <Foundation/NSData.h>
#import <Foundation/NSError.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const MADURLFactoryErrorDomain;

typedef NS_ENUM(NSInteger, MADURLFactoryErrorCode) {
	MADURLFactoryErrorInvalidPath = 1,
	MADURLFactoryErrorReservationFailed,
	MADURLFactoryErrorTooManyCollisions,
	MADURLFactoryErrorAlreadyExists,
};

@interface MADURLFactory : NSObject

+ (NSURL *)newURLLocalDocumentWithName:(NSString *)name
							 extention:(NSString *)extention
							 fileGroup:(NSString *)fileGroup;

/// The derived result-cache namespace for a filename identity (a stable key the
/// caller supplies; the document store passes its canonical document key).
+ (nullable NSURL *)newURLCacheFilesDirectoryForFilename:(NSString *)filename;

/// The thumbnail location for a document: keyed by a stable full-document path
/// digest (case preserved), never by basename alone.  Retina suffix follows
/// the current screen.  Pure: the caller prepares the leaf directory and fails
/// safely when it cannot.
+ (nullable NSURL *)newURLThumbnailForURL:(NSURL *)madUrl;

/// A filename suggestion for a copy of `originalURL`: the name itself, then
/// " name 1", " name 2", ...  The suggestion is not reserved; use
/// +reserveUniqueFileURLForDesiredURL:error: or
/// +reserveUniqueDirectoryURLForDesiredURL:error: where an operation creates.
+ (nullable NSURL *)newURLWithUniqueFilenameForURL:(NSURL *)originalURL;

/// Atomically publishes an empty file at the first free " name N" path using
/// private staging and exclusive no-replace publication.  A sibling or
/// sentinel with any candidate name is never overwritten.  This is an
/// empty-file creation helper, not a writable reservation lease; callers that
/// write content must use MADFileReservation below so writes, truncation and
/// failure cleanup operate on the owned staging handle rather than a pathname.
+ (nullable NSURL *)reserveUniqueFileURLForDesiredURL:(NSURL *)desiredURL
												error:(NSError * _Nullable __autoreleasing * _Nullable)error;
/// Atomically publishes an empty file at exactly `desiredURL` using private
/// staging and exclusive no-replace publication.  Unlike the unique-name
/// helper it never chooses a suffixed name: an existing file, symlink or
/// directory is refused with MADURLFactoryErrorAlreadyExists and left
/// untouched.  This is not a writable reservation lease; see
/// MADFileReservation for content creation.
+ (nullable NSURL *)reserveFileURLForDesiredURL:(NSURL *)desiredURL
										  error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Atomically reserves a unique directory path by creating it exclusively with
/// owner-private permissions, using the same numbering.
+ (nullable NSURL *)reserveUniqueDirectoryURLForDesiredURL:(NSURL *)desiredURL
													 error:(NSError * _Nullable __autoreleasing * _Nullable)error;

+ (NSURL *)newURLForLocalDirectoryForGroupIdentifier:(NSString *)groupIdentifier
									   pathComponent:(NSString *)pathComponent
								 alternativeSelector:(SEL)alternativeSelector;

+ (NSURL *)newURLForURLSelector:(SEL)selector;
+ (NSURL *)newURLForLocalCacheDirectoryForGroupIdentifier:(NSString *)groupIdentifier
													handle:(NSString *)handle;
+ (NSURL *)newURLForLocalDocumentsDirectory;
+ (NSURL *)newURLLocalTemporaryDirectory;
+ (nullable NSURL *)newURLForLocalCacheDirectory;
+ (NSURL *)newURLForLocalDataDirectory;
+ (NSURL *)newURLForLocalApplicationSupportDirectory;

+ (NSURL *)newURLLocalDocumentsDirectoryForGroupIdentifier:(NSString *)groupIdentifier;

+ (NSURL *)newURLForLocalDataDirectoryForGroupIdentifier:(NSString *)groupIdentifier;
+ (NSURL *)newURLForLocalCacheDirectoryForGroupIdentifier:(NSString *)groupIdentifier;
+ (NSURL *)newURLLocalApplicationSupportDirectoryForGroupID:(NSString *)groupIdentifier;
+ (nullable NSURL *)newURLForLocalCacheDirectoryNamed:(NSString *)handle;
+ (NSURL *)newURLApplicationSupportFile:(NSString *)filename
							  extension:(NSString *)extension;

/// YES when `path` is the platform temporary root or lies inside it.  This is
/// the single temporary-root predicate used by the result-cache storage
/// policy; the legacy ~/tmp location is not included.
+ (BOOL)isPathUnderTemporaryRoot:(NSString *)path;

@end

/// Owned private staging reservation for creating a new file without ever
/// exposing a writable destination pathname.  Content is written or copied
/// through the reservation's retained platform handle into a private sibling
/// staging file; publication is an atomic exclusive no-replace move to the
/// exact or uniquely numbered destination.  An existing destination (or a
/// replacement created while the reservation is being filled) is never
/// modified or deleted, and cancellation removes only this reservation's own
/// staging object.  Source-to-destination duplication opens the source first,
/// rejects a missing or non-regular source without creating a destination, and
/// copies from the retained source handle.
@interface MADFileReservation : NSObject

/// Exact-name reservation: publication succeeds only if no object exists at
/// `desiredURL`, otherwise it fails with MADURLFactoryErrorAlreadyExists.
+ (nullable instancetype)reservationForExactFileURL:(NSURL *)desiredURL
											   error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Unique-name reservation using the " name N" numbering.  If `excludedURL` is
/// supplied, its pathname is never chosen as the destination (used for
/// duplication/paste so a removed source pathname is not recreated as the
/// destination).
+ (nullable instancetype)reservationForUniqueFileURL:(NSURL *)desiredURL
										 excludingURL:(nullable NSURL *)excludedURL
											   error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Opens `sourceURL` first (a missing or non-regular source fails without
/// creating any destination), creates a unique reservation beside it, copies
/// the source bytes and file metadata through the retained handles, and
/// returns a reservation ready to publish with a unique destination that never
/// reuses the source pathname.
+ (nullable instancetype)reservationForDuplicateOfURL:(NSURL *)sourceURL
												 error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Writes or truncates the staging object through its retained handle.  Only
/// this reservation's staging object is affected, never any replacement
/// destination pathname.
- (BOOL)writeData:(NSData *)data error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Applies the hidden-file-extension attribute to this reservation's owned
/// staging object before publication, so no destination pathname is modified
/// after publication.  Best-effort file metadata: returns NO and fills `error`
/// when the supported platform cannot apply the attribute.
- (BOOL)setFileExtensionHiddenWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Publishes the completed staging object at the reserved exact or unique
/// destination using an exclusive no-replace operation.  Returns the final
/// URL on success.  Any failure cancels the reservation (removing only its own
/// staging object) and leaves existing destinations/replacements untouched.
/// After success the reservation is finished and later cancel calls are no-ops.
- (nullable NSURL *)publishWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Releases the retained handle and removes only this reservation's own
/// staging object.  A replaced or otherwise different object at the staging
/// path is never deleted.  Safe to call repeatedly and after publication.
- (void)cancel;

@end

NS_ASSUME_NONNULL_END

#endif
