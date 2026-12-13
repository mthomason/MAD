//
//  MADCredentialProfile.m
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import <MADFoundation/MADCredentialProfile.h>

#import <Foundation/NSCharacterSet.h>
#import <Foundation/NSException.h>
#import <Foundation/NSJSONSerialization.h>
#import <Foundation/NSSet.h>
#import <Foundation/NSValue.h>

NSString * const MADCredentialProfileErrorDomain = @"com.everydayapps.mad.credential.profile";

NSString * const MADCredentialProfileFieldErrorKey		= @"MADCredentialProfileField";
NSString * const MADCredentialProfileIdentifierErrorKey	= @"MADCredentialProfileIdentifier";

static BOOL MADProfileTokenIsValid(NSString *value, NSUInteger maximumLength) {
	if (value.length == 0 || value.length > maximumLength) {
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

static BOOL MADProfileSecretRefIsValid(NSString *value) {
	if (value.length == 0 || value.length > 128) {
		return NO;
	}
	for (NSUInteger i = 0; i < value.length; i++) {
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

static NSError *MADProfileError(MADCredentialProfileErrorCode code,
								NSString *field,
								NSString *identifier,
								NSString *message) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = message;
	if (field.length > 0) {
		userInfo[MADCredentialProfileFieldErrorKey] = field;
	}
	if (identifier.length > 0) {
		userInfo[MADCredentialProfileIdentifierErrorKey] = identifier;
	}
	return [NSError errorWithDomain:MADCredentialProfileErrorDomain code:code userInfo:userInfo];
}

static NSError *MADProfileFieldError(MADCredentialProfileErrorCode code,
									 NSString *field,
									 NSString *identifier,
									 NSString *value) {
	return MADProfileError(code, field, identifier,
						   [NSString stringWithFormat:@"The credential profile field \"%@\" is not valid: %@.",
							field, value.length > 0 ? value : @"(empty)"]);
}

@interface MADCredentialProfile ()
- (instancetype)initWithIdentifier:(NSString *)identifier
							 label:(NSString *)label
						 versionId:(NSString *)versionId
						   enabled:(BOOL)enabled
							  auth:(NSString *)auth
						  endpoint:(MADEndpointDescriptor *)endpoint
						 secretRef:(NSString *)secretRef;
@end

@implementation MADCredentialProfile

+ (MADCredentialProfile *)profileWithIdentifier:(NSString *)identifier
										  label:(NSString *)label
									  versionId:(NSString *)versionId
										enabled:(BOOL)enabled
										   auth:(NSString *)auth
									   endpoint:(MADEndpointDescriptor *)endpoint
									  secretRef:(NSString *)secretRef
										  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (identifier == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialProfile profileWithIdentifier:...] received a nil identifier."];
	}
	if (label == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialProfile profileWithIdentifier:...] received a nil label."];
	}
	if (versionId == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialProfile profileWithIdentifier:...] received a nil versionId."];
	}
	if (auth == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialProfile profileWithIdentifier:...] received a nil auth."];
	}
	if (endpoint == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialProfile profileWithIdentifier:...] received a nil endpoint."];
	}

	if (!MADProfileTokenIsValid(identifier, 128)) {
		if (error) {
			*error = MADProfileFieldError(MADCredentialProfileErrorInvalidField, @"id", identifier, identifier);
		}
		return nil;
	}
	NSString *trimmedLabel = [label stringByTrimmingCharactersInSet:
							  [NSCharacterSet whitespaceAndNewlineCharacterSet]];
	if (trimmedLabel.length == 0 || trimmedLabel.length > 200) {
		if (error) {
			*error = MADProfileFieldError(MADCredentialProfileErrorInvalidField, @"label", identifier, label);
		}
		return nil;
	}
	for (NSUInteger i = 0; i < trimmedLabel.length; i++) {
		unichar character = [trimmedLabel characterAtIndex:i];
		if (character < 0x20 || character == 0x7f) {
			if (error) {
				*error = MADProfileFieldError(MADCredentialProfileErrorInvalidField, @"label", identifier, label);
			}
			return nil;
		}
	}
	if (!MADProfileTokenIsValid(versionId, 128)) {
		if (error) {
			*error = MADProfileFieldError(MADCredentialProfileErrorInvalidField, @"versionId", identifier, versionId);
		}
		return nil;
	}
	NSString *authKind = auth.lowercaseString;
	if (![authKind isEqualToString:MADEndpointAuthPassword]
		&& ![authKind isEqualToString:MADEndpointAuthNone]) {
		if (error) {
			*error = MADProfileFieldError(MADCredentialProfileErrorInvalidField, @"auth", identifier, auth);
		}
		return nil;
	}
	if (![authKind isEqualToString:endpoint.auth]) {
		if (error) {
			*error = MADProfileError(MADCredentialProfileErrorAuthMismatch, @"auth", identifier,
									 @"The credential profile auth kind does not match its endpoint.");
		}
		return nil;
	}
	if (secretRef != nil && !MADProfileSecretRefIsValid(secretRef)) {
		if (error) {
			*error = MADProfileFieldError(MADCredentialProfileErrorInvalidSecretRef, @"secretRef", identifier, secretRef);
		}
		return nil;
	}
	if (secretRef != nil && ![authKind isEqualToString:MADEndpointAuthPassword]) {
		if (error) {
			*error = MADProfileError(MADCredentialProfileErrorInvalidSecretRef, @"secretRef", identifier,
									 @"A credential profile with no password authentication cannot name a secret file.");
		}
		return nil;
	}

	return [[MADCredentialProfile alloc] initWithIdentifier:identifier
													   label:trimmedLabel
												   versionId:versionId
													 enabled:enabled
														auth:authKind
													endpoint:endpoint
												   secretRef:secretRef];
}

- (instancetype)initWithIdentifier:(NSString *)identifier
							 label:(NSString *)label
						 versionId:(NSString *)versionId
						   enabled:(BOOL)enabled
							  auth:(NSString *)auth
						  endpoint:(MADEndpointDescriptor *)endpoint
						 secretRef:(NSString *)secretRef {
	if (self = [super init]) {
		_identifier = [identifier copy];
		_label = [label copy];
		_versionId = [versionId copy];
		_enabled = enabled;
		_auth = [auth copy];
		_endpoint = endpoint;
		_secretRef = [secretRef copy];
	}
	return self;
}

- (id)copyWithZone:(NSZone *)zone {
	return self;
}

- (instancetype)profileWithVersionId:(NSString *)versionId error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	return [[self class] profileWithIdentifier:self.identifier
										 label:self.label
									 versionId:versionId
									   enabled:self.enabled
										  auth:self.auth
									  endpoint:self.endpoint
									 secretRef:self.secretRef
										 error:error];
}

- (instancetype)profileWithEnabled:(BOOL)enabled {
	return [[MADCredentialProfile alloc] initWithIdentifier:self.identifier
													   label:self.label
												   versionId:self.versionId
													 enabled:enabled
														auth:self.auth
													endpoint:self.endpoint
												   secretRef:self.secretRef];
}

- (NSDictionary<NSString *, id> *)portableDictionary {
	NSMutableDictionary *dictionary = [NSMutableDictionary dictionary];
	dictionary[@"id"] = self.identifier;
	dictionary[@"label"] = self.label;
	dictionary[@"versionId"] = self.versionId;
	dictionary[@"enabled"] = @(self.enabled);
	dictionary[@"auth"] = self.auth;
	dictionary[@"endpoint"] = [self.endpoint portableDictionary];
	if (self.secretRef != nil) {
		dictionary[@"secretRef"] = self.secretRef;
	}
	return dictionary;
}

+ (MADCredentialProfile *)profileWithPortableDictionary:(NSDictionary<NSString *, id> *)dictionary
												  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (dictionary == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialProfile profileWithPortableDictionary:error:] received nil."];
	}
	NSSet<NSString *> *knownKeys = [NSSet setWithArray:@[
		@"id", @"label", @"versionId", @"enabled", @"auth", @"endpoint", @"secretRef",
	]];
	for (NSString *key in dictionary) {
		if (![key isKindOfClass:[NSString class]] || ![knownKeys containsObject:key]) {
			if (error) {
				*error = MADProfileError(MADCredentialProfileErrorUnknownField, key, @"",
										 [NSString stringWithFormat:@"The credential profile field \"%@\" is not known.", key]);
			}
			return nil;
		}
	}
	NSArray<NSString *> *requiredStrings = @[ @"id", @"label", @"versionId", @"auth" ];
	for (NSString *key in requiredStrings) {
		id value = dictionary[key];
		if (value == nil) {
			if (error) {
				*error = MADProfileError(MADCredentialProfileErrorMissingField, key, @"",
										 [NSString stringWithFormat:@"The credential profile field \"%@\" is missing.", key]);
			}
			return nil;
		}
		if (![value isKindOfClass:[NSString class]]) {
			if (error) {
				*error = MADProfileFieldError(MADCredentialProfileErrorInvalidField, key, @"", [value description]);
			}
			return nil;
		}
	}
	NSNumber *enabled = dictionary[@"enabled"];
	if (![enabled isKindOfClass:[NSNumber class]]
		|| (enabled.doubleValue != 0.0 && enabled.doubleValue != 1.0)) {
		if (error) {
			*error = MADProfileFieldError(MADCredentialProfileErrorInvalidField, @"enabled", @"",
										  [enabled description]);
		}
		return nil;
	}
	NSDictionary *endpointDictionary = dictionary[@"endpoint"];
	if (![endpointDictionary isKindOfClass:[NSDictionary class]]) {
		if (error) {
			*error = MADProfileFieldError(MADCredentialProfileErrorInvalidField, @"endpoint", @"",
										  [endpointDictionary description]);
		}
		return nil;
	}
	NSError *endpointError = nil;
	MADEndpointDescriptor *endpoint = [MADEndpointDescriptor descriptorWithPortableDictionary:endpointDictionary
																						error:&endpointError];
	if (endpoint == nil) {
		if (error) {
			NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
			userInfo[NSLocalizedDescriptionKey] = @"The credential profile endpoint is not valid.";
			userInfo[MADCredentialProfileFieldErrorKey] = @"endpoint";
			if (endpointError != nil) {
				userInfo[NSUnderlyingErrorKey] = endpointError;
			}
			*error = [NSError errorWithDomain:MADCredentialProfileErrorDomain
										 code:MADCredentialProfileErrorInvalidField
									 userInfo:userInfo];
		}
		return nil;
	}
	id secretRef = dictionary[@"secretRef"];
	if (secretRef != nil && ![secretRef isKindOfClass:[NSString class]]) {
		if (error) {
			*error = MADProfileFieldError(MADCredentialProfileErrorInvalidSecretRef, @"secretRef", @"",
										  [secretRef description]);
		}
		return nil;
	}

	NSString *identifier = dictionary[@"id"];
	NSString *profileLabel = dictionary[@"label"];
	NSString *versionId = dictionary[@"versionId"];
	NSString *auth = dictionary[@"auth"];
	return [self profileWithIdentifier:identifier
								 label:profileLabel
							 versionId:versionId
							   enabled:enabled.boolValue
								  auth:auth
							  endpoint:endpoint
							 secretRef:secretRef
								 error:error];
}

@end
