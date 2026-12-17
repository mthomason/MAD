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
#import "RptqDocumentElement+Extras.h"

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
								 byteTight.retainedDecodedBytes + byteTight.retainedEncodedBytes + byteTight.retainedMetadataBytes);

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

@end
