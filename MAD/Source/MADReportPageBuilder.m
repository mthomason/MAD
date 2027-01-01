//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADReportPageBuilder.m
//  MAD
//
//  See MADReportPageBuilder.h: MADPrintPageRenderer's page walk, moved out of the
//  UIKit subclass so the formats that only want the structure can read it too.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADReportPageBuilder.h"
#import "MADVerifiedResultDelivery.h"
#import "MADVerifiedRenderingInternal.h"

#import "MADImageResource.h"
#import "MADDocumentRenderProtocol.h"
#import "MADDocumentDataProtocol.h"
#import <MADFoundation/MADDataColumn.h>
#import "MADocumentSectionType.h"
#import "MADDocumentObjectDataReference.h"
#import "MADPrintPageElement.h"
#import "MADPrintPageElement+Constructor.h"
#import "MADReportFormatter.h"
#import "MADReportExportSource.h"
#import "MADReportLineRepresentation.h"
#import "MADReportPageRepresentation.h"
#import "MADReportSectionRepresentation.h"
#import "MADReportSectionRowsRepresentation.h"
#import "MADSectionRepresentation.h"
#import "MTPaper.h"
#import "RptqDocument.h"
#import "RptqDocument+Extras.h"
#import "RptqDatabase+Extras.h"
#import "RptqDocumentElement.h"
#import "RptqDocumentElement+Extras.h"
#import "RptqDocumentSection.h"
#import "RptqDocumentSection+Extras.h"
#import "RptqDocumentSectionRows.h"
#import "RptqQuery.h"
#import "RptqQuery+Extras.h"
#import <MAD/RptqStoreContext.h>

#import <MADFoundation/madlog.h>
#import <MADFoundation/MADAggregateDiagnostics.h>

#import <MADSqlite3/MADDataTableFast.h>

#import <CoreFoundation/CFNumber.h>

// The page's four-edge insets; the compat shim answers this off Apple too.
#include <TargetConditionals.h>
#if defined(__APPLE__) && TARGET_OS_OSX
#import <MADCocoaExtensions/CGGeometry+Extras.h>
#else
#import <UIKit/UIGeometry.h>
#endif

static inline CGRect ElementBounds(CGRect, CGPoint);
static inline CGFloat HeightWithVisibility(CGFloat, BOOL);
static inline CGRect SectionBounds(CGRect, CGFloat, BOOL, MADDocumentSectionType, NSUInteger, NSUInteger, CGFloat);

static inline CGRect ElementBounds(CGRect frame, CGPoint bounds) { return CGRectMake(frame.origin.x + bounds.x, frame.origin.y + bounds.y, frame.size.width, frame.size.height); }

static inline CGFloat HeightWithVisibility(CGFloat height, BOOL visibility) { return visibility ? height : CGSizeZero.height; }

// Where a section sits on the page: the page's own box for most of them, and pinned
// to the bottom for the two footers, the way the walk has always placed them.
static inline CGRect SectionBounds(CGRect pageRect, CGFloat sectionHeight,
								   BOOL visility, MADDocumentSectionType sectionType,
								   NSUInteger numberOfPages, NSUInteger pageIndex,
								   CGFloat originY) {

	switch (sectionType) {

		case MADDocumentSectionTypePageFooter:
			originY = pageIndex == numberOfPages - 1 ?  // last page?
				pageRect.origin.y + pageRect.size.height - HeightWithVisibility(sectionHeight, visility) - sectionHeight :
				pageRect.origin.y + pageRect.size.height - HeightWithVisibility(sectionHeight, visility);
			break;

		case MADDocumentSectionTypeReportFooter:
			originY = pageRect.origin.y + pageRect.size.height - sectionHeight;
			break;

		default:
			break;
	}
	return CGRectMake(pageRect.origin.x, originY, pageRect.size.width, HeightWithVisibility(sectionHeight, visility));
}

// The walk's own data-reference delegate: every element it builds asks it for drawing
// attributes, and it answers with the styler's or with none.  Adopted here rather than
// in the header, which is public and MADDocumentObjectDataReference.h is not.
@interface MADReportPageBuilder () <MADDocumentObjectDataReferenceProtocol>
@property (nonatomic, strong, nullable) MADReportRenderGuard *renderRestoreGuard;
@end

@interface MADReportRenderGuard ()
@property (nonatomic, strong, nullable) MADReportFormatter *formatter;
@property (nonatomic, strong, nullable) id state;
@end
@implementation MADReportRenderGuard
- (void)restore {
	MADReportFormatter *formatter = _formatter;
	id state = _state;
	_formatter = nil;
	_state = nil;
	if (formatter != nil && state != nil) {
		[formatter restoreLiveRenderState:state];
	}
}
- (void)dealloc {
	[self restore];
}
@end

// Prepared placement inputs for one stable element definition: the element's own
// local frame (before the section origin is added), its immutable line style and
// its render-scoped field metadata snapshot. Held only while the owning store
// context's edit revision, render node, pinned result generation and result
// table/schema are unchanged.  The element key is weak so a deleted definition
// can be released; the pointer-keyed map is never trusted across a scope change.
@interface MADPreparedElementDefinition : NSObject
@property (nonatomic, weak, nullable) RptqDocumentElement *element;
@property (nonatomic, assign) CGRect localFrame;
@property (nonatomic, strong, nullable) MADReportLineStyle *style;
@property (nonatomic, strong, nullable) id fieldMetadata;
@end
@implementation MADPreparedElementDefinition
@end

@interface MADReportFormatter (MADPreparedRenderScope)
- (nullable MADDataResult *)renderResult;
@end

@interface MADDocumentObjectDataReference (MADPreparedFieldMetadataScope)
- (nullable id)preparedFieldMetadataSnapshot;
- (void)applyPreparedFieldMetadata:(nullable id)metadata;
@end

// Upper bound on retained prepared definitions per builder; beyond it a definition
// is prepared for the placement without being stored, so retained memory cannot
// grow without bound on a pathological layout.
static const NSUInteger MADReportPageBuilderPreparedDefinitionLimit = 8192;

static uint64_t MADPreparedMixString(uint64_t hash, NSString *string) {
	hash = (hash ^ (uint64_t)(string != nil ? string.hash : 0)) * 1099511628211ULL;
	return hash;
}

// Fingerprint of the render table's column metadata that field resolution reads
// (physical order, public identifier, field name and declared type).
static uint64_t MADPreparedTableSchemaFingerprint(MADDataTableFast *table) {
	if (table == nil) return 0;
	uint64_t hash = 1469598103934665603ULL;
	NSArray<NSString *> *keys = table.columnKeys;
	NSDictionary<NSString *, MADDataColumn *> *columns = table.columns;
	hash = (hash ^ (uint64_t)keys.count) * 1099511628211ULL;
	for (NSString *key in keys) {
		hash = MADPreparedMixString(hash, key);
		MADDataColumn *column = columns[key];
		hash = MADPreparedMixString(hash, column.identifier);
		hash = MADPreparedMixString(hash, column.fieldName);
		hash = (hash ^ (uint64_t)(uint32_t)column.type) * 1099511628211ULL;
	}
	return hash;
}

@implementation MADReportPageBuilder {
	__weak NSObject <MADPrintPageRendererDataSourceProtocol> *_dataSource;
	MADImageResourceStore *_imageResources;
	NSMapTable<id, MADPreparedElementDefinition *> *_preparedDefinitions;
	__weak RptqStoreContext *_preparedDefinitionsContext;
	NSUInteger _preparedDefinitionsRevision;
	__weak id <MADPrintPageRendererDataSourceProtocol> _preparedDatasource;
	__weak id <MADDocumentRenderProtocol> _preparedRenderDocument;
	__weak MADDataResult *_preparedResult;
	__weak MADDataTableFast *_preparedTable;
	NSString *_preparedResultIdentifier;
	int64_t _preparedRenderQueryIdentifier;
	uint64_t _preparedTableSchemaFingerprint;
	NSUInteger _preparedLayoutRevision;
	BOOL _preparedDefinitionsEnabled;
}

- (void)resetPreparedDefinitionCache {
	[_preparedDefinitions removeAllObjects];
	_preparedDefinitions = nil;
	_preparedDefinitionsContext = nil;
	_preparedDefinitionsRevision = 0;
	_preparedDatasource = nil;
	_preparedRenderDocument = nil;
	_preparedResult = nil;
	_preparedTable = nil;
	_preparedResultIdentifier = nil;
	_preparedRenderQueryIdentifier = 0;
	_preparedTableSchemaFingerprint = 0;
	_preparedLayoutRevision = 0;
	_preparedDefinitionsEnabled = NO;
}

// Starts a cached preparation generation for one render scope, clearing prepared
// values whenever any dependency that can change prepared geometry, style or
// field metadata changed: the store context and its edit revision (edits,
// undo/redo, field replacement), the node being rendered, the pinned result
// generation, the row table and its column schema, the render document and the
// data source.  Answers NO when the document has no store context (synthetic or
// detached models), in which case each placement is prepared directly without
// retaining anything.
- (BOOL)prepareDefinitionCacheForRenderDocument:(nullable id <MADDocumentRenderProtocol>)renderDocument
									 datasource:(nullable id <MADPrintPageRendererDataSourceProtocol>)datasource
									  formatter:(nullable MADReportFormatter *)formatter
							renderQueryIdentifier:(int64_t)renderQueryIdentifier {
	RptqStoreContext *context = renderDocument.storeContext;
	if (context == nil) {
		[self resetPreparedDefinitionCache];
		return NO;
	}
	MADDataResult *result = [formatter renderResult];
	MADDataTableFast *table = datasource.dataTable;
	NSString *resultIdentifier = result.identifier ?: @"";
	uint64_t fingerprint = MADPreparedTableSchemaFingerprint(table);
	NSUInteger revision = context.changeRevision;
	NSUInteger layoutRevision = formatter != nil ? formatter.derivedLayoutRevision : 0;
	BOOL sameScope = _preparedDefinitions != nil &&
		_preparedLayoutRevision == layoutRevision &&
		_preparedDefinitionsContext == context &&
		_preparedDefinitionsRevision == revision &&
		_preparedDatasource == datasource &&
		_preparedRenderDocument == renderDocument &&
		_preparedRenderQueryIdentifier == renderQueryIdentifier &&
		_preparedResult == result &&
		_preparedTable == table &&
		_preparedTableSchemaFingerprint == fingerprint &&
		(_preparedResultIdentifier == resultIdentifier ||
		 [_preparedResultIdentifier isEqualToString: resultIdentifier]);
	if (!sameScope) {
		[_preparedDefinitions removeAllObjects];
		if (_preparedDefinitions == nil) {
			_preparedDefinitions = [NSMapTable mapTableWithKeyOptions: (NSPointerFunctionsOpaqueMemory | NSPointerFunctionsOpaquePersonality)
														valueOptions: NSPointerFunctionsStrongMemory];
		}
		_preparedDefinitionsContext = context;
		_preparedDefinitionsRevision = revision;
		_preparedDatasource = datasource;
		_preparedRenderDocument = renderDocument;
		_preparedResult = result;
		_preparedTable = table;
		_preparedResultIdentifier = [resultIdentifier copy];
		_preparedRenderQueryIdentifier = renderQueryIdentifier;
		_preparedTableSchemaFingerprint = fingerprint;
		_preparedLayoutRevision = layoutRevision;
	}
	_preparedDefinitionsEnabled = YES;
	return YES;
}

- (void)prepareElement:(RptqDocumentElement *)item
			 reference:(MADDocumentObjectDataReference *)reference
				cached:(BOOL)cached
			localFrame:(CGRect *)outLocalFrame
				 style:(MADReportLineStyle * _Nullable * _Nonnull)outStyle {
	if (cached) {
		MADPreparedElementDefinition *prepared = [_preparedDefinitions objectForKey: item];
		if (prepared != nil && prepared.element == item) {
			*outLocalFrame = prepared.localFrame;
			*outStyle = prepared.style;
			[reference applyPreparedFieldMetadata: prepared.fieldMetadata];
			return;
		}
		if (prepared != nil) [_preparedDefinitions removeObjectForKey: item];
		if (_preparedDefinitions.count < MADReportPageBuilderPreparedDefinitionLimit) {
			MADPreparedElementDefinition *entry = [[MADPreparedElementDefinition alloc] init];
			entry.element = item;
			entry.localFrame = item.frame;
			entry.style = [MADReportLineStyle styleForElement: item];
			entry.fieldMetadata = [reference preparedFieldMetadataSnapshot];
			[_preparedDefinitions setObject: entry forKey: item];
			*outLocalFrame = entry.localFrame;
			*outStyle = entry.style;
			[reference applyPreparedFieldMetadata: entry.fieldMetadata];
			return;
		}
	}
	*outLocalFrame = item.frame;
	*outStyle = [MADReportLineStyle styleForElement: item];
}

#pragma mark - The render side's geometry and preparation

+ (CGRect)pageBounds {
	return [[MTPaper alloc] initWithType: MTPaperTypeLetter].bounds;
}

+ (CGRect)pageTrimBox {
	return UIEdgeInsetsInsetRect([self pageBounds], UIEdgeInsetsMake(1.0, 1.0, 1.0, 1.0));
}

+ (CGRect)pageBoundsForDocument:(id <MADDocumentRenderProtocol>)document {
	if (document != nil && [document respondsToSelector: @selector(paperSize)]) {
		CGSize size = document.paperSize;
		if (size.width > 0.0 && size.height > 0.0) {
			return CGRectMake(0.0, 0.0, size.width, size.height);
		}
	}
	return [self pageBounds];
}

+ (CGRect)pageTrimBoxForDocument:(id <MADDocumentRenderProtocol>)document {
	return UIEdgeInsetsInsetRect([self pageBoundsForDocument: document], UIEdgeInsetsMake(1.0, 1.0, 1.0, 1.0));
}

+ (void)prepareDocumentForRender:(id <MADDocumentRenderProtocol>)document {
	NSError *error = nil;
	if (![self prepareDocumentForRender: document error: &error] && error != nil) {
		os_log_error(GetMadLog(), "%s: render preparation failed: %@", __PRETTY_FUNCTION__,
					 error.localizedDescription);
	}
}

+ (BOOL)prepareDocumentForRender:(id <MADDocumentRenderProtocol>)document
						   error:(NSError * _Nullable __autoreleasing *)error {
	// The reload the viewer runs after a refresh, which the CLI has no view controller
	// to run for it: sort the rows, then lay the report out.  MADPrintPageRenderer
	// draws from the document's own formatter -- not from a second one built alongside
	// it -- so this is the formatter that has to be formatted.
	int64_t renderQueryIdentifier = [document respondsToSelector: @selector(renderQueryIdentifier)]
		? document.renderQueryIdentifier : 0;
	RptqDocument *model = document.activeDocumentModel;
	RptqQuery *renderQuery = nil;
	if (renderQueryIdentifier != 0) {
		renderQuery = (RptqQuery *)[document.storeContext objectForEntity: NSStringFromClass([RptqQuery class])
																identifier: renderQueryIdentifier];
	}
	if (renderQuery == nil) {
		renderQuery = model.rootQuery ?: model.defaultDatabase.defaultQuery;
	}
	BOOL nodeScoped = renderQuery != nil && ![renderQuery isLayoutRootInDocument: model];
	// An export or a prepared pass may already have pinned a specific result.  It is
	// authoritative for both root and node-scoped renders: re-reading nodeResults or
	// currentResult here would allow a publication to swap the generation between the
	// pin and the sort/format below.
	BOOL explicitlyPinned = [document respondsToSelector: @selector(isRenderResultExplicitlyPinned)] &&
							[document respondsToSelector: @selector(pinnedRenderResult)] &&
							document.isRenderResultExplicitlyPinned;
	BOOL canPinForRenderPass = [document respondsToSelector: @selector(pinRenderResult:)] &&
							   [document respondsToSelector: @selector(makeRenderResultPinImplicit)];
	BOOL preparedRootPin = NO;
	MADReportFormatter *reportFormatter = document.reportFormatter;
	NSString *previousOverrideIdentifier = reportFormatter.overrideIdentifier;
	// A rendered result export needs positive evidence of an executed result for
	// the selected root or node before the layout is built.  An explicit export pin
	// (a node result or a source already validated by the exporter) is positive
	// evidence itself.  A clean first use refuses with the shared no-result error
	// instead of relying on a row-read failure from an empty table.
	if (explicitlyPinned) {
		if (document.pinnedRenderResult == nil) {
			if (error != NULL) *error = [MADReportExportSource errorForNoResult];
			return NO;
		}
	} else {
		NSError *eligibilityError = nil;
		if (![MADReportExportSource validateExportEligibilityForDocument: document
																	query: nodeScoped ? renderQuery : nil
																	error: &eligibilityError]) {
			if (error != NULL) *error = eligibilityError;
			return NO;
		}
	}
	// Windows Clang 20.1.8 + GNUstep-2.2 + ARC skips @finally on the normal return
	// path; clean up in @catch and again after the block instead (MADQLExecutor).
	@try {
		MADDataResult *renderResult = nil;
		if (explicitlyPinned) {
			renderResult = document.pinnedRenderResult;
		} else if (nodeScoped) {
			// A leaf/intermediate node owns its retained result.  If it has none, do not
			// substitute the root table (or its pin): that would silently render another
			// query's rows under this node's layout.
			renderResult = renderQueryIdentifier != 0 ? document.nodeResults[@(renderQueryIdentifier)] : nil;
		} else {
			// Capture one published generation before anything is sorted, and keep that
			// snapshot through the format that follows.  A refresh that publishes during
			// preparation must not leave the sorted snapshot paired with a newer result,
			// and a stale implicit pin from an earlier render must not be sorted here.
			MADDataResult *snapshot = document.currentResult;
			if (snapshot != nil && canPinForRenderPass) {
				[document pinRenderResult: snapshot];
				preparedRootPin = YES;
			} else if (snapshot == nil) {
				// A reset or rebind may have cleared the published result while an
				// older implicit pin survived; never let the new render read it.
				if ([document respondsToSelector: @selector(unpinRenderResult)]) {
					[document unpinRenderResult];
				}
			}
			renderResult = snapshot;
		}
		MADDataTableFast *renderTable = renderResult.dataTable;
		if (!nodeScoped && !explicitlyPinned && renderResult == nil && renderTable == nil) {
			renderTable = document.dataTable;
		}
		if (renderQuery != nil && renderTable != nil) {
			// A node-scoped render reads the pinned node result table, whose order must
			// be the node's own group order.  A standard report's table is sorted the
			// same way, through its single query.  Sorting with the query's sort
			// descriptors is what the formatter's keyed row enumerator needs to find
			// group boundaries at all.
			MADDatabase *sortDatabase = [reportFormatter databaseForQuery: renderQuery] ?: document.database;
			[renderTable sortUsingDescriptors: [renderQuery sortDescriptorsForDatabase: sortDatabase]];
		}
		CGRect bounds = [self pageBoundsForDocument: document];
		CGRect trimBox = [self pageTrimBoxForDocument: document];
		// Each prepared render is one layout operation: release any previous
		// operation's private layout scratch and start a fresh one, and restore
		// the caller's cache namespace after the layout has been built so later
		// normal formatting is not left on the preview namespace.
		[reportFormatter discardScratchCaches];
		reportFormatter.overrideIdentifier = renderQueryIdentifier != 0 ? [NSString stringWithFormat: @"madpreview-q%lld", renderQueryIdentifier] : @"madpreview";
		reportFormatter.didRefresh = YES;
		reportFormatter.layoutSize = bounds.size;
		[reportFormatter setMarginUsingPrintableRect: trimBox];
		[document format];
		reportFormatter.overrideIdentifier = previousOverrideIdentifier;
	} @catch (NSException *exception) {
		reportFormatter.overrideIdentifier = previousOverrideIdentifier;
		if (preparedRootPin) {
			[document makeRenderResultPinImplicit];
		}
		@throw;
	}
	if (preparedRootPin) {
		[document makeRenderResultPinImplicit];
	}
	if (reportFormatter.renderError != nil) {
		if (error != NULL) *error = reportFormatter.renderError;
		return NO;
	}
	return YES;
}

+ (nullable instancetype)builderForDocument:(id <MADDocumentRenderProtocol>)document {
	NSError *error = nil;
	MADReportPageBuilder *builder = [self builderForDocument: document error: &error];
	if (builder == nil && error != nil) {
		os_log_error(GetMadLog(), "%s: render builder failed: %@", __PRETTY_FUNCTION__,
					 error.localizedDescription);
	}
	return builder;
}

+ (nullable MADReportRenderGuard *)newRenderGuardAfterPreparingDocument:(id <MADDocumentRenderProtocol>)document
																   error:(NSError * _Nullable __autoreleasing *)error {
	MADReportFormatter *formatter = document.reportFormatter;
	id state = [formatter captureLiveRenderState];
	if (![self prepareDocumentForRender: document error: error]) {
		if (state != nil) [formatter restoreLiveRenderState: state];
		return nil;
	}
	MADReportRenderGuard *guard = [[MADReportRenderGuard alloc] init];
	guard.formatter = state != nil ? formatter : nil;
	guard.state = state;
	return guard;
}

+ (nullable instancetype)builderForDocument:(id <MADDocumentRenderProtocol>)document
									  error:(NSError * _Nullable __autoreleasing *)error {
	MADReportRenderGuard *restoreGuard = [self newRenderGuardAfterPreparingDocument: document error: error];
	if (restoreGuard == nil) return nil;
	MADReportPageBuilder *builder = [[self alloc] initWithDataSource: document];
	builder.renderRestoreGuard = restoreGuard;
	return builder;
}

- (void)restoreDocumentRenderState {
	MADReportRenderGuard *guard = self.renderRestoreGuard;
	self.renderRestoreGuard = nil;
	[guard restore];
}

- (instancetype)initWithDataSource:(NSObject <MADPrintPageRendererDataSourceProtocol> *)dataSource {
	if (self = [super init]) {
		_dataSource = dataSource;
#if defined(__APPLE__)
		_imageResources = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendApple];
#else
		_imageResources = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo];
#endif
	}
	return self;
}

#pragma mark - Operation image resources

- (MADImageResourceStore *)imageResourceStore {
	return _imageResources;
}

- (void)setImageResourceBackend:(MADImageResourceBackend)backend {
	_imageResources = [[MADImageResourceStore alloc] initWithBackend:backend];
}

- (void)setImageResourceDecodedByteLimit:(NSUInteger)decodedByteLimit
						encodedByteLimit:(NSUInteger)encodedByteLimit
							  entryLimit:(NSUInteger)entryLimit {
	_imageResources = [[MADImageResourceStore alloc] initWithBackend:_imageResources.backend
													decodedByteLimit:decodedByteLimit
													encodedByteLimit:encodedByteLimit
														  entryLimit:entryLimit];
}

- (void)setImageResourceSmallObjectEntryLimit:(NSUInteger)smallObjectEntryLimit
					  smallObjectByteAllowance:(NSUInteger)smallObjectByteAllowance {
	_imageResources = [[MADImageResourceStore alloc] initWithBackend:_imageResources.backend
													decodedByteLimit:_imageResources.decodedByteLimit
													encodedByteLimit:_imageResources.encodedByteLimit
														  entryLimit:_imageResources.entryLimit
											  smallObjectEntryLimit:smallObjectEntryLimit
											 smallObjectByteAllowance:smallObjectByteAllowance
											   fieldEncodedByteLimit:_imageResources.fieldEncodedByteLimit
										   fieldPixelBufferByteLimit:_imageResources.fieldPixelBufferByteLimit];
}

#pragma mark - MADDocumentObjectDataReferenceProtocol

// Every element resolves its definition through the walk, and asks for its drawing
// attributes when there is something to draw with.  Off Apple nothing draws, so a
// walk with no styler answers with no attributes rather than with nil.
- (NSDictionary <NSString *, id> *)fontAttributes:(MADDocumentObjectDataReference *)dataRef {
	id <MADDocumentObjectDataReferenceProtocol> styler = self.styler;
	if (styler != nil) {
		return [styler fontAttributes: dataRef];
	}
	return @{};
}

#pragma mark - The walk

- (MADReportPageRepresentation *)buildPageAtIndex:(NSUInteger)pageIndex
									   inPageRect:(CGRect)pageRect
											 draw:(MADReportPageElementDrawBlock)draw {
	NSError *error = nil;
	MADReportPageRepresentation *page = [self buildPageAtIndex:pageIndex
													inPageRect:pageRect
														  draw:draw
														 error:&error];
	if (error != nil) {
		os_log_error(GetMadLog(), "%s Error: %@", __PRETTY_FUNCTION__, error);
	}
	return page;
}

- (MADReportPageRepresentation *)buildPageAtIndex:(NSUInteger)pageIndex
									   inPageRect:(CGRect)pageRect
											 draw:(MADReportPageElementDrawBlock)draw
											error:(NSError * __autoreleasing *)error {

	MAD_AGGREGATE_DIAG_INC(MADDiag_page_builds);
	NSObject <MADPrintPageRendererDataSourceProtocol> *datasource = _dataSource;
	MADReportFormatter *reportFormatter = datasource.reportFormatter;
	if (pageIndex >= reportFormatter.numberOfPages) {
		MAD_AGGREGATE_DIAG_INC(MADDiag_page_build_failures);
		return nil;
	}
	MADVerifiedRenderBinding *verifiedBinding = MADVerifiedRenderBindingForObject(datasource);
	NSError *verifiedSticky = nil;
	if ([datasource respondsToSelector:@selector(verifiedRenderFailure)]) {
		verifiedSticky = [(id<MADVerifiedRenderHostInspection>)datasource verifiedRenderFailure];
	}
	if (verifiedSticky == nil && verifiedBinding != nil) {
		NSError *operationalError = nil;
		if (![verifiedBinding checkOperationalWithError:&operationalError]) {
			verifiedSticky = operationalError;
			if ([datasource respondsToSelector:@selector(noteVerifiedRenderFailure:)]) {
				[(id<MADVerifiedRenderHostInspection>)datasource noteVerifiedRenderFailure:operationalError];
			}
		} else if (reportFormatter.renderError != nil) {
			verifiedSticky = reportFormatter.renderError;
		}
	}
	if (verifiedSticky != nil) {
		MAD_AGGREGATE_DIAG_INC(MADDiag_page_build_failures);
		if (error != NULL) *error = verifiedSticky;
		return nil;
	}

	// One read transaction for the whole page: every cell read would otherwise pay
	// autocommit's journal begin/commit on its own.  See docs/project/registers/BUGS.md "Page draws run one
	// SQLite transaction per cell".  Only the page-bound check above can return
	// early, so the pair below stays balanced.  The transaction is on the data
	// source's pinned table, the same one the cell reads use.
	[datasource beginReadTransaction];

	CGFloat originY = pageRect.origin.y;
	NSUInteger offsetElement = 0;

	id <MADDocumentRenderProtocol> renderDocument = reportFormatter.layout;
	RptqDocument *document = renderDocument.activeDocumentModel;

	// The formatter lays out the render node's bands, but `documentSectionForType:` always
	// answers the document's (root) sections.  When the walk is scoped to a non-root node,
	// resolve that node's own band instead, so its elements fill the bands drawn for it.
	int64_t renderQueryIdentifier = [renderDocument respondsToSelector: @selector(renderQueryIdentifier)]
		? renderDocument.renderQueryIdentifier : 0;
	RptqQuery *renderQuery = renderQueryIdentifier != 0
		? (RptqQuery *)[renderDocument.storeContext objectForEntity: NSStringFromClass([RptqQuery class])
														 identifier: renderQueryIdentifier]
		: nil;
	BOOL nodeScoped = renderQuery != nil && ![renderQuery isLayoutRootInDocument: document];

	NSError *layoutError = nil;
	NSArray <MADSectionRepresentation *> *pageSections = [reportFormatter validatedLayoutForPage:pageIndex error:&layoutError];
	if (pageSections == nil) {
		MAD_AGGREGATE_DIAG_INC(MADDiag_page_build_failures);
		[datasource commitReadTransaction];
		if (error != NULL) {
			*error = layoutError ?: [NSError errorWithDomain:MADReportRenderErrorDomain
														code:MADReportRenderErrorDerivedLayoutCorrupt
													userInfo:@{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The report could not be rendered.", @"Error when the page layout is unavailable.") }];
		}
		return nil;
	}
	[self prepareDefinitionCacheForRenderDocument:renderDocument
									   datasource:datasource
										formatter:reportFormatter
						  renderQueryIdentifier:renderQueryIdentifier];
	MADReportPageRepresentation *pageRepresentation = [[MADReportPageRepresentation alloc] initWithNumberOfSections:0];

	for (MADSectionRepresentation *pageSection in pageSections) {
		RptqDocumentSection *documentSection = nil;
		if (nodeScoped) {
			// A node owns its bands.  If it has no materialized section for this
			// band (for example a layoutless legacy leaf), render the empty band
			// the scoped formatter laid out -- never borrow the root's elements.
			documentSection = [renderQuery layoutSectionForType: pageSection.sectionType level: pageSection.groupLevel];
			if (documentSection == nil) continue;
		} else {
			documentSection = [document documentSectionForType: pageSection.sectionType
													  andLevel: pageSection.groupLevel];
		}
		if (documentSection == nil) continue;

		NSNumber *sectionIdentifier = @(documentSection.identifier);
		CGRect rect = SectionBounds(pageRect, HeightWithVisibility([reportFormatter heightSection:sectionIdentifier], documentSection.visibility), documentSection.visibility, pageSection.sectionType, reportFormatter.numberOfPages, pageIndex, originY);

		NSError *sectionError = nil;
		MADReportSectionRepresentation *sectionRepresentation = [self buildSection: documentSection
																			inRect: rect
																		  pageRect: pageRect
																	   pageSection: pageSection
																		  document: document
																		 pageIndex: pageIndex
																		   ofPages: reportFormatter.numberOfPages
																			offset: originY
																	 offsetElement: offsetElement
																			  draw: draw
																			 error: &sectionError];
		if (sectionRepresentation == nil) {
			MAD_AGGREGATE_DIAG_INC(MADDiag_page_build_failures);
			[datasource commitReadTransaction];
			if (error != NULL) *error = sectionError;
			return nil;
		}

		[pageRepresentation addSection:sectionRepresentation];

		originY += rect.size.height;
	}

	[datasource commitReadTransaction];
	if (verifiedBinding != nil) {
		NSError *lateSticky = nil;
		if ([datasource respondsToSelector:@selector(verifiedRenderFailure)]) {
			lateSticky = [(id<MADVerifiedRenderHostInspection>)datasource verifiedRenderFailure];
		}
		if (lateSticky == nil && reportFormatter.renderError != nil) lateSticky = reportFormatter.renderError;
		if (lateSticky == nil) {
			NSError *operationalError = nil;
			if (![verifiedBinding checkOperationalWithError:&operationalError]) {
				lateSticky = operationalError;
				if ([datasource respondsToSelector:@selector(noteVerifiedRenderFailure:)]) {
					[(id<MADVerifiedRenderHostInspection>)datasource noteVerifiedRenderFailure:operationalError];
				}
			}
		}
		if (lateSticky != nil) {
			MAD_AGGREGATE_DIAG_INC(MADDiag_page_build_failures);
			if (error != NULL) *error = lateSticky;
			return nil;
		}
	}

	return pageRepresentation;
}

- (MADReportSectionRepresentation *)buildSection: (RptqDocumentSection *)documentSection
										  inRect: (CGRect)rect
										pageRect: (CGRect)pageRect
									 pageSection: (MADSectionRepresentation *)pageSection
										document: (RptqDocument *)document
									   pageIndex: (NSUInteger)pageIndex
										 ofPages: (NSUInteger)numberOfPages
										  offset: (CGFloat)originY
								   offsetElement: (NSUInteger)offsetElement
											draw: (MADReportPageElementDrawBlock)draw
										   error: (NSError * __autoreleasing *)error {

	MADReportSectionRepresentation * _Nonnull sectionRepresentation = [[MADReportSectionRepresentation alloc] initWithNumberOfRows:1];
	sectionRepresentation.type = pageSection.sectionType;
	sectionRepresentation.groupLevel = pageSection.groupLevel;
	sectionRepresentation.elementOffset = offsetElement;
	sectionRepresentation.visibility = documentSection.visibility;

	BOOL cacheDefinitions = _preparedDefinitionsEnabled;

	if (sectionRepresentation.visibility) {
		NSObject <MADPrintPageRendererDataSourceProtocol> *datasource = _dataSource;
		NSEnumerator <RptqDocumentSectionRows *> *rowsEnumerator = documentSection.hasRows.objectEnumerator;

		for (RptqDocumentSectionRows *row in rowsEnumerator) {
			NSEnumerator *documentObjectEnumerator = row.hasObjects.objectEnumerator;
			MADReportSectionRowsRepresentation * _Nonnull rowRepresentation = [[MADReportSectionRowsRepresentation alloc] initWithNumberOfSectionRowElements:0];

			for (__kindof RptqDocumentElement *item in documentObjectEnumerator) {

				MADDocumentObjectDataReference *dataReference = [MADDocumentObjectDataReference newDocumentObjectDataReference: datasource
																													  delegate: self
																														  page: pageIndex
																														  item: item
																														itemID: pageSection.detailRowId];
				[dataReference setImageResourceStore: _imageResources];

				// Prepare the definition's own local frame, immutable style and
				// render-scoped field metadata once per stable definition and render
				// scope; each placement adds the actual section origin.  The line
				// carries this frame, so a format that reads the walk places the line
				// where the drawing would.  Preparing before the element is built lets
				// the element's initializer resolve and format its value with the
				// prepared metadata.
				CGRect localFrame = CGRectZero;
				MADReportLineStyle *lineStyle = nil;
				[self prepareElement: item reference: dataReference cached: cacheDefinitions localFrame: &localFrame style: &lineStyle];
				CGRect frame = ElementBounds(localFrame, rect.origin);

				__kindof MADPrintPageElement *drawingObject = [MADPrintPageElement newDocumentObject:dataReference];
				if (drawingObject.renderError != nil) {
					if (error != NULL) *error = drawingObject.renderError;
					return nil;
				}

				// The element is built either way -- its text is resolved in its
				// initializer -- and drawn only when there is a page to draw on.
				if (draw != NULL) {
					draw(drawingObject, frame);
				}

				MADReportLineRepresentation * _Nonnull line = [[MADReportLineRepresentation alloc] initWithObject: drawingObject
																											 type: item.documentObjectType
																											frame: frame];
				// The element's styling is read here, while the page's read transaction
				// is open, so a format that is not Core Graphics can spell the line the
				// way MADElementStylizedText would have drawn it.
				line.style = lineStyle;
				line.elementOffset = offsetElement;
				offsetElement++;

				[rowRepresentation addLine:line];
			}
			NSError *rowError = nil;
			bool addedRow = [sectionRepresentation addRow:rowRepresentation error:&rowError];
			if (!addedRow) {
				if (rowError == nil) {
					rowError = [NSError errorWithDomain:MADReportRenderErrorDomain
												   code:MADReportRenderErrorPageBuildFailed
											   userInfo:@{ NSLocalizedDescriptionKey:
						NSLocalizedString(@"The report page could not add a row.", @"Error when a built report row cannot be added to its section.") }];
				}
				os_log_error(GetMadLog(), "%s", rowError.localizedDescription.UTF8String);
				if (error != NULL) *error = rowError;
				return nil;
			}
		}
	}
	return sectionRepresentation;
}

@end
