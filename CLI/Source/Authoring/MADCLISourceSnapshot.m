//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLISourceSnapshot.m
//  mad
//

#import "MADCLISourceSnapshot.h"
#import "MADCLIAuthoringSupport.h"
#import "MADCLIConnectionSupport.h"
#import "MADCLICredentialSupport.h"

#import <MAD/MADQLError.h>
#import <MAD/MADDatabase+Constructor.h>
#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseProtocol.h>
#import <MADAPI/MADDatabaseConnection.h>
#import <MADAPI/MADDatabaseTable.h>
#import <MADAPI/MADDatabaseField.h>
#import <MADFoundation/MADCredential.h>
#import <MADFoundation/MADEndpointDescriptor.h>

static NSString *MADCLISnapshotString(id object, NSString *what, NSError **error) {
	if ([object isKindOfClass: [NSString class]]) return object;
	if (error) *error = MADCLIAuthoringError(@"E_INPUT",
		[NSString stringWithFormat: @"The snapshot's %@ must be a string.", what], @"parse");
	return nil;
}

static NSNumber *MADCLISnapshotNumber(id object, NSString *what, NSError **error) {
	if ([object isKindOfClass: [NSNumber class]]) return object;
	if (error) *error = MADCLIAuthoringError(@"E_INPUT",
		[NSString stringWithFormat: @"The snapshot's %@ must be a number.", what], @"parse");
	return nil;
}

static BOOL MADCLISnapshotIsHexDigest(NSString *value) {
	if (value.length != 64) return NO;
	static NSString * const hex = @"0123456789abcdef";
	for (NSUInteger i = 0; i < value.length; i++) {
		unichar c = [value characterAtIndex: i];
		if ([hex rangeOfString: [NSString stringWithCharacters: &c length: 1]].location == NSNotFound) return NO;
	}
	return YES;
}

static NSString *MADCLISnapshotTimestamp(void) {
	static NSDateFormatter *formatter;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		formatter = [[NSDateFormatter alloc] init];
		formatter.locale = [NSLocale localeWithLocaleIdentifier: @"en_US_POSIX"];
		formatter.timeZone = [NSTimeZone timeZoneWithAbbreviation: @"UTC"];
		formatter.dateFormat = @"yyyy-MM-dd'T'HH:mm:ss'Z'";
	});
	return [formatter stringFromDate: [NSDate date]];
}

static NSString *MADCLIQuotingForDriver(NSString *driver) {
	if ([driver isEqualToString: @"mysql"]) return @"backtick";
	if ([driver isEqualToString: @"sqlserver"]) return @"bracket";
	return @"double";
}

@implementation MADCLISnapshotField

- (NSString *)typeName {
	return MADCLIStableDataTypeName(self.dataType);
}

- (NSDictionary *)JSONObject {
	NSMutableDictionary *object = [@{
		@"name": self.name ?: @"",
		@"type": self.typeName,
		@"nativeType": @(self.nativeType),
		@"width": @(self.width),
		@"scale": @(self.scale),
		@"primaryKey": @(self.primaryKey),
		@"nullable": self.nullable ?: [NSNull null],
		@"collation": self.collation ?: [NSNull null],
	} mutableCopy];
	return object;
}

@end

@implementation MADCLISnapshotTable

- (NSString *)displayName {
	return [self.name componentsJoinedByString: @"."];
}

- (MADCLISnapshotField *)fieldNamed:(NSString *)name {
	for (MADCLISnapshotField *field in self.fields) {
		if ([field.name isEqualToString: name]) return field;
	}
	return nil;
}

- (NSDictionary *)JSONObject {
	NSMutableArray *fields = [NSMutableArray arrayWithCapacity: self.fields.count];
	for (MADCLISnapshotField *field in self.fields) [fields addObject: field.JSONObject];
	return @{
		@"name": self.name ?: @[],
		@"kind": self.kind ?: @"table",
		@"fields": fields,
		@"uniqueKeys": self.uniqueKeys ?: @[],
		@"foreignKeys": self.foreignKeys ?: @[],
	};
}

@end

@implementation MADCLISourceSnapshot

- (instancetype)init {
	if (self = [super init]) {
		_version = 1;
		_tables = @[];
		_capturedAt = MADCLISnapshotTimestamp();
		_identifierCase = @"preserve";
		_quoting = @"double";
	}
	return self;
}

- (MADCLISnapshotTable *)tableNamed:(NSArray<NSString *> *)name {
	for (MADCLISnapshotTable *table in self.tables) {
		if ([table.name isEqualToArray: name]) return table;
	}
	return nil;
}

- (NSDictionary *)JSONObject {
	NSMutableArray *tables = [NSMutableArray arrayWithCapacity: self.tables.count];
	for (MADCLISnapshotTable *table in self.tables) [tables addObject: table.JSONObject];
	NSMutableDictionary *source = [@{
		@"logicalName": self.logicalName ?: @"",
		@"driver": self.driverToken ?: @"",
		@"host": self.host ?: [NSNull null],
		@"port": @(self.port),
		@"database": self.database ?: [NSNull null],
		@"instance": self.instance ?: [NSNull null],
		@"file": self.filePath ?: [NSNull null],
		@"endpointSha256": self.endpointSha256 ?: @"",
	} mutableCopy];
	NSDictionary *catalog = @{
		@"complete": @(self.complete),
		@"constraintsCaptured": @(self.constraintsCaptured),
		@"identifierCase": self.identifierCase ?: @"preserve",
		@"quoting": self.quoting ?: @"double",
		@"tables": tables,
	};
	return @{ @"version": @(self.version), @"capturedAt": self.capturedAt ?: @"",
			  @"source": source, @"catalog": catalog };
}

- (instancetype)initWithJSONObject:(NSDictionary *)object error:(NSError **)error {
	NSSet *topKeys = [NSSet setWithArray: @[ @"version", @"capturedAt", @"source", @"catalog" ]];
	for (NSString *key in object) {
		if (![topKeys containsObject: key]) {
			if (error) *error = MADCLIAuthoringError(@"E_INPUT",
				[NSString stringWithFormat: @"The snapshot has an unknown member '%@'.", key], @"parse");
			return nil;
		}
	}
	NSNumber *version = MADCLISnapshotNumber(object[@"version"], @"version", error);
	if (version == nil) return nil;
	if (version.integerValue != 1) {
		if (error) *error = MADCLIAuthoringError(@"E_UNSUPPORTED",
			[NSString stringWithFormat: @"The snapshot version %@ is not supported; this build reads version 1.", version],
			@"parse");
		return nil;
	}
	NSString *capturedAt = MADCLISnapshotString(object[@"capturedAt"], @"capturedAt", error);
	NSDictionary *source = object[@"source"];
	NSDictionary *catalog = object[@"catalog"];
	if (capturedAt == nil) return nil;
	if (![source isKindOfClass: [NSDictionary class]] || ![catalog isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"The snapshot needs a source and a catalog object.", @"parse");
		return nil;
	}
	self = [self init];
	if (self == nil) return nil;
	_capturedAt = capturedAt;
	_logicalName = MADCLISnapshotString(source[@"logicalName"] ?: @"", @"source.logicalName", error);
	_driverToken = MADCLISnapshotString(source[@"driver"] ?: @"", @"source.driver", error);
	if (_logicalName == nil || _driverToken == nil) return nil;
	id host = source[@"host"];
	_host = host == [NSNull null] ? nil : MADCLISnapshotString(host, @"source.host", error);
	if (host != [NSNull null] && _host == nil) return nil;
	NSNumber *port = MADCLISnapshotNumber(source[@"port"] ?: @0, @"source.port", error);
	if (port == nil) return nil;
	if (port.integerValue < 0 || port.integerValue > 65535) {
		if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"The snapshot's port is out of range.", @"parse");
		return nil;
	}
	_port = port.integerValue;
	id database = source[@"database"];
	_database = database == [NSNull null] ? nil : MADCLISnapshotString(database, @"source.database", error);
	if (database != [NSNull null] && _database == nil) return nil;
	id instance = source[@"instance"];
	_instance = instance == [NSNull null] ? nil : MADCLISnapshotString(instance, @"source.instance", error);
	if (instance != [NSNull null] && _instance == nil) return nil;
	id file = source[@"file"];
	_filePath = file == [NSNull null] ? nil : MADCLISnapshotString(file, @"source.file", error);
	if (file != [NSNull null] && _filePath == nil) return nil;
	_endpointSha256 = MADCLISnapshotString(source[@"endpointSha256"] ?: @"", @"source.endpointSha256", error);
	if (_endpointSha256 == nil) return nil;
	if (!MADCLISnapshotIsHexDigest(_endpointSha256)) {
		if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"The snapshot's endpointSha256 is not a lowercase SHA-256.", @"parse");
		return nil;
	}
	_complete = [catalog[@"complete"] isKindOfClass: [NSNumber class]] ? [catalog[@"complete"] boolValue] : NO;
	_constraintsCaptured = [catalog[@"constraintsCaptured"] isKindOfClass: [NSNumber class]]
		? [catalog[@"constraintsCaptured"] boolValue] : NO;
	_identifierCase = [catalog[@"identifierCase"] isKindOfClass: [NSString class]] ? catalog[@"identifierCase"] : @"preserve";
	_quoting = [catalog[@"quoting"] isKindOfClass: [NSString class]] ? catalog[@"quoting"] : MADCLIQuotingForDriver(_driverToken);
	NSArray *tables = catalog[@"tables"];
	if (![tables isKindOfClass: [NSArray class]]) {
		if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"The snapshot's catalog.tables must be an array.", @"parse");
		return nil;
	}
	NSMutableArray<MADCLISnapshotTable *> *parsedTables = [NSMutableArray arrayWithCapacity: tables.count];
	for (NSDictionary *tableObject in tables) {
		if (![tableObject isKindOfClass: [NSDictionary class]]) {
			if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"A snapshot table must be an object.", @"parse");
			return nil;
		}
		NSArray *name = tableObject[@"name"];
		if (![name isKindOfClass: [NSArray class]] || name.count == 0) {
			if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"A snapshot table needs a non-empty name array.", @"parse");
			return nil;
		}
		for (id component in name) {
			if (![component isKindOfClass: [NSString class]] || [component length] == 0) {
				if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"A snapshot table name component must be a non-empty string.", @"parse");
				return nil;
			}
		}
		MADCLISnapshotTable *table = [[MADCLISnapshotTable alloc] init];
		table.name = name;
		table.kind = [tableObject[@"kind"] isKindOfClass: [NSString class]] ? tableObject[@"kind"] : @"table";
		table.uniqueKeys = [tableObject[@"uniqueKeys"] isKindOfClass: [NSArray class]] ? tableObject[@"uniqueKeys"] : @[];
		table.foreignKeys = [tableObject[@"foreignKeys"] isKindOfClass: [NSArray class]] ? tableObject[@"foreignKeys"] : @[];
		NSArray *fieldObjects = tableObject[@"fields"];
		if (![fieldObjects isKindOfClass: [NSArray class]]) {
			if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"A snapshot table's fields must be an array.", @"parse");
			return nil;
		}
		NSMutableArray<MADCLISnapshotField *> *fields = [NSMutableArray arrayWithCapacity: fieldObjects.count];
		NSMutableSet<NSString *> *fieldNames = [NSMutableSet set];
		for (NSDictionary *fieldObject in fieldObjects) {
			if (![fieldObject isKindOfClass: [NSDictionary class]]) {
				if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"A snapshot field must be an object.", @"parse");
				return nil;
			}
			MADCLISnapshotField *field = [[MADCLISnapshotField alloc] init];
			field.name = MADCLISnapshotString(fieldObject[@"name"], @"field.name", error);
			if (field.name == nil || field.name.length == 0) {
				if (field.name != nil && error) *error = MADCLIAuthoringError(@"E_INPUT", @"A snapshot field name is empty.", @"parse");
				return nil;
			}
			if ([fieldNames containsObject: field.name]) {
				if (error) *error = MADCLIAuthoringError(@"E_INPUT",
					[NSString stringWithFormat: @"The snapshot table '%@' repeats the field '%@'.", table.displayName, field.name], @"parse");
				return nil;
			}
			[fieldNames addObject: field.name];
			NSString *typeName = MADCLISnapshotString(fieldObject[@"type"], @"field.type", error);
			if (typeName == nil) return nil;
			field.dataType = MADCLIDataTypeFromStableName(typeName);
			NSNumber *nativeType = MADCLISnapshotNumber(fieldObject[@"nativeType"] ?: @0, @"field.nativeType", error);
			NSNumber *width = MADCLISnapshotNumber(fieldObject[@"width"] ?: @0, @"field.width", error);
			NSNumber *scale = MADCLISnapshotNumber(fieldObject[@"scale"] ?: @0, @"field.scale", error);
			if (nativeType == nil || width == nil || scale == nil) return nil;
			field.nativeType = (int16_t)nativeType.integerValue;
			field.width = width.longLongValue;
			field.scale = (int16_t)scale.integerValue;
			field.primaryKey = [fieldObject[@"primaryKey"] isKindOfClass: [NSNumber class]]
				? [fieldObject[@"primaryKey"] boolValue] : NO;
			id nullable = fieldObject[@"nullable"];
			if (nullable != nil && nullable != [NSNull null]) {
				if (![nullable isKindOfClass: [NSNumber class]]) {
					if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"A snapshot field's nullable must be true, false or null.", @"parse");
					return nil;
				}
				field.nullable = nullable;
			}
			id collation = fieldObject[@"collation"];
			if (collation != nil && collation != [NSNull null]) {
				if (![collation isKindOfClass: [NSString class]]) {
					if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"A snapshot field's collation must be a string or null.", @"parse");
					return nil;
				}
				field.collation = collation;
			}
			[fields addObject: field];
		}
		table.fields = fields;
		[parsedTables addObject: table];
	}
	_tables = parsedTables;
	return self;
}

+ (instancetype)snapshotWithSource:(MADQLSourceDescriptor *)source
							 tables:(NSArray<NSDictionary *> *)tables
						   complete:(BOOL)complete {
	MADCLISourceSnapshot *snapshot = [[self alloc] init];
	snapshot.logicalName = source.logicalName;
	snapshot.driverToken = source.driverToken;
	snapshot.host = source.host;
	snapshot.port = source.port;
	snapshot.database = source.database;
	snapshot.instance = source.instance;
	snapshot.filePath = source.filePath;
	MADEndpointDescriptor *endpoint = MADCLIEndpointForSource(source, NULL);
	snapshot.endpointSha256 = endpoint.endpointSHA256 ?: @"";
	snapshot.quoting = MADCLIQuotingForDriver(source.driverToken);
	snapshot.complete = complete;
	snapshot.constraintsCaptured = NO;
	NSMutableArray<MADCLISnapshotTable *> *result = [NSMutableArray arrayWithCapacity: tables.count];
	for (NSDictionary *definition in tables) {
		MADCLISnapshotTable *table = [[MADCLISnapshotTable alloc] init];
		table.name = definition[@"name"];
		table.kind = @"table";
		table.fields = definition[@"fields"];
		table.uniqueKeys = @[];
		table.foreignKeys = @[];
		[result addObject: table];
	}
	snapshot.tables = result;
	return snapshot;
}

+ (instancetype)captureSource:(MADQLSourceDescriptor *)source
				   credential:(MADCredential *)credential
						error:(NSError **)error {
	MADEndpointDescriptor *endpoint = MADCLIEndpointForSource(source, error);
	if (endpoint == nil) return nil;
	MADDatabaseConnection *connection = MADCLIConnectionForSource(source, error);
	if (connection == nil) return nil;
	MADDatabase *database = [MADDatabase newDatabaseWithConnection: connection];
	if (database == nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
										   [NSString stringWithFormat: @"This build has no %@ driver.", source.driverToken],
										   @"capture", source.logicalName, nil);
		return nil;
	}
	NSError *connectError = nil;
	id session = [database connectWithConnection: connection
									 credentals: credential
								connectionError: &connectError];
	if (session == nil) {
		if (error) *error = MADQLErrorWithConnectionFailure(connectError, source.logicalName);
		return nil;
	}
	NSError *readError = nil;
	NSArray<MADDatabaseTable *> *tables = [database getTablesFromConnection: session error: &readError];
	if (tables == nil) {
		if ([database respondsToSelector: @selector(closeConnection:)]) [database closeConnection: session];
		if (error) *error = readError ?: MADQLErrorMake(MADQLErrorSource, @"E_SOURCE",
			@"The catalog could not be read.", @"capture", source.logicalName, nil);
		return nil;
	}
	NSMutableArray<MADCLISnapshotTable *> *snapshotTables = [NSMutableArray arrayWithCapacity: tables.count];
	BOOL complete = YES;
	for (MADDatabaseTable *table in tables) {
		NSError *fieldError = nil;
		NSArray<MADDatabaseField *> *fields = [database fieldsForTable: table.name
															connection: session
																 error: &fieldError];
		if (fields == nil) {
			complete = NO;
			continue;
		}
		MADCLISnapshotTable *snapshotTable = [[MADCLISnapshotTable alloc] init];
		snapshotTable.name = @[ table.name ?: @"" ];
		snapshotTable.kind = @"table";
		NSMutableArray<MADCLISnapshotField *> *snapshotFields = [NSMutableArray arrayWithCapacity: fields.count];
		for (MADDatabaseField *field in fields) {
			MADCLISnapshotField *snapshotField = [[MADCLISnapshotField alloc] init];
			snapshotField.name = field.name;
			snapshotField.dataType = field.fieldType;
			snapshotField.nativeType = field.fieldTypeNative;
			snapshotField.width = field.width;
			snapshotField.scale = field.decimals;
			snapshotField.primaryKey = field.primaryKey;
			snapshotField.nullable = nil;
			[snapshotFields addObject: snapshotField];
		}
		snapshotTable.fields = snapshotFields;
		snapshotTable.uniqueKeys = @[];
		snapshotTable.foreignKeys = @[];
		[snapshotTables addObject: snapshotTable];
	}
	if ([database respondsToSelector: @selector(closeConnection:)]) [database closeConnection: session];

	MADCLISourceSnapshot *snapshot = [[self alloc] init];
	snapshot.logicalName = source.logicalName;
	snapshot.driverToken = source.driverToken;
	snapshot.host = source.host;
	snapshot.port = source.port;
	snapshot.database = source.database;
	snapshot.instance = source.instance;
	snapshot.filePath = source.filePath;
	snapshot.endpointSha256 = endpoint.endpointSHA256 ?: @"";
	snapshot.quoting = MADCLIQuotingForDriver(source.driverToken);
	snapshot.tables = snapshotTables;
	snapshot.complete = complete;
	snapshot.constraintsCaptured = NO;
	return snapshot;
}

@end

MADCLISourceSnapshot *MADCLISnapshotFromData(NSData *data, NSError **error) {
	id object = MADCLIStrictJSONObjectFromData(data, error);
	if (![object isKindOfClass: [NSDictionary class]]) {
		if (object != nil && error) *error = MADCLIAuthoringError(@"E_INPUT", @"The snapshot must be one JSON object.", @"parse");
		return nil;
	}
	return [[MADCLISourceSnapshot alloc] initWithJSONObject: object error: error];
}

MADDataType MADCLIDataTypeFromStableName(NSString *name) {
	static NSDictionary<NSString *, NSNumber *> *types;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		types = @{
			@"Bit": @(MADDataTypeBit), @"Blob": @(MADDataTypeBlob), @"Date": @(MADDataTypeDate),
			@"DateTime": @(MADDataTypeDateTime), @"Float": @(MADDataTypeFloat),
			@"Geometry": @(MADDataTypeGeometry), @"Image": @(MADDataTypeImage),
			@"Integer": @(MADDataTypeInteger), @"Number": @(MADDataTypeNumber),
			@"Set": @(MADDataTypeSet), @"String": @(MADDataTypeString), @"Time": @(MADDataTypeTime),
			@"TimeStamp": @(MADDataTypeTimeStamp), @"Year": @(MADDataTypeYear),
			@"Unknown": @(MADDataTypeUnknown), @"Decimal": @(MADDataTypeDecimal),
			@"Double": @(MADDataTypeDouble), @"Enum": @(MADDataTypeEnum),
			@"Int24": @(MADDataTypeInt24), @"Long": @(MADDataTypeLong),
			@"LongLong": @(MADDataTypeLongLong), @"VarChar": @(MADDataTypeVarChar),
			@"Short": @(MADDataTypeShort), @"Null": @(MADDataTypeNull),
		};
	});
	NSNumber *type = types[name ?: @""];
	return type != nil ? (MADDataType)type.integerValue : MADDataTypeUnknown;
}
