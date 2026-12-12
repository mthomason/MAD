//
//  MADSHA256.h
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  A portable streaming SHA-256 (FIPS 180-4).  The credential engine uses it
//  for the endpoint digest and definition fingerprints; it is deliberately
//  self-contained so the headless engine does not link CommonCrypto or OpenSSL.
//
//  Instances are not thread-safe.  The class methods are.
//

#ifndef MADFoundation_MADSHA256_h
#define MADFoundation_MADSHA256_h

#import <Foundation/NSObject.h>
#import <Foundation/NSData.h>
#import <Foundation/NSString.h>

NS_ASSUME_NONNULL_BEGIN

@interface MADSHA256 : NSObject

/// The number of bytes fed to the receiver so far.
@property (nonatomic, assign, readonly) NSUInteger byteCount;

/// Feeds raw bytes.  `bytes` must not be NULL when `length` is greater than zero.
- (void)updateWithBytes:(nonnull const void *)bytes length:(NSUInteger)length;

/// Feeds every byte of `data`.
- (void)updateWithData:(nonnull NSData *)data;

/// Feeds the UTF-8 encoding of `string`.
- (void)updateWithString:(nonnull NSString *)string;

/// Returns the 32-byte digest of everything fed so far.  The receiver is not
/// modified, so this may be called more than once.
- (nonnull NSData *)finalizeDigest;

/// The digest of `data` in one call.
+ (nonnull NSData *)digestOfData:(nonnull NSData *)data;

/// The digest of the UTF-8 encoding of `string` in one call.
+ (nonnull NSData *)digestOfString:(nonnull NSString *)string;

/// Lowercase hexadecimal, 64 characters, for a 32-byte digest.
+ (nonnull NSString *)hexStringForDigest:(nonnull NSData *)digest;

@end

NS_ASSUME_NONNULL_END

#endif
