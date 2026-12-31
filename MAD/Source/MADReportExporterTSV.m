//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADReportExporterTSV.m
//  MAD
//
//  See MADReportExporterTSV.h.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADReportExporterTSV.h"

#import "MADReportExportSource.h"
#import "MADReportExportWriter.h"
#import "MADReportExporterRegistry.h"

@implementation MADReportExporterTSV

+ (void)load {
	[MADReportExporterRegistry registerExporterClass: self];
}

+ (NSString *)formatName {
	return @"tsv";
}

+ (NSString *)formatDescription {
	return @"the rows as tab-separated values";
}

+ (NSString *)fileExtension {
	return @"tsv";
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

+ (NSString *)escapedField:(NSString *)value {
	if ([value rangeOfString: @"\t"].location == NSNotFound &&
		[value rangeOfString: @"\r"].location == NSNotFound &&
		[value rangeOfString: @"\n"].location == NSNotFound &&
		[value rangeOfString: @"\""].location == NSNotFound) {
		return value;
	}
	NSString *escaped = [value stringByReplacingOccurrencesOfString: @"\"" withString: @"\"\""];
	return [NSString stringWithFormat: @"\"%@\"", escaped];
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
									 userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"The TSV export requires an export source.", @"Error when the TSV exporter is called without an export source.") }];
		}
		return NO;
	}

	MADReportExportWriter *writer = [MADReportExportWriter streamingWriterToURL: url error: error];
	if (writer == nil) return NO;

	NSArray <NSString *> *columnKeys = source.columnKeys;
	NSMutableString *buffer = [[NSMutableString alloc] initWithCapacity: 262144];

	NSUInteger column = 0;
	for (NSString *columnKey in columnKeys) {
		if (column++ > 0) [buffer appendString: @"\t"];
		[buffer appendString: [MADReportExporterTSV escapedField: columnKey]];
	}
	[buffer appendString: @"\n"];

	NSError *failure = nil;
	MADReportRowReader *reader = [source rowReaderFromRow: 0 limit: NSNotFound error: &failure];
	while (reader != nil && failure == nil && ![MADReportExportCancellation isCurrentCancelled]) {
		@autoreleasepool {
			NSDictionary <NSString *, id> *row = [reader nextRowWithError: &failure];
			if (row == nil) break;
			column = 0;
			for (NSString *columnKey in columnKeys) {
				if (column++ > 0) [buffer appendString: @"\t"];
				NSString *value = [source stringForValue: row[columnKey] columnKey: columnKey];
				[buffer appendString: [MADReportExporterTSV escapedField: value]];
			}
			[buffer appendString: @"\n"];
			if (buffer.length >= 262144) {
				if (![writer writeString: buffer error: &failure]) break;
				[buffer setString: @""];
			}
		}
	}
	[reader close];
	if (failure == nil && [MADReportExportCancellation isCurrentCancelled]) {
		failure = [MADReportExportCancellation currentCancellationError];
	}
	if (failure != nil) {
		[writer cancel];
		if (error != NULL) *error = failure;
		return NO;
	}
	if (buffer.length > 0 && ![writer writeString: buffer error: error]) {
		[writer cancel];
		return NO;
	}
	return [writer finishWithError: error];
}

@end
