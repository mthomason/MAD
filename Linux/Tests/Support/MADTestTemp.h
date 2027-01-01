//
//  MADTestTemp.h
//  Linux/Tests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  CTest supplies each test with an owner-private TMP/TEMP root created at
//  configure time (Linux/cmake/MADLinuxFramework.cmake).  GNUstep's
//  NSTemporaryDirectory() reads a startup snapshot of the environment, so an
//  individual test process cannot replace that snapshot from main().  When a
//  test executable is launched directly without those variables, GNUstep falls
//  back to /tmp and races other parallel starts creating
//  /tmp/GNUstepSecure<uid>: it checks existence, then creates, and the losing
//  process gets nil from createDirectoryAtPath:, which leads callers such as
//  [NSURL fileURLWithPath:nil] to throw NSInvalidArgumentException.
//
//  Prepare GNUstep's shared secure directory atomically with mkdir(0700)
//  before any test runs.  The winner creates it; losers see EEXIST and verify
//  or tighten their own directory.  GNUstep's later check then finds an
//  existing private directory instead of attempting its own racy creation.
//  Processes launched through ctest already have an owner-private base and
//  need no shared secure directory.
//

#ifndef MADTestTemp_h
#define MADTestTemp_h

#if defined(__linux__)
#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

static void madTestPrepareGNUstepTempBase(const char *base) {
	if (base == NULL || base[0] != '/') return;
	size_t length = strlen(base);
	char trimmed[PATH_MAX];
	while (length > 1 && base[length - 1] == '/') length--;
	if (length == 0 || length >= sizeof(trimmed)) return;
	memcpy(trimmed, base, length);
	trimmed[length] = '\0';
	struct stat baseInfo;
	if (stat(trimmed, &baseInfo) != 0 || !S_ISDIR(baseInfo.st_mode)) return;
	uid_t uid = geteuid();
	int perm = baseInfo.st_mode & 0777;
	if ((perm == 0700 || perm == 0600) && baseInfo.st_uid == uid) return;
	char secure[PATH_MAX];
	int written = snprintf(secure, sizeof(secure), "%s/GNUstepSecure%lu", trimmed, (unsigned long)uid);
	if (written <= 0 || written >= (int)sizeof(secure)) return;
	if (mkdir(secure, 0700) == 0) {
		(void)chmod(secure, 0700);
		return;
	}
	if (errno == EEXIST) {
		struct stat secureInfo;
		if (lstat(secure, &secureInfo) == 0 && S_ISDIR(secureInfo.st_mode) && secureInfo.st_uid == uid) {
			(void)chmod(secure, 0700);
		}
	}
}

static void madTestTempInitialize(void) {
	const char *base = getenv("TEMP");
	if (base == NULL) base = getenv("TMP");
	if (base == NULL) base = "/tmp";
	madTestPrepareGNUstepTempBase(base);
}

static void madTestTempCleanup(void) {
}
#else
static inline void madTestTempInitialize(void) { }
static inline void madTestTempCleanup(void) { }
#endif

#endif /* MADTestTemp_h */
