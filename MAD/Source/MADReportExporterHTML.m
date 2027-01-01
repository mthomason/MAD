//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADReportExporterHTML.m
//  MAD
//
//  See MADReportExporterHTML.h.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADReportExporterHTML.h"
#import "MADVerifiedResultDelivery.h"
#import "MADVerifiedRenderingInternal.h"

#import <MAD/MADDocumentRenderProtocol.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>

#import "MADReportExportSource.h"
#import "MADReportExportWriter.h"
#import "MADReportExporterRegistry.h"
#import "MADImageResource.h"
#import "MADReportLineRepresentation.h"
#import "MADReportFormatter.h"
#import "MADReportPageBuilder.h"
#import "MADReportPageRepresentation.h"
#import "MADReportSectionRepresentation.h"
#import "MADReportSectionRowsRepresentation.h"

#import <MAD/MADReportLineStyle.h>

#import <Foundation/NSArray.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSData.h>
#import <Foundation/NSError.h>
#import <Foundation/NSString.h>
#import <Foundation/NSValue.h>

static NSString *MADReportExporterHTMLTypeToken(NSString *, NSString *);
static NSString *MADReportExporterCSSAlignment(MADHorizontalAlignment);
static NSString *MADReportExporterFontName(NSString *);

static const NSUInteger MADReportExporterHTMLSinkFlushThreshold = 262144;

// One export's bytes stream through a bounded UTF-8 buffer to the writer, so a
// report with many pages never holds its whole HTML text in memory.
@interface MADReportExporterHTMLSink : NSObject
@property (nonatomic, strong) MADReportExportWriter *writer;
@property (nonatomic, strong) NSMutableString *buffer;
@property (nonatomic, strong, nullable) NSError *error;
@property (nonatomic) BOOL finished;
- (instancetype)initWithWriter:(MADReportExportWriter *)writer;
- (void)appendString:(NSString *)string;
- (void)appendFormat:(NSString *)format, ... NS_FORMAT_FUNCTION(1, 2);
- (BOOL)finishWithError:(NSError * _Nullable __autoreleasing *)error;
- (void)cancel;
@end

@implementation MADReportExporterHTMLSink

- (instancetype)initWithWriter:(MADReportExportWriter *)writer {
	if (self = [super init]) {
		_writer = writer;
		_buffer = [[NSMutableString alloc] initWithCapacity: MADReportExporterHTMLSinkFlushThreshold];
	}
	return self;
}

- (void)flushChunk {
	if (self.writer == nil || self.error != nil || self.buffer.length == 0) return;
	NSData *data = [self.buffer dataUsingEncoding: NSUTF8StringEncoding];
	if (data == nil) {
		self.error = [NSError errorWithDomain: @"MADReportExport" code: 1
									   userInfo: @{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"The export could not be encoded as UTF-8.", @"Error when the exported text cannot be encoded.") }];
		return;
	}
	[self.buffer setString: @""];
	NSError *writeError = nil;
	if (![self.writer writeData: data error: &writeError]) {
		self.error = writeError ?: [NSError errorWithDomain: @"MADReportExport" code: 5
			userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"The export could not be written.", @"Error when a streamed export write fails without a more specific error.") }];
	}
}

- (void)appendString:(NSString *)string {
	if (self.error != nil || self.finished || string.length == 0) return;
	[self.buffer appendString: string];
	if (self.buffer.length >= MADReportExporterHTMLSinkFlushThreshold) [self flushChunk];
}

- (void)appendFormat:(NSString *)format, ... {
	if (self.error != nil || self.finished) return;
	va_list arguments;
	va_start(arguments, format);
	NSString *text = [[NSString alloc] initWithFormat: format arguments: arguments];
	va_end(arguments);
	[self appendString: text];
}

- (BOOL)finishWithError:(NSError * _Nullable __autoreleasing *)error {
	if (self.finished) {
		if (error) *error = self.error;
		return self.error == nil;
	}
	self.finished = YES;
	if (self.error == nil) [self flushChunk];
	if (self.error != nil) {
		[self.writer cancel];
		if (error) *error = self.error;
		return NO;
	}
	return [self.writer finishWithError: error];
}

- (void)cancel {
	if (self.writer != nil && !self.finished) [self.writer cancel];
	self.finished = YES;
}

@end

@implementation MADReportExporterHTML

+ (void)load {
	[MADReportExporterRegistry registerExporterClass: self];
}

+ (NSString *)formatName {
	return @"html";
}

+ (NSString *)formatDescription {
	return @"the rendered report as one HTML file, one page box per page";
}

+ (NSString *)fileExtension {
	return @"html";
}

+ (BOOL)requiresOutputPath {
	return NO;
}

+ (BOOL)supportsVerifiedRendering {
	return YES;
}

+ (BOOL)isAvailable {
	return YES;
}

+ (NSString *)unavailableReason {
	return nil;
}

- (BOOL)exportDocument:(id <MADDocumentDataProtocol>)document
				 query:(RptqQuery *)query
				 toURL:(NSURL *)url
			   options:(MADReportExportOptions)options
				 error:(NSError * _Nullable __autoreleasing *)error {
	if (query == nil || [query isLayoutRootInDocument: document.activeDocumentModel] ||
		![document conformsToProtocol: @protocol(MADDocumentRenderProtocol)]) {
		return [self exportDocument: document toURL: url options: options error: error];
	}
	MADVerifiedRenderBinding *verifiedBinding = MADVerifiedRenderBindingForObject(document);
	if (verifiedBinding != nil) {
		NSString *requestedIdentifier = [MADVerifiedResultDelivery queryIdentifierForQuery: query
																				  document: document];
		if (![verifiedBinding.queryIdentifier isEqualToString:requestedIdentifier]) {
			if (error != NULL) *error = [MADReportExportSource errorForUnrefreshedNode: query];
			return NO;
		}
		id <MADDocumentRenderProtocol> renderDocument = (id <MADDocumentRenderProtocol>)document;
		int64_t saved = renderDocument.renderQueryIdentifier;
		renderDocument.renderQueryIdentifier = query.identifier;
		BOOL ok = NO;
		@try {
			ok = [self exportDocument: document toURL: url options: options error: error];
		} @catch (NSException *exception) {
			renderDocument.renderQueryIdentifier = saved;
			@throw;
		}
		renderDocument.renderQueryIdentifier = saved;
		return ok;
	}
	MADDataResult *nodeResult = document.nodeResults[@(query.identifier)];
	if (nodeResult == nil) {
		if (error != NULL) *error = [MADReportExportSource errorForUnrefreshedNode: query];
		return NO;
	}
	id <MADDocumentRenderProtocol> renderDocument = (id <MADDocumentRenderProtocol>)document;
	int64_t saved = renderDocument.renderQueryIdentifier;
	renderDocument.renderQueryIdentifier = query.identifier;
	BOOL pinned = [renderDocument respondsToSelector: @selector(pinRenderResult:)] && [renderDocument respondsToSelector: @selector(unpinRenderResult)];
	if (pinned) [renderDocument pinRenderResult: nodeResult];
	BOOL ok = NO;
	@try {
		ok = [self exportDocument: document toURL: url options: options error: error];
	} @catch (NSException *exception) {
		if (pinned) [renderDocument unpinRenderResult];
		renderDocument.renderQueryIdentifier = saved;
		@throw;
	}
	if (pinned) [renderDocument unpinRenderResult];
	renderDocument.renderQueryIdentifier = saved;
	return ok;
}

- (BOOL)exportDocument:(id <MADDocumentDataProtocol>)document
				 toURL:(NSURL *)url
			   options:(MADReportExportOptions)options
				 error:(NSError * _Nullable __autoreleasing *)error {

	if (![document conformsToProtocol: @protocol(MADDocumentRenderProtocol)]) {
		if (error) {
			*error = [NSError errorWithDomain: @"MADReportExport"
										 code: 3
									 userInfo: @{ NSLocalizedDescriptionKey:
					 NSLocalizedString(@"the facsimile needs a document that renders (MADDocumentRenderProtocol); " @"--format html-flow is the reflowable one and needs no more.", @"Error when the HTML facsimile export has no renderable document.") }];
		}
		return NO;
	}

	id <MADDocumentRenderProtocol> renderDocument = (id <MADDocumentRenderProtocol>)document;
	NSError *prepareError = nil;
	MADReportPageBuilder *builder = [MADReportPageBuilder builderForDocument: renderDocument error: &prepareError];
	if (builder == nil) {
		if (error) *error = prepareError ?: [NSError errorWithDomain: @"MADReportExport" code: 5
															   userInfo: @{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"The report could not be rendered.", @"Error when the report layout cache could not be initialized.") }];
		return NO;
	}
	[builder setImageResourceBackend: MADImageResourceBackendValidationOnly];
	CGRect pageBounds = [MADReportPageBuilder pageBoundsForDocument: renderDocument];
	CGRect trimBox = [MADReportPageBuilder pageTrimBoxForDocument: renderDocument];
	MADReportFormatter *reportFormatter = renderDocument.reportFormatter;

	MADReportExportWriter *writer = [MADReportExportWriter streamingWriterToURL: url error: error];
	if (writer == nil) { [builder restoreDocumentRenderState]; return NO; }
	MADReportExporterHTMLSink *html = [[MADReportExporterHTMLSink alloc] initWithWriter: writer];
	[html appendString: @"<!doctype html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n"];
	[html appendFormat: @"<title>%@</title>\n", [MADReportExporterHTML escapedString: renderDocument.filename]];
	[html appendString: @"<style>\n"];
	[html appendString: @"@page { size: "];
	[self appendPageSize: pageBounds.size toHTML: html];
	[html appendString: @"; margin: 0 }\n"];
	[html appendString: @"html, body { margin: 0; padding: 0 }\n"];
	[html appendString: @"body { background: #fff; color: #000 }\n"];
	// One box per page, the page's own size, broken before every page but the first --
	// `break-before` is what a current browser reads and `page-break-before` what an
	// older print path does.
	[html appendString: @".page { position: relative; overflow: hidden; break-before: page; page-break-before: always }\n"];
	[html appendString: @".page:first-of-type { break-before: auto; page-break-before: auto }\n"];
	// The renderer's line-break rule, spelled the way CSS spells it: one line, clipped,
	// with an ellipsis (MADElementStylizedText sets NSLineBreakByTruncatingTail).  `pre`
	// keeps the resolved text exactly, spaces and all.
	[html appendString: @".line { position: absolute; white-space: pre; overflow: hidden; text-overflow: ellipsis; line-height: normal }\n"];
	[html appendString: @"</style>\n</head>\n<body>\n"];

	NSUInteger pageIndex = 0;
	for (pageIndex = 0; pageIndex < reportFormatter.numberOfPages; pageIndex++) {
		if (html.error != nil) break;
		if ([MADReportExportCancellation isCurrentCancelled]) {
			[html cancel];
			[builder restoreDocumentRenderState];
			if (error) *error = [MADReportExportCancellation currentCancellationError];
			return NO;
		}
		MADReportPageRepresentation *page = nil;
		NSError *pageError = nil;
		@autoreleasepool {
			page = [builder buildPageAtIndex: pageIndex inPageRect: trimBox draw: NULL error: &pageError];
		}
		if (page == nil) {
			[html cancel];
			[builder restoreDocumentRenderState];
			if (error) {
				*error = pageError ?: [NSError errorWithDomain: @"MADReportExport"
														  code: 5
													  userInfo: @{ NSLocalizedDescriptionKey:
					NSLocalizedString(@"The report page could not be rendered.", @"Error when HTML export cannot render a page.") }];
			}
			return NO;
		}
		@autoreleasepool {
			[self appendPage: page index: pageIndex pageSize: pageBounds.size toHTML: html];
		}
	}
	if (html.error != nil) {
		NSError *writeError = html.error;
		[html cancel];
		[builder restoreDocumentRenderState];
		if (error) *error = writeError;
		return NO;
	}

	[html appendString: @"</body>\n</html>\n"];

	BOOL finished = [html finishWithError: error];
	[builder restoreDocumentRenderState];
	return finished;
}

#pragma mark - Pages

- (void)appendPage:(MADReportPageRepresentation *)page index:(NSUInteger)pageIndex pageSize:(CGSize)pageSize toHTML:(MADReportExporterHTMLSink *)html {

	[html appendFormat: @"<div class=\"page\" data-index=\"%lu\" style=\"", (unsigned long)pageIndex];
	[self appendSize: pageSize toHTML: html];
	[html appendString: @"\">\n"];

	for (MADReportSectionRepresentation *section in [page allSections]) {
		for (MADReportSectionRowsRepresentation *row in [section allRows]) {
			@autoreleasepool {
				for (MADReportLineRepresentation *line in [row allLines]) {
					[self appendLine: line toHTML: html];
				}
			}
		}
	}

	[html appendString: @"</div>\n"];
}

- (void)appendLine:(MADReportLineRepresentation *)line toHTML:(MADReportExporterHTMLSink *)html {

	NSString *kind = MADReportExporterHTMLTypeToken(NSStringFromMADPrintPageElementType(line.elementType),
													@"MADPrintPageElementType");
	CGRect frame = line.frame;

	[html appendString: @"<div class=\"line\" data-kind=\""];
	[html appendString: [MADReportExporterHTML escapedString: kind]];
	[html appendString: @"\" style=\"left:"];
	[html appendString: [MADReportExportSource stringForNumber: @(frame.origin.x)]];
	[html appendString: @"pt; top:"];
	[html appendString: [MADReportExportSource stringForNumber: @(frame.origin.y)]];
	[html appendString: @"pt; width:"];
	[html appendString: [MADReportExportSource stringForNumber: @(frame.size.width)]];
	[html appendString: @"pt; height:"];
	[html appendString: [MADReportExportSource stringForNumber: @(frame.size.height)]];
	[html appendString: @"pt"];
	[self appendStyle: line.style toHTML: html];
	[html appendString: @"\">"];

	NSString *text = [line text];
	NSData *imageData = line.imageData;
	if (imageData != nil) {
		// A barcode's symbol or an image element's picture: the PNG inline, so the
		// file stays one self-contained document.  The inline width/height is
		// deliberate -- the shared <style> block is what the format's byte-for-byte
		// comparisons pin.
		[html appendString: @"<img src=\"data:image/png;base64,"];
		[html appendString: [imageData base64EncodedStringWithOptions: 0]];
		[html appendString: @"\" alt=\""];
		[html appendString: [MADReportExporterHTML escapedString: text ?: @""]];
		[html appendString: @"\" style=\"width:100%;height:100%;object-fit:contain\">"];
	} else if (text != nil) {
		[html appendString: [MADReportExporterHTML escapedString: text]];
	}
	[html appendString: @"</div>\n"];
}

// The element's styling, the same five facts MADElementStylizedText turns into
// drawing attributes: the font, its size, bold, italic, underline/strikethrough and
// the horizontal alignment.
- (void)appendStyle:(MADReportLineStyle *)style toHTML:(MADReportExporterHTMLSink *)html {

	if (style == nil) return;
	if (style.fontName.length > 0) {
		[html appendString: @"; font-family:"];
		[html appendString: MADReportExporterFontName(style.fontName)];
		[html appendString: @", sans-serif"];
	}
	if (style.fontSize > 0.0) {
		[html appendString: @"; font-size:"];
		[html appendString: [MADReportExportSource stringForNumber: @(style.fontSize)]];
		[html appendString: @"pt"];
	}
	if (style.bold) [html appendString: @"; font-weight:bold"];
	if (style.italic) [html appendString: @"; font-style:italic"];

	NSString *decoration = nil;
	if (style.underline && style.strikethrough) decoration = @"underline line-through";
	else if (style.underline) decoration = @"underline";
	else if (style.strikethrough) decoration = @"line-through";
	if (decoration != nil) {
		[html appendString: @"; text-decoration:"];
		[html appendString: decoration];
	}

	NSString *alignment = MADReportExporterCSSAlignment(style.horizontalAlignment);
	if (alignment != nil) {
		[html appendString: @"; text-align:"];
		[html appendString: alignment];
	}
}

// The @page rule takes a bare pair of lengths -- `size: 612pt 792pt` -- where the
// page box takes the two properties.
- (void)appendPageSize:(CGSize)size toHTML:(MADReportExporterHTMLSink *)html {
	[html appendString: [MADReportExportSource stringForNumber: @(size.width)]];
	[html appendString: @"pt "];
	[html appendString: [MADReportExportSource stringForNumber: @(size.height)]];
	[html appendString: @"pt"];
}

- (void)appendSize:(CGSize)size toHTML:(MADReportExporterHTMLSink *)html {
	[html appendString: @"width:"];
	[html appendString: [MADReportExportSource stringForNumber: @(size.width)]];
	[html appendString: @"pt; height:"];
	[html appendString: [MADReportExportSource stringForNumber: @(size.height)]];
	[html appendString: @"pt"];
}

#pragma mark - HTML spelling

// The runtime's stable element-type spelling wants its prefix off, the way the JSON
/// member's tokens do (MADReportExporterJSONReport).
static NSString *MADReportExporterHTMLTypeToken(NSString *name, NSString *prefix) {
	if ([name hasPrefix: prefix]) {
		return [name substringFromIndex: prefix.length];
	}
	return name;
}

// The element's alignment as CSS; nil where the renderer would leave it alone
/// (MADElementStylizedText maps the unknown case to left, which is CSS's own default).
static NSString *MADReportExporterCSSAlignment(MADHorizontalAlignment alignment) {
	switch (alignment) {
		case MADHorizontalAlignmentLeft:		return @"left";
		case MADHorizontalAlignmentRight:		return @"right";
		case MADHorizontalAlignmentCenter:		return @"center";
		case MADHorizontalAlignmentJustified:	return @"justify";
		case MADHorizontalAlignmentNatrual:		return @"start";
		default:								return nil;
	}
}

// A font name for CSS: quoted, because families are names with spaces in them, and
/// with the quote and backslash characters escaped so a name cannot end the string.
static NSString *MADReportExporterFontName(NSString *name) {
	NSMutableString *quoted = [[NSMutableString alloc] initWithCapacity: name.length + 2];
	[quoted appendString: @"'"];
	NSUInteger index = 0;
	while (index < name.length) {
		unichar character = [name characterAtIndex: index];
		if (character == '\'' || character == '\\') [quoted appendString: @"\\"];
		[quoted appendFormat: @"%C", character];
		index++;
	}
	[quoted appendString: @"'"];
	return quoted;
}

// Text as HTML: the five characters that change how a document parses, and nothing
/// else -- the file is UTF-8 and a reader that takes UTF-8 reads the rest back.
+ (NSString *)escapedString:(NSString *)string {
	NSUInteger length = string.length;
	NSMutableString *escaped = [[NSMutableString alloc] initWithCapacity: length];
	NSUInteger index = 0;
	while (index < length) {
		// Append ordinary UTF-16 runs in one step; only the five markup
		// characters need separate entity spellings.
		NSUInteger runStart = index;
		unichar character = 0;
		while (index < length) {
			character = [string characterAtIndex: index];
			if (character == '&' || character == '<' || character == '>' ||
				character == '"' || character == '\'') break;
			index++;
		}
		if (index > runStart) {
			[escaped appendString: [string substringWithRange: NSMakeRange(runStart, index - runStart)]];
		}
		if (index >= length) break;
		switch (character) {
			case '&':	[escaped appendString: @"&amp;"]; break;
			case '<':	[escaped appendString: @"&lt;"]; break;
			case '>':	[escaped appendString: @"&gt;"]; break;
			case '"':	[escaped appendString: @"&quot;"]; break;
			case '\'':	[escaped appendString: @"&#39;"]; break;
			default:	[escaped appendFormat: @"%C", character]; break;
		}
		index++;
	}
	return escaped;
}

@end
