//
//  MADWorkingCopyTests.m
//  Linux/Tests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Owner-private working-copy lifecycle: per-instance workspaces for
//  concurrent headless opens, cleanup on close and failed create, private
//  archive extraction independent of member modes, and recovery directory
//  hardening that keeps prior sessions.
//

#import "MADTestSupport.h"
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADDocumentStore.h>
#import <MAD/MADDocumentRecoveryStore.h>
#import <MAD/MADArchiveManager.h>
#import <MADFoundation/MADTemporaryWorkspace.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/MADPrivateStorage.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>
#import <MADSqlite3/sqlite3.h>
#include <stdlib.h>
#include <stdio.h>
#include <sys/stat.h>

static NSString *MADWCFixturePath(void) {
	NSString *testFile = [@(__FILE__) stringByDeletingLastPathComponent];
	NSString *repositoryRoot = [testFile stringByDeletingLastPathComponent];
#if defined(_WIN32)
	// Windows/Engine/Tests -> Windows/Engine -> Windows -> repository root.
	repositoryRoot = [repositoryRoot stringByDeletingLastPathComponent];
#endif
	repositoryRoot = [repositoryRoot stringByDeletingLastPathComponent];
	return [[repositoryRoot stringByAppendingPathComponent: @"CLI/Fixtures"]
			stringByAppendingPathComponent: @"London.portable.mad"];
}

static NSString *captureEnv(NSString *name) {
	const char *value = getenv(name.UTF8String);
	return value ? [NSString stringWithUTF8String:value] : nil;
}

static void setEnv(NSString *name, NSString *value) {
#if defined(_WIN32)
	_putenv_s(name.UTF8String, value ? value.UTF8String : "");
#else
	unsetenv(name.UTF8String);
	if (value) setenv(name.UTF8String, value.UTF8String, 1);
#endif
}

static NSURL *uniqueTempDirectory(NSString *prefix) {
	NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"%@-%@", prefix, NSUUID.UUID.UUIDString]] isDirectory:YES];
	[[NSFileManager defaultManager] createDirectoryAtPath:url.path withIntermediateDirectories:YES attributes:nil error:NULL];
	return url;
}

static void testConcurrentHeadlessDocumentsUseDistinctPrivateWorkspaces(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	if (![manager fileExistsAtPath:MADWCFixturePath()]) {
		MAD_NEED(NO, @"CLI/Fixtures/London.portable.mad is missing");
		return;
	}
	NSError *error = nil;
	NSURL *fixtureURL = [NSURL fileURLWithPath:MADWCFixturePath()];
	MADHeadlessDocument *first = [[MADHeadlessDocument alloc] initWithFileURL:fixtureURL];
	MAD_PASS(first != nil && [first readFromURL:fixtureURL error:&error],
			 "the first document opens: %s", [[error description] UTF8String]);
	if (first == nil) return;
	MADHeadlessDocument *second = [[MADHeadlessDocument alloc] initWithFileURL:fixtureURL];
	MAD_PASS(second != nil && [second readFromURL:fixtureURL error:&error],
			 "the second concurrent document opens: %s", [[error description] UTF8String]);
	if (second == nil) { [first release]; return; }
	NSURL *firstGuts = [first.documentStore.gutsURL copy];
	NSURL *secondGuts = [second.documentStore.gutsURL copy];
	MAD_PASS(![firstGuts.path isEqualToString:secondGuts.path], "each document owns a distinct working copy");
	NSURL *firstWorkspace = firstGuts.URLByDeletingLastPathComponent;
	NSURL *secondWorkspace = secondGuts.URLByDeletingLastPathComponent;
	MAD_PASS([MADPrivateStorage managedDirectoryIsPrivateAtURL:firstWorkspace], "the first workspace is owner-private");
	MAD_PASS([MADPrivateStorage managedDirectoryIsPrivateAtURL:secondWorkspace], "the second workspace is owner-private");
	MAD_PASS([MADPrivateStorage managedDirectoryIsPrivateAtURL:firstGuts], "the first guts directory is owner-private");
	MAD_PASS([MADPrivateStorage managedDirectoryIsPrivateAtURL:secondGuts], "the second guts directory is owner-private");
	NSURL *storeContent = [firstGuts URLByAppendingPathComponent:@"StoreContent" isDirectory:YES];
	MAD_PASS([MADPrivateStorage managedDirectoryIsPrivateAtURL:storeContent], "StoreContent is owner-private");
	NSURL *storeFile = [storeContent URLByAppendingPathComponent:@"store.sqlite"];
	MAD_PASS([MADPrivateStorage managedFileIsPrivateAtURL:storeFile], "store.sqlite is owner-private");
#if !defined(_WIN32)
	struct stat storeStat;
	MAD_PASS(lstat(storeFile.path.fileSystemRepresentation, &storeStat) == 0 &&
			 S_ISREG(storeStat.st_mode) && (storeStat.st_mode & 0777) == 0600,
			 "store.sqlite is mode 0600 on POSIX");
#endif
	// Closing the first leaves the second usable and removes only the first.
	[first release];
	first = nil;
	MAD_PASS(![manager fileExistsAtPath:firstGuts.path], "the first document's working copy is removed on dealloc");
	MAD_PASS([manager fileExistsAtPath:secondGuts.path], "the second working copy survives");
	MAD_PASS(second.documentStore.context != nil, "the second document's store remains open and usable");
	[second release];
	MAD_PASS(![manager fileExistsAtPath:secondGuts.path], "the second working copy is removed on dealloc");
	[firstGuts release];
	[secondGuts release];
}

static void testFailedHeadlessCreateReleasesWorkspaceAndRetryWorks(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *isolatedRoot = uniqueTempDirectory(@"mad-workcopy-temp");
	// Create the test's own work directory before isolating the platform temp
	// root, so GNUstep platforms that compute NSTemporaryDirectory from the
	// environment do not place it inside the workspace root under inspection.
	NSURL *work = uniqueTempDirectory(@"mad-workcopy-work");
	NSString *oldTmpdir = captureEnv(@"TMPDIR");
	NSString *oldTmp = captureEnv(@"TMP");
	NSString *oldTemp = captureEnv(@"TEMP");
	setEnv(@"TMPDIR", isolatedRoot.path);
	setEnv(@"TMP", isolatedRoot.path);
	setEnv(@"TEMP", isolatedRoot.path);
	NSURL *documentURL = [work URLByAppendingPathComponent:@"created.mad"];
	NSURL *missingSource = [work URLByAppendingPathComponent:@"missing.sqlite3"];
	MADDatabaseConnectionSqlite3 *badConnection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:missingSource];
	NSError *error = nil;
	MADHeadlessDocument *failed = [MADHeadlessDocument createDocumentAtURL:documentURL
													withDatabaseConnection:badConnection
															   credentials:nil
																	 error:&error];
	MAD_PASS(failed == nil, "creating from an unreachable source fails");
	MAD_PASS(error != nil, "the failure reports an error");
	NSArray *leftovers = [manager contentsOfDirectoryAtPath:isolatedRoot.path error:NULL];
	MAD_PASS(leftovers.count == 0, "the failed create released its acquired workspace (%lu left)",
			 (unsigned long)leftovers.count);
	[badConnection release];

	// A valid source retry in the same process succeeds and its workspace is
	// released when the document is released.
	NSURL *validSource = [work URLByAppendingPathComponent:@"valid.sqlite3"];
	sqlite3 *database = NULL;
	MAD_PASS(sqlite3_open(validSource.path.UTF8String, &database) == SQLITE_OK, "the source fixture opens");
	if (database != NULL) {
		MAD_PASS(sqlite3_exec(database, "CREATE TABLE items(id INTEGER PRIMARY KEY, name TEXT); INSERT INTO items VALUES(1,'a');", NULL, NULL, NULL) == SQLITE_OK,
				 "the source fixture is populated");
		sqlite3_close(database);
	}
	MADDatabaseConnectionSqlite3 *goodConnection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:validSource];
	error = nil;
	NSAutoreleasePool *createPool = [[NSAutoreleasePool alloc] init];
	MADHeadlessDocument *created = [[MADHeadlessDocument createDocumentAtURL:documentURL
													 withDatabaseConnection:goodConnection
																credentials:nil
																	  error:&error] retain];
	[createPool drain];
	MAD_PASS(created != nil, "same-process retry with a valid source succeeds: %s", [[error description] UTF8String]);
	if (created != nil) {
		MAD_PASS([MADPrivateStorage managedDirectoryIsPrivateAtURL:created.documentStore.gutsURL],
				 "the created document's working copy is owner-private");
		[created release];
	}
	leftovers = [manager contentsOfDirectoryAtPath:isolatedRoot.path error:NULL];
	MAD_PASS(leftovers.count == 0, "the successful create's workspace is released on dealloc (%lu left)",
			 (unsigned long)leftovers.count);
	[goodConnection release];
	[manager removeItemAtPath:work.path error:NULL];
	[manager removeItemAtPath:isolatedRoot.path error:NULL];
	setEnv(@"TMPDIR", oldTmpdir);
	setEnv(@"TMP", oldTmp);
	setEnv(@"TEMP", oldTemp);
}

static void testArchiveExtractionIsOwnerPrivateRegardlessOfMemberModes(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	if (![manager fileExistsAtPath:MADWCFixturePath()]) {
		MAD_NEED(NO, @"CLI/Fixtures/London.portable.mad is missing");
		return;
	}
	NSURL *workspace = uniqueTempDirectory(@"mad-workcopy-extract");
	NSURL *destination = [workspace URLByAppendingPathComponent:@"Guts" isDirectory:YES];
	MADArchiveManager *reader = [[MADArchiveManager alloc] initWithFileWrapperURL:destination
																	  archiveURL:[NSURL fileURLWithPath:MADWCFixturePath()]];
	NSError *error = nil;
	MAD_PASS([reader unarchiveWithError:&error], "the fixture unarchives: %s", [[error description] UTF8String]);
	MAD_PASS([MADPrivateStorage managedDirectoryIsPrivateAtURL:destination], "the extraction root is owner-private");
#if !defined(_WIN32)
	BOOL modesOK = YES;
	NSUInteger directories = 0, files = 0;
	NSDirectoryEnumerator *enumerator = [manager enumeratorAtPath:destination.path];
	for (NSString *relative in enumerator) {
		NSString *full = [destination.path stringByAppendingPathComponent:relative];
		struct stat info;
		if (lstat(full.fileSystemRepresentation, &info) != 0) { modesOK = NO; break; }
		if (S_ISDIR(info.st_mode)) {
			directories++;
			if ((info.st_mode & 0777) != 0700) { modesOK = NO; break; }
		} else if (S_ISREG(info.st_mode)) {
			files++;
			if ((info.st_mode & 0777) != 0600) { modesOK = NO; break; }
		}
	}
	MAD_PASS(modesOK && files > 0, "every extracted directory is 0700 and file is 0600 (%lu dirs, %lu files)",
			 (unsigned long)directories, (unsigned long)files);
#endif
	[reader release];
	[manager removeItemAtPath:workspace.path error:NULL];
}

static void testRecoveryHardeningKeepsPriorSessions(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *root = uniqueTempDirectory(@"mad-workcopy-recovery");
	NSString *priorID = [[NSUUID UUID] UUIDString];
	NSURL *priorSession = [root URLByAppendingPathComponent:priorID isDirectory:YES];
	MAD_PASS([manager createDirectoryAtPath:priorSession.path withIntermediateDirectories:NO attributes:nil error:NULL],
			 "a prior UUID recovery session directory exists");
	NSURL *priorCheckpoint = [priorSession URLByAppendingPathComponent:@"checkpoint-1.mad"];
	NSData *marker = [@"prior-unsaved-work" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([marker writeToURL:priorCheckpoint options:0 error:NULL], "a prior checkpoint exists");
	// Unrelated siblings, nested directories and an unrelated UUID-named
	// directory without recovery artifacts must retain their permissions and
	// bytes; only recognized direct MAD session directories are hardened.
	NSURL *unrelated = [root URLByAppendingPathComponent:@"unrelated-sibling" isDirectory:YES];
	NSURL *nested = [unrelated URLByAppendingPathComponent:@"nested" isDirectory:YES];
	NSURL *stranger = [root URLByAppendingPathComponent:[[NSUUID UUID] UUIDString] isDirectory:YES];
	MAD_PASS([manager createDirectoryAtPath:nested.path withIntermediateDirectories:YES attributes:nil error:NULL],
			 "unrelated nested directories exist");
	MAD_PASS([manager createDirectoryAtPath:stranger.path withIntermediateDirectories:NO attributes:nil error:NULL],
			 "an unrelated UUID-named directory exists");
	NSData *unrelatedSentinel = [@"unrelated-keep" dataUsingEncoding:NSUTF8StringEncoding];
	NSURL *unrelatedFile = [nested URLByAppendingPathComponent:@"keep.txt"];
	NSURL *strangerFile = [stranger URLByAppendingPathComponent:@"keep.txt"];
	MAD_PASS([unrelatedSentinel writeToURL:unrelatedFile options:0 error:NULL] &&
			 [unrelatedSentinel writeToURL:strangerFile options:0 error:NULL],
			 "unrelated sentinel files exist");
#if !defined(_WIN32)
	MAD_PASS(chmod(root.path.fileSystemRepresentation, 0755) == 0, "the recovery root starts permissive");
	MAD_PASS(chmod(priorSession.path.fileSystemRepresentation, 0755) == 0, "the prior session starts permissive");
	MAD_PASS(chmod(unrelated.path.fileSystemRepresentation, 0755) == 0 &&
			 chmod(nested.path.fileSystemRepresentation, 0755) == 0 &&
			 chmod(stranger.path.fileSystemRepresentation, 0755) == 0,
			 "unrelated directories start permissive");
#endif
	MADDocumentRecoveryStore *store = [[MADDocumentRecoveryStore alloc] initWithDirectory:root];
	MADRecoverySession *session = [store beginSessionForDocumentURL:nil name:@"New" baseDigest:@"" error:NULL];
	MAD_PASS(session != nil, "a new recovery session begins on the existing root");
	MAD_PASS([manager fileExistsAtPath:priorCheckpoint.path], "the prior session checkpoint survives hardening");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:priorCheckpoint], marker, "the prior checkpoint bytes are unchanged");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:unrelatedFile], unrelatedSentinel, "the unrelated nested sentinel is unchanged");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:strangerFile], unrelatedSentinel, "the unrelated UUID-directory sentinel is unchanged");
#if !defined(_WIN32)
	struct stat info;
	MAD_PASS(lstat(root.path.fileSystemRepresentation, &info) == 0 && (info.st_mode & 0777) == 0700,
			 "the existing recovery root is tightened to 0700");
	MAD_PASS(lstat(priorSession.path.fileSystemRepresentation, &info) == 0 && (info.st_mode & 0777) == 0700,
			 "the existing recognized session directory is tightened to 0700 without removal");
	MAD_PASS(lstat([root URLByAppendingPathComponent:session.sessionID isDirectory:YES].path.fileSystemRepresentation, &info) == 0 && (info.st_mode & 0777) == 0700,
			 "the new session directory is created 0700");
	MAD_PASS(lstat(unrelated.path.fileSystemRepresentation, &info) == 0 && (info.st_mode & 0777) == 0755 &&
			 lstat(nested.path.fileSystemRepresentation, &info) == 0 && (info.st_mode & 0777) == 0755 &&
			 lstat(stranger.path.fileSystemRepresentation, &info) == 0 && (info.st_mode & 0777) == 0755,
			 "unrelated sibling, nested and UUID-named directories retain 0755");
#endif
	[store release];
	[manager removeItemAtPath:root.path error:NULL];

	// Linux XDG_STATE_HOME must be absolute; a relative value falls back to the
	// standard per-user state directory.
#if defined(__linux__)
	NSString *oldXDG = captureEnv(@"XDG_STATE_HOME");
	NSString *oldHome = captureEnv(@"HOME");
	NSString *isolatedHome = [uniqueTempDirectory(@"mad-workcopy-home").path copy];
	setEnv(@"HOME", isolatedHome);
	setEnv(@"XDG_STATE_HOME", @"relative/state");
	MADDocumentRecoveryStore *relativeStore = [[MADDocumentRecoveryStore defaultStore] retain];
	MAD_PASS_EQUAL(relativeStore.directory.path,
				   [[isolatedHome stringByAppendingPathComponent:@".local/state"] stringByAppendingPathComponent:@"mad/recovery"],
				   "a relative XDG_STATE_HOME falls back to HOME/.local/state/mad/recovery");
	[relativeStore release];
	setEnv(@"XDG_STATE_HOME", @"/tmp/xdg-state-absolute");
	MADDocumentRecoveryStore *absoluteStore = [[MADDocumentRecoveryStore defaultStore] retain];
	MAD_PASS_EQUAL(absoluteStore.directory.path, @"/tmp/xdg-state-absolute/mad/recovery",
				   "an absolute XDG_STATE_HOME is used");
	[absoluteStore release];
	setEnv(@"XDG_STATE_HOME", oldXDG);
	setEnv(@"HOME", oldHome);
	[manager removeItemAtPath:isolatedHome error:NULL];
	[isolatedHome release];
#else
	(void)session;
#endif
}

MAD_TEST_MAIN("MADWorkingCopyTests",
	MAD_TEST(testConcurrentHeadlessDocumentsUseDistinctPrivateWorkspaces),
	MAD_TEST(testFailedHeadlessCreateReleasesWorkspaceAndRetryWorks),
	MAD_TEST(testArchiveExtractionIsOwnerPrivateRegardlessOfMemberModes),
	MAD_TEST(testRecoveryHardeningKeepsPriorSessions));
