//
//  MADFileUtilities.m
//  MAD Designer
//
//  Created by Michael Thomason on 5/5/15.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADFileUtilities.h"
#import <MADFoundation/madlog.h>
#import <MADFoundation/MADURLFactory.h>

#import <Foundation/NSException.h>
#import <Foundation/NSError.h>
#import <Foundation/FoundationErrors.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSFileCoordinator.h>
#import <Foundation/NSData.h>
#import <Foundation/NSKeyedArchiver.h>
#import <Foundation/NSOperation.h>
#import <dispatch/dispatch.h>



static NSString * const MADPathComponentDocuments  = @"Documents";
static NSString * const MADPathComponentCache      = @"Cache";
static NSString * const MADPathComponentAppSupport = @"Application Support";
static NSString * const MADPathComponentTemporary  = @"Temporary";
static NSString * const MADPathComponentData       = @"Data";

@implementation MADFileUtilities

+ (void)coordinateCreateDirectoryIfDoesNotExist:(NSURL *)url {
	
	NSString *path = url.path;
	if ([[NSFileManager defaultManager] fileExistsAtPath: path] == NO) {
		
		NSError *error = nil;
		NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
		[coordinator coordinateWritingItemAtURL: url
										options: (NSFileCoordinatorWritingOptions)0 error: &error
									 byAccessor: ^(NSURL *newURL) {
			
			NSError *errorCreateNew = nil;
			NSString *directoryPath = newURL.path;

			[[NSFileManager defaultManager] createDirectoryAtPath: directoryPath
									  withIntermediateDirectories: YES attributes: nil
															error: &errorCreateNew];
			
			NSAssert(errorCreateNew == nil, @"%s %@", __PRETTY_FUNCTION__, errorCreateNew);
		}];
		
		NSAssert(error == nil, @"%s %@", __PRETTY_FUNCTION__, error);
	}
}

+ (NSURL *)newURLForCloudDocumentsDirectoryForUbiquityID:(NSString *)ubiquityID {
	NSURL *cloudDirectory = [[NSFileManager defaultManager] URLForUbiquityContainerIdentifier:ubiquityID];
	return [cloudDirectory URLByAppendingPathComponent:MADPathComponentDocuments];
}

+ (void)migrateLocalFiles:(NSString *)groupID toCloud:(NSString *)ubiquityID
				extension:(NSString *)extension {

	dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0ul), ^{

		// Note the call to -URLForUbiquityContainerIdentifier: should be on a background queue.
		NSURL *documentsDirectoryURL = [MADFileUtilities newURLForCloudDocumentsDirectoryForUbiquityID:ubiquityID];
		NSURL *documentsDirectoryLocal = [MADURLFactory newURLLocalDocumentsDirectoryForGroupIdentifier:groupID];
		
		NSArray <NSURL *> *urls = [[NSFileManager defaultManager] contentsOfDirectoryAtURL: documentsDirectoryLocal
																includingPropertiesForKeys: nil
																				   options: (NSDirectoryEnumerationOptions)0
																					 error: nil];

		for (NSURL *URL in urls) {
			if ([URL.pathExtension isEqualToString:extension]) {
				[self makeItemUbiquitousAtURL: URL
						documentsDirectoryURL: documentsDirectoryURL];
			}
		}
	});
}

+ (void)makeItemUbiquitousAtURL:(NSURL *)sourceURL
		  documentsDirectoryURL:(NSURL *)documentsDirectoryURL {
	
	NSString *destinationFileName = sourceURL.lastPathComponent;
	
	NSFileManager *fileManager = [[NSFileManager alloc] init];
	NSURL *destinationURL = [documentsDirectoryURL URLByAppendingPathComponent:destinationFileName];
	
	NSString *path = destinationURL.path;
	if ([fileManager isUbiquitousItemAtURL:destinationURL] ||
		(path != nil && [fileManager fileExistsAtPath:path])) {

		destinationURL = [MADURLFactory newURLUniqueURLForURL:destinationURL];
		
	}
	
	dispatch_queue_t defaultQueue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0ul);
	dispatch_async(defaultQueue, ^{
		[fileManager setUbiquitous:YES itemAtURL:sourceURL destinationURL:destinationURL error:nil];
	});
}

+ (void)createFileAtURL:(NSURL *)url
			 completion:(void (^)(NSError *))completion {
	
	NSFileCoordinator *fileCoordinator = [[NSFileCoordinator alloc] init];
	
	NSFileAccessIntent *writing;
	writing = [NSFileAccessIntent writingIntentWithURL:url
											   options:NSFileCoordinatorWritingForReplacing];
	NSArray <NSFileAccessIntent *> *intents = [[NSArray alloc] initWithObjects:writing, nil];
	[fileCoordinator coordinateAccessWithIntents: intents
										   queue: [self queue]
									  byAccessor: ^(NSError *accessError) {
		if (accessError) {
			if (completion) {
				completion(accessError);
			}
			
			return;
		}
		
		NSNumber *zero = @0;
		NSError *archiveError = nil;
#if __APPLE__
		NSData *serializedListData = [NSKeyedArchiver archivedDataWithRootObject:zero requiringSecureCoding:YES error:&archiveError];
#else
		// GNUstep has no secure coding and the strict archive is nil; the
		// permissive archive is the same coder without the hardening.
		NSData *serializedListData = [NSKeyedArchiver archivedDataWithRootObject:zero requiringSecureCoding:NO error:&archiveError];
#endif
		if (archiveError != nil) {
			os_log_error(OS_LOG_DEFAULT, "%s: Error archiving object: %@", __PRETTY_FUNCTION__, archiveError);
			completion(archiveError);
		}
		
		NSError *error;
		BOOL success = [serializedListData writeToURL:writing.URL
											  options:NSDataWritingAtomic error:&error];
		if (error != nil) {
			os_log_error(OS_LOG_DEFAULT, "%s: Error writing data to file: %@", __PRETTY_FUNCTION__, error);
			if (!success) completion(error);
		}
		if (success) {
			NSDictionary <NSString *, NSNumber *> *fileAttributes;
			fileAttributes = @{ NSFileExtensionHidden : @YES };
			NSString *path = writing.URL.path;
			if (path.length > 0) {
				NSError *setAttributesError = nil;
				[[NSFileManager defaultManager] setAttributes: fileAttributes
												 ofItemAtPath: path
														error: &setAttributesError];
				if (setAttributesError != nil) {
					os_log_error(OS_LOG_DEFAULT, "%s: Error setting file attributes: %@", __PRETTY_FUNCTION__, setAttributesError);
				}
			}
		}
		
		if (completion) {
			completion(error);
		}
	}];
}

+ (void)renameFileAtURL:(NSURL *)source toName:(NSString *)name
			 completion:(void (^)(NSURL *sourceURL, NSURL *newURL,
								  NSError *error))completion {
	
	NSString *pathExtension = source.lastPathComponent.pathExtension;
	NSString *filename = [name stringByAppendingPathExtension: pathExtension];
	NSURL *desired = [source.URLByDeletingLastPathComponent URLByAppendingPathComponent: filename
																			isDirectory: NO];
	NSURL *destination = [MADURLFactory newURLUniqueURLForURL:desired];

	NSString *status;
	NSError *errorGettingAttributes = nil;
	BOOL gotResourceValue = [source getResourceValue:&status forKey:NSURLUbiquitousItemDownloadingStatusKey
											   error:&errorGettingAttributes];
	if (gotResourceValue && [status isEqualToString:NSURLUbiquitousItemDownloadingStatusCurrent]) {
		[self moveFileAtURL:source toUrl:destination
				   completion:^(NSURL *result, NSError *error) {
			if (completion != nil) completion(source, result, error);
		}];
	} else {
		[self moveRemoveFileAtURL:source toUrl:destination
			completion:^(NSURL *result, NSError *error) {
			if (completion != nil) completion(source, result, error);
		}];
	}
}

+ (void)moveRemoveFileAtURL:(NSURL *)source toUrl:(NSURL *)destination
	  completion:(void (^)(NSURL *, NSError *))completion {
	dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^(void) {
		[self moveFileAtURL:source toUrl:destination
				   completion:^(NSURL *__unused result, NSError *error) {
			if (completion != nil) completion(destination, error);
		}];
		
	});
}

+ (void)moveFileAtURL:(NSURL *)source toUrl:(NSURL *)destination
								 completion:(void (^)(NSURL *result,
													  NSError *error))completion {
	NSError *coordinatorError = nil;
	
	BOOL successfulSecurityScopedResourceAccess = [source startAccessingSecurityScopedResource];
	NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
	[coordinator coordinateWritingItemAtURL: source
									options: NSFileCoordinatorWritingForMoving
						   writingItemAtURL: destination
									options: NSFileCoordinatorWritingForReplacing
									  error: &coordinatorError
								 byAccessor: ^(NSURL *accessorSource, NSURL *accessorDestination) {
									 
		__block NSError *moveError = nil;
		BOOL success = [[NSFileManager defaultManager] moveItemAtURL: accessorSource
															   toURL: accessorDestination
															   error: &moveError];
		if (success) {
			[coordinator itemAtURL:accessorSource didMoveToURL:accessorDestination];
		}
		if (successfulSecurityScopedResourceAccess) {
			[source stopAccessingSecurityScopedResource];
		}
									 
		if (completion != nil) completion(accessorDestination, moveError);

	}];

}

+ (void)duplicateFileAtURL:(NSURL *)url
				completion:(void (^)(NSURL *result, NSError *error))completion {
	
	NSURL *uniqueUrl = [MADURLFactory newURLUniqueUrlInDirectory: url.URLByDeletingLastPathComponent
										withDesiredHandle: url.lastPathComponent.stringByDeletingPathExtension
											 andExtension: url.lastPathComponent.pathExtension];

	// `url` may be a security scoped resource.
	BOOL successfulSecurityScopedResourceAccess = [url startAccessingSecurityScopedResource];

	NSError *error = nil;
	NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] init];
	[coordinator coordinateReadingItemAtURL: url
									options: NSFileCoordinatorReadingWithoutChanges
						   writingItemAtURL: uniqueUrl                              // FIXME: Try copying url to url, and have it auto unique.
									options: NSFileCoordinatorWritingForMoving
									  error: &error
								 byAccessor: ^(NSURL *source, NSURL *destinaion) {
		if (error) {
			if (completion != nil) completion(nil, error);
			return;
		}
		
		NSFileManager *fileManager = [[NSFileManager alloc] init];
		NSError *errorCopy = nil;

		BOOL success = [fileManager copyItemAtURL: source toURL: destinaion error: &errorCopy];
		if (success) {
			[coordinator itemAtURL:source didMoveToURL:destinaion];
		}
		if (successfulSecurityScopedResourceAccess) {
			[url stopAccessingSecurityScopedResource];
		}
		if (completion != nil) {
			completion(destinaion, errorCopy);
		}

	}];
}

+ (void)removeFileAndArchiveAtURL:(NSURL *)url {
	[MADFileUtilities removeFilesAtURL:url];
	[MADFileUtilities removeFileAtURL:url];
	
}

+ (void)removeFilesAtURL:(NSURL *)url {
	BOOL (^errorHandler)(NSURL *, NSError *) = ^BOOL(NSURL *__unused errorUrl, NSError *__unused error) {
		//NSLog(@"Error %@", error);
		return YES;
	};
	NSArray *propertyKeys = [[NSArray alloc] initWithObjects: NSURLIsDirectoryKey, nil];
	NSDirectoryEnumerator *enumerator = [[NSFileManager defaultManager] enumeratorAtURL: url
															 includingPropertiesForKeys: propertyKeys
																				options: NSNotFound
																		   errorHandler: errorHandler];
	for (NSURL *fileURL in enumerator) {
		[MADFileUtilities removeFileAtURL:fileURL];
	}
}

+ (void)removeFileAtURL:(NSURL *)url {
	[self removeFileAtURL:url completion:nil];
}

+ (void)removeFileAtURL:(NSURL *)url completion:(void (^)(NSError *error))completion {
	// A missing URL never reaches the coordinator's accessor, so the completion
	// would never fire and a caller waiting on it (MADOperationDeleteFile) would
	// hang.  Answer the error directly; the same guard covers the nil URL.
	BOOL successfulSecurityScopedResourceAccess = [url startAccessingSecurityScopedResource];
	NSFileManager *fileManager = [NSFileManager defaultManager];
	if (url == nil || ![fileManager fileExistsAtPath:(url.path ?: @"")]) {
		if (successfulSecurityScopedResourceAccess) [url stopAccessingSecurityScopedResource];
		NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
		userInfo[NSLocalizedDescriptionKey] = NSLocalizedString(@"The file does not exist.", @"Error when a file to remove is missing.");
		if (url != nil) userInfo[NSURLErrorKey] = url;
		NSError *error = [NSError errorWithDomain:NSCocoaErrorDomain
											code:NSFileNoSuchFileError
										userInfo:userInfo];
		if (completion != nil) completion(error);
		return;
	}

	NSFileCoordinator *fileCoordinator = [[NSFileCoordinator alloc] init];

	NSFileAccessIntent *writing = [NSFileAccessIntent writingIntentWithURL: url
																   options: NSFileCoordinatorWritingForDeleting];
	NSArray *intents = [[NSArray alloc] initWithObjects:writing, nil];
	[fileCoordinator coordinateAccessWithIntents:intents
										   queue:[self queue]
									  byAccessor:^(NSError *accessError) {
		if (accessError) {
			os_log_debug(GetFileManagerLog(), "Error: %@", accessError);
			if (completion != nil) completion(accessError);
			return;
		}
		NSError *error = nil;
		BOOL successfulDelete = [fileManager removeItemAtURL:writing.URL error:&error];
		if (error != nil) {
			os_log_debug(GetFileManagerLog(), "Error: %@", error);
		}
		if (successfulSecurityScopedResourceAccess) [url stopAccessingSecurityScopedResource];
		if (completion != nil) completion(successfulDelete ? nil : error);
	}];
}

#pragma mark - Convenience

+ (NSOperationQueue *)queue {
	static NSOperationQueue *queue;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		queue = [[NSOperationQueue alloc] init];
	});
	return queue;
}

@end
