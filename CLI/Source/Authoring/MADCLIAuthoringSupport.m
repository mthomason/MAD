//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIAuthoringSupport.m
//  mad
//

#import "MADCLIAuthoringSupport.h"

#import <MADFoundation/MADSHA256.h>
#import <Foundation/NSDecimalNumber.h>
#import <MADFoundation/MADDataType.h>

#include <errno.h>
#include <limits.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#include <fcntl.h>
#include <io.h>
#include <sys/stat.h>
#include <windows.h>
#else
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

NSString *MADCLIAuthoringErrorDomain = @"com.everydayapps.mad.cli.authoring";

NSError *MADCLIAuthoringError(NSString *code, NSString *message, NSString *phase) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = message ?: @"The operation failed.";
	userInfo[@"code"] = code ?: @"E_INTERNAL";
	if (phase.length > 0) userInfo[@"phase"] = phase;
	return [NSError errorWithDomain: MADCLIAuthoringErrorDomain code: 1 userInfo: userInfo];
}

MADCLIOutcome *MADCLIOutcomeForAuthoringError(NSError *error, NSString *fallbackCode, NSString *phase) {
	if (error == nil) {
		return [MADCLIOutcome failure: [MADCLICommandError errorWithCode: fallbackCode
														   reason: nil
														  message: @"The operation failed."
															phase: phase]];
	}
	NSString *code = error.userInfo[@"code"] ?: fallbackCode;
	MADCLICommandError *typed = [MADCLICommandError errorWithCode: code
														 reason: error.userInfo[@"reason"]
														message: error.localizedDescription ?: @"The operation failed."
														  phase: error.userInfo[@"phase"] ?: phase];
	typed.retryable = [error.userInfo[@"retryable"] boolValue];
	if ([error.userInfo[@"element"] isKindOfClass: [NSNumber class]]) typed.element = error.userInfo[@"element"];
	return [MADCLIOutcome failure: typed];
}

#pragma mark - Strict JSON

typedef struct {
	const uint8_t *bytes;
	NSUInteger length;
	NSUInteger index;
	NSString *error;
} MADCLIJSONScanner;

static void MADCLIJSONSetError(MADCLIJSONScanner *scanner, NSString *message) {
	if (scanner->error == nil) scanner->error = message;
}

static void MADCLIJSONSkipSpace(MADCLIJSONScanner *scanner) {
	while (scanner->index < scanner->length) {
		uint8_t b = scanner->bytes[scanner->index];
		if (b == ' ' || b == '\t' || b == '\r' || b == '\n') scanner->index++;
		else break;
	}
}

static BOOL MADCLIJSONScanHex4(MADCLIJSONScanner *scanner, uint32_t *value) {
	if (scanner->index + 4 > scanner->length) return NO;
	uint32_t result = 0;
	for (NSUInteger i = 0; i < 4; i++) {
		uint8_t c = scanner->bytes[scanner->index + i];
		uint32_t digit;
		if (c >= '0' && c <= '9') digit = c - '0';
		else if (c >= 'a' && c <= 'f') digit = c - 'a' + 10;
		else if (c >= 'A' && c <= 'F') digit = c - 'A' + 10;
		else return NO;
		result = result * 16 + digit;
	}
	scanner->index += 4;
	*value = result;
	return YES;
}

static NSString *MADCLIJSONScanString(MADCLIJSONScanner *scanner) {
	if (scanner->index >= scanner->length || scanner->bytes[scanner->index] != '"') return nil;
	scanner->index++;
	NSMutableString *result = [NSMutableString string];
	NSUInteger start = scanner->index;
	while (scanner->index < scanner->length) {
		uint8_t b = scanner->bytes[scanner->index];
		if (b == '"') {
			if (scanner->index > start) {
				NSString *part = [[NSString alloc] initWithBytes: scanner->bytes + start
														  length: scanner->index - start
														encoding: NSUTF8StringEncoding];
				if (part == nil) { MADCLIJSONSetError(scanner, @"The JSON is not valid UTF-8."); return nil; }
				[result appendString: part];
			}
			scanner->index++;
			return [result copy];
		}
		if (b < 0x20) {
			MADCLIJSONSetError(scanner, @"A JSON string contains an unescaped control character.");
			return nil;
		}
		if (b != '\\') { scanner->index++; continue; }
		if (scanner->index > start) {
			NSString *part = [[NSString alloc] initWithBytes: scanner->bytes + start
													  length: scanner->index - start
													encoding: NSUTF8StringEncoding];
			if (part == nil) { MADCLIJSONSetError(scanner, @"The JSON is not valid UTF-8."); return nil; }
			[result appendString: part];
		}
		scanner->index++;
		if (scanner->index >= scanner->length) {
			MADCLIJSONSetError(scanner, @"A JSON string ends inside an escape.");
			return nil;
		}
		uint8_t escape = scanner->bytes[scanner->index++];
		switch (escape) {
			case '"': [result appendString: @"\""]; break;
			case '\\': [result appendString: @"\\"]; break;
			case '/': [result appendString: @"/"]; break;
			case 'b': [result appendString: @"\b"]; break;
			case 'f': [result appendString: @"\f"]; break;
			case 'n': [result appendString: @"\n"]; break;
			case 'r': [result appendString: @"\r"]; break;
			case 't': [result appendString: @"\t"]; break;
			case 'u': {
				uint32_t unit = 0;
				if (!MADCLIJSONScanHex4(scanner, &unit)) {
					MADCLIJSONSetError(scanner, @"A JSON \\u escape is malformed.");
					return nil;
				}
				if (unit >= 0xD800 && unit <= 0xDBFF) {
					if (scanner->index + 2 > scanner->length ||
						scanner->bytes[scanner->index] != '\\' ||
						scanner->bytes[scanner->index + 1] != 'u') {
						MADCLIJSONSetError(scanner, @"A JSON surrogate pair is incomplete.");
						return nil;
					}
					scanner->index += 2;
					uint32_t low = 0;
					if (!MADCLIJSONScanHex4(scanner, &low) || low < 0xDC00 || low > 0xDFFF) {
						MADCLIJSONSetError(scanner, @"A JSON surrogate pair is malformed.");
						return nil;
					}
					unit = 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00);
				} else if (unit >= 0xDC00 && unit <= 0xDFFF) {
					MADCLIJSONSetError(scanner, @"A JSON string has a lone low surrogate.");
					return nil;
				}
				unichar characters[2];
				NSUInteger count = 0;
				if (unit <= 0xFFFF) {
					characters[count++] = (unichar)unit;
				} else {
					uint32_t value = unit - 0x10000;
					characters[count++] = (unichar)(0xD800 + (value >> 10));
					characters[count++] = (unichar)(0xDC00 + (value & 0x3FF));
				}
				[result appendString: [NSString stringWithCharacters: characters length: count]];
				break;
			}
			default:
				MADCLIJSONSetError(scanner, @"A JSON string has an unknown escape.");
				return nil;
		}
		start = scanner->index;
	}
	MADCLIJSONSetError(scanner, @"A JSON string is unterminated.");
	return nil;
}


static id _Nullable MADCLIJSONScanValue(MADCLIJSONScanner *scanner, NSUInteger depth);

static BOOL MADCLIJSONScanNumber(MADCLIJSONScanner *scanner, id *outValue) {
	NSUInteger start = scanner->index;
	if (scanner->index < scanner->length && scanner->bytes[scanner->index] == '-') scanner->index++;
	if (scanner->index >= scanner->length) return NO;
	uint8_t b = scanner->bytes[scanner->index];
	if (b == '0') {
		scanner->index++;
	} else if (b >= '1' && b <= '9') {
		while (scanner->index < scanner->length && scanner->bytes[scanner->index] >= '0' &&
			   scanner->bytes[scanner->index] <= '9') scanner->index++;
	} else {
		return NO;
	}
	BOOL fractional = NO;
	if (scanner->index < scanner->length && scanner->bytes[scanner->index] == '.') {
		fractional = YES;
		scanner->index++;
		NSUInteger digits = scanner->index;
		while (scanner->index < scanner->length && scanner->bytes[scanner->index] >= '0' &&
			   scanner->bytes[scanner->index] <= '9') scanner->index++;
		if (scanner->index == digits) return NO;
	}
	if (scanner->index < scanner->length &&
		(scanner->bytes[scanner->index] == 'e' || scanner->bytes[scanner->index] == 'E')) {
		fractional = YES;
		scanner->index++;
		if (scanner->index < scanner->length &&
			(scanner->bytes[scanner->index] == '+' || scanner->bytes[scanner->index] == '-')) scanner->index++;
		NSUInteger digits = scanner->index;
		while (scanner->index < scanner->length && scanner->bytes[scanner->index] >= '0' &&
			   scanner->bytes[scanner->index] <= '9') scanner->index++;
		if (scanner->index == digits) return NO;
	}
	if (scanner->index <= start) return NO;
	if (outValue == NULL) return YES;
	NSString *token = [[NSString alloc] initWithBytes: scanner->bytes + start
											   length: scanner->index - start
											 encoding: NSASCIIStringEncoding];
	if (token == nil) return NO;
	if (!fractional) {
		const char *bytes = token.UTF8String;
		char *end = NULL;
		errno = 0;
		long long integer = strtoll(bytes ?: "", &end, 10);
		if (errno == 0 && end != NULL && *end == '\0') {
			*outValue = @(integer);
			return YES;
		}
		// Preserve an integer beyond int64 exactly so typed binding can report
		// integer overflow rather than silently rounding through double.
		NSDecimalNumber *decimal = [NSDecimalNumber decimalNumberWithString: token];
		if (decimal != nil && ![decimal isEqualToNumber: [NSDecimalNumber notANumber]]) {
			*outValue = decimal;
			return YES;
		}
		MADCLIJSONSetError(scanner, @"A JSON number is out of range.");
		return NO;
	}
	char *end = NULL;
	double number = strtod(token.UTF8String ?: "", &end);
	if (end == NULL || *end != '\0' || !isfinite(number)) {
		MADCLIJSONSetError(scanner, @"A JSON number is out of range.");
		return NO;
	}
	*outValue = @(number);
	return YES;
}

static id _Nullable MADCLIJSONScanObject(MADCLIJSONScanner *scanner, NSUInteger depth) {
	scanner->index++; // {
	MADCLIJSONSkipSpace(scanner);
	NSMutableDictionary *object = [NSMutableDictionary dictionary];
	if (scanner->index < scanner->length && scanner->bytes[scanner->index] == '}') {
		scanner->index++;
		return [object copy];
	}
	NSMutableSet<NSString *> *keys = [NSMutableSet set];
	for (;;) {
		MADCLIJSONSkipSpace(scanner);
		NSString *key = MADCLIJSONScanString(scanner);
		if (key == nil) {
			if (scanner->error == nil) MADCLIJSONSetError(scanner, @"A JSON object key is missing.");
			return nil;
		}
		if ([keys containsObject: key]) {
			MADCLIJSONSetError(scanner, [NSString stringWithFormat: @"The JSON object repeats the key '%@'.", key]);
			return nil;
		}
		[keys addObject: key];
		MADCLIJSONSkipSpace(scanner);
		if (scanner->index >= scanner->length || scanner->bytes[scanner->index] != ':') {
			MADCLIJSONSetError(scanner, @"A JSON object key is not followed by ':'.");
			return nil;
		}
		scanner->index++;
		id value = MADCLIJSONScanValue(scanner, depth + 1);
		if (value == nil) return nil;
		object[key] = value;
		MADCLIJSONSkipSpace(scanner);
		if (scanner->index >= scanner->length) {
			MADCLIJSONSetError(scanner, @"A JSON object is unterminated.");
			return nil;
		}
		uint8_t b = scanner->bytes[scanner->index];
		if (b == '}') { scanner->index++; return [object copy]; }
		if (b != ',') {
			MADCLIJSONSetError(scanner, @"A JSON object member is not followed by ',' or '}'.");
			return nil;
		}
		scanner->index++;
	}
}

static id _Nullable MADCLIJSONScanArray(MADCLIJSONScanner *scanner, NSUInteger depth) {
	scanner->index++; // [
	MADCLIJSONSkipSpace(scanner);
	NSMutableArray *array = [NSMutableArray array];
	if (scanner->index < scanner->length && scanner->bytes[scanner->index] == ']') {
		scanner->index++;
		return [array copy];
	}
	for (;;) {
		id value = MADCLIJSONScanValue(scanner, depth + 1);
		if (value == nil) return nil;
		[array addObject: value];
		MADCLIJSONSkipSpace(scanner);
		if (scanner->index >= scanner->length) {
			MADCLIJSONSetError(scanner, @"A JSON array is unterminated.");
			return nil;
		}
		uint8_t b = scanner->bytes[scanner->index];
		if (b == ']') { scanner->index++; return [array copy]; }
		if (b != ',') {
			MADCLIJSONSetError(scanner, @"A JSON array member is not followed by ',' or ']'.");
			return nil;
		}
		scanner->index++;
	}
}

static id _Nullable MADCLIJSONScanValue(MADCLIJSONScanner *scanner, NSUInteger depth) {
	if (depth > 256) {
		MADCLIJSONSetError(scanner, @"The JSON nests more than 256 levels.");
		return nil;
	}
	MADCLIJSONSkipSpace(scanner);
	if (scanner->index >= scanner->length) {
		MADCLIJSONSetError(scanner, @"The JSON value is missing.");
		return nil;
	}
	uint8_t b = scanner->bytes[scanner->index];
	if (b == '{') return MADCLIJSONScanObject(scanner, depth);
	if (b == '[') return MADCLIJSONScanArray(scanner, depth);
	if (b == '"') return MADCLIJSONScanString(scanner);
	if (b == '-' || (b >= '0' && b <= '9')) {
		id value = nil;
		if (!MADCLIJSONScanNumber(scanner, &value)) {
			if (scanner->error == nil) MADCLIJSONSetError(scanner, @"A JSON number is malformed.");
			return nil;
		}
		return value;
	}
	if (scanner->index + 4 <= scanner->length &&
		memcmp(scanner->bytes + scanner->index, "true", 4) == 0) {
		scanner->index += 4;
		return @YES;
	}
	if (scanner->index + 5 <= scanner->length &&
		memcmp(scanner->bytes + scanner->index, "false", 5) == 0) {
		scanner->index += 5;
		return @NO;
	}
	if (scanner->index + 4 <= scanner->length &&
		memcmp(scanner->bytes + scanner->index, "null", 4) == 0) {
		scanner->index += 4;
		return [NSNull null];
	}
	MADCLIJSONSetError(scanner, @"The JSON value is not recognized.");
	return nil;
}

id MADCLIStrictJSONObjectFromData(NSData *data, NSError **error) {
	if (data.length == 0) {
		if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"The JSON file is empty.", @"parse");
		return nil;
	}
	const uint8_t *bytes = data.bytes;
	if (data.length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
		if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"The JSON file starts with a byte-order mark.", @"parse");
		return nil;
	}
	NSString *text = [[NSString alloc] initWithData: data encoding: NSUTF8StringEncoding];
	if (text == nil) {
		if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"The JSON file is not valid UTF-8.", @"parse");
		return nil;
	}
	if ([text rangeOfString: @"\0"].location != NSNotFound) {
		if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"The JSON file contains a NUL character.", @"parse");
		return nil;
	}
	MADCLIJSONScanner scanner = { .bytes = bytes, .length = data.length, .index = 0, .error = nil };
	MADCLIJSONSkipSpace(&scanner);
	if (scanner.index >= scanner.length || bytes[scanner.index] != '{') {
		if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"The JSON document must be one object.", @"parse");
		return nil;
	}
	id object = MADCLIJSONScanValue(&scanner, 0);
	if (object == nil) {
		if (error) *error = MADCLIAuthoringError(@"E_INPUT", scanner.error ?: @"The JSON is malformed.", @"parse");
		return nil;
	}
	MADCLIJSONSkipSpace(&scanner);
	if (scanner.index != scanner.length) {
		if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"The JSON has trailing data after the object.", @"parse");
		return nil;
	}
	if (![object isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"The JSON document must be one object.", @"parse");
		return nil;
	}
	return object;
}

id MADCLIStrictJSONObjectFromFile(NSString *path, NSError **error) {
	NSData *data = [NSData dataWithContentsOfURL: [NSURL fileURLWithPath: path] options: 0 error: NULL];
	if (data == nil) {
		if (error) *error = MADCLIAuthoringError(@"E_INPUT",
			[NSString stringWithFormat: @"The file '%@' could not be read.", path], @"read");
		return nil;
	}
	return MADCLIStrictJSONObjectFromData(data, error);
}

#pragma mark - Files

NSString *MADCLIFileDigest(NSURL *url) {
	NSData *data = [NSData dataWithContentsOfURL: url options: 0 error: NULL];
	return data != nil ? [MADSHA256 hexStringForDigest: [MADSHA256 digestOfData: data]] : nil;
}

NSJSONWritingOptions MADCLIJSONSortedWritingOptions(void) {
#if defined(__APPLE__)
	return NSJSONWritingSortedKeys;
#else
	return 0;
#endif
}

NSData *MADCLIJSONLine(id object, NSError **error) {
	NSError *jsonError = nil;
	NSData *data = [NSJSONSerialization dataWithJSONObject: object
												   options: MADCLIJSONSortedWritingOptions()
													 error: &jsonError];
	if (data == nil) {
		if (error) *error = MADCLIAuthoringError(@"E_INTERNAL",
			jsonError.localizedDescription ?: @"The JSON could not be serialized.", @"output");
		return nil;
	}
	NSMutableData *line = [data mutableCopy];
	uint8_t newline = '\n';
	[line appendBytes: &newline length: 1];
	return line;
}

#if defined(_WIN32)
static wchar_t *MADCLIWidePath(NSString *path) {
	// NSString -fileSystemRepresentation is UTF-16 on GNUstep/Windows; the
	// UTF-8 contract here is explicit, as it is for NSURL in the compat shim.
	const char *utf8 = path.UTF8String;
	if (utf8 == NULL) return NULL;
	int length = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (length <= 1) return NULL;
	wchar_t *wide = calloc((size_t)length, sizeof(wchar_t));
	if (wide == NULL) return NULL;
	if (MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, length) == 0) {
		free(wide);
		return NULL;
	}
	return wide;
}
#endif

BOOL MADCLIWriteArtifact(NSData *data, NSURL *url, BOOL noClobber, NSError **error) {
	if (data == nil || url.path.length == 0) {
		if (error) *error = MADCLIAuthoringError(@"E_OUTPUT", @"The output path is missing.", @"output");
		return NO;
	}
	NSString *parent = url.URLByDeletingLastPathComponent.path;
	BOOL directory = NO;
	if (![[NSFileManager defaultManager] fileExistsAtPath: parent isDirectory: &directory] || !directory) {
		if (error) *error = MADCLIAuthoringError(@"E_OUTPUT",
			[NSString stringWithFormat: @"The parent directory '%@' does not exist.", parent], @"output");
		return NO;
	}
	if (noClobber && [[NSFileManager defaultManager] fileExistsAtPath: url.path]) {
		if (error) *error = MADCLIAuthoringError(@"E_CONFLICT",
			[NSString stringWithFormat: @"The destination '%@' already exists.", url.path], @"output");
		return NO;
	}
	NSString *temporary = [url.path stringByAppendingFormat: @".tmp-%@", [[NSUUID UUID] UUIDString]];
#if defined(_WIN32)
	wchar_t *wideTemporary = MADCLIWidePath(temporary);
	wchar_t *wideDestination = MADCLIWidePath(url.path);
	if (wideTemporary == NULL || wideDestination == NULL) {
		free(wideTemporary); free(wideDestination);
		if (error) *error = MADCLIAuthoringError(@"E_OUTPUT", @"The output path is not valid.", @"output");
		return NO;
	}
	int descriptor = _wopen(wideTemporary, _O_WRONLY | _O_CREAT | _O_EXCL | _O_BINARY,
							_S_IREAD | _S_IWRITE);
	if (descriptor < 0) {
		free(wideTemporary); free(wideDestination);
		if (error) *error = MADCLIAuthoringError(@"E_OUTPUT",
			[NSString stringWithFormat: @"The temporary file beside '%@' could not be created.", url.path], @"output");
		return NO;
	}
	const uint8_t *bytes = data.bytes;
	NSUInteger remaining = data.length;
	BOOL written = YES;
	while (remaining > 0) {
		unsigned int chunk = (unsigned int)MIN(remaining, (NSUInteger)INT_MAX);
		int count = _write(descriptor, bytes, chunk);
		if (count <= 0) { written = NO; break; }
		bytes += count;
		remaining -= (NSUInteger)count;
	}
	if (written) written = _commit(descriptor) == 0;
	_close(descriptor);
	if (!written) {
		_wunlink(wideTemporary);
		free(wideTemporary); free(wideDestination);
		if (error) *error = MADCLIAuthoringError(@"E_OUTPUT", @"The output could not be written.", @"output");
		return NO;
	}
	DWORD flags = MOVEFILE_WRITE_THROUGH | (noClobber ? 0 : MOVEFILE_REPLACE_EXISTING);
	if (!MoveFileExW(wideTemporary, wideDestination, flags)) {
		_wunlink(wideTemporary);
		DWORD failure = GetLastError();
		free(wideTemporary); free(wideDestination);
		if (noClobber && (failure == ERROR_ALREADY_EXISTS || failure == ERROR_FILE_EXISTS)) {
			if (error) *error = MADCLIAuthoringError(@"E_CONFLICT",
				[NSString stringWithFormat: @"The destination '%@' already exists.", url.path], @"output");
		} else if (error) {
			*error = MADCLIAuthoringError(@"E_OUTPUT",
				[NSString stringWithFormat: @"The output could not be published (error %lu).", (unsigned long)failure],
				@"output");
		}
		return NO;
	}
	free(wideTemporary); free(wideDestination);
	return YES;
#else
	int descriptor = open(temporary.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL, 0666);
	if (descriptor < 0) {
		if (error) *error = MADCLIAuthoringError(@"E_OUTPUT",
			[NSString stringWithFormat: @"The temporary file beside '%@' could not be created.", url.path], @"output");
		return NO;
	}
	const uint8_t *bytes = data.bytes;
	NSUInteger remaining = data.length;
	BOOL written = YES;
	while (remaining > 0) {
		ssize_t count = write(descriptor, bytes, remaining);
		if (count <= 0) {
			if (errno == EINTR) continue;
			written = NO;
			break;
		}
		bytes += count;
		remaining -= (NSUInteger)count;
	}
	if (written) written = fsync(descriptor) == 0;
	close(descriptor);
	if (!written) {
		unlink(temporary.fileSystemRepresentation);
		if (error) *error = MADCLIAuthoringError(@"E_OUTPUT", @"The output could not be written.", @"output");
		return NO;
	}
	BOOL published = NO;
	if (noClobber) {
		// link(2) is the exclusive publication: it fails when the name exists.
		if (link(temporary.fileSystemRepresentation, url.path.fileSystemRepresentation) == 0) {
			published = YES;
		} else if (errno == EEXIST) {
			unlink(temporary.fileSystemRepresentation);
			if (error) *error = MADCLIAuthoringError(@"E_CONFLICT",
				[NSString stringWithFormat: @"The destination '%@' already exists.", url.path], @"output");
			return NO;
		}
	} else {
		published = rename(temporary.fileSystemRepresentation, url.path.fileSystemRepresentation) == 0;
	}
	if (published && noClobber) unlink(temporary.fileSystemRepresentation);
	if (!published) {
		unlink(temporary.fileSystemRepresentation);
		if (error) *error = MADCLIAuthoringError(@"E_OUTPUT",
			[NSString stringWithFormat: @"The output could not be published at '%@'.", url.path], @"output");
		return NO;
	}
	return YES;
#endif
}

#pragma mark - Names

NSString *MADCLIStableDataTypeName(NSInteger dataType) {
	NSString *name = NSStringFromMADDataType((MADDataType)dataType);
	static NSString * const prefix = @"MADDataType";
	return [name hasPrefix: prefix] ? [name substringFromIndex: prefix.length] : name;
}

NSString *MADCLILocation(NSString *query, NSString *field) {
	if (query.length > 0 && field.length > 0) {
		return [NSString stringWithFormat: @"query '%@' field '%@'", query, field];
	}
	if (query.length > 0) return [NSString stringWithFormat: @"query '%@'", query];
	if (field.length > 0) return [NSString stringWithFormat: @"field '%@'", field];
	return @"the document";
}

NSString *MADCLIIdentifierList(NSArray<NSNumber *> *identifiers) {
	NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithCapacity: identifiers.count];
	for (NSNumber *identifier in identifiers) [parts addObject: identifier.stringValue];
	return [parts componentsJoinedByString: @", "];
}
