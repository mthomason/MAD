//
//  NSPropertyListSerialization+Stream.m
//  Linux/Compat
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "NSPropertyListSerialization+Stream.h"

#if !__APPLE__
#import <Foundation/NSStream.h>
#import <Foundation/NSError.h>

@implementation NSPropertyListSerialization (MADCompatStream)

// The warning that this shadows the primary class's implementation is the
// point: GNUstep's is the stub described in the header.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wobjc-protocol-method-implementation"

+ (id)propertyListWithStream:(NSInputStream *)stream
					 options:(NSUInteger)opt
					  format:(NSPropertyListFormat *)format
					   error:(NSError **)error {
	// The stream is caller-owned and already open: MADDataTable's
	// -loadFromCacheWithUrl: opens it before this call and closes it after, the
	// way Apple's +propertyListWithStream: reads an open stream.  GNUstep's
	// GSFileInputStream -open allocates a new descriptor on every call and
	// overwrites the previous one, so opening it again leaks the original
	// descriptor and closing it here closes only the second descriptor.  Read
	// the existing stream without opening or closing it.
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
