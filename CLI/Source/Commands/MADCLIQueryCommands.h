//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIQueryCommands.h
//  mad
//

#ifndef MAD_MADCLIQueryCommands_h
#define MAD_MADCLIQueryCommands_h

#import <Foundation/Foundation.h>
#import "MADCLIKit.h"

NS_ASSUME_NONNULL_BEGIN

/// Loads the bindings beside `programPath` when the caller supplied none.
/// Exposed for the demo and tests.
FOUNDATION_EXPORT NSString * _Nullable MADCLIAdjacentBindingsPath(NSString *programPath);

NS_ASSUME_NONNULL_END

#endif
