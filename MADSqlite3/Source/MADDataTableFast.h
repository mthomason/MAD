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

@protocol MADCacheProtocol, MADDataProtocol, MADQueryDataBindingProtocol, MADVerifiedRowSource;
@class MADQuery, MADDatabaseSqlite3, MADDataTableObjectEnumerator;

NS_ASSUME_NONNULL_BEGIN

/// Engine-internal structural observation produced by a verified-result table
/// load (R1.0D3A).  Records exactly which structural checks ran for the
/// receipt, verified column map and actual SQLite table: file integrity,
/// observed SQLite row count, ordinary-rowid table kind, ordered physical
/// columns and declared SQLite types.  It does not read or validate every
/// cell value; cell validation occurs on consumption.
@interface MADDataTableStructuralObservation : NSObject
/// Row count declared by the verified column map, or nil when the map was not
/// parsed.  This is the recorded declaration, never an observed SQLite count.
@property (nonatomic, readonly, copy, nullable) NSNumber *declaredRowCount;
/// Row count observed by `SELECT COUNT(*)` over the verified table.  Nil means
/// unknown (count not observed); `@0` is an observed empty table.
@property (nonatomic, readonly, copy, nullable) NSNumber *observedRowCount;
/// YES after the SQLite header/page-size/file-size integrity check passed.
@property (nonatomic, readonly) BOOL databaseFileIntegrityVerified;
/// YES after the ordinary-rowid table kind, ordered physical column schema and
/// declared SQLite types matched the verified column map.
@property (nonatomic, readonly) BOOL tableSchemaVerified;
/// YES only when every structural check completed and the declared and
/// observed counts agree.
@property (nonatomic, readonly) BOOL structurallyConsistent;
/// Stable token for the structural refusal, or nil when the load succeeded:
/// `row_count_mismatch`, `row_schema_mismatch`, `database_file_integrity_failed`,
/// `row_count_query_failed`, `row_schema_unreadable`, `column_map_unreadable`
/// or a connection/binding reason supplied by the failing open.
@property (nonatomic, readonly, copy, nullable) NSString *failureReason;
/// Error reported by the failing structural load, or nil on success.
@property (nonatomic, readonly, copy, nullable) NSError *failureError;
/// SQLite primary/extended error code observed at the failure boundary, or 0.
@property (nonatomic, readonly) NSInteger failureSQLiteCode;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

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

/// The most recent failure of cache connection setup/reopen, plist/cache
/// loading, or the bulk-insert connection lifecycle.  Set even when a void
/// operation (-removeAllObjects, -beginBulkInsert, -setCacheDelegate:) or a
/// caller-supplied error pointer would otherwise discard the diagnostic, so a
/// failed reconnect cannot silently leave an empty, reset or stale table.
/// Cleared by a successful reopen/load.
@property (nonatomic, readonly, copy, nullable) NSError *storageError;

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
/// this subclass answers nil.  A preparation failure after columns exist is
/// retained on the returned empty MADDataTableObjectEnumerator's `error` property
/// rather than discarded as nil.
- (nullable NSEnumerator *)objectEnumerator;

/// A streaming enumerator over the table in its current sort order, skipping
/// `offset` rows and returning at most `limit` rows (NSNotFound for every
/// remaining row).  The slice is applied by SQLite rather than by advancing the
/// cursor, so a page never reads the rows before it.  Nil without an error means
/// the table has no columns to walk.  When the caller passes a NULL error pointer,
/// a preparation failure is carried on the returned empty enumerator's `error`
/// property instead of being discarded; when an error pointer is supplied, a
/// preparation failure returns nil and fills it.
- (nullable MADDataTableObjectEnumerator *)objectEnumeratorFromRow:(NSUInteger)offset
															  limit:(NSUInteger)limit
															  error:(NSError * _Nullable __autoreleasing *)error;

/// A page draw wraps its cell reads in one read transaction on the selects
/// connection so that each -dataForRow:column:error: call does not pay
/// autocommit's journal begin/commit on its own.  The renderer's draw loop
/// balances the pair; these never touch the inserts (writer) connection.
/// Enumerates rows whose implicit rowid values are in `cacheIds` through the
/// same connection/enumerator ownership path as other enumerators.
- (NSEnumerator *)enumeratorForRowIds:(NSArray *)cacheIds;

- (void)beginReadTransaction;
- (void)commitReadTransaction;

/// Finalize prepared statements and close both SQLite connections (the inserts
/// writer and the selects reader), so the row file and column map can be removed
/// immediately.  Windows cannot delete a file while a handle to it is open, and
/// the reader otherwise stays open for the table's whole lifetime.  Idempotent.
- (void)closeConnections;

/// Engine-internal verified-result attach (R1.0D2B).  Asks `verifiedSource`, as
/// the live owner, to issue a binding for the exact retained map buffer,
/// `entryGeneration` and `rowDatabaseURL`; a mismatched map/source combination
/// is refused.  The map is parsed only from the owner-issued binding and every
/// SQLite connection and enumerator is acquired through that binding's leased
/// connection factory, never through a pathname reopen.  An ordinary pathname
/// load clears verified state and can never inherit it.
- (BOOL)loadVerifiedMapData:(NSData *)mapData
			entryGeneration:(NSString *)entryGeneration
			 rowDatabaseURL:(NSURL *)rowDatabaseURL
			 verifiedSource:(id<MADVerifiedRowSource>)verifiedSource
					  error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Verified-result load that also returns the structural observation (R1.0D3A).
/// Reuses the same verified binding, map validation, SQLite connection,
/// recount and schema checks as `loadVerifiedMapData:...error:`.  When
/// `outObservation` is non-NULL an immutable observation is always returned,
/// including when the load refuses; `error` may be NULL without changing any
/// verification or structural state.
- (BOOL)loadVerifiedMapData:(NSData *)mapData
			entryGeneration:(NSString *)entryGeneration
			 rowDatabaseURL:(NSURL *)rowDatabaseURL
			 verifiedSource:(id<MADVerifiedRowSource>)verifiedSource
	  structuralObservation:(MADDataTableStructuralObservation * _Nullable * _Nullable)outObservation
					  error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// YES while this table is attached to a verified result source.
@property (nonatomic, readonly) BOOL isVerifiedResult;

/// Engine-internal (R1.0D5): when YES, a verified full-stream enumerator
/// created by this table reuses the fresh whole-entry verification epoch that
/// the verified-result delivery established for the current render operation
/// instead of hashing the row file again. Defaults to NO (fresh on first
/// stream). Set only by the verified-result delivery and only for an operation
/// that already completed fresh ConsumeRows content verification; it never
/// grants verification status or bypasses entry/lease checks.
@property (nonatomic, assign) BOOL verifiedStreamReusesFreshEpoch;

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
