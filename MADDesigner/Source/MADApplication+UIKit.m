//
//  MADApplication+UIKit.m
//  MAD Designer
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADApplication+UIKit.h"
#import <Foundation/NSThread.h>

@implementation MADApplication (MADCompatUIKit)

static NSString * const MADApplicationIdMadDesigner = @"666001433";
static NSString * const MADApplicationIdMadViewer   = @"666003759";

+ (id <UIApplicationDelegate, MADApplicationProtocol>)AppDelegate {
	if ([NSThread isMainThread]) {
		return [UIApplication sharedApplication].delegate;
	}
	@throw [NSException exceptionWithName:NSInternalInconsistencyException
								   reason:@"Only call on main thread."
								 userInfo:nil];
}

+ (BOOL)isMADDesigner {
	id <UIApplicationDelegate, MADApplicationProtocol> appDelegate = [self AppDelegate];
	NSString *appIdentifier = [appDelegate applicationIdentifier];
	return [appIdentifier isEqualToString: MADApplicationIdMadDesigner];
}

+ (BOOL)isMADViewer {
	id <UIApplicationDelegate, MADApplicationProtocol> appDelegate = [self AppDelegate];
	NSString *appIdentifier = [appDelegate applicationIdentifier];
	return [appIdentifier isEqualToString: MADApplicationIdMadViewer];
}

@end
