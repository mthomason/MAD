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

@class MADCredential, MADQLSourceDescriptor, MADQLStatement;
@protocol MADQLSourceConnectionProvider, MADQLSourceCatalog;

/// Parses and validates the shared --param/--params options against a statement's
/// declarations without opening a source.  Used by run/check/plan and the
/// document refresh/export verbs.
FOUNDATION_EXPORT BOOL MADCLIValidateParameterOptionsForStatement(MADCLIContext *context,
																 MADQLStatement *statement,
																 BOOL requireAll,
																 NSDictionary<NSString *, id> * _Nullable * _Nullable outValues,
																 NSError * _Nullable * _Nullable error);

/// A catalog over captured snapshots for offline binding.
FOUNDATION_EXPORT id<MADQLSourceCatalog> MADCLICatalogWithSnapshots(NSDictionary *snapshots);

/// Builds the CLI provider over resolved descriptors and per-source credentials.
FOUNDATION_EXPORT id<MADQLSourceConnectionProvider> MADCLIQueryProviderCreate(NSDictionary<NSString *, MADQLSourceDescriptor *> *sources,
																			  NSDictionary<NSString *, MADCredential *> *credentials);

NS_ASSUME_NONNULL_END

#endif
