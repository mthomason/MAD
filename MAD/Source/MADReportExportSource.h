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
#import <MADFoundation/MADDataType.h>

NS_ASSUME_NONNULL_BEGIN

@protocol MADDocumentDataProtocol;

@class MADDataResult, MADDataTableFast, RptqDatabase, RptqQuery, RptqDatabaseSchemaField;

/// Stable machine reason for an export refusal, carried in an NSError's userInfo
/// under `MADReportExportReasonErrorKey`.  Callers (the serve protocol, the CLI
/// and native apps) map these tokens to their own localized diagnostics rather
/// than matching a whole incidental English message.
FOUNDATION_EXPORT NSString * const MADReportExportReasonErrorKey;
/// The report root has no eligible execution result (never refreshed, or a
/// clean first use).  Recovery: refresh the report, then export the reviewed
/// result.
FOUNDATION_EXPORT NSString * const MADReportExportReasonNotRefreshed;
/// A selected non-root node has no committed result.  Recovery: refresh the
/// report and select the node again.
FOUNDATION_EXPORT NSString * const MADReportExportReasonNodeNotRefreshed;
/// The requested format cannot export a non-root node (for example json-report).
FOUNDATION_EXPORT NSString * const MADReportExportReasonNodeUnsupported;

/// Error code in the `MADReportExport` domain for a direct result export with no
/// eligible execution result (`+errorForNoResult`).
FOUNDATION_EXPORT const NSInteger MADReportExportErrorNoEligibleResult;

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

/// Engine-internal verified-result export source (R1.0D2B): rows, columns and
/// row count come exclusively from a verified-mode table attached to an
/// engine-owned verified result handle.  No document query, independent
/// publication pin or pathname lookup is consulted; a reader's full row stream
/// performs a fresh whole-entry verification through the handle.  Returns nil
/// and fills `error` when `table` is not a verified table.
+ (nullable instancetype)verifiedSourceWithTable:(MADDataTableFast *)table
										   error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Engine-internal verified-result export source bound to the requested
/// document query for presentation metadata (driver, SQL description, column
/// names/tables/types/scales).  Rows, row count and column order still come
/// exclusively from the verified table; the table's columns must resolve to
/// the query's declared schema fields and agree on type family and scale.
/// When `fullStreamFreshContentVerification` is NO the caller has already
/// performed fresh whole-entry verification for this delivery boundary, so a
/// full-stream reader revalidates identity/epoch without repeating the
/// whole-file hash.  Existing D2B `verifiedSourceWithTable:` keeps the fresh
/// full-stream verification default.
+ (nullable instancetype)verifiedSourceWithTable:(MADDataTableFast *)table
										document:(id <MADDocumentDataProtocol>)document
										   query:(nullable RptqQuery *)query
				fullStreamFreshContentVerification:(BOOL)fullStreamFreshContentVerification
										   error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Cross-checks a loaded result table's logical columns, type families and
/// decimal scales against the declared schema of the query that produced it,
/// scoped by query identifier (0 selects the report root).  Shared by document
/// result loading and the verified-result presentation binding so both apply
/// one canonical definition check.
+ (BOOL)validateResultTable:(MADDataTableFast *)table
			queryIdentifier:(int64_t)queryIdentifier
				   document:(nullable id <MADDocumentDataProtocol>)document
					  error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// The error every node-scoped read/export returns when the node has no committed
/// result (it has not been refreshed).  Shared so the data exporters and the render
/// exporters refuse an unrefreshed node the same way.
+ (NSError *)errorForUnrefreshedNode:(RptqQuery *)query;

/// The refusal a direct result export returns when the report root has never
/// successfully executed (or its table has no established result schema).  A
/// successful zero-row execution is eligible: its `currentResult` exists, so it
/// exports normally.  The localized message carries explicit Refresh guidance.
+ (NSError *)errorForNoResult;

/// Positive evidence that `document` has an exportable result for `query`:
/// a committed or loaded report-root result (`currentResult`, including an
/// in-memory session result and a supported legacy cache result), the selected
/// non-root node's retained result, or an in-memory result table with an
/// established column schema (a synthetic or legacy document without a
/// result object).  A never-executed document has none of these.
+ (BOOL)documentHasEligibleResult:(id <MADDocumentDataProtocol>)document
							query:(nullable RptqQuery *)query;

/// Validates that a direct result export may run for `document` and `query`.
/// Returns YES when `documentHasEligibleResult:query:` holds, and NO with the
/// node refusal (`node_not_refreshed`), the preserved publication-damage error,
/// or the no-result refusal (`not_refreshed`) otherwise.  An explicit verified
/// export source does not consult this check: its rows were already verified
/// by the delivery boundary.
+ (BOOL)validateExportEligibilityForDocument:(id <MADDocumentDataProtocol>)document
									   query:(nullable RptqQuery *)query
									   error:(NSError * _Nullable __autoreleasing *)error;

/// Declared schema fields for one query's published projection, keyed by the
/// logical result column identifiers that query writes.  `queryIdentifier` 0
/// selects the report's root query (the composed root, or an ordinary report's
/// single query); a positive identifier selects that query node.  Only the
/// requested query's own columns are considered, so identical source aliases in
/// independent composition nodes do not hide each other's declaration.  Returns
/// nil when the document defines no query for that identity; a field whose
/// identifier cannot be resolved by this build is simply absent rather than
/// guessed.  Used to cross-check publication metadata against the definition.
+ (nullable NSDictionary<NSString *, RptqDatabaseSchemaField *> *)
	declaredSchemaFieldsForQueryIdentifier:(int64_t)queryIdentifier
								 document:(id <MADDocumentDataProtocol>)document;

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

/// The declared data type used by the exact transport.  The schema field type is
/// authoritative, except that a schema `Number` column whose verified result column
/// declares exact `Decimal` storage is exact Decimal (a revision-5 document saved
/// before the schema mapping was corrected).  A legacy `Number` result column stays
/// approximate Number.
- (MADDataType)exactDataTypeForColumn:(NSString *)columnKey;

/// The exact-transport stable type token for a column, or nil when neither schema nor
/// result metadata names its type.
- (nullable NSString *)exactColumnType:(NSString *)columnKey;

/// The exact-transport encoding token for a column: "decimal-string", "number",
/// "string", "boolean" or "base64".
- (NSString *)columnEncoding:(NSString *)columnKey;

/// The canonical encoding token for a data type ("decimal-string", "number",
/// "string", "boolean", "base64").
+ (NSString *)encodingNameForDataType:(MADDataType)dataType;

/// The declared decimal scale for a column (schema field decimals, else the result
/// column's declared precision, else 0).
- (NSInteger)columnScale:(NSString *)columnKey;

/// One cell as its exact-transport JSON token.  The returned text is either a JSON
/// string value (quoted is YES, to be JSON-escaped by the caller) or a JSON literal
/// (number, true, false or null).  Fails with `error` rather than approximating a
/// value the column's declared type cannot represent exactly.
- (nullable NSString *)exactJSONTokenForValue:(nullable id)value
									columnKey:(NSString *)columnKey
									 isQuoted:(nullable BOOL *)outQuoted
										error:(NSError * _Nullable __autoreleasing *)error;

/// The exact-transport JSON object for one cell: NSNull, NSNumber (safe integer,
/// Boolean or finite approximate number) or NSString (exact decimal at its declared
/// scale, unsafe integer digits, base64 binary, or text).
- (nullable id)exactJSONValueForValue:(nullable id)value
							columnKey:(NSString *)columnKey
								error:(NSError * _Nullable __autoreleasing *)error;

/// The rows in table order, each keyed by column key; nil when the result has no
/// columns at all.  This legacy error-less API returns a MADDataTableObjectEnumerator
/// when columns exist: preparation, step and conversion failures are carried on
/// that enumerator's `error` property and stop enumeration, but callers that need
/// an explicit NSError should use rowReaderFromRow:limit:error:.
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
