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

@class NSObject, MADocument;

@protocol MADOperationRefreshReloadProtocol;

@interface MADRefreshOperationReload : MADOperation

- (instancetype)initWithDocument: (MADocument *)document
				  viewController: (NSObject <MADOperationRefreshReloadProtocol> *)viewController;

/// The refresh group that owns this reload, when it was created inside one.
/// Nil for a standalone reload (opening the Viewer).
@property (nonatomic, weak, nullable) NSOperation *groupOperation;

@end

#endif
