//
//  MADDatabase.h
//  Reports
//
//  Created by Michael Thomason on 11/9/12.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

// This class is built for subclassing.

#ifndef Reports_MTDatabase_h
#define Reports_MTDatabase_h

#import <MADAPI/MADDatabaseResultsProtocol.h>
#import <MADAPI/MADDatabaseProtocol.h>
#import <MADAPI/MADDatabaseSQLProtocol.h>
#import <MADAPI/MADPluginProtocol.h>

typedef NSString MADSafeQueryField;

NS_ASSUME_NONNULL_BEGIN

extern NSString * const MADSqlTextFromPart;

@protocol MADDatabaseResultsProtocol, MADDatabaseConnectionsProperties;

@class NSMutableArray, MADCredential, MADDatabaseConnection, MADDatabase, MADDatabaseTable, MADDataTable, MADQuery, MADDatabaseField;

@protocol MADErrorHandler <NSObject>
@required
- (void)displayError:(NSError *)error;
@end

@interface MADDatabase : NSObject <MADPluginProtocol, MADDatabaseResultsProtocol, MADDatabaseDataSource, MADDatabaseSQLProtocol, NSSecureCoding, NSCopying>

@property (nonatomic, weak, nullable) id <MADDatabaseResultsProtocol> delegate;
@property (nonatomic, copy, nullable) MADDatabaseConnection *databaseConnection;
@property (nonatomic, strong, nullable) NSMutableArray *errors;
@property (nonatomic, assign, readonly) BOOL isLicensedUser;

+ (NSString *)imageIconName;
+ (NSString *)driverName;
- (NSString *)identifier;
+ (NSString *)identifier;

- (nullable MADCredential *)credentalsWithConnection:(MADDatabaseConnection *)connection;

/// Installs an optional cooperative cancellation check for a running query.
/// The check is copied and may run concurrently with the caller -- on a monitor
/// thread for SQLite, MySQL and PostgreSQL, or on the query thread while FreeTDS
/// polls the socket for SQL Server -- so it must be thread-safe.  Each statement
/// owns its cancellation context and stops/joins it before returning, so a late
/// YES cannot reach a later statement on a reused session.  SQLite calls
/// sqlite3_interrupt; PostgreSQL sends PQcancelBlocking through a private
/// PGcancelConn; MySQL issues KILL QUERY on a control connection (the target
/// session stays usable); SQL Server calls dbcancel/dbsetinterrupt, which ends
/// the per-statement DBPROCESS that the driver already owns and closes.  The
/// base implementation has no connection to interrupt and keeps statement-
/// boundary behaviour.  Pass nil to clear a previously installed check.
- (void)setQueryCancellationCheck:(nullable BOOL (^)(void))check;

- (void)readRow:(NSUInteger)row;

- (void)enumerateTablesFromConnection:(id)dbconn
						   usingBlock:(void (^)(MADDatabaseTable *obj, NSUInteger index, BOOL *stop))block
						   completion:(nullable void (^)(BOOL success, NSError * _Nullable error, NSArray * _Nullable results))completion;

@end

NS_ASSUME_NONNULL_END

#endif
