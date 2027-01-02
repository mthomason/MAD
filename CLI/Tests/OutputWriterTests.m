//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  OutputWriterTests.m
//  MAD Designer
//
//  Standalone tests for the CLI row and table writers.  The program links only
//  Foundation and compiles MADQueryResult.m and the two output sources beside
//  it, so it runs without a built MAD framework.  See run-output-tests.sh.
//

#import <Foundation/Foundation.h>
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#import <MADQL/MADQueryResult.h>
#import "MADCLIRowOutput.h"
#import "MADCLITableWriter.h"

static NSUInteger MADCTestFailureCount = 0;

static void MADCTestExpect(BOOL condition, NSString *what) {
	if (!condition) {
		MADCTestFailureCount++;
		fprintf(stderr, "FAIL: %s\n", what.UTF8String);
	}
}

static void MADCTestEqualStrings(NSString *actual, NSString *expected, NSString *what) {
	if (![actual isEqualToString: expected]) {
		MADCTestFailureCount++;
		fprintf(stderr, "FAIL: %s\nexpected: |%s|\nactual:   |%s|\n",
				what.UTF8String, expected.UTF8String, actual.UTF8String);
	}
}

static void MADCTestEqualObjects(id actual, id expected, NSString *what) {
	if (![actual isEqual: expected]) {
		MADCTestFailureCount++;
		fprintf(stderr, "FAIL: %s\nexpected: |%s|\nactual:   |%s|\n",
				what.UTF8String,
				[[expected description] UTF8String],
				[[actual description] UTF8String]);
	}
}

static void MADCTestEqualUnsigned(NSUInteger actual, NSUInteger expected, NSString *what) {
	if (actual != expected) {
		MADCTestFailureCount++;
		fprintf(stderr, "FAIL: %s\nexpected: %lu\nactual:   %lu\n",
				what.UTF8String, (unsigned long)expected, (unsigned long)actual);
	}
}

static void MADCTestContains(NSString *haystack, NSString *needle, NSString *what) {
	if ([haystack rangeOfString: needle].location == NSNotFound) {
		MADCTestFailureCount++;
		fprintf(stderr, "FAIL: %s\nmissing: |%s|\nin:      |%s|\n",
				what.UTF8String, needle.UTF8String, haystack.UTF8String);
	}
}

static void MADCTestDoesNotContain(NSString *haystack, NSString *needle, NSString *what) {
	if ([haystack rangeOfString: needle].location != NSNotFound) {
		MADCTestFailureCount++;
		fprintf(stderr, "FAIL: %s\nunexpected: |%s|\nin:         |%s|\n",
				what.UTF8String, needle.UTF8String, haystack.UTF8String);
	}
}

typedef NSError * _Nullable (^MADCTestWriterBlock)(FILE *file);

static NSString *MADCTestCapture(MADCTestWriterBlock writer,
								 NSError * _Nullable * _Nullable outError) {
	char *buffer = NULL;
	size_t size = 0;
	FILE *file = open_memstream(&buffer, &size);
	if (file == NULL) {
		if (outError != NULL) {
			*outError = [NSError errorWithDomain: NSPOSIXErrorDomain code: errno userInfo: nil];
		}
		return @"";
	}

	NSError *error = writer(file);
	if (fclose(file) != 0 && error == nil) {
		error = [NSError errorWithDomain: NSPOSIXErrorDomain code: errno userInfo: nil];
	}

	NSString *output = @"";
	if (buffer != NULL) {
		output = [[NSString alloc] initWithBytes: buffer length: size
										encoding: NSUTF8StringEncoding] ?: @"";
	}
	free(buffer);
	if (outError != NULL) *outError = error;
	return output;
}

static NSString *MADCTestOutput(MADQueryResult *result,
								void (^ _Nullable configure)(MADCLIRowOptions *options)) {
	MADCLIRowOptions *options = [[MADCLIRowOptions alloc] init];
	if (configure != nil) configure(options);

	NSError *error = nil;
	NSString *output = MADCTestCapture(^NSError * _Nullable(FILE *file) {
		return [MADCLIRowWriter writeResult: result options: options toFile: file];
	}, &error);
	MADCTestExpect(error == nil, [NSString stringWithFormat: @"write failed: %@", error]);
	return output;
}

static NSString *MADCTestLastNonemptyLine(NSString *text) {
	NSArray<NSString *> *lines = [text componentsSeparatedByString: @"\n"];
	for (NSInteger index = (NSInteger)lines.count - 1; index >= 0; index--) {
		if (lines[(NSUInteger)index].length > 0) return lines[(NSUInteger)index];
	}
	return @"";
}

static id _Nullable MADCTestJSON(NSString *text) {
	NSData *data = [text dataUsingEncoding: NSUTF8StringEncoding];
	NSError *error = nil;
	id object = [NSJSONSerialization JSONObjectWithData: data options: 0 error: &error];
	MADCTestExpect(object != nil, [NSString stringWithFormat: @"JSON parse failed: %@", error]);
	return object;
}

static MADQueryColumn *MADCTestColumn(NSString *key, MADQueryValueKind kind) {
	return [[MADQueryColumn alloc] initWithKey: key name: key kind: kind];
}

static MADQueryResult *MADCTestResult(NSArray<MADQueryColumn *> *columns,
									  NSArray<NSArray *> *rows) {
	return [[MADQueryResult alloc] initWithColumns: columns rows: rows
										 rowCount: rows.count truncated: NO];
}

static MADQueryResult *MADCTestResultWithCount(NSArray<MADQueryColumn *> *columns,
											   NSArray<NSArray *> *rows,
											   NSUInteger rowCount,
											   BOOL truncated) {
	return [[MADQueryResult alloc] initWithColumns: columns rows: rows
										 rowCount: rowCount truncated: truncated];
}

#pragma mark - Tests

static void MADCTestFormatTokens(void) {
	MADCTestEqualStrings([MADCLIRowWriter formatNameForToken: @"table"], @"table", @"table token");
	MADCTestEqualStrings([MADCLIRowWriter formatNameForToken: @"text"], @"text", @"text token");
	MADCTestEqualStrings([MADCLIRowWriter formatNameForToken: @"csv"], @"csv", @"csv token");
	MADCTestEqualStrings([MADCLIRowWriter formatNameForToken: @"json"], @"json", @"json token");
	MADCTestEqualStrings([MADCLIRowWriter formatNameForToken: @"ndjson"], @"ndjson", @"ndjson token");
	MADCTestEqualStrings([MADCLIRowWriter formatNameForToken: @"CSV"], @"csv", @"case-insensitive token");
	MADCTestExpect([MADCLIRowWriter formatNameForToken: @"yaml"] == nil, @"unknown token is nil");
}

static void MADCTestDisplayWidths(void) {
	MADCTestEqualUnsigned(MADCLIDisplayWidth(@""), 0, @"empty width");
	MADCTestEqualUnsigned(MADCLIDisplayWidth(@"abc"), 3, @"ASCII width");
	MADCTestEqualUnsigned(MADCLIDisplayWidth(@"日本語"), 6, @"CJK width");
	MADCTestEqualUnsigned(MADCLIDisplayWidth(@"한글"), 4, @"Hangul width");
	MADCTestEqualUnsigned(MADCLIDisplayWidth(@"ＭＡＤ"), 6, @"fullwidth width");
	MADCTestEqualUnsigned(MADCLIDisplayWidth(@"é"), 1, @"combining mark width");
	MADCTestEqualUnsigned(MADCLIDisplayWidth(@"👨‍👩‍👧‍👦"), 2, @"family emoji width");
	MADCTestEqualUnsigned(MADCLIDisplayWidth(@"👍🏽"), 2, @"emoji modifier width");
}

static void MADCTestHeaderAndAlignment(void) {
	NSArray<MADQueryColumn *> *columns = @[
		MADCTestColumn(@"id", MADQueryValueKindInteger),
		MADCTestColumn(@"name", MADQueryValueKindText),
	];
	NSArray<NSArray *> *rows = @[
		@[ @1, @"a" ],
		@[ @22, @"b" ],
	];
	NSString *out = MADCTestOutput(MADCTestResult(columns, rows), nil);
	MADCTestEqualStrings(out, @"id  name\n--  ----\n 1  a\n22  b\n2 rows\n",
						 @"header order and numeric alignment");
}

static void MADCTestCJKColumns(void) {
	NSArray<MADQueryColumn *> *columns = @[
		MADCTestColumn(@"a", MADQueryValueKindText),
		MADCTestColumn(@"b", MADQueryValueKindInteger),
	];
	NSArray<NSArray *> *rows = @[ @[ @"日", @1 ] ];
	NSString *out = MADCTestOutput(MADCTestResult(columns, rows), nil);
	MADCTestEqualStrings(out, @"a   b\n--  -\n日  1\n1 row\n",
						 @"a CJK cell takes two cells and keeps the columns aligned");
}

static void MADCTestTruncation(void) {
	// A wide cell is cut at a cluster boundary and padded to the column.
	NSArray<MADQueryColumn *> *cjkColumns = @[ MADCTestColumn(@"name", MADQueryValueKindText) ];
	NSArray<NSArray *> *cjkRows = @[ @[ @"日本語日本語" ] ];
	NSString *cjk = MADCTestOutput(MADCTestResult(cjkColumns, cjkRows), ^(MADCLIRowOptions *options) {
		options.width = 8;
	});
	MADCTestEqualStrings(cjk, @"name\n--------\n日本語…\n1 row\n",
						 @"CJK truncation reserves one cell for the ellipsis");

	// A family emoji is one cluster; it is never split into its people.
	NSArray<MADQueryColumn *> *emojiColumns = @[ MADCTestColumn(@"v", MADQueryValueKindText) ];
	NSArray<NSArray *> *emojiRows = @[ @[ @"👨‍👩‍👧‍👦xyz" ] ];
	NSString *emoji = MADCTestOutput(MADCTestResult(emojiColumns, emojiRows), ^(MADCLIRowOptions *options) {
		options.width = 3;
	});
	MADCTestEqualStrings(emoji, @"v\n---\n👨‍👩‍👧‍👦…\n1 row\n",
						 @"a family emoji truncates as one grapheme cluster");

	// A base and its combining mark stay together.
	NSArray<NSArray *> *combiningRows = @[ @[ @"ééé" ] ];
	NSString *combining = MADCTestOutput(MADCTestResult(emojiColumns, combiningRows), ^(MADCLIRowOptions *options) {
		options.width = 2;
	});
	MADCTestEqualStrings(combining, @"v\n--\né…\n1 row\n",
						 @"combining marks are not separated from their base");
}

static void MADCTestNullEmptyZeroFalse(void) {
	NSArray<MADQueryColumn *> *columns = @[
		MADCTestColumn(@"null", MADQueryValueKindText),
		MADCTestColumn(@"empty", MADQueryValueKindText),
		MADCTestColumn(@"zero", MADQueryValueKindInteger),
		MADCTestColumn(@"flag", MADQueryValueKindBoolean),
	];
	NSArray<NSArray *> *rows = @[ @[ [NSNull null], @"", @0, @NO ] ];
	MADQueryResult *result = MADCTestResult(columns, rows);

	NSString *vertical = MADCTestOutput(result, ^(MADCLIRowOptions *options) {
		options.vertical = YES;
	});
	MADCTestEqualStrings(vertical,
						 @"null: NULL\nempty: \"\"\nzero: 0\nflag: false\n\n1 row\n",
						 @"NULL, empty, zero and false are distinct");

	NSString *table = MADCTestOutput(result, nil);
	MADCTestContains(table, @"NULL", @"table shows the NULL marker");
	MADCTestContains(table, @"\"\"", @"table shows the empty-string marker");
	MADCTestContains(table, @"0", @"table shows zero");
	MADCTestContains(table, @"false", @"table shows false");
}

static void MADCTestControlEscaping(void) {
	MADQueryColumn *column = [[MADQueryColumn alloc] initWithKey: @"k"
														   name: @"bad\nname"
														   kind: MADQueryValueKindText];
	NSArray<MADQueryColumn *> *columns = @[ column ];
	NSArray<NSArray *> *rows = @[ @[ @"a\tb\nc\x1b[31mred\xC2\x85" ] ];
	NSString *out = MADCTestOutput(MADCTestResult(columns, rows), nil);

	MADCTestDoesNotContain(out, @"\x1b", @"no raw ESC reaches the terminal");
	MADCTestContains(out, @"bad\\x0Aname", @"control characters in a heading are escaped");
	MADCTestContains(out, @"a\\x09b\\x0Ac\\x1B[31mred\\x85",
					 @"C0, ESC and C1 in a cell are escaped with \\xNN");
}

static void MADCTestDefaultLimit(void) {
	NSArray<MADQueryColumn *> *columns = @[ MADCTestColumn(@"n", MADQueryValueKindInteger) ];
	NSMutableArray<NSArray *> *rows = [NSMutableArray arrayWithCapacity: 26];
	for (NSUInteger value = 1; value <= 26; value++) {
		[rows addObject: @[ @(value) ]];
	}
	MADQueryResult *result = MADCTestResult(columns, rows);

	NSString *out = MADCTestOutput(result, nil);
	NSArray<NSString *> *lines = [out componentsSeparatedByString: @"\n"];
	MADCTestEqualUnsigned(lines.count, 29, @"header, rule, 25 rows, summary and the trailing empty");
	MADCTestEqualStrings(lines[0], @" n", @"numeric header is right aligned");
	MADCTestEqualStrings(lines[2], @" 1", @"first data row is right aligned");
	MADCTestEqualStrings(lines[26], @"25", @"the 25th data row is the last shown");
	MADCTestEqualStrings(lines[27], @"26 rows · showing first 25",
						 @"the default page reports the total and the showing count");
}

static void MADCTestExplicitLimits(void) {
	NSArray<MADQueryColumn *> *columns = @[ MADCTestColumn(@"n", MADQueryValueKindInteger) ];
	NSMutableArray<NSArray *> *rows = [NSMutableArray arrayWithCapacity: 26];
	for (NSUInteger value = 1; value <= 26; value++) {
		[rows addObject: @[ @(value) ]];
	}
	MADQueryResult *result = MADCTestResult(columns, rows);

	NSString *limited = MADCTestOutput(result, ^(MADCLIRowOptions *options) {
		options.displayLimit = 10;
	});
	NSArray<NSString *> *limitedLines = [limited componentsSeparatedByString: @"\n"];
	MADCTestEqualUnsigned(limitedLines.count, 14, @"header, rule, 10 rows, summary and the trailing empty");
	MADCTestEqualStrings(limitedLines[11], @"10", @"explicit limit shows exactly 10 rows");
	MADCTestEqualStrings(limitedLines[12], @"26 rows · showing first 10",
						 @"explicit limit reports the total and the showing count");

	NSString *columnsOnly = MADCTestOutput(result, ^(MADCLIRowOptions *options) {
		options.displayLimit = 0;
		options.displayLimitIsExplicit = YES;
	});
	NSArray<NSString *> *columnsOnlyLines = [columnsOnly componentsSeparatedByString: @"\n"];
	MADCTestEqualUnsigned(columnsOnlyLines.count, 4, @"explicit --limit 0 shows no data rows");
	MADCTestEqualStrings(columnsOnlyLines[2], @"26 rows · more rows available",
						 @"a zero-row page reports more rows");

	NSString *offset = MADCTestOutput(result, ^(MADCLIRowOptions *options) {
		options.offset = 5;
		options.displayLimit = 2;
	});
	NSArray<NSString *> *offsetLines = [offset componentsSeparatedByString: @"\n"];
	MADCTestEqualStrings(offsetLines[2], @"6", @"offset starts the page at row 6");
	MADCTestEqualStrings(offsetLines[3], @"7", @"the page contains the next row");
	MADCTestEqualStrings(offsetLines[4], @"26 rows · more rows available",
						 @"a later page says more rows are available");

	MADQueryResult *truncated = MADCTestResultWithCount(columns,
														@[ @[@1], @[@2], @[@3] ],
														100, YES);
	NSString *truncatedOut = MADCTestOutput(truncated, nil);
	MADCTestEqualStrings(MADCTestLastNonemptyLine(truncatedOut),
						 @"100 rows · showing first 3",
						 @"an executor-truncated result reports its known total");
}

static void MADCTestEmptyResult(void) {
	NSArray<MADQueryColumn *> *columns = @[ MADCTestColumn(@"a", MADQueryValueKindText) ];
	NSString *out = MADCTestOutput(MADCTestResult(columns, @[]), nil);
	MADCTestEqualStrings(out, @"a\n-\n0 rows\n",
						 @"an empty success still prints the header and 0 rows");
}

static void MADCTestVertical(void) {
	NSArray<MADQueryColumn *> *columns = @[
		MADCTestColumn(@"a", MADQueryValueKindInteger),
		MADCTestColumn(@"b", MADQueryValueKindText),
	];
	NSArray<NSArray *> *rows = @[
		@[ @1, @"x" ],
		@[ [NSNull null], @"" ],
	];
	NSString *out = MADCTestOutput(MADCTestResult(columns, rows), ^(MADCLIRowOptions *options) {
		options.vertical = YES;
	});
	MADCTestEqualStrings(out,
						 @"a: 1\nb: x\n\na: NULL\nb: \"\"\n\n2 rows\n",
						 @"vertical writes one block per record");
}

static void MADCTestCSV(void) {
	NSArray<MADQueryColumn *> *columns = @[
		MADCTestColumn(@"text", MADQueryValueKindText),
		MADCTestColumn(@"note", MADQueryValueKindText),
	];
	NSArray<NSArray *> *rows = @[
		@[ @"a,b", @"He said \"hi\"\nnext" ],
		@[ [NSNull null], @"" ],
		@[ @"日本語", @"plain" ],
	];
	NSString *out = MADCTestOutput(MADCTestResult(columns, rows), ^(MADCLIRowOptions *options) {
		options.format = MADCLIRowFormatCSV;
	});
	MADCTestEqualStrings(out,
						 @"text,note\r\n"
						 @"\"a,b\",\"He said \"\"hi\"\"\nnext\"\r\n"
						 @",\r\n"
						 @"日本語,plain\r\n",
						 @"RFC 4180 quoting, CRLF, NULL as empty and UTF-8");

	NSArray<MADQueryColumn *> *numericColumns = @[
		MADCTestColumn(@"a", MADQueryValueKindNumber),
		MADCTestColumn(@"b", MADQueryValueKindInteger),
	];
	NSArray<NSArray *> *numericRows = @[ @[ @"12.3400", @(LLONG_MAX) ] ];
	NSString *numeric = MADCTestOutput(MADCTestResult(numericColumns, numericRows), ^(MADCLIRowOptions *options) {
		options.format = MADCLIRowFormatCSV;
	});
	NSString *expected = [NSString stringWithFormat: @"a,b\r\n12.3400,%lld\r\n", LLONG_MAX];
	MADCTestEqualStrings(numeric, expected,
						 @"CSV keeps exact decimals and large integers unformatted");
}

static void MADCTestJSONTypes(void) {
	NSArray<MADQueryColumn *> *columns = @[
		MADCTestColumn(@"id", MADQueryValueKindInteger),
		MADCTestColumn(@"amount", MADQueryValueKindNumber),
		MADCTestColumn(@"blob", MADQueryValueKindBinary),
		MADCTestColumn(@"flag", MADQueryValueKindBoolean),
		MADCTestColumn(@"note", MADQueryValueKindText),
	];
	NSData *blob = [@"hi" dataUsingEncoding: NSUTF8StringEncoding];
	NSArray<NSArray *> *rows = @[ @[ @(LLONG_MAX), @"12.3400", blob, @NO, [NSNull null] ] ];
	MADQueryResult *result = MADCTestResult(columns, rows);

	NSDictionary *object = [MADCLIRowWriter JSONObjectForResult: result];
	MADCTestEqualUnsigned([object[@"columns"] count], 5, @"JSON columns");
	MADCTestEqualUnsigned([object[@"rows"] count], 1, @"JSON rows");
	MADCTestEqualUnsigned([object[@"rowCount"] unsignedIntegerValue], 1, @"JSON rowCount");
	MADCTestEqualUnsigned([object[@"returned"] unsignedIntegerValue], 1, @"JSON returned");
	MADCTestExpect(![object[@"truncated"] boolValue], @"JSON truncated");

	NSDictionary *idColumn = object[@"columns"][0];
	MADCTestEqualStrings(idColumn[@"key"], @"id", @"column key");
	MADCTestEqualStrings(idColumn[@"name"], @"id", @"column name");
	MADCTestEqualStrings(idColumn[@"type"], @"Integer", @"column type");
	MADCTestEqualStrings(idColumn[@"encoding"], @"number", @"column encoding");

	NSArray *values = object[@"rows"][0];
	MADCTestEqualStrings(values[0], @"9223372036854775807", @"unsafe integer is a string");
	MADCTestEqualStrings(values[1], @"12.3400", @"exact decimal is a string");
	MADCTestEqualStrings(values[2], @"aGk=", @"binary is base64");
	MADCTestExpect([values[3] isEqual: @NO], @"boolean stays boolean");
	MADCTestExpect([values[4] isKindOfClass: [NSNull class]], @"NULL is null");

	NSString *json = MADCTestOutput(result, ^(MADCLIRowOptions *options) {
		options.format = MADCLIRowFormatJSON;
	});
	MADCTestExpect([json hasSuffix: @"\n"], @"JSON output ends with one LF");
	MADCTestEqualUnsigned([[json componentsSeparatedByString: @"\n"] count], 2,
						  @"JSON is one object and one LF");

	NSString *envelope = MADCTestOutput(result, ^(MADCLIRowOptions *options) {
		options.format = MADCLIRowFormatJSON;
		options.includeEnvelope = YES;
	});
	NSDictionary *envelopeObject = MADCTestJSON(envelope);
	MADCTestExpect([envelopeObject[@"ok"] boolValue], @"envelope ok");
	MADCTestEqualUnsigned([envelopeObject[@"result"][@"rows"] count], 1,
						  @"envelope carries the result object");
}


static void MADCTestJSONIntegerSafeBoundary(void) {
	NSArray<MADQueryColumn *> *columns = @[
		MADCTestColumn(@"safe", MADQueryValueKindInteger),
		MADCTestColumn(@"at53", MADQueryValueKindInteger),
		MADCTestColumn(@"negsafe", MADQueryValueKindInteger),
		MADCTestColumn(@"negat53", MADQueryValueKindInteger),
	];
	NSArray<NSArray *> *rows = @[ @[
		@9007199254740991LL, @9007199254740992LL,
		@-9007199254740991LL, @-9007199254740992LL,
	] ];
	MADQueryResult *result = MADCTestResult(columns, rows);
	NSDictionary *object = [MADCLIRowWriter JSONObjectForResult: result];
	NSArray *values = object[@"rows"][0];
	MADCTestExpect([values[0] isKindOfClass: [NSNumber class]] &&
		[values[0] longLongValue] == 9007199254740991LL,
		@"the largest contiguous safe integer is a JSON number");
	MADCTestEqualStrings(values[1], @"9007199254740992", @"+2^53 is a canonical string");
	MADCTestExpect([values[2] isKindOfClass: [NSNumber class]] &&
		[values[2] longLongValue] == -9007199254740991LL,
		@"the negative largest contiguous safe integer is a JSON number");
	MADCTestEqualStrings(values[3], @"-9007199254740992", @"-2^53 is a canonical string");
	NSString *json = MADCTestOutput(result, ^(MADCLIRowOptions *options) {
		options.format = MADCLIRowFormatJSON;
	});
	MADCTestExpect([json rangeOfString: @"9007199254740991"].location != NSNotFound &&
		[json rangeOfString: @"\"9007199254740992\""].location != NSNotFound &&
		[json rangeOfString: @"-9007199254740991"].location != NSNotFound &&
		[json rangeOfString: @"\"-9007199254740992\""].location != NSNotFound,
		[NSString stringWithFormat: @"serialized JSON preserves the safe boundary types: %@", json]);
}

static void MADCTestMachineJSONOverride(void) {
	NSArray<MADQueryColumn *> *columns = @[ MADCTestColumn(@"n", MADQueryValueKindInteger) ];
	NSMutableArray<NSArray *> *rows = [NSMutableArray arrayWithCapacity: 26];
	for (NSUInteger value = 1; value <= 26; value++) {
		[rows addObject: @[ @(value) ]];
	}
	NSString *out = MADCTestOutput(MADCTestResult(columns, rows), ^(MADCLIRowOptions *options) {
		options.machineJSON = YES;
		options.displayLimit = 1;
	});
	NSDictionary *object = MADCTestJSON(out);
	MADCTestEqualUnsigned([object[@"rows"] count], 26,
						  @"machine JSON is a data format and ignores the display page");
}

static void MADCTestNDJSON(void) {
	NSArray<MADQueryColumn *> *columns = @[
		MADCTestColumn(@"a", MADQueryValueKindInteger),
		MADCTestColumn(@"b", MADQueryValueKindText),
	];
	MADQueryResult *result = MADCTestResult(columns, @[ @[ @1, @"x" ] ]);

	NSError *error = nil;
	NSString *out = MADCTestCapture(^NSError * _Nullable(FILE *file) {
		return [MADCLIRowWriter writeNDJSONForResult: result toFile: file];
	}, &error);
	MADCTestExpect(error == nil, @"NDJSON write succeeds");

	NSArray<NSString *> *lines = [out componentsSeparatedByString: @"\n"];
	MADCTestEqualUnsigned(lines.count, 4, @"schema, row, end and the trailing empty");

	NSDictionary *schema = MADCTestJSON(lines[0]);
	MADCTestEqualStrings(schema[@"type"], @"schema", @"NDJSON schema type");
	MADCTestEqualUnsigned([schema[@"columns"] count], 2, @"NDJSON schema columns");

	NSDictionary *row = MADCTestJSON(lines[1]);
	MADCTestEqualStrings(row[@"type"], @"row", @"NDJSON row type");
	MADCTestEqualObjects(row[@"values"][0], @1, @"NDJSON row value");

	NSDictionary *end = MADCTestJSON(lines[2]);
	MADCTestEqualStrings(end[@"type"], @"end", @"NDJSON end type");
	MADCTestExpect([end[@"ok"] boolValue], @"NDJSON end ok");
	MADCTestEqualUnsigned([end[@"returned"] unsignedIntegerValue], 1, @"NDJSON end returned");
	MADCTestEqualUnsigned([end[@"rowCount"] unsignedIntegerValue], 1, @"NDJSON end rowCount");
	MADCTestExpect(![end[@"truncated"] boolValue], @"NDJSON end truncated");

	NSString *selected = MADCTestOutput(result, ^(MADCLIRowOptions *options) {
		options.format = MADCLIRowFormatNDJSON;
		options.selectedColumnKeys = @[ @"b" ];
	});
	NSArray<NSString *> *selectedLines = [selected componentsSeparatedByString: @"\n"];
	NSDictionary *selectedSchema = MADCTestJSON(selectedLines[0]);
	MADCTestEqualUnsigned([selectedSchema[@"columns"] count], 1,
						  @"NDJSON applies the column projection");
	NSDictionary *selectedRow = MADCTestJSON(selectedLines[1]);
	MADCTestEqualObjects(selectedRow[@"values"][0], @"x",
						 @"NDJSON row has the projected column");

	// A write failure is reported even when the terminal error record cannot
	// reach the same broken stream.  /dev/null opened for reading accepts the
	// FILE but rejects every write at the descriptor.
	FILE *broken = fopen("/dev/null", "r");
	MADCTestExpect(broken != NULL, @"open /dev/null for reading");
	if (broken != NULL) {
		NSError *writeError = [MADCLIRowWriter writeNDJSONForResult: result toFile: broken];
		MADCTestExpect(writeError != nil, @"a failed NDJSON write returns an error");
		MADCTestEqualStrings(writeError.domain, MADCLIOutputErrorDomain,
							 @"NDJSON write error domain");
		MADCTestEqualUnsigned(writeError.code, MADCLIOutputErrorWrite,
							  @"NDJSON write error code");
		fclose(broken);
	}
}

static void MADCTestColumnSelection(void) {
	NSArray<MADQueryColumn *> *columns = @[
		MADCTestColumn(@"a", MADQueryValueKindInteger),
		MADCTestColumn(@"b", MADQueryValueKindInteger),
	];
	MADQueryResult *result = MADCTestResult(columns, @[ @[ @1, @2 ] ]);

	NSString *table = MADCTestOutput(result, ^(MADCLIRowOptions *options) {
		options.selectedColumnKeys = @[ @"b", @"a" ];
	});
	MADCTestEqualStrings(table, @"b  a\n-  -\n2  1\n1 row\n",
						 @"--columns controls table order");

	NSString *csv = MADCTestOutput(result, ^(MADCLIRowOptions *options) {
		options.format = MADCLIRowFormatCSV;
		options.selectedColumnKeys = @[ @"b", @"a" ];
	});
	MADCTestEqualStrings(csv, @"b,a\r\n2,1\r\n", @"--columns controls CSV order");

	NSError *error = nil;
	NSString *out = MADCTestCapture(^NSError * _Nullable(FILE *file) {
		MADCLIRowOptions *options = [[MADCLIRowOptions alloc] init];
		options.selectedColumnKeys = @[ @"missing" ];
		return [MADCLIRowWriter writeResult: result options: options toFile: file];
	}, &error);
	MADCTestExpect(error != nil, @"an unknown column fails");
	MADCTestEqualStrings(error.domain, MADCLIOutputErrorDomain, @"unknown column error domain");
	MADCTestEqualUnsigned(error.code, MADCLIOutputErrorUnknownColumn, @"unknown column error code");
	MADCTestEqualStrings(error.userInfo[MADCLIOutputColumnKeyErrorKey], @"missing",
						 @"unknown column error names the key");
	MADCTestEqualStrings(out, @"", @"an unknown column writes nothing");
}

static void MADCTestWidthOverflow(void) {
	NSArray<MADQueryColumn *> *columns = @[
		MADCTestColumn(@"a", MADQueryValueKindText),
		MADCTestColumn(@"b", MADQueryValueKindText),
		MADCTestColumn(@"c", MADQueryValueKindText),
	];
	NSString *twenty = @"aaaaaaaaaaaaaaaaaaaa";
	NSString *other = @"bbbbbbbbbbbbbbbbbbbb";
	NSString *third = @"cccccccccccccccccccc";
	MADQueryResult *result = MADCTestResult(columns, @[ @[ twenty, other, third ] ]);

	NSString *out = MADCTestOutput(result, ^(MADCLIRowOptions *options) {
		options.width = 30;
	});
	NSArray<NSString *> *lines = [out componentsSeparatedByString: @"\n"];
	MADCTestEqualStrings(lines[3],
						 @"… 2 more columns omitted; use --columns or --vertical to see them.",
						 @"the omitted-column hint names the count and the options");
	MADCTestEqualStrings(lines[4], @"1 row", @"the row summary is the final line");
}

static void MADCTestDataFormatsIgnorePage(void) {
	NSArray<MADQueryColumn *> *columns = @[ MADCTestColumn(@"v", MADQueryValueKindInteger) ];
	NSArray<NSArray *> *rows = @[ @[@1], @[@2], @[@3] ];
	MADQueryResult *result = MADCTestResult(columns, rows);

	NSString *csv = MADCTestOutput(result, ^(MADCLIRowOptions *options) {
		options.format = MADCLIRowFormatCSV;
		options.offset = 1;
		options.displayLimit = 1;
	});
	MADCTestEqualStrings(csv, @"v\r\n1\r\n2\r\n3\r\n",
						 @"CSV contains every row regardless of offset and limit");

	NSString *json = MADCTestOutput(result, ^(MADCLIRowOptions *options) {
		options.format = MADCLIRowFormatJSON;
		options.offset = 1;
		options.displayLimit = 1;
	});
	NSDictionary *object = MADCTestJSON(json);
	MADCTestEqualUnsigned([object[@"rows"] count], 3,
						  @"JSON contains every row regardless of offset and limit");
	MADCTestEqualUnsigned([object[@"returned"] unsignedIntegerValue], 3,
						  @"JSON returned counts the whole result");

	NSString *ndjson = MADCTestOutput(result, ^(MADCLIRowOptions *options) {
		options.format = MADCLIRowFormatNDJSON;
		options.offset = 1;
		options.displayLimit = 1;
	});
	NSArray<NSString *> *lines = [ndjson componentsSeparatedByString: @"\n"];
	NSUInteger rowRecords = 0;
	for (NSString *line in lines) {
		if (line.length == 0) continue;
		id record = MADCTestJSON(line);
		if ([record isKindOfClass: [NSDictionary class]] &&
			[record[@"type"] isEqual: @"row"]) {
			rowRecords++;
		}
	}
	MADCTestEqualUnsigned(rowRecords, 3,
						  @"NDJSON contains every row regardless of offset and limit");
}

static void MADCTestColor(void) {
	NSArray<MADQueryColumn *> *columns = @[ MADCTestColumn(@"v", MADQueryValueKindText) ];
	MADQueryResult *result = MADCTestResult(columns, @[ @[ [NSNull null] ] ]);

	NSString *color = MADCTestOutput(result, ^(MADCLIRowOptions *options) {
		options.color = YES;
	});
	MADCTestContains(color, @"\x1b[33mNULL\x1b[0m", @"color touches the NULL marker");
	MADCTestContains(color, @"\x1b[2m", @"color touches the header rule");

	NSString *text = MADCTestOutput(result, ^(MADCLIRowOptions *options) {
		options.color = YES;
		options.format = MADCLIRowFormatText;
	});
	MADCTestDoesNotContain(text, @"\x1b", @"text format never emits ANSI color");

	NSString *plain = MADCTestOutput(result, nil);
	MADCTestDoesNotContain(plain, @"\x1b", @"color is off by default");
}

static void MADCTestStreamingWriters(void) {
	NSArray<MADQueryColumn *> *columns = @[
		MADCTestColumn(@"id", MADQueryValueKindInteger),
		MADCTestColumn(@"name", MADQueryValueKindText),
		MADCTestColumn(@"amount", MADQueryValueKindNumber),
	];
	NSArray<NSArray *> *rows = @[
		@[ @1, @"a,b", @"12.3400" ],
		@[ @2, @"He said \"hi\"\nnext", @"0.50" ],
		@[ @3, [NSNull null], @"" ],
	];
	MADQueryResult *result = MADCTestResult(columns, rows);

	// CSV: the streaming writer's bytes equal the materialized writer's.
	NSString *csvMaterialized = MADCTestOutput(result, ^(MADCLIRowOptions *options) {
		options.format = MADCLIRowFormatCSV;
	});
	NSError *error = nil;
	__block NSUInteger csvIndex = 0;
	NSString *csvStreamed = MADCTestCapture(^NSError * _Nullable(FILE *file) {
		return [MADCLIRowWriter writeCSVForColumns: columns nextRow:^NSArray * _Nullable(NSError * _Nullable __autoreleasing *rowError) {
			(void)rowError;
			if (csvIndex >= rows.count) return nil;
			return rows[csvIndex++];
		} toFile: file];
	}, &error);
	MADCTestExpect(error == nil, [NSString stringWithFormat: @"streamed CSV failed: %@", error]);
	MADCTestEqualStrings(csvStreamed, csvMaterialized, @"streamed CSV equals the materialized bytes");

	// NDJSON: the streaming writer's lines equal the materialized lines.
	NSString *ndjsonMaterialized = MADCTestOutput(result, ^(MADCLIRowOptions *options) {
		options.format = MADCLIRowFormatNDJSON;
	});
	__block NSUInteger ndjsonIndex = 0;
	NSString *ndjsonStreamed = MADCTestCapture(^NSError * _Nullable(FILE *file) {
		return [MADCLIRowWriter writeNDJSONForColumns: columns
											 rowCount: rows.count
											truncated: NO
											  nextRow:^NSArray * _Nullable(NSError * _Nullable __autoreleasing *rowError) {
			(void)rowError;
			if (ndjsonIndex >= rows.count) return nil;
			return rows[ndjsonIndex++];
		} toFile: file];
	}, &error);
	MADCTestExpect(error == nil, [NSString stringWithFormat: @"streamed NDJSON failed: %@", error]);
	MADCTestEqualStrings(ndjsonStreamed, ndjsonMaterialized, @"streamed NDJSON equals the materialized bytes");

	// JSON: the shell-streamed object carries the same JSON values as the materialized object.
	NSArray<MADQueryColumn *> *selected = @[ columns[2], columns[0] ];
	MADQueryResult *selectedResult = MADCTestResult(selected, @[ @[ @"12.3400", @1 ], @[ @"0.50", @2 ], @[ @"", @3 ] ]);
	NSString *jsonMaterialized = MADCTestOutput(selectedResult, ^(MADCLIRowOptions *options) {
		options.format = MADCLIRowFormatJSON;
	});
	NSString *marker = @"__MAD_TEST_ROWS__";
	NSDictionary *shell = [MADCLIRowWriter JSONShellObjectForColumns: selected
															 rowCount: rows.count
															 returned: rows.count
															truncated: NO
														   rowsMarker: marker];
	__block NSUInteger jsonIndex = 0;
	NSString *jsonStreamed = MADCTestCapture(^NSError * _Nullable(FILE *file) {
		return [MADCLIRowWriter writeJSONForColumns: selected
										 shellObject: shell
										  rowsMarker: marker
											 nextRow:^NSArray * _Nullable(NSError * _Nullable __autoreleasing *rowError) {
			(void)rowError;
			if (jsonIndex >= rows.count) return nil;
			NSArray *row = rows[jsonIndex++];
			return @[ row[2], row[0] ];
		} toFile: file];
	}, &error);
	MADCTestExpect(error == nil, [NSString stringWithFormat: @"streamed JSON failed: %@", error]);
	id streamedObject = MADCTestJSON(jsonStreamed);
	id materializedObject = MADCTestJSON(jsonMaterialized);
	MADCTestEqualObjects(streamedObject, materializedObject, @"streamed JSON equals the materialized object");

	// A read failure from the row provider is propagated and stops the stream.
	NSError *providerError = [NSError errorWithDomain: @"MADTest" code: 42 userInfo: nil];
	__block BOOL failedOnce = NO;
	NSError *streamError = nil;
	NSString *partial = MADCTestCapture(^NSError * _Nullable(FILE *file) {
		__block NSUInteger index = 0;
		return [MADCLIRowWriter writeCSVForColumns: columns nextRow:^NSArray * _Nullable(NSError * _Nullable __autoreleasing *rowError) {
			if (index == 0) {
				index++;
				return rows[0];
			}
			if (rowError != NULL) *rowError = providerError;
			failedOnce = YES;
			return nil;
		} toFile: file];
	}, &streamError);
	MADCTestExpect(streamError == providerError, @"a provider read error propagates from the CSV stream");
	MADCTestExpect(failedOnce, @"the provider was asked for the failing row");
	MADCTestExpect(partial.length < csvMaterialized.length, @"the failed stream did not emit the rest of the result");
}

static NSUInteger MADCTestStdoutSpoolCount(void) {
	NSArray<NSString *> *names = [[NSFileManager defaultManager]
		contentsOfDirectoryAtPath: NSTemporaryDirectory() error: NULL];
	NSUInteger count = 0;
	for (NSString *name in names) {
		if ([name hasPrefix: @"mad-cli-stdout-"] && [name hasSuffix: @".spool"]) {
			count++;
		}
	}
	return count;
}

static void MADCTestStdoutSpool(void) {
	NSUInteger before = MADCTestStdoutSpoolCount();

	char *buffer = NULL;
	size_t size = 0;
	FILE *output = open_memstream(&buffer, &size);
	MADCTestExpect(output != NULL, @"could open the stdout test stream");
	if (output == NULL) return;
	NSError *error = MADCLIWriteContentAtomicallyToStdout(output,
		^NSError * _Nullable(FILE *file) {
			fputs("héllo\n", file);
			return nil;
		});
	fclose(output);
	MADCTestExpect(error == nil, @"atomic stdout write succeeds");
	MADCTestExpect(buffer != NULL && size == strlen("héllo\n") &&
		memcmp(buffer, "héllo\n", size) == 0, @"atomic stdout writes exact bytes");
	free(buffer);
	MADCTestEqualUnsigned(MADCTestStdoutSpoolCount(), before,
		@"successful stdout write removes its owned spool");

	NSError *failure = [NSError errorWithDomain: @"MADTest" code: 7 userInfo: nil];
	buffer = NULL;
	size = 0;
	output = open_memstream(&buffer, &size);
	MADCTestExpect(output != NULL, @"could open the stdout test stream");
	if (output == NULL) return;
	error = MADCLIWriteContentAtomicallyToStdout(output,
		^NSError * _Nullable(FILE *file) {
			fputs("partial", file);
			return failure;
		});
	fclose(output);
	MADCTestExpect(error == failure, @"a writer failure propagates from stdout staging");
	MADCTestExpect(size == 0, @"a writer failure emits nothing to stdout");
	free(buffer);
	MADCTestEqualUnsigned(MADCTestStdoutSpoolCount(), before,
		@"failed stdout write removes its owned spool");

	BOOL caught = NO;
	buffer = NULL;
	size = 0;
	output = open_memstream(&buffer, &size);
	MADCTestExpect(output != NULL, @"could open the stdout test stream");
	if (output == NULL) return;
	@try {
		(void)MADCLIWriteContentAtomicallyToStdout(output,
			^NSError * _Nullable(FILE *file) {
				fputs("partial", file);
				[NSException raise: @"MADTest" format: @"writer raised"];
				return nil;
			});
	} @catch (NSException *exception) {
		caught = [exception.name isEqualToString: @"MADTest"];
	}
	fclose(output);
	MADCTestExpect(caught, @"a writer exception propagates from stdout staging");
	MADCTestExpect(size == 0, @"a writer exception emits nothing to stdout");
	free(buffer);
	MADCTestEqualUnsigned(MADCTestStdoutSpoolCount(), before,
		@"raised stdout write removes its owned spool");
}

@interface MADCTestFailingRowSource : NSObject <MADQueryResultRowSource>
@end

@implementation MADCTestFailingRowSource

- (NSUInteger)rowCount { return 2; }

- (nullable NSArray *)rowAtIndex:(NSUInteger)index {
	if (index == 0) return @[@1];
	return nil;
}

- (nullable NSError *)rowReadError {
	return [NSError errorWithDomain: @"MADTest" code: 9
						   userInfo: @{ NSLocalizedDescriptionKey: @"row storage failed" }];
}

@end

static void MADCTestRowReadErrorPropagation(void) {
	MADQueryColumn *column = [[MADQueryColumn alloc] initWithKey: @"id" name: @"id" kind: MADQueryValueKindInteger];
	MADQueryResult *result = [[MADQueryResult alloc] initWithColumns: @[column]
															 rowCount: 2
															rowSource: [[MADCTestFailingRowSource alloc] init]
															truncated: NO];
	MADCTestExpect([result rowAtIndex: 0] != nil, @"the first lazy row reads");
	MADCTestExpect([result rowAtIndex: 1] == nil, @"the failing lazy row reports nil");
	MADCTestExpect([result rowReadError] != nil, @"the lazy row records its read error");
	MADCTestContains([result rowReadError].localizedDescription, @"row storage failed",
					 @"the row read error preserves its detail");

	char *buffer = NULL;
	size_t size = 0;
	FILE *output = open_memstream(&buffer, &size);
	MADCTestExpect(output != NULL, @"could open the table output stream");
	if (output == NULL) return;
	NSError *tableError = [MADCLITableWriter writeResult: result options: nil toFile: output];
	fclose(output);
	MADCTestExpect(tableError != nil, @"the table writer fails on a lazy row read error");
	MADCTestContains(tableError.localizedDescription ?: @"", @"row storage failed",
					 @"the table writer propagates the row read error");
	MADCTestExpect(size == 0, @"a failed table page writes no NULL-filled rows");
	free(buffer);

	MADQueryResult *materializing = [[MADQueryResult alloc] initWithColumns: @[column]
																   rowCount: 2
																  rowSource: [[MADCTestFailingRowSource alloc] init]
																  truncated: NO];
	BOOL threw = NO;
	@try {
		(void)materializing.rows;
	} @catch (NSException *exception) {
		threw = [exception.reason containsString: @"row storage failed"];
	}
	MADCTestExpect(threw, @"materializing rows raises with the read error detail");
}

int main(void) {
	@autoreleasepool {
		MADCLISetStdoutSpoolURLProvider(^NSURL * _Nullable(NSString *identifier) {
			NSString *directory = NSTemporaryDirectory();
			if (directory.length == 0) return nil;
			NSString *name = [NSString stringWithFormat: @"mad-cli-stdout-%@.spool", identifier];
			return [NSURL fileURLWithPath: [directory stringByAppendingPathComponent: name] isDirectory: NO];
		});
		MADCTestFormatTokens();
		MADCTestDisplayWidths();
		MADCTestHeaderAndAlignment();
		MADCTestCJKColumns();
		MADCTestTruncation();
		MADCTestNullEmptyZeroFalse();
		MADCTestControlEscaping();
		MADCTestDefaultLimit();
		MADCTestExplicitLimits();
		MADCTestEmptyResult();
		MADCTestVertical();
		MADCTestCSV();
		MADCTestJSONTypes();
		MADCTestJSONIntegerSafeBoundary();
		MADCTestMachineJSONOverride();
		MADCTestNDJSON();
		MADCTestColumnSelection();
		MADCTestWidthOverflow();
		MADCTestDataFormatsIgnorePage();
		MADCTestColor();
		MADCTestStreamingWriters();
		MADCTestStdoutSpool();
		MADCTestRowReadErrorPropagation();
	}

	if (MADCTestFailureCount > 0) {
		fprintf(stderr, "%lu failure(s)\n", (unsigned long)MADCTestFailureCount);
		return 1;
	}
	printf("output writer tests passed\n");
	return 0;
}
