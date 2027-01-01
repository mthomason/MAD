//
//  MADDataTableFastInternal.h
//  MADSqlite3
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Engine-internal verified-render control (R1.0D5).  Not part of the
//  distributed MADSqlite3 public headers: MADDataTableFast.h exposes no way
//  for an external consumer to select the fresh-epoch stream reuse shortcut.
//

#ifndef MADSqlite3_MADDataTableFastInternal_h
#define MADSqlite3_MADDataTableFastInternal_h

#import <MADSqlite3/MADDataTableFast.h>

NS_ASSUME_NONNULL_BEGIN

@interface MADDataTableFast (MADVerifiedRenderEpochInternal)

/// Operation-scoped internal control: authorizes full-stream verified
/// enumerators created by this table to reuse the fresh whole-entry
/// verification epoch the verified-result delivery established for the current
/// render operation, instead of hashing the row file once per stream.  Only a
/// table attached to a verified result binding for `entryGeneration` can adopt
/// it; returns NO for an ordinary table or a generation mismatch.  It never
/// grants verification status or bypasses entry/lease checks.
- (BOOL)adoptFreshEpochForVerifiedEntryGeneration:(NSString *)entryGeneration;

@end

NS_ASSUME_NONNULL_END

#endif
