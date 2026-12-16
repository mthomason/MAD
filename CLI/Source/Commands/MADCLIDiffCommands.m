//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIDiffCommands.m
//  mad
//

#import "MADCLIDiffCommands.h"
#import "MADCLIAuthoringCommands.h"
#import "MADCLIAuthoringSupport.h"
#import "MADCLIAuthoringSources.h"
#import "MADCLILayoutInterchange.h"

#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADDocumentStore.h>
#import <MAD/RptqStoreContext.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabase+Extras.h>
#import <MAD/RptqDatabaseCredentals.h>
#import <MAD/RptqDatabaseSchemaTable.h>
#import <MAD/RptqDatabaseSchemaField.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>
#import <MAD/RptqQueryTable.h>
#import <MAD/RptqQueryField.h>
#import <MAD/RptqQueryLinks.h>
#import <MAD/RptqQueryPredicate.h>
#import <MAD/RptqQuerySort.h>
#import <MAD/RptqQueryGroup.h>
#import <MAD/RptqDocumentSection.h>
#import <MAD/RptqDocumentSection+Extras.h>
#import <MAD/RptqRect.h>
#import <MAD/RptqPoint.h>
#import <MAD/RptqSize.h>
#import <MAD/RptqDocumentElementLabel.h>
#import <MAD/RptqDocumentElementLabelDataField.h>
#import <MAD/RptqDocumentElementAggregate.h>
#import <MAD/RptqDocumentSectionRows.h>
#import <MAD/RptqDocumentElement.h>
#import <MADAPI/MADConnectionsPropertiesProtocol.h>
#import <MADAPI/MADDatabaseType.h>
#import <MADFoundation/MADDataType.h>

static NSString *MADCLIDiffQueryKey(RptqQuery *query, NSUInteger ordinal) {
	if (query.name.length > 0) return [NSString stringWithFormat: @"%lu:%@", (unsigned long)ordinal, query.name];
	return [NSString stringWithFormat: @"%lu", (unsigned long)ordinal];
}

static NSString *MADCLIDiffFieldKey(RptqQueryField *field) {
	NSString *alias = field.inQueryTable.alias ?: field.inQueryTable.upstreamQuery.name ?:
		field.inQueryTable.databaseSchemaTable.name ?: @"";
	return [NSString stringWithFormat: @"%@.%@", alias, field.databaseSchemaField.name ?: @""];
}

static NSDictionary *MADCLIDiffDocumentDictionary(MADHeadlessDocument *document, NSString *scope, NSError **error) {
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];
	if (model == nil) {
		if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"The document has no readable model.", @"diff");
		return nil;
	}
	NSMutableArray<RptqQuery *> *queries = [NSMutableArray array];
	NSMutableSet<NSNumber *> *seen = [NSMutableSet set];
	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		for (RptqQuery *query in database.hasQueries) {
			if ([seen containsObject: @(query.identifier)]) continue;
			[seen addObject: @(query.identifier)];
			[queries addObject: query];
		}
	}
	if (model.rootQuery != nil && ![seen containsObject: @(model.rootQuery.identifier)]) {
		[queries addObject: model.rootQuery];
	}
	[queries sortUsingComparator: ^NSComparisonResult(RptqQuery *a, RptqQuery *b) {
		return [@(a.identifier) compare: @(b.identifier)];
	}];
	NSMutableDictionary<NSNumber *, NSString *> *keyByQuery = [NSMutableDictionary dictionary];
	for (NSUInteger i = 0; i < queries.count; i++) {
		keyByQuery[@(queries[i].identifier)] = MADCLIDiffQueryKey(queries[i], i);
	}

	NSMutableDictionary *root = [NSMutableDictionary dictionary];
	root[@"type"] = model.rootQuery != nil ? @"composed" : @"standard";
	if (scope == nil || [scope isEqualToString: @"all"] || [scope isEqualToString: @"sources"]) {
		NSMutableDictionary *databases = [NSMutableDictionary dictionary];
		NSArray<RptqDatabase *> *orderedDatabases = [model.hasDatabaseSchemas.allObjects sortedArrayUsingComparator:
			^NSComparisonResult(RptqDatabase *a, RptqDatabase *b) {
			return [@(a.identifier) compare: @(b.identifier)];
		}];
		NSUInteger databaseIndex = 0;
		for (RptqDatabase *database in orderedDatabases) {
			NSObject <MADConnectionsPropertiesProtocol> *stored =
				(NSObject <MADConnectionsPropertiesProtocol> *)database.ownedByUser;
			NSMutableDictionary *entry = [@{
				@"driver": MADCLIDriverTokenForDatabase(database),
				@"host": stored.host ?: @"",
				@"port": @(stored.port),
				@"server": stored.server ?: @"",
				@"database": stored.database ?: @"",
				@"url": stored.url ?: @"",
			} mutableCopy];
			NSMutableArray *tables = [NSMutableArray array];
			for (RptqDatabaseSchemaTable *table in [database.hasTables.allObjects sortedArrayUsingComparator:
				^NSComparisonResult(RptqDatabaseSchemaTable *a, RptqDatabaseSchemaTable *b) {
				return [a.name compare: b.name];
			}]) {
				NSMutableArray *fields = [NSMutableArray array];
				for (RptqDatabaseSchemaField *field in [table.hasFields.array sortedArrayUsingComparator:
					^NSComparisonResult(RptqDatabaseSchemaField *a, RptqDatabaseSchemaField *b) {
					return [a.name compare: b.name];
				}]) {
					[fields addObject: @{ @"name": field.name ?: @"",
										  @"type": MADCLIStableDataTypeName(field.dataType),
										  @"native": @(field.dataTypeNative),
										  @"width": @(field.width), @"scale": @(field.decimals),
										  @"primaryKey": @(field.primaryKey) }];
				}
				[tables addObject: @{ @"name": table.name ?: @"", @"fields": fields }];
			}
			entry[@"tables"] = tables;
			databases[[NSString stringWithFormat: @"database-%lu", (unsigned long)databaseIndex++]] = entry;
		}
		root[@"sources"] = databases;
	}
	if (scope == nil || [scope isEqualToString: @"all"] || [scope isEqualToString: @"query"]) {
		NSMutableDictionary *queryObjects = [NSMutableDictionary dictionary];
		for (RptqQuery *query in queries) {
			NSMutableDictionary *entry = [NSMutableDictionary dictionary];
			entry[@"name"] = query.name ?: @"";
			entry[@"composing"] = @([query isComposing]);
			NSMutableArray *inputs = [NSMutableArray array];
			for (RptqQueryTable *table in [query.hasQueryTables.allObjects sortedArrayUsingComparator:
				^NSComparisonResult(RptqQueryTable *a, RptqQueryTable *b) {
				return [a.alias compare: b.alias];
			}]) {
				NSMutableArray *fields = [NSMutableArray array];
				for (RptqQueryField *field in table.hasQueryFields) {
					[fields addObject: @{ @"field": field.databaseSchemaField.name ?: @"",
										  @"type": MADCLIStableDataTypeName(field.databaseSchemaField.dataType),
										  @"outputKey": field.outputKey ?: @"",
										  @"outputIndex": @(field.outputIndex) }];
				}
				[fields sortUsingComparator: ^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
					return [a[@"field"] compare: b[@"field"]];
				}];
				[inputs addObject: @{ @"alias": table.alias ?: @"",
									  @"upstream": table.upstreamQuery != nil
										? keyByQuery[@(table.upstreamQuery.identifier)] ?: @"unknown" : @"",
									  @"fields": fields }];
			}
			entry[@"inputs"] = inputs;
			NSMutableArray *links = [NSMutableArray array];
			for (RptqQueryLinks *link in query.hasQueryLinks) {
				[links addObject: @{ @"left": MADCLIDiffFieldKey(link.hasLeftField),
									 @"right": MADCLIDiffFieldKey(link.hasRightField),
									 @"type": @(link.type) }];
			}
			[links sortUsingComparator: ^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
				NSComparisonResult ordered = [a[@"left"] compare: b[@"left"]];
				if (ordered != NSOrderedSame) return ordered;
				ordered = [a[@"right"] compare: b[@"right"]];
				if (ordered != NSOrderedSame) return ordered;
				return [a[@"type"] compare: b[@"type"]];
			}];
			entry[@"links"] = links;
			NSMutableArray *predicates = [NSMutableArray array];
			for (RptqQueryPredicate *predicate in query.hasQueryPredicate) {
				[predicates addObject: @{ @"left": predicate.hasLeftField != nil
											? MADCLIDiffFieldKey(predicate.hasLeftField) : predicate.leftFieldID ?: @"",
										  @"op": @(predicate.comparson),
										  @"right": predicate.hasRightField != nil
											? MADCLIDiffFieldKey(predicate.hasRightField) : predicate.rigthFieldID ?: @"" }];
			}
			[predicates sortUsingComparator: ^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
				NSComparisonResult ordered = [a[@"left"] compare: b[@"left"]];
				if (ordered != NSOrderedSame) return ordered;
				ordered = [a[@"op"] compare: b[@"op"]];
				if (ordered != NSOrderedSame) return ordered;
				return [a[@"right"] compare: b[@"right"]];
			}];
			entry[@"predicates"] = predicates;
			if (query.hasQuerySort != nil) {
				entry[@"sort"] = @{ @"field": query.hasQuerySort.hasField != nil
									  ? MADCLIDiffFieldKey(query.hasQuerySort.hasField) : @"",
									@"ascending": @(query.hasQuerySort.ascending) };
			} else {
				entry[@"sort"] = [NSNull null];
			}
			NSMutableArray *groupObjects = [NSMutableArray array];
			for (RptqQueryGroup *group in [query sortedQueryGroups]) {
				[groupObjects addObject: @{ @"field": group.hasField != nil ? MADCLIDiffFieldKey(group.hasField) : @"",
											@"sort": @(group.sort), @"weight": @(group.weight) }];
			}
			entry[@"groups"] = groupObjects;
			queryObjects[keyByQuery[@(query.identifier)]] = entry;
		}
		root[@"queries"] = queryObjects;
	}
	if (scope == nil || [scope isEqualToString: @"all"] || [scope isEqualToString: @"layout"]) {
		NSMutableDictionary *layouts = [NSMutableDictionary dictionary];
		for (RptqQuery *query in queries) {
			NSMutableArray *sections = [NSMutableArray array];
			NSMutableArray *elements = [NSMutableArray array];
			for (RptqDocumentSection *section in [query orderedLayoutSectionsForDocument: model]) {
				[sections addObject: @{ @"type": @(section.type),
										@"height": @(section.layoutHeight),
										@"visible": @(section.visibility),
										@"pageBreak": @([section producesFormFeed]),
										@"group": section.inGroup != nil ? @(section.inGroup.weight) : [NSNull null] }];
				for (RptqDocumentSectionRows *row in section.hasRows) {
					for (RptqDocumentElement *element in row.hasObjects) {
						CGFloat x = 0, y = 0, w = 0, h = 0;
						if (element.rect.origin != nil) { x = element.rect.origin.x; y = element.rect.origin.y; }
						if (element.rect.size != nil) { w = element.rect.size.width; h = element.rect.size.height; }
						NSMutableDictionary *entry = [@{
							@"type": @(element.type),
							@"frame": @[ @(x), @(y), @(w), @(h) ],
							@"font": element.fontname ?: @"",
							@"size": @(element.fontsize),
							@"text": @"",
						} mutableCopy];
						if ([element isKindOfClass: [RptqDocumentElementLabel class]]) {
							entry[@"text"] = ((RptqDocumentElementLabel *)element).text ?: @"";
						}
						if ([element isKindOfClass: [RptqDocumentElementLabelDataField class]]) {
							RptqDocumentElementLabelDataField *dataField = (RptqDocumentElementLabelDataField *)element;
							entry[@"text"] = dataField.text ?: @"";
							entry[@"field"] = dataField.referencesQueryField != nil
								? MADCLIDiffFieldKey(dataField.referencesQueryField) : @"";
						}
						if ([element isKindOfClass: [RptqDocumentElementAggregate class]]) {
							RptqDocumentElementAggregate *aggregate = (RptqDocumentElementAggregate *)element;
							entry[@"aggregate"] = @{ @"function": @(aggregate.functionType),
													 @"scope": @(aggregate.groupType),
													 @"group": @(aggregate.groupNumber),
													 @"field": aggregate.aggregateField != nil
														? MADCLIDiffFieldKey(aggregate.aggregateField) : @"" };
						}
						[elements addObject: entry];
					}
				}
			}
			layouts[keyByQuery[@(query.identifier)]] = @{ @"sections": sections, @"elements": elements };
		}
		root[@"layouts"] = layouts;
	}
	return root;
}

static void MADCLIDiffValues(id before, id after, NSString *path, NSString *scope,
							 NSMutableArray<NSDictionary *> *changes) {
	if (before == nil && after == nil) return;
	if ((before == nil || before == [NSNull null]) && (after == nil || after == [NSNull null])) return;
	if (before == nil || before == [NSNull null]) {
		[changes addObject: @{ @"scope": scope, @"path": path, @"kind": @"added", @"after": after ?: [NSNull null] }];
		return;
	}
	if (after == nil || after == [NSNull null]) {
		[changes addObject: @{ @"scope": scope, @"path": path, @"kind": @"removed", @"before": before ?: [NSNull null] }];
		return;
	}
	if ([before isKindOfClass: [NSDictionary class]] && [after isKindOfClass: [NSDictionary class]]) {
		NSMutableSet *keys = [NSMutableSet setWithArray: [before allKeys]];
		[keys addObjectsFromArray: [after allKeys]];
		for (NSString *key in [[keys allObjects] sortedArrayUsingSelector: @selector(compare:)]) {
			MADCLIDiffValues(before[key], after[key],
							 path.length > 0 ? [NSString stringWithFormat: @"%@.%@", path, key] : key,
							 scope, changes);
		}
		return;
	}
	if ([before isKindOfClass: [NSArray class]] && [after isKindOfClass: [NSArray class]]) {
		NSUInteger count = MAX([before count], [after count]);
		for (NSUInteger i = 0; i < count; i++) {
			id left = i < [before count] ? before[i] : nil;
			id right = i < [after count] ? after[i] : nil;
			MADCLIDiffValues(left, right, [NSString stringWithFormat: @"%@[%lu]", path, (unsigned long)i],
							 scope, changes);
		}
		return;
	}
	if (![before isEqual: after]) {
		[changes addObject: @{ @"scope": scope, @"path": path, @"kind": @"changed",
							   @"before": before, @"after": after }];
	}
}

MADCLIOutcome *MADCLIDiffCommand(MADCLIContext *context, NSError **error) {
	if (context.operands.count != 2) return MADCLIAuthoringUsageOutcome(@"diff needs BEFORE and AFTER.");
	NSString *scope = [context.options stringForOptionNamed: @"scope"] ?: @"all";
	if (![@[ @"all", @"query", @"layout", @"sources" ] containsObject: scope]) {
		return MADCLIAuthoringUsageOutcome(@"--scope accepts all, query, layout or sources.");
	}
	MADCLIOutcome *failure = nil;
	MADHeadlessDocument *beforeDocument = MADCLIAuthoringOpenDocument(context,
		[NSURL fileURLWithPath: [context resolvePath: context.operands[0]]], &failure);
	if (beforeDocument == nil) return failure;
	MADHeadlessDocument *afterDocument = MADCLIAuthoringOpenDocument(context,
		[NSURL fileURLWithPath: [context resolvePath: context.operands[1]]], &failure);
	if (afterDocument == nil) return failure;
	NSDictionary *before = MADCLIDiffDocumentDictionary(beforeDocument, scope, error);
	NSDictionary *after = MADCLIDiffDocumentDictionary(afterDocument, scope, error);
	if (before == nil || after == nil) return MADCLIAuthoringFailureOutcome(error ? *error : nil, @"E_INPUT", @"diff");
	NSMutableArray<NSDictionary *> *changes = [NSMutableArray array];
	MADCLIDiffValues(before, after, @"", scope, changes);
	BOOL same = changes.count == 0;
	NSDictionary *body = @{ @"same": @(same), @"scope": scope, @"changes": changes,
							@"before": context.operands[0], @"after": context.operands[1] };
	MADCLIOutcome *outcome = [MADCLIOutcome successWithBody: body];
	if (!context.jsonRequested) {
		if (same) {
			[context writeLine: @"identical"];
		} else {
			for (NSDictionary *change in changes) {
				[context writeLine: [NSString stringWithFormat: @"%@ %@ %@", change[@"scope"],
									 change[@"kind"], change[@"path"]]];
			}
			[context writeLine: [NSString stringWithFormat: @"%lu change%@", (unsigned long)changes.count,
								 changes.count == 1 ? @"" : @"s"]];
		}
	}
	if (!same && [context.options hasOptionNamed: @"exit-code"]) {
		outcome.status = MADCLIExitStatusDifference;
	}
	return outcome;
}
