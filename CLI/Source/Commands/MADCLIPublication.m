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
#include <stdlib.h>

#if defined(_WIN32)
#include <io.h>
#include <windows.h>
#define MADCLICloseDescriptor _close
#else
#include <sys/file.h>
#include <unistd.h>
#define MADCLICloseDescriptor close
#endif

static BOOL MADCLIPathIsSameFile(NSString *left, NSString *right) {
	if (left.length == 0 || right.length == 0) return NO;
#if defined(_WIN32)
	const char *leftUTF8 = left.UTF8String;
	const char *rightUTF8 = right.UTF8String;
	if (leftUTF8 == NULL || rightUTF8 == NULL) return NO;
	int leftLength = MultiByteToWideChar(CP_UTF8, 0, leftUTF8, -1, NULL, 0);
	int rightLength = MultiByteToWideChar(CP_UTF8, 0, rightUTF8, -1, NULL, 0);
	if (leftLength <= 0 || rightLength <= 0) return NO;
	wchar_t *leftWide = calloc((size_t)leftLength, sizeof(wchar_t));
	wchar_t *rightWide = calloc((size_t)rightLength, sizeof(wchar_t));
	if (leftWide == NULL || rightWide == NULL) { free(leftWide); free(rightWide); return NO; }
	MultiByteToWideChar(CP_UTF8, 0, leftUTF8, -1, leftWide, leftLength);
	MultiByteToWideChar(CP_UTF8, 0, rightUTF8, -1, rightWide, rightLength);
	HANDLE leftHandle = CreateFileW(leftWide, FILE_READ_ATTRIBUTES,
									FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
									NULL, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, NULL);
	HANDLE rightHandle = CreateFileW(rightWide, FILE_READ_ATTRIBUTES,
									 FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
									 NULL, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, NULL);
	free(leftWide); free(rightWide);
	if (leftHandle == INVALID_HANDLE_VALUE || rightHandle == INVALID_HANDLE_VALUE) {
		if (leftHandle != INVALID_HANDLE_VALUE) CloseHandle(leftHandle);
		if (rightHandle != INVALID_HANDLE_VALUE) CloseHandle(rightHandle);
		return NO;
	}
	BY_HANDLE_FILE_INFORMATION leftInfo = {0}, rightInfo = {0};
	BOOL same = GetFileInformationByHandle(leftHandle, &leftInfo) &&
				GetFileInformationByHandle(rightHandle, &rightInfo) &&
				leftInfo.dwVolumeSerialNumber == rightInfo.dwVolumeSerialNumber &&
				leftInfo.nFileIndexHigh == rightInfo.nFileIndexHigh &&
				leftInfo.nFileIndexLow == rightInfo.nFileIndexLow;
	CloseHandle(leftHandle);
	CloseHandle(rightHandle);
	return same;
#else
	NSDictionary *leftAttributes = [[NSFileManager defaultManager] attributesOfItemAtPath: left error: NULL];
	NSDictionary *rightAttributes = [[NSFileManager defaultManager] attributesOfItemAtPath: right error: NULL];
	return leftAttributes != nil && rightAttributes != nil &&
		[leftAttributes[NSFileSystemFileNumber] isEqual: rightAttributes[NSFileSystemFileNumber]] &&
		[leftAttributes[NSFileSystemNumber] isEqual: rightAttributes[NSFileSystemNumber]];
#endif
}

BOOL MADCLIPreflightExportDestination(NSURL *outURL, NSURL *documentURL, NSError **error) {
	if (outURL == nil) return YES;
	NSString *outPath = outURL.path.stringByStandardizingPath;
	NSString *documentPath = documentURL.path.stringByStandardizingPath;
	if (outPath.length == 0) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_USAGE",
										   @"export needs a destination path.", @"output", nil, nil);
		return NO;
	}
	// A directory is a knowable failure, and on Windows the underlying atomic
	// write would replace an empty one with a regular file instead of failing.
	BOOL isDirectory = NO;
	if ([[NSFileManager defaultManager] fileExistsAtPath: outPath isDirectory: &isDirectory] && isDirectory) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
										   @"export needs a file path; the destination is a directory.",
										   @"output", nil, nil);
		return NO;
	}
	if (documentPath.length > 0 && [outPath isEqualToString: documentPath]) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_USAGE",
										   @"export refuses to overwrite its input document.", @"output", nil, nil);
		return NO;
	}
	if (documentPath.length > 0 && MADCLIPathIsSameFile(outPath, documentPath)) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_USAGE",
										   @"export refuses a destination that is a hard link to its input document.",
										   @"output", nil, nil);
		return NO;
	}
	NSError *directoryError = nil;
	if (![[NSFileManager defaultManager] createDirectoryAtURL: [outURL URLByDeletingLastPathComponent]
								 withIntermediateDirectories: YES
												  attributes: nil
													   error: &directoryError]) {
		if (error) *error = directoryError;
		return NO;
	}
	NSURL *probe = [[outURL URLByDeletingLastPathComponent] URLByAppendingPathComponent:
					 [NSString stringWithFormat: @".mad-export-probe-%@", NSUUID.UUID.UUIDString]];
	if (![[NSData data] writeToURL: probe options: NSDataWritingAtomic error: &directoryError]) {
		if (error) *error = directoryError;
		return NO;
	}
	[[NSFileManager defaultManager] removeItemAtURL: probe error: NULL];
	return YES;
}

@protocol MADCLIPublicationFileURLProvider <NSObject>
- (NSURL *)fileURL;
@end

NSString * const MADCLIPublicationCommittedGenerationErrorKey = @"MADCLIPublicationCommittedGeneration";
NSString * const MADCLIPublicationPreviousGenerationErrorKey = @"MADCLIPublicationPreviousGeneration";
NSString * const MADCLIPublicationRollbackFailedErrorKey = @"MADCLIPublicationRollbackFailed";

static int MADCLIOpenPublicationLock(NSString *cacheDirectory) {
	NSString *lockPath = [cacheDirectory stringByAppendingPathComponent: @".publication.lock"];
#if defined(_WIN32)
	const char *utf8 = lockPath.UTF8String;
	if (utf8 == NULL) return -1;
	int length = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (length <= 0) return -1;
	wchar_t *wide = calloc((size_t)length, sizeof(wchar_t));
	if (wide == NULL) return -1;
	MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, length);
	int descriptor = _wopen(wide, _O_CREAT | _O_RDWR | _O_BINARY, _S_IREAD | _S_IWRITE);
	free(wide);
	return descriptor;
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

static BOOL MADCLIStableUnchanged(NSURL *stableURL, NSData *snapshot, BOOL existed) {
	BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath: stableURL.path];
	if (existed != exists) return NO;
	if (!existed) return YES;
	NSData *current = [NSData dataWithContentsOfURL: stableURL options: 0 error: NULL];
	return current != nil && [current isEqualToData: snapshot];
}

static BOOL MADCLIStableReferencesGeneration(NSURL *stableURL, NSString *generation) {
	if (generation.length == 0) return NO;
	NSDictionary *map = [NSDictionary dictionaryWithContentsOfURL: stableURL];
	NSString *row = map[@"urlFastCache"];
	return [row isKindOfClass: [NSString class]] && [row isEqualToString:
		[generation stringByAppendingPathExtension: @"maddb"]];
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
	NSError *fingerprintError = nil;
	NSURL *definitionURL = [document respondsToSelector: @selector(fileURL)]
		? [(id<MADCLIPublicationFileURLProvider>)document fileURL] : nil;
	NSString *definitionFingerprint = MADCLIDocumentFingerprint(definitionURL, &fingerprintError);
	if (definitionFingerprint == nil) {
		MADCLIUnlockPublication(lockDescriptor);
		MADCLICloseDescriptor(lockDescriptor);
		if (error) *error = fingerprintError ?: MADQLErrorMake(MADQLErrorInput, @"E_INPUT",
															   @"The document definition could not be fingerprinted.",
															   @"refresh", nil, nil);
		return NO;
	}

	NSError *refreshError = nil;
	if (!refreshBlock(&refreshError)) {
		// The engine reports a failed refresh before publication, but a partial
		// publish can still have replaced the stable map.  Put the snapshotted
		// pair back so every reader keeps the prior generation.
		NSError *stableRestoreError = nil;
		NSError *manifestRestoreError = nil;
		BOOL stableRestored = YES;
		BOOL manifestRestored = YES;
		NSString *attempted = document.currentResult.identifier;
		BOOL foreignPublication = !MADCLIStableUnchanged(stableURL, stableSnapshot, hadStable) &&
								  (attempted.length == 0 ||
								   !MADCLIStableReferencesGeneration(stableURL, attempted));
		if (!foreignPublication) {
			stableRestored = MADCLIRestoreData(stableURL, stableSnapshot, hadStable, &stableRestoreError);
			manifestRestored = MADCLIRestoreData(manifestURL, manifestSnapshot, hadManifest, &manifestRestoreError);
		}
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
	BOOL receiptWritten = MADCLIWriteGenerationManifest(document, definitionFingerprint, &receiptError);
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
	BOOL stableRestored = YES;
	BOOL manifestRestored = YES;
	BOOL foreignPublication = !MADCLIStableUnchanged(stableURL, stableSnapshot, hadStable) &&
							  !MADCLIStableReferencesGeneration(stableURL, root.identifier);
	if (foreignPublication) {
		// A non-cooperating writer (serve or the app) published while this refresh
		// held the lock.  Restoring our snapshot would discard that publication.
		stableRestored = NO;
		manifestRestored = NO;
	} else {
		stableRestored = MADCLIRestoreData(stableURL, stableSnapshot, hadStable, &stableRestoreError);
		manifestRestored = MADCLIRestoreData(manifestURL, manifestSnapshot, hadManifest, &manifestRestoreError);
	}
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
