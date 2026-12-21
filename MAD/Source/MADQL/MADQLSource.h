//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLSource.h
//  MAD
//
//  A logical source bound by the caller: the portable, non-secret endpoint a
//  MADQL program names.  The credentials are supplied separately through a
//  provider; a source descriptor never holds a username or password.
//

#ifndef MAD_MADQLSource_h
#define MAD_MADQLSource_h

#import <Foundation/Foundation.h>
#import "MADQueryResult.h"

NS_ASSUME_NONNULL_BEGIN

@class MADCredential, MADDatabaseConnection;

typedef NS_ENUM(NSInteger, MADQLDriverFamily) {
	MADQLDriverFamilySQLite = 0,
	MADQLDriverFamilyMySQL,
	MADQLDriverFamilyPostgres,
	MADQLDriverFamilySQLServer,
};

@interface MADQLSourceDescriptor : NSObject <NSCopying>

- (instancetype)initWithLogicalName:(NSString *)logicalName
						  driverToken:(NSString *)driverToken
								 host:(nullable NSString *)host
								 port:(NSInteger)port
							 database:(nullable NSString *)database
							 instance:(nullable NSString *)instance
							 filePath:(nullable NSString *)filePath;

- (instancetype)initWithLogicalName:(NSString *)logicalName
						  driverToken:(NSString *)driverToken
								 host:(nullable NSString *)host
								 port:(NSInteger)port
							 database:(nullable NSString *)database
							 instance:(nullable NSString *)instance
							 filePath:(nullable NSString *)filePath
						transportMode:(nullable NSString *)transportMode
						   serverName:(nullable NSString *)serverName
						  trustPolicy:(nullable NSString *)trustPolicy
							   caPath:(nullable NSString *)caPath NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

/// The name the program says.
@property (readonly, copy, nonatomic) NSString *logicalName;
/// The canonical wire token: sqlite3, mysql, postgres, sqlserver.
@property (readonly, copy, nonatomic) NSString *driverToken;
@property (readonly, copy, nonatomic, nullable) NSString *host;
@property (readonly, nonatomic) NSInteger port;			// effective, never 0 for a server
@property (readonly, copy, nonatomic, nullable) NSString *database;
@property (readonly, copy, nonatomic, nullable) NSString *instance;
@property (readonly, copy, nonatomic, nullable) NSString *filePath;
@property (readonly, copy, nonatomic) NSString *transportMode;
@property (readonly, copy, nonatomic, nullable) NSString *transportServerName;
@property (readonly, copy, nonatomic) NSString *transportTrustPolicy;
@property (readonly, copy, nonatomic, nullable) NSString *transportCAPath;
/// The SHA-256 of `transportCAPath`, computed once and cached.  The endpoint
/// identity and the driver connection both use this same authorized content;
/// a file replaced after it was read makes the driver refuse the connection.
@property (readonly, copy, nonatomic, nullable) NSString *transportCAAnchorSha256;

@property (readonly, nonatomic) MADQLDriverFamily family;
@property (readonly, nonatomic) BOOL requiresCredentials;
@property (readonly, nonatomic) BOOL isSQLite;

/// "mysql", "postgres", "sqlserver", "sqlite3" -- and the stored identifiers
/// "MySQL", "PostgreSQL", "TDS", "Sqlite 3" -- map to the wire token.
+ (nullable NSString *)canonicalDriverTokenForToken:(nullable NSString *)token;
+ (NSInteger)defaultPortForDriverToken:(NSString *)driverToken;

/// Parses one entry of a bindings file.  Relative SQLite paths resolve against
/// `baseURL` (the bindings file); a nil baseURL resolves them against the
/// current directory, which callers should avoid for authenticated work.
+ (nullable instancetype)descriptorWithLogicalName:(NSString *)name
										dictionary:(NSDictionary *)dictionary
										   baseURL:(nullable NSURL *)baseURL
											 error:(NSError * _Nullable * _Nullable)error;

/// The portable dictionary form (no secret).
- (NSDictionary *)portableDictionary;

@end

#pragma mark - Live catalog (metadata only)

@interface MADQLFieldInfo : NSObject
@property (readonly, copy, nonatomic) NSString *name;
@property (readonly, copy, nonatomic) NSString *typeName;
@property (readonly, nonatomic) MADQueryValueKind kind;
- (instancetype)initWithName:(NSString *)name typeName:(NSString *)typeName kind:(MADQueryValueKind)kind;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

@interface MADQLTableInfo : NSObject
@property (readonly, copy, nonatomic) NSString *name;
@property (readonly, copy, nonatomic) NSArray<MADQLFieldInfo *> *fields;
- (instancetype)initWithName:(NSString *)name fields:(NSArray<MADQLFieldInfo *> *)fields;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
- (nullable MADQLFieldInfo *)fieldNamed:(NSString *)name;
@end

/// A metadata view of one source, read without any data SELECT.
@protocol MADQLSourceCatalog <NSObject>
- (nullable NSArray<MADQLTableInfo *> *)tablesForSourceNamed:(NSString *)name
													  error:(NSError * _Nullable * _Nullable)error;
@end

/// Supplies the engine with the authenticated connection for a source.  The
/// provider is the only place a credential exists.  A nil credential for a
/// credential-requiring source is a failure, never an anonymous fallback.
@protocol MADQLSourceConnectionProvider <NSObject>
- (nullable MADDatabaseConnection *)connectionForSource:(MADQLSourceDescriptor *)source
												  error:(NSError * _Nullable * _Nullable)error;
- (nullable MADCredential *)credentialForSource:(MADQLSourceDescriptor *)source
										  error:(NSError * _Nullable * _Nullable)error;
@end

#pragma mark - Execution options

@interface MADQLExecutionOptions : NSObject

- (instancetype)init NS_DESIGNATED_INITIALIZER;

/// Maximum rows produced by any single source query, intermediate node or
/// final result (0 = the default of 1,000,000).  The ceiling applies per node
/// and to the final result, not as a sum across independent leaves.
@property (nonatomic) NSUInteger maximumRows;			// 0 = the configured default
/// Maximum normalized value bytes produced by any single source query,
/// intermediate node or final result (0 = the default of 128 MiB).
@property (nonatomic) unsigned long long maximumBytes;	// 0 = the configured default
/// Maximum bytes of the private SQLite workspace database holding
/// materialized intermediate tables and the root result table (0 = the
/// default of 512 MiB).  SQLite's temporary sort/join spill files are bounded
/// by the engine's file-backed temp store but are not included in this
/// counter.
@property (nonatomic) unsigned long long maximumTemporaryBytes;	// 0 = the configured default
/// Elapsed wall-clock ceiling for the whole execution (0 = the default of 60 s).
@property (nonatomic) NSTimeInterval timeout;			// 0 = the configured default

/// Typed runtime parameter values keyed by declared parameter name (matched
/// ASCII case-insensitively).  Values use JSON-shaped Foundation types:
/// NSNumber for INTEGER and BOOLEAN (a boolean NSNumber, distinct from an
/// integer), NSString for DECIMAL (invariant exact-decimal string), TEXT and
/// DATE/TIME/TIMESTAMP/TIMESTAMPTZ (validated text), and NSNull for an explicit
/// NULL on a declaration carrying NULL.  Values are validated before any
/// source connection or local workspace is opened; they are bound as values
/// and never become identifiers, operators or SQL syntax.  Parameter values
/// are not copied into diagnostics, plans or execution-trace SQL.
@property (copy, nonatomic, nullable) NSDictionary<NSString *, id> *parameterValues;

/// Page applied to the returned result only.
@property (nonatomic) NSUInteger pageLimit;				// 0 = no explicit page
@property (nonatomic) NSUInteger pageOffset;
@property (copy, nonatomic, nullable) NSArray<NSString *> *selectedColumnKeys;

/// Cooperative cancellation.  The executor checks between rows and stages and
/// its SQLite interrupt monitors poll it from their own threads.  Both members
/// are safe to use from any thread, including concurrently: -cancel is
/// idempotent, monotonic for the options object's lifetime and may be called
/// repeatedly or from several threads; `cancelled` observes the request across
/// threads and never clears.  Separate options objects cancel independently.
/// When a cancellation request and the execution timeout are both present at
/// failure classification, cancellation takes precedence (E_CANCELLED).
- (void)cancel;
@property (readonly, nonatomic) BOOL cancelled;

@end

NS_ASSUME_NONNULL_END

#endif
