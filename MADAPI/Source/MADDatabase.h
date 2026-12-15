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
/// A driver that can interrupt a statement in flight (SQLite) installs a
/// monitor thread for the next statement; the monitor evaluates `check` every
/// few milliseconds and calls sqlite3_interrupt when it returns YES, so `check`
/// may run concurrently with the caller and must be thread-safe.  The base
/// implementation ignores the check, so drivers without an in-flight hook
/// (MySQL, PostgreSQL, SQL Server) stop only at statement boundaries.  Pass nil
/// to clear a previously installed check.
- (void)setQueryCancellationCheck:(nullable BOOL (^)(void))check;

- (void)readRow:(NSUInteger)row;

- (void)enumerateTablesFromConnection:(id)dbconn
						   usingBlock:(void (^)(MADDatabaseTable *obj, NSUInteger index, BOOL *stop))block
						   completion:(nullable void (^)(BOOL success, NSError * _Nullable error, NSArray * _Nullable results))completion;

@end

NS_ASSUME_NONNULL_END

#endif
