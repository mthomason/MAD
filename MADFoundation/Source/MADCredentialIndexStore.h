//
//  MADCredentialIndexStore.h
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  The on-disk home of the version-2 credential index.
//
//  The index path is resolved in this order:
//
//    1. `$MAD_CONFIG_HOME/credentials-v2/index.json`, when the variable holds
//       an absolute path;
//    2. `$XDG_CONFIG_HOME/mad/credentials-v2/index.json`, likewise;
//    3. on Apple, `<Application Support>/<client>/credentials-v2/index.json`
//       in the user domain -- the per-user directory, never the app group;
//    4. `~/.config/mad/credentials-v2/index.json`.
//
//  The credentials directory is created 0700 and the file 0600.  A save writes
//  a sibling temporary file, fsyncs it, and renames it over the index, so a
//  reader sees either the old index or the new one.  A save is a
//  compare-and-swap: the on-disk revision must equal the caller's expected
//  revision, and the replacement must not go backwards.
//

#ifndef MADFoundation_MADCredentialIndexStore_h
#define MADFoundation_MADCredentialIndexStore_h

#import <Foundation/NSObject.h>
#import <Foundation/NSError.h>
#import <Foundation/NSURL.h>

#import <MADFoundation/MADCredentialIndex.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const MADCredentialIndexStoreErrorDomain;

typedef NS_ENUM(NSInteger, MADCredentialIndexStoreErrorCode) {
	MADCredentialIndexStoreErrorInvalidIndex = 1,
	MADCredentialIndexStoreErrorRevisionConflict,
	MADCredentialIndexStoreErrorFileTooLarge,
	MADCredentialIndexStoreErrorFileIO,
};

/// The revisions involved in a conflict.
FOUNDATION_EXPORT NSString * const MADCredentialIndexStoreExpectedRevisionErrorKey;	// NSNumber
FOUNDATION_EXPORT NSString * const MADCredentialIndexStoreActualRevisionErrorKey;	// NSNumber

@interface MADCredentialIndexStore : NSObject

@property (nonatomic, copy, readonly) NSURL *indexURL;

/// `~/Library/Application Support/MAD` on Apple, `~/.config/mad` elsewhere,
/// unless an environment override names the base directory.
+ (nonnull NSURL *)defaultIndexURL;

/// The same resolution with a custom client directory name.
+ (nonnull NSURL *)defaultIndexURLForClientName:(nonnull NSString *)clientName;

- (instancetype)initWithIndexURL:(nonnull NSURL *)indexURL NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithClientName:(nonnull NSString *)clientName;
- (instancetype)init NS_UNAVAILABLE;
- (instancetype)new NS_UNAVAILABLE;

/// Loads and validates the index.  A missing file is an expected absence:
/// nil is returned and `error` is left nil.  A malformed file, a file over
/// 4 MiB, or an I/O failure returns nil and fills `error`.
- (nullable MADCredentialIndex *)loadIndexWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Atomically replaces the index when the on-disk revision equals
/// `expectedRevision`.  A nil index is a programmer error and raises
/// NSInvalidArgumentException.  A conflict fills `error` with both revisions.
/// The store does not change the index's revision.
- (BOOL)saveIndex:(nonnull MADCredentialIndex *)index
	expectedRevision:(NSUInteger)expectedRevision
			  error:(NSError * _Nullable __autoreleasing * _Nullable)error;

@end

NS_ASSUME_NONNULL_END

#endif
