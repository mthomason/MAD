//
//  madtar.c
//  MAD
//
//  Created by Michael Thomason on 5/19/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
#import "madtar.h"
#import <fcntl.h>
#import <string.h>
#import <limits.h>
#import <unistd.h>
#import <stdlib.h>
#import <dirent.h>
#import <stdbool.h>
#import <errno.h>
#import <assert.h>
#import <locale.h>
#ifndef LC_CTYPE_MASK
#define LC_CTYPE_MASK (1 << LC_CTYPE)
#endif
#import <sys/stat.h>

#import <MADFoundation/madlog.h>

#import <Foundation/Foundation.h>
#if defined(_WIN32)
#import <direct.h>
#import <io.h>
#import <windows.h>
#import <MADFoundation/MADWindowsSecurity.h>
#endif

#import "archive.h"
#import "archive_entry.h"

#ifndef BUFF_SIZE
#define BUFF_SIZE 8192
#endif

bool archive_function_result_handler(int ar, const char *description);
bool directory_exist(const char *path);
char *mad_copy_path_fix(const char *path);
void strip_trailing_slashes(char **path);
static inline bool path_exist(const char *path);
bool mad_mkdir(const char *path);

int mad_copy_data(struct archive *ar, struct archive *aw) {
	
	la_ssize_t r;
	size_t size;
	int64_t offset;
	const void *buff;
	
	for (;;) {
		
		r = archive_read_data_block(ar, &buff, &size, &offset);
		
		if (r == ARCHIVE_EOF)
			return ARCHIVE_OK;
		
		if (r != ARCHIVE_OK)
			return -1;
		
		r = archive_write_data_block(aw, buff, size, offset);
		if (r != ARCHIVE_OK)
			return -1;
		
	}
}

static inline bool path_exist(const char *path) {
	int access_i = access(path, F_OK);
	if ((access_i < 0)) {
		os_log_debug(OS_LOG_DEFAULT, "Debug (path_exist)(%d): %s.", errno, strerror(errno));
		return false;
	} else {
		return true;
	}
}


bool directory_exist(const char *path) {
	bool opened_directory = false;
	size_t path_len = (strlen(path) + 1) * sizeof(char);
	char *p = (char *) malloc(path_len);
	p[0] = '\0';
	strlcpy(p, path, path_len);
	strip_trailing_slashes(&p);
	DIR *dir = opendir(p);
	if (dir) {
		opened_directory = true;
		closedir(dir);
	}
	free(p);
	return opened_directory;
}

bool archive_function_result_handler(int ar, const char *description) {
	bool result = false;
	switch (ar) {
		case ARCHIVE_OK:
			result = true;
			break;
		case ARCHIVE_WARN:
			printf("WARNING: %s", description);
			break;
		default:
			printf("[%d] %s", ar, description);
			break;
	}
	return result;
}

bool mad_mkdir(const char *path) {
	bool success;
	size_t path_len = (strlen(path) + 1) * sizeof(char);
	char *p = (char *) malloc(path_len);
	p[0] = '\0';
	strlcpy(p, path, path_len);
	strip_trailing_slashes(&p);
	
	success = mkdir(p, S_IRWXU | S_IRGRP | S_IXGRP | S_IROTH | S_IXOTH) == 0;
	//    success = mkdir(p, S_IRUSR | S_IWUSR | S_IRGRP | S_IROTH) == 0;
	if (!success) {
		switch (errno) {
			case EACCES:
				printf("Access denied. %s", path);
				break;
			case EEXIST:
				printf("Directory exist. %s", path);
				break;
			case ELOOP:
				printf("Symbolic link loop found. %s", path);
				break;
			case EMLINK:
				printf("Too many links. %s", path);
				break;
			case ENAMETOOLONG:
				printf("Path name is too long. %s", path);
				break;
			case ENOENT:
				printf("Path name missing or bad. %s", path);
				break;
			case ENOSPC:
				printf("System does not have enough space for this file. %s", path);
				break;
			case ENOTDIR:
				printf("A component of the path prefix is not a directory. %s", path);
				break;
			case EROFS:
				printf("The parent directory resides on a read-only file system. %s", path);
				break;
			default:
				printf("Unknown error creating file. %s", path);
				break;
		}
	}
	free(p);
	return success;
}

void strip_trailing_slashes(char **path) {
	unsigned long last;
	last = strlen((char *)*path) - 1;
	while (last > 0 && ((char)((char *)(*path))[last]) == '/')
		(*path)[last--] = '\0';
}

/// Splits an archive member into safe path components.  Members are opaque UTF-8
/// strings from the archive, so validation is done before Foundation sees them:
/// absolute paths, drive/UNC spellings, `..` and Windows-illegal colons are refused.
/// Repeated separators and `.` components normalize away.
static BOOL MADArchiveMemberComponents(NSString *pathname, NSArray<NSString *> **outComponents,
									   NSString **outReason) {
	if (pathname.length == 0) {
		if (outReason) *outReason = @"An archive member has an empty name.";
		return NO;
	}
#if defined(_WIN32)
	NSString *normalized = [pathname stringByReplacingOccurrencesOfString: @"\\" withString: @"/"];
#else
	NSString *normalized = pathname;
#endif
	if ([normalized hasPrefix: @"/"] || [normalized hasPrefix: @"//"] ||
#if defined(_WIN32)
		(normalized.length >= 2 && [normalized characterAtIndex: 1] == ':') ||
#endif
		NO) {
		if (outReason) *outReason = [NSString stringWithFormat: @"An archive member has an absolute path: %@", pathname];
		return NO;
	}
	NSMutableArray<NSString *> *components = [NSMutableArray array];
	for (NSString *component in [normalized componentsSeparatedByString: @"/"]) {
		if (component.length == 0 || [component isEqualToString: @"."]) continue;
		if ([component isEqualToString: @".."]) {
			if (outReason) *outReason = [NSString stringWithFormat: @"An archive member escapes the extraction root: %@", pathname];
			return NO;
		}
#if defined(_WIN32)
		if ([component rangeOfString: @":"].location != NSNotFound) {
			if (outReason) *outReason = [NSString stringWithFormat: @"An archive member has an illegal Windows name: %@", pathname];
			return NO;
		}
#endif
		[components addObject: component];
	}
	if (components.count == 0) {
		if (outReason) *outReason = [NSString stringWithFormat: @"An archive member has no path components: %@", pathname];
		return NO;
	}
	if (outComponents) *outComponents = components;
	return YES;
}

static void MADArchiveSetReason(char **outReason, NSString *reason) {
	if (outReason == NULL) return;
	const char *text = reason.UTF8String ?: "The archive operation failed.";
	*outReason = strdup(text);
}

static void MADArchiveSetReasonErrno(char **outReason, NSString *prefix, int errorNumber) {
	NSString *reason = [NSString stringWithFormat: @"%@: %s", prefix,
		errorNumber != 0 ? strerror(errorNumber) : "unknown error"];
	MADArchiveSetReason(outReason, reason);
}

#if defined(_WIN32)
static wchar_t *MADArchiveWidePath(const char *utf8) {
	if (utf8 == NULL) return NULL;
	int length = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (length <= 0) return NULL;
	wchar_t *wide = calloc((size_t)length, sizeof(wchar_t));
	if (wide == NULL) return NULL;
	if (MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, length) <= 0) {
		free(wide);
		return NULL;
	}
	return wide;
}
#endif

static int MADArchiveOpenReadRaw(const char *path) {
	if (path == NULL || path[0] == '\0') return -1;
#if defined(_WIN32)
	wchar_t *wide = MADArchiveWidePath(path);
	if (wide == NULL) { errno = EINVAL; return -1; }
	int fd = _wopen(wide, _O_RDONLY | _O_BINARY);
	free(wide);
	return fd;
#else
	int fd;
	do { fd = open(path, O_RDONLY); } while (fd < 0 && errno == EINTR);
	return fd;
#endif
}

static int MADArchiveOpenNewRaw(const char *path, mode_t mode) {
	if (path == NULL || path[0] == '\0') return -1;
#if defined(_WIN32)
	wchar_t *wide = MADArchiveWidePath(path);
	if (wide == NULL) { errno = EINVAL; return -1; }
	int fd = _wopen(wide, _O_WRONLY | _O_CREAT | _O_EXCL | _O_BINARY, _S_IREAD | _S_IWRITE);
	free(wide);
	return fd;
#else
	int fd;
	do { fd = open(path, O_WRONLY | O_CREAT | O_EXCL, mode); } while (fd < 0 && errno == EINTR);
	return fd;
#endif
}

#if defined(_WIN32)
static int MADArchiveOpenReadPath(NSString *path) {
	if (path == nil) return -1;
	return MADArchiveOpenReadRaw(path.UTF8String);
}
#endif

static int MADArchiveOpenNewPath(NSString *path, mode_t mode) {
	if (path == nil) return -1;
#if defined(_WIN32)
	return MADArchiveOpenNewRaw(path.UTF8String, mode);
#else
	return MADArchiveOpenNewRaw(path.fileSystemRepresentation, mode);
#endif
}

static int MADArchiveCloseFd(int fd) {
	if (fd < 0) return 0;
#if defined(_WIN32)
	return _close(fd);
#else
	return close(fd);
#endif
}

static ssize_t MADArchiveReadFd(int fd, void *buffer, size_t length) {
#if defined(_WIN32)
	int count = _read(fd, buffer, (unsigned int)(length > (size_t)0x7fffffff ? (size_t)0x7fffffff : length));
	return (ssize_t)count;
#else
	return read(fd, buffer, length);
#endif
}

static ssize_t MADArchiveWriteFd(int fd, const void *buffer, size_t length) {
#if defined(_WIN32)
	int count = _write(fd, buffer, (unsigned int)(length > (size_t)0x7fffffff ? (size_t)0x7fffffff : length));
	return (ssize_t)count;
#else
	return write(fd, buffer, length);
#endif
}

static int MADArchiveFsyncFd(int fd) {
#if defined(_WIN32)
	return _commit(fd);
#else
	return fsync(fd);
#endif
}

static int MADArchiveUnlinkRaw(const char *path) {
#if defined(_WIN32)
	wchar_t *wide = MADArchiveWidePath(path);
	if (wide == NULL) return -1;
	int result = _wunlink(wide);
	free(wide);
	return result;
#else
	return unlink(path);
#endif
}

static BOOL MADArchiveWriteAll(int fd, const uint8_t *bytes, size_t length, int *outError) {
	while (length > 0) {
		ssize_t count = MADArchiveWriteFd(fd, bytes, length);
		if (count < 0) {
			if (errno == EINTR) continue;
			if (outError) *outError = errno;
			return NO;
		}
		if (count == 0) {
			if (outError) *outError = EIO;
			return NO;
		}
		bytes += (size_t)count;
		length -= (size_t)count;
	}
	return YES;
}

static NSDate *MADArchiveEntryDate(struct archive_entry *entry) {
	double seconds = (double)archive_entry_mtime(entry) + (double)archive_entry_mtime_nsec(entry) / 1000000000.0;
	return [NSDate dateWithTimeIntervalSince1970: seconds];
}

static BOOL MADArchivePathIsSymlink(NSFileManager *manager, NSString *path) {
	NSDictionary *attributes = [manager attributesOfItemAtPath: path error: NULL];
	return attributes != nil &&
		[attributes[NSFileType] isEqualToString: NSFileTypeSymbolicLink];
}

/// Creates one directory for an extracted working copy with owner-private
/// permissions independent of any archive member mode: 0700 on POSIX (Windows
/// children inherit the private workspace DACL from their parent).
static BOOL MADArchiveCreatePrivateDirectory(NSString *path, NSError **error) {
#if defined(_WIN32)
	NSError *createError = nil;
	if (!MADWinCreatePrivateDirectory(path, &createError)) {
		if (error) *error = createError;
		return NO;
	}
	return YES;
#else
	if (![[NSFileManager defaultManager] createDirectoryAtPath: path
									withIntermediateDirectories: NO
													 attributes: @{ NSFilePosixPermissions: @0700 }
														  error: error]) {
		return NO;
	}
	if (chmod(path.fileSystemRepresentation, 0700) != 0) {
		if (error) {
			*error = [NSError errorWithDomain: NSPOSIXErrorDomain
										 code: errno
									 userInfo: @{ NSLocalizedDescriptionKey:
				[NSString stringWithFormat: @"Could not make %@ owner-private.", path] }];
		}
		return NO;
	}
	return YES;
#endif
}

/// Restricts an extracted regular file to owner read/write on POSIX; Windows
/// files inherit the private workspace DACL.
static BOOL MADArchiveProtectExtractedFile(NSString *path, int descriptor) {
#if defined(_WIN32)
	(void)path;
	(void)descriptor;
	return YES;
#else
	if (descriptor >= 0 && fchmod(descriptor, 0600) != 0) return NO;
	if (descriptor < 0 && chmod(path.fileSystemRepresentation, 0600) != 0) return NO;
	return YES;
#endif
}

/// Creates every missing directory component of `path` below `stopAt` (which
/// already exists) and records the ones created so a failure can remove them.
static BOOL MADArchiveCreateDirectoriesBelow(NSString *stopAt, NSString *path,
											 NSMutableArray<NSString *> *createdDirectories,
											 NSString **outReason) {
	NSFileManager *manager = [NSFileManager defaultManager];
	if (path.length == 0) return YES;
	if ([path isEqualToString: stopAt]) return YES;
	if (![path hasPrefix: stopAt]) {
		if (outReason) *outReason = [NSString stringWithFormat: @"An archive path escapes the extraction root: %@", path];
		return NO;
	}
	NSString *relative = [path substringFromIndex: stopAt.length];
	while ([relative hasPrefix: @"/"]) relative = [relative substringFromIndex: 1];
	if (relative.length == 0) return YES;
	NSString *cursor = stopAt;
	for (NSString *component in [relative componentsSeparatedByString: @"/"]) {
		if (component.length == 0) continue;
		cursor = [cursor stringByAppendingPathComponent: component];
		NSDictionary *attributes = [manager attributesOfItemAtPath: cursor error: NULL];
		if (attributes != nil) {
			NSString *type = attributes[NSFileType];
			if ([type isEqualToString: NSFileTypeSymbolicLink]) {
				if (outReason) *outReason = [NSString stringWithFormat: @"An archive path traverses a symbolic link: %@", cursor];
				return NO;
			}
			if (![type isEqualToString: NSFileTypeDirectory]) {
				if (outReason) *outReason = [NSString stringWithFormat: @"A file blocks the archive directory: %@", cursor];
				return NO;
			}
			continue;
		}
		NSError *error = nil;
		if (!MADArchiveCreatePrivateDirectory(cursor, &error)) {
			if (outReason) *outReason = [NSString stringWithFormat: @"Cannot create %@: %@",
				cursor, error.localizedDescription ?: @"directory creation failed"];
			return NO;
		}
		[createdDirectories addObject: cursor];
	}
	return YES;
}

/// Ensures `path` exists as a directory, creating missing ancestors.  The list of
/// created directories is returned for failure cleanup.  Used only for the root
/// and its parents, so ancestors outside the extraction root are never removed
/// when they already exist; symlinks in system ancestors (for example /var on
/// macOS) are followed, as the filesystem expects.
static BOOL MADArchiveEnsurePath(NSString *path, NSMutableArray<NSString *> *createdDirectories,
								 NSString **outReason) {
	NSFileManager *manager = [NSFileManager defaultManager];
	BOOL isDirectory = NO;
	if ([manager fileExistsAtPath: path isDirectory: &isDirectory]) {
		if (!isDirectory) {
			if (outReason) *outReason = [NSString stringWithFormat: @"The extraction root is not a directory: %@", path];
			return NO;
		}
		return YES;
	}
	NSMutableArray<NSString *> *missing = [NSMutableArray array];
	NSString *cursor = path;
	while (cursor.length > 1 && ![manager fileExistsAtPath: cursor]) {
		[missing insertObject: cursor atIndex: 0];
		NSString *parent = [cursor stringByDeletingLastPathComponent];
		if (parent.length == 0 || [parent isEqualToString: cursor]) break;
		cursor = parent;
	}
	for (NSString *directory in missing) {
		NSError *error = nil;
		if (!MADArchiveCreatePrivateDirectory(directory, &error)) {
			if (outReason) *outReason = [NSString stringWithFormat: @"Cannot create %@: %@",
				directory, error.localizedDescription ?: @"directory creation failed"];
			for (NSString *createdPath in [createdDirectories reverseObjectEnumerator]) {
				[manager removeItemAtPath: createdPath error: NULL];
			}
			[createdDirectories removeAllObjects];
			return NO;
		}
		[createdDirectories addObject: directory];
	}
	return YES;
}

static BOOL MADArchivePathIsAbsolute(NSString *path) {
	if (path.length == 0) return NO;
#if defined(_WIN32)
	if (path.length >= 3) {
		unichar drive = [path characterAtIndex: 0];
		unichar colon = [path characterAtIndex: 1];
		unichar slash = [path characterAtIndex: 2];
		BOOL asciiLetter = (drive >= 'A' && drive <= 'Z') || (drive >= 'a' && drive <= 'z');
		if (asciiLetter && colon == ':' && (slash == '/' || slash == '\\')) return YES;
	}
	if ([path hasPrefix: @"\\\\"] || [path hasPrefix: @"//"]) return YES;
#endif
	return [path hasPrefix: @"/"];
}

static BOOL MADArchivePathInsideRoot(NSString *root, NSString *target) {
#if defined(_WIN32)
	NSString *rootCompare = [[root stringByReplacingOccurrencesOfString: @"\\" withString: @"/"] lowercaseString];
	NSString *targetCompare = [[target stringByReplacingOccurrencesOfString: @"\\" withString: @"/"] lowercaseString];
#else
	NSString *rootCompare = root;
	NSString *targetCompare = target;
#endif
	if ([targetCompare isEqualToString: rootCompare]) return YES;
	NSString *prefix = [rootCompare hasSuffix: @"/"] ? rootCompare : [rootCompare stringByAppendingString: @"/"];
	return targetCompare.length > prefix.length && [targetCompare hasPrefix: prefix];
}

typedef struct {
	int fd;
	unsigned char *buffer;
	size_t length;
} MADArchiveReadState;

static int MADArchiveStreamOpen(struct archive *archive, void *client) {
	(void)archive;
	(void)client;
	return ARCHIVE_OK;
}

static int MADArchiveStreamClose(struct archive *archive, void *client) {
	(void)archive;
	(void)client;
	return ARCHIVE_OK;
}

static la_ssize_t MADArchiveStreamRead(struct archive *archive, void *client, const void **buffer) {
	MADArchiveReadState *state = (MADArchiveReadState *)client;
	for (;;) {
		ssize_t count = MADArchiveReadFd(state->fd, state->buffer, state->length);
		if (count < 0) {
			if (errno == EINTR) continue;
			archive_set_error(archive, errno, "Cannot read the archive");
			return -1;
		}
		*buffer = state->buffer;
		return (la_ssize_t)count;
	}
}

/// Streams the archive into an exact root path.  Members are validated and written
/// through private paths; existing entries are never overwritten.  Nothing here
/// changes the process working directory.
static int MADArchiveExtractRootBody(const char *sourceC, const char *rootC,
									 long long headerOffset, char **outReason) {
	if (outReason) *outReason = NULL;
	if (sourceC == NULL || rootC == NULL || sourceC[0] == '\0' || rootC[0] == '\0' ||
		headerOffset < 0) {
		MADArchiveSetReason(outReason, @"The archive source or destination is invalid.");
		return ARCHIVE_FAILED;
	}
	NSString *sourcePath = [NSString stringWithUTF8String: sourceC];
	NSString *rootString = [NSString stringWithUTF8String: rootC];
	NSFileManager *manager = [NSFileManager defaultManager];
	if (sourcePath == nil || rootString == nil) {
		MADArchiveSetReason(outReason, @"An archive path is not valid UTF-8.");
		return ARCHIVE_FAILED;
	}
	NSString *validationSourcePath = sourcePath;
	if (!MADArchivePathIsAbsolute(validationSourcePath) && manager.currentDirectoryPath.length > 0) {
		validationSourcePath = [manager.currentDirectoryPath stringByAppendingPathComponent: validationSourcePath];
	}
	validationSourcePath = validationSourcePath.stringByStandardizingPath;
	BOOL sourceIsDirectory = NO;
	if (![manager fileExistsAtPath: validationSourcePath isDirectory: &sourceIsDirectory] || sourceIsDirectory) {
		MADArchiveSetReason(outReason, [NSString stringWithFormat:
			@"The archive '%@' is missing or is not a regular file.", sourcePath.lastPathComponent]);
		return ARCHIVE_FAILED;
	}
	NSString *rootPath = rootString;
	if (!MADArchivePathIsAbsolute(rootPath) && manager.currentDirectoryPath.length > 0) {
		rootPath = [manager.currentDirectoryPath stringByAppendingPathComponent: rootPath];
	}
	NSURL *rootURL = [NSURL fileURLWithPath: rootPath isDirectory: YES];
	rootPath = rootURL.path.stringByStandardizingPath;
	if (MADArchivePathIsSymlink(manager, rootPath)) {
		MADArchiveSetReason(outReason, [NSString stringWithFormat: @"The extraction root is a symbolic link: %@", rootPath]);
		return ARCHIVE_FAILED;
	}

	int sourceFd = MADArchiveOpenReadRaw(sourceC);
	if (sourceFd < 0) {
		MADArchiveSetReasonErrno(outReason, [NSString stringWithFormat: @"The archive '%@' could not be opened", sourcePath.lastPathComponent], errno);
		return ARCHIVE_FAILED;
	}
	long long position = 0;
#if defined(_WIN32)
	position = (long long)_lseeki64(sourceFd, (long long)headerOffset, SEEK_SET);
#else
	position = (long long)lseek(sourceFd, (off_t)headerOffset, SEEK_SET);
#endif
	if (position < 0) {
		MADArchiveSetReasonErrno(outReason, @"The archive header could not be skipped", errno);
		MADArchiveCloseFd(sourceFd);
		return ARCHIVE_FAILED;
	}

	NSMutableArray<NSString *> *createdAncestors = [NSMutableArray array];
	NSMutableArray<NSString *> *createdDirectories = [NSMutableArray array];
	NSMutableArray<NSString *> *createdFiles = [NSMutableArray array];
	NSMutableArray<NSDictionary *> *directoryAttributes = [NSMutableArray array];
	NSMutableSet<NSString *> *seenMembers = [NSMutableSet set];
	NSString *failureReason = nil;
	BOOL rootExisted = [manager fileExistsAtPath: rootPath isDirectory: NULL];
	BOOL rootCreated = NO;
	int result = ARCHIVE_FAILED;

	if (!rootExisted) {
		NSString *parentPath = [rootPath stringByDeletingLastPathComponent];
		if (!MADArchiveEnsurePath(parentPath, createdAncestors, &failureReason)) {
			MADArchiveCloseFd(sourceFd);
			MADArchiveSetReason(outReason, failureReason);
			return ARCHIVE_FAILED;
		}
		NSError *rootError = nil;
		if (!MADArchiveCreatePrivateDirectory(rootPath, &rootError)) {
			MADArchiveSetReason(outReason, [NSString stringWithFormat: @"Cannot create the extraction root %@: %@",
				rootPath, rootError.localizedDescription ?: @"unknown error"]);
			MADArchiveCloseFd(sourceFd);
			for (NSString *directory in [createdAncestors reverseObjectEnumerator]) {
				[manager removeItemAtPath: directory error: NULL];
			}
			return ARCHIVE_FAILED;
		}
		rootCreated = YES;
	}
#if !defined(_WIN32)
	// An existing extraction root is a working copy too: keep it owner-private
	// before any member is written.
	if (chmod(rootPath.fileSystemRepresentation, 0700) != 0) {
		MADArchiveSetReason(outReason, [NSString stringWithFormat: @"Cannot restrict the extraction root %@: %s",
			rootPath, strerror(errno)]);
		MADArchiveCloseFd(sourceFd);
		if (rootCreated) [manager removeItemAtPath: rootPath error: NULL];
		for (NSString *directory in [createdAncestors reverseObjectEnumerator]) {
			[manager removeItemAtPath: directory error: NULL];
		}
		return ARCHIVE_FAILED;
	}
#endif

	MADArchiveReadState state;
	state.fd = sourceFd;
	state.length = 65536;
	state.buffer = (unsigned char *)malloc(state.length);
	if (state.buffer == NULL) {
		MADArchiveSetReason(outReason, @"Memory for archive extraction could not be allocated.");
		MADArchiveCloseFd(sourceFd);
		if (rootCreated) [manager removeItemAtPath: rootPath error: NULL];
		for (NSString *directory in [createdAncestors reverseObjectEnumerator]) {
			[manager removeItemAtPath: directory error: NULL];
		}
		return ARCHIVE_FAILED;
	}
	struct archive *sourceArchive = archive_read_new();
	archive_read_support_format_all(sourceArchive);
	archive_read_support_filter_bzip2(sourceArchive);
	int r = archive_read_open2(sourceArchive, &state, MADArchiveStreamOpen,
							   MADArchiveStreamRead, NULL, MADArchiveStreamClose);
	if (r < ARCHIVE_OK) {
		MADArchiveSetReason(outReason, [NSString stringWithFormat: @"The archive could not be opened: %s",
			archive_error_string(sourceArchive) ?: "unknown error"]);
		archive_read_free(sourceArchive);
		free(state.buffer);
		MADArchiveCloseFd(sourceFd);
		if (rootCreated) [manager removeItemAtPath: rootPath error: NULL];
		for (NSString *directory in [createdAncestors reverseObjectEnumerator]) {
			[manager removeItemAtPath: directory error: NULL];
		}
		return ARCHIVE_FAILED;
	}

	uint8_t buffer[65536];
	struct archive_entry *entry = NULL;
	size_t memberCount = 0;
	for (;;) {
		r = archive_read_next_header(sourceArchive, &entry);
		if (r == ARCHIVE_EOF) break;
		if (r != ARCHIVE_OK && r != ARCHIVE_WARN) {
			if (failureReason == nil) {
				failureReason = [NSString stringWithFormat: @"The archive could not be read: %s",
					archive_error_string(sourceArchive) ?: "unknown error"];
			}
			break;
		}
		const char *entryName = archive_entry_pathname_utf8(entry);
		NSString *pathname = entryName ? [NSString stringWithUTF8String: entryName] : nil;
		NSArray<NSString *> *components = nil;
		if (pathname == nil || !MADArchiveMemberComponents(pathname, &components, &failureReason)) {
			if (pathname == nil) failureReason = @"An archive member has a name that is not valid UTF-8.";
			break;
		}
		NSString *memberKey = [components componentsJoinedByString: @"/"];
#if defined(_WIN32)
		memberKey = memberKey.lowercaseString;
#endif
		if ([seenMembers containsObject: memberKey]) {
			failureReason = [NSString stringWithFormat: @"An archive member appears more than once: %@", pathname];
			break;
		}
		[seenMembers addObject: memberKey];
		memberCount++;
		if (archive_entry_hardlink(entry) != NULL) {
			failureReason = [NSString stringWithFormat: @"Hard-link archive members are not supported: %@", pathname];
			break;
		}
		mode_t fileType = archive_entry_filetype(entry);
		if (!S_ISREG(fileType) && !S_ISDIR(fileType)) {
			if (S_ISLNK(fileType)) {
				failureReason = [NSString stringWithFormat: @"Symbolic-link archive members are not supported: %@", pathname];
			} else {
				failureReason = [NSString stringWithFormat: @"The archive member type is not supported: %@", pathname];
			}
			break;
		}

		NSURL *targetURL = rootURL;
		for (NSString *component in components) {
			targetURL = [targetURL URLByAppendingPathComponent: component];
		}
		NSString *targetPath = targetURL.path.stringByStandardizingPath;
		if (!MADArchivePathInsideRoot(rootPath, targetPath)) {
			failureReason = [NSString stringWithFormat: @"An archive member escapes the extraction root: %@", pathname];
			break;
		}
		NSString *parentPath = targetPath.stringByDeletingLastPathComponent;
		if (!MADArchiveCreateDirectoriesBelow(rootPath, parentPath, createdDirectories, &failureReason)) {
			if (failureReason == nil) {
				failureReason = [NSString stringWithFormat: @"Cannot create the parent directory for %@.", pathname];
			}
			break;
		}

		NSDictionary *existing = [manager attributesOfItemAtPath: targetPath error: NULL];
		BOOL createdByExtraction = (existing == nil) || [createdDirectories containsObject: targetPath];
		if (S_ISDIR(fileType)) {
			if (existing != nil) {
				NSString *type = existing[NSFileType];
				if ([type isEqualToString: NSFileTypeSymbolicLink]) {
					failureReason = [NSString stringWithFormat: @"A symbolic link blocks the archive directory: %@", targetPath];
					break;
				}
				if (![type isEqualToString: NSFileTypeDirectory]) {
					failureReason = [NSString stringWithFormat: @"A file blocks the archive directory: %@", targetPath];
					break;
				}
			} else if (!MADArchiveCreateDirectoriesBelow(rootPath, targetPath, createdDirectories, &failureReason)) {
				break;
			}
			if (createdByExtraction) {
				[directoryAttributes addObject: @{
					@"path": targetPath,
					@"date": MADArchiveEntryDate(entry),
					@"permissions": @(archive_entry_perm(entry) & 0777),
				}];
			}
		} else {
			if (existing != nil) {
				failureReason = [NSString stringWithFormat: @"An archive file collides with existing content: %@", targetPath];
				break;
			}
			int fd = MADArchiveOpenNewPath(targetPath, 0600);
			if (fd < 0) {
				failureReason = [NSString stringWithFormat: @"Cannot create the archive file %@: %s",
					targetPath, strerror(errno)];
				break;
			}
			if (!MADArchiveProtectExtractedFile(targetPath, fd)) {
				failureReason = [NSString stringWithFormat: @"Cannot restrict the archive file %@: %s",
					targetPath, strerror(errno)];
				MADArchiveCloseFd(fd);
				[createdFiles addObject: targetPath];
				break;
			}
			[createdFiles addObject: targetPath];
			BOOL wrote = YES;
			la_ssize_t count = 0;
			while ((count = archive_read_data(sourceArchive, buffer, sizeof(buffer))) != 0) {
				if (count < 0) {
					failureReason = [NSString stringWithFormat: @"The archive data for %@ is truncated or corrupt: %s",
						pathname, archive_error_string(sourceArchive) ?: "unknown error"];
					wrote = NO;
					break;
				}
				int writeError = 0;
				if (!MADArchiveWriteAll(fd, buffer, (size_t)count, &writeError)) {
					failureReason = [NSString stringWithFormat: @"Cannot write %@: %s",
						targetPath, strerror(writeError)];
					wrote = NO;
					break;
				}
			}
			int closeResult = MADArchiveCloseFd(fd);
			if (wrote && closeResult != 0) {
				failureReason = [NSString stringWithFormat: @"Cannot close %@: %s", targetPath, strerror(errno)];
				wrote = NO;
			}
			if (!wrote) break;
			// Keep the owner-private 0600 mode regardless of the archive member
			// mode; only the modification date comes from the entry.
			[manager setAttributes: @{
				NSFileModificationDate: MADArchiveEntryDate(entry),
			} ofItemAtPath: targetPath error: NULL];
		}
	}

	if (r == ARCHIVE_EOF && failureReason == nil && memberCount == 0) {
		failureReason = @"The archive contains no members.";
	}
	if (r == ARCHIVE_EOF && failureReason == nil) {
		NSArray<NSDictionary *> *sortedDirectories = [directoryAttributes sortedArrayUsingComparator:
			^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
			NSUInteger left = [a[@"path"] length];
			NSUInteger right = [b[@"path"] length];
			if (left == right) return NSOrderedSame;
			return left > right ? NSOrderedAscending : NSOrderedDescending;
		}];
		for (NSDictionary *attributes in sortedDirectories) {
			// Directories stay owner-private 0700 regardless of the archive mode.
			[manager setAttributes: @{
				NSFileModificationDate: attributes[@"date"],
			} ofItemAtPath: attributes[@"path"] error: NULL];
		}
		result = ARCHIVE_OK;
	} else {
		if (failureReason == nil) {
			failureReason = [NSString stringWithFormat: @"The archive stopped before its end (status %d).", r];
		}
		os_log_error(OS_LOG_DEFAULT, "Archive extraction failed: %s", failureReason.UTF8String);
		MADArchiveSetReason(outReason, failureReason);
		for (NSString *file in [createdFiles reverseObjectEnumerator]) {
			[manager removeItemAtPath: file error: NULL];
		}
		for (NSString *directory in [createdDirectories reverseObjectEnumerator]) {
			[manager removeItemAtPath: directory error: NULL];
		}
		if (rootCreated) {
			[manager removeItemAtPath: rootPath error: NULL];
		}
		for (NSString *directory in [createdAncestors reverseObjectEnumerator]) {
			[manager removeItemAtPath: directory error: NULL];
		}
	}

	archive_read_close(sourceArchive);
	archive_read_free(sourceArchive);
	free(state.buffer);
	MADArchiveCloseFd(sourceFd);
	return result;
}

/// libarchive converts member names through the current locale.  Reading a
/// UTF-8 pax name under the C/POSIX locale fails, so extraction runs under a
/// thread-local UTF-8 locale and restores the caller's locale afterwards.
static int MADArchiveExtractRoot(const char *sourceC, const char *rootC,
								 long long headerOffset, char **outReason) {
#if defined(_WIN32)
	int previousMode = _configthreadlocale(_ENABLE_PER_THREAD_LOCALE);
	const char *current = setlocale(LC_CTYPE, NULL);
	char *saved = current ? _strdup(current) : NULL;
	BOOL changed = setlocale(LC_CTYPE, ".UTF-8") != NULL;
	int result = MADArchiveExtractRootBody(sourceC, rootC, headerOffset, outReason);
	if (changed && saved != NULL) setlocale(LC_CTYPE, saved);
	free(saved);
	if (previousMode != -1) _configthreadlocale(previousMode);
	return result;
#else
	locale_t utf8Locale = newlocale(LC_CTYPE_MASK, "C.UTF-8", (locale_t)0);
	if (utf8Locale == (locale_t)0) utf8Locale = newlocale(LC_CTYPE_MASK, "C.utf8", (locale_t)0);
	if (utf8Locale == (locale_t)0) utf8Locale = newlocale(LC_CTYPE_MASK, "en_US.UTF-8", (locale_t)0);
	if (utf8Locale == (locale_t)0) utf8Locale = newlocale(LC_CTYPE_MASK, "UTF-8", (locale_t)0);
	if (utf8Locale == (locale_t)0) return MADArchiveExtractRootBody(sourceC, rootC, headerOffset, outReason);
	locale_t previousLocale = uselocale(utf8Locale);
	int result = MADArchiveExtractRootBody(sourceC, rootC, headerOffset, outReason);
	if (previousLocale != (locale_t)0) uselocale(previousLocale);
	freelocale(utf8Locale);
	return result;
#endif
}

int mad_archive_validate_member_path(const char *utf8Path, char **outReason) {
	if (outReason) *outReason = NULL;
	NSString *path = utf8Path ? [NSString stringWithUTF8String: utf8Path] : nil;
	NSString *reason = nil;
	if (path == nil || !MADArchiveMemberComponents(path, NULL, &reason)) {
		MADArchiveSetReason(outReason, reason ?: @"An archive member has an invalid path.");
		return ARCHIVE_FAILED;
	}
	return ARCHIVE_OK;
}

int mad_extract_root(const char *source, const char *root, long long headerOffset, char **outReason) {
	return MADArchiveExtractRoot(source, root, headerOffset, outReason);
}

int mad_extract(const char *source, const char *dest, const char *filename) {
	if (source == NULL || dest == NULL || filename == NULL) return ARCHIVE_FAILED;
	NSString *destination = [NSString stringWithUTF8String: dest];
	NSString *name = [NSString stringWithUTF8String: filename];
	if (destination == nil || name == nil) return ARCHIVE_FAILED;
	NSString *root = [destination stringByAppendingPathComponent: name];
	return MADArchiveExtractRoot(source, root.UTF8String, 0, NULL);
}

static int MADArchiveWriteArchiveFile(const char *archiveC, const char *bodyC,
									  const uint8_t *header, size_t headerLength,
									  const char *stageC, char **outReason) {
	if (outReason) *outReason = NULL;
	if (archiveC == NULL || bodyC == NULL || stageC == NULL || header == NULL) {
		MADArchiveSetReason(outReason, @"The archive output paths are invalid.");
		return ARCHIVE_FAILED;
	}
	int bodyFd = MADArchiveOpenReadRaw(bodyC);
	if (bodyFd < 0) {
		MADArchiveSetReasonErrno(outReason, @"The archive body could not be opened", errno);
		return ARCHIVE_FAILED;
	}
	mode_t mode = 0644;
#if defined(_WIN32)
	wchar_t *existingWide = MADArchiveWidePath(archiveC);
	if (existingWide != NULL) {
		DWORD existingAttributes = GetFileAttributesW(existingWide);
		free(existingWide);
		if (existingAttributes != INVALID_FILE_ATTRIBUTES) {
			if ((existingAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0) {
				MADArchiveSetReason(outReason, @"The archive destination is a directory.");
				MADArchiveCloseFd(bodyFd);
				return ARCHIVE_FAILED;
			}
			if ((existingAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
				MADArchiveSetReason(outReason, @"The archive destination is a symbolic link or reparse point; refusing to replace it.");
				MADArchiveCloseFd(bodyFd);
				return ARCHIVE_FAILED;
			}
			if ((existingAttributes & FILE_ATTRIBUTE_READONLY) != 0) {
				MADArchiveSetReason(outReason, @"The archive destination is read-only.");
				MADArchiveCloseFd(bodyFd);
				return ARCHIVE_FAILED;
			}
		}
	}
#else
	BOOL preserveExistingMode = NO;
	struct stat existing;
	if (lstat(archiveC, &existing) == 0) {
		if (S_ISLNK(existing.st_mode)) {
			MADArchiveSetReason(outReason, @"The archive destination is a symbolic link; refusing to replace it.");
			MADArchiveCloseFd(bodyFd);
			return ARCHIVE_FAILED;
		}
		if (!S_ISREG(existing.st_mode)) {
			MADArchiveSetReason(outReason, @"The archive destination is not a regular file.");
			MADArchiveCloseFd(bodyFd);
			return ARCHIVE_FAILED;
		}
		mode = existing.st_mode & 07777;
		preserveExistingMode = YES;
	} else if (errno != ENOENT) {
		MADArchiveSetReasonErrno(outReason, @"The archive destination could not be inspected", errno);
		MADArchiveCloseFd(bodyFd);
		return ARCHIVE_FAILED;
	}
#endif
	int stageFd = MADArchiveOpenNewRaw(stageC, mode);
	if (stageFd < 0) {
		MADArchiveSetReasonErrno(outReason, [NSString stringWithFormat: @"The archive staging file could not be created"], errno);
		MADArchiveCloseFd(bodyFd);
		return ARCHIVE_FAILED;
	}
#if !defined(_WIN32)
	// A new file keeps the mode open(2) produced under the process umask; an
	// existing file keeps its permissions even across the rename.
	if (preserveExistingMode) (void)fchmod(stageFd, mode);
#endif
	BOOL ok = MADArchiveWriteAll(stageFd, header, headerLength, NULL);
	uint8_t buffer[65536];
	while (ok) {
		ssize_t count = MADArchiveReadFd(bodyFd, buffer, sizeof(buffer));
		if (count < 0) {
			if (errno == EINTR) continue;
			MADArchiveSetReasonErrno(outReason, @"The archive body could not be read", errno);
			ok = NO;
			break;
		}
		if (count == 0) break;
		int writeError = 0;
		if (!MADArchiveWriteAll(stageFd, buffer, (size_t)count, &writeError)) {
			MADArchiveSetReasonErrno(outReason, @"The archive staging file could not be written", writeError);
			ok = NO;
			break;
		}
	}
	if (ok && MADArchiveFsyncFd(stageFd) != 0) {
		MADArchiveSetReasonErrno(outReason, @"The archive staging file could not be flushed", errno);
		ok = NO;
	}
	if (MADArchiveCloseFd(stageFd) != 0 && ok) {
		MADArchiveSetReasonErrno(outReason, @"The archive staging file could not be closed", errno);
		ok = NO;
	}
	MADArchiveCloseFd(bodyFd);
	if (!ok) {
		MADArchiveUnlinkRaw(stageC);
		return ARCHIVE_FAILED;
	}
#if defined(_WIN32)
	wchar_t *wideStage = MADArchiveWidePath(stageC);
	wchar_t *wideArchive = MADArchiveWidePath(archiveC);
	BOOL replaced = wideStage != NULL && wideArchive != NULL &&
		MoveFileExW(wideStage, wideArchive, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
	free(wideStage);
	free(wideArchive);
	if (!replaced) {
		MADArchiveSetReason(outReason, @"The archive could not replace the destination file.");
		MADArchiveUnlinkRaw(stageC);
		return ARCHIVE_FAILED;
	}
#else
	if (rename(stageC, archiveC) != 0) {
		MADArchiveSetReasonErrno(outReason, @"The archive could not replace the destination file", errno);
		MADArchiveUnlinkRaw(stageC);
		return ARCHIVE_FAILED;
	}
#endif
	return ARCHIVE_OK;
}

int mad_write_archive_file(const char *archivePath, const char *bodyPath,
						   const uint8_t *header, size_t headerLength,
						   const char *stagePath, char **outReason) {
	return MADArchiveWriteArchiveFile(archivePath, bodyPath, header, headerLength,
									  stagePath, outReason);
}

void mad_archive_entry_set_attributes(struct archive_entry **e, struct stat *st, int reproducible) {
	// A reproducible member carries none of what the machine put in it -- owner,
	// group, device, links, modification time -- just its path and its bytes, so the
	// same members make the same archive on any machine and on either platform
	// (docs/project/registers/BUGS.md, the .mad byte-identity entry).
	if (reproducible) {
		archive_entry_set_uid(*e, 0);
		archive_entry_set_gid(*e, 0);
		archive_entry_set_dev(*e, 0);
		archive_entry_set_nlink(*e, 1);
		archive_entry_set_mode(*e, (*st).st_mode);
		archive_entry_set_mtime(*e, MADArchiveReproducibleModificationTime, 0);
	} else {
		archive_entry_set_gid(*e, (*st).st_gid);
		archive_entry_set_uid(*e, (*st).st_uid);
		archive_entry_set_dev(*e, (*st).st_dev);
		archive_entry_set_mode(*e, (*st).st_mode);
		archive_entry_set_nlink(*e, (*st).st_nlink);
#if __APPLE__
		archive_entry_set_mtime(*e, (*st).st_mtimespec.tv_sec, (*st).st_mtimespec.tv_nsec);
		archive_entry_set_birthtime(*e, (*st).st_birthtimespec.tv_sec, (*st).st_birthtimespec.tv_nsec);
#elif defined(_WIN32)
		archive_entry_set_mtime(*e, (*st).st_mtime, 0);
#else
		archive_entry_set_mtime(*e, (*st).st_mtim.tv_sec, (*st).st_mtim.tv_nsec);
#endif
	}

	if (S_ISREG((*st).st_mode)) {
		archive_entry_set_filetype(*e, AE_IFREG);
		archive_entry_set_perm(*e, 0644);
	} else if (S_ISDIR((*st).st_mode)) {
		archive_entry_set_filetype(*e, AE_IFDIR);
		archive_entry_set_perm(*e, 0755);
	} else if (S_ISCHR((*st).st_mode)) {
		archive_entry_set_filetype(*e, AE_IFCHR);
		archive_entry_set_perm(*e, 0644);
	} else if (S_ISLNK((*st).st_mode)) {
		archive_entry_set_filetype(*e, AE_IFLNK);
		archive_entry_set_perm(*e, 0644);
	} else if (S_ISBLK((*st).st_mode)) {
		archive_entry_set_filetype(*e, AE_IFBLK);
		archive_entry_set_perm(*e, 0644);
	} else {
		archive_entry_set_filetype(*e, AE_IFREG);
		archive_entry_set_perm(*e, 0644);
	}
}

static int MADArchiveStreamMemberData(struct archive *archive, int fd, off_t expectedSize) {
	uint8_t buffer[65536];
	off_t total = 0;
	for (;;) {
		ssize_t count = MADArchiveReadFd(fd, buffer, sizeof(buffer));
		if (count < 0) {
			if (errno == EINTR) continue;
			os_log_error(OS_LOG_DEFAULT, "Error reading archive member: %s.", strerror(errno));
			return -1;
		}
		if (count == 0) break;
		la_ssize_t written = archive_write_data(archive, buffer, (size_t)count);
		if (written < 0 || written != (la_ssize_t)count) {
			os_log_error(OS_LOG_DEFAULT, "Error: archive_write_data() returned %ld: %s.",
						 (long)written, archive_error_string(archive) ?: "no error string");
			return (int)(written < 0 ? written : -1);
		}
		total += (off_t)count;
	}
	if (total != expectedSize) {
		os_log_error(OS_LOG_DEFAULT, "Archive member changed size while being read.");
		return -1;
	}
	return ARCHIVE_OK;
}

int mad_archive_write_file(struct archive *archive, const char *filename, const char *relativePath, int reproducible) {
#if defined(_WIN32)
	// Foundation names a Unicode source directory and member; the data is then
	// streamed in bounded chunks so a large member is never resident in memory.
	NSString *filePath = filename ? [NSString stringWithUTF8String: filename] : nil;
	NSString *entryPath = relativePath ? [NSString stringWithUTF8String: relativePath] : nil;
	if (filePath == nil || entryPath == nil) return -1;
	entryPath = [entryPath stringByReplacingOccurrencesOfString: @"\\" withString: @"/"];
	wchar_t *wideName = MADArchiveWidePath(filename);
	if (wideName == NULL) return -1;
	DWORD fileAttributes = GetFileAttributesW(wideName);
	free(wideName);
	if (fileAttributes == INVALID_FILE_ATTRIBUTES ||
		(fileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0) {
		os_log_error(OS_LOG_DEFAULT, "Unsupported or missing member for %s.", filename);
		return -1;
	}
	NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath: filePath error: NULL];
	if (attributes == nil) {
		os_log_error(OS_LOG_DEFAULT, "Failed to get file status for %s.", filename);
		return -1;
	}
	BOOL isDirectory = (fileAttributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
	struct stat st;
	memset(&st, 0, sizeof(st));
	st.st_mode = isDirectory ? (S_IFDIR | 0755) : (S_IFREG | 0644);
	st.st_size = (off_t)[attributes[NSFileSize] longLongValue];
	st.st_mtime = (time_t)[attributes[NSFileModificationDate] timeIntervalSince1970];
	st.st_nlink = 1;
	struct archive_entry *entry = archive_entry_new2(archive);
	archive_entry_set_pathname(entry, entryPath.UTF8String);
	archive_entry_set_size(entry, st.st_size);
	mad_archive_entry_set_attributes(&entry, &st, reproducible);
	int status = archive_write_header(archive, entry);
	archive_entry_free(entry);
	if (status != ARCHIVE_OK) {
		os_log_error(OS_LOG_DEFAULT, "Error: archive_write_header() returned %d: %s.",
					 status, archive_error_string(archive) ?: "no error string");
		return status;
	}
	if (!isDirectory && st.st_size > 0) {
		int fd = MADArchiveOpenReadPath(filePath);
		if (fd < 0) {
			os_log_error(OS_LOG_DEFAULT, "Failed to open file %s.", filename);
			return -1;
		}
		status = MADArchiveStreamMemberData(archive, fd, st.st_size);
		int closeStatus = MADArchiveCloseFd(fd);
		if (status == ARCHIVE_OK && closeStatus != 0) status = -1;
	}
	return status;
#else
	int fd = 0, status = 0;
	struct archive_entry *entry = NULL;
	struct stat st;
	if ((status = lstat(filename, &st)) < 0) {
		os_log_error(OS_LOG_DEFAULT, "Failed to get file status for %s.", filename);
		return status;
	}
	if (S_ISLNK(st.st_mode) || (!S_ISREG(st.st_mode) && !S_ISDIR(st.st_mode))) {
		os_log_error(OS_LOG_DEFAULT, "Unsupported member type for %s.", filename);
		return -1;
	}
	entry = archive_entry_new2(archive);
	archive_entry_copy_stat(entry, &st);
	archive_entry_set_pathname(entry, relativePath);
	mad_archive_entry_set_attributes(&entry, &st, reproducible);
	status = archive_write_header(archive, entry);
	if (status != ARCHIVE_OK) {
		os_log_error(OS_LOG_DEFAULT, "Error: archive_write_header() returned %d: %s.",
					 status, archive_error_string(archive) ?: "no error string");
		archive_entry_free(entry);
		return status;
	}
	if (S_ISREG(st.st_mode) && st.st_size > 0) {
		fd = MADArchiveOpenReadRaw(filename);
		if (fd == -1) {
			os_log_error(OS_LOG_DEFAULT, "Failed to open file %s: %s.", filename, strerror(errno));
			archive_entry_free(entry);
			return -1;
		}
		status = MADArchiveStreamMemberData(archive, fd, st.st_size);
		if (close(fd) == -1) {
			os_log_error(OS_LOG_DEFAULT, "Error (%d): %s.", errno, strerror(errno));
			if (status == ARCHIVE_OK) status = -1;
		}
	}
	archive_entry_free(entry);
	return status;
#endif
}
