//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADReceiptV3Validation.m
//  MAD
//
//  Receipt v3 parsing and metadata validation.  See MADReceiptV3.h for the
//  validation order, category semantics and non-claims.  This file performs no
//  file I/O, opens no SQLite database and never hashes result files.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADReceiptV3.h"
#import "MADReceiptV3Internal.h"
#import <MADFoundation/MADURLFactory.h>

#import <Foundation/NSArray.h>
#import <Foundation/NSData.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSException.h>
#import <Foundation/NSSet.h>
#import <Foundation/NSString.h>

#include <limits.h>
#include <stdint.h>

static const int64_t MADReceiptV3MaximumSafeIntegerValue = 9007199254740991LL; // 2^53 - 1

#pragma mark - Error helpers

static BOOL MADMalformedError(NSError **error, NSString *reason, NSString *path, NSString *message) {
	if (error) {
		*error = MADReceiptV3MakeError(MADReceiptV3ErrorMalformedReceipt,
			MADReceiptV3FailureCategoryMalformedReceipt, reason, path, message);
	}
	return NO;
}

static BOOL MADUnsupportedError(NSError **error, NSString *reason, NSString *path, NSString *message) {
	if (error) {
		*error = MADReceiptV3MakeError(MADReceiptV3ErrorUnsupportedPublication,
			MADReceiptV3FailureCategoryUnsupportedPublication, reason, path, message);
	}
	return NO;
}

static BOOL MADInconsistentError(NSError **error, NSString *reason, NSString *path, NSString *message) {
	if (error) {
		*error = MADReceiptV3MakeError(MADReceiptV3ErrorInconsistentMetadata,
			MADReceiptV3FailureCategoryInconsistentMetadata, reason, path, message);
	}
	return NO;
}

static BOOL MADIncompleteError(NSError **error, NSString *reason, NSString *path, NSString *message) {
	if (error) {
		*error = MADReceiptV3MakeError(MADReceiptV3ErrorIncompletePublication,
			MADReceiptV3FailureCategoryIncompletePublication, reason, path, message);
	}
	return NO;
}

static MADReceiptV3VerificationState MADStateForFailureCategory(MADReceiptV3FailureCategory category) {
	switch (category) {
		case MADReceiptV3FailureCategoryMalformedReceipt: return MADReceiptV3VerificationStateMalformedReceipt;
		case MADReceiptV3FailureCategoryInconsistentMetadata: return MADReceiptV3VerificationStateInconsistentMetadata;
		case MADReceiptV3FailureCategoryIncompletePublication: return MADReceiptV3VerificationStateIncompletePublication;
		case MADReceiptV3FailureCategoryUnsupportedPublication: return MADReceiptV3VerificationStateUnsupported;
		case MADReceiptV3FailureCategoryContextIncompatible: return MADReceiptV3VerificationStateContextIncompatible;
		case MADReceiptV3FailureCategoryDefinitionIncompatible: return MADReceiptV3VerificationStateDefinitionIncompatible;
		case MADReceiptV3FailureCategoryCancelled: return MADReceiptV3VerificationStateCancelled;
		case MADReceiptV3FailureCategoryContentDigestMismatch:
		case MADReceiptV3FailureCategoryStructuralDamage: return MADReceiptV3VerificationStateContentInvalid;
		case MADReceiptV3FailureCategoryUnverifiedHistorical: return MADReceiptV3VerificationStateUnverifiedHistorical;
		case MADReceiptV3FailureCategoryNone: return MADReceiptV3VerificationStateDiscovered;
	}
	return MADReceiptV3VerificationStateMalformedReceipt;
}

static MADReceiptV3FailureCategory MADCategoryForParseErrorCode(NSInteger code) {
	switch (code) {
		case MADReceiptV3ErrorJSONLexical:
		case MADReceiptV3ErrorCanonicalization:
		case MADReceiptV3ErrorMalformedReceipt:
			return MADReceiptV3FailureCategoryMalformedReceipt;
		case MADReceiptV3ErrorUnsupportedPublication:
			return MADReceiptV3FailureCategoryUnsupportedPublication;
		case MADReceiptV3ErrorMetadataDigestMismatch:
		case MADReceiptV3ErrorInconsistentMetadata:
		case MADReceiptV3ErrorMalformedMapMarker:
			return MADReceiptV3FailureCategoryInconsistentMetadata;
		case MADReceiptV3ErrorIncompletePublication:
			return MADReceiptV3FailureCategoryIncompletePublication;
		case MADReceiptV3ErrorDefinitionIncompatible:
			return MADReceiptV3FailureCategoryDefinitionIncompatible;
		case MADReceiptV3ErrorContextIncompatible:
			return MADReceiptV3FailureCategoryContextIncompatible;
		case MADReceiptV3ErrorVerificationEvidenceUnavailable:
			return MADReceiptV3FailureCategoryNone;
	}
	return MADReceiptV3FailureCategoryMalformedReceipt;
}

#pragma mark - Schema key sets

static NSSet<NSString *> *gRootRequiredKeys;
static NSSet<NSString *> *gRootOptionalKeys;
static NSSet<NSString *> *gPublicationKeys;
static NSSet<NSString *> *gExecutionKeys;
static NSSet<NSString *> *gExecutionDefinitionKeys;
static NSSet<NSString *> *gFingerprintKeys;
static NSSet<NSString *> *gExecutionContextKeys;
static NSSet<NSString *> *gRowStorageKeys;
static NSSet<NSString *> *gParameterKeys;
static NSSet<NSString *> *gSourceKeys;
static NSSet<NSString *> *gSourceIdentityKeys;
static NSSet<NSString *> *gEntryKeys;
static NSSet<NSString *> *gColumnRequiredKeys;
static NSSet<NSString *> *gColumnOptionalKeys;
static NSSet<NSString *> *gIntegrityKeys;

static void MADInitSchemaKeySets(void) {
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		gRootRequiredKeys = [NSSet setWithArray:@[
			@"version", @"publication", @"publicationId", @"generation", @"queryIdentifier",
			@"publishedAt", @"execution", @"documentRevisionSha256", @"executionDefinition",
			@"executionContext", @"rowStorage", @"requiredCapabilities", @"integrityAlgorithm",
			@"metadataSha256", @"sources", @"nodes", @"rowFile", @"columnMapFile", @"rowCount",
			@"columns", @"integrity",
		]];
		gRootOptionalKeys = [NSSet setWithArray:@[@"parameter"]];
		gPublicationKeys = [NSSet setWithArray:@[@"state"]];
		gExecutionKeys = [NSSet setWithArray:@[@"id", @"executedAt"]];
		gExecutionDefinitionKeys = [NSSet setWithArray:@[@"scheme", @"digest"]];
		gFingerprintKeys = [NSSet setWithArray:@[@"scheme", @"algorithm", @"keyId", @"digest"]];
		gExecutionContextKeys = [NSSet setWithArray:@[@"scheme", @"scope", @"keyId", @"binding"]];
		gRowStorageKeys = [NSSet setWithArray:@[@"format", @"version"]];
		gParameterKeys = [NSSet setWithArray:@[@"declarationDigest", @"valueFingerprint"]];
		gSourceKeys = [NSSet setWithArray:@[@"driver", @"identity"]];
		gSourceIdentityKeys = [NSSet setWithArray:@[@"scheme", @"algorithm", @"keyId", @"digest"]];
		gEntryKeys = [NSSet setWithArray:@[
			@"generation", @"queryIdentifier", @"rowFile", @"columnMapFile", @"rowCount",
			@"columns", @"integrity",
		]];
		gColumnRequiredKeys = [NSSet setWithArray:@[@"key", @"type", @"encoding"]];
		gColumnOptionalKeys = [NSSet setWithArray:@[@"scale"]];
		gIntegrityKeys = [NSSet setWithArray:@[
			@"rowFileSha256", @"rowFileBytes", @"columnMapSha256", @"columnMapBytes",
		]];
	});
}

static NSString *MADMemberPath(NSString *basePath, NSString *member) {
	return [basePath stringByAppendingFormat:@".%@", member];
}

static NSString *MADIndexPath(NSString *basePath, NSString *member, NSUInteger index) {
	return [basePath stringByAppendingFormat:@".%@[%lu]", member, (unsigned long)index];
}

/// Placeholder used in diagnostics when a dynamic JSON member name is not a
/// known schema member or has not passed syntax validation.  Dynamic names are
/// never copied into field paths before their syntax suitability is known.
static NSString * const MADUnexpectedMemberPlaceholder = @"<unexpected>";

/// Builds a safe node diagnostic path: a syntactically validated canonical
/// positive decimal node identifier may be included; anything else uses the
/// generic placeholder so malformed or private-looking names are not echoed.
static NSString *MADSafeDynamicNodePath(NSString *identifier) {
	if (identifier != nil && MADReceiptV3IsCanonicalPositiveDecimal(identifier)) {
		return MADMemberPath(@"$.nodes", identifier);
	}
	return MADMemberPath(@"$.nodes", MADUnexpectedMemberPlaceholder);
}

static BOOL MADIsJSONObject(id value) {
	return [value isKindOfClass:[NSDictionary class]] || [value isKindOfClass:[MADReceiptV3JSONObject class]];
}

static id MADJSONObjectValue(id object, NSString *key) {
	if ([object isKindOfClass:[MADReceiptV3JSONObject class]]) {
		return [(MADReceiptV3JSONObject *)object objectForKey:key];
	}
	if ([object isKindOfClass:[NSDictionary class]]) {
		return [(NSDictionary *)object objectForKey:key];
	}
	return nil;
}

static NSArray<NSString *> *MADJSONObjectKeys(id object) {
	if ([object isKindOfClass:[MADReceiptV3JSONObject class]]) {
		return [(MADReceiptV3JSONObject *)object allKeys];
	}
	if ([object isKindOfClass:[NSDictionary class]]) {
		return [(NSDictionary *)object allKeys];
	}
	return @[];
}

static BOOL MADValidateExactKeys(id dictionary,
								 NSSet<NSString *> *required,
								 NSSet<NSString *> *optional,
								 NSString *basePath,
								 NSError **error) {
	for (NSString *key in MADJSONObjectKeys(dictionary)) {
		if (![required containsObject:key] && !(optional != nil && [optional containsObject:key])) {
			NSString *path = MADMemberPath(basePath, MADUnexpectedMemberPlaceholder);
			return MADMalformedError(error, @"unexpected_field", path,
				@"The receipt contains an unexpected field.");
		}
	}
	for (NSString *key in required) {
		if (MADJSONObjectValue(dictionary, key) == nil) {
			NSString *path = [basePath isEqualToString:@"$"] ? [@"$" stringByAppendingFormat:@".%@", key]
				: MADMemberPath(basePath, key);
			return MADMalformedError(error, @"missing_required_field", path,
				@"The receipt is missing a required field.");
		}
	}
	return YES;
}

static BOOL MADReadDictionary(id dictionary, NSString *key, NSString *basePath,
							  id *outValue, NSError **error) {
	id value = MADJSONObjectValue(dictionary, key);
	if (!MADIsJSONObject(value)) {
		return MADMalformedError(error, @"invalid_field_type", MADMemberPath(basePath, key),
			@"A receipt field must be an object.");
	}
	if (outValue != NULL) *outValue = value;
	return YES;
}

static BOOL MADReadArray(id dictionary, NSString *key, NSString *basePath,
						 NSArray **outValue, NSError **error) {
	id value = MADJSONObjectValue(dictionary, key);
	if (![value isKindOfClass:[NSArray class]]) {
		return MADMalformedError(error, @"invalid_field_type", MADMemberPath(basePath, key),
			@"A receipt field must be an array.");
	}
	if (outValue != NULL) *outValue = (NSArray *)value;
	return YES;
}

static BOOL MADReadString(id dictionary, NSString *key, NSString *basePath,
						  NSString **outValue, NSError **error) {
	id value = MADJSONObjectValue(dictionary, key);
	if (![value isKindOfClass:[NSString class]]) {
		return MADMalformedError(error, @"invalid_field_type", MADMemberPath(basePath, key),
			@"A receipt field must be a string.");
	}
	if (outValue != NULL) *outValue = (NSString *)value;
	return YES;
}

static BOOL MADReadInteger(id dictionary, NSString *key, NSString *basePath,
						   int64_t minimum, int64_t maximum,
						   int64_t *outValue, NSError **error) {
	id value = MADJSONObjectValue(dictionary, key);
	if (![value isKindOfClass:[MADReceiptV3JSONNumber class]]) {
		return MADMalformedError(error, @"invalid_field_type", MADMemberPath(basePath, key),
			@"A receipt field must be an integer.");
	}
	int64_t integer = 0;
	NSError *numberError = nil;
	if (![(MADReceiptV3JSONNumber *)value getCanonicalIntegerValue:&integer error:&numberError]) {
		if (error) *error = numberError;
		return NO;
	}
	if (integer < minimum || integer > maximum) {
		return MADMalformedError(error, @"invalid_field_value", MADMemberPath(basePath, key),
			@"A receipt integer is outside its permitted range.");
	}
	if (outValue != NULL) *outValue = integer;
	return YES;
}

static BOOL MADReadSHA256(id dictionary, NSString *key, NSString *basePath,
						  NSString **outValue, NSError **error) {
	NSString *string = nil;
	if (!MADReadString(dictionary, key, basePath, &string, error)) return NO;
	if (!MADReceiptV3IsLowercaseSHA256Hex(string)) {
		return MADMalformedError(error, @"invalid_field_format", MADMemberPath(basePath, key),
			@"A receipt digest field is not a lowercase SHA-256 hex value.");
	}
	if (outValue != NULL) *outValue = string;
	return YES;
}

static BOOL MADReadUUID(id dictionary, NSString *key, NSString *basePath,
						NSString **outValue, NSError **error) {
	NSString *string = nil;
	if (!MADReadString(dictionary, key, basePath, &string, error)) return NO;
	if (!MADReceiptV3IsCanonicalUUID(string)) {
		return MADMalformedError(error, @"invalid_field_format", MADMemberPath(basePath, key),
			@"A receipt identifier is not a canonical lowercase UUID v4.");
	}
	if (outValue != NULL) *outValue = string;
	return YES;
}

static BOOL MADReadTimestamp(id dictionary, NSString *key, NSString *basePath,
							 NSString **outValue, NSError **error) {
	NSString *string = nil;
	if (!MADReadString(dictionary, key, basePath, &string, error)) return NO;
	if (!MADReceiptV3IsUTCTimestampSyntax(string)) {
		return MADMalformedError(error, @"invalid_timestamp", MADMemberPath(basePath, key),
			@"A receipt timestamp is not in strict UTC form.");
	}
	if (outValue != NULL) *outValue = string;
	return YES;
}

static BOOL MADReadConstString(id dictionary, NSString *key, NSString *basePath,
							   NSString *expected, NSString *reason,
							   NSString **outValue, NSError **error) {
	id value = MADJSONObjectValue(dictionary, key);
	if (![value isKindOfClass:[NSString class]]) {
		return MADMalformedError(error, @"invalid_field_type", MADMemberPath(basePath, key),
			@"A receipt field must be a string.");
	}
	NSString *string = (NSString *)value;
	if (string.length > 0 && ![string isEqualToString:expected]) {
		return MADUnsupportedError(error, reason, MADMemberPath(basePath, key),
			@"The receipt uses a construct this build does not support.");
	}
	if (![string isEqualToString:expected]) {
		return MADMalformedError(error, @"invalid_field_value", MADMemberPath(basePath, key),
			@"A receipt field has an unsupported value.");
	}
	if (outValue != NULL) *outValue = string;
	return YES;
}

#pragma mark - Envelope / unsupported constructs (design §5.6 layer 1)

static BOOL MADScanColumnsForUnsupported(id columnsValue, NSString *basePath, NSError **error) {
	if (![columnsValue isKindOfClass:[NSArray class]]) return YES;
	NSArray *columns = (NSArray *)columnsValue;
	for (NSUInteger i = 0; i < columns.count; i++) {
		id column = columns[i];
		if (!MADIsJSONObject(column)) continue;
		id typeValue = MADJSONObjectValue(column, @"type");
		if (![typeValue isKindOfClass:[NSString class]]) continue;
		NSString *type = (NSString *)typeValue;
		if (type.length == 0) continue; // schema minLength violation → malformed later
		if (!MADReceiptV3IsKnownDataTypeToken(type)) {
			return MADUnsupportedError(error, @"unsupported_column_type",
				MADIndexPath(basePath, @"columns", i) ?: basePath,
				@"The receipt uses an unsupported column type.");
		}
	}
	return YES;
}

static BOOL MADCheckEnvelopeUnsupported(id rootValue, NSError **error) {
	if (!MADIsJSONObject(rootValue)) return YES;
	id root = rootValue;
	id versionValue = MADJSONObjectValue(root, @"version");
	if ([versionValue isKindOfClass:[MADReceiptV3JSONNumber class]]) {
		int64_t version = 0;
		if ([(MADReceiptV3JSONNumber *)versionValue getCanonicalIntegerValue:&version error:NULL] &&
			version != 3) {
			return MADUnsupportedError(error, @"unsupported_version", @"$.version",
				@"The generation receipt uses an unsupported version.");
		}
	}
	id storageValue = MADJSONObjectValue(root, @"rowStorage");
	if (MADIsJSONObject(storageValue)) {
		id storage = storageValue;
		id format = MADJSONObjectValue(storage, @"format");
		if ([format isKindOfClass:[NSString class]] && [(NSString *)format length] > 0 &&
			![format isEqualToString:@"mad-sqlite-result"]) {
			return MADUnsupportedError(error, @"unsupported_row_storage", @"$.rowStorage.format",
				@"The receipt uses an unsupported row storage format.");
		}
		id storageVersion = MADJSONObjectValue(storage, @"version");
		if ([storageVersion isKindOfClass:[MADReceiptV3JSONNumber class]]) {
			int64_t value = 0;
			if ([(MADReceiptV3JSONNumber *)storageVersion getCanonicalIntegerValue:&value error:NULL] &&
				value != 1) {
				return MADUnsupportedError(error, @"unsupported_row_storage", @"$.rowStorage.version",
					@"The receipt uses an unsupported row storage version.");
			}
		}
	}
	id algorithmValue = MADJSONObjectValue(root, @"integrityAlgorithm");
	if ([algorithmValue isKindOfClass:[NSString class]] && [(NSString *)algorithmValue length] > 0 &&
		![algorithmValue isEqualToString:@"sha-256"]) {
		return MADUnsupportedError(error, @"unsupported_integrity_algorithm", @"$.integrityAlgorithm",
			@"The receipt uses an unsupported integrity algorithm.");
	}
	id capabilitiesValue = MADJSONObjectValue(root, @"requiredCapabilities");
	if ([capabilitiesValue isKindOfClass:[NSArray class]]) {
		NSArray *capabilities = (NSArray *)capabilitiesValue;
		for (NSUInteger i = 0; i < capabilities.count; i++) {
			id capability = capabilities[i];
			if (![capability isKindOfClass:[NSString class]] || [(NSString *)capability length] == 0) continue;
			if (!MADReceiptV3IsKnownCapabilityToken((NSString *)capability)) {
				return MADUnsupportedError(error, @"unsupported_capability",
					MADIndexPath(@"$", @"requiredCapabilities", i),
					@"The receipt requires an unsupported capability.");
			}
		}
	}
	id definitionValue = MADJSONObjectValue(root, @"executionDefinition");
	if (MADIsJSONObject(definitionValue)) {
		id scheme = MADJSONObjectValue(definitionValue, @"scheme");
		if ([scheme isKindOfClass:[NSString class]] && [(NSString *)scheme length] > 0 &&
			![scheme isEqualToString:@"MAD-EXECUTION-DEFINITION-V1"]) {
			return MADUnsupportedError(error, @"unsupported_execution_definition_scheme",
				@"$.executionDefinition.scheme",
				@"The receipt uses an unsupported execution definition scheme.");
		}
	}
	id contextValue = MADJSONObjectValue(root, @"executionContext");
	if (MADIsJSONObject(contextValue)) {
		id context = contextValue;
		id scheme = MADJSONObjectValue(context, @"scheme");
		if ([scheme isKindOfClass:[NSString class]] && [(NSString *)scheme length] > 0 &&
			![scheme isEqualToString:@"MAD-EXECUTION-CONTEXT-V1"]) {
			return MADUnsupportedError(error, @"unsupported_execution_context_scheme",
				@"$.executionContext.scheme",
				@"The receipt uses an unsupported execution context scheme.");
		}
		id scope = MADJSONObjectValue(context, @"scope");
		if ([scope isKindOfClass:[NSString class]] && [(NSString *)scope length] > 0 &&
			![scope isEqualToString:@"user-local"]) {
			return MADUnsupportedError(error, @"unsupported_execution_context_scope",
				@"$.executionContext.scope",
				@"The receipt uses an unsupported execution context scope.");
		}
	}
	id parameterValue = MADJSONObjectValue(root, @"parameter");
	if (MADIsJSONObject(parameterValue)) {
		id fingerprintValue = MADJSONObjectValue(parameterValue, @"valueFingerprint");
		if (MADIsJSONObject(fingerprintValue)) {
			id fingerprint = fingerprintValue;
			id scheme = MADJSONObjectValue(fingerprint, @"scheme");
			if ([scheme isKindOfClass:[NSString class]] && [(NSString *)scheme length] > 0 &&
				![scheme isEqualToString:@"MAD-PARAM-VALUES-V1"]) {
				return MADUnsupportedError(error, @"unsupported_parameter_fingerprint_scheme",
					@"$.parameter.valueFingerprint.scheme",
					@"The receipt uses an unsupported parameter fingerprint scheme.");
			}
			id algorithm = MADJSONObjectValue(fingerprint, @"algorithm");
			if ([algorithm isKindOfClass:[NSString class]] && [(NSString *)algorithm length] > 0 &&
				![algorithm isEqualToString:@"hmac-sha256"]) {
				return MADUnsupportedError(error, @"unsupported_parameter_fingerprint_algorithm",
					@"$.parameter.valueFingerprint.algorithm",
					@"The receipt uses an unsupported parameter fingerprint algorithm.");
			}
		}
	}
	id sourcesValue = MADJSONObjectValue(root, @"sources");
	if ([sourcesValue isKindOfClass:[NSArray class]]) {
		NSArray *sources = (NSArray *)sourcesValue;
		for (NSUInteger i = 0; i < sources.count; i++) {
			id source = sources[i];
			if (!MADIsJSONObject(source)) continue;
			id identityValue = MADJSONObjectValue(source, @"identity");
			if (!MADIsJSONObject(identityValue)) continue;
			id identity = identityValue;
			NSString *basePath = MADIndexPath(@"$", @"sources", i);
			id scheme = MADJSONObjectValue(identity, @"scheme");
			if ([scheme isKindOfClass:[NSString class]] && [(NSString *)scheme length] > 0 &&
				![scheme isEqualToString:@"MAD-SOURCE-IDENTITY-V1"]) {
				return MADUnsupportedError(error, @"unsupported_source_identity_scheme",
					MADMemberPath(basePath, @"identity.scheme"),
					@"The receipt uses an unsupported source identity scheme.");
			}
			id algorithm = MADJSONObjectValue(identity, @"algorithm");
			if ([algorithm isKindOfClass:[NSString class]] && [(NSString *)algorithm length] > 0 &&
				![algorithm isEqualToString:@"hmac-sha256"]) {
				return MADUnsupportedError(error, @"unsupported_source_identity_algorithm",
					MADMemberPath(basePath, @"identity.algorithm"),
					@"The receipt uses an unsupported source identity algorithm.");
			}
		}
	}
	if (!MADScanColumnsForUnsupported(MADJSONObjectValue(root, @"columns"), @"$", error)) return NO;
	id nodesValue = MADJSONObjectValue(root, @"nodes");
	if (MADIsJSONObject(nodesValue)) {
		id nodes = nodesValue;
		for (NSString *key in MADJSONObjectKeys(nodes)) {
			id entry = MADJSONObjectValue(nodes, key);
			if (!MADIsJSONObject(entry)) continue;
			NSString *basePath = MADSafeDynamicNodePath(key);
			if (!MADScanColumnsForUnsupported(MADJSONObjectValue(entry, @"columns"), basePath, error)) return NO;
		}
	}
	return YES;
}

#pragma mark - Schema parsing (design §5.6 layer 2)

static BOOL MADParseColumn(id value, NSString *basePath, NSUInteger index,
						   MADReceiptV3Column **outColumn, NSError **error) {
	if (!MADIsJSONObject(value)) {
		return MADMalformedError(error, @"invalid_field_type", MADIndexPath(basePath, @"columns", index),
			@"A column entry must be an object.");
	}
	id dictionary = value;
	NSString *path = MADIndexPath(basePath, @"columns", index);
	if (!MADValidateExactKeys(dictionary, gColumnRequiredKeys, gColumnOptionalKeys, path, error)) return NO;
	NSString *key = nil;
	if (!MADReadString(dictionary, @"key", path, &key, error)) return NO;
	if (key.length == 0) {
		return MADMalformedError(error, @"invalid_field_value", MADMemberPath(path, @"key"),
			@"A column key must not be empty.");
	}
	NSString *type = nil;
	if (!MADReadString(dictionary, @"type", path, &type, error)) return NO;
	if (type.length == 0) {
		return MADMalformedError(error, @"invalid_field_value", MADMemberPath(path, @"type"),
			@"A column type must not be empty.");
	}
	if (!MADReceiptV3IsKnownDataTypeToken(type)) {
		return MADUnsupportedError(error, @"unsupported_column_type", MADMemberPath(path, @"type"),
			@"The receipt uses an unsupported column type.");
	}
	NSString *encoding = nil;
	if (!MADReadString(dictionary, @"encoding", path, &encoding, error)) return NO;
	if (!MADReceiptV3IsKnownEncodingToken(encoding)) {
		return MADMalformedError(error, @"invalid_encoding", MADMemberPath(path, @"encoding"),
			@"A column encoding token is not recognized.");
	}
	BOOL hasScale = NO;
	int64_t scale = 0;
	if (MADJSONObjectValue(dictionary, @"scale") != nil) {
		if (!MADReadInteger(dictionary, @"scale", path, 1, 38, &scale, error)) return NO;
		hasScale = YES;
	}
	MADReceiptV3Column *column = [[MADReceiptV3Column alloc] mad_init];
	column.key = key;
	column.type = type;
	column.encoding = encoding;
	column.hasScale = hasScale;
	column.scale = (NSInteger)scale;
	if (outColumn != NULL) *outColumn = column;
	return YES;
}

static BOOL MADParseIntegrity(id value, NSString *basePath, NSUInteger index,
							  NSString *entryPath, MADReceiptV3Integrity **outIntegrity,
							  NSError **error) {
	NSString *path = MADMemberPath(entryPath, @"integrity");
	if (!MADIsJSONObject(value)) {
		return MADMalformedError(error, @"invalid_field_type", path,
			@"A result integrity description must be an object.");
	}
	(void)basePath; (void)index;
	id dictionary = value;
	if (!MADValidateExactKeys(dictionary, gIntegrityKeys, nil, path, error)) return NO;
	NSString *rowSha = nil, *mapSha = nil;
	int64_t rowBytes = 0, mapBytes = 0;
	if (!MADReadSHA256(dictionary, @"rowFileSha256", path, &rowSha, error)) return NO;
	if (!MADReadInteger(dictionary, @"rowFileBytes", path, 1, MADReceiptV3MaximumSafeIntegerValue, &rowBytes, error)) return NO;
	if (!MADReadSHA256(dictionary, @"columnMapSha256", path, &mapSha, error)) return NO;
	if (!MADReadInteger(dictionary, @"columnMapBytes", path, 1, MADReceiptV3MaximumSafeIntegerValue, &mapBytes, error)) return NO;
	MADReceiptV3Integrity *integrity = [[MADReceiptV3Integrity alloc] mad_init];
	integrity.rowFileSha256 = rowSha;
	integrity.rowFileBytes = (uint64_t)rowBytes;
	integrity.columnMapSha256 = mapSha;
	integrity.columnMapBytes = (uint64_t)mapBytes;
	if (outIntegrity != NULL) *outIntegrity = integrity;
	return YES;
}

static MADReceiptV3ResultEntry *MADParseEntry(id dictionary,
											  NSString *basePath,
											  BOOL isRoot,
											  BOOL validateExactKeys,
											  NSError **error) {
	if (validateExactKeys && !MADValidateExactKeys(dictionary, gEntryKeys, nil, basePath, error)) {
		return nil;
	}
	NSString *generation = nil;
	if (!MADReadUUID(dictionary, @"generation", basePath, &generation, error)) return nil;
	NSString *queryIdentifier = nil;
	if (!MADReadString(dictionary, @"queryIdentifier", basePath, &queryIdentifier, error)) return nil;
	if (isRoot) {
		if (![queryIdentifier isEqualToString:@"0"]) {
			MADMalformedError(error, @"invalid_query_identifier",
				MADMemberPath(basePath, @"queryIdentifier"),
				@"The root query identifier must be \"0\".");
			return nil;
		}
	} else if (!MADReceiptV3IsCanonicalPositiveDecimal(queryIdentifier)) {
		MADMalformedError(error, @"invalid_query_identifier",
			MADMemberPath(basePath, @"queryIdentifier"),
			@"A node query identifier must be a canonical positive decimal.");
		return nil;
	}
	NSString *rowFile = nil, *columnMapFile = nil;
	if (!MADReadString(dictionary, @"rowFile", basePath, &rowFile, error)) return nil;
	if (!MADReceiptV3IsSafeFileName(rowFile)) {
		MADMalformedError(error, @"invalid_field_format", MADMemberPath(basePath, @"rowFile"),
			@"A row file name is not a safe plain filename.");
		return nil;
	}
	if (!MADReadString(dictionary, @"columnMapFile", basePath, &columnMapFile, error)) return nil;
	if (!MADReceiptV3IsSafeFileName(columnMapFile)) {
		MADMalformedError(error, @"invalid_field_format", MADMemberPath(basePath, @"columnMapFile"),
			@"A column map file name is not a safe plain filename.");
		return nil;
	}
	int64_t rowCount = 0;
	if (!MADReadInteger(dictionary, @"rowCount", basePath, 0, MADReceiptV3MaximumSafeIntegerValue, &rowCount, error)) return nil;
	NSArray *columnValues = nil;
	if (!MADReadArray(dictionary, @"columns", basePath, &columnValues, error)) return nil;
	if (rowCount >= 1 && columnValues.count == 0) {
		MADMalformedError(error, @"empty_columns_with_rows", MADMemberPath(basePath, @"columns"),
			@"A result with rows must declare at least one column.");
		return nil;
	}
	NSMutableArray<MADReceiptV3Column *> *columns = [NSMutableArray arrayWithCapacity:columnValues.count];
	for (NSUInteger i = 0; i < columnValues.count; i++) {
		MADReceiptV3Column *column = nil;
		if (!MADParseColumn(columnValues[i], basePath, i, &column, error)) return nil;
		[columns addObject:column];
	}
	MADReceiptV3Integrity *integrity = nil;
	if (!MADParseIntegrity(MADJSONObjectValue(dictionary, @"integrity"), basePath, 0, basePath, &integrity, error)) return nil;
	MADReceiptV3ResultEntry *entry = [[MADReceiptV3ResultEntry alloc] mad_init];
	entry.generation = generation;
	entry.queryIdentifier = queryIdentifier;
	entry.rowFile = rowFile;
	entry.columnMapFile = columnMapFile;
	entry.rowCount = (uint64_t)rowCount;
	entry.columns = [columns copy];
	entry.integrity = integrity;
	return entry;
}

static MADReceiptV3Fingerprint *MADParseFingerprint(id dictionary,
													NSString *basePath,
													NSError **error) {
	if (!MADValidateExactKeys(dictionary, gFingerprintKeys, nil, basePath, error)) return nil;
	NSString *scheme = nil, *algorithm = nil, *keyId = nil, *digest = nil;
	if (!MADReadConstString(dictionary, @"scheme", basePath, @"MAD-PARAM-VALUES-V1",
							@"unsupported_parameter_fingerprint_scheme", &scheme, error)) return nil;
	if (!MADReadConstString(dictionary, @"algorithm", basePath, @"hmac-sha256",
							@"unsupported_parameter_fingerprint_algorithm", &algorithm, error)) return nil;
	if (!MADReadSHA256(dictionary, @"keyId", basePath, &keyId, error)) return nil;
	if (!MADReadSHA256(dictionary, @"digest", basePath, &digest, error)) return nil;
	return [[MADReceiptV3Fingerprint alloc] initWithScheme:scheme algorithm:algorithm keyId:keyId digest:digest];
}

static MADReceiptV3Source *MADParseSource(id value, NSString *basePath, NSUInteger index, NSError **error) {
	NSString *path = MADIndexPath(basePath, @"sources", index);
	if (!MADIsJSONObject(value)) {
		MADMalformedError(error, @"invalid_field_type", path, @"A source entry must be an object.");
		return nil;
	}
	id dictionary = value;
	if (!MADValidateExactKeys(dictionary, gSourceKeys, nil, path, error)) return nil;
	NSString *driver = nil;
	if (!MADReadString(dictionary, @"driver", path, &driver, error)) return nil;
	if (!MADReceiptV3IsKnownDriverToken(driver)) {
		MADMalformedError(error, @"invalid_field_value", MADMemberPath(path, @"driver"),
			@"A source driver token is not recognized.");
		return nil;
	}
	id identity = nil;
	if (!MADReadDictionary(dictionary, @"identity", path, &identity, error)) return nil;
	NSString *identityPath = MADMemberPath(path, @"identity");
	if (!MADValidateExactKeys(identity, gSourceIdentityKeys, nil, identityPath, error)) return nil;
	NSString *scheme = nil, *algorithm = nil, *keyId = nil, *digest = nil;
	if (!MADReadConstString(identity, @"scheme", identityPath, @"MAD-SOURCE-IDENTITY-V1",
							@"unsupported_source_identity_scheme", &scheme, error)) return nil;
	if (!MADReadConstString(identity, @"algorithm", identityPath, @"hmac-sha256",
							@"unsupported_source_identity_algorithm", &algorithm, error)) return nil;
	if (!MADReadSHA256(identity, @"keyId", identityPath, &keyId, error)) return nil;
	if (!MADReadSHA256(identity, @"digest", identityPath, &digest, error)) return nil;
	return [[MADReceiptV3Source alloc] initWithDriver:driver identityScheme:scheme
									identityAlgorithm:algorithm identityKeyId:keyId identityDigest:digest];
}

static MADReceiptV3Receipt *MADParseSchema(id root, NSError **error) {
	MADInitSchemaKeySets();
	if (!MADValidateExactKeys(root, gRootRequiredKeys, gRootOptionalKeys, @"$", error)) return nil;

	// version
	int64_t version = 0;
	if (!MADReadInteger(root, @"version", @"$", INT64_MIN, INT64_MAX, &version, error)) return nil;
	if (version != 3) {
		MADUnsupportedError(error, @"unsupported_version", @"$.version",
			@"The generation receipt uses an unsupported version.");
		return nil;
	}

	// publication
	id publication = nil;
	if (!MADReadDictionary(root, @"publication", @"$", &publication, error)) return nil;
	if (!MADValidateExactKeys(publication, gPublicationKeys, nil, @"$.publication", error)) return nil;
	NSString *publicationState = nil;
	if (!MADReadString(publication, @"state", @"$.publication", &publicationState, error)) return nil;

	NSString *publicationId = nil, *generation = nil, *queryIdentifier = nil, *publishedAt = nil;
	if (!MADReadUUID(root, @"publicationId", @"$", &publicationId, error)) return nil;
	if (!MADReadUUID(root, @"generation", @"$", &generation, error)) return nil;
	if (!MADReadString(root, @"queryIdentifier", @"$", &queryIdentifier, error)) return nil;
	if (![queryIdentifier isEqualToString:@"0"]) {
		MADMalformedError(error, @"invalid_query_identifier", @"$.queryIdentifier",
			@"The root query identifier must be \"0\".");
		return nil;
	}
	if (!MADReadTimestamp(root, @"publishedAt", @"$", &publishedAt, error)) return nil;

	// execution
	id executionDictionary = nil;
	if (!MADReadDictionary(root, @"execution", @"$", &executionDictionary, error)) return nil;
	if (!MADValidateExactKeys(executionDictionary, gExecutionKeys, nil, @"$.execution", error)) return nil;
	NSString *executionId = nil, *executedAt = nil;
	if (!MADReadUUID(executionDictionary, @"id", @"$.execution", &executionId, error)) return nil;
	if (!MADReadTimestamp(executionDictionary, @"executedAt", @"$.execution", &executedAt, error)) return nil;
	MADReceiptV3Execution *execution = [[MADReceiptV3Execution alloc] mad_init];
	execution.identifier = executionId;
	execution.executedAt = executedAt;

	NSString *documentRevisionSha256 = nil;
	if (!MADReadSHA256(root, @"documentRevisionSha256", @"$", &documentRevisionSha256, error)) return nil;

	// executionDefinition
	id definitionDictionary = nil;
	if (!MADReadDictionary(root, @"executionDefinition", @"$", &definitionDictionary, error)) return nil;
	if (!MADValidateExactKeys(definitionDictionary, gExecutionDefinitionKeys, nil, @"$.executionDefinition", error)) return nil;
	NSString *definitionScheme = nil, *definitionDigest = nil;
	if (!MADReadConstString(definitionDictionary, @"scheme", @"$.executionDefinition",
							@"MAD-EXECUTION-DEFINITION-V1", @"unsupported_execution_definition_scheme",
							&definitionScheme, error)) return nil;
	if (!MADReadSHA256(definitionDictionary, @"digest", @"$.executionDefinition", &definitionDigest, error)) return nil;

	// parameter (optional)
	MADReceiptV3ParameterIdentity *parameter = nil;
	if (MADJSONObjectValue(root, @"parameter") != nil) {
		id parameterDictionary = nil;
		if (!MADReadDictionary(root, @"parameter", @"$", &parameterDictionary, error)) return nil;
		if (!MADValidateExactKeys(parameterDictionary, gParameterKeys, nil, @"$.parameter", error)) return nil;
		NSString *declarationDigest = nil;
		if (!MADReadSHA256(parameterDictionary, @"declarationDigest", @"$.parameter", &declarationDigest, error)) return nil;
		id fingerprintDictionary = nil;
		if (!MADReadDictionary(parameterDictionary, @"valueFingerprint", @"$.parameter", &fingerprintDictionary, error)) return nil;
		MADReceiptV3Fingerprint *fingerprint = MADParseFingerprint(fingerprintDictionary,
			MADMemberPath(@"$.parameter", @"valueFingerprint"), error);
		if (fingerprint == nil) return nil;
		parameter = [[MADReceiptV3ParameterIdentity alloc] mad_init];
		parameter.declarationDigest = declarationDigest;
		parameter.valueFingerprint = fingerprint;
	}

	// executionContext
	id contextDictionary = nil;
	if (!MADReadDictionary(root, @"executionContext", @"$", &contextDictionary, error)) return nil;
	if (!MADValidateExactKeys(contextDictionary, gExecutionContextKeys, nil, @"$.executionContext", error)) return nil;
	NSString *contextScheme = nil, *contextScope = nil, *contextKeyId = nil, *contextBinding = nil;
	if (!MADReadConstString(contextDictionary, @"scheme", @"$.executionContext",
							@"MAD-EXECUTION-CONTEXT-V1", @"unsupported_execution_context_scheme",
							&contextScheme, error)) return nil;
	if (!MADReadConstString(contextDictionary, @"scope", @"$.executionContext",
							@"user-local", @"unsupported_execution_context_scope",
							&contextScope, error)) return nil;
	if (!MADReadSHA256(contextDictionary, @"keyId", @"$.executionContext", &contextKeyId, error)) return nil;
	if (!MADReadSHA256(contextDictionary, @"binding", @"$.executionContext", &contextBinding, error)) return nil;
	MADReceiptV3ExecutionContext *context = [[MADReceiptV3ExecutionContext alloc] mad_init];
	context.scheme = contextScheme;
	context.scope = contextScope;
	context.keyId = contextKeyId;
	context.binding = contextBinding;

	// rowStorage
	id storageDictionary = nil;
	if (!MADReadDictionary(root, @"rowStorage", @"$", &storageDictionary, error)) return nil;
	if (!MADValidateExactKeys(storageDictionary, gRowStorageKeys, nil, @"$.rowStorage", error)) return nil;
	NSString *storageFormat = nil;
	if (!MADReadConstString(storageDictionary, @"format", @"$.rowStorage",
							@"mad-sqlite-result", @"unsupported_row_storage",
							&storageFormat, error)) return nil;
	int64_t storageVersion = 0;
	if (!MADReadInteger(storageDictionary, @"version", @"$.rowStorage", INT64_MIN, INT64_MAX, &storageVersion, error)) return nil;
	if (storageVersion != 1) {
		MADUnsupportedError(error, @"unsupported_row_storage", @"$.rowStorage.version",
			@"The receipt uses an unsupported row storage version.");
		return nil;
	}

	// requiredCapabilities
	NSArray *capabilityValues = nil;
	if (!MADReadArray(root, @"requiredCapabilities", @"$", &capabilityValues, error)) return nil;
	if (capabilityValues.count < 6) {
		MADMalformedError(error, @"missing_baseline_capability", @"$.requiredCapabilities",
			@"The receipt does not declare all baseline capabilities.");
		return nil;
	}
	NSMutableArray<NSString *> *capabilities = [NSMutableArray arrayWithCapacity:capabilityValues.count];
	MADReceiptV3ExactStringIndex *seenCapabilities = [[MADReceiptV3ExactStringIndex alloc] init];
	NSUInteger capabilityIndex = 0;
	for (NSUInteger i = 0; i < capabilityValues.count; i++) {
		NSString *capabilityPath = MADIndexPath(@"$", @"requiredCapabilities", i);
		id capability = capabilityValues[i];
		if (![capability isKindOfClass:[NSString class]] || [(NSString *)capability length] == 0) {
			MADMalformedError(error, @"invalid_field_value", capabilityPath,
				@"A capability token must be a non-empty string.");
			return nil;
		}
		if ([seenCapabilities indexOfKey:(NSString *)capability] != NSNotFound) {
			MADMalformedError(error, @"duplicate_capability", capabilityPath,
				@"A capability token is duplicated.");
			return nil;
		}
		if (!MADReceiptV3IsKnownCapabilityToken((NSString *)capability)) {
			MADUnsupportedError(error, @"unsupported_capability", capabilityPath,
				@"The receipt requires an unsupported capability.");
			return nil;
		}
		[seenCapabilities insertKey:(NSString *)capability value:capabilityIndex++];
		[capabilities addObject:[(NSString *)capability copy]];
	}
	for (NSString *baseline in MADReceiptV3BaselineCapabilities()) {
		if ([seenCapabilities indexOfKey:baseline] == NSNotFound) {
			MADMalformedError(error, @"missing_baseline_capability", @"$.requiredCapabilities",
				@"The receipt does not declare all baseline capabilities.");
			return nil;
		}
	}

	// integrityAlgorithm
	NSString *integrityAlgorithm = nil;
	if (!MADReadConstString(root, @"integrityAlgorithm", @"$", @"sha-256",
							@"unsupported_integrity_algorithm", &integrityAlgorithm, error)) return nil;

	NSString *metadataSha256 = nil;
	if (!MADReadSHA256(root, @"metadataSha256", @"$", &metadataSha256, error)) return nil;

	// sources
	NSArray *sourceValues = nil;
	if (!MADReadArray(root, @"sources", @"$", &sourceValues, error)) return nil;
	NSMutableArray<MADReceiptV3Source *> *sources = [NSMutableArray arrayWithCapacity:sourceValues.count];
	for (NSUInteger i = 0; i < sourceValues.count; i++) {
		MADReceiptV3Source *source = MADParseSource(sourceValues[i], @"$", i, error);
		if (source == nil) return nil;
		[sources addObject:source];
	}

	// nodes
	id nodeValues = nil;
	if (!MADReadDictionary(root, @"nodes", @"$", &nodeValues, error)) return nil;
	for (NSString *key in MADJSONObjectKeys(nodeValues)) {
		if (!MADReceiptV3IsCanonicalPositiveDecimal(key)) {
			MADMalformedError(error, @"invalid_field_name", @"$.nodes",
				@"A node key must be a canonical positive decimal.");
			return nil;
		}
	}
	NSArray<NSString *> *sortedNodeKeys = [MADJSONObjectKeys(nodeValues) sortedArrayUsingComparator:^NSComparisonResult(id a, id b) {
		return MADReceiptV3CompareCanonicalDecimalStrings((NSString *)a, (NSString *)b);
	}];
	NSMutableDictionary<NSString *, MADReceiptV3ResultEntry *> *nodeEntries =
		[NSMutableDictionary dictionaryWithCapacity:sortedNodeKeys.count];
	for (NSString *key in sortedNodeKeys) {
		NSString *nodePath = MADSafeDynamicNodePath(key);
		id nodeValue = MADJSONObjectValue(nodeValues, key);
		if (!MADIsJSONObject(nodeValue)) {
			MADMalformedError(error, @"invalid_field_type", nodePath,
				@"A node entry must be an object.");
			return nil;
		}
		MADReceiptV3ResultEntry *entry = MADParseEntry(nodeValue, nodePath, NO, YES, error);
		if (entry == nil) return nil;
		nodeEntries[key] = entry;
	}

	// root entry fields (validated with the flat root paths)
	MADReceiptV3ResultEntry *rootEntry = MADParseEntry(root, @"$", YES, NO, error);
	if (rootEntry == nil) return nil;

	MADReceiptV3Receipt *receipt = [[MADReceiptV3Receipt alloc] mad_init];
	receipt.version = 3;
	receipt.publicationState = publicationState;
	receipt.publicationId = publicationId;
	receipt.generation = generation;
	receipt.queryIdentifier = queryIdentifier;
	receipt.publishedAt = publishedAt;
	receipt.execution = execution;
	receipt.documentRevisionSha256 = documentRevisionSha256;
	receipt.executionDefinitionScheme = definitionScheme;
	receipt.executionDefinitionDigest = definitionDigest;
	receipt.parameter = parameter;
	receipt.executionContext = context;
	receipt.rowStorageFormat = storageFormat;
	receipt.rowStorageVersion = (NSInteger)storageVersion;
	receipt.requiredCapabilities = [capabilities copy];
	receipt.integrityAlgorithm = integrityAlgorithm;
	receipt.metadataSha256 = metadataSha256;
	receipt.sources = [sources copy];
	receipt.rootEntry = rootEntry;
	receipt.nodeEntries = [nodeEntries copy];
	receipt.nodeQueryIdentifiers = [sortedNodeKeys copy];
	return receipt;
}

#pragma mark - Internal semantic validation (design §5.6 layer 3)

static BOOL MADValidateInternalSemantics(MADReceiptV3Receipt *receipt, NSError **error) {
	// Publication state: a persisted v3 receipt is always committed.
	if (![receipt.publicationState isEqualToString:@"committed"]) {
		return MADIncompleteError(error, @"publication_not_committed", @"$.publication.state",
			@"The publication receipt does not record a committed state.");
	}

	// Capabilities must be sorted in ascending code-point order.
	NSArray<NSString *> *capabilities = receipt.requiredCapabilities;
	for (NSUInteger i = 1; i < capabilities.count; i++) {
		if (MADReceiptV3CompareCodePoints(capabilities[i - 1], capabilities[i]) != NSOrderedAscending) {
			return MADInconsistentError(error, @"capabilities_not_sorted",
				MADIndexPath(@"$", @"requiredCapabilities", i),
				@"The required capability list is not sorted.");
		}
	}

	// Timestamp calendar validity and ordering.
	int64_t publishedEpoch = 0;
	if (!MADReceiptV3ParseUTCTimestamp(receipt.publishedAt, &publishedEpoch)) {
		return MADInconsistentError(error, @"invalid_timestamp", @"$.publishedAt",
			@"The publication timestamp is not a valid UTC calendar date and time.");
	}
	int64_t executedEpoch = 0;
	if (!MADReceiptV3ParseUTCTimestamp(receipt.execution.executedAt, &executedEpoch)) {
		return MADInconsistentError(error, @"invalid_timestamp", @"$.execution.executedAt",
			@"The execution timestamp is not a valid UTC calendar date and time.");
	}
	if (executedEpoch > publishedEpoch) {
		return MADInconsistentError(error, @"executed_after_published", @"$.execution.executedAt",
			@"The execution timestamp is later than the publication timestamp.");
	}
	receipt.publishedAtEpochSeconds = publishedEpoch;
	receipt.execution.executedAtEpochSeconds = executedEpoch;

	// Internal source identity keyId coherence: a source identity must be bound
	// to the receipt's own execution-context key.  A contradiction here is
	// malformed/inconsistent metadata, independent of any current context.
	for (NSUInteger i = 0; i < receipt.sources.count; i++) {
		MADReceiptV3Source *source = receipt.sources[i];
		if (![source.identityKeyId isEqualToString:receipt.executionContext.keyId]) {
			return MADInconsistentError(error, @"source_key_mismatch",
				MADMemberPath(MADIndexPath(@"$", @"sources", i), @"identity.keyId"),
				@"A source identity key does not match the receipt execution context key.");
		}
	}

	// Publication identity is distinct from every generation and execution ID.
	if ([receipt.publicationId isEqualToString:receipt.execution.identifier] ||
		[receipt.publicationId isEqualToString:receipt.rootEntry.generation]) {
		return MADInconsistentError(error, @"publication_id_collision", @"$.publicationId",
			@"The publication identifier collides with another publication identity.");
	}
	for (NSString *key in receipt.nodeQueryIdentifiers) {
		MADReceiptV3ResultEntry *nodeEntry = receipt.nodeEntries[key];
		if (nodeEntry != nil && [receipt.publicationId isEqualToString:nodeEntry.generation]) {
			return MADInconsistentError(error, @"publication_id_collision", @"$.publicationId",
				@"The publication identifier collides with a generation identifier.");
		}
	}

	NSMutableSet<NSString *> *seenGenerations = [NSMutableSet set];
	NSMutableSet<NSString *> *seenFiles = [NSMutableSet set];
	NSMutableArray<MADReceiptV3ResultEntry *> *entries = [NSMutableArray arrayWithObject:receipt.rootEntry];
	for (NSString *key in receipt.nodeQueryIdentifiers) {
		MADReceiptV3ResultEntry *nodeEntry = receipt.nodeEntries[key];
		if (nodeEntry != nil) [entries addObject:nodeEntry];
	}
	NSUInteger nodeIndex = 0;
	for (MADReceiptV3ResultEntry *entry in entries) {
		BOOL isRoot = entry == receipt.rootEntry;
		NSString *entryPath = isRoot ? @"$" :
			MADSafeDynamicNodePath(receipt.nodeQueryIdentifiers[nodeIndex++]);
		if ([seenGenerations containsObject:entry.generation]) {
			return MADInconsistentError(error, @"duplicate_generation",
				MADMemberPath(entryPath, @"generation"),
				@"A generation identifier is used by more than one result entry.");
		}
		[seenGenerations addObject:entry.generation];
		if ([seenFiles containsObject:entry.rowFile]) {
			return MADInconsistentError(error, @"duplicate_file",
				MADMemberPath(entryPath, @"rowFile"),
				@"A result file name is used by more than one result entry.");
		}
		[seenFiles addObject:entry.rowFile];
		if ([seenFiles containsObject:entry.columnMapFile]) {
			return MADInconsistentError(error, @"duplicate_file",
				MADMemberPath(entryPath, @"columnMapFile"),
				@"A column map file name is used by more than one result entry.");
		}
		[seenFiles addObject:entry.columnMapFile];
		if (!isRoot) {
			NSString *key = entry.queryIdentifier;
			MADReceiptV3ResultEntry *nodeByKey = receipt.nodeEntries[key];
			if (nodeByKey != entry) {
				return MADInconsistentError(error, @"node_query_identifier_mismatch",
					MADMemberPath(entryPath, @"queryIdentifier"),
					@"A node entry query identifier does not match its node key.");
			}
		}
		NSString *expectedRow = [MADURLFactory resultRowFileNameWithGeneration:entry.generation];
		if (![entry.rowFile isEqualToString:expectedRow]) {
			return MADInconsistentError(error, @"row_file_mismatch",
				MADMemberPath(entryPath, @"rowFile"),
				@"A row file name does not match its generation.");
		}
		NSString *expectedMap = [MADURLFactory resultColumnMapFileNameWithGeneration:entry.generation];
		if (![entry.columnMapFile isEqualToString:expectedMap]) {
			return MADInconsistentError(error, @"column_map_file_mismatch",
				MADMemberPath(entryPath, @"columnMapFile"),
				@"A column map file name does not match its generation.");
		}
		MADReceiptV3ExactStringIndex *columnKeys = [[MADReceiptV3ExactStringIndex alloc] init];
		for (NSUInteger i = 0; i < entry.columns.count; i++) {
			MADReceiptV3Column *column = entry.columns[i];
			NSString *columnPath = MADIndexPath(entryPath, @"columns", i);
			if ([columnKeys indexOfKey:column.key] != NSNotFound) {
				return MADInconsistentError(error, @"duplicate_column_key",
					MADMemberPath(columnPath, @"key"),
					@"A column key is duplicated within a result entry.");
			}
			[columnKeys insertKey:column.key value:i];
			NSString *expectedEncoding = MADReceiptV3EncodingForDataTypeToken(column.type);
			if (expectedEncoding == nil || ![column.encoding isEqualToString:expectedEncoding]) {
				return MADInconsistentError(error, @"column_encoding_mismatch",
					MADMemberPath(columnPath, @"encoding"),
					@"A column encoding does not match its logical type.");
			}
			if (column.hasScale &&
				![column.type isEqualToString:@"MADDataTypeDecimal"] &&
				![column.type isEqualToString:@"MADDataTypeNumber"]) {
				return MADInconsistentError(error, @"column_scale_unsupported_type",
					MADMemberPath(columnPath, @"scale"),
					@"An authoritative scale is permitted only for Decimal and Number columns.");
			}
		}
	}
	return YES;
}

#pragma mark - Parse orchestration

static MADReceiptV3Receipt *MADParseReceiptInternal(NSData *data, NSError **error) {
	id rootValue = MADReceiptV3ParseJSONData(data, error);
	if (rootValue == nil) return nil;
	if (!MADReceiptV3ValidateCanonicalValueTree(rootValue, error)) return nil;
	if (!MADIsJSONObject(rootValue)) {
		MADMalformedError(error, @"invalid_root_value", @"$",
			@"The generation receipt root must be a JSON object.");
		return nil;
	}
	id root = rootValue;
	if (!MADCheckEnvelopeUnsupported(root, error)) return nil;
	MADReceiptV3Receipt *receipt = MADParseSchema(root, error);
	if (receipt == nil) return nil;

	// A persisted receipt must be committed; check before digest semantics.
	if (![receipt.publicationState isEqualToString:@"committed"]) {
		MADIncompleteError(error, @"publication_not_committed", @"$.publication.state",
			@"The publication receipt does not record a committed state.");
		return nil;
	}

	// Canonical metadata payload, file bytes and metadataSha256.
	NSError *canonicalError = nil;
	NSData *payload = MADReceiptV3CanonicalJSONDataForValue(root, @"metadataSha256", &canonicalError);
	if (payload == nil) {
		if (error) *error = canonicalError;
		return nil;
	}
	NSData *full = MADReceiptV3CanonicalJSONDataForValue(root, nil, &canonicalError);
	if (full == nil) {
		if (error) *error = canonicalError;
		return nil;
	}
	NSMutableData *fileData = [full mutableCopy];
	uint8_t newline = '\n';
	[fileData appendBytes:&newline length:1];
	NSString *computed = MADReceiptV3MetadataSHA256ForCanonicalPayloadData(payload);
	if (![computed isEqualToString:receipt.metadataSha256]) {
		if (error) {
			*error = MADReceiptV3MakeError(MADReceiptV3ErrorMetadataDigestMismatch,
				MADReceiptV3FailureCategoryInconsistentMetadata, @"metadata_digest_mismatch", @"$.metadataSha256",
				@"The receipt metadata digest does not match its canonical metadata payload.");
		}
		return nil;
	}
	receipt.canonicalMetadataPayloadData = payload;
	receipt.canonicalReceiptFileData = [fileData copy];

	if (!MADValidateInternalSemantics(receipt, error)) return nil;
	return receipt;
}

MADReceiptV3Receipt * _Nullable MADReceiptV3ParseReceipt(NSData *data, NSError **error) {
	if (data == nil) {
		[NSException raise:NSInvalidArgumentException format:@"Receipt v3 data must not be nil."];
	}
	if (error) *error = nil;
	return MADParseReceiptInternal(data, error);
}

#pragma mark - Contextual validation (design §5.6 layer 4)

static BOOL MADSpecialValidationFail(MADReceiptV3ValidationResult *result,
									 MADReceiptV3CheckedFacts checkedFacts,
									 MADReceiptV3FailureCategory category,
									 NSString *reason,
									 NSString *path,
									 NSError **error) {
	result.receipt = nil;
	result.failureCategory = category;
	result.failureCategoryToken = MADReceiptV3FailureCategoryToken(category);
	result.reasonToken = reason;
	result.verificationState = MADStateForFailureCategory(category);
	result.verificationStateToken = MADReceiptV3VerificationStateToken(result.verificationState);
	result.metadataValidated = NO;
	result.checkedFacts = checkedFacts;
	if (error) {
		MADReceiptV3ErrorCode code = MADReceiptV3ErrorMalformedReceipt;
		NSString *message = @"The receipt metadata is invalid.";
		if (category == MADReceiptV3FailureCategoryInconsistentMetadata) {
			code = MADReceiptV3ErrorInconsistentMetadata;
			message = @"The receipt metadata is inconsistent.";
		} else if (category == MADReceiptV3FailureCategoryIncompletePublication) {
			code = MADReceiptV3ErrorIncompletePublication;
			message = @"The publication is incomplete.";
		} else if (category == MADReceiptV3FailureCategoryContextIncompatible) {
			code = MADReceiptV3ErrorContextIncompatible;
			message = @"The receipt execution context is incompatible with the current context.";
		} else if (category == MADReceiptV3FailureCategoryDefinitionIncompatible) {
			code = MADReceiptV3ErrorDefinitionIncompatible;
			message = @"The receipt execution definition is incompatible with the current document.";
		}
		*error = MADReceiptV3MakeError(code, category, reason, path, message);
	}
	return NO;
}

static BOOL MADEvidenceUnavailable(MADReceiptV3ValidationResult *result,
								   MADReceiptV3CheckedFacts checkedFacts,
								   NSString *reason,
								   NSString *path,
								   BOOL parameterValue,
								   NSError **error) {
	result.receipt = nil;
	result.failureCategory = MADReceiptV3FailureCategoryNone;
	result.failureCategoryToken = nil;
	result.reasonToken = reason;
	result.verificationState = MADReceiptV3VerificationStateVerificationEvidenceUnavailable;
	result.verificationStateToken = MADReceiptV3VerificationStateToken(result.verificationState);
	result.metadataValidated = NO;
	result.checkedFacts = checkedFacts;
	(void)parameterValue;
	NSString *message = @"Required verification evidence was not supplied; the receipt cannot be marked metadata-validated.";
	if (error) {
		*error = MADReceiptV3MakeError(MADReceiptV3ErrorVerificationEvidenceUnavailable,
			MADReceiptV3FailureCategoryNone, reason, path, message);
	}
	return NO;
}

static NSArray<MADReceiptV3ResultEntry *> *MADOrderedValidationEntries(MADReceiptV3Receipt *receipt) {
	NSMutableArray<MADReceiptV3ResultEntry *> *entries = [NSMutableArray arrayWithObject:receipt.rootEntry];
	for (NSString *key in receipt.nodeQueryIdentifiers) {
		MADReceiptV3ResultEntry *entry = receipt.nodeEntries[key];
		if (entry != nil) [entries addObject:entry];
	}
	return [entries copy];
}

static BOOL MADValidateMarker(MADReceiptV3MapMarker *marker,
							  NSString *expectedPublicationId,
							  NSString *expectedGeneration,
							  NSString *expectedQueryIdentifier,
							  NSString *entryPath,
							  NSError **error) {
	if (![marker.schema isEqualToString:MADReceiptV3MapMarkerSchemaName]) {
		return MADInconsistentError(error, @"map_marker_schema_mismatch",
			MADMemberPath(entryPath, @"columnMap.madPublication.schema"),
			@"The retained map marker schema is not recognized.");
	}
	if (![marker.publicationId isEqualToString:expectedPublicationId]) {
		return MADInconsistentError(error, @"map_marker_publication_id_mismatch",
			MADMemberPath(entryPath, @"columnMap.madPublication.publicationId"),
			@"A retained map marker names a different publication.");
	}
	if (![marker.entryGeneration isEqualToString:expectedGeneration]) {
		return MADInconsistentError(error, @"map_marker_entry_generation_mismatch",
			MADMemberPath(entryPath, @"columnMap.madPublication.entryGeneration"),
			@"A retained map marker names a different generation.");
	}
	if (![marker.queryIdentifier isEqualToString:expectedQueryIdentifier]) {
		return MADInconsistentError(error, @"map_marker_query_identifier_mismatch",
			MADMemberPath(entryPath, @"columnMap.madPublication.queryIdentifier"),
			@"A retained map marker names a different query identifier.");
	}
	if (marker.receiptVersion != 3) {
		return MADInconsistentError(error, @"map_marker_receipt_version_mismatch",
			MADMemberPath(entryPath, @"columnMap.madPublication.receiptVersion"),
			@"A retained map marker names a different receipt version.");
	}
	return YES;
}

BOOL MADReceiptV3ValidateReceipt(NSData *data,
								 MADReceiptV3Expectations *expectations,
								 MADReceiptV3ValidationResult **resultOut,
								 NSError **error) {
	if (data == nil) {
		[NSException raise:NSInvalidArgumentException format:@"Receipt v3 data must not be nil."];
	}
	if (expectations == nil) {
		[NSException raise:NSInvalidArgumentException format:@"Receipt v3 expectations must not be nil."];
	}
	if (error) *error = nil;
	MADReceiptV3ValidationResult *result = [[MADReceiptV3ValidationResult alloc] mad_init];
	result.failureCategory = MADReceiptV3FailureCategoryNone;
	result.verificationState = MADReceiptV3VerificationStateDiscovered;
	result.verificationStateToken = MADReceiptV3VerificationStateToken(result.verificationState);
	result.metadataValidated = NO;
	result.warnings = @[];
	result.checkedFacts = MADReceiptV3CheckedFactsNone;

	NSError *localError = nil;
	MADReceiptV3Receipt *receipt = MADParseReceiptInternal(data, &localError);
	if (receipt == nil) {
		MADReceiptV3FailureCategory category = MADCategoryForParseErrorCode(localError ? localError.code : MADReceiptV3ErrorMalformedReceipt);
		NSString *reason = localError.userInfo[MADReceiptV3ReasonErrorKey] ?: @"invalid_receipt";
		result.receipt = nil;
		result.failureCategory = category;
		result.failureCategoryToken = MADReceiptV3FailureCategoryToken(category);
		result.reasonToken = reason;
		result.verificationState = MADStateForFailureCategory(category);
		result.verificationStateToken = MADReceiptV3VerificationStateToken(result.verificationState);
		result.metadataValidated = NO;
		result.checkedFacts = MADReceiptV3CheckedFactsNone;
		if (resultOut != NULL) *resultOut = result;
		if (error) *error = localError ?: MADReceiptV3MakeError(MADReceiptV3ErrorMalformedReceipt,
			MADReceiptV3FailureCategoryMalformedReceipt, reason, nil, @"The receipt metadata is invalid.");
		return NO;
	}

	MADReceiptV3CheckedFacts checked = MADReceiptV3CheckedFactsMetadataIntegrity;
#define MAD_FAIL(category, reasonValue, pathValue) \
	do { \
		result.receipt = nil; \
		result.failureCategory = (category); \
		result.failureCategoryToken = MADReceiptV3FailureCategoryToken(category); \
		result.reasonToken = (reasonValue); \
		result.verificationState = MADStateForFailureCategory(category); \
		result.verificationStateToken = MADReceiptV3VerificationStateToken(result.verificationState); \
		result.metadataValidated = NO; \
		result.checkedFacts = checked; \
		result.warnings = @[]; \
		if (resultOut != NULL) *resultOut = result; \
		return MADSpecialValidationFail(result, checked, (category), (reasonValue), (pathValue), error); \
	} while (0)

	// Evidence completeness: missing current facts are never fabricated.
	if (expectations.executionDefinitionDigest == nil) {
		if (resultOut != NULL) *resultOut = result;
		return MADEvidenceUnavailable(result, checked, @"execution_definition_evidence_unavailable",
			@"$.executionDefinition", NO, error);
	}
	if (expectations.executionContextBinding == nil) {
		if (resultOut != NULL) *resultOut = result;
		return MADEvidenceUnavailable(result, checked, @"execution_context_binding_evidence_unavailable",
			@"$.executionContext.binding", NO, error);
	}
	if (expectations.expectedSources == nil) {
		if (resultOut != NULL) *resultOut = result;
		return MADEvidenceUnavailable(result, checked, @"sources_evidence_unavailable",
			@"$.sources", NO, error);
	}
	if (expectations.requiredNodeIdentifiers == nil) {
		if (resultOut != NULL) *resultOut = result;
		return MADEvidenceUnavailable(result, checked, @"node_plan_evidence_unavailable",
			@"$.nodes", NO, error);
	}
	if (expectations.parameterDeclared == nil) {
		if (resultOut != NULL) *resultOut = result;
		return MADEvidenceUnavailable(result, checked, @"parameter_evidence_unavailable",
			@"$.parameter", NO, error);
	}
	if (expectations.parameterDeclared.boolValue &&
		(expectations.parameterDeclarationDigest == nil || expectations.parameterValueFingerprint == nil)) {
		if (resultOut != NULL) *resultOut = result;
		return MADEvidenceUnavailable(result, checked, @"parameter_binding_evidence_unavailable",
			@"$.parameter", YES, error);
	}
	NSArray<MADReceiptV3ResultEntry *> *entries = MADOrderedValidationEntries(receipt);

	// Parameter presence and binding.
	if (expectations.parameterDeclared.boolValue) {
		if (receipt.parameter == nil) {
			MAD_FAIL(MADReceiptV3FailureCategoryInconsistentMetadata, @"parameter_missing", @"$.parameter");
		}
		NSString *expectedDeclaration = expectations.parameterDeclarationDigest ?: @"";
		if (![receipt.parameter.declarationDigest isEqualToString:expectedDeclaration]) {
			MAD_FAIL(MADReceiptV3FailureCategoryInconsistentMetadata, @"parameter_mismatch", @"$.parameter.declarationDigest");
		}
		MADReceiptV3Fingerprint *actual = receipt.parameter.valueFingerprint;
		MADReceiptV3Fingerprint *expected = expectations.parameterValueFingerprint;
		if (![actual.scheme isEqualToString:expected.scheme] ||
			![actual.algorithm isEqualToString:expected.algorithm] ||
			![actual.keyId isEqualToString:expected.keyId] ||
			![actual.digest isEqualToString:expected.digest]) {
			MAD_FAIL(MADReceiptV3FailureCategoryInconsistentMetadata, @"parameter_mismatch", @"$.parameter.valueFingerprint");
		}
	} else if (receipt.parameter != nil) {
		MAD_FAIL(MADReceiptV3FailureCategoryInconsistentMetadata, @"unexpected_parameter", @"$.parameter");
	}
	checked |= MADReceiptV3CheckedFactsParameterBinding;

	// Execution definition compatibility.
	NSString *expectedDefinition = expectations.executionDefinitionDigest ?: @"";
	if (![receipt.executionDefinitionDigest isEqualToString:expectedDefinition]) {
		MAD_FAIL(MADReceiptV3FailureCategoryDefinitionIncompatible, @"execution_definition_mismatch",
			@"$.executionDefinition.digest");
	}
	checked |= MADReceiptV3CheckedFactsExecutionDefinition;

	// Execution context compatibility (coherent receipt vs current context).
	if (expectations.executionContextKeyId != nil) {
		NSString *expectedKeyId = expectations.executionContextKeyId ?: @"";
		if (![receipt.executionContext.keyId isEqualToString:expectedKeyId]) {
			MAD_FAIL(MADReceiptV3FailureCategoryContextIncompatible, @"context_key_mismatch",
				@"$.executionContext.keyId");
		}
		checked |= MADReceiptV3CheckedFactsExecutionContextKeyId;
	}
	NSString *expectedBinding = expectations.executionContextBinding ?: @"";
	if (![receipt.executionContext.binding isEqualToString:expectedBinding]) {
		MAD_FAIL(MADReceiptV3FailureCategoryContextIncompatible, @"context_binding_mismatch",
			@"$.executionContext.binding");
	}
	checked |= MADReceiptV3CheckedFactsExecutionContextBinding;

	// Declared sources and opaque identities.
	if (receipt.sources.count != expectations.expectedSources.count) {
		MAD_FAIL(MADReceiptV3FailureCategoryInconsistentMetadata, @"source_count_mismatch", @"$.sources");
	}
	for (NSUInteger i = 0; i < receipt.sources.count; i++) {
		MADReceiptV3Source *actual = receipt.sources[i];
		MADReceiptV3Source *expected = expectations.expectedSources[i];
		NSString *sourcePath = MADIndexPath(@"$", @"sources", i);
		if (![actual.driver isEqualToString:expected.driver]) {
			MAD_FAIL(MADReceiptV3FailureCategoryInconsistentMetadata, @"source_driver_mismatch",
				MADMemberPath(sourcePath, @"driver"));
		}
		if (![actual.identityScheme isEqualToString:expected.identityScheme] ||
			![actual.identityAlgorithm isEqualToString:expected.identityAlgorithm] ||
			![actual.identityKeyId isEqualToString:expected.identityKeyId] ||
			![actual.identityDigest isEqualToString:expected.identityDigest]) {
			MAD_FAIL(MADReceiptV3FailureCategoryInconsistentMetadata, @"source_identity_mismatch",
				MADMemberPath(sourcePath, @"identity"));
		}
	}
	checked |= MADReceiptV3CheckedFactsSources;

	// Node plan completeness against the supplied execution plan.
	NSArray<NSString *> *requiredNodeIdentifiers = expectations.requiredNodeIdentifiers ?: @[];
	NSSet<NSString *> *requiredNodes = [NSSet setWithArray:requiredNodeIdentifiers];
	NSSet<NSString *> *presentNodes = [NSSet setWithArray:receipt.nodeQueryIdentifiers];
	for (NSString *requiredIdentifier in requiredNodeIdentifiers) {
		if (![presentNodes containsObject:requiredIdentifier]) {
			MAD_FAIL(MADReceiptV3FailureCategoryIncompletePublication, @"missing_required_nodes",
				(MADSafeDynamicNodePath(requiredIdentifier)));
		}
	}
	for (NSString *presentIdentifier in receipt.nodeQueryIdentifiers) {
		if (![requiredNodes containsObject:presentIdentifier]) {
			MAD_FAIL(MADReceiptV3FailureCategoryInconsistentMetadata, @"unexpected_nodes",
				(MADSafeDynamicNodePath(presentIdentifier)));
		}
	}
	checked |= MADReceiptV3CheckedFactsNodePlan;

	// Retained-map marker and observed map digest/length associations.
	if (expectations.mapObservations == nil) {
		if (resultOut != NULL) *resultOut = result;
		return MADEvidenceUnavailable(result, checked, @"map_observations_evidence_unavailable",
			@"$", NO, error);
	}
	for (NSUInteger i = 0; i < entries.count; i++) {
		MADReceiptV3ResultEntry *entry = entries[i];
		NSString *path = i == 0 ? @"$" : MADSafeDynamicNodePath(entry.queryIdentifier);
		if (expectations.mapObservations[entry.generation] == nil) {
			if (resultOut != NULL) *resultOut = result;
			return MADEvidenceUnavailable(result, checked, @"map_observation_missing", path, NO, error);
		}
	}
	// Retained-map marker associations must all pass before the collection fact
	// is established.
	for (NSUInteger i = 0; i < entries.count; i++) {
		MADReceiptV3ResultEntry *entry = entries[i];
		NSString *entryPath = i == 0 ? @"$" : MADSafeDynamicNodePath(entry.queryIdentifier);
		MADReceiptV3MapObservation *observation = expectations.mapObservations[entry.generation];
		if (observation.markerState == MADReceiptV3MapMarkerStateAbsent) {
			MAD_FAIL(MADReceiptV3FailureCategoryInconsistentMetadata, @"map_marker_missing",
				MADMemberPath(entryPath, @"columnMap.madPublication"));
		}
		if (observation.markerState == MADReceiptV3MapMarkerStateMalformed) {
			MAD_FAIL(MADReceiptV3FailureCategoryInconsistentMetadata, @"map_marker_malformed",
				MADMemberPath(entryPath, @"columnMap.madPublication"));
		}
		NSError *markerError = nil;
		if (!MADValidateMarker(observation.marker, receipt.publicationId, entry.generation,
							   entry.queryIdentifier, entryPath, &markerError)) {
			MAD_FAIL(MADReceiptV3FailureCategoryInconsistentMetadata,
				markerError.userInfo[MADReceiptV3ReasonErrorKey] ?: @"map_marker_mismatch",
				markerError.userInfo[MADReceiptV3FieldPathErrorKey] ?: entryPath);
		}
	}
	checked |= MADReceiptV3CheckedFactsMapAssociations;

	// Observed map content identity requires every entry to supply both values
	// and all comparisons to match; partial evidence leaves the fact clear.
	BOOL allMapContentObserved = YES;
	for (NSUInteger i = 0; i < entries.count; i++) {
		MADReceiptV3ResultEntry *entry = entries[i];
		NSString *entryPath = i == 0 ? @"$" : MADSafeDynamicNodePath(entry.queryIdentifier);
		MADReceiptV3MapObservation *observation = expectations.mapObservations[entry.generation];
		if (observation.observedColumnMapSha256 != nil) {
			if (![observation.observedColumnMapSha256 isEqualToString:entry.integrity.columnMapSha256]) {
				MAD_FAIL(MADReceiptV3FailureCategoryInconsistentMetadata, @"map_content_identity_mismatch",
					MADMemberPath(entryPath, @"integrity.columnMapSha256"));
			}
		} else {
			allMapContentObserved = NO;
		}
		if (observation.observedColumnMapBytes != nil) {
			NSUInteger observed = observation.observedColumnMapBytes.unsignedLongLongValue;
			if ((uint64_t)observed != entry.integrity.columnMapBytes) {
				MAD_FAIL(MADReceiptV3FailureCategoryInconsistentMetadata, @"map_content_identity_mismatch",
					MADMemberPath(entryPath, @"integrity.columnMapBytes"));
			}
		} else {
			allMapContentObserved = NO;
		}
	}
	if (allMapContentObserved) checked |= MADReceiptV3CheckedFactsMapContentIdentity;

	NSMutableArray<NSString *> *warnings = [NSMutableArray array];
	MADReceiptV3MapMarker *auxiliary = expectations.auxiliaryStableMapMarker;
	if (auxiliary != nil) {
		if ([auxiliary.publicationId isEqualToString:receipt.publicationId]) {
			NSError *markerError = nil;
			if (!MADValidateMarker(auxiliary, receipt.publicationId, receipt.rootEntry.generation,
								   receipt.rootEntry.queryIdentifier, @"$", &markerError)) {
				MAD_FAIL(MADReceiptV3FailureCategoryInconsistentMetadata,
					@"auxiliary_stable_map_marker_mismatch",
					markerError.userInfo[MADReceiptV3FieldPathErrorKey] ?: @"madPublication");
			}
		} else {
			[warnings addObject:@"stale_auxiliary_stable_map"];
		}
		checked |= MADReceiptV3CheckedFactsAuxiliaryStableMap;
	}
	if (expectations.currentDocumentRevisionSha256 != nil) {
		if (![expectations.currentDocumentRevisionSha256 isEqualToString:receipt.documentRevisionSha256]) {
			[warnings addObject:@"presentation_only_revision_difference"];
		}
		checked |= MADReceiptV3CheckedFactsDocumentRevision;
	}

#undef MAD_FAIL

	result.receipt = receipt;
	result.failureCategory = MADReceiptV3FailureCategoryNone;
	result.failureCategoryToken = nil;
	result.reasonToken = nil;
	result.verificationState = MADReceiptV3VerificationStateMetadataValidated;
	result.verificationStateToken = MADReceiptV3VerificationStateToken(result.verificationState);
	result.metadataValidated = YES;
	result.warnings = [warnings copy];
	result.checkedFacts = checked;
	if (resultOut != NULL) *resultOut = result;
	return YES;
}
