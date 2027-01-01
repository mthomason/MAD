//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADReportExporterHTMLFlow.m
//  MAD
//
//  See MADReportExporterHTMLFlow.h.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADReportExporterHTMLFlow.h"
#import "MADVerifiedResultDelivery.h"
#import "MADVerifiedRenderingInternal.h"

#import <MAD/MADDocumentRenderProtocol.h>
#import <MAD/RptqQuery.h>
#import <MADFoundation/MADURLFactory.h>
#import <MAD/RptqQuery+Extras.h>

#import "MADReportExportSource.h"
#import "MADReportExportWriter.h"
#import "MADReportExporterRegistry.h"
#import "MADImageResource.h"
#import "MADReportLineRepresentation.h"
#import "MADReportPageBuilder.h"
#import "MADReportPageRepresentation.h"
#import "MADReportSectionRepresentation.h"
#import "MADReportSectionRowsRepresentation.h"

#import <MAD/MADocumentSectionType.h>
#import <MAD/MADDocumentObjectType.h>
#import <MAD/MADReportFormatter.h>
#import <MAD/MADReportLineStyle.h>

#import <Foundation/NSArray.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSData.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSPathUtilities.h>
#import <Foundation/NSSet.h>
#import <Foundation/NSString.h>
#import <Foundation/NSUUID.h>
#import <Foundation/NSValue.h>

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#if defined(_WIN32)
#include <fcntl.h>
#include <io.h>
#include <sys/stat.h>
#include <windows.h>
#else
#include <fcntl.h>
#include <unistd.h>
#endif

static NSString *MADReportExporterFlowTypeToken(NSString *, NSString *);
static NSString *MADReportExporterFlowSectionHeading(NSString *, NSUInteger);
static NSString *MADReportExporterFlowEscaped(NSString *);
static NSString *MADReportExporterFlowCSSAlignment(MADHorizontalAlignment);

static const NSUInteger MADReportExporterHTMLFlowSinkFlushThreshold = 262144;

// Open a private spool: mode 0600 and unlinked immediately on POSIX, and a
// delete-on-close temporary file on Windows so a crash cannot leave report
// data behind in the temporary directory.
static FILE *MADReportExporterHTMLFlowOpenSpool(NSString *path) {
#if defined(_WIN32)
	const char *utf8 = path.UTF8String;
	if (utf8 == NULL) return NULL;
	int length = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (length <= 0) return NULL;
	wchar_t *wide = calloc((size_t)length, sizeof(wchar_t));
	if (wide == NULL) return NULL;
	if (MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, length) <= 0) {
		free(wide);
		return NULL;
	}
	int fd = _wopen(wide, _O_CREAT | _O_EXCL | _O_RDWR | _O_BINARY | _O_TEMPORARY,
					_S_IREAD | _S_IWRITE);
	FILE *file = fd >= 0 ? _fdopen(fd, "w+b") : NULL;
	if (file == NULL && fd >= 0) _close(fd);
	free(wide);
	return file;
#else
	const char *filesystemPath = path.fileSystemRepresentation;
	if (filesystemPath == NULL) return NULL;
	int fd = open(filesystemPath, O_RDWR | O_CREAT | O_EXCL, 0600);
	if (fd < 0) return NULL;
	unlink(filesystemPath);
	FILE *file = fdopen(fd, "w+b");
	if (file == NULL) close(fd);
	return file;
#endif
}

// The body is spooled to an owned temporary file while the style table is
// discovered, then copied to the writer after the head is written, so the whole
// document is never held in memory at once.  The sink owns the file and its
// path; -closeSpool closes and removes both and is idempotent.
@interface MADReportExporterHTMLFlowSink : NSObject
@property (nonatomic, assign) FILE *spool;
@property (nonatomic, copy, nullable) NSString *spoolPath;
@property (nonatomic, strong) NSMutableString *buffer;
@property (nonatomic, strong, nullable) NSError *error;
- (instancetype)initWithSpool:(FILE *)spool path:(NSString *)spoolPath;
- (void)closeSpool;
- (void)appendString:(NSString *)string;
- (void)appendFormat:(NSString *)format, ... NS_FORMAT_FUNCTION(1, 2);
- (BOOL)finishWriting;
@end

@implementation MADReportExporterHTMLFlowSink

- (instancetype)initWithSpool:(FILE *)spool path:(NSString *)spoolPath {
	if (self = [super init]) {
		_spool = spool;
		_spoolPath = [spoolPath copy];
		_buffer = [[NSMutableString alloc] initWithCapacity: MADReportExporterHTMLFlowSinkFlushThreshold];
	}
	return self;
}

- (void)dealloc {
	[self closeSpool];
}

- (void)closeSpool {
	FILE *file = self.spool;
	self.spool = NULL;
	if (file != NULL) fclose(file);
	NSString *path = self.spoolPath;
	self.spoolPath = nil;
	if (path.length > 0) [[NSFileManager defaultManager] removeItemAtPath: path error: NULL];
}

- (void)flushChunk {
	if (self.error != nil || self.buffer.length == 0) return;
	if (self.spool == NULL) {
		self.error = [NSError errorWithDomain: @"MADReportExport" code: 5
									   userInfo: @{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"The export could not be written.", @"Error when an export write fails without a more specific error.") }];
		return;
	}
	NSData *data = [self.buffer dataUsingEncoding: NSUTF8StringEncoding];
	if (data == nil) {
		self.error = [NSError errorWithDomain: @"MADReportExport" code: 1
									   userInfo: @{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"The export could not be encoded as UTF-8.", @"Error when the exported text cannot be encoded.") }];
		return;
	}
	[self.buffer setString: @""];
	const uint8_t *bytes = data.bytes;
	NSUInteger remaining = data.length;
	while (remaining > 0) {
		size_t written = fwrite(bytes, 1, (size_t)remaining, self.spool);
		if (written == 0) {
			self.error = [NSError errorWithDomain: @"MADReportExport" code: 5
										   userInfo: @{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The export could not be written.", @"Error when an export write fails without a more specific error.") }];
			return;
		}
		bytes += written;
		remaining -= (NSUInteger)written;
	}
}

- (void)appendString:(NSString *)string {
	if (self.error != nil || string.length == 0) return;
	[self.buffer appendString: string];
	if (self.buffer.length >= MADReportExporterHTMLFlowSinkFlushThreshold) [self flushChunk];
}

- (void)appendFormat:(NSString *)format, ... {
	if (self.error != nil) return;
	va_list arguments;
	va_start(arguments, format);
	NSString *text = [[NSString alloc] initWithFormat: format arguments: arguments];
	va_end(arguments);
	[self appendString: text];
}

- (BOOL)finishWriting {
	if (self.error == nil) [self flushChunk];
	return self.error == nil;
}

@end

// The exporter instance lives for one export, so the style table it discovers while
// walking is per-file: one CSS class per distinct element style, written once in the
// head and referenced by every cell that has it.  A report's elements share a handful
// of styles, so this is what keeps a reflowable file lean.
@interface MADReportExporterHTMLFlow ()
@property (nonatomic, strong) NSMutableDictionary <NSString *, NSString *> *styleClassNames;
@property (nonatomic, strong) NSMutableArray <NSString *> *styleRules;
@end

@implementation MADReportExporterHTMLFlow

+ (void)load {
	[MADReportExporterRegistry registerExporterClass: self];
}

+ (NSString *)formatName {
	return @"html-flow";
}

+ (NSString *)formatDescription {
	return @"the rendered report as HTML the browser lays out, one table per section";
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
					 NSLocalizedString(@"the report's sections need a document that renders (MADDocumentRenderProtocol); " @"--format json is the data half and needs no more.", @"Error when the HTML flow export has no renderable document.") }];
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
	CGRect trimBox = [MADReportPageBuilder pageTrimBox];
	MADReportFormatter *reportFormatter = renderDocument.reportFormatter;

	self.styleClassNames = [[NSMutableDictionary alloc] init];
	self.styleRules = [[NSMutableArray alloc] init];

	NSString *temporaryDirectory = [MADURLFactory newURLLocalTemporaryDirectory].path;
	NSString *spoolPath = temporaryDirectory.length > 0
		? [temporaryDirectory stringByAppendingPathComponent:
			[NSString stringWithFormat: @"mad-html-flow-%@.spool", NSUUID.UUID.UUIDString.lowercaseString]]
		: nil;
	FILE *spoolFile = spoolPath.length > 0 ? MADReportExporterHTMLFlowOpenSpool(spoolPath) : NULL;
	if (spoolFile == NULL) {
		[builder restoreDocumentRenderState];
		if (error) {
			*error = [NSError errorWithDomain: @"MADReportExport" code: 5
									   userInfo: @{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The export could not be written.", @"Error when an export write fails without a more specific error.") }];
		}
		return NO;
	}
	MADReportExporterHTMLFlowSink *body = nil;
	MADReportExportWriter *writer = nil;
	@try {
		body = [[MADReportExporterHTMLFlowSink alloc] initWithSpool: spoolFile path: spoolPath];
		spoolFile = NULL;
		// A page header and a page footer are the same section on every page; the first
		// page's is emitted and the rest are recognised and skipped.
		NSMutableSet <NSString *> *furniture = [[NSMutableSet alloc] init];
		NSUInteger pageIndex = 0;
		for (pageIndex = 0; pageIndex < reportFormatter.numberOfPages; pageIndex++) {
			if (body.error != nil) break;
			if ([MADReportExportCancellation isCurrentCancelled]) {
				[body closeSpool];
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
				[body closeSpool];
				[builder restoreDocumentRenderState];
				if (error) {
					*error = pageError ?: [NSError errorWithDomain: @"MADReportExport"
															  code: 5
														  userInfo: @{ NSLocalizedDescriptionKey:
						NSLocalizedString(@"The report page could not be rendered.", @"Error when HTML flow export cannot render a page.") }];
				}
				return NO;
			}
			@autoreleasepool {
				[self appendPage: page toHTML: body furniture: furniture];
			}
		}
		if (![body finishWriting]) {
			NSError *bodyError = body.error;
			[body closeSpool];
			[builder restoreDocumentRenderState];
			if (error) *error = bodyError;
			return NO;
		}

		NSMutableString *html = [[NSMutableString alloc] init];
		[html appendString: @"<!doctype html>\n<html lang=\"en\">\n<head>\n<meta charset=\"utf-8\">\n"];
		[html appendFormat: @"<title>%@</title>\n", MADReportExporterFlowEscaped(renderDocument.filename)];
		[html appendString: @"<style>\n"];
		[html appendString: @"html { font-family: sans-serif; font-size: 12pt }\n"];
		[html appendString: @"body { margin: 2em }\n"];
		[html appendString: @"section { margin: 0 0 1.5em 0 }\n"];
		[html appendString: @"section > h2 { font-size: 1em; margin: 0 0 0.25em 0; color: #444 }\n"];
		[html appendString: @"table { border-collapse: collapse }\n"];
		[html appendString: @"td { vertical-align: top; padding: 0 0.75em 0 0; white-space: pre }\n"];
		for (NSString *rule in self.styleRules) [html appendString: rule];
		[html appendString: @"</style>\n</head>\n<body>\n"];

		writer = [MADReportExportWriter streamingWriterToURL: url error: error];
		if (writer == nil) {
			[body closeSpool];
			[builder restoreDocumentRenderState];
			return NO;
		}
		NSError *writeError = nil;
		FILE *spool = body.spool;
		BOOL ok = [writer writeString: html error: &writeError];
		if (ok && (spool == NULL || fseek(spool, 0, SEEK_SET) != 0)) {
			writeError = [NSError errorWithDomain: @"MADReportExport" code: 5
										  userInfo: @{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The export could not be read back.", @"Error when a spooled export cannot be rewound.") }];
			ok = NO;
		}
		if (ok) {
			unsigned char buffer[65536];
			for (;;) {
				size_t count = fread(buffer, 1, sizeof(buffer), spool);
				if (count > 0) {
					@autoreleasepool {
						NSData *chunk = [NSData dataWithBytes: buffer length: count];
						if (![writer writeData: chunk error: &writeError]) ok = NO;
					}
				}
				if (!ok) break;
				if (count < sizeof(buffer)) {
					if (ferror(spool)) {
						writeError = [NSError errorWithDomain: @"MADReportExport" code: 5
													  userInfo: @{ NSLocalizedDescriptionKey:
							NSLocalizedString(@"The export could not be read back.", @"Error when a spooled export cannot be read.") }];
						ok = NO;
					}
					break;
				}
			}
		}
		if (ok) ok = [writer writeString: @"</body>\n</html>\n" error: &writeError];
		[body closeSpool];
		if (!ok) {
			[writer cancel];
			[builder restoreDocumentRenderState];
			if (error) *error = writeError;
			return NO;
		}
		BOOL finished = [writer finishWithError: error];
		[builder restoreDocumentRenderState];
		return finished;
	} @catch (NSException *exception) {
		// Avoid @finally: Windows Clang 20.1.8 + GNUstep-2.2 + ARC crashes or
		// skips @finally cleanup; restore explicitly on normal and exception paths.
		if (writer != nil) [writer cancel];
		if (body != nil) {
			[body closeSpool];
		} else if (spoolFile != NULL) {
			fclose(spoolFile);
			if (spoolPath.length > 0) [[NSFileManager defaultManager] removeItemAtPath: spoolPath error: NULL];
		}
		[builder restoreDocumentRenderState];
		@throw;
	}
}

#pragma mark - Pages

- (void)appendPage:(MADReportPageRepresentation *)page
			toHTML:(MADReportExporterHTMLFlowSink *)html
		 furniture:(NSMutableSet <NSString *> *)furniture {

	for (MADReportSectionRepresentation *section in [page allSections]) {
		if ([self section: section isRepeatedFurniture: furniture]) continue;
		[self appendSection: section toHTML: html];
	}
}

/// YES for a page header or footer whose content was already emitted from an earlier
/// page.  Anything that differs -- a footer that did change -- is emitted again.
- (BOOL)section:(MADReportSectionRepresentation *)section
isRepeatedFurniture:(NSMutableSet <NSString *> *)furniture {

	MADDocumentSectionType type = section.type;
	if (type != MADDocumentSectionTypePageHeader && type != MADDocumentSectionTypePageFooter) {
		return NO;
	}
	NSString *signature = [self signatureForSection: section];
	BOOL repeated = [furniture containsObject: signature];
	[furniture addObject: signature];
	return repeated;
}

- (NSString *)signatureForSection:(MADReportSectionRepresentation *)section {
	NSMutableString *signature = [[NSMutableString alloc] init];
	[signature appendFormat: @"%d/%lu", (int)section.type, (unsigned long)section.groupLevel];
	for (MADReportSectionRowsRepresentation *row in [section allRows]) {
		for (MADReportLineRepresentation *line in [row allLines]) {
			[signature appendString: @"|"];
			[signature appendString: [line text] ?: @""];
		}
	}
	return signature;
}

#pragma mark - Sections

- (void)appendSection:(MADReportSectionRepresentation *)section toHTML:(MADReportExporterHTMLFlowSink *)html {

	NSString *type = MADReportExporterFlowTypeToken(NSStringFromMADDocumentSectionType(section.type),
													@"MADDocumentSectionType");
	[html appendFormat: @"<section data-type=\"%@\"", MADReportExporterFlowEscaped(type)];
	if (section.groupLevel != NSUIntegerMax) {
		[html appendFormat: @" data-group-level=\"%lu\"", (unsigned long)section.groupLevel];
	}
	[html appendFormat: @" data-visible=\"%@\">\n", section.isVisibile ? @"true" : @"false"];

	if (section.isVisibile) {
		[html appendString: @"<h2>"];
		[html appendString: MADReportExporterFlowEscaped(MADReportExporterFlowSectionHeading(type, section.groupLevel))];
		[html appendString: @"</h2>\n"];

		// A section can have rows with no elements in them -- the walk keeps the row,
		// and the designer uses it for spacing -- and an empty table would be noise in
		// a reading view, so the table is opened at the first row that has cells.
		BOOL wroteTable = NO;
		for (MADReportSectionRowsRepresentation *row in [section allRows]) {
			@autoreleasepool {
				NSMutableString *cells = [[NSMutableString alloc] init];
				for (MADReportLineRepresentation *line in [row allLines]) {
					[self appendLine: line toHTML: cells];
				}
				if (cells.length > 0) {
					if (!wroteTable) {
						[html appendString: @"<table><tbody>\n"];
						wroteTable = YES;
					}
					[html appendString: @"<tr>"];
					[html appendString: cells];
					[html appendString: @"</tr>\n"];
				}
			}
		}
		if (wroteTable) {
			[html appendString: @"</tbody></table>\n"];
		}
	}
	[html appendString: @"</section>\n"];
}

- (void)appendLine:(MADReportLineRepresentation *)line toHTML:(NSMutableString *)html {

	NSString *kind = MADReportExporterFlowTypeToken(NSStringFromMADPrintPageElementType(line.elementType),
													@"MADPrintPageElementType");
	[html appendFormat: @"<td class=\"%@\" data-kind=\"%@\">",
		[self classNameForStyle: line.style], MADReportExporterFlowEscaped(kind)];
	NSString *text = [line text];
	if (text != nil) [html appendString: MADReportExporterFlowEscaped(text)];
	[html appendString: @"</td>"];
}

#pragma mark - The style table

- (NSString *)classNameForStyle:(MADReportLineStyle *)style {

	if (style == nil) return @"s0";

	NSString *signature = [[NSString alloc] initWithFormat: @"%@|%f|%d%d%d%d|%d",
						   style.fontName ?: @"", style.fontSize,
						   style.bold, style.italic, style.underline, style.strikethrough,
						   (int)style.horizontalAlignment];
	NSString *name = self.styleClassNames[signature];
	if (name != nil) return name;

	name = [[NSString alloc] initWithFormat: @"s%lu", (unsigned long)self.styleRules.count + 1];
	self.styleClassNames[signature] = name;
	[self.styleRules addObject: [self ruleForStyle: style name: name]];
	return name;
}

- (NSString *)ruleForStyle:(MADReportLineStyle *)style name:(NSString *)name {
	NSMutableString *rule = [[NSMutableString alloc] init];
	[rule appendFormat: @".%@ {", name];
	if (style.fontName.length > 0) {
		[rule appendFormat: @" font-family: '%@', sans-serif;", style.fontName];
	}
	if (style.fontSize > 0.0) {
		[rule appendString: @" font-size:"];
		[rule appendString: [MADReportExportSource stringForNumber: @(style.fontSize)]];
		[rule appendString: @"pt;"];
	}
	if (style.bold) [rule appendString: @" font-weight: bold;"];
	if (style.italic) [rule appendString: @" font-style: italic;"];
	if (style.underline && style.strikethrough) [rule appendString: @" text-decoration: underline line-through;"];
	else if (style.underline) [rule appendString: @" text-decoration: underline;"];
	else if (style.strikethrough) [rule appendString: @" text-decoration: line-through;"];
	NSString *alignment = MADReportExporterFlowCSSAlignment(style.horizontalAlignment);
	if (alignment != nil) [rule appendFormat: @" text-align: %@;", alignment];
	[rule appendString: @" }\n"];
	return rule;
}

#pragma mark - HTML spelling

// The runtime's stable spellings want their prefixes off, the way the JSON member's
// tokens do (MADReportExporterJSONReport).
static NSString *MADReportExporterFlowTypeToken(NSString *name, NSString *prefix) {
	if ([name hasPrefix: prefix]) {
		return [name substringFromIndex: prefix.length];
	}
	return name;
}

static NSString *MADReportExporterFlowSectionHeading(NSString *type, NSUInteger groupLevel) {
	if (groupLevel == NSUIntegerMax) return type;
	return [[NSString alloc] initWithFormat: @"%@ (level %lu)", type, (unsigned long)groupLevel];
}

static NSString *MADReportExporterFlowCSSAlignment(MADHorizontalAlignment alignment) {
	switch (alignment) {
		case MADHorizontalAlignmentLeft:		return @"left";
		case MADHorizontalAlignmentRight:		return @"right";
		case MADHorizontalAlignmentCenter:		return @"center";
		case MADHorizontalAlignmentJustified:	return @"justify";
		case MADHorizontalAlignmentNatrual:		return @"start";
		default:								return nil;
	}
}

static NSString *MADReportExporterFlowEscaped(NSString *string) {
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
