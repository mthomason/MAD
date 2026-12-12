//
//  MADWindowsCredentialProvider.h
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  The Windows Credential Manager provider.  It uses Win32 CredReadW,
//  CredWriteW and CredDeleteW:
//
//    target      MAD/v2/<profileId>/<versionId>
//    type        CRED_TYPE_GENERIC
//    persist     CRED_PERSIST_LOCAL_MACHINE
//    user name   MAD
//    blob        the secret envelope JSON, at most 2,560 bytes
//
//  The 2,560-byte limit is checked on the encoded envelope before any write.
//  Not-found, access-denied and other failures are distinct errors; buffers
//  are freed and the owned blob is zeroed.
//
//  This file is compiled only on Windows.  The Apple and Linux inventories
//  exclude it.  A Windows link needs advapi32 (CredReadW and friends live in
//  Advapi32.dll); the engine build supplies it with the other system
//  libraries.
//

#ifndef MADFoundation_MADWindowsCredentialProvider_h
#define MADFoundation_MADWindowsCredentialProvider_h

#if defined(_WIN32)

#import <Foundation/NSObject.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSString.h>

#import <MADFoundation/MADCredentialProvider.h>

NS_ASSUME_NONNULL_BEGIN

@interface MADWindowsCredentialProvider : NSObject <MADCredentialProvider>

- (instancetype)init;

@end

NS_ASSUME_NONNULL_END

#endif

#endif
