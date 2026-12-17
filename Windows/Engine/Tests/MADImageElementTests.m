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
#import <MAD/MADPrintPageRendererDataSource.h>
#import <MAD/MADPrintPageElement+Constructor.h>
#import <MAD/MADReportLineRepresentation.h>
#import <MAD/MADStore.h>
#import <MAD/RptqDocumentElementImage.h>
#import <MAD/RptqDocumentElementImage+Extras.h>
#import <MAD/RptqQueryField.h>
#import <MAD/RptqStoreContext.h>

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

static NSData *MADImageTestColorPNG(unsigned char red, unsigned char green, unsigned char blue) {
	static NSString * const redData = @"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC";
	static NSString * const greenData = @"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNg+M8AAAICAQB7CYF4AAAAAElFTkSuQmCC";
	static NSString * const blueData = @"iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgYPgPAAEDAQAIicLsAAAAAElFTkSuQmCC";
	NSString *encoded = red > 128 ? redData : (green > 128 ? greenData : blueData);
	return [[NSData alloc] initWithBase64EncodedString: encoded options: 0];
}

static void testImagePlaceholdersAndMalformedPayloads(void) {
	NSURL *directory = makeTempDirectory();
	RptqStoreContext *context = openContextAtPath(directory, @"failure.sqlite");
	MAD_PASS([context loadAllWithError:NULL], "the context loads");
	NSData *good = MADImageOnePixelPNG();

	RptqDocumentElementImage *nilElement = imageElement(context, nil);
	MADPrintPageElement *nilDrawing = [MADPrintPageElement newDocumentObject:referenceFor(nilElement)];
	MAD_PASS(nilDrawing.renderError == nil && [(MADPrintPageElementImage *)nilDrawing renderedImageData] == nil,
			 "nil data is a blank placeholder without error");
	RptqDocumentElementImage *emptyElement = imageElement(context, [NSData data]);
	MADPrintPageElement *emptyDrawing = [MADPrintPageElement newDocumentObject:referenceFor(emptyElement)];
	MAD_PASS(emptyDrawing.renderError == nil && [(MADPrintPageElementImage *)emptyDrawing renderedImageData] == nil,
			 "zero-length data is a blank placeholder without error");

	NSMutableData *corrupt = [good mutableCopy];
	((uint8_t *)corrupt.mutableBytes)[corrupt.length - 5] ^= 0xFF;
	NSArray<NSData *> *payloads = @[
		[@"not a PNG image" dataUsingEncoding: NSUTF8StringEncoding],
		[good subdataWithRange: NSMakeRange(0, good.length / 2)],
		[corrupt copy],
	];
	NSArray<NSNumber *> *codes = @[
		@(MADImageResourceErrorUnsupportedFormat),
		@(MADImageResourceErrorTruncatedData),
		@(MADImageResourceErrorMalformedData),
	];
	for (NSUInteger index = 0; index < payloads.count; index++) {
		RptqDocumentElementImage *element = imageElement(context, payloads[index]);
		MADDocumentObjectDataReference *reference = [MADDocumentObjectDataReference newDocumentObjectDataReference:nil
																											  delegate:nil
																												  page:2
																												  item:element
																												itemID:9];
		MADPrintPageElement *drawing = [MADPrintPageElement newDocumentObject:reference];
		MAD_PASS(drawing.renderError != nil, "malformed image %lu fails explicitly", (unsigned long)index);
		MAD_PASS_EQUAL(drawing.renderError.domain, MADReportRenderErrorDomain, "the failure uses the render domain");
		MAD_PASS(drawing.renderError.code == MADReportRenderErrorPageBuildFailed, "the failure is a page build error");
		MAD_PASS_EQUAL(drawing.renderError.userInfo[MADReportRenderOperationErrorKey], @"image",
					   "the failure names the image operation");
		MAD_PASS_EQUAL(drawing.renderError.userInfo[MADReportRenderPageIndexErrorKey], @2,
					   "the failure names the page");
		MAD_PASS_EQUAL(drawing.renderError.userInfo[MADReportRenderElementIdentifierErrorKey], @(element.identifier),
					   "the failure names the element");
		NSError *underlying = drawing.renderError.userInfo[NSUnderlyingErrorKey];
		MAD_PASS_EQUAL(underlying.domain, MADImageResourceErrorDomain, "the decoder error domain is preserved");
		MAD_PASS(underlying.code == [codes[index] integerValue], "the decoder code is preserved (%ld)",
				 (long)underlying.code);
		MAD_PASS([(MADPrintPageElementImage *)drawing renderedImageData] == nil, "failed images expose no bytes");
	}
	[[NSFileManager defaultManager] removeItemAtURL:directory error:nil];
}

static void testImageResourceStoreReuseLimitsAndBypass(void) {
	NSData *red = MADImageTestColorPNG(255, 0, 0);
	NSData *green = MADImageTestColorPNG(0, 255, 0);
	NSData *blue = MADImageTestColorPNG(0, 0, 255);
	NSData *redIndependent = [NSData dataWithBytes:red.bytes length:red.length];

	MADImageResourceStore *store = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo
																 decodedByteLimit:1024 * 1024
																 encodedByteLimit:1024 * 1024
																	   entryLimit:2];
	NSError *error = nil;
	NSMutableArray *keepAlive = [NSMutableArray array];
	MADStaticImageResource *first = [store resourceForPNGData:red error:&error];
	[keepAlive addObject:first ?: [NSNull null]];
	MAD_PASS(first != nil && error == nil, "a valid PNG decodes");
	MAD_PASS([first decodedCairoSurface] != NULL, "the Cairo backend retains a decoded surface");
	MAD_PASS(first.pixelWidth == 1 && first.pixelHeight == 1, "the decoded dimensions are recorded");
	MAD_PASS(first.encodedBytes == red.length && first.metadataBytes == MADImageResourceMetadataBytes,
			 "encoded and metadata accounting are recorded");
	MADStaticImageResource *same = [store resourceForPNGData:red error:&error];
	MAD_PASS(same == first && store.decodeCount == 1, "the same source object reuses the resource");
	MADStaticImageResource *equal = [store resourceForPNGData:redIndependent error:&error];
	MAD_PASS(equal == first && store.hitCount == 2 && store.decodeCount == 1,
			 "an independent element with equal bytes shares one decode");
	MADStaticImageResource *second = [store resourceForPNGData:green error:&error];
	[keepAlive addObject:second ?: [NSNull null]];
	MAD_PASS(second != nil && second != first && store.entryCount == 2 && store.evictionCount == 0,
			 "distinct bytes create a second cached resource");
	MADStaticImageResource *third = [store resourceForPNGData:blue error:&error];
	[keepAlive addObject:third ?: [NSNull null]];
	MAD_PASS(third != nil && store.entryCount == 2 && store.evictionCount == 1,
			 "the LRU entry is evicted at the entry ceiling");
	MAD_PASS(store.retainedDecodedBytes == second.retainedDecodedBytes + third.retainedDecodedBytes,
			 "eviction removes only the evicted entry's decoded accounting");
	MAD_PASS([first decodedCairoSurface] != NULL, "an evicted resource held by a caller stays valid");
	[store removeAllResources];
	MAD_PASS(store.entryCount == 0 && store.retainedBytes == 0, "teardown releases retained accounting");

	MADImageResourceStore *tight = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo
																  decodedByteLimit:1
																  encodedByteLimit:1024 * 1024
																		entryLimit:32];
	MADStaticImageResource *bypassed = [tight resourceForPNGData:red error:&error];
	MAD_PASS(bypassed != nil && tight.entryCount == 0 && tight.bypassCount == 1 &&
			 [bypassed decodedCairoSurface] != NULL,
			 "a valid image larger than the retention budget bypasses caching safely");
	MADImageResourceStore *validateOnly = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendValidationOnly];
	MADStaticImageResource *validated = [validateOnly resourceForPNGData:red error:&error];
	MAD_PASS(validated != nil && [validated decodedCairoSurface] == NULL &&
			 validateOnly.retainedDecodedBytes == 0 && validateOnly.retainedEncodedBytes == red.length,
			 "validation-only keeps encoded bytes and releases decoded pixels");
	MAD_PASS([validateOnly resourceForPNGData:red error:&error] == validated && validateOnly.decodeCount == 1,
			 "validation-only reuses the validated content without decoding again");
}


@interface MADWindowsFieldImageDatasource : NSObject <MADPrintPageRendererDataSourceProtocol>
@property (nonatomic, strong) NSDictionary *rowData;
@property (nonatomic, strong) NSError *readError;
@property (nonatomic, assign) NSUInteger columnReads;
@property (nonatomic, strong) MADDatabase *database;
@property (nonatomic, strong) MADDataTableFast *dataTable;
@property (nonatomic, strong) MADReportFormatter *reportFormatter;
@end
@implementation MADWindowsFieldImageDatasource
- (void)beginReadTransaction { }
- (void)commitReadTransaction { }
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
	if (error != NULL) *error = self.readError;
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

static void testFieldImagePresentationAdmissionAndRefusals(void) {
	NSURL *directory = makeTempDirectory();
	RptqStoreContext *context = openContextAtPath(directory, @"field-image.sqlite");
	MAD_PASS([context loadAllWithError:NULL], "the context loads");
	RptqQueryField *field = (RptqQueryField *)[context insertObjectForEntity:@"RptqQueryField" identifier:0];
	field.outputKey = @"photo";
	NSData *png = MADImageTestColorPNG(255, 0, 0);
	RptqDocumentElementImage *element = (RptqDocumentElementImage *)[context insertObjectForEntity:@"RptqDocumentElementImage" identifier:0];
	element.type = MADPrintPageElementTypeImage;
	element.presentation = MADImageElementPresentationFieldPNG;
	element.referencesField = field;
	[element setPngData:nil];
	MADWindowsFieldImageDatasource *datasource = [[MADWindowsFieldImageDatasource alloc] init];
	MADImageResourceStore *store = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo];
	MADDocumentObjectDataReference *reference = [MADDocumentObjectDataReference newDocumentObjectDataReference:datasource delegate:nil page:4 item:element itemID:9];
	[reference setImageResourceStore:store];

	datasource.rowData = @{ @"photo" : png };
	MADPrintPageElement *drawing = [MADPrintPageElement newDocumentObject:reference];
	MAD_PASS(drawing.renderError == nil, "a valid field PNG resolves without error");
	MAD_PASS(datasource.columnReads == 1, "the field image performs one selected-column read");
	MAD_PASS_EQUAL([(MADPrintPageElementImage *)drawing renderedImageData], png,
				   "the validated field PNG bytes are exposed");
	MAD_PASS(store.decodeCount == 1, "the operation store owns the field resource");

	datasource.rowData = @{ @"photo" : [NSNull null] };
	MADPrintPageElement *blank = [MADPrintPageElement newDocumentObject:reference];
	MAD_PASS(blank.renderError == nil && [(MADPrintPageElementImage *)blank renderedImageData] == nil,
			 "SQL NULL for a field image is blank geometry without error");

	datasource.rowData = @{ @"photo" : @"not binary" };
	MADPrintPageElement *wrong = [MADPrintPageElement newDocumentObject:reference];
	NSError *underlying = wrong.renderError.userInfo[NSUnderlyingErrorKey];
	MAD_PASS(wrong.renderError != nil && [underlying.domain isEqualToString:MADFieldImageErrorDomain] &&
			 underlying.code == MADFieldImageErrorWrongType,
			 "a non-binary field value is a structured wrong-type refusal");

	datasource.rowData = @{ @"photo" : [NSData data] };
	MADPrintPageElement *empty = [MADPrintPageElement newDocumentObject:reference];
	underlying = empty.renderError.userInfo[NSUnderlyingErrorKey];
	MAD_PASS(empty.renderError != nil && underlying.code == MADImageResourceErrorEmptyData,
			 "zero-length field data refuses distinctly from SQL NULL");

	// Field admission ceilings are checked before decode and do not apply to static images.
	MADImageResourceStore *narrow = [[MADImageResourceStore alloc] initWithBackend:MADImageResourceBackendCairo
		decodedByteLimit:1024 * 1024 encodedByteLimit:1024 * 1024 entryLimit:32
		smallObjectEntryLimit:32 smallObjectByteAllowance:0
		fieldEncodedByteLimit:png.length - 1 fieldPixelBufferByteLimit:1024 * 1024];
	NSError *limitError = nil;
	MAD_PASS([narrow resourceForFieldPNGData:png error:&limitError] == nil &&
			 limitError.code == MADImageResourceErrorResourceLimitExceeded && narrow.decodeCount == 0,
			 "field encoded bytes one above the ceiling are refused before decode");
	MAD_PASS([narrow resourceForPNGData:png error:NULL] != nil,
			 "static embedded images are not subject to field admission ceilings");
	MAD_PASS([narrow resourceForFieldPNGData:[NSData data] error:&limitError] == nil &&
			 limitError.code == MADImageResourceErrorEmptyData,
			 "zero-length field data has its own refusal");
	[[NSFileManager defaultManager] removeItemAtURL:directory error:nil];
}

MAD_TEST_MAIN("MADImageElementTests",
	MAD_TEST(testTheReferenceHandsBackTheStoredPNG),
	MAD_TEST(testTheDrawingObjectAnswersTheStoredPNG),
	MAD_TEST(testTheDrawingObjectAnswersNilWithoutAnImage),
	MAD_TEST(testTheLineRepresentationCarriesTheImage),
	MAD_TEST(testATextLineHasNoImageData),
	MAD_TEST(testImagePlaceholdersAndMalformedPayloads),
	MAD_TEST(testImageResourceStoreReuseLimitsAndBypass),
	MAD_TEST(testFieldImagePresentationAdmissionAndRefusals));
