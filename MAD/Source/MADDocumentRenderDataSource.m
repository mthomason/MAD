//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADDocumentRenderDataSource.m
//  MAD
//
//  See MADDocumentRenderDataSource.h.  The bodies are MADocument's, moved: this is a
//  relocation, not a rewrite, so the app's pages read exactly what they read before.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADDocumentRenderDataSource.h"

#import "MADQuery+Extras.h"
#import "MADReportFormatter.h"
#import "MADSectionRepresentation.h"

#import <MADAPI/MADQuery.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADAggregateDiagnostics.h>
#import <MADFoundation/madlog.h>
#import <MADSqlite3/MADDataTableFast.h>
#import <MADSqlite3/MADArrayCaching.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>

#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADAliases.h>
#import <MAD/MADParameters+QueryCacheAggregate.h>
#import <MAD/MADPublication.h>
#import <MAD/MADRefreshTelemetry.h>

// The key range a group level covers: levels 0...n.  MADocument's file-static helper,
// moved with the reads that use it.
static inline NSRange MADRangeToGroup(int64_t groupNumber) {
	return NSMakeRange(0, (NSUInteger)groupNumber + 1);
}

NSString * const MADReportRenderErrorDomain = @"com.everydayapps.mad.render";
NSString * const MADReportRenderElementIdentifierErrorKey = @"MADReportRenderElementIdentifier";
NSString * const MADReportRenderPageIndexErrorKey = @"MADReportRenderPageIndex";
NSString * const MADReportRenderAggregateFunctionErrorKey = @"MADReportRenderAggregateFunction";
NSString * const MADReportRenderAggregateFieldErrorKey = @"MADReportRenderAggregateField";
NSString * const MADReportRenderOperationErrorKey = @"MADReportRenderOperation";
NSString * const MADReportRenderFieldKeyErrorKey = @"MADReportRenderFieldKey";

static NSString *MADRenderAggregateFunctionName(MTAggregateFunctionType functionType) {
	switch (functionType) {
		case MTAggregateFunctionTypeCount: return @"COUNT";
		case MTAggregateFunctionTypeFirst: return @"FIRST";
		case MTAggregateFunctionTypeLast: return @"LAST";
		case MTAggregateFunctionTypeMax: return @"MAX";
		case MTAggregateFunctionTypeMean: return @"AVG";
		case MTAggregateFunctionTypeMin: return @"MIN";
		case MTAggregateFunctionTypeSum: return @"SUM";
		default: return @"aggregate";
	}
}

static NSError *MADRenderDataError(NSString *fieldKey, NSError *underlying) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = NSLocalizedString(@"The report element's data could not be read.",
		@"Error when a report element's row or column value cannot be read.");
	if (underlying != nil) {
		NSString *reason = underlying.localizedDescription;
		if (reason.length == 0) reason = underlying.localizedFailureReason;
		if (reason.length > 0) info[NSLocalizedFailureReasonErrorKey] = reason;
		info[NSUnderlyingErrorKey] = underlying;
	} else {
		info[NSLocalizedFailureReasonErrorKey] = NSLocalizedString(@"No result table is available for the report.",
			@"Failure reason when a report has no result table.");
	}
	if (fieldKey.length > 0) info[MADReportRenderAggregateFieldErrorKey] = fieldKey;
	info[MADReportRenderOperationErrorKey] = @"data";
	return [NSError errorWithDomain:MADReportRenderErrorDomain
							   code:MADReportRenderErrorPageBuildFailed
						   userInfo:info];
}

static NSError *MADRenderAggregateError(NSInteger code,
										NSString *description,
										NSString *reason,
										NSString *fieldKey,
										MTAggregateFunctionType functionType,
										NSError *underlying,
										NSInteger underlyingUnrepresentableCode) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = description ?: NSLocalizedString(@"The aggregate could not be calculated.", @"Error when a report aggregate could not be calculated.");
	if (reason.length > 0) info[NSLocalizedFailureReasonErrorKey] = reason;
	if (fieldKey.length > 0) info[MADReportRenderAggregateFieldErrorKey] = fieldKey;
	info[MADReportRenderAggregateFunctionErrorKey] = MADRenderAggregateFunctionName(functionType);
	info[MADReportRenderOperationErrorKey] = @"aggregate";
	if (underlying != nil) info[NSUnderlyingErrorKey] = underlying;
	NSInteger effectiveCode = code;
	if (underlying != nil && underlyingUnrepresentableCode != 0 &&
		[underlying.domain isEqualToString:MADDatabaseSqlite3ErrorDomain] &&
		underlying.code == underlyingUnrepresentableCode) {
		effectiveCode = MADReportRenderErrorAggregateValueUnrepresentable;
	}
	return [NSError errorWithDomain:MADReportRenderErrorDomain code:effectiveCode userInfo:info];
}

@interface MADDocumentRenderDataSource ()
// YES when an export pinned a specific result with -pinResult:explicitly:YES.  The
// formatter's own -pinRenderResultToCurrentResult pins with explicitly:NO, so a
// format that follows an export leaves the export's generation in place rather than
// re-pinning to whatever the live current result is by then.
@property (nonatomic, readwrite) BOOL resultPinnedExplicitly;
@property (nonatomic, strong, nullable) MADPublicationPin *resultPublicationPin;
@property (nonatomic, copy, nullable) NSString *legacyProtectedIdentifier;
@property (nonatomic, weak, nullable) MADDataTableFast *knownColumnTable;
@property (nonatomic, assign) NSUInteger knownColumnCount;
@property (nonatomic, copy, nullable) NSSet<NSString *> *knownColumnIdentifiers;
@end

@implementation MADDocumentRenderDataSource

- (instancetype)initWithDocument:(id <MADDocumentRenderProtocol>)document {
	if (self = [super init]) {
		_document = document;
	}
	return self;
}

- (void)releaseResultProtection {
	if (self.resultPublicationPin != nil) {
		[self.resultPublicationPin releasePin];
		self.resultPublicationPin = nil;
	}
	if (self.legacyProtectedIdentifier.length > 0) {
		MADRefreshReleaseProtectedGeneration(self.legacyProtectedIdentifier);
		self.legacyProtectedIdentifier = nil;
	}
}

- (void)dealloc {
	[self releaseResultProtection];
}

- (void)pinResult:(MADDataResult *)result explicitly:(BOOL)explicitly {
	[self releaseResultProtection];
	self.result = nil;
	self.resultPinnedExplicitly = explicitly;
	if (result == nil) return;
	NSString *identifier = result.identifier;
	if (identifier.length == 0) {
		self.result = result;
		return;
	}
	NSURL *rowURL = result.rowDatabaseURL;
	NSURL *mapURL = result.columnMapURL;
	NSURL *cacheDirectory = rowURL.URLByDeletingLastPathComponent ?: mapURL.URLByDeletingLastPathComponent;
	if (!MADPublicationTokenIsUUID(identifier) || cacheDirectory == nil) {
		self.legacyProtectedIdentifier = identifier;
		MADRefreshRetainProtectedGeneration(identifier);
		self.result = result;
		return;
	}
	MADPublicationPin *pin = [MADPublicationPin pinGeneration: identifier
											 inCacheDirectory: cacheDirectory
												alreadyLocked: NO
														error: NULL];
	if (pin == nil) {
		// Fail closed: never render from an unpinned generation when the pin
		// marker cannot be created.  Marking the pin explicit prevents the
		// data source from falling back to the live document table.
		self.resultPinnedExplicitly = YES;
		return;
	}
	NSFileManager *fileManager = [NSFileManager defaultManager];
	for (NSURL *url in @[ rowURL ?: [NSNull null], mapURL ?: [NSNull null] ]) {
		if (![url isKindOfClass: [NSURL class]]) continue;
		BOOL isDirectory = NO;
		if (![fileManager fileExistsAtPath: ((NSURL *)url).path isDirectory: &isDirectory] || isDirectory) {
			[pin releasePin];
			self.resultPinnedExplicitly = YES;
			return;
		}
	}
	self.resultPublicationPin = pin;
	self.result = result;
	self.resultPinnedExplicitly = explicitly;
}

- (void)makePinImplicit {
	self.resultPinnedExplicitly = NO;
}

- (void)clearImplicitPin {
	if (!self.resultPinnedExplicitly) {
		[self releaseResultProtection];
		self.result = nil;
	}
}

#pragma mark - MADPrintPageRendererDataSourceProtocol

- (MADDatabase *)database { return self.document.database; }

- (MADDataTableFast *)dataTable {
	MADDataResult *result = self.result;
	// A pinned generation always reads its own table.  An explicit nil pin captured
	// a document with no published result and must stay empty rather than borrow a
	// generation published while the export runs.  Only the unpinned legacy path
	// falls back to the live document table.
	if (result != nil) return result.dataTable;
	if (self.resultPinnedExplicitly) return nil;
	return self.document.dataTable;
}

- (void)beginReadTransaction { [self.dataTable beginReadTransaction]; }
- (void)commitReadTransaction { [self.dataTable commitReadTransaction]; }

- (MADReportFormatter *)reportFormatter { return self.document.reportFormatter; }

// The protocol's formatter is readwrite; the document owns it, so a write here is a
// write there rather than a second place a formatter could live.
- (void)setReportFormatter:(MADReportFormatter *)reportFormatter {
	self.document.reportFormatter = reportFormatter;
}

- (BOOL)table:(MADDataTableFast *)table hasColumnKey:(nullable NSString *)columnKey {
	if (columnKey.length == 0 || table == nil) return NO;
	@synchronized (self) {
		NSUInteger columnCount = table.numberOfColumns;
		if (self.knownColumnIdentifiers != nil &&
			self.knownColumnTable == table &&
			self.knownColumnCount == columnCount) {
			return [self.knownColumnIdentifiers containsObject:columnKey];
		}
		NSMutableSet<NSString *> *keys = [NSMutableSet setWithCapacity:columnCount * 2];
		for (NSString *physicalKey in table.columnKeys) {
			MADDataColumn *column = table.columns[physicalKey];
			if (column.identifier.length > 0) [keys addObject:column.identifier];
			if (column.fieldName.length > 0) [keys addObject:column.fieldName];
		}
		self.knownColumnTable = table;
		self.knownColumnCount = columnCount;
		self.knownColumnIdentifiers = [keys copy];
		return [keys containsObject:columnKey];
	}
}

- (NSDictionary *)dataForRow:(NSUInteger)rowID
					  column:(NSString *)columnKey
					   error:(NSError * __autoreleasing *)error {
	MAD_AGGREGATE_DIAG_INC(MADDiag_cell_value_requests);
	MADDataTableFast *table = self.dataTable;
	if (table == nil) {
		NSError *renderError = MADRenderDataError(columnKey, nil);
		if (error != NULL) *error = renderError;
		os_log_error(GetMadLog(), "%s Error: %@", __PRETTY_FUNCTION__, renderError);
		return nil;
	}
	// A column key that is not in this materialized generation is an absent
	// value (for example a label placed for a field the prior rows did not
	// project), not a datasource read failure.  A real failure (missing table,
	// SQL error, unrepresentable value) still propagates below.
	if (![self table:table hasColumnKey:columnKey]) {
		return nil;
	}
	NSError * errorQ = nil;
	NSDictionary *result = [table dataForRow:rowID column:columnKey error:&errorQ];
	if (errorQ != nil) {
		NSError *renderError = MADRenderDataError(columnKey, errorQ);
		if (error != NULL) *error = renderError;
		os_log_error(GetMadLog(), "%s Error: %@", __PRETTY_FUNCTION__, errorQ);
	}
	return errorQ != nil ? nil : result;
}

- (NSArray <NSString *> *)groupLevelKeyNames {
	MADDataTableFast *table = self.dataTable;
	NSMutableArray <NSString *> *groupKeys = [[NSMutableArray alloc] initWithCapacity:table.sortDescriptors.count];
	for (NSSortDescriptor *sortDescriptor in table.sortDescriptors) {
		NSString *key = sortDescriptor.key;
		if (key != nil) {
			[groupKeys addObject:key];
		}
	}
	return groupKeys;
}

- (NSArray <MADResult *> *)groupLevelKeys:(int64_t)rowID {
	if (self.reportFormatter.numberOfGroups > 0) {
		NSError *error = nil;
		NSDictionary <NSString *, MADResult *> *row = [self.dataTable dataForRow: (NSUInteger)rowID error:&error];
		if (error != nil) {
			os_log_error(GetMadLog(), "%s Error: %@", __PRETTY_FUNCTION__, error);
		}
		return [self.reportFormatter newObjectArrayKeyValuesForResultRow: row];
	} else {
		return [[NSArray alloc] init];

	}
}

- (NSArray <MADResult *> *)groupKeys:(int64_t)rowID groupNumber:(int64_t)groupNumber {
	NSArray *groupKeys = nil;
	NSArray <MADResult *> *groupLevelKeys = [self groupLevelKeys:rowID];
	if (groupNumber < (int64_t)groupLevelKeys.count && groupNumber >= 0) {
		groupKeys = [groupLevelKeys subarrayWithRange:MADRangeToGroup(groupNumber)];
	}
	return groupKeys;
}

- (NSArray <__kindof NSDictionary *> *)dataForGroups:(NSArray *)groupKeys
											 groupID:(int64_t)groupID {
	NSError *error = nil;
	NSArray <__kindof NSDictionary *> *result = [self dataForGroups:groupKeys groupID:groupID error:&error];
	if (error != nil) {
		os_log_error(GetMadLog(), "%s Error: %@", __PRETTY_FUNCTION__, error);
	}
	return result ?: @[];
}

- (NSArray <__kindof NSDictionary *> *)dataForGroups:(NSArray *)groupKeys
											 groupID:(int64_t)groupID
											   error:(NSError * __autoreleasing *)error {
	MAD_AGGREGATE_DIAG_INC(MADDiag_inmemory_group_evaluations);
	MADDataTableFast *table = self.dataTable;
	if (!table) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				NSLocalizedString(@"The aggregate could not be calculated because the report has no result table.", @"Error when an aggregate is requested without a result table."),
				NSLocalizedString(@"No result table is available for the report.", @"Failure reason when a report has no result table."),
				nil, MTAggregateFunctionTypeUnknown, nil, 0);
		}
		return nil;
	}
	if (groupID < 0 || groupID >= (int64_t)groupKeys.count) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateDefinitionInvalid,
				NSLocalizedString(@"The aggregate could not read its group rows.", @"Error when the in-memory First/Last aggregate cannot read its group rows."),
				NSLocalizedString(@"The group's row identifiers are unavailable.", @"Failure reason when an aggregate is requested for a group that does not exist."),
				nil, MTAggregateFunctionTypeUnknown, nil, 0);
		}
		return nil;
	}
	NSArray *groupKeysInRange = [groupKeys subarrayWithRange: MADRangeToGroup(groupID)];
	NSError *queryError = nil;
	NSArray <__kindof NSDictionary *> *dataForGroup = [table objectsForGroupKeys:groupKeysInRange error:&queryError];
	if (queryError != nil) {
		MAD_AGGREGATE_DIAG_INC(MADDiag_aggregate_evaluation_failures);
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				NSLocalizedString(@"The aggregate could not read its group rows.", @"Error when the in-memory First/Last aggregate cannot read its group rows."),
				queryError.localizedFailureReason ?: queryError.localizedDescription,
				nil, MTAggregateFunctionTypeUnknown, queryError, MADDatabaseSqlite3ErrorValueUnrepresentable);
		}
		return nil;
	}
	MAD_AGGREGATE_DIAG_ADD(MADDiag_inmemory_group_rows_materialized, dataForGroup.count);
	return dataForGroup;
}

- (NSArray <MADResult *> *)groupKeys:(int64_t)rowID
						 groupNumber:(int64_t)groupNumber
							   error:(NSError * __autoreleasing *)error {
	MAD_AGGREGATE_DIAG_INC(MADDiag_group_key_requests);
	MADReportFormatter *formatter = self.reportFormatter;
	MADDataTableFast *table = self.dataTable;
	if (!table) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				NSLocalizedString(@"The aggregate could not read its group keys because the report has no result table.", @"Error when group keys are requested without a result table."),
				NSLocalizedString(@"No result table is available for the report.", @"Failure reason when a report has no result table."),
				nil, MTAggregateFunctionTypeUnknown, nil, 0);
		}
		return nil;
	}
	if (formatter.numberOfGroups <= 0) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateDefinitionInvalid,
				NSLocalizedString(@"The aggregate could not read its group keys because the report has no groups.", @"Error when a section aggregate references group keys on a report with no query groups."),
				NSLocalizedString(@"No query groups are defined for the report.", @"Failure reason when no query groups exist for a section aggregate."),
				nil, MTAggregateFunctionTypeUnknown, nil, 0);
		}
		return nil;
	}
	NSError *rowError = nil;
	NSDictionary <NSString *, MADResult *> *row = [table dataForRow: (NSUInteger)rowID error:&rowError];
	if (rowError != nil) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				NSLocalizedString(@"The aggregate could not read the row for its group keys.", @"Error when a group-key row cannot be read for an aggregate."),
				rowError.localizedFailureReason ?: rowError.localizedDescription,
				nil, MTAggregateFunctionTypeUnknown, rowError, MADDatabaseSqlite3ErrorValueUnrepresentable);
		}
		return nil;
	}
	NSArray <MADResult *> *groupLevelKeys = [formatter newObjectArrayKeyValuesForResultRow: row];
	if (groupNumber < 0 || groupNumber >= (int64_t)groupLevelKeys.count) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateDefinitionInvalid,
				NSLocalizedString(@"The aggregate could not read its group keys because its section group is unavailable.", @"Error when an aggregate references a group level that does not exist."),
				NSLocalizedString(@"The aggregate's group number is not present in the report.", @"Failure reason when an aggregate's section group number is out of range."),
				nil, MTAggregateFunctionTypeUnknown, nil, 0);
		}
		return nil;
	}
	return [groupLevelKeys subarrayWithRange:MADRangeToGroup(groupNumber)];
}

- (MADResult *)dataForRows:(NSArray *)rowIDs column:(NSString *)columnKey groups:(NSArray *)groupKeys
				  function:(MTAggregateFunctionType)function groupBy:(MTAggregateGroupByType)groupBy {
	NSError *error = nil;
	MADResult *result = [self dataForRows:rowIDs column:columnKey groups:groupKeys
								 function:function groupBy:groupBy error:&error];
	if (error != nil) {
		os_log_error(GetMadLog(), "[MADDocumentRenderDataSource dataForRows] Error: %@", error);
	}
	return result;
}

- (MADResult *)dataForRows:(NSArray *)rowIDs column:(NSString *)columnKey groups:(NSArray *)groupKeys
				  function:(MTAggregateFunctionType)function groupBy:(MTAggregateGroupByType)groupBy
					 error:(NSError * __autoreleasing *)error {
	MAD_AGGREGATE_DIAG_INC(MADAggregateDiagnosticSlot(MADDiag_request_report_sum,
		(int)groupBy, (int)function));
	NSString *functionName = MADRenderAggregateFunctionName(function);
	MADDataTableFast *table = self.dataTable;
	if (!table) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				[NSString stringWithFormat: NSLocalizedString(@"The aggregate %@ could not be calculated because the report has no result table.", @"Error when an aggregate is requested without a result table; %@ is the function name."), functionName],
				NSLocalizedString(@"No result table is available for the report.", @"Failure reason when a report has no result table."),
				columnKey, function, nil, 0);
		}
		return nil;
	}
	if (!columnKey || columnKey.length == 0) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateDefinitionInvalid,
				[NSString stringWithFormat: NSLocalizedString(@"The aggregate %@ has no field key.", @"Error when an aggregate element has no field key; %@ is the function name."), functionName],
				NSLocalizedString(@"The element does not name a result field.", @"Failure reason when an aggregate definition has no field key."),
				columnKey, function, nil, 0);
		}
		return nil;
	}
	if (groupBy == MTAggregateGroupByTypePage && rowIDs == nil) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				[NSString stringWithFormat: NSLocalizedString(@"The aggregate %1$@ for field '%2$@' has no page rows.", @"Error when a page aggregate has no row list; %1$@ is the function, %2$@ the field key."), functionName, columnKey],
				NSLocalizedString(@"The page's row identifiers are unavailable.", @"Failure reason when page aggregate row IDs are missing."),
				columnKey, function, nil, 0);
		}
		return nil;
	}
	if (groupBy == MTAggregateGroupByTypeSection && groupKeys.count == 0) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateDefinitionInvalid,
				[NSString stringWithFormat: NSLocalizedString(@"The aggregate %1$@ for field '%2$@' has no section group keys.", @"Error when a section aggregate has no group keys; %1$@ is the function, %2$@ the field key."), functionName, columnKey],
				NSLocalizedString(@"A section aggregate requires at least one group key so it cannot aggregate the entire report.", @"Failure reason when a section aggregate has no group scope."),
				columnKey, function, nil, 0);
		}
		return nil;
	}
	NSDictionary <NSNumber *, MADResult *> *parameters = [MADParameters paramatersAggregateByType: groupBy
																						 function: function
																						   rowids: rowIDs
																						groupKeys: groupKeys
																						 fieldKey: columnKey
																						dataTable: table];
	if (parameters == nil) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateDefinitionInvalid,
				[NSString stringWithFormat: NSLocalizedString(@"The aggregate %1$@ field '%2$@' could not be resolved in the result table.", @"Error when an aggregate references a field the result table does not contain; %1$@ is the function, %2$@ the field."), functionName, columnKey],
				NSLocalizedString(@"The aggregate field is not present in the result table.", @"Failure reason when an aggregate field cannot be resolved."),
				columnKey, function, nil, 0);
		}
		return nil;
	}
	__kindof MADQuery *query = [[MADQuery alloc] initWithQueryType: MADQueryTypeCacheAggregateFunction
															object: parameters];
	NSError *queryError = nil;
	MAD_AGGREGATE_DIAG_INC(MADAggregateDiagnosticSlot(MADDiag_evaluation_report_sum,
		(int)groupBy, (int)function));
	MADResult *result = [table runSelectQuery:query error:&queryError];
	if (queryError != nil) {
		MAD_AGGREGATE_DIAG_INC(MADDiag_aggregate_evaluation_failures);
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				[NSString stringWithFormat: NSLocalizedString(@"The aggregate %1$@ for field '%2$@' could not be calculated.", @"Error when an aggregate calculation fails; %1$@ is the function name, %2$@ the field key."), functionName, columnKey],
				queryError.localizedFailureReason ?: queryError.localizedDescription,
				columnKey, function, queryError, MADDatabaseSqlite3ErrorValueUnrepresentable);
		}
		return nil;
	}
	if (result == nil) {
		MAD_AGGREGATE_DIAG_INC(MADDiag_aggregate_evaluation_failures);
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				[NSString stringWithFormat: NSLocalizedString(@"The aggregate %1$@ for field '%2$@' returned no row.", @"Error when an aggregate query completes without a row; %1$@ is the function name, %2$@ the field key."), functionName, columnKey],
				NSLocalizedString(@"The aggregate query produced no result row.", @"Failure reason when an aggregate query returns no row."),
				columnKey, function, nil, 0);
		}
		return nil;
	}
	return result;
}

- (NSUInteger)rowIDFirstOfReport {
	// Indexed read, not fast enumeration: MADArrayCaching is an NSEnumerator whose
	// cursor is not reset between enumerations, so a second `for … in` over the
	// same report would skip pages already visited (rowIDLastOfReport reads by
	// index for the same reason).
	MADReportFormatter *formatter = self.reportFormatter;
	NSUInteger pageCount = formatter.numberOfPages;
	for (NSUInteger pageIndex = 0; pageIndex < pageCount; pageIndex++) {
		NSArray<__kindof MADSectionRepresentation *> *pageLayout = formatter.reportLayout[pageIndex];
		for (MADSectionRepresentation *pageSection in pageLayout) {
			if (pageSection.sectionType == MADDocumentSectionTypeBody) {
				return pageSection.detailRowId;
			}
		}
	}
	return NSUIntegerMax;
}

- (NSUInteger)rowIDLastOfReport {
	NSUInteger rowID = NSUIntegerMax;
	MADDocumentSectionType sectionType;
	bool found = false;
	NSArray<__kindof MADSectionRepresentation *> *pageLayout = nil;
	NSUInteger reportLayoutCount = self.reportFormatter.reportLayout.count;
	for (NSUInteger i = reportLayoutCount; i > 0; i--) {
		pageLayout = self.reportFormatter.reportLayout[i - 1];
		NSEnumerator<MADSectionRepresentation *> *reverseObjectEnumerator = [pageLayout reverseObjectEnumerator];
		for (MADSectionRepresentation *pageSection in reverseObjectEnumerator) {
			sectionType = pageSection.sectionType;
			if (sectionType == MADDocumentSectionTypeBody) {
				rowID = pageSection.detailRowId;
				found = true;
				break;
			}
		}
		if (found) {
			break;
		}
	}
	return rowID;
}

- (NSUInteger)rowIDFirstOfPage:(NSUInteger)page {
	NSUInteger rowID = NSUIntegerMax;
	MADDocumentSectionType section;
	NSArray <MADSectionRepresentation *> *pageLayout;
	pageLayout = self.reportFormatter.reportLayout[page];
	for (MADSectionRepresentation *pageSection in pageLayout) {
		section = pageSection.sectionType;
		if (section == MADDocumentSectionTypeBody) {
			rowID = pageSection.detailRowId;
			break;
		}
	}
	return rowID;
}

- (NSUInteger)rowIDLastOfPage:(NSUInteger)page {
	NSUInteger rowID = NSUIntegerMax;
	NSEnumerator <MADSectionRepresentation *> *enumerator = [self.reportFormatter.reportLayout[page] reverseObjectEnumerator];
	for (MADSectionRepresentation *pageSection in enumerator) {
		if (pageSection.sectionType == MADDocumentSectionTypeBody) {
			return pageSection.detailRowId;
			break;
		}
	}
	return rowID;
}

- (NSDictionary *)dataForRowReportFirst {
	NSError *error = nil;
	NSDictionary *row = [self dataForRowReportFirst:&error];
	if (error != nil) os_log_error(GetMadLog(), "%s Error: %@", __PRETTY_FUNCTION__, error);
	return row;
}

- (NSDictionary *)dataForRowReportFirst:(NSError * __autoreleasing *)error {
	MAD_AGGREGATE_DIAG_INC(MADDiag_inmemory_report_first_evaluations);
	MADDataTableFast *table = self.dataTable;
	if (table == nil) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				NSLocalizedString(@"The FIRST aggregate could not read the first row of the report.", @"Error when an in-memory First aggregate cannot read the report row."),
				NSLocalizedString(@"No result table is available for the report.", @"Failure reason when a report has no result table."),
				nil, MTAggregateFunctionTypeFirst, nil, 0);
		}
		return nil;
	}
	NSUInteger firstRowID = [self rowIDFirstOfReport];
	if (firstRowID == NSUIntegerMax) return nil;
	NSError *rowError = nil;
	NSDictionary *row = [table dataForRow:firstRowID error:&rowError];
	if (rowError != nil) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				NSLocalizedString(@"The FIRST aggregate could not read the first row of the report.", @"Error when an in-memory First aggregate cannot read the report row."),
				rowError.localizedFailureReason ?: rowError.localizedDescription,
				nil, MTAggregateFunctionTypeFirst, rowError, MADDatabaseSqlite3ErrorValueUnrepresentable);
		}
		return nil;
	}
	if (row == nil) {
		MAD_AGGREGATE_DIAG_INC(MADDiag_aggregate_evaluation_failures);
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				NSLocalizedString(@"The FIRST aggregate could not read the first row of the report.", @"Error when an in-memory First aggregate cannot read the report row."),
				nil, nil, MTAggregateFunctionTypeFirst, nil, 0);
		}
		return nil;
	}
	MAD_AGGREGATE_DIAG_INC(MADDiag_first_last_rows_fetched);
	return row;
}

- (NSDictionary *)dataForRowReportLast:(NSError * __autoreleasing *)error {
	MAD_AGGREGATE_DIAG_INC(MADDiag_inmemory_report_last_evaluations);
	MADDataTableFast *table = self.dataTable;
	if (table == nil) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				NSLocalizedString(@"The LAST aggregate could not read the last row of the report.", @"Error when an in-memory Last aggregate cannot read the report row."),
				NSLocalizedString(@"No result table is available for the report.", @"Failure reason when a report has no result table."),
				nil, MTAggregateFunctionTypeLast, nil, 0);
		}
		return nil;
	}
	NSUInteger lastRowID = [self rowIDLastOfReport];
	if (lastRowID == NSUIntegerMax) return nil;
	NSError *rowError = nil;
	NSDictionary *row = [table dataForRow:lastRowID error:&rowError];
	if (rowError != nil) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				NSLocalizedString(@"The LAST aggregate could not read the last row of the report.", @"Error when an in-memory Last aggregate cannot read the report row."),
				rowError.localizedFailureReason ?: rowError.localizedDescription,
				nil, MTAggregateFunctionTypeLast, rowError, MADDatabaseSqlite3ErrorValueUnrepresentable);
		}
		return nil;
	}
	if (row == nil) {
		MAD_AGGREGATE_DIAG_INC(MADDiag_aggregate_evaluation_failures);
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				NSLocalizedString(@"The LAST aggregate could not read the last row of the report.", @"Error when an in-memory Last aggregate cannot read the report row."),
				nil, nil, MTAggregateFunctionTypeLast, nil, 0);
		}
		return nil;
	}
	MAD_AGGREGATE_DIAG_INC(MADDiag_first_last_rows_fetched);
	return row;
}

- (NSDictionary *)dataForRowPageFirst:(NSUInteger)pageIndex {
	NSError *error = nil;
	NSDictionary *row = [self dataForRowPageFirst:pageIndex error:&error];
	if (error != nil) os_log_error(GetMadLog(), "%s Error: %@", __PRETTY_FUNCTION__, error);
	return row;
}

- (NSDictionary *)dataForRowPageFirst:(NSUInteger)pageIndex error:(NSError * __autoreleasing *)error {
	MAD_AGGREGATE_DIAG_INC(MADDiag_inmemory_page_first_evaluations);
	MADDataTableFast *table = self.dataTable;
	if (table == nil) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				NSLocalizedString(@"The FIRST aggregate could not read the first row of the page.", @"Error when an in-memory First aggregate cannot read the page row."),
				NSLocalizedString(@"No result table is available for the report.", @"Failure reason when a report has no result table."),
				nil, MTAggregateFunctionTypeFirst, nil, 0);
		}
		return nil;
	}
	NSUInteger firstRowid = [self rowIDFirstOfPage:pageIndex];
	if (firstRowid == NSUIntegerMax) return nil;
	NSError *rowError = nil;
	NSDictionary *row = [table dataForRow:firstRowid error:&rowError];
	if (rowError != nil) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				NSLocalizedString(@"The FIRST aggregate could not read the first row of the page.", @"Error when an in-memory First aggregate cannot read the page row."),
				rowError.localizedFailureReason ?: rowError.localizedDescription,
				nil, MTAggregateFunctionTypeFirst, rowError, MADDatabaseSqlite3ErrorValueUnrepresentable);
		}
		return nil;
	}
	if (row == nil) {
		MAD_AGGREGATE_DIAG_INC(MADDiag_aggregate_evaluation_failures);
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				NSLocalizedString(@"The FIRST aggregate could not read the first row of the page.", @"Error when an in-memory First aggregate cannot read the page row."),
				nil, nil, MTAggregateFunctionTypeFirst, nil, 0);
		}
		return nil;
	}
	MAD_AGGREGATE_DIAG_INC(MADDiag_first_last_rows_fetched);
	return row;
}

- (NSDictionary *)dataForRowPageLast:(NSUInteger)pageIndex {
	NSError *error = nil;
	NSDictionary *row = [self dataForRowPageLast:pageIndex error:&error];
	if (error != nil) os_log_error(GetMadLog(), "%s Error: %@", __PRETTY_FUNCTION__, error);
	return row;
}

- (NSDictionary *)dataForRowPageLast:(NSUInteger)pageIndex error:(NSError * __autoreleasing *)error {
	MAD_AGGREGATE_DIAG_INC(MADDiag_inmemory_page_last_evaluations);
	MADDataTableFast *table = self.dataTable;
	if (table == nil) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				NSLocalizedString(@"The LAST aggregate could not read the last row of the page.", @"Error when an in-memory Last aggregate cannot read the page row."),
				NSLocalizedString(@"No result table is available for the report.", @"Failure reason when a report has no result table."),
				nil, MTAggregateFunctionTypeLast, nil, 0);
		}
		return nil;
	}
	NSUInteger lastRowid = [self rowIDLastOfPage:pageIndex];
	if (lastRowid == NSUIntegerMax) return nil;
	NSError *rowError = nil;
	NSDictionary *row = [table dataForRow:lastRowid error:&rowError];
	if (rowError != nil) {
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				NSLocalizedString(@"The LAST aggregate could not read the last row of the page.", @"Error when an in-memory Last aggregate cannot read the page row."),
				rowError.localizedFailureReason ?: rowError.localizedDescription,
				nil, MTAggregateFunctionTypeLast, rowError, MADDatabaseSqlite3ErrorValueUnrepresentable);
		}
		return nil;
	}
	if (row == nil) {
		MAD_AGGREGATE_DIAG_INC(MADDiag_aggregate_evaluation_failures);
		if (error != NULL) {
			*error = MADRenderAggregateError(MADReportRenderErrorAggregateQueryFailed,
				NSLocalizedString(@"The LAST aggregate could not read the last row of the page.", @"Error when an in-memory Last aggregate cannot read the page row."),
				nil, nil, MTAggregateFunctionTypeLast, nil, 0);
		}
		return nil;
	}
	MAD_AGGREGATE_DIAG_INC(MADDiag_first_last_rows_fetched);
	return row;
}

- (NSArray <NSNumber *> *)rowIDsForPage:(NSUInteger)pageIndex {
	MAD_AGGREGATE_DIAG_INC(MADDiag_page_rowid_requests);
	return [self.reportFormatter rowIDsForPage:pageIndex];
}

- (void)updatePrintingReportFormatter {
	// The app's print dialog formatter.  There is no dialog here, and nothing that
	// prints asks this data source -- MADocument keeps its own implementation.
}

#pragma mark - MADReportFormatterDataSource

- (NSEnumerator *)enumeratorForReportData {
	return [self.dataTable enumeratorForKeyObjectsSorted];
}

- (BOOL)cacheExist {
	NSString *path = self.document.urlDataTableCache.path;
	return [[NSFileManager defaultManager] fileExistsAtPath: path];
}

- (NSDictionary *)dataForRow:(NSUInteger)rowID {
	return [self.dataTable dataForRow:rowID error:nil];
}

- (NSDictionary *)dataForRow:(NSUInteger)rowID error:(NSError *__autoreleasing *)outError {
	MAD_AGGREGATE_DIAG_INC(MADDiag_row_dictionary_reads);
	NSError *error = nil;
	NSDictionary *result = [self.dataTable dataForRow:rowID error:&error];
	if (error != nil) {
		os_log_error(GetMadLog(), "%s Error: %@", __PRETTY_FUNCTION__, error);
		if (outError != NULL) {
			*outError = error;
		}
	}
	return result;
}

@end
