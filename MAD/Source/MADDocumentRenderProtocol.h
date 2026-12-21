//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADDocumentRenderProtocol.h
//  MAD
//
//  The render half of a document: what a format that lays pages out needs on top of
//  MADDocumentDataProtocol's data -- the formatter, the sequence the application runs
//  before a render (sort the rows, then format), and the page data source the walk
//  reads every element through.  MADocument conforms, and so does
//  MADHeadlessDocument, which is the same document with no UIDocument underneath:
//  the render half's move off Apple (docs/developers/build/linux.md §9 Phase E) is a conformance, not
//  a fork, so `mad export --format json-report` runs where the data half does.
//
//  The split is the same one Phase D made for the data half: a protocol the renderers
//  take, so a document that can render is a thing rather than a class.  The members
//  are the ones MADReportFormatter and the page walk actually ask for -- the
//  formatter reads `filename`, `storeContext`, `database` and the row table, and
//  hands itself to the document as its data, cache and report data source.
//

#ifndef MAD_MADDocumentRenderProtocol_h
#define MAD_MADDocumentRenderProtocol_h

#import <Foundation/Foundation.h>

#import <MADFoundation/MADCacheProtocol.h>
#import <MADFoundation/MADDataProtocol.h>

#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADPaperType.h>
#import <MAD/MADPrintPageRendererDataSource.h>
#import <MAD/MADReportFormatterDataSourceProtocol.h>

@class MADReportFormatter, MTPaper, MADVisiblePageAggregateScheduler;

@protocol MADDocumentRenderProtocol <MADDocumentDataProtocol, MADDataProtocol, MADCacheProtocol,
									  MADPrintPageRendererDataSourceProtocol, MADReportFormatterDataSource>
@required

/// Ready the rows for the report: sort them the way the query's groupings expect.
/// What the viewer's reload runs and MADCLIDocument runs before a render.  Idempotent.
- (void)prepareForQuery;

/// Lay the report out.  After it, -reportFormatter knows its pages.
- (void)format;

/// The formatter the page renderer draws from and the page count comes from -- the
/// renderer data source's own property, named here because a format reads it.
@property (readwrite, nonatomic, strong) MADReportFormatter *reportFormatter;

/// The document's name, which the formatter carries into its cache identifiers.
@property (readonly, nonatomic, copy) NSString *filename;

/// Drop whatever the designer cached per section, so a re-pagination cannot be drawn
/// from a stale layout.  A document with no designer -- the headless one -- answers
/// with nothing, and the formatter calls it either way (MADReportFormatter
/// -formatDocument).
- (void)resetSectionLayoutManagers;

@optional

/// The document file URL when the render document has one (a saved document or a
/// headless document opened from a file).  The layout dependency identity includes
/// the canonical path so distinct documents can never share a derived layout.
@property (readonly, nonatomic, copy) NSURL *fileURL;

/// The query whose layout and result the renderer draws (0 = the document's default
/// node).  An export of a specific node sets this before it formats, so the formatter
/// reads that node's sections and result; 0 restores the root.
@property (nonatomic, readwrite) int64_t renderQueryIdentifier;

@property (readonly, nonatomic, strong) MTPaper *paper;
@property (readonly, nonatomic) CGSize paperSize;
- (void)setPaperType:(MTPaperType)paperType;

/// Pin the render data source to the document's `currentResult` for the coming
/// format/page pass, so an in-flight operation reads one generation even if a
/// refresh publishes another while it runs.  The formatter calls it before it
/// iterates the rows.
- (void)pinRenderResultToCurrentResult;

/// The generation the render data source is pinned to: the result the last
/// -pinRenderResultToCurrentResult captured, or nil when nothing has pinned yet.
/// The formatter reads its page-index and layout cache key and its group types from
/// this, so they describe the same generation the rows come from.
- (nullable MADDataResult *)pinnedRenderResult;

/// Pin the render data source to a specific result.  An export pins the result it
/// captured so the page walk and its rows describe one generation; a format that
/// follows must not re-pin over it.
- (void)pinRenderResult:(nullable MADDataResult *)result;

/// Clear the render data source's pin, so the next format pins to the live result.
- (void)unpinRenderResult;

/// Keep the render data source's pinned result for the page reads that follow a
/// format, but stop treating it as an export's explicit pin.  The next -format
/// then pins to that call's current result instead of reusing a stale snapshot.
/// A render pass that pinned its own snapshot before sorting calls this in its
/// cleanup; an export's explicit pin is left intact until its own cleanup.
- (void)makeRenderResultPinImplicit;

/// Whether the current pin was set explicitly (an export), and so must survive a
/// following format rather than being re-pinned to the live current result.
- (BOOL)isRenderResultExplicitlyPinned;

/// Optional visible-page aggregate scheduler attached by a Viewer render
/// session to the render data source.  Headless/CLI/print/export paths leave it
/// nil and stay synchronous.
@property (nonatomic, strong, nullable) MADVisiblePageAggregateScheduler *visiblePageAggregateScheduler;

@end

#endif
