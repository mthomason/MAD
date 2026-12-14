//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIEditingProfile.m
//  mad
//

#import "MADCLIEditingProfile.h"
#import "MADCLISourceSnapshot.h"
#import "MADCLIAuthoringSupport.h"
#import "MADCLICredentialSupport.h"

#import <MAD/MADQLError.h>
#import <MAD/MADHeadlessDocument.h>
#import <MAD/MADDatabaseConnection+Constructor.h>
#import <MAD/MADDocumentStore.h>
#import <MAD/RptqStoreContext.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabase+Extras.h>
#import <MAD/RptqDatabaseCredentals.h>
#import <MAD/RptqDatabaseCredentals+Extras.h>
#import <MAD/RptqDatabaseSchemaTable.h>
#import <MAD/RptqDatabaseSchemaTable+Extras.h>
#import <MAD/RptqDatabaseSchemaField.h>
#import <MAD/RptqDatabaseSchemaField+Extras.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>
#import <MAD/RptqQueryTable.h>
#import <MAD/RptqQueryTable+Extras.h>
#import <MAD/RptqQueryField.h>
#import <MAD/RptqQueryField+Extras.h>
#import <MAD/RptqQueryLinks.h>
#import <MAD/RptqQueryLinks+Extras.h>
#import <MAD/RptqQueryPredicate.h>
#import <MAD/RptqQueryPredicate+Extras.h>
#import <MAD/RptqQuerySort.h>
#import <MAD/RptqQueryGroup.h>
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
#import <MAD/RptqDocumentElementGroupKey.h>
#import <MAD/RptqDocumentElementFormula.h>
#import <MAD/RptqDocumentElementLabelLink.h>
#import <MAD/RptqAlignment.h>
#import <MAD/RptqTextStyle.h>
#import <MAD/MADocumentSectionType.h>
#import <MAD/MADDocumentObjectType.h>
#import <MAD/MADPredicateOperator.h>
#import <MAD/MADQueryLinkType.h>
#import <MADFoundation/MADDataType.h>
#import <MADAPI/MADDatabaseField.h>
#import <MADAPI/MADDatabaseTable.h>
#import <MADAPI/MADDatabaseType.h>
#import <MADFoundation/MADCredential.h>

@interface MADCLIEditingProfile ()
+ (void)validatePredicates:(NSArray<MADQLPredicate *> *)predicates
			   knownFields:(BOOL (^)(NSString *alias, NSString *field))knownField
			   diagnostics:(NSMutableArray<MADCLIEditingDiagnostic *> *)diagnostics;
+ (RptqDatabase *)addSource:(NSString *)sourceName
				 descriptor:(MADQLSourceDescriptor *)descriptor
				   snapshot:(MADCLISourceSnapshot *)snapshot
					  model:(RptqDocument *)model
					context:(RptqStoreContext *)context
					  index:(int64_t)index
					  error:(NSError **)error;
+ (BOOL)generateTableLayoutForDocument:(MADHeadlessDocument *)document
								 model:(RptqDocument *)model
								 query:(RptqQuery *)query
								 title:(NSString *)reportTitle
						  outputFields:(NSArray<RptqQueryField *> *)fields
								 error:(NSError **)error;
+ (NSString *)sourceSymbolForLeaf:(RptqQuery *)query used:(NSMutableSet<NSString *> *)used;
+ (NSString *)outputKeyForField:(RptqQueryField *)field;
+ (NSString *)whereClauseForQuery:(RptqQuery *)query
					  aliasForKey:(NSString * (^)(RptqQueryField *field))aliasForKey;
+ (NSString *)orderClauseForQuery:(RptqQuery *)query
					  aliasForKey:(NSString * (^)(RptqQueryField *field))aliasForKey;
+ (MADDatabaseType)databaseTypeForToken:(NSString *)token;
@end

@implementation MADCLIEditingDiagnostic

- (NSDictionary *)JSONObject {
	NSMutableDictionary *object = [@{
		@"code": self.code ?: @"E_UNREPRESENTABLE",
		@"message": self.message ?: @"",
	} mutableCopy];
	if (self.queryName.length > 0) object[@"query"] = self.queryName;
	if (self.fieldName.length > 0) object[@"field"] = self.fieldName;
	if (self.span != nil) {
		object[@"span"] = @{ @"startByte": @(self.span.startByte), @"endByte": @(self.span.endByte) };
	} else {
		object[@"span"] = [NSNull null];
	}
	return object;
}

@end

#pragma mark - Internal plans

@interface MADCLIEditingPlan : NSObject
@property (strong, nonatomic) MADQLQuery *programQuery;
@property (strong, nonatomic) RptqQuery *query;
@property (copy, nonatomic) NSSet<NSString *> *outputKeys;
@property (copy, nonatomic) NSDictionary<NSString *, RptqQueryField *> *fieldsByOutputKey;
@property (copy, nonatomic) NSDictionary<NSString *, RptqQueryField *> *fieldsByInputField;
@property (copy, nonatomic) NSDictionary<NSString *, NSNumber *> *typeByOutputKey;
@end

@implementation MADCLIEditingPlan
@end

static NSString *MADCLITextOrEmpty(NSString *value) {
	return value ?: @"";
}

static NSString *MADCLIOutputKey(MADQLOutput *output) {
	return output.explicitKey.length > 0 ? output.explicitKey : output.fieldName;
}

static NSString *MADCLIInputFieldKey(NSString *alias, NSString *field) {
	return [NSString stringWithFormat: @"%@.%@", alias ?: @"", field ?: @""];
}

static NSString *MADCLIStoredTableAlias(RptqQueryTable *table) {
	return table.alias ?: (table.upstreamQuery.name ?: table.databaseSchemaTable.name);
}

static NSString *MADCLIProgramJoinKind(MADQLJoinKind kind) {
	switch (kind) {
		case MADQLJoinKindLeft: return @"left";
		case MADQLJoinKindRight: return @"right";
		case MADQLJoinKindFull: return @"full";
		case MADQLJoinKindInner: break;
	}
	return @"inner";
}

static NSString *MADCLIStoredJoinKind(int16_t type) {
	if (type == MADLinkTypeLeftOuterJoin) return @"left";
	if (type == MADLinkTypeRightOuterJoin) return @"right";
	if (type == MADLinkTypeFullOuterJoin) return @"full";
	return @"inner";
}

static NSString *MADCLIJoinSignature(NSString *kind, NSString *left, NSString *right) {
	NSArray<NSString *> *ends = [@[left ?: @"", right ?: @""] sortedArrayUsingSelector: @selector(compare:)];
	return [NSString stringWithFormat: @"%@|%@|%@", kind, ends[0], ends[1]];
}

static MADCLIEditingDiagnostic *MADCLIDiagnostic(NSString *code, NSString *message,
												 NSString *query, NSString *field,
												 MADQLSpan *span) {
	MADCLIEditingDiagnostic *diagnostic = [[MADCLIEditingDiagnostic alloc] init];
	diagnostic.code = code;
	diagnostic.message = message;
	diagnostic.queryName = query;
	diagnostic.fieldName = field;
	diagnostic.span = span;
	return diagnostic;
}

/// Canonical field order: the order the document's all-fields SELECT writes.
static NSArray<RptqDatabaseSchemaField *> *MADCLIOrderedSchemaFields(RptqDatabaseSchemaTable *table) {
	return [table.hasFields.array sortedArrayUsingComparator: ^NSComparisonResult(RptqDatabaseSchemaField *a,
																				  RptqDatabaseSchemaField *b) {
		NSComparisonResult ordered = [a.name compare: b.name];
		return ordered != NSOrderedSame ? ordered : [@(a.identifier) compare: @(b.identifier)];
	}];
}

static NSArray<MADCLISnapshotField *> *MADCLIOrderedSnapshotFields(MADCLISnapshotTable *table) {
	return [table.fields sortedArrayUsingComparator: ^NSComparisonResult(MADCLISnapshotField *a,
																		 MADCLISnapshotField *b) {
		NSComparisonResult ordered = [a.name compare: b.name];
		return ordered != NSOrderedSame ? ordered : NSOrderedSame;
	}];
}

static MADLinkType MADCLILinkType(MADQLJoinKind kind) {
	switch (kind) {
		case MADQLJoinKindLeft: return MADLinkTypeLeftOuterJoin;
		case MADQLJoinKindRight: return MADLinkTypeRightOuterJoin;
		case MADQLJoinKindFull: return MADLinkTypeFullOuterJoin;
		case MADQLJoinKindInner: default: return MADLinkTypeInnerJoin;
	}
}

static MADPredicateOperator MADCLIPredicateOperator(MADQLPredicateOperator op) {
	switch (op) {
		case MADQLPredicateOperatorNotEqual: return MADPredicateOperatorNotEqual;
		case MADQLPredicateOperatorGreaterThan: return MADPredicateOperatorGreaterThan;
		case MADQLPredicateOperatorGreaterOrEqual: return MADPredicateOperatorGreaterThanOrEqualTo;
		case MADQLPredicateOperatorLessThan: return MADPredicateOperatorLessThan;
		case MADQLPredicateOperatorLessOrEqual: return MADPredicateOperatorLessThanOrEqualTo;
		case MADQLPredicateOperatorEqual: default: return MADPredicateOperatorEqual;
	}
}

static NSString *MADCLIJoinKeyword(MADQLJoinKind kind) {
	switch (kind) {
		case MADQLJoinKindLeft: return @"LEFT JOIN";
		case MADQLJoinKindRight: return @"RIGHT JOIN";
		case MADQLJoinKindFull: return @"FULL JOIN";
		case MADQLJoinKindInner: default: return @"INNER JOIN";
	}
}


static BOOL MADCLISafeBareIdentifier(NSString *name) {
	if (name.length == 0) return NO;
	unichar first = [name characterAtIndex: 0];
	if (!((first >= 'A' && first <= 'Z') || (first >= 'a' && first <= 'z') || first == '_')) return NO;
	for (NSUInteger i = 1; i < name.length; i++) {
		unichar c = [name characterAtIndex: i];
		if (!((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z') ||
			  (c >= '0' && c <= '9') || c == '_')) return NO;
	}
	return YES;
}

static NSString *MADCLIMADQLIdentifier(NSString *name) {
	static NSSet<NSString *> *reserved;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		reserved = [NSSet setWithArray: @[ @"MADQL", @"SOURCE", @"QUERY", @"ON", @"AS", @"SELECT",
			@"FROM", @"INNER", @"LEFT", @"RIGHT", @"FULL", @"OUTER", @"JOIN", @"WHERE", @"AND",
			@"GROUP", @"BY", @"ORDER", @"ASC", @"DESC", @"ROOT", @"COUNT", @"SUM", @"MIN",
			@"MAX", @"AVG" ]];
	});
	NSString *value = name ?: @"";
	if (MADCLISafeBareIdentifier(value) && ![reserved containsObject: value.uppercaseString]) {
		return value;
	}
	NSString *escaped = [value stringByReplacingOccurrencesOfString: @"\"" withString: @"\"\""];
	return [NSString stringWithFormat: @"\"%@\"", escaped];
}

static NSString *MADCLIQuotedMADQLString(NSString *value) {
	NSString *escaped = [value stringByReplacingOccurrencesOfString: @"'" withString: @"''"];
	return [NSString stringWithFormat: @"'%@'", escaped];
}

static BOOL MADCLINumericLiteral(NSString *value) {
	static NSRegularExpression *expression;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		expression = [[NSRegularExpression alloc] initWithPattern: @"^-?(?:0|[1-9][0-9]*)(?:\\.[0-9]+)?$" options: 0 error: NULL];
	});
	return [expression numberOfMatchesInString: value options: 0 range: NSMakeRange(0, value.length)] == 1;
}

/// The dependency order of a program's queries.  Nil with a diagnostic when a
/// query names an unknown input or the graph has a cycle.
static NSArray<MADQLQuery *> * _Nullable MADCLIQueryOrder(MADQLProgram *program,
														  NSMutableArray<MADCLIEditingDiagnostic *> *diagnostics) {
	NSMutableDictionary<NSString *, MADQLQuery *> *byName = [NSMutableDictionary dictionary];
	for (MADQLQuery *query in program.queries) {
		if (byName[query.symbol] != nil) {
			[diagnostics addObject: MADCLIDiagnostic(@"E_SYNTAX",
				[NSString stringWithFormat: @"The query '%@' is declared more than once.", query.symbol],
				query.symbol, nil, query.span)];
			return nil;
		}
		byName[query.symbol] = query;
	}
	NSMutableDictionary<NSString *, NSNumber *> *state = [NSMutableDictionary dictionary];
	NSMutableArray<MADQLQuery *> *order = [NSMutableArray arrayWithCapacity: program.queries.count];
	__block MADQLQuery *cycleStart = nil;
	__block BOOL (^visit)(MADQLQuery *);
	visit = ^BOOL(MADQLQuery *query) {
		NSNumber *current = state[query.symbol];
		if (current.integerValue == 2) return YES;
		if (current.integerValue == 1) {
			cycleStart = query;
			[diagnostics addObject: MADCLIDiagnostic(@"E_SYNTAX",
				[NSString stringWithFormat: @"The query '%@' participates in a cycle.", query.symbol],
				query.symbol, nil, query.span)];
			return NO;
		}
		state[query.symbol] = @1;
		if (query.sourceSymbol == nil) {
			for (MADQLInput *input in query.inputs) {
				MADQLQuery *child = byName[input.name];
				if (child == nil) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_BINDING",
						[NSString stringWithFormat: @"The query '%@' reads '%@', which is not a query in this program.",
						 query.symbol, input.name],
						query.symbol, input.name, input.span)];
					return NO;
				}
				if (!visit(child)) return NO;
			}
		}
		state[query.symbol] = @2;
		[order addObject: query];
		return YES;
	};
	for (MADQLQuery *query in program.queries) {
		if (!visit(query)) return nil;
	}
	return order;
}

static MADQLQuery * _Nullable MADCLIQueryNamed(MADQLProgram *program, NSString *symbol) {
	for (MADQLQuery *query in program.queries) {
		if ([query.symbol isEqualToString: symbol]) return query;
	}
	return nil;
}

#pragma mark - Validation

@implementation MADCLIEditingProfile

+ (NSArray<MADCLIEditingDiagnostic *> *)diagnosticsForProgram:(MADQLProgram *)program
													 sources:(NSDictionary<NSString *,MADQLSourceDescriptor *> *)sources
													 schemas:(NSDictionary<NSString *,MADCLISourceSnapshot *> *)schemas {
	NSMutableArray<MADCLIEditingDiagnostic *> *diagnostics = [NSMutableArray array];

	if (program.queries.count == 0) {
		[diagnostics addObject: MADCLIDiagnostic(@"E_SYNTAX", @"The program declares no query.", nil, nil, nil)];
		return diagnostics;
	}
	if (MADCLIQueryNamed(program, program.rootSymbol) == nil) {
		[diagnostics addObject: MADCLIDiagnostic(@"E_BINDING",
			[NSString stringWithFormat: @"ROOT names '%@', which is not a query in this program.", program.rootSymbol],
			program.rootSymbol, nil, nil)];
		return diagnostics;
	}
	for (MADQLSourceDeclaration *declaration in program.sources) {
		if (sources[declaration.symbol] == nil) {
			[diagnostics addObject: MADCLIDiagnostic(@"E_BINDING",
				[NSString stringWithFormat: @"The source '%@' has no binding.", declaration.symbol],
				nil, declaration.symbol, declaration.span)];
		} else {
			MADQLSourceDescriptor *descriptor = sources[declaration.symbol];
			MADCLISourceSnapshot *snapshot = schemas[declaration.symbol];
			BOOL mismatch = snapshot != nil &&
				(![snapshot.driverToken isEqualToString: descriptor.driverToken] ||
				 snapshot.port != descriptor.port ||
				 ![MADCLITextOrEmpty(snapshot.host) isEqualToString: MADCLITextOrEmpty(descriptor.host)] ||
				 ![MADCLITextOrEmpty(snapshot.database) isEqualToString: MADCLITextOrEmpty(descriptor.database)] ||
				 ![MADCLITextOrEmpty(snapshot.instance) isEqualToString: MADCLITextOrEmpty(descriptor.instance)] ||
				 (descriptor.isSQLite &&
				  ![snapshot.filePath.stringByStandardizingPath isEqualToString:
					descriptor.filePath.stringByStandardizingPath]));
			MADEndpointDescriptor *authorized = MADCLIEndpointForSource(descriptor, NULL);
			if (snapshot != nil && authorized != nil &&
				![authorized.endpointSHA256 isEqualToString: snapshot.endpointSha256]) {
				mismatch = YES;
			}
			if (mismatch) {
				[diagnostics addObject: MADCLIDiagnostic(@"E_SNAPSHOT",
					[NSString stringWithFormat:
					 @"The snapshot for '%@' describes a different endpoint than the bindings authorize.",
					 declaration.symbol],
					nil, declaration.symbol, declaration.span)];
			}
		}
		if (schemas[declaration.symbol] == nil) {
			[diagnostics addObject: MADCLIDiagnostic(@"E_SNAPSHOT",
				[NSString stringWithFormat: @"The source '%@' has no captured schema; pass --snapshot or read it live.",
				 declaration.symbol],
				nil, declaration.symbol, declaration.span)];
		} else if (!schemas[declaration.symbol].complete) {
			[diagnostics addObject: MADCLIDiagnostic(@"E_SNAPSHOT",
				[NSString stringWithFormat: @"The snapshot for '%@' is incomplete; capture it again.",
				 declaration.symbol],
				nil, declaration.symbol, declaration.span)];
		}
	}
	if (diagnostics.count > 0) return diagnostics;

	NSArray<MADQLQuery *> *order = MADCLIQueryOrder(program, diagnostics);
	if (order == nil) return diagnostics;

	NSMutableDictionary<NSString *, MADCLIEditingPlan *> *plans = [NSMutableDictionary dictionary];
	for (MADQLQuery *query in order) {
		if (query.sourceSymbol != nil) {
			MADCLISourceSnapshot *snapshot = schemas[query.sourceSymbol];
			if (snapshot == nil) continue;
			if (query.inputs.count != 1 || query.joins.count != 0) {
				[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
					[NSString stringWithFormat:
					 @"The query '%@' reads %lu tables; a portable leaf reads exactly one table. Split it into one query per table and join them in a composing query.",
					 query.symbol, (unsigned long)query.inputs.count],
					query.symbol, nil, query.span)];
				continue;
			}
			MADQLInput *input = query.inputs.firstObject;
			MADCLISnapshotTable *table = [snapshot tableNamed: @[ input.name ]];
			if (table == nil) {
				table = [snapshot tableNamed: [input.name componentsSeparatedByString: @"."]];
			}
			if (table == nil) {
				[diagnostics addObject: MADCLIDiagnostic(@"E_BINDING",
					[NSString stringWithFormat: @"The table '%@' is not in the captured schema for '%@'.",
					 input.name, query.sourceSymbol],
					query.symbol, input.name, input.span)];
				continue;
			}
			NSArray<MADCLISnapshotField *> *fields = MADCLIOrderedSnapshotFields(table);
			NSMutableSet<NSString *> *projected = [NSMutableSet set];
			NSMutableSet<NSString *> *keys = [NSMutableSet set];
			NSMutableDictionary<NSString *, NSNumber *> *leafTypes = [NSMutableDictionary dictionary];
			for (MADQLOutput *output in query.outputs) {
				if (output.aggregate != MADQLAggregateFunctionNone) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat:
						 @"The aggregate output '%@' cannot be stored in a query; a document computes aggregates with aggregate layout elements. Project the underlying field and add an aggregate element.",
						 MADCLIOutputKey(output)],
						query.symbol, output.fieldName, output.span)];
					continue;
				}
				if (![output.inputAlias isEqualToString: input.alias]) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_BINDING",
						[NSString stringWithFormat: @"The output '%@' reads '%@', but the query's only input is '%@'.",
						 MADCLIOutputKey(output), output.inputAlias, input.alias],
						query.symbol, output.fieldName, output.span)];
					continue;
				}
				MADCLISnapshotField *field = [table fieldNamed: output.fieldName];
				if (field == nil) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_BINDING",
						[NSString stringWithFormat: @"The table '%@' has no field '%@'.", table.displayName, output.fieldName],
						query.symbol, output.fieldName, output.span)];
					continue;
				}
				if ([projected containsObject: field.name]) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat: @"The field '%@' is selected more than once; a stored leaf projects each field once.",
						 field.name],
						query.symbol, field.name, output.span)];
				}
				[projected addObject: field.name];
				NSString *key = MADCLIOutputKey(output);
				if ([keys containsObject: key]) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_SYNTAX",
						[NSString stringWithFormat: @"The output key '%@' is repeated.", key],
						query.symbol, key, output.span)];
				}
				[keys addObject: key];
				leafTypes[key] = @(field.dataType);
			}
			NSMutableSet<NSString *> *allFields = [NSMutableSet set];
			for (MADCLISnapshotField *field in fields) [allFields addObject: field.name];
			NSMutableSet<NSString *> *missing = [allFields mutableCopy];
			[missing minusSet: projected];
			if (missing.count > 0) {
				NSArray *names = [missing.allObjects sortedArrayUsingSelector: @selector(compare:)];
				[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
					[NSString stringWithFormat:
					 @"The query '%@' does not select every field of '%@'; missing: %@. A stored leaf projects all fields, so a layout element can bind to any of them.",
					 query.symbol, table.displayName, [names componentsJoinedByString: @", "]],
					query.symbol, names.firstObject, query.span)];
			}
			if (query.groupBy.count > 0) {
				[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
					@"GROUP BY cannot be stored in a document query; use layout group bands for grouping.",
					query.symbol, nil, query.span)];
			}
			if (query.orderings.count > 1) {
				[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
					@"A stored query has one sort field; this program orders by more than one.",
					query.symbol, nil, query.span)];
			}
			NSMutableDictionary<NSString *, RptqQueryField *> *byKey = [NSMutableDictionary dictionary];
			MADCLIEditingPlan *plan = [[MADCLIEditingPlan alloc] init];
			plan.programQuery = query;
			plan.fieldsByOutputKey = byKey;
			plan.outputKeys = keys;
			plan.typeByOutputKey = leafTypes;
			plans[query.symbol] = plan;
			[self validatePredicates: query.predicates
						 knownFields: ^BOOL(NSString *alias, NSString *field) {
				return [alias isEqualToString: input.alias] && [table fieldNamed: field] != nil;
			}
							diagnostics: diagnostics];
			for (MADQLOrdering *ordering in query.orderings) {
				if (![ordering.inputAlias isEqualToString: input.alias] || [table fieldNamed: ordering.fieldName] == nil) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_BINDING",
						[NSString stringWithFormat: @"The ordering '%@.%@' does not name a captured field.",
						 ordering.inputAlias, ordering.fieldName],
						query.symbol, ordering.fieldName, ordering.span)];
				}
			}
		} else {
			// Composing query.
			if (query.inputs.count == 0) {
				[diagnostics addObject: MADCLIDiagnostic(@"E_SYNTAX",
					@"A composing query needs at least one input.", query.symbol, nil, query.span)];
				continue;
			}
			if (query.joins.count + 1 != query.inputs.count) {
				[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
					@"A stored composing query joins each input exactly once with one equality.",
					query.symbol, nil, query.span)];
			}
			NSMutableSet<NSString *> *aliases = [NSMutableSet set];
			NSMutableDictionary<NSString *, MADCLIEditingPlan *> *inputs = [NSMutableDictionary dictionary];
			for (MADQLInput *input in query.inputs) {
				if ([aliases containsObject: input.alias]) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat: @"The input alias '%@' is repeated; a document query cannot self-join the same input.",
						 input.alias],
						query.symbol, input.alias, input.span)];
					continue;
				}
				[aliases addObject: input.alias];
				MADCLIEditingPlan *child = plans[input.name];
				if (child == nil) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_BINDING",
						[NSString stringWithFormat: @"The input '%@' is not a query declared before this one.", input.name],
						query.symbol, input.name, input.span)];
					continue;
				}
				inputs[input.alias] = child;
			}
			NSMutableSet<NSString *> *outputKeys = [NSMutableSet set];
			NSMutableDictionary<NSString *, NSNumber *> *types = [NSMutableDictionary dictionary];
			for (MADQLOutput *output in query.outputs) {
				if (output.aggregate != MADQLAggregateFunctionNone) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat:
						 @"The aggregate output '%@' cannot be stored in a query; add an aggregate layout element instead.",
						 MADCLIOutputKey(output)],
						query.symbol, output.fieldName, output.span)];
					continue;
				}
				MADCLIEditingPlan *child = inputs[output.inputAlias];
				if (child == nil) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_BINDING",
						[NSString stringWithFormat: @"The output '%@' reads an unknown input alias '%@'.",
						 MADCLIOutputKey(output), output.inputAlias],
						query.symbol, output.fieldName, output.span)];
					continue;
				}
				NSNumber *type = child.typeByOutputKey[output.fieldName];
				if (type == nil || ![child.outputKeys containsObject: output.fieldName]) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_BINDING",
						[NSString stringWithFormat: @"The query '%@' does not output '%@'; a composing query can only read another query's outputs.",
						 child.programQuery.symbol, output.fieldName],
						query.symbol, output.fieldName, output.span)];
					continue;
				}
				NSString *key = MADCLIOutputKey(output);
				if ([outputKeys containsObject: key]) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_SYNTAX",
						[NSString stringWithFormat: @"The output key '%@' is repeated.", key],
						query.symbol, key, output.span)];
				}
				[outputKeys addObject: key];
				types[key] = type;
			}
			MADCLIEditingPlan *plan = [[MADCLIEditingPlan alloc] init];
			plan.programQuery = query;
			plan.typeByOutputKey = types;
			plan.outputKeys = outputKeys;
			plans[query.symbol] = plan;
			if (query.groupBy.count > 0) {
				[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
					@"GROUP BY cannot be stored in a document query; use layout group bands.",
					query.symbol, nil, query.span)];
			}
			if (query.orderings.count > 1) {
				[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
					@"A stored query has one sort field; this program orders by more than one.",
					query.symbol, nil, query.span)];
			}
			for (MADQLJoin *join in query.joins) {
				MADCLIEditingPlan *left = inputs[join.leftAlias];
				MADCLIEditingPlan *right = inputs[join.rightAlias];
				if (left == nil || right == nil ||
					![left.outputKeys containsObject: join.leftField] ||
					![right.outputKeys containsObject: join.rightField]) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_BINDING",
						[NSString stringWithFormat: @"The join '%@.%@ = %@.%@' does not name two input outputs.",
						 join.leftAlias, join.leftField, join.rightAlias, join.rightField],
						query.symbol, join.leftField, join.span)];
				}
			}
			[self validatePredicates: query.predicates
						 knownFields: ^BOOL(NSString *alias, NSString *field) {
				MADCLIEditingPlan *child = inputs[alias];
				return child != nil && [child.outputKeys containsObject: field];
			}
							diagnostics: diagnostics];
			for (MADQLOrdering *ordering in query.orderings) {
				MADCLIEditingPlan *child = inputs[ordering.inputAlias];
				if (child == nil || ![child.outputKeys containsObject: ordering.fieldName]) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_BINDING",
						[NSString stringWithFormat: @"The ordering '%@.%@' does not name an input output.",
						 ordering.inputAlias, ordering.fieldName],
						query.symbol, ordering.fieldName, ordering.span)];
				}
			}
		}
	}

	MADQLQuery *root = MADCLIQueryNamed(program, program.rootSymbol);
	if (root != nil) {
		if (program.queries.count > 1 && root.sourceSymbol != nil) {
			[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
				[NSString stringWithFormat:
				 @"ROOT '%@' is a leaf, but the program declares other queries. A document with several queries needs a composing root that joins them.",
				 root.symbol],
				root.symbol, nil, root.span)];
		}
		if (program.queries.count == 1 && root.sourceSymbol == nil) {
			[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
				@"A single-query program must be a leaf (QUERY ... ON ...).",
				root.symbol, nil, root.span)];
		}
	}
	return diagnostics;
}

+ (void)validatePredicates:(NSArray<MADQLPredicate *> *)predicates
			   knownFields:(BOOL (^)(NSString *alias, NSString *field))knownField
			   diagnostics:(NSMutableArray<MADCLIEditingDiagnostic *> *)diagnostics {
	for (MADQLPredicate *predicate in predicates) {
		if (!knownField(predicate.leftAlias, predicate.leftField)) {
			[diagnostics addObject: MADCLIDiagnostic(@"E_BINDING",
				[NSString stringWithFormat: @"The predicate reads an unknown field '%@.%@'.",
				 predicate.leftAlias, predicate.leftField],
				nil, predicate.leftField, predicate.span)];
			continue;
		}
		if (predicate.rightAlias != nil && !knownField(predicate.rightAlias, predicate.rightField)) {
			[diagnostics addObject: MADCLIDiagnostic(@"E_BINDING",
				[NSString stringWithFormat: @"The predicate reads an unknown field '%@.%@'.",
				 predicate.rightAlias, predicate.rightField],
				nil, predicate.rightField, predicate.span)];
			continue;
		}
		if (predicate.rightAlias == nil && [predicate.literalValue containsString: @"\\"]) {
			[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
				@"A string literal containing a backslash cannot be stored safely in a portable predicate; use a parameter-free value without backslashes or move the filter to a view.",
				nil, predicate.leftField, predicate.span)];
		}
	}
	(void)MADCLINumericLiteral;
}

#pragma mark - Building

+ (MADDatabaseType)databaseTypeForToken:(NSString *)token {
	if ([token isEqualToString: @"sqlite3"]) return MADDatabaseTypeSqlite3;
	if ([token isEqualToString: @"mysql"]) return MADDatabaseTypeMySQL;
	if ([token isEqualToString: @"postgres"]) return MADDatabaseTypePostgres;
	if ([token isEqualToString: @"sqlserver"]) return MADDatabaseTypeTDS;
	return MADDatabaseTypeNone;
}

+ (RptqDatabase *)addSource:(NSString *)sourceName
				descriptor:(MADQLSourceDescriptor *)descriptor
				  snapshot:(MADCLISourceSnapshot *)snapshot
					 model:(RptqDocument *)model
				   context:(RptqStoreContext *)context
					 index:(int64_t)index
					 error:(NSError **)error {
	RptqDatabase *database = [RptqDatabase newDatabaseFactoryForManagedObjectContext: context
																		  driverType: descriptor.driverToken
																		connectionId: index];
	MADDatabaseType databaseType = [self databaseTypeForToken: descriptor.driverToken];
	database.databaseDriverTypeEnum = (int16_t)databaseType;
	RptqDatabaseCredentals *credentials = [RptqDatabaseCredentals newDatabaseCredental: context];
	// The store records the driver's display identifier ("MySQL"), not the CLI's
	// lower-case token ("mysql"); reading a token back falls into the SQLite
	// fallback in -[RptqDatabaseCredentals databaseType].
	credentials.driverID = databaseType == MADDatabaseTypeNone
		? descriptor.driverToken
		: [MADDatabaseConnection Identifier: databaseType];
	credentials.port = descriptor.port;
	credentials.server = descriptor.instance ?: descriptor.host;
	credentials.host = descriptor.isSQLite ? descriptor.filePath : descriptor.host;
	credentials.dbname = descriptor.isSQLite ? descriptor.filePath.lastPathComponent : descriptor.database;
	NSString *connectionString = nil;
	if (descriptor.isSQLite) {
		connectionString = [NSString stringWithFormat: @"sqlite3://%@", descriptor.filePath ?: @""];
	} else {
		connectionString = [NSString stringWithFormat: @"%@://%@:%ld/%@",
							descriptor.driverToken, descriptor.host ?: @"", (long)descriptor.port,
							descriptor.database ?: @""];
	}
	credentials.key = connectionString;
	database.ownedByUser = credentials;
	[model addHasDatabaseSchemasObject: database];

	for (MADCLISnapshotTable *snapshotTable in snapshot.tables) {
		NSString *name = snapshotTable.name.lastObject ?: snapshotTable.displayName;
		RptqDatabaseSchemaTable *schemaTable =
			[RptqDatabaseSchemaTable newDatabaseSchemaTableFactoryForManagedObjectContext: context
																					name: name
																			andQueryable: YES];
		[database addHasTablesObject: schemaTable];
		NSMutableArray<RptqDatabaseSchemaField *> *fields = [NSMutableArray arrayWithCapacity: snapshotTable.fields.count];
		for (MADCLISnapshotField *snapshotField in snapshotTable.fields) {
			MADDatabaseField *field = [[MADDatabaseField alloc] initWithName: snapshotField.name];
			field.fieldType = snapshotField.dataType;
			field.fieldTypeNative = snapshotField.nativeType;
			field.width = snapshotField.width;
			field.decimals = snapshotField.scale;
			field.primaryKey = snapshotField.primaryKey;
			RptqDatabaseSchemaField *schemaField =
				[RptqDatabaseSchemaField newDatabaseSchemaFieldFactoryForManagedObjectContext: context andField: field];
			[fields addObject: schemaField];
		}
		schemaTable.hasFields = [NSOrderedSet orderedSetWithArray: fields];
	}
	if (error != NULL) *error = nil;
	return database;
}

+ (MADHeadlessDocument *)buildDocumentAtURL:(NSURL *)url
							 fromProgram:(MADQLProgram *)program
								 sources:(NSDictionary<NSString *,MADQLSourceDescriptor *> *)sources
								 schemas:(NSDictionary<NSString *,MADCLISourceSnapshot *> *)schemas
								   error:(NSError **)error {
	NSArray<MADCLIEditingDiagnostic *> *diagnostics = [self diagnosticsForProgram: program sources: sources schemas: schemas];
	if (diagnostics.count > 0) {
		MADCLIEditingDiagnostic *first = diagnostics.firstObject;
		NSMutableArray *diagnosticObjects = [NSMutableArray array];
		for (MADCLIEditingDiagnostic *diagnostic in diagnostics) {
			[diagnosticObjects addObject: diagnostic.JSONObject];
		}
		NSMutableDictionary *userInfo = [@{
			NSLocalizedDescriptionKey: first.message,
			@"code": first.code ?: @"E_UNREPRESENTABLE",
			@"diagnostics": diagnosticObjects,
		} mutableCopy];
		if (first.span != nil) {
			userInfo[@"span"] = @{ @"startByte": @(first.span.startByte), @"endByte": @(first.span.endByte) };
		}
		if (error) *error = [NSError errorWithDomain: MADCLIAuthoringErrorDomain code: 1 userInfo: userInfo];
		return nil;
	}

	NSString *parent = url.URLByDeletingLastPathComponent.path;
	NSString *temporaryPath = [parent stringByAppendingPathComponent:
		[NSString stringWithFormat: @".mad-build-%@.mad", [[NSUUID UUID] UUIDString]]];
	NSURL *temporaryURL = [NSURL fileURLWithPath: temporaryPath];
	MADHeadlessDocument *document = [MADHeadlessDocument createEmptyDocumentAtURL: temporaryURL error: error];
	if (document == nil) return nil;
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];

	int64_t sourceIndex = 1;
	NSMutableDictionary<NSString *, RptqDatabase *> *databases = [NSMutableDictionary dictionary];
	for (MADQLSourceDeclaration *declaration in program.sources) {
		MADCLISourceSnapshot *snapshot = schemas[declaration.symbol];
		RptqDatabase *database = [self addSource: declaration.symbol
									  descriptor: sources[declaration.symbol]
										snapshot: snapshot
										   model: model
										 context: context
										   index: sourceIndex++
										   error: error];
		if (database == nil) {
			[document writeToURL: temporaryURL reproducible: NO error: NULL];
			[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
			return nil;
		}
		databases[declaration.symbol] = database;
	}

	NSMutableArray<MADCLIEditingDiagnostic *> *orderDiagnostics = [NSMutableArray array];
	NSArray<MADQLQuery *> *order = MADCLIQueryOrder(program, orderDiagnostics);
	if (order == nil) {
		if (error) *error = MADCLIAuthoringError(@"E_INTERNAL", @"The validated program has no dependency order.", @"build");
		return nil;
	}

	NSMutableDictionary<NSString *, MADCLIEditingPlan *> *plans = [NSMutableDictionary dictionary];
	BOOL composedDocument = program.queries.count > 1;
	for (MADQLQuery *programQuery in order) {
		RptqQuery *query = (RptqQuery *)[context insertObjectForEntity: NSStringFromClass([RptqQuery class]) identifier: 0];
		// `name` and the output ordering are store-revision-3 fields.  A single-leaf
		// report is written at revision 2, so it does not touch them; a composition
		// is saved through saveComposed: and may.
		if (composedDocument) query.name = programQuery.symbol;
		MADCLIEditingPlan *plan = [[MADCLIEditingPlan alloc] init];
		plan.programQuery = programQuery;
		plan.query = query;
		NSMutableDictionary<NSString *, RptqQueryField *> *byKey = [NSMutableDictionary dictionary];
		NSMutableDictionary<NSString *, RptqQueryField *> *byInputField = [NSMutableDictionary dictionary];

		if (programQuery.sourceSymbol != nil) {
			RptqDatabase *database = databases[programQuery.sourceSymbol];
			query.inDatabase = database;
			[database addHasQueriesObject: query];
			MADQLInput *input = programQuery.inputs.firstObject;
			RptqDatabaseSchemaTable *schemaTable = [database getTableWithName: input.name];
			if (schemaTable == nil) {
				schemaTable = [database getTableWithName: [input.name componentsSeparatedByString: @"."].lastObject];
			}
			RptqQueryTable *queryTable = (RptqQueryTable *)[context insertObjectForEntity: NSStringFromClass([RptqQueryTable class]) identifier: 0];
			queryTable.inQuery = query;
			queryTable.databaseSchemaTable = schemaTable;
			queryTable.dropIndex = 0;
			queryTable.alias = input.alias;
			[query addHasQueryTablesObject: queryTable];

			NSArray<RptqDatabaseSchemaField *> *schemaFields = MADCLIOrderedSchemaFields(schemaTable);
			int64_t outputIndex = 0;
			for (RptqDatabaseSchemaField *schemaField in schemaFields) {
				RptqQueryField *field = [RptqQueryField newQueryField: context];
				field.inQueryTable = queryTable;
				field.databaseSchemaField = schemaField;
				if (composedDocument) field.outputIndex = outputIndex;
				outputIndex++;
				[queryTable addHasQueryFieldsObject: field];
				byInputField[MADCLIInputFieldKey(input.alias, schemaField.name)] = field;
			}
			for (MADQLOutput *output in programQuery.outputs) {
				RptqQueryField *field = byInputField[MADCLIInputFieldKey(output.inputAlias, output.fieldName)];
				if (field != nil) byKey[MADCLIOutputKey(output)] = field;
			}
		} else {
			query.inDatabase = model.hasDatabaseSchemas.anyObject;
			int64_t tableIndex = 0;
			for (MADQLInput *input in programQuery.inputs) {
				MADCLIEditingPlan *child = plans[input.name];
				RptqQueryTable *queryTable = (RptqQueryTable *)[context insertObjectForEntity: NSStringFromClass([RptqQueryTable class]) identifier: 0];
				queryTable.inQuery = query;
				queryTable.upstreamQuery = child.query;
				queryTable.alias = input.alias;
				queryTable.dropIndex = tableIndex++;
				[query addHasQueryTablesObject: queryTable];
				for (NSString *childKey in child.fieldsByOutputKey) {
					RptqQueryField *childField = child.fieldsByOutputKey[childKey];
					RptqQueryField *field = [RptqQueryField newQueryField: context];
					field.inQueryTable = queryTable;
					field.databaseSchemaField = childField.databaseSchemaField;
					[queryTable addHasQueryFieldsObject: field];
					byInputField[MADCLIInputFieldKey(input.alias, childKey)] = field;
				}
			}
			int64_t outputIndex = 0;
			for (MADQLOutput *output in programQuery.outputs) {
				RptqQueryField *field = byInputField[MADCLIInputFieldKey(output.inputAlias, output.fieldName)];
				if (field == nil) continue;
				field.outputKey = MADCLIOutputKey(output);
				field.outputIndex = outputIndex++;
				byKey[MADCLIOutputKey(output)] = field;
			}
		}

		for (MADQLJoin *join in programQuery.joins) {
			RptqQueryField *left = byInputField[MADCLIInputFieldKey(join.leftAlias, join.leftField)];
			RptqQueryField *right = byInputField[MADCLIInputFieldKey(join.rightAlias, join.rightField)];
			if (left == nil || right == nil) continue;
			RptqQueryLinks *link = [RptqQueryLinks newQueryLinksWithLeftField: left
																  rightField: right
																	joinType: MADCLILinkType(join.kind)
														managedObjectContext: context];
			link.inQuery = query;
			[query addHasQueryLinksObject: link];
		}
		for (MADQLPredicate *predicate in programQuery.predicates) {
			RptqQueryField *left = byInputField[MADCLIInputFieldKey(predicate.leftAlias, predicate.leftField)];
			if (left == nil) continue;
			RptqQueryPredicate *rptqPredicate = nil;
			if (predicate.rightAlias != nil) {
				RptqQueryField *right = byInputField[MADCLIInputFieldKey(predicate.rightAlias, predicate.rightField)];
				if (right == nil) continue;
				rptqPredicate = [RptqQueryPredicate newQueryPredicateFactoryWithLeftFieldID: left.identifier
																		 comparsonOperator: MADCLIPredicateOperator(predicate.predicateOperator)
																		   andRightFieldID: right.identifier
																   forManagedObjectContext: context
																					 error: NULL];
			} else {
				rptqPredicate = [RptqQueryPredicate newQueryPredicateFactoryWithLeftFieldID: left.identifier
																		 comparsonOperator: MADCLIPredicateOperator(predicate.predicateOperator)
																			 andRightValue: predicate.literalValue ?: @""
																   forManagedObjectContext: context
																					 error: NULL];
			}
			if (rptqPredicate != nil) {
				rptqPredicate.inQuery = query;
				[query addHasQueryPredicateObject: rptqPredicate];
			}
		}
		if (programQuery.orderings.count == 1) {
			MADQLOrdering *ordering = programQuery.orderings.firstObject;
			RptqQueryField *field = byInputField[MADCLIInputFieldKey(ordering.inputAlias, ordering.fieldName)];
			if (field != nil) {
				RptqQuerySort *sort = (RptqQuerySort *)[context insertObjectForEntity: NSStringFromClass([RptqQuerySort class]) identifier: 0];
				sort.hasField = field;
				sort.ascending = ordering.ascending;
				sort.inQuery = query;
				query.hasQuerySort = sort;
			}
		}

		plan.fieldsByOutputKey = byKey;
		plan.fieldsByInputField = byInputField;
		plans[programQuery.symbol] = plan;
	}

	MADQLQuery *rootProgramQuery = MADCLIQueryNamed(program, program.rootSymbol);
	MADCLIEditingPlan *rootPlan = plans[rootProgramQuery.symbol];
	if (program.queries.count > 1) {
		model.rootQuery = rootPlan.query;
	}
	if (model.rootQuery != nil) {
		for (MADCLIEditingPlan *plan in plans.allValues) {
			if (plan.query != model.rootQuery) {
				[RptqDocumentSection createStructuralSectionsForQuery: plan.query managedObjectContext: context];
			}
		}
	}
	if (model.rootQuery != nil) {
		NSError *graphError = nil;
		if (![model validateCompositionGraphWithError: &graphError]) {
			if (error) *error = graphError ?: MADCLIAuthoringError(@"E_BINDING", @"The composition graph is invalid.", @"build");
			return nil;
		}
	}

	// The layout's left-to-right field order follows the program's explicit
	// output list.  Deriving it from the by-key dictionary's allValues leaves
	// equal outputIndex values in hash order, which is not deterministic across
	// platforms (a single-leaf report does not store outputIndex at revision 2).
	// The compiled result order is a separate contract and is not changed here.
	NSMutableArray<RptqQueryField *> *layoutFields = [NSMutableArray array];
	for (MADQLOutput *output in rootPlan.programQuery.outputs) {
		RptqQueryField *field = rootPlan.fieldsByOutputKey[MADCLIOutputKey(output)];
		if (field != nil) [layoutFields addObject: field];
	}
	NSError *layoutError = nil;
	if (![self generateTableLayoutForDocument: document model: model query: rootPlan.query
										title: url.lastPathComponent.stringByDeletingPathExtension
								 outputFields: layoutFields error: &layoutError]) {
		if (error) *error = layoutError;
		return nil;
	}

	if (![document writeToURL: temporaryURL reproducible: NO error: error]) return nil;
	NSData *bytes = [NSData dataWithContentsOfURL: temporaryURL options: 0 error: NULL];
	[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
	if (bytes == nil) {
		if (error) *error = MADCLIAuthoringError(@"E_OUTPUT", @"The built document could not be read back.", @"output");
		return nil;
	}
	if (!MADCLIWriteArtifact(bytes, url, YES, error)) return nil;
	return document;
}

#pragma mark - Default layout

+ (BOOL)generateTableLayoutForDocument:(MADHeadlessDocument *)document
								 model:(RptqDocument *)model
								 query:(RptqQuery *)query
								 title:(NSString *)reportTitle
						  outputFields:(NSArray<RptqQueryField *> *)fields
								 error:(NSError **)error {
	RptqStoreContext *context = document.storeContext;
	NSArray<RptqDocumentSection *> *sections = [query orderedLayoutSectionsForDocument: model];
	RptqDocumentSection *header = nil, *detail = nil, *title = nil;
	for (RptqDocumentSection *section in sections) {
		if (section.type == MADDocumentSectionTypePageHeader) header = section;
		else if (section.type == MADDocumentSectionTypeBody) detail = section;
		else if (section.type == MADDocumentSectionTypeReportHeader) title = section;
	}
	if (detail == nil) {
		if (error) *error = MADCLIAuthoringError(@"E_LAYOUT", @"The query has no detail section.", @"layout");
		return NO;
	}
	// An empty layout is generated once; an existing one is never overwritten.
	if (detail.hasRows.count > 0 && detail.hasRows.firstObject.hasObjects.count > 0) return YES;

	if (title != nil) {
		RptqDocumentElementLabel *label = (RptqDocumentElementLabel *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementLabel class]) identifier: 0];
		label.type = (int16_t)MADPrintPageElementTypeLabelStatic;
		label.text = reportTitle.length > 0 ? reportTitle : @"Report";
		label.fontsize = 14.0;
		label.textStyle.bold = YES;
		[label setSizeWidth: 360.0 height: 22.0];
		[title addDocumentObject: label withDropPoint: CGPointMake(8.0, 4.0) managedObjectContext: context];
		[label setOriginPoint: CGPointMake(8.0, 4.0)];
		label.inSectionRow = title.hasRows.firstObject;
	}
	if (header == nil || detail == nil) return YES;
	if (header.hasRows.count == 0) {
		RptqDocumentSectionRows *row = [RptqDocumentSectionRows newDocumentSectionRowsForManagedObjectContext: context];
		row.rowNumber = 0;
		row.layoutHeight = MAX(24.0, header.layoutHeight);
		row.inSection = header;
		[header addHasRowsFixed: row];
	}
	if (detail.hasRows.count == 0) {
		RptqDocumentSectionRows *row = [RptqDocumentSectionRows newDocumentSectionRowsForManagedObjectContext: context];
		row.rowNumber = 0;
		row.layoutHeight = MAX(24.0, detail.layoutHeight);
		row.inSection = detail;
		[detail addHasRowsFixed: row];
	}

	double totalWidth = 468.0;
	NSUInteger count = MAX((NSUInteger)1, fields.count);
	double gap = 4.0;
	double width = floor((totalWidth - gap * (count - 1)) / count);
	width = MAX(56.0, MIN(160.0, width));
	double x = 8.0;
	double headerHeight = 22.0;
	for (NSUInteger index = 0; index < fields.count; index++) {
		RptqQueryField *field = fields[index];
		NSString *key = field.outputKey.length > 0 ? field.outputKey
			: (field.databaseSchemaField.name ?: @"field");

		RptqDocumentElementLabel *heading = (RptqDocumentElementLabel *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementLabel class]) identifier: 0];
		heading.type = (int16_t)MADPrintPageElementTypeLabelStatic;
		heading.text = key;
		heading.fontsize = 10.0;
		heading.textStyle.bold = YES;
		[heading setSizeWidth: (float)width height: (float)headerHeight];
		[header addDocumentObject: heading withDropPoint: CGPointMake(x, 2.0) managedObjectContext: context];
		[heading setOriginPoint: CGPointMake(x, 2.0)];
		heading.inSectionRow = header.hasRows.firstObject;

		RptqDocumentElementLabelDataField *dataField = (RptqDocumentElementLabelDataField *)[context insertObjectForEntity:
			NSStringFromClass([RptqDocumentElementLabelDataField class]) identifier: 0];
		dataField.type = (int16_t)MADPrintPageElementTypeLabelDynamic;
		dataField.referencesQueryField = field;
		dataField.fieldID = key;
		dataField.tableID = field.inQueryTable.alias ?: (field.inQueryTable.upstreamQuery.name ?: @"");
		dataField.text = [NSString stringWithFormat: @"[%@]", key];
		dataField.fontsize = 10.0;
		[dataField setSizeWidth: (float)width height: 20.0];
		[detail addDocumentObject: dataField withDropPoint: CGPointMake(x, 2.0) managedObjectContext: context];
		[dataField setOriginPoint: CGPointMake(x, 2.0)];
		dataField.inSectionRow = detail.hasRows.firstObject;
		x += width + gap;
	}
	if (x > 8.0) {
		[header setInterfaceHeight: 26.0];
		[detail setInterfaceHeight: 26.0];
	}
	return YES;
}

#pragma mark - Emission

+ (NSString *)sourceSymbolForLeaf:(RptqQuery *)query
							 used:(NSMutableSet<NSString *> *)used
						 fallback:(NSString *)fallback {
	NSString *base = query.name.length > 0 ? query.name :
		(fallback.length > 0 ? fallback : [NSString stringWithFormat: @"s%lld", (long long)query.identifier]);
	NSString *symbol = base;
	NSUInteger suffix = 2;
	while ([used containsObject: symbol]) {
		symbol = [NSString stringWithFormat: @"%@_%lu", base, (unsigned long)suffix++];
	}
	[used addObject: symbol];
	return symbol;
}

+ (NSString *)emitProgramTextFromDocument:(MADHeadlessDocument *)document error:(NSError **)error {
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	NSMutableArray<RptqQuery *> *queries = [NSMutableArray array];
	NSMutableSet<NSNumber *> *seenQueries = [NSMutableSet set];
	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		for (RptqQuery *query in database.hasQueries) {
			if ([seenQueries containsObject: @(query.identifier)]) continue;
			[seenQueries addObject: @(query.identifier)];
			[queries addObject: query];
		}
	}
	if (model.rootQuery != nil && ![seenQueries containsObject: @(model.rootQuery.identifier)]) {
		[queries addObject: model.rootQuery];
	}
	[queries sortUsingComparator: ^NSComparisonResult(RptqQuery *a, RptqQuery *b) {
		return [@(a.identifier) compare: @(b.identifier)];
	}];

	NSString *documentName = document.fileURL.lastPathComponent.stringByDeletingPathExtension ?: @"report";
	BOOL singleQuery = queries.count == 1;
	NSMutableDictionary<NSString *, NSString *> *querySymbols = [NSMutableDictionary dictionary];
	NSMutableSet<NSString *> *usedQuerySymbols = [NSMutableSet set];
	for (RptqQuery *query in queries) {
		NSString *base = query.name.length > 0 ? query.name :
			(singleQuery ? @"main" : [NSString stringWithFormat: @"q%lld", (long long)query.identifier]);
		NSString *symbol = base;
		NSUInteger suffix = 2;
		while ([usedQuerySymbols containsObject: symbol]) {
			symbol = [NSString stringWithFormat: @"%@_%lu", base, (unsigned long)suffix++];
		}
		[usedQuerySymbols addObject: symbol];
		querySymbols[@(query.identifier)] = symbol;
	}

	NSMutableSet<NSString *> *usedSources = [NSMutableSet set];
	NSMutableDictionary<NSNumber *, NSString *> *sourceByQuery = [NSMutableDictionary dictionary];
	for (RptqQuery *query in queries) {
		if (query.isComposing) continue;
		sourceByQuery[@(query.identifier)] = [self sourceSymbolForLeaf: query
																   used: usedSources
															   fallback: singleQuery ? documentName : @""];
	}

	// Dependencies first.
	NSMutableArray<RptqQuery *> *ordered = [NSMutableArray array];
	NSMutableSet<NSNumber *> *visited = [NSMutableSet set];
	__block void (^visit)(RptqQuery *);
	visit = ^(RptqQuery *query) {
		if ([visited containsObject: @(query.identifier)]) return;
		[visited addObject: @(query.identifier)];
		for (RptqQueryTable *table in query.hasQueryTables) {
			if (table.upstreamQuery != nil) visit(table.upstreamQuery);
		}
		[ordered addObject: query];
	};
	for (RptqQuery *query in queries) visit(query);

	NSMutableString *text = [NSMutableString stringWithString: @"MADQL 1;\n"];
	NSMutableArray<NSString *> *sourceLines = [NSMutableArray array];
	NSMutableSet<NSString *> *emittedSources = [NSMutableSet set];
	for (RptqQuery *query in ordered) {
		NSString *source = sourceByQuery[@(query.identifier)];
		if (source != nil && ![emittedSources containsObject: source]) {
			[sourceLines addObject: [NSString stringWithFormat: @"SOURCE %@;", MADCLIMADQLIdentifier(source)]];
			[emittedSources addObject: source];
		}
	}
	if (sourceLines.count > 0) [text appendFormat: @"%@\n\n", [sourceLines componentsJoinedByString: @"\n"]];

	for (RptqQuery *query in ordered) {
		NSString *symbol = querySymbols[@(query.identifier)];
		if (query.isComposing) {
			NSMutableArray<RptqQueryTable *> *tables = [query.hasQueryTables.allObjects mutableCopy];
			[tables sortUsingComparator: ^NSComparisonResult(RptqQueryTable *a, RptqQueryTable *b) {
				return [@(a.identifier) compare: @(b.identifier)];
			}];
			if (tables.count == 0) {
				if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
					[NSString stringWithFormat: @"The composing query '%@' has no input.", symbol], @"emit");
				return nil;
			}
			NSMutableDictionary<NSString *, RptqQueryTable *> *tableByAlias = [NSMutableDictionary dictionary];
			for (RptqQueryTable *table in tables) {
				NSString *child = querySymbols[@(table.upstreamQuery.identifier)];
				NSString *alias = table.alias.length > 0 ? table.alias : child;
				tableByAlias[alias] = table;
			}
			// Outputs.
			NSMutableArray<RptqQueryField *> *outputs = [NSMutableArray array];
			for (RptqQueryTable *table in tables) {
				for (RptqQueryField *field in table.hasQueryFields) {
					if (field.outputKey.length > 0) [outputs addObject: field];
				}
			}
			[outputs sortUsingComparator: ^NSComparisonResult(RptqQueryField *a, RptqQueryField *b) {
				return [@(a.outputIndex) compare: @(b.outputIndex)];
			}];
			if (outputs.count == 0) {
				if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
					[NSString stringWithFormat: @"The composing query '%@' has no outputs.", symbol], @"emit");
				return nil;
			}
			NSMutableArray<NSString *> *projections = [NSMutableArray array];
			for (RptqQueryField *field in outputs) {
				NSString *alias = field.inQueryTable.alias ?: querySymbols[@(field.inQueryTable.upstreamQuery.identifier)];
				NSString *childKey = [self outputKeyForField: field];
				[projections addObject: [NSString stringWithFormat: @"%@.%@ AS %@", MADCLIMADQLIdentifier(alias), MADCLIMADQLIdentifier(childKey), MADCLIMADQLIdentifier(field.outputKey)]];
			}
			NSMutableArray<RptqQueryLinks *> *links = [query.hasQueryLinks.allObjects mutableCopy];
			[links sortUsingComparator: ^NSComparisonResult(RptqQueryLinks *a, RptqQueryLinks *b) {
				return [@(a.identifier) compare: @(b.identifier)];
			}];
			NSMutableSet<NSNumber *> *joinedTables = [NSMutableSet set];
			RptqQueryTable *first = tables.firstObject;
			[joinedTables addObject: @(first.identifier)];
			NSString *firstChild = querySymbols[@(first.upstreamQuery.identifier)];
			NSString *firstAlias = first.alias ?: firstChild;
			NSMutableArray<NSString *> *fromParts =
				[NSMutableArray arrayWithObject: [NSString stringWithFormat: @"%@ AS %@", MADCLIMADQLIdentifier(firstChild), MADCLIMADQLIdentifier(firstAlias)]];
			NSMutableArray<RptqQueryLinks *> *remaining = [links mutableCopy];
			BOOL progress = YES;
			while (remaining.count > 0 && progress) {
				progress = NO;
				for (RptqQueryLinks *link in [remaining copy]) {
					RptqQueryTable *left = link.hasLeftField.inQueryTable;
					RptqQueryTable *right = link.hasRightField.inQueryTable;
					RptqQueryTable *newTable = nil;
					if ([joinedTables containsObject: @(left.identifier)] &&
						![joinedTables containsObject: @(right.identifier)]) newTable = right;
					else if ([joinedTables containsObject: @(right.identifier)] &&
							 ![joinedTables containsObject: @(left.identifier)]) newTable = left;
					if (newTable == nil) continue;
					NSString *newAlias = newTable.alias ?: querySymbols[@(newTable.upstreamQuery.identifier)];
					NSString *child = querySymbols[@(newTable.upstreamQuery.identifier)];
					NSString *leftAlias = left.alias ?: querySymbols[@(left.upstreamQuery.identifier)];
					NSString *rightAlias = right.alias ?: querySymbols[@(right.upstreamQuery.identifier)];
					NSString *leftKey = [self outputKeyForField: link.hasLeftField];
					NSString *rightKey = [self outputKeyForField: link.hasRightField];
					MADQLJoinKind kind = MADQLJoinKindInner;
					if (link.type == MADLinkTypeLeftOuterJoin) kind = MADQLJoinKindLeft;
					else if (link.type == MADLinkTypeRightOuterJoin) kind = MADQLJoinKindRight;
					else if (link.type == MADLinkTypeFullOuterJoin) kind = MADQLJoinKindFull;
					[fromParts addObject: [NSString stringWithFormat: @"%@ %@ AS %@ ON %@.%@ = %@.%@",
										  MADCLIJoinKeyword(kind), MADCLIMADQLIdentifier(child),
										  MADCLIMADQLIdentifier(newAlias),
										  MADCLIMADQLIdentifier(leftAlias), MADCLIMADQLIdentifier(leftKey),
										  MADCLIMADQLIdentifier(rightAlias), MADCLIMADQLIdentifier(rightKey)]];
					[joinedTables addObject: @(newTable.identifier)];
					[remaining removeObject: link];
					progress = YES;
				}
			}
			if (remaining.count > 0 || joinedTables.count != tables.count) {
				if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
					[NSString stringWithFormat: @"The query '%@' cannot be reduced to a single join tree.", symbol], @"emit");
				return nil;
			}
			NSMutableString *line = [NSMutableString stringWithFormat:
				@"QUERY %@ AS\n  SELECT %@\n  FROM %@\n", MADCLIMADQLIdentifier(symbol),
				[projections componentsJoinedByString: @", "],
				[fromParts componentsJoinedByString: @"\n  "]];
			NSString *where = [self whereClauseForQuery: query
										   aliasForKey: ^NSString *(RptqQueryField *field) {
				return [self outputKeyForField: field];
			}];
			if (where.length > 0) [line appendString: where];
			NSString *order = [self orderClauseForQuery: query aliasForKey: ^NSString *(RptqQueryField *field) {
				return [self outputKeyForField: field];
			}];
			if (order.length > 0) [line appendString: order];
			[line appendString: @";\n\n"];
			[text appendString: line];
		} else {
			RptqQueryTable *table = query.hasQueryTables.anyObject;
			if (table == nil || query.hasQueryTables.count != 1 || query.hasQueryLinks.count > 0) {
				if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
					[NSString stringWithFormat:
					 @"The leaf query '%@' reads more than one table; the editing profile stores one table per leaf.",
					 symbol], @"emit");
				return nil;
			}
			NSArray<RptqQueryField *> *fields = [self canonicalFieldsForLeafQuery: query];
			NSString *source = sourceByQuery[@(query.identifier)];
			NSString *tableName = table.databaseSchemaTable.name;
			NSString *alias = table.alias.length > 0 ? table.alias : tableName;
			NSMutableArray<NSString *> *projections = [NSMutableArray array];
			for (RptqQueryField *field in fields) {
				NSString *name = field.databaseSchemaField.name;
				NSString *key = field.outputKey.length > 0 ? field.outputKey : name;
				NSString *reference = [NSString stringWithFormat: @"%@.%@",
									   MADCLIMADQLIdentifier(alias), MADCLIMADQLIdentifier(name)];
				if ([key isEqualToString: name]) [projections addObject: reference];
				else [projections addObject: [NSString stringWithFormat: @"%@ AS %@", reference,
											  MADCLIMADQLIdentifier(key)]];
			}
			NSMutableString *line = [NSMutableString stringWithFormat:
				@"QUERY %@ ON %@ AS\n  SELECT %@\n  FROM %@ AS %@",
				MADCLIMADQLIdentifier(symbol), MADCLIMADQLIdentifier(source),
				[projections componentsJoinedByString: @", "],
				MADCLIMADQLIdentifier(tableName), MADCLIMADQLIdentifier(alias)];
			NSString *where = [self whereClauseForQuery: query aliasForKey: ^NSString *(RptqQueryField *field) {
				return field.databaseSchemaField.name;
			}];
			if (where.length > 0) [line appendString: where];
			NSString *order = [self orderClauseForQuery: query aliasForKey: ^NSString *(RptqQueryField *field) {
				return field.databaseSchemaField.name;
			}];
			if (order.length > 0) [line appendString: order];
			[line appendString: @";\n\n"];
			[text appendString: line];
		}
	}

	RptqQuery *root = model.rootQuery ?: model.defaultDatabase.defaultQuery;
	NSString *rootSymbol = root != nil ? querySymbols[@(root.identifier)] : nil;
	if (rootSymbol.length == 0) {
		if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE", @"The document has no query.", @"emit");
		return nil;
	}
	[text appendFormat: @"ROOT %@;\n", MADCLIMADQLIdentifier(rootSymbol)];

	MADQLParseResult *check = MADQLParseProgram(text);
	if (!check.succeeded) {
		if (error) *error = MADCLIAuthoringError(@"E_INTERNAL",
			[NSString stringWithFormat: @"The emitted program does not parse: %@",
			 check.diagnostics.firstObject.message ?: @"unknown reason"], @"emit");
		return nil;
	}
	return text;
}

/// The child output key a composing query field reads.
+ (NSString *)outputKeyForField:(RptqQueryField *)field {
	RptqQuery *child = field.inQueryTable.upstreamQuery;
	if (child != nil) {
		for (RptqQueryTable *table in child.hasQueryTables) {
			for (RptqQueryField *candidate in table.hasQueryFields) {
				if (candidate.databaseSchemaField.identifier == field.databaseSchemaField.identifier) {
					if (child.isComposing) return candidate.outputKey ?: candidate.databaseSchemaField.name;
					return candidate.databaseSchemaField.name;
				}
			}
		}
	}
	return field.databaseSchemaField.name ?: field.outputKey;
}

+ (NSString *)whereClauseForQuery:(RptqQuery *)query
					  aliasForKey:(NSString * (^)(RptqQueryField *field))aliasForKey {
	if (query.hasQueryPredicate.count == 0) return @"";
	NSMutableArray<NSString *> *terms = [NSMutableArray array];
	for (RptqQueryPredicate *predicate in query.hasQueryPredicate) {
		RptqQueryField *left = predicate.hasLeftField;
		if (left == nil) continue;
		NSString *leftAlias = left.inQueryTable.alias ?: left.inQueryTable.upstreamQuery.name ?: left.inQueryTable.databaseSchemaTable.name;
		NSString *leftKey = aliasForKey(left);
		NSString *symbol = @"=";
		switch (predicate.comparson) {
			case MADPredicateOperatorNotEqual: symbol = @"<>"; break;
			case MADPredicateOperatorGreaterThan: symbol = @">"; break;
			case MADPredicateOperatorGreaterThanOrEqualTo: symbol = @">="; break;
			case MADPredicateOperatorLessThan: symbol = @"<"; break;
			case MADPredicateOperatorLessThanOrEqualTo: symbol = @"<="; break;
			default: break;
		}
		NSString *right = nil;
		if (predicate.hasRightField != nil) {
			RptqQueryField *rightField = predicate.hasRightField;
			NSString *rightAlias = rightField.inQueryTable.alias ?: rightField.inQueryTable.upstreamQuery.name ?: rightField.inQueryTable.databaseSchemaTable.name;
			right = [NSString stringWithFormat: @"%@.%@", MADCLIMADQLIdentifier(rightAlias), MADCLIMADQLIdentifier(aliasForKey(rightField))];
		} else {
			NSString *literal = predicate.rightFieldID ?: @"";
			if (MADCLINumericLiteral(literal)) right = literal;
			else right = MADCLIQuotedMADQLString(literal);
		}
		[terms addObject: [NSString stringWithFormat: @"(%@.%@ %@ %@)", MADCLIMADQLIdentifier(leftAlias), MADCLIMADQLIdentifier(leftKey), symbol, right]];
	}
	if (terms.count == 0) return @"";
	return [NSString stringWithFormat: @"\n  WHERE %@", [terms componentsJoinedByString: @" AND "]];
}

+ (NSString *)orderClauseForQuery:(RptqQuery *)query
					  aliasForKey:(NSString * (^)(RptqQueryField *field))aliasForKey {
	RptqQuerySort *sort = query.hasQuerySort;
	if (sort == nil || sort.hasField == nil) return @"";
	RptqQueryField *field = sort.hasField;
	NSString *alias = field.inQueryTable.alias ?: field.inQueryTable.upstreamQuery.name ?: field.inQueryTable.databaseSchemaTable.name;
	return [NSString stringWithFormat: @"\n  ORDER BY %@.%@ %@", MADCLIMADQLIdentifier(alias), MADCLIMADQLIdentifier(aliasForKey(field)), sort.ascending ? @"ASC" : @"DESC"];
}

+ (NSArray<RptqQueryField *> *)canonicalFieldsForLeafQuery:(RptqQuery *)query {
	NSMutableArray<RptqQueryField *> *result = [NSMutableArray array];
	for (RptqQueryTable *table in query.hasQueryTables) {
		NSArray<RptqQueryField *> *fields = [table.hasQueryFields.allObjects sortedArrayUsingComparator:
			^NSComparisonResult(RptqQueryField *a, RptqQueryField *b) {
			NSComparisonResult ordered = [a.databaseSchemaField.name compare: b.databaseSchemaField.name];
			return ordered != NSOrderedSame ? ordered : [@(a.identifier) compare: @(b.identifier)];
		}];
		[result addObjectsFromArray: fields];
	}
	return result;
}

#pragma mark - Apply

+ (BOOL)applyProgram:(MADQLProgram *)program
	  toDocumentAtURL:(NSURL *)documentURL
			   outURL:(NSURL *)outURL
			  ifMatch:(NSString *)ifMatch
			noClobber:(BOOL)noClobber
				error:(NSError **)error {
	if (ifMatch.length > 0) {
		NSString *digest = MADCLIFileDigest(documentURL);
		if (digest == nil) {
			if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"The document could not be read.", @"read");
			return NO;
		}
		if (![digest.lowercaseString isEqualToString: ifMatch.lowercaseString]) {
			if (error) *error = MADCLIAuthoringError(@"E_CONFLICT",
				[NSString stringWithFormat: @"The document changed: expected %@, found %@.", ifMatch, digest], @"apply");
			return NO;
		}
	}
	if ([[NSFileManager defaultManager] fileExistsAtPath: outURL.path]) {
		if (error) *error = MADCLIAuthoringError(@"E_CONFLICT",
			[NSString stringWithFormat: @"The destination '%@' already exists.", outURL.path], @"output");
		return NO;
	}
	MADHeadlessDocument *document = [MADHeadlessDocument documentWithContentsOfURL: documentURL error: error];
	if (document == nil) return NO;
	RptqStoreContext *context = document.storeContext;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: context];
	if (model == nil) {
		if (error) *error = MADCLIAuthoringError(@"E_INPUT", @"The document has no readable model.", @"open");
		return NO;
	}

	NSMutableArray<MADCLIEditingDiagnostic *> *diagnostics = [NSMutableArray array];
	NSArray<MADQLQuery *> *order = MADCLIQueryOrder(program, diagnostics);
	if (order == nil) {
		if (error) *error = MADCLIAuthoringError(@"E_SYNTAX", diagnostics.firstObject.message ?: @"The program is not valid.", @"apply");
		return NO;
	}
	NSMutableDictionary<NSString *, RptqQuery *> *existing = [NSMutableDictionary dictionary];
	NSMutableArray<RptqQuery *> *unnamedLeaves = [NSMutableArray array];
	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		for (RptqQuery *query in database.hasQueries) {
			if (query.name.length > 0) existing[query.name] = query;
			else if (![query isComposing]) [unnamedLeaves addObject: query];
		}
	}
	if (model.rootQuery != nil && model.rootQuery.name.length > 0) existing[model.rootQuery.name] = model.rootQuery;
	// A revision-2 standard report has no persisted query name; a one-query
	// program still names the report's only query, so match it by position.
	if (existing.count == 0 && unnamedLeaves.count == 1 && program.queries.count == 1) {
		existing[program.queries.firstObject.symbol] = unnamedLeaves.firstObject;
	}

	BOOL soleQueryPair = order.count == 1 && existing.count == 1;
	for (MADQLQuery *programQuery in order) {
		RptqQuery *query = existing[programQuery.symbol];
		if (query == nil && soleQueryPair && programQuery.sourceSymbol != nil) {
			query = existing.allValues.firstObject;
		}
		if (query == nil) {
			if (error) *error = MADCLIAuthoringError(@"E_BINDING",
				[NSString stringWithFormat: @"The document has no query named '%@'; apply preserves existing query identities.", programQuery.symbol],
				@"apply");
			return NO;
		}
		if (programQuery.sourceSymbol != nil) {
			// A leaf's table, alias and output bindings are structural: apply may
			// replace filters and sort, never silently ignore a different table or
			// a renamed output.
			if (programQuery.inputs.count != 1 || programQuery.joins.count != 0 ||
				query.hasQueryTables.count != 1) {
				if (error) *error = MADCLIAuthoringError(@"E_UNSUPPORTED",
					[NSString stringWithFormat: @"Apply cannot change the leaf '%@' inputs or joins; save a new report instead.",
					 programQuery.symbol], @"apply");
				return NO;
			}
			MADQLInput *input = programQuery.inputs.firstObject;
			RptqQueryTable *table = query.hasQueryTables.anyObject;
			NSString *storedTable = table.databaseSchemaTable.name;
			NSString *storedAlias = MADCLIStoredTableAlias(table);
			NSString *programAlias = input.alias.length > 0 ? input.alias : input.name;
			if (![storedTable isEqualToString: input.name] ||
				![storedAlias isEqualToString: programAlias]) {
				if (error) *error = MADCLIAuthoringError(@"E_UNSUPPORTED",
					[NSString stringWithFormat: @"Apply cannot change the leaf '%@' table or alias; save a new report instead.",
					 programQuery.symbol], @"apply");
				return NO;
			}
			NSArray<RptqQueryField *> *fields = [self canonicalFieldsForLeafQuery: query];
			NSMutableSet<NSString *> *existingFields = [NSMutableSet set];
			for (RptqQueryField *field in fields) {
				[existingFields addObject: MADCLIInputFieldKey(field.databaseSchemaField.name,
					[self outputKeyForField: field])];
			}
			NSMutableSet<NSString *> *programFields = [NSMutableSet set];
			for (MADQLOutput *output in programQuery.outputs) {
				[programFields addObject: MADCLIInputFieldKey(output.fieldName, MADCLIOutputKey(output))];
			}
			if (![existingFields isEqualToSet: programFields]) {
				if (error) *error = MADCLIAuthoringError(@"E_UNSUPPORTED",
					[NSString stringWithFormat: @"Apply cannot change the leaf '%@' fields or output keys; save a new report instead.",
					 programQuery.symbol], @"apply");
				return NO;
			}
		}
		// The current graph is left structurally intact; predicates and sort are
		// replaced, bound to the existing fields.
		for (RptqQueryPredicate *predicate in query.hasQueryPredicate.allObjects) {
			[context deleteObject: predicate error: NULL];
		}
		query.hasQueryPredicate = [NSSet set];
		NSMutableDictionary<NSString *, RptqQueryField *> *byInputField = [NSMutableDictionary dictionary];
		for (RptqQueryTable *table in query.hasQueryTables) {
			NSString *alias = table.alias ?: table.upstreamQuery.name ?: table.databaseSchemaTable.name;
			for (RptqQueryField *field in table.hasQueryFields) {
				NSString *key = table.upstreamQuery != nil
					? [self outputKeyForField: field] : field.databaseSchemaField.name;
				byInputField[MADCLIInputFieldKey(alias, key)] = field;
			}
		}
		for (MADQLPredicate *predicate in programQuery.predicates) {
			RptqQueryField *left = byInputField[MADCLIInputFieldKey(predicate.leftAlias, predicate.leftField)];
			if (left == nil) {
				if (error) *error = MADCLIAuthoringError(@"E_BINDING",
					[NSString stringWithFormat: @"The field '%@.%@' is not in the stored query.",
					 predicate.leftAlias, predicate.leftField], @"apply");
				return NO;
			}
			RptqQueryPredicate *rptqPredicate = nil;
			if (predicate.rightAlias != nil) {
				RptqQueryField *right = byInputField[MADCLIInputFieldKey(predicate.rightAlias, predicate.rightField)];
				if (right == nil) {
					if (error) *error = MADCLIAuthoringError(@"E_BINDING",
						[NSString stringWithFormat: @"The field '%@.%@' is not in the stored query.",
						 predicate.rightAlias, predicate.rightField], @"apply");
					return NO;
				}
				rptqPredicate = [RptqQueryPredicate newQueryPredicateFactoryWithLeftFieldID: left.identifier
																		 comparsonOperator: MADCLIPredicateOperator(predicate.predicateOperator)
																		   andRightFieldID: right.identifier
																   forManagedObjectContext: context error: NULL];
			} else {
				rptqPredicate = [RptqQueryPredicate newQueryPredicateFactoryWithLeftFieldID: left.identifier
																		 comparsonOperator: MADCLIPredicateOperator(predicate.predicateOperator)
																			 andRightValue: predicate.literalValue ?: @""
																   forManagedObjectContext: context error: NULL];
			}
			if (rptqPredicate != nil) {
				rptqPredicate.inQuery = query;
				[query addHasQueryPredicateObject: rptqPredicate];
			}
		}
		if (query.hasQuerySort != nil) {
			[context deleteObject: query.hasQuerySort error: NULL];
			query.hasQuerySort = nil;
		}
		if (programQuery.orderings.count > 1) {
			if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
				@"A stored query has one sort field; this program orders by more than one.", @"apply");
			return NO;
		}
		if (programQuery.orderings.count == 1) {
			MADQLOrdering *ordering = programQuery.orderings.firstObject;
			RptqQueryField *field = byInputField[MADCLIInputFieldKey(ordering.inputAlias, ordering.fieldName)];
			if (field == nil) {
				if (error) *error = MADCLIAuthoringError(@"E_BINDING",
					[NSString stringWithFormat: @"The ordering '%@.%@' is not in the stored query.",
					 ordering.inputAlias, ordering.fieldName], @"apply");
				return NO;
			}
			RptqQuerySort *sort = (RptqQuerySort *)[context insertObjectForEntity: NSStringFromClass([RptqQuerySort class]) identifier: 0];
			sort.hasField = field;
			sort.ascending = ordering.ascending;
			sort.inQuery = query;
			query.hasQuerySort = sort;
		}
		if (programQuery.sourceSymbol == nil) {
			// The composing root's inputs, join graph and output-to-input bindings
			// are structural.  A change to any of them is refused before the
			// document is written; apply only replaces filters and sort.
			NSMutableSet<NSString *> *existingInputs = [NSMutableSet set];
			for (RptqQueryTable *table in query.hasQueryTables) {
				[existingInputs addObject: MADCLIInputFieldKey(MADCLIStoredTableAlias(table),
					table.upstreamQuery.name ?: table.databaseSchemaTable.name)];
			}
			NSMutableSet<NSString *> *programInputs = [NSMutableSet set];
			for (MADQLInput *input in programQuery.inputs) {
				NSString *alias = input.alias.length > 0 ? input.alias : input.name;
				[programInputs addObject: MADCLIInputFieldKey(alias, input.name)];
			}
			NSMutableSet<NSString *> *existingJoins = [NSMutableSet set];
			for (RptqQueryLinks *link in query.hasQueryLinks) {
				NSString *leftAlias = MADCLIStoredTableAlias(link.hasLeftField.inQueryTable);
				NSString *rightAlias = MADCLIStoredTableAlias(link.hasRightField.inQueryTable);
				[existingJoins addObject: MADCLIJoinSignature(MADCLIStoredJoinKind(link.type),
					MADCLIInputFieldKey(leftAlias, [self outputKeyForField: link.hasLeftField]),
					MADCLIInputFieldKey(rightAlias, [self outputKeyForField: link.hasRightField]))];
			}
			NSMutableSet<NSString *> *programJoins = [NSMutableSet set];
			for (MADQLJoin *join in programQuery.joins) {
				NSString *leftAlias = join.leftAlias.length > 0 ? join.leftAlias : join.input.alias;
				NSString *rightAlias = join.rightAlias.length > 0 ? join.rightAlias : join.input.alias;
				[programJoins addObject: MADCLIJoinSignature(MADCLIProgramJoinKind(join.kind),
					MADCLIInputFieldKey(leftAlias, join.leftField),
					MADCLIInputFieldKey(rightAlias, join.rightField))];
			}
			NSMutableSet<NSString *> *existingOutputs = [NSMutableSet set];
			for (RptqQueryTable *table in query.hasQueryTables) {
				NSString *alias = MADCLIStoredTableAlias(table);
				for (RptqQueryField *field in table.hasQueryFields) {
					NSString *key = field.outputKey.length > 0 ? field.outputKey : [self outputKeyForField: field];
					[existingOutputs addObject: MADCLIInputFieldKey(key,
						MADCLIInputFieldKey(alias, [self outputKeyForField: field]))];
				}
			}
			NSMutableSet<NSString *> *programOutputs = [NSMutableSet set];
			for (MADQLOutput *output in programQuery.outputs) {
				[programOutputs addObject: MADCLIInputFieldKey(MADCLIOutputKey(output),
					MADCLIInputFieldKey(output.inputAlias, output.fieldName))];
			}
			if (![existingInputs isEqualToSet: programInputs] ||
				![existingJoins isEqualToSet: programJoins] ||
				![existingOutputs isEqualToSet: programOutputs]) {
				if (error) *error = MADCLIAuthoringError(@"E_UNSUPPORTED",
					[NSString stringWithFormat: @"Apply cannot change the composing query '%@' inputs, joins or output bindings; save a new report instead.",
					 programQuery.symbol], @"apply");
				return NO;
			}
		}
	}

	NSString *temporaryPath = [outURL.URLByDeletingLastPathComponent.path
		stringByAppendingPathComponent: [NSString stringWithFormat: @".mad-apply-%@.mad", [[NSUUID UUID] UUIDString]]];
	NSURL *temporaryURL = [NSURL fileURLWithPath: temporaryPath];
	NSError *saveError = nil;
	if (![document writeToURL: temporaryURL reproducible: NO error: &saveError]) {
		if (error) *error = saveError ?: MADCLIAuthoringError(@"E_OUTPUT", @"The document could not be written.", @"output");
		return NO;
	}
	NSData *bytes = [NSData dataWithContentsOfURL: temporaryURL options: 0 error: NULL];
	[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
	if (bytes == nil) {
		if (error) *error = MADCLIAuthoringError(@"E_OUTPUT", @"The written document could not be read back.", @"output");
		return NO;
	}
	return MADCLIWriteArtifact(bytes, outURL, noClobber, error);
}

@end
