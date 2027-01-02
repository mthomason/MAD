//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLDocumentPersistence.m
//  MAD
//
//  Revision-5 structured MADQL persistence.  The stored normalized tree is the
//  sole semantic source; canonical text is regenerated from it and verified on
//  every read.  See docs/project/design/MADQL_PERSISTENCE.md §7.
//

#import "MADQLDocumentPersistence.h"
#import "MADQLError.h"

#import <MADFoundation/MADSHA256.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/MADFileSystemPath.h>
#import <MADFoundation/MADDataType.h>
#import <MADAPI/MADDatabaseType.h>
#import <MAD/MADStore.h>
#import <MAD/MADStoreSchema.h>

#import <sqlite3.h>
#import <string.h>

NSInteger const MADQLDocumentFormatVersion = 1;
NSInteger const MADQLDocumentLanguageVersion = 1;
NSInteger const MADQLDocumentLanguageVersionExtended = 2;
NSString * const MADQLDocumentDefinitionDigestPrefix = @"sha256:";
NSString * const MADQLDocumentErrorReasonKey = @"reason";

static NSString * const MADQLDocumentDiagnosticsKey = @"diagnostics";

#pragma mark - Errors

static NSError *MADQLPersistError(NSString *reason, NSString *message) {
	return [NSError errorWithDomain: MADStoreErrorDomain
							   code: MADStoreErrorInvalidMADQLDefinition
						   userInfo: @{
		NSLocalizedDescriptionKey: message ?: @"The document's MADQL definition is invalid.",
		MADQLDocumentErrorReasonKey: reason ?: @"invalid_madql_definition",
	}];
}

static NSError *MADQLPersistBindingError(NSArray<MADQLDiagnostic *> *diagnostics, NSString *phase) {
	NSMutableArray *objects = [NSMutableArray arrayWithCapacity: diagnostics.count];
	NSString *firstMessage = nil;
	for (MADQLDiagnostic *diagnostic in diagnostics) {
		NSMutableDictionary *object = [NSMutableDictionary dictionary];
		object[@"code"] = diagnostic.code ?: @"E_INVALID";
		object[@"message"] = diagnostic.message ?: @"";
		if (diagnostic.reason.length > 0) object[@"reason"] = diagnostic.reason;
		if (diagnostic.identifier.length > 0) object[@"identifier"] = diagnostic.identifier;
		if (diagnostic.span != nil && diagnostic.span.startByte != NSNotFound) {
			object[@"span"] = @{ @"startByte": @(diagnostic.span.startByte),
								 @"endByte": @(diagnostic.span.endByte) };
		}
		[objects addObject: object];
		if (firstMessage == nil) firstMessage = diagnostic.message;
	}
	NSMutableDictionary *info = [@{
		NSLocalizedDescriptionKey: firstMessage ?: @"The stored MADQL definition does not bind.",
		MADQLDocumentErrorReasonKey: @"binding_failed",
		MADQLDocumentDiagnosticsKey: objects,
	} mutableCopy];
	if (phase.length > 0) info[@"phase"] = phase;
	return [NSError errorWithDomain: MADStoreErrorDomain
							   code: MADStoreErrorInvalidMADQLDefinition
						   userInfo: info];
}

static NSError *MADQLPersistSQLiteError(sqlite3 *database, NSString *context) {
	NSString *detail = database != NULL ? [NSString stringWithUTF8String: sqlite3_errmsg(database)] : @"no database";
	return MADQLPersistError(@"sqlite_error", [NSString stringWithFormat: @"%@: %@", context ?: @"SQLite failure", detail ?: @""]);
}

#pragma mark - SQL helpers

static BOOL MADQLRunSQL(sqlite3 *database, NSString *sql, NSArray * _Nullable params,
						int64_t * _Nullable lastIdentifier, NSError **error) {
	sqlite3_stmt *statement = NULL;
	if (sqlite3_prepare_v2(database, sql.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
		if (error) *error = MADQLPersistSQLiteError(database, @"Could not prepare a store statement");
		return NO;
	}
	NSInteger index = 1;
	for (id value in params) {
		int result = SQLITE_OK;
		if (value == nil || value == [NSNull null]) {
			result = sqlite3_bind_null(statement, (int)index);
		} else if ([value isKindOfClass: [NSString class]]) {
			NSString *text = (NSString *)value;
			result = sqlite3_bind_text(statement, (int)index, text.UTF8String, -1, SQLITE_TRANSIENT);
		} else if ([value isKindOfClass: [NSNumber class]]) {
			NSNumber *number = (NSNumber *)value;
			const char *type = number.objCType;
			if (type != NULL && (type[0] == 'd' || type[0] == 'f')) {
				result = sqlite3_bind_double(statement, (int)index, number.doubleValue);
			} else {
				result = sqlite3_bind_int64(statement, (int)index, number.longLongValue);
			}
		} else {
			sqlite3_finalize(statement);
			if (error) *error = MADQLPersistError(@"invalid_parameter", @"An unsupported value was supplied for a store column.");
			return NO;
		}
		if (result != SQLITE_OK) {
			sqlite3_finalize(statement);
			if (error) *error = MADQLPersistSQLiteError(database, @"Could not bind a store value");
			return NO;
		}
		index++;
	}
	int step = sqlite3_step(statement);
	if (step != SQLITE_DONE) {
		NSString *context = @"Could not execute a store statement";
		if (error) *error = MADQLPersistSQLiteError(database, context);
		sqlite3_finalize(statement);
		return NO;
	}
	sqlite3_finalize(statement);
	if (lastIdentifier != NULL) *lastIdentifier = sqlite3_last_insert_rowid(database);
	return YES;
}

static NSString * _Nullable MADQLColumnText(sqlite3_stmt *statement, int column) {
	if (sqlite3_column_type(statement, column) == SQLITE_NULL) return nil;
	const unsigned char *text = sqlite3_column_text(statement, column);
	if (text == NULL) return nil;
	return [[NSString alloc] initWithBytes: text length: (NSUInteger)sqlite3_column_bytes(statement, column) encoding: NSUTF8StringEncoding];
}

static BOOL MADQLColumnIsNull(sqlite3_stmt *statement, int column) {
	return sqlite3_column_type(statement, column) == SQLITE_NULL;
}

static id MADQLValueOrNull(id _Nullable value) {
	return value != nil ? (id)value : (id)[NSNull null];
}

#pragma mark - Schema SQL

static NSArray<NSString *> *MADQLStoreSchemaStatements(void) {
	static NSArray<NSString *> *statements = nil;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		statements = @[
			@"CREATE TABLE IF NOT EXISTS \"RptqMADQLProgram\" (\n"
			 "\t\"identifier\" INTEGER PRIMARY KEY,\n"
			 "\t\"formatVersion\" INTEGER NOT NULL,\n"
			 "\t\"languageVersion\" INTEGER NOT NULL,\n"
			 "\t\"definitionDigest\" TEXT NOT NULL,\n"
			 "\t\"rootNodeID\" TEXT NOT NULL,\n"
			 "\t\"canonicalText\" TEXT NOT NULL\n"
			 ");",
			@"CREATE TABLE IF NOT EXISTS \"RptqMADQLSource\" (\n"
			 "\t\"identifier\" INTEGER PRIMARY KEY,\n"
			 "\t\"programID\" INTEGER NOT NULL,\n"
			 "\t\"ordinal\" INTEGER NOT NULL,\n"
			 "\t\"logicalName\" TEXT NOT NULL,\n"
			 "\t\"logicalNameQuoted\" INTEGER NOT NULL,\n"
			 "\t\"databaseID\" INTEGER NOT NULL,\n"
			 "\tUNIQUE(\"programID\", \"ordinal\")\n"
			 ");",
			@"CREATE TABLE IF NOT EXISTS \"RptqMADQLParameter\" (\n"
			 "\t\"identifier\" INTEGER PRIMARY KEY,\n"
			 "\t\"programID\" INTEGER NOT NULL,\n"
			 "\t\"ordinal\" INTEGER NOT NULL,\n"
			 "\t\"name\" TEXT NOT NULL,\n"
			 "\t\"nameQuoted\" INTEGER NOT NULL,\n"
			 "\t\"typeKind\" INTEGER NOT NULL,\n"
			 "\t\"precision\" INTEGER NOT NULL,\n"
			 "\t\"scale\" INTEGER NOT NULL,\n"
			 "\t\"nullable\" INTEGER NOT NULL,\n"
			 "\tUNIQUE(\"programID\", \"ordinal\")\n"
			 ");",
			@"CREATE TABLE IF NOT EXISTS \"RptqMADQLQueryNode\" (\n"
			 "\t\"nodeID\" TEXT PRIMARY KEY,\n"
			 "\t\"programID\" INTEGER NOT NULL,\n"
			 "\t\"scopeParentNodeID\" TEXT,\n"
			 "\t\"kind\" INTEGER NOT NULL,\n"
			 "\t\"name\" TEXT,\n"
			 "\t\"nameQuoted\" INTEGER NOT NULL,\n"
			 "\t\"distinct\" INTEGER NOT NULL,\n"
			 "\t\"queryID\" INTEGER NOT NULL,\n"
			 "\t\"projectionMode\" INTEGER NOT NULL,\n"
			 "\t\"ordinal\" INTEGER NOT NULL,\n"
			 "\t\"spanStart\" INTEGER,\n"
			 "\t\"spanEnd\" INTEGER,\n"
			 "\tUNIQUE(\"programID\", \"ordinal\")\n"
			 ");",
			@"CREATE TABLE IF NOT EXISTS \"RptqMADQLSelectItem\" (\n"
			 "\t\"identifier\" INTEGER PRIMARY KEY,\n"
			 "\t\"nodeID\" TEXT NOT NULL,\n"
			 "\t\"ordinal\" INTEGER NOT NULL,\n"
			 "\t\"kind\" INTEGER NOT NULL,\n"
			 "\t\"starQualifier\" TEXT,\n"
			 "\t\"starQualifierQuoted\" INTEGER NOT NULL,\n"
			 "\t\"expressionID\" INTEGER,\n"
			 "\t\"alias\" TEXT,\n"
			 "\t\"aliasQuoted\" INTEGER NOT NULL,\n"
			 "\t\"aliasWasExplicitAS\" INTEGER NOT NULL,\n"
			 "\tUNIQUE(\"nodeID\", \"ordinal\")\n"
			 ");",
			@"CREATE TABLE IF NOT EXISTS \"RptqMADQLRelation\" (\n"
			 "\t\"identifier\" INTEGER PRIMARY KEY,\n"
			 "\t\"nodeID\" TEXT NOT NULL,\n"
			 "\t\"ordinal\" INTEGER NOT NULL,\n"
			 "\t\"parentRelationID\" INTEGER,\n"
			 "\t\"childRole\" INTEGER NOT NULL,\n"
			 "\t\"kind\" INTEGER NOT NULL,\n"
			 "\t\"sourceID\" INTEGER,\n"
			 "\t\"targetNodeID\" TEXT,\n"
			 "\t\"alias\" TEXT,\n"
			 "\t\"aliasQuoted\" INTEGER NOT NULL,\n"
			 "\t\"aliasWasExplicit\" INTEGER NOT NULL,\n"
			 "\t\"joinType\" INTEGER NOT NULL,\n"
			 "\t\"onExpressionID\" INTEGER,\n"
			 "\t\"explicitParentheses\" INTEGER NOT NULL,\n"
			 "\tUNIQUE(\"nodeID\", \"ordinal\")\n"
			 ");",
			@"CREATE TABLE IF NOT EXISTS \"RptqMADQLExpression\" (\n"
			 "\t\"identifier\" INTEGER PRIMARY KEY,\n"
			 "\t\"nodeID\" TEXT NOT NULL,\n"
			 "\t\"ownerKind\" INTEGER NOT NULL,\n"
			 "\t\"ownerID\" INTEGER NOT NULL,\n"
			 "\t\"kind\" INTEGER NOT NULL,\n"
			 "\t\"operation\" INTEGER NOT NULL,\n"
			 "\t\"literalKind\" INTEGER NOT NULL,\n"
			 "\t\"literalText\" TEXT,\n"
			 "\t\"literalBoolean\" INTEGER NOT NULL,\n"
			 "\t\"parameterName\" TEXT,\n"
			 "\t\"aggregateKind\" INTEGER NOT NULL,\n"
			 "\t\"aggregateDistinct\" INTEGER NOT NULL,\n"
			 "\t\"aggregateStar\" INTEGER NOT NULL,\n"
			 "\t\"operandID\" INTEGER,\n"
			 "\t\"leftID\" INTEGER,\n"
			 "\t\"rightID\" INTEGER,\n"
			 "\t\"elseID\" INTEGER\n"
			 ");",
			@"CREATE TABLE IF NOT EXISTS \"RptqMADQLExpressionArgument\" (\n"
			 "\t\"identifier\" INTEGER PRIMARY KEY,\n"
			 "\t\"expressionID\" INTEGER NOT NULL,\n"
			 "\t\"ordinal\" INTEGER NOT NULL,\n"
			 "\t\"argumentID\" INTEGER NOT NULL,\n"
			 "\tUNIQUE(\"expressionID\", \"ordinal\")\n"
			 ");",
			@"CREATE TABLE IF NOT EXISTS \"RptqMADQLNamePath\" (\n"
			 "\t\"identifier\" INTEGER PRIMARY KEY,\n"
			 "\t\"ownerKind\" INTEGER NOT NULL,\n"
			 "\t\"ownerID\" INTEGER NOT NULL,\n"
			 "\t\"ordinal\" INTEGER NOT NULL,\n"
			 "\t\"component\" TEXT NOT NULL,\n"
			 "\t\"quoted\" INTEGER NOT NULL,\n"
			 "\tUNIQUE(\"ownerKind\", \"ownerID\", \"ordinal\")\n"
			 ");",
			@"CREATE TABLE IF NOT EXISTS \"RptqMADQLOrderKey\" (\n"
			 "\t\"identifier\" INTEGER PRIMARY KEY,\n"
			 "\t\"nodeID\" TEXT NOT NULL,\n"
			 "\t\"kind\" INTEGER NOT NULL,\n"
			 "\t\"ordinal\" INTEGER NOT NULL,\n"
			 "\t\"direction\" INTEGER NOT NULL,\n"
			 "\t\"nullsPlacement\" INTEGER NOT NULL,\n"
			 "\t\"nullsWasExplicit\" INTEGER NOT NULL,\n"
			 "\tUNIQUE(\"nodeID\", \"kind\", \"ordinal\")\n"
			 ");",
			@"CREATE TABLE IF NOT EXISTS \"RptqMADQLOutput\" (\n"
			 "\t\"identifier\" INTEGER PRIMARY KEY,\n"
			 "\t\"nodeID\" TEXT NOT NULL,\n"
			 "\t\"ordinal\" INTEGER NOT NULL,\n"
			 "\t\"outputIdentifier\" TEXT NOT NULL,\n"
			 "\t\"key\" TEXT NOT NULL,\n"
			 "\t\"keyQuoted\" INTEGER NOT NULL,\n"
			 "\t\"valueKind\" INTEGER NOT NULL,\n"
			 "\t\"decimalScale\" INTEGER NOT NULL,\n"
			 "\t\"nullable\" INTEGER NOT NULL,\n"
			 "\t\"fieldID\" INTEGER NOT NULL,\n"
			 "\tUNIQUE(\"nodeID\", \"ordinal\")\n"
			 ");",
			@"CREATE TABLE IF NOT EXISTS \"RptqMADQLQueryExtension\" (\n"
			 "\t\"nodeID\" TEXT PRIMARY KEY,\n"
			 "\t\"programID\" INTEGER NOT NULL,\n"
			 "\t\"setOperation\" INTEGER NOT NULL,\n"
			 "\t\"leftNodeID\" TEXT,\n"
			 "\t\"rightNodeID\" TEXT\n"
			 ");",
			@"CREATE TABLE IF NOT EXISTS \"RptqMADQLExpressionExtension\" (\n"
			 "\t\"expressionID\" INTEGER PRIMARY KEY,\n"
			 "\t\"programID\" INTEGER NOT NULL,\n"
			 "\t\"scalarFunction\" INTEGER NOT NULL,\n"
			 "\t\"castTypeKind\" INTEGER NOT NULL,\n"
			 "\t\"castPrecision\" INTEGER NOT NULL,\n"
			 "\t\"castScale\" INTEGER NOT NULL\n"
			 ");",
			@"CREATE INDEX IF NOT EXISTS \"idx_RptqMADQLSource_program\" ON \"RptqMADQLSource\" (\"programID\");",
			@"CREATE INDEX IF NOT EXISTS \"idx_RptqMADQLParameter_program\" ON \"RptqMADQLParameter\" (\"programID\");",
			@"CREATE INDEX IF NOT EXISTS \"idx_RptqMADQLQueryNode_program\" ON \"RptqMADQLQueryNode\" (\"programID\");",
			@"CREATE INDEX IF NOT EXISTS \"idx_RptqMADQLSelectItem_node\" ON \"RptqMADQLSelectItem\" (\"nodeID\");",
			@"CREATE INDEX IF NOT EXISTS \"idx_RptqMADQLRelation_node\" ON \"RptqMADQLRelation\" (\"nodeID\");",
			@"CREATE INDEX IF NOT EXISTS \"idx_RptqMADQLRelation_parent\" ON \"RptqMADQLRelation\" (\"parentRelationID\");",
			@"CREATE INDEX IF NOT EXISTS \"idx_RptqMADQLExpression_node\" ON \"RptqMADQLExpression\" (\"nodeID\");",
			@"CREATE INDEX IF NOT EXISTS \"idx_RptqMADQLExpression_owner\" ON \"RptqMADQLExpression\" (\"ownerKind\", \"ownerID\");",
			@"CREATE INDEX IF NOT EXISTS \"idx_RptqMADQLExpressionArgument_expr\" ON \"RptqMADQLExpressionArgument\" (\"expressionID\");",
			@"CREATE INDEX IF NOT EXISTS \"idx_RptqMADQLNamePath_owner\" ON \"RptqMADQLNamePath\" (\"ownerKind\", \"ownerID\");",
			@"CREATE INDEX IF NOT EXISTS \"idx_RptqMADQLOrderKey_node\" ON \"RptqMADQLOrderKey\" (\"nodeID\");",
			@"CREATE INDEX IF NOT EXISTS \"idx_RptqMADQLOutput_node\" ON \"RptqMADQLOutput\" (\"nodeID\");",
			@"CREATE INDEX IF NOT EXISTS \"idx_RptqMADQLQueryExtension_program\" ON \"RptqMADQLQueryExtension\" (\"programID\");",
			@"CREATE INDEX IF NOT EXISTS \"idx_RptqMADQLExpressionExtension_program\" ON \"RptqMADQLExpressionExtension\" (\"programID\");",
		];
	});
	return statements;
}

static NSArray<NSString *> *MADQLStoreExtensionTableNames(void) {
	static NSArray<NSString *> *names = nil;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		names = @[
			@"RptqMADQLExpressionArgument", @"RptqMADQLExpression", @"RptqMADQLNamePath",
			@"RptqMADQLOrderKey", @"RptqMADQLSelectItem", @"RptqMADQLRelation",
			@"RptqMADQLOutput", @"RptqMADQLQueryNode", @"RptqMADQLParameter",
			@"RptqMADQLSource", @"RptqMADQLProgram",
		];
	});
	return names;
}

static NSArray<NSString *> *MADQLStoreExtendedTableNames(void) {
	static NSArray<NSString *> *names = nil;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		names = @[ @"RptqMADQLQueryExtension", @"RptqMADQLExpressionExtension" ];
	});
	return names;
}

@interface MADQLDocumentPersistence (MADQLInternalHelpers)
+ (BOOL)isValidDefinitionDigest:(nullable NSString *)digest;
+ (NSString *)normalizedDriverTokenForSource:(MADQLDocumentSource *)source;
@end

@implementation MADQLDocumentStoreAccess

+ (BOOL)createSchemaIfNeededInDatabase:(void *)databaseVoid error:(NSError **)error {
	sqlite3 *database = (sqlite3 *)databaseVoid;
	if (database == NULL) {
		if (error) *error = MADQLPersistError(@"store_unavailable", @"The document store is not open.");
		return NO;
	}
	for (NSString *sql in MADQLStoreSchemaStatements()) {
		if (!MADQLRunSQL(database, sql, nil, NULL, error)) return NO;
	}
	return YES;
}

static BOOL MADQLHasColumn(sqlite3 *database, NSString *table, NSString *column) {
	NSString *sql = [[NSString alloc] initWithFormat: @"PRAGMA table_info(\"%@\");", table];
	sqlite3_stmt *statement = NULL;
	if (sqlite3_prepare_v2(database, sql.UTF8String, -1, &statement, NULL) != SQLITE_OK) return NO;
	BOOL present = NO;
	while (sqlite3_step(statement) == SQLITE_ROW) {
		NSString *name = MADQLColumnText(statement, 1);
		if ([name isEqualToString: column]) { present = YES; break; }
	}
	sqlite3_finalize(statement);
	return present;
}

+ (BOOL)validateLegacyStoreInDatabase:(void *)databaseVoid error:(NSError **)error {
	sqlite3 *database = (sqlite3 *)databaseVoid;
	if (database == NULL) {
		if (error) *error = MADQLPersistError(@"store_unavailable", @"The document store is not open.");
		return NO;
	}
	NSString *sql = @"SELECT name FROM sqlite_master WHERE type = 'table' AND name LIKE 'RptqMADQL%' LIMIT 1;";
	sqlite3_stmt *statement = NULL;
	if (sqlite3_prepare_v2(database, sql.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
		if (error) *error = MADQLPersistSQLiteError(database, @"Could not inspect the store schema");
		return NO;
	}
	BOOL found = NO;
	NSString *name = nil;
	if (sqlite3_step(statement) == SQLITE_ROW) {
		found = YES;
		name = MADQLColumnText(statement, 0) ?: @"";
	}
	sqlite3_finalize(statement);
	if (found) {
		if (error) *error = MADQLPersistError(@"contradictory_store_version",
			[NSString stringWithFormat: @"The store revision does not match its revision-5 extension tables ('%@').", name]);
		return NO;
	}
	return YES;
}

+ (BOOL)validateMarkerInDatabase:(void *)databaseVoid
					storeVersion:(NSInteger)storeVersion
						   error:(NSError **)error {
	sqlite3 *database = (sqlite3 *)databaseVoid;
	if (database == NULL) {
		if (error) *error = MADQLPersistError(@"store_unavailable", @"The document store is not open.");
		return NO;
	}
	if (storeVersion < MADStoreMADQLVersion) {
		if (error) *error = MADQLPersistError(@"not_madql_store",
			[NSString stringWithFormat: @"Store revision %ld does not carry a MADQL definition.", (long)storeVersion]);
		return NO;
	}

	sqlite3_stmt *statement = NULL;
	NSString *programSQL = @"SELECT \"identifier\", \"formatVersion\", \"languageVersion\", \"definitionDigest\", \"rootNodeID\", \"canonicalText\" FROM \"RptqMADQLProgram\";";
	if (sqlite3_prepare_v2(database, programSQL.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
		if (error) *error = MADQLPersistError(@"missing_extension_table",
			@"The revision-5 store is missing the required MADQL program marker table.");
		return NO;
	}
	NSInteger count = 0;
	int64_t markerIdentifier = 0;
	NSInteger formatVersion = 0, languageVersion = 0;
	NSString *digest = nil, *rootNodeID = nil, *canonicalText = nil;
	while (sqlite3_step(statement) == SQLITE_ROW) {
		count++;
		if (count == 1) {
			markerIdentifier = sqlite3_column_int64(statement, 0);
			formatVersion = sqlite3_column_int64(statement, 1);
			languageVersion = sqlite3_column_int64(statement, 2);
			digest = MADQLColumnText(statement, 3);
			rootNodeID = MADQLColumnText(statement, 4);
			canonicalText = MADQLColumnText(statement, 5);
		}
	}
	sqlite3_finalize(statement);
	if (count != 1 || markerIdentifier != 1) {
		if (error) *error = MADQLPersistError(@"missing_program_marker",
			[NSString stringWithFormat: @"A revision-5 store must carry exactly one MADQL program marker with identifier 1 (found %ld).", (long)count]);
		return NO;
	}
	if (formatVersion != MADQLDocumentFormatVersion) {
		if (error) *error = MADQLPersistError(@"unsupported_format_version",
			[NSString stringWithFormat: @"Unsupported MADQL definition format version %ld.", (long)formatVersion]);
		return NO;
	}
	if (languageVersion != MADQLDocumentLanguageVersion &&
		languageVersion != MADQLDocumentLanguageVersionExtended) {
		if (error) *error = MADQLPersistError(@"unsupported_language_version",
			[NSString stringWithFormat: @"Unsupported MADQL language version %ld.", (long)languageVersion]);
		return NO;
	}
	if (![MADQLDocumentPersistence isValidDefinitionDigest: digest]) {
		if (error) *error = MADQLPersistError(@"invalid_definition_digest", @"The stored MADQL definition digest is malformed.");
		return NO;
	}
	if (rootNodeID.length == 0 || canonicalText.length == 0) {
		if (error) *error = MADQLPersistError(@"missing_program_marker", @"The MADQL program marker is incomplete.");
		return NO;
	}
	NSMutableArray<NSString *> *requiredTables = [NSMutableArray arrayWithArray: MADQLStoreExtensionTableNames()];
	if (languageVersion == MADQLDocumentLanguageVersionExtended) {
		[requiredTables addObjectsFromArray: MADQLStoreExtendedTableNames()];
	}
	for (NSString *table in requiredTables) {
		const char *checkSQL = [[NSString alloc] initWithFormat: @"SELECT 1 FROM \"%@\" LIMIT 0;", table].UTF8String;
		sqlite3_stmt *probe = NULL;
		if (sqlite3_prepare_v2(database, checkSQL, -1, &probe, NULL) != SQLITE_OK) {
			if (error) *error = MADQLPersistError(@"missing_extension_table",
				[NSString stringWithFormat: @"The revision-5 store is missing the required table '%@'.", table]);
			return NO;
		}
		sqlite3_finalize(probe);
	}

	// The marker must name an existing root node of kind 0 (SELECT) with no scope parent.
	NSString *nodeSQL = @"SELECT \"kind\", \"scopeParentNodeID\" FROM \"RptqMADQLQueryNode\" WHERE \"nodeID\" = ?;";
	statement = NULL;
	if (sqlite3_prepare_v2(database, nodeSQL.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
		if (error) *error = MADQLPersistSQLiteError(database, @"Could not read the MADQL root node");
		return NO;
	}
	sqlite3_bind_text(statement, 1, rootNodeID.UTF8String, -1, SQLITE_TRANSIENT);
	BOOL nodeFound = NO;
	NSInteger nodeKind = -1;
	BOOL nodeHasParent = NO;
	if (sqlite3_step(statement) == SQLITE_ROW) {
		nodeFound = YES;
		nodeKind = sqlite3_column_int64(statement, 0);
		nodeHasParent = !MADQLColumnIsNull(statement, 1);
	}
	sqlite3_finalize(statement);
	if (!nodeFound || nodeKind != 0 || nodeHasParent) {
		if (error) *error = MADQLPersistError(@"invalid_root_node",
			[NSString stringWithFormat: @"The stored MADQL root node '%@' is missing or invalid.", rootNodeID]);
		return NO;
	}
	return YES;
}

@end

#pragma mark - Public value classes

@implementation MADQLSourceSchemaField
@end

@implementation MADQLSourceSchemaTable

- (NSString *)displayName {
	return [self.nameComponents componentsJoinedByString: @"."];
}

@end

@implementation MADQLSourceSchema
@end

@implementation MADQLDocumentSource
@end

@implementation MADQLDocumentStoredProgram

- (nullable NSDictionary<NSString *, MADQLSourceDescriptor *> *)
		sourceDescriptorsWithDocumentURL:(NSURL *)documentURL
								   error:(NSError **)error {
	NSMutableDictionary<NSString *, MADQLSourceDescriptor *> *result = [NSMutableDictionary dictionary];
	for (MADQLDocumentSource *source in self.sources) {
		NSString *token = [MADQLDocumentPersistence normalizedDriverTokenForSource: source];
		if (token.length == 0) {
			if (error) *error = MADQLPersistError(@"unsupported_source_driver",
				[NSString stringWithFormat: @"The source '%@' uses a driver this build does not support.", source.logicalName]);
			return nil;
		}
		if ([token isEqualToString: @"sqlite3"]) {
			NSString *storedPath = source.filePath.length > 0 ? source.filePath : source.host;
			NSString *resolved = storedPath;
			BOOL found = NO;
			if (storedPath.length > 0 && storedPath.isAbsolutePath && MADFileSystemPathExists(storedPath, NULL)) {
				found = YES;
			}
			NSString *basename = storedPath.lastPathComponent;
			// A relative stored path keeps its directory components next to the
			// document before falling back to a bare basename sibling.
			if (!found && storedPath.length > 0 && !storedPath.isAbsolutePath && documentURL.isFileURL) {
				NSURL *candidate = [NSURL fileURLWithPath: storedPath relativeToURL: documentURL.URLByDeletingLastPathComponent];
				if (candidate != nil) {
					NSString *candidatePath = candidate.standardizedURL.path;
					if (MADFileSystemPathExists(candidatePath, NULL)) {
						resolved = candidatePath;
						found = YES;
					} else if (candidatePath.length > 0) {
						resolved = candidatePath;
					}
				}
			}
			if (!found && basename.length > 0 && documentURL.isFileURL) {
				NSURL *sibling = [[documentURL URLByDeletingLastPathComponent] URLByAppendingPathComponent: basename];
				if (MADFileSystemPathExists(sibling.path, NULL)) {
					resolved = sibling.path;
					found = YES;
				}
			}
			if (!found && storedPath.length > 0 && storedPath.isAbsolutePath && documentURL.isFileURL) {
				NSURL *candidate = [NSURL fileURLWithPath: storedPath relativeToURL: documentURL.URLByDeletingLastPathComponent];
				if (candidate != nil) resolved = candidate.standardizedURL.path;
			}
			if (resolved.length == 0) {
				if (error) *error = MADQLPersistError(@"unresolved_source",
					[NSString stringWithFormat: @"The SQLite source '%@' has no resolvable file.", source.logicalName]);
				return nil;
			}
			result[source.logicalName] = [[MADQLSourceDescriptor alloc] initWithLogicalName: source.logicalName
																			  driverToken: @"sqlite3"
																					 host: nil
																					 port: 0
																				 database: nil
																				 instance: nil
																				 filePath: resolved];
			continue;
		}
		if (source.host.length == 0) {
			if (error) *error = MADQLPersistError(@"unresolved_source",
				[NSString stringWithFormat: @"The source '%@' has no stored host.", source.logicalName]);
			return nil;
		}
		NSInteger port = source.port;
		if (port <= 0) port = [MADQLSourceDescriptor defaultPortForDriverToken: token];
		NSString *instance = [token isEqualToString: @"sqlserver"] ? source.instance : nil;
		if (instance.length > 0 && [instance isEqualToString: source.host]) instance = nil;
		result[source.logicalName] = [[MADQLSourceDescriptor alloc] initWithLogicalName: source.logicalName
																		  driverToken: token
																				 host: source.host
																				 port: port
																			 database: source.databaseName
																			 instance: instance
																			 filePath: nil];
	}
	return result;
}

@end

#pragma mark - Digest helpers


#pragma mark - Persisted rows snapshot

@interface MADQLPersistedRows : NSObject
@property (nonatomic) NSInteger formatVersion;
@property (nonatomic) NSInteger languageVersion;
@property (copy, nonatomic) NSString *definitionDigest;
@property (copy, nonatomic) NSString *rootNodeID;
@property (copy, nonatomic) NSString *canonicalText;
@property (strong, nonatomic) NSMutableArray<NSDictionary *> *sources;
@property (strong, nonatomic) NSMutableArray<NSDictionary *> *parameters;
@property (strong, nonatomic) NSMutableArray<NSDictionary *> *nodes;
@property (strong, nonatomic) NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *> *itemsByNode;
@property (strong, nonatomic) NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *> *relationsByNode;
@property (strong, nonatomic) NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *> *outputsByNode;
@property (strong, nonatomic) NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *> *orderKeysByNode;
@property (strong, nonatomic) NSMutableDictionary<NSNumber *, NSDictionary *> *expressionsByID;
@property (strong, nonatomic) NSMutableDictionary<NSNumber *, NSMutableArray<NSDictionary *> *> *argumentsByExpression;
@property (strong, nonatomic) NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *> *pathsByOwnerKey;
@property (strong, nonatomic) NSMutableDictionary<NSString *, NSDictionary *> *queryExtensionsByNodeID;
@property (strong, nonatomic) NSMutableDictionary<NSNumber *, NSDictionary *> *expressionExtensionsByID;
@end
@implementation MADQLPersistedRows
@end

static NSString *MADQLPathOwnerKey(NSInteger ownerKind, int64_t ownerID) {
	return [NSString stringWithFormat: @"%ld:%lld", (long)ownerKind, (long long)ownerID];
}

#pragma mark - Read rows from a database

static BOOL MADQLReadRowsFromDatabase(sqlite3 *database, MADQLPersistedRows **outRows, NSError **error) {
	MADQLPersistedRows *rows = [[MADQLPersistedRows alloc] init];
	rows.sources = [NSMutableArray array];
	rows.parameters = [NSMutableArray array];
	rows.nodes = [NSMutableArray array];
	rows.itemsByNode = [NSMutableDictionary dictionary];
	rows.relationsByNode = [NSMutableDictionary dictionary];
	rows.outputsByNode = [NSMutableDictionary dictionary];
	rows.orderKeysByNode = [NSMutableDictionary dictionary];
	rows.expressionsByID = [NSMutableDictionary dictionary];
	rows.argumentsByExpression = [NSMutableDictionary dictionary];
	rows.pathsByOwnerKey = [NSMutableDictionary dictionary];
	rows.queryExtensionsByNodeID = [NSMutableDictionary dictionary];
	rows.expressionExtensionsByID = [NSMutableDictionary dictionary];

	sqlite3_stmt *statement = NULL;
	// Program marker.
	NSString *programSQL = @"SELECT \"identifier\", \"formatVersion\", \"languageVersion\", \"definitionDigest\", \"rootNodeID\", \"canonicalText\" FROM \"RptqMADQLProgram\";";
	if (sqlite3_prepare_v2(database, programSQL.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
		if (error) *error = MADQLPersistSQLiteError(database, @"Could not read the MADQL program marker");
		return NO;
	}
	int programCount = 0;
	int64_t markerIdentifier = 0;
	while (sqlite3_step(statement) == SQLITE_ROW) {
		programCount++;
		if (programCount == 1) {
			markerIdentifier = sqlite3_column_int64(statement, 0);
			rows.formatVersion = sqlite3_column_int64(statement, 1);
			rows.languageVersion = sqlite3_column_int64(statement, 2);
			rows.definitionDigest = MADQLColumnText(statement, 3) ?: @"";
			rows.rootNodeID = MADQLColumnText(statement, 4) ?: @"";
			rows.canonicalText = MADQLColumnText(statement, 5) ?: @"";
		}
	}
	sqlite3_finalize(statement);
	if (programCount != 1 || markerIdentifier != 1) {
		if (error) *error = MADQLPersistError(@"missing_program_marker",
			[NSString stringWithFormat: @"A revision-5 store must carry exactly one MADQL program marker with identifier 1 (found %d).", programCount]);
		return NO;
	}
	for (NSString *programTable in @[@"RptqMADQLSource", @"RptqMADQLParameter", @"RptqMADQLQueryNode"]) {
		NSString *foreignSQL = [[NSString alloc] initWithFormat:
			@"SELECT 1 FROM \"%@\" WHERE \"programID\" <> 1 LIMIT 1;", programTable];
		sqlite3_stmt *foreign = NULL;
		if (sqlite3_prepare_v2(database, foreignSQL.UTF8String, -1, &foreign, NULL) != SQLITE_OK) {
			if (error) *error = MADQLPersistSQLiteError(database, @"Could not inspect MADQL program ownership");
			return NO;
		}
		BOOL hasForeign = sqlite3_step(foreign) == SQLITE_ROW;
		sqlite3_finalize(foreign);
		if (hasForeign) {
			if (error) *error = MADQLPersistError(@"foreign_program_rows",
				[NSString stringWithFormat: @"The revision-5 store has rows in '%@' that belong to another program.", programTable]);
			return NO;
		}
	}

	// Sources.
	NSString *sourceSQL = @"SELECT \"identifier\", \"ordinal\", \"logicalName\", \"logicalNameQuoted\", \"databaseID\" FROM \"RptqMADQLSource\" WHERE \"programID\" = 1 ORDER BY \"ordinal\";";
	if (sqlite3_prepare_v2(database, sourceSQL.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
		if (error) *error = MADQLPersistSQLiteError(database, @"Could not read MADQL sources");
		return NO;
	}
	while (sqlite3_step(statement) == SQLITE_ROW) {
		[rows.sources addObject: @{
			@"identifier": @(sqlite3_column_int64(statement, 0)),
			@"ordinal": @(sqlite3_column_int64(statement, 1)),
			@"logicalName": MADQLColumnText(statement, 2) ?: @"",
			@"logicalNameQuoted": @(sqlite3_column_int64(statement, 3)),
			@"databaseID": @(sqlite3_column_int64(statement, 4)),
		}];
	}
	sqlite3_finalize(statement);

	// Parameters.
	NSString *parameterSQL = @"SELECT \"identifier\", \"ordinal\", \"name\", \"nameQuoted\", \"typeKind\", \"precision\", \"scale\", \"nullable\" FROM \"RptqMADQLParameter\" WHERE \"programID\" = 1 ORDER BY \"ordinal\";";
	if (sqlite3_prepare_v2(database, parameterSQL.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
		if (error) *error = MADQLPersistSQLiteError(database, @"Could not read MADQL parameters");
		return NO;
	}
	while (sqlite3_step(statement) == SQLITE_ROW) {
		[rows.parameters addObject: @{
			@"identifier": @(sqlite3_column_int64(statement, 0)),
			@"ordinal": @(sqlite3_column_int64(statement, 1)),
			@"name": MADQLColumnText(statement, 2) ?: @"",
			@"nameQuoted": @(sqlite3_column_int64(statement, 3)),
			@"typeKind": @(sqlite3_column_int64(statement, 4)),
			@"precision": @(sqlite3_column_int64(statement, 5)),
			@"scale": @(sqlite3_column_int64(statement, 6)),
			@"nullable": @(sqlite3_column_int64(statement, 7)),
		}];
	}
	sqlite3_finalize(statement);

	// Query nodes.
	NSString *nodeSQL = @"SELECT \"nodeID\", \"scopeParentNodeID\", \"kind\", \"name\", \"nameQuoted\", \"distinct\", \"queryID\", \"projectionMode\", \"ordinal\", \"spanStart\", \"spanEnd\" FROM \"RptqMADQLQueryNode\" WHERE \"programID\" = 1 ORDER BY \"ordinal\";";
	if (sqlite3_prepare_v2(database, nodeSQL.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
		if (error) *error = MADQLPersistSQLiteError(database, @"Could not read MADQL query nodes");
		return NO;
	}
	while (sqlite3_step(statement) == SQLITE_ROW) {
		NSMutableDictionary *node = [NSMutableDictionary dictionary];
		node[@"nodeID"] = MADQLColumnText(statement, 0) ?: @"";
		node[@"scopeParentNodeID"] = MADQLColumnIsNull(statement, 1) ? [NSNull null] : (MADQLColumnText(statement, 1) ?: @"");
		node[@"kind"] = @(sqlite3_column_int64(statement, 2));
		node[@"name"] = MADQLColumnIsNull(statement, 3) ? [NSNull null] : (MADQLColumnText(statement, 3) ?: @"");
		node[@"nameQuoted"] = @(sqlite3_column_int64(statement, 4));
		node[@"distinct"] = @(sqlite3_column_int64(statement, 5));
		node[@"queryID"] = @(sqlite3_column_int64(statement, 6));
		node[@"projectionMode"] = @(sqlite3_column_int64(statement, 7));
		node[@"ordinal"] = @(sqlite3_column_int64(statement, 8));
		node[@"spanStart"] = MADQLColumnIsNull(statement, 9) ? [NSNull null] : @(sqlite3_column_int64(statement, 9));
		node[@"spanEnd"] = MADQLColumnIsNull(statement, 10) ? [NSNull null] : @(sqlite3_column_int64(statement, 10));
		[rows.nodes addObject: node];
	}
	sqlite3_finalize(statement);

	// Select items.
	NSString *itemSQL = @"SELECT \"identifier\", \"nodeID\", \"ordinal\", \"kind\", \"starQualifier\", \"starQualifierQuoted\", \"expressionID\", \"alias\", \"aliasQuoted\", \"aliasWasExplicitAS\" FROM \"RptqMADQLSelectItem\" ORDER BY \"nodeID\", \"ordinal\";";
	if (sqlite3_prepare_v2(database, itemSQL.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
		if (error) *error = MADQLPersistSQLiteError(database, @"Could not read MADQL select items");
		return NO;
	}
	while (sqlite3_step(statement) == SQLITE_ROW) {
		NSString *nodeID = MADQLColumnText(statement, 1) ?: @"";
		NSMutableDictionary *item = [NSMutableDictionary dictionary];
		item[@"identifier"] = @(sqlite3_column_int64(statement, 0));
		item[@"nodeID"] = nodeID;
		item[@"ordinal"] = @(sqlite3_column_int64(statement, 2));
		item[@"kind"] = @(sqlite3_column_int64(statement, 3));
		item[@"starQualifier"] = MADQLColumnIsNull(statement, 4) ? [NSNull null] : (MADQLColumnText(statement, 4) ?: @"");
		item[@"starQualifierQuoted"] = @(sqlite3_column_int64(statement, 5));
		item[@"expressionID"] = MADQLColumnIsNull(statement, 6) ? [NSNull null] : @(sqlite3_column_int64(statement, 6));
		item[@"alias"] = MADQLColumnIsNull(statement, 7) ? [NSNull null] : (MADQLColumnText(statement, 7) ?: @"");
		item[@"aliasQuoted"] = @(sqlite3_column_int64(statement, 8));
		item[@"aliasWasExplicitAS"] = @(sqlite3_column_int64(statement, 9));
		NSMutableArray *list = rows.itemsByNode[nodeID];
		if (list == nil) { list = [NSMutableArray array]; rows.itemsByNode[nodeID] = list; }
		[list addObject: item];
	}
	sqlite3_finalize(statement);

	// Relations.
	NSString *relationSQL = @"SELECT \"identifier\", \"nodeID\", \"ordinal\", \"parentRelationID\", \"childRole\", \"kind\", \"sourceID\", \"targetNodeID\", \"alias\", \"aliasQuoted\", \"aliasWasExplicit\", \"joinType\", \"onExpressionID\", \"explicitParentheses\" FROM \"RptqMADQLRelation\" ORDER BY \"nodeID\", \"ordinal\";";
	if (sqlite3_prepare_v2(database, relationSQL.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
		if (error) *error = MADQLPersistSQLiteError(database, @"Could not read MADQL relations");
		return NO;
	}
	while (sqlite3_step(statement) == SQLITE_ROW) {
		NSString *nodeID = MADQLColumnText(statement, 1) ?: @"";
		NSMutableDictionary *relation = [NSMutableDictionary dictionary];
		relation[@"identifier"] = @(sqlite3_column_int64(statement, 0));
		relation[@"nodeID"] = nodeID;
		relation[@"ordinal"] = @(sqlite3_column_int64(statement, 2));
		relation[@"parentRelationID"] = MADQLColumnIsNull(statement, 3) ? [NSNull null] : @(sqlite3_column_int64(statement, 3));
		relation[@"childRole"] = @(sqlite3_column_int64(statement, 4));
		relation[@"kind"] = @(sqlite3_column_int64(statement, 5));
		relation[@"sourceID"] = MADQLColumnIsNull(statement, 6) ? [NSNull null] : @(sqlite3_column_int64(statement, 6));
		relation[@"targetNodeID"] = MADQLColumnIsNull(statement, 7) ? [NSNull null] : (MADQLColumnText(statement, 7) ?: @"");
		relation[@"alias"] = MADQLColumnIsNull(statement, 8) ? [NSNull null] : (MADQLColumnText(statement, 8) ?: @"");
		relation[@"aliasQuoted"] = @(sqlite3_column_int64(statement, 9));
		relation[@"aliasWasExplicit"] = @(sqlite3_column_int64(statement, 10));
		relation[@"joinType"] = @(sqlite3_column_int64(statement, 11));
		relation[@"onExpressionID"] = MADQLColumnIsNull(statement, 12) ? [NSNull null] : @(sqlite3_column_int64(statement, 12));
		relation[@"explicitParentheses"] = @(sqlite3_column_int64(statement, 13));
		NSMutableArray *list = rows.relationsByNode[nodeID];
		if (list == nil) { list = [NSMutableArray array]; rows.relationsByNode[nodeID] = list; }
		[list addObject: relation];
	}
	sqlite3_finalize(statement);

	// Outputs.
	NSString *outputSQL = @"SELECT \"identifier\", \"nodeID\", \"ordinal\", \"outputIdentifier\", \"key\", \"keyQuoted\", \"valueKind\", \"decimalScale\", \"nullable\", \"fieldID\" FROM \"RptqMADQLOutput\" ORDER BY \"nodeID\", \"ordinal\";";
	if (sqlite3_prepare_v2(database, outputSQL.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
		if (error) *error = MADQLPersistSQLiteError(database, @"Could not read MADQL outputs");
		return NO;
	}
	while (sqlite3_step(statement) == SQLITE_ROW) {
		NSString *nodeID = MADQLColumnText(statement, 1) ?: @"";
		NSMutableDictionary *output = [NSMutableDictionary dictionary];
		output[@"identifier"] = @(sqlite3_column_int64(statement, 0));
		output[@"nodeID"] = nodeID;
		output[@"ordinal"] = @(sqlite3_column_int64(statement, 2));
		output[@"outputIdentifier"] = MADQLColumnText(statement, 3) ?: @"";
		output[@"key"] = MADQLColumnText(statement, 4) ?: @"";
		output[@"keyQuoted"] = @(sqlite3_column_int64(statement, 5));
		output[@"valueKind"] = @(sqlite3_column_int64(statement, 6));
		output[@"decimalScale"] = @(sqlite3_column_int64(statement, 7));
		output[@"nullable"] = @(sqlite3_column_int64(statement, 8));
		output[@"fieldID"] = @(sqlite3_column_int64(statement, 9));
		NSMutableArray *list = rows.outputsByNode[nodeID];
		if (list == nil) { list = [NSMutableArray array]; rows.outputsByNode[nodeID] = list; }
		[list addObject: output];
	}
	sqlite3_finalize(statement);

	// Order keys.
	NSString *orderSQL = @"SELECT \"identifier\", \"nodeID\", \"kind\", \"ordinal\", \"direction\", \"nullsPlacement\", \"nullsWasExplicit\" FROM \"RptqMADQLOrderKey\" ORDER BY \"nodeID\", \"kind\", \"ordinal\";";
	if (sqlite3_prepare_v2(database, orderSQL.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
		if (error) *error = MADQLPersistSQLiteError(database, @"Could not read MADQL order keys");
		return NO;
	}
	while (sqlite3_step(statement) == SQLITE_ROW) {
		NSString *nodeID = MADQLColumnText(statement, 1) ?: @"";
		NSMutableDictionary *key = [NSMutableDictionary dictionary];
		key[@"identifier"] = @(sqlite3_column_int64(statement, 0));
		key[@"nodeID"] = nodeID;
		key[@"kind"] = @(sqlite3_column_int64(statement, 2));
		key[@"ordinal"] = @(sqlite3_column_int64(statement, 3));
		key[@"direction"] = @(sqlite3_column_int64(statement, 4));
		key[@"nullsPlacement"] = @(sqlite3_column_int64(statement, 5));
		key[@"nullsWasExplicit"] = @(sqlite3_column_int64(statement, 6));
		NSMutableArray *list = rows.orderKeysByNode[nodeID];
		if (list == nil) { list = [NSMutableArray array]; rows.orderKeysByNode[nodeID] = list; }
		[list addObject: key];
	}
	sqlite3_finalize(statement);

	// Expressions.
	NSString *exprSQL = @"SELECT \"identifier\", \"nodeID\", \"ownerKind\", \"ownerID\", \"kind\", \"operation\", \"literalKind\", \"literalText\", \"literalBoolean\", \"parameterName\", \"aggregateKind\", \"aggregateDistinct\", \"aggregateStar\", \"operandID\", \"leftID\", \"rightID\", \"elseID\" FROM \"RptqMADQLExpression\" ORDER BY \"identifier\";";
	if (sqlite3_prepare_v2(database, exprSQL.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
		if (error) *error = MADQLPersistSQLiteError(database, @"Could not read MADQL expressions");
		return NO;
	}
	while (sqlite3_step(statement) == SQLITE_ROW) {
		NSMutableDictionary *expr = [NSMutableDictionary dictionary];
		expr[@"identifier"] = @(sqlite3_column_int64(statement, 0));
		expr[@"nodeID"] = MADQLColumnText(statement, 1) ?: @"";
		expr[@"ownerKind"] = @(sqlite3_column_int64(statement, 2));
		expr[@"ownerID"] = @(sqlite3_column_int64(statement, 3));
		expr[@"kind"] = @(sqlite3_column_int64(statement, 4));
		expr[@"operation"] = @(sqlite3_column_int64(statement, 5));
		expr[@"literalKind"] = @(sqlite3_column_int64(statement, 6));
		expr[@"literalText"] = MADQLColumnIsNull(statement, 7) ? [NSNull null] : (MADQLColumnText(statement, 7) ?: @"");
		expr[@"literalBoolean"] = @(sqlite3_column_int64(statement, 8));
		expr[@"parameterName"] = MADQLColumnIsNull(statement, 9) ? [NSNull null] : (MADQLColumnText(statement, 9) ?: @"");
		expr[@"aggregateKind"] = @(sqlite3_column_int64(statement, 10));
		expr[@"aggregateDistinct"] = @(sqlite3_column_int64(statement, 11));
		expr[@"aggregateStar"] = @(sqlite3_column_int64(statement, 12));
		expr[@"operandID"] = MADQLColumnIsNull(statement, 13) ? [NSNull null] : @(sqlite3_column_int64(statement, 13));
		expr[@"leftID"] = MADQLColumnIsNull(statement, 14) ? [NSNull null] : @(sqlite3_column_int64(statement, 14));
		expr[@"rightID"] = MADQLColumnIsNull(statement, 15) ? [NSNull null] : @(sqlite3_column_int64(statement, 15));
		expr[@"elseID"] = MADQLColumnIsNull(statement, 16) ? [NSNull null] : @(sqlite3_column_int64(statement, 16));
		rows.expressionsByID[expr[@"identifier"]] = expr;
	}
	sqlite3_finalize(statement);

	NSString *argSQL = @"SELECT \"expressionID\", \"ordinal\", \"argumentID\" FROM \"RptqMADQLExpressionArgument\" ORDER BY \"expressionID\", \"ordinal\";";
	if (sqlite3_prepare_v2(database, argSQL.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
		if (error) *error = MADQLPersistSQLiteError(database, @"Could not read MADQL expression arguments");
		return NO;
	}
	while (sqlite3_step(statement) == SQLITE_ROW) {
		NSNumber *expressionID = @(sqlite3_column_int64(statement, 0));
		NSMutableArray *list = rows.argumentsByExpression[expressionID];
		if (list == nil) { list = [NSMutableArray array]; rows.argumentsByExpression[expressionID] = list; }
		[list addObject: @{
			@"ordinal": @(sqlite3_column_int64(statement, 1)),
			@"argumentID": @(sqlite3_column_int64(statement, 2)),
		}];
	}
	sqlite3_finalize(statement);

	NSString *pathSQL = @"SELECT \"ownerKind\", \"ownerID\", \"ordinal\", \"component\", \"quoted\" FROM \"RptqMADQLNamePath\" ORDER BY \"ownerKind\", \"ownerID\", \"ordinal\";";
	if (sqlite3_prepare_v2(database, pathSQL.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
		if (error) *error = MADQLPersistSQLiteError(database, @"Could not read MADQL identifier paths");
		return NO;
	}
	while (sqlite3_step(statement) == SQLITE_ROW) {
		NSString *key = MADQLPathOwnerKey(sqlite3_column_int64(statement, 0), sqlite3_column_int64(statement, 1));
		NSMutableArray *list = rows.pathsByOwnerKey[key];
		if (list == nil) { list = [NSMutableArray array]; rows.pathsByOwnerKey[key] = list; }
		[list addObject: @{
			@"ordinal": @(sqlite3_column_int64(statement, 2)),
			@"component": MADQLColumnText(statement, 3) ?: @"",
			@"quoted": @(sqlite3_column_int64(statement, 4)),
		}];
	}
	sqlite3_finalize(statement);

	if (rows.languageVersion == MADQLDocumentLanguageVersionExtended) {
		for (NSString *table in MADQLStoreExtendedTableNames()) {
			const char *probeSQL = [[NSString alloc] initWithFormat: @"SELECT 1 FROM \"%@\" LIMIT 0;", table].UTF8String;
			sqlite3_stmt *probe = NULL;
			if (sqlite3_prepare_v2(database, probeSQL, -1, &probe, NULL) != SQLITE_OK) {
				if (error) *error = MADQLPersistError(@"missing_extension_table",
					[NSString stringWithFormat: @"The revision-5 language version 2 store is missing the required table '%@'.", table]);
				return NO;
			}
			sqlite3_finalize(probe);
		}
		NSString *queryExtensionSQL = @"SELECT \"nodeID\", \"programID\", \"setOperation\", \"leftNodeID\", \"rightNodeID\" FROM \"RptqMADQLQueryExtension\" ORDER BY \"nodeID\";";
		if (sqlite3_prepare_v2(database, queryExtensionSQL.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
			if (error) *error = MADQLPersistSQLiteError(database, @"Could not read MADQL query extensions");
			return NO;
		}
		while (sqlite3_step(statement) == SQLITE_ROW) {
			NSString *nodeID = MADQLColumnText(statement, 0) ?: @"";
			rows.queryExtensionsByNodeID[nodeID] = @{
				@"nodeID": nodeID,
				@"programID": @(sqlite3_column_int64(statement, 1)),
				@"setOperation": @(sqlite3_column_int64(statement, 2)),
				@"leftNodeID": MADQLColumnIsNull(statement, 3) ? [NSNull null] : (MADQLColumnText(statement, 3) ?: @""),
				@"rightNodeID": MADQLColumnIsNull(statement, 4) ? [NSNull null] : (MADQLColumnText(statement, 4) ?: @""),
			};
		}
		sqlite3_finalize(statement);
		NSString *expressionExtensionSQL = @"SELECT \"expressionID\", \"programID\", \"scalarFunction\", \"castTypeKind\", \"castPrecision\", \"castScale\" FROM \"RptqMADQLExpressionExtension\" ORDER BY \"expressionID\";";
		if (sqlite3_prepare_v2(database, expressionExtensionSQL.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
			if (error) *error = MADQLPersistSQLiteError(database, @"Could not read MADQL expression extensions");
			return NO;
		}
		while (sqlite3_step(statement) == SQLITE_ROW) {
			NSNumber *expressionID = @(sqlite3_column_int64(statement, 0));
			rows.expressionExtensionsByID[expressionID] = @{
				@"identifier": expressionID,
				@"programID": @(sqlite3_column_int64(statement, 1)),
				@"scalarFunction": @(sqlite3_column_int64(statement, 2)),
				@"castTypeKind": @(sqlite3_column_int64(statement, 3)),
				@"castPrecision": @(sqlite3_column_int64(statement, 4)),
				@"castScale": @(sqlite3_column_int64(statement, 5)),
			};
		}
		sqlite3_finalize(statement);
	} else {
		// Language version 1 documents have no extension rows.  The writer may
		// create empty extension tables for a uniform revision-5 schema, but any
		// row in them means the marker and structure disagree.
		for (NSString *table in MADQLStoreExtendedTableNames()) {
			NSString *probeSQL = [[NSString alloc] initWithFormat: @"SELECT 1 FROM \"%@\" LIMIT 1;", table];
			sqlite3_stmt *probe = NULL;
			if (sqlite3_prepare_v2(database, probeSQL.UTF8String, -1, &probe, NULL) == SQLITE_OK) {
				BOOL hasRow = sqlite3_step(probe) == SQLITE_ROW;
				sqlite3_finalize(probe);
				if (hasRow) {
					if (error) *error = MADQLPersistError(@"unexpected_extension_row",
						[NSString stringWithFormat: @"A language version 1 MADQL definition contains rows in '%@'.", table]);
					return NO;
				}
			}
		}
	}

	if (outRows != NULL) *outRows = rows;
	return YES;
}

#pragma mark - Rebuilder context

@interface MADQLRebuildContext : NSObject
@property (strong, nonatomic) MADQLPersistedRows *rows;
@property (strong, nonatomic) NSMutableDictionary<NSString *, MADQLSelectQuery *> *queriesByNodeID;
@property (strong, nonatomic) NSMutableSet<NSNumber *> *materializedExpressions;
@property (strong, nonatomic) NSMutableSet<NSNumber *> *claimedExpressions;
@property (strong, nonatomic) NSMutableSet<NSNumber *> *visitingExpressions;
@property (strong, nonatomic) NSMutableSet<NSString *> *claimedPathKeys;
@property (strong, nonatomic) NSMutableSet<NSNumber *> *claimedExtensionKeys;
@property (strong, nonatomic) NSMutableDictionary<NSValue *, NSDictionary *> *relationInfoByPointer;
@property (strong, nonatomic) NSError *error;
@end
@implementation MADQLRebuildContext
@end

static MADQLName * _Nullable MADQLPathName(MADQLRebuildContext *context, NSInteger ownerKind, int64_t ownerID) {
	NSString *ownerKey = MADQLPathOwnerKey(ownerKind, ownerID);
	NSMutableArray<NSDictionary *> *components = context.rows.pathsByOwnerKey[ownerKey];
	if (components.count == 0) return nil;
	if (context.claimedPathKeys == nil) context.claimedPathKeys = [NSMutableSet set];
	NSMutableArray<MADQLIdentifier *> *identifiers = [NSMutableArray arrayWithCapacity: components.count];
	NSUInteger expected = 0;
	for (NSDictionary *component in components) {
		if ([component[@"ordinal"] unsignedIntegerValue] != expected) return nil;
		expected++;
		[identifiers addObject: [[MADQLIdentifier alloc] initWithText: component[@"component"]
															  quoted: [component[@"quoted"] boolValue]
																span: nil]];
	}
	MADQLName *name = [[MADQLName alloc] initWithComponents: identifiers span: nil];
	if (name != nil) [context.claimedPathKeys addObject: ownerKey];
	return name;
}

static MADQLExpression * _Nullable MADQLMaterializeExpression(MADQLRebuildContext *context, int64_t expressionID,
															  NSString *expectedNodeID, NSError **error);

static MADQLExpression * _Nullable MADQLMaterializeChild(MADQLRebuildContext *context, id value,
														 NSString *nodeID, NSString *slot,
														 int64_t parentExpressionID, NSError **error) {
	if (value == nil || value == [NSNull null]) return nil;
	NSDictionary *row = context.rows.expressionsByID[value];
	if (row == nil) {
		if (error) *error = MADQLPersistError(@"dangling_expression",
			[NSString stringWithFormat: @"Expression %@ references a missing %@ expression.", nodeID, slot]);
		return nil;
	}
	if (![row[@"nodeID"] isEqualToString: nodeID]) {
		if (error) *error = MADQLPersistError(@"cross_node_expression",
			[NSString stringWithFormat: @"Expression %@ references an expression owned by another node.", nodeID]);
		return nil;
	}
	NSNumber *childKey = @([(NSNumber *)value longLongValue]);
	if ([context.visitingExpressions containsObject: childKey]) {
		if (error) *error = MADQLPersistError(@"expression_cycle",
			[NSString stringWithFormat: @"Expression %@ participates in a cycle.", value]);
		return nil;
	}
	if ([context.materializedExpressions containsObject: childKey]) {
		if (error) *error = MADQLPersistError(@"shared_expression",
			[NSString stringWithFormat: @"Expression %@ is reachable from more than one parent.", value]);
		return nil;
	}
	if ([row[@"ownerKind"] integerValue] != -1 ||
		[row[@"ownerID"] longLongValue] != parentExpressionID) {
		if (error) *error = MADQLPersistError(@"invalid_expression_owner",
			[NSString stringWithFormat: @"Child expression %@ of '%@' names a different owner.", value, nodeID]);
		return nil;
	}
	return MADQLMaterializeExpression(context, [(NSNumber *)value longLongValue], nodeID, error);
}

static BOOL MADQLClaimExpression(MADQLRebuildContext *context, int64_t expressionID, NSError **error) {
	NSNumber *key = @(expressionID);
	if ([context.claimedExpressions containsObject: key]) {
		if (error) *error = MADQLPersistError(@"shared_expression",
			[NSString stringWithFormat: @"Expression %lld is referenced more than once.", (long long)expressionID]);
		return NO;
	}
	[context.claimedExpressions addObject: key];
	return YES;
}

static BOOL MADQLValidateExpressionShape(MADQLExpression *expr, NSInteger languageVersion, NSError **error) {
	BOOL hasOperand = expr.operand != nil;
	BOOL hasLeft = expr.left != nil;
	BOOL hasRight = expr.right != nil;
	BOOL hasElse = expr.elseExpression != nil;
	NSUInteger args = expr.arguments.count;
	NSInteger op = expr.operation;
	BOOL ok = NO;
	switch (expr.kind) {
		case MADQLExpressionKindReference:
		case MADQLExpressionKindParameter:
		case MADQLExpressionKindLiteral:
			ok = !hasOperand && !hasLeft && !hasRight && !hasElse && args == 0 && op == MADQLExpressionOperatorNone;
			break;
		case MADQLExpressionKindUnary:
			ok = hasOperand && !hasLeft && !hasRight && !hasElse && args == 0 &&
				(op == MADQLExpressionOperatorUnaryPlus || op == MADQLExpressionOperatorUnaryMinus);
			break;
		case MADQLExpressionKindBinary:
			ok = !hasOperand && hasLeft && hasRight && !hasElse && args == 0 &&
				(op >= MADQLExpressionOperatorAdd && op <= MADQLExpressionOperatorDivide);
			if (!ok && languageVersion >= MADQLDocumentLanguageVersionExtended &&
				!hasOperand && hasLeft && hasRight && !hasElse && args == 0 &&
				op == MADQLExpressionOperatorRemainder) ok = YES;
			break;
		case MADQLExpressionKindComparison:
			ok = !hasOperand && hasLeft && hasRight && !hasElse && args == 0 &&
				(op >= MADQLExpressionOperatorEqual && op <= MADQLExpressionOperatorGreaterThanOrEqual);
			break;
		case MADQLExpressionKindLogical:
			ok = !hasOperand && hasLeft && hasRight && !hasElse && args == 0 &&
				(op == MADQLExpressionOperatorAnd || op == MADQLExpressionOperatorOr);
			break;
		case MADQLExpressionKindNot:
			ok = hasOperand && !hasLeft && !hasRight && !hasElse && args == 0 && op == MADQLExpressionOperatorNone;
			break;
		case MADQLExpressionKindIsNull:
			ok = hasOperand && !hasLeft && !hasRight && !hasElse && args == 0 &&
				(op == MADQLExpressionOperatorIsNull || op == MADQLExpressionOperatorIsNotNull);
			break;
		case MADQLExpressionKindInList:
			ok = hasOperand && !hasLeft && !hasRight && !hasElse && args >= 1 &&
				(op == MADQLExpressionOperatorIn || op == MADQLExpressionOperatorNotIn);
			break;
		case MADQLExpressionKindBetween:
			ok = hasOperand && hasLeft && hasRight && !hasElse && args == 0 &&
				(op == MADQLExpressionOperatorBetween || op == MADQLExpressionOperatorNotBetween);
			break;
		case MADQLExpressionKindLike:
			ok = !hasOperand && hasLeft && hasRight && !hasElse && args == 0 &&
				(op == MADQLExpressionOperatorLike || op == MADQLExpressionOperatorNotLike);
			break;
		case MADQLExpressionKindAggregate: {
			NSInteger aggregateKind = expr.aggregateKind;
			ok = !hasLeft && !hasRight && !hasElse && args == 0 && op == MADQLExpressionOperatorNone &&
				aggregateKind >= MADQLAggregateKindCount && aggregateKind <= MADQLAggregateKindAverage &&
				(expr.aggregateStar ? (!hasOperand && expr.aggregateKind == MADQLAggregateKindCount && !expr.aggregateDistinct)
									: hasOperand);
			break;
		}
		case MADQLExpressionKindCoalesce:
			ok = !hasOperand && !hasLeft && !hasRight && !hasElse && args >= 2 && op == MADQLExpressionOperatorNone;
			break;
		case MADQLExpressionKindCase:
			ok = !hasOperand && !hasLeft && !hasRight && hasElse && args >= 2 && (args % 2) == 0 &&
				op == MADQLExpressionOperatorNone;
			break;
		case MADQLExpressionKindFunction: {
			if (languageVersion < MADQLDocumentLanguageVersionExtended) break;
			NSInteger functionKind = expr.scalarFunction;
			if (functionKind < MADQLScalarFunctionAbs || functionKind > MADQLScalarFunctionSubstring) break;
			NSUInteger expectedMin = 1, expectedMax = 1;
			if (functionKind == MADQLScalarFunctionRound) { expectedMin = 1; expectedMax = 2; }
			else if (functionKind == MADQLScalarFunctionNullIf) { expectedMin = 2; expectedMax = 2; }
			else if (functionKind == MADQLScalarFunctionSubstring) { expectedMin = 2; expectedMax = 3; }
			ok = !hasOperand && !hasLeft && !hasRight && !hasElse && op == MADQLExpressionOperatorNone &&
				args >= expectedMin && args <= expectedMax;
			break;
		}
		case MADQLExpressionKindCast: {
			if (languageVersion < MADQLDocumentLanguageVersionExtended) break;
			NSInteger typeKind = expr.castTypeKind;
			if (typeKind < MADQLParameterTypeKindInteger || typeKind > MADQLParameterTypeKindTimestamptz) break;
			BOOL decimalValid = YES;
			if (typeKind == MADQLParameterTypeKindDecimal) {
				decimalValid = (expr.castPrecision >= 1 && expr.castPrecision <= 38 &&
								expr.castScale <= expr.castPrecision);
			} else {
				decimalValid = (expr.castPrecision == 0 && expr.castScale == 0);
			}
			ok = hasOperand && !hasLeft && !hasRight && !hasElse && args == 0 &&
				op == MADQLExpressionOperatorNone && decimalValid;
			break;
		}
	}
	if (!ok) {
		if (error) *error = MADQLPersistError(@"invalid_expression",
			[NSString stringWithFormat: @"Expression kind %ld has an invalid operator, payload or child shape.", (long)expr.kind]);
		return NO;
	}
	return YES;
}

static MADQLExpression * _Nullable MADQLMaterializeExpression(MADQLRebuildContext *context, int64_t expressionID,
															  NSString *expectedNodeID, NSError **error) {
	NSNumber *key = @(expressionID);
	NSDictionary *row = context.rows.expressionsByID[key];
	if (row == nil) {
		if (error) *error = MADQLPersistError(@"dangling_expression",
			[NSString stringWithFormat: @"Expression %lld does not exist.", (long long)expressionID]);
		return nil;
	}
	if (![row[@"nodeID"] isEqualToString: expectedNodeID]) {
		if (error) *error = MADQLPersistError(@"cross_node_expression",
			[NSString stringWithFormat: @"Expression %lld belongs to another node.", (long long)expressionID]);
		return nil;
	}
	if ([context.visitingExpressions containsObject: key]) {
		if (error) *error = MADQLPersistError(@"expression_cycle",
			[NSString stringWithFormat: @"Expression %lld participates in a cycle.", (long long)expressionID]);
		return nil;
	}
	if ([context.materializedExpressions containsObject: key]) {
		if (error) *error = MADQLPersistError(@"shared_expression",
			[NSString stringWithFormat: @"Expression %lld is reachable from more than one parent.", (long long)expressionID]);
		return nil;
	}
	[context.visitingExpressions addObject: key];
	NSInteger kind = [row[@"kind"] integerValue];
	NSInteger operation = [row[@"operation"] integerValue];
	NSInteger literalKind = [row[@"literalKind"] integerValue];
	BOOL extendedLanguage = (context.rows.languageVersion >= MADQLDocumentLanguageVersionExtended);
	if (kind < MADQLExpressionKindReference ||
		kind > (extendedLanguage ? MADQLExpressionKindCast : MADQLExpressionKindCase)) {
		if (error) *error = MADQLPersistError(@"invalid_expression", @"An expression has an unknown kind.");
		return nil;
	}
	if (operation < MADQLExpressionOperatorNone ||
		operation > (extendedLanguage ? MADQLExpressionOperatorRemainder : MADQLExpressionOperatorNotLike)) {
		if (error) *error = MADQLPersistError(@"invalid_expression", @"An expression has an unknown operator.");
		return nil;
	}
	if (literalKind < MADQLLiteralKindNull || literalKind > MADQLLiteralKindTimestamptz) {
		if (error) *error = MADQLPersistError(@"invalid_expression", @"An expression has an unknown literal kind.");
		return nil;
	}
	MADQLExpression *expr = [[MADQLExpression alloc] init];
	expr.kind = (MADQLExpressionKind)kind;
	expr.operation = (MADQLExpressionOperator)operation;
	expr.literalKind = (MADQLLiteralKind)literalKind;
	expr.literalText = (row[@"literalText"] == [NSNull null]) ? nil : row[@"literalText"];
	expr.literalBoolean = [row[@"literalBoolean"] boolValue];
	expr.parameterName = (row[@"parameterName"] == [NSNull null]) ? nil : row[@"parameterName"];
	expr.aggregateKind = (MADQLAggregateKind)[row[@"aggregateKind"] integerValue];
	expr.aggregateDistinct = [row[@"aggregateDistinct"] boolValue];
	expr.aggregateStar = [row[@"aggregateStar"] boolValue];
	BOOL extendedKind = (kind == MADQLExpressionKindFunction || kind == MADQLExpressionKindCast);
	NSDictionary *extensionRow = context.rows.expressionExtensionsByID[key];
	if (extendedKind) {
		if (extensionRow == nil) {
			if (error) *error = MADQLPersistError(@"invalid_expression",
				@"A scalar function or CAST expression has no extension row.");
			return nil;
		}
		if ([extensionRow[@"programID"] integerValue] != 1) {
			if (error) *error = MADQLPersistError(@"foreign_program_rows",
				@"An expression extension row belongs to another program.");
			return nil;
		}
		expr.scalarFunction = (MADQLScalarFunctionKind)[extensionRow[@"scalarFunction"] integerValue];
		expr.castTypeKind = (MADQLParameterTypeKind)[extensionRow[@"castTypeKind"] integerValue];
		expr.castPrecision = (NSUInteger)[extensionRow[@"castPrecision"] unsignedLongLongValue];
		expr.castScale = (NSUInteger)[extensionRow[@"castScale"] unsignedLongLongValue];
		if (context.claimedExtensionKeys == nil) context.claimedExtensionKeys = [NSMutableSet set];
		[context.claimedExtensionKeys addObject: key];
	} else if (extensionRow != nil) {
		if (error) *error = MADQLPersistError(@"invalid_expression",
			@"An expression extension row belongs to an expression kind that does not use it.");
		return nil;
	}

	if (kind == MADQLExpressionKindReference) {
		MADQLName *name = MADQLPathName(context, 0, expressionID);
		if (name == nil || name.componentCount == 0) {
			if (error) *error = MADQLPersistError(@"invalid_expression", @"A field reference has no name components.");
			return nil;
		}
		expr.name = name;
	} else if (kind == MADQLExpressionKindParameter) {
		if (expr.parameterName.length == 0) {
			if (error) *error = MADQLPersistError(@"invalid_expression", @"A parameter reference has no name.");
			return nil;
		}
	} else if (kind == MADQLExpressionKindLiteral) {
		if (literalKind == MADQLLiteralKindInteger || literalKind == MADQLLiteralKindDecimal) {
			if (expr.literalText.length == 0) {
				if (error) *error = MADQLPersistError(@"invalid_expression", @"A numeric literal has no text.");
				return nil;
			}
		} else if (literalKind == MADQLLiteralKindString || literalKind == MADQLLiteralKindDate ||
				   literalKind == MADQLLiteralKindTime || literalKind == MADQLLiteralKindTimestamp ||
				   literalKind == MADQLLiteralKindTimestamptz) {
			if (expr.literalText == nil) {
				if (error) *error = MADQLPersistError(@"invalid_expression", @"A text or temporal literal has no text.");
				return nil;
			}
		}
	}

	MADQLExpression *operand = MADQLMaterializeChild(context, row[@"operandID"], expectedNodeID, @"operand", expressionID, error);
	if (error != NULL && *error != nil) { return nil; }
	MADQLExpression *left = MADQLMaterializeChild(context, row[@"leftID"], expectedNodeID, @"left", expressionID, error);
	if (error != NULL && *error != nil) { return nil; }
	MADQLExpression *right = MADQLMaterializeChild(context, row[@"rightID"], expectedNodeID, @"right", expressionID, error);
	if (error != NULL && *error != nil) { return nil; }
	MADQLExpression *elseExpression = MADQLMaterializeChild(context, row[@"elseID"], expectedNodeID, @"else", expressionID, error);
	if (error != NULL && *error != nil) { return nil; }
	expr.operand = operand;
	expr.left = left;
	expr.right = right;
	expr.elseExpression = elseExpression;

	NSMutableArray<MADQLExpression *> *arguments = [NSMutableArray array];
	NSArray<NSDictionary *> *argumentRows = context.rows.argumentsByExpression[key];
	NSUInteger expectedOrdinal = 0;
	for (NSDictionary *argumentRow in argumentRows) {
		if ([argumentRow[@"ordinal"] unsignedIntegerValue] != expectedOrdinal) {
			if (error) *error = MADQLPersistError(@"invalid_expression_arguments",
				[NSString stringWithFormat: @"Expression %lld has a gap in its argument ordinals.", (long long)expressionID]);
			return nil;
		}
		expectedOrdinal++;
		id argumentID = argumentRow[@"argumentID"];
		MADQLExpression *argument = MADQLMaterializeChild(context, argumentID, expectedNodeID, @"argument", expressionID, error);
		if (argument == nil) {
			if (error && *error == nil) *error = MADQLPersistError(@"dangling_expression",
				[NSString stringWithFormat: @"Expression %lld has a missing argument.", (long long)expressionID]);
			return nil;
		}
		[arguments addObject: argument];
	}
	expr.arguments = arguments;
	if (!MADQLValidateExpressionShape(expr, context.rows.languageVersion, error)) return nil;

	[context.visitingExpressions removeObject: key];
	[context.materializedExpressions addObject: key];
	[context.claimedExpressions addObject: key];
	return expr;
}

static BOOL MADQLReadListSorted(sqlite3 *database, NSString *sql, NSMutableArray<NSDictionary *> *out, NSError **error);

static BOOL MADQLReadNamePathsForStatement(sqlite3 *database, MADQLPersistedRows *rows, NSError **error);

#pragma mark - Statement reconstruction

static BOOL MADQLBuildStatementFromRows(MADQLPersistedRows *rows, MADQLRebuildContext *context,
										MADQLStatement **outStatement, NSError **error) {
	MADQLRebuildContext *ctx = context;
	ctx.rows = rows;
	ctx.queriesByNodeID = [NSMutableDictionary dictionary];
	ctx.materializedExpressions = [NSMutableSet set];
	ctx.claimedExpressions = [NSMutableSet set];
	ctx.visitingExpressions = [NSMutableSet set];
	ctx.claimedPathKeys = [NSMutableSet set];
	ctx.claimedExtensionKeys = [NSMutableSet set];
	ctx.relationInfoByPointer = [NSMutableDictionary dictionary];

	// Nodes: create query objects first.
	NSMutableDictionary<NSString *, NSDictionary *> *nodeRowByID = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, NSDictionary *> *pendingSetExtensions = [NSMutableDictionary dictionary];
	NSUInteger expectedNodeOrdinal = 0;
	for (NSDictionary *node in rows.nodes) {
		NSString *nodeID = node[@"nodeID"];
		if (nodeID.length == 0 || nodeRowByID[nodeID] != nil) {
			if (error) *error = MADQLPersistError(@"duplicate_node_id", @"A MADQL query node ID is empty or duplicated.");
			return NO;
		}
		if ([node[@"ordinal"] unsignedIntegerValue] != expectedNodeOrdinal) {
			if (error) *error = MADQLPersistError(@"invalid_node_ordinal",
				[NSString stringWithFormat: @"The MADQL query node '%@' has a non-contiguous ordinal.", nodeID]);
			return NO;
		}
		expectedNodeOrdinal++;
		nodeRowByID[nodeID] = node;
		MADQLSelectQuery *query = [[MADQLSelectQuery alloc] init];
		query.nodeID = nodeID;
		query.distinct = [node[@"distinct"] boolValue];
		if (node[@"spanStart"] != [NSNull null] && node[@"spanEnd"] != [NSNull null]) {
			query.span = [MADQLSpan spanWithStartByte: (NSUInteger)[node[@"spanStart"] unsignedLongLongValue]
											 endByte: (NSUInteger)[node[@"spanEnd"] unsignedLongLongValue]];
		}
		ctx.queriesByNodeID[nodeID] = query;
		NSDictionary *extension = rows.queryExtensionsByNodeID[nodeID];
		if (extension != nil) pendingSetExtensions[nodeID] = extension;
	}
	for (NSString *extensionNodeID in rows.queryExtensionsByNodeID) {
		if (ctx.queriesByNodeID[extensionNodeID] == nil) {
			if (error) *error = MADQLPersistError(@"invalid_query_extension",
				[NSString stringWithFormat: @"A query extension row names missing node '%@'.", extensionNodeID]);
			return NO;
		}
	}
	if (pendingSetExtensions.count != rows.queryExtensionsByNodeID.count) {
		if (error) *error = MADQLPersistError(@"orphan_query_extension",
			@"A query extension row is not attached to a query node.");
		return NO;
	}
	for (NSString *nodeID in pendingSetExtensions) {
		NSDictionary *extension = pendingSetExtensions[nodeID];
		MADQLSelectQuery *query = ctx.queriesByNodeID[nodeID];
		if (query == nil || [extension[@"programID"] integerValue] != 1) {
			if (error) *error = MADQLPersistError(@"invalid_query_extension",
				@"A query extension row has no matching node or belongs to another program.");
			return NO;
		}
		NSInteger operation = [extension[@"setOperation"] integerValue];
		if (operation < MADQLSetOperationNone || operation > MADQLSetOperationExcept) {
			if (error) *error = MADQLPersistError(@"invalid_query_extension",
				@"A query extension row names an unknown set operation.");
			return NO;
		}
		id leftValue = extension[@"leftNodeID"];
		id rightValue = extension[@"rightNodeID"];
		MADQLSelectQuery *left = (leftValue != [NSNull null]) ? ctx.queriesByNodeID[leftValue] : nil;
		MADQLSelectQuery *right = (rightValue != [NSNull null]) ? ctx.queriesByNodeID[rightValue] : nil;
		if (left == nil || left == query) {
			if (error) *error = MADQLPersistError(@"invalid_query_extension",
				@"A set-operation query references a missing or cyclic left operand.");
			return NO;
		}
		if (operation == MADQLSetOperationNone) {
			if (rightValue != [NSNull null]) {
				if (error) *error = MADQLPersistError(@"invalid_query_extension",
					@"A single-operand query extension must not carry a right operand.");
				return NO;
			}
		} else if (right == nil || right == query) {
			if (error) *error = MADQLPersistError(@"invalid_query_extension",
				@"A compound query references a missing or cyclic right operand.");
			return NO;
		}
		query.isSetQuery = YES;
		query.setOperation = (MADQLSetOperationKind)operation;
		query.setLeft = left;
		query.setRight = right;
	}
	if (nodeRowByID[rows.rootNodeID] == nil) {
		if (error) *error = MADQLPersistError(@"missing_root_node",
			[NSString stringWithFormat: @"The MADQL root node '%@' does not exist.", rows.rootNodeID]);
		return NO;
	}
	if ([nodeRowByID[rows.rootNodeID][@"kind"] integerValue] != 0 ||
		nodeRowByID[rows.rootNodeID][@"scopeParentNodeID"] != [NSNull null]) {
		if (error) *error = MADQLPersistError(@"invalid_root_node", @"The MADQL root node is not an unscoped SELECT.");
		return NO;
	}
	// Every child row must name an existing query node.  An orphan row is a
	// contradiction, not a row to ignore.
	for (NSString *nodeID in rows.itemsByNode) {
		if (nodeRowByID[nodeID] == nil) {
			if (error) *error = MADQLPersistError(@"dangling_select_item_node",
				[NSString stringWithFormat: @"A select item names missing query node '%@'.", nodeID]);
			return NO;
		}
	}
	for (NSString *nodeID in rows.relationsByNode) {
		if (nodeRowByID[nodeID] == nil) {
			if (error) *error = MADQLPersistError(@"dangling_relation_node",
				[NSString stringWithFormat: @"A relation names missing query node '%@'.", nodeID]);
			return NO;
		}
	}
	for (NSString *nodeID in rows.outputsByNode) {
		if (nodeRowByID[nodeID] == nil) {
			if (error) *error = MADQLPersistError(@"dangling_output_node",
				[NSString stringWithFormat: @"An output names missing query node '%@'.", nodeID]);
			return NO;
		}
	}
	for (NSString *nodeID in rows.orderKeysByNode) {
		if (nodeRowByID[nodeID] == nil) {
			if (error) *error = MADQLPersistError(@"dangling_order_key_node",
				[NSString stringWithFormat: @"An order key names missing query node '%@'.", nodeID]);
			return NO;
		}
	}
	for (NSNumber *expressionKey in rows.argumentsByExpression) {
		if (rows.expressionsByID[expressionKey] == nil) {
			if (error) *error = MADQLPersistError(@"dangling_expression",
				[NSString stringWithFormat: @"Expression %@ has arguments but no expression row.", expressionKey]);
			return NO;
		}
	}

	// Validate node references and kinds.
	for (NSDictionary *node in rows.nodes) {
		NSInteger kind = [node[@"kind"] integerValue];
		if (kind != 0 && kind != 1) {
			if (error) *error = MADQLPersistError(@"invalid_node_kind", @"A MADQL query node has an unknown kind.");
			return NO;
		}
		id parent = node[@"scopeParentNodeID"];
		if (parent != [NSNull null]) {
			if (nodeRowByID[parent] == nil) {
				if (error) *error = MADQLPersistError(@"dangling_node_scope",
					[NSString stringWithFormat: @"Query node '%@' references a missing scope parent.", node[@"nodeID"]]);
				return NO;
			}
		}
		if (kind == 0 && [node[@"nodeID"] isEqual: rows.rootNodeID] && parent != [NSNull null]) {
			if (error) *error = MADQLPersistError(@"invalid_root_node", @"The MADQL root node has a scope parent.");
			return NO;
		}
		if (kind == 1 && (parent == [NSNull null] || ((NSString *)node[@"name"]).length == 0)) {
			if (error) *error = MADQLPersistError(@"invalid_with_node", @"A WITH definition node needs a scope parent and a name.");
			return NO;
		}
	}

	// Rebuild each node's contents.
	for (NSDictionary *node in rows.nodes) {
		NSString *nodeID = node[@"nodeID"];
		MADQLSelectQuery *query = ctx.queriesByNodeID[nodeID];

		// Select items.
		NSArray<NSDictionary *> *itemRows = rows.itemsByNode[nodeID] ?: @[];
		NSMutableArray<MADQLSelectItem *> *items = [NSMutableArray arrayWithCapacity: itemRows.count];
		NSUInteger expectedOrdinal = 0;
		for (NSDictionary *itemRow in itemRows) {
			if ([itemRow[@"ordinal"] unsignedIntegerValue] != expectedOrdinal) {
				if (error) *error = MADQLPersistError(@"invalid_select_item_ordinal",
					[NSString stringWithFormat: @"Query node '%@' has non-contiguous select item ordinals.", nodeID]);
				return NO;
			}
			expectedOrdinal++;
			NSInteger itemKind = [itemRow[@"kind"] integerValue];
			MADQLSelectItem *item = [[MADQLSelectItem alloc] init];
			item.kind = (MADQLSelectItemKind)itemKind;
			if (itemRow[@"alias"] != [NSNull null]) {
				item.alias = [[MADQLIdentifier alloc] initWithText: itemRow[@"alias"]
															quoted: [itemRow[@"aliasQuoted"] boolValue]
															  span: nil];
			}
			item.aliasWasExplicitAS = [itemRow[@"aliasWasExplicitAS"] boolValue];
			if (itemKind == MADQLSelectItemKindStar) {
				// no payload
			} else if (itemKind == MADQLSelectItemKindQualifiedStar) {
				if (itemRow[@"starQualifier"] == [NSNull null]) {
					if (error) *error = MADQLPersistError(@"invalid_select_item", @"A qualified star has no qualifier.");
					return NO;
				}
				item.starQualifier = [[MADQLIdentifier alloc] initWithText: itemRow[@"starQualifier"]
																	quoted: [itemRow[@"starQualifierQuoted"] boolValue]
																	  span: nil];
			} else if (itemKind == MADQLSelectItemKindExpression) {
				id expressionIDValue = itemRow[@"expressionID"];
				if (expressionIDValue == [NSNull null]) {
					if (error) *error = MADQLPersistError(@"missing_expression", @"A select item has no expression.");
					return NO;
				}
				int64_t expressionID = [expressionIDValue longLongValue];
				if (!MADQLClaimExpression(ctx, expressionID, error)) return NO;
				MADQLExpression *expression = MADQLMaterializeExpression(ctx, expressionID, nodeID, error);
				if (expression == nil) return NO;
				// The expression row's owner must name this select item.
				NSDictionary *exprRow = rows.expressionsByID[expressionIDValue];
				if ([exprRow[@"ownerKind"] integerValue] != 0 ||
					[exprRow[@"ownerID"] longLongValue] != [itemRow[@"identifier"] longLongValue]) {
					if (error) *error = MADQLPersistError(@"invalid_expression_owner",
						[NSString stringWithFormat: @"A select item expression in '%@' has a different owner.", nodeID]);
					return NO;
				}
				item.expression = expression;
			} else {
				if (error) *error = MADQLPersistError(@"invalid_select_item", @"A select item has an unknown kind.");
				return NO;
			}
			[items addObject: item];
		}
		query.selectItems = items;

		// WHERE, GROUP BY, HAVING.
		MADQLExpression *whereExpression = nil;
		NSMutableArray<MADQLExpression *> *groupExpressions = [NSMutableArray array];
		MADQLExpression *havingExpression = nil;
		// Expressions are indexed by owner; scan expressions of this node.
		for (NSNumber *exprKey in rows.expressionsByID) {
			NSDictionary *exprRow = rows.expressionsByID[exprKey];
			if (![exprRow[@"nodeID"] isEqualToString: nodeID]) continue;
			NSInteger ownerKind = [exprRow[@"ownerKind"] integerValue];
			int64_t ownerID = [exprRow[@"ownerID"] longLongValue];
			if (ownerKind == 1 || ownerKind == 3) {
				if (ownerID != 0) {
					if (error) *error = MADQLPersistError(@"invalid_expression_owner", @"A clause expression has a non-zero owner ID.");
					return NO;
				}
				if (!MADQLClaimExpression(ctx, [exprKey longLongValue], error)) return NO;
				MADQLExpression *expression = MADQLMaterializeExpression(ctx, [exprKey longLongValue], nodeID, error);
				if (expression == nil) return NO;
				if (ownerKind == 1) {
					if (whereExpression != nil) {
						if (error) *error = MADQLPersistError(@"duplicate_clause", @"A query node has more than one WHERE expression.");
						return NO;
					}
					whereExpression = expression;
				} else {
					if (havingExpression != nil) {
						if (error) *error = MADQLPersistError(@"duplicate_clause", @"A query node has more than one HAVING expression.");
						return NO;
					}
					havingExpression = expression;
				}
			}
		}
		query.whereExpression = whereExpression;
		query.havingExpression = havingExpression;

		// GROUP BY expressions keyed by their ordinal owner ID.
		NSInteger expectedGroupOrdinal = 0;
		for (;;) {
			NSNumber *foundKey = nil;
			for (NSNumber *exprKey in rows.expressionsByID) {
				NSDictionary *exprRow = rows.expressionsByID[exprKey];
				if (![exprRow[@"nodeID"] isEqualToString: nodeID]) continue;
				if ([exprRow[@"ownerKind"] integerValue] == 2 &&
					[exprRow[@"ownerID"] longLongValue] == expectedGroupOrdinal) {
					foundKey = exprKey;
					break;
				}
			}
			if (foundKey == nil) break;
			if (!MADQLClaimExpression(ctx, [foundKey longLongValue], error)) return NO;
			MADQLExpression *expression = MADQLMaterializeExpression(ctx, [foundKey longLongValue], nodeID, error);
			if (expression == nil) return NO;
			[groupExpressions addObject: expression];
			expectedGroupOrdinal++;
		}
		// Reject gaps: any expression with ownerKind 2 and an ordinal at/after the gap.
		for (NSNumber *exprKey in rows.expressionsByID) {
			NSDictionary *exprRow = rows.expressionsByID[exprKey];
			if (![exprRow[@"nodeID"] isEqualToString: nodeID]) continue;
			if ([exprRow[@"ownerKind"] integerValue] == 2 && [exprRow[@"ownerID"] longLongValue] >= expectedGroupOrdinal) {
				if (error) *error = MADQLPersistError(@"invalid_group_by",
					[NSString stringWithFormat: @"Query node '%@' has non-contiguous GROUP BY ordinals.", nodeID]);
				return NO;
			}
		}
		query.groupByExpressions = groupExpressions;

		// Order keys and report group keys.
		NSMutableArray<MADQLOrderKey *> *orderKeys = [NSMutableArray array];
		NSMutableArray<MADQLOrderKey *> *reportKeys = [NSMutableArray array];
		NSUInteger nextOrderOrdinal = 0, nextReportOrdinal = 0;
		NSArray<NSDictionary *> *keyRows = rows.orderKeysByNode[nodeID] ?: @[];
		// The query SQL orders by kind then ordinal; build both lists preserving each ordering.
		NSMutableArray<NSDictionary *> *orderRows = [NSMutableArray array];
		NSMutableArray<NSDictionary *> *reportRows = [NSMutableArray array];
		for (NSDictionary *keyRow in keyRows) {
			NSInteger keyKind = [keyRow[@"kind"] integerValue];
			if (keyKind == 0) [orderRows addObject: keyRow];
			else if (keyKind == 1) [reportRows addObject: keyRow];
			else {
				if (error) *error = MADQLPersistError(@"invalid_order_key", @"An order key has an unknown kind.");
				return NO;
			}
		}
		for (NSArray<NSDictionary *> *list in @[orderRows, reportRows]) {
			BOOL isReport = (list == reportRows);
			NSUInteger *counter = isReport ? &nextReportOrdinal : &nextOrderOrdinal;
			NSMutableArray<MADQLOrderKey *> *destination = isReport ? reportKeys : orderKeys;
			for (NSDictionary *keyRow in list) {
				if ([keyRow[@"ordinal"] unsignedIntegerValue] != *counter) {
					if (error) *error = MADQLPersistError(@"invalid_order_key",
						[NSString stringWithFormat: @"Query node '%@' has non-contiguous order key ordinals.", nodeID]);
					return NO;
				}
				(*counter)++;
				NSInteger direction = [keyRow[@"direction"] integerValue];
				NSInteger nulls = [keyRow[@"nullsPlacement"] integerValue];
				if ((direction != MADQLOrderDirectionAscending && direction != MADQLOrderDirectionDescending) ||
					(nulls != MADQLNullsPlacementLast && nulls != MADQLNullsPlacementFirst)) {
					if (error) *error = MADQLPersistError(@"invalid_order_key", @"An order key has an invalid direction or NULLS placement.");
					return NO;
				}
				MADQLOrderKey *key = [[MADQLOrderKey alloc] init];
				MADQLName *name = MADQLPathName(ctx, isReport ? 3 : 2, [keyRow[@"identifier"] longLongValue]);
				if (name == nil || name.componentCount == 0) {
					if (error) *error = MADQLPersistError(@"invalid_order_key", @"An order key has no name.");
					return NO;
				}
				key.name = name;
				key.direction = (MADQLOrderDirection)direction;
				key.nullsPlacement = (MADQLNullsPlacement)nulls;
				key.nullsWasExplicit = [keyRow[@"nullsWasExplicit"] boolValue];
				[destination addObject: key];
			}
		}
		query.orderByKeys = orderKeys;
		query.reportGroupByKeys = reportKeys;

		// Relations tree.
		NSArray<NSDictionary *> *relationRows = rows.relationsByNode[nodeID] ?: @[];
		if (relationRows.count > 0) {
			NSMutableDictionary<NSNumber *, NSDictionary *> *relationByID = [NSMutableDictionary dictionary];
			NSMutableDictionary<NSNumber *, NSMutableArray<NSDictionary *> *> *childrenByParent = [NSMutableDictionary dictionary];
			for (NSUInteger index = 0; index < relationRows.count; index++) {
				NSDictionary *relationRow = relationRows[index];
				if ([relationRow[@"ordinal"] unsignedIntegerValue] != index) {
					if (error) *error = MADQLPersistError(@"invalid_relation_ordinal",
						[NSString stringWithFormat: @"Query node '%@' has non-contiguous relation ordinals.", nodeID]);
					return NO;
				}
				relationByID[relationRow[@"identifier"]] = relationRow;
				id parent = relationRow[@"parentRelationID"];
				if (parent != [NSNull null]) {
					NSMutableArray *children = childrenByParent[parent];
					if (children == nil) { children = [NSMutableArray array]; childrenByParent[parent] = children; }
					[children addObject: relationRow];
				}
			}
			NSMutableArray<NSDictionary *> *roots = [NSMutableArray array];
			for (NSDictionary *relationRow in relationRows) {
				if (relationRow[@"parentRelationID"] == [NSNull null]) [roots addObject: relationRow];
			}
			if (roots.count != 1) {
				if (error) *error = MADQLPersistError(@"invalid_relation_tree",
					[NSString stringWithFormat: @"Query node '%@' must have exactly one root relation, not %lu.", nodeID, (unsigned long)roots.count]);
				return NO;
			}

			NSMutableSet<NSNumber *> *visited = [NSMutableSet set];
			__block NSError *treeError = nil;
			__block MADQLRelation * (^buildRelation)(NSDictionary *, NSInteger);
			buildRelation = ^MADQLRelation * (NSDictionary *row, NSInteger expectedRole) {
				NSNumber *rowID = row[@"identifier"];
				if ([visited containsObject: rowID]) {
					treeError = MADQLPersistError(@"relation_cycle", @"A MADQL relation tree contains a cycle.");
					return nil;
				}
				[visited addObject: rowID];
				if ([row[@"childRole"] integerValue] != expectedRole) {
					treeError = MADQLPersistError(@"invalid_relation_tree", @"A MADQL relation has an inconsistent child role.");
					return nil;
				}
				NSInteger kind = [row[@"kind"] integerValue];
				MADQLRelation *relation = [[MADQLRelation alloc] init];
				relation.kind = (MADQLRelationKind)kind;
				relation.explicitParentheses = [row[@"explicitParentheses"] boolValue];
				if (row[@"alias"] != [NSNull null]) {
					relation.alias = [[MADQLIdentifier alloc] initWithText: row[@"alias"]
																	quoted: [row[@"aliasQuoted"] boolValue]
																	  span: nil];
				}
				relation.aliasWasExplicit = [row[@"aliasWasExplicit"] boolValue];
				ctx.relationInfoByPointer[[NSValue valueWithPointer: (__bridge const void *)relation]] = row;
				if (kind == MADQLRelationKindTable) {
					MADQLName *path = MADQLPathName(ctx, 1, [rowID longLongValue]);
					if (path == nil || path.componentCount == 0) {
						treeError = MADQLPersistError(@"invalid_relation", @"A table relation has no table path.");
						return nil;
					}
					relation.path = path;
					if (childrenByParent[rowID].count != 0) {
						treeError = MADQLPersistError(@"invalid_relation_tree", @"A table relation cannot have child relations.");
						return nil;
					}
				} else if (kind == MADQLRelationKindDerived) {
					id target = row[@"targetNodeID"];
					MADQLSelectQuery *targetQuery = (target != [NSNull null]) ? ctx.queriesByNodeID[target] : nil;
					if (targetQuery == nil) {
						treeError = MADQLPersistError(@"dangling_relation",
							[NSString stringWithFormat: @"Derived relation in '%@' references a missing query node.", nodeID]);
						return nil;
					}
					if ([target isEqual: rows.rootNodeID]) {
						treeError = MADQLPersistError(@"invalid_relation_tree", @"The root query cannot be used as a derived relation.");
						return nil;
					}
					NSDictionary *targetNode = nodeRowByID[target];
					if (![targetNode[@"scopeParentNodeID"] isEqual: nodeID] || [targetNode[@"kind"] integerValue] != 0) {
						treeError = MADQLPersistError(@"invalid_node_scope", @"A derived query node's scope parent does not match its relation.");
						return nil;
					}
					relation.query = targetQuery;
					if (relation.alias == nil) {
						treeError = MADQLPersistError(@"invalid_relation", @"A derived relation has no alias.");
						return nil;
					}
					if (childrenByParent[rowID].count != 0) {
						treeError = MADQLPersistError(@"invalid_relation_tree", @"A derived relation cannot have child relations.");
						return nil;
					}
				} else if (kind == MADQLRelationKindJoin) {
					NSInteger joinType = [row[@"joinType"] integerValue];
					if (joinType < MADQLJoinTypeInner || joinType > MADQLJoinTypeFull) {
						treeError = MADQLPersistError(@"invalid_relation", @"A join relation has an unknown join type.");
						return nil;
					}
					relation.joinType = (MADQLJoinType)joinType;
					NSDictionary *leftRow = nil, *rightRow = nil;
					for (NSDictionary *child in childrenByParent[rowID]) {
						NSInteger role = [child[@"childRole"] integerValue];
						if (role == 1) { leftRow = child; }
						else if (role == 2) { rightRow = child; }
						else {
							treeError = MADQLPersistError(@"invalid_relation_tree", @"A join child has an invalid role.");
							return nil;
						}
					}
					if (leftRow == nil || rightRow == nil) {
						treeError = MADQLPersistError(@"invalid_relation_tree", @"A join relation needs a left and a right child.");
						return nil;
					}
					relation.left = buildRelation(leftRow, 1);
					relation.right = buildRelation(rightRow, 2);
					if (treeError != nil) return nil;
					id onID = row[@"onExpressionID"];
					if (onID != [NSNull null]) {
						NSDictionary *exprRow = rows.expressionsByID[onID];
						if (exprRow == nil || ![exprRow[@"nodeID"] isEqualToString: nodeID]) {
							treeError = MADQLPersistError(@"dangling_expression", @"A join ON expression is missing.");
							return nil;
						}
						if ([exprRow[@"ownerKind"] integerValue] != 4 ||
							[exprRow[@"ownerID"] longLongValue] != [rowID longLongValue]) {
							treeError = MADQLPersistError(@"invalid_expression_owner", @"A join ON expression has a different owner.");
							return nil;
						}
						if (!MADQLClaimExpression(ctx, [onID longLongValue], &treeError)) return nil;
						relation.onExpression = MADQLMaterializeExpression(ctx, [onID longLongValue], nodeID, &treeError);
						if (relation.onExpression == nil) return nil;
					}
				} else {
					treeError = MADQLPersistError(@"invalid_relation", @"A relation has an unknown kind.");
					return nil;
				}
				return relation;
			};
			MADQLRelation *rootRelation = buildRelation(roots.firstObject, 0);
			// The recursive block captures its own __block storage; clear it after
			// the synchronous walk so the context and rebuilt graph are released.
			buildRelation = nil;
			if (rootRelation == nil || treeError != nil) {
				if (error) *error = treeError ?: MADQLPersistError(@"invalid_relation_tree", @"A query relation tree is invalid.");
				return NO;
			}
			if (visited.count != relationRows.count) {
				if (error) *error = MADQLPersistError(@"invalid_relation_tree", @"A query relation tree contains unreachable rows.");
				return NO;
			}
			query.fromRelation = rootRelation;
		}
	}

	// Any expression not claimed by a known owner is orphaned or has a bad owner kind.
	for (NSString *nodeID in pendingSetExtensions) {
		if ((rows.itemsByNode[nodeID] ?: @[]).count > 0 || (rows.relationsByNode[nodeID] ?: @[]).count > 0) {
			if (error) *error = MADQLPersistError(@"invalid_query_extension",
				@"A set-operation query node cannot also carry select items or relations.");
			return NO;
		}
	}
	if (ctx.claimedExtensionKeys.count != rows.expressionExtensionsByID.count) {
		if (error) *error = MADQLPersistError(@"orphan_expression_extension",
			[NSString stringWithFormat: @"The MADQL definition has %lu unclaimed expression extension row(s).",
				(unsigned long)(rows.expressionExtensionsByID.count - ctx.claimedExtensionKeys.count)]);
		return NO;
	}
	if (ctx.claimedExpressions.count != rows.expressionsByID.count) {
		if (error) *error = MADQLPersistError(@"orphan_expression",
			[NSString stringWithFormat: @"The MADQL definition has %lu unclaimed expression row(s).",
				(unsigned long)(rows.expressionsByID.count - ctx.claimedExpressions.count)]);
		return NO;
	}
	for (NSString *pathOwnerKey in rows.pathsByOwnerKey) {
		if (![ctx.claimedPathKeys containsObject: pathOwnerKey]) {
			if (error) *error = MADQLPersistError(@"orphan_name_path",
				[NSString stringWithFormat: @"The MADQL definition has an unclaimed identifier path (%@).", pathOwnerKey]);
			return NO;
		}
	}

	// WITH definitions and reachability.
	NSMutableDictionary<NSString *, NSMutableArray<NSDictionary *> *> *withChildren = [NSMutableDictionary dictionary];
	for (NSDictionary *node in rows.nodes) {
		if ([node[@"kind"] integerValue] != 1) continue;
		id parent = node[@"scopeParentNodeID"];
		if (parent == [NSNull null] || nodeRowByID[parent] == nil ||
			[nodeRowByID[parent][@"kind"] integerValue] != 0) {
			if (error) *error = MADQLPersistError(@"invalid_with_node", @"A WITH definition must live in a SELECT query scope.");
			return NO;
		}
		NSMutableArray *list = withChildren[parent];
		if (list == nil) { list = [NSMutableArray array]; withChildren[parent] = list; }
		[list addObject: node];
	}
	for (NSString *parentID in withChildren) {
		NSArray<NSDictionary *> *children = [withChildren[parentID] sortedArrayUsingComparator:
			^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
			return [a[@"ordinal"] compare: b[@"ordinal"]];
		}];
		MADQLSelectQuery *parentQuery = ctx.queriesByNodeID[parentID];
		NSMutableArray<MADQLWithDefinition *> *definitions = [NSMutableArray array];
		for (NSDictionary *child in children) {
			MADQLWithDefinition *definition = [[MADQLWithDefinition alloc] init];
			definition.name = [[MADQLIdentifier alloc] initWithText: child[@"name"]
															 quoted: [child[@"nameQuoted"] boolValue]
															   span: nil];
			definition.query = ctx.queriesByNodeID[child[@"nodeID"]];
			[definitions addObject: definition];
		}
		parentQuery.withDefinitions = definitions;
	}

	// Walk from the root to ensure every node is reachable exactly once and scopes match.
	NSMutableSet<NSString *> *reachable = [NSMutableSet set];
	__block BOOL structuralOK = YES;
	__block NSError *structureError = nil;
	__block void (^walk)(MADQLSelectQuery *, NSString *);
	walk = ^(MADQLSelectQuery *query, NSString *containerNodeID) {
		if (!structuralOK) return;
		if ([reachable containsObject: query.nodeID]) {
			structuralOK = NO;
			structureError = MADQLPersistError(@"shared_query_node", @"A MADQL query node is referenced more than once.");
			return;
		}
		[reachable addObject: query.nodeID];
		NSDictionary *nodeRow = nodeRowByID[query.nodeID];
		if (containerNodeID == nil) {
			if (nodeRow[@"scopeParentNodeID"] != [NSNull null] || [nodeRow[@"kind"] integerValue] != 0) {
				structuralOK = NO;
				structureError = MADQLPersistError(@"invalid_root_node", @"The MADQL root node has an invalid scope.");
				return;
			}
		} else if (![nodeRow[@"scopeParentNodeID"] isEqual: containerNodeID]) {
			structuralOK = NO;
			structureError = MADQLPersistError(@"invalid_node_scope", @"A query node's scope parent does not match its container.");
			return;
		}
		for (MADQLWithDefinition *definition in query.withDefinitions) {
			if (definition.query == nil) continue;
			walk(definition.query, query.nodeID);
		}
		if (query.isSetQuery) {
			if (query.setLeft != nil) walk(query.setLeft, query.nodeID);
			if (query.setRight != nil) walk(query.setRight, query.nodeID);
		}
		NSMutableArray<MADQLRelation *> *stack = [NSMutableArray array];
		if (query.fromRelation != nil) [stack addObject: query.fromRelation];
		while (stack.count > 0 && structuralOK) {
			MADQLRelation *relation = stack.lastObject;
			[stack removeLastObject];
			if (relation.kind == MADQLRelationKindJoin) {
				if (relation.right != nil) [stack addObject: relation.right];
				if (relation.left != nil) [stack addObject: relation.left];
			} else if (relation.kind == MADQLRelationKindDerived && relation.query != nil) {
				walk(relation.query, query.nodeID);
			}
		}
	};
	MADQLSelectQuery *rootQuery = ctx.queriesByNodeID[rows.rootNodeID];
	walk(rootQuery, nil);
	// Break the recursive block's self-capture cycle once the walk is complete.
	walk = nil;
	if (!structuralOK) {
		if (error) *error = structureError;
		return NO;
	}
	if (reachable.count != rows.nodes.count) {
		if (error) *error = MADQLPersistError(@"unreachable_node",
			[NSString stringWithFormat: @"The MADQL definition has %lu unreachable query node(s).",
				(unsigned long)(rows.nodes.count - reachable.count)]);
		return NO;
	}

	MADQLStatement *statement = [[MADQLStatement alloc] init];
	NSMutableArray<MADQLParameterDeclaration *> *parameters = [NSMutableArray array];
	NSUInteger expectedParameterOrdinal = 0;
	for (NSDictionary *parameterRow in rows.parameters) {
		if ([parameterRow[@"ordinal"] unsignedIntegerValue] != expectedParameterOrdinal) {
			if (error) *error = MADQLPersistError(@"invalid_parameter_ordinal", @"Parameter ordinals are not contiguous.");
			return NO;
		}
		expectedParameterOrdinal++;
		NSString *name = parameterRow[@"name"];
		if (name.length == 0) {
			if (error) *error = MADQLPersistError(@"invalid_parameter", @"A parameter declaration has an empty name.");
			return NO;
		}
		NSInteger typeKind = [parameterRow[@"typeKind"] integerValue];
		if (typeKind < MADQLParameterTypeKindInteger || typeKind > MADQLParameterTypeKindTimestamptz) {
			if (error) *error = MADQLPersistError(@"invalid_parameter", @"A parameter declaration has an unknown type.");
			return NO;
		}
		MADQLParameterDeclaration *declaration = [[MADQLParameterDeclaration alloc] init];
		declaration.name = [[MADQLIdentifier alloc] initWithText: name
														  quoted: [parameterRow[@"nameQuoted"] boolValue]
															span: nil];
		declaration.typeKind = (MADQLParameterTypeKind)typeKind;
		declaration.precision = (NSUInteger)[parameterRow[@"precision"] unsignedLongLongValue];
		declaration.scale = (NSUInteger)[parameterRow[@"scale"] unsignedLongLongValue];
		declaration.nullable = [parameterRow[@"nullable"] boolValue];
		[parameters addObject: declaration];
	}
	statement.parameters = parameters;
	statement.rootQuery = rootQuery;
	if (outStatement != NULL) *outStatement = statement;
	return YES;
}

#pragma mark - SQLite diagnostic helpers

static NSArray<NSDictionary *> *MADQLDiagnosticObjects(NSArray<MADQLDiagnostic *> *diagnostics) {
	NSMutableArray *objects = [NSMutableArray arrayWithCapacity: diagnostics.count];
	for (MADQLDiagnostic *diagnostic in diagnostics) {
		NSMutableDictionary *object = [NSMutableDictionary dictionary];
		object[@"code"] = diagnostic.code ?: @"E_INVALID";
		object[@"message"] = diagnostic.message ?: @"";
		if (diagnostic.reason.length > 0) object[@"reason"] = diagnostic.reason;
		if (diagnostic.identifier.length > 0) object[@"identifier"] = diagnostic.identifier;
		if (diagnostic.span != nil && diagnostic.span.startByte != NSNotFound) {
			object[@"span"] = @{ @"startByte": @(diagnostic.span.startByte),
								 @"endByte": @(diagnostic.span.endByte) };
		}
		[objects addObject: object];
	}
	return objects;
}

static NSString *MADQLStableTypeNameForDataType(int16_t dataType) {
	NSString *name = NSStringFromMADDataType((MADDataType)dataType);
	static NSString * const prefix = @"MADDataType";
	return [name hasPrefix: prefix] ? [name substringFromIndex: prefix.length] : name;
}

static NSInteger MADQLDataTypeForValueKind(MADQueryValueKind kind) {
	switch (kind) {
		case MADQueryValueKindInteger: return (NSInteger)MADDataTypeInteger;
		case MADQueryValueKindNumber: return (NSInteger)MADDataTypeDecimal;
		case MADQueryValueKindText: return (NSInteger)MADDataTypeString;
		case MADQueryValueKindBoolean: return (NSInteger)MADDataTypeBit;
		case MADQueryValueKindDate: return (NSInteger)MADDataTypeDate;
		case MADQueryValueKindTime: return (NSInteger)MADDataTypeTime;
		case MADQueryValueKindTimestamp: return (NSInteger)MADDataTypeTimeStamp;
		case MADQueryValueKindBinary: return (NSInteger)MADDataTypeBlob;
		default: return (NSInteger)MADDataTypeUnknown;
	}
}

#pragma mark - Stored catalog

@interface MADQLStoredSourceCatalog : NSObject <MADQLSourceCatalog>
@property (strong, nonatomic) NSDictionary<NSString *, NSArray<MADQLTableInfo *> *> *tablesBySource;
@end
@implementation MADQLStoredSourceCatalog
- (nullable NSArray<MADQLTableInfo *> *)tablesForSourceNamed:(NSString *)name error:(NSError **)error {
	NSArray<MADQLTableInfo *> *tables = self.tablesBySource[name];
	if (tables == nil) {
		if (error) *error = MADQLPersistError(@"schema_unavailable",
			[NSString stringWithFormat: @"The stored schema for source '%@' is unavailable.", name]);
		return nil;
	}
	return tables;
}
@end

static MADQLStoredSourceCatalog * _Nullable MADQLBuildStoredCatalog(sqlite3 *database,
																   NSArray<NSDictionary *> *sourceRows,
																   NSError **error) {
	MADQLStoredSourceCatalog *catalog = [[MADQLStoredSourceCatalog alloc] init];
	NSMutableDictionary<NSString *, NSArray<MADQLTableInfo *> *> *tablesBySource = [NSMutableDictionary dictionary];
	for (NSDictionary *source in sourceRows) {
		NSString *logicalName = source[@"logicalName"];
		int64_t databaseID = [source[@"databaseID"] longLongValue];
		sqlite3_stmt *tableStatement = NULL;
		NSString *tableSQL = @"SELECT \"identifier\", \"name\" FROM \"RptqDatabaseSchemaTable\" WHERE \"inDatabase_identifier\" = ? ORDER BY \"identifier\";";
		if (sqlite3_prepare_v2(database, tableSQL.UTF8String, -1, &tableStatement, NULL) != SQLITE_OK) {
			if (error) *error = MADQLPersistSQLiteError(database, @"Could not read the stored schema tables");
			return nil;
		}
		sqlite3_bind_int64(tableStatement, 1, databaseID);
		NSMutableArray<MADQLTableInfo *> *tables = [NSMutableArray array];
		NSMutableArray<NSNumber *> *tableIDs = [NSMutableArray array];
		NSMutableArray<NSString *> *tableNames = [NSMutableArray array];
		while (sqlite3_step(tableStatement) == SQLITE_ROW) {
			[tableIDs addObject: @(sqlite3_column_int64(tableStatement, 0))];
			[tableNames addObject: MADQLColumnText(tableStatement, 1) ?: @""];
		}
		sqlite3_finalize(tableStatement);
		for (NSUInteger index = 0; index < tableIDs.count; index++) {
			sqlite3_stmt *fieldStatement = NULL;
			NSString *fieldSQL = @"SELECT \"name\", \"dataType\", \"decimals\" FROM \"RptqDatabaseSchemaField\" WHERE \"inTable_identifier\" = ? ORDER BY \"position\", \"identifier\";";
			if (sqlite3_prepare_v2(database, fieldSQL.UTF8String, -1, &fieldStatement, NULL) != SQLITE_OK) {
				if (error) *error = MADQLPersistSQLiteError(database, @"Could not read the stored schema fields");
				return nil;
			}
			sqlite3_bind_int64(fieldStatement, 1, [tableIDs[index] longLongValue]);
			NSMutableArray<MADQLFieldInfo *> *fields = [NSMutableArray array];
			while (sqlite3_step(fieldStatement) == SQLITE_ROW) {
				NSString *fieldName = MADQLColumnText(fieldStatement, 0) ?: @"";
				NSString *typeName = MADQLStableTypeNameForDataType((int16_t)sqlite3_column_int64(fieldStatement, 1));
				MADQueryValueKind kind = MADQueryValueKindForTypeName(typeName);
				int64_t decimals = sqlite3_column_int64(fieldStatement, 2);
				if (kind == MADQueryValueKindNumber && decimals > 0) {
					typeName = [NSString stringWithFormat: @"%@(38,%lld)", typeName, (long long)decimals];
				}
				[fields addObject: [[MADQLFieldInfo alloc] initWithName: fieldName
															   typeName: typeName
																   kind: kind]];
			}
			sqlite3_finalize(fieldStatement);
			[tables addObject: [[MADQLTableInfo alloc] initWithName: tableNames[index] fields: fields]];
		}
		tablesBySource[logicalName ?: @""] = tables;
	}
	catalog.tablesBySource = tablesBySource;
	return catalog;
}

#pragma mark - Source rows detail

static BOOL MADQLLoadSourceDetails(sqlite3 *database, NSArray<NSDictionary *> *sourceRows,
								   NSMutableArray<MADQLDocumentSource *> *outSources, NSError **error) {
	NSMutableSet<NSString *> *seenNames = [NSMutableSet set];
	for (NSUInteger index = 0; index < sourceRows.count; index++) {
		NSDictionary *row = sourceRows[index];
		if ([row[@"ordinal"] unsignedIntegerValue] != index) {
			if (error) *error = MADQLPersistError(@"invalid_source_ordinal", @"Source ordinals are not contiguous.");
			return NO;
		}
		NSString *logicalName = row[@"logicalName"];
		if (logicalName.length == 0 || [seenNames containsObject: logicalName]) {
			if (error) *error = MADQLPersistError(@"invalid_source", @"A source symbol is empty or duplicated.");
			return NO;
		}
		[seenNames addObject: logicalName];
		int64_t databaseID = [row[@"databaseID"] longLongValue];
		MADQLDocumentSource *source = [[MADQLDocumentSource alloc] init];
		source.logicalName = logicalName;
		source.logicalNameQuoted = [row[@"logicalNameQuoted"] boolValue];
		source.ordinal = index;
		source.databaseIdentifier = databaseID;

		sqlite3_stmt *statement = NULL;
		NSString *sql = @"SELECT \"databaseDriverType\", \"databaseDriverTypeEnum\" FROM \"RptqDatabase\" WHERE \"identifier\" = ?;";
		if (sqlite3_prepare_v2(database, sql.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
			if (error) *error = MADQLPersistSQLiteError(database, @"Could not read the stored source database");
			return NO;
		}
		sqlite3_bind_int64(statement, 1, databaseID);
		if (sqlite3_step(statement) == SQLITE_ROW) {
			source.driverToken = MADQLColumnText(statement, 0) ?: @"";
			source.databaseDriverTypeEnum = sqlite3_column_int64(statement, 1);
		} else {
			sqlite3_finalize(statement);
			if (error) *error = MADQLPersistError(@"dangling_source_database",
				[NSString stringWithFormat: @"The source '%@' references a missing database row.", logicalName]);
			return NO;
		}
		sqlite3_finalize(statement);

		sql = @"SELECT \"driverID\", \"host\", \"port\", \"dbname\", \"server\", \"key\" FROM \"RptqDatabaseCredentals\" WHERE \"inDatabase_identifier\" = ? ORDER BY \"identifier\" LIMIT 1;";
		statement = NULL;
		if (sqlite3_prepare_v2(database, sql.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
			if (error) *error = MADQLPersistSQLiteError(database, @"Could not read the stored source endpoint");
			return NO;
		}
		sqlite3_bind_int64(statement, 1, databaseID);
		if (sqlite3_step(statement) == SQLITE_ROW) {
			source.driverIdentifier = MADQLColumnText(statement, 0);
			source.host = MADQLColumnText(statement, 1);
			source.port = (NSInteger)sqlite3_column_int64(statement, 2);
			source.databaseName = MADQLColumnText(statement, 3);
			source.instance = MADQLColumnText(statement, 4);
			source.connectionKey = MADQLColumnText(statement, 5);
			if ([source.driverToken hasPrefix: @"sqlite"]) source.filePath = source.host ?: source.databaseName;
		}
		sqlite3_finalize(statement);
		[outSources addObject: source];
	}
	return YES;
}

#pragma mark - Bridge validation

static BOOL MADQLValidateBridge(sqlite3 *database, MADQLPersistedRows *rows,
								MADQLDocumentStoredProgram *program, NSError **error) {
	// Document root query must match the root node's bridge query.
	sqlite3_stmt *statement = NULL;
	NSString *docSQL = @"SELECT \"rootQuery_identifier\" FROM \"RptqDocument\" ORDER BY \"identifier\" LIMIT 1;";
	if (sqlite3_prepare_v2(database, docSQL.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
		if (error) *error = MADQLPersistSQLiteError(database, @"Could not read the document root query");
		return NO;
	}
	BOOL hasDocument = NO;
	int64_t documentRootQueryID = 0;
	if (sqlite3_step(statement) == SQLITE_ROW) {
		hasDocument = YES;
		if (!MADQLColumnIsNull(statement, 0)) documentRootQueryID = sqlite3_column_int64(statement, 0);
	}
	sqlite3_finalize(statement);
	if (!hasDocument) {
		if (error) *error = MADQLPersistError(@"missing_document", @"The MADQL document has no document row.");
		return NO;
	}

	NSMutableSet<NSNumber *> *queryIDs = [NSMutableSet set];
	statement = NULL;
	if (sqlite3_prepare_v2(database, "SELECT \"identifier\" FROM \"RptqQuery\";", -1, &statement, NULL) != SQLITE_OK) {
		if (error) *error = MADQLPersistSQLiteError(database, @"Could not read the query bridge rows");
		return NO;
	}
	while (sqlite3_step(statement) == SQLITE_ROW) [queryIDs addObject: @(sqlite3_column_int64(statement, 0))];
	sqlite3_finalize(statement);

	NSMutableDictionary<NSNumber *, NSNumber *> *tableQueryByID = [NSMutableDictionary dictionary];
	statement = NULL;
	if (sqlite3_prepare_v2(database, "SELECT \"identifier\", \"inQuery_identifier\" FROM \"RptqQueryTable\";", -1, &statement, NULL) != SQLITE_OK) {
		if (error) *error = MADQLPersistSQLiteError(database, @"Could not read the query table bridge rows");
		return NO;
	}
	while (sqlite3_step(statement) == SQLITE_ROW) {
		tableQueryByID[@(sqlite3_column_int64(statement, 0))] = @(sqlite3_column_int64(statement, 1));
	}
	sqlite3_finalize(statement);

	NSMutableSet<NSNumber *> *schemaFieldIDs = [NSMutableSet set];
	statement = NULL;
	if (sqlite3_prepare_v2(database, "SELECT \"identifier\" FROM \"RptqDatabaseSchemaField\";", -1, &statement, NULL) != SQLITE_OK) {
		if (error) *error = MADQLPersistSQLiteError(database, @"Could not read the schema bridge rows");
		return NO;
	}
	while (sqlite3_step(statement) == SQLITE_ROW) [schemaFieldIDs addObject: @(sqlite3_column_int64(statement, 0))];
	sqlite3_finalize(statement);

	NSMutableDictionary<NSNumber *, NSDictionary *> *fieldByID = [NSMutableDictionary dictionary];
	statement = NULL;
	NSString *fieldSQL = @"SELECT \"identifier\", \"outputKey\", \"outputIndex\", \"inQueryTable_identifier\", \"databaseSchemaField_identifier\" FROM \"RptqQueryField\";";
	if (sqlite3_prepare_v2(database, fieldSQL.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
		if (error) *error = MADQLPersistSQLiteError(database, @"Could not read the query field bridge rows");
		return NO;
	}
	while (sqlite3_step(statement) == SQLITE_ROW) {
		NSDictionary *field = @{
			@"outputKey": MADQLColumnText(statement, 1) ?: @"",
			@"hasOutputKey": @(!MADQLColumnIsNull(statement, 1)),
			@"outputIndex": @(sqlite3_column_int64(statement, 2)),
			@"queryTable": @(sqlite3_column_int64(statement, 3)),
			@"schemaField": @(sqlite3_column_int64(statement, 4)),
		};
		fieldByID[@(sqlite3_column_int64(statement, 0))] = field;
	}
	sqlite3_finalize(statement);

	NSMutableDictionary<NSString *, NSNumber *> *queryIDByNode = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, NSNumber *> *fieldIDByOutput = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSNumber *, NSString *> *nodeIDByQueryID = [NSMutableDictionary dictionary];
	NSMutableSet<NSNumber *> *publicFieldIDs = [NSMutableSet set];

	for (NSDictionary *node in rows.nodes) {
		NSString *nodeID = node[@"nodeID"];
		int64_t queryID = [node[@"queryID"] longLongValue];
		NSNumber *queryKey = @(queryID);
		if (queryID <= 0 || ![queryIDs containsObject: queryKey]) {
			if (error) *error = MADQLPersistError(@"dangling_query_bridge",
				[NSString stringWithFormat: @"Query node '%@' references a missing bridge query.", nodeID]);
			return NO;
		}
		NSString *otherNodeID = nodeIDByQueryID[queryKey];
		if (otherNodeID != nil) {
			if (error) *error = MADQLPersistError(@"duplicate_query_id",
				[NSString stringWithFormat: @"Query nodes '%@' and '%@' share bridge query %lld.",
					otherNodeID, nodeID, (long long)queryID]);
			return NO;
		}
		nodeIDByQueryID[queryKey] = nodeID;
		if ([nodeID isEqual: rows.rootNodeID]) {
			if (documentRootQueryID != queryID) {
				if (error) *error = MADQLPersistError(@"root_query_mismatch",
					@"The document root query does not match the MADQL root node's bridge query.");
				return NO;
			}
		}
		queryIDByNode[nodeID] = @(queryID);
		NSArray<NSDictionary *> *outputs = rows.outputsByNode[nodeID] ?: @[];
		if (outputs.count == 0) {
			// A SELECT with no projection is invalid language-wise; binder will reject it,
			// but also guard against a node carrying no stored outputs.
			if (error) *error = MADQLPersistError(@"missing_outputs",
				[NSString stringWithFormat: @"Query node '%@' records no public outputs.", nodeID]);
			return NO;
		}
		NSUInteger expectedOrdinal = 0;
		for (NSDictionary *output in outputs) {
			if ([output[@"ordinal"] unsignedIntegerValue] != expectedOrdinal) {
				if (error) *error = MADQLPersistError(@"invalid_output_ordinal",
					[NSString stringWithFormat: @"Query node '%@' has non-contiguous output ordinals.", nodeID]);
				return NO;
			}
			expectedOrdinal++;
			NSString *expectedIdentifier = [NSString stringWithFormat: @"%@.o%lu", nodeID, (unsigned long)[output[@"ordinal"] unsignedIntegerValue]];
			if (![output[@"outputIdentifier"] isEqualToString: expectedIdentifier]) {
				if (error) *error = MADQLPersistError(@"invalid_output_identity",
					[NSString stringWithFormat: @"Output '%@' of node '%@' has an inconsistent stable identity.", output[@"key"], nodeID]);
				return NO;
			}
			int64_t fieldID = [output[@"fieldID"] longLongValue];
			NSNumber *fieldKey = @(fieldID);
			NSDictionary *field = fieldByID[fieldKey];
			if (fieldID <= 0 || field == nil) {
				if (error) *error = MADQLPersistError(@"dangling_field_bridge",
					[NSString stringWithFormat: @"Output '%@' of node '%@' references a missing bridge query field.", output[@"key"], nodeID]);
				return NO;
			}
			if ([publicFieldIDs containsObject: fieldKey]) {
				if (error) *error = MADQLPersistError(@"duplicate_field_bridge",
					[NSString stringWithFormat: @"Output '%@' of node '%@' reuses bridge query field %lld.",
						output[@"key"], nodeID, (long long)fieldID]);
				return NO;
			}
			if ([field[@"outputKey"] isEqualToString: output[@"key"]] == NO ||
				[field[@"outputIndex"] integerValue] != (NSInteger)[output[@"ordinal"] unsignedIntegerValue]) {
				if (error) *error = MADQLPersistError(@"output_bridge_mismatch",
					[NSString stringWithFormat: @"Output '%@' of node '%@' disagrees with its bridge field.", output[@"key"], nodeID]);
				return NO;
			}
			NSNumber *queryTableID = field[@"queryTable"];
			if (tableQueryByID[queryTableID] == nil || [tableQueryByID[queryTableID] longLongValue] != queryID) {
				if (error) *error = MADQLPersistError(@"field_ownership_mismatch",
					[NSString stringWithFormat: @"Output '%@' of node '%@' is bound to a field owned by another query.", output[@"key"], nodeID]);
				return NO;
			}
			if (![schemaFieldIDs containsObject: field[@"schemaField"]]) {
				if (error) *error = MADQLPersistError(@"dangling_schema_field",
					[NSString stringWithFormat: @"Output '%@' of node '%@' has no schema field.", output[@"key"], nodeID]);
				return NO;
			}
			fieldIDByOutput[expectedIdentifier] = @(fieldID);
			[publicFieldIDs addObject: fieldKey];
			[output setValue: @(fieldID) forKey: @"fieldID"];
		}
	}

	// Every layout, group, sort, link and predicate field reference must name a
	// public output field that exists; a binding to a hidden or missing field is
	// refused rather than silently rendered blank or resolved by alias.
	BOOL hasFieldImageColumn = NO;
	statement = NULL;
	if (sqlite3_prepare_v2(database, "PRAGMA table_info(\"RptqDocumentElement\");", -1, &statement, NULL) == SQLITE_OK) {
		while (sqlite3_step(statement) == SQLITE_ROW) {
			NSString *name = MADQLColumnText(statement, 1);
			if (name != nil && [name isEqualToString: @"referencesField_identifier"]) {
				hasFieldImageColumn = YES;
				break;
			}
		}
	}
	sqlite3_finalize(statement);
	struct { const char *table; const char *column; } references[] = {
		{ "RptqDocumentElement", "referencesQueryField_identifier" },
		{ "RptqDocumentElement", "aggregateField_identifier" },
		{ "RptqDocumentElement", "referencesField1_identifier" },
		{ "RptqDocumentElement", "referencesField2_identifier" },
		{ "RptqQueryGroup", "hasField_identifier" },
		{ "RptqQuerySort", "hasField_identifier" },
		{ "RptqQueryLinks", "hasLeftField_identifier" },
		{ "RptqQueryLinks", "hasRightField_identifier" },
		{ "RptqQueryPredicate", "hasLeftField_identifier" },
		{ "RptqQueryPredicate", "hasRightField_identifier" },
	};
	if (hasFieldImageColumn) {
		statement = NULL;
		if (sqlite3_prepare_v2(database, "SELECT \"referencesField_identifier\" FROM \"RptqDocumentElement\" WHERE \"referencesField_identifier\" IS NOT NULL;", -1, &statement, NULL) != SQLITE_OK) {
			if (error) *error = MADQLPersistSQLiteError(database, @"Could not validate document field references");
			return NO;
		}
		while (sqlite3_step(statement) == SQLITE_ROW) {
			if (MADQLColumnIsNull(statement, 0)) continue;
			int64_t fieldID = sqlite3_column_int64(statement, 0);
			if (fieldID == 0) continue;
			if (![publicFieldIDs containsObject: @(fieldID)]) {
				sqlite3_finalize(statement);
				if (error) *error = MADQLPersistError(@"invalid_field_reference",
					[NSString stringWithFormat: @"A layout element references field %lld, which is not a public output of this document.", (long long)fieldID]);
				return NO;
			}
		}
		sqlite3_finalize(statement);
	}
	for (size_t index = 0; index < sizeof(references) / sizeof(references[0]); index++) {
		NSString *sql = [[NSString alloc] initWithFormat: @"SELECT \"%@\" FROM \"%@\" WHERE \"%@\" IS NOT NULL;",
			[NSString stringWithUTF8String: references[index].column],
			[NSString stringWithUTF8String: references[index].table],
			[NSString stringWithUTF8String: references[index].column]];
		statement = NULL;
		// A legacy revision-5 document tables are part of the base schema; guard
		// missing optional tables as failures rather than pretending they are empty.
		if (sqlite3_prepare_v2(database, sql.UTF8String, -1, &statement, NULL) != SQLITE_OK) {
			if (error) *error = MADQLPersistSQLiteError(database, @"Could not validate document field references");
			return NO;
		}
		while (sqlite3_step(statement) == SQLITE_ROW) {
			if (MADQLColumnIsNull(statement, 0)) continue;
			int64_t fieldID = sqlite3_column_int64(statement, 0);
			if (fieldID == 0) continue;
			if (![publicFieldIDs containsObject: @(fieldID)]) {
				if (error) *error = MADQLPersistError(@"invalid_field_reference",
					[NSString stringWithFormat: @"The document references query field %lld, which is not a public MADQL output.", (long long)fieldID]);
				sqlite3_finalize(statement);
				return NO;
			}
		}
		sqlite3_finalize(statement);
	}

	program.queryIDByNodeID = queryIDByNode;
	program.fieldIDByOutputIdentifier = fieldIDByOutput;
	return YES;
}

#pragma mark - Read + validate

static NSDictionary *MADQLSourceRecordByID(NSArray<NSDictionary *> *sourceRows) {
	NSMutableDictionary *result = [NSMutableDictionary dictionary];
	for (NSDictionary *row in sourceRows) result[row[@"identifier"]] = row;
	return result;
}

static BOOL MADQLReadValidatedProgramFromDatabase(void *databaseVoid, MADQLPersistedRows * _Nullable preloadedRows,
												  MADQLDocumentStoredProgram **outProgram, NSError **error) {
	sqlite3 *database = (sqlite3 *)databaseVoid;
	MADQLPersistedRows *rows = preloadedRows;
	if (rows == nil) {
		if (!MADQLReadRowsFromDatabase(database, &rows, error)) return NO;
	}
	if (rows.formatVersion != MADQLDocumentFormatVersion) {
		if (error) *error = MADQLPersistError(@"unsupported_format_version",
			[NSString stringWithFormat: @"Unsupported MADQL definition format version %ld.", (long)rows.formatVersion]);
		return NO;
	}
	if (rows.languageVersion != MADQLDocumentLanguageVersion &&
		rows.languageVersion != MADQLDocumentLanguageVersionExtended) {
		if (error) *error = MADQLPersistError(@"unsupported_language_version",
			[NSString stringWithFormat: @"Unsupported MADQL language version %ld.", (long)rows.languageVersion]);
		return NO;
	}
	if (![MADQLDocumentPersistence isValidDefinitionDigest: rows.definitionDigest]) {
		if (error) *error = MADQLPersistError(@"invalid_definition_digest", @"The stored MADQL definition digest is malformed.");
		return NO;
	}

	// Load endpoints and build the source descriptor dictionary/catalog.
	NSMutableArray<MADQLDocumentSource *> *sources = [NSMutableArray array];
	if (!MADQLLoadSourceDetails(database, rows.sources, sources, error)) return NO;
	NSMutableDictionary<NSString *, MADQLSourceDescriptor *> *bindings = [NSMutableDictionary dictionary];
	for (MADQLDocumentSource *source in sources) {
		NSString *token = [MADQLDocumentPersistence normalizedDriverTokenForSource: source];
		if (token.length == 0) {
			if (error) *error = MADQLPersistError(@"unsupported_source_driver",
				[NSString stringWithFormat: @"The source '%@' uses a driver this build cannot bind.", source.logicalName]);
			return NO;
		}
		bindings[source.logicalName] = [[MADQLSourceDescriptor alloc] initWithLogicalName: source.logicalName
																			driverToken: token
																				   host: source.host
																				   port: source.port
																			   database: source.databaseName
																			   instance: source.instance
																			   filePath: source.filePath];
	}
	MADQLStoredSourceCatalog *catalog = MADQLBuildStoredCatalog(database, rows.sources, error);
	if (catalog == nil) return NO;

	// Unbound reconstruction for canonical text and the returned statement.
	MADQLStatement *canonicalStatement = nil;
	MADQLRebuildContext *canonicalContext = [[MADQLRebuildContext alloc] init];
	if (!MADQLBuildStatementFromRows(rows, canonicalContext, &canonicalStatement, error)) return NO;
	NSString *canonicalText = MADQLCanonicalTextForStatement(canonicalStatement);
	if (![canonicalText isEqualToString: rows.canonicalText]) {
		if (error) *error = MADQLPersistError(@"secondary_text_mismatch",
			@"The retained canonical MADQL text disagrees with the structured definition.");
		return NO;
	}
	NSString *digest = [MADQLDocumentPersistence definitionDigestForCanonicalText: canonicalText];
	if (![digest isEqualToString: rows.definitionDigest]) {
		if (error) *error = MADQLPersistError(@"digest_mismatch",
			@"The stored MADQL definition digest disagrees with the structured definition.");
		return NO;
	}

	// A separate reconstruction for binding so the returned statement stays unannotated.
	MADQLStatement *bindingStatement = nil;
	MADQLRebuildContext *bindingContext = [[MADQLRebuildContext alloc] init];
	if (!MADQLBuildStatementFromRows(rows, bindingContext, &bindingStatement, error)) return NO;
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: bindingStatement bindings: bindings catalog: catalog];
	if (!bound.succeeded) {
		if (error) *error = MADQLPersistBindingError(bound.diagnostics, @"validate");
		return NO;
	}
	if (![bound.rootNodeID isEqualToString: rows.rootNodeID]) {
		if (error) *error = MADQLPersistError(@"root_node_mismatch", @"The bound root node disagrees with the stored root node.");
		return NO;
	}
	// Binder may reassign node IDs by span order; they must match the stored IDs.
	for (NSDictionary *node in rows.nodes) {
		NSString *nodeID = node[@"nodeID"];
		MADQLSelectQuery *query = bindingContext.queriesByNodeID[nodeID];
		if (query == nil || ![query.nodeID isEqualToString: nodeID]) {
			if (error) *error = MADQLPersistError(@"node_id_mismatch",
				[NSString stringWithFormat: @"Stored query node ID '%@' disagrees with its structural order.", nodeID]);
			return NO;
		}
	}

	// Bound nodes and outputs must match the stored public projections.
	NSUInteger realBoundNodeCount = 0;
	for (MADQLBoundNode *boundNode in bound.nodesByID.allValues) {
		if (!boundNode.isSynthetic) realBoundNodeCount++;
	}
	if (realBoundNodeCount != rows.nodes.count) {
		if (error) *error = MADQLPersistError(@"node_count_mismatch", @"The bound query graph size disagrees with the stored MADQL nodes.");
		return NO;
	}
	NSDictionary *sourceByID = MADQLSourceRecordByID(rows.sources);
	for (NSDictionary *node in rows.nodes) {
		NSString *nodeID = node[@"nodeID"];
		MADQLBoundNode *boundNode = bound.nodesByID[nodeID];
		if (boundNode == nil || boundNode.isSynthetic) {
			if (error) *error = MADQLPersistError(@"missing_bound_node",
				[NSString stringWithFormat: @"The stored query node '%@' did not bind.", nodeID]);
			return NO;
		}
		NSArray<NSDictionary *> *storedOutputs = rows.outputsByNode[nodeID] ?: @[];
		if (boundNode.outputs.count != storedOutputs.count) {
			if (error) *error = MADQLPersistError(@"output_count_mismatch",
				[NSString stringWithFormat: @"Query node '%@' stores %lu outputs but binds %lu.",
					nodeID, (unsigned long)storedOutputs.count, (unsigned long)boundNode.outputs.count]);
			return NO;
		}
		for (NSUInteger index = 0; index < storedOutputs.count; index++) {
			NSDictionary *stored = storedOutputs[index];
			MADQLBoundOutput *actual = boundNode.outputs[index];
			if (![actual.identifier isEqualToString: stored[@"outputIdentifier"]] ||
				![actual.key isEqualToString: stored[@"key"]] ||
				actual.ordinal != [stored[@"ordinal"] unsignedIntegerValue] ||
				(NSInteger)actual.kind != [stored[@"valueKind"] integerValue] ||
				(NSInteger)actual.scale != [stored[@"decimalScale"] integerValue] ||
				actual.nullable != [stored[@"nullable"] boolValue]) {
				if (error) *error = MADQLPersistError(@"output_mismatch",
					[NSString stringWithFormat: @"Stored output '%@' of query node '%@' disagrees with the bound definition.",
						stored[@"key"], nodeID]);
				return NO;
			}
			NSString *storedKeyText = stored[@"key"];
			if (storedKeyText.length == 0) {
				if (error) *error = MADQLPersistError(@"invalid_output_key", @"A stored output has an empty key.");
				return NO;
			}
		}

		// Validate physical source and derived-target bindings against stored relation rows.
		NSMutableArray<MADQLRelation *> *leaves = [NSMutableArray array];
		NSMutableArray<MADQLRelation *> *stack = [NSMutableArray array];
		if (boundNode.query.fromRelation != nil) [stack addObject: boundNode.query.fromRelation];
		while (stack.count > 0) {
			MADQLRelation *relation = stack.lastObject;
			[stack removeLastObject];
			if (relation.kind == MADQLRelationKindJoin) {
				if (relation.right != nil) [stack addObject: relation.right];
				if (relation.left != nil) [stack addObject: relation.left];
			} else {
				[leaves addObject: relation];
			}
		}
		if (leaves.count != boundNode.inputs.count) {
			if (error) *error = MADQLPersistError(@"input_mismatch",
				[NSString stringWithFormat: @"Query node '%@' has %lu inputs but %lu relation leaves.",
					nodeID, (unsigned long)boundNode.inputs.count, (unsigned long)leaves.count]);
			return NO;
		}
		for (NSUInteger index = 0; index < leaves.count; index++) {
			MADQLRelation *relation = leaves[index];
			MADQLBoundInput *input = boundNode.inputs[index];
			NSDictionary *info = bindingContext.relationInfoByPointer[[NSValue valueWithPointer: (__bridge const void *)relation]];
			if (info == nil) {
				if (error) *error = MADQLPersistError(@"relation_mismatch", @"A bound relation is not present in the stored tree.");
				return NO;
			}
			if (relation.kind == MADQLRelationKindTable) {
				id sourceIDValue = info[@"sourceID"];
				if (sourceIDValue == [NSNull null]) {
					if (input.withName.length == 0) {
						if (error) *error = MADQLPersistError(@"source_binding_mismatch",
							[NSString stringWithFormat: @"Table relation in '%@' has no stored source binding and did not resolve to a WITH definition.", nodeID]);
						return NO;
					}
				} else {
					NSDictionary *sourceRow = sourceByID[sourceIDValue];
					NSString *logicalName = sourceRow[@"logicalName"];
					if (logicalName.length == 0 || ![input.sourceName isEqualToString: logicalName] ||
						input.withName.length > 0) {
						if (error) *error = MADQLPersistError(@"source_binding_mismatch",
							[NSString stringWithFormat: @"Table relation in '%@' disagrees with its stored source symbol.", nodeID]);
						return NO;
					}
				}
			} else if (relation.kind == MADQLRelationKindDerived) {
				id target = info[@"targetNodeID"];
				if (target == [NSNull null] || ![target isEqualToString: input.upstreamNodeID]) {
					if (error) *error = MADQLPersistError(@"derived_target_mismatch",
						[NSString stringWithFormat: @"Derived relation in '%@' disagrees with its stored target node.", nodeID]);
					return NO;
				}
			}
		}
	}

	MADQLDocumentStoredProgram *program = [[MADQLDocumentStoredProgram alloc] init];
	program.statement = canonicalStatement;
	program.rootNodeID = rows.rootNodeID;
	program.sources = sources;
	program.canonicalText = canonicalText;
	program.definitionDigest = digest;
	program.parameters = canonicalStatement.parameters;
	if (!MADQLValidateBridge(database, rows, program, error)) return NO;
	if (outProgram != NULL) *outProgram = program;
	return YES;
}


#pragma mark - Writing the normalized tree

static BOOL MADQLWriteExpressionTree(sqlite3 *database, MADQLExpression *expression, NSString *nodeID,
									 NSInteger ownerKind, int64_t ownerID, int64_t *outIdentifier, NSError **error);

static BOOL MADQLWriteNamePath(sqlite3 *database, MADQLName *name, NSInteger ownerKind, int64_t ownerID, NSError **error) {
	if (name == nil) return YES;
	NSUInteger expected = 0;
	for (MADQLIdentifier *component in name.components) {
		if (component.text.length == 0) {
			if (error) *error = MADQLPersistError(@"invalid_identifier", @"An identifier component is empty.");
			return NO;
		}
		if (!MADQLRunSQL(database,
			@"INSERT INTO \"RptqMADQLNamePath\" (\"ownerKind\", \"ownerID\", \"ordinal\", \"component\", \"quoted\") VALUES (?, ?, ?, ?, ?);",
			@[ @(ownerKind), @(ownerID), @(expected), component.text, @(component.quoted) ], NULL, error)) {
			return NO;
		}
		expected++;
	}
	return YES;
}

static BOOL MADQLWriteExpressionTree(sqlite3 *database, MADQLExpression *expression, NSString *nodeID,
									 NSInteger ownerKind, int64_t ownerID, int64_t *outIdentifier, NSError **error) {
	if (expression == nil) {
		if (error) *error = MADQLPersistError(@"missing_expression", @"A required expression is missing.");
		return NO;
	}
	int64_t expressionID = 0;
	NSString *literalText = expression.kind == MADQLExpressionKindLiteral ? expression.literalText : nil;
	NSArray *params = @[
		nodeID, @(ownerKind), @(ownerID),
		@(expression.kind), @(expression.operation),
		@(expression.literalKind), MADQLValueOrNull(literalText), @(expression.literalBoolean),
		MADQLValueOrNull(expression.parameterName),
		@(expression.aggregateKind), @(expression.aggregateDistinct), @(expression.aggregateStar),
	];
	if (!MADQLRunSQL(database,
		@"INSERT INTO \"RptqMADQLExpression\" (\"nodeID\", \"ownerKind\", \"ownerID\", \"kind\", \"operation\", \"literalKind\", \"literalText\", \"literalBoolean\", \"parameterName\", \"aggregateKind\", \"aggregateDistinct\", \"aggregateStar\") VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);",
		params, &expressionID, error)) {
		return NO;
	}
	if (expression.kind == MADQLExpressionKindFunction || expression.kind == MADQLExpressionKindCast) {
		NSInteger scalarFunction = expression.kind == MADQLExpressionKindFunction ? (NSInteger)expression.scalarFunction : 0;
		NSInteger castTypeKind = expression.kind == MADQLExpressionKindCast ? (NSInteger)expression.castTypeKind : 0;
		NSUInteger castPrecision = expression.kind == MADQLExpressionKindCast ? expression.castPrecision : 0;
		NSUInteger castScale = expression.kind == MADQLExpressionKindCast ? expression.castScale : 0;
		if (!MADQLRunSQL(database,
			@"INSERT INTO \"RptqMADQLExpressionExtension\" (\"expressionID\", \"programID\", \"scalarFunction\", \"castTypeKind\", \"castPrecision\", \"castScale\") VALUES (?, 1, ?, ?, ?, ?);",
			@[ @(expressionID), @(scalarFunction), @(castTypeKind), @(castPrecision), @(castScale) ],
			NULL, error)) {
			return NO;
		}
	}
	if (expression.kind == MADQLExpressionKindReference) {
		if (expression.name == nil || expression.name.components.count == 0) {
			if (error) *error = MADQLPersistError(@"invalid_expression", @"A field reference has no name.");
			return NO;
		}
		if (!MADQLWriteNamePath(database, expression.name, 0, expressionID, error)) return NO;
	}
	if (expression.kind == MADQLExpressionKindParameter && expression.parameterName.length == 0) {
		if (error) *error = MADQLPersistError(@"invalid_expression", @"A parameter reference has no name.");
		return NO;
	}

	int64_t operandID = 0;
	if (expression.operand != nil) {
		if (!MADQLWriteExpressionTree(database, expression.operand, nodeID, -1, expressionID, &operandID, error)) return NO;
		if (!MADQLRunSQL(database, @"UPDATE \"RptqMADQLExpression\" SET \"operandID\" = ? WHERE \"identifier\" = ?;",
			@[ @(operandID), @(expressionID) ], NULL, error)) return NO;
	}
	int64_t leftID = 0;
	if (expression.left != nil) {
		if (!MADQLWriteExpressionTree(database, expression.left, nodeID, -1, expressionID, &leftID, error)) return NO;
		if (!MADQLRunSQL(database, @"UPDATE \"RptqMADQLExpression\" SET \"leftID\" = ? WHERE \"identifier\" = ?;",
			@[ @(leftID), @(expressionID) ], NULL, error)) return NO;
	}
	int64_t rightID = 0;
	if (expression.right != nil) {
		if (!MADQLWriteExpressionTree(database, expression.right, nodeID, -1, expressionID, &rightID, error)) return NO;
		if (!MADQLRunSQL(database, @"UPDATE \"RptqMADQLExpression\" SET \"rightID\" = ? WHERE \"identifier\" = ?;",
			@[ @(rightID), @(expressionID) ], NULL, error)) return NO;
	}
	int64_t elseID = 0;
	if (expression.elseExpression != nil) {
		if (!MADQLWriteExpressionTree(database, expression.elseExpression, nodeID, -1, expressionID, &elseID, error)) return NO;
		if (!MADQLRunSQL(database, @"UPDATE \"RptqMADQLExpression\" SET \"elseID\" = ? WHERE \"identifier\" = ?;",
			@[ @(elseID), @(expressionID) ], NULL, error)) return NO;
	}
	NSUInteger argumentOrdinal = 0;
	for (MADQLExpression *argument in expression.arguments) {
		int64_t argumentID = 0;
		if (!MADQLWriteExpressionTree(database, argument, nodeID, -1, expressionID, &argumentID, error)) return NO;
		if (!MADQLRunSQL(database,
			@"INSERT INTO \"RptqMADQLExpressionArgument\" (\"expressionID\", \"ordinal\", \"argumentID\") VALUES (?, ?, ?);",
			@[ @(expressionID), @(argumentOrdinal), @(argumentID) ], NULL, error)) {
			return NO;
		}
		argumentOrdinal++;
	}
	if (outIdentifier != NULL) *outIdentifier = expressionID;
	return YES;
}

@interface MADQLWriteNodeInfo : NSObject
@property (strong, nonatomic) MADQLSelectQuery *query;
@property (copy, nonatomic) NSString *nodeID;
@property (copy, nonatomic, nullable) NSString *parentNodeID;
@property (nonatomic) BOOL isWithDefinition;
@property (strong, nonatomic, nullable) MADQLIdentifier *withName;
@property (nonatomic) NSInteger ordinal;
@end
@implementation MADQLWriteNodeInfo
@end

static NSInteger MADQLNodeOrdinal(NSString *nodeID, NSUInteger fallback) {
	if ([nodeID hasPrefix: @"q"]) {
		NSScanner *scanner = [NSScanner scannerWithString: [nodeID substringFromIndex: 1]];
		NSInteger value = 0;
		if ([scanner scanInteger: &value] && scanner.isAtEnd && value >= 0) return value;
	}
	return (NSInteger)fallback;
}

static NSString *MADQLSpanKey(MADQLSpan * _Nullable span) {
	if (span == nil || span.startByte == NSNotFound) return nil;
	return [NSString stringWithFormat: @"%lu:%lu", (unsigned long)span.startByte, (unsigned long)span.endByte];
}

static void MADQLCollectQueryList(MADQLSelectQuery *query, NSMutableArray<MADQLSelectQuery *> *out) {
	if (query == nil) return;
	[out addObject: query];
	for (MADQLWithDefinition *definition in query.withDefinitions) {
		MADQLCollectQueryList(definition.query, out);
	}
	if (query.isSetQuery) {
		if (query.setLeft != nil) MADQLCollectQueryList(query.setLeft, out);
		if (query.setRight != nil) MADQLCollectQueryList(query.setRight, out);
	}
	MADQLRelation *root = query.fromRelation;
	if (root != nil) {
		NSMutableArray<MADQLRelation *> *stack = [NSMutableArray arrayWithObject: root];
		// Preserve left-to-right order: push right before left.
		while (stack.count > 0) {
			MADQLRelation *relation = stack.lastObject;
			[stack removeLastObject];
			if (relation.kind == MADQLRelationKindJoin) {
				if (relation.right != nil) [stack addObject: relation.right];
				if (relation.left != nil) [stack addObject: relation.left];
			} else if (relation.kind == MADQLRelationKindDerived) {
				MADQLCollectQueryList(relation.query, out);
			}
		}
	}
}

static void MADQLCollectRelationLeaves(MADQLRelation *relation, NSMutableArray<MADQLRelation *> *out) {
	if (relation == nil) return;
	if (relation.kind == MADQLRelationKindJoin) {
		MADQLCollectRelationLeaves(relation.left, out);
		MADQLCollectRelationLeaves(relation.right, out);
	} else {
		[out addObject: relation];
	}
}

static BOOL MADQLWriteRelationTree(sqlite3 *database, MADQLRelation *relation, NSString *nodeID,
								   MADQLWriteNodeInfo *nodeInfo, id parentRelation, NSInteger childRole,
								   NSUInteger *nextOrdinal, NSInteger *nextInputIndex,
								   NSArray<MADQLBoundInput *> *boundInputs,
								   NSDictionary<NSString *, NSNumber *> *sourceIDsByLogicalName,
								   NSDictionary<NSString *, NSString *> *nodeIDBySpanKey,
								   NSDictionary<NSValue *, NSString *> *nodeIDByPointer,
								   NSError **error) {
	if (relation == nil) {
		if (error) *error = MADQLPersistError(@"invalid_relation", @"A relation is missing in the tree.");
		return NO;
	}
	if (relation.kind != MADQLRelationKindTable && relation.kind != MADQLRelationKindDerived &&
		relation.kind != MADQLRelationKindJoin) {
		if (error) *error = MADQLPersistError(@"invalid_relation", @"A relation has an unknown kind.");
		return NO;
	}
	int64_t relationID = 0;
	NSInteger kind = relation.kind;
	id sourceIDValue = [NSNull null];
	id targetNodeID = [NSNull null];
	NSNumber *boundInputIndex = nil;
	if (relation.kind == MADQLRelationKindTable || relation.kind == MADQLRelationKindDerived) {
		if ((NSUInteger)*nextInputIndex >= boundInputs.count) {
			if (error) *error = MADQLPersistError(@"input_mismatch", @"The bound query has fewer inputs than relation leaves.");
			return NO;
		}
		MADQLBoundInput *boundInput = boundInputs[(NSUInteger)*nextInputIndex];
		boundInputIndex = @(*nextInputIndex);
		(*nextInputIndex)++;
		if (relation.kind == MADQLRelationKindTable) {
			if (boundInput.withName.length > 0) {
				sourceIDValue = [NSNull null];
			} else {
				NSString *sourceName = boundInput.sourceName;
				NSNumber *sourceID = sourceName.length > 0 ? sourceIDsByLogicalName[sourceName] : nil;
				if (sourceID == nil) {
					if (error) *error = MADQLPersistError(@"unresolved_source_binding",
						[NSString stringWithFormat: @"Table relation in '%@' has no declared source symbol.", nodeID]);
					return NO;
				}
				sourceIDValue = sourceID;
			}
			if (relation.path == nil || relation.path.components.count == 0) {
				if (error) *error = MADQLPersistError(@"invalid_relation", @"A table relation has no table path.");
				return NO;
			}
		} else {
			if (relation.query == nil) {
				if (error) *error = MADQLPersistError(@"invalid_relation", @"A derived relation has no query.");
				return NO;
			}
			NSString *target = nil;
			NSValue *pointerKey = [NSValue valueWithPointer: (__bridge const void *)relation.query];
			target = nodeIDByPointer[pointerKey];
			if (target == nil) target = nodeIDBySpanKey[MADQLSpanKey(relation.query.span) ?: @""];
			if (target == nil) {
				if (error) *error = MADQLPersistError(@"unmapped_query_node", @"A derived relation's query has no node identity.");
				return NO;
			}
			targetNodeID = target;
			if (boundInput.upstreamNodeID.length > 0 && ![boundInput.upstreamNodeID isEqualToString: target]) {
				if (error) *error = MADQLPersistError(@"derived_target_mismatch",
					[NSString stringWithFormat: @"A derived relation in '%@' binds a different target query.", nodeID]);
				return NO;
			}
		}
	}
	if (relation.kind == MADQLRelationKindJoin) {
		if (relation.left == nil || relation.right == nil) {
			if (error) *error = MADQLPersistError(@"invalid_relation", @"A join relation is missing an operand.");
			return NO;
		}
		if (relation.joinType < MADQLJoinTypeInner || relation.joinType > MADQLJoinTypeFull) {
			if (error) *error = MADQLPersistError(@"invalid_relation", @"A join relation has an unknown join type.");
			return NO;
		}
	}
	NSString *alias = relation.alias.text;
	BOOL aliasQuoted = relation.alias.quoted;
	NSArray *params = @[
		nodeID, @(*nextOrdinal), MADQLValueOrNull(parentRelation), @(childRole), @(kind),
		sourceIDValue, targetNodeID, MADQLValueOrNull(alias), @(aliasQuoted),
		@(relation.aliasWasExplicit), @(relation.joinType), @(relation.explicitParentheses),
	];
	(*nextOrdinal)++;
	if (!MADQLRunSQL(database,
		@"INSERT INTO \"RptqMADQLRelation\" (\"nodeID\", \"ordinal\", \"parentRelationID\", \"childRole\", \"kind\", \"sourceID\", \"targetNodeID\", \"alias\", \"aliasQuoted\", \"aliasWasExplicit\", \"joinType\", \"explicitParentheses\") VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);",
		params, &relationID, error)) {
		return NO;
	}
	if (relation.kind == MADQLRelationKindTable) {
		if (!MADQLWriteNamePath(database, relation.path, 1, relationID, error)) return NO;
	}
	if (relation.kind == MADQLRelationKindJoin) {
		if (relation.onExpression != nil) {
			int64_t onID = 0;
			if (!MADQLWriteExpressionTree(database, relation.onExpression, nodeID, 4, relationID, &onID, error)) return NO;
			if (!MADQLRunSQL(database, @"UPDATE \"RptqMADQLRelation\" SET \"onExpressionID\" = ? WHERE \"identifier\" = ?;",
				@[ @(onID), @(relationID) ], NULL, error)) return NO;
		}
		if (!MADQLWriteRelationTree(database, relation.left, nodeID, nodeInfo, @(relationID), 1, nextOrdinal,
									nextInputIndex, boundInputs, sourceIDsByLogicalName, nodeIDBySpanKey, nodeIDByPointer, error)) return NO;
		if (!MADQLWriteRelationTree(database, relation.right, nodeID, nodeInfo, @(relationID), 2, nextOrdinal,
									nextInputIndex, boundInputs, sourceIDsByLogicalName, nodeIDBySpanKey, nodeIDByPointer, error)) return NO;
	}
	(void)boundInputIndex;
	return YES;
}

static BOOL MADQLExpressionUsesExtendedLanguage(MADQLExpression *expression) {
	if (expression == nil) return NO;
	if (expression.kind == MADQLExpressionKindFunction || expression.kind == MADQLExpressionKindCast) return YES;
	if (expression.operation == MADQLExpressionOperatorRemainder) return YES;
	if (MADQLExpressionUsesExtendedLanguage(expression.operand)) return YES;
	if (MADQLExpressionUsesExtendedLanguage(expression.left)) return YES;
	if (MADQLExpressionUsesExtendedLanguage(expression.right)) return YES;
	if (MADQLExpressionUsesExtendedLanguage(expression.elseExpression)) return YES;
	for (MADQLExpression *argument in expression.arguments) {
		if (MADQLExpressionUsesExtendedLanguage(argument)) return YES;
	}
	return NO;
}

static BOOL MADQLRelationUsesExtendedLanguage(MADQLRelation *relation) {
	if (relation == nil) return NO;
	if (relation.kind == MADQLRelationKindJoin) {
		if (MADQLRelationUsesExtendedLanguage(relation.left)) return YES;
		if (MADQLRelationUsesExtendedLanguage(relation.right)) return YES;
		if (MADQLExpressionUsesExtendedLanguage(relation.onExpression)) return YES;
	} else if (relation.kind == MADQLRelationKindDerived) {
		// The derived query is scanned through its own node walk below.
	}
	return NO;
}

static BOOL MADQLQueryUsesExtendedLanguage(MADQLSelectQuery *query) {
	if (query == nil) return NO;
	if (query.isSetQuery) return YES;
	for (MADQLWithDefinition *definition in query.withDefinitions) {
		if (MADQLQueryUsesExtendedLanguage(definition.query)) return YES;
	}
	for (MADQLSelectItem *item in query.selectItems) {
		if (MADQLExpressionUsesExtendedLanguage(item.expression)) return YES;
	}
	if (MADQLExpressionUsesExtendedLanguage(query.whereExpression)) return YES;
	for (MADQLExpression *group in query.groupByExpressions) {
		if (MADQLExpressionUsesExtendedLanguage(group)) return YES;
	}
	if (MADQLExpressionUsesExtendedLanguage(query.havingExpression)) return YES;
	NSMutableArray<MADQLRelation *> *relations = [NSMutableArray array];
	if (query.fromRelation != nil) [relations addObject: query.fromRelation];
	while (relations.count > 0) {
		MADQLRelation *relation = relations.lastObject;
		[relations removeLastObject];
		if (relation.kind == MADQLRelationKindJoin) {
			if (MADQLRelationUsesExtendedLanguage(relation)) return YES;
			if (relation.left != nil) [relations addObject: relation.left];
			if (relation.right != nil) [relations addObject: relation.right];
		} else if (relation.kind == MADQLRelationKindDerived) {
			if (MADQLQueryUsesExtendedLanguage(relation.query)) return YES;
		}
	}
	if (query.isSetQuery) {
		if (MADQLQueryUsesExtendedLanguage(query.setLeft)) return YES;
		if (MADQLQueryUsesExtendedLanguage(query.setRight)) return YES;
	}
	return NO;
}

@implementation MADQLDocumentPersistence

+ (BOOL)statementUsesExtendedLanguage:(MADQLStatement *)statement {
	if (statement == nil) return NO;
	return MADQLQueryUsesExtendedLanguage(statement.rootQuery);
}

+ (NSInteger)languageVersionInDatabase:(void *)databaseVoid {
	sqlite3 *database = (sqlite3 *)databaseVoid;
	if (database == NULL) return 0;
	sqlite3_stmt *statement = NULL;
	if (sqlite3_prepare_v2(database, "SELECT \"languageVersion\" FROM \"RptqMADQLProgram\" WHERE \"identifier\" = 1;", -1, &statement, NULL) != SQLITE_OK) {
		return 0;
	}
	NSInteger version = 0;
	if (sqlite3_step(statement) == SQLITE_ROW) version = (NSInteger)sqlite3_column_int64(statement, 0);
	sqlite3_finalize(statement);
	return version;
}

+ (BOOL)isValidDefinitionDigest:(nullable NSString *)digest {
	if (![digest isKindOfClass: [NSString class]]) return NO;
	if (![digest hasPrefix: MADQLDocumentDefinitionDigestPrefix]) return NO;
	NSString *hex = [digest substringFromIndex: MADQLDocumentDefinitionDigestPrefix.length];
	if (hex.length != 64) return NO;
	for (NSUInteger index = 0; index < hex.length; index++) {
		unichar character = [hex characterAtIndex: index];
		BOOL digit = (character >= '0' && character <= '9');
		BOOL lower = (character >= 'a' && character <= 'f');
		if (!digit && !lower) return NO;
	}
	return YES;
}
+ (NSString *)definitionDigestForCanonicalText:(NSString *)canonicalText {
	NSData *data = [(canonicalText ?: @"") dataUsingEncoding: NSUTF8StringEncoding] ?: [NSData data];
	return [MADQLDocumentDefinitionDigestPrefix stringByAppendingString:
		[MADSHA256 hexStringForDigest: [MADSHA256 digestOfData: data]]];
}
+ (BOOL)storeHasMADQLDefinition:(MADStore *)store {
	return store != nil && store.isOpen && store.isMADQLStore;
}
+ (NSString *)normalizedDriverTokenForSource:(MADQLDocumentSource *)source {
	NSString *token = source.driverToken;
	if ([token isEqualToString: @"sqlite3"] || [token isEqualToString: @"mysql"] ||
		[token isEqualToString: @"postgres"] || [token isEqualToString: @"sqlserver"]) {
		return token;
	}
	switch ((MADDatabaseType)source.databaseDriverTypeEnum) {
		case MADDatabaseTypeSqlite3: return @"sqlite3";
		case MADDatabaseTypeMySQL: return @"mysql";
		case MADDatabaseTypePostgres: return @"postgres";
		case MADDatabaseTypeTDS: return @"sqlserver";
		default: break;
	}
	NSString *lower = token.lowercaseString;
	if ([lower containsString: @"sqlite"]) return @"sqlite3";
	if ([lower containsString: @"mysql"]) return @"mysql";
	if ([lower containsString: @"postgres"]) return @"postgres";
	if ([lower containsString: @"sql"] || [lower containsString: @"tds"] || [lower containsString: @"freetds"]) return @"sqlserver";
	NSString *driverIdentifier = source.driverIdentifier.lowercaseString;
	if ([driverIdentifier containsString: @"sqlite"]) return @"sqlite3";
	if ([driverIdentifier containsString: @"mysql"]) return @"mysql";
	if ([driverIdentifier containsString: @"postgres"]) return @"postgres";
	if ([driverIdentifier containsString: @"sql"] || [driverIdentifier containsString: @"tds"]) return @"sqlserver";
	return @"";
}
+ (nullable MADQLDocumentStoredProgram *)readProgramFromStore:(MADStore *)store error:(NSError **)error {
	if (store == nil || !store.isOpen || !store.isMADQLStore) {
		if (error) *error = MADQLPersistError(@"not_madql_document", @"The document does not carry a revision-5 MADQL definition.");
		return nil;
	}
	__block MADQLDocumentStoredProgram *program = nil;
	__block NSError *readError = nil;
	__block NSError *operationError = nil;
	BOOL ok = [store performMADQLRead:^BOOL(void *database, NSError *__autoreleasing *blockError) {
		(void)blockError;
		NSError *validationError = nil;
		if (![MADQLDocumentStoreAccess validateMarkerInDatabase: database
												   storeVersion: store.storeVersion
														  error: &validationError]) {
			readError = validationError;
			return NO;
		}
		if (!MADQLReadValidatedProgramFromDatabase(database, nil, &program, &validationError)) {
			readError = validationError;
			return NO;
		}
		return YES;
	} error: &operationError];
	if (!ok) {
		if (error) *error = readError ?: operationError ?: MADQLPersistError(@"read_failed", @"The MADQL definition could not be read.");
		return nil;
	}
	return program;
}


+ (BOOL)writeProgram:(MADQLStatement *)statement
	   boundStatement:(MADQLBoundStatement *)boundStatement
	sourceDatabaseIDs:(NSDictionary<NSString *, NSNumber *> *)sourceDatabaseIDs
	   queryIDsByNode:(NSDictionary<NSString *, NSNumber *> *)queryIDsByNode
	 fieldIDsByOutput:(NSDictionary<NSString *, NSNumber *> *)fieldIDsByOutput
			   store:(MADStore *)store
			   error:(NSError **)error {
	if (statement == nil || statement.rootQuery == nil) {
		if (error) *error = MADQLPersistError(@"missing_statement", @"A MADQL statement with a root query is required.");
		return NO;
	}
	if (boundStatement == nil || !boundStatement.succeeded) {
		if (error) *error = MADQLPersistError(@"invalid_binding", @"The MADQL program must bind successfully before it is stored.");
		return NO;
	}
	if (store == nil || !store.isOpen) {
		if (error) *error = MADQLPersistError(@"store_unavailable", @"The document store is not open.");
		return NO;
	}

	// Map bound queries to node IDs by pointer and by span so a separately parsed
	// structure statement can be written without expanding stars or annotations.
	// The bound nodes are authoritative: an immutable bound statement produced
	// by stable-ID adoption carries its adopted IDs on the nodes rather than in
	// the shared parsed AST.
	NSMutableDictionary<NSValue *, NSString *> *boundNodeIDByPointer = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, NSString *> *boundNodeIDBySpan = [NSMutableDictionary dictionary];
	for (MADQLBoundNode *boundNode in boundStatement.nodesByID.allValues) {
		MADQLSelectQuery *query = boundNode.query;
		if (boundNode.isSynthetic || query == nil || boundNode.nodeID.length == 0) continue;
		boundNodeIDByPointer[[NSValue valueWithPointer: (__bridge const void *)query]] = boundNode.nodeID;
		NSString *spanKey = MADQLSpanKey(query.span);
		if (spanKey != nil) boundNodeIDBySpan[spanKey] = boundNode.nodeID;
	}

	NSMutableArray<MADQLSelectQuery *> *structureQueries = [NSMutableArray array];
	MADQLCollectQueryList(statement.rootQuery, structureQueries);
	NSMutableDictionary<NSValue *, NSString *> *nodeIDByPointer = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, NSString *> *nodeIDBySpan = [NSMutableDictionary dictionary];
	for (NSUInteger index = 0; index < structureQueries.count; index++) {
		MADQLSelectQuery *query = structureQueries[index];
		NSValue *pointerKey = [NSValue valueWithPointer: (__bridge const void *)query];
		NSString *nodeID = boundNodeIDByPointer[pointerKey];
		if (nodeID == nil) nodeID = boundNodeIDBySpan[MADQLSpanKey(query.span) ?: @""];
		if (nodeID == nil) nodeID = [NSString stringWithFormat: @"q%lu", (unsigned long)index];
		if (nodeID.length == 0) {
			if (error) *error = MADQLPersistError(@"missing_node_id", @"A query node has no stable ID.");
			return NO;
		}
		nodeIDByPointer[pointerKey] = nodeID;
		NSString *spanKey = MADQLSpanKey(query.span);
		if (spanKey != nil) nodeIDBySpan[spanKey] = nodeID;
	}

	// Build node info with scope parents and WITH names.
	NSMutableArray<MADQLWriteNodeInfo *> *nodeInfos = [NSMutableArray array];
	NSMutableSet<NSString *> *seenNodeIDs = [NSMutableSet set];
	__block NSError *nodeError = nil;
	__block void (^collectNodes)(MADQLSelectQuery *, NSString *, BOOL, MADQLIdentifier *);
	collectNodes = ^(MADQLSelectQuery *query, NSString *parentNodeID, BOOL isWith, MADQLIdentifier *withName) {
		if (nodeError != nil) return;
		if (query == nil) return;
		NSValue *pointerKey = [NSValue valueWithPointer: (__bridge const void *)query];
		NSString *nodeID = nodeIDByPointer[pointerKey];
		if (nodeID == nil || [seenNodeIDs containsObject: nodeID]) {
			nodeError = MADQLPersistError(@"duplicate_node", @"A query node is missing an identity or appears twice.");
			return;
		}
		[seenNodeIDs addObject: nodeID];
		MADQLWriteNodeInfo *info = [[MADQLWriteNodeInfo alloc] init];
		info.query = query;
		info.nodeID = nodeID;
		info.parentNodeID = parentNodeID;
		info.isWithDefinition = isWith;
		info.withName = withName;
		info.ordinal = MADQLNodeOrdinal(nodeID, nodeInfos.count);
		[nodeInfos addObject: info];
		for (MADQLWithDefinition *definition in query.withDefinitions) {
			collectNodes(definition.query, nodeID, YES, definition.name);
		}
		if (query.isSetQuery) {
			if (query.setLeft != nil) collectNodes(query.setLeft, nodeID, NO, nil);
			if (query.setRight != nil) collectNodes(query.setRight, nodeID, NO, nil);
		}
		NSMutableArray<MADQLRelation *> *leaves = [NSMutableArray array];
		MADQLCollectRelationLeaves(query.fromRelation, leaves);
		for (MADQLRelation *relation in leaves) {
			if (relation.kind == MADQLRelationKindDerived) {
				collectNodes(relation.query, nodeID, NO, nil);
			}
		}
	};
	collectNodes(statement.rootQuery, nil, NO, nil);
	// Break the recursive block's self-capture cycle after the synchronous walk.
	collectNodes = nil;
	if (nodeError != nil) {
		if (error) *error = nodeError;
		return NO;
	}

	// Confirm every node ID has a bound node and a bridge query ID.
	for (MADQLWriteNodeInfo *info in nodeInfos) {
		if (boundStatement.nodesByID[info.nodeID] == nil || boundStatement.nodesByID[info.nodeID].isSynthetic) {
			if (error) *error = MADQLPersistError(@"missing_bound_node",
				[NSString stringWithFormat: @"The query node '%@' has no bound node.", info.nodeID]);
			return NO;
		}
		if (queryIDsByNode[info.nodeID] == nil) {
			if (error) *error = MADQLPersistError(@"missing_query_bridge",
				[NSString stringWithFormat: @"The query node '%@' has no bridge query row.", info.nodeID]);
			return NO;
		}
	}

	// Determine the ordered source symbols from bound inputs.
	NSMutableArray<NSString *> *usedSourceNames = [NSMutableArray array];
	NSMutableSet<NSString *> *seenSourceNames = [NSMutableSet set];
	NSArray<NSString *> *sortedNodeIDs = [[nodeInfos valueForKey: @"nodeID"] sortedArrayUsingComparator:
		^NSComparisonResult(NSString *a, NSString *b) {
		NSInteger ao = MADQLNodeOrdinal(a, 0), bo = MADQLNodeOrdinal(b, 0);
		if (ao != bo) return ao < bo ? NSOrderedAscending : NSOrderedDescending;
		return [a compare: b];
	}];
	for (NSString *nodeID in sortedNodeIDs) {
		MADQLBoundNode *boundNode = boundStatement.nodesByID[nodeID];
		for (MADQLBoundInput *input in boundNode.inputs) {
			if (input.withName.length > 0) continue;
			if (input.sourceName.length == 0) continue;
			if (![seenSourceNames containsObject: input.sourceName]) {
				[seenSourceNames addObject: input.sourceName];
				[usedSourceNames addObject: input.sourceName];
			}
		}
	}
	if (usedSourceNames.count == 0) {
		if (error) *error = MADQLPersistError(@"missing_source", @"The MADQL definition does not reference a source.");
		return NO;
	}
	NSMutableDictionary<NSString *, NSNumber *> *sourceRowIDByLogicalName = [NSMutableDictionary dictionary];

	NSInteger languageVersion = [MADQLDocumentPersistence statementUsesExtendedLanguage: statement]
		? MADQLDocumentLanguageVersionExtended : MADQLDocumentLanguageVersion;
	if (error != NULL) *error = nil;
	__block BOOL writeSucceeded = NO;
	__block NSError *writeError = nil;
	BOOL transactionOK = [store performMADQLTransaction:^BOOL(void *databaseVoid, NSError *__autoreleasing *blockError) {
		sqlite3 *database = (sqlite3 *)databaseVoid;
		// Clear any previous definition.
		NSMutableArray<NSString *> *tablesToClear = [NSMutableArray arrayWithArray: MADQLStoreExtensionTableNames()];
		[tablesToClear addObjectsFromArray: MADQLStoreExtendedTableNames()];
		for (NSString *table in tablesToClear) {
			if (!MADQLRunSQL(database, [[NSString alloc] initWithFormat: @"DELETE FROM \"%@\";", table], nil, NULL, blockError)) {
				return NO;
			}
		}
		// Program marker placeholder; canonical text and digest are filled after the
		// structure is written and validated by reading it back.
		if (!MADQLRunSQL(database,
			@"INSERT INTO \"RptqMADQLProgram\" (\"identifier\", \"formatVersion\", \"languageVersion\", \"definitionDigest\", \"rootNodeID\", \"canonicalText\") VALUES (1, ?, ?, ?, ?, ?);",
			@[ @(MADQLDocumentFormatVersion), @(languageVersion),
			   @"sha256:0000000000000000000000000000000000000000000000000000000000000000",
			   boundStatement.rootNodeID ?: @"", @"placeholder" ], NULL, blockError)) {
			return NO;
		}
		// Sources.
		for (NSUInteger index = 0; index < usedSourceNames.count; index++) {
			NSString *logicalName = usedSourceNames[index];
			NSNumber *databaseID = sourceDatabaseIDs[logicalName];
			if (databaseID == nil) {
				if (blockError) *blockError = MADQLPersistError(@"missing_source_binding",
					[NSString stringWithFormat: @"The source '%@' has no stored database row.", logicalName]);
				return NO;
			}
			int64_t sourceID = 0;
			if (!MADQLRunSQL(database,
				@"INSERT INTO \"RptqMADQLSource\" (\"programID\", \"ordinal\", \"logicalName\", \"logicalNameQuoted\", \"databaseID\") VALUES (1, ?, ?, ?, ?);",
				@[ @(index), logicalName, @NO, databaseID ], &sourceID, blockError)) {
				return NO;
			}
			sourceRowIDByLogicalName[logicalName] = @(sourceID);
		}
		// Parameters.
		NSUInteger parameterOrdinal = 0;
		for (MADQLParameterDeclaration *declaration in statement.parameters) {
			if (declaration.name == nil || declaration.name.text.length == 0) {
				if (blockError) *blockError = MADQLPersistError(@"invalid_parameter", @"A parameter declaration has no name.");
				return NO;
			}
			if (!MADQLRunSQL(database,
				@"INSERT INTO \"RptqMADQLParameter\" (\"programID\", \"ordinal\", \"name\", \"nameQuoted\", \"typeKind\", \"precision\", \"scale\", \"nullable\") VALUES (1, ?, ?, ?, ?, ?, ?, ?);",
				@[ @(parameterOrdinal), declaration.name.text, @(declaration.name.quoted),
				   @(declaration.typeKind), @(declaration.precision), @(declaration.scale),
				   @(declaration.nullable) ], NULL, blockError)) {
				return NO;
			}
			parameterOrdinal++;
		}
		// Nodes and their contents, ordered by node ordinal for deterministic rows.
		NSArray<MADQLWriteNodeInfo *> *orderedInfos = [nodeInfos sortedArrayUsingComparator:
			^NSComparisonResult(MADQLWriteNodeInfo *a, MADQLWriteNodeInfo *b) {
			if (a.ordinal != b.ordinal) return a.ordinal < b.ordinal ? NSOrderedAscending : NSOrderedDescending;
			return [a.nodeID compare: b.nodeID];
		}];
		for (MADQLWriteNodeInfo *info in orderedInfos) {
			MADQLSelectQuery *query = info.query;
			NSString *nodeID = info.nodeID;
			MADQLBoundNode *boundNode = boundStatement.nodesByID[nodeID];
			NSArray *nodeParams = @[
				nodeID, MADQLValueOrNull(info.parentNodeID), @(info.isWithDefinition ? 1 : 0),
				MADQLValueOrNull(info.withName.text), @(info.withName.quoted ? YES : NO),
				@(query.distinct), queryIDsByNode[nodeID] ?: @0, @1, @(info.ordinal),
				(query.span != nil && query.span.startByte != NSNotFound) ? @((long long)query.span.startByte) : [NSNull null],
				(query.span != nil && query.span.startByte != NSNotFound) ? @((long long)query.span.endByte) : [NSNull null],
			];
			if (!MADQLRunSQL(database,
				@"INSERT INTO \"RptqMADQLQueryNode\" (\"nodeID\", \"programID\", \"scopeParentNodeID\", \"kind\", \"name\", \"nameQuoted\", \"distinct\", \"queryID\", \"projectionMode\", \"ordinal\", \"spanStart\", \"spanEnd\") VALUES (?, 1, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);",
				nodeParams, NULL, blockError)) {
				return NO;
			}
			if (query.isSetQuery) {
				NSString *leftID = nil;
				NSString *rightID = nil;
				if (query.setLeft != nil) {
					leftID = nodeIDByPointer[[NSValue valueWithPointer: (__bridge const void *)query.setLeft]];
					if (leftID == nil) leftID = nodeIDBySpan[MADQLSpanKey(query.setLeft.span) ?: @""];
				}
				if (query.setRight != nil) {
					rightID = nodeIDByPointer[[NSValue valueWithPointer: (__bridge const void *)query.setRight]];
					if (rightID == nil) rightID = nodeIDBySpan[MADQLSpanKey(query.setRight.span) ?: @""];
				}
				BOOL valid = (leftID.length > 0 && ![leftID isEqualToString: nodeID]);
				if (query.setOperation == MADQLSetOperationNone) {
					valid = valid && (rightID == nil || [rightID isEqualToString: nodeID] == NO);
				} else {
					valid = valid && rightID.length > 0 && ![rightID isEqualToString: nodeID];
				}
				if (!valid) {
					if (blockError) *blockError = MADQLPersistError(@"invalid_query_extension",
						[NSString stringWithFormat: @"Query node '%@' has an unmapped set-operation operand.", nodeID]);
					return NO;
				}
				if (!MADQLRunSQL(database,
					@"INSERT INTO \"RptqMADQLQueryExtension\" (\"nodeID\", \"programID\", \"setOperation\", \"leftNodeID\", \"rightNodeID\") VALUES (?, 1, ?, ?, ?);",
					@[ nodeID, @((long long)query.setOperation), leftID,
					   rightID.length > 0 ? rightID : [NSNull null] ], NULL, blockError)) {
					return NO;
				}
			}
			// Select items.
			NSUInteger itemOrdinal = 0;
			for (MADQLSelectItem *item in query.selectItems) {
				int64_t itemID = 0;
				if (!MADQLRunSQL(database,
					@"INSERT INTO \"RptqMADQLSelectItem\" (\"nodeID\", \"ordinal\", \"kind\", \"starQualifier\", \"starQualifierQuoted\", \"alias\", \"aliasQuoted\", \"aliasWasExplicitAS\") VALUES (?, ?, ?, ?, ?, ?, ?, ?);",
					@[ nodeID, @(itemOrdinal), @(item.kind),
					   MADQLValueOrNull(item.starQualifier.text), @(item.starQualifier.quoted ? YES : NO),
					   MADQLValueOrNull(item.alias.text), @(item.alias.quoted ? YES : NO),
					   @(item.aliasWasExplicitAS) ], &itemID, blockError)) {
					return NO;
				}
				if (item.kind == MADQLSelectItemKindExpression) {
					if (item.expression == nil) {
						if (blockError) *blockError = MADQLPersistError(@"missing_expression", @"A select item has no expression.");
						return NO;
					}
					int64_t expressionID = 0;
					if (!MADQLWriteExpressionTree(database, item.expression, nodeID, 0, itemID, &expressionID, blockError)) return NO;
					if (!MADQLRunSQL(database, @"UPDATE \"RptqMADQLSelectItem\" SET \"expressionID\" = ? WHERE \"identifier\" = ?;",
						@[ @(expressionID), @(itemID) ], NULL, blockError)) return NO;
				}
				itemOrdinal++;
			}
			// WHERE / GROUP BY / HAVING.
			if (query.whereExpression != nil) {
				int64_t expressionID = 0;
				if (!MADQLWriteExpressionTree(database, query.whereExpression, nodeID, 1, 0, &expressionID, blockError)) return NO;
			}
			NSUInteger groupOrdinal = 0;
			for (MADQLExpression *expression in query.groupByExpressions) {
				int64_t expressionID = 0;
				if (!MADQLWriteExpressionTree(database, expression, nodeID, 2, (int64_t)groupOrdinal, &expressionID, blockError)) return NO;
				groupOrdinal++;
			}
			if (query.havingExpression != nil) {
				int64_t expressionID = 0;
				if (!MADQLWriteExpressionTree(database, query.havingExpression, nodeID, 3, 0, &expressionID, blockError)) return NO;
			}
			// Relations.
			if (query.fromRelation != nil) {
				NSUInteger nextOrdinal = 0;
				NSInteger nextInputIndex = 0;
				if (!MADQLWriteRelationTree(database, query.fromRelation, nodeID, info, nil, 0,
											&nextOrdinal, &nextInputIndex, boundNode.inputs ?: @[],
											sourceRowIDByLogicalName, nodeIDBySpan, nodeIDByPointer, blockError)) {
					return NO;
				}
				if ((NSUInteger)nextInputIndex != (boundNode.inputs ?: @[]).count) {
					if (blockError) *blockError = MADQLPersistError(@"input_mismatch",
						[NSString stringWithFormat: @"Query node '%@' has unconsumed bound inputs.", nodeID]);
					return NO;
				}
			} else if (boundNode.inputs.count != 0) {
				if (blockError) *blockError = MADQLPersistError(@"input_mismatch",
					[NSString stringWithFormat: @"Query node '%@' binds inputs but has no FROM relation.", nodeID]);
				return NO;
			}
			// Order keys and report group keys.
			NSUInteger orderOrdinal = 0;
			for (MADQLOrderKey *key in query.orderByKeys) {
				int64_t keyID = 0;
				if (key.name == nil || key.name.components.count == 0) {
					if (blockError) *blockError = MADQLPersistError(@"invalid_order_key", @"An ORDER BY key has no name.");
					return NO;
				}
				if (!MADQLRunSQL(database,
					@"INSERT INTO \"RptqMADQLOrderKey\" (\"nodeID\", \"kind\", \"ordinal\", \"direction\", \"nullsPlacement\", \"nullsWasExplicit\") VALUES (?, 0, ?, ?, ?, ?);",
					@[ nodeID, @(orderOrdinal), @(key.direction), @(key.nullsPlacement), @(key.nullsWasExplicit ? YES : NO) ],
					&keyID, blockError)) return NO;
				if (!MADQLWriteNamePath(database, key.name, 2, keyID, blockError)) return NO;
				orderOrdinal++;
			}
			NSUInteger reportOrdinal = 0;
			for (MADQLOrderKey *key in query.reportGroupByKeys) {
				int64_t keyID = 0;
				if (key.name == nil || key.name.components.count == 0) {
					if (blockError) *blockError = MADQLPersistError(@"invalid_order_key", @"A REPORT GROUP BY key has no name.");
					return NO;
				}
				if (!MADQLRunSQL(database,
					@"INSERT INTO \"RptqMADQLOrderKey\" (\"nodeID\", \"kind\", \"ordinal\", \"direction\", \"nullsPlacement\", \"nullsWasExplicit\") VALUES (?, 1, ?, ?, ?, ?);",
					@[ nodeID, @(reportOrdinal), @(key.direction), @(key.nullsPlacement), @(key.nullsWasExplicit ? YES : NO) ],
					&keyID, blockError)) return NO;
				if (!MADQLWriteNamePath(database, key.name, 3, keyID, blockError)) return NO;
				reportOrdinal++;
			}
			// Outputs.
			NSUInteger outputOrdinal = 0;
			for (MADQLBoundOutput *output in boundNode.outputs) {
				NSNumber *fieldID = fieldIDsByOutput[output.identifier];
				if (fieldID == nil || fieldID.longLongValue <= 0) {
					if (blockError) *blockError = MADQLPersistError(@"missing_field_bridge",
						[NSString stringWithFormat: @"Output '%@' of node '%@' has no bridge query field.", output.key, nodeID]);
					return NO;
				}
				BOOL keyQuoted = NO;
				for (MADQLSelectItem *item in query.selectItems) {
					if (item.alias != nil && [item.alias.text isEqualToString: output.key]) {
						keyQuoted = item.alias.quoted;
						break;
					}
				}
				if (!MADQLRunSQL(database,
					@"INSERT INTO \"RptqMADQLOutput\" (\"nodeID\", \"ordinal\", \"outputIdentifier\", \"key\", \"keyQuoted\", \"valueKind\", \"decimalScale\", \"nullable\", \"fieldID\") VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);",
					@[ nodeID, @(outputOrdinal), output.identifier, output.key, @(keyQuoted),
					   @(output.kind), @(output.scale), @(output.nullable ? YES : NO), fieldID ],
					NULL, blockError)) {
					return NO;
				}
				outputOrdinal++;
			}
		}

		// Read the rows back, regenerate canonical text and digest from the
		// structure itself, store them, then validate the complete definition
		// (including those regenerated values).
		MADQLPersistedRows *readRows = nil;
		if (!MADQLReadRowsFromDatabase(database, &readRows, blockError)) return NO;
		MADQLStatement *canonicalStatement = nil;
		MADQLRebuildContext *canonicalContext = [[MADQLRebuildContext alloc] init];
		if (!MADQLBuildStatementFromRows(readRows, canonicalContext, &canonicalStatement, blockError)) return NO;
		NSString *canonicalText = MADQLCanonicalTextForStatement(canonicalStatement);
		NSString *definitionDigest = [MADQLDocumentPersistence definitionDigestForCanonicalText: canonicalText];
		if (!MADQLRunSQL(database,
			@"UPDATE \"RptqMADQLProgram\" SET \"canonicalText\" = ?, \"definitionDigest\" = ? WHERE \"identifier\" = 1;",
			@[ canonicalText, definitionDigest ], NULL, blockError)) {
			return NO;
		}
		readRows.canonicalText = canonicalText;
		readRows.definitionDigest = definitionDigest;
		MADQLDocumentStoredProgram *validated = nil;
		if (!MADQLReadValidatedProgramFromDatabase(database, readRows, &validated, blockError)) return NO;
		writeSucceeded = YES;
		return YES;
	} error: &writeError];
	if (!transactionOK || !writeSucceeded) {
		if (error) *error = writeError ?: MADQLPersistError(@"write_failed", @"The MADQL definition could not be stored.");
		return NO;
	}
	if (error != NULL) *error = nil;
	return YES;
}

@end
