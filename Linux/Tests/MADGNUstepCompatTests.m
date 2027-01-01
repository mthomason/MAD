//
//  MADGNUstepCompatTests.m
//  Linux/Tests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Direct coverage for the retained GNUstep compatibility shims in
//  GNUstepCompat/: the NSData options/error reader error contract (F-01), the
//  NSUndoManager block-handler shim's proxy ownership, target-based removal
//  and target lifetime (F-02), the ubiquity failure contract (F-06), and the
//  UTF-8 path representation plus a non-ASCII filesystem round trip (F-12).
//

#import "MADTestSupport.h"
#import <Foundation/Foundation.h>
#include <fcntl.h>
#include <string.h>
#include <sys/stat.h>
#if defined(_WIN32)
#include <io.h>
#include <windows.h>
#include "MADCompatPath.h"
#else
#include <unistd.h>
#endif

static NSInteger gCompatLifetimeTargetDeallocs = 0;
static NSInteger gCompatUndoSentinelDeallocs = 0;

@interface MADCompatUndoTarget : NSObject {
@public
	NSInteger invocations;
}
@end

@implementation MADCompatUndoTarget
- (void)bump {
	invocations++;
}
@end

@interface MADCompatLifetimeTarget : NSObject
@end

@implementation MADCompatLifetimeTarget
- (void)dealloc {
	gCompatLifetimeTargetDeallocs++;
	[super dealloc];
}
@end

@interface MADCompatUndoSentinel : NSObject
@end

@implementation MADCompatUndoSentinel
- (void)dealloc {
	gCompatUndoSentinelDeallocs++;
	[super dealloc];
}
@end

#pragma mark - F-01: NSData options/error reader

static void testDataReadingReportsMissingFile(void) {
	NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-compat-missing-%@.bin", NSUUID.UUID.UUIDString]];
	NSURL *url = [NSURL fileURLWithPath:path];
	NSError *error = nil;
	NSData *data = [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:&error];
	MAD_PASS(data == nil, "a missing file returns no data");
	MAD_PASS(error != nil, "a missing file reports an error");
	MAD_PASS([error.domain isEqualToString:NSCocoaErrorDomain], "the error uses NSCocoaErrorDomain");
	MAD_PASS(error.code == NSFileReadNoSuchFileError, "the error is no-such-file");

	MAD_PASS([NSData dataWithContentsOfURL:url options:0 error:NULL] == nil,
			 "error:NULL still answers nil without crashing");
	NSError *initError = nil;
	MAD_PASS([[NSData alloc] initWithContentsOfURL:url options:0 error:&initError] == nil,
			 "initWithContentsOfURL:options:error: answers nil");
	MAD_PASS(initError != nil && initError.code == NSFileReadNoSuchFileError,
			 "the init form reports no-such-file");
}

static void testDataReadingReportsNonRegularPath(void) {
	NSURL *directory = [NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES];
	NSError *error = nil;
	NSData *data = [NSData dataWithContentsOfURL:directory options:0 error:&error];
	MAD_PASS(data == nil, "a directory returns no data");
	MAD_PASS(error != nil, "a directory reports an error");
	MAD_PASS([error.domain isEqualToString:NSCocoaErrorDomain], "the directory error uses Cocoa");
}

static void testDataReadingSucceeds(void) {
	NSData *payload = [@"compat-payload" dataUsingEncoding:NSUTF8StringEncoding];
	NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-compat-ok-%@.bin", NSUUID.UUID.UUIDString]];
	NSURL *url = [NSURL fileURLWithPath:path];
	NSError *error = nil;
	MAD_PASS([payload writeToURL:url options:NSDataWritingAtomic error:&error], "fixture written");
	error = nil;
	NSData *data = [NSData dataWithContentsOfURL:url options:0 error:&error];
	MAD_PASS(data != nil, "the file reads");
	MAD_PASS(error == nil, "success leaves no error");
	MAD_PASS([data isEqualToData:payload], "the bytes match");
	MAD_PASS([[NSFileManager defaultManager] removeItemAtURL:url error:NULL], "fixture removed");
}

#pragma mark - F-02: undo handler proxy ownership

static void testUndoHandlerAcrossAutoreleasePool(void) {
	NSUndoManager *manager = [[NSUndoManager alloc] init];
	manager.groupsByEvent = NO;
	MADCompatUndoTarget *target = [[MADCompatUndoTarget alloc] init];
	NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
	[manager beginUndoGrouping];
	[manager registerUndoWithTarget:target handler:^(id undoneTarget) {
		[(MADCompatUndoTarget *)undoneTarget bump];
	}];
	[manager endUndoGrouping];
	[pool drain];
	MAD_PASS(manager.canUndo, "the action survives the autorelease pool");
	[manager undo];
	MAD_PASS(target->invocations == 1, "undo invokes the handler once after the pool drained");
	[manager removeAllActions];
	[target release];
	[manager release];
}

static void testUndoHandlerGroupingRedoAndMultipleTargets(void) {
	NSUndoManager *manager = [[NSUndoManager alloc] init];
	manager.groupsByEvent = NO;
	MADCompatUndoTarget *first = [[MADCompatUndoTarget alloc] init];
	MADCompatUndoTarget *second = [[MADCompatUndoTarget alloc] init];
	[manager beginUndoGrouping];
	[manager registerUndoWithTarget:first handler:^(id target) {
		[(MADCompatUndoTarget *)target bump];
		// NSUndoManager records redo operations registered while undoing.
		[manager registerUndoWithTarget:target handler:^(id redoneTarget) {
			[(MADCompatUndoTarget *)redoneTarget bump];
		}];
	}];
	[manager registerUndoWithTarget:second handler:^(id target) {
		[(MADCompatUndoTarget *)target bump];
		[manager registerUndoWithTarget:target handler:^(id redoneTarget) {
			[(MADCompatUndoTarget *)redoneTarget bump];
		}];
	}];
	[manager endUndoGrouping];
	MAD_PASS(manager.canUndo, "the group can be undone");
	[manager undo];
	MAD_PASS(first->invocations == 1 && second->invocations == 1, "undo invokes both handlers");
	MAD_PASS(manager.canRedo, "the group can be redone");
	[manager redo];
	MAD_PASS(first->invocations == 2 && second->invocations == 2, "redo invokes both handlers again");

	[manager removeAllActions];
	first->invocations = 0;
	second->invocations = 0;
	[manager beginUndoGrouping];
	[manager registerUndoWithTarget:first handler:^(id target) {
		[(MADCompatUndoTarget *)target bump];
	}];
	[manager registerUndoWithTarget:second handler:^(id target) {
		[(MADCompatUndoTarget *)target bump];
	}];
	[manager endUndoGrouping];
	[manager removeAllActionsWithTarget:first];
	MAD_PASS(manager.canUndo, "the other target's action remains");
	[manager undo];
	MAD_PASS(first->invocations == 0, "the removed target is not invoked");
	MAD_PASS(second->invocations == 1, "the remaining target is invoked");
	[manager removeAllActions];
	MAD_PASS(!manager.canUndo && !manager.canRedo, "removing every action clears both stacks");
	[first release];
	[second release];
	[manager release];
}

static void testUndoHandlerDoesNotExtendTargetLifetime(void) {
	gCompatLifetimeTargetDeallocs = 0;
	NSUndoManager *manager = [[NSUndoManager alloc] init];
	manager.groupsByEvent = NO;
	MADCompatLifetimeTarget *target = [[MADCompatLifetimeTarget alloc] init];
	[manager beginUndoGrouping];
	[manager registerUndoWithTarget:target handler:^(id undoneTarget) {
		(void)undoneTarget;
	}];
	[manager endUndoGrouping];
	[target release];
	MAD_PASS(gCompatLifetimeTargetDeallocs == 1,
			 "the undo registration does not retain the target");
	[manager removeAllActions];
	[manager release];
}

static void testUndoHandlerBlockAndProxyReleased(void) {
	gCompatUndoSentinelDeallocs = 0;
	NSUndoManager *manager = [[NSUndoManager alloc] init];
	manager.groupsByEvent = NO;
	MADCompatUndoTarget *target = [[MADCompatUndoTarget alloc] init];
	MADCompatUndoSentinel *sentinel = [[MADCompatUndoSentinel alloc] init];
	NSAutoreleasePool *pool = [[NSAutoreleasePool alloc] init];
	[manager beginUndoGrouping];
	[manager registerUndoWithTarget:target handler:^(id undoneTarget) {
		(void)undoneTarget;
		(void)sentinel;
	}];
	[manager endUndoGrouping];
	[sentinel release];
	[pool drain];
	MAD_PASS(gCompatUndoSentinelDeallocs == 0, "the undo action retains its block capture");
	[manager removeAllActions];
	MAD_PASS(gCompatUndoSentinelDeallocs == 1, "removing the action releases the proxy and block");
	[target release];
	[manager release];
}

#pragma mark - F-06: ubiquity failure contract

static void testUbiquityReportsUnsupported(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *source = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"mad-compat-ubi-src"]];
	NSURL *destination = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"mad-compat-ubi-dst"]];
	MAD_PASS(![manager isUbiquitousItemAtURL:source], "no item is ubiquitous off Apple");
	MAD_PASS([manager ubiquityIdentityToken] == nil, "no identity token off Apple");
	MAD_PASS([manager URLForUbiquityContainerIdentifier:@"iCloud.com.example"] == nil,
			 "no ubiquity container off Apple");
	NSError *error = nil;
	BOOL moved = [manager setUbiquitous:YES itemAtURL:source destinationURL:destination error:&error];
	MAD_PASS(!moved, "setUbiquitous does not move the item");
	MAD_PASS(error != nil, "setUbiquitous reports why it failed");
	MAD_PASS([error.domain isEqualToString:NSCocoaErrorDomain], "the unsupported error uses Cocoa");
	MAD_PASS(error.code == NSFeatureUnsupportedError, "the error is feature-unsupported");
	MAD_PASS(![manager setUbiquitous:YES itemAtURL:source destinationURL:destination error:NULL],
			 "error:NULL still answers NO");
}

#pragma mark - F-12: UTF-8 path contract and non-ASCII round trip

static void testFileSystemRepresentationIsUTF8(void) {
	NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"兼容-é-😀.mad"];
	NSURL *url = [NSURL fileURLWithPath:path];
	const char *fs = url.fileSystemRepresentation;
	MAD_PASS(fs != NULL, "the filesystem representation exists");
	if (fs == NULL) return;
	const char *utf8 = path.UTF8String;
	MAD_PASS(utf8 != NULL && strcmp(fs, utf8) == 0, "the URL representation is the path's UTF-8 bytes");
}

static void testNonASCIIFileRoundTrip(void) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-compat-路径-%@", NSUUID.UUID.UUIDString]];
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSError *error = nil;
	MAD_PASS([fileManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:&error],
			 "the non-ASCII directory is created");
	NSString *fileName = @"éxample-数据.txt";
	NSString *firstPath = [directory stringByAppendingPathComponent:fileName];
	NSString *secondPath = [directory stringByAppendingPathComponent:@"renamed-数据.txt"];
	NSURL *firstURL = [NSURL fileURLWithPath:firstPath];
	NSURL *secondURL = [NSURL fileURLWithPath:secondPath];
	NSData *payload = [@"compat round trip" dataUsingEncoding:NSUTF8StringEncoding];
	BOOL written = NO;
	BOOL named = NO;
	BOOL renamed = NO;
#if defined(_WIN32)
	wchar_t *wideFirst = MADCompatPathCopyWideUTF8(firstURL.fileSystemRepresentation);
	wchar_t *wideSecond = MADCompatPathCopyWideUTF8(secondURL.fileSystemRepresentation);
	MAD_PASS(wideFirst != NULL && wideSecond != NULL, "the wide paths are converted from UTF-8");
	if (wideFirst != NULL && wideSecond != NULL) {
		int fd = _wopen(wideFirst, _O_CREAT | _O_WRONLY | _O_TRUNC | _O_BINARY, _S_IREAD | _S_IWRITE);
		if (fd >= 0) {
			int count = _write(fd, payload.bytes, (unsigned int)payload.length);
			_close(fd);
			written = count == (int)payload.length;
		}
		struct _stat64 information;
		named = written && _wstat64(wideFirst, &information) == 0 &&
			information.st_size == (off_t)payload.length;
		renamed = named && _wrename(wideFirst, wideSecond) == 0;
		if (!renamed && written) _wunlink(wideFirst);
		if (renamed) _wunlink(wideSecond);
	}
	free(wideFirst);
	free(wideSecond);
#else
	const char *firstFS = firstURL.fileSystemRepresentation;
	const char *secondFS = secondURL.fileSystemRepresentation;
	int fd = open(firstFS, O_CREAT | O_WRONLY | O_TRUNC, 0600);
	if (fd >= 0) {
		ssize_t count = write(fd, payload.bytes, payload.length);
		close(fd);
		written = count == (ssize_t)payload.length;
	}
	struct stat information;
	named = written && stat(firstFS, &information) == 0 && information.st_size == (off_t)payload.length;
	renamed = named && rename(firstFS, secondFS) == 0;
	if (!renamed && written) unlink(firstFS);
	if (renamed) unlink(secondFS);
#endif
	MAD_PASS(written, "the non-ASCII payload is written through the filesystem path");
	MAD_PASS(named, "the non-ASCII file is found by the same path");
	MAD_PASS(renamed, "the non-ASCII file is renamed to another non-ASCII name");
	MAD_PASS([fileManager removeItemAtPath:directory error:NULL], "the non-ASCII directory is removed");
}

MAD_TEST_MAIN("MADGNUstepCompatTests",
	MAD_TEST(testDataReadingReportsMissingFile),
	MAD_TEST(testDataReadingReportsNonRegularPath),
	MAD_TEST(testDataReadingSucceeds),
	MAD_TEST(testUndoHandlerAcrossAutoreleasePool),
	MAD_TEST(testUndoHandlerGroupingRedoAndMultipleTargets),
	MAD_TEST(testUndoHandlerDoesNotExtendTargetLifetime),
	MAD_TEST(testUndoHandlerBlockAndProxyReleased),
	MAD_TEST(testUbiquityReportsUnsupported),
	MAD_TEST(testFileSystemRepresentationIsUTF8),
	MAD_TEST(testNonASCIIFileRoundTrip));
