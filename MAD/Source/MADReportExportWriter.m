//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADReportExportWriter.m
//  MAD
//
//  See MADReportExportWriter.h.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADReportExportWriter.h"
#import "MADReportExporting.h"
#import "MADPublication.h"

#import <Foundation/NSData.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSFileHandle.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSString.h>
#import <Foundation/NSURL.h>
#import <Foundation/NSUUID.h>
#import <Foundation/NSPathUtilities.h>

#import <MADFoundation/madlog.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/MADFileSystemPath.h>

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(_WIN32)
#include <fcntl.h>
#include <io.h>
#include <sys/stat.h>
#include <windows.h>
#else
#include <fcntl.h>
#include <unistd.h>
#endif

static NSError *MADReportExportWriterError(NSInteger code, NSString *description) {
	return [NSError errorWithDomain: @"MADReportExport"
							   code: code
						   userInfo: @{ NSLocalizedDescriptionKey: description ?: @"The export could not be written." }];
}

#pragma mark - Cooperative export cancellation

static NSString * const MADReportExportCancellationStackKey = @"MADReportExportCancellationStack";

@implementation MADReportExportCancellation {
	NSLock *_lock;
	BOOL _cancelled;
}

- (instancetype)init {
	if (self = [super init]) {
		_lock = [[NSLock alloc] init];
	}
	return self;
}

- (void)cancel {
	[_lock lock];
	_cancelled = YES;
	[_lock unlock];
}

- (BOOL)isCancelled {
	[_lock lock];
	BOOL cancelled = _cancelled;
	[_lock unlock];
	return cancelled;
}

- (NSError *)cancelledError {
	return MADReportExportWriterError(MADReportExportErrorCancelled,
		NSLocalizedString(@"The export was cancelled.", @"Error when a cooperative cancellation interrupts an export."));
}

+ (NSMutableArray *)currentThreadStack:(BOOL)create {
	NSMutableDictionary *dictionary = [[NSThread currentThread] threadDictionary];
	NSMutableArray *stack = dictionary[MADReportExportCancellationStackKey];
	if (stack == nil && create) {
		stack = [NSMutableArray array];
		dictionary[MADReportExportCancellationStackKey] = stack;
	}
	return stack;
}

+ (void)pushCurrentCancellation:(nullable MADReportExportCancellation *)cancellation {
	if (cancellation == nil) return;
	[[self currentThreadStack:YES] addObject: cancellation];
}

+ (void)popCurrentCancellation {
	[[self currentThreadStack:NO] removeLastObject];
}

+ (nullable MADReportExportCancellation *)currentCancellation {
	return [[self currentThreadStack:NO] lastObject];
}

+ (BOOL)isCurrentCancelled {
	MADReportExportCancellation *cancellation = [self currentCancellation];
	return cancellation != nil && cancellation.isCancelled;
}

+ (nullable NSError *)currentCancellationError {
	MADReportExportCancellation *cancellation = [self currentCancellation];
	if (cancellation == nil || !cancellation.isCancelled) return nil;
	return [cancellation cancelledError];
}

@end

static NSString *MADReportExportWriterErrnoText(int code) {
	const char *text = strerror(code);
	return text != NULL ? [NSString stringWithUTF8String: text] : [NSString stringWithFormat: @"write failed with error %d", code];
}

#if defined(_WIN32)
static wchar_t *MADReportExportWriterCopyWidePath(NSString *path) {
	return MADWinLongPathCopy(path);
}

static FILE *MADReportExportWriterOpenPath(NSString *path) {
	wchar_t *wide = MADReportExportWriterCopyWidePath(path);
	if (wide == NULL) return NULL;
	int fd = _wopen(wide, _O_WRONLY | _O_CREAT | _O_EXCL | _O_BINARY, _S_IREAD | _S_IWRITE);
	int openError = fd < 0 ? errno : 0;
	free(wide);
	if (fd < 0) { errno = openError; return NULL; }
	FILE *file = _fdopen(fd, "wb");
	if (file == NULL) _close(fd);
	return file;
}

static BOOL MADReportExportWriterReplacePath(NSString *stagingPath, NSString *destinationPath, NSError **error) {
	wchar_t *staged = MADReportExportWriterCopyWidePath(stagingPath);
	wchar_t *destination = MADReportExportWriterCopyWidePath(destinationPath);
	BOOL replaced = staged != NULL && destination != NULL &&
		MoveFileExW(staged, destination, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
	DWORD code = replaced ? 0 : GetLastError();
	free(staged);
	free(destination);
	if (!replaced) {
		if (error) {
			*error = MADReportExportWriterError(5, [NSString stringWithFormat:
				@"The export could not replace '%@' (Windows error %lu).", destinationPath, (unsigned long)code]);
		}
		return NO;
	}
	return YES;
}
#else
static FILE *MADReportExportWriterOpenPath(NSString *path) {
	const char *filesystemPath = path.fileSystemRepresentation;
	if (filesystemPath == NULL) return NULL;
	int fd = open(filesystemPath, O_WRONLY | O_CREAT | O_EXCL, 0666);
	if (fd < 0) return NULL;
	FILE *file = fdopen(fd, "wb");
	if (file == NULL) close(fd);
	return file;
}

static BOOL MADReportExportWriterReplacePath(NSString *stagingPath, NSString *destinationPath, NSError **error) {
	if (rename(stagingPath.fileSystemRepresentation, destinationPath.fileSystemRepresentation) == 0) {
		return YES;
	}
	int code = errno;
	if (error) {
		*error = MADReportExportWriterError(5, [NSString stringWithFormat:
			@"The export could not replace '%@': %@.", destinationPath, MADReportExportWriterErrnoText(code)]);
	}
	return NO;
}
#endif

static FILE *MADReportExportWriterCreateStagingFile(NSString *destinationPath, NSString **outStagingPath) {
	if (outStagingPath != NULL) *outStagingPath = nil;
	NSString *parent = destinationPath.stringByDeletingLastPathComponent;
	if (parent.length == 0) parent = @".";
	MADPublicationCleanupStaleExportStagingFiles([NSURL fileURLWithPath: parent isDirectory: YES]);
	for (int attempt = 0; attempt < 32; attempt++) {
		NSString *candidate = [parent stringByAppendingPathComponent: MADPublicationNewExportStagingFileName()];
		FILE *file = MADReportExportWriterOpenPath(candidate);
		if (file != NULL) {
			if (outStagingPath != NULL) *outStagingPath = candidate;
			return file;
		}
		if (errno != EEXIST) return NULL;
	}
	return NULL;
}

static FILE *MADReportExportWriterOpenStdoutSpool(NSString **outPath) {
	NSString *path = [MADURLFactory newURLForTemporaryFileWithPurpose:@"export-stdout"
															identifier:NSUUID.UUID.UUIDString.lowercaseString
														 pathExtension:@"spool"].path;
	if (path.length == 0) return NULL;
	FILE *file = NULL;
#if defined(_WIN32)
	wchar_t *wide = MADReportExportWriterCopyWidePath(path);
	if (wide != NULL) {
		int fd = _wopen(wide, _O_CREAT | _O_EXCL | _O_RDWR | _O_BINARY | _O_TEMPORARY,
						_S_IREAD | _S_IWRITE);
		if (fd >= 0) {
			file = _fdopen(fd, "w+b");
			if (file == NULL) _close(fd);
		}
		free(wide);
	}
#else
	const char *filesystemPath = path.fileSystemRepresentation;
	if (filesystemPath == NULL) return NULL;
	int fd = open(filesystemPath, O_RDWR | O_CREAT | O_EXCL, 0600);
	if (fd < 0) return NULL;
	unlink(filesystemPath);
	file = fdopen(fd, "w+b");
	if (file == NULL) close(fd);
#endif
	if (file == NULL) return NULL;
	if (outPath != NULL) *outPath = path;
	return file;
}

@implementation MADReportExportWriter {
	FILE *_file;
	BOOL _ownsFile;
	BOOL _finished;
	BOOL _failed;
	NSString *_stagingPath;
	NSString *_destinationPath;
	NSError *_error;
	MADFileSystemFileIdentity _stagingIdentity;
	BOOL _hasStagingIdentity;
}

static BOOL MADReportExportWriterCaptureIdentity(FILE *file, MADFileSystemFileIdentity *identity) {
	if (file == NULL || identity == NULL) return NO;
#if defined(_WIN32)
	int descriptor = _fileno(file);
#else
	int descriptor = fileno(file);
#endif
	return MADFileSystemCaptureFileIdentityForDescriptor(descriptor, identity);
}

+ (BOOL)writeString:(NSString *)string toURL:(NSURL *)url error:(NSError * _Nullable __autoreleasing *)error {
	NSData *data = [string dataUsingEncoding: NSUTF8StringEncoding];
	if (data == nil) {
		if (error) *error = MADReportExportWriterError(1, NSLocalizedString(@"The export could not be encoded as UTF-8.", @"Error when the exported text cannot be encoded."));
		return NO;
	}
	return [self writeData: data toURL: url error: error];
}

+ (BOOL)writeData:(NSData *)data toURL:(NSURL *)url error:(NSError * _Nullable __autoreleasing *)error {
	MADReportExportWriter *writer = [self streamingWriterToURL: url error: error];
	if (writer == nil) return NO;
	if (![writer writeData: data error: error]) {
		[writer cancel];
		return NO;
	}
	if (![writer finishWithError: error]) {
		[writer cancel];
		return NO;
	}
	return YES;
}

+ (nullable instancetype)streamingWriterToURL:(nullable NSURL *)url
										error:(NSError * _Nullable __autoreleasing *)error {
	MADReportExportWriter *writer = [[MADReportExportWriter alloc] init];
	if (url == nil) {
		NSString *spoolPath = nil;
		FILE *spool = MADReportExportWriterOpenStdoutSpool(&spoolPath);
		if (spool == NULL) {
			if (error) *error = MADReportExportWriterError(5, @"The export output could not be staged for writing.");
			return nil;
		}
		writer->_file = spool;
		writer->_ownsFile = YES;
		writer->_stagingPath = [spoolPath copy];
		writer->_destinationPath = nil;
		writer->_hasStagingIdentity = MADReportExportWriterCaptureIdentity(spool, &writer->_stagingIdentity);
		return writer;
	}
	NSString *destinationPath = url.path;
	if (destinationPath.length == 0) {
		if (error) *error = MADReportExportWriterError(5, @"The export destination has no path.");
		return nil;
	}
	NSString *stagingPath = nil;
	errno = 0;
	FILE *file = MADReportExportWriterCreateStagingFile(destinationPath, &stagingPath);
	if (file == NULL) {
		int code = errno;
#if defined(_WIN32)
		NSError *openError = MADReportExportWriterError(5, [NSString stringWithFormat:
			@"The export destination '%@' could not be written (Windows error %lu).", destinationPath, (unsigned long)GetLastError()]);
#else
		NSError *openError = MADReportExportWriterError(5, [NSString stringWithFormat:
			@"The export destination '%@' could not be written: %@.", destinationPath, MADReportExportWriterErrnoText(code)]);
#endif
		if (error) *error = openError;
		return nil;
	}
	writer->_file = file;
	writer->_ownsFile = YES;
	writer->_stagingPath = [stagingPath copy];
	writer->_destinationPath = [destinationPath copy];
	writer->_hasStagingIdentity = MADReportExportWriterCaptureIdentity(file, &writer->_stagingIdentity);
	return writer;
}

- (void)dealloc {
	if (!_finished && _ownsFile) {
		if (_file != NULL) fclose(_file);
		[self removeStagingFile];
	}
}

- (BOOL)writeData:(NSData *)data error:(NSError * _Nullable __autoreleasing *)error {
	if (_failed) {
		if (error) *error = _error;
		return NO;
	}
	if ([MADReportExportCancellation isCurrentCancelled]) {
		NSError *cancelled = [MADReportExportCancellation currentCancellationError];
		_failed = YES;
		_error = cancelled;
		if (error) *error = cancelled;
		return NO;
	}
	if (_finished || _file == NULL) {
		if (error) *error = MADReportExportWriterError(5, @"The export stream is closed.");
		return NO;
	}
	if (data.length == 0) return YES;
	const uint8_t *bytes = data.bytes;
	NSUInteger remaining = data.length;
	while (remaining > 0) {
		errno = 0;
		size_t written = fwrite(bytes, 1, (size_t)remaining, _file);
		if (written == 0) {
			int code = errno;
#if defined(_WIN32)
			NSError *writeError = MADReportExportWriterError(5, [NSString stringWithFormat:
				@"The export could not be written (Windows error %lu).", (unsigned long)GetLastError()]);
#else
			NSError *writeError = MADReportExportWriterError(5, [NSString stringWithFormat:
				@"The export could not be written: %@.", MADReportExportWriterErrnoText(code)]);
#endif
			_failed = YES;
			_error = writeError;
			os_log_error(OS_LOG_DEFAULT, "Error: %s", writeError.localizedDescription.UTF8String);
			if (error) *error = writeError;
			return NO;
		}
		bytes += written;
		remaining -= (NSUInteger)written;
	}
	return YES;
}

- (BOOL)writeString:(NSString *)string error:(NSError * _Nullable __autoreleasing *)error {
	NSData *data = [string dataUsingEncoding: NSUTF8StringEncoding];
	if (data == nil) {
		NSError *encodingError = MADReportExportWriterError(1, NSLocalizedString(@"The export could not be encoded as UTF-8.", @"Error when the exported text cannot be encoded."));
		_failed = YES;
		_error = encodingError;
		if (error) *error = encodingError;
		return NO;
	}
	return [self writeData: data error: error];
}

- (void)removeStagingFile {
	NSString *stagingPath = _stagingPath;
	_stagingPath = nil;
	if (stagingPath.length > 0 && _hasStagingIdentity) {
		// Remove only the single staging file this writer created.  A pathname
		// replaced by another object is preserved and reported to the caller's
		// failure path, never recursively deleted.
		(void)MADFileSystemRemoveSingleFileIfIdentityMatches(stagingPath, _stagingIdentity, NULL);
	}
	_hasStagingIdentity = NO;
}

- (BOOL)finishWithError:(NSError * _Nullable __autoreleasing *)error {
	if (_finished) {
		if (error) *error = _error;
		return _failed ? NO : YES;
	}
	if (!_failed && [MADReportExportCancellation isCurrentCancelled]) {
		_failed = YES;
		_error = [MADReportExportCancellation currentCancellationError];
	}
	_finished = YES;
	if (_failed) {
		if (_ownsFile && _file != NULL) {
			fclose(_file);
			_file = NULL;
		}
		[self removeStagingFile];
		if (error) *error = _error;
		return NO;
	}
	FILE *file = _file;
	_file = NULL;
	BOOL stdoutDestination = (_destinationPath == nil);
	if (file != NULL) {
		int code = 0;
		BOOL closedOK = YES;
		if (fflush(file) != 0) {
			closedOK = NO;
			code = errno;
		}
		if (stdoutDestination) {
#if defined(_WIN32)
			int spoolFD = file != NULL ? _fileno(file) : -1;
			if (closedOK && spoolFD >= 0) {
				if (_lseek(spoolFD, 0, SEEK_SET) < 0) {
					closedOK = NO;
					code = errno;
				}
			}
#else
			int spoolFD = file != NULL ? fileno(file) : -1;
			if (closedOK && spoolFD >= 0) {
				if (lseek(spoolFD, 0, SEEK_SET) < 0) {
					closedOK = NO;
					code = errno;
				}
			}
#endif
			if (closedOK) {
				// Flush any caller-buffered stdout, then copy the staged bytes
				// through descriptors directly so captured/redirected stdout
				// sees the same bytes on every CRT and update-stream mode.
				fflush(stdout);
#if defined(_WIN32)
				int stdoutFD = _fileno(stdout);
				_setmode(stdoutFD, _O_BINARY);
#else
				int stdoutFD = fileno(stdout);
#endif
				unsigned char buffer[65536];
				for (;;) {
					errno = 0;
#if defined(_WIN32)
					int readCount = _read(spoolFD, buffer, (unsigned int)sizeof(buffer));
					if (readCount < 0) {
						if (errno == EINTR) continue;
						closedOK = NO;
						code = errno;
						break;
					}
					if (readCount == 0) break;
#else
					ssize_t readCount = read(spoolFD, buffer, sizeof(buffer));
					if (readCount < 0) {
						if (errno == EINTR) continue;
						closedOK = NO;
						code = errno;
						break;
					}
					if (readCount == 0) break;
#endif
					size_t offset = 0;
					while (offset < (size_t)readCount) {
						size_t chunk = (size_t)readCount - offset;
#if defined(_WIN32)
						int written = _write(stdoutFD, buffer + offset, (unsigned int)chunk);
#else
						ssize_t written = write(stdoutFD, buffer + offset, chunk);
#endif
						if (written < 0) {
							if (errno == EINTR) continue;
							closedOK = NO;
							code = errno;
							break;
						}
						if (written == 0) {
							closedOK = NO;
							code = EIO;
							break;
						}
						offset += (size_t)written;
					}
					if (!closedOK) break;
				}
			}
			if (file != NULL && fclose(file) != 0 && closedOK) {
				closedOK = NO;
				code = errno;
			}
		} else if (_ownsFile) {
			if (fclose(file) != 0 && closedOK) {
				closedOK = NO;
				code = errno;
			}
		} else if (!closedOK) {
			clearerr(file);
		}
		if (!closedOK) {
			[self removeStagingFile];
			NSError *writeError = MADReportExportWriterError(5, [NSString stringWithFormat:
				@"The export could not be written: %@.", MADReportExportWriterErrnoText(code)]);
			_failed = YES;
			_error = writeError;
			os_log_error(OS_LOG_DEFAULT, "Error: %s", writeError.localizedDescription.UTF8String);
			if (error) *error = writeError;
			return NO;
		}
	}
	if (stdoutDestination) {
		[self removeStagingFile];
		return YES;
	}
	if (!_ownsFile) return YES;
	NSError *replaceError = nil;
	if (!MADReportExportWriterReplacePath(_stagingPath, _destinationPath, &replaceError)) {
		[self removeStagingFile];
		_failed = YES;
		_error = replaceError;
		os_log_error(OS_LOG_DEFAULT, "Error: %s", replaceError.localizedDescription.UTF8String);
		if (error) *error = replaceError;
		return NO;
	}
	_stagingPath = nil;
	_destinationPath = nil;
	return YES;
}

- (void)cancel {
	if (_finished) return;
	_finished = YES;
	_failed = YES;
	FILE *file = _file;
	_file = NULL;
	if (file != NULL && _ownsFile) fclose(file);
	[self removeStagingFile];
}

@end
