//
//  MADImageResource.h
//  MAD
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Private operation-scoped owner for validated static image resources.  Not a
//  public header: it is not imported by MAD.h and is not in the framework's
//  Public Headers phase.
//
//  One MADImageResourceStore belongs to one page builder / render operation.
//  It validates PNG bytes with the platform decoder, deduplicates equal content
//  by digest (with byte equality on hash matches) and retains at most a bounded
//  LRU of decoded backend resources.  It is never a singleton, never attached
//  to a persisted element and never retained past the operation that owns it.
//  Concurrent operations own independent stores and decoded handles.
//

#ifndef MAD_MADImageResource_h
#define MAD_MADImageResource_h

#include <TargetConditionals.h>
#import <Foundation/NSObject.h>
#import <Foundation/NSData.h>
#import <Foundation/NSError.h>

#import "MADDocumentObjectDataReference.h"
#import "MADPrintPageElement.h"
#import "MADReportLineRepresentation.h"
#import "MADReportPageBuilder.h"
#if !defined(__APPLE__)
#import "MADReportExporterPDFCairo.h"
#endif

NS_ASSUME_NONNULL_BEGIN

@class NSMutableArray;

/// How the operation will consume a validated resource.  Validation uses the
/// same platform decoder in every mode; only the retained representation
/// differs.
typedef NS_ENUM(NSInteger, MADImageResourceBackend) {
	/// Headless Cairo PDF drawing: retain one immutable cairo_image_surface_t.
	MADImageResourceBackendCairo = 0,
	/// Apple native drawing: retain one decoded UIImage/NSImage (Core Graphics).
	MADImageResourceBackendApple = 1,
	/// HTML / json-report / html-flow: validate and retain immutable encoded
	/// bytes only; the decoded validation allocation is released immediately.
	MADImageResourceBackendValidationOnly = 2,
};

/// Stable private error domain for image validation/decoding.  The page
/// element wraps these into MADReportRenderErrorDomain with element, page,
/// operation and underlying reason.
extern NSString * const MADImageResourceErrorDomain;

/// Private error domain for field-backed PNG presentation refusals that are not
/// decoder errors (missing binding, read failure, wrong value type, absent value).
extern NSString * const MADFieldImageErrorDomain;
typedef NS_ENUM(NSInteger, MADFieldImageErrorCode) {
	MADFieldImageErrorMissingBinding = 1,
	MADFieldImageErrorReadFailed = 2,
	MADFieldImageErrorWrongType = 3,
	MADFieldImageErrorValueAbsent = 4,
	MADFieldImageErrorUnsupportedPresentation = 5,
};

typedef NS_ENUM(NSInteger, MADImageResourceErrorCode) {
	MADImageResourceErrorUnsupportedFormat = 1,
	MADImageResourceErrorMalformedData = 2,
	MADImageResourceErrorTruncatedData = 3,
	MADImageResourceErrorDecodeFailed = 4,
	MADImageResourceErrorUnsafeDimensions = 5,
	MADImageResourceErrorResourceUnavailable = 6,
	/// A structurally valid image exceeded the pre-decode admission ceilings
	/// (encoded bytes or planned pixel buffers) before any full decode ran.
	MADImageResourceErrorResourceLimitExceeded = 7,
	/// A field-backed image value was zero-length binary data.  Distinct from
	/// SQL NULL (which is a blank placeholder) and from malformed PNG bytes.
	MADImageResourceErrorEmptyData = 8,
};

/// Fixed per-entry metadata accounting (digest, dimensions, pixel format,
/// ownership fields and bookkeeping).  The real footprint is bounded by
/// entryLimit * metadataBytes; tests can read it on the resource.
extern const NSUInteger MADImageResourceMetadataBytes;

/// Fixed per-entry index-accounting charge covering the O(1) digest and
/// identity lookup structures (dictionary entries and the NSNumber pointer
/// key).  It is charged to retained bytes in addition to metadata accounting so
/// the bounded small-object allowance accounts for the index it keeps alive.
extern const NSUInteger MADImageResourceIndexBytes;

/// Pre-decode admission ceilings for field-backed PNG values (Stage 3E.2B
/// engineering defaults, not measured device capacity).  They apply only to
/// -resourceForFieldPNGData:error:; static embedded assets keep their existing
/// policy.  Encoded bytes count the compressed PNG; planned pixel buffers count
/// every simultaneous decoded buffer the platform backend is known to allocate
/// (one Cairo ARGB32 surface on headless platforms; the decoded ImageIO buffer
/// plus its complete-pixel validation copy on Apple).
extern const NSUInteger MADImageResourceFieldEncodedByteLimit;
extern const NSUInteger MADImageResourceFieldPixelBufferByteLimit;

/// Default byte-accounted small-object allowance: up to 128 entries may be
/// retained only while the accounted total (decoded + encoded + metadata +
/// index bytes) stays within the allowance; otherwise the base 32-entry limit
/// applies.  The two 8 MiB retained byte ceilings remain authoritative.
extern const NSUInteger MADImageResourceDefaultSmallObjectEntryLimit;
extern const NSUInteger MADImageResourceDefaultSmallObjectByteAllowance;

/// One immutable validated resource.  Equal content shares one instance inside
/// an operation; an instance may outlive its store entry only through the
/// drawing object/line that is using it (eviction affects efficiency, never
/// correctness).
@interface MADStaticImageResource : NSObject

/// Immutable validated original PNG bytes.
@property (readonly, nonatomic, copy) NSData *encodedData;
@property (readonly, nonatomic, copy) NSData *contentDigest;
@property (readonly, nonatomic) NSUInteger pixelWidth;
@property (readonly, nonatomic) NSUInteger pixelHeight;
/// Decoded stride * height (pixels and pixel format accounted separately).
@property (readonly, nonatomic) NSUInteger decodedBytes;
@property (readonly, nonatomic) NSUInteger stride;
@property (readonly, nonatomic, copy) NSString *pixelFormatDescription;
@property (readonly, nonatomic) NSUInteger encodedBytes;
@property (readonly, nonatomic) NSUInteger metadataBytes;
/// Fixed index-accounting charge retained for this entry while in the store.
@property (readonly, nonatomic) NSUInteger indexBytes;
/// Decoded bytes actually retained by this resource (0 for ValidationOnly).
@property (readonly, nonatomic) NSUInteger retainedDecodedBytes;
/// Decoded native image for MADImageResourceBackendApple (nil otherwise).
@property (readonly, nonatomic, nullable) MADReferenceImage *nativeImage;
/// Cairo image surface pointer for MADImageResourceBackendCairo (nil otherwise).
/// Typed as void * so this private header stays usable without cairo headers.
- (nullable void *)decodedCairoSurface;

@end

/// Operation-scoped image owner.  All methods are synchronous and must be
/// used from one operation/thread; separate exports own separate stores.
@interface MADImageResourceStore : NSObject

- (instancetype)initWithBackend:(MADImageResourceBackend)backend;
- (instancetype)initWithBackend:(MADImageResourceBackend)backend
			   decodedByteLimit:(NSUInteger)decodedByteLimit
			   encodedByteLimit:(NSUInteger)encodedByteLimit
					 entryLimit:(NSUInteger)entryLimit;
- (instancetype)initWithBackend:(MADImageResourceBackend)backend
			   decodedByteLimit:(NSUInteger)decodedByteLimit
			   encodedByteLimit:(NSUInteger)encodedByteLimit
					 entryLimit:(NSUInteger)entryLimit
		  smallObjectEntryLimit:(NSUInteger)smallObjectEntryLimit
		 smallObjectByteAllowance:(NSUInteger)smallObjectByteAllowance
		   fieldEncodedByteLimit:(NSUInteger)fieldEncodedByteLimit
	   fieldPixelBufferByteLimit:(NSUInteger)fieldPixelBufferByteLimit NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@property (readonly, nonatomic) MADImageResourceBackend backend;
@property (readonly, nonatomic) NSUInteger decodedByteLimit;
@property (readonly, nonatomic) NSUInteger encodedByteLimit;
/// Base entry limit (32 by default); always admitted under the byte ceilings.
@property (readonly, nonatomic) NSUInteger entryLimit;
/// Maximum entries admitted while the byte-accounted small-object allowance
/// holds (128 by default); equal to entryLimit when the allowance is disabled.
@property (readonly, nonatomic) NSUInteger smallObjectEntryLimit;
/// Total accounted bytes (decoded + encoded + metadata + index) permitted for
/// entries admitted beyond the base limit.
@property (readonly, nonatomic) NSUInteger smallObjectByteAllowance;
@property (readonly, nonatomic) NSUInteger fieldEncodedByteLimit;
@property (readonly, nonatomic) NSUInteger fieldPixelBufferByteLimit;
@property (readonly, nonatomic) NSUInteger retainedIndexBytes;

/// Operation-scoped counters for tests and the explicit private benchmark
/// build.  Normal/production builds never write MAD_IMAGE_RESOURCE_STATS;
/// the diagnostics file channel exists only when the benchmark-only
/// MAD_IMAGE_RESOURCE_BENCHMARK_DIAGNOSTICS compile definition is set.
@property (readonly, nonatomic) NSUInteger hitCount;
@property (readonly, nonatomic) NSUInteger missCount;
@property (readonly, nonatomic) NSUInteger evictionCount;
@property (readonly, nonatomic) NSUInteger decodeCount;
@property (readonly, nonatomic) NSUInteger decodeFailureCount;
@property (readonly, nonatomic) NSUInteger bypassCount;
@property (readonly, nonatomic) NSUInteger entryCount;
@property (readonly, nonatomic) NSUInteger retainedDecodedBytes;
@property (readonly, nonatomic) NSUInteger retainedEncodedBytes;
@property (readonly, nonatomic) NSUInteger retainedMetadataBytes;
@property (readonly, nonatomic) NSUInteger retainedBytes;
@property (readonly, nonatomic) NSUInteger retainedDecodedHighWaterBytes;
@property (readonly, nonatomic) NSUInteger retainedEncodedHighWaterBytes;
@property (readonly, nonatomic) NSUInteger decodedAllocationHighWaterBytes;
@property (readonly, nonatomic) NSUInteger plannedPixelBufferHighWaterBytes;
@property (readonly, nonatomic) NSUInteger retainedHighWaterBytes;

/// Nil data or zero-length data is an intentional blank placeholder: returns
/// nil with no error.  Present bytes are structurally checked and decoded with
/// the platform decoder; invalid/truncated/unsupported content returns nil
/// with a MADImageResourceErrorDomain error.  A valid resource too large for
/// the retention limits is returned uncached (bypassCount++) and stays alive
/// through its strong references until the caller releases it.
- (nullable MADStaticImageResource *)resourceForPNGData:(nullable NSData *)data
												  error:(NSError * _Nullable __autoreleasing *)error;

/// Field-backed PNG admission: nil data is an absent value (returns nil, no
/// error); zero-length data is refused with MADImageResourceErrorEmptyData;
/// present bytes are rejected before any full decode when the encoded length
/// exceeds fieldEncodedByteLimit or the checked planned pixel buffers exceed
/// fieldPixelBufferByteLimit.  Validation, deduplication and bounded retention
/// use the same store and ceilings as the static path.
- (nullable MADStaticImageResource *)resourceForFieldPNGData:(nullable NSData *)data
													   error:(NSError * _Nullable __autoreleasing *)error;

/// Drops every cached resource immediately (operation teardown/reset).
- (void)removeAllResources;

@end

/// Builder construction passes the operation's owner to each element reference.
@interface MADDocumentObjectDataReference (MADImageResource)
- (nullable MADImageResourceStore *)imageResourceStore;
- (void)setImageResourceStore:(nullable MADImageResourceStore *)imageResourceStore;
@end

/// Page-builder configuration and test/export access to the operation owner.
@interface MADReportPageBuilder (MADImageResource)
- (MADImageResourceStore *)imageResourceStore;
- (void)setImageResourceBackend:(MADImageResourceBackend)backend;
- (void)setImageResourceDecodedByteLimit:(NSUInteger)decodedByteLimit
						encodedByteLimit:(NSUInteger)encodedByteLimit
							  entryLimit:(NSUInteger)entryLimit;
- (void)setImageResourceSmallObjectEntryLimit:(NSUInteger)smallObjectEntryLimit
					  smallObjectByteAllowance:(NSUInteger)smallObjectByteAllowance;
@end

/// Static image elements expose their validated resource to the line seam and
/// keep renderedImageData as the validated original PNG bytes.
@interface MADPrintPageElementImage (MADImageResource)
- (nullable MADStaticImageResource *)staticImageResource;
/// The stored element identifier, for structured render errors.
- (nullable NSNumber *)imageElementIdentifier;
@end

/// Line representations expose the static resource (if any) so the Cairo PDF
/// writer can draw one shared surface; barcodes keep their own PNG path.
@interface MADReportLineRepresentation (MADImageResource)
- (nullable MADStaticImageResource *)staticImageResource;
- (nullable NSNumber *)staticImageElementIdentifier;
@end

#if !defined(__APPLE__)
/// Internal test seam: runs the normal PDF publication path with an explicitly
/// supplied page builder (for example a builder configured with another store
/// backend).  Production callers use writeDocument:toURL:options:error:, which
/// always constructs the Cairo operation builder.
@interface MADReportExporterPDFCairo (MADImageResourceTestSeam)
+ (BOOL)writeDocument:(id <MADDocumentDataProtocol>)document
				  toURL:(NSURL *)url
				options:(MADReportExportOptions)options
			pageBuilder:(nullable MADReportPageBuilder *)pageBuilder
				  error:(NSError * _Nullable __autoreleasing *)error;
@end
#endif

NS_ASSUME_NONNULL_END

#endif
