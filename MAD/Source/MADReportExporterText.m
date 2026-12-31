//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADReportExporterText.m
//  MAD
//
//  See MADReportExporterText.h.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADReportExporterText.h"

#import "MADReportExportSource.h"
#import <MAD/RptqQuery.h>
#import "MADReportExportWriter.h"
#import "MADReportExporterRegistry.h"

#import <Foundation/NSArray.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSString.h>
#import <Foundation/NSValue.h>

const NSUInteger MADReportExporterTextMaximumValueLength = 400;

// The two spaces between columns: wide enough to read, narrow enough that a wide
// table still fits a terminal's worth of fields.
static NSString * const MADReportExporterTextColumnSeparator = @"  ";

// A cell as one line of text: the value's string with the characters that would break
// the table escaped, and anything past the maximum elided.
static NSString *MADReportExporterTextCell(NSString *value) {
	NSMutableString *cell = [NSMutableString stringWithCapacity: value.length];
	NSUInteger index = 0;
	while (index < value.length && cell.length < MADReportExporterTextMaximumValueLength) {
		unichar character = [value characterAtIndex: index];
		switch (character) {
			case '\n': [cell appendString: @"\\n"]; break;
			case '\r': [cell appendString: @"\\r"]; break;
			case '\t': [cell appendString: @"\\t"]; break;
			default:   [cell appendFormat: @"%C", character]; break;
		}
		index++;
	}
	if (index < value.length) {
		[cell appendString: @"..."];
	}
	return cell;
}

// Padding by character count, not by bytes: a wide character is one column to the
// reader even though its UTF-8 form is several bytes, so %-*s with UTF8String would
// misalign every row after it.
static void MADReportExporterAppendSpaces(NSMutableString *out, NSUInteger count) {
	static NSString * const spaces = @"                                                                ";
	while (count >= spaces.length) {
		[out appendString: spaces];
		count -= spaces.length;
	}
	if (count > 0) {
		[out appendString: [spaces substringToIndex: count]];
	}
}

// The row's cells, with the source's value spelling and table escaping applied in
// one place so the width pass and the write pass cannot disagree.
static NSArray <NSString *> *MADReportExporterTextRowCells(MADReportExportSource *source,
														   NSDictionary <NSString *, id> *row,
														   NSArray <NSString *> *columnKeys) {
	NSMutableArray <NSString *> *cells = [NSMutableArray arrayWithCapacity: columnKeys.count];
	for (NSString *columnKey in columnKeys) {
		[cells addObject: MADReportExporterTextCell([source stringForValue: row[columnKey]
																  columnKey: columnKey])];
	}
	return cells;
}

// One padded line: every column except the last takes its width, so no line ends in
// spaces.
static void MADReportExporterTextAppendRow(NSMutableString *out,
										   NSArray <NSString *> *cells,
										   NSArray <NSNumber *> *widths) {
	NSUInteger column = 0;
	for (NSString *cell in cells) {
		if (column > 0) [out appendString: MADReportExporterTextColumnSeparator];
		[out appendString: cell];
		if (column + 1 < cells.count) {
			MADReportExporterAppendSpaces(out, widths[column].unsignedIntegerValue - cell.length);
		}
		column++;
	}
	[out appendString: @"\n"];
}

@implementation MADReportExporterText

+ (void)load {
	// Registered by link, the way a driver is (MADReportExporterRegistry.h); the CLI
	// reaches it by name and never by importing this class.
	[MADReportExporterRegistry registerExporterClass: self];
}

+ (NSString *)formatName {
	return @"text";
}

+ (NSString *)formatDescription {
	return @"the rows as a fixed-width text table";
}

+ (NSString *)fileExtension {
	return @"txt";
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
									 userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"The text export requires an export source.", @"Error when the text exporter is called without an export source.") }];
		}
		return NO;
	}

	NSArray <NSString *> *columnKeys = source.columnKeys;

	// The source pins its snapshot, so the table can be walked twice: once to
	// validate the rows and find each column's widest cell without retaining the
	// cells, then once to stream padded lines to the destination.
	NSMutableArray <NSNumber *> *widths = [NSMutableArray arrayWithCapacity: columnKeys.count];
	for (NSString *columnKey in columnKeys) {
		[widths addObject: @(columnKey.length)];
	}

	NSError *readFailure = nil;
	NSUInteger firstPassRows = 0;
	MADReportRowReader *reader = [source rowReaderFromRow: 0 limit: NSNotFound error: &readFailure];
	while (readFailure == nil && ![MADReportExportCancellation isCurrentCancelled]) {
		@autoreleasepool {
			NSError *rowError = nil;
			NSDictionary <NSString *, id> *row = [reader nextRowWithError: &rowError];
			if (row == nil) {
				if (rowError != nil) readFailure = rowError;
				break;
			}
			if (![row isKindOfClass: [NSDictionary class]]) {
				readFailure = [NSError errorWithDomain: @"MADReportExport" code: 5
											  userInfo: @{ NSLocalizedDescriptionKey:
					NSLocalizedString(@"The report returned a malformed row during the text export.", @"Error when a text export row is not a dictionary.") }];
				break;
			}
			firstPassRows++;

			NSArray <NSString *> *cells = MADReportExporterTextRowCells(source, row, columnKeys);
			NSUInteger column = 0;
			for (NSString *cell in cells) {
				NSUInteger width = widths[column].unsignedIntegerValue;
				if (cell.length > width) widths[column] = @(cell.length);
				column++;
			}
		}
	}
	[reader close];
	if (readFailure == nil && [MADReportExportCancellation isCurrentCancelled]) {
		readFailure = [MADReportExportCancellation currentCancellationError];
	}
	if (readFailure != nil) {
		if (error != NULL) *error = readFailure;
		return NO;
	}

	NSError *failure = nil;
	reader = [source rowReaderFromRow: 0 limit: NSNotFound error: &failure];
	if (failure != nil) {
		[reader close];
		if (error != NULL) *error = failure;
		return NO;
	}
	MADReportExportWriter *writer = [MADReportExportWriter streamingWriterToURL: url error: error];
	if (writer == nil) {
		[reader close];
		return NO;
	}

	NSMutableString *buffer = [[NSMutableString alloc] initWithCapacity: 262144];
	[buffer appendFormat: @"%@ -- %lu %@, %lu %@\n\n",
		source.driverName.length > 0 ? source.driverName : @"(unknown driver)",
		(unsigned long)columnKeys.count, columnKeys.count == 1 ? @"column" : @"columns",
		(unsigned long)source.numberOfRows, source.numberOfRows == 1 ? @"row" : @"rows"];
	MADReportExporterTextAppendRow(buffer, columnKeys, widths);

	BOOL done = NO;
	NSUInteger secondPassRows = 0;
	while (failure == nil && !done && ![MADReportExportCancellation isCurrentCancelled]) {
		@autoreleasepool {
			NSError *rowError = nil;
			NSDictionary <NSString *, id> *row = [reader nextRowWithError: &rowError];
			if (row == nil) {
				if (rowError != nil) failure = rowError;
				done = YES;
			} else if ([row isKindOfClass: [NSDictionary class]]) {
				secondPassRows++;
				MADReportExporterTextAppendRow(buffer, MADReportExporterTextRowCells(source, row, columnKeys), widths);
			} else {
				failure = [NSError errorWithDomain: @"MADReportExport" code: 5
										  userInfo: @{ NSLocalizedDescriptionKey:
					NSLocalizedString(@"The report returned a malformed row during the text export.", @"Error when a text export row is not a dictionary.") }];
				done = YES;
			}
		}
		if (failure == nil && buffer.length >= 262144) {
			@autoreleasepool {
				NSError *writeError = nil;
				if (![writer writeString: buffer error: &writeError]) {
					failure = writeError ?: [NSError errorWithDomain: @"MADReportExport" code: 5
														  userInfo: @{ NSLocalizedDescriptionKey:
						NSLocalizedString(@"The export could not be written.", @"Error when a streamed export write fails without a more specific error.") }];
				}
				[buffer setString: @""];
			}
		}
	}
	[reader close];
	if (failure == nil && [MADReportExportCancellation isCurrentCancelled]) {
		failure = [MADReportExportCancellation currentCancellationError];
	}
	if (failure == nil && secondPassRows != firstPassRows) {
		failure = [NSError errorWithDomain: @"MADReportExport" code: 5
								  userInfo: @{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"The report row count changed during the text export.", @"Error when a two-pass text export sees different row counts.") }];
	}

	if (failure == nil) {
		@autoreleasepool {
			NSError *writeError = nil;
			if (![writer writeString: buffer error: &writeError]) {
				failure = writeError ?: [NSError errorWithDomain: @"MADReportExport" code: 5
													  userInfo: @{ NSLocalizedDescriptionKey:
					NSLocalizedString(@"The export could not be written.", @"Error when a streamed export write fails without a more specific error.") }];
			}
			[buffer setString: @""];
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
