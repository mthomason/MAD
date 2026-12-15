//
//  MADDataTableObjectEnumerator.h
//  MAD
//
//  Created by Michael Thomason on 4/21/14.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MADSqlite3_MADDataTableObjectEnumerator_h
#define MADSqlite3_MADDataTableObjectEnumerator_h

#import <Foundation/NSEnumerator.h>

@class MADDatabaseConnection, MADQuery, MADDataColumn, NSError;

NS_ASSUME_NONNULL_BEGIN

@interface MADDataTableObjectEnumerator : NSEnumerator

/// Opens the query and prepares it.  Returns nil and fills `error` when the
/// statement cannot be prepared.
- (nullable instancetype)initWithDatabaseConnection:(MADDatabaseConnection *)databaseConnection
											columns:(NSDictionary <NSString *, MADDataColumn *> *)columns
										 columnKeys:(NSArray <NSString *> *)columnKeys
											  query:(MADQuery *)query
											  error:(NSError * _Nullable __autoreleasing *)error;

/// The same, swallowing a preparation failure as an empty enumerator.
- (nullable instancetype)initWithDatabaseConnection:(MADDatabaseConnection *)databaseConnection
											columns:(NSDictionary <NSString *, MADDataColumn *> *)columns
										 columnKeys:(NSArray <NSString *> *)columnKeys
											 query:(MADQuery *)query;

/// The read failure that stopped enumeration, or nil at the normal end.
@property (nonatomic, readonly, copy, nullable) NSError *error;

/// Finalizes the statement and closes the read connection.  Idempotent.
- (void)close;

@end

NS_ASSUME_NONNULL_END

#endif
