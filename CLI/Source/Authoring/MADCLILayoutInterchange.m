//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLILayoutInterchange.m
//  mad
//

#import "MADCLILayoutInterchange.h"
#import "MADCLIAuthoringSupport.h"

#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADDocumentStore.h>
#import <MAD/MADDocumentRenderProtocol.h>
#import <MAD/MADReportExporting.h>
#import <MAD/MADReportExporterRegistry.h>
#import <MAD/RptqStoreContext.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>
#import <MAD/RptqQueryTable.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabaseSchemaField.h>
#import <MAD/RptqDatabaseSchemaTable.h>
#import <MAD/RptqQueryField.h>
#import <MAD/RptqQueryGroup.h>
#import <MAD/RptqQueryGroup+Extras.h>
#import <MAD/RptqDocumentSection.h>
#import <MAD/RptqDocumentSection+Extras.h>
#import <MAD/RptqDocumentSectionRows.h>
#import <MAD/RptqDocumentSectionRows+Extras.h>
#import <MAD/RptqDocumentElement.h>
#import <MAD/RptqDocumentElement+Extras.h>
#import <MAD/RptqDocumentElementLabel.h>
#import <MAD/RptqDocumentElementLabelDataField.h>
#import <MAD/RptqDocumentElementAggregate.h>
#import <MAD/RptqDocumentElementBarcode.h>
#import <MAD/RptqDocumentElementImage.h>
#import <MAD/RptqDocumentElementImage+Extras.h>
#import <MAD/RptqDocumentElementGroupKey.h>
#import <MAD/RptqDocumentElementFormula.h>
#import <MAD/RptqDocumentElementChart.h>
#import <MAD/RptqDocumentElementLabelLink.h>
#import <MAD/RptqAlignment.h>
#import <MAD/RptqTextStyle.h>
#import <MAD/RptqBorder.h>
#import <MAD/RptqDirectionalAsymmetry.h>
#import <MAD/RptqNumericFormat.h>
#import <MAD/RptqRect.h>
#import <MAD/RptqPoint.h>
#import <MAD/RptqSize.h>
#import <MAD/MADocumentSectionType.h>
#import <MAD/MADDocumentObjectType.h>
#import <MAD/MADAggregateFunctionType.h>
#import <MAD/MADAggregateFunctionGroupByType.h>
#import <MAD/MADQueryLinkType.h>
#import <MADFoundation/MADDataType.h>
#import <MADFoundation/MADURLFactory.h>

static NSString *MADCLISectionTypeName(MADDocumentSectionType type) {
	switch (type) {
		case MADDocumentSectionTypeReportHeader: return @"report-header";
		case MADDocumentSectionTypeReportFooter: return @"report-footer";
		case MADDocumentSectionTypePageHeader: return @"page-header";
		case MADDocumentSectionTypePageFooter: return @"page-footer";
		case MADDocumentSectionTypeBody: return @"detail";
		case MADDocumentSectionTypeGroupHeader: return @"group-header";
		case MADDocumentSectionTypeGroupFooter: return @"group-footer";
		default: return @"unknown";
	}
}

static MADDocumentSectionType MADCLISectionTypeForName(NSString *name) {
	if ([name isEqualToString: @"report-header"]) return MADDocumentSectionTypeReportHeader;
	if ([name isEqualToString: @"report-footer"]) return MADDocumentSectionTypeReportFooter;
	if ([name isEqualToString: @"page-header"]) return MADDocumentSectionTypePageHeader;
	if ([name isEqualToString: @"page-footer"]) return MADDocumentSectionTypePageFooter;
	if ([name isEqualToString: @"detail"]) return MADDocumentSectionTypeBody;
	if ([name isEqualToString: @"group-header"]) return MADDocumentSectionTypeGroupHeader;
	if ([name isEqualToString: @"group-footer"]) return MADDocumentSectionTypeGroupFooter;
	return MADDocumentSectionTypeUnknown;
}

static NSString *MADCLIElementKind(RptqDocumentElement *element) {
	if ([element isKindOfClass: [RptqDocumentElementLabelDataField class]]) return @"data-field";
	if ([element isKindOfClass: [RptqDocumentElementLabel class]]) {
		if (element.type == MADPrintPageElementTypeLabelStatic) {
			// A bordered label with text is still a label; only an empty label with
			// a rule is the designer's line element.  Otherwise an emit/apply round
			// trip would erase the caption.
			NSString *text = [(RptqDocumentElementLabel *)element text];
			BOOL line = (text.length == 0) && element.border != nil && element.border.width != nil &&
				(element.border.width.bottom > 0.0 || element.border.width.top > 0.0);
			return line ? @"line" : @"static-label";
		}
		return @"static-label";
	}
	if ([element isKindOfClass: [RptqDocumentElementAggregate class]]) return @"aggregate";
	if ([element isKindOfClass: [RptqDocumentElementBarcode class]]) return @"barcode";
	if ([element isKindOfClass: [RptqDocumentElementImage class]]) {
		RptqDocumentElementImage *image = (RptqDocumentElementImage *)element;
		if (image.presentation == MADImageElementPresentationFieldPNG || image.referencesField != nil) {
			return @"data-field";
		}
		return @"image";
	}
	if ([element isKindOfClass: [RptqDocumentElementGroupKey class]]) return @"group-key";
	if ([element isKindOfClass: [RptqDocumentElementFormula class]]) return @"formula";
	if ([element isKindOfClass: [RptqDocumentElementChart class]]) return @"chart";
	if ([element isKindOfClass: [RptqDocumentElementLabelLink class]]) return @"label-link";
	return @"unknown";
}

static CGRect MADCLIElementFrame(RptqDocumentElement *element) {
	CGFloat x = 0.0, y = 0.0, w = 120.0, h = 22.0;
	if (element.rect != nil && element.rect.origin != nil) {
		x = element.rect.origin.x;
		y = element.rect.origin.y;
	}
	if (x == 0.0 && y == 0.0 && element.dropPoint != nil &&
		(element.dropPoint.x != 0.0 || element.dropPoint.y != 0.0)) {
		x = element.dropPoint.x;
		y = element.dropPoint.y;
	}
	if (element.rect != nil && element.rect.size != nil) {
		if (element.rect.size.width > 0.0) w = element.rect.size.width;
		if (element.rect.size.height > 0.0) h = element.rect.size.height;
	}
	return CGRectMake(x, y, w, h);
}

static NSString *MADCLINumericFormatLocaleIdentifier(id locale) {
	if ([locale isKindOfClass: [NSString class]]) return (NSString *)locale;
	if ([locale isKindOfClass: [NSLocale class]]) return ((NSLocale *)locale).localeIdentifier;
	return nil;
}

static BOOL MADCLINumericFormatLocaleIsValid(NSString *locale) {
	if (locale.length == 0 || locale.length > 128) return NO;
	NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
		@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_@.-;="];
	return [locale rangeOfCharacterFromSet: allowed.invertedSet].location == NSNotFound;
}

static NSDictionary *MADCLINumericFormatModel(RptqNumericFormat *format) {
	if (format == nil) return nil;
	NSMutableDictionary *object = [NSMutableDictionary dictionary];
	object[@"enabled"] = @(format.enabled);
	object[@"decimalCount"] = @(format.decimalCount);
	NSString *locale = MADCLINumericFormatLocaleIdentifier(format.locale);
	if (locale.length > 0) object[@"locale"] = locale;
	return [object copy];
}

static void MADCLIApplyNumericFormatModel(RptqDocumentElement *element, id modelValue, RptqStoreContext *context) {
	if (element == nil) return;
	RptqNumericFormat *format = element.numericFormat;
	if (format == nil) {
		format = (RptqNumericFormat *)[context insertObjectForEntity:NSStringFromClass([RptqNumericFormat class]) identifier:0];
		element.numericFormat = format;
	}
	if (modelValue == nil || modelValue == [NSNull null]) {
		format.enabled = NO;
		format.decimalCount = 0;
		format.locale = nil;
		return;
	}
	if (![modelValue isKindOfClass: [NSDictionary class]]) return;
	NSDictionary *dictionary = modelValue;
	format.enabled = [dictionary[@"enabled"] boolValue];
	format.decimalCount = [dictionary[@"decimalCount"] longLongValue];
	NSString *locale = [dictionary[@"locale"] isKindOfClass: [NSString class]] ? dictionary[@"locale"] : nil;
	format.locale = locale.length > 0 ? (id)locale : nil;
}

static NSDictionary *MADCLIElementStyle(RptqDocumentElement *element) {
	NSMutableDictionary *style = [NSMutableDictionary dictionary];
	if (element.fontname.length > 0) style[@"font"] = element.fontname;
	if (element.fontsize > 0.0) style[@"size"] = @(element.fontsize);
	if (element.textStyle != nil) {
		style[@"bold"] = @(element.textStyle.bold);
		style[@"italic"] = @(element.textStyle.italic);
		style[@"underline"] = @(element.textStyle.underline);
		style[@"strikethrough"] = @(element.textStyle.strikethrough);
	}
	if (element.alignment != nil) {
		style[@"horizontal"] = @(element.alignment.horizontal);
		style[@"vertical"] = @(element.alignment.vertical);
	}
	NSMutableDictionary *border = [NSMutableDictionary dictionary];
	if (element.border != nil && element.border.width != nil) {
		border[@"top"] = @(element.border.width.top);
		border[@"bottom"] = @(element.border.width.bottom);
		border[@"left"] = @(element.border.width.left);
		border[@"right"] = @(element.border.width.right);
	}
	if (border.count > 0) style[@"border"] = border;
	if (element.padding != nil) {
		style[@"padding"] = @{ @"top": @(element.padding.top), @"bottom": @(element.padding.bottom),
							   @"left": @(element.padding.left), @"right": @(element.padding.right) };
	}
	if (element.margin != nil) {
		style[@"margin"] = @{ @"top": @(element.margin.top), @"bottom": @(element.margin.bottom),
							  @"left": @(element.margin.left), @"right": @(element.margin.right) };
	}
	return style;
}

static NSArray<NSString *> *MADCLIQueryFieldKeys(RptqQuery *query, NSMutableDictionary<NSString *, RptqQueryField *> *map) {
	NSMutableArray<NSString *> *keys = [NSMutableArray array];
	if ([query isComposing]) {
		NSArray<RptqQueryField *> *outputs = [query orderedOutputFieldsWithError: NULL] ?: @[];
		for (RptqQueryField *field in outputs) {
			NSString *key = [MADCLILayoutInterchange fieldKeyForField: field];
			if (key.length == 0) continue;
			[keys addObject: key];
			if (map != nil) map[key] = field;
		}
		return keys;
	}
	for (RptqQueryTable *table in query.hasQueryTables) {
		NSArray<RptqQueryField *> *fields = [table.hasQueryFields.allObjects sortedArrayUsingComparator:
			^NSComparisonResult(RptqQueryField *a, RptqQueryField *b) {
			return [a.databaseSchemaField.name compare: b.databaseSchemaField.name];
		}];
		for (RptqQueryField *field in fields) {
			NSString *key = [MADCLILayoutInterchange fieldKeyForField: field];
			if (key.length == 0) continue;
			[keys addObject: key];
			if (map != nil) map[key] = field;
		}
	}
	return keys;
}

static NSArray<RptqDocumentSection *> *MADCLIOrderedSections(MADHeadlessDocument *document, RptqQuery *query) {
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	return [query orderedLayoutSectionsForDocument: model];
}

@implementation MADCLILayoutInterchange

+ (NSString *)fieldKeyForField:(RptqQueryField *)field {
	if (field.outputKey.length > 0) return field.outputKey;
	NSString *table = field.inQueryTable.alias ?: field.inQueryTable.upstreamQuery.name ?:
		field.inQueryTable.databaseSchemaTable.name;
	NSString *name = field.databaseSchemaField.name;
	if (table.length > 0 && name.length > 0) return [NSString stringWithFormat: @"%@.%@", table, name];
	return name ?: @"";
}

+ (RptqQueryField *)fieldForKey:(NSString *)key inQuery:(RptqQuery *)query {
	NSMutableDictionary<NSString *, RptqQueryField *> *map = [NSMutableDictionary dictionary];
	MADCLIQueryFieldKeys(query, map);
	return map[key];
}

+ (RptqQuery *)queryForDocument:(RptqDocument *)model
				queryIdentifier:(NSNumber *)identifier
						  error:(NSError **)error {
	if (identifier != nil) {
		RptqQuery *query = (RptqQuery *)[model.storeContext objectForEntity: NSStringFromClass([RptqQuery class])
																identifier: identifier.longLongValue];
		if (query == nil) {
			if (error) *error = MADCLIAuthoringError(@"E_INPUT",
				[NSString stringWithFormat: @"The document has no query %@.", identifier], @"select");
			return nil;
		}
		return query;
	}
	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		for (RptqQuery *query in database.hasQueries) {
			if ([query isLayoutRootInDocument: model]) return query;
		}
	}
	if (model.rootQuery != nil && [model.rootQuery isLayoutRootInDocument: model]) return model.rootQuery;
	if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"The document has no query.", @"select");
	return nil;
}

+ (NSDictionary *)modelForDocument:(MADHeadlessDocument *)document
							 query:(RptqQuery *)query
							 error:(NSError **)error {
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	if (query == nil) {
		query = [self queryForDocument: model queryIdentifier: nil error: error];
		if (query == nil) return nil;
	}
	NSMutableDictionary<NSString *, RptqQueryField *> *fieldMap = [NSMutableDictionary dictionary];
	NSArray<NSString *> *fieldKeys = MADCLIQueryFieldKeys(query, fieldMap);
	NSMutableArray *fields = [NSMutableArray arrayWithCapacity: fieldKeys.count];
	for (NSString *key in fieldKeys) {
		RptqQueryField *field = fieldMap[key];
		[fields addObject: @{
			@"key": key,
			@"name": field.databaseSchemaField.name ?: @"",
			@"type": MADCLIStableDataTypeName(field.databaseSchemaField.dataType),
			@"queryField": @(field.identifier),
		}];
	}

	NSMutableArray<RptqQueryGroup *> *groups = [[query sortedQueryGroups] mutableCopy] ?: [NSMutableArray array];
	NSMutableDictionary<NSNumber *, NSNumber *> *groupIndexBySection = [NSMutableDictionary dictionary];
	NSMutableArray *groupObjects = [NSMutableArray array];
	for (NSUInteger index = 0; index < groups.count; index++) {
		RptqQueryGroup *group = groups[index];
		NSMutableArray *sectionIds = [NSMutableArray array];
		// The group's sections are an unordered set; write the header first so a
		// reader can rely on the order and the two bands never swap.
		NSArray<RptqDocumentSection *> *groupSections = [group.hasSection.allObjects
			sortedArrayUsingComparator: ^NSComparisonResult(RptqDocumentSection *a, RptqDocumentSection *b) {
				BOOL aHeader = a.type == MADDocumentSectionTypeGroupHeader;
				BOOL bHeader = b.type == MADDocumentSectionTypeGroupHeader;
				if (aHeader != bHeader) return aHeader ? NSOrderedAscending : NSOrderedDescending;
				return [@(a.identifier) compare: @(b.identifier)];
			}];
		for (RptqDocumentSection *section in groupSections) {
			[sectionIds addObject: @(section.identifier)];
			groupIndexBySection[@(section.identifier)] = @(index + 1);
		}
		NSString *key = group.hasField != nil ? [self fieldKeyForField: group.hasField] : nil;
		[groupObjects addObject: @{
			@"index": @(index + 1),
			@"field": key ?: [NSNull null],
			@"sort": @(group.sort),
			@"weight": @(group.weight),
			@"sections": sectionIds,
		}];
	}

	NSMutableArray *sections = [NSMutableArray array];
	NSMutableArray *elements = [NSMutableArray array];
	for (RptqDocumentSection *section in MADCLIOrderedSections(document, query)) {
		NSString *groupField = nil;
		if (section.inGroup != nil) groupField = [self fieldKeyForField: section.inGroup.hasField];
		[sections addObject: @{
			@"id": @(section.identifier),
			@"type": MADCLISectionTypeName(section.type),
			@"height": @(section.layoutHeight),
			@"visible": @(section.visibility),
			@"pageBreak": @([section producesFormFeed]),
			@"group": groupIndexBySection[@(section.identifier)] ?: [NSNull null],
			@"groupField": groupField.length > 0 ? groupField : [NSNull null],
		}];
		for (RptqDocumentSectionRows *row in section.hasRows) {
			for (RptqDocumentElement *element in row.hasObjects) {
				CGRect frame = MADCLIElementFrame(element);
				NSMutableDictionary *object = [@{
					@"id": @(element.identifier),
					@"kind": MADCLIElementKind(element),
					@"section": @(section.identifier),
					@"row": @(row.rowNumber),
					@"frame": @{ @"x": @(frame.origin.x), @"y": @(frame.origin.y),
								 @"width": @(frame.size.width), @"height": @(frame.size.height) },
					@"style": MADCLIElementStyle(element),
				} mutableCopy];
				if ([element isKindOfClass: [RptqDocumentElementLabel class]]) {
					object[@"text"] = ((RptqDocumentElementLabel *)element).text ?: @"";
				} else if ([element isKindOfClass: [RptqDocumentElementLabelDataField class]]) {
					RptqDocumentElementLabelDataField *dataField = (RptqDocumentElementLabelDataField *)element;
					object[@"showAs"] = @"text";
					object[@"text"] = dataField.text ?: @"";
					if (dataField.referencesQueryField != nil) {
						object[@"field"] = [self fieldKeyForField: dataField.referencesQueryField];
					}
				} else if ([element isKindOfClass: [RptqDocumentElementImage class]] &&
						   [MADCLIElementKind(element) isEqualToString: @"data-field"]) {
					RptqDocumentElementImage *imageElement = (RptqDocumentElementImage *)element;
					object[@"showAs"] = @"image-png";
					if (imageElement.referencesField != nil) {
						object[@"field"] = [self fieldKeyForField: imageElement.referencesField];
					}
				} else if ([element isKindOfClass: [RptqDocumentElementAggregate class]]) {
					RptqDocumentElementAggregate *aggregate = (RptqDocumentElementAggregate *)element;
					NSString *function = nil;
					switch (aggregate.functionType) {
						case MTAggregateFunctionTypeSum: function = @"sum"; break;
						case MTAggregateFunctionTypeMean: function = @"mean"; break;
						case MTAggregateFunctionTypeCount: function = @"count"; break;
						case MTAggregateFunctionTypeMin: function = @"min"; break;
						case MTAggregateFunctionTypeMax: function = @"max"; break;
						case MTAggregateFunctionTypeFirst: function = @"first"; break;
						case MTAggregateFunctionTypeLast: function = @"last"; break;
						default: {
							if (error != NULL) {
								*error = MADCLIAuthoringError(@"E_LAYOUT",
									[NSString stringWithFormat: @"The aggregate element %lld names unsupported function type %d.",
									 (long long)element.identifier, (int)aggregate.functionType],
									@"layout");
							}
							return nil;
						}
					}
					NSString *scope = nil;
					switch (aggregate.groupType) {
						case MTAggregateGroupByTypeReport: scope = @"report"; break;
						case MTAggregateGroupByTypePage: scope = @"page"; break;
						case MTAggregateGroupByTypeSection: scope = @"group"; break;
						default: {
							if (error != NULL) {
								*error = MADCLIAuthoringError(@"E_LAYOUT",
									[NSString stringWithFormat: @"The aggregate element %lld names unsupported group-by type %d.",
									 (long long)element.identifier, (int)aggregate.groupType],
									@"layout");
							}
							return nil;
						}
					}
					// The renderer's group level is 0-based; the layout model's group
					// index is 1-based.
					NSInteger groupIndex = aggregate.groupType == MTAggregateGroupByTypeSection
						? aggregate.groupNumber + 1 : aggregate.groupNumber;
					NSMutableDictionary *spec = [@{ @"function": function, @"scope": scope,
													@"group": @(groupIndex) } mutableCopy];
					if (aggregate.aggregateField != nil) {
						spec[@"field"] = [self fieldKeyForField: aggregate.aggregateField];
					}
					object[@"aggregate"] = spec;
				} else if ([element isKindOfClass: [RptqDocumentElementBarcode class]]) {
					RptqDocumentElementBarcode *barcode = (RptqDocumentElementBarcode *)element;
					NSMutableDictionary *spec = [@{
						@"type": @(barcode.barcodeType),
						@"humanReadable": @(barcode.humanReadable),
						@"staticInput": barcode.useStaticInput1 ? (barcode.inputStatic1 ?: @"") : [NSNull null],
						@"scale": @(barcode.scale),
						@"height": @(barcode.barcodeHeight),
					} mutableCopy];
					if (barcode.referencesField1 != nil) spec[@"field"] = [self fieldKeyForField: barcode.referencesField1];
					spec[@"payloadMode"] = barcode.payloadMode == MADBarcodePayloadModeCanonical ? @"canonical" : @"legacy";
					if (barcode.useStaticInput2) {
						spec[@"staticInput2"] = barcode.inputStatic2 ?: @"";
					} else if (barcode.referencesField2 != nil) {
						spec[@"field2"] = [self fieldKeyForField: barcode.referencesField2];
					}
					object[@"barcode"] = spec;
				} else if ([element isKindOfClass: [RptqDocumentElementGroupKey class]]) {
					object[@"group"] = @(((RptqDocumentElementGroupKey *)element).groupNumber + 1);
				} else if ([element isKindOfClass: [RptqDocumentElementImage class]]) {
					NSData *data = ((RptqDocumentElementImage *)element).pngData;
					if ([data isKindOfClass: [NSData class]]) {
						object[@"image"] = [data base64EncodedStringWithOptions: 0];
					}
				} else if ([element isKindOfClass: [RptqDocumentElementFormula class]]) {
					RptqDocumentElementFormula *formula = (RptqDocumentElementFormula *)element;
					object[@"formula"] = @{ @"name": formula.name ?: @"", @"source": formula.source ?: @"" };
				} else if ([element isKindOfClass: [RptqDocumentElementLabelLink class]]) {
					RptqDocumentElementLabelLink *link = (RptqDocumentElementLabelLink *)element;
					object[@"text"] = link.text ?: @"";
					object[@"url"] = link.url ?: @"";
				}
				NSDictionary *numericFormat = MADCLINumericFormatModel(element.numericFormat);
				if (numericFormat != nil) object[@"numericFormat"] = numericFormat;
				[elements addObject: object];
			}
		}
	}

	NSString *digest = MADCLIFileDigest(document.fileURL);
	return @{
		@"version": @2,
		@"document": @{ @"sha256": digest ?: @"", @"query": @(query.identifier),
						@"paperSize": @(model.papersize) },
		@"sections": sections,
		@"groups": groupObjects,
		@"fields": fields,
		@"elements": elements,
	};
}

+ (NSDictionary *)tableModelForDocument:(MADHeadlessDocument *)document
								  query:(RptqQuery *)query
								  error:(NSError **)error {
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	if (query == nil) {
		query = [self queryForDocument: model queryIdentifier: nil error: error];
		if (query == nil) return nil;
	}
	NSArray<RptqQueryField *> *outputs = nil;
	if ([query isComposing]) {
		outputs = [query orderedOutputFieldsWithError: error];
		if (outputs == nil) return nil;
	} else {
		NSArray<RptqQueryField *> *all = @[];
		for (RptqQueryTable *table in query.hasQueryTables) {
			all = [all arrayByAddingObjectsFromArray: [table.hasQueryFields.allObjects sortedArrayUsingComparator:
				^NSComparisonResult(RptqQueryField *a, RptqQueryField *b) {
				return [a.databaseSchemaField.name compare: b.databaseSchemaField.name];
			}]];
		}
		outputs = all;
	}
	NSMutableDictionary<NSString *, RptqQueryField *> *map = [NSMutableDictionary dictionary];
	NSMutableArray *fields = [NSMutableArray array];
	for (RptqQueryField *field in outputs) {
		NSString *key = [self fieldKeyForField: field];
		map[key] = field;
		[fields addObject: @{ @"key": key, @"name": field.databaseSchemaField.name ?: @"",
							  @"type": MADCLIStableDataTypeName(field.databaseSchemaField.dataType),
							  @"queryField": @(field.identifier) }];
	}
	NSArray<RptqDocumentSection *> *sections = MADCLIOrderedSections(document, query);
	NSMutableArray *sectionObjects = [NSMutableArray array];
	NSMutableDictionary<NSNumber *, NSNumber *> *sectionIds = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSNumber *, RptqDocumentSection *> *sectionByType = [NSMutableDictionary dictionary];
	for (RptqDocumentSection *section in sections) {
		sectionByType[@(section.type)] = section;
		[sectionObjects addObject: @{ @"id": @(section.identifier),
									  @"type": MADCLISectionTypeName(section.type),
									  @"height": @(section.layoutHeight),
									  @"visible": @(section.visibility),
									  @"pageBreak": @([section producesFormFeed]),
									  @"group": [NSNull null],
									  @"groupField": [NSNull null] }];
		sectionIds[@(section.type)] = @(section.identifier);
	}
	RptqDocumentSection *header = sectionByType[@(MADDocumentSectionTypePageHeader)];
	RptqDocumentSection *detail = sectionByType[@(MADDocumentSectionTypeBody)];
	if (detail == nil) {
		if (error) *error = MADCLIAuthoringError(@"E_LAYOUT", @"The query has no detail band.", @"layout");
		return nil;
	}
	NSMutableArray *elements = [NSMutableArray array];
	NSUInteger syntheticIdentifier = 1;
	double totalWidth = 468.0;
	NSUInteger count = MAX((NSUInteger)1, fields.count);
	double gap = 4.0;
	double width = MAX(56.0, MIN(160.0, floor((totalWidth - gap * (count - 1)) / count)));
	double x = 8.0;
	for (NSUInteger i = 0; i < fields.count; i++) {
		NSString *key = fields[i][@"key"];
		if (header != nil) {
			[elements addObject: @{
				@"id": @(syntheticIdentifier++), @"kind": @"static-label", @"section": @(header.identifier),
				@"frame": @{ @"x": @(x), @"y": @2.0, @"width": @(width), @"height": @22.0 },
				@"text": key,
				@"style": @{ @"size": @10.0, @"bold": @YES },
			}];
		}
		[elements addObject: @{
			@"id": @(syntheticIdentifier++), @"kind": @"data-field", @"section": @(detail.identifier),
			@"frame": @{ @"x": @(x), @"y": @2.0, @"width": @(width), @"height": @20.0 },
			@"text": [NSString stringWithFormat: @"[%@]", key],
			@"field": key,
			@"style": @{ @"size": @10.0 },
		}];
		x += width + gap;
	}
	NSString *digest = MADCLIFileDigest(document.fileURL);
	return @{
		@"version": @1,
		@"document": @{ @"sha256": digest ?: @"", @"query": @(query.identifier),
						@"paperSize": @(model.papersize) },
		@"sections": sectionObjects,
		@"groups": @[],
		@"fields": fields,
		@"elements": elements,
	};
}

#pragma mark - Check

+ (NSArray<NSDictionary *> *)checkModel:(NSDictionary *)model
							   document:(MADHeadlessDocument *)document
								  query:(RptqQuery *)query
								  error:(NSError **)error {
	NSMutableArray<NSDictionary *> *diagnostics = [NSMutableArray array];
	void (^issue)(NSString *, NSString *, NSString *, id) = ^(NSString *severity, NSString *code, NSString *message, id identifier) {
		NSMutableDictionary *entry = [@{ @"severity": severity, @"code": code, @"message": message } mutableCopy];
		if (identifier != nil) entry[@"element"] = identifier;
		[diagnostics addObject: entry];
	};
	if (![model[@"version"] isKindOfClass: [NSNumber class]] ||
		MADNumberIsBoolean((NSNumber *)model[@"version"]) ||
		([model[@"version"] integerValue] != 1 && [model[@"version"] integerValue] != 2)) {
		issue(@"error", @"unsupported-version",
			  @"The layout model version is not 1 or 2.", nil);
		return diagnostics;
	}
	RptqDocument *rptqModel = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	if (query == nil) {
		query = [self queryForDocument: rptqModel queryIdentifier: nil error: nil];
	}
	if (query == nil) {
		issue(@"error", @"no-query", @"The document has no query for this layout.", nil);
		return diagnostics;
	}
	NSDictionary *documentBlock = model[@"document"];
	if ([documentBlock isKindOfClass: [NSDictionary class]]) {
		id queryNumber = documentBlock[@"query"];
		if ([queryNumber isKindOfClass: [NSNumber class]] && [queryNumber longLongValue] != query.identifier) {
			issue(@"warning", @"different-query",
				  [NSString stringWithFormat: @"The layout names query %@, but this document selects %lld.",
				   queryNumber, (long long)query.identifier], nil);
		}
		NSString *expected = documentBlock[@"sha256"];
		NSString *actual = MADCLIFileDigest(document.fileURL);
		if ([expected isKindOfClass: [NSString class]] && expected.length == 64 &&
			![expected.lowercaseString isEqualToString: actual.lowercaseString ?: @""]) {
			issue(@"warning", @"document-changed",
				  @"The layout was emitted from different document bytes; references are checked against this document.", nil);
		}
	}
	NSMutableDictionary<NSString *, RptqQueryField *> *fieldMap = [NSMutableDictionary dictionary];
	MADCLIQueryFieldKeys(query, fieldMap);

	NSArray *sections = model[@"sections"];
	NSMutableSet<NSNumber *> *sectionIds = [NSMutableSet set];
	NSMutableDictionary<NSNumber *, NSString *> *typeBySection = [NSMutableDictionary dictionary];
	if (![sections isKindOfClass: [NSArray class]]) {
		issue(@"error", @"missing-sections", @"The layout model needs a sections array.", nil);
	} else {
		for (NSDictionary *section in sections) {
			if (![section isKindOfClass: [NSDictionary class]]) continue;
			NSNumber *identifier = section[@"id"];
			NSString *type = section[@"type"];
			if (![identifier isKindOfClass: [NSNumber class]] || ![type isKindOfClass: [NSString class]]) {
				issue(@"error", @"invalid-section", @"A section needs a numeric id and a type.", identifier);
				continue;
			}
			if ([sectionIds containsObject: identifier]) {
				issue(@"error", @"duplicate-section", @"Two sections share one id.", identifier);
			}
			[sectionIds addObject: identifier];
			typeBySection[identifier] = type;
			MADDocumentSectionType sectionType = MADCLISectionTypeForName(type);
			if (sectionType == MADDocumentSectionTypeUnknown) {
				issue(@"error", @"unknown-section-type",
					  [NSString stringWithFormat: @"'%@' is not a section type.", type], identifier);
			}
			id height = section[@"height"];
			if (![height isKindOfClass: [NSNumber class]] || [height doubleValue] < 0.0) {
				issue(@"error", @"invalid-height", @"A section height must be a non-negative number.", identifier);
			}
		}
	}
	NSMutableSet<NSNumber *> *groupIndexes = [NSMutableSet set];
	NSArray *groups = model[@"groups"];
	if (![groups isKindOfClass: [NSArray class]]) {
		issue(@"error", @"missing-groups", @"The layout model needs a groups array.", nil);
	} else {
		for (NSDictionary *group in groups) {
			if (![group isKindOfClass: [NSDictionary class]]) continue;
			id index = group[@"index"];
			if ([index isKindOfClass: [NSNumber class]]) [groupIndexes addObject: index];
			id key = group[@"field"];
			if (key != [NSNull null] && (![key isKindOfClass: [NSString class]] || fieldMap[key] == nil)) {
				issue(@"error", @"unknown-group-field",
					  [NSString stringWithFormat: @"The group field '%@' is not an output of this query.", key], nil);
			}
			NSArray *groupSections = group[@"sections"];
			if ([groupSections isKindOfClass: [NSArray class]]) {
				for (id section in groupSections) {
					if (![sectionIds containsObject: section]) {
						issue(@"error", @"unknown-section", @"A group references a section the model does not declare.", section);
					}
				}
			}
		}
	}
	NSArray *elements = model[@"elements"];
	NSMutableSet<NSNumber *> *elementIds = [NSMutableSet set];
	if (![elements isKindOfClass: [NSArray class]]) {
		issue(@"error", @"missing-elements", @"The layout model needs an elements array.", nil);
	} else {
		for (NSDictionary *element in elements) {
			if (![element isKindOfClass: [NSDictionary class]]) continue;
			NSNumber *identifier = element[@"id"];
			if ([identifier isKindOfClass: [NSNumber class]]) {
				if ([elementIds containsObject: identifier]) {
					issue(@"error", @"duplicate-element", @"Two elements share one id.", identifier);
				}
				[elementIds addObject: identifier];
			}
			NSString *kind = element[@"kind"];
			static NSSet *supported = nil;
			static dispatch_once_t once;
			dispatch_once(&once, ^{
				supported = [NSSet setWithArray: @[ @"static-label", @"line", @"data-field", @"aggregate",
												   @"barcode", @"group-key", @"image" ]];
			});
			if (![kind isKindOfClass: [NSString class]] || ![supported containsObject: kind]) {
				issue(@"error", @"unsupported-element",
					  [NSString stringWithFormat: @"The element kind '%@' cannot be applied by this build.", kind], identifier);
			}
			id section = element[@"section"];
			if (![sectionIds containsObject: section]) {
				issue(@"error", @"unknown-section", @"The element names a section the model does not declare.", identifier);
			}
			NSDictionary *frame = element[@"frame"];
			if (![frame isKindOfClass: [NSDictionary class]]) {
				issue(@"error", @"missing-frame", @"An element needs a frame.", identifier);
			} else {
				for (NSString *member in @[ @"x", @"y", @"width", @"height" ]) {
					if (![frame[member] isKindOfClass: [NSNumber class]]) {
						issue(@"error", @"invalid-frame", @"A frame member is not a number.", identifier);
						break;
					}
				}
				if ([frame[@"width"] isKindOfClass: [NSNumber class]] && [frame[@"width"] doubleValue] <= 0.0) {
					issue(@"error", @"invalid-frame", @"An element width must be positive.", identifier);
				}
				if ([frame[@"height"] isKindOfClass: [NSNumber class]] && [frame[@"height"] doubleValue] <= 0.0) {
					issue(@"error", @"invalid-frame", @"An element height must be positive.", identifier);
				}
			}
			id key = element[@"field"];
			if (key != nil && key != [NSNull null] && (![key isKindOfClass: [NSString class]] || fieldMap[key] == nil)) {
				issue(@"error", @"unknown-field",
					  [NSString stringWithFormat: @"The field '%@' is not an output of this query.", key], identifier);
			}
			if ([kind isEqualToString: @"data-field"] && (key == nil || key == [NSNull null])) {
				issue(@"error", @"missing-field", @"A data field needs a field key.", identifier);
			}
			id numericFormatValue = element[@"numericFormat"];
			if (numericFormatValue != nil && numericFormatValue != [NSNull null]) {
				if (![numericFormatValue isKindOfClass: [NSDictionary class]]) {
					issue(@"error", @"invalid-numeric-format",
						  @"An element's numericFormat must be an object or null.", identifier);
				} else {
					NSDictionary *numericFormat = numericFormatValue;
					NSSet *known = [NSSet setWithArray: @[ @"enabled", @"decimalCount", @"locale" ]];
					for (NSString *member in numericFormat) {
						if (![known containsObject: member]) {
							issue(@"error", @"invalid-numeric-format",
								  [NSString stringWithFormat: @"Unknown numericFormat member '%@'.", member], identifier);
						}
					}
					id enabled = numericFormat[@"enabled"];
					if (enabled == nil || ![enabled isKindOfClass: [NSNumber class]] ||
						!MADNumberIsBoolean((NSNumber *)enabled)) {
						issue(@"error", @"invalid-numeric-format",
							  @"numericFormat.enabled must be a boolean.", identifier);
					}
					id decimalCount = numericFormat[@"decimalCount"];
					if (decimalCount == nil || ![decimalCount isKindOfClass: [NSNumber class]] ||
						MADNumberIsBoolean((NSNumber *)decimalCount)) {
						issue(@"error", @"invalid-numeric-format",
							  @"numericFormat.decimalCount must be an integer from 0 to 38.", identifier);
					} else {
						double countValue = [(NSNumber *)decimalCount doubleValue];
						if (!isfinite(countValue) || countValue != floor(countValue) ||
							countValue < 0.0 || countValue > 38.0) {
							issue(@"error", @"invalid-numeric-format",
								  @"numericFormat.decimalCount must be an integer from 0 to 38.", identifier);
						}
					}
					id locale = numericFormat[@"locale"];
					if (locale != nil) {
						if (![locale isKindOfClass: [NSString class]] ||
							!MADCLINumericFormatLocaleIsValid((NSString *)locale)) {
							issue(@"error", @"invalid-numeric-format",
								  @"numericFormat.locale must be a non-empty locale identifier.", identifier);
						}
					}
				}
			}
			NSString *showAs = @"text";
			if ([kind isEqualToString: @"data-field"]) {
				id showAsValue = element[@"showAs"];
				if (showAsValue != nil && showAsValue != [NSNull null]) {
					if (![showAsValue isKindOfClass: [NSString class]] ||
						(![showAsValue isEqualToString: @"text"] && ![showAsValue isEqualToString: @"image-png"])) {
						issue(@"error", @"invalid-presentation",
							  @"A data field's showAs must be 'text' or 'image-png'.", identifier);
					} else {
						showAs = showAsValue;
					}
				}
				if ([showAs isEqualToString: @"image-png"] && [key isKindOfClass: [NSString class]]) {
					RptqQueryField *field = fieldMap[key];
					MADDataType fieldType = (MADDataType)field.databaseSchemaField.dataType;
					if (field != nil && fieldType != MADDataTypeBlob && fieldType != MADDataTypeImage) {
						issue(@"error", @"incompatible-field-type",
							  [NSString stringWithFormat:
								@"The field '%@' has type %@; Image (PNG) requires a binary field.",
								key, MADCLIStableDataTypeName(fieldType)], identifier);
					}
				}
			}
			if ([kind isEqualToString: @"aggregate"]) {
				NSDictionary *aggregate = element[@"aggregate"];
				if (![aggregate isKindOfClass: [NSDictionary class]]) {
					issue(@"error", @"missing-aggregate", @"An aggregate element needs an aggregate object.", identifier);
				} else {
					static NSSet *functions = nil;
					static NSSet *scopes = nil;
					static dispatch_once_t once;
					dispatch_once(&once, ^{
						functions = [NSSet setWithArray: @[ @"sum", @"mean", @"count", @"min", @"max", @"first", @"last" ]];
						scopes = [NSSet setWithArray: @[ @"report", @"page", @"group" ]];
					});
					if (![functions containsObject: aggregate[@"function"] ?: @""]) {
						issue(@"error", @"unknown-aggregate", @"The aggregate function is not supported.", identifier);
					}
					if (![scopes containsObject: aggregate[@"scope"] ?: @""]) {
						issue(@"error", @"unknown-scope", @"The aggregate scope is not supported.", identifier);
					}
					id aggregateKey = aggregate[@"field"];
					if (aggregateKey != nil && aggregateKey != [NSNull null] &&
						(![aggregateKey isKindOfClass: [NSString class]] || fieldMap[aggregateKey] == nil)) {
						issue(@"error", @"unknown-field",
							  [NSString stringWithFormat: @"The aggregate field '%@' is not an output.", aggregateKey], identifier);
					}
					if ([aggregate[@"scope"] isEqual: @"group"]) {
						id group = aggregate[@"group"];
						if (![group isKindOfClass: [NSNumber class]] || ![groupIndexes containsObject: group]) {
							issue(@"error", @"unknown-group", @"The aggregate names a group the model does not declare.", identifier);
						}
					}
				}
			}
			if ([kind isEqualToString: @"barcode"]) {
				NSDictionary *barcode = element[@"barcode"];
				if (![barcode isKindOfClass: [NSDictionary class]] ||
					![barcode[@"type"] isKindOfClass: [NSNumber class]]) {
					issue(@"error", @"invalid-barcode", @"A barcode element needs a numeric type.", identifier);
				} else {
					id mode = barcode[@"payloadMode"];
					if (mode != nil && mode != [NSNull null] &&
						(![mode isKindOfClass: [NSString class]] ||
						 (![mode isEqualToString: @"canonical"] && ![mode isEqualToString: @"legacy"]))) {
						issue(@"error", @"invalid-barcode-payload-mode",
							  @"A barcode's payloadMode must be 'canonical' or 'legacy'.", identifier);
					}
					id field2 = barcode[@"field2"];
					if (field2 != nil && field2 != [NSNull null] &&
						(![field2 isKindOfClass: [NSString class]] || fieldMap[field2] == nil)) {
						issue(@"error", @"unknown-field",
							  [NSString stringWithFormat: @"The barcode's second field '%@' is not an output of this query.", field2], identifier);
					}
					if ([mode isKindOfClass: [NSString class]] && [mode isEqualToString: @"canonical"] &&
						[identifier isKindOfClass: [NSNumber class]]) {
						RptqDocumentElement *existing = nil;
						NSArray *oldSections = MADCLIOrderedSections(document, query);
						for (RptqDocumentSection *section in oldSections) {
							for (RptqDocumentSectionRows *row in section.hasRows) {
								for (RptqDocumentElement *candidate in row.hasObjects) {
									if (candidate.identifier == identifier.longLongValue) {
										existing = candidate;
										break;
									}
								}
								if (existing != nil) break;
							}
							if (existing != nil) break;
						}
						if ([existing isKindOfClass: [RptqDocumentElementBarcode class]] &&
							((RptqDocumentElementBarcode *)existing).payloadMode != MADBarcodePayloadModeCanonical) {
							issue(@"warning", @"barcode-payload-upgrade",
								  @"Switching this barcode from legacy to canonical payload formatting changes its encoded data: for example a declared-scale decimal 10.50 that legacy formatted as 11 (and locale symbols) will encode as exact canonical text. Review before applying.", identifier);
						}
					}
				}
			}
			if ([kind isEqualToString: @"image"]) {
				id image = element[@"image"];
				if (![image isKindOfClass: [NSString class]] ||
					[[NSData alloc] initWithBase64EncodedString: image options: 0] == nil) {
					issue(@"error", @"invalid-image", @"An image element needs base64 data.", identifier);
				}
			}
			if ([kind isEqualToString: @"group-key"]) {
				id group = element[@"group"];
				if (![group isKindOfClass: [NSNumber class]] || ![groupIndexes containsObject: group]) {
					issue(@"error", @"unknown-group",
						  @"The group key names a group the model does not declare.", identifier);
				}
			}
		}
	}
	return diagnostics;
}

#pragma mark - Apply

+ (BOOL)applyModel:(NSDictionary *)model
		  document:(MADHeadlessDocument *)document
			 query:(RptqQuery *)query
			 error:(NSError **)error {
	NSArray<NSDictionary *> *diagnostics = [self checkModel: model document: document query: query error: error];
	if (diagnostics == nil) return NO;
	for (NSDictionary *diagnostic in diagnostics) {
		if ([diagnostic[@"severity"] isEqual: @"error"]) {
			if (error) *error = MADCLIAuthoringError(@"E_LAYOUT", diagnostic[@"message"] ?: @"The layout is invalid.", @"layout");
			return NO;
		}
	}
	RptqDocument *rptqModel = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	if (query == nil) query = [self queryForDocument: rptqModel queryIdentifier: nil error: error];
	if (query == nil) return NO;
	RptqStoreContext *context = document.storeContext;
	NSMutableDictionary<NSString *, RptqQueryField *> *fieldMap = [NSMutableDictionary dictionary];
	MADCLIQueryFieldKeys(query, fieldMap);

	// Resolve every model section before changing the document.
	NSMutableDictionary<NSNumber *, NSDictionary *> *modelSections = [NSMutableDictionary dictionary];
	for (NSDictionary *section in model[@"sections"]) {
		if ([section isKindOfClass: [NSDictionary class]] && [section[@"id"] isKindOfClass: [NSNumber class]]) {
			modelSections[section[@"id"]] = section;
		}
	}
	// Delete the query's current elements and group bands, keeping its five
	// structural section objects (the document owns the root's). Remember
	// existing barcode payload modes so a model that omits payloadMode (for
	// example a pre-feature layout JSON) preserves legacy formatting instead
	// of silently upgrading the encoded payload; only genuinely new barcodes
	// default to canonical.
	NSMutableDictionary<NSNumber *, NSNumber *> *existingBarcodeModes = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSNumber *, id> *existingNumericFormats = [NSMutableDictionary dictionary];
	void (^collectModes)(RptqDocumentSection *) = ^(RptqDocumentSection *section) {
		for (RptqDocumentSectionRows *row in section.hasRows) {
			for (RptqDocumentElement *element in row.hasObjects.array) {
				if ([element isKindOfClass: [RptqDocumentElementBarcode class]]) {
					existingBarcodeModes[@(element.identifier)] =
						@(((RptqDocumentElementBarcode *)element).payloadMode);
				}
				NSDictionary *format = MADCLINumericFormatModel(element.numericFormat);
				if (format != nil) existingNumericFormats[@(element.identifier)] = format;
			}
		}
	};
	NSArray<RptqDocumentSection *> *oldSections = MADCLIOrderedSections(document, query);
	for (RptqDocumentSection *section in oldSections) {
		collectModes(section);
		for (RptqDocumentSectionRows *row in section.hasRows) {
			for (RptqDocumentElement *element in row.hasObjects.array) {
				[context deleteObject: element error: NULL];
			}
			row.hasObjects = [NSOrderedSet orderedSet];
		}
	}
	NSArray<RptqQueryGroup *> *oldGroups = query.hasQueryGroups.allObjects;
	for (RptqQueryGroup *group in oldGroups) {
		for (RptqDocumentSection *section in group.hasSection.allObjects) {
			collectModes(section);
			for (RptqDocumentSectionRows *row in section.hasRows) {
				for (RptqDocumentElement *element in row.hasObjects.array) {
					[context deleteObject: element error: NULL];
				}
				row.hasObjects = [NSOrderedSet orderedSet];
				[context deleteObject: row error: NULL];
			}
			[context deleteObject: section error: NULL];
		}
		[context deleteObject: group error: NULL];
	}
	query.hasQueryGroups = [NSSet set];

	NSMutableDictionary<NSNumber *, RptqDocumentSection *> *sectionByIdentifier = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSNumber *, RptqDocumentSection *> *structuralByType = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSNumber *, NSString *> *modelSectionTypes = [NSMutableDictionary dictionary];
	for (NSDictionary *section in model[@"sections"]) {
		NSNumber *identifier = section[@"id"];
		NSString *typeName = section[@"type"];
		if ([identifier isKindOfClass: [NSNumber class]] && [typeName isKindOfClass: [NSString class]]) {
			modelSectionTypes[identifier] = typeName;
		}
	}
	// Re-read the structural sections after the group deletions; ensure the
	// non-root query has all five.
	[query ensureStructuralSectionsInContext: context];
	for (RptqDocumentSection *section in [query orderedLayoutSectionsForDocument: rptqModel]) {
		if (section.type == MADDocumentSectionTypeGroupHeader || section.type == MADDocumentSectionTypeGroupFooter) continue;
		structuralByType[@(section.type)] = section;
		sectionByIdentifier[@(section.identifier)] = section;
		if (section.hasRows.count == 0) {
			RptqDocumentSectionRows *row = [RptqDocumentSectionRows newDocumentSectionRowsForManagedObjectContext: context];
			row.rowNumber = 0;
			row.layoutHeight = MAX(24.0, section.layoutHeight);
			row.inSection = section;
			[section addHasRowsFixed: row];
		}
	}
	// Model sections keep their ids when they name an existing structural section;
	// a group section is created through the groups below.  A model that renames a
	// structural section id is rejected here rather than silently reattached.
	for (NSDictionary *section in model[@"sections"]) {
		NSNumber *identifier = section[@"id"];
		NSString *typeName = section[@"type"];
		MADDocumentSectionType type = MADCLISectionTypeForName(typeName);
		if (type == MADDocumentSectionTypeGroupHeader || type == MADDocumentSectionTypeGroupFooter) continue;
		RptqDocumentSection *structural = structuralByType[@(type)];
		if (structural == nil) {
			if (error) *error = MADCLIAuthoringError(@"E_LAYOUT",
				[NSString stringWithFormat: @"The document has no %@ section.", typeName], @"layout");
			return NO;
		}
		sectionByIdentifier[identifier] = structural;
		NSNumber *height = section[@"height"];
		if ([height isKindOfClass: [NSNumber class]]) [structural setInterfaceHeight: height.doubleValue];
		structural.visibility = [section[@"visible"] isKindOfClass: [NSNumber class]]
			? [section[@"visible"] boolValue] : YES;
		if ([section[@"pageBreak"] isKindOfClass: [NSNumber class]]) {
			[structural setProducesFormFeed: [section[@"pageBreak"] boolValue]];
		}
	}

	NSMutableDictionary<NSNumber *, NSNumber *> *modelIndexByGroupIdentifier = [NSMutableDictionary dictionary];
	for (NSDictionary *groupObject in model[@"groups"]) {
		NSString *key = groupObject[@"field"];
		RptqQueryField *field = [key isKindOfClass: [NSString class]] ? fieldMap[key] : nil;
		RptqQueryGroup *group = [RptqQueryGroup newQueryGroupQueryWithSortOrder: 0 andManagedObjectContext: context];
		group.sort = [groupObject[@"sort"] isKindOfClass: [NSNumber class]] ? [groupObject[@"sort"] shortValue] : 0;
		if ([groupObject[@"weight"] isKindOfClass: [NSNumber class]]) {
			group.weight = [groupObject[@"weight"] shortValue];
		}
		if (field != nil) group.hasField = field;
		group.inQuery = query;
		[query addHasQueryGroupsObject: group];
		NSNumber *index = groupObject[@"index"];
		if ([index isKindOfClass: [NSNumber class]]) modelIndexByGroupIdentifier[@(group.identifier)] = index;

		RptqDocumentSection *header = [RptqDocumentSection newDocumentSectionOfType: MADDocumentSectionTypeGroupHeader
															 forManagedObjectContext: context];
		header.inGroup = group;
		[group addHasSectionObject: header];
		RptqDocumentSection *footer = [RptqDocumentSection newDocumentSectionOfType: MADDocumentSectionTypeGroupFooter
															 forManagedObjectContext: context];
		footer.inGroup = group;
		[group addHasSectionObject: footer];
		for (RptqDocumentSection *section in @[ header, footer ]) {
			RptqDocumentSectionRows *row = [RptqDocumentSectionRows newDocumentSectionRowsForManagedObjectContext: context];
			row.rowNumber = 0;
			row.layoutHeight = MAX(24.0, section.layoutHeight);
			row.inSection = section;
			[section addHasRowsFixed: row];
			[section setInterfaceHeight: 44.0];
		}
		// The model's group section ids map by their recorded type, not by the
		// order an unordered stored set happened to emit.
		NSArray *modelGroupSections = groupObject[@"sections"];
		if ([modelGroupSections isKindOfClass: [NSArray class]]) {
			for (NSUInteger i = 0; i < MIN((NSUInteger)2, modelGroupSections.count); i++) {
				NSNumber *identifier = modelGroupSections[i];
				if (![identifier isKindOfClass: [NSNumber class]]) continue;
				NSString *typeName = modelSectionTypes[identifier];
				RptqDocumentSection *mapped = nil;
				if ([typeName isEqualToString: @"group-header"]) mapped = header;
				else if ([typeName isEqualToString: @"group-footer"]) mapped = footer;
				if (mapped == nil) mapped = i == 0 ? header : footer;
				sectionByIdentifier[identifier] = mapped;
			}
		}
	}
	// The model's group indexes (1-based) name the declared groups; the renderer
	// addresses group levels from 0 in the weight-sorted order the formatter lays
	// out.  Resolve each declared index to that order once, so an element's group
	// reference maps to its section level even when the model's weights order the
	// groups differently from the array.
	NSMutableDictionary<NSNumber *, NSNumber *> *groupLevelByIndex = [NSMutableDictionary dictionary];
	NSArray<RptqQueryGroup *> *sortedGroups = [query sortedQueryGroups];
	for (NSUInteger level = 0; level < sortedGroups.count; level++) {
		NSNumber *index = modelIndexByGroupIdentifier[@(sortedGroups[level].identifier)];
		if (index != nil) groupLevelByIndex[index] = @(level);
	}
	// Group bands keep the model's own visibility, height and page break.
	for (NSDictionary *section in model[@"sections"]) {
		NSString *typeName = section[@"type"];
		if (![typeName isEqualToString: @"group-header"] && ![typeName isEqualToString: @"group-footer"]) continue;
		RptqDocumentSection *mapped = sectionByIdentifier[section[@"id"]];
		if (mapped == nil) continue;
		if ([section[@"height"] isKindOfClass: [NSNumber class]]) {
			[mapped setInterfaceHeight: [section[@"height"] doubleValue]];
		}
		if ([section[@"visible"] isKindOfClass: [NSNumber class]]) {
			mapped.visibility = [section[@"visible"] boolValue];
		}
		if ([section[@"pageBreak"] isKindOfClass: [NSNumber class]]) {
			[mapped setProducesFormFeed: [section[@"pageBreak"] boolValue]];
		}
	}
	// Elements that name a group section by the model id need that id; elements in
	// structural sections use the structural id.  Both are in the map now.
	for (NSDictionary *element in model[@"elements"]) {
		NSNumber *sectionIdentifier = element[@"section"];
		RptqDocumentSection *section = sectionByIdentifier[sectionIdentifier];
		if (section == nil) {
			if (error) *error = MADCLIAuthoringError(@"E_LAYOUT",
				[NSString stringWithFormat: @"The element %@ names an unknown section %@.",
				 element[@"id"], sectionIdentifier], @"layout");
			return NO;
		}
		RptqDocumentSectionRows *row = section.hasRows.firstObject;
		if (row == nil) {
			row = [RptqDocumentSectionRows newDocumentSectionRowsForManagedObjectContext: context];
			row.rowNumber = 0;
			row.layoutHeight = MAX(24.0, section.layoutHeight);
			row.inSection = section;
			[section addHasRowsFixed: row];
		}
		NSString *kind = element[@"kind"];
		RptqDocumentElement *created = nil;
		if ([kind isEqualToString: @"static-label"] || [kind isEqualToString: @"line"]) {
			RptqDocumentElementLabel *label = (RptqDocumentElementLabel *)[context insertObjectForEntity:
				NSStringFromClass([RptqDocumentElementLabel class]) identifier: 0];
			label.type = (int16_t)MADPrintPageElementTypeLabelStatic;
			label.text = [element[@"text"] isKindOfClass: [NSString class]] ? element[@"text"] : @"";
			if ([kind isEqualToString: @"line"]) {
				label.text = @"";
				if (label.border != nil && label.border.width != nil) label.border.width.bottom = 1.5f;
			}
			created = label;
		} else if ([kind isEqualToString: @"data-field"]) {
			NSString *showAs = [element[@"showAs"] isKindOfClass: [NSString class]] ? element[@"showAs"] : @"text";
			RptqQueryField *field = fieldMap[element[@"field"]];
			if ([showAs isEqualToString: @"image-png"]) {
				RptqDocumentElementImage *imageElement =
					(RptqDocumentElementImage *)[context insertObjectForEntity:
					NSStringFromClass([RptqDocumentElementImage class]) identifier: 0];
				imageElement.type = (int16_t)MADPrintPageElementTypeImage;
				imageElement.presentation = MADImageElementPresentationFieldPNG;
				imageElement.referencesField = field;
				[imageElement setPngData: nil];
				created = imageElement;
			} else {
				RptqDocumentElementLabelDataField *fieldElement =
					(RptqDocumentElementLabelDataField *)[context insertObjectForEntity:
					NSStringFromClass([RptqDocumentElementLabelDataField class]) identifier: 0];
				fieldElement.type = (int16_t)MADPrintPageElementTypeLabelDynamic;
				fieldElement.referencesQueryField = field;
				fieldElement.fieldID = [element[@"field"] isKindOfClass: [NSString class]] ? element[@"field"] : @"";
				fieldElement.tableID = field.inQueryTable.alias ?: field.inQueryTable.upstreamQuery.name ?: @"";
				fieldElement.text = [element[@"text"] isKindOfClass: [NSString class]]
					? element[@"text"] : [NSString stringWithFormat: @"[%@]", element[@"field"]];
				created = fieldElement;
			}
		} else if ([kind isEqualToString: @"aggregate"]) {
			RptqDocumentElementAggregate *aggregate =
				(RptqDocumentElementAggregate *)[context insertObjectForEntity:
				NSStringFromClass([RptqDocumentElementAggregate class]) identifier: 0];
			aggregate.type = (int16_t)MADPrintPageElementTypeAggregate;
			NSDictionary *spec = element[@"aggregate"];
			NSString *function = spec[@"function"];
			aggregate.functionType = [function isEqual: @"mean"] ? MTAggregateFunctionTypeMean :
				[function isEqual: @"count"] ? MTAggregateFunctionTypeCount :
				[function isEqual: @"min"] ? MTAggregateFunctionTypeMin :
				[function isEqual: @"max"] ? MTAggregateFunctionTypeMax :
				[function isEqual: @"first"] ? MTAggregateFunctionTypeFirst :
				[function isEqual: @"last"] ? MTAggregateFunctionTypeLast : MTAggregateFunctionTypeSum;
			NSString *scope = spec[@"scope"];
			aggregate.groupType = [scope isEqual: @"page"] ? MTAggregateGroupByTypePage :
				[scope isEqual: @"group"] ? MTAggregateGroupByTypeSection : MTAggregateGroupByTypeReport;
			if ([scope isEqual: @"group"]) {
				// The model's group index is 1-based; the renderer addresses the
				// first group level as 0 in weight-sorted order.
				NSNumber *groupIndex = [spec[@"group"] isKindOfClass: [NSNumber class]]
					? spec[@"group"] : @1;
				NSNumber *level = groupLevelByIndex[groupIndex];
				aggregate.groupNumber = (int32_t)(level != nil
					? level.integerValue
					: MAX(0, groupIndex.integerValue - 1));
			}
			NSString *key = spec[@"field"];
			if ([key isKindOfClass: [NSString class]]) aggregate.aggregateField = fieldMap[key];
			created = aggregate;
		} else if ([kind isEqualToString: @"barcode"]) {
			RptqDocumentElementBarcode *barcode =
				(RptqDocumentElementBarcode *)[context insertObjectForEntity:
				NSStringFromClass([RptqDocumentElementBarcode class]) identifier: 0];
			barcode.type = (int16_t)MADPrintPageElementTypeBarcode;
			NSDictionary *spec = element[@"barcode"];
			barcode.barcodeType = [spec[@"type"] isKindOfClass: [NSNumber class]] ? [spec[@"type"] shortValue] : 0;
			barcode.humanReadable = [spec[@"humanReadable"] isKindOfClass: [NSNumber class]]
				? [spec[@"humanReadable"] boolValue] : YES;
			barcode.scale = [spec[@"scale"] isKindOfClass: [NSNumber class]] ? [spec[@"scale"] floatValue] : 1.0f;
			barcode.barcodeHeight = [spec[@"height"] isKindOfClass: [NSNumber class]] ? [spec[@"height"] shortValue] : 40;
			if ([spec[@"staticInput"] isKindOfClass: [NSString class]]) {
				barcode.useStaticInput1 = YES;
				barcode.inputStatic1 = spec[@"staticInput"];
			} else if ([spec[@"field"] isKindOfClass: [NSString class]]) {
				barcode.referencesField1 = fieldMap[spec[@"field"]];
			}
			// New barcode creation defaults to the canonical machine-payload policy;
			// an existing element whose model omits payloadMode preserves its
			// stored mode (no silent legacy-to-canonical upgrade), and 'legacy' is
			// accepted when stated explicitly.
			id modeValue = spec[@"payloadMode"];
			if ([modeValue isKindOfClass: [NSString class]] && [modeValue isEqualToString: @"legacy"]) {
				barcode.payloadMode = MADBarcodePayloadModeLegacy;
			} else if ([modeValue isKindOfClass: [NSString class]] && [modeValue isEqualToString: @"canonical"]) {
				barcode.payloadMode = MADBarcodePayloadModeCanonical;
			} else if ([element[@"id"] isKindOfClass: [NSNumber class]] &&
					   existingBarcodeModes[element[@"id"]] != nil) {
				barcode.payloadMode = (MADBarcodePayloadMode)[existingBarcodeModes[element[@"id"]] integerValue];
			} else {
				barcode.payloadMode = MADBarcodePayloadModeCanonical;
			}
			if ([spec[@"staticInput2"] isKindOfClass: [NSString class]]) {
				barcode.useStaticInput2 = YES;
				barcode.inputStatic2 = spec[@"staticInput2"];
			} else if ([spec[@"field2"] isKindOfClass: [NSString class]]) {
				barcode.referencesField2 = fieldMap[spec[@"field2"]];
			}
			created = barcode;
		} else if ([kind isEqualToString: @"group-key"]) {
			RptqDocumentElementGroupKey *groupKey =
				(RptqDocumentElementGroupKey *)[context insertObjectForEntity:
				NSStringFromClass([RptqDocumentElementGroupKey class]) identifier: 0];
			groupKey.type = (int16_t)MADPrintPageElementTypeGroupKey;
			NSNumber *groupIndex = [element[@"group"] isKindOfClass: [NSNumber class]]
				? element[@"group"] : @1;
			NSNumber *level = groupLevelByIndex[groupIndex];
			groupKey.groupNumber = (int16_t)(level != nil
				? level.integerValue
				: MAX(0, groupIndex.integerValue - 1));
			created = groupKey;
		} else if ([kind isEqualToString: @"image"]) {
			NSData *png = [[NSData alloc] initWithBase64EncodedString: element[@"image"] options: 0];
			RptqDocumentElementImage *image =
				(RptqDocumentElementImage *)[context insertObjectForEntity:
				NSStringFromClass([RptqDocumentElementImage class]) identifier: 0];
			image.type = (int16_t)MADPrintPageElementTypeImage;
			[image setPngData: png];
			created = image;
		}
		if (created == nil) continue;
		NSDictionary *frame = element[@"frame"];
		[created setSizeWidth: (float)[frame[@"width"] doubleValue] height: (float)[frame[@"height"] doubleValue]];
		[section addDocumentObject: created
					 withDropPoint: CGPointMake([frame[@"x"] doubleValue], [frame[@"y"] doubleValue])
			  managedObjectContext: context];
		[created setOriginPoint: CGPointMake([frame[@"x"] doubleValue], [frame[@"y"] doubleValue])];
		created.inSectionRow = row;
		NSDictionary *style = element[@"style"];
		if ([style isKindOfClass: [NSDictionary class]]) {
			if ([style[@"font"] isKindOfClass: [NSString class]]) created.fontname = style[@"font"];
			if ([style[@"size"] isKindOfClass: [NSNumber class]]) created.fontsize = [style[@"size"] doubleValue];
			if (created.textStyle != nil) {
				if ([style[@"bold"] isKindOfClass: [NSNumber class]]) created.textStyle.bold = [style[@"bold"] boolValue];
				if ([style[@"italic"] isKindOfClass: [NSNumber class]]) created.textStyle.italic = [style[@"italic"] boolValue];
				if ([style[@"underline"] isKindOfClass: [NSNumber class]]) created.textStyle.underline = [style[@"underline"] boolValue];
				if ([style[@"strikethrough"] isKindOfClass: [NSNumber class]]) created.textStyle.strikethrough = [style[@"strikethrough"] boolValue];
			}
			if (created.alignment != nil) {
				if ([style[@"horizontal"] isKindOfClass: [NSNumber class]]) created.alignment.horizontal = [style[@"horizontal"] shortValue];
				if ([style[@"vertical"] isKindOfClass: [NSNumber class]]) created.alignment.vertical = [style[@"vertical"] shortValue];
			}
			NSDictionary *border = style[@"border"];
			if ([border isKindOfClass: [NSDictionary class]] && created.border != nil && created.border.width != nil) {
				for (NSString *side in @[ @"top", @"bottom", @"left", @"right" ]) {
					if ([border[side] isKindOfClass: [NSNumber class]]) {
						if ([side isEqual: @"top"]) created.border.width.top = [border[side] doubleValue];
						if ([side isEqual: @"bottom"]) created.border.width.bottom = [border[side] doubleValue];
						if ([side isEqual: @"left"]) created.border.width.left = [border[side] doubleValue];
						if ([side isEqual: @"right"]) created.border.width.right = [border[side] doubleValue];
					}
				}
			}
			NSDictionary *padding = style[@"padding"];
			if ([padding isKindOfClass: [NSDictionary class]] && created.padding != nil) {
				if ([padding[@"top"] isKindOfClass: [NSNumber class]]) created.padding.top = [padding[@"top"] doubleValue];
				if ([padding[@"bottom"] isKindOfClass: [NSNumber class]]) created.padding.bottom = [padding[@"bottom"] doubleValue];
				if ([padding[@"left"] isKindOfClass: [NSNumber class]]) created.padding.left = [padding[@"left"] doubleValue];
				if ([padding[@"right"] isKindOfClass: [NSNumber class]]) created.padding.right = [padding[@"right"] doubleValue];
			}
			NSDictionary *margin = style[@"margin"];
			if ([margin isKindOfClass: [NSDictionary class]] && created.margin != nil) {
				if ([margin[@"top"] isKindOfClass: [NSNumber class]]) created.margin.top = [margin[@"top"] doubleValue];
				if ([margin[@"bottom"] isKindOfClass: [NSNumber class]]) created.margin.bottom = [margin[@"bottom"] doubleValue];
				if ([margin[@"left"] isKindOfClass: [NSNumber class]]) created.margin.left = [margin[@"left"] doubleValue];
				if ([margin[@"right"] isKindOfClass: [NSNumber class]]) created.margin.right = [margin[@"right"] doubleValue];
			}
		}
		NSNumber *elementID = [element[@"id"] isKindOfClass: [NSNumber class]] ? element[@"id"] : nil;
		id numericFormatValue = element[@"numericFormat"];
		if (numericFormatValue != nil) {
			MADCLIApplyNumericFormatModel(created, numericFormatValue, context);
		} else if (elementID != nil && existingNumericFormats[elementID] != nil) {
			MADCLIApplyNumericFormatModel(created, existingNumericFormats[elementID], context);
		}
		CGRect rect = MADCLIElementFrame(created);
		if (rect.origin.y + rect.size.height + 6.0 > section.layoutHeight) {
			[section setInterfaceHeight: ceil(rect.origin.y + rect.size.height + 8.0)];
		}
	}
	[document invalidateQueryAndModelCaches];
	return YES;
}

#pragma mark - Verify

+ (NSArray<NSDictionary *> *)verifyDocument:(MADHeadlessDocument *)document
									  query:(RptqQuery *)query {
	NSMutableArray<NSDictionary *> *issues = [NSMutableArray array];
	if (document.currentResult == nil) {
		[document resetCache];
	}
	if (document.currentResult == nil) {
		[issues addObject: @{ @"severity": @"error", @"code": @"no-result",
							  @"message": @"The document has no published result; refresh it first." }];
		return issues;
	}
	Class exporterClass = [MADReportExporterRegistry exporterClassForFormat: @"json-report"];
	if (exporterClass == Nil || ![exporterClass isAvailable]) {
		[issues addObject: @{ @"severity": @"error", @"code": @"no-renderer",
							  @"message": @"This build has no json-report renderer to walk pages with." }];
		return issues;
	}
	NSString *temporaryRoot = [MADURLFactory newURLLocalTemporaryDirectory].path;
	NSString *temporary = temporaryRoot.length > 0
		? [temporaryRoot stringByAppendingPathComponent:
			[NSString stringWithFormat: @"mad-layout-verify-%@.json", [[NSUUID UUID] UUIDString]]]
		: nil;
	if (temporary.length == 0) {
		[issues addObject: @{ @"severity": @"error", @"code": @"render-failed",
							  @"message": @"The page walk failed." }];
		return issues;
	}
	NSURL *temporaryURL = [NSURL fileURLWithPath: temporary];
	id <MADReportExporting> exporter = [[(Class)exporterClass alloc] init];
	NSError *exportError = nil;
	if (![exporter exportDocument: document toURL: temporaryURL options: 0 error: &exportError]) {
		[issues addObject: @{ @"severity": @"error", @"code": @"render-failed",
							  @"message": exportError.localizedDescription ?: @"The page walk failed." }];
		return issues;
	}
	NSData *data = [NSData dataWithContentsOfURL: temporaryURL options: 0 error: NULL];
	[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
	NSDictionary *object = data != nil ? [NSJSONSerialization JSONObjectWithData: data options: 0 error: NULL] : nil;
	NSDictionary *report = [object isKindOfClass: [NSDictionary class]] ? object[@"report"] : nil;
	NSArray *pages = [report isKindOfClass: [NSDictionary class]] ? report[@"pages"] : nil;
	if (![pages isKindOfClass: [NSArray class]]) {
		[issues addObject: @{ @"severity": @"error", @"code": @"malformed-report",
							  @"message": @"The renderer did not produce a pages array." }];
		return issues;
	}
	CGSize paper = document.paperSize;
	if (pages.count == 0) {
		[issues addObject: @{ @"severity": @"warning", @"code": @"no-pages",
							  @"message": @"The result produced no pages." }];
	}
	NSUInteger index = 0;
	for (NSDictionary *page in pages) {
		if (![page isKindOfClass: [NSDictionary class]]) { index++; continue; }
		NSArray *sections = page[@"sections"];
		if (![sections isKindOfClass: [NSArray class]]) { index++; continue; }
		for (NSDictionary *section in sections) {
			if (![section isKindOfClass: [NSDictionary class]]) continue;
			NSArray *rows = section[@"rows"];
			if (![rows isKindOfClass: [NSArray class]]) continue;
			for (NSDictionary *row in rows) {
				if (![row isKindOfClass: [NSDictionary class]]) continue;
				NSArray *lines = row[@"lines"];
				if (![lines isKindOfClass: [NSArray class]]) continue;
				for (NSDictionary *line in lines) {
					if (![line isKindOfClass: [NSDictionary class]]) continue;
					NSArray *frame = line[@"frame"];
					if (![frame isKindOfClass: [NSArray class]] || frame.count != 4) continue;
					double x = [frame[0] doubleValue], y = [frame[1] doubleValue];
					double w = [frame[2] doubleValue], h = [frame[3] doubleValue];
					NSString *kind = line[@"kind"] ?: @"";
					if (x + w > paper.width + 1.0 || y + h > paper.height + 1.0) {
						[issues addObject: @{ @"severity": @"warning", @"code": @"out-of-page",
											  @"page": @(index), @"kind": kind,
											  @"message": [NSString stringWithFormat:
												@"A %@ line extends past the page at %.1f,%.1f %.1fx%.1f.",
												kind, x, y, w, h] }];
					}
					BOOL textKind = [kind isEqualToString: @"LabelDynamic"] ||
						[kind isEqualToString: @"Aggregate"] || [kind isEqualToString: @"GroupKey"];
					NSString *text = line[@"text"];
					// A bound value may legitimately resolve to NULL or have no value
					// on this row; the renderer then omits `text` entirely.  Only an
					// explicit empty string is a rendering defect.
					if (textKind && [text isKindOfClass: [NSString class]] && text.length == 0) {
						[issues addObject: @{ @"severity": @"warning", @"code": @"empty-text",
											  @"page": @(index), @"kind": kind,
											  @"message": @"A bound element rendered an empty string." }];
					}
				}
			}
		}
		index++;
	}
	(void)query;
	return issues;
}

#pragma mark - Kinds

+ (NSArray<NSDictionary *> *)kindCapabilities {
	NSMutableArray *kinds = [NSMutableArray array];
	void (^add)(NSString *, NSString *, BOOL, BOOL, BOOL, NSDictionary *) =
		^(NSString *name, NSString *createdBy, BOOL create, BOOL edit, BOOL render, NSDictionary *properties) {
		[kinds addObject: @{ @"kind": name,
							 @"persistedClass": createdBy,
							 @"capabilities": @{ @"create": @(create), @"edit": @(edit),
												 @"emit": @YES, @"preview": @(render), @"designer": @(render),
												 @"render": @(render) },
							 @"properties": properties }];
	};
	add(@"static-label", @"RptqDocumentElementLabel", YES, YES, YES,
		@{ @"text": @"string", @"style": @"object" });
	add(@"line", @"RptqDocumentElementLabel", YES, YES, YES,
		@{ @"style.border": @"object" });
	add(@"data-field", @"RptqDocumentElementLabelDataField", YES, YES, YES,
		@{ @"field": @"field-key", @"showAs": @[ @"text", @"image-png" ], @"text": @"string", @"style": @"object", @"numericFormat": @"object-or-null" });
	add(@"aggregate", @"RptqDocumentElementAggregate", YES, YES, YES,
		@{ @"aggregate.function": @[ @"sum", @"mean", @"count", @"min", @"max", @"first", @"last" ],
		   @"aggregate.scope": @[ @"report", @"page", @"group" ],
		   @"aggregate.field": @"field-key?", @"aggregate.group": @"integer", @"numericFormat": @"object-or-null" });
	add(@"barcode", @"RptqDocumentElementBarcode", YES, YES, YES,
		@{ @"barcode.type": @"integer", @"barcode.staticInput": @"string?",
		   @"barcode.field": @"field-key?", @"barcode.staticInput2": @"string?",
		   @"barcode.field2": @"field-key?",
		   @"barcode.payloadMode": @[ @"canonical", @"legacy" ],
		   @"barcode.humanReadable": @"boolean" });
	add(@"image", @"RptqDocumentElementImage", YES, YES, YES,
		@{ @"image": @"base64-png" });
	add(@"group-key", @"RptqDocumentElementGroupKey", YES, YES, YES,
		@{ @"group": @"integer" });
	add(@"formula", @"RptqDocumentElementFormula", NO, NO, NO,
		@{ @"formula.source": @"expression", @"note": @"preserved in emit; creating a formula is not supported by this build" });
	add(@"chart", @"RptqDocumentElementChart", NO, NO, NO,
		@{ @"note": @"preserved in emit only; no chart renderer is linked" });
	add(@"label-link", @"RptqDocumentElementLabelLink", NO, NO, NO,
		@{ @"text": @"string", @"url": @"string", @"note": @"preserved in emit; label-link semantics are not verified" });
	return kinds;
}

@end
