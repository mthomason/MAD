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
#import <MAD/MADQLCheck.h>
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
			 fieldDataType:(NSNumber * _Nullable (^ _Nullable)(NSString *alias, NSString *field))fieldDataType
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
+ (NSString *)sourceSymbolForLeaf:(RptqQuery *)query
							 used:(NSMutableSet<NSString *> *)used
						 fallback:(NSString *)fallback;
+ (nullable NSString *)outputKeyForField:(RptqQueryField *)field;
+ (BOOL)validateQueryForEmission:(RptqQuery *)query
						  symbol:(NSString *)symbol
						   error:(NSError **)error;
+ (NSString *)whereClauseForQuery:(RptqQuery *)query
					  aliasForKey:(NSString * (^)(RptqQueryField *field))aliasForKey
				   aliasForTable:(NSString * (^)(RptqQueryTable *table))aliasForTable;
+ (NSString *)orderClauseForQuery:(RptqQuery *)query
					  aliasForKey:(NSString * (^)(RptqQueryField *field))aliasForKey
				   aliasForTable:(NSString * (^)(RptqQueryTable *table))aliasForTable;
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
	if (self.reason.length > 0) object[@"reason"] = self.reason;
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
	if (table.alias.length > 0) return table.alias;
	if (table.upstreamQuery.name.length > 0) return table.upstreamQuery.name;
	return table.databaseSchemaTable.name ?: @"";
}

static NSString *MADCLIQueryTableAlias(RptqQueryTable *table, NSString *fallback) {
	if (table.alias.length > 0) return table.alias;
	NSString *child = table.upstreamQuery != nil ? table.upstreamQuery.name : nil;
	if (child.length > 0) return child;
	return fallback ?: @"";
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
	if (type == MADLinkTypeInnerJoin || type == MADLinkTypeEquiJoin) return @"inner";
	if (type == MADLinkTypeNaturalJoin) return @"natural";
	if (type == MADLinkTypeCrossJoin) return @"cross";
	return [NSString stringWithFormat: @"unknown-%d", (int)type];
}

static BOOL MADCLIJoinKindForLinkType(int16_t type, MADQLJoinKind *kindOut) {
	MADQLJoinKind kind;
	switch (type) {
		case MADLinkTypeInnerJoin:
		case MADLinkTypeEquiJoin: kind = MADQLJoinKindInner; break;
		case MADLinkTypeLeftOuterJoin: kind = MADQLJoinKindLeft; break;
		case MADLinkTypeRightOuterJoin: kind = MADQLJoinKindRight; break;
		case MADLinkTypeFullOuterJoin: kind = MADQLJoinKindFull; break;
		default: return NO;
	}
	if (kindOut != NULL) *kindOut = kind;
	return YES;
}

static MADQLJoinKind MADCLIFlipJoinKind(MADQLJoinKind kind) {
	if (kind == MADQLJoinKindLeft) return MADQLJoinKindRight;
	if (kind == MADQLJoinKindRight) return MADQLJoinKindLeft;
	return kind;
}

/// Orients a program join so the new input is the right side and the earlier
/// step is the left side.  The document link type applies to that ordered pair,
/// so an outer join written as `ON new.x = old.y` must not invert its sides.
static BOOL MADCLIJoinOrientation(MADQLJoin *join,
								  NSString *expectedInputAlias,
								  NSString * _Nullable * _Nullable outLeftAlias,
								  NSString * _Nullable * _Nullable outLeftField,
								  NSString * _Nullable * _Nullable outRightAlias,
								  NSString * _Nullable * _Nullable outRightField) {
	NSString *inputAlias = join.input.alias;
	if (inputAlias.length == 0) return NO;
	if (expectedInputAlias != nil && ![inputAlias isEqualToString: expectedInputAlias]) return NO;
	if (join.leftAlias.length == 0 || join.rightAlias.length == 0) return NO;
	if ([join.leftAlias isEqualToString: join.rightAlias]) return NO;
	NSString *leftAlias = nil, *leftField = nil, *rightAlias = nil, *rightField = nil;
	if ([join.leftAlias isEqualToString: inputAlias]) {
		leftAlias = join.rightAlias;
		leftField = join.rightField;
		rightAlias = join.leftAlias;
		rightField = join.leftField;
	} else if ([join.rightAlias isEqualToString: inputAlias]) {
		leftAlias = join.leftAlias;
		leftField = join.leftField;
		rightAlias = join.rightAlias;
		rightField = join.rightField;
	} else {
		return NO;
	}
	if (outLeftAlias != NULL) *outLeftAlias = leftAlias;
	if (outLeftField != NULL) *outLeftField = leftField;
	if (outRightAlias != NULL) *outRightAlias = rightAlias;
	if (outRightField != NULL) *outRightField = rightField;
	return YES;
}

static NSDictionary<NSString *, NSString *> *MADCLIJoinSignature(NSString *kind,
																 NSString *leftAlias,
																 NSString *leftField,
																 NSString *rightAlias,
																 NSString *rightField) {
	return @{ @"kind": kind ?: @"",
			  @"leftAlias": leftAlias ?: @"",
			  @"leftField": leftField ?: @"",
			  @"rightAlias": rightAlias ?: @"",
			  @"rightField": rightField ?: @"" };
}

static MADCLIEditingDiagnostic *MADCLIDiagnosticWithReason(NSString *code, NSString *reason,
														   NSString *message,
														   NSString *query, NSString *field,
														   MADQLSpan *span) {
	MADCLIEditingDiagnostic *diagnostic = [[MADCLIEditingDiagnostic alloc] init];
	diagnostic.code = code;
	diagnostic.reason = reason;
	diagnostic.message = message;
	diagnostic.queryName = query;
	diagnostic.fieldName = field;
	diagnostic.span = span;
	return diagnostic;
}

static MADCLIEditingDiagnostic *MADCLIDiagnostic(NSString *code, NSString *message,
												 NSString *query, NSString *field,
												 MADQLSpan *span) {
	return MADCLIDiagnosticWithReason(code, nil, message, query, field, span);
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
		// The MADQL 1 lexer reads integer tokens only; a decimal or other
		// numeric spelling must be emitted as a quoted literal so it reparses.
		expression = [[NSRegularExpression alloc] initWithPattern: @"^-?(?:0|[1-9][0-9]*)$" options: 0 error: NULL];
	});
	return [expression numberOfMatchesInString: value options: 0 range: NSMakeRange(0, value.length)] == 1;
}

/// A value that is safe to pass unquoted to every supported driver as a SQL
/// numeric literal when the stored predicate's left field is numeric.  The
/// document predicate stores only text and decides quoting from the left
/// field's type, so a value outside this grammar would become SQL syntax or a
/// column reference rather than a value.
static BOOL MADCLISafeNumericLiteral(NSString *value) {
	if (value.length == 0) return NO;
	static NSRegularExpression *expression;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		expression = [[NSRegularExpression alloc] initWithPattern: @"^[+-]?(?:[0-9]+(?:\\.[0-9]+)?|\\.[0-9]+)$" options: 0 error: NULL];
	});
	return [expression numberOfMatchesInString: value options: 0 range: NSMakeRange(0, value.length)] == 1;
}

static MADQueryValueKind MADCLIValueKindForDataType(MADDataType dataType) {
	return MADQueryValueKindForTypeName(NSStringFromMADDataType(dataType));
}

static BOOL MADCLIProfileTypeIsNumeric(MADDataType dataType) {
	MADQueryValueKind kind = MADCLIValueKindForDataType(dataType);
	return kind == MADQueryValueKindInteger || kind == MADQueryValueKindNumber;
}

static BOOL MADCLIProfileTypeIsBoolean(MADDataType dataType) {
	return MADCLIValueKindForDataType(dataType) == MADQueryValueKindBoolean;
}

static BOOL MADCLIProfileBooleanLiteral(NSString *literal, NSString **canonical) {
	if (![literal isKindOfClass: [NSString class]]) return NO;
	NSString *upper = literal.uppercaseString;
	if ([upper isEqualToString: @"TRUE"] || [upper isEqualToString: @"FALSE"]) {
		if (canonical != NULL) *canonical = upper;
		return YES;
	}
	if ([literal isEqualToString: @"0"] || [literal isEqualToString: @"1"]) {
		if (canonical != NULL) *canonical = literal;
		return YES;
	}
	return NO;
}

static BOOL MADCLIProfileLiteralIsRepresentable(MADDataType dataType, NSString *literal) {
	if (MADCLIProfileTypeIsNumeric(dataType)) return MADCLISafeNumericLiteral(literal);
	if (MADCLIProfileTypeIsBoolean(dataType)) return MADCLIProfileBooleanLiteral(literal, NULL);
	return YES;
}

static BOOL MADCLIValueKindIsNumeric(MADQueryValueKind kind) {
	return kind == MADQueryValueKindInteger || kind == MADQueryValueKindBoolean;
}

static BOOL MADCLIValueKindIsTextual(MADQueryValueKind kind) {
	return kind == MADQueryValueKindText || kind == MADQueryValueKindDate ||
		   kind == MADQueryValueKindTime || kind == MADQueryValueKindTimestamp;
}

/// Mirrors the standalone checker's local-comparison policy for composing
/// joins and field predicates.  Nil means comparable or unknown.
static NSString * _Nullable MADCLIComparisonMismatchReason(MADDataType leftType, MADDataType rightType) {
	MADQueryValueKind left = MADCLIValueKindForDataType(leftType);
	MADQueryValueKind right = MADCLIValueKindForDataType(rightType);
	if (left == MADQueryValueKindUnknown || right == MADQueryValueKindUnknown) return nil;
	if (left == MADQueryValueKindNumber || right == MADQueryValueKindNumber ||
		left == MADQueryValueKindBinary || right == MADQueryValueKindBinary) {
		return @"cannot compare an exact decimal or binary value locally without loss";
	}
	if (MADCLIValueKindIsNumeric(left) && MADCLIValueKindIsNumeric(right)) return nil;
	if (MADCLIValueKindIsTextual(left) && MADCLIValueKindIsTextual(right)) return nil;
	return @"compares incompatible operand types";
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

/// A source declaration is part of the stored query graph only when a leaf
/// reads it; duplicate, undeclared and unused declarations have no exact
/// document representation and are refused before any output exists.
static NSArray<MADCLIEditingDiagnostic *> *MADCLISourceDeclarationDiagnostics(MADQLProgram *program) {
	NSMutableArray<MADCLIEditingDiagnostic *> *diagnostics = [NSMutableArray array];
	NSMutableSet<NSString *> *declared = [NSMutableSet set];
	NSMutableSet<NSString *> *reportedDuplicates = [NSMutableSet set];
	for (MADQLSourceDeclaration *declaration in program.sources) {
		if ([declared containsObject: declaration.symbol]) {
			if (![reportedDuplicates containsObject: declaration.symbol]) {
				[diagnostics addObject: MADCLIDiagnostic(@"E_SYNTAX",
					[NSString stringWithFormat: @"The source '%@' is declared more than once.", declaration.symbol],
					nil, declaration.symbol, declaration.span)];
				[reportedDuplicates addObject: declaration.symbol];
			}
			continue;
		}
		[declared addObject: declaration.symbol];
	}
	NSMutableSet<NSString *> *used = [NSMutableSet set];
	for (MADQLQuery *query in program.queries) {
		if (query.sourceSymbol == nil) continue;
		[used addObject: query.sourceSymbol];
		if (![declared containsObject: query.sourceSymbol]) {
			[diagnostics addObject: MADCLIDiagnostic(@"E_BINDING",
				[NSString stringWithFormat: @"The query '%@' names the undeclared source '%@'.",
				 query.symbol, query.sourceSymbol],
				query.symbol, query.sourceSymbol, query.span)];
		}
	}
	NSMutableSet<NSString *> *reportedUnused = [NSMutableSet set];
	for (MADQLSourceDeclaration *declaration in program.sources) {
		if ([used containsObject: declaration.symbol] ||
			[reportedUnused containsObject: declaration.symbol]) continue;
		[reportedUnused addObject: declaration.symbol];
		[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
			[NSString stringWithFormat:
			 @"The source '%@' is declared but no query reads it; remove the declaration or add a query that uses it.",
			 declaration.symbol],
			nil, declaration.symbol, declaration.span)];
	}
	return diagnostics;
}

/// A stored composing query can address a child input only through the
/// child's output key, while its copied query field records just the
/// underlying schema field. Two outputs of a composing child that resolve to
/// the same schema field cannot be distinguished by a parent query.
static NSArray<MADCLIEditingDiagnostic *> *MADCLILineageDiagnostics(MADQLProgram *program,
																	NSArray<MADQLQuery *> *order) {
	NSMutableArray<MADCLIEditingDiagnostic *> *diagnostics = [NSMutableArray array];
	NSMutableDictionary<NSString *, NSDictionary<NSString *, NSString *> *> *lineageByQuery = [NSMutableDictionary dictionary];
	for (MADQLQuery *query in order) {
		NSMutableDictionary<NSString *, NSString *> *lineage = [NSMutableDictionary dictionary];
		if (query.sourceSymbol != nil) {
			MADQLInput *input = query.inputs.firstObject;
			for (MADQLOutput *output in query.outputs) {
				if (output.aggregate != MADQLAggregateFunctionNone) continue;
				lineage[MADCLIOutputKey(output)] = [NSString stringWithFormat: @"%@\x1f%@\x1f%@",
					query.sourceSymbol, input.name ?: @"", output.fieldName ?: @""];
			}
		} else {
			NSMutableDictionary<NSString *, MADQLInput *> *inputsByAlias = [NSMutableDictionary dictionary];
			for (MADQLInput *input in query.inputs) {
				if (inputsByAlias[input.alias] == nil) inputsByAlias[input.alias] = input;
			}
			for (MADQLOutput *output in query.outputs) {
				if (output.aggregate != MADQLAggregateFunctionNone) continue;
				MADQLInput *input = inputsByAlias[output.inputAlias];
				if (input == nil) continue;
				NSDictionary<NSString *, NSString *> *childLineage = lineageByQuery[input.name];
				NSString *origin = childLineage[output.fieldName];
				if (origin == nil) continue;
				lineage[MADCLIOutputKey(output)] = origin;
			}
		}
		lineageByQuery[query.symbol] = lineage;

		if (query.sourceSymbol == nil) {
			NSMutableSet<NSString *> *reportedChildren = [NSMutableSet set];
			for (MADQLInput *input in query.inputs) {
				NSDictionary<NSString *, NSString *> *childLineage = lineageByQuery[input.name];
				if (childLineage.count == 0) continue;
				NSMutableDictionary<NSString *, NSMutableArray<NSString *> *> *keysByOrigin = [NSMutableDictionary dictionary];
				for (NSString *key in childLineage) {
					NSString *origin = childLineage[key];
					NSMutableArray<NSString *> *keys = keysByOrigin[origin] ?: [NSMutableArray array];
					[keys addObject: key];
					keysByOrigin[origin] = keys;
				}
				NSMutableArray<NSString *> *ambiguous = [NSMutableArray array];
				for (NSArray<NSString *> *keys in keysByOrigin.allValues) {
					if (keys.count > 1) [ambiguous addObjectsFromArray: keys];
				}
				if (ambiguous.count == 0) continue;
				NSString *reportKey = [NSString stringWithFormat: @"%@\x1e%@", query.symbol, input.name];
				if ([reportedChildren containsObject: reportKey]) continue;
				[reportedChildren addObject: reportKey];
				NSMutableArray<NSString *> *quoted = [NSMutableArray array];
				for (NSString *key in [ambiguous sortedArrayUsingSelector: @selector(compare:)]) {
					[quoted addObject: [NSString stringWithFormat: @"'%@'", key]];
				}
				[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
					[NSString stringWithFormat:
					 @"The query '%@' reads '%@', whose outputs %@ share one stored schema field; a stored composing query cannot distinguish them.",
					 query.symbol, input.name, [quoted componentsJoinedByString: @", "]],
					query.symbol, input.name, input.span)];
			}
		}
	}
	return diagnostics;
}

#pragma mark - Validation

@implementation MADCLIEditingProfile

+ (nullable MADCLIEditingDiagnostic *)standaloneProgramDiagnosticForText:(NSString *)text {
	if (text.length == 0) return nil;
	NSData *data = [text dataUsingEncoding: NSUTF8StringEncoding];
	if (data.length == 0) return nil;
	const uint8_t *bytes = data.bytes;
	NSUInteger length = data.length;
	NSUInteger i = 0;
	if (length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) i = 3;
	for (;;) {
		BOOL skipped = NO;
		while (i < length && (bytes[i] == ' ' || bytes[i] == '\t' || bytes[i] == '\r' || bytes[i] == '\n')) {
			i++;
			skipped = YES;
		}
		if (i + 1 < length && bytes[i] == '-' && bytes[i + 1] == '-') {
			i += 2;
			while (i < length && bytes[i] != '\n' && bytes[i] != '\r') i++;
			skipped = YES;
			continue;
		}
		if (i + 1 < length && bytes[i] == '/' && bytes[i + 1] == '*') {
			i += 2;
			while (i + 1 < length && !(bytes[i] == '*' && bytes[i + 1] == '/')) i++;
			i = (i + 1 < length) ? i + 2 : length;
			skipped = YES;
			continue;
		}
		if (!skipped) break;
	}
	NSUInteger start = i;
	while (i < length) {
		uint8_t b = bytes[i];
		if ((b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z') ||
			(b >= '0' && b <= '9') || b == '_') i++;
		else break;
	}
	if (i == start) {
		if (i < length && bytes[i] == '(') {
			return MADCLIDiagnosticWithReason(@"E_UNREPRESENTABLE", @"document_capability",
				@"The shared document store cannot yet preserve MADQL relational definitions exactly; save/apply is unavailable for standalone MADQL programs.",
				nil, nil, [MADQLSpan spanWithStartByte: start endByte: start + 1]);
		}
		return nil;
	}
	NSString *word = [[NSString alloc] initWithBytes: bytes + start length: i - start encoding: NSASCIIStringEncoding];
	NSString *upper = word.uppercaseString;
	if (![upper isEqualToString: @"SELECT"] &&
		![upper isEqualToString: @"WITH"] &&
		![upper isEqualToString: @"PARAMETER"]) return nil;
	return MADCLIDiagnosticWithReason(@"E_UNREPRESENTABLE", @"document_capability",
		@"The shared document store cannot yet preserve MADQL relational definitions exactly; save/apply is unavailable for standalone MADQL programs.",
		nil, nil, [MADQLSpan spanWithStartByte: start endByte: i]);
}

+ (NSArray<MADCLIEditingDiagnostic *> *)schemaIndependentDiagnosticsForProgram:(MADQLProgram *)program {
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
	NSArray<MADCLIEditingDiagnostic *> *sourceDiagnostics = MADCLISourceDeclarationDiagnostics(program);
	if (sourceDiagnostics.count > 0) {
		[diagnostics addObjectsFromArray: sourceDiagnostics];
		return diagnostics;
	}
	NSArray<MADQLQuery *> *order = MADCLIQueryOrder(program, diagnostics);
	if (order == nil) return diagnostics;

	NSMutableDictionary<NSString *, MADQLQuery *> *bySymbol = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, NSSet<NSString *> *> *declaredOutputKeys = [NSMutableDictionary dictionary];
	for (MADQLQuery *query in program.queries) {
		bySymbol[query.symbol] = query;
		NSMutableSet<NSString *> *keys = [NSMutableSet set];
		for (MADQLOutput *output in query.outputs) [keys addObject: MADCLIOutputKey(output)];
		declaredOutputKeys[query.symbol] = keys;
	}

	for (MADQLQuery *query in program.queries) {
		if (query.sourceSymbol != nil) {
			if (query.inputs.count != 1 || query.joins.count != 0) {
				[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
					[NSString stringWithFormat:
					 @"The query '%@' reads %lu tables; a portable leaf reads exactly one table. Split it into one query per table and join them in a composing query.",
					 query.symbol, (unsigned long)query.inputs.count],
					query.symbol, nil, query.span)];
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
			MADQLInput *input = query.inputs.firstObject;
			NSMutableSet<NSString *> *projected = [NSMutableSet set];
			NSMutableSet<NSString *> *keys = [NSMutableSet set];
			for (MADQLOutput *output in query.outputs) {
				if (output.aggregate != MADQLAggregateFunctionNone) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat:
						 @"The aggregate output '%@' cannot be stored in a query; a document computes aggregates with aggregate layout elements. Project the underlying field and add an aggregate element.",
						 MADCLIOutputKey(output)],
						query.symbol, output.fieldName, output.span)];
					continue;
				}
				if (input != nil && ![output.inputAlias isEqualToString: input.alias]) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_BINDING",
						[NSString stringWithFormat: @"The output '%@' reads '%@', but the query's only input is '%@'.",
						 MADCLIOutputKey(output), output.inputAlias, input.alias],
						query.symbol, output.fieldName, output.span)];
				}
				if (output.explicitKey.length > 0 && ![output.explicitKey isEqualToString: output.fieldName]) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat:
						 @"The leaf output '%@' renames '%@'; a portable leaf exposes its field names. Save a composing query with an explicit AS projection instead.",
						 MADCLIOutputKey(output), output.fieldName],
						query.symbol, output.fieldName, output.span)];
				}
				if ([projected containsObject: output.fieldName]) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat: @"The field '%@' is selected more than once; a stored leaf projects each field once.",
						 output.fieldName],
						query.symbol, output.fieldName, output.span)];
				}
				[projected addObject: output.fieldName];
				NSString *key = MADCLIOutputKey(output);
				if ([keys containsObject: key]) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_SYNTAX",
						[NSString stringWithFormat: @"The output key '%@' is repeated.", key],
						query.symbol, key, output.span)];
				}
				[keys addObject: key];
			}
			if (input != nil) {
				[self validatePredicates: query.predicates
							 knownFields: ^BOOL(NSString *alias, NSString *field) {
					return [alias isEqualToString: input.alias];
				}
						   fieldDataType: nil
							 diagnostics: diagnostics];
				for (MADQLOrdering *ordering in query.orderings) {
					if (![ordering.inputAlias isEqualToString: input.alias]) {
						[diagnostics addObject: MADCLIDiagnostic(@"E_BINDING",
							[NSString stringWithFormat: @"The ordering '%@.%@' does not name a captured field.",
							 ordering.inputAlias, ordering.fieldName],
							query.symbol, ordering.fieldName, ordering.span)];
					}
				}
			}
		} else {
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
			NSMutableSet<NSString *> *inputNames = [NSMutableSet set];
			NSMutableDictionary<NSString *, MADQLQuery *> *inputs = [NSMutableDictionary dictionary];
			NSMutableDictionary<NSString *, NSSet<NSString *> *> *inputOutputKeys = [NSMutableDictionary dictionary];
			for (MADQLInput *input in query.inputs) {
				if ([aliases containsObject: input.alias]) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat: @"The input alias '%@' is repeated; a document query cannot self-join the same input.",
						 input.alias],
						query.symbol, input.alias, input.span)];
					continue;
				}
				[aliases addObject: input.alias];
				if ([inputNames containsObject: input.name]) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat:
						 @"The query '%@' reads '%@' more than once; a stored composing query cannot self-join the same input.",
						 query.symbol, input.name],
						query.symbol, input.name, input.span)];
				} else {
					[inputNames addObject: input.name];
				}
				MADQLQuery *child = bySymbol[input.name];
				if (child == nil) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_BINDING",
						[NSString stringWithFormat: @"The input '%@' is not a query declared before this one.", input.name],
						query.symbol, input.name, input.span)];
					continue;
				}
				inputs[input.alias] = child;
				inputOutputKeys[input.alias] = declaredOutputKeys[input.name] ?: [NSSet set];
			}
			NSMutableSet<NSString *> *outputKeys = [NSMutableSet set];
			NSMutableSet<NSString *> *inputBindings = [NSMutableSet set];
			for (MADQLOutput *output in query.outputs) {
				if (output.aggregate != MADQLAggregateFunctionNone) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat:
						 @"The aggregate output '%@' cannot be stored in a query; add an aggregate layout element instead.",
						 MADCLIOutputKey(output)],
						query.symbol, output.fieldName, output.span)];
					continue;
				}
				MADQLQuery *child = inputs[output.inputAlias];
				if (child == nil) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_BINDING",
						[NSString stringWithFormat: @"The output '%@' reads an unknown input alias '%@'.",
						 MADCLIOutputKey(output), output.inputAlias],
						query.symbol, output.fieldName, output.span)];
					continue;
				}
				if (![inputOutputKeys[output.inputAlias] containsObject: output.fieldName]) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_BINDING",
						[NSString stringWithFormat: @"The query '%@' does not output '%@'; a composing query can only read another query's outputs.",
						 child.symbol, output.fieldName],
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
				NSString *bindingKey = MADCLIInputFieldKey(output.inputAlias, output.fieldName);
				if ([inputBindings containsObject: bindingKey]) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat:
						 @"The output '%@' reads '%@.%@' more than once; a stored composing query has one output field per input field.",
						 key, output.inputAlias, output.fieldName],
						query.symbol, output.fieldName, output.span)];
				}
				[inputBindings addObject: bindingKey];
			}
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
			NSMutableSet<NSString *> *seenAliases = [NSMutableSet set];
			if (query.inputs.count > 0) [seenAliases addObject: query.inputs.firstObject.alias];
			for (NSUInteger index = 0; index < query.joins.count; index++) {
				MADQLJoin *join = query.joins[index];
				NSString *expectedAlias = index + 1 < query.inputs.count ? query.inputs[index + 1].alias : nil;
				NSString *leftAlias = nil, *leftField = nil, *rightAlias = nil, *rightField = nil;
				if (!MADCLIJoinOrientation(join, expectedAlias, &leftAlias, &leftField, &rightAlias, &rightField)) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat:
						 @"The join '%@.%@ = %@.%@' in '%@' must connect the joined input to one earlier input.",
						 join.leftAlias, join.leftField, join.rightAlias, join.rightField, query.symbol],
						query.symbol, join.leftField, join.span)];
					if (expectedAlias != nil) [seenAliases addObject: expectedAlias];
					continue;
				}
				MADQLInput *leftInput = nil, *rightInput = nil;
				for (MADQLInput *candidate in query.inputs) {
					if ([candidate.alias isEqualToString: leftAlias]) leftInput = candidate;
					if ([candidate.alias isEqualToString: rightAlias]) rightInput = candidate;
				}
				if (leftInput == nil || rightInput == nil ||
					![inputOutputKeys[leftAlias] containsObject: leftField] ||
					![inputOutputKeys[rightAlias] containsObject: rightField]) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_BINDING",
						[NSString stringWithFormat: @"The join '%@.%@ = %@.%@' does not name two input outputs.",
						 join.leftAlias, join.leftField, join.rightAlias, join.rightField],
						query.symbol, join.leftField, join.span)];
				} else if (![seenAliases containsObject: leftAlias]) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat: @"The join in '%@' reads '%@' before that input is joined.",
						 query.symbol, leftAlias],
						query.symbol, leftAlias, join.span)];
				}
				if (expectedAlias != nil) [seenAliases addObject: expectedAlias];
			}
			[self validatePredicates: query.predicates
						 knownFields: ^BOOL(NSString *alias, NSString *field) {
				NSSet<NSString *> *keys = inputOutputKeys[alias];
				return keys != nil && [keys containsObject: field];
			}
					   fieldDataType: nil
						 diagnostics: diagnostics];
			for (MADQLOrdering *ordering in query.orderings) {
				if (![inputOutputKeys[ordering.inputAlias] containsObject: ordering.fieldName]) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_BINDING",
						[NSString stringWithFormat: @"The ordering '%@.%@' does not name an input output.",
						 ordering.inputAlias, ordering.fieldName],
						query.symbol, ordering.fieldName, ordering.span)];
				}
			}
		}
	}

	if (diagnostics.count == 0) {
		[diagnostics addObjectsFromArray: MADCLILineageDiagnostics(program, order)];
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

+ (NSArray<MADCLIEditingDiagnostic *> *)diagnosticsForProgram:(MADQLProgram *)program
													 sources:(NSDictionary<NSString *,MADQLSourceDescriptor *> *)sources
													 schemas:(nullable NSDictionary<NSString *,MADCLISourceSnapshot *> *)schemas {
	NSMutableArray<MADCLIEditingDiagnostic *> *diagnostics = [NSMutableArray array];
	schemas = schemas ?: @{};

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
	NSArray<MADCLIEditingDiagnostic *> *sourceDiagnostics = MADCLISourceDeclarationDiagnostics(program);
	if (sourceDiagnostics.count > 0) {
		[diagnostics addObjectsFromArray: sourceDiagnostics];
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
				if (output.explicitKey.length > 0 && ![output.explicitKey isEqualToString: field.name]) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat:
						 @"The leaf output '%@' renames '%@'; a portable leaf exposes its field names. Save a composing query with an explicit AS projection instead.",
						 MADCLIOutputKey(output), field.name],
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
					   fieldDataType: ^NSNumber * _Nullable(NSString *alias, NSString *field) {
				if (![alias isEqualToString: input.alias]) return nil;
				MADCLISnapshotField *snapshotField = [table fieldNamed: field];
				return snapshotField != nil ? @(snapshotField.dataType) : nil;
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
			NSMutableSet<NSString *> *inputNames = [NSMutableSet set];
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
				if ([inputNames containsObject: input.name]) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat:
						 @"The query '%@' reads '%@' more than once; a stored composing query cannot self-join the same input.",
						 query.symbol, input.name],
						query.symbol, input.name, input.span)];
				} else {
					[inputNames addObject: input.name];
				}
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
			NSMutableSet<NSString *> *inputBindings = [NSMutableSet set];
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
				NSString *bindingKey = MADCLIInputFieldKey(output.inputAlias, output.fieldName);
				if ([inputBindings containsObject: bindingKey]) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat:
						 @"The output '%@' reads '%@.%@' more than once; a stored composing query has one output field per input field.",
						 key, output.inputAlias, output.fieldName],
						query.symbol, output.fieldName, output.span)];
				}
				[inputBindings addObject: bindingKey];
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
			NSMutableSet<NSString *> *seenJoinAliases = [NSMutableSet set];
			if (query.inputs.count > 0) [seenJoinAliases addObject: query.inputs.firstObject.alias];
			for (NSUInteger joinIndex = 0; joinIndex < query.joins.count; joinIndex++) {
				MADQLJoin *join = query.joins[joinIndex];
				NSString *expectedAlias = joinIndex + 1 < query.inputs.count ? query.inputs[joinIndex + 1].alias : nil;
				NSString *leftAlias = nil, *leftField = nil, *rightAlias = nil, *rightField = nil;
				if (!MADCLIJoinOrientation(join, expectedAlias, &leftAlias, &leftField, &rightAlias, &rightField)) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat:
						 @"The join '%@.%@ = %@.%@' in '%@' must connect the joined input to one earlier input.",
						 join.leftAlias, join.leftField, join.rightAlias, join.rightField, query.symbol],
						query.symbol, join.leftField, join.span)];
					if (expectedAlias != nil) [seenJoinAliases addObject: expectedAlias];
					continue;
				}
				MADCLIEditingPlan *left = inputs[leftAlias];
				MADCLIEditingPlan *right = inputs[rightAlias];
				BOOL joinFieldsKnown = left != nil && right != nil &&
					[left.outputKeys containsObject: leftField] &&
					[right.outputKeys containsObject: rightField];
				if (left == nil || right == nil ||
					![left.outputKeys containsObject: leftField] ||
					![right.outputKeys containsObject: rightField]) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_BINDING",
						[NSString stringWithFormat: @"The join '%@.%@ = %@.%@' does not name two input outputs.",
						 join.leftAlias, join.leftField, join.rightAlias, join.rightField],
						query.symbol, join.leftField, join.span)];
				} else if (![seenJoinAliases containsObject: leftAlias]) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat: @"The join in '%@' reads '%@' before that input is joined.",
						 query.symbol, leftAlias],
						query.symbol, leftAlias, join.span)];
				}
				if (joinFieldsKnown) {
					NSNumber *leftType = left.typeByOutputKey[leftField];
					NSNumber *rightType = right.typeByOutputKey[rightField];
					if (leftType != nil && rightType != nil) {
						NSString *reason = MADCLIComparisonMismatchReason((MADDataType)leftType.integerValue,
							(MADDataType)rightType.integerValue);
						if (reason != nil) {
							[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
								[NSString stringWithFormat: @"The join '%@.%@ = %@.%@' in '%@' %@.",
								 join.leftAlias, join.leftField, join.rightAlias, join.rightField,
								 query.symbol, reason],
								query.symbol, join.leftField, join.span)];
						}
					}
				}
				if (expectedAlias != nil) [seenJoinAliases addObject: expectedAlias];
			}
			[self validatePredicates: query.predicates
						 knownFields: ^BOOL(NSString *alias, NSString *field) {
				MADCLIEditingPlan *child = inputs[alias];
				return child != nil && [child.outputKeys containsObject: field];
			}
					   fieldDataType: ^NSNumber * _Nullable(NSString *alias, NSString *field) {
				MADCLIEditingPlan *child = inputs[alias];
				return child != nil ? child.typeByOutputKey[field] : nil;
			}
							diagnostics: diagnostics];
			for (MADQLPredicate *predicate in query.predicates) {
				if (predicate.rightAlias == nil) continue;
				MADCLIEditingPlan *left = inputs[predicate.leftAlias];
				MADCLIEditingPlan *right = inputs[predicate.rightAlias];
				if (left == nil || right == nil ||
					![left.outputKeys containsObject: predicate.leftField] ||
					![right.outputKeys containsObject: predicate.rightField]) continue;
				NSNumber *leftType = left.typeByOutputKey[predicate.leftField];
				NSNumber *rightType = right.typeByOutputKey[predicate.rightField];
				if (leftType == nil || rightType == nil) continue;
				NSString *reason = MADCLIComparisonMismatchReason((MADDataType)leftType.integerValue,
					(MADDataType)rightType.integerValue);
				if (reason != nil) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat: @"The predicate '%@.%@ %@ %@.%@' in '%@' %@.",
						 predicate.leftAlias, predicate.leftField,
						 MADQLStringForPredicateOperator(predicate.predicateOperator),
						 predicate.rightAlias, predicate.rightField, query.symbol, reason],
						query.symbol, predicate.leftField, predicate.span)];
				}
			}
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

	if (diagnostics.count == 0) {
		[diagnostics addObjectsFromArray: MADCLILineageDiagnostics(program, order)];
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
			 fieldDataType:(NSNumber * _Nullable (^ _Nullable)(NSString *alias, NSString *field))fieldDataType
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
		if (predicate.rightAlias == nil) {
			NSString *literal = predicate.literalValue ?: @"";
			if ([literal containsString: @"\\"]) {
				[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
					@"A string literal containing a backslash cannot be stored safely in a portable predicate; use a parameter-free value without backslashes or move the filter to a view.",
					nil, predicate.leftField, predicate.span)];
				continue;
			}
			NSNumber *dataTypeNumber = fieldDataType != nil ? fieldDataType(predicate.leftAlias, predicate.leftField) : nil;
			if (dataTypeNumber != nil) {
				MADDataType dataType = (MADDataType)dataTypeNumber.integerValue;
				if (!MADCLIProfileLiteralIsRepresentable(dataType, literal)) {
					[diagnostics addObject: MADCLIDiagnostic(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat:
						 @"The predicate value for numeric field '%@.%@' is not a numeric literal; a portable predicate cannot quote a value for a numeric field.",
						 predicate.leftAlias, predicate.leftField],
						nil, predicate.leftField, predicate.span)];
				}
			}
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
	schemas = schemas ?: @{};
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
			@"reason": first.reason ?: @"not_representable",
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
	if (document == nil) {
		[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
		return nil;
	}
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
		[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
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
				for (MADQLOutput *childOutput in child.programQuery.outputs) {
					NSString *childKey = MADCLIOutputKey(childOutput);
					RptqQueryField *childField = child.fieldsByOutputKey[childKey];
					if (childField == nil) continue;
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

		for (NSUInteger joinIndex = 0; joinIndex < programQuery.joins.count; joinIndex++) {
			MADQLJoin *join = programQuery.joins[joinIndex];
			NSString *expectedAlias = joinIndex + 1 < programQuery.inputs.count
				? programQuery.inputs[joinIndex + 1].alias : nil;
			NSString *leftAlias = nil, *leftField = nil, *rightAlias = nil, *rightField = nil;
			if (!MADCLIJoinOrientation(join, expectedAlias, &leftAlias, &leftField, &rightAlias, &rightField)) {
				continue;
			}
			RptqQueryField *left = byInputField[MADCLIInputFieldKey(leftAlias, leftField)];
			RptqQueryField *right = byInputField[MADCLIInputFieldKey(rightAlias, rightField)];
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
		for (MADQLQuery *programQuery in order) {
			MADCLIEditingPlan *plan = plans[programQuery.symbol];
			if (plan.query != model.rootQuery) {
				[RptqDocumentSection createStructuralSectionsForQuery: plan.query managedObjectContext: context];
			}
		}
	}
	if (model.rootQuery != nil) {
		NSError *graphError = nil;
		if (![model validateCompositionGraphWithError: &graphError]) {
			[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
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
		[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
		if (error) *error = layoutError;
		return nil;
	}

	if (![document writeToURL: temporaryURL reproducible: NO error: error]) {
		[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
		return nil;
	}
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
		dataField.tableID = MADCLIStoredTableAlias(field.inQueryTable);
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
	NSMutableDictionary<NSNumber *, NSString *> *querySymbols = [NSMutableDictionary dictionary];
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

	NSUInteger leafCount = 0;
	for (RptqQuery *query in queries) {
		if (!query.isComposing) leafCount++;
	}
	BOOL rootlessSingleLeaf = model.rootQuery == nil && leafCount == 1;
	NSMutableSet<NSString *> *usedSources = [NSMutableSet set];
	NSMutableDictionary<NSNumber *, NSString *> *sourceByQuery = [NSMutableDictionary dictionary];
	for (RptqQuery *query in queries) {
		if (query.isComposing) continue;
		NSString *source = rootlessSingleLeaf
			? documentName
			: (query.name.length > 0 ? query.name : documentName);
		if (source.length == 0) {
			source = [NSString stringWithFormat: @"source%lld", (long long)query.identifier];
		}
		if ([usedSources containsObject: source]) {
			if (error) *error = MADCLIAuthoringError(@"E_BINDING",
				[NSString stringWithFormat: @"The document names more than one source '%@'.", source], @"emit");
			return nil;
		}
		[usedSources addObject: source];
		sourceByQuery[@(query.identifier)] = source;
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
		NSError *queryError = nil;
		if (![self validateQueryForEmission: query symbol: symbol error: &queryError]) {
			if (error) *error = queryError;
			return nil;
		}
		if (query.isComposing) {
			NSMutableArray<RptqQueryTable *> *tables = [query.hasQueryTables.allObjects mutableCopy];
			[tables sortUsingComparator: ^NSComparisonResult(RptqQueryTable *a, RptqQueryTable *b) {
				NSComparisonResult byDrop = [@(a.dropIndex) compare: @(b.dropIndex)];
				return byDrop != NSOrderedSame ? byDrop : [@(a.identifier) compare: @(b.identifier)];
			}];
			if (tables.count == 0) {
				if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
					[NSString stringWithFormat: @"The composing query '%@' has no input.", symbol], @"emit");
				return nil;
			}
			NSString *(^aliasForTable)(RptqQueryTable *) = ^NSString *(RptqQueryTable *queryTable) {
				NSString *child = querySymbols[@(queryTable.upstreamQuery.identifier)];
				return MADCLIQueryTableAlias(queryTable, child ?: @"");
			};
			for (RptqQueryTable *table in tables) {
				NSString *childSymbol = table.upstreamQuery != nil
					? querySymbols[@(table.upstreamQuery.identifier)] : nil;
				if (childSymbol.length == 0) {
					if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat: @"The composing query '%@' reads an input that is not a stored query.", symbol],
						@"emit");
					return nil;
				}
				for (RptqQueryField *field in table.hasQueryFields) {
					if ([self outputKeyForField: field].length == 0) {
						if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
							[NSString stringWithFormat:
							 @"The composing query '%@' cannot distinguish which child output feeds '%@'; the stored query has ambiguous field lineage.",
							 symbol, table.alias.length > 0 ? table.alias : (table.upstreamQuery.name ?: field.databaseSchemaField.name)],
							@"emit");
						return nil;
					}
				}
			}
			// Outputs.
			NSMutableArray<RptqQueryField *> *outputs = [NSMutableArray array];
			for (RptqQueryTable *table in tables) {
				for (RptqQueryField *field in table.hasQueryFields) {
					if (field.outputKey.length > 0) [outputs addObject: field];
				}
			}
			[outputs sortUsingComparator: ^NSComparisonResult(RptqQueryField *a, RptqQueryField *b) {
				NSComparisonResult byIndex = [@(a.outputIndex) compare: @(b.outputIndex)];
				return byIndex != NSOrderedSame ? byIndex : [@(a.identifier) compare: @(b.identifier)];
			}];
			if (outputs.count == 0) {
				if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
					[NSString stringWithFormat: @"The composing query '%@' has no outputs.", symbol], @"emit");
				return nil;
			}
			NSMutableArray<NSString *> *projections = [NSMutableArray array];
			for (RptqQueryField *field in outputs) {
				NSString *alias = aliasForTable(field.inQueryTable);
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
			if (firstChild.length == 0) {
				if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
					[NSString stringWithFormat: @"The composing query '%@' reads an unnamed child.", symbol], @"emit");
				return nil;
			}
			NSString *firstAlias = MADCLIQueryTableAlias(first, firstChild);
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
					BOOL newTableIsRightEndpoint = YES;
					if ([joinedTables containsObject: @(left.identifier)] &&
						![joinedTables containsObject: @(right.identifier)]) {
						newTable = right;
						newTableIsRightEndpoint = YES;
					} else if ([joinedTables containsObject: @(right.identifier)] &&
							 ![joinedTables containsObject: @(left.identifier)]) {
						newTable = left;
						newTableIsRightEndpoint = NO;
					}
					if (newTable == nil) continue;
					MADQLJoinKind storedKind = MADQLJoinKindInner;
					if (!MADCLIJoinKindForLinkType(link.type, &storedKind)) {
						if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
							[NSString stringWithFormat: @"The query '%@' uses a join kind the editing profile cannot express.", symbol], @"emit");
						return nil;
					}
					NSString *child = querySymbols[@(newTable.upstreamQuery.identifier)];
					if (child.length == 0) {
						if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
							[NSString stringWithFormat: @"The composing query '%@' reads an unnamed child.", symbol], @"emit");
						return nil;
					}
					NSString *newAlias = MADCLIQueryTableAlias(newTable, child);
					RptqQueryField *existingField = newTableIsRightEndpoint ? link.hasLeftField : link.hasRightField;
					RptqQueryField *newField = newTableIsRightEndpoint ? link.hasRightField : link.hasLeftField;
					RptqQueryTable *existingTable = existingField.inQueryTable;
					NSString *existingChild = querySymbols[@(existingTable.upstreamQuery.identifier)];
					NSString *existingAlias = MADCLIQueryTableAlias(existingTable, existingChild ?: @"");
					NSString *existingKey = [self outputKeyForField: existingField];
					NSString *newKey = [self outputKeyForField: newField];
					MADQLJoinKind kind = newTableIsRightEndpoint ? storedKind : MADCLIFlipJoinKind(storedKind);
					[fromParts addObject: [NSString stringWithFormat: @"%@ %@ AS %@ ON %@.%@ = %@.%@",
										  MADCLIJoinKeyword(kind), MADCLIMADQLIdentifier(child),
										  MADCLIMADQLIdentifier(newAlias),
										  MADCLIMADQLIdentifier(existingAlias), MADCLIMADQLIdentifier(existingKey),
										  MADCLIMADQLIdentifier(newAlias), MADCLIMADQLIdentifier(newKey)]];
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
			}
										 aliasForTable: aliasForTable];
			if (where.length > 0) [line appendString: where];
			NSString *order = [self orderClauseForQuery: query
										   aliasForKey: ^NSString *(RptqQueryField *field) {
				return [self outputKeyForField: field];
			}
										 aliasForTable: aliasForTable];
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
			RptqDatabaseSchemaTable *schemaTable = table.databaseSchemaTable;
			NSArray<RptqDatabaseSchemaField *> *schemaFields = [schemaTable.hasFields.array sortedArrayUsingComparator:
				^NSComparisonResult(RptqDatabaseSchemaField *a, RptqDatabaseSchemaField *b) {
				NSComparisonResult ordered = [a.name compare: b.name];
				return ordered != NSOrderedSame ? ordered : [@(a.identifier) compare: @(b.identifier)];
			}];
			BOOL fieldsMatchSchema = schemaTable != nil && schemaFields.count == fields.count;
			for (NSUInteger index = 0; fieldsMatchSchema && index < fields.count; index++) {
				RptqQueryField *field = fields[index];
				RptqDatabaseSchemaField *schemaField = schemaFields[index];
				if (field.databaseSchemaField == nil ||
					![field.databaseSchemaField.name isEqualToString: schemaField.name]) {
					fieldsMatchSchema = NO;
				}
			}
			if (!fieldsMatchSchema) {
				if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
					[NSString stringWithFormat:
					 @"The leaf query '%@' does not project every captured field of '%@' exactly once; a portable leaf exposes all fields.",
					 symbol, schemaTable.name ?: @"table"], @"emit");
				return nil;
			}
			NSString *source = sourceByQuery[@(query.identifier)];
			NSString *tableName = table.databaseSchemaTable.name;
			NSString *alias = MADCLIQueryTableAlias(table, tableName ?: @"");
			NSString *(^aliasForTable)(RptqQueryTable *) = ^NSString *(RptqQueryTable *queryTable) {
				return MADCLIQueryTableAlias(queryTable, tableName ?: @"");
			};
			NSMutableArray<NSString *> *projections = [NSMutableArray array];
			for (RptqQueryField *field in fields) {
				NSString *name = field.databaseSchemaField.name;
				NSString *key = field.outputKey.length > 0 ? field.outputKey : name;
				if (field.outputKey.length > 0 && ![field.outputKey isEqualToString: name]) {
					if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat:
						 @"The leaf query '%@' renames field '%@' to '%@'; a portable leaf exposes its field names.",
						 symbol, name ?: @"", field.outputKey],
						@"emit");
					return nil;
				}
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
			} aliasForTable: aliasForTable];
			if (where.length > 0) [line appendString: where];
			NSString *order = [self orderClauseForQuery: query aliasForKey: ^NSString *(RptqQueryField *field) {
				return field.databaseSchemaField.name;
			} aliasForTable: aliasForTable];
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
	NSArray<MADCLIEditingDiagnostic *> *profileDiagnostics = check.program != nil
		? [MADCLIEditingProfile schemaIndependentDiagnosticsForProgram: check.program] : @[];
	if (profileDiagnostics.count > 0) {
		MADCLIEditingDiagnostic *first = profileDiagnostics.firstObject;
		if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
			[NSString stringWithFormat: @"The document cannot be represented in the editing profile: %@",
			 first.message ?: @"unsupported shape."], @"emit");
		return nil;
	}
	return text;
}

/// The child output key a composing query field reads.  Nil when a composing
/// child has two public outputs sharing the same schema field lineage; the
/// document model cannot distinguish them, so callers must refuse rather than
/// rename one silently.
+ (nullable NSString *)outputKeyForField:(RptqQueryField *)field {
	RptqQuery *child = field.inQueryTable.upstreamQuery;
	if (child != nil) {
		NSMutableSet<NSString *> *keys = [NSMutableSet set];
		for (RptqQueryTable *table in child.hasQueryTables) {
			for (RptqQueryField *candidate in table.hasQueryFields) {
				if (child.isComposing && candidate.outputKey.length == 0) continue;
				if (candidate.databaseSchemaField.identifier == field.databaseSchemaField.identifier) {
					NSString *key = child.isComposing
						? (candidate.outputKey ?: candidate.databaseSchemaField.name)
						: candidate.databaseSchemaField.name;
					if (key.length > 0) [keys addObject: key];
				}
			}
		}
		if (keys.count == 1) return keys.anyObject;
		if (keys.count > 1) return nil;
	}
	return field.databaseSchemaField.name ?: field.outputKey;
}

/// Refuses stored query shapes the editing profile cannot emit exactly before
/// any text is produced: a left-hand literal predicate, a predicate without a
/// right operand, an unsupported operator, a sort without a field, or a
/// predicate/sort/link field from outside the query.
+ (BOOL)validateQueryForEmission:(RptqQuery *)query
						  symbol:(NSString *)symbol
						   error:(NSError **)error {
	NSMutableSet<NSNumber *> *tableIDs = [NSMutableSet set];
	for (RptqQueryTable *table in query.hasQueryTables) {
		[tableIDs addObject: @(table.identifier)];
	}
	RptqQuerySort *sort = query.hasQuerySort;
	if (sort != nil) {
		if (sort.hasField == nil) {
			if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
				[NSString stringWithFormat: @"The query '%@' has a sort without a field.", symbol], @"emit");
			return NO;
		}
		if (![tableIDs containsObject: @(sort.hasField.inQueryTable.identifier)]) {
			if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
				[NSString stringWithFormat: @"The query '%@' sorts by a field that is not in this query.", symbol], @"emit");
			return NO;
		}
	}
	for (RptqQueryPredicate *predicate in query.hasQueryPredicate) {
		RptqQueryField *left = predicate.hasLeftField;
		if (left == nil) {
			if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
				[NSString stringWithFormat:
				 @"The query '%@' has a predicate with a value on the left; the editing profile requires a field on the left.",
				 symbol], @"emit");
			return NO;
		}
		if (![tableIDs containsObject: @(left.inQueryTable.identifier)]) {
			if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
				[NSString stringWithFormat: @"The query '%@' has a predicate field that is not in this query.", symbol], @"emit");
			return NO;
		}
		if (predicate.comparson < MADPredicateOperatorEqual ||
			predicate.comparson > MADPredicateOperatorLessThanOrEqualTo) {
			if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
				[NSString stringWithFormat: @"The query '%@' has an unsupported predicate operator.", symbol], @"emit");
			return NO;
		}
		if (predicate.hasRightField != nil) {
			if (![tableIDs containsObject: @(predicate.hasRightField.inQueryTable.identifier)]) {
				if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
					[NSString stringWithFormat: @"The query '%@' has a predicate field that is not in this query.", symbol], @"emit");
				return NO;
			}
		} else if (predicate.rightFieldID == nil) {
			if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
				[NSString stringWithFormat: @"The query '%@' has a predicate without a right operand.", symbol], @"emit");
			return NO;
		} else {
			NSString *literal = predicate.rightFieldID;
			if ([literal containsString: @"\\"]) {
				if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
					@"A string literal containing a backslash cannot be stored safely in a portable predicate; the editing profile cannot emit it exactly.", @"emit");
				return NO;
			}
			if (left.databaseSchemaField != nil &&
				!MADCLIProfileLiteralIsRepresentable(left.databaseSchemaField.dataType, literal)) {
				if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
					[NSString stringWithFormat:
					 @"The query '%@' compares numeric field '%@' to a value that is not a numeric literal; the stored predicate cannot quote it safely.",
					 symbol, left.databaseSchemaField.name ?: @"field"], @"emit");
				return NO;
			}
		}
	}
	for (RptqQueryLinks *link in query.hasQueryLinks) {
		if (link.hasLeftField == nil || link.hasRightField == nil) {
			if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
				[NSString stringWithFormat: @"The query '%@' has a link without both fields.", symbol], @"emit");
			return NO;
		}
		if (![tableIDs containsObject: @(link.hasLeftField.inQueryTable.identifier)] ||
			![tableIDs containsObject: @(link.hasRightField.inQueryTable.identifier)]) {
			if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
				[NSString stringWithFormat: @"The query '%@' has a link field that is not in this query.", symbol], @"emit");
			return NO;
		}
		if (query.isComposing && link.hasLeftField.databaseSchemaField != nil &&
			link.hasRightField.databaseSchemaField != nil) {
			NSString *reason = MADCLIComparisonMismatchReason(
				link.hasLeftField.databaseSchemaField.dataType,
				link.hasRightField.databaseSchemaField.dataType);
			if (reason != nil) {
				if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
					[NSString stringWithFormat: @"The query '%@' has a join that %@.", symbol, reason], @"emit");
				return NO;
			}
		}
	}
	if (query.isComposing) {
		for (RptqQueryPredicate *predicate in query.hasQueryPredicate) {
			if (predicate.hasLeftField == nil || predicate.hasRightField == nil) continue;
			if (predicate.hasLeftField.databaseSchemaField == nil ||
				predicate.hasRightField.databaseSchemaField == nil) continue;
			NSString *reason = MADCLIComparisonMismatchReason(
				predicate.hasLeftField.databaseSchemaField.dataType,
				predicate.hasRightField.databaseSchemaField.dataType);
			if (reason != nil) {
				if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
					[NSString stringWithFormat: @"The query '%@' has a predicate that %@.", symbol, reason], @"emit");
				return NO;
			}
		}
	}
	return YES;
}

+ (NSString *)whereClauseForQuery:(RptqQuery *)query
					  aliasForKey:(NSString * (^)(RptqQueryField *field))aliasForKey
				   aliasForTable:(NSString * (^)(RptqQueryTable *table))aliasForTable {
	if (query.hasQueryPredicate.count == 0) return @"";
	NSMutableArray<NSString *> *terms = [NSMutableArray array];
	NSArray<RptqQueryPredicate *> *orderedPredicates = [query.hasQueryPredicate.allObjects sortedArrayUsingComparator:
		^NSComparisonResult(RptqQueryPredicate *a, RptqQueryPredicate *b) {
			if (a.identifier < b.identifier) return NSOrderedAscending;
			if (a.identifier > b.identifier) return NSOrderedDescending;
			return NSOrderedSame;
		}];
	for (RptqQueryPredicate *predicate in orderedPredicates) {
		RptqQueryField *left = predicate.hasLeftField;
		NSString *leftAlias = aliasForTable(left.inQueryTable);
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
			NSString *rightAlias = aliasForTable(rightField.inQueryTable);
			right = [NSString stringWithFormat: @"%@.%@", MADCLIMADQLIdentifier(rightAlias), MADCLIMADQLIdentifier(aliasForKey(rightField))];
		} else {
			NSString *literal = predicate.rightFieldID ?: @"";
			MADDataType dataType = left.databaseSchemaField != nil ? left.databaseSchemaField.dataType : MADDataTypeUnknown;
			NSString *booleanLiteral = nil;
			if (MADCLIProfileTypeIsBoolean(dataType) && MADCLIProfileBooleanLiteral(literal, &booleanLiteral)) {
				right = booleanLiteral;
			} else if (MADCLIProfileTypeIsNumeric(dataType) && MADCLINumericLiteral(literal)) {
				right = literal;
			} else {
				right = MADCLIQuotedMADQLString(literal);
			}
		}
		// MADQL 1's WHERE grammar has no parenthesized terms; conjunction is
		// left to right with AND.
		[terms addObject: [NSString stringWithFormat: @"%@.%@ %@ %@",
						   MADCLIMADQLIdentifier(leftAlias), MADCLIMADQLIdentifier(leftKey), symbol, right]];
	}
	if (terms.count == 0) return @"";
	return [NSString stringWithFormat: @"\n  WHERE %@", [terms componentsJoinedByString: @" AND "]];
}

+ (NSString *)orderClauseForQuery:(RptqQuery *)query
					  aliasForKey:(NSString * (^)(RptqQueryField *field))aliasForKey
				   aliasForTable:(NSString * (^)(RptqQueryTable *table))aliasForTable {
	RptqQuerySort *sort = query.hasQuerySort;
	if (sort == nil || sort.hasField == nil) return @"";
	RptqQueryField *field = sort.hasField;
	NSString *alias = aliasForTable(field.inQueryTable);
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

	NSArray<MADCLIEditingDiagnostic *> *structuralDiagnostics =
		[MADCLIEditingProfile schemaIndependentDiagnosticsForProgram: program];
	if (structuralDiagnostics.count > 0) {
		MADCLIEditingDiagnostic *first = structuralDiagnostics.firstObject;
		if (error) *error = MADCLIAuthoringError(first.code ?: @"E_UNREPRESENTABLE", first.message, @"apply");
		return NO;
	}
	NSMutableArray<MADCLIEditingDiagnostic *> *diagnostics = [NSMutableArray array];
	NSArray<MADQLQuery *> *order = MADCLIQueryOrder(program, diagnostics);
	if (order == nil) {
		if (error) *error = MADCLIAuthoringError(@"E_SYNTAX", diagnostics.firstObject.message ?: @"The program is not valid.", @"apply");
		return NO;
	}
	NSString *documentStem = documentURL.lastPathComponent.stringByDeletingPathExtension;
	NSUInteger leafQueryCount = 0;
	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		for (RptqQuery *storedQuery in database.hasQueries) {
			if (![storedQuery isComposing]) leafQueryCount++;
		}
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
	if (existing.count > 0) {
		NSMutableSet<NSString *> *programSymbols = [NSMutableSet set];
		for (MADQLQuery *programQuery in program.queries) [programSymbols addObject: programQuery.symbol];
		NSSet<NSString *> *existingSymbols = [NSSet setWithArray: existing.allKeys];
		if (![programSymbols isEqualToSet: existingSymbols]) {
			if (error) {
				NSMutableSet<NSString *> *missing = [existingSymbols mutableCopy];
				[missing minusSet: programSymbols];
				if (missing.count > 0) {
					*error = MADCLIAuthoringError(@"E_UNSUPPORTED",
						[NSString stringWithFormat: @"Apply needs a complete program; the document queries %@ are not in this program.",
						 [[missing.allObjects sortedArrayUsingSelector: @selector(compare:)] componentsJoinedByString: @", "]],
						@"apply");
				} else {
					*error = MADCLIAuthoringError(@"E_UNSUPPORTED",
						@"Apply cannot add or rename document queries; save a new report instead.", @"apply");
				}
			}
			return NO;
		}
	}

	BOOL soleQueryPair = order.count == 1 && existing.count == 1;
	MADQLQuery *programRoot = MADCLIQueryNamed(program, program.rootSymbol);
	RptqQuery *programRootQuery = existing[program.rootSymbol];
	if (programRootQuery == nil && soleQueryPair && programRoot.sourceSymbol != nil) {
		programRootQuery = existing.allValues.firstObject;
	}
	if (model.rootQuery != nil && programRootQuery != nil && programRootQuery != model.rootQuery) {
		NSString *storedRoot = model.rootQuery.name.length > 0
			? model.rootQuery.name
			: [NSString stringWithFormat: @"query %lld", (long long)model.rootQuery.identifier];
		if (error) *error = MADCLIAuthoringError(@"E_UNSUPPORTED",
			[NSString stringWithFormat: @"Apply cannot change the document root from '%@' to '%@'; save a new report instead.",
			 storedRoot, program.rootSymbol], @"apply");
		return NO;
	}
	NSMutableArray<NSDictionary *> *operations = [NSMutableArray array];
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
		BOOL programLeaf = programQuery.sourceSymbol != nil;
		if (programLeaf == [query isComposing]) {
			if (error) *error = MADCLIAuthoringError(@"E_UNSUPPORTED",
				[NSString stringWithFormat: @"Apply cannot change whether query '%@' is a leaf or a composing query; save a new report instead.",
				 programQuery.symbol], @"apply");
			return NO;
		}
		if (programQuery.orderings.count > 1) {
			if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
				@"A stored query has one sort field; this program orders by more than one.", @"apply");
			return NO;
		}
		NSMutableDictionary<NSString *, RptqQueryField *> *byInputField = [NSMutableDictionary dictionary];
		if (programQuery.sourceSymbol != nil) {
			// A leaf's table, alias and source binding are structural: apply may
			// replace filters and sort, never silently ignore a different source,
			// table, alias, projection or output key.  The derived source name
			// matches MADCLISourceDescriptorsForDocument / emit.
			NSString *storedSource = (model.rootQuery == nil && leafQueryCount == 1)
				? documentStem
				: (query.name.length > 0 ? query.name : documentStem);
			if (storedSource.length == 0) {
				storedSource = [NSString stringWithFormat: @"source%lld", (long long)query.identifier];
			}
			if (![programQuery.sourceSymbol isEqualToString: storedSource]) {
				if (error) *error = MADCLIAuthoringError(@"E_UNSUPPORTED",
					[NSString stringWithFormat:
					 @"Apply cannot change the source binding for query '%@' from '%@' to '%@'; save a new report instead.",
					 programQuery.symbol, storedSource, programQuery.sourceSymbol ?: @""], @"apply");
				return NO;
			}
			if (programQuery.inputs.count != 1 || programQuery.joins.count != 0 ||
				query.hasQueryTables.count != 1 || query.hasQueryLinks.count != 0) {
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
				NSString *storedKey = field.outputKey.length > 0 ? field.outputKey : field.databaseSchemaField.name;
				[existingFields addObject: MADCLIInputFieldKey(field.databaseSchemaField.name, storedKey)];
				byInputField[MADCLIInputFieldKey(storedAlias, field.databaseSchemaField.name)] = field;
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
		} else {
			// The composing query's inputs, join graph and output-to-input bindings
			// are structural.  A change to any of them is refused before the
			// document is modified; apply only replaces filters and sort.
			NSArray<RptqQueryTable *> *tables = [query.hasQueryTables.allObjects sortedArrayUsingComparator:
				^NSComparisonResult(RptqQueryTable *a, RptqQueryTable *b) {
				NSComparisonResult byDrop = [@(a.dropIndex) compare: @(b.dropIndex)];
				return byDrop != NSOrderedSame ? byDrop : [@(a.identifier) compare: @(b.identifier)];
			}];
			NSMutableArray<NSString *> *programInputs = [NSMutableArray array];
			for (MADQLInput *input in programQuery.inputs) {
				NSString *alias = input.alias.length > 0 ? input.alias : input.name;
				[programInputs addObject: MADCLIInputFieldKey(alias, input.name)];
			}
			NSMutableSet<NSDictionary<NSString *, NSString *> *> *existingJoins = [NSMutableSet set];
			// Canonicalize stored links the same way emitProgramTextFromDocument
			// does: start from the first table in dropIndex order and orient each
			// link as (joined table LEFT JOIN new table), flipping an outer kind
			// when the stored link names the new table on its left.
			NSMutableArray<RptqQueryLinks *> *remainingLinks = [query.hasQueryLinks.allObjects mutableCopy] ?: [NSMutableArray array];
			[remainingLinks sortUsingComparator: ^NSComparisonResult(RptqQueryLinks *a, RptqQueryLinks *b) {
				return [@(a.identifier) compare: @(b.identifier)];
			}];
			NSMutableArray<RptqQueryTable *> *canonicalTables = [NSMutableArray array];
			NSMutableArray<NSNumber *> *joinedTables = [NSMutableArray array];
			if (tables.count > 0) {
				[joinedTables addObject: @(tables.firstObject.identifier)];
				[canonicalTables addObject: tables.firstObject];
			}
			BOOL joinProgress = YES;
			while (remainingLinks.count > 0 && joinProgress) {
				joinProgress = NO;
				for (RptqQueryLinks *link in [remainingLinks copy]) {
					RptqQueryTable *left = link.hasLeftField.inQueryTable;
					RptqQueryTable *right = link.hasRightField.inQueryTable;
					RptqQueryTable *newTable = nil;
					BOOL newTableIsRightEndpoint = YES;
					if ([joinedTables containsObject: @(left.identifier)] &&
						![joinedTables containsObject: @(right.identifier)]) {
						newTable = right;
						newTableIsRightEndpoint = YES;
					} else if ([joinedTables containsObject: @(right.identifier)] &&
							   ![joinedTables containsObject: @(left.identifier)]) {
						newTable = left;
						newTableIsRightEndpoint = NO;
					}
					if (newTable == nil) continue;
					MADQLJoinKind storedKind = MADQLJoinKindInner;
					if (!MADCLIJoinKindForLinkType(link.type, &storedKind)) {
						NSString *leftAlias = MADCLIStoredTableAlias(left);
						NSString *rightAlias = MADCLIStoredTableAlias(right);
						NSString *leftKey = [self outputKeyForField: link.hasLeftField];
						NSString *rightKey = [self outputKeyForField: link.hasRightField];
						if (leftKey == nil || rightKey == nil) {
							if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
								[NSString stringWithFormat: @"The composing query '%@' has ambiguous join field lineage; save a new report instead.",
								 programQuery.symbol], @"apply");
							return NO;
						}
						[existingJoins addObject: MADCLIJoinSignature(MADCLIStoredJoinKind(link.type),
							leftAlias, leftKey, rightAlias, rightKey)];
					} else {
						RptqQueryField *existingField = newTableIsRightEndpoint ? link.hasLeftField : link.hasRightField;
						RptqQueryField *newField = newTableIsRightEndpoint ? link.hasRightField : link.hasLeftField;
						NSString *existingKey = [self outputKeyForField: existingField];
						NSString *newKey = [self outputKeyForField: newField];
						if (existingKey == nil || newKey == nil) {
							if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
								[NSString stringWithFormat: @"The composing query '%@' has ambiguous join field lineage; save a new report instead.",
								 programQuery.symbol], @"apply");
							return NO;
						}
						RptqQueryTable *existingTable = existingField.inQueryTable;
						RptqQueryTable *newQueryTable = newField.inQueryTable;
						NSString *existingAlias = MADCLIQueryTableAlias(existingTable,
							existingTable.upstreamQuery.name ?: @"");
						NSString *newAlias = MADCLIQueryTableAlias(newQueryTable,
							newQueryTable.upstreamQuery.name ?: @"");
						MADQLJoinKind orientedKind = newTableIsRightEndpoint ? storedKind : MADCLIFlipJoinKind(storedKind);
						[existingJoins addObject: MADCLIJoinSignature(MADCLIProgramJoinKind(orientedKind),
							existingAlias, existingKey, newAlias, newKey)];
					}
					[joinedTables addObject: @(newTable.identifier)];
					[canonicalTables addObject: newTable];
					[remainingLinks removeObject: link];
					joinProgress = YES;
				}
			}
			NSMutableArray<NSString *> *existingInputs = [NSMutableArray array];
			for (RptqQueryTable *table in canonicalTables) {
				NSString *childName = table.upstreamQuery.name ?: table.databaseSchemaTable.name ?: @"";
				[existingInputs addObject: MADCLIInputFieldKey(MADCLIStoredTableAlias(table), childName)];
			}
			for (RptqQueryLinks *link in remainingLinks) {
				NSString *leftAlias = MADCLIStoredTableAlias(link.hasLeftField.inQueryTable);
				NSString *rightAlias = MADCLIStoredTableAlias(link.hasRightField.inQueryTable);
				NSString *leftKey = [self outputKeyForField: link.hasLeftField];
				NSString *rightKey = [self outputKeyForField: link.hasRightField];
				if (leftKey == nil || rightKey == nil) {
					if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat: @"The composing query '%@' has ambiguous join field lineage; save a new report instead.",
						 programQuery.symbol], @"apply");
					return NO;
				}
				[existingJoins addObject: MADCLIJoinSignature(MADCLIStoredJoinKind(link.type),
					leftAlias, leftKey, rightAlias, rightKey)];
			}
			NSMutableSet<NSDictionary<NSString *, NSString *> *> *programJoins = [NSMutableSet set];
			for (NSUInteger joinIndex = 0; joinIndex < programQuery.joins.count; joinIndex++) {
				MADQLJoin *join = programQuery.joins[joinIndex];
				NSString *expectedAlias = joinIndex + 1 < programQuery.inputs.count
					? programQuery.inputs[joinIndex + 1].alias : nil;
				NSString *leftAlias = nil, *leftField = nil, *rightAlias = nil, *rightField = nil;
				if (!MADCLIJoinOrientation(join, expectedAlias, &leftAlias, &leftField, &rightAlias, &rightField)) {
					if (error) *error = MADCLIAuthoringError(@"E_UNSUPPORTED",
						[NSString stringWithFormat: @"Apply cannot change the composing query '%@' joins; save a new report instead.",
						 programQuery.symbol], @"apply");
					return NO;
				}
				[programJoins addObject: MADCLIJoinSignature(MADCLIProgramJoinKind(join.kind),
					leftAlias, leftField, rightAlias, rightField)];
			}
			NSMutableArray<RptqQueryField *> *outputFields = [NSMutableArray array];
			for (RptqQueryTable *table in tables) {
				for (RptqQueryField *field in table.hasQueryFields) {
					if (field.outputKey.length > 0) [outputFields addObject: field];
				}
			}
			[outputFields sortUsingComparator: ^NSComparisonResult(RptqQueryField *a, RptqQueryField *b) {
				NSComparisonResult byIndex = [@(a.outputIndex) compare: @(b.outputIndex)];
				return byIndex != NSOrderedSame ? byIndex : [@(a.identifier) compare: @(b.identifier)];
			}];
			NSMutableArray<NSString *> *existingOutputs = [NSMutableArray array];
			for (RptqQueryField *field in outputFields) {
				NSString *alias = MADCLIStoredTableAlias(field.inQueryTable);
				NSString *fieldKey = [self outputKeyForField: field];
				if (fieldKey == nil) {
					if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat: @"The composing query '%@' has ambiguous output field lineage; save a new report instead.",
						 programQuery.symbol], @"apply");
					return NO;
				}
				[existingOutputs addObject: MADCLIInputFieldKey(field.outputKey,
					MADCLIInputFieldKey(alias, fieldKey))];
			}
			NSMutableArray<NSString *> *programOutputs = [NSMutableArray array];
			for (MADQLOutput *output in programQuery.outputs) {
				[programOutputs addObject: MADCLIInputFieldKey(MADCLIOutputKey(output),
					MADCLIInputFieldKey(output.inputAlias, output.fieldName))];
			}
			if (![existingInputs isEqualToArray: programInputs] ||
				![existingJoins isEqualToSet: programJoins] ||
				existingJoins.count != query.hasQueryLinks.count ||
				programJoins.count != programQuery.joins.count ||
				![existingOutputs isEqualToArray: programOutputs]) {
				if (error) *error = MADCLIAuthoringError(@"E_UNSUPPORTED",
					[NSString stringWithFormat: @"Apply cannot change the composing query '%@' inputs, joins or output bindings; save a new report instead.",
					 programQuery.symbol], @"apply");
				return NO;
			}
			for (RptqQueryTable *table in query.hasQueryTables) {
				NSString *alias = MADCLIStoredTableAlias(table);
				for (RptqQueryField *field in table.hasQueryFields) {
					NSString *key = table.upstreamQuery != nil
						? [self outputKeyForField: field] : field.databaseSchemaField.name;
					if (key == nil) {
						if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
							[NSString stringWithFormat: @"The composing query '%@' has ambiguous input field lineage; save a new report instead.",
							 programQuery.symbol], @"apply");
						return NO;
					}
					byInputField[MADCLIInputFieldKey(alias, key)] = field;
				}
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
			RptqQueryField *right = nil;
			if (predicate.rightAlias != nil) {
				right = byInputField[MADCLIInputFieldKey(predicate.rightAlias, predicate.rightField)];
				if (right == nil) {
					if (error) *error = MADCLIAuthoringError(@"E_BINDING",
						[NSString stringWithFormat: @"The field '%@.%@' is not in the stored query.",
						 predicate.rightAlias, predicate.rightField], @"apply");
					return NO;
				}
			} else if (left.databaseSchemaField != nil &&
				!MADCLIProfileLiteralIsRepresentable(left.databaseSchemaField.dataType, predicate.literalValue ?: @"")) {
				if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
					[NSString stringWithFormat:
					 @"The predicate value for numeric field '%@.%@' is not a numeric literal; a portable predicate cannot quote a value for a numeric field.",
					 predicate.leftAlias, predicate.leftField], @"apply");
				return NO;
			}
			if ([query isComposing] && right != nil &&
				left.databaseSchemaField != nil && right.databaseSchemaField != nil) {
				NSString *reason = MADCLIComparisonMismatchReason(
					left.databaseSchemaField.dataType, right.databaseSchemaField.dataType);
				if (reason != nil) {
					if (error) *error = MADCLIAuthoringError(@"E_UNREPRESENTABLE",
						[NSString stringWithFormat: @"The predicate '%@.%@ %@ %@.%@' in '%@' %@.",
						 predicate.leftAlias, predicate.leftField,
						 MADQLStringForPredicateOperator(predicate.predicateOperator),
						 predicate.rightAlias, predicate.rightField, programQuery.symbol, reason], @"apply");
					return NO;
				}
			}
		}
		if (programQuery.orderings.count == 1) {
			MADQLOrdering *ordering = programQuery.orderings.firstObject;
			if (byInputField[MADCLIInputFieldKey(ordering.inputAlias, ordering.fieldName)] == nil) {
				if (error) *error = MADCLIAuthoringError(@"E_BINDING",
					[NSString stringWithFormat: @"The ordering '%@.%@' is not in the stored query.",
					 ordering.inputAlias, ordering.fieldName], @"apply");
				return NO;
			}
		}
		[operations addObject: @{ @"query": query, @"program": programQuery, @"fields": byInputField }];
	}

	// Every check passed; replace predicates and sort on the staged document.
	for (NSDictionary *operation in operations) {
		RptqQuery *query = operation[@"query"];
		MADQLQuery *programQuery = operation[@"program"];
		NSDictionary<NSString *, RptqQueryField *> *byInputField = operation[@"fields"];
		for (RptqQueryPredicate *predicate in query.hasQueryPredicate.allObjects) {
			[context deleteObject: predicate error: NULL];
		}
		query.hasQueryPredicate = [NSSet set];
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
		}
		query.hasQuerySort = nil;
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
	}

	NSString *temporaryPath = [outURL.URLByDeletingLastPathComponent.path
		stringByAppendingPathComponent: [NSString stringWithFormat: @".mad-apply-%@.mad", [[NSUUID UUID] UUIDString]]];
	NSURL *temporaryURL = [NSURL fileURLWithPath: temporaryPath];
	NSError *saveError = nil;
	if (![document writeToURL: temporaryURL reproducible: NO error: &saveError]) {
		[[NSFileManager defaultManager] removeItemAtURL: temporaryURL error: NULL];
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
