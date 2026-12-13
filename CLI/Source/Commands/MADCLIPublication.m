//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

#import "MADCLIPublication.h"
#import "MADCLIGenerations.h"

#import <MAD/MADQLError.h>

#import <Foundation/NSData.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSPathUtilities.h>
#import <Foundation/NSString.h>

#include <errno.h>
#include <fcntl.h>

#if defined(_WIN32)
#include <io.h>
#include <windows.h>
#define MADCLICloseDescriptor _close
#else
#include <sys/file.h>
#include <unistd.h>
#define MADCLICloseDescriptor close
#endif

NSString * const MADCLIPublicationCommittedGenerationErrorKey = @"MADCLIPublicationCommittedGeneration";
NSString * const MADCLIPublicationPreviousGenerationErrorKey = @"MADCLIPublicationPreviousGeneration";
NSString * const MADCLIPublicationRollbackFailedErrorKey = @"MADCLIPublicationRollbackFailed";

static int MADCLIOpenPublicationLock(NSString *cacheDirectory) {
	NSString *lockPath = [cacheDirectory stringByAppendingPathComponent: @".publication.lock"];
#if defined(_WIN32)
	return _open(lockPath.fileSystemRepresentation, _O_CREAT | _O_RDWR | _O_BINARY, _S_IREAD | _S_IWRITE);
#else
	return open(lockPath.fileSystemRepresentation, O_CREAT | O_RDWR, 0600);
#endif
}

static BOOL MADCLILockPublication(int descriptor) {
#if defined(_WIN32)
	HANDLE handle = (HANDLE)_get_osfhandle(descriptor);
	if (handle == INVALID_HANDLE_VALUE) return NO;
	OVERLAPPED overlapped = {0};
	return LockFileEx(handle, LOCKFILE_EXCLUSIVE_LOCK, 0, 1, 0, &overlapped) != 0;
#else
	return flock(descriptor, LOCK_EX) == 0;
#endif
}

static void MADCLIUnlockPublication(int descriptor) {
#if defined(_WIN32)
	HANDLE handle = (HANDLE)_get_osfhandle(descriptor);
	if (handle == INVALID_HANDLE_VALUE) return;
	OVERLAPPED overlapped = {0};
	UnlockFileEx(handle, 0, 1, 0, &overlapped);
#else
	flock(descriptor, LOCK_UN);
#endif
}

static NSError *MADCLIPublicationError(NSString *message,
									   NSString *committedGeneration,
									   NSString *previousGeneration,
									   NSError *underlying,
									   BOOL rollbackFailed) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = message;
	userInfo[MADQLDiagnosticCodeErrorKey] = @"E_GENERATION";
	userInfo[MADQLPhaseErrorKey] = @"refresh";
	if (underlying != nil) userInfo[NSUnderlyingErrorKey] = underlying;
	if (committedGeneration.length > 0) {
		userInfo[MADCLIPublicationCommittedGenerationErrorKey] = committedGeneration;
	}
	if (previousGeneration.length > 0) {
		userInfo[MADCLIPublicationPreviousGenerationErrorKey] = previousGeneration;
	}
	if (rollbackFailed) userInfo[MADCLIPublicationRollbackFailedErrorKey] = @YES;
	return [NSError errorWithDomain: MADQLErrorDomain code: MADQLErrorOutput userInfo: userInfo];
}

static BOOL MADCLIRestoreData(NSURL *url, NSData *data, BOOL existed, NSError **error) {
	if (existed) {
		if (data == nil) {
			if (error) *error = [NSError errorWithDomain: NSPOSIXErrorDomain code: EIO userInfo: @{
				NSLocalizedDescriptionKey: @"The previous publication snapshot could not be read." }];
			return NO;
		}
		return [data writeToURL: url options: NSDataWritingAtomic error: error];
	}
	if (![[NSFileManager defaultManager] removeItemAtURL: url error: error] &&
		[[NSFileManager defaultManager] fileExistsAtPath: url.path]) {
		return NO;
	}
	if (error) *error = nil;
	return YES;
}

static void MADCLIRemoveGenerationFiles(NSURL *cacheDirectory, NSArray<NSString *> *generations) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	for (NSString *generation in generations) {
		if (generation.length == 0) continue;
		[fileManager removeItemAtURL: [cacheDirectory URLByAppendingPathComponent:
			[generation stringByAppendingPathExtension: @"maddb"]] error: NULL];
		[fileManager removeItemAtURL: [cacheDirectory URLByAppendingPathComponent:
			[generation stringByAppendingPathExtension: @"mdcache"]] error: NULL];
	}
}

BOOL MADCLIRefreshWithReceipt(id<MADDocumentDataProtocol> document,
							  BOOL (^refreshBlock)(NSError **error),
							  NSError **error) {
	if (document == nil || refreshBlock == nil) {
		if (error) *error = MADCLIPublicationError(@"The refresh has no document or refresh block.", nil, nil, nil, NO);
		return NO;
	}
	if (!MADCLIDocumentSupportsGenerationReceipts(document)) {
		return refreshBlock(error);
	}

	NSURL *stableURL = document.urlDataTableCache;
	if (stableURL == nil) {
		if (error) *error = MADCLIPublicationError(@"The document has no cache location.", nil, nil, nil, NO);
		return NO;
	}
	NSURL *cacheDirectory = [stableURL URLByDeletingLastPathComponent];
	NSURL *manifestURL = [cacheDirectory URLByAppendingPathComponent: @"generation.json"];
	if (![[NSFileManager defaultManager] createDirectoryAtURL: cacheDirectory
								  withIntermediateDirectories: YES
												   attributes: @{ NSFilePosixPermissions: @(0700) }
														error: error]) {
		return NO;
	}

	int lockDescriptor = MADCLIOpenPublicationLock(cacheDirectory.path);
	if (lockDescriptor < 0 || !MADCLILockPublication(lockDescriptor)) {
		if (lockDescriptor >= 0) MADCLICloseDescriptor(lockDescriptor);
		if (error) *error = MADCLIPublicationError(@"The document publication lock could not be acquired.", nil, nil, nil, NO);
		return NO;
	}

	NSFileManager *fileManager = [NSFileManager defaultManager];
	BOOL hadStable = [fileManager fileExistsAtPath: stableURL.path];
	BOOL hadManifest = [fileManager fileExistsAtPath: manifestURL.path];
	NSError *snapshotError = nil;
	NSData *stableSnapshot = hadStable ? [NSData dataWithContentsOfURL: stableURL options: 0 error: &snapshotError] : nil;
	NSData *manifestSnapshot = hadManifest ? [NSData dataWithContentsOfURL: manifestURL options: 0 error: &snapshotError] : nil;
	if (snapshotError != nil || (hadStable && stableSnapshot == nil) || (hadManifest && manifestSnapshot == nil)) {
		MADCLIUnlockPublication(lockDescriptor);
		MADCLICloseDescriptor(lockDescriptor);
		if (error) *error = MADCLIPublicationError(@"The previous publication could not be snapshotted; nothing was refreshed.",
												   nil, nil, snapshotError, NO);
		return NO;
	}
	NSString *previousGeneration = document.currentResult.identifier;

	NSError *refreshError = nil;
	if (!refreshBlock(&refreshError)) {
		// The engine reports a failed refresh before publication, but a partial
		// publish can still have replaced the stable map.  Put the snapshotted
		// pair back so every reader keeps the prior generation.
		NSError *stableRestoreError = nil;
		NSError *manifestRestoreError = nil;
		BOOL stableRestored = MADCLIRestoreData(stableURL, stableSnapshot, hadStable, &stableRestoreError);
		BOOL manifestRestored = MADCLIRestoreData(manifestURL, manifestSnapshot, hadManifest, &manifestRestoreError);
		BOOL rollbackFailed = !stableRestored || !manifestRestored;
		MADCLIUnlockPublication(lockDescriptor);
		MADCLICloseDescriptor(lockDescriptor);
		if (error) {
			*error = rollbackFailed
				? MADCLIPublicationError(@"The refresh failed and the prior publication could not be restored.",
										  nil, previousGeneration,
										  refreshError ?: stableRestoreError ?: manifestRestoreError, YES)
				: (refreshError ?: MADQLErrorMake(MADQLErrorSource, @"E_SOURCE",
												  @"The refresh failed without an error.", @"refresh", nil, nil));
		}
		return NO;
	}

	NSMutableArray<NSString *> *attemptedGenerations = [NSMutableArray array];
	MADDataResult *root = document.currentResult;
	if (root.identifier.length > 0) [attemptedGenerations addObject: root.identifier];
	for (NSNumber *identifier in document.nodeResults) {
		MADDataResult *node = document.nodeResults[identifier];
		if (node.identifier.length > 0) [attemptedGenerations addObject: node.identifier];
	}

	NSError *receiptError = nil;
	NSDictionary *receipt = nil;
	BOOL receiptWritten = MADCLIWriteGenerationManifest(document, &receiptError);
	if (receiptWritten) {
		MADCLIReceiptState state = MADCLIReadReceipt(document, &receipt, &receiptError);
		receiptWritten = state == MADCLIReceiptStateValid;
	}
	if (receiptWritten) {
		MADCLIUnlockPublication(lockDescriptor);
		MADCLICloseDescriptor(lockDescriptor);
		return YES;
	}

	// The engine committed rows, but the receipt is not a valid publication.
	// Restore the prior stable map and receipt so readers and the app see the
	// same previous publication, then remove the unreferenced new files.  If the
	// restore fails, report the committed generation rather than pretending the
	// refresh did not happen.
	NSError *rollbackError = nil;
	NSError *stableRestoreError = nil;
	NSError *manifestRestoreError = nil;
	BOOL stableRestored = MADCLIRestoreData(stableURL, stableSnapshot, hadStable, &stableRestoreError);
	BOOL manifestRestored = MADCLIRestoreData(manifestURL, manifestSnapshot, hadManifest, &manifestRestoreError);
	rollbackError = stableRestoreError ?: manifestRestoreError;
	BOOL rollbackFailed = !stableRestored || !manifestRestored;
	if (!rollbackFailed) {
		[document resetCache];
		MADCLIRemoveGenerationFiles(cacheDirectory, attemptedGenerations);
	}

	MADCLIUnlockPublication(lockDescriptor);
	MADCLICloseDescriptor(lockDescriptor);
	NSString *message = rollbackFailed
		? [NSString stringWithFormat: @"The result was written, but its generation receipt failed (%@) and the previous publication could not be restored; generation %@ may be committed.",
		   receiptError.localizedDescription ?: @"unknown error", root.identifier ?: @"?"]
		: [NSString stringWithFormat: @"The generation receipt could not be committed (%@); the previous publication was restored.",
		   receiptError.localizedDescription ?: @"unknown error"];
	if (error) *error = MADCLIPublicationError(message,
											   rollbackFailed ? root.identifier : nil,
											   previousGeneration,
											   receiptError,
											   rollbackFailed);
	return NO;
}
