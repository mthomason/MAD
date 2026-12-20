//
//  MADDocumentObjectDataReference.m
//  MAD
//
//  Created by Michael on 1/16/17.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADDocumentObjectDataReference.h"
#import "MADImageResource.h"
#import "MADValueProvider.h"
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADAggregateDiagnostics.h>
#import <MADFoundation/MADDataColumn.h>
#include <math.h>
#import "RptqDocumentElement+Extras.h"
#import "RptqDocumentElementAggregate.h"
#import "RptqTextStyle.h"
#import "RptqAlignment.h"
#import "RptqQueryTable+Extras.h"
#import "RptqQueryField.h"
#import "RptqDatabaseSchemaField.h"
#import "RptqDocumentElementImage.h"
#import "RptqDocumentElementLabel.h"
#import "RptqDocumentElementLabelDataField.h"
#import "RptqDocumentElementGroupKey.h"
#import "RptqQueryField+Extras.h"
#import "RptqQueryTable+Extras.h"
#import "RptqDatabaseSchemaField+Extras.h"
#import "RptqDocumentElement+Extras.h"
#import "RptqDocumentElementBarcode+Extras.h"
#import "RptqDocumentSection.h"
#import "RptqDocumentSectionRows.h"
#import "RptqDocument.h"
#import "RptqDocument+Extras.h"
#import "RptqDatabase+Extras.h"
#import "RptqQuery.h"
#import "RptqQuery+Extras.h"
#import "RptqQueryGroup.h"
#import "MADElementStylizedText.h"
#import "MADAggregateFunctionGroupByType.h"
#import "MADAggregateFunctionType.h"
#import "MADDocumentObjectType.h"
#import "MADPrintPageRendererDataSource.h"
#import "MADReportFormatter.h"
#import "MADDocumentObjectDataReferenceBarcode.h"
#import <MADFoundation/madlog.h>

#import <MADAPI/MADDatabase.h>
#import <MADSqlite3/MADDataTableFast.h>
#import <Foundation/NSString.h>
#import <Foundation/NSDictionary.h>

@interface MADDocumentObjectDataReference ()
@property (readwrite, nonatomic, nullable, weak) NSObject <MADPrintPageRendererDataSourceProtocol> *datasource;
@property (readwrite, nonatomic, nullable, weak) NSObject <MADDocumentObjectDataReferenceProtocol> *delegate;
@property (readwrite, nonatomic, strong, nullable) MADImageResourceStore *imageResourceStore;
- (nullable MADDatabase *)databaseForQueryField:(nullable RptqQueryField *)field;
- (nullable MADDatabase *)databaseForQuery:(nullable RptqQuery *)query;
@end

@interface MADDocumentObjectDataReferenceLabelStatic ()
@property (nonatomic, readonly) RptqDocumentElementLabel *item;
@end

@interface MADDocumentObjectDataReferenceLabelDynamic ()
@property (nonatomic, readonly) RptqDocumentElementLabelDataField *item;
@end

@interface MADDocumentObjectDataReferenceAggregate ()
@property (nonatomic, readonly) RptqDocumentElementAggregate *item;
@end

@interface MADDocumentObjectDataReferenceImage ()
@property (nonatomic, readonly) RptqDocumentElementImage *item;
@end

@interface MADDocumentObjectDataReferenceGroupKey ()
@property (nonatomic, readonly) RptqDocumentElementGroupKey *item;
@end

// Render-scoped field metadata for a dynamic data label: the resolved public
// field key, its effective data type (including legacy Number -> Decimal
// recovery from a materialized result column) and the schema decimal scale.
// MADReportPageBuilder owns one instance per stable element definition and
// applies it to each placement's reference; it is never attached to the shared
// document model, so its lifetime is bounded by the builder's prepared-definition
// cache and cleared on any definition/context/result/table/node change.
@interface MADPreparedFieldMetadata : NSObject
@property (nonatomic, copy, nullable) NSString *fieldKey;
@property (nonatomic, assign) MADDataType dataType;
@property (nonatomic, assign) NSInteger decimals;
@end

@implementation MADPreparedFieldMetadata
@end

@implementation MADDocumentObjectDataReference

+ (instancetype)newDocumentObjectDataReference:(NSObject <MADPrintPageRendererDataSourceProtocol> *)datasource
									  delegate:(NSObject <MADDocumentObjectDataReferenceProtocol> *)delegate
										  page:(NSUInteger)page
										  item:(__kindof RptqDocumentElement *)element
										itemID:(NSUInteger)itemID {
	__kindof MADDocumentObjectDataReference *result;
	switch (element.type) {
		case MADPrintPageElementTypeAggregate:
			result = [[MADDocumentObjectDataReferenceAggregate alloc] initWithDataSource:datasource
																				delegate:delegate
																					page:page
																					item:element
																				  itemID:itemID];
			break;
		case MADPrintPageElementTypeImage:
			result = [[MADDocumentObjectDataReferenceImage alloc] initWithDataSource:datasource
																			delegate:delegate
																				page:page
																				item:element
																			  itemID:itemID];
			break;
		case MADPrintPageElementTypeLabelDynamic:
			result = [[MADDocumentObjectDataReferenceLabelDynamic alloc] initWithDataSource:datasource
																				   delegate:delegate
																					   page:page
																					   item:element
																					 itemID:itemID];
			break;
		case MADPrintPageElementTypeLabelStatic:
			result = [[MADDocumentObjectDataReferenceLabelStatic alloc] initWithDataSource:datasource
																				  delegate:delegate
																					  page:page
																					  item:element
																					itemID:itemID];
			break;
		case MADPrintPageElementTypeGroupKey:
			result = [[MADDocumentObjectDataReferenceGroupKey alloc] initWithDataSource:datasource
																				delegate:delegate
																					page:page
																					item:element
																				  itemID:itemID];
			break;
		case MADPrintPageElementTypeBarcode:
			result = [[MADDocumentObjectDataReferenceBarcode alloc] initWithDataSource:datasource
																			  delegate:delegate
																				  page:page
																				  item:element
																				itemID:itemID];
			break;
		case MADPrintPageElementTypeWhtiespace:
		default:
			result = [[self alloc] initWithDataSource:datasource delegate:delegate
												 page:page item:element itemID:itemID];
			break;
	}
	return result;
}

- (void)dealloc {
	[_fontDescriptors removeAllObjects];
}

// Render-internal hooks used by MADReportPageBuilder's prepared-definition cache.
// The base reference has no per-placement-field metadata; the dynamic data label
// overrides them.
- (nullable id)preparedFieldMetadataSnapshot {
	return nil;
}

- (void)applyPreparedFieldMetadata:(nullable id)metadata {
	(void)metadata;
}

- (instancetype)initWithDataSource:(NSObject <MADPrintPageRendererDataSourceProtocol> *)datasource
						  delegate:(NSObject <MADDocumentObjectDataReferenceProtocol> *)delegate
							  page:(NSUInteger)page
							  item:(__kindof RptqDocumentElement *)item
							itemID:(NSUInteger)itemID {
	if (self = [super init]) {
		
		self.datasource = datasource;
		self.delegate = delegate;
		self.item = item;
		self.detailRowId = itemID;
		self.pageIndex = page;
		
	}
	return self;
}


- (id)copyWithZone:(NSZone *)zone {
	typeof(self) copy = [[self.class allocWithZone:zone] init];
	copy.item = _item;
	copy.detailRowId = _detailRowId;
	copy.pageIndex = _pageIndex;
	copy.datasource = _datasource;
	return copy;
}

- (MADPrintPageElementType)type {
	return self.item.documentObjectType;
}

- (NSDictionary <NSString *, id> *)fontAttributes {
	return [self.delegate fontAttributes:self];
}

- (NSString *)formattedString:(MADDataType)dataType forValue:(id)value {
	NSString *result = [self.item formattedString:dataType forValue:value];
	return result != nil ? result : @"";
}

- (MADDataType)resolvedDataTypeForQueryField:(RptqQueryField *)field
									fieldKey:(NSString *)fieldKey {
	if (field == nil) return MADDataTypeUnknown;
	RptqDatabaseSchemaField *schemaField = field.databaseSchemaField;
	// A nil schema field answered 0 (MADDataTypeBit) through messaging nil before
	// this helper existed; keep that edge identical.
	if (schemaField == nil) return (MADDataType)0;
	MADDataType declared = (MADDataType)schemaField.dataType;
	if (declared != MADDataTypeNumber) return declared;
	NSObject <MADPrintPageRendererDataSourceProtocol> *datasource = self.datasource;
	if (datasource == nil) return declared;
	NSString *key = fieldKey;
	if (key.length == 0) key = field.outputKey;
	if (key.length == 0) return declared;
	MADDataTableFast *table = datasource.dataTable;
	if (table == nil) return declared;
	MADDataColumn *column = nil;
	for (NSString *candidateKey in table.columnKeys) {
		MADDataColumn *candidate = table.columns[candidateKey];
		if ([candidate.identifier isEqualToString: key] ||
			[candidate.fieldName isEqualToString: key]) {
			column = candidate;
			break;
		}
	}
	// Only a result column that itself declares exact Decimal storage proves the
	// schema's Number spelling is the stale revision-5 document mapping.  A Number
	// column is a legacy approximate value and stays Number.
	if (column != nil && column.type == MADDataTypeDecimal) return MADDataTypeDecimal;
	return declared;
}

- (nullable MADDatabase *)databaseForQueryField:(nullable RptqQueryField *)field {
	if (field == nil) return self.datasource.database;
	RptqQuery *query = field.inQueryTable.inQuery;
	return [self.datasource.reportFormatter databaseForQuery: query] ?: self.datasource.database;
}

- (nullable MADDatabase *)databaseForQuery:(nullable RptqQuery *)query {
	return [self.datasource.reportFormatter databaseForQuery: query] ?: self.datasource.database;
}

- (nullable NSString *)valueFieldKeyForQueryField:(nullable RptqQueryField *)field {
	if (field == nil) return nil;
	// A composed document's root fields persist an explicit output key, and the
	// composed result table is keyed by those output keys -- not by a source-table
	// alias the way an ordinary query's columns are.  Reading the alias here would
	// resolve to nothing and render the detail band blank, or worse, if two sources
	// name a field the same, to the wrong source's value.  An explicit key is
	// final: it never falls back to an alias key when the lookup misses.
	NSString *outputKey = field.outputKey;
	if (outputKey != nil && outputKey.length > 0) {
		return outputKey;
	}
	RptqDatabaseSchemaField *schemaField = field.databaseSchemaField;
	NSString *fieldName = schemaField.name;
	RptqQueryTable *queryTable = field.inQueryTable;
	NSString *queryAlias = [queryTable queryAlias];
	if (fieldName.length == 0 || queryAlias.length == 0) return nil;
	MADDatabase *database = [self databaseForQueryField: field];
	if (database == nil) return nil;
	return [database queryKey: fieldName
						table: queryAlias];
}

@end

MADValueResolutionStatus MADResolveRowValue(NSDictionary<NSString *, id> *rowData,
											NSString *fieldKey,
											id __autoreleasing *value) {
	if (value != NULL) *value = nil;
	if (rowData == nil || fieldKey == nil) return MADValueResolutionStatusAbsent;
	id found = [rowData objectForKey: fieldKey];
	if (found == nil) return MADValueResolutionStatusAbsent;
	if (value != NULL) *value = found;
	if ([found isKindOfClass: [NSNull class]]) return MADValueResolutionStatusNull;
	return MADValueResolutionStatusValue;
}

@implementation MADDocumentObjectDataReferenceLabelStatic

@dynamic item;

- (NSString *)text {
	return self.item.text ?: @"";
}

@end

// The provider conformance lives in its own implementation so the runtime sees
// the protocol on the existing reference class; nothing wraps the reference.
@implementation MADDocumentObjectDataReferenceLabelStatic (MADValueProviderConformance)

// A literal resolves without a row read; its own text is the raw value, and its
// presentation is that text verbatim -- never the element formatter, which
// would interpret a numeric-looking string as a number.
- (MADValueResolutionStatus)resolveValueWithError:(NSError * __autoreleasing *)error
											value:(id __autoreleasing *)value {
	(void)error;
	NSString *literal = self.text;
	if (value != NULL) *value = literal;
	return MADValueResolutionStatusValue;
}

- (NSString *)formattedStringForValue:(id)value {
	return value != nil ? [value copy] : @"";
}

- (nullable NSString *)valueFieldKey {
	return nil;
}

@end

@implementation MADDocumentObjectDataReferenceLabelDynamic {
	MADPreparedFieldMetadata *_preparedFieldMetadata;
}

@dynamic item;
@dynamic fieldKey;

- (NSString *)fieldKey {
	MADPreparedFieldMetadata *metadata = _preparedFieldMetadata;
	if (metadata != nil) return metadata.fieldKey;
	return [self valueFieldKeyForQueryField: self.item.referencesQueryField];
}

- (nullable id)preparedFieldMetadataSnapshot {
	MADPreparedFieldMetadata *metadata = [[MADPreparedFieldMetadata alloc] init];
	RptqQueryField *field = self.item.referencesQueryField;
	RptqDatabaseSchemaField *schemaField = field.databaseSchemaField;
	NSString *fieldKey = [self valueFieldKeyForQueryField: field];
	// Resolve the effective type exactly as the live per-cell path does: only an
	// ambiguous legacy Number field consults the materialized result column.
	MADDataType dataType = (MADDataType)schemaField.dataType;
	if (schemaField != nil && dataType == MADDataTypeNumber) {
		dataType = [self resolvedDataTypeForQueryField: field fieldKey: fieldKey];
	}
	metadata.fieldKey = fieldKey;
	metadata.dataType = dataType;
	metadata.decimals = schemaField.decimals;
	return metadata;
}

- (void)applyPreparedFieldMetadata:(nullable id)metadata {
	if (metadata != nil && ![metadata isKindOfClass:[MADPreparedFieldMetadata class]]) {
		NSAssert(NO, @"Unexpected prepared field metadata class.");
		return;
	}
	_preparedFieldMetadata = metadata;
}

- (NSString *)formattedStringForValue:(id)value {
	MADPreparedFieldMetadata *metadata = _preparedFieldMetadata;
	if (metadata != nil) {
		return [self.item formattedString:metadata.dataType
								 forValue:value
								 decimals:metadata.decimals];
	}
	RptqQueryField *field = self.item.referencesQueryField;
	RptqDatabaseSchemaField *schemaField = field.databaseSchemaField;
	// Keep the per-cell hot path to the schema lookup; only an ambiguous legacy
	// Number field consults the result column proof (which needs the field key).
	MADDataType dataType = (MADDataType)schemaField.dataType;
	if (schemaField != nil && dataType == MADDataTypeNumber) {
		dataType = [self resolvedDataTypeForQueryField: field fieldKey: self.fieldKey];
	}
	return [self.item formattedString:dataType
							 forValue:value
							 decimals:schemaField.decimals];
}

@end

@implementation MADDocumentObjectDataReferenceLabelDynamic (MADValueProviderConformance)

- (MADValueResolutionStatus)resolveValueWithError:(NSError * __autoreleasing *)error
											value:(id __autoreleasing *)value {
	if (value != NULL) *value = nil;
	NSString *fieldKey = self.fieldKey;
	// A field that cannot be resolved to a column key is genuinely absent.  Never
	// hand a nil or empty key to the datasource: a strict table treats it as an
	// invalid column (an error instead of Absent), and a lenient one could widen
	// the read to a whole row.
	if (fieldKey.length == 0) return MADValueResolutionStatusAbsent;
	NSObject <MADPrintPageRendererDataSourceProtocol> *datasource = self.datasource;
	if (datasource == nil) return MADValueResolutionStatusAbsent;
	NSError *readError = nil;
	NSDictionary *rowData = [datasource dataForRow: self.detailRowId
											 column: fieldKey
											  error: &readError];
	if (readError != nil) {
		if (error != NULL) *error = readError;
		return MADValueResolutionStatusFailure;
	}
	return MADResolveRowValue(rowData, fieldKey, value);
}

- (nullable NSString *)valueFieldKey {
	return self.fieldKey;
}

@end

@implementation MADDocumentObjectDataReferenceAggregate

@dynamic item;
@dynamic fieldKey;
@dynamic groupNumber;
@dynamic calculateInMemory;
@dynamic groupType;
@dynamic functionType;

- (int32_t)groupNumber { return self.item.groupNumber; }
- (MTAggregateGroupByType)groupType { return self.item.groupType; }
- (MTAggregateFunctionType)functionType { return self.item.functionType; }
- (BOOL)calculateInMemory { return self.functionType == MTAggregateFunctionTypeFirst || self.functionType == MTAggregateFunctionTypeLast; }

static NSString *MADAggregateRenderFunctionName(MTAggregateFunctionType functionType) {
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

static NSError *MADAggregateDefinitionErrorWithCode(MADDocumentObjectDataReferenceAggregate *reference,
													RptqDocumentElementAggregate *item,
													MTAggregateFunctionType functionType,
													NSString *fieldName,
													NSString *description,
													NSString *reason,
													NSInteger code) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = description;
	if (reason.length > 0) info[NSLocalizedFailureReasonErrorKey] = reason;
	if (item != nil) info[MADReportRenderElementIdentifierErrorKey] = @(item.identifier);
	info[MADReportRenderPageIndexErrorKey] = @(reference.pageIndex);
	info[MADReportRenderAggregateFunctionErrorKey] = MADAggregateRenderFunctionName(functionType);
	if (fieldName.length > 0) info[MADReportRenderAggregateFieldErrorKey] = fieldName;
	info[MADReportRenderOperationErrorKey] = @"aggregate";
	return [NSError errorWithDomain:MADReportRenderErrorDomain
							   code:code
						   userInfo:info];
}

static NSError *MADAggregateDefinitionError(MADDocumentObjectDataReferenceAggregate *reference,
											RptqDocumentElementAggregate *item,
											MTAggregateFunctionType functionType,
											NSString *fieldName,
											NSString *reason) {
	return MADAggregateDefinitionErrorWithCode(reference, item, functionType, fieldName,
		NSLocalizedString(@"The aggregate element could not be resolved.", @"Error when an aggregate element's definition cannot be resolved."),
		reason, MADReportRenderErrorAggregateDefinitionInvalid);
}

- (NSString *)fieldKey {
	return [self fieldKeyWithError:NULL];
}

- (NSString *)fieldKeyWithError:(NSError * __autoreleasing *)error {
	os_log_t logger = GetMadLog();
	
	RptqDocumentElementAggregate *aggItem = self.item;
	if (!aggItem) {
		os_log_error(logger, "MADDocumentObjectDataReferenceAggregate (self: %p): fieldKey - self.item (RptqDocumentElementAggregate) is NIL. PageIndex: %lu, DetailRowId: %lu", self, (unsigned long)self.pageIndex, (unsigned long)self.detailRowId);
		if (error != NULL) {
			*error = MADAggregateDefinitionError(self, nil, self.functionType, nil,
				NSLocalizedString(@"The element is not an aggregate element.", @"Failure reason when the data reference has no aggregate element."));
		}
		return nil;
	}
	
	RptqQueryField *aggregateField = aggItem.aggregateField;
	if (!aggregateField) {
		os_log_error(logger, "MADDocumentObjectDataReferenceAggregate (self: %p, item: %p, itemID: %lld): fieldKey - self.item.aggregateField is NIL. PageIndex: %lu, DetailRowId: %lu, FunctionType: %@", self, aggItem, aggItem.identifier, (unsigned long)self.pageIndex, (unsigned long)self.detailRowId, NSStringFromMADAggregateFunctionType(self.functionType));
		if (error != NULL) {
			*error = MADAggregateDefinitionError(self, aggItem, self.functionType, nil,
				NSLocalizedString(@"The aggregate element does not reference a query field.", @"Failure reason when an aggregate element has no field."));
		}
		return nil;
	}
	// A composed root's output field addresses the composed result table by its
	// persisted output key, just as a data label and a group key do; the upstream
	// table alias is not a column of the composed result.
	NSString *outputKey = aggregateField.outputKey;
	if (outputKey.length > 0) {
		return outputKey;
	}

	RptqDatabaseSchemaField *dbSchemaField = aggregateField.databaseSchemaField;
	if (!dbSchemaField) {
		os_log_error(logger, "MADDocumentObjectDataReferenceAggregate (self: %p, item: %p, itemID: %lld): fieldKey - self.item.aggregateField.databaseSchemaField is NIL. PageIndex: %lu, DetailRowId: %lu, FunctionType: %@", self, aggItem, aggItem.identifier, (unsigned long)self.pageIndex, (unsigned long)self.detailRowId, NSStringFromMADAggregateFunctionType(self.functionType));
		if (error != NULL) {
			*error = MADAggregateDefinitionError(self, aggItem, self.functionType, nil,
				NSLocalizedString(@"The aggregate field has no schema field.", @"Failure reason when an aggregate's query field has no schema field."));
		}
		return nil;
	}
	
	NSString *fieldName = dbSchemaField.name;
	if (!fieldName || fieldName.length == 0) {
		os_log_error(logger, "MADDocumentObjectDataReferenceAggregate (self: %p, item: %p, itemID: %lld): fieldKey - self.item.aggregateField.databaseSchemaField.name is NIL or empty. PageIndex: %lu, DetailRowId: %lu, FunctionType: %@", self, aggItem, aggItem.identifier, (unsigned long)self.pageIndex, (unsigned long)self.detailRowId, NSStringFromMADAggregateFunctionType(self.functionType));
		if (error != NULL) {
			*error = MADAggregateDefinitionError(self, aggItem, self.functionType, nil,
				NSLocalizedString(@"The aggregate field's schema field has no name.", @"Failure reason when an aggregate's schema field name is empty."));
		}
		return nil;
	}
	
	RptqQueryTable *queryTable = aggregateField.inQueryTable;
	if (!queryTable) {
		os_log_error(logger, "MADDocumentObjectDataReferenceAggregate (self: %p, item: %p, itemID: %lld): fieldKey - self.item.aggregateField.inQueryTable is NIL. PageIndex: %lu, DetailRowId: %lu, FunctionType: %@, FieldName: %@", self, aggItem, aggItem.identifier, (unsigned long)self.pageIndex, (unsigned long)self.detailRowId, NSStringFromMADAggregateFunctionType(self.functionType), fieldName);
		if (error != NULL) {
			*error = MADAggregateDefinitionError(self, aggItem, self.functionType, fieldName,
				NSLocalizedString(@"The aggregate field has no query table.", @"Failure reason when an aggregate's field has no query table."));
		}
		return nil;
	}
	
	NSString *queryAlias = [queryTable queryAlias];
	NSObject <MADPrintPageRendererDataSourceProtocol> *datasource = self.datasource;
	if (!datasource) {
		os_log_debug(logger, "MADDocumentObjectDataReferenceAggregate (self: %p, item: %p, itemID: %lld): fieldKey - self.datasource is NIL. PageIndex: %lu, DetailRowId: %lu, FunctionType: %@, FieldName: %@", self, aggItem, aggItem.identifier, (unsigned long)self.pageIndex, (unsigned long)self.detailRowId, NSStringFromMADAggregateFunctionType(self.functionType), fieldName);
		if (error != NULL) {
			*error = MADAggregateDefinitionError(self, aggItem, self.functionType, fieldName,
				NSLocalizedString(@"The aggregate has no data source.", @"Failure reason when the render data source is unavailable."));
		}
		return nil;
	}
	
	MADDatabase *database = [self databaseForQueryField: aggregateField];
	if (!database) {
		os_log_debug(logger, "MADDocumentObjectDataReferenceAggregate (self: %p, item: %p, itemID: %lld): fieldKey - no database is available. PageIndex: %lu, DetailRowId: %lu, FunctionType: %@, FieldName: %@", self, aggItem, aggItem.identifier, (unsigned long)self.pageIndex, (unsigned long)self.detailRowId, NSStringFromMADAggregateFunctionType(self.functionType), fieldName);
		if (error != NULL) {
			*error = MADAggregateDefinitionError(self, aggItem, self.functionType, fieldName,
				NSLocalizedString(@"The aggregate field's database is unavailable.", @"Failure reason when no database is available for an aggregate field."));
		}
		return nil;
	}
	
	NSString *key = [database queryKey:fieldName table:queryAlias];
	if (key.length == 0) {
		if (error != NULL) {
			*error = MADAggregateDefinitionError(self, aggItem, self.functionType, fieldName,
				NSLocalizedString(@"The aggregate field could not be mapped to a result column.", @"Failure reason when a query key cannot be derived for an aggregate field."));
		}
		return nil;
	}
	return key;
}

- (NSString *)formattedStringForValue:(id)value {
	return [self formattedStringForValue:value error:NULL];
}

- (NSString *)formattedStringForValue:(id)value error:(NSError * __autoreleasing *)error {
	MAD_AGGREGATE_DIAG_INC(MADDiag_aggregate_format_calls);
	RptqDocumentElementAggregate *aggItem = self.item;
	RptqDatabaseSchemaField *schemaField = aggItem.aggregateField.databaseSchemaField;
	if (!aggItem || !schemaField) {
		if (error != NULL) {
			*error = MADAggregateDefinitionError(self, aggItem, self.functionType,
				aggItem.aggregateField.databaseSchemaField.name,
				NSLocalizedString(@"The aggregate field's schema field is unavailable for formatting.", @"Failure reason when an aggregate result cannot be formatted without schema metadata."));
		}
		return nil;
	}
	MADDataType dataType = (MADDataType)schemaField.dataType;
	if (dataType == MADDataTypeNumber) {
		dataType = [self resolvedDataTypeForQueryField: aggItem.aggregateField
											  fieldKey: self.fieldKey];
	}
	if (dataType == MADDataTypeDecimal && [value isKindOfClass:[NSString class]]) {
		if (MADDecimalNumberFromString((NSString *)value) == nil) {
			if (error != NULL) {
				*error = MADAggregateDefinitionErrorWithCode(self, aggItem, self.functionType,
					schemaField.name,
					NSLocalizedString(@"The exact decimal aggregate is not representable.", @"Error when an exact decimal aggregate result cannot be represented."),
					NSLocalizedString(@"The exact decimal result could not be parsed as a finite decimal.", @"Failure reason when an aggregate returns non-finite or unparseable decimal text."),
					MADReportRenderErrorAggregateValueUnrepresentable);
			}
			return nil;
		}
	} else if (dataType == MADDataTypeDecimal && [value isKindOfClass:[NSNumber class]] &&
			   !MADNumberIsBoolean((NSNumber *)value)) {
		if ([value isKindOfClass:[NSDecimalNumber class]]) {
			NSDecimalNumber *decimal = (NSDecimalNumber *)value;
			if ([decimal isEqualToNumber:[NSDecimalNumber notANumber]]) {
				if (error != NULL) {
					*error = MADAggregateDefinitionErrorWithCode(self, aggItem, self.functionType,
						schemaField.name,
						NSLocalizedString(@"The exact decimal aggregate is not representable.", @"Error when an exact decimal aggregate result cannot be represented."),
						NSLocalizedString(@"The exact decimal result is not a finite number.", @"Failure reason when an exact decimal aggregate result is NaN."),
						MADReportRenderErrorAggregateValueUnrepresentable);
				}
				return nil;
			}
		} else {
			double numeric = [(NSNumber *)value doubleValue];
			if (!isfinite(numeric)) {
				if (error != NULL) {
					*error = MADAggregateDefinitionErrorWithCode(self, aggItem, self.functionType,
						schemaField.name,
						NSLocalizedString(@"The exact decimal aggregate is not representable.", @"Error when an exact decimal aggregate result cannot be represented."),
						NSLocalizedString(@"The exact decimal result is not finite.", @"Failure reason when an exact decimal aggregate result is not finite."),
						MADReportRenderErrorAggregateValueUnrepresentable);
				}
				return nil;
			}
		}
	} else if ([value isKindOfClass:[NSNumber class]] && !MADNumberIsBoolean((NSNumber *)value)) {
		double numeric = [(NSNumber *)value doubleValue];
		if (!isfinite(numeric)) {
			if (error != NULL) {
				*error = MADAggregateDefinitionErrorWithCode(self, aggItem, self.functionType,
					schemaField.name,
					NSLocalizedString(@"The query result could not be represented.", @"Error when an aggregate result value cannot be converted."),
					NSLocalizedString(@"The first column's value could not be converted to a result object.", @"Failure reason when SQLite returns a value that cannot be represented as a result."),
					MADReportRenderErrorAggregateValueUnrepresentable);
			}
			return nil;
		}
	}
	return [aggItem formattedString:dataType
							forValue:value
							decimals:schemaField.decimals];
}

@end

@implementation MADDocumentObjectDataReferenceImage

@dynamic item;
@dynamic image;

- (MADReferenceImage *)image {
	return self.item.image;
}

@end

@implementation MADDocumentObjectDataReferenceGroupKey

@dynamic item;
@dynamic groupNumber;
@dynamic fieldKey;

- (int16_t)groupNumber {
	return self.item.groupNumber;
}

// The query whose layout owns this element: a group band's own query first, so
// a composed document's child node resolves its own groups; otherwise the node
// the formatter is rendering (or the document's root/default query).
- (nullable RptqQuery *)groupQuery {
	if (self.item == nil) return nil;
	RptqQuery *sectionQuery = self.item.inSectionRow.inSection.inGroup.inQuery;
	if (sectionQuery != nil) return sectionQuery;
	id <MADDocumentRenderProtocol> layout = self.datasource.reportFormatter.layout;
	if (layout == nil) return nil;
	int64_t queryIdentifier = [layout respondsToSelector: @selector(renderQueryIdentifier)]
		? layout.renderQueryIdentifier : 0;
	if (queryIdentifier != 0) {
		RptqQuery *node = (RptqQuery *)[layout.storeContext objectForEntity: NSStringFromClass([RptqQuery class])
																 identifier: queryIdentifier];
		if (node != nil) return node;
	}
	RptqDocument *document = layout.activeDocumentModel;
	RptqQuery *root = document.rootQuery;
	if (root != nil) return root;
	return document.defaultDatabase.defaultQuery;
}

// The group level is 0-based in the query's weight-sorted group order -- the
// same order MADSectionsLayout sorts the group bands into and the formatter
// numbers them.  An out-of-range level resolves to no field rather than to a
// neighbouring group's key.
- (nullable RptqQueryField *)groupField {
	if (self.item == nil) return nil;
	RptqQuery *query = [self groupQuery];
	if (query == nil) return nil;
	NSInteger groupLevel = self.item.groupNumber;
	if (groupLevel < 0) return nil;
	NSArray <RptqQueryGroup *> *groups = [query sortedQueryGroups];
	if ((NSUInteger)groupLevel >= groups.count) return nil;
	return groups[(NSUInteger)groupLevel].hasField;
}

- (NSString *)fieldKey {
	RptqQueryField *field = [self groupField];
	if (field == nil) return nil;
	NSString *outputKey = field.outputKey;
	if (outputKey.length > 0) return outputKey;
	RptqDatabaseSchemaField *schemaField = field.databaseSchemaField;
	NSString *fieldName = schemaField.name;
	RptqQueryTable *queryTable = field.inQueryTable;
	NSString *queryAlias = [queryTable queryAlias];
	if (fieldName.length == 0 || queryAlias.length == 0) return nil;
	MADDatabase *database = [self databaseForQuery: [self groupQuery]];
	if (database == nil) return nil;
	return [database queryKey: fieldName table: queryAlias];
}

- (NSString *)formattedStringForValue:(id)value {
	if (self.item == nil) return @"";
	RptqQueryField *field = [self groupField];
	RptqDatabaseSchemaField *schemaField = field.databaseSchemaField;
	if (schemaField == nil) {
		return [super formattedString: MADDataTypeString forValue: value] ?: @"";
	}
	MADDataType dataType = (MADDataType)schemaField.dataType;
	if (dataType == MADDataTypeNumber) {
		dataType = [self resolvedDataTypeForQueryField: field fieldKey: self.fieldKey];
	}
	return [self.item formattedString: dataType
							 forValue: value
							 decimals: schemaField.decimals] ?: @"";
}

@end
