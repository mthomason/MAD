//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLDocumentPersistence.h
//  MAD
//
//  The revision-5 document extension that persists a candidate-2 MADQL
//  program as a validated, normalized relational tree beside the existing
//  identifier bridge rows.  The structured tree is authoritative; readable
//  canonical MADQL is retained as regenerable secondary text and verified on
//  every read.
//
//  No credentials, endpoints beyond the existing non-secret RptqDatabase rows,
//  runtime parameter values or result rows are stored in the extension.
//

#ifndef MAD_MADQLDocumentPersistence_h
#define MAD_MADQLDocumentPersistence_h

#import <Foundation/Foundation.h>
#import "MADQLStatement.h"
#import "MADQLBinding.h"
#import "MADQLSource.h"
#import "MADQLCheck.h"
#import "MADQueryResult.h"

@class MADStore;

NS_ASSUME_NONNULL_BEGIN

/// The revision-5 extension layout version and the candidate-2 language
/// semantics those rows carry.  Unknown values are an explicit refusal.
FOUNDATION_EXPORT NSInteger const MADQLDocumentFormatVersion;
FOUNDATION_EXPORT NSInteger const MADQLDocumentLanguageVersion;
/// Language version 2 adds set operations, scalar functions, CAST and the
/// integer remainder operator through extension rows.  It is written only when
/// the program uses one of those features; readers accept versions 1 and 2.
/// Older readers refuse language version 2 at the program marker, and archives
/// carrying such a document declare the `madql-extended` capability.
FOUNDATION_EXPORT NSInteger const MADQLDocumentLanguageVersionExtended;

/// The definition digest algorithm tag: `sha256:` + 64 lowercase hex digits of
/// the canonical MADQL text.
FOUNDATION_EXPORT NSString * const MADQLDocumentDefinitionDigestPrefix;

/// userInfo keys on MADStoreErrorInvalidMADQLDefinition errors.
FOUNDATION_EXPORT NSString * const MADQLDocumentErrorReasonKey;

#pragma mark - Source schema input

/// Non-secret schema metadata captured for one source table, used when a
/// document is written.  `nameComponents` is the qualified table name.
@interface MADQLSourceSchemaField : NSObject

@property (copy, nonatomic) NSString *name;
/// Stable machine type name: "Integer", "Number", "String", "Boolean", "Date",
/// "Time", "Timestamp", "Binary", "Unknown".
@property (copy, nonatomic) NSString *typeName;
@property (nonatomic) int16_t nativeType;
@property (nonatomic) int64_t width;
@property (nonatomic) int16_t scale;
@property (nonatomic) BOOL primaryKey;

@end

@interface MADQLSourceSchemaTable : NSObject

@property (copy, nonatomic) NSArray<NSString *> *nameComponents;
@property (copy, nonatomic) NSArray<MADQLSourceSchemaField *> *fields;
/// The components joined with "." (the stored RptqDatabaseSchemaTable name).
@property (readonly, copy, nonatomic) NSString *displayName;

@end

@interface MADQLSourceSchema : NSObject

@property (copy, nonatomic) NSArray<MADQLSourceSchemaTable *> *tables;

@end

#pragma mark - Stored program

/// One persisted logical source symbol and its non-secret endpoint row.
@interface MADQLDocumentSource : NSObject

@property (copy, nonatomic) NSString *logicalName;
@property (nonatomic) BOOL logicalNameQuoted;
@property (nonatomic) NSUInteger ordinal;
@property (nonatomic) int64_t databaseIdentifier;
@property (copy, nonatomic) NSString *driverToken;
@property (copy, nonatomic, nullable) NSString *host;
@property (nonatomic) NSInteger port;
@property (copy, nonatomic, nullable) NSString *databaseName;
@property (copy, nonatomic, nullable) NSString *instance;
@property (copy, nonatomic, nullable) NSString *filePath;
@property (copy, nonatomic, nullable) NSString *server;
@property (copy, nonatomic, nullable) NSString *driverIdentifier;
@property (nonatomic) int64_t databaseDriverTypeEnum;
@property (copy, nonatomic, nullable) NSString *connectionKey;

@end

/// A validated revision-5 program read from a document store.
@interface MADQLDocumentStoredProgram : NSObject

/// A fresh, unbound statement reconstructed from the normalized rows (with the
/// stored stable node IDs and spans).  Binding it consumes it; callers that
/// need both canonical text and execution use `canonicalText` for text.
@property (strong, nonatomic) MADQLStatement *statement;
@property (copy, nonatomic) NSString *rootNodeID;
@property (copy, nonatomic) NSArray<MADQLDocumentSource *> *sources;
/// Canonical MADQL regenerated from the structured rows and verified against
/// the retained secondary text and definition digest.
@property (copy, nonatomic) NSString *canonicalText;
@property (copy, nonatomic) NSString *definitionDigest;
/// Stable bridge identities: nodeID -> RptqQuery.identifier.
@property (copy, nonatomic) NSDictionary<NSString *, NSNumber *> *queryIDByNodeID;
/// Bound output identifier (`<nodeID>.o<ordinal>`) -> RptqQueryField.identifier.
@property (copy, nonatomic) NSDictionary<NSString *, NSNumber *> *fieldIDByOutputIdentifier;
@property (copy, nonatomic) NSArray<MADQLParameterDeclaration *> *parameters;

/// Builds the non-secret source descriptors from the persisted endpoint rows,
/// resolving SQLite paths relative to `documentURL` the way the document model
/// does.  Fails with a coded error when a source row is unusable.
- (nullable NSDictionary<NSString *, MADQLSourceDescriptor *> *)
		sourceDescriptorsWithDocumentURL:(NSURL *)documentURL
								   error:(NSError * _Nullable * _Nullable)error;

@end

#pragma mark - Persistence

@interface MADQLDocumentPersistence : NSObject

+ (NSString *)definitionDigestForCanonicalText:(NSString *)canonicalText;

/// The canonical non-secret driver token for a stored source row
/// (`sqlite3`, `mysql`, `postgres`, `sqlserver`), or an empty string.
+ (NSString *)normalizedDriverTokenForSource:(MADQLDocumentSource *)source;

/// YES when the open store carries a readable revision-5 MADQL definition.
/// A revision-5 store with an invalid marker is refused at open, so a NO here
/// means the document is a legacy revision 2–4 document.
+ (BOOL)storeHasMADQLDefinition:(MADStore *)store;

/// YES when `statement` uses set operations, scalar functions, CAST or the
/// remainder operator and therefore requires language version 2.
+ (BOOL)statementUsesExtendedLanguage:(MADQLStatement *)statement;

/// Reads the stored program marker's language version (0 when unreadable).
+ (NSInteger)languageVersionInDatabase:(void *)database;

/// Reads and fully validates the revision-5 definition: marker, version pair,
/// tree integrity, references, bridge field/query/layout mappings, output
/// metadata and canonical text/digest.  Any inconsistency fails with
/// MADStoreErrorInvalidMADQLDefinition and leaves the store untouched.
+ (nullable MADQLDocumentStoredProgram *)readProgramFromStore:(MADStore *)store
														error:(NSError * _Nullable * _Nullable)error;

/// Replaces the revision-5 definition rows atomically with `statement`'s
/// normalized tree.  `boundStatement` must be the successful binding of
/// `statement`; `sourceDatabaseIDs` maps each used logical source name to its
/// RptqDatabase.identifier, `queryIDsByNode` maps nodeID to its bridge
/// RptqQuery.identifier and `fieldIDsByOutput` maps each bound output
/// identifier to its bridge RptqQueryField.identifier.  The rows are validated
/// by reading them back and binding against the document's stored schema
/// before the transaction commits; canonical text and digest are generated
/// from the structure itself.
+ (BOOL)writeProgram:(MADQLStatement *)statement
	   boundStatement:(MADQLBoundStatement *)boundStatement
	sourceDatabaseIDs:(NSDictionary<NSString *, NSNumber *> *)sourceDatabaseIDs
	   queryIDsByNode:(NSDictionary<NSString *, NSNumber *> *)queryIDsByNode
	 fieldIDsByOutput:(NSDictionary<NSString *, NSNumber *> *)fieldIDsByOutput
			   store:(MADStore *)store
			   error:(NSError * _Nullable * _Nullable)error;

@end

/// Low-level schema/marker entry points used by MADStore.  The block receives
/// the raw `sqlite3 *` handle as a void pointer.
@interface MADQLDocumentStoreAccess : NSObject

+ (BOOL)validateMarkerInDatabase:(void *)database
					storeVersion:(NSInteger)storeVersion
						   error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)validateLegacyStoreInDatabase:(void *)database
								error:(NSError * _Nullable * _Nullable)error;
+ (BOOL)createSchemaIfNeededInDatabase:(void *)database
								 error:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END

#endif
