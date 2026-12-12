//
//  MADCredentialBinding.h
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  One binding in the version-2 credential index: the store scope, the
//  canonical absolute path, the source key inside that store, the endpoint the
//  source had when the binding was written, and the profile that answers for
//  it.
//
//  A binding is selected only when the kind, the canonical path and the source
//  key all match.  The expected endpoint is compared with the effective
//  endpoint before any secret is released; a mismatch fails closed.
//

#ifndef MADFoundation_MADCredentialBinding_h
#define MADFoundation_MADCredentialBinding_h

#import <Foundation/NSObject.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSString.h>

#import <MADFoundation/MADEndpointDescriptor.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const MADCredentialBindingErrorDomain;

typedef NS_ENUM(NSInteger, MADCredentialBindingErrorCode) {
	MADCredentialBindingErrorInvalidJSON = 1,
	MADCredentialBindingErrorMissingField,
	MADCredentialBindingErrorUnknownField,
	MADCredentialBindingErrorInvalidKind,
	MADCredentialBindingErrorInvalidPath,
	MADCredentialBindingErrorInvalidSourceKey,
	MADCredentialBindingErrorInvalidProfileIdentifier,
	MADCredentialBindingErrorInvalidDefinitionDigest,
	MADCredentialBindingErrorInvalidFieldType,
};

FOUNDATION_EXPORT NSString * const MADCredentialBindingFieldErrorKey;	// NSString
FOUNDATION_EXPORT NSString * const MADCredentialBindingKeyErrorKey;		// NSString

/// `sources` binds a standalone source name; `document` binds a `.mad`
/// document's leaf, keyed by the positive query identifier.
typedef NS_ENUM(NSInteger, MADCredentialBindingKind) {
	MADCredentialBindingKindSources = 0,
	MADCredentialBindingKindDocument = 1,
};

FOUNDATION_EXPORT NSString *MADCredentialBindingKindString(MADCredentialBindingKind kind);
FOUNDATION_EXPORT BOOL MADCredentialBindingKindFromString(NSString *value, MADCredentialBindingKind *kind);

@interface MADCredentialBinding : NSObject <NSCopying>

@property (nonatomic, assign, readonly) MADCredentialBindingKind kind;
@property (nonatomic, copy, readonly) NSString *canonicalPath;
/// NSString for `sources`, positive NSNumber for `document`.
@property (nonatomic, copy, readonly) id sourceKey;
@property (nonatomic, strong, readonly) MADEndpointDescriptor *expectedEndpoint;
@property (nonatomic, copy, readonly) NSString *profileId;
@property (nonatomic, copy, readonly, nullable) NSString *definitionSha256;

/// Validates every field.  Nil required arguments are programmer errors and
/// raise NSInvalidArgumentException.  A malformed value returns nil and fills
/// `error`; `error` may be NULL.
+ (nullable instancetype)bindingWithKind:(MADCredentialBindingKind)kind
						   canonicalPath:(nonnull NSString *)canonicalPath
							   sourceKey:(nonnull id)sourceKey
						expectedEndpoint:(nonnull MADEndpointDescriptor *)expectedEndpoint
							   profileId:(nonnull NSString *)profileId
						definitionSha256:(nullable NSString *)definitionSha256
								   error:(NSError * _Nullable __autoreleasing * _Nullable)error;

- (instancetype)init NS_UNAVAILABLE;
- (instancetype)new NS_UNAVAILABLE;

/// The index's lookup key: kind, canonical path and source key joined by 0x1f.
- (nonnull NSString *)bindingKey;

/// The same key without a binding object; `canonicalPath` must already be
/// canonical.
+ (nonnull NSString *)bindingKeyForKind:(MADCredentialBindingKind)kind
						  canonicalPath:(nonnull NSString *)canonicalPath
							  sourceKey:(nonnull id)sourceKey;

/// Syntactic canonicalization of an absolute path: whitespace trimmed,
/// separators collapsed to `/`, `.` components removed, `..` and a trailing
/// separator rejected.  The file system (and symlinks) are not consulted; a
/// caller resolving a URL does that first.
+ (nullable NSString *)canonicalPathForPath:(nonnull NSString *)path
									  error:(NSError * _Nullable __autoreleasing * _Nullable)error;

- (nonnull NSDictionary<NSString *, id> *)portableDictionary;

/// Strict decode: unknown, missing or mistyped fields are rejected.
+ (nullable instancetype)bindingWithPortableDictionary:(nonnull NSDictionary<NSString *, id> *)dictionary
												 error:(NSError * _Nullable __autoreleasing * _Nullable)error;

@end

NS_ASSUME_NONNULL_END

#endif
