//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADReportExportSource.h
//  MAD
//
//  One document, read the way every exporter reads it: the identity, the columns in
//  the order the query defines, the rows, and one value's presentation.  An exporter
//  that re-derived any of this would drift from the others, so this is the one place
//  that answers -- and it is deliberately pure Foundation, so a format that needs no
//  rendering works wherever a document opens (docs/developers/build/linux.md section 9 Phase E).
//
//  The columns are the document's *result* columns: the query's active fields, which
//  are the row cache's columns in the same order (MADQuerySelectExpressionActiveFields
//  defines it; docs/project/registers/BUGS.md, the SELECT-list entry).  The rows are keyed by column key,
//  which is what MADDataTableFast hands back.
//

#ifndef MAD_MADReportExportSource_h
#define MAD_MADReportExportSource_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@protocol MADDocumentDataProtocol;

@class MADDataResult, MADDataTableFast, RptqDatabase, RptqQuery;

/// A forward-only reader over one slice of a source's rows.  Each call returns
/// one row keyed by column key, or nil at the end (no error) or on a read
/// failure (error set).  The slice's offset and limit are applied by the
/// SQLite read, so a page or a stream never materializes the whole result.
@interface MADReportRowReader : NSObject

- (nullable NSDictionary <NSString *, id> *)nextRowWithError:(NSError * _Nullable __autoreleasing *)error;
- (void)close;

@end

@interface MADReportExportSource : NSObject

/// Reads the document's query, schema and row table.  Fails when the query generates
/// no SQL -- there is nothing to export then.
+ (nullable instancetype)sourceWithDocument:(id <MADDocumentDataProtocol>)document
									  error:(NSError * _Nullable __autoreleasing *)error;
/// Reads one node's committed result and layout.  `query` nil, or the root, reads the
/// document's current result (the existing `sourceWithDocument:` behavior).  A non-root
/// node reads its retained result from the document's per-node map; it errors when the
/// node has not been refreshed.
+ (nullable instancetype)sourceWithDocument:(id <MADDocumentDataProtocol>)document
					  query:(nullable RptqQuery *)query
					  error:(NSError * _Nullable __autoreleasing *)error;

/// The error every node-scoped read/export returns when the node has no committed
/// result (it has not been refreshed).  Shared so the data exporters and the render
/// exporters refuse an unrefreshed node the same way.
+ (NSError *)errorForUnrefreshedNode:(RptqQuery *)query;

@property (readonly, nonatomic, strong) id <MADDocumentDataProtocol> document;

/// The published generation this source pinned when it was created.  The rows,
/// row count and column map are read from it, so a refresh that completes while an
/// export is running cannot change the export's result mid-stream.  nil when the
/// document has no published result yet; the source then uses the fallback table
/// and row count captured at creation.
@property (readonly, nonatomic, strong, nullable) MADDataResult *result;

/// The table and row count captured at source creation when there is no published
/// result (a legacy or synthetic document).  They are fixed for this source's
/// lifetime so a concurrent publication cannot change its rows mid-export.
@property (readonly, nonatomic, strong, nullable) MADDataTableFast *fallbackTable;
@property (readonly, nonatomic, assign) NSUInteger fallbackRowCount;

/// The stored driver identifier -- "Sqlite 3", "MySQL", "TDS" -- which is a
/// document-format constant (MADDatabaseDriverRegistry.h).
@property (readonly, nonatomic, copy) NSString *driverName;

/// The SQL the document's query generates.
@property (readonly, nonatomic, copy) NSString *sql;

/// The column keys, in the order the SELECT list defines.
@property (readonly, nonatomic, copy) NSArray <NSString *> *columnKeys;

@property (readonly, nonatomic, assign) NSUInteger numberOfRows;

/// The rows the source can actually enumerate: `numberOfRows` when the table
/// has columns, else zero.  This is the row count the CLI reports for data
/// formats (a table without columns has no rows to read).
@property (readonly, nonatomic, assign) NSUInteger enumerableRowCount;

/// The schema field's name for a column key, or the key itself when the document
/// does not name one (a zero-row result still describes its columns this way).
- (NSString *)columnName:(NSString *)columnKey;

/// The schema table's name for a column key, or nil when the document does not name one.
- (nullable NSString *)columnTable:(NSString *)columnKey;

/// The stored data type as a stable token -- "String", "Integer", "Date" -- or nil.
/// Not RptqDatabaseSchemaField +dataTypeDisplay:, which is localized.
- (nullable NSString *)columnType:(NSString *)columnKey;

/// The rows in table order, each keyed by column key; nil when the result has no
/// columns at all.
- (nullable NSEnumerator <NSDictionary <NSString *, id> *> *)rowEnumerator;

/// A forward-only reader over rows starting at `offset` and returning at most
/// `limit` rows (NSNotFound for every remaining row).  The slice is pushed into
/// the SQLite read; only the requested rows are decoded.  Returns nil with no
/// error when the table has no columns, and nil with `error` on failure.
- (nullable MADReportRowReader *)rowReaderFromRow:(NSUInteger)offset
											limit:(NSUInteger)limit
											error:(NSError * _Nullable __autoreleasing *)error;

/// One value as text: NULL is the empty string, binary is base64, a date is ISO 8601,
/// a number is +stringForNumber:, anything else is its -description.  CSV, the text
/// table and the JSON exporter's strings all go through this, so they agree.
- (NSString *)stringForValue:(nullable id)value;

/// The same spelling, with the column's declared decimal scale applied.  A
/// NUMERIC(12,2) value stored as 40 or 1234.5 is "40.00" or "1234.50" in a
/// data export, never a shortened form that changes the declared precision.
- (NSString *)stringForValue:(nullable id)value columnKey:(NSString *)columnKey;

/// The canonical spelling of a number in every format: an integer without a fraction,
/// a real in a locale-independent round-trip form (15 significant digits when they
/// round-trip, 17 when they do not) -- the same string on Apple and on GNUstep.
+ (NSString *)stringForNumber:(NSNumber *)number;

/// The ISO 8601 UTC spelling of a date, "2001-01-12T00:00:00Z", computed from the
/// epoch rather than through a formatter, so the locale cannot reach it.
+ (NSString *)stringForDate:(NSDate *)date;

@end

NS_ASSUME_NONNULL_END

#endif
