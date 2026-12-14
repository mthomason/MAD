//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLILabelsCommands.h
//  mad
//
//  labels extract/check: eligible report text only, keyed by stable element id,
//  with source hashes and placeholder checks.  The original document stays
//  usable without the sidecar.
//

#ifndef MAD_MADCLILabelsCommands_h
#define MAD_MADCLILabelsCommands_h

#import <Foundation/Foundation.h>
#import "MADCLIKit.h"

@class MADHeadlessDocument;

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT MADCLIOutcome *MADCLILabelsExtractCommand(MADCLIContext *context, NSError * _Nullable * _Nullable error);
FOUNDATION_EXPORT MADCLIOutcome *MADCLILabelsCheckCommand(MADCLIContext *context, NSError * _Nullable * _Nullable error);

/// Applies a checked catalog to a working document in memory.  The caller
/// renders and discards the working store; nothing is saved.  Unknown or
/// stale entries fail rather than being skipped.
FOUNDATION_EXPORT BOOL MADCLIApplyLabelCatalog(MADHeadlessDocument *document,
											   NSDictionary *catalog,
											   NSError * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END

#endif
