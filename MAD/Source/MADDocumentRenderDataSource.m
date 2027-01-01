//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADDocumentRenderDataSource.m
//  MAD
//
//  See MADDocumentRenderDataSource.h.  The bodies are MADocument's, moved: this is a
//  relocation, not a rewrite, so the app's pages read exactly what they read before.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADDocumentRenderDataSource.h"

#import "MADQuery+Extras.h"
#import "MADReportFormatter.h"
#import "MADSectionRepresentation.h"

#import <MADAPI/MADQuery.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADAggregateDiagnostics.h>
#import <MADFoundation/NSString+Comparison.h>
#import <MADFoundation/madlog.h>
#import <MADSqlite3/MADDataTableFast.h>
#import <MADSqlite3/MADArrayCaching.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>

#import <MADAPI/MADDatabase.h>
#import <Foundation/NSLock.h>
#include <math.h>
#import <MADAPI/MADAliases.h>
#import <MAD/MADParameters+QueryCacheAggregate.h>
#import <MAD/MADPublication.h>
#import <MAD/MADRefreshTelemetry.h>
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADVisiblePageAggregateScheduler.h>
#import <MAD/MADVerifiedResultDelivery.h>
#import "MADVerifiedRenderingInternal.h"

// The key range a group level covers: levels 0...n.  MADocument's file-static helper,
// moved with the reads that use it.
static inline NSRange MADRangeToGroup(int64_t groupNumber) {
	return NSMakeRange(0, (NSUInteger)groupNumber + 1);
}

NSString * const MADReportRenderErrorDomain = @"com.everydayapps.mad.render";
NSString * const MADReportRenderElementIdentifierErrorKey = @"MADReportRenderElementIdentifier";
NSString * const MADReportRenderPageIndexErrorKey = @"MADReportRenderPageIndex";
NSString * const MADReportRenderAggregateFunctionErrorKey = @"MADReportRenderAggregateFunction";
NSString * const MADReportRenderAggregateFieldErrorKey = @"MADReportRenderAggregateField";
NSString * const MADReportRenderOperationErrorKey = @"MADReportRenderOperation";
NSString * const MADReportRenderFieldKeyErrorKey = @"MADReportRenderFieldKey";

static NSString *MADRenderAggregateFunctionName(MTAggregateFunctionType functionType) {
	switch (functionType) {
		case MTAggregateFunctionTypeCount: return @"COUNT";
		case MTAggregateFunctionTypeFirst: return @"FIRST";
		case MTAggregateFunctionTypeLast: return @"LAST";
		case MTAggregateFunctionTypeMax: return @"MAX";
		case MTAggregateFunctionTypeMean: return @"AVG";
		case MTAggregateFunctionTypeMin: return @"MIN";
		case MTAggregateFunctionTypeSum: return @"SUM";
		default: return @"aggregate";
	}
}

static NSError *MADRenderDataError(NSString *fieldKey, NSError *underlying) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = NSLocalizedString(@"The report element's data could not be read.",
		@"Error when a report element's row or column value cannot be read.");
	if (underlying != nil) {
		NSString *reason = underlying.localizedDescription;
		if (reason.length == 0) reason = underlying.localizedFailureReason;
		if (reason.length > 0) info[NSLocalizedFailureReasonErrorKey] = reason;
		info[NSUnderlyingErrorKey] = underlying;
	} else {
		info[NSLocalizedFailureReasonErrorKey] = NSLocalizedString(@"No result table is available for the report.",
			@"Failure reason when a report has no result table.");
	}
	if (fieldKey.length > 0) info[MADReportRenderAggregateFieldErrorKey] = fieldKey;
	info[MADReportRenderOperationErrorKey] = @"data";
	return [NSError errorWithDomain:MADReportRenderErrorDomain
							   code:MADReportRenderErrorPageBuildFailed
						   userInfo:info];
}

static NSError *MADRenderAggregateError(NSInteger code,
										NSString *description,
										NSString *reason,
										NSString *fieldKey,
										MTAggregateFunctionType functionType,
										NSError *underlying,
										NSInteger underlyingUnrepresentableCode) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = description ?: NSLocalizedString(@"The aggregate could not be calculated.", @"Error when a report aggregate could not be calculated.");
	if (reason.length > 0) info[NSLocalizedFailureReasonErrorKey] = reason;
	if (fieldKey.length > 0) info[MADReportRenderAggregateFieldErrorKey] = fieldKey;
	info[MADReportRenderAggregateFunctionErrorKey] = MADRenderAggregateFunctionName(functionType);
	info[MADReportRenderOperationErrorKey] = @"aggregate";
	if (underlying != nil) info[NSUnderlyingErrorKey] = underlying;
	NSInteger effectiveCode = code;
	if (underlying != nil && underlyingUnrepresentableCode != 0 &&
		[underlying.domain isEqualToString:MADDatabaseSqlite3ErrorDomain] &&
		underlying.code == underlyingUnrepresentableCode) {
		effectiveCode = MADReportRenderErrorAggregateValueUnrepresentable;
	}
	return [NSError errorWithDomain:MADReportRenderErrorDomain code:effectiveCode userInfo:info];
}


static const NSUInteger MADRenderAggregateResultCacheCapacity = 256;

static id MADRenderCacheCopyValue(id value) {
	if (value == nil) return nil;
	if ([value isKindOfClass:[NSString class]] ||
		[value isKindOfClass:[NSNumber class]] ||
		[value isKindOfClass:[NSData class]]) {
		return [value copy];
	}
	if ([value isKindOfClass:[NSNull class]]) return [NSNull null];
	return value;
}

static MADDataType MADRenderColumnTypeForKey(MADDataTableFast *table, NSString *key) {
	if (key.length == 0 || table == nil) return MADDataTypeUnknown;
	MADDataColumn *direct = table.columns[key];
	if (direct != nil) return direct.type;
	for (MADDataColumn *column in table.columns.allValues) {
		if ([column.fieldName isEqualToString:key] ||
			[column.identifier isEqualToString:key]) {
			return column.type;
		}
	}
	return MADDataTypeUnknown;
}

// NSNumber's -stringValue keeps about 16 significant digits, so two distinct
// IEEE doubles whose values differ in the last bits collapse to the same string
// (1.0000000000000002 and 1.0000000000000004 both answer "1").  A floating
// group key must be rendered with a round-trip-representation spelling so the
// cache key distinguishes exactly what SQLite's "column = ?" distinguishes.
// NSDecimalNumber stays on its exact stringValue; integer NSNumber keeps its
// exact decimal spelling.  The SQL predicate for a floating/Number column binds
// the NSNumber itself (MADDatabaseDataBinding's double path), so this matches
// the equality the predicate actually evaluates.
static NSString *MADRenderNumericGroupValueText(NSNumber *number, MADDataType columnType) {
	if ([number isKindOfClass:[NSDecimalNumber class]]) {
		return number.stringValue;
	}
	const char *type = number.objCType;
	BOOL floating = type != NULL && (type[0] == 'f' || type[0] == 'd');
	if (floating && (columnType == MADDataTypeFloat || columnType == MADDataTypeDouble ||
					 columnType == MADDataTypeNumber)) {
		double value = number.doubleValue;
		if (!isfinite(value)) return number.stringValue;
		return [NSString stringWithFormat:@"%.17g", value];
	}
	return number.stringValue;
}

static id MADRenderNormalizeAggregateGroupValue(id value, MADDataType columnType) {
	if (value == nil || [value isKindOfClass:[NSNull class]]) return [NSNull null];
	if (columnType == MADDataTypeDecimal) {
		NSString *text = nil;
		if ([value isKindOfClass:[NSNumber class]]) {
			text = MADRenderNumericGroupValueText((NSNumber *)value, columnType);
		} else if ([value isKindOfClass:[NSString class]]) {
			text = (NSString *)value;
		}
		if (text.length > 0 && !MADDecimalStringIsNonFinite(text)) {
			NSString *canonical = MADDecimalCanonicalString(text);
			if (canonical != nil) return [canonical copy];
		}
		return MADRenderCacheCopyValue(value);
	}
	switch (columnType) {
		case MADDataTypeBit:
		case MADDataTypeInteger:
		case MADDataTypeShort:
		case MADDataTypeLong:
		case MADDataTypeLongLong:
		case MADDataTypeInt24:
		case MADDataTypeNumber:
		case MADDataTypeDouble:
		case MADDataTypeFloat:
		case MADDataTypeEnum: {
			if ([value isKindOfClass:[NSNumber class]]) {
				NSString *text = MADRenderNumericGroupValueText((NSNumber *)value, columnType);
				if (text.length > 0 && !MADDecimalStringIsNonFinite(text)) {
					NSString *canonical = MADDecimalCanonicalString(text);
					if (canonical != nil) return [canonical copy];
				}
			}
			return MADRenderCacheCopyValue(value);
		}
		default:
			break;
	}
	NSString *collation = [MADDatabaseSqlite3 collationForColumnType:columnType];
	if ([collation isEqualToString:@"COLLATE LSASC"] && [value isKindOfClass:[NSString class]]) {
		NSData *folded = MADStringOrderedFoldedUTF8Data((NSString *)value);
		if (folded != nil) return folded;
	}
	return MADRenderCacheCopyValue(value);
}

@interface MADRenderAggregateCacheKey : NSObject <NSCopying>
@property (nonatomic, copy, nullable) NSString *generationIdentifier;
@property (nonatomic, assign) uint64_t tableIdentity;
@property (nonatomic, assign) int64_t queryIdentifier;
@property (nonatomic, copy) NSString *columnKey;
@property (nonatomic, assign) int16_t columnType;
@property (nonatomic, assign) int16_t functionType;
@property (nonatomic, assign) int16_t groupByType;
@property (nonatomic, copy) NSArray *groupValues;
@property (nonatomic, copy) NSArray *groupColumnKeys;
@property (nonatomic, copy) NSArray *groupColumnTypes;
@property (nonatomic, assign) int64_t groupNumber;
@property (nonatomic, assign) NSUInteger pageIndex;
@property (nonatomic, copy) NSArray *pageRowIDs;
@property (nonatomic, copy) NSArray *sortKeys;
@property (nonatomic, copy) NSArray *sortAscending;
@property (nonatomic, copy) NSArray *sortColumnTypes;
@end

@implementation MADRenderAggregateCacheKey

- (instancetype)init {
	if (self = [super init]) {
		_columnKey = @"";
		_groupValues = @[];
		_groupColumnKeys = @[];
		_groupColumnTypes = @[];
		_pageRowIDs = @[];
		_sortKeys = @[];
		_sortAscending = @[];
		_sortColumnTypes = @[];
	}
	return self;
}

- (id)copyWithZone:(NSZone *)zone __unused {
	return self;
}

/// Report-scope results are the expensive whole-report aggregates (for example a
/// report-footer SUM over every row); the cache keeps them from being displaced by
/// bounded page/group entries while the render snapshot is resident.
- (BOOL)isReportScoped {
	return _groupByType == MTAggregateGroupByTypeReport;
}

static inline NSUInteger MADCachedKeyMix(NSUInteger hash, NSUInteger value) {
	return hash * 33u + value;
}

- (NSUInteger)hash {
	NSUInteger hash = 5381u;
	hash = MADCachedKeyMix(hash, _generationIdentifier.hash);
	hash = MADCachedKeyMix(hash, (NSUInteger)(_tableIdentity ^ (_tableIdentity >> 32)));
	hash = MADCachedKeyMix(hash, (NSUInteger)(_queryIdentifier ^ (_queryIdentifier >> 32)));
	hash = MADCachedKeyMix(hash, _columnKey.hash);
	hash = MADCachedKeyMix(hash, (NSUInteger)(uint16_t)_columnType);
	hash = MADCachedKeyMix(hash, (NSUInteger)(uint16_t)_functionType);
	hash = MADCachedKeyMix(hash, (NSUInteger)(uint16_t)_groupByType);
	hash = MADCachedKeyMix(hash, _groupValues.hash);
	hash = MADCachedKeyMix(hash, _groupColumnKeys.hash);
	hash = MADCachedKeyMix(hash, _groupColumnTypes.hash);
	hash = MADCachedKeyMix(hash, (NSUInteger)(_groupNumber ^ (_groupNumber >> 32)));
	hash = MADCachedKeyMix(hash, _pageIndex);
	hash = MADCachedKeyMix(hash, _pageRowIDs.hash);
	hash = MADCachedKeyMix(hash, _sortKeys.hash);
	hash = MADCachedKeyMix(hash, _sortAscending.hash);
	hash = MADCachedKeyMix(hash, _sortColumnTypes.hash);
	return hash;
}

- (BOOL)isEqual:(id)object {
	if (object == self) return YES;
	if (![object isKindOfClass:[MADRenderAggregateCacheKey class]]) return NO;
	MADRenderAggregateCacheKey *other = (MADRenderAggregateCacheKey *)object;
	if (_tableIdentity != other.tableIdentity ||
		_queryIdentifier != other.queryIdentifier ||
		_columnType != other.columnType ||
		_functionType != other.functionType ||
		_groupByType != other.groupByType ||
		_groupNumber != other.groupNumber ||
		_pageIndex != other.pageIndex) {
		return NO;
	}
	NSString *selfGeneration = _generationIdentifier;
	NSString *otherGeneration = other.generationIdentifier;
	BOOL sameGeneration = (selfGeneration == otherGeneration) ||
		(selfGeneration != nil && otherGeneration != nil &&
		 [selfGeneration isEqualToString:otherGeneration]);
	if (!sameGeneration) return NO;
	return (_columnKey == other.columnKey || [_columnKey isEqualToString:other.columnKey]) &&
		(_groupValues == other.groupValues || [_groupValues isEqualToArray:other.groupValues]) &&
		(_groupColumnKeys == other.groupColumnKeys || [_groupColumnKeys isEqualToArray:other.groupColumnKeys]) &&
		(_groupColumnTypes == other.groupColumnTypes || [_groupColumnTypes isEqualToArray:other.groupColumnTypes]) &&
		(_pageRowIDs == other.pageRowIDs || [_pageRowIDs isEqualToArray:other.pageRowIDs]) &&
		(_sortKeys == other.sortKeys || [_sortKeys isEqualToArray:other.sortKeys]) &&
		(_sortAscending == other.sortAscending || [_sortAscending isEqualToArray:other.sortAscending]) &&
		(_sortColumnTypes == other.sortColumnTypes || [_sortColumnTypes isEqualToArray:other.sortColumnTypes]);
}

@end

@interface MADRenderAggregateCacheEntry : NSObject
@property (nonatomic, strong) id<NSCopying> key;
@property (nonatomic, strong, nullable) id value;
@property (nonatomic, assign) BOOL reportScoped;
@end
@implementation MADRenderAggregateCacheEntry
@end

@interface MADRenderAggregateResultCache : NSObject {
	NSLock *_lock;
	NSMutableDictionary<id<NSCopying>, MADRenderAggregateCacheEntry *> *_entries;
	NSMutableArray<id<NSCopying>> *_order;
	NSMutableArray<id<NSCopying>> *_reportOrder;
	NSUInteger _capacity;
}
- (instancetype)initWithCapacity:(NSUInteger)capacity;
- (BOOL)lookupKey:(id<NSCopying>)key value:(id _Nullable * _Nullable)outValue;
- (void)storeKey:(id<NSCopying>)key value:(nullable id)value;
- (void)removeAllObjects;
- (NSUInteger)count;
@end

@implementation MADRenderAggregateResultCache

- (instancetype)initWithCapacity:(NSUInteger)capacity {
	if (self = [super init]) {
		_capacity = MAX(capacity, (NSUInteger)1);
		_lock = [[NSLock alloc] init];
		_entries = [[NSMutableDictionary alloc] initWithCapacity:_capacity];
		_order = [[NSMutableArray alloc] initWithCapacity:_capacity];
		_reportOrder = [[NSMutableArray alloc] initWithCapacity:MIN(_capacity, (NSUInteger)16)];
	}
	return self;
}

- (BOOL)lookupKey:(id<NSCopying>)key value:(id _Nullable __autoreleasing * _Nullable)outValue {
	MAD_AGGREGATE_DIAG_INC(MADDiag_cache_lookups);
	[_lock lock];
	MADRenderAggregateCacheEntry *entry = _entries[key];
	if (entry == nil) {
		MAD_AGGREGATE_DIAG_INC(MADDiag_cache_misses);
		[_lock unlock];
		return NO;
	}
	MAD_AGGREGATE_DIAG_INC(MADDiag_cache_hits);
	id storedKey = entry.key;
	NSMutableArray<id<NSCopying>> *order = entry.reportScoped ? _reportOrder : _order;
	[order removeObjectIdenticalTo:storedKey];
	[order addObject:storedKey];
	id value = entry.value;
	[_lock unlock];
	if (outValue != NULL) *outValue = value;
	return YES;
}

- (void)storeKey:(id<NSCopying>)key value:(nullable id)value {
	if (key == nil) return;
	id<NSCopying> copyKey = [key copyWithZone:NULL];
	[_lock lock];
	BOOL reportScoped = [(id)copyKey isKindOfClass:[MADRenderAggregateCacheKey class]] &&
		[(MADRenderAggregateCacheKey *)copyKey isReportScoped];
	MADRenderAggregateCacheEntry *existing = _entries[copyKey];
	if (existing != nil) {
		existing.value = value;
		NSMutableArray<id<NSCopying>> *order = existing.reportScoped ? _reportOrder : _order;
		[order removeObjectIdenticalTo:existing.key];
		[order addObject:existing.key];
		[_lock unlock];
		return;
	}
	// Evict the oldest non-report entry first, so report-scope totals stay
	// resident while page/group entries cycle; the total remains bounded by
	// _capacity and only report-scope entries are evicted when all slots are
	// report-scope.
	while (_entries.count >= _capacity) {
		NSMutableArray<id<NSCopying>> *victimOrder = _order.count > 0 ? _order : _reportOrder;
		id oldest = victimOrder.firstObject;
		if (oldest == nil) break;
		[victimOrder removeObjectAtIndex:0];
		[_entries removeObjectForKey:oldest];
		MAD_AGGREGATE_DIAG_INC(MADDiag_cache_evictions);
	}
	MADRenderAggregateCacheEntry *entry = [[MADRenderAggregateCacheEntry alloc] init];
	entry.key = copyKey;
	entry.value = value;
	entry.reportScoped = reportScoped;
	_entries[copyKey] = entry;
	[(reportScoped ? _reportOrder : _order) addObject:copyKey];
	MAD_AGGREGATE_DIAG_INC(MADDiag_cache_inserts);
	MAD_AGGREGATE_DIAG_MAX(MADDiag_cache_peak_entries, _entries.count);
	[_lock unlock];
}

- (void)removeAllObjects {
	[_lock lock];
	MAD_AGGREGATE_DIAG_INC(MADDiag_cache_clears);
	MAD_AGGREGATE_DIAG_ADD(MADDiag_cache_entries_at_clear, _entries.count);
	[_entries removeAllObjects];
	[_order removeAllObjects];
	[_reportOrder removeAllObjects];
	[_lock unlock];
}

- (NSUInteger)count {
	[_lock lock];
	NSUInteger count = _entries.count;
	[_lock unlock];
	return count;
}

@end

@interface MADDocumentRenderDataSource () <MADVerifiedRenderHostInspection, MADVerifiedRenderInstalling>
// YES when an export pinned a specific result with -pinResult:explicitly:YES.  The
// formatter's own -pinRenderResultToCurrentResult pins with explicitly:NO, so a
// format that follows an export leaves the export's generation in place rather than
// re-pinning to whatever the live current result is by then.
@property (nonatomic, readwrite) BOOL resultPinnedExplicitly;
@property (nonatomic, strong, nullable) MADPublicationPin *resultPublicationPin;
@property (nonatomic, copy, nullable) NSString *legacyProtectedIdentifier;
@property (nonatomic, weak, nullable) MADDataTableFast *knownColumnTable;
@property (nonatomic, assign) NSUInteger knownColumnCount;
@property (nonatomic, copy, nullable) NSSet<NSString *> *knownColumnIdentifiers;
@property (nonatomic, strong) MADRenderAggregateResultCache *aggregateResultCache;
@property (nonatomic, strong, nullable) id offlineWorkerSession;
@end

@protocol MADVisiblePageAggregateEligibility <NSObject>
@property (readonly, nonatomic) BOOL resultVerified;
@property (readonly, nonatomic) BOOL isCurrentResultStaleForQueryChange;
@property (readonly, nonatomic) BOOL hasUnsavedChanges;
@property (readonly, nonatomic, copy, nullable) NSURL *fileURL;
@end

/// Private offline worker: opens a separate read-only document for the same
/// saved generation, verifies the pinned generation identifier and evaluates
/// aggregates on its own table.  Never refreshes, acquires credentials or
/// touches the Viewer's renderer/UI.  One session is shared by the compute
/// blocks of one render data source and generation so a visible page with
/// several aggregates opens and prepares its private document once instead of
/// once per placement; the scheduler's single serial worker invokes the session
/// serially.  Returns copyable typed values or fills the aggregate error.
@interface MADOfflineAggregateWorkerSession : NSObject
@property (nonatomic, strong) NSURL *fileURL;
@property (nonatomic, copy) NSString *expectedGeneration;
@property (nonatomic, strong, nullable) MADHeadlessDocument *worker;
@property (nonatomic, strong, nullable) MADDataResult *workerResult;
- (instancetype)initWithFileURL:(NSURL *)fileURL expectedGeneration:(NSString *)expectedGeneration;
- (nullable MADResult *)evaluateColumnKey:(NSString *)columnKey
								 function:(MTAggregateFunctionType)function
								  groupBy:(MTAggregateGroupByType)groupBy
								groupKeys:(nullable NSArray *)groupKeys
								   rowIDs:(nullable NSArray *)rowIDs
									error:(NSError * _Nullable __autoreleasing *)error;
@end
@implementation MADOfflineAggregateWorkerSession
- (instancetype)initWithFileURL:(NSURL *)fileURL expectedGeneration:(NSString *)expectedGeneration {
	if (self = [super init]) {
		_fileURL = fileURL;
		_expectedGeneration = [expectedGeneration copy];
	}
	return self;
}
- (nullable MADResult *)evaluateColumnKey:(NSString *)columnKey
								 function:(MTAggregateFunctionType)function
								  groupBy:(MTAggregateGroupByType)groupBy
								groupKeys:(nullable NSArray *)groupKeys
								   rowIDs:(nullable NSArray *)rowIDs
									error:(NSError * _Nullable __autoreleasing *)error {
	NSString *functionName = MADRenderAggregateFunctionName(function);
	if (self.fileURL == nil || self.expectedGeneration.length == 0) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				NSLocalizedString(@"The aggregate could not be calculated.", @"Error when a report aggregate could not be calculated."),
				NSLocalizedString(@"No result generation was supplied.", @"Failure reason when the background aggregate worker has no pinned generation."),
				columnKey, function, nil, 0);
		}
		return nil;
	}
	if (self.worker == nil) {
		NSError *openError = nil;
		MADHeadlessDocument *worker = [MADHeadlessDocument documentWithContentsOfURL:self.fileURL error:&openError];
		if (worker == nil) {
			if (error != NULL) {
				*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
					NSLocalizedString(@"The aggregate could not be calculated.", @"Error when a report aggregate could not be calculated."),
					NSLocalizedString(@"The pinned report generation is no longer available.", @"Failure reason when the background aggregate worker cannot open the pinned result."),
					columnKey, function, openError, 0);
			}
			return nil;
		}
		id<MADDocumentRenderProtocol> renderWorker = (id<MADDocumentRenderProtocol>)worker;
		[renderWorker resetCache];
		[renderWorker prepareForQuery];
		MADDataResult *workerResult = renderWorker.currentResult;
		if (workerResult == nil || workerResult.identifier.length == 0 ||
			![workerResult.identifier isEqualToString:self.expectedGeneration]) {
			if (error != NULL) {
				*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
					NSLocalizedString(@"The aggregate could not be calculated.", @"Error when a report aggregate could not be calculated."),
					NSLocalizedString(@"The report generation could not be pinned for reading.", @"Failure reason when background aggregate generation identity differs."),
					columnKey, function, nil, 0);
			}
			return nil;
		}
		self.worker = worker;
		self.workerResult = workerResult;
	}
	id<MADDocumentRenderProtocol> renderWorker = (id<MADDocumentRenderProtocol>)self.worker;
	MADDataResult *workerResult = self.workerResult;
	if (renderWorker == nil || workerResult == nil ||
		![workerResult.identifier isEqualToString:self.expectedGeneration]) {
		self.worker = nil;
		self.workerResult = nil;
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				NSLocalizedString(@"The aggregate could not be calculated.", @"Error when a report aggregate could not be calculated."),
				NSLocalizedString(@"The report generation could not be pinned for reading.", @"Failure reason when background aggregate generation identity differs."),
				columnKey, function, nil, 0);
		}
		return nil;
	}
	[renderWorker pinRenderResult:workerResult];
	NSError *evaluationError = nil;
	NSArray *immutableGroupKeys = groupKeys != nil ? [groupKeys copy] : nil;
	NSArray *immutableRowIDs = rowIDs != nil ? [rowIDs copy] : nil;
	MADResult *value = nil;
	@try {
		value = [(id<MADPrintPageRendererDataSourceProtocol>)renderWorker dataForRows:immutableRowIDs
																			  column:columnKey
																			  groups:immutableGroupKeys
																			function:function
																			 groupBy:groupBy
																			   error:&evaluationError];
	} @catch (NSException *exception) {
		// Avoid @finally: Windows Clang 20.1.8 + GNUstep-2.2 + ARC crashes or
		// skips @finally cleanup.  Unpin in @catch and again after the block.
		[renderWorker unpinRenderResult];
		@throw;
	}
	[renderWorker unpinRenderResult];
	if (evaluationError != nil) {
		if (error != NULL) *error = evaluationError;
		return nil;
	}
	if (value == nil) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				[NSString stringWithFormat: NSLocalizedString(@"The aggregate %1$@ for field '%2$@' returned no row.", @"Error when an aggregate query completes without a row; %1$@ is the function name, %2$@ the field key."), functionName, columnKey],
				NSLocalizedString(@"The aggregate query produced no result row.", @"Failure reason when an aggregate query returns no row."),
				columnKey, function, nil, 0);
		}
		return nil;
	}
	return value;
}
@end

@implementation MADDocumentRenderDataSource {
	MADVerifiedRenderBinding *_verifiedRenderBinding;
	MADDataResult *_verifiedRenderResult;
	NSError *_verifiedRenderFailure;
	MADDataResult *_priorRenderResult;
	BOOL _priorRenderPinnedExplicitly;
	MADPublicationPin *_priorResultPublicationPin;
	NSString *_priorLegacyProtectedIdentifier;
}

- (nullable MADDataResult *)result {
	if (_verifiedRenderResult != nil) return _verifiedRenderResult;
	return _result;
}

- (BOOL)resultPinnedExplicitly {
	if (_verifiedRenderBinding != nil) return YES;
	return _resultPinnedExplicitly;
}

- (nullable MADVerifiedRenderBinding *)verifiedRenderBinding {
	return _verifiedRenderBinding;
}

- (nullable NSError *)verifiedRenderFailure {
	return _verifiedRenderFailure;
}

- (BOOL)verifiedStickyFailureWithError:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (_verifiedRenderBinding == nil || _verifiedRenderFailure == nil) return NO;
	if (error != NULL) *error = _verifiedRenderFailure;
	return YES;
}

- (void)recordVerifiedRenderFailure:(nullable NSError *)error {
	if (_verifiedRenderBinding != nil && error != nil && _verifiedRenderFailure == nil) {
		_verifiedRenderFailure = error;
	}
}

- (void)noteVerifiedRenderFailure:(NSError *)error {
	[self recordVerifiedRenderFailure:error];
}

- (BOOL)installVerifiedRenderResult:(MADDataResult *)result
							binding:(MADVerifiedRenderBinding *)binding
							  error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (result == nil || binding == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:MADReportRenderErrorDomain
										 code:MADReportRenderErrorPageBuildFailed
									 userInfo:@{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The report could not be rendered.", @"Error when a verified render binding is incomplete.") }];
		}
		return NO;
	}
	if (_verifiedRenderBinding != nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain:MADReportRenderErrorDomain
										 code:MADReportRenderErrorPageBuildFailed
									 userInfo:@{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The report could not be rendered.", @"Error when a verified render binding is already active.") }];
		}
		return NO;
	}
	_priorRenderResult = _result;
	_result = nil;
	_priorRenderPinnedExplicitly = _resultPinnedExplicitly;
	_resultPinnedExplicitly = NO;
	_priorResultPublicationPin = self.resultPublicationPin;
	self.resultPublicationPin = nil;
	_priorLegacyProtectedIdentifier = self.legacyProtectedIdentifier;
	self.legacyProtectedIdentifier = nil;
	_verifiedRenderBinding = binding;
	_verifiedRenderResult = result;
	_verifiedRenderFailure = nil;
	self.knownColumnTable = nil;
	self.knownColumnCount = 0;
	self.knownColumnIdentifiers = nil;
	[self clearAggregateResultCache];
	return YES;
}

- (void)uninstallVerifiedRenderResultForBinding:(MADVerifiedRenderBinding *)binding {
	if (binding == nil || _verifiedRenderBinding != binding) return;
	_verifiedRenderBinding = nil;
	_verifiedRenderResult = nil;
	_verifiedRenderFailure = nil;
	self.knownColumnTable = nil;
	self.knownColumnCount = 0;
	self.knownColumnIdentifiers = nil;
	[self clearAggregateResultCache];
	_result = _priorRenderResult;
	_priorRenderResult = nil;
	_resultPinnedExplicitly = _priorRenderPinnedExplicitly;
	MADPublicationPin *oldPin = self.resultPublicationPin;
	self.resultPublicationPin = _priorResultPublicationPin;
	_priorResultPublicationPin = nil;
	if (oldPin != nil) [oldPin releasePin];
	self.legacyProtectedIdentifier = _priorLegacyProtectedIdentifier;
	_priorLegacyProtectedIdentifier = nil;
}

- (instancetype)initWithDocument:(id <MADDocumentRenderProtocol>)document {
	if (self = [super init]) {
		_document = document;
		_aggregateResultCache = [[MADRenderAggregateResultCache alloc] initWithCapacity: MADRenderAggregateResultCacheCapacity];
		_scheduledAggregateRowThreshold = 10000;
	}
	return self;
}

- (void)clearAggregateResultCache {
	[_aggregateResultCache removeAllObjects];
}

- (void)releaseResultProtection {
	if (self.resultPublicationPin != nil) {
		[self.resultPublicationPin releasePin];
		self.resultPublicationPin = nil;
	}
	if (self.legacyProtectedIdentifier.length > 0) {
		MADRefreshReleaseProtectedGeneration(self.legacyProtectedIdentifier);
		self.legacyProtectedIdentifier = nil;
	}
}

- (void)dealloc {
	if (_priorResultPublicationPin != nil) {
		[_priorResultPublicationPin releasePin];
		_priorResultPublicationPin = nil;
	}
	if (_priorLegacyProtectedIdentifier.length > 0) {
		MADRefreshReleaseProtectedGeneration(_priorLegacyProtectedIdentifier);
		_priorLegacyProtectedIdentifier = nil;
	}
	[self releaseResultProtection];
}

- (void)pinResult:(MADDataResult *)result explicitly:(BOOL)explicitly {
	if (_verifiedRenderBinding != nil) return;
	[self clearAggregateResultCache];
	[self releaseResultProtection];
	self.result = nil;
	self.resultPinnedExplicitly = explicitly;
	if (result == nil) return;
	NSString *identifier = result.identifier;
	if (identifier.length == 0) {
		self.result = result;
		return;
	}
	NSURL *rowURL = result.rowDatabaseURL;
	NSURL *mapURL = result.columnMapURL;
	NSURL *cacheDirectory = rowURL.URLByDeletingLastPathComponent ?: mapURL.URLByDeletingLastPathComponent;
	if (!MADPublicationTokenIsUUID(identifier) || cacheDirectory == nil) {
		self.legacyProtectedIdentifier = identifier;
		MADRefreshRetainProtectedGeneration(identifier);
		self.result = result;
		return;
	}
	NSError *pinError = nil;
	MADPublicationPin *pin = [MADPublicationPin pinGeneration: identifier
											 inCacheDirectory: cacheDirectory
												alreadyLocked: NO
														error: &pinError];
	if (pin == nil) {
		// Fail closed: never render from an unpinned generation when the pin
		// marker cannot be created.  Marking the pin explicit prevents the
		// data source from falling back to the live document table.
		os_log_error(GetMadLog(), "%s: render result pin failed domain=%@ code=%ld diagnostic=%@ reason=%@",
			__PRETTY_FUNCTION__, pinError.domain ?: @"", (long)pinError.code,
			pinError.userInfo[@"MADQLDiagnosticCode"] ?: @"", pinError.userInfo[@"MADQLReason"] ?: @"");
		self.resultPinnedExplicitly = YES;
		return;
	}
	NSFileManager *fileManager = [NSFileManager defaultManager];
	for (NSURL *url in @[ rowURL ?: [NSNull null], mapURL ?: [NSNull null] ]) {
		if (![url isKindOfClass: [NSURL class]]) continue;
		BOOL isDirectory = NO;
		if (![fileManager fileExistsAtPath: ((NSURL *)url).path isDirectory: &isDirectory] || isDirectory) {
			[pin releasePin];
			self.resultPinnedExplicitly = YES;
			return;
		}
	}
	self.resultPublicationPin = pin;
	self.result = result;
	self.resultPinnedExplicitly = explicitly;
}

- (void)makePinImplicit {
	if (_verifiedRenderBinding != nil) return;
	self.resultPinnedExplicitly = NO;
}

- (void)clearImplicitPin {
	if (_verifiedRenderBinding != nil) return;
	if (!self.resultPinnedExplicitly) {
		[self clearAggregateResultCache];
		[self releaseResultProtection];
		self.result = nil;
	}
}

#pragma mark - MADPrintPageRendererDataSourceProtocol

- (MADDatabase *)database { return self.document.database; }

- (MADDataTableFast *)dataTable {
	if (_verifiedRenderResult != nil) return _verifiedRenderResult.dataTable;
	MADDataResult *result = self.result;
	// A pinned generation always reads its own table.  An explicit nil pin captured
	// a document with no published result and must stay empty rather than borrow a
	// generation published while the export runs.  Only the unpinned legacy path
	// falls back to the live document table.
	if (result != nil) return result.dataTable;
	if (self.resultPinnedExplicitly) return nil;
	return self.document.dataTable;
}

- (void)beginReadTransaction { [self.dataTable beginReadTransaction]; }
- (void)commitReadTransaction { [self.dataTable commitReadTransaction]; }

- (MADReportFormatter *)reportFormatter { return self.document.reportFormatter; }

// The protocol's formatter is readwrite; the document owns it, so a write here is a
// write there rather than a second place a formatter could live.
- (void)setReportFormatter:(MADReportFormatter *)reportFormatter {
	self.document.reportFormatter = reportFormatter;
}

- (BOOL)table:(MADDataTableFast *)table hasColumnKey:(nullable NSString *)columnKey {
	if (columnKey.length == 0 || table == nil) return NO;
	@synchronized (self) {
		NSUInteger columnCount = table.numberOfColumns;
		if (self.knownColumnIdentifiers != nil &&
			self.knownColumnTable == table &&
			self.knownColumnCount == columnCount) {
			return [self.knownColumnIdentifiers containsObject:columnKey];
		}
		NSMutableSet<NSString *> *keys = [NSMutableSet setWithCapacity:columnCount * 2];
		for (NSString *physicalKey in table.columnKeys) {
			MADDataColumn *column = table.columns[physicalKey];
			if (column.identifier.length > 0) [keys addObject:column.identifier];
			if (column.fieldName.length > 0) [keys addObject:column.fieldName];
		}
		self.knownColumnTable = table;
		self.knownColumnCount = columnCount;
		self.knownColumnIdentifiers = [keys copy];
		return [keys containsObject:columnKey];
	}
}

- (NSDictionary *)dataForRow:(NSUInteger)rowID
					  column:(NSString *)columnKey
					   error:(NSError * __autoreleasing *)error {
	MAD_AGGREGATE_DIAG_INC(MADDiag_cell_value_requests);
	if ([self verifiedStickyFailureWithError:error]) return nil;
	MADDataTableFast *table = self.dataTable;
	if (table == nil) {
		NSError *renderError = MADRenderDataError(columnKey, nil);
		[self recordVerifiedRenderFailure:renderError];
		if (error != NULL) *error = renderError;
		os_log_error(GetMadLog(), "%s Error: %@", __PRETTY_FUNCTION__, renderError);
		return nil;
	}
	// A column key that is not in this materialized generation is an absent
	// value (for example a label placed for a field the prior rows did not
	// project), not a datasource read failure.  A real failure (missing table,
	// SQL error, unrepresentable value) still propagates below.
	if (![self table:table hasColumnKey:columnKey]) {
		return nil;
	}
	NSError * errorQ = nil;
	NSDictionary *result = [table dataForRow:rowID column:columnKey error:&errorQ];
	if (errorQ != nil) {
		NSError *renderError = MADRenderDataError(columnKey, errorQ);
		[self recordVerifiedRenderFailure:renderError];
		if (error != NULL) *error = renderError;
		os_log_error(GetMadLog(), "%s Error: %@", __PRETTY_FUNCTION__, errorQ);
	}
	return errorQ != nil ? nil : result;
}

- (NSArray <NSString *> *)groupLevelKeyNames {
	MADDataTableFast *table = self.dataTable;
	NSMutableArray <NSString *> *groupKeys = [[NSMutableArray alloc] initWithCapacity:table.sortDescriptors.count];
	for (NSSortDescriptor *sortDescriptor in table.sortDescriptors) {
		NSString *key = sortDescriptor.key;
		if (key != nil) {
			[groupKeys addObject:key];
		}
	}
	return groupKeys;
}

- (NSArray <MADResult *> *)groupLevelKeys:(int64_t)rowID {
	if ([self verifiedStickyFailureWithError:NULL]) return @[];
	if (self.reportFormatter.numberOfGroups > 0) {
		NSError *error = nil;
		NSDictionary <NSString *, MADResult *> *row = [self.dataTable dataForRow: (NSUInteger)rowID error:&error];
		if (error != nil) {
			[self recordVerifiedRenderFailure:error];
			os_log_error(GetMadLog(), "%s Error: %@", __PRETTY_FUNCTION__, error);
		}
		return [self.reportFormatter newObjectArrayKeyValuesForResultRow: row];
	} else {
		return [[NSArray alloc] init];

	}
}

- (NSArray <MADResult *> *)groupKeys:(int64_t)rowID groupNumber:(int64_t)groupNumber {
	NSArray *groupKeys = nil;
	NSArray <MADResult *> *groupLevelKeys = [self groupLevelKeys:rowID];
	if (groupNumber < (int64_t)groupLevelKeys.count && groupNumber >= 0) {
		groupKeys = [groupLevelKeys subarrayWithRange:MADRangeToGroup(groupNumber)];
	}
	return groupKeys;
}

- (NSArray <__kindof NSDictionary *> *)dataForGroups:(NSArray *)groupKeys
											 groupID:(int64_t)groupID {
	NSError *error = nil;
	NSArray <__kindof NSDictionary *> *result = [self dataForGroups:groupKeys groupID:groupID error:&error];
	if (error != nil) {
		os_log_error(GetMadLog(), "%s Error: %@", __PRETTY_FUNCTION__, error);
	}
	return result ?: @[];
}

- (NSArray <__kindof NSDictionary *> *)dataForGroups:(NSArray *)groupKeys
											 groupID:(int64_t)groupID
											   error:(NSError * __autoreleasing *)error {
	MAD_AGGREGATE_DIAG_INC(MADDiag_inmemory_group_evaluations);
	if ([self verifiedStickyFailureWithError:error]) return nil;
	MADDataTableFast *table = self.dataTable;
	if (!table) {
		NSError *failure = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
			NSLocalizedString(@"The aggregate could not be calculated because the report has no result table.", @"Error when an aggregate is requested without a result table."),
			NSLocalizedString(@"No result table is available for the report.", @"Failure reason when a report has no result table."),
			nil, MTAggregateFunctionTypeUnknown, nil, 0);
		[self recordVerifiedRenderFailure:failure];
		if (error != NULL) *error = failure;
		return nil;
	}
	if (groupID < 0 || groupID >= (int64_t)groupKeys.count) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateDefinitionInvalid,
				NSLocalizedString(@"The aggregate could not read its group rows.", @"Error when the in-memory First/Last aggregate cannot read its group rows."),
				NSLocalizedString(@"The group's row identifiers are unavailable.", @"Failure reason when an aggregate is requested for a group that does not exist."),
				nil, MTAggregateFunctionTypeUnknown, nil, 0);
		}
		return nil;
	}
	NSArray *groupKeysInRange = [groupKeys subarrayWithRange: MADRangeToGroup(groupID)];
	NSError *queryError = nil;
	NSArray <__kindof NSDictionary *> *dataForGroup = [table objectsForGroupKeys:groupKeysInRange error:&queryError];
	if (queryError != nil) {
		MAD_AGGREGATE_DIAG_INC(MADDiag_aggregate_evaluation_failures);
		NSError *failure = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
			NSLocalizedString(@"The aggregate could not read its group rows.", @"Error when the in-memory First/Last aggregate cannot read its group rows."),
			queryError.localizedFailureReason ?: queryError.localizedDescription,
			nil, MTAggregateFunctionTypeUnknown, queryError, MADDatabaseSqlite3ErrorValueUnrepresentable);
		[self recordVerifiedRenderFailure:failure];
		if (error != NULL) *error = failure;
		return nil;
	}
	MAD_AGGREGATE_DIAG_ADD(MADDiag_inmemory_group_rows_materialized, dataForGroup.count);
	return dataForGroup;
}

- (NSArray <MADResult *> *)groupKeys:(int64_t)rowID
						 groupNumber:(int64_t)groupNumber
							   error:(NSError * __autoreleasing *)error {
	MAD_AGGREGATE_DIAG_INC(MADDiag_group_key_requests);
	if ([self verifiedStickyFailureWithError:error]) return nil;
	MADReportFormatter *formatter = self.reportFormatter;
	MADDataTableFast *table = self.dataTable;
	if (!table) {
		NSError *failure = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
			NSLocalizedString(@"The aggregate could not read its group keys because the report has no result table.", @"Error when group keys are requested without a result table."),
			NSLocalizedString(@"No result table is available for the report.", @"Failure reason when a report has no result table."),
			nil, MTAggregateFunctionTypeUnknown, nil, 0);
		[self recordVerifiedRenderFailure:failure];
		if (error != NULL) *error = failure;
		return nil;
	}
	if (formatter.numberOfGroups <= 0) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateDefinitionInvalid,
				NSLocalizedString(@"The aggregate could not read its group keys because the report has no groups.", @"Error when a section aggregate references group keys on a report with no query groups."),
				NSLocalizedString(@"No query groups are defined for the report.", @"Failure reason when no query groups exist for a section aggregate."),
				nil, MTAggregateFunctionTypeUnknown, nil, 0);
		}
		return nil;
	}
	NSError *rowError = nil;
	NSDictionary <NSString *, MADResult *> *row = [table dataForRow: (NSUInteger)rowID error:&rowError];
	if (rowError != nil) {
		NSError *failure = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
			NSLocalizedString(@"The aggregate could not read the row for its group keys.", @"Error when a group-key row cannot be read for an aggregate."),
			rowError.localizedFailureReason ?: rowError.localizedDescription,
			nil, MTAggregateFunctionTypeUnknown, rowError, MADDatabaseSqlite3ErrorValueUnrepresentable);
		[self recordVerifiedRenderFailure:failure];
		if (error != NULL) *error = failure;
		return nil;
	}
	NSArray <MADResult *> *groupLevelKeys = [formatter newObjectArrayKeyValuesForResultRow: row];
	if (groupNumber < 0 || groupNumber >= (int64_t)groupLevelKeys.count) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateDefinitionInvalid,
				NSLocalizedString(@"The aggregate could not read its group keys because its section group is unavailable.", @"Error when an aggregate references a group level that does not exist."),
				NSLocalizedString(@"The aggregate's group number is not present in the report.", @"Failure reason when an aggregate's section group number is out of range."),
				nil, MTAggregateFunctionTypeUnknown, nil, 0);
		}
		return nil;
	}
	return [groupLevelKeys subarrayWithRange:MADRangeToGroup(groupNumber)];
}

- (MADResult *)dataForRows:(NSArray *)rowIDs column:(NSString *)columnKey groups:(NSArray *)groupKeys
				  function:(MTAggregateFunctionType)function groupBy:(MTAggregateGroupByType)groupBy {
	NSError *error = nil;
	MADResult *result = [self dataForRows:rowIDs column:columnKey groups:groupKeys
								 function:function groupBy:groupBy error:&error];
	if (error != nil) {
		os_log_error(GetMadLog(), "[MADDocumentRenderDataSource dataForRows] Error: %@", error);
	}
	return result;
}


- (MADRenderAggregateCacheKey *)cacheKeyForColumnKey:(NSString *)columnKey
											function:(MTAggregateFunctionType)function
											   scope:(MTAggregateGroupByType)scope
										   groupKeys:(nullable NSArray *)groupKeys
										 groupNumber:(int64_t)groupNumber
											  rowIDs:(nullable NSArray *)rowIDs
										   pageIndex:(NSUInteger)pageIndex
									   sortSensitive:(BOOL)sortSensitive
											   table:(MADDataTableFast *)table {
	MADRenderAggregateCacheKey *key = [[MADRenderAggregateCacheKey alloc] init];
	id <MADDocumentRenderProtocol> document = self.document;
	MADDataResult *result = self.result;
	key.generationIdentifier = result.identifier;
	key.tableIdentity = (uint64_t)(uintptr_t)table;
	key.queryIdentifier = [document respondsToSelector:@selector(renderQueryIdentifier)]
		? document.renderQueryIdentifier : 0;
	key.columnKey = columnKey ?: @"";
	key.columnType = (int16_t)MADRenderColumnTypeForKey(table, key.columnKey);
	key.functionType = (int16_t)function;
	key.groupByType = (int16_t)scope;
	key.groupNumber = groupNumber;
	key.pageIndex = scope == MTAggregateGroupByTypePage ? pageIndex : 0;
	NSArray <NSSortDescriptor *> *sortDescriptors = table.sortDescriptors;
	NSUInteger groupCount = groupKeys.count;
	if (groupCount > 0) {
		NSMutableArray *values = [NSMutableArray arrayWithCapacity:groupCount];
		NSMutableArray *columns = [NSMutableArray arrayWithCapacity:groupCount];
		NSMutableArray *types = [NSMutableArray arrayWithCapacity:groupCount];
		for (NSUInteger level = 0; level < groupCount; level++) {
			NSString *columnKey = nil;
			MADDataType type = MADDataTypeUnknown;
			if (level < sortDescriptors.count) {
				columnKey = sortDescriptors[level].key;
				type = MADRenderColumnTypeForKey(table, columnKey);
			}
			// The predicate pairs groupKeys positionally with the table's sort
			// descriptors (MADDataTableFast -whereClauseForGroupKeys:), so the
			// column identity and its level order are part of the evaluated
			// membership, not just the key values and their types.  Without
			// this, changing a group field or reversing group levels can reuse a
			// result computed for a different row set.
			[columns addObject:columnKey ?: @""];
			[types addObject:@((int16_t)type)];
			id raw = level < groupKeys.count ? groupKeys[level] : [NSNull null];
			id normalized = MADRenderNormalizeAggregateGroupValue(raw, type);
			[values addObject:normalized ?: [NSNull null]];
		}
		key.groupValues = values;
		key.groupColumnKeys = columns;
		key.groupColumnTypes = types;
	}
	if (scope == MTAggregateGroupByTypePage) {
		NSArray *pageRows = rowIDs ?: @[];
		key.pageRowIDs = [NSArray arrayWithArray:pageRows];
	}
	if (sortSensitive) {
		NSMutableArray *sortKeys = [NSMutableArray arrayWithCapacity:sortDescriptors.count];
		NSMutableArray *ascending = [NSMutableArray arrayWithCapacity:sortDescriptors.count];
		NSMutableArray *sortTypes = [NSMutableArray arrayWithCapacity:sortDescriptors.count];
		for (NSSortDescriptor *descriptor in sortDescriptors) {
			NSString *sortKey = descriptor.key ?: @"";
			[sortKeys addObject:sortKey];
			[ascending addObject:@(descriptor.ascending)];
			[sortTypes addObject:@((int16_t)MADRenderColumnTypeForKey(table, sortKey))];
		}
		key.sortKeys = sortKeys;
		key.sortAscending = ascending;
		key.sortColumnTypes = sortTypes;
	}
	return key;
}

- (MADResult *)dataForRows:(NSArray *)rowIDs column:(NSString *)columnKey groups:(NSArray *)groupKeys
				  function:(MTAggregateFunctionType)function groupBy:(MTAggregateGroupByType)groupBy
					 error:(NSError * __autoreleasing *)error {
	MAD_AGGREGATE_DIAG_INC(MADAggregateDiagnosticSlot(MADDiag_request_report_sum,
		(int)groupBy, (int)function));
	NSString *functionName = MADRenderAggregateFunctionName(function);
	if ([self verifiedStickyFailureWithError:error]) return nil;
	MADDataTableFast *table = self.dataTable;
	if (!table) {
		NSError *failure = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
			[NSString stringWithFormat: NSLocalizedString(@"The aggregate %@ could not be calculated because the report has no result table.", @"Error when an aggregate is requested without a result table; %@ is the function name."), functionName],
			NSLocalizedString(@"No result table is available for the report.", @"Failure reason when a report has no result table."),
			columnKey, function, nil, 0);
		[self recordVerifiedRenderFailure:failure];
		if (error != NULL) *error = failure;
		return nil;
	}
	if (!columnKey || columnKey.length == 0) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateDefinitionInvalid,
				[NSString stringWithFormat: NSLocalizedString(@"The aggregate %@ has no field key.", @"Error when an aggregate element has no field key; %@ is the function name."), functionName],
				NSLocalizedString(@"The element does not name a result field.", @"Failure reason when an aggregate definition has no field key."),
				columnKey, function, nil, 0);
		}
		return nil;
	}
	if (groupBy == MTAggregateGroupByTypePage && rowIDs == nil) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				[NSString stringWithFormat: NSLocalizedString(@"The aggregate %1$@ for field '%2$@' has no page rows.", @"Error when a page aggregate has no row list; %1$@ is the function, %2$@ the field key."), functionName, columnKey],
				NSLocalizedString(@"The page's row identifiers are unavailable.", @"Failure reason when page aggregate row IDs are missing."),
				columnKey, function, nil, 0);
		}
		return nil;
	}
	if (groupBy == MTAggregateGroupByTypeSection && groupKeys.count == 0) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateDefinitionInvalid,
				[NSString stringWithFormat: NSLocalizedString(@"The aggregate %1$@ for field '%2$@' has no section group keys.", @"Error when a section aggregate has no group keys; %1$@ is the function, %2$@ the field key."), functionName, columnKey],
				NSLocalizedString(@"A section aggregate requires at least one group key so it cannot aggregate the entire report.", @"Failure reason when a section aggregate has no group scope."),
				columnKey, function, nil, 0);
		}
		return nil;
	}
	MADRenderAggregateCacheKey *cacheKey = [self cacheKeyForColumnKey:columnKey
		function:function
		scope:groupBy
		groupKeys:groupKeys
		groupNumber:0
		rowIDs:rowIDs
		pageIndex:0
		sortSensitive:(function == MTAggregateFunctionTypeFirst ||
					   function == MTAggregateFunctionTypeLast)
		table:table];
	id cachedValue = nil;
	if ([[self aggregateResultCache] lookupKey:cacheKey value:&cachedValue]) {
		return (MADResult *)cachedValue;
	}
	MADVisiblePageAggregateScheduler *scheduler = self.visiblePageAggregateScheduler;
	if (scheduler != nil &&
		groupBy != MTAggregateGroupByTypePage &&
		table.rowCounter >= self.scheduledAggregateRowThreshold) {
		id eligibilityObject = (id)self.document;
		BOOL eligible = NO;
		NSURL *documentURL = nil;
		if ([eligibilityObject respondsToSelector:@selector(resultVerified)] &&
			[eligibilityObject respondsToSelector:@selector(isCurrentResultStaleForQueryChange)] &&
			[eligibilityObject respondsToSelector:@selector(hasUnsavedChanges)] &&
			[eligibilityObject respondsToSelector:@selector(fileURL)]) {
			id<MADVisiblePageAggregateEligibility> eligibility = (id<MADVisiblePageAggregateEligibility>)eligibilityObject;
			eligible = eligibility.resultVerified && !eligibility.isCurrentResultStaleForQueryChange &&
				!eligibility.hasUnsavedChanges;
			documentURL = eligibility.fileURL;
		}
		MADDataResult *pinnedResult = self.result;
		NSString *expectedGeneration = pinnedResult.identifier;
		if (eligible && expectedGeneration.length > 0) {
			NSString *immutableColumnKey = [columnKey copy];
			NSArray *immutableGroupKeys = groupKeys != nil ? [groupKeys copy] : nil;
			NSArray *immutableRowIDs = rowIDs != nil ? [rowIDs copy] : nil;
			NSURL *immutableURL = [documentURL copy];
			MADOfflineAggregateWorkerSession *session = nil;
			@synchronized (self) {
				MADOfflineAggregateWorkerSession *existing = (MADOfflineAggregateWorkerSession *)self.offlineWorkerSession;
				if (existing == nil ||
					![[existing fileURL] isEqual:immutableURL] ||
					![[existing expectedGeneration] isEqualToString:expectedGeneration]) {
					existing = [[MADOfflineAggregateWorkerSession alloc] initWithFileURL:immutableURL
																		expectedGeneration:expectedGeneration];
					self.offlineWorkerSession = existing;
				}
				session = existing;
			}
			MADVisiblePageAggregateComputeBlock compute = ^id(NSError * _Nullable __autoreleasing *computeError) {
				return [session evaluateColumnKey:immutableColumnKey function:function groupBy:groupBy
									   groupKeys:immutableGroupKeys rowIDs:immutableRowIDs error:computeError];
			};
			id scheduledValue = nil;
			NSError *scheduledError = nil;
			MADVisiblePageAggregateStatus status = [scheduler requestValueForKey:cacheKey
																   computeBlock:compute
																	   outValue:&scheduledValue
																	   outError:&scheduledError];
			if (status == MADVisiblePageAggregateStatusReady) {
				[[self aggregateResultCache] storeKey:cacheKey value:(MADResult *)scheduledValue];
				return (MADResult *)scheduledValue;
			}
			if (status == MADVisiblePageAggregateStatusFailed) {
				if (error != NULL) *error = scheduledError;
				return nil;
			}
			if (status == MADVisiblePageAggregateStatusPending) {
				return (MADResult *)[MADVisiblePageAggregatePending pendingAggregate];
			}
		}
	}
	NSDictionary <NSNumber *, MADResult *> *parameters = [MADParameters paramatersAggregateByType: groupBy
																						 function: function
																						   rowids: rowIDs
																						groupKeys: groupKeys
																						 fieldKey: columnKey
																						dataTable: table];
	if (parameters == nil) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateDefinitionInvalid,
				[NSString stringWithFormat: NSLocalizedString(@"The aggregate %1$@ field '%2$@' could not be resolved in the result table.", @"Error when an aggregate references a field the result table does not contain; %1$@ is the function, %2$@ the field."), functionName, columnKey],
				NSLocalizedString(@"The aggregate field is not present in the result table.", @"Failure reason when an aggregate field cannot be resolved."),
				columnKey, function, nil, 0);
		}
		return nil;
	}
	__kindof MADQuery *query = [[MADQuery alloc] initWithQueryType: MADQueryTypeCacheAggregateFunction
															object: parameters];
	NSError *queryError = nil;
	MAD_AGGREGATE_DIAG_INC(MADAggregateDiagnosticSlot(MADDiag_evaluation_report_sum,
		(int)groupBy, (int)function));
	MADResult *result = [table runSelectQuery:query error:&queryError];
	if (queryError != nil) {
		MAD_AGGREGATE_DIAG_INC(MADDiag_aggregate_evaluation_failures);
		NSError *failure = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
			[NSString stringWithFormat: NSLocalizedString(@"The aggregate %1$@ for field '%2$@' could not be calculated.", @"Error when an aggregate calculation fails; %1$@ is the function name, %2$@ the field key."), functionName, columnKey],
			queryError.localizedFailureReason ?: queryError.localizedDescription,
			columnKey, function, queryError, MADDatabaseSqlite3ErrorValueUnrepresentable);
		[self recordVerifiedRenderFailure:failure];
		if (error != NULL) *error = failure;
		return nil;
	}
	if (result == nil) {
		MAD_AGGREGATE_DIAG_INC(MADDiag_aggregate_evaluation_failures);
		NSError *failure = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
			[NSString stringWithFormat: NSLocalizedString(@"The aggregate %1$@ for field '%2$@' returned no row.", @"Error when an aggregate query completes without a row; %1$@ is the function name, %2$@ the field key."), functionName, columnKey],
			NSLocalizedString(@"The aggregate query produced no result row.", @"Failure reason when an aggregate query returns no row."),
			columnKey, function, nil, 0);
		[self recordVerifiedRenderFailure:failure];
		if (error != NULL) *error = failure;
		return nil;
	}
	[[self aggregateResultCache] storeKey:cacheKey value:result];
	return result;
}


- (nullable __kindof NSObject <NSCopying, NSSecureCoding> *)firstLastAggregateValueForField:(NSString *)columnKey
	function:(MTAggregateFunctionType)function
	scope:(MTAggregateGroupByType)scope
	groupKeys:(nullable NSArray *)groupKeys
	groupNumber:(int64_t)groupNumber
	pageIndex:(NSUInteger)pageIndex
	error:(NSError * _Nullable __autoreleasing *)error {
	if ([self verifiedStickyFailureWithError:error]) return nil;
	if (function != MTAggregateFunctionTypeFirst && function != MTAggregateFunctionTypeLast) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateDefinitionInvalid,
				NSLocalizedString(@"The aggregate function is not supported for this calculation.", @"Error when an aggregate has an unsupported function."),
				NSLocalizedString(@"Only First and Last are evaluated from their scope's rows.", @"Failure reason when a non-First/Last aggregate reaches the in-memory path."),
				columnKey, function, nil, 0);
		}
		return nil;
	}
	MADDataTableFast *table = self.dataTable;
	if (table == nil) {
		MAD_AGGREGATE_DIAG_INC(MADDiag_aggregate_evaluation_failures);
		NSError *failure = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
			[NSString stringWithFormat: NSLocalizedString(@"The aggregate %@ could not read its scope's rows.", @"Error when an in-memory aggregate cannot read rows because the report has no result table; %@ is the function name."), MADRenderAggregateFunctionName(function)],
			NSLocalizedString(@"No result table is available for the report.", @"Failure reason when a report has no result table."),
			columnKey, function, nil, 0);
		[self recordVerifiedRenderFailure:failure];
		if (error != NULL) *error = failure;
		return nil;
	}
	NSArray *pageRowIDs = nil;
	if (scope == MTAggregateGroupByTypePage) {
		NSError *layoutError = nil;
		pageRowIDs = [self.reportFormatter validatedRowIDsForPage:pageIndex error:&layoutError];
		if (layoutError != nil) {
			MAD_AGGREGATE_DIAG_INC(MADDiag_aggregate_evaluation_failures);
			NSError *failure = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				[NSString stringWithFormat: NSLocalizedString(@"The aggregate %@ could not read its scope's rows.", @"Error when an in-memory aggregate cannot read rows because the page layout is invalid; %@ is the function name."), MADRenderAggregateFunctionName(function)],
				layoutError.localizedFailureReason ?: layoutError.localizedDescription,
				columnKey, function, layoutError, 0);
			[self recordVerifiedRenderFailure:failure];
			if (error != NULL) *error = failure;
			return nil;
		}
	}
	MADRenderAggregateCacheKey *cacheKey = [self cacheKeyForColumnKey:columnKey
		function:function
		scope:scope
		groupKeys:groupKeys
		groupNumber:groupNumber
		rowIDs:pageRowIDs
		pageIndex:pageIndex
		sortSensitive:YES
		table:table];
	id cachedValue = nil;
	if ([[self aggregateResultCache] lookupKey:cacheKey value:&cachedValue]) {
		return (__kindof NSObject <NSCopying, NSSecureCoding> *)cachedValue;
	}
	id value = nil;
	NSError *scopeError = nil;
	BOOL isFirst = function == MTAggregateFunctionTypeFirst;
	if (scope == MTAggregateGroupByTypeSection) {
		NSArray <__kindof NSDictionary *> *rows = [self dataForGroups:groupKeys groupID:groupNumber error:&scopeError];
		if (scopeError != nil) {
			if (error != NULL) *error = scopeError;
			return nil;
		}
		if (rows.count == 0) {
			value = @"";
		} else {
			NSDictionary *row = isFirst ? rows.firstObject : rows.lastObject;
			if ([row isKindOfClass:[NSDictionary class]]) value = row[columnKey];
		}
	} else if (scope == MTAggregateGroupByTypePage) {
		NSDictionary *row = isFirst
			? [self dataForRowPageFirst:pageIndex error:&scopeError]
			: [self dataForRowPageLast:pageIndex error:&scopeError];
		if (scopeError != nil) {
			if (error != NULL) *error = scopeError;
			return nil;
		}
		if ([row isKindOfClass:[NSDictionary class]]) value = row[columnKey];
	} else if (scope == MTAggregateGroupByTypeReport) {
		NSDictionary *row = isFirst
			? [self dataForRowReportFirst:&scopeError]
			: [self dataForRowReportLast:&scopeError];
		if (scopeError != nil) {
			if (error != NULL) *error = scopeError;
			return nil;
		}
		if ([row isKindOfClass:[NSDictionary class]]) value = row[columnKey];
	} else {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateDefinitionInvalid,
				NSLocalizedString(@"The aggregate could not read its scope's rows because the scope is unavailable.", @"Error when an aggregate's group-by scope is not one of report, page or group."),
				NSLocalizedString(@"The aggregate does not name a supported scope.", @"Failure reason when an aggregate group-by type is unknown."),
				columnKey, function, nil, 0);
		}
		return nil;
	}
	[[self aggregateResultCache] storeKey:cacheKey value:value];
	return (__kindof NSObject <NSCopying, NSSecureCoding> *)value;
}

- (NSUInteger)rowIDFirstOfReportWithError:(NSError * _Nullable __autoreleasing *)error {
	if ([self verifiedStickyFailureWithError:error]) return NSUIntegerMax;
	// Indexed read, not fast enumeration: MADArrayCaching is an NSEnumerator whose
	// cursor is not reset between enumerations, so a second `for … in` over the
	// same report would skip pages already visited (rowIDLastOfReport reads by
	// index for the same reason).
	MADReportFormatter *formatter = self.reportFormatter;
	NSUInteger pageCount = formatter.numberOfPages;
	for (NSUInteger pageIndex = 0; pageIndex < pageCount; pageIndex++) {
		NSArray<__kindof MADSectionRepresentation *> *pageLayout = [formatter validatedLayoutForPage:pageIndex error:error];
		if (pageLayout == nil) {
			if (error != NULL && *error == nil) {
				*error = [NSError errorWithDomain:MADReportRenderErrorDomain
											 code:MADReportRenderErrorDerivedLayoutCorrupt
										 userInfo:@{ NSLocalizedDescriptionKey:
					NSLocalizedString(@"The report could not be rendered.", @"Error when a report page layout cannot be read.") }];
			}
			if (error != NULL) [self recordVerifiedRenderFailure:*error];
			return NSUIntegerMax;
		}
		for (MADSectionRepresentation *pageSection in pageLayout) {
			if (pageSection.sectionType == MADDocumentSectionTypeBody) {
				return pageSection.detailRowId;
			}
		}
	}
	return NSUIntegerMax;
}

- (NSUInteger)rowIDFirstOfReport {
	NSError *error = nil;
	NSUInteger rowID = [self rowIDFirstOfReportWithError:&error];
	if (error != nil) os_log_error(GetMadLog(), "%s Error: %@", __PRETTY_FUNCTION__, error);
	return rowID;
}

- (NSUInteger)rowIDLastOfReportWithError:(NSError * _Nullable __autoreleasing *)error {
	if ([self verifiedStickyFailureWithError:error]) return NSUIntegerMax;
	NSUInteger rowID = NSUIntegerMax;
	MADDocumentSectionType sectionType;
	bool found = false;
	MADReportFormatter *formatter = self.reportFormatter;
	NSUInteger reportLayoutCount = formatter.numberOfPages;
	for (NSUInteger i = reportLayoutCount; i > 0; i--) {
		NSArray<__kindof MADSectionRepresentation *> *pageLayout = [formatter validatedLayoutForPage:i - 1 error:error];
		if (pageLayout == nil) {
			if (error != NULL && *error == nil) {
				*error = [NSError errorWithDomain:MADReportRenderErrorDomain
											 code:MADReportRenderErrorDerivedLayoutCorrupt
										 userInfo:@{ NSLocalizedDescriptionKey:
					NSLocalizedString(@"The report could not be rendered.", @"Error when a report page layout cannot be read.") }];
			}
			if (error != NULL) [self recordVerifiedRenderFailure:*error];
			return NSUIntegerMax;
		}
		NSEnumerator<MADSectionRepresentation *> *reverseObjectEnumerator = [pageLayout reverseObjectEnumerator];
		for (MADSectionRepresentation *pageSection in reverseObjectEnumerator) {
			sectionType = pageSection.sectionType;
			if (sectionType == MADDocumentSectionTypeBody) {
				rowID = pageSection.detailRowId;
				found = true;
				break;
			}
		}
		if (found) {
			break;
		}
	}
	return rowID;
}

- (NSUInteger)rowIDLastOfReport {
	NSError *error = nil;
	NSUInteger rowID = [self rowIDLastOfReportWithError:&error];
	if (error != nil) os_log_error(GetMadLog(), "%s Error: %@", __PRETTY_FUNCTION__, error);
	return rowID;
}

- (NSUInteger)rowIDFirstOfPage:(NSUInteger)page error:(NSError * _Nullable __autoreleasing *)error {
	if ([self verifiedStickyFailureWithError:error]) return NSUIntegerMax;
	NSUInteger rowID = NSUIntegerMax;
	MADDocumentSectionType section;
	NSArray <MADSectionRepresentation *> *pageLayout = [self.reportFormatter validatedLayoutForPage:page error:error];
	if (pageLayout == nil) {
		if (error != NULL) [self recordVerifiedRenderFailure:*error];
		return rowID;
	}
	for (MADSectionRepresentation *pageSection in pageLayout) {
		section = pageSection.sectionType;
		if (section == MADDocumentSectionTypeBody) {
			rowID = pageSection.detailRowId;
			break;
		}
	}
	return rowID;
}

- (NSUInteger)rowIDFirstOfPage:(NSUInteger)page {
	NSError *error = nil;
	NSUInteger rowID = [self rowIDFirstOfPage:page error:&error];
	if (error != nil) os_log_error(GetMadLog(), "%s Error: %@", __PRETTY_FUNCTION__, error);
	return rowID;
}

- (NSUInteger)rowIDLastOfPage:(NSUInteger)page error:(NSError * _Nullable __autoreleasing *)error {
	if ([self verifiedStickyFailureWithError:error]) return NSUIntegerMax;
	NSUInteger rowID = NSUIntegerMax;
	NSArray <MADSectionRepresentation *> *pageLayout = [self.reportFormatter validatedLayoutForPage:page error:error];
	if (pageLayout == nil) {
		if (error != NULL) [self recordVerifiedRenderFailure:*error];
		return rowID;
	}
	NSEnumerator <MADSectionRepresentation *> *enumerator = [pageLayout reverseObjectEnumerator];
	for (MADSectionRepresentation *pageSection in enumerator) {
		if (pageSection.sectionType == MADDocumentSectionTypeBody) {
			return pageSection.detailRowId;
		}
	}
	return rowID;
}

- (NSUInteger)rowIDLastOfPage:(NSUInteger)page {
	NSError *error = nil;
	NSUInteger rowID = [self rowIDLastOfPage:page error:&error];
	if (error != nil) os_log_error(GetMadLog(), "%s Error: %@", __PRETTY_FUNCTION__, error);
	return rowID;
}

- (NSDictionary *)dataForRowReportFirst {
	NSError *error = nil;
	NSDictionary *row = [self dataForRowReportFirst:&error];
	if (error != nil) os_log_error(GetMadLog(), "%s Error: %@", __PRETTY_FUNCTION__, error);
	return row;
}

- (NSDictionary *)dataForRowReportFirst:(NSError * __autoreleasing *)error {
	MAD_AGGREGATE_DIAG_INC(MADDiag_inmemory_report_first_evaluations);
	if ([self verifiedStickyFailureWithError:error]) return nil;
	MADDataTableFast *table = self.dataTable;
	if (table == nil) {
		NSError *failure = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
			NSLocalizedString(@"The FIRST aggregate could not read the first row of the report.", @"Error when an in-memory First aggregate cannot read the report row."),
			NSLocalizedString(@"No result table is available for the report.", @"Failure reason when a report has no result table."),
			nil, MTAggregateFunctionTypeFirst, nil, 0);
		[self recordVerifiedRenderFailure:failure];
		if (error != NULL) *error = failure;
		return nil;
	}
	NSError *layoutError = nil;
	NSUInteger firstRowID = [self rowIDFirstOfReportWithError:&layoutError];
	if (layoutError != nil) {
		NSError *failure = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
			NSLocalizedString(@"The FIRST aggregate could not read the first row of the report.", @"Error when an in-memory First aggregate cannot read the report row."),
			layoutError.localizedFailureReason ?: layoutError.localizedDescription,
			nil, MTAggregateFunctionTypeFirst, layoutError, MADDatabaseSqlite3ErrorValueUnrepresentable);
		[self recordVerifiedRenderFailure:failure];
		if (error != NULL) *error = failure;
		return nil;
	}
	if (firstRowID == NSUIntegerMax) return nil;
	NSError *rowError = nil;
	NSDictionary *row = [table dataForRow:firstRowID error:&rowError];
	if (rowError != nil) {
		NSError *failure = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
			NSLocalizedString(@"The FIRST aggregate could not read the first row of the report.", @"Error when an in-memory First aggregate cannot read the report row."),
			rowError.localizedFailureReason ?: rowError.localizedDescription,
			nil, MTAggregateFunctionTypeFirst, rowError, MADDatabaseSqlite3ErrorValueUnrepresentable);
		[self recordVerifiedRenderFailure:failure];
		if (error != NULL) *error = failure;
		return nil;
	}
	if (row == nil) {
		MAD_AGGREGATE_DIAG_INC(MADDiag_aggregate_evaluation_failures);
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				NSLocalizedString(@"The FIRST aggregate could not read the first row of the report.", @"Error when an in-memory First aggregate cannot read the report row."),
				nil, nil, MTAggregateFunctionTypeFirst, nil, 0);
		}
		return nil;
	}
	MAD_AGGREGATE_DIAG_INC(MADDiag_first_last_rows_fetched);
	return row;
}

- (NSDictionary *)dataForRowReportLast:(NSError * __autoreleasing *)error {
	MAD_AGGREGATE_DIAG_INC(MADDiag_inmemory_report_last_evaluations);
	if ([self verifiedStickyFailureWithError:error]) return nil;
	MADDataTableFast *table = self.dataTable;
	if (table == nil) {
		NSError *failure = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
			NSLocalizedString(@"The LAST aggregate could not read the last row of the report.", @"Error when an in-memory Last aggregate cannot read the report row."),
			NSLocalizedString(@"No result table is available for the report.", @"Failure reason when a report has no result table."),
			nil, MTAggregateFunctionTypeLast, nil, 0);
		[self recordVerifiedRenderFailure:failure];
		if (error != NULL) *error = failure;
		return nil;
	}
	NSError *layoutError = nil;
	NSUInteger lastRowID = [self rowIDLastOfReportWithError:&layoutError];
	if (layoutError != nil) {
		NSError *failure = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
			NSLocalizedString(@"The LAST aggregate could not read the last row of the report.", @"Error when an in-memory Last aggregate cannot read the report row."),
			layoutError.localizedFailureReason ?: layoutError.localizedDescription,
			nil, MTAggregateFunctionTypeLast, layoutError, MADDatabaseSqlite3ErrorValueUnrepresentable);
		[self recordVerifiedRenderFailure:failure];
		if (error != NULL) *error = failure;
		return nil;
	}
	if (lastRowID == NSUIntegerMax) return nil;
	NSError *rowError = nil;
	NSDictionary *row = [table dataForRow:lastRowID error:&rowError];
	if (rowError != nil) {
		NSError *failure = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
			NSLocalizedString(@"The LAST aggregate could not read the last row of the report.", @"Error when an in-memory Last aggregate cannot read the report row."),
			rowError.localizedFailureReason ?: rowError.localizedDescription,
			nil, MTAggregateFunctionTypeLast, rowError, MADDatabaseSqlite3ErrorValueUnrepresentable);
		[self recordVerifiedRenderFailure:failure];
		if (error != NULL) *error = failure;
		return nil;
	}
	if (row == nil) {
		MAD_AGGREGATE_DIAG_INC(MADDiag_aggregate_evaluation_failures);
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				NSLocalizedString(@"The LAST aggregate could not read the last row of the report.", @"Error when an in-memory Last aggregate cannot read the report row."),
				nil, nil, MTAggregateFunctionTypeLast, nil, 0);
		}
		return nil;
	}
	MAD_AGGREGATE_DIAG_INC(MADDiag_first_last_rows_fetched);
	return row;
}

- (NSDictionary *)dataForRowPageFirst:(NSUInteger)pageIndex {
	NSError *error = nil;
	NSDictionary *row = [self dataForRowPageFirst:pageIndex error:&error];
	if (error != nil) os_log_error(GetMadLog(), "%s Error: %@", __PRETTY_FUNCTION__, error);
	return row;
}

- (NSDictionary *)dataForRowPageFirst:(NSUInteger)pageIndex error:(NSError * __autoreleasing *)error {
	MAD_AGGREGATE_DIAG_INC(MADDiag_inmemory_page_first_evaluations);
	if ([self verifiedStickyFailureWithError:error]) return nil;
	MADDataTableFast *table = self.dataTable;
	if (table == nil) {
		NSError *failure = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
			NSLocalizedString(@"The FIRST aggregate could not read the first row of the page.", @"Error when an in-memory First aggregate cannot read the page row."),
			NSLocalizedString(@"No result table is available for the report.", @"Failure reason when a report has no result table."),
			nil, MTAggregateFunctionTypeFirst, nil, 0);
		[self recordVerifiedRenderFailure:failure];
		if (error != NULL) *error = failure;
		return nil;
	}
	NSError *layoutError = nil;
	NSUInteger firstRowid = [self rowIDFirstOfPage:pageIndex error:&layoutError];
	if (layoutError != nil) {
		NSError *failure = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
			NSLocalizedString(@"The FIRST aggregate could not read the first row of the page.", @"Error when an in-memory First aggregate cannot read the page row."),
			layoutError.localizedFailureReason ?: layoutError.localizedDescription,
			nil, MTAggregateFunctionTypeFirst, layoutError, MADDatabaseSqlite3ErrorValueUnrepresentable);
		[self recordVerifiedRenderFailure:failure];
		if (error != NULL) *error = failure;
		return nil;
	}
	if (firstRowid == NSUIntegerMax) return nil;
	NSError *rowError = nil;
	NSDictionary *row = [table dataForRow:firstRowid error:&rowError];
	if (rowError != nil) {
		NSError *failure = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
			NSLocalizedString(@"The FIRST aggregate could not read the first row of the page.", @"Error when an in-memory First aggregate cannot read the page row."),
			rowError.localizedFailureReason ?: rowError.localizedDescription,
			nil, MTAggregateFunctionTypeFirst, rowError, MADDatabaseSqlite3ErrorValueUnrepresentable);
		[self recordVerifiedRenderFailure:failure];
		if (error != NULL) *error = failure;
		return nil;
	}
	if (row == nil) {
		MAD_AGGREGATE_DIAG_INC(MADDiag_aggregate_evaluation_failures);
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				NSLocalizedString(@"The FIRST aggregate could not read the first row of the page.", @"Error when an in-memory First aggregate cannot read the page row."),
				nil, nil, MTAggregateFunctionTypeFirst, nil, 0);
		}
		return nil;
	}
	MAD_AGGREGATE_DIAG_INC(MADDiag_first_last_rows_fetched);
	return row;
}

- (NSDictionary *)dataForRowPageLast:(NSUInteger)pageIndex {
	NSError *error = nil;
	NSDictionary *row = [self dataForRowPageLast:pageIndex error:&error];
	if (error != nil) os_log_error(GetMadLog(), "%s Error: %@", __PRETTY_FUNCTION__, error);
	return row;
}

- (NSDictionary *)dataForRowPageLast:(NSUInteger)pageIndex error:(NSError * __autoreleasing *)error {
	MAD_AGGREGATE_DIAG_INC(MADDiag_inmemory_page_last_evaluations);
	if ([self verifiedStickyFailureWithError:error]) return nil;
	MADDataTableFast *table = self.dataTable;
	if (table == nil) {
		NSError *failure = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
			NSLocalizedString(@"The LAST aggregate could not read the last row of the page.", @"Error when an in-memory Last aggregate cannot read the page row."),
			NSLocalizedString(@"No result table is available for the report.", @"Failure reason when a report has no result table."),
			nil, MTAggregateFunctionTypeLast, nil, 0);
		[self recordVerifiedRenderFailure:failure];
		if (error != NULL) *error = failure;
		return nil;
	}
	NSError *layoutError = nil;
	NSUInteger lastRowid = [self rowIDLastOfPage:pageIndex error:&layoutError];
	if (layoutError != nil) {
		NSError *failure = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
			NSLocalizedString(@"The LAST aggregate could not read the last row of the page.", @"Error when an in-memory Last aggregate cannot read the page row."),
			layoutError.localizedFailureReason ?: layoutError.localizedDescription,
			nil, MTAggregateFunctionTypeLast, layoutError, MADDatabaseSqlite3ErrorValueUnrepresentable);
		[self recordVerifiedRenderFailure:failure];
		if (error != NULL) *error = failure;
		return nil;
	}
	if (lastRowid == NSUIntegerMax) return nil;
	NSError *rowError = nil;
	NSDictionary *row = [table dataForRow:lastRowid error:&rowError];
	if (rowError != nil) {
		NSError *failure = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
			NSLocalizedString(@"The LAST aggregate could not read the last row of the page.", @"Error when an in-memory Last aggregate cannot read the page row."),
			rowError.localizedFailureReason ?: rowError.localizedDescription,
			nil, MTAggregateFunctionTypeLast, rowError, MADDatabaseSqlite3ErrorValueUnrepresentable);
		[self recordVerifiedRenderFailure:failure];
		if (error != NULL) *error = failure;
		return nil;
	}
	if (row == nil) {
		MAD_AGGREGATE_DIAG_INC(MADDiag_aggregate_evaluation_failures);
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				NSLocalizedString(@"The LAST aggregate could not read the last row of the page.", @"Error when an in-memory Last aggregate cannot read the page row."),
				nil, nil, MTAggregateFunctionTypeLast, nil, 0);
		}
		return nil;
	}
	MAD_AGGREGATE_DIAG_INC(MADDiag_first_last_rows_fetched);
	return row;
}

- (NSArray <NSNumber *> *)rowIDsForPage:(NSUInteger)pageIndex {
	MAD_AGGREGATE_DIAG_INC(MADDiag_page_rowid_requests);
	if (_verifiedRenderBinding != nil && _verifiedRenderFailure != nil) return nil;
	return [self.reportFormatter rowIDsForPage:pageIndex];
}

- (void)updatePrintingReportFormatter {
	// The app's print dialog formatter.  There is no dialog here, and nothing that
	// prints asks this data source -- MADocument keeps its own implementation.
}

#pragma mark - MADReportFormatterDataSource

- (NSEnumerator *)enumeratorForReportData {
	if (_verifiedRenderBinding != nil && _verifiedRenderFailure != nil) return nil;
	return [self.dataTable enumeratorForKeyObjectsSorted];
}

- (BOOL)cacheExist {
	if (_verifiedRenderBinding != nil) return YES;
	NSString *path = self.document.urlDataTableCache.path;
	return [[NSFileManager defaultManager] fileExistsAtPath: path];
}

- (NSDictionary *)dataForRow:(NSUInteger)rowID {
	return [self dataForRow:rowID error:NULL];
}

- (NSDictionary *)dataForRow:(NSUInteger)rowID error:(NSError *__autoreleasing *)outError {
	MAD_AGGREGATE_DIAG_INC(MADDiag_row_dictionary_reads);
	if ([self verifiedStickyFailureWithError:outError]) return nil;
	NSError *error = nil;
	NSDictionary *result = [self.dataTable dataForRow:rowID error:&error];
	if (error != nil) {
		[self recordVerifiedRenderFailure:error];
		os_log_error(GetMadLog(), "%s Error: %@", __PRETTY_FUNCTION__, error);
		if (outError != NULL) {
			*outError = error;
		}
	}
	return result;
}

@end
