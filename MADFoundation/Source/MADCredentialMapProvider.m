//
//  MADCredentialMapProvider.m
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import <MADFoundation/MADCredentialMapProvider.h>

#import <Foundation/FoundationErrors.h>
#import <Foundation/NSData.h>
#import <Foundation/NSException.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSPathUtilities.h>
#import <Foundation/NSValue.h>

#include <errno.h>
#include <stdlib.h>
#include <string.h>

#if !defined(_WIN32)
#include <fcntl.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>
#else
#include <windows.h>
#include <aclapi.h>
#endif

static const unsigned long long MADMapMaximumSecretFileBytes = 64ULL * 1024ULL;

static NSError *MADMapError(MADCredentialProviderErrorCode code,
							NSString *reason,
							NSString *message,
							NSError *underlying) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = message;
	if (reason.length > 0) {
		userInfo[MADCredentialProviderReasonErrorKey] = reason;
	}
	if (underlying != nil) {
		userInfo[NSUnderlyingErrorKey] = underlying;
	}
	return [NSError errorWithDomain:MADCredentialProviderErrorDomain code:code userInfo:userInfo];
}

static BOOL MADMapPathIsAbsolute(NSString *path) {
#if defined(_WIN32)
	if (path.length >= 3) {
		unichar first = [path characterAtIndex:0];
		BOOL drive = ((first >= 'A' && first <= 'Z') || (first >= 'a' && first <= 'z'))
				  && [path characterAtIndex:1] == ':';
		if (drive && ([path characterAtIndex:2] == '\\' || [path characterAtIndex:2] == '/')) {
			return YES;
		}
	}
	return [path hasPrefix:@"\\\\"] || [path hasPrefix:@"/"];
#else
	return [path hasPrefix:@"/"];
#endif
}

static BOOL MADMapSecretRefIsValid(NSString *value) {
	if (value.length == 0 || value.length > 128) {
		return NO;
	}
	for (NSUInteger i = 0; i < value.length; i++) {
		unichar character = [value characterAtIndex:i];
		BOOL okay = (character >= 'A' && character <= 'Z')
				 || (character >= 'a' && character <= 'z')
				 || (character >= '0' && character <= '9')
				 || character == '_' || character == '-';
		if (!okay) {
			return NO;
		}
	}
	return YES;
}

typedef NS_ENUM(NSInteger, MADMapFileState) {
	MADMapFileStateMissing = 0,
	MADMapFileStateValid,
	MADMapFileStateInvalid,
};

#if !defined(_WIN32)

static MADMapFileState MADMapInspectOpenFile(int descriptor,
											 NSError **error) {
	struct stat information;
	if (fstat(descriptor, &information) != 0) {
		int errorNumber = errno;
		if (error) {
			*error = MADMapError(MADCredentialProviderErrorInvalidSecret,
								 @"secret_file_unreadable",
								 [NSString stringWithFormat:
								  @"The credential file could not be inspected: %s.",
								  strerror(errorNumber)], nil);
		}
		return MADMapFileStateInvalid;
	}
	if (!S_ISREG(information.st_mode)) {
		if (error) {
			*error = MADMapError(MADCredentialProviderErrorInvalidSecret,
								 @"secret_file_not_regular",
								 @"The credential path is not a regular file.", nil);
		}
		return MADMapFileStateInvalid;
	}
	if (information.st_nlink != 1) {
		if (error) {
			*error = MADMapError(MADCredentialProviderErrorInvalidSecret,
								 @"secret_file_hard_link",
								 @"The credential file has an unexpected hard link.", nil);
		}
		return MADMapFileStateInvalid;
	}
	if ((unsigned long long)information.st_size > MADMapMaximumSecretFileBytes) {
		if (error) {
			*error = MADMapError(MADCredentialProviderErrorSecretTooLarge,
								 @"secret_file_too_large",
								 [NSString stringWithFormat:
								  @"The credential file is %lld bytes; the limit is %llu.",
								  (long long)information.st_size, MADMapMaximumSecretFileBytes], nil);
		}
		return MADMapFileStateInvalid;
	}
	if (information.st_uid != geteuid()) {
		if (error) {
			*error = MADMapError(MADCredentialProviderErrorInvalidSecret,
								 @"secret_file_not_owned",
								 @"The credential file is not owned by the effective user.", nil);
		}
		return MADMapFileStateInvalid;
	}
	if ((information.st_mode & (S_IRWXG | S_IRWXO)) != 0) {
		if (error) {
			*error = MADMapError(MADCredentialProviderErrorInvalidSecret,
								 @"secret_file_permissions",
								 @"The credential file grants group or other permissions.", nil);
		}
		return MADMapFileStateInvalid;
	}
	return MADMapFileStateValid;
}

static MADMapFileState MADMapReadFile(NSString *path, NSData **data, NSError **error) {
	*data = nil;
	int descriptor = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW);
	if (descriptor < 0) {
		int errorNumber = errno;
		if (errorNumber == ENOENT) {
			return MADMapFileStateMissing;
		}
		if (error) {
			*error = MADMapError(MADCredentialProviderErrorInvalidSecret,
								 errorNumber == ELOOP ? @"secret_file_symlink" : @"secret_file_unreadable",
								 errorNumber == ELOOP
									? @"The credential path is a symbolic link."
									: [NSString stringWithFormat:
									   @"The credential file could not be opened: %s.",
									   strerror(errorNumber)], nil);
		}
		return MADMapFileStateInvalid;
	}
	MADMapFileState state = MADMapInspectOpenFile(descriptor, error);
	if (state != MADMapFileStateValid) {
		close(descriptor);
		return state;
	}
	NSMutableData *buffer = [NSMutableData dataWithLength:(NSUInteger)MADMapMaximumSecretFileBytes];
	uint8_t *bytes = (uint8_t *)buffer.mutableBytes;
	NSUInteger total = 0;
	BOOL okay = YES;
	for (;;) {
		if (total >= MADMapMaximumSecretFileBytes) {
			// Read one more byte to detect a file that grew past the limit.
			uint8_t extra = 0;
			ssize_t count = read(descriptor, &extra, 1);
			if (count > 0) {
				okay = NO;
				if (error) {
					*error = MADMapError(MADCredentialProviderErrorSecretTooLarge,
										 @"secret_file_too_large",
										 @"The credential file grew past the size limit.", nil);
				}
			}
			break;
		}
		ssize_t count = read(descriptor, bytes + total,
							 (NSUInteger)MADMapMaximumSecretFileBytes - total);
		if (count < 0) {
			if (errno == EINTR) {
				continue;
			}
			okay = NO;
			if (error) {
				*error = MADMapError(MADCredentialProviderErrorInvalidSecret,
									 @"secret_file_unreadable",
									 [NSString stringWithFormat:
									  @"The credential file could not be read: %s.",
									  strerror(errno)], nil);
			}
			break;
		}
		if (count == 0) {
			break;
		}
		total += (NSUInteger)count;
	}
	close(descriptor);
	if (!okay) {
		return MADMapFileStateInvalid;
	}
	buffer.length = total;
	*data = [buffer copy];
	return MADMapFileStateValid;
}

static MADMapFileState MADMapInspectFile(NSString *path, NSError **error) {
	int descriptor = open(path.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW);
	if (descriptor < 0) {
		int errorNumber = errno;
		if (errorNumber == ENOENT) {
			return MADMapFileStateMissing;
		}
		if (error) {
			*error = MADMapError(MADCredentialProviderErrorInvalidSecret,
								 errorNumber == ELOOP ? @"secret_file_symlink" : @"secret_file_unreadable",
								 errorNumber == ELOOP
									? @"The credential path is a symbolic link."
									: [NSString stringWithFormat:
									   @"The credential file could not be opened: %s.",
									   strerror(errorNumber)], nil);
		}
		return MADMapFileStateInvalid;
	}
	MADMapFileState state = MADMapInspectOpenFile(descriptor, error);
	close(descriptor);
	return state;
}

#else

static wchar_t *MADMapWindowsPath(NSString *path) {
	const char *utf8 = path.UTF8String;
	if (utf8 == NULL) return NULL;
	int count = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (count <= 0) return NULL;
	wchar_t *wide = (wchar_t *)malloc(sizeof(wchar_t) * (size_t)count);
	if (wide == NULL) return NULL;
	if (MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, count) <= 0) {
		free(wide);
		return NULL;
	}
	return wide;
}

static BOOL MADMapWindowsPrivateSecurity(HANDLE handle, NSError **error) {
	HANDLE token = NULL;
	if (!OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &token)) {
		if (error) *error = MADMapError(MADCredentialProviderErrorInvalidSecret,
										@"secret_file_unreadable",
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
		if (error) *error = MADMapError(MADCredentialProviderErrorInvalidSecret,
										@"secret_file_unreadable",
										@"The effective user could not be determined.", nil);
		return NO;
	}

	PSID owner = NULL;
	PACL dacl = NULL;
	PSECURITY_DESCRIPTOR descriptor = NULL;
	DWORD security = GetSecurityInfo(handle, SE_FILE_OBJECT,
									 OWNER_SECURITY_INFORMATION | DACL_SECURITY_INFORMATION,
									 &owner, NULL, &dacl, NULL, &descriptor);
	if (security != ERROR_SUCCESS) {
		free(user);
		if (error) *error = MADMapError(MADCredentialProviderErrorInvalidSecret,
										@"secret_file_unreadable",
										@"The credential file security descriptor could not be read.", nil);
		return NO;
	}
	if (owner == NULL || !EqualSid(owner, user->User.Sid)) {
		LocalFree(descriptor);
		free(user);
		if (error) *error = MADMapError(MADCredentialProviderErrorInvalidSecret,
										@"secret_file_not_owned",
										@"The credential file is not owned by the effective user.", nil);
		return NO;
	}
	if (dacl == NULL) {
		LocalFree(descriptor);
		free(user);
		if (error) *error = MADMapError(MADCredentialProviderErrorInvalidSecret,
										@"secret_file_permissions",
										@"The credential file has a null DACL.", nil);
		return NO;
	}
	for (USHORT i = 0; i < dacl->AceCount; i++) {
		ACCESS_ALLOWED_ACE *ace = NULL;
		if (!GetAce(dacl, i, (LPVOID *)&ace)) {
			LocalFree(descriptor);
			free(user);
			if (error) *error = MADMapError(MADCredentialProviderErrorInvalidSecret,
											@"secret_file_permissions",
											@"The credential file ACL could not be inspected.", nil);
			return NO;
		}
		if (ace->Header.AceType == ACCESS_DENIED_ACE_TYPE) continue;
		if (ace->Header.AceType != ACCESS_ALLOWED_ACE_TYPE) {
			LocalFree(descriptor);
			free(user);
			if (error) *error = MADMapError(MADCredentialProviderErrorInvalidSecret,
											@"secret_file_permissions",
											@"The credential file ACL contains an unsupported entry.", nil);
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
			if (error) *error = MADMapError(MADCredentialProviderErrorInvalidSecret,
											@"secret_file_permissions",
											@"The credential file grants another identity read access.", nil);
			return NO;
		}
	}
	LocalFree(descriptor);
	free(user);
	return YES;
}

static MADMapFileState MADMapWindowsInspectAndRead(NSString *path, NSData **data, NSError **error) {
	*data = nil;
	wchar_t *widePath = MADMapWindowsPath(path);
	if (widePath == NULL) {
		if (error) *error = MADMapError(MADCredentialProviderErrorInvalidSecret,
										@"secret_file_unreadable",
										@"The credential path could not be encoded.", nil);
		return MADMapFileStateInvalid;
	}
	HANDLE handle = CreateFileW(widePath, GENERIC_READ | READ_CONTROL,
								FILE_SHARE_READ, NULL, OPEN_EXISTING,
								FILE_FLAG_OPEN_REPARSE_POINT, NULL);
	free(widePath);
	if (handle == INVALID_HANDLE_VALUE) {
		DWORD status = GetLastError();
		if (status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND) return MADMapFileStateMissing;
		if (error) *error = MADMapError(MADCredentialProviderErrorInvalidSecret,
										@"secret_file_unreadable",
										@"The credential file could not be opened.", nil);
		return MADMapFileStateInvalid;
	}
	BY_HANDLE_FILE_INFORMATION information = {0};
	if (!GetFileInformationByHandle(handle, &information)) {
		CloseHandle(handle);
		if (error) *error = MADMapError(MADCredentialProviderErrorInvalidSecret,
										@"secret_file_unreadable",
										@"The credential file could not be inspected.", nil);
		return MADMapFileStateInvalid;
	}
	if (information.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) {
		CloseHandle(handle);
		if (error) *error = MADMapError(MADCredentialProviderErrorInvalidSecret,
										@"secret_file_symlink",
										@"The credential path is a reparse point.", nil);
		return MADMapFileStateInvalid;
	}
	if (information.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
		CloseHandle(handle);
		if (error) *error = MADMapError(MADCredentialProviderErrorInvalidSecret,
										@"secret_file_not_regular",
										@"The credential path is not a regular file.", nil);
		return MADMapFileStateInvalid;
	}
	if (information.nNumberOfLinks > 1) {
		CloseHandle(handle);
		if (error) *error = MADMapError(MADCredentialProviderErrorInvalidSecret,
										@"secret_file_hard_link",
										@"The credential file has an unexpected hard link.", nil);
		return MADMapFileStateInvalid;
	}
	unsigned long long size = ((unsigned long long)information.nFileSizeHigh << 32) | information.nFileSizeLow;
	if (size > MADMapMaximumSecretFileBytes) {
		CloseHandle(handle);
		if (error) *error = MADMapError(MADCredentialProviderErrorSecretTooLarge,
										@"secret_file_too_large",
										[NSString stringWithFormat: @"The credential file is %llu bytes; the limit is %llu.",
										 size, MADMapMaximumSecretFileBytes], nil);
		return MADMapFileStateInvalid;
	}
	if (!MADMapWindowsPrivateSecurity(handle, error)) {
		CloseHandle(handle);
		return MADMapFileStateInvalid;
	}
	NSMutableData *contents = [NSMutableData dataWithLength: (NSUInteger)size];
	BYTE *bytes = contents.mutableBytes;
	DWORD total = 0;
	while (total < (DWORD)size) {
		DWORD read = 0;
		if (!ReadFile(handle, bytes + total, (DWORD)size - total, &read, NULL) || read == 0) break;
		total += read;
	}
	CloseHandle(handle);
	if (total != (DWORD)size) {
		if (error) *error = MADMapError(MADCredentialProviderErrorInvalidSecret,
										@"secret_file_unreadable",
										@"The credential file could not be read completely.", nil);
		return MADMapFileStateInvalid;
	}
	*data = contents;
	return MADMapFileStateValid;
}

static MADMapFileState MADMapInspectFile(NSString *path, NSError **error) {
	NSData *ignored = nil;
	return MADMapWindowsInspectAndRead(path, &ignored, error);
}

static MADMapFileState MADMapReadFile(NSString *path, NSData **data, NSError **error) {
	return MADMapWindowsInspectAndRead(path, data, error);
}


#endif

@interface MADCredentialMapProvider ()
@property (nonatomic, strong, readwrite) MADCredentialIndex *index;
@property (nonatomic, copy, readwrite) NSString *credentialDirectory;
@end

@implementation MADCredentialMapProvider

- (instancetype)initWithIndex:(MADCredentialIndex *)index
		  credentialDirectory:(NSString *)credentialDirectory {
	if (index == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADCredentialMapProvider initWithIndex:credentialDirectory:] received a nil index."];
	}
	if (credentialDirectory == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADCredentialMapProvider initWithIndex:credentialDirectory:] received a nil directory."];
	}
	if (self = [super init]) {
		_index = index;
		_credentialDirectory = [credentialDirectory copy];
	}
	return self;
}

- (instancetype)initWithIndex:(MADCredentialIndex *)index
	systemdCredentialsDirectoryWithError:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (index == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADCredentialMapProvider initWithIndex:systemdCredentialsDirectoryWithError:] received a nil index."];
	}
	NSString *directory = [[self class] systemdCredentialsDirectory];
	if (directory.length == 0) {
		if (error) {
			*error = MADMapError(MADCredentialProviderErrorUnavailable,
								 @"credentials_directory_unset",
								 @"CREDENTIALS_DIRECTORY is not set.", nil);
		}
		return nil;
	}
	if (!MADMapPathIsAbsolute(directory)) {
		if (error) {
			*error = MADMapError(MADCredentialProviderErrorUnavailable,
								 @"credentials_directory_not_absolute",
								 @"CREDENTIALS_DIRECTORY is not an absolute path.", nil);
		}
		return nil;
	}
	return [self initWithIndex:index credentialDirectory:directory];
}

+ (NSString *)systemdCredentialsDirectory {
	const char *value = getenv("CREDENTIALS_DIRECTORY");
	if (value == NULL || value[0] == '\0') {
		return nil;
	}
	return [NSString stringWithUTF8String:value];
}

- (NSString *)providerName {
	return @"service-map";
}

- (NSString *)directoryUnavailableReason {
	if (self.index.scope != MADCredentialIndexScopeService) {
		return @"index_scope_not_service";
	}
	if (!MADMapPathIsAbsolute(self.credentialDirectory)) {
		return @"credential_directory_not_absolute";
	}
#if !defined(_WIN32)
	struct stat information;
	if (lstat(self.credentialDirectory.fileSystemRepresentation, &information) != 0) {
		return errno == ENOENT ? @"credential_directory_missing" : @"credential_directory_unreadable";
	}
	if (S_ISLNK(information.st_mode)) {
		return @"credential_directory_symlink";
	}
	if (!S_ISDIR(information.st_mode)) {
		return @"credential_directory_not_directory";
	}
#else
	wchar_t *wide = MADMapWindowsPath(self.credentialDirectory);
	if (wide == NULL) return @"credential_directory_unreadable";
	HANDLE handle = CreateFileW(wide, GENERIC_READ | READ_CONTROL,
								FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
								NULL, OPEN_EXISTING,
								FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OPEN_REPARSE_POINT, NULL);
	free(wide);
	if (handle == INVALID_HANDLE_VALUE) {
		DWORD status = GetLastError();
		return (status == ERROR_FILE_NOT_FOUND || status == ERROR_PATH_NOT_FOUND)
			? @"credential_directory_missing" : @"credential_directory_unreadable";
	}
	BY_HANDLE_FILE_INFORMATION information = {0};
	BOOL inspected = GetFileInformationByHandle(handle, &information);
	BOOL private = inspected && MADMapWindowsPrivateSecurity(handle, NULL);
	CloseHandle(handle);
	if (!inspected) return @"credential_directory_unreadable";
	if (information.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) return @"credential_directory_symlink";
	if (!(information.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) return @"credential_directory_not_directory";
	if (!private) return @"credential_directory_permissions";
#endif
	return nil;
}

- (BOOL)isAvailable {
	return self.directoryUnavailableReason == nil;
}

- (NSString *)unavailableReason {
	return self.directoryUnavailableReason;
}

- (NSDictionary<NSString *, id> *)capabilities {
	return @{
		MADCredentialProviderCapabilitySilentReads : @YES,
		MADCredentialProviderCapabilityNative : @NO,
		MADCredentialProviderCapabilityScope : @"service",
	};
}

- (NSError *)unavailableError {
	return MADMapError(MADCredentialProviderErrorUnavailable,
					   self.directoryUnavailableReason ?: @"unavailable",
					   @"The service-map credential provider is not available.", nil);
}

- (MADCredentialProfile *)indexedProfileForProfile:(MADCredentialProfile *)profile
											 error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	MADCredentialProfile *indexed = [self.index profileForIdentifier:profile.identifier];
	if (indexed == nil) {
		if (error) {
			*error = MADMapError(MADCredentialProviderErrorUnsupported,
								 @"profile_not_in_index",
								 @"The credential profile is not part of the service map index.", nil);
		}
		return nil;
	}
	if (![indexed.versionId isEqualToString:profile.versionId]) {
		if (error) {
			*error = MADMapError(MADCredentialProviderErrorInvalidSecret,
								 @"profile_version_not_current",
								 @"The credential profile version is not the current one.", nil);
		}
		return nil;
	}
	if (indexed.secretRef == nil || !MADMapSecretRefIsValid(indexed.secretRef)) {
		if (error) {
			*error = MADMapError(MADCredentialProviderErrorUnsupported,
								 @"profile_has_no_secret_file",
								 @"The credential profile does not name a valid secret file.", nil);
		}
		return nil;
	}
	return indexed;
}

- (BOOL)storeSecret:(MADCredentialSecret *)secret
		 forProfile:(MADCredentialProfile *)profile
			  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (secret == nil || profile == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADCredentialMapProvider storeSecret:forProfile:error:] received nil."];
	}
	if (error) {
		*error = MADMapError(MADCredentialProviderErrorReadOnly,
							 @"service_map_read_only",
							 @"The service-map credential provider is read-only.", nil);
	}
	return NO;
}

- (MADCredentialSecret *)secretForProfile:(MADCredentialProfile *)profile error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (profile == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADCredentialMapProvider secretForProfile:error:] received nil."];
	}
	if (!self.isAvailable) {
		if (error) {
			*error = [self unavailableError];
		}
		return nil;
	}
	MADCredentialProfile *indexed = [self indexedProfileForProfile:profile error:error];
	if (indexed == nil) {
		return nil;
	}
	NSString *secretRef = indexed.secretRef ?: @"";
	NSString *path = [self.credentialDirectory stringByAppendingPathComponent:secretRef];
	NSData *data = nil;
	MADMapFileState state = MADMapReadFile(path, &data, error);
	if (state == MADMapFileStateMissing) {
		return nil;
	}
	if (state != MADMapFileStateValid) {
		return nil;
	}
	NSError *decodeError = nil;
	MADCredentialSecret *secret = [MADCredentialSecret secretWithEnvelopeData:data error:&decodeError];
	if (secret == nil) {
		if (error) {
			*error = MADMapError(MADCredentialProviderErrorInvalidSecret,
								 @"secret_envelope_invalid",
								 @"The credential file is not a valid secret envelope.", decodeError);
		}
		return nil;
	}
	if (!MADCredentialSecretMatchesProfile(secret, indexed, error)) {
		return nil;
	}
	return secret;
}

- (BOOL)deleteSecretForProfile:(MADCredentialProfile *)profile error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (profile == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADCredentialMapProvider deleteSecretForProfile:error:] received nil."];
	}
	if (error) {
		*error = MADMapError(MADCredentialProviderErrorReadOnly,
							 @"service_map_read_only",
							 @"The service-map credential provider is read-only.", nil);
	}
	return NO;
}

- (BOOL)secretExistsForProfile:(MADCredentialProfile *)profile error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (profile == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADCredentialMapProvider secretExistsForProfile:error:] received nil."];
	}
	if (!self.isAvailable) {
		if (error) {
			*error = [self unavailableError];
		}
		return NO;
	}
	MADCredentialProfile *indexed = [self indexedProfileForProfile:profile error:error];
	if (indexed == nil) {
		return NO;
	}
	NSString *secretRef = indexed.secretRef ?: @"";
	NSString *path = [self.credentialDirectory stringByAppendingPathComponent:secretRef];
	MADMapFileState state = MADMapInspectFile(path, error);
	if (state == MADMapFileStateMissing) {
		return NO;
	}
	return state == MADMapFileStateValid;
}

@end
