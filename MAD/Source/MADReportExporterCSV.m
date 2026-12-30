//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADReportExporterCSV.m
//  MAD
//
//  See MADReportExporterCSV.h.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADReportExporterCSV.h"

#import "MADReportExportSource.h"
#import <MAD/RptqQuery.h>
#import "MADReportExportWriter.h"
#import "MADReportExporterRegistry.h"

#import <Foundation/NSArray.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSString.h>
#import <Foundation/NSValue.h>

static NSString * const MADReportExporterCSVLineEnding = @"\r\n";

// RFC 4180: a field is quoted when it holds a quote, a comma, a carriage return or a
// line feed; an embedded quote is doubled.  Everything else is written as it is.
static NSString *MADReportExporterCSVField(NSString *value) {
	if ([value rangeOfString: @"\""].location == NSNotFound &&
		[value rangeOfString: @","].location == NSNotFound &&
		[value rangeOfString: @"\n"].location == NSNotFound &&
		[value rangeOfString: @"\r"].location == NSNotFound) {
		return value;
	}
	NSMutableString *quoted = [NSMutableString stringWithCapacity: value.length + 2];
	[quoted appendString: @"\""];
	NSUInteger index = 0;
	while (index < value.length) {
		unichar character = [value characterAtIndex: index];
		if (character == '"') [quoted appendString: @"\"\""];
		else [quoted appendFormat: @"%C", character];
		index++;
	}
	[quoted appendString: @"\""];
	return quoted;
}

@implementation MADReportExporterCSV

+ (void)load {
	[MADReportExporterRegistry registerExporterClass: self];
}

+ (NSString *)formatName {
	return @"csv";
}

+ (NSString *)formatDescription {
	return @"the rows as RFC 4180 CSV";
}

+ (NSString *)fileExtension {
	return @"csv";
}

+ (BOOL)requiresOutputPath {
	return NO;
}

+ (BOOL)isAvailable {
	return YES;
}

+ (NSString *)unavailableReason {
	return nil;
}

+ (BOOL)supportsVerifiedDataExport {
	return YES;
}

- (BOOL)exportDocument:(id <MADDocumentDataProtocol>)document
				 toURL:(NSURL *)url
			   options:(MADReportExportOptions)options
				 error:(NSError * _Nullable __autoreleasing *)error {
	return [self exportDocument: document query: nil toURL: url options: options error: error];
}

- (BOOL)exportDocument:(id <MADDocumentDataProtocol>)document
				 query:(nullable RptqQuery *)query
				 toURL:(NSURL *)url
			   options:(MADReportExportOptions)options
				 error:(NSError * _Nullable __autoreleasing *)error {
	if (![MADReportExportSource validateExportEligibilityForDocument: document query: query error: error]) return NO;
	MADReportExportSource *source = [MADReportExportSource sourceWithDocument: document query: query error: error];
	if (source == nil) return NO;
	return [self exportDocument: document query: query exportSource: source toURL: url options: options error: error];
}

- (BOOL)exportDocument:(id <MADDocumentDataProtocol>)document
				 query:(nullable RptqQuery *)query
		  exportSource:(MADReportExportSource *)source
				 toURL:(NSURL *)url
			   options:(MADReportExportOptions)options
				 error:(NSError * _Nullable __autoreleasing *)error {
	(void)query;
	(void)document;
	if (source == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADReportExport" code: 7
									 userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"The CSV export requires an export source.", @"Error when the CSV exporter is called without an export source.") }];
		}
		return NO;
	}

	MADReportExportWriter *writer = [MADReportExportWriter streamingWriterToURL: url error: error];
	if (writer == nil) return NO;

	NSArray <NSString *> *columnKeys = source.columnKeys;
	NSMutableString *buffer = [[NSMutableString alloc] initWithCapacity: 262144];

	NSUInteger column = 0;
	for (NSString *columnKey in columnKeys) {
		if (column > 0) [buffer appendString: @","];
		[buffer appendString: MADReportExporterCSVField(columnKey)];
		column++;
	}
	[buffer appendString: MADReportExporterCSVLineEnding];

	NSError *failure = nil;
	MADReportRowReader *reader = [source rowReaderFromRow: 0 limit: NSNotFound error: &failure];
	BOOL done = NO;
	while (failure == nil && !done && ![MADReportExportCancellation isCurrentCancelled]) {
		@autoreleasepool {
			NSError *rowError = nil;
			NSDictionary <NSString *, id> *row = [reader nextRowWithError: &rowError];
			if (row == nil) {
				if (rowError != nil) failure = rowError;
				done = YES;
			} else if ([row isKindOfClass: [NSDictionary class]]) {
				column = 0;
				for (NSString *columnKey in columnKeys) {
					if (column > 0) [buffer appendString: @","];
					[buffer appendString: MADReportExporterCSVField([source stringForValue: row[columnKey]
																		   columnKey: columnKey])];
					column++;
				}
				[buffer appendString: MADReportExporterCSVLineEnding];
			}
		}
		if (failure == nil && buffer.length >= 262144) {
			@autoreleasepool {
				NSData *chunk = [buffer dataUsingEncoding: NSUTF8StringEncoding];
				if (chunk == nil) {
					failure = [NSError errorWithDomain: @"MADReportExport" code: 1
											  userInfo: @{ NSLocalizedDescriptionKey:
						NSLocalizedString(@"The export could not be encoded as UTF-8.", @"Error when the exported text cannot be encoded.") }];
				} else if (![writer writeData: chunk error: &failure]) {
					failure = failure ?: [NSError errorWithDomain: @"MADReportExport" code: 5
														 userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"The export could not be written.", @"Error when a streamed export write fails without a more specific error.") }];
				}
				[buffer setString: @""];
			}
		}
	}
	[reader close];
	if (failure == nil && [MADReportExportCancellation isCurrentCancelled]) {
		failure = [MADReportExportCancellation currentCancellationError];
	}

	if (failure == nil) {
		@autoreleasepool {
			NSData *chunk = [buffer dataUsingEncoding: NSUTF8StringEncoding];
			if (chunk == nil) {
				failure = [NSError errorWithDomain: @"MADReportExport" code: 1
										  userInfo: @{ NSLocalizedDescriptionKey:
					NSLocalizedString(@"The export could not be encoded as UTF-8.", @"Error when the exported text cannot be encoded.") }];
			} else if (![writer writeData: chunk error: &failure]) {
				failure = failure ?: [NSError errorWithDomain: @"MADReportExport" code: 5
													 userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"The export could not be written.", @"Error when a streamed export write fails without a more specific error.") }];
			}
		}
	}
	if (failure != nil) {
		[writer cancel];
		if (error != NULL) *error = failure;
		return NO;
	}
	return [writer finishWithError: error];
}

@end
