//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADReportExporterJSON.m
//  MAD
//
//  See MADReportExporterJSON.h.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADReportExporterJSON.h"

#import "MADReportExportSource.h"
#import <MAD/RptqQuery.h>
#import "MADReportExportWriter.h"
#import "MADReportExporterRegistry.h"

#import <Foundation/NSArray.h>
#import <Foundation/NSData.h>
#import <Foundation/NSDate.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSString.h>
#import <Foundation/NSNull.h>
#import <Foundation/NSValue.h>

// The schema's identifier: a reader dispatches on it the way docs/project/MAD_FORMAT.md's magic
// dispatches on a container.  It changes when the members' meaning changes, not when
// one is added.
static NSString * const MADReportExporterJSONFormat = @"mad.report/1";
static const NSUInteger MADReportJSONSinkFlushThreshold = 262144;

@implementation MADReportJSONSink {
	MADReportExportWriter *_writer;
	NSMutableString *_buffer;
	NSError *_error;
	BOOL _finished;
}

- (instancetype)initWithWriter:(MADReportExportWriter *)writer {
	if (self = [super init]) {
		_writer = writer;
		_buffer = [[NSMutableString alloc] initWithCapacity: MADReportJSONSinkFlushThreshold];
	}
	return self;
}

- (instancetype)initWithMutableString:(NSMutableString *)string {
	if (self = [super init]) {
		_writer = nil;
		_buffer = string;
	}
	return self;
}

- (nullable NSError *)error {
	return _error;
}

- (void)flushChunk {
	if (_writer == nil || _error != nil || _buffer.length == 0) return;
	NSData *data = [_buffer dataUsingEncoding: NSUTF8StringEncoding];
	if (data == nil) {
		_error = [NSError errorWithDomain: @"MADReportExport" code: 1
								  userInfo: @{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"The export could not be encoded as UTF-8.", @"Error when the exported text cannot be encoded.") }];
		return;
	}
	[_buffer setString: @""];
	NSError *writeError = nil;
	if (![_writer writeData: data error: &writeError]) {
		_error = writeError ?: [NSError errorWithDomain: @"MADReportExport" code: 5
												 userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"The export could not be written.", @"Error when a streamed export write fails without a more specific error.") }];
	}
}

- (void)appendString:(NSString *)string {
	if (_error != nil || _finished || string.length == 0) return;
	[_buffer appendString: string];
	if (_writer != nil && _buffer.length >= MADReportJSONSinkFlushThreshold) {
		[self flushChunk];
	}
}

- (void)appendFormat:(NSString *)format, ... {
	if (_error != nil || _finished) return;
	va_list arguments;
	va_start(arguments, format);
	NSString *text = [[NSString alloc] initWithFormat: format arguments: arguments];
	va_end(arguments);
	[self appendString: text];
}

- (BOOL)finishWithError:(NSError * _Nullable __autoreleasing *)error {
	if (_finished) {
		if (error) *error = _error;
		return _error == nil;
	}
	_finished = YES;
	if (_writer == nil) return YES;
	if (_error == nil) [self flushChunk];
	if (_error != nil) {
		[_writer cancel];
		if (error) *error = _error;
		return NO;
	}
	return [_writer finishWithError: error];
}

- (void)cancel {
	if (_writer != nil && !_finished) {
		[_writer cancel];
	}
	_finished = YES;
}

@end

@implementation MADReportExporterJSON {
	BOOL _exactValues;
}

- (BOOL)exactValues {
	return _exactValues;
}

+ (void)load {
	[MADReportExporterRegistry registerExporterClass: self];
}

+ (NSString *)formatName {
	return @"json";
}

+ (NSString *)formatDescription {
	return @"the rows as JSON, one object per row";
}

+ (NSString *)fileExtension {
	return @"json";
}

+ (BOOL)requiresOutputPath {
	return NO;
}

+ (BOOL)supportsExactValues {
	return YES;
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
	if (![MADReportExportSource validateExportEligibilityForDocument: document query: nil error: error]) return NO;
	// Build the root source here, not through the query variant: a subclass that
	// overrides the query variant (json-report) must not re-enter this method.
	MADReportExportSource *source = [MADReportExportSource sourceWithDocument: document error: error];
	if (source == nil) return NO;
	return [self writeJSONWithSource: source toURL: url options: options error: error];
}

- (BOOL)exportDocument:(id <MADDocumentDataProtocol>)document
				 query:(nullable RptqQuery *)query
				 toURL:(NSURL *)url
			   options:(MADReportExportOptions)options
				 error:(NSError * _Nullable __autoreleasing *)error {
	if (![MADReportExportSource validateExportEligibilityForDocument: document query: query error: error]) return NO;
	MADReportExportSource *source = [MADReportExportSource sourceWithDocument: document query: query error: error];
	if (source == nil) return NO;
	return [self writeJSONWithSource: source toURL: url options: options error: error];
}

- (BOOL)exportDocument:(id <MADDocumentDataProtocol>)document
				 query:(nullable RptqQuery *)query
		  exportSource:(MADReportExportSource *)source
				 toURL:(NSURL *)url
			   options:(MADReportExportOptions)options
				 error:(NSError * _Nullable __autoreleasing *)error {
	(void)document;
	(void)query;
	if (source == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADReportExport" code: 7
									 userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"The JSON export requires an export source.", @"Error when the JSON exporter is called without an export source.") }];
		}
		return NO;
	}
	return [self writeJSONWithSource: source toURL: url options: options error: error];
}

- (BOOL)writeJSONWithSource:(MADReportExportSource *)source
					  toURL:(NSURL *)url
					options:(MADReportExportOptions)options
					  error:(NSError * _Nullable __autoreleasing *)error {
	_exactValues = (options & MADReportExportOptionsExactValues) != 0;
	MADReportExportWriter *writer = [MADReportExportWriter streamingWriterToURL: url error: error];
	if (writer == nil) return NO;
	MADReportJSONSink *sink = [[MADReportJSONSink alloc] initWithWriter: writer];
	[sink appendString: @"{\n"];
	NSError *entriesError = nil;
	BOOL written = [self writeEntriesToSink: sink source: source error: &entriesError];
	if (!written) {
		[sink cancel];
		if (error) *error = entriesError;
		return NO;
	}
	[sink appendString: @"\n}\n"];
	if (sink.error != nil) {
		[sink cancel];
		if (error) *error = sink.error;
		return NO;
	}
	return [sink finishWithError: error];
}

- (BOOL)writeEntriesToSink:(MADReportJSONSink *)sink
					source:(MADReportExportSource *)source
					 error:(NSError * _Nullable __autoreleasing *)error {

	// Each member but the first is *preceded* by its comma, so the object never ends on
	// a comma and a subclass appending a member after -super has one place to put its
	// own.

	NSString *formatName = _exactValues ? @"mad.report/2" : MADReportExporterJSONFormat;
	[sink appendFormat: @"  \"format\": %@", [MADReportExporterJSON quotedString: formatName]];

	[sink appendString: @",\n  \"document\": {\n"];
	[sink appendFormat: @"    \"driver\": %@\n", [MADReportExporterJSON quotedString: source.driverName]];
	[sink appendString: @"  }"];

	[sink appendString: @",\n  \"query\": {\n"];
	[sink appendFormat: @"    \"sql\": %@,\n", [MADReportExporterJSON quotedString: source.sql]];
	[sink appendFormat: @"    \"rowCount\": %lu\n", (unsigned long)source.numberOfRows];
	[sink appendString: @"  }"];

	[sink appendString: @",\n  \"columns\": ["];
	NSUInteger column = 0;
	for (NSString *columnKey in source.columnKeys) {
		[sink appendString: column == 0 ? @"\n" : @",\n"];
		[sink appendString: @"    {\n"];
		[sink appendFormat: @"      \"key\": %@,\n", [MADReportExporterJSON quotedString: columnKey]];
		[sink appendFormat: @"      \"name\": %@,\n", [MADReportExporterJSON quotedString: [source columnName: columnKey]]];

		NSString *table = [source columnTable: columnKey];
		[sink appendFormat: @"      \"table\": %@,\n",
			table != nil ? [MADReportExporterJSON quotedString: table] : @"null"];

		NSString *type = _exactValues ? [source exactColumnType: columnKey] : [source columnType: columnKey];
		if (type == nil) type = [source columnType: columnKey];
		if (_exactValues) {
			[sink appendFormat: @"      \"type\": %@,\n",
				type != nil ? [MADReportExporterJSON quotedString: type] : @"null"];
			[sink appendFormat: @"      \"encoding\": %@\n",
				[MADReportExporterJSON quotedString: [source columnEncoding: columnKey]]];
		} else {
			[sink appendFormat: @"      \"type\": %@\n",
				type != nil ? [MADReportExporterJSON quotedString: type] : @"null"];
		}

		[sink appendString: @"    }"];
		column++;
	}
	if (column > 0) [sink appendString: @"\n  ]"]; else [sink appendString: @"]"];

	[sink appendString: @",\n  \"rows\": ["];
	NSError *failure = nil;
	MADReportRowReader *reader = [source rowReaderFromRow: 0 limit: NSNotFound error: &failure];
	BOOL wroteRow = NO;
	BOOL done = NO;
	while (failure == nil && sink.error == nil && !done &&
		   ![MADReportExportCancellation isCurrentCancelled]) {
		@autoreleasepool {
			NSError *rowError = nil;
			NSDictionary <NSString *, id> *row = [reader nextRowWithError: &rowError];
			if (row == nil) {
				if (rowError != nil) failure = rowError;
				done = YES;
			} else if ([row isKindOfClass: [NSDictionary class]]) {
				[sink appendString: wroteRow ? @",\n" : @"\n"];
				wroteRow = YES;

				// One row per line: a report of any size stays skimmable, and the structure
				// above it stays indented.
				[sink appendString: @"    { "];
				column = 0;
				for (NSString *columnKey in source.columnKeys) {
					if (column > 0) [sink appendString: @", "];
					[sink appendFormat: @"%@: ", [MADReportExporterJSON quotedString: columnKey]];
					if (_exactValues) {
						BOOL quoted = NO;
						NSError *valueError = nil;
						NSString *token = [source exactJSONTokenForValue: row[columnKey]
														columnKey: columnKey
													 isQuoted: &quoted
														error: &valueError];
						if (token == nil) {
							failure = valueError ?: [NSError errorWithDomain: @"MADReportExport"
																							 code: 6
																						 userInfo: @{ NSLocalizedDescriptionKey:
								NSLocalizedString(@"The exact export could not represent a value.", @"Error when an exact JSON export cannot encode a cell.") }];
							break;
						}
						if (quoted) {
							[sink appendString: [MADReportExporterJSON quotedString: token]];
						} else {
							[sink appendString: token];
						}
					} else {
						[MADReportExporterJSON appendValue: row[columnKey] toSink: sink source: source columnKey: columnKey];
					}
					column++;
				}
				[sink appendString: @" }"];
			}
		}
	}
	[reader close];
	if (failure == nil && [MADReportExportCancellation isCurrentCancelled]) {
		failure = [MADReportExportCancellation currentCancellationError];
	}
	if (failure == nil && sink.error != nil) failure = sink.error;
	if (failure != nil) {
		if (error) *error = failure;
		return NO;
	}
	if (wroteRow) [sink appendString: @"\n  ]"]; else [sink appendString: @"]"];
	return YES;
}

- (void)appendEntriesToJSON:(NSMutableString *)json source:(MADReportExportSource *)source {
	MADReportJSONSink *sink = [[MADReportJSONSink alloc] initWithMutableString: json];
	[self writeEntriesToSink: sink source: source error: NULL];
}

#pragma mark - JSON spelling

+ (NSString *)quotedString:(NSString *)string {
	NSUInteger length = string.length;
	NSMutableString *quoted = [NSMutableString stringWithCapacity: length + 2];
	[quoted appendString: @"\""];
	NSUInteger index = 0;
	while (index < length) {
		// Append the longest ordinary UTF-16 run at once; the escaping switch
		// below runs only for characters that change the JSON spelling.
		NSUInteger runStart = index;
		unichar character = 0;
		while (index < length) {
			character = [string characterAtIndex: index];
			if (character == '"' || character == '\\' || character < 0x20) break;
			index++;
		}
		if (index > runStart) {
			[quoted appendString: [string substringWithRange: NSMakeRange(runStart, index - runStart)]];
		}
		if (index >= length) break;
		switch (character) {
			case '"':  [quoted appendString: @"\\\""]; break;
			case '\\': [quoted appendString: @"\\\\"]; break;
			case '\b': [quoted appendString: @"\\b"]; break;
			case '\f': [quoted appendString: @"\\f"]; break;
			case '\n': [quoted appendString: @"\\n"]; break;
			case '\r': [quoted appendString: @"\\r"]; break;
			case '\t': [quoted appendString: @"\\t"]; break;
			default:
				if (character < 0x20) {
					[quoted appendFormat: @"\\u%04x", (unsigned int)character];
				} else {
					[quoted appendFormat: @"%C", character];
				}
				break;
		}
		index++;
	}
	[quoted appendString: @"\""];
	return quoted;
}

+ (void)appendValue:(nullable id)value toSink:(MADReportJSONSink *)sink source:(MADReportExportSource *)source {
	[self appendValue: value toSink: sink source: source columnKey: nil];
}

+ (void)appendValue:(nullable id)value
			 toSink:(MADReportJSONSink *)sink
			 source:(MADReportExportSource *)source
		  columnKey:(nullable NSString *)columnKey {
	if (value == nil || value == [NSNull null]) {
		[sink appendString: @"null"];
		return;
	}
	if ([value isKindOfClass: [NSNumber class]]) {
		// Numbers stay numbers -- a JSON reader should not have to parse them back --
		// and the source spells them consistently with CSV/text and the CLI,
		// including the column's declared decimal scale.
		NSString *spelled = columnKey.length > 0
			? [source stringForValue: value columnKey: columnKey]
			: [MADReportExportSource stringForNumber: (NSNumber *)value];
		[sink appendString: spelled];
		return;
	}
	NSString *text = columnKey.length > 0
		? [source stringForValue: value columnKey: columnKey]
		: [source stringForValue: value];
	[sink appendString: [MADReportExporterJSON quotedString: text]];
}

+ (void)appendValue:(nullable id)value to:(NSMutableString *)json source:(MADReportExportSource *)source {
	MADReportJSONSink *sink = [[MADReportJSONSink alloc] initWithMutableString: json];
	[self appendValue: value toSink: sink source: source];
}

@end
