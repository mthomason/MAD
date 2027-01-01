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
#import <MADFoundation/MADPrivateStorage.h>
#include <fcntl.h>
#include <string.h>
#include <sys/stat.h>
#include <stdlib.h>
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


#pragma mark - BUG-107: OWNER RIGHTS and the Windows DACL inspection policy

#if defined(_WIN32)
#include <aclapi.h>
#include <sddl.h>
#import <MADFoundation/MADWindowsSecurity.h>

static NSData *MADCompatSDDLData(NSString *sddl) {
	NSData *data = [sddl dataUsingEncoding:NSUTF16LittleEndianStringEncoding];
	return data;
}

static BOOL MADCompatApplyDACL(NSString *path, NSString *sddl, BOOL protect) {
	wchar_t *widePath = MADCompatPathCopyWideUTF8(path.UTF8String);
	NSData *sddlData = MADCompatSDDLData(sddl);
	if (widePath == NULL || sddlData == nil) { free(widePath); return NO; }
	wchar_t *wideSDDL = calloc(sddlData.length / 2 + 2, sizeof(wchar_t));
	if (wideSDDL == NULL) { free(widePath); return NO; }
	memcpy(wideSDDL, sddlData.bytes, sddlData.length);
	PSECURITY_DESCRIPTOR descriptor = NULL;
	BOOL converted = ConvertStringSecurityDescriptorToSecurityDescriptorW(wideSDDL, SDDL_REVISION_1, &descriptor, NULL);
	free(wideSDDL);
	if (!converted) { free(widePath); return NO; }
	PACL dacl = NULL;
	BOOL present = NO, defaulted = NO;
	BOOL ok = GetSecurityDescriptorDacl(descriptor, &present, &dacl, &defaulted);
	SECURITY_INFORMATION info = DACL_SECURITY_INFORMATION;
	if (protect) {
		info |= PROTECTED_DACL_SECURITY_INFORMATION;
	} else {
		// SetNamedSecurityInfoW preserves an existing protected flag unless the
		// unprotected control is requested explicitly; clear it so the fixture
		// really carries an unprotected/inheritable DACL.
		info |= UNPROTECTED_DACL_SECURITY_INFORMATION;
	}
	DWORD result = ok ? SetNamedSecurityInfoW(widePath, SE_FILE_OBJECT, info, NULL, NULL, dacl, NULL) : ERROR_INVALID_SECURITY_DESCR;
	LocalFree(descriptor);
	free(widePath);
	return result == ERROR_SUCCESS;
}

static BOOL MADCompatApplyNullDACL(NSString *path) {
	wchar_t *widePath = MADCompatPathCopyWideUTF8(path.UTF8String);
	if (widePath == NULL) return NO;
	DWORD result = SetNamedSecurityInfoW(widePath, SE_FILE_OBJECT, DACL_SECURITY_INFORMATION,
		NULL, NULL, NULL, NULL);
	free(widePath);
	return result == ERROR_SUCCESS;
}

static NSString *MADCompatCurrentUserSID(void) {
	MADWinIdentity identity;
	if (!MADWinIdentityInit(&identity)) return nil;
	LPWSTR text = NULL;
	NSString *result = nil;
	if (ConvertSidToStringSidW(identity.user.sid, &text) && text != NULL) {
		result = [NSString stringWithCharacters:text length:wcslen(text)];
		LocalFree(text);
	}
	MADWinIdentityFree(&identity);
	return result;
}

static BOOL MADCompatSetOwnerSID(NSString *path, PSID owner) {
	wchar_t *widePath = MADCompatPathCopyWideUTF8(path.UTF8String);
	if (widePath == NULL || owner == NULL) { free(widePath); return NO; }
	DWORD result = SetNamedSecurityInfoW(widePath, SE_FILE_OBJECT, OWNER_SECURITY_INFORMATION,
										 owner, NULL, NULL, NULL);
	free(widePath);
	return result == ERROR_SUCCESS;
}

static NSString *MADCompatMakeManagedDirectory(NSString *base, NSString *purpose, NSString *sddl, BOOL protect) {
	NSString *path = [base stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-acl-%@-%@", purpose, NSUUID.UUID.UUIDString]];
	NSFileManager *manager = [NSFileManager defaultManager];
	// Create the fixture owner-private first: MADWinCreatePrivateDirectory sets
	// the verified owner to the current user explicitly, independent of the
	// token's default owner (Administrators in an elevated session).
	if (!MADWinCreatePrivateDirectory(path, NULL)) return nil;
	if (sddl != nil && !MADCompatApplyDACL(path, sddl, protect)) {
		[manager removeItemAtPath:path error:NULL];
		return nil;
	}
	return path;
}

static void testOwnerRightsValidationPolicy(void) {
	NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-acl-root-%@", NSUUID.UUID.UUIDString]];
	NSFileManager *manager = [NSFileManager defaultManager];
	MAD_PASS([manager createDirectoryAtPath:root withIntermediateDirectories:NO attributes:nil error:NULL], "fixture root");
	NSString *oldTemp = nil;
	NSString *oldTmp = nil;
	const char *rawTmp = getenv("TMP");
	const char *rawTemp = getenv("TEMP");
	if (rawTmp != NULL) oldTmp = [NSString stringWithUTF8String:rawTmp];
	if (rawTemp != NULL) oldTemp = [NSString stringWithUTF8String:rawTemp];
	_putenv_s("TMP", root.UTF8String);
	_putenv_s("TEMP", root.UTF8String);
	NSString *user = MADCompatCurrentUserSID();
	MAD_PASS(user != nil, "the current user SID is available");
	MADWinIdentity identity;
	MAD_PASS(MADWinIdentityInit(&identity), "the Windows identity initializes");

	// 1. Current-user owner + protected owner-only DACL with OWNER RIGHTS is private.
	NSString *ownerRights = [NSString stringWithFormat:
		@"D:P(A;OICI;FA;;;OW)(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)"];
	NSString *path = MADCompatMakeManagedDirectory(root, @"ownerrights", ownerRights, YES);
	MAD_PASS(path != nil, "the OWNER RIGHTS fixture is created");
	if (path != nil) {
		NSURL *url = [NSURL fileURLWithPath:path isDirectory:YES];
		MAD_PASS([MADPrivateStorage managedDirectoryIsPrivateAtURL:url],
				 "a protected owner-only DACL with OWNER RIGHTS is accepted for the verified current-user owner");
		NSError *error = nil;
		MAD_PASS([MADPrivateStorage prepareManagedDirectoryAtURL:url createIfMissing:NO error:&error],
				 "preparation accepts the OWNER RIGHTS directory unchanged: %s", [[error description] UTF8String]);
		// Child file owned by the current user with the owner-only DACL.
		NSString *child = [path stringByAppendingPathComponent:@"7.maddb"];
		MAD_PASS([[@"child" dataUsingEncoding:NSUTF8StringEncoding] writeToFile:child options:0 error:NULL] &&
				 MADCompatSetOwnerSID(child, identity.user.sid) &&
				 MADCompatApplyDACL(child, @"D:(A;;FA;;;OW)(A;;FA;;;SY)(A;;FA;;;BA)", NO),
				 "a current-user-owned child file fixture is created");
		MAD_PASS([MADPrivateStorage managedFileIsPrivateAtURL:[NSURL fileURLWithPath:child]],
				 "the child file independently validates as owner-private");
		// An extra unauthorized grant on the child is refused even though the parent is private.
		MAD_PASS(MADCompatApplyDACL(child, @"D:(A;;FA;;;OW)(A;;FA;;;SY)(A;;FA;;;BA)(A;;FR;;;BU)", NO),
				 "the child fixture receives an extra Users read grant");
		MAD_PASS(![MADPrivateStorage managedFileIsPrivateAtURL:[NSURL fileURLWithPath:child]],
				 "an additional unauthorized grant on the child is refused");
		MAD_PASS([MADPrivateStorage managedDirectoryIsPrivateAtURL:url],
				 "the parent directory remains valid after the child refusal");
		// Child directory owned by the current user with a protected owner-only DACL.
		NSString *childDir = [path stringByAppendingPathComponent:@"child-dir"];
		MAD_PASS(MADWinCreatePrivateDirectory(childDir, NULL) &&
				 MADCompatApplyDACL(childDir, @"D:P(A;OICI;FA;;;OW)(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)", YES),
				 "a current-user-owned child directory fixture is created");
		NSURL *childDirURL = [NSURL fileURLWithPath:childDir isDirectory:YES];
		MAD_PASS([MADPrivateStorage managedDirectoryIsPrivateAtURL:childDirURL],
				 "the child directory independently validates as owner-private");
		MAD_PASS(MADCompatApplyDACL(childDir, @"D:P(A;OICI;FA;;;OW)(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;FR;;;BU)", YES) &&
				 ![MADPrivateStorage managedDirectoryIsPrivateAtURL:childDirURL],
				 "an additional unauthorized grant on the child directory is refused");
		// Deny entries do not grant access and do not invalidate the policy.
		// Top-level extra grant on the directory is refused (not private).
		NSString *extra = MADCompatMakeManagedDirectory(root, @"extragrant",
			@"D:P(A;OICI;FA;;;OW)(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;FR;;;BU)", YES);
		if (extra != nil) {
			MAD_PASS(![MADPrivateStorage managedDirectoryIsPrivateAtURL:[NSURL fileURLWithPath:extra isDirectory:YES]],
					 "a protected DACL with an extra unauthorized grant is refused");
		}
		// An unprotected (inheritable) DACL is refused for a directory.
		NSString *unprotected = MADCompatMakeManagedDirectory(root, @"unprotected",
			@"D:(A;OICI;FA;;;OW)(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)", NO);
		if (unprotected != nil) {
			MAD_PASS(![MADPrivateStorage managedDirectoryIsPrivateAtURL:[NSURL fileURLWithPath:unprotected isDirectory:YES]],
					 "an unprotected inherited DACL is refused for a directory");
		}
		NSString *deny = MADCompatMakeManagedDirectory(root, @"deny",
			@"D:P(A;OICI;FA;;;OW)(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(D;;FA;;;S-1-5-32-546)", YES);
		if (deny != nil) {
			MAD_PASS([MADPrivateStorage managedDirectoryIsPrivateAtURL:[NSURL fileURLWithPath:deny isDirectory:YES]],
					 "deny entries are preserved and do not by themselves make the directory non-private");
		}
		NSString *nullDACL = MADCompatMakeManagedDirectory(root, @"nuldacl", nil, NO);
		if (nullDACL != nil && MADCompatApplyNullDACL(nullDACL)) {
			MAD_PASS(![MADPrivateStorage managedDirectoryIsPrivateAtURL:[NSURL fileURLWithPath:nullDACL isDirectory:YES]],
					 "a missing/null DACL is refused");
		} else {
			MAD_NEED(NO, @"could not construct a null-DACL fixture");
		}
	}

	// 2. Policy-level OWNER RIGHTS rules: the exception requires verified
	// current-user ownership, never Administrators merely because the token is
	// an administrator member, a default owner that differs, or a foreign owner;
	// explicit SYSTEM/Administrators grants and the stricter credential policy
	// are unchanged.
	BYTE worldStorage[SECURITY_MAX_SID_SIZE];
	DWORD worldSize = sizeof(worldStorage);
	PSID world = worldStorage;
	if (CreateWellKnownSid(WinWorldSid, NULL, world, &worldSize)) {
		MAD_PASS(MADWinSidIsAllowedForOwner(identity.ownerRights, identity.user.sid, &identity, YES),
				 "OWNER RIGHTS is allowed for the verified current-user owner");
		MAD_PASS(!MADWinSidIsAllowedForOwner(identity.ownerRights, identity.user.sid, &identity, NO),
				 "OWNER RIGHTS is refused when the caller's policy does not admit it (credential policy)");
		if (MADWinOwnerIsCurrentUser(identity.defaultOwner.sid, &identity)) {
			MAD_PASS(MADWinSidIsAllowedForOwner(identity.ownerRights, identity.defaultOwner.sid, &identity, YES),
					 "OWNER RIGHTS is allowed when the default owner is the current user");
		} else {
			MAD_PASS(!MADWinSidIsAllowedForOwner(identity.ownerRights, identity.defaultOwner.sid, &identity, YES),
					 "OWNER RIGHTS is refused for a non-current default owner");
		}
		if (identity.userIsAdministratorMember) {
			MAD_PASS(MADWinOwnerIsAcceptable(identity.administrators, &identity),
					 "Administrators remains an acceptable owner under the existing result-storage ownership policy");
			MAD_PASS(!MADWinSidIsAllowedForOwner(identity.ownerRights, identity.administrators, &identity, YES),
					 "OWNER RIGHTS is refused for an Administrators-owned object even for an administrator-member token");
		} else {
			MAD_PASS(!MADWinOwnerIsAcceptable(identity.administrators, &identity),
					 "Administrators is not an acceptable owner for a non-member token");
			MAD_PASS(!MADWinSidIsAllowedForOwner(identity.ownerRights, identity.administrators, &identity, YES),
					 "OWNER RIGHTS is refused for Administrators without membership");
		}
		MAD_PASS(!MADWinSidIsAllowedForOwner(identity.ownerRights, world, &identity, YES),
				 "OWNER RIGHTS is refused when the verified owner is a foreign account");
		MAD_PASS(!MADWinSidIsAllowed(identity.ownerRights, &identity),
				 "OWNER RIGHTS is never unconditionally allow-listed as a trusted principal");
		MAD_PASS(MADWinSidIsAllowed(identity.system, &identity) && MADWinSidIsAllowed(identity.administrators, &identity),
				 "explicit SYSTEM and Administrators principals remain trusted");
		MAD_PASS(MADWinSidIsAllowedForOwner(identity.administrators, world, &identity, YES) &&
				 MADWinSidIsAllowedForOwner(identity.system, world, &identity, YES),
				 "explicit trusted principals remain accepted independently of the verified owner");
		MAD_PASS(!MADWinSidIsAllowedForOwner(world, identity.user.sid, &identity, YES),
				 "an unrelated SID is refused even with the current-user owner");
	}
	// 3. Runtime negative fixture: an Administrators-owned directory carrying
	// OWNER RIGHTS is not private under the narrower exception.
	if (identity.userIsAdministratorMember && path != nil) {
		NSString *adminOwned = [root stringByAppendingPathComponent:
			[NSString stringWithFormat:@"mad-acl-admin-owned-%@", NSUUID.UUID.UUIDString]];
		if (MADWinCreatePrivateDirectory(adminOwned, NULL) &&
			MADCompatApplyDACL(adminOwned, ownerRights, YES)) {
			BOOL ownerSet = MADCompatSetOwnerSID(adminOwned, identity.administrators);
			MAD_PASS(ownerSet, "the Administrators-owned OWNER RIGHTS fixture owner is assigned");
			if (ownerSet) {
				MAD_PASS(![MADPrivateStorage managedDirectoryIsPrivateAtURL:[NSURL fileURLWithPath:adminOwned isDirectory:YES]],
						 "an Administrators-owned directory with OWNER RIGHTS is refused");
			}
		} else {
			MAD_NEED(NO, @"could not construct an Administrators-owned fixture");
		}
	}
	MADWinIdentityFree(&identity);

	_putenv_s("TMP", oldTmp != nil ? oldTmp.UTF8String : "");
	_putenv_s("TEMP", oldTemp != nil ? oldTemp.UTF8String : "");
	[manager removeItemAtPath:root error:NULL];
}

static void testKnownFolderLocalAppDataPath(void) {
	// The Known Folder helper must work in a console process where shell32 and
	// ole32 were not preloaded; under the isolated environment it resolves to
	// the redirected LocalAppData spelling.
	wchar_t *path = MADWinCopyLocalAppDataPath();
	MAD_PASS(path != NULL && wcslen(path) >= 3 && path[1] == L':' && path[2] == L'\\',
			 "the LocalAppData Known Folder path is available and absolute");
	if (path != NULL) free(path);
}
#endif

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
	MAD_TEST(testNonASCIIFileRoundTrip)
#if defined(_WIN32)
	, MAD_TEST(testOwnerRightsValidationPolicy)
	, MAD_TEST(testKnownFolderLocalAppDataPath)
#endif
	);
