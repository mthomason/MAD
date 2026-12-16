//
//  MADDataTableFast.h
//  MAD
//
//  Created by Michael Thomason on 4/19/14.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef Reports_MADDataTableFast_h
#define Reports_MADDataTableFast_h

#import <MADFoundation/MADDataTable.h>
#import <MADAPI/MADAliases.h>

@protocol MADCacheProtocol, MADDataProtocol, MADQueryDataBindingProtocol;
@class MADQuery, MADDatabaseSqlite3, MADDataTableObjectEnumerator;

NS_ASSUME_NONNULL_BEGIN

@interface MADDataTableFast : MADDataTable <NSCoding, NSFastEnumeration>

/// The selects connection.  A table built without a cache directory or a cache
/// delegate has none -- `nil` -- and only its in-memory surface is usable.
@property (nonatomic, strong, readonly, nullable) MADDatabaseSqlite3 *databaseForSelects;

@property (nonatomic, weak) IBOutlet id <MADCacheProtocol> cacheDelegate;
@property (nonatomic, weak) IBOutlet id <MADDataProtocol> dataDelegate;

/// The generation token used for the row file's name (`<identifier>.maddb`).  The
/// table keeps its `tag`, and so its `t<tag>` name, which lets a staged generation
/// be written beside the live one and published by swapping the column map.  Set
/// it before the table first opens a connection.
@property (nonatomic, copy, nullable) NSString *cacheFileIdentifier;

/// The row database file this table reads and writes.
@property (nonatomic, strong, readonly, nullable) NSURL *rowDatabaseURL;

/// The cache file lives in this directory.  Pass one when no cache delegate is
/// available -- in a test, say -- and the table resolves its cache URL from it
/// instead of reaching for the application delegate.  `nil` keeps the existing
/// behaviour: the cache delegate's directory, or the app's local cache directory.
- (instancetype)initWithId:(NSUInteger)objectId cacheDirectory:(nullable NSURL *)cacheDirectory;
/// Sets the generation token before the first connection opens, so a caller
/// supplying its own cache directory never creates a tag-named side file.
- (instancetype)initWithId:(NSUInteger)objectId
		cacheFileIdentifier:(nullable NSString *)cacheFileIdentifier
			 cacheDirectory:(nullable NSURL *)cacheDirectory;

/// Marks the table as reading an existing cache/retained generation before its
/// cache delegate or plist is attached: both SQLite connections then open
/// read-only and never CREATE a missing row database.
- (void)prepareForReadOnlyCache;

- (NSString *)tableName;
- (nullable NSString *)columnKeyForColumnName:(NSString *)columnName;
- (NSArray <NSDictionary <NSString *, MADResult *> *> *)whereClauseForGroupKeys:(NSArray <MADResult *> *)groupKeys;

/// The first column's value for the query's first row, or nil when the query yields
/// no row (or cannot run).  Kept for callers that only need a value; the error
/// variant distinguishes an empty result (nil, no error), SQL NULL (@c NSNull), a
/// valid zero (@c \@0), and a prepare, bind, step or conversion failure (nil with
/// @c error set).
- (nullable __kindof NSObject <NSCopying, NSSecureCoding> *)runSelectQuery:(MADQuery <MADQueryDataBindingProtocol> *)query;

/// Runs a select query and reports its failure through @c error.  Returns nil with
/// no error when the query completes without a row; SQL NULL is NSNull.
- (nullable __kindof NSObject <NSCopying, NSSecureCoding> *)runSelectQuery:(MADQuery <MADQueryDataBindingProtocol> *)query
																	   error:(NSError * _Nullable __autoreleasing *)error;

/// The group-key rows.  The error variant reports SQL generation, prepare, bind,
/// step and conversion failures instead of returning a partial array.
- (nullable NSArray <__kindof NSDictionary *> *)objectsForGroupKeys:(NSArray *)groupKeys
															   error:(NSError * _Nullable __autoreleasing *)error;

/// The cell's row, or nil with `error` set when the column is unknown or the read
/// fails -- the same nil-on-failure shape as the base `-dataForRow:error:`.
- (nullable NSDictionary *)dataForRow:(NSUInteger)cacheId
							   column:(NSString *)columnIdentifier
								error:(NSError * __autoreleasing *)error;

/// Overrides MADDataTableCursoring.  A table with no columns has nothing to walk, so
/// this subclass answers nil where the protocol's declaration promises an enumerator.
- (nullable NSEnumerator *)objectEnumerator;

/// A streaming enumerator over the table in its current sort order, skipping
/// `offset` rows and returning at most `limit` rows (NSNotFound for every
/// remaining row).  The slice is applied by SQLite rather than by advancing the
/// cursor, so a page never reads the rows before it.  Nil without an error means
/// the table has no columns to walk.
- (nullable MADDataTableObjectEnumerator *)objectEnumeratorFromRow:(NSUInteger)offset
															  limit:(NSUInteger)limit
															  error:(NSError * _Nullable __autoreleasing *)error;

/// A page draw wraps its cell reads in one read transaction on the selects
/// connection so that each -dataForRow:column:error: call does not pay
/// autocommit's journal begin/commit on its own.  The renderer's draw loop
/// balances the pair; these never touch the inserts (writer) connection.
- (void)beginReadTransaction;
- (void)commitReadTransaction;

/// Finalize prepared statements and close both SQLite connections (the inserts
/// writer and the selects reader), so the row file and column map can be removed
/// immediately.  Windows cannot delete a file while a handle to it is open, and
/// the reader otherwise stays open for the table's whole lifetime.  Idempotent.
- (void)closeConnections;

/// Fast non-finite validation for the refresh path.  Walks only the numeric
/// columns through one raw SQLite cursor, without materializing row dictionaries
/// or sorting, and reports the same detail text as the enumerator walk.  `handled`
/// is NO when the table has no usable SQLite reader and the caller must fall back
/// to its generic path; `incomplete` is YES when the scan cannot confirm every row.
- (BOOL)containsNonFiniteNumericValueWithDetail:(NSString * _Nullable * _Nullable)detail
                                     incomplete:(BOOL * _Nullable)incomplete
                                        handled:(BOOL * _Nullable)handled;

@end

NS_ASSUME_NONNULL_END

#endif
