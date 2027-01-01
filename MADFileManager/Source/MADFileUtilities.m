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
#import <Foundation/NSFileHandle.h>
#import <Foundation/NSKeyedArchiver.h>
#import <Foundation/NSOperation.h>
#import <dispatch/dispatch.h>



static NSString * const MADPathComponentDocuments  = @"Documents";
static NSString * const MADPathComponentCache      = @"Cache";
static NSString * const MADPathComponentAppSupport = @"Application Support";
static NSString * const MADPathComponentTemporary  = @"Temporary";
static NSString * const MADPathComponentData       = @"Data";

#include <stdio.h>
#include <string.h>
#if defined(_WIN32)
#include <windows.h>
#else
#include <errno.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#if defined(__linux__)
#include <sys/syscall.h>
#endif
#endif

static NSError *MADFileDestinationExistsError(NSString *path) {
	return [NSError errorWithDomain:NSCocoaErrorDomain
							   code:NSFileWriteFileExistsError
						   userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"A file or directory already exists at the destination path.", @"Error when a destination already exists."),
									   NSFilePathErrorKey: path ?: @"" }];
}

static NSError *MADFileIOError(NSString *path, int code) {
	return [NSError errorWithDomain:NSPOSIXErrorDomain
							   code:code
						   userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat: NSLocalizedString(@"The file operation failed: %s.", @"File operation error with POSIX error text."), strerror(code)],
									   NSFilePathErrorKey: path ?: @"" }];
}

static BOOL MADFileErrorIndicatesExistingDestination(NSError *error, NSURL *destination) {
	if (error == nil) return NO;
	if ([error.domain isEqualToString:NSCocoaErrorDomain] && error.code == NSFileWriteFileExistsError) return YES;
	if ([error.domain isEqualToString:NSPOSIXErrorDomain] && error.code == EEXIST) return YES;
	return destination.path.length > 0 && [[NSFileManager defaultManager] fileExistsAtPath:destination.path];
}

/// Moves a regular file, package or directory without replacing an existing
/// destination.  POSIX link/unlink or renameat2(RENAME_NOREPLACE); Apple
/// renamex_np(RENAME_EXCL); Windows MoveFileExW without the replace flag.
static BOOL MADFileExclusiveMoveItemAtURL(NSURL *source, NSURL *destination, NSError **error) {
	if (source.path.length == 0 || destination.path.length == 0) {
		if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileNoSuchFileError
											userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"A source and destination path are required.", @"Move error when paths are missing.") }];
		return NO;
	}
#if defined(_WIN32)
	const char *fromUTF8 = source.path.UTF8String;
	const char *toUTF8 = destination.path.UTF8String;
	int fromLength = fromUTF8 != NULL ? MultiByteToWideChar(CP_UTF8, 0, fromUTF8, -1, NULL, 0) : 0;
	int toLength = toUTF8 != NULL ? MultiByteToWideChar(CP_UTF8, 0, toUTF8, -1, NULL, 0) : 0;
	wchar_t *from = fromLength > 0 ? calloc((size_t)fromLength, sizeof(wchar_t)) : NULL;
	wchar_t *to = toLength > 0 ? calloc((size_t)toLength, sizeof(wchar_t)) : NULL;
	BOOL moved = NO;
	DWORD code = ERROR_INVALID_PARAMETER;
	if (from != NULL && to != NULL &&
		MultiByteToWideChar(CP_UTF8, 0, fromUTF8, -1, from, fromLength) > 0 &&
		MultiByteToWideChar(CP_UTF8, 0, toUTF8, -1, to, toLength) > 0) {
		moved = MoveFileExW(from, to, 0) != 0;
		code = moved ? 0 : GetLastError();
	}
	free(from);
	free(to);
	if (moved) return YES;
	if (error) {
		BOOL exists = (code == ERROR_FILE_EXISTS || code == ERROR_ALREADY_EXISTS ||
					   (destination.path.length > 0 && [[NSFileManager defaultManager] fileExistsAtPath:destination.path]));
		*error = exists ? MADFileDestinationExistsError(destination.path)
			: [NSError errorWithDomain:NSPOSIXErrorDomain code:(NSInteger)code
							userInfo:@{ NSLocalizedDescriptionKey:
				[NSString stringWithFormat: NSLocalizedString(@"The item could not be moved (Windows error %lu).", @"Move error with Windows error code."), (unsigned long)code],
				NSFilePathErrorKey: destination.path ?: @"" }];
	}
	return NO;
#elif defined(__APPLE__)
	if (renamex_np(source.path.fileSystemRepresentation, destination.path.fileSystemRepresentation,
				   RENAME_EXCL) == 0) return YES;
	int code = errno;
	if (error) {
		*error = code == EEXIST ? MADFileDestinationExistsError(destination.path)
			: MADFileIOError(destination.path, code);
	}
	return NO;
#else
	const char *from = source.path.fileSystemRepresentation;
	const char *to = destination.path.fileSystemRepresentation;
	if (from == NULL || to == NULL) {
		if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileReadInvalidFileNameError
											userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"The path cannot be encoded.", @"Error when a path cannot be encoded.") }];
		return NO;
	}
#if defined(__linux__) && defined(SYS_renameat2)
	if (syscall(SYS_renameat2, AT_FDCWD, from, AT_FDCWD, to, 1 /* RENAME_NOREPLACE */) == 0) return YES;
	int renameCode = errno;
	if (renameCode == EEXIST) {
		if (error) *error = MADFileDestinationExistsError(destination.path);
		return NO;
	}
	if (renameCode != ENOSYS && renameCode != EINVAL && renameCode != ENOTSUP && renameCode != EOPNOTSUPP) {
		if (error) *error = MADFileIOError(destination.path, renameCode);
		return NO;
	}
#else
	int renameCode = ENOSYS;
#endif
	struct stat info;
	if (lstat(from, &info) != 0) {
		if (error) *error = MADFileIOError(source.path, errno);
		return NO;
	}
	if (!S_ISREG(info.st_mode)) {
		if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteUnsupportedSchemeError
											userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"Only regular files can be moved without replacing a destination on this platform.", @"Move error for non-regular files.") }];
		return NO;
	}
	if (link(from, to) != 0) {
		int code = errno;
		if (error) *error = code == EEXIST ? MADFileDestinationExistsError(destination.path)
										   : MADFileIOError(destination.path, code);
		return NO;
	}
	if (unlink(from) != 0) {
		int code = errno;
		unlink(to);
		if (error) *error = MADFileIOError(source.path, code);
		return NO;
	}
	return YES;
#endif
}

static BOOL MADFileMoveExclusivelyCoordinated(NSURL *source, NSURL *destination, NSError **outError) {
	BOOL scoped = [source startAccessingSecurityScopedResource];
	__block BOOL moved = NO;
	__block NSError *operationError = nil;
	NSError *coordinationError = nil;
	NSFileCoordinator *coordinator = [[NSFileCoordinator alloc] initWithFilePresenter:nil];
	[coordinator coordinateWritingItemAtURL:source
									options:NSFileCoordinatorWritingForMoving
						   writingItemAtURL:destination
									options:0
									  error:&coordinationError
								 byAccessor:^(NSURL *accessorSource, NSURL *accessorDestination) {
		if (coordinationError != nil) { operationError = coordinationError; return; }
		NSError *moveError = nil;
		if (MADFileExclusiveMoveItemAtURL(accessorSource, accessorDestination, &moveError)) {
			moved = YES;
			[coordinator itemAtURL:accessorSource didMoveToURL:accessorDestination];
		} else {
			operationError = moveError;
		}
	}];
	if (scoped) [source stopAccessingSecurityScopedResource];
	if (!moved && outError != nil) *outError = operationError ?: coordinationError;
	return moved;
}

static BOOL MADFileCopyRegularFileContents(NSURL *source, NSURL *reservedDestination, NSError **error) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSDictionary *sourceAttributes = [manager attributesOfItemAtPath:source.path error:NULL];
	if (sourceAttributes != nil && ![sourceAttributes[NSFileType] isEqualToString:NSFileTypeRegular]) {
		if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteUnsupportedSchemeError
											userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"Only regular files can be duplicated without replacing an existing destination.", @"Duplicate error for non-regular files.") }];
		return NO;
	}
	BOOL scoped = [source startAccessingSecurityScopedResource];
	NSFileHandle *input = [NSFileHandle fileHandleForReadingAtPath:source.path];
	NSFileHandle *output = [NSFileHandle fileHandleForWritingAtPath:reservedDestination.path];
	BOOL copied = input != nil && output != nil;
	NSError *copyError = nil;
	if (!copied) {
		copyError = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileReadUnknownError
								   userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"The source or reserved destination could not be opened for copying.", @"Copy error when source or destination cannot be opened.") }];
	} else {
		@try {
			[output truncateFileAtOffset:0];
			while (YES) {
				NSData *chunk = [input readDataOfLength:65536];
				if (chunk.length == 0) break;
				[output writeData:chunk];
			}
			[output synchronizeFile];
		} @catch (NSException *exception) {
			copied = NO;
			copyError = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteUnknownError
									   userInfo:@{ NSLocalizedDescriptionKey:
				exception.reason ?: NSLocalizedString(@"The file copy failed while reading or writing.", @"Copy error fallback when no exception reason exists.") }];
		}
		@try { [input closeFile]; } @catch (__unused NSException *exception) { }
		@try { [output closeFile]; } @catch (__unused NSException *exception) { }
	}
	if (scoped) [source stopAccessingSecurityScopedResource];
	if (!copied) {
		if (error) *error = copyError;
		return NO;
	}
	NSMutableDictionary *attributesToCopy = [NSMutableDictionary dictionary];
	if (sourceAttributes[NSFileModificationDate] != nil) {
		attributesToCopy[NSFileModificationDate] = sourceAttributes[NSFileModificationDate];
	}
	if (sourceAttributes[NSFilePosixPermissions] != nil) {
		attributesToCopy[NSFilePosixPermissions] = sourceAttributes[NSFilePosixPermissions];
	}
	if (attributesToCopy.count > 0) {
		[manager setAttributes:attributesToCopy ofItemAtPath:reservedDestination.path error:NULL];
	}
	return YES;
}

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

		destinationURL = [MADURLFactory newURLWithUniqueFilenameForURL:destinationURL];
		
	}
	
	dispatch_queue_t defaultQueue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0ul);
	dispatch_async(defaultQueue, ^{
		[fileManager setUbiquitous:YES itemAtURL:sourceURL destinationURL:destinationURL error:nil];
	});
}

+ (void)createFileAtURL:(NSURL *)url
			 completion:(void (^)(NSError *))completion {
	if (url == nil || url.path.length == 0) {
		if (completion) completion([NSError errorWithDomain:NSCocoaErrorDomain code:NSFileNoSuchFileError
												   userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"A destination URL is required.", @"Create error when no destination is supplied.") }]);
		return;
	}
	NSFileCoordinator *fileCoordinator = [[NSFileCoordinator alloc] init];
	NSFileAccessIntent *writing = [NSFileAccessIntent writingIntentWithURL:url options:0];
	[fileCoordinator coordinateAccessWithIntents:@[writing]
										   queue:[self queue]
									  byAccessor:^(NSError *accessError) {
		if (accessError) {
			if (completion) completion(accessError);
			return;
		}
		NSNumber *zero = @0;
		NSError *archiveError = nil;
#if __APPLE__
		NSData *serializedListData = [NSKeyedArchiver archivedDataWithRootObject:zero requiringSecureCoding:YES error:&archiveError];
#else
		NSData *serializedListData = [NSKeyedArchiver archivedDataWithRootObject:zero requiringSecureCoding:NO error:&archiveError];
#endif
		if (archiveError != nil || serializedListData == nil) {
			os_log_error(OS_LOG_DEFAULT, "%s: Error archiving object: %@", __PRETTY_FUNCTION__, archiveError);
			if (completion) completion(archiveError ?: [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteUnknownError
																	  userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"The file contents could not be prepared.", @"Create error when initial contents cannot be archived.") }]);
			return;
		}
		// Exact-name creation: claim the user-chosen path without ever
		// replacing an existing document that appeared after the availability
		// check.  The reserved file is the destination the caller owns; write
		// the initial bytes in place and remove only our own reservation on
		// failure.
		NSError *reserveError = nil;
		NSURL *reserved = [MADURLFactory reserveFileURLForDesiredURL:writing.URL error:&reserveError];
		if (reserved == nil) {
			if (completion) completion(reserveError);
			return;
		}
		NSError *writeError = nil;
		BOOL success = [serializedListData writeToURL:reserved options:0 error:&writeError];
		if (!success) {
			[[NSFileManager defaultManager] removeItemAtURL:reserved error:NULL];
			if (completion) completion(writeError);
			return;
		}
		NSFileManager *manager = [NSFileManager defaultManager];
		NSError *setAttributesError = nil;
		[manager setAttributes:@{ NSFileExtensionHidden : @YES } ofItemAtPath:reserved.path error:&setAttributesError];
		if (setAttributesError != nil) {
			os_log_error(OS_LOG_DEFAULT, "%s: Error setting file attributes: %@", __PRETTY_FUNCTION__, setAttributesError);
		}
		if (completion) completion(nil);
	}];
}

+ (void)renameFileAtURL:(NSURL *)source toName:(NSString *)name
			 completion:(void (^)(NSURL *sourceURL, NSURL *newURL,
								  NSError *error))completion {
	if (source == nil || name.length == 0) {
		if (completion) completion(source, nil, [NSError errorWithDomain:NSCocoaErrorDomain
																   code:NSFileWriteInvalidFileNameError
															   userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"A source and new name are required.", @"Rename error when source or name is missing.") }]);
		return;
	}
	NSString *pathExtension = source.lastPathComponent.pathExtension;
	NSString *filename = pathExtension.length > 0 ? [name stringByAppendingPathExtension:pathExtension] : name;
	NSURL *desired = [source.URLByDeletingLastPathComponent URLByAppendingPathComponent:filename
																			isDirectory:NO];
	NSString *status = nil;
	NSError *errorGettingAttributes = nil;
	BOOL gotResourceValue = [source getResourceValue:&status forKey:NSURLUbiquitousItemDownloadingStatusKey
											   error:&errorGettingAttributes];
	BOOL currentUbiquitous = gotResourceValue &&
		[status isEqualToString:NSURLUbiquitousItemDownloadingStatusCurrent];

	// The suggestion is advisory; the exclusive move acquires the actual
	// destination.  If another operation claims that name first the move fails
	// without replacing it and the next available "name N" is attempted.
	void (^moveToUniqueDestination)(void) = ^{
		NSError *lastError = nil;
		for (NSUInteger attempt = 0; attempt < 100000; attempt++) {
			NSURL *destination = [MADURLFactory newURLWithUniqueFilenameForURL:desired];
			if (destination == nil) break;
			NSError *moveError = nil;
			if (MADFileMoveExclusivelyCoordinated(source, destination, &moveError)) {
				if (completion != nil) completion(source, destination, nil);
				return;
			}
			lastError = moveError;
			if (!MADFileErrorIndicatesExistingDestination(moveError, destination)) break;
		}
		if (lastError == nil) {
			lastError = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileWriteUnknownError
									   userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"No available destination name could be acquired.", @"Rename error after all retry attempts.") }];
		}
		if (completion != nil) completion(source, nil, lastError);
	};
	if (currentUbiquitous) {
		moveToUniqueDestination();
	} else {
		dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), moveToUniqueDestination);
	}
}

+ (void)moveRemoveFileAtURL:(NSURL *)source toUrl:(NSURL *)destination
	  completion:(void (^)(NSURL *, NSError *))completion {
	dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^(void) {
		[self moveFileAtURL:source toUrl:destination completion:^(NSURL *__unused result, NSError *error) {
			if (completion != nil) completion(destination, error);
		}];
	});
}

+ (void)moveFileAtURL:(NSURL *)source toUrl:(NSURL *)destination
								 completion:(void (^)(NSURL *result,
													  NSError *error))completion {
	NSError *moveError = nil;
	if (MADFileMoveExclusivelyCoordinated(source, destination, &moveError)) {
		if (completion != nil) completion(destination, nil);
		return;
	}
	if (completion != nil) completion(destination, moveError);
}

+ (void)duplicateFileAtURL:(NSURL *)url
				completion:(void (^)(NSURL *result, NSError *error))completion {
	if (url == nil) {
		if (completion) completion(nil, [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileNoSuchFileError
													   userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"A source URL is required.", @"Duplicate error when source is missing.") }]);
		return;
	}
	// Claim a unique destination atomically before reading the source.  The
	// reservation file is ours; its contents are replaced with a stream copy of
	// the source, and only that reservation is removed on failure, so
	// concurrent duplicates get distinct names and never overwrite each other or
	// an existing sibling.
	NSError *reserveError = nil;
	NSURL *destination = [MADURLFactory reserveUniqueFileURLForDesiredURL:url error:&reserveError];
	if (destination == nil) {
		if (completion) completion(nil, reserveError);
		return;
	}
	NSError *copyError = nil;
	if (!MADFileCopyRegularFileContents(url, destination, &copyError)) {
		[[NSFileManager defaultManager] removeItemAtURL:destination error:NULL];
		if (completion) completion(nil, copyError);
		return;
	}
	if (completion) completion(destination, nil);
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
