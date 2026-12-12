//
//  MADCredentialMapProvider.h
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  The service-map provider: an operator-controlled directory of secret
//  envelope files.  Each service-scope profile names exactly one opaque file
//  name (`secretRef`, `[A-Za-z0-9_-]{1,128}`); the provider reads that file.
//
//  The provider is deliberately read-only.  It validates the directory and
//  every file: no symlinks, a regular file, at most 64 KiB, private
//  permissions (no group or other bits) and the effective user as owner on
//  Unix.  The directory is never scanned.
//
//  The directory is explicit (`initWithIndex:credentialDirectory:`).  The
//  systemd convenience reads `CREDENTIALS_DIRECTORY` from the process
//  environment, requires it to be set and absolute, and does not scan.
//

#ifndef MADFoundation_MADCredentialMapProvider_h
#define MADFoundation_MADCredentialMapProvider_h

#import <Foundation/NSObject.h>
#import <Foundation/NSArray.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSString.h>

#import <MADFoundation/MADCredentialIndex.h>
#import <MADFoundation/MADCredentialProvider.h>

NS_ASSUME_NONNULL_BEGIN

@interface MADCredentialMapProvider : NSObject <MADCredentialProvider>

@property (nonatomic, strong, readonly) MADCredentialIndex *index;
@property (nonatomic, copy, readonly) NSString *credentialDirectory;

/// Nil `index` or `credentialDirectory` raises NSInvalidArgumentException.
- (instancetype)initWithIndex:(nonnull MADCredentialIndex *)index
		  credentialDirectory:(nonnull NSString *)credentialDirectory NS_DESIGNATED_INITIALIZER;

/// Reads `CREDENTIALS_DIRECTORY`.  Returns nil and fills `error` when the
/// variable is unset or its value is not absolute.  The directory is not
/// required to exist yet and is never scanned.
- (nullable instancetype)initWithIndex:(nonnull MADCredentialIndex *)index
	systemdCredentialsDirectoryWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;

- (instancetype)init NS_UNAVAILABLE;
- (instancetype)new NS_UNAVAILABLE;

/// The raw `CREDENTIALS_DIRECTORY` value, or nil when unset or empty.
+ (nullable NSString *)systemdCredentialsDirectory;

@end

NS_ASSUME_NONNULL_END

#endif
