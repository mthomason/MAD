//
//  MADCorrectnessOracleTests.m
//  MADTests
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Independent correctness oracle for data rendering, pagination, aggregation,
//  caching and exports.  Compact inputs and hand-derived expectations live in
//  MADTests/CorrectnessOracle/fixtures.json and expectations.json; the expected
//  values are authored from the fixture rows with exact integer/decimal
//  arithmetic and never from MAD grouping, comparison, pagination or aggregate
//  code.  See MADTests/CorrectnessOracle/README.md for the reproduction command.
//

#import <TargetConditionals.h>
#import <XCTest/XCTest.h>
#import <sqlite3.h>
#import <dispatch/dispatch.h>

#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADOperationRefresh.h>
#import <MAD/MADOperationRefreshInitialize.h>
#import <MAD/MADOperationRefreshInitalizeMainDataTable.h>
#import <MAD/MADReportFormatter.h>
#import <MAD/MADReportExporterCSV.h>
#import <MAD/MADReportExporterHTML.h>
#import <MAD/MADReportExporterHTMLFlow.h>
#import <MAD/MADReportExporterJSON.h>
#import <MAD/MADReportExporterJSONReport.h>
#import <MAD/MADReportExporterPDF.h>
#import <MAD/MADReportExporting.h>
#import <MAD/MADReportPageBuilder.h>
#import <MAD/MADReportExportSource.h>
#import "MADReportPageRepresentation.h"
#import "MADReportSectionRepresentation.h"
#import "MADReportSectionRowsRepresentation.h"
#import "MADReportLineRepresentation.h"
#import <MAD/MADDatabaseConnection+Constructor.h>
#import <MAD/MADDocumentStore.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqDatabase+Extras.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>
#import <MAD/RptqQueryTable.h>
#import <MAD/RptqQueryTable+Extras.h>
#import <MAD/RptqQueryField.h>
#import <MAD/RptqQueryField+Extras.h>
#import <MAD/RptqQueryGroup.h>
#import <MAD/RptqQueryGroup+Extras.h>
#import <MAD/RptqDatabaseSchemaField.h>
#import <MAD/RptqDatabaseSchemaTable.h>
#import <MAD/RptqNumericFormat.h>
#import <MAD/RptqDocumentElement.h>
#import <MAD/RptqDocumentElement+Extras.h>
#import <MAD/RptqDocumentElementLabelDataField.h>
#import <MAD/RptqDocumentElementLabel.h>
#import <MAD/RptqDocumentElementAggregate.h>
#import <MAD/RptqDocumentElementGroupKey.h>
#import <MAD/MADQLDocumentAuthoring.h>
#import <MAD/MADQLDocumentRefresh.h>
#import <MAD/MADQLStatement.h>
#import <MAD/MADQLBinding.h>
#import <MAD/MADQLSource.h>
#import <MAD/RptqDocumentSection.h>
#import <MAD/RptqDocumentSection+Extras.h>
#import <MAD/RptqDocumentSectionRows.h>
#import <MAD/RptqDocumentSectionRows+Extras.h>
#import <MAD/RptqStoreContext.h>
#import <MAD/MADocumentSectionType.h>
#import <MAD/MADSortOrder.h>
#import <MAD/MADSectionRepresentation.h>
#import <MADSqlite3/MADDataTableFast.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADOperationQueue.h>
#import <MADFoundation/NSString+Comparison.h>
#import <MADAPI/MADDatabaseField.h>

#if __APPLE__
#import <PDFKit/PDFKit.h>
#endif

#pragma mark - Fixture and expectation loading

static id MADOracleLoadJSON(NSString *fileName) {
	NSString *testDirectory = [@(__FILE__) stringByDeletingLastPathComponent];
	NSString *path = [[testDirectory stringByAppendingPathComponent:@"CorrectnessOracle"]
					  stringByAppendingPathComponent:fileName];
	NSData *data = [NSData dataWithContentsOfFile:path];
	if (data == nil) return nil;
	return [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
}

static NSDictionary *MADOracleFixtures(void) {
	static NSDictionary *fixtures;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		id value = MADOracleLoadJSON(@"fixtures.json");
		fixtures = [value isKindOfClass:[NSDictionary class]] ? value : @{};
	});
	return fixtures;
}

static NSDictionary *MADOracleExpectations(void) {
	static NSDictionary *expectations;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		id value = MADOracleLoadJSON(@"expectations.json");
		expectations = [value isKindOfClass:[NSDictionary class]] ? value : @{};
	});
	return expectations;
}

#pragma mark - Document fixtures

static NSString *MADOracleNewDirectory(void) {
	NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:[[NSUUID UUID] UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath:path withIntermediateDirectories:YES attributes:NULL error:NULL];
	return path;
}

static BOOL MADOracleCreateSource(NSURL *url, NSArray<NSString *> *statements) {
	sqlite3 *database = NULL;
	int flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX;
	if (sqlite3_open_v2(url.path.fileSystemRepresentation, &database, flags, NULL) != SQLITE_OK) {
		if (database != NULL) sqlite3_close(database);
		return NO;
	}
	BOOL success = YES;
	for (NSString *statement in statements) {
		char *message = NULL;
		if (sqlite3_exec(database, statement.UTF8String, NULL, NULL, &message) != SQLITE_OK) {
			if (message != NULL) sqlite3_free(message);
			success = NO;
			break;
		}
		if (message != NULL) sqlite3_free(message);
	}
	sqlite3_close(database);
	return success;
}

static BOOL MADOracleAddQuery(MADHeadlessDocument *document,
							  NSString *tableName,
							  NSArray<NSString *> *activeFields) {
	RptqStoreContext *context = document.storeContext;
	RptqDocument *rptqDocument = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqDatabase *database = rptqDocument.hasDatabaseSchemas.anyObject;
	RptqDatabaseSchemaTable *schemaTable = nil;
	for (RptqDatabaseSchemaTable *candidate in database.hasTables) {
		if ([candidate.name isEqualToString:tableName]) { schemaTable = candidate; break; }
	}
	if (schemaTable == nil) return NO;
	RptqQueryTable *queryTable = [RptqQueryTable newQueryTableForSchemaTable:schemaTable
																	database:database
													 forManagedObjectContext:context];
	NSMutableSet *queryFields = [NSMutableSet set];
	for (RptqDatabaseSchemaField *schemaField in schemaTable.hasFields) {
		if (![activeFields containsObject:schemaField.name]) continue;
		RptqQueryField *queryField = [RptqQueryField newQueryField:context];
		queryField.inQueryTable = queryTable;
		queryField.databaseSchemaField = schemaField;
		[queryFields addObject:queryField];
		RptqDocumentElementLabelDataField *label =
			(RptqDocumentElementLabelDataField *)[context insertObjectForEntity:
				NSStringFromClass([RptqDocumentElementLabelDataField class]) identifier:0];
		label.referencesQueryField = queryField;
	}
	queryTable.hasQueryFields = queryFields;
	NSError *error = nil;
	return [context save:&error];
}

static BOOL MADOracleRefresh(MADHeadlessDocument *document, NSError **outError) {
	MADOperationRefreshInitializeMainDataTable *initializeTable =
		[[MADOperationRefreshInitializeMainDataTable alloc] initWithDocument:document];
	MADOperationRefreshInitialize *initialize = [[MADOperationRefreshInitialize alloc] initWithDocument:document];
	[initialize addDependency:initializeTable];
	MADOperationRefresh *refresh = [[MADOperationRefresh alloc] initWithDocument:document];
	[refresh addDependency:initializeTable];
	[refresh addDependency:initialize];
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;
	[queue addOperation:initializeTable];
	[queue addOperation:initialize];
	[queue addOperation:refresh];
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:60];
	while (queue.operationCount > 0 && deadline.timeIntervalSinceNow > 0) {
		[[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
	}
	if (outError != NULL && refresh.errors.count > 0) *outError = refresh.errors.firstObject;
	NSMutableArray *allErrors = [NSMutableArray array];
	for (NSOperation *operation in @[initializeTable, initialize, refresh]) {
		if ([operation respondsToSelector:@selector(errors)]) {
			NSArray *errors = [(id)operation errors];
			if (errors.count > 0) [allErrors addObjectsFromArray:errors];
		}
	}
	if (allErrors.count > 0) {
		if (outError != NULL && refresh.errors.count == 0) *outError = allErrors.firstObject;
	}
	return queue.operationCount == 0 && allErrors.count == 0;
}

static RptqQueryField *MADOracleFieldNamed(RptqQuery *query, NSString *schemaName) {
	for (RptqQueryTable *table in query.hasQueryTables) {
		for (RptqQueryField *field in table.hasQueryFields) {
			if ([field.databaseSchemaField.name isEqualToString:schemaName]) return field;
		}
	}
	return nil;
}

static MADHeadlessDocument *MADOracleOpenDocument(NSString *directory,
												   NSString *documentName,
												   NSString *tableName,
												   NSArray<NSString *> *activeFields,
												   NSArray<NSString *> *sourceStatements,
												   NSURL **outDocumentURL,
												   NSError **outError) {
	NSString *sourceName = [documentName stringByDeletingPathExtension];
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:
		[NSString stringWithFormat:@"%@-source.sqlite", sourceName]]];
	if (!MADOracleCreateSource(sourceURL, sourceStatements)) {
		if (outError) *outError = [NSError errorWithDomain:@"MADOracle" code:1
												  userInfo:@{ NSLocalizedDescriptionKey: @"source statements failed" }];
		return nil;
	}
	NSURL *documentURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:documentName]];
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:sourceURL];
	NSError *error = nil;
	MADHeadlessDocument *document = (MADHeadlessDocument *)[MADHeadlessDocument createDocumentAtURL:documentURL
																						 withDatabaseConnection:connection
																									  credentials:nil
																											error:&error];
	if (document == nil) {
		if (outError) *outError = error;
		return nil;
	}
	if (!MADOracleAddQuery(document, tableName, activeFields)) {
		if (outError) *outError = [NSError errorWithDomain:@"MADOracle" code:2
												  userInfo:@{ NSLocalizedDescriptionKey: @"query setup failed" }];
		return nil;
	}
	if (!MADOracleRefresh(document, &error)) {
		if (outError) *outError = error;
		return nil;
	}
	if (outDocumentURL) *outDocumentURL = documentURL;
	return document;
}

static RptqQueryGroup *MADOracleAddSortGroup(RptqStoreContext *context, RptqQuery *query,
											 RptqQueryField *field, BOOL ascending) {
	RptqQueryGroup *group = [RptqQueryGroup newQueryGroupQueryWithSortOrder:
		ascending ? MADSortOrderAccending : MADSortOrderDecending
													 andManagedObjectContext:context];
	group.hasField = field;
	group.inQuery = query;
	[query addHasQueryGroupsObject:group];
	return group;
}

static void MADOraclePlaceElement(RptqStoreContext *context, RptqDocumentSection *section,
								  RptqDocumentElement *element, CGFloat x, CGFloat y,
								  CGFloat width, CGFloat height) {
	[element setSizeWidth:(float)width height:(float)height];
	[section addDocumentObject:element withDropPoint:CGPointMake(x, y) managedObjectContext:context];
	element.inSectionRow = section.hasRows.firstObject;
}

static RptqDocumentElementLabelDataField *MADOracleAddDetailField(RptqStoreContext *context,
																  RptqDocumentSection *detail,
																  RptqQueryField *field,
																  CGFloat x, CGFloat width, CGFloat height) {
	RptqDocumentElementLabelDataField *element =
		(RptqDocumentElementLabelDataField *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementLabelDataField class]) identifier:0];
	element.type = MADPrintPageElementTypeLabelDynamic;
	element.referencesQueryField = field;
	MADOraclePlaceElement(context, detail, element, x, 2, width, height);
	return element;
}

static RptqDocumentElementAggregate *MADOracleAddAggregate(RptqStoreContext *context,
														   RptqDocumentSection *section,
														   RptqQueryField *field,
														   MTAggregateFunctionType function,
														   MTAggregateGroupByType groupType,
														   int32_t groupNumber,
														   CGFloat x, CGFloat y, CGFloat width) {
	RptqDocumentElementAggregate *aggregate =
		(RptqDocumentElementAggregate *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementAggregate class]) identifier:0];
	aggregate.type = MADPrintPageElementTypeAggregate;
	aggregate.aggregateField = field;
	aggregate.functionType = function;
	aggregate.groupType = groupType;
	aggregate.groupNumber = groupNumber;
	MADOraclePlaceElement(context, section, aggregate, x, y, width, 18);
	return aggregate;
}

static BOOL MADOracleFinalizeDocument(MADHeadlessDocument *document, NSError **outError) {
	NSError *error = nil;
	if (![document.storeContext save:&error]) {
		if (outError) *outError = error;
		return NO;
	}
	[document invalidateQueryAndModelCaches];
	if (!MADOracleRefresh(document, &error)) {
		if (outError) *outError = error;
		return NO;
	}
	[document prepareForQuery];
	[document format];
	if (document.reportFormatter.renderError != nil) {
		if (outError) *outError = document.reportFormatter.renderError;
		return NO;
	}
	return YES;
}

static NSString *MADOracleLogicalKey(MADHeadlessDocument *document, NSString *fieldName) {
	MADDataResult *result = document.currentResult;
	for (NSString *key in result.columnKeys) {
		if ([key rangeOfString:fieldName].location != NSNotFound) return key;
	}
	return nil;
}

#pragma mark - Exports and independent comparison

static NSData *MADOracleExportData(Class <MADReportExporting> exporterClass,
								   MADHeadlessDocument *document,
								   NSString *directory,
								   NSString *fileName,
								   MADReportExportOptions options,
								   NSError **outError) {
	NSURL *url = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:fileName]];
	NSError *error = nil;
	id<MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
	if (![exporter exportDocument:document toURL:url options:options error:&error]) {
		if (outError) *outError = error;
		return nil;
	}
	NSData *data = [NSData dataWithContentsOfURL:url];
	if (data == nil && outError) {
		*outError = [NSError errorWithDomain:@"MADOracle" code:10
									 userInfo:@{ NSLocalizedDescriptionKey: @"export file missing" }];
	}
	return data;
}

static NSString *MADOracleColumnKeyForField(NSArray *columns, NSString *fieldName) {
	for (NSDictionary *column in columns) {
		NSString *name = column[@"name"];
		if ([name isKindOfClass:[NSString class]] && [name isEqualToString:fieldName]) return column[@"key"];
	}
	for (NSDictionary *column in columns) {
		NSString *key = column[@"key"];
		if ([key isKindOfClass:[NSString class]] && [key rangeOfString:fieldName].location != NSNotFound) return key;
	}
	return nil;
}

static id MADOracleNormalizedJSONValue(id value) {
	if (value == nil || value == [NSNull null]) return [NSNull null];
	if ([value isKindOfClass:[NSString class]]) return value;
	if ([value isKindOfClass:[NSNumber class]]) return [(NSNumber *)value stringValue];
	return [value description];
}

static NSArray<NSDictionary *> *MADOracleExactJSONRows(NSDictionary *root,
													   NSArray<NSString *> *fields,
													   NSError **outError) {
	NSArray *columns = [root isKindOfClass:[NSDictionary class]] ? root[@"columns"] : nil;
	NSArray *rows = [root isKindOfClass:[NSDictionary class]] ? root[@"rows"] : nil;
	if (![columns isKindOfClass:[NSArray class]] || ![rows isKindOfClass:[NSArray class]]) {
		if (outError) *outError = [NSError errorWithDomain:@"MADOracle" code:11
												  userInfo:@{ NSLocalizedDescriptionKey: @"missing JSON rows/columns" }];
		return nil;
	}
	NSMutableDictionary<NSString *, NSString *> *keys = [NSMutableDictionary dictionary];
	for (NSString *field in fields) {
		NSString *key = MADOracleColumnKeyForField(columns, field);
		if (key == nil) {
			if (outError) *outError = [NSError errorWithDomain:@"MADOracle" code:12
													  userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"missing column %@", field] }];
			return nil;
		}
		keys[field] = key;
	}
	NSMutableArray<NSDictionary *> *result = [NSMutableArray arrayWithCapacity:rows.count];
	for (NSDictionary *row in rows) {
		if (![row isKindOfClass:[NSDictionary class]]) continue;
		NSMutableDictionary *normalized = [NSMutableDictionary dictionary];
		for (NSString *field in fields) {
			normalized[field] = MADOracleNormalizedJSONValue(row[keys[field]]);
		}
		[result addObject:normalized];
	}
	return result;
}

static NSArray<NSDictionary *> *MADOracleExpectedRows(NSArray<NSDictionary *> *expected) {
	NSMutableArray *result = [NSMutableArray arrayWithCapacity:expected.count];
	for (NSDictionary *row in expected) {
		NSMutableDictionary *copy = [NSMutableDictionary dictionary];
		for (NSString *key in row) copy[key] = row[key];
		[result addObject:copy];
	}
	return result;
}

static NSString *MADOracleFirstDivergence(id actual, id expected, NSString *path) {
	if (actual == nil) actual = [NSNull null];
	if (expected == nil) expected = [NSNull null];
	if ([actual isKindOfClass:[NSDictionary class]] && [expected isKindOfClass:[NSDictionary class]]) {
		NSMutableSet *keys = [NSMutableSet setWithArray:[actual allKeys]];
		[keys addObjectsFromArray:[expected allKeys]];
		for (NSString *key in [[keys allObjects] sortedArrayUsingSelector:@selector(compare:)]) {
			id a = actual[key];
			id e = expected[key];
			if (a == nil) a = [NSNull null];
			if (e == nil) e = [NSNull null];
			if (![a isEqual:e]) {
				return [NSString stringWithFormat:@"%@.%@: observed %@ expected %@", path, key, a, e];
			}
		}
		return nil;
	}
	if ([actual isKindOfClass:[NSArray class]] && [expected isKindOfClass:[NSArray class]]) {
		if ([actual count] != [expected count]) {
			return [NSString stringWithFormat:@"%@: observed count %lu expected %lu", path,
					(unsigned long)[actual count], (unsigned long)[expected count]];
		}
		for (NSUInteger i = 0; i < [actual count]; i++) {
			NSString *nested = MADOracleFirstDivergence(actual[i], expected[i],
														[NSString stringWithFormat:@"%@[%lu]", path, (unsigned long)i]);
			if (nested != nil) return nested;
		}
		return nil;
	}
	if (![actual isEqual:expected]) {
		return [NSString stringWithFormat:@"%@: observed %@ expected %@", path, actual, expected];
	}
	return nil;
}

static NSString *MADOracleCanonicalValue(id value) {
	if (value == nil || value == [NSNull null]) return nil;
	if ([value isKindOfClass:[NSDecimalNumber class]]) {
		NSString *text = [(NSDecimalNumber *)value stringValue];
		return MADDecimalCanonicalString(text) ?: text;
	}
	if ([value isKindOfClass:[NSNumber class]]) {
		return [(NSNumber *)value stringValue];
	}
	if ([value isKindOfClass:[NSString class]]) return value;
	return nil;
}

static NSArray<NSArray<NSString *> *> *MADOracleCSVRows(NSData *data) {
	NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
	if (text == nil) return nil;
	NSMutableArray<NSArray<NSString *> *> *rows = [NSMutableArray array];
	NSMutableArray<NSString *> *row = [NSMutableArray array];
	NSMutableString *field = [NSMutableString string];
	BOOL quoted = NO;
	BOOL fieldStarted = NO;
	NSUInteger length = text.length;
	for (NSUInteger i = 0; i < length; i++) {
		unichar c = [text characterAtIndex:i];
		if (quoted) {
			if (c == '"') {
				if (i + 1 < length && [text characterAtIndex:i + 1] == '"') {
					[field appendString:@"\""];
					i++;
				} else {
					quoted = NO;
				}
			} else {
				[field appendFormat:@"%C", c];
			}
			continue;
		}
		if (c == '"' && !fieldStarted) {
			quoted = YES;
			fieldStarted = YES;
		} else if (c == ',') {
			[row addObject:[field copy]];
			[field setString:@""];
			fieldStarted = NO;
		} else if (c == '\r' || c == '\n') {
			if (c == '\r' && i + 1 < length && [text characterAtIndex:i + 1] == '\n') i++;
			if (field.length > 0 || row.count > 0 || fieldStarted) {
				[row addObject:[field copy]];
				[rows addObject:[row copy]];
			}
			[row removeAllObjects];
			[field setString:@""];
			fieldStarted = NO;
		} else {
			[field appendFormat:@"%C", c];
			fieldStarted = YES;
		}
	}
	if (field.length > 0 || row.count > 0 || fieldStarted) {
		[row addObject:[field copy]];
		[rows addObject:[row copy]];
	}
	return rows;
}

static id MADOracleNullableCanonicalValue(id value) {
	id canonical = MADOracleCanonicalValue(value);
	return canonical != nil ? canonical : [NSNull null];
}

static NSArray<NSDictionary *> *MADOracleCSVFieldRows(NSData *csvData,
													  NSDictionary *exactJSONRoot,
													  NSArray<NSString *> *fields,
													  NSError **outError) {
	NSArray<NSArray<NSString *> *> *rows = MADOracleCSVRows(csvData);
	NSArray *columns = [exactJSONRoot isKindOfClass:[NSDictionary class]] ? exactJSONRoot[@"columns"] : nil;
	if (rows.count == 0 || ![columns isKindOfClass:[NSArray class]]) {
		if (outError) *outError = [NSError errorWithDomain:@"MADOracle" code:20
												  userInfo:@{ NSLocalizedDescriptionKey: @"CSV or columns missing" }];
		return nil;
	}
	NSMutableDictionary<NSString *, NSString *> *fieldByColumnKey = [NSMutableDictionary dictionary];
	for (NSString *field in fields) {
		NSString *key = MADOracleColumnKeyForField(columns, field);
		if (key != nil) fieldByColumnKey[key] = field;
	}
	NSArray<NSString *> *header = rows[0];
	NSMutableArray<NSString *> *headerToField = [NSMutableArray arrayWithCapacity:header.count];
	for (NSString *cell in header) {
		NSString *field = fieldByColumnKey[cell];
		if (field == nil) {
			for (NSString *candidate in fields) {
				if ([cell rangeOfString:candidate].location != NSNotFound) { field = candidate; break; }
			}
		}
		if (field == nil) {
			if (outError) *outError = [NSError errorWithDomain:@"MADOracle" code:21
													  userInfo:@{ NSLocalizedDescriptionKey: [NSString stringWithFormat:@"unmapped CSV header %@", cell] }];
			return nil;
		}
		[headerToField addObject:field];
	}
	NSMutableArray<NSDictionary *> *result = [NSMutableArray array];
	for (NSUInteger r = 1; r < rows.count; r++) {
		NSArray<NSString *> *cells = rows[r];
		if (cells.count != headerToField.count) {
			if (outError) *outError = [NSError errorWithDomain:@"MADOracle" code:22
													  userInfo:@{ NSLocalizedDescriptionKey: @"CSV row cell count mismatch" }];
			return nil;
		}
		NSMutableDictionary *row = [NSMutableDictionary dictionary];
		for (NSUInteger c = 0; c < cells.count; c++) row[headerToField[c]] = cells[c];
		[result addObject:row];
	}
	return result;
}

static NSArray<NSDictionary *> *MADOracleExpectedCSVRows(NSArray<NSDictionary *> *expectedRows) {
	NSMutableArray *rows = [NSMutableArray arrayWithCapacity:expectedRows.count];
	for (NSDictionary *row in expectedRows) {
		NSMutableDictionary *copy = [NSMutableDictionary dictionary];
		for (NSString *key in row) {
			id value = row[key];
			copy[key] = (value == nil || value == [NSNull null]) ? @"" : value;
		}
		[rows addObject:copy];
	}
	return rows;
}

static NSString *MADOracleStripHTML(NSString *html) {
	if (html == nil) return nil;
	NSMutableString *text = [NSMutableString stringWithCapacity:html.length];
	NSUInteger i = 0;
	while (i < html.length) {
		unichar c = [html characterAtIndex:i];
		if (c == '<') {
			i++;
			while (i < html.length && [html characterAtIndex:i] != '>') i++;
			if (i < html.length) i++;
			[text appendString:@" "];
		} else {
			[text appendFormat:@"%C", c];
			i++;
		}
	}
	return text;
}

static NSString *MADOraclePDFText(NSData *data) {
#if __APPLE__
	PDFDocument *pdf = data != nil ? [[PDFDocument alloc] initWithData:data] : nil;
	if (pdf == nil) return nil;
	NSMutableString *text = [NSMutableString string];
	for (NSUInteger i = 0; i < pdf.pageCount; i++) {
		NSString *page = [[pdf pageAtIndex:i] string];
		if (page.length > 0) {
			[text appendString:page];
			[text appendString:@"\n"];
		}
	}
	return text;
#else
	return nil;
#endif
}

static RptqDocumentElementLabel *MADOracleAddStaticLabel(RptqStoreContext *context,
														 RptqDocumentSection *section,
														 NSString *text,
														 CGFloat x, CGFloat y,
														 CGFloat width, CGFloat height) {
	RptqDocumentElementLabel *label =
		(RptqDocumentElementLabel *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementLabel class]) identifier:0];
	label.type = MADPrintPageElementTypeLabelStatic;
	label.text = text;
	MADOraclePlaceElement(context, section, label, x, y, width, height);
	return label;
}

static RptqDocumentSection *MADOracleAddBand(RptqStoreContext *context,
											 RptqQueryGroup *group,
											 MADDocumentSectionType type) {
	RptqDocumentSection *section = [RptqDocumentSection newDocumentSectionOfType:type
													  forManagedObjectContext:context];
	section.inGroup = group;
	RptqDocumentSectionRows *row = [RptqDocumentSectionRows newDocumentSectionRowsForManagedObjectContext:context];
	row.inSection = section;
	[section addHasRowsFixed:row];
	[group addHasSectionObject:section];
	[section setInterfaceHeight:30.0];
	return section;
}

static RptqDocumentElementGroupKey *MADOracleAddGroupKey(RptqStoreContext *context,
														 RptqDocumentSection *section,
														 int32_t groupNumber,
														 CGFloat x, CGFloat y,
														 CGFloat width) {
	RptqDocumentElementGroupKey *key =
		(RptqDocumentElementGroupKey *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementGroupKey class]) identifier:0];
	key.type = MADPrintPageElementTypeGroupKey;
	key.groupNumber = groupNumber;
	MADOraclePlaceElement(context, section, key, x, y, width, 18);
	return key;
}

static NSDictionary *MADOracleReportRoot(NSData *data, NSError **outError) {
	if (data == nil) return nil;
	id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
	if (![root isKindOfClass:[NSDictionary class]]) {
		if (outError) *outError = [NSError errorWithDomain:@"MADOracle" code:30
												  userInfo:@{ NSLocalizedDescriptionKey: @"invalid report JSON" }];
		return nil;
	}
	return root;
}

static NSArray<NSDictionary *> *MADOracleBodyRows(NSDictionary *reportRoot) {
	NSMutableArray<NSDictionary *> *rows = [NSMutableArray array];
	NSArray *pages = reportRoot[@"report"][@"pages"];
	NSUInteger pageCounter = 0;
	for (NSDictionary *page in pages) {
		id pageIndex = page[@"index"] ?: @(pageCounter);
		for (NSDictionary *section in page[@"sections"]) {
			if (![section[@"type"] isEqualToString:@"Body"]) continue;
			for (NSDictionary *row in section[@"rows"]) {
				NSArray *lines = row[@"lines"];
				NSArray *sorted = [lines sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
					NSArray *fa = a[@"frame"], *fb = b[@"frame"];
					double ax = [fa isKindOfClass:[NSArray class]] && fa.count > 0 ? [fa[0] doubleValue] : 0.0;
					double bx = [fb isKindOfClass:[NSArray class]] && fb.count > 0 ? [fb[0] doubleValue] : 0.0;
					if (ax != bx) return ax < bx ? NSOrderedAscending : NSOrderedDescending;
					double ay = [fa isKindOfClass:[NSArray class]] && fa.count > 1 ? [fa[1] doubleValue] : 0.0;
					double by = [fb isKindOfClass:[NSArray class]] && fb.count > 1 ? [fb[1] doubleValue] : 0.0;
					if (ay != by) return ay < by ? NSOrderedAscending : NSOrderedDescending;
					return NSOrderedSame;
				}];
				NSMutableArray<NSString *> *cells = [NSMutableArray array];
				for (NSDictionary *line in sorted) {
					NSString *kind = line[@"kind"];
					if (![kind isKindOfClass:[NSString class]]) continue;
					if (![kind isEqualToString:@"LabelDynamic"] && ![kind isEqualToString:@"LabelStatic"]) continue;
					id text = line[@"text"];
					[cells addObject:[text isKindOfClass:[NSString class]] ? text : @""];
				}
				[rows addObject:@{ @"page": pageIndex, @"cells": cells }];
			}
		}
		pageCounter++;
	}
	return rows;
}

static NSArray<NSDictionary *> *MADOracleAllLines(NSDictionary *reportRoot) {
	NSMutableArray<NSDictionary *> *lines = [NSMutableArray array];
	NSArray *pages = reportRoot[@"report"][@"pages"];
	NSUInteger pageCounter = 0;
	for (NSDictionary *page in pages) {
		id pageIndex = page[@"index"] ?: @(pageCounter);
		for (NSDictionary *section in page[@"sections"]) {
			NSDictionary *meta = @{
				@"page": pageIndex,
				@"sectionType": section[@"type"] ?: @"",
				@"groupLevel": section[@"groupLevel"] ?: [NSNull null],
			};
			for (NSDictionary *row in section[@"rows"]) {
				for (NSDictionary *line in row[@"lines"]) {
					NSMutableDictionary *entry = [meta mutableCopy];
					entry[@"kind"] = line[@"kind"] ?: @"";
					id text = line[@"text"];
					entry[@"text"] = [text isKindOfClass:[NSString class]] ? text : @"";
					NSArray *frame = line[@"frame"];
					entry[@"x"] = [frame isKindOfClass:[NSArray class]] && frame.count > 0 ? @([frame[0] doubleValue]) : @0;
					[lines addObject:entry];
				}
			}
		}
		pageCounter++;
	}
	return lines;
}

static NSArray<NSArray<NSString *> *> *MADOracleBodyPageIDs(NSDictionary *reportRoot) {
	NSMutableArray<NSMutableArray<NSString *> *> *pages = [NSMutableArray array];
	NSUInteger pageCount = [reportRoot[@"report"][@"pages"] count];
	for (NSUInteger i = 0; i < pageCount; i++) [pages addObject:[NSMutableArray array]];
	for (NSDictionary *row in MADOracleBodyRows(reportRoot)) {
		NSUInteger page = [row[@"page"] unsignedIntegerValue];
		NSArray<NSString *> *cells = row[@"cells"];
		if (page < pages.count && cells.count > 0) [pages[page] addObject:cells[0]];
	}
	return [pages copy];
}

static NSArray<NSString *> *MADOracleTextsForLines(NSArray<NSDictionary *> *lines,
												   NSString *sectionType,
												   NSString *kind) {
	NSMutableArray<NSString *> *texts = [NSMutableArray array];
	for (NSDictionary *line in lines) {
		if (sectionType != nil && ![line[@"sectionType"] isEqualToString:sectionType]) continue;
		if (kind != nil && ![line[@"kind"] isEqualToString:kind]) continue;
		[texts addObject:line[@"text"]];
	}
	return texts;
}

static NSArray<MADReportLineRepresentation *> *MADOraclePageLines(MADReportPageBuilder *builder,
																  NSUInteger pageIndex,
																  CGRect pageRect,
																  NSError **outError) {
	NSError *error = nil;
	MADReportPageRepresentation *page = [builder buildPageAtIndex:pageIndex
													   inPageRect:pageRect
															 draw:NULL
															error:&error];
	if (outError) *outError = error;
	NSMutableArray<MADReportLineRepresentation *> *lines = [NSMutableArray array];
	if (page == nil) return lines;
	for (MADReportSectionRepresentation *section in [page allSections]) {
		for (MADReportSectionRowsRepresentation *row in [section allRows]) {
			for (MADReportLineRepresentation *line in [row allLines]) [lines addObject:line];
		}
	}
	return lines;
}

#pragma mark - Fixture-specific independent helpers

static NSArray<NSDictionary *> *MADOracleRowsForDocument(NSString *kind,
														 NSDictionary *fixture,
														 NSDictionary *expectation,
														 NSString **outError) {
	NSString *directory = MADOracleNewDirectory();
	NSURL *documentURL = nil;
	NSError *error = nil;
	NSArray<NSString *> *fields = @[ @"id", @"grp", @"seq", @"amount", @"note" ];
	NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject:fixture[@"schema"]];
	[statements addObjectsFromArray:fixture[kind]];
	MADHeadlessDocument *document = MADOracleOpenDocument(directory, [NSString stringWithFormat:@"%@.mad", kind],
														 @"sales", fields, statements, &documentURL, &error);
	if (document == nil) {
		if (outError) *outError = error.localizedDescription ?: @"document open failed";
		return nil;
	}
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *seqField = MADOracleFieldNamed(query, @"seq");
	MADOracleAddSortGroup(context, query, seqField, YES);
	MADOracleAddDetailField(context, model.hasDetailSection, MADOracleFieldNamed(query, @"id"), 8, 60, 300);
	MADOracleAddDetailField(context, model.hasDetailSection, MADOracleFieldNamed(query, @"amount"), 80, 120, 300);
	if (!MADOracleFinalizeDocument(document, &error)) {
		if (outError) *outError = error.localizedDescription ?: @"document finalize failed";
		return nil;
	}
	NSData *jsonData = MADOracleExportData([MADReportExporterJSON class], document, directory,
										   [kind stringByAppendingString:@".json"], MADReportExportOptionsExactValues, &error);
	if (jsonData == nil) {
		if (outError) *outError = error.localizedDescription ?: @"exact JSON export failed";
		return nil;
	}
	NSDictionary *root = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:NULL];
	return MADOracleExactJSONRows(root, fields, NULL);
}

static NSString *MADOracleReportDivergence(NSDictionary *root,
										   NSArray<NSArray<NSString *> *> *expectedPages,
										   NSArray<NSString *> *expectedPageSums,
										   NSString *expectedTotal,
										   NSDictionary<NSString *, NSString *> *amountsByID) {
	NSArray<NSDictionary *> *bodyRows = MADOracleBodyRows(root);
	NSArray<NSArray<NSString *> *> *actualPages = MADOracleBodyPageIDs(root);
	NSString *divergence = MADOracleFirstDivergence(actualPages, expectedPages, @"pages");
	if (divergence != nil) return divergence;
	if (amountsByID != nil) {
		NSMutableArray<NSString *> *expectedIDs = [NSMutableArray array];
		for (NSArray<NSString *> *page in expectedPages) [expectedIDs addObjectsFromArray:page];
		if (bodyRows.count != expectedIDs.count) {
			return [NSString stringWithFormat:@"body row count %lu expected %lu",
					(unsigned long)bodyRows.count, (unsigned long)expectedIDs.count];
		}
		for (NSUInteger i = 0; i < bodyRows.count; i++) {
			NSArray<NSString *> *cells = bodyRows[i][@"cells"];
			NSString *identifier = expectedIDs[i];
			NSString *amount = amountsByID[identifier];
			if (cells.count != 2 || ![cells[0] isEqualToString:identifier] ||
				(amount != nil && ![cells[1] isEqualToString:amount])) {
				return [NSString stringWithFormat:@"body row %lu observed %@ expected [%@, %@]",
						(unsigned long)i, cells, identifier, amount ?: @"?"];
			}
		}
	}
	NSArray<NSDictionary *> *lines = MADOracleAllLines(root);
	NSMutableArray<NSString *> *pageSums = [NSMutableArray array];
	for (NSDictionary *line in lines) {
		if ([line[@"sectionType"] isEqualToString:@"PageFooter"] &&
			[line[@"kind"] isEqualToString:@"Aggregate"]) {
			[pageSums addObject:line[@"text"]];
		}
	}
	divergence = MADOracleFirstDivergence(pageSums, expectedPageSums, @"pageSums");
	if (divergence != nil) return divergence;
	NSMutableArray<NSString *> *totals = [NSMutableArray array];
	for (NSDictionary *line in lines) {
		if ([line[@"sectionType"] isEqualToString:@"ReportFooter"] &&
			[line[@"kind"] isEqualToString:@"Aggregate"]) {
			[totals addObject:line[@"text"]];
		}
	}
	divergence = MADOracleFirstDivergence(totals, @[ expectedTotal ], @"reportSum");
	if (divergence != nil) return divergence;
	return nil;
}

static NSDictionary *MADOracleExportReportRoot(MADHeadlessDocument *document, NSString *directory,
											   NSString *fileName, NSError **outError) {
	NSData *data = MADOracleExportData([MADReportExporterJSONReport class], document, directory,
									   fileName, MADReportExportOptionsDeterministic, outError);
	if (data == nil) return nil;
	id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
	return [root isKindOfClass:[NSDictionary class]] ? root : nil;
}

static NSData *MADOracleExportExactJSON(MADHeadlessDocument *document, NSString *directory,
										NSString *fileName, NSError **outError) {
	return MADOracleExportData([MADReportExporterJSON class], document, directory, fileName,
							   MADReportExportOptionsExactValues, outError);
}

static void MADOracleRemoveKeysFromLevel(NSMutableDictionary<NSNumber *, NSString *> *keys,
										NSUInteger level) {
	for (NSNumber *existing in [keys.allKeys copy]) {
		if (existing.unsignedIntegerValue >= level) [keys removeObjectForKey:existing];
	}
}

@interface MADOracleCatalog : NSObject <MADQLSourceCatalog>
@property (strong, nonatomic) MADQLTableInfo *tableInfo;
- (instancetype)initWithTable:(MADQLTableInfo *)tableInfo;
@end

@implementation MADOracleCatalog
- (instancetype)initWithTable:(MADQLTableInfo *)tableInfo {
	if ((self = [super init])) _tableInfo = tableInfo;
	return self;
}
- (nullable NSArray<MADQLTableInfo *> *)tablesForSourceNamed:(NSString *)name error:(NSError **)error {
	(void)name; (void)error;
	return @[ self.tableInfo ];
}
@end

@interface MADOracleQLProvider : NSObject <MADQLSourceConnectionProvider>
@end

@implementation MADOracleQLProvider
- (nullable MADDatabaseConnection *)connectionForSource:(MADQLSourceDescriptor *)source
												  error:(NSError **)error {
	if (source.filePath.length == 0) return nil;
	return [MADDatabaseConnection newDatabaseConnectionForUrl:[NSURL fileURLWithPath:source.filePath]];
}
- (nullable MADCredential *)credentialForSource:(MADQLSourceDescriptor *)source
										  error:(NSError **)error {
	(void)source; (void)error;
	return nil;
}
@end

static NSArray<NSDictionary *> *MADOracleReportSections(NSDictionary *reportRoot) {
	NSMutableArray<NSDictionary *> *sections = [NSMutableArray array];
	NSArray *pages = reportRoot[@"report"][@"pages"];
	NSUInteger pageCounter = 0;
	for (NSDictionary *page in pages) {
		id pageIndex = page[@"index"] ?: @(pageCounter);
		for (NSDictionary *section in page[@"sections"]) {
			NSMutableArray<NSDictionary *> *lines = [NSMutableArray array];
			for (NSDictionary *row in section[@"rows"]) {
				for (NSDictionary *line in row[@"lines"]) {
					NSArray *frame = line[@"frame"];
					id text = line[@"text"];
					[lines addObject:@{
						@"kind": line[@"kind"] ?: @"",
						@"text": [text isKindOfClass:[NSString class]] ? text : @"",
						@"x": [frame isKindOfClass:[NSArray class]] && frame.count > 0 ? @([frame[0] doubleValue]) : @0,
					}];
				}
			}
			[lines sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
				double ax = [a[@"x"] doubleValue], bx = [b[@"x"] doubleValue];
				return ax < bx ? NSOrderedAscending : (ax > bx ? NSOrderedDescending : NSOrderedSame);
			}];
			[sections addObject:@{
				@"page": pageIndex,
				@"type": section[@"type"] ?: @"",
				@"groupLevel": section[@"groupLevel"] ?: [NSNull null],
				@"lines": lines,
			}];
		}
		pageCounter++;
	}
	return sections;
}

static NSString *MADOracleFormatScaled4(id value) {
	if (value == nil || value == [NSNull null]) return @"";
	long long scaled = [value longLongValue];
	BOOL negative = scaled < 0;
	unsigned long long magnitude = negative ? (unsigned long long)(-(scaled + 1)) + 1ULL
											: (unsigned long long)scaled;
	unsigned long long whole = magnitude / 10000ULL;
	unsigned long long fraction = magnitude % 10000ULL;
	return [NSString stringWithFormat:@"%@%llu.%04llu", negative ? @"-" : @"",
			whole, fraction];
}

#pragma mark - Tests

@interface MADCorrectnessOracleTests : XCTestCase
@end

@implementation MADCorrectnessOracleTests

- (void)testTwinReportsAndTinyDecimalPairMatchIndependentOracle {
	NSDictionary *fixtures = MADOracleFixtures();
	NSDictionary *expectations = MADOracleExpectations();
	NSDictionary *twins = fixtures[@"twins"];
	NSDictionary *twinExpect = expectations[@"twins"];
	XCTAssertNotNil(twins);
	XCTAssertNotNil(twinExpect);
	XCTAssertNotNil(fixtures[@"tiny_decimal_pair"]);

	NSArray<NSString *> *fields = @[ @"id", @"grp", @"seq", @"amount", @"note" ];
	for (NSString *kind in @[ @"A", @"B" ]) {
		NSString *directory = MADOracleNewDirectory();
		NSURL *documentURL = nil;
		NSError *error = nil;
		NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject:twins[@"schema"]];
		[statements addObjectsFromArray:twins[kind]];
		MADHeadlessDocument *document = MADOracleOpenDocument(directory, @"Twin.mad", @"sales", fields,
															 statements, &documentURL, &error);
		XCTAssertNotNil(document, @"%@", error);
		if (document == nil) return;
		RptqStoreContext *context = document.storeContext;
		RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
		RptqQuery *query = model.mainQuery;
		RptqQueryField *seqField = MADOracleFieldNamed(query, @"seq");
		RptqQueryField *amountField = MADOracleFieldNamed(query, @"amount");
		RptqQueryField *noteField = MADOracleFieldNamed(query, @"note");
		MADOracleAddSortGroup(context, query, seqField, YES);
		MADOracleAddDetailField(context, model.hasDetailSection, MADOracleFieldNamed(query, @"id"), 8, 50, 300);
		MADOracleAddDetailField(context, model.hasDetailSection, MADOracleFieldNamed(query, @"amount"), 70, 110, 300);
		// Report footer sum gives direct rendered output alongside page membership.
		MADOracleAddAggregate(context, model.hasReportFooterSection, amountField,
							  MTAggregateFunctionTypeSum, MTAggregateGroupByTypeReport, 0, 8, 2, 140);
		(void)noteField;
		XCTAssertTrue(MADOracleFinalizeDocument(document, &error), @"%@", error);

		// Page membership in stable identifier order.
		NSMutableArray<NSArray<NSString *> *> *actualPages = [NSMutableArray array];
		NSString *idKey = MADOracleLogicalKey(document, @"id");
		XCTAssertNotNil(idKey);
		for (NSUInteger page = 0; page < document.reportFormatter.numberOfPages; page++) {
			NSArray<NSNumber *> *rowIDs = [document.reportFormatter validatedRowIDsForPage:page error:&error];
			XCTAssertNotNil(rowIDs, @"%@", error);
			NSMutableArray<NSString *> *labels = [NSMutableArray array];
			for (NSNumber *rowID in rowIDs) {
				NSDictionary *row = [document.dataTable dataForRow:rowID.unsignedIntegerValue column:idKey error:&error];
				id value = row[idKey];
				XCTAssertTrue([value isKindOfClass:[NSNumber class]], @"%@", error);
				[labels addObject:[NSString stringWithFormat:@"%lld", [(NSNumber *)value longLongValue]]];
			}
			[actualPages addObject:labels];
		}
		NSDictionary *expected = twinExpect[kind];
		XCTAssertNil(MADOracleFirstDivergence(actualPages, expected[@"pages"], @"pages"),
					 @"%@ page membership mismatch", kind);

		NSData *exactJSON = MADOracleExportData([MADReportExporterJSON class], document, directory,
												[NSString stringWithFormat:@"twin-%@.json", kind],
												MADReportExportOptionsExactValues, &error);
		XCTAssertNotNil(exactJSON, @"%@", error);
		NSDictionary *root = [NSJSONSerialization JSONObjectWithData:exactJSON options:0 error:NULL];
		NSArray<NSDictionary *> *rows = MADOracleExactJSONRows(root, fields, &error);
		XCTAssertNotNil(rows, @"%@", error);
		NSArray<NSDictionary *> *expectedRows = MADOracleExpectedRows(expected[@"rows"]);
		XCTAssertNil(MADOracleFirstDivergence(rows, expectedRows, @"rows"), @"%@ exact JSON rows differ", kind);

		// CSV row values (NULL and empty are both the empty CSV cell).
		NSData *csv = MADOracleExportData([MADReportExporterCSV class], document, directory,
										  [NSString stringWithFormat:@"twin-%@.csv", kind],
										  MADReportExportOptionsNone, &error);
		XCTAssertNotNil(csv, @"%@", error);
		NSArray<NSDictionary *> *csvRows = MADOracleCSVFieldRows(csv, root, fields, &error);
		XCTAssertNotNil(csvRows, @"%@ CSV parse: %@", kind, error);
		XCTAssertNil(MADOracleFirstDivergence(csvRows, MADOracleExpectedCSVRows(expectedRows), @"csv"),
					 @"%@ CSV row values differ", kind);

		// Report aggregate rendered in JSON-report pages and exact JSON report.
		NSData *reportJSON = MADOracleExportData([MADReportExporterJSONReport class], document, directory,
												 [NSString stringWithFormat:@"twin-%@.report.json", kind],
												 MADReportExportOptionsDeterministic, &error);
		XCTAssertNotNil(reportJSON, @"%@", error);
		NSDictionary *reportRoot = [NSJSONSerialization JSONObjectWithData:reportJSON options:0 error:NULL];
		NSArray *reportPages = reportRoot[@"report"][@"pages"];
		XCTAssertEqual(reportPages.count, ((NSArray *)expected[@"pages"]).count);
		NSMutableString *renderedText = [NSMutableString string];
		for (NSDictionary *page in reportPages) {
			for (NSDictionary *section in page[@"sections"]) {
				for (NSDictionary *row in section[@"rows"]) {
					for (NSDictionary *line in row[@"lines"]) {
						if ([line[@"text"] isKindOfClass:[NSString class]]) [renderedText appendFormat:@"%@\n", line[@"text"]];
					}
				}
			}
		}
		for (NSString *token in expected[@"html_tokens"]) {
			XCTAssertTrue([renderedText rangeOfString:token].location != NSNotFound,
						  @"%@ rendered page is missing %@", kind, token);
		}

		// HTML and HTML-flow carry the expected row values in their extracted text.
		for (NSString *formatName in @[ @"html", @"html-flow" ]) {
			Class exporterClass = [formatName isEqualToString:@"html"] ? [MADReportExporterHTML class] : [MADReportExporterHTMLFlow class];
			NSData *htmlData = MADOracleExportData(exporterClass, document, directory,
												   [NSString stringWithFormat:@"twin-%@.%@", kind, formatName],
												   MADReportExportOptionsDeterministic, &error);
			XCTAssertNotNil(htmlData, @"%@ %@", kind, formatName);
			NSString *html = [[NSString alloc] initWithData:htmlData encoding:NSUTF8StringEncoding];
			NSString *text = MADOracleStripHTML(html);
			for (NSString *token in expected[@"html_tokens"]) {
				XCTAssertTrue([text rangeOfString:token].location != NSNotFound,
							  @"%@ %@ text is missing %@", kind, formatName, token);
			}
		}

		// PDF page count and extracted values.
		NSData *pdfData = MADOracleExportData([MADReportExporterPDF class], document, directory,
											  [NSString stringWithFormat:@"twin-%@.pdf", kind],
											  MADReportExportOptionsDeterministic, &error);
		XCTAssertNotNil(pdfData, @"%@", error);
		XCTAssertTrue(pdfData.length > 8);
		NSString *pdfText = MADOraclePDFText(pdfData);
		if (pdfText != nil) {
			for (NSString *token in expected[@"pdf_tokens"]) {
				XCTAssertTrue([pdfText rangeOfString:token].location != NSNotFound,
							  @"%@ PDF text is missing %@: %@", kind, token, pdfText);
			}
		}
		XCTAssertNotEqualObjects(root[@"rows"], @[]);
	}

	// Tiny exact decimal difference: identical rendered rounded total, distinct
	// exact values and distinct exact grand totals.
	NSDictionary *tiny = fixtures[@"tiny_decimal_pair"];
	NSDictionary *tinyExpect = expectations[@"tiny_decimal_pair"];
	NSArray<NSString *> *tinyFields = @[ @"id", @"amount" ];
	for (NSString *kind in @[ @"C", @"D" ]) {
		NSString *directory = MADOracleNewDirectory();
		NSURL *documentURL = nil;
		NSError *error = nil;
		NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject:tiny[@"schema"]];
		[statements addObjectsFromArray:tiny[kind]];
		MADHeadlessDocument *document = MADOracleOpenDocument(directory, @"Tiny.mad", @"amounts", tinyFields,
															 statements, &documentURL, &error);
		XCTAssertNotNil(document, @"%@", error);
		if (document == nil) return;
		RptqStoreContext *context = document.storeContext;
		RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
		RptqQuery *query = model.mainQuery;
		RptqQueryField *idField = MADOracleFieldNamed(query, @"id");
		RptqQueryField *amountField = MADOracleFieldNamed(query, @"amount");
		MADOracleAddSortGroup(context, query, idField, YES);
		RptqNumericFormat *format = (RptqNumericFormat *)[context insertObjectForEntity:
			NSStringFromClass([RptqNumericFormat class]) identifier:0];
		format.enabled = NO;
		format.decimalCount = 2;
		RptqDocumentElementLabelDataField *amountLabel =
			MADOracleAddDetailField(context, model.hasDetailSection, amountField, 8, 140, 300);
		amountLabel.numericFormat = format;
		RptqDocumentElementAggregate *sumElement =
			MADOracleAddAggregate(context, model.hasReportFooterSection, amountField,
								  MTAggregateFunctionTypeSum, MTAggregateGroupByTypeReport, 0, 8, 2, 180);
		sumElement.numericFormat = format;
		XCTAssertTrue(MADOracleFinalizeDocument(document, &error), @"%@", error);

		NSData *exactJSON = MADOracleExportData([MADReportExporterJSON class], document, directory,
												[NSString stringWithFormat:@"tiny-%@.json", kind],
												MADReportExportOptionsExactValues, &error);
		XCTAssertNotNil(exactJSON, @"%@", error);
		NSDictionary *root = [NSJSONSerialization JSONObjectWithData:exactJSON options:0 error:NULL];
		NSArray<NSDictionary *> *rows = MADOracleExactJSONRows(root, tinyFields, &error);
		NSArray<NSDictionary *> *expectedRows = MADOracleExpectedRows(tinyExpect[kind][@"rows"]);
		XCTAssertNil(MADOracleFirstDivergence(rows, expectedRows, @"tiny rows"), @"%@ exact rows differ", kind);

		NSString *amountKey = MADOracleLogicalKey(document, @"amount");
		NSError *aggregateError = nil;
		id sum = [document dataForRows:@[]
								column:amountKey groups:@[]
							  function:MTAggregateFunctionTypeSum
							   groupBy:MTAggregateGroupByTypeReport error:&aggregateError];
		XCTAssertNil(aggregateError);
		XCTAssertEqualObjects(MADOracleCanonicalValue(sum), tinyExpect[kind][@"sum"],
							  @"%@ exact grand total must preserve its final digit", kind);

		NSData *reportJSON = MADOracleExportData([MADReportExporterJSONReport class], document, directory,
												 [NSString stringWithFormat:@"tiny-%@.report.json", kind],
												 MADReportExportOptionsDeterministic, &error);
		XCTAssertNotNil(reportJSON, @"%@", error);
		NSDictionary *reportRoot = [NSJSONSerialization JSONObjectWithData:reportJSON options:0 error:NULL];
		BOOL foundRounded = NO;
		for (NSDictionary *page in reportRoot[@"report"][@"pages"]) {
			for (NSDictionary *section in page[@"sections"]) {
				for (NSDictionary *row in section[@"rows"]) {
					for (NSDictionary *line in row[@"lines"]) {
						if ([line[@"kind"] isEqualToString:@"Aggregate"] &&
							[line[@"text"] isEqual:tinyExpect[kind][@"display_rounded"]]) {
							foundRounded = YES;
						}
					}
				}
			}
		}
		XCTAssertTrue(foundRounded, @"%@ rendered total rounds to the displayed value", kind);
	}

	// Negative control: swapping two expected rows or changing one value must be
	// reported as a divergence by the same comparator.
	NSArray *expectedA = twinExpect[@"A"][@"rows"];
	NSMutableArray *swapped = [expectedA mutableCopy];
	[swapped exchangeObjectAtIndex:0 withObjectAtIndex:1];
	NSString *swapDivergence = MADOracleFirstDivergence(expectedA, swapped, @"rows");
	XCTAssertNotNil(swapDivergence, @"the oracle catches swapped rows");
	XCTAssertTrue([swapDivergence containsString:@"[0]"], @"%@", swapDivergence);
	NSMutableArray *wrongValue = [MADOracleExpectedRows(expectedA) mutableCopy];
	NSMutableDictionary *changed = [wrongValue[0] mutableCopy];
	changed[@"amount"] = @"10.26";
	wrongValue[0] = changed;
	NSString *valueDivergence = MADOracleFirstDivergence(expectedA, wrongValue, @"rows");
	XCTAssertNotNil(valueDivergence, @"the oracle catches a wrong value");
	XCTAssertTrue([valueDivergence containsString:@"10.26"], @"%@", valueDivergence);
}

- (void)testPageAggregatesMatchIndependentOracleAcrossScopesAndNullValues {
	NSDictionary *fixtures = MADOracleFixtures();
	NSDictionary *expectations = MADOracleExpectations();
	NSDictionary *fixture = fixtures[@"page_aggregates"];
	NSDictionary *expected = expectations[@"page_aggregates"];
	NSString *directory = MADOracleNewDirectory();
	NSURL *documentURL = nil;
	NSError *error = nil;
	NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject:fixture[@"schema"]];
	[statements addObjectsFromArray:fixture[@"rows"]];
	NSArray<NSString *> *fields = @[ @"id", @"seq", @"units", @"amount", @"note" ];
	MADHeadlessDocument *document = MADOracleOpenDocument(directory, @"Paged.mad", @"paged", fields,
														 statements, &documentURL, &error);
	XCTAssertNotNil(document, @"%@", error);
	if (document == nil) return;
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *seqField = MADOracleFieldNamed(query, @"seq");
	RptqQueryField *unitsField = MADOracleFieldNamed(query, @"units");
	RptqQueryField *amountField = MADOracleFieldNamed(query, @"amount");
	RptqQueryField *noteField = MADOracleFieldNamed(query, @"note");
	MADOracleAddSortGroup(context, query, seqField, YES);
	MADOracleAddDetailField(context, model.hasDetailSection, MADOracleFieldNamed(query, @"id"), 8, 50, 300);
	// Placement independence: page/report scopes of the same field in footer bands.
	MADOracleAddAggregate(context, model.hasPageFooterSection, amountField, MTAggregateFunctionTypeSum,
						  MTAggregateGroupByTypePage, 0, 8, 2, 120);
	MADOracleAddAggregate(context, model.hasReportFooterSection, amountField, MTAggregateFunctionTypeSum,
						  MTAggregateGroupByTypeReport, 0, 8, 2, 120);
	MADOracleAddAggregate(context, model.hasReportFooterSection, noteField, MTAggregateFunctionTypeCount,
						  MTAggregateGroupByTypeReport, 0, 140, 2, 120);
	MADOracleAddAggregate(context, model.hasPageFooterSection, noteField, MTAggregateFunctionTypeCount,
						  MTAggregateGroupByTypePage, 0, 140, 2, 120);
	XCTAssertTrue(MADOracleFinalizeDocument(document, &error), @"%@", error);

	NSString *idKey = MADOracleLogicalKey(document, @"id");
	NSString *unitsKey = MADOracleLogicalKey(document, @"units");
	NSString *amountKey = MADOracleLogicalKey(document, @"amount");
	NSString *noteKey = MADOracleLogicalKey(document, @"note");
	XCTAssertNotNil(idKey); XCTAssertNotNil(unitsKey); XCTAssertNotNil(amountKey); XCTAssertNotNil(noteKey);

	// Page membership is hand-specified: 2 detail rows per page, sorted by seq.
	NSMutableArray<NSArray<NSString *> *> *actualPages = [NSMutableArray array];
	NSMutableArray<NSArray<NSNumber *> *> *pageRowIDs = [NSMutableArray array];
	for (NSUInteger page = 0; page < document.reportFormatter.numberOfPages; page++) {
		NSArray<NSNumber *> *rowIDs = [document.reportFormatter validatedRowIDsForPage:page error:&error];
		XCTAssertNotNil(rowIDs, @"%@", error);
		[pageRowIDs addObject:rowIDs];
		NSMutableArray<NSString *> *ids = [NSMutableArray array];
		for (NSNumber *rowID in rowIDs) {
			NSDictionary *row = [document.dataTable dataForRow:rowID.unsignedIntegerValue column:idKey error:&error];
			XCTAssertTrue([row[idKey] isKindOfClass:[NSNumber class]], @"%@", error);
			[ids addObject:[NSString stringWithFormat:@"%lld", [row[idKey] longLongValue]]];
		}
		[actualPages addObject:ids];
	}
	XCTAssertNil(MADOracleFirstDivergence(actualPages, expected[@"pages"], @"pages"));

	for (NSUInteger page = 0; page < pageRowIDs.count; page++) {
		NSArray<NSNumber *> *rowIDs = pageRowIDs[page];
		NSDictionary *expectedPage = expected[@"page"][page];
		NSError *aggError = nil;
		id sumAmount = [document dataForRows:rowIDs column:amountKey groups:@[] function:MTAggregateFunctionTypeSum
									 groupBy:MTAggregateGroupByTypePage error:&aggError];
		XCTAssertNil(aggError, @"%@", aggError);
		XCTAssertEqualObjects(MADOracleCanonicalValue(sumAmount), expectedPage[@"sum_amount"], @"page %lu sum", (unsigned long)page);
		aggError = nil;
		id avgAmount = [document dataForRows:rowIDs column:amountKey groups:@[] function:MTAggregateFunctionTypeMean
									 groupBy:MTAggregateGroupByTypePage error:&aggError];
		XCTAssertNil(aggError, @"%@", aggError);
		XCTAssertEqualObjects(MADOracleCanonicalValue(avgAmount), expectedPage[@"avg_amount"], @"page %lu avg", (unsigned long)page);
		aggError = nil;
		id minAmount = [document dataForRows:rowIDs column:amountKey groups:@[] function:MTAggregateFunctionTypeMin
									 groupBy:MTAggregateGroupByTypePage error:&aggError];
		XCTAssertNil(aggError, @"%@", aggError);
		XCTAssertEqualObjects(MADOracleCanonicalValue(minAmount), expectedPage[@"min_amount"], @"page %lu min", (unsigned long)page);
		aggError = nil;
		id maxAmount = [document dataForRows:rowIDs column:amountKey groups:@[] function:MTAggregateFunctionTypeMax
									 groupBy:MTAggregateGroupByTypePage error:&aggError];
		XCTAssertNil(aggError, @"%@", aggError);
		XCTAssertEqualObjects(MADOracleCanonicalValue(maxAmount), expectedPage[@"max_amount"], @"page %lu max", (unsigned long)page);
		aggError = nil;
		id countAmount = [document dataForRows:rowIDs column:amountKey groups:@[] function:MTAggregateFunctionTypeCount
									  groupBy:MTAggregateGroupByTypePage error:&aggError];
		XCTAssertNil(aggError, @"%@", aggError);
		XCTAssertEqualObjects(MADOracleCanonicalValue(countAmount), expectedPage[@"count_amount"], @"page %lu count amount", (unsigned long)page);
		aggError = nil;
		id countNote = [document dataForRows:rowIDs column:noteKey groups:@[] function:MTAggregateFunctionTypeCount
									groupBy:MTAggregateGroupByTypePage error:&aggError];
		XCTAssertNil(aggError, @"%@", aggError);
		XCTAssertEqualObjects(MADOracleCanonicalValue(countNote), expectedPage[@"count_note"], @"page %lu count note", (unsigned long)page);
		aggError = nil;
		id sumUnits = [document dataForRows:rowIDs column:unitsKey groups:@[] function:MTAggregateFunctionTypeSum
								   groupBy:MTAggregateGroupByTypePage error:&aggError];
		XCTAssertNil(aggError, @"%@", aggError);
		XCTAssertEqualObjects(MADOracleCanonicalValue(sumUnits), expectedPage[@"sum_units"], @"page %lu sum units", (unsigned long)page);

		aggError = nil;
		id firstAmount = [document firstLastAggregateValueForField:amountKey function:MTAggregateFunctionTypeFirst
			scope:MTAggregateGroupByTypePage groupKeys:@[] groupNumber:0 pageIndex:page error:&aggError];
		XCTAssertNil(aggError, @"%@", aggError);
		XCTAssertEqualObjects(MADOracleCanonicalValue(firstAmount) ?: [NSNull null],
							  expectedPage[@"first_amount"] ?: [NSNull null], @"page %lu first amount", (unsigned long)page);
		aggError = nil;
		id lastAmount = [document firstLastAggregateValueForField:amountKey function:MTAggregateFunctionTypeLast
			scope:MTAggregateGroupByTypePage groupKeys:@[] groupNumber:0 pageIndex:page error:&aggError];
		XCTAssertNil(aggError, @"%@", aggError);
		XCTAssertEqualObjects(MADOracleCanonicalValue(lastAmount) ?: [NSNull null],
							  expectedPage[@"last_amount"] ?: [NSNull null], @"page %lu last amount", (unsigned long)page);
		aggError = nil;
		id firstNote = [document firstLastAggregateValueForField:noteKey function:MTAggregateFunctionTypeFirst
			scope:MTAggregateGroupByTypePage groupKeys:@[] groupNumber:0 pageIndex:page error:&aggError];
		XCTAssertNil(aggError, @"%@", aggError);
		XCTAssertEqualObjects(MADOracleCanonicalValue(firstNote) ?: [NSNull null],
							  expectedPage[@"first_note"] ?: [NSNull null], @"page %lu first note", (unsigned long)page);
		aggError = nil;
		id lastNote = [document firstLastAggregateValueForField:noteKey function:MTAggregateFunctionTypeLast
			scope:MTAggregateGroupByTypePage groupKeys:@[] groupNumber:0 pageIndex:page error:&aggError];
		XCTAssertNil(aggError, @"%@", aggError);
		XCTAssertEqualObjects(MADOracleCanonicalValue(lastNote) ?: [NSNull null],
							  expectedPage[@"last_note"] ?: [NSNull null], @"page %lu last note", (unsigned long)page);
	}

	// Report-scope values over every row, including NULL/empty/zero distinctions.
	NSDictionary *reportExpected = expected[@"report"];
	NSError *aggError = nil;
	id reportSum = [document dataForRows:@[] column:amountKey groups:@[] function:MTAggregateFunctionTypeSum
								  groupBy:MTAggregateGroupByTypeReport error:&aggError];
	XCTAssertNil(aggError);
	XCTAssertEqualObjects(MADOracleCanonicalValue(reportSum), reportExpected[@"sum_amount"]);
	aggError = nil;
	id reportAvg = [document dataForRows:@[] column:amountKey groups:@[] function:MTAggregateFunctionTypeMean
								  groupBy:MTAggregateGroupByTypeReport error:&aggError];
	XCTAssertNil(aggError);
	XCTAssertEqualObjects(MADOracleCanonicalValue(reportAvg), reportExpected[@"avg_amount"]);
	aggError = nil;
	id reportMin = [document dataForRows:@[] column:amountKey groups:@[] function:MTAggregateFunctionTypeMin
								  groupBy:MTAggregateGroupByTypeReport error:&aggError];
	XCTAssertNil(aggError);
	XCTAssertEqualObjects(MADOracleCanonicalValue(reportMin), reportExpected[@"min_amount"]);
	aggError = nil;
	id reportMax = [document dataForRows:@[] column:amountKey groups:@[] function:MTAggregateFunctionTypeMax
								  groupBy:MTAggregateGroupByTypeReport error:&aggError];
	XCTAssertNil(aggError);
	XCTAssertEqualObjects(MADOracleCanonicalValue(reportMax), reportExpected[@"max_amount"]);
	aggError = nil;
	id reportCountAmount = [document dataForRows:@[] column:amountKey groups:@[] function:MTAggregateFunctionTypeCount
										  groupBy:MTAggregateGroupByTypeReport error:&aggError];
	XCTAssertNil(aggError);
	XCTAssertEqualObjects(MADOracleCanonicalValue(reportCountAmount), reportExpected[@"count_amount"]);
	aggError = nil;
	id reportCountNote = [document dataForRows:@[] column:noteKey groups:@[] function:MTAggregateFunctionTypeCount
										groupBy:MTAggregateGroupByTypeReport error:&aggError];
	XCTAssertNil(aggError);
	XCTAssertEqualObjects(MADOracleCanonicalValue(reportCountNote), reportExpected[@"count_note"]);
	aggError = nil;
	id reportSumUnits = [document dataForRows:@[] column:unitsKey groups:@[] function:MTAggregateFunctionTypeSum
									   groupBy:MTAggregateGroupByTypeReport error:&aggError];
	XCTAssertNil(aggError);
	XCTAssertEqualObjects(MADOracleCanonicalValue(reportSumUnits), reportExpected[@"sum_units"]);
	aggError = nil;
	id reportFirst = [document firstLastAggregateValueForField:amountKey function:MTAggregateFunctionTypeFirst
		scope:MTAggregateGroupByTypeReport groupKeys:@[] groupNumber:0 pageIndex:0 error:&aggError];
	XCTAssertNil(aggError);
	XCTAssertEqualObjects(MADOracleCanonicalValue(reportFirst), reportExpected[@"first_amount"]);
	aggError = nil;
	id reportLast = [document firstLastAggregateValueForField:amountKey function:MTAggregateFunctionTypeLast
		scope:MTAggregateGroupByTypeReport groupKeys:@[] groupNumber:0 pageIndex:0 error:&aggError];
	XCTAssertNil(aggError);
	XCTAssertEqualObjects(MADOracleCanonicalValue(reportLast), reportExpected[@"last_amount"]);

	// Rendered page/report placement values from json-report; page sums and counts
	// must match the same independent totals regardless of which band they sit in.
	NSData *reportJSON = MADOracleExportData([MADReportExporterJSONReport class], document, directory,
											 @"paged.report.json", MADReportExportOptionsDeterministic, &error);
	XCTAssertNotNil(reportJSON, @"%@", error);
	NSDictionary *reportRoot = [NSJSONSerialization JSONObjectWithData:reportJSON options:0 error:NULL];
	NSArray *pages = reportRoot[@"report"][@"pages"];
	XCTAssertEqual(pages.count, pageRowIDs.count);
	NSMutableArray<NSString *> *allReportFooterValues = [NSMutableArray array];
	for (NSUInteger page = 0; page < pages.count; page++) {
		NSMutableArray<NSString *> *pageFooterValues = [NSMutableArray array];
		for (NSDictionary *section in pages[page][@"sections"]) {
			NSMutableArray<NSString *> *destination = [section[@"type"] isEqualToString:@"PageFooter"]
				? pageFooterValues : nil;
			for (NSDictionary *row in section[@"rows"]) {
				for (NSDictionary *line in row[@"lines"]) {
					if (![line[@"kind"] isEqualToString:@"Aggregate"]) continue;
					id normalized = MADOracleNormalizedJSONValue(line[@"text"]);
					if ([section[@"type"] isEqualToString:@"ReportFooter"]) {
						NSString *text = [normalized isKindOfClass:[NSString class]] ? normalized : [normalized description];
						[allReportFooterValues addObject:text];
					} else if ([section[@"type"] isEqualToString:@"PageFooter"] && [normalized isKindOfClass:[NSString class]]) {
						[destination addObject:normalized];
					}
				}
			}
		}
		NSDictionary *wantPage = expected[@"page"][page];
		XCTAssertTrue([pageFooterValues containsObject:wantPage[@"formatted_sum_amount"]],
					  @"page %lu footer sum %@ expected %@", (unsigned long)page, pageFooterValues, wantPage[@"formatted_sum_amount"]);
		XCTAssertTrue([pageFooterValues containsObject:wantPage[@"formatted_count_note"]],
					  @"page %lu footer count %@ expected %@", (unsigned long)page, pageFooterValues, wantPage[@"formatted_count_note"]);
	}
	XCTAssertTrue([allReportFooterValues containsObject:reportExpected[@"formatted_sum_amount"]],
				  @"report footer sum %@ expected %@", allReportFooterValues, reportExpected[@"formatted_sum_amount"]);
	XCTAssertTrue([allReportFooterValues containsObject:reportExpected[@"formatted_count_note"]],
				  @"report footer count %@ expected %@", allReportFooterValues, reportExpected[@"formatted_count_note"]);

	// Exact JSON rows preserve NULL vs empty vs zero; CSV row values where applicable.
	NSData *exactJSON = MADOracleExportData([MADReportExporterJSON class], document, directory,
											@"paged.json", MADReportExportOptionsExactValues, &error);
	XCTAssertNotNil(exactJSON, @"%@", error);
	NSDictionary *exactRoot = [NSJSONSerialization JSONObjectWithData:exactJSON options:0 error:NULL];
	NSArray<NSDictionary *> *rows = MADOracleExactJSONRows(exactRoot, fields, &error);
	XCTAssertNotNil(rows, @"%@", error);
	XCTAssertEqual(rows.count, (NSUInteger)6);
	XCTAssertTrue(rows[0][@"note"] == [NSNull null]);
	XCTAssertEqualObjects(rows[1][@"note"], @"");
	XCTAssertEqualObjects(rows[0][@"amount"], @"10.5000");
	XCTAssertTrue(rows[2][@"amount"] == [NSNull null]);
	XCTAssertEqualObjects(rows[3][@"units"], @"-2");
	XCTAssertTrue(rows[2][@"units"] == [NSNull null]);
	NSData *csv = MADOracleExportData([MADReportExporterCSV class], document, directory, @"paged.csv",
									  MADReportExportOptionsNone, &error);
	XCTAssertNotNil(csv, @"%@", error);
	NSArray<NSDictionary *> *csvRows = MADOracleCSVFieldRows(csv, exactRoot, fields, &error);
	XCTAssertNotNil(csvRows, @"%@", error);
	XCTAssertEqual(csvRows.count, (NSUInteger)6);
	XCTAssertEqualObjects(csvRows[0][@"id"], @"101");
	XCTAssertEqualObjects(csvRows[0][@"amount"], @"10.5000");
	XCTAssertEqualObjects(csvRows[0][@"note"], @"");
	XCTAssertEqualObjects(csvRows[1][@"note"], @"");
	XCTAssertEqualObjects(csvRows[2][@"note"], @"0");
	XCTAssertEqualObjects(csvRows[3][@"note"], @"z");
}

- (void)testLargeSignedIdentifiersDuplicatesDescendingAndPageMembership {
	NSDictionary *fixtures = MADOracleFixtures();
	NSDictionary *expectations = MADOracleExpectations();
	NSDictionary *fixture = fixtures[@"identity_order"];
	NSDictionary *expected = expectations[@"identity_order"];
	NSArray<NSString *> *fields = @[ @"id", @"sortkey", @"label", @"amount" ];

	for (NSString *direction in @[ @"ascending", @"descending" ]) {
		BOOL ascending = [direction isEqualToString:@"ascending"];
		NSString *directory = MADOracleNewDirectory();
		NSURL *documentURL = nil;
		NSError *error = nil;
		NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject:fixture[@"schema"]];
		[statements addObjectsFromArray:fixture[@"rows"]];
		MADHeadlessDocument *document = MADOracleOpenDocument(directory, @"Ids.mad", @"ids", fields,
															 statements, &documentURL, &error);
		XCTAssertNotNil(document, @"%@", error);
		if (document == nil) return;
		RptqStoreContext *context = document.storeContext;
		RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
		RptqQuery *query = model.mainQuery;
		RptqQueryField *sortField = MADOracleFieldNamed(query, @"sortkey");
		MADOracleAddSortGroup(context, query, sortField, ascending);
		MADOracleAddDetailField(context, model.hasDetailSection, MADOracleFieldNamed(query, @"label"), 8, 100, 300);
		MADOracleAddDetailField(context, model.hasDetailSection, MADOracleFieldNamed(query, @"id"), 110, 120, 300);
		XCTAssertTrue(MADOracleFinalizeDocument(document, &error), @"%@", error);

		NSString *labelKey = MADOracleLogicalKey(document, @"label");
		NSMutableArray<NSArray<NSString *> *> *pages = [NSMutableArray array];
		NSMutableArray<NSString *> *flat = [NSMutableArray array];
		for (NSUInteger page = 0; page < document.reportFormatter.numberOfPages; page++) {
			NSArray<NSNumber *> *rowIDs = [document.reportFormatter validatedRowIDsForPage:page error:&error];
			XCTAssertNotNil(rowIDs, @"%@", error);
			NSMutableArray<NSString *> *labels = [NSMutableArray array];
			for (NSNumber *rowID in rowIDs) {
				NSDictionary *row = [document.dataTable dataForRow:rowID.unsignedIntegerValue column:labelKey error:&error];
				NSString *label = row[labelKey];
				XCTAssertTrue([label isKindOfClass:[NSString class]], @"%@", error);
				[labels addObject:label];
				[flat addObject:label];
			}
			[pages addObject:labels];
		}
		NSString *pagesKey = [direction stringByAppendingString:@"_pages"];
		NSString *orderKey = [direction stringByAppendingString:@"_order"];
		XCTAssertNil(MADOracleFirstDivergence(pages, expected[pagesKey], @"pages"),
					 @"%@ page membership differs", direction);
		XCTAssertEqualObjects(flat, expected[orderKey], @"%@ flattened detail order differs", direction);

		// Exact JSON rows preserve every signed 64-bit id and the duplicate rows.
		NSData *exactJSON = MADOracleExportData([MADReportExporterJSON class], document, directory,
												[NSString stringWithFormat:@"ids-%@.json", direction],
												MADReportExportOptionsExactValues, &error);
		XCTAssertNotNil(exactJSON, @"%@", error);
		NSDictionary *root = [NSJSONSerialization JSONObjectWithData:exactJSON options:0 error:NULL];
		NSArray<NSDictionary *> *rows = MADOracleExactJSONRows(root, fields, &error);
		XCTAssertNotNil(rows, @"%@", error);
		XCTAssertEqual(rows.count, (NSUInteger)8);
		for (NSDictionary *row in rows) {
			NSString *label = row[@"label"];
			NSDictionary *cell = expected[@"expected_by_label"][label];
			XCTAssertNotNil(cell, @"unexpected label %@", label);
			XCTAssertEqualObjects(row[@"id"], cell[@"id"], @"%@ id", label);
			XCTAssertEqualObjects(row[@"sortkey"], cell[@"sortkey"], @"%@ sortkey", label);
			XCTAssertEqualObjects(row[@"amount"], cell[@"amount"], @"%@ amount", label);
		}
		// Every detail id is rendered exactly as a decimal integer string.
		NSData *reportJSON = MADOracleExportData([MADReportExporterJSONReport class], document, directory,
												 [NSString stringWithFormat:@"ids-%@.report.json", direction],
												 MADReportExportOptionsDeterministic, &error);
		XCTAssertNotNil(reportJSON, @"%@", error);
		NSDictionary *reportRoot = [NSJSONSerialization JSONObjectWithData:reportJSON options:0 error:NULL];
		NSMutableArray<NSString *> *renderedTexts = [NSMutableArray array];
		for (NSDictionary *page in reportRoot[@"report"][@"pages"]) {
			for (NSDictionary *section in page[@"sections"]) {
				for (NSDictionary *row in section[@"rows"]) {
					for (NSDictionary *line in row[@"lines"]) {
						if ([line[@"text"] isKindOfClass:[NSString class]]) [renderedTexts addObject:line[@"text"]];
					}
				}
			}
		}
		NSDictionary *expectedByLabel = expected[@"expected_by_label"];
		for (NSDictionary *cell in [expectedByLabel allValues]) {
			XCTAssertTrue([renderedTexts containsObject:cell[@"id"]],
						  @"%@ rendered pages must contain exact signed id %@", direction, cell[@"id"]);
		}
		XCTAssertTrue([renderedTexts containsObject:@"above53"] && [renderedTexts containsObject:@"above53dup"] &&
					  [renderedTexts containsObject:@"zero"] && [renderedTexts containsObject:@"zero2"],
					  @"duplicate ids and duplicate sort keys keep every detail row");
	}
}

- (void)testGroupedAggregatesNullEmptyZeroAndFoldedKeys {
	NSDictionary *fixtures = MADOracleFixtures();
	NSDictionary *expectations = MADOracleExpectations();
	NSDictionary *fixture = fixtures[@"grouped"];
	NSDictionary *expected = expectations[@"grouped"];
	NSString *directory = MADOracleNewDirectory();
	NSURL *documentURL = nil;
	NSError *error = nil;
	NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject:fixture[@"schema"]];
	[statements addObjectsFromArray:fixture[@"rows"]];
	NSArray<NSString *> *fields = @[ @"id", @"grp", @"sub", @"seq", @"units", @"amount", @"note" ];
	MADHeadlessDocument *document = MADOracleOpenDocument(directory, @"Grouped.mad", @"facts", fields,
														 statements, &documentURL, &error);
	XCTAssertNotNil(document, @"%@", error);
	if (document == nil) return;
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *grpField = MADOracleFieldNamed(query, @"grp");
	RptqQueryField *subField = MADOracleFieldNamed(query, @"sub");
	RptqQueryField *seqField = MADOracleFieldNamed(query, @"seq");
	RptqQueryField *amountField = MADOracleFieldNamed(query, @"amount");
	RptqQueryField *unitsField = MADOracleFieldNamed(query, @"units");
	RptqQueryField *noteField = MADOracleFieldNamed(query, @"note");
	MADOracleAddSortGroup(context, query, grpField, YES);
	MADOracleAddSortGroup(context, query, subField, YES);
	MADOracleAddSortGroup(context, query, seqField, YES);
	MADOracleAddDetailField(context, model.hasDetailSection, MADOracleFieldNamed(query, @"id"), 8, 50, 300);
	XCTAssertTrue(MADOracleFinalizeDocument(document, &error), @"%@", error);

	NSString *amountKey = MADOracleLogicalKey(document, @"amount");
	NSString *unitsKey = MADOracleLogicalKey(document, @"units");
	NSString *noteKey = MADOracleLogicalKey(document, @"note");
	XCTAssertNotNil(amountKey); XCTAssertNotNil(unitsKey);
	XCTAssertNotNil(noteKey);

	NSDictionary *section = expected[@"section"];
	struct { NSString *key; id grp; NSString *sub; } groups[] = {
		{ @"A_x", @"A", @"x" },
		{ @"A_y", @"A", @"y" },
		{ @"B_x", @"B", @"x" },
		{ @"empty_x", @"", @"x" },
		{ @"null_x", [NSNull null], @"x" },
	};
	for (size_t i = 0; i < sizeof(groups) / sizeof(groups[0]); i++) {
		NSDictionary *want = section[groups[i].key];
		NSArray *keys = @[ groups[i].grp, groups[i].sub ];
		NSError *aggError = nil;
		id sum = [document dataForRows:@[] column:amountKey groups:keys function:MTAggregateFunctionTypeSum
								groupBy:MTAggregateGroupByTypeSection error:&aggError];
		XCTAssertNil(aggError, @"%@", aggError);
		XCTAssertEqualObjects(MADOracleNullableCanonicalValue(sum), want[@"sum_amount"] ?: [NSNull null], @"%@ sum amount", groups[i].key);
		aggError = nil;
		id countAmount = [document dataForRows:@[] column:amountKey groups:keys function:MTAggregateFunctionTypeCount
										groupBy:MTAggregateGroupByTypeSection error:&aggError];
		XCTAssertNil(aggError);
		XCTAssertEqualObjects(MADOracleCanonicalValue(countAmount), want[@"count_amount"], @"%@ count amount", groups[i].key);
		aggError = nil;
		id sumUnits = [document dataForRows:@[] column:unitsKey groups:keys function:MTAggregateFunctionTypeSum
									 groupBy:MTAggregateGroupByTypeSection error:&aggError];
		XCTAssertNil(aggError);
		XCTAssertEqualObjects(MADOracleNullableCanonicalValue(sumUnits), want[@"sum_units"] ?: [NSNull null], @"%@ sum units", groups[i].key);
		aggError = nil;
		id countNote = [document dataForRows:@[] column:noteKey groups:keys function:MTAggregateFunctionTypeCount
									  groupBy:MTAggregateGroupByTypeSection error:&aggError];
		XCTAssertNil(aggError);
		XCTAssertEqualObjects(MADOracleCanonicalValue(countNote), want[@"count_note"], @"%@ count note", groups[i].key);
		aggError = nil;
		id minAmount = [document dataForRows:@[] column:amountKey groups:keys function:MTAggregateFunctionTypeMin
									  groupBy:MTAggregateGroupByTypeSection error:&aggError];
		XCTAssertNil(aggError);
		XCTAssertEqualObjects(MADOracleCanonicalValue(minAmount) ?: [NSNull null], want[@"min_amount"] ?: [NSNull null], @"%@ min amount", groups[i].key);
		aggError = nil;
		id maxAmount = [document dataForRows:@[] column:amountKey groups:keys function:MTAggregateFunctionTypeMax
									  groupBy:MTAggregateGroupByTypeSection error:&aggError];
		XCTAssertNil(aggError);
		XCTAssertEqualObjects(MADOracleCanonicalValue(maxAmount) ?: [NSNull null], want[@"max_amount"] ?: [NSNull null], @"%@ max amount", groups[i].key);
	}
	NSDictionary *wantReport = expected[@"report"];
	NSError *aggError = nil;
	id sum = [document dataForRows:@[] column:amountKey groups:@[] function:MTAggregateFunctionTypeSum
						   groupBy:MTAggregateGroupByTypeReport error:&aggError];
	XCTAssertNil(aggError);
	XCTAssertEqualObjects(MADOracleCanonicalValue(sum), wantReport[@"sum_amount"]);
	aggError = nil;
	id avg = [document dataForRows:@[] column:amountKey groups:@[] function:MTAggregateFunctionTypeMean
						   groupBy:MTAggregateGroupByTypeReport error:&aggError];
	XCTAssertNil(aggError);
	XCTAssertEqualObjects(MADOracleCanonicalValue(avg), wantReport[@"avg_amount"]);
	aggError = nil;
	id min = [document dataForRows:@[] column:amountKey groups:@[] function:MTAggregateFunctionTypeMin
						   groupBy:MTAggregateGroupByTypeReport error:&aggError];
	XCTAssertNil(aggError);
	XCTAssertEqualObjects(MADOracleCanonicalValue(min), wantReport[@"min_amount"]);
	aggError = nil;
	id max = [document dataForRows:@[] column:amountKey groups:@[] function:MTAggregateFunctionTypeMax
						   groupBy:MTAggregateGroupByTypeReport error:&aggError];
	XCTAssertNil(aggError);
	XCTAssertEqualObjects(MADOracleCanonicalValue(max), wantReport[@"max_amount"]);
	aggError = nil;
	id countAmount = [document dataForRows:@[] column:amountKey groups:@[] function:MTAggregateFunctionTypeCount
									groupBy:MTAggregateGroupByTypeReport error:&aggError];
	XCTAssertNil(aggError);
	XCTAssertEqualObjects(MADOracleCanonicalValue(countAmount), wantReport[@"count_amount"]);
	aggError = nil;
	id countNote = [document dataForRows:@[] column:noteKey groups:@[] function:MTAggregateFunctionTypeCount
								  groupBy:MTAggregateGroupByTypeReport error:&aggError];
	XCTAssertNil(aggError);
	XCTAssertEqualObjects(MADOracleCanonicalValue(countNote), wantReport[@"count_note"]);
	aggError = nil;
	id sumUnits = [document dataForRows:@[] column:unitsKey groups:@[] function:MTAggregateFunctionTypeSum
								 groupBy:MTAggregateGroupByTypeReport error:&aggError];
	XCTAssertNil(aggError);
	XCTAssertEqualObjects(MADOracleCanonicalValue(sumUnits), wantReport[@"sum_units"]);
	(void)amountKey; (void)unitsKey; (void)noteKey; (void)subField; (void)seqField;
	(void)unitsField; (void)noteField; (void)amountField; (void)grpField;
}

- (void)testDefinitionResultSwapsOfflineReopenPinnedAndFailedRefreshMatchOracle {
	NSDictionary *fixtures = MADOracleFixtures();
	NSDictionary *expectations = MADOracleExpectations();
	NSDictionary *twins = fixtures[@"twins"];
	NSDictionary *twinA = expectations[@"twins"][@"A"];
	NSDictionary *expected = expectations[@"lifecycle"];
	XCTAssertNotNil(twins); XCTAssertNotNil(twinA); XCTAssertNotNil(expected);
	NSArray<NSString *> *fields = @[ @"id", @"grp", @"seq", @"amount", @"note" ];
	NSString *directory = MADOracleNewDirectory();
	NSURL *documentURL = nil;
	NSError *error = nil;
	NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject:twins[@"schema"]];
	[statements addObjectsFromArray:twins[@"A"]];
	MADHeadlessDocument *document = MADOracleOpenDocument(directory, @"Lifecycle.mad", @"sales", fields,
														 statements, &documentURL, &error);
	XCTAssertNotNil(document, @"%@", error);
	if (document == nil) return;
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *seqField = MADOracleFieldNamed(query, @"seq");
	RptqQueryField *idField = MADOracleFieldNamed(query, @"id");
	RptqQueryField *amountField = MADOracleFieldNamed(query, @"amount");
	RptqQueryGroup *sortGroup = MADOracleAddSortGroup(context, query, seqField, YES);
	RptqDocumentElementLabelDataField *idElement =
		MADOracleAddDetailField(context, model.hasDetailSection, idField, 8, 50, 300);
	RptqDocumentElementLabelDataField *amountElement =
		MADOracleAddDetailField(context, model.hasDetailSection, amountField, 70, 110, 300);
	MADOracleAddAggregate(context, model.hasPageFooterSection, amountField,
						  MTAggregateFunctionTypeSum, MTAggregateGroupByTypePage, 0, 8, 2, 120);
	MADOracleAddAggregate(context, model.hasReportFooterSection, amountField,
						  MTAggregateFunctionTypeSum, MTAggregateGroupByTypeReport, 0, 8, 2, 140);
	XCTAssertTrue(MADOracleFinalizeDocument(document, &error), @"%@", error);
	XCTAssertNotNil(idElement); XCTAssertNotNil(amountElement);

	NSMutableDictionary<NSString *, NSString *> *originalAmounts = [NSMutableDictionary dictionary];
	for (NSDictionary *row in twinA[@"rows"]) originalAmounts[row[@"id"]] = row[@"amount"];

	// Baseline: ascending, two rows per page, independent rows/pages/totals.
	NSData *baselineReportData = MADOracleExportData([MADReportExporterJSONReport class], document, directory,
													 @"lifecycle-base.report.json",
													 MADReportExportOptionsDeterministic, &error);
	XCTAssertNotNil(baselineReportData, @"%@", error);
	NSDictionary *baselineRoot = [NSJSONSerialization JSONObjectWithData:baselineReportData options:0 error:NULL];
	NSString *divergence = MADOracleReportDivergence(baselineRoot, expected[@"baseline_asc_pages"],
													 expected[@"baseline_asc_page_sums"],
													 expected[@"baseline_total"], originalAmounts);
	XCTAssertNil(divergence, @"%@", divergence);
	NSData *baselineExact = MADOracleExportExactJSON(document, directory, @"lifecycle-base.json", &error);
	XCTAssertNotNil(baselineExact, @"%@", error);
	NSDictionary *baselineExactRoot = [NSJSONSerialization JSONObjectWithData:baselineExact options:0 error:NULL];
	NSArray<NSDictionary *> *baselineRows = MADOracleExactJSONRows(baselineExactRoot, fields, &error);
	XCTAssertNil(MADOracleFirstDivergence(baselineRows, MADOracleExpectedRows(twinA[@"rows"]), @"rows"),
				 @"baseline exact JSON rows differ");

	// Offline from here on: no provider file exists during presentation and
	// definition edits, undo/redo, save and offline reopen.
	NSString *sourcePath = [directory stringByAppendingPathComponent:@"Lifecycle-source.sqlite"];
	XCTAssertTrue([[NSFileManager defaultManager] removeItemAtPath:sourcePath error:NULL],
				  @"source removed for offline edits");

	// Same-document unsaved presentation edit: taller detail rows -> one row/page.
	[idElement setSizeWidth:50 height:600];
	[amountElement setSizeWidth:110 height:600];
	[document invalidateQueryAndModelCaches];
	NSDictionary *tallRoot = MADOracleExportReportRoot(document, directory, @"tall.report.json", &error);
	XCTAssertNotNil(tallRoot, @"%@", error);
	divergence = MADOracleReportDivergence(tallRoot, expected[@"tall_pages"],
										   expected[@"tall_page_sums"],
										   expected[@"baseline_total"], originalAmounts);
	XCTAssertNil(divergence, @"%@", divergence);
	// Undo the presentation edit (no save, no refresh): bytes equal the baseline.
	[idElement setSizeWidth:50 height:300];
	[amountElement setSizeWidth:110 height:300];
	[document invalidateQueryAndModelCaches];
	NSData *undoReport = MADOracleExportData([MADReportExporterJSONReport class], document, directory,
											 @"undo.report.json", MADReportExportOptionsDeterministic, &error);
	XCTAssertNotNil(undoReport, @"%@", error);
	XCTAssertEqualObjects(undoReport, baselineReportData, @"undo must restore the exact baseline report");
	// Redo the presentation edit and confirm the tall pages return.
	[idElement setSizeWidth:50 height:600];
	[amountElement setSizeWidth:110 height:600];
	[document invalidateQueryAndModelCaches];
	NSDictionary *redoRoot = MADOracleExportReportRoot(document, directory, @"redo.report.json", &error);
	XCTAssertNotNil(redoRoot, @"%@", error);
	divergence = MADOracleReportDivergence(redoRoot, expected[@"tall_pages"],
										   expected[@"tall_page_sums"],
										   expected[@"baseline_total"], originalAmounts);
	XCTAssertNil(divergence, @"%@", divergence);
	[idElement setSizeWidth:50 height:300];
	[amountElement setSizeWidth:110 height:300];

	// Same-document definition edit without saving: descending order and its pages.
	sortGroup.sort = MADSortOrderDecending;
	XCTAssertTrue([context save:&error], @"%@", error);
	[document invalidateQueryAndModelCaches];
	NSDictionary *descRoot = MADOracleExportReportRoot(document, directory, @"desc.report.json", &error);
	XCTAssertNotNil(descRoot, @"%@", error);
	divergence = MADOracleReportDivergence(descRoot, expected[@"desc_pages"],
										   expected[@"desc_page_sums"],
										   expected[@"baseline_total"], originalAmounts);
	XCTAssertNil(divergence, @"%@", divergence);
	// Undo the sort edit -> exact baseline bytes; redo -> descending.
	sortGroup.sort = MADSortOrderAccending;
	XCTAssertTrue([context save:&error], @"%@", error);
	[document invalidateQueryAndModelCaches];
	NSData *undoSort = MADOracleExportData([MADReportExporterJSONReport class], document, directory,
										   @"undo-sort.report.json", MADReportExportOptionsDeterministic, &error);
	XCTAssertNotNil(undoSort, @"%@", error);
	XCTAssertEqualObjects(undoSort, baselineReportData, @"sort undo must restore the exact baseline report");
	sortGroup.sort = MADSortOrderDecending;
	XCTAssertTrue([context save:&error], @"%@", error);
	[document invalidateQueryAndModelCaches];
	NSDictionary *redoSort = MADOracleExportReportRoot(document, directory, @"redo-sort.report.json", &error);
	XCTAssertNotNil(redoSort, @"%@", error);
	divergence = MADOracleReportDivergence(redoSort, expected[@"desc_pages"],
										   expected[@"desc_page_sums"],
										   expected[@"baseline_total"], originalAmounts);
	XCTAssertNil(divergence, @"%@", divergence);

	// Saved replacement: persist the descending definition and reopen offline.
	XCTAssertTrue([document writeToURL:document.fileURL reproducible:NO error:&error], @"%@", error);
	[document.database closeConnection:document.database];
	document = nil;
	MADHeadlessDocument *reopened = [MADHeadlessDocument documentWithContentsOfURL:documentURL error:&error];
	XCTAssertNotNil(reopened, @"%@", error);
	if (reopened == nil) return;
	[reopened resetCache];
	NSData *reopenReportData = MADOracleExportData([MADReportExporterJSONReport class], reopened, directory,
												   @"reopen.report.json",
												   MADReportExportOptionsDeterministic, &error);
	XCTAssertNotNil(reopenReportData, @"%@", error);
	NSDictionary *reopenRoot = [NSJSONSerialization JSONObjectWithData:reopenReportData options:0 error:NULL];
	divergence = MADOracleReportDivergence(reopenRoot, expected[@"desc_pages"],
										   expected[@"desc_page_sums"],
										   expected[@"baseline_total"], originalAmounts);
	XCTAssertNil(divergence, @"offline reopen: %@", divergence);

	// Failed refresh: the source table disappears; the previous verified result
	// stays current and every export remains the previous generation.
	NSURL *sourceURL = [NSURL fileURLWithPath:sourcePath];
	XCTAssertTrue(MADOracleCreateSource(sourceURL, statements), @"original source restored");
	XCTAssertTrue(MADOracleCreateSource(sourceURL, @[ @"DROP TABLE sales;" ]), @"source table dropped");
	MADDataResult *beforeFailure = reopened.currentResult;
	XCTAssertNotNil(beforeFailure);
	NSError *refreshError = nil;
	XCTAssertFalse(MADOracleRefresh(reopened, &refreshError), @"refresh against missing table must fail");
	XCTAssertNotNil(refreshError);
	XCTAssertEqualObjects(reopened.currentResult.identifier, beforeFailure.identifier,
						  @"failed refresh must preserve the previous generation");
	NSData *afterFailure = MADOracleExportData([MADReportExporterJSONReport class], reopened, directory,
											   @"after-failure.report.json",
											   MADReportExportOptionsDeterministic, &error);
	XCTAssertNotNil(afterFailure, @"%@", error);
	XCTAssertEqualObjects(afterFailure, reopenReportData,
						  @"failed refresh must not change the report shown/exported");
	XCTAssertNotNil(reopened.currentResult);
	XCTAssertEqualObjects(reopened.currentResult.identifier, beforeFailure.identifier);

	// Successful retry: new generation reuses the same row ids with new values.
	NSDictionary *gen2Amounts = expected[@"gen2_amounts_by_id"];
	NSMutableArray<NSString *> *gen2Statements = [NSMutableArray arrayWithObject:twins[@"schema"]];
	for (NSString *identifier in @[ @"1", @"2", @"3", @"4" ]) {
		NSString *note = [identifier isEqualToString:@"1"] ? @"NULL" :
			([identifier isEqualToString:@"2"] ? @"''" :
			 ([identifier isEqualToString:@"3"] ? @"'0'" : @"'x'"));
		NSString *grp = [identifier isEqualToString:@"1"] || [identifier isEqualToString:@"2"] ? @"A" : @"B";
		NSString *seq = [NSString stringWithFormat:@"%d", [identifier intValue] * 10];
		[gen2Statements addObject:[NSString stringWithFormat:
			@"INSERT INTO sales VALUES (%@, '%@', %@, '%@', %@);",
			identifier, grp, seq, gen2Amounts[identifier], note]];
	}
	XCTAssertTrue(MADOracleCreateSource(sourceURL, gen2Statements), @"generation 2 source written");
	refreshError = nil;
	XCTAssertTrue(MADOracleRefresh(reopened, &refreshError), @"%@", refreshError);
	MADDataResult *result2 = reopened.currentResult;
	XCTAssertNotNil(result2);
	XCTAssertNotEqualObjects(result2.identifier, beforeFailure.identifier,
							 @"successful retry publishes a new generation");
	NSDictionary *gen2DescRoot = MADOracleExportReportRoot(reopened, directory, @"gen2-desc.report.json", &error);
	XCTAssertNotNil(gen2DescRoot, @"%@", error);
	divergence = MADOracleReportDivergence(gen2DescRoot, expected[@"gen2_desc_pages"],
										   expected[@"gen2_desc_page_sums"],
										   expected[@"gen2_total"], gen2Amounts);
	XCTAssertNil(divergence, @"%@", divergence);

	// Definition swap over the new result (source and generation unchanged):
	// changing only the current definition to ascending re-paginates and reorders.
	RptqStoreContext *context2 = reopened.storeContext;
	RptqDocument *model2 = [RptqDocument newDocumentReadFromManagedObjectContext:context2];
	RptqQuery *query2 = model2.mainQuery;
	RptqQueryGroup *sortGroup2 = query2.sortedQueryGroups.firstObject;
	XCTAssertNotNil(sortGroup2);
	sortGroup2.sort = MADSortOrderAccending;
	XCTAssertTrue([context2 save:&error], @"%@", error);
	[reopened invalidateQueryAndModelCaches];
	NSDictionary *gen2AscRoot = MADOracleExportReportRoot(reopened, directory, @"gen2-asc.report.json", &error);
	XCTAssertNotNil(gen2AscRoot, @"%@", error);
	divergence = MADOracleReportDivergence(gen2AscRoot, expected[@"gen2_asc_pages"],
										   expected[@"gen2_asc_page_sums"],
										   expected[@"gen2_total"], gen2Amounts);
	XCTAssertNil(divergence, @"definition swap: %@", divergence);

	// A reader pinned to generation 2 stays on generation 2 while generation 3 publishes.
	MADReportExportSource *pinnedSource = [MADReportExportSource sourceWithDocument:reopened error:&error];
	XCTAssertNotNil(pinnedSource, @"%@", error);
	XCTAssertEqualObjects(pinnedSource.result.identifier, result2.identifier);
	NSString *idKey = MADOracleLogicalKey(reopened, @"id");
	NSString *amountKey = MADOracleLogicalKey(reopened, @"amount");
	XCTAssertNotNil(idKey); XCTAssertNotNil(amountKey);
	NSMutableDictionary<NSString *, NSString *> *pinnedObserved = [NSMutableDictionary dictionary];
	for (NSDictionary *row in pinnedSource.rowEnumerator) {
		id idValue = row[idKey];
		id amountValue = row[amountKey];
		NSString *identifier = MADOracleCanonicalValue(idValue);
		NSString *amountText = [pinnedSource stringForValue:amountValue columnKey:amountKey];
		if (identifier != nil && amountText != nil) pinnedObserved[identifier] = amountText;
	}
	XCTAssertEqualObjects(pinnedObserved, gen2Amounts, @"pinned reader sees the complete generation 2");

	NSDictionary *gen3Amounts = expected[@"gen3_amounts_by_id"];
	NSMutableArray<NSString *> *gen3Statements = [NSMutableArray arrayWithObject:twins[@"schema"]];
	for (NSString *identifier in @[ @"1", @"2", @"3", @"4" ]) {
		NSString *note = [identifier isEqualToString:@"1"] ? @"NULL" :
			([identifier isEqualToString:@"2"] ? @"''" :
			 ([identifier isEqualToString:@"3"] ? @"'0'" : @"'x'"));
		NSString *grp = [identifier isEqualToString:@"1"] || [identifier isEqualToString:@"2"] ? @"A" : @"B";
		NSString *seq = [NSString stringWithFormat:@"%d", [identifier intValue] * 10];
		[gen3Statements addObject:[NSString stringWithFormat:
			@"INSERT INTO sales VALUES (%@, '%@', %@, '%@', %@);",
			identifier, grp, seq, gen3Amounts[identifier], note]];
	}
	MADOracleCreateSource(sourceURL, @[ @"DROP TABLE sales;" ]);
	XCTAssertTrue(MADOracleCreateSource(sourceURL, gen3Statements), @"generation 3 source written");
	refreshError = nil;
	XCTAssertTrue(MADOracleRefresh(reopened, &refreshError), @"%@", refreshError);
	MADDataResult *result3 = reopened.currentResult;
	XCTAssertNotNil(result3);
	XCTAssertNotEqualObjects(result3.identifier, result2.identifier);
	NSDictionary *gen3Root = MADOracleExportReportRoot(reopened, directory, @"gen3.report.json", &error);
	XCTAssertNotNil(gen3Root, @"%@", error);
	divergence = MADOracleReportDivergence(gen3Root, expected[@"gen3_asc_pages"],
										   expected[@"gen3_asc_page_sums"],
										   expected[@"gen3_total"], gen3Amounts);
	XCTAssertNil(divergence, @"%@", divergence);
	// Exact JSON rows and CSV expose generation 3 values, not generation 2.
	NSData *gen3Exact = MADOracleExportExactJSON(reopened, directory, @"gen3.json", &error);
	XCTAssertNotNil(gen3Exact, @"%@", error);
	NSDictionary *gen3ExactRoot = [NSJSONSerialization JSONObjectWithData:gen3Exact options:0 error:NULL];
	NSArray<NSDictionary *> *gen3Rows = MADOracleExactJSONRows(gen3ExactRoot, fields, &error);
	XCTAssertNotNil(gen3Rows, @"%@", error);
	XCTAssertEqual(gen3Rows.count, (NSUInteger)4);
	for (NSDictionary *row in gen3Rows) {
		XCTAssertEqualObjects(row[@"amount"], gen3Amounts[row[@"id"]], @"exact JSON id %@", row[@"id"]);
	}
	NSData *gen3CSV = MADOracleExportData([MADReportExporterCSV class], reopened, directory, @"gen3.csv",
										  MADReportExportOptionsNone, &error);
	XCTAssertNotNil(gen3CSV, @"%@", error);
	NSArray<NSDictionary *> *gen3CSVRows = MADOracleCSVFieldRows(gen3CSV, gen3ExactRoot, fields, &error);
	XCTAssertNotNil(gen3CSVRows, @"%@", error);
	XCTAssertEqual(gen3CSVRows.count, (NSUInteger)4);
	for (NSDictionary *row in gen3CSVRows) {
		XCTAssertEqualObjects(row[@"amount"], gen3Amounts[row[@"id"]], @"CSV id %@", row[@"id"]);
	}
	// The pinned reader is still generation 2 after generation 3 published.
	NSMutableDictionary<NSString *, NSString *> *pinnedAgain = [NSMutableDictionary dictionary];
	for (NSDictionary *row in pinnedSource.rowEnumerator) {
		NSString *identifier = MADOracleCanonicalValue(row[idKey]);
		NSString *amountText = [pinnedSource stringForValue:row[amountKey] columnKey:amountKey];
		if (identifier != nil && amountText != nil) pinnedAgain[identifier] = amountText;
	}
	XCTAssertEqualObjects(pinnedAgain, gen2Amounts, @"pinned reader must not mix in generation 3 rows");
	MADReportExportSource *freshSource = [MADReportExportSource sourceWithDocument:reopened error:&error];
	XCTAssertNotNil(freshSource, @"%@", error);
	NSMutableDictionary<NSString *, NSString *> *freshObserved = [NSMutableDictionary dictionary];
	for (NSDictionary *row in freshSource.rowEnumerator) {
		NSString *identifier = MADOracleCanonicalValue(row[idKey]);
		NSString *amountText = [freshSource stringForValue:row[amountKey] columnKey:amountKey];
		if (identifier != nil && amountText != nil) freshObserved[identifier] = amountText;
	}
	XCTAssertEqualObjects(freshObserved, gen3Amounts, @"a fresh reader sees generation 3");

	// A render pinned to generation 2 shows old values; unpinned shows generation 3.
	[reopened pinRenderResult:result2];
	XCTAssertTrue([MADReportPageBuilder prepareDocumentForRender:reopened error:&error], @"%@", error);
	MADReportPageBuilder *pinnedBuilder = [[MADReportPageBuilder alloc] initWithDataSource:reopened];
	CGRect trim = [MADReportPageBuilder pageTrimBoxForDocument:reopened];
	NSMutableArray<NSString *> *pinnedTexts = [NSMutableArray array];
	for (NSUInteger page = 0; page < reopened.reportFormatter.numberOfPages; page++) {
		for (MADReportLineRepresentation *line in MADOraclePageLines(pinnedBuilder, page, trim, &error)) {
			NSString *text = line.text;
			if (text != nil) [pinnedTexts addObject:text];
		}
	}
	XCTAssertNil(error, @"%@", error);
	for (NSString *amount in gen2Amounts.allValues) {
		XCTAssertTrue([pinnedTexts containsObject:amount], @"pinned render missing gen2 amount %@", amount);
	}
	XCTAssertTrue([pinnedTexts containsObject:expected[@"gen2_total"]], @"pinned render missing gen2 total");
	[reopened unpinRenderResult];
	XCTAssertTrue([MADReportPageBuilder prepareDocumentForRender:reopened error:&error], @"%@", error);
	MADReportPageBuilder *freshBuilder = [[MADReportPageBuilder alloc] initWithDataSource:reopened];
	NSMutableArray<NSString *> *freshTexts = [NSMutableArray array];
	for (NSUInteger page = 0; page < reopened.reportFormatter.numberOfPages; page++) {
		for (MADReportLineRepresentation *line in MADOraclePageLines(freshBuilder, page, trim, &error)) {
			NSString *text = line.text;
			if (text != nil) [freshTexts addObject:text];
		}
	}
	XCTAssertNil(error, @"%@", error);
	for (NSString *amount in gen3Amounts.allValues) {
		XCTAssertTrue([freshTexts containsObject:amount], @"unpinned render missing gen3 amount %@", amount);
	}
	XCTAssertTrue([freshTexts containsObject:expected[@"gen3_total"]], @"unpinned render missing gen3 total");

	// Cancellation preserves an existing destination; retry exports the correct generation.
	NSURL *cancelURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"cancelled.report.json"]];
	NSData *sentinel = [@"prior destination bytes" dataUsingEncoding:NSUTF8StringEncoding];
	XCTAssertTrue([sentinel writeToURL:cancelURL atomically:YES], @"sentinel written");
	MADReportExportCancellation *cancellation = [[MADReportExportCancellation alloc] init];
	[cancellation cancel];
	[MADReportExportCancellation pushCurrentCancellation:cancellation];
	NSError *cancelError = nil;
	BOOL cancelled = [[[MADReportExporterJSONReport alloc] init] exportDocument:reopened
																		 toURL:cancelURL
																	   options:MADReportExportOptionsDeterministic
																		 error:&cancelError];
	[MADReportExportCancellation popCurrentCancellation];
	XCTAssertFalse(cancelled, @"cancelled export must fail");
	XCTAssertEqual(cancelError.code, MADReportExportErrorCancelled);
	XCTAssertEqualObjects([NSData dataWithContentsOfURL:cancelURL], sentinel,
						  @"cancelled export must not alter the destination");
	NSDictionary *retryRoot = MADOracleExportReportRoot(reopened, directory, @"retry.report.json", &error);
	XCTAssertNotNil(retryRoot, @"%@", error);
	divergence = MADOracleReportDivergence(retryRoot, expected[@"gen3_asc_pages"],
										   expected[@"gen3_asc_page_sums"],
										   expected[@"gen3_total"], gen3Amounts);
	XCTAssertNil(divergence, @"retry after cancellation: %@", divergence);
}

- (void)testRenderedHeadersFootersRepeatedDetailsNestedGroupsMatchOracle {
	NSDictionary *fixtures = MADOracleFixtures();
	NSDictionary *expectations = MADOracleExpectations();
	NSDictionary *fixture = fixtures[@"grouped"];
	NSDictionary *expected = expectations[@"rendered_groups"];
	XCTAssertNotNil(fixture); XCTAssertNotNil(expected);
	NSString *directory = MADOracleNewDirectory();
	NSURL *documentURL = nil;
	NSError *error = nil;
	NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject:fixture[@"schema"]];
	[statements addObjectsFromArray:fixture[@"rows"]];
	NSArray<NSString *> *fields = @[ @"id", @"grp", @"sub", @"seq", @"units", @"amount", @"note" ];
	MADHeadlessDocument *document = MADOracleOpenDocument(directory, @"RenderedGroups.mad", @"facts", fields,
														 statements, &documentURL, &error);
	XCTAssertNotNil(document, @"%@", error);
	if (document == nil) return;
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *grpField = MADOracleFieldNamed(query, @"grp");
	RptqQueryField *subField = MADOracleFieldNamed(query, @"sub");
	RptqQueryField *seqField = MADOracleFieldNamed(query, @"seq");
	RptqQueryField *idField = MADOracleFieldNamed(query, @"id");
	RptqQueryField *unitsField = MADOracleFieldNamed(query, @"units");
	RptqQueryField *amountField = MADOracleFieldNamed(query, @"amount");
	RptqQueryField *noteField = MADOracleFieldNamed(query, @"note");
	RptqQueryGroup *grpGroup = MADOracleAddSortGroup(context, query, grpField, YES);
	RptqQueryGroup *subGroup = MADOracleAddSortGroup(context, query, subField, YES);
	MADOracleAddSortGroup(context, query, seqField, YES);

	RptqDocumentSection *detail = model.hasDetailSection;
	MADOracleAddStaticLabel(context, detail, @"D", 4, 2, 20, 36);
	MADOracleAddDetailField(context, detail, idField, 30, 40, 36);
	MADOracleAddDetailField(context, detail, amountField, 80, 70, 36);
	MADOracleAddDetailField(context, detail, amountField, 160, 70, 36);

	RptqDocumentSection *topHeader = MADOracleAddBand(context, grpGroup, MADDocumentSectionTypeGroupHeader);
	RptqDocumentSection *topFooter = MADOracleAddBand(context, grpGroup, MADDocumentSectionTypeGroupFooter);
	RptqDocumentSection *subHeader = MADOracleAddBand(context, subGroup, MADDocumentSectionTypeGroupHeader);
	RptqDocumentSection *subFooter = MADOracleAddBand(context, subGroup, MADDocumentSectionTypeGroupFooter);
	MADOracleAddGroupKey(context, topHeader, 0, 4, 2, 60);
	MADOracleAddStaticLabel(context, topHeader, @"GH1", 70, 2, 60, 18);
	MADOracleAddAggregate(context, topFooter, amountField, MTAggregateFunctionTypeSum, MTAggregateGroupByTypeSection, 0, 4, 2, 110);
	MADOracleAddAggregate(context, topFooter, unitsField, MTAggregateFunctionTypeSum, MTAggregateGroupByTypeSection, 0, 120, 2, 90);
	MADOracleAddAggregate(context, topFooter, noteField, MTAggregateFunctionTypeCount, MTAggregateGroupByTypeSection, 0, 215, 2, 90);
	MADOracleAddStaticLabel(context, topFooter, @"GF1", 310, 2, 60, 18);
	MADOracleAddGroupKey(context, subHeader, 1, 4, 2, 60);
	MADOracleAddStaticLabel(context, subHeader, @"GH2", 70, 2, 60, 18);
	MADOracleAddAggregate(context, subFooter, amountField, MTAggregateFunctionTypeSum, MTAggregateGroupByTypeSection, 1, 4, 2, 110);
	MADOracleAddAggregate(context, subFooter, unitsField, MTAggregateFunctionTypeSum, MTAggregateGroupByTypeSection, 1, 120, 2, 90);
	MADOracleAddAggregate(context, subFooter, noteField, MTAggregateFunctionTypeCount, MTAggregateGroupByTypeSection, 1, 215, 2, 90);
	MADOracleAddStaticLabel(context, subFooter, @"GF2", 310, 2, 60, 18);

	MADOracleAddStaticLabel(context, model.hasReportHeaderSection, @"RHDR", 4, 2, 80, 18);
	MADOracleAddStaticLabel(context, model.hasPageHeaderSection, @"PHDR", 4, 2, 80, 18);
	MADOracleAddStaticLabel(context, model.hasPageFooterSection, @"PFTR", 4, 2, 50, 18);
	MADOracleAddAggregate(context, model.hasPageFooterSection, amountField, MTAggregateFunctionTypeSum, MTAggregateGroupByTypePage, 0, 60, 2, 120);
	MADOracleAddAggregate(context, model.hasPageFooterSection, unitsField, MTAggregateFunctionTypeSum, MTAggregateGroupByTypePage, 0, 185, 2, 80);
	MADOracleAddAggregate(context, model.hasPageFooterSection, noteField, MTAggregateFunctionTypeCount, MTAggregateGroupByTypePage, 0, 270, 2, 80);
	MADOracleAddStaticLabel(context, model.hasReportFooterSection, @"RFTR", 4, 2, 50, 18);
	MADOracleAddAggregate(context, model.hasReportFooterSection, amountField, MTAggregateFunctionTypeSum, MTAggregateGroupByTypeReport, 0, 60, 2, 120);
	MADOracleAddAggregate(context, model.hasReportFooterSection, unitsField, MTAggregateFunctionTypeSum, MTAggregateGroupByTypeReport, 0, 185, 2, 80);
	MADOracleAddAggregate(context, model.hasReportFooterSection, noteField, MTAggregateFunctionTypeCount, MTAggregateGroupByTypeReport, 0, 270, 2, 80);
	XCTAssertTrue(MADOracleFinalizeDocument(document, &error), @"%@", error);

	NSDictionary *reportRoot = MADOracleExportReportRoot(document, directory, @"rendered.report.json", &error);
	XCTAssertNotNil(reportRoot, @"%@", error);
	if (reportRoot == nil) return;
	NSArray *pages = reportRoot[@"report"][@"pages"];
	XCTAssertGreaterThan(pages.count, (NSUInteger)0);

	// Detail rows: every fixture row once, in sequence order within groups, with
	// the repeated placement showing the same exact value twice.
	NSArray<NSDictionary *> *bodyRows = MADOracleBodyRows(reportRoot);
	XCTAssertEqual(bodyRows.count, (NSUInteger)9);
	NSDictionary *detailCells = expected[@"detail_cells_by_id"];
	NSMutableDictionary<NSString *, NSNumber *> *seenIDs = [NSMutableDictionary dictionary];
	for (NSDictionary *row in bodyRows) {
		NSArray<NSString *> *cells = row[@"cells"];
		XCTAssertEqual(cells.count, (NSUInteger)4, @"row %@", row);
		if (cells.count != 4) continue;
		NSArray<NSString *> *want = detailCells[cells[1]];
		XCTAssertNotNil(want, @"unexpected detail id %@", cells[1]);
		XCTAssertEqualObjects(cells, want, @"detail cell mismatch for id %@", cells[1]);
		seenIDs[cells[1]] = @([seenIDs[cells[1]] integerValue] + 1);
	}
	XCTAssertEqual(seenIDs.count, (NSUInteger)9, @"each fixture detail id appears once: %@", seenIDs);
	for (NSNumber *count in seenIDs.allValues) XCTAssertEqualObjects(count, @1);

	// Report/page furniture appears exactly where expected.
	NSArray<NSDictionary *> *lines = MADOracleAllLines(reportRoot);
	NSArray<NSDictionary *> *reportHeader = nil;
	NSMutableArray<NSDictionary *> *pageHeaders = [NSMutableArray array];
	NSMutableArray<NSDictionary *> *pageFooters = [NSMutableArray array];
	NSMutableArray<NSDictionary *> *reportFooters = [NSMutableArray array];
	for (NSDictionary *line in lines) {
		if ([line[@"sectionType"] isEqualToString:@"ReportHeader"]) {
			if (reportHeader == nil) reportHeader = @[ line ]; else XCTFail(@"duplicate report header");
		} else if ([line[@"sectionType"] isEqualToString:@"PageHeader"]) {
			[pageHeaders addObject:line];
		} else if ([line[@"sectionType"] isEqualToString:@"PageFooter"]) {
			[pageFooters addObject:line];
		} else if ([line[@"sectionType"] isEqualToString:@"ReportFooter"]) {
			[reportFooters addObject:line];
		}
	}
	XCTAssertEqualObjects(reportHeader.firstObject[@"text"], @"RHDR");
	XCTAssertEqualObjects(reportHeader.firstObject[@"page"], @0);
	XCTAssertEqual(pageHeaders.count, pages.count);
	for (NSDictionary *line in pageHeaders) XCTAssertEqualObjects(line[@"text"], @"PHDR");
	XCTAssertEqual(reportFooters.count, (NSUInteger)4);
	XCTAssertEqualObjects(reportFooters.firstObject[@"text"], @"RFTR");
	XCTAssertEqualObjects(reportFooters.firstObject[@"page"], @(pages.count - 1));
	NSMutableArray<NSString *> *reportAggregates = [NSMutableArray array];
	for (NSDictionary *line in reportFooters) {
		if ([line[@"kind"] isEqualToString:@"Aggregate"]) [reportAggregates addObject:line[@"text"]];
	}
	NSDictionary *wantReport = expected[@"report"];
	XCTAssertEqualObjects(reportAggregates, (@[ wantReport[@"sum_amount"], wantReport[@"sum_units"], wantReport[@"count_note"] ]));

	// Page footers: every page has PFTR and totals computed independently from
	// the fixture rows belonging to that page.
	NSDictionary *sourceRows = expected[@"source_rows"];
	NSMutableArray<NSMutableArray<NSString *> *> *bodyPages = [NSMutableArray array];
	for (NSUInteger i = 0; i < pages.count; i++) [bodyPages addObject:[NSMutableArray array]];
	for (NSDictionary *bodyRow in bodyRows) {
		NSArray<NSString *> *cells = bodyRow[@"cells"];
		NSUInteger page = [bodyRow[@"page"] unsignedIntegerValue];
		if (page < bodyPages.count && cells.count > 1) [bodyPages[page] addObject:cells[1]];
	}
	XCTAssertEqual(pageFooters.count, pages.count * 4);
	for (NSUInteger pageIndex = 0; pageIndex < pages.count; pageIndex++) {
		NSArray<NSDictionary *> *pageLines = [pageFooters filteredArrayUsingPredicate:
			[NSPredicate predicateWithFormat:@"page == %@", @(pageIndex)]];
		XCTAssertEqual(pageLines.count, (NSUInteger)4, @"page %lu footer lines", (unsigned long)pageIndex);
		XCTAssertEqualObjects(pageLines.firstObject[@"text"], @"PFTR");
		NSMutableArray<NSString *> *aggregateTexts = [NSMutableArray array];
		for (NSUInteger i = 1; i < pageLines.count; i++) [aggregateTexts addObject:pageLines[i][@"text"]];
		long long amountSum = 0;
		long long unitsSum = 0;
		BOOL anyAmount = NO, anyUnits = NO;
		NSUInteger noteCount = 0;
		for (NSString *identifier in bodyPages[pageIndex]) {
			NSDictionary *source = sourceRows[identifier];
			XCTAssertNotNil(source, @"source row %@", identifier);
			if (![source[@"amount_scaled_1e4"] isKindOfClass:[NSNull class]]) {
				amountSum += [source[@"amount_scaled_1e4"] longLongValue];
				anyAmount = YES;
			}
			if (![source[@"units"] isKindOfClass:[NSNull class]]) {
				unitsSum += [source[@"units"] longLongValue];
				anyUnits = YES;
			}
			if ([source[@"note_present"] boolValue]) noteCount++;
		}
		NSString *wantAmount = anyAmount ? MADOracleFormatScaled4(@(amountSum)) : @"";
		NSString *wantUnits = anyUnits ? [NSString stringWithFormat:@"%lld", unitsSum] : @"";
		NSString *wantCount = [NSString stringWithFormat:@"%lu", (unsigned long)noteCount];
		XCTAssertEqualObjects(aggregateTexts, (@[ wantAmount, wantUnits, wantCount ]),
							  @"page %lu independent footer totals", (unsigned long)pageIndex);
	}

	// Group headers/footers: levels, static labels, and independent totals.
	NSArray<NSDictionary *> *sections = MADOracleReportSections(reportRoot);
	NSMutableDictionary<NSNumber *, NSString *> *levelKeys = [NSMutableDictionary dictionary];
	NSMutableArray<NSDictionary *> *topFooters = [NSMutableArray array];
	NSMutableArray<NSDictionary *> *subFooters = [NSMutableArray array];
	NSUInteger topHeaders = 0, subHeaders = 0;
	for (NSDictionary *section in sections) {
		NSString *type = section[@"type"];
		if (![type isEqualToString:@"GroupHeader"] && ![type isEqualToString:@"GroupFooter"]) continue;
		NSNumber *levelNumber = section[@"groupLevel"];
		XCTAssertTrue([levelNumber isKindOfClass:[NSNumber class]], @"group level missing");
		NSUInteger level = [levelNumber unsignedIntegerValue];
		NSArray<NSDictionary *> *sectionLines = section[@"lines"];
		NSMutableArray<NSString *> *statics = [NSMutableArray array];
		NSMutableArray<NSString *> *aggregates = [NSMutableArray array];
		NSMutableArray<NSString *> *keys = [NSMutableArray array];
		for (NSDictionary *line in sectionLines) {
			if ([line[@"kind"] isEqualToString:@"LabelStatic"]) [statics addObject:line[@"text"]];
			else if ([line[@"kind"] isEqualToString:@"Aggregate"]) [aggregates addObject:line[@"text"]];
			else if ([line[@"kind"] isEqualToString:@"GroupKey"]) [keys addObject:line[@"text"]];
		}
		if ([type isEqualToString:@"GroupHeader"]) {
			MADOracleRemoveKeysFromLevel(levelKeys, level);
			NSString *keyText = keys.firstObject ?: @"";
			levelKeys[levelNumber] = keyText;
			if (level == 0) {
				topHeaders++;
				XCTAssertEqualObjects(statics, @[ @"GH1" ]);
				XCTAssertEqual(keys.count, (NSUInteger)1);
			} else if (level == 1) {
				subHeaders++;
				XCTAssertEqualObjects(statics, @[ @"GH2" ]);
				XCTAssertEqual(keys.count, (NSUInteger)1);
			} else XCTFail(@"unexpected group level %lu", (unsigned long)level);
		} else {
			if (level == 0) {
				XCTAssertEqualObjects(statics, @[ @"GF1" ]);
				[topFooters addObject:@{ @"key": levelKeys[@0] ?: @"", @"values": aggregates }];
			} else if (level == 1) {
				XCTAssertEqualObjects(statics, @[ @"GF2" ]);
				NSString *parentKey = levelKeys[@0] ?: @"";
				NSString *subKey = levelKeys[@1] ?: @"";
				[subFooters addObject:@{ @"path": [NSString stringWithFormat:@"%@/%@", parentKey, subKey],
										 @"values": aggregates }];
			} else XCTFail(@"unexpected group level %lu", (unsigned long)level);
		}
	}
	NSDictionary *expectedTop = expected[@"top"];
	XCTAssertEqual(topHeaders, (NSUInteger)4);
	XCTAssertEqual(topFooters.count, (NSUInteger)4);
	BOOL sawEmpty = NO, sawNull = NO;
	for (NSDictionary *footer in topFooters) {
		NSString *key = footer[@"key"];
		NSArray<NSString *> *values = footer[@"values"];
		NSDictionary *want = nil;
		if ([key caseInsensitiveCompare:@"A"] == NSOrderedSame) want = expectedTop[@"A"];
		else if ([key caseInsensitiveCompare:@"B"] == NSOrderedSame) want = expectedTop[@"B"];
		else if (key.length == 0) {
			NSDictionary *empty = expectedTop[@"empty"];
			NSDictionary *nullValue = expectedTop[@"null"];
			NSArray *emptyValues = @[ empty[@"sum_amount"], empty[@"sum_units"], empty[@"count_note"] ];
			NSArray *nullValues = @[ nullValue[@"sum_amount"], nullValue[@"sum_units"], nullValue[@"count_note"] ];
			if ([values isEqual:emptyValues]) { sawEmpty = YES; want = empty; }
			else if ([values isEqual:nullValues]) { sawNull = YES; want = nullValue; }
		}
		XCTAssertNotNil(want, @"unexpected top-level group key '%@' values %@", key, values);
		if (want != nil) {
			XCTAssertEqualObjects(values, (@[ want[@"sum_amount"], want[@"sum_units"], want[@"count_note"] ]),
								  @"top-level group '%@' totals", key);
		}
	}
	XCTAssertTrue(sawEmpty && sawNull, @"empty-string and SQL NULL groups remain distinct bands");

	NSDictionary *expectedSub = expected[@"sub"];
	XCTAssertEqual(subHeaders, (NSUInteger)5);
	XCTAssertEqual(subFooters.count, (NSUInteger)5);
	NSMutableArray<NSArray<NSString *> *> *expectedSubValues = [NSMutableArray array];
	for (NSDictionary *want in expectedSub.allValues) {
		[expectedSubValues addObject:@[ want[@"sum_amount"], want[@"sum_units"], want[@"count_note"] ]];
	}
	NSMutableArray<NSArray<NSString *> *> *observedSubValues = [NSMutableArray array];
	for (NSDictionary *footer in subFooters) {
		NSArray<NSString *> *values = footer[@"values"];
		[observedSubValues addObject:values];
		NSString *path = footer[@"path"];
		NSDictionary *want = expectedSub[path];
		if (want == nil) {
			// Empty-string and NULL parent keys both render blank; distinguish
			// those two sub-groups by their exact independent totals.
			for (NSString *candidate in @[ @"empty/x", @"null/x" ]) {
				NSDictionary *possible = expectedSub[candidate];
				if ([values isEqual:@[ possible[@"sum_amount"], possible[@"sum_units"], possible[@"count_note"] ]]) {
					want = possible;
					break;
				}
			}
		}
		XCTAssertNotNil(want, @"unexpected subgroup path '%@' values %@", path, values);
		if (want != nil) {
			XCTAssertEqualObjects(values, (@[ want[@"sum_amount"], want[@"sum_units"], want[@"count_note"] ]),
								  @"subgroup '%@' totals", path);
		}
	}
	// Every expected subgroup total appears exactly once.
	for (NSArray<NSString *> *want in expectedSubValues) {
		NSUInteger occurrences = 0;
		for (NSArray<NSString *> *observed in observedSubValues) {
			if ([observed isEqual:want]) occurrences++;
		}
		XCTAssertEqual(occurrences, (NSUInteger)1, @"expected subgroup total %@ must occur once", want);
	}
}


- (void)testCurrencyLocaleFormattingIsPerPlacementAndKeepsExactValues {
	NSDictionary *fixtures = MADOracleFixtures();
	NSDictionary *expectations = MADOracleExpectations();
	NSDictionary *fixture = fixtures[@"currency"];
	NSDictionary *expected = expectations[@"currency"];
	XCTAssertNotNil(fixture); XCTAssertNotNil(expected);
	NSString *directory = MADOracleNewDirectory();
	NSURL *documentURL = nil;
	NSError *error = nil;
	NSArray<NSString *> *fields = @[ @"id", @"amount" ];
	NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject:fixture[@"schema"]];
	[statements addObjectsFromArray:fixture[@"rows"]];
	MADHeadlessDocument *document = MADOracleOpenDocument(directory, @"Currency.mad", @"money", fields,
														 statements, &documentURL, &error);
	XCTAssertNotNil(document, @"%@", error);
	if (document == nil) return;
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext:context];
	RptqQuery *query = model.mainQuery;
	RptqQueryField *amountField = MADOracleFieldNamed(query, @"amount");
	MADOracleAddDetailField(context, model.hasDetailSection, MADOracleFieldNamed(query, @"id"), 4, 30, 300);
	RptqDocumentElementLabelDataField *plain =
		MADOracleAddDetailField(context, model.hasDetailSection, amountField, 40, 100, 300);
	RptqDocumentElementLabelDataField *us =
		MADOracleAddDetailField(context, model.hasDetailSection, amountField, 150, 120, 300);
	us.numericFormat.enabled = YES;
	us.numericFormat.decimalCount = 2;
	us.numericFormat.locale = [NSLocale localeWithLocaleIdentifier:@"en_US"];
	RptqDocumentElementLabelDataField *de =
		MADOracleAddDetailField(context, model.hasDetailSection, amountField, 280, 120, 300);
	de.numericFormat.enabled = YES;
	de.numericFormat.decimalCount = 2;
	de.numericFormat.locale = [NSLocale localeWithLocaleIdentifier:@"de_DE"];
	XCTAssertNotNil(plain);
	XCTAssertTrue(MADOracleFinalizeDocument(document, &error), @"%@", error);

	NSData *exactJSON = MADOracleExportExactJSON(document, directory, @"currency.json", &error);
	XCTAssertNotNil(exactJSON, @"%@", error);
	NSDictionary *exactRoot = [NSJSONSerialization JSONObjectWithData:exactJSON options:0 error:NULL];
	NSArray<NSDictionary *> *rows = MADOracleExactJSONRows(exactRoot, fields, &error);
	XCTAssertNotNil(rows, @"%@", error);
	XCTAssertEqual(rows.count, (NSUInteger)1);
	XCTAssertEqualObjects(rows[0][@"amount"], expected[@"exact_amount"],
						  @"formatting must not change the underlying exact value");

	NSDictionary *reportRoot = MADOracleExportReportRoot(document, directory, @"currency.report.json", &error);
	XCTAssertNotNil(reportRoot, @"%@", error);
	NSArray<NSDictionary *> *bodyRows = MADOracleBodyRows(reportRoot);
	XCTAssertEqual(bodyRows.count, (NSUInteger)1);
	if (bodyRows.count != 1) return;
	NSArray<NSString *> *cells = bodyRows[0][@"cells"];
	XCTAssertEqual(cells.count, (NSUInteger)4);
	if (cells.count != 4) return;
	for (NSString *token in expected[@"plain_contains"]) {
		XCTAssertTrue([cells[1] containsString:token], @"plain placement '%@'", cells[1]);
	}
	for (NSString *token in expected[@"en_US_contains"]) {
		XCTAssertTrue([cells[2] containsString:token], @"en_US placement '%@' lacks %@", cells[2], token);
	}
	for (NSString *token in expected[@"de_DE_contains"]) {
		XCTAssertTrue([cells[3] containsString:token], @"de_DE placement '%@' lacks %@", cells[3], token);
	}
	XCTAssertNotEqualObjects(cells[2], cells[3], @"per-placement locales format differently");
	XCTAssertNotEqualObjects(cells[1], cells[2], @"currency placement differs from plain placement");
}

- (void)testRevisionFiveMADQLParametersRenderingAndOfflineReopenMatchOracle {
	NSDictionary *fixtures = MADOracleFixtures();
	NSDictionary *expectations = MADOracleExpectations();
	NSDictionary *fixture = fixtures[@"page_aggregates"];
	NSDictionary *expected = expectations[@"madql"];
	NSString *programText = fixtures[@"madql"][@"program"];
	XCTAssertNotNil(fixture); XCTAssertNotNil(expected); XCTAssertNotNil(programText);
	NSString *directory = MADOracleNewDirectory();
	NSURL *sourceURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"madql-source.sqlite"]];
	NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject:fixture[@"schema"]];
	[statements addObjectsFromArray:fixture[@"rows"]];
	XCTAssertTrue(MADOracleCreateSource(sourceURL, statements), @"MADQL source written");
	MADQLSourceSchemaField *idField = [[MADQLSourceSchemaField alloc] init];
	idField.name = @"id"; idField.typeName = @"Integer"; idField.primaryKey = YES;
	MADQLSourceSchemaField *seqField = [[MADQLSourceSchemaField alloc] init];
	seqField.name = @"seq"; seqField.typeName = @"Integer";
	MADQLSourceSchemaField *unitsField = [[MADQLSourceSchemaField alloc] init];
	unitsField.name = @"units"; unitsField.typeName = @"Integer";
	MADQLSourceSchemaField *amountField = [[MADQLSourceSchemaField alloc] init];
	amountField.name = @"amount"; amountField.typeName = @"Decimal"; amountField.scale = 4;
	MADQLSourceSchemaField *noteField = [[MADQLSourceSchemaField alloc] init];
	noteField.name = @"note"; noteField.typeName = @"String";
	MADQLSourceSchemaTable *table = [[MADQLSourceSchemaTable alloc] init];
	table.nameComponents = @[ @"paged" ];
	table.fields = @[ idField, seqField, unitsField, amountField, noteField ];
	MADQLSourceSchema *schema = [[MADQLSourceSchema alloc] init];
	schema.tables = @[ table ];
	MADQLSourceDescriptor *descriptor = [[MADQLSourceDescriptor alloc] initWithLogicalName:@"alpha"
																				driverToken:@"sqlite3"
																					   host:nil
																					   port:0
																				   database:nil
																				   instance:nil
																				   filePath:sourceURL.path];
	NSDictionary<NSString *, MADQLSourceDescriptor *> *descriptors = @{ @"alpha": descriptor };
	NSDictionary<NSString *, MADQLSourceSchema *> *schemas = @{ @"alpha": schema };
	MADQLTableInfo *tableInfo = [[MADQLTableInfo alloc] initWithName:@"paged" fields:@[
		[[MADQLFieldInfo alloc] initWithName:@"id" typeName:@"Integer" kind:MADQueryValueKindForTypeName(@"Integer")],
		[[MADQLFieldInfo alloc] initWithName:@"seq" typeName:@"Integer" kind:MADQueryValueKindForTypeName(@"Integer")],
		[[MADQLFieldInfo alloc] initWithName:@"units" typeName:@"Integer" kind:MADQueryValueKindForTypeName(@"Integer")],
		[[MADQLFieldInfo alloc] initWithName:@"amount" typeName:@"Decimal(38,4)" kind:MADQueryValueKindForTypeName(@"Decimal")],
		[[MADQLFieldInfo alloc] initWithName:@"note" typeName:@"String" kind:MADQueryValueKindForTypeName(@"String")],
	]];
	MADOracleCatalog *catalog = [[MADOracleCatalog alloc] initWithTable:tableInfo];
	MADQLStatementParseResult *structure = MADQLParseStatement(programText);
	XCTAssertTrue(structure.succeeded && structure.statement != nil);
	MADQLStatementParseResult *bindingParse = MADQLParseStatement(programText);
	XCTAssertTrue(bindingParse.succeeded && bindingParse.statement != nil);
	MADQLBoundStatement *bound = [MADQLBinder bindStatement:bindingParse.statement
												  bindings:descriptors
												   catalog:catalog];
	XCTAssertTrue(bound.succeeded);
	NSURL *documentURL = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"MadqlOracle.mad"]];
	NSError *error = nil;
	MADHeadlessDocument *document = [MADQLDocumentAuthoring createDocumentAtURL:documentURL
																		program:structure.statement
																boundStatement:bound
																  descriptors:descriptors
																	  schemas:schemas
																		error:&error];
	XCTAssertNotNil(document, @"%@", error);
	if (document == nil) return;
	MADOracleQLProvider *provider = [[MADOracleQLProvider alloc] init];
	NSArray<NSString *> *fields = @[ @"id", @"amount", @"note" ];
	MADDataResult *previous = nil;
	for (NSString *label in @[ @"min103", @"min101", @"min103" ]) {
		NSDictionary *expectedCase = expected[label];
		NSDictionary *parameter = [label isEqualToString:@"min103"] ? @{ @"minId": @103 } : @{ @"minId": @101 };
		error = nil;
		BOOL refreshed = [MADQLDocumentRefresh refreshDocument:document
													documentURL:documentURL
													descriptors:descriptors
													   provider:provider
												parameterValues:parameter
											   executionOptions:nil
														traceOut:NULL
														   error:&error];
		XCTAssertTrue(refreshed, @"%@: %@", label, error);
		MADDataResult *result = document.currentResult;
		XCTAssertNotNil(result);
		if (previous != nil && ![label isEqualToString:@"min103"]) {
			XCTAssertNotEqualObjects(result.identifier, previous.identifier,
									 @"a different parameter binding publishes a new result");
		}
		if (previous != nil && [label isEqualToString:@"min103"]) {
			XCTAssertNotEqualObjects(result.identifier, previous.identifier,
									 @"changing the parameter back publishes a new result");
		}
		previous = result;
		NSData *exactJSON = MADOracleExportData([MADReportExporterJSON class], document, directory,
												[NSString stringWithFormat:@"madql-%@.json", label],
												MADReportExportOptionsExactValues, &error);
		XCTAssertNotNil(exactJSON, @"%@", error);
		NSDictionary *root = [NSJSONSerialization JSONObjectWithData:exactJSON options:0 error:NULL];
		NSArray<NSDictionary *> *rows = MADOracleExactJSONRows(root, fields, &error);
		XCTAssertNotNil(rows, @"%@", error);
		XCTAssertNil(MADOracleFirstDivergence(rows, MADOracleExpectedRows(expectedCase[@"rows"]), @"rows"),
					 @"%@ exact rows differ", label);
		NSDictionary *reportRoot = MADOracleExportReportRoot(document, directory,
															 [NSString stringWithFormat:@"madql-%@.report.json", label],
															 &error);
		XCTAssertNotNil(reportRoot, @"%@", error);
		NSArray<NSDictionary *> *bodyRows = MADOracleBodyRows(reportRoot);
		XCTAssertEqual(bodyRows.count, ((NSArray *)expectedCase[@"rows"]).count, @"%@ rendered row count", label);
		NSMutableArray<NSString *> *renderedIDs = [NSMutableArray array];
		for (NSUInteger i = 0; i < bodyRows.count; i++) {
			NSArray<NSString *> *cells = bodyRows[i][@"cells"];
			NSDictionary *wantRow = expectedCase[@"rows"][i];
			NSArray<NSString *> *wantCells = @[
				wantRow[@"id"],
				(wantRow[@"amount"] == [NSNull null] || wantRow[@"amount"] == nil) ? @"" : wantRow[@"amount"],
				(wantRow[@"note"] == [NSNull null] || wantRow[@"note"] == nil) ? @"" : wantRow[@"note"]
			];
			XCTAssertEqualObjects(cells, wantCells, @"%@ rendered row %lu", label, (unsigned long)i);
			if (cells.count > 0) [renderedIDs addObject:cells[0]];
		}
		for (NSString *absent in expectedCase[@"absent_ids"]) {
			XCTAssertFalse([renderedIDs containsObject:absent], @"%@ must not render excluded id %@", label, absent);
		}
	}
	// Persist, remove the provider file and reopen offline: last binding (min103)
	// still exports and renders its coherent result.
	XCTAssertTrue([document writeToURL:documentURL reproducible:NO error:&error], @"%@", error);
	XCTAssertTrue([[NSFileManager defaultManager] removeItemAtURL:sourceURL error:NULL],
				  @"source removed for MADQL offline reopen");
	MADHeadlessDocument *reopened = [MADHeadlessDocument documentWithContentsOfURL:documentURL error:&error];
	XCTAssertNotNil(reopened, @"%@", error);
	if (reopened == nil) return;
	[reopened resetCache];
	NSData *offlineExact = MADOracleExportData([MADReportExporterJSON class], reopened, directory,
											   @"madql-offline.json", MADReportExportOptionsExactValues, &error);
	XCTAssertNotNil(offlineExact, @"%@", error);
	NSDictionary *offlineRoot = [NSJSONSerialization JSONObjectWithData:offlineExact options:0 error:NULL];
	NSArray<NSDictionary *> *offlineRows = MADOracleExactJSONRows(offlineRoot, fields, &error);
	XCTAssertNil(MADOracleFirstDivergence(offlineRows, MADOracleExpectedRows(expected[@"min103"][@"rows"]), @"offline rows"),
				 @"offline reopen exact rows differ");
	NSDictionary *offlineReport = MADOracleExportReportRoot(reopened, directory, @"madql-offline.report.json", &error);
	XCTAssertNotNil(offlineReport, @"%@", error);
	NSArray<NSDictionary *> *offlineBody = MADOracleBodyRows(offlineReport);
	XCTAssertEqual(offlineBody.count, (NSUInteger)4);
	NSMutableArray<NSString *> *offlineIDs = [NSMutableArray array];
	for (NSDictionary *bodyRow in offlineBody) {
		if ([bodyRow[@"cells"] count] > 0) [offlineIDs addObject:bodyRow[@"cells"][0]];
	}
	XCTAssertEqualObjects(offlineIDs, (@[ @"103", @"104", @"105", @"106" ]));
}

@end
