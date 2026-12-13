//
//  MADUnavailableCredentialProvider.m
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import <MADFoundation/MADUnavailableCredentialProvider.h>

#import <Foundation/NSBundle.h>
#import <Foundation/NSException.h>

static NSError *MADUnavailableError(NSString *reason) {
	return [NSError errorWithDomain:MADCredentialProviderErrorDomain
							   code:MADCredentialProviderErrorUnavailable
						   userInfo:@{
		NSLocalizedDescriptionKey :
			NSLocalizedString(@"No native credential store is available on this platform.", @"Error when a native credential provider is absent."),
		MADCredentialProviderReasonErrorKey : reason,
	}];
}

@implementation MADUnavailableCredentialProvider

- (instancetype)init {
	if (self = [super init]) {
#if defined(__linux__) && !defined(__APPLE__)
		_reason = @"libsecret_absent";
#else
		_reason = @"no_native_provider";
#endif
	}
	return self;
}

- (NSString *)providerName {
	return @"unavailable";
}

- (BOOL)isAvailable {
	return NO;
}

- (NSString *)unavailableReason {
	return self.reason;
}

- (NSDictionary<NSString *, id> *)capabilities {
	return @{
		MADCredentialProviderCapabilitySilentReads : @NO,
		MADCredentialProviderCapabilityNative : @NO,
		MADCredentialProviderCapabilityScope : @"user",
	};
}

- (BOOL)storeSecret:(MADCredentialSecret *)secret
		 forProfile:(MADCredentialProfile *)profile
			  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (secret == nil || profile == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADUnavailableCredentialProvider storeSecret:forProfile:error:] received nil."];
	}
	if (error) {
		*error = MADUnavailableError(self.reason);
	}
	return NO;
}

- (MADCredentialSecret *)secretForProfile:(MADCredentialProfile *)profile error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (profile == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADUnavailableCredentialProvider secretForProfile:error:] received nil."];
	}
	if (error) {
		*error = MADUnavailableError(self.reason);
	}
	return nil;
}

- (BOOL)deleteSecretForProfile:(MADCredentialProfile *)profile error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (profile == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADUnavailableCredentialProvider deleteSecretForProfile:error:] received nil."];
	}
	if (error) {
		*error = MADUnavailableError(self.reason);
	}
	return NO;
}

- (BOOL)secretExistsForProfile:(MADCredentialProfile *)profile error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (profile == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADUnavailableCredentialProvider secretExistsForProfile:error:] received nil."];
	}
	if (error) {
		*error = MADUnavailableError(self.reason);
	}
	return NO;
}

@end
