//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIDiffCommands.h
//  mad
//
//  Semantic comparison of two portable documents: sources, query graphs and
//  layouts, independent of archive timestamps, identifiers and file spelling.
//

#ifndef MAD_MADCLIDiffCommands_h
#define MAD_MADCLIDiffCommands_h

#import <Foundation/Foundation.h>
#import "MADCLIKit.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT MADCLIOutcome *MADCLIDiffCommand(MADCLIContext *context, NSError * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END

#endif
