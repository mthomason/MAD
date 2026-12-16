//
//  MADStore.h
//  MAD
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  The portable store: the document definition kept in a SQLite schema of our own
//  instead of a Core Data store.  Nothing here imports Core Data.
//
//  Reading comes in three shapes.  -objectForEntity:identifier: is the fetch the
//  code does most -- one row by its identifier.  -objectsForEntity: is every row of
//  one entity, flat.  -graphForPart: is a whole part of the document with its edges
//  wired up, which is the granularity the app loads at: the schema part when a
//  connection needs it, the query part in MAD Query, the layout part in MAD
//  Designer.  -graphForEntityNames: and -allObjectsWithError: are the same wiring
//  for a caller that names its own set.
//
//  Writing is per object or per graph.  -writeGraph:replacingAll:error: is the save
//  path: it assigns surrogates where the model has no identifier, writes every row,
//  orders the four ordered to-many relationships by their parent's edge order, and
//  rebuilds the many-to-many join table.
//

#ifndef MAD_MADStore_h
#define MAD_MADStore_h

#import <Foundation/Foundation.h>
#import <MAD/MADStoreSchema.h>
#import <MAD/MADStoreObject.h>
#import <MAD/MADStoreGraph.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const MADStoreErrorDomain;

typedef NS_ENUM(NSInteger, MADStoreErrorCode) {
	MADStoreErrorNotOpen = 1,
	MADStoreErrorSQLite,
	MADStoreErrorUnknownEntity,
	MADStoreErrorUnknownAttribute,
	MADStoreErrorUnwritableAttribute,
	MADStoreErrorUnsupportedVersion,
	MADStoreErrorInvalidMADQLDefinition,
};

/// A block that receives the raw SQLite handle of the store for extension
/// read/write work.  The MADQL persistence module casts it to `sqlite3 *`.
typedef BOOL (^MADStoreExtensionBlock)(void * _Nullable database,
									  NSError * _Nullable * _Nullable error);

@interface MADStore : NSObject

+ (instancetype)storeWithURL:(NSURL *)url;
- (instancetype)initWithURL:(NSURL *)url NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

@property (nonatomic, copy, readonly) NSURL *url;
@property (nonatomic, assign, readonly, getter=isOpen) BOOL open;
@property (nonatomic, strong, readonly) MADStoreSchema *schema;
/// The revision this store currently carries (its PRAGMA user_version).  It is
/// MADStoreCurrentVersion for an ordinary report, MADStoreCompositionVersion for
/// a composed one and MADStoreMADQLVersion for a document carrying a MADQL
/// definition.
@property (nonatomic, assign, readonly) NSInteger storeVersion;

/// YES when the store carries the revision-5 MADQL definition extension (its
/// open-time marker/version validation has already passed).
@property (nonatomic, assign, readonly, getter=isMADQLStore) BOOL madqlStore;

/// YES when the revision-5 definition uses MADQL language version 2 (set
/// operations, scalar functions, CAST, remainder); archives declare the
/// `madql-extended` capability in that case.
@property (nonatomic, assign, readonly, getter=isMADQLExtendedStore) BOOL madqlExtendedStore;

/// Verifies an existing revision-5 MADQL store.  A legacy store cannot be
/// stamped revision 5 without a program marker (which would be unreadable on
/// the next open); write the definition through MADQLDocumentPersistence's
/// transactional writer instead.  A refusal leaves the previous revision,
/// rows and bytes intact.
- (BOOL)applyMADQLMigrationWithError:(NSError * __autoreleasing *)error;

/// Runs `block` inside one immediate write transaction, creating the revision-5
/// extension tables when absent and stamping user_version = 5 only when the
/// block succeeds and the commit succeeds.  Used by the MADQL persistence
/// module to replace the normalized program tree atomically.
- (BOOL)performMADQLTransaction:(nullable MADStoreExtensionBlock)block
						  error:(NSError * __autoreleasing *)error;

/// Runs a read-only extension query block against the open store.
- (BOOL)performMADQLRead:(nullable MADStoreExtensionBlock)block
				   error:(NSError * __autoreleasing *)error;

/// Opens the file, creating the schema when it is not there yet and applying
/// the migration steps the store is behind on (MADStoreSchema.migrations).
- (BOOL)openWithError:(NSError * __autoreleasing *)error;
- (void)close;

#pragma mark Reading

- (nullable MADStoreObject *)objectForEntity:(NSString *)entity
								  identifier:(int64_t)identifier
									   error:(NSError * __autoreleasing *)error;

- (NSArray<MADStoreObject *> *)objectsForEntity:(NSString *)entity error:(NSError * __autoreleasing *)error;

- (nullable MADStoreGraph *)graphForEntityNames:(NSArray<NSString *> *)entityNames
										  error:(NSError * __autoreleasing *)error;
- (nullable MADStoreGraph *)graphForPart:(MADStorePart)part error:(NSError * __autoreleasing *)error;
- (nullable MADStoreGraph *)allObjectsWithError:(NSError * __autoreleasing *)error;

#pragma mark Writing

- (BOOL)writeGraph:(MADStoreGraph *)graph error:(NSError * __autoreleasing *)error;
- (BOOL)writeGraph:(MADStoreGraph *)graph replacingAll:(BOOL)replacingAll error:(NSError * __autoreleasing *)error;
- (BOOL)writeObject:(MADStoreObject *)object error:(NSError * __autoreleasing *)error;

/// The composed variants apply the composition migration (schema columns plus
/// user_version 3) in the same transaction as the write, so a failed write cannot
/// leave a revision-3 schema or version behind.  `composed` is YES only when the
/// document actually carries a composition graph.
- (BOOL)writeGraph:(MADStoreGraph *)graph
	  replacingAll:(BOOL)replacingAll
		  composed:(BOOL)composed
			 error:(NSError * __autoreleasing *)error;

/// The incremental save path: writes exactly the named rows -- plus the position
/// and join-table rows their to-many edges produce -- and deletes the named rows,
/// all in one transaction.  Rows not named are untouched, and a nil `objects`
/// with an empty `deletedObjects` is a successful no-op.
- (BOOL)writeObjects:(NSArray<MADStoreObject *> *)objects
	 deletingObjects:(NSArray<MADStoreObject *> *)deletedObjects
			   error:(NSError * __autoreleasing *)error;
- (BOOL)writeObjects:(NSArray<MADStoreObject *> *)objects
	 deletingObjects:(NSArray<MADStoreObject *> *)deletedObjects
			composed:(BOOL)composed
			   error:(NSError * __autoreleasing *)error;

- (BOOL)deleteObjectForEntity:(NSString *)entity identifier:(int64_t)identifier error:(NSError * __autoreleasing *)error;
- (BOOL)deleteAllObjectsWithError:(NSError * __autoreleasing *)error;

@end

NS_ASSUME_NONNULL_END

#endif
