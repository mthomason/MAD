//
//  MADFakeCredentialProvider.h
//  MADFoundationTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  An in-memory provider for the credential-engine tests.  It implements the
//  same identity checks as the real providers and can inject an error into
//  each operation.  It never touches the Keychain.
//

#ifndef MADFoundationTests_MADFakeCredentialProvider_h
#define MADFoundationTests_MADFakeCredentialProvider_h

#import <Foundation/Foundation.h>

#import <MADFoundation/MADCredentialProvider.h>

NS_ASSUME_NONNULL_BEGIN

@interface MADFakeCredentialProvider : NSObject <MADCredentialProvider>

@property (nonatomic, copy) NSString *providerName;
@property (nonatomic, assign, getter=isAvailable) BOOL available;
@property (nonatomic, copy, nullable) NSString *unavailableReason;
@property (nonatomic, copy, readonly) NSDictionary<NSString *, id> *capabilities;

/// profileId/versionId -> secret.
@property (nonatomic, strong, readonly) NSMutableDictionary<NSString *, MADCredentialSecret *> *secrets;

@property (nonatomic, assign) NSUInteger storeCount;
@property (nonatomic, assign) NSUInteger readCount;
@property (nonatomic, assign) NSUInteger deleteCount;
@property (nonatomic, assign) NSUInteger existsCount;

/// Injected failures; when set, the operation returns NO/nil with this error.
@property (nonatomic, strong, nullable) NSError *storeError;
@property (nonatomic, strong, nullable) NSError *readError;
@property (nonatomic, strong, nullable) NSError *deleteError;
@property (nonatomic, strong, nullable) NSError *existsError;

/// When YES, secretExists returns NO with an indeterminate error.
@property (nonatomic, assign) BOOL existenceIsIndeterminate;

@end

NS_ASSUME_NONNULL_END

#endif
