//
//  MADCredentialProfile.h
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  One credential profile in the version-2 credential index.  A profile is the
//  immutable identity of a credential: a random identifier, a display label, a
//  version identifier that changes on rotation, the normalized endpoint, the
//  authentication kind and, for a service-scope map, the opaque file name that
//  holds the secret envelope.
//
//  The profile never contains a secret.  The secret is a separate envelope,
//  stored by a provider and addressed by `identifier` and `versionId`.
//

#ifndef MADFoundation_MADCredentialProfile_h
#define MADFoundation_MADCredentialProfile_h

#import <Foundation/NSObject.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSString.h>

#import <MADFoundation/MADEndpointDescriptor.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const MADCredentialProfileErrorDomain;

typedef NS_ENUM(NSInteger, MADCredentialProfileErrorCode) {
	MADCredentialProfileErrorInvalidJSON = 1,
	MADCredentialProfileErrorMissingField,
	MADCredentialProfileErrorUnknownField,
	MADCredentialProfileErrorInvalidField,
	MADCredentialProfileErrorAuthMismatch,
	MADCredentialProfileErrorInvalidSecretRef,
};

/// Keys in the error's userInfo: the offending field, and the profile
/// identifier when it is known.
FOUNDATION_EXPORT NSString * const MADCredentialProfileFieldErrorKey;		// NSString
FOUNDATION_EXPORT NSString * const MADCredentialProfileIdentifierErrorKey;	// NSString

@interface MADCredentialProfile : NSObject <NSCopying>

@property (nonatomic, copy, readonly) NSString *identifier;	// stable, immutable
@property (nonatomic, copy, readonly) NSString *label;		// display only, unique in the index
@property (nonatomic, copy, readonly) NSString *versionId;	// changes on rotation
@property (nonatomic, assign, readonly, getter=isEnabled) BOOL enabled;
@property (nonatomic, copy, readonly) NSString *auth;		// password | none; equals endpoint.auth
@property (nonatomic, strong, readonly) MADEndpointDescriptor *endpoint;
@property (nonatomic, copy, readonly, nullable) NSString *secretRef;	// service scope only

/// Validates every field.  An invalid value returns nil and fills `error`;
/// `error` may be NULL.  A nil identifier, label, versionId, auth or endpoint
/// is a programmer error and raises NSInvalidArgumentException.
+ (nullable instancetype)profileWithIdentifier:(nonnull NSString *)identifier
										 label:(nonnull NSString *)label
									 versionId:(nonnull NSString *)versionId
									   enabled:(BOOL)enabled
										  auth:(nonnull NSString *)auth
									  endpoint:(nonnull MADEndpointDescriptor *)endpoint
									 secretRef:(nullable NSString *)secretRef
										 error:(NSError * _Nullable __autoreleasing * _Nullable)error;

- (instancetype)init NS_UNAVAILABLE;
- (instancetype)new NS_UNAVAILABLE;

/// Rotation: a copy with a new version identifier.
- (nullable instancetype)profileWithVersionId:(nonnull NSString *)versionId
										error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// A copy with the enabled flag changed.
- (nonnull instancetype)profileWithEnabled:(BOOL)enabled;

/// The strict JSON shape.
- (nonnull NSDictionary<NSString *, id> *)portableDictionary;

/// Strict decode: unknown, missing or mistyped fields are rejected.
+ (nullable instancetype)profileWithPortableDictionary:(nonnull NSDictionary<NSString *, id> *)dictionary
												 error:(NSError * _Nullable __autoreleasing * _Nullable)error;

@end

NS_ASSUME_NONNULL_END

#endif
