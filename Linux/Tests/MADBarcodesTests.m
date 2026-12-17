//
//  MADBarcodesTests.m
//  Linux/Tests
//
//  The headless half of the MADBarcodes suite: the type-to-class factory and
//  name table, and the UIKit-free render core -- zint's bitmap through libpng
//  into PNG bytes.  The Apple XCTest suite (MADBarcodes/MADBarcodesTests) covers
//  the drawing and cache paths that need a UIkit.
//

#import "MADTestSupport.h"

#import <MADBarcodes/MADBarcode.h>
#import <MADBarcodes/MADBarcodeType.h>
#import <MADBarcodes/zint.h>
#import <MADBarcodes/png.h>

#include <stdlib.h>
#include <string.h>

static void testFactoryBuildsCode128(void) {
	MADBarcode *barcode = [MADBarcode newBarcodeWithType: MADBarcodeTypeCODE128];
	MAD_PASS(barcode != nil, "the factory builds Code 128");
	MAD_PASS_EQUAL(NSStringFromClass([barcode class]), @"MADBarcodeCode128Iso15417",
				   "the factory answers the Code 128 class");
	MAD_PASS_EQUAL(barcode.name, @"Code 128 (ISO 15417)", "the name table answers the type's name");
}

static void testNameTableAnswersASymbology(void) {
	MAD_PASS_EQUAL([MADBarcode newBarcodeNameForType: MADBarcodeTypeQrcode],
				   @"QR Code (ISO 18004)", "QR Code is in the name table");
}

static void testRenderedPNGDataIsAPNG(void) {
	MADBarcode *barcode = [MADBarcode newBarcodeWithType: MADBarcodeTypeCODE128];
	barcode.input = @"MAD-2026";
	barcode.humanReadable = YES;
	barcode.barcodeHeight = 40;

	NSData *png = [barcode renderedPNGData];
	MAD_NEED(png != nil, @"the Code 128 render produced no bytes");

	const uint8_t *bytes = png.bytes;
	MAD_PASS(png.length > 33, "the render is longer than the PNG signature and IHDR");
	MAD_PASS(bytes[0] == 0x89 && bytes[1] == 'P' && bytes[2] == 'N' && bytes[3] == 'G',
			 "the bytes carry the PNG signature");

	// The IHDR is the first chunk: width and height are big-endian 32-bit at 16 and 20.
	uint32_t width = ((uint32_t)bytes[16] << 24) | ((uint32_t)bytes[17] << 16) |
					 ((uint32_t)bytes[18] << 8) | (uint32_t)bytes[19];
	uint32_t height = ((uint32_t)bytes[20] << 24) | ((uint32_t)bytes[21] << 16) |
					  ((uint32_t)bytes[22] << 8) | (uint32_t)bytes[23];
	MAD_PASS(width > 0 && height > 0, "the PNG header carries a non-zero size (%u x %u)",
			 width, height);
}

static void testInvalidInputReportsTheMessage(void) {
	MADBarcode *barcode = [MADBarcode newBarcodeWithType: MADBarcodeTypeCODE128];
	barcode.input = @"";

	NSString *message = nil;
	NSData *png = [barcode renderedPNGDataWithErrorMessage: &message];
	MAD_PASS(png == nil, "empty input does not render");
	MAD_PASS(message.length > 0, "the failed zint pass reports a message");
}

static void testRenderCacheKeyCoversTheInput(void) {
	MADBarcode *first = [MADBarcode newBarcodeWithType: MADBarcodeTypeCODE128];
	first.input = @"A";
	MADBarcode *second = [MADBarcode newBarcodeWithType: MADBarcodeTypeCODE128];
	second.input = @"B";

	MAD_PASS(![first.renderCacheKey isEqualToString: second.renderCacheKey],
			 "two inputs have two render keys");
}


static void testRenderedPNGDataMatchesTheZintBitmap(void) {
	MADBarcode *barcode = [MADBarcode newBarcodeWithType: MADBarcodeTypeCODE128];
	barcode.input = @"MAD-2026";
	barcode.humanReadable = YES;
	barcode.barcodeHeight = 40;

	NSData *png = [barcode renderedPNGData];
	MAD_NEED(png != nil, @"the Code 128 render produced no bytes");

	// Encode the same payload and settings independently through zint, then compare
	// the decoded PNG pixels with zint's bitmap.  Dimensions alone would not prove
	// the payload is present.
	struct zint_symbol *reference = ZBarcode_Create();
	MAD_NEED(reference != NULL, @"zint allocates a reference symbol");
	if (reference == NULL) return;
	reference->symbology = barcode.barcodeType;
	reference->height = (float)barcode.barcodeHeight;
	reference->border_width = (int)barcode.barcodeBorderWidth;
	reference->whitespace_width = (int)barcode.whitespaceWidth;
	reference->show_hrt = barcode.humanReadable;
	reference->output_options = barcode.barcodeBorderStyle;
	reference->scale = 1.0f;
	reference->input_mode = UNICODE_MODE;
	reference->option_1 = (int)barcode.option1;
	reference->option_2 = (int)barcode.option2;
	reference->option_3 = (int)barcode.option3;
	const char *input = barcode.input.UTF8String;
	int encoded = ZBarcode_Encode_and_Buffer(reference, (const unsigned char *)input, (int)strlen(input), 0);
	MAD_PASS(encoded == 0, "zint independently encodes the payload");
	MAD_PASS(reference->bitmap != NULL && reference->bitmap_width > 0 && reference->bitmap_height > 0,
			 "the independent zint encode produced a bitmap");

	png_image image;
	memset(&image, 0, sizeof(image));
	image.version = PNG_IMAGE_VERSION;
	MAD_PASS(png_image_begin_read_from_memory(&image, png.bytes, (size_t)png.length) != 0,
			 "the MADBarcode PNG reads through libpng");
	image.format = PNG_FORMAT_RGB;
	size_t rowBytes = (size_t)image.width * 3;
	unsigned char *pixels = malloc(rowBytes * (size_t)image.height);
	MAD_NEED(pixels != NULL, @"the decoded pixel buffer allocates");
	if (pixels != NULL) {
		int decoded = png_image_finish_read(&image, NULL, pixels, 0, NULL);
		MAD_PASS(decoded != 0, "the PNG decodes to RGB pixels");
		if (decoded != 0) {
			MAD_PASS(image.width == (png_uint_32)reference->bitmap_width &&
					 image.height == (png_uint_32)reference->bitmap_height,
					 "the PNG dimensions match the independent zint bitmap (%ux%u)",
					 (unsigned)image.width, (unsigned)image.height);
			BOOL same = image.width == (png_uint_32)reference->bitmap_width &&
						image.height == (png_uint_32)reference->bitmap_height &&
						memcmp(pixels, reference->bitmap, rowBytes * (size_t)image.height) == 0;
			MAD_PASS(same, "every decoded PNG pixel matches the independent zint bitmap for MAD-2026");
		}
		free(pixels);
	}
	png_image_free(&image);
	ZBarcode_Delete(reference);
}

MAD_TEST_MAIN("MADBarcodesTests",
	MAD_TEST(testFactoryBuildsCode128),
	MAD_TEST(testNameTableAnswersASymbology),
	MAD_TEST(testRenderedPNGDataIsAPNG),
	MAD_TEST(testInvalidInputReportsTheMessage),
	MAD_TEST(testRenderCacheKeyCoversTheInput),
	MAD_TEST(testRenderedPNGDataMatchesTheZintBitmap));
