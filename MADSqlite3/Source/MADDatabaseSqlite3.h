//
//  MADDatabaseSqlite3.h
//  MAD
//
//  Created by Michael Thomason on 10/23/13.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef Reports_MADDatabaseSqlite3_h
#define Reports_MADDatabaseSqlite3_h

#import <MADAPI/MADAliases.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADDataTable.h>

#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseCacheProtocol.h>

BOOL Sqlite3StepResultOK(int result);

extern NSString * const MADDatabaseSqlite3ErrorDomain;

typedef NS_ENUM(NSInteger, MADDatabaseSqlite3ErrorCode) {
	MADDatabaseSqlite3ErrorExecuteFailed = 4784,
	MADDatabaseSqlite3ErrorConnectFailed = 4832,
	MADDatabaseSqlite3ErrorFileNotFound  = 4833,
	MADDatabaseSqlite3ErrorValueUnrepresentable = 4786,
};

@class MADDatabaseDataBinding;

@interface MADDatabaseSqlite3 : MADDatabase <MADDatabaseCacheProtocol> {
  @public
	void * /* sqlite3 * */ _database;
}
- (void *)databaseHandle NS_RETURNS_INNER_POINTER;

- (NSString *)identifier;

+ (MADSafeQueryField *)newSafeQueryField:(NSString *)fieldName andTable:(NSString *)tableName;
+ (MADSafeQueryField *)newSafeIdentifier:(NSString *)fieldOrTableName;
- (MADSafeQueryField *)newSafeIdentifier:(NSString *)fieldOrTableName;
- (NSString *)queryKey:(NSString *)fieldName table:(NSString *)tableName;

- (BOOL)bindStatement:(void ** /* sqlite3_stmt ** */)statement withBindings:(MADDatabaseDataBinding *)databinding;

- (void)openDatabase;
- (void)openDatabaseWithFlags:(int)flags;
/// Opens with explicit flags and reports failure.  Cache readers use
/// SQLITE_OPEN_READONLY (never SQLITE_OPEN_CREATE) so a missing row file fails
/// cleanly without creating a 0-byte database.
- (BOOL)openDatabaseWithFlags:(int)flags error:(NSError * _Nullable __autoreleasing *)outError;
- (BOOL)openDatabaseReadOnlyWithError:(NSError * _Nullable __autoreleasing *)outError;

/// Finalize the bulk statement and close the underlying handle, if either is open.
/// Idempotent.  A staged table that will be discarded calls this before its files
/// are removed: Windows cannot delete a file whose handle is still open, and the
/// reader handle otherwise stays open for a table's whole lifetime.
- (void)closeDatabaseConnectionIfOpen;

int compare_string_utf8_localized_asc_collation(void* data, int len1, const void* arg1, int len, const void* arg2);

+ (NSString *)sortDescriptionForColumnType:(MADDataType)columnType
								 ascending:(BOOL)ascending;

/// The explicit SQL collation a cache predicate must carry for a column type, or
/// nil when the column's storage class compares by plain type affinity.  Text
/// types use the same LSASC order as their sort descriptor, and exact decimals
/// use MAD_DECIMAL, so group-scoped equality agrees with the formatter and the
/// cache index (docs/project/registers/BUGS.md, BUG-053).
+ (NSString * _Nullable)collationForColumnType:(MADDataType)columnType;

// The table is narrowed to the write port: the row loop below fills it with
// -removeAllObjects / -addColumn: / -addRowWithDataForFieldKeys: / -endBulkInsert
// and reads nothing back, so a caller can hand over any <MADDataTableWriting>.
- (BOOL)executeSQL: (NSString *)sql
		 fieldKeys: (NSArray *)fieldKeys
	  onConnection: (id)dbconn
   intoResultTable: (id <MADDataTableWriting>)dataTable
	transactionSet: (BOOL)partOfTransactionSet
	returnsResults: (BOOL)returnsResults
	binaryBindings: (NSArray *)binaryBindings
		 withError: (NSError * __autoreleasing *)resultError;

/// Attach another SQLite database file read-only, under `name`, for a composition
/// query.  The connection must be open with SQLITE_OPEN_URI so the read-only URI
/// is honoured; it registers LSASC, so a join that orders or compares a text key
/// works.  Returns NO with `error` when the file is missing or the attachment
/// limit (SQLITE_MAX_ATTACHED) is exceeded.
- (BOOL)attachReadOnlyDatabaseAtURL:(NSURL *)url
							 asName:(NSString *)name
							  error:(NSError * __autoreleasing *)error;

void mad_sqlite3Err(int rc, const char **errName, const char **errMsg);

+ (MADResult *)databaseResultValue:(void *)statement columnNumber:(int)columnNumber;
/// Reads a cache value and converts the exact-decimal TEXT storage of a Decimal or
/// Number column back to NSDecimalNumber (legacy REAL storage stays NSNumber).
+ (MADResult *)databaseResultValue:(void *)statement columnNumber:(int)columnNumber dataType:(MADDataType)dataType;
+ (MADResult *)databaseResultValueCast: (void * /* sqlite3_stmt * */)statement
					   forColumnNumber: (int)columnCounter
							  withType: (MADDataType)type;

+ (NSString *)sqlite3NativeType:(MADDataType)dataType;

/// Folds a SQLite database's write-ahead log into the main file, so the file alone is
/// complete.  Returns YES when the checkpoint completed and the WAL was reset; NO when
/// the database is still held open by another connection and the WAL could not be reset
/// (or when the file could not be opened at all).  Used by the document save path so a
/// reader that extracts only the store sees everything.
+ (BOOL)checkpointStoreAtURL:(NSURL *)storeURL;

@end

#endif
