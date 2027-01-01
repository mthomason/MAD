//
//  MADCompatPath.h
//  GNUstepCompat/Windows
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  UTF-8 to wide-character path conversion for the Windows headless build.
//  GNUstep's NSURL -fileSystemRepresentation answers UTF-8 on Windows (see
//  NSURL+FileSystem.m) because SQLite and libarchive take UTF-8, but the
//  UCRT's narrow file APIs (open, stat, unlink, rename, _wopen's narrow twin)
//  interpret bytes in the ANSI code page.  A path with non-ASCII characters
//  therefore reaches the wide API through this one conversion helper.
//
//  Only compiled on Windows; Apple and Linux use the POSIX byte path directly.
//

#ifndef MADCompatPath_h
#define MADCompatPath_h

#if defined(_WIN32)

#include <stdlib.h>
#include <windows.h>

/// Converts a UTF-8 path to a newly allocated NUL-terminated wide string.
/// Returns NULL when the input is NULL, empty, or cannot be converted.
/// The caller owns the result and releases it with free().
static inline wchar_t *MADCompatPathCopyWideUTF8(const char *utf8) {
	if (utf8 == NULL || utf8[0] == '\0') return NULL;
	int length = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0);
	if (length <= 0) return NULL;
	wchar_t *wide = (wchar_t *)calloc((size_t)length, sizeof(wchar_t));
	if (wide == NULL) return NULL;
	if (MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, length) <= 0) {
		free(wide);
		return NULL;
	}
	return wide;
}

#endif /* defined(_WIN32) */

#endif /* MADCompatPath_h */
