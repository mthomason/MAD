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
#if __APPLE__
#import <copyfile.h>
#else
#import <MADCompatFileCopy.h>
#endif

#import <MADFoundation/madlog.h>

#import <Foundation/Foundation.h>
#if defined(_WIN32)
#import <direct.h>
#import <windows.h>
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

static BOOL MADArchivePathIsSymlink(NSFileManager *manager, NSString *path) {
	NSDictionary *attributes = [manager attributesOfItemAtPath: path error: NULL];
	return attributes != nil &&
		[attributes[NSFileType] isEqualToString: NSFileTypeSymbolicLink];
}

/// Creates every missing directory in `path` below `root`, recording the ones this
/// extraction created so a failure can remove them again.  An existing symbolic
/// link in the path is refused rather than followed.
static BOOL MADArchiveCreateDirectories(NSURL *root, NSString *path,
										NSMutableArray<NSString *> *createdDirectories,
										NSString **outReason) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSMutableArray<NSString *> *missing = [NSMutableArray array];
	NSString *cursor = path;
	NSString *rootPath = root.path;
	while (cursor.length > rootPath.length && ![manager fileExistsAtPath: cursor]) {
		[missing insertObject: cursor atIndex: 0];
		cursor = [cursor stringByDeletingLastPathComponent];
	}
	if (cursor.length >= rootPath.length && MADArchivePathIsSymlink(manager, cursor)) {
		if (outReason) *outReason = [NSString stringWithFormat: @"An archive path traverses a symbolic link: %@", cursor];
		return NO;
	}
	for (NSString *directory in missing) {
		NSError *error = nil;
		if (![manager createDirectoryAtPath: directory withIntermediateDirectories: NO
								 attributes: nil error: &error]) {
			if (outReason) *outReason = [NSString stringWithFormat: @"Cannot create %@: %@", directory, error.localizedDescription];
			return NO;
		}
		[createdDirectories addObject: directory];
	}
	return YES;
}

static BOOL MADArchivePathTraversesSymlink(NSURL *root, NSArray<NSString *> *components,
										   NSUInteger count, NSSet<NSString *> *createdSymlinks,
										   NSString **outReason) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *cursor = root;
	for (NSUInteger index = 0; index < count; index++) {
		cursor = [cursor URLByAppendingPathComponent: components[index]];
		NSString *standard = [cursor.path stringByStandardizingPath];
		if ([createdSymlinks containsObject: [standard lowercaseString]] ||
			MADArchivePathIsSymlink(manager, cursor.path)) {
			if (outReason) *outReason = [NSString stringWithFormat: @"An archive path traverses a symbolic link: %@", cursor.path];
			return YES;
		}
	}
	return NO;
}

/// Extraction writes each member through Foundation at its absolute, Unicode
/// destination.  It never changes the process working directory and never uses
/// libarchive's disk writer, whose relative member paths resolve against that
/// shared directory.  Regular files and directories are supported; symlinks are
/// created where the platform permits it, and hard links or any other member type
/// fail explicitly rather than being silently skipped.
static int MADFoundationExtract(const char *sourceC, const char *destC, const char *filenameC) {
	if (sourceC == NULL || destC == NULL || filenameC == NULL) return ARCHIVE_FAILED;
	NSString *sourcePath = [NSString stringWithUTF8String: sourceC];
	NSString *destPath = [NSString stringWithUTF8String: destC];
	NSString *filename = [NSString stringWithUTF8String: filenameC];
	if (sourcePath == nil || destPath == nil || filename == nil) return ARCHIVE_FAILED;

	NSFileManager *manager = [NSFileManager defaultManager];
	BOOL sourceIsDirectory = NO;
	if ([manager fileExistsAtPath: sourcePath isDirectory: &sourceIsDirectory] && sourceIsDirectory) {
#if __APPLE__
		return copyfile(sourceC, destC, NULL,
						COPYFILE_RECURSIVE | COPYFILE_ALL | COPYFILE_COPY_DATA | COPYFILE_COPY_XATTR) == 0
			? ARCHIVE_OK : ARCHIVE_FAILED;
#elif defined(_WIN32)
		return [manager copyItemAtPath: sourcePath toPath: destPath error: NULL] ? ARCHIVE_OK : ARCHIVE_FAILED;
#else
		return MADCompatCopyPath(sourceC, destC) == 0 ? ARCHIVE_OK : ARCHIVE_FAILED;
#endif
	}
	NSData *bytes = [NSData dataWithContentsOfFile: sourcePath];
	if (bytes == nil) {
		os_log_error(OS_LOG_DEFAULT, "Cannot read the archive at %s.", sourceC);
		return ARCHIVE_FAILED;
	}

	NSURL *root = [[NSURL fileURLWithPath: destPath isDirectory: YES] URLByAppendingPathComponent: filename
																				  isDirectory: YES];
	BOOL rootIsDirectory = NO;
	BOOL rootExisted = [manager fileExistsAtPath: root.path isDirectory: &rootIsDirectory];
	if (rootExisted && !rootIsDirectory) {
		os_log_error(OS_LOG_DEFAULT, "The extraction root is not a directory: %s", root.path.UTF8String);
		return ARCHIVE_FAILED;
	}
	if (!rootExisted && ![manager createDirectoryAtPath: root.path withIntermediateDirectories: YES
											 attributes: nil error: NULL]) {
		os_log_error(OS_LOG_DEFAULT, "Cannot create the extraction root: %s", root.path.UTF8String);
		return ARCHIVE_FAILED;
	}

	NSMutableArray<NSString *> *createdFiles = [NSMutableArray array];
	NSMutableArray<NSString *> *createdDirectories = [NSMutableArray array];
	NSMutableArray<NSDictionary *> *directoryAttributes = [NSMutableArray array];
	NSMutableSet<NSString *> *symlinkPaths = [NSMutableSet set];
	NSString *failureReason = nil;
	int result = ARCHIVE_FAILED;

	struct archive *sourceArchive = archive_read_new();
	archive_read_support_format_all(sourceArchive);
	archive_read_support_filter_bzip2(sourceArchive);
	int r = archive_read_open_memory(sourceArchive, bytes.bytes, bytes.length);
	if (r < ARCHIVE_OK) {
		os_log_error(OS_LOG_DEFAULT, "The archive cannot be opened: %s",
					 archive_error_string(sourceArchive) ?: "unknown error");
		archive_read_free(sourceArchive);
		if (!rootExisted) [manager removeItemAtPath: root.path error: NULL];
		return ARCHIVE_FAILED;
	}

	struct archive_entry *entry = NULL;
	while ((r = archive_read_next_header(sourceArchive, &entry)) == ARCHIVE_OK ||
		   r == ARCHIVE_WARN) {
		const char *entryName = archive_entry_pathname(entry);
		NSString *pathname = entryName ? [NSString stringWithUTF8String: entryName] : nil;
		NSArray<NSString *> *components = nil;
		if (pathname == nil || !MADArchiveMemberComponents(pathname, &components, &failureReason)) {
			break;
		}
		if (MADArchivePathTraversesSymlink(root, components, components.count - 1,
										  symlinkPaths, &failureReason)) {
			break;
		}
		NSURL *target = root;
		for (NSString *component in components) {
			target = [target URLByAppendingPathComponent: component];
		}
		NSString *targetPath = target.path;
		NSString *standardTarget = [targetPath stringByStandardizingPath];
		NSString *standardRoot = [root.path stringByStandardizingPath];
#if defined(_WIN32)
		BOOL inside = [standardTarget caseInsensitiveCompare: standardRoot] == NSOrderedSame;
#else
		BOOL inside = [standardTarget isEqualToString: standardRoot];
#endif
		for (NSString *separator in @[ @"\\", @"/" ]) {
			NSString *prefix = [standardRoot stringByAppendingString: separator];
			if (standardTarget.length > prefix.length &&
#if defined(_WIN32)
				[[standardTarget substringToIndex: prefix.length] caseInsensitiveCompare: prefix] == NSOrderedSame) {
#else
				[[standardTarget substringToIndex: prefix.length] isEqualToString: prefix]) {
#endif
				inside = YES;
				break;
			}
		}
		if (!inside) {
			failureReason = [NSString stringWithFormat: @"An archive member escapes the extraction root: %@", pathname];
			break;
		}
		if (!MADArchiveCreateDirectories(root, [targetPath stringByDeletingLastPathComponent],
										 createdDirectories, &failureReason)) {
			break;
		}

		mode_t fileType = archive_entry_filetype(entry);
		NSDictionary *existing = [manager attributesOfItemAtPath: targetPath error: NULL];
		BOOL existingIsLink = existing != nil &&
			[existing[NSFileType] isEqualToString: NSFileTypeSymbolicLink];
		if (S_ISDIR(fileType)) {
			if (existingIsLink) {
				failureReason = [NSString stringWithFormat: @"A symbolic link blocks the archive directory: %@", targetPath];
				break;
			}
			if (existing != nil && ![existing[NSFileType] isEqualToString: NSFileTypeDirectory]) {
				failureReason = [NSString stringWithFormat: @"A file blocks the archive directory: %@", targetPath];
				break;
			}
			if (![manager createDirectoryAtPath: targetPath withIntermediateDirectories: YES
									 attributes: nil error: NULL]) {
				failureReason = [NSString stringWithFormat: @"Cannot create the archive directory: %@", targetPath];
				break;
			}
			[directoryAttributes addObject: @{
				@"path": targetPath,
				@"date": [NSDate dateWithTimeIntervalSince1970: archive_entry_mtime(entry)],
				@"permissions": @(archive_entry_perm(entry) & 0777),
			}];
		} else if (S_ISREG(fileType)) {
			if (archive_entry_hardlink(entry) != NULL) {
				failureReason = [NSString stringWithFormat: @"A hard-link archive member is not supported on Windows: %@", pathname];
				break;
			}
			if (existingIsLink) {
				[manager removeItemAtPath: targetPath error: NULL];
			} else if (existing != nil) {
				if ([existing[NSFileType] isEqualToString: NSFileTypeDirectory]) {
					failureReason = [NSString stringWithFormat: @"A directory blocks the archive file: %@", targetPath];
					break;
				}
				[manager removeItemAtPath: targetPath error: NULL];
			}
			if (![manager createFileAtPath: targetPath contents: nil attributes: nil]) {
				failureReason = [NSString stringWithFormat: @"Cannot create an archive file: %@", targetPath];
				break;
			}
			[createdFiles addObject: targetPath];
			NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath: targetPath];
			if (handle == nil) {
				failureReason = [NSString stringWithFormat: @"Cannot open an archive file for writing: %@", targetPath];
				break;
			}
			BOOL wrote = YES;
			uint8_t buffer[65536];
			la_ssize_t count = 0;
			while ((count = archive_read_data(sourceArchive, buffer, sizeof(buffer))) > 0) {
				@try {
					[handle writeData: [NSData dataWithBytes: buffer length: (NSUInteger)count]];
				} @catch (NSException *exception) {
					wrote = NO;
					failureReason = [NSString stringWithFormat: @"Cannot write %@: %@", targetPath, exception.reason];
					break;
				}
			}
			[handle closeFile];
			if (count < 0) {
				wrote = NO;
				failureReason = [NSString stringWithFormat: @"The archive data for %@ is truncated or corrupt.", targetPath];
			}
			if (!wrote) break;
			[manager setAttributes: @{
				NSFileModificationDate: [NSDate dateWithTimeIntervalSince1970: archive_entry_mtime(entry)],
				NSFilePosixPermissions: @(archive_entry_perm(entry) & 0777),
			} ofItemAtPath: targetPath error: NULL];
		} else if (S_ISLNK(fileType)) {
			const char *linkTarget = archive_entry_symlink(entry);
			NSString *destination = linkTarget ? [NSString stringWithUTF8String: linkTarget] : nil;
			if (destination == nil) {
				failureReason = [NSString stringWithFormat: @"An archive symlink has no destination: %@", pathname];
				break;
			}
			if (existing != nil) {
				[manager removeItemAtPath: targetPath error: NULL];
			}
			if (![manager createSymbolicLinkAtPath: targetPath withDestinationPath: destination error: NULL]) {
				failureReason = [NSString stringWithFormat: @"Cannot create the archive symlink: %@", targetPath];
				break;
			}
			[createdFiles addObject: targetPath];
			[symlinkPaths addObject: [targetPath lowercaseString]];
		} else {
			failureReason = [NSString stringWithFormat: @"The archive member type is not supported on Windows: %@", pathname];
			break;
		}
	}

	if (r != ARCHIVE_EOF && failureReason == nil) {
		failureReason = [NSString stringWithFormat: @"The archive stopped before its end (status %d).", r];
	}
	if (r == ARCHIVE_EOF) {
		for (NSDictionary *attributes in [directoryAttributes reverseObjectEnumerator]) {
			[manager setAttributes: @{
				NSFileModificationDate: attributes[@"date"],
				NSFilePosixPermissions: attributes[@"permissions"],
			} ofItemAtPath: attributes[@"path"] error: NULL];
		}
		result = ARCHIVE_OK;
	} else {
		if (failureReason == nil) {
			failureReason = [NSString stringWithFormat: @"The archive could not be read (status %d).", r];
		}
		os_log_error(OS_LOG_DEFAULT, "Archive extraction failed: %s", failureReason.UTF8String);
		for (NSString *file in [createdFiles reverseObjectEnumerator]) {
			[manager removeItemAtPath: file error: NULL];
		}
		for (NSString *directory in [createdDirectories reverseObjectEnumerator]) {
			[manager removeItemAtPath: directory error: NULL];
		}
		if (!rootExisted) [manager removeItemAtPath: root.path error: NULL];
	}

	archive_read_close(sourceArchive);
	archive_read_free(sourceArchive);
	return result;
}
int mad_extract(const char *source, const char *dest, const char *filename) {
	return MADFoundationExtract(source, dest, filename);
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
		/* The UCRT's struct stat carries st_mtime in whole seconds and has no
		   nanosecond field, so the sub-second part is 0. */
		archive_entry_set_mtime(*e, (*st).st_mtime, 0);
#else
		/* Darwin spells the modified time st_mtimespec; POSIX st_mtim, and has no
		   birth time to hand over. */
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

int mad_archive_write_file(struct archive *archive, const char *filename, const char *relativePath, int reproducible) {
#if defined(_WIN32)
	// The narrow stat/open/read path cannot name a Unicode source directory or a
	// Unicode member.  Foundation reads the member's metadata and bytes, and
	// libarchive only serializes them, so the archive writer never needs a narrow
	// filesystem call.
	NSString *filePath = filename ? [NSString stringWithUTF8String: filename] : nil;
	NSString *entryPath = relativePath ? [NSString stringWithUTF8String: relativePath] : nil;
	if (filePath == nil || entryPath == nil) return -1;
	entryPath = [entryPath stringByReplacingOccurrencesOfString: @"\\" withString: @"/"];
	NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath: filePath error: NULL];
	if (attributes == nil) {
		os_log_error(OS_LOG_DEFAULT, "Failed to get file status for %s.", filename);
		return -1;
	}
	BOOL isDirectory = [attributes[NSFileType] isEqualToString: NSFileTypeDirectory];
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
		NSData *bytes = [NSData dataWithContentsOfFile: filePath];
		if (bytes == nil) {
			os_log_error(OS_LOG_DEFAULT, "Failed to open file %s.", filename);
			return -1;
		}
		if (bytes.length > 0) {
			la_ssize_t written = archive_write_data(archive, bytes.bytes, bytes.length);
			if (written < 0) {
				os_log_error(OS_LOG_DEFAULT, "Error: archive_write_data() returned %ld: %s.",
							 written, archive_error_string(archive) ?: "no error string");
				return (int)written;
			}
		}
	}
	return ARCHIVE_OK;
#else
	int fd = 0, status = 0;
	ssize_t len;

	char buff[BUFF_SIZE];
	
	struct archive_entry *entry = NULL;
	struct stat st;
	
	if ((status = stat(filename, &st)) < 0) {
		os_log_error(OS_LOG_DEFAULT, "Failed to get file status for %s.", filename);
	} else {
		entry = archive_entry_new2(archive);
		archive_entry_copy_stat(entry, &st);
		archive_entry_set_pathname(entry, relativePath);
		mad_archive_entry_set_attributes(&entry, &st, reproducible);
		if ((status = archive_write_header(archive, entry)) != ARCHIVE_OK) {
			os_log_error(OS_LOG_DEFAULT, "Error: archive_write_header() returned %d: %s.",
						 status, archive_error_string(archive) ?: "no error string");
			// The member never entered the archive; writing its data now fails for
			// every buffer and fills the log for nothing.
			archive_entry_free(entry);
			return status;
		}

		if ((fd = open(filename, O_RDONLY)) == -1) {
			os_log_error(OS_LOG_DEFAULT, "Failed to open file %s.\n", filename);
		} else {
			la_ssize_t w_size = 0;
			while ((len = read(fd, buff, BUFF_SIZE)) > 0) {
				w_size = archive_write_data(archive, buff, (size_t)len);
				if (w_size < 0) {
					// The library's own words, not just the code: -30 (ARCHIVE_FATAL)
					// arrives from the filter, and which filter said what is the whole
					// diagnosis.
					os_log_error(OS_LOG_DEFAULT, "Error: archive_write_data() returned %ld: %s.",
								 w_size, archive_error_string(archive) ?: "no error string");
					status = (int)w_size;
					break;
				}
			}

			if (close(fd) == -1) {
				os_log_error(OS_LOG_DEFAULT, "Error (%d): %s.", errno, strerror(errno));
				if (status == ARCHIVE_OK) status = -1;
			}
		}
	}
	
	
	if (entry) {
		archive_entry_free(entry);
	}
	return status;
#endif
}
