//
//  MADPrintPageRendererReport.m
//  Reports
//
//  Created by Michael Thomason on 1/30/13.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#include <TargetConditionals.h>
#import "MADPrintPageRenderer.h"

#import "RptqDocument.h"
#import "RptqDocument+Extras.h"
#import "RptqDocumentElement.h"
#import "RptqDocumentElement+Extras.h"
#import "RptqDatabase.h"
#import "RptqQueryTable.h"
#import "RptqQueryTable+Extras.h"
#import "RptqQueryField.h"
#import "RptqDatabaseCredentals.h"
#import "RptqDocumentSectionRows.h"
#import "RptqDocumentSection.h"
#import "RptqDocumentSection+Extras.h"
#import "RptqQuery+Extras.h"
#import "RptqDocumentElementAggregate+Extras.h"
#import "RptqDocumentElementBarcode+Extras.h"
#import "RptqDatabaseSchemaField.h"
#import "RptqTextStyle.h"
#import "RptqAlignment.h"
#import "RptqDocumentElementLabel.h"
#import "RptqDocumentElementLabelDataField+Extras.h"
#import "RptqDocumentElementImage.h"
#if defined(__APPLE__) && TARGET_OS_IPHONE
#import "MADocument.h"
#endif
#import "MADParameters+QueryCacheAggregate.h"
#import "MADElementStylizedText.h"
#import "MADPrintPageRendererDataSource.h"
#import "MADDocumentObjectDataReference.h"
#import "MADPrintPageElement.h"
#import "MADPrintPageElement+Constructor.h"
#import "MADSectionRepresentation.h"
#import "MADReportTextRepresentation.h"
#import "MADReportPageRepresentation.h"
#import "MADReportSectionRepresentation.h"
#import "MADReportSectionRowsRepresentation.h"
#import "MADReportLineRepresentation.h"
#import "MADReportPageBuilder.h"

#import <MADQueryCacheAggregateFunctionParamaters.h>

#import <MADCocoaExtensions/MTMath.h>
#import <MADCocoaExtensions/CGGeometry+Extras.h>

#import <MAD/MTPaper.h>
#import <MAD/MADReportFormatter.h>
#import <MADAPI/MADQuery.h>
#import <MADAPI/MADDatabase.h>

#import <MADSqlite3/MADArrayCaching.h>
#import <MADSqlite3/MADDataTableFast.h>

#import <MADAPI/MADDatabaseConnection.h>
#import <MADAPI/MADDatabaseField.h>

#if defined(__APPLE__) && TARGET_OS_OSX
#import <AppKit/AppKit.h>
typedef NSColor MADRendererColor;
static inline CGContextRef MADRendererGetCurrentContext(void) {
	return [NSGraphicsContext currentContext].CGContext;
}
#else
#import <UIKit/UIGraphics.h>
#import <UIKit/UIImage.h>
#import <UIKit/NSStringDrawing.h>
#import <UIKit/UIInterface.h>
#import <UIKit/NSParagraphStyle.h>
typedef UIColor MADRendererColor;
static inline CGContextRef MADRendererGetCurrentContext(void) {
	return UIGraphicsGetCurrentContext();
}
#endif

#import <MADFoundation/madlog.h>
#import <MADFoundation/MADAggregateDiagnostics.h>

static os_log_t log_print;

@class MADBarcode;

static NSString * const MTCachedSizeHorizontal = @"MTCachedSizeHorizontal";
static NSString * const MTCachedSizeVertical = @"MTCachedSizeVertical";

@interface MADPrintPageRenderer ()
	<MADDocumentObjectDataReferenceProtocol>

	//@property (nonatomic, strong) NSArray <__kindof MADAccessibilityLine *> *accessibilityItems;
	@property (nonatomic, assign) NSUInteger accessibilityCurrentPageIndex;
	@property (nonatomic, assign) CGRect accessibilityCurrentPageRect;
	@property (nonatomic, strong, readwrite) MADReportTextRepresentation *textRepresentation;
	@property (nonatomic, weak) NSObject <MADPrintPageRendererDataSourceProtocol> *datasource;
	@property (readwrite, nonatomic, strong) NSMutableDictionary <NSNumber *, MADElementStylizedText *> *fontDescriptors;
	@property (nonatomic, strong) MADReportPageBuilder *pageBuilder;
	@property (nonatomic, copy, readwrite, nullable) NSError *renderError;

- (void)recordRenderError:(nullable NSError *)error;

@end

@implementation MADPrintPageRenderer {
	BOOL _showWaterMark;
	BOOL _accessibilityCacheNeedsUpdate;
	NSUInteger _accessibilityCurrentPageIndex;
}

+ (void)initialize {
	[super initialize];
	if (self == [MADPrintPageRenderer self]) {
		NSString *c = NSStringFromClass([MADPrintPageRenderer class]);
		log_print = os_log_create("com.mad", c.UTF8String);

		if ([[NSUserDefaults standardUserDefaults] valueForKey:MTCachedSizeHorizontal] == nil) {
			[[NSUserDefaults standardUserDefaults] setObject: NSStringFromCGSize(CGSizeZero) forKey: MTCachedSizeHorizontal];
			[[NSUserDefaults standardUserDefaults] setObject: NSStringFromCGSize(CGSizeZero) forKey: MTCachedSizeVertical];
			[[NSUserDefaults standardUserDefaults] synchronize];
			
		}
	}
}

#pragma mark -
#pragma mark Helpers Drawing

+ (void)drawWhiteCanvas:(CGContextRef)ctx pageRect:(CGRect)pageRect {
	[[MADRendererColor whiteColor] setFill];
	CGPathRef path = CGPathCreateWithRect(pageRect, NULL);
	CGContextAddPath(ctx, path);
	CGContextDrawPath(ctx, kCGPathFill);
	CGPathRelease(path);
}

#pragma mark -
#pragma mark NSObject

- (void)dealloc { }

#pragma mark -
#pragma mark Constructors

- (instancetype)initWithDataSource:(NSObject <MADPrintPageRendererDataSourceProtocol> *)datasource {
	if (self = [super init]) {
		self.datasource = datasource;
		_accessibilityCacheNeedsUpdate = NO;
		
		NSMutableDictionary <NSNumber *, MADElementStylizedText *> *fontDescriptors = [[NSMutableDictionary <NSNumber *, MADElementStylizedText *>alloc] init];
		self.fontDescriptors = fontDescriptors;

	}
	return self;
}

#pragma mark -
#pragma mark Propery Overrides

- (MADReportTextRepresentation *)textRepresentation {
	if (_textRepresentation == nil) {
		_textRepresentation = [[MADReportTextRepresentation alloc] initWithPageCount: (NSUInteger)self.datasource.reportFormatter.reportLayout.count];
	}
	return _textRepresentation;
}

- (NSDictionary <NSString *, id> *)fontAttributes:(MADDocumentObjectDataReference *)dataRef {
	__kindof RptqDocumentElement *item = dataRef.item;
	MADElementStylizedText *attt = self.fontDescriptors[@(item.identifier)];
	if (attt == nil) {
		attt = [[MADElementStylizedText alloc] initWithFontName: item.fontname
													   fontSize: item.fontsize
													  textStyle: item.textStyle
											horizontalAlignment: item.alignment.horizontal];
		
		self.fontDescriptors[@(item.identifier)] = attt;
	}
	return attt.fontAttributes;
}

#pragma mark -
#pragma mark Drawing Helpers

+ (MADRendererColor *)backgroundColorForDocumentSectionType:(MADDocumentSectionType)type {
	switch (type) {
		case MADDocumentSectionTypeBody:
			return [MADRendererColor redColor];
			break;
			
		case MADDocumentSectionTypeGroupFooter:
			return [MADRendererColor purpleColor];
			break;
			
		case MADDocumentSectionTypeGroupHeader:
			return [MADRendererColor yellowColor];
			break;
			
		case MADDocumentSectionTypePageFooter:
			return [MADRendererColor grayColor];
			break;
			
		case MADDocumentSectionTypePageHeader:
			return [MADRendererColor greenColor];
			break;
			
		case MADDocumentSectionTypeReportFooter:
			return [MADRendererColor brownColor];
			break;
			
		case MADDocumentSectionTypeReportHeader:
			return [MADRendererColor blueColor];
			break;
			
		default:
			return [MADRendererColor magentaColor];
			break;
	}
}

- (void)setBackgroundColorForDocumentSection:(RptqDocumentSection *)documentSection
									  inRect:(CGRect)rect {

	CGContextRef ctx = MADRendererGetCurrentContext();
	[[MADRendererColor whiteColor] setFill];
	
	switch ([documentSection getDocumentSectionType]) {
		case MADDocumentSectionTypeBody:
			[[MADRendererColor redColor] setFill];
			break;
			
		case MADDocumentSectionTypeGroupFooter:
			[[MADRendererColor purpleColor] setFill];
			break;
			
		case MADDocumentSectionTypeGroupHeader:
			[[MADRendererColor yellowColor] setFill];
			break;
			
		case MADDocumentSectionTypePageFooter:
			[[MADRendererColor grayColor] setFill];
			break;
			
		case MADDocumentSectionTypePageHeader:
			[[MADRendererColor greenColor] setFill];
			break;
			
		case MADDocumentSectionTypeReportFooter:
			[[MADRendererColor brownColor] setFill];
			break;
			
		case MADDocumentSectionTypeReportHeader:
			[[MADRendererColor blueColor] setFill];
			break;
			
		default:
			[[MADRendererColor magentaColor] setFill];
			break;
	}
	
	CGPathRef path = CGPathCreateWithRect(rect, NULL);
	CGContextAddPath(ctx, path);
	CGContextDrawPath(ctx, kCGPathFill);
	CGPathRelease(path);

}

#pragma mark -
#pragma mark Drawing loop

- (void)drawPageAtIndex:(NSUInteger)index inRect:(CGRect)pageRect
					   withTransparentBackground:(BOOL)transparentBackground {
	NSError *error = nil;
	[self drawPageAtIndex:index inRect:pageRect withTransparentBackground:transparentBackground error:&error];
	if (error != nil) {
		[self recordRenderError:error];
		os_log_error(log_print, "%s Error: %@", __PRETTY_FUNCTION__, error);
	}
}

- (void)recordRenderError:(nullable NSError *)error {
	if (error != nil && self.renderError == nil) {
		self.renderError = error;
	}
}

- (BOOL)drawPageAtIndex:(NSUInteger)index
				 inRect:(CGRect)pageRect
withTransparentBackground:(BOOL)transparentBackground
				  error:(NSError * __autoreleasing *)error {
	MAD_AGGREGATE_DIAG_INC(MADDiag_renderer_draws);
	if (self.renderError != nil) {
		if (error != NULL) *error = self.renderError;
		return NO;
	}
	CGContextRef ctx = MADRendererGetCurrentContext();
	if (ctx == NULL) {
		MAD_AGGREGATE_DIAG_INC(MADDiag_renderer_draw_failures);
		NSError *contextError = [NSError errorWithDomain:MADReportRenderErrorDomain
													 code:MADReportRenderErrorPageBuildFailed
												 userInfo:@{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The report page could not be drawn because no drawing context is available.", @"Error when page drawing has no Core Graphics context.") }];
		[self recordRenderError:contextError];
		if (error != NULL) *error = contextError;
		return NO;
	}
	// The header's contract: a transparent page is the page's own drawing over
	// whatever the caller's context already holds, with no white canvas behind it.
	if (!transparentBackground) [MADPrintPageRenderer drawWhiteCanvas: ctx pageRect: pageRect];
	NSError *buildError = nil;
	MADReportPageRepresentation *page = [self buildPageAtIndex:index context:ctx inPageRect:pageRect error:&buildError];
	if (page == nil && buildError != nil) {
		MAD_AGGREGATE_DIAG_INC(MADDiag_renderer_draw_failures);
		[self recordRenderError:buildError];
		if (error != NULL) *error = buildError;
		return NO;
	}
	// A page index outside the report's page count is an expected empty draw
	// (the old void path drew the white canvas and returned); an actual build or
	// element failure always supplies buildError and returns NO.
	return YES;
}

- (void)drawPageAtIndex:(NSUInteger)pageIndex
			withContext:(CGContextRef)ctx
			 inPageRect:(CGRect)pageRect {
	if (self.renderError != nil) return;
	NSError *error = nil;
	[self buildPageAtIndex: pageIndex context: ctx inPageRect: pageRect error: &error];
	if (error != nil) {
		[self recordRenderError:error];
		os_log_error(log_print, "%s Error: %@", __PRETTY_FUNCTION__, error);
	}
}

- (BOOL)drawPageAtIndex:(NSInteger)index
				 inRect:(CGRect)pageRect
				  error:(NSError * __autoreleasing *)error {
	BOOL ok = [self drawPageAtIndex:(NSUInteger)MAX(index, 0)
							 inRect:pageRect
		   withTransparentBackground:NO
							  error:error];
	if (!ok && error != NULL && *error != nil) [self recordRenderError:*error];
	return ok;
}

// The walk is MADReportPageBuilder's -- the same one the formats that draw nothing
// read -- and this method is the renderer's half of it: the font-descriptor cache the
// elements draw through, the drawing block when there is a context to draw into, and
// the text representation the page is recorded in either way.  A caller that only
// wants the structure passes NULL and reads what comes back (MADPrintPageRenderer.h;
// docs/developers/build/linux.md §9 Phase E).
- (MADReportPageRepresentation *)buildPageAtIndex:(NSUInteger)pageIndex
										  context:(CGContextRef)ctx
									   inPageRect:(CGRect)pageRect {
	NSError *error = nil;
	MADReportPageRepresentation *page = [self buildPageAtIndex: pageIndex
													   context: ctx
													inPageRect: pageRect
														 error: &error];
	if (error != nil) {
		os_log_error(log_print, "%s Error: %@", __PRETTY_FUNCTION__, error);
	}
	return page;
}

- (MADReportPageRepresentation *)buildPageAtIndex:(NSUInteger)pageIndex
										  context:(CGContextRef)ctx
									   inPageRect:(CGRect)pageRect
											 error:(NSError * __autoreleasing *)error {
	if (self.renderError != nil) {
		if (error != NULL) *error = self.renderError;
		return nil;
	}
	MADReportPageBuilder *builder = self.pageBuilder;
	builder.styler = self;

	NSError * __autoreleasing localError = nil;
	NSError * __autoreleasing *errorOut = error != NULL ? error : &localError;
	MADReportPageRepresentation *pageRepresentation = nil;
	if (ctx != NULL) {
		pageRepresentation = [builder buildPageAtIndex: pageIndex
											inPageRect: pageRect
												  draw: ^(MADPrintPageElement *element, CGRect frame) {
			[element drawInRect: frame];
		}
												 error: errorOut];
	} else {
		pageRepresentation = [builder buildPageAtIndex: pageIndex inPageRect: pageRect draw: NULL error: errorOut];
	}

	if (pageRepresentation == nil && errorOut != NULL && *errorOut != nil) {
		[self recordRenderError:*errorOut];
	}
	if (pageRepresentation != nil) {
		[self.textRepresentation removeAllPages];
		[self.textRepresentation setPage: pageRepresentation forPageIndex: pageIndex];
	}

	return pageRepresentation;
}

- (MADReportPageBuilder *)pageBuilder {
	if (_pageBuilder == nil) {
		_pageBuilder = [[MADReportPageBuilder alloc] initWithDataSource: self.datasource];
	}
	return _pageBuilder;
}

+ (void)setBackgroundColorForSectionType:(MADDocumentSectionType)type inRect:(CGRect)rect {
	CGContextRef ctx = MADRendererGetCurrentContext();
	[[self backgroundColorForDocumentSectionType:type] setFill];
	CGPathRef path = CGPathCreateWithRect(rect, NULL);
	CGContextAddPath(ctx, path);
	CGContextDrawPath(ctx, kCGPathFill);
	CGPathRelease(path);
}

#pragma mark -
#pragma mark UIPrintPageRender

- (NSInteger)numberOfPages {
	return (NSInteger)(self.datasource.reportFormatter).numberOfPages;
}

- (void)drawPageAtIndex:(NSInteger)index inRect:(CGRect)pageRect {
	NSError *error = nil;
	[self drawPageAtIndex: (unsigned long)labs(index)
				   inRect: pageRect
	withTransparentBackground: NO
					error: &error];
	if (error != nil) {
		[self recordRenderError:error];
		os_log_error(log_print, "%s Error: %@", __PRETTY_FUNCTION__, error);
	}
}

#if defined(__APPLE__) && TARGET_OS_IPHONE
- (void)drawHeaderForPageAtIndex:(NSInteger)index inRect:(CGRect)headerRect {
	[super drawHeaderForPageAtIndex: index
							 inRect: headerRect];
}

- (void)drawContentForPageAtIndex:(NSInteger)index inRect:(CGRect)contentRect {
	[super drawContentForPageAtIndex: index
							  inRect: contentRect];
}

- (void)drawFooterForPageAtIndex:(NSInteger)index inRect:(CGRect)footerRect {
	[super drawFooterForPageAtIndex: index
							 inRect: footerRect];
}
#endif

#pragma mark

- (id)debugQuickLookObject {
	return self.textRepresentation;
}

@end
