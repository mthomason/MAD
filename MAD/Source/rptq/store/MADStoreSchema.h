//
//  MADStoreSchema.h
//  MAD
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  The portable store's schema.  One SQLite table per entity of the document
//  definition, keyed by `identifier`, with a foreign key for every relationship
//  and an explicit `position` column on the four ordered to-many relationships.
//
//  A `.mad` holds three parts and nothing else -- the database schema imported at
//  creation, the query built in MAD Query, and the layout built in MAD Designer.
//  They load independently; see MADStorePart.
//
//  This is the description a non-Apple platform implements to read a document.  It
//  was transcribed from the compiled model (`MAD 4.xcdatamodel`) and is now
//  hand-maintained: it does not
//  consult Core Data, and it must not start.  MADStoreSchemaTests cross-checks it
//  against the compiled model so the two cannot drift apart unnoticed.
//
//  Two entity families do not carry an `identifier` in the model -- the value-type
//  satellites (RptqAlignment, RptqPoint, RptqRect, ...) and RptqDocumentSectionRows.
//  Those rows are keyed by a store-assigned surrogate identifier; because foreign
//  keys are table-qualified, a surrogate never has to be unique beyond its table.
//  Entity descriptors that carry a model identifier say so with -hasModelIdentifier.
//

#ifndef MAD_MADStoreSchema_h
#define MAD_MADStoreSchema_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// SQLite storage class of an attribute.  Chosen for the property's declared type,
/// never for how Core Data happened to store it.
typedef NS_ENUM(NSInteger, MADStoreValueType) {
	MADStoreValueTypeInteger = 0,
	MADStoreValueTypeReal,
	MADStoreValueTypeText,
	MADStoreValueTypeBlob,
};

/// The three independently-loaded parts of a document definition.
typedef NS_ENUM(NSInteger, MADStorePart) {
	MADStorePartSchema = 0,
	MADStorePartQuery,
	MADStorePartLayout,
};

/// The column that orders an ordered to-many relationship.  It lives on the child
/// table, next to the foreign key that points back at the parent.
FOUNDATION_EXPORT NSString * const MADStorePositionColumn;

/// Suffix appended to a relationship's name to name its foreign-key column.
FOUNDATION_EXPORT NSString * const MADStoreIdentifierColumnSuffix;

/// The version a store carries once every known migration has run, recorded in
/// the store's PRAGMA user_version.  A store with no user_version at all is
/// version 1 -- the schema the portable store shipped with -- so version 0 and
/// version 1 are the same thing to the migration list.
FOUNDATION_EXPORT NSInteger const MADStoreCurrentVersion;

/// The composition revision (4): a document with an explicit root query and
/// per-node layout ownership is written at this revision by an explicit,
/// transactional step.  It is distinct from MADStoreMADQLVersion so a composed
/// document never claims the MADQL-definition revision it does not carry.
FOUNDATION_EXPORT NSInteger const MADStoreCompositionVersion;

/// The MADQL-definition revision (5): the structured MADQL program tables are
/// created only by the explicit transactional MADQL migration/write, never by
/// opening a legacy document.  A revision-5 store must carry exactly one valid
/// RptqMADQLProgram marker; missing or malformed definitions are refused rather
/// than read as a legacy query graph.
FOUNDATION_EXPORT NSInteger const MADStoreMADQLVersion;

/// The element-feature revision (6): adds payloadMode on barcode elements and
/// presentation/referencesField on image elements.  Applied only when a document
/// first saves an element that uses canonical barcode payloads or field-backed
/// PNG presentation; the step also adds any composition columns a lower-revision
/// store lacks.  A revision-6 store may or may not carry a MADQL definition.
FOUNDATION_EXPORT NSInteger const MADStoreFeatureVersion;

/// The highest store revision this build can read.  A store carrying a higher
/// user_version is refused before any write.  It is distinct from
/// MADStoreCurrentVersion: ordinary reports are written at the current version,
/// composed documents at MADStoreCompositionVersion, MADQL documents at
/// MADStoreMADQLVersion and documents using element features at
/// MADStoreFeatureVersion, by explicit transactional steps -- opening a document
/// never stamps it up.
FOUNDATION_EXPORT NSInteger const MADStoreMaximumReadableVersion;

#pragma mark -

@interface MADStoreAttribute : NSObject

@property (nonatomic, copy) NSString *name;
@property (nonatomic, assign) MADStoreValueType type;
@property (nonatomic, assign, getter=isOptional) BOOL optional;
/// YES when the attribute is contributed by a subentity of a shared table, and so
/// must be nullable no matter what the attribute itself says.
@property (nonatomic, assign, getter=isSubentityAttribute) BOOL subentityAttribute;
/// The lowest store revision whose schema carries this attribute.  The base
/// schema (revision MADStoreCurrentVersion) omits anything introduced later;
/// a later attribute appears only after its introducing migration has run.
@property (nonatomic, assign) NSInteger introducedInVersion;

+ (instancetype)attributeWithName:(NSString *)name
							 type:(MADStoreValueType)type
						 optional:(BOOL)optional;

@end

#pragma mark -

@interface MADStoreRelationship : NSObject

@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *destination;
/// The relationship on the destination entity that pairs with this one.
@property (nonatomic, copy) NSString *inverse;
@property (nonatomic, assign, getter=isToMany) BOOL toMany;
@property (nonatomic, assign, getter=isOrdered) BOOL ordered;
/// YES when this entity's table holds the foreign key for the relationship.  For a
/// to-one that is the ordinary case; for the one-to-one pairs exactly one side is
/// chosen to own it, and the other resolves through -inverse.
@property (nonatomic, assign) BOOL ownsForeignKey;
/// The foreign-key column on this table, when -ownsForeignKey.
@property (nonatomic, copy, readonly, nullable) NSString *column;
/// The join table, when the relationship is many-to-many.
@property (nonatomic, copy, nullable) NSString *joinTable;
/// This side's column in the join table, when many-to-many.
@property (nonatomic, copy, nullable) NSString *joinColumn;
/// The lowest store revision whose schema carries this relationship, the same
/// contract as MADStoreAttribute.introducedInVersion.
@property (nonatomic, assign) NSInteger introducedInVersion;

+ (instancetype)toOneNamed:(NSString *)name
			   destination:(NSString *)destination
				   inverse:(NSString *)inverse
			  ownsForeignKey:(BOOL)ownsForeignKey;

+ (instancetype)toManyNamed:(NSString *)name
				destination:(NSString *)destination
					inverse:(NSString *)inverse
					ordered:(BOOL)ordered;

+ (instancetype)toManyNamed:(NSString *)name
				destination:(NSString *)destination
					inverse:(NSString *)inverse
				  joinTable:(NSString *)joinTable
				 joinColumn:(NSString *)joinColumn;

@end

#pragma mark -

@interface MADStoreEntity : NSObject

/// The entity name, e.g. `RptqDocumentElementLabel`.
@property (nonatomic, copy) NSString *name;
/// The value written to the table's `kind` column.  Nil for an entity that owns its
/// table; set for a subentity sharing a parent's table.
@property (nonatomic, copy, nullable) NSString *kind;
/// The parent entity name, for a subentity sharing a table.  Nil otherwise.
@property (nonatomic, copy, nullable) NSString *parentName;
/// The SQLite table.  Resolved by MADStoreSchema from -parentName.
@property (nonatomic, copy) NSString *table;
/// Attributes declared on this entity alone; -allAttributes adds the ancestors'.
@property (nonatomic, copy) NSArray<MADStoreAttribute *> *attributes;
@property (nonatomic, copy) NSArray<MADStoreRelationship *> *relationships;
/// Subentities that share this entity's table.  Empty for everything but
/// RptqDocumentElement.
@property (nonatomic, copy) NSArray<MADStoreEntity *> *subentities;

/// YES when the model gives the entity an `identifier` of its own.  NO for the
/// value-type satellites and RptqDocumentSectionRows, which get a surrogate.
@property (nonatomic, assign, readonly) BOOL hasModelIdentifier;
/// YES when one of this entity's to-one relationships is the child end of an
/// ordered to-many, so the table carries a `position` column.
@property (nonatomic, assign, readonly) BOOL hasPositionColumn;
@property (nonatomic, assign, readonly, getter=isSubentity) BOOL subentity;

- (nullable MADStoreAttribute *)attributeNamed:(NSString *)name;
/// Looks in this entity's attributes and its ancestors', for a subentity; the
/// memoized O(1) form the property layer uses.
- (nullable MADStoreAttribute *)anyAttributeNamed:(NSString *)name;
/// Looks in this entity's own relationships only.
- (nullable MADStoreRelationship *)relationshipNamed:(NSString *)name;
/// Looks in this entity's relationships and its ancestors', for a subentity.
- (nullable MADStoreRelationship *)anyRelationshipNamed:(NSString *)name;
- (NSArray<MADStoreAttribute *> *)allAttributes;
- (NSArray<MADStoreRelationship *> *)allRelationships;

@end

#pragma mark -

/// One step of the store's version ladder.  Today every step is a column added
/// to an existing table; new tables need no step at all, because
/// -createSchemaSQL creates them wherever they are missing.
@interface MADStoreMigration : NSObject

/// The version this step upgrades.  A store at version 0 (never versioned) is
/// treated as version 1.
@property (nonatomic, assign) NSInteger fromVersion;
/// The version a store carries once this step has run.
@property (nonatomic, assign) NSInteger toVersion;
/// The table gaining the column.
@property (nonatomic, copy) NSString *table;
/// The column the step adds.
@property (nonatomic, copy) NSString *column;
/// The column's SQLite storage class.
@property (nonatomic, assign) MADStoreValueType type;

+ (instancetype)migrationFromVersion:(NSInteger)fromVersion
						   toVersion:(NSInteger)toVersion
					   addingColumn:(NSString *)column
							  toTable:(NSString *)table
								 type:(MADStoreValueType)type;

/// The SQLite type name of -type, for the ALTER TABLE the step runs.
- (NSString *)sqlTypeName;

@end

#pragma mark -

@interface MADStoreSchema : NSObject

+ (instancetype)sharedSchema;

/// Every descriptor, table owners and subentities alike.
@property (nonatomic, copy, readonly) NSArray<MADStoreEntity *> *entities;
/// One descriptor per table -- the entities that are not subentities.
@property (nonatomic, copy, readonly) NSArray<MADStoreEntity *> *tables;
/// The migration steps, oldest first and contiguous: applying one brings a
/// store from its -fromVersion to its -toVersion.
@property (nonatomic, copy, readonly) NSArray<MADStoreMigration *> *migrations;

/// The composition step (2→3): the columns a composed document needs.  These
/// are applied only when a document first saves a composition graph, not by the
/// open-time migration ladder.
@property (nonatomic, copy, readonly) NSArray<MADStoreMigration *> *compositionMigrations;

/// The element-feature step (5→6): barcode payloadMode and image presentation /
/// referencesField columns on RptqDocumentElement.  Applied only when a document
/// first saves an element using one of those features.
@property (nonatomic, copy, readonly) NSArray<MADStoreMigration *> *featureMigrations;

- (nullable MADStoreEntity *)entityNamed:(nullable NSString *)name;
- (nullable MADStoreEntity *)entityForTable:(NSString *)table;
- (BOOL)entityName:(NSString *)name belongsToPart:(MADStorePart)part;

/// The complete `CREATE TABLE` / `CREATE INDEX` script, generated from the
/// descriptors so the two can never disagree.
- (NSString *)createSchemaSQL;

@end

NS_ASSUME_NONNULL_END

#endif
