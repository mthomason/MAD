//
//  MADArrayCaching.h
//  MAD
//
//  Created by Michael Thomason on 7/4/14.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef MAD_MTArrayCached_h
#define MAD_MTArrayCached_h

#import <Foundation/NSEnumerator.h>
#import <Foundation/NSSet.h>
#import <Foundation/NSError.h>

#import <MADSqlite3/MADLayoutRecord.h>

@protocol MADCacheProtocol;

// The on-disk format of a .madac file: a single table named "ac" with an integer
// primary key "ci" (the element index) and a blob "ck" (the serialised element).
// Shared with MADArrayCachingEnumerator so the two stay on the same format.
NS_ASSUME_NONNULL_BEGIN
extern NSString * const MTArrayCachedTableName;
extern NSString * const MTArrayCachedColumnKey;
extern NSString * const MTArrayCachedColumnValue;
extern NSString * const MTArrayCachedExtension;

/// Default byte budget for the decoded-page LRU of a versioned layout record
/// cache.  Includes the estimated decoded arrays/objects and per-entry metadata.
FOUNDATION_EXPORT const NSUInteger MADArrayCachingDefaultDecodedByteBudget;
/// Estimated metadata bytes accounted per cached decoded page (key, container
/// bookkeeping and cost record).
FOUNDATION_EXPORT const NSUInteger MADArrayCachingMetadataBytesPerEntry;
NS_ASSUME_NONNULL_END

typedef NS_ENUM(int16_t, MADArrayCachingState) {
	MADArrayCachingStateUnknown = 0,
	MADArrayCachingStateInital = 2,
	MADArrayCachingStateLoading = 3,
	MADArrayCachingStateLoaded = 5,
	MADArrayCachingStateEmpty = 6,
};

static inline NSString * _Nonnull NSStringFromMADArrayCachingState(MADArrayCachingState);
static inline  NSString * _Nonnull NSStringFromMADArrayCachingState(MADArrayCachingState value) {
	switch (value) {
		case MADArrayCachingStateInital: return @"MADArrayCachingStateInital";
		case MADArrayCachingStateLoading: return @"MADArrayCachingStateLoading";
		case MADArrayCachingStateLoaded: return @"MADArrayCachingStateLoaded";
		case MADArrayCachingStateEmpty: return @"MADArrayCachingStateEmpty";
		case MADArrayCachingStateUnknown: default: return @"MADArrayCachingStateUnknown";
	}
}

@interface MADArrayCaching<ObjectType> : NSEnumerator<ObjectType>

	@property (nonatomic, readwrite, weak, nullable) id <MADCacheProtocol> cachedDelegate;
	@property (nonatomic, readonly, copy, nonnull) NSString * identifier;
	@property (readonly) NSUInteger count;
	@property (nonatomic, readonly, assign) MADArrayCachingState state;
	@property (readonly) BOOL isEmpty;

	- (instancetype _Nonnull)initWithIdentifier:(nonnull NSString *)identifier
								 cachedDelegate:(nonnull id <MADCacheProtocol>)cachedDelegate
										  types:(nonnull NSSet<Class> *)classes NS_DESIGNATED_INITIALIZER;

	/// Versioned derived-layout cache over the compact portable record format.
	/// The store lives in an isolated namespace (`<identifier>_v2_<digest>.madac`)
	/// so older readers never interpret these records as legacy archives.  Each
	/// complete build publishes one atomic replacement (page rows plus completion
	/// manifest); reads validate the manifest and page coverage at open and the
	/// full record (identity, length, checksum and fields) at access.  Decoded
	/// pages are held in a byte-bounded LRU scoped to this cache instance and
	/// generation.  `identityDigest` must be 64 lowercase hexadecimal characters.
	- (instancetype _Nonnull)initWithIdentifier:(nonnull NSString *)identifier
								 cachedDelegate:(nonnull id <MADCacheProtocol>)cachedDelegate
										  types:(nonnull NSSet<Class> *)classes
									 recordKind:(MADLayoutRecordKind)recordKind
								 identityDigest:(nonnull NSString *)identityDigest
							  decodedByteBudget:(NSUInteger)decodedByteBudget NS_DESIGNATED_INITIALIZER;
	- (instancetype _Nonnull)init NS_UNAVAILABLE;
	+ (instancetype _Nonnull)new NS_UNAVAILABLE;

	/// YES when this cache uses the versioned derived-layout record namespace.
	@property (readonly, nonatomic) BOOL usesLayoutRecords;
	/// The resolved on-disk `.madac` file URL.
	@property (readonly, nonatomic, copy, nullable) NSURL *storeURL;
	@property (readonly, nonatomic) MADLayoutRecordKind layoutRecordKind;
	@property (readonly, nonatomic, copy, nullable) NSString *layoutIdentityDigest;
	/// Byte budget for the decoded-page LRU.  Setting it evicts least-recently
	/// used pages until usage fits; 0 disables admission (pages are read and
	/// decoded per access without retention).
	@property (nonatomic) NSUInteger decodedByteBudget;
	/// Currently accounted decoded-page bytes (estimated decoded cost plus
	/// per-entry metadata), always <= decodedByteBudget.
	@property (readonly, nonatomic) NSUInteger decodedByteUsage;
	/// The write failure of the most recent bulk build, or nil.  Cleared by
	/// beginBulkInserts and set when a transaction, record encode/insert or
	/// manifest commit fails; a failed build rolls back and leaves the previous
	/// complete publication intact.
	@property (readonly, nonatomic, copy, nullable) NSError *bulkInsertError;

	/// Estimated accounted bytes for one decoded page of the given kind and
	/// element count (array container + decoded elements + LRU metadata).
	+ (NSUInteger)estimatedDecodedCostForKind:(MADLayoutRecordKind)kind elementCount:(NSUInteger)elementCount;

	/// Reads a decoded page, reporting a corrupt/unsupported record or a store
	/// read failure through @c error instead of returning a partial value.  An
	/// out-of-range index answers YES with a nil object (expected absence).
	- (BOOL)objectAtIndex:(NSUInteger)index
					object:(id _Nullable __autoreleasing * _Nullable)outObject
					 error:(NSError * _Nullable * _Nullable)error;

	/// Releases every decoded page held by this cache without touching disk.
	- (void)purgeDecodedCache;

	/// Opens/creates the backing `.madac` SQLite database and prepares its
	/// statements.  Returns NO and fills @c error (when supplied) if the
	/// database could not be opened, its schema could not be created, or a
	/// statement could not be prepared; the object is left uninitialized.
	- (BOOL)initializeDatabaseWithError:(NSError * _Nullable __autoreleasing *)error;
	- (void)finalizeDatabase;

	- (nullable ObjectType)objectAtIndex:(NSUInteger)index;
	- (void)addObject:(id _Nonnull)object;
	- (BOOL)removeAllObjects;

	- (void)beginBulkInserts;
	- (void)endBulkInserts;

	- (id _Nullable)objectAtIndexedSubscript:(NSUInteger)idx;

@end

#endif
