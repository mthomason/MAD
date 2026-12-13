//
//  MADCredentialProvider.m
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import <MADFoundation/MADCredentialProvider.h>

#import <Foundation/NSBundle.h>
#import <Foundation/NSException.h>

NSString * const MADCredentialProviderErrorDomain = @"com.everydayapps.mad.credential.provider";

NSString * const MADCredentialProviderReasonErrorKey = @"MADCredentialProviderReason";
NSString * const MADCredentialProviderStatusErrorKey = @"MADCredentialProviderStatus";

NSString * const MADCredentialProviderCapabilitySilentReads = @"silentReads";
NSString * const MADCredentialProviderCapabilityNative = @"native";
NSString * const MADCredentialProviderCapabilityScope = @"scope";

BOOL MADCredentialSecretMatchesProfile(MADCredentialSecret *secret,
									   MADCredentialProfile *profile,
									   NSError **error) {
	if (secret == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"MADCredentialSecretMatchesProfile received a nil secret."];
	}
	if (profile == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"MADCredentialSecretMatchesProfile received a nil profile."];
	}
	if (![profile.auth isEqualToString:MADEndpointAuthPassword]) {
		if (error) {
			*error = [NSError errorWithDomain:MADCredentialProviderErrorDomain
										 code:MADCredentialProviderErrorUnsupported
									 userInfo:@{
				NSLocalizedDescriptionKey : NSLocalizedString(@"The credential profile does not take a password.", @"Error when a password secret is checked against a passwordless profile."),
				MADCredentialProviderReasonErrorKey : @"profile_auth_is_none",
			}];
		}
		return NO;
	}
	NSString *reason = nil;
	if (![secret.profileId isEqualToString:profile.identifier]) {
		reason = @"profile_id_mismatch";
	} else if (![secret.versionId isEqualToString:profile.versionId]) {
		reason = @"version_mismatch";
	} else if (![secret.endpointSha256 isEqualToString:[profile.endpoint endpointSHA256]]) {
		reason = @"endpoint_mismatch";
	}
	if (reason != nil) {
		if (error) {
			*error = [NSError errorWithDomain:MADCredentialProviderErrorDomain
										 code:MADCredentialProviderErrorInvalidSecret
									 userInfo:@{
				NSLocalizedDescriptionKey :
					NSLocalizedString(@"The stored secret does not belong to this profile version.", @"Error when a secret fails profile, version or endpoint matching."),
				MADCredentialProviderReasonErrorKey : reason,
			}];
		}
		return NO;
	}
	return YES;
}
