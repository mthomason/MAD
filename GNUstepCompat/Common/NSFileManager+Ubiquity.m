//
//  NSFileManager+Ubiquity.m
//  GNUstepCompat/Common
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "NSFileManager+Ubiquity.h"

#if !__APPLE__
#import <Foundation/FoundationErrors.h>
#import <Foundation/NSError.h>

@implementation NSFileManager (MADCompatUbiquity)

- (NSURL *)URLForUbiquityContainerIdentifier:(NSString *)containerIdentifier {
	(void)containerIdentifier;
	return nil;
}

- (id)ubiquityIdentityToken {
	return nil;
}

- (BOOL)isUbiquitousItemAtURL:(NSURL *)url {
	(void)url;
	return NO;
}

- (BOOL)setUbiquitous:(BOOL)flag itemAtURL:(NSURL *)sourceURL
	  destinationURL:(NSURL *)destinationURL error:(NSError **)error {
	(void)flag;
	(void)sourceURL;
	(void)destinationURL;
	// There is no ubiquitous storage off Apple.  The method's contract is that
	// a NO answer reports why, so callers that check the error do not lose the
	// reason; the answer still means "not moved" and no file is touched.
	if (error != NULL) {
		NSString *description = @"iCloud document storage is not available on this platform.";
		*error = [NSError errorWithDomain:NSCocoaErrorDomain
									 code:NSFeatureUnsupportedError
								 userInfo:@{ NSLocalizedDescriptionKey: description }];
	}
	return NO;
}

@end

#endif /* !__APPLE__ */
