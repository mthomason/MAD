//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLISourcesCommands.h
//  mad
//
//  sources capture, compare, check and apply: a versioned catalog snapshot,
//  an offline reviewable change plan, and a reviewed migration that preserves
//  query and layout identities.
//

#ifndef MAD_MADCLISourcesCommands_h
#define MAD_MADCLISourcesCommands_h

#import <Foundation/Foundation.h>
#import "MADCLIKit.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT MADCLIOutcome *MADCLISourcesCaptureCommand(MADCLIContext *context, NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT MADCLIOutcome *MADCLISourcesCompareCommand(MADCLIContext *context, NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT MADCLIOutcome *MADCLISourcesCheckCommand(MADCLIContext *context, NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT MADCLIOutcome *MADCLISourcesApplyCommand(MADCLIContext *context, NSError * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END

#endif
