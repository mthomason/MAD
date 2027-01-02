//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADReportExporterPDFCairo.m
//  MAD
//
//  See MADReportExporterPDFCairo.h.  The page walk is MADReportPageBuilder's, the
//  same one json-report serializes and the HTML facsimile prints; each line is drawn
//  where the walk placed it -- text through FreeType at the line's font, size,
//  weight, slant and alignment, a picture (an image element's PNG or a barcode's
//  symbol) aspect-fitted into its frame, and the text's decorations as filled
//  rectangles.
//
//  Fonts: the documents name the Apple fonts (Helvetica Neue, Verdana, Courier,
//  Times New Roman, Arial, Georgia); the bundled substitutes are Liberation Sans,
//  Serif and Mono (SIL OFL 1.1).  The faces are not metric-identical to the Apple
//  fonts -- Verdana is the widest gap, since Liberation Sans is Arial's metric twin
//  -- so a line can be a little wider or narrower than Core Graphics drew it.  What
//  cannot differ is where the line is, what it says, and how it is styled: those are
//  the walk's, and this file only draws them.
//
//  Kerning is FreeType's: the face's own `kern` table, read at the line's size
//  (UNFITTED, so unhinted like the advances).  No advance is invented here; the
//  only arithmetic is the conversion from the face's 26.6 metrics to points.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADReportExporterPDFCairo.h"

#import "MADImageResource.h"
#import "MADReportFormatter.h"
#import "MADReportLineRepresentation.h"
#import "MADReportPageBuilder.h"
#import "MADReportPageRepresentation.h"
#import "MADReportSectionRepresentation.h"
#import "MADReportSectionRowsRepresentation.h"

#import <MAD/MADAlignment.h>
#import <MAD/MADDocumentRenderProtocol.h>
#import <MAD/MADReportLineStyle.h>
#import <MAD/MADPrintPageRendererDataSource.h>

#import <Foundation/NSArray.h>
#import <Foundation/NSData.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSError.h>
#import <Foundation/NSFileHandle.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSString.h>
#import <Foundation/NSUUID.h>
#import <Foundation/NSValue.h>

#import <MADFoundation/madlog.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/MADFileSystemPath.h>

#include <cairo.h>
#include <cairo-pdf.h>
#include <cairo-ft.h>

#include <ft2build.h>
#include FT_FREETYPE_H
#include FT_GLYPH_H
#include FT_TRUETYPE_TABLES_H

#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#if defined(_WIN32)
#include <windows.h>
#include <io.h>
#endif

#if defined(__linux__)
#include <unistd.h>
#endif

// The one date the deterministic mode pins, the same instant the Apple body pins in
// the trailer ("20010112000000", the PDF epoch).
static NSString * const MADReportPDFPinnedDate = @"2001-01-12T00:00:00Z";

// The PDF's own spelling of the document's producer, as the Apple body's
// kCGPDFContextCreator is.
static NSString * const MADReportPDFCreator = @"MAD® Designer";

// The faces the bundle carries, by family and trait.  Liberation Sans is Arial's
// metric twin; Serif is Times New Roman's; Mono is Courier New's.
typedef NS_ENUM(NSUInteger, MADReportPDFFamily) {
	MADReportPDFFamilySans = 0,
	MADReportPDFFamilySerif = 1,
	MADReportPDFFamilyMono = 2,
};

static NSString *MADReportPDFFaceFile(MADReportPDFFamily family, BOOL bold, BOOL italic) {
	NSString *stem = @"LiberationSans";
	if (family == MADReportPDFFamilySerif) stem = @"LiberationSerif";
	if (family == MADReportPDFFamilyMono) stem = @"LiberationMono";

	NSString *trait = @"Regular";
	if (bold && italic) trait = @"BoldItalic";
	else if (bold) trait = @"Bold";
	else if (italic) trait = @"Italic";
	return [stem stringByAppendingString: [@"-" stringByAppendingString: trait]];
}

// A font name is a family, a PostScript name or a designer's label ("Helvetica
// Neue", "HelveticaNeue-Bold", "TimesNewRomanPSMT").  Normalise it to lower case
// without spaces, then read the family and the two traits out of the words it
// carries.  The element's own bold/italic flags are OR-ed in by the caller: on Apple
// they are descriptor traits on top of the family, and a "-Bold" face name makes the
// same statement.
static MADReportPDFFamily MADReportPDFFamilyForName(NSString *name, BOOL *bold, BOOL *italic) {
	if (bold != NULL) *bold = NO;
	if (italic != NULL) *italic = NO;

	NSString *normalised = [name lowercaseString];
	normalised = [normalised stringByReplacingOccurrencesOfString: @" " withString: @""];
	normalised = [normalised stringByReplacingOccurrencesOfString: @"_" withString: @""];

	if ([normalised rangeOfString: @"bold"].location != NSNotFound && bold != NULL) *bold = YES;
	if (([normalised rangeOfString: @"italic"].location != NSNotFound ||
		 [normalised rangeOfString: @"oblique"].location != NSNotFound) && italic != NULL) *italic = YES;

	// The monospace test comes first so "Courier New" cannot fall through to the
	// sans default; "serif" is only reached by names that say so.
	if ([normalised rangeOfString: @"courier"].location != NSNotFound ||
		[normalised rangeOfString: @"mono"].location != NSNotFound ||
		[normalised rangeOfString: @"consol"].location != NSNotFound ||
		[normalised rangeOfString: @"menlo"].location != NSNotFound) {
		return MADReportPDFFamilyMono;
	}
	if ([normalised rangeOfString: @"times"].location != NSNotFound ||
		[normalised rangeOfString: @"georgia"].location != NSNotFound ||
		[normalised rangeOfString: @"serif"].location != NSNotFound ||
		[normalised rangeOfString: @"palatino"].location != NSNotFound ||
		[normalised rangeOfString: @"baskerville"].location != NSNotFound ||
		[normalised rangeOfString: @"garamond"].location != NSNotFound) {
		return MADReportPDFFamilySerif;
	}
	return MADReportPDFFamilySans;
}

#pragma mark - Where the fonts are

// The executable's directory, or nil.  /proc/self/exe is the exact answer on
// Linux; elsewhere argv[0] is, and a relative one is resolved against the working
// directory (which is how a build tree's test binaries are invoked).
static NSString *MADReportPDFExecutableDirectory(void) {
#if defined(__linux__)
	char buffer[4096];
	ssize_t length = readlink("/proc/self/exe", buffer, sizeof(buffer) - 1);
	if (length > 0 && length < (ssize_t)(sizeof(buffer) - 1)) {
		buffer[length] = '\0';
		return [NSString stringWithUTF8String: buffer].stringByDeletingLastPathComponent;
	}
#endif
	NSArray <NSString *> *arguments = [NSProcessInfo processInfo].arguments;
	if (arguments.count == 0) return nil;
	NSString *executable = arguments[0];
	// -isAbsolutePath is not reliable for a Windows drive path in every
	// Foundation, so the drive and UNC forms are recognised here too.
	BOOL absolute = [executable hasPrefix: @"/"] || [executable hasPrefix: @"\\\\"];
#if defined(_WIN32)
	if (!absolute && executable.length >= 3) {
		unichar drive = [executable characterAtIndex: 0];
		unichar colon = [executable characterAtIndex: 1];
		unichar slash = [executable characterAtIndex: 2];
		absolute = ((drive >= 'A' && drive <= 'Z') || (drive >= 'a' && drive <= 'z')) &&
				   colon == ':' && (slash == '\\' || slash == '/');
	}
#endif
	if (!absolute) {
		executable = [[[NSFileManager defaultManager] currentDirectoryPath]
					  stringByAppendingPathComponent: executable];
	}
	return executable.stringByDeletingLastPathComponent;
}

#pragma mark - Shaping

// One shaped line: the glyphs in the face's own order, their positions in points
// from the line's own left edge, and the line's measured width.  The positions
// include the face's `kern` values -- FreeType's, unscaled from font units.
typedef struct {
	cairo_glyph_t *glyphs;
	size_t count;
	double width;
} MADReportPDFShapedText;

static MADReportPDFShapedText MADReportPDFShapedTextEmpty(void) {
	MADReportPDFShapedText shaped;
	shaped.glyphs = NULL;
	shaped.count = 0;
	shaped.width = 0.0;
	return shaped;
}

static void MADReportPDFShapedTextFree(MADReportPDFShapedText shaped) {
	if (shaped.glyphs != NULL) free(shaped.glyphs);
}

static double MADReportPDFScale(FT_Face face, double size) {
	double units = (double)(face->units_per_EM > 0 ? face->units_per_EM : 2048);
	return size / units;
}

// The UTF-16 string as Unicode scalars, without control characters (a line break
// has no glyph; Core Text breaks the line there, and the walk's frames are one line
// apiece, so the PDF keeps the text on that line with a space where the break was).
static NSUInteger MADReportPDFScalars(NSString *text, uint32_t *scalars, NSUInteger capacity) {
	NSUInteger count = 0;
	NSUInteger index = 0;
	NSUInteger length = text.length;
	while (index < length && count < capacity) {
		unichar unit = [text characterAtIndex: index++];
		uint32_t scalar = unit;
		if (unit >= 0xD800 && unit <= 0xDBFF && index < length) {
			unichar low = [text characterAtIndex: index];
			if (low >= 0xDC00 && low <= 0xDFFF) {
				index++;
				scalar = 0x10000 + (((uint32_t)(unit - 0xD800)) << 10) + (uint32_t)(low - 0xDC00);
			}
		}
		if (scalar < 0x20 || scalar == 0x7F) {
			// A line break, tab or other control has no glyph; the walk's frame is
			// one line, so it draws as a space's advance (the renderer's own break
			// has nowhere to go in a fixed frame).
			if (scalar == 0x7F) continue;
			scalar = 0x20;
		}
		scalars[count++] = scalar;
	}
	return count;
}

static MADReportPDFShapedText MADReportPDFShapeScalars(const uint32_t *scalars,
													   NSUInteger count,
													   FT_Face face) {

	MADReportPDFShapedText shaped = MADReportPDFShapedTextEmpty();
	if (count == 0) return shaped;

	shaped.glyphs = calloc(count, sizeof(cairo_glyph_t));
	if (shaped.glyphs == NULL) return shaped;

	// The face's size is the caller's (the line's size): an unhinted glyph's
	// advance in 26.6 device units at the PDF surface's 1-point device scale, and
	// the face's `kern` table at the same size.  Both depend only on (face, size),
	// so two exports shape the same text identically.
	double pen = 0.0;
	FT_UInt previous = 0;

	for (NSUInteger index = 0; index < count; index++) {
		FT_UInt glyphIndex = FT_Get_Char_Index(face, scalars[index]);

		if (index > 0 && previous != 0 && glyphIndex != 0) {
			FT_Vector kerning;
			if (FT_Get_Kerning(face, previous, glyphIndex, FT_KERNING_UNFITTED, &kerning) == 0) {
				pen += (double)kerning.x / 64.0;
			}
		}

		shaped.glyphs[index].index = glyphIndex;
		shaped.glyphs[index].x = pen;
		shaped.glyphs[index].y = 0.0;

		if (FT_Load_Glyph(face, glyphIndex, FT_LOAD_NO_HINTING) == 0) {
			pen += (double)face->glyph->advance.x / 64.0;
		}
		previous = glyphIndex;
	}

	shaped.count = count;
	shaped.width = pen;
	return shaped;
}

// NSLineBreakByTruncatingTail, which MADElementStylizedText sets: the line is one
// line, and what does not fit is cut and ends with an ellipsis.
static MADReportPDFShapedText MADReportPDFShapeText(NSString *text,
													FT_Face face,
													double maxWidth) {

	if (text.length == 0) return MADReportPDFShapedTextEmpty();

	uint32_t *scalars = calloc(text.length + 1, sizeof(uint32_t));
	if (scalars == NULL) return MADReportPDFShapedTextEmpty();
	NSUInteger count = MADReportPDFScalars(text, scalars, text.length + 1);
	MADReportPDFShapedText shaped = MADReportPDFShapeScalars(scalars, count, face);

	if (shaped.glyphs == NULL || shaped.width <= maxWidth || maxWidth <= 0.0) {
		free(scalars);
		return shaped;
	}

	uint32_t ellipsisScalar = 0x2026;
	MADReportPDFShapedText ellipsis = MADReportPDFShapeScalars(&ellipsisScalar, 1, face);
	double ellipsisWidth = ellipsis.width;
	MADReportPDFShapedTextFree(ellipsis);

	if (ellipsisWidth > maxWidth) {
		MADReportPDFShapedTextFree(shaped);
		free(scalars);
		return MADReportPDFShapedTextEmpty();
	}

	// The longest scalar prefix whose width, with the ellipsis, fits the frame.
	// Width is monotonic in the prefix length, so the search is a bisection; the
	// kerning at the cut is recomputed for each candidate.
	NSUInteger low = 0;
	NSUInteger high = count;
	MADReportPDFShapedText best = MADReportPDFShapedTextEmpty();
	while (low < high) {
		NSUInteger middle = (low + high + 1) / 2;
		MADReportPDFShapedText candidate = MADReportPDFShapeScalars(scalars, middle, face);
		if (candidate.glyphs != NULL && candidate.width + ellipsisWidth <= maxWidth) {
			MADReportPDFShapedTextFree(best);
			best = candidate;
			low = middle;
		} else {
			MADReportPDFShapedTextFree(candidate);
			high = middle - 1;
		}
	}
	free(scalars);
	MADReportPDFShapedTextFree(shaped);

	if (best.glyphs == NULL) {
		best = MADReportPDFShapeScalars(&ellipsisScalar, 1, face);
		return best;
	}

	cairo_glyph_t *glyphs = realloc(best.glyphs, (best.count + 1) * sizeof(cairo_glyph_t));
	if (glyphs != NULL) {
		best.glyphs = glyphs;
		best.glyphs[best.count].index = FT_Get_Char_Index(face, ellipsisScalar);
		best.glyphs[best.count].x = best.width;
		best.glyphs[best.count].y = 0.0;
		best.count += 1;
		best.width += ellipsisWidth;
	}
	return best;
}

#pragma mark - Image decoding

typedef struct {
	const uint8_t *bytes;
	NSUInteger length;
	NSUInteger offset;
} MADReportPDFPNGReader;

static cairo_status_t MADReportPDFReadPNG(void *closure, unsigned char *buffer, unsigned int length) {
	MADReportPDFPNGReader *reader = (MADReportPDFPNGReader *)closure;
	NSUInteger remaining = reader->length - reader->offset;
	// A short read is EOF, and cairo's own reader reports it as an error: a
	// "successful" short buffer would hand libpng uninitialised bytes.
	if ((NSUInteger)length > remaining) {
		return CAIRO_STATUS_READ_ERROR;
	}
	if (length > 0) {
		memcpy(buffer, reader->bytes + reader->offset, length);
		reader->offset += length;
	}
	return CAIRO_STATUS_SUCCESS;
}

#pragma mark - The stream a PDF is written to

typedef struct {
	int fd;
	BOOL failed;
} MADReportPDFFileTarget;

static cairo_status_t MADReportPDFWrite(void *closure, const unsigned char *data, unsigned int length) {
	MADReportPDFFileTarget *target = (MADReportPDFFileTarget *)closure;
	if (target->fd < 0) { target->failed = YES; return CAIRO_STATUS_WRITE_ERROR; }
	const unsigned char *cursor = data;
	unsigned int remaining = length;
	while (remaining > 0) {
#if defined(_WIN32)
		int written = _write(target->fd, cursor, remaining);
#else
		ssize_t written = write(target->fd, cursor, remaining);
#endif
		if (written < 0) {
#if !defined(_WIN32)
			if (errno == EINTR) continue;
#endif
			target->failed = YES;
			return CAIRO_STATUS_WRITE_ERROR;
		}
		if (written == 0) { target->failed = YES; return CAIRO_STATUS_WRITE_ERROR; }
		cursor += written;
		remaining -= (unsigned int)written;
	}
	return CAIRO_STATUS_SUCCESS;
}

#pragma mark - The writer

// The faces are process-wide.  cairo caches its font faces and scaled fonts by the
// FT_Face pointer, so a writer that opened and freed a set per export could be
// handed a stale cache entry when the allocator reused an address -- observed as
// intermittent Tj/TJ differences between two deterministic exports.  One set of
// faces for the process removes the churn (and the load cost); exports are
// serialized because the FT face is shared.
static NSRecursiveLock *MADReportPDFSharedLock = nil;
static FT_Library MADReportPDFSharedLibrary = NULL;
static FT_Face MADReportPDFSharedFaces[3][2][2];	// family, bold, italic
static NSMutableArray <NSData *> *MADReportPDFSharedData = nil;
static BOOL MADReportPDFSharedLoaded = NO;

@interface MADReportExporterPDFCairo ()
- (BOOL)writeDocumentUnlocked:(id <MADDocumentDataProtocol>)document
						toURL:(NSURL *)url
					  options:(MADReportExportOptions)options
				  pageBuilder:(nullable MADReportPageBuilder *)pageBuilder
						error:(NSError * _Nullable __autoreleasing *)error;
@end

@implementation MADReportExporterPDFCairo {
	NSMutableDictionary <NSString *, NSValue *> *_scaledFonts;
	NSMutableArray <NSValue *> *_fontFaces;
}

+ (NSString *)fontsDirectory {
	static NSString *directory = nil;
	static BOOL resolved = NO;
	@synchronized (self) {
		if (resolved) return directory;
		resolved = YES;

		NSMutableArray <NSString *> *candidates = [NSMutableArray array];
		const char *override = NULL;
#if defined(_WIN32)
		char *windowsOverride = NULL;
		size_t windowsOverrideLength = 0;
		if (_dupenv_s(&windowsOverride, &windowsOverrideLength, "MAD_FONTS_DIR") == 0) {
			override = windowsOverride;
		}
#else
		override = getenv("MAD_FONTS_DIR");
#endif
		if (override != NULL && override[0] != '\0') {
			[candidates addObject: [NSString stringWithUTF8String: override]];
		}
#if defined(_WIN32)
		free(windowsOverride);
#endif
		NSString *executableDirectory = MADReportPDFExecutableDirectory();
		if (executableDirectory.length > 0) {
			[candidates addObject: [executableDirectory stringByAppendingPathComponent: @"fonts"]];
			// The build trees keep the fonts one level above the test binaries.
			[candidates addObject: [[executableDirectory stringByDeletingLastPathComponent]
									stringByAppendingPathComponent: @"fonts"]];
			[candidates addObject: [[executableDirectory stringByDeletingLastPathComponent]
									stringByAppendingPathComponent: @"share/mad/fonts"]];
		}
		[candidates addObject: @"/usr/local/share/mad/fonts"];
		[candidates addObject: @"/usr/share/mad/fonts"];
		[candidates addObject: @"/usr/local/share/fonts/liberation"];
		[candidates addObject: @"/usr/share/fonts/truetype/liberation"];

		for (NSString *candidate in candidates) {
			NSString *probe = [[candidate stringByAppendingPathComponent:
								MADReportPDFFaceFile(MADReportPDFFamilySans, NO, NO)]
							   stringByAppendingPathExtension: @"ttf"];
			if (MADFileSystemPathExists(probe, NULL)) {
				directory = [candidate copy];
				break;
			}
		}
		return directory;
	}
}

+ (NSError *)errorWithCode:(NSInteger)code description:(NSString *)description {
	return [NSError errorWithDomain: @"MADReportExport"
							   code: code
						   userInfo: @{ NSLocalizedDescriptionKey: description }];
}

- (instancetype)init {
	if (self = [super init]) {
		_scaledFonts = [[NSMutableDictionary alloc] init];
		_fontFaces = [[NSMutableArray alloc] init];
	}
	return self;
}

- (void)dealloc {
	// The FT faces outlive the writer; only the per-export cairo objects go.
	for (NSValue *value in _scaledFonts.allValues) {
		cairo_scaled_font_destroy((cairo_scaled_font_t *)value.pointerValue);
	}
	for (NSValue *value in _fontFaces) {
		cairo_font_face_destroy((cairo_font_face_t *)value.pointerValue);
	}
}

+ (NSRecursiveLock *)sharedLock {
	@synchronized (self) {
		if (MADReportPDFSharedLock == nil) {
			MADReportPDFSharedLock = [[NSRecursiveLock alloc] init];
		}
		return MADReportPDFSharedLock;
	}
}

#pragma mark - Fonts

+ (BOOL)loadSharedFontsWithError:(NSError * _Nullable __autoreleasing *)error {
	@synchronized (self) {
		if (MADReportPDFSharedLoaded) return YES;

		NSString *directory = [MADReportExporterPDFCairo fontsDirectory];
		if (directory.length == 0) {
			if (error) {
				*error = [MADReportExporterPDFCairo errorWithCode: 6 description:
						  NSLocalizedString(@"The PDF export needs the bundled Liberation fonts, and they were not found. "
											@"Set MAD_FONTS_DIR to the directory holding LiberationSans-Regular.ttf "
											@"(the Linux image installs them in /usr/local/share/mad/fonts).",
											@"Error when the PDF writer cannot find its bundled fonts.")];
			}
			return NO;
		}

		if (FT_Init_FreeType(&MADReportPDFSharedLibrary) != 0) {
			if (error) {
				*error = [MADReportExporterPDFCairo errorWithCode: 7 description:
						  NSLocalizedString(@"The PDF export could not start FreeType.",
											@"Error when the PDF writer cannot initialize FreeType.")];
			}
			return NO;
		}

		NSMutableArray <NSData *> *fontData = [NSMutableArray array];
		for (NSUInteger family = 0; family < 3; family++) {
			for (NSUInteger bold = 0; bold < 2; bold++) {
				for (NSUInteger italic = 0; italic < 2; italic++) {
					NSString *file = MADReportPDFFaceFile((MADReportPDFFamily)family, bold == 1, italic == 1);
					NSString *path = [[directory stringByAppendingPathComponent: file]
									  stringByAppendingPathExtension: @"ttf"];
					// Loaded from memory rather than by path: GNUstep's Windows
					// -fileSystemRepresentation is UTF-16, and FreeType's path API takes
					// char.  The bytes stay alive with the face for the process.
					NSData *data = MADFileSystemReadDataAtPath(path, NULL);
					FT_Face face = NULL;
					if (data.length == 0 ||
						FT_New_Memory_Face(MADReportPDFSharedLibrary, data.bytes,
										   (FT_Long)data.length, 0, &face) != 0) {
						if (error) {
							*error = [MADReportExporterPDFCairo errorWithCode: 8 description:
									  [NSString stringWithFormat:
									   NSLocalizedString(@"The PDF export could not open the bundled font %@.",
														 @"Error when one bundled PDF font is unreadable; %@ is the file name."),
									   path]];
						}
						return NO;
					}
					[fontData addObject: data];
					// A face has no size until one is set, and FT_Load_Glyph refuses a
					// sizeless face.  Each line sets its own size before shaping.
					FT_Set_Char_Size(face, 0, 12 * 64, 72, 72);
					MADReportPDFSharedFaces[family][bold][italic] = face;
				}
			}
		}
		MADReportPDFSharedData = fontData;
		MADReportPDFSharedLoaded = YES;
		return YES;
	}
}

- (BOOL)loadFontsWithError:(NSError * _Nullable __autoreleasing *)error {
	return [MADReportExporterPDFCairo loadSharedFontsWithError: error];
}

// The style's face: the family its font name maps to, with the element's bold and
// italic flags -- and any the name itself states -- choosing the face.
- (FT_Face)faceForStyle:(MADReportLineStyle *)style {
	BOOL bold = NO;
	BOOL italic = NO;
	NSString *name = style.fontName.length > 0 ? style.fontName : @"Helvetica Neue";
	MADReportPDFFamily family = MADReportPDFFamilyForName(name, &bold, &italic);
	bold = bold || style.bold;
	italic = italic || style.italic;
	return MADReportPDFSharedFaces[family][bold ? 1 : 0][italic ? 1 : 0];
}

// The scaled font for one face at one size: cairo's glyph positions and the PDF
// font resource are keyed by it, so one per (face, size) per export.
- (cairo_scaled_font_t *)scaledFontForFace:(FT_Face)face size:(double)size {
	NSString *key = [NSString stringWithFormat: @"%p/%.4f", (void *)face, size];
	NSValue *cached = _scaledFonts[key];
	if (cached != nil) {
		return (cairo_scaled_font_t *)cached.pointerValue;
	}

	cairo_font_face_t *fontFace = cairo_ft_font_face_create_for_ft_face(face, 0);
	if (cairo_font_face_status(fontFace) != CAIRO_STATUS_SUCCESS) {
		cairo_font_face_destroy(fontFace);
		return NULL;
	}
	[_fontFaces addObject: [NSValue valueWithPointer: fontFace]];

	cairo_matrix_t fontMatrix, identity;
	cairo_matrix_init_scale(&fontMatrix, size, size);
	cairo_matrix_init_identity(&identity);
	cairo_font_options_t *options = cairo_font_options_create();
	// The PDF's glyph outlines are vector; hinting would only change the widths
	// cairo records, and a report should not depend on a pixel grid's idea of an
	// advance.
	cairo_font_options_set_hint_style(options, CAIRO_HINT_STYLE_NONE);
	cairo_font_options_set_hint_metrics(options, CAIRO_HINT_METRICS_OFF);

	cairo_scaled_font_t *scaled = cairo_scaled_font_create(fontFace, &fontMatrix, &identity, options);
	cairo_font_options_destroy(options);
	if (cairo_scaled_font_status(scaled) != CAIRO_STATUS_SUCCESS) {
		cairo_scaled_font_destroy(scaled);
		return NULL;
	}
	_scaledFonts[key] = [NSValue valueWithPointer: scaled];
	return scaled;
}

#pragma mark - Drawing

// A filled rectangle in the walk's coordinates.  Cairo's PDF surface uses the same
// y-down space as the walk (its page content carries the flip that turns it into
// PDF's y-up device space), so the frame is passed through unchanged.
static void MADReportPDFFillRect(cairo_t *cr, CGRect rect) {
	cairo_rectangle(cr, rect.origin.x, rect.origin.y, rect.size.width, rect.size.height);
	cairo_fill(cr);
}

- (void)drawDecorations:(MADReportLineStyle *)style
				  width:(double)width
				   face:(FT_Face)face
			   fontSize:(double)size
			   baseline:(double)baseline
				   left:(double)left
					 cr:(cairo_t *)cr {

	if (!style.underline && !style.strikethrough) return;

	double scale = MADReportPDFScale(face, size);
	TT_Postscript *postscript = (TT_Postscript *)FT_Get_Sfnt_Table(face, FT_SFNT_POST);

	cairo_set_source_rgb(cr, 0.0, 0.0, 0.0);
	if (style.underline) {
		// The PostScript underline position is negative below the baseline; the
		// walk's y axis grows downward, so subtracting it puts the rule below.
		double offset = postscript != NULL ? (double)postscript->underlinePosition * scale : -(0.10 * size);
		double thickness = postscript != NULL ? (double)postscript->underlineThickness * scale : 0.05 * size;
		if (thickness < 0.5) thickness = 0.5;
		CGRect rule = CGRectMake(left, baseline - offset, width, thickness);
		MADReportPDFFillRect(cr, rule);
	}
	if (style.strikethrough) {
		double offset = 0.30 * size;
		double thickness = 0.05 * size;
		if (thickness < 0.5) thickness = 0.5;
		CGRect rule = CGRectMake(left, baseline - offset, width, thickness);
		MADReportPDFFillRect(cr, rule);
	}
}

- (void)drawText:(NSString *)text
		   style:(MADReportLineStyle *)style
		   frame:(CGRect)frame
			  cr:(cairo_t *)cr {

	if (text.length == 0) return;

	FT_Face face = [self faceForStyle: style];
	if (face == NULL) return;
	double size = style.fontSize > 0.0 ? style.fontSize : 12.0;
	cairo_scaled_font_t *scaled = [self scaledFontForFace: face size: size];
	if (scaled == NULL) return;

	// The face's size is set here, per line, rather than read from cairo's lock:
	// cairo leaves the face in whatever state its last scaled font chose, and two
	// exports of one report must shape identically (the deterministic mode's
	// guarantee).  The advances, kerning and ascent below are then a pure
	// function of (face, size).
	FT_Set_Char_Size(face, 0, (FT_F26Dot6)(size * 64.0), 72, 72);
	MADReportPDFShapedText shaped = MADReportPDFShapeText(text, face, frame.size.width);
	double ascent = face->size != NULL
		? (double)face->size->metrics.ascender / 64.0
		: (double)face->ascender * MADReportPDFScale(face, size);

	if (shaped.glyphs == NULL || shaped.count == 0) {
		MADReportPDFShapedTextFree(shaped);
		return;
	}

	double left = frame.origin.x;
	switch (style.horizontalAlignment) {
		case MADHorizontalAlignmentCenter:
			left += (frame.size.width - shaped.width) / 2.0;
			break;
		case MADHorizontalAlignmentRight:
			left += frame.size.width - shaped.width;
			break;
		default:
			break;
	}
	double baseline = frame.origin.y + ascent;

	for (size_t index = 0; index < shaped.count; index++) {
		shaped.glyphs[index].x += left;
		shaped.glyphs[index].y = baseline;
	}

	cairo_set_scaled_font(cr, scaled);
	cairo_set_source_rgb(cr, 0.0, 0.0, 0.0);
	cairo_show_glyphs(cr, shaped.glyphs, (int)shaped.count);

	[self drawDecorations: style width: shaped.width face: face fontSize: size
				 baseline: baseline left: left cr: cr];

	MADReportPDFShapedTextFree(shaped);
}

// A decoded picture surface (an image element's shared immutable resource or a
// barcode's per-placement symbol) fitted into the line's frame the way the HTML
// facsimile fits it (object-fit: contain): the unit surface pixel maps to one
// user unit, so the CTM scales by the fit factor rather than the drawn size.
- (void)drawImageSurface:(cairo_surface_t *)image
			  pixelWidth:(double)imageWidth
			 pixelHeight:(double)imageHeight
				   frame:(CGRect)frame
					  cr:(cairo_t *)cr {

	if (image == NULL || imageWidth <= 0.0 || imageHeight <= 0.0 ||
		frame.size.width <= 0.0 || frame.size.height <= 0.0) {
		return;
	}
	double scale = fmin(frame.size.width / imageWidth, frame.size.height / imageHeight);
	double drawnWidth = imageWidth * scale;
	double drawnHeight = imageHeight * scale;
	double left = frame.origin.x + (frame.size.width - drawnWidth) / 2.0;
	double top = frame.origin.y + (frame.size.height - drawnHeight) / 2.0;

	// Both the image surface and the PDF user space are y-down, so the unit
	// square maps the picture upright with a positive scale.
	cairo_save(cr);
	cairo_translate(cr, left, top);
	cairo_scale(cr, scale, scale);
	cairo_set_source_surface(cr, image, 0.0, 0.0);
	cairo_pattern_set_filter(cairo_get_source(cr), CAIRO_FILTER_BILINEAR);
	cairo_paint(cr);
	cairo_restore(cr);
}

// A barcode's symbol: dynamic content cached by MADBarcode's own render cache,
// decoded per placement here and kept isolated from static-image resources.
- (void)drawImageData:(NSData *)data
				frame:(CGRect)frame
				   cr:(cairo_t *)cr {

	if (data.length == 0) return;

	MADReportPDFPNGReader reader;
	reader.bytes = data.bytes;
	reader.length = data.length;
	reader.offset = 0;

	cairo_surface_t *image = cairo_image_surface_create_from_png_stream(MADReportPDFReadPNG, &reader);
	if (cairo_surface_status(image) != CAIRO_STATUS_SUCCESS) {
		cairo_surface_destroy(image);
		return;
	}
	double imageWidth = (double)cairo_image_surface_get_width(image);
	double imageHeight = (double)cairo_image_surface_get_height(image);
	[self drawImageSurface:image pixelWidth:imageWidth pixelHeight:imageHeight frame:frame cr:cr];
	cairo_surface_destroy(image);
}

static NSError *MADReportPDFMissingImageSurfaceError(MADReportLineRepresentation *line,
														NSUInteger pageIndex) {
	NSString *description = NSLocalizedString(@"The image resource is unavailable for PDF drawing.",
		@"Error when a present image resource has no Cairo surface for PDF drawing.");
	NSString *reason = NSLocalizedString(@"The PDF image resource does not provide a Cairo surface.",
		@"Failure reason when a required static image surface is missing.");
	NSError *underlying = [NSError errorWithDomain:MADImageResourceErrorDomain
											   code:MADImageResourceErrorResourceUnavailable
										   userInfo:@{ NSLocalizedDescriptionKey: description,
													   NSLocalizedFailureReasonErrorKey: reason }];
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = description;
	info[NSLocalizedFailureReasonErrorKey] = reason;
	info[NSUnderlyingErrorKey] = underlying;
	NSNumber *identifier = [line staticImageElementIdentifier];
	if (identifier != nil) info[MADReportRenderElementIdentifierErrorKey] = identifier;
	info[MADReportRenderPageIndexErrorKey] = @(pageIndex);
	info[MADReportRenderOperationErrorKey] = @"image";
	return [NSError errorWithDomain:MADReportRenderErrorDomain
							   code:MADReportRenderErrorPageBuildFailed
						   userInfo:info];
}

// A static image element's immutable validated resource: the same Cairo surface
// is reused for every placement of equal content across pages.  A present
// resource without a surface is an invariant failure, never a silent blank.
- (BOOL)drawStaticImageResource:(MADStaticImageResource *)resource
						  frame:(CGRect)frame
						pageIndex:(NSUInteger)pageIndex
						line:(MADReportLineRepresentation *)line
							 cr:(cairo_t *)cr
						  error:(NSError * _Nullable __autoreleasing *)error {
	cairo_surface_t *image = (cairo_surface_t *)[resource decodedCairoSurface];
	if (image == NULL) {
		if (error != NULL) *error = MADReportPDFMissingImageSurfaceError(line, pageIndex);
		return NO;
	}
	[self drawImageSurface:image
				pixelWidth:(double)resource.pixelWidth
			   pixelHeight:(double)resource.pixelHeight
					 frame:frame
						cr:cr];
	return YES;
}

- (BOOL)drawPage:(MADReportPageRepresentation *)page
		   trim:(CGRect)trim
	 pageIndex:(NSUInteger)pageIndex
			 cr:(cairo_t *)cr
		  error:(NSError * _Nullable __autoreleasing *)error {

	// The renderer's white canvas, on the trim box (MADPrintPageRenderer
	// drawPageAtIndex: passes the trim box and paints it white).
	cairo_set_source_rgb(cr, 1.0, 1.0, 1.0);
	MADReportPDFFillRect(cr, trim);

	for (MADReportSectionRepresentation *section in [page allSections]) {
		for (MADReportSectionRowsRepresentation *row in [section allRows]) {
			for (MADReportLineRepresentation *line in [row allLines]) {
				MADStaticImageResource *resource = [line staticImageResource];
				if (resource != nil) {
					if (![self drawStaticImageResource:resource frame:line.frame
											 pageIndex:pageIndex line:line cr:cr error:error]) {
						return NO;
					}
					continue;
				}
				NSData *image = [line imageData];
				if (image != nil) {
					[self drawImageData: image frame: line.frame cr: cr];
				} else {
					NSString *text = [line text];
					if (text != nil) {
						[self drawText: text style: line.style frame: line.frame cr: cr];
					}
				}
			}
		}
	}
	return YES;
}

#pragma mark - The export

+ (BOOL)writeDocument:(id <MADDocumentDataProtocol>)document
				toURL:(NSURL *)url
			  options:(MADReportExportOptions)options
				error:(NSError * _Nullable __autoreleasing *)error {

	if (![document conformsToProtocol: @protocol(MADDocumentRenderProtocol)]) {
		if (error) {
			*error = [self errorWithCode: 3 description:
					  NSLocalizedString(@"PDF needs a document that renders (MADDocumentRenderProtocol).",
										@"Error when the PDF export has no renderable document.")];
		}
		return NO;
	}
	if (url == nil || !url.isFileURL || url.path.length == 0) {
		if (error) {
			*error = [self errorWithCode: 4 description:
					  NSLocalizedString(@"PDF needs a file to write to.", @"Error when the PDF export has no output file.")];
		}
		return NO;
	}

	MADReportExporterPDFCairo *writer = [[MADReportExporterPDFCairo alloc] init];
	return [writer writeDocument: document toURL: url options: options pageBuilder: nil error: error];
}

+ (BOOL)writeDocument:(id <MADDocumentDataProtocol>)document
				toURL:(NSURL *)url
			  options:(MADReportExportOptions)options
		  pageBuilder:(nullable MADReportPageBuilder *)pageBuilder
				error:(NSError * _Nullable __autoreleasing *)error {
	MADReportExporterPDFCairo *writer = [[MADReportExporterPDFCairo alloc] init];
	return [writer writeDocument: document toURL: url options: options pageBuilder: pageBuilder error: error];
}

static BOOL MADReportPDFCloseFD(int fd);

static NSError *MADReportPDFFileError(NSInteger code, NSString *description) {
	return [NSError errorWithDomain: @"MADReportExport"
							   code: code
						   userInfo: @{ NSLocalizedDescriptionKey: description }];
}

#if defined(_WIN32)
static wchar_t *MADReportPDFCopyWidePath(NSString *path) {
	return MADWinLongPathCopy(path);
}
#endif

static int MADReportPDFOpenStaging(NSString *destinationPath, NSString **outStagingPath) {
	if (outStagingPath != NULL) *outStagingPath = nil;
	NSString *parent = destinationPath.stringByDeletingLastPathComponent;
	if (parent.length == 0) return -1;
	NSURL *destinationURL = [NSURL fileURLWithPath:destinationPath isDirectory:NO];
	for (int attempt = 0; attempt < 32; attempt++) {
		NSURL *candidateURL = [MADURLFactory newStagingSiblingURLBesideURL:destinationURL
																   purpose:MADStagingSiblingPurposePDFExport
																identifier:NSUUID.UUID.UUIDString.lowercaseString];
		NSString *candidate = candidateURL.path;
		if (candidate.length == 0) return -1;
#if defined(_WIN32)
		wchar_t *wide = MADReportPDFCopyWidePath(candidate);
		if (wide == NULL) return -1;
		int fd = _wopen(wide, _O_WRONLY | _O_CREAT | _O_EXCL | _O_BINARY,
						_S_IREAD | _S_IWRITE);
		int openError = fd < 0 ? errno : 0;
		free(wide);
		if (fd >= 0) {
			if (outStagingPath != NULL) *outStagingPath = candidate;
			return fd;
		}
#else
		int fd = open(candidate.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL, 0666);
		int openError = fd < 0 ? errno : 0;
		if (fd >= 0) {
			if (outStagingPath != NULL) *outStagingPath = candidate;
			return fd;
		}
#endif
		if (openError != EEXIST) return -1;
	}
	return -1;
}

static void MADReportPDFDiscardStaging(NSString *stagingPath,
										 MADFileSystemFileIdentity identity,
										 BOOL haveIdentity) {
	if (stagingPath.length == 0 || !haveIdentity) return;
	(void)MADFileSystemRemoveSingleFileIfIdentityMatches(stagingPath, identity, NULL);
}

static BOOL MADReportPDFReplaceFile(NSString *stagingPath, NSString *destinationPath,
									MADFileSystemFileIdentity identity,
									BOOL haveIdentity,
									NSError * _Nullable __autoreleasing *error) {
#if defined(_WIN32)
	wchar_t *staged = MADReportPDFCopyWidePath(stagingPath);
	wchar_t *destination = MADReportPDFCopyWidePath(destinationPath);
	BOOL replaced = staged != NULL && destination != NULL &&
		MoveFileExW(staged, destination, MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH) != 0;
	DWORD code = replaced ? 0 : GetLastError();
	free(staged);
	free(destination);
	if (!replaced) {
		MADReportPDFDiscardStaging(stagingPath, identity, haveIdentity);
		if (error) {
			*error = MADReportPDFFileError(9,
				[NSString stringWithFormat: @"The PDF could not replace %@ (Windows error %lu).",
					destinationPath, (unsigned long)code]);
		}
		return NO;
	}
	return YES;
#else
	if (rename(stagingPath.fileSystemRepresentation, destinationPath.fileSystemRepresentation) == 0) {
		return YES;
	}
	int code = errno;
	MADReportPDFDiscardStaging(stagingPath, identity, haveIdentity);
	if (error) {
		*error = MADReportPDFFileError(9,
			[NSString stringWithFormat: @"The PDF could not replace %@: %s.",
				destinationPath, strerror(code)]);
	}
	return NO;
#endif
}

static BOOL MADReportPDFIsCompleteFile(NSString *path) {
	BOOL isDirectory = NO;
	if (!MADFileSystemPathExists(path, &isDirectory) || isDirectory) return NO;
	NSDictionary *attributes = MADFileSystemAttributesAtPath(path);
	long long size = [attributes[NSFileSize] longLongValue];
	if (size <= 0) return NO;
#if defined(_WIN32)
	wchar_t *wide = MADReportPDFCopyWidePath(path);
	if (wide == NULL) return NO;
	int fd = _wopen(wide, _O_RDONLY | _O_BINARY);
	free(wide);
#else
	int fd = open(path.fileSystemRepresentation, O_RDONLY);
#endif
	if (fd < 0) return NO;
	unsigned char head[5];
#if defined(_WIN32)
	int gotHead = _read(fd, head, 5);
	unsigned long long tailLength = (unsigned long long)MIN((long long)4096, size);
	__int64 seeked = _lseeki64(fd, (__int64)((unsigned long long)size - tailLength), SEEK_SET);
	unsigned char *tail = (unsigned char *)malloc((size_t)tailLength);
	int tailRead = (tail != NULL && seeked >= 0) ? _read(fd, tail, (unsigned int)tailLength) : -1;
#else
	ssize_t gotHead = read(fd, head, 5);
	unsigned long long tailLength = (unsigned long long)MIN((long long)4096, size);
	off_t seeked = lseek(fd, (off_t)((unsigned long long)size - tailLength), SEEK_SET);
	unsigned char *tail = (unsigned char *)malloc((size_t)tailLength);
	ssize_t tailRead = (tail != NULL && seeked >= 0) ? read(fd, tail, (size_t)tailLength) : -1;
#endif
	BOOL closed = MADReportPDFCloseFD(fd);
	if (!closed || gotHead != 5 || memcmp(head, "%PDF-", 5) != 0) {
		free(tail);
		return NO;
	}
	if (tail == NULL || tailRead < 0) { free(tail); return NO; }
	BOOL complete = NO;
	size_t tailBytes = (size_t)tailRead;
	for (size_t i = 0; i + 5 <= tailBytes; i++) {
		if (tail[i] == '%' && tail[i + 1] == '%' && tail[i + 2] == 'E' &&
			tail[i + 3] == 'O' && tail[i + 4] == 'F') { complete = YES; break; }
	}
	free(tail);
	return complete;
}

static BOOL MADReportPDFCloseFD(int fd) {
	if (fd < 0) return YES;
#if defined(_WIN32)
	return _close(fd) == 0;
#else
	return close(fd) == 0;
#endif
}

- (BOOL)writeDocument:(id <MADDocumentDataProtocol>)document
				toURL:(NSURL *)url
			  options:(MADReportExportOptions)options
				error:(NSError * _Nullable __autoreleasing *)error {
	return [self writeDocument: document toURL: url options: options pageBuilder: nil error: error];
}

- (BOOL)writeDocument:(id <MADDocumentDataProtocol>)document
				toURL:(NSURL *)url
			  options:(MADReportExportOptions)options
		  pageBuilder:(nullable MADReportPageBuilder *)providedBuilder
				error:(NSError * _Nullable __autoreleasing *)error {
	// The faces are shared process-wide (see the statics above), so exports run
	// one at a time; the drawing below does not reenter.  Keep the unlock outside
	// @finally: Windows Clang 20.1.8 + GNUstep-2.2 + ARC can skip @finally cleanup.
	NSRecursiveLock *lock = [MADReportExporterPDFCairo sharedLock];
	[lock lock];
	BOOL ok = NO;
	NSError *innerError = nil;
	@try {
		ok = [self writeDocumentUnlocked:document toURL:url options:options pageBuilder:providedBuilder error:&innerError];
	} @catch (NSException *exception) {
		[lock unlock];
		@throw;
	}
	[lock unlock];
	if (!ok && error != NULL) *error = innerError;
	return ok;
}

- (BOOL)writeDocumentUnlocked:(id <MADDocumentDataProtocol>)document
						toURL:(NSURL *)url
					  options:(MADReportExportOptions)options
				  pageBuilder:(nullable MADReportPageBuilder *)providedBuilder
						error:(NSError * _Nullable __autoreleasing *)error {

	id <MADDocumentRenderProtocol> renderDocument = (id <MADDocumentRenderProtocol>)document;

	// The reload the viewer runs after a refresh, then the page's letter-and-1pt-trim
	// geometry: the same preparation MADReportExporterPDF's Apple body runs.  The guard
	// restores an already-open Viewer document's own layout when this export returns.
	NSError *prepareError = nil;
	__attribute__((objc_precise_lifetime)) MADReportRenderGuard *restoreGuard =
		[MADReportPageBuilder newRenderGuardAfterPreparingDocument: renderDocument error: &prepareError];
	if (restoreGuard == nil) {
		if (error) *error = prepareError ?: [NSError errorWithDomain: @"MADReportExport" code: 5
															   userInfo: @{ NSLocalizedDescriptionKey:
			NSLocalizedString(@"The report could not be rendered.", @"Error when the report layout cache could not be initialized.") }];
		return NO;
	}
	MADReportFormatter *reportFormatter = renderDocument.reportFormatter;

	CGRect letterRect = [MADReportPageBuilder pageBoundsForDocument: renderDocument];
	CGRect trimBox = [MADReportPageBuilder pageTrimBoxForDocument: renderDocument];

	if (![self loadFontsWithError: error]) return NO;

	NSString *path = url.path;
	BOOL isDirectory = NO;
	if (MADFileSystemPathExists(path, &isDirectory) && isDirectory) {
		if (error) {
			*error = [MADReportExporterPDFCairo errorWithCode: 9 description:
					  [NSString stringWithFormat:
					   NSLocalizedString(@"The PDF cannot be written to %@: it is a directory.",
										 @"Error when the PDF output path names a directory; %@ is the path."),
					   path]];
		}
		return NO;
	}
	// Write into a private sibling staging file and replace the destination only
	// after a complete PDF has been produced.  A failure leaves any existing
	// destination byte-for-byte intact.
	if ([MADReportExportCancellation isCurrentCancelled]) {
		if (error) *error = [MADReportExportCancellation currentCancellationError];
		return NO;
	}
	NSString *stagingPath = nil;
	int fd = MADReportPDFOpenStaging(path, &stagingPath);
	if (fd < 0 || stagingPath.length == 0) {
		if (error) {
			*error = [MADReportExporterPDFCairo errorWithCode: 9 description:
					  [NSString stringWithFormat:
					   NSLocalizedString(@"The PDF could not be written to %@.", @"Error when the PDF output file cannot be created; %@ is the path."),
					   path]];
		}
		return NO;
	}

	MADFileSystemFileIdentity stagingIdentity;
	BOOL haveStagingIdentity = MADFileSystemCaptureFileIdentityForDescriptor(fd, &stagingIdentity);

	MADReportPDFFileTarget target;
	target.fd = fd;
	target.failed = NO;

	// PDF 1.4: a classic cross-reference table and plain objects.  Cairo defaults to
	// 1.7 (object and cross-reference streams), which is no simpler to draw and
	// harder to read back in a test.
	cairo_surface_t *surface = cairo_pdf_surface_create_for_stream(MADReportPDFWrite, &target,
																  letterRect.size.width,
																  letterRect.size.height);
	cairo_status_t surfaceStatus = cairo_surface_status(surface);
	if (surfaceStatus != CAIRO_STATUS_SUCCESS) {
		cairo_surface_destroy(surface);
		MADReportPDFCloseFD(fd);
		MADReportPDFDiscardStaging(stagingPath, stagingIdentity, haveStagingIdentity);
		if (error) {
			*error = [MADReportExporterPDFCairo errorWithCode: 10 description:
					  [NSString stringWithFormat:
					   NSLocalizedString(@"The PDF surface could not be created: %s.", @"Error when the Cairo PDF surface cannot start; %s is Cairo's status."),
					   cairo_status_to_string(surfaceStatus)]];
		}
		return NO;
	}

	cairo_pdf_surface_restrict_to_version(surface, CAIRO_PDF_VERSION_1_4);
	cairo_pdf_surface_set_metadata(surface, CAIRO_PDF_METADATA_CREATOR, MADReportPDFCreator.UTF8String);

	if (options & MADReportExportOptionsDeterministic) {
		// Cairo takes the creation date from the clock and writes no trailer /ID.
		// Pinning the two dates is therefore enough for two runs over an unchanged
		// report to be the same bytes, the guarantee the Apple body gives by
		// rewriting its trailer.
		cairo_pdf_surface_set_metadata(surface, CAIRO_PDF_METADATA_CREATE_DATE,
									   MADReportPDFPinnedDate.UTF8String);
		cairo_pdf_surface_set_metadata(surface, CAIRO_PDF_METADATA_MOD_DATE,
									   MADReportPDFPinnedDate.UTF8String);
	}

	cairo_t *cr = cairo_create(surface);
	MADReportPageBuilder *builder = providedBuilder;
	if (builder == nil) {
		builder = [[MADReportPageBuilder alloc] initWithDataSource: renderDocument];
		[builder setImageResourceBackend: MADImageResourceBackendCairo];
	}

	NSUInteger pages = reportFormatter.numberOfPages;
	NSError *pageError = nil;
	BOOL pageFailed = NO;
	for (NSUInteger pageIndex = 0; pageIndex < pages; pageIndex++) {
		if ([MADReportExportCancellation isCurrentCancelled]) {
			pageFailed = YES;
			pageError = [MADReportExportCancellation currentCancellationError];
			break;
		}
		@autoreleasepool {
			MADReportPageRepresentation *page = [builder buildPageAtIndex: pageIndex
															   inPageRect: trimBox
																	 draw: NULL
																	error: &pageError];
			if (page == nil) {
				pageFailed = YES;
				break;
			}
			NSError *drawError = nil;
			if (![self drawPage: page trim: trimBox pageIndex: pageIndex cr: cr error: &drawError]) {
				pageFailed = YES;
				pageError = drawError ?: [NSError errorWithDomain:MADReportRenderErrorDomain
															   code:MADReportRenderErrorPageBuildFailed
														   userInfo:@{ NSLocalizedDescriptionKey:
					NSLocalizedString(@"The report page could not be rendered.", @"Error when the PDF exporter cannot render a page.") }];
				break;
			}
			cairo_show_page(cr);
		}
	}

	if (pageFailed || pageError != nil) {
		cairo_destroy(cr);
		cairo_surface_finish(surface);
		cairo_surface_destroy(surface);
		MADReportPDFCloseFD(fd);
		MADReportPDFDiscardStaging(stagingPath, stagingIdentity, haveStagingIdentity);
		if (error) {
			*error = pageError ?: [NSError errorWithDomain:@"MADReportExport" code:9 userInfo:@{
				NSLocalizedDescriptionKey: NSLocalizedString(@"The report page could not be rendered.", @"Error when the PDF exporter cannot render a page.") }];
		}
		return NO;
	}

	cairo_status_t contextStatus = cairo_status(cr);
	cairo_destroy(cr);
	cairo_surface_finish(surface);
	cairo_status_t finishedStatus = cairo_surface_status(surface);
	cairo_surface_destroy(surface);
	BOOL closed = MADReportPDFCloseFD(fd);

	if (contextStatus != CAIRO_STATUS_SUCCESS || finishedStatus != CAIRO_STATUS_SUCCESS ||
		target.failed || !closed) {
		MADReportPDFDiscardStaging(stagingPath, stagingIdentity, haveStagingIdentity);
		if (error) {
			cairo_status_t status = contextStatus != CAIRO_STATUS_SUCCESS ? contextStatus
				: (finishedStatus != CAIRO_STATUS_SUCCESS ? finishedStatus : CAIRO_STATUS_WRITE_ERROR);
			*error = [MADReportExporterPDFCairo errorWithCode: 10 description:
					  [NSString stringWithFormat:
					   NSLocalizedString(@"The PDF could not be written: %s.", @"Error when Cairo fails while writing the PDF; %s is Cairo's status."),
					   cairo_status_to_string(status)]];
		}
		return NO;
	}

	if (!MADReportPDFIsCompleteFile(stagingPath)) {
		MADReportPDFDiscardStaging(stagingPath, stagingIdentity, haveStagingIdentity);
		if (error) {
			*error = [MADReportExporterPDFCairo errorWithCode: 5 description:
					  NSLocalizedString(@"No PDF was written.", @"Error when the PDF export produced no file.")];
		}
		return NO;
	}

	// The atomic replacement boundary: cancellation observed before the rename
	// discards this operation's staging file and leaves the destination untouched;
	// once the rename succeeds the export is committed.
	if ([MADReportExportCancellation isCurrentCancelled]) {
		MADReportPDFDiscardStaging(stagingPath, stagingIdentity, haveStagingIdentity);
		if (error) *error = [MADReportExportCancellation currentCancellationError];
		return NO;
	}

	return MADReportPDFReplaceFile(stagingPath, path, stagingIdentity, haveStagingIdentity, error);
}

@end
