//
//  MADCredentialSecret.h
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  The version-1 secret envelope.  A provider stores these bytes, never a
//  profile: the envelope names the profile and version it belongs to and
//  repeats the endpoint digest, so a stale or misdelivered secret is rejected
//  before it is used.
//
//  The envelope is compact UTF-8 JSON:
//
//    {"version":1,"profileId":"...","versionId":"...",
//     "endpointSha256":"...","user":"...","password":"..."}
//
//  Decoding is strict: unknown fields, missing fields, wrong types, an
//  unsupported version and trailing data are all rejected.
//

#ifndef MADFoundation_MADCredentialSecret_h
#define MADFoundation_MADCredentialSecret_h

#import <Foundation/NSObject.h>
#import <Foundation/NSData.h>
#import <Foundation/NSError.h>
#import <Foundation/NSString.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const MADCredentialSecretErrorDomain;

typedef NS_ENUM(NSInteger, MADCredentialSecretErrorCode) {
	MADCredentialSecretErrorInvalidJSON = 1,
	MADCredentialSecretErrorUnsupportedVersion,
	MADCredentialSecretErrorMissingField,
	MADCredentialSecretErrorUnknownField,
	MADCredentialSecretErrorInvalidField,
};

FOUNDATION_EXPORT NSString * const MADCredentialSecretFieldErrorKey;	// NSString
FOUNDATION_EXPORT NSString * const MADCredentialSecretVersionErrorKey;	// NSNumber

/// The only envelope version this engine writes or reads.
FOUNDATION_EXPORT const NSInteger MADCredentialSecretEnvelopeVersion;

@interface MADCredentialSecret : NSObject <NSCopying>

@property (nonatomic, assign, readonly) NSInteger version;	// always 1
@property (nonatomic, copy, readonly) NSString *profileId;
@property (nonatomic, copy, readonly) NSString *versionId;
@property (nonatomic, copy, readonly) NSString *endpointSha256;	// lowercase hex, 64 characters
@property (nonatomic, copy, readonly) NSString *user;
@property (nonatomic, copy, readonly) NSString *password;

/// Validates every field.  A nil required argument is a programmer error and
/// raises NSInvalidArgumentException.  A malformed value returns nil and fills
/// `error`; `error` may be NULL.
+ (nullable instancetype)secretWithProfileId:(nonnull NSString *)profileId
								   versionId:(nonnull NSString *)versionId
							  endpointSha256:(nonnull NSString *)endpointSha256
										user:(nonnull NSString *)user
									password:(nonnull NSString *)password
									   error:(NSError * _Nullable __autoreleasing * _Nullable)error;

- (instancetype)init NS_UNAVAILABLE;
- (instancetype)new NS_UNAVAILABLE;

/// Compact UTF-8 JSON.  Returns nil and fills `error` if serialization fails.
- (nullable NSData *)envelopeDataWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Strict decode of one envelope.  A nil data argument is a programmer error
/// and raises NSInvalidArgumentException.
+ (nullable instancetype)secretWithEnvelopeData:(nonnull NSData *)data
										  error:(NSError * _Nullable __autoreleasing * _Nullable)error;

@end

NS_ASSUME_NONNULL_END

#endif
