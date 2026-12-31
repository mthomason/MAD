//
//  MADExecutionDefinitionTestBody.h
//  MADTests / Linux Tests / Windows Engine Tests (shared portable body)
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Shared permanent tests for the R1.0D3C execution-definition projection,
//  compatibility decisions and preview provenance/promotion eligibility.
//  The wrapper defines MAD_PASS/MAD_PASS_EQUAL before including this header.
//

#import <Foundation/Foundation.h>

#import <MAD/MADExecutionDefinition.h>
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADDocumentObjectType.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqDocumentElementLabelDataField.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabase+Extras.h>
#import <MAD/RptqDatabaseCredentals.h>
#import <MAD/RptqDatabaseSchemaTable.h>
#import <MAD/RptqDatabaseSchemaField.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQueryTable.h>
#import <MAD/RptqQueryTable+Extras.h>
#import <MAD/RptqQueryField.h>
#import <MAD/RptqQueryField+Extras.h>
#import <MAD/RptqStoreContext.h>
#import <MADFoundation/MADSHA256.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>
#import <MAD/MADQLDocumentAuthoring.h>
#import <MAD/MADQLStatement.h>
#import <MAD/MADQLBinding.h>
#import <MAD/MADQLSource.h>
#import <MAD/MADQLCheck.h>

#if defined(__APPLE__)
#import <sqlite3.h>
#else
#import <MADSqlite3/sqlite3.h>
#endif

#include <stdio.h>
#include <string.h>

NS_ASSUME_NONNULL_BEGIN

static NSString *MADEDTNewDirectory(void) {
	NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat:@"mad-edt-%@", NSUUID.UUID.UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:path
							  withIntermediateDirectories:YES
											   attributes:nil error:NULL];
	return path;
}

static BOOL MADEDTExecSQL(NSURL *url, NSString *sql) {
	sqlite3 *database = NULL;
	int flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX;
#if defined(_WIN32)
	const char *path = url.path.UTF8String;
#else
	const char *path = url.path.fileSystemRepresentation;
#endif
	if (sqlite3_open_v2(path, &database, flags, NULL) != SQLITE_OK) {
		if (database != NULL) sqlite3_close(database);
		return NO;
	}
	char *message = NULL;
	int status = sqlite3_exec(database, sql.UTF8String, NULL, NULL, &message);
	if (message != NULL) sqlite3_free(message);
	sqlite3_close(database);
	return status == SQLITE_OK;
}

/// Builds a small deterministic classic document with a sibling SQLite source.
/// `fieldOrder` controls query-field creation order (and therefore identifiers);
/// `activeFields` controls the dynamic layout labels, which drive the classic
/// active-field projection.  `labelText` changes only presentation text.
static MADHeadlessDocument * _Nullable MADEDTCreateClassicDocument(NSString *directory,
																  NSString *fileName,
																  NSArray<NSString *> *fieldOrder,
																  NSArray<NSString *> *activeFields,
																  NSString *labelText,
																  NSError * _Nullable * _Nullable outError) {
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"ledger.sqlite3"]];
	NSString *ddl = @"CREATE TABLE ledger(entry_id INTEGER PRIMARY KEY, label TEXT, note TEXT);";
	if (!MADEDTExecSQL(sourceURL, ddl)) {
		if (outError != NULL) *outError = [NSError errorWithDomain:@"MADEDT" code:1
														  userInfo:@{ NSLocalizedDescriptionKey: @"source setup failed" }];
		return nil;
	}
	NSURL *documentURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:fileName]];
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:sourceURL];
	NSError *error = nil;
	MADHeadlessDocument *authored = [MADHeadlessDocument createDocumentAtURL:documentURL
													   withDatabaseConnection:connection
																 credentials:nil
																	   error:&error];
	if (authored == nil) {
		if (outError != NULL) *outError = error;
		return nil;
	}
	RptqStoreContext *context = authored.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqDatabase *database = model.hasDatabaseSchemas.anyObject;
	RptqDatabaseSchemaTable *schemaTable = nil;
	for (RptqDatabaseSchemaTable *candidate in database.hasTables) {
		if ([candidate.name isEqualToString:@"ledger"]) { schemaTable = candidate; break; }
	}
	if (schemaTable == nil) {
		if (outError != NULL) *outError = [NSError errorWithDomain:@"MADEDT" code:2
														  userInfo:@{ NSLocalizedDescriptionKey: @"schema missing" }];
		return nil;
	}
	NSMutableDictionary<NSString *, RptqDatabaseSchemaField *> *schemaByName = [NSMutableDictionary dictionary];
	for (RptqDatabaseSchemaField *schemaField in schemaTable.hasFields) {
		schemaByName[schemaField.name] = schemaField;
	}
	RptqQuery *query = database.defaultQuery;
	RptqQueryTable *queryTable = [RptqQueryTable newQueryTableForSchemaTable:schemaTable
																   database:database
												   forManagedObjectContext:context];
	NSMutableSet *queryFields = [NSMutableSet set];
	NSMutableDictionary<NSString *, RptqQueryField *> *fieldByName = [NSMutableDictionary dictionary];
	for (NSString *fieldName in fieldOrder) {
		RptqDatabaseSchemaField *schemaField = schemaByName[fieldName];
		if (schemaField == nil) continue;
		RptqQueryField *queryField = [RptqQueryField newQueryField:context];
		queryField.inQueryTable = queryTable;
		queryField.databaseSchemaField = schemaField;
		[queryFields addObject:queryField];
		fieldByName[fieldName] = queryField;
	}
	queryTable.hasQueryFields = queryFields;
	for (NSString *activeName in activeFields) {
		RptqQueryField *field = fieldByName[activeName];
		if (field == nil) continue;
		RptqDocumentElementLabelDataField *label =
			(RptqDocumentElementLabelDataField *)[context insertObjectForEntity:@"RptqDocumentElementLabelDataField"
																	 identifier:0];
		label.type = MADPrintPageElementTypeLabelDynamic;
		label.referencesQueryField = field;
		label.text = labelText.length > 0 ? labelText : activeName;
	}
	// Store the sibling SQLite source by relative filename so the definition
	// projection vector does not embed a machine-specific temporary path.
	RptqDatabaseCredentals *credential = database.ownedByUser;
	if (credential != nil) {
		credential.host = @"ledger.sqlite3";
		credential.dbname = @"ledger.sqlite3";
		credential.key = @"sqlite3://ledger.sqlite3";
	}
	if (query == nil || ![context save:&error] ||
		![authored writeToURL:documentURL reproducible:YES error:&error]) {
		if (outError != NULL) *outError = error;
		return nil;
	}
	(void)query;
	return authored;
}

static void testExecutionDefinitionProjectionFixedVectorsAndExclusions(void) {
	NSString *directory = MADEDTNewDirectory();
	NSError *error = nil;
	MADHeadlessDocument *document = MADEDTCreateClassicDocument(
		directory, @"Vector.mad", @[@"entry_id", @"label", @"note"],
		@[@"entry_id", @"label"], @"Original label", &error);
	MAD_PASS(document != nil, "classic test document was authored: %s", MADVRUTF8(error));
	if (document == nil) return;
	MADExecutionDefinitionSnapshot *snapshot =
		[MADExecutionDefinitionSnapshot snapshotForDocument:document error:&error];
	MAD_PASS(snapshot != nil, "classic definition snapshot captured: %s", MADVRUTF8(error));
	if (snapshot == nil) return;
	MAD_PASS_EQUAL(snapshot.scheme, MADExecutionDefinitionScheme, "projection scheme");
	MAD_PASS_EQUAL(snapshot.modeToken, @"classic", "classic mode token");
	MAD_PASS(snapshot.requiredNodeIdentifiers.count == 0, "classic has no non-root nodes");
	MAD_PASS(snapshot.parameterDeclared == NO, "classic declares no parameters");
	MAD_PASS(snapshot.parameterDeclarationDigest.length == 64, "declaration digest is SHA-256 hex");
	MAD_PASS(snapshot.digest.length == 64, "definition digest is SHA-256 hex");
	// Fixed vector: an independently written reference encoder of the documented
	// MAD-EXECUTION-DEFINITION-V1 byte grammar over this one-database, one-query,
	// two-active-field fixture produces this SHA-256 on every platform.
	// Presentation exclusions proven below: dynamic label display text and
	// document archive revision are not part of the execution definition.
	MAD_PASS_EQUAL(snapshot.digest,
				   @"721d9216e24d1846b57588a601ca702650540627a3872b38c0e91a20ccb4ee40",
				   "fixed portable classic projection vector digest");

	// Equivalent save/reload: exactly the same definition bytes must produce the
	// same digest on every platform.
	NSData *documentBytesBefore = [NSData dataWithContentsOfURL:document.fileURL];
	MADHeadlessDocument *reloaded = [[MADHeadlessDocument alloc] initWithFileURL:document.fileURL];
	MAD_PASS([reloaded readFromURL:document.fileURL error:&error],
			 "reloaded classic document opened: %s", MADVRUTF8(error));
	MADExecutionDefinitionSnapshot *reloadedSnapshot =
		[MADExecutionDefinitionSnapshot snapshotForDocument:reloaded error:&error];
	MAD_PASS(reloadedSnapshot != nil && [reloadedSnapshot.digest isEqualToString:snapshot.digest],
			 "equivalent save/reload produces the identical projection digest");
	MAD_PASS([reloadedSnapshot.scheme isEqualToString:snapshot.scheme] &&
			 [reloadedSnapshot.modeToken isEqualToString:snapshot.modeToken] &&
			 [reloadedSnapshot.parameterDeclarationDigest isEqualToString:snapshot.parameterDeclarationDigest],
			 "save/reload keeps scheme, mode and declaration digest");

	// Presentation-only change: layout label display text is excluded from the
	// execution projection; the saved archive revision changes while the
	// definition digest does not.
	RptqStoreContext *context = reloaded.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqDatabase *database = model.hasDatabaseSchemas.anyObject;
	int64_t queryId = database.defaultQuery.identifier;
	NSArray *labels = [context objectsForEntity:@"RptqDocumentElementLabelDataField"];
	MAD_PASS(labels.count == 2, "two dynamic labels exist for the two active fields");
	for (RptqDocumentElementLabelDataField *label in labels) {
		label.text = @"Changed presentation text";
	}
	MAD_PASS([context save:&error], "presentation change saved to working store: %s", MADVRUTF8(error));
	MAD_PASS([reloaded writeToURL:reloaded.fileURL reproducible:YES error:&error],
			 "presentation change archived: %s", MADVRUTF8(error));
	NSData *documentBytesAfter = [NSData dataWithContentsOfURL:reloaded.fileURL];
	MAD_PASS(documentBytesBefore != nil && ![documentBytesBefore isEqualToData:documentBytesAfter],
			 "presentation-only edit changes saved document bytes");
	MADExecutionDefinitionSnapshot *presentationSnapshot =
		[MADExecutionDefinitionSnapshot snapshotForDocument:reloaded error:&error];
	MAD_PASS(presentationSnapshot != nil &&
			 [presentationSnapshot.digest isEqualToString:snapshot.digest],
			 "presentation-only edit is excluded from the execution definition digest");
	(void)queryId;

	// Order-sensitive change: reversing query-field creation order changes field
	// identities and therefore the projection digest.
	NSString *reversedDirectory = MADEDTNewDirectory();
	error = nil;
	MADHeadlessDocument *reversed = MADEDTCreateClassicDocument(
		reversedDirectory, @"Reversed.mad", @[@"note", @"label", @"entry_id"],
		@[@"entry_id", @"label"], @"Original label", &error);
	MAD_PASS(reversed != nil, "order-variant document authored: %s", MADVRUTF8(error));
	MADExecutionDefinitionSnapshot *reversedSnapshot =
		reversed != nil ? [MADExecutionDefinitionSnapshot snapshotForDocument:reversed error:&error] : nil;
	MAD_PASS(reversedSnapshot != nil &&
			 ![reversedSnapshot.digest isEqualToString:snapshot.digest],
			 "field creation order is order-sensitive in the projection digest");

	// Selected-field-set change (a projection difference) also changes the digest.
	NSString *subsetDirectory = MADEDTNewDirectory();
	error = nil;
	MADHeadlessDocument *subset = MADEDTCreateClassicDocument(
		subsetDirectory, @"Subset.mad", @[@"entry_id", @"label", @"note"],
		@[@"entry_id"], @"Original label", &error);
	MAD_PASS(subset != nil, "projection-subset document authored: %s", MADVRUTF8(error));
	MADExecutionDefinitionSnapshot *subsetSnapshot =
		subset != nil ? [MADExecutionDefinitionSnapshot snapshotForDocument:subset error:&error] : nil;
	MAD_PASS(subsetSnapshot != nil &&
			 ![subsetSnapshot.digest isEqualToString:snapshot.digest],
			 "selected active-field projection change is order-sensitive in the digest");

	// Owning database identity is part of each query projection: with the
	// database inventory, identifiers, schema tables, fields and query text held
	// fixed, rebinding a reachable leaf query to another stored database changes
	// the digest.
	RptqStoreContext *composedContext = reloaded.storeContext;
	RptqDocument *composedModel = [RptqDocument newDocumentReadFromManagedObjectContext:composedContext];
	error = nil;
	RptqQuery *composedRoot = [composedModel convertToCompositionWithChildName:@"child" error:&error];
	MAD_PASS(composedRoot != nil, "classic document converted to composition: %s", MADVRUTF8(error));
	if (composedRoot != nil) {
		RptqQuery *childQuery = nil;
		for (RptqQuery *candidate in [composedContext objectsForEntity:@"RptqQuery"]) {
			if ([candidate.name isEqualToString:@"child"]) { childQuery = candidate; break; }
		}
		RptqDatabase *secondDatabase =
			(RptqDatabase *)[composedContext insertObjectForEntity:@"RptqDatabase" identifier:0];
		secondDatabase.databaseDriverType = @"Sqlite 3";
		secondDatabase.databaseDriverTypeEnum = 10;
		[composedContext addObject:secondDatabase
				 toRelationshipNamed:@"hasDatabaseSchemas"
							onObject:composedModel];
		MADExecutionDefinitionSnapshot *composedBefore =
			[MADExecutionDefinitionSnapshot snapshotForDocument:reloaded error:&error];
		MAD_PASS(composedBefore != nil && [composedBefore.modeToken isEqualToString:@"composed"],
				 "composed definition snapshot captured: %s", MADVRUTF8(error));
		MAD_PASS(childQuery != nil && childQuery.inDatabase.identifier == 1,
				 "converted child starts on the original database");
		[childQuery setValue:secondDatabase forKey:@"inDatabase"];
		MADExecutionDefinitionSnapshot *composedAfter =
			[MADExecutionDefinitionSnapshot snapshotForDocument:reloaded error:&error];
		MAD_PASS(composedAfter != nil && composedBefore != nil &&
				 ![composedAfter.digest isEqualToString:composedBefore.digest],
				 "rebinding a reachable leaf to another stored database changes the projection digest: %s",
				 MADVRUTF8(error));
	}

	// Stored driver metadata must be explicit enough to identify a driver
	// deterministically: a textual databaseDriverType alone (no credential
	// driverID and no numeric enum) is unavailable evidence with a machine reason,
	// never an unrestricted SQLite fallback. Restoring the explicit metadata
	// restores the identical projection.
	NSString *metadataDirectory = MADEDTNewDirectory();
	error = nil;
	MADHeadlessDocument *metadataDocument = MADEDTCreateClassicDocument(
		metadataDirectory, @"MissingDriverMetadata.mad", @[@"entry_id", @"label", @"note"],
		@[@"entry_id", @"label"], @"Metadata", &error);
	MAD_PASS(metadataDocument != nil, "driver metadata fixture authored: %s", MADVRUTF8(error));
	if (metadataDocument != nil) {
		RptqDatabase *metadataDatabase = metadataDocument.activeDocumentModel.hasDatabaseSchemas.anyObject;
		RptqDatabaseCredentals *metadataCredential = metadataDatabase.ownedByUser;
		MADExecutionDefinitionSnapshot *completeSnapshot =
			[MADExecutionDefinitionSnapshot snapshotForDocument:metadataDocument error:&error];
		MAD_PASS(completeSnapshot != nil && completeSnapshot.digest.length == 64,
				 "complete stored driver metadata captures the definition: %s", MADVRUTF8(error));
		NSString *savedDriverID = metadataCredential.driverID;
		int16_t savedEnum = metadataDatabase.databaseDriverTypeEnum;
		NSString *savedText = metadataDatabase.databaseDriverType;
		metadataCredential.driverID = nil;
		metadataDatabase.databaseDriverTypeEnum = MADDatabaseTypeUnknown;
		metadataDatabase.databaseDriverType = @"Sqlite 3";
		NSError *metadataError = nil;
		MADExecutionDefinitionSnapshot *missingSnapshot =
			[MADExecutionDefinitionSnapshot snapshotForDocument:metadataDocument error:&metadataError];
		MAD_PASS(missingSnapshot == nil &&
				 metadataError != nil &&
				 [metadataError.domain isEqualToString:MADExecutionDefinitionErrorDomain] &&
				 metadataError.code == MADExecutionDefinitionErrorUnsupportedDocument &&
				 [metadataError.userInfo[MADExecutionDefinitionReasonErrorKey]
						isEqualToString:@"driver_identifier_unavailable"],
				 "missing credential driverID and enum refuses deterministically: %s",
				 MADVRUTF8(metadataError));
		metadataCredential.driverID = savedDriverID;
		metadataDatabase.databaseDriverTypeEnum = savedEnum;
		metadataDatabase.databaseDriverType = savedText;
		MADExecutionDefinitionSnapshot *restoredSnapshot =
			[MADExecutionDefinitionSnapshot snapshotForDocument:metadataDocument error:&error];
		MAD_PASS(restoredSnapshot != nil && completeSnapshot != nil &&
				 [restoredSnapshot.digest isEqualToString:completeSnapshot.digest],
				 "restoring explicit driver metadata restores the identical definition digest: %s",
				 MADVRUTF8(error));
	}
}

@interface MADEDTParameterCatalog : NSObject <MADQLSourceCatalog>
@property (nonatomic, copy) NSArray<MADQLTableInfo *> *tables;
@end

@implementation MADEDTParameterCatalog
- (nullable NSArray<MADQLTableInfo *> *)tablesForSourceNamed:(NSString *) __unused name
													  error:(NSError * _Nullable __autoreleasing *) __unused error {
	return self.tables;
}
@end

/// Builds a genuinely parameterized MADQL document over a sibling SQLite
/// source.  Its stored program declares `PARAMETER minimum INTEGER`, so the
/// engine projection reports parameterDeclared YES and a real declaration
/// digest; no refresh or execution is needed for definition/provenance facts.
static MADHeadlessDocument * _Nullable MADEDTCreateParameterizedDocument(NSString *directory,
																		 NSString *fileName,
																		 NSError * _Nullable * _Nullable outError) {
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"param.sqlite3"]];
	NSString *ddl = @"CREATE TABLE ledger(entry_id INTEGER PRIMARY KEY, amount INTEGER);"
		"INSERT INTO ledger VALUES (1, 10); INSERT INTO ledger VALUES (2, 20);";
	if (!MADEDTExecSQL(sourceURL, ddl)) {
		if (outError != NULL) *outError = [NSError errorWithDomain:@"MADEDT" code:10
														  userInfo:@{ NSLocalizedDescriptionKey: @"parameter source setup failed" }];
		return nil;
	}
	MADQLSourceSchemaField *idField = [[MADQLSourceSchemaField alloc] init];
	idField.name = @"entry_id"; idField.typeName = @"Integer"; idField.primaryKey = YES;
	MADQLSourceSchemaField *amountField = [[MADQLSourceSchemaField alloc] init];
	amountField.name = @"amount"; amountField.typeName = @"Integer";
	MADQLSourceSchemaTable *table = [[MADQLSourceSchemaTable alloc] init];
	table.nameComponents = @[ @"ledger" ];
	table.fields = @[ idField, amountField ];
	MADQLSourceSchema *schema = [[MADQLSourceSchema alloc] init];
	schema.tables = @[ table ];
	MADQLSourceDescriptor *descriptor = [[MADQLSourceDescriptor alloc] initWithLogicalName:@"ledger"
																				driverToken:@"sqlite3"
																					   host:nil
																					   port:0
																				   database:nil
																				   instance:nil
																				   filePath:sourceURL.path];
	NSDictionary<NSString *, MADQLSourceDescriptor *> *descriptors = @{ @"ledger": descriptor };
	NSDictionary<NSString *, MADQLSourceSchema *> *schemas = @{ @"ledger": schema };
	MADQLTableInfo *tableInfo = [[MADQLTableInfo alloc] initWithName:@"ledger"
															  fields:@[
		[[MADQLFieldInfo alloc] initWithName:@"entry_id" typeName:@"Integer"
										kind:MADQueryValueKindForTypeName(@"Integer")],
		[[MADQLFieldInfo alloc] initWithName:@"amount" typeName:@"Integer"
										kind:MADQueryValueKindForTypeName(@"Integer")],
	]];
	MADEDTParameterCatalog *catalog = [[MADEDTParameterCatalog alloc] init];
	catalog.tables = @[ tableInfo ];
	NSString *programText =
		@"PARAMETER minimum INTEGER;\n"
		@"SELECT l.entry_id AS entry_id, l.amount AS amount FROM ledger AS l "
		@"WHERE l.entry_id >= :minimum ORDER BY l.entry_id ASC;\n";
	MADQLStatementParseResult *structure = MADQLParseStatement(programText);
	MADQLStatementParseResult *bindingParse = MADQLParseStatement(programText);
	if (!structure.succeeded || structure.statement == nil ||
		!bindingParse.succeeded || bindingParse.statement == nil) {
		if (outError != NULL) *outError = [NSError errorWithDomain:@"MADEDT" code:11
														  userInfo:@{ NSLocalizedDescriptionKey: @"parameter program parse failed" }];
		return nil;
	}
	MADQLBoundStatement *bound = [MADQLBinder bindStatement:bindingParse.statement
												  bindings:descriptors
												   catalog:catalog];
	if (!bound.succeeded) {
		if (outError != NULL) *outError = [NSError errorWithDomain:@"MADEDT" code:12
														  userInfo:@{ NSLocalizedDescriptionKey: @"parameter program bind failed" }];
		return nil;
	}
	NSURL *documentURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:fileName]];
	return [MADQLDocumentAuthoring createDocumentAtURL:documentURL
											   program:structure.statement
										boundStatement:bound
										   descriptors:descriptors
											   schemas:schemas
												 error:outError];
}

static NSString * const MADEDTContextKeyId =
	@"3333333333333333333333333333333333333333333333333333333333333333";
static NSString * const MADEDTContextBinding =
	@"4444444444444444444444444444444444444444444444444444444444444444";
static NSString * const MADEDTUnmatchedKeyId =
	@"1111111111111111111111111111111111111111111111111111111111111111";
static NSString * const MADEDTSourceDigest =
	@"2222222222222222222222222222222222222222222222222222222222222222";

static MADReceiptV3Source *MADEDTSourceWithDriver(NSString *keyId, NSString *driver) {
	return [[MADReceiptV3Source alloc] initWithDriver:driver
										identityScheme:@"MAD-SOURCE-IDENTITY-V1"
									 identityAlgorithm:@"hmac-sha256"
										  identityKeyId:keyId
										 identityDigest:MADEDTSourceDigest];
}

/// Coherent synthetic trusted source token: same key id as the execution
/// context and the observed sqlite3 driver.
static MADReceiptV3Source *MADEDTSource(void) {
	return MADEDTSourceWithDriver(MADEDTContextKeyId, @"sqlite3");
}

static void MADEDTExpectPromotionRefused(MADExecutionProvenance * _Nullable candidate,
											id<MADDocumentDataProtocol> document,
											NSURL *documentURL,
											NSString *publicationId,
											NSDate *publicationDate,
											NSString *label) {
	MAD_PASS(candidate != nil && !candidate.completeForPublication,
			 "%s is incomplete publication provenance", MADVRUTF8(label));
	NSError *error = nil;
	MADExecutionPreviewPromotionPlan *plan =
		MADExecutionPreviewPromotionCreate(candidate, document, documentURL,
										   publicationId, publicationDate, &error);
	MAD_PASS(plan == nil &&
			 [error.userInfo[MADExecutionDefinitionReasonErrorKey] isEqualToString:@"missing_execution_provenance"],
			 "%s refuses preview promotion: %s", MADVRUTF8(label), MADVRUTF8(error));
}

static void testExecutionCompatibilityAndPreviewEligibility(void) {
	NSString *directory = MADEDTNewDirectory();
	NSError *error = nil;
	MADHeadlessDocument *document = MADEDTCreateClassicDocument(
		directory, @"Compat.mad", @[@"entry_id", @"label", @"note"],
		@[@"entry_id", @"label"], @"Original label", &error);
	MAD_PASS(document != nil, "compatibility document authored: %s", MADVRUTF8(error));
	if (document == nil) return;
	MADExecutionDefinitionSnapshot *definition =
		[MADExecutionDefinitionSnapshot snapshotForDocument:document error:&error];
	MADExecutionSourceContextSnapshot *source =
		[MADExecutionSourceContextSnapshot snapshotForDocument:document
												   documentURL:document.fileURL
														 error:&error];
	MAD_PASS(definition != nil && source != nil, "definition and source snapshots captured: %s", MADVRUTF8(error));
	if (definition == nil || source == nil) return;
	// Equivalent document URL spellings (a directory component traversing back
	// with "..") must resolve the local SQLite source to one canonical path and
	// therefore one source-context digest on Apple as well as the headless
	// platforms.  This covers the Apple execution-definition path normalization
	// on macOS and the iOS Simulator through the shared MADTests body.
	NSString *traversalDirectory = [directory stringByAppendingPathComponent:@"Sub"];
	[[NSFileManager defaultManager] createDirectoryAtPath:traversalDirectory
							  withIntermediateDirectories:YES
											   attributes:nil error:NULL];
	NSURL *traversalURL = [NSURL fileURLWithPath:
		[[traversalDirectory stringByAppendingPathComponent:@".."]
			stringByAppendingPathComponent:@"Compat.mad"]];
	error = nil;
	MADExecutionSourceContextSnapshot *traversalSource =
		[MADExecutionSourceContextSnapshot snapshotForDocument:document
												   documentURL:traversalURL
														 error:&error];
	MAD_PASS(traversalSource != nil && [traversalSource.digest isEqualToString:source.digest],
			 "document URL path normalization preserves the execution source-context digest: %s",
			 MADVRUTF8(error));
	NSString *revisionA = @"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
	NSString *revisionB = @"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb";

	MADExecutionCompatibilityResult *same =
		[MADExecutionCompatibility evaluateCapturedDefinition:definition
											 currentDefinition:definition
										  currentDocumentRevision:revisionA
										 capturedDocumentRevision:revisionA];
	MAD_PASS(same.compatible && same.outcome == MADExecutionCompatibilityOutcomeCompatible &&
			 same.warnings.count == 0, "identical definition/revision is compatible");
	MADExecutionCompatibilityResult *revision =
		[MADExecutionCompatibility evaluateCapturedDefinition:definition
											 currentDefinition:definition
										  currentDocumentRevision:revisionB
										 capturedDocumentRevision:revisionA];
	MAD_PASS(revision.compatible &&
			 revision.outcome == MADExecutionCompatibilityOutcomeCompatibleRevisionDifference &&
			 [revision.warnings containsObject:@"presentation_only_revision_difference"],
			 "presentation-only revision difference is compatible with warning");
	MADExecutionCompatibilityResult *missingDefinition =
		[MADExecutionCompatibility evaluateCapturedDefinition:nil
											 currentDefinition:definition
										  currentDocumentRevision:revisionA
										 capturedDocumentRevision:revisionA];
	MAD_PASS(!missingDefinition.compatible &&
			 missingDefinition.outcome == MADExecutionCompatibilityOutcomeEvidenceUnavailable &&
			 [missingDefinition.reasonToken isEqualToString:@"execution_definition_evidence_unavailable"],
			 "missing definition evidence is unavailable, not a match");

	NSString *changedDirectory = MADEDTNewDirectory();
	error = nil;
	MADHeadlessDocument *changed = MADEDTCreateClassicDocument(
		changedDirectory, @"Changed.mad", @[@"entry_id", @"label", @"note"],
		@[@"entry_id"], @"Original label", &error);
	MADExecutionDefinitionSnapshot *changedDefinition =
		changed != nil ? [MADExecutionDefinitionSnapshot snapshotForDocument:changed error:&error] : nil;
	MAD_PASS(changedDefinition != nil, "changed definition captured: %s", MADVRUTF8(error));
	MADExecutionCompatibilityResult *incompatible =
		[MADExecutionCompatibility evaluateCapturedDefinition:definition
											 currentDefinition:changedDefinition
										  currentDocumentRevision:revisionA
										 capturedDocumentRevision:revisionA];
	MAD_PASS(!incompatible.compatible &&
			 incompatible.outcome == MADExecutionCompatibilityOutcomeDefinitionIncompatible &&
			 [incompatible.categoryToken isEqualToString:@"definition_incompatible"] &&
			 [incompatible.reasonToken isEqualToString:@"execution_definition_mismatch"],
			 "changed definition is incompatible");
	MADExecutionCompatibilityResult *sameSource =
		[MADExecutionCompatibility evaluateCapturedSourceContext:source currentSourceContext:source];
	MAD_PASS(sameSource.compatible && sameSource.outcome == MADExecutionCompatibilityOutcomeCompatible,
			 "identical source context is compatible");

	// Complete provenance preserves the execution identity/time; promotion only
	// creates a plan (no writer, no document or cache mutation).  The trusted
	// source token uses the same key id as the execution context and the
	// observed sqlite3 driver so the evidence is coherent with receipt v3.
	NSString *executionId = @"11111111-1111-4111-8111-111111111111";
	NSString *publicationId = @"22222222-2222-4222-8222-222222222222";
	NSString *executedAt = @"2026-01-01T00:00:00Z";
	NSString *wrongDeclarationDigest = @"5555555555555555555555555555555555555555555555555555555555555555";
	NSArray<MADReceiptV3Source *> *sources = @[MADEDTSource()];
	MADExecutionProvenance *provenance =
		[MADExecutionProvenance provenanceForDocument:document
										  documentURL:document.fileURL
								 documentRevisionSha256:revisionA
									  executionIdentifier:executionId
											  executedAt:executedAt
								   executionContextKeyId:MADEDTContextKeyId
								executionContextBinding:MADEDTContextBinding
										expectedSources:sources
									  parameterDeclared:@NO
							 parameterDeclarationDigest:definition.parameterDeclarationDigest
							 parameterValueFingerprint:nil
											 error:&error];
	MAD_PASS(provenance != nil && provenance.completeForPublication,
			 "complete preview provenance captures definition, source and execution facts: %s", MADVRUTF8(error));
	MAD_PASS([provenance.definitionSnapshot.digest isEqualToString:definition.digest] &&
			 [provenance.sourceContextSnapshot.digest isEqualToString:source.digest],
			 "provenance embeds the engine-captured definition and source snapshots");
	NSData *documentBytesBefore = [NSData dataWithContentsOfURL:document.fileURL];
	NSDate *publicationDate = [NSDate dateWithTimeIntervalSince1970:1767225660.0]; // 00:01:00Z
	error = nil;
	MADExecutionPreviewPromotionPlan *plan =
		MADExecutionPreviewPromotionCreate(provenance, document, document.fileURL,
										   publicationId, publicationDate, &error);
	MAD_PASS(plan != nil && error == nil, "complete preview promotion plan created: %s", MADVRUTF8(error));
	MAD_PASS([plan.executionIdentifier isEqualToString:executionId] &&
			 [plan.executedAt isEqualToString:executedAt] &&
			 [plan.publicationIdentifier isEqualToString:publicationId] &&
			 [plan.publishedAt isEqualToString:@"2026-01-01T00:01:00Z"],
			 "promotion plan keeps the original execution identity/time verbatim");
	MAD_PASS([documentBytesBefore isEqualToData:[NSData dataWithContentsOfURL:document.fileURL]],
			 "preview promotion eligibility writes nothing to the document");

	// Incoherent trusted source evidence is refused even before any comparison:
	// the source key id must match the execution context (receipt v3
	// source_key_mismatch) and each source token must describe the observed
	// source fact in its declared order (source_driver_mismatch).
	MADExecutionProvenance *mismatchedKey =
		[MADExecutionProvenance provenanceForDocument:document
										  documentURL:document.fileURL
								 documentRevisionSha256:revisionA
									  executionIdentifier:executionId
											  executedAt:executedAt
								   executionContextKeyId:MADEDTContextKeyId
								executionContextBinding:MADEDTContextBinding
										expectedSources:@[MADEDTSourceWithDriver(MADEDTUnmatchedKeyId, @"sqlite3")]
									  parameterDeclared:@NO
							 parameterDeclarationDigest:definition.parameterDeclarationDigest
							 parameterValueFingerprint:nil
											 error:NULL];
	MADEDTExpectPromotionRefused(mismatchedKey, document, document.fileURL, publicationId, publicationDate,
								 @"mismatched source key id");
	MADExecutionProvenance *wrongDriver =
		[MADExecutionProvenance provenanceForDocument:document
										  documentURL:document.fileURL
								 documentRevisionSha256:revisionA
									  executionIdentifier:executionId
											  executedAt:executedAt
								   executionContextKeyId:MADEDTContextKeyId
								executionContextBinding:MADEDTContextBinding
										expectedSources:@[MADEDTSourceWithDriver(MADEDTContextKeyId, @"mysql")]
									  parameterDeclared:@NO
							 parameterDeclarationDigest:definition.parameterDeclarationDigest
							 parameterValueFingerprint:nil
											 error:NULL];
	MADEDTExpectPromotionRefused(wrongDriver, document, document.fileURL, publicationId, publicationDate,
								 @"source driver mismatching observed fact with unchanged count");

	error = nil;
	MADExecutionPreviewPromotionPlan *missingProvenance =
		MADExecutionPreviewPromotionCreate(nil, document, document.fileURL,
										   publicationId, publicationDate, &error);
	MAD_PASS(missingProvenance == nil &&
			 [error.userInfo[MADExecutionDefinitionReasonErrorKey] isEqualToString:@"missing_execution_provenance"],
			 "missing provenance refuses and never fabricates an execution time");
	MADExecutionProvenance *missingTime =
		[MADExecutionProvenance provenanceForDocument:document
										  documentURL:document.fileURL
								 documentRevisionSha256:revisionA
									  executionIdentifier:executionId
											  executedAt:nil
								   executionContextKeyId:MADEDTContextKeyId
								executionContextBinding:MADEDTContextBinding
										expectedSources:sources
									  parameterDeclared:@NO
							 parameterDeclarationDigest:definition.parameterDeclarationDigest
							 parameterValueFingerprint:nil
											 error:NULL];
	MAD_PASS(missingTime != nil && !missingTime.completeForPublication,
			 "provenance without execution time is incomplete");
	error = nil;
	MADExecutionPreviewPromotionPlan *noTimePlan =
		MADExecutionPreviewPromotionCreate(missingTime, document, document.fileURL,
										   publicationId, publicationDate, &error);
	MAD_PASS(noTimePlan == nil &&
			 [error.userInfo[MADExecutionDefinitionReasonErrorKey] isEqualToString:@"missing_execution_provenance"],
			 "incomplete provenance refuses promotion without acquiring a fabricated executedAt");
	MADExecutionProvenance *missingBinding =
		[MADExecutionProvenance provenanceForDocument:document
										  documentURL:document.fileURL
								 documentRevisionSha256:revisionA
									  executionIdentifier:executionId
											  executedAt:executedAt
								   executionContextKeyId:MADEDTContextKeyId
								executionContextBinding:nil
										expectedSources:sources
									  parameterDeclared:@NO
							 parameterDeclarationDigest:definition.parameterDeclarationDigest
							 parameterValueFingerprint:nil
											 error:NULL];
	MADEDTExpectPromotionRefused(missingBinding, document, document.fileURL, publicationId, publicationDate,
								 @"missing execution context binding");
	MADExecutionProvenance *missingSources =
		[MADExecutionProvenance provenanceForDocument:document
										  documentURL:document.fileURL
								 documentRevisionSha256:revisionA
									  executionIdentifier:executionId
											  executedAt:executedAt
								   executionContextKeyId:MADEDTContextKeyId
								executionContextBinding:MADEDTContextBinding
										expectedSources:nil
									  parameterDeclared:@NO
							 parameterDeclarationDigest:definition.parameterDeclarationDigest
							 parameterValueFingerprint:nil
											 error:NULL];
	MADEDTExpectPromotionRefused(missingSources, document, document.fileURL, publicationId, publicationDate,
								 @"missing source identity evidence");

	// Publication time cannot precede the captured execution time.
	error = nil;
	MADExecutionPreviewPromotionPlan *earlyPlan =
		MADExecutionPreviewPromotionCreate(provenance, document, document.fileURL,
										   publicationId,
										   [NSDate dateWithTimeIntervalSince1970:1767225540.0], // 23:59:00Z
										   &error);
	MAD_PASS(earlyPlan == nil &&
			 [error.userInfo[MADExecutionDefinitionReasonErrorKey] isEqualToString:@"published_before_executed"],
			 "publication time before execution time is refused");
	// A publication identity must be new and valid.
	error = nil;
	MADExecutionPreviewPromotionPlan *sameIdPlan =
		MADExecutionPreviewPromotionCreate(provenance, document, document.fileURL,
										   executionId, publicationDate, &error);
	MAD_PASS(sameIdPlan == nil &&
			 [error.userInfo[MADExecutionDefinitionReasonErrorKey] isEqualToString:@"invalid_publication_identity"],
			 "reusing the execution identifier as publication identity is refused");
	// A changed definition no longer matches the captured preview execution.
	error = nil;
	MADExecutionPreviewPromotionPlan *changedPlan =
		MADExecutionPreviewPromotionCreate(provenance,
										   changed, changed.fileURL, publicationId, publicationDate, &error);
	MAD_PASS(changedPlan == nil &&
			 [error.userInfo[MADExecutionDefinitionReasonErrorKey] isEqualToString:@"execution_definition_mismatch"],
			 "changed current definition refuses preview promotion");

	// An effective source resolution change is observed as a different source
	// context while the stored relative source definition stays unchanged.
	RptqStoreContext *context = document.storeContext;
	RptqDatabase *database = [RptqDocument newDocumentReadFromManagedObjectContext:context].hasDatabaseSchemas.anyObject;
	MAD_PASS(database != nil, "compatibility document has its source database");
	MADExecutionProvenance *relativeProvenance =
		[MADExecutionProvenance provenanceForDocument:document
										  documentURL:document.fileURL
								 documentRevisionSha256:revisionA
									  executionIdentifier:executionId
											  executedAt:executedAt
								   executionContextKeyId:MADEDTContextKeyId
								executionContextBinding:MADEDTContextBinding
										expectedSources:sources
									  parameterDeclared:@NO
							 parameterDeclarationDigest:definition.parameterDeclarationDigest
							 parameterValueFingerprint:nil
											 error:NULL];
	NSURL *otherDirectoryURL = [[document.fileURL URLByDeletingLastPathComponent]
		URLByAppendingPathComponent:@"OtherDirectory/Compat.mad"];
	error = nil;
	MADExecutionPreviewPromotionPlan *sourcePlan =
		MADExecutionPreviewPromotionCreate(relativeProvenance, document, otherDirectoryURL,
										   publicationId, publicationDate, &error);
	MAD_PASS(sourcePlan == nil &&
			 [error.userInfo[MADExecutionDefinitionReasonErrorKey] isEqualToString:@"source_context_mismatch"],
			 "changed effective source context refuses preview promotion: %s", MADVRUTF8(error));

	// Declared parameter facts must be coherent with the captured definition and
	// complete.  This classic definition declares no parameters, so a declared
	// flag contradicting the definition snapshot, a declaration digest that does
	// not match it, or a value fingerprint without a declaration is inconsistent
	// evidence; a declared parameter without a required fingerprint is incomplete.
	MADReceiptV3Fingerprint *fingerprint = [[MADReceiptV3Fingerprint alloc]
		initWithScheme:@"MAD-PARAM-VALUES-V1"
			 algorithm:@"hmac-sha256"
				 keyId:MADEDTContextKeyId
				digest:MADEDTSourceDigest];
	MADExecutionProvenance *declaredContradictsDefinition =
		[MADExecutionProvenance provenanceForDocument:document
										  documentURL:document.fileURL
								 documentRevisionSha256:revisionA
									  executionIdentifier:executionId
											  executedAt:executedAt
								   executionContextKeyId:MADEDTContextKeyId
								executionContextBinding:MADEDTContextBinding
										expectedSources:sources
									  parameterDeclared:@YES
							 parameterDeclarationDigest:wrongDeclarationDigest
							 parameterValueFingerprint:fingerprint
											 error:NULL];
	MADEDTExpectPromotionRefused(declaredContradictsDefinition, document, document.fileURL, publicationId,
								 publicationDate, @"declared parameters contradicting the definition snapshot");
	MADExecutionProvenance *declaredWrongDigest =
		[MADExecutionProvenance provenanceForDocument:document
										  documentURL:document.fileURL
								 documentRevisionSha256:revisionA
									  executionIdentifier:executionId
											  executedAt:executedAt
								   executionContextKeyId:MADEDTContextKeyId
								executionContextBinding:MADEDTContextBinding
										expectedSources:sources
									  parameterDeclared:@NO
							 parameterDeclarationDigest:wrongDeclarationDigest
							 parameterValueFingerprint:nil
											 error:NULL];
	MADEDTExpectPromotionRefused(declaredWrongDigest, document, document.fileURL, publicationId, publicationDate,
								 @"undeclared parameters with a mismatched declaration digest");
	MADExecutionProvenance *undeclaredFingerprint =
		[MADExecutionProvenance provenanceForDocument:document
										  documentURL:document.fileURL
								 documentRevisionSha256:revisionA
									  executionIdentifier:executionId
											  executedAt:executedAt
								   executionContextKeyId:MADEDTContextKeyId
								executionContextBinding:MADEDTContextBinding
										expectedSources:sources
									  parameterDeclared:@NO
							 parameterDeclarationDigest:definition.parameterDeclarationDigest
							 parameterValueFingerprint:fingerprint
											 error:NULL];
	MADEDTExpectPromotionRefused(undeclaredFingerprint, document, document.fileURL, publicationId, publicationDate,
								 @"undeclared parameters carrying a value fingerprint");
	MADExecutionProvenance *declaredMissing =
		[MADExecutionProvenance provenanceForDocument:document
										  documentURL:document.fileURL
								 documentRevisionSha256:revisionA
									  executionIdentifier:executionId
											  executedAt:executedAt
								   executionContextKeyId:MADEDTContextKeyId
								executionContextBinding:MADEDTContextBinding
										expectedSources:sources
									  parameterDeclared:@YES
							 parameterDeclarationDigest:wrongDeclarationDigest
							 parameterValueFingerprint:nil
											 error:NULL];
	MAD_PASS(declaredMissing != nil && !declaredMissing.completeForPublication,
			 "declared parameters without a value fingerprint are incomplete provenance");
	MADEDTExpectPromotionRefused(declaredMissing, document, document.fileURL, publicationId, publicationDate,
								 @"declared parameters missing the required fingerprint");

	// A genuinely parameterized definition: matching declaration and a valid
	// value fingerprint succeed; changing only the fingerprint to missing
	// refuses for the missing-fingerprint reason while the declaration still
	// matches the captured definition (the previous classic control combined a
	// contradicting declaration with a missing fingerprint and could refuse
	// before reaching the intended check).
	NSString *parameterDirectory = MADEDTNewDirectory();
	error = nil;
	MADHeadlessDocument *parameterized = MADEDTCreateParameterizedDocument(parameterDirectory, @"Param.mad", &error);
	MAD_PASS(parameterized != nil, "parameterized MADQL document authored: %s", MADVRUTF8(error));
	if (parameterized != nil) {
		MADExecutionDefinitionSnapshot *parameterizedDefinition =
			[MADExecutionDefinitionSnapshot snapshotForDocument:parameterized error:&error];
		MADExecutionSourceContextSnapshot *parameterizedSource =
			[MADExecutionSourceContextSnapshot snapshotForDocument:parameterized
													   documentURL:parameterized.fileURL
															 error:&error];
		MAD_PASS(parameterizedDefinition != nil && parameterizedDefinition.parameterDeclared &&
				 parameterizedDefinition.parameterDeclarationDigest.length == 64,
				 "parameterized definition declares parameters with a SHA-256 declaration digest: %s", MADVRUTF8(error));
		MAD_PASS(parameterizedSource != nil && parameterizedSource.sourceFacts.count == 1,
				 "parameterized source context observes one source: %s", MADVRUTF8(error));
		if (parameterizedDefinition != nil && parameterizedSource != nil) {
			NSArray<MADReceiptV3Source *> *parameterSources = @[ MADEDTSource() ];
			MADReceiptV3Fingerprint *validFingerprint = [[MADReceiptV3Fingerprint alloc]
				initWithScheme:@"MAD-PARAM-VALUES-V1"
					 algorithm:@"hmac-sha256"
						 keyId:MADEDTContextKeyId
						digest:MADEDTSourceDigest];
			MADExecutionProvenance *parameterProvenance =
				[MADExecutionProvenance provenanceForDocument:parameterized
												  documentURL:parameterized.fileURL
									 documentRevisionSha256:revisionA
									  executionIdentifier:executionId
											  executedAt:executedAt
								   executionContextKeyId:MADEDTContextKeyId
								executionContextBinding:MADEDTContextBinding
										expectedSources:parameterSources
									  parameterDeclared:@YES
							 parameterDeclarationDigest:parameterizedDefinition.parameterDeclarationDigest
							 parameterValueFingerprint:validFingerprint
											 error:&error];
			MAD_PASS(parameterProvenance != nil && parameterProvenance.completeForPublication,
					 "matching parameter declaration with a valid fingerprint is complete provenance: %s", MADVRUTF8(error));
			error = nil;
			MADExecutionPreviewPromotionPlan *parameterPlan =
				MADExecutionPreviewPromotionCreate(parameterProvenance, parameterized, parameterized.fileURL,
												   publicationId, publicationDate, &error);
			MAD_PASS(parameterPlan != nil && error == nil,
					 "matching declaration and valid fingerprint produce a preview promotion plan: %s", MADVRUTF8(error));
			MADExecutionProvenance *missingFingerprint =
				[MADExecutionProvenance provenanceForDocument:parameterized
												  documentURL:parameterized.fileURL
									 documentRevisionSha256:revisionA
									  executionIdentifier:executionId
											  executedAt:executedAt
								   executionContextKeyId:MADEDTContextKeyId
								executionContextBinding:MADEDTContextBinding
										expectedSources:parameterSources
									  parameterDeclared:@YES
							 parameterDeclarationDigest:parameterizedDefinition.parameterDeclarationDigest
							 parameterValueFingerprint:nil
											 error:&error];
			MAD_PASS(missingFingerprint != nil && !missingFingerprint.completeForPublication,
					 "matching declaration with the value fingerprint missing is incomplete provenance");
			MAD_PASS(parameterProvenance.parameterDeclarationDigest != nil &&
					 [parameterProvenance.parameterDeclarationDigest isEqualToString:
						missingFingerprint.parameterDeclarationDigest] &&
					 [parameterProvenance.executionContextKeyId isEqualToString:missingFingerprint.executionContextKeyId] &&
					 [parameterProvenance.executionContextBinding isEqualToString:missingFingerprint.executionContextBinding] &&
					 [parameterProvenance.definitionSnapshot.digest isEqualToString:
						missingFingerprint.definitionSnapshot.digest],
					 "only the value fingerprint differs between the successful and refused parameter provenance");
			error = nil;
			MADExecutionPreviewPromotionPlan *missingFingerprintPlan =
				MADExecutionPreviewPromotionCreate(missingFingerprint, parameterized, parameterized.fileURL,
												   publicationId, publicationDate, &error);
			MAD_PASS(missingFingerprintPlan == nil &&
					 [error.userInfo[MADExecutionDefinitionReasonErrorKey] isEqualToString:@"missing_execution_provenance"],
					 "missing value fingerprint alone refuses preview promotion: %s", MADVRUTF8(error));
		}
	}

	// A session-only source override replaces the effective endpoint for this
	// process while stored configuration and transport settings stay fixed.  The
	// stored-configuration snapshot only records the override-present flag, so two
	// different effective endpoints compare equal by digest; effective binding
	// cannot be established and compatibility/preview eligibility must refuse.
	NSDictionary<NSString *, id> *fixedTransport = @{ @"mode": @"fixed", @"path": @"unchanged" };
	[document setTransportConfiguration:fixedTransport forQueryIdentifier:0];
	NSURL *overrideAURL = [NSURL fileURLWithPath:
		[directory stringByAppendingPathComponent:@"override-a.sqlite3"]];
	NSURL *overrideBURL = [NSURL fileURLWithPath:
		[directory stringByAppendingPathComponent:@"override-b.sqlite3"]];
	MADDatabaseConnectionSqlite3 *overrideAConnection =
		[[MADDatabaseConnectionSqlite3 alloc] initWithUrl:overrideAURL];
	MADDatabaseConnectionSqlite3 *overrideBConnection =
		[[MADDatabaseConnectionSqlite3 alloc] initWithUrl:overrideBURL];
	NSData *overrideDocumentBytesBefore = [NSData dataWithContentsOfURL:document.fileURL];
	error = nil;
	[document setSessionConnection:overrideAConnection forQueryIdentifier:0];
	MADExecutionSourceContextSnapshot *overrideA =
		[MADExecutionSourceContextSnapshot snapshotForDocument:document
												  documentURL:document.fileURL
														error:&error];
	MADExecutionProvenance *overrideProvenance =
		[MADExecutionProvenance provenanceForDocument:document
										  documentURL:document.fileURL
								 documentRevisionSha256:revisionA
									  executionIdentifier:executionId
											  executedAt:executedAt
								   executionContextKeyId:MADEDTContextKeyId
								executionContextBinding:MADEDTContextBinding
										expectedSources:sources
									  parameterDeclared:@NO
							 parameterDeclarationDigest:definition.parameterDeclarationDigest
							 parameterValueFingerprint:nil
											 error:NULL];
	[document setSessionConnection:overrideBConnection forQueryIdentifier:0];
	MADExecutionSourceContextSnapshot *overrideB =
		[MADExecutionSourceContextSnapshot snapshotForDocument:document
												  documentURL:document.fileURL
														error:&error];
	MAD_PASS(overrideA != nil && overrideB != nil,
			 "session override source contexts captured without source contact: %s", MADVRUTF8(error));
	MAD_PASS(overrideA.observedSessionConnectionOverride && overrideB.observedSessionConnectionOverride,
			 "both snapshots observe an active session source override");
	MAD_PASS_EQUAL(overrideA.digest, overrideB.digest,
				   "stored configuration digest is identical for two different session endpoints");
	MADExecutionCompatibilityResult *overrideCompare =
		[MADExecutionCompatibility evaluateCapturedSourceContext:overrideA currentSourceContext:overrideB];
	MAD_PASS(!overrideCompare.compatible &&
			 overrideCompare.outcome == MADExecutionCompatibilityOutcomeEvidenceUnavailable &&
			 [overrideCompare.reasonToken isEqualToString:@"session_source_override_evidence_unavailable"],
			 "different session endpoints cannot claim source-context compatibility");
	MAD_PASS(overrideProvenance != nil && !overrideProvenance.completeForPublication,
			 "session override provenance cannot establish effective source binding");
	MADEDTExpectPromotionRefused(overrideProvenance, document, document.fileURL, publicationId, publicationDate,
								 @"session source override preview");
	MAD_PASS([overrideDocumentBytesBefore isEqualToData:[NSData dataWithContentsOfURL:document.fileURL]],
			 "refused session override preview promotion writes nothing to the document");
	// Offline control: without an override the same stored configuration and
	// transport compare compatible, with the override flag cleared.
	[document setSessionConnection:nil forQueryIdentifier:0];
	MADExecutionSourceContextSnapshot *clearedA =
		[MADExecutionSourceContextSnapshot snapshotForDocument:document
												  documentURL:document.fileURL
														error:NULL];
	MADExecutionSourceContextSnapshot *clearedB =
		[MADExecutionSourceContextSnapshot snapshotForDocument:document
												  documentURL:document.fileURL
														error:NULL];
	MADExecutionCompatibilityResult *clearedCompare =
		[MADExecutionCompatibility evaluateCapturedSourceContext:clearedA currentSourceContext:clearedB];
	MAD_PASS(clearedA != nil && clearedB != nil &&
			 !clearedA.observedSessionConnectionOverride && !clearedB.observedSessionConnectionOverride &&
			 clearedCompare.compatible && clearedCompare.outcome == MADExecutionCompatibilityOutcomeCompatible,
			 "stored source context without a session override remains compatible offline");
}

#define MAD_ED_FOR_EACH_TEST(X) \
	X(testExecutionDefinitionProjectionFixedVectorsAndExclusions) \
	X(testExecutionCompatibilityAndPreviewEligibility)

NS_ASSUME_NONNULL_END
