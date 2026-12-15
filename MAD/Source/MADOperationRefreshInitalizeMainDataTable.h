//
//  MADRefreshOperationInitializeMainDataTable.h
//  MAD Designer
//
//  Created by Michael Thomason on 4/2/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef Reports_MADRefreshOperationInitializeMainDataTable_h
#define Reports_MADRefreshOperationInitializeMainDataTable_h

#import <MADFoundation/MADOperation.h>

#import <MAD/MADDocumentDataProtocol.h>

@class MADDataResult;

@protocol MADOperationRefreshInitializeMainDataTableProtocol <NSObject>
	@property (readonly, nonatomic, weak) id <MADDocumentDataProtocol> document;
	/// The staged generation this initializer created, retained until the refresh
	/// operation finishes so a pre-execute cancellation can discard its own staging
	/// without touching a newer refresh's pending result.
	@property (readonly, nonatomic, strong, nullable) MADDataResult *stagedResult;
@end

@interface MADOperationRefreshInitializeMainDataTable : MADOperation
	<MADOperationRefreshInitializeMainDataTableProtocol>

	- (instancetype)initWithDocument:(id <MADDocumentDataProtocol>)document;

@end

#endif
