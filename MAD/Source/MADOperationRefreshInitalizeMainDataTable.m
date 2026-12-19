//
//  MADRefreshOperationInitializeMainDataTable.m
//  MAD Designer
//
//  Created by Michael Thomason on 4/2/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADOperationRefreshInitalizeMainDataTable.h"
#import <MAD/MADDocumentDataProtocol.h>
#import <MADFoundation/madlog.h>

@protocol MADOperationRefreshPreparation <NSObject>
- (BOOL)prepareForRefreshWithError:(NSError * _Nullable * _Nullable)error;
@end

static NSString * const MADOperationRefreshInitializeErrorDomain =
	@"com.everydayapps.operation.refresh.initialize";

@interface MADOperationRefreshInitializeMainDataTable ()

	@property (nonatomic, weak) id <MADDocumentDataProtocol> document;
	@property (nonatomic, assign) BOOL success;
	@property (nonatomic, strong, nullable) MADDataResult *stagedResult;

@end

@implementation MADOperationRefreshInitializeMainDataTable

- (instancetype)initWithDocument:(id <MADDocumentDataProtocol>)document {
	if (self = [super init]) {
		_document = document;
		_success = NO;
	}
	return self;
}

- (BOOL)isAsynchronous { return YES; }

- (void)execute {
	if (self.cancelled) {
		return [self finish];
	}

	id document = self.document;
	if ([document respondsToSelector:@selector(prepareForRefreshWithError:)]) {
		__block BOOL prepared = NO;
		__block NSError *prepareError = nil;
		dispatch_block_t prepare = ^{
			prepared = [(id<MADOperationRefreshPreparation>)document prepareForRefreshWithError:&prepareError];
		};
		if ([NSThread isMainThread]) prepare();
		else dispatch_sync(dispatch_get_main_queue(), prepare);
		if (!prepared) {
			NSError *failure = prepareError ?: [NSError errorWithDomain: MADOperationRefreshInitializeErrorDomain
																   code: 2
															   userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The refresh could not be prepared.", @"Refresh preparation failure without a detail.") }];
			[self finishWithError:failure];
			return;
		}
	}
	NSError *error = nil;
	MADDataResult *pending = [document beginRefreshResultWithError:&error];
	if (pending == nil) {
		NSError *failure = error ?: [NSError errorWithDomain: MADOperationRefreshInitializeErrorDomain
														code: 1
													userInfo: @{
			NSLocalizedDescriptionKey: NSLocalizedString(@"The refresh result could not be prepared.",
														  @"The staged refresh table could not be created.")
		}];
		[self finishWithError:failure];
		return;
	}

	self.stagedResult = pending;
	[self finish];
}

@end
