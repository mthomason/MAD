//
//  NSPropertyListSerialization+Stream.m
//  GNUstepCompat/Common
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "NSPropertyListSerialization+Stream.h"

#if !__APPLE__
#import <Foundation/NSStream.h>
#import <Foundation/NSError.h>
// The Windows GNUstep headers do not pull NSData in before this translation
// unit uses NSMutableData (the Linux header order happens to).  Import it
// explicitly; it is a no-op on Linux, whose headers already reach it.
#import <Foundation/NSData.h>

@implementation NSPropertyListSerialization (MADCompatStream)

// The warning that this shadows the primary class's implementation is the
// point: GNUstep's is the stub described in the header.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wobjc-protocol-method-implementation"

+ (id)propertyListWithStream:(NSInputStream *)stream
					 options:(NSUInteger)opt
					  format:(NSPropertyListFormat *)format
					   error:(NSError **)error {
	// The stream is already open: the only caller, MADDataTable's
	// -loadFromCacheWithUrl:, opens it before this call and closes it after, the
	// way Apple's +propertyListWithStream: reads an open stream.  The shim must
	// not open it again.  On Linux, GNUstep's GSFileInputStream -open allocates
	// a new descriptor on every call and overwrites the previous one, leaking
	// the original; on Windows its win32 twin calls CreateFileW (FILE_SHARE_READ
	// only) every time and overwrites _loopID, so the leaked first handle then
	// blocks the .mdcache's later atomic rewrite (MoveFileEx fails with "being
	// used by another process"), which was the repeated-export failure.  Reading
	// an already-open stream is the correct, leak-free behaviour on both
	// platforms.
	NSMutableData *data = [NSMutableData data];
	uint8_t buffer[4096];
	NSInteger read = 0;
	while ((read = [stream read:buffer maxLength:sizeof(buffer)]) > 0) {
		[data appendBytes:buffer length:(NSUInteger)read];
	}
	if (read < 0) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:@"MADCompatPropertyList"
										 code:1
									 userInfo:nil];
		}
		return nil;
	}
	return [self propertyListWithData:data options:opt format:format error:error];
}

#pragma clang diagnostic pop

@end

#endif /* !__APPLE__ */
