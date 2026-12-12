//
//  MADKeychainCredentialProvider.h
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  The Apple Keychain credential provider.  Each envelope is a generic
//  password item:
//
//    service   com.everydayapps.mad.cli (or an isolated test service)
//    account   <profileId>/<versionId>
//    data      the secret envelope JSON
//    class     kSecClassGenericPassword
//    accessible kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
//    synchronizable NO
//
//  There is no enumeration: every operation names one account.  An absent
//  item is an expected absence; a denied or interaction-not-allowed read is
//  reported as its own error.
//
//  This file is compiled only on Apple; the Linux and Windows inventories
//  exclude it.
//

#ifndef MADFoundation_MADKeychainCredentialProvider_h
#define MADFoundation_MADKeychainCredentialProvider_h

#if __APPLE__

#import <Foundation/NSObject.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSString.h>

#import <MADFoundation/MADCredentialProvider.h>

NS_ASSUME_NONNULL_BEGIN

/// The default service namespace.
FOUNDATION_EXPORT NSString * const MADKeychainCredentialService;

@interface MADKeychainCredentialProvider : NSObject <MADCredentialProvider>

@property (nonatomic, copy, readonly) NSString *service;

/// Uses MADKeychainCredentialService.
- (instancetype)init;

/// An isolated namespace, for tests.  A nil or empty service raises
/// NSInvalidArgumentException.
- (instancetype)initWithService:(nonnull NSString *)service NS_DESIGNATED_INITIALIZER;

- (instancetype)new NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END

#endif

#endif
