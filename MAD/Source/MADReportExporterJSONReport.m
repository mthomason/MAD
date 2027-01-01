//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADReportExporterJSONReport.m
//  MAD
//
//  See MADReportExporterJSONReport.h.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADReportExporterJSONReport.h"
#import "MADVerifiedResultDelivery.h"
#import "MADVerifiedRenderingInternal.h"
#import <MADSqlite3/MADDataTableFast.h>

#import "MADReportExportSource.h"
#import "MADReportExporterRegistry.h"
#import "MADImageResource.h"
#import "MADReportFormatter.h"
#import "MADReportPageBuilder.h"

#import <MAD/MADDocumentRenderProtocol.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>
#import <MAD/MADReportLineRepresentation.h>
#import <MAD/MADReportPageRepresentation.h>
#import <MAD/MADReportSectionRepresentation.h>
#import <MAD/MADReportSectionRowsRepresentation.h>
#import <MAD/MADocumentSectionType.h>
#import <MAD/MADDocumentObjectType.h>

#import <Foundation/NSArray.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSString.h>
#import <Foundation/NSValue.h>

// "MADDocumentSectionTypeBody" is the runtime's stable spelling; a contract wants the
// tail.  The same rule the column types follow (MADReportExportSource.m).
static NSString *MADReportExporterTypeToken(NSString *name, NSString *prefix) {
	if ([name hasPrefix: prefix]) {
		return [name substringFromIndex: prefix.length];
	}
	return name;
}

@interface MADReportExporterJSON (MADVerifiedRenderJSONReportAccess)
- (BOOL)writeJSONWithSource:(MADReportExportSource *)source
					  toURL:(nullable NSURL *)url
					options:(MADReportExportOptions)options
					  error:(NSError * _Nullable __autoreleasing *)error;
@end

@implementation MADReportExporterJSONReport

+ (void)load {
	[MADReportExporterRegistry registerExporterClass: self];
}

+ (NSString *)formatName {
	return @"json-report";
}

+ (BOOL)supportsVerifiedDataExport {
	return NO;
}

+ (BOOL)supportsVerifiedRendering {
	return YES;
}

+ (NSString *)formatDescription {
	return @"the rows as JSON, plus the rendered report's sections";
}

+ (NSString *)fileExtension {
	return @"json";
}

+ (BOOL)requiresOutputPath {
	return NO;
}

+ (BOOL)isAvailable {
	// The report member reads the page walk, which is the render half's and is
	// compiled wherever the data half is (MADDocumentRenderProtocol).
	return YES;
}

+ (NSString *)unavailableReason {
	return nil;
}

// The CLI checks +isAvailable before it asks, but a direct caller must not get the
// data half's bytes under this format's name from a document that cannot render.
- (BOOL)exportDocument:(id <MADDocumentDataProtocol>)document
				 query:(RptqQuery *)query
				 toURL:(NSURL *)url
			   options:(MADReportExportOptions)options
				 error:(NSError * _Nullable __autoreleasing *)error {
	if (query == nil || [query isLayoutRootInDocument: document.activeDocumentModel]) {
		return [self exportDocument: document toURL: url options: options error: error];
	}
	// json-report cannot render a specific node's pages and rows yet: it would write
	// the root's rows for a non-root query.  Error rather than silently do that.
	if (error != NULL) {
		*error = [NSError errorWithDomain: @"MADReportExport" code: 3 userInfo: @{
			NSLocalizedDescriptionKey: NSLocalizedString(@"json-report cannot export a specific node.", @"Error when json-report is asked for a non-root node."),
			MADReportExportReasonErrorKey: MADReportExportReasonNodeUnsupported }];
	}
	return NO;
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
					 NSLocalizedString(@"the report's rendered structure needs a document that renders (MADDocumentRenderProtocol); " @"--format json is the data half and needs no more.", @"Error when the JSON report export has no renderable document.") }];
		}
		return NO;
	}

	MADVerifiedRenderBinding *verifiedBinding = MADVerifiedRenderBindingForObject(document);
	if (verifiedBinding != nil) {
		if (![verifiedBinding.queryIdentifier isEqualToString:@"0"]) {
			if (error != NULL) *error = [NSError errorWithDomain:@"MADReportExport" code:3 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"json-report cannot export a specific node.", @"Error when json-report is asked for a non-root node."),
				MADReportExportReasonErrorKey: MADReportExportReasonNodeUnsupported }];
			return NO;
		}
		NSError *sourceError = nil;
		MADReportExportSource *source = [verifiedBinding newExportSourceWithDocument:document query:nil error:&sourceError];
		if (source == nil) {
			if (error != NULL) *error = sourceError;
			return NO;
		}
		BOOL ok = [self writeJSONWithSource:source toURL:url options:options error:error];
		[source.fallbackTable closeConnections];
		return ok;
	}
	return [super exportDocument: document toURL: url options: options error: error];
}

- (BOOL)writeEntriesToSink:(MADReportJSONSink *)sink
					source:(MADReportExportSource *)source
					 error:(NSError * _Nullable __autoreleasing *)error {
	// One snapshot for the rows and the pages: the export source already pinned the
	// result it was created with, and the page walk below must read the same one, so
	// a refresh that publishes mid-export cannot pair one generation's rows with
	// another's pages.  Pin the render data source explicitly (the format's own pin
	// then leaves it alone) and clear it when the export is done.
	id <MADDocumentRenderProtocol> renderDocument = nil;
	if ([source.document conformsToProtocol: @protocol(MADDocumentRenderProtocol)]) {
		renderDocument = (id <MADDocumentRenderProtocol>)source.document;
	}
	BOOL pinned = NO;
	BOOL verifiedRender = MADVerifiedRenderBindingForObject(source.document) != nil;
	if (!verifiedRender &&
		[renderDocument respondsToSelector: @selector(pinRenderResult:)] &&
		[renderDocument respondsToSelector: @selector(unpinRenderResult)]) {
		MADDataResult *pinResult = source.result;
		if (pinResult == nil && source.fallbackTable != nil) {
			pinResult = [MADDataResult resultWithDataTable: source.fallbackTable columnMapURL: nil];
		}
		[renderDocument pinRenderResult: pinResult];
		pinned = YES;
	}

	BOOL written = NO;
	@try {
		written = [super writeEntriesToSink: sink source: source error: error];
		if (written) {
			[sink appendString: @",\n  \"report\": {\n"];
			NSError *pagesError = nil;
			if (![self appendPagesToJSON: sink document: source.document error: &pagesError]) {
				written = NO;
				if (error) *error = pagesError ?: sink.error;
			} else {
				[sink appendString: @"  }"];
				if (sink.error != nil) {
					written = NO;
					if (error) *error = sink.error;
				}
			}
		}
	} @catch (NSException *exception) {
		if (pinned) [renderDocument unpinRenderResult];
		@throw;
	}

	if (pinned) {
		[renderDocument unpinRenderResult];
	}
	return written;
}

// The pages, in order: the same walk the PDF draws from and the HTML formats read
// (MADReportPageBuilder), with no drawing block, on the same letter-and-1pt-trim page.
- (BOOL)appendPagesToJSON:(MADReportJSONSink *)json
				 document:(id <MADDocumentDataProtocol>)document
					error:(NSError * __autoreleasing *)error {

	id <MADDocumentRenderProtocol> renderDocument = nil;
	if ([document conformsToProtocol: @protocol(MADDocumentRenderProtocol)]) {
		renderDocument = (id <MADDocumentRenderProtocol>)document;
	}
	if (renderDocument == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADReportExport"
										 code: 5
									 userInfo: @{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"json-report needs a document that renders.", @"Error when json-report has no renderable document.") }];
		}
		return NO;
	}

	NSError *prepareError = nil;
	MADReportPageBuilder *builder = [MADReportPageBuilder builderForDocument: renderDocument error: &prepareError];
	if (builder == nil) {
		if (error != NULL) *error = prepareError ?: [NSError errorWithDomain: @"MADReportExport" code: 5
																	   userInfo: @{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"The report could not be rendered.", @"Error when the report layout cache could not be initialized.") }];
		return NO;
	}
	[builder setImageResourceBackend: MADImageResourceBackendValidationOnly];
	CGRect trimBox = [MADReportPageBuilder pageTrimBoxForDocument: renderDocument];
	MADReportFormatter *reportFormatter = renderDocument.reportFormatter;

	[json appendString: @"    \"pages\": ["];
	NSUInteger pageIndex = 0;
	for (pageIndex = 0; pageIndex < reportFormatter.numberOfPages; pageIndex++) {
		if ([MADReportExportCancellation isCurrentCancelled]) {
			[builder restoreDocumentRenderState];
			if (error != NULL) *error = [MADReportExportCancellation currentCancellationError];
			return NO;
		}
		MADReportPageRepresentation *page = nil;
		NSError *pageError = nil;
		@autoreleasepool {
			page = [builder buildPageAtIndex: pageIndex inPageRect: trimBox draw: NULL error: &pageError];
		}
		if (page == nil) {
			[builder restoreDocumentRenderState];
			if (error != NULL) {
				*error = pageError ?: [NSError errorWithDomain: @"MADReportExport"
														  code: 5
													  userInfo: @{ NSLocalizedDescriptionKey:
					NSLocalizedString(@"The report page could not be rendered.", @"Error when json-report cannot render a page.") }];
			}
			return NO;
		}
		[json appendString: pageIndex == 0 ? @"\n" : @",\n"];
		@autoreleasepool {
			[self appendPageToJSON: json page: page index: pageIndex];
		}
	}
	if (pageIndex > 0) [json appendString: @"\n    ]\n"]; else [json appendString: @"]\n"];
	[builder restoreDocumentRenderState];
	return YES;
}

- (void)appendPageToJSON:(MADReportJSONSink *)json page:(MADReportPageRepresentation *)page index:(NSUInteger)pageIndex {

	[json appendFormat: @"      { \"index\": %lu,\n", (unsigned long)pageIndex];
	[json appendString: @"        \"sections\": ["];

	NSUInteger sectionIndex = 0;
	for (MADReportSectionRepresentation *section in [page allSections]) {
		[json appendString: sectionIndex == 0 ? @"\n" : @",\n"];
		[self appendSectionToJSON: json section: section];
		sectionIndex++;
	}
	if (sectionIndex > 0) [json appendString: @"\n        ] }"]; else [json appendString: @"] }"];
}

- (void)appendSectionToJSON:(MADReportJSONSink *)json section:(MADReportSectionRepresentation *)section {

	NSString *type = MADReportExporterTypeToken(NSStringFromMADDocumentSectionType(section.type),
												@"MADDocumentSectionType");
	[json appendString: @"          { "];
	[json appendFormat: @"\"type\": %@, ", [MADReportExporterJSON quotedString: type]];

	// The report's own sections carry NSUIntegerMax for "no group level"
	// (MADSectionRepresentation.h); a contract spells that null.
	if (section.groupLevel == NSUIntegerMax) {
		[json appendString: @"\"groupLevel\": null, "];
	} else {
		[json appendFormat: @"\"groupLevel\": %lu, ", (unsigned long)section.groupLevel];
	}
	[json appendFormat: @"\"visible\": %@, ", section.isVisibile ? @"true" : @"false"];
	[json appendString: @"\"rows\": ["];

	NSUInteger rowIndex = 0;
	for (MADReportSectionRowsRepresentation *row in [section allRows]) {
		[json appendString: rowIndex == 0 ? @" " : @", "];
		[json appendString: @"{\"lines\": ["];
		NSUInteger lineIndex = 0;
		for (MADReportLineRepresentation *line in [row allLines]) {
			[json appendString: lineIndex == 0 ? @" " : @", "];
			[self appendLineToJSON: json line: line];
			lineIndex++;
		}
		[json appendString: lineIndex > 0 ? @" ]}" : @"]}"];
		rowIndex++;
	}
	[json appendString: rowIndex > 0 ? @" ] }" : @"] }"];
}

// A line: what kind of element it is, where it sits on the page, and its resolved text
// when it has one.  An image has no text -- the member leaves it out rather than
// inventing one.
- (void)appendLineToJSON:(MADReportJSONSink *)json line:(MADReportLineRepresentation *)line {

	NSString *kind = MADReportExporterTypeToken(NSStringFromMADPrintPageElementType(line.elementType),
												@"MADPrintPageElementType");
	[json appendString: @"{"];
	[json appendFormat: @"\"kind\": %@, ", [MADReportExporterJSON quotedString: kind]];
	[json appendFormat: @"\"frame\": [%@, %@, %@, %@]",
		[MADReportExportSource stringForNumber: @(line.frame.origin.x)],
		[MADReportExportSource stringForNumber: @(line.frame.origin.y)],
		[MADReportExportSource stringForNumber: @(line.frame.size.width)],
		[MADReportExportSource stringForNumber: @(line.frame.size.height)]];

	NSString *text = [line text];
	if (text != nil) {
		[json appendFormat: @", \"text\": %@", [MADReportExporterJSON quotedString: text]];
	}
	// A barcode or image line also carries a picture; the member is a token, not the
	// bytes, so the document stays text and the image is re-rendered on demand.
	if (line.imageData != nil) {
		[json appendString: @", \"image\": true"];
	}
	[json appendString: @"}"];
}

@end
