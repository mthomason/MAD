//
//  MADConstants.m
//  MAD
//
//  Created by Michael Thomason on 4/2/15.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import <Foundation/Foundation.h>
#import <Foundation/NSData.h>
#import <Foundation/NSURL.h>
#import <string.h>
#import <errno.h>
#include <fcntl.h>
#include <stdlib.h>
#if defined(_WIN32)
#include <windows.h>
#include <io.h>
#else
#include <unistd.h>
#endif

#import "MADConstants.h"

NSString * const MADFileExtentionMobleApplicationDocument           = @"mad";
NSString * const MADFileExtentionMobleApplicationDocumentArchive    = @"mada";
NSString * const MADTrademark                                       = @"MAD";

// Required-capability names, declared by a composed document's requirements
// record and checked against what this build supports.
NSString * const MADDocumentCapabilityQueryComposition = @"query-composition";
NSString * const MADDocumentCapabilityMADQL = @"madql-definition";
NSString * const MADDocumentCapabilityMADQLExtended = @"madql-extended";
NSString * const MADDocumentCapabilityFieldImagePNG = @"field-image-png";
NSString * const MADDocumentCapabilityCanonicalBarcode = @"barcode-canonical-payload";

const uint8_t MADFileFormatMagic[8] = { 'M', 'A', 'D', 'F', 'I', 'L', 'E', '\0' };
const uint16_t MADFileFormatMajorVersion = 1;
const uint16_t MADFileFormatMinorVersion = 0;
const uint16_t MADFileFormatCompositionMinorVersion = 1;

NSString * const MADFileFormatErrorDomain = @"MADFileFormatErrorDomain";

BOOL MADFileFormatHeaderIsSupported(const uint8_t *bytes, NSUInteger length,
									NSError * __autoreleasing *error) {
	// A short file or one without the magic is a v0 body: the pre-header format,
	// still supported, and there is no version word to read.
	if (length < MADFileFormatHeaderLength) return YES;
	if (memcmp(bytes, MADFileFormatMagic, 8) != 0) return YES;

	uint16_t major = (uint16_t)(bytes[8] | (bytes[9] << 8));
	uint16_t minor = (uint16_t)(bytes[10] | (bytes[11] << 8));
	// 1.x up to the composition minor (1.1) is readable; anything newer is not.
	if (major < MADFileFormatMajorVersion ||
		(major == MADFileFormatMajorVersion && minor <= MADFileFormatCompositionMinorVersion)) {
		return YES;
	}
	if (error) {
		*error = [NSError errorWithDomain: MADFileFormatErrorDomain code: 1
								 userInfo: @{ NSLocalizedDescriptionKey:
			[[NSString alloc] initWithFormat:
				@"This document was written by a newer version of MAD Designer "
				@"(format %u.%u). Upgrade MAD Designer to open it.", major, minor] }];
	}
	return NO;
}

NSData *MADFileFormatReadHeaderAtURL(NSURL *url, NSError * __autoreleasing *error) {
	if (url.path.length == 0) {
		if (error) {
			*error = [NSError errorWithDomain: MADFileFormatErrorDomain code: 5
									 userInfo: @{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The document has no readable path.", @"Format header error when the document URL has no path.") }];
		}
		return nil;
	}
	int descriptor = -1;
#if defined(_WIN32)
	const char *utf8 = url.path.UTF8String;
	wchar_t *wide = NULL;
	int wideLength = utf8 != NULL ? MultiByteToWideChar(CP_UTF8, 0, utf8, -1, NULL, 0) : 0;
	if (wideLength > 0) {
		wide = calloc((size_t)wideLength, sizeof(wchar_t));
		if (wide != NULL &&
			MultiByteToWideChar(CP_UTF8, 0, utf8, -1, wide, wideLength) > 0) {
			descriptor = _wopen(wide, _O_RDONLY | _O_BINARY);
		}
	}
	free(wide);
#else
	descriptor = open(url.path.fileSystemRepresentation, O_RDONLY);
#endif
	if (descriptor < 0) {
		if (error) {
			*error = [NSError errorWithDomain: MADFileFormatErrorDomain code: 5
									 userInfo: @{ NSLocalizedDescriptionKey:
				[NSString stringWithFormat: @"The document '%@' could not be opened.", url.lastPathComponent] }];
		}
		return nil;
	}
	uint8_t bytes[16];
	size_t total = 0;
	BOOL readFailed = NO;
	while (total < sizeof(bytes)) {
#if defined(_WIN32)
		int count = _read(descriptor, bytes + total, (unsigned int)(sizeof(bytes) - total));
#else
		ssize_t count = read(descriptor, bytes + total, sizeof(bytes) - total);
#endif
		if (count < 0) {
			if (errno == EINTR) continue;
			readFailed = YES;
			break;
		}
		if (count == 0) break;
		total += (size_t)count;
	}
	int readErrorNumber = readFailed ? errno : 0;
#if defined(_WIN32)
	_close(descriptor);
#else
	close(descriptor);
#endif
	if (readFailed) {
		if (error) {
			*error = [NSError errorWithDomain: MADFileFormatErrorDomain code: 6
									 userInfo: @{ NSLocalizedDescriptionKey:
				[NSString stringWithFormat: @"The document '%@' could not be read: %s.",
					url.lastPathComponent, strerror(readErrorNumber)] }];
		}
		return nil;
	}
	return [NSData dataWithBytes: bytes length: total];
}
