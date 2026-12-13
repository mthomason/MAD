//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIAuthoringSources.m
//  mad
//

#import "MADCLIAuthoringSources.h"
#import "MADCLISourceSnapshot.h"
#import "MADCLIAuthoringSupport.h"
#import "MADCLICredentialSupport.h"

#import <MAD/MADQLError.h>
#import <MAD/MADHeadlessDocument.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabase+Extras.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>
#import <MAD/RptqDatabaseCredentals.h>
#import <MAD/RptqDatabaseCredentals+Extras.h>
#import <MAD/RptqDatabaseSchemaTable.h>
#import <MAD/RptqDatabaseSchemaField.h>
#import <MADAPI/MADConnectionsPropertiesProtocol.h>
#import <MADAPI/MADDatabaseType.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>
#import <MADFoundation/MADEndpointDescriptor.h>

@implementation MADCLIBindingsSet

+ (instancetype)bindingsWithPath:(NSString *)path
						document:(MADHeadlessDocument *)document
						   error:(NSError **)error {
	NSString *resolved = [path isAbsolutePath] ? path :
		[[NSFileManager defaultManager].currentDirectoryPath stringByAppendingPathComponent: path];
	resolved = resolved.stringByStandardizingPath;
	id object = MADCLIStrictJSONObjectFromFile(resolved, error);
	if (object == nil) return nil;
	NSDictionary *dictionary = object;
	NSError *validationError = nil;
	if (!MADQLValidateBindingsDictionary(dictionary, &validationError)) {
		if (error) *error = MADCLIAuthoringError(@"E_BINDING",
			validationError.localizedDescription ?: @"The bindings file is malformed.", @"bind");
		return nil;
	}
	NSURL *baseURL = [NSURL fileURLWithPath: resolved];
	NSMutableDictionary<NSString *, MADQLSourceDescriptor *> *sources = [NSMutableDictionary dictionary];
	for (NSString *name in dictionary) {
		NSError *descriptorError = nil;
		MADQLSourceDescriptor *descriptor =
			[MADQLSourceDescriptor descriptorWithLogicalName: name
												  dictionary: dictionary[name]
													 baseURL: baseURL
													   error: &descriptorError];
		if (descriptor == nil) {
			if (error) *error = descriptorError ?: MADCLIAuthoringError(@"E_BINDING",
				[NSString stringWithFormat: @"The bindings entry '%@' is invalid.", name], @"bind");
			return nil;
		}
		sources[name] = descriptor;
	}
	MADCLIBindingsSet *bindings = [[MADCLIBindingsSet alloc] init];
	bindings.path = MADCLICanonicalExistingPath(resolved);
	bindings.sources = sources;
	return bindings;
}

@end

NSString *MADCLIDriverTokenForDatabase(RptqDatabase *database) {
	NSObject <MADConnectionsPropertiesProtocol> *stored =
		(NSObject <MADConnectionsPropertiesProtocol> *)database.ownedByUser;
	if (stored != nil && [stored respondsToSelector: @selector(databaseType)]) {
		switch (stored.databaseType) {
			case MADDatabaseTypeSqlite3: return @"sqlite3";
			case MADDatabaseTypeMySQL: return @"mysql";
			case MADDatabaseTypePostgres: return @"postgres";
			case MADDatabaseTypeTDS: return @"sqlserver";
			default: break;
		}
	}
	switch ((MADDatabaseType)database.databaseDriverTypeEnum) {
		case MADDatabaseTypeSqlite3: return @"sqlite3";
		case MADDatabaseTypeMySQL: return @"mysql";
		case MADDatabaseTypePostgres: return @"postgres";
		case MADDatabaseTypeTDS: return @"sqlserver";
		default: break;
	}
	NSString *token = [MADQLSourceDescriptor canonicalDriverTokenForToken: database.databaseDriverType];
	return token.length > 0 ? token : @"unknown";
}

FOUNDATION_EXPORT MADQLSourceDescriptor * _Nullable
MADCLISourceDescriptorForDatabase(NSString *name,
								  RptqDatabase *database,
								  NSURL *documentURL,
								  NSError **error) {
	NSObject <MADConnectionsPropertiesProtocol> *stored =
		(NSObject <MADConnectionsPropertiesProtocol> *)database.ownedByUser;
	if (stored == nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorSource, @"E_SOURCE",
			[NSString stringWithFormat: @"The source '%@' has no stored endpoint.", name], @"bind", name, nil);
		return nil;
	}
	NSString *driver = MADCLIDriverTokenForDatabase(database);
	if ([driver isEqualToString: @"sqlite3"]) {
		NSURL *fileURL = [MADDatabaseConnectionSqlite3 resolvedDatabaseURLForCredentials: stored
																		   documentURL: documentURL];
		if (fileURL == nil) {
			if (error) *error = MADQLErrorMake(MADQLErrorSource, @"E_SOURCE",
				[NSString stringWithFormat: @"The SQLite source '%@' has no resolvable file.", name], @"bind", name, nil);
			return nil;
		}
		return [[MADQLSourceDescriptor alloc] initWithLogicalName: name
													  driverToken: @"sqlite3"
															 host: nil
															 port: 0
														 database: nil
														 instance: nil
														 filePath: fileURL.path];
	}
	if ([driver isEqualToString: @"unknown"]) {
		if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
			[NSString stringWithFormat: @"The source '%@' is not a driver this build knows.", name], @"bind", name, nil);
		return nil;
	}
	if (stored.host.length == 0) {
		if (error) *error = MADQLErrorMake(MADQLErrorSource, @"E_SOURCE",
			[NSString stringWithFormat: @"The source '%@' has no host.", name], @"bind", name, nil);
		return nil;
	}
	NSInteger port = stored.port;
	if (port <= 0) port = [MADQLSourceDescriptor defaultPortForDriverToken: driver];
	NSString *instance = [driver isEqualToString: @"sqlserver"] ? stored.server : nil;
	if (instance.length > 0 && [instance isEqualToString: stored.host]) instance = nil;
	return [[MADQLSourceDescriptor alloc] initWithLogicalName: name
												  driverToken: driver
														 host: stored.host
														 port: port
													 database: stored.database
													 instance: instance
													 filePath: nil];
}

NSDictionary<NSString *,MADQLSourceDescriptor *> *MADCLISourceDescriptorsForDocument(MADHeadlessDocument *document,
																				   NSError **error) {
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	if (model == nil) {
		if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"The document has no readable store.", @"open");
		return nil;
	}
	NSMutableDictionary<NSString *, MADQLSourceDescriptor *> *sources = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, NSNumber *> *identifiers = [NSMutableDictionary dictionary];
	NSString *fallback = document.fileURL.lastPathComponent.stringByDeletingPathExtension;
	NSUInteger leafCount = 0;
	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		for (RptqQuery *query in database.hasQueries) {
			if (![query isComposing]) leafCount++;
		}
	}
	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		for (RptqQuery *query in database.hasQueries) {
			if ([query isComposing]) continue;
			NSString *name = (model.rootQuery == nil && leafCount == 1) ? fallback :
				(query.name.length > 0 ? query.name : fallback);
			if (name.length == 0) name = [NSString stringWithFormat: @"source%lld", (long long)query.identifier];
			if (sources[name] != nil) {
				if (error) *error = MADCLIAuthoringError(@"E_BINDING",
					[NSString stringWithFormat: @"The document names more than one source '%@'.", name], @"bind");
				return nil;
			}
			MADQLSourceDescriptor *descriptor = MADCLISourceDescriptorForDatabase(name, database, document.fileURL, error);
			if (descriptor == nil) return nil;
			sources[name] = descriptor;
			identifiers[name] = @(query.identifier);
		}
	}
	return sources;
}

MADCLISourceSnapshot *MADCLISnapshotForDatabase(RptqDatabase *database,
												NSString *logicalName,
												NSURL *documentURL,
												NSError **error) {
	MADQLSourceDescriptor *descriptor = MADCLISourceDescriptorForDatabase(logicalName, database, documentURL, error);
	if (descriptor == nil) return nil;
	MADCLISourceSnapshot *snapshot = [[MADCLISourceSnapshot alloc] init];
	snapshot.logicalName = logicalName;
	snapshot.driverToken = descriptor.driverToken;
	snapshot.host = descriptor.host;
	snapshot.port = descriptor.port;
	snapshot.database = descriptor.database;
	snapshot.instance = descriptor.instance;
	snapshot.filePath = descriptor.filePath;
	MADEndpointDescriptor *endpoint = MADCLIEndpointForSource(descriptor, NULL);
	snapshot.endpointSha256 = endpoint.endpointSHA256 ?: @"";
	snapshot.complete = YES;
	snapshot.constraintsCaptured = NO;
	NSMutableArray<MADCLISnapshotTable *> *tables = [NSMutableArray array];
	for (RptqDatabaseSchemaTable *table in database.hasTables) {
		MADCLISnapshotTable *snapshotTable = [[MADCLISnapshotTable alloc] init];
		snapshotTable.name = @[ table.name ?: @"" ];
		snapshotTable.kind = @"table";
		NSMutableArray<MADCLISnapshotField *> *fields = [NSMutableArray array];
		for (RptqDatabaseSchemaField *field in table.hasFields) {
			MADCLISnapshotField *snapshotField = [[MADCLISnapshotField alloc] init];
			snapshotField.name = field.name;
			snapshotField.dataType = field.dataType;
			snapshotField.nativeType = field.dataTypeNative;
			snapshotField.width = field.width;
			snapshotField.scale = field.decimals;
			snapshotField.primaryKey = field.primaryKey;
			[fields addObject: snapshotField];
		}
		snapshotTable.fields = fields;
		snapshotTable.uniqueKeys = @[];
		snapshotTable.foreignKeys = @[];
		[tables addObject: snapshotTable];
	}
	snapshot.tables = tables;
	return snapshot;
}

MADCLISourceSnapshot *MADCLICaptureSnapshot(MADQLSourceDescriptor *source,
											MADCredential *credential,
											NSError **error) {
	return [MADCLISourceSnapshot captureSource: source credential: credential error: error];
}
