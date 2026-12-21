//
//  MADReportFormatter.h
//  MAD
//
//  Created by Michael Thomason on 3/20/14.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MAD_MADReportFormatter_h
#define MAD_MADReportFormatter_h

#import <MAD/MADTableFormatter.h>
#import <MAD/MADSectionRepresentation.h>

#import <MADFoundation/MADDataType.h>

#import <CoreGraphics/CGGeometry.h>

// The document this formatter lays out is whatever conforms to the render protocol --
// MADocument on Apple, MADHeadlessDocument anywhere -- so the render half is one
// implementation on both platforms (docs/developers/build/linux.md §9 Phase E).
#import <MAD/MADDocumentRenderProtocol.h>

typedef NS_OPTIONS(NSUInteger, MADReportFormatterOptions) {
	MADReportFormatterOptionsNone    = 0,
	MADReportFormatterOptionsMargin  = 1 << 0,
};

@protocol MADReportFormatterDataSource, MADDataProtocol, MADCacheProtocol, MADDocumentRenderProtocol;

// One declaration, and matching the class's own: Apple tolerates the same class
// forward-declared both bare and parameterized in one @class, and a forward
// declaration that disagrees with MADArrayCaching's variance about covariance,
// while GNUstep's clang calls the second an error (the formatter is in the Linux
// build now).
@class RptqDocumentSection, RptqDocument, RptqQuery, MADDatabase, MADPageOptions;
@class MADArrayCaching<ObjectType>;

@interface MADReportFormatter : MADTableFormatter

- (instancetype)initWithDocument: (id <MADDocumentRenderProtocol>)layout
						 options: (MADReportFormatterOptions)options;

+ (instancetype)newReportFormatterWithLayout: (id <MADDocumentRenderProtocol>)layout
									 options: (MADReportFormatterOptions)options;

@property (nonatomic, weak) id <MADDataProtocol> dataDelegate;

//  `reportLayout` contains and object for each page.  Each object in `reportLayout` is an array
//      which represents a page.  The array contains dictionaries for each object on that page.
@property (readonly, nonatomic, strong) MADArrayCaching <NSArray <MADSectionRepresentation *> *> *reportLayout;

@property (readwrite, nonatomic, weak) id <MADReportFormatterDataSource> datasource;
@property (readwrite, nonatomic, weak) id <MADCacheProtocol> cachedDelegate;

@property (readonly, nonatomic, strong) MADPageOptions *page;
@property (readonly, nonatomic, weak) id <MADDocumentRenderProtocol> layout;

@property (readonly, nonatomic) NSUInteger numberOfPages;
@property (readonly, nonatomic) NSUInteger numberOfGroups;

//  Use this to cache in location other than default.
@property (nonatomic, copy, readwrite) NSString *overrideIdentifier;

- (void)format:(CGSize)printableSize;
- (void)format:(CGSize)printableSize contentChanged:(BOOL)contextChanged;

/// Loads the cached page layout/indexes for the current document state.
/// Returns NO with @c renderError set when the cache could not be initialized;
/// callers must not present the empty page array as a successful report.
- (BOOL)loadFromCache:(CGSize)printableSize;

/// Releases the operation-scoped page-layout/index scratch cache and clears
/// the formatter's page arrays.  Call only after a render/export using this
/// formatter has finished (normally or after cancellation); the next format
/// rebuilds the pages.  Published result caches are untouched.
- (void)discardScratchCaches;

/// Releases every decoded page held by the layout/index caches without
/// touching disk (for memory pressure and teardown).
- (void)purgeDecodedLayoutCaches;

/// Decoded-page LRU byte budget applied to the layout/index caches.  Defaults
/// to `MADArrayCachingDefaultDecodedByteBudget`; setting 0 disables retention
/// of decoded pages.  Changing it evicts excess decoded pages immediately and
/// applies to caches created by later formats and rebuilds.
@property (nonatomic) NSUInteger decodedLayoutByteBudget;

/// Reads and validates one page's section placements and its row-ID index,
/// including page-to-record correspondence.  A damaged derived record is
/// discarded and the layout is rebuilt once from the pinned verified rows when
/// allowed; nil with @c error set reports a failure and never partial content.
- (nullable NSArray <MADSectionRepresentation *> *)validatedLayoutForPage:(NSUInteger)pageIndex
																	error:(NSError * _Nullable __autoreleasing *)error;

/// The validated row-ID membership for a page.
- (nullable NSArray <NSNumber *> *)validatedRowIDsForPage:(NSUInteger)pageIndex
													error:(NSError * _Nullable __autoreleasing *)error;

/// Increments whenever the formatter replaces its derived page layout.
@property (readonly, nonatomic) NSUInteger derivedLayoutRevision;

/// The structured failure from the most recent layout/index cache load, or nil
/// after a successful load.  When an override namespace is set (madpreview /
/// madpreview-qN / madprinter) and its private scratch cannot be created, or
/// either cache database cannot be initialized, no shared-cache fallback is
/// used: this error is set, the page arrays stay empty, and callers must report
/// the failure rather than treat zero pages as a successful empty report.
@property (readonly, nonatomic, nullable) NSError *renderError;

- (NSEnumerator <__kindof MADSectionRepresentation *> *)layoutEnumerator:(NSUInteger)pageIndex;

- (CGFloat)heightSection:(NSNumber *)identifier;

- (NSArray <NSNumber *> *)rowIDsForPage:(NSUInteger)pageIndex;

- (void)setLayoutSize:(CGSize)layoutSize;
- (void)setMarginUsingPrintableRect:(CGRect)printableRect;

/// Captures the live formatted layout state (page options, namespace, render
/// error and result document) so a shared exporter that reformats this
/// formatter with preview margins can return it to the document's Viewer
/// layout afterwards.  Answers nil when the formatter has no page layout yet.
- (nullable id)captureLiveRenderState;

/// Restores a state returned by -captureLiveRenderState.  The previous layout is
/// reloaded from the document's shared layout cache (or rebuilt when the cache
/// no longer holds that generation), with the format options, margins and
/// override namespace the live formatter had before the export.
- (void)restoreLiveRenderState:(nullable id)state;

- (NSArray *)newObjectArrayKeyValuesForResultRow:(id)resultRow;
- (void)layoutAddGroupFooterAtLevel:(NSUInteger)groupLevel withRowId:(NSUInteger)rowId;

/// The database whose dialect quotes identifiers for @c query (its own driver type,
/// in a composed document), or the document's database when unresolved.
- (nullable MADDatabase *)databaseForQuery:(nullable RptqQuery *)query;

//  One group-key comparison for a level whose declared type is known.  NULL is
//  first-class: NSNull implements no comparison, so the typed path never sees
//  it.  The typed classes (NSNumber, NSString, NSData) are compared the way the
//  cache's ORDER BY orders them, so equality and row adjacency agree.  Values
//  outside the level's canonical class are a contract violation: pairs of the
//  reader's three classes (a pre-contract cache) are logged once and compared
//  by a safe class-checked fallback; a class the reader can never produce
//  asserts in debug and answers Same in release.  See docs/project/registers/BUGS.md,
//  "MADReportFormatter compares untyped values through id".
+ (NSComparisonResult)compareValue:(id)value withValue:(id)value2 forDataType:(MADDataType)dataType;

@end

#endif
