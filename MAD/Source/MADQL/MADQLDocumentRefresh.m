//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

#import "MADQLDocumentRefresh.h"
#import "MADQLDocumentPersistence.h"
#import "MADQLDocumentAuthoring.h"
#import "MADQLError.h"

#import <MAD/MADRefreshTelemetry.h>
#import <MAD/MADStore.h>
#import <MAD/MADDatabase+Constructor.h>
#import <MAD/MADDatabaseConnection+Constructor.h>
#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseConnection.h>
#import <MADAPI/MADDatabaseType.h>
#import <MADFoundation/MADCredential.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqStoreContext.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADDataType.h>
#import <MADSqlite3/MADDataTableFast.h>

static NSError *MADQLRefreshError(NSString *code, NSString *reason, NSString *message) {
	return MADQLErrorMake(MADQLErrorInput, code, message, @"refresh", nil, nil);
}

static MADDataType MADQLRefreshCacheDataType(MADQueryValueKind kind) {
	switch (kind) {
		case MADQueryValueKindInteger: return MADDataTypeInteger;
		case MADQueryValueKindNumber: return MADDataTypeDecimal;
		case MADQueryValueKindText: return MADDataTypeString;
		case MADQueryValueKindBoolean: return MADDataTypeBit;
		case MADQueryValueKindDate: return MADDataTypeDate;
		case MADQueryValueKindTime: return MADDataTypeTime;
		case MADQueryValueKindTimestamp: return MADDataTypeTimeStamp;
		case MADQueryValueKindBinary: return MADDataTypeBlob;
		default: return MADDataTypeUnknown;
	}
}


@implementation MADQLDocumentProvider {
	NSDictionary<NSString *, MADQLSourceDescriptor *> *_sources;
	NSDictionary<NSString *, MADCredential *> *_credentials;
	NSMutableDictionary<NSString *, MADDatabase *> *_databases;
	NSMutableDictionary<NSString *, id> *_connections;
}

- (instancetype)initWithSources:(NSDictionary<NSString *, MADQLSourceDescriptor *> *)sources
					credentials:(NSDictionary<NSString *, MADCredential *> *)credentials {
	if (self = [super init]) {
		_sources = [sources copy] ?: @{};
		_credentials = [credentials copy] ?: @{};
		_databases = [NSMutableDictionary dictionary];
		_connections = [NSMutableDictionary dictionary];
	}
	return self;
}

- (nullable MADDatabaseConnection *)connectionForSource:(MADQLSourceDescriptor *)source error:(NSError **)error {
	MADDatabaseConnection *connection = nil;
	if (source.isSQLite) {
		NSString *path = source.filePath;
		if (path.length == 0) {
			if (error) *error = MADQLErrorMake(MADQLErrorSource, @"E_SOURCE",
				[NSString stringWithFormat: @"The SQLite source '%@' has no file path.", source.logicalName], @"connect", source.logicalName, nil);
			return nil;
		}
		connection = [MADDatabaseConnection newDatabaseConnectionForUrl: [NSURL fileURLWithPath: path]];
	} else {
		MADDatabaseType type = MADDatabaseTypeNone;
		if ([source.driverToken isEqualToString: @"mysql"]) type = MADDatabaseTypeMySQL;
		else if ([source.driverToken isEqualToString: @"postgres"]) type = MADDatabaseTypePostgres;
		else if ([source.driverToken isEqualToString: @"sqlserver"]) type = MADDatabaseTypeTDS;
		if (type == MADDatabaseTypeNone) {
			if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
				[NSString stringWithFormat: @"The driver '%@' is not available.", source.driverToken], @"connect", source.logicalName, nil);
			return nil;
		}
		connection = [MADDatabaseConnection newDatabaseConnectionWithType: type
																	 host: source.host
																 database: source.database
																	 port: source.port];
		if (source.instance.length > 0 && [connection respondsToSelector: @selector(setServer:)]) {
			@try {
				[connection setValue: source.instance forKey: @"server"];
			} @catch (NSException *exception) {
				(void)exception;
			}
		}
	}
	if (connection != nil && [connection conformsToProtocol: @protocol(MADDatabaseTransportConfiguration)]) {
		id<MADDatabaseTransportConfiguration> transport = (id<MADDatabaseTransportConfiguration>)connection;
		transport.transportMode = source.transportMode;
		transport.transportServerName = source.transportServerName;
		transport.transportTrustPolicy = source.transportTrustPolicy;
		transport.transportCAPath = source.transportCAPath;
		transport.transportCAContentSha256 = source.transportCAAnchorSha256;
	}
	return connection;
}

- (nullable MADCredential *)credentialForSource:(MADQLSourceDescriptor *)source error:(NSError **)error {
	(void)error;
	if (!source.requiresCredentials) return nil;
	return _credentials[source.logicalName];
}

- (nullable MADDatabase *)databaseForSource:(MADQLSourceDescriptor *)source error:(NSError **)error {
	MADDatabase *database = _databases[source.logicalName];
	if (database != nil) return database;
	MADDatabaseConnection *connection = [self connectionForSource: source error: error];
	if (connection == nil) return nil;
	database = [MADDatabase newDatabaseWithConnection: connection];
	if (database == nil) {
		if (error) *error = MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
			[NSString stringWithFormat: @"This build has no %@ driver.", source.driverToken], @"connect", source.logicalName, nil);
		return nil;
	}
	MADCredential *credential = [self credentialForSource: source error: error];
	NSError *connectError = nil;
	id dbconn = [database connectWithConnection: connection
									  credentals: credential
								 connectionError: &connectError];
	if (dbconn == nil) {
		if (error) *error = MADQLErrorWithConnectionFailure(connectError, source.logicalName);
		return nil;
	}
	_databases[source.logicalName] = database;
	_connections[source.logicalName] = dbconn;
	return database;
}

- (void)closeAll {
	for (NSString *name in _databases) {
		MADDatabase *database = _databases[name];
		if ([database respondsToSelector: @selector(closeConnection:)]) {
			[database closeConnection: _connections[name]];
		}
	}
	[_databases removeAllObjects];
	[_connections removeAllObjects];
}

@end

static BOOL MADQLRefreshResultColumnMatchesOutput(MADQueryColumn *column, MADQLBoundOutput *output) {
	if (![column.key isEqualToString: output.key]) return NO;
	// The bound output keeps bind-time declarations; runtime kinds and scales
	// are execution-local.  Unknown and untyped NULL bind kinds declared no
	// concrete type, so the execution's resolved kind is accepted.  A positive
	// bind-time decimal scale remains authoritative; a zero scale is unspecified
	// and may be resolved from the source's runtime metadata.
	if (output.kind == MADQueryValueKindUnknown || output.kind == MADQueryValueKindNull) return YES;
	if (column.kind != output.kind) return NO;
	if (output.kind == MADQueryValueKindNumber && output.scale <= 0) return YES;
	return column.scale == output.scale;
}

@implementation MADQLDocumentRefresh

+ (BOOL)refreshDocument:(id<MADDocumentDataProtocol>)document
			documentURL:(NSURL *)documentURL
			descriptors:(nullable NSDictionary<NSString *, MADQLSourceDescriptor *> *)descriptors
			   provider:(nullable id<MADQLSourceConnectionProvider>)provider
		parameterValues:(nullable NSDictionary<NSString *, id> *)parameterValues
		 executionOptions:(nullable MADQLExecutionOptions *)options
			   traceOut:(NSArray<MADQLExecutionRecord *> * _Nullable * _Nullable)traceOut
				  error:(NSError **)error {
	if (document == nil || document.storeContext == nil || document.storeContext.store == nil) {
		if (error) *error = MADQLRefreshError(@"E_INPUT", @"missing_document", @"The document is not open.");
		return NO;
	}
	MADQLExecutionOptions *effectiveOptions = options ?: [[MADQLExecutionOptions alloc] init];
	NSDictionary<NSString *, id> *effectiveParameterValues = parameterValues ?: effectiveOptions.parameterValues;
	if (parameterValues != nil && effectiveOptions.parameterValues != nil &&
		![parameterValues isEqualToDictionary: effectiveOptions.parameterValues]) {
		if (error) *error = MADQLRefreshError(@"E_BINDING", @"parameter_values_conflict",
			@"The supplied parameter values disagree with the execution options' parameter values.");
		return NO;
	}
	effectiveOptions.parameterValues = effectiveParameterValues;
	if (effectiveOptions.pageLimit != 0 || effectiveOptions.pageOffset != 0 ||
		effectiveOptions.selectedColumnKeys.count > 0) {
		if (error) *error = MADQLRefreshError(@"E_UNSUPPORTED", @"pagination_not_supported",
			@"A document refresh cannot page or project the published result; refresh the complete definition.");
		return NO;
	}

	// Store-backed preparation (reading the definition, catalog and binding)
	// runs on the main queue when the refresh was started from a background
	// thread, because the store context is main-queue-owned.  Execution and
	// publication then run on the caller's thread.
	__block MADQLBoundStatement *bound = nil;
	__block NSDictionary<NSString *, MADQLSourceDescriptor *> *resolvedDescriptors = descriptors;
	__block NSError *prepError = nil;
	void (^prepare)(void) = ^{
		MADStore *store = document.storeContext.store;
		MADQLDocumentStoredProgram *program = [MADQLDocumentPersistence readProgramFromStore: store error: &prepError];
		if (program == nil) return;
		if (!MADQLValidateParameterValues(program.statement, effectiveParameterValues, YES, &prepError)) return;
		RptqDocument *model = document.activeDocumentModel;
		if (resolvedDescriptors == nil) {
			resolvedDescriptors = [MADQLDocumentAuthoring sourceDescriptorsForModel: model
																			sources: program.sources
																		documentURL: documentURL
																			  error: &prepError];
			if (resolvedDescriptors == nil) return;
		}
		NSMutableDictionary<NSString *, NSNumber *> *databaseIDs = [NSMutableDictionary dictionary];
		for (MADQLDocumentSource *source in program.sources) {
			databaseIDs[source.logicalName] = @(source.databaseIdentifier);
		}
		MADQLDocumentCatalog *catalog = [[MADQLDocumentCatalog alloc] initWithModel: model
													   sourceDatabaseIdentifiers: databaseIDs];
		MADQLDocumentStoredProgram *bindingProgram = [MADQLDocumentPersistence readProgramFromStore: store error: &prepError];
		if (bindingProgram == nil) return;
		bound = [MADQLBinder bindStatement: bindingProgram.statement
								  bindings: resolvedDescriptors
								   catalog: catalog];
		if (!bound.succeeded) {
			prepError = MADQLErrorWithDiagnostics(bound.diagnostics, @"bind");
			bound = nil;
		}
	};
	if ([NSThread isMainThread]) {
		prepare();
	} else {
		dispatch_sync(dispatch_get_main_queue(), prepare);
	}
	if (prepError != nil || bound == nil) {
		if (error) *error = prepError ?: MADQLRefreshError(@"E_INTERNAL", @"bind_failed", @"The MADQL definition could not be bound.");
		return NO;
	}
	// Publish the effective typed values as the caller's publication identity
	// input; only the keyed fingerprint reaches the receipt.
	NSDictionary<NSString *, id> *previousPublicationValues = nil;
	BOOL configuresPublicationValues = [document conformsToProtocol: @protocol(MADDocumentPublicationParameterConfiguration)];
	if (configuresPublicationValues) {
		id<MADDocumentPublicationParameterConfiguration> configured = (id<MADDocumentPublicationParameterConfiguration>)document;
		previousPublicationValues = configured.publicationParameterValues;
		configured.publicationParameterValues = effectiveParameterValues;
	}
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithBoundStatement: bound
																   bindings: resolvedDescriptors
																   provider: provider
																	options: effectiveOptions];
	NSTimeInterval started = [NSProcessInfo processInfo].systemUptime;
	NSError *executeError = nil;
	void (^restorePublicationValues)(void) = ^{
		if (configuresPublicationValues) {
			((id<MADDocumentPublicationParameterConfiguration>)document).publicationParameterValues = previousPublicationValues;
		}
	};
	MADQueryResult *result = [executor executeWithError: &executeError];
	if (result == nil) {
		restorePublicationValues();
		if (error) *error = executeError ?: MADQLRefreshError(@"E_INTERNAL", @"execute_failed", @"The MADQL query failed.");
		return NO;
	}
	if (result.truncated || result.returned != result.rowCount) {
		restorePublicationValues();
		if (error) *error = MADQLRefreshError(@"E_LIMIT", @"truncated_result",
			@"The MADQL result was truncated; a partial result cannot be published as the report.");
		return NO;
	}

	// Verify the result columns match the stored root projection exactly.
	MADQLBoundNode *rootNode = bound.nodesByID[bound.rootNodeID];
	NSArray<MADQLBoundOutput *> *rootOutputs = rootNode.outputs ?: @[];
	if (result.columns.count != rootOutputs.count) {
		restorePublicationValues();
		if (error) *error = MADQLRefreshError(@"E_INVALID", @"output_projection_mismatch",
			@"The executed result's column count disagrees with the stored MADQL projection.");
		return NO;
	}
	for (NSUInteger index = 0; index < rootOutputs.count; index++) {
		MADQLBoundOutput *output = rootOutputs[index];
		MADQueryColumn *column = result.columns[index];
		if (!MADQLRefreshResultColumnMatchesOutput(column, output)) {
			restorePublicationValues();
			if (error) *error = MADQLRefreshError(@"E_INVALID", @"output_projection_mismatch",
				[NSString stringWithFormat: @"The executed result column '%@' disagrees with the stored output '%@'.",
					column.key, output.key]);
			return NO;
		}
	}

	NSError *stageError = nil;
	MADDataResult *staged = [document beginRefreshResultWithError: &stageError];
	if (staged == nil) {
		restorePublicationValues();
		if (error) *error = stageError ?: MADQLRefreshError(@"E_INTERNAL", @"stage_failed", @"The result could not be staged.");
		return NO;
	}
	MADDataTableFast *table = staged.dataTable;
	[table removeAllObjects];
	for (MADQueryColumn *column in result.columns) {
		MADDataColumn *dataColumn = [[MADDataColumn alloc] initWithIdentifier: column.key];
		dataColumn.fieldName = column.key;
		dataColumn.caption = column.name;
		dataColumn.type = MADQLRefreshCacheDataType(column.kind);
		dataColumn.dataPercision = column.scale;
		[table addColumn: dataColumn];
	}
	[table beginBulkInsert];
	BOOL rowsOK = YES;
	NSError *rowError = nil;
	for (NSUInteger rowIndex = 0; rowIndex < result.returned; rowIndex++) {
		@autoreleasepool {
			NSArray *values = [result rowAtIndex: rowIndex];
			if (values == nil || values.count != result.columns.count) {
				rowsOK = NO;
				rowError = [result rowReadError] ?: MADQLRefreshError(@"E_OUTPUT", @"row_read_failed",
					[NSString stringWithFormat: @"Result row %lu could not be read.", (unsigned long)rowIndex]);
				break;
			}
			NSMutableDictionary *row = [NSMutableDictionary dictionaryWithCapacity: values.count];
			for (NSUInteger columnIndex = 0; columnIndex < result.columns.count; columnIndex++) {
				row[result.columns[columnIndex].key] = values[columnIndex];
			}
			NSError *insertError = nil;
			if (![table addRowWithDataForFieldKeys: row error: &insertError]) {
				rowsOK = NO;
				rowError = insertError ?: MADQLRefreshError(@"E_INPUT", @"row_insert_failed",
					[NSString stringWithFormat: @"Result row %lu could not be stored.", (unsigned long)rowIndex]);
				break;
			}
		}
	}
	[table endBulkInsert];
	if (!rowsOK) {
		[document discardPendingResult];
		restorePublicationValues();
		if (error) *error = rowError;
		return NO;
	}

	NSTimeInterval elapsed = [NSProcessInfo processInfo].systemUptime - started;
	if (elapsed < 0 || !isfinite(elapsed)) elapsed = 0;
	MADRefreshTelemetryBuilder *builder =
		[[MADRefreshTelemetryBuilder alloc] initWithGenerationIdentifier: staged.identifier];
	unsigned long long sourceRows = 0;
	for (MADQLExecutionRecord *record in executor.executionTrace) {
		if (record.nodeKind == MADQLBoundNodeKindSourceLocal) {
			sourceRows += record.rowsMaterialized;
		}
	}
	[builder addSourceRowsReceived: sourceRows];
	[builder setTotalRefreshSeconds: elapsed];
	MADRefreshTelemetry *telemetry = [builder telemetry];

	NSError *publishError = nil;
	if (![document publishPendingResult: staged
				  installingNodeResults: nil
					   refreshTelemetry: telemetry
								  error: &publishError]) {
		[document discardPendingResult];
		restorePublicationValues();
		if (error) *error = publishError ?: MADQLRefreshError(@"E_OUTPUT", @"publish_failed",
			@"The MADQL result could not be published.");
		return NO;
	}
	restorePublicationValues();
	if (traceOut != NULL) *traceOut = executor.executionTrace;
	if (error != NULL) *error = nil;
	return YES;
}

@end
