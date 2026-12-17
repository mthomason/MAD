//
//  MADDocumentObjectDataReferenceImageTests.m
//  MADTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Characterization coverage for MADDocumentObjectDataReferenceImage: the handle over an
//  image element.  It simply hands back the element's `image`.
//
//  This file also pins the image's journey through the portable store.  The element
//  declares `UIImage *image` (RptqDocumentElementImage.h) and the designer assigns a
//  UIImage (RptqDocument+Extras.m, addDocumentObject:...), while the store's Blob column
//  holds PNG bytes (MADStore.m's binder and reader; the legacy converter writes the same
//  form).  RptqDocumentElementImage (Extras) converts between the two at the attribute
//  boundary, so the picture set in memory is the picture read back after a reopen.
//

#include <TargetConditionals.h>
#import <XCTest/XCTest.h>
#if TARGET_OS_OSX
#import <AppKit/AppKit.h>
#else
#import <UIKit/UIImage.h>
#import <UIKit/UIGraphics.h>
#import <UIKit/UIColor.h>
#endif
#import <CoreGraphics/CGContext.h>

#import "MADDocumentObjectDataReference.h"
#import "MADDocumentObjectType.h"
#import "MADImageResource.h"
#import "MADPrintPageElement.h"
#import "MADPrintPageElement+Constructor.h"
#import "MADReportLineRepresentation.h"
#import "MADStore.h"
#import "RptqStoreContext.h"
#import "RptqDocumentElementImage.h"
#import "RptqDocumentElementImage+Extras.h"
#import "RptqQueryField.h"
#include <arpa/inet.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#import "RptqDocumentElement+Extras.h"

static volatile int32_t MADReviewTrackedDataLive = 0;
static volatile int32_t MADReviewTrackedDataDeallocated = 0;

/// An immutable NSData with independently allocated backing storage whose
/// lifetime is tracked independently of the resource store's accounting.
@interface MADReviewTrackedData : NSData
- (instancetype)initWithBytes:(const void *)bytes length:(NSUInteger)length;
@end

@implementation MADReviewTrackedData {
	uint8_t *_storage;
	NSUInteger _length;
}

- (instancetype)initWithBytes:(const void *)bytes length:(NSUInteger)length {
	if (self != nil) {
		_length = length;
		_storage = malloc(length > 0 ? length : 1);
		if (bytes != NULL && length > 0) memcpy(_storage, bytes, length);
		__atomic_add_fetch(&MADReviewTrackedDataLive, 1, __ATOMIC_SEQ_CST);
	}
	return self;
}

- (NSUInteger)length { return _length; }
- (const void *)bytes { return _storage; }
- (id)copyWithZone:(NSZone *)zone {
	(void)zone;
	return self;
}

- (void)dealloc {
	__atomic_sub_fetch(&MADReviewTrackedDataLive, 1, __ATOMIC_SEQ_CST);
	__atomic_add_fetch(&MADReviewTrackedDataDeallocated, 1, __ATOMIC_SEQ_CST);
	free(_storage);
	_storage = NULL;
}

@end

/// A minimal image-element item double with a controlled pngData object.
@interface MADReviewImageSourceItem : NSObject
@property (nonatomic, assign) int16_t type;
@property (nonatomic, assign) long long identifier;
@property (nonatomic, weak) NSData *sourceData;
@end
@implementation MADReviewImageSourceItem
- (MADPrintPageElementType)documentObjectType { return (MADPrintPageElementType)self.type; }
- (NSData *)pngData { return self.sourceData; }
@end

@interface MADReviewFieldImageDatasource : NSObject <MADPrintPageRendererDataSourceProtocol>
@property (nonatomic, strong) NSDictionary *rowData;
@property (nonatomic, assign) NSUInteger columnReads;
@property (nonatomic, copy) NSString *lastColumn;
@end
@implementation MADReviewFieldImageDatasource
- (NSArray<MADResult *> *)groupLevelKeys:(int64_t)rowID { return @[]; }
- (NSArray<MADResult *> *)groupKeys:(int64_t)rowID groupNumber:(int64_t)groupNumber { return @[]; }
- (NSArray<NSString *> *)groupLevelKeyNames { return @[]; }
- (NSDictionary<NSString *, MADResult *> *)dataForRow:(NSUInteger)rowID error:(NSError *__autoreleasing *)error { return nil; }
- (NSDictionary *)dataForRowReportFirst { return nil; }
- (NSDictionary *)dataForRowReportLast { return nil; }
- (NSDictionary *)dataForRowPageFirst:(NSUInteger)pageIndex { return nil; }
- (NSDictionary *)dataForRowPageLast:(NSUInteger)pageIndex { return nil; }
- (NSDictionary *)dataForRow:(NSUInteger)rowID column:(NSString *)columnKey error:(NSError *__autoreleasing *)error {
	self.columnReads++;
	self.lastColumn = columnKey;
	if (error != NULL) *error = nil;
	return self.rowData;
}
- (NSArray<__kindof NSDictionary *> *)dataForGroups:(NSArray *)groupKeys groupID:(int64_t)groupID { return @[]; }
- (__kindof NSObject<NSCopying> *)dataForRows:(NSArray *)rowIDs column:(NSString *)columnKey
									   groups:(NSArray *)groupKeys function:(MTAggregateFunctionType)function
									  groupBy:(MTAggregateGroupByType)groupBy { return nil; }
- (NSUInteger)rowIDFirstOfReport { return 1; }
- (NSUInteger)rowIDLastOfReport { return 1; }
- (NSUInteger)rowIDFirstOfPage:(NSUInteger)page { return 1; }
- (NSUInteger)rowIDLastOfPage:(NSUInteger)page { return 1; }
- (NSArray<NSNumber *> *)rowIDsForPage:(NSUInteger)pageIndex { return @[]; }
- (void)updatePrintingReportFormatter { }
@end

@interface MADDocumentObjectDataReferenceImageTests : XCTestCase
@property (nonatomic, strong) NSURL *directory;
@end

@implementation MADDocumentObjectDataReferenceImageTests

- (void)setUp {
	[super setUp];
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
	[[NSFileManager defaultManager] createDirectoryAtPath:directory
							 withIntermediateDirectories:YES
											  attributes:nil
												   error:NULL];
	self.directory = [NSURL fileURLWithPath:directory isDirectory:YES];
}

- (void)tearDown {
	[[NSFileManager defaultManager] removeItemAtURL:self.directory error:NULL];
	[super tearDown];
}

#pragma mark - Fixture

- (RptqStoreContext *)openContextAtPath:(NSString *)name {
	NSURL *url = [self.directory URLByAppendingPathComponent:name];
	MADStore *store = [MADStore storeWithURL:url];
	NSError *error = nil;
	XCTAssertTrue([store openWithError:&error], @"open failed: %@", error);
	return [RptqStoreContext contextWithStore:store];
}

- (MADElementImage *)onePixelImage {
#if TARGET_OS_OSX
	NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
																	pixelsWide:1
																	pixelsHigh:1
																 bitsPerSample:8
															   samplesPerPixel:4
																	  hasAlpha:YES
																	  isPlanar:NO
																colorSpaceName:NSCalibratedRGBColorSpace
																   bytesPerRow:4
																  bitsPerPixel:32];
	[NSGraphicsContext saveGraphicsState];
	[NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:rep]];
	[[NSColor redColor] setFill];
	NSRectFill(NSMakeRect(0, 0, 1, 1));
	[NSGraphicsContext restoreGraphicsState];
	NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize(1, 1)];
	[image addRepresentation:rep];
	return image;
#else
	UIGraphicsBeginImageContextWithOptions(CGSizeMake(1, 1), NO, 1);
	[[UIColor redColor] setFill];
	UIRectFill(CGRectMake(0, 0, 1, 1));
	UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
	UIGraphicsEndImageContext();
	return image;
#endif
}

- (NSData *)pngRepresentationOfImage:(MADElementImage *)image {
#if TARGET_OS_OSX
	CGImageRef cgImage = [image CGImageForProposedRect:NULL context:nil hints:nil];
	if (!cgImage) return nil;
	NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithCGImage:cgImage];
	return [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
#else
	return UIImagePNGRepresentation(image);
#endif
}

// The two images are the same picture when both redraw to the same pixels in one
// common format.  PNG bytes are not stable across a decode/re-encode, so comparing
// the encodings would fail on the encoding, not the picture.
- (NSData *)redrawnPixelsOfImage:(MADElementImage *)image {
#if TARGET_OS_OSX
	CGImageRef cgImage = [image CGImageForProposedRect:NULL context:nil hints:nil];
#else
	CGImageRef cgImage = image.CGImage;
#endif
	if (!cgImage) return nil;
	size_t width = CGImageGetWidth(cgImage), height = CGImageGetHeight(cgImage);
	if (width == 0 || height == 0) return nil;
	NSMutableData *pixels = [NSMutableData dataWithLength:width * height * 4];
	CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
	CGContextRef context = CGBitmapContextCreate(pixels.mutableBytes, width, height, 8, width * 4, space,
												 kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
	CGColorSpaceRelease(space);
	if (!context) return nil;
	CGContextDrawImage(context, CGRectMake(0, 0, width, height), cgImage);
	CGContextRelease(context);
	return pixels;
}

- (MADDocumentObjectDataReferenceImage *)referenceForElement:(RptqDocumentElementImage *)element {
	return (MADDocumentObjectDataReferenceImage *)[MADDocumentObjectDataReference newDocumentObjectDataReference:nil
																										 delegate:nil
																											 page:1
																											 item:element
																										   itemID:3];
}

#pragma mark - Tests

- (void)testFactoryReturnsImageReference {
	RptqStoreContext *context = [self openContextAtPath:@"factory.sqlite"];
	XCTAssertTrue([context loadAllWithError:NULL]);
	RptqDocumentElementImage *element = (RptqDocumentElementImage *)[context insertObjectForEntity:@"RptqDocumentElementImage" identifier:0];
	element.type = MADPrintPageElementTypeImage;

	MADDocumentObjectDataReferenceImage *reference = [self referenceForElement:element];

	XCTAssertEqualObjects(NSStringFromClass([reference class]), @"MADDocumentObjectDataReferenceImage");
	XCTAssertEqual(reference.type, MADPrintPageElementTypeImage);
}

- (void)testImageIsNilWhenTheElementHasNone {
	RptqStoreContext *context = [self openContextAtPath:@"unset.sqlite"];
	XCTAssertTrue([context loadAllWithError:NULL]);
	RptqDocumentElementImage *element = (RptqDocumentElementImage *)[context insertObjectForEntity:@"RptqDocumentElementImage" identifier:0];
	element.type = MADPrintPageElementTypeImage;

	MADDocumentObjectDataReferenceImage *reference = [self referenceForElement:element];

	XCTAssertNil(reference.image);
}

- (void)testImageIsTheElementImageWhileInMemory {
	RptqStoreContext *context = [self openContextAtPath:@"memory.sqlite"];
	XCTAssertTrue([context loadAllWithError:NULL]);
	MADElementImage *image = [self onePixelImage];
	RptqDocumentElementImage *element = (RptqDocumentElementImage *)[context insertObjectForEntity:@"RptqDocumentElementImage" identifier:0];
	element.type = MADPrintPageElementTypeImage;
	element.image = image;

	MADDocumentObjectDataReferenceImage *reference = [self referenceForElement:element];

	// The setter stores the picture as PNG bytes and the getter decodes them, so the
	// element hands back the same picture, not the same object.
	XCTAssertTrue([reference.image isKindOfClass:[MADElementImage class]]);
	XCTAssertEqualObjects([self redrawnPixelsOfImage:reference.image], [self redrawnPixelsOfImage:image]);
}

- (void)testTheStoredBlobIsTheImagesPNGData {
	RptqStoreContext *context = [self openContextAtPath:@"wireformat.sqlite"];
	XCTAssertTrue([context loadAllWithError:NULL]);
	MADElementImage *image = [self onePixelImage];
	RptqDocumentElementImage *element = (RptqDocumentElementImage *)[context insertObjectForEntity:@"RptqDocumentElementImage" identifier:0];
	element.type = MADPrintPageElementTypeImage;
	element.image = image;

	// The store's wire format for the attribute: what a save would bind and a read
	// would hand back is the PNG encoding of the image, not the image or NULL.
	NSData *stored = [element.backingObject attributeValue:@"image"];
	XCTAssertTrue([stored isKindOfClass:[NSData class]]);
	XCTAssertEqualObjects(stored, [self pngRepresentationOfImage:image]);
}

- (void)testImageSurvivesSaveAndReopen {
	RptqStoreContext *context = [self openContextAtPath:@"persistence.sqlite"];
	XCTAssertTrue([context loadAllWithError:NULL]);
	MADElementImage *image = [self onePixelImage];
	RptqDocumentElementImage *element = (RptqDocumentElementImage *)[context insertObjectForEntity:@"RptqDocumentElementImage" identifier:0];
	element.type = MADPrintPageElementTypeImage;
	element.image = image;
	int64_t elementIdentifier = element.identifier;

	NSError *error = nil;
	XCTAssertTrue([context save:&error], @"save failed: %@", error);

	RptqStoreContext *reread = [self openContextAtPath:@"persistence.sqlite"];
	XCTAssertTrue([reread loadAllWithError:&error], @"load failed: %@", error);
	RptqDocumentElementImage *readElement = (RptqDocumentElementImage *)[reread objectForEntity:@"RptqDocumentElementImage"
																					  identifier:elementIdentifier];

	XCTAssertNotNil(readElement);
	// The picture set before the save is the picture the reopened document hands back.
	XCTAssertTrue([readElement.image isKindOfClass:[MADElementImage class]]);
	XCTAssertEqualObjects([self redrawnPixelsOfImage:readElement.image], [self redrawnPixelsOfImage:image]);
}

- (void)testInvalidImageBytesReadAsNoImage {
	RptqStoreContext *context = [self openContextAtPath:@"invalid.sqlite"];
	XCTAssertTrue([context loadAllWithError:NULL]);
	RptqDocumentElementImage *element = (RptqDocumentElementImage *)[context insertObjectForEntity:@"RptqDocumentElementImage" identifier:0];
	element.type = MADPrintPageElementTypeImage;
	[element setPngData: [@"not a PNG image" dataUsingEncoding: NSUTF8StringEncoding]];

	MADDocumentObjectDataReferenceImage *reference = [self referenceForElement:element];

	XCTAssertNil(reference.image, @"undecodable image bytes are absent rather than drawn as a placeholder");
}

- (NSData *)onePixelPNG {
	return [[NSData alloc] initWithBase64EncodedString:
			@"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
											   options: 0];
}

static uint32_t MADReviewReferencedCRC32(const uint8_t *bytes, NSUInteger length) {
	uint32_t crc = 0xFFFFFFFFu;
	for (NSUInteger i = 0; i < length; i++) {
		crc ^= bytes[i];
		for (int bit = 0; bit < 8; bit++) {
			crc = (crc >> 1) ^ (0xEDB88320u & (uint32_t)(-(int32_t)(crc & 1u)));
		}
	}
	return crc ^ 0xFFFFFFFFu;
}

static void MADReviewAppendPNGChunk(NSMutableData *png, const char *kind, const uint8_t *bytes, NSUInteger length) {
	uint32_t beLength = htonl((uint32_t)length);
	[png appendBytes:&beLength length:4];
	[png appendBytes:kind length:4];
	[png appendBytes:bytes length:length];
	uint32_t crc = MADReviewReferencedCRC32((const uint8_t *)kind, 4);
	if (length > 0) {
		uint8_t *combined = malloc(4 + length);
		memcpy(combined, kind, 4);
		memcpy(combined + 4, bytes, length);
		crc = MADReviewReferencedCRC32(combined, 4 + length);
		free(combined);
	}
	uint32_t beCRC = htonl(crc);
	[png appendBytes:&beCRC length:4];
}

static NSData *MADReviewSyntheticPNG(uint32_t width, uint32_t height, uint8_t bitDepth, uint8_t colorType) {
	uint8_t ihdr[13] = { 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
	ihdr[0] = (uint8_t)(width >> 24); ihdr[1] = (uint8_t)(width >> 16);
	ihdr[2] = (uint8_t)(width >> 8); ihdr[3] = (uint8_t)width;
	ihdr[4] = (uint8_t)(height >> 24); ihdr[5] = (uint8_t)(height >> 16);
	ihdr[6] = (uint8_t)(height >> 8); ihdr[7] = (uint8_t)height;
	ihdr[8] = bitDepth; ihdr[9] = colorType;
	NSMutableData *png = [NSMutableData dataWithBytes:"\x89PNG\r\n\x1a\n" length:8];
	MADReviewAppendPNGChunk(png, "IHDR", ihdr, 13);
	static const uint8_t idat[2] = { 0x78, 0x9c };
	MADReviewAppendPNGChunk(png, "IDAT", idat, sizeof(idat));
	static const uint8_t empty[1] = { 0 };
	MADReviewAppendPNGChunk(png, "IEND", empty, 0);
	return [png copy];
}

- (NSData *)solidRGBA_PNGWidth:(size_t)width height:(size_t)height {
#if TARGET_OS_OSX
	NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL
																	pixelsWide:(NSInteger)width
																	pixelsHigh:(NSInteger)height
																 bitsPerSample:8
															   samplesPerPixel:4
																	  hasAlpha:YES
																	  isPlanar:NO
																colorSpaceName:NSCalibratedRGBColorSpace
																   bytesPerRow:(NSInteger)(width * 4)
																  bitsPerPixel:32];
	[NSGraphicsContext saveGraphicsState];
	[NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:rep]];
	[[NSColor colorWithCalibratedRed:0.2 green:0.4 blue:0.6 alpha:1.0] setFill];
	NSRectFill(NSMakeRect(0, 0, (CGFloat)width, (CGFloat)height));
	[NSGraphicsContext restoreGraphicsState];
	return [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
#else
	UIGraphicsBeginImageContextWithOptions(CGSizeMake((CGFloat)width, (CGFloat)height), YES, 1.0);
	[[UIColor colorWithRed:0.2 green:0.4 blue:0.6 alpha:1.0] setFill];
	UIRectFill(CGRectMake(0, 0, (CGFloat)width, (CGFloat)height));
	UIImage *image = UIGraphicsGetImageFromCurrentImageContext();
	UIGraphicsEndImageContext();
	return UIImagePNGRepresentation(image);
#endif
}

- (void)testValidatedOriginalPNGBytesAreExposedToBytesConsumers {
	RptqStoreContext *context = [self openContextAtPath:@"validated-bytes.sqlite"];
	XCTAssertTrue([context loadAllWithError:NULL]);
	NSData *png = [self onePixelPNG];
	RptqDocumentElementImage *element = (RptqDocumentElementImage *)[context insertObjectForEntity:@"RptqDocumentElementImage" identifier:0];
	element.type = MADPrintPageElementTypeImage;
	[element setPngData: png];
	MADDocumentObjectDataReferenceImage *reference = [self referenceForElement:element];

	MADPrintPageElement *drawing = [MADPrintPageElement newDocumentObject:reference];
	XCTAssertNil(drawing.renderError);
	XCTAssertTrue([drawing isKindOfClass:[MADPrintPageElementImage class]]);
	MADPrintPageElementImage *imageElement = (MADPrintPageElementImage *)drawing;
	XCTAssertEqualObjects([imageElement renderedImageData], png,
						  @"Apple exposes the original validated PNG bytes, not a re-encoded bitmap");
	MADStaticImageResource *resource = [imageElement staticImageResource];
	XCTAssertNotNil(resource);
	XCTAssertEqualObjects(resource.encodedData, png);
	XCTAssertNotNil(resource.nativeImage, @"native drawing still uses a decoded native image");
	MADReportLineRepresentation *line = [[MADReportLineRepresentation alloc]
										 initWithObject:imageElement
												   type:MADPrintPageElementTypeImage
												  frame:CGRectMake(0, 0, 20, 20)];
	XCTAssertEqualObjects([line imageData], png, @"the line seam carries the validated bytes on Apple");
	XCTAssertEqual([line staticImageResource], resource);
}

- (void)testPlaceholderAndMalformedImagesOnApple {
	RptqStoreContext *context = [self openContextAtPath:@"failure.sqlite"];
	XCTAssertTrue([context loadAllWithError:NULL]);
	NSData *good = [self onePixelPNG];
	NSMutableData *corrupt = [good mutableCopy];
	((uint8_t *)corrupt.mutableBytes)[corrupt.length - 5] ^= 0xFF;
	NSArray<NSData *> *badPayloads = @[
		[@"not a PNG image" dataUsingEncoding: NSUTF8StringEncoding],
		[good subdataWithRange: NSMakeRange(0, good.length / 2)],
		[corrupt copy],
		[good subdataWithRange: NSMakeRange(0, 8)],
	];
	NSArray<NSNumber *> *codes = @[
		@(MADImageResourceErrorUnsupportedFormat),
		@(MADImageResourceErrorTruncatedData),
		@(MADImageResourceErrorMalformedData),
		@(MADImageResourceErrorTruncatedData),
	];
	for (NSUInteger index = 0; index < badPayloads.count; index++) {
		RptqDocumentElementImage *element = (RptqDocumentElementImage *)[context insertObjectForEntity:@"RptqDocumentElementImage" identifier:0];
		element.type = MADPrintPageElementTypeImage;
		[element setPngData: badPayloads[index]];
		MADDocumentObjectDataReferenceImage *reference = [self referenceForElement:element];
		MADPrintPageElement *drawing = [MADPrintPageElement newDocumentObject:reference];
		XCTAssertNotNil(drawing.renderError, @"malformed payload %lu fails explicitly", (unsigned long)index);
		XCTAssertEqualObjects(drawing.renderError.domain, MADReportRenderErrorDomain);
		XCTAssertEqual(drawing.renderError.code, MADReportRenderErrorPageBuildFailed);
		XCTAssertEqualObjects(drawing.renderError.userInfo[MADReportRenderOperationErrorKey], @"image");
		XCTAssertEqualObjects(drawing.renderError.userInfo[MADReportRenderPageIndexErrorKey], @1);
		XCTAssertEqualObjects(drawing.renderError.userInfo[MADReportRenderElementIdentifierErrorKey], @(element.identifier));
		NSError *underlying = drawing.renderError.userInfo[NSUnderlyingErrorKey];
		XCTAssertEqualObjects(underlying.domain, MADImageResourceErrorDomain);
		XCTAssertEqual(underlying.code, [codes[index] integerValue]);
		XCTAssertGreaterThan(drawing.renderError.localizedFailureReason.length, (NSUInteger)0);
		XCTAssertNil([(MADPrintPageElementImage *)drawing renderedImageData]);
	}

	RptqDocumentElementImage *nilElement = (RptqDocumentElementImage *)[context insertObjectForEntity:@"RptqDocumentElementImage" identifier:0];
	nilElement.type = MADPrintPageElementTypeImage;
	MADPrintPageElement *nilDrawing = [MADPrintPageElement newDocumentObject:[self referenceForElement:nilElement]];
	XCTAssertNil(nilDrawing.renderError, @"nil data is a legitimate blank placeholder");
	XCTAssertNil([(MADPrintPageElementImage *)nilDrawing renderedImageData]);

	RptqDocumentElementImage *emptyElement = (RptqDocumentElementImage *)[context insertObjectForEntity:@"RptqDocumentElementImage" identifier:0];
	emptyElement.type = MADPrintPageElementTypeImage;
	[emptyElement setPngData: [NSData data]];
	MADPrintPageElement *emptyDrawing = [MADPrintPageElement newDocumentObject:[self referenceForElement:emptyElement]];
	XCTAssertNil(emptyDrawing.renderError, @"zero-length data is a legitimate blank placeholder");
	XCTAssertNil([(MADPrintPageElementImage *)emptyDrawing renderedImageData]);
}

- (void)testAppleResourceStoreReusesOneDecodedNativeImage {
	NSData *png = [self onePixelPNG];
	NSData *independent = [NSData dataWithBytes:png.bytes length:png.length];
	XCTAssertNotEqual(independent, png, @"the equal-payload fixture is an independent data object");
	MADImageResourceStore *store = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendApple];
	NSError *error = nil;
	MADStaticImageResource *first = [store resourceForPNGData:png error:&error];
	XCTAssertNotNil(first);
	XCTAssertNil(error);
	XCTAssertNotNil(first.nativeImage);
	XCTAssertNil([first decodedCairoSurface]);
	XCTAssertEqual(store.decodeCount, (NSUInteger)1);
	MADStaticImageResource *second = [store resourceForPNGData:independent error:&error];
	XCTAssertEqual(second, first, @"equal bytes reuse the decoded native image");
	XCTAssertEqual(second.nativeImage, first.nativeImage);
	XCTAssertEqual(store.decodeCount, (NSUInteger)1);
	XCTAssertEqual(store.hitCount, (NSUInteger)1);
	XCTAssertEqual(store.entryCount, (NSUInteger)1);
	XCTAssertGreaterThan(store.retainedDecodedBytes, (NSUInteger)0);

	MADImageResourceStore *validateOnly = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendValidationOnly];
	MADStaticImageResource *validated = [validateOnly resourceForPNGData:png error:&error];
	XCTAssertNotNil(validated);
	XCTAssertNil(validated.nativeImage, @"validation-only releases the decoded image");
	XCTAssertEqual(validated.retainedDecodedBytes, (NSUInteger)0);
	XCTAssertEqualObjects(validated.encodedData, png);
	XCTAssertEqual(validateOnly.retainedDecodedBytes, (NSUInteger)0);
	XCTAssertEqual(validateOnly.retainedEncodedBytes, png.length);
}

- (NSArray<NSData *> *)coloredPixelPNGs {
	NSArray<NSString *> *encodings = @[
		@"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR42mP4z8AAAAMBAQD3A0FDAAAAAElFTkSuQmCC",
		@"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR42mNg+M8AAAICAQBF9FLUAAAAAElFTkSuQmCC",
		@"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR42mNgYPgPAAEDAQA2dBFAAAAAAElFTkSuQmCC",
	];
	NSMutableArray<NSData *> *result = [NSMutableArray array];
	for (NSString *encoding in encodings) {
		[result addObject:[[NSData alloc] initWithBase64EncodedString:encoding options:0]];
	}
	return result;
}

- (void)testAppleResourceStoreEvictsAtLowLimitsAndReleasesOnTeardown {
	NSArray<NSData *> *pngs = [self coloredPixelPNGs];
	NSData *red = pngs[0], *green = pngs[1], *blue = pngs[2];
	MADImageResourceStore *probe = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendApple];
	NSError *error = nil;
	MADStaticImageResource *measured = [probe resourceForPNGData:red error:&error];
	XCTAssertNotNil(measured);
	NSUInteger decoded = measured.decodedBytes;
	XCTAssertGreaterThan(decoded, (NSUInteger)0);

	// Entry ceiling with low test-only limits: LRU eviction and exact accounting.
	MADStaticImageResource *keptAfterEviction = nil;
	__weak MADStaticImageResource *releasedResource = nil;
	@autoreleasepool {
		MADImageResourceStore *entryTight = [[MADImageResourceStore alloc]
			initWithBackend:MADImageResourceBackendApple
			 decodedByteLimit:decoded * 8
			 encodedByteLimit:1024 * 1024
				   entryLimit:1];
		MADStaticImageResource *first = [entryTight resourceForPNGData:red error:&error];
		MADStaticImageResource *second = [entryTight resourceForPNGData:green error:&error];
		XCTAssertNotNil(first);
		XCTAssertNotNil(second);
		XCTAssertEqual(entryTight.entryCount, (NSUInteger)1);
		XCTAssertEqual(entryTight.evictionCount, (NSUInteger)1);
		XCTAssertEqualObjects(second.encodedData, green);
		XCTAssertEqual(entryTight.retainedDecodedBytes, second.retainedDecodedBytes);
		XCTAssertEqual(entryTight.retainedEncodedBytes, green.length);
		XCTAssertEqual(entryTight.retainedMetadataBytes, MADImageResourceMetadataBytes);
		XCTAssertLessThanOrEqual(entryTight.retainedDecodedHighWaterBytes, decoded * 8);
		keptAfterEviction = second;

		// Decoded-byte ceiling with a larger entry limit: adding a second image
		// evicts the least recently used one and never exceeds the accounting bound.
		MADImageResourceStore *byteTight = [[MADImageResourceStore alloc]
			initWithBackend:MADImageResourceBackendApple
			 decodedByteLimit:decoded + 1
			 encodedByteLimit:1024 * 1024
				   entryLimit:8];
		MADStaticImageResource *a = [byteTight resourceForPNGData:red error:&error];
		MADStaticImageResource *b = [byteTight resourceForPNGData:green error:&error];
		XCTAssertNotNil(a);
		XCTAssertNotNil(b);
		XCTAssertEqual(byteTight.entryCount, (NSUInteger)1);
		XCTAssertEqual(byteTight.evictionCount, (NSUInteger)1);
		XCTAssertLessThanOrEqual(byteTight.retainedDecodedBytes, decoded + 1);
		XCTAssertLessThanOrEqual(byteTight.retainedBytes,
								 byteTight.retainedDecodedBytes + byteTight.retainedEncodedBytes + byteTight.retainedMetadataBytes + byteTight.retainedIndexBytes);

		// Oversized-for-cache decode bypasses retention but remains usable.
		MADImageResourceStore *bypass = [[MADImageResourceStore alloc]
			initWithBackend:MADImageResourceBackendApple
			 decodedByteLimit:1
			 encodedByteLimit:1024 * 1024
				   entryLimit:8];
		MADStaticImageResource *large = [bypass resourceForPNGData:blue error:&error];
		XCTAssertNotNil(large);
		XCTAssertEqual(bypass.entryCount, (NSUInteger)0);
		XCTAssertEqual(bypass.bypassCount, (NSUInteger)1);
		XCTAssertEqual(bypass.retainedDecodedBytes, (NSUInteger)0);
		XCTAssertEqual(bypass.retainedEncodedBytes, (NSUInteger)0);
		XCTAssertEqual(bypass.decodedAllocationHighWaterBytes, large.decodedBytes);

		[entryTight removeAllResources];
		XCTAssertEqual(entryTight.entryCount, (NSUInteger)0);
		XCTAssertEqual(entryTight.retainedDecodedBytes, (NSUInteger)0);
		XCTAssertEqual(entryTight.retainedEncodedBytes, (NSUInteger)0);
		XCTAssertEqual(entryTight.retainedMetadataBytes, (NSUInteger)0);

		MADImageResourceStore *temporaryStore = [[MADImageResourceStore alloc]
			initWithBackend:MADImageResourceBackendApple];
		MADStaticImageResource *temporary = [temporaryStore resourceForPNGData:blue error:&error];
		XCTAssertNotNil(temporary);
		releasedResource = temporary;
	}
	XCTAssertNotNil(keptAfterEviction, @"an evicted resource held by its caller remains valid");
	XCTAssertNotNil(keptAfterEviction.nativeImage);
	XCTAssertNil(releasedResource, @"resources are released when their operation owner and callers tear down");
}

- (void)testResourceStoreDoesNotRetainEqualSourceAliases {
	NSData *templatePNG = [self onePixelPNG];
	const void *bytes = templatePNG.bytes;
	NSUInteger length = templatePNG.length;
	XCTAssertGreaterThan(length, (NSUInteger)0);

	NSData *plainA = [[NSData alloc] initWithBytes:bytes length:length];
	NSData *plainB = [[NSData alloc] initWithBytes:bytes length:length];
	XCTAssertNotEqual(plainA, plainB);
	XCTAssertNotEqual(plainA.bytes, plainB.bytes);
	uintptr_t aStart = (uintptr_t)plainA.bytes, aEnd = aStart + plainA.length;
	uintptr_t bStart = (uintptr_t)plainB.bytes, bEnd = bStart + plainB.length;
	XCTAssertFalse(aStart < bEnd && bStart < aEnd, @"independent backing ranges are disjoint");
	XCTAssertEqual([plainA copy], plainA, @"an ordinary immutable NSData copy returns the same object");

	int32_t liveBefore = __atomic_load_n(&MADReviewTrackedDataLive, __ATOMIC_SEQ_CST);
	int32_t deallocBefore = __atomic_load_n(&MADReviewTrackedDataDeallocated, __ATOMIC_SEQ_CST);
	@autoreleasepool {
		MADImageResourceStore *store = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendApple
																		decodedByteLimit:1024 * 1024
																		encodedByteLimit:1024 * 1024
																			  entryLimit:32];
		MADStaticImageResource *first = nil;
		@autoreleasepool {
			MADReviewTrackedData *a = [[MADReviewTrackedData alloc] initWithBytes:bytes length:length];
			MADReviewTrackedData *b = [[MADReviewTrackedData alloc] initWithBytes:bytes length:length];
			MADReviewTrackedData *c = [[MADReviewTrackedData alloc] initWithBytes:bytes length:length];
			MADReviewTrackedData *d = [[MADReviewTrackedData alloc] initWithBytes:bytes length:length];
			BOOL distinct = a != b && b != c && c != d && a.bytes != b.bytes && b.bytes != c.bytes && c.bytes != d.bytes;
			XCTAssertTrue(distinct);
			MADReviewTrackedData *copyOfA = [a copy];
			XCTAssertTrue(copyOfA == a, @"a tracked immutable copy returns itself");
			copyOfA = nil;
			NSError *error = nil;
			first = [store resourceForPNGData:a error:&error];
			MADStaticImageResource *second = [store resourceForPNGData:b error:&error];
			MADStaticImageResource *third = [store resourceForPNGData:c error:&error];
			MADStaticImageResource *fourth = [store resourceForPNGData:d error:&error];
			XCTAssertNotNil(first);
			XCTAssertNil(error);
			XCTAssertEqual(second, first);
			XCTAssertEqual(third, first);
			XCTAssertEqual(fourth, first);
			XCTAssertEqual(store.decodeCount, (NSUInteger)1);
			XCTAssertEqual(store.missCount, (NSUInteger)1);
			XCTAssertEqual(store.hitCount, (NSUInteger)3);
			XCTAssertEqual(store.retainedEncodedBytes, length);

			NSMutableData *mutable = [NSMutableData dataWithBytes:bytes length:length];
			XCTAssertEqual([store resourceForPNGData:mutable error:&error], first);
			mutable.length = 4;
			XCTAssertNil([store resourceForPNGData:mutable error:&error], @"a mutated buffer never becomes an identity hit");
		}
		XCTAssertEqual(__atomic_load_n(&MADReviewTrackedDataLive, __ATOMIC_SEQ_CST), liveBefore + 1,
					   @"distinct equal source aliases must be released; only the canonical payload remains");
		XCTAssertTrue([first.encodedData isEqualToData:templatePNG]);
		first = nil;
		[store removeAllResources];
	}
	XCTAssertEqual(__atomic_load_n(&MADReviewTrackedDataLive, __ATOMIC_SEQ_CST), liveBefore,
				   @"pool drain and operation teardown release the canonical payload");
	XCTAssertEqual(__atomic_load_n(&MADReviewTrackedDataDeallocated, __ATOMIC_SEQ_CST), deallocBefore + 4,
				   @"each tracked buffer deallocates exactly once");
}

- (void)testSupportedImagePathDoesNotRetainEqualSourceAliases {
	NSData *templatePNG = [self onePixelPNG];
	const void *bytes = templatePNG.bytes;
	NSUInteger length = templatePNG.length;
	int32_t liveBefore = __atomic_load_n(&MADReviewTrackedDataLive, __ATOMIC_SEQ_CST);
	int32_t deallocBefore = __atomic_load_n(&MADReviewTrackedDataDeallocated, __ATOMIC_SEQ_CST);
	@autoreleasepool {
		MADImageResourceStore *store = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendApple];
		MADReportLineRepresentation *lineA = nil;
		MADReportLineRepresentation *lineB = nil;
		@autoreleasepool {
			MADReviewTrackedData *firstData = [[MADReviewTrackedData alloc] initWithBytes:bytes length:length];
			MADReviewTrackedData *secondData = [[MADReviewTrackedData alloc] initWithBytes:bytes length:length];
			MADReviewImageSourceItem *itemA = [[MADReviewImageSourceItem alloc] init];
			itemA.type = (int16_t)MADPrintPageElementTypeImage;
			itemA.identifier = 41;
			itemA.sourceData = firstData;
			MADReviewImageSourceItem *itemB = [[MADReviewImageSourceItem alloc] init];
			itemB.type = (int16_t)MADPrintPageElementTypeImage;
			itemB.identifier = 42;
			itemB.sourceData = secondData;
			MADDocumentObjectDataReference *refA = [MADDocumentObjectDataReference newDocumentObjectDataReference:nil
																										delegate:nil
																											page:0
																											item:(id)itemA
																										itemID:41];
			MADDocumentObjectDataReference *refB = [MADDocumentObjectDataReference newDocumentObjectDataReference:nil
																										delegate:nil
																											page:0
																											item:(id)itemB
																										itemID:42];
			[refA setImageResourceStore:store];
			[refB setImageResourceStore:store];
			MADPrintPageElementImage *drawingA = (MADPrintPageElementImage *)[MADPrintPageElement newDocumentObject:refA];
			MADPrintPageElementImage *drawingB = (MADPrintPageElementImage *)[MADPrintPageElement newDocumentObject:refB];
			lineA = [[MADReportLineRepresentation alloc] initWithObject:drawingA
																  type:MADPrintPageElementTypeImage
																 frame:CGRectMake(0.0, 0.0, 20.0, 20.0)];
			lineB = [[MADReportLineRepresentation alloc] initWithObject:drawingB
																  type:MADPrintPageElementTypeImage
																 frame:CGRectMake(0.0, 0.0, 20.0, 20.0)];
			XCTAssertNil(drawingA.renderError);
			XCTAssertNil(drawingB.renderError);
			XCTAssertEqualObjects([lineA imageData], templatePNG);
			XCTAssertEqualObjects([lineB imageData], templatePNG);
			XCTAssertNotNil([lineA staticImageResource]);
			XCTAssertEqual([lineA staticImageResource], [lineB staticImageResource]);
			XCTAssertEqual(store.decodeCount, (NSUInteger)1);
			XCTAssertEqual(store.hitCount, (NSUInteger)1);
			XCTAssertEqual(store.retainedEncodedBytes, length);
		}
		XCTAssertEqual(__atomic_load_n(&MADReviewTrackedDataLive, __ATOMIC_SEQ_CST), liveBefore + 1,
					   @"the second element's equal source buffer must not be retained as an alias");
		XCTAssertEqual([lineA staticImageResource].encodedData.length, length);
		lineA = nil;
		lineB = nil;
		[store removeAllResources];
	}
	XCTAssertEqual(__atomic_load_n(&MADReviewTrackedDataLive, __ATOMIC_SEQ_CST), liveBefore,
				   @"page/line/store teardown releases every tracked image buffer");
	XCTAssertEqual(__atomic_load_n(&MADReviewTrackedDataDeallocated, __ATOMIC_SEQ_CST), deallocBefore + 2,
				   @"both tracked source buffers deallocate exactly once after teardown");
}

- (void)testResourceStoreDoesNotWriteEnvironmentDiagnostics {
	NSString *directory = NSTemporaryDirectory();
	NSString *missingPath = [directory stringByAppendingPathComponent:
							 [NSString stringWithFormat:@"missing-stats-%@.json", NSUUID.UUID.UUIDString]];
	NSString *sentinelPath = [directory stringByAppendingPathComponent:
							  [NSString stringWithFormat:@"sentinel-stats-%@.json", NSUUID.UUID.UUIDString]];
	NSData *sentinel = [@"disposable sentinel bytes" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertTrue([sentinel writeToFile:sentinelPath options:NSDataWritingAtomic error:NULL]);
	NSData *png = [self onePixelPNG];
	NSError *error = nil;

	setenv("MAD_IMAGE_RESOURCE_STATS", missingPath.fileSystemRepresentation, 1);
	@autoreleasepool {
		MADImageResourceStore *store = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendApple];
		MADStaticImageResource *resource = [store resourceForPNGData:png error:&error];
		XCTAssertNotNil(resource);
		XCTAssertNil(error);
	}
	XCTAssertFalse([[NSFileManager defaultManager] fileExistsAtPath:missingPath],
				   @"a normal build creates no file named by MAD_IMAGE_RESOURCE_STATS");

	setenv("MAD_IMAGE_RESOURCE_STATS", sentinelPath.fileSystemRepresentation, 1);
	@autoreleasepool {
		MADImageResourceStore *store = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendApple];
		MADStaticImageResource *resource = [store resourceForPNGData:png error:&error];
		XCTAssertNotNil(resource);
		XCTAssertEqual([store resourceForPNGData:png error:&error], resource);
		XCTAssertEqual(store.decodeCount, (NSUInteger)1);
		MADImageResourceStore *failing = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendApple];
		NSError *failure = nil;
		XCTAssertNil([failing resourceForPNGData:[@"not png" dataUsingEncoding:NSUTF8StringEncoding] error:&failure]);
		XCTAssertNotNil(failure);
	}
	unsetenv("MAD_IMAGE_RESOURCE_STATS");
	XCTAssertEqualObjects([NSData dataWithContentsOfFile:sentinelPath], sentinel,
						  @"normal builds ignore MAD_IMAGE_RESOURCE_STATS and leave an existing sentinel byte-identical");
	[[NSFileManager defaultManager] removeItemAtPath:sentinelPath error:NULL];
}


- (void)testAppleFieldImagePresentationResolvesSelectedBytesAndNull {
	RptqStoreContext *context = [self openContextAtPath:@"field-image-apple.sqlite"];
	XCTAssertTrue([context loadAllWithError:NULL]);
	RptqQueryField *field = (RptqQueryField *)[context insertObjectForEntity:@"RptqQueryField" identifier:0];
	field.outputKey = @"photo";
	NSData *png = [self pngRepresentationOfImage:[self onePixelImage]];
	RptqDocumentElementImage *element = (RptqDocumentElementImage *)[context insertObjectForEntity:@"RptqDocumentElementImage" identifier:0];
	element.type = MADPrintPageElementTypeImage;
	element.presentation = MADImageElementPresentationFieldPNG;
	element.referencesField = field;
	[element setPngData:nil];

	MADReviewFieldImageDatasource *datasource = [[MADReviewFieldImageDatasource alloc] init];
	datasource.rowData = @{ @"photo" : png };
	MADDocumentObjectDataReference *reference =
		[MADDocumentObjectDataReference newDocumentObjectDataReference:datasource delegate:nil page:0 item:element itemID:7];
	MADImageResourceStore *store = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendApple];
	[reference setImageResourceStore:store];
	MADPrintPageElementImage *drawing = (MADPrintPageElementImage *)[MADPrintPageElement newDocumentObject:reference];
	XCTAssertNil(drawing.renderError);
	XCTAssertEqual(datasource.columnReads, (NSUInteger)1);
	XCTAssertEqualObjects(datasource.lastColumn, @"photo");
	XCTAssertEqualObjects([drawing renderedImageData], png, @"Apple field image exposes the validated original bytes");
	XCTAssertNotNil([drawing valueForKey:@"image"], @"the Apple drawing object carries the decoded native image");
	XCTAssertEqual(store.decodeCount, (NSUInteger)1);

	MADDocumentObjectDataReference *secondReference =
		[MADDocumentObjectDataReference newDocumentObjectDataReference:datasource delegate:nil page:0 item:element itemID:8];
	[secondReference setImageResourceStore:store];
	MADPrintPageElementImage *second = (MADPrintPageElementImage *)[MADPrintPageElement newDocumentObject:secondReference];
	XCTAssertNil(second.renderError);
	XCTAssertEqual(store.decodeCount, (NSUInteger)1, @"Apple field placements reuse validated content by digest");
	XCTAssertEqual(store.hitCount, (NSUInteger)1);

	datasource.rowData = @{ @"photo" : [NSNull null] };
	MADPrintPageElementImage *blank = (MADPrintPageElementImage *)[MADPrintPageElement newDocumentObject:secondReference];
	XCTAssertNil(blank.renderError, @"SQL NULL is blank geometry on Apple");
	XCTAssertNil([blank renderedImageData]);
	XCTAssertNil([blank valueForKey:@"image"]);
}


- (void)testAppleFieldPNGAdmissionBoundariesAlignmentAndCachedHits {
	// Apple plans 2048-wide 8-bit RGBA at stride 8192 and counts the decoded
	// buffer plus the complete-pixel validation copy: 16 MiB at 1024 rows.
	// Cairo plans one 16 MiB buffer at 2048 rows.  Default field ceilings are
	// 8 MiB encoded and 16 MiB planned pixel buffers (no threshold change).
	@autoreleasepool {
		MADImageResourceStore *belowStore = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendApple];
		NSData *below = [self solidRGBA_PNGWidth:2048 height:1023];
		NSError *error = nil;
		MADStaticImageResource *belowResource = [belowStore resourceForFieldPNGData:below error:&error];
		XCTAssertNotNil(belowResource, @"2048x1023 real RGBA PNG below Apple's 16 MiB planned limit is admitted");
		XCTAssertNil(error);
		XCTAssertEqual(belowStore.plannedPixelBufferHighWaterBytes, (NSUInteger)(2 * 8192 * 1023));
		XCTAssertEqual(belowResource.pixelWidth, (NSUInteger)2048);
		XCTAssertEqual(belowResource.pixelHeight, (NSUInteger)1023);
		[belowStore removeAllResources];
	}
	@autoreleasepool {
		MADImageResourceStore *atStore = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendApple];
		NSData *at = [self solidRGBA_PNGWidth:2048 height:1024];
		NSError *error = nil;
		MADStaticImageResource *atResource = [atStore resourceForFieldPNGData:at error:&error];
		XCTAssertNotNil(atResource, @"2048x1024 real RGBA PNG exactly at 16 MiB planned is admitted on Apple");
		XCTAssertNil(error);
		XCTAssertEqual(atStore.plannedPixelBufferHighWaterBytes, (NSUInteger)(16 * 1024 * 1024));
		XCTAssertEqual(atStore.fieldEncodedByteLimit, (NSUInteger)(8 * 1024 * 1024));
		XCTAssertEqual(atStore.fieldPixelBufferByteLimit, (NSUInteger)(16 * 1024 * 1024));
		[atStore removeAllResources];
	}
	@autoreleasepool {
		MADImageResourceStore *aboveStore = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendApple];
		NSData *above = [self solidRGBA_PNGWidth:2048 height:1025];
		NSError *error = nil;
		XCTAssertNil([aboveStore resourceForFieldPNGData:above error:&error],
					 @"2048x1025 real RGBA PNG one row above 16 MiB planned is refused before decode");
		XCTAssertEqualObjects(error.domain, MADImageResourceErrorDomain);
		XCTAssertEqual(error.code, MADImageResourceErrorResourceLimitExceeded);
		XCTAssertEqual(aboveStore.decodeCount, (NSUInteger)0);
		XCTAssertTrue([error.localizedFailureReason containsString:@"16"]);
	}
	// 16-bit RGBA plans conservatively at 8 bytes/pixel: 1024x1025 has a
	// 4-byte-plan combined size of 8 MiB (would pass) but an 8-byte plan of
	// 16,793,600 bytes (above 16 MiB), so it must be refused before decode.
	MADImageResourceStore *sixteenStore = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendApple];
	NSError *error = nil;
	NSData *sixteen = MADReviewSyntheticPNG(1024, 1025, 16, 6);
	XCTAssertNil([sixteenStore resourceForFieldPNGData:sixteen error:&error],
				 @"16-bit RGBA 1024x1025 is planned at 8 bytes/pixel and refused before decode");
	XCTAssertEqual(error.code, MADImageResourceErrorResourceLimitExceeded);
	XCTAssertEqual(sixteenStore.decodeCount, (NSUInteger)0);
	// Alignment: 1025-wide RGBA aligns to a 4160-byte Apple row stride; height
	// 2017 gives 2*4160*2017 = 16,781,440 > 16 MiB, whereas unaligned
	// 2*4100*2017 = 16,539,400 would have passed.  Refusal proves alignment.
	error = nil;
	NSData *aligned = MADReviewSyntheticPNG(1025, 2017, 8, 6);
	XCTAssertNil([sixteenStore resourceForFieldPNGData:aligned error:&error],
				 @"Apple 64-byte row alignment is included in planned pixel admission");
	XCTAssertEqual(error.code, MADImageResourceErrorResourceLimitExceeded);
	XCTAssertEqual(sixteenStore.decodeCount, (NSUInteger)0);
	// Same saved 2048x2048 RGBA report that headless Cairo admits at exactly
	// 16,777,216 planned bytes is refused on Apple (33,554,432 combined); this
	// is the documented cross-platform difference, not a silent threshold change.
	error = nil;
	NSData *cairoBoundary = MADReviewSyntheticPNG(2048, 2048, 8, 6);
	XCTAssertNil([sixteenStore resourceForFieldPNGData:cairoBoundary error:&error],
				 @"2048x2048 8-bit RGBA admitted on Cairo is refused on Apple by the 2x planned limit");
	XCTAssertEqual(error.code, MADImageResourceErrorResourceLimitExceeded);
	XCTAssertEqual(sixteenStore.decodeCount, (NSUInteger)0);
	// Field pixel admission is enforced on Apple cache hits too; a resource
	// cached through the static path under larger limits cannot bypass it.
	MADImageResourceStore *cachedStore = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendApple
		decodedByteLimit:1024 * 1024 encodedByteLimit:1024 * 1024 entryLimit:32
		smallObjectEntryLimit:32 smallObjectByteAllowance:0
		fieldEncodedByteLimit:1024 * 1024 fieldPixelBufferByteLimit:127];
	error = nil;
	NSData *one = [self onePixelPNG];
	XCTAssertNotNil([cachedStore resourceForPNGData:one error:&error]);
	XCTAssertNil(error);
	XCTAssertEqual(cachedStore.decodeCount, (NSUInteger)1);
	error = nil;
	XCTAssertNil([cachedStore resourceForFieldPNGData:one error:&error],
				 @"Apple field pixel ceiling is enforced on a cached hit");
	XCTAssertEqual(error.code, MADImageResourceErrorResourceLimitExceeded);
	XCTAssertEqual(cachedStore.decodeCount, (NSUInteger)1);
}

@end
