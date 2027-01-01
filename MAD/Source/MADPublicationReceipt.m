//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADPublicationReceipt.m
//  MAD
//
//  See MADPublicationReceipt.h.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADPublicationReceipt.h"
#import "MADPublication.h"
#import "MADQL/MADQLError.h"
#import "MADQL/MADQLStatement.h"
#import "MADQL/MADQLDocumentPersistence.h"
#import "MADQL/MADQLExecutor.h"
#import "MADRefreshTelemetry.h"

#import <MAD/MADHeadlessDocument.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqStoreContext.h>
#import <MAD/MADStore.h>
#import <MAD/RptqDatabase.h>
#import "rptq/RptqDatabase+Extras.h"
#import "rptq/RptqDocument+Extras.h"
#import <MAD/RptqQuery.h>
#import <MAD/RptqQueryTable.h>
#import "rptq/RptqQueryTable+Extras.h"
#import <MAD/RptqQueryField.h>
#import <MAD/RptqDatabaseSchemaField.h>
#import <MAD/RptqDatabaseSchemaTable.h>
#import <MAD/RptqDatabaseCredentals.h>
#import <MAD/RptqQueryLinks.h>
#import <MAD/RptqQueryPredicate.h>
#import <MAD/RptqQueryGroup.h>
#import <MAD/RptqQuerySort.h>

#if defined(__APPLE__)
#import <CoreFoundation/CFNumber.h>
#endif

@protocol MADPublicationQueryIdentifierLoading <NSObject>
- (nullable MADDataResult *)loadResultFromColumnMapURL:(NSURL *)columnMapURL
									 queryIdentifier:(int64_t)queryIdentifier
												 error:(NSError * _Nullable * _Nullable)error;
@end

#import <MADAPI/MADConnectionsPropertiesProtocol.h>
#import <MADAPI/MADDatabaseType.h>

#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADPrivateStorage.h>
#import <MADSqlite3/MADDataTableFast.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADSHA256.h>
#import <MADFoundation/madlog.h>

#import <Foundation/NSData.h>
#import <Foundation/NSDate.h>
#import <Foundation/NSDateFormatter.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSJSONSerialization.h>
#import <Foundation/NSLocale.h>
#import <Foundation/NSValue.h>
#import <Foundation/NSPropertyList.h>
#import <Foundation/NSSet.h>
#import <Foundation/NSString.h>
#import <Foundation/NSTimeZone.h>
#import <Foundation/NSURL.h>
#import <Foundation/NSUUID.h>

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#include <io.h>
#include <windows.h>
#include "MADCompatPath.h"
#define MADPubReceiptClose _close
#else
#include <sys/stat.h>
#include <unistd.h>
#endif

NSString * const MADPublicationParameterFingerprintScheme = @"MAD-PARAM-VALUES-V1";
NSString * const MADPublicationParameterFingerprintAlgorithm = @"hmac-sha256";

static NSString * const MADReceiptJanitorFileName = @"generation.json";
static NSString * const MADReceiptFormatFileName = @"publication-format.json";
static NSString * const MADReceiptParameterKeyFileName = @".publication-param.key";

#pragma mark - Errors and formatting

static NSError *MADReceiptError(NSString *message) {
	return MADQLErrorMake(MADQLErrorInput, @"E_GENERATION", message, @"result", nil, nil);
}

static NSError *MADReceiptUnsupportedError(NSString *message) {
	return MADQLErrorMake(MADQLErrorUnsupported, @"E_GENERATION", message, @"result", nil, nil);
}

static NSError *MADReceiptErrorWithCode(MADQLErrorCode code, NSString *diagnostic, NSString *message) {
	return MADQLErrorMake(code, diagnostic, message, @"result", nil, nil);
}

static NSDateFormatter *MADReceiptDateFormatter(void) {
	static NSDateFormatter *formatter;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		formatter = [[NSDateFormatter alloc] init];
		formatter.locale = [NSLocale localeWithLocaleIdentifier: @"en_US_POSIX"];
		formatter.timeZone = [NSTimeZone timeZoneWithName: @"UTC"];
		formatter.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss'Z'";
	});
	return formatter;
}

static NSData *MADReceiptJSONData(id object, NSError **error) {
	if (![NSJSONSerialization isValidJSONObject: object]) {
		if (error) *error = MADReceiptError(@"The publication data could not be encoded as JSON.");
		return nil;
	}
	NSData *encoded = [NSJSONSerialization dataWithJSONObject: object options: 0 error: error];
	if (encoded == nil) return nil;
	NSMutableData *data = [NSMutableData dataWithCapacity: encoded.length + 1];
	const uint8_t *bytes = encoded.bytes;
	BOOL inString = NO;
	BOOL escaped = NO;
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
	uint8_t newline = '\n';
	[data appendBytes: &newline length: 1];
	return data;
}

static BOOL MADReceiptJSONInteger(id value, long long *outValue) {
	if (![value isKindOfClass: [NSNumber class]]) return NO;
#if defined(__APPLE__)
	if (CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return NO;
#else
	if (MADNumberIsBoolean(value)) return NO;
#endif
	// A JSON number with a decimal point (2.0) deserializes as a floating
	// NSNumber; it is not an integer field, even when numerically integral.
	const char *type = [(NSNumber *)value objCType];
	if (type != NULL && (*type == 'd' || *type == 'f')) {
#if defined(__APPLE__)
		return NO;
#else
		// GNUstep's JSON parser represents every number as a double and loses
		// the lexical integer spelling; the raw-data scanner below rejects any
		// decimal point or exponent before parsing, so an integral value here is
		// a JSON integer token.
		double number = [(NSNumber *)value doubleValue];
		if (!isfinite(number) || trunc(number) != number) return NO;
		if (number < -9223372036854775808.0 || number >= 9223372036854775808.0) return NO;
		if (outValue != NULL) *outValue = (long long)number;
		return YES;
#endif
	}
	if (outValue != NULL) *outValue = [(NSNumber *)value longLongValue];
	return YES;
}

/// Rejects decimal-point or exponent numeric tokens anywhere in a JSON
/// document.  Receipt and marker schemas contain only integer numbers; on
/// GNUstep the JSON parser turns every number into a double before validation,
/// so this lexical guard preserves the strict JSON-integer contract.
static BOOL MADReceiptJSONDataNumberTokensAreIntegral(NSData *data) {
	if (data.length == 0) return NO;
	const unsigned char *bytes = data.bytes;
	NSUInteger length = data.length;
	BOOL inString = NO;
	BOOL escaped = NO;
	for (NSUInteger i = 0; i < length; i++) {
		unsigned char c = bytes[i];
		if (inString) {
			if (escaped) escaped = NO;
			else if (c == '\\') escaped = YES;
			else if (c == '"') inString = NO;
			continue;
		}
		if (c == '"') { inString = YES; continue; }
		if (c == '-' || (c >= '0' && c <= '9')) {
			NSUInteger start = i;
			NSUInteger j = i + 1;
			while (j < length) {
				unsigned char n = bytes[j];
				if ((n >= '0' && n <= '9') || n == '.' || n == 'e' || n == 'E' ||
					n == '+' || n == '-') {
					if (n == '.' || n == 'e' || n == 'E') return NO;
					j++;
				} else {
					break;
				}
			}
			if (j == start + 1 && bytes[start] == '-') continue;
			i = j - 1;
		}
	}
	return YES;
}

static BOOL MADReceiptIsLowerHex64(id value) {
	if (![value isKindOfClass: [NSString class]] || [(NSString *)value length] != 64) return NO;
	const char *bytes = [(NSString *)value UTF8String];
	if (bytes == NULL) return NO;
	for (NSUInteger i = 0; i < 64; i++) {
		char c = bytes[i];
		if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f'))) return NO;
	}
	return YES;
}

static BOOL MADReceiptIsUUID(NSString *token) {
	return MADPublicationTokenIsUUID(token);
}

static BOOL MADReceiptIsISODateString(id value) {
	if (![value isKindOfClass: [NSString class]]) return NO;
	NSString *text = value;
	if (text.length != 20) return NO;
	const char *bytes = text.UTF8String;
	if (bytes == NULL) return NO;
	for (NSUInteger i = 0; i < 20; i++) {
		char c = bytes[i];
		BOOL digit = c >= '0' && c <= '9';
		if (i == 4 || i == 7) { if (c != '-') return NO; }
		else if (i == 10) { if (c != 'T') return NO; }
		else if (i == 13 || i == 16) { if (c != ':') return NO; }
		else if (i == 19) { if (c != 'Z') return NO; }
		else if (!digit) return NO;
	}
	NSDate *date = [MADReceiptDateFormatter() dateFromString: text];
	if (date == nil) return NO;
	return [[MADReceiptDateFormatter() stringFromDate: date] isEqualToString: text];
}

static BOOL MADReceiptSafeFileName(NSString *name) {
	if (![name isKindOfClass: [NSString class]] || name.length == 0 || name.length > 255) return NO;
	if ([name isEqualToString: @"."] || [name isEqualToString: @".."]) return NO;
	return [name rangeOfCharacterFromSet: [NSCharacterSet characterSetWithCharactersInString: @"/\\"]].location == NSNotFound;
}

static NSURL *MADReceiptCacheDirectory(id<MADDocumentDataProtocol> document) {
	NSURL *url = document.urlDataTableCache;
	return url != nil ? [url URLByDeletingLastPathComponent] : nil;
}

static NSError *MADReceiptPrivateStorageError(NSError *underlying) {
	NSString *message = underlying.localizedDescription;
	if (message.length == 0) message = @"The result cache is not private to the current user.";
	NSError *base = MADReceiptError(message);
	if (underlying == nil) return base;
	NSMutableDictionary *userInfo = [base.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
	userInfo[NSUnderlyingErrorKey] = underlying;
	return [NSError errorWithDomain: base.domain code: base.code userInfo: userInfo];
}

static BOOL MADReceiptPrepareDirectoryURL(NSURL *cacheDirectory, BOOL createIfMissing, NSError **error) {
	if (cacheDirectory == nil || cacheDirectory.path.length == 0) {
		if (error) *error = MADReceiptError(@"The document has no cache location.");
		return NO;
	}
	NSError *privacyError = nil;
	if (![MADPrivateStorage prepareManagedDirectoryAtURL: cacheDirectory
										 createIfMissing: createIfMissing
												   error: &privacyError]) {
		if (error) *error = MADReceiptPrivateStorageError(privacyError);
		return NO;
	}
	return YES;
}

static BOOL MADReceiptPrepareExistingCacheDirectory(id<MADDocumentDataProtocol> document, NSError **error) {
	NSURL *cacheDirectory = MADReceiptCacheDirectory(document);
	if (cacheDirectory == nil) return YES;
	return MADReceiptPrepareDirectoryURL(cacheDirectory, NO, error);
}

static BOOL MADReceiptPrepareManagedFileURL(NSURL *fileURL, BOOL createIfMissing, NSError **error) {
	if (fileURL == nil) {
		if (error) *error = MADReceiptError(@"The result cache file location is missing.");
		return NO;
	}
	NSError *privacyError = nil;
	if (![MADPrivateStorage prepareManagedFileAtURL: fileURL
									 createIfMissing: createIfMissing
											   error: &privacyError]) {
		if (error) *error = MADReceiptPrivateStorageError(privacyError);
		return NO;
	}
	return YES;
}

static NSURL *MADReceiptManifestURL(id<MADDocumentDataProtocol> document) {
	NSURL *directory = MADReceiptCacheDirectory(document);
	return directory != nil ? [directory URLByAppendingPathComponent: MADReceiptJanitorFileName] : nil;
}

static NSURL *MADReceiptFormatURL(id<MADDocumentDataProtocol> document) {
	NSURL *directory = MADReceiptCacheDirectory(document);
	return directory != nil ? [directory URLByAppendingPathComponent: MADReceiptFormatFileName] : nil;
}

static NSURL *MADReceiptDocumentURL(id<MADDocumentDataProtocol> document) {
	if ([document respondsToSelector: @selector(fileURL)]) return [(id)document fileURL];
	return nil;
}

NSString *MADPublicationDocumentFingerprint(NSURL *documentURL, NSError **error) {
	NSError *readError = nil;
	NSData *data = documentURL != nil
		? [NSData dataWithContentsOfURL: documentURL options: 0 error: &readError] : nil;
	if (data == nil) {
		if (error) {
			*error = readError ?: MADQLErrorMake(MADQLErrorInput, @"E_INPUT",
				@"The document definition could not be read.", @"result", nil, nil);
		}
		return nil;
	}
	return [MADSHA256 hexStringForDigest: [MADSHA256 digestOfData: data]];
}

NSString *MADPublicationFileSHA256(NSURL *fileURL) {
	if (fileURL == nil) return nil;
	NSData *data = [NSData dataWithContentsOfURL: fileURL options: 0 error: NULL];
	return data != nil ? [MADSHA256 hexStringForDigest: [MADSHA256 digestOfData: data]] : nil;
}

NSString *MADPublicationSHA256HexForData(NSData *data) {
	if (data == nil) return nil;
	return [MADSHA256 hexStringForDigest: [MADSHA256 digestOfData: data]];
}

#pragma mark - Parameter declarations, normalization and identity

static MADQLStatement *MADReceiptEmptyStatement(void) {
	return [[MADQLStatement alloc] init];
}

BOOL MADPublicationParameterDeclarationsForDocument(id<MADDocumentDataProtocol> document,
													NSArray<MADQLParameterDeclaration *> **outDeclarations,
													MADQLStatement **outStatement,
													NSError **error) {
	if (outDeclarations != NULL) *outDeclarations = @[];
	if (outStatement != NULL) *outStatement = MADReceiptEmptyStatement();
	if (document == nil) return YES;
	RptqStoreContext *context = document.storeContext;
	MADStore *store = context.store;
	if (store == nil || !store.isMADQLStore) return YES;
	NSError *readError = nil;
	MADQLDocumentStoredProgram *program = [MADQLDocumentPersistence readProgramFromStore: store error: &readError];
	if (program == nil) {
		if (error) *error = readError ?: MADReceiptError(@"The document's MADQL definition could not be read.");
		return NO;
	}
	if (outDeclarations != NULL) *outDeclarations = program.statement.parameters ?: @[];
	if (outStatement != NULL) *outStatement = program.statement ?: MADReceiptEmptyStatement();
	return YES;
}

BOOL MADPublicationNormalizeParameterValues(NSArray<MADQLParameterDeclaration *> *declarations,
											NSDictionary<NSString *, id> *values,
											BOOL requireAllDeclared,
											NSDictionary<NSString *, id> **outNormalized,
											NSError **error) {
	MADQLStatement *statement = MADReceiptEmptyStatement();
	statement.parameters = declarations ?: @[];
	return MADQLNormalizeParameterValues(statement, values, requireAllDeclared, outNormalized, error);
}

static NSString *MADReceiptParameterTypeToken(MADQLParameterTypeKind kind) {
	switch (kind) {
		case MADQLParameterTypeKindInteger: return @"integer";
		case MADQLParameterTypeKindDecimal: return @"decimal";
		case MADQLParameterTypeKindText: return @"text";
		case MADQLParameterTypeKindBoolean: return @"boolean";
		case MADQLParameterTypeKindDate: return @"date";
		case MADQLParameterTypeKindTime: return @"time";
		case MADQLParameterTypeKindTimestamp: return @"timestamp";
		case MADQLParameterTypeKindTimestamptz: return @"timestamptz";
	}
	return @"unknown";
}

static void MADReceiptAppendU64(NSMutableData *data, unsigned long long value) {
	uint8_t bytes[8];
	for (int i = 7; i >= 0; i--) {
		bytes[i] = (uint8_t)(value & 0xffULL);
		value >>= 8;
	}
	[data appendBytes: bytes length: sizeof(bytes)];
}

static void MADReceiptAppendFieldData(NSMutableData *data, NSData *field) {
	MADReceiptAppendU64(data, field.length);
	if (field.length > 0) [data appendData: field];
}

static void MADReceiptAppendFieldString(NSMutableData *data, NSString *field) {
	NSData *bytes = [(field ?: @"") dataUsingEncoding: NSUTF8StringEncoding] ?: [NSData data];
	MADReceiptAppendFieldData(data, bytes);
}

static void MADReceiptAppendFieldInteger(NSMutableData *data, long long value) {
	MADReceiptAppendFieldString(data, [NSString stringWithFormat: @"%lld", value]);
}

static void MADReceiptAppendDeclarationFields(NSMutableData *data,
											  MADQLParameterDeclaration *declaration,
											  NSUInteger ordinal) {
	MADReceiptAppendFieldInteger(data, (long long)ordinal);
	MADReceiptAppendFieldString(data, declaration.name.text ?: @"");
	MADReceiptAppendFieldString(data, MADReceiptParameterTypeToken(declaration.typeKind));
	MADReceiptAppendFieldInteger(data, (long long)declaration.precision);
	MADReceiptAppendFieldInteger(data, (long long)declaration.scale);
	MADReceiptAppendFieldString(data, declaration.nullable ? @"1" : @"0");
	MADReceiptAppendFieldString(data, @"program");
}

NSString *MADPublicationParameterDeclarationDigest(NSArray<MADQLParameterDeclaration *> *declarations) {
	NSMutableData *message = [NSMutableData data];
	[message appendData: [@"MAD-PARAM-DECL-V1\n" dataUsingEncoding: NSUTF8StringEncoding]];
	NSUInteger ordinal = 0;
	for (MADQLParameterDeclaration *declaration in declarations ?: @[]) {
		MADReceiptAppendDeclarationFields(message, declaration, ordinal++);
	}
	return [MADSHA256 hexStringForDigest: [MADSHA256 digestOfData: message]];
}

static BOOL MADReceiptValidateParameterKeyURL(NSURL *keyURL, BOOL *outExists, NSError **error) {
	if (outExists != NULL) *outExists = NO;
	if (keyURL == nil) {
		if (error) *error = MADReceiptError(@"The parameter identity key location is missing.");
		return NO;
	}
	NSError *privacyError = nil;
	if ([MADPrivateStorage validateManagedFileAtURL: keyURL error: &privacyError]) {
		if (outExists != NULL) *outExists = YES;
		return YES;
	}
	if (privacyError != nil &&
		[privacyError.domain isEqualToString: MADPrivateStorageErrorDomain] &&
		privacyError.code == MADPrivateStorageErrorNotFound) {
		return YES;
	}
	if (error) {
		NSString *detail = privacyError.localizedDescription ?: @"The key file could not be validated.";
		NSString *message = [NSString stringWithFormat:
			@"The parameter identity key for this cache is not owner-private and cannot be trusted. %@ No changes were made. Restore owner-only protection on the key file and retry, or deliberately remove the cache to refresh under a new key.",
			detail];
		NSError *base = MADReceiptError(message);
		NSMutableDictionary *userInfo = [base.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
		if (privacyError != nil) userInfo[NSUnderlyingErrorKey] = privacyError;
		*error = [NSError errorWithDomain: base.domain code: base.code userInfo: userInfo];
	}
	return NO;
}

static BOOL MADReceiptReadParameterKey(NSURL *cacheDirectory,
									   BOOL createIfMissing,
									   NSData **outKey,
									   NSError **error) {
	if (outKey != NULL) *outKey = nil;
	if (cacheDirectory == nil || cacheDirectory.path.length == 0) {
		if (error) *error = MADReceiptError(@"The parameter identity key has no cache directory.");
		return NO;
	}
	NSString *path = [cacheDirectory.path stringByAppendingPathComponent: MADReceiptParameterKeyFileName];
	NSURL *keyURL = [NSURL fileURLWithPath: path];
	// Check the existing key's original protection BEFORE any generic directory
	// repair can run: an inadequately protected key is untrusted and is never
	// tightened and then accepted.
	BOOL keyExists = NO;
	NSError *keyCheckError = nil;
	if (!MADReceiptValidateParameterKeyURL(keyURL, &keyExists, &keyCheckError)) {
		if (error) *error = keyCheckError;
		return NO;
	}
	if (keyExists) {
		if (!MADReceiptPrepareDirectoryURL(cacheDirectory, createIfMissing, error)) return NO;
		// Revalidate after directory preparation and before reading (defends the
		// check against a concurrent replacement in a previously permissive path).
		if (!MADReceiptValidateParameterKeyURL(keyURL, &keyExists, &keyCheckError)) {
			if (error) *error = keyCheckError;
			return NO;
		}
		if (!keyExists) {
			if (error) *error = MADReceiptError(@"The parameter identity key for this cache is unavailable; cannot verify the publication's parameter identity.");
			return NO;
		}
		NSData *data = [NSData dataWithContentsOfFile: path];
		if (data.length != 32) {
			if (error) *error = MADReceiptError(@"The parameter identity key for this cache is malformed; refresh the document under this build.");
			return NO;
		}
		if (outKey != NULL) *outKey = data;
		return YES;
	}
	if (!MADReceiptPrepareDirectoryURL(cacheDirectory, createIfMissing, error)) return NO;
	if (!createIfMissing) {
		if (error) *error = MADReceiptError(@"The parameter identity key for this cache is unavailable; cannot verify the publication's parameter identity.");
		return NO;
	}
	uint8_t bytes[32];
	if (!MADPublicationSecureRandomBytes(bytes, sizeof(bytes))) {
		if (error) *error = MADReceiptError(@"A secure random source is unavailable for the parameter identity key.");
		return NO;
	}
	NSData *key = [NSData dataWithBytes: bytes length: sizeof(bytes)];
#if defined(_WIN32)
	const char *utf8 = path.UTF8String;
	int length = utf8 != NULL ? MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0) : 0;
	if (length <= 0) {
		if (error) *error = MADReceiptError(@"The parameter identity key path cannot be represented.");
		return NO;
	}
	wchar_t *wide = calloc((size_t)length, sizeof(wchar_t));
	if (wide == NULL) {
		if (error) *error = MADReceiptError(@"The parameter identity key path could not be allocated.");
		return NO;
	}
	MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, length);
	int descriptor = _wopen(wide, _O_CREAT | _O_EXCL | _O_WRONLY | _O_BINARY | _O_NOINHERIT,
							_S_IREAD | _S_IWRITE);
	free(wide);
#else
	int flags = O_CREAT | O_EXCL | O_WRONLY;
#ifdef O_CLOEXEC
	flags |= O_CLOEXEC;
#endif
	int descriptor = open(path.fileSystemRepresentation, flags, 0600);
#endif
	if (descriptor < 0) {
		if (errno == EEXIST) {
			// Another creator won the race.  The file may have been created by
			// an older writer, so validate it without tightening and never
			// silently trust an inadequately protected key.
			BOOL existingExists = NO;
			NSError *validateError = nil;
			if (!MADReceiptValidateParameterKeyURL(keyURL, &existingExists, &validateError) || !existingExists) {
				if (error) *error = validateError ?: MADReceiptError(@"The parameter identity key for this cache is unavailable; cannot verify the publication's parameter identity.");
				return NO;
			}
			NSData *existing = [NSData dataWithContentsOfFile: path];
			if (existing.length == 32) {
				if (outKey != NULL) *outKey = existing;
				return YES;
			}
			if (error) *error = MADReceiptError(@"The parameter identity key for this cache is malformed; refresh the document under this build.");
			return NO;
		}
		if (error) *error = MADReceiptError([NSString stringWithFormat:
			@"The parameter identity key could not be created: %s.", strerror(errno)]);
		return NO;
	}
	const uint8_t *pointer = key.bytes;
	size_t written = 0;
	BOOL ok = YES;
	while (written < key.length) {
#if defined(_WIN32)
		int count = _write(descriptor, pointer + written, (unsigned int)(key.length - written));
#else
		ssize_t count = write(descriptor, pointer + written, key.length - written);
#endif
		if (count <= 0) {
			if (count < 0 && errno == EINTR) continue;
			ok = NO;
			break;
		}
		written += (size_t)count;
	}
#if defined(_WIN32)
	if (ok) ok = _commit(descriptor) == 0;
	MADPubReceiptClose(descriptor);
#else
	if (ok) ok = fsync(descriptor) == 0;
	close(descriptor);
#endif
	if (!ok) {
#if defined(_WIN32)
		wchar_t *widePath = MADCompatPathCopyWideUTF8(path.UTF8String);
		if (widePath != NULL) {
			_wunlink(widePath);
			free(widePath);
		}
#else
		unlink(path.fileSystemRepresentation);
#endif
		if (error) *error = MADReceiptError(@"The parameter identity key could not be written durably.");
		return NO;
	}
	// Validate the key we just created (creation-time protection only; an
	// existing key is never repaired here).  If the created file is not
	// owner-private, remove our own fresh key and fail closed.
	BOOL createdExists = NO;
	NSError *createdError = nil;
	if (!MADReceiptValidateParameterKeyURL(keyURL, &createdExists, &createdError) || !createdExists) {
#if defined(_WIN32)
		wchar_t *widePath = MADCompatPathCopyWideUTF8(path.UTF8String);
		if (widePath != NULL) {
			_wunlink(widePath);
			free(widePath);
		}
#else
		unlink(path.fileSystemRepresentation);
#endif
		if (error) *error = createdError ?: MADReceiptError(@"The newly created parameter identity key could not be verified as owner-private.");
		return NO;
	}
	MADPublicationSyncParentDirectory(path);
	if (outKey != NULL) *outKey = key;
	return YES;
}

static NSString *MADReceiptParameterKeyIdentifier(NSData *key) {
	MADSHA256 *hash = [[MADSHA256 alloc] init];
	[hash updateWithString: @"MAD-PARAM-KEY-ID-V1\n"];
	[hash updateWithData: key];
	return [MADSHA256 hexStringForDigest: [hash finalizeDigest]];
}

static NSData *MADReceiptHMACSHA256(NSData *key, NSData *message) {
	uint8_t normalized[64];
	memset(normalized, 0, sizeof(normalized));
	if (key.length > 64) {
		NSData *digest = [MADSHA256 digestOfData: key];
		memcpy(normalized, digest.bytes, digest.length);
	} else if (key.length > 0) {
		memcpy(normalized, key.bytes, key.length);
	}
	uint8_t innerPad[64];
	uint8_t outerPad[64];
	for (NSUInteger i = 0; i < 64; i++) {
		innerPad[i] = normalized[i] ^ 0x36;
		outerPad[i] = normalized[i] ^ 0x5c;
	}
	MADSHA256 *inner = [[MADSHA256 alloc] init];
	[inner updateWithBytes: innerPad length: sizeof(innerPad)];
	if (message.length > 0) [inner updateWithBytes: message.bytes length: message.length];
	NSData *innerDigest = [inner finalizeDigest];
	MADSHA256 *outer = [[MADSHA256 alloc] init];
	[outer updateWithBytes: outerPad length: sizeof(outerPad)];
	[outer updateWithBytes: innerDigest.bytes length: innerDigest.length];
	return [outer finalizeDigest];
}

static BOOL MADReceiptAppendValue(NSMutableData *message,
								  MADQLParameterDeclaration *declaration,
								  id value) {
	NSString *tag = @"value:null";
	NSString *payload = @"";
	if (value == nil) value = [NSNull null];
	if (value == [NSNull null]) {
		tag = @"value:null";
		payload = @"";
	} else {
		switch (declaration.typeKind) {
			case MADQLParameterTypeKindInteger:
				if (![value isKindOfClass: [NSNumber class]]) return NO;
				tag = @"value:integer";
				payload = [NSString stringWithFormat: @"%lld", [(NSNumber *)value longLongValue]];
				break;
			case MADQLParameterTypeKindDecimal:
				if (![value isKindOfClass: [NSString class]]) return NO;
				tag = @"value:decimal";
				payload = value;
				break;
			case MADQLParameterTypeKindText:
				if (![value isKindOfClass: [NSString class]]) return NO;
				tag = @"value:text";
				payload = value;
				break;
			case MADQLParameterTypeKindBoolean:
				if (![value isKindOfClass: [NSNumber class]]) return NO;
				tag = @"value:boolean";
				payload = [(NSNumber *)value boolValue] ? @"1" : @"0";
				break;
			case MADQLParameterTypeKindDate:
			case MADQLParameterTypeKindTime:
			case MADQLParameterTypeKindTimestamp:
			case MADQLParameterTypeKindTimestamptz:
				if (![value isKindOfClass: [NSString class]]) return NO;
				tag = [@"value:" stringByAppendingString: MADReceiptParameterTypeToken(declaration.typeKind)];
				payload = value;
				break;
		}
	}
	MADReceiptAppendFieldString(message, tag);
	MADReceiptAppendFieldString(message, payload);
	return YES;
}

@interface MADPublicationParameterIdentity ()
@property (nonatomic, readwrite) BOOL parameterized;
@property (nonatomic, readwrite, copy) NSString *declarationDigest;
@property (nonatomic, readwrite, copy, nullable) NSDictionary<NSString *, id> *valueFingerprint;
@end

@implementation MADPublicationParameterIdentity
@end

MADPublicationParameterIdentity *MADPublicationParameterIdentityForDeclarations(
		NSArray<MADQLParameterDeclaration *> *declarations,
		NSDictionary<NSString *, id> *normalizedValues,
		NSURL *cacheDirectory,
		BOOL createKeyIfMissing,
		BOOL alwaysFingerprint,
		NSError **error) {
	declarations = declarations ?: @[];
	normalizedValues = normalizedValues ?: @{};
	if (declarations.count == 0 && normalizedValues.count > 0) {
		if (error) *error = MADQLErrorMake(MADQLErrorBinding, @"E_BINDING",
			@"A parameter value was supplied but the document declares no parameters.", @"bind", nil, nil);
		return nil;
	}
	MADPublicationParameterIdentity *identity = [[MADPublicationParameterIdentity alloc] init];
	identity.parameterized = declarations.count > 0;
	identity.declarationDigest = MADPublicationParameterDeclarationDigest(declarations);
	if (!alwaysFingerprint && declarations.count == 0) return identity;
	NSMutableData *message = [NSMutableData data];
	[message appendData: [@"MAD-PARAM-VALUES-V1\n" dataUsingEncoding: NSUTF8StringEncoding]];
	MADReceiptAppendFieldString(message, identity.declarationDigest);
	NSUInteger ordinal = 0;
	for (MADQLParameterDeclaration *declaration in declarations) {
		NSString *key = declaration.name.text ?: @"";
		id value = normalizedValues[key];
		if (value == nil) {
			if (error) *error = MADQLErrorMake(MADQLErrorBinding, @"E_BINDING",
				[NSString stringWithFormat: @"The parameter ':%@' requires a bound value.", key],
				@"bind", nil, nil);
			return nil;
		}
		MADReceiptAppendDeclarationFields(message, declaration, ordinal++);
		if (!MADReceiptAppendValue(message, declaration, value)) {
			if (error) *error = MADReceiptErrorWithCode(MADQLErrorType, @"E_TYPE",
				[NSString stringWithFormat: @"The parameter ':%@' does not have the declared type.", key]);
			return nil;
		}
	}
	NSData *key = nil;
	if (!MADReceiptReadParameterKey(cacheDirectory, createKeyIfMissing, &key, error)) return nil;
	NSString *keyId = MADReceiptParameterKeyIdentifier(key);
	NSString *digest = [MADSHA256 hexStringForDigest: MADReceiptHMACSHA256(key, message)];
	identity.valueFingerprint = @{
		@"scheme": MADPublicationParameterFingerprintScheme,
		@"algorithm": MADPublicationParameterFingerprintAlgorithm,
		@"keyId": keyId,
		@"digest": digest,
	};
	return identity;
}

MADPublicationParameterIdentity *MADPublicationComputeParameterIdentity(
		id<MADDocumentDataProtocol> document,
		NSDictionary<NSString *, id> *values,
		BOOL requireAll,
		BOOL createKeyIfMissing,
		BOOL alwaysFingerprint,
		NSError **error) {
	NSArray<MADQLParameterDeclaration *> *declarations = nil;
	NSError *declarationError = nil;
	if (!MADPublicationParameterDeclarationsForDocument(document, &declarations, NULL, &declarationError)) {
		if (error) *error = declarationError;
		return nil;
	}
	NSDictionary<NSString *, id> *normalized = nil;
	if (!MADPublicationNormalizeParameterValues(declarations, values, requireAll, &normalized, error)) {
		return nil;
	}
	return MADPublicationParameterIdentityForDeclarations(declarations, normalized,
		MADReceiptCacheDirectory(document), createKeyIfMissing, alwaysFingerprint, error);
}

#pragma mark - Sources and columns

static NSString *MADReceiptEncodingForType(MADDataType type) {
	switch (type) {
		case MADDataTypeInteger:
		case MADDataTypeInt24:
		case MADDataTypeLong:
		case MADDataTypeLongLong:
		case MADDataTypeShort:
		case MADDataTypeYear:
		case MADDataTypeEnum:
		case MADDataTypeSet:
			return @"number";
		case MADDataTypeDecimal:
		case MADDataTypeNumber:
		case MADDataTypeFloat:
		case MADDataTypeDouble:
			return @"decimal-string";
		case MADDataTypeBit:
			return @"boolean";
		case MADDataTypeBlob:
		case MADDataTypeImage:
		case MADDataTypeGeometry:
			return @"base64";
		default:
			return @"string";
	}
}

static NSArray<NSDictionary *> *MADReceiptColumnsForResult(MADDataResult *result) {
	NSMutableArray *columns = [NSMutableArray array];
	for (NSString *key in result.columnKeys) {
		MADDataColumn *column = result.columns[key];
		if (column == nil) continue;
		[columns addObject: @{
			@"key": key,
			@"name": key,
			@"type": NSStringFromMADDataType(column.type),
			@"encoding": MADReceiptEncodingForType(column.type),
		}];
	}
	return columns;
}

static NSDictionary *MADReceiptEndpointObjectForDatabase(RptqDatabase *database) {
	NSObject<MADConnectionsPropertiesProtocol> *stored =
		(NSObject<MADConnectionsPropertiesProtocol> *)database.ownedByUser;
	if (stored == nil) return @{};
	NSString *driver = @"unknown";
	if (stored.databaseType == MADDatabaseTypeSqlite3) driver = @"sqlite3";
	else if (stored.databaseType == MADDatabaseTypeMySQL) driver = @"mysql";
	else if (stored.databaseType == MADDatabaseTypePostgres) driver = @"postgres";
	else if (stored.databaseType == MADDatabaseTypeTDS) driver = @"sqlserver";
	NSMutableDictionary *endpoint = [NSMutableDictionary dictionary];
	endpoint[@"driver"] = driver;
	if (stored.host.length > 0) endpoint[@"host"] = stored.host;
	if (stored.port > 0) endpoint[@"port"] = @(stored.port);
	if (stored.database.length > 0) endpoint[@"database"] = stored.database;
	if ([driver isEqualToString: @"sqlserver"] && stored.server.length > 0) endpoint[@"instance"] = stored.server;
	return endpoint;
}

#pragma mark - Strict receipt validation

static BOOL MADReceiptValidateSources(NSArray *sources, NSError **error) {
	if (![sources isKindOfClass: [NSArray class]]) {
		if (error) *error = MADReceiptError(@"The generation receipt is missing its source table.");
		return NO;
	}
	NSSet *allowed = [NSSet setWithArray: @[@"driver", @"host", @"port", @"database", @"instance"]];
	for (id value in sources) {
		if (![value isKindOfClass: [NSDictionary class]]) {
			if (error) *error = MADReceiptError(@"The generation receipt has an invalid source entry.");
			return NO;
		}
		NSDictionary *source = value;
		for (NSString *key in source) {
			if (![allowed containsObject: key]) {
				if (error) *error = MADReceiptError(@"The generation receipt has an unknown source field.");
				return NO;
			}
		}
		if (source.count == 0) continue;
		NSString *driver = source[@"driver"];
		NSSet *drivers = [NSSet setWithArray: @[@"sqlite3", @"mysql", @"postgres", @"sqlserver", @"unknown"]];
		if (![driver isKindOfClass: [NSString class]] || ![drivers containsObject: driver]) {
			if (error) *error = MADReceiptError(@"The generation receipt has an invalid source driver.");
			return NO;
		}
		for (NSString *key in @[@"host", @"database", @"instance"]) {
			id field = source[key];
			if (field != nil && ![field isKindOfClass: [NSString class]]) {
				if (error) *error = MADReceiptError(@"The generation receipt has an invalid source endpoint field.");
				return NO;
			}
		}
		id port = source[@"port"];
		if (port != nil) {
			long long portValue = 0;
			if (!MADReceiptJSONInteger(port, &portValue) || portValue < 0 || portValue > 65535) {
				if (error) *error = MADReceiptError(@"The generation receipt has an invalid source port.");
				return NO;
			}
		}
	}
	return YES;
}

static BOOL MADReceiptValidateColumn(NSDictionary *receiptColumn,
									 NSString *key,
									 NSDictionary *mapColumn,
									 NSString *mapFile,
									 NSError **error) {
	NSSet *allowed = [NSSet setWithArray: @[@"key", @"name", @"type", @"encoding"]];
	if (receiptColumn.count != allowed.count) {
		if (error) *error = MADReceiptError(@"The generation receipt has an invalid column entry.");
		return NO;
	}
	for (NSString *field in allowed) {
		if (receiptColumn[field] == nil) {
			if (error) *error = MADReceiptError(@"The generation receipt has an incomplete column entry.");
			return NO;
		}
	}
	if (![receiptColumn[@"name"] isKindOfClass: [NSString class]]) {
		if (error) *error = MADReceiptError(@"The generation receipt has an invalid column name.");
		return NO;
	}
	NSString *identifier = mapColumn[@"identifier"];
	if (![identifier isKindOfClass: [NSString class]] || ![identifier isEqualToString: key]) {
		if (error) *error = MADReceiptError([NSString stringWithFormat:
			@"The generation receipt's column map '%@' describes a different column than the receipt.", mapFile]);
		return NO;
	}
	NSString *receiptType = receiptColumn[@"type"];
	NSNumber *columnType = mapColumn[@"type"];
	NSString *mapType = [columnType isKindOfClass: [NSNumber class]]
		? NSStringFromMADDataType((MADDataType)columnType.shortValue) : nil;
	if (![receiptType isKindOfClass: [NSString class]] || mapType == nil ||
		![receiptType isEqualToString: mapType]) {
		if (error) *error = MADReceiptError([NSString stringWithFormat:
			@"The generation receipt's column map '%@' has a mismatched column type for '%@'.", mapFile, key]);
		return NO;
	}
	NSString *encoding = receiptColumn[@"encoding"];
	NSSet *allowedEncodings = [NSSet setWithArray: @[@"number", @"decimal-string", @"boolean", @"base64", @"string"]];
	if (![encoding isKindOfClass: [NSString class]] || ![allowedEncodings containsObject: encoding]) {
		if (error) *error = MADReceiptError(@"The generation receipt has an unsupported column encoding.");
		return NO;
	}
	NSString *expectedEncoding = MADReceiptEncodingForType((MADDataType)columnType.shortValue);
	if (![encoding isEqualToString: expectedEncoding]) {
		if (error) *error = MADReceiptError([NSString stringWithFormat:
			@"The generation receipt's column encoding for '%@' disagrees with its type.", key]);
		return NO;
	}
	return YES;
}

static BOOL MADReceiptValidateEntry(NSDictionary *manifest,
									NSString *generation,
									NSDictionary *entry,
									NSURL *cacheDirectory,
									BOOL root,
									NSError **error) {
	if (![generation isKindOfClass: [NSString class]] || !MADReceiptIsUUID(generation)) {
		if (error) *error = MADReceiptError(@"The generation receipt has an invalid generation token.");
		return NO;
	}
	if (![entry isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADReceiptError(@"The generation receipt has an invalid generation entry.");
		return NO;
	}
	if (!root) {
		NSSet *nodeKeys = [NSSet setWithArray: @[@"generation", @"columnMapFile", @"rowFile", @"rowCount", @"columns"]];
		if (entry.count != nodeKeys.count) {
			if (error) *error = MADReceiptError(@"The generation receipt has an invalid node entry.");
			return NO;
		}
		for (NSString *key in nodeKeys) {
			if (entry[key] == nil) {
				if (error) *error = MADReceiptError(@"The generation receipt has an incomplete node entry.");
				return NO;
			}
		}
	}
	NSString *mapFile = entry[@"columnMapFile"];
	NSString *rowFile = entry[@"rowFile"];
	id rowCountValue = entry[@"rowCount"];
	NSArray *columns = entry[@"columns"];
	NSString *expectedMap = [generation stringByAppendingPathExtension: @"mdcache"];
	NSString *expectedRow = [generation stringByAppendingPathExtension: @"maddb"];
	if (![mapFile isKindOfClass: [NSString class]] || ![mapFile isEqualToString: expectedMap] ||
		!MADReceiptSafeFileName(mapFile)) {
		if (error) *error = MADReceiptError([NSString stringWithFormat:
			@"The generation receipt's map does not name '%@'.", expectedMap]);
		return NO;
	}
	if (![rowFile isKindOfClass: [NSString class]] || ![rowFile isEqualToString: expectedRow] ||
		!MADReceiptSafeFileName(rowFile)) {
		if (error) *error = MADReceiptError([NSString stringWithFormat:
			@"The generation receipt's row database does not name '%@'.", expectedRow]);
		return NO;
	}
	long long rowCount = 0;
	if (!MADReceiptJSONInteger(rowCountValue, &rowCount) || rowCount < 0) {
		if (error) *error = MADReceiptError(@"The generation receipt has an invalid row count.");
		return NO;
	}
	if (![columns isKindOfClass: [NSArray class]]) {
		if (error) *error = MADReceiptError(@"The generation receipt has an invalid column list.");
		return NO;
	}
	NSURL *mapURL = [cacheDirectory URLByAppendingPathComponent: mapFile];
	NSURL *rowURL = [cacheDirectory URLByAppendingPathComponent: rowFile];
	NSDictionary *map = nil;
	NSData *mapData = [NSData dataWithContentsOfURL: mapURL options: 0 error: NULL];
	id mapPlist = mapData != nil ? [NSPropertyListSerialization propertyListWithData: mapData
																			options: NSPropertyListImmutable
																			 format: NULL
																			  error: NULL] : nil;
	if ([mapPlist isKindOfClass: [NSDictionary class]]) map = mapPlist;
	if (![map isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADReceiptError([NSString stringWithFormat:
			@"The generation receipt's column map '%@' is missing or unreadable.", mapFile]);
		return NO;
	}
	NSString *mappedRow = map[@"urlFastCache"];
	if (![mappedRow isKindOfClass: [NSString class]] || ![mappedRow isEqualToString: rowFile]) {
		if (error) *error = MADReceiptError([NSString stringWithFormat:
			@"The generation receipt's column map '%@' points at a different row database.", mapFile]);
		return NO;
	}
	NSArray *receiptColumns = entry[@"columns"];
	NSArray *mapColumns = map[@"columnKeys"];
	NSDictionary *mapColumnPlist = map[@"columns"];
	if (![receiptColumns isKindOfClass: [NSArray class]] ||
		![mapColumns isKindOfClass: [NSArray class]] || receiptColumns.count != mapColumns.count ||
		![mapColumnPlist isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADReceiptError([NSString stringWithFormat:
			@"The generation receipt's columns do not match its column map '%@'.", mapFile]);
		return NO;
	}
	NSMutableSet<NSString *> *keys = [NSMutableSet set];
	for (NSUInteger index = 0; index < receiptColumns.count; index++) {
		id columnValue = receiptColumns[index];
		NSDictionary *receiptColumn = [columnValue isKindOfClass: [NSDictionary class]] ? columnValue : nil;
		NSString *key = receiptColumn[@"key"];
		if (![key isKindOfClass: [NSString class]] || key.length == 0 || [keys containsObject: key]) {
			if (error) *error = MADReceiptError(@"The generation receipt has a missing or duplicate column key.");
			return NO;
		}
		[keys addObject: key];
		id mapKey = mapColumns[index];
		NSDictionary *mapColumn = [mapKey isKindOfClass: [NSString class]] ? mapColumnPlist[mapKey] : nil;
		if (![mapColumn isKindOfClass: [NSDictionary class]]) {
			if (error) *error = MADReceiptError([NSString stringWithFormat:
				@"The generation receipt's column map '%@' is missing the column '%@'.", mapFile, key]);
			return NO;
		}
		if (!MADReceiptValidateColumn(receiptColumn, key, mapColumn, mapFile, error)) return NO;
	}
	id mapRowCount = map[@"rowCounter"];
	NSUInteger mappedRowCount = 0;
	if (!MADNumberGetStrictUnsignedInteger(mapRowCount, &mappedRowCount) ||
		(unsigned long long)mappedRowCount != (unsigned long long)rowCount) {
		if (error) *error = MADReceiptError([NSString stringWithFormat:
			@"The generation receipt's row count does not match its column map '%@'.", mapFile]);
		return NO;
	}
	NSDictionary *rowAttributes = [[NSFileManager defaultManager] attributesOfItemAtPath: rowURL.path error: NULL];
	if (rowAttributes == nil) {
		if (error) *error = MADReceiptError([NSString stringWithFormat:
			@"The generation receipt's row database '%@' is missing.", rowFile]);
		return NO;
	}
	if (![rowAttributes[NSFileType] isEqualToString: NSFileTypeRegular]) {
		if (error) *error = MADReceiptError([NSString stringWithFormat:
			@"The generation receipt's row database '%@' is not a regular file.", rowFile]);
		return NO;
	}
	long long receiptVersion = 0;
	(void)MADReceiptJSONInteger(manifest[@"version"], &receiptVersion);
	if ([rowAttributes[NSFileSize] unsignedLongLongValue] == 0 &&
		!(receiptVersion == 1 && rowCount == 0)) {
		if (error) *error = MADReceiptError([NSString stringWithFormat:
			@"The generation receipt's row database '%@' is empty.", rowFile]);
		return NO;
	}
	if (!root && ![manifest[@"nodes"] isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADReceiptError(@"The generation receipt has no node table.");
		return NO;
	}
	return YES;
}

static BOOL MADReceiptValidateFingerprintObject(id value, NSError **error) {
	if (![value isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADReceiptError(@"The generation receipt has an invalid parameter value fingerprint.");
		return NO;
	}
	NSDictionary *fingerprint = value;
	NSSet *expected = [NSSet setWithArray: @[@"scheme", @"algorithm", @"keyId", @"digest"]];
	if (fingerprint.count != expected.count) {
		if (error) *error = MADReceiptError(@"The generation receipt's parameter value fingerprint has unknown or missing fields.");
		return NO;
	}
	for (NSString *key in expected) {
		if (fingerprint[key] == nil) {
			if (error) *error = MADReceiptError(@"The generation receipt's parameter value fingerprint is incomplete.");
			return NO;
		}
	}
	NSString *scheme = fingerprint[@"scheme"];
	NSString *algorithm = fingerprint[@"algorithm"];
	if (![scheme isKindOfClass: [NSString class]] ||
		![scheme isEqualToString: MADPublicationParameterFingerprintScheme]) {
		if (error) *error = MADReceiptUnsupportedError(@"The generation receipt uses an unsupported parameter value fingerprint scheme.");
		return NO;
	}
	if (![algorithm isKindOfClass: [NSString class]] ||
		![algorithm isEqualToString: MADPublicationParameterFingerprintAlgorithm]) {
		if (error) *error = MADReceiptUnsupportedError(@"The generation receipt uses an unsupported parameter value fingerprint algorithm.");
		return NO;
	}
	if (!MADReceiptIsLowerHex64(fingerprint[@"keyId"]) || !MADReceiptIsLowerHex64(fingerprint[@"digest"])) {
		if (error) *error = MADReceiptError(@"The generation receipt's parameter value fingerprint has an invalid digest.");
		return NO;
	}
	return YES;
}

static BOOL MADReceiptValidateDocumentParameters(id<MADDocumentDataProtocol> document,
												 NSDictionary *manifest,
												 NSDictionary<NSString *, id> *suppliedValues,
												 BOOL verifyValues,
												 NSError **error) {
	NSArray<MADQLParameterDeclaration *> *declarations = nil;
	NSError *declarationError = nil;
	if (!MADPublicationParameterDeclarationsForDocument(document, &declarations, NULL, &declarationError)) {
		if (error) *error = declarationError ?: MADReceiptError(@"The document's parameter declarations could not be read.");
		return NO;
	}
	long long version = 0;
	if (!MADReceiptJSONInteger(manifest[@"version"], &version)) return NO;
	NSSet *v1Keys = [NSSet setWithArray: @[@"version", @"generation", @"publishedAt", @"definitionSha256",
		@"columnMapFile", @"rowFile", @"rowCount", @"columns", @"nodes", @"sources"]];
	NSSet *v2Keys = [NSSet setWithArray: @[@"version", @"generation", @"publishedAt", @"definitionSha256",
		@"columnMapFile", @"rowFile", @"rowCount", @"columns", @"nodes", @"sources",
		@"parameterDeclarationDigest", @"parameterValueFingerprint"]];
	NSSet *allowed = version == 2 ? v2Keys : v1Keys;
	if (manifest.count != allowed.count) {
		if (error) *error = MADReceiptError(@"The generation receipt has unknown or missing fields.");
		return NO;
	}
	for (NSString *key in allowed) {
		if (manifest[key] == nil) {
			if (error) *error = MADReceiptError(@"The generation receipt is missing a required field.");
			return NO;
		}
	}
	if (version == 1) {
		if (declarations.count > 0) {
			if (error) *error = MADReceiptUnsupportedError(
				@"This document declares parameters, but the generation receipt is version 1 (unparameterized). Refresh the document under this build to record parameter identity.");
			return NO;
		}
		if (verifyValues) {
			NSDictionary<NSString *, id> *normalized = nil;
			if (!MADPublicationNormalizeParameterValues(declarations, suppliedValues, YES, &normalized, error)) {
				return NO;
			}
		}
		return YES;
	}
	if (version != 2) {
		if (error) *error = MADReceiptUnsupportedError(@"The generation receipt uses an unsupported version; refresh it under this build.");
		return NO;
	}
	NSString *declarationDigest = manifest[@"parameterDeclarationDigest"];
	if (!MADReceiptIsLowerHex64(declarationDigest)) {
		if (error) *error = MADReceiptError(@"The generation receipt has an invalid parameter declaration digest.");
		return NO;
	}
	if (!MADReceiptValidateFingerprintObject(manifest[@"parameterValueFingerprint"], error)) return NO;
	NSString *expectedDeclarationDigest = MADPublicationParameterDeclarationDigest(declarations);
	if (![declarationDigest isEqualToString: expectedDeclarationDigest]) {
		if (error) *error = MADReceiptError(
			@"The generation receipt's parameter declaration digest does not match this document's parameter declarations; refresh the document.");
		return NO;
	}
	NSURL *cacheDirectory = MADReceiptCacheDirectory(document);
	NSData *key = nil;
	if (!MADReceiptReadParameterKey(cacheDirectory, NO, &key, error)) return NO;
	NSString *keyId = MADReceiptParameterKeyIdentifier(key);
	NSDictionary *fingerprint = manifest[@"parameterValueFingerprint"];
	if (![fingerprint[@"keyId"] isEqualToString: keyId]) {
		if (error) *error = MADReceiptError(
			@"The parameter identity key for this cache changed; refresh the document to verify its parameter identity.");
		return NO;
	}
	if (declarations.count == 0) {
		if (verifyValues && suppliedValues.count > 0) {
			NSDictionary<NSString *, id> *normalized = nil;
			if (!MADPublicationNormalizeParameterValues(declarations, suppliedValues, YES, &normalized, error)) {
				return NO;
			}
		}
		NSError *identityError = nil;
		MADPublicationParameterIdentity *identity = MADPublicationParameterIdentityForDeclarations(
			declarations, @{}, cacheDirectory, NO, YES, &identityError);
		if (identity == nil) {
			if (error) *error = identityError;
			return NO;
		}
		NSDictionary *expected = identity.valueFingerprint;
		if (![expected isKindOfClass: [NSDictionary class]] ||
			![expected[@"scheme"] isEqualToString: fingerprint[@"scheme"]] ||
			![expected[@"algorithm"] isEqualToString: fingerprint[@"algorithm"]] ||
			![expected[@"keyId"] isEqualToString: fingerprint[@"keyId"]] ||
			![expected[@"digest"] isEqualToString: fingerprint[@"digest"]]) {
			if (error) *error = MADReceiptError(@"The generation receipt's parameter value fingerprint does not match its declarations.");
			return NO;
		}
		return YES;
	}
	if (!verifyValues) return YES;
	NSDictionary<NSString *, id> *normalized = nil;
	if (!MADPublicationNormalizeParameterValues(declarations, suppliedValues, YES, &normalized, error)) {
		return NO;
	}
	NSError *identityError = nil;
	MADPublicationParameterIdentity *identity = MADPublicationParameterIdentityForDeclarations(
		declarations, normalized, cacheDirectory, NO, YES, &identityError);
	if (identity == nil) {
		if (error) *error = identityError;
		return NO;
	}
	NSDictionary *expected = identity.valueFingerprint;
	if (![expected isKindOfClass: [NSDictionary class]] ||
		![expected[@"scheme"] isEqualToString: fingerprint[@"scheme"]] ||
		![expected[@"algorithm"] isEqualToString: fingerprint[@"algorithm"]] ||
		![expected[@"keyId"] isEqualToString: fingerprint[@"keyId"]] ||
		![expected[@"digest"] isEqualToString: fingerprint[@"digest"]]) {
		if (error) *error = MADReceiptError(
			@"The supplied parameter values do not match this published generation; supply the values it was published with or refresh the document.");
		return NO;
	}
	return YES;
}

static BOOL MADReceiptValidateDocument(id<MADDocumentDataProtocol> document,
									   NSDictionary *manifest,
									   NSDictionary<NSString *, id> *suppliedValues,
									   BOOL verifyValues,
									   NSString *freshFingerprint,
									   NSError **error) {
	long long version = 0;
	id versionValue = manifest[@"version"];
	if (!MADReceiptJSONInteger(versionValue, &version) || (version != 1 && version != 2)) {
		if ([versionValue isKindOfClass: [NSNumber class]] || [versionValue isKindOfClass: [NSString class]]) {
			if (error) *error = MADReceiptUnsupportedError(@"The generation receipt uses an unsupported version; refresh it under this build.");
		} else {
			if (error) *error = MADReceiptError(@"The generation receipt has no valid version.");
		}
		return NO;
	}
	NSString *generation = manifest[@"generation"];
	NSString *publishedAt = manifest[@"publishedAt"];
	NSString *fingerprint = manifest[@"definitionSha256"];
	if (!MADReceiptIsISODateString(publishedAt) || MADPublicationManifestPublishedAt(manifest) == nil) {
		if (error) *error = MADReceiptError(@"The generation receipt has no valid publication time.");
		return NO;
	}
	if (!MADReceiptIsLowerHex64(fingerprint)) {
		if (error) *error = MADReceiptError(@"The generation receipt has no valid definition fingerprint.");
		return NO;
	}
	if (![manifest[@"columns"] isKindOfClass: [NSArray class]]) {
		if (error) *error = MADReceiptError(@"The generation receipt is missing its column table.");
		return NO;
	}
	if (!MADReceiptValidateSources(manifest[@"sources"], error)) return NO;
	NSURL *cacheDirectory = MADReceiptCacheDirectory(document);
	if (cacheDirectory == nil) {
		if (error) *error = MADReceiptError(@"The document has no cache location.");
		return NO;
	}
	if (!MADReceiptValidateEntry(manifest, generation, manifest, cacheDirectory, YES, error)) return NO;
	NSMutableSet<NSString *> *tokens = [NSMutableSet setWithObject: generation];
	NSDictionary *nodes = manifest[@"nodes"];
	if (![nodes isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADReceiptError(@"The generation receipt has no node table.");
		return NO;
	}
	for (NSString *key in nodes) {
		id nodeValue = nodes[key];
		if (![nodeValue isKindOfClass: [NSDictionary class]]) {
			if (error) *error = MADReceiptError(@"The generation receipt has an invalid node entry.");
			return NO;
		}
		NSDictionary *node = nodeValue;
		NSString *token = node[@"generation"];
		if (![token isKindOfClass: [NSString class]] || [tokens containsObject: token]) {
			if (error) *error = MADReceiptError(@"The generation receipt has a duplicate or invalid node generation.");
			return NO;
		}
		if (key.longLongValue <= 0 || ![key isEqualToString: [NSString stringWithFormat: @"%lld", key.longLongValue]]) {
			if (error) *error = MADReceiptError(@"The generation receipt has an invalid node identifier.");
			return NO;
		}
		[tokens addObject: token];
		if (!MADReceiptValidateEntry(manifest, token, node, cacheDirectory, NO, error)) return NO;
	}
	NSString *actual = freshFingerprint;
	if (actual == nil) {
		NSError *fingerprintError = nil;
		actual = MADPublicationDocumentFingerprint(MADReceiptDocumentURL(document), &fingerprintError);
		if (actual == nil) {
			if (error) *error = fingerprintError;
			return NO;
		}
	}
	if (![fingerprint isEqualToString: actual]) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_STALE",
			@"The document definition changed after this generation was published; refresh it.",
			@"result", nil, nil);
		return NO;
	}
	if (!MADReceiptValidateDocumentParameters(document, manifest, suppliedValues, verifyValues, error)) {
		return NO;
	}
	return YES;
}

#pragma mark - Receipt read/write

static BOOL MADReceiptDocumentSupportsReceipts(id<MADDocumentDataProtocol> document) {
	return [document respondsToSelector: @selector(loadResultFromColumnMapURL:error:)] &&
		   [document respondsToSelector: @selector(installResult:forQueryIdentifier:isRoot:error:)];
}

BOOL MADPublicationDocumentSupportsReceipts(id<MADDocumentDataProtocol> document) {
	return MADReceiptDocumentSupportsReceipts(document);
}

static BOOL MADReceiptCopyRetainedMap(MADDataResult *result,
									  NSURL *cacheDirectory,
									  NSString *generation,
									  NSError **error) {
	if (result == nil || generation.length == 0) return YES;
	if (getenv("MAD_CLI_TEST_FAIL_RETAINED_MAP") != NULL) {
		if (error) *error = MADReceiptError(@"Injected retained-map failure.");
		return NO;
	}
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *stable = result.columnMapURL;
	NSURL *retained = [cacheDirectory URLByAppendingPathComponent:
					   [generation stringByAppendingPathExtension: @"mdcache"]];
	if ([fileManager fileExistsAtPath: retained.path]) {
		if (!MADReceiptPrepareManagedFileURL(retained, NO, error)) return NO;
		if (!MADPublicationSyncPath(retained.path, NO) ||
			!MADPublicationSyncParentDirectory(retained.path)) {
			if (error) *error = MADReceiptError(@"The retained column map could not be flushed.");
			return NO;
		}
		return YES;
	}
	if (stable != nil && !MADReceiptPrepareManagedFileURL(stable, NO, error)) return NO;
	NSData *mapData = stable != nil ? [NSData dataWithContentsOfURL: stable options: 0 error: NULL] : nil;
	id plist = mapData != nil
		? [NSPropertyListSerialization propertyListWithData: mapData options: NSPropertyListImmutable
													 format: NULL error: NULL] : nil;
	if (![plist isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
			@"The published column map could not be read.", @"refresh", nil, nil);
		return NO;
	}
	NSString *rowName = ((NSDictionary *)plist)[@"urlFastCache"];
	NSString *expected = result.rowDatabaseURL.lastPathComponent;
	if (rowName.length > 0 && ![rowName isEqualToString: expected]) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_CONFLICT",
			@"Another writer changed the published generation before it could be retained.",
			@"refresh", nil, nil);
		return NO;
	}
	NSError *copyPrivacyError = nil;
	if (![MADPrivateStorage writePrivateData: mapData toURL: retained error: &copyPrivacyError]) {
		if (error) *error = copyPrivacyError ?: MADReceiptError(@"The retained column map could not be copied.");
		return NO;
	}
	if (!MADPublicationSyncPath(retained.path, NO) ||
		!MADPublicationSyncParentDirectory(retained.path)) {
		if (error) *error = MADReceiptError(@"The retained column map could not be flushed.");
		return NO;
	}
	return YES;
}

static BOOL MADReceiptWriteReceiptForResult(id<MADDocumentDataProtocol> document,
										  MADDataResult *root,
										  NSDictionary<NSNumber *, MADDataResult *> *nodeResults,
										  NSString *definitionFingerprint,
										  NSDictionary<NSString *, id> *parameterValues,
										  BOOL fingerprintMeasuredUnderLock,
										  NSError **error) {
	if (!MADReceiptDocumentSupportsReceipts(document)) return YES;
	if (root == nil || root.identifier.length == 0) {
		if (error) *error = MADReceiptError(@"The refresh produced no result to receipt.");
		return NO;
	}
	NSURL *cacheDirectory = MADReceiptCacheDirectory(document);
	if (cacheDirectory == nil) {
		if (error) *error = MADReceiptError(@"The document has no cache location.");
		return NO;
	}
	if (!MADReceiptPrepareDirectoryURL(cacheDirectory, YES, error)) return NO;
	NSString *generation = root.identifier;
	if (!MADReceiptCopyRetainedMap(root, cacheDirectory, generation, error)) return NO;
	NSMutableDictionary<NSString *, NSDictionary *> *nodes = [NSMutableDictionary dictionary];
	NSDictionary<NSNumber *, MADDataResult *> *effectiveNodes = nodeResults ?: @{};
	for (NSNumber *queryIdentifier in effectiveNodes) {
		MADDataResult *node = effectiveNodes[queryIdentifier];
		if (node.identifier.length == 0) continue;
		if (!MADReceiptCopyRetainedMap(node, cacheDirectory, node.identifier, error)) return NO;
		nodes[queryIdentifier.stringValue] = @{
			@"generation": node.identifier,
			@"columnMapFile": node.columnMapURL.lastPathComponent ?: @"",
			@"rowFile": node.rowDatabaseURL.lastPathComponent ?: @"",
			@"rowCount": @(node.numberOfRows),
			@"columns": MADReceiptColumnsForResult(node),
		};
	}
	NSMutableArray<MADDataResult *> *results = [NSMutableArray arrayWithObject: root];
	for (NSNumber *queryIdentifier in effectiveNodes) {
		MADDataResult *node = effectiveNodes[queryIdentifier];
		if (node != nil) [results addObject: node];
	}
	for (MADDataResult *result in results) {
		NSString *rowFile = result.identifier.length > 0
			? [result.identifier stringByAppendingPathExtension: @"maddb"] : nil;
		if (rowFile.length == 0) continue;
		NSString *rowPath = [cacheDirectory.path stringByAppendingPathComponent: rowFile];
		if (!MADPublicationSyncPath(rowPath, NO)) {
			if (error) *error = MADReceiptError(@"The result rows could not be flushed before publication.");
			return NO;
		}
	}
	NSMutableArray *sources = [NSMutableArray array];
	for (RptqDatabase *database in document.activeDocumentModel.hasDatabaseSchemas) {
		[sources addObject: MADReceiptEndpointObjectForDatabase(database)];
	}
	NSString *publishedAt = [MADReceiptDateFormatter() stringFromDate: [NSDate date]];
	NSString *fingerprint = definitionFingerprint ?: MADPublicationDocumentFingerprint(MADReceiptDocumentURL(document), error);
	if (fingerprint == nil) return NO;

	NSArray<MADQLParameterDeclaration *> *declarations = nil;
	MADQLStatement *statement = nil;
	NSError *declarationError = nil;
	if (!MADPublicationParameterDeclarationsForDocument(document, &declarations, &statement, &declarationError)) {
		if (error) *error = declarationError;
		return NO;
	}
	NSMutableDictionary *manifest = [@{
		@"version": @1,
		@"generation": generation,
		@"publishedAt": publishedAt,
		@"definitionSha256": fingerprint,
		@"columnMapFile": [generation stringByAppendingPathExtension: @"mdcache"],
		@"rowFile": root.rowDatabaseURL.lastPathComponent ?: @"",
		@"rowCount": @(root.numberOfRows),
		@"columns": MADReceiptColumnsForResult(root),
		@"nodes": nodes,
		@"sources": sources,
	} mutableCopy];
	if (declarations.count > 0) {
		NSDictionary<NSString *, id> *normalized = nil;
		if (!MADPublicationNormalizeParameterValues(declarations, parameterValues, YES, &normalized, error)) {
			return NO;
		}
		MADPublicationParameterIdentity *identity = MADPublicationParameterIdentityForDeclarations(declarations, normalized,
			cacheDirectory, YES, YES, error);
		if (identity == nil) return NO;
		manifest[@"version"] = @2;
		manifest[@"parameterDeclarationDigest"] = identity.declarationDigest;
		manifest[@"parameterValueFingerprint"] = identity.valueFingerprint;
	} else if (parameterValues.count > 0) {
		NSDictionary<NSString *, id> *normalized = nil;
		if (!MADPublicationNormalizeParameterValues(declarations, parameterValues, YES, &normalized, error)) {
			return NO;
		}
		(void)statement;
	}
	NSString *freshFingerprint = fingerprintMeasuredUnderLock ? fingerprint : nil;
	if (!MADReceiptValidateDocument(document, manifest, parameterValues, YES, freshFingerprint, error)) return NO;
	if (getenv("MAD_CLI_TEST_FAIL_RECEIPT") != NULL) {
		if (error) *error = MADReceiptError(@"Injected receipt write failure.");
		return NO;
	}
	NSData *data = MADReceiptJSONData(manifest, error);
	if (data == nil) return NO;
	NSURL *manifestURL = MADReceiptManifestURL(document);
	NSError *manifestPrivacyError = nil;
	if (![MADPrivateStorage writePrivateData: data toURL: manifestURL error: &manifestPrivacyError]) {
		if (error) *error = MADReceiptPrivateStorageError(manifestPrivacyError);
		return NO;
	}
	if (!MADPublicationSyncPath(manifestURL.path, NO)) {
		if (error) *error = MADReceiptError(@"The generation receipt could not be flushed.");
		return NO;
	}
	if (!MADPublicationSyncParentDirectory(manifestURL.path)) {
		if (error) *error = MADReceiptError(@"The generation receipt directory could not be flushed.");
		return NO;
	}
	return YES;
}

BOOL MADPublicationWriteReceiptForResult(id<MADDocumentDataProtocol> document,
										  MADDataResult *root,
										  NSDictionary<NSNumber *, MADDataResult *> *nodeResults,
										  NSString *definitionFingerprint,
										  NSDictionary<NSString *, id> *parameterValues,
										  NSError **error) {
	return MADReceiptWriteReceiptForResult(document, root, nodeResults,
		definitionFingerprint, parameterValues, NO, error);
}

BOOL MADPublicationWriteReceipt(id<MADDocumentDataProtocol> document,
								NSString *definitionFingerprint,
								NSDictionary<NSString *, id> *parameterValues,
								NSError **error) {
	if (!MADReceiptDocumentSupportsReceipts(document)) return YES;
	NSDictionary<NSString *, id> *effectiveValues = parameterValues;
	if (effectiveValues == nil &&
		[document conformsToProtocol: @protocol(MADDocumentPublicationParameterConfiguration)]) {
		effectiveValues = ((id<MADDocumentPublicationParameterConfiguration>)document).publicationParameterValues;
	}
	return MADPublicationWriteReceiptForResult(document, document.currentResult, document.nodeResults,
		definitionFingerprint, effectiveValues, error);
}

#pragma mark - Engine publication transaction

static BOOL MADReceiptSnapshotFile(NSString *path, BOOL *outExisted, NSData **outData, NSError **error) {
	if (outExisted != NULL) *outExisted = NO;
	if (outData != NULL) *outData = nil;
	BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath: path];
	if (outExisted != NULL) *outExisted = exists;
	if (!exists) return YES;
	if (!MADReceiptPrepareManagedFileURL([NSURL fileURLWithPath: path], NO, error)) return NO;
	NSData *data = [NSData dataWithContentsOfURL: [NSURL fileURLWithPath: path] options: 0 error: error];
	if (data == nil) {
		if (error && *error == nil) {
			*error = MADReceiptError(@"The previous publication could not be snapshotted.");
		}
		return NO;
	}
	if (outData != NULL) *outData = data;
	return YES;
}

static BOOL MADReceiptRestoreFile(NSString *path, BOOL existed, NSData *data, NSError **error) {
	if (existed) {
		if (data == nil) {
			if (error) *error = MADReceiptError(@"The previous publication snapshot could not be read.");
			return NO;
		}
		NSError *privacyError = nil;
		if (![MADPrivateStorage writePrivateData: data toURL: [NSURL fileURLWithPath: path] error: &privacyError]) {
			if (error) *error = MADReceiptPrivateStorageError(privacyError);
			return NO;
		}
		return YES;
	}
	if ([[NSFileManager defaultManager] fileExistsAtPath: path]) {
		if (![[NSFileManager defaultManager] removeItemAtPath: path error: error]) {
			return NO;
		}
	}
	if (error) *error = nil;
	return YES;
}

static void MADReceiptCollectManifestNames(NSDictionary *manifest, NSMutableSet<NSString *> *names) {
	if (![manifest isKindOfClass: [NSDictionary class]]) return;
	void (^addEntry)(NSDictionary *) = ^(NSDictionary *entry) {
		if (![entry isKindOfClass: [NSDictionary class]]) return;
		NSString *generation = [entry[@"generation"] isKindOfClass: [NSString class]] ? entry[@"generation"] : nil;
		if (generation.length > 0 && [generation rangeOfString: @"/"].location == NSNotFound) {
			[names addObject: [generation stringByAppendingPathExtension: @"maddb"]];
			[names addObject: [generation stringByAppendingPathExtension: @"mdcache"]];
			[names addObject: [generation stringByAppendingString: @".telemetry.json"]];
			for (NSString *suffix in @[@".maddb-journal", @".maddb-wal", @".maddb-shm"]) {
				[names addObject: [generation stringByAppendingString: suffix]];
			}
		}
		for (NSString *key in @[@"rowFile", @"columnMapFile"]) {
			NSString *name = [entry[key] isKindOfClass: [NSString class]] ? entry[key] : nil;
			if (name.length > 0 && [name rangeOfString: @"/"].location == NSNotFound) [names addObject: name];
		}
	};
	addEntry(manifest);
	NSDictionary *nodes = manifest[@"nodes"];
	if ([nodes isKindOfClass: [NSDictionary class]]) {
		for (NSString *key in nodes) addEntry(nodes[key]);
	}
}

static NSSet<NSString *> *MADReceiptProtectedRollbackNames(NSURL *stableURL,
														   NSData *stableSnapshot,
														   BOOL hadStable,
														   NSData *manifestSnapshot) {
	NSMutableSet<NSString *> *protected = [NSMutableSet set];
	if (stableURL.lastPathComponent.length > 0) [protected addObject: stableURL.lastPathComponent];
	if (manifestSnapshot.length > 0) {
		id manifest = nil;
		@try {
			manifest = [NSJSONSerialization JSONObjectWithData: manifestSnapshot options: 0 error: NULL];
		} @catch (__unused NSException *exception) {
			manifest = nil;
		}
		if ([manifest isKindOfClass: [NSDictionary class]]) {
			MADReceiptCollectManifestNames(manifest, protected);
		}
	}
	if (hadStable && stableSnapshot.length > 0) {
		id map = [NSPropertyListSerialization propertyListWithData: stableSnapshot
														   options: NSPropertyListImmutable
															format: NULL
															 error: NULL];
		if ([map isKindOfClass: [NSDictionary class]]) {
			NSString *row = ((NSDictionary *)map)[@"urlFastCache"];
			if ([row isKindOfClass: [NSString class]] && row.length > 0 &&
				[row rangeOfString: @"/"].location == NSNotFound) {
				[protected addObject: row];
			}
		}
	}
	return protected;
}

static BOOL MADReceiptPathIsRegularFile(NSString *path) {
	NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath: path error: NULL];
	return attributes != nil && [attributes[NSFileType] isEqualToString: NSFileTypeRegular];
}

static void MADReceiptRemoveAttemptedGenerations(NSURL *cacheDirectory,
												 NSArray<NSString *> *generations,
												 NSSet<NSString *> *protectedNames) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	for (NSString *generation in generations) {
		if (![generation isKindOfClass: [NSString class]] || generation.length == 0 ||
			[generation rangeOfString: @"/"].location != NSNotFound) continue;
		NSString *mapName = [generation stringByAppendingPathExtension: @"mdcache"];
		if (![protectedNames containsObject: mapName]) {
			NSString *mapPath = [cacheDirectory.path stringByAppendingPathComponent: mapName];
			if (MADReceiptPathIsRegularFile(mapPath)) {
				if (![fileManager removeItemAtPath: mapPath error: NULL] &&
					[fileManager fileExistsAtPath: mapPath]) {
					continue;
				}
			}
		}
		NSArray<NSString *> *otherNames = @[
			[generation stringByAppendingString: @".maddb-journal"],
			[generation stringByAppendingString: @".maddb-wal"],
			[generation stringByAppendingString: @".maddb-shm"],
			[generation stringByAppendingPathExtension: @"maddb"],
			[generation stringByAppendingString: @".telemetry.json"],
		];
		for (NSString *name in otherNames) {
			if ([protectedNames containsObject: name]) continue;
			NSString *path = [cacheDirectory.path stringByAppendingPathComponent: name];
			if (MADReceiptPathIsRegularFile(path)) [fileManager removeItemAtPath: path error: NULL];
		}
	}
}

static NSError *MADReceiptPublicationError(NSString *message,
										   NSString *committedGeneration,
										   NSString *previousGeneration,
										   NSError *underlying,
										   BOOL rollbackFailed) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = message;
	userInfo[MADQLDiagnosticCodeErrorKey] = @"E_GENERATION";
	userInfo[MADQLPhaseErrorKey] = @"refresh";
	if (underlying != nil) userInfo[NSUnderlyingErrorKey] = underlying;
	if (committedGeneration.length > 0) userInfo[@"MADCLIPublicationCommittedGeneration"] = committedGeneration;
	if (previousGeneration.length > 0) userInfo[@"MADCLIPublicationPreviousGeneration"] = previousGeneration;
	if (rollbackFailed) userInfo[@"MADCLIPublicationRollbackFailed"] = @YES;
	return [NSError errorWithDomain: MADQLErrorDomain code: MADQLErrorOutput userInfo: userInfo];
}

/// Installs a file prepared outside the publication lock at its final path.
/// The prepared file is fsynced before this call; the caller holds the shared
/// publication lock and fsyncs the destination directory after this atomic
/// replacement.  A failed replacement leaves any previous destination intact.
static BOOL MADReceiptInstallPreparedFile(NSString *preparedPath,
										  NSString *destinationPath,
										  NSError **error) {
	if (preparedPath.length == 0 || destinationPath.length == 0) return NO;
#if defined(_WIN32)
	int sourceLength = MultiByteToWideChar(CP_UTF8, 0, preparedPath.UTF8String, -1, NULL, 0);
	int destinationLength = MultiByteToWideChar(CP_UTF8, 0, destinationPath.UTF8String, -1, NULL, 0);
	if (sourceLength <= 0 || destinationLength <= 0) return NO;
	wchar_t *source = calloc((size_t)sourceLength, sizeof(wchar_t));
	wchar_t *destination = calloc((size_t)destinationLength, sizeof(wchar_t));
	if (source == NULL || destination == NULL) {
		free(source);
		free(destination);
		return NO;
	}
	MultiByteToWideChar(CP_UTF8, 0, preparedPath.UTF8String, -1, source, sourceLength);
	MultiByteToWideChar(CP_UTF8, 0, destinationPath.UTF8String, -1, destination, destinationLength);
	BOOL moved = MoveFileExW(source, destination,
		MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
	DWORD moveError = moved ? 0 : GetLastError();
	free(source);
	free(destination);
	if (!moved) {
		if (error) *error = MADReceiptError([NSString stringWithFormat:
			@"The stable column map could not be replaced (Windows error %lu).", (unsigned long)moveError]);
		return NO;
	}
	return YES;
#else
	if (rename(preparedPath.fileSystemRepresentation, destinationPath.fileSystemRepresentation) != 0) {
		if (error) *error = MADReceiptError([NSString stringWithFormat:
			@"The stable column map could not be replaced: %s.", strerror(errno)]);
		return NO;
	}
	return YES;
#endif
}

static NSSet<NSString *> *MADReceiptOwnPendingMapNames(NSArray<MADDataResult *> *results, NSURL *cacheDirectory);

BOOL MADPublicationCommitPendingResultWithHooks(id<MADDocumentDataProtocol> document,
												 MADDataResult *pendingResult,
												 NSDictionary<NSNumber *, MADDataResult *> *nodeResults,
												 MADRefreshTelemetry *telemetry,
												 BOOL (^writeStableMap)(NSData *columnMapData, NSURL *stableURL, NSError **error),
												 void (^updateState)(MADDataResult *publishedResult, MADRefreshTelemetry *publishedTelemetry),
												 NSSet<NSString *> *protectedIdentifiers,
												 MADPublicationCommitValidationBlock validateCommit,
												 MADPublicationCommitObserverBlock didCommit,
												 NSError **error) {
	if (document == nil || pendingResult == nil || writeStableMap == nil) {
		if (error) *error = MADReceiptPublicationError(@"The publication has no staged result.", nil, nil, nil, NO);
		return NO;
	}
	if (error) *error = nil;
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *stableURL = document.urlDataTableCache;
	if (stableURL == nil) {
		if (error) *error = MADReceiptError(@"The document has no cache location.");
		return NO;
	}
	NSURL *pendingMapURL = pendingResult.columnMapURL;
	if (pendingMapURL == nil) {
		if (error) *error = MADReceiptError(@"The staged result has no column map.");
		return NO;
	}
	NSURL *cacheDirectory = pendingMapURL.URLByDeletingLastPathComponent
		?: stableURL.URLByDeletingLastPathComponent;
	if (cacheDirectory == nil || cacheDirectory.path.length == 0) {
		if (error) *error = MADReceiptError(@"The document has no cache location.");
		return NO;
	}
	NSString *generation = pendingResult.identifier ?: @"";
	if (generation.length == 0) {
		if (error) *error = MADReceiptError(@"The staging result has no generation token.");
		return NO;
	}
	NSError *directoryError = nil;
	if (!MADReceiptPrepareDirectoryURL(cacheDirectory, YES, &directoryError)) {
		if (error) *error = directoryError;
		return NO;
	}
	// 1. Stage the root column map and verify its row database before locking.
	NSError *writeError = nil;
	if (![pendingResult.dataTable cacheWithUrl: pendingMapURL error: &writeError]) {
		if (error) {
			NSMutableDictionary *userInfo = [writeError.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
			if (writeError == nil) userInfo[NSLocalizedDescriptionKey] = @"The refresh result could not be staged.";
			*error = writeError != nil ? [NSError errorWithDomain: writeError.domain code: writeError.code userInfo: userInfo]
				: [NSError errorWithDomain: NSStringFromClass([document class]) code: 2 userInfo: userInfo];
		}
		return NO;
	}
	NSData *columnMapData = [NSData dataWithContentsOfURL: pendingMapURL options: 0 error: &writeError];
	if (columnMapData == nil) {
		if (error) *error = writeError ?: [NSError errorWithDomain: NSStringFromClass([document class]) code: 3 userInfo: @{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The refreshed column map could not be read.", @"Staged map read failure.") }];
		return NO;
	}
	NSURL *rowDatabaseURL = pendingResult.rowDatabaseURL;
	NSDictionary *rowAttributes = rowDatabaseURL != nil
		? [fileManager attributesOfItemAtPath: rowDatabaseURL.path error: NULL] : nil;
	if (rowDatabaseURL == nil || rowAttributes == nil ||
		![rowAttributes[NSFileType] isEqualToString: NSFileTypeRegular]) {
		if (error) *error = [NSError errorWithDomain: NSStringFromClass([document class])
												code: 4
											userInfo: @{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"The refreshed row table was not written.", @"The staged row file is missing.") }];
		return NO;
	}
	NSDictionary<NSNumber *, MADDataResult *> *effectiveNodes = nodeResults ?: document.nodeResults ?: @{};
	// 2. Stamp and persist telemetry outside the lock.
	NSDate *publishedAt = [NSDate date];
	MADRefreshTelemetry *publishedTelemetry = nil;
	NSURL *telemetryDirectory = pendingMapURL.URLByDeletingLastPathComponent;
	if (telemetry != nil) {
		NSMutableArray<NSString *> *nodeIdentifiers = [NSMutableArray array];
		NSDictionary<NSNumber *, MADDataResult *> *telemetryNodes = nodeResults ?: @{};
		NSArray<NSNumber *> *nodeKeys = [[telemetryNodes allKeys] sortedArrayUsingSelector: @selector(compare:)];
		for (NSNumber *key in nodeKeys) {
			MADDataResult *node = telemetryNodes[key];
			if (node.identifier.length > 0) [nodeIdentifiers addObject: node.identifier];
		}
		publishedTelemetry = [[telemetry telemetryBySettingPublishedAt: publishedAt]
			telemetryBySettingNodeGenerationIdentifiers: [nodeIdentifiers copy]];
		NSError *telemetryError = nil;
		if (!MADRefreshTelemetryWriteSidecar(publishedTelemetry, telemetryDirectory, &telemetryError)) {
			if (error) *error = telemetryError ?: [NSError errorWithDomain: NSStringFromClass([document class]) code: 8 userInfo: nil];
			return NO;
		}
	}
	// 3. Prepare the parameter input outside the lock.  The definition fingerprint
	// is computed inside the publication lock together with commit validation so
	// a same-path save or external replacement cannot leave the receipt bound to
	// a stale bytes digest while the validator checks the current file.
	BOOL supportsReceipts = MADReceiptDocumentSupportsReceipts(document);
	BOOL unpublished = MADPublicationDirectoryIsUnpublished(cacheDirectory);
	NSDictionary<NSString *, id> *parameterValues = nil;
	if ([document conformsToProtocol: @protocol(MADDocumentPublicationParameterConfiguration)]) {
		parameterValues = ((id<MADDocumentPublicationParameterConfiguration>)document).publicationParameterValues;
	}
	// Prepare the stable column-map file outside the shared publication lock.
	// The lock then covers only the atomic replacement, receipt/marker commit
	// and prune, so a reader or exporter pinned to the previous generation is
	// not stalled by filesystem preparation.  The temporary lives beside its
	// destination for an atomic same-volume rename and is removed on every
	// failure path here; a process crash can leave only this unreferenced
	// hidden temporary, which no reader or prune treats as a generation.
	NSString *preparedMapName = [NSString stringWithFormat: @".mad-stable-%@-%@.tmp",
		generation, NSUUID.UUID.UUIDString];
	NSURL *preparedMapURL = [cacheDirectory URLByAppendingPathComponent: preparedMapName];
	NSError *prepareError = nil;
	BOOL prepared = writeStableMap(columnMapData, preparedMapURL, &prepareError);
	if (prepared) prepared = MADPublicationSyncPath(preparedMapURL.path, NO);
	if (!prepared) {
		if ([[NSFileManager defaultManager] fileExistsAtPath: preparedMapURL.path]) {
			[[NSFileManager defaultManager] removeItemAtPath: preparedMapURL.path error: NULL];
		}
		if (publishedTelemetry != nil) MADRefreshTelemetryRemoveSidecar(generation, telemetryDirectory);
		if (error) *error = prepareError ?: MADReceiptPublicationError(
			@"The stable column map could not be prepared for publication.", nil, nil, nil, NO);
		return NO;
	}
	__block NSError *commitError = nil;
	BOOL ok = MADPublicationWithLock(cacheDirectory, -1, &commitError, ^BOOL(NSError **blockError) {
		NSString *definitionFingerprint = nil;
		if (supportsReceipts && !unpublished) {
			NSURL *documentURL = MADReceiptDocumentURL(document);
			if (documentURL != nil) {
				NSError *fingerprintError = nil;
				definitionFingerprint = MADPublicationDocumentFingerprint(documentURL, &fingerprintError);
				if (definitionFingerprint == nil) {
					if (blockError) {
						*blockError = fingerprintError ?: MADReceiptPublicationError(
							@"The document definition could not be fingerprinted for publication.", nil, nil, nil, NO);
					}
					return NO;
				}
			}
		}
		BOOL writeReceipt = supportsReceipts && !unpublished && definitionFingerprint.length > 0;
		if (validateCommit != NULL) {
			NSError *validationError = nil;
			if (!validateCommit(cacheDirectory, definitionFingerprint, &validationError)) {
				if (blockError) {
					*blockError = validationError ?: MADReceiptPublicationError(
						@"The publication commit was refused by the caller's commit validation.", nil, nil, nil, NO);
				}
				return NO;
			}
		}
		NSURL *manifestURL = [cacheDirectory URLByAppendingPathComponent: @"generation.json"];
		NSURL *markerURL = [cacheDirectory URLByAppendingPathComponent: @"publication-format.json"];
		BOOL hadStable = NO, hadManifest = NO, hadMarker = NO;
		NSData *stableSnapshot = nil, *manifestSnapshot = nil, *markerSnapshot = nil;
		NSError *snapshotError = nil;
		if (!MADReceiptSnapshotFile(stableURL.path, &hadStable, &stableSnapshot, &snapshotError) ||
			!MADReceiptSnapshotFile(manifestURL.path, &hadManifest, &manifestSnapshot, &snapshotError) ||
			!MADReceiptSnapshotFile(markerURL.path, &hadMarker, &markerSnapshot, &snapshotError)) {
			if (blockError) *blockError = MADReceiptPublicationError(@"The previous publication could not be snapshotted; nothing was refreshed.", nil, nil, snapshotError, NO);
			return NO;
		}
		NSString *previousGeneration = document.currentResult.identifier;
		if (manifestSnapshot.length > 0) {
			id previous = nil;
			@try {
				previous = [NSJSONSerialization JSONObjectWithData: manifestSnapshot options: 0 error: NULL];
			} @catch (__unused NSException *exception) {
				previous = nil;
			}
			if ([previous isKindOfClass: [NSDictionary class]] &&
				[previous[@"generation"] isKindOfClass: [NSString class]]) {
				previousGeneration = previous[@"generation"];
			}
		}
		// Only this transaction's own staged maps may be disregarded; a foreign
		// retained map, a referenced generation or a corrupt/incomplete publication
		// still counts as modern state that a receipt-less document cannot update.
		NSMutableArray<MADDataResult *> *ownStagedResults = [NSMutableArray arrayWithObject: pendingResult];
		for (NSNumber *key in nodeResults) {
			MADDataResult *node = nodeResults[key];
			if (node != nil) [ownStagedResults addObject: node];
		}
		NSSet<NSString *> *ownPendingMaps = MADReceiptOwnPendingMapNames(ownStagedResults, cacheDirectory);
		BOOL retainedModern = MADPublicationCacheHasRetainedModernGenerationIgnoring(document, ownPendingMaps);
		if (!writeReceipt && !unpublished && (hadManifest || hadMarker || retainedModern)) {
			if (blockError) {
				*blockError = MADReceiptPublicationError(
					@"This cache belongs to a modern publication receipt; this document cannot update it. Refresh it with a current version of MAD.",
					nil, previousGeneration, nil, NO);
			}
			return NO;
		}
		NSString *previousFormat = (hadManifest || retainedModern) ? @"modern" : (hadStable ? @"legacy" : @"none");
		if (writeReceipt) {
			NSError *markerError = nil;
			if (!MADPublicationWriteFormatMarker(document, @"pending", previousFormat,
					hadStable ? MADPublicationFileSHA256(stableURL) : nil, &markerError)) {
				NSError *restoreError = nil;
				BOOL restored = MADReceiptRestoreFile(markerURL.path, hadMarker, markerSnapshot, &restoreError);
				if (blockError) {
					*blockError = MADReceiptPublicationError(restored
						? @"The publication-format marker could not be written; nothing was refreshed."
						: @"The publication-format marker could not be written and the previous marker could not be restored; nothing was refreshed.",
						nil, previousGeneration, markerError ?: restoreError, !restored);
				}
				return NO;
			}
		}
		// 4. Commit the stable column map by replacing it with the prepared
		// file.  The engine's override remains the commit point and still runs
		// outside this short lock; only the atomic replacement does not.
		NSError *stableError = nil;
		if (!MADReceiptInstallPreparedFile(preparedMapURL.path, stableURL.path, &stableError) ||
			!MADPublicationSyncParentDirectory(stableURL.path)) {
			NSError *restoreStableError = nil, *restoreMarkerError = nil;
			BOOL stableRestored = MADReceiptRestoreFile(stableURL.path, hadStable, stableSnapshot, &restoreStableError);
			BOOL markerRestored = writeReceipt
				? MADReceiptRestoreFile(markerURL.path, hadMarker, markerSnapshot, &restoreMarkerError) : YES;
			BOOL rollbackFailed = !stableRestored || !markerRestored;
			if (rollbackFailed) {
				if (blockError) {
					*blockError = MADReceiptPublicationError(
						@"The publication commit failed and the prior publication could not be restored.",
						nil, previousGeneration, stableError ?: restoreStableError ?: restoreMarkerError, YES);
				}
			} else if (stableError != nil) {
				NSMutableDictionary *userInfo = [stableError.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
				if (previousGeneration.length > 0) userInfo[@"MADCLIPublicationPreviousGeneration"] = previousGeneration;
				if (blockError) *blockError = [NSError errorWithDomain: stableError.domain code: stableError.code userInfo: userInfo];
			} else {
				if (blockError) {
					*blockError = MADReceiptPublicationError(
						@"The stable column map could not be flushed; the previous publication was restored.",
						nil, previousGeneration, restoreStableError ?: restoreMarkerError, NO);
				}
			}
			return NO;
		}
		if (writeReceipt) {
			NSError *receiptError = nil;
			BOOL receiptOK = MADReceiptWriteReceiptForResult(document, pendingResult, effectiveNodes,
				definitionFingerprint, parameterValues, YES, &receiptError);
			if (receiptOK) {
				receiptOK = MADPublicationWriteFormatMarker(document, @"committed", nil, nil, &receiptError);
			}
			if (!receiptOK) {
				NSError *restoreStableError = nil, *restoreManifestError = nil, *restoreMarkerError = nil;
				BOOL stableRestored = MADReceiptRestoreFile(stableURL.path, hadStable, stableSnapshot, &restoreStableError);
				BOOL manifestRestored = MADReceiptRestoreFile(manifestURL.path, hadManifest, manifestSnapshot, &restoreManifestError);
				BOOL markerRestored = MADReceiptRestoreFile(markerURL.path, hadMarker, markerSnapshot, &restoreMarkerError);
				BOOL rollbackFailed = !stableRestored || !manifestRestored || !markerRestored;
				if (!rollbackFailed) {
					NSMutableArray<NSString *> *attempted = [NSMutableArray arrayWithObject: generation];
					for (NSNumber *key in effectiveNodes) {
						MADDataResult *node = effectiveNodes[key];
						if (node.identifier.length > 0) [attempted addObject: node.identifier];
					}
					NSSet *protectedNames = MADReceiptProtectedRollbackNames(stableURL, stableSnapshot, hadStable, manifestSnapshot);
					MADReceiptRemoveAttemptedGenerations(cacheDirectory, attempted, protectedNames);
					for (NSString *token in attempted) MADPublicationEndStaging(cacheDirectory, token);
				}
				if (blockError) {
					NSString *message = rollbackFailed
						? [NSString stringWithFormat: @"The result was written, but its generation receipt failed (%@) and the previous publication could not be restored; generation %@ may be committed.",
						   receiptError.localizedDescription ?: @"unknown error", generation]
						: [NSString stringWithFormat: @"The generation receipt could not be committed (%@); the previous publication was restored.",
						   receiptError.localizedDescription ?: @"unknown error"];
					*blockError = MADReceiptPublicationError(message,
						rollbackFailed ? generation : nil,
						previousGeneration,
						receiptError ?: restoreStableError ?: restoreManifestError ?: restoreMarkerError,
						rollbackFailed);
				}
				return NO;
			}
		}
		// 5. Success: publish in memory, clean pending files and prune under the same lock.
		MADDataResult *publishedResult = [[MADDataResult alloc] initWithIdentifier: pendingResult.identifier
																		 dataTable: pendingResult.dataTable
																	rowDatabaseURL: pendingResult.rowDatabaseURL
																	  columnMapURL: stableURL];
		publishedResult.refreshTelemetry = publishedTelemetry;
		pendingResult.refreshTelemetry = publishedTelemetry;
		for (NSNumber *key in nodeResults) {
			nodeResults[key].refreshTelemetry = publishedTelemetry;
		}
		if (updateState != nil) updateState(publishedResult, publishedTelemetry);
		if (!writeReceipt && ![pendingMapURL.path isEqualToString: stableURL.path] &&
			MADReceiptPathIsRegularFile(pendingMapURL.path)) {
			[fileManager removeItemAtPath: pendingMapURL.path error: NULL];
		}
		NSMutableSet<NSString *> *protected = [NSMutableSet setWithSet: protectedIdentifiers ?: [NSSet set]];
		[protected addObject: generation];
		for (NSNumber *key in effectiveNodes) {
			MADDataResult *node = effectiveNodes[key];
			if (node.identifier.length > 0) [protected addObject: node.identifier];
		}
		NSDictionary *currentManifest = nil;
		if (writeReceipt) {
			NSData *manifestData = [NSData dataWithContentsOfURL: manifestURL options: 0 error: NULL];
			if (manifestData.length > 0) {
				id parsed = nil;
				@try {
					parsed = [NSJSONSerialization JSONObjectWithData: manifestData options: 0 error: NULL];
				} @catch (__unused NSException *exception) {
					parsed = nil;
				}
				if ([parsed isKindOfClass: [NSDictionary class]]) currentManifest = parsed;
			}
		}
		MADPublicationPruneCache(cacheDirectory, protected, manifestSnapshot, currentManifest,
			stableURL, stableSnapshot, YES);
		NSMutableArray<NSString *> *stagedTokens = [NSMutableArray arrayWithObject: generation];
		for (NSNumber *key in effectiveNodes) {
			MADDataResult *node = effectiveNodes[key];
			if (node.identifier.length > 0) [stagedTokens addObject: node.identifier];
		}
		for (NSString *token in stagedTokens) MADPublicationEndStaging(cacheDirectory, token);
		if (didCommit != NULL) didCommit(cacheDirectory, generation);
		if (error != NULL) *error = nil;
		return YES;
	});
	if ([[NSFileManager defaultManager] fileExistsAtPath: preparedMapURL.path]) {
		[[NSFileManager defaultManager] removeItemAtPath: preparedMapURL.path error: NULL];
	}
	if (!ok) {
		if (publishedTelemetry != nil) MADRefreshTelemetryRemoveSidecar(generation, telemetryDirectory);
		if (error) *error = commitError ?: MADReceiptPublicationError(@"The publication transaction failed.", nil, nil, nil, NO);
		return NO;
	}
	return YES;
}

BOOL MADPublicationCommitPendingResult(id<MADDocumentDataProtocol> document,
									   MADDataResult *pendingResult,
									   NSDictionary<NSNumber *, MADDataResult *> *nodeResults,
									   MADRefreshTelemetry *telemetry,
									   BOOL (^writeStableMap)(NSData *columnMapData, NSURL *stableURL, NSError **error),
									   void (^updateState)(MADDataResult *publishedResult, MADRefreshTelemetry *publishedTelemetry),
									   NSSet<NSString *> *protectedIdentifiers,
									   NSError **error) {
	return MADPublicationCommitPendingResultWithHooks(document, pendingResult, nodeResults, telemetry,
													 writeStableMap, updateState, protectedIdentifiers,
													 nil, nil, error);
}

NSDate *MADPublicationManifestPublishedAt(NSDictionary *manifest) {
	NSString *value = manifest[@"publishedAt"];
	if (![value isKindOfClass: [NSString class]]) return nil;
	return [MADReceiptDateFormatter() dateFromString: value];
}

#pragma mark - Canonical row-semantics fingerprint

static void MADRowSemanticsAppendBytes(NSMutableData *data, const uint8_t *bytes, NSUInteger length) {
	uint64_t value = (uint64_t)length;
	uint8_t header[8];
	for (int i = 7; i >= 0; i--) {
		header[i] = (uint8_t)(value & 0xffULL);
		value >>= 8;
	}
	[data appendBytes: header length: sizeof(header)];
	if (length > 0 && bytes != NULL) [data appendBytes: bytes length: length];
}

static void MADRowSemanticsAppendString(NSMutableData *data, NSString * _Nullable string) {
	if (string == nil) {
		uint8_t tag = 0;
		[data appendBytes: &tag length: 1];
		return;
	}
	uint8_t tag = 1;
	[data appendBytes: &tag length: 1];
	NSData *utf8 = [string dataUsingEncoding: NSUTF8StringEncoding] ?: [NSData data];
	MADRowSemanticsAppendBytes(data, utf8.bytes, utf8.length);
}

static void MADRowSemanticsAppendTaggedString(NSMutableData *data, uint8_t tag, NSString * _Nullable string) {
	[data appendBytes: &tag length: 1];
	MADRowSemanticsAppendString(data, string);
}

static void MADRowSemanticsAppendInteger(NSMutableData *data, long long value) {
	uint8_t tag = 0x10;
	[data appendBytes: &tag length: 1];
	MADRowSemanticsAppendString(data, [NSString stringWithFormat: @"%lld", value]);
}

static void MADRowSemanticsAppendBool(NSMutableData *data, BOOL value) {
	uint8_t tag = 0x11;
	uint8_t byte = value ? 1 : 0;
	[data appendBytes: &tag length: 1];
	[data appendBytes: &byte length: 1];
}

static void MADRowSemanticsAppendDouble(NSMutableData *data, uint8_t tag, double value) {
	[data appendBytes: &tag length: 1];
	uint64_t bits = 0;
	memcpy(&bits, &value, sizeof(bits));
	uint8_t bytes[8];
	for (int i = 7; i >= 0; i--) {
		bytes[i] = (uint8_t)(bits & 0xffULL);
		bits >>= 8;
	}
	[data appendBytes: bytes length: sizeof(bytes)];
}

static void MADRowSemanticsAppendValue(NSMutableData *data, id _Nullable value);

static void MADRowSemanticsAppendDictionary(NSMutableData *data, NSDictionary *dictionary) {
	uint8_t tag = 0x29;
	[data appendBytes: &tag length: 1];
	NSArray *keys = [[dictionary allKeys] sortedArrayUsingComparator: ^NSComparisonResult(id left, id right) {
		NSString *leftString = [left description] ?: @"";
		NSString *rightString = [right description] ?: @"";
		return [leftString compare: rightString];
	}];
	MADRowSemanticsAppendInteger(data, (long long)keys.count);
	for (id key in keys) {
		MADRowSemanticsAppendString(data, [key description]);
		MADRowSemanticsAppendValue(data, dictionary[key]);
	}
}

static void MADRowSemanticsAppendValue(NSMutableData *data, id _Nullable value) {
	if (value == nil || value == [NSNull null]) {
		uint8_t tag = 0x20;
		[data appendBytes: &tag length: 1];
		return;
	}
	if ([value isKindOfClass: [NSString class]]) {
		MADRowSemanticsAppendTaggedString(data, 0x21, value);
		return;
	}
	if ([value isKindOfClass: [NSNumber class]]) {
		const char *type = [(NSNumber *)value objCType];
		if (type == NULL) type = "?";
#if defined(__APPLE__)
		BOOL isBoolean = CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID();
#else
		BOOL isBoolean = (strcmp(type, @encode(BOOL)) == 0 && [value class] != [NSNumber class]);
#endif
		if (isBoolean) {
			uint8_t tag = 0x22;
			uint8_t byte = [(NSNumber *)value boolValue] ? 1 : 0;
			[data appendBytes: &tag length: 1];
			[data appendBytes: &byte length: 1];
			return;
		}
		if ([value isKindOfClass: [NSDecimalNumber class]]) {
			MADRowSemanticsAppendTaggedString(data, 0x23, [(NSDecimalNumber *)value description]);
			return;
		}
		const char first = type[0];
		if (first == 'f' || first == 'd') {
			uint8_t tag = 0x25;
			[data appendBytes: &tag length: 1];
			MADRowSemanticsAppendString(data, [NSString stringWithUTF8String: type]);
			MADRowSemanticsAppendDouble(data, 0x26, [(NSNumber *)value doubleValue]);
			return;
		}
		uint8_t tag = 0x24;
		[data appendBytes: &tag length: 1];
		MADRowSemanticsAppendString(data, [NSString stringWithUTF8String: type]);
		if (first == 'Q' || first == 'L' || first == 'I' || first == 'S') {
			MADRowSemanticsAppendString(data, [NSString stringWithFormat: @"%llu",
				[(NSNumber *)value unsignedLongLongValue]]);
		} else {
			MADRowSemanticsAppendString(data, [NSString stringWithFormat: @"%lld",
				[(NSNumber *)value longLongValue]]);
		}
		return;
	}
	if ([value isKindOfClass: [NSDate class]]) {
		MADRowSemanticsAppendDouble(data, 0x27, [(NSDate *)value timeIntervalSinceReferenceDate]);
		return;
	}
	if ([value isKindOfClass: [NSData class]]) {
		uint8_t tag = 0x28;
		[data appendBytes: &tag length: 1];
		NSData *bytes = value;
		MADRowSemanticsAppendBytes(data, bytes.bytes, bytes.length);
		return;
	}
	if ([value isKindOfClass: [NSArray class]]) {
		uint8_t tag = 0x2A;
		[data appendBytes: &tag length: 1];
		NSArray *array = value;
		MADRowSemanticsAppendInteger(data, (long long)array.count);
		for (id item in array) MADRowSemanticsAppendValue(data, item);
		return;
	}
	if ([value isKindOfClass: [NSDictionary class]]) {
		MADRowSemanticsAppendDictionary(data, value);
		return;
	}
	uint8_t tag = 0x2F;
	[data appendBytes: &tag length: 1];
	Class valueClass = [value class] ?: [NSObject class];
	MADRowSemanticsAppendString(data, NSStringFromClass(valueClass));
	MADRowSemanticsAppendString(data, [value description]);
}

static NSArray *MADRowSemanticsSortedByIdentifier(id collection) {
	NSArray *objects = [collection isKindOfClass: [NSSet class]] ? [(NSSet *)collection allObjects]
		: ([collection isKindOfClass: [NSArray class]] ? collection : @[]);
	return [objects sortedArrayUsingComparator: ^NSComparisonResult(id left, id right) {
		long long l = [[left valueForKey: @"identifier"] longLongValue];
		long long r = [[right valueForKey: @"identifier"] longLongValue];
		if (l < r) return NSOrderedAscending;
		if (l > r) return NSOrderedDescending;
		return NSOrderedSame;
	}];
}

static void MADRowSemanticsAppendField(NSMutableData *data, RptqQueryField * _Nullable field) {
	MADRowSemanticsAppendBool(data, field != nil);
	if (field == nil) return;
	MADRowSemanticsAppendInteger(data, field.identifier);
	MADRowSemanticsAppendString(data, field.outputKey);
	MADRowSemanticsAppendInteger(data, field.inQueryTable.identifier);
	MADRowSemanticsAppendString(data, [field.inQueryTable queryAlias]);
	RptqDatabaseSchemaField *schemaField = field.databaseSchemaField;
	MADRowSemanticsAppendBool(data, schemaField != nil);
	if (schemaField != nil) {
		MADRowSemanticsAppendInteger(data, schemaField.identifier);
		MADRowSemanticsAppendString(data, schemaField.name);
		MADRowSemanticsAppendInteger(data, (long long)schemaField.dataType);
		MADRowSemanticsAppendInteger(data, (long long)schemaField.decimals);
		MADRowSemanticsAppendInteger(data, (long long)schemaField.width);
		MADRowSemanticsAppendBool(data, schemaField.primaryKey);
	}
}

NSString * _Nullable MADPublicationRowSemanticsFingerprint(id<MADDocumentDataProtocol> document,
															   NSDictionary<NSString *, id> * _Nullable parameterValues) {
	if (document == nil) return nil;
	RptqDocument *model = document.activeDocumentModel;
	NSMutableData *data = [NSMutableData data];
	MADRowSemanticsAppendString(data, @"MAD-ROW-SEMANTICS-V2");
	MADRowSemanticsAppendBool(data, document.limitResultsDesignMode);
	if (model == nil) {
		MADRowSemanticsAppendBool(data, NO);
		MADRowSemanticsAppendInteger(data, 0);
	} else {
		MADRowSemanticsAppendBool(data, YES);
		MADRowSemanticsAppendInteger(data, model.rootQuery.identifier);
		MADRowSemanticsAppendInteger(data, model.defaultDatabase.identifier);
	}
	NSArray<RptqDatabase *> *databases = model != nil ? MADRowSemanticsSortedByIdentifier(model.hasDatabaseSchemas) : @[];
	MADRowSemanticsAppendInteger(data, (long long)databases.count);
	for (RptqDatabase *database in databases) {
		MADRowSemanticsAppendInteger(data, database.identifier);
		MADRowSemanticsAppendString(data, database.databaseDriverType);
		MADRowSemanticsAppendInteger(data, (long long)database.databaseDriverTypeEnum);
		RptqDatabaseCredentals *credential = database.ownedByUser;
		MADRowSemanticsAppendBool(data, credential != nil);
		if (credential != nil) {
			MADRowSemanticsAppendInteger(data, credential.identifier);
			MADRowSemanticsAppendString(data, credential.driverID);
			MADRowSemanticsAppendInteger(data, credential.inUse.longLongValue);
			MADRowSemanticsAppendString(data, credential.dbname);
			MADRowSemanticsAppendString(data, credential.host);
			MADRowSemanticsAppendInteger(data, credential.port);
			MADRowSemanticsAppendString(data, credential.server);
			MADRowSemanticsAppendString(data, credential.domain);
			MADRowSemanticsAppendString(data, credential.url);
		}
		MADRowSemanticsAppendInteger(data, database.defaultQuery.identifier);
		NSArray<RptqQuery *> *queries = MADRowSemanticsSortedByIdentifier(database.hasQueries);
		MADRowSemanticsAppendInteger(data, (long long)queries.count);
		for (RptqQuery *query in queries) {
			MADRowSemanticsAppendInteger(data, query.identifier);
			MADRowSemanticsAppendBool(data, query.override);
			MADRowSemanticsAppendString(data, query.sqlSourceText);
			MADRowSemanticsAppendString(data, query.overrideText);
			NSArray<RptqQueryTable *> *tables = MADRowSemanticsSortedByIdentifier(query.hasQueryTables);
			MADRowSemanticsAppendInteger(data, (long long)tables.count);
			for (RptqQueryTable *table in tables) {
				MADRowSemanticsAppendInteger(data, table.identifier);
				MADRowSemanticsAppendString(data, table.alias);
				MADRowSemanticsAppendInteger(data, table.dropIndex);
				MADRowSemanticsAppendInteger(data, table.databaseSchemaTable.identifier);
				MADRowSemanticsAppendString(data, table.databaseSchemaTable.name);
				MADRowSemanticsAppendInteger(data, table.upstreamQuery.identifier);
			}
			NSArray<RptqQueryLinks *> *links = MADRowSemanticsSortedByIdentifier(query.hasQueryLinks);
			MADRowSemanticsAppendInteger(data, (long long)links.count);
			for (RptqQueryLinks *link in links) {
				MADRowSemanticsAppendInteger(data, link.identifier);
				MADRowSemanticsAppendInteger(data, link.type);
				MADRowSemanticsAppendString(data, link.fieldLeftID);
				MADRowSemanticsAppendString(data, link.fieldRightID);
				MADRowSemanticsAppendString(data, link.tableLeftID);
				MADRowSemanticsAppendString(data, link.tableRightID);
				MADRowSemanticsAppendField(data, link.hasLeftField);
				MADRowSemanticsAppendField(data, link.hasRightField);
			}
			NSArray<RptqQueryPredicate *> *predicates = MADRowSemanticsSortedByIdentifier(query.hasQueryPredicate);
			MADRowSemanticsAppendInteger(data, (long long)predicates.count);
			for (RptqQueryPredicate *predicate in predicates) {
				MADRowSemanticsAppendInteger(data, predicate.identifier);
				MADRowSemanticsAppendInteger(data, predicate.comparson);
				MADRowSemanticsAppendString(data, predicate.leftFieldID);
				MADRowSemanticsAppendString(data, predicate.rigthFieldID);
				MADRowSemanticsAppendField(data, predicate.hasLeftField);
				MADRowSemanticsAppendField(data, predicate.hasRightField);
			}
			NSArray<RptqQueryGroup *> *groups = MADRowSemanticsSortedByIdentifier(query.hasQueryGroups);
			MADRowSemanticsAppendInteger(data, (long long)groups.count);
			for (RptqQueryGroup *group in groups) {
				MADRowSemanticsAppendInteger(data, group.identifier);
				MADRowSemanticsAppendInteger(data, group.sort);
				MADRowSemanticsAppendInteger(data, group.weight);
				MADRowSemanticsAppendField(data, group.hasField);
			}
			RptqQuerySort *sort = query.hasQuerySort;
			MADRowSemanticsAppendBool(data, sort != nil);
			if (sort != nil) {
				MADRowSemanticsAppendInteger(data, sort.identifier);
				MADRowSemanticsAppendBool(data, sort.ascending);
				MADRowSemanticsAppendField(data, sort.hasField);
			}
		}
	}
	MADRowSemanticsAppendDictionary(data, parameterValues ?: @{});
	return MADPublicationSHA256HexForData(data);
}

#pragma mark - Format marker

static BOOL MADReceiptMarkerVersionIsOne(id version) {
	long long value = 0;
	return MADReceiptJSONInteger(version, &value) && value == 1;
}

NSDictionary<NSString *, id> *MADPublicationReadFormatMarker(id<MADDocumentDataProtocol> document,
															 BOOL *exists,
															 NSError **error) {
	if (exists != NULL) *exists = NO;
	NSURL *url = MADReceiptFormatURL(document);
	if (url != nil && !MADReceiptPrepareManagedFileURL(url, NO, error)) {
		if (exists != NULL) *exists = YES;
		return nil;
	}
	NSData *data = [NSData dataWithContentsOfURL: url options: 0 error: NULL];
	if (data == nil) {
		if ([[NSFileManager defaultManager] fileExistsAtPath: url.path]) {
			if (exists != NULL) *exists = YES;
			if (error) *error = MADReceiptError(@"The publication-format marker cannot be read; check its permissions.");
		}
		return nil;
	}
	if (exists != NULL) *exists = YES;
	if (!MADReceiptJSONDataNumberTokensAreIntegral(data)) {
		if (error) *error = MADReceiptError(@"The publication-format marker has an unsupported version or format.");
		return nil;
	}
	id object = nil;
	@try {
		object = [NSJSONSerialization JSONObjectWithData: data options: 0 error: NULL];
	} @catch (__unused NSException *exception) {
		object = nil;
	}
	if (![object isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADReceiptError(@"The publication-format marker is malformed; refresh the document.");
		return nil;
	}
	NSDictionary *marker = object;
	id markerFormat = marker[@"format"];
	if (!MADReceiptMarkerVersionIsOne(marker[@"version"]) ||
		![markerFormat isKindOfClass: [NSString class]] ||
		![markerFormat isEqualToString: @"mad-generation"]) {
		if (error) *error = MADReceiptError(@"The publication-format marker has an unsupported version or format.");
		return nil;
	}
	NSString *state = marker[@"state"];
	if (![state isKindOfClass: [NSString class]] ||
		!([state isEqualToString: @"pending"] || [state isEqualToString: @"committed"])) {
		if (error) *error = MADReceiptError(@"The publication-format marker has an invalid state.");
		return nil;
	}
	if ([state isEqualToString: @"pending"]) {
		NSSet *allowed = [NSSet setWithArray: @[@"version", @"format", @"state", @"previousFormat", @"previousStableSha256"]];
		for (NSString *key in marker) {
			if (![allowed containsObject: key]) {
				if (error) *error = MADReceiptError(@"The publication-format marker has unknown fields.");
				return nil;
			}
		}
		NSString *previousFormat = marker[@"previousFormat"];
		if (![previousFormat isKindOfClass: [NSString class]] ||
			!([previousFormat isEqualToString: @"legacy"] ||
			  [previousFormat isEqualToString: @"modern"] ||
			  [previousFormat isEqualToString: @"none"])) {
			if (error) *error = MADReceiptError(@"The publication-format marker has an invalid prior format.");
			return nil;
		}
		id previous = marker[@"previousStableSha256"];
		if (previous != nil && ![previous isKindOfClass: [NSNull class]] && !MADReceiptIsLowerHex64(previous)) {
			if (error) *error = MADReceiptError(@"The publication-format marker has an invalid prior stable-map digest.");
			return nil;
		}
	} else {
		NSSet *allowed = [NSSet setWithArray: @[@"version", @"format", @"state"]];
		if (marker.count != allowed.count) {
			if (error) *error = MADReceiptError(@"The publication-format marker has unknown fields.");
			return nil;
		}
	}
	return marker;
}

BOOL MADPublicationWriteFormatMarker(id<MADDocumentDataProtocol> document,
									 NSString *state,
									 NSString *previousFormat,
									 NSString *previousStableSha256,
									 NSError **error) {
	NSMutableDictionary *marker = [@{
		@"version": @1,
		@"format": @"mad-generation",
		@"state": state,
	} mutableCopy];
	if ([state isEqualToString: @"pending"]) {
		marker[@"previousFormat"] = previousFormat ?: @"none";
		marker[@"previousStableSha256"] = previousStableSha256 ?: [NSNull null];
	} else if (![state isEqualToString: @"committed"]) {
		if (error) *error = MADReceiptError(@"The publication-format marker state is invalid.");
		return NO;
	}
	NSData *data = MADReceiptJSONData(marker, error);
	if (data == nil) return NO;
	NSURL *directory = MADReceiptCacheDirectory(document);
	if (!MADReceiptPrepareDirectoryURL(directory, YES, error)) return NO;
	NSURL *url = MADReceiptFormatURL(document);
	NSError *markerPrivacyError = nil;
	if (![MADPrivateStorage writePrivateData: data toURL: url error: &markerPrivacyError]) {
		if (error) *error = MADReceiptPrivateStorageError(markerPrivacyError);
		return NO;
	}
	if (!MADPublicationSyncPath(url.path, NO)) {
		if (error) *error = MADReceiptError(@"The publication-format marker could not be flushed.");
		return NO;
	}
	if (!MADPublicationSyncParentDirectory(url.path)) {
		if (error) *error = MADReceiptError(@"The publication-format marker directory could not be flushed.");
		return NO;
	}
	return YES;
}

/// The exact `.mdcache` leaf names this publication transaction is about to
/// commit, and only when each result's map really names that directory.  Used
/// to exclude the transaction's own staged state from the retained-modern scan.
static NSSet<NSString *> *MADReceiptOwnPendingMapNames(NSArray<MADDataResult *> *results, NSURL *cacheDirectory) {
	NSMutableSet<NSString *> *names = [NSMutableSet set];
	NSString *directoryPath = cacheDirectory.path.stringByStandardizingPath;
	if (directoryPath.length == 0) return names;
	for (MADDataResult *result in results) {
		NSString *identifier = result.identifier;
		NSURL *mapURL = result.columnMapURL;
		if (identifier.length == 0 || mapURL == nil) continue;
		NSString *mapDirectory = mapURL.URLByDeletingLastPathComponent.path.stringByStandardizingPath;
		if (![mapDirectory isEqualToString: directoryPath]) continue;
		NSString *expected = [identifier stringByAppendingPathExtension:@"mdcache"];
		if (![mapURL.lastPathComponent isEqualToString: expected]) continue;
		[names addObject: expected];
	}
	return names;
}

BOOL MADPublicationCacheHasRetainedModernGeneration(id<MADDocumentDataProtocol> document) {
	return MADPublicationCacheHasRetainedModernGenerationIgnoring(document, nil);
}

BOOL MADPublicationCacheHasRetainedModernGenerationIgnoring(id<MADDocumentDataProtocol> document,
																							  NSSet<NSString *> *ignoredFileNames) {
	NSURL *directory = MADReceiptCacheDirectory(document);
	NSString *stableName = document.urlDataTableCache.lastPathComponent;
	NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath: directory.path error: NULL];
	for (NSString *name in names) {
		if ([name.pathExtension isEqualToString: @"mdcache"] &&
			(stableName.length == 0 || ![name isEqualToString: stableName]) &&
			![ignoredFileNames containsObject: name]) {
			return YES;
		}
	}
	return NO;
}

/// A pre-receipt cache cannot identify the parameter values its rows were
/// computed from.  A document that declares parameters is refused rather than
/// reading an unverifiable legacy result as if it were the current binding.
static MADPublicationReceiptState MADReceiptLegacyCacheState(id<MADDocumentDataProtocol> document,
															 NSError **error) {
	NSArray<MADQLParameterDeclaration *> *declarations = nil;
	NSError *declarationError = nil;
	if (!MADPublicationParameterDeclarationsForDocument(document, &declarations, NULL, &declarationError)) {
		if (error) *error = declarationError;
		return MADPublicationReceiptStateInvalid;
	}
	if (declarations.count > 0) {
		if (error) *error = MADReceiptUnsupportedError(
			@"This document declares parameters, but its cache has no version-2 generation receipt; refresh the document under this build.");
		return MADPublicationReceiptStateInvalid;
	}
	return MADPublicationReceiptStateLegacy;
}

MADPublicationReceiptState MADPublicationReadReceiptWithParameters(
		id<MADDocumentDataProtocol> document,
		NSDictionary<NSString *, id> *parameterValues,
		NSDictionary<NSString *, id> **manifestOut,
		NSError **error) {
	if (manifestOut != NULL) *manifestOut = nil;
	NSError *privacyError = nil;
	if (!MADReceiptPrepareExistingCacheDirectory(document, &privacyError)) {
		if (error) *error = privacyError;
		return MADPublicationReceiptStateInvalid;
	}
	NSURL *manifestURL = MADReceiptManifestURL(document);
	if (manifestURL != nil && !MADReceiptPrepareManagedFileURL(manifestURL, NO, error)) {
		return MADPublicationReceiptStateInvalid;
	}
	BOOL exists = manifestURL != nil && [[NSFileManager defaultManager] fileExistsAtPath: manifestURL.path];
	if (!exists) {
		BOOL markerExists = NO;
		NSDictionary *marker = MADPublicationReadFormatMarker(document, &markerExists, error);
		if (markerExists) {
			if (marker == nil) {
				if (error && *error == nil) *error = MADReceiptError(
					@"The cache has an interrupted publication with no receipt; refresh the document.");
				return MADPublicationReceiptStateInvalid;
			}
			NSString *state = marker[@"state"];
			if ([state isEqualToString: @"committed"]) {
				if (error) *error = MADReceiptError(@"The cache is a modern publication but its receipt is missing; refresh the document.");
				return MADPublicationReceiptStateInvalid;
			}
			if ([state isEqualToString: @"pending"] &&
				[marker[@"previousFormat"] isEqualToString: @"legacy"]) {
				id previousDigest = marker[@"previousStableSha256"];
				if (![previousDigest isKindOfClass: [NSString class]] ||
					!MADReceiptIsLowerHex64(previousDigest)) {
					if (error) *error = MADReceiptError(
						@"The publication-format marker has an invalid prior stable-map digest.");
					return MADPublicationReceiptStateInvalid;
				}
				NSString *currentDigest = MADPublicationFileSHA256(document.urlDataTableCache);
				if (currentDigest != nil && [currentDigest isEqualToString: previousDigest]) {
					return MADReceiptLegacyCacheState(document, error);
				}
			}
			if (error) *error = MADReceiptError(
				@"The cache has an interrupted publication with no receipt; refresh the document.");
			return MADPublicationReceiptStateInvalid;
		}
		if (MADPublicationCacheHasRetainedModernGeneration(document)) {
			if (error) *error = MADReceiptError(
				@"The cache has modern retained generations but no receipt; refresh the document.");
			return MADPublicationReceiptStateInvalid;
		}
		return MADReceiptLegacyCacheState(document, error);
	}
	NSData *data = [NSData dataWithContentsOfURL: manifestURL options: 0 error: NULL];
	if (data == nil) {
		if (error) *error = MADReceiptError(@"The generation receipt cannot be read; check its permissions.");
		return MADPublicationReceiptStateInvalid;
	}
	if (!MADReceiptJSONDataNumberTokensAreIntegral(data)) {
		if (error) *error = MADReceiptUnsupportedError(@"The generation receipt contains a non-integer JSON number; refresh it under this build.");
		return MADPublicationReceiptStateInvalid;
	}
	id object = nil;
	@try {
		object = [NSJSONSerialization JSONObjectWithData: data options: 0 error: NULL];
	} @catch (__unused NSException *exception) {
		object = nil;
	}
	if (![object isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADReceiptError(@"The generation receipt is malformed or truncated; refresh the document.");
		return MADPublicationReceiptStateInvalid;
	}
	NSDictionary *manifest = object;
	long long version = 0;
	id versionValue = manifest[@"version"];
	if (!MADReceiptJSONInteger(versionValue, &version) || (version != 1 && version != 2)) {
		if (error) *error = MADReceiptUnsupportedError(@"The generation receipt uses an unsupported version; refresh it under this build.");
		return MADPublicationReceiptStateInvalid;
	}
	if (!MADReceiptValidateDocument(document, manifest, parameterValues, YES, nil, error)) {
		return MADPublicationReceiptStateInvalid;
	}
	if (manifestOut != NULL) *manifestOut = manifest;
	return MADPublicationReceiptStateValid;
}

BOOL MADPublicationParseLegacyReceiptDataForRestamp(
		NSData *data,
		NSDictionary<NSString *, id> **manifestOut,
		NSError **error) {
	if (manifestOut != NULL) *manifestOut = nil;
	if (![data isKindOfClass:[NSData class]] || data.length == 0) {
		if (error) *error = MADReceiptError(@"The generation receipt is missing or empty.");
		return NO;
	}
	if (!MADReceiptJSONDataNumberTokensAreIntegral(data)) {
		if (error) *error = MADReceiptUnsupportedError(@"The generation receipt contains a non-integer JSON number; refresh it under this build.");
		return NO;
	}
	id object = nil;
	@try {
		object = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
	} @catch (__unused NSException *exception) {
		object = nil;
	}
	if (![object isKindOfClass:[NSDictionary class]]) {
		if (error) *error = MADReceiptError(@"The generation receipt is malformed or truncated; refresh the document.");
		return NO;
	}
	if (manifestOut != NULL) *manifestOut = object;
	return YES;
}

BOOL MADPublicationValidateLegacyRestampCandidate(
		id<MADDocumentDataProtocol> document,
		NSDictionary<NSString *, id> *manifest,
		NSDictionary<NSString *, id> *parameterValues,
		NSString *candidateDefinitionSha256,
		NSError **error) {
	if (document == nil || ![manifest isKindOfClass:[NSDictionary class]]) {
		if (error) *error = MADReceiptError(@"The generation receipt has no readable manifest.");
		return NO;
	}
	long long version = 0;
	id versionValue = manifest[@"version"];
	if (!MADReceiptJSONInteger(versionValue, &version) || (version != 1 && version != 2)) {
		if (error) *error = MADReceiptUnsupportedError(@"The generation receipt uses an unsupported version; refresh it under this build.");
		return NO;
	}
	if (!MADReceiptIsLowerHex64(candidateDefinitionSha256)) {
		if (error) *error = MADReceiptError(@"The saved definition fingerprint is unavailable.");
		return NO;
	}
	return MADReceiptValidateDocument(document, manifest, parameterValues ?: @{}, YES,
									 candidateDefinitionSha256, error);
}

MADPublicationReceiptState MADPublicationReadReceipt(id<MADDocumentDataProtocol> document,
													 NSDictionary<NSString *, id> **manifestOut,
													 NSError **error) {
	if (manifestOut != NULL) *manifestOut = nil;
	NSError *privacyError = nil;
	if (!MADReceiptPrepareExistingCacheDirectory(document, &privacyError)) {
		if (error) *error = privacyError;
		return MADPublicationReceiptStateInvalid;
	}
	NSURL *manifestURL = MADReceiptManifestURL(document);
	if (manifestURL != nil && !MADReceiptPrepareManagedFileURL(manifestURL, NO, error)) {
		return MADPublicationReceiptStateInvalid;
	}
	BOOL exists = manifestURL != nil && [[NSFileManager defaultManager] fileExistsAtPath: manifestURL.path];
	if (!exists) {
		BOOL markerExists = NO;
		NSDictionary *marker = MADPublicationReadFormatMarker(document, &markerExists, error);
		if (markerExists) {
			if (marker == nil) {
				if (error && *error == nil) *error = MADReceiptError(
					@"The cache has an interrupted publication with no receipt; refresh the document.");
				return MADPublicationReceiptStateInvalid;
			}
			NSString *state = marker[@"state"];
			if ([state isEqualToString: @"committed"]) {
				if (error) *error = MADReceiptError(@"The cache is a modern publication but its receipt is missing; refresh the document.");
				return MADPublicationReceiptStateInvalid;
			}
			if ([state isEqualToString: @"pending"] &&
				[marker[@"previousFormat"] isEqualToString: @"legacy"]) {
				id previousDigest = marker[@"previousStableSha256"];
				if (![previousDigest isKindOfClass: [NSString class]] ||
					!MADReceiptIsLowerHex64(previousDigest)) {
					if (error) *error = MADReceiptError(
						@"The publication-format marker has an invalid prior stable-map digest.");
					return MADPublicationReceiptStateInvalid;
				}
				NSString *currentDigest = MADPublicationFileSHA256(document.urlDataTableCache);
				if (currentDigest != nil && [currentDigest isEqualToString: previousDigest]) {
					return MADReceiptLegacyCacheState(document, error);
				}
			}
			if (error) *error = MADReceiptError(
				@"The cache has an interrupted publication with no receipt; refresh the document.");
			return MADPublicationReceiptStateInvalid;
		}
		if (MADPublicationCacheHasRetainedModernGeneration(document)) {
			if (error) *error = MADReceiptError(
				@"The cache has modern retained generations but no receipt; refresh the document.");
			return MADPublicationReceiptStateInvalid;
		}
		return MADReceiptLegacyCacheState(document, error);
	}
	NSData *data = [NSData dataWithContentsOfURL: manifestURL options: 0 error: NULL];
	if (data == nil) {
		if (error) *error = MADReceiptError(@"The generation receipt cannot be read; check its permissions.");
		return MADPublicationReceiptStateInvalid;
	}
	if (!MADReceiptJSONDataNumberTokensAreIntegral(data)) {
		if (error) *error = MADReceiptUnsupportedError(@"The generation receipt contains a non-integer JSON number; refresh it under this build.");
		return MADPublicationReceiptStateInvalid;
	}
	id object = nil;
	@try {
		object = [NSJSONSerialization JSONObjectWithData: data options: 0 error: NULL];
	} @catch (__unused NSException *exception) {
		object = nil;
	}
	if (![object isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADReceiptError(@"The generation receipt is malformed or truncated; refresh the document.");
		return MADPublicationReceiptStateInvalid;
	}
	NSDictionary *manifest = object;
	long long version = 0;
	id versionValue = manifest[@"version"];
	if (!MADReceiptJSONInteger(versionValue, &version) || (version != 1 && version != 2)) {
		if (error) *error = MADReceiptUnsupportedError(@"The generation receipt uses an unsupported version; refresh it under this build.");
		return MADPublicationReceiptStateInvalid;
	}
	if (!MADReceiptValidateDocument(document, manifest, nil, NO, nil, error)) {
		return MADPublicationReceiptStateInvalid;
	}
	if (manifestOut != NULL) *manifestOut = manifest;
	return MADPublicationReceiptStateValid;
}

#pragma mark - Generation helpers

NSArray<NSString *> *MADPublicationManifestGenerationTokens(NSDictionary *manifest) {
	NSMutableArray<NSString *> *tokens = [NSMutableArray array];
	if ([manifest[@"generation"] isKindOfClass: [NSString class]]) [tokens addObject: manifest[@"generation"]];
	NSDictionary *nodes = manifest[@"nodes"];
	if ([nodes isKindOfClass: [NSDictionary class]]) {
		for (NSString *key in [nodes.allKeys sortedArrayUsingSelector: @selector(compare:)]) {
			NSString *token = nodes[key][@"generation"];
			if ([token isKindOfClass: [NSString class]]) [tokens addObject: token];
		}
	}
	return tokens;
}

NSURL *MADPublicationColumnMapURLForGeneration(NSDictionary *manifest,
											   id<MADDocumentDataProtocol> document,
											   NSString *generation) {
	NSURL *cacheDirectory = MADReceiptCacheDirectory(document);
	if ([manifest[@"generation"] isEqualToString: generation]) {
		NSString *file = manifest[@"columnMapFile"];
		return file.length > 0 ? [cacheDirectory URLByAppendingPathComponent: file] : nil;
	}
	NSDictionary *nodes = manifest[@"nodes"];
	if ([nodes isKindOfClass: [NSDictionary class]]) {
		for (NSString *key in nodes) {
			NSDictionary *node = nodes[key];
			if (![node[@"generation"] isEqualToString: generation]) continue;
			NSString *file = node[@"columnMapFile"];
			return file.length > 0 ? [cacheDirectory URLByAppendingPathComponent: file] : nil;
		}
	}
	return nil;
}

int64_t MADPublicationQueryIdentifierForGeneration(NSDictionary *manifest, NSString *generation) {
	if ([manifest[@"generation"] isEqualToString: generation]) return 0;
	NSDictionary *nodes = manifest[@"nodes"];
	if ([nodes isKindOfClass: [NSDictionary class]]) {
		for (NSString *key in nodes) {
			if ([nodes[key][@"generation"] isEqualToString: generation]) return key.longLongValue;
		}
	}
	return 0;
}

static BOOL MADReceiptVerifyRetainedRows(NSDictionary *manifest,
										 NSString *generation,
										 id<MADDocumentDataProtocol> document,
										 NSError **error) {
	NSDictionary *entry = nil;
	if ([manifest[@"generation"] isEqualToString: generation]) {
		entry = manifest;
	} else {
		NSDictionary *nodes = manifest[@"nodes"];
		if ([nodes isKindOfClass: [NSDictionary class]]) {
			for (NSString *key in nodes) {
				if ([nodes[key][@"generation"] isEqualToString: generation]) { entry = nodes[key]; break; }
			}
		}
	}
	if (entry == nil) return YES;
	NSNumber *rowCount = entry[@"rowCount"];
	NSString *rowFile = entry[@"rowFile"];
	if (rowCount.integerValue <= 0 || rowFile.length == 0) return YES;
	NSURL *url = [MADReceiptCacheDirectory(document) URLByAppendingPathComponent: rowFile];
	if (!MADReceiptPrepareManagedFileURL(url, NO, error)) return NO;
	NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath: url.path error: NULL];
	if (attributes != nil && [attributes[NSFileSize] unsignedLongLongValue] > 0) return YES;
	if (error) *error = MADReceiptError([NSString stringWithFormat:
		@"The retained generation '%@' is missing its row database.", generation]);
	return NO;
}

BOOL MADPublicationVerifyGeneration(NSDictionary *manifest,
									id<MADDocumentDataProtocol> document,
									NSString *generation,
									NSDictionary<NSString *, id> *parameterValues,
									NSError **error) {
	if (manifest == nil) {
		if (error) *error = MADReceiptError(
			@"The document has no verification manifest; refresh it once under this build.");
		return NO;
	}
	BOOL known = NO;
	for (NSString *token in MADPublicationManifestGenerationTokens(manifest)) {
		if ([token isEqualToString: generation]) { known = YES; break; }
	}
	if (!known) {
		if (error) *error = MADReceiptError([NSString stringWithFormat: @"The generation '%@' is not available.", generation]);
		return NO;
	}
	NSString *expected = manifest[@"definitionSha256"];
	NSString *actual = MADPublicationDocumentFingerprint(MADReceiptDocumentURL(document), error);
	if (actual == nil) return NO;
	if (expected.length > 0 && ![expected isEqualToString: actual]) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_STALE",
			@"The document definition changed after this generation was published; refresh it.",
			@"result", nil, nil);
		return NO;
	}
	NSURL *mapURL = MADPublicationColumnMapURLForGeneration(manifest, document, generation);
	if (mapURL == nil || ![[NSFileManager defaultManager] fileExistsAtPath: mapURL.path]) {
		if (error) *error = MADReceiptError([NSString stringWithFormat:
			@"The retained generation '%@' is missing.", generation]);
		return NO;
	}
	if (!MADReceiptPrepareManagedFileURL(mapURL, NO, error)) return NO;
	if (!MADReceiptVerifyRetainedRows(manifest, generation, document, error)) return NO;
	if (!MADReceiptValidateDocumentParameters(document, manifest, parameterValues ?: @{}, YES, error)) {
		return NO;
	}
	return YES;
}

BOOL MADPublicationInstallGeneration(id<MADDocumentDataProtocol> document,
									 NSDictionary *manifest,
									 NSString *generation,
									 NSError **error) {
	NSURL *mapURL = MADPublicationColumnMapURLForGeneration(manifest, document, generation);
	if (mapURL == nil) {
		if (error) *error = MADReceiptError(@"No retained map names that generation.");
		return NO;
	}
	if (![document respondsToSelector: @selector(loadResultFromColumnMapURL:error:)] ||
		![document respondsToSelector: @selector(installResult:forQueryIdentifier:isRoot:error:)]) {
		if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
			@"This document cannot read a published generation; refresh it under a current build.",
			@"result", nil, nil);
		return NO;
	}
	id reader = (id)document;
	int64_t queryIdentifier = MADPublicationQueryIdentifierForGeneration(manifest, generation);
	MADDataResult *result = nil;
	if ([reader respondsToSelector: @selector(loadResultFromColumnMapURL:queryIdentifier:error:)]) {
		result = [(id<MADPublicationQueryIdentifierLoading>)reader loadResultFromColumnMapURL: mapURL
																			queryIdentifier: queryIdentifier
																					  error: error];
	} else {
		result = [reader loadResultFromColumnMapURL: mapURL error: error];
	}
	if (result == nil) return NO;
	return [reader installResult: result
			   forQueryIdentifier: queryIdentifier
						   isRoot: queryIdentifier == 0
							  error: error];
}
