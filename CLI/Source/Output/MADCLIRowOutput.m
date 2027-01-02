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

static NSString *MADCLICSVField(NSString *value);

static NSError * _Nullable MADCLIFlushStringBuffer(NSMutableString *buffer, FILE *file) {
	if (buffer.length == 0) return nil;
	@autoreleasepool {
		NSData *data = [buffer dataUsingEncoding: NSUTF8StringEncoding];
		if (data == nil) {
			return MADCLIOutputSerializationError(@"The output could not be encoded as UTF-8.");
		}
		NSError *error = MADCLIWriteData(data, file);
		if (error == nil) [buffer setString: @""];
		return error;
	}
}

static NSError * _Nullable MADCLIFlushDataBuffer(NSMutableData *buffer, FILE *file) {
	if (buffer.length == 0) return nil;
	NSError *error = MADCLIWriteData(buffer, file);
	if (error == nil) [buffer setLength: 0];
	return error;
}

static void MADCLIAppendCSVHeader(NSMutableString *out, NSArray<MADQueryColumn *> *columns) {
	for (NSUInteger column = 0; column < columns.count; column++) {
		if (column > 0) [out appendString: @","];
		[out appendString: MADCLICSVField(columns[column].key)];
	}
	[out appendString: @"\r\n"];
}

static void MADCLIAppendCSVRow(NSMutableString *out, NSArray *row, NSArray<MADQueryColumn *> *columns) {
	for (NSUInteger column = 0; column < columns.count; column++) {
		if (column > 0) [out appendString: @","];
		id value = column < row.count ? row[column] : [NSNull null];
		NSString *machine = MADCLIMachineStringForValue(value, columns[column].kind);
		[out appendString: MADCLICSVField(machine ?: @"")];
	}
	[out appendString: @"\r\n"];
}

static NSArray *MADCLIJSONRowValues(NSArray *row, NSArray<MADQueryColumn *> *columns) {
	NSMutableArray *values = [NSMutableArray arrayWithCapacity: columns.count];
	for (NSUInteger column = 0; column < columns.count; column++) {
		id value = column < row.count ? row[column] : [NSNull null];
		[values addObject: MADCLIJSONValueForValue(value, columns[column])];
	}
	return values;
}

static NSError * _Nullable MADCLIAppendJSONObjectLine(id object, NSMutableData *buffer) {
	NSData *data = nil;
	NSError *error = MADCLISerializedJSONData(object, &data);
	if (error != nil) return error;
	[buffer appendData: data];
	uint8_t newline = '\n';
	[buffer appendBytes: &newline length: 1];
	return nil;
}

static BOOL MADCLIFindData(NSData *haystack, NSData *needle, NSUInteger from, NSUInteger *locationOut) {
	NSUInteger haystackLength = haystack.length;
	NSUInteger needleLength = needle.length;
	if (needleLength == 0 || from > haystackLength || haystackLength - from < needleLength) return NO;
	const uint8_t *haystackBytes = haystack.bytes;
	const uint8_t *needleBytes = needle.bytes;
	for (NSUInteger index = from; index + needleLength <= haystackLength; index++) {
		if (memcmp(haystackBytes + index, needleBytes, needleLength) == 0) {
			if (locationOut != NULL) *locationOut = index;
			return YES;
		}
	}
	return NO;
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

static NSError *MADCLIOutputWriteFailure(NSString *description) {
	return [NSError errorWithDomain: MADCLIOutputErrorDomain
							   code: MADCLIOutputErrorWrite
						   userInfo: @{ NSLocalizedDescriptionKey: description }];
}

#if defined(_WIN32)
static wchar_t *MADCLICopyWideOutputPath(NSString *path) {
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
	return wide;
}
#endif

static MADCLIStdoutSpoolURLProvider MADCLIStdoutSpoolProvider = nil;

void MADCLISetStdoutSpoolURLProvider(MADCLIStdoutSpoolURLProvider provider) {
	MADCLIStdoutSpoolProvider = [provider copy];
}

static FILE *MADCLIOpenOwnedStdoutSpool(NSString **outPath) {
	MADCLIStdoutSpoolURLProvider provider = MADCLIStdoutSpoolProvider;
	if (provider == nil) return NULL;
	NSURL *spoolURL = provider(NSUUID.UUID.UUIDString.lowercaseString);
	if (spoolURL == nil || !spoolURL.isFileURL) return NULL;
	NSString *path = spoolURL.path;
	if (path.length == 0) return NULL;
	FILE *file = NULL;
#if defined(_WIN32)
	wchar_t *wide = MADCLICopyWideOutputPath(path);
	if (wide != NULL) {
		int fd = _wopen(wide, _O_CREAT | _O_EXCL | _O_RDWR | _O_BINARY | _O_TEMPORARY,
						_S_IREAD | _S_IWRITE);
		if (fd >= 0) {
			file = _fdopen(fd, "w+b");
			if (file == NULL) _close(fd);
		}
		free(wide);
	}
#else
	const char *filesystemPath = path.fileSystemRepresentation;
	if (filesystemPath == NULL) return NULL;
	int fd = open(filesystemPath, O_RDWR | O_CREAT | O_EXCL, 0600);
	if (fd < 0) return NULL;
	// The file is mode 0600 and unlinked immediately; the descriptor keeps the
	// data private and the OS reclaims it even if the process is killed.
	unlink(filesystemPath);
	file = fdopen(fd, "w+b");
	if (file == NULL) close(fd);
#endif
	if (file == NULL) return NULL;
	if (outPath != NULL) *outPath = path;
	return file;
}

static void MADCLIRemoveOwnedStdoutSpool(NSString *path) {
	if (path == nil) return;
#if defined(_WIN32)
	wchar_t *wide = MADCLICopyWideOutputPath(path);
	if (wide != NULL) {
		_wremove(wide);
		free(wide);
	}
#else
	remove(path.fileSystemRepresentation);
#endif
}

NSError * _Nullable MADCLIWriteContentAtomicallyToStdoutWithValidation(FILE *output,
		NSError * _Nullable (^contentWriter)(FILE *file),
		NSError * _Nullable (^ _Nullable validation)(void)) {
	if (output == NULL || contentWriter == nil) {
		return MADCLIOutputWriteFailure(@"The output could not be written.");
	}
	NSString *spoolPath = nil;
	FILE *spool = MADCLIOpenOwnedStdoutSpool(&spoolPath);
	if (spool == NULL) {
		return MADCLIOutputWriteFailure(@"The output could not be staged for writing.");
	}
	NSError *error = nil;
	@try {
		error = contentWriter(spool);
		if (error == nil && fflush(spool) != 0) {
			error = MADCLIOutputWriteFailure(@"The output could not be flushed.");
		}
		if (error == nil && fseek(spool, 0, SEEK_SET) != 0) {
			error = MADCLIOutputWriteFailure(@"The staged output could not be read.");
		}
		if (error == nil && validation != nil) {
			error = validation();
		}
		if (error == nil) {
			unsigned char buffer[65536];
			for (;;) {
				size_t readCount = fread(buffer, 1, sizeof(buffer), spool);
				if (readCount > 0 && fwrite(buffer, 1, readCount, output) != readCount) {
					error = MADCLIOutputWriteFailure(@"The output could not be written.");
					break;
				}
				if (readCount < sizeof(buffer)) {
					if (ferror(spool)) {
						error = MADCLIOutputWriteFailure(@"The staged output could not be read.");
					}
					break;
				}
			}
		}
		if (error == nil && fflush(output) != 0) {
			error = MADCLIOutputWriteFailure(@"The output could not be flushed.");
		}
	} @catch (NSException *exception) {
		(void)exception;
		fclose(spool);
		MADCLIRemoveOwnedStdoutSpool(spoolPath);
		@throw;
	}
	if (fclose(spool) != 0 && error == nil) {
		error = MADCLIOutputWriteFailure(@"The staged output could not be closed.");
	}
	MADCLIRemoveOwnedStdoutSpool(spoolPath);
	return error;
}

NSError * _Nullable MADCLIWriteContentAtomicallyToStdout(FILE *output,
		NSError * _Nullable (^contentWriter)(FILE *file)) {
	return MADCLIWriteContentAtomicallyToStdoutWithValidation(output, contentWriter, nil);
}

static MADCLIFileReplaceURLProvider MADCLIFileReplaceProvider = nil;

void MADCLISetFileReplaceURLProvider(MADCLIFileReplaceURLProvider provider) {
	MADCLIFileReplaceProvider = [provider copy];
}

BOOL MADCLIReplaceOutputFile(NSURL *stagedURL, NSURL *destinationURL, NSError **error) {
	if (stagedURL == nil || destinationURL == nil) {
		if (error) *error = MADCLIOutputWriteFailure(@"The output staging path is missing.");
		return NO;
	}
	MADCLIFileReplaceURLProvider provider = MADCLIFileReplaceProvider;
	if (provider != nil) return provider(stagedURL, destinationURL, error);
#if defined(_WIN32)
	wchar_t *staged = MADCLICopyWideOutputPath(stagedURL.path);
	wchar_t *destination = MADCLICopyWideOutputPath(destinationURL.path);
	BOOL replaced = staged != NULL && destination != NULL &&
		MoveFileExW(staged, destination, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
	DWORD code = replaced ? 0 : GetLastError();
	free(staged);
	free(destination);
	if (!replaced) {
		if (error) *error = MADCLIOutputWriteFailure([NSString stringWithFormat:
			@"The output could not replace '%@' (Windows error %lu).",
			destinationURL.path, (unsigned long)code]);
		return NO;
	}
	return YES;
#else
	if (rename(stagedURL.path.fileSystemRepresentation, destinationURL.path.fileSystemRepresentation) != 0) {
		if (error) *error = MADCLIOutputWriteFailure([NSString stringWithFormat:
			@"The output could not replace '%@': %s.",
			destinationURL.path, strerror(errno)]);
		return NO;
	}
	return YES;
#endif
}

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

+ (NSError *)writeCSVForColumns:(NSArray<MADQueryColumn *> *)columns
						nextRow:(MADCLINextRow)nextRow
						 toFile:(FILE *)file {

	NSMutableString *out = [[NSMutableString alloc] initWithCapacity: 262144];
	MADCLIAppendCSVHeader(out, columns);
	NSError *error = nil;
	BOOL done = NO;
	while (error == nil && !done) {
		@autoreleasepool {
			NSError *rowError = nil;
			NSArray *row = nextRow ? nextRow(&rowError) : nil;
			if (row == nil) {
				if (rowError != nil) error = rowError;
				done = YES;
			} else {
				MADCLIAppendCSVRow(out, row, columns);
			}
		}
		if (error == nil && out.length >= 262144) error = MADCLIFlushStringBuffer(out, file);
	}
	if (error == nil) error = MADCLIFlushStringBuffer(out, file);
	return error;
}

+ (NSError *)writeNDJSONForColumns:(NSArray<MADQueryColumn *> *)columns
						  rowCount:(NSUInteger)rowCount
						 truncated:(BOOL)truncated
						   nextRow:(MADCLINextRow)nextRow
							toFile:(FILE *)file {

	NSMutableArray<NSDictionary *> *columnObjects =
		[NSMutableArray arrayWithCapacity: columns.count];
	for (MADQueryColumn *column in columns) {
		[columnObjects addObject: MADCLIColumnJSONObject(column)];
	}
	NSMutableData *buffer = [[NSMutableData alloc] initWithCapacity: 262144];
	NSError *error = MADCLIAppendJSONObjectLine(@{
		@"type": @"schema",
		@"columns": columnObjects,
	}, buffer);
	NSUInteger written = 0;
	NSUInteger emitted = 0;
	BOOL done = NO;
	while (error == nil && !done) {
		@autoreleasepool {
			NSError *rowError = nil;
			NSArray *row = nextRow ? nextRow(&rowError) : nil;
			if (row == nil) {
				if (rowError != nil) error = rowError;
				done = YES;
			} else {
				NSArray *values = MADCLIJSONRowValues(row, columns);
				error = MADCLIAppendJSONObjectLine(@{ @"type": @"row", @"values": values }, buffer);
				if (error == nil) written++;
			}
		}
		if (error == nil && buffer.length >= 262144) {
			error = MADCLIFlushDataBuffer(buffer, file);
			if (error == nil) emitted = written;
		}
	}
	if (error == nil) {
		error = MADCLIAppendJSONObjectLine(@{
			@"type": @"end",
			@"ok": @YES,
			@"returned": @(written),
			@"rowCount": @(rowCount),
			@"truncated": @(truncated),
		}, buffer);
	}
	if (error == nil) {
		error = MADCLIFlushDataBuffer(buffer, file);
		if (error == nil) emitted = written;
	}
	if (error == nil) return nil;

	// Flush any rows that were buffered before the failure so the emitted row
	// count in the error record matches the rows the consumer actually received.
	NSError *flushError = MADCLIFlushDataBuffer(buffer, file);
	if (flushError == nil) emitted = written;
	else clearerr(file);
	clearerr(file);
	(void)MADCLIWriteJSONObjectLine(@{
		@"type": @"error",
		@"ok": @NO,
		@"code": @"E_OUTPUT",
		@"message": error.localizedDescription ?: @"The result could not be written.",
		@"returned": @(emitted),
		@"rowCount": @(rowCount),
		@"truncated": @(truncated),
	}, file);
	return error;
}

+ (NSDictionary *)JSONShellObjectForColumns:(NSArray<MADQueryColumn *> *)columns
								   rowCount:(NSUInteger)rowCount
								   returned:(NSUInteger)returned
								  truncated:(BOOL)truncated
								 rowsMarker:(NSString *)rowsMarker {

	NSMutableArray<NSDictionary *> *columnObjects =
		[NSMutableArray arrayWithCapacity: columns.count];
	for (MADQueryColumn *column in columns) {
		[columnObjects addObject: MADCLIColumnJSONObject(column)];
	}
	return @{
		@"columns": columnObjects,
		@"rows": rowsMarker,
		@"rowCount": @(rowCount),
		@"returned": @(returned),
		@"truncated": @(truncated),
	};
}

+ (NSError *)writeJSONForColumns:(NSArray<MADQueryColumn *> *)columns
					  shellObject:(NSDictionary *)shellObject
					   rowsMarker:(NSString *)rowsMarker
						  nextRow:(MADCLINextRow)nextRow
						   toFile:(FILE *)file {

	NSData *markerArray = nil;
	NSError *error = MADCLISerializedJSONData(@[rowsMarker], &markerArray);
	if (error != nil) return error;
	if (markerArray.length < 2) {
		return MADCLIOutputSerializationError(@"The result could not be encoded as JSON.");
	}
	NSData *marker = [markerArray subdataWithRange: NSMakeRange(1, markerArray.length - 2)];
	NSData *shellData = nil;
	error = MADCLISerializedJSONData(shellObject, &shellData);
	if (error != nil) return error;
	NSUInteger location = 0;
	if (!MADCLIFindData(shellData, marker, 0, &location) ||
		MADCLIFindData(shellData, marker, location + marker.length, NULL)) {
		return MADCLIOutputSerializationError(@"The result could not be encoded as JSON.");
	}
	NSData *prefix = [shellData subdataWithRange: NSMakeRange(0, location)];
	NSData *suffix = [shellData subdataWithRange:
		NSMakeRange(location + marker.length, shellData.length - location - marker.length)];

	NSMutableData *buffer = [[NSMutableData alloc] initWithCapacity: 262144];
	[buffer appendData: prefix];
	uint8_t open = '[';
	[buffer appendBytes: &open length: 1];
	BOOL wroteRow = NO;
	BOOL done = NO;
	while (error == nil && !done) {
		@autoreleasepool {
			NSError *rowError = nil;
			NSArray *row = nextRow ? nextRow(&rowError) : nil;
			if (row == nil) {
				if (rowError != nil) error = rowError;
				done = YES;
			} else {
				NSArray *values = MADCLIJSONRowValues(row, columns);
				NSData *rowData = nil;
				NSError *serializeError = MADCLISerializedJSONData(values, &rowData);
				if (serializeError != nil) {
					error = serializeError;
				} else {
					if (wroteRow) {
						uint8_t comma = ',';
						[buffer appendBytes: &comma length: 1];
					}
					[buffer appendData: rowData];
					wroteRow = YES;
				}
			}
		}
		if (error == nil && buffer.length >= 262144) error = MADCLIFlushDataBuffer(buffer, file);
	}
	if (error == nil) {
		uint8_t close = ']';
		[buffer appendBytes: &close length: 1];
		[buffer appendData: suffix];
		uint8_t newline = '\n';
		[buffer appendBytes: &newline length: 1];
		error = MADCLIFlushDataBuffer(buffer, file);
	}
	return error;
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
