//
//  MADURLFactory.h
//  MADFileManager
//
//  Created by Michael Thomason on 5/31/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  The one authoritative policy for MAD-managed locations.  Every method is a
//  pure location calculation: it never creates, tightens, prepares or deletes
//  a file or directory.  Callers prepare or validate a managed location
//  through MADPrivateStorage (or own it through MADTemporaryWorkspace) before
//  any read or write, and fail closed when that preparation fails.
//

#ifndef MADDesigner_MADFoundation_MADURL_h
#define MADDesigner_MADFoundation_MADURL_h

#import <Foundation/NSURL.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const MADURLFactoryErrorDomain;

typedef NS_ENUM(NSInteger, MADURLFactoryErrorCode) {
	MADURLFactoryErrorInvalidPath = 1,
	MADURLFactoryErrorReservationFailed,
	MADURLFactoryErrorTooManyCollisions,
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

/// Atomically reserves a unique file path by creating the file exclusively
/// (POSIX O_EXCL, Windows CREATE_NEW) with owner-private permissions in the
/// desired URL's directory, using the same " name N" numbering as the
/// suggestion API.  Returns the reserved URL (an empty file the caller owns);
/// a sibling or sentinel with any candidate name is never overwritten.
+ (nullable NSURL *)reserveUniqueFileURLForDesiredURL:(NSURL *)desiredURL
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

NS_ASSUME_NONNULL_END

#endif
