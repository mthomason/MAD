//
//  MADImageResource.m
//  MAD
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADImageResource.h"

#include <TargetConditionals.h>
#if defined(__APPLE__)
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIImage.h>
#else
#import <AppKit/AppKit.h>
#endif
#else
#include <cairo.h>
#endif

#import <MADFoundation/MADSHA256.h>

#import <Foundation/NSDictionary.h>
#import <Foundation/NSJSONSerialization.h>
#import <Foundation/NSString.h>
#import <Foundation/NSValue.h>

#include <limits.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#import "RptqDocumentElementImage.h"
#import "RptqDocumentElementImage+Extras.h"

NSString * const MADImageResourceErrorDomain = @"com.everydayapps.mad.imageresource";
const NSUInteger MADImageResourceMetadataBytes = 256;

static const NSUInteger MADImageResourceDefaultDecodedByteLimit = 8 * 1024 * 1024;
static const NSUInteger MADImageResourceDefaultEncodedByteLimit = 8 * 1024 * 1024;
static const NSUInteger MADImageResourceDefaultEntryLimit = 32;
static const NSUInteger MADImageResourceMaxSourceIdentities = 16;

#pragma mark - Errors

static NSError *MADImageResourceError(NSInteger code, NSString *description, NSString *reason) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = description ?: @"The image resource could not be used.";
	if (reason.length > 0) info[NSLocalizedFailureReasonErrorKey] = reason;
	return [NSError errorWithDomain:MADImageResourceErrorDomain code:code userInfo:info];
}

#pragma mark - PNG structure inspection

static uint32_t MADReadBE32(const uint8_t *bytes) {
	return ((uint32_t)bytes[0] << 24) | ((uint32_t)bytes[1] << 16) |
		   ((uint32_t)bytes[2] << 8) | (uint32_t)bytes[3];
}

// Nibble-table CRC-32 (PNG/zlib polynomial).  Small and dependency-free so the
// same source compiles on Apple, Linux and Windows.
static uint32_t MADCRC32Update(uint32_t crc, const uint8_t *bytes, NSUInteger length) {
	static const uint32_t table[16] = {
		0x00000000u, 0x1DB71064u, 0x3B6E20C8u, 0x26D930ACu,
		0x76DC4190u, 0x6B6B51F4u, 0x4DB26158u, 0x5005713Cu,
		0xEDB88320u, 0xF00F9344u, 0xD6D6A3E8u, 0xCB61B38Cu,
		0x9B64C2B0u, 0x86D3D2D4u, 0xA00AE278u, 0xBDBDF21Cu,
	};
	for (NSUInteger index = 0; index < length; index++) {
		uint8_t byte = bytes[index];
		crc ^= byte;
		crc = (crc >> 4) ^ table[crc & 0x0Fu];
		crc = (crc >> 4) ^ table[crc & 0x0Fu];
	}
	return crc;
}

static uint32_t MADCRC32(const uint8_t *bytes, NSUInteger length) {
	return MADCRC32Update(0xFFFFFFFFu, bytes, length) ^ 0xFFFFFFFFu;
}

static BOOL MADPNGChannelCountAllowed(uint8_t colorType, uint8_t bitDepth) {
	switch (colorType) {
		case 0: return bitDepth == 1 || bitDepth == 2 || bitDepth == 4 || bitDepth == 8 || bitDepth == 16;
		case 2: return bitDepth == 8 || bitDepth == 16;
		case 3: return bitDepth == 1 || bitDepth == 2 || bitDepth == 4 || bitDepth == 8;
		case 4: return bitDepth == 8 || bitDepth == 16;
		case 6: return bitDepth == 8 || bitDepth == 16;
		default: return NO;
	}
}

// Structural pre-check over the complete PNG chunk stream: signature, chunk
// bounds, CRC, IHDR field validity and arithmetic safety, at least one IDAT
// and a final IEND with no trailing bytes.  The platform decoder still has to
// decode the pixels; this is not a signature-only test.
static BOOL MADInspectPNGData(NSData *data,
							  NSUInteger *outWidth,
							  NSUInteger *outHeight,
							  NSError * _Nullable __autoreleasing *error) {
	const uint8_t *bytes = data.bytes;
	NSUInteger length = data.length;
	static const uint8_t signature[8] = { 0x89, 'P', 'N', 'G', '\r', '\n', 0x1A, '\n' };
	if (length < 8 || memcmp(bytes, signature, 8) != 0) {
		if (error != NULL) {
			*error = MADImageResourceError(MADImageResourceErrorUnsupportedFormat,
				NSLocalizedString(@"The image element's data is not a supported image.", @"Error when an image element's stored bytes are not a PNG image."),
				NSLocalizedString(@"The stored bytes are not a PNG image.", @"Failure reason when an image element's bytes lack the PNG signature."));
		}
		return NO;
	}
	NSUInteger offset = 8;
	NSUInteger chunkIndex = 0;
	BOOL sawIHDR = NO;
	BOOL sawIDAT = NO;
	BOOL sawIEND = NO;
	NSUInteger width = 0;
	NSUInteger height = 0;
	while (offset < length) {
		if (length - offset < 12) {
			if (error != NULL) {
				*error = MADImageResourceError(MADImageResourceErrorTruncatedData,
					NSLocalizedString(@"The image element's PNG data is truncated.", @"Error when an image element's PNG data ends before a complete chunk."),
					NSLocalizedString(@"A PNG chunk header is incomplete.", @"Failure reason when a PNG file ends inside a chunk header."));
			}
			return NO;
		}
		uint32_t chunkLength32 = MADReadBE32(bytes + offset);
		NSUInteger chunkLength = (NSUInteger)chunkLength32;
		const uint8_t *typeBytes = bytes + offset + 4;
		NSUInteger dataOffset = offset + 8;
		if (chunkLength > length - dataOffset || length - dataOffset - chunkLength < 4) {
			if (error != NULL) {
				*error = MADImageResourceError(MADImageResourceErrorTruncatedData,
					NSLocalizedString(@"The image element's PNG data is truncated.", @"Error when an image element's PNG data ends inside a chunk."),
					NSLocalizedString(@"A PNG chunk extends past the end of the data.", @"Failure reason when a PNG chunk's length exceeds the remaining bytes."));
			}
			return NO;
		}
		uint32_t storedCRC = MADReadBE32(bytes + dataOffset + chunkLength);
		uint32_t computedCRC = MADCRC32(typeBytes, (NSUInteger)4 + chunkLength);
		if (storedCRC != computedCRC) {
			if (error != NULL) {
				*error = MADImageResourceError(MADImageResourceErrorMalformedData,
					NSLocalizedString(@"The image element's PNG data is corrupt.", @"Error when an image element's PNG data has a bad checksum."),
					NSLocalizedString(@"A PNG chunk checksum does not match.", @"Failure reason when a PNG chunk CRC is invalid."));
			}
			return NO;
		}
		if (chunkIndex == 0) {
			if (chunkLength != 13 || memcmp(typeBytes, "IHDR", 4) != 0) {
				if (error != NULL) {
					*error = MADImageResourceError(MADImageResourceErrorMalformedData,
						NSLocalizedString(@"The image element's PNG data is corrupt.", @"Error when an image element's PNG data has an invalid header."),
						NSLocalizedString(@"The first PNG chunk is not a valid IHDR chunk.", @"Failure reason when the PNG header chunk is missing or malformed."));
				}
				return NO;
			}
			const uint8_t *ihdr = bytes + dataOffset;
			width = (NSUInteger)MADReadBE32(ihdr);
			height = (NSUInteger)MADReadBE32(ihdr + 4);
			uint8_t bitDepth = ihdr[8];
			uint8_t colorType = ihdr[9];
			uint8_t compression = ihdr[10];
			uint8_t filter = ihdr[11];
			uint8_t interlace = ihdr[12];
			if (width == 0 || height == 0) {
				if (error != NULL) {
					*error = MADImageResourceError(MADImageResourceErrorMalformedData,
						NSLocalizedString(@"The image element's PNG data is corrupt.", @"Error when an image element's PNG data has zero dimensions."),
						NSLocalizedString(@"The PNG header declares a zero dimension.", @"Failure reason when PNG width or height is zero."));
				}
				return NO;
			}
			if (!MADPNGChannelCountAllowed(colorType, bitDepth) || compression != 0 || filter != 0 || interlace > 1) {
				if (error != NULL) {
					*error = MADImageResourceError(MADImageResourceErrorMalformedData,
						NSLocalizedString(@"The image element's PNG data is corrupt.", @"Error when an image element's PNG header fields are invalid."),
						NSLocalizedString(@"The PNG header declares an unsupported colour type, bit depth, compression, filter or interlace method.", @"Failure reason when PNG IHDR fields are invalid."));
				}
				return NO;
			}
			// Check the Cairo ARGB32 stride/size arithmetic before any decoder
			// allocates, and keep dimensions inside the integer range both
			// backends can represent.
			if (width > (NSUInteger)INT_MAX / 4u || height > (NSUInteger)INT_MAX) {
				if (error != NULL) {
					*error = MADImageResourceError(MADImageResourceErrorUnsafeDimensions,
						NSLocalizedString(@"The image element's dimensions are too large to decode safely.", @"Error when an image element's PNG dimensions exceed backend limits."),
						NSLocalizedString(@"The PNG dimensions exceed the safe decoding range.", @"Failure reason when width or height cannot be represented safely."));
				}
				return NO;
			}
			if ((uint64_t)width > (uint64_t)SIZE_MAX / ((uint64_t)height * 4u)) {
				if (error != NULL) {
					*error = MADImageResourceError(MADImageResourceErrorUnsafeDimensions,
						NSLocalizedString(@"The image element's dimensions are too large to decode safely.", @"Error when an image element's decoded size overflows."),
						NSLocalizedString(@"The decoded image size would overflow.", @"Failure reason when width, height and stride arithmetic overflows."));
				}
				return NO;
			}
			sawIHDR = YES;
		} else {
			if (memcmp(typeBytes, "IHDR", 4) == 0) {
				if (error != NULL) {
					*error = MADImageResourceError(MADImageResourceErrorMalformedData,
						NSLocalizedString(@"The image element's PNG data is corrupt.", @"Error when an image element's PNG data has a repeated header."),
						NSLocalizedString(@"The PNG contains more than one IHDR chunk.", @"Failure reason when a PNG repeats its header chunk."));
				}
				return NO;
			}
			if (memcmp(typeBytes, "IDAT", 4) == 0) sawIDAT = YES;
			if (memcmp(typeBytes, "IEND", 4) == 0) {
				if (chunkLength != 0) {
					if (error != NULL) {
						*error = MADImageResourceError(MADImageResourceErrorMalformedData,
							NSLocalizedString(@"The image element's PNG data is corrupt.", @"Error when an image element's IEND chunk has data."),
							NSLocalizedString(@"The PNG IEND chunk is not empty.", @"Failure reason when IEND carries data."));
					}
					return NO;
				}
				if (dataOffset + chunkLength + 4 != length) {
					if (error != NULL) {
						*error = MADImageResourceError(MADImageResourceErrorMalformedData,
							NSLocalizedString(@"The image element's PNG data is corrupt.", @"Error when an image element's PNG has trailing bytes."),
							NSLocalizedString(@"The PNG has data after its IEND chunk.", @"Failure reason when bytes follow IEND."));
					}
					return NO;
				}
				sawIEND = YES;
				offset = dataOffset + chunkLength + 4;
				break;
			}
		}
		offset = dataOffset + chunkLength + 4;
		chunkIndex++;
	}
	if (!sawIHDR) {
		if (error != NULL) {
			BOOL noChunks = offset == 8 && length == 8;
			*error = MADImageResourceError(noChunks ? MADImageResourceErrorTruncatedData : MADImageResourceErrorMalformedData,
				noChunks
					? NSLocalizedString(@"The image element's PNG data is truncated.", @"Error when an image element's PNG file has only a signature.")
					: NSLocalizedString(@"The image element's PNG data is corrupt.", @"Error when an image element's PNG file has no IHDR chunk."),
				noChunks
					? NSLocalizedString(@"The PNG data ends before its IHDR chunk.", @"Failure reason when only the PNG signature is present.")
					: NSLocalizedString(@"The PNG has no IHDR chunk.", @"Failure reason when IHDR is missing."));
		}
		return NO;
	}
	if (!sawIDAT) {
		if (error != NULL) {
			*error = MADImageResourceError(MADImageResourceErrorMalformedData,
				NSLocalizedString(@"The image element's PNG data is corrupt.", @"Error when an image element's PNG file has no image data."),
				NSLocalizedString(@"The PNG has no IDAT image data.", @"Failure reason when IDAT is missing."));
		}
		return NO;
	}
	if (!sawIEND) {
		if (error != NULL) {
			*error = MADImageResourceError(MADImageResourceErrorTruncatedData,
				NSLocalizedString(@"The image element's PNG data is truncated.", @"Error when an image element's PNG file ends before IEND."),
				NSLocalizedString(@"The PNG is missing its IEND chunk.", @"Failure reason when a PNG file is truncated before its end marker."));
		}
		return NO;
	}
	if (outWidth != NULL) *outWidth = width;
	if (outHeight != NULL) *outHeight = height;
	return YES;
}

#pragma mark - Platform decoders

#if !defined(__APPLE__)

typedef struct {
	const uint8_t *bytes;
	NSUInteger length;
	NSUInteger offset;
} MADImagePNGReader;

static cairo_status_t MADImagePNGRead(void *closure, unsigned char *buffer, unsigned int length) {
	MADImagePNGReader *reader = (MADImagePNGReader *)closure;
	NSUInteger remaining = reader->length - reader->offset;
	if ((NSUInteger)length > remaining) return CAIRO_STATUS_READ_ERROR;
	if (length > 0) {
		memcpy(buffer, reader->bytes + reader->offset, length);
		reader->offset += length;
	}
	return CAIRO_STATUS_SUCCESS;
}

static BOOL MADDecodeCairoResource(NSData *data,
								   NSUInteger expectedWidth,
								   NSUInteger expectedHeight,
								   BOOL retainSurface,
								   cairo_surface_t * _Nullable * _Nullable outSurface,
								   NSUInteger *outWidth,
								   NSUInteger *outHeight,
								   NSUInteger *outStride,
								   NSString * _Nullable * _Nullable outFormat,
								   NSError * _Nullable __autoreleasing *error) {
	MADImagePNGReader reader;
	reader.bytes = data.bytes;
	reader.length = data.length;
	reader.offset = 0;
	cairo_surface_t *surface = cairo_image_surface_create_from_png_stream(MADImagePNGRead, &reader);
	cairo_status_t status = cairo_surface_status(surface);
	if (status != CAIRO_STATUS_SUCCESS) {
		cairo_surface_destroy(surface);
		if (error != NULL) {
			NSString *reason = [NSString stringWithFormat:
				NSLocalizedString(@"The image decoder failed: %s.", @"Failure reason when the Cairo PNG decoder fails; %s is Cairo's status."),
				cairo_status_to_string(status)];
			*error = MADImageResourceError(MADImageResourceErrorDecodeFailed,
				NSLocalizedString(@"The image element's picture could not be decoded.", @"Error when an image element's PNG data cannot be decoded."),
				reason);
		}
		return NO;
	}
	NSUInteger width = (NSUInteger)cairo_image_surface_get_width(surface);
	NSUInteger height = (NSUInteger)cairo_image_surface_get_height(surface);
	int strideInt = cairo_image_surface_get_stride(surface);
	if (width == 0 || height == 0 || strideInt <= 0 || width != expectedWidth || height != expectedHeight) {
		cairo_surface_destroy(surface);
		if (error != NULL) {
			*error = MADImageResourceError(MADImageResourceErrorMalformedData,
				NSLocalizedString(@"The image element's PNG data is corrupt.", @"Error when the decoded PNG dimensions differ from its header."),
				NSLocalizedString(@"The decoded image dimensions do not match the PNG header.", @"Failure reason when decoder dimensions disagree with IHDR."));
		}
		return NO;
	}
	if (cairo_image_surface_get_data(surface) == NULL) {
		cairo_surface_destroy(surface);
		if (error != NULL) {
			*error = MADImageResourceError(MADImageResourceErrorDecodeFailed,
				NSLocalizedString(@"The image element's picture could not be decoded.", @"Error when the decoded image has no pixel buffer."),
				NSLocalizedString(@"The image decoder produced no pixel data.", @"Failure reason when Cairo's decoded surface has no data."));
		}
		return NO;
	}
	if (outWidth != NULL) *outWidth = width;
	if (outHeight != NULL) *outHeight = height;
	if (outStride != NULL) *outStride = (NSUInteger)strideInt;
	if (outFormat != NULL) *outFormat = @"ARGB32";
	if (retainSurface) {
		if (outSurface != NULL) *outSurface = surface;
	} else {
		cairo_surface_destroy(surface);
		if (outSurface != NULL) *outSurface = NULL;
	}
	return YES;
}

#else

static BOOL MADDecodeAppleResource(NSData *data,
								   NSUInteger expectedWidth,
								   NSUInteger expectedHeight,
								   BOOL retainNative,
								   MADReferenceImage * _Nullable * _Nullable outImage,
								   NSUInteger *outWidth,
								   NSUInteger *outHeight,
								   NSUInteger *outStride,
								   NSString * _Nullable * _Nullable outFormat,
								   NSError * _Nullable __autoreleasing *error) {
	CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
	if (provider == NULL) {
		if (error != NULL) {
			*error = MADImageResourceError(MADImageResourceErrorDecodeFailed,
				NSLocalizedString(@"The image element's picture could not be decoded.", @"Error when the image data provider cannot be created."),
				NSLocalizedString(@"The image data provider could not be created.", @"Failure reason when CGDataProvider creation fails."));
		}
		return NO;
	}
	CGImageSourceRef source = CGImageSourceCreateWithDataProvider(provider, NULL);
	CFRelease(provider);
	if (source == NULL) {
		if (error != NULL) {
			*error = MADImageResourceError(MADImageResourceErrorDecodeFailed,
				NSLocalizedString(@"The image element's picture could not be decoded.", @"Error when the image source cannot be created."),
				NSLocalizedString(@"The image decoder could not open the PNG data.", @"Failure reason when ImageIO cannot create a source."));
		}
		return NO;
	}
	BOOL ok = NO;
	CGImageRef image = NULL;
	@try {
		if (CGImageSourceGetCount(source) != 1) {
			if (error != NULL) {
				*error = MADImageResourceError(MADImageResourceErrorMalformedData,
					NSLocalizedString(@"The image element's PNG data is corrupt.", @"Error when a PNG has more or fewer than one image."),
					NSLocalizedString(@"The image decoder did not find exactly one image.", @"Failure reason when ImageIO's image count is not one."));
			}
			return NO;
		}
		CFStringRef type = CGImageSourceGetType(source);
		if (type == NULL || CFStringCompare(type, CFSTR("public.png"), 0) != kCFCompareEqualTo) {
			if (error != NULL) {
				*error = MADImageResourceError(MADImageResourceErrorUnsupportedFormat,
					NSLocalizedString(@"The image element's data is not a supported image.", @"Error when ImageIO does not identify the data as PNG."),
					NSLocalizedString(@"The image decoder did not identify the data as PNG.", @"Failure reason when ImageIO's type is not public.png."));
			}
			return NO;
		}
		CGImageRef decoded = CGImageSourceCreateImageAtIndex(source, 0,
			(__bridge CFDictionaryRef)@{(__bridge NSString *)kCGImageSourceShouldCacheImmediately: @YES});
		if (decoded == NULL) {
			if (error != NULL) {
				*error = MADImageResourceError(MADImageResourceErrorDecodeFailed,
					NSLocalizedString(@"The image element's picture could not be decoded.", @"Error when ImageIO cannot create the image."),
					NSLocalizedString(@"The image decoder could not decode the PNG pixels.", @"Failure reason when CGImageSourceCreateImageAtIndex returns NULL."));
			}
			return NO;
		}
		image = decoded;
		NSUInteger width = (NSUInteger)CGImageGetWidth(image);
		NSUInteger height = (NSUInteger)CGImageGetHeight(image);
		if (width == 0 || height == 0 || width != expectedWidth || height != expectedHeight) {
			if (error != NULL) {
				*error = MADImageResourceError(MADImageResourceErrorMalformedData,
					NSLocalizedString(@"The image element's PNG data is corrupt.", @"Error when decoded dimensions differ from the header."),
					NSLocalizedString(@"The decoded image dimensions do not match the PNG header.", @"Failure reason when ImageIO dimensions disagree with IHDR."));
			}
			return NO;
		}
		NSUInteger bytesPerRow = (NSUInteger)CGImageGetBytesPerRow(image);
		if (bytesPerRow == 0 || (uint64_t)bytesPerRow > (uint64_t)SIZE_MAX / (uint64_t)height) {
			if (error != NULL) {
				*error = MADImageResourceError(MADImageResourceErrorUnsafeDimensions,
					NSLocalizedString(@"The image element's dimensions are too large to decode safely.", @"Error when the decoded stride arithmetic overflows."),
					NSLocalizedString(@"The decoded image size would overflow.", @"Failure reason when stride times height overflows."));
			}
			return NO;
		}
		NSUInteger decodedBytes = bytesPerRow * height;
		CGDataProviderRef imageProvider = CGImageGetDataProvider(image);
		CFDataRef pixelData = imageProvider != NULL ? CGDataProviderCopyData(imageProvider) : NULL;
		if (pixelData == NULL) {
			if (error != NULL) {
				*error = MADImageResourceError(MADImageResourceErrorDecodeFailed,
					NSLocalizedString(@"The image element's picture could not be decoded.", @"Error when decoded pixels are unavailable."),
					NSLocalizedString(@"The image decoder produced no complete pixel data.", @"Failure reason when a truncated PNG has no decoded pixels."));
			}
			return NO;
		}
		CFIndex pixelLength = CFDataGetLength(pixelData);
		CFRelease(pixelData);
		if (pixelLength <= 0 || (NSUInteger)pixelLength < decodedBytes) {
			if (error != NULL) {
				*error = MADImageResourceError(MADImageResourceErrorDecodeFailed,
					NSLocalizedString(@"The image element's picture could not be decoded.", @"Error when decoded pixel data is incomplete."),
					NSLocalizedString(@"The image decoder returned incomplete pixel data.", @"Failure reason when decoded pixels are shorter than stride times height."));
			}
			return NO;
		}
		NSString *format = [NSString stringWithFormat:@"CGImage %zu-bit/%zu-bpc alpha=%u",
							(size_t)CGImageGetBitsPerPixel(image),
							(size_t)CGImageGetBitsPerComponent(image),
							(unsigned)CGImageGetAlphaInfo(image)];
		if (retainNative) {
#if TARGET_OS_IPHONE
			UIImage *native = [UIImage imageWithCGImage:image];
#else
			NSImage *native = [[NSImage alloc] initWithCGImage:image
														  size:NSMakeSize((CGFloat)width, (CGFloat)height)];
#endif
			if (native == nil) {
				if (error != NULL) {
					*error = MADImageResourceError(MADImageResourceErrorDecodeFailed,
						NSLocalizedString(@"The image element's picture could not be decoded.", @"Error when the native image wrapper cannot be created."),
						NSLocalizedString(@"The platform image object could not be created.", @"Failure reason when UIImage/NSImage creation fails."));
				}
				return NO;
			}
			if (outImage != NULL) *outImage = native;
		} else if (outImage != NULL) {
			*outImage = nil;
		}
		if (outWidth != NULL) *outWidth = width;
		if (outHeight != NULL) *outHeight = height;
		if (outStride != NULL) *outStride = bytesPerRow;
		if (outFormat != NULL) *outFormat = format;
		ok = YES;
	} @finally {
		if (image != NULL) CGImageRelease(image);
		CFRelease(source);
	}
	return ok;
}

#endif

#pragma mark - Resource

@interface MADStaticImageResource () {
#if !defined(__APPLE__)
	cairo_surface_t *_cairoSurface;
#endif
}
@property (nonatomic, copy) NSData *encodedData;
@property (nonatomic, copy) NSData *contentDigest;
@property (nonatomic) NSUInteger pixelWidth;
@property (nonatomic) NSUInteger pixelHeight;
@property (nonatomic) NSUInteger decodedBytes;
@property (nonatomic) NSUInteger stride;
@property (nonatomic, copy) NSString *pixelFormatDescription;
@property (nonatomic) NSUInteger encodedBytes;
@property (nonatomic) NSUInteger metadataBytes;
@property (nonatomic) NSUInteger retainedDecodedBytes;
@property (nonatomic, strong, nullable) MADReferenceImage *nativeImage;
@property (nonatomic, strong) NSMutableArray<NSData *> *sourceIdentities;
- (BOOL)isEqualToResourceBytes:(NSData *)bytes;
- (void)rememberSourceIdentity:(nullable NSData *)data;
@end

@implementation MADStaticImageResource

- (instancetype)initWithEncodedData:(NSData *)encodedData
					  contentDigest:(NSData *)contentDigest
						 pixelWidth:(NSUInteger)pixelWidth
						pixelHeight:(NSUInteger)pixelHeight
						decodedBytes:(NSUInteger)decodedBytes
							 stride:(NSUInteger)stride
					pixelFormatDescription:(NSString *)format
				   retainedDecodedBytes:(NSUInteger)retainedDecodedBytes
						  nativeImage:(nullable MADReferenceImage *)nativeImage
#if !defined(__APPLE__)
					 cairoSurface:(cairo_surface_t * _Nullable)surface
#endif
{
	if (self = [super init]) {
		_encodedData = [encodedData copy];
		_contentDigest = [contentDigest copy];
		_pixelWidth = pixelWidth;
		_pixelHeight = pixelHeight;
		_decodedBytes = decodedBytes;
		_stride = stride;
		_pixelFormatDescription = [format copy];
		_encodedBytes = _encodedData.length;
		_metadataBytes = MADImageResourceMetadataBytes;
		_retainedDecodedBytes = retainedDecodedBytes;
		_nativeImage = nativeImage;
		_sourceIdentities = [NSMutableArray arrayWithCapacity:2];
#if !defined(__APPLE__)
		_cairoSurface = surface;
#endif
	}
	return self;
}

- (void)dealloc {
#if !defined(__APPLE__)
	if (_cairoSurface != NULL) {
		cairo_surface_destroy(_cairoSurface);
		_cairoSurface = NULL;
	}
#endif
	_nativeImage = nil;
}

- (nullable void *)decodedCairoSurface {
#if !defined(__APPLE__)
	return (void *)_cairoSurface;
#else
	return NULL;
#endif
}

- (BOOL)isEqualToResourceBytes:(NSData *)bytes {
	if (bytes.length != self.encodedBytes) return NO;
	return memcmp(bytes.bytes, self.encodedData.bytes, bytes.length) == 0;
}

- (void)rememberSourceIdentity:(nullable NSData *)data {
	if (data == nil) return;
	if ([data isKindOfClass:[NSMutableData class]]) return;
	for (NSData *existing in self.sourceIdentities) {
		if (existing == data) return;
	}
	if (self.sourceIdentities.count >= MADImageResourceMaxSourceIdentities) return;
	[self.sourceIdentities addObject:data];
}

@end

#pragma mark - Store

static NSString *MADImageResourceBackendName(MADImageResourceBackend backend) {
	switch (backend) {
		case MADImageResourceBackendCairo: return @"cairo";
		case MADImageResourceBackendApple: return @"apple";
		case MADImageResourceBackendValidationOnly: return @"validation-only";
	}
	return @"unknown";
}

@implementation MADImageResourceStore {
	NSMutableArray<MADStaticImageResource *> *_resources; // most recently used first
	BOOL _diagnosticsPending;
}

- (instancetype)initWithBackend:(MADImageResourceBackend)backend {
	return [self initWithBackend:backend
				decodedByteLimit:MADImageResourceDefaultDecodedByteLimit
				encodedByteLimit:MADImageResourceDefaultEncodedByteLimit
					  entryLimit:MADImageResourceDefaultEntryLimit];
}

- (instancetype)initWithBackend:(MADImageResourceBackend)backend
			   decodedByteLimit:(NSUInteger)decodedByteLimit
			   encodedByteLimit:(NSUInteger)encodedByteLimit
					 entryLimit:(NSUInteger)entryLimit {
	if (self = [super init]) {
		_backend = backend;
		_decodedByteLimit = decodedByteLimit;
		_encodedByteLimit = encodedByteLimit;
		_entryLimit = entryLimit;
		_resources = [NSMutableArray array];
		_diagnosticsPending = YES;
	}
	return self;
}

- (void)dealloc {
	if (_diagnosticsPending) [self writeDiagnosticsIfRequested];
	[self removeAllResources];
}

- (void)writeDiagnosticsIfRequested {
	const char *environmentPath = getenv("MAD_IMAGE_RESOURCE_STATS");
	if (environmentPath == NULL || *environmentPath == '\0') return;
	NSString *path = [NSString stringWithUTF8String:environmentPath];
	if (path.length == 0) return;
	NSDictionary *dictionary = @{
		@"backend": MADImageResourceBackendName(_backend),
		@"decodedByteLimit": @(_decodedByteLimit),
		@"encodedByteLimit": @(_encodedByteLimit),
		@"entryLimit": @(_entryLimit),
		@"hits": @(_hitCount),
		@"misses": @(_missCount),
		@"evictions": @(_evictionCount),
		@"decodes": @(_decodeCount),
		@"decodeFailures": @(_decodeFailureCount),
		@"bypasses": @(_bypassCount),
		@"entries": @(_resources.count),
		@"retainedDecodedBytes": @(_retainedDecodedBytes),
		@"retainedEncodedBytes": @(_retainedEncodedBytes),
		@"retainedMetadataBytes": @(_retainedMetadataBytes),
		@"retainedBytes": @(_retainedBytes),
		@"retainedDecodedHighWaterBytes": @(_retainedDecodedHighWaterBytes),
		@"retainedEncodedHighWaterBytes": @(_retainedEncodedHighWaterBytes),
		@"decodedAllocationHighWaterBytes": @(_decodedAllocationHighWaterBytes),
		@"retainedHighWaterBytes": @(_retainedHighWaterBytes),
	};
	NSError *error = nil;
	NSData *data = [NSJSONSerialization dataWithJSONObject:dictionary options:0 error:&error];
	if (data != nil) [data writeToFile:path options:NSDataWritingAtomic error:NULL];
}

- (NSUInteger)entryCount { return _resources.count; }

- (void)removeAllResources {
	[_resources removeAllObjects];
	_retainedDecodedBytes = 0;
	_retainedEncodedBytes = 0;
	_retainedMetadataBytes = 0;
	_retainedBytes = 0;
}

- (void)promoteResourceToFront:(NSUInteger)index {
	if (index == 0) return;
	MADStaticImageResource *resource = _resources[index];
	[_resources removeObjectAtIndex:index];
	[_resources insertObject:resource atIndex:0];
}

- (void)removeResourceAtIndex:(NSUInteger)index {
	MADStaticImageResource *resource = _resources[index];
	_retainedDecodedBytes -= resource.retainedDecodedBytes;
	_retainedEncodedBytes -= resource.encodedBytes;
	_retainedMetadataBytes -= resource.metadataBytes;
	_retainedBytes = _retainedDecodedBytes + _retainedEncodedBytes + _retainedMetadataBytes;
	[_resources removeObjectAtIndex:index];
	_evictionCount++;
}

- (nullable MADStaticImageResource *)resourceForPNGData:(nullable NSData *)data
												  error:(NSError * _Nullable __autoreleasing *)error {
	if (data == nil || data.length == 0) return nil; // intentional blank placeholder
	if (![data isKindOfClass:[NSData class]]) {
		if (error != NULL) {
			*error = MADImageResourceError(MADImageResourceErrorMalformedData,
				NSLocalizedString(@"The image element's data is invalid.", @"Error when an image element's image is not data."),
				NSLocalizedString(@"The stored image value is not data.", @"Failure reason when the image value has the wrong type."));
		}
		return nil;
	}
	// Fast identity hit: the same immutable data object already maps to a live
	// entry.  Retaining the source object keeps the pointer from being reused
	// for different content while the entry lives.
	for (NSUInteger index = 0; index < _resources.count; index++) {
		MADStaticImageResource *resource = _resources[index];
		for (NSData *identity in resource.sourceIdentities) {
			if (identity == data) {
				[self promoteResourceToFront:index];
				_hitCount++;
				return resource;
			}
		}
	}
	NSData *immutable = [data copy];
	if (immutable == nil) {
		if (error != NULL) {
			*error = MADImageResourceError(MADImageResourceErrorMalformedData,
				NSLocalizedString(@"The image element's data is invalid.", @"Error when the image data cannot be copied."),
				NSLocalizedString(@"The image bytes could not be snapshotted.", @"Failure reason when NSData copy returns nil."));
		}
		return nil;
	}
	// Look up by content digest only when the pointer was not already known.
	// Every hash match is verified byte-for-byte before reuse.
	NSData *digest = nil;
	for (NSUInteger index = 0; index < _resources.count; index++) {
		MADStaticImageResource *resource = _resources[index];
		if (resource.encodedBytes != immutable.length) continue;
		if (digest == nil) digest = [MADSHA256 digestOfData:immutable];
		if (![resource.contentDigest isEqualToData:digest]) continue;
		if (![resource isEqualToResourceBytes:immutable]) continue;
		[self promoteResourceToFront:index];
		[self resourceForLoggingSourceIdentity:resource data:data immutable:immutable];
		_hitCount++;
		return resource;
	}
	_missCount++;
	NSUInteger expectedWidth = 0, expectedHeight = 0;
	if (!MADInspectPNGData(immutable, &expectedWidth, &expectedHeight, error)) {
		_decodeFailureCount++;
		return nil;
	}
	if (digest == nil) digest = [MADSHA256 digestOfData:immutable];
	BOOL retainDecoded = _backend != MADImageResourceBackendValidationOnly;
	NSUInteger width = 0, height = 0, stride = 0, decodedBytes = 0;
	NSString *format = nil;
#if !defined(__APPLE__)
	cairo_surface_t *surface = NULL;
	if (_backend == MADImageResourceBackendCairo) {
		if (!MADDecodeCairoResource(immutable, expectedWidth, expectedHeight, YES,
									&surface, &width, &height, &stride, &format, error)) {
			_decodeFailureCount++;
			return nil;
		}
	} else if (_backend == MADImageResourceBackendValidationOnly) {
		if (!MADDecodeCairoResource(immutable, expectedWidth, expectedHeight, NO,
									NULL, &width, &height, &stride, &format, error)) {
			_decodeFailureCount++;
			return nil;
		}
	} else {
		if (error != NULL) {
			*error = MADImageResourceError(MADImageResourceErrorUnsupportedFormat,
				NSLocalizedString(@"The image resource backend is unavailable.", @"Error when an Apple image backend is requested on a headless platform."),
				NSLocalizedString(@"The selected image backend is not available on this platform.", @"Failure reason when the backend is unavailable."));
		}
		_decodeFailureCount++;
		return nil;
	}
	decodedBytes = stride * height;
	MADReferenceImage *nativeImage = nil;
#else
	MADReferenceImage *nativeImage = nil;
	if (_backend == MADImageResourceBackendApple) {
		if (!MADDecodeAppleResource(immutable, expectedWidth, expectedHeight, YES,
									&nativeImage, &width, &height, &stride, &format, error)) {
			_decodeFailureCount++;
			return nil;
		}
		decodedBytes = stride * height;
	} else if (_backend == MADImageResourceBackendValidationOnly) {
		if (!MADDecodeAppleResource(immutable, expectedWidth, expectedHeight, NO,
									NULL, &width, &height, &stride, &format, error)) {
			_decodeFailureCount++;
			return nil;
		}
		decodedBytes = stride * height;
	} else {
		// The Cairo surface backend is only compiled in the headless build.
		if (error != NULL) {
			*error = MADImageResourceError(MADImageResourceErrorUnsupportedFormat,
				NSLocalizedString(@"The image resource backend is unavailable.", @"Error when a Cairo image backend is requested on Apple."),
				NSLocalizedString(@"The selected image backend is not available on this platform.", @"Failure reason when the backend is unavailable."));
		}
		_decodeFailureCount++;
		return nil;
	}
#endif
	_decodeCount++;
	if (decodedBytes > _decodedAllocationHighWaterBytes) _decodedAllocationHighWaterBytes = decodedBytes;
	NSUInteger retainedDecoded = retainDecoded ? decodedBytes : 0;
	MADStaticImageResource *resource =
		[[MADStaticImageResource alloc] initWithEncodedData:immutable
											  contentDigest:digest
												 pixelWidth:width
												pixelHeight:height
											   decodedBytes:decodedBytes
													 stride:stride
									 pixelFormatDescription:format ?: @"unknown"
									  retainedDecodedBytes:retainedDecoded
												nativeImage:nativeImage
#if !defined(__APPLE__)
											 cairoSurface:(_backend == MADImageResourceBackendCairo ? surface : NULL)
#endif
		];
	[resource rememberSourceIdentity:data];
	BOOL fits = _entryLimit > 0 &&
				retainedDecoded <= _decodedByteLimit &&
				resource.encodedBytes <= _encodedByteLimit;
	if (!fits) {
		_bypassCount++;
		return resource;
	}
	while (_resources.count >= _entryLimit ||
		   _retainedDecodedBytes + retainedDecoded > _decodedByteLimit ||
		   _retainedEncodedBytes + resource.encodedBytes > _encodedByteLimit) {
		if (_resources.count == 0) break;
		[self removeResourceAtIndex:_resources.count - 1];
	}
	if (_resources.count >= _entryLimit ||
		_retainedDecodedBytes + retainedDecoded > _decodedByteLimit ||
		_retainedEncodedBytes + resource.encodedBytes > _encodedByteLimit) {
		_bypassCount++;
		return resource;
	}
	[_resources insertObject:resource atIndex:0];
	_retainedDecodedBytes += retainedDecoded;
	_retainedEncodedBytes += resource.encodedBytes;
	_retainedMetadataBytes += resource.metadataBytes;
	_retainedBytes = _retainedDecodedBytes + _retainedEncodedBytes + _retainedMetadataBytes;
	if (_retainedDecodedBytes > _retainedDecodedHighWaterBytes) _retainedDecodedHighWaterBytes = _retainedDecodedBytes;
	if (_retainedEncodedBytes > _retainedEncodedHighWaterBytes) _retainedEncodedHighWaterBytes = _retainedEncodedBytes;
	if (_retainedBytes > _retainedHighWaterBytes) _retainedHighWaterBytes = _retainedBytes;
	return resource;
}

- (void)resourceForLoggingSourceIdentity:(MADStaticImageResource *)resource
									data:(NSData *)data
							   immutable:(NSData *)immutable {
	[resource rememberSourceIdentity:data];
	if (immutable != data) [resource rememberSourceIdentity:immutable];
}

@end
