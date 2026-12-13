//
//  MADCredentialIndex.h
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  The version-2 credential index: a scope, a monotonically increasing
//  revision, the profiles, and the bindings that attach a profile to one
//  source.  The index never carries a secret; the provider does.
//
//  The JSON shape is strict:
//
//    {"version":2,"revision":3,"scope":"user",
//     "profiles":[...],"bindings":[...]}
//
//  Unknown fields, duplicate identifiers, duplicate labels, duplicate binding
//  keys and bindings that name a missing profile are rejected.  A `user`
//  index may not name `secretRef`; a `service` index requires one valid file
//  name for every password profile.  (An auth-none profile takes no secret,
//  so it cannot and need not name one.)
//
//  Instances are immutable.  Every mutation helper returns a new index whose
//  revision is one higher, so a caller never edits an index it has already
//  stored or compared.
//

#ifndef MADFoundation_MADCredentialIndex_h
#define MADFoundation_MADCredentialIndex_h

#import <Foundation/NSObject.h>
#import <Foundation/NSArray.h>
#import <Foundation/NSData.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSString.h>

#import <MADFoundation/MADCredentialBinding.h>
#import <MADFoundation/MADCredentialProfile.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const MADCredentialIndexErrorDomain;

typedef NS_ENUM(NSInteger, MADCredentialIndexErrorCode) {
	MADCredentialIndexErrorInvalidJSON = 1,
	MADCredentialIndexErrorUnsupportedVersion,
	MADCredentialIndexErrorInvalidField,
	MADCredentialIndexErrorDuplicateProfileIdentifier,
	MADCredentialIndexErrorDuplicateProfileLabel,
	MADCredentialIndexErrorDuplicateBinding,
	MADCredentialIndexErrorDanglingProfileReference,
	MADCredentialIndexErrorLimitExceeded,
	MADCredentialIndexErrorServiceScopeSecretRef,
	MADCredentialIndexErrorProfileNotFound,
	MADCredentialIndexErrorBindingNotFound,
	MADCredentialIndexErrorEndpointMismatch,
};

FOUNDATION_EXPORT NSString * const MADCredentialIndexFieldErrorKey;	// NSString
FOUNDATION_EXPORT NSString * const MADCredentialIndexObjectErrorKey;	// NSString

typedef NS_ENUM(NSInteger, MADCredentialIndexScope) {
	MADCredentialIndexScopeUser = 0,
	MADCredentialIndexScopeService = 1,
};

FOUNDATION_EXPORT NSString *MADCredentialIndexScopeString(MADCredentialIndexScope scope);
FOUNDATION_EXPORT BOOL MADCredentialIndexScopeFromString(NSString *value, MADCredentialIndexScope *scope);

FOUNDATION_EXPORT const NSUInteger MADCredentialIndexCurrentVersion;	// 2
FOUNDATION_EXPORT const NSUInteger MADCredentialIndexMaximumBindings;	// 4096
FOUNDATION_EXPORT const NSUInteger MADCredentialIndexMaximumBytes;		// 4 MiB

@interface MADCredentialIndex : NSObject <NSCopying>

@property (nonatomic, assign, readonly) NSUInteger version;	 // always 2
@property (nonatomic, assign, readonly) NSUInteger revision;
@property (nonatomic, assign, readonly) MADCredentialIndexScope scope;
@property (nonatomic, copy, readonly) NSArray<MADCredentialProfile *> *profiles;
@property (nonatomic, copy, readonly) NSArray<MADCredentialBinding *> *bindings;

/// A valid empty index at revision zero.
+ (nonnull instancetype)emptyIndexWithScope:(MADCredentialIndexScope)scope;

/// Validates the whole index.  Nil array elements, duplicate identifiers or
/// labels, duplicate binding keys, dangling profile references, a service
/// index missing a secret reference, or more than 4096 bindings return nil and
/// fill `error`.  Nil arrays are programmer errors and raise.
+ (nullable instancetype)indexWithScope:(MADCredentialIndexScope)scope
							   revision:(NSUInteger)revision
							   profiles:(nonnull NSArray<MADCredentialProfile *> *)profiles
							   bindings:(nonnull NSArray<MADCredentialBinding *> *)bindings
								  error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Strict JSON decode.  A missing or malformed index returns nil and fills
/// `error`; a file over 4 MiB is a limit error.
+ (nullable instancetype)indexWithData:(nonnull NSData *)data
								 error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// The compact JSON encoding.
- (nullable NSData *)indexDataWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;

- (instancetype)init NS_UNAVAILABLE;
- (instancetype)new NS_UNAVAILABLE;

#pragma mark - Lookup

- (nullable MADCredentialProfile *)profileForIdentifier:(nonnull NSString *)identifier;
- (nullable MADCredentialProfile *)profileForLabel:(nonnull NSString *)label;
- (nullable MADCredentialBinding *)bindingForKey:(nonnull NSString *)key;
- (nullable MADCredentialBinding *)bindingForKind:(MADCredentialBindingKind)kind
									canonicalPath:(nonnull NSString *)canonicalPath
										sourceKey:(nonnull id)sourceKey;
- (nonnull NSArray<MADCredentialBinding *> *)bindingsForProfileIdentifier:(nonnull NSString *)identifier;

#pragma mark - Mutations

- (nullable instancetype)indexByAddingProfile:(nonnull MADCredentialProfile *)profile
										error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Deletes the profile and every binding that references it.
- (nullable instancetype)indexByDeletingProfileWithIdentifier:(nonnull NSString *)identifier
														error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Adds a binding, or replaces the one with the same kind, path and source
/// key.  The binding's expected endpoint must equal its profile's endpoint.
- (nullable instancetype)indexByLinkingBinding:(nonnull MADCredentialBinding *)binding
										 error:(NSError * _Nullable __autoreleasing * _Nullable)error;

- (nullable instancetype)indexByRemovingBindingForKey:(nonnull NSString *)key
												error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Rotation: replaces the profile's version identifier.
- (nullable instancetype)indexByRotatingProfileWithIdentifier:(nonnull NSString *)identifier
													versionId:(nonnull NSString *)versionId
														error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Enables or disables a profile.  Setting the value it already has returns
/// the receiver unchanged.
- (nullable instancetype)indexBySettingProfileWithIdentifier:(nonnull NSString *)identifier
													 enabled:(BOOL)enabled
													   error:(NSError * _Nullable __autoreleasing * _Nullable)error;

@end

NS_ASSUME_NONNULL_END

#endif
