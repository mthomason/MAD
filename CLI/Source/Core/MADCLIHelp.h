//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIHelp.h
//  mad
//
//  Help is generated from the same registry the parser and completion use, so
//  an implemented command cannot be missing from it and a removed one cannot
//  linger.
//

#ifndef MAD_MADCLIHelp_h
#define MAD_MADCLIHelp_h

#import <Foundation/Foundation.h>
#import "MADCLIKit.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *MADCLIGeneralHelp(MADCLIContext *context);
FOUNDATION_EXPORT NSString *MADCLIHelpForSpec(MADCLICommandSpec *spec, MADCLIContext *context);

NS_ASSUME_NONNULL_END

#endif
