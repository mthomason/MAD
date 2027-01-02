//
//  MADCredentialIndex.m
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import <MADFoundation/MADCredentialIndex.h>

#import <MADFoundation/MADURLFactory.h>

#import <Foundation/NSException.h>
#import <Foundation/NSJSONSerialization.h>
#import <Foundation/NSValue.h>
#import <Foundation/NSSet.h>

#include <math.h>

NSString * const MADCredentialIndexErrorDomain = @"com.everydayapps.mad.credential.index";

NSString * const MADCredentialIndexFieldErrorKey	= @"MADCredentialIndexField";
NSString * const MADCredentialIndexObjectErrorKey	= @"MADCredentialIndexObject";

const NSUInteger MADCredentialIndexCurrentVersion = 2;
const NSUInteger MADCredentialIndexMaximumBindings = 4096;
const NSUInteger MADCredentialIndexMaximumBytes = 4u * 1024u * 1024u;

NSString *MADCredentialIndexScopeString(MADCredentialIndexScope scope) {
	return scope == MADCredentialIndexScopeService ? @"service" : @"user";
}

BOOL MADCredentialIndexScopeFromString(NSString *value, MADCredentialIndexScope *scope) {
	if ([value isEqualToString:@"user"]) {
		if (scope) *scope = MADCredentialIndexScopeUser;
		return YES;
	}
	if ([value isEqualToString:@"service"]) {
		if (scope) *scope = MADCredentialIndexScopeService;
		return YES;
	}
	return NO;
}

static NSError *MADIndexError(MADCredentialIndexErrorCode code,
							  NSString *field,
							  NSString *object,
							  NSString *message,
							  NSError *underlying) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = message;
	if (field.length > 0) {
		userInfo[MADCredentialIndexFieldErrorKey] = field;
	}
	if (object.length > 0) {
		userInfo[MADCredentialIndexObjectErrorKey] = object;
	}
	if (underlying != nil) {
		userInfo[NSUnderlyingErrorKey] = underlying;
	}
	return [NSError errorWithDomain:MADCredentialIndexErrorDomain code:code userInfo:userInfo];
}

static BOOL MADIndexSecretRefIsValid(NSString *value) {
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

static BOOL MADIndexRevisionIsValid(NSNumber *value) {
	double revision = value.doubleValue;
	return revision >= 0.0 && revision == floor(revision) && revision <= 9007199254740991.0;
}

@interface MADCredentialIndex ()
- (instancetype)initWithScope:(MADCredentialIndexScope)scope
					 revision:(NSUInteger)revision
					 profiles:(NSArray<MADCredentialProfile *> *)profiles
					 bindings:(NSArray<MADCredentialBinding *> *)bindings;
@end

@implementation MADCredentialIndex

+ (MADCredentialIndex *)emptyIndexWithScope:(MADCredentialIndexScope)scope {
	return [[MADCredentialIndex alloc] initWithScope:scope
											revision:0
											profiles:@[]
											bindings:@[]];
}

+ (MADCredentialIndex *)indexWithScope:(MADCredentialIndexScope)scope
							  revision:(NSUInteger)revision
							  profiles:(NSArray<MADCredentialProfile *> *)profiles
							  bindings:(NSArray<MADCredentialBinding *> *)bindings
								 error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (profiles == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialIndex indexWithScope:...] received nil profiles."];
	}
	if (bindings == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialIndex indexWithScope:...] received nil bindings."];
	}
	if (scope != MADCredentialIndexScopeUser && scope != MADCredentialIndexScopeService) {
		if (error) {
			*error = MADIndexError(MADCredentialIndexErrorInvalidField, @"scope", @"",
								   @"The credential index scope is not valid.", nil);
		}
		return nil;
	}
	if (bindings.count > MADCredentialIndexMaximumBindings) {
		if (error) {
			*error = MADIndexError(MADCredentialIndexErrorLimitExceeded, @"bindings", @"",
								   [NSString stringWithFormat:
									@"The credential index has %lu bindings; the limit is %lu.",
									(unsigned long)bindings.count,
									(unsigned long)MADCredentialIndexMaximumBindings], nil);
		}
		return nil;
	}

	NSMutableSet<NSString *> *identifiers = [NSMutableSet setWithCapacity:profiles.count];
	NSMutableSet<NSString *> *labels = [NSMutableSet setWithCapacity:profiles.count];
	for (id object in profiles) {
		if (![object isKindOfClass:[MADCredentialProfile class]]) {
			if (error) {
				*error = MADIndexError(MADCredentialIndexErrorInvalidField, @"profiles", @"",
									   @"The credential index profiles must be profile objects.", nil);
			}
			return nil;
		}
		MADCredentialProfile *profile = object;
		if ([identifiers containsObject:profile.identifier]) {
			if (error) {
				*error = MADIndexError(MADCredentialIndexErrorDuplicateProfileIdentifier,
									   @"id", profile.identifier,
									   [NSString stringWithFormat:
										@"The credential profile identifier \"%@\" appears more than once.",
										profile.identifier], nil);
			}
			return nil;
		}
		if ([labels containsObject:profile.label]) {
			if (error) {
				*error = MADIndexError(MADCredentialIndexErrorDuplicateProfileLabel,
									   @"label", profile.label,
									   [NSString stringWithFormat:
										@"The credential profile label \"%@\" appears more than once.",
										profile.label], nil);
			}
			return nil;
		}
		[identifiers addObject:profile.identifier];
		[labels addObject:profile.label];

		if (scope == MADCredentialIndexScopeService) {
			if ([profile.auth isEqualToString:MADEndpointAuthPassword]) {
				if (profile.secretRef == nil || !MADIndexSecretRefIsValid(profile.secretRef)) {
					if (error) {
						*error = MADIndexError(MADCredentialIndexErrorServiceScopeSecretRef,
											   @"secretRef", profile.identifier,
											   [NSString stringWithFormat:
												@"The service-scope profile \"%@\" needs one valid secret file name.",
												profile.identifier], nil);
					}
					return nil;
				}
			}
		} else if (profile.secretRef != nil) {
			if (error) {
				*error = MADIndexError(MADCredentialIndexErrorServiceScopeSecretRef,
									   @"secretRef", profile.identifier,
									   [NSString stringWithFormat:
										@"The user-scope profile \"%@\" may not name a secret file.",
										profile.identifier], nil);
			}
			return nil;
		}
	}

	NSMutableSet<NSString *> *bindingKeys = [NSMutableSet setWithCapacity:bindings.count];
	for (id object in bindings) {
		if (![object isKindOfClass:[MADCredentialBinding class]]) {
			if (error) {
				*error = MADIndexError(MADCredentialIndexErrorInvalidField, @"bindings", @"",
									   @"The credential index bindings must be binding objects.", nil);
			}
			return nil;
		}
		MADCredentialBinding *binding = object;
		if ([bindingKeys containsObject:binding.bindingKey]) {
			if (error) {
				*error = MADIndexError(MADCredentialIndexErrorDuplicateBinding,
									   @"bindings", binding.bindingKey,
									   @"The credential index contains the same binding more than once.", nil);
			}
			return nil;
		}
		[bindingKeys addObject:binding.bindingKey];
		if (![identifiers containsObject:binding.profileId]) {
			if (error) {
				*error = MADIndexError(MADCredentialIndexErrorDanglingProfileReference,
									   @"profileId", binding.profileId,
									   [NSString stringWithFormat:
										@"The credential binding names the missing profile \"%@\".",
										binding.profileId], nil);
			}
			return nil;
		}
	}

	return [[MADCredentialIndex alloc] initWithScope:scope
											revision:revision
											profiles:profiles
											bindings:bindings];
}

+ (MADCredentialIndex *)indexWithData:(NSData *)data error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (data == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialIndex indexWithData:error:] received nil."];
	}
	if (data.length > MADCredentialIndexMaximumBytes) {
		if (error) {
			*error = MADIndexError(MADCredentialIndexErrorLimitExceeded, @"",
								   [MADURLFactory credentialIndexFileName],
								   [NSString stringWithFormat:
									@"The credential index is %lu bytes; the limit is %lu.",
									(unsigned long)data.length,
									(unsigned long)MADCredentialIndexMaximumBytes], nil);
		}
		return nil;
	}
	NSError *jsonError = nil;
	id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
	if (object == nil) {
		if (error) {
			*error = MADIndexError(MADCredentialIndexErrorInvalidJSON, @"", @"",
								   @"The credential index is not valid JSON.", jsonError);
		}
		return nil;
	}
	if (![object isKindOfClass:[NSDictionary class]]) {
		if (error) {
			*error = MADIndexError(MADCredentialIndexErrorInvalidJSON, @"", @"",
								   @"The credential index must be a JSON object.", nil);
		}
		return nil;
	}
	NSDictionary *dictionary = object;
	NSSet<NSString *> *knownKeys = [NSSet setWithArray:@[
		@"version", @"revision", @"scope", @"profiles", @"bindings",
	]];
	for (NSString *key in dictionary) {
		if (![key isKindOfClass:[NSString class]] || ![knownKeys containsObject:key]) {
			if (error) {
				*error = MADIndexError(MADCredentialIndexErrorInvalidJSON, key, @"",
									   [NSString stringWithFormat:
										@"The credential index field \"%@\" is not known.", key], nil);
			}
			return nil;
		}
	}
	for (NSString *key in knownKeys) {
		if (dictionary[key] == nil) {
			if (error) {
				*error = MADIndexError(MADCredentialIndexErrorInvalidJSON, key, @"",
									   [NSString stringWithFormat:
										@"The credential index field \"%@\" is missing.", key], nil);
			}
			return nil;
		}
	}

	NSNumber *version = dictionary[@"version"];
	if (![version isKindOfClass:[NSNumber class]]) {
		if (error) {
			*error = MADIndexError(MADCredentialIndexErrorInvalidField, @"version", @"",
								   @"The credential index version must be a number.", nil);
		}
		return nil;
	}
	if (version.doubleValue != (double)MADCredentialIndexCurrentVersion) {
		if (error) {
			*error = MADIndexError(MADCredentialIndexErrorUnsupportedVersion, @"version",
								   version.stringValue,
								   [NSString stringWithFormat:
									@"The credential index version %@ is not supported.",
									version.stringValue], nil);
		}
		return nil;
	}
	NSNumber *revisionNumber = dictionary[@"revision"];
	if (![revisionNumber isKindOfClass:[NSNumber class]] || !MADIndexRevisionIsValid(revisionNumber)) {
		if (error) {
			*error = MADIndexError(MADCredentialIndexErrorInvalidField, @"revision", @"",
								   @"The credential index revision must be a non-negative integer.", nil);
		}
		return nil;
	}
	NSString *scopeValue = dictionary[@"scope"];
	if (![scopeValue isKindOfClass:[NSString class]]) {
		if (error) {
			*error = MADIndexError(MADCredentialIndexErrorInvalidField, @"scope", @"",
								   @"The credential index scope must be a string.", nil);
		}
		return nil;
	}
	MADCredentialIndexScope scope = MADCredentialIndexScopeUser;
	if (!MADCredentialIndexScopeFromString(scopeValue, &scope)) {
		if (error) {
			*error = MADIndexError(MADCredentialIndexErrorInvalidField, @"scope", scopeValue,
								   @"The credential index scope must be user or service.", nil);
		}
		return nil;
	}
	NSArray *profileValues = dictionary[@"profiles"];
	if (![profileValues isKindOfClass:[NSArray class]]) {
		if (error) {
			*error = MADIndexError(MADCredentialIndexErrorInvalidField, @"profiles", @"",
								   @"The credential index profiles must be an array.", nil);
		}
		return nil;
	}
	NSArray *bindingValues = dictionary[@"bindings"];
	if (![bindingValues isKindOfClass:[NSArray class]]) {
		if (error) {
			*error = MADIndexError(MADCredentialIndexErrorInvalidField, @"bindings", @"",
								   @"The credential index bindings must be an array.", nil);
		}
		return nil;
	}

	NSMutableArray<MADCredentialProfile *> *profiles =
		[NSMutableArray arrayWithCapacity:profileValues.count];
	for (NSUInteger i = 0; i < profileValues.count; i++) {
		id value = profileValues[i];
		NSString *field = [NSString stringWithFormat:@"profiles[%lu]", (unsigned long)i];
		if (![value isKindOfClass:[NSDictionary class]]) {
			if (error) {
				*error = MADIndexError(MADCredentialIndexErrorInvalidField, field, @"",
									   @"A credential index profile must be a JSON object.", nil);
			}
			return nil;
		}
		NSError *profileError = nil;
		MADCredentialProfile *profile = [MADCredentialProfile profileWithPortableDictionary:value
																					  error:&profileError];
		if (profile == nil) {
			if (error) {
				*error = MADIndexError(MADCredentialIndexErrorInvalidField, field, @"",
									   @"A credential index profile is not valid.", profileError);
			}
			return nil;
		}
		[profiles addObject:profile];
	}

	NSMutableArray<MADCredentialBinding *> *bindings =
		[NSMutableArray arrayWithCapacity:bindingValues.count];
	for (NSUInteger i = 0; i < bindingValues.count; i++) {
		id value = bindingValues[i];
		NSString *field = [NSString stringWithFormat:@"bindings[%lu]", (unsigned long)i];
		if (![value isKindOfClass:[NSDictionary class]]) {
			if (error) {
				*error = MADIndexError(MADCredentialIndexErrorInvalidField, field, @"",
									   @"A credential index binding must be a JSON object.", nil);
			}
			return nil;
		}
		NSError *bindingError = nil;
		MADCredentialBinding *binding = [MADCredentialBinding bindingWithPortableDictionary:value
																					  error:&bindingError];
		if (binding == nil) {
			if (error) {
				*error = MADIndexError(MADCredentialIndexErrorInvalidField, field, @"",
									   @"A credential index binding is not valid.", bindingError);
			}
			return nil;
		}
		[bindings addObject:binding];
	}

	return [self indexWithScope:scope
					   revision:(NSUInteger)revisionNumber.unsignedLongLongValue
					   profiles:profiles
					   bindings:bindings
						  error:error];
}

- (instancetype)initWithScope:(MADCredentialIndexScope)scope
					 revision:(NSUInteger)revision
					 profiles:(NSArray<MADCredentialProfile *> *)profiles
					 bindings:(NSArray<MADCredentialBinding *> *)bindings {
	if (self = [super init]) {
		_version = MADCredentialIndexCurrentVersion;
		_scope = scope;
		_revision = revision;
		_profiles = [profiles copy];
		_bindings = [bindings copy];
	}
	return self;
}

- (id)copyWithZone:(NSZone *)zone {
	return self;
}

- (NSData *)indexDataWithError:(NSError * _Nullable __autoreleasing * _Nullable)error {
	NSMutableArray *profileValues = [NSMutableArray arrayWithCapacity:self.profiles.count];
	for (MADCredentialProfile *profile in self.profiles) {
		[profileValues addObject:[profile portableDictionary]];
	}
	NSMutableArray *bindingValues = [NSMutableArray arrayWithCapacity:self.bindings.count];
	for (MADCredentialBinding *binding in self.bindings) {
		[bindingValues addObject:[binding portableDictionary]];
	}
	NSDictionary *dictionary = @{
		@"version" : @(MADCredentialIndexCurrentVersion),
		@"revision" : @(self.revision),
		@"scope" : MADCredentialIndexScopeString(self.scope),
		@"profiles" : profileValues,
		@"bindings" : bindingValues,
	};
	NSError *jsonError = nil;
	NSData *data = [NSJSONSerialization dataWithJSONObject:dictionary options:0 error:&jsonError];
	if (data == nil) {
		if (error) {
			*error = MADIndexError(MADCredentialIndexErrorInvalidJSON, @"", @"",
								   @"The credential index could not be encoded.", jsonError);
		}
		return nil;
	}
	return data;
}

#pragma mark - Lookup

- (MADCredentialProfile *)profileForIdentifier:(NSString *)identifier {
	for (MADCredentialProfile *profile in self.profiles) {
		if ([profile.identifier isEqualToString:identifier]) {
			return profile;
		}
	}
	return nil;
}

- (MADCredentialProfile *)profileForLabel:(NSString *)label {
	for (MADCredentialProfile *profile in self.profiles) {
		if ([profile.label isEqualToString:label]) {
			return profile;
		}
	}
	return nil;
}

- (MADCredentialBinding *)bindingForKey:(NSString *)key {
	for (MADCredentialBinding *binding in self.bindings) {
		if ([binding.bindingKey isEqualToString:key]) {
			return binding;
		}
	}
	return nil;
}

- (MADCredentialBinding *)bindingForKind:(MADCredentialBindingKind)kind
						   canonicalPath:(NSString *)canonicalPath
							   sourceKey:(id)sourceKey {
	NSString *path = [MADCredentialBinding canonicalPathForPath:canonicalPath error:NULL];
	if (path == nil) {
		return nil;
	}
	NSString *key = [MADCredentialBinding bindingKeyForKind:kind
											  canonicalPath:path
												  sourceKey:sourceKey];
	return [self bindingForKey:key];
}

- (NSArray<MADCredentialBinding *> *)bindingsForProfileIdentifier:(NSString *)identifier {
	NSMutableArray<MADCredentialBinding *> *matches = [NSMutableArray array];
	for (MADCredentialBinding *binding in self.bindings) {
		if ([binding.profileId isEqualToString:identifier]) {
			[matches addObject:binding];
		}
	}
	return matches;
}

#pragma mark - Mutations

- (MADCredentialIndex *)indexByAddingProfile:(MADCredentialProfile *)profile error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (profile == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADCredentialIndex indexByAddingProfile:error:] received nil."];
	}
	if ([self profileForIdentifier:profile.identifier] != nil) {
		if (error) {
			*error = MADIndexError(MADCredentialIndexErrorDuplicateProfileIdentifier, @"id",
								   profile.identifier,
								   [NSString stringWithFormat:
									@"The credential profile identifier \"%@\" already exists.",
									profile.identifier], nil);
		}
		return nil;
	}
	if ([self profileForLabel:profile.label] != nil) {
		if (error) {
			*error = MADIndexError(MADCredentialIndexErrorDuplicateProfileLabel, @"label",
								   profile.label,
								   [NSString stringWithFormat:
									@"The credential profile label \"%@\" already exists.",
									profile.label], nil);
		}
		return nil;
	}
	NSMutableArray *profiles = [self.profiles mutableCopy];
	[profiles addObject:profile];
	return [[self class] indexWithScope:self.scope
							   revision:self.revision + 1
							   profiles:profiles
							   bindings:self.bindings
								  error:error];
}

- (MADCredentialIndex *)indexByDeletingProfileWithIdentifier:(NSString *)identifier error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (identifier == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADCredentialIndex indexByDeletingProfileWithIdentifier:error:] received nil."];
	}
	if ([self profileForIdentifier:identifier] == nil) {
		if (error) {
			*error = MADIndexError(MADCredentialIndexErrorProfileNotFound, @"identifier", identifier,
								   [NSString stringWithFormat:
									@"The credential profile \"%@\" does not exist.", identifier], nil);
		}
		return nil;
	}
	NSMutableArray *profiles = [NSMutableArray arrayWithCapacity:self.profiles.count];
	for (MADCredentialProfile *profile in self.profiles) {
		if (![profile.identifier isEqualToString:identifier]) {
			[profiles addObject:profile];
		}
	}
	NSMutableArray *bindings = [NSMutableArray arrayWithCapacity:self.bindings.count];
	for (MADCredentialBinding *binding in self.bindings) {
		if (![binding.profileId isEqualToString:identifier]) {
			[bindings addObject:binding];
		}
	}
	return [[self class] indexWithScope:self.scope
							   revision:self.revision + 1
							   profiles:profiles
							   bindings:bindings
								  error:error];
}

- (MADCredentialIndex *)indexByLinkingBinding:(MADCredentialBinding *)binding error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (binding == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADCredentialIndex indexByLinkingBinding:error:] received nil."];
	}
	MADCredentialProfile *profile = [self profileForIdentifier:binding.profileId];
	if (profile == nil) {
		if (error) {
			*error = MADIndexError(MADCredentialIndexErrorDanglingProfileReference, @"profileId",
								   binding.profileId,
								   [NSString stringWithFormat:
									@"The credential binding names the missing profile \"%@\".",
									binding.profileId], nil);
		}
		return nil;
	}
	if (![binding.expectedEndpoint isEqualToEndpoint:profile.endpoint]) {
		if (error) {
			*error = MADIndexError(MADCredentialIndexErrorEndpointMismatch, @"endpoint",
								   binding.bindingKey,
								   @"The binding's expected endpoint does not match its profile's endpoint.", nil);
		}
		return nil;
	}
	NSString *key = binding.bindingKey;
	NSMutableArray *bindings = [NSMutableArray arrayWithCapacity:self.bindings.count + 1];
	BOOL replaced = NO;
	for (MADCredentialBinding *existing in self.bindings) {
		if ([existing.bindingKey isEqualToString:key]) {
			[bindings addObject:binding];
			replaced = YES;
		} else {
			[bindings addObject:existing];
		}
	}
	if (!replaced) {
		if (bindings.count + 1 > MADCredentialIndexMaximumBindings) {
			if (error) {
				*error = MADIndexError(MADCredentialIndexErrorLimitExceeded, @"bindings", key,
									   [NSString stringWithFormat:
										@"The credential index would have more than %lu bindings.",
										(unsigned long)MADCredentialIndexMaximumBindings], nil);
			}
			return nil;
		}
		[bindings addObject:binding];
	}
	return [[self class] indexWithScope:self.scope
							   revision:self.revision + 1
							   profiles:self.profiles
							   bindings:bindings
								  error:error];
}

- (MADCredentialIndex *)indexByRemovingBindingForKey:(NSString *)key error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (key == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADCredentialIndex indexByRemovingBindingForKey:error:] received nil."];
	}
	NSMutableArray *bindings = [NSMutableArray arrayWithCapacity:self.bindings.count];
	BOOL removed = NO;
	for (MADCredentialBinding *binding in self.bindings) {
		if ([binding.bindingKey isEqualToString:key]) {
			removed = YES;
		} else {
			[bindings addObject:binding];
		}
	}
	if (!removed) {
		if (error) {
			*error = MADIndexError(MADCredentialIndexErrorBindingNotFound, @"binding", key,
								   @"The credential binding does not exist.", nil);
		}
		return nil;
	}
	return [[self class] indexWithScope:self.scope
							   revision:self.revision + 1
							   profiles:self.profiles
							   bindings:bindings
								  error:error];
}

- (MADCredentialIndex *)indexByRotatingProfileWithIdentifier:(NSString *)identifier
												   versionId:(NSString *)versionId
													   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (identifier == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADCredentialIndex indexByRotatingProfileWithIdentifier:...] received a nil identifier."];
	}
	if (versionId == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADCredentialIndex indexByRotatingProfileWithIdentifier:...] received a nil versionId."];
	}
	MADCredentialProfile *profile = [self profileForIdentifier:identifier];
	if (profile == nil) {
		if (error) {
			*error = MADIndexError(MADCredentialIndexErrorProfileNotFound, @"identifier", identifier,
								   [NSString stringWithFormat:
									@"The credential profile \"%@\" does not exist.", identifier], nil);
		}
		return nil;
	}
	NSError *rotationError = nil;
	MADCredentialProfile *rotated = [profile profileWithVersionId:versionId error:&rotationError];
	if (rotated == nil) {
		if (error) {
			*error = MADIndexError(MADCredentialIndexErrorInvalidField, @"versionId", identifier,
								   @"The rotated credential profile is not valid.", rotationError);
		}
		return nil;
	}
	NSMutableArray *profiles = [NSMutableArray arrayWithCapacity:self.profiles.count];
	for (MADCredentialProfile *existing in self.profiles) {
		[profiles addObject:([existing.identifier isEqualToString:identifier] ? rotated : existing)];
	}
	return [[self class] indexWithScope:self.scope
							   revision:self.revision + 1
							   profiles:profiles
							   bindings:self.bindings
								  error:error];
}

- (MADCredentialIndex *)indexBySettingProfileWithIdentifier:(NSString *)identifier
													enabled:(BOOL)enabled
													  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (identifier == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADCredentialIndex indexBySettingProfileWithIdentifier:...] received a nil identifier."];
	}
	MADCredentialProfile *profile = [self profileForIdentifier:identifier];
	if (profile == nil) {
		if (error) {
			*error = MADIndexError(MADCredentialIndexErrorProfileNotFound, @"identifier", identifier,
								   [NSString stringWithFormat:
									@"The credential profile \"%@\" does not exist.", identifier], nil);
		}
		return nil;
	}
	if (profile.enabled == enabled) {
		return self;
	}
	MADCredentialProfile *changed = [profile profileWithEnabled:enabled];
	NSMutableArray *profiles = [NSMutableArray arrayWithCapacity:self.profiles.count];
	for (MADCredentialProfile *existing in self.profiles) {
		[profiles addObject:([existing.identifier isEqualToString:identifier] ? changed : existing)];
	}
	return [[self class] indexWithScope:self.scope
							   revision:self.revision + 1
							   profiles:profiles
							   bindings:self.bindings
								  error:error];
}

@end
