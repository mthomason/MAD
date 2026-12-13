//
//  MADCredentialProvider.h
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  The credential provider contract.  A provider stores and returns secret
//  envelopes for a profile; it never sees or edits the index.  The envelope
//  itself names the profile, its version and the endpoint digest, and every
//  provider checks that identity before returning a secret.
//
//  Providers:
//
//    * Apple Keychain      MADKeychainCredentialProvider (user scope)
//    * Windows Credential  MADWindowsCredentialProvider  (user scope)
//    * service map         MADCredentialMapProvider      (service scope)
//    * unavailable         MADUnavailableCredentialProvider, used when no
//                          native provider exists (Linux without libsecret)
//
//  `-secretExistsForProfile:error:` answers presence without releasing the
//  secret.  A provider that cannot answer without unlocking returns NO and
//  fills an error with MADCredentialProviderErrorIndeterminate; a known absence
//  returns NO with no error.
//

#ifndef MADFoundation_MADCredentialProvider_h
#define MADFoundation_MADCredentialProvider_h

#import <Foundation/NSObject.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSString.h>

#import <MADFoundation/MADCredentialProfile.h>
#import <MADFoundation/MADCredentialSecret.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const MADCredentialProviderErrorDomain;

typedef NS_ENUM(NSInteger, MADCredentialProviderErrorCode) {
	MADCredentialProviderErrorUnavailable = 1,
	MADCredentialProviderErrorUnsupported,
	MADCredentialProviderErrorReadOnly,
	MADCredentialProviderErrorDenied,
	MADCredentialProviderErrorInteractionNotAllowed,
	MADCredentialProviderErrorInvalidSecret,
	MADCredentialProviderErrorSecretTooLarge,
	MADCredentialProviderErrorIndeterminate,
	MADCredentialProviderErrorProviderFailure,
};

/// Keys in the error's userInfo: a stable machine reason and a provider status
/// (an OSStatus or Windows error, when one applies).
FOUNDATION_EXPORT NSString * const MADCredentialProviderReasonErrorKey;	// NSString
FOUNDATION_EXPORT NSString * const MADCredentialProviderStatusErrorKey;	// NSNumber

/// Keys in `capabilities`.  Values: NSNumber for silentReads and native,
/// NSString ("user" or "service") for scope.
FOUNDATION_EXPORT NSString * const MADCredentialProviderCapabilitySilentReads;
FOUNDATION_EXPORT NSString * const MADCredentialProviderCapabilityNative;
FOUNDATION_EXPORT NSString * const MADCredentialProviderCapabilityScope;

@protocol MADCredentialProvider <NSObject>
@required

/// A stable machine name: "keychain", "windows-credential", "service-map",
/// "unavailable".
@property (nonatomic, copy, readonly) NSString *providerName;

/// Whether the provider can attempt an operation now.
@property (nonatomic, assign, readonly, getter=isAvailable) BOOL available;

/// A stable machine reason when `isAvailable` is NO; nil otherwise.
@property (nonatomic, copy, readonly, nullable) NSString *unavailableReason;

/// `silentReads`, `native` and `scope`, as above.
@property (nonatomic, copy, readonly) NSDictionary<NSString *, id> *capabilities;

/// Stores the envelope for the profile's current version.  A provider that
/// cannot write fills an error with MADCredentialProviderErrorReadOnly or
/// MADCredentialProviderErrorUnsupported.  The envelope must belong to the
/// profile; a mismatch is MADCredentialProviderErrorInvalidSecret.
- (BOOL)storeSecret:(nonnull MADCredentialSecret *)secret
		 forProfile:(nonnull MADCredentialProfile *)profile
			  error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Returns the envelope for the profile's current version.  A missing envelope
/// is an expected absence: nil with no error.  A stale envelope, an unreadable
/// item or an unavailable provider returns nil and fills `error`.
- (nullable MADCredentialSecret *)secretForProfile:(nonnull MADCredentialProfile *)profile
											 error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Deletes the profile's current version.  Deleting an absent envelope
/// succeeds; an unavailable or read-only provider fills `error`.
- (BOOL)deleteSecretForProfile:(nonnull MADCredentialProfile *)profile
						 error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Answers presence without releasing the secret.  See the note above about
/// an indeterminate answer.
- (BOOL)secretExistsForProfile:(nonnull MADCredentialProfile *)profile
						 error:(NSError * _Nullable __autoreleasing * _Nullable)error;

@end

/// The provider identity check: the envelope names the same profile and
/// version, carries the current endpoint digest, and the profile actually
/// takes a password.  On failure returns NO and fills `error` with
/// MADCredentialProviderErrorInvalidSecret and a stable reason.
FOUNDATION_EXPORT BOOL MADCredentialSecretMatchesProfile(MADCredentialSecret *secret,
														 MADCredentialProfile *profile,
														 NSError * _Nullable __autoreleasing * _Nullable error);

NS_ASSUME_NONNULL_END

#endif
