//
//  MADDocumentRecoveryStore.h
//  MAD
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Durable, bounded recovery for unsaved work.  A checkpoint is the working
//  store archived to the application's recovery directory -- never the
//  original document, never a materialized result, never a credential.  Every
//  session has a stable identity and an owner lease; a crashed session is
//  offered for recovery, while a live one is left alone.
//
//  This is shared engine behavior: the macOS application, the Windows
//  application through serve, and the CLI all use the same on-disk contract.
//

#ifndef MAD_MADDocumentRecoveryStore_h
#define MAD_MADDocumentRecoveryStore_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The write half of a document that can produce a checkpoint.  A working
/// document writes its private store; it never touches the file it was read
/// from.
@protocol MADRecoveryWritableDocument <NSObject>
/// Serializes the working definition as a checkpoint.  It must not clear the
/// pending changes or touch the file the document was read from.
- (BOOL)writeCheckpointToURL:(NSURL *)url error:(NSError * _Nullable __autoreleasing *)error;

@optional
/// Reopens a staged checkpoint and proves it is a complete MAD archive.  The
/// store calls this before publishing the checkpoint; a conformer that cannot
/// check its own archive leaves the store's byte check in place.
- (BOOL)validateCheckpointAtURL:(NSURL *)url error:(NSError * _Nullable __autoreleasing *)error;
@end

FOUNDATION_EXPORT NSString * const MADDocumentRecoveryErrorDomain;

typedef NS_ENUM(NSInteger, MADDocumentRecoveryErrorCode) {
	MADDocumentRecoveryErrorInvalidSession = 1,
	MADDocumentRecoveryErrorWriteFailed,
	MADDocumentRecoveryErrorLeaseFailed,
	MADDocumentRecoveryErrorReadFailed,
	MADDocumentRecoveryErrorConflict,
};

@interface MADRecoverySession : NSObject

@property (copy, nonatomic, readonly) NSString *sessionID;
@property (copy, nonatomic, readonly) NSString *displayName;
@property (strong, nonatomic, readonly, nullable) NSURL *sourceURL;
@property (copy, nonatomic, readonly, nullable) NSString *baseDigest;
@property (nonatomic, readonly) NSInteger revision;
/// The durable checkpoint order.  It is allocated by the store, not derived
/// from a process-local edit counter, so a recovered context with a lower
/// revision can never collide with or sort below its predecessor's files.
@property (nonatomic, readonly) NSUInteger sequence;
@property (nonatomic, readonly) BOOL dirty;
@property (strong, nonatomic, readonly) NSDate *updatedAt;
@property (nonatomic, readonly) unsigned long long byteCount;
@property (strong, nonatomic, readonly, nullable) NSURL *checkpointURL;
/// YES when a live process still owns the session (this process or another
/// process whose recent lease names a running process on this host).
@property (nonatomic, readonly) BOOL live;
/// The opaque token identifying the owning client handle.  Two handles in one
/// process have different tokens; a retry by the same handle passes its token
/// back to -claimSessionWithIdentifier:ownerToken:error:.
@property (copy, nonatomic, readonly, nullable) NSString *ownerToken;

@end

@interface MADDocumentRecoveryStore : NSObject

/// ~/Library/Application Support/MAD Designer/Recovery on macOS,
/// %LOCALAPPDATA%\MAD Designer\Recovery on Windows, and
/// $XDG_STATE_HOME/mad/recovery (or ~/.local/state/mad/recovery) on Linux.
/// `MAD_RECOVERY_DIR` overrides the root for tests and embedders.
+ (instancetype)defaultStore;

/// A store rooted at `directory`; created private (0700) on first use.
- (instancetype)initWithDirectory:(NSURL *)directory NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@property (readonly, copy, nonatomic) NSURL *directory;

/// Begins a session and writes its owner lease.  `sourceURL` is nil for an
/// untitled document; `baseDigest` is the saved file's digest at open.
- (nullable MADRecoverySession *)beginSessionForDocumentURL:(nullable NSURL *)sourceURL
														name:(NSString *)name
												baseDigest:(nullable NSString *)baseDigest
													 error:(NSError * _Nullable * _Nullable)error;

/// Writes one complete checkpoint and updates the session metadata.  The
/// previous valid checkpoint remains until the new one is safely renamed.
- (BOOL)checkpointDocument:(id<MADRecoveryWritableDocument>)document
				   session:(nullable MADRecoverySession *)session
				  revision:(NSInteger)revision
					 dirty:(BOOL)dirty
					 error:(NSError * _Nullable * _Nullable)error;

/// Every session with a readable checkpoint, live or abandoned.  An unreadable
/// session directory is skipped rather than deleted.
- (NSArray<MADRecoverySession *> *)sessionsWithError:(NSError * _Nullable * _Nullable)error;

/// Takes exclusive ownership of an abandoned or legacy tokenless session.  A
/// session owned by another live process, or by another live handle through its
/// owner token, is refused with MADDocumentRecoveryErrorConflict.  Recovery and
/// adoption call this before opening the checkpoint, so two clients racing for
/// one session have one winner.  A handle that already owns a live session
/// retries with -claimSessionWithIdentifier:ownerToken:error: instead.
- (nullable MADRecoverySession *)claimSessionWithIdentifier:(NSString *)sessionID
													  error:(NSError * _Nullable * _Nullable)error;

/// The same claim with the caller's stable handle token.  A live session is
/// claimable only by the handle whose token the lease names; passing nil for a
/// live session (even in this process) is a competing claim and is refused.
/// A legitimate retry passes the token from its previous claim.
- (nullable MADRecoverySession *)claimSessionWithIdentifier:(NSString *)sessionID
												 ownerToken:(nullable NSString *)ownerToken
													  error:(NSError * _Nullable * _Nullable)error;

/// Claims `session` and creates a distinct working session seeded with its
/// newest valid checkpoint.  The old session is retained until the new
/// checkpoint copy is durable and readable, then discarded with a tombstone.
/// The returned session has a new identity, owner token and sequence; the
/// caller opens or continues from the same checkpoint bytes.
- (nullable MADRecoverySession *)beginRecoveredSessionFromSession:(MADRecoverySession *)session
															 name:(nullable NSString *)name
															error:(NSError * _Nullable * _Nullable)error;

/// Refreshes the owner lease without writing a checkpoint.  The session must be
/// owned by this handle or abandoned; a live foreign owner or another handle in
/// this process is a conflict.
- (BOOL)touchSession:(MADRecoverySession *)session error:(NSError * _Nullable * _Nullable)error;

/// Removes the session's checkpoints and metadata.  Used after an explicit
/// save, close with discard, or the user's discard choice.  A crash leaves the
/// directory for recovery.
- (BOOL)discardSession:(MADRecoverySession *)session error:(NSError * _Nullable * _Nullable)error;

/// The default limits.
@property (nonatomic) NSUInteger retainedCheckpoints;	// default 2
@property (nonatomic) unsigned long long byteBudget;	// default 64 MiB per session

@end

NS_ASSUME_NONNULL_END

#endif
