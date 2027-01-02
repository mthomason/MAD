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
#import <MADFoundation/MADFileSystemPath.h>
#include <stdlib.h>
#if defined(_WIN32)
#include <windows.h>
#else
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#endif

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


#pragma mark - Purpose-specific location and naming policy

static void testPurposeSpecificNamingPolicy(void) {
	NSURL *root = [MADURLFactory newURLLocalTemporaryDirectory];
	NSURL *dir = [MADURLFactory newURLForTemporaryDirectoryWithPurpose:@"Run_Test" identifier:@"ABC-123"];
	MAD_PASS(dir.isFileURL, "a file URL");
	MAD_PASS_EQUAL(dir.lastPathComponent, @"mad-run-test-ABC-123", "sanitized purpose and identifier");
	MAD_PASS_EQUAL(dir.URLByDeletingLastPathComponent.path.stringByStandardizingPath,
				   root.path.stringByStandardizingPath, "under the temporary root");
	MAD_PASS([MADURLFactory newURLForTemporaryDirectoryWithPurpose:@"" identifier:@"x"] == nil,
			 "an empty purpose is refused");
	MAD_PASS([MADURLFactory newURLForTemporaryDirectoryWithPurpose:@"ok" identifier:@"../x"] == nil,
			 "an identifier with a separator is refused");
	NSURL *file = [MADURLFactory newURLForTemporaryFileWithPurpose:@"layout-verify" identifier:@"ABC" pathExtension:@"json"];
	MAD_PASS_EQUAL(file.lastPathComponent, @"mad-layout-verify-ABC.json", "temporary file name");
	NSURL *apply = [MADURLFactory newURLForTemporaryFileWithPurpose:@"apply-work" identifier:@"XYZ" pathExtension:@"mad"];
	MAD_PASS_EQUAL(apply.lastPathComponent, @"mad-apply-work-XYZ.mad", "apply workspace file name");
	MAD_PASS_EQUAL([MADURLFactory temporaryWorkspaceDatabaseFileName], @"rows.sqlite3", "workspace database name");
	MAD_PASS_EQUAL([MADURLFactory verifiedTrustBundleFileName], @"ca.pem", "trust bundle file name");
	NSURL *session = [MADURLFactory newURLForSessionCacheDirectoryWithIdentifier:@"ABC"];
	MAD_PASS_EQUAL(session.lastPathComponent, @"mad-session-ABC", "session cache name");
	MAD_PASS([MADURLFactory isTemporarySessionCacheDirectoryURL:session], "session predicate accepts session dir");
	MAD_PASS([MADURLFactory isTemporarySessionCacheDirectoryURL:
			  [root URLByAppendingPathComponent:@"mad-mac-designer-ABC" isDirectory:YES]],
			 "session predicate accepts Mac Designer session dir");
	NSURL *snapshot = [MADURLFactory newURLForVerifiedSnapshotDirectoryWithIdentifier:@"abc"];
	MAD_PASS_EQUAL(snapshot.lastPathComponent, @"mad-verified-abc", "verified snapshot directory name");
	NSURL *trust = [MADURLFactory newURLForVerifiedTrustBundleDirectoryWithIdentifier:@"abc"];
	MAD_PASS_EQUAL(trust.lastPathComponent, @"mad-verified-ca-abc", "trust bundle directory name");
	MAD_PASS([MADURLFactory isVerifiedTrustBundleDirectoryURL:trust], "trust bundle predicate accepts its directory");
	MAD_PASS(![MADURLFactory isVerifiedTrustBundleDirectoryURL:snapshot], "trust bundle predicate refuses other dirs");
	MAD_PASS_EQUAL([MADURLFactory newURLForPDFPreviewFile].lastPathComponent, @"preview.pdf", "shared preview PDF");
	MAD_PASS_EQUAL([MADURLFactory macDesignerCacheSubdirectoryName], @"mac-designer", "Mac cache subdir");
	MAD_PASS_EQUAL([MADURLFactory layoutCacheFileNameWithIdentifier:42 side:@"ih" sizeText:@"{612, 792}" generation:nil],
				   @"42ih{612, 792}", "scratch layout cache name omits generation");
	MAD_PASS_EQUAL([MADURLFactory layoutCacheFileNameWithIdentifier:42 side:@"lh" sizeText:@"{612, 792}" generation:@"gen"],
				   @"42lh{612, 792}_gen", "shared layout cache name keeps generation");
	MAD_PASS_EQUAL([MADURLFactory layoutCacheVersionedFileNameWithBaseIdentifier:@"base" identityDigest:@"abc"],
				   @"base_v2_abc.madac", "versioned layout cache name");
	MAD_PASS_EQUAL([MADURLFactory layoutCacheLegacyFileNameWithBaseIdentifier:@"base"], @"base.madac",
				   "legacy layout cache name");
	MAD_PASS_EQUAL([MADURLFactory resultRowFileNameWithGeneration:@"g"], @"g.maddb", "result row name");
	MAD_PASS_EQUAL([MADURLFactory resultColumnMapFileNameWithGeneration:@"g"], @"g.mdcache", "result map name");
	MAD_PASS_EQUAL([MADURLFactory resultTelemetryFileNameWithGeneration:@"g"], @"g.telemetry.json", "telemetry name");
	NSArray<NSString *> *sidecars = [MADURLFactory resultDatabaseSidecarFileNamesWithGeneration:@"g"];
	MAD_PASS(sidecars.count == 3, "three SQLite sidecars");
	MAD_PASS_EQUAL(sidecars[0], @"g.maddb-journal", "journal sidecar");
	MAD_PASS_EQUAL(sidecars[2], @"g.maddb-shm", "shm sidecar");
	MAD_PASS_EQUAL([MADURLFactory composerScratchRowFileNameWithIdentifier:@"id"], @"id-composer.maddb", "composer scratch");
	MAD_PASS_EQUAL([MADURLFactory publicationManifestFileName], @"generation.json", "manifest name");
	MAD_PASS_EQUAL([MADURLFactory publicationFormatFileName], @"publication-format.json", "format marker name");
	MAD_PASS_EQUAL([MADURLFactory publicationLockFileName], @".publication.lock", "lock name");
	MAD_PASS_EQUAL([MADURLFactory publicationParameterKeyFileName], @".publication-param.key", "param key name");
	MAD_PASS_EQUAL([MADURLFactory publicationStageLeaseFileNameWithGeneration:@"g"], @".mad-stage-g", "stage lease name");
	MAD_PASS_EQUAL([MADURLFactory publicationPinFileNameWithGeneration:@"g" processIdentifier:12 owner:@"o"],
				   @".mad-serve-pin-g-12-o", "pin name");
	MAD_PASS_EQUAL([MADURLFactory publicationStableStagingFileNameWithGeneration:@"g" identifier:@"i"],
				   @".mad-stable-g-i.tmp", "stable staging name");
	MAD_PASS_EQUAL([MADURLFactory publicationReceiptStagingFileNameWithPublicationIdentifier:@"p" processIdentifier:7],
				   @".mad-receipt-p-7.tmp", "receipt staging name");
	MAD_PASS_EQUAL([MADURLFactory fileReservationStagingFileNameWithIdentifier:@"ABC"], @".mad-file-stage-ABC.tmp",
				   "reservation staging name");
	MAD_PASS_EQUAL([MADURLFactory privateStorageStagingFileNameWithIdentifier:@"ABC"], @".mad-private-abc.tmp",
				   "private staging name");
	MAD_PASS_EQUAL([MADURLFactory credentialIndexDirectoryName], @"credentials-v2", "credential index dir");
	MAD_PASS_EQUAL([MADURLFactory credentialIndexFileName], @"index.json", "credential index file");
	MAD_PASS_EQUAL([MADURLFactory credentialSecretFileNameForSourceName:@"MySQL.employees"], @"mad-MySQL-employees-v1",
				   "credential secret file name");
	MAD_PASS_EQUAL([MADURLFactory recoverySessionMetadataFileName], @"session.json", "recovery metadata name");
	MAD_PASS_EQUAL([MADURLFactory recoveryOwnerLockFileName], @".owner.lock", "recovery lock name");
	MAD_PASS_EQUAL([MADURLFactory recoveryCheckpointFileNameWithSequence:3], @"checkpoint-3.mad", "checkpoint name");
	MAD_PASS_EQUAL([MADURLFactory recoveryCheckpointStagingFileNameWithIdentifier:@"x"], @".checkpoint-x.mad", "checkpoint staging");
	MAD_PASS_EQUAL([MADURLFactory storeContentDirectoryName], @"StoreContent", "store content directory");
	MAD_PASS_EQUAL([MADURLFactory portableStoreFileName], @"store.sqlite", "portable store name");
	MAD_PASS_EQUAL([MADURLFactory documentMetadataFileName], @"meta.plist", "metadata name");
}

static void testStagingSiblingAndExportNamingPolicy(void) {
	NSURL *parent = [MADURLFactory newURLLocalTemporaryDirectory];
	NSURL *destination = [parent URLByAppendingPathComponent:@"Report.mad" isDirectory:NO];
	NSString *identifier = @"Token-1";
	struct { MADStagingSiblingPurpose purpose; const char *name; } cases[] = {
		{ MADStagingSiblingPurposeDocumentBuild, ".mad-build-Token-1.mad" },
		{ MADStagingSiblingPurposeDocumentApply, ".mad-apply-Token-1.mad" },
		{ MADStagingSiblingPurposeDocumentCreate, ".mad-create-Token-1.mad" },
		{ MADStagingSiblingPurposeDocumentLayout, ".mad-layout-Token-1.mad" },
		{ MADStagingSiblingPurposeDocumentSources, ".mad-sources-Token-1.mad" },
		{ MADStagingSiblingPurposeDocumentCompose, ".mad-compose-Token-1.mad" },
		{ MADStagingSiblingPurposeDocumentRun, ".mad-run-Token-1.part" },
		{ MADStagingSiblingPurposeExportProbe, ".mad-export-probe-Token-1" },
		{ MADStagingSiblingPurposePDFExport, ".mad-pdf-Token-1.part" },
		{ MADStagingSiblingPurposeAtomicWrite, ".mad-write-Token-1.tmp" },
	};
	for (size_t i = 0; i < sizeof(cases) / sizeof(cases[0]); i++) {
		NSURL *sibling = [MADURLFactory newStagingSiblingURLBesideURL:destination purpose:cases[i].purpose identifier:identifier];
		MAD_PASS(sibling != nil, "staging sibling exists");
		MAD_PASS_EQUAL(sibling.lastPathComponent, [NSString stringWithUTF8String:cases[i].name], "staging sibling name");
	}
	MAD_PASS([MADURLFactory newStagingSiblingURLBesideURL:destination
												  purpose:(MADStagingSiblingPurpose)999
											   identifier:@"x"] == nil, "unknown purpose refused");
	NSURL *directoryURL = [NSURL fileURLWithPath:@"/tmp/archive-parent" isDirectory:YES];
	MAD_PASS_EQUAL([MADURLFactory newArchiveExtractionStagingURLInDirectory:directoryURL identifier:@"ABC"].lastPathComponent,
				   @".mex-abc", "archive extraction staging dir");
	MAD_PASS_EQUAL([MADURLFactory newArchiveBodyStagingURLInDirectory:directoryURL identifier:@"ABC"].lastPathComponent,
				   @".madb-abc", "archive body staging");
	MAD_PASS_EQUAL([MADURLFactory newArchiveOutputStagingURLInDirectory:directoryURL identifier:@"ABC"].lastPathComponent,
				   @".mads-abc", "archive output staging");
	MAD_PASS_EQUAL([MADURLFactory newArchiveBackupStagingURLInDirectory:directoryURL identifier:@"ABC"].lastPathComponent,
				   @".mbk-abc", "archive backup staging");

	NSString *name = [MADURLFactory exportStagingFileNameWithIdentifier:@"0123456789abcdef"
													   processIdentifier:1234
														processStartToken:@"ABCDEF0123456789"];
	MAD_PASS_EQUAL(name, @".mad-export-1234-abcdef01-0123456789abcdef.part", "compact export staging name");
	MAD_PASS(name.length <= 50, "compact export staging name is short");
	long long pid = 0;
	NSString *token = nil;
	MAD_PASS([MADURLFactory parseExportStagingFileName:name processIdentifier:&pid processStartToken:&token],
			 "compact export name parses");
	MAD_PASS(pid == 1234, "parsed pid");
	MAD_PASS_EQUAL(token, @"abcdef01", "parsed compact start-token prefix");
	NSString *legacy = @".mad-export-12345678-1234-5678-9abc-def012345678-4321-0123456789abcdef.part";
	pid = 0; token = nil;
	MAD_PASS([MADURLFactory parseExportStagingFileName:legacy processIdentifier:&pid processStartToken:&token],
			 "historical export name still parses");
	MAD_PASS(pid == 4321, "legacy parsed pid");
	MAD_PASS_EQUAL(token, @"0123456789abcdef", "legacy parsed full token");
	MAD_PASS(![MADURLFactory parseExportStagingFileName:@".mad-export-unrelated.part" processIdentifier:&pid processStartToken:&token],
			 "unrelated sentinel is not an owned staging name");
	MAD_PASS(![MADURLFactory parseExportStagingFileName:@".mad-pdf-unrelated.part" processIdentifier:&pid processStartToken:&token],
			 "PDF sentinel is not an export staging name");
}

static void testFileSystemPathBoundaryAndOperations(void) {
	NSURL *rootURL = [MADURLFactory newURLLocalTemporaryDirectory];
	NSURL *root = [rootURL URLByAppendingPathComponent:[[NSUUID UUID] UUIDString] isDirectory:YES];
	MAD_PASS_EQUAL(MADFileSystemNativePath(@"/tmp/short/path"), @"/tmp/short/path", "POSIX native path is identity");
	MAD_PASS_EQUAL(MADFileSystemLogicalPath(@"relative/path"), @"relative/path", "POSIX logical path is identity");
#if defined(_WIN32)
	NSString *tail = @"";
	for (int i = 0; i < 8; i++) tail = [tail stringByAppendingString:@"\\segment with space ü 日本 0123456789"];
	NSString *longNormal = [@"C:" stringByAppendingString:tail];
	longNormal = [longNormal stringByAppendingString:@"\\file.txt"];
	NSString *native = MADFileSystemNativePath(longNormal);
	MAD_PASS([native hasPrefix:@"\\\\?\\"], "long normal path converts to extended form");
	MAD_PASS_EQUAL(MADFileSystemLogicalPath(native), [longNormal copy], "logical conversion strips extended prefix");
	MAD_PASS_EQUAL(MADFileSystemNativePath(native), native, "already-extended path is not prefixed twice");
	MAD_PASS_EQUAL(MADFileSystemNativePath(@"C:\\short\\file.txt"), @"C:\\short\\file.txt", "short absolute path stays ordinary");
	MAD_PASS_EQUAL(MADFileSystemNativePath(@"\\\\.\\PhysicalDrive0"), @"\\\\.\\PhysicalDrive0", "device path is untouched");
	NSString *unc = [[@"\\\\server\\share" stringByAppendingString:tail] stringByAppendingString:@"\\file.txt"];
	NSString *uncNative = MADFileSystemNativePath(unc);
	MAD_PASS([uncNative hasPrefix:@"\\\\?\\UNC\\server\\share\\"], "long UNC path converts with UNC extended prefix");
	MAD_PASS_EQUAL(MADFileSystemLogicalPath(uncNative), unc, "UNC extended prefix converts back to UNC");
	NSString *relativeLong = [tail substringFromIndex:1];
	MAD_PASS([MADFileSystemNativePath(relativeLong) hasPrefix:@"\\\\?\\"], "long relative path resolves to an extended absolute path");
	wchar_t *wide = MADWinLongPathCopy(longNormal);
	MAD_PASS(wide != NULL, "wide conversion accepts long path");
	free(wide);
#endif
	// Long deep path operations through the boundary wrappers.
	NSMutableString *deep = [root.path mutableCopy];
	for (int i = 0; i < 8; i++) {
		[deep appendString:@"/"];
		[deep appendString:@"segment with space ü 日本 😀 0123456789"];
	}
	MAD_PASS(deep.length > 300, "fixture path is longer than MAX_PATH");
	NSError *error = nil;
	MAD_PASS(MADFileSystemCreateDirectoryAtPath(deep, YES, nil, &error), "create deep directory tree");
	BOOL isDirectory = NO;
	MAD_PASS(MADFileSystemPathExists(deep, &isDirectory) && isDirectory, "deep directory exists and is a directory");
	NSString *file = [deep stringByAppendingPathComponent:@"data ü 日本.txt"];
	NSData *data = [@"hello-long-path" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS(MADFileSystemWriteDataToPath(file, data, &error), "write file at deep path");
	MAD_PASS(MADFileSystemPathIsWritable(file), "existing deep file is writable");
	MAD_PASS(!MADFileSystemPathIsWritable([deep stringByAppendingPathComponent:@"missing.bin"]), "missing file is not writable");
	NSData *read = MADFileSystemReadDataAtPath(file, &error);
	MAD_PASS(read != nil && [read isEqualToData:data], "read file at deep path");
	NSDictionary<NSString *, id> *attributes = MADFileSystemAttributesAtPath(file);
	MAD_PASS([attributes[NSFileSize] unsignedLongLongValue] == (unsigned long long)data.length, "attributes at deep path");
	NSArray<NSString *> *names = MADFileSystemContentsOfDirectoryAtPath(deep, &error);
	MAD_PASS(names != nil && [names containsObject:@"data ü 日本.txt"], "list deep directory");
	NSArray<NSString *> *subpaths = MADFileSystemSubpathsAtPath(deep);
	MAD_PASS(subpaths != nil && subpaths.count == 1 && [subpaths.firstObject.pathExtension isEqualToString:@"txt"], "recursive subpaths at deep path");
	NSData *replacement = [@"replacement" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS(MADFileSystemWriteDataAtomicallyToPath(file, replacement, &error), "atomic replace at deep path");
	MAD_PASS([MADFileSystemReadDataAtPath(file, NULL) isEqualToData:replacement], "atomic replacement contents");
	NSString *second = [deep stringByAppendingPathComponent:@"second.txt"];
	MAD_PASS(MADFileSystemCreateEmptyFileAtPath(second), "create empty file at deep path");
	MAD_PASS(MADFileSystemReplaceFileAtomicallyFromPath(file, second, &error), "replace file at deep path");
	MAD_PASS([MADFileSystemReadDataAtPath(second, NULL) isEqualToData:replacement], "replaced file contents");
	MAD_PASS(!MADFileSystemPathExists(file, NULL), "source moved away");
	NSString *exclusiveSource = [deep stringByAppendingPathComponent:@"exclusive-src.bin"];
	NSString *exclusiveDest = [deep stringByAppendingPathComponent:@"exclusive-dst.bin"];
	NSData *exclusivePayload = [@"exclusive payload" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS(MADFileSystemWriteDataToPath(exclusiveSource, exclusivePayload, &error), "write exclusive publish source");
	MAD_PASS(MADFileSystemPublishFileExclusivelyFromPath(exclusiveSource, exclusiveDest, &error), "exclusive publish to new destination");
	MAD_PASS(!MADFileSystemPathExists(exclusiveSource, NULL) && [MADFileSystemReadDataAtPath(exclusiveDest, NULL) isEqualToData:exclusivePayload],
			 "exclusive publish moved source and preserved bytes");
	NSString *exclusiveSecond = [deep stringByAppendingPathComponent:@"exclusive-second.bin"];
	NSData *exclusiveOther = [@"other payload" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS(MADFileSystemWriteDataToPath(exclusiveSecond, exclusiveOther, &error), "write second exclusive source");
	NSError *publishError = nil;
	MAD_PASS(!MADFileSystemPublishFileExclusivelyFromPath(exclusiveSecond, exclusiveDest, &publishError),
			 "exclusive publish refuses existing destination");
	MAD_PASS(publishError.code == 516, "exclusive publish reports file-exists code");
	MAD_PASS([MADFileSystemReadDataAtPath(exclusiveSecond, NULL) isEqualToData:exclusiveOther] &&
			 [MADFileSystemReadDataAtPath(exclusiveDest, NULL) isEqualToData:exclusivePayload],
			 "refused exclusive publish preserves both paths");
	MAD_PASS(MADFileSystemRemoveItemAtPath(deep, &error), "remove deep directory tree");
	MAD_PASS(!MADFileSystemPathExists(deep, NULL), "deep directory removed");
	[[NSFileManager defaultManager] removeItemAtPath:root.path error:NULL];
}


static NSArray<NSString *> *madWriteStagingNames(NSString *directory) {
	NSArray<NSString *> *names = MADFileSystemContentsOfDirectoryAtPath(directory, NULL) ?: @[];
	NSMutableArray<NSString *> *staging = [NSMutableArray array];
	for (NSString *name in names) {
		if ([name hasPrefix:@".mad-write-"]) [staging addObject:name];
	}
	return staging;
}

static void testAtomicWritePrivacyCleanupAndReplacement(void) {
	NSFileManager *fm = [NSFileManager defaultManager];
	NSURL *dir = scratchDirectory();
	NSString *dest = [dir.path stringByAppendingPathComponent:@"destination.bin"];
	(void)dest;
	NSString *destDir = [dir.path stringByAppendingPathComponent:@"destination-dir"];
	NSData *sentinel = [@"sentinel-bytes" dataUsingEncoding:NSUTF8StringEncoding];
	NSData *replacement = [@"new-bytes" dataUsingEncoding:NSUTF8StringEncoding];
	NSError *error = nil;
#if defined(_WIN32)
	MAD_PASS(MADFileSystemWriteDataToPath(dest, sentinel, &error), "write sentinel for locked destination");
	wchar_t *wideDest = MADWinLongPathCopy(dest);
	HANDLE lock = wideDest != NULL ? CreateFileW(wideDest, GENERIC_READ, FILE_SHARE_READ, NULL,
												OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, NULL) : INVALID_HANDLE_VALUE;
	free(wideDest);
	MAD_PASS(lock != INVALID_HANDLE_VALUE, "lock destination without write/delete sharing");
	error = nil;
	MAD_PASS(!MADFileSystemWriteDataAtomicallyToPath(dest, replacement, &error),
			 "atomic write to locked destination fails");
	MAD_PASS(error != nil, "failed atomic write reports an error");
	CloseHandle(lock);
	MAD_PASS([MADFileSystemReadDataAtPath(dest, NULL) isEqualToData:sentinel],
			 "failed Windows replacement preserves destination sentinel");
	MAD_PASS(madWriteStagingNames(dir.path).count == 0,
			 "failed Windows replacement removes its owned .mad-write staging file");
	error = nil;
	MAD_PASS(MADFileSystemWriteDataAtomicallyToPath(dest, replacement, &error),
			 "retry after unlocking succeeds");
	MAD_PASS([MADFileSystemReadDataAtPath(dest, NULL) isEqualToData:replacement],
			 "retry publishes replacement bytes");
#else
	MAD_PASS([fm createDirectoryAtPath:destDir withIntermediateDirectories:YES attributes:nil error:NULL],
			 "create a non-file destination for failed replacement");
	NSString *inside = [destDir stringByAppendingPathComponent:@"sentinel.txt"];
	MAD_PASS(MADFileSystemWriteDataToPath(inside, sentinel, &error), "write sentinel inside destination directory");
	error = nil;
	MAD_PASS(!MADFileSystemWriteDataAtomicallyToPath(destDir, replacement, &error),
			 "atomic write to a directory destination fails");
	MAD_PASS(error != nil, "failed POSIX replacement reports an error");
	MAD_PASS([MADFileSystemReadDataAtPath(inside, NULL) isEqualToData:sentinel],
			 "failed POSIX replacement preserves existing directory content");
	MAD_PASS(madWriteStagingNames(dir.path).count == 0,
			 "failed POSIX replacement removes its owned .mad-write staging file");

	// Permission contract across restrictive and permissive umasks.
	mode_t savedMask = umask(0000);
	NSString *ordinaryNew = [dir.path stringByAppendingPathComponent:@"ordinary-new.bin"];
	NSString *privateNew = [dir.path stringByAppendingPathComponent:@"private-new.bin"];
	// Compare against a direct open with the same creation mode and umask so
	// a mount/filesystem that itself masks permissions is not mistaken for a
	// policy failure (normal filesystems produce 0666 under umask 000).
	NSString *controlPath = [dir.path stringByAppendingPathComponent:@"mode-control.bin"];
	int controlFD = open(controlPath.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL, 0666);
	struct stat controlStat;
	mode_t controlMode = 0;
	if (controlFD >= 0) close(controlFD);
	if (lstat(controlPath.fileSystemRepresentation, &controlStat) == 0) controlMode = controlStat.st_mode & 0777;
	unlink(controlPath.fileSystemRepresentation);
	error = nil;
	MAD_PASS(MADFileSystemWriteDataAtomicallyToPath(ordinaryNew, replacement, &error),
			 "ordinary new write under umask 000 succeeds");
	struct stat st;
	MAD_PASS(lstat(ordinaryNew.fileSystemRepresentation, &st) == 0 &&
			 (st.st_mode & 0777) == controlMode, "ordinary new file honors umask 000 (direct open mode %03o)",
			 (unsigned)controlMode);
	MAD_PASS(MADFileSystemWriteDataAtomicallyToPathWithPrivacy(privateNew, replacement,
															 MADFileSystemWritePrivacyOwnerOnly, &error),
			 "private new write under umask 000 succeeds");
	MAD_PASS(lstat(privateNew.fileSystemRepresentation, &st) == 0 &&
			 (st.st_mode & 0777) == 0600, "private new file is 0600 regardless of umask 000");

	NSString *ordinaryExisting = [dir.path stringByAppendingPathComponent:@"ordinary-existing.bin"];
	MAD_PASS(MADFileSystemWriteDataToPath(ordinaryExisting, sentinel, &error), "write ordinary existing sentinel");
	MAD_PASS(chmod(ordinaryExisting.fileSystemRepresentation, 0600) == 0, "set existing ordinary mode 0600");
	umask(0022);
	MAD_PASS(MADFileSystemWriteDataAtomicallyToPath(ordinaryExisting, replacement, &error),
			 "ordinary replace existing succeeds");
	MAD_PASS(lstat(ordinaryExisting.fileSystemRepresentation, &st) == 0 &&
			 (st.st_mode & 0777) == 0600, "ordinary replacement preserves existing 0600 mode");
	MAD_PASS(chmod(ordinaryExisting.fileSystemRepresentation, 0666) == 0, "set existing ordinary mode 0666");
	umask(0077);
	MAD_PASS(MADFileSystemWriteDataAtomicallyToPath(ordinaryExisting, sentinel, &error),
			 "ordinary replace existing under umask 077 succeeds");
	MAD_PASS(lstat(ordinaryExisting.fileSystemRepresentation, &st) == 0 &&
			 (st.st_mode & 0777) == 0666, "ordinary replacement preserves existing 0666 mode");
	MAD_PASS(chmod(ordinaryExisting.fileSystemRepresentation, 07777) == 0, "set existing ordinary special mode 07777");
	umask(0077);
	MAD_PASS(MADFileSystemWriteDataAtomicallyToPath(ordinaryExisting, replacement, &error),
			 "ordinary replace existing special mode succeeds");
	MAD_PASS(lstat(ordinaryExisting.fileSystemRepresentation, &st) == 0 &&
			 (st.st_mode & 07777) == 0777,
			 "ordinary replacement preserves access permissions through 0777 and discards special bits (got %04o)",
			 (unsigned)(st.st_mode & 07777));
	MAD_PASS(chmod(ordinaryExisting.fileSystemRepresentation, 04700) == 0, "set existing ordinary restrictive special mode 04700");
	MAD_PASS(MADFileSystemWriteDataAtomicallyToPath(ordinaryExisting, sentinel, &error),
			 "ordinary replace existing restrictive special mode succeeds");
	MAD_PASS(lstat(ordinaryExisting.fileSystemRepresentation, &st) == 0 &&
			 (st.st_mode & 07777) == 0700,
			 "ordinary replacement keeps restrictive access permissions and discards special bits (got %04o)",
			 (unsigned)(st.st_mode & 07777));
	MAD_PASS(chmod(ordinaryExisting.fileSystemRepresentation, 0666) == 0, "restore existing ordinary mode 0666");
	umask(0000);
	MAD_PASS(MADFileSystemWriteDataAtomicallyToPathWithPrivacy(ordinaryExisting, replacement,
															 MADFileSystemWritePrivacyOwnerOnly, &error),
			 "private replace existing succeeds");
	MAD_PASS(lstat(ordinaryExisting.fileSystemRepresentation, &st) == 0 &&
			 (st.st_mode & 0777) == 0600, "private replacement establishes 0600 over a wider existing mode");
	umask(0077);
	NSString *privateRestrictive = [dir.path stringByAppendingPathComponent:@"private-restrictive.bin"];
	MAD_PASS(MADFileSystemWriteDataAtomicallyToPathWithPrivacy(privateRestrictive, replacement,
															 MADFileSystemWritePrivacyOwnerOnly, &error),
			 "private write under umask 077 succeeds");
	MAD_PASS(lstat(privateRestrictive.fileSystemRepresentation, &st) == 0 &&
			 (st.st_mode & 0777) == 0600, "private file is 0600 under restrictive umask");
	umask(savedMask);
	MAD_PASS(madWriteStagingNames(dir.path).count == 0, "successful writes leave no staging files");
#endif
#if defined(MAD_TEST_HOOKS) && MAD_TEST_HOOKS
	// A replacement at the staging pathname is preserved, never unlinked.
	NSString *hookDest = [dir.path stringByAppendingPathComponent:@"hook-destination.bin"];
	NSString *hookReplacement = [dir.path stringByAppendingPathComponent:@"hook-replacement.bin"];
	MAD_PASS(MADFileSystemWriteDataToPath(hookReplacement, [@"intervening replacement" dataUsingEncoding:NSUTF8StringEncoding], &error),
			 "write staging replacement fixture");
	setEnv(@"MAD_TEST_ATOMIC_REPLACE_STAGING", hookReplacement);
	error = nil;
	MAD_PASS(!MADFileSystemWriteDataAtomicallyToPath(hookDest, replacement, &error),
			 "atomic write fails when its staging pathname is replaced");
	setEnv(@"MAD_TEST_ATOMIC_REPLACE_STAGING", nil);
	NSArray<NSString *> *replacedStaging = madWriteStagingNames(dir.path);
	MAD_PASS(replacedStaging.count == 1, "intervening staging replacement is preserved (%lu)",
			 (unsigned long)replacedStaging.count);
	if (replacedStaging.count == 1) {
		NSString *preserved = [dir.path stringByAppendingPathComponent:replacedStaging.firstObject];
		MAD_PASS([MADFileSystemReadDataAtPath(preserved, NULL) isEqualToData:
				  [@"intervening replacement" dataUsingEncoding:NSUTF8StringEncoding]],
				 "preserved staging replacement keeps its bytes");
		MAD_PASS([fm removeItemAtPath:preserved error:NULL], "remove preserved hook fixture");
	}
	MAD_PASS(!MADFileSystemPathExists(hookDest, NULL), "failed atomic write leaves destination absent");
#if !defined(_WIN32)
	NSString *chmodDest = [dir.path stringByAppendingPathComponent:@"private-chmod-failure.bin"];
	setEnv(@"MAD_TEST_PRIVATE_FCHMOD_FAIL", @"1");
	error = nil;
	MAD_PASS(!MADFileSystemWriteDataAtomicallyToPathWithPrivacy(chmodDest, replacement,
															 MADFileSystemWritePrivacyOwnerOnly, &error),
			 "private write fails closed when permissions cannot be established");
	setEnv(@"MAD_TEST_PRIVATE_FCHMOD_FAIL", nil);
	MAD_PASS(error != nil, "private chmod failure reports an error");
	MAD_PASS(!MADFileSystemPathExists(chmodDest, NULL), "private chmod failure publishes nothing");
	MAD_PASS(madWriteStagingNames(dir.path).count == 0, "private chmod failure removes its staging file");
#endif
#endif
	[fm removeItemAtPath:dir.path error:NULL];
}

static void testExclusivePublishOwnershipAndConcurrency(void) {
	NSFileManager *fm = [NSFileManager defaultManager];
	NSURL *dir = scratchDirectory();
	NSData *sentinel = [@"sentinel" dataUsingEncoding:NSUTF8StringEncoding];
	NSString *dest = [dir.path stringByAppendingPathComponent:@"shared-destination.bin"];
	NSData *payload = [@"fallback payload" dataUsingEncoding:NSUTF8StringEncoding];
#if !defined(_WIN32)
	setEnv(@"MAD_TEST_EXCLUSIVE_FALLBACK", @"1");
	NSString *fallbackSource = [dir.path stringByAppendingPathComponent:@"fallback-src.bin"];
	NSString *fallbackDest = [dir.path stringByAppendingPathComponent:@"fallback-dst.bin"];
	NSError *error = nil;
	MAD_PASS(MADFileSystemWriteDataToPath(fallbackSource, payload, &error), "write fallback source");
	MAD_PASS(MADFileSystemPublishFileExclusivelyFromPath(fallbackSource, fallbackDest, &error),
			 "exclusive publish succeeds through the link/unlink fallback");
	MAD_PASS(!MADFileSystemPathExists(fallbackSource, NULL) &&
			 [MADFileSystemReadDataAtPath(fallbackDest, NULL) isEqualToData:payload],
			 "fallback publish moves source and preserves bytes");
#if defined(MAD_TEST_HOOKS) && MAD_TEST_HOOKS
	NSString *failedSource = [dir.path stringByAppendingPathComponent:@"failed-unlink-src.bin"];
	NSString *failedDest = [dir.path stringByAppendingPathComponent:@"failed-unlink-dst.bin"];
	MAD_PASS(MADFileSystemWriteDataToPath(failedSource, payload, &error), "write failed-unlink source");
	setEnv(@"MAD_TEST_EXCLUSIVE_FALLBACK_FAIL_SOURCE_UNLINK", @"1");
	error = nil;
	MAD_PASS(!MADFileSystemPublishFileExclusivelyFromPath(failedSource, failedDest, &error),
			 "exclusive publish fails when source unlink fails");
	setEnv(@"MAD_TEST_EXCLUSIVE_FALLBACK_FAIL_SOURCE_UNLINK", nil);
	MAD_PASS(error != nil, "failed source unlink reports an error");
	MAD_PASS([MADFileSystemReadDataAtPath(failedSource, NULL) isEqualToData:payload],
			 "failed source unlink preserves the source");
	MAD_PASS(!MADFileSystemPathExists(failedDest, NULL),
			 "failed source unlink rolls back only its own destination hard link");

	NSString *replaceSource = [dir.path stringByAppendingPathComponent:@"replace-src.bin"];
	NSString *replaceDest = [dir.path stringByAppendingPathComponent:@"replace-dst.bin"];
	NSString *replacementFixture = [dir.path stringByAppendingPathComponent:@"intervening-replacement.bin"];
	NSData *intervening = [@"intervening destination replacement" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS(MADFileSystemWriteDataToPath(replaceSource, payload, &error), "write replacement source");
	MAD_PASS(MADFileSystemWriteDataToPath(replacementFixture, intervening, &error), "write intervening replacement");
	setEnv(@"MAD_TEST_EXCLUSIVE_FALLBACK_FAIL_SOURCE_UNLINK", @"1");
	setEnv(@"MAD_TEST_EXCLUSIVE_FALLBACK_REPLACE_DEST", @"1");
	setEnv(@"MAD_TEST_EXCLUSIVE_FALLBACK_REPLACEMENT", replacementFixture);
	error = nil;
	MAD_PASS(!MADFileSystemPublishFileExclusivelyFromPath(replaceSource, replaceDest, &error),
			 "exclusive publish reports failure when source unlink fails after destination replacement");
	setEnv(@"MAD_TEST_EXCLUSIVE_FALLBACK_FAIL_SOURCE_UNLINK", nil);
	setEnv(@"MAD_TEST_EXCLUSIVE_FALLBACK_REPLACE_DEST", nil);
	setEnv(@"MAD_TEST_EXCLUSIVE_FALLBACK_REPLACEMENT", nil);
	MAD_PASS([MADFileSystemReadDataAtPath(replaceSource, NULL) isEqualToData:payload],
			 "source remains after failed destination replacement rollback");
	MAD_PASS([MADFileSystemReadDataAtPath(replaceDest, NULL) isEqualToData:intervening],
			 "intervening destination replacement is preserved, not unlinked");
#endif
	setEnv(@"MAD_TEST_EXCLUSIVE_FALLBACK", nil);
#endif
	// Concurrent publishers: exactly one exclusive winner, no replaced output.
	const size_t workers = 8;
	__block NSInteger wins = 0;
	__block NSInteger conflicts = 0;
	__block NSInteger unexpected = 0;
	dispatch_queue_t queue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
	dispatch_group_t group = dispatch_group_create();
	for (size_t i = 0; i < workers; i++) {
		dispatch_group_async(group, queue, ^{
			NSString *source = [dir.path stringByAppendingPathComponent:
				[NSString stringWithFormat:@"publisher-%zu.bin", i]];
			NSData *payloadData = [[NSString stringWithFormat:@"publisher-%zu-payload", i] dataUsingEncoding:NSUTF8StringEncoding];
			NSError *workerError = nil;
			BOOL written = MADFileSystemWriteDataToPath(source, payloadData, &workerError);
			BOOL published = written && MADFileSystemPublishFileExclusivelyFromPath(source, dest, &workerError);
			@synchronized (dir) {
				if (published) wins++;
				else if (workerError != nil && workerError.code == 516) conflicts++;
				else unexpected++;
			}
		});
	}
	dispatch_group_wait(group, DISPATCH_TIME_FOREVER);
#if !OS_OBJECT_USE_OBJC
	dispatch_release(group);
#endif
	MAD_PASS(wins == 1 && conflicts == (NSInteger)(workers - 1) && unexpected == 0,
			 "exactly one concurrent exclusive publisher wins (%ld won, %ld conflicts, %ld unexpected)",
			 (long)wins, (long)conflicts, (long)unexpected);
	NSData *published = MADFileSystemReadDataAtPath(dest, NULL);
	MAD_PASS(published != nil && [published isEqualToData:sentinel] == NO,
			 "published destination contains one complete publisher payload");
	// A failed exclusive publication never deletes the losing source.
	NSString *secondSource = [dir.path stringByAppendingPathComponent:@"second-publish-src.bin"];
	NSError *secondError = nil;
	MAD_PASS(MADFileSystemWriteDataToPath(secondSource, payload, &secondError), "write losing source");
	MAD_PASS(!MADFileSystemPublishFileExclusivelyFromPath(secondSource, dest, &secondError),
			 "exclusive publish refuses the existing winner");
	MAD_PASS(secondError.code == 516 && [MADFileSystemReadDataAtPath(secondSource, NULL) isEqualToData:payload],
			 "refused publisher preserves its source and reports conflict");
	// Owned staging cleanup: removal deletes our file, replacement is preserved.
	NSString *ownedPath = [dir.path stringByAppendingPathComponent:@"owned-staging.tmp"];
	MADFileSystemOwnedFile *owned = [MADFileSystemOwnedFile createExclusiveEmptyFileAtPath:ownedPath
																				 privacy:MADFileSystemWritePrivacyOrdinary
																				   error:&secondError];
	MAD_PASS(owned != nil, "owned staging file created exclusively");
	NSError *duplicateError = nil;
	MAD_PASS([MADFileSystemOwnedFile createExclusiveEmptyFileAtPath:ownedPath
															 privacy:MADFileSystemWritePrivacyOrdinary
															   error:&duplicateError] == nil &&
			 duplicateError.code == 516, "owned exclusive creation refuses existing path");
	MAD_PASS([owned removeOwnedFileWithError:&secondError], "owned staging remove deletes its own file");
	MAD_PASS(!MADFileSystemPathExists(ownedPath, NULL), "owned staging path removed");
	MAD_PASS([owned removeOwnedFileWithError:&secondError], "owned staging remove is idempotent");
	// Detached reservation cleanup: unchanged file is removed, replacement is preserved.
	MADFileSystemOwnedFile *detachedCleanup = [MADFileSystemOwnedFile createExclusiveEmptyFileAtPath:ownedPath
																							  privacy:MADFileSystemWritePrivacyOrdinary
																								error:&secondError];
	MAD_PASS(detachedCleanup != nil, "detached owned staging created");
	[detachedCleanup releaseHandlePreservingOwnership];
	MAD_PASS([detachedCleanup removeOwnedFileWithError:&secondError] &&
			 !MADFileSystemPathExists(ownedPath, NULL),
			 "detached owned staging cleanup removes the unchanged reservation file");
	MADFileSystemOwnedFile *replacedOwned = [MADFileSystemOwnedFile createExclusiveEmptyFileAtPath:ownedPath
																						  privacy:MADFileSystemWritePrivacyOrdinary
																							error:&secondError];
	MAD_PASS(replacedOwned != nil, "replacement owned staging created");
	[replacedOwned releaseHandlePreservingOwnership];
	NSString *interveningPath = [dir.path stringByAppendingPathComponent:@"owned-intervening.bin"];
	NSData *interveningData = [@"owned intervening replacement" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS(MADFileSystemWriteDataToPath(interveningPath, interveningData, &secondError), "write owned replacement fixture");
#if defined(_WIN32)
	wchar_t *wideFrom = MADWinLongPathCopy(interveningPath);
	wchar_t *wideTo = MADWinLongPathCopy(ownedPath);
	BOOL replacedPath = wideFrom != NULL && wideTo != NULL &&
		MoveFileExW(wideFrom, wideTo, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
	free(wideFrom); free(wideTo);
#else
	BOOL replacedPath = rename(interveningPath.fileSystemRepresentation, ownedPath.fileSystemRepresentation) == 0;
#endif
	MAD_PASS(replacedPath, "replace owned staging pathname with intervening object");
	secondError = nil;
	MAD_PASS(![replacedOwned removeOwnedFileWithError:&secondError],
			 "owned staging removal refuses a replaced pathname");
	MAD_PASS(secondError != nil, "owned staging replacement reports an error");
	MAD_PASS([MADFileSystemReadDataAtPath(ownedPath, NULL) isEqualToData:interveningData],
			 "owned staging replacement bytes are preserved");
	[replacedOwned close];
	MAD_PASS([fm removeItemAtPath:dir.path error:NULL], "remove test directory");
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
	MAD_TEST(testTestOnlyRootOverridesAreHookGated),
	MAD_TEST(testPurposeSpecificNamingPolicy),
	MAD_TEST(testStagingSiblingAndExportNamingPolicy),
	MAD_TEST(testFileSystemPathBoundaryAndOperations),
	MAD_TEST(testAtomicWritePrivacyCleanupAndReplacement),
	MAD_TEST(testExclusivePublishOwnershipAndConcurrency));
