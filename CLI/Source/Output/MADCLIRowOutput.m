//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIRowOutput.m
//  MAD Designer
//
//  The dispatch to table, CSV, JSON and NDJSON, and the machine JSON shape
//  shared by JSON, NDJSON and the row writer's `--json` presentation.
//

#import "MADCLIRowOutput.h"
#import "MADCLITableWriter.h"

#include <errno.h>
#include <string.h>

NSString * const MADCLIOutputErrorDomain = @"com.everydayapps.mad.cli.output";
NSString * const MADCLIOutputColumnKeyErrorKey = @"MADCLIOutputColumnKey";

static NSError *MADCLIOutputSerializationError(NSString *description) {
	NSDictionary *userInfo = @{ NSLocalizedDescriptionKey: description };
	return [NSError errorWithDomain: MADCLIOutputErrorDomain
							   code: MADCLIOutputErrorSerialization
						   userInfo: userInfo];
}

static NSError *MADCLIOutputWriteError(int errorNumber) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = @"Could not write the result.";
	if (errorNumber != 0) {
		NSString *reason = [NSString stringWithUTF8String: strerror(errorNumber)]
			?: [NSString stringWithFormat: @"write failed with error %d", errorNumber];
		userInfo[NSLocalizedFailureReasonErrorKey] = reason;
		userInfo[NSUnderlyingErrorKey] = [NSError errorWithDomain: NSPOSIXErrorDomain
															code: errorNumber
														userInfo: @{ NSLocalizedDescriptionKey: reason }];
	}
	return [NSError errorWithDomain: MADCLIOutputErrorDomain
							   code: MADCLIOutputErrorWrite
						   userInfo: userInfo];
}

static NSError *MADCLIOutputUnknownColumnError(NSString *key) {
	NSDictionary *userInfo = @{
		NSLocalizedDescriptionKey: [NSString stringWithFormat: @"No column named \"%@\".", key],
		MADCLIOutputColumnKeyErrorKey: key,
	};
	return [NSError errorWithDomain: MADCLIOutputErrorDomain
							   code: MADCLIOutputErrorUnknownColumn
						   userInfo: userInfo];
}

/// The index of every column's value within a row.
static NSArray<NSNumber *> *MADCLIIndexesForColumns(MADQueryResult *result,
													NSArray<MADQueryColumn *> *columns) {
	NSMutableArray<NSNumber *> *indexes = [NSMutableArray arrayWithCapacity: columns.count];
	for (MADQueryColumn *column in columns) {
		NSUInteger index = [result indexOfColumnWithKey: column.key];
		if (index == NSNotFound) index = 0;
		[indexes addObject: @(index)];
	}
	return indexes;
}

static NSString *MADCLIBase64String(NSData *data) {
	return [data base64EncodedStringWithOptions: 0] ?: @"";
}

/// Instants are strings in the result contract; this is the fallback when a
/// caller hands the writer an NSDate.  Locale-invariant and RFC 3339-shaped.
static NSString *MADCLIISO8601String(NSDate *date) {
	static NSDateFormatter *formatter = nil;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		formatter = [[NSDateFormatter alloc] init];
		formatter.locale = [NSLocale localeWithLocaleIdentifier: @"en_US_POSIX"];
		formatter.timeZone = [NSTimeZone timeZoneWithAbbreviation: @"UTC"];
		formatter.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss.SSS'Z'";
	});
	return [formatter stringFromDate: date] ?: @"";
}

/// The machine string for CSV: no locale formatting, exact decimal strings
/// unchanged, binary as base64, boolean as true/false, NULL as nil.
static NSString * _Nullable MADCLIMachineStringForValue(id value, MADQueryValueKind kind) {
	if (value == nil || [value isKindOfClass: [NSNull class]]) return nil;
	if ([value isKindOfClass: [NSString class]]) return value;
	if ([value isKindOfClass: [NSData class]]) return MADCLIBase64String(value);
	if ([value isKindOfClass: [NSNumber class]]) {
		if (kind == MADQueryValueKindBoolean) {
			return [(NSNumber *)value boolValue] ? @"true" : @"false";
		}
		return [(NSNumber *)value stringValue];
	}
	if ([value isKindOfClass: [NSDate class]]) return MADCLIISO8601String(value);
	return [value description];
}

static NSDictionary *MADCLIColumnJSONObject(MADQueryColumn *column) {
	return @{
		@"key": column.key,
		@"name": column.name,
		@"type": column.typeName,
		@"encoding": column.encoding,
	};
}

/// One cell in its machine JSON encoding: NSData becomes base64, an NSDate a
/// string, and everything else is what MADQueryColumn calls the canonical
/// value (exact decimals and unsafe integers are already strings).
static id MADCLIJSONValueForValue(id value, MADQueryColumn *column) {
	id machine = [column machineValueForValue: value];
	if (machine == nil) return [NSNull null];
	if ([machine isKindOfClass: [NSData class]]) return MADCLIBase64String(machine);
	if ([machine isKindOfClass: [NSDate class]]) return MADCLIISO8601String(machine);
	if ([machine isKindOfClass: [NSNull class]] ||
		[machine isKindOfClass: [NSString class]] ||
		[machine isKindOfClass: [NSNumber class]]) {
		return machine;
	}
	return [machine description];
}

static NSDictionary *MADCLIJSONObjectForResultColumns(MADQueryResult *result,
													  NSArray<MADQueryColumn *> *columns) {
	NSMutableArray<NSDictionary *> *columnObjects = [NSMutableArray arrayWithCapacity: columns.count];
	for (MADQueryColumn *column in columns) {
		[columnObjects addObject: MADCLIColumnJSONObject(column)];
	}

	NSArray<NSNumber *> *indexes = MADCLIIndexesForColumns(result, columns);
	NSMutableArray<NSArray *> *rowObjects = [NSMutableArray arrayWithCapacity: result.rows.count];
	for (NSArray *row in result.rows) {
		NSMutableArray *values = [NSMutableArray arrayWithCapacity: indexes.count];
		for (NSUInteger column = 0; column < indexes.count; column++) {
			NSUInteger index = indexes[column].unsignedIntegerValue;
			id value = index < row.count ? row[index] : [NSNull null];
			[values addObject: MADCLIJSONValueForValue(value, columns[column])];
		}
		[rowObjects addObject: values];
	}

	return @{
		@"columns": columnObjects,
		@"rows": rowObjects,
		@"rowCount": @(result.rowCount),
		@"returned": @(result.returned),
		@"truncated": @(result.truncated),
	};
}

static NSData *MADCLICompactJSON(NSData *encoded) {
	if (encoded == nil) return nil;
	NSMutableData *data = [NSMutableData dataWithCapacity: encoded.length];
	const uint8_t *bytes = encoded.bytes;
	BOOL inString = NO, escaped = NO;
	for (NSUInteger i = 0; i < encoded.length; i++) {
		uint8_t byte = bytes[i];
		if (inString) {
			[data appendBytes: &byte length: 1];
			if (escaped) { escaped = NO; continue; }
			if (byte == '\\') { escaped = YES; continue; }
			if (byte == '"') inString = NO;
			continue;
		}
		if (byte == '"') { inString = YES; [data appendBytes: &byte length: 1]; continue; }
		if (byte == ' ' || byte == '\t' || byte == '\r' || byte == '\n') continue;
		[data appendBytes: &byte length: 1];
	}
	return data;
}

static NSError * _Nullable MADCLISerializedJSONData(id object, NSData * _Nonnull * _Nonnull data) {
	NSError *error = nil;
	NSData *json = [NSJSONSerialization dataWithJSONObject: object options: 0 error: &error];
	if (json == nil) {
		NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
		userInfo[NSLocalizedDescriptionKey] = @"The result could not be encoded as JSON.";
		if (error != nil) userInfo[NSUnderlyingErrorKey] = error;
		return [NSError errorWithDomain: MADCLIOutputErrorDomain
								   code: MADCLIOutputErrorSerialization
							   userInfo: userInfo];
	}
	*data = MADCLICompactJSON(json);
	return nil;
}

static NSError * _Nullable MADCLIWriteData(NSData *data, FILE *file) {
	if (data.length > 0) {
		size_t written = fwrite(data.bytes, 1, (size_t)data.length, file);
		if (written != (size_t)data.length) return MADCLIOutputWriteError(errno);
	}
	if (fflush(file) != 0) return MADCLIOutputWriteError(errno);
	return nil;
}

NSError * _Nullable MADCLIWriteStringToFile(NSString *string, FILE *file) {
	NSData *data = [string dataUsingEncoding: NSUTF8StringEncoding];
	if (data == nil) {
		return MADCLIOutputSerializationError(@"The output could not be encoded as UTF-8.");
	}
	return MADCLIWriteData(data, file);
}

/// One JSON object and one LF, compact and UTF-8.
static NSError * _Nullable MADCLIWriteJSONObjectLine(id object, FILE *file) {
	NSData *data = nil;
	NSError *error = MADCLISerializedJSONData(object, &data);
	if (error != nil) return error;

	NSMutableData *line = [NSMutableData dataWithData: data];
	[line appendBytes: "\n" length: 1];
	return MADCLIWriteData(line, file);
}

/// RFC 4180: a field is quoted when it holds a quote, a comma, a carriage
/// return or a line feed; an embedded quote is doubled.
static NSString *MADCLICSVField(NSString *value) {
	if ([value rangeOfString: @"\""].location == NSNotFound &&
		[value rangeOfString: @","].location == NSNotFound &&
		[value rangeOfString: @"\r"].location == NSNotFound &&
		[value rangeOfString: @"\n"].location == NSNotFound) {
		return value;
	}
	NSString *quoted = [value stringByReplacingOccurrencesOfString: @"\"" withString: @"\"\""];
	return [NSString stringWithFormat: @"\"%@\"", quoted];
}

@implementation MADCLIRowOptions

// The defaults are the zero values: table, the 25-row display page, width 120,
// no color, no envelope.  See the header for each property's meaning.

@end

@interface MADCLIRowWriter ()

+ (NSError * _Nullable)writeCSVForResult:(MADQueryResult *)result
								columns:(NSArray<MADQueryColumn *> *)columns
								 toFile:(FILE *)file;

+ (NSError * _Nullable)writeNDJSONForResult:(MADQueryResult *)result
								   columns:(NSArray<MADQueryColumn *> *)columns
									toFile:(FILE *)file;

@end

@implementation MADCLIRowWriter

+ (NSString *)formatNameForToken:(NSString *)token {
	NSString *normalized = [token lowercaseString];
	if ([normalized isEqualToString: @"table"]) return @"table";
	if ([normalized isEqualToString: @"text"]) return @"text";
	if ([normalized isEqualToString: @"csv"]) return @"csv";
	if ([normalized isEqualToString: @"json"]) return @"json";
	if ([normalized isEqualToString: @"ndjson"]) return @"ndjson";
	return nil;
}

+ (NSError *)writeResult:(MADQueryResult *)result
				 options:(MADCLIRowOptions *)options
				  toFile:(FILE *)file {

	MADCLIRowOptions *effective = options ?: [[MADCLIRowOptions alloc] init];

	NSError *columnError = nil;
	NSArray<MADQueryColumn *> *columns =
		MADCLIColumnsForResult(result, effective.selectedColumnKeys, &columnError);
	if (columns == nil) return columnError;

	MADCLIRowFormat format = effective.format;
	if (effective.machineJSON &&
		(format == MADCLIRowFormatTable || format == MADCLIRowFormatText)) {
		format = MADCLIRowFormatJSON;
	}

	switch (format) {
		case MADCLIRowFormatTable:
		case MADCLIRowFormatText:
			return [MADCLITableWriter writeResult: result options: effective toFile: file];

		case MADCLIRowFormatCSV:
			return [self writeCSVForResult: result columns: columns toFile: file];

		case MADCLIRowFormatJSON: {
			NSDictionary *object = MADCLIJSONObjectForResultColumns(result, columns);
			id output = effective.includeEnvelope ? @{ @"ok": @YES, @"result": object } : object;
			return MADCLIWriteJSONObjectLine(output, file);
		}

		case MADCLIRowFormatNDJSON:
			return [self writeNDJSONForResult: result columns: columns toFile: file];
	}
	return nil;
}

+ (NSDictionary *)JSONObjectForResult:(MADQueryResult *)result {
	return MADCLIJSONObjectForResultColumns(result, result.columns);
}

+ (NSError *)writeNDJSONForResult:(MADQueryResult *)result toFile:(FILE *)file {
	return [self writeNDJSONForResult: result columns: result.columns toFile: file];
}

+ (NSError *)writeNDJSONForResult:(MADQueryResult *)result
						  columns:(NSArray<MADQueryColumn *> *)columns
						   toFile:(FILE *)file {

	NSMutableArray<NSDictionary *> *columnObjects =
		[NSMutableArray arrayWithCapacity: columns.count];
	for (MADQueryColumn *column in columns) {
		[columnObjects addObject: MADCLIColumnJSONObject(column)];
	}

	NSArray<NSNumber *> *indexes = MADCLIIndexesForColumns(result, columns);
	NSError *error = MADCLIWriteJSONObjectLine(@{
		@"type": @"schema",
		@"columns": columnObjects,
	}, file);

	NSUInteger written = 0;
	if (error == nil) {
		for (NSArray *row in result.rows) {
			NSMutableArray *values = [NSMutableArray arrayWithCapacity: indexes.count];
			for (NSUInteger column = 0; column < indexes.count; column++) {
				NSUInteger index = indexes[column].unsignedIntegerValue;
				id value = index < row.count ? row[index] : [NSNull null];
				[values addObject: MADCLIJSONValueForValue(value, columns[column])];
			}
			error = MADCLIWriteJSONObjectLine(@{ @"type": @"row", @"values": values }, file);
			if (error != nil) break;
			written++;
		}
	}

	if (error == nil) {
		error = MADCLIWriteJSONObjectLine(@{
			@"type": @"end",
			@"ok": @YES,
			@"returned": @(written),
			@"rowCount": @(result.rowCount),
			@"truncated": @(result.truncated),
		}, file);
		if (error == nil) return nil;
	}

	// The stream may be gone, but a consumer watching NDJSON should see why the
	// end record never came.  The write error remains the returned failure.
	clearerr(file);
	(void)MADCLIWriteJSONObjectLine(@{
		@"type": @"error",
		@"ok": @NO,
		@"code": @"E_OUTPUT",
		@"message": error.localizedDescription ?: @"The result could not be written.",
		@"returned": @(written),
		@"rowCount": @(result.rowCount),
		@"truncated": @(result.truncated),
	}, file);
	return error;
}

+ (NSError *)writeCSVForResult:(MADQueryResult *)result
					   columns:(NSArray<MADQueryColumn *> *)columns
						toFile:(FILE *)file {

	NSArray<NSNumber *> *indexes = MADCLIIndexesForColumns(result, columns);
	NSMutableString *out = [NSMutableString string];

	for (NSUInteger column = 0; column < columns.count; column++) {
		if (column > 0) [out appendString: @","];
		[out appendString: MADCLICSVField(columns[column].key)];
	}
	[out appendString: @"\r\n"];

	for (NSArray *row in result.rows) {
		for (NSUInteger column = 0; column < columns.count; column++) {
			if (column > 0) [out appendString: @","];
			NSUInteger index = indexes[column].unsignedIntegerValue;
			id value = index < row.count ? row[index] : [NSNull null];
			NSString *machine = MADCLIMachineStringForValue(value, columns[column].kind);
			[out appendString: MADCLICSVField(machine ?: @"")];
		}
		[out appendString: @"\r\n"];
	}

	return MADCLIWriteStringToFile(out, file);
}

@end

NSArray<MADQueryColumn *> *MADCLIColumnsForResult(MADQueryResult *result,
												   NSArray<NSString *> *selectedColumnKeys,
												   NSError **error) {
	if (selectedColumnKeys.count == 0) return result.columns;

	NSMutableArray<MADQueryColumn *> *columns =
		[NSMutableArray arrayWithCapacity: selectedColumnKeys.count];
	for (NSString *key in selectedColumnKeys) {
		NSUInteger index = [result indexOfColumnWithKey: key];
		if (index == NSNotFound) {
			if (error != NULL) *error = MADCLIOutputUnknownColumnError(key);
			return nil;
		}
		[columns addObject: result.columns[index]];
	}
	return columns;
}
