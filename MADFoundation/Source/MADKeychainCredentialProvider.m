//
//  MADKeychainCredentialProvider.m
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if __APPLE__

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import <MADFoundation/MADKeychainCredentialProvider.h>

#import <Foundation/NSException.h>

#import <Security/SecItem.h>

NSString * const MADKeychainCredentialService = @"com.everydayapps.mad.cli";

static NSError *MADKeychainError(MADCredentialProviderErrorCode code,
								 NSString *reason,
								 NSString *message,
								 OSStatus status) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = message;
	if (reason.length > 0) {
		userInfo[MADCredentialProviderReasonErrorKey] = reason;
	}
	userInfo[MADCredentialProviderStatusErrorKey] = @(status);
	return [NSError errorWithDomain:MADCredentialProviderErrorDomain code:code userInfo:userInfo];
}

@interface MADKeychainCredentialProvider ()
@property (nonatomic, copy, readwrite) NSString *service;
@end

@implementation MADKeychainCredentialProvider

- (instancetype)init {
	return [self initWithService:MADKeychainCredentialService];
}

- (instancetype)initWithService:(NSString *)service {
	if (service == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADKeychainCredentialProvider initWithService:] received nil."];
	}
	if (service.length == 0) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADKeychainCredentialProvider initWithService:] received an empty service."];
	}
	if (self = [super init]) {
		_service = [service copy];
	}
	return self;
}

- (NSString *)providerName {
	return @"keychain";
}

- (BOOL)isAvailable {
	return YES;
}

- (NSString *)unavailableReason {
	return nil;
}

- (NSDictionary<NSString *, id> *)capabilities {
	return @{
		MADCredentialProviderCapabilitySilentReads : @YES,
		MADCredentialProviderCapabilityNative : @YES,
		MADCredentialProviderCapabilityScope : @"user",
	};
}

- (NSString *)accountForProfile:(MADCredentialProfile *)profile {
	return [NSString stringWithFormat:@"%@/%@", profile.identifier, profile.versionId];
}

- (NSDictionary *)baseQueryForProfile:(MADCredentialProfile *)profile {
	return @{
		(__bridge id)kSecClass : (__bridge id)kSecClassGenericPassword,
		(__bridge id)kSecAttrService : self.service,
		(__bridge id)kSecAttrAccount : [self accountForProfile:profile],
		(__bridge id)kSecAttrSynchronizable : @NO,
	};
}

- (NSError *)errorForStatus:(OSStatus)status operation:(NSString *)operation {
	if (status == errSecInteractionNotAllowed) {
		return MADKeychainError(MADCredentialProviderErrorInteractionNotAllowed,
								@"interaction_not_allowed",
								[NSString stringWithFormat:
								 @"The Keychain refused %@ while the device was locked or user interaction was disabled.",
								 operation], status);
	}
	if (status == errSecAuthFailed || status == errSecUserCanceled
		|| status == errSecNoAccessForItem || status == errSecInsufficientClientID) {
		return MADKeychainError(MADCredentialProviderErrorDenied,
								@"denied",
								[NSString stringWithFormat:@"The Keychain denied %@.", operation], status);
	}
	return MADKeychainError(MADCredentialProviderErrorProviderFailure,
							@"keychain_failure",
							[NSString stringWithFormat:@"The Keychain could not complete %@ (status %d).",
							 operation, (int)status], status);
}

- (BOOL)storeSecret:(MADCredentialSecret *)secret
		 forProfile:(MADCredentialProfile *)profile
			  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (secret == nil || profile == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADKeychainCredentialProvider storeSecret:forProfile:error:] received nil."];
	}
	if (!MADCredentialSecretMatchesProfile(secret, profile, error)) {
		return NO;
	}
	NSData *data = [secret envelopeDataWithError:error];
	if (data == nil) {
		return NO;
	}
	NSMutableDictionary *item = [[self baseQueryForProfile:profile] mutableCopy];
	item[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
	item[(__bridge id)kSecValueData] = data;
	OSStatus status = SecItemAdd((__bridge CFDictionaryRef)item, NULL);
	if (status == errSecDuplicateItem) {
		NSDictionary *changes = @{ (__bridge id)kSecValueData : data };
		status = SecItemUpdate((__bridge CFDictionaryRef)[self baseQueryForProfile:profile],
							   (__bridge CFDictionaryRef)changes);
	}
	if (status != errSecSuccess) {
		if (error) {
			*error = [self errorForStatus:status operation:@"the credential write"];
		}
		return NO;
	}
	return YES;
}

- (MADCredentialSecret *)secretForProfile:(MADCredentialProfile *)profile error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (profile == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADKeychainCredentialProvider secretForProfile:error:] received nil."];
	}
	NSMutableDictionary *query = [[self baseQueryForProfile:profile] mutableCopy];
	query[(__bridge id)kSecReturnData] = @YES;
	query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
	CFTypeRef result = NULL;
	OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
	if (status == errSecItemNotFound) {
		return nil;
	}
	if (status != errSecSuccess) {
		if (error) {
			*error = [self errorForStatus:status operation:@"the credential read"];
		}
		return nil;
	}
	NSData *data = result != NULL ? (__bridge_transfer NSData *)result : nil;
	if (![data isKindOfClass:[NSData class]]) {
		if (error) {
			*error = MADKeychainError(MADCredentialProviderErrorInvalidSecret,
									  @"secret_item_malformed",
									  @"The Keychain item does not hold credential data.", errSecSuccess);
		}
		return nil;
	}
	NSError *decodeError = nil;
	MADCredentialSecret *secret = [MADCredentialSecret secretWithEnvelopeData:data error:&decodeError];
	if (secret == nil) {
		if (error) {
			NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
			userInfo[NSLocalizedDescriptionKey] = @"The Keychain item is not a valid secret envelope.";
			userInfo[MADCredentialProviderReasonErrorKey] = @"secret_envelope_invalid";
			if (decodeError != nil) {
				userInfo[NSUnderlyingErrorKey] = decodeError;
			}
			*error = [NSError errorWithDomain:MADCredentialProviderErrorDomain
										 code:MADCredentialProviderErrorInvalidSecret
									 userInfo:userInfo];
		}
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
					format:@"-[MADKeychainCredentialProvider deleteSecretForProfile:error:] received nil."];
	}
	OSStatus status = SecItemDelete((__bridge CFDictionaryRef)[self baseQueryForProfile:profile]);
	if (status == errSecSuccess || status == errSecItemNotFound) {
		return YES;
	}
	if (error) {
		*error = [self errorForStatus:status operation:@"the credential delete"];
	}
	return NO;
}

- (BOOL)secretExistsForProfile:(MADCredentialProfile *)profile error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (profile == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADKeychainCredentialProvider secretExistsForProfile:error:] received nil."];
	}
	// Attributes only: the secret data is never requested, so this does not
	// release the credential.
	NSMutableDictionary *query = [[self baseQueryForProfile:profile] mutableCopy];
	query[(__bridge id)kSecReturnAttributes] = @YES;
	query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
	CFTypeRef result = NULL;
	OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
	if (result != NULL) {
		CFRelease(result);
	}
	if (status == errSecSuccess) {
		return YES;
	}
	if (status == errSecItemNotFound) {
		return NO;
	}
	if (error) {
		NSError *failure = [self errorForStatus:status operation:@"the credential presence check"];
		if (failure.code == MADCredentialProviderErrorDenied
			|| failure.code == MADCredentialProviderErrorInteractionNotAllowed) {
			// Presence cannot be determined without unlocking.
			NSMutableDictionary *userInfo = [failure.userInfo mutableCopy];
			userInfo[NSLocalizedDescriptionKey] =
				@"Whether the Keychain holds this credential cannot be determined without unlocking.";
			*error = [NSError errorWithDomain:MADCredentialProviderErrorDomain
										 code:MADCredentialProviderErrorIndeterminate
									 userInfo:userInfo];
		} else {
			*error = failure;
		}
	}
	return NO;
}

@end

#endif
