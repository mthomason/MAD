//
//  MADTemporaryWorkspace.h
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  One owned, owner-private disposable working directory under the platform
//  temporary root.  Workspaces replace the old deterministic ~/tmp/<hash>
//  working copies and the raw NSTemporaryDirectory() scratch paths:
//
//  - the directory is created privately at creation time (mode 0700 on POSIX;
//    a protected current-user DACL on Windows with inheritable entries for
//    children), under the platform temporary root returned by MADURLFactory;
//  - each workspace has a unique mangaged name (mad-<purpose>-<UUID>) and
//    records the filesystem identity of the directory it created, so removal
//    only deletes that exact object and never a directory later substituted
//    at the same path;
//  - freeing the last reference does not delete the workspace: the owner must
//    call -relinquishWithError: explicitly (for example after closing every
//    store or file inside it), or -clearContentsWithError: to reset it while
//    keeping the same private root.
//
//  An abandoned workspace (crash, force quit) is left intact: newly created
//  disposable workspaces may retire only after ownership and safe disposition
//  are established.  Nothing in this class sweeps old directories on launch.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const MADTemporaryWorkspaceErrorDomain;

typedef NS_ENUM(NSInteger, MADTemporaryWorkspaceErrorCode) {
	MADTemporaryWorkspaceErrorInvalidPurpose = 1,
	MADTemporaryWorkspaceErrorTemporaryRootUnavailable,
	MADTemporaryWorkspaceErrorNotOwnerPrivate,
	MADTemporaryWorkspaceErrorNotOwned,
	MADTemporaryWorkspaceErrorIO,
};

@interface MADTemporaryWorkspace : NSObject

/// Creates a new unique workspace directory privately under the platform
/// temporary root.  `purpose` is a short identifier (letters, digits and
/// hyphens) used in the directory name only.
+ (nullable instancetype)workspaceWithPurpose:(NSString *)purpose
										error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// The workspace's directory URL.  Always a file URL; the directory exists
/// while the workspace is valid.
@property (readonly, copy, nonatomic) NSURL *URL;

/// The sanitized purpose used in the workspace name.
@property (readonly, copy, nonatomic) NSString *purpose;

/// YES while the directory at URL is the exact owner-private directory this
/// workspace created (same filesystem identity, still a real directory).
@property (readonly, nonatomic) BOOL isOwnedAndPresent;

/// Ensures the workspace directory exists.  If it is already present its
/// identity must match (otherwise this fails with NotOwned); if it is missing
/// it is recreated privately at the same path and a fresh identity recorded.
- (BOOL)ensureDirectoryWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Removes every child of the workspace while keeping the owner-private root
/// itself.  Refuses if the directory is no longer the one acquired.
- (BOOL)clearContentsWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Removes this workspace directory and everything inside it after verifying
/// its recorded identity.  Idempotent: a second call after success is a no-op
/// returning YES.  Never follows a symbolic link or removes a substituted
/// directory.
- (BOOL)relinquishWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;

@end

NS_ASSUME_NONNULL_END
