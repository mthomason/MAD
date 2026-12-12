//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIParser.h
//  mad
//
//  The new command dispatcher.  `main.m` routes a legacy-shaped invocation to
//  the shipped parser and everything else here.
//

#ifndef MAD_MADCLIParser_h
#define MAD_MADCLIParser_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs a Stage 1 invocation and returns the process exit status.
FOUNDATION_EXPORT int MADCLIMain(NSArray<NSString *> *arguments);

/// YES when the arguments are exactly the shipped grammar for one of the seven
/// legacy verbs (or the shipped help/version forms), so the legacy dispatcher
/// can preserve its bytes and exit codes.
FOUNDATION_EXPORT BOOL MADCLIIsLegacyInvocation(NSArray<NSString *> *arguments);

NS_ASSUME_NONNULL_END

#endif
