//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADReportPageBuilder.h
//  MAD
//
//  The report's page walk, on its own: given a formatted document it builds each
//  page's structure -- the sections in draw order, their rows, and each line's
//  element, frame and resolved text -- and draws it only when the caller hands over a
//  drawing block.  Nothing here is UIKit: MADPrintPageRenderer supplies the block and
//  keeps the UIPrintPageRenderer around it, while a format that wants the report's
//  structure without drawing (json-report, html) reads the same walk with no block at
//  all.  That is what makes the two agree (docs/developers/build/linux.md §9 Phase E).
//
//  It was MADPrintPageRenderer's own -buildPageAtIndex:context:inPageRect: and
//  -buildSection:..., moved; the sequence -- begin a read transaction for the page,
//  resolve every element through MADDocumentObjectDataReference, build one
//  MADReportLineRepresentation per element, commit -- is unchanged.
//

#ifndef MAD_MADReportPageBuilder_h
#define MAD_MADReportPageBuilder_h

#import <Foundation/Foundation.h>

#import <CoreGraphics/CGGeometry.h>

#import <MAD/MADDocumentObjectType.h>
#import <MAD/MADPrintPageRendererDataSource.h>

@class MADPrintPageElement, MADReportPageRepresentation;
@protocol MADDocumentObjectDataReferenceProtocol, MADDocumentRenderProtocol;

NS_ASSUME_NONNULL_BEGIN

/// Draws one element of the page into the caller's own context.  The walk calls it in
/// draw order, with the frame the element's definition places it at.
typedef void (^MADReportPageElementDrawBlock)(__kindof MADPrintPageElement *element, CGRect frame);

/// Restores a document formatter's pre-export live layout.  Returned +1 by
/// +newRenderGuardAfterPreparingDocument:error:; -restore is idempotent and
/// -dealloc performs it when the guard is released.
@interface MADReportRenderGuard : NSObject
- (void)restore;
@end

@interface MADReportPageBuilder : NSObject

/// The page every render-side format lays out on: US Letter by default, or the
/// document's active paper size when one is set, and the 1pt trim the CLI's PDF export
/// has always drawn inside.  One definition, so the PDF, json-report and the HTML
/// formats agree about where a page ends and an element sits.
+ (CGRect)pageBounds;
+ (CGRect)pageTrimBox;
+ (CGRect)pageBoundsForDocument:(nullable id <MADDocumentRenderProtocol>)document;
+ (CGRect)pageTrimBoxForDocument:(nullable id <MADDocumentRenderProtocol>)document;

/// The sequence every render-side format runs before it reads a page: ready the rows,
/// size the formatter to the page and the printable rect, lay the report out.  It is
/// MADCLIDocument's PDF preparation, in one place (docs/developers/build/linux.md §9 Phase E).
+ (void)prepareDocumentForRender:(id <MADDocumentRenderProtocol>)document;

/// The same preparation, reporting a structured failure.  Returns NO with @c error
/// set (and the formatter's @c renderError populated) when the operation-scoped
/// layout scratch or its index/layout cache database could not be initialized; the
/// formatter then has no pages and the failure must not be treated as an empty report.
+ (BOOL)prepareDocumentForRender:(id <MADDocumentRenderProtocol>)document
						   error:(NSError * _Nullable __autoreleasing *)error;

/// The same preparation for a shared exporter, returning a +1 retained guard.
/// When the document already had a formatted live layout (for example an open
/// Viewer document), the guard snapshots it; keep the guard alive until every
/// page of the render pass is built or drawn, then call -restore or release it.
/// The document's own formatter then returns to the live layout, margins and
/// override namespace it had before the export, so an export does not change
/// the Viewer's displayed pagination.  Returns nil with @c error set when the
/// preparation failed (restoring any live layout it had partially replaced).
+ (nullable MADReportRenderGuard *)newRenderGuardAfterPreparingDocument:(id <MADDocumentRenderProtocol>)document
																   error:(NSError * _Nullable __autoreleasing *)error;

/// A builder over a document, prepared as above.
+ (nullable instancetype)builderForDocument:(id <MADDocumentRenderProtocol>)document;

/// A prepared builder, or nil with @c error set when preparation failed.
+ (nullable instancetype)builderForDocument:(id <MADDocumentRenderProtocol>)document
									  error:(NSError * _Nullable __autoreleasing *)error;

- (instancetype)initWithDataSource:(NSObject <MADPrintPageRendererDataSourceProtocol> *)dataSource;

/// Completes a render pass and immediately restores any live layout state the
/// document had before +builderForDocument:... prepared it for a preview/export
/// format.  Safe to call more than once; deallocation performs the same restore
/// if the caller does not call it.
- (void)restoreDocumentRenderState;

/// The object that turns an element's definition into drawing attributes, held weakly.
/// MADPrintPageRenderer is one, with its font-descriptor cache; where nothing is set
/// the walk still resolves every line, which is all a format reads.
@property (nonatomic, weak, nullable) id <MADDocumentObjectDataReferenceProtocol> styler;

/// Builds the page.  `draw` may be NULL, and then nothing is drawn: the page is the
/// walk's structure alone.  Answers nil when the page is past the end of the report.
- (nullable MADReportPageRepresentation *)buildPageAtIndex:(NSUInteger)pageIndex
												inPageRect:(CGRect)pageRect
													  draw:(nullable MADReportPageElementDrawBlock)draw;

/// Builds the page and reports an element-resolution, aggregate-calculation or
/// row-add failure.  The walk stops and answers nil with @c error set; the page
/// representation is not returned or recorded.  A caller drawing into a context
/// may already have drawn earlier elements on that page and must discard the
/// partially drawn output when this fails.
- (nullable MADReportPageRepresentation *)buildPageAtIndex:(NSUInteger)pageIndex
												inPageRect:(CGRect)pageRect
													  draw:(nullable MADReportPageElementDrawBlock)draw
													 error:(NSError * _Nullable __autoreleasing *)error;

@end

NS_ASSUME_NONNULL_END

#endif
