//
//  MADUpgradeManager.m
//  MAD
//
//  Created by Michael Thomason on 9/12/14.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADUpgradeManager.h"

#import <Foundation/NSURL.h>
#import <Foundation/NSValue.h>
#import <Foundation/NSUserDefaults.h>
#import <Foundation/NSFileManager.h>

#import <MADFoundation/MADApplication.h>

#import "MADOperationInstallSampleDatabase.h"
#import "MADApplication+UIKit.h"

#define MADUPGRADE_CREATE_SAMPLE FALSE       //Not for production use.

NSString * const MADUpgradeLastVersionRun           = @"MADUpgradeLastVersionRun";
NSString * const MADIdentifierSegueUpgradeComplete  = @"MTSegueUpgradeComplete";
NSString * const MADIdentifierSegueUpgradeUnneeded  = @"MTSegueUpgradeUnneeded";

const char * queueUpgrade = "com.everdayapps.mad.upgrade";

const NSInteger currentMajorVersion = 8;

@implementation MADUpgradeManager

- (void)performUpgradeIfRequired:(void(^)(BOOL success, NSError *error,
										  BOOL upgradePerformed))completion {

	BOOL upgradeRequired = NO, upgradeVersion7 = NO, installChinook = NO, installSamples = NO, isDirectory = NO, gotChinook = NO;
	
	NSUserDefaults *standardUserDefault = [NSUserDefaults standardUserDefaults];
	NSNumber *lastVersionRun = [standardUserDefault objectForKey:MADUpgradeLastVersionRun];
	NSURL *dbURL = [MADOperationInstallSampleDatabase newApplicationSupportSampleDatabaseChinook];
	NSString *path = dbURL.path;
	NSAssert(path != nil, @"Require a path here.");
	
	if (path != nil) {
		gotChinook = [[NSFileManager defaultManager] fileExistsAtPath: path
														  isDirectory: &isDirectory];
	}
	
	installChinook = !gotChinook;
	
	if ([MADApplication isMADDesigner] || [MADApplication isMADViewer]) {
		NSNumber *samplesInstalled = [standardUserDefault objectForKey:MADUpgradeInstalledSamples];
		installSamples = (samplesInstalled == nil);
	}
	
	if (lastVersionRun == nil) lastVersionRun = @(1);
	if (lastVersionRun.integerValue < currentMajorVersion) {
		
		if (lastVersionRun.integerValue <= 1) {
			upgradeRequired = YES;
		} else if (lastVersionRun.integerValue <= 7) {
			upgradeRequired = YES;
			upgradeVersion7 = YES;
		}
	}
	
	NSNumber *majorVersion =  [[NSNumber alloc] initWithUnsignedInteger: currentMajorVersion];
	[standardUserDefault setObject: majorVersion forKey: MADUpgradeLastVersionRun];
	
	if (installChinook || installSamples) {
		completion (YES, nil, YES);
	} else {
		completion (YES, nil, NO);
	}

}

@end
