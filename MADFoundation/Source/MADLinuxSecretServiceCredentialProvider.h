//
//  MADLinuxSecretServiceCredentialProvider.h
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  The Linux user credential provider: a versioned envelope in the user's
//  Secret Service collection, reached through libsecret.  Lookup attributes
//  carry only random profile/version identifiers and the schema version; the
//  label is generic, so endpoints, users and paths never enter searchable
//  service metadata.
//
//  The provider is compiled only where libsecret is available.  A build
//  without it keeps the unavailable provider, and service maps and one-use
//  input remain fully functional.
//

#ifndef MADFoundation_MADLinuxSecretServiceCredentialProvider_h
#define MADFoundation_MADLinuxSecretServiceCredentialProvider_h

#import <MADFoundation/MADCredentialProvider.h>

#if defined(__linux__) && defined(MAD_HAVE_LIBSECRET)

NS_ASSUME_NONNULL_BEGIN

@interface MADLinuxSecretServiceCredentialProvider : NSObject <MADCredentialProvider>
@end

NS_ASSUME_NONNULL_END

#endif

#endif
