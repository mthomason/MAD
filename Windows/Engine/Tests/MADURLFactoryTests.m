//
//  MADURLFactoryTests.m
//  Linux/Tests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Ported from MADFoundationTests/MADURLFactoryTests.m: MADURLFactory is the
//  pure location resolver for MAD-managed locations -- every method calculates
//  a URL and never creates, prepares or deletes a file or directory.  These
//  tests cover the platform roots, the test-only root overrides, the
//  full-document thumbnail key, unique filename suggestions, atomic
//  reservations and the consolidated temporary-root predicate.
//

#import "MADTestSupport.h"
#import <MADFoundation/MADApplication.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/MADPrivateStorage.h>
#include <stdlib.h>

static NSString *hashName(NSString *string) {
	return [[NSString alloc] initWithFormat:@"%lu", (unsigned long)string.hash];
}

static BOOL urlHasDirectoryPath(NSURL *url) {
	return [url.absoluteString hasSuffix:@"/"];
}

static NSURL *scratchDirectory(void) {
	NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]]
							isDirectory:YES];
	[[NSFileManager defaultManager] createDirectoryAtURL:url
							 withIntermediateDirectories:YES attributes:nil error:NULL];
	return url;
}

static void setEnv(NSString *name, NSString *value) {
#if defined(_WIN32)
	_putenv_s(name.UTF8String, value ? value.UTF8String : "");
#else
	if (value) setenv(name.UTF8String, value.UTF8String, 1);
	else unsetenv(name.UTF8String);
#endif
}

// Restores a previously captured environment value after a test.
static NSString *captureEnv(NSString *name) {
	const char *value = getenv(name.UTF8String);
	return value ? [NSString stringWithUTF8String:value] : nil;
}

#pragma mark - Base directories

static void testLocalTemporaryDirectoryUsesPlatformTemp(void) {
	NSURL *url = [MADURLFactory newURLLocalTemporaryDirectory];
	MAD_PASS(url.isFileURL, "a file URL");
	MAD_PASS(urlHasDirectoryPath(url), "a directory URL");
	NSString *expected = NSTemporaryDirectory().stringByStandardizingPath;
	MAD_PASS_EQUAL(url.path.stringByStandardizingPath, expected, "the platform temporary root");
	MAD_PASS(![url.path isEqualToString:[NSHomeDirectory() stringByAppendingPathComponent:@"tmp"]],
			 "not the legacy ~/tmp location");
}

static void testLocalCacheDirectoryIsPlatformPolicy(void) {
	NSString *original = captureEnv(@"MAD_TEST_CACHE_ROOT");
	setEnv(@"MAD_TEST_CACHE_ROOT", nil);
	NSURL *first = [MADURLFactory newURLForLocalCacheDirectory];
	NSURL *second = [MADURLFactory newURLForLocalCacheDirectory];
	MAD_PASS(first != nil, "the cache directory exists");
	MAD_PASS(first.isFileURL, "a file URL");
	MAD_PASS_EQUAL(first.path, second.path, "the calculation is stable");
#if defined(__linux__)
	MAD_PASS([first.path hasSuffix:@"/.cache/mad"], "the XDG standard fallback under the MAD namespace");
#elif defined(_WIN32)
	MAD_PASS([first.path rangeOfString:@"MAD" options:NSCaseInsensitiveSearch].location != NSNotFound &&
			 [first.path hasSuffix:@"Cache"], "LocalAppData with the MAD Cache namespace");
#else
	MAD_PASS([first.path containsString:@"Library/Caches"], "the Apple Caches location");
#endif
	setEnv(@"MAD_TEST_CACHE_ROOT", original);
}

static void testLinuxEnvironmentRoots(void) {
#if defined(__linux__)
	NSString *oldTmp = captureEnv(@"TMPDIR");
	NSString *oldHome = captureEnv(@"HOME");
	NSString *oldXdg = captureEnv(@"XDG_CACHE_HOME");
	NSString *oldTempRoot = captureEnv(@"MAD_TEST_TEMP_ROOT");
	NSString *oldCacheRoot = captureEnv(@"MAD_TEST_CACHE_ROOT");
	NSURL *base = scratchDirectory();
	setEnv(@"MAD_TEST_TEMP_ROOT", nil);
	setEnv(@"MAD_TEST_CACHE_ROOT", nil);
	// An explicit absolute TMPDIR is honored even when missing: scratch
	// preparation then fails closed instead of relocating to another root.
	NSString *explicitMissing = [base.path stringByAppendingPathComponent:@"missing-tmp"];
	setEnv(@"TMPDIR", explicitMissing);
	MAD_PASS_EQUAL([MADURLFactory newURLLocalTemporaryDirectory].path.stringByStandardizingPath,
				   explicitMissing.stringByStandardizingPath, "an explicit absolute TMPDIR is authoritative");
	NSString *isolatedHome = [base.path stringByAppendingPathComponent:@"home"];
	setEnv(@"HOME", isolatedHome);
	setEnv(@"TMPDIR", nil);
	setEnv(@"XDG_CACHE_HOME", nil);
	MAD_PASS_EQUAL([MADURLFactory newURLForLocalCacheDirectory].path.stringByStandardizingPath,
				   [[isolatedHome stringByAppendingPathComponent:@".cache"] stringByAppendingPathComponent:@"mad"],
				   "the Linux cache fallback follows HOME/.cache/mad");
	NSString *xdg = [base.path stringByAppendingPathComponent:@"xdg"];
	setEnv(@"XDG_CACHE_HOME", xdg);
	MAD_PASS_EQUAL([MADURLFactory newURLForLocalCacheDirectory].path.stringByStandardizingPath,
				   [xdg stringByAppendingPathComponent:@"mad"], "an absolute XDG_CACHE_HOME is authoritative");
	setEnv(@"XDG_CACHE_HOME", @"relative/cache");
	MAD_PASS_EQUAL([MADURLFactory newURLForLocalCacheDirectory].path.stringByStandardizingPath,
				   [[isolatedHome stringByAppendingPathComponent:@".cache"] stringByAppendingPathComponent:@"mad"],
				   "a relative XDG_CACHE_HOME is ignored");
	setEnv(@"TMPDIR", oldTmp);
	setEnv(@"HOME", oldHome);
	setEnv(@"XDG_CACHE_HOME", oldXdg);
	setEnv(@"MAD_TEST_TEMP_ROOT", oldTempRoot);
	setEnv(@"MAD_TEST_CACHE_ROOT", oldCacheRoot);
	[[NSFileManager defaultManager] removeItemAtPath:base.path error:NULL];
#endif
}

static NSURL *platformCacheRootForBase(NSURL *base) {
#if defined(_WIN32)
	return [[base URLByAppendingPathComponent:@"MAD" isDirectory:YES] URLByAppendingPathComponent:@"Cache" isDirectory:YES];
#else
	return [base URLByAppendingPathComponent:@"mad" isDirectory:YES];
#endif
}

static void testPlatformCacheRootIsPureAndPreparable(void) {
	NSURL *root = scratchDirectory();
#if defined(_WIN32)
	NSString *original = captureEnv(@"LOCALAPPDATA");
	setEnv(@"LOCALAPPDATA", root.path);
#else
	NSString *original = captureEnv(@"XDG_CACHE_HOME");
	setEnv(@"XDG_CACHE_HOME", root.path);
#endif
	NSURL *expected = platformCacheRootForBase(root);
	NSURL *cache = [MADURLFactory newURLForLocalCacheDirectory];
	MAD_PASS_EQUAL(cache.path.stringByStandardizingPath, expected.path.stringByStandardizingPath,
				   "the cache root follows the isolated platform environment");
	NSURL *named = [MADURLFactory newURLForLocalCacheDirectoryNamed:@"MADURLFactoryTests-pure"];
	MAD_PASS_EQUAL(named.URLByDeletingLastPathComponent.path.stringByStandardizingPath,
				   cache.path.stringByStandardizingPath, "the named leaf sits under the platform cache root");
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:named.path],
			 "location lookup creates nothing");
	NSError *error = nil;
	MAD_PASS([MADPrivateStorage prepareManagedDirectoryAtURL:named createIfMissing:YES error:&error],
			 "the caller prepares the location explicitly: %s", [[error description] UTF8String]);
	MAD_PASS([MADPrivateStorage managedDirectoryIsPrivateAtURL:named], "the prepared namespace is owner-private");
#if !defined(_WIN32)
	NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:named.path error:NULL];
	MAD_PASS(([attributes[NSFilePosixPermissions] unsignedShortValue] & 0077) == 0,
			 "the prepared leaf has no group/other bits");
#endif
#if defined(_WIN32)
	setEnv(@"LOCALAPPDATA", original);
#else
	setEnv(@"XDG_CACHE_HOME", original);
#endif
	[[NSFileManager defaultManager] removeItemAtPath:root.path error:NULL];
}

static void testLocalDocumentsDirectory(void) {
	NSURL *url = [MADURLFactory newURLForLocalDocumentsDirectory];
	MAD_PASS(url != nil, "the documents directory exists");
	MAD_PASS([url.path hasSuffix:@"Documents"], "the Documents location");
}

#pragma mark - Group container fallback

static void testDocumentsDirectoryForGroupIdentifier(void) {
	NSString *group = [MADApplication groupIdentifier];
	NSURL *documents = [MADURLFactory newURLLocalDocumentsDirectoryForGroupIdentifier:group];
	MAD_PASS_EQUAL(documents.path, [MADURLFactory newURLForLocalDocumentsDirectory].path, "the per-user Documents fallback");
	MAD_PASS_EQUAL(documents.lastPathComponent, @"Documents", "the Documents component");
	NSURL *document = [MADURLFactory newURLLocalDocumentWithName:@"Report" extention:@"mad" fileGroup:group];
	MAD_PASS_EQUAL(document.lastPathComponent, @"Report.mad", "the document name");
	MAD_PASS_EQUAL(document.URLByDeletingLastPathComponent.path, documents.path, "the document sits in the documents directory");
}

#pragma mark - Cache subdirectories

static void testCacheFilesDirectoryIsKeyedByFilenameHash(void) {
	NSString *filename = @"MADURLFactoryTests.mad";
	NSURL *url = [MADURLFactory newURLCacheFilesDirectoryForFilename:filename];
	MAD_PASS_EQUAL(url.lastPathComponent, hashName(filename), "the filename-hash directory");
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:url.path], "calculating the cache location creates nothing");
}

#pragma mark - Thumbnails

static void testThumbnailIsKeyedByFullDocumentIdentity(void) {
	NSURL *first = [NSURL fileURLWithPath:@"/tmp/A/My Report.mad"];
	NSURL *second = [NSURL fileURLWithPath:@"/tmp/B/My Report.mad"];
	NSURL *firstThumbnail = [MADURLFactory newURLThumbnailForURL:first];
	NSURL *firstAgain = [MADURLFactory newURLThumbnailForURL:first];
	NSURL *secondThumbnail = [MADURLFactory newURLThumbnailForURL:second];
	MAD_PASS(firstThumbnail != nil && secondThumbnail != nil, "thumbnails resolve");
	MAD_PASS_EQUAL(firstThumbnail.path, firstAgain.path, "the same document keeps one thumbnail path");
	MAD_PASS(![firstThumbnail.path isEqualToString:secondThumbnail.path],
			 "two same-named documents in different folders get distinct thumbnails");
	MAD_PASS_EQUAL(firstThumbnail.lastPathComponent, @"My Report@2x.png", "the document name with the retina suffix");
	MAD_PASS([firstThumbnail.URLByDeletingLastPathComponent.lastPathComponent hasPrefix:@"mad-thumb-"],
			 "the namespace is a recognized managed name");
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:firstThumbnail.path], "thumbnail lookup creates nothing");
}

static void testThumbnailPreservesCaseDistinctions(void) {
	NSURL *lower = [NSURL fileURLWithPath:@"/tmp/Case/report.mad"];
	NSURL *upper = [NSURL fileURLWithPath:@"/tmp/Case/Report.mad"];
	NSURL *lowerThumbnail = [MADURLFactory newURLThumbnailForURL:lower];
	NSURL *upperThumbnail = [MADURLFactory newURLThumbnailForURL:upper];
	MAD_PASS(![lowerThumbnail.path isEqualToString:upperThumbnail.path],
			 "case-differing document names are never folded into one thumbnail");
}

static void testThumbnailChangesWithRenameOrCopy(void) {
	NSURL *original = [NSURL fileURLWithPath:@"/tmp/Doc/Report.mad"];
	NSURL *renamed = [NSURL fileURLWithPath:@"/tmp/Doc/Renamed.mad"];
	NSURL *copy = [NSURL fileURLWithPath:@"/tmp/Copy/Report.mad"];
	NSString *originalPath = [MADURLFactory newURLThumbnailForURL:original].path;
	MAD_PASS(![originalPath isEqualToString:[MADURLFactory newURLThumbnailForURL:renamed].path],
			 "a rename gets a new thumbnail identity");
	MAD_PASS(![originalPath isEqualToString:[MADURLFactory newURLThumbnailForURL:copy].path],
			 "a copy in another folder gets a new thumbnail identity");
}

#pragma mark - Unique suggestions and reservations

static void testUniqueFilenameSuggestionWhenFree(void) {
	NSURL *directory = scratchDirectory();
	NSURL *original = [directory URLByAppendingPathComponent:@"Report.mad"];
	NSURL *unique = [MADURLFactory newURLWithUniqueFilenameForURL:original];
	MAD_PASS_EQUAL(unique.path, original.path, "the original URL comes back while free");
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:original.path], "the suggestion creates nothing");
	[[NSFileManager defaultManager] removeItemAtURL:directory error:NULL];
}

static void testUniqueFilenameSuggestionSkipsExistingFiles(void) {
	NSURL *directory = scratchDirectory();
	NSURL *original = [directory URLByAppendingPathComponent:@"Report.mad"];
	[[NSFileManager defaultManager] createFileAtPath:original.path contents:[NSData data] attributes:nil];
	NSURL *first = [MADURLFactory newURLWithUniqueFilenameForURL:original];
	MAD_PASS_EQUAL(first.lastPathComponent, @"Report 1.mad", "the first alternative");
	NSURL *occupied = [directory URLByAppendingPathComponent:@"Report 1.mad"];
	[[NSFileManager defaultManager] createFileAtPath:occupied.path contents:[NSData data] attributes:nil];
	NSURL *second = [MADURLFactory newURLWithUniqueFilenameForURL:original];
	MAD_PASS_EQUAL(second.lastPathComponent, @"Report 2.mad", "the second alternative");
	[[NSFileManager defaultManager] removeItemAtURL:directory error:NULL];
}

static void testUniqueDirectoryURLUsesOneNumberingScheme(void) {
	NSURL *directory = scratchDirectory();
	NSURL *existing = [directory URLByAppendingPathComponent:@"Report.mad"];
	[[NSFileManager defaultManager] createFileAtPath:existing.path contents:[NSData data] attributes:nil];
	NSURL *unique = [MADURLFactory newURLWithUniqueFilenameForURL:existing];
	MAD_PASS_EQUAL(unique.lastPathComponent, @"Report 1.mad", "the unified space+one scheme");
	[[NSFileManager defaultManager] removeItemAtURL:directory error:NULL];
}

static void testReserveUniqueFileDoesNotOverwriteSiblingOrSentinel(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = scratchDirectory();
	NSURL *desired = [directory URLByAppendingPathComponent:@"Report.mad"];
	NSData *sentinel = [@"keep-sibling" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([sentinel writeToURL:desired options:NSDataWritingAtomic error:NULL], "sibling written");
	NSError *error = nil;
	NSURL *reserved = [MADURLFactory reserveUniqueFileURLForDesiredURL:desired error:&error];
	MAD_PASS(reserved != nil, "a reservation succeeds: %s", [[error description] UTF8String]);
	MAD_PASS_EQUAL(reserved.lastPathComponent, @"Report 1.mad", "the reserved name follows the suggestion scheme");
	BOOL isDirectory = NO;
	MAD_PASS([manager fileExistsAtPath:reserved.path isDirectory:&isDirectory] && !isDirectory,
			 "the reservation creates a regular file");
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:desired], sentinel, "the existing sibling is untouched");
	[manager removeItemAtURL:directory error:NULL];
}

static void testReserveUniqueDirectoryDoesNotOverwriteSibling(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = scratchDirectory();
	NSURL *desired = [directory URLByAppendingPathComponent:@"Folder"];
	MAD_PASS([manager createDirectoryAtURL:desired withIntermediateDirectories:NO attributes:nil error:NULL], "sibling dir");
	NSError *error = nil;
	NSURL *reserved = [MADURLFactory reserveUniqueDirectoryURLForDesiredURL:desired error:&error];
	MAD_PASS(reserved != nil, "a directory reservation succeeds: %s", [[error description] UTF8String]);
	MAD_PASS_EQUAL(reserved.lastPathComponent, @"Folder 1", "the reserved directory follows the scheme");
	BOOL isDirectory = NO;
	MAD_PASS([manager fileExistsAtPath:reserved.path isDirectory:&isDirectory] && isDirectory,
			 "the reservation creates a directory");
	MAD_PASS([manager fileExistsAtPath:desired.path isDirectory:&isDirectory] && isDirectory,
			 "the original sibling directory remains");
	[manager removeItemAtURL:directory error:NULL];
}

static void testConcurrentReservationsAreDistinct(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = scratchDirectory();
	NSURL *desired = [directory URLByAppendingPathComponent:@"Report.mad"];
	NSData *sentinel = [@"sentinel" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([sentinel writeToURL:desired options:NSDataWritingAtomic error:NULL], "sentinel written");
	const size_t workers = 8;
	NSMutableSet *paths = [NSMutableSet set];
	dispatch_queue_t queue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
	dispatch_group_t group = dispatch_group_create();
	for (size_t i = 0; i < workers; i++) {
		dispatch_group_async(group, queue, ^{
			NSURL *reserved = [MADURLFactory reserveUniqueFileURLForDesiredURL:desired error:NULL];
			if (reserved != nil) {
				@synchronized (paths) { [paths addObject:reserved.path]; }
			}
		});
	}
	dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
#if !OS_OBJECT_USE_OBJC
	dispatch_release(group);
#endif
	MAD_PASS(paths.count == workers, "all %zu concurrent reservations got distinct paths (%lu)",
			 workers, (unsigned long)paths.count);
	for (NSString *path in paths) {
		MAD_PASS([manager fileExistsAtPath:path], "the reserved path exists: %s", path.UTF8String);
	}
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:desired], sentinel, "the sentinel file was never overwritten");
	[manager removeItemAtURL:directory error:NULL];
}


static void testReserveExactFileCreatesOnceAndRefusesExisting(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = scratchDirectory();
	NSURL *desired = [directory URLByAppendingPathComponent:@"Exact.mad"];
	NSError *error = nil;
	NSURL *reserved = [MADURLFactory reserveFileURLForDesiredURL:desired error:&error];
	MAD_PASS(reserved != nil && [reserved.path isEqualToString:desired.path],
			 "an absent exact destination is reserved: %s", [[error description] UTF8String]);
	BOOL isDirectory = NO;
	MAD_PASS([manager fileExistsAtPath:desired.path isDirectory:&isDirectory] && !isDirectory,
			 "the exact reservation creates a regular file");
	NSData *sentinel = [@"exact-sentinel" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([sentinel writeToURL:desired options:NSDataWritingAtomic error:NULL], "sentinel written into reserved file");
	error = nil;
	NSURL *second = [MADURLFactory reserveFileURLForDesiredURL:desired error:&error];
	MAD_PASS(second == nil && error != nil &&
			 [error.domain isEqualToString:MADURLFactoryErrorDomain] &&
			 error.code == MADURLFactoryErrorAlreadyExists,
			 "an existing exact destination is refused with AlreadyExists: %s", [[error description] UTF8String]);
	MAD_PASS_EQUAL([NSData dataWithContentsOfURL:desired], sentinel, "the existing exact file sentinel is preserved");
	[manager removeItemAtURL:directory error:NULL];
}

static void testConcurrentExactReservationsOnlyOneSucceeds(void) {
	NSFileManager *manager = [NSFileManager defaultManager];
	NSURL *directory = scratchDirectory();
	NSURL *desired = [directory URLByAppendingPathComponent:@"Exact.mad"];
	const size_t workers = 8;
	__block NSInteger successes = 0;
	__block NSInteger alreadyExists = 0;
	dispatch_queue_t queue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
	dispatch_group_t group = dispatch_group_create();
	for (size_t i = 0; i < workers; i++) {
		dispatch_group_async(group, queue, ^{
			NSError *error = nil;
			NSURL *reserved = [MADURLFactory reserveFileURLForDesiredURL:desired error:&error];
			@synchronized (directory) {
				if (reserved != nil) successes++;
				else if ([error.domain isEqualToString:MADURLFactoryErrorDomain] &&
						 error.code == MADURLFactoryErrorAlreadyExists) alreadyExists++;
			}
		});
	}
	dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
#if !OS_OBJECT_USE_OBJC
	dispatch_release(group);
#endif
	MAD_PASS(successes == 1 && alreadyExists == (NSInteger)(workers - 1),
			 "exactly one exact reservation wins and all others refuse (%ld won, %ld existed)",
			 (long)successes, (long)alreadyExists);
	MAD_PASS([manager fileExistsAtPath:desired.path], "the winning exact file exists");
	[manager removeItemAtURL:directory error:NULL];
}

#pragma mark - Temporary-root predicate

static void testTemporaryRootPredicate(void) {
	NSURL *temporary = [MADURLFactory newURLLocalTemporaryDirectory];
	MAD_PASS([MADURLFactory isPathUnderTemporaryRoot:temporary.path], "the temporary root itself matches");
	NSURL *child = [temporary URLByAppendingPathComponent:@"mad-child-uuid" isDirectory:YES];
	MAD_PASS([MADURLFactory isPathUnderTemporaryRoot:child.path], "a child matches");
	MAD_PASS(![MADURLFactory isPathUnderTemporaryRoot:[temporary.path stringByAppendingString:@"-lookalike"]],
			 "a directory name with the prefix but not the separator does not match");
	MAD_PASS(![MADURLFactory isPathUnderTemporaryRoot:[NSHomeDirectory() stringByAppendingPathComponent:@"tmp"]],
			 "the legacy ~/tmp location is not a temporary root");
	MAD_PASS(![MADURLFactory isPathUnderTemporaryRoot:@"/"], "the root path does not match");
}

static void testTemporaryRootEnvIsolation(void) {
	NSURL *root = scratchDirectory();
	NSString *oldTmpdir = captureEnv(@"TMPDIR");
	NSString *oldTmp = captureEnv(@"TMP");
	NSString *oldTemp = captureEnv(@"TEMP");
	setEnv(@"TMPDIR", root.path);
	setEnv(@"TMP", root.path);
	setEnv(@"TEMP", root.path);
	NSURL *temporary = [MADURLFactory newURLLocalTemporaryDirectory];
	MAD_PASS_EQUAL(temporary.path.stringByStandardizingPath, root.path.stringByStandardizingPath,
				   "the isolated platform temporary root is used");
	MAD_PASS([MADURLFactory isPathUnderTemporaryRoot:[root.path stringByAppendingPathComponent:@"child"]],
			 "the predicate follows the isolated root");
	setEnv(@"TMPDIR", oldTmpdir);
	setEnv(@"TMP", oldTmp);
	setEnv(@"TEMP", oldTemp);
	[[NSFileManager defaultManager] removeItemAtPath:root.path error:NULL];
}

static void testTestOnlyRootOverridesAreHookGated(void) {
	NSURL *platformRoot = scratchDirectory();
	NSURL *overrideRoot = scratchDirectory();
	NSString *oldTmpdir = captureEnv(@"TMPDIR");
	NSString *oldTmp = captureEnv(@"TMP");
	NSString *oldTemp = captureEnv(@"TEMP");
	NSString *oldTempOverride = captureEnv(@"MAD_TEST_TEMP_ROOT");
	NSString *oldCacheOverride = captureEnv(@"MAD_TEST_CACHE_ROOT");
#if defined(_WIN32)
	NSString *oldPlatformCache = captureEnv(@"LOCALAPPDATA");
	setEnv(@"LOCALAPPDATA", platformRoot.path);
#else
	NSString *oldPlatformCache = captureEnv(@"XDG_CACHE_HOME");
	setEnv(@"XDG_CACHE_HOME", platformRoot.path);
#endif
	setEnv(@"TMPDIR", platformRoot.path);
	setEnv(@"TMP", platformRoot.path);
	setEnv(@"TEMP", platformRoot.path);
	setEnv(@"MAD_TEST_TEMP_ROOT", overrideRoot.path);
	setEnv(@"MAD_TEST_CACHE_ROOT", overrideRoot.path);
	NSURL *temporary = [MADURLFactory newURLLocalTemporaryDirectory];
	NSURL *cache = [MADURLFactory newURLForLocalCacheDirectory];
	NSURL *platformCache = platformCacheRootForBase(platformRoot);
#if defined(MAD_TEST_HOOKS) && MAD_TEST_HOOKS
	MAD_PASS_EQUAL(temporary.path.stringByStandardizingPath, overrideRoot.path.stringByStandardizingPath,
				   "the test-hooks build honors MAD_TEST_TEMP_ROOT");
	MAD_PASS_EQUAL(cache.path.stringByStandardizingPath, overrideRoot.path.stringByStandardizingPath,
				   "the test-hooks build honors MAD_TEST_CACHE_ROOT");
#else
	MAD_PASS_EQUAL(temporary.path.stringByStandardizingPath, platformRoot.path.stringByStandardizingPath,
				   "the default build ignores MAD_TEST_TEMP_ROOT");
	MAD_PASS_EQUAL(cache.path.stringByStandardizingPath, platformCache.path.stringByStandardizingPath,
				   "the default build ignores MAD_TEST_CACHE_ROOT");
#endif
	setEnv(@"TMPDIR", oldTmpdir);
	setEnv(@"TMP", oldTmp);
	setEnv(@"TEMP", oldTemp);
#if defined(_WIN32)
	setEnv(@"LOCALAPPDATA", oldPlatformCache);
#else
	setEnv(@"XDG_CACHE_HOME", oldPlatformCache);
#endif
	setEnv(@"MAD_TEST_TEMP_ROOT", oldTempOverride);
	setEnv(@"MAD_TEST_CACHE_ROOT", oldCacheOverride);
	[[NSFileManager defaultManager] removeItemAtPath:platformRoot.path error:NULL];
	[[NSFileManager defaultManager] removeItemAtPath:overrideRoot.path error:NULL];
}

MAD_TEST_MAIN("MADURLFactoryTests",
	MAD_TEST(testLocalTemporaryDirectoryUsesPlatformTemp),
	MAD_TEST(testLocalCacheDirectoryIsPlatformPolicy),
	MAD_TEST(testLinuxEnvironmentRoots),
	MAD_TEST(testPlatformCacheRootIsPureAndPreparable),
	MAD_TEST(testLocalDocumentsDirectory),
	MAD_TEST(testDocumentsDirectoryForGroupIdentifier),
	MAD_TEST(testCacheFilesDirectoryIsKeyedByFilenameHash),
	MAD_TEST(testThumbnailIsKeyedByFullDocumentIdentity),
	MAD_TEST(testThumbnailPreservesCaseDistinctions),
	MAD_TEST(testThumbnailChangesWithRenameOrCopy),
	MAD_TEST(testUniqueFilenameSuggestionWhenFree),
	MAD_TEST(testUniqueFilenameSuggestionSkipsExistingFiles),
	MAD_TEST(testUniqueDirectoryURLUsesOneNumberingScheme),
	MAD_TEST(testReserveUniqueFileDoesNotOverwriteSiblingOrSentinel),
	MAD_TEST(testReserveUniqueDirectoryDoesNotOverwriteSibling),
	MAD_TEST(testConcurrentReservationsAreDistinct),
	MAD_TEST(testReserveExactFileCreatesOnceAndRefusesExisting),
	MAD_TEST(testConcurrentExactReservationsOnlyOneSucceeds),
	MAD_TEST(testTemporaryRootPredicate),
	MAD_TEST(testTemporaryRootEnvIsolation),
	MAD_TEST(testTestOnlyRootOverridesAreHookGated));
