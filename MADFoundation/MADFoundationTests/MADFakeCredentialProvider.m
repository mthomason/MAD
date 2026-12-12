//
//  MADFakeCredentialProvider.m
//  MADFoundationTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADFakeCredentialProvider.h"

#import <Foundation/NSException.h>

static NSString *MADFakeAccount(MADCredentialProfile *profile) {
	return [NSString stringWithFormat:@"%@/%@", profile.identifier, profile.versionId];
}

static NSError *MADFakeError(MADCredentialProviderErrorCode code, NSString *reason) {
	return [NSError errorWithDomain:MADCredentialProviderErrorDomain
							   code:code
						   userInfo:@{
		NSLocalizedDescriptionKey : @"The fake credential provider failed on purpose.",
		MADCredentialProviderReasonErrorKey : reason,
	}];
}

@implementation MADFakeCredentialProvider

- (instancetype)init {
	if (self = [super init]) {
		_providerName = @"fake";
		_available = YES;
		_secrets = [NSMutableDictionary dictionary];
	}
	return self;
}

- (NSDictionary<NSString *, id> *)capabilities {
	return @{
		MADCredentialProviderCapabilitySilentReads : @YES,
		MADCredentialProviderCapabilityNative : @NO,
		MADCredentialProviderCapabilityScope : @"user",
	};
}

- (NSError *)unavailableError {
	return [NSError errorWithDomain:MADCredentialProviderErrorDomain
							   code:MADCredentialProviderErrorUnavailable
						   userInfo:@{
		NSLocalizedDescriptionKey : @"The fake credential provider is unavailable.",
		MADCredentialProviderReasonErrorKey : self.unavailableReason ?: @"unavailable",
	}];
}

- (BOOL)storeSecret:(MADCredentialSecret *)secret
		 forProfile:(MADCredentialProfile *)profile
			  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (secret == nil || profile == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADFakeCredentialProvider storeSecret:forProfile:error:] received nil."];
	}
	self.storeCount++;
	if (!self.isAvailable) {
		if (error) *error = [self unavailableError];
		return NO;
	}
	if (self.storeError != nil) {
		if (error) *error = self.storeError;
		return NO;
	}
	if (!MADCredentialSecretMatchesProfile(secret, profile, error)) {
		return NO;
	}
	self.secrets[MADFakeAccount(profile)] = secret;
	return YES;
}

- (MADCredentialSecret *)secretForProfile:(MADCredentialProfile *)profile error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (profile == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADFakeCredentialProvider secretForProfile:error:] received nil."];
	}
	self.readCount++;
	if (!self.isAvailable) {
		if (error) *error = [self unavailableError];
		return nil;
	}
	if (self.readError != nil) {
		if (error) *error = self.readError;
		return nil;
	}
	MADCredentialSecret *secret = self.secrets[MADFakeAccount(profile)];
	if (secret == nil) {
		return nil;
	}
	if (!MADCredentialSecretMatchesProfile(secret, profile, error)) {
		return nil;
	}
	return secret;
}

- (BOOL)deleteSecretForProfile:(MADCredentialProfile *)profile error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (profile == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADFakeCredentialProvider deleteSecretForProfile:error:] received nil."];
	}
	self.deleteCount++;
	if (!self.isAvailable) {
		if (error) *error = [self unavailableError];
		return NO;
	}
	if (self.deleteError != nil) {
		if (error) *error = self.deleteError;
		return NO;
	}
	[self.secrets removeObjectForKey:MADFakeAccount(profile)];
	return YES;
}

- (BOOL)secretExistsForProfile:(MADCredentialProfile *)profile error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (profile == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADFakeCredentialProvider secretExistsForProfile:error:] received nil."];
	}
	self.existsCount++;
	if (!self.isAvailable) {
		if (error) *error = [self unavailableError];
		return NO;
	}
	if (self.existsError != nil) {
		if (error) *error = self.existsError;
		return NO;
	}
	if (self.existenceIsIndeterminate) {
		if (error) {
			*error = MADFakeError(MADCredentialProviderErrorIndeterminate, @"cannot_unlock");
		}
		return NO;
	}
	return self.secrets[MADFakeAccount(profile)] != nil;
}

@end
