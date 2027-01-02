//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIRowOutput.h
//  MAD Designer
//
//  The CLI's row output layer: one typed MADQueryResult, five presentations.
//  Table and text are for a terminal and take a display page; CSV, JSON and
//  NDJSON are data formats and carry every row the result holds.  The writer
//  never asks the terminal for its size: widths come from MADCLIRowOptions.
//

#ifndef MAD_MADCLIRowOutput_h
#define MAD_MADCLIRowOutput_h

#import <Foundation/Foundation.h>
#include <stdio.h>

#import <MADQL/MADQueryResult.h>

NS_ASSUME_NONNULL_BEGIN

/// The row presentations.  `text` is the same fixed-width layout as `table`
/// without ANSI color, for a pipe or a file.
typedef NS_ENUM(NSInteger, MADCLIRowFormat) {
	MADCLIRowFormatTable = 0,
	MADCLIRowFormatText,
	MADCLIRowFormatCSV,
	MADCLIRowFormatJSON,
	MADCLIRowFormatNDJSON,
};

/// One error domain for the output surface.
FOUNDATION_EXPORT NSString * const MADCLIOutputErrorDomain;

typedef NS_ENUM(NSInteger, MADCLIOutputErrorCode) {
	MADCLIOutputErrorUnknownColumn = 1,
	MADCLIOutputErrorWrite,
	MADCLIOutputErrorSerialization,
};

/// The offending column key in an unknown-column error's userInfo.
FOUNDATION_EXPORT NSString * const MADCLIOutputColumnKeyErrorKey;

/// One lazy row of machine values in the selected columns' order: nil ends the
/// sequence (with `error` nil at the end, or filled on a read failure).
typedef NSArray * _Nullable (^MADCLINextRow)(NSError * _Nullable __autoreleasing * _Nullable error);

/// How a result is written.  A nil options object means the defaults.
@interface MADCLIRowOptions : NSObject

/// The presentation.  Table by default.
@property (nonatomic, assign) MADCLIRowFormat format;

/// How many rows a table or text page displays.  0 means the default of 25
/// unless `displayLimitIsExplicit` is YES; a negative value means no limit.
@property (nonatomic, assign) NSInteger displayLimit;

/// Distinguishes an explicit `--limit 0` (columns only) from the default 0.
@property (nonatomic, assign) BOOL displayLimitIsExplicit;

/// Rows skipped before a table or text page.  Data formats ignore it.
@property (nonatomic, assign) NSUInteger offset;

/// Column keys in output order; nil or empty keeps the result's order.  The
/// selection is a projection and applies to every format.
@property (nonatomic, copy, nullable) NSArray<NSString *> *selectedColumnKeys;

/// The table width in terminal cells.  0 means 120.  Never read from the tty.
@property (nonatomic, assign) NSUInteger width;

/// One `key: value` block per record instead of a table.
@property (nonatomic, assign, getter=isVertical) BOOL vertical;

/// Allow ANSI color on the header rule and the NULL marker only.
@property (nonatomic, assign) BOOL color;

/// When YES and the format is table or text, write the JSON object instead
/// (the `--json` presentation).  Explicit data formats keep their format.
@property (nonatomic, assign) BOOL machineJSON;

/// Wrap the JSON object as {"ok":true,"result":{...}}.  Ignored by NDJSON,
/// whose records carry their own type and ok members.
@property (nonatomic, assign) BOOL includeEnvelope;

@end

@interface MADCLIRowWriter : NSObject

/// The canonical name for a format token (table, text, csv, json, ndjson),
/// case-insensitively; nil for an unknown token.
+ (nullable NSString *)formatNameForToken:(NSString *)token;

/// Write `result` in `options.format`; returns nil on success.  Table and text
/// apply `selectedColumnKeys`, `offset` and the display limit.  CSV, JSON and
/// NDJSON are data formats: they ignore `offset` and the display limit and
/// always contain every row the result holds, so page the result before
/// calling when a data page is wanted.  `selectedColumnKeys` applies to every
/// format because it changes the projection, not the row set.
///
/// Table and text headings use the author-facing column name; vertical mode
/// labels a value with its key; CSV writes its header from the keys.
+ (nullable NSError *)writeResult:(MADQueryResult *)result
						  options:(nullable MADCLIRowOptions *)options
						   toFile:(FILE *)file;

/// The JSON object: columns (key, name, type, encoding), rows of machine
/// values (binary as base64, exact decimals and unsafe integers as strings,
/// NULL as null), rowCount, returned and truncated.  All rows and columns.
+ (NSDictionary *)JSONObjectForResult:(MADQueryResult *)result;

/// Newline-delimited JSON: a schema record, one row record per row, then an
/// end record.  On a write error the writer attempts a terminal error record
/// and returns the error.
+ (nullable NSError *)writeNDJSONForResult:(MADQueryResult *)result toFile:(FILE *)file;

/// Stream a CSV result from a lazy row provider.  `columns` are the selected
/// columns in output order and each row's machine values are in that order.
+ (nullable NSError *)writeCSVForColumns:(NSArray<MADQueryColumn *> *)columns
								 nextRow:(MADCLINextRow)nextRow
								  toFile:(FILE *)file;

/// Stream newline-delimited JSON from a lazy row provider.  `rowCount` is the
/// full result's count and `truncated` its page flag; `returned` counts the
/// rows actually written.
+ (nullable NSError *)writeNDJSONForColumns:(NSArray<MADQueryColumn *> *)columns
								   rowCount:(NSUInteger)rowCount
								  truncated:(BOOL)truncated
									nextRow:(MADCLINextRow)nextRow
									 toFile:(FILE *)file;

/// The JSON object shell for a result with its `rows` member replaced by
/// `rowsMarker`, keeping the exact member set and insertion order of the
/// materialized object so streaming can reproduce its bytes.
+ (NSDictionary *)JSONShellObjectForColumns:(NSArray<MADQueryColumn *> *)columns
								   rowCount:(NSUInteger)rowCount
								   returned:(NSUInteger)returned
								  truncated:(BOOL)truncated
								 rowsMarker:(NSString *)rowsMarker;

/// Stream a JSON object whose `rows` member is produced lazily.  `shellObject`
/// is a dictionary carrying `rowsMarker` in place of the rows array; the output
/// matches NSJSONSerialization's compact bytes for the materialized object.
+ (nullable NSError *)writeJSONForColumns:(NSArray<MADQueryColumn *> *)columns
							  shellObject:(NSDictionary *)shellObject
							   rowsMarker:(NSString *)rowsMarker
								  nextRow:(MADCLINextRow)nextRow
								   toFile:(FILE *)file;

@end

/// The result's columns in `selectedColumnKeys` order, or all columns when the
/// list is nil or empty.  Returns nil and fills `error` (unknown column, with
/// MADCLIOutputColumnKeyErrorKey) for a key the result does not have.
FOUNDATION_EXPORT NSArray<MADQueryColumn *> * _Nullable
MADCLIColumnsForResult(MADQueryResult *result,
					   NSArray<NSString *> * _Nullable selectedColumnKeys,
					   NSError * _Nullable * _Nullable error);

/// Write a UTF-8 string and flush, so a buffered failure is reported.  Returns
/// nil on success.  The caller owns `file`.
FOUNDATION_EXPORT NSError * _Nullable MADCLIWriteStringToFile(NSString *string, FILE *file);

/// Resolves the private stdout spool URL for an identifier.  The CLI injects a
/// provider backed by MADURLFactory (with the platform-native path spelling)
/// so this Foundation-only output layer keeps no location or naming policy of
/// its own; standalone output-writer tests supply their own temporary location.
typedef NSURL * _Nullable (^MADCLIStdoutSpoolURLProvider)(NSString *identifier);

/// Installs the resolved stdout spool location provider (nil disables spooling
/// and makes atomic stdout writes fail closed).  Set once before writing.
FOUNDATION_EXPORT void MADCLISetStdoutSpoolURLProvider(MADCLIStdoutSpoolURLProvider _Nullable provider);

/// Write content via `contentWriter` to a private temporary spool and copy it to
/// `output` only after the writer and flush succeed, so a failed stream never
/// leaves partial JSON mixed with an error envelope on standard output.
FOUNDATION_EXPORT NSError * _Nullable MADCLIWriteContentAtomicallyToStdout(FILE *output,
		NSError * _Nullable (^contentWriter)(FILE *file));

/// As above, but runs `validation` (when non-nil) after the content writer has
/// serialized and flushed into the private spool and before any byte is copied
/// to `output`.  A validation error is returned without writing the spool.
FOUNDATION_EXPORT NSError * _Nullable MADCLIWriteContentAtomicallyToStdoutWithValidation(FILE *output,
		NSError * _Nullable (^contentWriter)(FILE *file),
		NSError * _Nullable (^ _Nullable validation)(void));

/// Replace `destinationURL` with the completed sibling staging file without
/// exposing a partial file.  On failure the previous destination is untouched.
/// The CLI injects a platform-native replacement provider (MADFoundation)
/// so long Windows paths replace correctly; the built-in fallback serves
/// standalone Foundation-only tests.
typedef BOOL (^MADCLIFileReplaceURLProvider)(NSURL *stagedURL, NSURL *destinationURL, NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT void MADCLISetFileReplaceURLProvider(MADCLIFileReplaceURLProvider _Nullable provider);
FOUNDATION_EXPORT BOOL MADCLIReplaceOutputFile(NSURL *stagedURL,
											   NSURL *destinationURL,
											   NSError * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END

#endif
