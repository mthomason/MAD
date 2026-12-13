//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIParser.h
//  mad
//
//  The command dispatcher.  Every invocation -- including the seven shipped
//  report verbs -- is parsed and validated through the command registry here.
//

#ifndef MAD_MADCLIParser_h
#define MAD_MADCLIParser_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Runs one invocation and returns the process exit status.
FOUNDATION_EXPORT int MADCLIMain(NSArray<NSString *> *arguments);

NS_ASSUME_NONNULL_END

#endif
