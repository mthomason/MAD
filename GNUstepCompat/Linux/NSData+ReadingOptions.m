//
//  NSData+ReadingOptions.m
//  GNUstepCompat/Linux
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "NSData+ReadingOptions.h"

#if !__APPLE__
#import <Foundation/NSFileManager.h>
#import <Foundation/FoundationErrors.h>
#import <Foundation/NSError.h>

// GNUstep 1.31.1's reader has no error slot: a missing or unreadable file
// returns nil and nothing else.  Build the same Cocoa error the Windows pinned
// GNUstep fills, so callers that branch on the error keep their reason on both
// headless platforms.
static NSError *MADCompatReadingErrorForURL(NSURL *url) {
	NSInteger code = NSFileReadUnknownError;
	NSString *description = @"The data could not be read.";
	NSString *path = nil;
	if (url == nil || (url.isFileURL && (url.path.length == 0))) {
		code = NSFileReadInvalidFileNameError;
		description = @"The file name is invalid.";
	} else if (url.isFileURL) {
		path = url.path;
		BOOL isDirectory = NO;
		NSFileManager *manager = [NSFileManager defaultManager];
		BOOL exists = [manager fileExistsAtPath:path isDirectory:&isDirectory];
		if (!exists) {
			code = NSFileReadNoSuchFileError;
			description = [NSString stringWithFormat:
				@"The file '%@' couldn't be opened because there is no such file.", path];
		} else if (isDirectory) {
			code = NSFileReadUnknownError;
			description = @"Open attempt failed - not a regular file";
		} else if (![manager isReadableFileAtPath:path]) {
			code = NSFileReadNoPermissionError;
			description = [NSString stringWithFormat:
				@"The file '%@' couldn't be opened because you don't have permission to view it.", path];
		}
	}
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = description;
	if (path != nil) userInfo[NSFilePathErrorKey] = path;
	if (url != nil) userInfo[NSURLErrorKey] = url;
	return [NSError errorWithDomain:NSCocoaErrorDomain code:code userInfo:userInfo];
}

@implementation NSData (MADCompatReadingOptions)

+ (instancetype)dataWithContentsOfURL:(NSURL *)url
							  options:(NSUInteger)readOptionsMask
								error:(NSError **)errorPtr {
	(void)readOptionsMask;
	if (errorPtr != NULL) *errorPtr = nil;
	id data = [self dataWithContentsOfURL:url];
	if (data == nil && errorPtr != NULL) {
		*errorPtr = MADCompatReadingErrorForURL(url);
	}
	return data;
}

- (instancetype)initWithContentsOfURL:(NSURL *)url
							  options:(NSUInteger)readOptionsMask
								error:(NSError **)errorPtr {
	(void)readOptionsMask;
	if (errorPtr != NULL) *errorPtr = nil;
	id data = [self initWithContentsOfURL:url];
	if (data == nil && errorPtr != NULL) {
		*errorPtr = MADCompatReadingErrorForURL(url);
	}
	return data;
}

@end

#endif /* !__APPLE__ */
