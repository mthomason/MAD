//
//  MADReportFormatter.m
//  MAD
//
//  Created by Michael Thomason on 3/20/14.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADReportFormatter.h"
#import "MADVerifiedResultDelivery.h"
#import "MADVerifiedRenderingInternal.h"
#import "MADReportExporting.h"
#import "MADReportFormatterDataSourceProtocol.h"
#import "MADSectionRepresentation.h"
#import "MADReportFormatterState.h"
#import "MADModel.h"
#import "MADModelDocument.h"
#import "MADModelDatabase.h"
#import "MADQueryFull.h"
#import "RptqDocument+Extras.h"
#import "RptqDatabase+Extras.h"
#import "RptqDocumentSection.h"
#import "RptqDocumentSection+Extras.h"
#import "RptqDocumentElement.h"
#import "RptqDocumentElement+Extras.h"
#import "RptqQuery+Extras.h"
#import "RptqQueryTable+Extras.h"
#import "RptqQueryGroup+Extras.h"
#import "MADNotificationDidFormatPage.h"
#import "MADPageOptions.h"
#import "MADSectionRepresentation.h"
#import "MADSectionsLayout.h"
#import "MADSectionLayout.h"
#import "MADSectionGroupLayout.h"
#import <MADFoundation/madlog.h>
#import <MADFoundation/MADTemporaryWorkspace.h>

#import <MADAPI/MADAliases.h>
#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseField.h>
#import <MADAPI/MADDatabaseDriverRegistry.h>
#import "RptqDatabase.h"

#import <MADFoundation/NSData+Comparison.h>
#import <MADFoundation/NSString+Comparison.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADAggregateDiagnostics.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADCacheProtocol.h>
#import <MADFoundation/MADPrivateStorage.h>
#import <MADFoundation/MADSHA256.h>
#import <MADCocoaExtensions/CGGeometry+Extras.h>

#import "MADStoreSchema.h"
#import "MADStoreObject.h"
#import "RptqObject.h"

#import <MADSqlite3/MADArrayCaching.h>
#import <MADSqlite3/MADDataTableFast.h>

#import <dispatch/dispatch.h>

#include <errno.h>
#include <stdint.h>
#include <stdlib.h>

// The page's margins, and nothing else from UIKit: this file is in the Linux build
// too now, where the four-edge struct comes from the compat shim (GNUstepCompat/Common).
#include <TargetConditionals.h>
#if !(defined(__APPLE__) && TARGET_OS_OSX)
#import <UIKit/UIGeometry.h>
#endif

static inline UIEdgeInsets MADEdgeInsetsQuarterInch(void);
static inline UIEdgeInsets MADEdgeInsetsEmpty(void);
static inline UIEdgeInsets MADEdgeInsetsPrinting(CGRect, CGSize);
static inline CGFloat PrintableHeightForPage(MADPageOptions *);
static inline CGFloat HeightWithNextItem(CGFloat, CGFloat, CGFloat);

static inline UIEdgeInsets MADEdgeInsetsQuarterInch(void) { CGFloat f = fCGPointsForInches(1.0/4.0); return UIEdgeInsetsMake(f, f, f, f); }
static inline UIEdgeInsets MADEdgeInsetsEmpty(void) { return UIEdgeInsetsMake(CGSizeZero.height, CGSizeZero.height, CGSizeZero.height, CGSizeZero.height); }
static inline UIEdgeInsets MADEdgeInsetsPrinting(CGRect printableRect, CGSize layoutSize) { return UIEdgeInsetsMake(printableRect.origin.y, printableRect.origin.x, layoutSize.height - printableRect.size.height - printableRect.origin.y, layoutSize.width - printableRect.size.width - printableRect.origin.x); }
static inline CGFloat PrintableHeightForPage(MADPageOptions *page) { return page.layoutSize.height - page.margins.top - page.margins.bottom; }
static inline CGFloat HeightWithNextItem(CGFloat heightUsedCurrentPage, CGFloat nextItemHeight, CGFloat pageFooterHeight) { return heightUsedCurrentPage + nextItemHeight + pageFooterHeight; }

//  A level's comparison function: NULL never reaches one (the callers handle it
//  first, since NULL is first-class and type-independent), and the data type is
//  carried only for the fallback's log and assertion.
typedef NSComparisonResult (*MADGroupLevelComparator)(id value, id value2, MADDataType dataType);

/// The page-layout and page-index .madac files are transient scratch derived
/// for one formatter/render pass; they are not a published result.  Formatters
/// with an explicit operation override (madpreview / madpreview-qN / madprinter)
/// write those scratch files into a private temporary directory so concurrent
/// exports of the same document/generation cannot race on the shared cache
/// directory.  Result-row caches (.maddb) and publication metadata stay in the
/// document's shared cache directory and are consumed read-only.
@interface MADReportFormatterScratchCache : NSObject <MADCacheProtocol>
@property (nonatomic, strong) NSURL *directory;
@property (nonatomic, strong, nullable) MADTemporaryWorkspace *workspace;
@end
@implementation MADReportFormatterScratchCache
- (NSURL *)cachedFilesDirectory { return self.directory; }
@end

static NSMutableArray<NSString *> *MADReportFormatterScratchPaths = nil;
static void MADReportFormatterCleanupScratchPaths(void) {
	NSArray<NSString *> *paths = nil;
	NSMutableArray<NSString *> *registry = MADReportFormatterScratchPaths;
	if (registry == nil) return;
	@synchronized (registry) {
		paths = [registry copy];
		[registry removeAllObjects];
	}
	for (NSString *path in paths) {
		[[NSFileManager defaultManager] removeItemAtPath: path error: NULL];
	}
}
static NSMutableArray<NSString *> *MADReportFormatterScratchRegistry(void) {
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		MADReportFormatterScratchPaths = [NSMutableArray array];
		atexit(MADReportFormatterCleanupScratchPaths);
	});
	return MADReportFormatterScratchPaths;
}
static void MADReportFormatterRegisterScratchPath(NSString *path) {
	NSMutableArray<NSString *> *registry = MADReportFormatterScratchRegistry();
	@synchronized (registry) {
		if (path.length > 0) [registry addObject: path];
	}
}
static void MADReportFormatterUnregisterScratchPath(NSString *path) {
	NSMutableArray<NSString *> *registry = MADReportFormatterScratchRegistry();
	@synchronized (registry) {
		if (path.length > 0) [registry removeObject: path];
	}
}

typedef NS_ENUM(NSInteger, MADReportFormatterVerifiedPassState) {
	/// No format/load pass recorded yet (fresh formatter or discarded caches):
	/// requests validate the current binding directly, as before.
	MADReportFormatterVerifiedPassStateNone = 0,
	/// The cached pages were produced from ordinary unbound rows.
	MADReportFormatterVerifiedPassStateOrdinary,
	/// The cached pages were produced under verifiedPassBinding.
	MADReportFormatterVerifiedPassStateVerified,
	/// The pass saw an inconsistent verified document/result binding; requests
	/// are refused until a later authorized pass.
	MADReportFormatterVerifiedPassStateInvalid,
};

@interface MADReportFormatter ()

@property (nonatomic, readwrite, assign)    NSUInteger derivedLayoutRevision;
@property (nonatomic, readwrite, assign)    BOOL derivedLayoutRecoveryAttempted;
@property (nonatomic, readwrite, copy, nullable) NSString *layoutIdentityDigest;
@property (nonatomic, readwrite, copy, nullable) NSString *layoutIndexBaseIdentifier;
@property (nonatomic, readwrite, copy, nullable) NSString *layoutBaseIdentifier;
@property (nonatomic, readwrite, assign) BOOL layoutCachesUseScratch;
@property (nonatomic, readwrite, assign)    NSUInteger validatedPageIndex;
@property (nonatomic, readwrite, strong, nullable) NSArray <MADSectionRepresentation *> *validatedPageSections;
@property (nonatomic, readwrite, strong, nullable) NSArray <NSNumber *> *validatedPageRowIDs;
// Authority of the format pass that produced the cached pages (R1.0D5
// corrective): each format/load pass records whether it ran under a verified
// render binding (and which one) or ordinary unbound rows.  Page and cached
// row-ID requests revalidate that recorded pass binding, so a stale page or
// row-ID request after unbind, handle close, rebinding or a same-role
// generation swap is refused instead of pairing one operation's layout with
// restored ordinary rows or another operation's rows.  A later format pass
// records its own authority; nothing is inherited implicitly.
@property (nonatomic, readwrite, assign)    MADReportFormatterVerifiedPassState verifiedPassState;
@property (nonatomic, readwrite, weak, nullable) MADVerifiedRenderBinding *verifiedPassBinding;
@property (nonatomic, readwrite, copy, nullable) NSString *verifiedPassGeneration;
@property (nonatomic, readwrite, assign)    NSUInteger layoutDependencyDigestCachedRevision;
@property (nonatomic, readwrite, strong, nullable) NSData *layoutDependencyDigestGraph;
@property (nonatomic, readwrite, weak, nullable) RptqStoreContext *layoutDependencyDigestContext;

@property (nonatomic, readwrite, weak)      id <MADDocumentRenderProtocol> layout;
@property (nonatomic, strong, nullable) MADReportFormatterScratchCache *scratchCache;
@property (nonatomic, strong, nullable) NSURL *scratchCacheDirectory;
@property (nonatomic, readwrite, strong, nullable) NSError *renderError;
@property (nonatomic, readwrite, strong)    MADSectionsLayout *sections;
@property (nonatomic, readwrite, strong)    MADPageOptions *page;
@property (nonatomic, readwrite, strong)    MADReportFormatterState *machineState;

@property (nonatomic, readwrite, assign)    MADReportFormatterOptions options;

	//  These are the rowids by page.  These point to data in the cache.
	//      Once these arrays are populated, they are used by the print page render to
	//      draw the report.
	//
@property (nonatomic, readwrite, strong)    MADArrayCaching <NSArray <NSNumber *> *> *reportIndexes;
@property (nonatomic, readwrite, strong)    MADArrayCaching <NSArray <MADSectionRepresentation *> *> *reportLayout;

@property (nonatomic, readwrite, strong)    NSMutableArray <__kindof MADSectionRepresentation *> *pageLayoutTemporary;
@property (nonatomic, readwrite, strong)    NSMutableArray <NSNumber *> *pageIndexesTemporary;

//  The previous row's positional group-key values, as returned by
//  -newObjectArrayKeyValuesForResultRow:; nil before the first row.  The elements
//  are raw cache values (NSNull, NSNumber, NSString or NSData); see
//  +compareValue:withValue:forDataType: for how they are compared.
@property (nonatomic, readwrite, strong)    NSArray *lastComparsonValues;

//  The comparison type for each group level, resolved once per format from the
//  row cache's column (the schema field's type as fallback).  See -groupDataTypes.
@property (nonatomic, readwrite, strong)    NSArray <NSNumber *> *groupDataTypes;

// One identifier-quoting database per resolved driver type; a composed document
// may render a child sourced from a different dialect than the root.
@property (nonatomic, strong) NSMutableDictionary <NSNumber *, MADDatabase *> *dialectDatabases;

@end

static NSUInteger MADLayoutDecodedByteBudgetForFormatter(NSUInteger configuredBudget) {
#if defined(MAD_TEST_HOOKS)
	const char *raw = getenv("MAD_TEST_LAYOUT_DECODED_BUDGET");
	if (raw != NULL && raw[0] != '\0') {
		char *end = NULL;
		long long parsed = strtoll(raw, &end, 10);
		if (end != raw && *end == '\0' && parsed >= 0) return (NSUInteger)parsed;
	}
#endif
	return configuredBudget;
}

#pragma mark - Layout dependency identity

static void MADLayoutDigestAppendU64(NSMutableData *data, uint64_t value) {
	uint8_t bytes[8];
	for (unsigned i = 0; i < 8; i++) bytes[i] = (uint8_t)((value >> (56u - 8u * i)) & 0xffu);
	[data appendBytes:bytes length:sizeof(bytes)];
}

static void MADLayoutDigestAppendI64(NSMutableData *data, int64_t value) {
	MADLayoutDigestAppendU64(data, (uint64_t)value);
}

static void MADLayoutDigestAppendString(NSMutableData *data, uint8_t tag, NSString * _Nullable string) {
	uint8_t header[2] = { tag, string != nil ? 1 : 0 };
	[data appendBytes:header length:2];
	if (string == nil) return;
	NSData *utf8 = [string dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
	MADLayoutDigestAppendU64(data, (uint64_t)utf8.length);
	if (utf8.length > 0) [data appendData:utf8];
}

static void MADLayoutDigestAppendData(NSMutableData *data, uint8_t tag, NSData * _Nullable bytes) {
	uint8_t header[2] = { tag, bytes != nil ? 1 : 0 };
	[data appendBytes:header length:2];
	if (bytes == nil) return;
	MADLayoutDigestAppendU64(data, (uint64_t)bytes.length);
	if (bytes != nil && bytes.length > 0) [data appendData:(NSData *)bytes];
}

static void MADLayoutDigestAppendDouble(NSMutableData *data, double value) {
	uint64_t bits = 0;
	memcpy(&bits, &value, sizeof(bits));
	MADLayoutDigestAppendU64(data, bits);
}

static void MADLayoutDigestAppendGenericValue(NSMutableData *data, id _Nullable value);

static void MADLayoutDigestAppendGenericDictionary(NSMutableData *data, NSDictionary *dictionary) {
	NSArray *keys = [dictionary.allKeys sortedArrayUsingComparator:^NSComparisonResult(id left, id right) {
		return [[left description] compare:[right description]];
	}];
	MADLayoutDigestAppendU64(data, (uint64_t)keys.count);
	for (id key in keys) {
		MADLayoutDigestAppendGenericValue(data, key);
		MADLayoutDigestAppendGenericValue(data, dictionary[key]);
	}
}

static void MADLayoutDigestAppendGenericValue(NSMutableData *data, id _Nullable value) {
	uint8_t tag = 0;
	if (value == nil || value == (id)[NSNull null]) {
		[data appendBytes:&tag length:1];
		return;
	}
	if ([value isKindOfClass:[NSString class]]) {
		MADLayoutDigestAppendString(data, 1, (NSString *)value);
		return;
	}
	if ([value isKindOfClass:[NSNumber class]]) {
		NSNumber *number = (NSNumber *)value;
		const char *type = number.objCType;
		uint8_t header[2] = { 2, (uint8_t)(type != NULL && type[0] != '\0' ? type[0] : '?') };
		[data appendBytes:header length:2];
		char first = (char)header[1];
		if (first == 'f' || first == 'd') {
			MADLayoutDigestAppendDouble(data, number.doubleValue);
		} else if (first == 'C' || first == 'S' || first == 'I' || first == 'L' || first == 'Q') {
			MADLayoutDigestAppendU64(data, number.unsignedLongLongValue);
		} else {
			MADLayoutDigestAppendI64(data, number.longLongValue);
		}
		return;
	}
	if ([value isKindOfClass:[NSData class]]) {
		MADLayoutDigestAppendData(data, 3, (NSData *)value);
		return;
	}
	if ([value isKindOfClass:[NSDate class]]) {
		tag = 4;
		[data appendBytes:&tag length:1];
		MADLayoutDigestAppendDouble(data, [(NSDate *)value timeIntervalSinceReferenceDate]);
		return;
	}
	if ([value isKindOfClass:[NSLocale class]]) {
		MADLayoutDigestAppendString(data, 5, [(NSLocale *)value localeIdentifier]);
		return;
	}
	if ([value isKindOfClass:[NSArray class]]) {
		NSArray *array = (NSArray *)value;
		tag = 6;
		[data appendBytes:&tag length:1];
		MADLayoutDigestAppendU64(data, (uint64_t)array.count);
		for (id item in array) MADLayoutDigestAppendGenericValue(data, item);
		return;
	}
	if ([value isKindOfClass:[NSDictionary class]]) {
		tag = 7;
		[data appendBytes:&tag length:1];
		MADLayoutDigestAppendGenericDictionary(data, (NSDictionary *)value);
		return;
	}
	tag = 8;
	[data appendBytes:&tag length:1];
	Class valueClass = [value class] ?: [NSObject class];
	MADLayoutDigestAppendString(data, 9, NSStringFromClass(valueClass));
	MADLayoutDigestAppendString(data, 10, [value description]);
}

static void MADLayoutDigestAppendAttributeValue(NSMutableData *data, MADStoreValueType type, id _Nullable value) {
	uint8_t absent = 0;
	if (value == nil) {
		[data appendBytes:&absent length:1];
		return;
	}
	uint8_t present = 1;
	[data appendBytes:&present length:1];
	switch (type) {
		case MADStoreValueTypeInteger:
			if ([value isKindOfClass:[NSNumber class]]) {
				uint8_t tag = 1;
				[data appendBytes:&tag length:1];
				MADLayoutDigestAppendI64(data, (int64_t)[(NSNumber *)value longLongValue]);
			} else {
				MADLayoutDigestAppendGenericValue(data, value);
			}
			break;
		case MADStoreValueTypeReal:
			if ([value isKindOfClass:[NSNumber class]]) {
				uint8_t tag = 2;
				[data appendBytes:&tag length:1];
				MADLayoutDigestAppendDouble(data, [(NSNumber *)value doubleValue]);
			} else {
				MADLayoutDigestAppendGenericValue(data, value);
			}
			break;
		case MADStoreValueTypeText:
			if ([value isKindOfClass:[NSString class]]) {
				uint8_t tag = 3;
				[data appendBytes:&tag length:1];
				NSData *utf8 = [(NSString *)value dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
				MADLayoutDigestAppendU64(data, (uint64_t)utf8.length);
				if (utf8.length > 0) [data appendData:utf8];
			} else if ([value isKindOfClass:[NSLocale class]]) {
				uint8_t tag = 4;
				[data appendBytes:&tag length:1];
				NSData *utf8 = [[(NSLocale *)value localeIdentifier] dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
				MADLayoutDigestAppendU64(data, (uint64_t)utf8.length);
				if (utf8.length > 0) [data appendData:utf8];
			} else {
				MADLayoutDigestAppendGenericValue(data, value);
			}
			break;
		case MADStoreValueTypeBlob:
			if ([value isKindOfClass:[NSData class]]) {
				uint8_t tag = 5;
				[data appendBytes:&tag length:1];
				NSData *bytes = (NSData *)value;
				MADLayoutDigestAppendU64(data, (uint64_t)bytes.length);
				if (bytes.length > 0) [data appendData:bytes];
			} else {
				MADLayoutDigestAppendGenericValue(data, value);
			}
			break;
	}
}

static void MADLayoutDigestAppendStoreObject(NSMutableData *data, MADStoreObject *object, MADStoreSchema *schema, NSString *ownerEntityName) {
	MADLayoutDigestAppendString(data, 0x20, object.entity);
	MADLayoutDigestAppendI64(data, object.identifier);
	MADStoreEntity *entity = [schema entityNamed:object.entity] ?: [schema entityNamed:ownerEntityName];
	NSMutableSet<NSString *> *attributeNames = [NSMutableSet set];
	for (MADStoreAttribute *attribute in entity.allAttributes) [attributeNames addObject:attribute.name];
	[attributeNames addObjectsFromArray:object.values.allKeys];
	NSArray<NSString *> *sortedAttributes = [attributeNames.allObjects sortedArrayUsingSelector:@selector(compare:)];
	MADLayoutDigestAppendU64(data, (uint64_t)sortedAttributes.count);
	for (NSString *name in sortedAttributes) {
		MADLayoutDigestAppendString(data, 0x21, name);
		MADStoreAttribute *attribute = [entity anyAttributeNamed:name];
		id value = [object attributeValue:name];
		if (attribute != nil) {
			MADLayoutDigestAppendAttributeValue(data, attribute.type, value);
		} else {
			MADLayoutDigestAppendGenericValue(data, value);
		}
	}
	NSMutableSet<NSString *> *relationshipNames = [NSMutableSet set];
	for (MADStoreRelationship *relationship in entity.allRelationships) [relationshipNames addObject:relationship.name];
	NSArray<NSString *> *sortedRelationships = [relationshipNames.allObjects sortedArrayUsingSelector:@selector(compare:)];
	MADLayoutDigestAppendU64(data, (uint64_t)sortedRelationships.count);
	for (NSString *name in sortedRelationships) {
		MADLayoutDigestAppendString(data, 0x22, name);
		MADStoreRelationship *relationship = [entity anyRelationshipNamed:name];
		if (relationship.isToMany) {
			NSArray<NSNumber *> *identifiers = [object existingCollectionForName:name] ?: @[];
			if (!relationship.isOrdered && identifiers.count > 1) {
				identifiers = [identifiers sortedArrayUsingComparator:^NSComparisonResult(NSNumber *left, NSNumber *right) {
					long long l = left.longLongValue, r = right.longLongValue;
					return l < r ? NSOrderedAscending : (l > r ? NSOrderedDescending : NSOrderedSame);
				}];
			}
			MADLayoutDigestAppendU64(data, (uint64_t)identifiers.count);
			for (NSNumber *identifier in identifiers) MADLayoutDigestAppendI64(data, identifier.longLongValue);
		} else {
			NSNumber *reference = [object referenceForName:name];
			uint8_t present = reference != nil ? 1 : 0;
			[data appendBytes:&present length:1];
			if (reference != nil) MADLayoutDigestAppendI64(data, reference.longLongValue);
		}
	}
}

static NSData *MADLayoutCanonicalDefinitionDigest(RptqStoreContext *context) {
	if (context == nil) return [MADSHA256 digestOfString:@"MAD-LAYOUT-DEFINITION-NO-STORE-V1"];
	static NSArray<NSString *> *entityNames = nil;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		entityNames = @[
			@"RptqDatabase", @"RptqDatabaseSchemaField", @"RptqDatabaseSchemaTable",
			@"RptqDocument", @"RptqDocumentSection", @"RptqDocumentSectionRows",
			@"RptqDocumentElement", @"RptqAlignment", @"RptqBorder",
			@"RptqDirectionalAsymmetry", @"RptqDirectionalProperty", @"RptqNumericFormat",
			@"RptqPoint", @"RptqRect", @"RptqSize", @"RptqTextStyle",
			@"RptqQuery", @"RptqQueryField", @"RptqQueryGroup", @"RptqQueryLinks",
			@"RptqQueryPredicate", @"RptqQuerySort", @"RptqQueryTable",
		];
	});
	MADStoreSchema *schema = [MADStoreSchema sharedSchema];
	NSMutableArray<MADStoreObject *> *objects = [NSMutableArray array];
	for (NSString *entityName in entityNames) {
		for (RptqObject *object in [context objectsForEntity:entityName]) {
			MADStoreObject *backing = object.backingObject;
			if (backing != nil) [objects addObject:backing];
		}
	}
	[objects sortUsingComparator:^NSComparisonResult(MADStoreObject *left, MADStoreObject *right) {
		NSComparisonResult entityOrder = [left.entity compare:right.entity];
		if (entityOrder != NSOrderedSame) return entityOrder;
		if (left.identifier < right.identifier) return NSOrderedAscending;
		if (left.identifier > right.identifier) return NSOrderedDescending;
		return NSOrderedSame;
	}];
	NSMutableData *data = [NSMutableData data];
	MADLayoutDigestAppendString(data, 0x30, @"MAD-LAYOUT-DEFINITION-V1");
	MADLayoutDigestAppendU64(data, (uint64_t)objects.count);
	for (MADStoreObject *object in objects) {
		MADLayoutDigestAppendStoreObject(data, object, schema, object.entity);
	}
	return [MADSHA256 digestOfData:data];
}


static NSString *MADLayoutRenderQueryIdentifierToken(id<MADDocumentRenderProtocol> layout) {
	int64_t queryIdentifier = [layout respondsToSelector:@selector(renderQueryIdentifier)]
		? layout.renderQueryIdentifier : 0;
	return queryIdentifier == 0 ? @"0" : [NSString stringWithFormat:@"%lld", (long long)queryIdentifier];
}

static NSError *MADLayoutVerifiedRefusalError(NSString *reason, NSString * _Nullable generation) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = NSLocalizedString(@"The verified report result could not be rendered.",
		@"Error when a verified render operation is no longer bound to its authorized publication.");
	if (reason.length > 0) info[MADVerifiedResultReasonErrorKey] = reason;
	if (generation.length > 0) info[MADVerifiedResultEntryGenerationErrorKey] = generation;
	return [NSError errorWithDomain:MADVerifiedResultErrorDomain
							   code:MADVerifiedResultErrorInvalidated
						   userInfo:info];
}

static BOOL MADLayoutErrorContainsVerifiedFailure(NSError * _Nullable error) {
	NSError *current = error;
	for (NSUInteger depth = 0; current != nil && depth < 8; depth++) {
		if ([current.domain isEqualToString:MADVerifiedResultErrorDomain] ||
			[current.domain isEqualToString:MADReceiptV3ErrorDomain]) return YES;
		if (current.userInfo[MADVerifiedResultFailureCategoryErrorKey] != nil ||
			current.userInfo[MADReceiptV3FailureCategoryErrorKey] != nil) return YES;
		id underlying = current.userInfo[NSUnderlyingErrorKey];
		if (![underlying isKindOfClass:[NSError class]]) break;
		current = (NSError *)underlying;
	}
	return NO;
}

static BOOL MADLayoutErrorIsCancellation(NSError * _Nullable error) {
	NSError *current = error;
	for (NSUInteger depth = 0; current != nil && depth < 6; depth++) {
		if ([current.domain isEqualToString:@"MADReportExport"] &&
			current.code == MADReportExportErrorCancelled) return YES;
		if ([current.domain isEqualToString:MADVerifiedResultErrorDomain] &&
			current.code == MADVerifiedResultErrorCancelled) return YES;
		id underlying = current.userInfo[NSUnderlyingErrorKey];
		if (![underlying isKindOfClass:[NSError class]]) break;
		current = (NSError *)underlying;
	}
	return NO;
}

#if defined(MAD_TEST_HOOKS)
// Test-build-only layout trace/diagnostics (never compiled in shipping builds).
static void MADLayoutTestTrace(NSString *event, NSString *digest) {
	const char *path = getenv("MAD_TEST_LAYOUT_TRACE_FILE");
	if (path == NULL || path[0] == '\0') return;
	FILE *file = fopen(path, "a");
	if (file == NULL) return;
	fprintf(file, "%s %s\n", event.UTF8String ?: "", digest.UTF8String ?: "");
	fclose(file);
}

static NSInteger MADLayoutTestCancelAfterRows(void) {
	static NSInteger value = -2;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		const char *raw = getenv("MAD_TEST_LAYOUT_CANCEL_AFTER");
		value = -1;
		if (raw != NULL && raw[0] != '\0') {
			char *end = NULL;
			long long parsed = strtoll(raw, &end, 10);
			if (end != raw && *end == '\0' && parsed >= 0) value = (NSInteger)parsed;
		}
	});
	return value;
}
#endif

@implementation MADReportFormatter {
	NSUInteger _numberOfGroups;
	NSString *_filename;
	//  One comparator per group level, resolved once per format from the
	//  types -groupDataTypes resolves (the cache whose invalidation the
	//  table rides on), and the per-row changed flags both walks consume.
	MADGroupLevelComparator *_groupComparators;
	NSUInteger _groupComparatorsCount;
	uint8_t *_changedLevels;
	NSUInteger _changedLevelsCount;
	NSUInteger _decodedLayoutByteBudget;
}

- (NSUInteger)decodedLayoutByteBudget {
	@synchronized (self) {
		return _decodedLayoutByteBudget;
	}
}

- (void)setDecodedLayoutByteBudget:(NSUInteger)decodedLayoutByteBudget {
	@synchronized (self) {
		_decodedLayoutByteBudget = decodedLayoutByteBudget;
		self.reportIndexes.decodedByteBudget = decodedLayoutByteBudget;
		self.reportLayout.decodedByteBudget = decodedLayoutByteBudget;
	}
}

- (void)discardScratchCaches {
	[self.reportIndexes finalizeDatabase];
	[self.reportLayout finalizeDatabase];
	self.reportIndexes = nil;
	self.reportLayout = nil;
	self.validatedPageIndex = NSUIntegerMax;
	self.validatedPageSections = nil;
	self.validatedPageRowIDs = nil;
	self.verifiedPassState = MADReportFormatterVerifiedPassStateNone;
	self.verifiedPassBinding = nil;
	self.verifiedPassGeneration = nil;
	self.layoutIdentityDigest = nil;
	self.layoutIndexBaseIdentifier = nil;
	self.layoutBaseIdentifier = nil;
	self.layoutCachesUseScratch = NO;
	if (_scratchCacheDirectory == nil) {
		self.scratchCache = nil;
		return;
	}
	NSString *path = _scratchCacheDirectory.path;
	MADTemporaryWorkspace *workspace = self.scratchCache.workspace;
	NSError *removeError = nil;
	BOOL exists = workspace.isOwnedAndPresent;
#if defined(MAD_TEST_HOOKS)
	static int testRemoveFailures = -1;
	if (testRemoveFailures < 0) {
		const char *injected = getenv("MAD_TEST_FAIL_SCRATCH_REMOVE");
		testRemoveFailures = injected != NULL ? (int)strtol(injected, NULL, 10) : 0;
		if (testRemoveFailures < 0) testRemoveFailures = 0;
	}
	if (exists && testRemoveFailures > 0) {
		testRemoveFailures--;
		removeError = [NSError errorWithDomain:NSPOSIXErrorDomain code:EBUSY
									  userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"The report could not be rendered.", @"Error when a deferred scratch removal is deferred.") }];
	} else
#endif
	if (!exists || (workspace != nil ? [workspace relinquishWithError:&removeError]
									  : [[NSFileManager defaultManager] removeItemAtPath:path error:&removeError])) {
		self.scratchCache = nil;
		MADReportFormatterUnregisterScratchPath(path);
		_scratchCacheDirectory = nil;
	} else {
		// Keep the path registered and the cache delegate usable for a later
		// attempt so a lingering open file cannot orphan scratch permanently.
		os_log_error(OS_LOG_DEFAULT, "Report formatter scratch cache cleanup deferred: %@",
					 removeError.localizedDescription);
	}
}

- (void)dealloc {
	free(_groupComparators);
	free(_changedLevels);
	[self discardScratchCaches];
}

- (instancetype)initWithDocument: (id <MADDocumentRenderProtocol>)layout
						 options: (MADReportFormatterOptions)options  {
	if (self = [super init]) {
		
		self.cachedDelegate = layout;
		self.dataDelegate = layout;
		self.datasource = layout;
		self.layout = layout;
		
		_filename = layout.filename.copy;
		
		MADPageOptions *page = [[MADPageOptions alloc] init];
		self.page = page;
		
		self.page.margins = (options & MADReportFormatterOptionsMargin) ?
		MADEdgeInsetsQuarterInch() :
		MADEdgeInsetsEmpty();
		
		MADReportFormatterState *machineState = [[MADReportFormatterState alloc] init];
		self.machineState = machineState;
		
		NSMutableArray <__kindof MADSectionRepresentation *> *temporaryLayoutForPage = [[NSMutableArray alloc] init];
		self.pageLayoutTemporary = temporaryLayoutForPage;
		
		NSMutableArray <NSNumber *> *temporaryDataForPage = [[NSMutableArray alloc] init];
		self.pageIndexesTemporary = temporaryDataForPage;
		self.options = options;
		self.didRefresh = NO;
		self.validatedPageIndex = NSUIntegerMax;
		_decodedLayoutByteBudget = MADArrayCachingDefaultDecodedByteBudget;
	}
	return self;
}

+ (instancetype)newReportFormatterWithLayout: (id <MADDocumentRenderProtocol>)layout
									 options: (MADReportFormatterOptions)options {
	MADReportFormatter *result = [[MADReportFormatter alloc] initWithDocument: layout
																	  options: options];
	return result;
}

#pragma mark -
#pragma mark Helpers

+ (id)dataForGroupData:(id)data andKeys:(NSArray *)keys NS_RETURNS_RETAINED {
	id resultData = nil;
	if ([data isKindOfClass:[NSArray class]]) {
		resultData = [[NSArray alloc] initWithArray:data];
	} else {
		if (keys.count > 0) {
			id subData = data[keys[0]];
			NSArray *subKeys = nil;
			if (keys.count > 1) {
				NSIndexSet *set = [NSIndexSet indexSetWithIndexesInRange:NSMakeRange(1, keys.count - 1)];
				subKeys = [keys objectsAtIndexes:set];
				resultData = [MADReportFormatter dataForGroupData:subData andKeys:subKeys];
			} else if (keys.count == 1) {
				resultData = subData;
			} else {
				resultData = subData;
			}
		} else {
			resultData = @[];
		}
	}
	return resultData;
}

- (NSEnumerator <__kindof MADSectionRepresentation *> *)layoutEnumerator:(NSUInteger)pageIndex {
	NSArray <MADSectionRepresentation *> *pageLayout = [self validatedLayoutForPage:pageIndex error:NULL];
	return pageLayout.objectEnumerator;
}

// The result this pass reads: the render data source's pin when it has one, else
// the document's live current result.  Every read that describes a page -- the
// cache key, the group types, the rows -- must use the same one, so a refresh that
// publishes mid-pass cannot pair one generation's cache key with another's rows.
- (MADDataResult *)renderResult {
	id <MADDocumentRenderProtocol> layout = self.layout;
	// An explicit pin -- an export's captured result, including an explicit nil
	// when the document had no published result -- outranks the live node map.
	// Without this check a concurrent refresh publishing new nodeResults could
	// replace the pinned generation between the export's capture and page layout.
	BOOL explicitlyPinned = [layout respondsToSelector: @selector(isRenderResultExplicitlyPinned)] &&
							layout.isRenderResultExplicitlyPinned;
	if (explicitlyPinned && [layout respondsToSelector: @selector(pinnedRenderResult)]) {
		return layout.pinnedRenderResult;
	}
	// A specific node's result (a leaf or intermediate composer), when the renderer
	// is scoped to one, before the document's own pin/current result.  A non-root
	// node without a retained result must not borrow the root's result: that would
	// render the wrong query's rows as if they were the selected node.
	int64_t queryIdentifier = [layout respondsToSelector: @selector(renderQueryIdentifier)] ? layout.renderQueryIdentifier : 0;
	if (queryIdentifier != 0) {
		RptqQuery *renderQuery = (RptqQuery *)[layout.storeContext objectForEntity: NSStringFromClass([RptqQuery class])
																		identifier: queryIdentifier];
		MADDataResult *nodeResult = layout.nodeResults[@(queryIdentifier)];
		if (renderQuery != nil && ![renderQuery isLayoutRootInDocument: layout.activeDocumentModel]) {
			return nodeResult;
		}
		if (nodeResult != nil) return nodeResult;
	}
	if ([layout respondsToSelector: @selector(pinnedRenderResult)]) {
		MADDataResult *pinned = layout.pinnedRenderResult;
		if (pinned != nil) return pinned;
	}
	return layout.currentResult;
}

- (nullable MADDatabase *)databaseForQuery:(nullable RptqQuery *)query {
	if (query == nil) return self.layout.database;
	RptqDatabase *rptqDatabase = query.inDatabase;
	if (rptqDatabase == nil) return self.layout.database;
	MADDatabaseType driverType = (MADDatabaseType)rptqDatabase.databaseDriverTypeEnum;
	if (driverType <= MADDatabaseTypeUnknown || driverType == MADDatabaseTypeNone) {
		return self.layout.database;
	}
	NSNumber *key = @(driverType);
	MADDatabase *database = self.dialectDatabases[key];
	if (database != nil) return database;
	Class <MADDatabaseDriver> driver = [MADDatabaseDriverRegistry driverClassForType: driverType];
	Class databaseClass = [driver databaseClass];
	if (databaseClass == Nil) return self.layout.database;
	database = [[databaseClass alloc] init];
	if (database == nil) return self.layout.database;
	if (self.dialectDatabases == nil) self.dialectDatabases = [NSMutableDictionary dictionary];
	self.dialectDatabases[key] = database;
	return database;
}

// The generation the page index and layout cache names are keyed by.  The index
// stores row IDs into the row table, so a new generation's row IDs must never be
// paired with an old generation's table: the key carries the published result's
// identifier, which changes every refresh (and is the stable row-file name for a
// result reloaded from cache).
- (NSString *)generationIdentifier {
	NSString *identifier = self.renderResult.identifier;
	return identifier.length > 0 ? identifier : @"none";
}

- (NSString *)newStringNameCurrentReportIndexes:(CGSize)size andHash:(unsigned long)hash {
	// An operation override uses a fresh per-operation scratch directory, so its
	// layout cache filename does not need the publication UUID.  Omitting it keeps
	// the versioned scratch path below Windows MAX_PATH for deep temporary roots;
	// shared document-cache layout files keep the generation in their name.
	if (self.overrideIdentifier.length > 0) {
		return [[NSString alloc] initWithFormat:@"%lu%s%@", (unsigned long)[self layoutIdentifier], "ih", NSStringFromCGSize(_page.layoutSize)];
	}
	return [[NSString alloc] initWithFormat:@"%lu%s%@_%@", (unsigned long)[self layoutIdentifier], "ih", NSStringFromCGSize(_page.layoutSize), [self generationIdentifier]];
}

- (NSString *)newStringNameCurrentReportLayout:(CGSize)size andHash:(unsigned long)hash {
	if (self.overrideIdentifier.length > 0) {
		return [[NSString alloc] initWithFormat:@"%lu%s%@", (unsigned long)[self layoutIdentifier], "lh", NSStringFromCGSize(_page.layoutSize)];
	}
	return [[NSString alloc] initWithFormat:@"%lu%s%@_%@", (unsigned long)[self layoutIdentifier], "lh", NSStringFromCGSize(_page.layoutSize), [self generationIdentifier]];
}

- (NSUInteger)layoutIdentifier {
	return _overrideIdentifier == nil ? _filename.hash : _overrideIdentifier.hash;
}

//  Group-boundary comparison.  The formatter does not sort: the cache is already
//  ordered by the report's group keys, and +compareValue:withValue:forDataType:
//  answers only "is this level's key the same as the previous row's?".
//  -formatDocumentGroupFootersForChangedLevels:count: and
//  -formatDocumentGroupHeadersForChangedLevels:count:firstRow: use it to find
//  where a group ends and the next begins, and neither reads the ordering.  The
//  values are raw row-cache values: the sqlite reader maps storage class to NSNull, NSNumber,
//  NSString or NSData (+[MADDatabaseSqlite3 databaseResultValue:columnNumber:]),
//  and the bind path now stores one canonical class per declared type, so the
//  level's type and the values' classes agree on the healthy path.  See
//  docs/project/registers/BUGS.md, "MADReportFormatter compares untyped values through id".

//  The comparison family a level's declared type sorts under.  Must agree with
//  the cache's ORDER BY collation
//  (+[MADDatabaseSqlite3 sortDescriptionForColumnType:ascending:]) and with the
//  bind path's canonical classes (MADDatabaseDataBinding).
static BOOL MADDataTypeComparesAsString(MADDataType dataType) {
	switch (dataType) {
		case MADDataTypeString:
		case MADDataTypeVarChar:
		case MADDataTypeSet:
		case MADDataTypeYear:
		case MADDataTypeGeometry:
		case MADDataTypeUnknown:
			return YES;
		default:
			return NO;
	}
}

static BOOL MADDataTypeComparesAsData(MADDataType dataType) {
	return dataType == MADDataTypeBlob || dataType == MADDataTypeImage;
}

//  A total order over the reader's three typed classes, for a mixed pair from a
//  heterogeneous legacy column: same-class pairs compare by value, mixed pairs
//  order by class so homogeneous runs still group together instead of
//  collapsing into one group.
static NSUInteger MADComparisonClassRank(id value) {
	if ([value isKindOfClass:[NSNumber class]]) return 1;
	if ([value isKindOfClass:[NSString class]]) return 2;
	if ([value isKindOfClass:[NSData class]]) return 3;
	return 0;
}

//  One log line per (type, class) pair per process: a violation is worth hearing
//  about, not once per row.
static void MADComparisonLogViolation(MADDataType dataType, Class aClass, Class bClass) {
	static NSMutableSet *loggedViolations;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		loggedViolations = [[NSMutableSet alloc] init];
	});
	NSString *key = [[NSString alloc] initWithFormat:@"%d:%@:%@", (int)dataType, NSStringFromClass(aClass), NSStringFromClass(bClass)];
	@synchronized (loggedViolations) {
		if (![loggedViolations containsObject:key]) {
			[loggedViolations addObject:key];
			os_log_error(GetMadLog(), "%s: %@ and %@ values in a %@ level are not the level's canonical class; comparing by the safe fallback.",
						 __PRETTY_FUNCTION__, NSStringFromClass(aClass), NSStringFromClass(bClass), NSStringFromMADDataType(dataType));
		}
	}
}

//  The class-checked fallback for a pair outside the level's canonical class,
//  shared by every family so the legacy-pair semantics live in one place: the
//  bind path cannot produce this, but a pre-contract cache can -- and the reader
//  answers only NSNull, NSNumber, NSString and NSData, so any pair of the other
//  three is tolerated: logged once and compared by the safe class-checked
//  fallback, and an offline open of a pre-contract cache still formats.
//  Same-class pairs compare by value; mixed pairs order by class rank so
//  homogeneous runs in a heterogeneous legacy column still group together
//  instead of collapsing into one group; a class outside the reader's four
//  asserts in debug and answers Same in release.  See
//  +compareValue:withValue:forDataType:.
static NSComparisonResult MADComparisonFallback(id value, id value2, MADDataType dataType) {
	MADComparisonLogViolation(dataType, [value class], [value2 class]);

	BOOL valueIsKnown = [value isKindOfClass:[NSString class]] || [value isKindOfClass:[NSNumber class]] || [value isKindOfClass:[NSData class]];
	BOOL value2IsKnown = [value2 isKindOfClass:[NSString class]] || [value2 isKindOfClass:[NSNumber class]] || [value2 isKindOfClass:[NSData class]];
	if (valueIsKnown && value2IsKnown) {
		if ([value isKindOfClass:[NSString class]] && [value2 isKindOfClass:[NSString class]]) {
			return [(NSString *)value mad_orderedCompare:(NSString *)value2];
		}
		if ([value isKindOfClass:[NSNumber class]] && [value2 isKindOfClass:[NSNumber class]]) {
			return [(NSNumber *)value compare:(NSNumber *)value2];
		}
		if ([value isKindOfClass:[NSData class]] && [value2 isKindOfClass:[NSData class]]) {
			return [(NSData *)value compareData:(NSData *)value2];
		}
		NSUInteger valueRank = MADComparisonClassRank(value);
		NSUInteger value2Rank = MADComparisonClassRank(value2);
		return valueRank < value2Rank ? NSOrderedAscending : NSOrderedDescending;
	}
	NSCAssert(NO, @"A group key's class does not match its level's type: %@ and %@ in a %@ level.",
			  NSStringFromClass([value class]), NSStringFromClass([value2 class]), NSStringFromMADDataType(dataType));
	return NSOrderedSame;
}

//  The comparison families a level's declared type sorts under: the typed pair
//  on the fast path, the shared fallback for anything outside the level's
//  canonical class.  The string pair compares through the defined order
//  (NSString+Comparison.h) -- the same comparison the cache's LSASC collation
//  and the in-memory sort descriptors use.
static NSComparisonResult MADCompareValuesAsString(id value, id value2, MADDataType dataType) {
	if ([value isKindOfClass:[NSString class]] && [value2 isKindOfClass:[NSString class]]) {
		return [(NSString *)value mad_orderedCompare:(NSString *)value2];
	}
	return MADComparisonFallback(value, value2, dataType);
}

static NSComparisonResult MADCompareValuesAsNumber(id value, id value2, MADDataType dataType) {
	if ([value isKindOfClass:[NSNumber class]] && [value2 isKindOfClass:[NSNumber class]]) {
		return [(NSNumber *)value compare:(NSNumber *)value2];
	}
	return MADComparisonFallback(value, value2, dataType);
}

static NSComparisonResult MADCompareValuesAsData(id value, id value2, MADDataType dataType) {
	if ([value isKindOfClass:[NSData class]] && [value2 isKindOfClass:[NSData class]]) {
		return [(NSData *)value compareData:(NSData *)value2];
	}
	return MADComparisonFallback(value, value2, dataType);
}

static MADGroupLevelComparator MADComparisonFunctionForDataType(MADDataType dataType) {
	if (MADDataTypeComparesAsString(dataType)) return MADCompareValuesAsString;
	if (MADDataTypeComparesAsData(dataType)) return MADCompareValuesAsData;
	return MADCompareValuesAsNumber;
}

+ (NSComparisonResult)compareValue:(id)value
						 withValue:(id)value2
					   forDataType:(MADDataType)dataType {

	//  NULL is first-class: NSNull implements no comparison, and a NULL key sits
	//  below every real one -- the same place the cache's ORDER BY puts it.
	if (value == [NSNull null]) {
		return (value2 == [NSNull null]) ? NSOrderedSame : NSOrderedAscending;
	}
	if (value2 == [NSNull null]) {
		return NSOrderedDescending;
	}

	//  The one-per-call form: resolve the level's family and compare through it.
	//  The row loop resolves each family once per format instead (-groupDataTypes)
	//  and calls it through the stored pointer; both routes share the families,
	//  the fallback, and the log-once rule.
	return MADComparisonFunctionForDataType(dataType)(value, value2, dataType);
}

//  The comparison type for each group level, resolved once per format: the row
//  cache column's own MADDataType, with the schema field's as the fallback for a
//  cache that has no column to consult.  The cache's is the type the bind path
//  stores under, so it is the one the values' classes agree with (docs/project/registers/BUGS.md).
- (NSArray <NSNumber *> *)groupDataTypes {
	if (_groupDataTypes == nil) {
		NSArray <NSSortDescriptor *> *sortDescriptors = self.sections.groupSortDescriptors;
		NSMutableArray <NSNumber *> *dataTypes = [[NSMutableArray alloc] initWithCapacity:sortDescriptors.count];
		// The pinned generation's columns, so a group's comparison type matches the
		// rows this pass reads rather than a newer result's live table.  An explicit
		// nil pin means the export captured no result, so it must not read the live
		// table either; only an unpinned legacy path falls back to it.
		MADDataResult *renderResult = self.renderResult;
		id <MADDocumentRenderProtocol> layout = self.layout;
		BOOL explicitNilPin = renderResult == nil &&
			[layout respondsToSelector: @selector(isRenderResultExplicitlyPinned)] &&
			layout.isRenderResultExplicitlyPinned;
		MADDataTableFast *dataTable = renderResult != nil ? renderResult.dataTable
			: (explicitNilPin ? nil : layout.dataTable);
		NSDictionary <NSString *, MADDataColumn *> *columns = dataTable.columns;
		NSUInteger groupLevel = 0;
		for (NSSortDescriptor *sortDescriptor in sortDescriptors) {
			MADDataType dataType = MADDataTypeUnknown;
			BOOL found = NO;
			for (MADDataColumn *column in columns.allValues) {
				if ([column.fieldName isEqualToString:sortDescriptor.key] ||
					[column.identifier isEqualToString:sortDescriptor.key]) {
					dataType = column.type;
					found = YES;
					break;
				}
			}
			// Only a column the cache does not hold falls back to the schema
			// type: a present column keeps its own type, Unknown included,
			// because that is what the bind path stored under.
			if (!found) {
				dataType = self.sections.groupHeaders[groupLevel].dataType;
			}
			[dataTypes addObject:@(dataType)];
			groupLevel++;
		}
		_groupDataTypes = dataTypes;

		//  One comparator per level, resolved from the same types: the walks
		//  compare through these pointers, so a format pays the family dispatch
		//  once per level instead of once per comparison.
		NSUInteger levelCount = dataTypes.count;
		if (_groupComparatorsCount != levelCount) {
			free(_groupComparators);
			_groupComparators = levelCount == 0 ? NULL : malloc(sizeof(MADGroupLevelComparator) * levelCount);
			_groupComparatorsCount = levelCount;
		}
		for (NSUInteger level = 0; level < levelCount; level++) {
			_groupComparators[level] = MADComparisonFunctionForDataType((MADDataType)[dataTypes[level] shortValue]);
		}
	}
	return _groupDataTypes;
}


- (void)clearReportLayoutContainers {
	[self.reportLayout removeAllObjects];
	[self.reportIndexes removeAllObjects];
	self.lastComparsonValues = nil;
}

- (void)cleanupTemporaryIndexes {
	[self.pageLayoutTemporary removeAllObjects];
	[self.pageIndexesTemporary removeAllObjects];
}

#pragma mark -
#pragma mark Accessors

- (NSArray <MADSectionRepresentation *> *)layoutForPage:(NSUInteger)page {
	return [self validatedLayoutForPage:page error:NULL];
}

- (void)setMarginUsingPrintableRect:(CGRect)printableRect {
	self.page.margins = MADEdgeInsetsPrinting(printableRect, self.page.layoutSize);
}

- (void)setLayoutSize:(CGSize)layoutSize {
	self.page.layoutSize = layoutSize;
}

- (NSUInteger)numberOfGroups {
	return self.sections.groupHeaders.count;
}

- (NSUInteger)numberOfPages {
	return (NSUInteger)self.reportLayout.count;
}

- (NSArray <NSNumber *> *)rowIDsForPage:(NSUInteger)pageIndex {
	NSError *error = nil;
	NSArray <NSNumber *> *rows = [self validatedRowIDsForPage:pageIndex error:&error];
	if (rows == nil && error != nil && self.renderError == nil) {
		self.renderError = error;
		os_log_error(GetMadLog(), "%s: derived layout page %lu failed validation: %@",
					 __PRETTY_FUNCTION__, (unsigned long)pageIndex, error.localizedDescription);
	}
	return rows;
}

- (CGFloat)heightSection:(NSNumber *)objectID {
	NSNumber *sectionHeight = self.sections.heightForSectionID[objectID];
	return sectionHeight.floatValue;
}

- (NSString *)groupKeyAtIndex:(NSUInteger)index {
	return self.sections.groupSortDescriptors[index].key;
}

//  The keyed sibling of -newObjectArrayKeyValuesForResultRow: one entry per group
//  sort key, NSNull when the row has none.  Nothing in this tree calls it today;
//  the formatter compares levels positionally and uses the array form below.
- (NSDictionary <NSString *, MADResult *> *)newObjectDictionaryForResultRow:(id)resultRow {
	NSMutableDictionary *keyValues = [[NSMutableDictionary alloc] initWithCapacity:self.numberOfGroups];
	if ([resultRow isKindOfClass:[NSDictionary class]]) {
		id predicateValue;
		for (NSSortDescriptor *sortDesc in self.sections.groupSortDescriptors) {
			NSString *key = sortDesc.key;
			if (key) {
				predicateValue = resultRow[key];
				if (predicateValue != nil) {
					keyValues[key] = predicateValue;
				} else {
					keyValues[key] = [NSNull null];
				}
				predicateValue = nil;
			}
		}
	}
	return keyValues;
}

//  One value per query group, in group order (level 0 first): for each group sort
//  descriptor, the row's value at that key, or NSNull when the row has none.
//  This is the array -formatDocumentAddDetail compares across rows.
//
//  The element type is erased: `MADResult` is
//  NSObject <NSCopying, NSSecureCoding>, so the method says nothing about which
//  class a value is, and the values are deliberately not converted or tagged
//  here.  Each stays what the row cache produced, and the class is the only tag
//  the cache carries: NSNull, NSNumber, NSString or NSData.
//
//  -MADDocumentRenderDataSource -groupLevelKeys: calls this too and passes the
//  same values to the aggregate WHERE clause, so wrapping or coercing them would
//  change query results, not just the comparison.  A type tag must therefore
//  travel beside this array, not inside it.
- (NSArray <MADResult *> *)newObjectArrayKeyValuesForResultRow:(id)resultRow {
	NSMutableArray *keyValues = [[NSMutableArray alloc] initWithCapacity:self.numberOfGroups];
	if ([resultRow isKindOfClass:[NSDictionary class]]) {
		id predicateValue;
		for (NSSortDescriptor *sortDesc in self.sections.groupSortDescriptors) {
			NSString *key = sortDesc.key;
			if (key) {
				predicateValue = resultRow[key];
				if (predicateValue != nil) {
					[keyValues addObject:predicateValue];
				} else {
					[keyValues addObject:[NSNull null]];
				}
				predicateValue = nil;
			}
		}
	}
	return keyValues;
}

#pragma mark -
#pragma mark Reading cached data

- (BOOL)cachedIndexesExist {
	return _reportIndexes.count > 0 && _reportLayout.count > 0;
}

- (void)dropIndexes {
	[self.reportIndexes removeAllObjects];
	[self.reportLayout removeAllObjects];
}

- (BOOL)ensureScratchCacheWithError:(NSError * _Nullable __autoreleasing *)error {
	if (self.scratchCacheDirectory != nil) {
		// A previous operation's scratch removal was deferred (for example a
		// lingering open file).  Retry that owned removal; never reuse a stale
		// private directory as this operation's layout cache, and never fall back
		// to the shared document cache.
		[self discardScratchCaches];
		if (self.scratchCacheDirectory != nil) {
			if (error != NULL) {
				*error = [NSError errorWithDomain:MADReportRenderErrorDomain
											 code:MADReportRenderErrorScratchUnavailable
										 userInfo:@{ NSLocalizedDescriptionKey:
					NSLocalizedString(@"The report could not be rendered.", @"Error when a deferred scratch directory still exists.") }];
			}
			return NO;
		}
	}
	if (self.scratchCache != nil) return YES;
#if defined(MAD_TEST_HOOKS)
	if (getenv("MAD_TEST_FAIL_SCRATCH_DIRECTORY") != NULL) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:MADReportRenderErrorDomain
										 code:MADReportRenderErrorScratchUnavailable
									 userInfo:@{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The report could not be rendered.", @"Error when scratch directory creation is injected to fail.") }];
		}
		return NO;
	}
#endif
	NSError *directoryError = nil;
	MADTemporaryWorkspace *workspace = [MADTemporaryWorkspace workspaceWithPurpose:@"report" error:&directoryError];
	if (workspace == nil) {
		os_log_error(OS_LOG_DEFAULT, "Report formatter scratch cache unavailable: %@",
					 directoryError.localizedDescription);
		if (error != NULL) {
			*error = [NSError errorWithDomain:MADReportRenderErrorDomain
										 code:MADReportRenderErrorScratchUnavailable
									 userInfo:@{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The report could not be rendered.", @"Error when operation scratch directory creation fails."),
				NSUnderlyingErrorKey: directoryError ?: [NSError errorWithDomain:MADReportRenderErrorDomain
																			 code:MADReportRenderErrorScratchUnavailable
																		 userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"The report could not be rendered.", @"Error when the scratch directory could not be created.") }] }];
		}
		return NO;
	}
	NSURL *directory = workspace.URL;
	MADReportFormatterScratchCache *scratch = [[MADReportFormatterScratchCache alloc] init];
	scratch.directory = directory;
	scratch.workspace = workspace;
	self.scratchCache = scratch;
	self.scratchCacheDirectory = directory;
	MADReportFormatterRegisterScratchPath(directory.path);
	return YES;
}

- (NSError *)cacheInitializationErrorWithUnderlying:(NSError * _Nullable)underlying {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = NSLocalizedString(@"The report could not be rendered.", @"Error when the page-index or page-layout cache database fails.");
	if (underlying != nil) userInfo[NSUnderlyingErrorKey] = underlying;
	return [NSError errorWithDomain:MADReportRenderErrorDomain
							   code:MADReportRenderErrorCacheInitializationFailed
						   userInfo:userInfo];
}

- (BOOL)loadLayoutAndIndexesFromCache {
	NSError *verifiedRefusal = [self verifiedRenderRefusalError];
	if (verifiedRefusal != nil) {
		self.renderError = verifiedRefusal;
		return NO;
	}
	[self finalizeLayoutCaches];
	self.renderError = nil;
	self.validatedPageIndex = NSUIntegerMax;
	self.validatedPageSections = nil;
	self.validatedPageRowIDs = nil;

	BOOL hasOverride = self.overrideIdentifier.length > 0;
	id <MADCacheProtocol> cachedDelegate = nil;
	if (hasOverride) {
		// An explicit operation namespace (madpreview / madpreview-qN / madprinter)
		// must never initialize layout/index databases in the shared document
		// cache: the identifier is repeatable, so a shared write would recreate
		// the BUG-009 lock/crash race under resource failure.  Require the private
		// operation scratch or fail structurally before any cache initialization.
		NSError *scratchError = nil;
		if (![self ensureScratchCacheWithError: &scratchError]) {
			self.renderError = [NSError errorWithDomain:MADReportRenderErrorDomain
													code:MADReportRenderErrorScratchUnavailable
												userInfo:@{ NSLocalizedDescriptionKey:
						NSLocalizedString(@"The report could not be rendered.", @"Error when the private scratch directory cannot be created."),
						NSUnderlyingErrorKey: scratchError ?: [NSError errorWithDomain:MADReportRenderErrorDomain
																				 code:MADReportRenderErrorScratchUnavailable
																			 userInfo:@{ NSLocalizedDescriptionKey: NSLocalizedString(@"The report could not be rendered.", @"Error when the scratch directory is unavailable.") }] }];
			os_log_error(OS_LOG_DEFAULT, "Report formatter scratch cache unavailable: %@",
						 self.renderError.localizedDescription);
			return NO;
		}
		cachedDelegate = self.scratchCache;
	} else {
		cachedDelegate = self.cachedDelegate;
	}
	if (cachedDelegate == nil) {
		self.renderError = [self cacheInitializationErrorWithUnderlying:nil];
		return NO;
	}
	NSURL *layoutCacheDirectory = [cachedDelegate cachedFilesDirectory];
	NSError *layoutPrivacyError = nil;
	if (layoutCacheDirectory == nil ||
		![MADPrivateStorage prepareManagedDirectoryAtURL: layoutCacheDirectory
										  createIfMissing: YES
													error: &layoutPrivacyError]) {
		self.renderError = [self cacheInitializationErrorWithUnderlying:layoutPrivacyError];
		os_log_error(OS_LOG_DEFAULT, "Report formatter layout cache unavailable: %@",
					 self.renderError.localizedDescription);
		if (hasOverride) [self discardScratchCaches];
		return NO;
	}

	NSString *digest = [self layoutDependencyDigest];
	self.layoutIdentityDigest = digest;
	self.layoutCachesUseScratch = hasOverride;
	self.layoutIndexBaseIdentifier = [self newStringNameCurrentReportIndexes: _page.layoutSize
																	  andHash: (unsigned long)[self layoutIdentifier]];
	self.layoutBaseIdentifier = [self newStringNameCurrentReportLayout: _page.layoutSize
															   andHash: (unsigned long)[self layoutIdentifier]];
	NSUInteger budget = MADLayoutDecodedByteBudgetForFormatter([self decodedLayoutByteBudget]);
	NSError *initError = nil;
	BOOL initialized = [self createLayoutCachesWithDelegate:cachedDelegate digest:digest budget:budget error:&initError];
	BOOL pairMatched = initialized && self.reportIndexes.count == self.reportLayout.count;
	if ((!initialized || !pairMatched) && !hasOverride) {
		// A damaged or mismatched derived generation is disposable: discard only
		// this identity's versioned namespace and rebuild it once from rows.
#if defined(MAD_TEST_HOOKS)
		MADLayoutTestTrace(@"recover", digest);
#endif
		[self finalizeLayoutCaches];
		[self removeVersionedLayoutFilesForDelegate:cachedDelegate digest:digest];
		initError = nil;
		initialized = [self createLayoutCachesWithDelegate:cachedDelegate digest:digest budget:budget error:&initError];
		pairMatched = initialized && self.reportIndexes.count == self.reportLayout.count;
	}
	if (!initialized) {
		self.renderError = [self cacheInitializationErrorWithUnderlying:initError];
		os_log_error(OS_LOG_DEFAULT, "Report formatter layout cache unavailable: %@",
					 self.renderError.localizedDescription);
		if (hasOverride) [self discardScratchCaches];
		return NO;
	}
	if (!pairMatched) {
		self.renderError = [NSError errorWithDomain:MADReportRenderErrorDomain
												code:MADReportRenderErrorCacheInitializationFailed
											userInfo:@{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The report could not be rendered.", @"Error when the page index and layout caches disagree.") }];
		[self finalizeLayoutCaches];
		if (hasOverride) [self discardScratchCaches];
		return NO;
	}

	[self cleanupTemporaryIndexes];
	self.sections = nil;
	self.groupDataTypes = nil;
	return YES;
}

- (void)finalizeLayoutCaches {
	[self.reportIndexes finalizeDatabase];
	[self.reportLayout finalizeDatabase];
	self.reportIndexes = nil;
	self.reportLayout = nil;
}

- (BOOL)createLayoutCachesWithDelegate:(id <MADCacheProtocol>)cachedDelegate
								digest:(NSString *)digest
								budget:(NSUInteger)budget
								 error:(NSError * _Nullable __autoreleasing *)error {
	NSString *nixarray = self.layoutIndexBaseIdentifier ?: [self newStringNameCurrentReportIndexes: _page.layoutSize
																			 andHash: (unsigned long)[self layoutIdentifier]];
	NSSet <Class> *ixClasses = [[NSSet alloc] initWithObjects: [NSArray class], [NSNumber class], nil];
	MADArrayCaching <NSArray <NSNumber *> *> *ixarray = [[MADArrayCaching alloc] initWithIdentifier: nixarray
																					 cachedDelegate: cachedDelegate
																							  types: ixClasses
																						 recordKind: MADLayoutRecordKindRowIDs
																					 identityDigest: digest
																				  decodedByteBudget: budget];
	if (![ixarray initializeDatabaseWithError: error]) {
		[ixarray finalizeDatabase];
		return NO;
	}
	NSString *nlyarray = self.layoutBaseIdentifier ?: [self newStringNameCurrentReportLayout: _page.layoutSize
																			   andHash: (unsigned long)[self layoutIdentifier]];
	NSSet <Class> *nlClasses = [[NSSet alloc] initWithObjects:[NSArray class], [MADSectionRepresentation class], nil];
	MADArrayCaching *lyarray = [[MADArrayCaching alloc] initWithIdentifier: nlyarray
															cachedDelegate: cachedDelegate
																	 types:nlClasses
																recordKind: MADLayoutRecordKindSections
															identityDigest: digest
														 decodedByteBudget: budget];
	if (![lyarray initializeDatabaseWithError: error]) {
		[ixarray finalizeDatabase];
		[lyarray finalizeDatabase];
		return NO;
	}
	self.reportIndexes = ixarray;
	self.reportLayout = lyarray;
	return YES;
}

- (NSURL *)versionedLayoutFileURLForBaseIdentifier:(NSString *)baseIdentifier
											delegate:(id <MADCacheProtocol>)delegate
											  digest:(NSString *)digest {
	NSURL *directory = delegate.cachedFilesDirectory;
	if (directory == nil) return nil;
	NSString *base = [[NSString alloc] initWithFormat:@"%@_v2_%@", baseIdentifier, digest];
	NSString *fileName = [base stringByAppendingPathExtension:@"madac"];
	return fileName != nil ? [directory URLByAppendingPathComponent:fileName isDirectory:NO] : nil;
}

- (void)removeVersionedLayoutFilesForDelegate:(id <MADCacheProtocol>)delegate digest:(NSString *)digest {
	if (delegate == nil || digest.length == 0) return;
	NSArray<NSString *> *bases = @[
		self.layoutIndexBaseIdentifier ?: [self newStringNameCurrentReportIndexes: _page.layoutSize andHash: (unsigned long)[self layoutIdentifier]],
		self.layoutBaseIdentifier ?: [self newStringNameCurrentReportLayout: _page.layoutSize andHash: (unsigned long)[self layoutIdentifier]],
	];
	NSFileManager *manager = [NSFileManager defaultManager];
	for (NSString *base in bases) {
		NSURL *url = [self versionedLayoutFileURLForBaseIdentifier:base delegate:delegate digest:digest];
		NSString *path = url.path;
		if (path.length == 0) continue;
		for (NSString *suffix in @[ @"", @"-journal", @"-wal", @"-shm" ]) {
			NSString *candidate = [path stringByAppendingString:suffix];
			if ([manager fileExistsAtPath:candidate]) [manager removeItemAtPath:candidate error:NULL];
		}
	}
}

- (void)purgeDecodedLayoutCaches {
	[self.reportIndexes purgeDecodedCache];
	[self.reportLayout purgeDecodedCache];
	self.validatedPageIndex = NSUIntegerMax;
	self.validatedPageSections = nil;
	self.validatedPageRowIDs = nil;
}

- (nullable MADVerifiedRenderBinding *)verifiedBindingForRenderResult:(nullable MADDataResult *)result {
	if (result == nil || ![result conformsToProtocol:@protocol(MADVerifiedRenderResultIdentifying)]) return nil;
	id<MADVerifiedRenderResultIdentifying> identifying = (id<MADVerifiedRenderResultIdentifying>)result;
	return identifying.verifiedRenderBinding;
}

- (nullable NSError *)verifiedRenderFailureFromDatasource {
	id datasource = self.datasource;
	if ([datasource respondsToSelector:@selector(verifiedRenderFailure)]) {
		id<MADVerifiedRenderHostInspection> host = (id<MADVerifiedRenderHostInspection>)datasource;
		return [host verifiedRenderFailure];
	}
	return nil;
}

- (void)beginVerifiedPassRecord {
	MADVerifiedRenderBinding *hostBinding = MADVerifiedRenderBindingForObject(self.layout);
	MADDataResult *result = [self renderResult];
	MADVerifiedRenderBinding *resultBinding = [self verifiedBindingForRenderResult:result];
	if (hostBinding == nil && resultBinding == nil) {
		self.verifiedPassState = MADReportFormatterVerifiedPassStateOrdinary;
		self.verifiedPassBinding = nil;
		self.verifiedPassGeneration = nil;
		return;
	}
	self.verifiedPassBinding = nil;
	self.verifiedPassGeneration = resultBinding.generation ?: hostBinding.generation;
	if (hostBinding != nil && resultBinding == hostBinding && hostBinding.isActive &&
		hostBinding.consumedEntryIdentities.count > 0 &&
		hostBinding.consumedEntryIdentities.firstObject != nil) {
		self.verifiedPassState = MADReportFormatterVerifiedPassStateVerified;
		self.verifiedPassBinding = hostBinding;
		return;
	}
	self.verifiedPassState = MADReportFormatterVerifiedPassStateInvalid;
}

- (nullable NSError *)verifiedRenderRefusalError {
	MADVerifiedRenderBinding *hostBinding = MADVerifiedRenderBindingForObject(self.layout);
	MADDataResult *result = [self renderResult];
	MADVerifiedRenderBinding *resultBinding = [self verifiedBindingForRenderResult:result];
	MADReportFormatterVerifiedPassState passState = self.verifiedPassState;
	MADVerifiedRenderBinding *passBinding = self.verifiedPassBinding;

	if (passState == MADReportFormatterVerifiedPassStateOrdinary) {
		// The cached pages were built from unbound/ordinary rows.  A verified
		// binding installed later must not inherit them implicitly; a new
		// authorized format pass is required, and until then every page or
		// row-ID request is refused.
		if (hostBinding != nil || resultBinding != nil) {
			MADVerifiedRenderBinding *appeared = resultBinding ?: hostBinding;
			return MADLayoutVerifiedRefusalError(@"render_pass_stale",
				appeared.generation ?: self.verifiedPassGeneration);
		}
		return nil;
	}
	if (passState == MADReportFormatterVerifiedPassStateVerified) {
		// The cached pages belong to the recorded pass's binding.  After unbind
		// (restored ordinary result), handle close, rebinding or a same-role
		// generation swap the current authority differs, so a stale page or
		// cached row-ID request is refused rather than pairing this pass's
		// layout/index with other rows.
		if (passBinding == nil || hostBinding != passBinding || resultBinding != passBinding) {
			return MADLayoutVerifiedRefusalError(@"render_pass_stale",
				self.verifiedPassGeneration ?: resultBinding.generation ?: hostBinding.generation);
		}
	} else if (passState == MADReportFormatterVerifiedPassStateInvalid) {
		NSError *failure = [self verifiedRenderFailureFromDatasource];
		if (failure != nil) return failure;
		return MADLayoutVerifiedRefusalError(@"render_binding_inactive",
			self.verifiedPassGeneration ?: resultBinding.generation ?: hostBinding.generation);
	} else if (hostBinding == nil && resultBinding == nil) {
		// Untracked pass (no format/load yet): ordinary use stays permitted.
		return nil;
	}
	MADVerifiedRenderBinding *effectiveBinding = (passState == MADReportFormatterVerifiedPassStateVerified)
		? passBinding : (resultBinding ?: hostBinding);
	NSError *failure = [self verifiedRenderFailureFromDatasource];
	if (failure != nil) return failure;
	if (result == nil) {
		return MADLayoutVerifiedRefusalError(@"render_result_missing", effectiveBinding.generation);
	}
	if (effectiveBinding == nil || hostBinding == nil || resultBinding == nil ||
		hostBinding != resultBinding || !effectiveBinding.isActive ||
		effectiveBinding.consumedEntryIdentities.count == 0 ||
		effectiveBinding.consumedEntryIdentities.firstObject == nil) {
		return MADLayoutVerifiedRefusalError(@"render_binding_inactive",
			resultBinding.generation ?: effectiveBinding.generation);
	}
	NSString *expectedRole = MADLayoutRenderQueryIdentifierToken(self.layout);
	if (![effectiveBinding.queryIdentifier isEqualToString:expectedRole]) {
		return MADLayoutVerifiedRefusalError(@"render_dependency_mismatch", effectiveBinding.generation);
	}
	NSError *revalidationError = nil;
	if (![effectiveBinding revalidateWithError:&revalidationError]) {
		return revalidationError ?: MADLayoutVerifiedRefusalError(@"render_binding_inactive", effectiveBinding.generation);
	}
	return nil;
}

- (NSData *)layoutDefinitionDigestData {
	RptqStoreContext *context = self.layout.storeContext;
	NSUInteger revision = context != nil ? context.changeRevision : 0;
	if (self.layoutDependencyDigestGraph != nil &&
		self.layoutDependencyDigestContext == context &&
		self.layoutDependencyDigestCachedRevision == revision) {
		return self.layoutDependencyDigestGraph;
	}
	NSData *digest = MADLayoutCanonicalDefinitionDigest(context);
	self.layoutDependencyDigestContext = context;
	self.layoutDependencyDigestCachedRevision = revision;
	self.layoutDependencyDigestGraph = digest;
	return digest;
}

- (NSString *)layoutDependencyDigest {
	MAD_AGGREGATE_DIAG_INC(MADDiag_layout_identity_computes);
	NSMutableData *data = [NSMutableData data];
	MADLayoutDigestAppendString(data, 0x40, @"MAD-LAYOUT-DEPENDENCY-V2");
	MADLayoutDigestAppendString(data, 0x41, @"engine-revision-1");
#if defined(__APPLE__)
	MADLayoutDigestAppendString(data, 0x42, @"platform-apple");
#elif defined(_WIN32)
	MADLayoutDigestAppendString(data, 0x42, @"platform-windows");
#else
	MADLayoutDigestAppendString(data, 0x42, @"platform-linux");
#endif
#if defined(__APPLE__)
	NSOperatingSystemVersion os = NSProcessInfo.processInfo.operatingSystemVersion;
	MADLayoutDigestAppendI64(data, os.majorVersion);
	MADLayoutDigestAppendI64(data, os.minorVersion);
	MADLayoutDigestAppendI64(data, os.patchVersion);
#else
	MADLayoutDigestAppendString(data, 0x42, NSProcessInfo.processInfo.operatingSystemVersionString ?: @"");
#endif
	NSString *localeIdentifier = nil;
	@try { localeIdentifier = NSLocale.currentLocale.localeIdentifier; } @catch (__unused NSException *exception) { localeIdentifier = nil; }
	MADLayoutDigestAppendString(data, 0x43, localeIdentifier ?: @"");

	id <MADDocumentRenderProtocol> layout = self.layout;
	MADLayoutDigestAppendString(data, 0x44, layout.filename ?: _filename);
	NSString *documentPath = @"";
	if ([layout respondsToSelector:@selector(fileURL)]) {
		NSURL *fileURL = layout.fileURL;
		if ([fileURL isKindOfClass:[NSURL class]]) documentPath = fileURL.standardizedURL.path ?: @"";
	}
	MADLayoutDigestAppendString(data, 0x45, documentPath);
	MADLayoutDigestAppendString(data, 0x46, self.overrideIdentifier ?: @"");
	int64_t renderQueryIdentifier = [layout respondsToSelector:@selector(renderQueryIdentifier)] ? layout.renderQueryIdentifier : 0;
	MADLayoutDigestAppendI64(data, renderQueryIdentifier);
	RptqDocument *model = layout.activeDocumentModel;
	MADLayoutDigestAppendI64(data, model != nil ? model.identifier : 0);
	RptqQuery *rootQuery = model.rootQuery;
	MADLayoutDigestAppendI64(data, rootQuery != nil ? rootQuery.identifier : 0);
	MADLayoutDigestAppendI64(data, model.defaultDatabase != nil ? model.defaultDatabase.identifier : 0);
	MADLayoutDigestAppendI64(data, model.defaultDatabase.defaultQuery != nil ? model.defaultDatabase.defaultQuery.identifier : 0);
	MADDatabase *database = [self databaseForQuery:(rootQuery ?: model.defaultDatabase.defaultQuery)] ?: layout.database;
	MADLayoutDigestAppendString(data, 0x47, database != nil ? NSStringFromClass([database class]) : @"");

	MADDataResult *result = [self renderResult];
	MADLayoutDigestAppendString(data, 0x48, result != nil && result.identifier.length > 0 ? result.identifier : @"none");
	MADDataTableFast *table = result.dataTable ?: layout.dataTable;
	MADLayoutDigestAppendU64(data, table != nil ? (uint64_t)table.rowCounter : 0);
	NSArray<NSString *> *columnKeys = table.columnKeys;
	NSDictionary<NSString *, MADDataColumn *> *columns = table.columns;
	MADLayoutDigestAppendU64(data, (uint64_t)columnKeys.count);
	for (NSString *key in columnKeys) {
		MADLayoutDigestAppendString(data, 0x49, key);
		MADDataColumn *column = columns[key];
		MADLayoutDigestAppendString(data, 0x4a, column.identifier ?: @"");
		MADLayoutDigestAppendString(data, 0x4b, column.fieldName ?: @"");
		MADLayoutDigestAppendI64(data, column != nil ? (int64_t)column.type : 0);
		MADLayoutDigestAppendI64(data, column != nil ? (int64_t)column.nativeType : 0);
		MADLayoutDigestAppendI64(data, column != nil ? (int64_t)column.dataPercision : 0);
		MADLayoutDigestAppendI64(data, column != nil ? column.dataLength : 0);
	}

	MADLayoutDigestAppendU64(data, (uint64_t)self.options);
	MADLayoutDigestAppendDouble(data, (double)self.page.layoutSize.width);
	MADLayoutDigestAppendDouble(data, (double)self.page.layoutSize.height);
	MADLayoutDigestAppendDouble(data, (double)self.page.margins.top);
	MADLayoutDigestAppendDouble(data, (double)self.page.margins.bottom);
	MADLayoutDigestAppendDouble(data, (double)self.page.margins.left);
	MADLayoutDigestAppendDouble(data, (double)self.page.margins.right);
	if ([layout respondsToSelector:@selector(paperSize)]) {
		CGSize paper = layout.paperSize;
		MADLayoutDigestAppendDouble(data, (double)paper.width);
		MADLayoutDigestAppendDouble(data, (double)paper.height);
	} else {
		MADLayoutDigestAppendDouble(data, 0.0);
		MADLayoutDigestAppendDouble(data, 0.0);
	}

	MADLayoutDigestAppendData(data, 0x4c, [self layoutDefinitionDigestData]);
	MADVerifiedRenderBinding *binding = [self verifiedBindingForRenderResult:result];
	NSString *verificationClass = binding != nil ? binding.verificationClass : MADVerifiedLayoutVerificationClassUnbound;
	NSArray<MADVerifiedEntryIdentity *> *consumed = binding != nil ? binding.consumedEntryIdentities : @[];
	MADLayoutDigestAppendString(data, 0x4d, verificationClass);
	MADLayoutDigestAppendString(data, 0x4e, MADLayoutDependencyConsumedEntriesDigestV1(verificationClass, consumed));
	return [MADSHA256 hexStringForDigest:[MADSHA256 digestOfData:data]];
}

- (NSError *)derivedLayoutCorruptionErrorWithPageIndex:(NSUInteger)pageIndex underlying:(NSError *)underlying {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = NSLocalizedString(@"The report could not be rendered.", @"Error when a derived layout page fails validation and cannot be rebuilt.");
	userInfo[MADReportRenderPageIndexErrorKey] = @(pageIndex);
	if (underlying != nil) userInfo[NSUnderlyingErrorKey] = underlying;
	return [NSError errorWithDomain:MADReportRenderErrorDomain
							   code:MADReportRenderErrorDerivedLayoutCorrupt
						   userInfo:userInfo];
}

static BOOL MADLayoutSectionsMatchRowIDs(NSArray *sections, NSArray *rowIDs) {
	if (![sections isKindOfClass:[NSArray class]] || ![rowIDs isKindOfClass:[NSArray class]]) return NO;
	NSUInteger rowIndex = 0;
	for (id section in sections) {
		if (![section isKindOfClass:[MADSectionRepresentation class]]) return NO;
		MADSectionRepresentation *representation = (MADSectionRepresentation *)section;
		int16_t type = (int16_t)representation.sectionType;
		if (type < 0 || type > 7) return NO;
		if (type == MADDocumentSectionTypeBody) {
			if (rowIndex >= rowIDs.count) return NO;
			id row = rowIDs[rowIndex];
			if (![row isKindOfClass:[NSNumber class]]) return NO;
			if ([row unsignedLongLongValue] != (uint64_t)representation.detailRowId) return NO;
			rowIndex++;
		}
	}
	return rowIndex == rowIDs.count;
}

- (BOOL)recoverDerivedLayoutFromFailureForPage:(NSUInteger)pageIndex
							   underlyingError:(NSError *)underlying
										 error:(NSError * _Nullable __autoreleasing *)error {
	if (self.derivedLayoutRecoveryAttempted) {
		if (error != NULL) *error = [self derivedLayoutCorruptionErrorWithPageIndex:pageIndex underlying:underlying];
		return NO;
	}
	self.derivedLayoutRecoveryAttempted = YES;
#if defined(MAD_TEST_HOOKS)
	MADLayoutTestTrace(@"recover", self.layoutIdentityDigest ?: @"");
#endif
	NSUInteger expectedPageCount = (NSUInteger)self.reportLayout.count;
	// Use the namespace and delegate the live caches were opened with: an export
	// restores overrideIdentifier after formatting while the scratch caches keep
	// serving its pages.
	id <MADCacheProtocol> cachedDelegate = self.layoutCachesUseScratch ? self.scratchCache : self.cachedDelegate;
	if (cachedDelegate == nil) {
		if (error != NULL) *error = [self derivedLayoutCorruptionErrorWithPageIndex:pageIndex underlying:underlying];
		return NO;
	}
	NSString *digest = self.layoutIdentityDigest ?: [self layoutDependencyDigest];
	if (digest.length == 0) {
		if (error != NULL) *error = [self derivedLayoutCorruptionErrorWithPageIndex:pageIndex underlying:underlying];
		return NO;
	}
	[self finalizeLayoutCaches];
	self.validatedPageIndex = NSUIntegerMax;
	self.validatedPageSections = nil;
	self.validatedPageRowIDs = nil;
	[self removeVersionedLayoutFilesForDelegate:cachedDelegate digest:digest];
#if defined(MAD_TEST_HOOKS)
	if (getenv("MAD_TEST_LAYOUT_FAIL_REBUILD") != NULL) {
		[self finalizeLayoutCaches];
		if (error != NULL) {
			*error = [self derivedLayoutCorruptionErrorWithPageIndex:pageIndex
														 underlying:[self layoutErrorWithCode:MADLayoutRecordErrorStoreWrite]];
		}
		return NO;
	}
#endif
	NSError *initError = nil;
	NSUInteger budget = MADLayoutDecodedByteBudgetForFormatter([self decodedLayoutByteBudget]);
	if (![self createLayoutCachesWithDelegate:cachedDelegate digest:digest budget:budget error:&initError]) {
		[self finalizeLayoutCaches];
		if (error != NULL) *error = [self derivedLayoutCorruptionErrorWithPageIndex:pageIndex underlying:initError ?: underlying];
		return NO;
	}
	NSError *previousError = self.renderError;
	self.renderError = nil;
	[self formatDocument];
	if (self.renderError != nil) {
		NSError *rebuildError = self.renderError;
		NSError *verifiedFailure = [self verifiedRenderFailureFromDatasource];
		BOOL cancellation = MADLayoutErrorIsCancellation(rebuildError);
		BOOL verified = verifiedFailure != nil || MADLayoutErrorContainsVerifiedFailure(rebuildError);
		if (cancellation || verified) {
			NSError *effective = verifiedFailure ?: rebuildError;
			self.renderError = effective;
			[self finalizeLayoutCaches];
			if (error != NULL) *error = effective;
			return NO;
		}
		self.renderError = previousError;
		[self finalizeLayoutCaches];
		if (error != NULL) *error = [self derivedLayoutCorruptionErrorWithPageIndex:pageIndex underlying:rebuildError];
		return NO;
	}
	if ((NSUInteger)self.reportLayout.count != expectedPageCount ||
		(NSUInteger)self.reportIndexes.count != expectedPageCount) {
		NSError *mismatch = [self layoutErrorWithCode:MADLayoutRecordErrorStoreCoverage];
		[self finalizeLayoutCaches];
		if (error != NULL) *error = [self derivedLayoutCorruptionErrorWithPageIndex:pageIndex underlying:mismatch];
		return NO;
	}
	self.renderError = nil;
	return YES;
}

- (NSError *)layoutErrorWithCode:(MADLayoutRecordErrorCode)code {
	return [NSError errorWithDomain:MADLayoutRecordErrorDomain
							   code:code
						   userInfo:@{ NSLocalizedDescriptionKey:
		NSLocalizedString(@"The report could not be rendered.", @"Error when a derived layout record fails validation.") }];
}

- (nullable NSArray <MADSectionRepresentation *> *)validatedLayoutForPage:(NSUInteger)pageIndex
																	 error:(NSError * _Nullable __autoreleasing *)error {
	if (error != NULL) *error = nil;
	NSError *verifiedRefusal = [self verifiedRenderRefusalError];
	if (verifiedRefusal != nil) {
		if (self.renderError == nil) self.renderError = verifiedRefusal;
		if (error != NULL) *error = verifiedRefusal;
		return nil;
	}
	if (self.reportLayout == nil || self.reportIndexes == nil) {
		NSError *failure = self.renderError ?: [self layoutErrorWithCode:MADLayoutRecordErrorStoreSchema];
		if (self.renderError == nil) self.renderError = failure;
		if (error != NULL) *error = failure;
		return nil;
	}
	NSUInteger pageCount = (NSUInteger)self.reportLayout.count;
	if (pageIndex >= pageCount) return nil;
	if (self.validatedPageIndex == pageIndex && self.validatedPageSections != nil && self.validatedPageRowIDs != nil) {
		return self.validatedPageSections;
	}
	id sectionsObject = nil;
	id rowsObject = nil;
	NSError *readError = nil;
	BOOL sectionsOK = [self.reportLayout objectAtIndex:pageIndex object:&sectionsObject error:&readError];
	NSError *rowsError = nil;
	BOOL rowsOK = sectionsOK && [self.reportIndexes objectAtIndex:pageIndex object:&rowsObject error:&rowsError];
	BOOL valid = sectionsOK && rowsOK &&
		[sectionsObject isKindOfClass:[NSArray class]] &&
		[rowsObject isKindOfClass:[NSArray class]] &&
		MADLayoutSectionsMatchRowIDs((NSArray *)sectionsObject, (NSArray *)rowsObject);
	NSError *underlying = nil;
	if (!valid) {
		underlying = readError ?: rowsError;
		if (underlying == nil && sectionsOK && rowsOK) {
			underlying = [self layoutErrorWithCode:MADLayoutRecordErrorStoreCoverage];
		} else if (underlying == nil) {
			underlying = [self layoutErrorWithCode:MADLayoutRecordErrorStoreRead];
		}
		NSError *recoveryError = nil;
		if (![self recoverDerivedLayoutFromFailureForPage:pageIndex underlyingError:underlying error:&recoveryError]) {
			NSError *failure = recoveryError ?: [self derivedLayoutCorruptionErrorWithPageIndex:pageIndex underlying:underlying];
			if (self.renderError == nil) self.renderError = failure;
			if (error != NULL) *error = failure;
			return nil;
		}
		// Read the rebuilt page once; no second recovery attempt is allowed.
		sectionsObject = nil;
		rowsObject = nil;
		readError = nil;
		rowsError = nil;
		sectionsOK = [self.reportLayout objectAtIndex:pageIndex object:&sectionsObject error:&readError];
		rowsOK = sectionsOK && [self.reportIndexes objectAtIndex:pageIndex object:&rowsObject error:&rowsError];
		if (!(sectionsOK && rowsOK &&
			  [sectionsObject isKindOfClass:[NSArray class]] &&
			  [rowsObject isKindOfClass:[NSArray class]] &&
			  MADLayoutSectionsMatchRowIDs((NSArray *)sectionsObject, (NSArray *)rowsObject))) {
			NSError *failure = [self derivedLayoutCorruptionErrorWithPageIndex:pageIndex
																		underlying:readError ?: rowsError ?: underlying];
			if (self.renderError == nil) self.renderError = failure;
			if (error != NULL) *error = failure;
			return nil;
		}
	}
	self.validatedPageIndex = pageIndex;
	self.validatedPageSections = (NSArray <MADSectionRepresentation *> *)sectionsObject;
	self.validatedPageRowIDs = (NSArray <NSNumber *> *)rowsObject;
	return self.validatedPageSections;
}

- (nullable NSArray <NSNumber *> *)validatedRowIDsForPage:(NSUInteger)pageIndex
													error:(NSError * _Nullable __autoreleasing *)error {
	if (error != NULL) *error = nil;
	NSError *verifiedRefusal = [self verifiedRenderRefusalError];
	if (verifiedRefusal != nil) {
		if (self.renderError == nil) self.renderError = verifiedRefusal;
		if (error != NULL) *error = verifiedRefusal;
		return nil;
	}
	if (self.reportLayout == nil || self.reportIndexes == nil) {
		if (error != NULL) *error = self.renderError ?: [self layoutErrorWithCode:MADLayoutRecordErrorStoreSchema];
		return nil;
	}
	if (pageIndex >= (NSUInteger)self.reportLayout.count) return nil;
	if (self.validatedPageIndex == pageIndex && self.validatedPageRowIDs != nil) {
		return self.validatedPageRowIDs;
	}
	if ([self validatedLayoutForPage:pageIndex error:error] == nil) return nil;
	return self.validatedPageRowIDs;
}

- (BOOL)loadFromCache:(CGSize)printableSize {
	self.didRefresh = NO;
	self.derivedLayoutRecoveryAttempted = NO;
	self.validatedPageIndex = NSUIntegerMax;
	self.validatedPageSections = nil;
	self.validatedPageRowIDs = nil;
	[self setLayoutSize: printableSize];
	[self beginVerifiedPassRecord];
	return [self loadLayoutAndIndexesFromCache];
}

#pragma mark -
#pragma mark Formatting

- (BOOL)needsFormat {
	id <MADReportFormatterDataSource> datasource = self.datasource;
	NSAssert(datasource != nil, @"We need a datatable way before here");
	BOOL didRefresh = self.didRefresh;
	BOOL cachesEmpty = (self.reportIndexes.count > 0 && self.reportLayout.count > 0) == NO;
	BOOL cacheMissing = ![datasource cacheExist];
	os_log_debug(OS_LOG_DEFAULT, "%s: didRefresh=%d cachesEmpty=%d cacheMissing=%d",
				 __PRETTY_FUNCTION__, didRefresh, cachesEmpty, cacheMissing);
	return didRefresh || cachesEmpty || cacheMissing;
}

- (nullable id)captureLiveRenderState {
	if (self.reportLayout == nil || self.reportLayout.count == 0) return nil;
	CGSize layoutSize = self.page.layoutSize;
	UIEdgeInsets margins = self.page.margins;
	id document = self.layout;
	if (document == nil) return nil;
	return @{
		@"document": document,
		@"overrideIdentifier": self.overrideIdentifier ?: [NSNull null],
		@"layoutSize": @[ @(layoutSize.width), @(layoutSize.height) ],
		@"margins": @[ @(margins.top), @(margins.left), @(margins.bottom), @(margins.right) ],
		@"didRefresh": @(self.didRefresh),
		@"renderError": self.renderError ?: [NSNull null],
	};
}

- (void)restoreLiveRenderState:(nullable id)state {
	if (![state isKindOfClass:[NSDictionary class]]) return;
	NSDictionary *values = (NSDictionary *)state;
	id document = values[@"document"];
	if (document == nil || self.layout != document) return;
	NSArray<NSNumber *> *sizeValues = values[@"layoutSize"];
	NSArray<NSNumber *> *marginValues = values[@"margins"];
	if (sizeValues.count < 2 || marginValues.count < 4) return;
	CGSize layoutSize = CGSizeMake(sizeValues[0].doubleValue, sizeValues[1].doubleValue);
	UIEdgeInsets margins = UIEdgeInsetsMake(marginValues[0].doubleValue, marginValues[1].doubleValue,
											marginValues[2].doubleValue, marginValues[3].doubleValue);
	id overrideValue = values[@"overrideIdentifier"];
	NSString *previousOverride = ([overrideValue isKindOfClass:[NSString class]]) ? overrideValue : nil;
	BOOL previousDidRefresh = [values[@"didRefresh"] boolValue];
	id errorValue = values[@"renderError"];
	NSError *previousError = [errorValue isKindOfClass:[NSError class]] ? errorValue : nil;

	// Release the preview scratch layout this export created, then restore the
	// document's own formatter options and reload its shared layout/index cache.
	[self discardScratchCaches];
	self.overrideIdentifier = previousOverride;
	self.page.layoutSize = layoutSize;
	self.page.margins = margins;
	self.didRefresh = NO;
	[self format:layoutSize contentChanged:NO];
	self.didRefresh = previousDidRefresh;
	if (self.renderError == nil) self.renderError = previousError;
}

- (void)format:(CGSize)printableSize {
	[self format:printableSize contentChanged:YES];
}

- (void)format:(CGSize)printableSize contentChanged:(BOOL)contextChanged {

	if (contextChanged == NO || self.needsFormat) {
		@synchronized(self) {
			self.derivedLayoutRecoveryAttempted = NO;
			self.validatedPageIndex = NSUIntegerMax;
			self.validatedPageSections = nil;
			self.validatedPageRowIDs = nil;
			// Pin this pass to one published generation before the page-index and
			// layout cache key, the group types or any row is read.  It is pinned
			// exactly once here; -formatDocument must not re-pin, or a refresh that
			// publishes between the two could pair one generation's cache key with
			// another's rows.  An export that already pinned a result (so its rows and
			// pages describe one generation) keeps that pin rather than re-pinning.
			id <MADDocumentRenderProtocol> layout = self.layout;
			BOOL explicitlyPinned = [layout respondsToSelector: @selector(isRenderResultExplicitlyPinned)] &&
									layout.isRenderResultExplicitlyPinned;
			if ([layout respondsToSelector: @selector(pinRenderResultToCurrentResult)] && !explicitlyPinned) {
				[layout pinRenderResultToCurrentResult];
			}
			[self setLayoutSize:printableSize];
			// Bind this pass to the verified operation (or ordinary rows) that
			// authorized it before the cache key, digest or pages are read.
			[self beginVerifiedPassRecord];
			if (![self loadLayoutAndIndexesFromCache]) {
				os_log_error(OS_LOG_DEFAULT, "%s: layout/index cache failed: %@", __PRETTY_FUNCTION__,
							 self.renderError.localizedDescription);
				return;
			}
			BOOL needsFormatNow = self.needsFormat;
			os_log_debug(OS_LOG_DEFAULT, "%s: contextChanged=%d needsFormatNow=%d -> %@",
						 __PRETTY_FUNCTION__, contextChanged, needsFormatNow,
						 needsFormatNow ? @"formatDocument" : @"SKIP (no format)");
			if (needsFormatNow) {
#if defined(MAD_TEST_HOOKS)
				MADLayoutTestTrace(@"build", self.layoutIdentityDigest ?: @"");
#endif
				// The build itself clears and replaces the cached pages inside one
				// publication transaction, so a failed or interrupted build leaves the
				// previous complete derived generation intact.
				[self formatDocument];
			} else {
				MAD_AGGREGATE_DIAG_INC(MADDiag_layout_skips);
#if defined(MAD_TEST_HOOKS)
				MADLayoutTestTrace(@"hit", self.layoutIdentityDigest ?: @"");
#endif
			}
		}
	} else {
		[self format:printableSize contentChanged:NO];
	}
}

- (MADSectionsLayout *)sections {
	if (_sections == nil) {
		id <MADDocumentRenderProtocol> layout = _layout;
		if (layout != nil) {
			int64_t queryIdentifier = [layout respondsToSelector: @selector(renderQueryIdentifier)] ? layout.renderQueryIdentifier : 0;
			RptqQuery *query = nil;
			if (queryIdentifier > 0) {
				query = (RptqQuery *)[layout.storeContext objectForEntity: NSStringFromClass([RptqQuery class])
																identifier: queryIdentifier];
			}
			if (queryIdentifier <= 0) {
				// A composed document's child layouts live on their own nodes; the
				// root's bands are the document's plus the root query's groups only.
				RptqDocument *model = layout.activeDocumentModel;
				RptqQuery *rootQuery = model.rootQuery ?: model.defaultDatabase.defaultQuery;
				if (rootQuery != nil) {
					query = rootQuery;
					queryIdentifier = rootQuery.identifier;
				}
			}
			MADDatabase *database = [self databaseForQuery: query] ?: layout.database;
			// The store context is the protocol's own (it used to be read through
			// -managedObjectContext, which only MADocument spells that way).
			_sections = [[MADSectionsLayout alloc] initWithManagedObjectContext: layout.storeContext
																 databaseClass: [database class]
															   queryIdentifier: queryIdentifier];
		}
	}
	return _sections;
}

- (void)formatDocument {

	MAD_AGGREGATE_DIAG_INC(MADDiag_layout_passes);
	os_log_debug(OS_LOG_DEFAULT, "%s: BEGIN", __PRETTY_FUNCTION__);
	id <MADDocumentRenderProtocol> layout = _layout;
	self.sections = nil;
	self.groupDataTypes = nil;

	// The generation is pinned once in -format:contentChanged: before the cache key
	// or group types are read; re-pinning here would let a refresh that publishes in
	// between change the rows under an already-written cache key.

	[layout resetSectionLayoutManagers];
	
	[self.machineState reset];
	self.machineState.cumulativePageHeight += self.page.margins.top;
	
	[self cleanupTemporaryIndexes];
	self.validatedPageIndex = NSUIntegerMax;
	self.validatedPageSections = nil;
	self.validatedPageRowIDs = nil;
	// The build transaction opens before any clear so a versioned layout store
	// replaces its complete publication atomically: a failure or interrupted
	// write rolls back and leaves the previous complete generation intact.
	[self.reportIndexes beginBulkInserts];
	[self.reportLayout beginBulkInserts];
	if (self.reportIndexes.bulkInsertError != nil || self.reportLayout.bulkInsertError != nil) {
		NSError *underlying = self.reportIndexes.bulkInsertError ?: self.reportLayout.bulkInsertError;
		[self.reportIndexes endBulkInserts];
		[self.reportLayout endBulkInserts];
		self.renderError = [self cacheInitializationErrorWithUnderlying:underlying];
		os_log_error(GetMadLog(), "%s: layout build could not begin: %@", __PRETTY_FUNCTION__,
					 self.renderError.localizedDescription);
		return;
	}
	// Clear any previously cached pages before the report header and page header
	// are laid out; clearing inside the detail walk would discard a page already
	// committed by a report-header page break.
	[self clearReportLayoutContainers];
	
	[self formatDocumentAddReportHeader];
	[self formatDocumentAddPageHeader];
	[self formatDocumentAddDetail];
	if (self.renderError == nil) {
		NSError *stickyFailure = [self verifiedRenderFailureFromDatasource];
		if (stickyFailure != nil) self.renderError = stickyFailure;
	}
	if (self.renderError != nil) {
		// The row walk failed partway: roll back the derived layout build so no
		// partial page set can be published or rendered as a complete report.
		[self.reportIndexes abortBulkInserts];
		[self.reportLayout abortBulkInserts];
		[self.reportIndexes endBulkInserts];
		[self.reportLayout endBulkInserts];
		[self cleanupTemporaryIndexes];
		os_log_error(GetMadLog(), "%s: layout build stopped: %@", __PRETTY_FUNCTION__,
					 self.renderError.localizedDescription);
		return;
	}
	[self formatDocumentAddReportFooter];
	
	NSArray <MADSectionRepresentation *> *tlfp = [[NSMutableArray alloc] initWithArray:self.pageLayoutTemporary];
	[self.reportLayout addObject:tlfp];
	
	NSArray <NSNumber *> *tdfp = [[NSArray alloc] initWithArray:self.pageIndexesTemporary];
	[self.reportIndexes addObject:tdfp];
	
	[self.reportLayout endBulkInserts];
	[self.reportIndexes endBulkInserts];

	[self cleanupTemporaryIndexes];
	NSError *writeError = self.reportIndexes.bulkInsertError ?: self.reportLayout.bulkInsertError;
	if (writeError != nil) {
		self.renderError = [self cacheInitializationErrorWithUnderlying:writeError];
		os_log_error(GetMadLog(), "%s: layout build failed: %@", __PRETTY_FUNCTION__,
					 self.renderError.localizedDescription);
		return;
	}
	self.derivedLayoutRevision++;
	os_log_debug(OS_LOG_DEFAULT, "%s: END pageCounter=%lu", __PRETTY_FUNCTION__,
				 (unsigned long)self.machineState.pageCounter);
}

//  The row loop, and where report groups are discovered.  Rows arrive already
//  sorted by the cache on the report's group keys.  For each row this builds
//  `keyValuesForComparson`, one raw cache value per query group in level order,
//  and compares each level once with `self.lastComparsonValues`, the previous
//  row's array, storing a changed flag per level:
//    - the footer walk consumes the flags deepest to shallowest, closing the
//      groups that ended at this row;
//    - the header walk consumes them shallowest to deepest, opening the groups
//      that start at this row.
//  The first row has no previous values: no footers, and every level opens.
//  Each level was once compared by each walk separately, twice per row; the
//  flags compare it once (see +compareValue:withValue:forDataType:).  The loop
//  can never see the last group end, so after it every level's footer is laid
//  out directly, with no further comparison.
//
//  `resultRow` is either a dictionary of the group keys plus MADIdentifierROWID
//  (the sqlite cache's enumerator, which only projects the key columns) or, when
//  the query has no groups, a bare row-id NSNumber from the rowid-only
//  enumerator; `rowIdOnly` caches which form this report uses.
- (void)formatDocumentAddDetail {
	_machineState.rowCounter = 0;
	
	BOOL firstRow = YES, rowIdOnly = YES, calculatedRowId = NO;
	
	id lastResultRow = nil;

	//  The per-level comparison types and comparators, resolved once per format;
	//  the row loop compares through the stored pointers.
	NSArray <NSNumber *> *groupDataTypes = self.groupDataTypes;

	NSEnumerator *enumeratorForReportData = [self.datasource enumeratorForReportData];
	NSArray *keyValuesForComparson;
	
	for (id resultRow in enumeratorForReportData) {
		
		// This `autoreleasepool` is important to prevent memory spike durning large page renders.
		//    The per-row key arrays, row values and string temporaries are autoreleased; the
		//    pool lets them go before the next row instead of retaining the whole report's
		//    transient objects until the loop finishes.
		@autoreleasepool {
#if defined(MAD_TEST_HOOKS)
			NSInteger testCancelAfter = MADLayoutTestCancelAfterRows();
			if (testCancelAfter >= 0 && (NSInteger)_machineState.rowCounter == testCancelAfter) {
				MADReportExportCancellation *token = [MADReportExportCancellation currentCancellation];
				if (token != nil) {
					[token cancel];
					self.renderError = [MADReportExportCancellation currentCancellationError];
					return;
				}
			}
#endif
			if (_machineState.rowCounter > 0 && (_machineState.rowCounter % 64) == 0 &&
				[MADReportExportCancellation isCurrentCancelled]) {
				self.renderError = [MADReportExportCancellation currentCancellationError];
				return;
			}
			
			//Get row id
			if (!calculatedRowId) {
				if ([resultRow isKindOfClass:[NSDictionary class]]) {
					rowIdOnly = NO;
				}
				calculatedRowId = YES;
			}
			
			self.machineState.detailRowIdLast = self.machineState.detailRowId;
			self.machineState.detailRowId = rowIdOnly ? ((NSNumber *)resultRow).unsignedIntegerValue :
			((NSNumber *)resultRow[MADIdentifierROWID]).unsignedIntegerValue;
			
			//Get row key values
			keyValuesForComparson = [self newObjectArrayKeyValuesForResultRow:resultRow];

			//  One changed flag per level; a level changes when its key differs from
			//  the previous row or an outer level changed.  The footer and header
			//  walks below both consume the same flags.
			//  NULL stays first-class: a NULL key sorts below every real one, so
			//  any non-equal NULL pair has changed.
			NSUInteger groupLevelCount = keyValuesForComparson.count;
			if (_changedLevelsCount != groupLevelCount) {
				free(_changedLevels);
				_changedLevels = groupLevelCount == 0 ? NULL : malloc(sizeof(uint8_t) * groupLevelCount);
				_changedLevelsCount = groupLevelCount;
			}

			BOOL firstRowNow = firstRow;
			if (firstRowNow) {
				firstRow = NO;
			} else {
				NSArray *lastValues = self.lastComparsonValues;
				// A change at an outer level ends every inner group and starts new
				// inner groups under the new parent, even when an inner key's raw
				// value repeats across that boundary.  Propagate the change
				// inward so both the footer and header walks close and reopen
				// every deeper level.
				BOOL parentChanged = NO;
				for (NSUInteger groupLevel = 0; groupLevel < groupLevelCount; groupLevel++) {
					id lastValue = lastValues[groupLevel];
					id currentValue = keyValuesForComparson[groupLevel];
					BOOL changed;
					if (parentChanged) {
						changed = YES;
					} else if (lastValue == [NSNull null]) {
						changed = currentValue != [NSNull null];
					} else if (currentValue == [NSNull null]) {
						changed = YES;
					} else {
						changed = _groupComparators[groupLevel](lastValue, currentValue, (MADDataType)groupDataTypes[groupLevel].shortValue) != NSOrderedSame;
					}
					_changedLevels[groupLevel] = changed;
					parentChanged = changed;
				}

				//Display new footers if needed.
				[self formatDocumentGroupFootersForChangedLevels: _changedLevels
															count: groupLevelCount];
			}

			//Display new group headers if needed.
			[self formatDocumentGroupHeadersForChangedLevels: _changedLevels
														count: groupLevelCount
													 firstRow: firstRowNow];
			
			[self formatDocumentAddHeightFromSection: self.sections.detail];
			
			MADSectionRepresentation *detail = [MADSectionRepresentation newSectionRepresentation: MADDocumentSectionTypeBody
																							  row: self.machineState.detailRowId];
			[self.pageLayoutTemporary addObject: detail];
			NSNumber *rowIDObject = @(self.machineState.detailRowId);
			[self.pageIndexesTemporary addObject: rowIDObject];
			[self formatDocumentAfterSection: self.sections.detail];
			
			self.lastComparsonValues = keyValuesForComparson;
			
			self.machineState.rowCounter++;
		}
		lastResultRow = resultRow;
	}
	MAD_AGGREGATE_DIAG_ADD(MADDiag_formatter_rows_scanned, _machineState.rowCounter);
	if ([MADReportExportCancellation isCurrentCancelled]) {
		self.renderError = [MADReportExportCancellation currentCancellationError];
		return;
	}
	if ([enumeratorForReportData respondsToSelector: @selector(error)]) {
		id value = [enumeratorForReportData valueForKey: @"error"];
		if ([value isKindOfClass: [NSError class]]) {
			NSError *readError = (NSError *)value;
			NSMutableDictionary *info = [NSMutableDictionary dictionary];
			info[NSLocalizedDescriptionKey] = NSLocalizedString(@"The report rows could not be read completely. Refresh the report to rebuild it.",
				@"Error when row enumeration fails while formatting a report.");
			if (readError.localizedDescription.length > 0) {
				info[NSLocalizedFailureReasonErrorKey] = readError.localizedDescription;
			}
			info[NSUnderlyingErrorKey] = readError;
			self.renderError = [NSError errorWithDomain: MADReportRenderErrorDomain
													code: MADReportRenderErrorRowReadFailed
												userInfo: info];
			id datasource = self.datasource;
			if ([datasource respondsToSelector: @selector(noteVerifiedRenderFailure:)]) {
				[(id<MADVerifiedRenderHostInspection>)datasource noteVerifiedRenderFailure:self.renderError];
			}
			os_log_error(GetMadLog(), "%s: row enumeration failed after %lu row(s): %@",
						 __PRETTY_FUNCTION__, (unsigned long)self.machineState.rowCounter, readError.localizedDescription);
			return;
		}
	}
	//Need to account for the last set of group footers.
	if (!lastResultRow) return;
	
	keyValuesForComparson = [self newObjectArrayKeyValuesForResultRow:lastResultRow];
	NSUInteger groupLevel = keyValuesForComparson.count;
	while (groupLevel >= 1) {
		MADSectionGroupLayout *section = self.sections.groupFooters[groupLevel - 1];
		[self formatDocumentAddHeightFromSection: section];
		[self layoutAddGroupFooterAtLevel:groupLevel-1 withRowId:self.machineState.detailRowId];//[self layoutAddGroupFooterAtLevel:groupLevel-1];
		[self formatDocumentAfterSection: section];
		groupLevel--;
	}
}

- (void)formatDocumentAddReportHeader {
	_machineState.cumulativePageHeight = _machineState.cumulativePageHeight + self.sections.reportHeader.displayHeight;
	[self layoutAddReportHeader];
	[self formatDocumentAfterSection: self.sections.reportHeader];
}

- (void)formatDocumentAddPageHeader {
	_machineState.cumulativePageHeight = _machineState.cumulativePageHeight + self.sections.pageHeader.displayHeight;
	[self layoutAddPageHeader];
	[self formatDocumentAfterSection: self.sections.pageHeader];
}

- (void)formatDocumentAddPageFooter {
	[self formatDocumentAddHeightFromSection:self.sections.pageFooter];
	[self layoutAddPageFooter];
}

- (void)formatDocumentAddReportFooter {
	[self formatDocumentAddHeightFromSection:self.sections.reportFooter];
	[self formatDocumentAddPageFooter];
	[self layoutAddReportFooter];
}

//  Close the groups that ended at this row.  The levels are walked deepest
//  first, so a footer is emitted inner before outer; each flag was set by the
//  row loop (key comparison or an outer-level change).  Called for every row
//  except the first (which has no previous values).
- (void)formatDocumentGroupFootersForChangedLevels:(const uint8_t *)changedLevels
											 count:(NSUInteger)levelCount {
	for (NSUInteger groupLevel = levelCount; groupLevel > 0; groupLevel--) {
		if (changedLevels[groupLevel - 1]) {
			MADSectionGroupLayout *section = self.sections.groupFooters[groupLevel - 1];
			[self formatDocumentAddHeightFromSection: section];
			[self layoutAddGroupFooterAtLevel:groupLevel - 1 withRowId:self.machineState.detailRowIdLast];//[self layoutAddGroupFooterAtLevel:groupLevel - 1];
			[self formatDocumentAfterSection: section];
		}
	}
}

//  Open the groups that start at this row.  The levels are walked shallowest
//  first, so a header is emitted outer before inner.  With no previous row every
//  level is new; otherwise a level is new when its flag is set.
- (void)formatDocumentGroupHeadersForChangedLevels:(const uint8_t *)changedLevels
											 count:(NSUInteger)levelCount
										  firstRow:(BOOL)firstRow {
	for (NSUInteger groupLevel = 0; groupLevel < levelCount; groupLevel++) {
		BOOL newHeader = firstRow || changedLevels[groupLevel];
		if (newHeader) {
			MADSectionGroupLayout *layout = self.sections.groupHeaders[groupLevel];
			[self formatDocumentAddHeightFromSection:layout];
			[self layoutAddGroupHeaderLevel:groupLevel];
			[self formatDocumentAfterSection: layout];
		}
	}
}


- (void)formatDocumentAddHeightFromSection:(__kindof MADSectionLayout *)section {
	[self formatDocumentAddPageBreakWithNextItemHeight: section.displayHeight];
	_machineState.cumulativePageHeight = _machineState.cumulativePageHeight + section.displayHeight;
}

// A band marked "Page Break After" ends its page once the band has been laid
// out, so the next band opens the following page with a page header.  A report
// header break is followed directly by formatDocumentAddPageHeader, so the
// break itself must not add the page header twice.
- (void)formatDocumentAfterSection:(__kindof MADSectionLayout *)section {
	if (section.producesFormFeed) {
		BOOL includePageHeader = section.type != MADDocumentSectionTypeReportHeader;
		[self formatDocumentForcePageBreakWithFooterHeight: self.sections.pageFooter.displayHeight
										includePageHeader: includePageHeader];
	}
}

- (BOOL)formatDocumentAddPageBreakWithNextItemHeight:(CGFloat)nextItemHeight {
	BOOL newPageCreated = NO;
	if (HeightWithNextItem(self.machineState.cumulativePageHeight,
						   nextItemHeight,
						   self.sections.pageFooter.displayHeight) > PrintableHeightForPage(self.page)) {
		
		newPageCreated = YES;
		[self formatDocumentForcePageBreakWithFooterHeight: self.sections.pageFooter.displayHeight];
	}
	
	return newPageCreated;
}

- (void)formatDocumentForcePageBreakWithFooterHeight:(CGFloat)footerHeight {
	[self formatDocumentForcePageBreakWithFooterHeight: footerHeight includePageHeader: YES];
}

- (void)formatDocumentForcePageBreakWithFooterHeight:(CGFloat)footerHeight
								   includePageHeader:(BOOL)includePageHeader {
	
	_machineState.cumulativePageHeight = _machineState.cumulativePageHeight + footerHeight;
	[self layoutAddPageFooter];
	
	id pageInfo = self.pageLayoutTemporary != nil ?
	[[NSMutableArray alloc] initWithArray: self.pageLayoutTemporary] :
	[[NSArray alloc] init];
	
	[self.reportLayout addObject:pageInfo];
	
	if (self.pageIndexesTemporary != nil) {
		// Snapshot the page's row membership; the mutable builder is reused for
		// the next page, so a committed page must never alias it.
		NSArray <NSNumber *> *pageIndexes = [self.pageIndexesTemporary copy];
		[self.reportIndexes addObject:pageIndexes];
	} else {
		NSArray *emptyArray = [[NSArray alloc] init];
		[self.reportIndexes addObject:emptyArray];
	}
	
	[self cleanupTemporaryIndexes];
	
	_machineState.pageCounter++;
	
	[[MADNotificationDidFormatPage sharedObject] reportFormatter: self
												   formattedPage: self.machineState.pageCounter];
	
	if (includePageHeader) {
		//Reset height of the page to zero plus the hight of the page header section
		_machineState.cumulativePageHeight = self.sections.pageHeader.displayHeight;
		[self layoutAddPageHeader];
	} else {
		_machineState.cumulativePageHeight = 0;
	}
}

- (void)layoutAddGroupHeaderLevel:(NSUInteger)groupLevel {
	MADSectionRepresentation *header = [MADSectionRepresentation newSectionRepresentation: MADDocumentSectionTypeGroupHeader
																			   groupLevel: groupLevel
																					  row: _machineState.detailRowId];
	if (groupLevel == self.numberOfGroups - 1) {
		self.machineState.groupCounter++;
	}
	[self.pageLayoutTemporary addObject: header];
}

- (void)layoutAddGroupFooterAtLevel:(NSUInteger)groupLevel withRowId:(NSUInteger)rowId { //- (void)layoutAddGroupFooterAtLevel:(NSUInteger)groupLevel {
	MADSectionRepresentation *footer = [MADSectionRepresentation newSectionRepresentation: MADDocumentSectionTypeGroupFooter
																			   groupLevel: groupLevel
																					  row: rowId];//row: _machineState.detailRowId];
	[self.pageLayoutTemporary addObject: footer];
}

- (void)layoutAddPageFooter {
	MADSectionRepresentation *footer = [MADSectionRepresentation newSectionRepresentation: MADDocumentSectionTypePageFooter
																					  row: _machineState.detailRowId];
	[self.pageLayoutTemporary addObject: footer];
}

- (void)layoutAddReportFooter {
	MADSectionRepresentation *footer = [MADSectionRepresentation newSectionRepresentation: MADDocumentSectionTypeReportFooter
																					  row: _machineState.detailRowId];
	[self.pageLayoutTemporary addObject: footer];
}

- (void)layoutAddReportHeader {
	MADSectionRepresentation *obj  = [MADSectionRepresentation newSectionRepresentation: MADDocumentSectionTypeReportHeader
																					row: _machineState.detailRowId];
	[self.pageLayoutTemporary addObject: obj];
}

- (void)layoutAddPageHeader {
	MADSectionRepresentation *obj = [MADSectionRepresentation newSectionRepresentation: MADDocumentSectionTypePageHeader
																				   row: _machineState.detailRowId];
	[self.pageLayoutTemporary addObject:  obj];
}

@end
