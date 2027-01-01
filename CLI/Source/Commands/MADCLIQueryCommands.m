//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIQueryCommands.m
//  mad
//
//  run, check, plan, sources and demo.  Each one builds the same executor and
//  the same credential request; only the presentation differs.
//

#import "MADCLIQueryCommands.h"
#include <limits.h>
#import "MADCLICredentialSupport.h"
#import "MADCLIConnectionSupport.h"
#import "MADCLIAuthoringCommands.h"
#import "MADCLIAuthoringSupport.h"
#import "MADCLIEditingProfile.h"
#import "MADCLISourceSnapshot.h"
#import "MADCLIRowOutput.h"
#import "MADCLITableWriter.h"
#import "MADCLIDocument.h"

#import <MAD/MADQLProgram.h>
#import <MAD/MADQLError.h>
#import <MAD/MADQLSource.h>
#import <MAD/MADQLStatement.h>
#import <MAD/MADQLBinding.h>
#import <MAD/MADQLCheck.h>
#import <MAD/MADQLPlan.h>
#import <MAD/MADQLExecutor.h>
#import <MAD/MADQueryResult.h>
#import <MAD/MADDatabase+Constructor.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqQuery.h>

#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseType.h>
#import <MADAPI/MADDatabaseProtocol.h>
#import <MADAPI/MADDatabaseTable.h>
#import <MADAPI/MADDatabaseField.h>
#import <MADAPI/MADConnectionsPropertiesProtocol.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADURLFactory.h>
#import <MADFoundation/MADDataType.h>

#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>
#import <MADMySQL/MADDatabaseConnectionMySql.h>
#import <MADPostgres/MADDatabaseConnectionPostgres.h>
#import <MADTdsClient/MADDatabaseConnectionSQLServer.h>

#import <sqlite3.h>
#import <dispatch/dispatch.h>
#include <signal.h>

#pragma mark - Lazy result pages

@interface MADCLIResultPageSource : NSObject <MADQueryResultRowSource>
@property (nonatomic, strong) MADQueryResult *source;
@property (nonatomic, copy) NSArray<NSNumber *> *indexes;
@property (nonatomic) NSUInteger offset;
@property (nonatomic) NSUInteger count;
@end

@implementation MADCLIResultPageSource

- (NSUInteger)rowCount { return _count; }

- (nullable NSArray *)rowAtIndex:(NSUInteger)index {
	if (index >= _count) return nil;
	NSArray *row = [_source rowAtIndex: _offset + index];
	if (row == nil) return nil;
	NSMutableArray *values = [NSMutableArray arrayWithCapacity: _indexes.count];
	for (NSNumber *number in _indexes) {
		NSUInteger column = number.unsignedIntegerValue;
		[values addObject: column < row.count ? row[column] : [NSNull null]];
	}
	return values;
}

- (nullable NSError *)rowReadError {
	return [_source rowReadError];
}

@end

#pragma mark - Bindings

@interface MADCLIBindings : NSObject
@property (copy, nonatomic) NSString *path;
@property (copy, nonatomic) NSDictionary<NSString *, MADQLSourceDescriptor *> *sources;
@end

@implementation MADCLIBindings

+ (nullable instancetype)bindingsWithPath:(NSString *)path error:(NSError **)error {
	NSString *resolved = [path isAbsolutePath] ? path : [[NSFileManager defaultManager].currentDirectoryPath stringByAppendingPathComponent: path];
	resolved = resolved.stringByStandardizingPath;
	NSData *data = [NSData dataWithContentsOfFile: resolved];
	if (data == nil && error != NULL && *error == NULL) {
		*error = MADQLErrorMake(MADQLErrorInput, @"E_INPUT",
								[NSString stringWithFormat: @"The bindings file '%@' could not be read.", path],
								@"bind", nil, nil);
	}
	if (data == nil) {
		if (error && *error == nil) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_INPUT",
									[NSString stringWithFormat: @"The bindings file '%@' could not be read.", path],
									@"bind", nil, nil);
		}
		return nil;
	}
	NSError *jsonError = nil;
	id object = [NSJSONSerialization JSONObjectWithData: data options: 0 error: &jsonError];
	if (![object isKindOfClass: [NSDictionary class]]) {
		if (error) *error = MADQLErrorMake(MADQLErrorBinding, @"E_BINDING",
										   @"A bindings file must contain one JSON object.",
										   @"bind", nil, nil);
		return nil;
	}
	NSDictionary *dictionary = object;
	NSError *validationError = nil;
	if (!MADQLValidateBindingsDictionary(dictionary, &validationError)) {
		if (error) *error = MADQLErrorMake(MADQLErrorBinding, @"E_BINDING",
										   validationError.localizedDescription ?: @"The bindings file is malformed.",
										   @"bind", nil, nil);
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
			if (error) *error = descriptorError;
			return nil;
		}
		sources[name] = descriptor;
	}
	MADCLIBindings *bindings = [[MADCLIBindings alloc] init];
	bindings.path = MADCLICanonicalExistingPath(resolved);
	bindings.sources = sources;
	return bindings;
}

@end

@interface MADCLIDocumentBindings : NSObject
@property (copy, nonatomic) NSString *path;
@property (strong, nonatomic) MADCLIDocument *document;
@property (copy, nonatomic) NSDictionary<NSString *, MADQLSourceDescriptor *> *sources;
@property (copy, nonatomic) NSDictionary<NSString *, NSNumber *> *queryIdentifiers;
@end

@implementation MADCLIDocumentBindings

+ (nullable instancetype)bindingsWithPath:(NSString *)path error:(NSError **)error {
	NSString *resolved = [path isAbsolutePath] ? path : [[NSFileManager defaultManager].currentDirectoryPath stringByAppendingPathComponent: path];
	resolved = resolved.stringByStandardizingPath;
	MADCLIDocument *document = [MADCLIDocument documentWithURL: [NSURL fileURLWithPath: resolved] error: error];
	if (document == nil) {
		if (error && *error == nil) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_INPUT",
									[NSString stringWithFormat: @"The document '%@' could not be read.", path],
									@"bind", nil, nil);
		}
		return nil;
	}
	RptqDocument *model = document.document.activeDocumentModel;
	NSURL *documentURL = [NSURL fileURLWithPath: resolved];
	 NSMutableDictionary<NSString *, MADQLSourceDescriptor *> *sources = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, NSNumber *> *identifiers = [NSMutableDictionary dictionary];

	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		NSObject <MADConnectionsPropertiesProtocol> *stored =
			(NSObject <MADConnectionsPropertiesProtocol> *)database.ownedByUser;
		if (stored == nil) continue;
		for (RptqQuery *query in database.hasQueries) {
			NSString *name = query.name;
			if (name.length == 0) name = documentURL.lastPathComponent.stringByDeletingPathExtension;
			if (sources[name] != nil) {
				if (error) *error = MADQLErrorMake(MADQLErrorBinding, @"E_BINDING",
												   [NSString stringWithFormat: @"The document names more than one source '%@'.", name],
												   @"bind", name, nil);
				return nil;
			}
			NSString *driver = [MADQLSourceDescriptor canonicalDriverTokenForToken: stored.databaseType == MADDatabaseTypeSqlite3 ? @"sqlite3" : [self tokenForStoredDriver: stored]];
			MADQLSourceDescriptor *descriptor = nil;
			if ([driver isEqualToString: @"sqlite3"]) {
				NSURL *fileURL = [MADDatabaseConnectionSqlite3 resolvedDatabaseURLForCredentials: stored
																					documentURL: documentURL];
				if (fileURL == nil) {
					if (error) *error = MADQLErrorMake(MADQLErrorSource, @"E_SOURCE",
													   [NSString stringWithFormat: @"The SQLite source '%@' could not be resolved.", name],
													   @"bind", name, nil);
					return nil;
				}
				descriptor = [[MADQLSourceDescriptor alloc] initWithLogicalName: name
																	driverToken: @"sqlite3"
																		   host: nil
																		   port: 0
																	   database: nil
																	   instance: nil
																	   filePath: fileURL.path];
			} else {
				NSInteger port = stored.port;
				if (port <= 0) port = [MADQLSourceDescriptor defaultPortForDriverToken: driver];
				NSString *instance = [driver isEqualToString: @"sqlserver"] ? stored.server : nil;
				if (instance.length > 0 && [instance isEqualToString: stored.host]) instance = nil;
				descriptor = [[MADQLSourceDescriptor alloc] initWithLogicalName: name
																	driverToken: driver
																		   host: stored.host
																		   port: port
																	   database: stored.database
																	   instance: instance
																	   filePath: nil];
			}
			if (descriptor == nil) {
				if (error) *error = MADQLErrorMake(MADQLErrorBinding, @"E_BINDING",
												   [NSString stringWithFormat: @"The document source '%@' is not representable.", name],
												   @"bind", name, nil);
				return nil;
			}
			sources[name] = descriptor;
			identifiers[name] = @(query.identifier);
		}
	}
	if (sources.count == 0) {
		if (error) *error = MADQLErrorMake(MADQLErrorSource, @"E_SOURCE",
										   @"The document has no source to bind.", @"bind", nil, nil);
		return nil;
	}
	MADCLIDocumentBindings *bindings = [[MADCLIDocumentBindings alloc] init];
	bindings.path = MADCLICanonicalExistingPath(resolved);
	bindings.document = document;
	bindings.sources = sources;
	bindings.queryIdentifiers = identifiers;
	return bindings;
}

+ (NSString *)tokenForStoredDriver:(NSObject <MADConnectionsPropertiesProtocol> *)stored {
	switch (stored.databaseType) {
		case MADDatabaseTypeSqlite3:	return @"sqlite3";
		case MADDatabaseTypeMySQL:		return @"mysql";
		case MADDatabaseTypePostgres:	return @"postgres";
		case MADDatabaseTypeTDS:		return @"sqlserver";
		default:						return @"unknown";
	}
}

@end

#pragma mark - Connection factory and provider


static MADDatabaseConnection *MADCLIUntracedConnectionForSource(MADQLSourceDescriptor *source, NSError **error) {
	if (source.isSQLite) {
		NSFileManager *fileManager = [NSFileManager defaultManager];
		BOOL directory = NO;
		if (![fileManager fileExistsAtPath: source.filePath isDirectory: &directory] || directory) {
			if (error) *error = MADQLErrorMake(MADQLErrorSource, @"E_SOURCE",
											   [NSString stringWithFormat: @"The SQLite file '%@' does not exist.", source.filePath],
											   @"connect", source.logicalName, nil);
			return nil;
		}
		return [[MADDatabaseConnectionSqlite3 alloc] initWithUrl: [NSURL fileURLWithPath: source.filePath]];
	}
	if ([source.driverToken isEqualToString: @"mysql"]) {
		return MADCLIConfigureTransport([[MADDatabaseConnectionMySql alloc] initWithHost: source.host
																				database: source.database
																				 andPort: source.port], source);
	}
	if ([source.driverToken isEqualToString: @"postgres"]) {
		return MADCLIConfigureTransport([[MADDatabaseConnectionPostgres alloc] initWithHost: source.host
																				   database: source.database
																					andPort: source.port], source);
	}
	if ([source.driverToken isEqualToString: @"sqlserver"]) {
		return MADCLIConfigureTransport([[MADDatabaseConnectionSQLServer alloc] initWithHost: source.host
																					 server: source.instance ?: source.host
																				   database: source.database
																					andPort: source.port], source);
	}
	if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
									   [NSString stringWithFormat: @"The driver '%@' is not available.", source.driverToken],
									   @"connect", source.logicalName, nil);
	return nil;
}

@interface MADCLIQueryProvider : NSObject <MADQLSourceConnectionProvider, MADQLSourceCatalog>
@property (copy, nonatomic) NSDictionary<NSString *, MADQLSourceDescriptor *> *sources;
@property (copy, nonatomic) NSDictionary<NSString *, MADCredential *> *credentials;
@property (nonatomic, strong) NSMutableDictionary<NSString *, MADDatabase *> *databases;
@property (nonatomic, strong) NSMutableDictionary<NSString *, id> *connections;
@property (nonatomic, strong) NSMutableDictionary<NSString *, MADDatabaseConnection *> *connectionDescriptors;
/// YES for plan SQL shape: construct connection descriptors without recording source-open.
@property (nonatomic) BOOL suppressConnectionTrace;
@end

@implementation MADCLIQueryProvider

- (instancetype)init {
	if (self = [super init]) {
		_databases = [NSMutableDictionary dictionary];
		_connections = [NSMutableDictionary dictionary];
		_connectionDescriptors = [NSMutableDictionary dictionary];
	}
	return self;
}

- (MADDatabaseConnection *)connectionForSource:(MADQLSourceDescriptor *)source error:(NSError **)error {
	if (self.suppressConnectionTrace) return MADCLIUntracedConnectionForSource(source, error);
	MADDatabaseConnection *cached = self.connectionDescriptors[source.logicalName];
	if (cached != nil) return cached;
	MADDatabaseConnection *connection = MADCLIConnectionForSource(source, error);
	if (connection != nil) self.connectionDescriptors[source.logicalName] = connection;
	return connection;
}

- (MADCredential *)credentialForSource:(MADQLSourceDescriptor *)source error:(NSError **)error {
	if (!source.requiresCredentials) return nil;
	return self.credentials[source.logicalName];
}

- (MADDatabase *)databaseForSource:(MADQLSourceDescriptor *)source error:(NSError **)error {
	MADDatabase *database = self.databases[source.logicalName];
	if (database != nil) return database;
	MADDatabaseConnection *connection = [self connectionForSource: source error: error];
	if (connection == nil) return nil;
	database = [MADDatabase newDatabaseWithConnection: connection];
	if (database == nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
										   [NSString stringWithFormat: @"This build has no %@ driver.", source.driverToken],
										   @"connect", source.logicalName, nil);
		return nil;
	}
	NSError *connectError = nil;
	id dbconn = [database connectWithConnection: connection
									 credentals: self.credentials[source.logicalName]
								connectionError: &connectError];
	if (dbconn == nil) {
		if (error) *error = MADQLErrorWithConnectionFailure(connectError, source.logicalName);
		return nil;
	}
	self.databases[source.logicalName] = database;
	self.connections[source.logicalName] = dbconn;
	return database;
}

- (NSArray<MADQLTableInfo *> *)tablesForSourceNamed:(NSString *)name error:(NSError **)error {
	MADQLSourceDescriptor *source = self.sources[name];
	if (source == nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorSource, @"E_SOURCE",
										   [NSString stringWithFormat: @"The source '%@' has no binding.", name],
										   @"schema", name, nil);
		return nil;
	}
	MADDatabase *database = [self databaseForSource: source error: error];
	if (database == nil) return nil;
	id dbconn = self.connections[name];
	NSArray<MADDatabaseTable *> *tables = [database getTablesFromConnection: dbconn error: error];
	if (tables == nil) return nil;
	NSMutableArray<MADQLTableInfo *> *result = [NSMutableArray array];
	for (MADDatabaseTable *table in tables) {
		NSArray<MADDatabaseField *> *fields = [database fieldsForTable: table.name connection: dbconn error: error];
		if (fields == nil) return nil;
		NSMutableArray<MADQLFieldInfo *> *fieldInfos = [NSMutableArray array];
		for (MADDatabaseField *field in fields) {
			NSString *typeName = NSStringFromMADDataType(field.fieldType);
			static NSString * const prefix = @"MADDataType";
			if ([typeName hasPrefix: prefix]) typeName = [typeName substringFromIndex: prefix.length];
			MADQueryValueKind kind = MADQueryValueKindForTypeName(typeName);
			if (kind == MADQueryValueKindNumber && field.decimals > 0) {
				typeName = [NSString stringWithFormat: @"%@(38,%d)", typeName, (int)field.decimals];
			}
			[fieldInfos addObject: [[MADQLFieldInfo alloc] initWithName: field.name
															   typeName: typeName
																   kind: kind]];
		}
		[result addObject: [[MADQLTableInfo alloc] initWithName: table.name fields: fieldInfos]];
	}
	return result;
}

- (void)closeAll {
	for (NSString *name in self.databases) {
		MADDatabase *database = self.databases[name];
		if ([database respondsToSelector: @selector(closeConnection:)]) {
			[database closeConnection: self.connections[name]];
		}
	}
	[self.databases removeAllObjects];
	[self.connections removeAllObjects];
	[self.connectionDescriptors removeAllObjects];
}

@end

#pragma mark - Shared loading

static NSString *MADCLIReadProgramText(NSString *path, NSError **error) {
	if ([path isEqualToString: @"-"]) {
		NSMutableData *data = [NSMutableData data];
		uint8_t buffer[4096];
		for (;;) {
			size_t count = fread(buffer, 1, sizeof(buffer), stdin);
			if (count > 0) [data appendBytes: buffer length: count];
			if (count < sizeof(buffer)) break;
		}
		NSString *text = [[NSString alloc] initWithData: data encoding: NSUTF8StringEncoding];
		if (text == nil && error) *error = MADQLErrorMake(MADQLErrorInput, @"E_INPUT",
														  @"The program on standard input is not valid UTF-8.",
														  @"parse", nil, nil);
		return text;
	}
	NSError *readError = nil;
	NSString *text = [NSString stringWithContentsOfFile: path encoding: NSUTF8StringEncoding error: &readError];
	if (text == nil && error) {
		*error = MADQLErrorMake(MADQLErrorInput, @"E_INPUT",
								[NSString stringWithFormat: @"The program '%@' could not be read: %@",
								 path, readError.localizedDescription ?: @"unknown error"],
								@"parse", nil, nil);
	}
	return text;
}

static MADQLStatementParseResult *MADCLIParseStatementText(NSString *text, NSError **error) {
	MADQLStatementParseResult *result = MADQLParseStatement(text);
	if (!result.succeeded) {
		if (error) *error = MADQLErrorWithDiagnostics(result.diagnostics, @"parse");
	}
	return result;
}

static MADQLParseResult *MADCLIParseLegacyProgramText(NSString *text, NSError **error) {
	MADQLParseResult *result = MADQLParseProgram(text);
	if (!result.succeeded) {
		if (error) *error = MADQLErrorWithDiagnostics(result.diagnostics, @"parse");
	}
	return result;
}

static MADQLStatementParseResult *MADCLIParseStatementAtPath(NSString *path, NSError **error) {
	NSString *text = MADCLIReadProgramText(path, error);
	if (text == nil) return nil;
	return MADCLIParseStatementText(text, error);
}

static MADQLParseResult *MADCLIParseLegacyProgramAtPath(NSString *path, NSError **error) {
	NSString *text = MADCLIReadProgramText(path, error);
	if (text == nil) return nil;
	return MADCLIParseLegacyProgramText(text, error);
}

static BOOL MADCLIDiagnosticsAreCatalogResolvable(NSArray<MADQLDiagnostic *> *diagnostics) {
	if (diagnostics.count == 0) return NO;
	for (MADQLDiagnostic *diagnostic in diagnostics) {
		if (!([diagnostic.code isEqualToString: @"E_UNSUPPORTED"] &&
			  [diagnostic.reason isEqualToString: @"feature_unavailable"] &&
			  [diagnostic.identifier isEqualToString: @"*"])) {
			return NO;
		}
	}
	return YES;
}


static BOOL MADCLIResolveBindings(MADCLIContext *context,
								  NSString *programPath,
								  NSDictionary<NSString *, MADQLSourceDescriptor *> **outSources,
								  NSString **outCanonicalPath,
								  MADCLICredentialContextKind *outKind,
								  NSDictionary<NSString *, NSNumber *> **outQueryIDs,
								  NSError **error) {
	NSString *bindingsPath = [context.options stringForOptionNamed: @"bindings"];
	NSString *againstPath = [context.options stringForOptionNamed: @"against"];
	if (bindingsPath.length > 0 && againstPath.length > 0) {
		if (error) *error = MADCLIUsageError(@"--bindings and --against are mutually exclusive.");
		return NO;
	}
	if (bindingsPath.length == 0 && againstPath.length == 0 && programPath.length > 0 &&
		![programPath isEqualToString: @"-"]) {
		NSString *adjacent = MADCLIAdjacentBindingsPath(programPath);
		if (adjacent != nil) bindingsPath = adjacent;
	}
	if (bindingsPath.length > 0) {
		MADCLIBindings *bindings = [MADCLIBindings bindingsWithPath: bindingsPath error: error];
		if (bindings == nil) return NO;
		*outSources = bindings.sources;
		*outCanonicalPath = bindings.path;
		*outKind = MADCLICredentialContextKindSourcesFile;
		if (outQueryIDs) *outQueryIDs = @{};
		return YES;
	}
	if (againstPath.length > 0) {
		MADCLIDocumentBindings *bindings = [MADCLIDocumentBindings bindingsWithPath: againstPath error: error];
		if (bindings == nil) return NO;
		*outSources = bindings.sources;
		*outCanonicalPath = bindings.path;
		*outKind = MADCLICredentialContextKindDocument;
		if (outQueryIDs) *outQueryIDs = bindings.queryIdentifiers;
		return YES;
	}
	*outSources = @{};
	*outCanonicalPath = @"";
	*outKind = MADCLICredentialContextKindSourcesFile;
	if (outQueryIDs) *outQueryIDs = @{};
	return YES;
}

NSString *MADCLIAdjacentBindingsPath(NSString *programPath) {
	if (programPath.length == 0 || [programPath isEqualToString: @"-"]) return nil;
	NSString *directory = programPath.stringByDeletingLastPathComponent;
	NSString *candidate = [directory stringByAppendingPathComponent: @"sources.json"];
	BOOL directoryFlag = NO;
	if ([[NSFileManager defaultManager] fileExistsAtPath: candidate isDirectory: &directoryFlag] && !directoryFlag) {
		return candidate;
	}
	return nil;
}

static NSDictionary<NSString *, MADQLSourceDescriptor *> *MADCLICredentialSourcesForBoundStatement(
	NSDictionary<NSString *, MADQLSourceDescriptor *> *sources,
	MADQLBoundStatement * _Nullable bound) {
	NSMutableSet<NSString *> *used = [NSMutableSet set];
	if (bound != nil) {
		for (MADQLBoundNode *node in bound.nodesByID.allValues) {
			if (!node.reachable) continue;
			if (node.sourceName.length > 0) [used addObject: node.sourceName];
		}
	}
	NSMutableDictionary *result = [NSMutableDictionary dictionary];
	BOOL failedBinding = bound != nil && !bound.succeeded;
	for (NSString *name in sources) {
		if (bound != nil && !failedBinding && bound.nodesByID.count > 0 && ![used containsObject: name]) continue;
		if ([sources[name] requiresCredentials]) result[name] = sources[name];
	}
	return result;
}

static NSDictionary<NSString *, MADQLSourceDescriptor *> *MADCLICredentialSourcesLegacy(
	NSDictionary<NSString *, MADQLSourceDescriptor *> *sources,
	MADQLProgram * _Nullable program) {
	NSMutableSet<NSString *> *declared = nil;
	if (program != nil) {
		declared = [NSMutableSet set];
		for (MADQLSourceDeclaration *source in program.sources) {
			if (source.symbol.length > 0) [declared addObject: source.symbol];
		}
	}
	NSMutableDictionary *result = [NSMutableDictionary dictionary];
	for (NSString *name in sources) {
		if (declared != nil && ![declared containsObject: name]) continue;
		if ([sources[name] requiresCredentials]) result[name] = sources[name];
	}
	return result;
}

static NSArray<NSDictionary *> *MADCLIDiagnosticJSONObjects(NSArray<MADQLDiagnostic *> *diagnostics,
														  BOOL includeQuery) {
	NSMutableArray *objects = [NSMutableArray arrayWithCapacity: diagnostics.count];
	for (MADQLDiagnostic *diagnostic in diagnostics) {
		NSMutableDictionary *object = [NSMutableDictionary dictionary];
		object[@"code"] = diagnostic.code;
		object[@"message"] = diagnostic.message;
		if (diagnostic.messageId.length > 0) object[@"messageId"] = diagnostic.messageId;
		if (diagnostic.reason.length > 0) object[@"reason"] = diagnostic.reason;
		if (diagnostic.phase.length > 0) object[@"phase"] = diagnostic.phase;
		if (diagnostic.severity.length > 0) object[@"severity"] = diagnostic.severity;
		if (includeQuery && diagnostic.querySymbol.length > 0) object[@"query"] = diagnostic.querySymbol;
		if (diagnostic.nodePath.length > 0) object[@"node"] = diagnostic.nodePath;
		if (diagnostic.identifier.length > 0) object[@"identifier"] = diagnostic.identifier;
		if (diagnostic.span != nil && diagnostic.span.startByte != NSNotFound) {
			object[@"span"] = @{ @"startByte": @(diagnostic.span.startByte),
								 @"endByte": @(diagnostic.span.endByte) };
		}
		if (diagnostic.relatedSpan != nil && diagnostic.relatedSpan.startByte != NSNotFound) {
			object[@"relatedSpan"] = @{ @"startByte": @(diagnostic.relatedSpan.startByte),
										@"endByte": @(diagnostic.relatedSpan.endByte) };
		}
		[objects addObject: object];
	}
	return objects;
}

static BOOL MADCLIValidateAuthOptionsWithoutLive(MADCLIContext *context, NSError **error) {
	for (NSString *authOption in @[ @"store", @"credential-map", @"credential-dir",
									@"prompt", @"credentials-stdin", @"password-stdin",
									@"user", @"expect-endpoint" ]) {
		if (![context.options hasOptionNamed: authOption]) continue;
		MADCLICredentialRequest *validation = [[MADCLICredentialRequest alloc] init];
		return MADCLIApplyAuthOptions(context, validation, error);
	}
	return YES;
}

static MADQLExecutionOptions *MADCLIExecutionOptionsFromContext(MADCLIContext *context, NSError **error) {
	MADQLExecutionOptions *options = [[MADQLExecutionOptions alloc] init];
	NSNumber *timeout = [context.options integerForOptionNamed: @"timeout-ms" minimum: 1 maximum: 86400000 error: error];
	if (timeout != nil) options.timeout = timeout.doubleValue / 1000.0;
	NSNumber *maxRows = [context.options integerForOptionNamed: @"max-rows" minimum: 1 maximum: NSIntegerMax error: error];
	if (maxRows != nil) options.maximumRows = (NSUInteger)maxRows.unsignedLongLongValue;
	NSNumber *maxBytes = [context.options integerForOptionNamed: @"max-bytes" minimum: 1 maximum: NSIntegerMax error: error];
	if (maxBytes != nil) options.maximumBytes = (unsigned long long)maxBytes.longLongValue;
	NSNumber *maxTemp = [context.options integerForOptionNamed: @"max-temp-bytes" minimum: 1 maximum: NSIntegerMax error: error];
	if (maxTemp != nil) options.maximumTemporaryBytes = (unsigned long long)maxTemp.longLongValue;
	return (error == NULL || *error == nil) ? options : nil;
}

static MADQueryResult *MADCLIPageRows(MADQueryResult *result,
									  NSArray<NSString *> *columns,
									  NSUInteger offset,
									  NSUInteger limit,
									  BOOL limitExplicit,
									  NSError **error) {
	NSArray<MADQueryColumn *> *selected = MADCLIColumnsForResult(result, columns, error);
	if (selected == nil) return nil;
	NSMutableArray<NSNumber *> *indexes = [NSMutableArray arrayWithCapacity: selected.count];
	for (MADQueryColumn *column in selected) {
		[indexes addObject: @([result indexOfColumnWithKey: column.key])];
	}
	NSUInteger total = result.returned;
	if (offset > total) offset = total;
	NSUInteger end = total;
	if (limitExplicit) end = offset + MIN(limit, total - offset);
	BOOL identity = (indexes.count == result.columns.count);
	if (identity) {
		for (NSUInteger i = 0; i < indexes.count; i++) {
			if (indexes[i].unsignedIntegerValue != i) {
				identity = NO;
				break;
			}
		}
	}
	if (identity && offset == 0 && end == total) {
		return result;
	}
	MADCLIResultPageSource *page = [[MADCLIResultPageSource alloc] init];
	page.source = result;
	page.indexes = [indexes copy];
	page.offset = offset;
	page.count = end - offset;
	return [[MADQueryResult alloc] initWithColumns: selected
										  rowCount: result.rowCount
										 rowSource: page
										 truncated: (offset > 0 || end < total || result.truncated)];
}

static BOOL MADCLIValidateDisplayOptions(MADCLIContext *context, NSString *format, NSError **error) {
	BOOL table = [format isEqualToString: @"table"] || [format isEqualToString: @"text"];
	if (!table) {
		if ([context.options hasOptionNamed: @"vertical"] || [context.options hasOptionNamed: @"width"]) {
			if (error) *error = MADCLIUsageError(@"--vertical and --width apply only to the table and text formats.");
			return NO;
		}
	}
	return YES;
}

static NSString * _Nullable MADCLIStagingPathBeside(NSString *destination) {
	NSString *parent = destination.stringByDeletingLastPathComponent;
	if (parent.length == 0) parent = @".";
	for (int attempt = 0; attempt < 32; attempt++) {
		NSString *candidate = [parent stringByAppendingPathComponent:
			[NSString stringWithFormat: @".mad-run-%@.part", NSUUID.UUID.UUIDString.lowercaseString]];
		if (![[NSFileManager defaultManager] fileExistsAtPath: candidate]) return candidate;
	}
	return nil;
}

static MADCLIOutcome *MADCLIWriteQueryResult(MADCLIContext *context,
											 MADQueryResult *result,
											 NSString *format,
											 NSError **error) {
	NSString *outPath = [context.options stringForOptionNamed: @"out"];
	BOOL noClobber = [context.options hasOptionNamed: @"no-clobber"];
	NSString *resolvedOut = outPath.length > 0 ? [context resolvePath: outPath] : nil;
	BOOL toDestination = resolvedOut.length > 0 && ![resolvedOut isEqualToString: @"-"];
	if (!context.jsonRequested && [format isEqualToString: @"json"] &&
		[resolvedOut isEqualToString: @"-"]) {
		if (error) *error = MADCLIUsageError(@"--format json is not streamable; use ndjson for --out -.");
		return nil;
	}
	if (toDestination && noClobber && [[NSFileManager defaultManager] fileExistsAtPath: resolvedOut]) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_CONFLICT",
										   [NSString stringWithFormat: @"The destination '%@' already exists.", resolvedOut],
										   @"output", nil, nil);
		return nil;
	}
	__block NSUInteger nextRowIndex = 0;
	NSUInteger rowCount = result.returned;
	MADCLINextRow nextRow = ^NSArray * _Nullable(NSError * _Nullable __autoreleasing *rowError) {
		if (nextRowIndex >= rowCount) return nil;
		NSArray *row = [result rowAtIndex: nextRowIndex++];
		if (row == nil) {
			if (rowError != NULL) {
				NSError *readError = [result rowReadError];
				*rowError = readError ?: [NSError errorWithDomain: MADCLIOutputErrorDomain
															 code: MADCLIOutputErrorSerialization
														 userInfo: @{ NSLocalizedDescriptionKey: @"A result row could not be read." }];
			}
			return nil;
		}
		return row;
	};
	NSString *rowsMarker = [NSString stringWithFormat: @"__MADCLI_ROWS_%@__", NSUUID.UUID.UUIDString];
	NSDictionary *resultShell = [MADCLIRowWriter JSONShellObjectForColumns: result.columns
																 rowCount: result.rowCount
																 returned: result.returned
																truncated: result.truncated
															   rowsMarker: rowsMarker];

	if (context.jsonRequested) {
		if (toDestination) {
			NSString *stagedPath = MADCLIStagingPathBeside(resolvedOut);
			if (stagedPath == nil) {
				if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
												   [NSString stringWithFormat: @"A staging file for '%@' could not be named.", resolvedOut],
												   @"output", nil, nil);
				return nil;
			}
			FILE *file = MADCLIOpenBinaryFile(stagedPath);
			if (file == NULL) {
				if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
												   [NSString stringWithFormat: @"The destination '%@' could not be written.", resolvedOut],
												   @"output", nil, nil);
				return nil;
			}
			NSError *writeError = [MADCLIRowWriter writeJSONForColumns: result.columns
														   shellObject: resultShell
															rowsMarker: rowsMarker
															   nextRow: nextRow
																toFile: file];
			if (fclose(file) != 0 && writeError == nil) {
				writeError = [NSError errorWithDomain: MADCLIOutputErrorDomain
												 code: MADCLIOutputErrorWrite
											 userInfo: @{ NSLocalizedDescriptionKey: @"The destination could not be flushed." }];
			}
			if (writeError == nil) {
				NSError *replaceError = nil;
				if (!MADCLIReplaceOutputFile([NSURL fileURLWithPath: stagedPath],
											 [NSURL fileURLWithPath: resolvedOut],
											 &replaceError)) {
					writeError = replaceError;
				}
			}
			if (writeError != nil) {
				[[NSFileManager defaultManager] removeItemAtPath: stagedPath error: NULL];
				if (error) *error = writeError;
				return nil;
			}
			NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath: resolvedOut error: NULL];
			return [MADCLIOutcome successWithBody: @{ @"path": resolvedOut,
													  @"format": @"json",
													  @"bytes": attributes[NSFileSize] ?: @0,
													  @"rowCount": @(result.rowCount),
													  @"returned": @(result.returned) }];
		}
		MADCLIOutcome *shellOutcome = [MADCLIOutcome successWithBody: resultShell];
		NSDictionary *envelopeShell = [shellOutcome envelopeForCommand: context.commandPath];
		MADCLIOutcome *outcome = [MADCLIOutcome success];
		outcome.JSONStreamWriter = ^BOOL(FILE *output, NSError * _Nullable __autoreleasing *streamError) {
			NSError *writeError = MADCLIWriteContentAtomicallyToStdout(output, ^NSError * _Nullable(FILE *file) {
				return [MADCLIRowWriter writeJSONForColumns: result.columns
												shellObject: envelopeShell
												 rowsMarker: rowsMarker
													nextRow: nextRow
													 toFile: file];
			});
			if (writeError != nil) {
				if (streamError != NULL) *streamError = writeError;
				return NO;
			}
			return YES;
		};
		return outcome;
	}

	FILE *file = stdout;
	NSString *stagedPath = nil;
	if (toDestination) {
		stagedPath = MADCLIStagingPathBeside(resolvedOut);
		if (stagedPath == nil) {
			if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
											   [NSString stringWithFormat: @"A staging file for '%@' could not be named.", resolvedOut],
											   @"output", nil, nil);
			return nil;
		}
		file = MADCLIOpenBinaryFile(stagedPath);
		if (file == NULL) {
			if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
											   [NSString stringWithFormat: @"The destination '%@' could not be written.", resolvedOut],
											   @"output", nil, nil);
			return nil;
		}
	}
	NSError *writeError = nil;
	if ([format isEqualToString: @"json"]) {
		writeError = [MADCLIRowWriter writeJSONForColumns: result.columns
											  shellObject: resultShell
											   rowsMarker: rowsMarker
												  nextRow: nextRow
												   toFile: file];
	} else if ([format isEqualToString: @"ndjson"]) {
		writeError = [MADCLIRowWriter writeNDJSONForColumns: result.columns
													rowCount: result.rowCount
												   truncated: result.truncated
													 nextRow: nextRow
													  toFile: file];
	} else if ([format isEqualToString: @"csv"]) {
		writeError = [MADCLIRowWriter writeCSVForColumns: result.columns
												 nextRow: nextRow
												  toFile: file];
	} else {
		MADCLIRowOptions *options = [[MADCLIRowOptions alloc] init];
		options.format = [format isEqualToString: @"text"] ? MADCLIRowFormatText : MADCLIRowFormatTable;
		NSNumber *limit = nil;
		BOOL explicitLimit = [context.options hasOptionNamed: @"limit"];
		if (explicitLimit) {
			NSError *limitError = nil;
			limit = [context.options integerForOptionNamed: @"limit" minimum: 0 maximum: NSIntegerMax error: &limitError];
			if (limit == nil) { if (file != stdout) fclose(file); if (stagedPath != nil) [[NSFileManager defaultManager] removeItemAtPath: stagedPath error: NULL]; if (error) *error = limitError; return nil; }
			options.displayLimit = limit.integerValue;
		}
		options.displayLimitIsExplicit = explicitLimit;
		NSError *offsetError = nil;
		NSNumber *offset = [context.options integerForOptionNamed: @"offset" minimum: 0 maximum: NSIntegerMax error: &offsetError];
		if (offsetError != nil) { if (file != stdout) fclose(file); if (stagedPath != nil) [[NSFileManager defaultManager] removeItemAtPath: stagedPath error: NULL]; if (error) *error = offsetError; return nil; }
		options.offset = offset.unsignedIntegerValue;
		options.selectedColumnKeys = [context.options stringForOptionNamed: @"columns"] ?
			[[context.options stringForOptionNamed: @"columns"] componentsSeparatedByString: @","] : nil;
		NSError *widthError = nil;
		NSNumber *width = [context.options integerForOptionNamed: @"width" minimum: 1 maximum: 4096 error: &widthError];
		if (widthError != nil) { if (file != stdout) fclose(file); if (stagedPath != nil) [[NSFileManager defaultManager] removeItemAtPath: stagedPath error: NULL]; if (error) *error = widthError; return nil; }
		options.width = width.unsignedIntegerValue;
		options.vertical = [context.options hasOptionNamed: @"vertical"];
		options.color = context.color && [format isEqualToString: @"table"];
		writeError = [MADCLIRowWriter writeResult: result options: options toFile: file];
	}
	if (file != stdout) {
		if (fclose(file) != 0 && writeError == nil) {
			writeError = [NSError errorWithDomain: MADCLIOutputErrorDomain code: MADCLIOutputErrorWrite userInfo: @{
				NSLocalizedDescriptionKey: @"The destination could not be flushed." }];
		}
	}
	if (writeError == nil && stagedPath != nil) {
		NSError *replaceError = nil;
		if (!MADCLIReplaceOutputFile([NSURL fileURLWithPath: stagedPath],
									 [NSURL fileURLWithPath: resolvedOut],
									 &replaceError)) {
			writeError = replaceError;
		}
	}
	if (writeError != nil) {
		if (stagedPath != nil) [[NSFileManager defaultManager] removeItemAtPath: stagedPath error: NULL];
		if (error) *error = writeError;
		return nil;
	}
	if (toDestination) {
		NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath: resolvedOut error: NULL];
		return [MADCLIOutcome successWithBody: @{ @"path": resolvedOut,
												  @"format": format,
												  @"bytes": attributes[NSFileSize] ?: @0,
												  @"rowCount": @(result.rowCount),
												  @"returned": @(result.returned) }];
	}
	return [MADCLIOutcome success];
}

static NSString *MADCLIOutputFormatFromContext(MADCLIContext *context, NSError **error) {
	NSString *token = [context.options stringForOptionNamed: @"format"];
	if (token.length == 0) return context.jsonRequested ? @"json" : @"table";
	NSString *canonical = [MADCLIRowWriter formatNameForToken: token];
	if (canonical == nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
										   [NSString stringWithFormat: @"'%@' is not a row format; use table, text, csv, json or ndjson.", token],
										   @"parse", nil, nil);
		return nil;
	}
	if (context.jsonRequested && ![canonical isEqualToString: @"json"]) {
		if (error) *error = MADCLIUsageError(@"--json and a non-JSON --format cannot share stdout.");
		return nil;
	}
	return canonical;
}

#pragma mark - run

static NSError *MADCLIQueryReasonError(MADQLErrorCode code, NSString *diagnostic, NSString *message,
									   NSString *phase, NSString *reason) {
	NSError *error = MADQLErrorMake(code, diagnostic, message, phase, nil, nil);
	NSMutableDictionary *userInfo = [error.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
	if (reason.length > 0) userInfo[MADQLReasonErrorKey] = reason;
	return [NSError errorWithDomain: error.domain code: error.code userInfo: userInfo];
}

static NSDictionary<NSString *, id> * _Nullable MADCLIParseParameterOptions(MADCLIContext *context, NSError **error) {
	NSArray<NSString *> *params = [context.options stringsForOptionNamed: @"param"];
	NSString *paramsPath = [context.options stringForOptionNamed: @"params"];
	if (params.count == 0 && paramsPath.length == 0) return @{};
	NSMutableDictionary<NSString *, id> *values = [NSMutableDictionary dictionary];
	NSMutableSet<NSString *> *folds = [NSMutableSet set];
	NSMutableArray<NSString *> *duplicateNames = [NSMutableArray array];
	if (paramsPath.length > 0) {
		NSString *resolved = [context resolvePath: paramsPath];
		NSError *readError = nil;
		id object = MADCLIStrictJSONObjectFromFile(resolved, &readError);
		if (![object isKindOfClass: [NSDictionary class]]) {
			if (error) {
				*error = MADQLErrorMake(MADQLErrorInput, @"E_INPUT",
										readError.localizedDescription ?: @"The parameter file must contain one JSON object.",
										@"parse", nil, nil);
			}
			return nil;
		}
		for (id key in object) {
			if (![key isKindOfClass: [NSString class]] || [(NSString *)key length] == 0) {
				if (error) *error = MADCLIQueryReasonError(MADQLErrorBinding, @"E_BINDING",
														   @"A parameter binding must have a nonempty parameter name.",
														   @"bind", @"invalid_parameter_binding");
				return nil;
			}
			NSString *fold = [(NSString *)key lowercaseString];
			if ([folds containsObject: fold]) {
				[duplicateNames addObject: key];
				continue;
			}
			[folds addObject: fold];
			values[key] = object[key];
		}
	}
	for (NSString *item in params) {
		NSRange equals = [item rangeOfString: @"="];
		if (equals.location == NSNotFound || equals.location == 0) {
			if (error) *error = MADCLIUsageError(@"--param expects NAME=JSON.");
			return nil;
		}
		NSString *name = [item substringToIndex: equals.location];
		NSString *json = [item substringFromIndex: equals.location + 1];
		NSString *wrapped = [NSString stringWithFormat: @"{\"value\":%@}", json];
		NSData *data = [wrapped dataUsingEncoding: NSUTF8StringEncoding];
		NSError *jsonError = nil;
		id parsed = data != nil ? MADCLIStrictJSONObjectFromData(data, &jsonError) : nil;
		if (![parsed isKindOfClass: [NSDictionary class]] || ((NSDictionary *)parsed)[@"value"] == nil) {
			if (error) {
				*error = MADQLErrorMake(MADQLErrorInput, @"E_INPUT",
										[NSString stringWithFormat: @"--param %@ is not valid JSON.", name],
										@"parse", nil, nil);
			}
			return nil;
		}
		NSString *fold = [name lowercaseString];
		if ([folds containsObject: fold]) {
			[duplicateNames addObject: name];
			continue;
		}
		[folds addObject: fold];
		values[name] = ((NSDictionary *)parsed)[@"value"];
	}
	if (duplicateNames.count > 0) {
		if (error) {
			*error = MADCLIQueryReasonError(MADQLErrorBinding, @"E_BINDING",
											[NSString stringWithFormat: @"The parameter '%@' is bound more than once.",
											 duplicateNames.firstObject],
											@"bind", @"duplicate_parameter");
		}
		return nil;
	}
	return [values copy];
}

static BOOL MADCLIValidateParameterOptions(MADCLIContext *context,
										   MADQLStatement *statement,
										   BOOL requireAll,
										   NSDictionary<NSString *, id> * _Nullable * _Nullable outValues,
										   NSError **error) {
	NSDictionary<NSString *, id> *values = MADCLIParseParameterOptions(context, error);
	if (values == nil) return NO;
	if (!MADQLValidateParameterValues(statement, values, requireAll, error)) return NO;
	if (outValues != NULL) *outValues = values;
	return YES;
}

static MADCLIOutcome *MADCLIRunCommand(MADCLIContext *context, NSError **error) {
	NSString *programPath = context.operands.firstObject;
	BOOL programFromStdin = [programPath isEqualToString: @"-"];
	if (programFromStdin && ([context.options hasOptionNamed: @"credentials-stdin"] ||
							 [context.options hasOptionNamed: @"password-stdin"])) {
		if (error) *error = MADCLIUsageError(@"The program and a credential input cannot share standard input.");
		return nil;
	}
	NSString *resolvedProgram = [context resolvePath: programPath];
	MADQLStatementParseResult *parsed = MADCLIParseStatementAtPath(resolvedProgram, error);
	if (parsed == nil) return nil;
	if (!parsed.succeeded) {
		if (error) *error = MADQLErrorWithDiagnostics(parsed.diagnostics, @"parse");
		return nil;
	}

	NSString *format = MADCLIOutputFormatFromContext(context, error);
	if (format == nil) return nil;
	if (!MADCLIValidateDisplayOptions(context, format, error)) return nil;
	MADQLExecutionOptions *options = MADCLIExecutionOptionsFromContext(context, error);
	if (options == nil) return nil;
	NSDictionary<NSString *, id> *parameterValues = nil;
	if (!MADCLIValidateParameterOptions(context, parsed.statement, YES, &parameterValues, error)) return nil;
	options.parameterValues = parameterValues.count > 0 ? parameterValues : nil;
	if ([context.options hasOptionNamed: @"limit"]) {
		NSError *limitError = nil;
		if ([context.options integerForOptionNamed: @"limit" minimum: 0 maximum: NSIntegerMax error: &limitError] == nil) {
			if (error) *error = limitError;
			return nil;
		}
	}
	NSError *offsetError = nil;
	NSNumber *earlyOffset = @0;
	if ([context.options hasOptionNamed: @"offset"]) {
		earlyOffset = [context.options integerForOptionNamed: @"offset" minimum: 0 maximum: NSIntegerMax error: &offsetError];
		if (earlyOffset == nil) {
			if (error) *error = offsetError;
			return nil;
		}
	}
	if (earlyOffset.unsignedIntegerValue > 0 && parsed.statement.rootQuery.orderByKeys.count == 0) {
		if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
										   @"--offset needs an explicit ORDER BY in the root query.",
										   @"parse", nil, nil);
		return nil;
	}
	NSString *outOption = [context.options stringForOptionNamed: @"out"];
	if (outOption.length > 0 && ![outOption isEqualToString: @"-"] &&
		[context.options hasOptionNamed: @"no-clobber"]) {
		NSString *resolvedOut = [context resolvePath: outOption];
		if ([[NSFileManager defaultManager] fileExistsAtPath: resolvedOut]) {
			if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_CONFLICT",
											   [NSString stringWithFormat: @"The destination '%@' already exists.", resolvedOut],
											   @"output", nil, nil);
			return nil;
		}
	}

	NSDictionary<NSString *, MADQLSourceDescriptor *> *sources = nil;
	NSString *canonicalPath = nil;
	MADCLICredentialContextKind kind = MADCLICredentialContextKindSourcesFile;
	NSDictionary<NSString *, NSNumber *> *queryIDs = nil;
	if (!MADCLIResolveBindings(context, resolvedProgram, &sources, &canonicalPath, &kind, &queryIDs, error)) {
		return nil;
	}

	MADQLBoundStatement *bound = [MADQLBinder bindStatement: parsed.statement bindings: sources catalog: nil];
	BOOL needsCatalogRebind = NO;
	if (!bound.succeeded) {
		if (!MADCLIDiagnosticsAreCatalogResolvable(bound.diagnostics) || sources.count == 0) {
			NSError *diagnostics = MADQLErrorWithDiagnostics(bound.diagnostics, @"check");
			if (error) *error = diagnostics;
			return nil;
		}
		needsCatalogRebind = YES;
	}
	// SQLite field kinds decide exact-decimal versus integer/text lowering; read
	// the local catalog so the binder does not classify numeric source queries
	// as source-local without type information.
	if (!needsCatalogRebind) {
		for (MADQLSourceDescriptor *source in sources.allValues) {
			if (source.isSQLite) { needsCatalogRebind = YES; break; }
		}
	}
	MADCLICredentialRequest *request = [[MADCLICredentialRequest alloc] init];
	request.sources = MADCLICredentialSourcesForBoundStatement(sources, bound);
	request.kind = kind;
	request.canonicalPath = canonicalPath;
	request.queryIdentifiers = queryIDs ?: @{};
	if (!MADCLIApplyAuthOptions(context, request, error)) return nil;
	NSDictionary<NSString *, MADCredential *> *credentials = MADCLIResolveSourceCredentials(context, request, error);
	if (credentials == nil) return nil;

	MADCLIQueryProvider *provider = [[MADCLIQueryProvider alloc] init];
	provider.sources = sources;
	provider.credentials = credentials;
	if (needsCatalogRebind) {
		MADQLBoundStatement *liveBound = [MADQLBinder bindStatement: parsed.statement
															bindings: sources
															 catalog: provider];
		if (!liveBound.succeeded) {
			[provider closeAll];
			if (error) *error = MADQLErrorWithDiagnostics(liveBound.diagnostics, @"check");
			return nil;
		}
		bound = liveBound;
	}
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithBoundStatement: bound
																	bindings: sources
																	provider: provider
																	 options: options];
	MADQueryResult *result = nil;
	// A SIGINT cancels the executor cooperatively, so its workspace and source
	// sessions are closed and the process returns 130 rather than dying mid-row.
	// Windows has no POSIX signal/dispatch-source pairing; Ctrl-C terminates the
	// process there, which is the documented platform difference.
#if !defined(_WIN32)
	__block dispatch_source_t interruptSource = nil;
	sig_t previousInterrupt = signal(SIGINT, SIG_IGN);
	if (previousInterrupt != SIG_ERR) {
		interruptSource = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGINT, 0,
												 dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0));
		if (interruptSource != nil) {
			dispatch_source_set_event_handler(interruptSource, ^{ [options cancel]; });
			dispatch_resume(interruptSource);
		}
	}
	MADCLITestTraceEvent(@"run-execute", @"run");
#endif
	@try {
		result = [executor executeWithError: error];
	} @finally {
#if !defined(_WIN32)
		if (interruptSource != nil) dispatch_source_cancel(interruptSource);
		if (previousInterrupt != SIG_ERR) signal(SIGINT, previousInterrupt);
#endif
		[provider closeAll];
	}
	if (result == nil) return nil;

	BOOL limitExplicit = [context.options hasOptionNamed: @"limit"];
	NSNumber *limit = nil;
	if (limitExplicit) {
		limit = [context.options integerForOptionNamed: @"limit" minimum: 0 maximum: NSIntegerMax error: error];
		if (limit == nil) return nil;
	}
	NSNumber *offset = [context.options integerForOptionNamed: @"offset" minimum: 0 maximum: NSIntegerMax error: error];
	if (offset == nil) offset = @0;
	NSArray<NSString *> *columns = [context.options stringForOptionNamed: @"columns"] ?
		[[context.options stringForOptionNamed: @"columns"] componentsSeparatedByString: @","] : nil;

	if (offset.unsignedIntegerValue > 0) {
		MADQLBoundNode *root = bound.nodesByID[bound.rootNodeID];
		if (root.orderKeys.count == 0) {
			if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
											   @"--offset needs an explicit ORDER BY in the root query.",
											   @"parse", nil, root.nodeID);
			return nil;
		}
	}
	BOOL dataFormat = [format isEqualToString: @"csv"] || [format isEqualToString: @"json"] ||
		[format isEqualToString: @"ndjson"];
	if (dataFormat) {
		result = MADCLIPageRows(result, columns, offset.unsignedIntegerValue,
								limitExplicit ? limit.unsignedIntegerValue : result.returned,
								limitExplicit, error);
		if (result == nil) return nil;
	} else if (columns.count > 0) {
		result = MADCLIPageRows(result, columns, 0, result.returned, NO, error);
		if (result == nil) return nil;
	}

	MADCLIOutcome *outcome = MADCLIWriteQueryResult(context, result, format, error);
	if (outcome == nil) return nil;
	if (context.verbose && !context.quiet) {
		NSMutableSet<NSString *> *usedSources = [NSMutableSet set];
		for (MADQLBoundNode *node in bound.orderedNodes) {
			if (node.sourceName.length > 0) [usedSources addObject: node.sourceName];
		}
		[context writeErrorLine: [NSString stringWithFormat: @"executed %lu rows from %lu %@",
								  (unsigned long)result.rowCount,
								  (unsigned long)usedSources.count,
								  usedSources.count == 1 ? @"source" : @"sources"]];
	}
	return outcome;
}


#pragma mark - Snapshot catalog

@interface MADCLISnapshotCatalog : NSObject <MADQLSourceCatalog>
@property (copy, nonatomic) NSDictionary<NSString *, MADCLISourceSnapshot *> *snapshots;
- (instancetype)initWithSnapshots:(NSDictionary<NSString *, MADCLISourceSnapshot *> *)snapshots;
@end

@implementation MADCLISnapshotCatalog
- (instancetype)initWithSnapshots:(NSDictionary<NSString *, MADCLISourceSnapshot *> *)snapshots {
	if (self = [super init]) _snapshots = snapshots;
	return self;
}
- (NSArray<MADQLTableInfo *> *)tablesForSourceNamed:(NSString *)name error:(NSError **)error {
	MADCLISourceSnapshot *snapshot = self.snapshots[name];
	if (snapshot == nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorSource, @"E_SOURCE",
			[NSString stringWithFormat: @"The source '%@' has no captured schema.", name], @"snapshot", name, nil);
		return nil;
	}
	NSMutableArray<MADQLTableInfo *> *tables = [NSMutableArray array];
	for (MADCLISnapshotTable *table in snapshot.tables) {
		NSMutableArray<MADQLFieldInfo *> *fields = [NSMutableArray array];
		for (MADCLISnapshotField *field in table.fields) {
			NSString *typeName = field.typeName;
			MADQueryValueKind kind = MADQueryValueKindForTypeName(typeName);
			if (kind == MADQueryValueKindNumber && field.scale > 0) {
				typeName = [NSString stringWithFormat: @"%@(38,%d)", typeName, (int)field.scale];
			}
			[fields addObject: [[MADQLFieldInfo alloc] initWithName: field.name
															 typeName: typeName
																 kind: kind]];
		}
		NSString *tableName = table.name.count > 0
			? [table.name componentsJoinedByString: @"."]
			: (table.displayName ?: @"");
		[tables addObject: [[MADQLTableInfo alloc] initWithName: tableName
														fields: fields]];
	}
	return tables;
}
@end

#pragma mark - Exported helpers

BOOL MADCLIValidateParameterOptionsForStatement(MADCLIContext *context,
												 MADQLStatement *statement,
												 BOOL requireAll,
												 NSDictionary<NSString *, id> * _Nullable * _Nullable outValues,
												 NSError **error) {
	return MADCLIValidateParameterOptions(context, statement, requireAll, outValues, error);
}

id<MADQLSourceCatalog> MADCLICatalogWithSnapshots(NSDictionary *snapshots) {
	return [[MADCLISnapshotCatalog alloc] initWithSnapshots: snapshots ?: @{}];
}

id<MADQLSourceConnectionProvider> MADCLIQueryProviderCreate(NSDictionary<NSString *, MADQLSourceDescriptor *> *sources,
															 NSDictionary<NSString *, MADCredential *> *credentials) {
	MADCLIQueryProvider *provider = [[MADCLIQueryProvider alloc] init];
	provider.sources = sources ?: @{};
	provider.credentials = credentials ?: @{};
	return provider;
}

#pragma mark - check

static BOOL MADCLITextStartsWithLegacyHeader(NSString *text) {
	NSData *data = [text dataUsingEncoding: NSUTF8StringEncoding];
	const uint8_t *bytes = data.bytes;
	NSUInteger length = data.length;
	NSUInteger i = 0;
	for (;;) {
		BOOL skipped = NO;
		while (i < length && (bytes[i] == ' ' || bytes[i] == '\t' || bytes[i] == '\r' || bytes[i] == '\n')) { i++; skipped = YES; }
		if (i + 1 < length && bytes[i] == '-' && bytes[i + 1] == '-') {
			i += 2;
			while (i < length && bytes[i] != '\n' && bytes[i] != '\r') i++;
			skipped = YES;
			continue;
		}
		if (i + 1 < length && bytes[i] == '/' && bytes[i + 1] == '*') {
			i += 2;
			while (i + 1 < length && !(bytes[i] == '*' && bytes[i + 1] == '/')) i++;
			if (i + 1 < length) i += 2; else i = length;
			skipped = YES;
			continue;
		}
		if (!skipped) break;
	}
	if (i + 5 > length) return NO;
	const char word[5] = { 'M', 'A', 'D', 'Q', 'L' };
	for (NSUInteger k = 0; k < 5; k++) {
		uint8_t b = bytes[i + k];
		if (b >= 'a' && b <= 'z') b = (uint8_t)(b - 'a' + 'A');
		if (b != (uint8_t)word[k]) return NO;
	}
	if (i + 5 == length) return YES;
	uint8_t next = bytes[i + 5];
	BOOL identifier = (next >= 'A' && next <= 'Z') || (next >= 'a' && next <= 'z') ||
					  (next >= '0' && next <= '9') || next == '_';
	return !identifier;
}

static NSDictionary<NSString *, MADCLISourceSnapshot *> *MADCLILoadSnapshotsForSources(
	MADCLIContext *context,
	NSArray<NSString *> *snapshotPaths,
	NSDictionary<NSString *, MADQLSourceDescriptor *> *sources,
	NSError **error) {
	for (NSString *option in @[ @"store", @"credential-map", @"credential-dir", @"prompt",
								@"credentials-stdin", @"password-stdin", @"user", @"expect-endpoint",
								@"transport", @"server-name", @"trust", @"ca" ]) {
		if ([context.options hasOptionNamed: option]) {
			if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_USAGE",
											   @"A snapshot check is offline; omit AUTH, --live and TLS options.",
											   @"check", nil, nil);
			return nil;
		}
	}
	NSMutableDictionary<NSString *, MADCLISourceSnapshot *> *snapshots = [NSMutableDictionary dictionary];
	for (NSString *path in snapshotPaths) {
		NSString *resolved = [context resolvePath: path];
		NSData *data = [NSData dataWithContentsOfURL: [NSURL fileURLWithPath: resolved] options: 0 error: NULL];
		NSError *readError = nil;
		MADCLISourceSnapshot *snapshot = data != nil ? MADCLISnapshotFromData(data, &readError) : nil;
		if (snapshot == nil) {
			if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_INPUT",
											   [NSString stringWithFormat: @"The snapshot '%@' could not be read: %@",
												path, readError.localizedDescription ?: @"unknown error"],
											   @"snapshot", nil, nil);
			return nil;
		}
		if (snapshot.logicalName.length == 0) {
			if (sources.count == 1) snapshot.logicalName = sources.allKeys.firstObject;
		}
		if (snapshot.logicalName.length == 0 || sources[snapshot.logicalName] == nil) {
			if (error) *error = MADQLErrorMake(MADQLErrorBinding, @"E_BINDING",
											   [NSString stringWithFormat: @"The snapshot '%@' does not name a bound source.", path],
											   @"snapshot", snapshot.logicalName, nil);
			return nil;
		}
		if (snapshots[snapshot.logicalName] != nil) {
			if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_DUPLICATE",
											   [NSString stringWithFormat: @"More than one snapshot names '%@'.", snapshot.logicalName],
											   @"snapshot", snapshot.logicalName, nil);
			return nil;
		}
		snapshots[snapshot.logicalName] = snapshot;
	}
	return snapshots;
}

static MADCLIOutcome *MADCLICheckLegacyForSaveCommand(MADCLIContext *context,
													 NSString *text,
													 BOOL liveRequested,
													 NSArray<NSString *> *snapshotPaths,
													 NSError **error) {
	if ([context.options hasOptionNamed: @"param"] || [context.options hasOptionNamed: @"params"]) {
		if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
										   @"Legacy MADQL 1 programs have no parameter declarations; --param and --params apply to standalone MADQL and revision-5 MADQL document commands.",
										   @"parse", nil, nil);
		return nil;
	}
	NSString *programPath = [context resolvePath: context.operands.firstObject];
	MADQLParseResult *parsed = MADCLIParseLegacyProgramText(text, error);
	if (parsed == nil) return nil;
	if (!parsed.succeeded) {
		NSError *diagnosticsError = MADQLErrorWithDiagnostics(parsed.diagnostics, @"parse");
		if (error != NULL) *error = diagnosticsError;
		NSMutableArray *diagnostics = [NSMutableArray array];
		for (MADQLDiagnostic *diagnostic in parsed.diagnostics) {
			NSMutableDictionary *object = [NSMutableDictionary dictionary];
			object[@"code"] = diagnostic.code;
			object[@"message"] = diagnostic.message;
			if (diagnostic.messageId.length > 0) object[@"messageId"] = diagnostic.messageId;
			if (diagnostic.span != nil && diagnostic.span.startByte != NSNotFound) {
				object[@"span"] = @{ @"startByte": @(diagnostic.span.startByte),
									 @"endByte": @(diagnostic.span.endByte) };
			}
			[diagnostics addObject: object];
		}
		MADCLIOutcome *outcome = [MADCLIOutcome failure: MADCLIErrorFromNSError(diagnosticsError, @"E_SYNTAX")];
		outcome.body = @{ @"level": @"grammar",
						  @"diagnostics": diagnostics,
						  @"checksPerformed": @[],
						  @"checksPending": @[ @"symbols", @"references", @"outputs", @"physical-field", @"field-types" ] };
		return outcome;
	}

	NSArray<MADCLIEditingDiagnostic *> *structuralDiagnostics =
		[MADCLIEditingProfile schemaIndependentDiagnosticsForProgram: parsed.program];
	if (structuralDiagnostics.count > 0) {
		MADCLIEditingDiagnostic *first = structuralDiagnostics.firstObject;
		MADCLICommandError *typed = [MADCLICommandError errorWithCode: first.code.length > 0 ? first.code : @"E_UNREPRESENTABLE"
															 reason: first.reason.length > 0 ? first.reason : @"not_representable"
															message: first.message.length > 0 ? first.message : @"The program cannot be stored without changing its semantics."
															  phase: @"validate"];
		if (first.span != nil) typed.span = NSMakeRange(first.span.startByte, first.span.endByte - first.span.startByte);
		MADCLIOutcome *outcome = [MADCLIOutcome failure: typed];
		outcome.body = @{ @"level": @"graph",
						  @"documentChecks": @"pending",
						  @"diagnostics": @[],
						  @"warnings": @[],
						  @"checksPerformed": @[ @"grammar", @"symbols", @"references", @"outputs", @"save-profile" ],
						  @"checksPending": @[ @"bindings", @"physical-field", @"field-types" ],
						  @"saveable": @NO,
						  @"saveDiagnostics": MADCLIAuthoringDiagnosticObjects(structuralDiagnostics) };
		if (!context.jsonRequested) {
			[context writeErrorLine: [NSString stringWithFormat: @"%@: %@", typed.code, typed.message]];
		}
		return outcome;
	}

	NSDictionary<NSString *, MADQLSourceDescriptor *> *sources = nil;
	NSString *canonicalPath = nil;
	MADCLICredentialContextKind kind = MADCLICredentialContextKindSourcesFile;
	NSDictionary<NSString *, NSNumber *> *queryIDs = nil;
	if (!MADCLIResolveBindings(context, programPath, &sources, &canonicalPath, &kind, &queryIDs, error)) return nil;

	BOOL liveValidation = NO;
	MADCLIOutcome *schemaFailure = nil;
	NSDictionary<NSString *, MADCLISourceSnapshot *> *snapshots =
		MADCLIAuthoringSchemasForProgram(context, parsed.program, sources ?: @{},
										 canonicalPath, &liveValidation, &schemaFailure);
	if (snapshots == nil) {
		if (error) {
			*error = [NSError errorWithDomain: MADQLErrorDomain
										 code: MADQLErrorInput
									 userInfo: @{ NSLocalizedDescriptionKey:
													  schemaFailure.error.message ?: @"The snapshot could not be read." }];
		}
		return schemaFailure;
	}
	(void)liveRequested;
	(void)snapshotPaths;
	id<MADQLSourceCatalog> catalog = [[MADCLISnapshotCatalog alloc] initWithSnapshots: snapshots];

	MADQLCheckedProgram *checked = [MADQLChecker checkProgram: parsed.program bindings: sources catalog: catalog];

	NSMutableArray<MADCLIEditingDiagnostic *> *editingDiagnostics = [NSMutableArray array];
	NSMutableArray *savedDiagnostics = [NSMutableArray array];
	BOOL saveable = NO;
	if (checked.succeeded) {
		[editingDiagnostics addObjectsFromArray:
			[MADCLIEditingProfile diagnosticsForProgram: parsed.program sources: sources ?: @{} schemas: snapshots]];
		for (MADCLIEditingDiagnostic *diagnostic in editingDiagnostics) {
			[savedDiagnostics addObject: diagnostic.JSONObject];
		}
		saveable = editingDiagnostics.count == 0;
	}
	NSMutableDictionary *body = [@{
		@"level": checked.catalogChecked ? @"document" : ([sources count] > 0 ? @"document" : @"graph"),
		@"documentChecks": checked.catalogChecked ? (checked.succeeded ? @"passed" : @"failed") : @"pending",
		@"diagnostics": MADCLIDiagnosticJSONObjects(checked.diagnostics, YES),
		@"warnings": checked.warnings,
		@"checksPerformed": @[ @"grammar", @"symbols", @"references", @"outputs",
							   (sources.count > 0 ? @"bindings" : @"no-bindings") ],
		@"checksPending": checked.catalogChecked ? @[] : @[ @"physical-field", @"field-types" ],
	} mutableCopy];
	body[@"saveable"] = @(saveable);
	body[@"saveDiagnostics"] = savedDiagnostics;
	body[@"checksPerformed"] = [body[@"checksPerformed"] arrayByAddingObject: @"save-profile"];
	if (checked.succeeded && !saveable) {
		MADCLICommandError *typed = [MADCLICommandError errorWithCode: @"E_UNREPRESENTABLE"
															 reason: @"not_representable"
															message: savedDiagnostics.firstObject[@"message"] ?: @"The program cannot be stored without changing its semantics."
															  phase: @"validate"];
		MADCLIOutcome *outcome = [MADCLIOutcome failure: typed];
		outcome.body = body;
		return outcome;
	}
	if (!checked.succeeded) {
		MADCLICommandError *typed = MADCLIErrorFromNSError(MADQLErrorWithDiagnostics(checked.diagnostics, @"check"), @"E_SYNTAX");
		MADCLIOutcome *outcome = [MADCLIOutcome failure: typed];
		outcome.body = body;
		if (!context.jsonRequested) {
			for (MADQLDiagnostic *diagnostic in checked.diagnostics) {
				[context writeErrorLine: [NSString stringWithFormat: @"%@: %@", diagnostic.code, diagnostic.message]];
			}
		}
		return outcome;
	}
	if (!context.jsonRequested) {
		[context writeLine: [NSString stringWithFormat: @"ok · %@ checks · %@",
							 body[@"level"], checked.catalogChecked ? @"catalog" : @"structure only"]];
		for (NSString *warning in checked.warnings) [context writeLine: [@"warning: " stringByAppendingString: warning]];
	}
	return [MADCLIOutcome successWithBody: body];
}

static MADCLIOutcome *MADCLIStandaloneCheckCommand(MADCLIContext *context,
												   NSString *text,
												   BOOL liveRequested,
												   NSArray<NSString *> *snapshotPaths,
												   BOOL forSave,
												   NSError **error) {
	NSString *programPath = [context resolvePath: context.operands.firstObject];
	MADQLStatementParseResult *parsed = MADCLIParseStatementText(text, error);
	if (parsed == nil) return nil;
	if (!parsed.succeeded) {
		NSError *diagnosticsError = MADQLErrorWithDiagnostics(parsed.diagnostics, @"parse");
		if (error != NULL) *error = diagnosticsError;
		MADCLIOutcome *outcome = [MADCLIOutcome failure: MADCLIErrorFromNSError(diagnosticsError, @"E_SYNTAX")];
		outcome.body = @{ @"level": @"grammar",
						  @"documentChecks": @"failed",
						  @"diagnostics": MADCLIDiagnosticJSONObjects(parsed.diagnostics, NO),
						  @"warnings": @[],
						  @"checksPerformed": @[],
						  @"checksPending": @[ @"symbols", @"references", @"outputs", @"physical-field", @"field-types" ] };
		return outcome;
	}
	if ([context.options hasOptionNamed: @"param"] || [context.options hasOptionNamed: @"params"]) {
		NSDictionary<NSString *, id> *ignored = nil;
		if (!MADCLIValidateParameterOptions(context, parsed.statement, NO, &ignored, error)) return nil;
	}
	NSDictionary<NSString *, MADQLSourceDescriptor *> *sources = nil;
	NSString *canonicalPath = nil;
	MADCLICredentialContextKind kind = MADCLICredentialContextKindSourcesFile;
	NSDictionary<NSString *, NSNumber *> *queryIDs = nil;
	if (!MADCLIResolveBindings(context, programPath, &sources, &canonicalPath, &kind, &queryIDs, error)) return nil;

	MADQLBoundStatement *bound = [MADQLBinder bindStatement: parsed.statement bindings: sources catalog: nil];
	if (!bound.succeeded &&
		((snapshotPaths.count == 0 && !liveRequested) || !MADCLIDiagnosticsAreCatalogResolvable(bound.diagnostics))) {
		MADCLICommandError *typed = MADCLIErrorFromNSError(MADQLErrorWithDiagnostics(bound.diagnostics, @"check"), @"E_SYNTAX");
		MADCLIOutcome *outcome = [MADCLIOutcome failure: typed];
		outcome.body = @{ @"level": (sources.count > 0 ? @"document" : @"graph"),
						  @"documentChecks": @"pending",
						  @"diagnostics": MADCLIDiagnosticJSONObjects(bound.diagnostics, YES),
						  @"warnings": bound.warnings,
						  @"checksPerformed": bound.checksPerformed,
						  @"checksPending": bound.checksPending };
		if (!context.jsonRequested) {
			for (MADQLDiagnostic *diagnostic in bound.diagnostics) {
				[context writeErrorLine: [NSString stringWithFormat: @"%@: %@", diagnostic.code, diagnostic.message]];
			}
		}
		return outcome;
	}

	id<MADQLSourceCatalog> catalog = nil;
	MADCLIQueryProvider *provider = nil;
	NSDictionary<NSString *, MADCLISourceSnapshot *> *snapshots = nil;
	if (snapshotPaths.count > 0) {
		snapshots = MADCLILoadSnapshotsForSources(context, snapshotPaths, sources ?: @{}, error);
		if (snapshots == nil) return nil;
		catalog = [[MADCLISnapshotCatalog alloc] initWithSnapshots: snapshots];
	} else if (liveRequested) {
		MADCLICredentialRequest *request = [[MADCLICredentialRequest alloc] init];
		request.sources = MADCLICredentialSourcesForBoundStatement(sources, bound);
		request.kind = kind;
		request.canonicalPath = canonicalPath;
		request.queryIdentifiers = queryIDs ?: @{};
		if (!MADCLIApplyAuthOptions(context, request, error)) return nil;
		NSDictionary<NSString *, MADCredential *> *credentials = MADCLIResolveSourceCredentials(context, request, error);
		if (credentials == nil) return nil;
		provider = [[MADCLIQueryProvider alloc] init];
		provider.sources = sources;
		provider.credentials = credentials;
		catalog = provider;
	} else {
		if (!MADCLIValidateAuthOptionsWithoutLive(context, error)) return nil;
	}

	MADQLBoundStatement *checked = nil;
	@try {
		if (catalog != nil) {
			checked = [MADQLBinder bindStatement: parsed.statement bindings: sources catalog: catalog];
		} else {
			checked = bound;
		}
	} @finally {
		[provider closeAll];
	}

	NSMutableDictionary *body = [@{
		@"level": checked.catalogChecked ? @"document" : ([sources count] > 0 ? @"document" : @"graph"),
		@"documentChecks": checked.catalogChecked ? (checked.succeeded ? @"passed" : @"failed") : @"pending",
		@"diagnostics": MADCLIDiagnosticJSONObjects(checked.diagnostics, YES),
		@"warnings": checked.warnings,
		@"checksPerformed": checked.checksPerformed,
		@"checksPending": checked.checksPending,
	} mutableCopy];
	if (checked.succeeded) body[@"canonical"] = MADQLCanonicalTextForBoundStatement(checked);
	if (forSave) {
		NSMutableArray *performed = [body[@"checksPerformed"] mutableCopy] ?: [NSMutableArray array];
		[performed addObject: @"save-profile"];
		body[@"checksPerformed"] = performed;
		if (checked.succeeded) {
			BOOL hasPhysicalSource = NO;
			for (MADQLBoundNode *node in checked.nodesByID.allValues) {
				if (node.isSynthetic) continue;
				for (MADQLBoundInput *input in node.inputs) {
					if (input.withName.length == 0 && input.sourceName.length > 0) { hasPhysicalSource = YES; break; }
				}
				if (hasPhysicalSource) break;
			}
			if (!hasPhysicalSource) {
				NSMutableDictionary *saved = [@{ @"code": @"E_UNREPRESENTABLE",
												 @"reason": @"missing_source",
												 @"phase": @"validate",
												 @"message": @"A saved MADQL document requires at least one bound source table." } mutableCopy];
				body[@"saveable"] = @NO;
				body[@"saveDiagnostics"] = @[ saved ];
				MADCLICommandError *typed = [MADCLICommandError errorWithCode: @"E_UNREPRESENTABLE"
																	   reason: @"missing_source"
																	  message: saved[@"message"]
																		phase: @"validate"];
				MADCLIOutcome *outcome = [MADCLIOutcome failure: typed];
				outcome.body = body;
				return outcome;
			}
			body[@"saveable"] = @YES;
			body[@"saveDiagnostics"] = @[];
		} else {
			body[@"saveable"] = @NO;
			body[@"saveDiagnostics"] = MADCLIDiagnosticJSONObjects(checked.diagnostics, YES);
		}
	}
	if (!checked.succeeded) {
		MADCLICommandError *typed = MADCLIErrorFromNSError(MADQLErrorWithDiagnostics(checked.diagnostics, @"check"), @"E_SYNTAX");
		MADCLIOutcome *outcome = [MADCLIOutcome failure: typed];
		outcome.body = body;
		if (!context.jsonRequested) {
			for (MADQLDiagnostic *diagnostic in checked.diagnostics) {
				[context writeErrorLine: [NSString stringWithFormat: @"%@: %@", diagnostic.code, diagnostic.message]];
			}
		}
		return outcome;
	}
	if (!context.jsonRequested) {
		[context writeLine: [NSString stringWithFormat: @"ok · %@ checks · %@",
							 body[@"level"], checked.catalogChecked ? @"catalog" : @"structure only"]];
		for (NSString *warning in checked.warnings) [context writeLine: [@"warning: " stringByAppendingString: warning]];
	}
	return [MADCLIOutcome successWithBody: body];
}

static MADCLIOutcome *MADCLICheckCommand(MADCLIContext *context, NSError **error) {
	BOOL forSave = [context.options hasOptionNamed: @"for-save"];
	BOOL liveRequested = [context.options hasOptionNamed: @"live"];
	NSArray<NSString *> *snapshotPaths = [context.options stringsForOptionNamed: @"snapshot"];
	if (snapshotPaths.count > 0 && liveRequested) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_USAGE",
										   @"--live and --snapshot are mutually exclusive.",
										   @"validate", nil, nil);
		return nil;
	}
	if (forSave && snapshotPaths.count == 0 && !liveRequested) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_USAGE",
										   @"--for-save needs --live or --snapshot FILE.",
										   @"validate", nil, nil);
		return nil;
	}
	if ((forSave || snapshotPaths.count > 0) && ![context.options hasOptionNamed: @"bindings"]) {
		if (error) *error = MADQLErrorMake(MADQLErrorInput, @"E_USAGE",
										   @"A save check or a snapshot check needs an explicit --bindings FILE.",
										   @"validate", nil, nil);
		return nil;
	}
	NSString *programPath = [context resolvePath: context.operands.firstObject];
	NSString *text = MADCLIReadProgramText(programPath, error);
	if (text == nil) return nil;
	if (forSave && MADCLITextStartsWithLegacyHeader(text)) {
		return MADCLICheckLegacyForSaveCommand(context, text, liveRequested, snapshotPaths, error);
	}
	return MADCLIStandaloneCheckCommand(context, text, liveRequested, snapshotPaths, forSave, error);
}

#pragma mark - plan

static MADCLIOutcome *MADCLIPlanCommand(MADCLIContext *context, NSError **error) {
	NSString *inputPath = [context resolvePath: context.operands.firstObject];
	if ([inputPath.pathExtension.lowercaseString isEqualToString: @"mad"]) {
		if ([context.options hasOptionNamed: @"param"] || [context.options hasOptionNamed: @"params"]) {
			if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
											   @"Document plan does not bind parameters in this profile; use mad run, mad refresh, mad result or mad export for parameterized execution.",
											   @"parse", nil, nil);
			return nil;
		}
		MADCLIDocument *document = [MADCLIDocument documentWithURL: [NSURL fileURLWithPath: inputPath] error: error];
		if (document == nil) return nil;
		RptqDocument *model = document.document.activeDocumentModel;
		NSMutableArray *sources = [NSMutableArray array];
		for (RptqDatabase *database in model.hasDatabaseSchemas) {
			NSObject <MADConnectionsPropertiesProtocol> *stored =
				(NSObject <MADConnectionsPropertiesProtocol> *)database.ownedByUser;
			[sources addObject: @{ @"driver": [MADCLIDocumentBindings tokenForStoredDriver: stored] ?: @"unknown",
								   @"host": stored.host ?: @"",
								   @"database": stored.database ?: @"" }];
		}
		NSDictionary *body = @{ @"input": @"document",
								@"composed": model.rootQuery != nil ? @YES : @NO,
								@"sources": sources,
								@"warnings": @[],
								@"checksPending": @[ @"live-metadata" ] };
		if (context.jsonRequested) return [MADCLIOutcome successWithBody: body];
		[context writeLine: [NSString stringWithFormat: @"document · %lu source%@%@",
							 (unsigned long)sources.count, sources.count == 1 ? @"" : @"s",
							 [body[@"composed"] boolValue] ? @" · composed" : @""]];
		return [MADCLIOutcome successWithBody: body];
	}

	MADQLStatementParseResult *parsed = MADCLIParseStatementAtPath(inputPath, error);
	if (parsed == nil) return nil;
	if (!parsed.succeeded) {
		if (error) *error = MADQLErrorWithDiagnostics(parsed.diagnostics, @"parse");
		return nil;
	}
	if ([context.options hasOptionNamed: @"param"] || [context.options hasOptionNamed: @"params"]) {
		NSDictionary<NSString *, id> *ignored = nil;
		if (!MADCLIValidateParameterOptions(context, parsed.statement, NO, &ignored, error)) return nil;
	}
	NSDictionary<NSString *, MADQLSourceDescriptor *> *sources = nil;
	NSString *canonicalPath = nil;
	MADCLICredentialContextKind kind = MADCLICredentialContextKindSourcesFile;
	NSDictionary<NSString *, NSNumber *> *queryIDs = nil;
	if (!MADCLIResolveBindings(context, inputPath, &sources, &canonicalPath, &kind, &queryIDs, error)) return nil;

	BOOL live = [context.options hasOptionNamed: @"live"];
	MADQLBoundStatement *structural = [MADQLBinder bindStatement: parsed.statement bindings: sources catalog: nil];
	if (!structural.succeeded &&
		(!live || !MADCLIDiagnosticsAreCatalogResolvable(structural.diagnostics))) {
		if (error) *error = MADQLErrorWithDiagnostics(structural.diagnostics, @"plan");
		return nil;
	}
	id<MADQLSourceCatalog> catalog = nil;
	MADCLIQueryProvider *provider = [[MADCLIQueryProvider alloc] init];
	provider.sources = sources;
	provider.credentials = @{};
	provider.suppressConnectionTrace = YES;
	if (!live) {
		if (!MADCLIValidateAuthOptionsWithoutLive(context, error)) return nil;
	} else {
		MADCLICredentialRequest *request = [[MADCLICredentialRequest alloc] init];
		request.sources = MADCLICredentialSourcesForBoundStatement(sources, structural);
		request.kind = kind;
		request.canonicalPath = canonicalPath;
		request.queryIdentifiers = queryIDs ?: @{};
		if (!MADCLIApplyAuthOptions(context, request, error)) return nil;
		NSDictionary<NSString *, MADCredential *> *credentials = MADCLIResolveSourceCredentials(context, request, error);
		if (credentials == nil) return nil;
		provider.credentials = credentials;
		catalog = provider;
	}

	MADQLExecutionOptions *options = MADCLIExecutionOptionsFromContext(context, error);
	if (options == nil) return nil;
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithStatement: parsed.statement
															  bindings: sources
															  provider: provider
															   options: options];
	MADQLPlan *plan = nil;
	@try {
		plan = [executor planWithCatalog: catalog error: error];
	} @finally {
		[provider closeAll];
	}
	if (plan == nil) return nil;

	NSMutableArray *stages = [NSMutableArray array];
	for (MADQLPlanStage *stage in plan.stages) {
		NSMutableDictionary *object = [NSMutableDictionary dictionary];
		object[@"kind"] = MADQLStringForPlanStageKind(stage.kind);
		object[@"query"] = stage.nodeID.length > 0 ? stage.nodeID : (stage.querySymbol ?: @"");
		if (stage.nodeID.length > 0) object[@"nodeID"] = stage.nodeID;
		if (stage.nodeName.length > 0) object[@"nodeName"] = stage.nodeName;
		if (stage.executionSite.length > 0) object[@"executionSite"] = stage.executionSite;
		if (stage.sourceName.length > 0) object[@"source"] = stage.sourceName;
		if (stage.driverToken.length > 0) object[@"driver"] = stage.driverToken;
		if (stage.sourceTable.length > 0) object[@"sourceTable"] = stage.sourceTable;
		if (stage.dependencies.count > 0) object[@"dependencies"] = stage.dependencies;
		if (stage.reads.count > 0) object[@"reads"] = stage.reads;
		if (stage.localOperations.count > 0) object[@"operations"] = stage.localOperations;
		if (stage.outputKeys.count > 0) object[@"outputs"] = stage.outputKeys;
		if (stage.risks.count > 0) object[@"risks"] = stage.risks;
		if (stage.spanKnown) {
			object[@"span"] = @{ @"startByte": @(stage.spanStartByte), @"endByte": @(stage.spanEndByte) };
		}
		if (stage.columns.count > 0) {
			NSMutableArray *columns = [NSMutableArray arrayWithCapacity: stage.columns.count];
			for (MADQueryColumn *column in stage.columns) {
				[columns addObject: @{ @"key": column.key, @"name": column.name,
									   @"type": column.typeName, @"encoding": column.encoding }];
			}
			object[@"columns"] = columns;
		}
		if (stage.internalColumns.count > 0) {
			NSMutableArray *columns = [NSMutableArray arrayWithCapacity: stage.internalColumns.count];
			for (MADQueryColumn *column in stage.internalColumns) {
				[columns addObject: @{ @"key": column.key, @"name": column.name,
									   @"type": column.typeName, @"encoding": column.encoding }];
			}
			object[@"internalColumns"] = columns;
		}
		if (stage.sql.length > 0) object[@"sql"] = stage.sql;
		[stages addObject: object];
	}
	NSMutableDictionary *body = [@{
		@"stages": stages,
		@"warnings": plan.warnings,
		@"checksPerformed": plan.checksPerformed,
		@"checksPending": plan.checksPending,
		@"sourceDrivers": plan.sourceDrivers ?: @{},
	} mutableCopy];
	if (plan.rootNodeID.length > 0) body[@"rootNodeID"] = plan.rootNodeID;
	if (executor.boundStatement != nil) body[@"canonical"] = MADQLCanonicalTextForBoundStatement(executor.boundStatement);
	if (context.jsonRequested) return [MADCLIOutcome successWithBody: body];
	NSMutableString *text = [NSMutableString string];
	for (NSDictionary *stage in stages) {
		[text appendFormat: @"%-14s %@", [stage[@"kind"] UTF8String], stage[@"query"]];
		if ([stage[@"source"] length] > 0) [text appendFormat: @" · %@/%@", stage[@"source"], stage[@"driver"]];
		[text appendString: @"\n"];
		if ([stage[@"reads"] count] > 0) [text appendFormat: @"    reads: %@\n", [stage[@"reads"] componentsJoinedByString: @", "]];
		if ([stage[@"operations"] count] > 0) [text appendFormat: @"    local: %@\n", [stage[@"operations"] componentsJoinedByString: @", "]];
		if ([stage[@"sql"] length] > 0) {
			for (NSString *line in [stage[@"sql"] componentsSeparatedByString: @"\n"]) [text appendFormat: @"    %@\n", line];
		}
	}
	for (NSString *warning in plan.warnings) [text appendFormat: @"warning: %@\n", warning];
	[context writeText: text];
	return [MADCLIOutcome successWithBody: body];
}

#pragma mark - sources

static MADCLIOutcome *MADCLISourcesListCommand(MADCLIContext *context, NSError **error) {
	NSString *path = [context.options stringForOptionNamed: @"bindings"];
	if (path.length == 0) {
		if (error) *error = MADCLIUsageError(@"sources list needs --bindings FILE.");
		return nil;
	}
	MADCLIBindings *bindings = [MADCLIBindings bindingsWithPath: [context resolvePath: path] error: error];
	if (bindings == nil) return nil;
	NSMutableArray *list = [NSMutableArray array];
	for (NSString *name in [bindings.sources.allKeys sortedArrayUsingSelector: @selector(compare:)]) {
		MADQLSourceDescriptor *source = bindings.sources[name];
		[list addObject: @{ @"name": name, @"driver": source.driverToken }];
	}
	if (context.jsonRequested) return [MADCLIOutcome successWithBody: @{ @"sources": list }];
	for (NSDictionary *source in list) [context writeLine: [NSString stringWithFormat: @"%@ · %@", source[@"name"], source[@"driver"]]];
	return [MADCLIOutcome successWithBody: @{ @"sources": list }];
}

static MADCLIOutcome *MADCLISourcesShowCommand(MADCLIContext *context, NSError **error) {
	NSString *path = [context.options stringForOptionNamed: @"bindings"];
	NSString *name = context.operands.firstObject;
	if (path.length == 0) {
		if (error) *error = MADCLIUsageError(@"sources show needs --bindings FILE.");
		return nil;
	}
	MADCLIBindings *bindings = [MADCLIBindings bindingsWithPath: [context resolvePath: path] error: error];
	if (bindings == nil) return nil;
	MADQLSourceDescriptor *source = bindings.sources[name];
	if (source == nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorSource, @"E_SOURCE",
										   [NSString stringWithFormat: @"The bindings file has no source '%@'.", name],
										   @"bind", name, nil);
		return nil;
	}
	NSError *endpointError = nil;
	MADEndpointDescriptor *endpoint = MADCLIEndpointForSource(source, &endpointError);
	if (endpoint == nil) { if (error) *error = endpointError; return nil; }
	NSDictionary *body = @{ @"name": name,
							@"endpoint": [endpoint portableDictionary],
							@"fingerprint": [endpoint endpointSHA256] };
	if (context.jsonRequested) return [MADCLIOutcome successWithBody: body];
	[context writeLine: [NSString stringWithFormat: @"%@", name]];
	for (NSString *key in [[endpoint portableDictionary].allKeys sortedArrayUsingSelector: @selector(compare:)]) {
		[context writeLine: [NSString stringWithFormat: @"  %-10s %@", key.UTF8String, [endpoint portableDictionary][key]]];
	}
	[context writeLine: [NSString stringWithFormat: @"  fingerprint %@", [endpoint endpointSHA256]]];
	return [MADCLIOutcome successWithBody: body];
}

static MADCLIOutcome *MADCLISourcesMetadataCommand(MADCLIContext *context, BOOL schema, NSError **error) {
	NSString *path = [context.options stringForOptionNamed: @"bindings"];
	NSString *name = context.operands.firstObject;
	if (path.length == 0) {
		if (error) *error = MADCLIUsageError(@"This command needs --bindings FILE.");
		return nil;
	}
	MADCLIBindings *bindings = [MADCLIBindings bindingsWithPath: [context resolvePath: path] error: error];
	if (bindings == nil) return nil;
	if (bindings.sources[name] == nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorSource, @"E_SOURCE",
										   [NSString stringWithFormat: @"The bindings file has no source '%@'.", name],
										   @"bind", name, nil);
		return nil;
	}
	MADCLICredentialRequest *request = [[MADCLICredentialRequest alloc] init];
	request.sources = MADCLICredentialSourcesForBoundStatement(bindings.sources, nil);
	request.kind = MADCLICredentialContextKindSourcesFile;
	request.canonicalPath = bindings.path;
	request.queryIdentifiers = @{};
	if (!MADCLIApplyAuthOptions(context, request, error)) return nil;
	NSDictionary<NSString *, MADCredential *> *credentials = MADCLIResolveSourceCredentials(context, request, error);
	if (credentials == nil) return nil;
	MADCLIQueryProvider *provider = [[MADCLIQueryProvider alloc] init];
	provider.sources = bindings.sources;
	provider.credentials = credentials;
	NSArray<MADQLTableInfo *> *tables = nil;
	@try {
		tables = [provider tablesForSourceNamed: name error: error];
	} @finally {
		[provider closeAll];
	}
	if (tables == nil) return nil;

	NSString *filter = [context.options stringForOptionNamed: @"table"];
	NSMutableArray *tableObjects = [NSMutableArray array];
	for (MADQLTableInfo *table in tables) {
		if (filter.length > 0 && ![table.name isEqualToString: filter]) continue;
		NSMutableArray *fields = [NSMutableArray array];
		for (MADQLFieldInfo *field in table.fields) {
			[fields addObject: @{ @"name": field.name, @"type": field.typeName }];
		}
		[tableObjects addObject: @{ @"name": table.name, @"fields": fields }];
	}
	NSDictionary *body = @{ @"source": name, @"tables": tableObjects };
	if (context.jsonRequested) return [MADCLIOutcome successWithBody: body];
	if (!schema) {
		[context writeLine: [NSString stringWithFormat: @"%@ connected · %lu tables", name, (unsigned long)tableObjects.count]];
		return [MADCLIOutcome successWithBody: body];
	}
	for (NSDictionary *table in tableObjects) {
		[context writeLine: table[@"name"]];
		for (NSDictionary *field in table[@"fields"]) {
			[context writeLine: [NSString stringWithFormat: @"  %-30s %@", [field[@"name"] UTF8String], field[@"type"]]];
		}
	}
	return [MADCLIOutcome successWithBody: body];
}

#pragma mark - demo

static BOOL MADCLICreateSQLiteFile(NSString *path, NSArray<NSString *> *statements, NSError **error) {
	sqlite3 *database = NULL;
	if (sqlite3_open(path.UTF8String, &database) != SQLITE_OK) {
		if (error) *error = MADQLErrorMake(MADQLErrorInternal, @"E_INTERNAL",
										   @"The demo database could not be created.", @"demo", nil, nil);
		if (database) sqlite3_close(database);
		return NO;
	}
	for (NSString *statement in statements) {
		char *message = NULL;
		if (sqlite3_exec(database, statement.UTF8String, NULL, NULL, &message) != SQLITE_OK) {
			if (error) *error = MADQLErrorMake(MADQLErrorInternal, @"E_INTERNAL",
											   [NSString stringWithFormat: @"The demo database could not be prepared: %s",
												message ?: "unknown error"], @"demo", nil, nil);
			sqlite3_free(message);
			sqlite3_close(database);
			return NO;
		}
		sqlite3_free(message);
	}
	sqlite3_close(database);
	return YES;
}

static NSString *MADCLIDemoProgram(void) {
	return @"SELECT\n"
			"    i.invoice_id,\n"
			"    i.total,\n"
			"    p.amount\n"
			"FROM\n"
			"(\n"
			"    SELECT\n"
			"        Invoice.InvoiceId AS invoice_id,\n"
			"        Invoice.Total AS total\n"
			"    FROM billing.Invoice AS Invoice\n"
			") AS i\n"
			"LEFT OUTER JOIN\n"
			"(\n"
			"    SELECT\n"
			"        Payment.InvoiceId AS invoice_id,\n"
			"        Payment.Amount AS amount\n"
			"    FROM ledger.Payment AS Payment\n"
			") AS p\n"
			"    ON i.invoice_id = p.invoice_id\n"
			"ORDER BY\n"
			"    i.invoice_id ASC;\n";
}

static BOOL MADCLIWriteDemoFiles(NSString *directory, NSError **error) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	if (![fileManager createDirectoryAtPath: directory withIntermediateDirectories: YES
								 attributes: @{ NSFilePosixPermissions: @(0700) } error: error]) {
		return NO;
	}
	NSString *billingPath = [directory stringByAppendingPathComponent: @"billing.sqlite3"];
	NSString *ledgerPath = [directory stringByAppendingPathComponent: @"ledger.sqlite3"];
	if (!MADCLICreateSQLiteFile(billingPath, @[
			@"CREATE TABLE Invoice (InvoiceId INTEGER PRIMARY KEY, Total TEXT NOT NULL);",
			@"INSERT INTO Invoice VALUES (1, '40.00'), (2, '60.00');",
		], error)) return NO;
	if (!MADCLICreateSQLiteFile(ledgerPath, @[
			@"CREATE TABLE Payment (InvoiceId INTEGER NOT NULL, Amount TEXT NOT NULL);",
			@"INSERT INTO Payment VALUES (1, '10.00'), (1, '15.00'), (3, '0.00');",
		], error)) return NO;
	NSString *bindings = @"{\"billing\":{\"driver\":\"sqlite3\",\"file\":\"billing.sqlite3\"},\n"
						  " \"ledger\":{\"driver\":\"sqlite3\",\"file\":\"ledger.sqlite3\"}}\n";
	if (![bindings writeToFile: [directory stringByAppendingPathComponent: @"sources.json"]
					atomically: YES encoding: NSUTF8StringEncoding error: error]) return NO;
	if (![MADCLIDemoProgram() writeToFile: [directory stringByAppendingPathComponent: @"balance.madql"]
							   atomically: YES encoding: NSUTF8StringEncoding error: error]) return NO;
	return YES;
}

static MADCLIOutcome *MADCLIDemoCommand(MADCLIContext *context, NSError **error) {
	NSString *outPath = [context.options stringForOptionNamed: @"out"];
	BOOL keep = outPath.length > 0;
	NSString *directory = keep ? [context resolvePath: outPath] :
		[[MADURLFactory newURLLocalTemporaryDirectory].path stringByAppendingPathComponent:
			[NSString stringWithFormat: @"mad-demo-%@", NSUUID.UUID.UUIDString]];
	if (directory.length == 0) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_OUTPUT",
										   @"The demo directory could not be created.",
										   @"demo", nil, nil);
		return nil;
	}
	BOOL exists = [[NSFileManager defaultManager] fileExistsAtPath: directory];
	if (keep && exists) {
		if (error) *error = MADQLErrorMake(MADQLErrorOutput, @"E_CONFLICT",
										   [NSString stringWithFormat: @"The directory '%@' already exists.", directory],
										   @"demo", nil, nil);
		return nil;
	}
	if (!MADCLIWriteDemoFiles(directory, error)) {
		if (!keep) [[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
		return nil;
	}
	NSString *programPath = [directory stringByAppendingPathComponent: @"balance.madql"];
	NSString *bindingsPath = [directory stringByAppendingPathComponent: @"sources.json"];

	if (keep) {
		NSDictionary *body = @{ @"directory": directory,
								@"program": programPath,
								@"bindings": bindingsPath,
								@"next": [NSString stringWithFormat: @"cd %@ && mad run balance.madql", directory] };
		if (context.jsonRequested) return [MADCLIOutcome successWithBody: body];
		[context writeLine: [NSString stringWithFormat: @"Created %@", directory]];
		[context writeLine: @"  billing.sqlite3  ledger.sqlite3  sources.json  balance.madql"];
		[context writeLine: [NSString stringWithFormat: @"Next: cd %@ && mad run balance.madql", directory]];
		return [MADCLIOutcome successWithBody: body];
	}

	// Run it in place, then clean up.  The result is written by the same row
	// writer a normal `mad run` uses.
	MADCLIContext *runContext = [[MADCLIContext alloc] init];
	runContext.commandPath = @"run";
	runContext.operands = @[ programPath ];
	runContext.options = [[MADCLIOptions alloc] initWithValues: @{ @"bindings": @[ bindingsPath ] }];
	runContext.jsonRequested = context.jsonRequested;
	runContext.quiet = context.quiet;
	runContext.verbose = context.verbose;
	runContext.color = context.color;
	runContext.workingDirectory = context.workingDirectory;
	runContext.output = context.output;
	runContext.errorOutput = context.errorOutput;
	MADCLIOutcome *outcome = MADCLIRunCommand(runContext, error);
	[[NSFileManager defaultManager] removeItemAtPath: directory error: NULL];
	return outcome;
}

#pragma mark - Registration

static MADCLIOutcome *MADCLISourcesTestCommand(MADCLIContext *context, NSError **error) {
	return MADCLISourcesMetadataCommand(context, NO, error);
}

static MADCLIOutcome *MADCLISourcesSchemaCommand(MADCLIContext *context, NSError **error) {
	return MADCLISourcesMetadataCommand(context, YES, error);
}

static MADCLIOptionSpec *MADCLIBindingsOption(void) {
	return [MADCLIOptionSpec value: @"bindings" summary: @"Bindings file (non-secret source endpoints)"];
}
static MADCLIOptionSpec *MADCLIAgainstOption(void) {
	return [MADCLIOptionSpec value: @"against" summary: @"Resolve source names from a .mad document"];
}
static NSArray<MADCLIOptionSpec *> *MADCLIAuthOptions(void) {
	return @[
		[MADCLIOptionSpec value: @"store" summary: @"user -- the OS user credential store"],
		[MADCLIOptionSpec value: @"credential-map" summary: @"Service credential map file"],
		[MADCLIOptionSpec value: @"credential-dir" summary: @"Directory of service secret envelopes"],
		[MADCLIOptionSpec flag: @"prompt" summary: @"Read a username and hidden password from the terminal"],
		[MADCLIOptionSpec flag: @"credentials-stdin" summary: @"Read one JSON {user,password} from stdin"],
		[MADCLIOptionSpec flag: @"password-stdin" summary: @"Read the password from redirected stdin"],
		[MADCLIOptionSpec value: @"user" summary: @"Username for --prompt or --password-stdin"],
		[MADCLIOptionSpec value: @"expect-endpoint" summary: @"Required SHA-256 endpoint for redirected one-use input"],
	];
}
static NSArray<MADCLIOptionSpec *> *MADCLILiveOptions(void) {
	return @[
		[MADCLIOptionSpec value: @"timeout-ms" summary: @"Elapsed-time ceiling"],
		[MADCLIOptionSpec value: @"max-rows" summary: @"Maximum rows per node or result"],
		[MADCLIOptionSpec value: @"max-bytes" summary: @"Maximum value bytes per node or result"],
		[MADCLIOptionSpec value: @"max-temp-bytes" summary: @"Temporary workspace ceiling"],
	];
}
static NSArray<MADCLIOptionSpec *> *MADCLIDataOptions(void) {
	return @[
		[MADCLIOptionSpec value: @"format" summary: @"table, text, csv, json or ndjson"],
		[MADCLIOptionSpec value: @"out" summary: @"Write the result to a file; - is stdout"],
		[MADCLIOptionSpec value: @"limit" summary: @"Return at most N rows (0: columns only)"],
		[MADCLIOptionSpec value: @"offset" summary: @"Skip N rows; needs ORDER BY"],
		[MADCLIOptionSpec value: @"columns" summary: @"Comma-separated output keys, in order"],
		[MADCLIOptionSpec flag: @"vertical" summary: @"One record per block (table only)"],
		[MADCLIOptionSpec value: @"width" summary: @"Table width in cells (default 120)"],
		[MADCLIOptionSpec flag: @"no-clobber" summary: @"Fail if --out already exists"],
	];
}

void MADCLIRegisterQueryCommands(MADCLICommandRegistry *registry) {
	MADCLICommandSpec *spec = nil;
	NSMutableArray<MADCLIOptionSpec *> *runOptions = [NSMutableArray array];
	[runOptions addObject: MADCLIBindingsOption()];
	[runOptions addObject: MADCLIAgainstOption()];
	[runOptions addObjectsFromArray: MADCLIAuthOptions()];
	[runOptions addObjectsFromArray: MADCLILiveOptions()];
	[runOptions addObjectsFromArray: MADCLIDataOptions()];
	[runOptions addObject: [MADCLIOptionSpec repeatableValue: @"param" summary: @"Declared parameter NAME=JSON"]];
	[runOptions addObject: [MADCLIOptionSpec value: @"params" summary: @"JSON file of declared parameters"]];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"run"; spec.group = @"Run"; spec.summary = @"Run a MADQL program and print its rows";
	spec.summaryId = @"cli.command.run.summary"; spec.effect = @"execute";
	spec.usage = @"PROGRAM [options]"; spec.operandNames = @[ @"PROGRAM" ];
	spec.minimumOperands = 1; spec.maximumOperands = 1;
	spec.options = runOptions; spec.function = MADCLIRunCommand;
	spec.examples = @[ @"mad run balance.madql --bindings sources.json",
					   @"mad run balance.madql --format csv --out balance.csv",
					   @"mad run - --bindings sources.json --json" ];
	[registry registerSpec: spec];

	MADCLICommandSpec *alias = [[MADCLICommandSpec alloc] init];
	alias.path = @"madql run"; alias.canonicalPath = @"run"; alias.group = @"Run";
	alias.summary = spec.summary; alias.summaryId = spec.summaryId; alias.effect = spec.effect;
	alias.options = runOptions; alias.function = MADCLIRunCommand;
	alias.minimumOperands = 1; alias.maximumOperands = 1; alias.operandNames = @[ @"PROGRAM" ];
	[registry registerSpec: alias];

	NSMutableArray<MADCLIOptionSpec *> *checkOptions = [NSMutableArray array];
	[checkOptions addObject: MADCLIBindingsOption()];
	[checkOptions addObject: MADCLIAgainstOption()];
	[checkOptions addObjectsFromArray: MADCLIAuthOptions()];
	[checkOptions addObjectsFromArray: MADCLILiveOptions()];
	[checkOptions addObject: [MADCLIOptionSpec flag: @"live" summary: @"Read authorized catalog metadata"]];
	[checkOptions addObject: [MADCLIOptionSpec flag: @"for-save" summary: @"Check that the program can be saved exactly"]];
	[checkOptions addObject: [MADCLIOptionSpec repeatableValue: @"snapshot" summary: @"A captured catalog snapshot (offline mode)"]];
	[checkOptions addObject: [MADCLIOptionSpec repeatableValue: @"param" summary: @"Declared parameter NAME=JSON"]];
	[checkOptions addObject: [MADCLIOptionSpec value: @"params" summary: @"JSON file of declared parameters"]];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"check"; spec.group = @"Run"; spec.summary = @"Parse and validate a MADQL program";
	spec.summaryId = @"cli.command.check.summary"; spec.effect = @"conditional";
	spec.usage = @"PROGRAM [options]"; spec.operandNames = @[ @"PROGRAM" ];
	spec.minimumOperands = 1; spec.maximumOperands = 1;
	spec.options = checkOptions; spec.function = MADCLICheckCommand;
	[registry registerSpec: spec];

	alias = [[MADCLICommandSpec alloc] init];
	alias.path = @"madql check"; alias.canonicalPath = @"check"; alias.group = @"Run";
	alias.summary = spec.summary; alias.summaryId = spec.summaryId; alias.effect = spec.effect;
	alias.options = checkOptions; alias.function = MADCLICheckCommand;
	alias.minimumOperands = 1; alias.maximumOperands = 1; alias.operandNames = @[ @"PROGRAM" ];
	[registry registerSpec: alias];

	NSMutableArray<MADCLIOptionSpec *> *planOptions = [NSMutableArray array];
	[planOptions addObject: MADCLIBindingsOption()];
	[planOptions addObject: MADCLIAgainstOption()];
	[planOptions addObjectsFromArray: MADCLIAuthOptions()];
	[planOptions addObjectsFromArray: MADCLILiveOptions()];
	[planOptions addObject: [MADCLIOptionSpec flag: @"live" summary: @"Read authorized catalog metadata"]];
	[planOptions addObject: [MADCLIOptionSpec repeatableValue: @"param" summary: @"Declared parameter NAME=JSON"]];
	[planOptions addObject: [MADCLIOptionSpec value: @"params" summary: @"JSON file of declared parameters"]];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"plan"; spec.group = @"Run"; spec.summary = @"Show execution stages and diagnostics without reading rows";
	spec.summaryId = @"cli.command.plan.summary"; spec.effect = @"conditional";
	spec.usage = @"INPUT [options]"; spec.operandNames = @[ @"INPUT" ];
	spec.minimumOperands = 1; spec.maximumOperands = 1;
	spec.options = planOptions; spec.function = MADCLIPlanCommand;
	[registry registerSpec: spec];

	alias = [[MADCLICommandSpec alloc] init];
	alias.path = @"madql plan"; alias.canonicalPath = @"plan"; alias.group = @"Run";
	alias.summary = spec.summary; alias.summaryId = spec.summaryId; alias.effect = spec.effect;
	alias.options = planOptions; alias.function = MADCLIPlanCommand;
	alias.minimumOperands = 1; alias.maximumOperands = 1; alias.operandNames = @[ @"INPUT" ];
	[registry registerSpec: alias];

	NSMutableArray<MADCLIOptionSpec *> *versionOptions = [NSMutableArray array];
	[versionOptions addObject: MADCLIBindingsOption()];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"sources list"; spec.group = @"Discover"; spec.summary = @"List logical source names and driver tokens";
	spec.summaryId = @"cli.command.sources.list.summary"; spec.effect = @"offline";
	spec.options = versionOptions; spec.requiredOptions = @[ @"bindings" ]; spec.maximumOperands = 0;
	spec.function = MADCLISourcesListCommand;
	[registry registerSpec: spec];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"sources show"; spec.group = @"Discover"; spec.summary = @"Show a sanitized endpoint and its fingerprint";
	spec.summaryId = @"cli.command.sources.show.summary"; spec.effect = @"offline";
	spec.operandNames = @[ @"NAME" ]; spec.minimumOperands = 1; spec.maximumOperands = 1;
	spec.options = versionOptions; spec.requiredOptions = @[ @"bindings" ];
	spec.function = MADCLISourcesShowCommand;
	[registry registerSpec: spec];

	NSMutableArray<MADCLIOptionSpec *> *sourcesLiveOptions = [NSMutableArray array];
	[sourcesLiveOptions addObject: MADCLIBindingsOption()];
	[sourcesLiveOptions addObjectsFromArray: MADCLIAuthOptions()];
	[sourcesLiveOptions addObjectsFromArray: MADCLILiveOptions()];
	[sourcesLiveOptions addObject: [MADCLIOptionSpec flag: @"live" summary: @"Connect and read metadata"]];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"sources test"; spec.group = @"Discover"; spec.summary = @"Test one source connection";
	spec.summaryId = @"cli.command.sources.test.summary"; spec.effect = @"connect";
	spec.operandNames = @[ @"NAME" ]; spec.minimumOperands = 1; spec.maximumOperands = 1;
	spec.options = sourcesLiveOptions;
	spec.requiredOptions = @[ @"bindings" ];
	spec.function = MADCLISourcesTestCommand;
	[registry registerSpec: spec];

	NSMutableArray<MADCLIOptionSpec *> *schemaOptions = [NSMutableArray arrayWithArray: sourcesLiveOptions];
	[schemaOptions addObject: [MADCLIOptionSpec value: @"table" summary: @"Show one table and its fields"]];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"sources schema"; spec.group = @"Discover"; spec.summary = @"Read a source's live tables, fields and types";
	spec.summaryId = @"cli.command.sources.schema.summary"; spec.effect = @"metadata";
	spec.operandNames = @[ @"NAME" ]; spec.minimumOperands = 1; spec.maximumOperands = 1;
	spec.options = schemaOptions; spec.requiredOptions = @[ @"bindings" ];
	spec.function = MADCLISourcesSchemaCommand;
	[registry registerSpec: spec];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"demo"; spec.group = @"Run"; spec.summary = @"Try a local two-source join with no server";
	spec.summaryId = @"cli.command.demo.summary"; spec.effect = @"sandbox";
	spec.usage = @"[--out DIR]";
	spec.options = @[ [MADCLIOptionSpec value: @"out" summary: @"Create a runnable example directory"] ];
	spec.maximumOperands = 0; spec.function = MADCLIDemoCommand;
	spec.examples = @[ @"mad demo", @"mad demo --out trial && cd trial && mad run balance.madql" ];
	[registry registerSpec: spec];
}
