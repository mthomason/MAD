//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADReportExporting.h
//  MAD
//
//  The export seam (docs/developers/cli.md section 5.3, docs/project/registers/ROADMAP.md section 5.2): a format is a
//  class that adopts this protocol and registers itself with MADReportExporterRegistry
//  in +load, not an arm of a switch.  The shape is the driver registry's
//  (MADDatabaseDriverRegistry.h, docs/project/registers/ROADMAP.md section 5.1) -- an implementation protocol
//  and a lookup by name -- so adding "export to markdown" is a new class in a new
//  framework and nothing in the core changes.
//
//  An exporter reads the document through MADDocumentDataProtocol, so a format that
//  needs no rendering works wherever a document opens -- Apple and Linux alike.  A
//  format that needs the render half says so: it registers everywhere and answers
//  +isAvailable NO with a reason where the machinery is absent (json-report off Apple
//  until the render half ports; docs/developers/build/linux.md section 9 Phase E).
//

#ifndef MAD_MADReportExporting_h
#define MAD_MADReportExporting_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@protocol MADDocumentDataProtocol;
@class RptqQuery, MADReportExportSource;

/// The exporter error code for a cooperatively cancelled export.  The export
/// removes only its own staging file and leaves the destination untouched.
#define MADReportExportErrorCancelled ((NSInteger)11)

typedef NS_OPTIONS(NSUInteger, MADReportExportOptions) {
	MADReportExportOptionsNone				= 0,

	/// Pin whatever a writer would otherwise take from the clock, so two runs over an
	/// unchanged report produce identical bytes (the PDF exporter's creation and
	/// modification dates and trailer identifier; MADCLIPinPDFMetadata).
	MADReportExportOptionsDeterministic	= 1 << 0,

	/// Opt in to the exact transport contract where the format supports it: JSON
	/// writes mad.report/2 with typed column metadata, exact decimals and unsafe
	/// integers as canonical strings and binary as base64.  Without this flag the
	/// legacy bytes are unchanged.  A format that cannot honour it is refused rather
	/// than silently downgraded (docs/project/registers/BUGS.md, BUG-052).
	MADReportExportOptionsExactValues	= 1 << 1,
};

/// Thread-safe cooperative cancellation for one export operation.  The process
/// owner (the CLI's SIGINT path, for example) calls -cancel from a dispatch
/// source or another thread while the export runs synchronously.  Exporters and
/// the shared writer poll the token at page, row and commit boundaries; a
/// cancelled export unwinds through its normal failure path, removes the staging
/// file it owns and returns NO without touching the destination.  The atomic
/// replacement boundary is the final rename: cancellation is checked immediately
/// before it and never after it.
@interface MADReportExportCancellation : NSObject

/// Requests cancellation.  Idempotent and safe from any thread.
- (void)cancel;

/// YES after -cancel has been called.
@property (readonly, nonatomic, getter=isCancelled) BOOL cancelled;

/// The error an exporter reports after observing cancellation.
- (NSError *)cancelledError;

/// Installs a token as the current thread's operation-scoped cancellation for
/// the duration of one export.  A nil token is ignored.  Tokens nest; every
/// push must be paired with a pop.  Verified-result observations also poll the
/// installed token between bounded reads; cancelling it stops that observation
/// without invalidating the verified-result handle.
+ (void)pushCurrentCancellation:(nullable MADReportExportCancellation *)cancellation;
+ (void)popCurrentCancellation;

/// The current thread's innermost token, or nil outside an export operation.
+ (nullable MADReportExportCancellation *)currentCancellation;

/// YES when the current thread's innermost token has been cancelled.
+ (BOOL)isCurrentCancelled;

/// The cancellation error when the current operation is cancelled, else nil.
+ (nullable NSError *)currentCancellationError;

@end

@protocol MADReportExporting <NSObject>
@required

/// The name `mad export --format` matches.  Lower case, one word: "text", "csv",
/// "json", "json-report", "pdf".
+ (NSString *)formatName;

/// One line for the usage text: what the format writes.
+ (NSString *)formatDescription;

/// The extension of what it writes, without the dot: "txt", "csv", "json", "pdf".
+ (NSString *)fileExtension;

/// YES for a format that cannot write to a stream and therefore needs --out.
+ (BOOL)requiresOutputPath;

/// NO when this process cannot produce the format -- the machinery is not linked or
/// not ported.  The CLI reports +unavailableReason instead of calling the exporter.
+ (BOOL)isAvailable;

/// Why +isAvailable answers NO; nil when it answers YES.
+ (nullable NSString *)unavailableReason;


/// Writes the document's data in this format to url, or to the standard output when
/// url is nil (only for a format whose +requiresOutputPath is NO).
- (BOOL)exportDocument:(id <MADDocumentDataProtocol>)document
                 toURL:(nullable NSURL *)url
               options:(MADReportExportOptions)options
                 error:(NSError * _Nullable __autoreleasing *)error;

/// Writes one node's data and layout in this format.  `query` nil, or the root, writes
/// the document's default result (the existing `exportDocument:toURL:options:error:`).
/// A non-root node reads its retained result and layout.  A format that only reads the
/// root may ignore a non-nil `query`; the row exporters honor it.
@optional
- (BOOL)exportDocument:(id <MADDocumentDataProtocol>)document
                 query:(nullable RptqQuery *)query
                 toURL:(nullable NSURL *)url
               options:(MADReportExportOptions)options
                 error:(NSError * _Nullable __autoreleasing *)error;

/// YES when this exporter honours MADReportExportOptionsExactValues.  Callers that
/// need exact values must refuse an exporter that does not answer YES instead of
/// sending an approximation (docs/project/registers/BUGS.md, BUG-052).
+ (BOOL)supportsExactValues;

/// YES when this exporter consumes a caller-supplied verified data source
/// (`exportDocument:query:exportSource:toURL:options:error:`) instead of
/// reopening the document's result through MADReportExportSource.  Only
/// data-oriented formats implement this; rendered layout formats do not.
+ (BOOL)supportsVerifiedDataExport;

/// Writes the rows of a caller-supplied verified export source.  The source
/// carries verified rows/columns and the document-bound presentation metadata;
/// the exporter must not replace it with a document lookup.
- (BOOL)exportDocument:(id <MADDocumentDataProtocol>)document
				 query:(nullable RptqQuery *)query
		  exportSource:(MADReportExportSource *)source
				 toURL:(nullable NSURL *)url
			   options:(MADReportExportOptions)options
				 error:(NSError * _Nullable __autoreleasing *)error;

@end

NS_ASSUME_NONNULL_END

#endif
