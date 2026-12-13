//
//  MADCredentialIndexStore.m
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import <MADFoundation/MADCredentialIndexStore.h>

#import <Foundation/NSDictionary.h>
#import <Foundation/NSData.h>
#import <Foundation/NSException.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/FoundationErrors.h>
#import <Foundation/NSUUID.h>
#import <Foundation/NSValue.h>
#import <Foundation/NSPathUtilities.h>
#import <Foundation/NSString.h>

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

#if defined(_WIN32)
#include <aclapi.h>
#include <io.h>
#include <windows.h>
#else
#include <sys/file.h>
#endif

NSString * const MADCredentialIndexStoreErrorDomain = @"com.everydayapps.mad.credential.index.store";

NSString * const MADCredentialIndexStoreExpectedRevisionErrorKey = @"MADCredentialIndexStoreExpectedRevision";
NSString * const MADCredentialIndexStoreActualRevisionErrorKey	= @"MADCredentialIndexStoreActualRevision";

static NSString * const MADCredentialIndexDirectoryName = @"credentials-v2";
static NSString * const MADCredentialIndexFileName = @"index.json";

static NSError *MADStoreError(MADCredentialIndexStoreErrorCode code,
							  NSString *message,
							  NSError *underlying) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = message;
	if (underlying != nil) {
		userInfo[NSUnderlyingErrorKey] = underlying;
	}
	return [NSError errorWithDomain:MADCredentialIndexStoreErrorDomain code:code userInfo:userInfo];
}

static NSError *MADStoreIOError(NSString *message, int errorNumber) {
	NSString *reason = errorNumber != 0
		? [NSString stringWithUTF8String:strerror(errorNumber)]
		: @"unknown error";
	NSString *description = [NSString stringWithFormat:@"%@: %@.", message, reason ?: @"unknown error"];
	return MADStoreError(MADCredentialIndexStoreErrorFileIO, description, nil);
}

static BOOL MADStorePathIsAbsolute(NSString *path) {
#if defined(_WIN32)
	if (path.length >= 3) {
		unichar first = [path characterAtIndex:0];
		BOOL drive = ((first >= 'A' && first <= 'Z') || (first >= 'a' && first <= 'z'))
				  && [path characterAtIndex:1] == ':';
		if (drive && ([path characterAtIndex:2] == '\\' || [path characterAtIndex:2] == '/')) {
			return YES;
		}
	}
	return [path hasPrefix:@"\\\\"] || [path hasPrefix:@"//"];
#else
	return [path hasPrefix:@"/"];
#endif
}

static NSString *MADStoreEnvironmentValue(const char *name) {
	const char *value = getenv(name);
	if (value == NULL || value[0] == '\0') {
		return nil;
	}
	return [NSString stringWithUTF8String:value];
}

/// Creates the missing components of `directory` 0700.  Every directory this
/// function creates is made private; an existing directory is made private
/// only when `privateIfExisting` is YES (the credentials directory itself).
static BOOL MADEnsureDirectory(NSString *directory, BOOL privateIfExisting, NSError **error) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	BOOL isDirectory = NO;
	BOOL exists = [fileManager fileExistsAtPath:directory isDirectory:&isDirectory];
	BOOL created = NO;
	if (exists && !isDirectory) {
		if (error) {
			*error = MADStoreError(MADCredentialIndexStoreErrorFileIO,
								   [NSString stringWithFormat:
									@"%@ is not a directory.", directory], nil);
		}
		return NO;
	}
	if (!exists) {
		NSString *parent = [directory stringByDeletingLastPathComponent];
		if (parent.length > 0 && ![parent isEqualToString:directory]) {
			if (!MADEnsureDirectory(parent, NO, error)) {
				return NO;
			}
		}
		NSError *createError = nil;
		if (![fileManager createDirectoryAtPath:directory
					withIntermediateDirectories:NO
									 attributes:@{ NSFilePosixPermissions : @(0700) }
										  error:&createError]) {
			// A concurrent creator is not a failure; the directory exists.
			BOOL nowDirectory = NO;
			if (![fileManager fileExistsAtPath:directory isDirectory:&nowDirectory]
				|| !nowDirectory) {
				if (error) {
					*error = MADStoreError(MADCredentialIndexStoreErrorFileIO,
										   [NSString stringWithFormat:
											@"The credentials directory %@ could not be created.", directory],
										   createError);
				}
				return NO;
			}
		} else {
			created = YES;
		}
	}
#if !defined(_WIN32)
	if (created || privateIfExisting) {
		if (chmod(directory.fileSystemRepresentation, 0700) != 0) {
			int errorNumber = errno;
			if (error) {
				*error = MADStoreIOError([NSString stringWithFormat:
										  @"The credentials directory %@ could not be made private", directory],
										 errorNumber);
			}
			return NO;
		}
	}
#else
	(void)created;
	(void)privateIfExisting;
#endif
	return YES;
}

#if defined(_WIN32)
static wchar_t *MADStoreCopyWidePath(NSString *path) {
	const char *utf8 = path.UTF8String;
	if (utf8 == NULL) {
		return NULL;
	}
	int count = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (count <= 0) {
		return NULL;
	}
	wchar_t *buffer = (wchar_t *)malloc(sizeof(wchar_t) * (size_t)count);
	if (buffer == NULL) {
		return NULL;
	}
	if (MultiByteToWideChar(CP_UTF8, 0, utf8, -1, buffer, count) <= 0) {
		free(buffer);
		return NULL;
	}
	return buffer;
}

static int MADStoreOpenExclusive(NSString *path) {
	wchar_t *wide = MADStoreCopyWidePath(path);
	if (wide == NULL) return -1;
	int descriptor = _wopen(wide, _O_WRONLY | _O_CREAT | _O_EXCL | _O_BINARY, _S_IREAD | _S_IWRITE);
	free(wide);
	return descriptor;
}

static void MADStoreRemovePath(NSString *path) {
	wchar_t *wide = MADStoreCopyWidePath(path);
	if (wide != NULL) _wunlink(wide);
	free(wide);
}
#else
static int MADStoreOpenExclusive(NSString *path) {
	return open(path.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL, 0600);
}

static void MADStoreRemovePath(NSString *path) {
	unlink(path.fileSystemRepresentation);
}
#endif

static BOOL MADSyncFileDescriptor(int descriptor) {
#if defined(_WIN32)
	return _commit(descriptor) == 0;
#else
	return fsync(descriptor) == 0;
#endif
}

static void MADStoreSyncDirectory(NSString *directory) {
#if !defined(_WIN32)
	int descriptor = open(directory.fileSystemRepresentation, O_RDONLY);
	if (descriptor >= 0) {
		fsync(descriptor);
		close(descriptor);
	}
#endif
}

static BOOL MADWriteDataAtomically(NSString *path, NSData *data, NSError **error) {
	NSString *directory = [path stringByDeletingLastPathComponent];
	if (!MADEnsureDirectory(directory, YES, error)) {
		return NO;
	}
	NSString *temporaryPath = [directory stringByAppendingPathComponent:
							   [NSString stringWithFormat:@".%@.%@.tmp",
								path.lastPathComponent, NSUUID.UUID.UUIDString]];
	int descriptor = MADStoreOpenExclusive(temporaryPath);
	if (descriptor < 0) {
		int errorNumber = errno;
		if (error) {
			*error = MADStoreIOError(@"The temporary credentials index could not be created", errorNumber);
		}
		return NO;
	}

	const uint8_t *bytes = (const uint8_t *)data.bytes;
	NSUInteger remaining = data.length;
	NSUInteger offset = 0;
	BOOL writeSucceeded = YES;
	int writeErrorNumber = 0;
	while (remaining > 0) {
#if defined(_WIN32)
		ssize_t written = write(descriptor, bytes + offset, (unsigned int)remaining);
#else
		ssize_t written = write(descriptor, bytes + offset, remaining);
#endif
		if (written < 0) {
			if (errno == EINTR) {
				continue;
			}
			writeSucceeded = NO;
			writeErrorNumber = errno;
			break;
		}
		if (written == 0) {
			writeSucceeded = NO;
			writeErrorNumber = EIO;
			break;
		}
		offset += (NSUInteger)written;
		remaining -= (NSUInteger)written;
	}
	if (writeSucceeded && !MADSyncFileDescriptor(descriptor)) {
		writeSucceeded = NO;
		writeErrorNumber = errno;
	}
	if (close(descriptor) != 0 && writeSucceeded) {
		writeSucceeded = NO;
		writeErrorNumber = errno;
	}
	if (!writeSucceeded) {
		MADStoreRemovePath(temporaryPath);
		if (error) {
			*error = MADStoreIOError(@"The temporary credentials index could not be written",
									 writeErrorNumber);
		}
		return NO;
	}

#if defined(_WIN32)
	wchar_t *temporaryWide = MADStoreCopyWidePath(temporaryPath);
	wchar_t *destinationWide = MADStoreCopyWidePath(path);
	BOOL renamed = NO;
	if (temporaryWide != NULL && destinationWide != NULL) {
		renamed = MoveFileExW(temporaryWide, destinationWide,
							  MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
	}
	DWORD moveError = renamed ? 0 : GetLastError();
	free(temporaryWide);
	free(destinationWide);
	if (!renamed) {
		MADStoreRemovePath(temporaryPath);
		if (error) {
			NSString *message = [NSString stringWithFormat:
								 @"The credentials index could not be replaced (Windows error %lu).",
								 (unsigned long)moveError];
			*error = MADStoreError(MADCredentialIndexStoreErrorFileIO, message, nil);
		}
		return NO;
	}
#else
	if (rename(temporaryPath.fileSystemRepresentation, path.fileSystemRepresentation) != 0) {
		int errorNumber = errno;
		MADStoreRemovePath(temporaryPath);
		if (error) {
			*error = MADStoreIOError(@"The credentials index could not be replaced", errorNumber);
		}
		return NO;
	}
	MADStoreSyncDirectory(directory);
#endif
	return YES;
}

static int MADOpenIndexLock(NSString *indexPath) {
	NSString *lockPath = [indexPath stringByAppendingString: @".lock"];
#if defined(_WIN32)
	wchar_t *wide = MADStoreCopyWidePath(lockPath);
	if (wide == NULL) return -1;
	int descriptor = _wopen(wide, _O_CREAT | _O_RDWR | _O_BINARY, _S_IREAD | _S_IWRITE);
	free(wide);
	return descriptor;
#else
	return open(lockPath.fileSystemRepresentation, O_CREAT | O_RDWR, 0600);
#endif
}

static BOOL MADLockIndex(int descriptor) {
#if defined(_WIN32)
	HANDLE handle = (HANDLE)_get_osfhandle(descriptor);
	if (handle == INVALID_HANDLE_VALUE) return NO;
	OVERLAPPED overlapped = {0};
	return LockFileEx(handle, LOCKFILE_EXCLUSIVE_LOCK, 0, 1, 0, &overlapped) != 0;
#else
	return flock(descriptor, LOCK_EX) == 0;
#endif
}

static void MADUnlockIndex(int descriptor) {
#if defined(_WIN32)
	HANDLE handle = (HANDLE)_get_osfhandle(descriptor);
	if (handle == INVALID_HANDLE_VALUE) return;
	OVERLAPPED overlapped = {0};
	UnlockFileEx(handle, 0, 1, 0, &overlapped);
#else
	flock(descriptor, LOCK_UN);
#endif
}

@interface MADCredentialIndexStore ()
@property (nonatomic, copy, readwrite) NSURL *indexURL;
- (BOOL)saveIndexLocked:(MADCredentialIndex *)index
		expectedRevision:(NSUInteger)expectedRevision
				 error:(NSError * _Nullable __autoreleasing * _Nullable)error;
@end

@implementation MADCredentialIndexStore

+ (NSURL *)defaultIndexURL {
	return [self defaultIndexURLForClientName:@"MAD"];
}

+ (NSURL *)defaultIndexURLForClientName:(NSString *)clientName {
	if (clientName == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialIndexStore defaultIndexURLForClientName:] received nil."];
	}
	if (clientName.length == 0
		|| [clientName rangeOfString:@"/"].location != NSNotFound
		|| [clientName rangeOfString:@"\\"].location != NSNotFound
		|| [clientName rangeOfString:@":"].location != NSNotFound) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADCredentialIndexStore defaultIndexURLForClientName:] received an invalid client name \"%@\".",
			clientName];
	}

	NSString *base = nil;
	NSString *configHome = MADStoreEnvironmentValue("MAD_CONFIG_HOME");
	if (configHome.length > 0 && MADStorePathIsAbsolute(configHome)) {
		base = configHome;
	} else {
		NSString *xdgConfigHome = MADStoreEnvironmentValue("XDG_CONFIG_HOME");
		if (xdgConfigHome.length > 0 && MADStorePathIsAbsolute(xdgConfigHome)) {
			base = [xdgConfigHome stringByAppendingPathComponent:@"mad"];
		}
	}
#if __APPLE__
	if (base == nil) {
		NSString *applicationSupport =
			[NSSearchPathForDirectoriesInDomains(NSApplicationSupportDirectory,
												 NSUserDomainMask, YES) firstObject];
		if (applicationSupport.length == 0) {
			applicationSupport = [NSHomeDirectory() stringByAppendingPathComponent:
								  @"Library/Application Support"];
		}
		base = [applicationSupport stringByAppendingPathComponent:clientName];
	}
#else
	if (base == nil) {
		base = [NSHomeDirectory() stringByAppendingPathComponent:@".config/mad"];
	}
#endif

	NSString *path = [base stringByAppendingPathComponent:MADCredentialIndexDirectoryName];
	path = [path stringByAppendingPathComponent:MADCredentialIndexFileName];
	return [NSURL fileURLWithPath:path isDirectory:NO];
}

- (instancetype)initWithIndexURL:(NSURL *)indexURL {
	if (indexURL == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADCredentialIndexStore initWithIndexURL:] received nil."];
	}
	if (!indexURL.isFileURL) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADCredentialIndexStore initWithIndexURL:] requires a file URL."];
	}
	if (self = [super init]) {
		_indexURL = [indexURL copy];
	}
	return self;
}

- (instancetype)initWithClientName:(NSString *)clientName {
	return [self initWithIndexURL:[[self class] defaultIndexURLForClientName:clientName]];
}


#if defined(_WIN32)
/// The index is the service map: it names bindings, endpoints and secret
/// references.  The secret files are DACL-checked; the map that points at them
/// must be owned by the effective user and readable by nobody else.
static BOOL MADStoreWindowsPrivateFile(HANDLE handle, NSError **error) {
	HANDLE token = NULL;
	if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) {
		if (error) *error = MADStoreError(MADCredentialIndexStoreErrorFileIO,
										  @"The process token could not be inspected.", nil);
		return NO;
	}
	DWORD needed = 0;
	GetTokenInformation(token, TokenUser, NULL, 0, &needed);
	TOKEN_USER *user = needed > 0 ? (TOKEN_USER *)malloc(needed) : NULL;
	BOOL ok = user != NULL && GetTokenInformation(token, TokenUser, user, needed, &needed);
	CloseHandle(token);
	if (!ok) {
		free(user);
		if (error) *error = MADStoreError(MADCredentialIndexStoreErrorFileIO,
										  @"The effective user could not be determined.", nil);
		return NO;
	}
	PSID owner = NULL;
	PACL dacl = NULL;
	PSECURITY_DESCRIPTOR descriptor = NULL;
	DWORD status = GetSecurityInfo(handle, SE_FILE_OBJECT,
								   OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
								   &owner, NULL, &dacl, NULL, &descriptor);
	if (status != ERROR_SUCCESS) {
		free(user);
		if (error) *error = MADStoreError(MADCredentialIndexStoreErrorFileIO,
										  @"The credentials index security descriptor could not be read.", nil);
		return NO;
	}
	if (owner == NULL || !EqualSid(owner, user->User.Sid)) {
		LocalFree(descriptor);
		free(user);
		if (error) *error = MADStoreError(MADCredentialIndexStoreErrorFileIO,
										  @"The credentials index is not owned by the effective user.", nil);
		return NO;
	}
	if (dacl == NULL) {
		LocalFree(descriptor);
		free(user);
		if (error) *error = MADStoreError(MADCredentialIndexStoreErrorFileIO,
										  @"The credentials index has a null DACL.", nil);
		return NO;
	}
	for (USHORT i = 0; i < dacl->AceCount; i++) {
		ACCESS_ALLOWED_ACE *ace = NULL;
		if (!GetAce(dacl, i, (LPVOID *)&ace)) {
			LocalFree(descriptor);
			free(user);
			if (error) *error = MADStoreError(MADCredentialIndexStoreErrorFileIO,
											  @"The credentials index ACL could not be inspected.", nil);
			return NO;
		}
		if (ace->Header.AceType == ACCESS_DENIED_ACE_TYPE) continue;
		if (ace->Header.AceType != ACCESS_ALLOWED_ACE_TYPE) {
			LocalFree(descriptor);
			free(user);
			if (error) *error = MADStoreError(MADCredentialIndexStoreErrorFileIO,
											  @"The credentials index ACL contains an unsupported entry.", nil);
			return NO;
		}
		PSID sid = (PSID)&ace->SidStart;
		BOOL trusted = EqualSid(sid, user->User.Sid)
					|| IsWellKnownSid(sid, WinLocalSystemSid)
					|| IsWellKnownSid(sid, WinBuiltinAdministratorsSid);
		BOOL reads = (ace->Mask & (FILE_READ_DATA | FILE_ALL_ACCESS | GENERIC_READ |
								   GENERIC_ALL | FILE_GENERIC_READ)) != 0;
		if (!trusted && reads) {
			LocalFree(descriptor);
			free(user);
			if (error) *error = MADStoreError(MADCredentialIndexStoreErrorFileIO,
											  @"The credentials index grants another identity read access.", nil);
			return NO;
		}
	}
	LocalFree(descriptor);
	free(user);
	return YES;
}
#endif

static NSData *MADStoreReadIndexData(NSString *path, NSError **error) {
#if defined(_WIN32)
	wchar_t *wide = MADStoreCopyWidePath(path);
	if (wide == NULL) {
		if (error) *error = MADStoreError(MADCredentialIndexStoreErrorFileIO,
										   @"The credentials index path could not be encoded.", nil);
		return nil;
	}
	HANDLE handle = CreateFileW(wide, GENERIC_READ | READ_CONTROL, FILE_SHARE_READ, NULL,
								OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, NULL);
	free(wide);
	if (handle == INVALID_HANDLE_VALUE) {
		DWORD status = GetLastError();
		if (status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND) return nil;
		if (error) *error = MADStoreError(MADCredentialIndexStoreErrorFileIO,
										   @"The credentials index could not be opened.", nil);
		return nil;
	}
	BY_HANDLE_FILE_INFORMATION information = {0};
	if (!GetFileInformationByHandle(handle, &information) ||
		(information.dwFileAttributes & (FILE_ATTRIBUTE_REPARSE_POINT | FILE_ATTRIBUTE_DIRECTORY)) ||
		information.nNumberOfLinks > 1) {
		CloseHandle(handle);
		if (error) *error = MADStoreError(MADCredentialIndexStoreErrorFileIO,
										   @"The credentials index is not a private regular file.", nil);
		return nil;
	}
	if (!MADStoreWindowsPrivateFile(handle, error)) {
		CloseHandle(handle);
		return nil;
	}
	unsigned long long size = ((unsigned long long)information.nFileSizeHigh << 32) | information.nFileSizeLow;
	if (size > MADCredentialIndexMaximumBytes) {
		CloseHandle(handle);
		if (error) *error = MADStoreError(MADCredentialIndexStoreErrorFileTooLarge,
										   @"The credentials index exceeds its size limit.", nil);
		return nil;
	}
	NSMutableData *data = [NSMutableData dataWithLength: (NSUInteger)size];
	DWORD total = 0;
	while (total < (DWORD)size) {
		DWORD got = 0;
		if (!ReadFile(handle, (uint8_t *)data.mutableBytes + total, (DWORD)size - total, &got, NULL) || got == 0) break;
		total += got;
	}
	CloseHandle(handle);
	if (total != (DWORD)size) {
		if (error) *error = MADStoreError(MADCredentialIndexStoreErrorFileIO,
										   @"The credentials index could not be read completely.", nil);
		return nil;
	}
	return data;
#else
	int descriptor = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW);
	if (descriptor < 0) {
		if (errno == ENOENT) return nil;
		if (error) *error = MADStoreError(MADCredentialIndexStoreErrorFileIO,
										   errno == ELOOP ? @"The credentials index is a symbolic link."
														  : @"The credentials index could not be opened.", nil);
		return nil;
	}
	struct stat information;
	if (fstat(descriptor, &information) != 0 ||
		!S_ISREG(information.st_mode) || information.st_nlink != 1 ||
		information.st_uid != geteuid() ||
		(information.st_mode & (S_IRWXG | S_IRWXO)) != 0) {
		close(descriptor);
		if (error) *error = MADStoreError(MADCredentialIndexStoreErrorFileIO,
										   @"The credentials index is not a private regular file.", nil);
		return nil;
	}
	if ((unsigned long long)information.st_size > MADCredentialIndexMaximumBytes) {
		close(descriptor);
		if (error) *error = MADStoreError(MADCredentialIndexStoreErrorFileTooLarge,
										   @"The credentials index exceeds its size limit.", nil);
		return nil;
	}
	NSMutableData *data = [NSMutableData dataWithLength: (NSUInteger)information.st_size];
	uint8_t *bytes = (uint8_t *)data.mutableBytes;
	NSUInteger total = 0;
	while (total < data.length) {
		ssize_t got = read(descriptor, bytes + total, data.length - total);
		if (got <= 0) break;
		total += (NSUInteger)got;
	}
	close(descriptor);
	if (total != data.length) {
		if (error) *error = MADStoreError(MADCredentialIndexStoreErrorFileIO,
										   @"The credentials index could not be read completely.", nil);
		return nil;
	}
	return data;
#endif
}

- (MADCredentialIndex *)loadIndexWithError:(NSError * _Nullable __autoreleasing * _Nullable)error {
	NSString *path = self.indexURL.path;
	if (path.length == 0) {
		if (error) {
			*error = MADStoreError(MADCredentialIndexStoreErrorFileIO,
								   @"The credentials index URL has no file path.", nil);
		}
		return nil;
	}
	NSFileManager *fileManager = [NSFileManager defaultManager];
	BOOL isDirectory = NO;
	if (![fileManager fileExistsAtPath:path isDirectory:&isDirectory]) {
		// Expected absence: a first run has no index yet.
		return nil;
	}
	if (isDirectory) {
		if (error) {
			*error = MADStoreError(MADCredentialIndexStoreErrorFileIO,
								   [NSString stringWithFormat:
									@"The credentials index path %@ is a directory.", path], nil);
		}
		return nil;
	}
	NSError *attributesError = nil;
	NSDictionary *attributes = [fileManager attributesOfItemAtPath:path error:&attributesError];
	if (attributes == nil) {
		if ([attributesError.domain isEqualToString:NSCocoaErrorDomain]
			&& attributesError.code == NSFileReadNoSuchFileError) {
			return nil;
		}
		if (error) {
			*error = MADStoreError(MADCredentialIndexStoreErrorFileIO,
								   [NSString stringWithFormat:
									@"The credentials index %@ could not be inspected.", path],
								   attributesError);
		}
		return nil;
	}
	unsigned long long size = [attributes[NSFileSize] unsignedLongLongValue];
	if (size > MADCredentialIndexMaximumBytes) {
		if (error) {
			*error = MADStoreError(MADCredentialIndexStoreErrorFileTooLarge,
								   [NSString stringWithFormat:
									@"The credentials index is %llu bytes; the limit is %lu.",
									size, (unsigned long)MADCredentialIndexMaximumBytes], nil);
		}
		return nil;
	}
	NSError *readError = nil;
	NSData *data = MADStoreReadIndexData(path, &readError);
	if (data == nil) {
		readError = [NSError errorWithDomain: MADCredentialIndexStoreErrorDomain
										code: MADCredentialIndexStoreErrorFileIO
									userInfo: @{ NSLocalizedDescriptionKey:
						[NSString stringWithFormat: @"The credential index '%@' could not be read.", path] }];
	}
	if (data == nil) {
		if (readError != nil && [readError.domain isEqualToString:NSCocoaErrorDomain]
			&& readError.code == NSFileReadNoSuchFileError) {
			return nil;
		}
		if (error) {
			*error = MADStoreError(MADCredentialIndexStoreErrorFileIO,
								   [NSString stringWithFormat:
									@"The credentials index %@ could not be read.", path],
								   readError);
		}
		return nil;
	}
	if (data.length > MADCredentialIndexMaximumBytes) {
		if (error) {
			*error = MADStoreError(MADCredentialIndexStoreErrorFileTooLarge,
								   [NSString stringWithFormat:
									@"The credentials index is %lu bytes; the limit is %lu.",
									(unsigned long)data.length,
									(unsigned long)MADCredentialIndexMaximumBytes], nil);
		}
		return nil;
	}
	NSError *indexError = nil;
	MADCredentialIndex *index = [MADCredentialIndex indexWithData:data error:&indexError];
	if (index == nil) {
		if (error) {
			*error = MADStoreError(MADCredentialIndexStoreErrorInvalidIndex,
								   [NSString stringWithFormat:
									@"The credentials index %@ is not valid.", path], indexError);
		}
		return nil;
	}
	return index;
}

- (BOOL)saveIndex:(MADCredentialIndex *)index
	expectedRevision:(NSUInteger)expectedRevision
			  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (index == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADCredentialIndexStore saveIndex:expectedRevision:error:] received nil."];
	}
	NSString *indexPath = self.indexURL.path;
	if (indexPath.length == 0) {
		if (error) {
			*error = MADStoreError(MADCredentialIndexStoreErrorFileIO,
								   @"The credentials index URL has no file path.", nil);
		}
		return NO;
	}
	NSURL *directoryURL = [self.indexURL URLByDeletingLastPathComponent];
	NSDictionary *attributes = @{ NSFilePosixPermissions: @(0700) };
	if (![[NSFileManager defaultManager] createDirectoryAtURL: directoryURL
								  withIntermediateDirectories: YES
												   attributes: attributes
														error: error]) {
		return NO;
	}
	int lockDescriptor = MADOpenIndexLock(indexPath);
	if (lockDescriptor < 0 || !MADLockIndex(lockDescriptor)) {
		if (lockDescriptor >= 0) close(lockDescriptor);
		if (error) {
			*error = MADStoreError(MADCredentialIndexStoreErrorFileIO,
								   @"The credentials index lock could not be acquired.", nil);
		}
		return NO;
	}
	BOOL saved = [self saveIndexLocked: index expectedRevision: expectedRevision error: error];
	MADUnlockIndex(lockDescriptor);
	close(lockDescriptor);
	return saved;
}

- (BOOL)saveIndexLocked:(MADCredentialIndex *)index
	   expectedRevision:(NSUInteger)expectedRevision
				error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	NSError *loadError = nil;
	MADCredentialIndex *current = [self loadIndexWithError:&loadError];
	NSUInteger actualRevision = 0;
	if (current != nil) {
		actualRevision = current.revision;
	} else if (loadError != nil) {
		if (error) {
			*error = MADStoreError(MADCredentialIndexStoreErrorInvalidIndex,
								   @"The current credentials index could not be read before saving.",
								   loadError);
		}
		return NO;
	}
	if (actualRevision != expectedRevision) {
		if (error) {
			NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
			userInfo[NSLocalizedDescriptionKey] =
				[NSString stringWithFormat:@"The credentials index changed: expected revision %lu, found %lu.",
				 (unsigned long)expectedRevision, (unsigned long)actualRevision];
			userInfo[MADCredentialIndexStoreExpectedRevisionErrorKey] = @(expectedRevision);
			userInfo[MADCredentialIndexStoreActualRevisionErrorKey] = @(actualRevision);
			*error = [NSError errorWithDomain:MADCredentialIndexStoreErrorDomain
										 code:MADCredentialIndexStoreErrorRevisionConflict
									 userInfo:userInfo];
		}
		return NO;
	}
	if (index.revision < expectedRevision) {
		if (error) {
			*error = MADStoreError(MADCredentialIndexStoreErrorInvalidIndex,
								   [NSString stringWithFormat:
									@"The credentials index revision %lu would go backwards from %lu.",
									(unsigned long)index.revision, (unsigned long)expectedRevision], nil);
		}
		return NO;
	}

	NSError *encodingError = nil;
	NSData *data = [index indexDataWithError:&encodingError];
	if (data == nil) {
		if (error) {
			*error = MADStoreError(MADCredentialIndexStoreErrorInvalidIndex,
								   @"The credentials index could not be encoded.", encodingError);
		}
		return NO;
	}
	if (data.length > MADCredentialIndexMaximumBytes) {
		if (error) {
			*error = MADStoreError(MADCredentialIndexStoreErrorFileTooLarge,
								   [NSString stringWithFormat:
									@"The credentials index is %lu bytes; the limit is %lu.",
									(unsigned long)data.length,
									(unsigned long)MADCredentialIndexMaximumBytes], nil);
		}
		return NO;
	}
	NSString *path = self.indexURL.path;
	if (path.length == 0) {
		if (error) {
			*error = MADStoreError(MADCredentialIndexStoreErrorFileIO,
								   @"The credentials index URL has no file path.", nil);
		}
		return NO;
	}
	return MADWriteDataAtomically(path, data, error);
}

@end
