//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADRefreshTelemetry.h
//  MAD
//
//  Lightweight, immutable facts about one completed refresh publication.  The
//  counts are collected while the refresh executes from the source fetches that
//  actually ran; nothing here rescans rows, reconnects to a source, or changes
//  the portable document format.  Telemetry is attached to the producing
//  generation (and its per-node results) and may also be kept beside the derived
//  cache as a sidecar so a reopened document can still describe its publication.
//

#ifndef MAD_MADRefreshTelemetry_h
#define MAD_MADRefreshTelemetry_h

#import <Foundation/Foundation.h>

@class MADDatabaseConnection;

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MADRefreshDatabaseKind) {
	/// A network database server (MySQL, PostgreSQL, SQL Server).
	MADRefreshDatabaseKindNetwork = 0,
	/// An external SQLite database file opened directly by a query source.
	MADRefreshDatabaseKindSQLiteFile = 1,
};

/// One distinct external database identity that was queried successfully for
/// data during a refresh.  Identity is the canonical driver + endpoint + port +
/// database (or the standardized file path for a SQLite file); it deliberately
/// excludes credentials and usernames so two roles on one database count once.
@interface MADRefreshDatabaseIdentity : NSObject <NSCopying>

@property (readonly, nonatomic, assign) MADRefreshDatabaseKind kind;
/// Stable driver token: "mysql", "postgres", "sqlserver" or "sqlite3".
@property (readonly, nonatomic, copy) NSString *driver;
@property (readonly, nonatomic, copy, nullable) NSString *host;
@property (readonly, nonatomic, assign) NSInteger port;
@property (readonly, nonatomic, copy, nullable) NSString *databaseName;
/// The standardized file path for an external SQLite file source.
@property (readonly, nonatomic, copy, nullable) NSString *filePath;
/// A stable deduplication key derived from the canonical identity.
@property (readonly, nonatomic, copy) NSString *canonicalKey;
/// A readable, credential-free one-line description of this identity.
@property (readonly, nonatomic, copy) NSString *summary;

- (instancetype)initWithKind:(MADRefreshDatabaseKind)kind
					  driver:(NSString *)driver
						host:(nullable NSString *)host
						port:(NSInteger)port
				databaseName:(nullable NSString *)databaseName
					filePath:(nullable NSString *)filePath NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@end

/// The telemetry attached to one published generation.  The operation builds it
/// from successful leaf fetches only:
/// - `databasesQueried` holds distinct identities actually queried for data; it
///   excludes metadata probes and internal composing workspaces.
/// - `rowsReceived` counts rows delivered to MAD by contributing source fetches
///   before local joins, filters and aggregation.  Each executed shared leaf
///   fetch counts once; independent repeated fetches count once per execution;
///   internal composing reads and failed or discarded attempts are excluded.
/// - Timings separate source execution (leaf statement execution, excluding
///   connection setup) from local composition and the total refresh wall time.
///   None of these times is attributed to "the network".
@interface MADRefreshTelemetry : NSObject <NSCopying>

@property (readonly, nonatomic, copy) NSString *generationIdentifier;
@property (readonly, nonatomic, strong, nullable) NSDate *publishedAt;
/// YES for a document refresh: every source and composing node the refresh ran.
@property (readonly, nonatomic) BOOL fullRefresh;
@property (readonly, nonatomic, copy) NSArray<MADRefreshDatabaseIdentity *> *databasesQueried;
/// Distinct external database identities (network server databases and external
/// SQLite files) queried successfully for data.
@property (readonly, nonatomic) NSUInteger liveDatabasesQueried;
@property (readonly, nonatomic) NSUInteger networkDatabasesQueried;
@property (readonly, nonatomic) NSUInteger sqliteFilesQueried;
@property (readonly, nonatomic) unsigned long long rowsReceived;
@property (readonly, nonatomic) BOOL timingAvailable;
@property (readonly, nonatomic) NSTimeInterval sourceExecutionSeconds;
@property (readonly, nonatomic) NSTimeInterval localCompositionSeconds;
@property (readonly, nonatomic) NSTimeInterval totalRefreshSeconds;
/// Per-node result generation identifiers installed by this publication.  They
/// share this telemetry and are recorded in its sidecar so a pinned read of a
/// child generation can recover the producing refresh's details.
@property (readonly, nonatomic, copy) NSArray<NSString *> *nodeGenerationIdentifiers;

/// Returns a copy stamped with the verified publication time; the document's
/// commit path uses this once the generation is committed.
- (instancetype)telemetryBySettingPublishedAt:(NSDate *)publishedAt;
- (instancetype)telemetryBySettingNodeGenerationIdentifiers:(NSArray<NSString *> *)identifiers;

@end

/// Mutable collector used by the refresh operations.  It is not attached to a
/// published result until the document commits.
@interface MADRefreshTelemetryBuilder : NSObject

- (instancetype)initWithGenerationIdentifier:(NSString *)generationIdentifier NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Sets the generation token once the document has staged the result that will
/// be published (composed refresh stages the root after its leaves run).
- (void)setGenerationIdentifier:(NSString *)generationIdentifier;
- (void)recordDatabaseQueried:(MADRefreshDatabaseIdentity *)identity;
- (void)addSourceRowsReceived:(unsigned long long)rows;
- (void)addSourceExecutionSeconds:(NSTimeInterval)seconds;
- (void)addLocalCompositionSeconds:(NSTimeInterval)seconds;
- (void)setTotalRefreshSeconds:(NSTimeInterval)seconds;

/// A snapshot of what has been recorded so far.
- (MADRefreshTelemetry *)telemetry;

@end

/// Builds the canonical identity for a leaf connection.  Returns nil when the
/// connection carries no usable identity.
FOUNDATION_EXPORT MADRefreshDatabaseIdentity * _Nullable
MADRefreshDatabaseIdentityForConnection(MADDatabaseConnection * _Nullable connection);

/// Sidecar persistence in the derived cache directory (never in the `.mad`
/// file).  A malformed or mismatched sidecar is treated as unavailable.
FOUNDATION_EXPORT BOOL MADRefreshTelemetryWriteSidecar(MADRefreshTelemetry *telemetry,
													   NSURL *cacheDirectory,
													   NSError * _Nullable __autoreleasing * _Nullable error);
FOUNDATION_EXPORT MADRefreshTelemetry * _Nullable
MADRefreshTelemetryReadSidecar(NSString *generationIdentifier, NSURL *cacheDirectory);
/// Reads the sidecar for a published generation or for a node generation that
/// was installed by the same publication.
FOUNDATION_EXPORT MADRefreshTelemetry * _Nullable
MADRefreshTelemetryReadSidecarForResult(NSString *resultIdentifier, NSURL *cacheDirectory);
FOUNDATION_EXPORT BOOL MADRefreshTelemetryRemoveSidecar(NSString *generationIdentifier,
														NSURL *cacheDirectory);

/// Retains/releases an in-process protection lease for a published generation
/// identifier while an export or render reads it.  Leases are reference-counted
/// and protect the generation's files from pruning in this process; a caller
/// must balance every retain with a release (for example in -dealloc).
FOUNDATION_EXPORT void MADRefreshRetainProtectedGeneration(NSString *identifier);
FOUNDATION_EXPORT void MADRefreshReleaseProtectedGeneration(NSString *identifier);
/// The identifiers currently retained by active exports or renders.
FOUNDATION_EXPORT NSSet<NSString *> *MADRefreshProtectedGenerationIdentifiers(void);

/// Removes superseded UUID-named generation row databases, retained maps and
/// telemetry sidecars from `cacheDirectory` whose token is not in
/// `protectedIdentifiers`.  The stable column map and its row file (named by the
/// table tag, not a UUID) are never matched.  This bounds the engine's derived
/// cache after a committed publication: callers protect the new publication, the
/// immediately previous generation set and any pinned render/export result.
/// Cleanup is best effort and never changes a publication outcome.
FOUNDATION_EXPORT void MADRefreshPruneSupersededGenerationFiles(NSURL *cacheDirectory,
															 NSSet<NSString *> *protectedIdentifiers);

NS_ASSUME_NONNULL_END

#endif
