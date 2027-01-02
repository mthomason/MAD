//
//  MTTable.m
//  libMTDataStrutures
//
//  Created by Michael Thomason on 4/6/14.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADDataTable.h"
#import "MADPrivateStorage.h"

#import <Foundation/NSArray.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSError.h>
#import <Foundation/NSValue.h>
#import <Foundation/NSNull.h>
#import <Foundation/NSFileManager.h>
#import <Foundation/NSCoder.h>
#import <Foundation/NSData.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSException.h>
#import <Foundation/NSPathUtilities.h>
#import <Foundation/NSPropertyList.h>
#import <Foundation/NSStream.h>
#import <Foundation/NSURL.h>
#import <Foundation/NSEnumerator.h>
#import <MADFoundation/MADFileSystemPath.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADDataType.h>
#if __APPLE__
#import <TargetConditionals.h>
#endif
#import "madlog.h"

NSString * const MADDataTableErrorDomain = @"com.everydayapps.MADDataTableErrorDomain";

static NSError *MADDataTableInvalidColumnMapError(NSString *reason) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = NSLocalizedString(
		@"The saved result column metadata is invalid. Refresh the report to rebuild it.",
		@"Error when a saved result's column map fails logical validation.");
	if (reason.length > 0) info[NSLocalizedFailureReasonErrorKey] = reason;
	return [NSError errorWithDomain:MADDataTableErrorDomain code:-8 userInfo:info];
}

// Reads a metadata integer without lossy conversion.  Booleans, floats and
// non-numbers are refused so a malformed map cannot be coerced into a valid one.
static BOOL MADDataTableMetadataInteger(id value, long long *outValue) {
	if (![value isKindOfClass:[NSNumber class]] || MADNumberIsBoolean((NSNumber *)value)) return NO;
	const char *type = [(NSNumber *)value objCType];
	if (type == NULL) return NO;
	switch (type[0]) {
		case 'c': case 's': case 'i': case 'l': case 'q':
		case 'C': case 'S': case 'I': case 'L': case 'Q':
			if (outValue != NULL) *outValue = [(NSNumber *)value longLongValue];
			return YES;
		default:
			return NO;
	}
}

static BOOL MADDataTableLogicalTypeIsKnown(long long rawType) {
	if (rawType < MADDataTypeBit || rawType > MADDataTypeNull) return NO;
	return rawType != 4;	// the enum has no value 4
}

// Logical validation of one column map: identities and ordering, logical types,
// and declared numeric scale.  Physical SQLite inspection is a separate layer.
static BOOL MADDataTableValidateColumnMap(NSArray *columnKeysArray,
										  NSDictionary *columnsPlist,
										  NSError **outError) {
	if (columnKeysArray.count > 0 && columnsPlist.count != columnKeysArray.count) {
		if (outError) {
			*outError = MADDataTableInvalidColumnMapError(NSLocalizedString(
				@"The column map's column list and column metadata disagree.",
				@"Failure reason when a column map's key list and metadata dictionary have different sizes."));
		}
		return NO;
	}
	NSMutableSet<NSString *> *keys = [NSMutableSet setWithCapacity:columnKeysArray.count];
	for (id keyValue in columnKeysArray) {
		if (![keyValue isKindOfClass:[NSString class]] || ((NSString *)keyValue).length == 0) {
			if (outError) {
				*outError = MADDataTableInvalidColumnMapError(NSLocalizedString(
					@"The column map contains an empty or non-string column key.",
					@"Failure reason when a column map key is not a non-empty string."));
			}
			return NO;
		}
		if ([keys containsObject:keyValue]) {
			if (outError) {
				*outError = MADDataTableInvalidColumnMapError(NSLocalizedString(
					@"The column map lists the same column key more than once.",
					@"Failure reason when a column map repeats a physical column key."));
			}
			return NO;
		}
		[keys addObject:keyValue];
	}
	NSMutableSet<NSString *> *identifiers = [NSMutableSet setWithCapacity:columnKeysArray.count];
	for (NSString *key in columnKeysArray) {
		id columnValue = columnsPlist[key];
		if (![columnValue isKindOfClass:[NSDictionary class]]) {
			if (outError) {
				*outError = MADDataTableInvalidColumnMapError([NSString stringWithFormat:
					NSLocalizedString(@"The column map has no valid metadata for column '%@'.", @"Failure reason when a column key has no column metadata; %@ is the physical column key."),
					key]);
			}
			return NO;
		}
		NSDictionary *columnPlist = columnValue;
		id identifier = columnPlist[@"identifier"];
		if (![identifier isKindOfClass:[NSString class]] || ((NSString *)identifier).length == 0) {
			if (outError) {
				*outError = MADDataTableInvalidColumnMapError(NSLocalizedString(
					@"The column map contains a column without a valid identifier.",
					@"Failure reason when a column map entry has no non-empty identifier."));
			}
			return NO;
		}
		if ([identifiers containsObject:identifier]) {
			if (outError) {
				*outError = MADDataTableInvalidColumnMapError([NSString stringWithFormat:
					NSLocalizedString(@"The column map lists the column identifier '%@' more than once.", @"Failure reason when two result columns share one logical identifier; %@ is the identifier."),
					identifier]);
			}
			return NO;
		}
		[identifiers addObject:identifier];
		id fieldName = columnPlist[@"fieldName"];
		if (fieldName != nil && ![fieldName isKindOfClass:[NSString class]]) {
			if (outError) *outError = MADDataTableInvalidColumnMapError(NSLocalizedString(
				@"The column map contains a non-string field name.", @"Failure reason when a column map fieldName is not a string."));
			return NO;
		}
		id caption = columnPlist[@"caption"];
		if (caption != nil && ![caption isKindOfClass:[NSString class]]) {
			if (outError) *outError = MADDataTableInvalidColumnMapError(NSLocalizedString(
				@"The column map contains a non-string caption.", @"Failure reason when a column map caption is not a string."));
			return NO;
		}
		long long logicalType = 0;
		if (!MADDataTableMetadataInteger(columnPlist[@"type"], &logicalType) ||
			!MADDataTableLogicalTypeIsKnown(logicalType)) {
			if (outError) *outError = MADDataTableInvalidColumnMapError([NSString stringWithFormat:
				NSLocalizedString(@"The column map declares an unknown logical type for '%@'.", @"Failure reason when a column map's type is missing or not a known MADDataType; %@ is the column identifier."),
				identifier]);
			return NO;
		}
		id precisionValue = columnPlist[@"dataPercision"];
		if (precisionValue != nil) {
			long long precision = 0;
			BOOL numericType = (logicalType == MADDataTypeDecimal || logicalType == MADDataTypeNumber);
			if (!MADDataTableMetadataInteger(precisionValue, &precision) || precision < 0 ||
				(numericType && precision > 38) || precision > 2147483647LL) {
				if (outError) *outError = MADDataTableInvalidColumnMapError([NSString stringWithFormat:
					NSLocalizedString(@"The column map declares an invalid scale for '%@'.", @"Failure reason when a column map's declared precision/scale is not a valid non-negative integer; %@ is the column identifier."),
					identifier]);
				return NO;
			}
		}
		id nativeType = columnPlist[@"nativeType"];
		if (nativeType != nil) {
			long long native = 0;
			if (!MADDataTableMetadataInteger(nativeType, &native)) {
				if (outError) *outError = MADDataTableInvalidColumnMapError([NSString stringWithFormat:
					NSLocalizedString(@"The column map declares an invalid native type for '%@'.", @"Failure reason when a column map's nativeType is not an integer; %@ is the column identifier."),
					identifier]);
				return NO;
			}
		}
	}
	for (NSString *key in columnsPlist) {
		if (![keys containsObject:key]) {
			if (outError) *outError = MADDataTableInvalidColumnMapError(NSLocalizedString(
				@"The column map contains metadata for a column that is not in its column list.",
				@"Failure reason when a column metadata dictionary has an entry outside the ordered column keys."));
			return NO;
		}
	}
	return YES;
}

@implementation MADDataTable

#pragma mark - Initializers

- (instancetype)init {
	return [self initWithId:0 fromCache:NO];
}

- (instancetype)initWithId:(NSUInteger)objectId {
	return [self initWithId:objectId fromCache:YES];
}

- (instancetype)initWithId:(NSUInteger)objectId fromCache:(BOOL)fromCache {
	if (self = [super init]) {
		[self setupWithObjectId:objectId fromCache:fromCache];
	}
	return self;
}

- (instancetype)initWithNumberOfColumns:(NSUInteger)numberOfColumns {
	if (self = [super init]) {
		
		self.name = @"";
		
		NSMutableArray <NSString *> *columnKeys = [[NSMutableArray <NSString *> alloc] initWithCapacity:numberOfColumns];
		self.columnKeys = columnKeys;
		
		NSMutableDictionary <NSString *, MADDataColumn *> *columns = [[NSMutableDictionary <NSString *, MADDataColumn *> alloc] initWithCapacity:numberOfColumns];
		self.columns = columns;
		
		self.rowCounter = 0;
		
		NSMutableArray <NSSortDescriptor *> *sortDescriptors = [[NSMutableArray alloc] init];
		self.sortDescriptors = sortDescriptors;
		
	}
	return self;
}

#pragma mark - NSCoding

- (instancetype)initWithCoder:(NSCoder *)decoder {
	if (self = [super init]) {
	
		NSString *name = [decoder decodeObjectForKey: [MADDataTable keyName]];
		self.name = name;

		NSMutableArray <NSString *> *columnKeys =
			[decoder decodeObjectForKey: [MADDataTable keyColumnKeys]];
		self.columnKeys = columnKeys;
		
		NSMutableDictionary <NSString *, MADDataColumn *> *columns =
			[decoder decodeObjectForKey: [MADDataTable keyColumns]];
		self.columns = columns;
		
		NSNumber *rowCounterObject = [decoder decodeObjectForKey: [MADDataTable keyRowCounter]];
		self.rowCounter = rowCounterObject.unsignedIntegerValue;
		
		NSMutableArray *sortDescriptors = [decoder decodeObjectForKey:[MADDataTable keySortDescriptors]];
		self.sortDescriptors = sortDescriptors;
		
		NSNumber *objid = [decoder decodeObjectForKey:@"objid"];
		self.tag = objid.unsignedIntegerValue;
		
	}
	return self;
}

- (void)encodeWithCoder:(NSCoder *)encoder {
	NSNumber *tag = [[NSNumber alloc] initWithUnsignedInteger: _tag];
	NSNumber *rowCounter = [[NSNumber alloc] initWithUnsignedInteger: _rowCounter];
	[encoder encodeObject:  tag forKey: @"objid"];
	[encoder encodeObject: _sortDescriptors forKey: [MADDataTable keySortDescriptors]];
	[encoder encodeObject: _name forKey: [MADDataTable keyName]];
	[encoder encodeObject: _columnKeys forKey: [MADDataTable keyColumnKeys]];
	[encoder encodeObject: _columns forKey: [MADDataTable keyColumns]];
	[encoder encodeObject: rowCounter forKey: [MADDataTable keyRowCounter]];
}

#pragma mark - Setup

- (void)setupWithObjectId:(NSUInteger)objectId fromCache:(BOOL)fromCache {
	
	self.name = @"";
	
	NSMutableArray <NSString *> *columnKeys = [[NSMutableArray alloc] init];
	self.columnKeys = columnKeys;
	
	NSMutableArray <NSSortDescriptor *> *sortDescriptors = [[NSMutableArray alloc] init];
	self.sortDescriptors = sortDescriptors;
	
	self.rowCounter = 0;
	self.tag = objectId;

	NSMutableDictionary <__kindof NSString *, __kindof MADDataColumn *> *columns;
	columns = [[NSMutableDictionary <__kindof NSString *, __kindof MADDataColumn *> alloc] init];
	self.columns = columns;
	
}

#pragma mark - Caching

- (BOOL)loadFromCacheWithUrl:(nonnull NSURL *)url error:(NSError * _Nullable __autoreleasing * _Nullable)outError {
	if (!url) {
		NSDictionary *userInfo = @{NSLocalizedDescriptionKey: NSLocalizedString(@"URL is nil.", @"Error when a data-table file URL is missing."),
								   NSURLErrorKey: url ?: [NSNull null]};
		@throw [NSError errorWithDomain:NSStringFromClass([MADDataTable class])
								   code:-213
							   userInfo:userInfo];
	}
		
	NSString *path = url.path.copy;
	if (!path || !MADFileSystemPathExists(path, NULL)) {
		if (outError) {
			NSDictionary *userInfo = @{NSLocalizedDescriptionKey: NSLocalizedString(@"File does not exist.", @"Error when a data-table file is missing."),
									   NSURLErrorKey: url ?: [NSNull null]};
			*outError = [NSError errorWithDomain:NSStringFromClass([MADDataTable class])
											code:-215
										userInfo:userInfo];
		}
		return NO;
	}
	
	NSError *readError = nil;
	NSData *cacheData = MADFileSystemReadDataAtPath(path, &readError);
	if (cacheData == nil) {
		if (outError) {
			*outError = readError ?: [NSError errorWithDomain:MADDataTableErrorDomain
														 code:-2
													 userInfo:@{NSLocalizedDescriptionKey: NSLocalizedString(@"Failed to deserialize property list.", @"Error when a data-table property list cannot be read.")}];
		}
		MADLogError("Failed to read plist from cache at path: %@, error: %@", path, readError);
		return NO;
	}
	
	NSError *plistError = nil;
	NSDictionary *plist = [NSPropertyListSerialization propertyListWithData: cacheData
																	 options: NSPropertyListImmutable
																	  format: nil
																	   error: &plistError];
	if (plistError || ![plist isKindOfClass:[NSDictionary class]]) {
		if (outError) {
			*outError = [plistError copy] ?: [NSError errorWithDomain:MADDataTableErrorDomain
																 code:-2
															 userInfo:@{NSLocalizedDescriptionKey: NSLocalizedString(@"Failed to deserialize property list.", @"Error when a data-table property list cannot be read.")}];
		}
		MADLogError("Failed to deserialize plist from cache at path: %@, error: %@", path, plistError);
		return NO;
	}
	
	if (!plist) return NO;
	
	NSError *loadPlistError = nil;
	BOOL loadPlist = [self loadWithPlist:plist error:&loadPlistError];
	if (loadPlistError != nil) {
		if (outError) {
			*outError = [loadPlistError copy];
		}
		MADLogError("Plist: %@ Error: %@", plist, loadPlistError);
	}
	return loadPlist;
}

- (BOOL)cacheWithUrl:(nonnull NSURL *)url error:(NSError * _Nullable __autoreleasing * _Nullable)outError {
	if (!url) {
		NSDictionary *userInfo = @{NSLocalizedDescriptionKey: NSLocalizedString(@"URL is nil.", @"Error when a data-table file URL is missing."),
								   NSURLErrorKey: url ?: [NSNull null]};
		@throw [NSError errorWithDomain:NSStringFromClass([MADDataTable class])
								   code:-22
							   userInfo:userInfo];
	}
	
	NSDictionary *plist = [self copyPlist];
	NSError *error = NULL;
	NSData *cache = [NSPropertyListSerialization dataWithPropertyList: plist
															   format: NSPropertyListBinaryFormat_v1_0
															  options: 0
																error: &error];

	NSAssert(error == NULL, @"%s %@", __PRETTY_FUNCTION__, error);

	NSError *errorWriting = NULL;
	// Result column maps are managed cache artifacts: create them owner-private
	// atomically (the shared helper also applies the iOS file-protection class).
	BOOL success = [MADPrivateStorage writePrivateData: cache toURL: url error: &errorWriting];
	if (!success && outError != NULL && errorWriting != nil) {
		*outError = errorWriting;
	}

	NSAssert((!success || errorWriting == NULL), @"%s %@", __PRETTY_FUNCTION__, errorWriting);

	return success;
}

#pragma mark - Data Management

- (NSDictionary *)copyPlist {

	NSNumber *rowCounter = [[NSNumber alloc] initWithUnsignedInteger: _rowCounter];
	NSArray <NSString *> *columnKeys = [self.columnKeys copy];
	NSDictionary *columnsPlist = [self columnsPlist];
	NSString *name = [self.name copy];
	
	NSDictionary *results = @{
		[MADDataTable keyName]: name,
		[MADDataTable keyColumnKeys]: columnKeys,
		[MADDataTable keyColumns]: columnsPlist,
		[MADDataTable keyRowCounter]: rowCounter
	};
	
	return results;
}

- (BOOL)loadWithPlist:(nonnull NSDictionary *)plist error:(NSError * _Nullable __autoreleasing * _Nullable)outError {
	if (![plist isKindOfClass:[NSDictionary class]]) {
		if (outError) {
			*outError = [NSError errorWithDomain:MADDataTableErrorDomain
											code:-4
										userInfo:@{NSLocalizedDescriptionKey: NSLocalizedString(@"Invalid plist format.", @"Error when a data-table property list has the wrong format.")}];
		}
		return NO;
	}

	NSString *name = plist[[MADDataTable keyName]] ?: @"";
	self.name = [name copy];
	
	NSArray *columnKeysArray = plist[[MADDataTable keyColumnKeys]];
	if (![columnKeysArray isKindOfClass:[NSArray class]]) {
		if (outError) {
			*outError = [NSError errorWithDomain:MADDataTableErrorDomain
											code:-5
										userInfo:@{NSLocalizedDescriptionKey: NSLocalizedString(@"Missing or invalid column keys.", @"Error when a data-table property list has no usable column names.")}];
		}
		return NO;
	}
	NSMutableArray <__kindof NSString *> *columnKeys =
				[[NSMutableArray <__kindof NSString *> alloc] initWithArray: columnKeysArray
																  copyItems: YES];
	
	NSArray *sortDescriptorsArray = plist[[MADDataTable keySortDescriptors]];
	if ([sortDescriptorsArray isKindOfClass:[NSArray class]]) {
		NSMutableArray *sortDescriptors = [[NSMutableArray alloc] initWithArray: sortDescriptorsArray
																	  copyItems: YES];
		self.sortDescriptors = sortDescriptors;
	} else {
		NSMutableArray *a = [[NSMutableArray alloc] init];
		self.sortDescriptors = a;
	}

	
	NSDictionary *plistDataColumn = [plist objectForKey:NSStringFromSelector(@selector(columns))];
	if (![plistDataColumn isKindOfClass:[NSDictionary class]]) {
		if (outError) {
			*outError = [NSError errorWithDomain:MADDataTableErrorDomain
											code:-6
										userInfo:@{NSLocalizedDescriptionKey: NSLocalizedString(@"Missing or invalid column data.", @"Error when a data-table property list has no usable column data.")}];
		}
		return NO;
	}
	// Validate the recorded count as an exact unsigned integer before any state
	// is changed.  The old -unsignedIntegerValue conversion truncated fractional
	// and floating values, coerced booleans and missing keys to zero, and threw
	// on strings, arrays and dictionaries.
	NSUInteger recordedRowCount = 0;
	if (!MADNumberGetStrictUnsignedInteger(plist[[MADDataTable keyRowCounter]], &recordedRowCount)) {
		if (outError) {
			*outError = [NSError errorWithDomain:MADDataTableErrorDomain
											code:-7
										userInfo:@{NSLocalizedDescriptionKey: NSLocalizedString(@"The saved result row count could not be verified. Refresh the report to rebuild it.", @"Error when a data-table property list has an invalid recorded row count.")}];
		}
		return NO;
	}
		NSDictionary *columnsPlist = [[NSDictionary alloc] initWithDictionary: plistDataColumn
																copyItems: YES];
	NSError *mapError = nil;
	if (!MADDataTableValidateColumnMap(columnKeysArray, columnsPlist, &mapError)) {
		if (outError) *outError = mapError;
		return NO;
	}
	for (NSString *key in columnKeys) {
		NSDictionary *columnPlist = columnsPlist[key];
		if (![columnPlist isKindOfClass:[NSDictionary class]]) {
			MADLogError("Column plist for key %@ is invalid or missing", key);
			continue;
		}
		MADDataColumn *column = [[MADDataColumn alloc] initWithPlist: columnPlist];
		if (column) {
			self.columns[key] = column;
		} else {
			MADLogError("Failed to initialize column from plist for key %@", key);
		}
	}
	self.columnKeys = columnKeys;
	
	self.rowCounter = recordedRowCount;

	return YES;
}

- (NSDictionary *)columnsPlist {
	if (!self.columnKeys || !self.columns) {
		return @{};
	}
	NSMutableDictionary *columnsPlist = [NSMutableDictionary dictionaryWithCapacity:[self numberOfColumns]];
	for (NSString *key in self.columnKeys) {
		MADDataColumn *dataColumn = self.columns[key];
		if (dataColumn) {
			columnsPlist[key] = [dataColumn copyPlist];
		} else {
			NSLog(@"Warning: Missing column for key %@", key);
		}
	}
	return [columnsPlist copy];
}

- (NSEnumerator *)enumeratorForAllObjectsSortedRowIdOnly {
	NSAssert(NO, @"Not implemented: %s", __PRETTY_FUNCTION__);
	return nil;
}

- (NSArray <__kindof NSDictionary *> *)objectsForGroupKeys:(NSArray *)groupKeys {
	NSAssert(NO, @"Not implemented: %s", __PRETTY_FUNCTION__);
	return nil;
}

- (NSEnumerator *)enumeratorForAllObjectsSorted {
	NSAssert(NO, @"Not implemented: %s", __PRETTY_FUNCTION__);
	return nil;
}

- (NSDictionary *)dataForRow:(NSUInteger)cacheId error:(NSError * __autoreleasing *)error {
	NSAssert(NO, @"Not implemented: %s", __PRETTY_FUNCTION__);
	return nil;
}

- (NSEnumerator *)enumeratorForKeyObjectsSorted {
	NSAssert(NO, @"Not implemented: %s", __PRETTY_FUNCTION__);
	return nil;
}

- (NSString *)newFilenameMDCache {
	NSString *tag = [[NSString alloc] initWithFormat:@"%lu", (unsigned long)self.tag];
	NSString *result = [tag stringByAppendingPathExtension:@"mdcache"];
	return result;
}

#pragma mark Abstract row and column operations
// These must be overridden by a concrete storage subclass.  Previously each one
// failed silently -- -addRow:error: even returned true while discarding the row --
// so a subclass that forgot an override lost data with no sign of trouble.  The
// assertion turns that into a caught defect during development.  NSAssert compiles
// out of Release, so the return value below is what a shipping build will use.

- (void)addColumn:(MADDataColumn *)column {
	NSAssert(NO, @"%s must be overridden", __PRETTY_FUNCTION__);
}

- (bool)addRow:(NSArray *)row error:(NSError * __autoreleasing *)error {
	NSAssert(NO, @"%s must be overridden", __PRETTY_FUNCTION__);
	return false;
}

- (void)addRowWithDataForFieldKeys:(NSDictionary *)row {
	NSAssert(NO, @"%s must be overridden", __PRETTY_FUNCTION__);
}

- (void)sortUsingDescriptors:(NSArray *)sortDescriptors {
	NSAssert(NO, @"%s must be overridden", __PRETTY_FUNCTION__);
}

- (void)removeAllObjects {
	NSAssert(NO, @"%s must be overridden", __PRETTY_FUNCTION__);
}

- (id)objectAtRow:(NSUInteger)row column:(NSUInteger)column {
	NSAssert(NO, @"%s must be overridden", __PRETTY_FUNCTION__);
	return nil;
}

- (id)objectAtRow:(NSUInteger)row {
	NSAssert(NO, @"%s must be overridden", __PRETTY_FUNCTION__);
	return nil;
}

- (NSEnumerator *)columnsEnumerator {
	NSAssert(NO, @"%s must be overridden", __PRETTY_FUNCTION__);
	return nil;
}

- (NSEnumerator *)objectEnumerator {
	NSAssert(NO, @"%s must be overridden", __PRETTY_FUNCTION__);
	return nil;
}

// Optional hooks.  A no-op is the correct default for a subclass that does not
// need bulk-insert optimization, so these stay silent on purpose.
- (void)beginBulkInsert {}
- (void)endBulkInsert {}

// Empty-table answers.  These are truthful for a table with no rows and match what
// MADDataTableVirtual returns, so they are defaults rather than unimplemented stubs.

- (NSArray *)allObjects {
	NSArray *all = [[NSArray alloc] init];
	return all;
}

- (NSArray *)objectAtRow:(NSUInteger)row limit:(NSUInteger)limit { return @[]; }
- (NSUInteger)count { return 0; }
- (NSUInteger)numberOfColumns { return 0; }
- (NSUInteger)numberOfRows { return 0; }
- (NSUInteger)countByEnumeratingWithState:(NSFastEnumerationState *)state
								  objects:(__unsafe_unretained id [])buffer
									count:(NSUInteger)len {
	return 0;
}

+ (NSString *)keyName { return NSStringFromSelector(@selector(name)); }
+ (NSString *)keyColumnKeys { return NSStringFromSelector(@selector(columnKeys)); }
+ (NSString *)keyColumns { return NSStringFromSelector(@selector(columns)); }
+ (NSString *)keyRowCounter { return NSStringFromSelector(@selector(rowCounter)); }
+ (NSString *)keySortDescriptors { return NSStringFromSelector(@selector(sortDescriptors)); }

@end
