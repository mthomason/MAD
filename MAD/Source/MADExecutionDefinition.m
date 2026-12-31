//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADExecutionDefinition.m
//  MAD
//
//  See MADExecutionDefinition.h for the documented projection contract.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADExecutionDefinition.h"

#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADPublicationReceipt.h>
#import <MAD/MADStore.h>
#import <MAD/RptqStoreContext.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabase+Extras.h>
#import <MAD/RptqDatabaseCredentals.h>
#import <MAD/RptqDatabaseCredentals+MADDatabaseConnection.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>
#import <MAD/RptqQueryTable.h>
#import <MAD/RptqQueryTable+Extras.h>
#import <MAD/RptqQueryField.h>
#import <MAD/RptqQueryLinks.h>
#import <MAD/RptqQueryPredicate.h>
#import <MAD/RptqQueryGroup.h>
#import <MAD/RptqQuerySort.h>
#import <MAD/RptqDatabaseSchemaTable.h>
#import <MAD/RptqDatabaseSchemaField.h>
#import "MADQueryActiveQueryFields.h"
#import "MADQL/MADQLDocumentPersistence.h"
#import "MADQL/MADQLDocumentAuthoring.h"
#import "MADQL/MADQLSource.h"
#import "MADQL/MADQLStatement.h"
#import <MAD/MADDatabaseConnection+Constructor.h>
#import <MADAPI/MADDatabaseDriverRegistry.h>
#import <MADAPI/MADConnectionsPropertiesProtocol.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>
#import <MADFoundation/MADSHA256.h>

#if defined(__APPLE__)
#import <CoreFoundation/CFNumber.h>
#endif

#include <math.h>
#include <string.h>

NSString * const MADExecutionDefinitionScheme = @"MAD-EXECUTION-DEFINITION-V1";
NSString * const MADExecutionSourceContextScheme = @"MAD-EXECUTION-SOURCE-CONTEXT-V1";
NSString * const MADExecutionDefinitionErrorDomain = @"com.everydayapps.mad.execution-definition";
NSString * const MADExecutionDefinitionReasonErrorKey = @"MADExecutionDefinitionReason";
NSString * const MADExecutionCompatibilityWarningKey = @"MADExecutionCompatibilityWarning";

#pragma mark - Errors

static NSError *MADEDAError(MADExecutionDefinitionErrorCode code, NSString *reason, NSString *message)
{
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = message ?: @"The execution definition could not be evaluated.";
	if (reason.length > 0) info[MADExecutionDefinitionReasonErrorKey] = reason;
	return [NSError errorWithDomain:MADExecutionDefinitionErrorDomain code:code userInfo:info];
}

static NSString *MADEDATokenForDataTypeKind(MADQLParameterTypeKind kind)
{
	switch (kind) {
		case MADQLParameterTypeKindInteger: return @"integer";
		case MADQLParameterTypeKindDecimal: return @"decimal";
		case MADQLParameterTypeKindText: return @"text";
		case MADQLParameterTypeKindBoolean: return @"boolean";
		case MADQLParameterTypeKindDate: return @"date";
		case MADQLParameterTypeKindTime: return @"time";
		case MADQLParameterTypeKindTimestamp: return @"timestamp";
		case MADQLParameterTypeKindTimestamptz: return @"timestamptz";
	}
	return @"unknown";
}

#pragma mark - Canonical encoding

static void MADEDAAppendU64(NSMutableData *data, uint64_t value)
{
	uint8_t bytes[8];
	for (int i = 7; i >= 0; i--) {
		bytes[i] = (uint8_t)(value & 0xffULL);
		value >>= 8;
	}
	[data appendBytes:bytes length:sizeof(bytes)];
}

static void MADEDAAppendString(NSMutableData *data, NSString * _Nullable string)
{
	if (string == nil) {
		uint8_t tag = 0x00;
		[data appendBytes:&tag length:1];
		return;
	}
	uint8_t tag = 0x01;
	[data appendBytes:&tag length:1];
	NSData *utf8 = [string dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
	MADEDAAppendU64(data, (uint64_t)utf8.length);
	if (utf8.length > 0) [data appendBytes:utf8.bytes length:utf8.length];
}

static void MADEDAAppendBool(NSMutableData *data, BOOL value)
{
	uint8_t bytes[2] = { 0x10, value ? 1 : 0 };
	[data appendBytes:bytes length:sizeof(bytes)];
}

static void MADEDAAppendInt64(NSMutableData *data, int64_t value)
{
	uint8_t tag = 0x20;
	uint64_t bits = (uint64_t)value;
	uint8_t bytes[8];
	for (int i = 7; i >= 0; i--) {
		bytes[i] = (uint8_t)(bits & 0xffULL);
		bits >>= 8;
	}
	[data appendBytes:&tag length:1];
	[data appendBytes:bytes length:sizeof(bytes)];
}

static void MADEDAAppendOptionalInt64(NSMutableData *data, BOOL present, int64_t value)
{
	MADEDAAppendBool(data, present);
	if (present) MADEDAAppendInt64(data, value);
}

static void MADEDAAppendSequenceHeader(NSMutableData *data, NSUInteger count)
{
	uint8_t tag = 0x30;
	[data appendBytes:&tag length:1];
	MADEDAAppendU64(data, (uint64_t)count);
}

static BOOL MADEDAAppendValue(NSMutableData *data, id _Nullable value, NSError **error)
{
	if (value == nil || value == [NSNull null]) {
		uint8_t tag = 0x40;
		[data appendBytes:&tag length:1];
		return YES;
	}
	if ([value isKindOfClass:[NSNumber class]]) {
		NSNumber *number = value;
		const char *type = number.objCType;
		BOOL isBool = NO;
#if defined(__APPLE__)
		isBool = CFGetTypeID((__bridge CFTypeRef)number) == CFBooleanGetTypeID();
#else
		isBool = type != NULL && strcmp(type, @encode(BOOL)) == 0 && [number class] != [NSNumber class];
#endif
		if (isBool) {
			uint8_t tag = 0x41;
			uint8_t byte = number.boolValue ? 1 : 0;
			[data appendBytes:&tag length:1];
			[data appendBytes:&byte length:1];
			return YES;
		}
		if (type != NULL && (type[0] == 'f' || type[0] == 'd')) {
			double d = number.doubleValue;
			if (isnan(d) || isinf(d)) return NO;
			uint64_t bits = 0;
			memcpy(&bits, &d, sizeof(bits));
			uint8_t tag = 0x43;
			uint8_t bytes[8];
			for (int i = 7; i >= 0; i--) { bytes[i] = (uint8_t)(bits & 0xffULL); bits >>= 8; }
			[data appendBytes:&tag length:1];
			[data appendBytes:bytes length:sizeof(bytes)];
			return YES;
		}
		uint8_t tag = 0x42;
		uint64_t bits = (uint64_t)(int64_t)number.longLongValue;
		uint8_t bytes[8];
		for (int i = 7; i >= 0; i--) { bytes[i] = (uint8_t)(bits & 0xffULL); bits >>= 8; }
		[data appendBytes:&tag length:1];
		[data appendBytes:bytes length:sizeof(bytes)];
		return YES;
	}
	if ([value isKindOfClass:[NSString class]]) {
		uint8_t tag = 0x44;
		[data appendBytes:&tag length:1];
		MADEDAAppendString(data, value);
		return YES;
	}
	if ([value isKindOfClass:[NSArray class]]) {
		NSArray *array = value;
		uint8_t tag = 0x45;
		[data appendBytes:&tag length:1];
		MADEDAAppendU64(data, (uint64_t)array.count);
		for (id item in array) {
			if (!MADEDAAppendValue(data, item, error)) return NO;
		}
		return YES;
	}
	if ([value isKindOfClass:[NSDictionary class]]) {
		NSDictionary *dictionary = value;
		uint8_t tag = 0x46;
		[data appendBytes:&tag length:1];
		MADEDAAppendU64(data, (uint64_t)dictionary.count);
		NSArray<NSString *> *keys = [[dictionary allKeys] sortedArrayUsingComparator:^NSComparisonResult(id left, id right) {
			if (![left isKindOfClass:[NSString class]] || ![right isKindOfClass:[NSString class]]) {
				return [NSStringFromClass([left class]) compare:NSStringFromClass([right class])];
			}
			return [(NSString *)left compare:(NSString *)right];
		}];
		for (id rawKey in keys) {
			if (![rawKey isKindOfClass:[NSString class]]) {
				if (error) *error = MADEDAError(MADExecutionDefinitionErrorUnsupportedDocument, @"unsupported_transport_value",
					@"A transport configuration key is not a string.");
				return NO;
			}
			NSString *key = rawKey;
			MADEDAAppendString(data, key);
			if (!MADEDAAppendValue(data, dictionary[key], error)) return NO;
		}
		return YES;
	}
	if (error) *error = MADEDAError(MADExecutionDefinitionErrorUnsupportedDocument, @"unsupported_transport_value",
		@"A transport configuration value has an unsupported type.");
	return NO;
}

static NSComparisonResult MADEDACOMPAREData(NSData *left, NSData *right)
{
	NSUInteger length = MIN(left.length, right.length);
	if (length > 0) {
		int result = memcmp(left.bytes, right.bytes, length);
		if (result < 0) return NSOrderedAscending;
		if (result > 0) return NSOrderedDescending;
	}
	if (left.length < right.length) return NSOrderedAscending;
	if (left.length > right.length) return NSOrderedDescending;
	return NSOrderedSame;
}

static NSComparisonResult MADEDACompareUTF8Strings(NSString * _Nullable left, NSString * _Nullable right)
{
	if (left == right) return NSOrderedSame;
	if (left == nil) return NSOrderedAscending;
	if (right == nil) return NSOrderedDescending;
	NSData *l = [left dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
	NSData *r = [right dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
	return MADEDACOMPAREData(l, r);
}

static NSString *MADEDASHA256Hex(NSData *data)
{
	return [MADSHA256 hexStringForDigest:[MADSHA256 digestOfData:data]];
}

#pragma mark - Model ordering and safety

static NSArray<RptqDatabase *> *MADEDASortedDatabases(RptqDocument *model)
{
	NSArray<RptqDatabase *> *databases = [model.hasDatabaseSchemas allObjects] ?: @[];
	return [databases sortedArrayUsingComparator:^NSComparisonResult(RptqDatabase *a, RptqDatabase *b) {
		if (a.identifier < b.identifier) return NSOrderedAscending;
		if (a.identifier > b.identifier) return NSOrderedDescending;
		return NSOrderedSame;
	}];
}

static NSArray<RptqQueryTable *> *MADEDASortedTables(RptqQuery *query)
{
	NSArray<RptqQueryTable *> *tables = [query.hasQueryTables allObjects] ?: @[];
	return [tables sortedArrayUsingComparator:^NSComparisonResult(RptqQueryTable *a, RptqQueryTable *b) {
		if (a.identifier < b.identifier) return NSOrderedAscending;
		if (a.identifier > b.identifier) return NSOrderedDescending;
		return NSOrderedSame;
	}];
}

static NSArray<RptqQueryField *> *MADEDASortedFields(id collection)
{
	NSArray<RptqQueryField *> *fields = [collection isKindOfClass:[NSSet class]]
		? [(NSSet *)collection allObjects]
		: ([collection isKindOfClass:[NSArray class]] ? collection : @[]);
	return [fields sortedArrayUsingComparator:^NSComparisonResult(RptqQueryField *a, RptqQueryField *b) {
		if (a.identifier < b.identifier) return NSOrderedAscending;
		if (a.identifier > b.identifier) return NSOrderedDescending;
		return NSOrderedSame;
	}];
}

static NSArray<RptqQueryLinks *> *MADEDASortedLinks(RptqQuery *query)
{
	NSArray<RptqQueryLinks *> *links = [query.hasQueryLinks allObjects] ?: @[];
	return [links sortedArrayUsingComparator:^NSComparisonResult(RptqQueryLinks *a, RptqQueryLinks *b) {
		if (a.identifier < b.identifier) return NSOrderedAscending;
		if (a.identifier > b.identifier) return NSOrderedDescending;
		return NSOrderedSame;
	}];
}

static NSArray<RptqQueryPredicate *> *MADEDASortedPredicates(RptqQuery *query)
{
	NSArray<RptqQueryPredicate *> *predicates = [query.hasQueryPredicate allObjects] ?: @[];
	return [predicates sortedArrayUsingComparator:^NSComparisonResult(RptqQueryPredicate *a, RptqQueryPredicate *b) {
		if (a.identifier < b.identifier) return NSOrderedAscending;
		if (a.identifier > b.identifier) return NSOrderedDescending;
		return NSOrderedSame;
	}];
}

static NSArray<RptqQueryGroup *> *MADEDASortedGroups(RptqQuery *query)
{
	NSArray<RptqQueryGroup *> *groups = [query.hasQueryGroups allObjects] ?: @[];
	return [groups sortedArrayUsingComparator:^NSComparisonResult(RptqQueryGroup *a, RptqQueryGroup *b) {
		if (a.weight < b.weight) return NSOrderedAscending;
		if (a.weight > b.weight) return NSOrderedDescending;
		if (a.identifier < b.identifier) return NSOrderedAscending;
		if (a.identifier > b.identifier) return NSOrderedDescending;
		return NSOrderedSame;
	}];
}

static NSString *MADEDADriverTokenForType(MADDatabaseType type)
{
	switch (type) {
		case MADDatabaseTypeSqlite3: return @"sqlite3";
		case MADDatabaseTypeMySQL: return @"mysql";
		case MADDatabaseTypePostgres: return @"postgres";
		case MADDatabaseTypeTDS: return @"sqlserver";
		default: break;
	}
	return @"unknown";
}

static MADDatabaseType MADEDAEffectiveDriverTypeForDatabase(RptqDatabase *database)
{
	RptqDatabaseCredentals *credential = database.ownedByUser;
	NSString *driverID = credential.driverID;
	if (driverID.length > 0) {
		if ([driverID isEqualToString:[MADDatabaseConnection Identifier:MADDatabaseTypeSqlite3]]) {
			return MADDatabaseTypeSqlite3;
		}
		if ([driverID isEqualToString:[MADDatabaseConnection Identifier:MADDatabaseTypeMySQL]]) {
			return MADDatabaseTypeMySQL;
		}
		if ([driverID isEqualToString:[MADDatabaseConnection Identifier:MADDatabaseTypePostgres]]) {
			return MADDatabaseTypePostgres;
		}
		if ([driverID isEqualToString:[MADDatabaseConnection Identifier:MADDatabaseTypeTDS]]) {
			return MADDatabaseTypeTDS;
		}
	}
	return (MADDatabaseType)database.databaseDriverTypeEnum;
}

static NSString *MADEDADriverTokenForDatabase(RptqDatabase *database)
{
	MADDatabaseType type = MADEDAEffectiveDriverTypeForDatabase(database);
	NSString *token = MADEDADriverTokenForType(type);
	if (![token isEqualToString:@"unknown"]) return token;
	NSString *recorded = database.databaseDriverType ?: database.ownedByUser.driverID;
	NSString *canonical = [MADQLSourceDescriptor canonicalDriverTokenForToken:recorded];
	return canonical.length > 0 ? canonical : @"unknown";
}

static Class MADEDADriverClassForType(MADDatabaseType type)
{
	Class connectionDriver = [MADDatabaseDriverRegistry driverClassForType:type];
	if (connectionDriver == Nil) return Nil;
	Class databaseClass = Nil;
	if ([(id)connectionDriver respondsToSelector:@selector(databaseClass)]) {
		databaseClass = [(Class<MADDatabaseDriver>)connectionDriver databaseClass];
	}
	if (databaseClass != Nil && [(id)databaseClass respondsToSelector:@selector(newSafeIdentifier:)]) {
		return databaseClass;
	}
	if ([(id)connectionDriver respondsToSelector:@selector(newSafeIdentifier:)]) {
		return connectionDriver;
	}
	return Nil;
}

#pragma mark - Field/projection encoding

@protocol MADEDADriverQuoting <NSObject>
+ (NSString *)newSafeIdentifier:(NSString *)fieldOrTableName;
@end

static NSString * _Nullable MADEDAActiveFieldOrderingAlias(RptqQueryField *field, NSError **error)
{
	RptqQueryTable *table = field.inQueryTable;
	RptqQuery *query = table.inQuery;
	RptqDatabase *database = query.inDatabase;
	if (table == nil || query == nil || database == nil) {
		if (error) *error = MADEDAError(MADExecutionDefinitionErrorUnreadableDefinition, @"missing_query_table_owner",
			@"A classic query field has no query table or database.");
		return nil;
	}
	MADDatabaseType type = MADEDAEffectiveDriverTypeForDatabase(database);
	Class rawDriver = MADEDADriverClassForType(type);
	if (rawDriver == Nil || ![(id)rawDriver respondsToSelector:@selector(newSafeIdentifier:)]) {
		if (error) *error = MADEDAError(MADExecutionDefinitionErrorUnsupportedDocument, @"driver_identifier_unavailable",
			@"The driver for this document cannot provide deterministic identifier quoting.");
		return nil;
	}
	Class<MADEDADriverQuoting> driver = (Class<MADEDADriverQuoting>)rawDriver;
	NSString *tableAlias = [table queryAlias];
	NSString *fieldName = field.databaseSchemaField.name;
	if (tableAlias == nil || fieldName == nil) {
		if (error) *error = MADEDAError(MADExecutionDefinitionErrorUnreadableDefinition, @"missing_field_alias_component",
			@"A query field has no alias or schema field name.");
		return nil;
	}
	NSString *safeTable = [driver newSafeIdentifier:tableAlias] ?: @"";
	NSString *safeField = [driver newSafeIdentifier:fieldName] ?: @"";
	return [NSString stringWithFormat:@"%@.%@", safeTable, safeField];
}

static void MADEDAAppendSchemaField(NSMutableData *data, RptqDatabaseSchemaField * _Nullable schemaField)
{
	MADEDAAppendBool(data, schemaField != nil);
	if (schemaField == nil) return;
	MADEDAAppendInt64(data, schemaField.identifier);
	MADEDAAppendString(data, schemaField.name);
	MADEDAAppendInt64(data, schemaField.dataType);
	MADEDAAppendInt64(data, schemaField.dataTypeNative);
	MADEDAAppendInt64(data, schemaField.decimals);
	MADEDAAppendInt64(data, schemaField.width);
	MADEDAAppendBool(data, schemaField.primaryKey);
	BOOL hasTable = schemaField.inTable != nil;
	MADEDAAppendOptionalInt64(data, hasTable, hasTable ? schemaField.inTable.identifier : 0);
}

static void MADEDAAppendFieldIdentity(NSMutableData *data, RptqQueryField *field)
{
	MADEDAAppendInt64(data, field.identifier);
	MADEDAAppendInt64(data, field.outputIndex);
	MADEDAAppendString(data, field.outputKey);
	RptqQueryTable *table = field.inQueryTable;
	MADEDAAppendInt64(data, table.identifier);
	MADEDAAppendString(data, table.alias);
	BOOL hasUpstream = table.upstreamQuery != nil;
	MADEDAAppendOptionalInt64(data, hasUpstream, hasUpstream ? table.upstreamQuery.identifier : 0);
	MADEDAAppendSchemaField(data, field.databaseSchemaField);
}

static void MADEDAAppendOptionalField(NSMutableData *data, RptqQueryField * _Nullable field)
{
	MADEDAAppendBool(data, field != nil);
	if (field != nil) MADEDAAppendFieldIdentity(data, field);
}

static NSArray<RptqQueryField *> * _Nullable MADEDAOrderedActiveFields(RptqStoreContext *context,
																	 RptqQuery *query,
																	 NSSet<RptqQueryField *> * _Nullable requiredFields,
																	 NSError **error)
{
	MADQueryActiveQueryFields *active = [[MADQueryActiveQueryFields alloc] initWithContext:context
																				 query:query
																		  requiredFields:requiredFields];
	NSSet<RptqQueryField *> *collected = active.queryFields ?: [NSSet set];
	NSMutableArray<RptqQueryField *> *entries = [NSMutableArray arrayWithCapacity:collected.count];
	for (RptqQueryField *field in collected) {
		NSString *alias = MADEDAActiveFieldOrderingAlias(field, error);
		if (alias == nil) return nil;
		[entries addObject:@[ alias, @(field.identifier), field ]];
	}
	[entries sortUsingComparator:^NSComparisonResult(NSArray *left, NSArray *right) {
		NSComparisonResult ordered = MADEDACompareUTF8Strings(left[0], right[0]);
		if (ordered != NSOrderedSame) return ordered;
		int64_t l = [left[1] longLongValue];
		int64_t r = [right[1] longLongValue];
		if (l < r) return NSOrderedAscending;
		if (l > r) return NSOrderedDescending;
		return NSOrderedSame;
	}];
	NSMutableArray<RptqQueryField *> *ordered = [NSMutableArray arrayWithCapacity:entries.count];
	for (NSArray *entry in entries) [ordered addObject:entry[2]];
	return [ordered copy];
}

static BOOL MADEDAAppendDatabaseConfig(NSMutableData *data, RptqDatabase *database)
{
	MADEDAAppendInt64(data, database.identifier);
	MADEDAAppendString(data, database.databaseDriverType);
	MADEDAAppendInt64(data, database.databaseDriverTypeEnum);
	RptqDatabaseCredentals *credential = database.ownedByUser;
	MADEDAAppendBool(data, credential != nil);
	if (credential != nil) {
		MADEDAAppendInt64(data, credential.identifier);
		MADEDAAppendString(data, credential.driverID);
		MADEDAAppendString(data, credential.dbname);
		MADEDAAppendString(data, credential.host);
		MADEDAAppendInt64(data, credential.port);
		MADEDAAppendString(data, credential.server);
		MADEDAAppendString(data, credential.domain);
		MADEDAAppendString(data, credential.url);
	}
	return YES;
}

static BOOL MADEDAIsComposingQuery(RptqQuery *query)
{
	for (RptqQueryTable *table in query.hasQueryTables) {
		if (table.upstreamQuery != nil) return YES;
	}
	return NO;
}

static BOOL MADEDAAppendQueryProjection(NSMutableData *data,
										RptqStoreContext *context,
										RptqQuery *query,
										NSSet<RptqQueryField *> * _Nullable leafRequiredFields,
										BOOL composed,
										NSError **error)
{
	MADEDAAppendInt64(data, query.identifier);
	// The refresh planner resolves a leaf's connection through query.inDatabase.
	// Record the stable owning database identifier so rebinding a reachable query
	// to another stored database (with identical schema and source inventory)
	// cannot keep the same execution-definition identity.
	RptqDatabase *owningDatabase = query.inDatabase;
	MADEDAAppendOptionalInt64(data, owningDatabase != nil, owningDatabase != nil ? owningDatabase.identifier : 0);
	MADEDAAppendString(data, query.name);
	MADEDAAppendBool(data, query.override);
	MADEDAAppendString(data, query.sqlSourceText);
	MADEDAAppendString(data, query.overrideText);

	NSArray<RptqQueryTable *> *tables = MADEDASortedTables(query);
	MADEDAAppendSequenceHeader(data, tables.count);
	for (RptqQueryTable *table in tables) {
		MADEDAAppendInt64(data, table.identifier);
		MADEDAAppendString(data, table.alias);
		MADEDAAppendInt64(data, table.dropIndex);
		MADEDAAppendInt64(data, table.databaseSchemaTable.identifier);
		MADEDAAppendString(data, table.databaseSchemaTable.name);
		BOOL hasUpstream = table.upstreamQuery != nil;
		MADEDAAppendOptionalInt64(data, hasUpstream, hasUpstream ? table.upstreamQuery.identifier : 0);
		NSArray<RptqQueryField *> *fields = MADEDASortedFields(table.hasQueryFields);
		MADEDAAppendSequenceHeader(data, fields.count);
		for (RptqQueryField *field in fields) MADEDAAppendFieldIdentity(data, field);
	}

	NSArray<RptqQueryLinks *> *links = MADEDASortedLinks(query);
	MADEDAAppendSequenceHeader(data, links.count);
	for (RptqQueryLinks *link in links) {
		MADEDAAppendInt64(data, link.identifier);
		MADEDAAppendInt64(data, link.type);
		MADEDAAppendString(data, link.fieldLeftID);
		MADEDAAppendString(data, link.fieldRightID);
		MADEDAAppendString(data, link.tableLeftID);
		MADEDAAppendString(data, link.tableRightID);
		MADEDAAppendOptionalField(data, link.hasLeftField);
		MADEDAAppendOptionalField(data, link.hasRightField);
	}

	NSArray<RptqQueryPredicate *> *predicates = MADEDASortedPredicates(query);
	MADEDAAppendSequenceHeader(data, predicates.count);
	for (RptqQueryPredicate *predicate in predicates) {
		MADEDAAppendInt64(data, predicate.identifier);
		MADEDAAppendInt64(data, predicate.comparson);
		MADEDAAppendString(data, predicate.leftFieldID);
		MADEDAAppendString(data, predicate.rigthFieldID);
		MADEDAAppendOptionalField(data, predicate.hasLeftField);
		MADEDAAppendOptionalField(data, predicate.hasRightField);
	}

	NSArray<RptqQueryGroup *> *groups = MADEDASortedGroups(query);
	MADEDAAppendSequenceHeader(data, groups.count);
	for (RptqQueryGroup *group in groups) {
		MADEDAAppendInt64(data, group.identifier);
		MADEDAAppendInt64(data, group.sort);
		MADEDAAppendInt64(data, group.weight);
		MADEDAAppendOptionalField(data, group.hasField);
	}

	RptqQuerySort *sort = query.hasQuerySort;
	MADEDAAppendBool(data, sort != nil);
	if (sort != nil) {
		MADEDAAppendInt64(data, sort.identifier);
		MADEDAAppendBool(data, sort.ascending);
		MADEDAAppendOptionalField(data, sort.hasField);
	}

	NSArray<RptqQueryField *> *projection = nil;
	if (composed && MADEDAIsComposingQuery(query)) {
		NSError *outputError = nil;
		projection = [query orderedOutputFieldsWithError:&outputError];
		if (projection == nil) {
			if (error) *error = outputError ?: MADEDAError(MADExecutionDefinitionErrorUnreadableDefinition, @"unreadable_output_projection",
				@"A composing query has no readable ordered output projection.");
			return NO;
		}
		NSMutableSet<NSNumber *> *indices = [NSMutableSet setWithCapacity:projection.count];
		for (RptqQueryField *field in projection) {
			NSNumber *index = @(field.outputIndex);
			if ([indices containsObject:index]) {
				if (error) *error = MADEDAError(MADExecutionDefinitionErrorAmbiguousDefinition, @"duplicate_output_index",
					@"A composing query has two output fields with the same output index.");
				return NO;
			}
			[indices addObject:index];
		}
	} else {
		projection = MADEDAOrderedActiveFields(context, query, leafRequiredFields, error);
		if (projection == nil) return NO;
	}
	MADEDAAppendSequenceHeader(data, projection.count);
	for (RptqQueryField *field in projection) MADEDAAppendFieldIdentity(data, field);
	return YES;
}

static NSArray<NSString *> *MADEDASortedNodeIdentifiers(NSArray<RptqQuery *> *queries, RptqQuery *root, BOOL excludeRoot)
{
	NSMutableArray<RptqQuery *> *filtered = [NSMutableArray array];
	for (RptqQuery *query in queries) {
		if (excludeRoot && root != nil && query.identifier == root.identifier) continue;
		[filtered addObject:query];
	}
	[filtered sortUsingComparator:^NSComparisonResult(RptqQuery *a, RptqQuery *b) {
		if (a.identifier < b.identifier) return NSOrderedAscending;
		if (a.identifier > b.identifier) return NSOrderedDescending;
		return NSOrderedSame;
	}];
	NSMutableArray<NSString *> *tokens = [NSMutableArray arrayWithCapacity:filtered.count];
	for (RptqQuery *query in filtered) {
		[tokens addObject:[NSString stringWithFormat:@"%lld", (long long)query.identifier]];
	}
	return [tokens copy];
}

static BOOL MADEDAAppendParameterDeclarations(NSMutableData *data, NSArray<MADQLParameterDeclaration *> *declarations)
{
	MADEDAAppendSequenceHeader(data, declarations.count);
	for (MADQLParameterDeclaration *declaration in declarations) {
		MADEDAAppendString(data, declaration.name.text);
		MADEDAAppendInt64(data, (int64_t)declaration.typeKind);
		MADEDAAppendInt64(data, (int64_t)declaration.precision);
		MADEDAAppendInt64(data, (int64_t)declaration.scale);
		MADEDAAppendBool(data, declaration.nullable);
	}
	return YES;
}

#pragma mark - Snapshots

@interface MADExecutionSourceFact ()
@property (nonatomic, readwrite, copy) NSString *driverToken;
@property (nonatomic, readwrite, copy) NSString *descriptorDigest;
@property (nonatomic, readwrite, strong) NSData *canonicalDescriptorData;
- (instancetype)initWithDriverToken:(NSString *)driverToken data:(NSData *)data;
@end

@implementation MADExecutionSourceFact
- (instancetype)initWithDriverToken:(NSString *)driverToken data:(NSData *)data
{
	if (self = [super init]) {
		_driverToken = [driverToken copy] ?: @"unknown";
		_canonicalDescriptorData = [data copy] ?: [NSData data];
		_descriptorDigest = MADEDASHA256Hex(_canonicalDescriptorData);
	}
	return self;
}
@end

@interface MADExecutionDefinitionSnapshot ()
@property (nonatomic, readwrite, copy) NSString *scheme;
@property (nonatomic, readwrite, copy) NSString *digest;
@property (nonatomic, readwrite, copy) NSString *modeToken;
@property (nonatomic, readwrite, copy) NSArray<NSString *> *requiredNodeIdentifiers;
@property (nonatomic, readwrite) BOOL parameterDeclared;
@property (nonatomic, readwrite, copy) NSString *parameterDeclarationDigest;
- (instancetype)initWithDigest:(NSString *)digest
					 modeToken:(NSString *)modeToken
		requiredNodeIdentifiers:(NSArray<NSString *> *)required
			 parameterDeclared:(BOOL)declared
	 parameterDeclarationDigest:(NSString *)declarationDigest;
@end

@implementation MADExecutionDefinitionSnapshot
- (instancetype)initWithDigest:(NSString *)digest
					 modeToken:(NSString *)modeToken
		requiredNodeIdentifiers:(NSArray<NSString *> *)required
			 parameterDeclared:(BOOL)declared
	 parameterDeclarationDigest:(NSString *)declarationDigest
{
	if (self = [super init]) {
		_scheme = [MADExecutionDefinitionScheme copy];
		_digest = [digest copy];
		_modeToken = [modeToken copy];
		_requiredNodeIdentifiers = [required copy] ?: @[];
		_parameterDeclared = declared;
		_parameterDeclarationDigest = [declarationDigest copy];
	}
	return self;
}
- (BOOL)isCompatibleWithSnapshot:(MADExecutionDefinitionSnapshot *)other
{
	return other != nil && [self.scheme isEqualToString:other.scheme] && [self.digest isEqualToString:other.digest];
}
+ (nullable instancetype)snapshotForDocument:(id<MADDocumentDataProtocol>)document error:(NSError **)error
{
	if (document == nil) {
		if (error) *error = MADEDAError(MADExecutionDefinitionErrorInvalidInput, @"missing_document",
			@"A document is required to capture an execution definition.");
		return nil;
	}
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = document.activeDocumentModel;
	if (context == nil || model == nil) {
		if (error) *error = MADEDAError(MADExecutionDefinitionErrorUnreadableDefinition, @"missing_model",
			@"The document model could not be read.");
		return nil;
	}
	MADStore *store = context.store;
	BOOL isMADQL = store != nil && store.isMADQLStore;
	NSMutableData *data = [NSMutableData data];
	const char *header = "MAD-EXECUTION-DEFINITION-V1\n";
	[data appendBytes:header length:strlen(header)];

	NSString *modeToken = nil;
	NSArray<MADQLParameterDeclaration *> *declarations = @[];
	NSArray<NSString *> *requiredNodes = @[];
	int64_t effectiveLimit = 0;
	MADQLDocumentStoredProgram *program = nil;
	RptqQuery *rootQuery = nil;
	NSArray<RptqQuery *> *reachableQueries = nil;
	NSDictionary<NSNumber *, NSSet<RptqQueryField *> *> *leafRequiredFields = nil;
	BOOL composed = NO;

	if (isMADQL) {
		modeToken = @"madql";
		program = [MADQLDocumentPersistence readProgramFromStore:store error:error];
		if (program == nil) {
			if (error && *error == nil) *error = MADEDAError(MADExecutionDefinitionErrorUnreadableDefinition, @"unreadable_madql_program",
				@"The document's stored MADQL definition could not be read.");
			return nil;
		}
		declarations = program.parameters ?: @[];
	} else if (model.rootQuery != nil) {
		modeToken = @"composed";
		composed = YES;
		rootQuery = model.rootQuery;
		NSError *graphError = nil;
		if (![model validateCompositionGraphWithError:&graphError]) {
			if (error) *error = graphError ?: MADEDAError(MADExecutionDefinitionErrorUnreadableDefinition, @"invalid_composition_graph",
				@"The composition graph is not valid.");
			return nil;
		}
		NSMutableDictionary<NSNumber *, RptqQuery *> *visited = [NSMutableDictionary dictionary];
		NSMutableArray<RptqQuery *> *stack = [NSMutableArray arrayWithObject:rootQuery];
		while (stack.count > 0) {
			RptqQuery *node = stack.lastObject;
			[stack removeLastObject];
			if (visited[@(node.identifier)] != nil) continue;
			visited[@(node.identifier)] = node;
			for (RptqQueryTable *table in node.hasQueryTables) {
				if (table.upstreamQuery != nil) [stack addObject:table.upstreamQuery];
			}
		}
		reachableQueries = [[visited allValues] sortedArrayUsingComparator:^NSComparisonResult(RptqQuery *a, RptqQuery *b) {
			if (a.identifier < b.identifier) return NSOrderedAscending;
			if (a.identifier > b.identifier) return NSOrderedDescending;
			return NSOrderedSame;
		}];
		requiredNodes = MADEDASortedNodeIdentifiers(reachableQueries, rootQuery, YES);

		// Required leaf fields, mirroring MADOperationRefreshComposed's planning.
		NSMutableDictionary<NSNumber *, NSMutableSet<NSNumber *> *> *requiredSchemaIds = [NSMutableDictionary dictionary];
		void (^requireField)(RptqQueryField *) = ^(RptqQueryField *field) {
			if (field == nil) return;
			RptqQuery *upstream = field.inQueryTable.upstreamQuery;
			if (upstream == nil || field.databaseSchemaField == nil) return;
			NSNumber *childKey = @(upstream.identifier);
			NSMutableSet<NSNumber *> *ids = requiredSchemaIds[childKey];
			if (ids == nil) { ids = [NSMutableSet set]; requiredSchemaIds[childKey] = ids; }
			[ids addObject:@(field.databaseSchemaField.identifier)];
		};
		for (RptqQuery *node in reachableQueries) {
			if (!MADEDAIsComposingQuery(node)) continue;
			NSError *outputError = nil;
			NSArray<RptqQueryField *> *outputs = [node orderedOutputFieldsWithError:&outputError];
			if (outputs == nil) {
				if (error) *error = outputError ?: MADEDAError(MADExecutionDefinitionErrorUnreadableDefinition, @"unreadable_output_projection",
					@"A composing query has no readable ordered output projection.");
				return nil;
			}
			for (RptqQueryField *output in outputs) requireField(output);
			for (RptqQueryLinks *link in node.hasQueryLinks) {
				requireField(link.hasLeftField);
				requireField(link.hasRightField);
			}
			for (RptqQueryPredicate *predicate in node.hasQueryPredicate) {
				requireField(predicate.hasLeftField);
				requireField(predicate.hasRightField);
			}
		}
		NSMutableDictionary<NSNumber *, NSSet<RptqQueryField *> *> *leafFields = [NSMutableDictionary dictionary];
		for (RptqQuery *node in reachableQueries) {
			if (MADEDAIsComposingQuery(node)) continue;
			NSSet<NSNumber *> *ids = requiredSchemaIds[@(node.identifier)];
			if (ids.count == 0) continue;
			NSMutableSet<RptqQueryField *> *required = [NSMutableSet set];
			for (RptqQueryTable *table in node.hasQueryTables) {
				for (RptqQueryField *field in table.hasQueryFields) {
					if (field.databaseSchemaField != nil && [ids containsObject:@(field.databaseSchemaField.identifier)]) {
						[required addObject:field];
					}
				}
			}
			if (required.count > 0) leafFields[@(node.identifier)] = [required copy];
		}
		leafRequiredFields = [leafFields copy];
	} else {
		modeToken = @"classic";
		NSArray<RptqDatabase *> *databases = MADEDASortedDatabases(model);
		if (databases.count == 0) {
			if (error) *error = MADEDAError(MADExecutionDefinitionErrorUnsupportedDocument, @"missing_database",
				@"The document has no database definition.");
			return nil;
		}
		if (databases.count > 1) {
			if (error) *error = MADEDAError(MADExecutionDefinitionErrorAmbiguousDefinition, @"ambiguous_default_database",
				@"A classic document with more than one database has no deterministic default query selection.");
			return nil;
		}
		RptqDatabase *database = databases.firstObject;
		if (database.hasQueries.count != 1) {
			if (error) *error = MADEDAError(MADExecutionDefinitionErrorAmbiguousDefinition,
				(database.hasQueries.count == 0) ? @"missing_query" : @"ambiguous_default_query",
				@"A classic document must have exactly one query for a deterministic projection.");
			return nil;
		}
		rootQuery = database.defaultQuery;
		if (rootQuery == nil) {
			if (error) *error = MADEDAError(MADExecutionDefinitionErrorUnsupportedDocument, @"missing_query",
				@"The document has no query definition.");
			return nil;
		}
		reachableQueries = @[ rootQuery ];
		effectiveLimit = document.limitResultsDesignMode ? 50 : 0;
	}
	if (modeToken == nil) return nil;

	MADEDAAppendString(data, modeToken);
	MADEDAAppendBool(data, declarations.count > 0);
	MADEDAAppendParameterDeclarations(data, declarations);
	MADEDAAppendInt64(data, effectiveLimit);

	if (isMADQL) {
		MADEDAAppendString(data, program.definitionDigest);
		MADEDAAppendString(data, program.rootNodeID);
		NSArray<MADQLDocumentSource *> *sources = [program.sources sortedArrayUsingComparator:^NSComparisonResult(MADQLDocumentSource *a, MADQLDocumentSource *b) {
			if (a.ordinal < b.ordinal) return NSOrderedAscending;
			if (a.ordinal > b.ordinal) return NSOrderedDescending;
			return MADEDACompareUTF8Strings(a.logicalName, b.logicalName);
		}] ?: @[];
		MADEDAAppendSequenceHeader(data, sources.count);
		for (MADQLDocumentSource *source in sources) {
			MADEDAAppendString(data, source.logicalName);
			MADEDAAppendInt64(data, (int64_t)source.ordinal);
			MADEDAAppendString(data, source.driverToken);
			MADEDAAppendString(data, source.driverIdentifier);
			MADEDAAppendInt64(data, source.databaseDriverTypeEnum);
			MADEDAAppendString(data, source.host);
			MADEDAAppendInt64(data, source.port);
			MADEDAAppendString(data, source.databaseName);
			MADEDAAppendString(data, source.instance);
			MADEDAAppendString(data, source.filePath);
			MADEDAAppendString(data, source.server);
			MADEDAAppendString(data, source.connectionKey);
		}
	} else {
		NSArray<RptqDatabase *> *databases = MADEDASortedDatabases(model);
		MADEDAAppendSequenceHeader(data, databases.count);
		for (RptqDatabase *database in databases) MADEDAAppendDatabaseConfig(data, database);
		MADEDAAppendInt64(data, rootQuery.identifier);
		MADEDAAppendSequenceHeader(data, reachableQueries.count);
		for (RptqQuery *query in reachableQueries) {
			NSSet<RptqQueryField *> *required = leafRequiredFields[@(query.identifier)];
			if (!MADEDAAppendQueryProjection(data, context, query, required, composed, error)) return nil;
		}
	}

	NSString *digest = MADEDASHA256Hex(data);
	NSString *declarationDigest = MADPublicationParameterDeclarationDigest(declarations);
	return [[self alloc] initWithDigest:digest
							  modeToken:modeToken
				 requiredNodeIdentifiers:requiredNodes
					  parameterDeclared:(declarations.count > 0)
			  parameterDeclarationDigest:declarationDigest];
}
@end

@interface MADExecutionSourceContextSnapshot ()
@property (nonatomic, readwrite, copy) NSString *scheme;
@property (nonatomic, readwrite, copy) NSString *digest;
@property (nonatomic, readwrite, copy) NSArray<MADExecutionSourceFact *> *sourceFacts;
@property (nonatomic, readwrite) BOOL observedSessionConnectionOverride;
- (instancetype)initWithDigest:(NSString *)digest
				   sourceFacts:(NSArray<MADExecutionSourceFact *> *)facts
	observedSessionOverride:(BOOL)observed;
@end

@implementation MADExecutionSourceContextSnapshot
- (instancetype)initWithDigest:(NSString *)digest
				   sourceFacts:(NSArray<MADExecutionSourceFact *> *)facts
	 observedSessionOverride:(BOOL)observed
{
	if (self = [super init]) {
		_scheme = [MADExecutionSourceContextScheme copy];
		_digest = [digest copy];
		_sourceFacts = [facts copy] ?: @[];
		_observedSessionConnectionOverride = observed;
	}
	return self;
}

/// Canonical spelling for a resolved local SQLite path.  Equivalent Windows
/// path separators and drive-letter case identify the same local source and
/// must not change the source-context digest or opaque source identity.
static NSString * _Nullable MADEDACanonicalLocalPath(NSString * _Nullable path)
{
	if (path == nil) return nil;
	NSString *standardized = path.stringByStandardizingPath;
#if defined(_WIN32)
	standardized = [standardized stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
	if (standardized.length >= 2 && [standardized characterAtIndex:1] == ':') {
		unichar drive = [standardized characterAtIndex:0];
		if (drive >= 'a' && drive <= 'z') {
			unichar upper = (unichar)(drive - 'a' + 'A');
			standardized = [[NSString stringWithCharacters:&upper length:1]
				stringByAppendingString:[standardized substringFromIndex:1]];
		}
	}
#endif
	return standardized;
}

static NSData * _Nullable MADEDACanonicalClassicSourceData(RptqDatabase *database, NSURL * _Nullable documentURL)
{
	RptqDatabaseCredentals *credential = database.ownedByUser;
	NSString *driverToken = MADEDADriverTokenForDatabase(database);
	NSString *resolvedSQLite = nil;
	if ([driverToken isEqualToString:@"sqlite3"]) {
		if (documentURL == nil) return nil;
		NSURL *resolved = [MADDatabaseConnectionSqlite3
			resolvedDatabaseURLForCredentials:(NSObject<MADConnectionsPropertiesProtocol> * _Nullable)credential
								  documentURL:documentURL];
		resolvedSQLite = resolved.isFileURL ? MADEDACanonicalLocalPath(resolved.path) : resolved.path;
	}
	NSMutableData *data = [NSMutableData data];
	MADEDAAppendString(data, @"classic-database");
	MADEDAAppendInt64(data, database.identifier);
	MADEDAAppendString(data, driverToken);
	MADEDAAppendString(data, database.databaseDriverType);
	MADEDAAppendInt64(data, database.databaseDriverTypeEnum);
	MADEDAAppendString(data, credential.driverID);
	MADEDAAppendString(data, credential.dbname);
	MADEDAAppendString(data, credential.host);
	MADEDAAppendInt64(data, credential.port);
	MADEDAAppendString(data, credential.server);
	MADEDAAppendString(data, credential.domain);
	MADEDAAppendString(data, credential.url);
	MADEDAAppendString(data, resolvedSQLite);
	return [data copy];
}

static NSData * _Nullable MADEDACanonicalMADQLSourceData(MADQLDocumentSource *source,
														MADQLSourceDescriptor *descriptor)
{
	NSMutableData *data = [NSMutableData data];
	MADEDAAppendString(data, @"madql-source");
	MADEDAAppendString(data, source.logicalName);
	MADEDAAppendInt64(data, (int64_t)source.ordinal);
	MADEDAAppendString(data, descriptor.driverToken ?: @"unknown");
	MADEDAAppendString(data, source.driverIdentifier);
	MADEDAAppendInt64(data, source.databaseDriverTypeEnum);
	MADEDAAppendInt64(data, source.databaseIdentifier);
	MADEDAAppendString(data, descriptor.host);
	MADEDAAppendInt64(data, descriptor.port);
	MADEDAAppendString(data, descriptor.database);
	MADEDAAppendString(data, descriptor.instance);
	MADEDAAppendString(data, MADEDACanonicalLocalPath(descriptor.filePath));
	MADEDAAppendString(data, source.server);
	MADEDAAppendString(data, descriptor.transportMode);
	MADEDAAppendString(data, descriptor.transportServerName);
	MADEDAAppendString(data, descriptor.transportTrustPolicy);
	MADEDAAppendString(data, descriptor.transportCAPath);
	MADEDAAppendString(data, descriptor.transportCAAnchorSha256);
	return [data copy];
}

+ (nullable instancetype)snapshotForDocument:(id<MADDocumentDataProtocol>)document
								 documentURL:(NSURL *)documentURL
									   error:(NSError **)error
{
	if (document == nil) {
		if (error) *error = MADEDAError(MADExecutionDefinitionErrorInvalidInput, @"missing_document",
			@"A document is required to observe effective source resolution.");
		return nil;
	}
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = document.activeDocumentModel;
	MADStore *store = context.store;
	if (context == nil || model == nil || store == nil) {
		if (error) *error = MADEDAError(MADExecutionDefinitionErrorUnreadableDefinition, @"missing_model",
			@"The document model could not be read.");
		return nil;
	}
	NSMutableArray<MADExecutionSourceFact *> *facts = [NSMutableArray array];
	BOOL isMADQL = store.isMADQLStore;
	if (isMADQL) {
		if (documentURL == nil) {
			if (error) *error = MADEDAError(MADExecutionDefinitionErrorDocumentURLRequired, @"document_url_required",
				@"A document URL is required to observe MADQL source resolution.");
			return nil;
		}
		MADQLDocumentStoredProgram *program = [MADQLDocumentPersistence readProgramFromStore:store error:error];
		if (program == nil) {
			if (error && *error == nil) *error = MADEDAError(MADExecutionDefinitionErrorUnreadableDefinition, @"unreadable_madql_program",
				@"The document's stored MADQL definition could not be read.");
			return nil;
		}
		NSError *descriptorError = nil;
		NSDictionary<NSString *, MADQLSourceDescriptor *> *descriptors =
			[MADQLDocumentAuthoring sourceDescriptorsForModel:model
													 sources:program.sources
												 documentURL:documentURL
													   error:&descriptorError];
		if (descriptors == nil) {
			if (error) *error = descriptorError ?: MADEDAError(MADExecutionDefinitionErrorUnreadableDefinition, @"unreadable_sources",
				@"The document's source descriptors could not be resolved.");
			return nil;
		}
		NSArray<MADQLDocumentSource *> *sources = [program.sources sortedArrayUsingComparator:^NSComparisonResult(MADQLDocumentSource *a, MADQLDocumentSource *b) {
			if (a.ordinal < b.ordinal) return NSOrderedAscending;
			if (a.ordinal > b.ordinal) return NSOrderedDescending;
			return MADEDACompareUTF8Strings(a.logicalName, b.logicalName);
		}] ?: @[];
		for (MADQLDocumentSource *source in sources) {
			MADQLSourceDescriptor *descriptor = descriptors[source.logicalName];
			if (descriptor == nil) {
				if (error) *error = MADEDAError(MADExecutionDefinitionErrorUnreadableDefinition, @"missing_source_descriptor",
					@"A MADQL source has no resolved descriptor.");
				return nil;
			}
			NSData *canonical = MADEDACanonicalMADQLSourceData(source, descriptor);
			[facts addObject:[[MADExecutionSourceFact alloc] initWithDriverToken:(descriptor.driverToken ?: @"unknown")
																		   data:canonical]];
		}
	} else {
		BOOL hasSQLite = NO;
		for (RptqDatabase *database in MADEDASortedDatabases(model)) {
			if (MADEDAEffectiveDriverTypeForDatabase(database) == MADDatabaseTypeSqlite3) {
				hasSQLite = YES;
				break;
			}
		}
		if (hasSQLite && documentURL == nil) {
			if (error) *error = MADEDAError(MADExecutionDefinitionErrorDocumentURLRequired, @"document_url_required",
				@"A document URL is required to resolve relative SQLite sources.");
			return nil;
		}
		for (RptqDatabase *database in MADEDASortedDatabases(model)) {
			NSData *canonical = MADEDACanonicalClassicSourceData(database, documentURL);
			if (canonical == nil) {
				if (error) *error = MADEDAError(MADExecutionDefinitionErrorDocumentURLRequired, @"source_resolution_unavailable",
					@"A SQLite source could not be resolved against the document location.");
				return nil;
			}
			[facts addObject:[[MADExecutionSourceFact alloc] initWithDriverToken:MADEDADriverTokenForDatabase(database)
																		   data:canonical]];
		}
	}

	BOOL sessionOverride = NO;
	if ([document conformsToProtocol:@protocol(MADDocumentSessionConnectionConfiguration)]) {
		sessionOverride = [(id<MADDocumentSessionConnectionConfiguration>)document hasSessionConnectionOverrides];
	}
	NSMutableData *snapshot = [NSMutableData data];
	const char *header = "MAD-EXECUTION-SOURCE-CONTEXT-V1\n";
	[snapshot appendBytes:header length:strlen(header)];
	uint8_t sequenceTag = 0x30;
	[snapshot appendBytes:&sequenceTag length:1];
	MADEDAAppendU64(snapshot, (uint64_t)facts.count);
	for (MADExecutionSourceFact *fact in facts) {
		uint8_t lengthTag = 0x50;
		[snapshot appendBytes:&lengthTag length:1];
		MADEDAAppendU64(snapshot, (uint64_t)fact.canonicalDescriptorData.length);
		[snapshot appendBytes:fact.canonicalDescriptorData.bytes length:fact.canonicalDescriptorData.length];
	}
	MADEDAAppendBool(snapshot, sessionOverride);
	NSMutableArray<NSNumber *> *queryIdentifiers = [NSMutableArray arrayWithObject:@(0)];
	for (RptqQuery *query in [context objectsForEntity:@"RptqQuery"]) {
		[queryIdentifiers addObject:@(query.identifier)];
	}
	NSArray<NSNumber *> *sortedIdentifiers = [[[NSSet setWithArray:queryIdentifiers] allObjects]
		sortedArrayUsingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) { return [a compare:b]; }];
	NSMutableArray<NSArray *> *transportEntries = [NSMutableArray array];
	if ([document conformsToProtocol:@protocol(MADDocumentTransportConfiguration)]) {
		id<MADDocumentTransportConfiguration> transport = (id<MADDocumentTransportConfiguration>)document;
		for (NSNumber *identifier in sortedIdentifiers) {
			NSDictionary *configuration = [transport transportConfigurationForQueryIdentifier:identifier.longLongValue];
			if (configuration.count > 0) [transportEntries addObject:@[ identifier, configuration ]];
		}
	}
	MADEDAAppendSequenceHeader(snapshot, transportEntries.count);
	for (NSArray *entry in transportEntries) {
		MADEDAAppendInt64(snapshot, [entry[0] longLongValue]);
		if (!MADEDAAppendValue(snapshot, entry[1], error)) return nil;
	}
	NSString *digest = MADEDASHA256Hex(snapshot);
	return [[self alloc] initWithDigest:digest sourceFacts:[facts copy] observedSessionOverride:sessionOverride];
}
@end

#pragma mark - Compatibility results

@interface MADExecutionCompatibilityResult ()
@property (nonatomic, readwrite) MADExecutionCompatibilityOutcome outcome;
@property (nonatomic, readwrite, copy, nullable) NSString *categoryToken;
@property (nonatomic, readwrite, copy, nullable) NSString *reasonToken;
@property (nonatomic, readwrite, copy) NSArray<NSString *> *warnings;
@property (nonatomic, readwrite) BOOL compatible;
- (instancetype)initWithOutcome:(MADExecutionCompatibilityOutcome)outcome
				  categoryToken:(nullable NSString *)category
						 reason:(nullable NSString *)reason
					   warnings:(NSArray<NSString *> *)warnings;
@end

@implementation MADExecutionCompatibilityResult
- (instancetype)initWithOutcome:(MADExecutionCompatibilityOutcome)outcome
				  categoryToken:(NSString *)category
						 reason:(NSString *)reason
					   warnings:(NSArray<NSString *> *)warnings
{
	if (self = [super init]) {
		_outcome = outcome;
		_categoryToken = [category copy];
		_reasonToken = [reason copy];
		_warnings = [warnings copy] ?: @[];
		_compatible = (outcome == MADExecutionCompatibilityOutcomeCompatible ||
					   outcome == MADExecutionCompatibilityOutcomeCompatibleRevisionDifference);
	}
	return self;
}
@end

@implementation MADExecutionCompatibility

+ (MADExecutionCompatibilityResult *)evaluateCapturedDefinition:(MADExecutionDefinitionSnapshot *)captured
											  currentDefinition:(MADExecutionDefinitionSnapshot *)current
										currentDocumentRevision:(NSString *)currentRevision
									   capturedDocumentRevision:(NSString *)capturedRevision
{
	if (captured == nil || current == nil ||
		![captured.scheme isEqualToString:current.scheme]) {
		return [[MADExecutionCompatibilityResult alloc]
			initWithOutcome:MADExecutionCompatibilityOutcomeEvidenceUnavailable
			  categoryToken:nil
					 reason:@"execution_definition_evidence_unavailable"
				   warnings:@[]];
	}
	if (![captured.digest isEqualToString:current.digest]) {
		return [[MADExecutionCompatibilityResult alloc]
			initWithOutcome:MADExecutionCompatibilityOutcomeDefinitionIncompatible
			  categoryToken:@"definition_incompatible"
					 reason:@"execution_definition_mismatch"
				   warnings:@[]];
	}
	NSArray<NSString *> *warnings = @[];
	if (capturedRevision.length > 0 && currentRevision.length > 0 &&
		![capturedRevision isEqualToString:currentRevision]) {
		warnings = @[ @"presentation_only_revision_difference" ];
		return [[MADExecutionCompatibilityResult alloc]
			initWithOutcome:MADExecutionCompatibilityOutcomeCompatibleRevisionDifference
			  categoryToken:nil
					 reason:nil
				   warnings:warnings];
	}
	return [[MADExecutionCompatibilityResult alloc]
		initWithOutcome:MADExecutionCompatibilityOutcomeCompatible
		  categoryToken:nil
				 reason:nil
			   warnings:warnings];
}

+ (MADExecutionCompatibilityResult *)evaluateCapturedSourceContext:(MADExecutionSourceContextSnapshot *)captured
												currentSourceContext:(MADExecutionSourceContextSnapshot *)current
{
	if (captured == nil || current == nil ||
		![captured.scheme isEqualToString:current.scheme]) {
		return [[MADExecutionCompatibilityResult alloc]
			initWithOutcome:MADExecutionCompatibilityOutcomeEvidenceUnavailable
			  categoryToken:nil
					 reason:@"source_context_evidence_unavailable"
				   warnings:@[]];
	}
	// A session-only connection override replaces the effective endpoint for
	// this process, but the snapshot records only that an override is present in
	// addition to the stored configuration.  Two different override endpoints
	// therefore share a stored-configuration digest; the effective binding cannot
	// be established and must not be reported as compatible.
	if (captured.observedSessionConnectionOverride || current.observedSessionConnectionOverride) {
		return [[MADExecutionCompatibilityResult alloc]
			initWithOutcome:MADExecutionCompatibilityOutcomeEvidenceUnavailable
			  categoryToken:nil
					 reason:@"session_source_override_evidence_unavailable"
				   warnings:@[]];
	}
	if (![captured.digest isEqualToString:current.digest]) {
		return [[MADExecutionCompatibilityResult alloc]
			initWithOutcome:MADExecutionCompatibilityOutcomeContextIncompatible
			  categoryToken:@"context_incompatible"
					 reason:@"source_context_mismatch"
				   warnings:@[]];
	}
	return [[MADExecutionCompatibilityResult alloc]
		initWithOutcome:MADExecutionCompatibilityOutcomeCompatible
		  categoryToken:nil
				 reason:nil
			   warnings:@[]];
}

+ (MADExecutionCompatibilityResult *)evaluateCapturedParameterDeclared:(NSNumber *)capturedDeclared
											capturedDeclarationDigest:(NSString *)capturedDigest
													 currentDeclared:(NSNumber *)currentDeclared
											  currentDeclarationDigest:(NSString *)currentDigest
{
	if (capturedDeclared == nil || currentDeclared == nil) {
		return [[MADExecutionCompatibilityResult alloc]
			initWithOutcome:MADExecutionCompatibilityOutcomeEvidenceUnavailable
			  categoryToken:nil
					 reason:@"parameter_evidence_unavailable"
				   warnings:@[]];
	}
	if (capturedDeclared.boolValue != currentDeclared.boolValue) {
		return [[MADExecutionCompatibilityResult alloc]
			initWithOutcome:MADExecutionCompatibilityOutcomeDefinitionIncompatible
			  categoryToken:@"definition_incompatible"
					 reason:@"parameter_declaration_mismatch"
				   warnings:@[]];
	}
	if (capturedDeclared.boolValue) {
		if (capturedDigest.length == 0 || currentDigest.length == 0) {
			return [[MADExecutionCompatibilityResult alloc]
				initWithOutcome:MADExecutionCompatibilityOutcomeEvidenceUnavailable
				  categoryToken:nil
						 reason:@"parameter_binding_evidence_unavailable"
					   warnings:@[]];
		}
		if (![capturedDigest isEqualToString:currentDigest]) {
			return [[MADExecutionCompatibilityResult alloc]
				initWithOutcome:MADExecutionCompatibilityOutcomeDefinitionIncompatible
				  categoryToken:@"definition_incompatible"
						 reason:@"parameter_declaration_mismatch"
					   warnings:@[]];
		}
	}
	return [[MADExecutionCompatibilityResult alloc]
		initWithOutcome:MADExecutionCompatibilityOutcomeCompatible
		  categoryToken:nil
				 reason:nil
			   warnings:@[]];
}
@end

#pragma mark - Provenance and preview eligibility

static BOOL MADEDAIsLowerHex64(NSString *string)
{
	if (![string isKindOfClass:[NSString class]] || string.length != 64) return NO;
	for (NSUInteger i = 0; i < string.length; i++) {
		unichar c = [string characterAtIndex:i];
		BOOL ok = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f');
		if (!ok) return NO;
	}
	return YES;
}

// Strict `YYYY-MM-DDTHH:MM:SSZ` calendar validation and epoch seconds using the
// proleptic Gregorian calendar, without locale or time-zone dependency.
static BOOL MADEDADaysFromCivil(int64_t y, int64_t m, int64_t d, int64_t *outDays)
{
	if (m <= 2) y -= 1;
	int64_t era = (y >= 0 ? y : y - 399) / 400;
	int64_t yoe = y - era * 400;
	int64_t doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1;
	int64_t doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
	*outDays = era * 146097 + doe - 719468;
	return YES;
}

static BOOL MADEDADaysInMonth(int64_t year, int64_t month, int64_t *outDays)
{
	static const int64_t normal[12] = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
	if (month < 1 || month > 12) return NO;
	int64_t days = normal[month - 1];
	if (month == 2) {
		BOOL leap = (year % 4 == 0 && (year % 100 != 0 || year % 400 == 0));
		if (leap) days = 29;
	}
	*outDays = days;
	return YES;
}

static BOOL MADEDAParseUTCTimestamp(NSString *string, int64_t *outEpoch)
{
	if (![string isKindOfClass:[NSString class]] || string.length != 20) return NO;
	const char *bytes = string.UTF8String;
	if (bytes == NULL) return NO;
	for (int i = 0; i < 19; i++) {
		if (i == 4 || i == 7) {
			if (bytes[i] != '-') return NO;
		} else if (i == 10) {
			if (bytes[i] != 'T') return NO;
		} else if (i == 13 || i == 16) {
			if (bytes[i] != ':') return NO;
		} else if (bytes[i] < '0' || bytes[i] > '9') {
			return NO;
		}
	}
	if (bytes[19] != 'Z') return NO;
	int64_t year = (bytes[0]-'0')*1000 + (bytes[1]-'0')*100 + (bytes[2]-'0')*10 + (bytes[3]-'0');
	int64_t month = (bytes[5]-'0')*10 + (bytes[6]-'0');
	int64_t day = (bytes[8]-'0')*10 + (bytes[9]-'0');
	int64_t hour = (bytes[11]-'0')*10 + (bytes[12]-'0');
	int64_t minute = (bytes[14]-'0')*10 + (bytes[15]-'0');
	int64_t second = (bytes[17]-'0')*10 + (bytes[18]-'0');
	int64_t daysInMonth = 0;
	if (!MADEDADaysInMonth(year, month, &daysInMonth)) return NO;
	if (day < 1 || day > daysInMonth) return NO;
	if (hour > 23 || minute > 59 || second > 59) return NO;
	int64_t days = 0;
	MADEDADaysFromCivil(year, month, day, &days);
	if (outEpoch != NULL) *outEpoch = days * 86400 + hour * 3600 + minute * 60 + second;
	return YES;
}

static NSString *MADEDAFormatUTCTimestamp(int64_t epoch)
{
	int64_t days = epoch >= 0 ? epoch / 86400 : - ((-epoch + 86399) / 86400);
	int64_t secondsOfDay = epoch - days * 86400;
	int64_t z = days + 719468;
	int64_t era = (z >= 0 ? z : z - 146096) / 146097;
	int64_t doe = z - era * 146097;
	int64_t yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365;
	int64_t y = yoe + era * 400;
	int64_t doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
	int64_t mp = (5 * doy + 2) / 153;
	int64_t d = doy - (153 * mp + 2) / 5 + 1;
	int64_t m = mp + (mp < 10 ? 3 : -9);
	y += (m <= 2);
	int64_t hour = secondsOfDay / 3600;
	int64_t minute = (secondsOfDay % 3600) / 60;
	int64_t second = secondsOfDay % 60;
	return [NSString stringWithFormat:@"%04lld-%02lld-%02lldT%02lld:%02lld:%02lldZ",
			(long long)y, (long long)m, (long long)d,
			(long long)hour, (long long)minute, (long long)second];
}

static BOOL MADEDAIsUUIDString(NSString *string)
{
	if (![string isKindOfClass:[NSString class]] || string.length == 0) return NO;
	return [[NSUUID alloc] initWithUUIDString:string] != nil;
}

static BOOL MADEDAIsValidFingerprint(MADReceiptV3Fingerprint *fingerprint)
{
	if (fingerprint == nil) return NO;
	if (fingerprint.scheme.length == 0 || fingerprint.algorithm.length == 0 ||
		fingerprint.keyId.length == 0 || fingerprint.digest.length == 0) return NO;
	return YES;
}

@interface MADExecutionProvenance ()
@property (nonatomic, readwrite, strong) MADExecutionDefinitionSnapshot *definitionSnapshot;
@property (nonatomic, readwrite, strong) MADExecutionSourceContextSnapshot *sourceContextSnapshot;
@property (nonatomic, readwrite, copy) NSString *documentRevisionSha256;
@property (nonatomic, readwrite, copy) NSString *executionIdentifier;
@property (nonatomic, readwrite, copy) NSString *executedAt;
@property (nonatomic, readwrite, copy) NSString *executionContextKeyId;
@property (nonatomic, readwrite, copy) NSString *executionContextBinding;
@property (nonatomic, readwrite, copy) NSArray<MADReceiptV3Source *> *sources;
@property (nonatomic, readwrite, copy) NSNumber *parameterDeclared;
@property (nonatomic, readwrite, copy) NSString *parameterDeclarationDigest;
@property (nonatomic, readwrite, strong) MADReceiptV3Fingerprint *parameterValueFingerprint;
@end

@implementation MADExecutionProvenance
- (BOOL)completeForPublication
{
	if (self.definitionSnapshot == nil || self.sourceContextSnapshot == nil) return NO;
	// An active session connection override means the effective endpoint used by
	// this execution is not represented by the stored source snapshot, so the
	// binding needed for a future publication cannot be established.
	if (self.sourceContextSnapshot.observedSessionConnectionOverride) return NO;
	if (!MADEDAIsLowerHex64(self.documentRevisionSha256)) return NO;
	if (!MADEDAIsUUIDString(self.executionIdentifier)) return NO;
	if (!MADEDAParseUTCTimestamp(self.executedAt, NULL)) return NO;
	if (!MADEDAIsLowerHex64(self.executionContextKeyId)) return NO;
	if (!MADEDAIsLowerHex64(self.executionContextBinding)) return NO;
	if (self.sources == nil) return NO;
	NSArray<MADExecutionSourceFact *> *facts = self.sourceContextSnapshot.sourceFacts;
	if (self.sources.count != facts.count) return NO;
	for (NSUInteger i = 0; i < self.sources.count; i++) {
		MADReceiptV3Source *source = self.sources[i];
		MADExecutionSourceFact *fact = facts[i];
		if (![source isKindOfClass:[MADReceiptV3Source class]]) return NO;
		// Reuse the receipt v3 internal invariant: a source identity key id must
		// match the execution-context key id (source_key_mismatch otherwise).
		if (![source.identityKeyId isEqualToString:self.executionContextKeyId]) return NO;
		// Observed source facts are ordered; each trusted token must describe the
		// fact at the same position (source_driver_mismatch otherwise).
		if (![source.driver isEqualToString:fact.driverToken]) return NO;
	}
	if (self.parameterDeclared == nil) return NO;
	BOOL declared = self.parameterDeclared.boolValue;
	// Declaration facts are captured by the engine in the definition snapshot; the
	// caller-supplied facts must agree with them rather than contradict them.
	if (declared != self.definitionSnapshot.parameterDeclared) return NO;
	if (self.parameterDeclarationDigest != nil &&
		![self.parameterDeclarationDigest isEqualToString:self.definitionSnapshot.parameterDeclarationDigest]) {
		return NO;
	}
	if (declared) {
		if (!MADEDAIsLowerHex64(self.parameterDeclarationDigest)) return NO;
		if (!MADEDAIsValidFingerprint(self.parameterValueFingerprint)) return NO;
	} else if (self.parameterValueFingerprint != nil) {
		return NO;
	}
	return YES;
}

+ (nullable instancetype)provenanceForDocument:(id<MADDocumentDataProtocol>)document
								   documentURL:(NSURL * _Nullable)documentURL
						  documentRevisionSha256:(NSString * _Nullable)documentRevisionSha256
							   executionIdentifier:(NSString * _Nullable)executionIdentifier
									   executedAt:(NSString * _Nullable)executedAt
							executionContextKeyId:(NSString * _Nullable)executionContextKeyId
						 executionContextBinding:(NSString * _Nullable)executionContextBinding
								 expectedSources:(NSArray<MADReceiptV3Source *> * _Nullable)sources
							   parameterDeclared:(NSNumber * _Nullable)parameterDeclared
					  parameterDeclarationDigest:(NSString * _Nullable)parameterDeclarationDigest
					  parameterValueFingerprint:(MADReceiptV3Fingerprint * _Nullable)parameterValueFingerprint
										 error:(NSError **)error
{
	if (document == nil) {
		if (error) *error = MADEDAError(MADExecutionDefinitionErrorInvalidInput, @"missing_document",
			@"A document is required to capture execution provenance.");
		return nil;
	}
	MADExecutionDefinitionSnapshot *definition = [MADExecutionDefinitionSnapshot snapshotForDocument:document error:error];
	if (definition == nil) return nil;
	MADExecutionSourceContextSnapshot *sourceContext = [MADExecutionSourceContextSnapshot snapshotForDocument:document
																									documentURL:documentURL
																										  error:NULL];
	MADExecutionProvenance *provenance = [[self alloc] init];
	provenance.definitionSnapshot = definition;
	provenance.sourceContextSnapshot = sourceContext;
	provenance.documentRevisionSha256 = [documentRevisionSha256 copy];
	provenance.executionIdentifier = [executionIdentifier copy];
	provenance.executedAt = [executedAt copy];
	provenance.executionContextKeyId = [executionContextKeyId copy];
	provenance.executionContextBinding = [executionContextBinding copy];
	provenance.sources = [sources copy];
	provenance.parameterDeclared = [parameterDeclared copy];
	provenance.parameterDeclarationDigest = [parameterDeclarationDigest copy];
	provenance.parameterValueFingerprint = parameterValueFingerprint;
	return provenance;
}
@end

@interface MADExecutionPreviewPromotionPlan ()
@property (nonatomic, readwrite, copy) NSString *executionIdentifier;
@property (nonatomic, readwrite, copy) NSString *executedAt;
@property (nonatomic, readwrite, copy) NSString *publicationIdentifier;
@property (nonatomic, readwrite, copy) NSString *publishedAt;
@end

@implementation MADExecutionPreviewPromotionPlan
@end

static NSError *MADEDACompatibilityPlanError(MADExecutionDefinitionErrorCode code,
											 NSString *reason,
											 MADExecutionCompatibilityResult *result,
											 NSString *message)
{
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = message;
	if (reason.length > 0) info[MADExecutionDefinitionReasonErrorKey] = reason;
	if (result.categoryToken.length > 0) info[MADReceiptV3FailureCategoryErrorKey] = result.categoryToken;
	if (result.reasonToken.length > 0) info[MADReceiptV3ReasonErrorKey] = result.reasonToken;
	info[MADExecutionCompatibilityWarningKey] = result.warnings ?: @[];
	return [NSError errorWithDomain:MADExecutionDefinitionErrorDomain code:code userInfo:info];
}

MADExecutionPreviewPromotionPlan * _Nullable MADExecutionPreviewPromotionCreate(
		MADExecutionProvenance *captured,
		id<MADDocumentDataProtocol> document,
		NSURL *documentURL,
		NSString *publicationIdentifier,
		NSDate *publicationDate,
		NSError **error)
{
	if (captured == nil) {
		if (error) *error = MADEDAError(MADExecutionDefinitionErrorIncompleteProvenance, @"missing_execution_provenance",
			@"The preview has no captured execution provenance; it cannot be promoted.");
		return nil;
	}
	if (!captured.completeForPublication) {
		if (error) *error = MADEDAError(MADExecutionDefinitionErrorIncompleteProvenance, @"missing_execution_provenance",
			@"The preview's execution provenance is incomplete; it cannot be promoted without fabricating execution time or identity.");
		return nil;
	}
	if (document == nil) {
		if (error) *error = MADEDAError(MADExecutionDefinitionErrorInvalidInput, @"missing_document",
			@"The current document is required to evaluate preview promotion.");
		return nil;
	}
	if (!MADEDAIsUUIDString(publicationIdentifier) ||
		[publicationIdentifier isEqualToString:captured.executionIdentifier]) {
		if (error) *error = MADEDAError(MADExecutionDefinitionErrorInvalidPublicationIdentity, @"invalid_publication_identity",
			@"The promotion needs a new publication identifier distinct from the execution identifier.");
		return nil;
	}
	if (publicationDate == nil) {
		if (error) *error = MADEDAError(MADExecutionDefinitionErrorInvalidTime, @"missing_publication_time",
			@"The promotion needs a publication time.");
		return nil;
	}
	NSError *captureError = nil;
	MADExecutionDefinitionSnapshot *currentDefinition =
		[MADExecutionDefinitionSnapshot snapshotForDocument:document error:&captureError];
	if (currentDefinition == nil) {
		if (error) *error = MADEDAError(MADExecutionDefinitionErrorDefinitionIncompatible, @"execution_definition_evidence_unavailable",
			@"The current definition could not be captured for preview promotion.");
		return nil;
	}
	MADExecutionCompatibilityResult *definitionResult =
		[MADExecutionCompatibility evaluateCapturedDefinition:captured.definitionSnapshot
											  currentDefinition:currentDefinition
										currentDocumentRevision:nil
									   capturedDocumentRevision:nil];
	if (!definitionResult.compatible) {
		if (error) *error = MADEDACompatibilityPlanError(MADExecutionDefinitionErrorDefinitionIncompatible,
			definitionResult.reasonToken ?: @"execution_definition_mismatch", definitionResult,
			@"The current definition no longer matches the captured preview execution.");
		return nil;
	}
	MADExecutionSourceContextSnapshot *currentSource =
		[MADExecutionSourceContextSnapshot snapshotForDocument:document documentURL:documentURL error:&captureError];
	MADExecutionCompatibilityResult *sourceResult =
		[MADExecutionCompatibility evaluateCapturedSourceContext:captured.sourceContextSnapshot
											 currentSourceContext:currentSource];
	if (!sourceResult.compatible) {
		if (error) *error = MADEDACompatibilityPlanError(MADExecutionDefinitionErrorSourceContextIncompatible,
			sourceResult.reasonToken ?: @"source_context_mismatch", sourceResult,
			@"The current effective sources no longer match the captured preview execution.");
		return nil;
	}
	MADExecutionCompatibilityResult *parameterResult =
		[MADExecutionCompatibility evaluateCapturedParameterDeclared:captured.parameterDeclared
										   capturedDeclarationDigest:captured.parameterDeclarationDigest
													 currentDeclared:@(currentDefinition.parameterDeclared)
											  currentDeclarationDigest:currentDefinition.parameterDeclarationDigest];
	if (!parameterResult.compatible) {
		if (error) *error = MADEDACompatibilityPlanError(MADExecutionDefinitionErrorDefinitionIncompatible,
			parameterResult.reasonToken ?: @"parameter_declaration_mismatch", parameterResult,
			@"The current parameter declarations no longer match the captured preview execution.");
		return nil;
	}
	int64_t executedEpoch = 0;
	if (!MADEDAParseUTCTimestamp(captured.executedAt, &executedEpoch)) {
		if (error) *error = MADEDAError(MADExecutionDefinitionErrorInvalidTime, @"invalid_execution_time",
			@"The captured execution time is not a valid UTC timestamp.");
		return nil;
	}
	double publishedSeconds = floor(publicationDate.timeIntervalSince1970);
	if (!isfinite(publishedSeconds)) {
		if (error) *error = MADEDAError(MADExecutionDefinitionErrorInvalidTime, @"invalid_publication_time",
			@"The publication time is not finite.");
		return nil;
	}
	int64_t publishedEpoch = (int64_t)publishedSeconds;
	if (publishedEpoch < executedEpoch) {
		if (error) *error = MADEDAError(MADExecutionDefinitionErrorInvalidTime, @"published_before_executed",
			@"The publication time cannot precede the captured execution time.");
		return nil;
	}
	MADExecutionPreviewPromotionPlan *plan = [[MADExecutionPreviewPromotionPlan alloc] init];
	plan.executionIdentifier = captured.executionIdentifier;
	plan.executedAt = captured.executedAt;
	plan.publicationIdentifier = publicationIdentifier;
	plan.publishedAt = MADEDAFormatUTCTimestamp(publishedEpoch);
	return plan;
}
