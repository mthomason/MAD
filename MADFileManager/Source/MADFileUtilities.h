//
//  MADFileUtilities.h
//  MAD Designer
//
//  Created by Michael Thomason on 5/5/15.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MADDesigner_MADFileUtilities_h
#define MADDesigner_MADFileUtilities_h

#import <Foundation/NSObject.h>

@class MADFile, NSOperationQueue;

@interface MADFileUtilities : NSObject

+ (NSOperationQueue *)queue;

+ (void)coordinateCreateDirectoryIfDoesNotExist:(NSURL *)url;

/// The iCloud container's Documents directory, for the cloud browsing code below.
/// This helper lived in MADURLFactory until Phase D; iCloud document sync is no
/// longer offered, so it moved in with the (now unused) code that still names it --
/// the headless base framework must not reference iCloud (docs/developers/build/linux.md).
+ (NSURL *)newURLForCloudDocumentsDirectoryForUbiquityID:(NSString *)ubiquityID;

+ (void)migrateLocalFiles:(NSString *)groupID toCloud:(NSString *)ubiquityID
				extension:(NSString *)extension;

/// Creates the exact URL with an initial archive payload.  The destination is
/// claimed exclusively; an existing file/link/directory is refused unchanged
/// and only this operation's own new reservation is removed on failure.
+ (void)createFileAtURL:(NSURL *)url
			 completion:(void (^)(NSError *error))completion;

/// Duplicates a regular file to an atomically reserved unique sibling.  An
/// existing sibling or sentinel is never replaced; concurrent duplicates get
/// distinct names and a failed copy removes only the new reservation.
+ (void)duplicateFileAtURL:(NSURL *)url
				completion:(void (^)(NSURL *result, NSError *error))completion;

+ (void)removeFileAndArchiveAtURL:(NSURL *)url;

+ (void)removeFileAtURL:(NSURL *)url;

+ (void)removeFileAtURL:(NSURL *)url
			 completion:(void (^)(NSError *error))completion;

/// Renames to the first available "name N" destination using an exclusive
/// no-replace move, retrying the next suggestion only when the candidate was
/// claimed concurrently.  Existing files are preserved byte for byte.
+ (void)renameFileAtURL:(NSURL *)source toName:(NSString *)name
			 completion:(void (^)(NSURL *sourceURL, NSURL *newURL, NSError *error))completion;

/// Moves to `destination` only when it does not already exist; a move never
/// replaces an existing file (explicit overwrite operations use their own
/// replacement paths).
+ (void)moveFileAtURL:(NSURL *)source
				toUrl:(NSURL *)destination
		   completion:(void (^)(NSURL *result, NSError *error))completion;

@end

#endif
