//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADReceiptV3Tests.m
//  MADTests
//
//  Permanent production coverage for the R1.0D2A receipt v3 metadata
//  infrastructure, exercising the committed D1.5 conformance corpus directly.
//  The shared test case body is mirrored with Linux/Tests and
//  Windows/Engine/Tests.
//

#import <XCTest/XCTest.h>

#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#if defined(_WIN32)
#include <windows.h>
#else
#include <sys/resource.h>
#include <time.h>
#endif

static NSString *MADXCTFormatMessage(const char *format, ...) __attribute__((format(printf, 1, 2)));
static NSString *MADXCTFormatMessage(const char *format, ...) {
	va_list args;
	va_start(args, format);
	va_list copy;
	va_copy(copy, args);
	int length = vsnprintf(NULL, 0, format, copy);
	va_end(copy);
	if (length < 0) {
		va_end(args);
		return @"";
	}
	char *buffer = (char *)malloc((size_t)length + 1);
	if (buffer == NULL) {
		va_end(args);
		return @"";
	}
	vsnprintf(buffer, (size_t)length + 1, format, args);
	va_end(args);
	NSString *message = [NSString stringWithUTF8String:buffer];
	free(buffer);
	return message ?: @"";
}

#define MAD_PASS(expression, format, ...) \
	do { \
		if (!(expression)) { \
			XCTFail(@"%s:%d: %@", __FILE__, __LINE__, MADXCTFormatMessage(format, ##__VA_ARGS__)); \
		} \
	} while (0)

#define MAD_PASS_EQUAL(expression, expected, format, ...) \
	do { \
		id _madGot = (expression); \
		id _madExpected = (expected); \
		BOOL _madEqual = (_madGot == _madExpected || (_madGot != nil && [_madGot isEqual:_madExpected])); \
		if (!_madEqual) { \
			XCTFail(@"%s:%d: %@ (got %@ expected %@)", __FILE__, __LINE__, MADXCTFormatMessage(format, ##__VA_ARGS__), _madGot, _madExpected); \
		} \
	} while (0)

#import <Foundation/Foundation.h>
#import <dispatch/dispatch.h>
#import <MAD/MADReceiptV3.h>
#if defined(MAD_TEST_HOOKS)
#import <MAD/MADReceiptV3Writer.h>
#endif
#import <MAD/MADReceiptV3JSON.h>
#import <MAD/MADPublicationReceipt.h>
#import <MAD/MADHeadlessDocument.h>
#import <MADFoundation/MADSHA256.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADPrivateStorage.h>

// BEGIN SHARED BODY

static id MADRTAutorelease(id object) {
#if __has_feature(objc_arc)
	return object;
#else
	return [object autorelease];
#endif
}

static id MADRTRetain(id object) {
#if __has_feature(objc_arc)
	return object;
#else
	return [object retain];
#endif
}

static void MADRTRelease(id object) {
#if !__has_feature(objc_arc)
	[object release];
#else
	(void)object;
#endif
}

static const char *MADRTCString(NSString *string) {
	return string != nil ? string.UTF8String : "(nil)";
}

static NSString *MADRTFixtureRoot(void) {
	NSString *directory = [@(__FILE__) stringByDeletingLastPathComponent];
	for (int depth = 0; depth < 10 && directory.length > 0; depth++) {
		NSString *candidate = [[directory stringByAppendingPathComponent:@"scripts"]
			stringByAppendingPathComponent:@"conformance/fixtures/receipt-v3/cases.json"];
		if ([[NSFileManager defaultManager] fileExistsAtPath:candidate]) return directory;
		NSString *parent = [directory stringByDeletingLastPathComponent];
		if (parent == nil || [parent isEqualToString:directory]) break;
		directory = parent;
	}
	return nil;
}

static NSString *MADRTFixtureAbsolutePath(NSString *relative) {
	NSString *root = MADRTFixtureRoot();
	if (root == nil) return nil;
	return [[root stringByAppendingPathComponent:@"scripts/conformance/fixtures/receipt-v3"]
		stringByAppendingPathComponent:relative];
}

static NSData *MADRTFixtureData(NSString *relative) {
	NSString *path = MADRTFixtureAbsolutePath(relative);
	if (path == nil) return nil;
	return [NSData dataWithContentsOfFile:path];
}

static id MADRTJSONFromData(NSData *data) {
	if (data == nil) return nil;
	id value = nil;
	@try {
		value = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
	} @catch (__unused NSException *exception) {
		value = nil;
	}
	return value;
}

static id MADRTFixtureJSON(NSString *relative) {
	return MADRTJSONFromData(MADRTFixtureData(relative));
}

static NSData *MADRTBase64(NSString *text) {
	if (![text isKindOfClass:[NSString class]]) return nil;
	return MADRTAutorelease([[NSData alloc] initWithBase64EncodedString:text options:0]);
}

static NSString *MADRTSHA256Hex(NSData *data) {
	if (data == nil) return nil;
	return [MADSHA256 hexStringForDigest:[MADSHA256 digestOfData:data]];
}

static NSString *MADRTStringValue(id value) {
	return [value isKindOfClass:[NSString class]] ? (NSString *)value : nil;
}

static NSNumber *MADRTNumberValue(id value) {
	return [value isKindOfClass:[NSNumber class]] ? (NSNumber *)value : nil;
}

static NSArray *MADRTArrayValue(id value) {
	return [value isKindOfClass:[NSArray class]] ? (NSArray *)value : nil;
}

static NSDictionary *MADRTDictionaryValue(id value) {
	return [value isKindOfClass:[NSDictionary class]] ? (NSDictionary *)value : nil;
}

static NSData *MADRTUTF8(NSString *string) {
	return [string dataUsingEncoding:NSUTF8StringEncoding];
}

/// Replaces the first exact byte occurrence of `oldBytes` with `newBytes`.
/// Returns nil when the needle is absent.
static NSData *MADRTReplaceBytesOnce(NSData *source, NSData *oldBytes, NSData *newBytes) {
	if (source == nil || oldBytes.length == 0 || newBytes == nil) return nil;
	const uint8_t *bytes = source.bytes;
	NSUInteger length = source.length;
	const uint8_t *needle = oldBytes.bytes;
	NSUInteger needleLength = oldBytes.length;
	if (needleLength > length) return nil;
	for (NSUInteger i = 0; i + needleLength <= length; i++) {
		if (memcmp(bytes + i, needle, needleLength) == 0) {
			NSMutableData *result = [NSMutableData dataWithCapacity:length - needleLength + newBytes.length];
			[result appendBytes:bytes length:i];
			[result appendData:newBytes];
			[result appendBytes:bytes + i + needleLength length:length - i - needleLength];
			return [result copy];
		}
	}
	return nil;
}

static NSData *MADRTReplaceStringOnce(NSData *source, NSString *oldString, NSString *newString) {
	return MADRTReplaceBytesOnce(source, MADRTUTF8(oldString), MADRTUTF8(newString));
}

static BOOL MADRTDataEndsWith(NSData *data, const char *suffix, NSUInteger length) {
	if (data.length < length || length == 0) return NO;
	const uint8_t *bytes = data.bytes;
	for (NSUInteger i = 0; i < length; i++) {
		if (bytes[data.length - length + i] != (uint8_t)suffix[i]) return NO;
	}
	return YES;
}

static id MADRTNullArgument(void) { return (id)NULL; }

static NSDictionary *MADRTMergeFacts(NSDictionary *base, id override) {
	if (override == nil || override == [NSNull null]) return base;
	if (![override isKindOfClass:[NSDictionary class]]) return override;
	if (![base isKindOfClass:[NSDictionary class]]) return override;
	NSDictionary *overrideDictionary = (NSDictionary *)override;
	if (overrideDictionary.count == 0) return base;
	NSMutableDictionary *merged = [NSMutableDictionary dictionaryWithDictionary:base];
	for (NSString *key in overrideDictionary) {
		id overrideValue = overrideDictionary[key];
		id baseValue = merged[key];
		if ([overrideValue isKindOfClass:[NSDictionary class]] && [baseValue isKindOfClass:[NSDictionary class]]) {
			merged[key] = MADRTMergeFacts(baseValue, overrideValue);
		} else {
			merged[key] = overrideValue;
		}
	}
	return [merged copy];
}

static MADReceiptV3Source *MADRTBuildSource(NSDictionary *source) {
	if (![source isKindOfClass:[NSDictionary class]]) return nil;
	NSDictionary *identity = MADRTDictionaryValue(source[@"identity"]);
	NSString *driver = MADRTStringValue(source[@"driver"]);
	NSString *scheme = MADRTStringValue(identity[@"scheme"]);
	NSString *algorithm = MADRTStringValue(identity[@"algorithm"]);
	NSString *keyId = MADRTStringValue(identity[@"keyId"]);
	NSString *digest = MADRTStringValue(identity[@"digest"]);
	if (driver == nil || scheme == nil || algorithm == nil || keyId == nil || digest == nil) return nil;
	return MADRTAutorelease([[MADReceiptV3Source alloc] initWithDriver:driver
														identityScheme:scheme
													 identityAlgorithm:algorithm
														  identityKeyId:keyId
														 identityDigest:digest]);
}

static MADReceiptV3Fingerprint *MADRTBuildFingerprint(NSDictionary *fingerprint) {
	if (![fingerprint isKindOfClass:[NSDictionary class]]) return nil;
	NSString *scheme = MADRTStringValue(fingerprint[@"scheme"]);
	NSString *algorithm = MADRTStringValue(fingerprint[@"algorithm"]);
	NSString *keyId = MADRTStringValue(fingerprint[@"keyId"]);
	NSString *digest = MADRTStringValue(fingerprint[@"digest"]);
	if (scheme == nil || algorithm == nil || keyId == nil || digest == nil) return nil;
	return MADRTAutorelease([[MADReceiptV3Fingerprint alloc] initWithScheme:scheme
																  algorithm:algorithm
																	  keyId:keyId
																	 digest:digest]);
}

static MADReceiptV3MapMarker *MADRTBuildMarkerFromFact(NSDictionary *fact) {
	if (![fact isKindOfClass:[NSDictionary class]]) return nil;
	NSString *schema = MADRTStringValue(fact[@"schema"]);
	NSString *publicationId = MADRTStringValue(fact[@"publicationId"]);
	NSString *entryGeneration = MADRTStringValue(fact[@"entryGeneration"]);
	NSString *queryIdentifier = MADRTStringValue(fact[@"queryIdentifier"]);
	NSNumber *version = MADRTNumberValue(fact[@"receiptVersion"]);
	if (schema == nil || publicationId == nil || entryGeneration == nil ||
		queryIdentifier == nil || version == nil || MADNumberIsBoolean(version)) {
		return nil;
	}
	return MADRTAutorelease([[MADReceiptV3MapMarker alloc] initWithSchema:schema
															publicationId:publicationId
														  entryGeneration:entryGeneration
														  queryIdentifier:queryIdentifier
														   receiptVersion:[version integerValue]]);
}

static MADReceiptV3MapObservation *MADRTObservationFromFact(NSDictionary *fact) {
	if (![fact isKindOfClass:[NSDictionary class]]) return nil;
	id markerFact = fact[@"marker"];
	MADReceiptV3MapMarkerState state = MADReceiptV3MapMarkerStateAbsent;
	MADReceiptV3MapMarker *marker = nil;
	if (markerFact != nil && markerFact != [NSNull null]) {
		marker = MADRTBuildMarkerFromFact(markerFact);
		state = marker != nil ? MADReceiptV3MapMarkerStatePresent : MADReceiptV3MapMarkerStateMalformed;
	}
	NSString *sha256 = MADRTStringValue(fact[@"columnMapSha256"]);
	NSNumber *bytesValue = MADRTNumberValue(fact[@"columnMapBytes"]);
	NSNumber *bytes = bytesValue != nil ?
		[NSNumber numberWithUnsignedLongLong:[bytesValue unsignedLongLongValue]] : nil;
	return MADRTAutorelease([[MADReceiptV3MapObservation alloc] initWithMarkerState:state
																			 marker:marker
															observedColumnMapSha256:sha256
															 observedColumnMapBytes:bytes]);
}

static MADReceiptV3Expectations *MADRTMakeExpectations(
		NSString *definitionDigest, NSString *contextKeyId, NSString *contextBinding,
		NSArray<MADReceiptV3Source *> *sources, NSArray<NSString *> *nodeIdentifiers,
		NSNumber *parameterDeclared, NSString *declarationDigest,
		MADReceiptV3Fingerprint *fingerprint,
		NSDictionary<NSString *, MADReceiptV3MapObservation *> *observations,
		MADReceiptV3MapMarker *auxiliaryMarker, NSString *documentRevision) {
	return MADRTAutorelease([[MADReceiptV3Expectations alloc]
		initWithExecutionDefinitionDigest:definitionDigest
					 executionContextKeyId:contextKeyId
				  executionContextBinding:contextBinding
						   expectedSources:sources
					requiredNodeIdentifiers:nodeIdentifiers
						  parameterDeclared:parameterDeclared
			   parameterDeclarationDigest:declarationDigest
			   parameterValueFingerprint:fingerprint
						   mapObservations:observations
				 auxiliaryStableMapMarker:auxiliaryMarker
				currentDocumentRevision:documentRevision]);
}

static MADReceiptV3Expectations *MADRTExpectationsFromFacts(NSDictionary *facts, NSString *rootGeneration) {
	NSDictionary *document = MADRTDictionaryValue(facts[@"currentDocument"]) ?: @{};
	NSString *definitionDigest = MADRTStringValue(document[@"executionDefinitionDigest"]);
	NSString *contextBinding = MADRTStringValue(facts[@"executionContextBinding"]);
	NSArray *factSources = MADRTArrayValue(facts[@"sources"]);
	NSMutableArray<MADReceiptV3Source *> *sources = nil;
	if (factSources != nil) {
		sources = [NSMutableArray arrayWithCapacity:factSources.count];
		for (id item in factSources) {
			MADReceiptV3Source *source = MADRTBuildSource(item);
			if (source == nil) {
				sources = nil;
				break;
			}
			[sources addObject:source];
		}
	}
	NSDictionary *plan = MADRTDictionaryValue(facts[@"executionPlan"]);
	NSArray<NSString *> *nodeIdentifiers = plan != nil ?
		MADRTArrayValue(plan[@"requiredNodeIdentifiers"]) : nil;
	id declaredRaw = facts[@"parameterDeclared"];
	NSNumber *parameterDeclared = [declaredRaw isKindOfClass:[NSNumber class]] ?
		[NSNumber numberWithBool:[declaredRaw boolValue]] : nil;
	NSDictionary *parameterFact = MADRTDictionaryValue(facts[@"parameter"]);
	NSString *declarationDigest = parameterFact != nil ?
		MADRTStringValue(parameterFact[@"declarationDigest"]) : nil;
	MADReceiptV3Fingerprint *fingerprint = parameterFact != nil ?
		MADRTBuildFingerprint(MADRTDictionaryValue(parameterFact[@"valueFingerprint"])) : nil;
	NSDictionary *mapFacts = MADRTDictionaryValue(facts[@"mapFacts"]);
	NSMutableDictionary<NSString *, MADReceiptV3MapObservation *> *observations = nil;
	if (mapFacts != nil) {
		observations = [NSMutableDictionary dictionaryWithCapacity:mapFacts.count];
		for (NSString *generation in mapFacts) {
			MADReceiptV3MapObservation *observation = MADRTObservationFromFact(MADRTDictionaryValue(mapFacts[generation]));
			if (observation != nil) observations[generation] = observation;
		}
	}
	NSString *auxiliaryPublicationId = MADRTStringValue(facts[@"auxiliaryStableMapPublicationId"]);
	MADReceiptV3MapMarker *auxiliaryMarker = nil;
	if (auxiliaryPublicationId != nil) {
		NSString *generation = rootGeneration ?: @"00000000-0000-4000-8000-000000000000";
		auxiliaryMarker = MADRTAutorelease([[MADReceiptV3MapMarker alloc]
			initWithSchema:MADReceiptV3MapMarkerSchemaName
			 publicationId:auxiliaryPublicationId
		   entryGeneration:generation
		   queryIdentifier:@"0"
			receiptVersion:3]);
	}
	NSString *documentRevision = MADRTStringValue(document[@"documentRevisionSha256"]);
	return MADRTMakeExpectations(definitionDigest, nil, contextBinding,
		sources, nodeIdentifiers, parameterDeclared, declarationDigest, fingerprint,
		observations, auxiliaryMarker, documentRevision);
}

static NSString *MADRTReceiptRootGeneration(NSData *receiptData) {
	NSDictionary *dictionary = MADRTDictionaryValue(MADRTJSONFromData(receiptData));
	return MADRTStringValue(dictionary[@"generation"]);
}

static BOOL MADRTContainsWarning(NSArray<NSString *> *warnings, NSString *warning) {
	return warning != nil && [warnings containsObject:warning];
}

static MADReceiptV3FailureCategory MADRTCategoryForToken(NSString *token) {
	if ([token isEqualToString:@"malformed_receipt"]) return MADReceiptV3FailureCategoryMalformedReceipt;
	if ([token isEqualToString:@"inconsistent_metadata"]) return MADReceiptV3FailureCategoryInconsistentMetadata;
	if ([token isEqualToString:@"incomplete_publication"]) return MADReceiptV3FailureCategoryIncompletePublication;
	if ([token isEqualToString:@"unsupported_publication"]) return MADReceiptV3FailureCategoryUnsupportedPublication;
	if ([token isEqualToString:@"context_incompatible"]) return MADReceiptV3FailureCategoryContextIncompatible;
	if ([token isEqualToString:@"definition_incompatible"]) return MADReceiptV3FailureCategoryDefinitionIncompatible;
	return MADReceiptV3FailureCategoryNone;
}

static NSString *MADRTVerificationStateTokenForCategoryToken(NSString *token) {
	if ([token isEqualToString:@"malformed_receipt"]) return @"malformed_receipt";
	if ([token isEqualToString:@"inconsistent_metadata"]) return @"inconsistent_metadata";
	if ([token isEqualToString:@"incomplete_publication"]) return @"incomplete_publication";
	if ([token isEqualToString:@"unsupported_publication"]) return @"unsupported";
	if ([token isEqualToString:@"context_incompatible"]) return @"context_incompatible";
	if ([token isEqualToString:@"definition_incompatible"]) return @"definition_incompatible";
	return @"none";
}

#define MADRT_EXPECT_INVALID_ARGUMENT(statement, message) \
	do { \
		BOOL _madThrew = NO; \
		@try { statement; } \
		@catch (NSException *_madException) { \
			_madThrew = [_madException.name isEqualToString:NSInvalidArgumentException]; \
		} \
		MAD_PASS(_madThrew, "%s", (message)); \
	} while (0)

static void MADRTAssertNoPartialSuccess(MADReceiptV3ValidationResult *result, NSError *error,
										NSString *label) {
	MAD_PASS(result != nil, "%s: result object present", MADRTCString(label));
	if (result == nil) return;
	if (result.metadataValidated) {
		MAD_PASS(result.receipt != nil, "%s: validated result carries a receipt", MADRTCString(label));
		MAD_PASS(result.failureCategory == MADReceiptV3FailureCategoryNone,
				 "%s: validated result has no failure category", MADRTCString(label));
		MAD_PASS(error == nil, "%s: validated result has no error", MADRTCString(label));
	} else {
		MAD_PASS(result.receipt == nil, "%s: failed result has no receipt", MADRTCString(label));
		MAD_PASS(result.failureCategoryToken != nil || result.verificationState ==
				 MADReceiptV3VerificationStateVerificationEvidenceUnavailable,
				 "%s: failed result names a category or unavailable evidence", MADRTCString(label));
	}
}


static BOOL MADRTStringContainsSubstring(NSString *text, NSString *needle) {
	return text != nil && needle != nil && [text rangeOfString:needle].location != NSNotFound;
}

static void MADRTAssertNoSentinelInResult(NSString *sentinel, MADReceiptV3ValidationResult *result,
										  NSString *label) {
	if (result == nil || sentinel == nil) return;
	NSArray<NSString *> *texts = @[
		[result description] ?: @"",
		result.reasonToken ?: @"",
		result.failureCategoryToken ?: @"",
		result.verificationStateToken ?: @"",
		[result.warnings description] ?: @"",
	];
	for (NSString *text in texts) {
		MAD_PASS(!MADRTStringContainsSubstring(text, sentinel),
				 "%s: sentinel absent from validation result representation", MADRTCString(label));
	}
}

static void MADRTAssertNoSentinelInDiagnostics(NSString *sentinel, NSError *error,
		MADReceiptV3ValidationResult *result, NSString *label) {
	MAD_PASS(error != nil, "%s: diagnostic error present", MADRTCString(label));
	if (error != nil && sentinel != nil) {
		NSMutableArray<NSString *> *texts = [NSMutableArray array];
		[texts addObject:[error description] ?: @""];
		[texts addObject:[error localizedDescription] ?: @""];
		[texts addObject:[error.userInfo description] ?: @""];
		for (id key in error.userInfo) {
			[texts addObject:[key description] ?: @""];
			[texts addObject:[error.userInfo[key] description] ?: @""];
		}
		for (NSString *text in texts) {
			MAD_PASS(!MADRTStringContainsSubstring(text, sentinel),
					 "%s: sentinel absent from every NSError representation", MADRTCString(label));
		}
	}
	MADRTAssertNoSentinelInResult(sentinel, result, label);
}

static void MADRTExercisePrivacyCase(NSData *data, MADReceiptV3Expectations *expectations,
									 NSString *sentinelName, NSString *sentinelValue,
									 NSString *expectedReason, NSString *expectedCategoryToken,
									 NSString *expectedPath, NSString *label) {
	MAD_PASS(data != nil, "%s: mutation data constructed", MADRTCString(label));
	if (data == nil) return;
	NSError *parseError = nil;
	MAD_PASS(MADReceiptV3ParseReceipt(data, &parseError) == nil, "%s: parse refused", MADRTCString(label));
	MAD_PASS(parseError != nil, "%s: parse error present", MADRTCString(label));
	MAD_PASS_EQUAL(parseError.userInfo[MADReceiptV3ReasonErrorKey], expectedReason, "%s: parse reason", MADRTCString(label));
	MAD_PASS_EQUAL(parseError.userInfo[MADReceiptV3FailureCategoryErrorKey], expectedCategoryToken,
				   "%s: parse category", MADRTCString(label));
	MAD_PASS_EQUAL(parseError.userInfo[MADReceiptV3FieldPathErrorKey], expectedPath,
				   "%s: parse safe field path", MADRTCString(label));
	if (sentinelName != nil) MADRTAssertNoSentinelInDiagnostics(sentinelName, parseError, nil, label);
	if (sentinelValue != nil) MADRTAssertNoSentinelInDiagnostics(sentinelValue, parseError, nil, label);
	MAD_PASS(MADReceiptV3ParseReceipt(data, NULL) == nil, "%s: parse refused with error:NULL", MADRTCString(label));

	MADReceiptV3ValidationResult *result = nil;
	NSError *validationError = nil;
	BOOL ok = MADReceiptV3ValidateReceipt(data, expectations, &result, &validationError);
	MAD_PASS(!ok, "%s: validation refused", MADRTCString(label));
	MAD_PASS(result != nil && result.receipt == nil && !result.metadataValidated,
			 "%s: refused validation exposes no successful receipt", MADRTCString(label));
	MAD_PASS(result != nil && result.checkedFacts == MADReceiptV3CheckedFactsNone,
			 "%s: parse-time failure establishes no checked facts", MADRTCString(label));
	if (result != nil) {
		MAD_PASS_EQUAL(result.reasonToken, expectedReason, "%s: validation result reason", MADRTCString(label));
		MAD_PASS_EQUAL(result.failureCategoryToken, expectedCategoryToken,
					   "%s: validation result category", MADRTCString(label));
	}
	MAD_PASS(validationError != nil, "%s: validation error present", MADRTCString(label));
	if (validationError != nil) {
		MAD_PASS_EQUAL(validationError.userInfo[MADReceiptV3ReasonErrorKey], expectedReason,
					   "%s: validation error reason", MADRTCString(label));
		MAD_PASS_EQUAL(validationError.userInfo[MADReceiptV3FailureCategoryErrorKey], expectedCategoryToken,
					   "%s: validation error category", MADRTCString(label));
		MAD_PASS_EQUAL(validationError.userInfo[MADReceiptV3FieldPathErrorKey], expectedPath,
					   "%s: validation error safe field path", MADRTCString(label));
	}
	if (sentinelName != nil) MADRTAssertNoSentinelInDiagnostics(sentinelName, validationError, result, label);
	if (sentinelValue != nil) MADRTAssertNoSentinelInDiagnostics(sentinelValue, validationError, result, label);

	MADReceiptV3ValidationResult *nullErrorResult = nil;
	MAD_PASS(!MADReceiptV3ValidateReceipt(data, expectations, &nullErrorResult, NULL),
			 "%s: validation refused with error:NULL", MADRTCString(label));
	MAD_PASS(nullErrorResult != nil && nullErrorResult.receipt == nil && !nullErrorResult.metadataValidated,
			 "%s: error:NULL failure exposes no successful receipt", MADRTCString(label));
	if (nullErrorResult != nil) {
		MAD_PASS_EQUAL(nullErrorResult.reasonToken, expectedReason, "%s: error:NULL result reason", MADRTCString(label));
		MAD_PASS_EQUAL(nullErrorResult.failureCategoryToken, expectedCategoryToken,
					   "%s: error:NULL result category", MADRTCString(label));
		MAD_PASS(nullErrorResult.checkedFacts == MADReceiptV3CheckedFactsNone,
				 "%s: error:NULL parse-time failure establishes no checked facts", MADRTCString(label));
	}
	if (sentinelName != nil) MADRTAssertNoSentinelInResult(sentinelName, nullErrorResult, label);
	if (sentinelValue != nil) MADRTAssertNoSentinelInResult(sentinelValue, nullErrorResult, label);
	MAD_PASS(!MADReceiptV3ValidateReceipt(data, expectations, NULL, NULL),
			 "%s: validation refused with NULL result and error", MADRTCString(label));
}

static void MADRTAssertCheckedFactsExact(MADReceiptV3ValidationResult *result,
										 MADReceiptV3CheckedFacts expected,
										 NSString *label) {
	MAD_PASS(result != nil, "%s: validation result present", MADRTCString(label));
	if (result == nil) return;
	MAD_PASS(result.checkedFacts == expected,
			 "%s: exact checkedFacts (got %lu, expected %lu)", MADRTCString(label),
			 (unsigned long)result.checkedFacts, (unsigned long)expected);
}

static void MADRTExpectValidationFailure(NSData *data, MADReceiptV3Expectations *expectations,
										 MADReceiptV3CheckedFacts expectedFacts,
										 NSString *expectedCategoryToken, NSString *expectedReason,
										 NSString *label) {
	MADReceiptV3ValidationResult *result = nil;
	NSError *error = nil;
	MAD_PASS(!MADReceiptV3ValidateReceipt(data, expectations, &result, &error), "%s: refused", MADRTCString(label));
	MAD_PASS(result != nil, "%s: result present", MADRTCString(label));
	if (result != nil) {
		MAD_PASS(result.receipt == nil && !result.metadataValidated,
				 "%s: failed result exposes no receipt or metadataValidated", MADRTCString(label));
		MAD_PASS(result.failureCategoryToken == expectedCategoryToken ||
				 (result.failureCategoryToken != nil && expectedCategoryToken != nil &&
				  [result.failureCategoryToken isEqualToString:expectedCategoryToken]),
				 "%s: category token", MADRTCString(label));
		MAD_PASS(result.reasonToken != nil && [result.reasonToken isEqualToString:expectedReason],
				 "%s: reason token", MADRTCString(label));
		MAD_PASS(result.warnings.count == 0, "%s: no warnings on failure", MADRTCString(label));
		MADRTAssertCheckedFactsExact(result, expectedFacts, label);
	}
	MAD_PASS(error != nil, "%s: error supplied", MADRTCString(label));
	if (error != nil) {
		MAD_PASS_EQUAL(error.userInfo[MADReceiptV3ReasonErrorKey], expectedReason, "%s: error reason", MADRTCString(label));
		if (expectedCategoryToken != nil) {
			MAD_PASS_EQUAL(error.userInfo[MADReceiptV3FailureCategoryErrorKey], expectedCategoryToken,
						   "%s: error category", MADRTCString(label));
		} else {
			MAD_PASS(error.userInfo[MADReceiptV3FailureCategoryErrorKey] == nil,
					 "%s: evidence error has no failure category", MADRTCString(label));
		}
	}
	MADReceiptV3ValidationResult *nullErrorResult = nil;
	MAD_PASS(!MADReceiptV3ValidateReceipt(data, expectations, &nullErrorResult, NULL),
			 "%s: refused with error:NULL", MADRTCString(label));
	MAD_PASS(nullErrorResult != nil && nullErrorResult.receipt == nil && !nullErrorResult.metadataValidated,
			 "%s: error:NULL failed result exposes no receipt", MADRTCString(label));
	if (nullErrorResult != nil) {
		MAD_PASS_EQUAL(nullErrorResult.reasonToken, expectedReason, "%s: error:NULL reason", MADRTCString(label));
		MAD_PASS(nullErrorResult.failureCategoryToken == expectedCategoryToken ||
				 (nullErrorResult.failureCategoryToken != nil && expectedCategoryToken != nil &&
				  [nullErrorResult.failureCategoryToken isEqualToString:expectedCategoryToken]),
				 "%s: error:NULL category", MADRTCString(label));
		MADRTAssertCheckedFactsExact(nullErrorResult, expectedFacts, label);
	}
	MAD_PASS(!MADReceiptV3ValidateReceipt(data, expectations, NULL, NULL),
			 "%s: refused with NULL result and error", MADRTCString(label));
}

static void MADRTExpectValidationSuccess(NSData *data, MADReceiptV3Expectations *expectations,
										 MADReceiptV3CheckedFacts expectedFacts,
										 NSString *expectedWarning, NSString *label) {
	MADReceiptV3ValidationResult *result = nil;
	NSError *error = nil;
	MAD_PASS(MADReceiptV3ValidateReceipt(data, expectations, &result, &error), "%s: validated", MADRTCString(label));
	MAD_PASS(result != nil && result.receipt != nil && result.metadataValidated,
			 "%s: successful result carries receipt", MADRTCString(label));
	MAD_PASS(error == nil, "%s: no error on success", MADRTCString(label));
	if (result != nil) {
		MAD_PASS_EQUAL(result.failureCategoryToken, nil, "%s: no failure category", MADRTCString(label));
		MAD_PASS_EQUAL(result.reasonToken, nil, "%s: no failure reason", MADRTCString(label));
		if (expectedWarning != nil) {
			MAD_PASS(MADRTContainsWarning(result.warnings, expectedWarning), "%s: expected warning present", MADRTCString(label));
		} else {
			MAD_PASS(result.warnings.count == 0, "%s: no warnings", MADRTCString(label));
		}
		MADRTAssertCheckedFactsExact(result, expectedFacts, label);
	}
	MADReceiptV3ValidationResult *nullErrorResult = nil;
	MAD_PASS(MADReceiptV3ValidateReceipt(data, expectations, &nullErrorResult, NULL),
			 "%s: validated with error:NULL", MADRTCString(label));
	MAD_PASS(nullErrorResult != nil && nullErrorResult.receipt != nil && nullErrorResult.metadataValidated,
			 "%s: error:NULL success result", MADRTCString(label));
	if (nullErrorResult != nil) {
		MADRTAssertCheckedFactsExact(nullErrorResult, expectedFacts, label);
	}
}

#pragma mark - Token vocabulary

static void testTokenVocabularyAndErrorDomain(void) {
	MAD_PASS([MADReceiptV3ErrorDomain isEqualToString:@"com.everydayapps.mad.receiptv3"], "error domain token");
	MAD_PASS([MADReceiptV3MetadataDomainSeparator isEqualToString:@"MAD-RECEIPT-METADATA-V3\n"],
			 "metadata domain separator includes exactly one LF");
	MAD_PASS_EQUAL([MADReceiptV3MetadataDomainSeparator dataUsingEncoding:NSUTF8StringEncoding],
				   MADRTBase64(@"TUFELVJFQ0VJUFQtTUVUQURBVEEtVjMK"), "domain separator bytes");
	MAD_PASS([MADReceiptV3MapMarkerSchemaName isEqualToString:@"mad-publication-map-marker-v1"], "marker schema");

	MAD_PASS(MADReceiptV3FailureCategoryToken(MADReceiptV3FailureCategoryNone) == nil, "none has no token");
	MAD_PASS_EQUAL(MADReceiptV3FailureCategoryToken(MADReceiptV3FailureCategoryMalformedReceipt), @"malformed_receipt", "malformed token");
	MAD_PASS_EQUAL(MADReceiptV3FailureCategoryToken(MADReceiptV3FailureCategoryInconsistentMetadata), @"inconsistent_metadata", "inconsistent token");
	MAD_PASS_EQUAL(MADReceiptV3FailureCategoryToken(MADReceiptV3FailureCategoryIncompletePublication), @"incomplete_publication", "incomplete token");
	MAD_PASS_EQUAL(MADReceiptV3FailureCategoryToken(MADReceiptV3FailureCategoryUnsupportedPublication), @"unsupported_publication", "unsupported token");
	MAD_PASS_EQUAL(MADReceiptV3FailureCategoryToken(MADReceiptV3FailureCategoryContentDigestMismatch), @"content_digest_mismatch", "content digest token");
	MAD_PASS_EQUAL(MADReceiptV3FailureCategoryToken(MADReceiptV3FailureCategoryStructuralDamage), @"structural_damage", "structural token");
	MAD_PASS_EQUAL(MADReceiptV3FailureCategoryToken(MADReceiptV3FailureCategoryContextIncompatible), @"context_incompatible", "context token");
	MAD_PASS_EQUAL(MADReceiptV3FailureCategoryToken(MADReceiptV3FailureCategoryDefinitionIncompatible), @"definition_incompatible", "definition token");
	MAD_PASS_EQUAL(MADReceiptV3FailureCategoryToken(MADReceiptV3FailureCategoryUnverifiedHistorical), @"unverified_historical", "historical token");
	MAD_PASS_EQUAL(MADReceiptV3FailureCategoryToken(MADReceiptV3FailureCategoryCancelled), @"cancelled", "cancelled token");

	MAD_PASS_EQUAL(MADReceiptV3VerificationStateToken(MADReceiptV3VerificationStateDiscovered), @"discovered", "discovered");
	MAD_PASS_EQUAL(MADReceiptV3VerificationStateToken(MADReceiptV3VerificationStateMetadataValidated), @"metadata_validated", "metadata");
	MAD_PASS_EQUAL(MADReceiptV3VerificationStateToken(MADReceiptV3VerificationStateStructureValidated), @"structure_validated", "structure");
	MAD_PASS_EQUAL(MADReceiptV3VerificationStateToken(MADReceiptV3VerificationStateContentUnchecked), @"content_unchecked", "unchecked");
	MAD_PASS_EQUAL(MADReceiptV3VerificationStateToken(MADReceiptV3VerificationStateContentVerifying), @"content_verifying", "verifying");
	MAD_PASS_EQUAL(MADReceiptV3VerificationStateToken(MADReceiptV3VerificationStateContentVerified), @"content_verified", "verified");
	MAD_PASS_EQUAL(MADReceiptV3VerificationStateToken(MADReceiptV3VerificationStateContentInvalid), @"content_invalid", "invalid");
	MAD_PASS_EQUAL(MADReceiptV3VerificationStateToken(MADReceiptV3VerificationStateUnverifiedHistorical), @"unverified_historical", "historical");
	MAD_PASS_EQUAL(MADReceiptV3VerificationStateToken(MADReceiptV3VerificationStateUnsupported), @"unsupported", "unsupported");
	MAD_PASS_EQUAL(MADReceiptV3VerificationStateToken(MADReceiptV3VerificationStateContextIncompatible), @"context_incompatible", "context");
	MAD_PASS_EQUAL(MADReceiptV3VerificationStateToken(MADReceiptV3VerificationStateCancelled), @"cancelled", "cancelled");
	MAD_PASS_EQUAL(MADReceiptV3VerificationStateToken(MADReceiptV3VerificationStateMalformedReceipt), @"malformed_receipt", "malformed");
	MAD_PASS_EQUAL(MADReceiptV3VerificationStateToken(MADReceiptV3VerificationStateInconsistentMetadata), @"inconsistent_metadata", "inconsistent");
	MAD_PASS_EQUAL(MADReceiptV3VerificationStateToken(MADReceiptV3VerificationStateIncompletePublication), @"incomplete_publication", "incomplete");
	MAD_PASS_EQUAL(MADReceiptV3VerificationStateToken(MADReceiptV3VerificationStateDefinitionIncompatible), @"definition_incompatible", "definition");
	MAD_PASS_EQUAL(MADReceiptV3VerificationStateToken(MADReceiptV3VerificationStateVerificationEvidenceUnavailable), @"verification_evidence_unavailable", "evidence unavailable");
}

#pragma mark - Conformance: canonicalization vectors and framing

static BOOL MADRTIsLexicalReason(NSString *reason) {
	return [reason isEqualToString:@"invalid_json"] || [reason isEqualToString:@"invalid_utf8"] ||
		[reason isEqualToString:@"bom"] || [reason isEqualToString:@"duplicate_key"] ||
		[reason isEqualToString:@"invalid_unicode"];
}

static void testCanonicalizationVectors(void) {
	NSDictionary *manifest = MADRTDictionaryValue(MADRTFixtureJSON(@"cases.json"));
	MAD_PASS(manifest != nil, "conformance manifest loads");
	NSDictionary *vectorsDocument = MADRTDictionaryValue(MADRTFixtureJSON(@"canonicalization/vectors.json"));
	MAD_PASS(vectorsDocument != nil, "canonicalization vectors load");
	if (vectorsDocument == nil) return;

	NSString *domainText = MADRTStringValue(vectorsDocument[@"domainSeparatorUtf8"]);
	MAD_PASS_EQUAL(domainText, MADReceiptV3MetadataDomainSeparator, "vector domain separator matches production constant");
	NSString *domainHex = MADRTStringValue(vectorsDocument[@"domainSeparatorHex"]);
	NSData *domainBytes = [MADReceiptV3MetadataDomainSeparator dataUsingEncoding:NSUTF8StringEncoding];
	const uint8_t *db = domainBytes.bytes;
	NSMutableString *computedHex = [NSMutableString string];
	for (NSUInteger i = 0; i < domainBytes.length; i++) [computedHex appendFormat:@"%02x", db[i]];
	MAD_PASS_EQUAL(domainHex, computedHex, "domain separator hex");

	NSArray *baseline = MADRTArrayValue(manifest[@"baselineCapabilities"]);
	MAD_PASS(baseline.count == 6, "manifest declares six baseline capabilities");
	NSDictionary *knownEncodings = MADRTDictionaryValue(manifest[@"knownTypeEncodings"]);
	for (NSString *token in MADRTArrayValue(manifest[@"knownColumnTypes"])) {
		MAD_PASS(MADRTStringValue(token).length > 0 && MADRTStringValue(knownEncodings[token]).length > 0,
				 "manifest column type has encoding: %s", MADRTCString(token));
	}

	NSArray *vectors = MADRTArrayValue(vectorsDocument[@"vectors"]);
	MAD_PASS(vectors.count > 0, "canonicalization vectors present");
	NSUInteger positiveCount = 0, negativeCount = 0;
	for (NSDictionary *vector in vectors) {
		NSString *vectorID = MADRTStringValue(vector[@"id"]);
		BOOL canonical = [vector[@"canonical"] boolValue];
		NSArray *inputFiles = MADRTArrayValue(vector[@"inputFiles"]);
		if (canonical) {
			positiveCount++;
			MAD_PASS([vector[@"jsonLexical"] boolValue], "%s: expected lexical acceptance", MADRTCString(vectorID));
			NSData *expected = MADRTBase64(MADRTStringValue(vector[@"canonicalBytesBase64"]));
			MAD_PASS(expected != nil, "%s: canonical bytes decode", MADRTCString(vectorID));
			NSString *expectedSha = MADRTStringValue(vector[@"canonicalSha256"]);
			for (NSString *inputFile in inputFiles) {
				NSData *input = MADRTFixtureData(inputFile);
				MAD_PASS(input != nil, "%s: input exists", MADRTCString(vectorID));
				NSError *error = nil;
				NSData *canonicalData = [MADReceiptV3JSON canonicalJSONDataFromData:input error:&error];
				MAD_PASS(canonicalData != nil, "%s: canonicalizes (%s)", MADRTCString(vectorID), MADRTCString(inputFile));
				MAD_PASS(error == nil, "%s: no error on success", MADRTCString(vectorID));
				MAD_PASS_EQUAL(canonicalData, expected, "%s: canonical bytes", MADRTCString(vectorID));
				MAD_PASS([vector[@"canonicalLength"] unsignedIntegerValue] == canonicalData.length,
						 "%s: canonical length", MADRTCString(vectorID));
				MAD_PASS_EQUAL(MADRTSHA256Hex(canonicalData), expectedSha, "%s: canonical SHA-256", MADRTCString(vectorID));
				NSData *nullErrorResult = [MADReceiptV3JSON canonicalJSONDataFromData:input error:NULL];
				MAD_PASS_EQUAL(nullErrorResult, expected, "%s: canonical bytes with error:NULL", MADRTCString(vectorID));
			}
		} else {
			negativeCount++;
			NSString *expectedReason = MADRTStringValue(vector[@"reason"]);
			MAD_PASS((![vector[@"jsonLexical"] boolValue]) == MADRTIsLexicalReason(expectedReason),
					 "%s: fixture lexical flag agrees with reason", MADRTCString(vectorID));
			for (NSString *inputFile in inputFiles) {
				NSData *input = MADRTFixtureData(inputFile);
				MAD_PASS(input != nil, "%s: input exists", MADRTCString(vectorID));
				NSError *error = nil;
				NSData *canonicalData = [MADReceiptV3JSON canonicalJSONDataFromData:input error:&error];
				MAD_PASS(canonicalData == nil, "%s: rejects (%s)", MADRTCString(vectorID), MADRTCString(inputFile));
				MAD_PASS(error != nil, "%s: error present", MADRTCString(vectorID));
				MAD_PASS_EQUAL(error.domain, MADReceiptV3ErrorDomain, "%s: error domain", MADRTCString(vectorID));
				NSString *actualReason = MADRTStringValue(error.userInfo[MADReceiptV3ReasonErrorKey]);
				MAD_PASS_EQUAL(actualReason, expectedReason, "%s: rejection reason", MADRTCString(vectorID));
				MAD_PASS_EQUAL(error.userInfo[MADReceiptV3FailureCategoryErrorKey], @"malformed_receipt",
							   "%s: failure category", MADRTCString(vectorID));
				MADReceiptV3ErrorCode expectedCode = MADRTIsLexicalReason(expectedReason) ?
					MADReceiptV3ErrorJSONLexical : MADReceiptV3ErrorCanonicalization;
				MAD_PASS(error.code == expectedCode, "%s: error code", MADRTCString(vectorID));
				MAD_PASS([MADReceiptV3JSON canonicalJSONDataFromData:input error:NULL] == nil,
						 "%s: rejects with error:NULL", MADRTCString(vectorID));
			}
		}
	}
	MAD_PASS(positiveCount > 0 && negativeCount > 0, "both positive and negative vectors exercised");

	NSDictionary *framingDocument = MADRTDictionaryValue(vectorsDocument[@"receiptFileFraming"]);
	NSArray *framing = MADRTArrayValue(framingDocument[@"vectors"]);
	MAD_PASS(framing.count > 0, "framing vectors present");
	for (NSDictionary *vector in framing) {
		NSString *vectorID = MADRTStringValue(vector[@"id"]);
		NSData *input = MADRTFixtureData(MADRTStringValue(vector[@"inputFile"]));
		MAD_PASS(input != nil, "%s: framing input exists", MADRTCString(vectorID));
		NSString *reason = nil;
		BOOL canonical = [MADReceiptV3JSON isCanonicalReceiptFileData:input reason:&reason];
		MAD_PASS(canonical == [vector[@"expectedCanonicalReceiptFile"] boolValue],
				 "%s: framing outcome", MADRTCString(vectorID));
		MAD_PASS_EQUAL(reason, MADRTStringValue(vector[@"reason"]), "%s: framing reason", MADRTCString(vectorID));
		BOOL canonicalNullReason = [MADReceiptV3JSON isCanonicalReceiptFileData:input reason:NULL];
		MAD_PASS(canonicalNullReason == canonical, "%s: framing with reason:NULL", MADRTCString(vectorID));
	}
}

#pragma mark - Conformance: complete examples

static void MADRTAssertColumnsMatchJSON(NSArray<MADReceiptV3Column *> *columns, NSArray *jsonColumns, NSString *label) {
	MAD_PASS(columns.count == jsonColumns.count, "%s: column count", MADRTCString(label));
	for (NSUInteger i = 0; i < columns.count && i < jsonColumns.count; i++) {
		MADReceiptV3Column *column = columns[i];
		NSDictionary *jsonColumn = MADRTDictionaryValue(jsonColumns[i]);
		MAD_PASS_EQUAL(column.key, MADRTStringValue(jsonColumn[@"key"]), "%s: column %lu key", MADRTCString(label), (unsigned long)i);
		MAD_PASS_EQUAL(column.type, MADRTStringValue(jsonColumn[@"type"]), "%s: column %lu type", MADRTCString(label), (unsigned long)i);
		MAD_PASS_EQUAL(column.encoding, MADRTStringValue(jsonColumn[@"encoding"]), "%s: column %lu encoding", MADRTCString(label), (unsigned long)i);
		id scaleValue = jsonColumn[@"scale"];
		if (scaleValue != nil) {
			MAD_PASS(column.hasScale, "%s: column %lu declares scale", MADRTCString(label), (unsigned long)i);
			MAD_PASS(column.scale == [scaleValue integerValue], "%s: column %lu scale value", MADRTCString(label), (unsigned long)i);
		} else {
			MAD_PASS(!column.hasScale && column.scale == 0, "%s: column %lu has no scale", MADRTCString(label), (unsigned long)i);
		}
	}
}

static void MADRTAssertEntryMatchesJSON(MADReceiptV3ResultEntry *entry, NSDictionary *jsonEntry, NSString *label) {
	MAD_PASS_EQUAL(entry.generation, MADRTStringValue(jsonEntry[@"generation"]), "%s: generation", MADRTCString(label));
	MAD_PASS_EQUAL(entry.queryIdentifier, MADRTStringValue(jsonEntry[@"queryIdentifier"]), "%s: queryIdentifier", MADRTCString(label));
	MAD_PASS_EQUAL(entry.rowFile, MADRTStringValue(jsonEntry[@"rowFile"]), "%s: rowFile", MADRTCString(label));
	MAD_PASS_EQUAL(entry.columnMapFile, MADRTStringValue(jsonEntry[@"columnMapFile"]), "%s: columnMapFile", MADRTCString(label));
	MAD_PASS(entry.rowCount == [jsonEntry[@"rowCount"] unsignedLongLongValue], "%s: rowCount", MADRTCString(label));
	MADRTAssertColumnsMatchJSON(entry.columns, MADRTArrayValue(jsonEntry[@"columns"]), label);
	NSDictionary *jsonIntegrity = MADRTDictionaryValue(jsonEntry[@"integrity"]);
	MAD_PASS_EQUAL(entry.integrity.rowFileSha256, MADRTStringValue(jsonIntegrity[@"rowFileSha256"]), "%s: row sha", MADRTCString(label));
	MAD_PASS(entry.integrity.rowFileBytes == [jsonIntegrity[@"rowFileBytes"] unsignedLongLongValue], "%s: row bytes", MADRTCString(label));
	MAD_PASS_EQUAL(entry.integrity.columnMapSha256, MADRTStringValue(jsonIntegrity[@"columnMapSha256"]), "%s: map sha", MADRTCString(label));
	MAD_PASS(entry.integrity.columnMapBytes == [jsonIntegrity[@"columnMapBytes"] unsignedLongLongValue], "%s: map bytes", MADRTCString(label));
}

static void testCompleteExamplesAndCanonicalBytes(void) {
	NSDictionary *manifest = MADRTDictionaryValue(MADRTFixtureJSON(@"cases.json"));
	NSArray *examples = MADRTArrayValue(manifest[@"examples"]);
	MAD_PASS(examples.count == 4, "four complete examples in manifest");
	NSDictionary *bundles = MADRTDictionaryValue(manifest[@"bundles"]);
	NSData *ordinaryCanonicalFile = nil;
	NSData *ordinaryCanonicalPayload = nil;
	NSString *ordinaryDigest = nil;

	for (NSDictionary *example in examples) {
		NSString *exampleID = MADRTStringValue(example[@"id"]);
		NSString *receiptRelative = MADRTStringValue(example[@"receipt"]);
		NSString *expectedRelative = MADRTStringValue(example[@"expected"]);
		NSString *bundleName = MADRTStringValue(example[@"bundle"]);
		NSData *receiptData = MADRTFixtureData(receiptRelative);
		MAD_PASS(receiptData != nil, "%s: receipt data exists", MADRTCString(exampleID));
		if (receiptData == nil) continue;
		NSDictionary *expected = MADRTDictionaryValue(MADRTFixtureJSON(expectedRelative));
		MAD_PASS(expected != nil, "%s: expected file loads", MADRTCString(exampleID));
		if (expected == nil) continue;

		NSError *parseError = nil;
		MADReceiptV3Receipt *receipt = MADReceiptV3ParseReceipt(receiptData, &parseError);
		MAD_PASS(receipt != nil, "%s: parses: %s", MADRTCString(exampleID), MADRTCString([parseError description]));
		MAD_PASS(parseError == nil, "%s: parse reports no error", MADRTCString(exampleID));
		if (receipt == nil) continue;

		NSString *expectedMetadataSha = MADRTStringValue(expected[@"expectedMetadataSha256"]);
		MAD_PASS_EQUAL(receipt.metadataSha256, expectedMetadataSha, "%s: metadataSha256 property", MADRTCString(exampleID));
		MAD_PASS_EQUAL(MADRTStringValue(expected[@"domainSeparatorUtf8"]), MADReceiptV3MetadataDomainSeparator,
					   "%s: expected domain separator", MADRTCString(exampleID));
		MAD_PASS(receipt.version == 3, "%s: version 3", MADRTCString(exampleID));
		MAD_PASS_EQUAL(receipt.publicationState, @"committed", "%s: committed state", MADRTCString(exampleID));
		MAD_PASS_EQUAL(receipt.integrityAlgorithm, @"sha-256", "%s: integrity algorithm", MADRTCString(exampleID));
		MAD_PASS_EQUAL(receipt.rowStorageFormat, @"mad-sqlite-result", "%s: row storage format", MADRTCString(exampleID));
		MAD_PASS(receipt.rowStorageVersion == 1, "%s: row storage version", MADRTCString(exampleID));
		MAD_PASS_EQUAL(receipt.executionDefinitionScheme, @"MAD-EXECUTION-DEFINITION-V1", "%s: definition scheme", MADRTCString(exampleID));
		MAD_PASS_EQUAL(receipt.executionContext.scheme, @"MAD-EXECUTION-CONTEXT-V1", "%s: context scheme", MADRTCString(exampleID));
		MAD_PASS_EQUAL(receipt.executionContext.scope, @"user-local", "%s: context scope", MADRTCString(exampleID));
		MAD_PASS_EQUAL(receipt.queryIdentifier, @"0", "%s: root query identifier", MADRTCString(exampleID));
		MAD_PASS(receipt.publishedAtEpochSeconds > receipt.execution.executedAtEpochSeconds,
				 "%s: executedAt precedes publishedAt", MADRTCString(exampleID));

		// Fixed canonical bytes, lengths, SHA-256 and metadata digest.
		NSDictionary *expectedPayloadSection = MADRTDictionaryValue(expected[@"canonicalMetadataPayload"]);
		NSData *expectedPayload = MADRTBase64(MADRTStringValue(expectedPayloadSection[@"base64"]));
		NSDictionary *expectedInputSection = MADRTDictionaryValue(expected[@"checksumInput"]);
		NSData *expectedInput = MADRTBase64(MADRTStringValue(expectedInputSection[@"base64"]));
		NSDictionary *expectedFileSection = MADRTDictionaryValue(expected[@"canonicalReceiptFile"]);
		NSData *expectedFile = MADRTBase64(MADRTStringValue(expectedFileSection[@"base64"]));

		MAD_PASS_EQUAL(receipt.canonicalMetadataPayloadData, expectedPayload, "%s: canonical metadata payload bytes", MADRTCString(exampleID));
		MAD_PASS(expectedPayload.length == [expectedPayloadSection[@"length"] unsignedIntegerValue], "%s: expected payload length", MADRTCString(exampleID));
		MAD_PASS_EQUAL(MADRTSHA256Hex(receipt.canonicalMetadataPayloadData), MADRTStringValue(expectedPayloadSection[@"sha256"]), "%s: payload SHA-256", MADRTCString(exampleID));
		MAD_PASS_EQUAL(receipt.metadataChecksumInputData, expectedInput, "%s: checksum input bytes", MADRTCString(exampleID));
		MAD_PASS_EQUAL(MADRTSHA256Hex(receipt.metadataChecksumInputData), expectedMetadataSha, "%s: checksum input SHA-256", MADRTCString(exampleID));
		MAD_PASS_EQUAL(receipt.canonicalReceiptFileData, expectedFile, "%s: canonical receipt file bytes", MADRTCString(exampleID));
		MAD_PASS_EQUAL(MADRTSHA256Hex(receipt.canonicalReceiptFileData), MADRTStringValue(expectedFileSection[@"sha256"]), "%s: canonical file SHA-256", MADRTCString(exampleID));
		MAD_PASS(expectedInput.length == [expectedInputSection[@"length"] unsignedIntegerValue], "%s: expected input length", MADRTCString(exampleID));
		MAD_PASS(expectedFile.length == [expectedFileSection[@"length"] unsignedIntegerValue], "%s: expected file length", MADRTCString(exampleID));
		MAD_PASS(!MADRTDataEndsWith(receipt.canonicalMetadataPayloadData, "\n", 1), "%s: payload has no trailing newline", MADRTCString(exampleID));
		MAD_PASS(MADRTDataEndsWith(receipt.canonicalReceiptFileData, "\n", 1), "%s: file ends with LF", MADRTCString(exampleID));
		MAD_PASS(!MADRTDataEndsWith(receipt.canonicalReceiptFileData, "\n\n", 2) &&
				 !MADRTDataEndsWith(receipt.canonicalReceiptFileData, "\r\n", 2), "%s: file has exactly one LF", MADRTCString(exampleID));

		NSMutableData *rebuiltInput = [NSMutableData data];
		[rebuiltInput appendData:MADRTUTF8(MADReceiptV3MetadataDomainSeparator)];
		[rebuiltInput appendData:receipt.canonicalMetadataPayloadData];
		MAD_PASS_EQUAL(receipt.metadataChecksumInputData, rebuiltInput, "%s: checksum input is domain + payload", MADRTCString(exampleID));
		MAD_PASS_EQUAL(MADReceiptV3MetadataSHA256ForCanonicalPayloadData(receipt.canonicalMetadataPayloadData),
					   expectedMetadataSha, "%s: public digest helper", MADRTCString(exampleID));
		NSString *framingReason = nil;
		MAD_PASS([MADReceiptV3JSON isCanonicalReceiptFileData:receipt.canonicalReceiptFileData reason:&framingReason],
				 "%s: canonical file passes framing (%s)", MADRTCString(exampleID), MADRTCString(framingReason));

		// Canonical bytes reparse identically.
		MADReceiptV3Receipt *reparsed = MADReceiptV3ParseReceipt(receipt.canonicalReceiptFileData, NULL);
		MAD_PASS(reparsed != nil, "%s: canonical bytes reparse", MADRTCString(exampleID));
		MAD_PASS_EQUAL(reparsed.canonicalReceiptFileData, receipt.canonicalReceiptFileData, "%s: canonical reparse stable", MADRTCString(exampleID));
		MAD_PASS_EQUAL(reparsed.metadataSha256, receipt.metadataSha256, "%s: reparse metadata digest", MADRTCString(exampleID));

		// Typed representation matches the fixture JSON field-for-field.
		NSDictionary *receiptJSON = MADRTDictionaryValue(MADRTJSONFromData(receiptData));
		MAD_PASS(receiptJSON != nil, "%s: fixture JSON available", MADRTCString(exampleID));
		if (receiptJSON != nil) {
			MAD_PASS_EQUAL(receipt.publicationId, MADRTStringValue(receiptJSON[@"publicationId"]), "%s: publicationId", MADRTCString(exampleID));
			MAD_PASS_EQUAL(receipt.generation, MADRTStringValue(receiptJSON[@"generation"]), "%s: generation", MADRTCString(exampleID));
			MAD_PASS_EQUAL(receipt.publishedAt, MADRTStringValue(receiptJSON[@"publishedAt"]), "%s: publishedAt", MADRTCString(exampleID));
			MAD_PASS_EQUAL(receipt.documentRevisionSha256, MADRTStringValue(receiptJSON[@"documentRevisionSha256"]), "%s: document revision", MADRTCString(exampleID));
			NSDictionary *executionJSON = MADRTDictionaryValue(receiptJSON[@"execution"]);
			MAD_PASS_EQUAL(receipt.execution.identifier, MADRTStringValue(executionJSON[@"id"]), "%s: execution id", MADRTCString(exampleID));
			MAD_PASS_EQUAL(receipt.execution.executedAt, MADRTStringValue(executionJSON[@"executedAt"]), "%s: executedAt", MADRTCString(exampleID));
			NSDictionary *definitionJSON = MADRTDictionaryValue(receiptJSON[@"executionDefinition"]);
			MAD_PASS_EQUAL(receipt.executionDefinitionDigest, MADRTStringValue(definitionJSON[@"digest"]), "%s: definition digest", MADRTCString(exampleID));
			NSDictionary *contextJSON = MADRTDictionaryValue(receiptJSON[@"executionContext"]);
			MAD_PASS_EQUAL(receipt.executionContext.keyId, MADRTStringValue(contextJSON[@"keyId"]), "%s: context keyId", MADRTCString(exampleID));
			MAD_PASS_EQUAL(receipt.executionContext.binding, MADRTStringValue(contextJSON[@"binding"]), "%s: context binding", MADRTCString(exampleID));
			NSDictionary *parameterJSON = MADRTDictionaryValue(receiptJSON[@"parameter"]);
			if (parameterJSON != nil) {
				MAD_PASS(receipt.parameter != nil, "%s: parameter present", MADRTCString(exampleID));
				MAD_PASS_EQUAL(receipt.parameter.declarationDigest, MADRTStringValue(parameterJSON[@"declarationDigest"]), "%s: parameter declaration digest", MADRTCString(exampleID));
				NSDictionary *fingerprintJSON = MADRTDictionaryValue(parameterJSON[@"valueFingerprint"]);
				MAD_PASS_EQUAL(receipt.parameter.valueFingerprint.scheme, MADRTStringValue(fingerprintJSON[@"scheme"]), "%s: fingerprint scheme", MADRTCString(exampleID));
				MAD_PASS_EQUAL(receipt.parameter.valueFingerprint.algorithm, MADRTStringValue(fingerprintJSON[@"algorithm"]), "%s: fingerprint algorithm", MADRTCString(exampleID));
				MAD_PASS_EQUAL(receipt.parameter.valueFingerprint.keyId, MADRTStringValue(fingerprintJSON[@"keyId"]), "%s: fingerprint keyId", MADRTCString(exampleID));
				MAD_PASS_EQUAL(receipt.parameter.valueFingerprint.digest, MADRTStringValue(fingerprintJSON[@"digest"]), "%s: fingerprint digest", MADRTCString(exampleID));
			} else {
				MAD_PASS(receipt.parameter == nil, "%s: parameter absent", MADRTCString(exampleID));
			}
			MAD_PASS_EQUAL(receipt.requiredCapabilities, MADRTArrayValue(receiptJSON[@"requiredCapabilities"]), "%s: capabilities", MADRTCString(exampleID));
			MADRTAssertEntryMatchesJSON(receipt.rootEntry, receiptJSON, [NSString stringWithFormat:@"%@ root", exampleID]);
			MAD_PASS_EQUAL(receipt.rowFile, receipt.rootEntry.rowFile, "%s: root alias rowFile", MADRTCString(exampleID));
			MAD_PASS_EQUAL(receipt.columnMapFile, receipt.rootEntry.columnMapFile, "%s: root alias columnMapFile", MADRTCString(exampleID));
			MAD_PASS(receipt.rowCount == receipt.rootEntry.rowCount, "%s: root alias rowCount", MADRTCString(exampleID));
			MAD_PASS_EQUAL(receipt.columns, receipt.rootEntry.columns, "%s: root alias columns", MADRTCString(exampleID));
			MAD_PASS_EQUAL(receipt.integrity, receipt.rootEntry.integrity, "%s: root alias integrity", MADRTCString(exampleID));

			NSArray *sourcesJSON = MADRTArrayValue(receiptJSON[@"sources"]);
			MAD_PASS(receipt.sources.count == sourcesJSON.count, "%s: source count", MADRTCString(exampleID));
			for (NSUInteger i = 0; i < receipt.sources.count && i < sourcesJSON.count; i++) {
				MADReceiptV3Source *source = receipt.sources[i];
				NSDictionary *sourceJSON = MADRTDictionaryValue(sourcesJSON[i]);
				MAD_PASS_EQUAL(source.driver, MADRTStringValue(sourceJSON[@"driver"]), "%s: source driver", MADRTCString(exampleID));
				NSDictionary *identityJSON = MADRTDictionaryValue(sourceJSON[@"identity"]);
				MAD_PASS_EQUAL(source.identityScheme, MADRTStringValue(identityJSON[@"scheme"]), "%s: source scheme", MADRTCString(exampleID));
				MAD_PASS_EQUAL(source.identityAlgorithm, MADRTStringValue(identityJSON[@"algorithm"]), "%s: source algorithm", MADRTCString(exampleID));
				MAD_PASS_EQUAL(source.identityKeyId, MADRTStringValue(identityJSON[@"keyId"]), "%s: source keyId", MADRTCString(exampleID));
				MAD_PASS_EQUAL(source.identityDigest, MADRTStringValue(identityJSON[@"digest"]), "%s: source digest", MADRTCString(exampleID));
			}
			NSDictionary *nodesJSON = MADRTDictionaryValue(receiptJSON[@"nodes"]);
			MAD_PASS(receipt.nodeEntries.count == nodesJSON.count, "%s: node count", MADRTCString(exampleID));
			MAD_PASS(receipt.nodeQueryIdentifiers.count == nodesJSON.count, "%s: node identifier count", MADRTCString(exampleID));
			for (NSString *key in nodesJSON) {
				MADReceiptV3ResultEntry *entry = receipt.nodeEntries[key];
				MAD_PASS(entry != nil, "%s: node %s present", MADRTCString(exampleID), MADRTCString(key));
				if (entry != nil) {
					MADRTAssertEntryMatchesJSON(entry, MADRTDictionaryValue(nodesJSON[key]),
						[NSString stringWithFormat:@"%@ node %@", exampleID, key]);
				}
			}
		}

		// Full contextual validation against the committed bundle facts.
		NSDictionary *facts = MADRTDictionaryValue(bundles[bundleName]);
		MAD_PASS(facts != nil, "%s: bundle facts present", MADRTCString(exampleID));
		MADReceiptV3Expectations *expectations = MADRTExpectationsFromFacts(facts, receipt.generation);
		MADReceiptV3ValidationResult *result = nil;
		NSError *validationError = nil;
		BOOL ok = MADReceiptV3ValidateReceipt(receiptData, expectations, &result, &validationError);
		MAD_PASS(ok, "%s: validates with fixed facts: %s", MADRTCString(exampleID), MADRTCString([validationError description]));
		MAD_PASS(validationError == nil, "%s: no validation error", MADRTCString(exampleID));
		MAD_PASS(result != nil && result.receipt != nil, "%s: validated receipt returned", MADRTCString(exampleID));
		if (result != nil) {
			MAD_PASS(result.metadataValidated, "%s: metadata validated", MADRTCString(exampleID));
			MAD_PASS(result.failureCategory == MADReceiptV3FailureCategoryNone, "%s: no failure category", MADRTCString(exampleID));
			MAD_PASS(result.failureCategoryToken == nil, "%s: no failure token", MADRTCString(exampleID));
			MAD_PASS(result.reasonToken == nil, "%s: no reason token", MADRTCString(exampleID));
			MAD_PASS(result.verificationState == MADReceiptV3VerificationStateMetadataValidated, "%s: state metadata validated", MADRTCString(exampleID));
			MAD_PASS_EQUAL(result.verificationStateToken, @"metadata_validated", "%s: state token", MADRTCString(exampleID));
			MAD_PASS(result.warnings.count == 0, "%s: no warnings", MADRTCString(exampleID));
			MADReceiptV3CheckedFacts expectedFacts = MADReceiptV3CheckedFactsMetadataIntegrity |
				MADReceiptV3CheckedFactsExecutionDefinition | MADReceiptV3CheckedFactsParameterBinding |
				MADReceiptV3CheckedFactsExecutionContextBinding | MADReceiptV3CheckedFactsSources |
				MADReceiptV3CheckedFactsNodePlan | MADReceiptV3CheckedFactsMapAssociations |
				MADReceiptV3CheckedFactsMapContentIdentity | MADReceiptV3CheckedFactsAuxiliaryStableMap |
				MADReceiptV3CheckedFactsDocumentRevision;
			MAD_PASS((result.checkedFacts & expectedFacts) == expectedFacts, "%s: expected checked facts present", MADRTCString(exampleID));
			MAD_PASS((result.checkedFacts & MADReceiptV3CheckedFactsExecutionContextKeyId) == 0,
					 "%s: keyId not checked without current keyId evidence", MADRTCString(exampleID));
			MAD_PASS_EQUAL(result.receipt.canonicalReceiptFileData, receipt.canonicalReceiptFileData,
						   "%s: validated receipt canonical bytes", MADRTCString(exampleID));
			MADRTAssertNoPartialSuccess(result, validationError, exampleID);
			// Revalidate with both output slots NULL and with error:NULL.
			MAD_PASS(MADReceiptV3ValidateReceipt(receiptData, expectations, NULL, NULL),
					 "%s: validates with NULL result and error", MADRTCString(exampleID));
			MADReceiptV3ValidationResult *nullErrorResult = nil;
			MAD_PASS(MADReceiptV3ValidateReceipt(receiptData, expectations, &nullErrorResult, NULL),
					 "%s: validates with error:NULL", MADRTCString(exampleID));
			MAD_PASS(nullErrorResult.metadataValidated && nullErrorResult.receipt != nil,
					 "%s: error:NULL result populated", MADRTCString(exampleID));
			MAD_PASS_EQUAL(nullErrorResult.receipt.canonicalReceiptFileData, receipt.canonicalReceiptFileData,
						   "%s: error:NULL canonical bytes", MADRTCString(exampleID));
		}

		if ([exampleID isEqualToString:@"ordinary"]) {
			ordinaryCanonicalFile = receipt.canonicalReceiptFileData;
			ordinaryCanonicalPayload = receipt.canonicalMetadataPayloadData;
			ordinaryDigest = receipt.metadataSha256;
			MAD_PASS(receipt.parameter == nil, "ordinary: no parameter identity");
			MAD_PASS(receipt.sources.count == 1, "ordinary: one source");
			MAD_PASS_EQUAL(receipt.sources[0].driver, @"sqlite3", "ordinary: sqlite3 source");
			MAD_PASS(receipt.columns.count == 4, "ordinary: four columns");
			MAD_PASS(receipt.columns[2].hasScale && receipt.columns[2].scale == 2, "ordinary: Decimal scale 2");
			MAD_PASS(receipt.rowCount == 12 && receipt.nodeEntries.count == 0, "ordinary: 12 root rows, no nodes");
		} else if ([exampleID isEqualToString:@"parameterized"]) {
			MAD_PASS(receipt.parameter != nil, "parameterized: parameter identity present");
			MAD_PASS(receipt.rowCount == 5, "parameterized: five rows");
			MAD_PASS(receipt.columns.count == 2 && receipt.sources.count == 1, "parameterized: columns and source");
		} else if ([exampleID isEqualToString:@"composed"]) {
			MAD_PASS_EQUAL(receipt.nodeQueryIdentifiers, (@[@"12", @"13"]), "composed: node identifiers in numeric order");
			MAD_PASS(receipt.nodeEntries[@"12"].rowCount == 4, "composed: node 12 row count");
			MAD_PASS(receipt.nodeEntries[@"13"].rowCount == 3, "composed: node 13 row count");
			MAD_PASS(receipt.rowCount == 6 && receipt.sources.count == 0, "composed: root rows and no sources");
		} else if ([exampleID isEqualToString:@"zero-row"]) {
			MAD_PASS(receipt.rowCount == 0, "zero-row: zero rows");
			MAD_PASS(receipt.columns.count == 2, "zero-row: two columns");
			MAD_PASS(receipt.nodeEntries.count == 0 && receipt.parameter == nil, "zero-row: no nodes or parameter");
		}
	}
	MAD_PASS(ordinaryCanonicalFile != nil && ordinaryCanonicalPayload != nil && ordinaryDigest != nil,
			 "ordinary example captured for mutation tests");

	// Positive reordered fixture canonicalizes to the same bytes and digest.
	NSData *reordered = MADRTFixtureData(@"positive/reordered-ordinary.json");
	NSError *reorderedError = nil;
	MADReceiptV3Receipt *reorderedReceipt = MADReceiptV3ParseReceipt(reordered, &reorderedError);
	MAD_PASS(reorderedReceipt != nil, "reordered ordinary receipt parses: %s", MADRTCString([reorderedError description]));
	MAD_PASS_EQUAL(reorderedReceipt.canonicalReceiptFileData, ordinaryCanonicalFile, "reordered canonical file equals ordinary");
	MAD_PASS_EQUAL(reorderedReceipt.canonicalMetadataPayloadData, ordinaryCanonicalPayload, "reordered canonical payload equals ordinary");
	MAD_PASS_EQUAL(reorderedReceipt.metadataSha256, ordinaryDigest, "reordered digest equals ordinary");

	// Harmless surrounding whitespace and key reordering do not change the parsed value.
	NSMutableData *whitespaceWrapped = [NSMutableData dataWithData:MADRTUTF8(@" \r\n\t")];
	[whitespaceWrapped appendData:ordinaryCanonicalFile];
	[whitespaceWrapped appendData:MADRTUTF8(@"\r\n ")];
	MADReceiptV3Receipt *whitespaceReceipt = MADReceiptV3ParseReceipt(whitespaceWrapped, NULL);
	MAD_PASS(whitespaceReceipt != nil, "receipt with harmless surrounding whitespace parses");
	MAD_PASS_EQUAL(whitespaceReceipt.canonicalReceiptFileData, ordinaryCanonicalFile, "whitespace canonicalizes identically");

	// Example-derived framing mutations carry the documented framing reasons.
	NSData *withoutLF = [ordinaryCanonicalFile subdataWithRange:NSMakeRange(0, ordinaryCanonicalFile.length - 1)];
	NSString *reason = nil;
	MAD_PASS(![MADReceiptV3JSON isCanonicalReceiptFileData:withoutLF reason:&reason], "missing LF rejected");
	MAD_PASS_EQUAL(reason, @"missing_trailing_lf", "missing LF reason");
	NSMutableData *doubleLF = [ordinaryCanonicalFile mutableCopy];
	[doubleLF appendData:MADRTUTF8(@"\n")];
	MAD_PASS(![MADReceiptV3JSON isCanonicalReceiptFileData:doubleLF reason:&reason], "extra LF rejected");
	MAD_PASS_EQUAL(reason, @"extra_trailing_lf", "extra LF reason");
	NSMutableData *crlf = [ordinaryCanonicalFile mutableCopy];
	[crlf replaceBytesInRange:NSMakeRange(crlf.length - 1, 1) withBytes:"\r\n" length:2];
	MAD_PASS(![MADReceiptV3JSON isCanonicalReceiptFileData:crlf reason:&reason], "CRLF ending rejected");
	MAD_PASS_EQUAL(reason, @"crlf_ending", "CRLF reason");
	NSMutableData *bom = [NSMutableData dataWithBytes:"\xEF\xBB\xBF" length:3];
	[bom appendData:ordinaryCanonicalFile];
	MAD_PASS(![MADReceiptV3JSON isCanonicalReceiptFileData:bom reason:&reason], "BOM rejected");
	MAD_PASS_EQUAL(reason, @"bom", "BOM reason");
	NSMutableData *nonCanonicalPrefix = [NSMutableData dataWithBytes:" " length:1];
	[nonCanonicalPrefix appendData:ordinaryCanonicalFile];
	MAD_PASS(![MADReceiptV3JSON isCanonicalReceiptFileData:nonCanonicalPrefix reason:&reason], "leading whitespace rejected by exact framing");
	MAD_PASS_EQUAL(reason, @"non_canonical", "leading whitespace reason");
}

#pragma mark - Conformance: receipt case corpus

static void testReceiptCaseCorpus(void) {
	NSDictionary *manifest = MADRTDictionaryValue(MADRTFixtureJSON(@"cases.json"));
	NSArray *cases = MADRTArrayValue(manifest[@"receiptCases"]);
	NSDictionary *bundles = MADRTDictionaryValue(manifest[@"bundles"]);
	MAD_PASS(cases.count == 55, "55 receipt cases in manifest");
	NSUInteger successCount = 0, failureCount = 0;
	for (NSDictionary *testCase in cases) {
		NSString *caseID = MADRTStringValue(testCase[@"id"]);
		NSString *receiptRelative = MADRTStringValue(testCase[@"receipt"]);
		NSString *bundleName = MADRTStringValue(testCase[@"bundle"]);
		NSData *data = MADRTFixtureData(receiptRelative);
		MAD_PASS(data != nil, "%s: receipt fixture exists", MADRTCString(caseID));
		if (data == nil) continue;
		NSDictionary *bundle = MADRTDictionaryValue(bundles[bundleName]);
		NSDictionary *facts = MADRTMergeFacts(bundle, testCase[@"factsOverride"]);
		NSString *rootGeneration = MADRTReceiptRootGeneration(data);
		MADReceiptV3Expectations *expectations = MADRTExpectationsFromFacts(facts, rootGeneration);
		MAD_PASS(expectations != nil, "%s: expectations built", MADRTCString(caseID));

		NSDictionary *expected = MADRTDictionaryValue(testCase[@"expected"]);
		NSString *envelope = MADRTStringValue(expected[@"envelope"]);
		NSString *semantic = MADRTStringValue(expected[@"semantic"]);
		BOOL expectedSuccess = NO;
		NSString *expectedWarning = nil;
		NSString *expectedCategoryToken = nil;
		BOOL expectDigestFailure = NO;
		if ([semantic isEqualToString:@"accepted"]) {
			expectedSuccess = YES;
		} else if ([semantic isEqualToString:@"accepted_with_warning"]) {
			expectedSuccess = YES;
			expectedWarning = MADRTStringValue(expected[@"semanticWarning"]);
		} else if ([envelope isEqualToString:@"unsupported_publication"]) {
			expectedCategoryToken = @"unsupported_publication";
		} else if (![expected[@"jsonSchema"] boolValue]) {
			expectedCategoryToken = [caseID isEqualToString:@"schema-pending-publication-state"] ?
				@"incomplete_publication" : @"malformed_receipt";
		} else if ([MADRTStringValue(expected[@"metadataDigest"]) isEqualToString:@"invalid"]) {
			expectedCategoryToken = @"inconsistent_metadata";
			expectDigestFailure = YES;
		} else if (semantic != nil && ![semantic isEqualToString:@"not_evaluated"]) {
			expectedCategoryToken = semantic;
		}
		MAD_PASS(expectedSuccess || expectedCategoryToken != nil, "%s: expected outcome understood", MADRTCString(caseID));

		NSError *error = nil;
		MADReceiptV3ValidationResult *result = nil;
		BOOL ok = MADReceiptV3ValidateReceipt(data, expectations, &result, &error);
		MAD_PASS(result != nil, "%s: result populated", MADRTCString(caseID));
		if (result == nil) continue;
		MAD_PASS(ok == expectedSuccess, "%s: validation outcome %s (expected %s; %s)", MADRTCString(caseID),
				 ok ? "accepted" : "refused", expectedSuccess ? "accepted" : "refused",
				 MADRTCString([error description]));
		MADRTAssertNoPartialSuccess(result, error, caseID);

		// error:NULL and result:NULL calls must report the same state.
		MADReceiptV3ValidationResult *nullErrorResult = nil;
		BOOL okWithNullError = MADReceiptV3ValidateReceipt(data, expectations, &nullErrorResult, NULL);
		MAD_PASS(okWithNullError == ok, "%s: same outcome with error:NULL", MADRTCString(caseID));
		MAD_PASS(nullErrorResult != nil, "%s: result populated with error:NULL", MADRTCString(caseID));
		MAD_PASS(nullErrorResult.failureCategory == result.failureCategory, "%s: same failure category with error:NULL", MADRTCString(caseID));
		MAD_PASS_EQUAL(nullErrorResult.verificationStateToken, result.verificationStateToken, "%s: same state with error:NULL", MADRTCString(caseID));
		MAD_PASS_EQUAL(nullErrorResult.reasonToken, result.reasonToken, "%s: same reason with error:NULL", MADRTCString(caseID));
		MAD_PASS(MADReceiptV3ValidateReceipt(data, expectations, NULL, NULL) == ok, "%s: same outcome with NULL result and error", MADRTCString(caseID));

		NSError *parseError = nil;
		MADReceiptV3Receipt *parsed = MADReceiptV3ParseReceipt(data, &parseError);
		MADReceiptV3Receipt *parsedNullError = MADReceiptV3ParseReceipt(data, NULL);
		MAD_PASS((parsed != nil) == (parsedNullError != nil), "%s: parse error:NULL parity", MADRTCString(caseID));
		if (parsed == nil) {
			MAD_PASS(parseError != nil, "%s: parse failure fills error", MADRTCString(caseID));
			MAD_PASS_EQUAL(parseError.domain, MADReceiptV3ErrorDomain, "%s: parse error domain", MADRTCString(caseID));
			MAD_PASS(!ok, "%s: parse failure implies validation failure", MADRTCString(caseID));
		}

		if (expectedSuccess) {
			successCount++;
			MAD_PASS(result.metadataValidated, "%s: metadataValidated yes", MADRTCString(caseID));
			MAD_PASS(result.receipt != nil, "%s: receipt returned", MADRTCString(caseID));
			MAD_PASS(error == nil, "%s: no error", MADRTCString(caseID));
			MAD_PASS(result.failureCategory == MADReceiptV3FailureCategoryNone, "%s: no failure category", MADRTCString(caseID));
			MAD_PASS_EQUAL(result.verificationStateToken, @"metadata_validated", "%s: state token", MADRTCString(caseID));
			MAD_PASS(parsed != nil, "%s: parse succeeded for accepted case", MADRTCString(caseID));
			if (expectedWarning != nil) {
				MAD_PASS(result.warnings.count == 1, "%s: one warning", MADRTCString(caseID));
				MAD_PASS(MADRTContainsWarning(result.warnings, expectedWarning), "%s: expected warning %s", MADRTCString(caseID), MADRTCString(expectedWarning));
			} else {
				MAD_PASS(result.warnings.count == 0, "%s: no warnings", MADRTCString(caseID));
			}
			if (parsed != nil) {
				MAD_PASS_EQUAL(result.receipt.canonicalReceiptFileData, parsed.canonicalReceiptFileData,
							   "%s: validated canonical bytes match parsed", MADRTCString(caseID));
			}
			if ([caseID isEqualToString:@"positive-reordered-ordinary"]) {
				NSDictionary *ordinaryExpected = MADRTDictionaryValue(MADRTFixtureJSON(@"examples/ordinary/expected.json"));
				NSData *ordinaryFile = MADRTBase64(MADRTStringValue(MADRTDictionaryValue(ordinaryExpected[@"canonicalReceiptFile"])[@"base64"]));
				MAD_PASS_EQUAL(parsed.canonicalReceiptFileData, ordinaryFile, "reordered case canonical file equals ordinary example");
				MAD_PASS_EQUAL(parsed.metadataSha256, MADRTStringValue(ordinaryExpected[@"expectedMetadataSha256"]), "reordered case digest");
			}
		} else {
			failureCount++;
			MAD_PASS(!result.metadataValidated, "%s: metadataValidated no", MADRTCString(caseID));
			MAD_PASS(result.receipt == nil, "%s: no receipt on failure", MADRTCString(caseID));
			MAD_PASS(error != nil, "%s: error filled", MADRTCString(caseID));
			MAD_PASS_EQUAL(result.failureCategoryToken, expectedCategoryToken, "%s: failure category", MADRTCString(caseID));
			MAD_PASS(result.failureCategory == MADRTCategoryForToken(expectedCategoryToken), "%s: failure category enum", MADRTCString(caseID));
			MAD_PASS_EQUAL(result.verificationStateToken, MADRTVerificationStateTokenForCategoryToken(expectedCategoryToken),
						   "%s: verification state token", MADRTCString(caseID));
			MAD_PASS(MADRTStringValue(result.reasonToken).length > 0, "%s: reason token present", MADRTCString(caseID));
			if (error != nil) {
				MAD_PASS_EQUAL(error.domain, MADReceiptV3ErrorDomain, "%s: error domain", MADRTCString(caseID));
				MAD_PASS_EQUAL(error.userInfo[MADReceiptV3FailureCategoryErrorKey], expectedCategoryToken, "%s: error category token", MADRTCString(caseID));
				MAD_PASS_EQUAL(error.userInfo[MADReceiptV3ReasonErrorKey], result.reasonToken, "%s: error reason token", MADRTCString(caseID));
				MAD_PASS(MADRTStringValue(error.userInfo[MADReceiptV3FieldPathErrorKey]).length > 0, "%s: error field path present", MADRTCString(caseID));
				if (expectDigestFailure) {
					MAD_PASS(error.code == MADReceiptV3ErrorMetadataDigestMismatch, "%s: digest error code", MADRTCString(caseID));
				} else if ([expectedCategoryToken isEqualToString:@"malformed_receipt"]) {
					MAD_PASS(error.code == MADReceiptV3ErrorJSONLexical || error.code == MADReceiptV3ErrorCanonicalization ||
							 error.code == MADReceiptV3ErrorMalformedReceipt, "%s: malformed error code", MADRTCString(caseID));
				} else if ([expectedCategoryToken isEqualToString:@"unsupported_publication"]) {
					MAD_PASS(error.code == MADReceiptV3ErrorUnsupportedPublication, "%s: unsupported error code", MADRTCString(caseID));
				} else if ([expectedCategoryToken isEqualToString:@"incomplete_publication"]) {
					MAD_PASS(error.code == MADReceiptV3ErrorIncompletePublication, "%s: incomplete error code", MADRTCString(caseID));
				} else if ([expectedCategoryToken isEqualToString:@"inconsistent_metadata"]) {
					MAD_PASS(error.code == MADReceiptV3ErrorInconsistentMetadata || error.code == MADReceiptV3ErrorMetadataDigestMismatch,
							 "%s: inconsistent error code", MADRTCString(caseID));
				} else if ([expectedCategoryToken isEqualToString:@"context_incompatible"]) {
					MAD_PASS(error.code == MADReceiptV3ErrorContextIncompatible, "%s: context error code", MADRTCString(caseID));
				} else if ([expectedCategoryToken isEqualToString:@"definition_incompatible"]) {
					MAD_PASS(error.code == MADReceiptV3ErrorDefinitionIncompatible, "%s: definition error code", MADRTCString(caseID));
				}
			}
		}
	}
	MAD_PASS(successCount > 0 && failureCount > 0, "corpus exercises accepted and refused cases");
}

#pragma mark - JSON lexical/numeric rejection on receipts

static void testReceiptLexicalAndNumericRejections(void) {
	NSDictionary *ordinaryExpected = MADRTDictionaryValue(MADRTFixtureJSON(@"examples/ordinary/expected.json"));
	NSData *canonicalFile = MADRTBase64(MADRTStringValue(MADRTDictionaryValue(ordinaryExpected[@"canonicalReceiptFile"])[@"base64"]));
	NSData *ordinaryData = MADRTFixtureData(@"examples/ordinary/receipt.json");
	NSDictionary *facts = MADRTDictionaryValue(MADRTDictionaryValue(MADRTFixtureJSON(@"cases.json"))[@"bundles"][@"ordinary"]);
	MADReceiptV3Expectations *expectations = MADRTExpectationsFromFacts(facts, MADRTReceiptRootGeneration(ordinaryData));
	MAD_PASS(canonicalFile != nil && ordinaryData != nil, "ordinary fixtures load");

	// Duplicate top-level key, including an escaped-equivalent spelling.
	NSData *escapedDuplicate = MADRTReplaceStringOnce(canonicalFile, @"\"version\":3}", @"\"version\":3,\"vers\\u0069on\":3}");
	MAD_PASS(escapedDuplicate != nil, "escaped duplicate receipt constructed");
	for (NSData *duplicate in @[escapedDuplicate ?: [NSData data]]) {
		NSError *error = nil;
		MADReceiptV3Receipt *receipt = MADReceiptV3ParseReceipt(duplicate, &error);
		MAD_PASS(receipt == nil && error != nil, "duplicate receipt key refused");
		MAD_PASS_EQUAL(error.userInfo[MADReceiptV3ReasonErrorKey], @"duplicate_key", "duplicate key reason");
		MAD_PASS_EQUAL(error.userInfo[MADReceiptV3FailureCategoryErrorKey], @"malformed_receipt", "duplicate key category");
		MAD_PASS(error.code == MADReceiptV3ErrorJSONLexical, "duplicate key lexical code");
		MAD_PASS(MADReceiptV3ParseReceipt(duplicate, NULL) == nil, "duplicate key with error:NULL refused");
	}

	// Invalid UTF-8 inside a string value.
	NSMutableData *invalidUTF8 = [NSMutableData dataWithData:canonicalFile];
	const char *needle = "\"sqlite3\"";
	const uint8_t *bytes = canonicalFile.bytes;
	NSUInteger needleOffset = NSNotFound;
	for (NSUInteger i = 0; i + strlen(needle) <= canonicalFile.length; i++) {
		if (memcmp(bytes + i, needle, strlen(needle)) == 0) { needleOffset = i + 1; break; }
	}
	MAD_PASS(needleOffset != NSNotFound, "source driver token found for byte mutation");
	if (needleOffset != NSNotFound) {
		uint8_t bad = 0xFF;
		[invalidUTF8 replaceBytesInRange:NSMakeRange(needleOffset, 1) withBytes:&bad length:1];
		NSError *error = nil;
		MAD_PASS(MADReceiptV3ParseReceipt(invalidUTF8, &error) == nil, "invalid UTF-8 receipt refused");
		MAD_PASS_EQUAL(error.userInfo[MADReceiptV3ReasonErrorKey], @"invalid_utf8", "invalid UTF-8 reason");
	}

	// UTF-8 BOM prefix.
	NSMutableData *bom = [NSMutableData dataWithBytes:"\xEF\xBB\xBF" length:3];
	[bom appendData:ordinaryData];
	NSError *error = nil;
	MAD_PASS(MADReceiptV3ParseReceipt(bom, &error) == nil, "BOM-prefixed receipt refused");
	MAD_PASS_EQUAL(error.userInfo[MADReceiptV3ReasonErrorKey], @"bom", "BOM reason");

	// Raw control character inside a string.
	NSData *controlCharacter = MADRTReplaceStringOnce(canonicalFile, @"\"sqlite3\"", @"\"sql\x01ite3\"");
	MAD_PASS(controlCharacter != nil, "control-character receipt constructed");
	if (controlCharacter != nil) {
		error = nil;
		MAD_PASS(MADReceiptV3ParseReceipt(controlCharacter, &error) == nil, "raw control character refused");
		MAD_PASS_EQUAL(error.userInfo[MADReceiptV3ReasonErrorKey], @"invalid_json", "control character reason");
	}

	// Unpaired surrogate escape in a string.
	NSData *unpairedSurrogate = MADRTReplaceStringOnce(canonicalFile, @"\"sqlite3\"", @"\"sql\\uD800ite3\"");
	MAD_PASS(unpairedSurrogate != nil, "surrogate receipt constructed");
	if (unpairedSurrogate != nil) {
		error = nil;
		MAD_PASS(MADReceiptV3ParseReceipt(unpairedSurrogate, &error) == nil, "unpaired surrogate refused");
		MAD_PASS_EQUAL(error.userInfo[MADReceiptV3ReasonErrorKey], @"invalid_unicode", "unpaired surrogate reason");
	}

	// Trailing garbage after the JSON value.
	NSMutableData *trailing = [NSMutableData dataWithData:ordinaryData];
	[trailing appendData:MADRTUTF8(@"garbage")];
	error = nil;
	MAD_PASS(MADReceiptV3ParseReceipt(trailing, &error) == nil, "trailing garbage refused");
	MAD_PASS_EQUAL(error.userInfo[MADReceiptV3ReasonErrorKey], @"invalid_json", "trailing garbage reason");

	// Non-canonical / out-of-range numbers and boolean/null values.
	NSArray<NSDictionary<NSString *, NSString *> *> *numberCases = @[
		@{ @"old": @"\"rowCount\":12", @"new": @"\"rowCount\":12.0", @"reason": @"number_not_canonical" },
		@{ @"old": @"\"rowCount\":12", @"new": @"\"rowCount\":-0", @"reason": @"number_not_canonical" },
		@{ @"old": @"\"rowCount\":12", @"new": @"\"rowCount\":9007199254740992", @"reason": @"number_out_of_range" },
		@{ @"old": @"\"rowCount\":12", @"new": @"\"rowCount\":true", @"reason": @"unsupported_value_type" },
		@{ @"old": @"\"rowCount\":12", @"new": @"\"rowCount\":null", @"reason": @"unsupported_value_type" },
	];
	for (NSUInteger i = 0; i < numberCases.count; i++) {
		NSDictionary *numberCase = numberCases[i];
		NSData *mutated = MADRTReplaceStringOnce(canonicalFile, numberCase[@"old"], numberCase[@"new"]);
		MAD_PASS(mutated != nil, "numeric mutation %lu constructed", (unsigned long)i);
		if (mutated == nil) continue;
		error = nil;
		MAD_PASS(MADReceiptV3ParseReceipt(mutated, &error) == nil, "numeric mutation %lu refused", (unsigned long)i);
		MAD_PASS_EQUAL(error.userInfo[MADReceiptV3ReasonErrorKey], numberCase[@"reason"], "numeric mutation %lu reason", (unsigned long)i);
		MAD_PASS(error.code == MADReceiptV3ErrorCanonicalization, "numeric mutation %lu canonicalization code", (unsigned long)i);
		MAD_PASS_EQUAL(error.userInfo[MADReceiptV3FailureCategoryErrorKey], @"malformed_receipt", "numeric mutation %lu category", (unsigned long)i);
		MADReceiptV3ValidationResult *result = nil;
		MAD_PASS(!MADReceiptV3ValidateReceipt(mutated, expectations, &result, NULL), "numeric mutation %lu validation refuses", (unsigned long)i);
		MAD_PASS(result.receipt == nil && result.failureCategoryToken != nil, "numeric mutation %lu no partial receipt", (unsigned long)i);
	}

	// Known-future constructs are refused as unsupported before schema/digest use.
	NSArray<NSDictionary<NSString *, NSString *> *> *unsupportedMutations = @[
		@{ @"old": @"\"scheme\":\"MAD-EXECUTION-CONTEXT-V1\"",
		   @"new": @"\"scheme\":\"MAD-EXECUTION-CONTEXT-V2\"",
		   @"reason": @"unsupported_execution_context_scheme" },
		@{ @"old": @"\"scope\":\"user-local\"",
		   @"new": @"\"scope\":\"user-session\"",
		   @"reason": @"unsupported_execution_context_scope" },
		@{ @"old": @"\"scheme\":\"MAD-EXECUTION-DEFINITION-V1\"",
		   @"new": @"\"scheme\":\"MAD-EXECUTION-DEFINITION-V2\"",
		   @"reason": @"unsupported_execution_definition_scheme" },
		@{ @"old": @"\"format\":\"mad-sqlite-result\",\"version\":1",
		   @"new": @"\"format\":\"mad-sqlite-result\",\"version\":2",
		   @"reason": @"unsupported_row_storage" },
		@{ @"old": @"\"format\":\"mad-sqlite-result\"",
		   @"new": @"\"format\":\"mad-sqlite-result-v2\"",
		   @"reason": @"unsupported_row_storage" },
		@{ @"old": @"\"integrityAlgorithm\":\"sha-256\"",
		   @"new": @"\"integrityAlgorithm\":\"sha-512\"",
		   @"reason": @"unsupported_integrity_algorithm" },
		@{ @"old": @"\"requiredCapabilities\":[\"content-integrity-sha-256\"",
		   @"new": @"\"requiredCapabilities\":[\"zz-future-capability\",\"content-integrity-sha-256\"",
		   @"reason": @"unsupported_capability" },
		@{ @"old": @"\"type\":\"MADDataTypeInteger\"",
		   @"new": @"\"type\":\"MADDataTypeFutureUUID\"",
		   @"reason": @"unsupported_column_type" },
	];
	for (NSUInteger i = 0; i < unsupportedMutations.count; i++) {
		NSDictionary *mutation = unsupportedMutations[i];
		NSData *mutated = MADRTReplaceStringOnce(canonicalFile, mutation[@"old"], mutation[@"new"]);
		MAD_PASS(mutated != nil, "unsupported construct %lu constructed", (unsigned long)i);
		if (mutated == nil) continue;
		error = nil;
		MAD_PASS(MADReceiptV3ParseReceipt(mutated, &error) == nil, "unsupported construct %lu refused", (unsigned long)i);
		MAD_PASS_EQUAL(error.userInfo[MADReceiptV3ReasonErrorKey], mutation[@"reason"], "unsupported construct %lu reason", (unsigned long)i);
		MAD_PASS_EQUAL(error.userInfo[MADReceiptV3FailureCategoryErrorKey], @"unsupported_publication", "unsupported construct %lu category", (unsigned long)i);
		MAD_PASS(error.code == MADReceiptV3ErrorUnsupportedPublication, "unsupported construct %lu code", (unsigned long)i);
		MADReceiptV3ValidationResult *result = nil;
		MAD_PASS(!MADReceiptV3ValidateReceipt(mutated, expectations, &result, NULL), "unsupported construct %lu validation refuses", (unsigned long)i);
		MAD_PASS_EQUAL(result.verificationStateToken, @"unsupported", "unsupported construct %lu state", (unsigned long)i);
		MAD_PASS(result.receipt == nil, "unsupported construct %lu no partial receipt", (unsigned long)i);
	}

	// Nesting limit boundary and hostile inputs.
	NSMutableData *atLimit = [NSMutableData data];
	for (NSUInteger i = 0; i < MADReceiptV3MaximumJSONNestingDepth; i++) [atLimit appendBytes:"[" length:1];
	[atLimit appendBytes:"0" length:1];
	for (NSUInteger i = 0; i < MADReceiptV3MaximumJSONNestingDepth; i++) [atLimit appendBytes:"]" length:1];
	NSError *limitError = nil;
	NSData *atLimitCanonical = [MADReceiptV3JSON canonicalJSONDataFromData:atLimit error:&limitError];
	MAD_PASS(atLimitCanonical != nil && limitError == nil, "nesting at the documented limit is accepted");
	NSMutableData *tooDeep = [NSMutableData data];
	for (NSUInteger i = 0; i < MADReceiptV3MaximumJSONNestingDepth + 1; i++) [tooDeep appendBytes:"[" length:1];
	[tooDeep appendBytes:"0" length:1];
	for (NSUInteger i = 0; i < MADReceiptV3MaximumJSONNestingDepth + 1; i++) [tooDeep appendBytes:"]" length:1];
	MAD_PASS([MADReceiptV3JSON canonicalJSONDataFromData:tooDeep error:&limitError] == nil, "nesting above the limit is refused");
	MAD_PASS_EQUAL(limitError.userInfo[MADReceiptV3ReasonErrorKey], @"nesting_too_deep", "nesting limit reason");
	MAD_PASS([MADReceiptV3JSON canonicalJSONDataFromData:tooDeep error:NULL] == nil, "nesting limit with error:NULL");

	NSMutableData *largeTruncated = [NSMutableData dataWithBytes:"{\"a\":\"" length:6];
	NSMutableData *chunk = [NSMutableData dataWithLength:1024 * 1024];
	memset(chunk.mutableBytes, 'x', chunk.length);
	[largeTruncated appendData:chunk];
	error = nil;
	MAD_PASS(MADReceiptV3ParseReceipt(largeTruncated, &error) == nil, "large truncated receipt refused");
	MAD_PASS_EQUAL(error.userInfo[MADReceiptV3ReasonErrorKey], @"invalid_json", "large truncated reason");

	// Programmer errors raise NSInvalidArgumentException at the public entry.
	id nullArgument = MADRTNullArgument();
	MADRT_EXPECT_INVALID_ARGUMENT(((void)MADReceiptV3ParseReceipt(nullArgument, NULL)), "nil data parse raises");
	MADRT_EXPECT_INVALID_ARGUMENT(((void)MADReceiptV3ValidateReceipt(nullArgument, expectations, NULL, NULL)), "nil data validate raises");
	MADRT_EXPECT_INVALID_ARGUMENT(((void)MADReceiptV3ValidateReceipt(ordinaryData, nullArgument, NULL, NULL)), "nil expectations raises");
	MADRT_EXPECT_INVALID_ARGUMENT(((void)[MADReceiptV3JSON canonicalJSONDataFromData:nullArgument error:NULL]), "nil canonical JSON raises");
	MADRT_EXPECT_INVALID_ARGUMENT(((void)[MADReceiptV3JSON isCanonicalReceiptFileData:nullArgument reason:NULL]), "nil framing data raises");
	MADRT_EXPECT_INVALID_ARGUMENT(((void)MADReceiptV3MetadataSHA256ForCanonicalPayloadData(nullArgument)), "nil payload digest raises");
	MADRT_EXPECT_INVALID_ARGUMENT(((void)[MADReceiptV3MapMarker markerWithDictionary:nullArgument error:NULL]), "nil marker dictionary raises");
}

#pragma mark - Semantic mutations with recomputed metadata digests

static NSData *MADRTMutatedReceiptWithRecomputedDigest(NSData *payload, NSData *file,
														NSString *oldDigest, NSString *oldJSON, NSString *newJSON) {
	NSData *oldData = MADRTUTF8(oldJSON);
	NSData *newData = MADRTUTF8(newJSON);
	NSData *mutatedPayload = MADRTReplaceBytesOnce(payload, oldData, newData);
	if (mutatedPayload == nil) return nil;
	NSString *newDigest = MADReceiptV3MetadataSHA256ForCanonicalPayloadData(mutatedPayload);
	NSData *mutatedFile = MADRTReplaceBytesOnce(file, oldData, newData);
	if (mutatedFile == nil) return nil;
	return MADRTReplaceBytesOnce(mutatedFile, MADRTUTF8(oldDigest), MADRTUTF8(newDigest));
}

static void testSemanticMutationRecomputedDigests(void) {
	NSDictionary *ordinaryExpected = MADRTDictionaryValue(MADRTFixtureJSON(@"examples/ordinary/expected.json"));
	NSData *payload = MADRTBase64(MADRTStringValue(MADRTDictionaryValue(ordinaryExpected[@"canonicalMetadataPayload"])[@"base64"]));
	NSData *file = MADRTBase64(MADRTStringValue(MADRTDictionaryValue(ordinaryExpected[@"canonicalReceiptFile"])[@"base64"]));
	NSString *oldDigest = MADRTStringValue(ordinaryExpected[@"expectedMetadataSha256"]);
	NSData *ordinaryData = MADRTFixtureData(@"examples/ordinary/receipt.json");
	NSDictionary *facts = MADRTDictionaryValue(MADRTDictionaryValue(MADRTFixtureJSON(@"cases.json"))[@"bundles"][@"ordinary"]);
	MADReceiptV3Expectations *expectations = MADRTExpectationsFromFacts(facts, MADRTReceiptRootGeneration(ordinaryData));
	MAD_PASS(payload != nil && file != nil && oldDigest != nil, "ordinary canonical fixtures available");

	NSArray<NSDictionary<NSString *, id> *> *cases = @[
		@{ @"label": @"column encoding mismatch",
		   @"old": @"{\"encoding\":\"string\",\"key\":\"\\\"ledger0\\\".\\\"region\\\"\",\"type\":\"MADDataTypeString\"}",
		   @"new": @"{\"encoding\":\"number\",\"key\":\"\\\"ledger0\\\".\\\"region\\\"\",\"type\":\"MADDataTypeString\"}",
		   @"recompute": @YES, @"category": @"inconsistent_metadata", @"reason": @"column_encoding_mismatch" },
		@{ @"label": @"scale on unsupported type",
		   @"old": @"{\"encoding\":\"string\",\"key\":\"\\\"ledger0\\\".\\\"note\\\"\",\"type\":\"MADDataTypeString\"}",
		   @"new": @"{\"encoding\":\"string\",\"key\":\"\\\"ledger0\\\".\\\"note\\\"\",\"scale\":2,\"type\":\"MADDataTypeString\"}",
		   @"recompute": @YES, @"category": @"inconsistent_metadata", @"reason": @"column_scale_unsupported_type" },
		@{ @"label": @"scale zero",
		   @"old": @"{\"encoding\":\"decimal-string\",\"key\":\"\\\"ledger0\\\".\\\"amount\\\"\",\"scale\":2,\"type\":\"MADDataTypeDecimal\"}",
		   @"new": @"{\"encoding\":\"decimal-string\",\"key\":\"\\\"ledger0\\\".\\\"amount\\\"\",\"scale\":0,\"type\":\"MADDataTypeDecimal\"}",
		   @"recompute": @NO, @"category": @"malformed_receipt", @"reason": @"invalid_field_value" },
		@{ @"label": @"scale above range",
		   @"old": @"{\"encoding\":\"decimal-string\",\"key\":\"\\\"ledger0\\\".\\\"amount\\\"\",\"scale\":2,\"type\":\"MADDataTypeDecimal\"}",
		   @"new": @"{\"encoding\":\"decimal-string\",\"key\":\"\\\"ledger0\\\".\\\"amount\\\"\",\"scale\":39,\"type\":\"MADDataTypeDecimal\"}",
		   @"recompute": @NO, @"category": @"malformed_receipt", @"reason": @"invalid_field_value" },
		@{ @"label": @"publication identity collision",
		   @"old": @"198b4209-43d6-4df7-ae23-8785af19469d",
		   @"new": @"f069027c-b600-434c-a6ab-191cf66934fe",
		   @"recompute": @YES, @"category": @"inconsistent_metadata", @"reason": @"publication_id_collision" },
		@{ @"label": @"executedAt after publishedAt",
		   @"old": @"2026-12-27T00:00:00Z",
		   @"new": @"2026-12-27T00:06:00Z",
		   @"recompute": @YES, @"category": @"inconsistent_metadata", @"reason": @"executed_after_published" },
		@{ @"label": @"invalid calendar date",
		   @"old": @"2026-12-27T00:05:00Z",
		   @"new": @"2026-02-30T00:05:00Z",
		   @"recompute": @YES, @"category": @"inconsistent_metadata", @"reason": @"invalid_timestamp" },
	];
	for (NSUInteger i = 0; i < cases.count; i++) {
		NSDictionary *mutation = cases[i];
		NSString *label = mutation[@"label"];
		BOOL recompute = [mutation[@"recompute"] boolValue];
		NSData *mutated = recompute ?
			MADRTMutatedReceiptWithRecomputedDigest(payload, file, oldDigest, mutation[@"old"], mutation[@"new"]) :
			MADRTReplaceStringOnce(file, mutation[@"old"], mutation[@"new"]);
		MAD_PASS(mutated != nil, "%s: mutation constructed", MADRTCString(label));
		if (mutated == nil) continue;
		NSString *framingReason = nil;
		MAD_PASS([MADReceiptV3JSON isCanonicalReceiptFileData:mutated reason:&framingReason],
				 "%s: mutated receipt remains canonical (%s)", MADRTCString(label), MADRTCString(framingReason));
		MADReceiptV3ValidationResult *result = nil;
		NSError *error = nil;
		BOOL ok = MADReceiptV3ValidateReceipt(mutated, expectations, &result, &error);
		MAD_PASS(!ok, "%s: refused", MADRTCString(label));
		MAD_PASS_EQUAL(result.failureCategoryToken, mutation[@"category"], "%s: category", MADRTCString(label));
		MAD_PASS_EQUAL(result.reasonToken, mutation[@"reason"], "%s: reason", MADRTCString(label));
		MAD_PASS(result.receipt == nil && error != nil, "%s: no partial success", MADRTCString(label));
		MADReceiptV3Receipt *parsed = MADReceiptV3ParseReceipt(mutated, NULL);
		MAD_PASS(parsed == nil, "%s: internal parse refuses mutation", MADRTCString(label));
	}

	// Metadata digest mismatch without checksum update.
	NSData *timestampOnly = MADRTReplaceStringOnce(file, @"2026-12-27T00:05:00Z", @"2026-12-27T00:05:01Z");
	MAD_PASS(timestampOnly != nil, "timestamp-only mutation constructed");
	MADReceiptV3ValidationResult *result = nil;
	NSError *error = nil;
	MAD_PASS(!MADReceiptV3ValidateReceipt(timestampOnly, expectations, &result, &error), "stale digest refused");
	MAD_PASS(result.failureCategory == MADReceiptV3FailureCategoryInconsistentMetadata, "stale digest category");
	MAD_PASS_EQUAL(result.reasonToken, @"metadata_digest_mismatch", "stale digest reason");
	MAD_PASS(error.code == MADReceiptV3ErrorMetadataDigestMismatch, "stale digest error code");
}

#pragma mark - Context and source identity classification

static void testContextAndSourceClassificationDecisions(void) {
	NSDictionary *manifest = MADRTDictionaryValue(MADRTFixtureJSON(@"cases.json"));
	NSDictionary *bundles = MADRTDictionaryValue(manifest[@"bundles"]);
	NSDictionary *ordinaryFacts = MADRTDictionaryValue(bundles[@"ordinary"]);
	NSData *ordinaryData = MADRTFixtureData(@"examples/ordinary/receipt.json");
	MADReceiptV3Expectations *ordinaryExpectations = MADRTExpectationsFromFacts(ordinaryFacts, MADRTReceiptRootGeneration(ordinaryData));
	MADReceiptV3Receipt *ordinaryReceipt = MADReceiptV3ParseReceipt(ordinaryData, NULL);
	MAD_PASS(ordinaryReceipt != nil, "ordinary receipt parses");
	NSString *expectedKeyId = ordinaryReceipt.executionContext.keyId;

	// Coherent receipt with matching binding but a different supplied current keyId.
	MADReceiptV3Expectations *wrongKeyId = MADRTMakeExpectations(
		ordinaryExpectations.executionDefinitionDigest, ([NSString stringWithFormat:@"%064d", 0]),
		ordinaryExpectations.executionContextBinding, ordinaryExpectations.expectedSources,
		ordinaryExpectations.requiredNodeIdentifiers, ordinaryExpectations.parameterDeclared,
		ordinaryExpectations.parameterDeclarationDigest, ordinaryExpectations.parameterValueFingerprint,
		ordinaryExpectations.mapObservations, ordinaryExpectations.auxiliaryStableMapMarker,
		ordinaryExpectations.currentDocumentRevisionSha256);
	MADReceiptV3ValidationResult *result = nil;
	NSError *error = nil;
	MAD_PASS(!MADReceiptV3ValidateReceipt(ordinaryData, wrongKeyId, &result, &error), "keyId mismatch refused");
	MAD_PASS(result.failureCategory == MADReceiptV3FailureCategoryContextIncompatible, "keyId mismatch category");
	MAD_PASS_EQUAL(result.reasonToken, @"context_key_mismatch", "keyId mismatch reason");
	MAD_PASS(result.verificationState == MADReceiptV3VerificationStateContextIncompatible, "keyId mismatch state");
	MAD_PASS(MADReceiptV3ParseReceipt(ordinaryData, NULL) != nil, "keyId mismatch receipt itself is internally valid");

	// Matching current keyId is checked and reported.
	MADReceiptV3Expectations *matchingKeyId = MADRTMakeExpectations(
		ordinaryExpectations.executionDefinitionDigest, expectedKeyId,
		ordinaryExpectations.executionContextBinding, ordinaryExpectations.expectedSources,
		ordinaryExpectations.requiredNodeIdentifiers, ordinaryExpectations.parameterDeclared,
		ordinaryExpectations.parameterDeclarationDigest, ordinaryExpectations.parameterValueFingerprint,
		ordinaryExpectations.mapObservations, ordinaryExpectations.auxiliaryStableMapMarker,
		ordinaryExpectations.currentDocumentRevisionSha256);
	MAD_PASS(MADReceiptV3ValidateReceipt(ordinaryData, matchingKeyId, &result, NULL), "matching keyId accepted");
	MAD_PASS((result.checkedFacts & MADReceiptV3CheckedFactsExecutionContextKeyId) != 0, "keyId check recorded");
	MAD_PASS_EQUAL(result.verificationStateToken, @"metadata_validated", "matching keyId state");

	// A coherent receipt whose execution context differs from the supplied current
	// context is context_incompatible even though the receipt is internally valid.
	NSData *bindingMismatchData = MADRTFixtureData(@"negative/semantic/context-binding-mismatch.json");
	MADReceiptV3Expectations *bindingExpectations = MADRTExpectationsFromFacts(ordinaryFacts,
		MADRTReceiptRootGeneration(bindingMismatchData));
	MADReceiptV3ValidationResult *bindingResult = nil;
	error = nil;
	MAD_PASS(!MADReceiptV3ValidateReceipt(bindingMismatchData, bindingExpectations, &bindingResult, &error),
			 "context binding mismatch refused");
	MAD_PASS(bindingResult.failureCategory == MADReceiptV3FailureCategoryContextIncompatible, "binding mismatch category");
	MAD_PASS_EQUAL(bindingResult.reasonToken, @"context_binding_mismatch", "binding mismatch reason");
	MAD_PASS(MADReceiptV3ParseReceipt(bindingMismatchData, NULL) != nil, "binding mismatch receipt is internally coherent");

	// Internal contradiction: sources[].identity.keyId differs from the receipt's
	// own executionContext.keyId -> inconsistent_metadata, even when the supplied
	// current context also differs (decision C).
	NSData *sourceKeyMismatchData = MADRTFixtureData(@"negative/semantic/source-identity-keyid-mismatch.json");
	MADReceiptV3Expectations *contradictoryExpectations = MADRTMakeExpectations(
		ordinaryExpectations.executionDefinitionDigest, ([NSString stringWithFormat:@"%064d", 1]),
		([NSString stringWithFormat:@"%064d", 2]), ordinaryExpectations.expectedSources,
		ordinaryExpectations.requiredNodeIdentifiers, ordinaryExpectations.parameterDeclared,
		ordinaryExpectations.parameterDeclarationDigest, ordinaryExpectations.parameterValueFingerprint,
		ordinaryExpectations.mapObservations, ordinaryExpectations.auxiliaryStableMapMarker,
		ordinaryExpectations.currentDocumentRevisionSha256);
	MADReceiptV3ValidationResult *contradictionResult = nil;
	error = nil;
	MAD_PASS(!MADReceiptV3ValidateReceipt(sourceKeyMismatchData, contradictoryExpectations, &contradictionResult, &error),
			 "source key contradiction refused");
	MAD_PASS(contradictionResult.failureCategory == MADReceiptV3FailureCategoryInconsistentMetadata,
			 "internal source key contradiction is inconsistent_metadata, not context_incompatible");
	MAD_PASS_EQUAL(contradictionResult.reasonToken, @"source_key_mismatch", "source key contradiction reason");
	MAD_PASS(MADReceiptV3ParseReceipt(sourceKeyMismatchData, NULL) == nil, "source key contradiction fails internal parse");

	// Execution definition mismatch is definition_incompatible (receipt is otherwise coherent).
	NSData *definitionMismatchData = MADRTFixtureData(@"negative/semantic/execution-definition-mismatch.json");
	MADReceiptV3Expectations *definitionExpectations = MADRTExpectationsFromFacts(ordinaryFacts,
		MADRTReceiptRootGeneration(definitionMismatchData));
	MADReceiptV3ValidationResult *definitionResult = nil;
	error = nil;
	MAD_PASS(!MADReceiptV3ValidateReceipt(definitionMismatchData, definitionExpectations, &definitionResult, &error),
			 "definition mismatch refused");
	MAD_PASS(definitionResult.failureCategory == MADReceiptV3FailureCategoryDefinitionIncompatible, "definition mismatch category");
	MAD_PASS_EQUAL(definitionResult.reasonToken, @"execution_definition_mismatch", "definition mismatch reason");
	MAD_PASS(definitionResult.verificationState == MADReceiptV3VerificationStateDefinitionIncompatible, "definition mismatch state");
	MAD_PASS(MADReceiptV3ParseReceipt(definitionMismatchData, NULL) != nil, "definition mismatch receipt parses");
}

#pragma mark - Evidence availability, checked facts and warnings

static void testEvidenceAvailabilityAndCheckedFacts(void) {
	NSDictionary *manifest = MADRTDictionaryValue(MADRTFixtureJSON(@"cases.json"));
	NSDictionary *bundles = MADRTDictionaryValue(manifest[@"bundles"]);
	NSDictionary *ordinaryFacts = MADRTDictionaryValue(bundles[@"ordinary"]);
	NSData *ordinaryData = MADRTFixtureData(@"examples/ordinary/receipt.json");
	MADReceiptV3Receipt *ordinaryReceipt = MADReceiptV3ParseReceipt(ordinaryData, NULL);
	MAD_PASS(ordinaryReceipt != nil, "ordinary receipt parses");
	MADReceiptV3Expectations *base = MADRTExpectationsFromFacts(ordinaryFacts, ordinaryReceipt.generation);
	MAD_PASS(base != nil, "base expectations built");
	NSString *rootGeneration = ordinaryReceipt.generation;

	// Each required external fact that is unavailable fails closed without
	// being classified as a receipt defect.
	NSArray<NSDictionary *> *unavailable = @[
		@{ @"label": @"definition digest unavailable", @"reason": @"execution_definition_evidence_unavailable",
		   @"expectations": MADRTMakeExpectations(nil, base.executionContextKeyId, base.executionContextBinding, base.expectedSources,
			base.requiredNodeIdentifiers, base.parameterDeclared, base.parameterDeclarationDigest,
			base.parameterValueFingerprint, base.mapObservations, base.auxiliaryStableMapMarker,
			base.currentDocumentRevisionSha256) },
		@{ @"label": @"context binding unavailable", @"reason": @"execution_context_binding_evidence_unavailable",
		   @"expectations": MADRTMakeExpectations(base.executionDefinitionDigest, base.executionContextKeyId, nil, base.expectedSources,
			base.requiredNodeIdentifiers, base.parameterDeclared, base.parameterDeclarationDigest,
			base.parameterValueFingerprint, base.mapObservations, base.auxiliaryStableMapMarker,
			base.currentDocumentRevisionSha256) },
		@{ @"label": @"sources unavailable", @"reason": @"sources_evidence_unavailable",
		   @"expectations": MADRTMakeExpectations(base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding, nil,
			base.requiredNodeIdentifiers, base.parameterDeclared, base.parameterDeclarationDigest,
			base.parameterValueFingerprint, base.mapObservations, base.auxiliaryStableMapMarker,
			base.currentDocumentRevisionSha256) },
		@{ @"label": @"node plan unavailable", @"reason": @"node_plan_evidence_unavailable",
		   @"expectations": MADRTMakeExpectations(base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding, base.expectedSources,
			nil, base.parameterDeclared, base.parameterDeclarationDigest,
			base.parameterValueFingerprint, base.mapObservations, base.auxiliaryStableMapMarker,
			base.currentDocumentRevisionSha256) },
		@{ @"label": @"parameter declaration availability unavailable", @"reason": @"parameter_evidence_unavailable",
		   @"expectations": MADRTMakeExpectations(base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding, base.expectedSources,
			base.requiredNodeIdentifiers, nil, base.parameterDeclarationDigest,
			base.parameterValueFingerprint, base.mapObservations, base.auxiliaryStableMapMarker,
			base.currentDocumentRevisionSha256) },
		@{ @"label": @"map observations unavailable", @"reason": @"map_observations_evidence_unavailable",
		   @"expectations": MADRTMakeExpectations(base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding, base.expectedSources,
			base.requiredNodeIdentifiers, base.parameterDeclared, base.parameterDeclarationDigest,
			base.parameterValueFingerprint, nil, base.auxiliaryStableMapMarker,
			base.currentDocumentRevisionSha256) },
	];
	for (NSDictionary *entry in unavailable) {
		NSString *label = entry[@"label"];
		NSString *reason = entry[@"reason"];
		MADReceiptV3Expectations *expectationVariant = entry[@"expectations"];
		MADReceiptV3ValidationResult *result = nil;
		NSError *error = nil;
		BOOL ok = MADReceiptV3ValidateReceipt(ordinaryData, expectationVariant, &result, &error);
		MAD_PASS(!ok, "%s: refused", MADRTCString(label));
		MAD_PASS(result != nil && result.receipt == nil && !result.metadataValidated, "%s: no successful receipt", MADRTCString(label));
		MAD_PASS(result.failureCategory == MADReceiptV3FailureCategoryNone, "%s: not a receipt failure category", MADRTCString(label));
		MAD_PASS(result.failureCategoryToken == nil, "%s: no failure category token", MADRTCString(label));
		MAD_PASS(result.verificationState == MADReceiptV3VerificationStateVerificationEvidenceUnavailable, "%s: evidence unavailable state", MADRTCString(label));
		MAD_PASS_EQUAL(result.verificationStateToken, @"verification_evidence_unavailable", "%s: state token", MADRTCString(label));
		MAD_PASS_EQUAL(result.reasonToken, reason, "%s: reason", MADRTCString(label));
		MAD_PASS_EQUAL(error.domain, MADReceiptV3ErrorDomain, "%s: error domain", MADRTCString(label));
		MAD_PASS(error.code == MADReceiptV3ErrorVerificationEvidenceUnavailable, "%s: error code", MADRTCString(label));
		MAD_PASS_EQUAL(error.userInfo[MADReceiptV3ReasonErrorKey], reason, "%s: error reason", MADRTCString(label));
		MAD_PASS(error.userInfo[MADReceiptV3FailureCategoryErrorKey] == nil, "%s: no receipt failure category on evidence error", MADRTCString(label));

		MADReceiptV3ValidationResult *nullErrorResult = nil;
		MAD_PASS(!MADReceiptV3ValidateReceipt(ordinaryData, expectationVariant, &nullErrorResult, NULL),
				 "%s: refused with error:NULL", MADRTCString(label));
		MAD_PASS_EQUAL(nullErrorResult.verificationStateToken, @"verification_evidence_unavailable", "%s: error:NULL state", MADRTCString(label));
		MAD_PASS_EQUAL(nullErrorResult.reasonToken, reason, "%s: error:NULL reason", MADRTCString(label));
		MAD_PASS(!MADReceiptV3ValidateReceipt(ordinaryData, expectationVariant, NULL, NULL),
				 "%s: refused with NULL result and error", MADRTCString(label));
	}

	// Missing map observation for an entry.
	NSMutableDictionary *missingObservation = [NSMutableDictionary dictionaryWithDictionary:base.mapObservations ?: @{}];
	[missingObservation removeObjectForKey:rootGeneration];
	MADReceiptV3Expectations *missingObservationExpectations = MADRTMakeExpectations(
		base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding, base.expectedSources,
		base.requiredNodeIdentifiers, base.parameterDeclared, base.parameterDeclarationDigest,
		base.parameterValueFingerprint, [missingObservation copy], base.auxiliaryStableMapMarker,
		base.currentDocumentRevisionSha256);
	MADReceiptV3ValidationResult *result = nil;
	MAD_PASS(!MADReceiptV3ValidateReceipt(ordinaryData, missingObservationExpectations, &result, NULL), "missing map observation refused");
	MAD_PASS_EQUAL(result.reasonToken, @"map_observation_missing", "missing map observation reason");
	MAD_PASS(result.verificationState == MADReceiptV3VerificationStateVerificationEvidenceUnavailable, "missing map observation state");

	// Parameterized document with declared parameter binding evidence unavailable.
	NSData *parameterizedData = MADRTFixtureData(@"examples/parameterized/receipt.json");
	NSDictionary *parameterizedFacts = MADRTDictionaryValue(bundles[@"parameterized"]);
	MADReceiptV3Receipt *parameterizedReceipt = MADReceiptV3ParseReceipt(parameterizedData, NULL);
	MADReceiptV3Expectations *parameterizedBase = MADRTExpectationsFromFacts(parameterizedFacts, parameterizedReceipt.generation);
	MADReceiptV3Expectations *missingDeclaration = MADRTMakeExpectations(
		parameterizedBase.executionDefinitionDigest, nil, parameterizedBase.executionContextBinding,
		parameterizedBase.expectedSources, parameterizedBase.requiredNodeIdentifiers,
		parameterizedBase.parameterDeclared, nil, parameterizedBase.parameterValueFingerprint,
		parameterizedBase.mapObservations, parameterizedBase.auxiliaryStableMapMarker,
		parameterizedBase.currentDocumentRevisionSha256);
	MAD_PASS(!MADReceiptV3ValidateReceipt(parameterizedData, missingDeclaration, &result, NULL), "missing parameter declaration evidence refused");
	MAD_PASS_EQUAL(result.reasonToken, @"parameter_binding_evidence_unavailable", "missing parameter declaration reason");
	MADReceiptV3Expectations *missingFingerprint = MADRTMakeExpectations(
		parameterizedBase.executionDefinitionDigest, nil, parameterizedBase.executionContextBinding,
		parameterizedBase.expectedSources, parameterizedBase.requiredNodeIdentifiers,
		parameterizedBase.parameterDeclared, parameterizedBase.parameterDeclarationDigest, nil,
		parameterizedBase.mapObservations, parameterizedBase.auxiliaryStableMapMarker,
		parameterizedBase.currentDocumentRevisionSha256);
	MAD_PASS(!MADReceiptV3ValidateReceipt(parameterizedData, missingFingerprint, &result, NULL), "missing parameter fingerprint evidence refused");
	MAD_PASS_EQUAL(result.reasonToken, @"parameter_binding_evidence_unavailable", "missing parameter fingerprint reason");

	// Optional observed map digest/length: the metadata validation still succeeds
	// but must not claim map content identity was checked.
	MADReceiptV3MapObservation *baseObservation = base.mapObservations[rootGeneration];
	MAD_PASS(baseObservation.marker != nil, "base observation carries a marker");
	MADReceiptV3MapObservation *markerOnly = MADRTAutorelease([[MADReceiptV3MapObservation alloc]
		initWithMarkerState:MADReceiptV3MapMarkerStatePresent marker:baseObservation.marker
		observedColumnMapSha256:nil observedColumnMapBytes:nil]);
	MADReceiptV3Expectations *markerOnlyExpectations = MADRTMakeExpectations(
		base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding, base.expectedSources,
		base.requiredNodeIdentifiers, base.parameterDeclared, base.parameterDeclarationDigest,
		base.parameterValueFingerprint, @{rootGeneration: markerOnly}, base.auxiliaryStableMapMarker,
		base.currentDocumentRevisionSha256);
	MAD_PASS(MADReceiptV3ValidateReceipt(ordinaryData, markerOnlyExpectations, &result, NULL), "marker-only observation accepted");
	MAD_PASS((result.checkedFacts & MADReceiptV3CheckedFactsMapAssociations) != 0, "map associations recorded");
	MAD_PASS((result.checkedFacts & MADReceiptV3CheckedFactsMapContentIdentity) == 0, "map content identity not claimed without evidence");
	MADReceiptV3MapObservation *shaOnly = MADRTAutorelease([[MADReceiptV3MapObservation alloc]
		initWithMarkerState:MADReceiptV3MapMarkerStatePresent marker:baseObservation.marker
		observedColumnMapSha256:baseObservation.observedColumnMapSha256 observedColumnMapBytes:nil]);
	MADReceiptV3Expectations *shaOnlyExpectations = MADRTMakeExpectations(
		base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding, base.expectedSources,
		base.requiredNodeIdentifiers, base.parameterDeclared, base.parameterDeclarationDigest,
		base.parameterValueFingerprint, @{rootGeneration: shaOnly}, base.auxiliaryStableMapMarker,
		base.currentDocumentRevisionSha256);
	MAD_PASS(MADReceiptV3ValidateReceipt(ordinaryData, shaOnlyExpectations, &result, NULL), "partial map observation accepted");
	MAD_PASS((result.checkedFacts & MADReceiptV3CheckedFactsMapContentIdentity) == 0, "partial map observation does not claim content identity");

	// Map content identity mismatches.
	MADReceiptV3MapObservation *wrongSha = MADRTAutorelease([[MADReceiptV3MapObservation alloc]
		initWithMarkerState:MADReceiptV3MapMarkerStatePresent marker:baseObservation.marker
		observedColumnMapSha256:[NSString stringWithFormat:@"%064d", 0]
		observedColumnMapBytes:baseObservation.observedColumnMapBytes]);
	MADReceiptV3Expectations *wrongShaExpectations = MADRTMakeExpectations(
		base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding, base.expectedSources,
		base.requiredNodeIdentifiers, base.parameterDeclared, base.parameterDeclarationDigest,
		base.parameterValueFingerprint, @{rootGeneration: wrongSha}, base.auxiliaryStableMapMarker,
		base.currentDocumentRevisionSha256);
	MAD_PASS(!MADReceiptV3ValidateReceipt(ordinaryData, wrongShaExpectations, &result, NULL), "observed map sha mismatch refused");
	MAD_PASS_EQUAL(result.reasonToken, @"map_content_identity_mismatch", "observed map sha mismatch reason");
	MADReceiptV3MapObservation *wrongBytes = MADRTAutorelease([[MADReceiptV3MapObservation alloc]
		initWithMarkerState:MADReceiptV3MapMarkerStatePresent marker:baseObservation.marker
		observedColumnMapSha256:baseObservation.observedColumnMapSha256
		observedColumnMapBytes:[NSNumber numberWithUnsignedLongLong:
			[baseObservation.observedColumnMapBytes unsignedLongLongValue] + 1]]);
	MADReceiptV3Expectations *wrongBytesExpectations = MADRTMakeExpectations(
		base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding, base.expectedSources,
		base.requiredNodeIdentifiers, base.parameterDeclared, base.parameterDeclarationDigest,
		base.parameterValueFingerprint, @{rootGeneration: wrongBytes}, base.auxiliaryStableMapMarker,
		base.currentDocumentRevisionSha256);
	MAD_PASS(!MADReceiptV3ValidateReceipt(ordinaryData, wrongBytesExpectations, &result, NULL), "observed map bytes mismatch refused");
	MAD_PASS_EQUAL(result.reasonToken, @"map_content_identity_mismatch", "observed map bytes mismatch reason");

	// Malformed and absent marker observations.
	MADReceiptV3MapObservation *malformed = MADRTAutorelease([[MADReceiptV3MapObservation alloc]
		initWithMarkerState:MADReceiptV3MapMarkerStateMalformed marker:nil
		observedColumnMapSha256:baseObservation.observedColumnMapSha256 observedColumnMapBytes:baseObservation.observedColumnMapBytes]);
	MADReceiptV3Expectations *malformedExpectations = MADRTMakeExpectations(
		base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding, base.expectedSources,
		base.requiredNodeIdentifiers, base.parameterDeclared, base.parameterDeclarationDigest,
		base.parameterValueFingerprint, @{rootGeneration: malformed}, base.auxiliaryStableMapMarker,
		base.currentDocumentRevisionSha256);
	MAD_PASS(!MADReceiptV3ValidateReceipt(ordinaryData, malformedExpectations, &result, NULL), "malformed marker refused");
	MAD_PASS_EQUAL(result.reasonToken, @"map_marker_malformed", "malformed marker reason");
	MADReceiptV3MapObservation *absent = MADRTAutorelease([[MADReceiptV3MapObservation alloc]
		initWithMarkerState:MADReceiptV3MapMarkerStateAbsent marker:nil
		observedColumnMapSha256:baseObservation.observedColumnMapSha256 observedColumnMapBytes:baseObservation.observedColumnMapBytes]);
	MADReceiptV3Expectations *absentExpectations = MADRTMakeExpectations(
		base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding, base.expectedSources,
		base.requiredNodeIdentifiers, base.parameterDeclared, base.parameterDeclarationDigest,
		base.parameterValueFingerprint, @{rootGeneration: absent}, base.auxiliaryStableMapMarker,
		base.currentDocumentRevisionSha256);
	MAD_PASS(!MADReceiptV3ValidateReceipt(ordinaryData, absentExpectations, &result, NULL), "absent marker refused");
	MAD_PASS_EQUAL(result.reasonToken, @"map_marker_missing", "absent marker reason");

	// Document revision provenance warning and checked-fact honesty.
	MADReceiptV3Expectations *noRevision = MADRTMakeExpectations(
		base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding, base.expectedSources,
		base.requiredNodeIdentifiers, base.parameterDeclared, base.parameterDeclarationDigest,
		base.parameterValueFingerprint, base.mapObservations, base.auxiliaryStableMapMarker, nil);
	MAD_PASS(MADReceiptV3ValidateReceipt(ordinaryData, noRevision, &result, NULL), "no document revision accepted");
	MAD_PASS((result.checkedFacts & MADReceiptV3CheckedFactsDocumentRevision) == 0, "document revision not claimed when unavailable");
	MAD_PASS(result.warnings.count == 0, "no revision warning when unavailable");
	MADReceiptV3Expectations *differentRevision = MADRTMakeExpectations(
		base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding, base.expectedSources,
		base.requiredNodeIdentifiers, base.parameterDeclared, base.parameterDeclarationDigest,
		base.parameterValueFingerprint, base.mapObservations, base.auxiliaryStableMapMarker,
		[NSString stringWithFormat:@"%064d", 10]);
	MAD_PASS(MADReceiptV3ValidateReceipt(ordinaryData, differentRevision, &result, NULL), "presentation-only revision difference accepted");
	MAD_PASS((result.checkedFacts & MADReceiptV3CheckedFactsDocumentRevision) != 0, "document revision checked");
	MAD_PASS(result.warnings.count == 1, "one warning for presentation-only revision difference");
	MAD_PASS(MADRTContainsWarning(result.warnings, @"presentation_only_revision_difference"), "revision warning token");

	// Auxiliary stable map marker observation.
	MADReceiptV3Expectations *noAuxiliary = MADRTMakeExpectations(
		base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding, base.expectedSources,
		base.requiredNodeIdentifiers, base.parameterDeclared, base.parameterDeclarationDigest,
		base.parameterValueFingerprint, base.mapObservations, nil, base.currentDocumentRevisionSha256);
	MAD_PASS(MADReceiptV3ValidateReceipt(ordinaryData, noAuxiliary, &result, NULL), "no auxiliary marker observation accepted");
	MAD_PASS((result.checkedFacts & MADReceiptV3CheckedFactsAuxiliaryStableMap) == 0, "auxiliary marker not claimed");
	MAD_PASS(result.warnings.count == 0, "no auxiliary warning without observation");
	MADReceiptV3MapMarker *wrongGenerationAuxiliary = MADRTAutorelease([[MADReceiptV3MapMarker alloc]
		initWithSchema:MADReceiptV3MapMarkerSchemaName
		publicationId:ordinaryReceipt.publicationId
		entryGeneration:@"11111111-1111-4111-8111-111111111111"
		queryIdentifier:@"0" receiptVersion:3]);
	MADReceiptV3Expectations *currentBadAuxiliary = MADRTMakeExpectations(
		base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding, base.expectedSources,
		base.requiredNodeIdentifiers, base.parameterDeclared, base.parameterDeclarationDigest,
		base.parameterValueFingerprint, base.mapObservations, wrongGenerationAuxiliary,
		base.currentDocumentRevisionSha256);
	MAD_PASS(!MADReceiptV3ValidateReceipt(ordinaryData, currentBadAuxiliary, &result, NULL),
			 "current auxiliary marker disagreeing with root refused");
	MAD_PASS_EQUAL(result.reasonToken, @"auxiliary_stable_map_marker_mismatch", "current auxiliary marker mismatch reason");
	MADReceiptV3MapMarker *staleAuxiliary = MADRTAutorelease([[MADReceiptV3MapMarker alloc]
		initWithSchema:MADReceiptV3MapMarkerSchemaName
		publicationId:@"22222222-2222-4222-8222-222222222222"
		entryGeneration:@"11111111-1111-4111-8111-111111111111"
		queryIdentifier:@"0" receiptVersion:3]);
	MADReceiptV3Expectations *staleAuxiliaryExpectations = MADRTMakeExpectations(
		base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding, base.expectedSources,
		base.requiredNodeIdentifiers, base.parameterDeclared, base.parameterDeclarationDigest,
		base.parameterValueFingerprint, base.mapObservations, staleAuxiliary,
		base.currentDocumentRevisionSha256);
	MAD_PASS(MADReceiptV3ValidateReceipt(ordinaryData, staleAuxiliaryExpectations, &result, NULL),
			 "stale auxiliary marker warned, not refused");
	MAD_PASS((result.checkedFacts & MADReceiptV3CheckedFactsAuxiliaryStableMap) != 0, "auxiliary marker checked");
	MAD_PASS(MADRTContainsWarning(result.warnings, @"stale_auxiliary_stable_map"), "stale auxiliary warning token");
}


#pragma mark - Checked-fact policy on success and failure

static void testCheckedFactPolicyOnSuccessAndFailure(void) {
	NSDictionary *manifest = MADRTDictionaryValue(MADRTFixtureJSON(@"cases.json"));
	NSDictionary *bundles = MADRTDictionaryValue(manifest[@"bundles"]);
	NSDictionary *ordinaryFacts = MADRTDictionaryValue(bundles[@"ordinary"]);
	NSData *ordinaryData = MADRTFixtureData(@"examples/ordinary/receipt.json");
	MADReceiptV3Receipt *ordinaryReceipt = MADReceiptV3ParseReceipt(ordinaryData, NULL);
	MAD_PASS(ordinaryReceipt != nil, "ordinary receipt parses");
	MADReceiptV3Expectations *base = MADRTExpectationsFromFacts(ordinaryFacts, ordinaryReceipt.generation);
	MAD_PASS(base != nil, "ordinary expectations built");
	NSDictionary *ordinaryExpected = MADRTDictionaryValue(MADRTFixtureJSON(@"examples/ordinary/expected.json"));
	NSData *payload = MADRTBase64(MADRTStringValue(MADRTDictionaryValue(ordinaryExpected[@"canonicalMetadataPayload"])[@"base64"]));
	NSData *canonicalFile = MADRTBase64(MADRTStringValue(MADRTDictionaryValue(ordinaryExpected[@"canonicalReceiptFile"])[@"base64"]));
	NSString *oldDigest = MADRTStringValue(ordinaryExpected[@"expectedMetadataSha256"]);
	MAD_PASS(payload != nil && canonicalFile != nil && oldDigest != nil, "ordinary canonical fixtures available");

	const MADReceiptV3CheckedFacts metadata = MADReceiptV3CheckedFactsMetadataIntegrity;
	const MADReceiptV3CheckedFacts parameter = MADReceiptV3CheckedFactsParameterBinding;
	const MADReceiptV3CheckedFacts definition = MADReceiptV3CheckedFactsExecutionDefinition;
	const MADReceiptV3CheckedFacts binding = MADReceiptV3CheckedFactsExecutionContextBinding;
	const MADReceiptV3CheckedFacts keyId = MADReceiptV3CheckedFactsExecutionContextKeyId;
	const MADReceiptV3CheckedFacts sources = MADReceiptV3CheckedFactsSources;
	const MADReceiptV3CheckedFacts nodePlan = MADReceiptV3CheckedFactsNodePlan;
	const MADReceiptV3CheckedFacts mapAssociations = MADReceiptV3CheckedFactsMapAssociations;
	const MADReceiptV3CheckedFacts mapContent = MADReceiptV3CheckedFactsMapContentIdentity;
	const MADReceiptV3CheckedFacts auxiliary = MADReceiptV3CheckedFactsAuxiliaryStableMap;
	const MADReceiptV3CheckedFacts documentRevision = MADReceiptV3CheckedFactsDocumentRevision;
	const MADReceiptV3CheckedFacts completeOrdinaryFacts = metadata | parameter | definition | binding |
		sources | nodePlan | mapAssociations | mapContent | auxiliary | documentRevision;

	// Successful complete validation: exact set, including optional keyId when supplied.
	MADRTExpectValidationSuccess(ordinaryData, base, completeOrdinaryFacts, nil,
								 @"ordinary complete success (no keyId evidence)");
	MADReceiptV3Expectations *matchingKeyId = MADRTMakeExpectations(
		base.executionDefinitionDigest, ordinaryReceipt.executionContext.keyId, base.executionContextBinding,
		base.expectedSources, base.requiredNodeIdentifiers, base.parameterDeclared,
		base.parameterDeclarationDigest, base.parameterValueFingerprint, base.mapObservations,
		base.auxiliaryStableMapMarker, base.currentDocumentRevisionSha256);
	MADRTExpectValidationSuccess(ordinaryData, matchingKeyId, completeOrdinaryFacts | keyId, nil,
								 @"ordinary complete success with matching keyId");

	// Metadata digest mismatch: parse fails before any fact is established.
	NSData *staleDigest = MADRTReplaceStringOnce(canonicalFile, @"2026-12-27T00:05:00Z", @"2026-12-27T00:05:01Z");
	MAD_PASS(staleDigest != nil, "stale digest mutation constructed");
	MADRTExpectValidationFailure(staleDigest, base, MADReceiptV3CheckedFactsNone,
								 @"inconsistent_metadata", @"metadata_digest_mismatch",
								 @"metadata digest mismatch");

	// Parameter mismatch: only metadata integrity has completed.
	NSData *parameterizedData = MADRTFixtureData(@"examples/parameterized/receipt.json");
	MADReceiptV3Receipt *parameterizedReceipt = MADReceiptV3ParseReceipt(parameterizedData, NULL);
	MAD_PASS(parameterizedReceipt != nil, "parameterized receipt parses");
	MADReceiptV3Expectations *parameterizedBase = MADRTExpectationsFromFacts(
		MADRTDictionaryValue(bundles[@"parameterized"]), parameterizedReceipt.generation);
	MADReceiptV3Expectations *parameterMismatch = MADRTMakeExpectations(
		parameterizedBase.executionDefinitionDigest, parameterizedBase.executionContextKeyId,
		parameterizedBase.executionContextBinding, parameterizedBase.expectedSources,
		parameterizedBase.requiredNodeIdentifiers, parameterizedBase.parameterDeclared,
		[NSString stringWithFormat:@"%064d", 5], parameterizedBase.parameterValueFingerprint,
		parameterizedBase.mapObservations, parameterizedBase.auxiliaryStableMapMarker,
		parameterizedBase.currentDocumentRevisionSha256);
	MADRTExpectValidationFailure(parameterizedData, parameterMismatch, metadata,
								 @"inconsistent_metadata", @"parameter_mismatch",
								 @"parameter declaration mismatch");

	// Execution-definition mismatch: metadata + parameter completed, definition not.
	MADReceiptV3Expectations *definitionMismatch = MADRTMakeExpectations(
		[NSString stringWithFormat:@"%064d", 7], base.executionContextKeyId, base.executionContextBinding,
		base.expectedSources, base.requiredNodeIdentifiers, base.parameterDeclared,
		base.parameterDeclarationDigest, base.parameterValueFingerprint, base.mapObservations,
		base.auxiliaryStableMapMarker, base.currentDocumentRevisionSha256);
	MADRTExpectValidationFailure(ordinaryData, definitionMismatch, metadata | parameter,
								 @"definition_incompatible", @"execution_definition_mismatch",
								 @"execution definition mismatch");

	// Context key mismatch: keyId bit is not established on mismatch.
	MADReceiptV3Expectations *keyMismatch = MADRTMakeExpectations(
		base.executionDefinitionDigest, [NSString stringWithFormat:@"%064d", 4],
		base.executionContextBinding, base.expectedSources, base.requiredNodeIdentifiers,
		base.parameterDeclared, base.parameterDeclarationDigest, base.parameterValueFingerprint,
		base.mapObservations, base.auxiliaryStableMapMarker, base.currentDocumentRevisionSha256);
	MADRTExpectValidationFailure(ordinaryData, keyMismatch, metadata | parameter | definition,
								 @"context_incompatible", @"context_key_mismatch",
								 @"context keyId mismatch");

	// Context binding mismatch: matching keyId remains established; binding does not.
	MADReceiptV3Expectations *bindingMismatch = MADRTMakeExpectations(
		base.executionDefinitionDigest, ordinaryReceipt.executionContext.keyId,
		[NSString stringWithFormat:@"%064d", 6], base.expectedSources, base.requiredNodeIdentifiers,
		base.parameterDeclared, base.parameterDeclarationDigest, base.parameterValueFingerprint,
		base.mapObservations, base.auxiliaryStableMapMarker, base.currentDocumentRevisionSha256);
	MADRTExpectValidationFailure(ordinaryData, bindingMismatch, metadata | parameter | definition | keyId,
								 @"context_incompatible", @"context_binding_mismatch",
								 @"context binding mismatch");

	// Source mismatch at a later source (second of two): collection bit is absent.
	NSString *oldSource = @"{\"driver\":\"sqlite3\",\"identity\":{\"algorithm\":\"hmac-sha256\",\"digest\":\"5e3e367ce35c42db6f7c358ac5698ca3885eb43c9ce3b90d665d1d5b1fbfdac4\",\"keyId\":\"c9d5443161f6a9e5dbc8e646df8d0a1d26feef58da4b252fae889b7096ab2aca\",\"scheme\":\"MAD-SOURCE-IDENTITY-V1\"}}";
	NSString *secondSource = @"{\"driver\":\"sqlite3\",\"identity\":{\"algorithm\":\"hmac-sha256\",\"digest\":\"1111111111111111111111111111111111111111111111111111111111111111\",\"keyId\":\"c9d5443161f6a9e5dbc8e646df8d0a1d26feef58da4b252fae889b7096ab2aca\",\"scheme\":\"MAD-SOURCE-IDENTITY-V1\"}}";
	NSString *twoSources = [NSString stringWithFormat:@"%@,%@", oldSource, secondSource];
	NSData *multiSourceData = MADRTMutatedReceiptWithRecomputedDigest(payload, canonicalFile, oldDigest,
																	 oldSource, twoSources);
	MAD_PASS(multiSourceData != nil, "multi-source receipt mutation constructed");
	MADReceiptV3Receipt *multiSourceReceipt = MADReceiptV3ParseReceipt(multiSourceData, NULL);
	MAD_PASS(multiSourceReceipt != nil && multiSourceReceipt.sources.count == 2,
			 "multi-source receipt parses with two sources");
	if (multiSourceReceipt.sources.count == 2) {
		MADReceiptV3Source *second = multiSourceReceipt.sources[1];
		MADReceiptV3Source *wrongSecond = MADRTAutorelease([[MADReceiptV3Source alloc]
			initWithDriver:second.driver identityScheme:second.identityScheme
		 identityAlgorithm:second.identityAlgorithm identityKeyId:second.identityKeyId
			 identityDigest:[NSString stringWithFormat:@"%064d", 3]]);
		NSArray *expectedSources = @[multiSourceReceipt.sources[0], wrongSecond];
		MADReceiptV3Expectations *laterSourceMismatch = MADRTMakeExpectations(
			base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding,
			expectedSources, base.requiredNodeIdentifiers, base.parameterDeclared,
			base.parameterDeclarationDigest, base.parameterValueFingerprint, base.mapObservations,
			base.auxiliaryStableMapMarker, base.currentDocumentRevisionSha256);
		MADRTExpectValidationFailure(multiSourceData, laterSourceMismatch,
									 metadata | parameter | definition | binding,
									 @"inconsistent_metadata", @"source_identity_mismatch",
									 @"later source identity mismatch");
	}

	// Missing and unexpected nodes: node-plan collection check is not established.
	NSData *composedData = MADRTFixtureData(@"examples/composed/receipt.json");
	MADReceiptV3Receipt *composedReceipt = MADReceiptV3ParseReceipt(composedData, NULL);
	MAD_PASS(composedReceipt != nil, "composed receipt parses");
	MADReceiptV3Expectations *composedBase = MADRTExpectationsFromFacts(
		MADRTDictionaryValue(bundles[@"composed"]), composedReceipt.generation);
	const MADReceiptV3CheckedFacts composedPlanPrerequisites = metadata | parameter | definition |
		binding | sources;
	MADReceiptV3Expectations *missingNode = MADRTMakeExpectations(
		composedBase.executionDefinitionDigest, composedBase.executionContextKeyId, composedBase.executionContextBinding,
		composedBase.expectedSources, @[@"12", @"13", @"14"], composedBase.parameterDeclared,
		composedBase.parameterDeclarationDigest, composedBase.parameterValueFingerprint,
		composedBase.mapObservations, composedBase.auxiliaryStableMapMarker, composedBase.currentDocumentRevisionSha256);
	MADRTExpectValidationFailure(composedData, missingNode, composedPlanPrerequisites,
								 @"incomplete_publication", @"missing_required_nodes",
								 @"missing required node plan entry");
	MADReceiptV3Expectations *unexpectedNode = MADRTMakeExpectations(
		composedBase.executionDefinitionDigest, composedBase.executionContextKeyId, composedBase.executionContextBinding,
		composedBase.expectedSources, @[@"12"], composedBase.parameterDeclared,
		composedBase.parameterDeclarationDigest, composedBase.parameterValueFingerprint,
		composedBase.mapObservations, composedBase.auxiliaryStableMapMarker, composedBase.currentDocumentRevisionSha256);
	MADRTExpectValidationFailure(composedData, unexpectedNode, composedPlanPrerequisites,
								 @"inconsistent_metadata", @"unexpected_nodes",
								 @"unexpected node present");

	// Retained-map marker mismatch at a later entry: associations bit stays absent.
	MADReceiptV3ResultEntry *node13 = composedReceipt.nodeEntries[@"13"];
	MADReceiptV3MapObservation *obs13 = composedBase.mapObservations[node13.generation];
	MAD_PASS(node13 != nil && obs13 != nil && obs13.marker != nil, "composed later-entry observation available");
	if (node13 != nil && obs13 != nil && obs13.marker != nil) {
		MADReceiptV3MapMarker *marker13 = obs13.marker;
		MADReceiptV3MapMarker *badMarker = MADRTAutorelease([[MADReceiptV3MapMarker alloc]
			initWithSchema:MADReceiptV3MapMarkerSchemaName publicationId:marker13.publicationId
			entryGeneration:node13.generation queryIdentifier:@"99" receiptVersion:3]);
		MADReceiptV3MapObservation *badAssoc = MADRTAutorelease([[MADReceiptV3MapObservation alloc]
			initWithMarkerState:MADReceiptV3MapMarkerStatePresent marker:badMarker
			observedColumnMapSha256:obs13.observedColumnMapSha256 observedColumnMapBytes:obs13.observedColumnMapBytes]);
		NSMutableDictionary *observations = [composedBase.mapObservations mutableCopy];
		observations[node13.generation] = badAssoc;
		MADReceiptV3Expectations *badAssocExp = MADRTMakeExpectations(
			composedBase.executionDefinitionDigest, composedBase.executionContextKeyId, composedBase.executionContextBinding,
			composedBase.expectedSources, composedBase.requiredNodeIdentifiers, composedBase.parameterDeclared,
			composedBase.parameterDeclarationDigest, composedBase.parameterValueFingerprint,
			[observations copy], composedBase.auxiliaryStableMapMarker, composedBase.currentDocumentRevisionSha256);
		MADRTExpectValidationFailure(composedData, badAssocExp, composedPlanPrerequisites | nodePlan,
									 @"inconsistent_metadata", @"map_marker_query_identifier_mismatch",
									 @"later retained-map marker mismatch");
		// Later map content identity mismatch: associations remain established, identity does not.
		MADReceiptV3MapObservation *badContent = MADRTAutorelease([[MADReceiptV3MapObservation alloc]
			initWithMarkerState:MADReceiptV3MapMarkerStatePresent marker:marker13
			observedColumnMapSha256:[NSString stringWithFormat:@"%064d", 0]
			observedColumnMapBytes:obs13.observedColumnMapBytes]);
		NSMutableDictionary *contentObservations = [composedBase.mapObservations mutableCopy];
		contentObservations[node13.generation] = badContent;
		MADReceiptV3Expectations *badContentExp = MADRTMakeExpectations(
			composedBase.executionDefinitionDigest, composedBase.executionContextKeyId, composedBase.executionContextBinding,
			composedBase.expectedSources, composedBase.requiredNodeIdentifiers, composedBase.parameterDeclared,
			composedBase.parameterDeclarationDigest, composedBase.parameterValueFingerprint,
			[contentObservations copy], composedBase.auxiliaryStableMapMarker, composedBase.currentDocumentRevisionSha256);
		MADRTExpectValidationFailure(composedData, badContentExp,
									 composedPlanPrerequisites | nodePlan | mapAssociations,
									 @"inconsistent_metadata", @"map_content_identity_mismatch",
									 @"later map content identity mismatch");
	}

	// Map digest and length mismatch on the root entry: associations established, identity not.
	MADReceiptV3MapObservation *rootObs = base.mapObservations[ordinaryReceipt.generation];
	MAD_PASS(rootObs != nil && rootObs.marker != nil, "ordinary root observation available");
	if (rootObs != nil && rootObs.marker != nil) {
		MADReceiptV3MapObservation *wrongSha = MADRTAutorelease([[MADReceiptV3MapObservation alloc]
			initWithMarkerState:MADReceiptV3MapMarkerStatePresent marker:rootObs.marker
			observedColumnMapSha256:[NSString stringWithFormat:@"%064d", 0]
			observedColumnMapBytes:rootObs.observedColumnMapBytes]);
		MADReceiptV3Expectations *wrongShaExp = MADRTMakeExpectations(
			base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding,
			base.expectedSources, base.requiredNodeIdentifiers, base.parameterDeclared,
			base.parameterDeclarationDigest, base.parameterValueFingerprint,
			@{ordinaryReceipt.generation: wrongSha}, base.auxiliaryStableMapMarker,
			base.currentDocumentRevisionSha256);
		MADRTExpectValidationFailure(ordinaryData, wrongShaExp,
									 metadata | parameter | definition | binding | sources | nodePlan | mapAssociations,
									 @"inconsistent_metadata", @"map_content_identity_mismatch",
									 @"root map digest mismatch");
		MADReceiptV3MapObservation *wrongBytes = MADRTAutorelease([[MADReceiptV3MapObservation alloc]
			initWithMarkerState:MADReceiptV3MapMarkerStatePresent marker:rootObs.marker
			observedColumnMapSha256:rootObs.observedColumnMapSha256
			observedColumnMapBytes:[NSNumber numberWithUnsignedLongLong:
				[rootObs.observedColumnMapBytes unsignedLongLongValue] + 1]]);
		MADReceiptV3Expectations *wrongBytesExp = MADRTMakeExpectations(
			base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding,
			base.expectedSources, base.requiredNodeIdentifiers, base.parameterDeclared,
			base.parameterDeclarationDigest, base.parameterValueFingerprint,
			@{ordinaryReceipt.generation: wrongBytes}, base.auxiliaryStableMapMarker,
			base.currentDocumentRevisionSha256);
		MADRTExpectValidationFailure(ordinaryData, wrongBytesExp,
									 metadata | parameter | definition | binding | sources | nodePlan | mapAssociations,
									 @"inconsistent_metadata", @"map_content_identity_mismatch",
									 @"root map length mismatch");
	}

	// Missing evidence: only previously completed facts remain visible.
	MADReceiptV3Expectations *noDefinition = MADRTMakeExpectations(
		nil, base.executionContextKeyId, base.executionContextBinding, base.expectedSources,
		base.requiredNodeIdentifiers, base.parameterDeclared, base.parameterDeclarationDigest,
		base.parameterValueFingerprint, base.mapObservations, base.auxiliaryStableMapMarker,
		base.currentDocumentRevisionSha256);
	MADRTExpectValidationFailure(ordinaryData, noDefinition, metadata, nil,
								 @"execution_definition_evidence_unavailable",
								 @"missing execution definition evidence");
	MADReceiptV3Expectations *noBinding = MADRTMakeExpectations(
		base.executionDefinitionDigest, base.executionContextKeyId, nil, base.expectedSources,
		base.requiredNodeIdentifiers, base.parameterDeclared, base.parameterDeclarationDigest,
		base.parameterValueFingerprint, base.mapObservations, base.auxiliaryStableMapMarker,
		base.currentDocumentRevisionSha256);
	MADRTExpectValidationFailure(ordinaryData, noBinding, metadata, nil,
								 @"execution_context_binding_evidence_unavailable",
								 @"missing execution context binding evidence");
	MADReceiptV3Expectations *noMapObservations = MADRTMakeExpectations(
		base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding,
		base.expectedSources, base.requiredNodeIdentifiers, base.parameterDeclared,
		base.parameterDeclarationDigest, base.parameterValueFingerprint, nil,
		base.auxiliaryStableMapMarker, base.currentDocumentRevisionSha256);
	MADRTExpectValidationFailure(ordinaryData, noMapObservations,
								 metadata | parameter | definition | binding | sources | nodePlan, nil,
								 @"map_observations_evidence_unavailable",
								 @"missing map observations evidence");
	NSMutableDictionary *missingObservation = [composedBase.mapObservations mutableCopy];
	MADReceiptV3ResultEntry *node13Entry = composedReceipt.nodeEntries[@"13"];
	if (node13Entry != nil) [missingObservation removeObjectForKey:node13Entry.generation];
	MADReceiptV3Expectations *missingObservationExp = MADRTMakeExpectations(
		composedBase.executionDefinitionDigest, composedBase.executionContextKeyId, composedBase.executionContextBinding,
		composedBase.expectedSources, composedBase.requiredNodeIdentifiers, composedBase.parameterDeclared,
		composedBase.parameterDeclarationDigest, composedBase.parameterValueFingerprint,
		[missingObservation copy], composedBase.auxiliaryStableMapMarker,
		composedBase.currentDocumentRevisionSha256);
	MADRTExpectValidationFailure(composedData, missingObservationExp, composedPlanPrerequisites | nodePlan, nil,
								 @"map_observation_missing", @"missing later map observation");

	// Partially supplied map content evidence: success without MapContentIdentity.
	MADReceiptV3MapObservation *markerOnly = MADRTAutorelease([[MADReceiptV3MapObservation alloc]
		initWithMarkerState:MADReceiptV3MapMarkerStatePresent marker:rootObs.marker
		observedColumnMapSha256:nil observedColumnMapBytes:nil]);
	MADReceiptV3Expectations *markerOnlyExp = MADRTMakeExpectations(
		base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding,
		base.expectedSources, base.requiredNodeIdentifiers, base.parameterDeclared,
		base.parameterDeclarationDigest, base.parameterValueFingerprint,
		@{ordinaryReceipt.generation: markerOnly}, base.auxiliaryStableMapMarker,
		base.currentDocumentRevisionSha256);
	MADRTExpectValidationSuccess(ordinaryData, markerOnlyExp,
								 metadata | parameter | definition | binding | sources | nodePlan |
								 mapAssociations | auxiliary | documentRevision,
								 nil, @"partial map content evidence");
	NSMutableDictionary *partialMapObservations = [composedBase.mapObservations mutableCopy];
	MADReceiptV3MapObservation *partialNodeObs = MADRTAutorelease([[MADReceiptV3MapObservation alloc]
		initWithMarkerState:MADReceiptV3MapMarkerStatePresent marker:obs13.marker
		observedColumnMapSha256:nil observedColumnMapBytes:nil]);
	partialMapObservations[node13.generation] = partialNodeObs;
	MADReceiptV3Expectations *partialComposedExp = MADRTMakeExpectations(
		composedBase.executionDefinitionDigest, composedBase.executionContextKeyId, composedBase.executionContextBinding,
		composedBase.expectedSources, composedBase.requiredNodeIdentifiers, composedBase.parameterDeclared,
		composedBase.parameterDeclarationDigest, composedBase.parameterValueFingerprint,
		[partialMapObservations copy], composedBase.auxiliaryStableMapMarker,
		composedBase.currentDocumentRevisionSha256);
	MADRTExpectValidationSuccess(composedData, partialComposedExp,
								 composedPlanPrerequisites | nodePlan | mapAssociations |
								 auxiliary | documentRevision,
								 nil, @"partially supplied later map content evidence");

	// Warning-only outcomes: bits remain set but do not prove exact equality.
	MADReceiptV3Expectations *noRevision = MADRTMakeExpectations(
		base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding,
		base.expectedSources, base.requiredNodeIdentifiers, base.parameterDeclared,
		base.parameterDeclarationDigest, base.parameterValueFingerprint, base.mapObservations,
		base.auxiliaryStableMapMarker, nil);
	MADRTExpectValidationSuccess(ordinaryData, noRevision, completeOrdinaryFacts & ~documentRevision,
								 nil, @"document revision evidence unavailable");
	MADReceiptV3Expectations *differentRevision = MADRTMakeExpectations(
		base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding,
		base.expectedSources, base.requiredNodeIdentifiers, base.parameterDeclared,
		base.parameterDeclarationDigest, base.parameterValueFingerprint, base.mapObservations,
		base.auxiliaryStableMapMarker, [NSString stringWithFormat:@"%064d", 8]);
	MADRTExpectValidationSuccess(ordinaryData, differentRevision, completeOrdinaryFacts,
								 @"presentation_only_revision_difference",
								 @"presentation-only revision warning");
	MADReceiptV3MapMarker *staleAuxiliary = MADRTAutorelease([[MADReceiptV3MapMarker alloc]
		initWithSchema:MADReceiptV3MapMarkerSchemaName
		publicationId:@"22222222-2222-4222-8222-222222222222"
		entryGeneration:ordinaryReceipt.rootEntry.generation queryIdentifier:@"0" receiptVersion:3]);
	MADReceiptV3Expectations *staleAuxiliaryExp = MADRTMakeExpectations(
		base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding,
		base.expectedSources, base.requiredNodeIdentifiers, base.parameterDeclared,
		base.parameterDeclarationDigest, base.parameterValueFingerprint, base.mapObservations,
		staleAuxiliary, base.currentDocumentRevisionSha256);
	MADRTExpectValidationSuccess(ordinaryData, staleAuxiliaryExp, completeOrdinaryFacts,
								 @"stale_auxiliary_stable_map", @"stale auxiliary map warning");
	MADReceiptV3MapMarker *badAuxiliary = MADRTAutorelease([[MADReceiptV3MapMarker alloc]
		initWithSchema:MADReceiptV3MapMarkerSchemaName
		publicationId:ordinaryReceipt.publicationId
		entryGeneration:@"11111111-1111-4111-8111-111111111111" queryIdentifier:@"0" receiptVersion:3]);
	MADReceiptV3Expectations *badAuxiliaryExp = MADRTMakeExpectations(
		base.executionDefinitionDigest, base.executionContextKeyId, base.executionContextBinding,
		base.expectedSources, base.requiredNodeIdentifiers, base.parameterDeclared,
		base.parameterDeclarationDigest, base.parameterValueFingerprint, base.mapObservations,
		badAuxiliary, base.currentDocumentRevisionSha256);
	MADRTExpectValidationFailure(ordinaryData, badAuxiliaryExp,
								 metadata | parameter | definition | binding | sources | nodePlan |
								 mapAssociations | mapContent,
								 @"inconsistent_metadata", @"auxiliary_stable_map_marker_mismatch",
								 @"mismatching current auxiliary map marker");
}

#pragma mark - Diagnostics privacy

static void testDiagnosticsDoNotEchoSensitiveValues(void) {
	NSArray<NSString *> *fixtures = @[
		@"negative/schema/raw-source-endpoint-fields.json",
		@"negative/schema/raw-execution-context-credential.json",
	];
	NSArray<NSString *> *forbidden = @[@"ledger.internal", @"not-a-real-secret", @"analyst"];
	NSDictionary *manifest = MADRTDictionaryValue(MADRTFixtureJSON(@"cases.json"));
	NSDictionary *ordinaryFacts = MADRTDictionaryValue(MADRTDictionaryValue(manifest[@"bundles"])[@"ordinary"]);
	for (NSString *relative in fixtures) {
		NSData *data = MADRTFixtureData(relative);
		MAD_PASS(data != nil, "privacy fixture exists: %s", MADRTCString(relative));
		if (data == nil) continue;
		NSError *parseError = nil;
		MAD_PASS(MADReceiptV3ParseReceipt(data, &parseError) == nil, "privacy fixture refused: %s", MADRTCString(relative));
		MADReceiptV3Expectations *expectations = MADRTExpectationsFromFacts(ordinaryFacts,
			MADRTReceiptRootGeneration(data));
		MADReceiptV3ValidationResult *result = nil;
		NSError *validationError = nil;
		MAD_PASS(!MADReceiptV3ValidateReceipt(data, expectations, &result, &validationError),
				 "privacy fixture validation refused: %s", MADRTCString(relative));
		for (NSString *secret in forbidden) {
			MADRTAssertNoSentinelInDiagnostics(secret, parseError, nil,
				([NSString stringWithFormat:@"%@ parse %@", relative, secret]));
			MADRTAssertNoSentinelInDiagnostics(secret, validationError, result,
				([NSString stringWithFormat:@"%@ validate %@", relative, secret]));
		}
	}
}


static void testDiagnosticPrivacyForDynamicMembersAndMalformedNodes(void) {
	NSString *sentinelName = @"synthetic-private-member-/home/reviewer/ledger.db?account=analyst";
	NSString *sentinelValue = @"synthetic-private-value-endpoint://ledger.internal.invalid/account/reviewer?token=NOT-A-REAL-SECRET";
	NSData *ordinaryData = MADRTFixtureData(@"examples/ordinary/receipt.json");
	MAD_PASS(ordinaryData != nil, "ordinary fixture available for dynamic diagnostic tests");
	NSDictionary *manifest = MADRTDictionaryValue(MADRTFixtureJSON(@"cases.json"));
	NSDictionary *ordinaryFacts = MADRTDictionaryValue(MADRTDictionaryValue(manifest[@"bundles"])[@"ordinary"]);
	MADReceiptV3Expectations *ordinaryExpectations = MADRTExpectationsFromFacts(ordinaryFacts,
		MADRTReceiptRootGeneration(ordinaryData));
	NSDictionary *ordinaryExpected = MADRTDictionaryValue(MADRTFixtureJSON(@"examples/ordinary/expected.json"));
	NSData *canonicalFile = MADRTBase64(MADRTStringValue(MADRTDictionaryValue(ordinaryExpected[@"canonicalReceiptFile"])[@"base64"]));
	MAD_PASS(canonicalFile != nil, "ordinary canonical file available for nested column diagnostic test");

	// Unexpected root member: key and value are synthetic private-looking sentinels.
	NSData *rootUnexpected = MADRTReplaceStringOnce(ordinaryData, @"  \"version\": 3\n}",
		[NSString stringWithFormat:@"  \"%@\": \"%@\",\n  \"version\": 3\n}", sentinelName, sentinelValue]);
	MADRTExercisePrivacyCase(rootUnexpected, ordinaryExpectations, sentinelName, sentinelValue,
							 @"unexpected_field", @"malformed_receipt", @"$.<unexpected>",
							 @"unexpected root member");

	// Unexpected nested member in a named object.
	NSData *publicationUnexpected = MADRTReplaceStringOnce(ordinaryData,
		@"  \"publication\": {\n    \"state\": \"committed\"\n  }",
		[NSString stringWithFormat:@"  \"publication\": {\n    \"state\": \"committed\",\n    \"%@\": \"%@\"\n  }",
		 sentinelName, sentinelValue]);
	MADRTExercisePrivacyCase(publicationUnexpected, ordinaryExpectations, sentinelName, sentinelValue,
							 @"unexpected_field", @"malformed_receipt", @"$.publication.<unexpected>",
							 @"unexpected nested publication member");

	// Unexpected nested member in an array element preserves the safe positional path.
	NSString *columnMutation = [NSString stringWithFormat:
		@"{\"encoding\":\"number\",\"key\":\"\\\"ledger0\\\".\\\"entry_id\\\"\",\"type\":\"MADDataTypeInteger\",\"%@\":\"%@\"}",
		sentinelName, sentinelValue];
	NSData *columnUnexpected = MADRTReplaceStringOnce(canonicalFile,
		@"{\"encoding\":\"number\",\"key\":\"\\\"ledger0\\\".\\\"entry_id\\\"\",\"type\":\"MADDataTypeInteger\"}",
		columnMutation);
	MADRTExercisePrivacyCase(columnUnexpected, ordinaryExpectations, sentinelName, sentinelValue,
							 @"unexpected_field", @"malformed_receipt", @"$.columns[0].<unexpected>",
							 @"unexpected nested column member");

	// Malformed node identifier in a preliminary unsupported-feature check must not leak
	// the dynamic node name; a syntactically valid node identifier remains useful.
	NSString *malformedNodeTemplate = @"  \"nodes\": {\"%@\":{\"columns\":[{\"encoding\":\"number\",\"key\":\"%@\",\"type\":\"MADDataTypeSyntheticUnsupported\"}]}},";
	NSData *malformedNodeData = MADRTReplaceStringOnce(ordinaryData, @"  \"nodes\": {},",
		[NSString stringWithFormat:malformedNodeTemplate, sentinelName, sentinelValue]);
	MADRTExercisePrivacyCase(malformedNodeData, ordinaryExpectations, sentinelName, sentinelValue,
							 @"unsupported_column_type", @"unsupported_publication",
							 @"$.nodes.<unexpected>.columns[0]",
							 @"malformed node identifier with unsupported column type");
	NSData *validNodeData = MADRTReplaceStringOnce(ordinaryData, @"  \"nodes\": {},",
		[NSString stringWithFormat:malformedNodeTemplate, @"42", sentinelValue]);
	MADRTExercisePrivacyCase(validNodeData, ordinaryExpectations, sentinelName, sentinelValue,
							 @"unsupported_column_type", @"unsupported_publication",
							 @"$.nodes.42.columns[0]",
							 @"valid node identifier with unsupported column type keeps position");

	// Known schema field: precise path is preserved and a sentinel value is not echoed.
	NSData *versionValue = MADRTReplaceStringOnce(ordinaryData, @"  \"version\": 3\n}",
		[NSString stringWithFormat:@"  \"version\": \"%@\"\n}", sentinelValue]);
	MADRTExercisePrivacyCase(versionValue, ordinaryExpectations, sentinelName, sentinelValue,
							 @"invalid_field_type", @"malformed_receipt", @"$.version",
							 @"known field with sentinel value");

	// Map-marker parsing has only fixed field names and must not echo unexpected keys/values.
	NSDictionary *markerFields = @{
		@"schema": MADReceiptV3MapMarkerSchemaName,
		@"publicationId": @"198b4209-43d6-4df7-ae23-8785af19469d",
		@"entryGeneration": @"f069027c-b600-434c-a6ab-191cf66934fe",
		@"queryIdentifier": @"0",
		@"receiptVersion": @3,
	};
	NSMutableDictionary *markerWithSentinel = [markerFields mutableCopy];
	markerWithSentinel[sentinelName] = sentinelValue;
	NSError *markerError = nil;
	MAD_PASS([MADReceiptV3MapMarker markerWithDictionary:markerWithSentinel error:&markerError] == nil,
			 "unexpected marker field with sentinel key refused");
	MAD_PASS_EQUAL(markerError.userInfo[MADReceiptV3ReasonErrorKey], @"map_marker_unexpected_field",
				   "unexpected marker field reason");
	MAD_PASS_EQUAL(markerError.userInfo[MADReceiptV3FailureCategoryErrorKey], @"inconsistent_metadata",
				   "unexpected marker field category");
	MAD_PASS_EQUAL(markerError.userInfo[MADReceiptV3FieldPathErrorKey], @"madPublication",
				   "unexpected marker field safe path");
	MADRTAssertNoSentinelInDiagnostics(sentinelName, markerError, nil, @"map marker sentinel name");
	MADRTAssertNoSentinelInDiagnostics(sentinelValue, markerError, nil, @"map marker sentinel value");
	MAD_PASS([MADReceiptV3MapMarker markerWithDictionary:markerWithSentinel error:NULL] == nil,
			 "unexpected marker field with error:NULL refused");
}

#pragma mark - Map marker parsing and observation contracts

static void testMapMarkerParsingAndObservation(void) {
	NSDictionary *validFields = @{
		@"schema": MADReceiptV3MapMarkerSchemaName,
		@"publicationId": @"198b4209-43d6-4df7-ae23-8785af19469d",
		@"entryGeneration": @"f069027c-b600-434c-a6ab-191cf66934fe",
		@"queryIdentifier": @"0",
		@"receiptVersion": @3,
	};
	NSError *error = nil;
	MADReceiptV3MapMarker *marker = [MADReceiptV3MapMarker markerWithDictionary:validFields error:&error];
	MAD_PASS(marker != nil && error == nil, "valid marker dictionary parses");
	MAD_PASS_EQUAL(marker.schema, MADReceiptV3MapMarkerSchemaName, "marker schema");
	MAD_PASS_EQUAL(marker.publicationId, @"198b4209-43d6-4df7-ae23-8785af19469d", "marker publicationId");
	MAD_PASS_EQUAL(marker.entryGeneration, @"f069027c-b600-434c-a6ab-191cf66934fe", "marker entryGeneration");
	MAD_PASS_EQUAL(marker.queryIdentifier, @"0", "marker queryIdentifier");
	MAD_PASS(marker.receiptVersion == 3, "marker receiptVersion");

	MADReceiptV3MapMarker *missingField = [MADReceiptV3MapMarker markerWithDictionary:@{
		@"schema": MADReceiptV3MapMarkerSchemaName,
		@"publicationId": @"198b4209-43d6-4df7-ae23-8785af19469d",
	} error:&error];
	MAD_PASS(missingField == nil && error != nil, "missing marker field refused");
	MAD_PASS(error.code == MADReceiptV3ErrorMalformedMapMarker, "missing marker field code");
	MAD_PASS_EQUAL(error.userInfo[MADReceiptV3ReasonErrorKey], @"map_marker_missing_field", "missing marker field reason");
	MAD_PASS_EQUAL(error.userInfo[MADReceiptV3FailureCategoryErrorKey], @"inconsistent_metadata", "missing marker field category");
	MAD_PASS([MADReceiptV3MapMarker markerWithDictionary:@{@"schema": MADReceiptV3MapMarkerSchemaName} error:NULL] == nil,
			 "missing marker field with error:NULL");

	NSMutableDictionary *extra = [validFields mutableCopy];
	extra[@"extra"] = @"unexpected";
	MAD_PASS([MADReceiptV3MapMarker markerWithDictionary:extra error:&error] == nil, "extra marker field refused");
	MAD_PASS_EQUAL(error.userInfo[MADReceiptV3ReasonErrorKey], @"map_marker_unexpected_field", "extra marker field reason");

	NSMutableDictionary *wrongType = [validFields mutableCopy];
	wrongType[@"schema"] = @7;
	MAD_PASS([MADReceiptV3MapMarker markerWithDictionary:wrongType error:&error] == nil, "mistyped marker string field refused");
	MAD_PASS_EQUAL(error.userInfo[MADReceiptV3ReasonErrorKey], @"map_marker_invalid_field_type", "mistyped marker field reason");

	NSMutableDictionary *boolVersion = [validFields mutableCopy];
	boolVersion[@"receiptVersion"] = @YES;
	MAD_PASS([MADReceiptV3MapMarker markerWithDictionary:boolVersion error:&error] == nil, "boolean marker version refused");
	MAD_PASS_EQUAL(error.userInfo[MADReceiptV3ReasonErrorKey], @"map_marker_invalid_field_type", "boolean marker version reason");

	NSMutableDictionary *doubleVersion = [validFields mutableCopy];
	doubleVersion[@"receiptVersion"] = @3.0;
	MAD_PASS([MADReceiptV3MapMarker markerWithDictionary:doubleVersion error:&error] == nil, "floating marker version refused");
	MAD_PASS_EQUAL(error.userInfo[MADReceiptV3ReasonErrorKey], @"map_marker_invalid_field_type", "floating marker version reason");

	NSMutableDictionary *negativeVersion = [validFields mutableCopy];
	negativeVersion[@"receiptVersion"] = @(-1);
	MAD_PASS([MADReceiptV3MapMarker markerWithDictionary:negativeVersion error:&error] == nil, "negative marker version refused");
	MAD_PASS_EQUAL(error.userInfo[MADReceiptV3ReasonErrorKey], @"map_marker_invalid_field_type", "negative marker version reason");

	// Mutable marker dictionary isolation.
	NSMutableDictionary *mutableFields = [validFields mutableCopy];
	MADReceiptV3MapMarker *copiedMarker = [MADReceiptV3MapMarker markerWithDictionary:mutableFields error:NULL];
	mutableFields[@"publicationId"] = @"22222222-2222-4222-8222-222222222222";
	mutableFields[@"schema"] = @"changed";
	MAD_PASS_EQUAL(copiedMarker.publicationId, @"198b4209-43d6-4df7-ae23-8785af19469d", "marker copied dictionary strings");
	MAD_PASS_EQUAL(copiedMarker.schema, MADReceiptV3MapMarkerSchemaName, "marker copied schema string");

	// Mutable strings passed to the marker initializer are copied.
	NSMutableString *mutableSchema = [NSMutableString stringWithString:MADReceiptV3MapMarkerSchemaName];
	NSMutableString *mutablePublication = [NSMutableString stringWithString:@"198b4209-43d6-4df7-ae23-8785af19469d"];
	MADReceiptV3MapMarker *stringMarker = MADRTAutorelease([[MADReceiptV3MapMarker alloc]
		initWithSchema:mutableSchema publicationId:mutablePublication
		entryGeneration:@"f069027c-b600-434c-a6ab-191cf66934fe" queryIdentifier:@"0" receiptVersion:3]);
	[mutableSchema setString:@"changed"];
	[mutablePublication setString:@"changed"];
	MAD_PASS_EQUAL(stringMarker.schema, MADReceiptV3MapMarkerSchemaName, "marker schema string copied");
	MAD_PASS_EQUAL(stringMarker.publicationId, @"198b4209-43d6-4df7-ae23-8785af19469d", "marker publication string copied");
	MAD_PASS([marker isEqual:stringMarker], "markers compare by value");
	MAD_PASS(marker.hash == stringMarker.hash, "equal markers share a hash");

	// Observation factories and programmer-error contracts.
	MADReceiptV3MapObservation *noMarker = [MADReceiptV3MapObservation observationWithNoMarker];
	MAD_PASS(noMarker.markerState == MADReceiptV3MapMarkerStateAbsent && noMarker.marker == nil, "no-marker observation");
	MADReceiptV3MapObservation *withMarker = [MADReceiptV3MapObservation observationWithMarker:marker];
	MAD_PASS(withMarker.markerState == MADReceiptV3MapMarkerStatePresent && withMarker.marker == marker, "present-marker observation");
	MADReceiptV3MapObservation *malformed = [MADReceiptV3MapObservation observationWithMalformedMarker];
	MAD_PASS(malformed.markerState == MADReceiptV3MapMarkerStateMalformed && malformed.marker == nil, "malformed-marker observation");
	MADRT_EXPECT_INVALID_ARGUMENT(((void)[[MADReceiptV3MapObservation alloc] initWithMarkerState:MADReceiptV3MapMarkerStatePresent marker:nil observedColumnMapSha256:nil observedColumnMapBytes:nil]), "present observation without marker raises");
	MADRT_EXPECT_INVALID_ARGUMENT(((void)[[MADReceiptV3MapObservation alloc] initWithMarkerState:MADReceiptV3MapMarkerStateAbsent marker:marker observedColumnMapSha256:nil observedColumnMapBytes:nil]), "absent observation with marker raises");
	MADRT_EXPECT_INVALID_ARGUMENT(((void)[[MADReceiptV3MapObservation alloc] initWithMarkerState:MADReceiptV3MapMarkerStateAbsent marker:nil observedColumnMapSha256:@"bad" observedColumnMapBytes:nil]), "bad observed digest raises");
	MADRT_EXPECT_INVALID_ARGUMENT(((void)[[MADReceiptV3MapObservation alloc] initWithMarkerState:MADReceiptV3MapMarkerStateAbsent marker:nil observedColumnMapSha256:nil observedColumnMapBytes:@YES]), "boolean observed bytes raises");
	MADRT_EXPECT_INVALID_ARGUMENT(((void)[[MADReceiptV3MapObservation alloc] initWithMarkerState:MADReceiptV3MapMarkerStateAbsent marker:nil observedColumnMapSha256:nil observedColumnMapBytes:@3.0]), "floating observed bytes raises");
	NSString *nilSchemaArgument = nil;
	MADRT_EXPECT_INVALID_ARGUMENT(((void)[[MADReceiptV3MapMarker alloc] initWithSchema:nilSchemaArgument publicationId:@"x" entryGeneration:@"y" queryIdentifier:@"0" receiptVersion:3]), "nil marker schema raises");
	MADRT_EXPECT_INVALID_ARGUMENT(((void)[[MADReceiptV3MapMarker alloc] initWithSchema:@"s" publicationId:@"x" entryGeneration:@"y" queryIdentifier:@"0" receiptVersion:-1]), "negative marker version raises");
	MADRT_EXPECT_INVALID_ARGUMENT(((void)[[MADReceiptV3Source alloc] initWithDriver:@"oracle" identityScheme:@"MAD-SOURCE-IDENTITY-V1" identityAlgorithm:@"hmac-sha256" identityKeyId:[NSString stringWithFormat:@"%064d", 0] identityDigest:[NSString stringWithFormat:@"%064d", 0]]), "unknown source driver raises");
	MADRT_EXPECT_INVALID_ARGUMENT(((void)[[MADReceiptV3Fingerprint alloc] initWithScheme:@"MAD-PARAM-VALUES-V1" algorithm:@"sha-256" keyId:[NSString stringWithFormat:@"%064d", 0] digest:[NSString stringWithFormat:@"%064d", 0]]), "unsupported fingerprint algorithm raises");
}

#pragma mark - Mutable input isolation

static void testMutableInputIsolation(void) {
	NSDictionary *manifest = MADRTDictionaryValue(MADRTFixtureJSON(@"cases.json"));
	NSDictionary *bundles = MADRTDictionaryValue(manifest[@"bundles"]);
	NSDictionary *ordinaryFacts = MADRTDictionaryValue(bundles[@"ordinary"]);
	NSData *ordinaryData = MADRTFixtureData(@"examples/ordinary/receipt.json");
	MADReceiptV3Receipt *ordinaryReceipt = MADReceiptV3ParseReceipt(ordinaryData, NULL);
	MAD_PASS(ordinaryReceipt != nil, "ordinary receipt parses");
	NSData *canonicalBefore = [ordinaryReceipt.canonicalReceiptFileData copy];
	NSString *digestBefore = ordinaryReceipt.metadataSha256;
	NSString *publicationBefore = ordinaryReceipt.publicationId;

	// Mutating the input data buffer after parsing does not alter validated state.
	NSMutableData *mutableData = [NSMutableData dataWithData:ordinaryData];
	MADReceiptV3Receipt *fromMutable = MADReceiptV3ParseReceipt(mutableData, NULL);
	MAD_PASS(fromMutable != nil, "receipt parses from mutable data");
	[mutableData setLength:0];
	[mutableData appendData:MADRTUTF8(@"corrupted")];
	MAD_PASS_EQUAL(fromMutable.canonicalReceiptFileData, canonicalBefore, "validated canonical bytes survive input mutation");
	MAD_PASS_EQUAL(fromMutable.metadataSha256, digestBefore, "validated digest survives input mutation");
	MAD_PASS_EQUAL(fromMutable.publicationId, publicationBefore, "validated identifiers survive input mutation");
	MADReceiptV3ValidationResult *result = nil;
	MADReceiptV3Expectations *ordinaryExpectations = MADRTExpectationsFromFacts(ordinaryFacts, ordinaryReceipt.generation);
	MAD_PASS(MADReceiptV3ValidateReceipt(fromMutable.canonicalReceiptFileData, ordinaryExpectations, &result, NULL),
			 "receipt canonical bytes remain valid after source data mutation");

	// Expectations copy and freeze caller-owned mutable collections and strings.
	NSMutableArray *sources = [NSMutableArray arrayWithArray:ordinaryExpectations.expectedSources ?: @[]];
	NSMutableArray *nodeIdentifiers = [NSMutableArray arrayWithArray:ordinaryExpectations.requiredNodeIdentifiers ?: @[]];
	NSMutableDictionary *observations = [NSMutableDictionary dictionaryWithDictionary:ordinaryExpectations.mapObservations ?: @{}];
	NSMutableString *definitionDigest = [NSMutableString stringWithString:ordinaryExpectations.executionDefinitionDigest ?: @""];
	MADReceiptV3Expectations *mutableExpectations = MADRTMakeExpectations(
		(NSString *)definitionDigest, ordinaryExpectations.executionContextKeyId,
		ordinaryExpectations.executionContextBinding, sources, nodeIdentifiers,
		ordinaryExpectations.parameterDeclared, ordinaryExpectations.parameterDeclarationDigest,
		ordinaryExpectations.parameterValueFingerprint, observations,
		ordinaryExpectations.auxiliaryStableMapMarker, ordinaryExpectations.currentDocumentRevisionSha256);
	[sources removeAllObjects];
	[nodeIdentifiers removeAllObjects];
	[observations removeAllObjects];
	[definitionDigest setString:[NSString stringWithFormat:@"%064d", 7]];
	MAD_PASS(MADReceiptV3ValidateReceipt(ordinaryData, mutableExpectations, &result, NULL),
			 "expectations survive caller mutation of source collections/strings");
	MAD_PASS(result.metadataValidated && result.receipt != nil, "mutable-input expectations still validate");

	// Composed node identifiers and map observations are frozen too.
	NSData *composedData = MADRTFixtureData(@"examples/composed/receipt.json");
	MADReceiptV3Receipt *composedReceipt = MADReceiptV3ParseReceipt(composedData, NULL);
	MADReceiptV3Expectations *composedBase = MADRTExpectationsFromFacts(MADRTDictionaryValue(bundles[@"composed"]), composedReceipt.generation);
	NSMutableArray *composedNodes = [NSMutableArray arrayWithArray:composedBase.requiredNodeIdentifiers ?: @[]];
	NSMutableDictionary *composedObservations = [NSMutableDictionary dictionaryWithDictionary:composedBase.mapObservations ?: @{}];
	MADReceiptV3Expectations *composedExpectations = MADRTMakeExpectations(
		composedBase.executionDefinitionDigest, composedBase.executionContextKeyId, composedBase.executionContextBinding,
		composedBase.expectedSources, composedNodes, composedBase.parameterDeclared,
		composedBase.parameterDeclarationDigest, composedBase.parameterValueFingerprint,
		composedObservations, composedBase.auxiliaryStableMapMarker, composedBase.currentDocumentRevisionSha256);
	[composedNodes removeAllObjects];
	[composedObservations removeAllObjects];
	MAD_PASS(MADReceiptV3ValidateReceipt(composedData, composedExpectations, &result, NULL),
			 "composed expectations survive mutation of node list and observations");
	MAD_PASS(result.metadataValidated, "composed frozen expectations validate");
}

#pragma mark - Repeated and concurrent independent operations

static void testRepeatedAndConcurrentOperations(void) {
	NSDictionary *manifest = MADRTDictionaryValue(MADRTFixtureJSON(@"cases.json"));
	NSDictionary *bundles = MADRTDictionaryValue(manifest[@"bundles"]);
	NSData *ordinaryData = MADRTFixtureData(@"examples/ordinary/receipt.json");
	NSData *composedData = MADRTFixtureData(@"examples/composed/receipt.json");
	NSData *ordinaryExpectedFile = MADRTBase64(MADRTStringValue(MADRTDictionaryValue(
		MADRTFixtureJSON(@"examples/ordinary/expected.json")[@"canonicalReceiptFile"])[@"base64"]));
	NSData *composedExpectedFile = MADRTBase64(MADRTStringValue(MADRTDictionaryValue(
		MADRTFixtureJSON(@"examples/composed/expected.json")[@"canonicalReceiptFile"])[@"base64"]));
	NSData *digestNegativeData = MADRTFixtureData(@"negative/metadata-digest/incorrect-metadata-digest.json");
	MADReceiptV3Expectations *ordinaryExpectations = MADRTExpectationsFromFacts(
		MADRTDictionaryValue(bundles[@"ordinary"]), MADRTReceiptRootGeneration(ordinaryData));
	MADReceiptV3Expectations *composedExpectations = MADRTExpectationsFromFacts(
		MADRTDictionaryValue(bundles[@"composed"]), MADRTReceiptRootGeneration(composedData));
	MAD_PASS(ordinaryData != nil && composedData != nil && ordinaryExpectedFile != nil && composedExpectedFile != nil,
			 "repeated/concurrent fixtures available");

	BOOL repeatedOK = YES;
	for (NSUInteger i = 0; i < 20 && repeatedOK; i++) {
		MADReceiptV3ValidationResult *result = nil;
		NSError *error = nil;
		if (!MADReceiptV3ValidateReceipt(ordinaryData, ordinaryExpectations, &result, &error) ||
			!result.metadataValidated || result.receipt == nil ||
			![result.receipt.canonicalReceiptFileData isEqualToData:ordinaryExpectedFile]) {
			repeatedOK = NO;
			break;
		}
		if (!MADReceiptV3ValidateReceipt(composedData, composedExpectations, &result, &error) ||
			!result.metadataValidated || result.receipt == nil ||
			![result.receipt.canonicalReceiptFileData isEqualToData:composedExpectedFile]) {
			repeatedOK = NO;
			break;
		}
		if (MADReceiptV3ParseReceipt(digestNegativeData, &error) != nil || error == nil ||
			![error.userInfo[MADReceiptV3ReasonErrorKey] isEqualToString:@"metadata_digest_mismatch"]) {
			repeatedOK = NO;
			break;
		}
	}
	MAD_PASS(repeatedOK, "20 repeated parse/validate/serialize cycles are deterministic");

	NSData *negativeExpected = digestNegativeData;
	BOOL *flags = (BOOL *)calloc(8, sizeof(BOOL));
	dispatch_group_t group = dispatch_group_create();
	dispatch_queue_t queue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
	for (size_t task = 0; task < 8; task++) {
		dispatch_group_async(group, queue, ^{
			@autoreleasepool {
				size_t index = task;
				MADReceiptV3ValidationResult *result = nil;
				NSError *error = nil;
				BOOL ok = YES;
				if (!MADReceiptV3ValidateReceipt(index % 2 == 0 ? ordinaryData : composedData,
												 index % 2 == 0 ? ordinaryExpectations : composedExpectations,
												 &result, &error) ||
					result == nil || !result.metadataValidated || result.receipt == nil) {
					ok = NO;
				} else {
					NSData *expected = index % 2 == 0 ? ordinaryExpectedFile : composedExpectedFile;
					if (![result.receipt.canonicalReceiptFileData isEqualToData:expected]) ok = NO;
				}
				if (MADReceiptV3ParseReceipt(negativeExpected, &error) != nil || error == nil) ok = NO;
				flags[index] = ok;
			}
		});
	}
	dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
	BOOL concurrentOK = YES;
	for (size_t i = 0; i < 8; i++) concurrentOK = concurrentOK && flags[i];
	MAD_PASS(concurrentOK, "8 concurrent independent validations produce identical deterministic results");
	free(flags);
}

#pragma mark - Compatibility guard: v1/v2 reader refuses v3 receipts

@interface MADRTTestCacheDocument : MADHeadlessDocument
@property (nonatomic, copy) NSURL *testCacheURL;
@end

@implementation MADRTTestCacheDocument
@synthesize testCacheURL = _testCacheURL;
- (NSURL *)urlDataTableCache {
	return _testCacheURL;
}
@end

static void testV1V2ReaderRefusesV3Receipt(void) {
	NSData *ordinaryData = MADRTFixtureData(@"examples/ordinary/receipt.json");
	MADReceiptV3Receipt *receipt = MADReceiptV3ParseReceipt(ordinaryData, NULL);
	MAD_PASS(receipt != nil, "v3 receipt parses before guard test");
	if (receipt == nil) return;
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSURL *root = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-private-receiptv3-guard-%@", NSUUID.UUID.UUIDString]] isDirectory:YES];
	MAD_PASS([fileManager createDirectoryAtURL:root withIntermediateDirectories:YES attributes:nil error:NULL],
			 "guard temp root created");
	NSURL *namespace = [root URLByAppendingPathComponent:@"123456789" isDirectory:YES];
	NSError *error = nil;
	MAD_PASS([MADPrivateStorage prepareManagedDirectoryAtURL:namespace createIfMissing:YES error:&error],
			 "guard managed namespace created: %s", MADRTCString([error description]));
	NSURL *receiptURL = [namespace URLByAppendingPathComponent:@"generation.json"];
	MAD_PASS([MADPrivateStorage writePrivateData:receipt.canonicalReceiptFileData toURL:receiptURL error:&error],
			 "v3 receipt written privately: %s", MADRTCString([error description]));
	NSURL *fixtureURL = [namespace URLByAppendingPathComponent:@"fixture.mad"];
	MAD_PASS(fixtureURL != nil, "guard fixture document URL exists");
	if (fixtureURL == nil) return;
	MADRTTestCacheDocument *document = MADRTAutorelease([[MADRTTestCacheDocument alloc]
		initWithFileURL:fixtureURL]);
	NSURL *stableMapURL = [namespace URLByAppendingPathComponent:@"stable.mdcache"];
	if (stableMapURL != nil) document.testCacheURL = stableMapURL;

	NSDictionary *manifest = nil;
	error = nil;
	MADPublicationReceiptState state = MADPublicationReadReceipt(document, &manifest, &error);
	MAD_PASS(state == MADPublicationReceiptStateInvalid, "v1/v2 reader refuses a v3 generation receipt");
	MAD_PASS(state != MADPublicationReceiptStateLegacy, "v3 receipt is never reinterpreted as legacy");
	MAD_PASS(manifest == nil, "no manifest returned for v3 receipt");
	MAD_PASS(error != nil, "v1/v2 reader reports an error for v3 receipt");
	// Established MADQL error machine contract (MADQLError.h values; asserted as strings
	// so this suite does not depend on the separate public header's module umbrella).
	MAD_PASS_EQUAL(error.domain, @"com.everydayapps.mad.madql", "v1/v2 refusal uses the established error domain");
	MAD_PASS_EQUAL(error.userInfo[@"MADQLDiagnosticCode"], @"E_GENERATION", "v1/v2 refusal diagnostic code");
	MAD_PASS([[error localizedDescription] rangeOfString:@"unsupported version"].location != NSNotFound,
			 "v1/v2 refusal explains the unsupported version");

	MADPublicationReceiptState nullErrorState = MADPublicationReadReceipt(document, NULL, NULL);
	MAD_PASS(nullErrorState == MADPublicationReceiptStateInvalid, "v1/v2 reader refuses v3 receipt with error:NULL");
	[fileManager removeItemAtURL:root error:NULL];
}

#pragma mark - Opt-in benchmark for ordinary and large composed receipts

static NSUInteger MADRTEnvUnsigned(const char *name, NSUInteger fallback) {
	const char *value = getenv(name);
	if (value == NULL || value[0] == '\0') return fallback;
	unsigned long parsed = strtoul(value, NULL, 10);
	return (NSUInteger)parsed;
}

static unsigned long long MADRTMaxRSSKiB(void) {
#if defined(_WIN32)
	return 0; // not exposed by the Windows test link; measure externally if needed
#else
	struct rusage usage;
	if (getrusage(RUSAGE_SELF, &usage) != 0) return 0;
#if defined(__APPLE__)
	return (unsigned long long)(usage.ru_maxrss / 1024);
#else
	return (unsigned long long)usage.ru_maxrss;
#endif
#endif
}

static double MADRTMonotonicSeconds(void) {
#if defined(_WIN32)
	LARGE_INTEGER frequency;
	LARGE_INTEGER counter;
	QueryPerformanceFrequency(&frequency);
	QueryPerformanceCounter(&counter);
	return (double)counter.QuadPart / (double)frequency.QuadPart;
#else
	struct timespec timestamp;
	clock_gettime(CLOCK_MONOTONIC, &timestamp);
	return (double)timestamp.tv_sec + (double)timestamp.tv_nsec / 1000000000.0;
#endif
}

static NSString *MADRTRepeatedHex(NSString *pattern) {
	NSMutableString *result = [NSMutableString string];
	while (result.length < 64) [result appendString:pattern];
	return [result substringToIndex:64];
}

static NSString *MADRTSyntheticGenerationForIndex(NSUInteger index) {
	return [NSString stringWithFormat:@"%08lx-0000-4000-8000-%012lx",
		(unsigned long)index, (unsigned long)index];
}

static void MADRTAppendSyntheticColumns(NSMutableString *json, NSString *prefix, NSUInteger columns) {
	[json appendString:@"["];
	for (NSUInteger i = 0; i < columns; i++) {
		if (i > 0) [json appendString:@","];
		if (i % 4 == 1) {
			[json appendFormat:@"{\"encoding\":\"decimal-string\",\"key\":\"%@_c%lu\",\"scale\":2,\"type\":\"MADDataTypeDecimal\"}",
				prefix, (unsigned long)i];
		} else if (i % 4 == 2) {
			[json appendFormat:@"{\"encoding\":\"string\",\"key\":\"%@_c%lu\",\"type\":\"MADDataTypeString\"}",
				prefix, (unsigned long)i];
		} else {
			[json appendFormat:@"{\"encoding\":\"number\",\"key\":\"%@_c%lu\",\"type\":\"MADDataTypeInteger\"}",
				prefix, (unsigned long)i];
		}
	}
	[json appendString:@"]"];
}

/// Builds a deterministic synthetic composed receipt (one root, `nodes` node
/// entries, `columns` columns per entry) with correct canonical bytes and
/// digest, plus complete expectations.  Used only by the opt-in benchmark.
static NSDictionary *MADRTMakeSyntheticBenchmarkReceipt(NSUInteger nodes, NSUInteger columns) {
	NSString *publicationId = @"ffffffff-ffff-4fff-8fff-ffffffffffff";
	NSString *rootGeneration = MADRTSyntheticGenerationForIndex(0);
	NSString *rowSha = MADRTRepeatedHex(@"1");
	NSString *mapSha = MADRTRepeatedHex(@"2");
	NSString *definitionDigest = MADRTRepeatedHex(@"b");
	NSString *documentRevision = MADRTRepeatedHex(@"c");
	NSString *contextKeyId = MADRTRepeatedHex(@"d");
	NSString *contextBinding = MADRTRepeatedHex(@"e");
	NSString *metadataPlaceholder = MADRTRepeatedHex(@"0");

	NSMutableString *payload = [NSMutableString string];
	[payload appendString:@"{"];
	[payload appendFormat:@"\"columnMapFile\":\"%1$@.mdcache\",\"columns\":", rootGeneration];
	MADRTAppendSyntheticColumns(payload, @"root", 4);
	[payload appendFormat:@",\"documentRevisionSha256\":\"%@\"", documentRevision];
	[payload appendString:@",\"execution\":{\"executedAt\":\"2026-12-27T00:00:00Z\",\"id\":\"eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee\"}"];
	[payload appendFormat:@",\"executionContext\":{\"binding\":\"%@\",\"keyId\":\"%@\",\"scheme\":\"MAD-EXECUTION-CONTEXT-V1\",\"scope\":\"user-local\"}", contextBinding, contextKeyId];
	[payload appendFormat:@",\"executionDefinition\":{\"digest\":\"%@\",\"scheme\":\"MAD-EXECUTION-DEFINITION-V1\"}", definitionDigest];
	[payload appendFormat:@",\"generation\":\"%@\"", rootGeneration];
	[payload appendFormat:@",\"integrity\":{\"columnMapBytes\":2048,\"columnMapSha256\":\"%@\",\"rowFileBytes\":4096,\"rowFileSha256\":\"%@\"}", mapSha, rowSha];
	[payload appendString:@",\"integrityAlgorithm\":\"sha-256\""];
	[payload appendString:@",\"nodes\":{"];
	for (NSUInteger i = 1; i <= nodes; i++) {
		if (i > 1) [payload appendString:@","];
		NSString *generation = MADRTSyntheticGenerationForIndex(i);
		NSString *prefix = [NSString stringWithFormat:@"n%lu", (unsigned long)i];
		[payload appendFormat:@"\"%lu\":{\"columnMapFile\":\"%@.mdcache\",\"columns\":", (unsigned long)i, generation];
		MADRTAppendSyntheticColumns(payload, prefix, columns);
		[payload appendFormat:@",\"generation\":\"%@\",\"integrity\":{\"columnMapBytes\":2048,\"columnMapSha256\":\"%@\",\"rowFileBytes\":4096,\"rowFileSha256\":\"%@\"}", generation, mapSha, rowSha];
		[payload appendFormat:@",\"queryIdentifier\":\"%lu\",\"rowCount\":5,\"rowFile\":\"%@.maddb\"}", (unsigned long)i, generation];
	}
	NSArray<NSString *> *baseline = @[
		@"content-integrity-sha-256", @"execution-context-binding-v1",
		@"execution-definition-digest-v1", @"publication-associations-v1",
		@"receipt-metadata-sha-256", @"row-storage-mad-sqlite-result-v1",
	];
	[payload appendString:@"}" ]; // close nodes
	[payload appendString:@",\"publication\":{\"state\":\"committed\"}"];
	[payload appendFormat:@",\"publicationId\":\"%@\"", publicationId];
	[payload appendString:@",\"publishedAt\":\"2026-12-27T00:05:00Z\",\"queryIdentifier\":\"0\",\"requiredCapabilities\":["];
	for (NSUInteger i = 0; i < baseline.count; i++) {
		if (i > 0) [payload appendString:@","];
		[payload appendFormat:@"\"%@\"", baseline[i]];
	}
	[payload appendString:@"]"];
	[payload appendString:@",\"rowCount\":6"];
	[payload appendFormat:@",\"rowFile\":\"%@.maddb\"", rootGeneration];
	[payload appendString:@",\"rowStorage\":{\"format\":\"mad-sqlite-result\",\"version\":1}"];
	[payload appendString:@",\"sources\":[],\"version\":3}"];

	NSData *payloadJSON = [payload dataUsingEncoding:NSUTF8StringEncoding];
	if (payloadJSON == nil) return nil;
	NSData *canonicalPayload = [MADReceiptV3JSON canonicalJSONDataFromData:payloadJSON error:NULL];
	if (canonicalPayload == nil) return nil;
	NSString *metadataDigest = MADReceiptV3MetadataSHA256ForCanonicalPayloadData(canonicalPayload);

	NSMutableString *fullObject = [payload mutableCopy];
	NSRange closing = [fullObject rangeOfString:@"}" options:NSBackwardsSearch];
	if (closing.location == NSNotFound) return nil;
	NSString *placeholderField = [NSString stringWithFormat:@",\"metadataSha256\":\"%@\"", metadataPlaceholder];
	[fullObject insertString:placeholderField atIndex:closing.location];
	NSData *fullObjectData = [fullObject dataUsingEncoding:NSUTF8StringEncoding];
	if (fullObjectData == nil) return nil;
	NSData *placeholderCanonical = [MADReceiptV3JSON canonicalJSONDataFromData:fullObjectData error:NULL];
	if (placeholderCanonical == nil) return nil;
	NSData *receiptFile = MADRTReplaceBytesOnce(placeholderCanonical, MADRTUTF8(metadataPlaceholder), MADRTUTF8(metadataDigest));
	if (receiptFile == nil) return nil;
	NSMutableData *fileWithLF = [receiptFile mutableCopy];
	[fileWithLF appendBytes:"\n" length:1];
	NSData *receiptData = [fileWithLF copy];

	NSMutableArray<NSString *> *requiredNodes = [NSMutableArray arrayWithCapacity:nodes];
	NSMutableDictionary<NSString *, MADReceiptV3MapObservation *> *observations =
		[NSMutableDictionary dictionaryWithCapacity:nodes + 1];
	NSNumber *mapBytes = [NSNumber numberWithUnsignedLongLong:2048];
	NSArray<NSString *> *generations = @[rootGeneration];
	for (NSUInteger i = 1; i <= nodes; i++) {
		NSString *identifier = [NSString stringWithFormat:@"%lu", (unsigned long)i];
		[requiredNodes addObject:identifier];
		[observations setObject:MADRTAutorelease([[MADReceiptV3MapObservation alloc]
			initWithMarkerState:MADReceiptV3MapMarkerStatePresent
			marker:MADRTAutorelease([[MADReceiptV3MapMarker alloc]
				initWithSchema:MADReceiptV3MapMarkerSchemaName publicationId:publicationId
				entryGeneration:MADRTSyntheticGenerationForIndex(i) queryIdentifier:identifier receiptVersion:3])
			observedColumnMapSha256:mapSha observedColumnMapBytes:mapBytes]) forKey:MADRTSyntheticGenerationForIndex(i)];
	}
	(void)generations;
	[observations setObject:MADRTAutorelease([[MADReceiptV3MapObservation alloc]
		initWithMarkerState:MADReceiptV3MapMarkerStatePresent
		marker:MADRTAutorelease([[MADReceiptV3MapMarker alloc]
			initWithSchema:MADReceiptV3MapMarkerSchemaName publicationId:publicationId
			entryGeneration:rootGeneration queryIdentifier:@"0" receiptVersion:3])
		observedColumnMapSha256:mapSha observedColumnMapBytes:mapBytes]) forKey:rootGeneration];
	MADReceiptV3Expectations *expectations = MADRTMakeExpectations(definitionDigest, contextKeyId,
		contextBinding, @[], requiredNodes, @NO, nil, nil, observations, nil, nil);
	if (receiptData == nil || expectations == nil) return nil;
	return @{ @"data": receiptData, @"expectations": expectations, @"rootGeneration": rootGeneration };
}

static void testLargeSyntheticReceiptBenchmarkOptIn(void) {
	const char *enabled = getenv("MAD_RECEIPT_V3_BENCH");
	if (enabled == NULL || strcmp(enabled, "1") != 0) return;
	NSUInteger iterations = MADRTEnvUnsigned("MAD_RECEIPT_V3_BENCH_ITERATIONS", 10);
	if (iterations == 0) iterations = 1;
	NSUInteger nodes = MADRTEnvUnsigned("MAD_RECEIPT_V3_BENCH_NODES", 2000);
	NSUInteger columns = MADRTEnvUnsigned("MAD_RECEIPT_V3_BENCH_COLUMNS", 16);

	NSDictionary *manifest = MADRTDictionaryValue(MADRTFixtureJSON(@"cases.json"));
	NSDictionary *bundles = MADRTDictionaryValue(manifest[@"bundles"]);
	NSData *ordinaryData = MADRTFixtureData(@"examples/ordinary/receipt.json");
	MADReceiptV3Expectations *ordinaryExpectations = MADRTExpectationsFromFacts(
		MADRTDictionaryValue(bundles[@"ordinary"]), MADRTReceiptRootGeneration(ordinaryData));
	@autoreleasepool {
		MADReceiptV3ValidationResult *warm = nil;
		MAD_PASS(MADReceiptV3ValidateReceipt(ordinaryData, ordinaryExpectations, &warm, NULL),
				 "ordinary benchmark input validates");
	}

	double ordinaryParseMs = 0, ordinaryValidateMs = 0, ordinaryCanonicalizeMs = 0;
	NSUInteger ordinaryFailures = 0;
	double start = MADRTMonotonicSeconds();
	for (NSUInteger i = 0; i < iterations; i++) {
		@autoreleasepool {
			NSError *error = nil;
			MADReceiptV3Receipt *receipt = MADReceiptV3ParseReceipt(ordinaryData, &error);
			if (receipt == nil) ordinaryFailures++;
		}
	}
	ordinaryParseMs = (MADRTMonotonicSeconds() - start) * 1000.0 / (double)iterations;
	start = MADRTMonotonicSeconds();
	for (NSUInteger i = 0; i < iterations; i++) {
		@autoreleasepool {
			MADReceiptV3ValidationResult *result = nil;
			if (!MADReceiptV3ValidateReceipt(ordinaryData, ordinaryExpectations, &result, NULL) ||
				!result.metadataValidated) ordinaryFailures++;
		}
	}
	ordinaryValidateMs = (MADRTMonotonicSeconds() - start) * 1000.0 / (double)iterations;
	NSData *ordinaryFile = MADRTFixtureData(@"examples/ordinary/receipt.json");
	start = MADRTMonotonicSeconds();
	for (NSUInteger i = 0; i < iterations; i++) {
		@autoreleasepool {
			if ([MADReceiptV3JSON canonicalJSONDataFromData:ordinaryFile error:NULL] == nil) ordinaryFailures++;
		}
	}
	ordinaryCanonicalizeMs = (MADRTMonotonicSeconds() - start) * 1000.0 / (double)iterations;
	printf("BENCH receipt_v3 ordinary nodes=0 columns=0 bytes=%lu iterations=%lu parse_ms=%.3f validate_ms=%.3f canonicalize_ms=%.3f maxrss_kib=%llu failures=%lu\n",
		(unsigned long)ordinaryData.length, (unsigned long)iterations,
		ordinaryParseMs, ordinaryValidateMs, ordinaryCanonicalizeMs,
		MADRTMaxRSSKiB(), (unsigned long)ordinaryFailures);
	fflush(stdout);
	MAD_PASS(ordinaryFailures == 0, "ordinary benchmark iterations succeeded");

	if (nodes > 0 && columns > 0) {
		NSDictionary *benchmark = nil;
		@autoreleasepool {
			benchmark = MADRTRetain(MADRTMakeSyntheticBenchmarkReceipt(nodes, columns));
		}
		id syntheticDataValue = benchmark[@"data"];
		id syntheticExpectationsValue = benchmark[@"expectations"];
		NSData *syntheticData = [syntheticDataValue isKindOfClass:[NSData class]] ? syntheticDataValue : nil;
		MADReceiptV3Expectations *syntheticExpectations =
			[syntheticExpectationsValue isKindOfClass:[MADReceiptV3Expectations class]] ? syntheticExpectationsValue : nil;
		MAD_PASS(syntheticData != nil && syntheticExpectations != nil, "synthetic composed receipt generated");
		if (syntheticData != nil && syntheticExpectations != nil) {
			@autoreleasepool {
				MADReceiptV3ValidationResult *validation = nil;
				BOOL warmOK = MADReceiptV3ValidateReceipt(syntheticData, syntheticExpectations, &validation, NULL);
				MAD_PASS(warmOK && validation.metadataValidated, "synthetic composed receipt validates");
				MADReceiptV3Receipt *parsedOnce = MADReceiptV3ParseReceipt(syntheticData, NULL);
				MAD_PASS(parsedOnce != nil &&
						 [parsedOnce.canonicalReceiptFileData isEqualToData:syntheticData],
						 "synthetic composed receipt is canonical");
			}
			NSUInteger syntheticFailures = 0;
			double syntheticParseMs = 0, syntheticValidateMs = 0, syntheticCanonicalizeMs = 0;
			start = MADRTMonotonicSeconds();
			for (NSUInteger i = 0; i < iterations; i++) {
				@autoreleasepool {
					MADReceiptV3Receipt *receipt = MADReceiptV3ParseReceipt(syntheticData, NULL);
					if (receipt == nil) syntheticFailures++;
				}
			}
			syntheticParseMs = (MADRTMonotonicSeconds() - start) * 1000.0 / (double)iterations;
			start = MADRTMonotonicSeconds();
			for (NSUInteger i = 0; i < iterations; i++) {
				@autoreleasepool {
					MADReceiptV3ValidationResult *result = nil;
					if (!MADReceiptV3ValidateReceipt(syntheticData, syntheticExpectations, &result, NULL) ||
						!result.metadataValidated) syntheticFailures++;
				}
			}
			syntheticValidateMs = (MADRTMonotonicSeconds() - start) * 1000.0 / (double)iterations;
			start = MADRTMonotonicSeconds();
			for (NSUInteger i = 0; i < iterations; i++) {
				@autoreleasepool {
					if ([MADReceiptV3JSON canonicalJSONDataFromData:syntheticData error:NULL] == nil) syntheticFailures++;
				}
			}
			syntheticCanonicalizeMs = (MADRTMonotonicSeconds() - start) * 1000.0 / (double)iterations;
			printf("BENCH receipt_v3 composed nodes=%lu columns=%lu bytes=%lu iterations=%lu parse_ms=%.3f validate_ms=%.3f canonicalize_ms=%.3f maxrss_kib=%llu failures=%lu\n",
				(unsigned long)nodes, (unsigned long)columns, (unsigned long)syntheticData.length,
				(unsigned long)iterations, syntheticParseMs, syntheticValidateMs,
				syntheticCanonicalizeMs, MADRTMaxRSSKiB(), (unsigned long)syntheticFailures);
			fflush(stdout);
			MAD_PASS(syntheticFailures == 0, "composed benchmark iterations succeeded");
		}
		MADRTRelease(benchmark);
	}
}

#if defined(MAD_TEST_HOOKS)
static void testWriterConfigurationInspectionAndRecovery(void) {
	NSString *key = @"a1f0a1f0a1f0a1f0a1f0a1f0a1f0a1f0a1f0a1f0a1f0a1f0a1f0a1f0a1f0a1f0";
	NSString *binding = @"b1e0b1e0b1e0b1e0b1e0b1e0b1e0b1e0b1e0b1e0b1e0b1e0b1e0b1e0b1e0b1e0";
	MADReceiptV3WriterConfiguration *configuration = MADRTAutorelease(
		[[MADReceiptV3WriterConfiguration alloc] initWithExecutionContextKeyId:key
													  executionContextBinding:binding
													   sourceIdentityProvider:^NSArray<MADReceiptV3Source *> * _Nullable(
														   MADExecutionSourceContextSnapshot *sourceContext,
														   NSError * _Nullable __autoreleasing * _Nullable error) {
			(void)sourceContext;
			(void)error;
			return nil;
		}]);
	MAD_PASS(configuration != nil, "writer configuration initializes");
	MAD_PASS_EQUAL(configuration.executionContextKeyId, key, "key id is preserved");
	MAD_PASS_EQUAL(configuration.executionContextBinding, binding, "binding is preserved");
	MAD_PASS(configuration.sourceIdentityProvider != nil, "source identity provider is retained");
	MAD_PASS(configuration.lockTimeout == -1, "default lock timeout is the standard configured default");
	configuration.lockTimeout = 2.5;
	MAD_PASS(configuration.lockTimeout == 2.5, "lock timeout is mutable test configuration");

	BOOL rejectedKey = NO;
	@try {
		(void)MADRTAutorelease([[MADReceiptV3WriterConfiguration alloc] initWithExecutionContextKeyId:@"short"
																		 executionContextBinding:binding
																		  sourceIdentityProvider:^NSArray<MADReceiptV3Source *> * _Nullable(
																			  MADExecutionSourceContextSnapshot *sourceContext,
																			  NSError * _Nullable __autoreleasing * _Nullable error) {
			(void)sourceContext;
			(void)error;
			return nil;
		}]);
	} @catch (NSException *exception) {
		rejectedKey = [exception.name isEqualToString:NSInvalidArgumentException];
	}
	MAD_PASS(rejectedKey, "non-hex execution context key raises NSInvalidArgumentException");

	BOOL rejectedBinding = NO;
	@try {
		(void)MADRTAutorelease([[MADReceiptV3WriterConfiguration alloc] initWithExecutionContextKeyId:key
																		 executionContextBinding:@"A1F0"
																		  sourceIdentityProvider:^NSArray<MADReceiptV3Source *> * _Nullable(
																			  MADExecutionSourceContextSnapshot *sourceContext,
																			  NSError * _Nullable __autoreleasing * _Nullable error) {
			(void)sourceContext;
			(void)error;
			return nil;
		}]);
	} @catch (NSException *exception) {
		rejectedBinding = [exception.name isEqualToString:NSInvalidArgumentException];
	}
	MAD_PASS(rejectedBinding, "invalid execution context binding raises NSInvalidArgumentException");

	NSError *attachError = nil;
	MAD_PASS(!MADReceiptV3WriterAttachTestConfiguration(nil, configuration, &attachError),
			 "attaching to a document without a shared execution fails");
	MAD_PASS(attachError != nil &&
			 [attachError.domain isEqualToString:MADReceiptV3WriterErrorDomain] &&
			 attachError.code == MADReceiptV3WriterErrorInvalidInput,
			 "attachment failure uses the writer error domain and invalid-input code");
	MAD_PASS(MADReceiptV3WriterTestConfigurationForDocument(nil) == nil,
			 "no configuration exists for nil documents");
	MAD_PASS(!MADReceiptV3WriterDocumentUsesReceiptV3Generations(nil),
			 "nil documents do not select receipt-v3 generation tokens");
	MAD_PASS(MADReceiptV3WriterCapturedExecutionForRootGeneration(nil, @"root") == nil,
			 "no captured execution exists for nil documents");

	NSString *directoryPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[@"mad-rv3-writer-test-" stringByAppendingString:NSUUID.UUID.UUIDString]];
	NSURL *root = [NSURL fileURLWithPath:directoryPath isDirectory:YES];
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSError *directoryError = nil;
	MAD_PASS([fileManager createDirectoryAtURL:root withIntermediateDirectories:YES attributes:nil error:&directoryError],
			 "temporary cache directory created: %s", MADRTCString(directoryError.localizedDescription));

	NSError *absentError = nil;
	MADReceiptV3CacheInspection *absent = MADReceiptV3WriterInspectCache(root, nil, &absentError);
	MAD_PASS(absent != nil && absent.state == MADReceiptV3CachePublicationStateAbsent &&
			 absent.publicationId == nil && absentError == nil,
			 "empty cache directory inspects as absent without error");

	NSData *malformedData = [@"{not-json" dataUsingEncoding:NSUTF8StringEncoding];
	NSURL *receiptURL = [root URLByAppendingPathComponent:@"generation.json"];
	NSError *writeError = nil;
	MAD_PASS([malformedData writeToURL:receiptURL options:0 error:&writeError],
			 "malformed receipt fixture written: %s", MADRTCString(writeError.localizedDescription));
	NSError *invalidError = nil;
	MADReceiptV3CacheInspection *invalid = MADReceiptV3WriterInspectCache(root, nil, &invalidError);
	MAD_PASS(invalid != nil && invalid.state == MADReceiptV3CachePublicationStateInvalidModern &&
			 invalid.failureReason.length > 0 && invalid.publicationId == nil,
			 "malformed receipt inspects as invalid modern with a machine failure reason");

	NSData *before = [NSData dataWithContentsOfURL:receiptURL];
	NSError *recoverError = nil;
	MADReceiptV3RecoveryResult *recovery = nil;
	BOOL recovered = MADReceiptV3WriterRecoverCache(root, nil, nil, nil, nil, &recovery, &recoverError);
	MAD_PASS(!recovered && recoverError != nil &&
			 [recoverError.domain isEqualToString:MADReceiptV3WriterErrorDomain] &&
			 recoverError.code == MADReceiptV3WriterErrorRecoveryRefused,
			 "recovery refuses invalid modern state with the writer recovery-refused code");
	MAD_PASS(recovery != nil &&
			 recovery.inspection.state == MADReceiptV3CachePublicationStateInvalidModern &&
			 !recovery.reconciled,
			 "recovery result reports the invalid modern inspection without reconciliation");
	MAD_PASS([[NSData dataWithContentsOfURL:receiptURL] isEqualToData:before],
			 "recovery refusal leaves the invalid receipt bytes unchanged");

	NSError *cleanupError = nil;
	MAD_PASS([fileManager removeItemAtURL:root error:&cleanupError],
			 "temporary cache directory removed: %s", MADRTCString(cleanupError.localizedDescription));
}

#endif /* defined(MAD_TEST_HOOKS) */

// END SHARED BODY

@interface MADReceiptV3Tests : XCTestCase
@end

@implementation MADReceiptV3Tests

- (void)testTokenVocabularyAndErrorDomain {
	testTokenVocabularyAndErrorDomain();
}

- (void)testCanonicalizationVectors {
	testCanonicalizationVectors();
}

- (void)testCompleteExamplesAndCanonicalBytes {
	testCompleteExamplesAndCanonicalBytes();
}

- (void)testReceiptCaseCorpus {
	testReceiptCaseCorpus();
}

- (void)testReceiptLexicalAndNumericRejections {
	testReceiptLexicalAndNumericRejections();
}

- (void)testSemanticMutationRecomputedDigests {
	testSemanticMutationRecomputedDigests();
}

- (void)testContextAndSourceClassificationDecisions {
	testContextAndSourceClassificationDecisions();
}

- (void)testEvidenceAvailabilityAndCheckedFacts {
	testEvidenceAvailabilityAndCheckedFacts();
}

- (void)testCheckedFactPolicyOnSuccessAndFailure {
	testCheckedFactPolicyOnSuccessAndFailure();
}

- (void)testDiagnosticPrivacyForDynamicMembersAndMalformedNodes {
	testDiagnosticPrivacyForDynamicMembersAndMalformedNodes();
}

- (void)testMapMarkerParsingAndObservation {
	testMapMarkerParsingAndObservation();
}

- (void)testMutableInputIsolation {
	testMutableInputIsolation();
}

- (void)testRepeatedAndConcurrentOperations {
	testRepeatedAndConcurrentOperations();
}

- (void)testV1V2ReaderRefusesV3Receipt {
	testV1V2ReaderRefusesV3Receipt();
}

- (void)testDiagnosticsDoNotEchoSensitiveValues {
	testDiagnosticsDoNotEchoSensitiveValues();
}

#if defined(MAD_TEST_HOOKS)
- (void)testWriterConfigurationInspectionAndRecovery {
	testWriterConfigurationInspectionAndRecovery();
}
#endif

- (void)testLargeSyntheticReceiptBenchmarkOptIn {
	testLargeSyntheticReceiptBenchmarkOptIn();
}

@end
