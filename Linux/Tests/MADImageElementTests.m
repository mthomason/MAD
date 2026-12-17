//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADImageElementTests.m
//  Linux/Tests
//
//  The image element's headless render path.  The element is already stored as
//  PNG bytes; off Apple the model type is those bytes (MADElementImage), so a
//  picture set on the element reaches the data reference unchanged, the drawing
//  object answers it as -renderedImageData, and the line representation -- the
//  seam every exporter reads -- carries it to the formats.
//

#import "MADTestSupport.h"

#import <MAD/MADDocumentObjectDataReference.h>
#import <MAD/MADDocumentObjectType.h>
#import <MAD/MADImageResource.h>
#import <MAD/MADPrintPageElement.h>
#import <MAD/MADPrintPageElement+Constructor.h>
#import <MAD/MADReportLineRepresentation.h>
#import <MAD/MADStore.h>
#import <MAD/RptqDocumentElementImage.h>
#import <MAD/RptqQueryField.h>
#import <MAD/MADPrintPageElement.h>
#import <MAD/RptqStoreContext.h>

#include <stdint.h>
#include <zlib.h>
#include <arpa/inet.h>
#include <stdlib.h>
#include <string.h>

static volatile int32_t MADTrackedImageDataLive = 0;
static volatile int32_t MADTrackedImageDataDeallocated = 0;

/// An immutable NSData with independently allocated backing storage whose
/// lifetime is tracked independently of the resource store's accounting.
@interface MADTrackedImageData : NSData
- (instancetype)initWithBytes:(const void *)bytes length:(NSUInteger)length;
@end

@implementation MADTrackedImageData {
	uint8_t *_storage;
	NSUInteger _length;
}

- (instancetype)initWithBytes:(const void *)bytes length:(NSUInteger)length {
	// GNUstep NSData's -init asks subclasses to implement
	// initWithBytesNoCopy:length:freeWhenDone:, so initialize directly.
	if (self != nil) {
		_length = length;
		_storage = malloc(length > 0 ? length : 1);
		if (bytes != NULL && length > 0) memcpy(_storage, bytes, length);
		__atomic_add_fetch(&MADTrackedImageDataLive, 1, __ATOMIC_SEQ_CST);
	}
	return self;
}

- (NSUInteger)length { return _length; }
- (const void *)bytes { return _storage; }

- (id)copyWithZone:(NSZone *)zone {
	(void)zone;
	// An immutable NSData's copy may legitimately return itself (retained).
	return [self retain];
}

- (void)dealloc {
	__atomic_sub_fetch(&MADTrackedImageDataLive, 1, __ATOMIC_SEQ_CST);
	__atomic_add_fetch(&MADTrackedImageDataDeallocated, 1, __ATOMIC_SEQ_CST);
	free(_storage);
	_storage = NULL;
	[super dealloc];
}

@end

/// A minimal image-element item double with a controlled pngData object.
@interface MADReviewImageSourceItem : NSObject
@property (nonatomic, assign) int16_t type;
@property (nonatomic, assign) long long identifier;
@property (nonatomic, assign) NSData *sourceData;
@end
@implementation MADReviewImageSourceItem
- (MADPrintPageElementType)documentObjectType { return (MADPrintPageElementType)self.type; }
- (NSData *)pngData { return self.sourceData; }
@end

/// A real 1x1 transparent PNG -- the wire format the image column carries.
static NSData *MADImageOnePixelPNG(void) {
	static NSData *data = nil;
	if (data == nil) {
		data = [[NSData alloc] initWithBase64EncodedString:
				@"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
												   options: 0];
	}
	return data;
}

static NSURL *makeTempDirectory(void) {
	NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
	NSURL *directory = [NSURL fileURLWithPath:path isDirectory:YES];
	[[NSFileManager defaultManager] createDirectoryAtURL:directory
							 withIntermediateDirectories:YES
											  attributes:nil
												   error:nil];
	return directory;
}

static RptqStoreContext *openContextAtPath(NSURL *directory, NSString *name) {
	MADStore *store = [MADStore storeWithURL:[directory URLByAppendingPathComponent:name]];
	MAD_PASS([store openWithError:NULL], "the store opens");
	return [RptqStoreContext contextWithStore:store];
}

static RptqDocumentElementImage *imageElement(RptqStoreContext *context, NSData *png) {
	RptqDocumentElementImage *element = (RptqDocumentElementImage *)[context insertObjectForEntity:@"RptqDocumentElementImage" identifier:0];
	element.type = MADPrintPageElementTypeImage;
	element.image = png;
	return element;
}

static MADDocumentObjectDataReference *referenceFor(RptqDocumentElementImage *element) {
	return [MADDocumentObjectDataReference newDocumentObjectDataReference:nil
																 delegate:nil
																	 page:1
																	 item:element
																   itemID:7];
}

#pragma mark - Tests

static void testTheReferenceHandsBackTheStoredPNG(void) {
	NSURL *directory = makeTempDirectory();
	RptqStoreContext *context = openContextAtPath(directory, @"reference.sqlite");
	MAD_PASS([context loadAllWithError:NULL], "the context loads");
	NSData *png = MADImageOnePixelPNG();
	MAD_PASS(png.length > 0, "the fixture decodes to PNG bytes");

	MADDocumentObjectDataReference *reference = referenceFor(imageElement(context, png));

	MAD_PASS_EQUAL(NSStringFromClass([reference class]), @"MADDocumentObjectDataReferenceImage",
				   "the factory returns the image reference");
	MAD_PASS_EQUAL(((MADDocumentObjectDataReferenceImage *)reference).image, png,
				   "the reference hands back the element's PNG bytes");

	[[NSFileManager defaultManager] removeItemAtURL:directory error:nil];
}

static void testTheDrawingObjectAnswersTheStoredPNG(void) {
	NSURL *directory = makeTempDirectory();
	RptqStoreContext *context = openContextAtPath(directory, @"drawing.sqlite");
	MAD_PASS([context loadAllWithError:NULL], "the context loads");
	NSData *png = MADImageOnePixelPNG();

	MADDocumentObjectDataReference *reference = referenceFor(imageElement(context, png));
	MADPrintPageElement *drawingObject = [MADPrintPageElement newDocumentObject:reference];

	MAD_PASS_EQUAL(NSStringFromClass([drawingObject class]), @"MADPrintPageElementImage",
				   "the constructor builds the image drawing object");
	MAD_PASS_EQUAL([(MADPrintPageElementImage *)drawingObject renderedImageData], png,
				   "the drawing object answers the stored PNG as its rendered image data");

	[[NSFileManager defaultManager] removeItemAtURL:directory error:nil];
}

static void testTheDrawingObjectAnswersNilWithoutAnImage(void) {
	NSURL *directory = makeTempDirectory();
	RptqStoreContext *context = openContextAtPath(directory, @"empty.sqlite");
	MAD_PASS([context loadAllWithError:NULL], "the context loads");

	MADDocumentObjectDataReference *reference = referenceFor(imageElement(context, nil));
	MADPrintPageElement *drawingObject = [MADPrintPageElement newDocumentObject:reference];

	MAD_PASS([(MADPrintPageElementImage *)drawingObject renderedImageData] == nil,
			 "an element without a picture has no rendered image data");

	[[NSFileManager defaultManager] removeItemAtURL:directory error:nil];
}

static void testTheLineRepresentationCarriesTheImage(void) {
	NSURL *directory = makeTempDirectory();
	RptqStoreContext *context = openContextAtPath(directory, @"line.sqlite");
	MAD_PASS([context loadAllWithError:NULL], "the context loads");
	NSData *png = MADImageOnePixelPNG();

	MADDocumentObjectDataReference *reference = referenceFor(imageElement(context, png));
	MADPrintPageElement *drawingObject = [MADPrintPageElement newDocumentObject:reference];
	MADReportLineRepresentation *line = [[MADReportLineRepresentation alloc]
										 initWithObject:drawingObject
												   type:MADPrintPageElementTypeImage
												  frame:CGRectMake(0.0, 0.0, 96.0, 64.0)];

	MAD_PASS([line text] == nil, "an image line has no text");
	MAD_PASS_EQUAL([line imageData], png, "the line representation carries the PNG for the exporters");

	[[NSFileManager defaultManager] removeItemAtURL:directory error:nil];
}

static void testATextLineHasNoImageData(void) {
	MADReportLineRepresentation *line = [[MADReportLineRepresentation alloc]
										 initWithObject:@"Hello"
												   type:MADPrintPageElementTypeLabelStatic
												  frame:CGRectMake(0.0, 0.0, 120.0, 20.0)];
	MAD_PASS([line imageData] == nil, "a text line has no image data");
}

static NSData *MADImagePNGColor(unsigned char red, unsigned char green, unsigned char blue) {
	static NSString * const encodedRed = @"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC";
	static NSString * const encodedGreen = @"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNg+M8AAAICAQB7CYF4AAAAAElFTkSuQmCC";
	static NSString * const encodedBlue = @"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgYPgPAAEDAQAIicLsAAAAAElFTkSuQmCC";
	NSString *encoded = red > 128 ? encodedRed : (green > 128 ? encodedGreen : encodedBlue);
	return [[NSData alloc] initWithBase64EncodedString: encoded options: 0];
}

static void testImagePlaceholdersAreBlankWithoutError(void) {
	NSURL *directory = makeTempDirectory();
	RptqStoreContext *context = openContextAtPath(directory, @"placeholder.sqlite");
	MAD_PASS([context loadAllWithError:NULL], "the context loads");

	RptqDocumentElementImage *nilElement = imageElement(context, nil);
	MADPrintPageElement *nilDrawing = [MADPrintPageElement newDocumentObject:referenceFor(nilElement)];
	MAD_PASS(nilDrawing.renderError == nil, "a nil image is a legitimate blank placeholder");
	MAD_PASS([(MADPrintPageElementImage *)nilDrawing renderedImageData] == nil,
			 "a nil placeholder exposes no image bytes");

	RptqDocumentElementImage *emptyElement = imageElement(context, [NSData data]);
	MADPrintPageElement *emptyDrawing = [MADPrintPageElement newDocumentObject:referenceFor(emptyElement)];
	MAD_PASS(emptyDrawing.renderError == nil, "a zero-length image is a legitimate blank placeholder");
	MAD_PASS([(MADPrintPageElementImage *)emptyDrawing renderedImageData] == nil,
			 "a zero-length placeholder exposes no image bytes");

	[[NSFileManager defaultManager] removeItemAtURL:directory error:nil];
}

static void assertImageFailure(NSData *badData, NSInteger expectedUnderlyingCode, const char *label) {
	NSURL *directory = makeTempDirectory();
	RptqStoreContext *context = openContextAtPath(directory, [NSString stringWithFormat:@"failure-%s.sqlite", label]);
	MAD_PASS([context loadAllWithError:NULL], "the context loads");
	RptqDocumentElementImage *element = imageElement(context, badData);
	MADDocumentObjectDataReference *reference = [MADDocumentObjectDataReference newDocumentObjectDataReference:nil
																										  delegate:nil
																											  page:3
																											  item:element
																											itemID:11];
	MADPrintPageElement *drawing = [MADPrintPageElement newDocumentObject:reference];
	MAD_PASS(drawing.renderError != nil, "%s image reports a render error", label);
	MAD_PASS_EQUAL(drawing.renderError.domain, MADReportRenderErrorDomain, "%s uses the render domain", label);
	MAD_PASS(drawing.renderError.code == MADReportRenderErrorPageBuildFailed,
			 "%s is a page build failure", label);
	MAD_PASS_EQUAL(drawing.renderError.userInfo[MADReportRenderOperationErrorKey], @"image",
				   "%s names the image operation", label);
	MAD_PASS_EQUAL(drawing.renderError.userInfo[MADReportRenderPageIndexErrorKey], @3,
				   "%s names the page", label);
	MAD_PASS_EQUAL(drawing.renderError.userInfo[MADReportRenderElementIdentifierErrorKey],
				   @(element.identifier), "%s names the element", label);
	NSError *underlying = drawing.renderError.userInfo[NSUnderlyingErrorKey];
	MAD_PASS_EQUAL(underlying.domain, MADImageResourceErrorDomain, "%s keeps the decoder error domain", label);
	MAD_PASS(underlying.code == expectedUnderlyingCode, "%s keeps the decoder error code (%ld)", label,
			 (long)underlying.code);
	MAD_PASS(drawing.renderError.localizedDescription.length > 0 &&
			 drawing.renderError.localizedFailureReason.length > 0,
			 "%s carries a readable stable reason", label);
	MAD_PASS([(MADPrintPageElementImage *)drawing renderedImageData] == nil,
			 "%s exposes no image bytes", label);
	[[NSFileManager defaultManager] removeItemAtURL:directory error:nil];
}

static void testInvalidTruncatedAndCorruptImagesFailExplicitly(void) {
	NSData *good = MADImageOnePixelPNG();
	NSData *notPNG = [@"not a PNG image" dataUsingEncoding:NSUTF8StringEncoding];
	assertImageFailure(notPNG, MADImageResourceErrorUnsupportedFormat, "not-png");

	NSData *truncated = [good subdataWithRange:NSMakeRange(0, good.length / 2)];
	assertImageFailure(truncated, MADImageResourceErrorTruncatedData, "truncated");

	NSMutableData *corrupt = [good mutableCopy];
	uint8_t *bytes = corrupt.mutableBytes;
	bytes[corrupt.length - 5] ^= 0xFF;
	assertImageFailure([corrupt copy], MADImageResourceErrorMalformedData, "corrupt-crc");

	// A valid-looking signature with a truncated chunk header must still fail.
	NSData *signatureOnly = [good subdataWithRange:NSMakeRange(0, 8)];
	assertImageFailure(signatureOnly, MADImageResourceErrorTruncatedData, "signature-only");
}

static void testResourceStoreDeduplicatesContentWithBoundedLru(void) {
	NSData *red = MADImagePNGColor(255, 0, 0);
	NSData *redIndependent = MADImagePNGColor(255, 0, 0);
	NSData *green = MADImagePNGColor(0, 255, 0);
	NSData *blue = MADImagePNGColor(0, 0, 255);
	MAD_PASS(red != redIndependent && [red isEqualToData:redIndependent],
			 "the equal-payload fixtures are independent data objects");

	MADImageResourceStore *store = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo
																 decodedByteLimit:1024 * 1024
																 encodedByteLimit:1024 * 1024
																	   entryLimit:2];
	NSError *error = nil;
	NSMutableArray *keepAlive = [NSMutableArray array];
	MADStaticImageResource *first = [store resourceForPNGData:red error:&error];
	[keepAlive addObject:first ?: [NSNull null]];
	MAD_PASS(first != nil && error == nil, "a valid PNG decodes");
	MAD_PASS(first.pixelWidth == 1 && first.pixelHeight == 1, "the decoded dimensions are recorded");
	MAD_PASS(first.stride > 0 && first.decodedBytes == first.stride * first.pixelHeight,
			 "stride and decoded bytes are accounted");
	MAD_PASS(first.pixelFormatDescription.length > 0, "the pixel format is recorded");
	MAD_PASS([first decodedCairoSurface] != NULL, "the Cairo backend retains one decoded surface");
	MAD_PASS(first.encodedBytes == red.length && first.metadataBytes == MADImageResourceMetadataBytes,
			 "encoded bytes and metadata are accounted separately");
	MAD_PASS_EQUAL([first encodedData], red, "the immutable encoded bytes are preserved");
	MAD_PASS(store.missCount == 1 && store.decodeCount == 1 && store.entryCount == 1,
			 "the first placement misses and decodes once");

	MADStaticImageResource *samePointer = [store resourceForPNGData:red error:&error];
	MAD_PASS(samePointer == first, "the same source object reuses the resource without rehashing");
	MADStaticImageResource *equalContent = [store resourceForPNGData:redIndependent error:&error];
	MAD_PASS(equalContent == first, "an independent element with equal bytes shares the resource");
	MAD_PASS(store.hitCount == 2 && store.decodeCount == 1,
			 "equal content is decoded once across independent elements");

	MADStaticImageResource *second = [store resourceForPNGData:green error:&error];
	[keepAlive addObject:second ?: [NSNull null]];
	MAD_PASS(second != nil && second != first, "distinct bytes create a distinct resource");
	MAD_PASS(store.entryCount == 2 && store.evictionCount == 0,
			 "two entries fit the configured entry limit");
	MAD_PASS(store.retainedDecodedBytes == first.retainedDecodedBytes + second.retainedDecodedBytes &&
			 store.retainedEncodedBytes == first.encodedBytes + second.encodedBytes &&
			 store.retainedMetadataBytes == 2 * MADImageResourceMetadataBytes,
			 "retained decoded, encoded and metadata bytes are summed");

	// Mutating a caller-owned mutable buffer must never masquerade as a hit.
	NSMutableData *mutable = [green mutableCopy];
	MADStaticImageResource *fromMutable = [store resourceForPNGData:mutable error:&error];
	MAD_PASS(fromMutable == second, "mutable equal bytes still reuse the content resource by value");
	NSUInteger decodesBefore = store.decodeCount;
	mutable.length = 5;
	NSError *mutableError = nil;
	MAD_PASS([store resourceForPNGData:mutable error:&mutableError] == nil && mutableError != nil,
			 "a mutated buffer does not alias the earlier resource");
	MAD_PASS(store.decodeCount == decodesBefore, "the invalid mutation does not decode");
	MAD_PASS(store.decodeFailureCount >= 1, "the invalid mutation counts as a decode failure");

	MADStaticImageResource *third = [store resourceForPNGData:blue error:&error];
	[keepAlive addObject:third ?: [NSNull null]];
	MAD_PASS(third != nil, "a third distinct image still decodes");
	MAD_PASS(store.entryCount == 2 && store.evictionCount == 1,
			 "the least recently used entry is evicted at the entry ceiling");
	MAD_PASS(store.retainedDecodedBytes == second.retainedDecodedBytes + third.retainedDecodedBytes &&
			 store.retainedIndexBytes == 2 * MADImageResourceIndexBytes &&
			 store.retainedBytes == store.retainedDecodedBytes + store.retainedEncodedBytes +
				store.retainedMetadataBytes + store.retainedIndexBytes,
			 "eviction removes only the evicted entry's accounting");
	MAD_PASS([first decodedCairoSurface] != NULL,
			 "an evicted resource held by its caller remains valid");
	MAD_PASS(store.retainedDecodedHighWaterBytes >= store.retainedDecodedBytes &&
			 store.retainedHighWaterBytes >= store.retainedBytes,
			 "high-water accounting covers retained resources");

	[store removeAllResources];
	MAD_PASS(store.entryCount == 0 && store.retainedDecodedBytes == 0 &&
			 store.retainedEncodedBytes == 0 && store.retainedMetadataBytes == 0,
			 "operation teardown releases retained accounting");
	// Keep the resources alive through removal so the surfaces stay valid while inspected.
	MAD_PASS(first != nil && second != nil && third != nil, "callers keep their resource references");
}

static void testResourceStoreBypassesOversizeContentAndSupportsValidationOnly(void) {
	NSData *red = MADImagePNGColor(255, 0, 0);
	MADImageResourceStore *tight = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo
																  decodedByteLimit:1
																  encodedByteLimit:1024 * 1024
																		entryLimit:32];
	NSError *error = nil;
	MADStaticImageResource *bypassed = [tight resourceForPNGData:red error:&error];
	MAD_PASS(bypassed != nil && error == nil, "a valid image larger than the reuse budget still works");
	MAD_PASS(tight.entryCount == 0 && tight.bypassCount == 1 && tight.decodeCount == 1,
			 "an oversized-for-cache resource bypasses retention");
	MAD_PASS(tight.retainedDecodedBytes == 0 && tight.retainedEncodedBytes == 0,
			 "a bypassed resource retains nothing in the store");
	MAD_PASS([bypassed decodedCairoSurface] != NULL, "the bypassed resource is still decoded for its caller");
	MAD_PASS(tight.decodedAllocationHighWaterBytes == bypassed.decodedBytes,
			 "the decoded allocation high-water records the decode");
	MADStaticImageResource *bypassedAgain = [tight resourceForPNGData:red error:&error];
	MAD_PASS(bypassedAgain != nil && tight.bypassCount == 2 && tight.decodeCount == 2,
			 "an uncached resource is re-decoded on a later placement");
	MAD_PASS([bypassedAgain decodedCairoSurface] != NULL, "the later placement is valid too");

	MADImageResourceStore *encodedTight = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo
																		decodedByteLimit:1024 * 1024
																		encodedByteLimit:red.length - 1
																			  entryLimit:32];
	MADStaticImageResource *encodedBypass = [encodedTight resourceForPNGData:red error:&error];
	MAD_PASS(encodedBypass != nil && encodedTight.entryCount == 0 && encodedTight.bypassCount == 1,
			 "the encoded-byte budget is an independent retention bound");

	MADImageResourceStore *byteTight = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo
																		decodedByteLimit:bypassed.decodedBytes + 1
																		encodedByteLimit:1024 * 1024
																			  entryLimit:8];
	NSData *green = MADImagePNGColor(0, 255, 0);
	MADStaticImageResource *byteFirst = [byteTight resourceForPNGData:red error:&error];
	MADStaticImageResource *byteSecond = [byteTight resourceForPNGData:green error:&error];
	MAD_PASS(byteFirst != nil && byteSecond != nil, "two images decode under a low decoded-byte limit");
	MAD_PASS(byteTight.entryCount == 1 && byteTight.evictionCount == 1,
			 "the decoded-byte ceiling evicts the least recently used entry before exceeding the limit");
	MAD_PASS(byteTight.retainedDecodedBytes <= byteTight.decodedByteLimit &&
			 byteTight.retainedBytes == byteTight.retainedDecodedBytes +
				byteTight.retainedEncodedBytes + byteTight.retainedMetadataBytes +
				byteTight.retainedIndexBytes,
			 "retained bytes stay within the decoded ceiling and remain accounted exactly");
	MAD_PASS(byteTight.retainedDecodedHighWaterBytes <= byteTight.decodedByteLimit,
			 "retained decoded high-water stays within the configured ceiling");

	MADImageResourceStore *validateOnly = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendValidationOnly];
	MADStaticImageResource *validated = [validateOnly resourceForPNGData:red error:&error];
	MAD_PASS(validated != nil && error == nil, "validation-only decodes and validates the PNG");
	MAD_PASS([validated decodedCairoSurface] == NULL && validated.retainedDecodedBytes == 0,
			 "validation-only releases the decoded pixels immediately");
	MAD_PASS(validateOnly.entryCount == 1 && validateOnly.retainedDecodedBytes == 0 &&
			 validateOnly.retainedEncodedBytes == validated.encodedBytes,
			 "validation-only retains only encoded bytes and metadata");
	MAD_PASS_EQUAL(validated.encodedData, red, "validation-only preserves the original PNG bytes");
	MAD_PASS(validateOnly.decodeCount == 1, "validation-only decodes once");
	MADStaticImageResource *validatedAgain = [validateOnly resourceForPNGData:red error:&error];
	MAD_PASS(validatedAgain == validated && validateOnly.decodeCount == 1 && validateOnly.hitCount == 1,
			 "repeated placements reuse the validated content without another decode");
	MAD_PASS([validateOnly resourceForPNGData:[NSData data] error:&error] == nil && error == nil,
			 "validation-only preserves the zero-length placeholder");
	MAD_PASS(validateOnly.decodeFailureCount == 0, "a placeholder is not a decode failure");
}

static void testImageElementPublishesValidatedResourceToLine(void) {
	NSURL *directory = makeTempDirectory();
	RptqStoreContext *context = openContextAtPath(directory, @"line-resource.sqlite");
	MAD_PASS([context loadAllWithError:NULL], "the context loads");
	NSData *png = MADImageOnePixelPNG();
	RptqDocumentElementImage *element = imageElement(context, png);
	MADDocumentObjectDataReference *reference = [MADDocumentObjectDataReference newDocumentObjectDataReference:nil
																										  delegate:nil
																											  page:1
																											  item:element
																											itemID:7];
	MADImageResourceStore *store = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo];
	[reference setImageResourceStore:store];
	MADPrintPageElement *drawing = [MADPrintPageElement newDocumentObject:reference];
	MAD_PASS(drawing.renderError == nil, "a valid image element has no render error");
	MADReportLineRepresentation *line = [[MADReportLineRepresentation alloc]
										 initWithObject:drawing
												   type:MADPrintPageElementTypeImage
												  frame:CGRectMake(0.0, 0.0, 20.0, 20.0)];
	MADStaticImageResource *resource = [line staticImageResource];
	MAD_PASS(resource != nil, "the line exposes the static resource");
	MAD_PASS(resource == [(MADPrintPageElementImage *)drawing staticImageResource],
			 "the line and element share one resource");
	MAD_PASS_EQUAL([line imageData], png, "the line still carries the validated PNG bytes");
	MAD_PASS(store.decodeCount == 1 && store.entryCount == 1, "the operation store owns the decoded resource");
	[[NSFileManager defaultManager] removeItemAtURL:directory error:nil];
}

static void testResourceStoreDoesNotRetainEqualSourceAliases(void) {
	NSData *templatePng = MADImagePNGColor(255, 0, 0);
	const void *bytes = templatePng.bytes;
	NSUInteger length = templatePng.length;
	MAD_PASS(length > 0, "the tracked fixture has PNG bytes");

	// Ordinary immutable NSData copies may return self; distinct independently
	// allocated buffers must have distinct identities and disjoint storage.
	NSData *plainA = [[NSData alloc] initWithBytes:bytes length:length];
	NSData *plainB = [[NSData alloc] initWithBytes:bytes length:length];
	MAD_PASS(plainA != plainB && plainA.bytes != plainB.bytes,
			 "independent immutable NSData objects have distinct identities and backing storage");
	uintptr_t aStart = (uintptr_t)plainA.bytes, aEnd = aStart + plainA.length;
	uintptr_t bStart = (uintptr_t)plainB.bytes, bEnd = bStart + plainB.length;
	MAD_PASS(!(aStart < bEnd && bStart < aEnd), "independent backing ranges are disjoint");
	NSData *plainCopy = [plainA copy];
	MAD_PASS(plainCopy == plainA, "an ordinary immutable NSData copy returns the same object");
	[plainCopy release];
	[plainA release];
	[plainB release];

	int32_t liveBefore = __atomic_load_n(&MADTrackedImageDataLive, __ATOMIC_SEQ_CST);
	int32_t deallocBefore = __atomic_load_n(&MADTrackedImageDataDeallocated, __ATOMIC_SEQ_CST);
	@autoreleasepool {
		MADTrackedImageData *a = [[MADTrackedImageData alloc] initWithBytes:bytes length:length];
		MADTrackedImageData *b = [[MADTrackedImageData alloc] initWithBytes:bytes length:length];
		MADTrackedImageData *c = [[MADTrackedImageData alloc] initWithBytes:bytes length:length];
		MADTrackedImageData *d = [[MADTrackedImageData alloc] initWithBytes:bytes length:length];
		MAD_PASS(a != b && b != c && c != d && a.bytes != b.bytes && b.bytes != c.bytes && c.bytes != d.bytes,
				 "four equal tracked aliases have distinct identities and backing storage");
		MADTrackedImageData *aCopy = [a copy];
		MAD_PASS(aCopy == a, "a tracked immutable copy returns itself");
		[aCopy release];

		MADImageResourceStore *store = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo
																		decodedByteLimit:1024 * 1024
																		encodedByteLimit:1024 * 1024
																			  entryLimit:32];
		NSError *error = nil;
		MADStaticImageResource *first = [store resourceForPNGData:a error:&error];
		MADStaticImageResource *second = [store resourceForPNGData:b error:&error];
		MADStaticImageResource *third = [store resourceForPNGData:c error:&error];
		MADStaticImageResource *fourth = [store resourceForPNGData:d error:&error];
		MAD_PASS(first != nil && error == nil && second == first && third == first && fourth == first,
				 "equal independently allocated buffers share one resource");
		MAD_PASS(store.decodeCount == 1 && store.missCount == 1 && store.hitCount == 3,
				 "equal content is decoded once across four independent objects");
		MAD_PASS(store.retainedEncodedBytes == length,
				 "the encoded budget charges exactly one canonical payload (%lu bytes)", (unsigned long)store.retainedEncodedBytes);
		MAD_PASS(__atomic_load_n(&MADTrackedImageDataLive, __ATOMIC_SEQ_CST) == liveBefore + 4,
				 "all four tracked buffers are live before the caller releases them");

		// Mutable snapshots must not become identity aliases or change the resource.
		NSMutableData *mutable = [NSMutableData dataWithBytes:bytes length:length];
		MADStaticImageResource *fromMutable = [store resourceForPNGData:mutable error:&error];
		MAD_PASS(fromMutable == first, "mutable equal bytes reuse the canonical resource by value");
		mutable.length = 4;
		NSError *mutatedError = nil;
		MAD_PASS([store resourceForPNGData:mutable error:&mutatedError] == nil && mutatedError != nil,
				 "a mutated buffer never becomes an identity hit");

		[a release];
		[b release];
		[c release];
		[d release];
		MAD_PASS(__atomic_load_n(&MADTrackedImageDataLive, __ATOMIC_SEQ_CST) == liveBefore + 1,
				 "distinct equal source aliases are released immediately; only the canonical payload remains (%d live)",
				 (int)__atomic_load_n(&MADTrackedImageDataLive, __ATOMIC_SEQ_CST));
		MAD_PASS([first.encodedData isEqualToData:templatePng],
				 "the retained canonical payload keeps the exact PNG bytes");
		MAD_PASS(first.decodedBytes > 0 && [first decodedCairoSurface] != NULL,
				 "the canonical resource keeps its decoded surface while retained");

		[store removeAllResources];
		[store release];
	}
	MAD_PASS(__atomic_load_n(&MADTrackedImageDataLive, __ATOMIC_SEQ_CST) == liveBefore,
			 "removing resources, draining the pool and tearing down the store releases the canonical payload");
	MAD_PASS(__atomic_load_n(&MADTrackedImageDataDeallocated, __ATOMIC_SEQ_CST) == deallocBefore + 4,
			 "each tracked buffer deallocates exactly once");
}

static void testSupportedImagePathReleasesDistinctSourceAliases(void) {
	NSData *templatePng = MADImagePNGColor(255, 0, 0);
	const void *bytes = templatePng.bytes;
	NSUInteger length = templatePng.length;
	int32_t liveBefore = __atomic_load_n(&MADTrackedImageDataLive, __ATOMIC_SEQ_CST);
	int32_t deallocBefore = __atomic_load_n(&MADTrackedImageDataDeallocated, __ATOMIC_SEQ_CST);
	@autoreleasepool {
		MADTrackedImageData *firstData = [[MADTrackedImageData alloc] initWithBytes:bytes length:length];
		MADTrackedImageData *secondData = [[MADTrackedImageData alloc] initWithBytes:bytes length:length];
		MADReviewImageSourceItem *itemA = [[MADReviewImageSourceItem alloc] init];
		itemA.type = (int16_t)MADPrintPageElementTypeImage;
		itemA.identifier = 41;
		itemA.sourceData = firstData;
		MADReviewImageSourceItem *itemB = [[MADReviewImageSourceItem alloc] init];
		itemB.type = (int16_t)MADPrintPageElementTypeImage;
		itemB.identifier = 42;
		itemB.sourceData = secondData;
		MADImageResourceStore *store = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo];
		MADDocumentObjectDataReference *refA = [MADDocumentObjectDataReference newDocumentObjectDataReference:nil delegate:nil page:0 item:(id)itemA itemID:41];
		MADDocumentObjectDataReference *refB = [MADDocumentObjectDataReference newDocumentObjectDataReference:nil delegate:nil page:0 item:(id)itemB itemID:42];
		[refA setImageResourceStore:store];
		[refB setImageResourceStore:store];
		MADPrintPageElementImage *drawingA = (MADPrintPageElementImage *)[MADPrintPageElement newDocumentObject:refA];
		MADPrintPageElementImage *drawingB = (MADPrintPageElementImage *)[MADPrintPageElement newDocumentObject:refB];
		MADReportLineRepresentation *lineA = [[MADReportLineRepresentation alloc] initWithObject:drawingA
																							type:MADPrintPageElementTypeImage
																						   frame:CGRectMake(0.0, 0.0, 20.0, 20.0)];
		MADReportLineRepresentation *lineB = [[MADReportLineRepresentation alloc] initWithObject:drawingB
																							type:MADPrintPageElementTypeImage
																						   frame:CGRectMake(0.0, 0.0, 20.0, 20.0)];
		MAD_PASS(drawingA.renderError == nil && drawingB.renderError == nil,
				 "both supported image elements build without error");
		MAD_PASS_EQUAL([lineA imageData], templatePng, "the first line carries the validated PNG bytes");
		MAD_PASS_EQUAL([lineB imageData], templatePng, "the second line carries the validated PNG bytes");
		MAD_PASS([lineA staticImageResource] == [lineB staticImageResource] &&
				 [lineA staticImageResource] != nil,
				 "independent elements with equal bytes share one operation resource");
		MAD_PASS(store.decodeCount == 1 && store.hitCount == 1 && store.retainedEncodedBytes == length,
				 "the supported path decodes once and charges one canonical payload");
		[firstData release];
		[secondData release];
		MAD_PASS(__atomic_load_n(&MADTrackedImageDataLive, __ATOMIC_SEQ_CST) == liveBefore + 1,
				 "the second element's equal source buffer is not retained as an alias (%d live)",
				 (int)__atomic_load_n(&MADTrackedImageDataLive, __ATOMIC_SEQ_CST));
		MAD_PASS([lineA staticImageResource].encodedData.length == length,
				 "the line-held resource remains valid while its elements are alive");

		[lineA release];
		[lineB release];
		[drawingA release];
		[drawingB release];
		[refA release];
		[refB release];
		[store release];
		[itemA release];
		[itemB release];
	}
	MAD_PASS(__atomic_load_n(&MADTrackedImageDataLive, __ATOMIC_SEQ_CST) == liveBefore,
			 "page/line/store teardown releases every tracked image buffer");
	MAD_PASS(__atomic_load_n(&MADTrackedImageDataDeallocated, __ATOMIC_SEQ_CST) == deallocBefore + 2,
			 "both tracked source buffers deallocate exactly once after teardown");
}

static void MADReviewAppendPNGChunk(NSMutableData *png, const char *kind, const uint8_t *bytes, NSUInteger length) {
	uint32_t beLength = htonl((uint32_t)length);
	[png appendBytes:&beLength length:4];
	[png appendBytes:kind length:4];
	[png appendBytes:bytes length:length];
	uint32_t crc = crc32(0, (const Bytef *)kind, 4);
	crc = crc32(crc, bytes, (uInt)length);
	uint32_t beCRC = htonl(crc);
	[png appendBytes:&beCRC length:4];
}

static NSData *MADReviewDistinctPNG(NSUInteger seed) {
	uint8_t ihdr[13] = { 0, 0, 0, 8, 0, 0, 0, 8, 8, 2, 0, 0, 0 };
	uint8_t raw[8 * (1 + 8 * 3)];
	for (NSUInteger y = 0; y < 8; y++) {
		uint8_t *row = raw + y * 25;
		row[0] = 0;
		for (NSUInteger x = 0; x < 8; x++) {
			row[1 + x * 3] = (uint8_t)((seed * 37 + x * 17 + y * 5) & 0xFF);
			row[1 + x * 3 + 1] = (uint8_t)((seed * 53 + y * 23) & 0xFF);
			row[1 + x * 3 + 2] = (uint8_t)((seed * 71 + x * 11 + y * 3) & 0xFF);
		}
	}
	uLongf compressedLength = compressBound(sizeof(raw));
	uint8_t *compressed = malloc(compressedLength);
	compress2(compressed, &compressedLength, raw, sizeof(raw), 9);
	NSMutableData *png = [NSMutableData dataWithBytes:"\x89PNG\r\n\x1a\n" length:8];
	MADReviewAppendPNGChunk(png, "IHDR", ihdr, 13);
	MADReviewAppendPNGChunk(png, "IDAT", compressed, (NSUInteger)compressedLength);
	static const uint8_t empty[1] = { 0 };
	MADReviewAppendPNGChunk(png, "IEND", empty, 0);
	free(compressed);
	return [png copy];
}

static void testResourceStoreRotatingBoundary31To40(void) {
	NSMutableArray<NSData *> *images = [NSMutableArray arrayWithCapacity:40];
	for (NSUInteger seed = 0; seed < 40; seed++) [images addObject: MADReviewDistinctPNG(seed)];
	MAD_PASS([[NSSet setWithArray: images] count] == 40, "the rotating fixture has 40 distinct PNG payloads");
	const NSUInteger sizes[] = { 31, 32, 33, 40 };
	for (NSUInteger sizeIndex = 0; sizeIndex < 4; sizeIndex++) {
		NSUInteger count = sizes[sizeIndex];
		MADImageResourceStore *store = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo
																		decodedByteLimit:1024 * 1024
																		encodedByteLimit:1024 * 1024
																			  entryLimit:32];
		NSError *error = nil;
		NSUInteger expectedEvictions = count > 32 ? count - 32 : 0;
		for (NSUInteger index = 0; index < count; index++) {
			MADStaticImageResource *resource = [store resourceForPNGData:images[index] error:&error];
			MAD_PASS(resource != nil && error == nil, "rotating %lu pass 1 decodes entry %lu",
					 (unsigned long)count, (unsigned long)index);
		}
		MAD_PASS(store.decodeCount == count && store.missCount == count && store.hitCount == 0 &&
				 store.entryCount == MIN(count, (NSUInteger)32) && store.evictionCount == expectedEvictions,
				 "rotating %lu entries: decodes=%lu entries=%lu evictions=%lu (capacity 32)",
				 (unsigned long)count, (unsigned long)store.decodeCount,
				 (unsigned long)store.entryCount, (unsigned long)store.evictionCount);
		MAD_PASS(store.retainedDecodedBytes <= store.decodedByteLimit &&
				 store.retainedEncodedBytes <= store.encodedByteLimit,
				 "rotating %lu respects both retained byte ceilings", (unsigned long)count);
		NSUInteger retainedPayloadBytes = 0;
		NSUInteger start = count > 32 ? count - 32 : 0;
		for (NSUInteger index = start; index < count; index++) retainedPayloadBytes += images[index].length;
		MAD_PASS(store.retainedEncodedBytes == retainedPayloadBytes,
				 "rotating %lu retains exactly the newest %lu payloads (%lu bytes)",
				 (unsigned long)count, (unsigned long)MIN(count, (NSUInteger)32),
				 (unsigned long)retainedPayloadBytes);
		NSUInteger decodeBefore = store.decodeCount;
		NSUInteger evictionBefore = store.evictionCount;
		NSUInteger hitBefore = store.hitCount;
		for (NSUInteger index = 0; index < count; index++) {
			MADStaticImageResource *resource = [store resourceForPNGData:images[index] error:&error];
			MAD_PASS(resource != nil && error == nil, "rotating %lu pass 2 resolves entry %lu",
					 (unsigned long)count, (unsigned long)index);
		}
		if (count <= 32) {
			MAD_PASS(store.decodeCount == decodeBefore && store.evictionCount == evictionBefore &&
					 store.hitCount == hitBefore + count,
					 "rotating %lu entries cycles entirely from cache (no new decodes or evictions)",
					 (unsigned long)count);
		} else {
			MAD_PASS(store.decodeCount == decodeBefore + count &&
					 store.evictionCount == evictionBefore + count && store.hitCount == hitBefore,
					 "rotating %lu entries above capacity churns %lu decodes/evictions per pass",
					 (unsigned long)count, (unsigned long)count);
		}
		[store removeAllResources];
		[store release];
	}
}

static void testResourceStoreDoesNotWriteEnvironmentDiagnostics(void) {
	NSURL *directory = makeTempDirectory();
	NSString *missingPath = [directory.path stringByAppendingPathComponent:@"missing-stats.json"];
	NSString *sentinelPath = [directory.path stringByAppendingPathComponent:@"existing-sentinel.json"];
	NSData *sentinel = [@"disposable sentinel bytes" dataUsingEncoding:NSUTF8StringEncoding];
	MAD_PASS([sentinel writeToFile:sentinelPath options:NSDataWritingAtomic error:NULL], "the sentinel is written");
	NSData *png = MADImagePNGColor(0, 255, 0);
	NSError *error = nil;

	setenv("MAD_IMAGE_RESOURCE_STATS", missingPath.fileSystemRepresentation, 1);
	@autoreleasepool {
		MADImageResourceStore *store = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo];
		MADStaticImageResource *resource = [store resourceForPNGData:png error:&error];
		MAD_PASS(resource != nil && error == nil, "a normal store decodes a valid image");
		[store release];
	}
	MAD_PASS(![[NSFileManager defaultManager] fileExistsAtPath:missingPath],
			 "a normal build creates no file named by MAD_IMAGE_RESOURCE_STATS");

	setenv("MAD_IMAGE_RESOURCE_STATS", sentinelPath.fileSystemRepresentation, 1);
	@autoreleasepool {
		MADImageResourceStore *store = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo];
		MADStaticImageResource *resource = [store resourceForPNGData:png error:&error];
		MAD_PASS(resource != nil, "the first export-style store succeeds");
		MADStaticImageResource *again = [store resourceForPNGData:png error:&error];
		MAD_PASS(again == resource, "repeated placements reuse the resource");
		[store removeAllResources];
		[store release];

		MADImageResourceStore *failing = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo];
		NSError *failure = nil;
		MAD_PASS([failing resourceForPNGData:[@"not png" dataUsingEncoding:NSUTF8StringEncoding] error:&failure] == nil && failure != nil,
				 "a normal store reports a malformed image failure");
		[failing release];

		MADImageResourceStore *repeated = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo];
		MADStaticImageResource *second = [repeated resourceForPNGData:png error:&error];
		MAD_PASS(second != nil, "a repeated export-style store succeeds");
		[repeated release];
	}
	unsetenv("MAD_IMAGE_RESOURCE_STATS");
	MAD_PASS_EQUAL([NSData dataWithContentsOfFile:sentinelPath], sentinel,
				   "a normal build ignores MAD_IMAGE_RESOURCE_STATS and leaves an existing sentinel byte-identical");
	[[NSFileManager defaultManager] removeItemAtURL:directory error:nil];
}


#pragma mark - Stage 3E.2B admission ceilings and small-object allowance

static NSData *MADReviewSyntheticPNG(uint32_t width, uint32_t height) {
	uint8_t ihdr[13] = { 0, 0, 0, 0, 0, 0, 0, 0, 8, 2, 0, 0, 0 };
	ihdr[0] = (uint8_t)(width >> 24); ihdr[1] = (uint8_t)(width >> 16);
	ihdr[2] = (uint8_t)(width >> 8); ihdr[3] = (uint8_t)width;
	ihdr[4] = (uint8_t)(height >> 24); ihdr[5] = (uint8_t)(height >> 16);
	ihdr[6] = (uint8_t)(height >> 8); ihdr[7] = (uint8_t)height;
	NSMutableData *png = [NSMutableData dataWithBytes:"\x89PNG\r\n\x1a\n" length:8];
	MADReviewAppendPNGChunk(png, "IHDR", ihdr, 13);
	static const uint8_t idat[2] = { 0x78, 0x9c };
	MADReviewAppendPNGChunk(png, "IDAT", idat, sizeof(idat));
	static const uint8_t empty[1] = { 0 };
	MADReviewAppendPNGChunk(png, "IEND", empty, 0);
	return [png copy];
}

static NSData *MADReviewSyntheticPNG16Bit(uint32_t width, uint32_t height) {
	uint8_t ihdr[13] = { 0, 0, 0, 0, 0, 0, 0, 0, 16, 6, 0, 0, 0 };
	ihdr[0] = (uint8_t)(width >> 24); ihdr[1] = (uint8_t)(width >> 16);
	ihdr[2] = (uint8_t)(width >> 8); ihdr[3] = (uint8_t)width;
	ihdr[4] = (uint8_t)(height >> 24); ihdr[5] = (uint8_t)(height >> 16);
	ihdr[6] = (uint8_t)(height >> 8); ihdr[7] = (uint8_t)height;
	NSMutableData *png = [NSMutableData dataWithBytes:"\x89PNG\r\n\x1a\n" length:8];
	MADReviewAppendPNGChunk(png, "IHDR", ihdr, 13);
	static const uint8_t idat[2] = { 0x78, 0x9c };
	MADReviewAppendPNGChunk(png, "IDAT", idat, sizeof(idat));
	static const uint8_t empty[1] = { 0 };
	MADReviewAppendPNGChunk(png, "IEND", empty, 0);
	return [png copy];
}

static NSData *MADReviewSolidPNG(uint32_t width, uint32_t height, uint8_t red, uint8_t green, uint8_t blue) {
	uint8_t ihdr[13] = { 0, 0, 0, 0, 0, 0, 0, 0, 8, 2, 0, 0, 0 };
	ihdr[0] = (uint8_t)(width >> 24); ihdr[1] = (uint8_t)(width >> 16);
	ihdr[2] = (uint8_t)(width >> 8); ihdr[3] = (uint8_t)width;
	ihdr[4] = (uint8_t)(height >> 24); ihdr[5] = (uint8_t)(height >> 16);
	ihdr[6] = (uint8_t)(height >> 8); ihdr[7] = (uint8_t)height;
	NSUInteger rowLength = 1 + (NSUInteger)width * 3;
	uint8_t *raw = malloc(rowLength * height);
	for (uint32_t y = 0; y < height; y++) {
		uint8_t *row = raw + (NSUInteger)y * rowLength;
		row[0] = 0;
		for (uint32_t x = 0; x < width; x++) {
			row[1 + x * 3] = red;
			row[2 + x * 3] = green;
			row[3 + x * 3] = blue;
		}
	}
	uLongf compressedLength = compressBound((uLong)(rowLength * height));
	uint8_t *compressed = malloc(compressedLength);
	compress2(compressed, &compressedLength, raw, (uLong)(rowLength * height), 9);
	free(raw);
	NSMutableData *png = [NSMutableData dataWithBytes:"\x89PNG\r\n\x1a\n" length:8];
	MADReviewAppendPNGChunk(png, "IHDR", ihdr, 13);
	MADReviewAppendPNGChunk(png, "IDAT", compressed, (NSUInteger)compressedLength);
	static const uint8_t empty[1] = { 0 };
	MADReviewAppendPNGChunk(png, "IEND", empty, 0);
	free(compressed);
	return [png copy];
}

static void testFieldImageAdmissionCeilingsBeforeDecode(void) {
	NSData *onePixel = MADImagePNGColor(255, 0, 0);
	NSUInteger length = onePixel.length;
	NSError *error = nil;

	// Real payload boundaries against configurable encoded and planned-pixel limits.
	MADImageResourceStore *encodedBelow = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo
		decodedByteLimit:1024 * 1024 encodedByteLimit:1024 * 1024 entryLimit:32
		smallObjectEntryLimit:32 smallObjectByteAllowance:0
		fieldEncodedByteLimit:length - 1 fieldPixelBufferByteLimit:1024 * 1024];
	MAD_PASS([encodedBelow resourceForFieldPNGData:onePixel error:&error] == nil && error != nil &&
			 error.domain == MADImageResourceErrorDomain && error.code == MADImageResourceErrorResourceLimitExceeded &&
			 encodedBelow.decodeCount == 0,
			 "encoded bytes one above the field limit are refused before any decode");
	MAD_PASS([error.localizedFailureReason rangeOfString:@"encoded"].location != NSNotFound &&
			 [error.localizedFailureReason rangeOfString:@"limit"].location != NSNotFound,
			 "the refusal names the encoded size and limit");
	MADImageResourceStore *encodedAt = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo
		decodedByteLimit:1024 * 1024 encodedByteLimit:1024 * 1024 entryLimit:32
		smallObjectEntryLimit:32 smallObjectByteAllowance:0
		fieldEncodedByteLimit:length fieldPixelBufferByteLimit:1024 * 1024];
	error = nil;
	MAD_PASS([encodedAt resourceForFieldPNGData:onePixel error:&error] != nil && error == nil && encodedAt.decodeCount == 1,
			 "encoded bytes at the field limit are admitted");
	MADImageResourceStore *encodedAbove = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo
		decodedByteLimit:1024 * 1024 encodedByteLimit:1024 * 1024 entryLimit:32
		smallObjectEntryLimit:32 smallObjectByteAllowance:0
		fieldEncodedByteLimit:length + 1 fieldPixelBufferByteLimit:1024 * 1024];
	error = nil;
	MAD_PASS([encodedAbove resourceForFieldPNGData:onePixel error:&error] != nil && error == nil && encodedAbove.decodeCount == 1,
			 "encoded bytes below the field limit are admitted");

	// Real payload planned-pixel boundary: a 1x1 PNG plans one ARGB32 stride (4 bytes)
	// on headless Cairo and one 64-byte-aligned row plus its simultaneous validation
	// copy (128 bytes) on Apple.
	NSUInteger plannedOne = 4;
#if defined(__APPLE__)
	plannedOne = 128;
#endif
	for (NSInteger delta = -1; delta <= 1; delta++) {
		MADImageResourceStore *pixelStore = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo
			decodedByteLimit:1024 * 1024 encodedByteLimit:1024 * 1024 entryLimit:32
			smallObjectEntryLimit:32 smallObjectByteAllowance:0
			fieldEncodedByteLimit:1024 * 1024 fieldPixelBufferByteLimit:(NSUInteger)((NSInteger)plannedOne + delta)];
		NSError *pixelError = nil;
		MADStaticImageResource *resource = [pixelStore resourceForFieldPNGData:onePixel error:&pixelError];
		if (delta < 0) {
			MAD_PASS(resource == nil && pixelError.code == MADImageResourceErrorResourceLimitExceeded &&
					 pixelStore.decodeCount == 0 && pixelStore.plannedPixelBufferHighWaterBytes == 0,
					 "planned pixel buffers above the limit are refused before decode");
		} else {
			MAD_PASS(resource != nil && pixelError == nil && pixelStore.decodeCount == 1 &&
					 pixelStore.plannedPixelBufferHighWaterBytes == plannedOne,
					 "planned pixel buffers within delta %ld of the limit are admitted (%ld vs %lu)", (long)delta,
					 (long)delta, (unsigned long)plannedOne);
		}
		[pixelStore release];
	}

	// Synthetic headers at the default ceilings: 2048x2049 is above 16 MiB planned on
	// headless Cairo (16,785,408 bytes) and rejected before the invalid IDAT is decoded.
	NSData *syntheticAbove = MADReviewSyntheticPNG(2048, 2049);
	MADImageResourceStore *defaults = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo];
	error = nil;
	MAD_PASS([defaults resourceForFieldPNGData:syntheticAbove error:&error] == nil &&
			 error.code == MADImageResourceErrorResourceLimitExceeded && defaults.decodeCount == 0,
			 "a synthetic oversized header is refused before decoding on the default ceilings");
	// A 16-bit RGBA header plans at 8 bytes/pixel (16,793,600 combined bytes for
	// 2048x1025), not the 4-byte ARGB32 stride, so it is refused before decode.
	NSData *synthetic16 = MADReviewSyntheticPNG16Bit(2048, 1025);
	error = nil;
	MAD_PASS([defaults resourceForFieldPNGData:synthetic16 error:&error] == nil &&
			 error.code == MADImageResourceErrorResourceLimitExceeded && defaults.decodeCount == 0,
			 "a 16-bit PNG header is planned at conservative 8 bytes per pixel and refused before decode");
	// The encoded ceiling is checked before the PNG structure at the default 8 MiB bound.
	NSMutableData *tooLargeEncoded = [NSMutableData dataWithLength:MADImageResourceFieldEncodedByteLimit + 1];
	error = nil;
	MAD_PASS([defaults resourceForFieldPNGData:tooLargeEncoded error:&error] == nil &&
			 error.code == MADImageResourceErrorResourceLimitExceeded && defaults.decodeCount == 0,
			 "encoded bytes above the default 8 MiB ceiling are refused before inspection or decode");
	MAD_PASS(defaults.fieldEncodedByteLimit == 8u * 1024u * 1024u &&
			 defaults.fieldPixelBufferByteLimit == 16u * 1024u * 1024u,
			 "the field admission defaults are 8 MiB encoded and 16 MiB planned pixel buffers");
	[defaults release];

	// Real payloads at the default planned-pixel boundary.
	uint32_t boundaryWidth = 2048, boundaryHeight = 2048;
#if defined(__APPLE__)
	boundaryWidth = 2048; boundaryHeight = 1024;
#endif
	NSData *atBoundary = MADReviewSolidPNG(boundaryWidth, boundaryHeight, 10, 20, 30);
	MADImageResourceStore *edgeStore = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo];
	error = nil;
	MADStaticImageResource *atResource = [edgeStore resourceForFieldPNGData:atBoundary error:&error];
	MAD_PASS(atResource != nil && error == nil,
			 "a real solid %ux%u PNG exactly at the default 16 MiB planned pixel budget is admitted",
			 boundaryWidth, boundaryHeight);
	MAD_PASS(edgeStore.plannedPixelBufferHighWaterBytes == 16u * 1024u * 1024u,
			 "the planned high-water equals the 16 MiB combined pixel budget");
	[edgeStore release];
	NSData *aboveBoundary = MADReviewSolidPNG(boundaryWidth, boundaryHeight + 1, 10, 20, 30);
	MADImageResourceStore *aboveStore = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo];
	error = nil;
	MAD_PASS([aboveStore resourceForFieldPNGData:aboveBoundary error:&error] == nil &&
			 error.code == MADImageResourceErrorResourceLimitExceeded && aboveStore.decodeCount == 0,
			 "a real PNG one row above the default planned pixel budget is refused before decode");
	[aboveStore release];

	// Field admission pixel ceilings also apply to cached content: bytes that
	// entered through the static path under larger limits cannot bypass the
	// field ceiling via identity or digest cache hits.
	MADImageResourceStore *cachedField = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo
		decodedByteLimit:1024 * 1024 encodedByteLimit:1024 * 1024 entryLimit:32
		smallObjectEntryLimit:32 smallObjectByteAllowance:0
		fieldEncodedByteLimit:1024 * 1024 fieldPixelBufferByteLimit:plannedOne - 1];
	error = nil;
	MAD_PASS([cachedField resourceForPNGData:onePixel error:&error] != nil && error == nil &&
			 cachedField.decodeCount == 1 && cachedField.entryCount == 1,
			 "a valid static PNG is cached before field admission is requested");
	error = nil;
	MAD_PASS([cachedField resourceForFieldPNGData:onePixel error:&error] == nil &&
			 error != nil && error.code == MADImageResourceErrorResourceLimitExceeded &&
			 cachedField.decodeCount == 1,
			 "field pixel admission is enforced on a cached resource hit without re-decoding");
	[cachedField release];

	// Empty field data is its own refusal; NULL-style nil stays absent; static
	// embedded assets are never subjected to the field admission ceilings.
	MADImageResourceStore *narrow = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo
		decodedByteLimit:1024 * 1024 encodedByteLimit:1024 * 1024 entryLimit:32
		smallObjectEntryLimit:32 smallObjectByteAllowance:0
		fieldEncodedByteLimit:8 fieldPixelBufferByteLimit:8];
	error = nil;
	MAD_PASS([narrow resourceForFieldPNGData:[NSData data] error:&error] == nil &&
			 error.code == MADImageResourceErrorEmptyData,
			 "zero-length field data is refused" "distinctly from SQL NULL");
	error = nil;
	MAD_PASS([narrow resourceForFieldPNGData:nil error:&error] == nil && error == nil,
			 "nil field data is absent, not an error");
	error = nil;
	MAD_PASS([narrow resourceForPNGData:onePixel error:&error] != nil && error == nil,
			 "the static image path is not subjected to the field admission ceilings");
	[narrow release];
	[encodedBelow release]; [encodedAt release]; [encodedAbove release];
}

static void testSmallObjectAllowanceBoundaries127To129AndBudget(void) {
	NSMutableArray<NSData *> *images = [NSMutableArray array];
	for (NSUInteger seed = 0; seed < 129; seed++) [images addObject: MADReviewDistinctPNG(seed)];
	const NSUInteger counts[] = { 127, 128, 129 };
	for (NSUInteger ci = 0; ci < 3; ci++) {
		NSUInteger count = counts[ci];
		MADImageResourceStore *store = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo];
		MAD_PASS(store.entryLimit == 32 && store.smallObjectEntryLimit == 128 &&
				 store.smallObjectByteAllowance == 1024 * 1024,
				 "the default store carries the 32 base limit and 128-entry 1 MiB allowance");
		NSError *error = nil;
		for (NSUInteger i = 0; i < count; i++) {
			MADStaticImageResource *resource = [store resourceForFieldPNGData:images[i] error:&error];
			MAD_PASS(resource != nil && error == nil, "allowance pass 1 admits entry %lu", (unsigned long)i);
		}
		NSUInteger retained = MIN(count, (NSUInteger)128);
		MAD_PASS(store.decodeCount == count && store.evictionCount == count - retained &&
				 store.entryCount == retained,
				 "allowance retains %lu of %lu small entries (%lu evictions)",
				 (unsigned long)retained, (unsigned long)count, (unsigned long)(count - retained));
		MAD_PASS(store.retainedIndexBytes == retained * MADImageResourceIndexBytes &&
				 store.retainedBytes == store.retainedDecodedBytes + store.retainedEncodedBytes +
					store.retainedMetadataBytes + store.retainedIndexBytes,
				 "allowance accounting includes metadata and index bytes for %lu entries", (unsigned long)retained);
		NSUInteger decodesBefore = store.decodeCount;
		NSUInteger evictionsBefore = store.evictionCount;
		NSUInteger hitsBefore = store.hitCount;
		for (NSUInteger i = 0; i < count; i++) {
			MADStaticImageResource *resource = [store resourceForFieldPNGData:images[i] error:&error];
			MAD_PASS(resource != nil && error == nil, "allowance pass 2 resolves entry %lu", (unsigned long)i);
		}
		if (count <= 128) {
			MAD_PASS(store.decodeCount == decodesBefore && store.evictionCount == evictionsBefore &&
					 store.hitCount == hitsBefore + count,
					 "allowance %lu entries cycle entirely from cache", (unsigned long)count);
		} else {
			MAD_PASS(store.decodeCount == decodesBefore + count &&
					 store.evictionCount == evictionsBefore + count &&
					 store.entryCount == 128 && store.hitCount == hitsBefore,
					 "allowance 129 entries cycle one decode and one eviction per request at 128 retained");
		}
		[store release];
	}

	// Substantially over budget: tiny byte allowance falls back to the base 32-entry cap.
	MADImageResourceStore *budget = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo
		decodedByteLimit:1024 * 1024 encodedByteLimit:1024 * 1024 entryLimit:32
		smallObjectEntryLimit:128 smallObjectByteAllowance:4096
		fieldEncodedByteLimit:1024 * 1024 fieldPixelBufferByteLimit:1024 * 1024];
	NSError *error = nil;
	for (NSUInteger i = 0; i < 40; i++) {
		MAD_PASS([budget resourceForFieldPNGData:images[i] error:&error] != nil && error == nil,
				 "over-budget pass admits entry %lu under the base cap", (unsigned long)i);
	}
	MAD_PASS(budget.entryCount == 32 && budget.evictionCount == 8 &&
			 budget.retainedBytes <= 1024 * 1024 + 1024 * 1024,
			 "over-budget content stays at the 32-entry base cap with 8 evictions");
	[budget release];
}

@interface MADReviewImageDatasourceDouble : NSObject <MADPrintPageRendererDataSourceProtocol>
@property (nonatomic, strong) NSDictionary *rowData;
@property (nonatomic, strong) NSError *readError;
@property (nonatomic, assign) NSUInteger columnReads;
@property (nonatomic, assign) NSString *lastColumn;
@end
@implementation MADReviewImageDatasourceDouble
- (NSArray<MADResult *> *)groupLevelKeys:(__unused int64_t)rowID { return @[]; }
- (NSArray<MADResult *> *)groupKeys:(__unused int64_t)rowID groupNumber:(__unused int64_t)groupNumber { return @[]; }
- (NSArray<NSString *> *)groupLevelKeyNames { return @[]; }
- (NSDictionary<NSString *, MADResult *> *)dataForRow:(__unused NSUInteger)rowID
												error:(__unused NSError * __autoreleasing *)error { return nil; }
- (NSDictionary *)dataForRowReportFirst { return nil; }
- (NSDictionary *)dataForRowReportLast { return nil; }
- (NSDictionary *)dataForRowPageFirst:(__unused NSUInteger)pageIndex { return nil; }
- (NSDictionary *)dataForRowPageLast:(__unused NSUInteger)pageIndex { return nil; }
- (NSDictionary *)dataForRow:(__unused NSUInteger)rowID
					  column:(NSString *)columnKey
					   error:(NSError * __autoreleasing *)error {
	self.columnReads++;
	self.lastColumn = columnKey;
	if (self.readError != nil) {
		if (error != NULL) *error = self.readError;
		return nil;
	}
	if (error != NULL) *error = nil;
	return self.rowData;
}
- (NSArray<__kindof NSDictionary *> *)dataForGroups:(__unused NSArray *)groupKeys groupID:(__unused int64_t)groupID { return @[]; }
- (__kindof NSObject<NSCopying> *)dataForRows:(__unused NSArray *)rowIDs column:(__unused NSString *)columnKey
									   groups:(__unused NSArray *)groupKeys function:(__unused MTAggregateFunctionType)function
									  groupBy:(__unused MTAggregateGroupByType)groupBy { return nil; }
- (NSUInteger)rowIDFirstOfReport { return 1; }
- (NSUInteger)rowIDLastOfReport { return 1; }
- (NSUInteger)rowIDFirstOfPage:(__unused NSUInteger)page { return 1; }
- (NSUInteger)rowIDLastOfPage:(__unused NSUInteger)page { return 1; }
- (NSArray<NSNumber *> *)rowIDsForPage:(__unused NSUInteger)pageIndex { return @[]; }
- (void)updatePrintingReportFormatter { }
@end

static RptqDocumentElementImage *MADReviewFieldImageElement(RptqStoreContext *context, RptqQueryField *field, RptqDocumentElementImage **outImage) {
	RptqDocumentElementImage *image = (RptqDocumentElementImage *)[context insertObjectForEntity:@"RptqDocumentElementImage" identifier:0];
	image.type = MADPrintPageElementTypeImage;
	image.presentation = MADImageElementPresentationFieldPNG;
	image.referencesField = field;
	[image setPngData: nil];
	if (outImage) *outImage = image;
	return image;
}

static MADPrintPageElementImage *MADReviewResolveFieldImage(RptqDocumentElementImage *image,
															id<MADPrintPageRendererDataSourceProtocol> datasource,
															MADImageResourceStore *store) {
	MADDocumentObjectDataReference *reference = [MADDocumentObjectDataReference newDocumentObjectDataReference:datasource
																										  delegate:nil
																											  page:4
																											  item:image
																											itemID:9];
	[reference setImageResourceStore:store];
	return (MADPrintPageElementImage *)[MADPrintPageElement newDocumentObject:reference];
}

static void testFieldImagePresentationResolutionAndRefusals(void) {
	NSURL *directory = makeTempDirectory();
	RptqStoreContext *context = openContextAtPath(directory, @"field-image.sqlite");
	MAD_PASS([context loadAllWithError:NULL], "the context loads");
	RptqQueryField *field = (RptqQueryField *)[context insertObjectForEntity:@"RptqQueryField" identifier:0];
	field.outputKey = @"photo";
	NSData *png = MADImagePNGColor(255, 0, 0);
	MADReviewImageDatasourceDouble *datasource = [[MADReviewImageDatasourceDouble alloc] init];
	MADImageResourceStore *store = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo];

	// Successful field read: one selected-column read, validated resource reused by content.
	datasource.rowData = @{ @"photo": png };
	RptqDocumentElementImage *fieldImage = nil;
	MADReviewFieldImageElement(context, field, &fieldImage);
	MADPrintPageElementImage *drawing = MADReviewResolveFieldImage(fieldImage, datasource, store);
	MAD_PASS(drawing.renderError == nil, "a valid field PNG resolves without an error");
	MAD_PASS(datasource.columnReads == 1 && [datasource.lastColumn isEqualToString:@"photo"],
			 "the field image performs one selected-column read on its bound key");
	MAD_PASS_EQUAL([drawing renderedImageData], png, "the validated field PNG bytes are exposed");
	MAD_PASS(store.decodeCount == 1 && store.entryCount == 1, "the operation store owns the field resource");
	MADPrintPageElementImage *again = MADReviewResolveFieldImage(fieldImage, datasource, store);
	MAD_PASS(again.renderError == nil && again != drawing && store.decodeCount == 1 && store.hitCount == 1,
			 "a second placement reuses the validated resource without another decode");
	MAD_PASS_EQUAL([again renderedImageData], png, "reused resource bytes match");

	// SQL NULL leaves blank geometry, no error and no resource.
	datasource.rowData = @{ @"photo": [NSNull null] };
	MADPrintPageElementImage *nullDrawing = MADReviewResolveFieldImage(fieldImage, datasource, store);
	MAD_PASS(nullDrawing.renderError == nil, "SQL NULL is a blank placeholder, not an error");
	MAD_PASS([nullDrawing renderedImageData] == nil && [nullDrawing staticImageResource] == nil,
			 "SQL NULL exposes no image and no resource");

	// Distinct refusals: missing binding, absent value, wrong type, zero-length, corrupt,
	// unsupported, read failure.
	RptqDocumentElementImage *unbound = MADReviewFieldImageElement(context, nil, NULL);
	MADPrintPageElementImage *unboundDrawing = MADReviewResolveFieldImage(unbound, datasource, store);
	NSError *u = unboundDrawing.renderError.userInfo[NSUnderlyingErrorKey];
	MAD_PASS(unboundDrawing.renderError != nil && [u.domain isEqualToString:MADFieldImageErrorDomain] &&
			 u.code == MADFieldImageErrorMissingBinding &&
			 [unboundDrawing.renderError.userInfo[MADReportRenderOperationErrorKey] isEqualToString:@"image"],
			 "missing binding is a structured field-image refusal");

	datasource.rowData = @{};
	MADPrintPageElementImage *absentDrawing = MADReviewResolveFieldImage(fieldImage, datasource, store);
	u = absentDrawing.renderError.userInfo[NSUnderlyingErrorKey];
	MAD_PASS(absentDrawing.renderError != nil && u.code == MADFieldImageErrorValueAbsent &&
			 [absentDrawing.renderError.userInfo[MADReportRenderFieldKeyErrorKey] isEqualToString:@"photo"],
			 "an absent row value is a distinct refusal naming the field key");

	datasource.rowData = @{ @"photo": @"not binary" };
	MADPrintPageElementImage *wrongType = MADReviewResolveFieldImage(fieldImage, datasource, store);
	u = wrongType.renderError.userInfo[NSUnderlyingErrorKey];
	MAD_PASS(wrongType.renderError != nil && u.code == MADFieldImageErrorWrongType,
			 "a non-binary field value is a wrong-type refusal");

	datasource.rowData = @{ @"photo": [NSData data] };
	MADPrintPageElementImage *empty = MADReviewResolveFieldImage(fieldImage, datasource, store);
	u = empty.renderError.userInfo[NSUnderlyingErrorKey];
	MAD_PASS(empty.renderError != nil && u.domain == MADImageResourceErrorDomain &&
			 u.code == MADImageResourceErrorEmptyData,
			 "zero-length field data is refused distinctly from SQL NULL");

	datasource.rowData = @{ @"photo": [@"not png" dataUsingEncoding:NSUTF8StringEncoding] };
	MADPrintPageElementImage *corrupt = MADReviewResolveFieldImage(fieldImage, datasource, store);
	u = corrupt.renderError.userInfo[NSUnderlyingErrorKey];
	MAD_PASS(corrupt.renderError != nil && u.domain == MADImageResourceErrorDomain &&
			 u.code == MADImageResourceErrorUnsupportedFormat,
			 "non-PNG field data is refused with the decoder error");

	NSError *readFailure = [NSError errorWithDomain:@"MADReviewRead" code:7 userInfo:@{ NSLocalizedDescriptionKey: @"row read failed" }];
	datasource.readError = readFailure;
	datasource.rowData = nil;
	MADPrintPageElementImage *failedRead = MADReviewResolveFieldImage(fieldImage, datasource, store);
	u = failedRead.renderError.userInfo[NSUnderlyingErrorKey];
	MAD_PASS(failedRead.renderError != nil && u.code == MADFieldImageErrorReadFailed &&
			 u.userInfo[NSUnderlyingErrorKey] == readFailure,
			 "a read failure keeps its underlying error and names the field");
	MAD_PASS([failedRead.renderError.userInfo[MADReportRenderFieldKeyErrorKey] isEqualToString:@"photo"],
			 "the read failure names the field key");

	// Static embedded images keep their placeholder semantics and presentation marker.
	RptqDocumentElementImage *embedded = imageElement(context, [NSData data]);
	MADPrintPageElementImage *embeddedDrawing = MADReviewResolveFieldImage(embedded, nil, store);
	MAD_PASS(embeddedDrawing.renderError == nil && [embeddedDrawing renderedImageData] == nil,
			 "a zero-length embedded static image remains a blank placeholder");
	RptqDocumentElementImage *invalidPres = imageElement(context, nil);
	invalidPres.presentation = 99;
	MADPrintPageElementImage *invalidDrawing = MADReviewResolveFieldImage(invalidPres, nil, store);
	u = invalidDrawing.renderError.userInfo[NSUnderlyingErrorKey];
	MAD_PASS(invalidDrawing.renderError != nil && u.code == MADFieldImageErrorUnsupportedPresentation,
			 "an unknown persisted presentation is refused");

	[store release];
	[[NSFileManager defaultManager] removeItemAtURL:directory error:nil];
}

MAD_TEST_MAIN("MADImageElementTests",
	MAD_TEST(testTheReferenceHandsBackTheStoredPNG),
	MAD_TEST(testTheDrawingObjectAnswersTheStoredPNG),
	MAD_TEST(testTheDrawingObjectAnswersNilWithoutAnImage),
	MAD_TEST(testTheLineRepresentationCarriesTheImage),
	MAD_TEST(testATextLineHasNoImageData),
	MAD_TEST(testImagePlaceholdersAreBlankWithoutError),
	MAD_TEST(testInvalidTruncatedAndCorruptImagesFailExplicitly),
	MAD_TEST(testResourceStoreDeduplicatesContentWithBoundedLru),
	MAD_TEST(testResourceStoreBypassesOversizeContentAndSupportsValidationOnly),
	MAD_TEST(testImageElementPublishesValidatedResourceToLine),
	MAD_TEST(testResourceStoreDoesNotRetainEqualSourceAliases),
	MAD_TEST(testSupportedImagePathReleasesDistinctSourceAliases),
	MAD_TEST(testResourceStoreRotatingBoundary31To40),
	MAD_TEST(testResourceStoreDoesNotWriteEnvironmentDiagnostics),
	MAD_TEST(testFieldImageAdmissionCeilingsBeforeDecode),
	MAD_TEST(testSmallObjectAllowanceBoundaries127To129AndBudget),
	MAD_TEST(testFieldImagePresentationResolutionAndRefusals));
