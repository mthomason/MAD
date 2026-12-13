//
//  MADUnavailableCredentialProvider.h
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  A provider that reports, with a stable reason, that no native credential
//  store is compiled.  The CLI uses it when a platform has no provider:
//  "libsecret_absent" on Linux, "no_native_provider" elsewhere.  One-use
//  credentials and service maps still work; nothing here stores anything.
//

#ifndef MADFoundation_MADUnavailableCredentialProvider_h
#define MADFoundation_MADUnavailableCredentialProvider_h

#import <Foundation/NSObject.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSString.h>

#import <MADFoundation/MADCredentialProvider.h>

NS_ASSUME_NONNULL_BEGIN

@interface MADUnavailableCredentialProvider : NSObject <MADCredentialProvider>

/// The stable reason a store is unavailable: "libsecret_absent" on Linux and
/// "no_native_provider" elsewhere.
@property (nonatomic, copy, readonly) NSString *reason;

@end

NS_ASSUME_NONNULL_END

#endif
