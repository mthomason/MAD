//
//  NSURL+FileSystem.m
//  GNUstepCompat/Common
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "NSURL+FileSystem.h"

#if !__APPLE__

@implementation NSURL (MADCompatFileSystem)

- (const char *)fileSystemRepresentation {
	// The URL contract here is const char * UTF-8 bytes: SQLite opens paths as
	// UTF-8 and libarchive's narrow form expects the same.  GNUstep's NSString
	// -fileSystemRepresentation returns GSNativeChar*: UTF-8 (char) on Linux and
	// UTF-16 (unichar) on Windows, so Windows must answer UTF-8 explicitly
	// rather than masquerading a UTF-16 buffer as a C string (which broke
	// sqlite3_open_v2's path).  POSIX filesystem calls that need the platform's
	// native path representation convert explicitly on Windows (see
	// MADCompatPath.h).
#if defined(_WIN32)
	return self.path.UTF8String;
#else
	return self.path.fileSystemRepresentation;
#endif
}

@end

#endif /* !__APPLE__ */
