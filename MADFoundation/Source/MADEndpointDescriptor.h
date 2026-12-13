//
//  MADEndpointDescriptor.h
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  The immutable, normalized description of one data source endpoint.  It is
//  the value a credential is bound to: the profile stores the endpoint, the
//  binding records the endpoint it expects, and both are compared before a
//  secret is released.
//
//  Normalization is deliberately fixed so two spellings of the same endpoint
//  produce the same digest:
//
//    * the driver token is one of sqlite3, mysql, postgres, sqlserver; the
//      stored identifiers (Sqlite 3, MySQL, PostgreSQL, TDS) are accepted;
//    * host whitespace is trimmed, DNS names and IP literals are lowercased,
//      IPv4 literals are rewritten without leading zeros, and an IPv6 spelling
//      is otherwise preserved;
//    * host lists and connection-string fragments are rejected;
//    * port 0 means the driver default (MySQL 3306, PostgreSQL 5432,
//      SQL Server 1433); SQLite has no port;
//    * the database keeps its case exactly;
//    * a SQL Server instance is lowercased and included; other drivers reject
//      an instance;
//    * auth is password or none, transport mode and trust policy come from
//      their closed sets.
//
//  `-endpointSHA256` is the MAD-ENDPOINT-V1 digest: SHA-256 over the ASCII
//  bytes "MAD-ENDPOINT-V1", a zero byte, then the ordered UTF-8 values driver,
//  host, decimal port, database, instance, auth, transport mode, server name
//  and trust policy, each prefixed by its 32-bit big-endian length.  An absent
//  instance is encoded as the length 0xffffffff with no bytes.
//
//  An endpoint that names a trust anchor -- the SHA-256 of a CA bundle the
//  caller trusts -- uses MAD-ENDPOINT-V2 instead: the same fields plus the
//  length-prefixed trust-anchor digest under the "MAD-ENDPOINT-V2" prefix.  A
//  v1 digest therefore keeps its exact historical value for every endpoint
//  that uses the platform trust store, and a binding or profile written for a
//  custom CA cannot be satisfied by naming a different one.  The digest is an
//  aid to comparison; authority is the protected binding.
//

#ifndef MADFoundation_MADEndpointDescriptor_h
#define MADFoundation_MADEndpointDescriptor_h

#import <Foundation/NSObject.h>
#import <Foundation/NSArray.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSString.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const MADEndpointErrorDomain;

typedef NS_ENUM(NSInteger, MADEndpointErrorCode) {
	MADEndpointErrorInvalidDriver = 1,
	MADEndpointErrorInvalidHost,
	MADEndpointErrorInvalidPort,
	MADEndpointErrorInvalidDatabase,
	MADEndpointErrorInvalidInstance,
	MADEndpointErrorInvalidSQLitePath,
	MADEndpointErrorInvalidAuth,
	MADEndpointErrorInvalidTransportMode,
	MADEndpointErrorInvalidServerName,
	MADEndpointErrorInvalidTrustPolicy,
	MADEndpointErrorInvalidTrustAnchor,
	MADEndpointErrorInvalidDictionary,
};

/// Driver wire tokens.
FOUNDATION_EXPORT NSString * const MADEndpointDriverSQLite3;	// sqlite3
FOUNDATION_EXPORT NSString * const MADEndpointDriverMySQL;		// mysql
FOUNDATION_EXPORT NSString * const MADEndpointDriverPostgres;	// postgres
FOUNDATION_EXPORT NSString * const MADEndpointDriverSQLServer;	// sqlserver

/// Authentication kinds.
FOUNDATION_EXPORT NSString * const MADEndpointAuthPassword;	// password
FOUNDATION_EXPORT NSString * const MADEndpointAuthNone;		// none

/// Transport modes.  `verify-full` and `verify-ca` require a server name.
FOUNDATION_EXPORT NSString * const MADEndpointTransportModeVerifyFull;	// verify-full
FOUNDATION_EXPORT NSString * const MADEndpointTransportModeVerifyCA;	// verify-ca
FOUNDATION_EXPORT NSString * const MADEndpointTransportModeRequire;		// require
FOUNDATION_EXPORT NSString * const MADEndpointTransportModePrefer;		// prefer
FOUNDATION_EXPORT NSString * const MADEndpointTransportModeAllow;		// allow
FOUNDATION_EXPORT NSString * const MADEndpointTransportModeDisable;		// disable
FOUNDATION_EXPORT NSString * const MADEndpointTransportModePlaintext;	// plaintext

/// Trust policies.  `insecure` is rejected for the verifying modes.
FOUNDATION_EXPORT NSString * const MADEndpointTrustPolicySystem;	// system
FOUNDATION_EXPORT NSString * const MADEndpointTrustPolicyInsecure;	// insecure
FOUNDATION_EXPORT NSString * const MADEndpointTrustPolicyPinned;	// pinned

/// Keys in the error's userInfo: the offending field name and value.
FOUNDATION_EXPORT NSString * const MADEndpointFieldErrorKey;	// NSString
FOUNDATION_EXPORT NSString * const MADEndpointValueErrorKey;	// NSString

@interface MADEndpointDescriptor : NSObject <NSCopying>

@property (nonatomic, copy, readonly) NSString *driver;			// wire token
@property (nonatomic, copy, readonly) NSString *host;			// "" for SQLite
@property (nonatomic, assign, readonly) NSInteger port;			// effective port; 0 for SQLite
@property (nonatomic, copy, readonly) NSString *database;		// case preserved
@property (nonatomic, copy, readonly, nullable) NSString *instance;	// SQL Server only
@property (nonatomic, copy, readonly, nullable) NSString *sqlitePath;	// absolute; SQLite only
@property (nonatomic, copy, readonly) NSString *auth;			// password | none
@property (nonatomic, copy, readonly) NSString *transportMode;
@property (nonatomic, copy, readonly) NSString *serverName;		// may be "" when not verifying
@property (nonatomic, copy, readonly) NSString *trustPolicy;
/// The lowercase SHA-256 of the CA bundle this endpoint trusts, or nil when it
/// uses the platform trust store.  The digest is part of the endpoint identity,
/// so a protected binding that names one cannot be satisfied by another.
@property (nonatomic, copy, readonly, nullable) NSString *trustAnchorSha256;

/// 1 for the historical MAD-ENDPOINT-V1 digest, 2 when a trust anchor is part
/// of the identity.  A v1 endpoint keeps the exact value earlier builds wrote.
@property (nonatomic, readonly) NSInteger fingerprintVersion;

/// Normalizes and validates the fields.  `host` nil is treated as empty and is
/// legal only for SQLite; `database` nil may be derived from the SQLite file
/// name.  `auth`, `transportMode`, `serverName` and `trustPolicy` nil take the
/// driver defaults.  A malformed value returns nil and fills `error`; `error`
/// may be NULL.
+ (nullable instancetype)descriptorWithDriver:(nonnull NSString *)driver
										 host:(nullable NSString *)host
										 port:(NSInteger)port
									 database:(nullable NSString *)database
									 instance:(nullable NSString *)instance
								   sqlitePath:(nullable NSString *)sqlitePath
										 auth:(nullable NSString *)auth
								transportMode:(nullable NSString *)transportMode
								   serverName:(nullable NSString *)serverName
								  trustPolicy:(nullable NSString *)trustPolicy
										error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// The same, with an explicit trust anchor (the SHA-256 of a CA bundle).  A nil
/// anchor is the platform trust store and produces the v1 digest.  An anchor
/// is legal only with the system trust policy and only on a server driver.
+ (nullable instancetype)descriptorWithDriver:(nonnull NSString *)driver
										 host:(nullable NSString *)host
										 port:(NSInteger)port
									 database:(nullable NSString *)database
									 instance:(nullable NSString *)instance
								   sqlitePath:(nullable NSString *)sqlitePath
										 auth:(nullable NSString *)auth
								transportMode:(nullable NSString *)transportMode
								   serverName:(nullable NSString *)serverName
								  trustPolicy:(nullable NSString *)trustPolicy
							trustAnchorSha256:(nullable NSString *)trustAnchorSha256
										error:(NSError * _Nullable __autoreleasing * _Nullable)error;

- (instancetype)init NS_UNAVAILABLE;
- (instancetype)new NS_UNAVAILABLE;

/// Lowercase hexadecimal MAD-ENDPOINT-V1 digest, 64 characters.
- (nonnull NSString *)endpointSHA256;

/// The portable JSON shape.  `instance` is always present (NSNull when absent);
/// `sqlitePath` is present for SQLite and NSNull otherwise.
- (nonnull NSDictionary<NSString *, id> *)portableDictionary;

/// Strict inverse of `-portableDictionary`: unknown, missing or mistyped fields
/// are rejected.
+ (nullable instancetype)descriptorWithPortableDictionary:(nonnull NSDictionary<NSString *, id> *)dictionary
													error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Field-by-field equality, including the SQLite path and the driver token.
- (BOOL)isEqualToEndpoint:(nonnull MADEndpointDescriptor *)other;

@end

NS_ASSUME_NONNULL_END

#endif
