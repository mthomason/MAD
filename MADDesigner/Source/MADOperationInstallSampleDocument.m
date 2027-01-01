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
		// Write the sample into an owned private staging file and publish it
		// with an exact exclusive no-replace operation: an existing document
		// (including one created concurrently) is preserved byte-for-byte and
		// treated as already installed, and failure cleanup removes only our
		// own staging object.
		NSError *reserveError = nil;
		MADFileReservation *reservation = [MADFileReservation reservationForExactFileURL:destination error:&reserveError];
		if (reservation != nil) {
			if (self.cancelled) {
				[reservation cancel];
				return [self finish];
			}
			NSDataAsset *sampleDoc = [[NSDataAsset alloc] initWithName:_filename];
			NSData *sample = sampleDoc.data;
			NSError *writeError = nil;
			BOOL wrote = sample != nil && [reservation writeData:sample error:&writeError];
			if (wrote) {
				NSError *publishError = nil;
				NSURL *published = [reservation publishWithError:&publishError];
				if (published != nil) {
					installed = YES;
				} else if ([publishError.domain isEqualToString:MADURLFactoryErrorDomain] &&
						   publishError.code == MADURLFactoryErrorAlreadyExists) {
					installed = YES;
				} else {
					installed = NO;
					os_log_error(GetDesignerLog(), "%s: %@", __PRETTY_FUNCTION__, publishError ?: @"sample document could not be published");
				}
			} else {
				[reservation cancel];
				installed = NO;
				os_log_error(GetDesignerLog(), "%s: %@", __PRETTY_FUNCTION__, writeError ?: @"sample document data unavailable");
			}
			_sampleDocumentInstalled = installed ? true : false;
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
