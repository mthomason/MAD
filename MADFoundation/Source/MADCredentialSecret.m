//
//  MADCredentialSecret.m
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import <MADFoundation/MADCredentialSecret.h>

#import <Foundation/NSBundle.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSException.h>
#import <Foundation/NSJSONSerialization.h>
#import <Foundation/NSSet.h>
#import <Foundation/NSValue.h>

NSString * const MADCredentialSecretErrorDomain = @"com.everydayapps.mad.credential.secret";

NSString * const MADCredentialSecretFieldErrorKey	= @"MADCredentialSecretField";
NSString * const MADCredentialSecretVersionErrorKey	= @"MADCredentialSecretVersion";

const NSInteger MADCredentialSecretEnvelopeVersion = 1;

static NSError *MADSecretError(MADCredentialSecretErrorCode code,
							   NSString *field,
							   NSInteger version,
							   NSString *message) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = message;
	if (field.length > 0) {
		userInfo[MADCredentialSecretFieldErrorKey] = field;
	}
	if (version > 0) {
		userInfo[MADCredentialSecretVersionErrorKey] = @(version);
	}
	return [NSError errorWithDomain:MADCredentialSecretErrorDomain code:code userInfo:userInfo];
}

static NSError *MADSecretFieldError(MADCredentialSecretErrorCode code, NSString *field, NSString *value) {
	return MADSecretError(code, field, 0,
						  [NSString stringWithFormat:@"The credential secret field \"%@\" is not valid: %@.",
						   field, value.length > 0 ? value : @"(empty)"]);
}

static BOOL MADSecretTokenIsValid(NSString *value) {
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

static BOOL MADSecretDigestIsValid(NSString *value) {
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

@interface MADCredentialSecret ()
- (instancetype)initWithProfileId:(NSString *)profileId
						versionId:(NSString *)versionId
				   endpointSha256:(NSString *)endpointSha256
							 user:(NSString *)user
						 password:(NSString *)password;
@end

@implementation MADCredentialSecret

+ (MADCredentialSecret *)secretWithProfileId:(NSString *)profileId
								   versionId:(NSString *)versionId
							  endpointSha256:(NSString *)endpointSha256
										user:(NSString *)user
									password:(NSString *)password
									   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (profileId == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialSecret secretWithProfileId:...] received a nil profileId."];
	}
	if (versionId == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialSecret secretWithProfileId:...] received a nil versionId."];
	}
	if (endpointSha256 == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialSecret secretWithProfileId:...] received a nil endpointSha256."];
	}
	if (user == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialSecret secretWithProfileId:...] received a nil user."];
	}
	if (password == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialSecret secretWithProfileId:...] received a nil password."];
	}
	if (!MADSecretTokenIsValid(profileId)) {
		if (error) {
			*error = MADSecretFieldError(MADCredentialSecretErrorInvalidField, @"profileId", profileId);
		}
		return nil;
	}
	if (!MADSecretTokenIsValid(versionId)) {
		if (error) {
			*error = MADSecretFieldError(MADCredentialSecretErrorInvalidField, @"versionId", versionId);
		}
		return nil;
	}
	if (!MADSecretDigestIsValid(endpointSha256)) {
		if (error) {
			*error = MADSecretFieldError(MADCredentialSecretErrorInvalidField, @"endpointSha256", endpointSha256);
		}
		return nil;
	}
	return [[MADCredentialSecret alloc] initWithProfileId:profileId
												versionId:versionId
										   endpointSha256:endpointSha256
													 user:user
												 password:password];
}

- (instancetype)initWithProfileId:(NSString *)profileId
						versionId:(NSString *)versionId
				   endpointSha256:(NSString *)endpointSha256
							 user:(NSString *)user
						 password:(NSString *)password {
	if (self = [super init]) {
		_version = MADCredentialSecretEnvelopeVersion;
		_profileId = [profileId copy];
		_versionId = [versionId copy];
		_endpointSha256 = [endpointSha256 copy];
		_user = [user copy];
		_password = [password copy];
	}
	return self;
}

- (id)copyWithZone:(NSZone *)zone {
	return self;
}

- (NSData *)envelopeDataWithError:(NSError * _Nullable __autoreleasing * _Nullable)error {
	NSDictionary *envelope = @{
		@"version" : @(MADCredentialSecretEnvelopeVersion),
		@"profileId" : self.profileId,
		@"versionId" : self.versionId,
		@"endpointSha256" : self.endpointSha256,
		@"user" : self.user,
		@"password" : self.password,
	};
	NSData *data = [NSJSONSerialization dataWithJSONObject:envelope options:0 error:error];
	if (data == nil && error != NULL && *error != nil) {
		NSError *underlying = *error;
		*error = [NSError errorWithDomain:MADCredentialSecretErrorDomain
									 code:MADCredentialSecretErrorInvalidJSON
								 userInfo:@{
			NSLocalizedDescriptionKey : NSLocalizedString(@"The credential secret envelope could not be encoded.", @"Error when a secret envelope cannot be serialized."),
			NSUnderlyingErrorKey : underlying,
		}];
	}
	return data;
}

+ (MADCredentialSecret *)secretWithEnvelopeData:(NSData *)data error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (data == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialSecret secretWithEnvelopeData:error:] received nil."];
	}
	NSError *jsonError = nil;
	id object = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
	if (object == nil) {
		if (error) {
			NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
			userInfo[NSLocalizedDescriptionKey] = @"The credential secret envelope is not valid JSON.";
			if (jsonError != nil) {
				userInfo[NSUnderlyingErrorKey] = jsonError;
			}
			*error = [NSError errorWithDomain:MADCredentialSecretErrorDomain
										 code:MADCredentialSecretErrorInvalidJSON
									 userInfo:userInfo];
		}
		return nil;
	}
	if (![object isKindOfClass:[NSDictionary class]]) {
		if (error) {
			*error = MADSecretError(MADCredentialSecretErrorInvalidJSON, @"", 0,
									@"The credential secret envelope must be a JSON object.");
		}
		return nil;
	}
	NSDictionary *envelope = object;
	NSSet<NSString *> *knownKeys = [NSSet setWithArray:@[
		@"version", @"profileId", @"versionId", @"endpointSha256", @"user", @"password",
	]];
	for (NSString *key in envelope) {
		if (![key isKindOfClass:[NSString class]] || ![knownKeys containsObject:key]) {
			if (error) {
				*error = MADSecretError(MADCredentialSecretErrorUnknownField, key, 0,
										[NSString stringWithFormat:
										 @"The credential secret field \"%@\" is not known.", key]);
			}
			return nil;
		}
	}
	NSArray<NSString *> *stringKeys = @[ @"profileId", @"versionId", @"endpointSha256", @"user", @"password" ];
	for (NSString *key in stringKeys) {
		id value = envelope[key];
		if (value == nil) {
			if (error) {
				*error = MADSecretError(MADCredentialSecretErrorMissingField, key, 0,
										[NSString stringWithFormat:
										 @"The credential secret field \"%@\" is missing.", key]);
			}
			return nil;
		}
		if (![value isKindOfClass:[NSString class]]) {
			if (error) {
				// Never echo the value: this loop includes the password field.
				*error = MADSecretFieldError(MADCredentialSecretErrorInvalidField, key, nil);
			}
			return nil;
		}
	}
	NSNumber *version = envelope[@"version"];
	if (![version isKindOfClass:[NSNumber class]]) {
		if (error) {
			*error = MADSecretError(version == nil
									? MADCredentialSecretErrorMissingField
									: MADCredentialSecretErrorInvalidField,
									@"version", 0, @"The credential secret version is missing or not a number.");
		}
		return nil;
	}
	if (version.doubleValue != (double)MADCredentialSecretEnvelopeVersion) {
		if (error) {
			*error = MADSecretError(MADCredentialSecretErrorUnsupportedVersion, @"version",
									(NSInteger)version.doubleValue,
									[NSString stringWithFormat:
									 @"The credential secret envelope version %@ is not supported.",
									 version.stringValue]);
		}
		return nil;
	}
	NSString *profileId = envelope[@"profileId"];
	NSString *versionId = envelope[@"versionId"];
	NSString *endpointSha256 = envelope[@"endpointSha256"];
	NSString *user = envelope[@"user"];
	NSString *password = envelope[@"password"];
	return [self secretWithProfileId:profileId
						   versionId:versionId
					  endpointSha256:endpointSha256
								user:user
							password:password
							   error:error];
}

@end
