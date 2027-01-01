//
//  MADInstallOperationSampleDatabase.m
//  MAD Designer
//
//  Created by Michael Thomason on 9/11/15.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADOperationInstallSampleDatabase.h"
#import <MADFoundation/madlog.h>

#import <MAD/MADConstants.h>
#import <MADFoundation/MADApplication.h>
#import <MADFoundation/MADApplicationProtocol.h>
#import <MADFoundation/MADURLFactory.h>

#import <Foundation/NSUserDefaults.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSBundle.h>
#import <UIKit/NSDataAsset.h>

NSString * const MADUpgradeInstalledSamples			= @"MADUpgradeInstalledSamples";
NSString * const MADUpgradeInstalledChinook			= @"MADUpgradeInstalledChinook";

static NSString * const MTSampleDatabaseChinook		= @"chinook";
static NSString * const MTDocumentExtentionSqlite3	= @"sqlite3";

@implementation MADOperationInstallSampleDatabase

- (void)dealloc { }


- (BOOL)isAsynchronous { return YES; }

- (void)execute {
	if (self.cancelled) return [self finish];

	NSURL *fileURL = [MADOperationInstallSampleDatabase newApplicationBundleSampleDatabaseChinook];
	NSURL *databaseURL = [MADOperationInstallSampleDatabase newApplicationSupportSampleDatabaseChinook];
	(void)fileURL;
	if (databaseURL == nil) {
		[self finish];
		return;
	}
	// MADURLFactory is a pure location resolver: the caller prepares the
	// Application Support directory before writing the sample there.
	NSError *directoryError = nil;
	if (![[NSFileManager defaultManager] createDirectoryAtURL:databaseURL.URLByDeletingLastPathComponent
								  withIntermediateDirectories:YES
												   attributes:nil
														error:&directoryError]) {
		os_log_error(GetMadLog(), "Could not prepare the Application Support directory: %@", directoryError);
		[self finish];
		return;
	}

	BOOL fileExists = [[NSFileManager defaultManager] fileExistsAtPath:databaseURL.path];
	BOOL installed = [[NSUserDefaults standardUserDefaults] boolForKey:MADUpgradeInstalledChinook] && fileExists;
	if (!installed) {
		// Exact-name exclusive reservation: an existing database created by another
		// operation after the check above is preserved and marked installed; a new
		// reservation is filled immediately and removed only if the write fails.
		NSError *reserveError = nil;
		NSURL *reserved = [MADURLFactory reserveFileURLForDesiredURL:databaseURL error:&reserveError];
		if (reserved == nil) {
			if ([reserveError.domain isEqualToString:MADURLFactoryErrorDomain] &&
				reserveError.code == MADURLFactoryErrorAlreadyExists) {
				[[NSUserDefaults standardUserDefaults] setBool:YES
														forKey:MADUpgradeInstalledChinook];
				[[NSUserDefaults standardUserDefaults] synchronize];
			} else {
				os_log_error(GetMadLog(), "Could not reserve the sample database: %@", reserveError);
			}
		} else {
			NSDataAsset *sampleDB = [[NSDataAsset alloc] initWithName:MTSampleDatabaseChinook];
			if (self.cancelled) {
				[[NSFileManager defaultManager] removeItemAtURL:reserved error:NULL];
				[self finish];
				return;
			}
			NSError *writeError = nil;
			installed = sampleDB.data != nil && [sampleDB.data writeToURL:reserved options:0 error:&writeError];
			if (installed) {
				[[NSUserDefaults standardUserDefaults] setBool:YES
														forKey:MADUpgradeInstalledChinook];
				[[NSUserDefaults standardUserDefaults] synchronize];
			} else {
				[[NSFileManager defaultManager] removeItemAtURL:reserved error:NULL];
				os_log_error(GetMadLog(), "Could not write the sample database: %@", writeError ?: @"sample data unavailable");
			}
		}
	}

	[self finish];
}

+ (NSURL *)newApplicationBundleSampleDatabaseChinook {
	return [[NSBundle mainBundle] URLForResource: MTSampleDatabaseChinook
								   withExtension: MTDocumentExtentionSqlite3];
}

+ (NSURL *)newApplicationSupportSampleDatabaseChinook {
	return [MADURLFactory newURLApplicationSupportFile: MTSampleDatabaseChinook
											 extension: MTDocumentExtentionSqlite3];
}

@end
