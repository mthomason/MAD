//
//  MADSHA256.m
//  MADFoundation
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  FIPS 180-4 SHA-256.  The message schedule, compression function and
//  big-endian padding are the standard ones; the implementation is byte-order
//  agnostic and has no platform dependencies beyond C99 integer types.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import <MADFoundation/MADSHA256.h>

#import <Foundation/NSException.h>
#import <Foundation/NSObjCRuntime.h>

#include <stdint.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
	uint32_t state[8];
	uint64_t totalBytes;
	uint8_t block[64];
	NSUInteger blockLength;
} MADSHA256Context;

static const uint32_t MADSHA256RoundConstants[64] = {
	0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5,
	0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
	0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3,
	0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
	0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc,
	0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
	0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7,
	0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
	0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13,
	0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
	0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3,
	0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
	0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5,
	0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
	0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208,
	0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
};

static inline uint32_t MADSHA256RotateRight(uint32_t value, unsigned int count) {
	return (value >> count) | (value << (32U - count));
}

static void MADSHA256Init(MADSHA256Context *context) {
	context->state[0] = 0x6a09e667;
	context->state[1] = 0xbb67ae85;
	context->state[2] = 0x3c6ef372;
	context->state[3] = 0xa54ff53a;
	context->state[4] = 0x510e527f;
	context->state[5] = 0x9b05688c;
	context->state[6] = 0x1f83d9ab;
	context->state[7] = 0x5be0cd19;
	context->totalBytes = 0;
	context->blockLength = 0;
	memset(context->block, 0, sizeof(context->block));
}

static void MADSHA256Compress(MADSHA256Context *context, const uint8_t block[64]) {
	uint32_t schedule[64];
	uint32_t a, b, c, d, e, f, g, h;
	unsigned int i;

	for (i = 0; i < 16; i++) {
		schedule[i] = ((uint32_t)block[i * 4] << 24)
					| ((uint32_t)block[i * 4 + 1] << 16)
					| ((uint32_t)block[i * 4 + 2] << 8)
					| ((uint32_t)block[i * 4 + 3]);
	}
	for (i = 16; i < 64; i++) {
		uint32_t s0 = MADSHA256RotateRight(schedule[i - 15], 7)
					^ MADSHA256RotateRight(schedule[i - 15], 18)
					^ (schedule[i - 15] >> 3);
		uint32_t s1 = MADSHA256RotateRight(schedule[i - 2], 17)
					^ MADSHA256RotateRight(schedule[i - 2], 19)
					^ (schedule[i - 2] >> 10);
		schedule[i] = schedule[i - 16] + s0 + schedule[i - 7] + s1;
	}

	a = context->state[0];
	b = context->state[1];
	c = context->state[2];
	d = context->state[3];
	e = context->state[4];
	f = context->state[5];
	g = context->state[6];
	h = context->state[7];

	for (i = 0; i < 64; i++) {
		uint32_t sum1 = MADSHA256RotateRight(e, 6)
					^ MADSHA256RotateRight(e, 11)
					^ MADSHA256RotateRight(e, 25);
		uint32_t choice = (e & f) ^ ((~e) & g);
		uint32_t temp1 = h + sum1 + choice + MADSHA256RoundConstants[i] + schedule[i];
		uint32_t sum0 = MADSHA256RotateRight(a, 2)
					^ MADSHA256RotateRight(a, 13)
					^ MADSHA256RotateRight(a, 22);
		uint32_t majority = (a & b) ^ (a & c) ^ (b & c);
		uint32_t temp2 = sum0 + majority;

		h = g;
		g = f;
		f = e;
		e = d + temp1;
		d = c;
		c = b;
		b = a;
		a = temp1 + temp2;
	}

	context->state[0] += a;
	context->state[1] += b;
	context->state[2] += c;
	context->state[3] += d;
	context->state[4] += e;
	context->state[5] += f;
	context->state[6] += g;
	context->state[7] += h;
}

static void MADSHA256Update(MADSHA256Context *context, const uint8_t *bytes, NSUInteger length) {
	context->totalBytes += (uint64_t)length;

	while (length > 0) {
		NSUInteger available = sizeof(context->block) - context->blockLength;
		NSUInteger take = length < available ? length : available;
		memcpy(context->block + context->blockLength, bytes, take);
		context->blockLength += take;
		bytes += take;
		length -= take;

		if (context->blockLength == sizeof(context->block)) {
			MADSHA256Compress(context, context->block);
			context->blockLength = 0;
		}
	}
}

static void MADSHA256Finalize(const MADSHA256Context *source, uint8_t digest[32]) {
	MADSHA256Context context = *source;
	uint64_t bitLength = context.totalBytes * 8ULL;
	unsigned int i;

	context.block[context.blockLength++] = 0x80;
	if (context.blockLength > 56) {
		memset(context.block + context.blockLength, 0, sizeof(context.block) - context.blockLength);
		MADSHA256Compress(&context, context.block);
		context.blockLength = 0;
	}
	memset(context.block + context.blockLength, 0, 56 - context.blockLength);
	for (i = 0; i < 8; i++) {
		context.block[56 + i] = (uint8_t)(bitLength >> (56U - i * 8U));
	}
	MADSHA256Compress(&context, context.block);

	for (i = 0; i < 8; i++) {
		digest[i * 4] = (uint8_t)(context.state[i] >> 24);
		digest[i * 4 + 1] = (uint8_t)(context.state[i] >> 16);
		digest[i * 4 + 2] = (uint8_t)(context.state[i] >> 8);
		digest[i * 4 + 3] = (uint8_t)(context.state[i]);
	}
}

@implementation MADSHA256 {
	MADSHA256Context _context;
}

- (instancetype)init {
	if (self = [super init]) {
		MADSHA256Init(&_context);
	}
	return self;
}

- (NSUInteger)byteCount {
	return (NSUInteger)_context.totalBytes;
}

- (void)updateWithBytes:(const void *)bytes length:(NSUInteger)length {
	if (length == 0) {
		return;
	}
	if (bytes == NULL) {
		[NSException raise:NSInvalidArgumentException
					format:@"-[MADSHA256 updateWithBytes:length:] received NULL with length %lu.",
			(unsigned long)length];
	}
	MADSHA256Update(&_context, (const uint8_t *)bytes, length);
}

- (void)updateWithData:(NSData *)data {
	if (data.length == 0) {
		return;
	}
	[self updateWithBytes:data.bytes length:data.length];
}

- (void)updateWithString:(NSString *)string {
	NSData *data = [string dataUsingEncoding:NSUTF8StringEncoding];
	if (data.length == 0) {
		return;
	}
	[self updateWithBytes:data.bytes length:data.length];
}

- (NSData *)finalizeDigest {
	uint8_t digest[32];
	MADSHA256Finalize(&_context, digest);
	return [NSData dataWithBytes:digest length:sizeof(digest)];
}

+ (NSData *)digestOfData:(NSData *)data {
	if (data == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADSHA256 digestOfData:] received nil."];
	}
	MADSHA256Context context;
	uint8_t digest[32];
	MADSHA256Init(&context);
	MADSHA256Update(&context, (const uint8_t *)data.bytes, data.length);
	MADSHA256Finalize(&context, digest);
	return [NSData dataWithBytes:digest length:sizeof(digest)];
}

+ (NSData *)digestOfString:(NSString *)string {
	if (string == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADSHA256 digestOfString:] received nil."];
	}
	NSData *data = [string dataUsingEncoding:NSUTF8StringEncoding];
	return [self digestOfData:data ?: [NSData data]];
}

+ (NSString *)hexStringForDigest:(NSData *)digest {
	static const char digits[] = "0123456789abcdef";
	if (digest == nil) {
		[NSException raise:NSInvalidArgumentException
					format:@"+[MADSHA256 hexStringForDigest:] received nil."];
	}
	const uint8_t *bytes = (const uint8_t *)digest.bytes;
	NSUInteger length = digest.length;
	char *buffer = (char *)malloc(length * 2 + 1);
	if (buffer == NULL) {
		return @"";
	}
	for (NSUInteger i = 0; i < length; i++) {
		buffer[i * 2] = digits[bytes[i] >> 4];
		buffer[i * 2 + 1] = digits[bytes[i] & 0x0f];
	}
	buffer[length * 2] = '\0';
	NSString *hex = [[NSString alloc] initWithBytes:buffer
											 length:length * 2
										   encoding:NSUTF8StringEncoding];
	free(buffer);
	return hex ?: @"";
}

@end
