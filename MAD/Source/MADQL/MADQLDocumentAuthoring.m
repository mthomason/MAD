//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLDocumentAuthoring.m
//  MAD
//
//  Building, emitting and re-applying revision-5 candidate-2 MADQL
//  documents.  The normalized tree remains the sole semantic source; the
//  identifier bridge rows give Designer, layout and exporters stable field
//  identities to bind.
//

#import "MADQLDocumentAuthoring.h"
#import "MADQLError.h"

#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADDocumentStore.h>
#import <MAD/MADStore.h>
#import <MAD/MADStoreSchema.h>
#import <MAD/MADArchiveManager.h>
#import <MAD/RptqStoreContext.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabase+Extras.h>
#import <MAD/RptqDatabaseCredentals.h>
#import <MAD/RptqDatabaseCredentals+Extras.h>
#import <MAD/RptqDatabaseSchemaTable.h>
#import <MAD/RptqDatabaseSchemaTable+Extras.h>
#import <MAD/RptqDatabaseSchemaField.h>
#import <MAD/RptqDatabaseSchemaField+Extras.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>
#import <MAD/RptqQueryTable.h>
#import <MAD/RptqQueryTable+Extras.h>
#import <MAD/RptqQueryField.h>
#import <MAD/RptqQueryField+Extras.h>
#import <MAD/RptqDocumentSection.h>
#import <MAD/RptqDocumentSection+Extras.h>
#import <MAD/RptqDocumentSectionRows.h>
#import <MAD/RptqDocumentSectionRows+Extras.h>
#import <MAD/RptqDocumentElementLabel.h>
#import <MAD/RptqDocumentElementLabelDataField.h>
#import <MAD/RptqDocumentElement+Extras.h>
#import <MAD/RptqTextStyle.h>
#import <MAD/MADDatabaseConnection+Constructor.h>
#import <MAD/MADocumentSectionType.h>
#import <MAD/MADDocumentObjectType.h>
#import <MADAPI/MADDatabaseConnection.h>
#import <MADAPI/MADDatabaseType.h>
#import <MADAPI/MADDatabaseField.h>
#import <MADFoundation/MADDataType.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>
#import <MADFoundation/MADSHA256.h>
#import <sqlite3.h>

#import <CoreGraphics/CGGeometry.h>
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <unistd.h>

#if defined(_WIN32)
#include <windows.h>
#include <io.h>
#endif

#pragma mark - Errors and type helpers

static NSError *MADQLAuthoringError(NSString *code, NSString *reason, NSString *message, NSString *phase) {
	NSMutableDictionary *info = [@{
		NSLocalizedDescriptionKey: message ?: @"The MADQL document operation failed.",
		@"code": code ?: @"E_INPUT",
		@"reason": reason ?: @"error",
	} mutableCopy];
	if (phase.length > 0) info[@"phase"] = phase;
	return [NSError errorWithDomain: MADStoreErrorDomain code: 1 userInfo: info];
}

static NSString *MADQLStableTypeNameForDataType(int16_t dataType) {
	NSString *name = NSStringFromMADDataType((MADDataType)dataType);
	static NSString * const prefix = @"MADDataType";
	return [name hasPrefix: prefix] ? [name substringFromIndex: prefix.length] : name;
}

static MADDataType MADQLDataTypeForStableTypeName(NSString *typeName) {
	NSString *lower = typeName.lowercaseString;
	if ([lower isEqualToString: @"integer"] || [lower isEqualToString: @"int24"] ||
		[lower isEqualToString: @"short"] || [lower isEqualToString: @"long"] ||
		[lower isEqualToString: @"longlong"] || [lower isEqualToString: @"year"]) return MADDataTypeInteger;
	if ([lower isEqualToString: @"number"] || [lower isEqualToString: @"float"] ||
		[lower isEqualToString: @"double"]) return MADDataTypeNumber;
	if ([lower isEqualToString: @"decimal"]) return MADDataTypeDecimal;
	if ([lower isEqualToString: @"string"] || [lower isEqualToString: @"varchar"] ||
		[lower isEqualToString: @"text"] || [lower isEqualToString: @"enum"] ||
		[lower isEqualToString: @"set"]) return MADDataTypeString;
	if ([lower isEqualToString: @"boolean"] || [lower isEqualToString: @"bit"]) return MADDataTypeBit;
	if ([lower isEqualToString: @"date"]) return MADDataTypeDate;
	if ([lower isEqualToString: @"datetime"]) return MADDataTypeDateTime;
	if ([lower isEqualToString: @"time"]) return MADDataTypeTime;
	if ([lower isEqualToString: @"timestamp"] || [lower isEqualToString: @"timestamptz"]) return MADDataTypeTimeStamp;
	if ([lower isEqualToString: @"binary"] || [lower isEqualToString: @"blob"]) return MADDataTypeBlob;
	if ([lower isEqualToString: @"geometry"]) return MADDataTypeGeometry;
	if ([lower isEqualToString: @"image"]) return MADDataTypeImage;
	return MADDataTypeUnknown;
}

static MADDataType MADQLDataTypeForValueKind(MADQueryValueKind kind) {
	switch (kind) {
		case MADQueryValueKindInteger: return MADDataTypeInteger;
		case MADQueryValueKindNumber: return MADDataTypeNumber;
		case MADQueryValueKindText: return MADDataTypeString;
		case MADQueryValueKindBoolean: return MADDataTypeBit;
		case MADQueryValueKindDate: return MADDataTypeDate;
		case MADQueryValueKindTime: return MADDataTypeTime;
		case MADQueryValueKindTimestamp: return MADDataTypeTimeStamp;
		case MADQueryValueKindBinary: return MADDataTypeBlob;
		default: return MADDataTypeUnknown;
	}
}

static MADQueryValueKind MADQLValueKindForDataType(int16_t dataType) {
	return MADQueryValueKindForTypeName(MADQLStableTypeNameForDataType(dataType));
}

static MADDatabaseType MADQLDatabaseTypeForToken(NSString *token) {
	if ([token isEqualToString: @"sqlite3"]) return MADDatabaseTypeSqlite3;
	if ([token isEqualToString: @"mysql"]) return MADDatabaseTypeMySQL;
	if ([token isEqualToString: @"postgres"]) return MADDatabaseTypePostgres;
	if ([token isEqualToString: @"sqlserver"]) return MADDatabaseTypeTDS;
	return MADDatabaseTypeNone;
}

#pragma mark - Catalog over stored schema

@interface MADQLDocumentCatalog ()
@property (strong, nonatomic) NSDictionary<NSString *, NSArray<MADQLTableInfo *> *> *tablesBySource;
@end

@implementation MADQLDocumentCatalog

- (instancetype)initWithModel:(RptqDocument *)model
		sourceDatabaseIdentifiers:(NSDictionary<NSString *, NSNumber *> *)databaseIdentifierByLogicalName {
	if (self = [super init]) {
		NSMutableDictionary<NSString *, NSArray<MADQLTableInfo *> *> *tablesBySource = [NSMutableDictionary dictionary];
		NSMutableDictionary<NSNumber *, RptqDatabase *> *databasesByID = [NSMutableDictionary dictionary];
		for (RptqDatabase *database in model.hasDatabaseSchemas) {
			databasesByID[@(database.identifier)] = database;
		}
		for (NSString *logicalName in databaseIdentifierByLogicalName) {
			RptqDatabase *database = databasesByID[databaseIdentifierByLogicalName[logicalName]];
			if (database == nil) continue;
			NSMutableArray<MADQLTableInfo *> *tables = [NSMutableArray array];
			for (RptqDatabaseSchemaTable *table in database.hasTables) {
				NSMutableArray<MADQLFieldInfo *> *fields = [NSMutableArray array];
				for (RptqDatabaseSchemaField *field in table.hasFields) {
					NSString *typeName = MADQLStableTypeNameForDataType(field.dataType);
					MADQueryValueKind kind = MADQLValueKindForDataType(field.dataType);
					if (kind == MADQueryValueKindNumber && field.decimals > 0) {
						typeName = [NSString stringWithFormat: @"%@(38,%d)", typeName, (int)field.decimals];
					}
					[fields addObject: [[MADQLFieldInfo alloc] initWithName: field.name ?: @""
																   typeName: typeName
																	   kind: kind]];
				}
				[tables addObject: [[MADQLTableInfo alloc] initWithName: table.name ?: @""
																 fields: fields]];
			}
			tablesBySource[logicalName] = tables;
		}
		_tablesBySource = tablesBySource;
	}
	return self;
}

- (nullable NSArray<MADQLTableInfo *> *)tablesForSourceNamed:(NSString *)name error:(NSError **)error {
	NSArray<MADQLTableInfo *> *tables = self.tablesBySource[name];
	if (tables == nil) {
		if (error) *error = MADQLAuthoringError(@"E_SOURCE", @"catalog_unavailable",
			[NSString stringWithFormat: @"The source '%@' has no stored schema.", name], @"validate");
		return nil;
	}
	return tables;
}

@end

#pragma mark - Query traversal helpers

@interface MADQLAuthoringNode : NSObject
@property (strong, nonatomic) MADQLSelectQuery *query;
@property (copy, nonatomic) NSString *nodeID;
@property (copy, nonatomic, nullable) NSString *parentNodeID;
@property (nonatomic) BOOL isWithDefinition;
@property (strong, nonatomic, nullable) MADQLIdentifier *withName;
@property (nonatomic) NSInteger ordinal;
@end
@implementation MADQLAuthoringNode
@end

static void MADQLAuthoringCollectQueries(MADQLSelectQuery *query, NSMutableArray<MADQLSelectQuery *> *out) {
	if (query == nil) return;
	[out addObject: query];
	for (MADQLWithDefinition *definition in query.withDefinitions) {
		MADQLAuthoringCollectQueries(definition.query, out);
	}
	MADQLRelation *root = query.fromRelation;
	if (root != nil) {
		NSMutableArray<MADQLRelation *> *stack = [NSMutableArray arrayWithObject: root];
		while (stack.count > 0) {
			MADQLRelation *relation = stack.lastObject;
			[stack removeLastObject];
			if (relation.kind == MADQLRelationKindJoin) {
				if (relation.right != nil) [stack addObject: relation.right];
				if (relation.left != nil) [stack addObject: relation.left];
			} else if (relation.kind == MADQLRelationKindDerived) {
				MADQLAuthoringCollectQueries(relation.query, out);
			}
		}
	}
}

static NSInteger MADQLAuthoringOrdinal(NSString *nodeID, NSUInteger fallback) {
	if ([nodeID hasPrefix: @"q"]) {
		NSScanner *scanner = [NSScanner scannerWithString: [nodeID substringFromIndex: 1]];
		NSInteger value = 0;
		if ([scanner scanInteger: &value] && scanner.isAtEnd && value >= 0) return value;
	}
	return (NSInteger)fallback;
}

static NSString *MADQLAuthoringSpanKey(MADQLSpan * _Nullable span) {
	if (span == nil || span.startByte == NSNotFound) return nil;
	return [NSString stringWithFormat: @"%lu:%lu", (unsigned long)span.startByte, (unsigned long)span.endByte];
}

/// Maps the program's queries to the bound statement's node IDs and returns the
/// node list in structural order.
static NSArray<MADQLAuthoringNode *> * _Nullable MADQLAuthoringNodesForProgram(MADQLStatement *program,
																			   MADQLBoundStatement *bound,
																			   NSError **error) {
	NSMutableDictionary<NSValue *, NSString *> *boundByPointer = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, NSString *> *boundBySpan = [NSMutableDictionary dictionary];
	NSMutableArray<MADQLSelectQuery *> *boundQueries = [NSMutableArray array];
	MADQLAuthoringCollectQueries(bound.statement.rootQuery, boundQueries);
	for (MADQLSelectQuery *query in boundQueries) {
		if (query.nodeID.length == 0) continue;
		boundByPointer[[NSValue valueWithPointer: (__bridge const void *)query]] = query.nodeID;
		NSString *spanKey = MADQLAuthoringSpanKey(query.span);
		if (spanKey != nil) boundBySpan[spanKey] = query.nodeID;
	}
	NSMutableArray<MADQLSelectQuery *> *structure = [NSMutableArray array];
	MADQLAuthoringCollectQueries(program.rootQuery, structure);
	NSMutableDictionary<NSValue *, NSString *> *nodeIDByPointer = [NSMutableDictionary dictionary];
	for (NSUInteger index = 0; index < structure.count; index++) {
		MADQLSelectQuery *query = structure[index];
		NSValue *key = [NSValue valueWithPointer: (__bridge const void *)query];
		NSString *nodeID = boundByPointer[key];
		if (nodeID == nil) nodeID = boundBySpan[MADQLAuthoringSpanKey(query.span) ?: @""];
		if (nodeID == nil) nodeID = [NSString stringWithFormat: @"q%lu", (unsigned long)index];
		nodeIDByPointer[key] = nodeID;
	}
	NSMutableArray<MADQLAuthoringNode *> *nodes = [NSMutableArray array];
	NSMutableSet<NSString *> *seen = [NSMutableSet set];
	__block NSError *nodeError = nil;
	__block void (^walk)(MADQLSelectQuery *, NSString *, BOOL, MADQLIdentifier *);
	walk = ^(MADQLSelectQuery *query, NSString *parentNodeID, BOOL isWith, MADQLIdentifier *withName) {
		if (nodeError != nil || query == nil) return;
		NSValue *key = [NSValue valueWithPointer: (__bridge const void *)query];
		NSString *nodeID = nodeIDByPointer[key];
		if (nodeID.length == 0 || [seen containsObject: nodeID]) {
			nodeError = MADQLAuthoringError(@"E_INVALID", @"duplicate_node", @"A query node has no unique identity.", @"build");
			return;
		}
		[seen addObject: nodeID];
		MADQLAuthoringNode *node = [[MADQLAuthoringNode alloc] init];
		node.query = query;
		node.nodeID = nodeID;
		node.parentNodeID = parentNodeID;
		node.isWithDefinition = isWith;
		node.withName = withName;
		node.ordinal = MADQLAuthoringOrdinal(nodeID, nodes.count);
		[nodes addObject: node];
		for (MADQLWithDefinition *definition in query.withDefinitions) {
			walk(definition.query, nodeID, YES, definition.name);
		}
		NSMutableArray<MADQLRelation *> *leaves = [NSMutableArray array];
		NSMutableArray<MADQLRelation *> *stack = [NSMutableArray array];
		if (query.fromRelation != nil) [stack addObject: query.fromRelation];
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
		for (MADQLRelation *relation in leaves) {
			if (relation.kind == MADQLRelationKindDerived) walk(relation.query, nodeID, NO, nil);
		}
	};
	walk(program.rootQuery, nil, NO, nil);
	if (nodeError != nil) {
		if (error) *error = nodeError;
		return nil;
	}
	return nodes;
}

#pragma mark - Atomic publication

static BOOL MADQLAuthoringPublishData(NSData *data, NSURL *url, NSError **error) {
	if (data == nil || url.path.length == 0) {
		if (error) *error = MADQLAuthoringError(@"E_OUTPUT", @"missing_output", @"The output path is missing.", @"output");
		return NO;
	}
	NSString *parent = url.URLByDeletingLastPathComponent.path;
	BOOL directory = NO;
	if (![[NSFileManager defaultManager] fileExistsAtPath: parent isDirectory: &directory] || !directory) {
		if (error) *error = MADQLAuthoringError(@"E_OUTPUT", @"missing_parent",
			[NSString stringWithFormat: @"The parent directory '%@' does not exist.", parent], @"output");
		return NO;
	}
	if ([[NSFileManager defaultManager] fileExistsAtPath: url.path]) {
		if (error) *error = MADQLAuthoringError(@"E_CONFLICT", @"output_exists",
			[NSString stringWithFormat: @"The destination '%@' already exists.", url.path], @"output");
		return NO;
	}
	NSString *temporary = [url.path stringByAppendingFormat: @".tmp-%@", [NSUUID UUID].UUIDString];
#if defined(_WIN32)
	NSString *temporaryPath = temporary;
	if (![data writeToFile: temporaryPath options: 0 error: NULL]) {
		if (error) *error = MADQLAuthoringError(@"E_OUTPUT", @"write_failed", @"The output could not be written.", @"output");
		return NO;
	}
	const char *tempUTF8 = temporaryPath.UTF8String;
	const char *destUTF8 = url.path.UTF8String;
	int tempChars = MultiByteToWideChar(CP_UTF8, 0, tempUTF8, -1, NULL, 0);
	int destChars = MultiByteToWideChar(CP_UTF8, 0, destUTF8, -1, NULL, 0);
	wchar_t *wideTemp = tempChars > 0 ? malloc(sizeof(wchar_t) * (size_t)tempChars) : NULL;
	wchar_t *wideDest = destChars > 0 ? malloc(sizeof(wchar_t) * (size_t)destChars) : NULL;
	BOOL published = NO;
	DWORD failure = 0;
	if (wideTemp != NULL && wideDest != NULL &&
		MultiByteToWideChar(CP_UTF8, 0, tempUTF8, -1, wideTemp, tempChars) > 0 &&
		MultiByteToWideChar(CP_UTF8, 0, destUTF8, -1, wideDest, destChars) > 0) {
		published = MoveFileExW(wideTemp, wideDest, MOVEFILE_WRITE_THROUGH) != 0;
		if (!published) failure = GetLastError();
	}
	free(wideTemp); free(wideDest);
	if (!published) {
		[[NSFileManager defaultManager] removeItemAtPath: temporaryPath error: NULL];
		if (error) *error = MADQLAuthoringError(@"E_OUTPUT", @"publish_failed",
			[NSString stringWithFormat: @"The output could not be published (error %lu).", (unsigned long)failure], @"output");
	}
	return published;
#else
	int descriptor = open(temporary.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL, 0666);
	if (descriptor < 0) {
		if (error) *error = MADQLAuthoringError(@"E_OUTPUT", @"write_failed",
			[NSString stringWithFormat: @"The temporary file beside '%@' could not be created.", url.path], @"output");
		return NO;
	}
	const uint8_t *bytes = data.bytes;
	NSUInteger remaining = data.length;
	BOOL written = YES;
	while (remaining > 0) {
		ssize_t count = write(descriptor, bytes, remaining);
		if (count <= 0) {
			if (errno == EINTR) continue;
			written = NO;
			break;
		}
		bytes += count;
		remaining -= (NSUInteger)count;
	}
	if (written) written = fsync(descriptor) == 0;
	close(descriptor);
	if (!written) {
		unlink(temporary.fileSystemRepresentation);
		if (error) *error = MADQLAuthoringError(@"E_OUTPUT", @"write_failed", @"The output could not be written.", @"output");
		return NO;
	}
	BOOL published = NO;
	if (link(temporary.fileSystemRepresentation, url.path.fileSystemRepresentation) == 0) {
		published = YES;
		unlink(temporary.fileSystemRepresentation);
	} else if (errno == EEXIST) {
		unlink(temporary.fileSystemRepresentation);
		if (error) *error = MADQLAuthoringError(@"E_CONFLICT", @"output_exists",
			[NSString stringWithFormat: @"The destination '%@' already exists.", url.path], @"output");
		return NO;
	}
	if (!published) {
		unlink(temporary.fileSystemRepresentation);
		if (error) *error = MADQLAuthoringError(@"E_OUTPUT", @"publish_failed",
			[NSString stringWithFormat: @"The output could not be published at '%@'.", url.path], @"output");
		return NO;
	}
	return YES;
#endif
}

#pragma mark - Source rows

static BOOL MADQLAuthoringAddSource(NSString *logicalName,
									MADQLSourceDescriptor *descriptor,
									MADQLSourceSchema *schema,
									RptqDocument *model,
									RptqStoreContext *context,
									int64_t index,
									RptqDatabase **outDatabase,
									NSError **error) {
	MADDatabaseType databaseType = MADQLDatabaseTypeForToken(descriptor.driverToken);
	RptqDatabase *database = [RptqDatabase newDatabaseFactoryForManagedObjectContext: context
																		  driverType: descriptor.driverToken
																		connectionId: index];
	database.databaseDriverTypeEnum = (int16_t)databaseType;
	RptqDatabaseCredentals *credentials = [RptqDatabaseCredentals newDatabaseCredental: context];
	credentials.driverID = databaseType == MADDatabaseTypeNone
		? descriptor.driverToken
		: [MADDatabaseConnection Identifier: databaseType];
	credentials.port = descriptor.port;
	credentials.server = descriptor.instance ?: descriptor.host;
	credentials.host = descriptor.isSQLite ? descriptor.filePath : descriptor.host;
	credentials.dbname = descriptor.isSQLite ? descriptor.filePath.lastPathComponent : descriptor.database;
	if (descriptor.isSQLite) {
		credentials.key = [NSString stringWithFormat: @"sqlite3://%@", descriptor.filePath ?: @""];
	} else {
		credentials.key = [NSString stringWithFormat: @"%@://%@:%ld/%@",
			descriptor.driverToken, descriptor.host ?: @"", (long)descriptor.port, descriptor.database ?: @""];
	}
	database.ownedByUser = credentials;
	[model addHasDatabaseSchemasObject: database];

	for (MADQLSourceSchemaTable *sourceTable in schema.tables) {
		NSString *displayName = sourceTable.displayName;
		if (displayName.length == 0) {
			if (error) *error = MADQLAuthoringError(@"E_BINDING", @"invalid_schema",
				[NSString stringWithFormat: @"The captured schema of '%@' has a table without a name.", logicalName], @"build");
			return NO;
		}
		RptqDatabaseSchemaTable *schemaTable =
			[RptqDatabaseSchemaTable newDatabaseSchemaTableFactoryForManagedObjectContext: context
																					 name: displayName
																			 andQueryable: YES];
		[database addHasTablesObject: schemaTable];
		NSMutableArray<RptqDatabaseSchemaField *> *fields = [NSMutableArray arrayWithCapacity: sourceTable.fields.count];
		for (MADQLSourceSchemaField *sourceField in sourceTable.fields) {
			MADDatabaseField *field = [[MADDatabaseField alloc] initWithName: sourceField.name];
			field.fieldType = MADQLDataTypeForStableTypeName(sourceField.typeName);
			field.fieldTypeNative = sourceField.nativeType;
			field.width = sourceField.width;
			field.decimals = sourceField.scale;
			field.primaryKey = sourceField.primaryKey;
			RptqDatabaseSchemaField *schemaField =
				[RptqDatabaseSchemaField newDatabaseSchemaFieldFactoryForManagedObjectContext: context andField: field];
			[fields addObject: schemaField];
		}
		schemaTable.hasFields = [NSOrderedSet orderedSetWithArray: fields];
	}
	if (outDatabase != NULL) *outDatabase = database;
	return YES;
}

#pragma mark - Generated table layout

static BOOL MADQLAuthoringGenerateTableLayout(MADHeadlessDocument *document,
											   RptqDocument *model,
											   RptqQuery *query,
											   NSString *reportTitle,
											   NSArray<RptqQueryField *> *fields,
											   NSError **error) {
	RptqStoreContext *context = document.storeContext;
	NSArray<RptqDocumentSection *> *sections = [query orderedLayoutSectionsForDocument: model];
	RptqDocumentSection *header = nil, *detail = nil, *title = nil;
	for (RptqDocumentSection *section in sections) {
		if (section.type == MADDocumentSectionTypePageHeader) header = section;
		else if (section.type == MADDocumentSectionTypeBody) detail = section;
		else if (section.type == MADDocumentSectionTypeReportHeader) title = section;
	}
	if (detail == nil) {
		if (error) *error = MADQLAuthoringError(@"E_LAYOUT", @"missing_section", @"The query has no detail section.", @"layout");
		return NO;
	}
	if (detail.hasRows.count > 0 && detail.hasRows.firstObject.hasObjects.count > 0) return YES;

	if (title != nil) {
		RptqDocumentElementLabel *label = (RptqDocumentElementLabel *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementLabel class]) identifier: 0];
		label.type = (int16_t)MADPrintPageElementTypeLabelStatic;
		label.text = reportTitle.length > 0 ? reportTitle : @"Report";
		label.fontsize = 14.0;
		label.textStyle.bold = YES;
		[label setSizeWidth: 360.0 height: 22.0];
		[title addDocumentObject: label withDropPoint: CGPointMake(8.0, 4.0) managedObjectContext: context];
		[label setOriginPoint: CGPointMake(8.0, 4.0)];
		label.inSectionRow = title.hasRows.firstObject;
	}
	if (header == nil || detail == nil) return YES;
	if (header.hasRows.count == 0) {
		RptqDocumentSectionRows *row = [RptqDocumentSectionRows newDocumentSectionRowsForManagedObjectContext: context];
		row.rowNumber = 0;
		row.layoutHeight = MAX(24.0, header.layoutHeight);
		row.inSection = header;
		[header addHasRowsFixed: row];
	}
	if (detail.hasRows.count == 0) {
		RptqDocumentSectionRows *row = [RptqDocumentSectionRows newDocumentSectionRowsForManagedObjectContext: context];
		row.rowNumber = 0;
		row.layoutHeight = MAX(24.0, detail.layoutHeight);
		row.inSection = detail;
		[detail addHasRowsFixed: row];
	}

	double totalWidth = 468.0;
	NSUInteger count = MAX((NSUInteger)1, fields.count);
	double gap = 4.0;
	double width = floor((totalWidth - gap * (count - 1)) / count);
	width = MAX(56.0, MIN(160.0, width));
	double x = 8.0;
	double headerHeight = 22.0;
	for (NSUInteger index = 0; index < fields.count; index++) {
		RptqQueryField *field = fields[index];
		NSString *key = field.outputKey.length > 0 ? field.outputKey
			: (field.databaseSchemaField.name ?: @"field");
		RptqDocumentElementLabel *heading = (RptqDocumentElementLabel *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementLabel class]) identifier: 0];
		heading.type = (int16_t)MADPrintPageElementTypeLabelStatic;
		heading.text = key;
		heading.fontsize = 10.0;
		heading.textStyle.bold = YES;
		[heading setSizeWidth: (float)width height: (float)headerHeight];
		[header addDocumentObject: heading withDropPoint: CGPointMake(x, 2.0) managedObjectContext: context];
		[heading setOriginPoint: CGPointMake(x, 2.0)];
		heading.inSectionRow = header.hasRows.firstObject;

		RptqDocumentElementLabelDataField *dataField = (RptqDocumentElementLabelDataField *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementLabelDataField class]) identifier: 0];
		dataField.type = (int16_t)MADPrintPageElementTypeLabelDynamic;
		dataField.referencesQueryField = field;
		dataField.fieldID = key;
		dataField.tableID = field.inQueryTable.alias ?: @"";
		dataField.text = [NSString stringWithFormat: @"[%@]", key];
		dataField.fontsize = 10.0;
		[dataField setSizeWidth: (float)width height: 20.0];
		[detail addDocumentObject: dataField withDropPoint: CGPointMake(x, 2.0) managedObjectContext: context];
		[dataField setOriginPoint: CGPointMake(x, 2.0)];
		dataField.inSectionRow = detail.hasRows.firstObject;
		x += width + gap;
	}
	if (x > 8.0) {
		[header setInterfaceHeight: 26.0];
		[detail setInterfaceHeight: 26.0];
	}
	return YES;
}

#pragma mark - Authoring implementation


#pragma mark - Compatible re-application

static NSString *MADQLApplyFold(NSString *text) {
	NSMutableString *folded = [NSMutableString stringWithCapacity: text.length];
	for (NSUInteger index = 0; index < text.length; index++) {
		unichar character = [text characterAtIndex: index];
		if (character >= 'a' && character <= 'z') character = (unichar)(character - ('a' - 'A'));
		[folded appendString: [NSString stringWithCharacters: &character length: 1]];
	}
	return folded;
}

@interface MADQLApplyOutputIdentity : NSObject
@property (copy, nonatomic) NSString *identifier;
@property (copy, nonatomic) NSString *key;
@property (copy, nonatomic) NSString *baseSignature;
@property (copy, nonatomic) NSString *nodeKey;
@property (nonatomic) MADQueryValueKind kind;
@property (nonatomic) int16_t scale;
@property (nonatomic) BOOL nullable;
@property (nonatomic) int64_t fieldID;
@property (nonatomic, strong) MADQLBoundOutput *output;
@end
@implementation MADQLApplyOutputIdentity
@end

@interface MADQLApplyNodeIdentity : NSObject
@property (copy, nonatomic) NSString *key;
@property (copy, nonatomic) NSString *nodeID;
@property (strong, nonatomic) MADQLBoundNode *boundNode;
@property (copy, nonatomic) NSArray<MADQLApplyOutputIdentity *> *outputs;
@end
@implementation MADQLApplyNodeIdentity
@end

static NSString *MADQLApplySignatureForExpression(MADQLExpression *expression,
												   NSDictionary<NSString *, NSNumber *> *inputIndexByAlias);

static NSString *MADQLApplySignatureForArguments(NSArray<MADQLExpression *> *arguments,
												  NSDictionary<NSString *, NSNumber *> *inputIndexByAlias,
												  NSString *separator) {
	NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithCapacity: arguments.count];
	for (MADQLExpression *argument in arguments) {
		NSString *text = MADQLApplySignatureForExpression(argument, inputIndexByAlias);
		[parts addObject: text ?: @"?"];
	}
	return [parts componentsJoinedByString: separator ?: @","];
}

static NSString *MADQLApplySignatureForExpression(MADQLExpression *expression,
												   NSDictionary<NSString *, NSNumber *> *inputIndexByAlias) {
	if (expression == nil) return @"_";
	switch (expression.kind) {
		case MADQLExpressionKindReference: {
			if (expression.boundInputAlias.length > 0 && expression.boundFieldName.length > 0) {
				NSNumber *index = inputIndexByAlias[MADQLApplyFold(expression.boundInputAlias)];
				NSString *field = MADQLApplyFold(expression.boundFieldName);
				if (index != nil) return [NSString stringWithFormat: @"r%ld.%@", (long)index.integerValue, field];
				return [NSString stringWithFormat: @"R%@.%@", MADQLApplyFold(expression.boundInputAlias), field];
			}
			if (expression.name.components.count > 0) {
				NSMutableArray<NSString *> *parts = [NSMutableArray array];
				for (MADQLIdentifier *component in expression.name.components) {
					[parts addObject: MADQLApplyFold(component.text ?: @"")];
				}
				return [@"n:" stringByAppendingString: [parts componentsJoinedByString: @"."]];
			}
			return @"n:?";
		}
		case MADQLExpressionKindParameter:
			return [@"p:" stringByAppendingString: MADQLApplyFold(expression.parameterName ?: @"")];
		case MADQLExpressionKindLiteral: {
			switch (expression.literalKind) {
				case MADQLLiteralKindNull: return @"l0:";
				case MADQLLiteralKindInteger: return [@"l1:" stringByAppendingString: expression.literalText ?: @""];
				case MADQLLiteralKindDecimal: return [@"l2:" stringByAppendingString: expression.literalText ?: @""];
				case MADQLLiteralKindString: return [@"l3:" stringByAppendingString: expression.literalText ?: @""];
				case MADQLLiteralKindBoolean: return expression.literalBoolean ? @"l4:1" : @"l4:0";
				case MADQLLiteralKindDate: return [@"l5:" stringByAppendingString: expression.literalText ?: @""];
				case MADQLLiteralKindTime: return [@"l6:" stringByAppendingString: expression.literalText ?: @""];
				case MADQLLiteralKindTimestamp: return [@"l7:" stringByAppendingString: expression.literalText ?: @""];
				case MADQLLiteralKindTimestamptz: return [@"l8:" stringByAppendingString: expression.literalText ?: @""];
			}
			return @"l?:";
		}
		case MADQLExpressionKindUnary:
			return [NSString stringWithFormat: @"u%ld(%@)", (long)expression.operation,
				MADQLApplySignatureForExpression(expression.operand, inputIndexByAlias)];
		case MADQLExpressionKindBinary:
			return [NSString stringWithFormat: @"b%ld(%@,%@)", (long)expression.operation,
				MADQLApplySignatureForExpression(expression.left, inputIndexByAlias),
				MADQLApplySignatureForExpression(expression.right, inputIndexByAlias)];
		case MADQLExpressionKindComparison:
			return [NSString stringWithFormat: @"c%ld(%@,%@)", (long)expression.operation,
				MADQLApplySignatureForExpression(expression.left, inputIndexByAlias),
				MADQLApplySignatureForExpression(expression.right, inputIndexByAlias)];
		case MADQLExpressionKindLogical:
			return [NSString stringWithFormat: @"g%ld(%@,%@)", (long)expression.operation,
				MADQLApplySignatureForExpression(expression.left, inputIndexByAlias),
				MADQLApplySignatureForExpression(expression.right, inputIndexByAlias)];
		case MADQLExpressionKindNot:
			return [NSString stringWithFormat: @"!(%@)", MADQLApplySignatureForExpression(expression.operand, inputIndexByAlias)];
		case MADQLExpressionKindIsNull:
			return [NSString stringWithFormat: @"q%ld(%@)", (long)expression.operation,
				MADQLApplySignatureForExpression(expression.operand, inputIndexByAlias)];
		case MADQLExpressionKindInList:
			return [NSString stringWithFormat: @"in%ld(%@;%@)", (long)expression.operation,
				MADQLApplySignatureForExpression(expression.operand, inputIndexByAlias),
				MADQLApplySignatureForArguments(expression.arguments, inputIndexByAlias, @";")];
		case MADQLExpressionKindBetween:
			return [NSString stringWithFormat: @"bt%ld(%@,%@,%@)", (long)expression.operation,
				MADQLApplySignatureForExpression(expression.operand, inputIndexByAlias),
				MADQLApplySignatureForExpression(expression.left, inputIndexByAlias),
				MADQLApplySignatureForExpression(expression.right, inputIndexByAlias)];
		case MADQLExpressionKindLike:
			return [NSString stringWithFormat: @"lk%ld(%@,%@)", (long)expression.operation,
				MADQLApplySignatureForExpression(expression.left, inputIndexByAlias),
				MADQLApplySignatureForExpression(expression.right, inputIndexByAlias)];
		case MADQLExpressionKindAggregate:
			return [NSString stringWithFormat: @"ag%ld/%d/%d(%@)", (long)expression.aggregateKind,
				expression.aggregateDistinct ? 1 : 0, expression.aggregateStar ? 1 : 0,
				MADQLApplySignatureForExpression(expression.operand, inputIndexByAlias)];
		case MADQLExpressionKindCoalesce:
			return [NSString stringWithFormat: @"co(%@)",
				MADQLApplySignatureForArguments(expression.arguments, inputIndexByAlias, @",")];
		case MADQLExpressionKindCase:
			return [NSString stringWithFormat: @"ca(%@;el:%@)",
				MADQLApplySignatureForArguments(expression.arguments, inputIndexByAlias, @";"),
				MADQLApplySignatureForExpression(expression.elseExpression, inputIndexByAlias)];
	}
	return @"?";
}

static void MADQLApplyCollectStructuralKeys(MADQLSelectQuery *query, NSString *key,
											NSMutableDictionary<NSValue *, NSString *> *keyByPointer,
											NSError **error) {
	if (query == nil) return;
	NSValue *pointerKey = [NSValue valueWithPointer: (__bridge const void *)query];
	if (keyByPointer[pointerKey] != nil) return;
	keyByPointer[pointerKey] = key;
	for (NSUInteger index = 0; index < query.withDefinitions.count; index++) {
		MADQLWithDefinition *definition = query.withDefinitions[index];
		MADQLApplyCollectStructuralKeys(definition.query,
			[key stringByAppendingFormat: @"/w%lu", (unsigned long)index], keyByPointer, error);
	}
	NSUInteger leafIndex = 0;
	MADQLRelation *root = query.fromRelation;
	if (root != nil) {
		// Walk relation leaves left-to-right, recursing into derived queries.
		NSMutableArray<MADQLRelation *> *stack = [NSMutableArray arrayWithObject: root];
		NSMutableArray<MADQLRelation *> *leaves = [NSMutableArray array];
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
		for (MADQLRelation *relation in leaves) {
			if (relation.kind == MADQLRelationKindDerived) {
				// The key encodes the relation's position among ALL leaves, so
				// swapping a derived relation with a table input changes the key
				// instead of preserving it silently.
				NSString *childKey = [key stringByAppendingFormat: @"/l%lu", (unsigned long)leafIndex];
				MADQLApplyCollectStructuralKeys(relation.query, childKey, keyByPointer, error);
			}
			leafIndex++;
		}
	}
}

static NSDictionary<NSString *, NSNumber *> *MADQLApplyInputAliases(MADQLBoundNode *node) {
	NSMutableDictionary<NSString *, NSNumber *> *map = [NSMutableDictionary dictionary];
	for (NSUInteger index = 0; index < node.inputs.count; index++) {
		MADQLBoundInput *input = node.inputs[index];
		map[MADQLApplyFold(input.alias ?: @"")] = @(index);
	}
	return map;
}

static NSArray<NSString *> *MADQLApplyPhysicalTableRefs(MADQLBoundNode *node) {
	NSMutableArray<NSString *> *refs = [NSMutableArray array];
	for (MADQLBoundInput *input in node.inputs) {
		if (input.withName.length > 0) continue;
		if (input.relation == nil || input.relation.kind != MADQLRelationKindTable) continue;
		NSMutableArray<NSString *> *parts = [NSMutableArray array];
		if (input.sourceName.length > 0) [parts addObject: input.sourceName];
		for (NSString *component in input.physicalPathComponents) [parts addObject: component];
		[refs addObject: MADQLApplyFold([parts componentsJoinedByString: @"."])];
	}
	return refs;
}

static NSArray<MADQLApplyNodeIdentity *> * _Nullable MADQLApplyNodesForBoundStatement(MADQLBoundStatement *bound,
																					   NSError **error) {
	NSMutableDictionary<NSValue *, NSString *> *keys = [NSMutableDictionary dictionary];
	NSError *keyError = nil;
	MADQLApplyCollectStructuralKeys(bound.statement.rootQuery, @"root", keys, &keyError);
	if (keyError != nil) {
		if (error) *error = keyError;
		return nil;
	}
	NSMutableArray<MADQLApplyNodeIdentity *> *nodes = [NSMutableArray array];
	for (MADQLBoundNode *boundNode in bound.nodesByID.allValues) {
		if (boundNode.isSynthetic || boundNode.query == nil) continue;
		NSString *key = keys[[NSValue valueWithPointer: (__bridge const void *)boundNode.query]];
		if (key.length == 0) {
			if (error) *error = MADQLAuthoringError(@"E_INVALID", @"node_key_missing",
				@"A bound query node has no structural identity.", @"apply");
			return nil;
		}
		MADQLApplyNodeIdentity *identity = [[MADQLApplyNodeIdentity alloc] init];
		identity.key = key;
		identity.nodeID = boundNode.nodeID;
		identity.boundNode = boundNode;
		NSDictionary<NSString *, NSNumber *> *aliases = MADQLApplyInputAliases(boundNode);
		NSMutableArray<MADQLApplyOutputIdentity *> *outputs = [NSMutableArray array];
		for (MADQLBoundOutput *output in boundNode.outputs) {
			MADQLApplyOutputIdentity *out = [[MADQLApplyOutputIdentity alloc] init];
			out.identifier = output.identifier;
			out.key = output.key;
			out.nodeKey = key;
			out.kind = output.kind;
			out.scale = output.scale;
			out.nullable = output.nullable;
			out.output = output;
			out.baseSignature = [NSString stringWithFormat: @"%@|%@", key,
				MADQLApplySignatureForExpression(output.expression, aliases)];
			[outputs addObject: out];
		}
		identity.outputs = outputs;
		[nodes addObject: identity];
	}
	return nodes;
}

static BOOL MADQLApplyCollectLayoutReferences(MADStore *store,
											  NSMutableDictionary<NSNumber *, NSMutableArray<NSString *> *> *references,
											  NSMutableArray<NSDictionary *> *formulas,
											  NSError **error) {
	__block NSError *readError = nil;
	BOOL ok = [store performMADQLRead:^BOOL(void *databaseVoid, NSError *__autoreleasing *blockError) {
		sqlite3 *database = (sqlite3 *)databaseVoid;
		struct { const char *sql; const char *label; const char *columns[4]; } scans[] = {
			{ "SELECT \"identifier\", \"referencesQueryField_identifier\", \"aggregateField_identifier\", \"referencesField1_identifier\", \"referencesField2_identifier\" FROM \"RptqDocumentElement\";",
			  "element", { "referencesQueryField_identifier", "aggregateField_identifier", "referencesField1_identifier", "referencesField2_identifier" } },
			{ "SELECT \"identifier\", \"hasField_identifier\", NULL, NULL, NULL FROM \"RptqQueryGroup\";",
			  "group", { "hasField_identifier", NULL, NULL, NULL } },
			{ "SELECT \"identifier\", \"hasField_identifier\", NULL, NULL, NULL FROM \"RptqQuerySort\";",
			  "sort", { "hasField_identifier", NULL, NULL, NULL } },
			{ "SELECT \"identifier\", \"hasLeftField_identifier\", \"hasRightField_identifier\", NULL, NULL FROM \"RptqQueryLinks\";",
			  "link", { "hasLeftField_identifier", "hasRightField_identifier", NULL, NULL } },
			{ "SELECT \"identifier\", \"hasLeftField_identifier\", \"hasRightField_identifier\", NULL, NULL FROM \"RptqQueryPredicate\";",
			  "predicate", { "hasLeftField_identifier", "hasRightField_identifier", NULL, NULL } },
		};
		for (size_t scanIndex = 0; scanIndex < sizeof(scans) / sizeof(scans[0]); scanIndex++) {
			sqlite3_stmt *statement = NULL;
			if (sqlite3_prepare_v2(database, scans[scanIndex].sql, -1, &statement, NULL) != SQLITE_OK) {
				if (blockError) *blockError = MADQLAuthoringError(@"E_OUTPUT", @"layout_reference_read_failed",
					@"The document's layout references could not be read.", @"apply");
				return NO;
			}
			while (sqlite3_step(statement) == SQLITE_ROW) {
				int64_t ownerID = sqlite3_column_int64(statement, 0);
				for (int column = 1; column <= 4; column++) {
					if (sqlite3_column_type(statement, column) == SQLITE_NULL) continue;
					int64_t fieldID = sqlite3_column_int64(statement, column);
					if (fieldID <= 0) continue;
					NSNumber *key = @(fieldID);
					NSMutableArray<NSString *> *list = references[key];
					if (list == nil) { list = [NSMutableArray array]; references[key] = list; }
					NSString *label = [NSString stringWithFormat: @"%s #%lld", scans[scanIndex].label, (long long)ownerID];
					if (![list containsObject: label]) [list addObject: label];
				}
			}
			sqlite3_finalize(statement);
		}
		sqlite3_stmt *formulaStatement = NULL;
		if (sqlite3_prepare_v2(database,
			"SELECT \"identifier\", \"source\" FROM \"RptqDocumentElement\" WHERE \"kind\" = 'RptqDocumentElementFormula' AND \"source\" IS NOT NULL AND \"source\" <> '';",
			-1, &formulaStatement, NULL) == SQLITE_OK) {
			while (sqlite3_step(formulaStatement) == SQLITE_ROW) {
				int64_t formulaID = sqlite3_column_int64(formulaStatement, 0);
				const unsigned char *bytes = sqlite3_column_text(formulaStatement, 1);
				int length = sqlite3_column_bytes(formulaStatement, 1);
				NSString *source = (bytes != NULL && length > 0)
					? [[NSString alloc] initWithBytes: bytes length: (NSUInteger)length encoding: NSUTF8StringEncoding]
					: @"";
				[formulas addObject: @{ @"identifier": @(formulaID), @"source": source ?: @"" }];
			}
			sqlite3_finalize(formulaStatement);
		}
		return YES;
	} error: &readError];
	if (!ok) {
		if (error) *error = readError ?: MADQLAuthoringError(@"E_OUTPUT", @"layout_reference_read_failed",
			@"The document's layout references could not be read.", @"apply");
		return NO;
	}
	return YES;
}

static BOOL MADQLApplyIsReferenced(int64_t fieldID, NSDictionary<NSNumber *, NSArray<NSString *> *> *references,
								   NSString *oldKey, NSArray<NSDictionary *> *formulas,
								   NSArray<NSString *> * _Nullable * _Nullable dependentsOut) {
	NSMutableArray<NSString *> *dependents = [NSMutableArray array];
	NSArray<NSString *> *direct = references[@(fieldID)];
	if (direct != nil) [dependents addObjectsFromArray: direct];
	if (oldKey.length > 0) {
		NSArray<NSString *> *tokens = @[
			[NSString stringWithFormat: @"[%@]", oldKey],
			[NSString stringWithFormat: @"{%@}", oldKey],
			[NSString stringWithFormat: @"${%@}", oldKey],
		];
		for (NSDictionary *formula in formulas) {
			NSString *source = formula[@"source"];
			for (NSString *token in tokens) {
				if ([source rangeOfString: token].location != NSNotFound) {
					[dependents addObject: [NSString stringWithFormat: @"formula #%@", formula[@"identifier"]]];
					break;
				}
			}
		}
	}
	if (dependentsOut) *dependentsOut = dependents;
	return dependents.count > 0;
}

@implementation MADQLDocumentAuthoring

+ (nullable NSDictionary<NSString *, MADQLSourceDescriptor *> *)
		sourceDescriptorsForModel:(RptqDocument *)model
						  sources:(NSArray<MADQLDocumentSource *> *)sources
					  documentURL:(NSURL *)documentURL
							error:(NSError * _Nullable * _Nullable)error {
	NSMutableDictionary<NSNumber *, RptqDatabase *> *databasesByID = [NSMutableDictionary dictionary];
	for (RptqDatabase *database in model.hasDatabaseSchemas) databasesByID[@(database.identifier)] = database;
	NSMutableDictionary<NSString *, MADQLSourceDescriptor *> *result = [NSMutableDictionary dictionary];
	for (MADQLDocumentSource *source in sources) {
		RptqDatabase *database = databasesByID[@(source.databaseIdentifier)];
		if (database == nil) {
			if (error) *error = MADQLAuthoringError(@"E_SOURCE", @"missing_source_database",
				[NSString stringWithFormat: @"The source '%@' has no stored database row.", source.logicalName], @"bind");
			return nil;
		}
		NSObject<MADConnectionsPropertiesProtocol> *stored =
			(NSObject<MADConnectionsPropertiesProtocol> *)database.ownedByUser;
		if (stored == nil) {
			if (error) *error = MADQLAuthoringError(@"E_SOURCE", @"missing_source_endpoint",
				[NSString stringWithFormat: @"The source '%@' has no stored endpoint.", source.logicalName], @"bind");
			return nil;
		}
		NSString *token = [MADQLDocumentPersistence normalizedDriverTokenForSource: source];
		if (token.length == 0) {
			if (error) *error = MADQLAuthoringError(@"E_UNSUPPORTED", @"unsupported_driver",
				[NSString stringWithFormat: @"The source '%@' uses a driver this build cannot bind.", source.logicalName], @"bind");
			return nil;
		}
		if ([token isEqualToString: @"sqlite3"]) {
			NSURL *fileURL = [MADDatabaseConnectionSqlite3 resolvedDatabaseURLForCredentials: stored
																				 documentURL: documentURL];
			if (fileURL == nil) {
				if (error) *error = MADQLAuthoringError(@"E_SOURCE", @"unresolved_source",
					[NSString stringWithFormat: @"The SQLite source '%@' has no resolvable file.", source.logicalName], @"bind");
				return nil;
			}
			result[source.logicalName] = [[MADQLSourceDescriptor alloc] initWithLogicalName: source.logicalName
																			   driverToken: @"sqlite3"
																					  host: nil
																					  port: 0
																				  database: nil
																				  instance: nil
																				  filePath: fileURL.path];
			continue;
		}
		if (stored.host.length == 0) {
			if (error) *error = MADQLAuthoringError(@"E_SOURCE", @"unresolved_source",
				[NSString stringWithFormat: @"The source '%@' has no stored host.", source.logicalName], @"bind");
			return nil;
		}
		NSInteger port = stored.port;
		if (port <= 0) port = [MADQLSourceDescriptor defaultPortForDriverToken: token];
		NSString *instance = [token isEqualToString: @"sqlserver"] ? stored.server : nil;
		if (instance.length > 0 && [instance isEqualToString: stored.host]) instance = nil;
		result[source.logicalName] = [[MADQLSourceDescriptor alloc] initWithLogicalName: source.logicalName
																		   driverToken: token
																				  host: stored.host
																				  port: port
																			  database: stored.database
																			  instance: instance
																			  filePath: nil];
	}
	return result;
}

+ (nullable MADHeadlessDocument *)createDocumentAtURL:(NSURL *)url
											  program:(MADQLStatement *)program
									   boundStatement:(MADQLBoundStatement *)boundStatement
										  descriptors:(NSDictionary<NSString *, MADQLSourceDescriptor *> *)descriptors
											  schemas:(NSDictionary<NSString *, MADQLSourceSchema *> *)schemas
												error:(NSError * _Nullable * _Nullable)error {
	if (program == nil || program.rootQuery == nil) {
		if (error) *error = MADQLAuthoringError(@"E_SYNTAX", @"missing_program", @"A MADQL statement with a root query is required.", @"build");
		return nil;
	}
	if (boundStatement == nil || !boundStatement.succeeded) {
		if (error) *error = MADQLAuthoringError(@"E_BINDING", @"invalid_binding", @"The MADQL program did not bind successfully.", @"bind");
		return nil;
	}
	NSArray<MADQLAuthoringNode *> *nodes = MADQLAuthoringNodesForProgram(program, boundStatement, error);
	if (nodes == nil) return nil;
	if ([[NSFileManager defaultManager] fileExistsAtPath: url.path]) {
		if (error) *error = MADQLAuthoringError(@"E_CONFLICT", @"output_exists",
			[NSString stringWithFormat: @"The destination '%@' already exists.", url.path], @"output");
		return nil;
	}

	// Used sources in deterministic order (node ID, then input order).
	NSMutableArray<NSString *> *sourceNames = [NSMutableArray array];
	NSMutableSet<NSString *> *seenSources = [NSMutableSet set];
	NSArray<MADQLAuthoringNode *> *sortedNodes = [nodes sortedArrayUsingComparator: ^NSComparisonResult(MADQLAuthoringNode *a, MADQLAuthoringNode *b) {
		if (a.ordinal != b.ordinal) return a.ordinal < b.ordinal ? NSOrderedAscending : NSOrderedDescending;
		return [a.nodeID compare: b.nodeID];
	}];
	for (MADQLAuthoringNode *node in sortedNodes) {
		MADQLBoundNode *boundNode = boundStatement.nodesByID[node.nodeID];
		for (MADQLBoundInput *input in boundNode.inputs) {
			if (input.withName.length > 0 || input.sourceName.length == 0) continue;
			if (![seenSources containsObject: input.sourceName]) {
				[seenSources addObject: input.sourceName];
				[sourceNames addObject: input.sourceName];
			}
		}
	}
	if (sourceNames.count == 0) {
		if (error) *error = MADQLAuthoringError(@"E_BINDING", @"missing_source", @"The program references no source.", @"bind");
		return nil;
	}
	for (NSString *name in sourceNames) {
		if (descriptors[name] == nil) {
			if (error) *error = MADQLAuthoringError(@"E_BINDING", @"missing_source_binding",
				[NSString stringWithFormat: @"The source '%@' has no endpoint binding.", name], @"bind");
			return nil;
		}
		if (schemas[name] == nil) {
			if (error) *error = MADQLAuthoringError(@"E_SNAPSHOT", @"missing_schema",
				[NSString stringWithFormat: @"The source '%@' has no captured schema.", name], @"build");
			return nil;
		}
	}

	NSString *parent = url.URLByDeletingLastPathComponent.path;
	NSString *temporaryPath = [parent stringByAppendingPathComponent:
		[NSString stringWithFormat: @".mad-build-%@.mad", [NSUUID UUID].UUIDString]];
	NSURL *temporaryURL = [NSURL fileURLWithPath: temporaryPath];
	MADHeadlessDocument *document = [MADHeadlessDocument createEmptyDocumentAtURL: temporaryURL error: error];
	if (document == nil) {
		[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
		return nil;
	}
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];

	NSMutableDictionary<NSString *, RptqDatabase *> *databaseByName = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, NSNumber *> *sourceDatabaseIDs = [NSMutableDictionary dictionary];
	int64_t sourceIndex = 1;
	for (NSString *name in sourceNames) {
		RptqDatabase *database = nil;
		if (!MADQLAuthoringAddSource(name, descriptors[name], schemas[name], model, context,
									 sourceIndex, &database, error)) {
			[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
			return nil;
		}
		databaseByName[name] = database;
		sourceDatabaseIDs[name] = @(database.identifier);
		sourceIndex++;
	}
	RptqDatabase *firstDatabase = databaseByName[sourceNames.firstObject];

	// Build bridge queries, tables and fields.
	NSMutableDictionary<NSString *, NSNumber *> *queryIDsByNode = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, NSNumber *> *fieldIDsByOutput = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, RptqQuery *> *bridgeQueryByNode = [NSMutableDictionary dictionary];
	RptqQuery *rootQuery = nil;
	for (MADQLAuthoringNode *node in sortedNodes) {
		MADQLBoundNode *boundNode = boundStatement.nodesByID[node.nodeID];
		RptqQuery *query = (RptqQuery *)[context insertObjectForEntity: NSStringFromClass([RptqQuery class]) identifier: 0];
		query.name = boundNode.name.length > 0 ? boundNode.name : node.nodeID;
		RptqDatabase *database = (boundNode.sourceName.length > 0 && databaseByName[boundNode.sourceName] != nil)
			? databaseByName[boundNode.sourceName] : firstDatabase;
		query.inDatabase = database;
		[database addHasQueriesObject: query];
		bridgeQueryByNode[node.nodeID] = query;
		queryIDsByNode[node.nodeID] = @(query.identifier);

		// Synthesize the node's projected output fields as a schema table on its database.
		RptqDatabaseSchemaTable *outputTable =
			[RptqDatabaseSchemaTable newDatabaseSchemaTableFactoryForManagedObjectContext: context
																					 name: [@"MADQL " stringByAppendingString: node.nodeID]
																			 andQueryable: NO];
		[database addHasTablesObject: outputTable];
		NSMutableArray<RptqDatabaseSchemaField *> *schemaFields = [NSMutableArray arrayWithCapacity: boundNode.outputs.count];
		for (MADQLBoundOutput *output in boundNode.outputs) {
			MADDatabaseField *field = [[MADDatabaseField alloc] initWithName: output.key];
			field.fieldType = MADQLDataTypeForValueKind(output.kind);
			field.fieldTypeNative = 0;
			field.width = 0;
			field.decimals = output.scale;
			field.primaryKey = NO;
			RptqDatabaseSchemaField *schemaField =
				[RptqDatabaseSchemaField newDatabaseSchemaFieldFactoryForManagedObjectContext: context andField: field];
			[schemaFields addObject: schemaField];
		}
		outputTable.hasFields = [NSOrderedSet orderedSetWithArray: schemaFields];

		RptqQueryTable *queryTable = (RptqQueryTable *)[context insertObjectForEntity: NSStringFromClass([RptqQueryTable class]) identifier: 0];
		queryTable.inQuery = query;
		queryTable.databaseSchemaTable = outputTable;
		queryTable.alias = query.name;
		queryTable.dropIndex = 0;
		[query addHasQueryTablesObject: queryTable];

		for (NSUInteger ordinal = 0; ordinal < boundNode.outputs.count; ordinal++) {
			MADQLBoundOutput *output = boundNode.outputs[ordinal];
			RptqQueryField *field = [RptqQueryField newQueryField: context];
			field.inQueryTable = queryTable;
			field.databaseSchemaField = schemaFields[ordinal];
			field.outputIndex = (int64_t)ordinal;
			field.outputKey = output.key;
			[queryTable addHasQueryFieldsObject: field];
			fieldIDsByOutput[output.identifier] = @(field.identifier);
		}
		if ([node.nodeID isEqualToString: boundStatement.rootNodeID]) rootQuery = query;
	}
	if (rootQuery == nil) {
		[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
		if (error) *error = MADQLAuthoringError(@"E_INVALID", @"missing_root_query", @"The bound root query is missing.", @"build");
		return nil;
	}
	model.rootQuery = rootQuery;
	for (MADQLAuthoringNode *node in sortedNodes) {
		RptqQuery *query = bridgeQueryByNode[node.nodeID];
		if (query != rootQuery) {
			[RptqDocumentSection createStructuralSectionsForQuery: query managedObjectContext: context];
		}
	}

	// Generated table layout for the root's ordered public outputs.
	MADQLBoundNode *rootBoundNode = boundStatement.nodesByID[boundStatement.rootNodeID];
	NSMutableArray<RptqQueryField *> *layoutFields = [NSMutableArray arrayWithCapacity: rootBoundNode.outputs.count];
	RptqQueryTable *rootQueryTable = rootQuery.hasQueryTables.anyObject;
	for (MADQLBoundOutput *output in rootBoundNode.outputs) {
		for (RptqQueryField *field in rootQueryTable.hasQueryFields) {
			if (field.outputKey.length > 0 && [field.outputKey isEqualToString: output.key]) {
				[layoutFields addObject: field];
				break;
			}
		}
	}
	NSString *title = url.lastPathComponent.stringByDeletingPathExtension;
	if (!MADQLAuthoringGenerateTableLayout(document, model, rootQuery, title, layoutFields, error)) {
		[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
		return nil;
	}

	// Persist bridge rows first, then the validated normalized definition in its
	// own transactional write (which validates the saved bridge rows).
	NSError *storeError = nil;
	if (![context saveComposed: &storeError]) {
		[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
		if (error) *error = storeError;
		return nil;
	}
	if (![MADQLDocumentPersistence writeProgram: program
								boundStatement: boundStatement
							   sourceDatabaseIDs: sourceDatabaseIDs
								  queryIDsByNode: queryIDsByNode
								fieldIDsByOutput: fieldIDsByOutput
											store: context.store
											error: &storeError]) {
		[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
		if (error) *error = storeError;
		return nil;
	}

	if (![document writeToURL: temporaryURL reproducible: NO error: &storeError]) {
		[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
		if (error) *error = storeError;
		return nil;
	}

	// Read the written archive back through the normal document path to prove the
	// container, capability record, store revision and definition survive a reopen.
	MADHeadlessDocument *verification = [MADHeadlessDocument documentWithContentsOfURL: temporaryURL error: &storeError];
	if (verification == nil) {
		[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
		if (error) *error = storeError ?: MADQLAuthoringError(@"E_OUTPUT", @"readback_failed",
			@"The written MADQL document could not be reopened.", @"output");
		return nil;
	}
	MADQLDocumentStoredProgram *reopened = [MADQLDocumentPersistence readProgramFromStore: verification.storeContext.store error: &storeError];
	if (reopened == nil) {
		[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
		if (error) *error = storeError;
		return nil;
	}
	NSData *bytes = [NSData dataWithContentsOfURL: temporaryURL options: 0 error: NULL];
	[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
	if (bytes == nil) {
		if (error) *error = MADQLAuthoringError(@"E_OUTPUT", @"readback_failed",
			@"The written MADQL document could not be read back.", @"output");
		return nil;
	}
	if (!MADQLAuthoringPublishData(bytes, url, error)) return nil;
	[document adoptWorkingSourceURL: url];
	if (error != NULL) *error = nil;
	return document;
}

+ (nullable NSString *)canonicalTextForStore:(MADStore *)store error:(NSError **)error {
	MADQLDocumentStoredProgram *program = [MADQLDocumentPersistence readProgramFromStore: store error: error];
	return program.canonicalText;
}

+ (BOOL)applyProgram:(MADQLStatement *)program
			toDocument:(MADHeadlessDocument *)document
				 outURL:(NSURL *)outURL
			   ifMatch:(nullable NSString *)ifMatch
				 error:(NSError **)error {
	if (program == nil || program.rootQuery == nil) {
		if (error) *error = MADQLAuthoringError(@"E_SYNTAX", @"missing_program", @"A MADQL statement is required.", @"apply");
		return NO;
	}
	if (document == nil || document.storeContext == nil || !document.storeContext.store.isMADQLStore) {
		if (error) *error = MADQLAuthoringError(@"E_UNSUPPORTED", @"not_madql_document",
			@"The document has no revision-5 MADQL definition to apply against.", @"apply");
		return NO;
	}
	MADStore *store = document.storeContext.store;
	MADQLDocumentStoredProgram *oldProgram = [MADQLDocumentPersistence readProgramFromStore: store error: error];
	if (oldProgram == nil) return NO;
	if (ifMatch.length > 0) {
		NSData *documentBytes = [NSData dataWithContentsOfURL: document.fileURL options: 0 error: NULL];
		NSString *digest = documentBytes != nil
			? [MADSHA256 hexStringForDigest: [MADSHA256 digestOfData: documentBytes]] : nil;
		if (digest == nil || ![digest.lowercaseString isEqualToString: ifMatch.lowercaseString]) {
			if (error) *error = MADQLAuthoringError(@"E_CONFLICT", @"if_match",
				@"The document does not match --if-match.", @"apply");
			return NO;
		}
	}
	NSString *outPath = outURL.path;
	if (outPath.length == 0) {
		if (error) *error = MADQLAuthoringError(@"E_USAGE", @"missing_output", @"The output path is missing.", @"apply");
		return NO;
	}
	if ([outPath.stringByStandardizingPath isEqualToString: document.fileURL.path.stringByStandardizingPath]) {
		if (error) *error = MADQLAuthoringError(@"E_USAGE", @"output_is_input",
			@"madql apply writes a new document; --out cannot be --against.", @"apply");
		return NO;
	}
	if ([[NSFileManager defaultManager] fileExistsAtPath: outPath]) {
		if (error) *error = MADQLAuthoringError(@"E_CONFLICT", @"output_exists",
			[NSString stringWithFormat: @"The destination '%@' already exists.", outPath], @"apply");
		return NO;
	}
	BOOL parentIsDirectory = NO;
	if (![[NSFileManager defaultManager] fileExistsAtPath: outURL.URLByDeletingLastPathComponent.path
											   isDirectory: &parentIsDirectory] || !parentIsDirectory) {
		if (error) *error = MADQLAuthoringError(@"E_OUTPUT", @"missing_parent",
			@"The output's parent directory does not exist.", @"apply");
		return NO;
	}

	// Work on an isolated copy of the input document so a failure at any point
	// (including archive write or destination publication) leaves the caller's
	// working document and store untouched.
	MADHeadlessDocument *inputDocument = document;
	NSString *workPath = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-apply-work-%@.mad", NSUUID.UUID.UUIDString]];
	NSURL *workURL = [NSURL fileURLWithPath: workPath];
	NSError *workError = nil;
	if (![inputDocument writeToURL: workURL reproducible: NO error: &workError]) {
		if (error) *error = workError ?: MADQLAuthoringError(@"E_OUTPUT", @"write_failed",
			@"The input document could not be prepared for apply.", @"apply");
		return NO;
	}
	MADHeadlessDocument *workDocument = [MADHeadlessDocument documentWithContentsOfURL: workURL error: &workError];
	if (workDocument == nil) {
		[[NSFileManager defaultManager] removeItemAtURL: workURL error: NULL];
		if (error) *error = workError ?: MADQLAuthoringError(@"E_INPUT", @"read_failed",
			@"The input document could not be copied for apply.", @"apply");
		return NO;
	}
	@try {
	document = workDocument;
	store = document.storeContext.store;
	oldProgram = [MADQLDocumentPersistence readProgramFromStore: store error: error];
	if (oldProgram == nil) return NO;
	RptqDocument *model = document.activeDocumentModel;
	RptqStoreContext *context = document.storeContext;
	NSString *inputCanonical = MADQLCanonicalTextForStatement(program);

	// Parse the canonical program into separate structure and binding trees so
	// both share identical spans/order and the persisted structure stays unbound.
	MADQLStatementParseResult *structureParse = MADQLParseStatement(inputCanonical);
	MADQLStatementParseResult *bindingParse = MADQLParseStatement(inputCanonical);
	if (!structureParse.succeeded || !bindingParse.succeeded) {
		NSArray<MADQLDiagnostic *> *diagnostics = structureParse.succeeded ? bindingParse.diagnostics : structureParse.diagnostics;
		MADQLDiagnostic *first = diagnostics.firstObject;
		if (error) *error = MADQLAuthoringError(first.code ?: @"E_SYNTAX", first.reason ?: @"grammar",
			first.message ?: @"The program could not be parsed.", @"parse");
		return NO;
	}
	MADQLStatement *newStructure = structureParse.statement;
	MADQLStatement *newBindingAst = bindingParse.statement;

	NSDictionary<NSString *, MADQLSourceDescriptor *> *descriptors =
		[self sourceDescriptorsForModel: model sources: oldProgram.sources documentURL: document.fileURL error: error];
	if (descriptors == nil) return NO;
	NSMutableDictionary<NSString *, NSNumber *> *databaseIDsByLogicalName = [NSMutableDictionary dictionary];
	for (MADQLDocumentSource *source in oldProgram.sources) {
		databaseIDsByLogicalName[source.logicalName] = @(source.databaseIdentifier);
	}
	MADQLDocumentCatalog *catalog = [[MADQLDocumentCatalog alloc] initWithModel: model
												   sourceDatabaseIdentifiers: databaseIDsByLogicalName];
	MADQLBoundStatement *newBound = [MADQLBinder bindStatement: newBindingAst
													  bindings: descriptors
													   catalog: catalog];
	if (!newBound.succeeded) {
		MADQLDiagnostic *first = newBound.diagnostics.firstObject;
		if (error) *error = MADQLAuthoringError(first.code ?: @"E_SYNTAX", first.reason ?: @"binding_failed",
			first.message ?: @"The applied program does not bind against the document's schema.", @"validate");
		return NO;
	}

	// Bind the stored program's canonical text for semantic output matching.
	MADQLStatementParseResult *oldStructureParse = MADQLParseStatement(oldProgram.canonicalText);
	MADQLStatementParseResult *oldBindingParse = MADQLParseStatement(oldProgram.canonicalText);
	if (!oldStructureParse.succeeded || !oldBindingParse.succeeded) {
		if (error) *error = MADQLAuthoringError(@"E_INVALID", @"stored_program_invalid",
			@"The document's stored MADQL definition could not be re-parsed for apply.", @"validate");
		return NO;
	}
	MADQLBoundStatement *oldBound = [MADQLBinder bindStatement: oldBindingParse.statement
													   bindings: descriptors
														catalog: catalog];
	if (!oldBound.succeeded) {
		if (error) *error = MADQLAuthoringError(@"E_INVALID", @"stored_program_invalid",
			@"The document's stored MADQL definition does not bind against its own schema.", @"validate");
		return NO;
	}

	// Used source symbols must be unchanged as a set.
	NSMutableSet<NSString *> *oldSourceNames = [NSMutableSet set];
	for (MADQLDocumentSource *source in oldProgram.sources) [oldSourceNames addObject: source.logicalName];
	NSMutableSet<NSString *> *newSourceNames = [NSMutableSet set];
	for (MADQLBoundNode *node in newBound.nodesByID.allValues) {
		if (node.isSynthetic) continue;
		for (MADQLBoundInput *input in node.inputs) {
			if (input.withName.length == 0 && input.sourceName.length > 0) [newSourceNames addObject: input.sourceName];
		}
	}
	if (![oldSourceNames isEqualToSet: newSourceNames]) {
		if (error) *error = MADQLAuthoringError(@"E_UNSUPPORTED", @"source_binding_change",
			@"Apply cannot add, remove or rebind the document's source symbols; edit the source list separately.", @"apply");
		return NO;
	}

	NSArray<MADQLApplyNodeIdentity *> *oldNodes = MADQLApplyNodesForBoundStatement(oldBound, error);
	NSArray<MADQLApplyNodeIdentity *> *newNodes = MADQLApplyNodesForBoundStatement(newBound, error);
	if (oldNodes == nil || newNodes == nil) return NO;
	NSMutableDictionary<NSString *, MADQLApplyNodeIdentity *> *oldNodeByKey = [NSMutableDictionary dictionary];
	for (MADQLApplyNodeIdentity *node in oldNodes) oldNodeByKey[node.key] = node;
	NSMutableDictionary<NSString *, MADQLApplyNodeIdentity *> *newNodeByKey = [NSMutableDictionary dictionary];
	for (MADQLApplyNodeIdentity *node in newNodes) newNodeByKey[node.key] = node;
	if (![[NSSet setWithArray: oldNodeByKey.allKeys] isEqualToSet: [NSSet setWithArray: newNodeByKey.allKeys]]) {
		if (error) *error = MADQLAuthoringError(@"E_UNSUPPORTED", @"structural_change",
			@"Apply cannot add, remove or reorder query blocks, WITH definitions or derived relations.", @"apply");
		return NO;
	}
	for (NSString *key in oldNodeByKey) {
		MADQLApplyNodeIdentity *oldNode = oldNodeByKey[key];
		MADQLApplyNodeIdentity *newNode = newNodeByKey[key];
		NSArray<NSString *> *oldRefs = MADQLApplyPhysicalTableRefs(oldNode.boundNode);
		NSArray<NSString *> *newRefs = MADQLApplyPhysicalTableRefs(newNode.boundNode);
		if (![oldRefs isEqualToArray: newRefs]) {
			if (error) *error = MADQLAuthoringError(@"E_UNSUPPORTED", @"source_binding_change",
				[NSString stringWithFormat: @"Apply cannot change the table or source binding of query block '%@'.", key], @"apply");
			return NO;
		}
	}

	// Collect layout/group/sort/link/predicate field references before matching.
	NSMutableDictionary<NSNumber *, NSMutableArray<NSString *> *> *layoutReferences = [NSMutableDictionary dictionary];
	NSMutableArray<NSDictionary *> *formulas = [NSMutableArray array];
	if (!MADQLApplyCollectLayoutReferences(store, layoutReferences, formulas, error)) return NO;

	// Build old output identities carrying their stable field IDs.
	NSMutableArray<MADQLApplyOutputIdentity *> *oldOutputs = [NSMutableArray array];
	for (NSString *key in oldNodeByKey) {
		MADQLApplyNodeIdentity *node = oldNodeByKey[key];
		for (MADQLApplyOutputIdentity *out in node.outputs) {
			NSNumber *fieldID = oldProgram.fieldIDByOutputIdentifier[out.identifier];
			if (fieldID == nil || fieldID.longLongValue <= 0) {
				if (error) *error = MADQLAuthoringError(@"E_INVALID", @"missing_field_bridge",
					@"A stored MADQL output has no bridge field identity.", @"apply");
				return NO;
			}
			out.fieldID = fieldID.longLongValue;
			[oldOutputs addObject: out];
		}
	}

	// Match new outputs to old outputs by semantic identity (node key + expression),
	// never by ordinal alone; output alias changes and projection reordering keep
	// the existing field identity.
	NSMutableDictionary<NSString *, NSMutableArray<MADQLApplyOutputIdentity *> *> *oldBySignature = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, MADQLApplyOutputIdentity *> *oldByNodeAndKey = [NSMutableDictionary dictionary];
	for (MADQLApplyOutputIdentity *out in oldOutputs) {
		NSMutableArray *list = oldBySignature[out.baseSignature];
		if (list == nil) { list = [NSMutableArray array]; oldBySignature[out.baseSignature] = list; }
		[list addObject: out];
		oldByNodeAndKey[[NSString stringWithFormat: @"%@|%@", out.nodeKey, MADQLApplyFold(out.key)]] = out;
	}
	NSMutableSet<NSNumber *> *matchedFieldIDs = [NSMutableSet set];
	NSMutableArray<MADQLApplyOutputIdentity *> *newOutputList = [NSMutableArray array];
	for (NSString *key in newNodeByKey) [newOutputList addObjectsFromArray: newNodeByKey[key].outputs];
	// Match in deterministic node-key then ordinal order.
	[newOutputList sortUsingComparator:^NSComparisonResult(MADQLApplyOutputIdentity *a, MADQLApplyOutputIdentity *b) {
		NSComparisonResult byNode = [a.nodeKey compare: b.nodeKey];
		if (byNode != NSOrderedSame) return byNode;
		return [[a.output.identifier lastPathComponent] compare: [b.output.identifier lastPathComponent] options: NSNumericSearch];
	}];
	for (MADQLApplyOutputIdentity *newOut in newOutputList) {
		MADQLApplyOutputIdentity *matched = nil;
		NSArray<MADQLApplyOutputIdentity *> *candidates = oldBySignature[newOut.baseSignature];
		NSMutableArray<MADQLApplyOutputIdentity *> *unmatched = [NSMutableArray array];
		for (MADQLApplyOutputIdentity *candidate in candidates) {
			if (![matchedFieldIDs containsObject: @(candidate.fieldID)]) [unmatched addObject: candidate];
		}
		if (unmatched.count > 1) {
			NSMutableArray *keyMatches = [NSMutableArray array];
			for (MADQLApplyOutputIdentity *candidate in unmatched) {
				if (MADQLApplyFold(candidate.key) == nil) continue;
				if ([MADQLApplyFold(candidate.key) isEqualToString: MADQLApplyFold(newOut.key)]) [keyMatches addObject: candidate];
			}
			if (keyMatches.count == 1) matched = keyMatches.firstObject;
			else {
				if (error) *error = MADQLAuthoringError(@"E_UNREPRESENTABLE", @"ambiguous_output_mapping",
					[NSString stringWithFormat: @"The output '%@' of query block '%@' matches more than one existing field; give each output a distinct alias or edit explicitly.",
						newOut.key, newOut.nodeKey], @"apply");
				return NO;
			}
		} else if (unmatched.count == 1) {
			matched = unmatched.firstObject;
		} else {
			// Same query block and output alias with a different expression is
			// not the same semantic output.  Keep the field identity only for
			// an unreferenced replacement; a layout reference refuses clearly.
			MADQLApplyOutputIdentity *sameKey = oldByNodeAndKey[[NSString stringWithFormat: @"%@|%@", newOut.nodeKey, MADQLApplyFold(newOut.key)]];
			if (sameKey != nil && ![matchedFieldIDs containsObject: @(sameKey.fieldID)]) {
				NSArray<NSString *> *dependents = nil;
				if (MADQLApplyIsReferenced(sameKey.fieldID, layoutReferences, sameKey.key, formulas, &dependents)) {
					NSString *reason = (sameKey.kind != newOut.kind || sameKey.scale != newOut.scale)
						? @"incompatible_type_change" : @"incompatible_expression_change";
					if (error) *error = MADQLAuthoringError(@"E_UNREPRESENTABLE", reason,
						[NSString stringWithFormat: @"Apply cannot change the expression of layout-referenced field '%@' (query block '%@'); dependent: %@.",
							sameKey.key, newOut.nodeKey, [dependents componentsJoinedByString: @", "]], @"apply");
					return NO;
				}
			}
		}
		if (matched != nil) {
			[matchedFieldIDs addObject: @(matched.fieldID)];
			newOut.fieldID = matched.fieldID;
			if (matched.kind != newOut.kind || matched.scale != newOut.scale) {
				NSArray<NSString *> *dependents = nil;
				if (MADQLApplyIsReferenced(matched.fieldID, layoutReferences, matched.key, formulas, &dependents)) {
					if (error) *error = MADQLAuthoringError(@"E_UNREPRESENTABLE", @"incompatible_type_change",
						[NSString stringWithFormat: @"Apply cannot change the type of layout-referenced field '%@' (query block '%@'); dependent: %@.",
							matched.key, newOut.nodeKey, [dependents componentsJoinedByString: @", "]], @"apply");
					return NO;
				}
			}
		}
	}
	// Unmatched old outputs are removals; refuse when anything references them.
	for (MADQLApplyOutputIdentity *oldOut in oldOutputs) {
		if ([matchedFieldIDs containsObject: @(oldOut.fieldID)]) continue;
		NSArray<NSString *> *dependents = nil;
		if (MADQLApplyIsReferenced(oldOut.fieldID, layoutReferences, oldOut.key, formulas, &dependents)) {
			if (error) *error = MADQLAuthoringError(@"E_UNREPRESENTABLE", @"removed_field_referenced",
				[NSString stringWithFormat: @"Apply cannot remove field '%@' (query block '%@') because it is referenced by: %@.",
					oldOut.key, oldOut.nodeKey, [dependents componentsJoinedByString: @", "]], @"apply");
			return NO;
		}
	}

	// Update bridge rows in the working store.
	NSMutableDictionary<NSNumber *, RptqQueryField *> *fieldByID = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, RptqQuery *> *oldQueryByKey = [NSMutableDictionary dictionary];
	for (MADQLApplyNodeIdentity *node in oldNodes) {
		NSNumber *queryID = oldProgram.queryIDByNodeID[node.nodeID];
		RptqQuery *query = queryID != nil
			? (RptqQuery *)[context objectForEntity: @"RptqQuery" identifier: queryID.longLongValue] : nil;
		if (query == nil) {
			if (error) *error = MADQLAuthoringError(@"E_INVALID", @"missing_bridge_query",
				@"A stored MADQL node has no bridge query row.", @"apply");
			return NO;
		}
		oldQueryByKey[node.key] = query;
		for (RptqQueryTable *table in query.hasQueryTables) {
			for (RptqQueryField *field in table.hasQueryFields) {
				fieldByID[@(field.identifier)] = field;
			}
		}
	}
	NSMutableDictionary<NSString *, NSNumber *> *queryIDsByNode = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, NSNumber *> *fieldIDsByOutput = [NSMutableDictionary dictionary];
	for (MADQLApplyNodeIdentity *newNode in newNodes) {
		RptqQuery *query = oldQueryByKey[newNode.key];
		RptqQueryTable *queryTable = query.hasQueryTables.anyObject;
		RptqDatabaseSchemaTable *outputTable = queryTable.databaseSchemaTable;
		if (query == nil || queryTable == nil || outputTable == nil) {
			if (error) *error = MADQLAuthoringError(@"E_INVALID", @"missing_bridge_query",
				@"A MADQL query node has no output bridge table.", @"apply");
			return NO;
		}
		if (newNode.boundNode.name.length > 0 && ![query.name isEqualToString: newNode.boundNode.name]) {
			query.name = newNode.boundNode.name;
			queryTable.alias = query.name;
		}
		queryIDsByNode[newNode.nodeID] = @(query.identifier);
		NSUInteger ordinal = 0;
		for (MADQLApplyOutputIdentity *newOut in newNode.outputs) {
			NSString *newKey = newOut.key;
			RptqQueryField *field = newOut.fieldID > 0 ? fieldByID[@(newOut.fieldID)] : nil;
			if (field == nil) {
				field = [RptqQueryField newQueryField: context];
				field.inQueryTable = queryTable;
				MADDatabaseField *dbField = [[MADDatabaseField alloc] initWithName: newKey];
				dbField.fieldType = MADQLDataTypeForValueKind(newOut.kind);
				dbField.fieldTypeNative = 0;
				dbField.width = 0;
				dbField.decimals = newOut.scale;
				dbField.primaryKey = NO;
				RptqDatabaseSchemaField *schemaField =
					[RptqDatabaseSchemaField newDatabaseSchemaFieldFactoryForManagedObjectContext: context andField: dbField];
				[outputTable addHasFieldsObject: schemaField];
				field.databaseSchemaField = schemaField;
				[queryTable addHasQueryFieldsObject: field];
			} else {
				RptqDatabaseSchemaField *schemaField = field.databaseSchemaField;
				if (![schemaField.name isEqualToString: newKey]) schemaField.name = newKey;
				MADDataType mapped = MADQLDataTypeForValueKind(newOut.kind);
				if ((MADDataType)schemaField.dataType != mapped) schemaField.dataType = mapped;
				if (schemaField.decimals != newOut.scale) schemaField.decimals = newOut.scale;
			}
			field.outputIndex = (int64_t)ordinal;
			field.outputKey = newKey;
			fieldIDsByOutput[newOut.identifier] = @(field.identifier);
			ordinal++;
		}
	}
	// Delete outputs removed from the projection (unreferenced only; verified above).
	NSMutableArray<NSNumber *> *removedFieldIDs = [NSMutableArray array];
	for (MADQLApplyOutputIdentity *oldOut in oldOutputs) {
		if (![matchedFieldIDs containsObject: @(oldOut.fieldID)]) [removedFieldIDs addObject: @(oldOut.fieldID)];
	}
	for (NSNumber *fieldID in removedFieldIDs) {
		RptqQueryField *field = fieldByID[fieldID];
		if (field == nil) continue;
		NSError *deleteError = nil;
		if (![context deleteObject: field error: &deleteError]) {
			if (error) *error = deleteError ?: MADQLAuthoringError(@"E_INPUT", @"field_delete_failed",
				@"A removed output field could not be deleted.", @"apply");
			return NO;
		}
	}

	// Keep layout data-field keys and formula source references in step with
	// renamed outputs, through the context so the changes share the atomic
	// save and errors are reported.
	NSMutableDictionary<NSNumber *, NSString *> *oldKeyByFieldID = [NSMutableDictionary dictionary];
	for (MADQLApplyOutputIdentity *oldOut in oldOutputs) {
		oldKeyByFieldID[@(oldOut.fieldID)] = oldOut.key;
	}
	NSMutableDictionary<NSNumber *, NSString *> *renames = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSNumber *, NSString *> *tableNameByFieldID = [NSMutableDictionary dictionary];
	for (MADQLApplyNodeIdentity *newNode in newNodes) {
		RptqQuery *query = oldQueryByKey[newNode.key];
		for (MADQLApplyOutputIdentity *newOut in newNode.outputs) {
			if (newOut.fieldID <= 0) continue;
			if (query.name.length > 0) tableNameByFieldID[@(newOut.fieldID)] = query.name;
			NSString *oldKey = oldKeyByFieldID[@(newOut.fieldID)];
			if (oldKey.length > 0 && ![oldKey isEqualToString: newOut.key]) {
				renames[@(newOut.fieldID)] = oldKey;
			}
		}
	}
	if (renames.count > 0) {
		for (RptqObject *element in [context objectsForEntity: @"RptqDocumentElementLabelDataField"]) {
			RptqQueryField *reference = [element valueForKey: @"referencesQueryField"];
			if (reference == nil) continue;
			NSString *oldKey = renames[@(reference.identifier)];
			if (oldKey == nil) continue;
			NSString *tableName = tableNameByFieldID[@(reference.identifier)] ?: @"";
			NSString *newKey = nil;
			for (MADQLApplyNodeIdentity *newNode in newNodes) {
				for (MADQLApplyOutputIdentity *newOut in newNode.outputs) {
					if (newOut.fieldID == reference.identifier) { newKey = newOut.key; break; }
				}
				if (newKey != nil) break;
			}
			if (newKey.length > 0) [element setValue: newKey forKey: @"fieldID"];
			[element setValue: tableName forKey: @"tableID"];
		}
	}
	// Apply formula source-token rewrites after collecting all renames.
	for (RptqObject *formula in [context objectsForEntity: @"RptqDocumentElementFormula"]) {
		NSString *source = [formula valueForKey: @"source"];
		if (source.length == 0) continue;
		NSString *updated = source;
		for (NSNumber *fieldID in renames) {
			NSString *oldKey = renames[fieldID];
			// Find the new key for this field from the new output list.
			NSString *newKey = nil;
			for (MADQLApplyNodeIdentity *newNode in newNodes) {
				for (MADQLApplyOutputIdentity *newOut in newNode.outputs) {
					if (newOut.fieldID == fieldID.longLongValue) { newKey = newOut.key; break; }
				}
				if (newKey != nil) break;
			}
			if (newKey.length == 0) continue;
			updated = [updated stringByReplacingOccurrencesOfString: [NSString stringWithFormat: @"[%@]", oldKey]
														 withString: [NSString stringWithFormat: @"[%@]", newKey]];
			updated = [updated stringByReplacingOccurrencesOfString: [NSString stringWithFormat: @"{%@}", oldKey]
														 withString: [NSString stringWithFormat: @"{%@}", newKey]];
			updated = [updated stringByReplacingOccurrencesOfString: [NSString stringWithFormat: @"${%@}", oldKey]
														 withString: [NSString stringWithFormat: @"${%@}", newKey]];
		}
		if (![updated isEqualToString: source]) [formula setValue: updated forKey: @"source"];
	}

	NSError *saveError = nil;
	if (![context saveComposed: &saveError]) {
		if (error) *error = saveError;
		return NO;
	}
	NSMutableDictionary<NSString *, NSNumber *> *sourceDatabaseIDs = [NSMutableDictionary dictionary];
	for (MADQLDocumentSource *source in oldProgram.sources) {
		sourceDatabaseIDs[source.logicalName] = @(source.databaseIdentifier);
	}
	NSError *writeError = nil;
	if (![MADQLDocumentPersistence writeProgram: newStructure
								boundStatement: newBound
							   sourceDatabaseIDs: sourceDatabaseIDs
								  queryIDsByNode: queryIDsByNode
								fieldIDsByOutput: fieldIDsByOutput
											store: store
											error: &writeError]) {
		if (error) *error = writeError;
		return NO;
	}

	// Write the new archive to a sibling temporary, reopen and validate it, then
	// publish without clobbering an existing destination.
	NSString *temporaryPath = [[outURL.URLByDeletingLastPathComponent.path stringByAppendingPathComponent:
		[NSString stringWithFormat: @".mad-apply-%@.mad", [NSUUID UUID].UUIDString]] copy];
	NSURL *temporaryURL = [NSURL fileURLWithPath: temporaryPath];
	NSError *archiveError = nil;
	if (![document writeToURL: temporaryURL reproducible: NO error: &archiveError]) {
		[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
		if (error) *error = archiveError ?: MADQLAuthoringError(@"E_OUTPUT", @"write_failed",
			@"The applied document could not be written.", @"output");
		return NO;
	}
	MADHeadlessDocument *verification = [MADHeadlessDocument documentWithContentsOfURL: temporaryURL error: &archiveError];
	MADQLDocumentStoredProgram *reopened = verification != nil
		? [MADQLDocumentPersistence readProgramFromStore: verification.storeContext.store error: &archiveError] : nil;
	if (reopened == nil) {
		[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
		if (error) *error = archiveError ?: MADQLAuthoringError(@"E_OUTPUT", @"readback_failed",
			@"The applied document failed read-back validation.", @"output");
		return NO;
	}
	NSData *bytes = [NSData dataWithContentsOfURL: temporaryURL options: 0 error: NULL];
	[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
	if (bytes == nil) {
		if (error) *error = MADQLAuthoringError(@"E_OUTPUT", @"readback_failed",
			@"The applied document could not be read back.", @"output");
		return NO;
	}
	if (!MADQLAuthoringPublishData(bytes, outURL, error)) return NO;
	return YES;
	} @finally {
		[[NSFileManager defaultManager] removeItemAtURL: workURL error: NULL];
	}
}

@end
