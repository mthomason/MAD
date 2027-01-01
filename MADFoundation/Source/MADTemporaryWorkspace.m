//
//  MADTemporaryWorkspace.m
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADTemporaryWorkspace.h"
#import "MADURLFactory.h"

#import <Foundation/NSFileManager.h>
#import <Foundation/NSURL.h>
#import <Foundation/NSUUID.h>
#import <Foundation/NSCharacterSet.h>

#include <errno.h>
#include <limits.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

#if defined(_WIN32)
#include <io.h>
#include <windows.h>
#include "MADWindowsSecurity.h"
#else
#include <dirent.h>
#include <fcntl.h>
#include <unistd.h>
#ifndef O_CLOEXEC
#define O_CLOEXEC 0
#endif
#ifndef O_NOFOLLOW
#define O_NOFOLLOW 0
#endif
#ifndef O_DIRECTORY
#define O_DIRECTORY 0
#endif
#ifndef AT_REMOVEDIR
#define AT_REMOVEDIR 0x200
#endif
#endif

NSString * const MADTemporaryWorkspaceErrorDomain = @"com.everydayapps.mad.temporaryworkspace";

static NSError *MADWorkspaceError(MADTemporaryWorkspaceErrorCode code, NSString *message, NSError *underlying) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = message ?: @"The temporary workspace could not be prepared.";
	if (underlying != nil) userInfo[NSUnderlyingErrorKey] = underlying;
	return [NSError errorWithDomain: MADTemporaryWorkspaceErrorDomain code: code userInfo: userInfo];
}

typedef struct {
	BOOL valid;
#if defined(_WIN32)
	DWORD volumeSerial;
	DWORD fileIndexHigh;
	DWORD fileIndexLow;
#else
	dev_t device;
	ino_t inode;
#endif
} MADWorkspaceIdentity;

@implementation MADTemporaryWorkspace {
	NSURL *_URL;
	NSString *_purpose;
	MADWorkspaceIdentity _identity;
	BOOL _relinquished;
}

+ (NSString *)sanitizedPurpose:(NSString *)purpose {
	NSString *lower = purpose.lowercaseString ?: @"";
	NSMutableString *clean = [NSMutableString stringWithCapacity:MIN(lower.length, (NSUInteger)24)];
	NSCharacterSet *digits = [NSCharacterSet decimalDigitCharacterSet];
	for (NSUInteger i = 0; i < lower.length && clean.length < 24; i++) {
		unichar c = [lower characterAtIndex:i];
		if ((c >= 'a' && c <= 'z') || [digits characterIsMember:c]) {
			[clean appendFormat:@"%C", c];
		} else if (c == '-' || c == '_' || c == ' ') {
			if (clean.length > 0 && [clean characterAtIndex:clean.length - 1] != '-') {
				[clean appendString:@"-"];
			}
		}
	}
	while (clean.length > 0 && [clean characterAtIndex:clean.length - 1] == '-') {
		[clean deleteCharactersInRange:NSMakeRange(clean.length - 1, 1)];
	}
	return clean.length > 0 ? clean : @"workspace";
}

+ (nullable instancetype)workspaceWithPurpose:(NSString *)purpose
										error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (purpose.length == 0) {
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorInvalidPurpose,
			@"A temporary workspace needs a purpose.", nil);
		return nil;
	}
	NSURL *root = [MADURLFactory newURLLocalTemporaryDirectory];
	if (root == nil || !root.isFileURL || root.path.length == 0) {
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorTemporaryRootUnavailable,
			@"The platform temporary directory is unavailable.", nil);
		return nil;
	}
	NSFileManager *fileManager = [NSFileManager defaultManager];
	BOOL rootIsDirectory = NO;
	if (![fileManager fileExistsAtPath:root.path isDirectory:&rootIsDirectory]) {
		NSError *createError = nil;
#if defined(_WIN32)
		BOOL created = [fileManager createDirectoryAtPath:root.path withIntermediateDirectories:YES attributes:nil error:&createError];
#else
		BOOL created = [fileManager createDirectoryAtPath:root.path withIntermediateDirectories:YES
											  attributes:@{ NSFilePosixPermissions: @0700 } error:&createError];
#endif
		if (!created) {
			if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorTemporaryRootUnavailable,
				@"The platform temporary directory could not be created.", createError);
			return nil;
		}
		rootIsDirectory = YES;
	}
	if (!rootIsDirectory) {
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorTemporaryRootUnavailable,
			@"The platform temporary location is not a directory.", nil);
		return nil;
	}
	NSString *cleanPurpose = [self sanitizedPurpose:purpose];
	for (int attempt = 0; attempt < 32; attempt++) {
		NSString *name = [NSString stringWithFormat:@"mad-%@-%@", cleanPurpose, NSUUID.UUID.UUIDString.lowercaseString];
		NSURL *url = [root URLByAppendingPathComponent:name isDirectory:YES];
		MADWorkspaceIdentity identity;
		memset(&identity, 0, sizeof(identity));
		if ([self createPrivateDirectoryAtURL:url identity:&identity error:NULL]) {
			MADTemporaryWorkspace *workspace = [[self alloc] init];
			workspace->_URL = [url copy];
			workspace->_purpose = [cleanPurpose copy];
			workspace->_identity = identity;
			workspace->_relinquished = NO;
			return workspace;
		}
		if (errno != EEXIST) break;
	}
	if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorIO,
		@"The temporary workspace could not be created privately.", nil);
	return nil;
}

+ (BOOL)createPrivateDirectoryAtURL:(NSURL *)url identity:(MADWorkspaceIdentity *)identity error:(NSError **)error {
	NSString *path = url.path;
	if (path.length == 0) {
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorIO,
			@"The workspace path is empty.", nil);
		return NO;
	}
#if defined(_WIN32)
	MADWinIdentity user;
	if (!MADWinIdentityInit(&user)) {
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorIO,
			@"The current Windows user identity could not be read.", nil);
		return NO;
	}
	PSECURITY_DESCRIPTOR descriptor = NULL;
	DWORD code = 0;
	if (!MADWinMakePrivateSecurityDescriptor(&user, YES, &descriptor, &code)) {
		MADWinIdentityFree(&user);
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorIO,
			@"The private workspace access control could not be prepared.", nil);
		return NO;
	}
	SECURITY_ATTRIBUTES attributes;
	attributes.nLength = sizeof(SECURITY_ATTRIBUTES);
	attributes.lpSecurityDescriptor = descriptor;
	attributes.bInheritHandle = FALSE;
	wchar_t *wide = MADWinWidePath(path);
	BOOL created = wide != NULL && CreateDirectoryW(wide, &attributes) != 0;
	DWORD createError = created ? 0 : GetLastError();
	if (created) {
		// Confirm the directory on disk carries only the protected owner DACL.
		HANDLE handle = CreateFileW(wide, READ_CONTROL | FILE_READ_ATTRIBUTES,
			FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
			FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
		BOOL ok = NO;
		if (handle != INVALID_HANDLE_VALUE) {
			BY_HANDLE_FILE_INFORMATION info;
			memset(&info, 0, sizeof(info));
			if (GetFileInformationByHandle(handle, &info) &&
				(info.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0 &&
				(info.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) == 0) {
				identity->valid = YES;
				identity->volumeSerial = info.dwVolumeSerialNumber;
				identity->fileIndexHigh = info.nFileIndexHigh;
				identity->fileIndexLow = info.nFileIndexLow;
				ok = YES;
			}
			CloseHandle(handle);
		}
		if (!ok) {
			RemoveDirectoryW(wide);
			createError = ERROR_IO_DEVICE;
			created = NO;
		}
	}
	free(wide);
	LocalFree(descriptor);
	MADWinIdentityFree(&user);
	if (!created) {
		if (createError == ERROR_ALREADY_EXISTS) {
			// Signal the caller's retry loop without conflating other errors.
			errno = EEXIST;
		} else {
			errno = 0;
		}
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorIO,
			@"The temporary workspace directory could not be created privately.", nil);
		return NO;
	}
	return YES;
#else
	if (mkdir(path.fileSystemRepresentation, 0700) != 0) {
		int code = errno;
		if (code != EEXIST) {
			if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorIO,
				@"The temporary workspace directory could not be created privately.", nil);
		}
		errno = code;
		return NO;
	}
	int fd = open(path.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
	if (fd < 0) {
		rmdir(path.fileSystemRepresentation);
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorIO,
			@"The new workspace directory could not be opened safely.", nil);
		return NO;
	}
	struct stat info;
	BOOL ok = fstat(fd, &info) == 0 && S_ISDIR(info.st_mode) &&
		info.st_uid == geteuid() && fchmod(fd, 0700) == 0 &&
		fstat(fd, &info) == 0 && S_ISDIR(info.st_mode) &&
		(info.st_mode & (S_IRWXG | S_IRWXO)) == 0;
	if (ok) {
		identity->valid = YES;
		identity->device = info.st_dev;
		identity->inode = info.st_ino;
	}
	close(fd);
	if (!ok) {
		rmdir(path.fileSystemRepresentation);
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorNotOwnerPrivate,
			@"The temporary workspace directory could not be made owner-private.", nil);
		return NO;
	}
	return YES;
#endif
}

- (void)dealloc {
	// Deliberately no filesystem work: the owner must relinquish explicitly
	// after closing stores and file handles; abandoned work stays intact.
}

- (NSURL *)URL {
	return _URL;
}

- (NSString *)purpose {
	return _purpose;
}

#if defined(_WIN32)
- (BOOL)inspectIdentityAtPath:(NSString *)path identity:(MADWorkspaceIdentity *)identity outIsDirectory:(BOOL *)outIsDirectory {
	if (identity != NULL) memset(identity, 0, sizeof(*identity));
	if (outIsDirectory != NULL) *outIsDirectory = NO;
	if (path.length == 0) return NO;
	wchar_t *wide = MADWinWidePath(path);
	if (wide == NULL) return NO;
	DWORD attributes = GetFileAttributesW(wide);
	if (attributes == INVALID_FILE_ATTRIBUTES ||
		(attributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0 ||
		(attributes & FILE_ATTRIBUTE_DIRECTORY) == 0) {
		free(wide);
		return NO;
	}
	HANDLE handle = CreateFileW(wide, READ_CONTROL | FILE_READ_ATTRIBUTES,
		FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
		FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
	free(wide);
	if (handle == INVALID_HANDLE_VALUE) return NO;
	BY_HANDLE_FILE_INFORMATION information;
	BOOL ok = GetFileInformationByHandle(handle, &information);
	// Verify the protected current-user DACL has not been replaced or widened.
	if (ok) {
		PSID owner = NULL;
		PACL dacl = NULL;
		PSECURITY_DESCRIPTOR descriptor = NULL;
		DWORD result = GetSecurityInfo(handle, SE_FILE_OBJECT,
			OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
			&owner, NULL, &dacl, NULL, &descriptor);
		if (result != ERROR_SUCCESS || owner == NULL || dacl == NULL) {
			ok = NO;
		} else {
			SECURITY_DESCRIPTOR_CONTROL control = 0;
			DWORD revision = 0;
			if (!GetSecurityDescriptorControl(descriptor, &control, &revision) ||
				(control & SE_DACL_PROTECTED) == 0) {
				ok = NO;
			}
			MADWinIdentity user;
			BOOL identityReady = MADWinIdentityInit(&user);
			if (!identityReady || !MADWinOwnerIsCurrentUser(owner, &user)) ok = NO;
			if (ok && !MADWinVisitDacl(dacl, ^BOOL(ACE_HEADER *header, PSID sid, ACCESS_MASK mask) {
				(void)mask;
				if (header->AceType == ACCESS_ALLOWED_ACE_TYPE) {
					return MADWinSidIsAllowed(sid, &user);
				}
				if (header->AceType == ACCESS_DENIED_ACE_TYPE) return sid != NULL;
				return NO;
			})) ok = NO;
			if (identityReady) MADWinIdentityFree(&user);
		}
		if (descriptor != NULL) LocalFree(descriptor);
	}
	CloseHandle(handle);
	if (!ok) return NO;
	if (identity != NULL) {
		identity->valid = YES;
		identity->volumeSerial = information.dwVolumeSerialNumber;
		identity->fileIndexHigh = information.nFileIndexHigh;
		identity->fileIndexLow = information.nFileIndexLow;
	}
	if (outIsDirectory != NULL) *outIsDirectory = YES;
	return YES;
}
#else
- (BOOL)inspectIdentityAtPath:(NSString *)path identity:(MADWorkspaceIdentity *)identity outIsDirectory:(BOOL *)outIsDirectory {
	if (identity != NULL) memset(identity, 0, sizeof(*identity));
	if (outIsDirectory != NULL) *outIsDirectory = NO;
	if (path.length == 0) return NO;
	struct stat info;
	if (lstat(path.fileSystemRepresentation, &info) != 0) return NO;
	if (S_ISLNK(info.st_mode) || !S_ISDIR(info.st_mode)) return NO;
	if (info.st_uid != geteuid() || (info.st_mode & (S_IRWXG | S_IRWXO)) != 0) return NO;
	if (identity != NULL) {
		identity->valid = YES;
		identity->device = info.st_dev;
		identity->inode = info.st_ino;
	}
	if (outIsDirectory != NULL) *outIsDirectory = YES;
	return YES;
}
#endif

- (BOOL)isOwnedAndPresent {
	if (_relinquished || _URL == nil || !_identity.valid) return NO;
	MADWorkspaceIdentity current;
	BOOL isDirectory = NO;
	if (![self inspectIdentityAtPath:_URL.path identity:&current outIsDirectory:&isDirectory] || !isDirectory) return NO;
#if defined(_WIN32)
	return current.valid && current.volumeSerial == _identity.volumeSerial &&
		current.fileIndexHigh == _identity.fileIndexHigh && current.fileIndexLow == _identity.fileIndexLow;
#else
	return current.valid && current.device == _identity.device && current.inode == _identity.inode;
#endif
}

- (BOOL)ensureDirectoryWithError:(NSError * _Nullable __autoreleasing *)error {
	if (_relinquished) {
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorNotOwned,
			@"The workspace was already relinquished.", nil);
		return NO;
	}
	if ([self isOwnedAndPresent]) return YES;
	BOOL isDirectory = NO;
	MADWorkspaceIdentity current;
	if ([self inspectIdentityAtPath:_URL.path identity:&current outIsDirectory:&isDirectory]) {
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorNotOwned,
			@"The workspace path now names a different directory; it was not adopted.", nil);
		return NO;
	}
#if defined(_WIN32)
	if ([[NSFileManager defaultManager] fileExistsAtPath:_URL.path]) {
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorNotOwned,
			@"The workspace path now names a different object; it was not adopted.", nil);
		return NO;
	}
#else
	struct stat probe;
	if (lstat(_URL.path.fileSystemRepresentation, &probe) == 0) {
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorNotOwned,
			@"The workspace path now names a different object; it was not adopted.", nil);
		return NO;
	}
#endif
	MADWorkspaceIdentity fresh;
	memset(&fresh, 0, sizeof(fresh));
	if (![MADTemporaryWorkspace createPrivateDirectoryAtURL:_URL identity:&fresh error:error]) return NO;
	_identity = fresh;
	return YES;
}

- (BOOL)clearContentsWithError:(NSError * _Nullable __autoreleasing *)error {
	if (![self isOwnedAndPresent]) {
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorNotOwned,
			@"The workspace is not the directory this owner acquired.", nil);
		return NO;
	}
	NSFileManager *manager = [NSFileManager defaultManager];
	NSError *listError = nil;
	NSArray<NSURL *> *children = [manager contentsOfDirectoryAtURL:_URL
										   includingPropertiesForKeys:nil
															  options:0
																error:&listError];
	if (children == nil) {
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorIO,
			@"The workspace contents could not be listed.", listError);
		return NO;
	}
	for (NSURL *child in children) {
		NSError *removeError = nil;
		if (![manager removeItemAtURL:child error:&removeError]) {
			if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorIO,
				@"A workspace item could not be removed.", removeError);
			return NO;
		}
	}
	return YES;
}

- (BOOL)removeContentsAtDirectoryDescriptor:(int)dirfd error:(NSError **)error {
#if !defined(_WIN32)
	int scanFD = dup(dirfd);
	if (scanFD < 0) return NO;
	DIR *directory = fdopendir(scanFD);
	if (directory == NULL) {
		close(scanFD);
		return NO;
	}
	BOOL ok = YES;
	struct dirent *entry;
	while (ok && (entry = readdir(directory)) != NULL) {
		const char *name = entry->d_name;
		if (strcmp(name, ".") == 0 || strcmp(name, "..") == 0) continue;
		struct stat info;
		if (fstatat(dirfd, name, &info, AT_SYMLINK_NOFOLLOW) != 0) { ok = NO; break; }
		if (S_ISDIR(info.st_mode)) {
			int childFD = openat(dirfd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
			if (childFD < 0) { ok = NO; break; }
			struct stat childInfo;
			if (fstat(childFD, &childInfo) != 0 || childInfo.st_dev != info.st_dev || childInfo.st_ino != info.st_ino) {
				close(childFD);
				ok = NO;
				break;
			}
			ok = [self removeContentsAtDirectoryDescriptor:childFD error:NULL];
			close(childFD);
			if (ok && unlinkat(dirfd, name, AT_REMOVEDIR) != 0) ok = NO;
		} else if (unlinkat(dirfd, name, 0) != 0) {
			ok = NO;
		}
	}
	closedir(directory);
	if (!ok && error) {
		*error = MADWorkspaceError(MADTemporaryWorkspaceErrorIO,
			@"The workspace contents could not be removed.", nil);
	}
	return ok;
#else
	(void)dirfd;
	(void)error;
	return NO;
#endif
}

- (BOOL)relinquishWithError:(NSError * _Nullable __autoreleasing *)error {
	if (_relinquished) return YES;
	if (![self isOwnedAndPresent]) {
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorNotOwned,
			@"The workspace is not the directory this owner acquired; it was left unchanged.", nil);
		return NO;
	}
#if defined(_WIN32)
	NSString *path = _URL.path;
	MADWorkspaceIdentity current;
	BOOL isDirectory = NO;
	if (![self inspectIdentityAtPath:path identity:&current outIsDirectory:&isDirectory] ||
		current.volumeSerial != _identity.volumeSerial ||
		current.fileIndexHigh != _identity.fileIndexHigh ||
		current.fileIndexLow != _identity.fileIndexLow) {
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorNotOwned,
			@"The workspace identity changed before removal; it was left unchanged.", nil);
		return NO;
	}
	// Verify the exact directory handle identity immediately before removal.
	wchar_t *wide = MADWinWidePath(path);
	if (wide == NULL) {
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorIO,
			@"The workspace path could not be encoded.", nil);
		return NO;
	}
	HANDLE handle = CreateFileW(wide, FILE_READ_ATTRIBUTES | DELETE,
		FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE, NULL, OPEN_EXISTING,
		FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
	BY_HANDLE_FILE_INFORMATION information;
	BOOL matches = handle != INVALID_HANDLE_VALUE &&
		GetFileInformationByHandle(handle, &information) &&
		information.dwVolumeSerialNumber == _identity.volumeSerial &&
		information.nFileIndexHigh == _identity.fileIndexHigh &&
		information.nFileIndexLow == _identity.fileIndexLow;
	if (handle != INVALID_HANDLE_VALUE) CloseHandle(handle);
	free(wide);
	if (!matches) {
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorNotOwned,
			@"The workspace identity changed before removal; it was left unchanged.", nil);
		return NO;
	}
	NSError *removeError = nil;
	if (![[NSFileManager defaultManager] removeItemAtURL:_URL error:&removeError]) {
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorIO,
			@"The workspace could not be removed.", removeError);
		return NO;
	}
	_relinquished = YES;
	_identity.valid = NO;
	return YES;
#else
	NSString *path = _URL.path;
	NSString *parent = path.stringByDeletingLastPathComponent;
	NSString *leaf = path.lastPathComponent;
	if (parent.length == 0 || leaf.length == 0) {
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorIO,
			@"The workspace path has no parent.", nil);
		return NO;
	}
	int parentFD = open(parent.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_CLOEXEC);
	if (parentFD < 0) {
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorIO,
			@"The workspace parent directory could not be opened.", nil);
		return NO;
	}
	struct stat parentInfo;
	if (fstat(parentFD, &parentInfo) != 0) {
		close(parentFD);
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorIO,
			@"The workspace parent directory could not be inspected.", nil);
		return NO;
	}
	struct stat leafInfo;
	if (fstatat(parentFD, leaf.fileSystemRepresentation, &leafInfo, AT_SYMLINK_NOFOLLOW) != 0 ||
		S_ISLNK(leafInfo.st_mode) || !S_ISDIR(leafInfo.st_mode) ||
		leafInfo.st_dev != _identity.device || leafInfo.st_ino != _identity.inode) {
		close(parentFD);
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorNotOwned,
			@"The workspace identity changed before removal; it was left unchanged.", nil);
		return NO;
	}
	int dirFD = openat(parentFD, leaf.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
	if (dirFD < 0) {
		close(parentFD);
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorIO,
			@"The workspace directory could not be opened safely.", nil);
		return NO;
	}
	struct stat dirInfo;
	BOOL matches = fstat(dirFD, &dirInfo) == 0 &&
		dirInfo.st_dev == _identity.device && dirInfo.st_ino == _identity.inode;
	BOOL cleared = NO;
	NSError *clearError = nil;
	if (matches) cleared = [self removeContentsAtDirectoryDescriptor:dirFD error:&clearError];
	close(dirFD);
	if (!matches) {
		close(parentFD);
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorNotOwned,
			@"The workspace identity changed before removal; it was left unchanged.", nil);
		return NO;
	}
	if (!cleared) {
		close(parentFD);
		if (error) *error = clearError ?: MADWorkspaceError(MADTemporaryWorkspaceErrorIO,
			@"The workspace contents could not be removed.", nil);
		return NO;
	}
	if (unlinkat(parentFD, leaf.fileSystemRepresentation, AT_REMOVEDIR) != 0) {
		int code = errno;
		close(parentFD);
		if (error) *error = MADWorkspaceError(MADTemporaryWorkspaceErrorIO,
			[NSString stringWithFormat:@"The workspace directory could not be removed: %s.", strerror(code)], nil);
		return NO;
	}
	close(parentFD);
	_relinquished = YES;
	_identity.valid = NO;
	return YES;
#endif
}

@end
