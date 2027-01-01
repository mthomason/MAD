//
//  MADTemporaryWorkspaceTests.m
//  Linux/Tests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Coverage for the owner-private temporary workspace: private creation,
//  unique identity, contents reset, exact-object relinquish, path replacement
//  refusal and test-root isolation.
//

#import "MADTestSupport.h"
#import <MADFoundation/MADTemporaryWorkspace.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/MADPrivateStorage.h>
#include <errno.h>
#include <stdlib.h>
#include <sys/stat.h>
#if defined(_WIN32)
#include <io.h>
#else
#include <unistd.h>
#endif

static NSString *captureEnv(NSString *name) {
	const char *value = getenv(name.UTF8String);
	return value ? [NSString stringWithUTF8String:value] : nil;
}

static void setEnv(NSString *name, NSString *value) {
#if defined(_WIN32)
	_putenv_s(name.UTF8String, value ? value.UTF8String : "");
#else
	if (value) setenv(name.UTF8String, value.UTF8String, 1);
	else unsetenv(name.UTF8String);
#endif
}

static NSURL *makeTempRoot(void) {
	NSURL *root = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-ws-test-%@", NSUUID.UUID.UUIDString]] isDirectory:YES];
	[[NSFileManager defaultManager] createDirectoryAtPath:root.path withIntermediateDirectories:YES attributes:nil error:NULL];
	return root;
}

static void testCreatePrivateAndRelinquish(void) {
	NSURL *root = makeTempRoot();
	NSString *oldTmpdir = captureEnv(@"TMPDIR");
	NSString *oldTmp = captureEnv(@"TMP");
	NSString *oldTemp = captureEnv(@"TEMP");
	setEnv(@"TMPDIR", root.path);
	setEnv(@"TMP", root.path);
	setEnv(@"TEMP", root.path);
	NSError *error = nil;
	MADTemporaryWorkspace *workspace = [MADTemporaryWorkspace workspaceWithPurpose:@"Test Purpose" error:&error];
	MAD_PASS(workspace != nil, "a workspace is created: %s", [[error description] UTF8String]);
#if defined(_WIN32)
	NSString *workspaceCompare = [workspace.URL.path stringByReplacingOccurrencesOfString:@"\\" withString:@"/"].lowercaseString;
	NSString *rootCompare = [root.path stringByReplacingOccurrencesOfString:@"\\" withString:@"/"].lowercaseString;
	MAD_PASS([workspaceCompare hasPrefix:rootCompare],
			 "the workspace lives under the injected temporary root (%s vs %s)",
			 workspace.URL.path.UTF8String, root.path.UTF8String);
#else
	MAD_PASS([workspace.URL.path hasPrefix:root.path], "the workspace lives under the injected temporary root");
#endif
	MAD_PASS([workspace.URL.lastPathComponent hasPrefix:@"mad-test-purpose-"], "the name carries the sanitized purpose");
	MAD_PASS_EQUAL(workspace.purpose, @"test-purpose", "the sanitized purpose is reported");
	MAD_PASS(workspace.isOwnedAndPresent, "the workspace is owned and present");
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath:workspace.URL.path], "the directory exists");
	MAD_PASS([MADPrivateStorage managedDirectoryIsPrivateAtURL:workspace.URL], "the workspace directory is owner-private");
#if !defined(_WIN32)
	struct stat information;
	MAD_PASS(lstat(workspace.URL.path.fileSystemRepresentation, &information) == 0 &&
			 S_ISDIR(information.st_mode) && (information.st_mode & 0777) == 0700,
			 "POSIX mode is 0700 from creation");
#endif
	NSURL *child = [workspace.URL URLByAppendingPathComponent:@"work.txt"];
	MAD_PASS([[@"data" dataUsingEncoding:NSUTF8StringEncoding] writeToURL:child options:NSDataWritingAtomic error:NULL],
			 "a child file is written");
	NSError *relinquishError = nil;
	MAD_PASS([workspace relinquishWithError:&relinquishError], "relinquish succeeds: %s",
			 [[relinquishError description] UTF8String]);
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:workspace.URL.path], "the workspace directory is removed");
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath:root.path], "the temporary root is preserved");
	MAD_PASS([workspace relinquishWithError:NULL], "a second relinquish is an idempotent no-op");
	MAD_PASS(!workspace.isOwnedAndPresent, "the workspace is no longer owned after relinquish");
	setEnv(@"TMPDIR", oldTmpdir);
	setEnv(@"TMP", oldTmp);
	setEnv(@"TEMP", oldTemp);
	[[NSFileManager defaultManager] removeItemAtPath:root.path error:NULL];
}

static void testUniqueWorkspacesAndInvalidPurpose(void) {
	NSURL *root = makeTempRoot();
	NSString *oldTmpdir = captureEnv(@"TMPDIR");
	NSString *oldTmp = captureEnv(@"TMP");
	NSString *oldTemp = captureEnv(@"TEMP");
	setEnv(@"TMPDIR", root.path);
	setEnv(@"TMP", root.path);
	setEnv(@"TEMP", root.path);
	MADTemporaryWorkspace *first = [MADTemporaryWorkspace workspaceWithPurpose:@"one" error:NULL];
	MADTemporaryWorkspace *second = [MADTemporaryWorkspace workspaceWithPurpose:@"one" error:NULL];
	MAD_PASS(first != nil && second != nil, "two workspaces are created");
	MAD_PASS(![first.URL.path isEqualToString:second.URL.path], "each workspace has a unique path");
	NSError *error = nil;
	MAD_PASS([MADTemporaryWorkspace workspaceWithPurpose:@"" error:&error] == nil, "an empty purpose is refused");
	MAD_PASS(error != nil && [error.domain isEqualToString:MADTemporaryWorkspaceErrorDomain],
			 "the refusal reports the workspace error domain");
	[first relinquishWithError:NULL];
	[second relinquishWithError:NULL];
	setEnv(@"TMPDIR", oldTmpdir);
	setEnv(@"TMP", oldTmp);
	setEnv(@"TEMP", oldTemp);
	[[NSFileManager defaultManager] removeItemAtPath:root.path error:NULL];
}

static void testClearContentsKeepsPrivateRoot(void) {
	NSURL *root = makeTempRoot();
	NSString *oldTmpdir = captureEnv(@"TMPDIR");
	NSString *oldTmp = captureEnv(@"TMP");
	NSString *oldTemp = captureEnv(@"TEMP");
	setEnv(@"TMPDIR", root.path);
	setEnv(@"TMP", root.path);
	setEnv(@"TEMP", root.path);
	MADTemporaryWorkspace *workspace = [MADTemporaryWorkspace workspaceWithPurpose:@"reset" error:NULL];
	NSURL *childDirectory = [workspace.URL URLByAppendingPathComponent:@"StoreContent" isDirectory:YES];
	MAD_PASS([[NSFileManager defaultManager] createDirectoryAtURL:childDirectory
									 withIntermediateDirectories:NO attributes:nil error:NULL],
			 "a nested directory is created");
	MAD_PASS([[@"old" dataUsingEncoding:NSUTF8StringEncoding]
			  writeToURL:[childDirectory URLByAppendingPathComponent:@"store.sqlite"] options:0 error:NULL],
			 "a nested file is written");
	NSError *error = nil;
	MAD_PASS([workspace clearContentsWithError:&error], "clearContents succeeds: %s", [[error description] UTF8String]);
	MAD_PASS(workspace.isOwnedAndPresent, "the root identity is preserved");
	MAD_PASS([[NSFileManager defaultManager] fileExistsAtPath:workspace.URL.path], "the root remains");
	NSArray *children = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:workspace.URL.path error:NULL];
	MAD_PASS(children.count == 0, "the contents are gone");
	MAD_PASS([workspace relinquishWithError:NULL], "the cleared workspace relinquishes");
	setEnv(@"TMPDIR", oldTmpdir);
	setEnv(@"TMP", oldTmp);
	setEnv(@"TEMP", oldTemp);
	[[NSFileManager defaultManager] removeItemAtPath:root.path error:NULL];
}

static void testRelinquishRefusesSubstitutedDirectory(void) {
	NSURL *root = makeTempRoot();
	NSString *oldTmpdir = captureEnv(@"TMPDIR");
	NSString *oldTmp = captureEnv(@"TMP");
	NSString *oldTemp = captureEnv(@"TEMP");
	setEnv(@"TMPDIR", root.path);
	setEnv(@"TMP", root.path);
	setEnv(@"TEMP", root.path);
	MADTemporaryWorkspace *workspace = [MADTemporaryWorkspace workspaceWithPurpose:@"substitute" error:NULL];
	NSURL *original = workspace.URL;
	NSURL *moved = [root URLByAppendingPathComponent:[original.lastPathComponent stringByAppendingString:@".ours"]];
	NSFileManager *manager = [NSFileManager defaultManager];
	MAD_PASS([manager moveItemAtURL:original toURL:moved error:NULL], "the original workspace is moved aside");
	MAD_PASS([manager createDirectoryAtURL:original withIntermediateDirectories:NO attributes:nil error:NULL],
			 "a different directory appears at the workspace path");
	NSURL *sentinel = [original URLByAppendingPathComponent:@"sentinel.txt"];
	MAD_PASS([[@"keep" dataUsingEncoding:NSUTF8StringEncoding] writeToURL:sentinel options:0 error:NULL],
			 "the replacement has a sentinel");
	NSError *error = nil;
	MAD_PASS(![workspace relinquishWithError:&error], "relinquish refuses the substituted directory");
	MAD_PASS(error != nil && error.code == MADTemporaryWorkspaceErrorNotOwned, "the refusal is not-owned");
	MAD_PASS([manager fileExistsAtPath:sentinel.path], "the substituted directory and sentinel survive");
	MAD_PASS([manager fileExistsAtPath:moved.path], "the original directory is not deleted");
	[manager removeItemAtURL:original error:NULL];
	[manager removeItemAtURL:moved error:NULL];
	setEnv(@"TMPDIR", oldTmpdir);
	setEnv(@"TMP", oldTmp);
	setEnv(@"TEMP", oldTemp);
	[[NSFileManager defaultManager] removeItemAtPath:root.path error:NULL];
}

static void testEnsureRecreatesRemovedWorkspacePrivately(void) {
	NSURL *root = makeTempRoot();
	NSString *oldTmpdir = captureEnv(@"TMPDIR");
	NSString *oldTmp = captureEnv(@"TMP");
	NSString *oldTemp = captureEnv(@"TEMP");
	setEnv(@"TMPDIR", root.path);
	setEnv(@"TMP", root.path);
	setEnv(@"TEMP", root.path);
	MADTemporaryWorkspace *workspace = [MADTemporaryWorkspace workspaceWithPurpose:@"ensure" error:NULL];
	NSFileManager *manager = [NSFileManager defaultManager];
	MAD_PASS([manager removeItemAtURL:workspace.URL error:NULL], "the workspace directory is removed externally");
	MAD_PASS(!workspace.isOwnedAndPresent, "the workspace is no longer present");
	NSError *error = nil;
	MAD_PASS([workspace ensureDirectoryWithError:&error], "ensureDirectory recreates it: %s", [[error description] UTF8String]);
	MAD_PASS(workspace.isOwnedAndPresent, "the recreated directory is owned");
	MAD_PASS([MADPrivateStorage managedDirectoryIsPrivateAtURL:workspace.URL], "the recreated directory is private");
	MAD_PASS([workspace relinquishWithError:NULL], "the recreated workspace relinquishes");
	setEnv(@"TMPDIR", oldTmpdir);
	setEnv(@"TMP", oldTmp);
	setEnv(@"TEMP", oldTemp);
	[[NSFileManager defaultManager] removeItemAtPath:root.path error:NULL];
}

MAD_TEST_MAIN("MADTemporaryWorkspaceTests",
	MAD_TEST(testCreatePrivateAndRelinquish),
	MAD_TEST(testUniqueWorkspacesAndInvalidPurpose),
	MAD_TEST(testClearContentsKeepsPrivateRoot),
	MAD_TEST(testRelinquishRefusesSubstitutedDirectory),
	MAD_TEST(testEnsureRecreatesRemovedWorkspacePrivately));
