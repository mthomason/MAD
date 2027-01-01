//
//  MADOperationInstallSampleDocument.m
//  MAD Designer
//
//  Created by Michael Thomason on 9/11/15.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADOperationInstallSampleDocument.h"
#import <MADFoundation/madlog.h>

#import <MADFoundation/MADURLFactory.h>

#import <Foundation/NSString.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSUserDefaults.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSURL.h>

#import <UIKit/NSDataAsset.h>

@interface MADOperationInstallSampleDocument ()

	@property (nonatomic, copy) NSString *filename;
	@property (nonatomic, copy) NSString *fileExtension;
	@property (nonatomic, copy) NSString *groupIdentifier;
	@property (nonatomic, copy) NSString *installFlag;

@end

@implementation MADOperationInstallSampleDocument

- (void)dealloc { }

- (instancetype)initWithFilename:(NSString *)filename fileExtension:(NSString *)fileExtension
				 groupIdentifier:(NSString *)groupIdentifier installFlag:(NSString *)installFlag {

	if (self = [super init]) {
		_sampleDocumentInstalled = false;
		_filename = [filename copy];
		_fileExtension = [fileExtension copy];
		_groupIdentifier = [groupIdentifier copy];
		_installFlag = [installFlag copy];
		
	}
	return self;
}

- (BOOL)isAsynchronous { return YES; }

- (void)execute {
	if (self.cancelled) {
		return [self finish];
	}
	
	BOOL installed = [[NSUserDefaults standardUserDefaults] boolForKey:_installFlag];
	if (!installed) {
		
	
		NSURL *localDocumentsDirectory = [MADURLFactory newURLLocalDocumentsDirectoryForGroupIdentifier:_groupIdentifier];
		NSURL *destination = [[localDocumentsDirectory URLByAppendingPathComponent: _filename
																	   isDirectory: NO]
							  URLByAppendingPathExtension: _fileExtension];
		
		// MADURLFactory is a pure location resolver: prepare the group Documents
		// directory before writing the first-run sample into it.
		NSError *directoryError = nil;
		if (![[NSFileManager defaultManager] createDirectoryAtURL:destination.URLByDeletingLastPathComponent
									  withIntermediateDirectories:YES
													   attributes:nil
															error:&directoryError]) {
			os_log_error(GetDesignerLog(), "%s: %@", __PRETTY_FUNCTION__, directoryError);
			[self finish];
			return;
		}

		if (self.cancelled) {
			return [self finish];
		}
		// Claim the exact first-run path without replacing an existing document:
		// an existing file (including one created after any earlier check) is
		// treated as already installed and left byte-for-byte unchanged.  A new
		// reservation is an owner-private file that is filled with the sample
		// bytes immediately and removed only on failure.
		NSError *reserveError = nil;
		NSURL *reserved = [MADURLFactory reserveFileURLForDesiredURL:destination error:&reserveError];
		if (reserved != nil) {
			NSDataAsset *sampleDoc = [[NSDataAsset alloc] initWithName:_filename];
			NSData *sample = sampleDoc.data;
			NSError *writeError = nil;
			BOOL wrote = sample != nil && [sample writeToURL:reserved options:0 error:&writeError];
			if (!wrote) {
				[[NSFileManager defaultManager] removeItemAtURL:reserved error:NULL];
				os_log_error(GetDesignerLog(), "%s: %@", __PRETTY_FUNCTION__, writeError ?: @"sample document data unavailable");
			}
			installed = wrote;
			_sampleDocumentInstalled = wrote ? true : false;
			[[NSUserDefaults standardUserDefaults] setBool:installed forKey:_installFlag];
		} else if ([reserveError.domain isEqualToString:MADURLFactoryErrorDomain] &&
				   reserveError.code == MADURLFactoryErrorAlreadyExists) {
			installed = YES;
			_sampleDocumentInstalled = true;
			[[NSUserDefaults standardUserDefaults] setBool:installed forKey:_installFlag];
		} else {
			os_log_error(GetDesignerLog(), "%s: %@", __PRETTY_FUNCTION__, reserveError);
		}
	}
	[self finish];
}

- (NSURL *)resourceUrl {
	return [[NSBundle mainBundle] URLForResource: _filename
								   withExtension: _fileExtension];
}

@end
