//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADReportExporterPDF.m
//  MAD
//
//  See MADReportExporterPDF.h.  The drawing sequence is MADCLIDocument's, moved here
//  unchanged so the bytes stay the bytes; the metadata pinning is MADCLIPinPDFMetadata's,
//  moved with it.  That is the Apple arm; the non-Apple arm is MADReportExporterPDFCairo's
//  -- the same walked pages, drawn into a Cairo PDF surface.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADReportExporterPDF.h"
#import "MADVerifiedResultDelivery.h"
#import "MADVerifiedRenderingInternal.h"

#import "MADReportExportSource.h"
#import "MADReportExporterRegistry.h"
#import "MADReportFormatter.h"
#import "MADReportPageBuilder.h"

#if ! __APPLE__
// The headless sibling: the same walked pages, drawn into a Cairo PDF surface
// instead of a Core Graphics context (MADReportExporterPDFCairo.h).
#import "MADReportExporterPDFCairo.h"
#endif

#import <MAD/MADDocumentRenderProtocol.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>

#import <Foundation/NSData.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSError.h>
#import <Foundation/NSString.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSFileHandle.h>
#import <Foundation/NSUUID.h>

#if __APPLE__
#include <TargetConditionals.h>
#include <errno.h>
#include <stdio.h>
#include <string.h>

#import "MADPrintPageRenderer.h"

#if TARGET_OS_OSX
#import <AppKit/AppKit.h>
#import <CoreGraphics/CGPDFContext.h>
#import <MADCocoaExtensions/CGGeometry+Extras.h>
#else
#import <UIKit/UIGraphics.h>
#import <UIKit/UIGeometry.h>
#endif

#pragma mark - Deterministic PDF metadata

static NSUInteger MADReportExporterFindBytes(const uint8_t *bytes, NSUInteger length, NSUInteger from, const char *needle) {
	NSUInteger needleLength = strlen(needle);
	if (needleLength == 0 || length < needleLength) return NSNotFound;
	for (NSUInteger i = from; i + needleLength <= length; i++) {
		if (memcmp(bytes + i, needle, needleLength) == 0) return i;
	}
	return NSNotFound;
}

static NSUInteger MADReportExporterFindBytesLast(const uint8_t *bytes, NSUInteger length, const char *needle) {
	NSUInteger needleLength = strlen(needle);
	if (needleLength == 0 || length < needleLength) return NSNotFound;
	for (NSUInteger i = length - needleLength + 1; i-- > 0; ) {
		if (memcmp(bytes + i, needle, needleLength) == 0) return i;
	}
	return NSNotFound;
}

static NSUInteger MADReportExporterSkipToByte(const uint8_t *bytes, NSUInteger length, NSUInteger from, uint8_t byte) {
	for (NSUInteger i = from; i < length; i++) {
		if (bytes[i] == byte) return i;
	}
	return NSNotFound;
}

/// Core Graphics takes /CreationDate and /ModDate from the clock and derives the
/// trailer /ID from them, so two exports of a report that has not changed differ in a
/// handful of bytes at the end and nowhere else.  That is exactly enough to defeat the
/// byte-for-byte comparison a report format wants, so the deterministic mode pins all
/// three to constants.
static void MADReportExporterPinPDFMetadata(NSURL *url) {

	NSMutableData *data = [NSMutableData dataWithContentsOfURL: url];
	if (data == nil) return;

	uint8_t *bytes = data.mutableBytes;
	NSUInteger length = data.length;

	// A PDF does not require a key and its value to share a line, and Core Graphics
	// does not put them on one: it writes "/CreationDate" and leaves the string for
	// the next line.  So find the key, then the value, rather than one literal.
	static const char *dateKeys[] = { "/CreationDate", "/ModDate" };
	static const char *pinned  = "20010112000000";		// 2001-01-12 00:00:00, the PDF epoch
	for (NSUInteger key = 0; key < 2; key++) {
		NSUInteger at = MADReportExporterFindBytesLast(bytes, length, dateKeys[key]);
		if (at == NSNotFound) continue;
		NSUInteger string = MADReportExporterFindBytes(bytes, length, at, "(D:");
		if (string == NSNotFound) continue;
		NSUInteger digits = string + strlen("(D:");
		if (digits + strlen(pinned) > length) continue;
		// Only a full date is replaced; a partial one would change the file's length.
		BOOL full = YES;
		for (NSUInteger i = 0; i < strlen(pinned); i++) {
			if (!isdigit(bytes[digits + i])) { full = NO; break; }
		}
		if (full) memcpy(bytes + digits, pinned, strlen(pinned));
	}

	NSUInteger identifier = MADReportExporterFindBytesLast(bytes, length, "/ID");
	NSUInteger bracket = identifier == NSNotFound ? NSNotFound : MADReportExporterSkipToByte(bytes, length, identifier, '[');
	if (bracket != NSNotFound) {
		static const char *alphabet = "0123456789abcdef";
		NSUInteger cursor = bracket;
		for (NSUInteger string = 0; string < 2; string++) {
			NSUInteger open = MADReportExporterSkipToByte(bytes, length, cursor, '<');
			if (open == NSNotFound) break;
			NSUInteger close = MADReportExporterSkipToByte(bytes, length, open + 1, '>');
			if (close == NSNotFound) break;
			for (NSUInteger i = open + 1; i < close; i++) {
				bytes[i] = (uint8_t)alphabet[(i - open - 1) % 16];
			}
			cursor = close + 1;
		}
	}

	[data writeToURL: url atomically: YES];
}

static NSURL *MADReportExporterPDFStagingURL(NSURL *destinationURL) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSString *parent = destinationURL.path.stringByDeletingLastPathComponent;
	if (parent.length == 0) return nil;
	for (int attempt = 0; attempt < 32; attempt++) {
		NSString *name = [NSString stringWithFormat: @".mad-pdf-%@.part",
			NSUUID.UUID.UUIDString.lowercaseString];
		NSURL *candidate = [NSURL fileURLWithPath:
			[parent stringByAppendingPathComponent: name] isDirectory: NO];
		if (![manager fileExistsAtPath: candidate.path]) return candidate;
	}
	return nil;
}

static BOOL MADReportExporterPDFIsCompleteFile(NSURL *url) {
	NSFileManager *manager = [NSFileManager defaultManager];
	BOOL isDirectory = NO;
	if (![manager fileExistsAtPath: url.path isDirectory: &isDirectory] || isDirectory) return NO;
	NSDictionary *attributes = [manager attributesOfItemAtPath: url.path error: NULL];
	long long size = [attributes[NSFileSize] longLongValue];
	if (size <= 0) return NO;
	NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath: url.path];
	if (handle == nil) return NO;
	NSData *head = nil;
	NSData *tail = nil;
	BOOL closed = NO;
	@try {
		head = [handle readDataOfLength: 5];
		unsigned long long tailLength = (unsigned long long)MIN((long long)4096, size);
		[handle seekToFileOffset: (unsigned long long)size - tailLength];
		tail = [handle readDataOfLength: (NSUInteger)tailLength];
		[handle closeFile];
		closed = YES;
	} @catch (NSException *exception) {
		head = nil;
		tail = nil;
		closed = NO;
		@try { [handle closeFile]; } @catch (NSException *inner) { (void)inner; }
	}
	if (!closed || head.length != 5 || memcmp(head.bytes, "%PDF-", 5) != 0) return NO;
	if (tail.length < 5) return NO;
	const uint8_t *bytes = tail.bytes;
	for (NSUInteger i = 0; i + 5 <= tail.length; i++) {
		if (bytes[i] == '%' && bytes[i + 1] == '%' && bytes[i + 2] == 'E' &&
			bytes[i + 3] == 'O' && bytes[i + 4] == 'F') return YES;
	}
	return NO;
}

static BOOL MADReportExporterPDFReplaceFile(NSURL *stagingURL, NSURL *destinationURL,
											NSError * _Nullable __autoreleasing *error) {
	if (rename(stagingURL.path.fileSystemRepresentation,
			   destinationURL.path.fileSystemRepresentation) == 0) {
		return YES;
	}
	int code = errno;
	[[NSFileManager defaultManager] removeItemAtURL: stagingURL error: NULL];
	if (error != NULL) {
		*error = [NSError errorWithDomain: @"MADReportExport"
									 code: 5
								 userInfo: @{ NSLocalizedDescriptionKey:
			[NSString stringWithFormat: @"The PDF could not replace %@: %s.",
				destinationURL.path, strerror(code)] }];
	}
	return NO;
}

#endif

@implementation MADReportExporterPDF

+ (void)load {
	[MADReportExporterRegistry registerExporterClass: self];
}

+ (NSString *)formatName {
	return @"pdf";
}

+ (NSString *)formatDescription {
	return @"the rendered report, drawn";
}

+ (NSString *)fileExtension {
	return @"pdf";
}

+ (BOOL)requiresOutputPath {
	return YES;
}

+ (BOOL)supportsVerifiedRendering {
	return YES;
}

+ (BOOL)isAvailable {
	// Apple draws it with Core Graphics; Linux and Windows draw the same walked
	// pages with Cairo and FreeType (MADReportExporterPDFCairo).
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

#if !__APPLE__
	// The headless body: the walk is the same, the surface is Cairo's PDF surface
	// and the glyphs are FreeType's from the bundled Liberation faces.
	return [MADReportExporterPDFCairo writeDocument: document
											  toURL: url
											options: options
											  error: error];
#else

	if (![document conformsToProtocol: @protocol(MADDocumentRenderProtocol)]) {
		if (error) {
			*error = [NSError errorWithDomain: @"MADReportExport"
										 code: 3
									 userInfo: @{ NSLocalizedDescriptionKey:
					 NSLocalizedString(@"PDF needs a document that renders (MADDocumentRenderProtocol).", @"Error when the PDF export has no renderable document.") }];
		}
		return NO;
	}
	if (url == nil || !url.isFileURL || url.path.length == 0) {
		if (error) {
			*error = [NSError errorWithDomain: @"MADReportExport"
										 code: 4
									 userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"PDF needs a file to write to.", @"Error when the PDF export has no output file.") }];
		}
		return NO;
	}
	NSFileManager *fileManager = [NSFileManager defaultManager];
	BOOL destinationIsDirectory = NO;
	if ([fileManager fileExistsAtPath: url.path isDirectory: &destinationIsDirectory] && destinationIsDirectory) {
		if (error) {
			*error = [NSError errorWithDomain: @"MADReportExport"
										 code: 4
									 userInfo: @{ NSLocalizedDescriptionKey:
				[NSString stringWithFormat: @"The PDF cannot be written to %@: it is a directory.", url.path] }];
		}
		return NO;
	}
	if ([MADReportExportCancellation isCurrentCancelled]) {
		if (error) *error = [MADReportExportCancellation currentCancellationError];
		return NO;
	}
	NSURL *stagingURL = MADReportExporterPDFStagingURL(url);
	if (stagingURL == nil) {
		if (error) {
			*error = [NSError errorWithDomain: @"MADReportExport"
										 code: 5
									 userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"No PDF was written.", @"Error when the PDF export produced no file.") }];
		}
		return NO;
	}

	id <MADDocumentRenderProtocol> renderDocument = (id <MADDocumentRenderProtocol>)document;

	// The reload the viewer runs after a refresh, then the page's letter-and-1pt-trim
	// geometry: the same preparation the other render-side formats run.  The guard
	// restores an already-open Viewer document's own layout when this export returns.
	NSError *prepareError = nil;
	__attribute__((objc_precise_lifetime)) MADReportRenderGuard *restoreGuard =
		[MADReportPageBuilder newRenderGuardAfterPreparingDocument: renderDocument error: &prepareError];
	if (restoreGuard == nil) {
		if (error) *error = prepareError ?: [NSError errorWithDomain: @"MADReportExport" code: 5
															   userInfo: @{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"The report could not be rendered.", @"Error when the report layout cache could not be initialized.") }];
		return NO;
	}
	MADReportFormatter *reportFormatter = renderDocument.reportFormatter;

	CGRect letterRect = [MADReportPageBuilder pageBoundsForDocument: renderDocument];
	CGRect trimBox = [MADReportPageBuilder pageTrimBoxForDocument: renderDocument];

	NSDictionary *pdfOptions = @{ (__bridge NSString *)kCGPDFContextCreator: @"MAD® Designer" };

	// The renderer draws from the document's own formatter -- not from a second one
	// built alongside it -- so the document's is the one the preparation formatted.
	MADPrintPageRenderer *renderer = [[MADPrintPageRenderer alloc] initWithDataSource: renderDocument];

	BOOL pageFailed = NO;
	NSError *pageError = nil;

#if TARGET_OS_OSX
	CGContextRef pdfContext = CGPDFContextCreateWithURL((__bridge CFURLRef)stagingURL, &letterRect, (__bridge CFDictionaryRef)pdfOptions);
	if (pdfContext != NULL) {
		CFDataRef mediaBoxData = CFDataCreate(kCFAllocatorDefault, (const UInt8 *)&letterRect, sizeof(CGRect));
		CFDataRef trimBoxData = CFDataCreate(kCFAllocatorDefault, (const UInt8 *)&trimBox, sizeof(CGRect));
		NSDictionary *macPageInfo = @{
			(__bridge NSString *)kCGPDFContextMediaBox: (__bridge id)mediaBoxData,
			(__bridge NSString *)kCGPDFContextTrimBox: (__bridge id)trimBoxData
		};
		if (mediaBoxData != NULL) CFRelease(mediaBoxData);
		if (trimBoxData != NULL) CFRelease(trimBoxData);
		for (NSUInteger page = 0; page < reportFormatter.numberOfPages; page++) {
			if ([MADReportExportCancellation isCurrentCancelled]) {
				pageFailed = YES;
				pageError = [MADReportExportCancellation currentCancellationError];
				break;
			}
			@autoreleasepool {
				CGPDFContextBeginPage(pdfContext, (__bridge CFDictionaryRef)macPageInfo);
				CGContextSaveGState(pdfContext);
				CGContextTranslateCTM(pdfContext, 0.0, letterRect.size.height);
				CGContextScaleCTM(pdfContext, 1.0, -1.0);
				[NSGraphicsContext saveGraphicsState];
				NSGraphicsContext *nsContext = [NSGraphicsContext graphicsContextWithCGContext:pdfContext flipped:YES];
				[NSGraphicsContext setCurrentContext:nsContext];
				BOOL drew = [renderer drawPageAtIndex:(NSInteger)page inRect:trimBox error:&pageError];
				[NSGraphicsContext restoreGraphicsState];
				CGContextRestoreGState(pdfContext);
				CGPDFContextEndPage(pdfContext);
				if (!drew) {
					pageFailed = YES;
					break;
				}
			}
		}
		CGPDFContextClose(pdfContext);
		CGContextRelease(pdfContext);
	} else {
		pageFailed = YES;
		pageError = [NSError errorWithDomain:@"MADReportExport" code:5 userInfo:@{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The PDF drawing context could not be created.", @"Error when the PDF exporter can't create a drawing context.") }];
	}
#else
	NSDictionary *boxInfo = @{ (__bridge NSString *)kCGPDFContextTrimBox: [NSValue valueWithCGRect: trimBox] };
	UIGraphicsBeginPDFContextToFile(stagingURL.path, letterRect, pdfOptions);
	for (NSUInteger page = 0; page < reportFormatter.numberOfPages; page++) {
		if ([MADReportExportCancellation isCurrentCancelled]) {
			pageFailed = YES;
			pageError = [MADReportExportCancellation currentCancellationError];
			break;
		}
		@autoreleasepool {
			UIGraphicsBeginPDFPageWithInfo(letterRect, boxInfo);
			BOOL drew = [renderer drawPageAtIndex: (NSInteger)page inRect: trimBox error:&pageError];
			if (!drew) {
				pageFailed = YES;
				break;
			}
		}
	}
	UIGraphicsEndPDFContext();
#endif

	if (pageFailed) {
		[fileManager removeItemAtURL: stagingURL error: NULL];
		if (error) {
			*error = pageError ?: [NSError errorWithDomain:@"MADReportExport" code:5 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The report page could not be rendered.", @"Error when the PDF exporter cannot render a page.") }];
		}
		return NO;
	}

	if (options & MADReportExportOptionsDeterministic) {
		MADReportExporterPinPDFMetadata(stagingURL);
	}

	if (!MADReportExporterPDFIsCompleteFile(stagingURL)) {
		[fileManager removeItemAtURL: stagingURL error: NULL];
		if (error) {
			*error = [NSError errorWithDomain: @"MADReportExport"
										 code: 5
									 userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"No PDF was written.", @"Error when the PDF export produced no file.") }];
		}
		return NO;
	}

	// The atomic replacement boundary: cancellation observed before the rename
	// discards this operation's staging file and leaves the destination untouched.
	if ([MADReportExportCancellation isCurrentCancelled]) {
		[fileManager removeItemAtURL: stagingURL error: NULL];
		if (error) *error = [MADReportExportCancellation currentCancellationError];
		return NO;
	}

	return MADReportExporterPDFReplaceFile(stagingURL, url, error);
#endif
}

@end
