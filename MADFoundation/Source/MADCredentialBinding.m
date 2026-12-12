//
//  MADCredentialBinding.m
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import <MADFoundation/MADCredentialBinding.h>

#import <Foundation/NSArray.h>
#import <Foundation/NSCharacterSet.h>
#import <Foundation/NSException.h>
#import <Foundation/NSSet.h>
#import <Foundation/NSValue.h>

#include <math.h>

NSString * const MADCredentialBindingErrorDomain = @"com.everydayapps.mad.credential.binding";

NSString * const MADCredentialBindingFieldErrorKey	= @"MADCredentialBindingField";
NSString * const MADCredentialBindingKeyErrorKey	= @"MADCredentialBindingKey";

NSString *MADCredentialBindingKindString(MADCredentialBindingKind kind) {
	return kind == MADCredentialBindingKindDocument ? @"document" : @"sources";
}

BOOL MADCredentialBindingKindFromString(NSString *value, MADCredentialBindingKind *kind) {
	if ([value isEqualToString:@"sources"]) {
		if (kind) *kind = MADCredentialBindingKindSources;
		return YES;
	}
	if ([value isEqualToString:@"document"]) {
		if (kind) *kind = MADCredentialBindingKindDocument;
		return YES;
	}
	return NO;
}

static NSError *MADBindingError(MADCredentialBindingErrorCode code, NSString *field, NSString *message) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = message;
	if (field.length > 0) {
		userInfo[MADCredentialBindingFieldErrorKey] = field;
	}
	return [NSError errorWithDomain:MADCredentialBindingErrorDomain code:code userInfo:userInfo];
}

static NSError *MADBindingFieldError(MADCredentialBindingErrorCode code, NSString *field, NSString *value) {
	return MADBindingError(code, field,
						   [NSString stringWithFormat:@"The credential binding field \"%@\" is not valid: %@.",
							field, value.length > 0 ? value : @"(empty)"]);
}

static BOOL MADBindingProfileIdentifierIsValid(NSString *value) {
	if (value.length == 0 || value.length > 128) {
		return NO;
	}
	unichar first = [value characterAtIndex:0];
	BOOL firstOkay = (first >= 'A' && first <= 'Z')
				  || (first >= 'a' && first <= 'z')
				  || (first >= '0' && first <= '9');
	if (!firstOkay) {
		return NO;
	}
	for (NSUInteger i = 1; i < value.length; i++) {
		unichar character = [value characterAtIndex:i];
		BOOL okay = (character >= 'A' && character <= 'Z')
				 || (character >= 'a' && character <= 'z')
				 || (character >= '0' && character <= '9')
				 || character == '_' || character == '-';
		if (!okay) {
			return NO;
		}
	}
	return YES;
}

static BOOL MADDefinitionDigestIsValid(NSString *value) {
	if (value.length != 64) {
		return NO;
	}
	for (NSUInteger i = 0; i < value.length; i++) {
		unichar character = [value characterAtIndex:i];
		if ((character >= '0' && character <= '9')
			|| (character >= 'a' && character <= 'f')) {
			continue;
		}
		return NO;
	}
	return YES;
}

static BOOL MADSourcesKeyIsValid(NSString *key) {
	if (key.length == 0 || key.length > 256) {
		return NO;
	}
	for (NSUInteger i = 0; i < key.length; i++) {
		unichar character = [key characterAtIndex:i];
		if (character < 0x20 || character == 0x7f) {
			return NO;
		}
	}
	return YES;
}

static BOOL MADDocumentKeyIsValid(NSNumber *key) {
	double value = key.doubleValue;
	return value >= 1.0 && value == floor(value) && value <= 9007199254740991.0;
}

static NSString *MADSourceKeyDescription(id sourceKey) {
	return [sourceKey isKindOfClass:[NSString class]] ? sourceKey : [sourceKey description];
}

@interface MADCredentialBinding ()
- (instancetype)initWithKind:(MADCredentialBindingKind)kind
			   canonicalPath:(NSString *)canonicalPath
				   sourceKey:(id)sourceKey
			expectedEndpoint:(MADEndpointDescriptor *)expectedEndpoint
				   profileId:(NSString *)profileId
			definitionSha256:(NSString *)definitionSha256;
@end

@implementation MADCredentialBinding

+ (MADCredentialBinding *)bindingWithKind:(MADCredentialBindingKind)kind
							canonicalPath:(NSString *)canonicalPath
								sourceKey:(id)sourceKey
						 expectedEndpoint:(MADEndpointDescriptor *)expectedEndpoint
								profileId:(NSString *)profileId
						 definitionSha256:(NSString *)definitionSha256
									error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (canonicalPath == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialBinding bindingWithKind:...] received a nil canonicalPath."];
	}
	if (sourceKey == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialBinding bindingWithKind:...] received a nil sourceKey."];
	}
	if (expectedEndpoint == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialBinding bindingWithKind:...] received a nil expectedEndpoint."];
	}
	if (profileId == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialBinding bindingWithKind:...] received a nil profileId."];
	}

	NSString *path = [self canonicalPathForPath:canonicalPath error:error];
	if (path == nil) {
		return nil;
	}
	if (!MADBindingProfileIdentifierIsValid(profileId)) {
		if (error) {
			*error = MADBindingFieldError(MADCredentialBindingErrorInvalidProfileIdentifier,
										  @"profileId", profileId);
		}
		return nil;
	}
	switch (kind) {
		case MADCredentialBindingKindSources:
			if (![sourceKey isKindOfClass:[NSString class]] || !MADSourcesKeyIsValid(sourceKey)) {
				if (error) {
					*error = MADBindingFieldError(MADCredentialBindingErrorInvalidSourceKey,
												  @"sourceKey", [sourceKey description]);
				}
				return nil;
			}
			break;
		case MADCredentialBindingKindDocument:
			if (![sourceKey isKindOfClass:[NSNumber class]] || !MADDocumentKeyIsValid(sourceKey)) {
				if (error) {
					*error = MADBindingFieldError(MADCredentialBindingErrorInvalidSourceKey,
												  @"sourceKey", [sourceKey description]);
				}
				return nil;
			}
			break;
		default:
			if (error) {
				*error = MADBindingFieldError(MADCredentialBindingErrorInvalidKind, @"kind",
											  [NSString stringWithFormat:@"%ld", (long)kind]);
			}
			return nil;
	}
	NSString *digest = nil;
	if (definitionSha256 != nil) {
		digest = definitionSha256.lowercaseString;
		if (!MADDefinitionDigestIsValid(digest)) {
			if (error) {
				*error = MADBindingFieldError(MADCredentialBindingErrorInvalidDefinitionDigest,
											  @"definitionSha256", definitionSha256);
			}
			return nil;
		}
	}

	return [[MADCredentialBinding alloc] initWithKind:kind
										canonicalPath:path
											sourceKey:sourceKey
									 expectedEndpoint:expectedEndpoint
											profileId:profileId
									 definitionSha256:digest];
}

- (instancetype)initWithKind:(MADCredentialBindingKind)kind
			   canonicalPath:(NSString *)canonicalPath
				   sourceKey:(id)sourceKey
			expectedEndpoint:(MADEndpointDescriptor *)expectedEndpoint
				   profileId:(NSString *)profileId
			definitionSha256:(NSString *)definitionSha256 {
	if (self = [super init]) {
		_kind = kind;
		_canonicalPath = [canonicalPath copy];
		_sourceKey = [sourceKey copy];
		_expectedEndpoint = expectedEndpoint;
		_profileId = [profileId copy];
		_definitionSha256 = [definitionSha256 copy];
	}
	return self;
}

- (id)copyWithZone:(NSZone *)zone {
	return self;
}

- (NSString *)bindingKey {
	return [[self class] bindingKeyForKind:self.kind
							 canonicalPath:self.canonicalPath
								 sourceKey:self.sourceKey];
}

+ (NSString *)bindingKeyForKind:(MADCredentialBindingKind)kind
				  canonicalPath:(NSString *)canonicalPath
					  sourceKey:(id)sourceKey {
	if (canonicalPath == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialBinding bindingKeyForKind:...] received a nil canonicalPath."];
	}
	if (sourceKey == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialBinding bindingKeyForKind:...] received a nil sourceKey."];
	}
	return [NSString stringWithFormat:@"%@\x1f%@\x1f%@",
			MADCredentialBindingKindString(kind), canonicalPath,
			MADSourceKeyDescription(sourceKey)];
}

+ (NSString *)canonicalPathForPath:(NSString *)path error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (path == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialBinding canonicalPathForPath:error:] received nil."];
	}
	NSString *trimmed = [path stringByTrimmingCharactersInSet:
						 [NSCharacterSet whitespaceAndNewlineCharacterSet]];
	if (trimmed.length == 0 || trimmed.length > 4096) {
		if (error) {
			*error = MADBindingFieldError(MADCredentialBindingErrorInvalidPath, @"path", path);
		}
		return nil;
	}
	for (NSUInteger i = 0; i < trimmed.length; i++) {
		unichar character = [trimmed characterAtIndex:i];
		if (character < 0x20 || character == 0x7f) {
			if (error) {
				*error = MADBindingFieldError(MADCredentialBindingErrorInvalidPath, @"path", path);
			}
			return nil;
		}
	}
#if defined(_WIN32)
	trimmed = [trimmed stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
#endif
	if ([trimmed hasSuffix:@"/"]) {
		// A trailing separator names a directory, not a bindable file.
		if (error) {
			*error = MADBindingFieldError(MADCredentialBindingErrorInvalidPath, @"path", path);
		}
		return nil;
	}

	// Keep a Windows drive or UNC prefix intact; collapse every other run of
	// separators.  The remainder after the prefix is split into components.
	NSString *prefix = @"/";
	NSString *remainder = nil;
#if defined(_WIN32)
	if (trimmed.length >= 3) {
		unichar first = [trimmed characterAtIndex:0];
		BOOL drive = ((first >= 'A' && first <= 'Z') || (first >= 'a' && first <= 'z'))
				  && [trimmed characterAtIndex:1] == ':'
				  && [trimmed characterAtIndex:2] == '/';
		if (drive) {
			prefix = [trimmed substringToIndex:3];
			remainder = [trimmed substringFromIndex:3];
		}
	}
	if (remainder == nil && [trimmed hasPrefix:@"//"]) {
		prefix = @"//";
		remainder = [trimmed substringFromIndex:2];
	}
#endif
	if (remainder == nil) {
		if (![trimmed hasPrefix:@"/"]) {
			if (error) {
				*error = MADBindingFieldError(MADCredentialBindingErrorInvalidPath, @"path", path);
			}
			return nil;
		}
		remainder = [trimmed substringFromIndex:1];
	}

	NSMutableArray<NSString *> *components = [NSMutableArray array];
	for (NSString *component in [remainder componentsSeparatedByString:@"/"]) {
		if (component.length == 0 || [component isEqualToString:@"."]) {
			continue;
		}
		if ([component isEqualToString:@".."]) {
			if (error) {
				*error = MADBindingFieldError(MADCredentialBindingErrorInvalidPath, @"path", path);
			}
			return nil;
		}
		[components addObject:component];
	}
	if (components.count == 0) {
		// A bare "/" or a drive root names a directory, not a bindable file.
		if (error) {
			*error = MADBindingFieldError(MADCredentialBindingErrorInvalidPath, @"path", path);
		}
		return nil;
	}
	return [prefix stringByAppendingString:[components componentsJoinedByString:@"/"]];
}

- (NSDictionary<NSString *, id> *)portableDictionary {
	NSMutableDictionary *dictionary = [NSMutableDictionary dictionary];
	dictionary[@"kind"] = MADCredentialBindingKindString(self.kind);
	dictionary[@"path"] = self.canonicalPath;
	dictionary[@"sourceKey"] = self.sourceKey;
	dictionary[@"endpoint"] = [self.expectedEndpoint portableDictionary];
	dictionary[@"profileId"] = self.profileId;
	if (self.definitionSha256 != nil) {
		dictionary[@"definitionSha256"] = self.definitionSha256;
	}
	return dictionary;
}

+ (MADCredentialBinding *)bindingWithPortableDictionary:(NSDictionary<NSString *, id> *)dictionary
												  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (dictionary == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialBinding bindingWithPortableDictionary:error:] received nil."];
	}
	NSSet<NSString *> *knownKeys = [NSSet setWithArray:@[
		@"kind", @"path", @"sourceKey", @"endpoint", @"profileId", @"definitionSha256",
	]];
	for (NSString *key in dictionary) {
		if (![key isKindOfClass:[NSString class]] || ![knownKeys containsObject:key]) {
			if (error) {
				*error = MADBindingError(MADCredentialBindingErrorUnknownField, key,
										 [NSString stringWithFormat:@"The credential binding field \"%@\" is not known.", key]);
			}
			return nil;
		}
	}
	NSArray<NSString *> *requiredStrings = @[ @"kind", @"path", @"profileId" ];
	for (NSString *key in requiredStrings) {
		id value = dictionary[key];
		if (value == nil) {
			if (error) {
				*error = MADBindingError(MADCredentialBindingErrorMissingField, key,
										 [NSString stringWithFormat:@"The credential binding field \"%@\" is missing.", key]);
			}
			return nil;
		}
		if (![value isKindOfClass:[NSString class]]) {
			if (error) {
				*error = MADBindingFieldError(MADCredentialBindingErrorInvalidFieldType, key,
											  [value description]);
			}
			return nil;
		}
	}
	NSString *kindValue = dictionary[@"kind"];
	NSString *pathValue = dictionary[@"path"];
	NSString *profileIdValue = dictionary[@"profileId"];
	MADCredentialBindingKind kind = MADCredentialBindingKindSources;
	if (!MADCredentialBindingKindFromString(kindValue, &kind)) {
		if (error) {
			*error = MADBindingFieldError(MADCredentialBindingErrorInvalidKind, @"kind",
										  kindValue);
		}
		return nil;
	}
	id sourceKey = dictionary[@"sourceKey"];
	if (sourceKey == nil) {
		if (error) {
			*error = MADBindingError(MADCredentialBindingErrorMissingField, @"sourceKey",
									 @"The credential binding field \"sourceKey\" is missing.");
		}
		return nil;
	}
	NSDictionary *endpointDictionary = dictionary[@"endpoint"];
	if (![endpointDictionary isKindOfClass:[NSDictionary class]]) {
		if (error) {
			*error = MADBindingFieldError(endpointDictionary == nil
										  ? MADCredentialBindingErrorMissingField
										  : MADCredentialBindingErrorInvalidFieldType,
										  @"endpoint", [endpointDictionary description]);
		}
		return nil;
	}
	NSError *endpointError = nil;
	MADEndpointDescriptor *endpoint = [MADEndpointDescriptor descriptorWithPortableDictionary:endpointDictionary
																						error:&endpointError];
	if (endpoint == nil) {
		if (error) {
			NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
			userInfo[NSLocalizedDescriptionKey] = @"The credential binding endpoint is not valid.";
			userInfo[MADCredentialBindingFieldErrorKey] = @"endpoint";
			if (endpointError != nil) {
				userInfo[NSUnderlyingErrorKey] = endpointError;
			}
			*error = [NSError errorWithDomain:MADCredentialBindingErrorDomain
										 code:MADCredentialBindingErrorInvalidFieldType
									 userInfo:userInfo];
		}
		return nil;
	}
	id digest = dictionary[@"definitionSha256"];
	if (digest != nil && ![digest isKindOfClass:[NSString class]]) {
		if (error) {
			*error = MADBindingFieldError(MADCredentialBindingErrorInvalidDefinitionDigest,
										  @"definitionSha256", [digest description]);
		}
		return nil;
	}

	return [self bindingWithKind:kind
				   canonicalPath:pathValue
					   sourceKey:sourceKey
				expectedEndpoint:endpoint
					   profileId:profileIdValue
				definitionSha256:digest
						   error:error];
}

@end
