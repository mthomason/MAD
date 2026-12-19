//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADReportExporterJSON.h
//  MAD
//
//  `--format json`: the document's result set as JSON -- the contract docs/developers/cli.md
//  section 8.3 asks for and docs/developers/data-object.md section 6 says the CLI, a webserver and
//  an AI layer should share.  The shape, one schema rather than three private ones:
//
//    {
//      "format":   "mad.report/1",
//      "document": { "driver": "Sqlite 3" },
//      "query":    { "sql": "SELECT ...", "rowCount": 76 },
//      "columns":  [ { "key", "name", "table", "type" } ],
//      "rows":     [ { "<column key>": <value> } ]
//    }
//
//  Keys are the column keys the query's SELECT list defines -- the qualified
//  "Customer0.City" the SQL itself writes -- and `columns` says what each one is
//  (the schema field's name and table, and its type as a stable token, never the
//  localized +dataTypeDisplay:).  A value is a JSON number, string, or null: NULL is
//  null (the distinction CSV cannot carry), binary is a base64 string, a date is ISO
//  8601.  `rows` objects are one line each; the rest is indented.
//
//  The text is written by this class, not by NSJSONSerialization: the key order is
//  fixed and the number spelling is locale-independent, so two runs -- and the two
//  platforms -- produce the same bytes (the same property the .mad writer is being
//  given; docs/project/registers/BUGS.md, the byte-identity entry).
//
//  json-report is this class with one more member, "report" (MADReportExporterJSONReport);
//  the subclassing seam is -writeEntriesToSink:source:error:.
//

#ifndef MAD_MADReportExporterJSON_h
#define MAD_MADReportExporterJSON_h

#import <Foundation/Foundation.h>

#import <MAD/MADReportExporting.h>

NS_ASSUME_NONNULL_BEGIN

@class MADReportExportSource, MADReportExportWriter;

/// The buffered text sink the JSON exporters write through.  A sink opened on an
/// export writer flushes chunks as it goes, so the rows never accumulate in
/// memory; one opened on an NSMutableString keeps the in-memory append API.
@interface MADReportJSONSink : NSObject

- (instancetype)initWithWriter:(MADReportExportWriter *)writer;
- (instancetype)initWithMutableString:(NSMutableString *)string;

- (void)appendString:(NSString *)string;
- (void)appendFormat:(NSString *)format, ... NS_FORMAT_FUNCTION(1, 2);

/// The first write or encoding failure, or nil while the sink is healthy.
@property (nonatomic, readonly, nullable) NSError *error;

/// Flushes and finishes the underlying writer.  Returns NO and fills `error` on
/// failure, leaving a file destination untouched.
- (BOOL)finishWithError:(NSError * _Nullable __autoreleasing *)error;

/// Abandons the stream and removes any staging file.
- (void)cancel;

@end

@interface MADReportExporterJSON : NSObject <MADReportExporting>

/// This exporter can produce the exact typed <c>mad.report/2</c> transport.
+ (BOOL)supportsExactValues;

/// YES when the export in progress requested MADReportExportOptionsExactValues
/// (mad.report/2).  Set for the duration of one export call.
@property (readonly, nonatomic) BOOL exactValues;

/// Writes the members of the top-level object in schema order to `sink`.  The
/// rows are streamed from the source's slice reader one at a time.
- (BOOL)writeEntriesToSink:(MADReportJSONSink *)sink
                    source:(MADReportExportSource *)source
                     error:(NSError * _Nullable __autoreleasing *)error;

/// Appends the members of the top-level object to an in-memory string.  Kept for
/// callers that already hold a string; the file exporter streams instead.
- (void)appendEntriesToJSON:(NSMutableString *)json
                     source:(MADReportExportSource *)source;

/// A JSON string literal for `string`, quotes included: `"`, `\` and the control
/// characters escaped.
+ (NSString *)quotedString:(NSString *)string;

/// A value's JSON spelling at one level of indentation: a number bare, NULL as null,
/// everything else through MADReportExportSource's presentations and then quoted.
+ (void)appendValue:(nullable id)value to:(NSMutableString *)json source:(MADReportExportSource *)source;

/// The same value spelling into a streaming sink.
+ (void)appendValue:(nullable id)value toSink:(MADReportJSONSink *)sink source:(MADReportExportSource *)source;

/// The value spelling with the column's declared scale applied to numbers, so
/// JSON spells a declared-scale decimal the same way CSV, text and the CLI do.
+ (void)appendValue:(nullable id)value
			 toSink:(MADReportJSONSink *)sink
			 source:(MADReportExportSource *)source
		  columnKey:(nullable NSString *)columnKey;

@end

NS_ASSUME_NONNULL_END

#endif
