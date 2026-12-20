//
//  MADOperationRefreshReload.h
//  MAD Designer
//
//  Created by Michael Thomason on 4/2/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MAD_Designer_MADRefreshReloadOperation_h
#define MAD_Designer_MADRefreshReloadOperation_h

#import <MADFoundation/MADGroupOperation.h>
#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
#import <MADFoundation/MADAggregateDiagnostics.h>
#endif

@class UIViewController, MADocument, MADDatabaseConnection;
@protocol MADOperationRefreshReloadProtocol;

@interface MADOperationRefreshReload : MADGroupOperation

/// YES only when the refresh finished without errors or cancellation; NO on
/// refresh/reload failure or cancellation.
@property (readonly) BOOL completedSuccessfully;
@property (nonatomic, readonly, weak) MADocument *document;

- (instancetype)initWithDocument: (MADocument *)document
				  viewController: (UIViewController <MADOperationRefreshReloadProtocol> *)viewController
			  databaseConnection: (MADDatabaseConnection *)databaseConnection;

#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
/// Counters accumulated by this refresh's formatting work on its worker queue.
/// Read only after the operation has finished; combine with the caller's own
/// context once the operation is joined.
- (MADAggregateDiagnosticCounters)diagnosticCounters;
#endif

@end

#endif
