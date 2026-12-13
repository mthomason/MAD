//
//  MADWindowsCredentialProvider.m
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Win32 Credential Manager.  See the header for the target shape.  The
//  encoded envelope is limited to CRED_MAX_CREDENTIAL_BLOB_SIZE (2,560 bytes)
//  before CredWriteW is called.
//
//  Link requirement: advapi32.lib (CredReadW, CredWriteW, CredDeleteW).
//

#if defined(_WIN32)

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import <MADFoundation/MADWindowsCredentialProvider.h>

#import <Foundation/NSData.h>
#import <Foundation/NSException.h>

#include <windows.h>
#include <wincred.h>

#include <stdlib.h>
#include <string.h>

static NSString * const MADWindowsCredentialUserName = @"MAD";

static NSError *MADWindowsError(MADCredentialProviderErrorCode code,
								NSString *reason,
								NSString *message,
								DWORD status) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = message;
	if (reason.length > 0) {
		userInfo[MADCredentialProviderReasonErrorKey] = reason;
	}
	userInfo[MADCredentialProviderStatusErrorKey] = @(status);
	return [NSError errorWithDomain:MADCredentialProviderErrorDomain code:code userInfo:userInfo];
}

static wchar_t *MADWindowsCopyWide(NSString *string) {
	const char *utf8 = string.UTF8String;
	if (utf8 == NULL) {
		return NULL;
	}
	int count = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (count <= 0) {
		return NULL;
	}
	wchar_t *buffer = (wchar_t *)malloc(sizeof(wchar_t) * (size_t)count);
	if (buffer == NULL) {
		return NULL;
	}
	if (MultiByteToWideChar(CP_UTF8, 0, utf8, -1, buffer, count) <= 0) {
		free(buffer);
		return NULL;
	}
	return buffer;
}

static NSString *MADWindowsTargetForProfile(MADCredentialProfile *profile) {
	return [NSString stringWithFormat:@"MAD/v2/%@/%@", profile.identifier, profile.versionId];
}

@implementation MADWindowsCredentialProvider

- (instancetype)init {
	return [super init];
}

- (NSString *)providerName {
	return @"windows-credential";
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

- (NSError *)errorForWindowsStatus:(DWORD)status operation:(NSString *)operation {
	if (status == ERROR_ACCESS_DENIED) {
		return MADWindowsError(MADCredentialProviderErrorDenied, @"access_denied",
							   [NSString stringWithFormat:
								@"Windows denied %@ for the credential.", operation], status);
	}
	return MADWindowsError(MADCredentialProviderErrorProviderFailure, @"windows_credential_failure",
						   [NSString stringWithFormat:
							@"The Windows credential store could not complete %@ (error %lu).",
							operation, (unsigned long)status], status);
}

- (BOOL)storeSecret:(MADCredentialSecret *)secret
		 forProfile:(MADCredentialProfile *)profile
			  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (secret == nil || profile == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADWindowsCredentialProvider storeSecret:forProfile:error:] received nil."];
	}
	if (!MADCredentialSecretMatchesProfile(secret, profile, error)) {
		return NO;
	}
	NSData *data = [secret envelopeDataWithError:error];
	if (data == nil) {
		return NO;
	}
	if (data.length > (NSUInteger)CRED_MAX_CREDENTIAL_BLOB_SIZE) {
		if (error) {
			*error = MADWindowsError(MADCredentialProviderErrorSecretTooLarge,
									 @"secret_too_large",
									 [NSString stringWithFormat:
									  @"The credential envelope is %lu bytes; the Windows limit is %d.",
									  (unsigned long)data.length,
									  (int)CRED_MAX_CREDENTIAL_BLOB_SIZE], 0);
		}
		return NO;
	}
	NSString *target = MADWindowsTargetForProfile(profile);
	wchar_t *targetWide = MADWindowsCopyWide(target);
	wchar_t *userWide = MADWindowsCopyWide(MADWindowsCredentialUserName);
	if (targetWide == NULL || userWide == NULL) {
		free(targetWide);
		free(userWide);
		if (error) {
			*error = MADWindowsError(MADCredentialProviderErrorProviderFailure,
									 @"target_encoding_failed",
									 @"The Windows credential target could not be encoded.", 0);
		}
		return NO;
	}

	NSMutableData *blob = [data mutableCopy];
	CREDENTIALW credential;
	memset(&credential, 0, sizeof(credential));
	credential.Flags = 0;
	credential.Type = CRED_TYPE_GENERIC;
	credential.TargetName = targetWide;
	credential.Comment = NULL;
	credential.CredentialBlobSize = (DWORD)blob.length;
	credential.CredentialBlob = (LPBYTE)blob.mutableBytes;
	credential.Persist = CRED_PERSIST_LOCAL_MACHINE;
	credential.AttributeCount = 0;
	credential.Attributes = NULL;
	credential.TargetAlias = NULL;
	credential.UserName = userWide;

	BOOL written = CredWriteW(&credential, 0);
	DWORD status = written ? 0 : GetLastError();
	SecureZeroMemory(blob.mutableBytes, blob.length);
	free(targetWide);
	free(userWide);
	if (!written) {
		if (error) {
			*error = [self errorForWindowsStatus:status operation:@"the credential write"];
		}
		return NO;
	}
	return YES;
}

- (MADCredentialSecret *)secretForProfile:(MADCredentialProfile *)profile error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (profile == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADWindowsCredentialProvider secretForProfile:error:] received nil."];
	}
	NSString *target = MADWindowsTargetForProfile(profile);
	wchar_t *targetWide = MADWindowsCopyWide(target);
	if (targetWide == NULL) {
		if (error) {
			*error = MADWindowsError(MADCredentialProviderErrorProviderFailure,
									 @"target_encoding_failed",
									 @"The Windows credential target could not be encoded.", 0);
		}
		return nil;
	}
	PCREDENTIALW credential = NULL;
	BOOL read = CredReadW(targetWide, CRED_TYPE_GENERIC, 0, &credential);
	DWORD status = read ? 0 : GetLastError();
	free(targetWide);
	if (!read) {
		if (status == ERROR_NOT_FOUND) {
			return nil;
		}
		if (error) {
			*error = [self errorForWindowsStatus:status operation:@"the credential read"];
		}
		return nil;
	}

	NSData *data = [NSData dataWithBytes:credential->CredentialBlob
								  length:credential->CredentialBlobSize];
	if (credential->CredentialBlob != NULL) {
		SecureZeroMemory(credential->CredentialBlob, credential->CredentialBlobSize);
	}
	CredFree(credential);
	if (data == nil) {
		if (error) {
			*error = MADWindowsError(MADCredentialProviderErrorInvalidSecret,
									 @"secret_item_malformed",
									 @"The Windows credential has no readable data.", 0);
		}
		return nil;
	}
	NSError *decodeError = nil;
	MADCredentialSecret *secret = [MADCredentialSecret secretWithEnvelopeData:data error:&decodeError];
	if (secret == nil) {
		if (error) {
			NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
			userInfo[NSLocalizedDescriptionKey] = @"The Windows credential is not a valid secret envelope.";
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
					format:@"-[MADWindowsCredentialProvider deleteSecretForProfile:error:] received nil."];
	}
	NSString *target = MADWindowsTargetForProfile(profile);
	wchar_t *targetWide = MADWindowsCopyWide(target);
	if (targetWide == NULL) {
		if (error) {
			*error = MADWindowsError(MADCredentialProviderErrorProviderFailure,
									 @"target_encoding_failed",
									 @"The Windows credential target could not be encoded.", 0);
		}
		return NO;
	}
	BOOL deleted = CredDeleteW(targetWide, CRED_TYPE_GENERIC, 0);
	DWORD status = deleted ? 0 : GetLastError();
	free(targetWide);
	if (deleted || status == ERROR_NOT_FOUND) {
		return YES;
	}
	if (error) {
		*error = [self errorForWindowsStatus:status operation:@"the credential delete"];
	}
	return NO;
}

- (BOOL)secretExistsForProfile:(MADCredentialProfile *)profile error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (profile == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADWindowsCredentialProvider secretExistsForProfile:error:] received nil."];
	}
	NSString *target = MADWindowsTargetForProfile(profile);
	wchar_t *targetWide = MADWindowsCopyWide(target);
	if (targetWide == NULL) {
		if (error) {
			*error = MADWindowsError(MADCredentialProviderErrorProviderFailure,
									 @"target_encoding_failed",
									 @"The Windows credential target could not be encoded.", 0);
		}
		return NO;
	}
	PCREDENTIALW credential = NULL;
	BOOL read = CredReadW(targetWide, CRED_TYPE_GENERIC, 0, &credential);
	DWORD status = read ? 0 : GetLastError();
	free(targetWide);
	if (read) {
		if (credential->CredentialBlob != NULL) {
			SecureZeroMemory(credential->CredentialBlob, credential->CredentialBlobSize);
		}
		CredFree(credential);
		return YES;
	}
	if (status == ERROR_NOT_FOUND) {
		return NO;
	}
	if (error) {
		*error = [self errorForWindowsStatus:status operation:@"the credential presence check"];
	}
	return NO;
}

@end

#endif
