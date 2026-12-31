//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADReportExportSource.m
//  MAD
//
//  See MADReportExportSource.h.
//

#if ! __has_feature(objc_arc)
#warning Compile this file with ARC using the -fobjc-arc flag.
#endif

#import "MADReportExportSource.h"
#import <MAD/MADQueryResult.h>

#import <MADFoundation/MADDataColumn.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADDataTable.h>

#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADDocumentExecution.h>
#import <MAD/MADRefreshTelemetry.h>
#import <MAD/MADPublication.h>
#import <Foundation/NSFileManager.h>
#import <MAD/MADQueryFull.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabase+Extras.h>
#import <MAD/RptqDatabaseSchemaField.h>
#import <MAD/RptqDatabaseSchemaTable.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>
#import <MAD/RptqQueryTable.h>
#import <MAD/RptqQueryTable+Extras.h>
#import <MAD/RptqQueryField.h>

#import <MADSqlite3/MADDataTableFast.h>
#import <MADSqlite3/MADDataTableObjectEnumerator.h>

#import <Foundation/NSArray.h>
#import <Foundation/NSDecimalNumber.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSData.h>
#import <Foundation/NSDate.h>
#import <Foundation/NSDictionary.h>
#import <Foundation/NSEnumerator.h>
#import <Foundation/NSError.h>
#import <Foundation/NSNull.h>
#import <Foundation/NSValue.h>
#import <Foundation/NSString.h>

#import <math.h>
#import <stdlib.h>
#import <string.h>
#import <time.h>

// "MADDataTypeString" is the runtime's stable spelling, but the prefix is noise in a
// contract; the tail is the name a consumer reads.  Not +dataTypeDisplay:, which is
// localized and so would make the JSON depend on the device's language.
static NSString *MADReportExportTypeName(MADDataType type) {
	NSString *name = NSStringFromMADDataType(type);
	static NSString * const prefix = @"MADDataType";
	if ([name hasPrefix: prefix]) {
		return [name substringFromIndex: prefix.length];
	}
	return name;
}

@interface MADReportRowReader ()
@property (nonatomic, strong, nullable) MADDataTableObjectEnumerator *enumerator;
@end

@implementation MADReportRowReader

- (nullable NSDictionary <NSString *, id> *)nextRowWithError:(NSError * _Nullable __autoreleasing *)error {
	MADDataTableObjectEnumerator *enumerator = self.enumerator;
	if (enumerator == nil) return nil;
	NSDictionary <NSString *, id> *row = (NSDictionary <NSString *, id> *)[enumerator nextObject];
	if (row == nil && enumerator.error != nil && error != NULL) {
		*error = enumerator.error;
	}
	return row;
}

- (void)close {
	MADDataTableObjectEnumerator *enumerator = self.enumerator;
	self.enumerator = nil;
	[enumerator close];
}

- (void)dealloc {
	[self.enumerator close];
}

@end

@interface MADReportExportSource ()

+ (NSString *)driverNameForDocument:(id <MADDocumentDataProtocol>)document;

@property (nonatomic, readwrite, strong) id <MADDocumentDataProtocol> document;
@property (nonatomic, readwrite, strong, nullable) MADDataResult *result;
@property (nonatomic, readwrite, copy) NSString *driverName;
@property (nonatomic, readwrite, copy) NSString *sql;
@property (nonatomic, readwrite, copy) NSArray <NSString *> *columnKeys;
@property (nonatomic, readwrite, copy) NSDictionary <NSString *, RptqDatabaseSchemaField *> *schemaFields;

@property (readwrite, nonatomic, strong, nullable) MADDataTableFast *fallbackTable;
@property (readwrite, nonatomic, assign) NSUInteger fallbackRowCount;
@property (nonatomic, copy, nullable) NSString *protectedGenerationIdentifier;
@property (nonatomic, strong, nullable) MADPublicationPin *publicationPin;
@property (nonatomic, assign) BOOL verifiedSource;
@property (nonatomic, assign) BOOL verifiedFullStreamRequiresFreshContentVerification;
@end

#pragma mark - Exact transport

static const NSInteger MADReportExportExactValueError = 6;

static NSError *MADReportExactValueError(NSString *columnKey, NSString *reason) {
	NSString *description = [NSString stringWithFormat:
		NSLocalizedString(@"The exact export could not represent a value in column '%@'.", @"Error when an exact export cannot encode a value. %@ is the column key."),
		columnKey ?: @""];
	NSMutableDictionary *info = [NSMutableDictionary dictionaryWithObject: description
																	forKey: NSLocalizedDescriptionKey];
	if (reason.length > 0) info[NSLocalizedFailureReasonErrorKey] = reason;
	if (columnKey.length > 0) info[@"MADReportExportColumnKey"] = columnKey;
	return [NSError errorWithDomain: @"MADReportExport"
							   code: MADReportExportExactValueError
						   userInfo: info];
}

static MADDataColumn *MADReportResultColumnForKey(MADDataTableFast *table, NSString *columnKey) {
	if (table == nil || columnKey.length == 0) return nil;
	NSString *physicalKey = [table columnKeyForColumnName: columnKey];
	MADDataColumn *column = physicalKey != nil ? table.columns[physicalKey] : nil;
	if (column != nil) return column;
	for (NSString *candidateKey in table.columnKeys) {
		MADDataColumn *candidate = table.columns[candidateKey];
		if ([candidate.identifier isEqualToString: columnKey] ||
			[candidate.fieldName isEqualToString: columnKey]) {
			return candidate;
		}
	}
	return nil;
}

static BOOL MADReportIntegerDataType(MADDataType dataType) {
	switch (dataType) {
		case MADDataTypeInteger:
		case MADDataTypeInt24:
		case MADDataTypeLong:
		case MADDataTypeLongLong:
		case MADDataTypeShort:
		case MADDataTypeYear:
			return YES;
		default:
			return NO;
	}
}

static BOOL MADReportBinaryDataType(MADDataType dataType) {
	return dataType == MADDataTypeBlob || dataType == MADDataTypeImage ||
		dataType == MADDataTypeGeometry;
}

static BOOL MADReportExactIntegerDigitsAreSafe(NSString *digits) {
	// The contiguous safe IEEE-754 integer range is ±(2^53 - 1).  ±2^53 are
	// individually exact doubles, but 2^53 + 1 is not representable, so bare JSON
	// integers stop at 9007199254740991 and ±2^53 are quoted like larger values.
	if (digits.length == 0) return NO;
	const char *text = digits.UTF8String;
	if (text == NULL) return NO;
	if (*text == '-') text++;
	size_t length = strlen(text);
	if (length < 16) return YES;
	if (length > 16) return NO;
	return strcmp(text, "9007199254740991") <= 0;
}

static NSString *MADReportExactIntegerDigits(id value, NSError **error) {
	if ([value isKindOfClass: [NSDecimalNumber class]]) {
		NSString *spelled = [(NSDecimalNumber *)value stringValue];
		if (spelled == nil || MADDecimalStringIsNonFinite(spelled)) {
			if (error != NULL) *error = MADReportExactValueError(nil, NSLocalizedString(@"The integer value is not finite.", @"Exact export failure when an integer value is non-finite."));
			return nil;
		}
		NSString *canonical = MADDecimalCanonicalString(spelled);
		if (canonical == nil || [canonical rangeOfString: @"."].location != NSNotFound) {
			if (error != NULL) *error = MADReportExactValueError(nil, NSLocalizedString(@"The integer column received a value that is not an exact integer.", @"Exact export failure when an integer column holds a non-integer value."));
			return nil;
		}
		return canonical;
	}
	if ([value isKindOfClass: [NSNumber class]]) {
		NSNumber *number = (NSNumber *)value;
		const char *type = number.objCType;
		if (type == NULL) {
			if (error != NULL) *error = MADReportExactValueError(nil, NSLocalizedString(@"The integer value cannot be represented exactly.", @"Exact export failure for an untyped number."));
			return nil;
		}
		switch (type[0]) {
			case 'c': case 's': case 'i': case 'l': case 'q':
				return [NSString stringWithFormat: @"%lld", number.longLongValue];
			case 'C': case 'S': case 'I': case 'L': case 'Q': {
				unsigned long long unsignedValue = number.unsignedLongLongValue;
				if (unsignedValue <= (unsigned long long)LLONG_MAX) {
					return [NSString stringWithFormat: @"%lld", (long long)unsignedValue];
				}
				return [NSString stringWithFormat: @"%llu", unsignedValue];
			}
			case 'B':
				return number.boolValue ? @"1" : @"0";
			case 'f': case 'd': {
				double numeric = number.doubleValue;
				if (!isfinite(numeric) || trunc(numeric) != numeric ||
					numeric < -9223372036854775808.0 || numeric >= 9223372036854775808.0) {
					if (error != NULL) *error = MADReportExactValueError(nil, NSLocalizedString(@"The integer value is not an exact signed 64-bit integer.", @"Exact export failure when an integer column holds a non-integral or out-of-range value."));
					return nil;
				}
				return [NSString stringWithFormat: @"%lld", (long long)numeric];
			}
			default:
				break;
		}
	}
	if ([value isKindOfClass: [NSString class]]) {
		NSString *text = (NSString *)value;
		NSString *canonical = MADDecimalStringIsNonFinite(text) ? nil : MADDecimalCanonicalString(text);
		if (canonical == nil || [canonical rangeOfString: @"."].location != NSNotFound) {
			if (error != NULL) *error = MADReportExactValueError(nil, NSLocalizedString(@"The integer text is not an exact integer.", @"Exact export failure when integer text is malformed."));
			return nil;
		}
		return canonical;
	}
	if (error != NULL) *error = MADReportExactValueError(nil, NSLocalizedString(@"The value is not an exact integer.", @"Exact export failure for a non-integer value class."));
	return nil;
}

static NSString *MADReportExactDecimalText(id value, NSInteger scale, NSString *columnKey, NSError **error) {
	NSString *text = nil;
	if ([value isKindOfClass: [NSDecimalNumber class]]) {
		text = [(NSDecimalNumber *)value stringValue];
	} else if ([value isKindOfClass: [NSString class]]) {
		text = (NSString *)value;
	} else if ([value isKindOfClass: [NSNumber class]]) {
		text = [MADReportExportSource stringForNumber: (NSNumber *)value];
	}
	if (text == nil || MADDecimalStringIsNonFinite(text)) {
		if (error != NULL) *error = MADReportExactValueError(columnKey, NSLocalizedString(@"The exact decimal value is not finite.", @"Exact export failure when a decimal value is non-finite."));
		return nil;
	}
	NSString *canonical = MADDecimalCanonicalString(text);
	if (canonical == nil) {
		if (error != NULL) *error = MADReportExactValueError(columnKey, NSLocalizedString(@"The value is not a representable exact decimal.", @"Exact export failure when a decimal value is malformed or out of range."));
		return nil;
	}
	if (scale > 38) {
		if (error != NULL) *error = MADReportExactValueError(columnKey, NSLocalizedString(@"The declared decimal scale is outside the supported 38-digit contract.", @"Exact export failure when a column declares a scale above 38."));
		return nil;
	}
	if (scale > 0) return MADQueryStringAtScale(canonical, (int16_t)scale);
	return canonical;
}

NSString * const MADReportExportReasonErrorKey = @"MADReportExportReason";
NSString * const MADReportExportReasonNotRefreshed = @"not_refreshed";
NSString * const MADReportExportReasonNodeNotRefreshed = @"node_not_refreshed";
NSString * const MADReportExportReasonNodeUnsupported = @"node_unsupported";
const NSInteger MADReportExportErrorNoEligibleResult = 9;

@implementation MADReportExportSource

- (void)dealloc {
	if (_publicationPin != nil) {
		[_publicationPin releasePin];
	}
	if (_protectedGenerationIdentifier.length > 0) {
		MADRefreshReleaseProtectedGeneration(_protectedGenerationIdentifier);
	}
}

/// Pins the selected result before an exporter or row reader can touch it.  A
/// shared-cache UUID generation gets a durable pin marker, written under the
/// shared publication lock; the files are then checked under that pin so a
/// generation pruned during selection is never read as if it were live.  A
/// session/unpublished cache and a legacy numeric token retain the result
/// in-process only.
- (BOOL)registerProtectedResultWithError:(NSError * _Nullable __autoreleasing *)error {
	NSString *identifier = self.result.identifier;
	if (identifier.length == 0) return YES;
	NSURL *rowURL = self.result.rowDatabaseURL;
	NSURL *mapURL = self.result.columnMapURL;
	NSURL *cacheDirectory = rowURL.URLByDeletingLastPathComponent ?: mapURL.URLByDeletingLastPathComponent;
	BOOL durable = MADPublicationTokenIsUUID(identifier) && cacheDirectory != nil &&
		!MADPublicationDirectoryIsUnpublished(cacheDirectory);
	if (!durable) {
		self.protectedGenerationIdentifier = identifier;
		MADRefreshRetainProtectedGeneration(identifier);
		return YES;
	}
	NSError *pinError = nil;
	MADPublicationPin *pin = [MADPublicationPin pinGeneration: identifier
											 inCacheDirectory: cacheDirectory
												alreadyLocked: NO
														error: &pinError];
	if (pin == nil) {
		if (error != NULL) *error = pinError ?: [NSError errorWithDomain: @"MADReportExport" code: 4
			userInfo: @{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The report generation could not be pinned for reading.", @"Error when a generation pin cannot be written before export.") }];
		return NO;
	}
	self.publicationPin = pin;
	NSFileManager *fileManager = [NSFileManager defaultManager];
	for (NSURL *url in @[ rowURL ?: [NSNull null], mapURL ?: [NSNull null] ]) {
		if (![url isKindOfClass: [NSURL class]]) continue;
		BOOL isDirectory = NO;
		if (![fileManager fileExistsAtPath: ((NSURL *)url).path isDirectory: &isDirectory] || isDirectory) {
			[pin releasePin];
			self.publicationPin = nil;
			if (error != NULL) *error = [NSError errorWithDomain: @"MADReportExport" code: 5
				userInfo: @{ NSLocalizedDescriptionKey:
					NSLocalizedString(@"The pinned report generation is no longer available.", @"Error when a pinned generation's row database disappeared before it could be read.") }];
			return NO;
		}
	}
	return YES;
}

- (void)registerProtectedResult {
	[self registerProtectedResultWithError: NULL];
}

+ (instancetype)sourceWithDocument:(id <MADDocumentDataProtocol>)document error:(NSError * _Nullable __autoreleasing *)error {

	if (document == nil) {
		if (error) {
			*error = [NSError errorWithDomain: @"MADReportExport"
										 code: 1
									 userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"There is no document to export.", @"Error when an export has no document.") }];
		}
		return nil;
	}

	// A composed document has no single compilable query; its committed root result
	// and its persisted output projection are the schema, fields and rows.
	if (document.activeDocumentModel.rootQuery != nil) {
		return [self composedSourceWithDocument: document error: error];
	}

	// The SQL build is what populates the query's fieldKeys and fields, so the column
	// descriptions below are read after it, not before.
	NSError *sqlError = nil;
	NSString *sql = [document.mainQuery copySQLWithManagedObjectContext: document.storeContext error: &sqlError];
	if (sql.length == 0) {
		if (error) {
			*error = sqlError ?: [NSError errorWithDomain: @"MADReportExport"
													 code: 2
												 userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"The document's query generated no SQL.", @"Error when the document query produced no SQL to export.") }];
		}
		return nil;
	}

	MADReportExportSource *source = [[MADReportExportSource alloc] init];
	source.document = document;
	// Pin the published generation now: a refresh that publishes while an exporter
	// is running must not change the rows or the column map under it.
	source.result = document.currentResult;
	if (![source registerProtectedResultWithError: error]) return nil;
	if (source.result == nil) {
		source.fallbackTable = document.dataTable;
		source.fallbackRowCount = document.numberOfResults;
	}
	source.sql = sql;
	source.driverName = [MADReportExportSource driverNameForDocument: document];

	// The row table's columns are what the rows are keyed by -- and it keys them by
	// the column's *identifier*, which is the field key the SELECT list writes
	// ("Customer0.City"), while the table's own columnKeys are the c<hash> names of
	// its storage (MADDataTableFast -addColumn:, -newCurrentObject:).  The field keys
	// are what a consumer reads, so those are what an export is keyed by.
	//
	// A result with no rows has no columns in the table at all -- the sqlite driver
	// builds them from the first row -- so the query's own field keys stand in, and
	// the export still describes the shape of something empty rather than nothing
	// (docs/developers/data-object.md section 3.6).
	MADDataTableFast *table = source.result != nil ? source.result.dataTable : source.fallbackTable;
	NSMutableArray <NSString *> *columnKeys = [NSMutableArray arrayWithCapacity: table.columnKeys.count];
	for (NSString *tableColumnKey in table.columnKeys) {
		MADDataColumn *column = table.columns[tableColumnKey];
		[columnKeys addObject: column.identifier ?: tableColumnKey];
	}
	if (columnKeys.count == 0) {
		for (NSString *fieldKey in document.mainQuery.fieldKeys) {
			[columnKeys addObject: fieldKey];
		}
	}
	source.columnKeys = columnKeys;

	NSMutableDictionary <NSString *, RptqDatabaseSchemaField *> *fields =
		[NSMutableDictionary dictionaryWithCapacity: source.columnKeys.count];
	for (NSString *columnKey in source.columnKeys) {
		id field = document.mainQuery.fields[columnKey];
		if ([field isKindOfClass: [RptqDatabaseSchemaField class]]) {
			fields[columnKey] = field;
		}
	}
	source.schemaFields = fields;

	return source;
}

+ (NSError *)errorForUnrefreshedNode:(RptqQuery *)query {
	return [NSError errorWithDomain:@"MADReportExport" code:3 userInfo:@{
		NSLocalizedDescriptionKey: [NSString stringWithFormat:
			NSLocalizedString(@"The node '%@' has not been refreshed; refresh the document first.", @"Export of an unrefreshed node."),
			query.name.length > 0 ? query.name : @"?"],
		MADReportExportReasonErrorKey: MADReportExportReasonNodeNotRefreshed }];
}

+ (NSError *)errorForNoResult {
	return [NSError errorWithDomain:@"MADReportExport" code: MADReportExportErrorNoEligibleResult userInfo:@{
		NSLocalizedDescriptionKey: NSLocalizedString(@"This report has no result to export. Refresh the report, then export the result you review.",
			@"Export refusal when no result exists yet; tells the user to refresh explicitly."),
		MADReportExportReasonErrorKey: MADReportExportReasonNotRefreshed }];
}

+ (BOOL)documentHasEligibleResult:(id <MADDocumentDataProtocol>)document
							query:(nullable RptqQuery *)query {
	if (document == nil) return NO;
	if (query != nil && ![query isLayoutRootInDocument: document.activeDocumentModel]) {
		return document.nodeResults[@(query.identifier)] != nil;
	}
	if (document.currentResult != nil) return YES;
	// A known-damaged publication must keep its own refusal even though its loaded
	// table may carry columns; only a genuinely missing result reaches the
	// synthetic/legacy in-memory table check below.
	if ([document respondsToSelector: @selector(publicationLoadState)] &&
		[(id)document publicationLoadState] == MADDocumentPublicationLoadStateInvalid) {
		return NO;
	}
	// A synthetic or legacy document without a result object may still hold an
	// executed in-memory result table with an established schema.  A clean
	// first-use document's table has no columns at all, so an absent result
	// pointer alone is not treated as a result -- nor is a zero row count proof
	// of absence.
	MADDataTableFast *table = document.dataTable;
	return table != nil && table.numberOfColumns > 0;
}

+ (BOOL)validateExportEligibilityForDocument:(id <MADDocumentDataProtocol>)document
									   query:(nullable RptqQuery *)query
									   error:(NSError * _Nullable __autoreleasing *)error {
	if (document == nil) return YES;
	BOOL node = query != nil && ![query isLayoutRootInDocument: document.activeDocumentModel];
	if (node) {
		if (document.nodeResults[@(query.identifier)] != nil) return YES;
		if (error != NULL) *error = [self errorForUnrefreshedNode: query];
		return NO;
	}
	if (document.currentResult != nil) return YES;
	if ([document respondsToSelector: @selector(publicationLoadError)]) {
		NSError *loadError = [(id)document publicationLoadError];
		if ([document respondsToSelector: @selector(publicationLoadState)] &&
			[(id)document publicationLoadState] == MADDocumentPublicationLoadStateInvalid) {
			if (error != NULL) *error = loadError ?: [self errorForNoResult];
			return NO;
		}
	}
	if ([self documentHasEligibleResult: document query: nil]) return YES;
	if (error != NULL) *error = [self errorForNoResult];
	return NO;
}

static NSString *MADSchemaDoubleQuotedIdentifier(NSString *value) {
	NSString *escaped = [value stringByReplacingOccurrencesOfString:@"\"" withString:@"\"\""];
	return [NSString stringWithFormat:@"\"%@\"", escaped];
}

static NSString *MADSchemaBacktickIdentifier(NSString *value) {
	NSString *escaped = [value stringByReplacingOccurrencesOfString:@"`" withString:@"``"];
	return [NSString stringWithFormat:@"`%@`", escaped];
}

static NSString *MADSchemaBracketIdentifier(NSString *value) {
	NSString *escaped = [value stringByReplacingOccurrencesOfString:@"]" withString:@"]]"];
	return [NSString stringWithFormat:@"[%@]", escaped];
}

static NSString *MADSchemaDotSplitIdentifier(NSString *value, NSString *(^component)(NSString *)) {
	if ([value rangeOfString:@"."].location == NSNotFound) return component(value);
	NSArray<NSString *> *parts = [value componentsSeparatedByString:@"."];
	NSMutableArray<NSString *> *quotedParts = [NSMutableArray arrayWithCapacity:parts.count];
	for (NSString *part in parts) {
		if (part.length > 0) [quotedParts addObject:component(part)];
	}
	return [quotedParts componentsJoinedByString:@"."];
}

/// Mirrors the identifier each driver's query compiler writes for an active
/// field alias.  The result column map records those exact strings.
static NSString *MADSchemaDriverIdentifier(NSString *value, MADDatabaseType type) {
	if (value.length == 0) return @"";
	switch (type) {
		case MADDatabaseTypeMySQL:
			return [NSString stringWithFormat:@"`%@`", value];
		case MADDatabaseTypeTDS:
		case MADDatabaseTypeMicrosoftSqlAzure:
			return MADSchemaDotSplitIdentifier(value, ^NSString *(NSString *part) {
				return MADSchemaBracketIdentifier(part);
			});
		case MADDatabaseTypePostgres:
			return MADSchemaDotSplitIdentifier(value, ^NSString *(NSString *part) {
				return MADSchemaDoubleQuotedIdentifier(part);
			});
		case MADDatabaseTypeSqlite3:
		default:
			return MADSchemaDoubleQuotedIdentifier(value);
	}
}

static void MADRecordQuerySchemaField(NSMutableDictionary<NSString *, RptqDatabaseSchemaField *> *fields,
									 NSMutableSet<NSString *> *ambiguous,
									 NSString *key,
									 RptqDatabaseSchemaField *field) {
	if (key.length == 0 || field == nil || [ambiguous containsObject:key]) return;
	RptqDatabaseSchemaField *existing = fields[key];
	if (existing != nil && existing != field &&
		(existing.identifier != field.identifier ||
		 existing.dataType != field.dataType ||
		 existing.decimals != field.decimals)) {
		[ambiguous addObject:key];
		[fields removeObjectForKey:key];
		return;
	}
	fields[key] = field;
}

+ (nullable NSDictionary<NSString *, RptqDatabaseSchemaField *> *)
	declaredSchemaFieldsForQueryIdentifier:(int64_t)queryIdentifier
								 document:(id <MADDocumentDataProtocol>)document {
	if (document == nil) return nil;
	RptqDocument *model = document.activeDocumentModel;
	if (model == nil) return nil;
	RptqQuery *query = nil;
	if (queryIdentifier == 0) {
		query = model.rootQuery ?: model.defaultDatabase.defaultQuery;
	} else {
		for (RptqDatabase *database in model.hasDatabaseSchemas) {
			for (RptqQuery *candidate in database.hasQueries) {
				if (candidate.identifier == queryIdentifier) { query = candidate; break; }
			}
			if (query != nil) break;
		}
		if (query == nil && model.rootQuery.identifier == queryIdentifier) query = model.rootQuery;
		if (query == nil && model.defaultDatabase.defaultQuery.identifier == queryIdentifier) {
			query = model.defaultDatabase.defaultQuery;
		}
	}
	if (query == nil) return nil;

	NSMutableDictionary<NSString *, RptqDatabaseSchemaField *> *fields = [NSMutableDictionary dictionary];
	NSMutableSet<NSString *> *ambiguous = [NSMutableSet set];
	if ([query isComposing]) {
		NSArray<RptqQueryField *> *outputs = [query orderedOutputFieldsWithError:NULL] ?: @[];
		for (RptqQueryField *output in outputs) {
			if (output.outputKey.length > 0 && output.databaseSchemaField != nil) {
				MADRecordQuerySchemaField(fields, ambiguous, output.outputKey, output.databaseSchemaField);
			}
		}
		return [fields copy];
	}

	MADDatabaseType dialect = MADDatabaseTypeUnknown;
	RptqDatabase *rptqDatabase = query.inDatabase;
	if (rptqDatabase != nil) {
		dialect = [rptqDatabase databaseType];
	}
	for (RptqQueryTable *queryTable in query.hasQueryTables) {
		NSString *alias = [queryTable queryAlias];
		if (alias.length == 0) alias = queryTable.alias;
		if (alias.length == 0) alias = queryTable.databaseSchemaTable.name;
		for (RptqQueryField *field in queryTable.hasQueryFields) {
			RptqDatabaseSchemaField *schemaField = field.databaseSchemaField;
			if (schemaField == nil) continue;
			NSString *name = schemaField.name ?: @"";
			if (alias.length > 0 && name.length > 0) {
				MADRecordQuerySchemaField(fields, ambiguous,
					[NSString stringWithFormat:@"%@.%@", alias, name], schemaField);
				MADRecordQuerySchemaField(fields, ambiguous,
					[NSString stringWithFormat:@"%@.%@",
						MADSchemaDoubleQuotedIdentifier(alias), MADSchemaDoubleQuotedIdentifier(name)], schemaField);
				MADRecordQuerySchemaField(fields, ambiguous,
					[NSString stringWithFormat:@"%@.%@",
						MADSchemaBacktickIdentifier(alias), MADSchemaBacktickIdentifier(name)], schemaField);
				MADRecordQuerySchemaField(fields, ambiguous,
					[NSString stringWithFormat:@"%@.%@",
						MADSchemaBracketIdentifier(alias), MADSchemaBracketIdentifier(name)], schemaField);
				MADRecordQuerySchemaField(fields, ambiguous,
					[NSString stringWithFormat:@"%@.%@",
						MADSchemaDriverIdentifier(alias, dialect), MADSchemaDriverIdentifier(name, dialect)], schemaField);
			}
			if (field.outputKey.length > 0) {
				MADRecordQuerySchemaField(fields, ambiguous, field.outputKey, schemaField);
			}
		}
	}
	return [fields copy];
}

static NSError *MADReportColumnMetadataMismatchError(NSString *reason) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = NSLocalizedString(
		@"The saved result's column metadata does not match the document definition. Refresh the report to rebuild it.",
		@"Error when a published result column's scale or metadata disagrees with the document's declared schema.");
	if (reason.length > 0) info[NSLocalizedFailureReasonErrorKey] = reason;
	return [NSError errorWithDomain: MADDocumentExecutionErrorDomain
							   code: MADDocumentExecutionErrorNotVerified
						   userInfo: info];
}

/// Compatibility between a document schema field's declared type and the
/// published column's logical type.  SQLite drivers infer temporal, bit and
/// other driver-specific types as their storage families (for example a
/// Date-typed schema field over a TEXT column publishes a String column), so
/// canonical representation families are compatible while Integer vs
/// Decimal/Number/String classification remains distinct.
static BOOL MADReportSchemaTypeCompatibleWithColumnType(MADDataType declaredType, MADDataType columnType) {
	if (declaredType == MADDataTypeUnknown || declaredType == MADDataTypeNull) return YES;
	if (declaredType == columnType) return YES;
	switch (declaredType) {
		case MADDataTypeDate:
		case MADDataTypeDateTime:
		case MADDataTypeTime:
		case MADDataTypeTimeStamp:
			return columnType == MADDataTypeString ||
				columnType == MADDataTypeDate || columnType == MADDataTypeDateTime ||
				columnType == MADDataTypeTime || columnType == MADDataTypeTimeStamp;
		case MADDataTypeYear:
			return columnType == MADDataTypeString || columnType == MADDataTypeYear ||
				columnType == MADDataTypeBit || columnType == MADDataTypeShort ||
				columnType == MADDataTypeInt24 || columnType == MADDataTypeInteger ||
				columnType == MADDataTypeLong || columnType == MADDataTypeLongLong ||
				columnType == MADDataTypeEnum;
		case MADDataTypeBit:
			return columnType == MADDataTypeBit || columnType == MADDataTypeNumber ||
				columnType == MADDataTypeShort || columnType == MADDataTypeInt24 ||
				columnType == MADDataTypeInteger || columnType == MADDataTypeLong ||
				columnType == MADDataTypeLongLong || columnType == MADDataTypeEnum;
		case MADDataTypeShort:
		case MADDataTypeInt24:
		case MADDataTypeInteger:
		case MADDataTypeLong:
		case MADDataTypeLongLong:
			return columnType == MADDataTypeShort || columnType == MADDataTypeInt24 ||
				columnType == MADDataTypeInteger || columnType == MADDataTypeLong ||
				columnType == MADDataTypeLongLong;
		case MADDataTypeFloat:
		case MADDataTypeDouble:
			return columnType == MADDataTypeFloat || columnType == MADDataTypeDouble ||
				columnType == MADDataTypeNumber;
		case MADDataTypeNumber:
			// Revision-5 documents can record a TEXT MAD_DECIMAL source field as
			// schema Number while their published column is Decimal.
			return columnType == MADDataTypeNumber || columnType == MADDataTypeFloat ||
				columnType == MADDataTypeDouble || columnType == MADDataTypeDecimal;
		case MADDataTypeDecimal:
			return columnType == MADDataTypeDecimal;
		case MADDataTypeString:
		case MADDataTypeVarChar:
		case MADDataTypeSet:
			return columnType == MADDataTypeString || columnType == MADDataTypeVarChar ||
				columnType == MADDataTypeSet;
		case MADDataTypeEnum:
			return columnType == MADDataTypeEnum || columnType == MADDataTypeString ||
				columnType == MADDataTypeShort || columnType == MADDataTypeInt24 ||
				columnType == MADDataTypeInteger || columnType == MADDataTypeLong ||
				columnType == MADDataTypeLongLong;
		case MADDataTypeGeometry:
			return columnType == MADDataTypeGeometry || columnType == MADDataTypeString ||
				columnType == MADDataTypeBlob || columnType == MADDataTypeImage;
		case MADDataTypeImage:
		case MADDataTypeBlob:
			return columnType == MADDataTypeBlob || columnType == MADDataTypeImage ||
				columnType == MADDataTypeGeometry;
		case MADDataTypeUnknown:
		case MADDataTypeNull:
			return YES;
	}
	return NO;
}

+ (BOOL)validateResultTable:(MADDataTableFast *)table
			queryIdentifier:(int64_t)queryIdentifier
				   document:(id <MADDocumentDataProtocol>)document
					  error:(NSError **)error {
	if (table == nil) return YES;
	if (document == nil) return YES;
	NSDictionary<NSString *, RptqDatabaseSchemaField *> *declared =
		[self declaredSchemaFieldsForQueryIdentifier: queryIdentifier
										   document: document];
	if (declared == nil) {
		if (queryIdentifier > 0) {
			if (error != NULL) {
				*error = MADReportColumnMetadataMismatchError([NSString stringWithFormat:
					NSLocalizedString(@"The result names node query %lld, but this document does not define that query.",
						@"Failure reason when a published node generation maps to a query identifier absent from the document definition; %lld is the query identifier."),
					(long long)queryIdentifier]);
			}
			return NO;
		}
		return YES;
	}
	if (declared.count == 0) return YES;
	for (NSString *physicalKey in table.columnKeys) {
		MADDataColumn *column = table.columns[physicalKey];
		if (column == nil) continue;
		NSString *identifier = column.identifier ?: column.fieldName;
		RptqDatabaseSchemaField *field = identifier != nil ? declared[identifier] : nil;
		if (field == nil && column.fieldName != nil) field = declared[column.fieldName];
		if (field == nil) continue;
		MADDataType declaredType = (MADDataType)field.dataType;
		MADDataType columnType = column.type;
		if (declaredType != MADDataTypeUnknown && declaredType != MADDataTypeNull) {
			if (!MADReportSchemaTypeCompatibleWithColumnType(declaredType, columnType)) {
				if (error != NULL) {
					*error = MADReportColumnMetadataMismatchError([NSString stringWithFormat:
						NSLocalizedString(@"Column '%1$@' records logical type %2$@ but the document declares %3$@.",
							@"Failure reason when a result column's logical type disagrees with the document schema field's declared type; %1$@ column key, %2$@ recorded type, %3$@ declared type."),
						identifier ?: @"?", NSStringFromMADDataType(columnType), NSStringFromMADDataType(declaredType)]);
				}
				return NO;
			}
		}
		MADDataType type = column.type;
		if (type != MADDataTypeDecimal && type != MADDataTypeNumber) continue;
		NSInteger declaredScale = field.decimals;
		if (declaredScale > 0 && column.dataPercision != declaredScale) {
			if (error != NULL) {
				*error = MADReportColumnMetadataMismatchError([NSString stringWithFormat:
					NSLocalizedString(@"Column '%1$@' records scale %2$d but the document declares scale %3$d.",
						@"Failure reason when a result column's recorded scale disagrees with the document schema field's declared decimals; %1$@ column key, %2$@ recorded scale, %3$@ declared scale."),
					identifier ?: @"?", (int)column.dataPercision, (int)declaredScale]);
			}
			return NO;
		}
	}
	return YES;
}

+ (nullable instancetype)sourceWithDocument:(id <MADDocumentDataProtocol>)document
									  query:(nullable RptqQuery *)query
									  error:(NSError * _Nullable __autoreleasing *)error {
	// The report's layout/result root, or no explicit node, reads the document the way
	// it always has.  An ordinary report has no composed root, so its single/default
	// query is the root here too -- otherwise a no-`query` read would look for a node
	// result that an ordinary refresh never publishes.
	if (query == nil || [query isLayoutRootInDocument: document.activeDocumentModel]) {
		return [self sourceWithDocument:document error:error];
	}

	MADDataResult *result = document.nodeResults[@(query.identifier)];
	if (result == nil) {
		if (error != NULL) *error = [self errorForUnrefreshedNode: query];
		return nil;
	}

	MADReportExportSource *source = [[MADReportExportSource alloc] init];
	source.document = document;
	source.result = result;
	if (![source registerProtectedResultWithError: error]) return nil;
	source.sql = @"<node>";

	// The node's committed columns, keyed by their logical identifier (the same
	// physical → logical mapping the root source does): the c<hash> table keys are
	// storage, the column.identifier is the field key the SELECT list wrote.
	MADDataTableFast *table = result.dataTable;
	NSMutableArray <NSString *> *columnKeys = [NSMutableArray arrayWithCapacity: table.columnKeys.count];
	for (NSString *tableColumnKey in table.columnKeys) {
		MADDataColumn *column = table.columns[tableColumnKey];
		[columnKeys addObject: column.identifier ?: tableColumnKey];
	}
	NSMutableDictionary <NSString *, RptqDatabaseSchemaField *> *fields = [NSMutableDictionary dictionary];

	if ([query isComposing]) {
		source.driverName = @"composed";
		NSArray <RptqQueryField *> *outputs = [query orderedOutputFieldsWithError:NULL] ?: @[];
		for (RptqQueryField *output in outputs) {
			if (output.outputKey != nil) fields[output.outputKey] = output.databaseSchemaField;
		}
		if (columnKeys.count == 0) {
			for (RptqQueryField *output in outputs) {
				if (output.outputKey != nil) [columnKeys addObject:output.outputKey];
			}
		}
	} else {
		RptqDatabase *database = query.inDatabase;
		source.driverName = database.databaseDriverType ?: @"";
		for (RptqQueryTable *table in query.hasQueryTables) {
			NSString *alias = table.alias.length > 0 ? table.alias : (table.databaseSchemaTable.name ?: @"");
			for (RptqQueryField *field in table.hasQueryFields) {
				NSString *name = field.databaseSchemaField.name ?: @"";
				if (name.length == 0) continue;
				NSString *key = alias.length > 0 ? [NSString stringWithFormat:@"%@.%@", alias, name] : name;
				fields[key] = field.databaseSchemaField;
			}
		}
	}
	// Node-scoped exports resolve each published column identifier to its
	// declared schema field, so declared decimal scale and metadata apply to a
	// selected node exactly as they do to the root (the alias-keyed map above
	// spells names without the logical column identifier's quoting).
	NSDictionary<NSString *, RptqDatabaseSchemaField *> *declared =
		[self declaredSchemaFieldsForQueryIdentifier: query.identifier document: document];
	if (declared.count > 0) {
		for (NSString *columnKey in columnKeys) {
			RptqDatabaseSchemaField *field = declared[columnKey];
			if (field != nil) fields[columnKey] = field;
		}
	}

	source.columnKeys = columnKeys;
	source.schemaFields = fields;
	return source;
}

/// The export source for a composed document: the committed root's columns and
/// rows, and the persisted output projection's schema fields.  The root result's
/// columns are keyed by the output keys the composer wrote, which is the order the
/// document persists.
+ (instancetype)composedSourceWithDocument:(id <MADDocumentDataProtocol>)document
									 error:(NSError * _Nullable __autoreleasing *)error {

	RptqDocument *model = document.activeDocumentModel;
	NSArray <RptqQueryField *> *outputs = [model orderedCompositionOutputsWithError: error];
	if (outputs == nil) return nil;

	MADReportExportSource *source = [[MADReportExportSource alloc] init];
	source.document = document;
	source.result = document.currentResult;
	if (![source registerProtectedResultWithError: error]) return nil;
	if (source.result == nil) {
		source.fallbackTable = document.dataTable;
		source.fallbackRowCount = document.numberOfResults;
	}
	source.driverName = @"composed";
	// The root has no single SQL statement the way an ordinary query does; a reader
	// dispatches on the document's composition, not on this description.
	source.sql = @"<composed root>";

	MADDataTableFast *table = source.result != nil ? source.result.dataTable : source.fallbackTable;
	NSMutableArray <NSString *> *columnKeys = [NSMutableArray arrayWithCapacity: table.columnKeys.count];
	for (NSString *tableColumnKey in table.columnKeys) {
		MADDataColumn *column = table.columns[tableColumnKey];
		[columnKeys addObject: column.identifier ?: tableColumnKey];
	}
	// A root with no published result still describes its projection from the
	// persisted outputs, so an empty composed export is shaped, not absent.
	if (columnKeys.count == 0) {
		for (RptqQueryField *output in outputs) {
			[columnKeys addObject: output.outputKey];
		}
	}
	source.columnKeys = columnKeys;

	NSMutableDictionary <NSString *, RptqDatabaseSchemaField *> *fields =
		[NSMutableDictionary dictionaryWithCapacity: outputs.count];
	for (RptqQueryField *output in outputs) {
		fields[output.outputKey] = output.databaseSchemaField;
	}
	source.schemaFields = fields;

	return source;
}

+ (nullable instancetype)verifiedSourceWithTable:(MADDataTableFast *)table
										   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (table == nil || !table.isVerifiedResult) {
		if (error != NULL) {
			NSString *message = NSLocalizedString(@"The export source requires a verified result table.", @"Error when a verified export source is created without a verified result table.");
			*error = [NSError errorWithDomain: @"MADReportExport"
										 code: 7
									 userInfo: @{ NSLocalizedDescriptionKey: message }];
		}
		return nil;
	}
	MADReportExportSource *source = [[MADReportExportSource alloc] init];
	// No document query or independent pin is consulted for verified rows.
	source.document = (id <MADDocumentDataProtocol>)[NSNull null];
	source.result = nil;
	source.fallbackTable = table;
	source.fallbackRowCount = table.numberOfRows;
	source.driverName = @"";
	source.sql = @"<verified>";
	NSMutableArray <NSString *> *columnKeys = [NSMutableArray arrayWithCapacity: table.columnKeys.count];
	for (NSString *tableColumnKey in table.columnKeys) {
		MADDataColumn *column = table.columns[tableColumnKey];
		[columnKeys addObject: column.identifier ?: tableColumnKey];
	}
	source.columnKeys = columnKeys;
	source.schemaFields = @{};
	source.verifiedSource = YES;
	source.verifiedFullStreamRequiresFreshContentVerification = YES;
	return source;
}

+ (nullable instancetype)verifiedSourceWithTable:(MADDataTableFast *)table
										document:(id <MADDocumentDataProtocol>)document
										   query:(nullable RptqQuery *)query
				fullStreamFreshContentVerification:(BOOL)fullStreamFreshContentVerification
										   error:(NSError * _Nullable __autoreleasing * _Nullable)error {
	if (table == nil || !table.isVerifiedResult) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADReportExport"
										 code: 7
									 userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"The export source requires a verified result table.", @"Error when a verified export source is created without a verified result table.") }];
		}
		return nil;
	}
	if (document == nil || document.activeDocumentModel == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADReportExport"
										 code: 8
									 userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"The verified result source requires a document definition binding.", @"Error when a verified export source is created without a document definition.") }];
		}
		return nil;
	}
	RptqDocument *model = document.activeDocumentModel;
	BOOL root = query == nil || [query isLayoutRootInDocument: model];
	int64_t queryIdentifier = root ? 0 : query.identifier;
	NSDictionary<NSString *, RptqDatabaseSchemaField *> *declared =
		[self declaredSchemaFieldsForQueryIdentifier: queryIdentifier document: document];
	if (declared == nil) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADReportExport"
										 code: 8
									 userInfo: @{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The verified result cannot be bound to a query the document does not define.", @"Error when a verified result column cannot be bound to a document query declaration.") }];
		}
		return nil;
	}
	if (![self validateResultTable: table queryIdentifier: queryIdentifier document: document error: error]) {
		return nil;
	}
	NSMutableArray <NSString *> *columnKeys = [NSMutableArray arrayWithCapacity: table.columnKeys.count];
	NSMutableDictionary <NSString *, RptqDatabaseSchemaField *> *fields =
		[NSMutableDictionary dictionaryWithCapacity: table.columnKeys.count];
	for (NSString *tableColumnKey in table.columnKeys) {
		MADDataColumn *column = table.columns[tableColumnKey];
		NSString *identifier = column.identifier ?: tableColumnKey;
		RptqDatabaseSchemaField *field = declared[identifier];
		if (field == nil && column.fieldName != nil) field = declared[column.fieldName];
		if (field == nil) {
			if (error != NULL) {
				*error = [NSError errorWithDomain: @"MADReportExport"
											 code: 8
										 userInfo: @{ NSLocalizedDescriptionKey:
					[NSString stringWithFormat:
						@"The verified result column '%@' does not match the document query declaration.", identifier] }];
			}
			return nil;
		}
		[columnKeys addObject: identifier];
		fields[identifier] = field;
	}
	MADReportExportSource *source = [[MADReportExportSource alloc] init];
	source.document = document;
	source.result = nil;
	source.fallbackTable = table;
	source.fallbackRowCount = table.numberOfRows;
	source.columnKeys = columnKeys;
	source.schemaFields = fields;
	source.verifiedSource = YES;
	source.verifiedFullStreamRequiresFreshContentVerification = fullStreamFreshContentVerification;
	if (root) {
		if (model.rootQuery != nil) {
			source.driverName = @"composed";
			source.sql = @"<composed root>";
		} else {
			NSError *sqlError = nil;
			NSString *sql = [document.mainQuery copySQLWithManagedObjectContext: document.storeContext error: &sqlError];
			if (sql.length == 0) {
				if (error != NULL) {
					*error = sqlError ?: [NSError errorWithDomain: @"MADReportExport"
															  code: 2
														  userInfo: @{ NSLocalizedDescriptionKey:
						NSLocalizedString(@"The document's query generated no SQL.", @"Error when the document query produced no SQL to export.") }];
				}
				return nil;
			}
			source.driverName = [self driverNameForDocument: document];
			source.sql = sql;
		}
	} else if ([query isComposing]) {
		source.driverName = @"composed";
		source.sql = @"<node>";
	} else {
		RptqDatabase *database = query.inDatabase;
		source.driverName = database.databaseDriverType ?: @"";
		source.sql = @"<node>";
	}
	return source;
}

+ (NSString *)driverNameForDocument:(id <MADDocumentDataProtocol>)document {
	for (RptqDatabase *schema in document.activeDocumentModel.hasDatabaseSchemas) {
		if (schema.databaseDriverType.length > 0) {
			return schema.databaseDriverType;
		}
	}
	return @"";
}


- (MADDataType)exactDataTypeForColumn:(NSString *)columnKey {
	RptqDatabaseSchemaField *field = self.schemaFields[columnKey];
	MADDataType schemaType = field != nil ? (MADDataType)field.dataType : MADDataTypeUnknown;
	MADDataTableFast *table = self.result != nil ? self.result.dataTable : self.fallbackTable;
	MADDataColumn *column = MADReportResultColumnForKey(table, columnKey);
	MADDataType columnType = column != nil ? column.type : MADDataTypeUnknown;
	// A verified result column that itself declares exact Decimal storage is the
	// authoritative proof for an ambiguous Number schema field (revision-5 documents
	// saved before the schema mapping was corrected).  A Number result column stays
	// approximate Number.
	if (columnType == MADDataTypeDecimal &&
		(schemaType == MADDataTypeNumber || schemaType == MADDataTypeUnknown)) {
		return MADDataTypeDecimal;
	}
	if (schemaType != MADDataTypeUnknown) return schemaType;
	return columnType;
}

- (NSString *)exactColumnType:(NSString *)columnKey {
	MADDataType dataType = [self exactDataTypeForColumn: columnKey];
	if (dataType == MADDataTypeUnknown) return nil;
	return MADReportExportTypeName(dataType);
}

+ (NSString *)encodingNameForDataType:(MADDataType)dataType {
	switch (dataType) {
		case MADDataTypeDecimal:
			return @"decimal-string";
		case MADDataTypeBit:
			return @"boolean";
		case MADDataTypeBlob:
		case MADDataTypeImage:
		case MADDataTypeGeometry:
			return @"base64";
		case MADDataTypeInteger:
		case MADDataTypeInt24:
		case MADDataTypeLong:
		case MADDataTypeLongLong:
		case MADDataTypeShort:
		case MADDataTypeYear:
			return @"integer";
		case MADDataTypeFloat:
		case MADDataTypeDouble:
		case MADDataTypeNumber:
			return @"number";
		default:
			return @"string";
	}
}

- (NSString *)columnEncoding:(NSString *)columnKey {
	return [MADReportExportSource encodingNameForDataType: [self exactDataTypeForColumn: columnKey]];
}

- (NSInteger)columnScale:(NSString *)columnKey {
	RptqDatabaseSchemaField *field = self.schemaFields[columnKey];
	if (field != nil) {
		return field.decimals > 0 ? (NSInteger)field.decimals : 0;
	}
	MADDataTableFast *table = self.result != nil ? self.result.dataTable : self.fallbackTable;
	MADDataColumn *column = MADReportResultColumnForKey(table, columnKey);
	if (column != nil && column.dataPercision > 0) return (NSInteger)column.dataPercision;
	return 0;
}

- (NSString *)exactJSONTokenForValue:(id)value
						   columnKey:(NSString *)columnKey
							isQuoted:(BOOL *)outQuoted
							   error:(NSError * __autoreleasing *)error {
	if (outQuoted != NULL) *outQuoted = NO;
	if (error != NULL) *error = nil;
	if (value == nil || value == [NSNull null]) return @"null";
	MADDataType dataType = [self exactDataTypeForColumn: columnKey];
	if (dataType == MADDataTypeDecimal) {
		NSString *text = MADReportExactDecimalText(value, [self columnScale: columnKey], columnKey, error);
		if (text == nil) return nil;
		if (outQuoted != NULL) *outQuoted = YES;
		return text;
	}
	if (dataType == MADDataTypeBit) {
		if (![value isKindOfClass: [NSNumber class]]) {
			if (error != NULL) *error = MADReportExactValueError(columnKey, NSLocalizedString(@"The Boolean column received a non-Boolean value.", @"Exact export failure when a Boolean column holds another class."));
			return nil;
		}
		NSNumber *number = (NSNumber *)value;
		if (!MADNumberIsBoolean(number)) {
			NSError *integerError = nil;
			NSString *digits = MADReportExactIntegerDigits(number, &integerError);
			if (digits != nil && ([digits isEqualToString: @"0"] || [digits isEqualToString: @"1"])) {
				return [digits isEqualToString: @"1"] ? @"true" : @"false";
			}
			if (error != NULL) *error = MADReportExactValueError(columnKey, NSLocalizedString(@"The Boolean value is not 0 or 1.", @"Exact export failure when a Boolean column holds a value other than true/false."));
			return nil;
		}
		return number.boolValue ? @"true" : @"false";
	}
	if (MADReportIntegerDataType(dataType)) {
		NSError *integerError = nil;
		NSString *digits = MADReportExactIntegerDigits(value, &integerError);
		if (digits == nil) {
			if (error != NULL) {
				*error = MADReportExactValueError(columnKey, integerError.localizedFailureReason
					?: NSLocalizedString(@"The value is not an exact integer.", @"Exact export failure when an integer column holds another value."));
			}
			return nil;
		}
		if (MADReportExactIntegerDigitsAreSafe(digits)) return digits;
		if (outQuoted != NULL) *outQuoted = YES;
		return digits;
	}
	if (dataType == MADDataTypeFloat || dataType == MADDataTypeDouble || dataType == MADDataTypeNumber) {
		if (![value isKindOfClass: [NSNumber class]]) {
			if (error != NULL) *error = MADReportExactValueError(columnKey, NSLocalizedString(@"The numeric column received a non-numeric value.", @"Exact export failure when a numeric column holds another class."));
			return nil;
		}
		NSNumber *number = (NSNumber *)value;
		if ([number isKindOfClass: [NSDecimalNumber class]]) {
			NSString *spelled = [(NSDecimalNumber *)number stringValue];
			NSString *canonical = spelled != nil && !MADDecimalStringIsNonFinite(spelled) ? MADDecimalCanonicalString(spelled) : nil;
			if (canonical == nil) {
				if (error != NULL) *error = MADReportExactValueError(columnKey, NSLocalizedString(@"The numeric value is not finite.", @"Exact export failure when an approximate number is non-finite."));
				return nil;
			}
			return canonical;
		}
		const char *type = number.objCType;
		if (type != NULL && (type[0] == 'f' || type[0] == 'd')) {
			double numeric = number.doubleValue;
			if (!isfinite(numeric)) {
				if (error != NULL) *error = MADReportExactValueError(columnKey, NSLocalizedString(@"The numeric value is not finite.", @"Exact export failure when an approximate number is non-finite."));
				return nil;
			}
		}
		return [MADReportExportSource stringForNumber: number];
	}
	if (MADReportBinaryDataType(dataType)) {
		if (![value isKindOfClass: [NSData class]]) {
			if (error != NULL) *error = MADReportExactValueError(columnKey, NSLocalizedString(@"The binary column received a non-binary value.", @"Exact export failure when a binary column holds another class."));
			return nil;
		}
		if (outQuoted != NULL) *outQuoted = YES;
		return [value base64EncodedStringWithOptions: 0] ?: @"";
	}
	NSString *text = [self stringForValue: value columnKey: columnKey];
	if (text == nil) text = @"";
	if (outQuoted != NULL) *outQuoted = YES;
	return text;
}

- (id)exactJSONValueForValue:(id)value
				   columnKey:(NSString *)columnKey
					   error:(NSError * __autoreleasing *)error {
	BOOL quoted = NO;
	NSString *token = [self exactJSONTokenForValue: value columnKey: columnKey isQuoted: &quoted error: error];
	if (token == nil) return nil;
	if (quoted) return token;
	if ([token isEqualToString: @"null"]) return [NSNull null];
	MADDataType dataType = [self exactDataTypeForColumn: columnKey];
	if (dataType == MADDataTypeBit) {
		return [token isEqualToString: @"true"] ? @YES : @NO;
	}
	if (MADReportIntegerDataType(dataType)) {
		// An unsafe integer was quoted so JSON consumers that binary-collapse
		// numbers cannot lose it; keep it a string in the protocol response too.
		if (quoted) return token;
		long long integer = 0;
		const char *text = token.UTF8String;
		if (text != NULL) {
			char *end = NULL;
			errno = 0;
			integer = strtoll(text, &end, 10);
			if (errno == 0 && end != NULL && *end == '\0') return @(integer);
		}
		return token;
	}
	return @([token doubleValue]);
}

#pragma mark - Columns

- (RptqDatabaseSchemaField *)fieldForColumn:(NSString *)columnKey {
	return self.schemaFields[columnKey];
}

- (NSString *)columnName:(NSString *)columnKey {
	NSString *name = [self fieldForColumn: columnKey].name;
	return name.length > 0 ? name : columnKey;
}

- (NSString *)columnTable:(NSString *)columnKey {
	NSString *table = [self fieldForColumn: columnKey].inTable.name;
	return table.length > 0 ? table : nil;
}

- (NSString *)columnType:(NSString *)columnKey {
	RptqDatabaseSchemaField *field = [self fieldForColumn: columnKey];
	if (field != nil) {
		return MADReportExportTypeName(field.dataType);
	}
	// The stored column, when the document does not name the schema field: the table
	// keys its columns by the c<hash> name, so the field key is looked up first.
	MADDataTableFast *table = self.result != nil ? self.result.dataTable : self.fallbackTable;
	NSString *tableColumnKey = [table columnKeyForColumnName: columnKey];
	MADDataColumn *column = tableColumnKey != nil ? table.columns[tableColumnKey] : nil;
	return column != nil ? MADReportExportTypeName(column.type) : nil;
}

#pragma mark - Rows

- (NSUInteger)numberOfRows {
	if (self.result != nil) return self.result.numberOfRows;
	return self.fallbackRowCount;
}

- (NSUInteger)enumerableRowCount {
	MADDataTableFast *table = self.result != nil ? self.result.dataTable : self.fallbackTable;
	if (table == nil || table.columns.count == 0) return 0;
	return self.numberOfRows;
}

- (NSEnumerator <NSDictionary <NSString *, id> *> *)rowEnumerator {
	MADDataTableFast *table = self.result != nil ? self.result.dataTable : self.fallbackTable;
	return [table objectEnumerator];
}

- (nullable MADReportRowReader *)rowReaderFromRow:(NSUInteger)offset
											limit:(NSUInteger)limit
											error:(NSError * _Nullable __autoreleasing *)error {
	if (self.result.rowDatabaseURL != nil &&
		![[NSFileManager defaultManager] fileExistsAtPath: self.result.rowDatabaseURL.path]) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: @"MADReportExport" code: 5
									 userInfo: @{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The pinned report generation is no longer available.", @"Error when a pinned generation's row database disappeared before it could be read.") }];
		}
		return nil;
	}
	MADDataTableFast *table = self.result != nil ? self.result.dataTable : self.fallbackTable;
	if (table == nil || table.columns.count == 0) return nil;
	NSUInteger effectiveLimit = limit;
	if (self.verifiedSource && !self.verifiedFullStreamRequiresFreshContentVerification &&
		limit == NSNotFound && offset == 0 && self.result == nil) {
		// The delivery boundary already performed fresh whole-entry content
		// verification for this entry epoch.  Enumerate the observed row set
		// without asking the table for another full-file fresh verification.
		effectiveLimit = table.numberOfRows;
	}
	MADDataTableObjectEnumerator *enumerator =
		[table objectEnumeratorFromRow: offset limit: effectiveLimit error: error];
	if (enumerator == nil) return nil;
	MADReportRowReader *reader = [[MADReportRowReader alloc] init];
	reader.enumerator = enumerator;
	return reader;
}

#pragma mark - Values

- (NSString *)stringForValue:(id)value {
	if (value == nil || value == [NSNull null]) return @"";
	if ([value isKindOfClass: [NSString class]]) return value;
	if ([value isKindOfClass: [NSNumber class]]) return [MADReportExportSource stringForNumber: (NSNumber *)value];
	if ([value isKindOfClass: [NSDate class]]) return [MADReportExportSource stringForDate: value];
	if ([value isKindOfClass: [NSData class]]) return [value base64EncodedStringWithOptions: 0];
	return [value description];
}

- (NSString *)stringForValue:(id)value columnKey:(NSString *)columnKey {
	NSString *text = [self stringForValue: value];
	if (![value isKindOfClass: [NSNumber class]]) return text;
	RptqDatabaseSchemaField *field = self.schemaFields[columnKey];
	if (field == nil || field.decimals <= 0) return text;
	return MADQueryStringAtScale(text, field.decimals);
}

+ (NSString *)stringForNumber:(NSNumber *)number {
	if ([number isKindOfClass: [NSDecimalNumber class]]) {
		// NSDecimalNumber is an NSNumber whose objCType is "d"; reading it through
		// doubleValue would lose the exact decimal digits the drivers preserved.
		// GNUstep spells large decades with an exponent, so canonicalize back to
		// plain decimal text without rounding.
		NSString *spelled = [(NSDecimalNumber *)number stringValue];
		NSString *canonical = spelled != nil ? MADDecimalCanonicalString(spelled) : nil;
		return canonical ?: spelled ?: @"";
	}
	const char *type = number.objCType;
	if (type != NULL && (*type == 'd' || *type == 'f')) {
		double value = number.doubleValue;
		if (value == floor(value) && fabs(value) < 1e15) {
			// An integral real prints without a fraction, so a JSON reader sees 3 where
			// the value is exactly 3 rather than 3.0000000000000004.
			return [[NSString alloc] initWithFormat: @"%.0f", value];
		}
		// 15 significant digits round-trip most doubles and read well; when they do
		// not, 17 do.  printf, not NSNumber -description: the C locale is the same on
		// both platforms, and no locale can move the decimal point.
		char buffer[64];
		snprintf(buffer, sizeof(buffer), "%.15g", value);
		if (strtod(buffer, NULL) != value) {
			snprintf(buffer, sizeof(buffer), "%.17g", value);
		}
		NSString *spelled = [NSString stringWithUTF8String: buffer];
		return spelled ?: @"";
	}
	return [[NSString alloc] initWithFormat: @"%lld", number.longLongValue];
}

+ (NSString *)stringForDate:(NSDate *)date {
	// Computed from the epoch rather than through NSDateFormatter: the locale must not
	// reach a contract's bytes, and gmtime_r is the same everywhere.
	time_t seconds = (time_t)date.timeIntervalSince1970;
	struct tm parts;
	gmtime_r(&seconds, &parts);
	return [[NSString alloc] initWithFormat: @"%04d-%02d-%02dT%02d:%02d:%02dZ",
			parts.tm_year + 1900, parts.tm_mon + 1, parts.tm_mday,
			parts.tm_hour, parts.tm_min, parts.tm_sec];
}

@end
