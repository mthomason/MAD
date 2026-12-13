//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLCheck.m
//  MAD
//

#import "MADQLCheck.h"
#import "MADQLError.h"

MADQueryValueKind MADQueryValueKindForTypeName(NSString *typeName) {
	if (typeName.length == 0) return MADQueryValueKindUnknown;
	NSString *name = typeName.lowercaseString;
	if ([name containsString: @"decimal"] || [name containsString: @"numeric"] ||
		[name containsString: @"number"]) return MADQueryValueKindNumber;
	if ([name containsString: @"bool"] || [name containsString: @"bit"]) return MADQueryValueKindBoolean;
	if ([name containsString: @"blob"] || [name containsString: @"binary"] ||
		[name containsString: @"image"] || [name containsString: @"geometry"]) return MADQueryValueKindBinary;
	if ([name containsString: @"timestamp"] || [name containsString: @"datetime"]) return MADQueryValueKindTimestamp;
	if ([name containsString: @"date"]) return MADQueryValueKindDate;
	if ([name containsString: @"time"]) return MADQueryValueKindTime;
	if ([name containsString: @"int"] || [name containsString: @"long"] ||
		[name containsString: @"short"] || [name containsString: @"year"]) return MADQueryValueKindInteger;
	if ([name containsString: @"float"] || [name containsString: @"double"] ||
		[name containsString: @"real"]) return MADQueryValueKindNumber;
	// MySQL ENUM and SET values are labels, not numbers.
	if ([name containsString: @"string"] || [name containsString: @"varchar"] ||
		[name containsString: @"char"] || [name containsString: @"text"] ||
		[name containsString: @"enum"] || [name containsString: @"set"]) return MADQueryValueKindText;
	return MADQueryValueKindUnknown;
}

#pragma mark - Result

@implementation MADQLCheckedProgram
- (BOOL)succeeded { return self.diagnostics.count == 0; }
@end

#pragma mark - Checker

@interface MADQLCheckerContext : NSObject
@property (nonatomic, strong) MADQLProgram *program;
@property (nonatomic, strong, nullable) NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings;
@property (nonatomic, strong, nullable) id<MADQLSourceCatalog> catalog;
@property (nonatomic, strong) NSMutableArray<MADQLDiagnostic *> *diagnostics;
@property (nonatomic, strong) NSMutableArray<NSString *> *warnings;
@property (nonatomic, strong) NSMutableArray<NSString *> *performed;
@property (nonatomic, strong) NSMutableArray<NSString *> *pending;
@property (nonatomic, strong) NSMutableDictionary<NSString *, MADQLQuery *> *queriesBySymbol;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *visitState;
@property (nonatomic, strong) NSMutableArray<MADQLQuery *> *ordered;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSArray<MADQueryColumn *> *> *columnsByQuery;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSArray<MADQLTableInfo *> *> *tablesBySource;
@property (nonatomic, strong) NSMutableSet<NSString *> *reportedMissingCatalog;
@property (nonatomic, strong) NSMutableSet<NSString *> *emittedWarnings;
@end

@implementation MADQLCheckerContext
@end

static void MADQLAddDiagnostic(MADQLCheckerContext *context,
							   NSString *code,
							   NSString *message,
							   NSString *querySymbol,
							   MADQLSpan *span,
							   NSArray<NSString *> *arguments) {
	NSString *messageId = [@"madql." stringByAppendingString:
		[[code substringFromIndex: 2] lowercaseString]];
	MADQLDiagnostic *diagnostic =
		[[MADQLDiagnostic alloc] initWithCode: code
									 message: message
								   messageId: messageId
									 span: span
								  arguments: arguments ?: @[]];
	diagnostic.querySymbol = querySymbol;
	[context.diagnostics addObject: diagnostic];
}

static void MADQLAddWarning(MADQLCheckerContext *context, NSString *warning) {
	if ([context.emittedWarnings containsObject: warning]) return;
	[context.emittedWarnings addObject: warning];
	[context.warnings addObject: warning];
}

static NSString *MADQLFieldReference(NSString *alias, NSString *field) {
	return [NSString stringWithFormat: @"%@.%@", alias, field];
}

/// The inputs of a query, keyed by alias.
static NSDictionary<NSString *, MADQLInput *> *MADQLInputsByAlias(MADQLQuery *query) {
	NSMutableDictionary *map = [NSMutableDictionary dictionary];
	for (MADQLInput *input in query.inputs) map[input.alias] = input;
	return map;
}

static MADQLOutput *MADQLOutputForReference(MADQLQuery *query, NSString *alias, NSString *field) {
	for (MADQLOutput *output in query.outputs) {
		if ([output.inputAlias isEqualToString: alias] && [output.fieldName isEqualToString: field]) {
			return output;
		}
	}
	return nil;
}

static BOOL MADQLGroupContains(NSArray<NSString *> *groupBy, NSString *alias, NSString *field) {
	NSString *reference = MADQLFieldReference(alias, field);
	for (NSString *entry in groupBy) {
		if ([entry isEqualToString: reference]) return YES;
	}
	return NO;
}

static BOOL MADQLIsNumericKind(MADQueryValueKind kind) {
	return kind == MADQueryValueKindInteger || kind == MADQueryValueKindBoolean;
}

static BOOL MADQLIsTextualKind(MADQueryValueKind kind) {
	return kind == MADQueryValueKindText || kind == MADQueryValueKindDate ||
		   kind == MADQueryValueKindTime || kind == MADQueryValueKindTimestamp;
}

@interface MADQLChecker ()
+ (NSArray<MADQLQuery *> *)visitQuery:(MADQLQuery *)query
							  context:(MADQLCheckerContext *)context
								stack:(NSMutableArray<NSString *> *)stack;
+ (void)checkFieldsOfQuery:(MADQLQuery *)query context:(MADQLCheckerContext *)context;
+ (void)checkLocalComparisonLeft:(MADQueryValueKind)left
						   right:(MADQueryValueKind)right
						   query:(MADQLQuery *)query
							span:(MADQLSpan *)span
						 context:(MADQLCheckerContext *)context;
+ (nullable NSArray<MADQLTableInfo *> *)tablesForSource:(MADQLSourceDescriptor *)descriptor
											   context:(MADQLCheckerContext *)context;
+ (nullable MADQLTableInfo *)tableNamed:(NSString *)name tables:(NSArray<MADQLTableInfo *> *)tables;
+ (MADQueryValueKind)kindForReference:(NSString *)alias
								field:(NSString *)field
								query:(MADQLQuery *)query
							  context:(MADQLCheckerContext *)context
							   exists:(BOOL *)exists;
@end

@implementation MADQLChecker

+ (MADQLCheckedProgram *)checkProgram:(MADQLProgram *)program
							 bindings:(NSDictionary<NSString *, MADQLSourceDescriptor *> *)bindings
							  catalog:(id<MADQLSourceCatalog>)catalog {

	MADQLCheckerContext *context = [[MADQLCheckerContext alloc] init];
	context.program = program;
	if (program == nil) {
		MADQLAddDiagnostic(context, @"E_INPUT", @"No MADQL program was supplied.", nil, nil, @[]);
		MADQLCheckedProgram *empty = [[MADQLCheckedProgram alloc] init];
		empty.program = [[MADQLProgram alloc] init];
		empty.orderedQueries = @[];
		empty.bindings = @{};
		empty.columnsByQuery = @{};
		empty.warnings = @[];
		empty.diagnostics = context.diagnostics;
		return empty;
	}
	context.bindings = bindings;
	context.catalog = catalog;
	context.diagnostics = [NSMutableArray array];
	context.warnings = [NSMutableArray array];
	context.performed = [NSMutableArray array];
	context.pending = [NSMutableArray array];
	context.queriesBySymbol = [NSMutableDictionary dictionary];
	context.visitState = [NSMutableDictionary dictionary];
	context.ordered = [NSMutableArray array];
	context.columnsByQuery = [NSMutableDictionary dictionary];
	context.tablesBySource = [NSMutableDictionary dictionary];
	context.reportedMissingCatalog = [NSMutableSet set];
	context.emittedWarnings = [NSMutableSet set];

	[context.performed addObject: @"grammar"];
	[context.performed addObject: @"symbols"];
	[context.performed addObject: @"references"];
	[context.performed addObject: @"outputs"];
	if (bindings != nil) [context.performed addObject: @"bindings"];
	if (catalog != nil) [context.performed addObject: @"catalog"];

	NSMutableDictionary<NSString *, MADQLSourceDeclaration *> *sourcesBySymbol = [NSMutableDictionary dictionary];
	for (MADQLSourceDeclaration *source in program.sources) {
		if (sourcesBySymbol[source.symbol] != nil) {
			MADQLAddDiagnostic(context, @"E_DUPLICATE",
							   [NSString stringWithFormat: @"The source '%@' is declared more than once.", source.symbol],
							   nil, source.span, @[ source.symbol ]);
		}
		sourcesBySymbol[source.symbol] = source;
	}

	for (MADQLQuery *query in program.queries) {
		if (context.queriesBySymbol[query.symbol] != nil) {
			MADQLAddDiagnostic(context, @"E_DUPLICATE",
							   [NSString stringWithFormat: @"The query '%@' is declared more than once.", query.symbol],
							   query.symbol, query.span, @[ query.symbol ]);
			continue;
		}
		context.queriesBySymbol[query.symbol] = query;
	}

	// Bindings: every declared source resolves, and no query may name an
	// undeclared source.
	if (bindings != nil) {
		for (MADQLSourceDeclaration *source in program.sources) {
			if (bindings[source.symbol] == nil) {
				MADQLAddDiagnostic(context, @"E_SOURCE",
								   [NSString stringWithFormat: @"The source '%@' has no binding.", source.symbol],
								   nil, source.span, @[ source.symbol ]);
			}
		}
	}

	// Every query's inputs, joins, predicates, outputs and ordering.
	for (MADQLQuery *query in program.queries) {
		NSDictionary<NSString *, MADQLInput *> *inputs = MADQLInputsByAlias(query);

		if (query.isComposing) {
			if (inputs.count != query.inputs.count) {
				MADQLAddDiagnostic(context, @"E_DUPLICATE",
								   [NSString stringWithFormat: @"The query '%@' uses an input alias more than once.", query.symbol],
								   query.symbol, query.span, @[ query.symbol ]);
			}
		} else {
			if (sourcesBySymbol[query.sourceSymbol] == nil) {
				MADQLAddDiagnostic(context, @"E_REFERENCE",
								   [NSString stringWithFormat: @"The query '%@' names the undeclared source '%@'.", query.symbol, query.sourceSymbol],
								   query.symbol, query.span, @[ query.symbol, query.sourceSymbol ]);
			}
			if (inputs.count != query.inputs.count) {
				MADQLAddDiagnostic(context, @"E_DUPLICATE",
								   [NSString stringWithFormat: @"The query '%@' uses a table alias more than once.", query.symbol],
								   query.symbol, query.span, @[ query.symbol ]);
			}
		}

		// Inputs resolve in the right namespace.
		for (MADQLInput *input in query.inputs) {
			if (query.isComposing) {
				if (context.queriesBySymbol[input.name] == nil) {
					MADQLAddDiagnostic(context, @"E_REFERENCE",
									   [NSString stringWithFormat: @"The query '%@' reads the undeclared query '%@'.", query.symbol, input.name],
									   query.symbol, input.span, @[ query.symbol, input.name ]);
				} else if ([input.name isEqualToString: query.symbol]) {
					MADQLAddDiagnostic(context, @"E_CYCLE",
									   [NSString stringWithFormat: @"The query '%@' reads itself.", query.symbol],
									   query.symbol, input.span, @[ query.symbol ]);
				}
			}
		}

		// Duplicate output keys.
		NSMutableSet<NSString *> *keys = [NSMutableSet set];
		for (MADQLOutput *output in query.outputs) {
			NSString *key = output.key;
			if (key.length == 0) {
				MADQLAddDiagnostic(context, @"E_DUPLICATE",
								   [NSString stringWithFormat: @"The query '%@' has an output without a key.", query.symbol],
								   query.symbol, output.span, @[ query.symbol ]);
			} else if ([keys containsObject: key]) {
				MADQLAddDiagnostic(context, @"E_DUPLICATE",
								   [NSString stringWithFormat: @"The query '%@' publishes the key '%@' more than once.", query.symbol, key],
								   query.symbol, output.span, @[ query.symbol, key ]);
			}
			[keys addObject: key];
		}

		// References inside the query.
		for (MADQLJoin *join in query.joins) {
			if (inputs[join.leftAlias] == nil) {
				MADQLAddDiagnostic(context, @"E_REFERENCE",
								   [NSString stringWithFormat: @"The join names the unknown input '%@'.", join.leftAlias],
								   query.symbol, join.span, @[ join.leftAlias ]);
			}
			if (inputs[join.rightAlias] == nil) {
				MADQLAddDiagnostic(context, @"E_REFERENCE",
								   [NSString stringWithFormat: @"The join names the unknown input '%@'.", join.rightAlias],
								   query.symbol, join.span, @[ join.rightAlias ]);
			}
			if (![join.leftAlias isEqualToString: join.input.alias] &&
				![join.rightAlias isEqualToString: join.input.alias]) {
				MADQLAddDiagnostic(context, @"E_REFERENCE",
								   [NSString stringWithFormat: @"A join must compare the new input '%@' with an earlier one.", join.input.alias],
								   query.symbol, join.span, @[ join.input.alias ]);
			}
		}

		for (MADQLPredicate *predicate in query.predicates) {
			if (inputs[predicate.leftAlias] == nil) {
				MADQLAddDiagnostic(context, @"E_REFERENCE",
								   [NSString stringWithFormat: @"The predicate names the unknown input '%@'.", predicate.leftAlias],
								   query.symbol, predicate.span, @[ predicate.leftAlias ]);
			}
			if (predicate.rightAlias != nil && inputs[predicate.rightAlias] == nil) {
				MADQLAddDiagnostic(context, @"E_REFERENCE",
								   [NSString stringWithFormat: @"The predicate names the unknown input '%@'.", predicate.rightAlias],
								   query.symbol, predicate.span, @[ predicate.rightAlias ]);
			}
		}

		// Grouping rules.
		if (!query.hasAggregates && query.groupBy.count > 0) {
			MADQLAddDiagnostic(context, @"E_SYNTAX",
							   [NSString stringWithFormat: @"The query '%@' has GROUP BY without an aggregate.", query.symbol],
							   query.symbol, query.span, @[ query.symbol ]);
		}
		if (query.hasAggregates) {
			for (MADQLOutput *output in query.outputs) {
				if (output.aggregate == MADQLAggregateFunctionNone) {
					if (!MADQLGroupContains(query.groupBy, output.inputAlias, output.fieldName)) {
						MADQLAddDiagnostic(context, @"E_SYNTAX",
										   [NSString stringWithFormat: @"The output '%@' must be grouped because the query aggregates.", output.key],
										   query.symbol, output.span, @[ output.key ]);
					}
				}
			}
			for (NSString *entry in query.groupBy) {
				NSArray<NSString *> *parts = [entry componentsSeparatedByString: @"."];
				if (parts.count != 2 || inputs[parts[0]] == nil) {
					MADQLAddDiagnostic(context, @"E_REFERENCE",
									   [NSString stringWithFormat: @"The group key '%@' does not name an input field.", entry],
									   query.symbol, query.span, @[ entry ]);
				}
			}
		}
	}

	// Topological order and cycle detection.
	for (MADQLQuery *query in program.queries) {
		[context.ordered addObjectsFromArray: [MADQLChecker visitQuery: query context: context stack: [NSMutableArray array]]];
	}

	// Field kinds and existence, in dependency order.
	for (MADQLQuery *query in context.ordered) {
		[MADQLChecker checkFieldsOfQuery: query context: context];
	}

	// Root identity.
	if (context.queriesBySymbol[program.rootSymbol] == nil) {
		MADQLAddDiagnostic(context, @"E_ROOT",
						   [NSString stringWithFormat: @"ROOT names the undeclared query '%@'.", program.rootSymbol],
						   nil, nil, @[ program.rootSymbol ]);
	}

	// Multi-source reads are independent; say so once.
	if (context.performed.count > 0) {
		NSMutableSet<NSString *> *readSources = [NSMutableSet set];
		for (MADQLQuery *query in program.queries) {
			if (!query.isComposing) [readSources addObject: query.sourceSymbol];
		}
		if (readSources.count > 1) {
			MADQLAddWarning(context, @"The sources are independent reads, not one transaction; the result is not a consistent snapshot across sources.");
		}
	}

	if (catalog == nil) {
		[context.pending addObject: @"physical-field"];
		[context.pending addObject: @"field-types"];
	}

	MADQLCheckedProgram *result = [[MADQLCheckedProgram alloc] init];
	result.program = program;
	result.orderedQueries = context.ordered;
	result.bindings = bindings ?: @{};
	result.columnsByQuery = context.columnsByQuery;
	result.warnings = context.warnings;
	result.diagnostics = context.diagnostics;
	result.catalogChecked = catalog != nil;
	return result;
}

/// Returns the queries in dependency order, appending diagnostics for cycles.
+ (NSArray<MADQLQuery *> *)visitQuery:(MADQLQuery *)query
							  context:(MADQLCheckerContext *)context
								stack:(NSMutableArray<NSString *> *)stack {
	NSNumber *state = context.visitState[query.symbol];
	if (state.integerValue == 2) return @[];
	if (state.integerValue == 1) {
		MADQLAddDiagnostic(context, @"E_CYCLE",
						   [NSString stringWithFormat: @"The query '%@' participates in a cycle.", query.symbol],
						   query.symbol, query.span, @[ query.symbol ]);
		return @[];
	}
	context.visitState[query.symbol] = @1;
	[stack addObject: query.symbol];
	NSMutableArray<MADQLQuery *> *result = [NSMutableArray array];
	if (query.isComposing) {
		for (MADQLInput *input in query.inputs) {
			MADQLQuery *child = context.queriesBySymbol[input.name];
			if (child == nil || [child.symbol isEqualToString: query.symbol]) continue;
			if ([stack containsObject: child.symbol]) {
				MADQLAddDiagnostic(context, @"E_CYCLE",
								   [NSString stringWithFormat: @"The query '%@' participates in a cycle through '%@'.", query.symbol, child.symbol],
								   query.symbol, input.span, @[ query.symbol, child.symbol ]);
				continue;
			}
			[result addObjectsFromArray: [self visitQuery: child context: context stack: stack]];
		}
	}
	[stack removeLastObject];
	context.visitState[query.symbol] = @2;
	[result addObject: query];
	return result;
}

+ (nullable NSArray<MADQLTableInfo *> *)tablesForSource:(MADQLSourceDescriptor *)descriptor
												context:(MADQLCheckerContext *)context {
	if (descriptor == nil || context.catalog == nil) return nil;
	if (context.tablesBySource[descriptor.logicalName] != nil) {
		return context.tablesBySource[descriptor.logicalName];
	}
	NSError *error = nil;
	NSArray<MADQLTableInfo *> *tables = [context.catalog tablesForSourceNamed: descriptor.logicalName error: &error];
	if (tables == nil) {
		if (![context.reportedMissingCatalog containsObject: descriptor.logicalName]) {
			[context.reportedMissingCatalog addObject: descriptor.logicalName];
			MADQLAddDiagnostic(context, @"E_SOURCE",
							   [NSString stringWithFormat: @"The catalog of source '%@' could not be read: %@",
								descriptor.logicalName, error.localizedDescription ?: @"unknown error"],
							   nil, nil, @[ descriptor.logicalName ]);
		}
		tables = @[];
	}
	context.tablesBySource[descriptor.logicalName] = tables;
	return tables;
}

+ (nullable MADQLTableInfo *)tableNamed:(NSString *)name
								 tables:(NSArray<MADQLTableInfo *> *)tables {
	for (MADQLTableInfo *table in tables) {
		if ([table.name isEqualToString: name]) return table;
	}
	return nil;
}

/// The kind of a field referenced as alias.field, and whether it exists.
+ (MADQueryValueKind)kindForReference:(NSString *)alias
								field:(NSString *)field
								query:(MADQLQuery *)query
							  context:(MADQLCheckerContext *)context
							  exists:(BOOL *)exists {
	if (exists) *exists = YES;
	NSDictionary<NSString *, MADQLInput *> *inputs = MADQLInputsByAlias(query);
	MADQLInput *input = inputs[alias];
	if (input == nil) {
		if (exists) *exists = NO;
		return MADQueryValueKindUnknown;
	}

	if (query.isComposing) {
		MADQLQuery *child = context.queriesBySymbol[input.name];
		if (child == nil) {
			if (exists) *exists = NO;
			return MADQueryValueKindUnknown;
		}
		NSArray<MADQueryColumn *> *columns = context.columnsByQuery[child.symbol];
		if (columns != nil) {
			for (MADQueryColumn *column in columns) {
				if ([column.key isEqualToString: field]) return column.kind;
			}
			if (exists) *exists = NO;
			return MADQueryValueKindUnknown;
		}
		for (MADQLOutput *output in child.outputs) {
			if ([output.key isEqualToString: field]) return MADQueryValueKindUnknown;
		}
		if (exists) *exists = NO;
		return MADQueryValueKindUnknown;
	}

	MADQLSourceDescriptor *descriptor = context.bindings[query.sourceSymbol];
	if (descriptor == nil) {
		// No binding: structural check only.
		if (exists) *exists = YES;
		return MADQueryValueKindUnknown;
	}
	NSArray<MADQLTableInfo *> *tables = [self tablesForSource: descriptor context: context];
	if (tables == nil || context.catalog == nil) {
		if (exists) *exists = YES;
		return MADQueryValueKindUnknown;
	}
	MADQLTableInfo *table = [self tableNamed: input.name tables: tables];
	if (table == nil) {
		if (exists) *exists = NO;
		return MADQueryValueKindUnknown;
	}
	MADQLFieldInfo *fieldInfo = [table fieldNamed: field];
	if (fieldInfo == nil) {
		if (exists) *exists = NO;
		return MADQueryValueKindUnknown;
	}
	return fieldInfo.kind;
}

+ (void)checkFieldsOfQuery:(MADQLQuery *)query context:(MADQLCheckerContext *)context {
	NSDictionary<NSString *, MADQLInput *> *inputs = MADQLInputsByAlias(query);

	// Every referenced field exists in the right namespace.
	for (MADQLOutput *output in query.outputs) {
		if (output.aggregateStar) continue;	// COUNT(*) has no field reference.
		if (inputs[output.inputAlias] == nil) {
			MADQLAddDiagnostic(context, @"E_REFERENCE",
							   [NSString stringWithFormat: @"The output '%@' names the unknown input '%@'.",
								output.key, output.inputAlias],
							   query.symbol, output.span, @[ output.key, output.inputAlias ]);
			continue;
		}
		BOOL exists = YES;
		MADQueryValueKind kind = [self kindForReference: output.inputAlias field: output.fieldName
												  query: query context: context exists: &exists];
		if (query.hasAggregates && output.aggregate != MADQLAggregateFunctionNone &&
			[output.fieldName rangeOfString: @"."].location != NSNotFound) {
			MADQLAddDiagnostic(context, @"E_UNSUPPORTED",
							   [NSString stringWithFormat: @"The aggregate output '%@' uses a quoted field name containing a dot, which this local aggregate cannot address.",
								output.key],
							   query.symbol, output.span, @[ output.key ]);
		}
		if (!exists) {
			MADQLAddDiagnostic(context, @"E_FIELD",
							   [NSString stringWithFormat: @"The output '%@' names the unknown field '%@.%@'.",
								output.key, output.inputAlias, output.fieldName],
							   query.symbol, output.span, @[ output.key, output.inputAlias, output.fieldName ]);
		}
		(void)kind;
	}
	for (MADQLJoin *join in query.joins) {
		BOOL leftExists = YES, rightExists = YES;
		MADQueryValueKind left = [self kindForReference: join.leftAlias field: join.leftField
												  query: query context: context exists: &leftExists];
		MADQueryValueKind right = [self kindForReference: join.rightAlias field: join.rightField
												   query: query context: context exists: &rightExists];
		if (!leftExists) {
			MADQLAddDiagnostic(context, @"E_FIELD",
							   [NSString stringWithFormat: @"The join names the unknown field '%@.%@'.", join.leftAlias, join.leftField],
							   query.symbol, join.span, @[ join.leftAlias, join.leftField ]);
		}
		if (!rightExists) {
			MADQLAddDiagnostic(context, @"E_FIELD",
							   [NSString stringWithFormat: @"The join names the unknown field '%@.%@'.", join.rightAlias, join.rightField],
							   query.symbol, join.span, @[ join.rightAlias, join.rightField ]);
		}
		if (query.isComposing && leftExists && rightExists) {
			[self checkLocalComparisonLeft: left right: right
									 query: query span: join.span context: context];
		}
		if (leftExists) {
			MADQLAddWarning(context, [NSString stringWithFormat:
				@"The join key %@.%@ has no proven uniqueness; a matching row may fan out.",
				join.leftAlias, join.leftField]);
		}
	}
	for (MADQLPredicate *predicate in query.predicates) {
		BOOL leftExists = YES, rightExists = YES;
		MADQueryValueKind left = [self kindForReference: predicate.leftAlias field: predicate.leftField
												  query: query context: context exists: &leftExists];
		MADQueryValueKind right = MADQueryValueKindUnknown;
		if (predicate.rightAlias != nil) {
			right = [self kindForReference: predicate.rightAlias field: predicate.rightField
									 query: query context: context exists: &rightExists];
		}
		if (!leftExists) {
			MADQLAddDiagnostic(context, @"E_FIELD",
							   [NSString stringWithFormat: @"The predicate names the unknown field '%@.%@'.", predicate.leftAlias, predicate.leftField],
							   query.symbol, predicate.span, @[ predicate.leftAlias, predicate.leftField ]);
		}
		if (!rightExists) {
			MADQLAddDiagnostic(context, @"E_FIELD",
							   [NSString stringWithFormat: @"The predicate names the unknown field '%@.%@'.", predicate.rightAlias, predicate.rightField],
							   query.symbol, predicate.span, @[ predicate.rightAlias, predicate.rightField ]);
		}
		if (query.isComposing && leftExists && rightExists && predicate.rightAlias != nil) {
			[self checkLocalComparisonLeft: left right: right
									 query: query span: predicate.span context: context];
		}
	}
	for (NSString *entry in query.groupBy) {
		NSArray<NSString *> *parts = [entry componentsSeparatedByString: @"."];
		if (parts.count != 2) continue;
		BOOL exists = YES;
		[self kindForReference: parts[0] field: parts[1] query: query context: context exists: &exists];
		if (!exists && inputs[parts[0]] != nil) {
			MADQLAddDiagnostic(context, @"E_FIELD",
							   [NSString stringWithFormat: @"The group key '%@' names an unknown field.", entry],
							   query.symbol, query.span, @[ entry ]);
		}
	}
	for (MADQLOrdering *ordering in query.orderings) {
		if (inputs[ordering.inputAlias] == nil) {
			MADQLAddDiagnostic(context, @"E_REFERENCE",
							   [NSString stringWithFormat: @"ORDER BY names the unknown input '%@'.", ordering.inputAlias],
							   query.symbol, ordering.span, @[ ordering.inputAlias ]);
			continue;
		}
		BOOL exists = YES;
		[self kindForReference: ordering.inputAlias field: ordering.fieldName
						 query: query context: context exists: &exists];
		if (!exists) {
			MADQLAddDiagnostic(context, @"E_FIELD",
							   [NSString stringWithFormat: @"ORDER BY names the unknown field '%@.%@'.",
								ordering.inputAlias, ordering.fieldName],
							   query.symbol, ordering.span, @[ ordering.inputAlias, ordering.fieldName ]);
		}
		if (query.hasAggregates && !MADQLGroupContains(query.groupBy, ordering.inputAlias, ordering.fieldName) &&
			MADQLOutputForReference(query, ordering.inputAlias, ordering.fieldName) == nil) {
			MADQLAddDiagnostic(context, @"E_SYNTAX",
							   [NSString stringWithFormat: @"ORDER BY '%@.%@' is neither grouped nor an output.",
								ordering.inputAlias, ordering.fieldName],
							   query.symbol, ordering.span, @[ ordering.inputAlias, ordering.fieldName ]);
		}
	}

	// Publish the output columns when the kinds are known.
	NSMutableArray<MADQueryColumn *> *columns = [NSMutableArray array];
	for (MADQLOutput *output in query.outputs) {
		BOOL exists = YES;
		MADQueryValueKind inputKind = MADQueryValueKindUnknown;
		if (!output.aggregateStar) {
			inputKind = [self kindForReference: output.inputAlias field: output.fieldName
										 query: query context: context exists: &exists];
		}
		MADQueryValueKind kind = inputKind;
		switch (output.aggregate) {
			case MADQLAggregateFunctionNone:
				break;
			case MADQLAggregateFunctionCount:
				kind = MADQueryValueKindInteger;
				break;
			case MADQLAggregateFunctionSum:
				kind = inputKind == MADQueryValueKindInteger ? MADQueryValueKindInteger : MADQueryValueKindNumber;
				break;
			case MADQLAggregateFunctionAverage:
				kind = MADQueryValueKindNumber;
				break;
			case MADQLAggregateFunctionMin:
			case MADQLAggregateFunctionMax:
				kind = inputKind;
				break;
		}
		[columns addObject: [[MADQueryColumn alloc] initWithKey: output.key
														  name: output.key
														  kind: kind]];
	}
	context.columnsByQuery[query.symbol] = columns;
}

+ (void)checkLocalComparisonLeft:(MADQueryValueKind)left
						   right:(MADQueryValueKind)right
						   query:(MADQLQuery *)query
							span:(MADQLSpan *)span
						 context:(MADQLCheckerContext *)context {
	if (left == MADQueryValueKindUnknown || right == MADQueryValueKindUnknown) return;
	if (left == MADQueryValueKindNumber || right == MADQueryValueKindNumber ||
		left == MADQueryValueKindBinary || right == MADQueryValueKindBinary) {
		MADQLAddDiagnostic(context, @"E_TYPE",
						   @"A local join or predicate cannot compare an exact decimal or binary value without loss.",
						   query.symbol, span, @[]);
		return;
	}
	if (MADQLIsNumericKind(left) && MADQLIsNumericKind(right)) return;
	if (MADQLIsTextualKind(left) && MADQLIsTextualKind(right)) return;
	MADQLAddDiagnostic(context, @"E_TYPE",
					   @"The two operands have incompatible types for a local comparison.",
					   query.symbol, span, @[]);
}

@end
