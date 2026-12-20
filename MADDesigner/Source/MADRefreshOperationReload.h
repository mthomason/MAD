//
//  MADRefreshOperationReload.h
//  MAD Designer
//
//  Created by Michael Thomason on 4/3/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MAD_Designer_MADRefreshOperationReload_h
#define MAD_Designer_MADRefreshOperationReload_h

#import <MADFoundation/MADOperation.h>
#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
#import <MADFoundation/MADAggregateDiagnostics.h>
#endif

@class NSObject, MADocument;

@protocol MADOperationRefreshReloadProtocol;

@interface MADRefreshOperationReload : MADOperation

- (instancetype)initWithDocument: (MADocument *)document
				  viewController: (NSObject <MADOperationRefreshReloadProtocol> *)viewController;

/// The refresh group that owns this reload, when it was created inside one.
/// Nil for a standalone reload (opening the Viewer).
@property (nonatomic, weak, nullable) NSOperation *groupOperation;

#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
/// Operation-owned diagnostic context for the formatting work this reload
/// performs on its own queue thread.  The owner sets it before enqueueing and
/// reads the combined counters only after the operation has finished.
@property (nonatomic, assign, nullable) MADAggregateDiagnosticContext *diagnosticContext;
#endif

@end

#endif
