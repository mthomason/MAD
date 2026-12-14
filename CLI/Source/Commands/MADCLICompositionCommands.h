//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLICompositionCommands.h
//  mad
//
//  compose init/check/build: a declarative manifest that imports saved
//  documents and joins their roots.  init guesses no joins; check refuses an
//  unfinished manifest; build writes only after every reference and type is
//  proven against the imported documents.
//

#ifndef MAD_MADCLICompositionCommands_h
#define MAD_MADCLICompositionCommands_h

#import <Foundation/Foundation.h>
#import "MADCLIKit.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT MADCLIOutcome *MADCLIComposeInitCommand(MADCLIContext *context, NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT MADCLIOutcome *MADCLIComposeCheckCommand(MADCLIContext *context, NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT MADCLIOutcome *MADCLIComposeBuildCommand(MADCLIContext *context, NSError * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END

#endif
