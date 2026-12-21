//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLBinding.m
//  MAD
//
//  Semantic binder for MADQL candidate 2: lexical WITH scopes, per-SELECT
//  alias ranges, output identity, type inference, grouping and graph checks,
//  source-local vs local lowering, and the plan representation.
//

#import "MADQLBinding.h"
#import "MADQLBindingPrivate.h"
#import "MADQLError.h"

#import <MADAPI/MADDatabase.h>
#import <MADAPI/MADDatabaseSQLProtocol.h>

#pragma mark - Bound model construction

// The public header declares the bound snapshot read-only after binding.  These
// class extensions expose construction-time setters to the binder and to the
// internal remapping finalizer in this file only.

NS_ASSUME_NONNULL_BEGIN

@interface MADQLBoundOutput ()
@property (readwrite, copy, nonatomic) NSString *identifier;
@property (readwrite, copy, nonatomic) NSString *key;
@property (readwrite, copy, nonatomic) NSString *name;
@property (readwrite, nonatomic) NSUInteger ordinal;
@property (readwrite, strong, nonatomic) MADQLExpression *expression;
@property (readwrite, nonatomic) MADQueryValueKind kind;
@property (readwrite, nonatomic) int16_t scale;
@property (readwrite, nonatomic) BOOL nullable;
@property (readwrite, nonatomic) BOOL offsetAware;
@property (readwrite, nonatomic) BOOL nullLiteral;
@property (readwrite, copy, nonatomic) NSArray<NSString *> *lineage;
@property (readwrite, nonatomic) BOOL isSimpleField;
@property (readwrite, copy, nonatomic, nullable) NSString *sourceAlias;
@property (readwrite, copy, nonatomic, nullable) NSString *sourceField;
@property (readwrite, copy, nonatomic, nullable) NSString *sourceFieldName;
@property (readwrite, nonatomic) BOOL isPrivate;
@end

@interface MADQLBoundInput ()
@property (readwrite, copy, nonatomic) NSString *alias;
@property (readwrite, strong, nonatomic, nullable) MADQLIdentifier *declaredAlias;
@property (readwrite, nonatomic) BOOL explicitAlias;
@property (readwrite, nonatomic) NSUInteger index;
@property (readwrite, nonatomic) MADQLRelationKind relationKind;
@property (readwrite, nonatomic) BOOL isDerived;
@property (readwrite, copy, nonatomic, nullable) NSString *upstreamNodeID;
@property (readwrite, copy, nonatomic, nullable) NSString *sourceName;
@property (readwrite, copy, nonatomic) NSArray<NSString *> *physicalPathComponents;
@property (readwrite, copy, nonatomic) NSArray<NSString *> *tablePath;
@property (readwrite, copy, nonatomic, nullable) NSString *withName;
@property (readwrite, strong, nonatomic) MADQLRelation *relation;
@property (readwrite, strong, nonatomic, nullable) MADQLSpan *span;
@property (readwrite, copy, nonatomic, nullable) NSDictionary<NSString *, MADQLBoundOutput *> *upstreamOutputsByKey;
@end

@interface MADQLBoundOrderKey ()
@property (readwrite, strong, nonatomic) MADQLOrderKey *sourceKey;
@property (readwrite, nonatomic) MADQLReferenceBindingKind referenceBindingKind;
@property (readwrite, copy, nonatomic, nullable) NSString *inputAlias;
@property (readwrite, copy, nonatomic, nullable) NSString *fieldName;
@property (readwrite, copy, nonatomic, nullable) NSString *outputKey;
@property (readwrite, copy, nonatomic, nullable) NSString *ownerNodeID;
@property (readwrite, nonatomic) MADQLOrderDirection direction;
@property (readwrite, nonatomic) MADQLNullsPlacement nullsPlacement;
@property (readwrite, nonatomic) MADQueryValueKind kind;
@property (readwrite, nonatomic) int16_t scale;
@property (readwrite, strong, nonatomic) MADQLSpan *span;
@end

@interface MADQLBoundNode ()
@property (readwrite, copy, nonatomic) NSString *nodeID;
@property (readwrite, copy, nonatomic) NSString *name;
@property (readwrite, nonatomic) MADQLBoundNodeKind kind;
@property (readwrite, nonatomic) BOOL isSynthetic;
@property (readwrite, nonatomic) BOOL isRoot;
@property (readwrite, nonatomic) BOOL reachable;
@property (readwrite, strong, nonatomic, nullable) MADQLSelectQuery *query;
@property (readwrite, copy, nonatomic) NSArray<MADQLBoundInput *> *inputs;
@property (readwrite, copy, nonatomic) NSArray<NSString *> *dependencies;
@property (readwrite, nonatomic) MADQLSetOperationKind setOperation;
@property (readwrite, copy, nonatomic, nullable) NSString *setLeftNodeID;
@property (readwrite, copy, nonatomic, nullable) NSString *setRightNodeID;
@property (readwrite, copy, nonatomic) NSArray<MADQLBoundOutput *> *outputs;
@property (readwrite, copy, nonatomic) NSArray<MADQLBoundOrderKey *> *orderKeys;
@property (readwrite, copy, nonatomic, nullable) NSString *sourceName;
@property (readwrite, copy, nonatomic, nullable) NSString *driverToken;
@property (readwrite, copy, nonatomic, nullable) NSArray<NSString *> *physicalPathComponents;
@property (readwrite, copy, nonatomic, nullable) NSString *effectiveTableAlias;
@property (readwrite, copy, nonatomic, nullable) NSString *physicalTableName;
@property (readwrite, nonatomic) BOOL distinct;
@property (readwrite, nonatomic) BOOL hasAggregates;
@property (readwrite, nonatomic) BOOL hasGrouping;
@property (readwrite, nonatomic) BOOL hasHaving;
@property (readwrite, nonatomic) BOOL pushable;
@property (readwrite, copy, nonatomic) NSArray<NSString *> *localOperations;
@property (readwrite, copy, nonatomic) NSArray<NSString *> *warnings;
@property (readwrite, strong, nonatomic, nullable) MADQLSpan *span;
@end

@interface MADQLBoundStatement ()
@property (readwrite, strong, nonatomic) MADQLStatement *statement;
@property (readwrite, copy, nonatomic) NSString *rootNodeID;
@property (readwrite, copy, nonatomic) NSDictionary<NSString *, MADQLBoundNode *> *nodesByID;
@property (readwrite, copy, nonatomic) NSArray<MADQLBoundNode *> *orderedNodes;
@property (readwrite, copy, nonatomic) NSDictionary<NSString *, NSArray<MADQueryColumn *> *> *columnsByNodeID;
@property (readwrite, copy, nonatomic) NSArray<MADQLDiagnostic *> *diagnostics;
@property (readwrite, copy, nonatomic) NSArray<NSString *> *warnings;
@property (readwrite, copy, nonatomic) NSArray<NSString *> *checksPerformed;
@property (readwrite, copy, nonatomic) NSArray<NSString *> *checksPending;
@property (readwrite, nonatomic) BOOL catalogChecked;
@end

NS_ASSUME_NONNULL_END

#pragma mark - Internal value types

@interface MADQLBinderType : NSObject
@property (nonatomic) MADQueryValueKind kind;
@property (nonatomic) int16_t scale;
@property (nonatomic) BOOL nullable;
@property (nonatomic) BOOL offsetAware;
@property (nonatomic) BOOL isNullLiteral;
+ (instancetype)typeWithKind:(MADQueryValueKind)kind scale:(int16_t)scale nullable:(BOOL)nullable;
+ (instancetype)unknownType;
+ (instancetype)nullLiteralType;
- (BOOL)isUnknown;
@end

@implementation MADQLBinderType
+ (instancetype)typeWithKind:(MADQueryValueKind)kind scale:(int16_t)scale nullable:(BOOL)nullable {
	MADQLBinderType *type = [[self alloc] init];
	type.kind = kind;
	type.scale = scale;
	type.nullable = nullable;
	return type;
}
+ (instancetype)unknownType {
	return [self typeWithKind: MADQueryValueKindUnknown scale: 0 nullable: YES];
}
+ (instancetype)nullLiteralType {
	MADQLBinderType *type = [self typeWithKind: MADQueryValueKindNull scale: 0 nullable: YES];
	type.isNullLiteral = YES;
	return type;
}
- (BOOL)isUnknown {
	return self.kind == MADQueryValueKindUnknown;
}
@end

@interface MADQLResolvedField : NSObject
@property (strong, nonatomic, nullable) MADQLBoundInput *input;
@property (copy, nonatomic, nullable) NSString *alias;
@property (copy, nonatomic) NSString *fieldName;
@property (nonatomic) MADQueryValueKind kind;
@property (nonatomic) int16_t scale;
@property (nonatomic) BOOL nullable;
@property (nonatomic) BOOL offsetAware;
@property (copy, nonatomic) NSArray<NSString *> *lineage;
@property (nonatomic) BOOL unresolved;
@end

@implementation MADQLResolvedField
- (instancetype)init {
	if (self = [super init]) {
		_fieldName = @"";
		_kind = MADQueryValueKindUnknown;
		_nullable = YES;
		_lineage = @[];
	}
	return self;
}
@end

@interface MADQLWithBinding : NSObject
@property (copy, nonatomic) NSString *name;
@property (strong, nonatomic) MADQLIdentifier *identifier;
@property (strong, nonatomic) MADQLWithDefinition *definition;
@property (copy, nonatomic) NSString *nodeID;
@property (strong, nonatomic, nullable) MADQLSpan *span;
@end
@implementation MADQLWithBinding
@end

@interface MADQLWithReservation : NSObject
@property (copy, nonatomic) NSString *name;
@property (strong, nonatomic) MADQLWithDefinition *definition;
@property (nonatomic) NSUInteger position;
@property (copy, nonatomic) NSString *nodeID;
@property (copy, nonatomic) NSString *listOwnerNodeID;
@end
@implementation MADQLWithReservation
@end

@interface MADQLWithFrame : NSObject
@property (copy, nonatomic) NSString *listOwnerNodeID;
@property (nonatomic) NSUInteger position;
@property (copy, nonatomic) NSString *definitionNodeID;
@property (copy, nonatomic) NSString *definitionName;
@end
@implementation MADQLWithFrame
@end

@interface MADQLWithCheckRecord : NSObject
@property (copy, nonatomic) NSString *nodeID;
@property (copy, nonatomic) NSString *name;
@property (strong, nonatomic, nullable) MADQLSpan *span;
@end
@implementation MADQLWithCheckRecord
@end

@interface MADQLQueryState : NSObject
@property (strong, nonatomic) MADQLBoundNode *node;
@property (strong, nonatomic) MADQLSelectQuery *query;
@property (copy, nonatomic) NSDictionary<NSString *, MADQLWithBinding *> *outerWith;
@property (copy, nonatomic) NSDictionary<NSString *, MADQLWithReservation *> *reservations;
@property (strong, nonatomic) NSMutableArray<MADQLBoundInput *> *inputs;
@property (nonatomic) NSUInteger nextInputIndex;
@property (copy, nonatomic) NSSet<NSString *> *groupSignatures;
@end
@implementation MADQLQueryState
- (instancetype)init {
	if (self = [super init]) {
		_outerWith = @{};
		_reservations = @{};
		_inputs = [NSMutableArray array];
		_groupSignatures = [NSSet set];
	}
	return self;
}
@end

@interface MADQLExprContext : NSObject
@property (strong, nonatomic) MADQLQueryState *state;
@property (copy, nonatomic) NSArray<MADQLBoundInput *> *scopeInputs;
@property (copy, nonatomic) NSString *clause;
@property (nonatomic) BOOL allowAggregate;
@property (nonatomic) BOOL inAggregate;
@end
@implementation MADQLExprContext
@end

#pragma mark - Small helpers

static NSString *MADQLFoldASCII(NSString *text) {
	if (text.length == 0) return @"";
	NSData *data = [text dataUsingEncoding: NSUTF8StringEncoding];
	if (data == nil) return text;
	NSUInteger length = data.length;
	NSMutableData *folded = [NSMutableData dataWithLength: length];
	const uint8_t *source = data.bytes;
	uint8_t *destination = folded.mutableBytes;
	for (NSUInteger i = 0; i < length; i++) {
		uint8_t c = source[i];
		if (c >= 'A' && c <= 'Z') c = (uint8_t)(c - 'A' + 'a');
		destination[i] = c;
	}
	NSString *result = [[NSString alloc] initWithData: folded encoding: NSUTF8StringEncoding];
	return result ?: text;
}

static BOOL MADQLExactEqual(NSString *left, NSString *right) {
	if (left == nil || right == nil) return NO;
	return [left compare: right options: NSLiteralSearch] == NSOrderedSame;
}

static BOOL MADQLFoldEqual(NSString *left, NSString *right) {
	if (left == nil || right == nil) return NO;
	return [MADQLFoldASCII(left) isEqualToString: MADQLFoldASCII(right)];
}

static BOOL MADQLSpellingMatchesIdentifier(NSString *spelling, MADQLIdentifier *identifier) {
	if (spelling == nil || identifier == nil) return NO;
	if (identifier.quoted) return MADQLExactEqual(spelling, identifier.text);
	return MADQLFoldEqual(spelling, identifier.text);
}

static BOOL MADQLIdentifiersMatch(MADQLIdentifier *reference, MADQLIdentifier *written) {
	if (reference == nil || written == nil) return NO;
	if (reference.quoted) return MADQLExactEqual(written.text, reference.text);
	return MADQLFoldEqual(written.text, reference.text);
}

static BOOL MADQLIsNumericKind(MADQueryValueKind kind) {
	return kind == MADQueryValueKindInteger || kind == MADQueryValueKindNumber;
}

static BOOL MADQLIsTextualKind(MADQueryValueKind kind) {
	return kind == MADQueryValueKindText || kind == MADQueryValueKindDate ||
		   kind == MADQueryValueKindTime || kind == MADQueryValueKindTimestamp;
}

static NSString *MADQLFormatList(NSArray<NSString *> *items) {
	if (items.count == 0) return @"no fields";
	if (items.count == 1) return items.firstObject;
	if (items.count == 2) return [NSString stringWithFormat: @"%@ and %@", items[0], items[1]];
	NSMutableArray<NSString *> *head = [items mutableCopy];
	NSString *last = head.lastObject;
	[head removeLastObject];
	return [NSString stringWithFormat: @"%@, and %@", [head componentsJoinedByString: @", "], last];
}

static NSString *MADQLAggregateName(MADQLAggregateKind kind) {
	switch (kind) {
		case MADQLAggregateKindCount:	return @"COUNT";
		case MADQLAggregateKindSum:		return @"SUM";
		case MADQLAggregateKindMin:		return @"MIN";
		case MADQLAggregateKindMax:		return @"MAX";
		case MADQLAggregateKindAverage:	return @"AVG";
	}
	return @"AGGREGATE";
}

static NSString *MADQLJoinSQLName(MADQLJoinType type) {
	switch (type) {
		case MADQLJoinTypeInner:	return @"INNER JOIN";
		case MADQLJoinTypeLeft:		return @"LEFT OUTER JOIN";
		case MADQLJoinTypeRight:	return @"RIGHT OUTER JOIN";
		case MADQLJoinTypeFull:		return @"FULL OUTER JOIN";
	}
	return @"INNER JOIN";
}

static NSString *MADQLComparisonSymbol(MADQLExpressionOperator operation) {
	switch (operation) {
		case MADQLExpressionOperatorEqual:				return @"=";
		case MADQLExpressionOperatorNotEqual:			return @"<>";
		case MADQLExpressionOperatorLessThan:			return @"<";
		case MADQLExpressionOperatorLessThanOrEqual:	return @"<=";
		case MADQLExpressionOperatorGreaterThan:		return @">";
		case MADQLExpressionOperatorGreaterThanOrEqual:	return @">=";
		default:										return @"=";
	}
}

static int16_t MADQLScaleFromTypeName(NSString *typeName) {
	if (typeName.length == 0) return 0;
	NSString *lower = typeName.lowercaseString;
	if (!([lower containsString: @"decimal"] || [lower containsString: @"numeric"] ||
		  [lower containsString: @"number"])) return 0;
	NSRange open = [typeName rangeOfString: @"("];
	NSRange close = [typeName rangeOfString: @")"];
	if (open.location == NSNotFound || close.location == NSNotFound ||
		close.location <= open.location + 1) return 0;
	NSString *inside = [typeName substringWithRange: NSMakeRange(open.location + 1, close.location - open.location - 1)];
	NSArray<NSString *> *parts = [inside componentsSeparatedByString: @","];
	if (parts.count < 2) return 0;
	NSCharacterSet *space = [NSCharacterSet whitespaceCharacterSet];
	NSString *scaleText = [parts[1] stringByTrimmingCharactersInSet: space];
	NSInteger scale = scaleText.integerValue;
	if (scale < 0 || scale > 32767) return 0;
	return (int16_t)scale;
}

static BOOL MADQLTypeNameIsOffsetAware(NSString *typeName) {
	if (typeName.length == 0) return NO;
	NSString *lower = typeName.lowercaseString;
	return [lower containsString: @"timestamptz"] ||
		   [lower containsString: @"timestamp with time zone"] ||
		   [lower containsString: @"datetimeoffset"];
}

static void MADQLBetweenParts(MADQLExpression *expression,
							  MADQLExpression * _Nullable * _Nullable outValue,
							  MADQLExpression * _Nullable * _Nullable outLow,
							  MADQLExpression * _Nullable * _Nullable outHigh) {
	MADQLExpression *value = expression.operand;
	MADQLExpression *low = expression.left;
	MADQLExpression *high = expression.right;
	if (value == nil) {
		if (expression.arguments.count == 2) {
			value = expression.left;
			low = expression.arguments[0];
			high = expression.arguments[1];
		} else if (expression.arguments.count == 1) {
			value = expression.left;
			low = expression.arguments[0];
			high = expression.right;
		}
	}
	if (outValue) *outValue = value;
	if (outLow) *outLow = low;
	if (outHigh) *outHigh = high;
}

static MADQLExpression * _Nullable MADQLInSubject(MADQLExpression *expression) {
	return expression.left ?: expression.operand;
}

static NSString *MADQLExpressionSignature(MADQLExpression *expression) {
	if (expression == nil) return @"nil";
	switch (expression.kind) {
		case MADQLExpressionKindReference: {
			if (expression.boundInputAlias.length > 0 && expression.boundFieldName.length > 0) {
				return [NSString stringWithFormat: @"ref(%@,%@)",
						MADQLFoldASCII(expression.boundInputAlias), MADQLFoldASCII(expression.boundFieldName)];
			}
			if (expression.boundOutputKey.length > 0) {
				return [NSString stringWithFormat: @"out(%@)", MADQLFoldASCII(expression.boundOutputKey)];
			}
			MADQLName *name = expression.name;
			NSMutableArray<NSString *> *parts = [NSMutableArray array];
			for (MADQLIdentifier *component in name.components) {
				[parts addObject: [NSString stringWithFormat: @"%@%lu:%@",
								   component.quoted ? @"q" : @"u",
								   (unsigned long)component.text.length,
								   MADQLFoldASCII(component.text)]];
			}
			return [NSString stringWithFormat: @"path(%@)", [parts componentsJoinedByString: @"."]];
		}
		case MADQLExpressionKindParameter:
			return [NSString stringWithFormat: @"param(%lu:%@)",
					(unsigned long)(expression.parameterName ?: @"").length,
					MADQLFoldASCII(expression.parameterName ?: @"")];
		case MADQLExpressionKindLiteral:
			return [NSString stringWithFormat: @"lit(%ld,%lu:%@,%@)",
					(long)expression.literalKind,
					(unsigned long)(expression.literalText ?: @"").length,
					expression.literalText ?: @"",
					expression.literalBoolean ? @"1" : @"0"];
		case MADQLExpressionKindUnary:
			return [NSString stringWithFormat: @"unary(%ld,%@)",
					(long)expression.operation, MADQLExpressionSignature(expression.operand)];
		case MADQLExpressionKindBinary:
			return [NSString stringWithFormat: @"binary(%ld,%@,%@)", (long)expression.operation,
					MADQLExpressionSignature(expression.left), MADQLExpressionSignature(expression.right)];
		case MADQLExpressionKindComparison:
			return [NSString stringWithFormat: @"cmp(%ld,%@,%@)", (long)expression.operation,
					MADQLExpressionSignature(expression.left), MADQLExpressionSignature(expression.right)];
		case MADQLExpressionKindLogical:
			return [NSString stringWithFormat: @"logic(%ld,%@,%@)", (long)expression.operation,
					MADQLExpressionSignature(expression.left), MADQLExpressionSignature(expression.right)];
		case MADQLExpressionKindNot:
			return [NSString stringWithFormat: @"not(%@)", MADQLExpressionSignature(expression.operand)];
		case MADQLExpressionKindIsNull:
			return [NSString stringWithFormat: @"isnull(%ld,%@)", (long)expression.operation,
					MADQLExpressionSignature(expression.operand)];
		case MADQLExpressionKindInList: {
			NSMutableArray<NSString *> *parts = [NSMutableArray array];
			for (MADQLExpression *argument in expression.arguments) [parts addObject: MADQLExpressionSignature(argument)];
			return [NSString stringWithFormat: @"in(%ld,%@,[%@])", (long)expression.operation,
					MADQLExpressionSignature(MADQLInSubject(expression)), [parts componentsJoinedByString: @","]];
		}
		case MADQLExpressionKindBetween: {
			MADQLExpression *value = nil, *low = nil, *high = nil;
			MADQLBetweenParts(expression, &value, &low, &high);
			return [NSString stringWithFormat: @"between(%ld,%@,%@,%@)", (long)expression.operation,
					MADQLExpressionSignature(value), MADQLExpressionSignature(low), MADQLExpressionSignature(high)];
		}
		case MADQLExpressionKindLike:
			return [NSString stringWithFormat: @"like(%ld,%@,%@)", (long)expression.operation,
					MADQLExpressionSignature(expression.left), MADQLExpressionSignature(expression.right)];
		case MADQLExpressionKindAggregate:
			return [NSString stringWithFormat: @"agg(%ld,%@,%@,%@)", (long)expression.aggregateKind,
					expression.aggregateDistinct ? @"1" : @"0", expression.aggregateStar ? @"1" : @"0",
					MADQLExpressionSignature(expression.operand)];
		case MADQLExpressionKindCoalesce: {
			NSMutableArray<NSString *> *parts = [NSMutableArray array];
			for (MADQLExpression *argument in expression.arguments) [parts addObject: MADQLExpressionSignature(argument)];
			return [NSString stringWithFormat: @"coalesce([%@])", [parts componentsJoinedByString: @","]];
		}
		case MADQLExpressionKindCase: {
			NSMutableArray<NSString *> *parts = [NSMutableArray array];
			for (MADQLExpression *argument in expression.arguments) [parts addObject: MADQLExpressionSignature(argument)];
			return [NSString stringWithFormat: @"case([%@];%@)", [parts componentsJoinedByString: @","],
					MADQLExpressionSignature(expression.elseExpression)];
		}
		case MADQLExpressionKindFunction: {
			NSMutableArray<NSString *> *parts = [NSMutableArray array];
			for (MADQLExpression *argument in expression.arguments) [parts addObject: MADQLExpressionSignature(argument)];
			return [NSString stringWithFormat: @"fn(%ld,[%@])", (long)expression.scalarFunction,
					[parts componentsJoinedByString: @","]];
		}
		case MADQLExpressionKindCast:
			return [NSString stringWithFormat: @"cast(%ld,%lu,%lu,%@)", (long)expression.castTypeKind,
					(unsigned long)expression.castPrecision, (unsigned long)expression.castScale,
					MADQLExpressionSignature(expression.operand)];
	}
	return @"?";
}

static BOOL MADQLExpressionContainsReference(MADQLExpression *expression) {
	if (expression == nil) return NO;
	switch (expression.kind) {
		case MADQLExpressionKindReference: return YES;
		case MADQLExpressionKindParameter:
		case MADQLExpressionKindLiteral: return NO;
		case MADQLExpressionKindUnary:
		case MADQLExpressionKindNot:
		case MADQLExpressionKindIsNull: return MADQLExpressionContainsReference(expression.operand);
		case MADQLExpressionKindBinary:
		case MADQLExpressionKindComparison:
		case MADQLExpressionKindLogical:
		case MADQLExpressionKindLike:
			return MADQLExpressionContainsReference(expression.left) || MADQLExpressionContainsReference(expression.right);
		case MADQLExpressionKindInList: {
			if (MADQLExpressionContainsReference(MADQLInSubject(expression))) return YES;
			for (MADQLExpression *argument in expression.arguments) {
				if (MADQLExpressionContainsReference(argument)) return YES;
			}
			return NO;
		}
		case MADQLExpressionKindBetween: {
			MADQLExpression *value = nil, *low = nil, *high = nil;
			MADQLBetweenParts(expression, &value, &low, &high);
			return MADQLExpressionContainsReference(value) ||
				   MADQLExpressionContainsReference(low) ||
				   MADQLExpressionContainsReference(high);
		}
		case MADQLExpressionKindAggregate: return MADQLExpressionContainsReference(expression.operand);
		case MADQLExpressionKindCoalesce: {
			for (MADQLExpression *argument in expression.arguments) {
				if (MADQLExpressionContainsReference(argument)) return YES;
			}
			return NO;
		}
		case MADQLExpressionKindCase: {
			for (MADQLExpression *argument in expression.arguments) {
				if (MADQLExpressionContainsReference(argument)) return YES;
			}
			return MADQLExpressionContainsReference(expression.elseExpression);
		}
		case MADQLExpressionKindFunction: {
			for (MADQLExpression *argument in expression.arguments) {
				if (MADQLExpressionContainsReference(argument)) return YES;
			}
			return NO;
		}
		case MADQLExpressionKindCast:
			return MADQLExpressionContainsReference(expression.operand);
	}
	return NO;
}

static BOOL MADQLTemporalDigits(NSString *text, NSUInteger location, NSUInteger count, NSInteger *outValue) {
	if (location + count > text.length || count == 0) return NO;
	NSInteger value = 0;
	for (NSUInteger i = 0; i < count; i++) {
		unichar c = [text characterAtIndex: location + i];
		if (c < '0' || c > '9') return NO;
		value = value * 10 + (NSInteger)(c - '0');
	}
	if (outValue != NULL) *outValue = value;
	return YES;
}

static BOOL MADQLValidateDateText(NSString *text) {
	if (text.length != 10) return NO;
	if ([text characterAtIndex: 4] != '-' || [text characterAtIndex: 7] != '-') return NO;
	NSInteger year = 0, month = 0, day = 0;
	if (!MADQLTemporalDigits(text, 0, 4, &year) ||
		!MADQLTemporalDigits(text, 5, 2, &month) ||
		!MADQLTemporalDigits(text, 8, 2, &day)) return NO;
	if (month < 1 || month > 12 || day < 1) return NO;
	static const NSInteger daysByMonth[12] = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 };
	NSInteger days = daysByMonth[month - 1];
	if (month == 2) {
		BOOL leap = (year % 4 == 0 && (year % 100 != 0 || year % 400 == 0));
		if (leap) days = 29;
	}
	return day <= days;
}

static BOOL MADQLValidateTimeText(NSString *text) {
	if (text.length < 8) return NO;
	if ([text characterAtIndex: 2] != ':' || [text characterAtIndex: 5] != ':') return NO;
	NSInteger hour = 0, minute = 0, second = 0;
	if (!MADQLTemporalDigits(text, 0, 2, &hour) ||
		!MADQLTemporalDigits(text, 3, 2, &minute) ||
		!MADQLTemporalDigits(text, 6, 2, &second)) return NO;
	if (hour > 23 || minute > 59 || second > 59) return NO;
	if (text.length == 8) return YES;
	if ([text characterAtIndex: 8] != '.') return NO;
	NSUInteger fractionLength = text.length - 9;
	if (fractionLength < 1 || fractionLength > 9) return NO;
	for (NSUInteger i = 0; i < fractionLength; i++) {
		unichar c = [text characterAtIndex: 9 + i];
		if (c < '0' || c > '9') return NO;
	}
	return YES;
}

static BOOL MADQLValidateTimestampText(NSString *text, BOOL offsetAware) {
	if (text.length < 19) return NO;
	if ([text characterAtIndex: 4] != '-' || [text characterAtIndex: 7] != '-') return NO;
	unichar separator = [text characterAtIndex: 10];
	if (separator != 'T' && separator != ' ') return NO;
	NSString *datePart = [text substringToIndex: 10];
	if (!MADQLValidateDateText(datePart)) return NO;
	NSString *timeAndOffset = [text substringFromIndex: 11];
	if (!offsetAware) return MADQLValidateTimeText(timeAndOffset);
	if (timeAndOffset.length == 0) return NO;
	unichar last = [timeAndOffset characterAtIndex: timeAndOffset.length - 1];
	if (last == 'Z') {
		return MADQLValidateTimeText([timeAndOffset substringToIndex: timeAndOffset.length - 1]);
	}
	NSRange signRange = [timeAndOffset rangeOfString: @"+" options: NSLiteralSearch];
	NSRange minusRange = [timeAndOffset rangeOfString: @"-" options: NSLiteralSearch];
	NSRange sign = signRange.location != NSNotFound ? signRange : minusRange;
	if (sign.location == NSNotFound || sign.location == 0) return NO;
	if (timeAndOffset.length - sign.location != 6) return NO;
	if ([timeAndOffset characterAtIndex: sign.location + 3] != ':') return NO;
	if (!MADQLValidateTimeText([timeAndOffset substringToIndex: sign.location])) return NO;
	NSInteger offsetHours = 0, offsetMinutes = 0;
	if (!MADQLTemporalDigits(timeAndOffset, sign.location + 1, 2, &offsetHours) ||
		!MADQLTemporalDigits(timeAndOffset, sign.location + 4, 2, &offsetMinutes)) return NO;
	if (offsetHours > 14 || offsetMinutes > 59) return NO;
	if (offsetHours == 14 && offsetMinutes != 0) return NO;
	return YES;
}

static NSString *MADQLBindingScalarFunctionName(MADQLScalarFunctionKind kind) {
	switch (kind) {
		case MADQLScalarFunctionAbs: return @"ABS";
		case MADQLScalarFunctionCeiling: return @"CEILING";
		case MADQLScalarFunctionFloor: return @"FLOOR";
		case MADQLScalarFunctionRound: return @"ROUND";
		case MADQLScalarFunctionNullIf: return @"NULLIF";
		case MADQLScalarFunctionUpper: return @"UPPER";
		case MADQLScalarFunctionLower: return @"LOWER";
		case MADQLScalarFunctionTrim: return @"TRIM";
		case MADQLScalarFunctionLength: return @"LENGTH";
		case MADQLScalarFunctionSubstring: return @"SUBSTRING";
		case MADQLScalarFunctionNone: break;
	}
	return @"";
}

static NSString *MADQLBindingCastTypeName(MADQLParameterTypeKind typeKind) {
	switch (typeKind) {
		case MADQLParameterTypeKindInteger: return @"INTEGER";
		case MADQLParameterTypeKindDecimal: return @"DECIMAL";
		case MADQLParameterTypeKindText: return @"TEXT";
		case MADQLParameterTypeKindBoolean: return @"BOOLEAN";
		case MADQLParameterTypeKindDate: return @"DATE";
		case MADQLParameterTypeKindTime: return @"TIME";
		case MADQLParameterTypeKindTimestamp: return @"TIMESTAMP";
		case MADQLParameterTypeKindTimestamptz: return @"TIMESTAMPTZ";
	}
	return @"TEXT";
}

static BOOL MADQLBindingCastIsSupported(MADQueryValueKind sourceKind,
										BOOL sourceOffsetAware,
										MADQLParameterTypeKind targetKind) {
	switch (targetKind) {
		case MADQLParameterTypeKindInteger:
		case MADQLParameterTypeKindDecimal:
			return sourceKind == MADQueryValueKindInteger || sourceKind == MADQueryValueKindNumber ||
				   sourceKind == MADQueryValueKindText || sourceKind == MADQueryValueKindBoolean;
		case MADQLParameterTypeKindText:
			return sourceKind == MADQueryValueKindText || sourceKind == MADQueryValueKindInteger ||
				   sourceKind == MADQueryValueKindNumber || sourceKind == MADQueryValueKindBoolean ||
				   sourceKind == MADQueryValueKindDate || sourceKind == MADQueryValueKindTime ||
				   sourceKind == MADQueryValueKindTimestamp;
		case MADQLParameterTypeKindBoolean:
			return sourceKind == MADQueryValueKindBoolean || sourceKind == MADQueryValueKindInteger ||
				   sourceKind == MADQueryValueKindText;
		case MADQLParameterTypeKindDate:
			return sourceKind == MADQueryValueKindDate || sourceKind == MADQueryValueKindText;
		case MADQLParameterTypeKindTime:
			return sourceKind == MADQueryValueKindTime || sourceKind == MADQueryValueKindText;
		case MADQLParameterTypeKindTimestamp:
			return (sourceKind == MADQueryValueKindTimestamp && !sourceOffsetAware) ||
				   sourceKind == MADQueryValueKindText;
		case MADQLParameterTypeKindTimestamptz:
			return (sourceKind == MADQueryValueKindTimestamp && sourceOffsetAware) ||
				   sourceKind == MADQueryValueKindText;
	}
	return NO;
}

static MADQLBinderType *MADQLBindingTypeForCastTarget(MADQLParameterTypeKind targetKind,
													  NSUInteger precision,
													  NSUInteger scale,
													  BOOL nullable) {
	MADQLBinderType *type = [[MADQLBinderType alloc] init];
	type.nullable = nullable;
	switch (targetKind) {
		case MADQLParameterTypeKindInteger:
			type.kind = MADQueryValueKindInteger; type.scale = 0; break;
		case MADQLParameterTypeKindDecimal:
			type.kind = MADQueryValueKindNumber;
			type.scale = (int16_t)MIN(scale, (NSUInteger)38);
			(void)precision;
			break;
		case MADQLParameterTypeKindText:
			type.kind = MADQueryValueKindText; break;
		case MADQLParameterTypeKindBoolean:
			type.kind = MADQueryValueKindBoolean; break;
		case MADQLParameterTypeKindDate:
			type.kind = MADQueryValueKindDate; break;
		case MADQLParameterTypeKindTime:
			type.kind = MADQueryValueKindTime; break;
		case MADQLParameterTypeKindTimestamp:
			type.kind = MADQueryValueKindTimestamp; type.offsetAware = NO; break;
		case MADQLParameterTypeKindTimestamptz:
			type.kind = MADQueryValueKindTimestamp; type.offsetAware = YES; break;
	}
	return type;
}

#pragma mark - Engine interface

NS_ASSUME_NONNULL_BEGIN

@interface MADQLBindingEngine : NSObject

@property (strong, nonatomic, nullable) MADQLStatement *statement;
@property (strong, nonatomic, nullable) NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings;
@property (strong, nonatomic, nullable) id<MADQLSourceCatalog> catalog;

@property (strong, nonatomic) NSMutableArray<MADQLDiagnostic *> *diagnostics;
@property (strong, nonatomic) NSMutableArray<NSString *> *warnings;
@property (strong, nonatomic) NSMutableSet<NSString *> *warningSet;
@property (strong, nonatomic) NSMutableDictionary<NSString *, MADQLBoundNode *> *nodesByID;
@property (strong, nonatomic) NSMutableArray<MADQLBoundNode *> *allNodes;
@property (strong, nonatomic) NSMutableDictionary<NSString *, MADQLBoundNode *> *boundNodeByQueryID;
@property (strong, nonatomic) NSMutableDictionary<NSString *, MADQLSelectQuery *> *queryByNodeID;
@property (strong, nonatomic) NSMutableArray<MADQLSelectQuery *> *allQueries;
@property (strong, nonatomic) NSMutableDictionary<NSString *, NSNumber *> *bindingState;
@property (strong, nonatomic) NSMutableArray<NSString *> *bindingStack;
@property (strong, nonatomic) NSMutableSet<NSString *> *reportedCyclePaths;
@property (strong, nonatomic) NSMutableDictionary<NSString *, MADQLParameterDeclaration *> *parametersByFold;
@property (strong, nonatomic) NSMutableDictionary<NSString *, NSArray<MADQLTableInfo *> *> *tablesBySource;
@property (strong, nonatomic) NSMutableSet<NSString *> *catalogFailedSources;
@property (strong, nonatomic) NSMutableDictionary<NSString *, MADQLTableInfo *> *tableInfoByInputKey;
@property (strong, nonatomic) NSMutableSet<NSValue *> *unresolvedInputs;
@property (strong, nonatomic) NSMutableArray<MADQLWithFrame *> *withDefinitionFrames;
@property (strong, nonatomic) NSMutableArray<MADQLWithCheckRecord *> *withDefinitionChecks;
@property (strong, nonatomic) NSMutableDictionary<NSString *, NSString *> *driverTokensBySource;
@property (strong, nonatomic) NSMutableDictionary<NSString *, NSArray<MADQueryColumn *> *> *columnsByNodeID;
@property (strong, nonatomic) NSMutableArray<NSString *> *checksPerformed;
@property (strong, nonatomic) NSMutableArray<NSString *> *checksPending;
@property (strong, nonatomic) NSMutableArray<MADQLBoundNode *> *orderedNodes;
@property (strong, nonatomic) NSMutableDictionary<NSString *, NSNumber *> *topoState;

- (MADQLBoundStatement *)runWithStatement:(nullable MADQLStatement *)statement
								 bindings:(nullable NSDictionary<NSString *, MADQLSourceDescriptor *> *)bindings
								  catalog:(nullable id<MADQLSourceCatalog>)catalog;

- (void)emitError:(NSString *)code
		   reason:(nullable NSString *)reason
		  detail:(NSString *)message
		   nodeID:(nullable NSString *)nodeID
	   identifier:(nullable NSString *)identifier
			 span:(nullable MADQLSpan *)span
	  relatedSpan:(nullable MADQLSpan *)relatedSpan;

- (void)emitError:(NSString *)code
		   reason:(nullable NSString *)reason
		  detail:(NSString *)message
		   nodeID:(nullable NSString *)nodeID
		 nodePath:(nullable NSString *)nodePath
	   identifier:(nullable NSString *)identifier
			 span:(nullable MADQLSpan *)span
	  relatedSpan:(nullable MADQLSpan *)relatedSpan;

@end

NS_ASSUME_NONNULL_END

// Internal method declarations so calls can appear in any order.
@interface MADQLBindingEngine ()
- (void)prepareParameters;
- (void)collectQueriesInto:(NSMutableArray<MADQLSelectQuery *> *)queries
				 traversal:(NSMutableArray<NSNumber *> *)traversal
					  seen:(NSMutableSet<NSValue *> *)seen
				 fromQuery:(nullable MADQLSelectQuery *)query;
- (void)collectQueriesFromQueryForAssign:(nullable MADQLSelectQuery *)query
								 queries:(NSMutableArray<MADQLSelectQuery *> *)queries
							   traversal:(NSMutableArray<NSNumber *> *)traversal
									seen:(NSMutableSet<NSValue *> *)seen;
- (void)collectQueriesFromRelationForAssign:(nullable MADQLRelation *)relation
									queries:(NSMutableArray<MADQLSelectQuery *> *)queries
								  traversal:(NSMutableArray<NSNumber *> *)traversal
									   seen:(NSMutableSet<NSValue *> *)seen;
- (void)assignNodeIDs;
- (nullable MADQLSelectQuery *)queryForNodeID:(nullable NSString *)nodeID;
- (nullable MADQLWithBinding *)visibleWithNamed:(MADQLIdentifier *)identifier
										  inEnv:(NSDictionary<NSString *, MADQLWithBinding *> *)env;
- (nullable MADQLWithReservation *)reservedWithNamed:(MADQLIdentifier *)identifier
									   inReservations:(NSDictionary<NSString *, MADQLWithReservation *> *)reservations;
- (nullable MADQLWithFrame *)activeFrameForListOwner:(NSString *)listOwnerNodeID;
- (nullable MADQLBoundNode *)bindQuery:(MADQLSelectQuery *)query
							 outerWith:(NSDictionary<NSString *, MADQLWithBinding *> *)outerWith
						   reservations:(NSDictionary<NSString *, MADQLWithReservation *> *)reservations
							   nameHint:(nullable NSString *)nameHint
								 isRoot:(BOOL)isRoot;
- (NSArray<MADQLBoundInput *> *)collectInputsFromRelation:(MADQLRelation *)relation
													state:(MADQLQueryState *)state;
- (MADQLBoundInput *)bindTableRelation:(MADQLRelation *)relation state:(MADQLQueryState *)state;
- (MADQLBoundInput *)bindDerivedRelation:(MADQLRelation *)relation state:(MADQLQueryState *)state;
- (nullable MADQLTableInfo *)resolveCatalogTableForSource:(NSString *)sourceName
										   physicalIdents:(NSArray<MADQLIdentifier *> *)physicalIdents
											physicalTexts:(NSArray<NSString *> *)physicalTexts
												   nodeID:(NSString *)nodeID
												   span:(nullable MADQLSpan *)span
											   identifier:(nullable NSString *)identifier;
- (nullable NSArray<MADQLTableInfo *> *)tablesForSourceName:(NSString *)sourceName
													   span:(nullable MADQLSpan *)span
													 nodeID:(nullable NSString *)nodeID
												 identifier:(nullable NSString *)identifier;
- (nullable MADQLBinderType *)bindExpression:(MADQLExpression *)expression
									 context:(MADQLExprContext *)context;
- (nullable MADQLBoundInput *)matchingAliasIdentifier:(MADQLIdentifier *)identifier
											  inInputs:(NSArray<MADQLBoundInput *> *)inputs;
- (nullable MADQLSourceDescriptor *)sourceDescriptorForIdentifier:(MADQLIdentifier *)identifier
													  matchedName:(NSString * _Nullable * _Nullable)matchedName
														ambiguous:(BOOL *)ambiguous
															found:(BOOL *)found;
- (nullable MADQLResolvedField *)resolveFieldIdentifier:(MADQLIdentifier *)fieldIdentifier
												inInput:(MADQLBoundInput *)input
												  state:(MADQLQueryState *)state
												   span:(nullable MADQLSpan *)fallbackSpan;
- (nullable MADQLResolvedField *)resolveBareFieldIdentifier:(MADQLIdentifier *)identifier
													inInputs:(NSArray<MADQLBoundInput *> *)inputs
													   state:(MADQLQueryState *)state
														span:(nullable MADQLSpan *)fallbackSpan;
- (nullable MADQLResolvedField *)resolveQualifiedPath:(NSArray<MADQLIdentifier *> *)components
											 inInputs:(NSArray<MADQLBoundInput *> *)inputs
												state:(MADQLQueryState *)state
												 span:(nullable MADQLSpan *)fallbackSpan;
- (nullable MADQLResolvedField *)resolveFullTablePath:(NSArray<MADQLIdentifier *> *)components
											   inInputs:(NSArray<MADQLBoundInput *> *)inputs
												  state:(MADQLQueryState *)state
												   span:(MADQLSpan *)span
										   aliasMatched:(BOOL)aliasMatched;
- (nullable MADQLFieldInfo *)catalogFieldMatchIdentifier:(MADQLIdentifier *)identifier
												 inTable:(MADQLTableInfo *)table
											   ambiguous:(BOOL *)ambiguous;
- (NSDictionary<NSString *, MADQLBoundOutput *> *)outputsDictionaryForNode:(MADQLBoundNode *)node;
- (MADQLExprContext *)childContextFrom:(MADQLExprContext *)context
						 allowAggregate:(BOOL)allowAggregate
						  inAggregate:(BOOL)inAggregate;
- (MADQLBinderType *)typeForParameterDeclaration:(MADQLParameterDeclaration *)declaration;
- (MADQLBinderType *)typeForLiteralExpression:(MADQLExpression *)expression
									  context:(MADQLExprContext *)context;
- (MADQLBinderType *)inferCommonTypeForTypes:(NSArray<MADQLBinderType *> *)types
										span:(MADQLSpan *)span
								   construct:(NSString *)construct
									 context:(MADQLExprContext *)context;
- (NSArray<NSString *> *)lineageForBoundReferenceExpression:(MADQLExpression *)expression
													 state:(MADQLQueryState *)state;
- (void)collectLineagesFromExpression:(MADQLExpression *)expression
								state:(MADQLQueryState *)state
								 into:(NSMutableArray<NSString *> *)lineage
								 seen:(NSMutableSet<NSString *> *)seen;
- (void)applyResolvedField:(MADQLResolvedField *)resolved
		  toBoundOrderKey:(MADQLBoundOrderKey *)bound
				 sourceKey:(MADQLOrderKey *)key
					 state:(MADQLQueryState *)state;
- (void)collectInputsInRelation:(nullable MADQLRelation *)relation
						  state:(MADQLQueryState *)state
						   into:(NSMutableArray<MADQLBoundInput *> *)result;
- (void)collectComparisonStringsInExpression:(MADQLExpression *)expression
									   left:(NSSet<NSString *> *)leftAliases
									  right:(NSSet<NSString *> *)rightAliases
									links:(NSMutableArray<NSString *> *)links
							  hasEquality:(BOOL *)hasEquality;
- (void)analyzeJoinRelation:(nullable MADQLRelation *)relation
					  state:(MADQLQueryState *)state
				   measures:(nullable NSString *)measureText;
- (BOOL)isDerivedOrWithInput:(MADQLBoundInput *)input;
- (BOOL)isInputUnresolved:(MADQLBoundInput *)input;
- (void)markInputUnresolved:(MADQLBoundInput *)input;
- (nullable MADQLTableInfo *)tableInfoForInput:(MADQLBoundInput *)input node:(MADQLBoundNode *)node;
- (NSString *)inputKeyForInput:(MADQLBoundInput *)input node:(MADQLBoundNode *)node;
- (NSArray<NSString *> *)physicalLineageForInput:(MADQLBoundInput *)input fieldName:(NSString *)fieldName;
- (NSArray<NSString *> *)lineageForChildOutput:(MADQLBoundOutput *)output childNode:(MADQLBoundNode *)child;
- (nullable MADQLBoundOutput *)matchOutputForIdentifier:(MADQLIdentifier *)identifier
											 inOutputs:(NSArray<MADQLBoundOutput *> *)outputs;
- (BOOL)checkComparisonLeft:(MADQLBinderType *)left
					  right:(MADQLBinderType *)right
					   span:(nullable MADQLSpan *)span
					context:(MADQLExprContext *)context;
- (void)requireBooleanType:(MADQLBinderType *)type
			 forExpression:(MADQLExpression *)expression
					clause:(NSString *)clause
				   context:(MADQLExprContext *)context;
- (nullable NSArray<MADQLSelectItem *> *)expandStarItem:(MADQLSelectItem *)item state:(MADQLQueryState *)state;
- (MADQLSelectItem *)generatedStarItemForInput:(MADQLBoundInput *)input fieldName:(NSString *)fieldName span:(MADQLSpan *)span;
- (void)validateGroupedExpression:(MADQLExpression *)expression
				  groupSignatures:(NSSet<NSString *> *)groupSignatures
							state:(MADQLQueryState *)state;
- (MADQLBoundOrderKey *)bindOrderKey:(MADQLOrderKey *)key state:(MADQLQueryState *)state;
- (MADQLBoundOrderKey *)bindCompoundOrderKey:(MADQLOrderKey *)key node:(MADQLBoundNode *)node;
- (void)bindSetQuery:(MADQLSelectQuery *)query node:(MADQLBoundNode *)node state:(MADQLQueryState *)state;
- (nullable MADQLBinderType *)commonSetTypeForLeft:(MADQLBinderType *)left
											 right:(MADQLBinderType *)right
											span:(nullable MADQLSpan *)span
										   nodeID:(NSString *)nodeID
									   identifier:(nullable NSString *)identifier;
- (void)validateReportGroupKeysForState:(MADQLQueryState *)state;
- (BOOL)queryIsPushableSourceLocal:(MADQLQueryState *)state;
- (MADQueryValueKind)kindForInputAlias:(nullable NSString *)inputAlias
							 fieldName:(nullable NSString *)fieldName
								 state:(MADQLQueryState *)state;
- (BOOL)expressionReferencesNumberField:(nullable MADQLExpression *)expression state:(MADQLQueryState *)state;
- (BOOL)sqliteQueryReferencesNumberField:(MADQLQueryState *)state;
- (BOOL)isPushableBooleanExpression:(MADQLExpression *)expression;
- (BOOL)isPushableOperand:(MADQLExpression *)expression;
- (BOOL)allJoinExpressionsPushableInRelation:(nullable MADQLRelation *)relation;
- (BOOL)relationContainsJoin:(nullable MADQLRelation *)relation;
- (void)lowerPhysicalInputsForLocalNode:(MADQLBoundNode *)node state:(MADQLQueryState *)state;
- (void)collectReferencedFieldsFromExpression:(MADQLExpression *)expression
										 input:(MADQLBoundInput *)input
										fields:(NSMutableArray<NSString *> *)fields
										  seen:(NSMutableSet<NSString *> *)seen;
- (NSArray<NSString *> *)referencedFieldsForInput:(MADQLBoundInput *)input state:(MADQLQueryState *)state;
- (void)collectJoinOnExpressions:(nullable MADQLRelation *)relation into:(NSMutableArray<MADQLExpression *> *)expressions;
- (void)analyzeJoinRisksForState:(MADQLQueryState *)state;
- (void)addWarningString:(NSString *)warning toNode:(nullable MADQLBoundNode *)node;
- (void)computeReachabilityAndOrderFromRoot:(MADQLBoundNode *)root;
- (void)visitTopoNode:(NSString *)nodeID stack:(NSMutableArray<NSString *> *)stack;
- (void)emitCyclePath:(NSString *)path span:(nullable MADQLSpan *)span querySymbol:(nullable NSString *)symbol;
- (void)rebuildColumnsForNode:(MADQLBoundNode *)node;
@end

#pragma mark - Engine implementation

@implementation MADQLBindingEngine

- (instancetype)init {
	if (self = [super init]) {
		_diagnostics = [NSMutableArray array];
		_warnings = [NSMutableArray array];
		_warningSet = [NSMutableSet set];
		_nodesByID = [NSMutableDictionary dictionary];
		_allNodes = [NSMutableArray array];
		_boundNodeByQueryID = [NSMutableDictionary dictionary];
		_queryByNodeID = [NSMutableDictionary dictionary];
		_allQueries = [NSMutableArray array];
		_bindingState = [NSMutableDictionary dictionary];
		_bindingStack = [NSMutableArray array];
		_reportedCyclePaths = [NSMutableSet set];
		_parametersByFold = [NSMutableDictionary dictionary];
		_tablesBySource = [NSMutableDictionary dictionary];
		_catalogFailedSources = [NSMutableSet set];
		_tableInfoByInputKey = [NSMutableDictionary dictionary];
		_unresolvedInputs = [NSMutableSet set];
		_withDefinitionFrames = [NSMutableArray array];
		_withDefinitionChecks = [NSMutableArray array];
		_driverTokensBySource = [NSMutableDictionary dictionary];
		_columnsByNodeID = [NSMutableDictionary dictionary];
		_checksPerformed = [NSMutableArray array];
		_checksPending = [NSMutableArray array];
		_orderedNodes = [NSMutableArray array];
		_topoState = [NSMutableDictionary dictionary];
	}
	return self;
}

#pragma mark Diagnostics and warnings

- (void)emitError:(NSString *)code
		   reason:(nullable NSString *)reason
		  detail:(NSString *)message
		   nodeID:(nullable NSString *)nodeID
	   identifier:(nullable NSString *)identifier
			 span:(nullable MADQLSpan *)span
	  relatedSpan:(nullable MADQLSpan *)relatedSpan {
	[self emitError: code reason: reason detail: message nodeID: nodeID nodePath: nodeID
		 identifier: identifier span: span relatedSpan: relatedSpan];
}

- (void)emitError:(NSString *)code
		   reason:(nullable NSString *)reason
		  detail:(NSString *)message
		   nodeID:(nullable NSString *)nodeID
		 nodePath:(nullable NSString *)nodePath
	   identifier:(nullable NSString *)identifier
			 span:(nullable MADQLSpan *)span
	  relatedSpan:(nullable MADQLSpan *)relatedSpan {
	NSString *base = code;
	if ([base hasPrefix: @"E_"]) base = [base substringFromIndex: 2];
	NSString *messageId = [@"madql." stringByAppendingString: base.lowercaseString];
	MADQLDiagnostic *diagnostic = [[MADQLDiagnostic alloc] initWithCode: code
																message: message
															  messageId: messageId
																   span: span
															  arguments: @[]];
	diagnostic.reason = reason;
	diagnostic.phase = @"bind";
	diagnostic.severity = @"error";
	diagnostic.querySymbol = nodeID;
	diagnostic.nodePath = nodePath ?: nodeID;
	diagnostic.identifier = identifier;
	diagnostic.relatedSpan = relatedSpan;
	[self.diagnostics addObject: diagnostic];
}

- (void)addWarningString:(NSString *)warning toNode:(nullable MADQLBoundNode *)node {
	if (warning.length == 0) return;
	if (node != nil && ![node.warnings containsObject: warning]) {
		node.warnings = (NSArray<NSString *> * _Nonnull)[node.warnings arrayByAddingObject: warning];
	}
	if (![self.warningSet containsObject: warning]) {
		[self.warningSet addObject: warning];
		[self.warnings addObject: warning];
	}
}

- (void)emitCyclePath:(NSString *)path span:(nullable MADQLSpan *)span querySymbol:(nullable NSString *)symbol {
	if (path.length == 0) return;
	if ([self.reportedCyclePaths containsObject: path]) return;
	[self.reportedCyclePaths addObject: path];
	NSString *message = [NSString stringWithFormat: @"The query graph contains a cycle: %@.", path];
	[self emitError: @"E_CYCLE" reason: @"query_cycle" detail: message
			 nodeID: symbol nodePath: path identifier: nil span: span relatedSpan: nil];
}

#pragma mark Entry point

- (MADQLBoundStatement *)runWithStatement:(nullable MADQLStatement *)statement
								 bindings:(nullable NSDictionary<NSString *, MADQLSourceDescriptor *> *)bindings
								  catalog:(nullable id<MADQLSourceCatalog>)catalog {
	self.statement = statement;
	self.bindings = bindings;
	self.catalog = catalog;
	[self.checksPerformed addObject: @"grammar"];
	[self.checksPerformed addObject: @"symbols"];
	[self.checksPerformed addObject: @"references"];
	[self.checksPerformed addObject: @"outputs"];
	if (bindings != nil) [self.checksPerformed addObject: @"bindings"];
	if (catalog != nil) [self.checksPerformed addObject: @"catalog"];
	if (catalog == nil) {
		[self.checksPending addObject: @"physical-field"];
		[self.checksPending addObject: @"field-types"];
	}

	MADQLStatement *sourceStatement = [[MADQLStatement alloc] init];
	if (statement != nil) sourceStatement = statement;

	if (statement == nil) {
		[self emitError: @"E_INPUT" reason: @"missing_statement"
				detail: @"No MADQL statement was supplied." nodeID: nil identifier: nil
				   span: nil relatedSpan: nil];
		self.checksPerformed = [NSMutableArray array];
		MADQLBoundStatement *result = [[MADQLBoundStatement alloc] init];
		result.statement = sourceStatement;
		result.rootNodeID = @"";
		result.nodesByID = @{};
		result.orderedNodes = @[];
		result.columnsByNodeID = @{};
		result.diagnostics = [self.diagnostics copy];
		result.warnings = @[];
		result.checksPerformed = @[];
		result.checksPending = [self.checksPending copy];
		result.catalogChecked = NO;
		return result;
	}
	self.statement = sourceStatement;

	[self prepareParameters];

	MADQLSelectQuery *rootQuery = sourceStatement.rootQuery;
	if (rootQuery == nil) {
		[self emitError: @"E_INPUT" reason: @"missing_query"
				detail: @"The statement has no root query." nodeID: nil identifier: nil
				   span: sourceStatement.span relatedSpan: nil];
		MADQLBoundStatement *result = [[MADQLBoundStatement alloc] init];
		result.statement = sourceStatement;
		result.rootNodeID = @"";
		result.nodesByID = @{};
		result.orderedNodes = @[];
		result.columnsByNodeID = @{};
		result.diagnostics = [self.diagnostics copy];
		result.warnings = [self.warnings copy];
		result.checksPerformed = [self.checksPerformed copy];
		result.checksPending = [self.checksPending copy];
		result.catalogChecked = (catalog != nil);
		return result;
	}

	[self assignNodeIDs];
	MADQLBoundNode *rootNode = [self bindQuery: rootQuery
									 outerWith: @{}
								   reservations: @{}
									   nameHint: @"root"
										 isRoot: YES];
	if (rootNode == nil) {
		MADQLBoundStatement *result = [[MADQLBoundStatement alloc] init];
		result.statement = sourceStatement;
		result.rootNodeID = rootQuery.nodeID ?: @"";
		result.nodesByID = [self.nodesByID copy];
		result.orderedNodes = @[];
		result.columnsByNodeID = [self.columnsByNodeID copy];
		result.diagnostics = [self.diagnostics copy];
		result.warnings = [self.warnings copy];
		result.checksPerformed = [self.checksPerformed copy];
		result.checksPending = [self.checksPending copy];
		result.catalogChecked = (catalog != nil);
		return result;
	}

	[self computeReachabilityAndOrderFromRoot: rootNode];

	// Warn once for every WITH definition that no reachable node uses.
	for (MADQLWithCheckRecord *record in self.withDefinitionChecks) {
		MADQLBoundNode *definitionNode = self.nodesByID[record.nodeID];
		if (definitionNode != nil && !definitionNode.reachable) {
			NSString *warning = [NSString stringWithFormat: @"WITH definition '%@' is declared but never used.", record.name];
			[self addWarningString: warning toNode: definitionNode];
		}
	}

	// Independent source reads are not one transaction.
	NSMutableSet<NSString *> *reachableSources = [NSMutableSet set];
	for (MADQLBoundNode *node in self.allNodes) {
		NSString *sourceName = node.sourceName;
		if (node.reachable && sourceName.length > 0) [reachableSources addObject: sourceName];
	}
	if (reachableSources.count > 1) {
		[self addWarningString: @"The sources are independent reads, not one transaction; the result is not a consistent snapshot across sources."
					   toNode: nil];
	}

	// Make sure every created node publishes ordered columns.
	for (MADQLBoundNode *node in self.allNodes) {
		[self rebuildColumnsForNode: node];
	}

	MADQLBoundStatement *result = [[MADQLBoundStatement alloc] init];
	result.statement = sourceStatement;
	result.rootNodeID = rootNode.nodeID;
	result.nodesByID = [self.nodesByID copy];
	result.orderedNodes = [self.orderedNodes copy];
	result.columnsByNodeID = [self.columnsByNodeID copy];
	result.diagnostics = [self.diagnostics copy];
	result.warnings = [self.warnings copy];
	result.checksPerformed = [self.checksPerformed copy];
	result.checksPending = [self.checksPending copy];
	result.catalogChecked = (catalog != nil);
	return result;
}

#pragma mark Parameters

- (void)prepareParameters {
	MADQLSpan *statementSpan = self.statement.span;
	for (MADQLParameterDeclaration *declaration in self.statement.parameters) {
		NSString *name = declaration.name.text ?: @"";
		MADQLSpan *span = declaration.name.span ?: declaration.span ?: statementSpan;
		NSString *fold = MADQLFoldASCII(name);
		MADQLParameterDeclaration *existing = self.parametersByFold[fold];
		if (existing != nil) {
			[self emitError: @"E_DUPLICATE" reason: @"duplicate_parameter"
					detail: [NSString stringWithFormat: @"The parameter '%@' is declared more than once.", name]
					 nodeID: nil identifier: name span: span
				relatedSpan: existing.name.span ?: existing.span];
		} else if (name.length > 0) {
			self.parametersByFold[fold] = declaration;
		}
		if (declaration.typeKind == MADQLParameterTypeKindDecimal) {
			if (declaration.precision < 1 || declaration.precision > 38) {
				[self emitError: @"E_TYPE" reason: @"invalid_decimal_precision"
						detail: [NSString stringWithFormat: @"DECIMAL precision must be between 1 and 38, not %lu.",
								  (unsigned long)declaration.precision]
						 nodeID: nil identifier: name span: span relatedSpan: nil];
			}
			if (declaration.scale > declaration.precision) {
				[self emitError: @"E_TYPE" reason: @"invalid_decimal_scale"
						detail: [NSString stringWithFormat: @"DECIMAL scale %lu must not exceed precision %lu.",
								  (unsigned long)declaration.scale, (unsigned long)declaration.precision]
						 nodeID: nil identifier: name span: span relatedSpan: nil];
			}
		}
	}
}

#pragma mark Query pre-pass and node IDs

- (void)assignNodeIDs {
	NSMutableArray<NSNumber *> *traversal = [NSMutableArray array];
	NSMutableSet<NSValue *> *seen = [NSMutableSet set];
	NSMutableArray<MADQLSelectQuery *> *queries = [NSMutableArray array];
	[self collectQueriesInto: queries traversal: traversal seen: seen fromQuery: self.statement.rootQuery];
	NSArray<MADQLSelectQuery *> *sorted = [queries sortedArrayUsingComparator: ^NSComparisonResult(MADQLSelectQuery *a, MADQLSelectQuery *b) {
		MADQLSpan *as = a.span;
		MADQLSpan *bs = b.span;
		BOOL ah = (as != nil && as.startByte != NSNotFound);
		BOOL bh = (bs != nil && bs.startByte != NSNotFound);
		if (ah != bh) return ah ? NSOrderedAscending : NSOrderedDescending;
		if (ah && bh) {
			if (as.startByte != bs.startByte) return as.startByte < bs.startByte ? NSOrderedAscending : NSOrderedDescending;
			// Containers that begin at the same byte (a compound query and its
			// leftmost arm, with or without redundant enclosing parentheses) sort
			// before the contained arm by longer end byte.  This keeps node IDs
			// stable when canonical text omits redundant parentheses.
			if (as.endByte != bs.endByte) return as.endByte > bs.endByte ? NSOrderedAscending : NSOrderedDescending;
		}
		NSUInteger ai = [queries indexOfObjectIdenticalTo: a];
		NSUInteger bi = [queries indexOfObjectIdenticalTo: b];
		if (ai == bi) return NSOrderedSame;
		return ai < bi ? NSOrderedAscending : NSOrderedDescending;
	}];
	self.allQueries = [sorted mutableCopy];
	self.queryByNodeID = [NSMutableDictionary dictionary];
	for (NSUInteger i = 0; i < sorted.count; i++) {
		MADQLSelectQuery *query = sorted[i];
		NSString *nodeID = [NSString stringWithFormat: @"q%lu", (unsigned long)i];
		query.nodeID = nodeID;
		self.queryByNodeID[nodeID] = query;
	}
}

- (void)collectQueriesInto:(NSMutableArray<MADQLSelectQuery *> *)queries
				 traversal:(NSMutableArray<NSNumber *> *)traversal
					  seen:(NSMutableSet<NSValue *> *)seen
				 fromQuery:(nullable MADQLSelectQuery *)query {
	if (query == nil) return;
	NSValue *key = [NSValue valueWithPointer: (__bridge const void *)query];
	if ([seen containsObject: key]) return;
	[seen addObject: key];
	[queries addObject: (MADQLSelectQuery * _Nonnull)query];
	[traversal addObject: @(traversal.count)];
	for (MADQLWithDefinition *definition in query.withDefinitions) {
		[self collectQueriesFromQueryForAssign: definition.query queries: queries traversal: traversal seen: seen];
	}
	if (query.isSetQuery) {
		if (query.setLeft != nil) {
			[self collectQueriesFromQueryForAssign: query.setLeft queries: queries traversal: traversal seen: seen];
		}
		if (query.setRight != nil) {
			[self collectQueriesFromQueryForAssign: query.setRight queries: queries traversal: traversal seen: seen];
		}
	}
	[self collectQueriesFromRelationForAssign: query.fromRelation queries: queries traversal: traversal seen: seen];
}

- (void)collectQueriesFromQueryForAssign:(nullable MADQLSelectQuery *)query
								 queries:(NSMutableArray<MADQLSelectQuery *> *)queries
							   traversal:(NSMutableArray<NSNumber *> *)traversal
									seen:(NSMutableSet<NSValue *> *)seen {
	if (query == nil) return;
	NSValue *key = [NSValue valueWithPointer: (__bridge const void *)query];
	if ([seen containsObject: key]) return;
	[seen addObject: key];
	[queries addObject: (MADQLSelectQuery * _Nonnull)query];
	[traversal addObject: @(traversal.count)];
	for (MADQLWithDefinition *definition in query.withDefinitions) {
		[self collectQueriesFromQueryForAssign: definition.query queries: queries traversal: traversal seen: seen];
	}
	if (query.isSetQuery) {
		if (query.setLeft != nil) {
			[self collectQueriesFromQueryForAssign: query.setLeft queries: queries traversal: traversal seen: seen];
		}
		if (query.setRight != nil) {
			[self collectQueriesFromQueryForAssign: query.setRight queries: queries traversal: traversal seen: seen];
		}
	}
	[self collectQueriesFromRelationForAssign: query.fromRelation queries: queries traversal: traversal seen: seen];
}

- (void)collectQueriesFromRelationForAssign:(nullable MADQLRelation *)relation
									queries:(NSMutableArray<MADQLSelectQuery *> *)queries
								  traversal:(NSMutableArray<NSNumber *> *)traversal
									   seen:(NSMutableSet<NSValue *> *)seen {
	if (relation == nil) return;
	if (relation.kind == MADQLRelationKindDerived) {
		if (relation.query != nil) {
			[self collectQueriesFromQueryForAssign: relation.query queries: queries traversal: traversal seen: seen];
		}
	} else if (relation.kind == MADQLRelationKindJoin) {
		[self collectQueriesFromRelationForAssign: relation.left queries: queries traversal: traversal seen: seen];
		[self collectQueriesFromRelationForAssign: relation.right queries: queries traversal: traversal seen: seen];
	}
}

- (nullable MADQLSelectQuery *)queryForNodeID:(nullable NSString *)nodeID {
	if (nodeID.length == 0) return nil;
	return self.queryByNodeID[(NSString * _Nonnull)nodeID];
}

#pragma mark WITH scope lookup

- (nullable MADQLWithBinding *)visibleWithNamed:(MADQLIdentifier *)identifier
										  inEnv:(NSDictionary<NSString *, MADQLWithBinding *> *)env {
	if (identifier == nil) return nil;
	MADQLWithBinding *binding = env[MADQLFoldASCII(identifier.text ?: @"")];
	if (binding == nil) return nil;
	if (identifier.quoted) {
		return MADQLExactEqual(binding.name, identifier.text) ? binding : nil;
	}
	return binding;
}

- (nullable MADQLWithReservation *)reservedWithNamed:(MADQLIdentifier *)identifier
									   inReservations:(NSDictionary<NSString *, MADQLWithReservation *> *)reservations {
	if (identifier == nil) return nil;
	MADQLWithReservation *reservation = reservations[MADQLFoldASCII(identifier.text ?: @"")];
	if (reservation == nil) return nil;
	if (identifier.quoted) {
		return MADQLExactEqual(reservation.name, identifier.text) ? reservation : nil;
	}
	return reservation;
}

- (nullable MADQLWithFrame *)activeFrameForListOwner:(NSString *)listOwnerNodeID {
	for (NSInteger i = (NSInteger)self.withDefinitionFrames.count - 1; i >= 0; i--) {
		MADQLWithFrame *frame = self.withDefinitionFrames[(NSUInteger)i];
		if ([frame.listOwnerNodeID isEqualToString: listOwnerNodeID]) return frame;
	}
	return nil;
}

#pragma mark Input helpers

- (NSString *)inputKeyForInput:(MADQLBoundInput *)input node:(MADQLBoundNode *)node {
	return [NSString stringWithFormat: @"%@#%lu", node.nodeID ?: @"", (unsigned long)input.index];
}

- (void)markInputUnresolved:(MADQLBoundInput *)input {
	if (input == nil) return;
	[self.unresolvedInputs addObject: [NSValue valueWithPointer: (__bridge const void *)input]];
}

- (BOOL)isInputUnresolved:(MADQLBoundInput *)input {
	if (input == nil) return YES;
	return [self.unresolvedInputs containsObject: [NSValue valueWithPointer: (__bridge const void *)input]];
}

- (BOOL)isDerivedOrWithInput:(MADQLBoundInput *)input {
	if (input == nil) return NO;
	if (input.withName != nil) return YES;
	if (input.relationKind == MADQLRelationKindDerived) return YES;
	if (input.relation != nil && input.relation.kind == MADQLRelationKindDerived) return YES;
	return NO;
}

- (nullable MADQLTableInfo *)tableInfoForInput:(MADQLBoundInput *)input node:(MADQLBoundNode *)node {
	if (input == nil || node == nil) return nil;
	return self.tableInfoByInputKey[[self inputKeyForInput: input node: node]];
}

- (NSArray<NSString *> *)physicalLineageForInput:(MADQLBoundInput *)input fieldName:(NSString *)fieldName {
	NSMutableArray<NSString *> *parts = [NSMutableArray array];
	if (input.sourceName.length > 0) [parts addObject: (NSString * _Nonnull)input.sourceName];
	if (input.physicalPathComponents.count > 0) {
		[parts addObjectsFromArray: input.physicalPathComponents];
	} else if (input.tablePath.count > 0) {
		[parts addObjectsFromArray: input.tablePath];
	}
	if (fieldName.length > 0) [parts addObject: fieldName];
	if (parts.count == 0) return @[];
	return @[ [parts componentsJoinedByString: @"."] ];
}

- (NSArray<NSString *> *)lineageForChildOutput:(MADQLBoundOutput *)output childNode:(MADQLBoundNode *)child {
	NSMutableArray<NSString *> *result = [NSMutableArray array];
	NSMutableSet<NSString *> *seen = [NSMutableSet set];
	if (child.nodeID.length > 0 && output.key.length > 0) {
		NSString *direct = [NSString stringWithFormat: @"%@.%@", child.nodeID, output.key];
		if (![seen containsObject: direct]) { [seen addObject: direct]; [result addObject: direct]; }
	}
	for (NSString *entry in output.lineage) {
		if (![seen containsObject: entry]) { [seen addObject: entry]; [result addObject: entry]; }
	}
	return result;
}

- (nullable MADQLBoundOutput *)matchOutputForIdentifier:(MADQLIdentifier *)identifier
											 inOutputs:(NSArray<MADQLBoundOutput *> *)outputs {
	if (identifier == nil) return nil;
	for (MADQLBoundOutput *output in outputs) {
		if (MADQLSpellingMatchesIdentifier(output.key, identifier)) return output;
	}
	return nil;
}

- (nullable MADQLBoundInput *)matchingAliasIdentifier:(MADQLIdentifier *)identifier
											  inInputs:(NSArray<MADQLBoundInput *> *)inputs {
	if (identifier == nil) return nil;
	for (MADQLBoundInput *input in inputs) {
		if (MADQLSpellingMatchesIdentifier(input.alias, identifier)) return input;
	}
	return nil;
}

- (NSDictionary<NSString *, MADQLBoundOutput *> *)outputsDictionaryForNode:(MADQLBoundNode *)node {
	NSMutableDictionary<NSString *, MADQLBoundOutput *> *dictionary = [NSMutableDictionary dictionary];
	for (MADQLBoundOutput *output in node.outputs) {
		if (output.key.length > 0) dictionary[output.key] = output;
	}
	return dictionary;
}

#pragma mark Expression resolution helpers

- (nullable MADQLFieldInfo *)catalogFieldMatchIdentifier:(MADQLIdentifier *)identifier
												 inTable:(MADQLTableInfo *)table
											   ambiguous:(BOOL *)ambiguous {
	MADQLFieldInfo *found = nil;
	NSUInteger count = 0;
	for (MADQLFieldInfo *field in table.fields) {
		if (MADQLSpellingMatchesIdentifier(field.name, identifier)) {
			count++;
			if (count == 1) found = field;
		}
	}
	if (ambiguous) *ambiguous = (count > 1);
	return count == 1 ? found : nil;
}

- (nullable MADQLResolvedField *)resolveFieldIdentifier:(MADQLIdentifier *)fieldIdentifier
												inInput:(MADQLBoundInput *)input
												  state:(MADQLQueryState *)state
												   span:(nullable MADQLSpan *)fallbackSpan {
	MADQLResolvedField *resolved = [[MADQLResolvedField alloc] init];
	resolved.input = input;
	resolved.alias = input.alias;
	resolved.fieldName = fieldIdentifier.text ?: @"";
	resolved.kind = MADQueryValueKindUnknown;
	resolved.scale = 0;
	resolved.nullable = YES;
	MADQLSpan *span = fallbackSpan ?: fieldIdentifier.span ?: state.node.span;

	if ([self isInputUnresolved: input]) {
		resolved.unresolved = YES;
		resolved.lineage = [self physicalLineageForInput: input fieldName: resolved.fieldName];
		return resolved;
	}

	if ([self isDerivedOrWithInput: input]) {
		MADQLBoundNode *child = input.upstreamNodeID.length > 0 ? self.nodesByID[(NSString * _Nonnull)input.upstreamNodeID] : nil;
		if (child == nil) {
			resolved.unresolved = YES;
			resolved.lineage = [self physicalLineageForInput: input fieldName: resolved.fieldName];
			return resolved;
		}
		MADQLBoundOutput *match = [self matchOutputForIdentifier: fieldIdentifier inOutputs: child.outputs];
		if (match == nil) {
			if (child.outputs.count == 0) {
				resolved.unresolved = YES;
				return resolved;
			}
			NSMutableArray<NSString *> *keys = [NSMutableArray array];
			for (MADQLBoundOutput *output in child.outputs) [keys addObject: output.key];
			NSString *display = [NSString stringWithFormat: @"%@.%@", input.alias, fieldIdentifier.text ?: @""];
			NSString *message = [NSString stringWithFormat:
				@"%@ is not available here. The child %@ returns %@. Add %@ to its SELECT list.",
				display, input.alias, MADQLFormatList(keys), fieldIdentifier.text ?: @""];
			[self emitError: @"E_FIELD" reason: @"not_projected" detail: message
					 nodeID: state.node.nodeID identifier: fieldIdentifier.text span: span relatedSpan: child.span];
			return resolved;
		}
		resolved.fieldName = match.key;
		resolved.kind = match.kind;
		resolved.scale = match.scale;
		resolved.nullable = match.nullable;
		resolved.lineage = [self lineageForChildOutput: match childNode: child];
		return resolved;
	}

	// Physical table input.
	MADQLTableInfo *table = [self tableInfoForInput: input node: state.node];
	if (self.catalog != nil && input.sourceName.length > 0) {
		if (table == nil) {
			resolved.unresolved = YES;
			return resolved;
		}
		BOOL ambiguous = NO;
		MADQLFieldInfo *field = [self catalogFieldMatchIdentifier: fieldIdentifier inTable: table ambiguous: &ambiguous];
		if (field == nil) {
			if (ambiguous) {
				[self emitError: @"E_FIELD" reason: @"ambiguous_field"
						detail: [NSString stringWithFormat: @"The field '%@' matches more than one column in table '%@'; quote the exact spelling or use a distinct alias.",
								  fieldIdentifier.text ?: @"", table.name]
						 nodeID: state.node.nodeID identifier: fieldIdentifier.text span: span relatedSpan: nil];
			} else {
				[self emitError: @"E_FIELD" reason: @"unknown_field"
						detail: [NSString stringWithFormat: @"The field '%@' does not exist in table '%@' of source '%@'.",
								  fieldIdentifier.text ?: @"", table.name, input.sourceName]
						 nodeID: state.node.nodeID identifier: fieldIdentifier.text span: span relatedSpan: nil];
			}
			return resolved;
		}
		resolved.fieldName = field.name;
		resolved.kind = field.kind;
		resolved.scale = (field.kind == MADQueryValueKindNumber) ? MADQLScaleFromTypeName(field.typeName) : 0;
		resolved.nullable = YES;
		resolved.offsetAware = (field.kind == MADQueryValueKindTimestamp) && MADQLTypeNameIsOffsetAware(field.typeName);
		resolved.lineage = [self physicalLineageForInput: input fieldName: field.name];
		return resolved;
	}

	// Structural binding without a resolved catalog: leave the field pending.
	resolved.fieldName = fieldIdentifier.text ?: @"";
	resolved.kind = MADQueryValueKindUnknown;
	resolved.scale = 0;
	resolved.nullable = YES;
	resolved.lineage = [self physicalLineageForInput: input fieldName: resolved.fieldName];
	return resolved;
}

- (nullable MADQLResolvedField *)resolveBareFieldIdentifier:(MADQLIdentifier *)identifier
													inInputs:(NSArray<MADQLBoundInput *> *)inputs
													   state:(MADQLQueryState *)state
														span:(nullable MADQLSpan *)fallbackSpan {
	MADQLSpan *span = fallbackSpan ?: identifier.span ?: state.node.span;
	if (inputs.count == 0) {
		[self emitError: @"E_FIELD" reason: @"unknown_field"
				detail: [NSString stringWithFormat: @"The field '%@' cannot be resolved because the SELECT has no inputs.",
						  identifier.text ?: @""]
				 nodeID: state.node.nodeID identifier: identifier.text span: span relatedSpan: nil];
		return nil;
	}
	if (inputs.count == 1) {
		return [self resolveFieldIdentifier: identifier inInput: inputs.firstObject state: state span: span];
	}

	NSMutableArray<MADQLBoundInput *> *supplying = [NSMutableArray array];
	BOOL hasUnknownPhysical = NO;
	BOOL ambiguousInsideInput = NO;
	for (MADQLBoundInput *input in inputs) {
		if ([self isInputUnresolved: input]) {
			hasUnknownPhysical = YES;
			continue;
		}
		if ([self isDerivedOrWithInput: input]) {
			MADQLBoundNode *child = input.upstreamNodeID.length > 0 ? self.nodesByID[(NSString * _Nonnull)input.upstreamNodeID] : nil;
			if (child == nil) { hasUnknownPhysical = YES; continue; }
			if (child.outputs.count == 0) { hasUnknownPhysical = YES; continue; }
			if ([self matchOutputForIdentifier: identifier inOutputs: child.outputs] != nil) {
				[supplying addObject: input];
			}
			continue;
		}
		MADQLTableInfo *table = [self tableInfoForInput: input node: state.node];
		if (self.catalog == nil || input.sourceName.length == 0 || table == nil) {
			hasUnknownPhysical = YES;
			continue;
		}
		BOOL ambiguous = NO;
		MADQLFieldInfo *field = [self catalogFieldMatchIdentifier: identifier inTable: table ambiguous: &ambiguous];
		if (ambiguous) { ambiguousInsideInput = YES; }
		if (field != nil) [supplying addObject: input];
	}

	if (ambiguousInsideInput) {
		[self emitError: @"E_FIELD" reason: @"ambiguous_field"
				detail: [NSString stringWithFormat: @"The field '%@' matches more than one column; quote the exact spelling or qualify it with an alias.",
						  identifier.text ?: @""]
				 nodeID: state.node.nodeID identifier: identifier.text span: span relatedSpan: nil];
		return nil;
	}
	if (supplying.count > 1) {
		[self emitError: @"E_FIELD" reason: @"ambiguous_field"
				detail: [NSString stringWithFormat: @"The field '%@' is ambiguous; qualify it with an alias.",
						  identifier.text ?: @""]
				 nodeID: state.node.nodeID identifier: identifier.text span: span relatedSpan: nil];
		return nil;
	}
	if (supplying.count == 1) {
		if (hasUnknownPhysical) {
			// A physical input whose columns cannot be inspected could also
			// supply the field; only bind when exactly one input is proven.
			[self emitError: @"E_FIELD" reason: @"ambiguous_field"
					detail: [NSString stringWithFormat: @"The field '%@' is ambiguous; qualify it with an alias.",
							  identifier.text ?: @""]
					 nodeID: state.node.nodeID identifier: identifier.text span: span relatedSpan: nil];
			return nil;
		}
		return [self resolveFieldIdentifier: identifier inInput: supplying.firstObject state: state span: span];
	}
	if (hasUnknownPhysical) {
		[self emitError: @"E_FIELD" reason: @"ambiguous_field"
				detail: [NSString stringWithFormat: @"The field '%@' is ambiguous; qualify it with an alias.",
						  identifier.text ?: @""]
				 nodeID: state.node.nodeID identifier: identifier.text span: span relatedSpan: nil];
		return nil;
	}
	[self emitError: @"E_FIELD" reason: @"unknown_field"
			detail: [NSString stringWithFormat: @"The field '%@' is not supplied by any input in this SELECT.",
					  identifier.text ?: @""]
			 nodeID: state.node.nodeID identifier: identifier.text span: span relatedSpan: nil];
	return nil;
}

- (nullable MADQLResolvedField *)resolveQualifiedPath:(NSArray<MADQLIdentifier *> *)components
											 inInputs:(NSArray<MADQLBoundInput *> *)inputs
												state:(MADQLQueryState *)state
												 span:(nullable MADQLSpan *)fallbackSpan {
	if (components.count < 2) return nil;
	MADQLIdentifier *first = components.firstObject;
	MADQLSpan *span = fallbackSpan ?: first.span ?: state.node.span;
	MADQLBoundInput *aliasMatch = [self matchingAliasIdentifier: first inInputs: inputs];
	if (aliasMatch != nil) {
		if (components.count == 2) {
			return [self resolveFieldIdentifier: components[1] inInput: aliasMatch state: state span: span];
		}
		// A qualified path longer than alias.field can still be a full written
		// table path for an unaliased input.  Try that before rejecting.
		MADQLResolvedField *full = [self resolveFullTablePath: components inInputs: inputs state: state span: span aliasMatched: YES];
		if (full != nil) return full;
		NSMutableArray<NSString *> *texts = [NSMutableArray array];
		for (MADQLIdentifier *component in components) [texts addObject: component.text ?: @""];
		[self emitError: @"E_FIELD" reason: @"unknown_field"
				detail: [NSString stringWithFormat: @"The reference '%@' has too many qualifiers for input '%@'; use %@.field.",
						  [texts componentsJoinedByString: @"."], aliasMatch.alias, aliasMatch.alias]
				 nodeID: state.node.nodeID identifier: [texts componentsJoinedByString: @"."] span: span relatedSpan: nil];
		return nil;
	}
	MADQLResolvedField *full = [self resolveFullTablePath: components inInputs: inputs state: state span: span aliasMatched: NO];
	if (full != nil) return full;
	[self emitError: @"E_REFERENCE" reason: @"unknown_alias"
			detail: [NSString stringWithFormat: @"The input alias '%@' is not defined in this SELECT.", first.text ?: @""]
			 nodeID: state.node.nodeID identifier: first.text span: span relatedSpan: nil];
	return nil;
}

- (nullable MADQLResolvedField *)resolveFullTablePath:(NSArray<MADQLIdentifier *> *)components
											   inInputs:(NSArray<MADQLBoundInput *> *)inputs
												  state:(MADQLQueryState *)state
												   span:(MADQLSpan *)span
										   aliasMatched:(BOOL)aliasMatched {
	NSMutableArray<MADQLBoundInput *> *matches = [NSMutableArray array];
	for (MADQLBoundInput *input in inputs) {
		if (input.explicitAlias) continue;
		if (input.relation == nil || input.relation.kind != MADQLRelationKindTable) continue;
		if (input.withName != nil) continue;
		MADQLName *path = input.relation.path;
		NSArray<MADQLIdentifier *> *written = path.components;
		if (written.count == 0) {
			// Fallback to tablePath texts.
			NSMutableArray<MADQLIdentifier *> *synthetic = [NSMutableArray array];
			for (NSString *part in input.tablePath) {
				[synthetic addObject: [[MADQLIdentifier alloc] initWithText: part quoted: NO span: input.span]];
			}
			written = synthetic;
		}
		if (components.count != written.count + 1) continue;
		BOOL matchesAll = YES;
		for (NSUInteger i = 0; i < written.count; i++) {
			if (!MADQLIdentifiersMatch(components[i], written[i])) { matchesAll = NO; break; }
		}
		if (matchesAll) [matches addObject: input];
	}
	if (matches.count == 0) return nil;
	if (matches.count > 1) {
		if (!aliasMatched) {
			NSMutableArray<NSString *> *texts = [NSMutableArray array];
			for (MADQLIdentifier *component in components) [texts addObject: component.text ?: @""];
			[self emitError: @"E_FIELD" reason: @"ambiguous_field"
					detail: [NSString stringWithFormat: @"The qualified reference '%@' matches more than one input; use an alias.",
							  [texts componentsJoinedByString: @"."]]
					 nodeID: state.node.nodeID identifier: [texts componentsJoinedByString: @"."] span: span relatedSpan: nil];
			return nil;
		}
		return nil;
	}
	return [self resolveFieldIdentifier: components.lastObject inInput: matches.firstObject state: state span: span];
}

#pragma mark FROM/JOIN input binding

- (nullable MADQLSourceDescriptor *)sourceDescriptorForIdentifier:(MADQLIdentifier *)identifier
													  matchedName:(NSString * _Nullable * _Nullable)matchedName
														ambiguous:(BOOL *)ambiguous
															found:(BOOL *)found {
	if (ambiguous) *ambiguous = NO;
	if (found) *found = NO;
	if (matchedName) *matchedName = nil;
	if (self.bindings == nil || identifier == nil) return nil;
	NSMutableDictionary<NSString *, MADQLSourceDescriptor *> *matches = [NSMutableDictionary dictionary];
	for (NSString *key in self.bindings) {
		MADQLSourceDescriptor *descriptor = self.bindings[key];
		BOOL keyMatch = identifier.quoted ? MADQLExactEqual(key, identifier.text) : MADQLFoldEqual(key, identifier.text);
		BOOL nameMatch = descriptor.logicalName.length > 0 &&
			(identifier.quoted ? MADQLExactEqual(descriptor.logicalName, identifier.text) :
								 MADQLFoldEqual(descriptor.logicalName, identifier.text));
		if (keyMatch || nameMatch) matches[key] = descriptor;
	}
	if (matches.count == 0) return nil;
	if (matches.count > 1) {
		if (ambiguous) *ambiguous = YES;
		return nil;
	}
	NSString *key = matches.allKeys.firstObject;
	MADQLSourceDescriptor *descriptor = matches[key];
	if (found) *found = YES;
	if (matchedName) *matchedName = descriptor.logicalName.length > 0 ? descriptor.logicalName : key;
	return descriptor;
}

- (nullable NSArray<MADQLTableInfo *> *)tablesForSourceName:(NSString *)sourceName
													   span:(nullable MADQLSpan *)span
													 nodeID:(nullable NSString *)nodeID
												 identifier:(nullable NSString *)identifier {
	if (self.catalog == nil || sourceName.length == 0) return @[];
	NSArray<MADQLTableInfo *> *cached = self.tablesBySource[sourceName];
	if (cached != nil) return cached;
	NSError *error = nil;
	NSArray<MADQLTableInfo *> *tables = [self.catalog tablesForSourceNamed: sourceName error: &error];
	if (tables == nil) {
		if (![self.catalogFailedSources containsObject: sourceName]) {
			[self.catalogFailedSources addObject: sourceName];
			[self emitError: @"E_SOURCE" reason: @"catalog_unavailable"
					detail: [NSString stringWithFormat: @"The catalog of source '%@' could not be read: %@",
							  sourceName, error.localizedDescription ?: @"unknown error"]
					 nodeID: nodeID identifier: identifier ?: sourceName span: span relatedSpan: nil];
		}
		return nil;
	}
	self.tablesBySource[sourceName] = tables;
	return tables;
}

- (nullable MADQLTableInfo *)resolveCatalogTableForSource:(NSString *)sourceName
										   physicalIdents:(NSArray<MADQLIdentifier *> *)physicalIdents
											physicalTexts:(NSArray<NSString *> *)physicalTexts
												   nodeID:(NSString *)nodeID
												   span:(nullable MADQLSpan *)span
											   identifier:(nullable NSString *)identifier {
	NSArray<MADQLTableInfo *> *tables = [self tablesForSourceName: sourceName span: span nodeID: nodeID identifier: identifier];
	if (tables == nil) return nil;
	if (physicalIdents.count == 1) {
		MADQLIdentifier *id = physicalIdents.firstObject;
		MADQLTableInfo *found = nil;
		NSUInteger count = 0;
		NSString *driverToken = self.driverTokensBySource[sourceName];
		NSString *defaultSchema = nil;
		if ([driverToken isEqualToString: @"sqlserver"] || [driverToken isEqualToString: @"tds"]) {
			defaultSchema = @"dbo";
		} else if ([driverToken isEqualToString: @"postgres"]) {
			defaultSchema = @"public";
		}
		for (MADQLTableInfo *table in tables) {
			BOOL matches = MADQLSpellingMatchesIdentifier(table.name, id);
			// Catalog captures qualify non-default tables with a schema prefix
			// (for example SQL Server "dbo.Invoice" or PostgreSQL
			// "public.Invoice").  An unqualified reference names the source's
			// default schema; match that suffix without weakening schema-qualified
			// or quoted references.
			if (!matches && defaultSchema.length > 0) {
				NSString *prefix = [defaultSchema stringByAppendingString: @"."];
				if (table.name.length > prefix.length &&
					MADQLFoldEqual([table.name substringToIndex: prefix.length], prefix)) {
					NSString *base = [table.name substringFromIndex: prefix.length];
					matches = id.quoted ? MADQLExactEqual(base, id.text) : MADQLFoldEqual(base, id.text);
				}
			}
			if (matches) {
				count++;
				if (count == 1) found = table;
			}
		}
		if (count > 1) {
			[self emitError: @"E_BINDING" reason: @"ambiguous_table"
					detail: [NSString stringWithFormat: @"The table '%@' matches more than one table in source '%@'; quote the exact table name.",
							  id.text ?: @"", sourceName]
					 nodeID: nodeID identifier: id.text ?: identifier span: span relatedSpan: nil];
			return nil;
		}
		if (count == 0) {
			[self emitError: @"E_BINDING" reason: @"unknown_table"
					detail: [NSString stringWithFormat: @"The table '%@' was not found in source '%@'.",
							  id.text ?: @"", sourceName]
					 nodeID: nodeID identifier: id.text ?: identifier span: span relatedSpan: nil];
			return nil;
		}
		return found;
	}
	NSString *joined = [physicalTexts componentsJoinedByString: @"."];
	BOOL anyQuoted = NO;
	for (MADQLIdentifier *id in physicalIdents) if (id.quoted) anyQuoted = YES;
	NSString *driverToken = self.driverTokensBySource[sourceName];
	NSString *defaultSchema = nil;
	if ([driverToken isEqualToString: @"sqlserver"] || [driverToken isEqualToString: @"tds"]) {
		defaultSchema = @"dbo";
	} else if ([driverToken isEqualToString: @"postgres"]) {
		defaultSchema = @"public";
	}
	BOOL defaultSchemaPrefix = NO;
	NSString *suffixJoined = nil;
	BOOL suffixAnyQuoted = NO;
	if (defaultSchema.length > 0 && physicalIdents.count >= 2) {
		MADQLIdentifier *first = physicalIdents.firstObject;
		defaultSchemaPrefix = first.quoted ? MADQLExactEqual(defaultSchema, first.text)
										   : MADQLFoldEqual(defaultSchema, first.text);
		if (defaultSchemaPrefix) {
			NSArray<NSString *> *restTexts = [physicalTexts subarrayWithRange: NSMakeRange(1, physicalTexts.count - 1)];
			suffixJoined = [restTexts componentsJoinedByString: @"."];
			for (NSUInteger i = 1; i < physicalIdents.count; i++) {
				if (physicalIdents[i].quoted) suffixAnyQuoted = YES;
			}
		}
	}
	MADQLTableInfo *found = nil;
	NSUInteger count = 0;
	for (MADQLTableInfo *table in tables) {
		BOOL match = anyQuoted ? MADQLExactEqual(table.name, joined) : MADQLFoldEqual(table.name, joined);
		if (!match && defaultSchemaPrefix && suffixJoined.length > 0) {
			// A captured public/default-schema table is stored unqualified; an
			// explicitly schema-qualified reference to that same default schema
			// still names it.  Preserve exactness when any suffix component was quoted.
			match = suffixAnyQuoted ? MADQLExactEqual(table.name, suffixJoined)
									: MADQLFoldEqual(table.name, suffixJoined);
		}
		if (match) {
			count++;
			if (count == 1) found = table;
		}
	}
	if (count > 1) {
		[self emitError: @"E_BINDING" reason: @"ambiguous_table"
				detail: [NSString stringWithFormat: @"The table '%@' matches more than one table in source '%@'.",
						  joined, sourceName]
				 nodeID: nodeID identifier: joined span: span relatedSpan: nil];
		return nil;
	}
	if (count == 1) return found;
	[self emitError: @"E_BINDING" reason: @"unresolved_catalog"
			detail: [NSString stringWithFormat: @"The catalog for source '%@' cannot resolve the schema-qualified table '%@'.",
					  sourceName, joined]
			 nodeID: nodeID identifier: joined span: span relatedSpan: nil];
	return nil;
}

- (MADQLBoundInput *)bindDerivedRelation:(MADQLRelation *)relation state:(MADQLQueryState *)state {
	MADQLBoundInput *input = [[MADQLBoundInput alloc] init];
	input.index = state.nextInputIndex++;
	input.relation = relation;
	input.span = relation.span ?: state.query.span ?: state.node.span;
	input.relationKind = MADQLRelationKindDerived;
	input.isDerived = YES;
	input.physicalPathComponents = @[];
	input.tablePath = @[];
	MADQLIdentifier *aliasToken = relation.alias;
	BOOL hasAlias = (aliasToken != nil && aliasToken.text.length > 0);
	input.explicitAlias = YES;
	input.declaredAlias = hasAlias ? aliasToken : nil;
	if (relation.query == nil) {
		[self emitError: @"E_SYNTAX" reason: @"expected_token"
				detail: @"A derived relation requires a SELECT query."
				 nodeID: state.node.nodeID identifier: nil span: input.span relatedSpan: nil];
		input.alias = hasAlias ? aliasToken.text : @"_derived";
		relation.effectiveAlias = input.alias;
		[self markInputUnresolved: input];
		return input;
	}
	if (!hasAlias) {
		[self emitError: @"E_SYNTAX" reason: @"expected_token"
				detail: @"A derived relation requires an alias."
				 nodeID: state.node.nodeID identifier: nil span: input.span relatedSpan: nil];
	}
	NSString *alias = hasAlias ? aliasToken.text : (relation.query.nodeID ?: @"_derived");
	input.alias = alias;
	relation.effectiveAlias = alias;
	MADQLBoundNode *childNode = [self bindQuery: relation.query
									  outerWith: state.outerWith
									reservations: state.reservations
										nameHint: alias
										 isRoot: NO];
	if (childNode != nil) {
		input.upstreamNodeID = childNode.nodeID;
		input.upstreamOutputsByKey = [self outputsDictionaryForNode: childNode];
	}
	if (childNode == nil || childNode.outputs.count == 0 || childNode == state.node) {
		[self markInputUnresolved: input];
	}
	return input;
}

- (MADQLBoundInput *)bindTableRelation:(MADQLRelation *)relation state:(MADQLQueryState *)state {
	MADQLBoundInput *input = [[MADQLBoundInput alloc] init];
	input.index = state.nextInputIndex++;
	input.relation = relation;
	input.relationKind = MADQLRelationKindTable;
	MADQLName *path = relation.path;
	NSArray<MADQLIdentifier *> *components = path.components ?: @[];
	input.span = relation.span ?: path.span ?: state.node.span;
	MADQLIdentifier *aliasToken = relation.alias;
	BOOL hasAliasToken = (aliasToken != nil && aliasToken.text.length > 0);
	BOOL explicitAlias = hasAliasToken || relation.aliasWasExplicit;
	input.explicitAlias = explicitAlias;
	input.declaredAlias = hasAliasToken ? aliasToken : nil;

	if (components.count == 0) {
		[self emitError: @"E_SYNTAX" reason: @"expected_token"
				detail: @"A relation requires a table name."
				 nodeID: state.node.nodeID identifier: nil span: input.span relatedSpan: nil];
		input.alias = hasAliasToken ? aliasToken.text : @"_invalid";
		input.physicalPathComponents = @[];
		input.tablePath = @[];
		relation.effectiveAlias = input.alias;
		[self markInputUnresolved: input];
		return input;
	}

	MADQLIdentifier *first = components.firstObject;
	if (components.count == 1) {
		MADQLWithBinding *withBinding = [self visibleWithNamed: first inEnv: state.outerWith];
		if (withBinding != nil) {
			input.alias = hasAliasToken ? aliasToken.text : (first.text ?: @"");
			input.withName = withBinding.name;
			input.isDerived = YES;
			input.upstreamNodeID = withBinding.nodeID;
			input.sourceName = nil;
			input.physicalPathComponents = @[];
			input.tablePath = @[ first.text ?: @"" ];
			MADQLBoundNode *definitionNode = withBinding.nodeID.length > 0 ? self.nodesByID[withBinding.nodeID] : nil;
			if (definitionNode != nil) input.upstreamOutputsByKey = [self outputsDictionaryForNode: definitionNode];
			if (definitionNode == nil || definitionNode.outputs.count == 0) [self markInputUnresolved: input];
			relation.effectiveAlias = input.alias;
			return input;
		}
		MADQLWithReservation *reservation = [self reservedWithNamed: first inReservations: state.reservations];
		if (reservation != nil) {
			MADQLWithFrame *frame = [self activeFrameForListOwner: reservation.listOwnerNodeID];
			if (frame != nil) {
				BOOL isSelf = [reservation.nodeID isEqualToString: frame.definitionNodeID];
				if (isSelf) {
					NSString *pathText = [NSString stringWithFormat: @"%@ -> %@",
										  frame.definitionNodeID ?: @"?", reservation.nodeID ?: @"?"];
					[self emitError: @"E_CYCLE" reason: @"query_cycle"
							detail: [NSString stringWithFormat: @"The WITH definition '%@' references itself.", reservation.name]
							 nodeID: state.node.nodeID nodePath: pathText identifier: reservation.name
							   span: first.span ?: input.span relatedSpan: nil];
				} else if (reservation.position > frame.position) {
					[self emitError: @"E_REFERENCE" reason: @"forward_reference"
							detail: [NSString stringWithFormat: @"The WITH definition '%@' references '%@' before it is defined.",
									  frame.definitionName, reservation.name]
							 nodeID: state.node.nodeID identifier: reservation.name
							   span: first.span ?: input.span relatedSpan: nil];
				} else {
					[self emitError: @"E_REFERENCE" reason: @"missing_with"
							detail: [NSString stringWithFormat: @"The WITH name '%@' is not visible here.", reservation.name]
							 nodeID: state.node.nodeID identifier: reservation.name
							   span: first.span ?: input.span relatedSpan: nil];
				}
				input.alias = hasAliasToken ? aliasToken.text : (first.text ?: @"");
				input.withName = reservation.name;
				input.isDerived = YES;
				input.upstreamNodeID = nil;
				input.sourceName = nil;
				input.physicalPathComponents = @[];
				input.tablePath = @[ first.text ?: @"" ];
				relation.effectiveAlias = input.alias;
				[self markInputUnresolved: input];
				return input;
			}
		}

		// A single-name physical relation needs a unique/default source.
		NSString *physicalText = first.text ?: @"";
		NSArray<NSString *> *physicalTexts = @[ physicalText ];
		NSString *sourceName = nil;
		MADQLSourceDescriptor *descriptor = nil;
		BOOL unresolved = NO;
		if (self.bindings == nil) {
			sourceName = nil;
		} else if (self.bindings.count == 0) {
			[self emitError: @"E_BINDING" reason: @"missing_source"
					detail: [NSString stringWithFormat: @"The source for table '%@' is not bound. Bind a single source or qualify the table as <source>.%@.",
							  physicalText, physicalText]
					 nodeID: state.node.nodeID identifier: physicalText
					   span: first.span ?: input.span relatedSpan: nil];
			unresolved = YES;
		} else if (self.bindings.count == 1) {
			NSString *key = self.bindings.allKeys.firstObject;
			descriptor = self.bindings[key];
			sourceName = descriptor.logicalName.length > 0 ? descriptor.logicalName : key;
			if (descriptor.driverToken.length > 0) self.driverTokensBySource[sourceName] = descriptor.driverToken;
		} else {
			[self emitError: @"E_BINDING" reason: @"ambiguous_source"
					detail: [NSString stringWithFormat: @"The table '%@' has no source nickname and %lu sources are bound; qualify it as <source>.%@.",
							  physicalText, (unsigned long)self.bindings.count, physicalText]
					 nodeID: state.node.nodeID identifier: physicalText
					   span: first.span ?: input.span relatedSpan: nil];
			unresolved = YES;
		}
		input.alias = hasAliasToken ? aliasToken.text : physicalText;
		input.sourceName = sourceName;
		input.physicalPathComponents = physicalTexts;
		input.tablePath = physicalTexts;
		relation.effectiveAlias = input.alias;
		if (unresolved) [self markInputUnresolved: input];
		if (self.catalog != nil && self.bindings != nil && sourceName.length > 0 && !unresolved) {
			MADQLTableInfo *tableInfo = [self resolveCatalogTableForSource: sourceName
															 physicalIdents: @[ first ]
															  physicalTexts: physicalTexts
																	 nodeID: state.node.nodeID
																	   span: input.span
																 identifier: physicalText];
			if (tableInfo != nil) {
				self.tableInfoByInputKey[[self inputKeyForInput: input node: state.node]] = tableInfo;
			} else {
				[self markInputUnresolved: input];
			}
		}
		return input;
	}

	// Multi-component physical relation: nickname + table / schema.table / catalog.schema.table.
	NSMutableArray<NSString *> *allTexts = [NSMutableArray array];
	for (MADQLIdentifier *component in components) [allTexts addObject: component.text ?: @""];
	if (components.count > 4) {
		[self emitError: @"E_UNSUPPORTED" reason: @"unsupported_table_path"
				detail: [NSString stringWithFormat: @"A physical table path has at most four names; '%@' has %lu names.",
						  path.displayText ?: [allTexts componentsJoinedByString: @"."], (unsigned long)components.count]
				 nodeID: state.node.nodeID identifier: path.displayText span: path.span ?: input.span relatedSpan: nil];
		input.alias = hasAliasToken ? aliasToken.text : (allTexts.lastObject ?: @"");
		input.sourceName = first.text;
		input.physicalPathComponents = [allTexts subarrayWithRange: NSMakeRange(1, allTexts.count - 1)];
		input.tablePath = [allTexts copy];
		relation.effectiveAlias = input.alias;
		[self markInputUnresolved: input];
		return input;
	}
	NSArray<MADQLIdentifier *> *physicalIdents = [components subarrayWithRange: NSMakeRange(1, components.count - 1)];
	NSArray<NSString *> *physicalTexts = [allTexts subarrayWithRange: NSMakeRange(1, allTexts.count - 1)];
	NSString *sourceName = first.text ?: @"";
	BOOL unresolved = NO;
	if (self.bindings != nil) {
		BOOL ambiguous = NO;
		BOOL found = NO;
		NSString *matchedName = nil;
		MADQLSourceDescriptor *descriptor = [self sourceDescriptorForIdentifier: first
																  matchedName: &matchedName
																	ambiguous: &ambiguous
																		found: &found];
		if (found && descriptor != nil && matchedName.length > 0) {
			sourceName = matchedName;
			if (descriptor.driverToken.length > 0) self.driverTokensBySource[sourceName] = descriptor.driverToken;
		} else if (ambiguous) {
			[self emitError: @"E_BINDING" reason: @"ambiguous_source"
					detail: [NSString stringWithFormat: @"The source nickname '%@' matches more than one binding; quote the exact logical source name.", sourceName]
					 nodeID: state.node.nodeID identifier: sourceName
					   span: first.span ?: path.span ?: input.span relatedSpan: nil];
			unresolved = YES;
		} else {
			[self emitError: @"E_BINDING" reason: @"missing_source"
					detail: [NSString stringWithFormat: @"The source '%@' is not bound. Bind the logical source before execution.", sourceName]
					 nodeID: state.node.nodeID identifier: sourceName
					   span: first.span ?: path.span ?: input.span relatedSpan: nil];
			unresolved = YES;
		}
	}
	input.alias = hasAliasToken ? aliasToken.text : (physicalTexts.lastObject ?: @"");
	input.sourceName = sourceName;
	input.physicalPathComponents = physicalTexts;
	input.tablePath = [allTexts copy];
	relation.effectiveAlias = input.alias;
	if (unresolved) [self markInputUnresolved: input];
	if (self.catalog != nil && self.bindings != nil && sourceName.length > 0 && !unresolved) {
		NSString *joined = [physicalTexts componentsJoinedByString: @"."];
		MADQLTableInfo *tableInfo = [self resolveCatalogTableForSource: sourceName
														 physicalIdents: physicalIdents
														  physicalTexts: physicalTexts
																 nodeID: state.node.nodeID
																   span: path.span ?: input.span
															 identifier: joined];
		if (tableInfo != nil) {
			self.tableInfoByInputKey[[self inputKeyForInput: input node: state.node]] = tableInfo;
		} else {
			[self markInputUnresolved: input];
		}
	}
	return input;
}

- (NSArray<MADQLBoundInput *> *)collectInputsFromRelation:(MADQLRelation *)relation
													state:(MADQLQueryState *)state {
	if (relation == nil) return @[];
	if (relation.kind == MADQLRelationKindTable) {
		MADQLBoundInput *input = [self bindTableRelation: relation state: state];
		[state.inputs addObject: input];
		return @[ input ];
	}
	if (relation.kind == MADQLRelationKindDerived) {
		MADQLBoundInput *input = [self bindDerivedRelation: relation state: state];
		[state.inputs addObject: input];
		return @[ input ];
	}
	if (relation.kind == MADQLRelationKindJoin) {
		NSArray<MADQLBoundInput *> *left = [self collectInputsFromRelation: relation.left state: state];
		NSArray<MADQLBoundInput *> *right = [self collectInputsFromRelation: relation.right state: state];
		NSArray<MADQLBoundInput *> *subtree = [left arrayByAddingObjectsFromArray: right];
		if (relation.onExpression != nil) {
			MADQLExprContext *onContext = [[MADQLExprContext alloc] init];
			onContext.state = state;
			onContext.scopeInputs = subtree;
			onContext.clause = @"ON";
			onContext.allowAggregate = NO;
			onContext.inAggregate = NO;
			MADQLBinderType *type = [self bindExpression: relation.onExpression context: onContext];
			[self requireBooleanType: type forExpression: relation.onExpression clause: @"ON" context: onContext];
		} else {
			[self emitError: @"E_SYNTAX" reason: @"expected_token"
					detail: @"A JOIN requires an ON condition."
					 nodeID: state.node.nodeID identifier: nil
					   span: relation.span ?: state.node.span relatedSpan: nil];
		}
		return subtree;
	}
	return @[];
}

#pragma mark Expression binding

- (MADQLExprContext *)childContextFrom:(MADQLExprContext *)context
						 allowAggregate:(BOOL)allowAggregate
						  inAggregate:(BOOL)inAggregate {
	MADQLExprContext *child = [[MADQLExprContext alloc] init];
	child.state = context.state;
	child.scopeInputs = context.scopeInputs;
	child.clause = context.clause;
	child.allowAggregate = allowAggregate;
	child.inAggregate = inAggregate;
	return child;
}

- (void)requireBooleanType:(MADQLBinderType *)type
			 forExpression:(MADQLExpression *)expression
					clause:(NSString *)clause
				   context:(MADQLExprContext *)context {
	if (type == nil) return;
	if (type.kind == MADQueryValueKindBoolean || type.kind == MADQueryValueKindUnknown) return;
	if (type.kind == MADQueryValueKindNull && type.isNullLiteral) return;
	MADQLSpan *span = expression.span ?: context.state.node.span;
	[self emitError: @"E_TYPE" reason: @"type_mismatch"
			detail: [NSString stringWithFormat: @"The %@ condition must be boolean, not %@.",
					  clause, MADQueryValueTypeName(type.kind)]
			 nodeID: context.state.node.nodeID identifier: nil span: span relatedSpan: nil];
}

- (BOOL)checkComparisonLeft:(MADQLBinderType *)left
					  right:(MADQLBinderType *)right
					   span:(nullable MADQLSpan *)span
					context:(MADQLExprContext *)context {
	if (left == nil || right == nil) return YES;
	if (left.kind == MADQueryValueKindUnknown || right.kind == MADQueryValueKindUnknown) return YES;
	if ((left.kind == MADQueryValueKindNull && left.isNullLiteral) ||
		(right.kind == MADQueryValueKindNull && right.isNullLiteral)) return YES;
	if (MADQLIsNumericKind(left.kind) && MADQLIsNumericKind(right.kind)) return YES;
	if (left.kind == MADQueryValueKindBoolean && right.kind == MADQueryValueKindBoolean) return YES;
	if (MADQLIsTextualKind(left.kind) && MADQLIsTextualKind(right.kind)) {
		if (left.kind == MADQueryValueKindTimestamp && right.kind == MADQueryValueKindTimestamp &&
			left.offsetAware != right.offsetAware) {
			[self emitError: @"E_TYPE" reason: @"incompatible_types"
					detail: @"A wall-clock TIMESTAMP cannot be compared with an offset-aware TIMESTAMPTZ."
					 nodeID: context.state.node.nodeID identifier: nil
					   span: span ?: context.state.node.span relatedSpan: nil];
			return NO;
		}
		if (left.kind == MADQueryValueKindTimestamp && right.kind == MADQueryValueKindTimestamp &&
			left.offsetAware && right.offsetAware) {
			[self emitError: @"E_UNSUPPORTED" reason: @"temporal_offset_comparison"
					detail: @"Comparing offset-aware TIMESTAMPTZ values by instant is not available in this build; compare projected wall-clock values or use a derived query."
					 nodeID: context.state.node.nodeID identifier: nil
					   span: span ?: context.state.node.span relatedSpan: nil];
			return NO;
		}
		return YES;
	}
	[self emitError: @"E_TYPE" reason: @"incompatible_types"
			detail: [NSString stringWithFormat: @"The operands have incompatible types (%@ and %@).",
					  MADQueryValueTypeName(left.kind), MADQueryValueTypeName(right.kind)]
			 nodeID: context.state.node.nodeID identifier: nil
			   span: span ?: context.state.node.span relatedSpan: nil];
	return NO;
}

- (MADQLBinderType *)typeForParameterDeclaration:(MADQLParameterDeclaration *)declaration {
	MADQLBinderType *type = [[MADQLBinderType alloc] init];
	type.nullable = declaration.nullable;
	switch (declaration.typeKind) {
		case MADQLParameterTypeKindInteger:
			type.kind = MADQueryValueKindInteger; type.scale = 0; break;
		case MADQLParameterTypeKindDecimal:
			type.kind = MADQueryValueKindNumber; type.scale = (int16_t)MIN((NSUInteger)32767, declaration.scale); break;
		case MADQLParameterTypeKindText:
			type.kind = MADQueryValueKindText; break;
		case MADQLParameterTypeKindBoolean:
			type.kind = MADQueryValueKindBoolean; break;
		case MADQLParameterTypeKindDate:
			type.kind = MADQueryValueKindDate; break;
		case MADQLParameterTypeKindTime:
			type.kind = MADQueryValueKindTime; break;
		case MADQLParameterTypeKindTimestamp:
			type.kind = MADQueryValueKindTimestamp; type.offsetAware = NO; break;
		case MADQLParameterTypeKindTimestamptz:
			type.kind = MADQueryValueKindTimestamp; type.offsetAware = YES; break;
	}
	return type;
}

- (MADQLBinderType *)typeForLiteralExpression:(MADQLExpression *)expression
									  context:(MADQLExprContext *)context {
	MADQLBinderType *type = [[MADQLBinderType alloc] init];
	MADQLSpan *span = expression.span ?: context.state.node.span;
	switch (expression.literalKind) {
		case MADQLLiteralKindNull:
			return [MADQLBinderType nullLiteralType];
		case MADQLLiteralKindInteger: {
			NSString *text = expression.literalText ?: @"0";
			NSString *digits = text;
			NSMutableString *trimmed = [NSMutableString string];
			BOOL leading = YES;
			for (NSUInteger i = 0; i < digits.length; i++) {
				unichar c = [digits characterAtIndex: i];
				if (c == '0' && leading) continue;
				leading = NO;
				[trimmed appendFormat: @"%C", c];
			}
			if (trimmed.length == 0) trimmed = [NSMutableString stringWithString: @"0"];
			if (trimmed.length > 38) {
				[self emitError: @"E_UNREPRESENTABLE" reason: @"numeric_loss"
						detail: [NSString stringWithFormat: @"The numeric literal '%@' exceeds 38 digits of precision.", text]
						 nodeID: context.state.node.nodeID identifier: nil span: span relatedSpan: nil];
				type.kind = MADQueryValueKindUnknown;
				type.nullable = YES;
				return type;
			}
			BOOL fitsInteger = NO;
			if (trimmed.length < 19) {
				fitsInteger = YES;
			} else if (trimmed.length == 19) {
				fitsInteger = ([trimmed compare: @"9223372036854775807" options: NSLiteralSearch] != NSOrderedDescending);
			}
			if (fitsInteger) {
				type.kind = MADQueryValueKindInteger;
				type.scale = 0;
			} else {
				type.kind = MADQueryValueKindNumber;
				type.scale = 0;
			}
			return type;
		}
		case MADQLLiteralKindDecimal: {
			NSString *text = expression.literalText ?: @"0.0";
			NSRange dot = [text rangeOfString: @"."];
			NSUInteger scale = dot.location == NSNotFound ? 0 : text.length - dot.location - 1;
			NSUInteger digits = 0;
			BOOL leading = YES;
			for (NSUInteger i = 0; i < text.length; i++) {
				unichar c = [text characterAtIndex: i];
				if (c == '.') continue;
				if (c == '0' && leading && dot.location != NSNotFound && i < dot.location) continue;
				if (c == '0' && leading && dot.location == NSNotFound) continue;
				if (i < (dot.location == NSNotFound ? text.length : dot.location)) leading = NO;
				digits++;
			}
			if (scale > 38 || digits > 38) {
				[self emitError: @"E_UNREPRESENTABLE" reason: @"numeric_loss"
						detail: [NSString stringWithFormat: @"The decimal literal '%@' cannot be represented in DECIMAL(38,s).", text]
						 nodeID: context.state.node.nodeID identifier: nil span: span relatedSpan: nil];
				type.kind = MADQueryValueKindUnknown;
				type.nullable = YES;
				return type;
			}
			type.kind = MADQueryValueKindNumber;
			type.scale = (int16_t)scale;
			return type;
		}
		case MADQLLiteralKindString:
			type.kind = MADQueryValueKindText; return type;
		case MADQLLiteralKindBoolean:
			type.kind = MADQueryValueKindBoolean; return type;
		case MADQLLiteralKindDate: {
			if (!MADQLValidateDateText(expression.literalText ?: @"")) {
				[self emitError: @"E_TYPE" reason: @"invalid_temporal_literal"
						detail: [NSString stringWithFormat: @"The DATE literal '%@' is not a valid calendar date.",
								  expression.literalText ?: @""]
						 nodeID: context.state.node.nodeID identifier: nil span: span relatedSpan: nil];
				type.kind = MADQueryValueKindUnknown;
				type.nullable = YES;
				return type;
			}
			type.kind = MADQueryValueKindDate; return type;
		}
		case MADQLLiteralKindTime: {
			if (!MADQLValidateTimeText(expression.literalText ?: @"")) {
				[self emitError: @"E_TYPE" reason: @"invalid_temporal_literal"
						detail: [NSString stringWithFormat: @"The TIME literal '%@' is not a valid time.",
								  expression.literalText ?: @""]
						 nodeID: context.state.node.nodeID identifier: nil span: span relatedSpan: nil];
				type.kind = MADQueryValueKindUnknown;
				type.nullable = YES;
				return type;
			}
			type.kind = MADQueryValueKindTime; return type;
		}
		case MADQLLiteralKindTimestamp: {
			if (!MADQLValidateTimestampText(expression.literalText ?: @"", NO)) {
				[self emitError: @"E_TYPE" reason: @"invalid_temporal_literal"
						detail: [NSString stringWithFormat: @"The TIMESTAMP literal '%@' is not a valid wall-clock timestamp.",
								  expression.literalText ?: @""]
						 nodeID: context.state.node.nodeID identifier: nil span: span relatedSpan: nil];
				type.kind = MADQueryValueKindUnknown;
				type.nullable = YES;
				return type;
			}
			type.kind = MADQueryValueKindTimestamp; type.offsetAware = NO; return type;
		}
		case MADQLLiteralKindTimestamptz: {
			if (!MADQLValidateTimestampText(expression.literalText ?: @"", YES)) {
				[self emitError: @"E_TYPE" reason: @"invalid_temporal_literal"
						detail: [NSString stringWithFormat: @"The TIMESTAMPTZ literal '%@' is not a valid offset timestamp or offset.",
								  expression.literalText ?: @""]
						 nodeID: context.state.node.nodeID identifier: nil span: span relatedSpan: nil];
				type.kind = MADQueryValueKindUnknown;
				type.nullable = YES;
				return type;
			}
			type.kind = MADQueryValueKindTimestamp; type.offsetAware = YES; return type;
		}
	}
	type.kind = MADQueryValueKindUnknown;
	return type;
}

- (MADQLBinderType *)inferCommonTypeForTypes:(NSArray<MADQLBinderType *> *)types
										span:(MADQLSpan *)span
								   construct:(NSString *)construct
									 context:(MADQLExprContext *)context {
	NSMutableArray<MADQLBinderType *> *concrete = [NSMutableArray array];
	BOOL hasUnknown = NO;
	for (MADQLBinderType *type in types) {
		if (type.kind == MADQueryValueKindNull && type.isNullLiteral) continue;
		if (type.kind == MADQueryValueKindUnknown) { hasUnknown = YES; continue; }
		[concrete addObject: type];
	}
	if (concrete.count == 0) {
		if (hasUnknown) return [MADQLBinderType unknownType];
		[self emitError: @"E_TYPE" reason: @"untyped_null"
				detail: [NSString stringWithFormat: @"%@ requires a typed argument; untyped NULL alone is not allowed.", construct]
				 nodeID: context.state.node.nodeID identifier: nil span: span relatedSpan: nil];
		return [MADQLBinderType unknownType];
	}
	if (hasUnknown) return [MADQLBinderType unknownType];
	MADQueryValueKind kind = concrete.firstObject.kind;
	int16_t scale = 0;
	BOOL anyNumber = NO;
	BOOL anyInteger = NO;
	BOOL sawTimestamp = NO;
	BOOL offsetAware = NO;
	for (MADQLBinderType *type in concrete) {
		if (MADQLIsNumericKind(type.kind)) {
			if (type.kind == MADQueryValueKindNumber) { anyNumber = YES; scale = MAX(scale, type.scale); }
			else anyInteger = YES;
			continue;
		}
		if (type.kind != kind) {
			[self emitError: @"E_TYPE" reason: @"incompatible_types"
					detail: [NSString stringWithFormat: @"The arguments of %@ must have a common type; %@ and %@ differ.",
							  construct, MADQueryValueTypeName(kind), MADQueryValueTypeName(type.kind)]
					 nodeID: context.state.node.nodeID identifier: nil span: span relatedSpan: nil];
			return [MADQLBinderType unknownType];
		}
		if (type.kind == MADQueryValueKindTimestamp) {
			if (!sawTimestamp) {
				sawTimestamp = YES;
				offsetAware = type.offsetAware;
			} else if (type.offsetAware != offsetAware) {
				[self emitError: @"E_TYPE" reason: @"incompatible_types"
						detail: @"Cannot combine wall-clock TIMESTAMP and offset-aware TIMESTAMPTZ values."
						 nodeID: context.state.node.nodeID identifier: nil span: span relatedSpan: nil];
				return [MADQLBinderType unknownType];
			}
		}
	}
	if (anyNumber || anyInteger) {
		BOOL allNumeric = YES;
		for (MADQLBinderType *type in concrete) {
			if (!MADQLIsNumericKind(type.kind)) { allNumeric = NO; break; }
		}
		if (!allNumeric) {
			[self emitError: @"E_TYPE" reason: @"incompatible_types"
					detail: [NSString stringWithFormat: @"The arguments of %@ must have a common type; numeric and non-numeric values differ.", construct]
					 nodeID: context.state.node.nodeID identifier: nil span: span relatedSpan: nil];
			return [MADQLBinderType unknownType];
		}
		MADQLBinderType *result = [MADQLBinderType typeWithKind: (anyNumber ? MADQueryValueKindNumber : MADQueryValueKindInteger)
														 scale: (anyNumber ? scale : 0)
													  nullable: YES];
		return result;
	}
	MADQLBinderType *result = [MADQLBinderType typeWithKind: kind scale: 0 nullable: YES];
	result.offsetAware = offsetAware;
	return result;
}

- (nullable MADQLBinderType *)bindExpression:(MADQLExpression *)expression
									 context:(MADQLExprContext *)context {
	if (expression == nil) return [MADQLBinderType unknownType];
	MADQLSpan *span = expression.span ?: context.state.node.span;
	MADQLBoundNode *node = context.state.node;

	switch (expression.kind) {
		case MADQLExpressionKindReference: {
			MADQLName *name = expression.name;
			NSArray<MADQLIdentifier *> *components = name.components ?: @[];
			if (components.count == 0) {
				[self emitError: @"E_SYNTAX" reason: @"expected_token"
						detail: @"A reference requires a field name."
						 nodeID: node.nodeID identifier: nil span: span relatedSpan: nil];
				return [MADQLBinderType unknownType];
			}
			MADQLResolvedField *resolved = nil;
			if (components.count == 1) {
				resolved = [self resolveBareFieldIdentifier: components[0]
												   inInputs: context.scopeInputs
													  state: context.state
													   span: span];
			} else {
				resolved = [self resolveQualifiedPath: components
											 inInputs: context.scopeInputs
												state: context.state
												 span: span];
			}
			if (resolved == nil) {
				expression.referenceBindingKind = MADQLReferenceBindingKindNone;
				return [MADQLBinderType unknownType];
			}
			expression.referenceBindingKind = MADQLReferenceBindingKindInputField;
			expression.boundInputAlias = resolved.alias;
			expression.boundFieldName = resolved.fieldName;
			expression.boundOutputKey = nil;
			expression.boundOwnerNodeID = node.nodeID;
			MADQLBinderType *type = [[MADQLBinderType alloc] init];
			type.kind = resolved.kind;
			type.scale = resolved.scale;
			type.nullable = resolved.unresolved ? YES : resolved.nullable;
			type.offsetAware = resolved.offsetAware;
			return type;
		}
		case MADQLExpressionKindParameter: {
			NSString *name = expression.parameterName ?: @"";
			MADQLParameterDeclaration *declaration = self.parametersByFold[MADQLFoldASCII(name)];
			if (declaration == nil) {
				[self emitError: @"E_REFERENCE" reason: @"unknown_parameter"
						detail: [NSString stringWithFormat: @"The parameter ':%@' is not declared.", name]
						 nodeID: node.nodeID identifier: name span: span relatedSpan: nil];
				return [MADQLBinderType unknownType];
			}
			return [self typeForParameterDeclaration: declaration];
		}
		case MADQLExpressionKindLiteral:
			return [self typeForLiteralExpression: expression context: context];
		case MADQLExpressionKindUnary: {
			MADQLBinderType *operand = [self bindExpression: expression.operand context: context];
			if (expression.operation == MADQLExpressionOperatorUnaryMinus &&
				expression.operand.kind == MADQLExpressionKindLiteral &&
				expression.operand.literalKind == MADQLLiteralKindInteger &&
				[expression.operand.literalText isEqualToString: @"9223372036854775808"]) {
				return [MADQLBinderType typeWithKind: MADQueryValueKindInteger scale: 0
											nullable: operand.nullable];
			}
			if (operand.kind == MADQueryValueKindUnknown) return [MADQLBinderType unknownType];
			if (operand.kind == MADQueryValueKindNull && operand.isNullLiteral) return [MADQLBinderType nullLiteralType];
			if (!MADQLIsNumericKind(operand.kind)) {
				[self emitError: @"E_TYPE" reason: @"incompatible_types"
						detail: [NSString stringWithFormat: @"A unary sign requires a numeric operand, not %@.",
								  MADQueryValueTypeName(operand.kind)]
						 nodeID: node.nodeID identifier: nil span: span relatedSpan: nil];
				return [MADQLBinderType unknownType];
			}
			return [MADQLBinderType typeWithKind: operand.kind scale: operand.scale nullable: operand.nullable];
		}
		case MADQLExpressionKindBinary: {
			MADQLBinderType *left = [self bindExpression: expression.left context: context];
			MADQLBinderType *right = [self bindExpression: expression.right context: context];
			BOOL nullLeft = (left.kind == MADQueryValueKindNull && left.isNullLiteral);
			BOOL nullRight = (right.kind == MADQueryValueKindNull && right.isNullLiteral);
			BOOL knownBad = NO;
			if (!nullLeft && left.kind != MADQueryValueKindUnknown && !MADQLIsNumericKind(left.kind)) knownBad = YES;
			if (!nullRight && right.kind != MADQueryValueKindUnknown && !MADQLIsNumericKind(right.kind)) knownBad = YES;
			if (knownBad) {
				[self emitError: @"E_TYPE" reason: @"incompatible_types"
						detail: @"Arithmetic requires numeric operands."
						 nodeID: node.nodeID identifier: nil span: span relatedSpan: nil];
				return [MADQLBinderType unknownType];
			}
			if (left.kind == MADQueryValueKindUnknown || right.kind == MADQueryValueKindUnknown) {
				return [MADQLBinderType unknownType];
			}
			if (nullLeft && nullRight) return [MADQLBinderType nullLiteralType];
			if (nullLeft || nullRight) {
				MADQLBinderType *other = nullLeft ? right : left;
				if (expression.operation == MADQLExpressionOperatorRemainder &&
					other.kind != MADQueryValueKindUnknown && other.kind != MADQueryValueKindInteger) {
					[self emitError: @"E_TYPE" reason: @"incompatible_types"
							detail: @"Remainder requires integer operands."
							 nodeID: node.nodeID identifier: nil span: span relatedSpan: nil];
					return [MADQLBinderType unknownType];
				}
				return [MADQLBinderType typeWithKind: other.kind scale: other.scale nullable: YES];
			}
			MADQLExpressionOperator op = expression.operation;
			if (op == MADQLExpressionOperatorRemainder) {
				if (left.kind != MADQueryValueKindUnknown && left.kind != MADQueryValueKindInteger) {
					[self emitError: @"E_TYPE" reason: @"incompatible_types"
							detail: [NSString stringWithFormat: @"Remainder requires integer operands, not %@.",
									 MADQueryValueTypeName(left.kind)]
							 nodeID: node.nodeID identifier: nil span: span relatedSpan: nil];
					return [MADQLBinderType unknownType];
				}
				if (right.kind != MADQueryValueKindUnknown && right.kind != MADQueryValueKindInteger) {
					[self emitError: @"E_TYPE" reason: @"incompatible_types"
							detail: [NSString stringWithFormat: @"Remainder requires integer operands, not %@.",
									 MADQueryValueTypeName(right.kind)]
							 nodeID: node.nodeID identifier: nil span: span relatedSpan: nil];
					return [MADQLBinderType unknownType];
				}
				if (left.kind == MADQueryValueKindUnknown || right.kind == MADQueryValueKindUnknown) {
					return [MADQLBinderType unknownType];
				}
				return [MADQLBinderType typeWithKind: MADQueryValueKindInteger scale: 0
											nullable: left.nullable || right.nullable];
			}
			int16_t s1 = left.kind == MADQueryValueKindNumber ? left.scale : 0;
			int16_t s2 = right.kind == MADQueryValueKindNumber ? right.scale : 0;
			MADQueryValueKind kind = MADQueryValueKindInteger;
			int16_t scale = 0;
			BOOL nullable = left.nullable || right.nullable;
			if (op == MADQLExpressionOperatorDivide) {
				kind = MADQueryValueKindNumber;
				scale = MAX((int16_t)6, MAX(s1, s2));
			} else if (op == MADQLExpressionOperatorMultiply) {
				if (left.kind == MADQueryValueKindInteger && right.kind == MADQueryValueKindInteger) {
					kind = MADQueryValueKindInteger; scale = 0;
				} else {
					kind = MADQueryValueKindNumber; scale = (int16_t)(s1 + s2);
				}
			} else {
				if (left.kind == MADQueryValueKindInteger && right.kind == MADQueryValueKindInteger) {
					kind = MADQueryValueKindInteger; scale = 0;
				} else {
					kind = MADQueryValueKindNumber; scale = MAX(s1, s2);
				}
			}
			if (scale > 38) {
				[self emitError: @"E_UNREPRESENTABLE" reason: @"numeric_loss"
						detail: [NSString stringWithFormat: @"The arithmetic result requires scale %d; DECIMAL scale cannot exceed 38.", scale]
						 nodeID: node.nodeID identifier: nil span: span relatedSpan: nil];
				scale = 38;
			}
			return [MADQLBinderType typeWithKind: kind scale: scale nullable: nullable];
		}
		case MADQLExpressionKindComparison: {
			MADQLBinderType *left = [self bindExpression: expression.left context: context];
			MADQLBinderType *right = [self bindExpression: expression.right context: context];
			BOOL compatible = [self checkComparisonLeft: left right: right span: span context: context];
			BOOL nullable = !compatible || left.nullable || right.nullable ||
				left.kind == MADQueryValueKindUnknown || right.kind == MADQueryValueKindUnknown ||
				left.kind == MADQueryValueKindNull || right.kind == MADQueryValueKindNull;
			return [MADQLBinderType typeWithKind: MADQueryValueKindBoolean scale: 0 nullable: nullable];
		}
		case MADQLExpressionKindLogical: {
			MADQLBinderType *left = [self bindExpression: expression.left context: context];
			MADQLBinderType *right = [self bindExpression: expression.right context: context];
			BOOL leftBad = (left.kind != MADQueryValueKindBoolean && left.kind != MADQueryValueKindUnknown &&
							!(left.kind == MADQueryValueKindNull && left.isNullLiteral));
			BOOL rightBad = (right.kind != MADQueryValueKindBoolean && right.kind != MADQueryValueKindUnknown &&
							 !(right.kind == MADQueryValueKindNull && right.isNullLiteral));
			if (leftBad || rightBad) {
				[self emitError: @"E_TYPE" reason: @"type_mismatch"
						detail: @"The operands of a logical operator must be boolean."
						 nodeID: node.nodeID identifier: nil span: span relatedSpan: nil];
			}
			BOOL nullable = leftBad || rightBad || left.nullable || right.nullable ||
				left.kind == MADQueryValueKindUnknown || right.kind == MADQueryValueKindUnknown ||
				left.kind == MADQueryValueKindNull || right.kind == MADQueryValueKindNull;
			return [MADQLBinderType typeWithKind: MADQueryValueKindBoolean scale: 0 nullable: nullable];
		}
		case MADQLExpressionKindNot: {
			MADQLBinderType *operand = [self bindExpression: expression.operand context: context];
			BOOL bad = (operand.kind != MADQueryValueKindBoolean && operand.kind != MADQueryValueKindUnknown &&
						!(operand.kind == MADQueryValueKindNull && operand.isNullLiteral));
			if (bad) {
				[self emitError: @"E_TYPE" reason: @"type_mismatch"
						detail: @"The operand of NOT must be boolean."
						 nodeID: node.nodeID identifier: nil span: span relatedSpan: nil];
			}
			BOOL nullable = bad || operand.nullable || operand.kind == MADQueryValueKindUnknown ||
				operand.kind == MADQueryValueKindNull;
			return [MADQLBinderType typeWithKind: MADQueryValueKindBoolean scale: 0 nullable: nullable];
		}
		case MADQLExpressionKindIsNull: {
			(void)[self bindExpression: expression.operand context: context];
			return [MADQLBinderType typeWithKind: MADQueryValueKindBoolean scale: 0 nullable: NO];
		}
		case MADQLExpressionKindInList: {
			MADQLBinderType *subject = [self bindExpression: MADQLInSubject(expression) context: context];
			NSArray<MADQLExpression *> *arguments = expression.arguments ?: @[];
			if (arguments.count == 0) {
				[self emitError: @"E_SYNTAX" reason: @"expected_token"
						detail: @"IN requires at least one value."
						 nodeID: node.nodeID identifier: nil span: span relatedSpan: nil];
				return [MADQLBinderType typeWithKind: MADQueryValueKindBoolean scale: 0 nullable: YES];
			}
			BOOL nullable = subject.nullable || subject.kind == MADQueryValueKindUnknown ||
				subject.kind == MADQueryValueKindNull;
			for (MADQLExpression *argument in arguments) {
				MADQLBinderType *type = [self bindExpression: argument context: context];
				[self checkComparisonLeft: subject right: type span: span context: context];
				if (type.nullable || type.kind == MADQueryValueKindUnknown || type.kind == MADQueryValueKindNull) nullable = YES;
			}
			return [MADQLBinderType typeWithKind: MADQueryValueKindBoolean scale: 0 nullable: nullable];
		}
		case MADQLExpressionKindBetween: {
			MADQLExpression *valueExpr = nil, *lowExpr = nil, *highExpr = nil;
			MADQLBetweenParts(expression, &valueExpr, &lowExpr, &highExpr);
			if (valueExpr == nil || lowExpr == nil || highExpr == nil) {
				[self emitError: @"E_SYNTAX" reason: @"expected_token"
						detail: @"BETWEEN requires a value and two bounds."
						 nodeID: node.nodeID identifier: nil span: span relatedSpan: nil];
				return [MADQLBinderType typeWithKind: MADQueryValueKindBoolean scale: 0 nullable: YES];
			}
			MADQLBinderType *value = [self bindExpression: valueExpr context: context];
			MADQLBinderType *low = [self bindExpression: lowExpr context: context];
			MADQLBinderType *high = [self bindExpression: highExpr context: context];
			[self checkComparisonLeft: value right: low span: span context: context];
			[self checkComparisonLeft: value right: high span: span context: context];
			BOOL nullable = value.nullable || low.nullable || high.nullable ||
				value.kind == MADQueryValueKindUnknown || low.kind == MADQueryValueKindUnknown ||
				high.kind == MADQueryValueKindUnknown || value.kind == MADQueryValueKindNull;
			return [MADQLBinderType typeWithKind: MADQueryValueKindBoolean scale: 0 nullable: nullable];
		}
		case MADQLExpressionKindLike: {
			MADQLBinderType *left = [self bindExpression: expression.left context: context];
			MADQLBinderType *right = [self bindExpression: expression.right context: context];
			BOOL leftBad = !(left.kind == MADQueryValueKindText || left.kind == MADQueryValueKindUnknown ||
							 (left.kind == MADQueryValueKindNull && left.isNullLiteral));
			BOOL rightBad = !(right.kind == MADQueryValueKindText || right.kind == MADQueryValueKindUnknown ||
							  (right.kind == MADQueryValueKindNull && right.isNullLiteral));
			if (leftBad || rightBad) {
				[self emitError: @"E_TYPE" reason: @"incompatible_types"
						detail: @"LIKE requires text operands."
						 nodeID: node.nodeID identifier: nil span: span relatedSpan: nil];
			}
			BOOL nullable = leftBad || rightBad || left.nullable || right.nullable ||
				left.kind == MADQueryValueKindUnknown || right.kind == MADQueryValueKindUnknown ||
				left.kind == MADQueryValueKindNull || right.kind == MADQueryValueKindNull;
			return [MADQLBinderType typeWithKind: MADQueryValueKindBoolean scale: 0 nullable: nullable];
		}
		case MADQLExpressionKindAggregate: {
			MADQLAggregateKind aggregateKind = expression.aggregateKind;
			NSString *aggregateName = MADQLAggregateName(aggregateKind);
			if (!context.allowAggregate) {
				[self emitError: @"E_TYPE" reason: @"aggregate_not_allowed"
						detail: [NSString stringWithFormat: @"An aggregate function is not allowed in %@.", context.clause]
						 nodeID: node.nodeID identifier: aggregateName span: span relatedSpan: nil];
			}
			if (context.inAggregate) {
				[self emitError: @"E_TYPE" reason: @"nested_aggregate"
						detail: @"An aggregate cannot be nested inside another aggregate."
						 nodeID: node.nodeID identifier: aggregateName span: span relatedSpan: nil];
			}
			if (context.allowAggregate) node.hasAggregates = YES;
			if (expression.aggregateStar) {
				return [MADQLBinderType typeWithKind: MADQueryValueKindInteger scale: 0 nullable: NO];
			}
			if (expression.operand == nil) {
				[self emitError: @"E_SYNTAX" reason: @"expected_token"
						detail: [NSString stringWithFormat: @"The aggregate %@ requires an expression.", aggregateName]
						 nodeID: node.nodeID identifier: aggregateName span: span relatedSpan: nil];
				return [MADQLBinderType unknownType];
			}
			MADQLExprContext *operandContext = [self childContextFrom: context allowAggregate: YES inAggregate: YES];
			MADQLBinderType *operand = [self bindExpression: expression.operand context: operandContext];
			switch (aggregateKind) {
				case MADQLAggregateKindCount:
					if (expression.aggregateDistinct && operand.kind == MADQueryValueKindBinary) {
						[self emitError: @"E_TYPE" reason: @"incompatible_types"
								detail: @"DISTINCT cannot be applied to a binary value."
								 nodeID: node.nodeID identifier: aggregateName span: span relatedSpan: nil];
					}
					return [MADQLBinderType typeWithKind: MADQueryValueKindInteger scale: 0 nullable: NO];
				case MADQLAggregateKindSum:
				case MADQLAggregateKindAverage: {
					BOOL nullLiteral = (operand.kind == MADQueryValueKindNull && operand.isNullLiteral);
					if (operand.kind != MADQueryValueKindUnknown && !nullLiteral && !MADQLIsNumericKind(operand.kind)) {
						[self emitError: @"E_TYPE" reason: @"incompatible_types"
								detail: [NSString stringWithFormat: @"The aggregate %@ requires a numeric argument, not %@.",
										  aggregateName, MADQueryValueTypeName(operand.kind)]
								 nodeID: node.nodeID identifier: aggregateName span: span relatedSpan: nil];
						return [MADQLBinderType unknownType];
					}
					if (operand.kind == MADQueryValueKindUnknown) return [MADQLBinderType unknownType];
					int16_t inputScale = (operand.kind == MADQueryValueKindNumber) ? operand.scale : 0;
					int16_t scale = aggregateKind == MADQLAggregateKindAverage ?
						MAX((int16_t)6, inputScale) : inputScale;
					return [MADQLBinderType typeWithKind: MADQueryValueKindNumber scale: scale nullable: YES];
				}
				case MADQLAggregateKindMin:
				case MADQLAggregateKindMax:
					if (operand.kind == MADQueryValueKindBinary) {
						[self emitError: @"E_TYPE" reason: @"incompatible_types"
								detail: [NSString stringWithFormat: @"The aggregate %@ cannot order binary values.", aggregateName]
								 nodeID: node.nodeID identifier: aggregateName span: span relatedSpan: nil];
						return [MADQLBinderType unknownType];
					}
					if (operand.kind == MADQueryValueKindUnknown) return [MADQLBinderType unknownType];
					if (operand.kind == MADQueryValueKindNull && operand.isNullLiteral) return [MADQLBinderType nullLiteralType];
					return [MADQLBinderType typeWithKind: operand.kind scale: operand.scale nullable: YES];
			}
			return [MADQLBinderType unknownType];
		}
		case MADQLExpressionKindCoalesce: {
			NSArray<MADQLExpression *> *arguments = expression.arguments ?: @[];
			if (arguments.count == 0) {
				[self emitError: @"E_SYNTAX" reason: @"expected_token"
						detail: @"COALESCE requires at least one argument."
						 nodeID: node.nodeID identifier: nil span: span relatedSpan: nil];
				return [MADQLBinderType unknownType];
			}
			NSMutableArray<MADQLBinderType *> *types = [NSMutableArray array];
			BOOL anyUnknown = NO;
			for (MADQLExpression *argument in arguments) {
				MADQLBinderType *type = [self bindExpression: argument context: context];
				[types addObject: type];
				if (type.kind == MADQueryValueKindUnknown) anyUnknown = YES;
			}
			MADQLBinderType *common = [self inferCommonTypeForTypes: types span: span construct: @"COALESCE" context: context];
			BOOL nullable = YES;
			BOOL everyNullable = YES;
			for (MADQLBinderType *type in types) {
				BOOL argNullable = type.nullable || type.kind == MADQueryValueKindNull || type.kind == MADQueryValueKindUnknown;
				if (!argNullable) everyNullable = NO;
			}
			nullable = everyNullable || anyUnknown || common.kind == MADQueryValueKindUnknown;
			common.nullable = nullable;
			return common;
		}
		case MADQLExpressionKindCase: {
			NSArray<MADQLExpression *> *arguments = expression.arguments ?: @[];
			if (arguments.count == 0 || arguments.count % 2 != 0) {
				[self emitError: @"E_SYNTAX" reason: @"expected_token"
						detail: @"CASE requires WHEN/THEN pairs."
						 nodeID: node.nodeID identifier: nil span: span relatedSpan: nil];
			}
			NSMutableArray<MADQLBinderType *> *resultTypes = [NSMutableArray array];
			BOOL anyNullable = (expression.elseExpression == nil);
			NSUInteger pairCount = arguments.count / 2;
			for (NSUInteger i = 0; i < pairCount; i++) {
				MADQLExpression *whenExpr = arguments[i * 2];
				MADQLExpression *thenExpr = arguments[i * 2 + 1];
				MADQLBinderType *conditionType = [self bindExpression: whenExpr context: context];
				BOOL bad = (conditionType.kind != MADQueryValueKindBoolean && conditionType.kind != MADQueryValueKindUnknown &&
							!(conditionType.kind == MADQueryValueKindNull && conditionType.isNullLiteral));
				if (bad) {
					[self emitError: @"E_TYPE" reason: @"type_mismatch"
							detail: [NSString stringWithFormat: @"A CASE WHEN condition must be boolean, not %@.",
									  MADQueryValueTypeName(conditionType.kind)]
							 nodeID: node.nodeID identifier: nil span: whenExpr.span ?: span relatedSpan: nil];
				}
				MADQLBinderType *resultType = [self bindExpression: thenExpr context: context];
				[resultTypes addObject: resultType];
				if (resultType.nullable || resultType.kind == MADQueryValueKindUnknown ||
					resultType.kind == MADQueryValueKindNull) anyNullable = YES;
			}
			if (expression.elseExpression != nil) {
				MADQLBinderType *elseType = [self bindExpression: expression.elseExpression context: context];
				[resultTypes addObject: elseType];
				if (elseType.nullable || elseType.kind == MADQueryValueKindUnknown ||
					elseType.kind == MADQueryValueKindNull) anyNullable = YES;
			} else {
				[self emitError: @"E_SYNTAX" reason: @"expected_token"
						detail: @"CASE requires an ELSE branch."
						 nodeID: node.nodeID identifier: nil span: span relatedSpan: nil];
			}
			MADQLBinderType *common = [self inferCommonTypeForTypes: resultTypes span: span construct: @"CASE" context: context];
			common.nullable = anyNullable || common.kind == MADQueryValueKindUnknown;
			return common;
		}
		case MADQLExpressionKindFunction: {
			NSString *functionName = MADQLBindingScalarFunctionName(expression.scalarFunction);
			NSArray<MADQLExpression *> *arguments = expression.arguments ?: @[];
			if (expression.scalarFunction == MADQLScalarFunctionNone) {
				[self emitError: @"E_SYNTAX" reason: @"expected_token"
						detail: @"The scalar function is not supported."
						 nodeID: node.nodeID identifier: nil span: span relatedSpan: nil];
				return [MADQLBinderType unknownType];
			}
			NSUInteger expectedMin = 1, expectedMax = 1;
			switch (expression.scalarFunction) {
				case MADQLScalarFunctionRound:
					expectedMin = 1; expectedMax = 2; break;
				case MADQLScalarFunctionNullIf:
					expectedMin = 2; expectedMax = 2; break;
				case MADQLScalarFunctionSubstring:
					expectedMin = 2; expectedMax = 3; break;
				default:
					break;
			}
			if (arguments.count < expectedMin || arguments.count > expectedMax) {
				[self emitError: @"E_SYNTAX" reason: @"expected_token"
						detail: [NSString stringWithFormat: @"%@ has the wrong number of arguments.", functionName]
						 nodeID: node.nodeID identifier: functionName span: span relatedSpan: nil];
				return [MADQLBinderType unknownType];
			}
			switch (expression.scalarFunction) {
				case MADQLScalarFunctionAbs:
				case MADQLScalarFunctionCeiling:
				case MADQLScalarFunctionFloor: {
					MADQLBinderType *argument = [self bindExpression: arguments[0] context: context];
					if (argument.kind == MADQueryValueKindNull && argument.isNullLiteral) {
						// Validate nothing else; a literal NULL stays a typed NULL.
					}
					if (!(argument.kind == MADQueryValueKindNull && argument.isNullLiteral) &&
						argument.kind != MADQueryValueKindUnknown && !MADQLIsNumericKind(argument.kind)) {
						[self emitError: @"E_TYPE" reason: @"incompatible_types"
								detail: [NSString stringWithFormat: @"%@ requires a numeric argument, not %@.",
										  functionName, MADQueryValueTypeName(argument.kind)]
								 nodeID: node.nodeID identifier: functionName span: span relatedSpan: nil];
						return [MADQLBinderType unknownType];
					}
					if (argument.kind == MADQueryValueKindNull && argument.isNullLiteral) {
						return [MADQLBinderType nullLiteralType];
					}
					if (argument.kind == MADQueryValueKindUnknown) return [MADQLBinderType unknownType];
					if (expression.scalarFunction == MADQLScalarFunctionAbs) {
						return [MADQLBinderType typeWithKind: argument.kind scale: argument.scale
													nullable: argument.nullable];
					}
					if (argument.kind == MADQueryValueKindInteger) {
						return [MADQLBinderType typeWithKind: MADQueryValueKindInteger scale: 0
													nullable: argument.nullable];
					}
					return [MADQLBinderType typeWithKind: MADQueryValueKindNumber scale: 0
												nullable: argument.nullable];
				}
				case MADQLScalarFunctionRound: {
					MADQLBinderType *value = [self bindExpression: arguments[0] context: context];
					BOOL valueNull = (value.kind == MADQueryValueKindNull && value.isNullLiteral);
					if (!valueNull && value.kind != MADQueryValueKindUnknown && !MADQLIsNumericKind(value.kind)) {
						[self emitError: @"E_TYPE" reason: @"incompatible_types"
								detail: [NSString stringWithFormat: @"ROUND requires a numeric argument, not %@.",
										 MADQueryValueTypeName(value.kind)]
							 nodeID: node.nodeID identifier: functionName span: span relatedSpan: nil];
						return [MADQLBinderType unknownType];
					}
					BOOL digitsNullable = NO;
					if (arguments.count == 2) {
						MADQLBinderType *digits = [self bindExpression: arguments[1] context: context];
						BOOL digitsNull = (digits.kind == MADQueryValueKindNull && digits.isNullLiteral);
						if (!digitsNull && digits.kind != MADQueryValueKindUnknown &&
							digits.kind != MADQueryValueKindInteger) {
							[self emitError: @"E_TYPE" reason: @"incompatible_types"
									detail: [NSString stringWithFormat: @"The ROUND digit count must be an integer, not %@.",
											 MADQueryValueTypeName(digits.kind)]
									 nodeID: node.nodeID identifier: functionName span: span relatedSpan: nil];
							return [MADQLBinderType unknownType];
						}
						digitsNullable = digits.nullable || digitsNull || digits.kind == MADQueryValueKindUnknown;
					}
					if (valueNull) return [MADQLBinderType nullLiteralType];
					if (value.kind == MADQueryValueKindUnknown) return [MADQLBinderType unknownType];
					BOOL nullable = value.nullable || digitsNullable;
					if (value.kind == MADQueryValueKindInteger) {
						return [MADQLBinderType typeWithKind: MADQueryValueKindInteger scale: 0 nullable: nullable];
					}
					return [MADQLBinderType typeWithKind: MADQueryValueKindNumber scale: value.scale nullable: nullable];
				}
				case MADQLScalarFunctionNullIf: {
					MADQLBinderType *first = [self bindExpression: arguments[0] context: context];
					MADQLBinderType *second = [self bindExpression: arguments[1] context: context];
					[self checkComparisonLeft: first right: second span: span context: context];
					if (first.kind == MADQueryValueKindNull && first.isNullLiteral) {
						return [MADQLBinderType nullLiteralType];
					}
					if (first.kind == MADQueryValueKindUnknown) return [MADQLBinderType unknownType];
					MADQLBinderType *result = [MADQLBinderType typeWithKind: first.kind scale: first.scale
																	nullable: YES];
					result.offsetAware = first.offsetAware;
					return result;
				}
				case MADQLScalarFunctionUpper:
				case MADQLScalarFunctionLower:
				case MADQLScalarFunctionTrim:
				case MADQLScalarFunctionLength: {
					MADQLBinderType *argument = [self bindExpression: arguments[0] context: context];
					BOOL isNull = (argument.kind == MADQueryValueKindNull && argument.isNullLiteral);
					if (!isNull && argument.kind != MADQueryValueKindUnknown &&
						argument.kind != MADQueryValueKindText) {
						[self emitError: @"E_TYPE" reason: @"incompatible_types"
								detail: [NSString stringWithFormat: @"%@ requires a text argument, not %@.",
										  functionName, MADQueryValueTypeName(argument.kind)]
							 nodeID: node.nodeID identifier: functionName span: span relatedSpan: nil];
						return [MADQLBinderType unknownType];
					}
					if (isNull) return [MADQLBinderType nullLiteralType];
					BOOL nullable = argument.nullable || argument.kind == MADQueryValueKindUnknown;
					if (expression.scalarFunction == MADQLScalarFunctionLength) {
						return [MADQLBinderType typeWithKind: MADQueryValueKindInteger scale: 0 nullable: nullable];
					}
					return [MADQLBinderType typeWithKind: MADQueryValueKindText scale: 0 nullable: nullable];
				}
				case MADQLScalarFunctionSubstring: {
					MADQLBinderType *text = [self bindExpression: arguments[0] context: context];
					BOOL textNull = (text.kind == MADQueryValueKindNull && text.isNullLiteral);
					if (!textNull && text.kind != MADQueryValueKindUnknown && text.kind != MADQueryValueKindText) {
						[self emitError: @"E_TYPE" reason: @"incompatible_types"
								detail: [NSString stringWithFormat: @"SUBSTRING requires a text value, not %@.",
										 MADQueryValueTypeName(text.kind)]
							 nodeID: node.nodeID identifier: functionName span: span relatedSpan: nil];
						return [MADQLBinderType unknownType];
					}
					BOOL anyNullable = text.nullable || textNull || text.kind == MADQueryValueKindUnknown;
					BOOL anyNullLiteral = textNull;
					for (NSUInteger index = 1; index < arguments.count; index++) {
						MADQLBinderType *number = [self bindExpression: arguments[index] context: context];
						BOOL numberNull = (number.kind == MADQueryValueKindNull && number.isNullLiteral);
						if (!numberNull && number.kind != MADQueryValueKindUnknown &&
							number.kind != MADQueryValueKindInteger) {
							[self emitError: @"E_TYPE" reason: @"incompatible_types"
									detail: [NSString stringWithFormat: @"SUBSTRING positions must be integers, not %@.",
											 MADQueryValueTypeName(number.kind)]
									 nodeID: node.nodeID identifier: functionName span: span relatedSpan: nil];
							return [MADQLBinderType unknownType];
						}
						anyNullable = anyNullable || number.nullable || numberNull || number.kind == MADQueryValueKindUnknown;
						anyNullLiteral = anyNullLiteral || numberNull;
					}
					(void)anyNullLiteral;
					return [MADQLBinderType typeWithKind: MADQueryValueKindText scale: 0 nullable: anyNullable];
				}
				case MADQLScalarFunctionNone:
					break;
			}
			return [MADQLBinderType unknownType];
		}
		case MADQLExpressionKindCast: {
			MADQLBinderType *operand = [self bindExpression: expression.operand context: context];
			MADQLParameterTypeKind targetKind = expression.castTypeKind;
			if (targetKind == MADQLParameterTypeKindDecimal) {
				if (expression.castPrecision < 1 || expression.castPrecision > 38) {
					[self emitError: @"E_TYPE" reason: @"invalid_decimal_precision"
							detail: [NSString stringWithFormat: @"DECIMAL precision must be between 1 and 38, not %lu.",
									 (unsigned long)expression.castPrecision]
							 nodeID: node.nodeID identifier: nil span: span relatedSpan: nil];
					return [MADQLBinderType unknownType];
				}
				if (expression.castScale > expression.castPrecision) {
					[self emitError: @"E_TYPE" reason: @"invalid_decimal_scale"
							detail: [NSString stringWithFormat: @"DECIMAL scale %lu must not exceed precision %lu.",
									 (unsigned long)expression.castScale, (unsigned long)expression.castPrecision]
							 nodeID: node.nodeID identifier: nil span: span relatedSpan: nil];
					return [MADQLBinderType unknownType];
				}
			}
			BOOL operandNullLiteral = (operand.kind == MADQueryValueKindNull && operand.isNullLiteral);
			BOOL operandUnknown = operand.kind == MADQueryValueKindUnknown;
			if (!operandNullLiteral && !operandUnknown &&
				!MADQLBindingCastIsSupported(operand.kind, operand.offsetAware, targetKind)) {
				[self emitError: @"E_TYPE" reason: @"unsupported_cast"
						detail: [NSString stringWithFormat: @"CAST from %@ to %@ is not supported.",
								  MADQueryValueTypeName(operand.kind),
								  MADQLBindingCastTypeName(targetKind)]
						 nodeID: node.nodeID identifier: nil span: span relatedSpan: nil];
				return [MADQLBinderType unknownType];
			}
			BOOL nullable = operand.nullable || operandUnknown || operandNullLiteral;
			return MADQLBindingTypeForCastTarget(targetKind, expression.castPrecision,
												 expression.castScale, nullable);
		}
	}
	return [MADQLBinderType unknownType];
}

#pragma mark Query binding

- (nullable MADQLBoundNode *)bindQuery:(MADQLSelectQuery *)query
							 outerWith:(NSDictionary<NSString *, MADQLWithBinding *> *)outerWith
						   reservations:(NSDictionary<NSString *, MADQLWithReservation *> *)reservations
							   nameHint:(nullable NSString *)nameHint
								 isRoot:(BOOL)isRoot {
	if (query == nil) return nil;
	NSString *nodeID = query.nodeID;
	if (nodeID.length == 0) {
		nodeID = [NSString stringWithFormat: @"q%lu", (unsigned long)self.allQueries.count];
		query.nodeID = nodeID;
		self.queryByNodeID[nodeID] = query;
	}
	NSNumber *stateValue = self.bindingState[nodeID];
	if (stateValue.integerValue == 2) {
		return self.boundNodeByQueryID[nodeID];
	}
	if (stateValue.integerValue == 1) {
		NSUInteger index = [self.bindingStack indexOfObject: nodeID];
		NSMutableArray<NSString *> *pathComponents = [NSMutableArray array];
		if (index != NSNotFound) {
			for (NSUInteger i = index; i < self.bindingStack.count; i++) [pathComponents addObject: self.bindingStack[i]];
		} else {
			[pathComponents addObject: nodeID];
		}
		[pathComponents addObject: nodeID];
		[self emitCyclePath: [pathComponents componentsJoinedByString: @" -> "] span: query.span querySymbol: nodeID];
		return self.boundNodeByQueryID[nodeID];
	}

	MADQLBoundNode *node = self.boundNodeByQueryID[nodeID];
	if (node == nil) {
		node = [[MADQLBoundNode alloc] init];
		node.nodeID = nodeID;
		node.name = isRoot ? @"root" : (nameHint ?: nodeID);
		node.isRoot = isRoot;
		node.query = query;
		node.span = query.span;
		node.distinct = query.distinct;
		node.hasGrouping = (query.groupByExpressions.count > 0);
		node.hasHaving = (query.havingExpression != nil);
		node.reachable = NO;
		self.nodesByID[nodeID] = node;
		self.boundNodeByQueryID[nodeID] = node;
		[self.allNodes addObject: node];
	} else if (isRoot) {
		node.isRoot = YES;
		node.name = @"root";
	}
	self.bindingState[nodeID] = @1;
	[self.bindingStack addObject: nodeID];

	MADQLQueryState *state = [[MADQLQueryState alloc] init];
	state.node = node;
	state.query = query;
	state.outerWith = outerWith ?: @{};
	state.reservations = reservations ?: @{};

	// Build reservations for every definition in this WITH list (source order).
	NSMutableDictionary<NSString *, MADQLWithReservation *> *combinedReservations =
		[NSMutableDictionary dictionaryWithDictionary: reservations ?: @{}];
	NSMutableSet<NSString *> *ownReservedFolds = [NSMutableSet set];
	for (NSUInteger i = 0; i < query.withDefinitions.count; i++) {
		MADQLWithDefinition *definition = query.withDefinitions[i];
		NSString *name = definition.name.text ?: @"";
		NSString *fold = MADQLFoldASCII(name);
		if ([ownReservedFolds containsObject: fold]) continue;
		[ownReservedFolds addObject: fold];
		MADQLWithReservation *reservation = [[MADQLWithReservation alloc] init];
		reservation.name = name;
		reservation.definition = definition;
		reservation.position = i;
		reservation.nodeID = definition.query.nodeID ?: @"";
		reservation.listOwnerNodeID = nodeID;
		combinedReservations[fold] = reservation;
	}
	state.reservations = [combinedReservations copy];

	// Validate and bind definitions in written order.
	NSMutableDictionary<NSString *, MADQLWithBinding *> *currentEnv =
		[NSMutableDictionary dictionaryWithDictionary: outerWith ?: @{}];
	NSMutableDictionary<NSString *, MADQLWithDefinition *> *seenOwnDefinitions = [NSMutableDictionary dictionary];
	for (NSUInteger i = 0; i < query.withDefinitions.count; i++) {
		MADQLWithDefinition *definition = query.withDefinitions[i];
		NSString *name = definition.name.text ?: @"";
		MADQLSpan *nameSpan = definition.name.span ?: definition.span ?: query.span;
		NSString *fold = MADQLFoldASCII(name);
		BOOL validName = YES;
		MADQLWithDefinition *prior = seenOwnDefinitions[fold];
		if (prior != nil) {
			[self emitError: @"E_DUPLICATE" reason: @"duplicate_with"
					detail: [NSString stringWithFormat: @"The WITH name '%@' is declared more than once.", name]
					 nodeID: nodeID identifier: name span: nameSpan
				relatedSpan: prior.name.span ?: prior.span];
			validName = NO;
		} else {
			seenOwnDefinitions[fold] = definition;
			MADQLWithBinding *outer = outerWith[MADQLFoldASCII(name)];
			if (outer != nil) {
				[self emitError: @"E_DUPLICATE" reason: @"shadowed_with"
						detail: [NSString stringWithFormat: @"The WITH definition '%@' shadows an outer WITH definition of the same name.", name]
						 nodeID: nodeID identifier: name span: nameSpan
					relatedSpan: outer.identifier.span ?: outer.span];
				validName = NO;
			}
		}
		MADQLWithFrame *frame = [[MADQLWithFrame alloc] init];
		frame.listOwnerNodeID = nodeID;
		frame.position = i;
		frame.definitionNodeID = definition.query.nodeID ?: @"";
		frame.definitionName = name;
		[self.withDefinitionFrames addObject: frame];
		MADQLBoundNode *definitionNode = nil;
		if (definition.query != nil) {
			definitionNode = [self bindQuery: definition.query
								  outerWith: [currentEnv copy]
								reservations: [combinedReservations copy]
									nameHint: name
									 isRoot: NO];
		}
		[self.withDefinitionFrames removeLastObject];
		MADQLWithCheckRecord *record = [[MADQLWithCheckRecord alloc] init];
		record.nodeID = definition.query.nodeID ?: @"";
		record.name = name;
		record.span = nameSpan;
		[self.withDefinitionChecks addObject: record];
		if (validName) {
			MADQLWithBinding *binding = [[MADQLWithBinding alloc] init];
			binding.name = name;
			binding.identifier = definition.name;
			binding.definition = definition;
			binding.nodeID = definition.query.nodeID ?: @"";
			binding.span = definition.span ?: nameSpan;
			currentEnv[fold] = binding;
		}
		(void)definitionNode;
	}
	state.outerWith = [currentEnv copy];

	if (query.isSetQuery) {
		[self bindSetQuery: query node: node state: state];
		self.bindingState[nodeID] = @2;
		if (self.bindingStack.lastObject == nodeID) [self.bindingStack removeLastObject];
		else [self.bindingStack removeObject: nodeID];
		return node;
	}

	// Collect and bind FROM/JOIN inputs and ON conditions.
	if (query.fromRelation != nil) {
		[self collectInputsFromRelation: query.fromRelation state: state];
	} else {
		[self emitError: @"E_SYNTAX" reason: @"expected_token"
				detail: @"The SELECT requires a FROM relation."
				 nodeID: nodeID identifier: nil span: query.span relatedSpan: nil];
	}
	node.inputs = [state.inputs copy];
	node.hasGrouping = (query.groupByExpressions.count > 0);
	node.hasHaving = (query.havingExpression != nil);

	// Duplicate effective aliases in this SELECT.
	NSMutableDictionary<NSString *, MADQLBoundInput *> *aliasesSeen = [NSMutableDictionary dictionary];
	for (MADQLBoundInput *input in state.inputs) {
		NSString *fold = MADQLFoldASCII(input.alias ?: @"");
		MADQLBoundInput *first = aliasesSeen[fold];
		if (first != nil) {
			[self emitError: @"E_DUPLICATE" reason: @"duplicate_alias"
					detail: [NSString stringWithFormat: @"The alias '%@' is used more than once in this SELECT.", input.alias]
					 nodeID: nodeID identifier: input.alias span: input.span relatedSpan: first.span];
		} else {
			aliasesSeen[fold] = input;
		}
	}

	MADQLExprContext *selectBaseContext = [[MADQLExprContext alloc] init];
	selectBaseContext.state = state;
	selectBaseContext.scopeInputs = [state.inputs copy];
	selectBaseContext.clause = @"SELECT";
	selectBaseContext.allowAggregate = YES;
	selectBaseContext.inAggregate = NO;

	// WHERE.
	if (query.whereExpression != nil) {
		MADQLExprContext *whereContext = [self childContextFrom: selectBaseContext allowAggregate: NO inAggregate: NO];
		whereContext.clause = @"WHERE";
		MADQLBinderType *type = [self bindExpression: query.whereExpression context: whereContext];
		[self requireBooleanType: type forExpression: query.whereExpression clause: @"WHERE" context: whereContext];
		// Aggregates in WHERE were already diagnosed by bindExpression.
	}

	// GROUP BY.
	NSMutableArray<MADQLExpression *> *groupExpressions = [NSMutableArray array];
	for (MADQLExpression *groupExpr in query.groupByExpressions) {
		MADQLExprContext *groupContext = [self childContextFrom: selectBaseContext allowAggregate: NO inAggregate: NO];
		groupContext.clause = @"GROUP BY";
		MADQLBinderType *type = [self bindExpression: groupExpr context: groupContext];
		if (type.kind == MADQueryValueKindBinary) {
			[self emitError: @"E_TYPE" reason: @"incompatible_types"
					detail: @"GROUP BY over a binary value is not supported."
					 nodeID: nodeID identifier: nil span: groupExpr.span ?: node.span relatedSpan: nil];
		}
		if (!MADQLExpressionContainsReference(groupExpr)) {
			[self emitError: @"E_TYPE" reason: @"constant_group_key"
					detail: @"A GROUP BY key must reference an input field; constant-only grouping keys are not allowed."
					 nodeID: nodeID identifier: nil span: groupExpr.span ?: node.span relatedSpan: nil];
		}
		[groupExpressions addObject: groupExpr];
	}
	NSMutableSet<NSString *> *groupSignatures = [NSMutableSet set];
	for (MADQLExpression *groupExpr in groupExpressions) {
		[groupSignatures addObject: MADQLExpressionSignature(groupExpr)];
	}
	state.groupSignatures = [groupSignatures copy];

	// Expand stars before projection binding.
	NSMutableArray<MADQLSelectItem *> *expandedItems = [NSMutableArray array];
	BOOL selectionChanged = NO;
	for (MADQLSelectItem *item in query.selectItems) {
		if (item.kind == MADQLSelectItemKindExpression) {
			[expandedItems addObject: item];
			continue;
		}
		if (self.catalog == nil) {
			[self emitError: @"E_UNSUPPORTED" reason: @"feature_unavailable"
					detail: @"SELECT * requires catalog metadata to expand; list outputs or use --live/--snapshot."
					 nodeID: nodeID identifier: @"*" span: item.span ?: query.span relatedSpan: nil];
			[expandedItems addObject: item];
			continue;
		}
		NSArray<MADQLSelectItem *> *generated = [self expandStarItem: item state: state];
		if (generated == nil) {
			[expandedItems addObject: item];
		} else {
			[expandedItems addObjectsFromArray: generated];
			selectionChanged = YES;
		}
	}
	if (selectionChanged) query.selectItems = [expandedItems copy];

	// Projection outputs.
	NSMutableArray<MADQLBoundOutput *> *outputs = [NSMutableArray array];
	NSMutableDictionary<NSString *, MADQLBoundOutput *> *outputsByFold = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, MADQLSpan *> *outputFirstSpans = [NSMutableDictionary dictionary];
	NSUInteger outputOrdinal = 0;
	for (MADQLSelectItem *item in query.selectItems) {
		if (item.kind != MADQLSelectItemKindExpression || item.expression == nil) continue;
		MADQLExpression *expression = item.expression;
		MADQLBinderType *type = [self bindExpression: expression context: selectBaseContext];
		BOOL isSimple = (expression.kind == MADQLExpressionKindReference &&
						 expression.referenceBindingKind == MADQLReferenceBindingKindInputField);
		BOOL syntacticReference = (expression.kind == MADQLExpressionKindReference);
		NSString *key = nil;
		if (item.alias != nil && item.alias.text.length > 0) {
			key = item.alias.text;
		} else if (syntacticReference) {
			if (expression.boundFieldName.length > 0) {
				key = expression.boundFieldName;
			} else {
				key = expression.name.components.lastObject.text;
			}
		} else {
			[self emitError: @"E_SYNTAX" reason: @"missing_output_alias"
					detail: @"A computed output must have an alias; add AS <name>."
					 nodeID: nodeID identifier: nil
					   span: expression.span ?: item.span ?: node.span relatedSpan: nil];
			if (expression.name.components.lastObject.text.length > 0) {
				key = expression.name.components.lastObject.text;
			} else {
				key = [NSString stringWithFormat: @"_output%lu", (unsigned long)outputOrdinal];
			}
		}
		if (key.length == 0) key = [NSString stringWithFormat: @"_output%lu", (unsigned long)outputOrdinal];
		MADQLSpan *itemSpan = item.alias.span ?: item.span ?: expression.span ?: expression.name.span ?: node.span;
		if (expression.name != nil && expression.name.components.count > 0) {
			MADQLIdentifier *last = expression.name.components.lastObject;
			if (item.alias == nil && last.span != nil) itemSpan = last.span;
		}
		NSString *fold = MADQLFoldASCII(key);
		MADQLBoundOutput *firstOutput = outputsByFold[fold];
		if (firstOutput != nil) {
			[self emitError: @"E_DUPLICATE" reason: @"duplicate_output"
					detail: [NSString stringWithFormat: @"The output name '%@' is used more than once. Give each output a distinct AS name.", key]
					 nodeID: nodeID identifier: key span: itemSpan relatedSpan: outputFirstSpans[fold]];
		} else {
			outputFirstSpans[fold] = itemSpan;
		}

		MADQLBoundOutput *output = [[MADQLBoundOutput alloc] init];
		output.identifier = [NSString stringWithFormat: @"%@.o%lu", nodeID, (unsigned long)outputOrdinal];
		output.key = key;
		output.name = key;
		output.ordinal = outputOrdinal;
		output.expression = expression;
		output.kind = type.kind;
		output.scale = type.scale;
		output.nullable = type.nullable;
		output.offsetAware = type.offsetAware;
		output.nullLiteral = type.isNullLiteral;
		output.isSimpleField = isSimple;
		if (isSimple) {
			output.sourceAlias = expression.boundInputAlias;
			output.sourceField = expression.boundFieldName;
			output.lineage = [self lineageForBoundReferenceExpression: expression state: state];
		} else {
			output.sourceAlias = nil;
			output.sourceField = nil;
			NSMutableArray<NSString *> *lineage = [NSMutableArray array];
			NSMutableSet<NSString *> *seenLineage = [NSMutableSet set];
			NSString *own = [NSString stringWithFormat: @"%@.%@", nodeID, key];
			[seenLineage addObject: own];
			[lineage addObject: own];
			[self collectLineagesFromExpression: expression
										  state: state
										into: lineage
										  seen: seenLineage];
			output.lineage = lineage;
		}
		[outputs addObject: output];
		if (firstOutput == nil) outputsByFold[fold] = output;
		outputOrdinal++;
	}
	node.outputs = [outputs copy];
	[self rebuildColumnsForNode: node];

	// HAVING.
	if (query.havingExpression != nil) {
		MADQLExprContext *havingContext = [self childContextFrom: selectBaseContext allowAggregate: YES inAggregate: NO];
		havingContext.clause = @"HAVING";
		MADQLBinderType *type = [self bindExpression: query.havingExpression context: havingContext];
		[self requireBooleanType: type forExpression: query.havingExpression clause: @"HAVING" context: havingContext];
		if (!node.hasGrouping && !node.hasAggregates) {
			[self emitError: @"E_TYPE" reason: @"having_without_grouping"
					detail: @"HAVING requires GROUP BY or an aggregate."
					 nodeID: nodeID identifier: nil span: query.havingExpression.span ?: node.span relatedSpan: nil];
		}
	}

	// Grouped SELECT/HAVING field rule.
	if (node.hasGrouping || node.hasAggregates) {
		for (MADQLSelectItem *item in query.selectItems) {
			if (item.kind == MADQLSelectItemKindExpression && item.expression != nil) {
				[self validateGroupedExpression: item.expression groupSignatures: groupSignatures state: state];
			}
		}
		if (query.havingExpression != nil) {
			[self validateGroupedExpression: query.havingExpression groupSignatures: groupSignatures state: state];
		}
	}

	// DISTINCT over unsupported binary values.
	if (query.distinct) {
		for (MADQLBoundOutput *output in outputs) {
			if (output.kind == MADQueryValueKindBinary) {
				[self emitError: @"E_TYPE" reason: @"incompatible_types"
						detail: [NSString stringWithFormat: @"DISTINCT cannot be applied to binary output '%@'.", output.key]
						 nodeID: nodeID identifier: output.key
						   span: output.expression.span ?: node.span relatedSpan: nil];
			}
		}
	}

	// ORDER BY.
	NSMutableArray<MADQLBoundOrderKey *> *boundOrderKeys = [NSMutableArray array];
	for (MADQLOrderKey *orderKey in query.orderByKeys) {
		[boundOrderKeys addObject: [self bindOrderKey: orderKey state: state]];
	}
	node.orderKeys = [boundOrderKeys copy];

	// REPORT GROUP BY is validated and annotated, never applied relationally.
	[self validateReportGroupKeysForState: state];

	// Local operation summary.
	NSMutableArray<NSString *> *operations = [NSMutableArray array];
	if ([self relationContainsJoin: query.fromRelation]) [operations addObject: @"join"];
	if (query.whereExpression != nil) [operations addObject: @"predicate"];
	if (query.groupByExpressions.count > 0) [operations addObject: @"group"];
	if (node.hasAggregates) [operations addObject: @"aggregate"];
	if (query.havingExpression != nil) [operations addObject: @"having"];
	if (query.distinct) [operations addObject: @"distinct"];
	if (query.orderByKeys.count > 0) [operations addObject: @"order"];
	[operations addObject: @"project"];
	node.localOperations = operations;

	// Lower to source-local or local over materialized inputs.
	if ([self queryIsPushableSourceLocal: state]) {
		node.kind = MADQLBoundNodeKindSourceLocal;
		node.pushable = YES;
		node.dependencies = @[];
		NSMutableArray<NSString *> *sources = [NSMutableArray array];
		for (MADQLBoundInput *input in state.inputs) {
			if (input.sourceName.length > 0 && ![sources containsObject: (NSString * _Nonnull)input.sourceName]) {
				[sources addObject: (NSString * _Nonnull)input.sourceName];
			}
		}
		node.sourceName = sources.count == 1 ? sources.firstObject : nil;
		node.driverToken = node.sourceName.length > 0 ? self.driverTokensBySource[(NSString * _Nonnull)node.sourceName] : nil;
		if (state.inputs.count == 1) {
			MADQLBoundInput *only = state.inputs.firstObject;
			node.physicalPathComponents = [only.physicalPathComponents copy];
			node.physicalTableName = only.physicalPathComponents.lastObject;
			node.effectiveTableAlias = only.alias;
		} else {
			node.physicalPathComponents = nil;
			node.physicalTableName = nil;
			node.effectiveTableAlias = nil;
		}
	} else {
		node.kind = MADQLBoundNodeKindLocal;
		node.pushable = NO;
		node.sourceName = nil;
		node.driverToken = nil;
		node.physicalPathComponents = nil;
		node.effectiveTableAlias = nil;
		node.physicalTableName = nil;
		[self lowerPhysicalInputsForLocalNode: node state: state];
	}

	[self analyzeJoinRisksForState: state];

	self.bindingState[nodeID] = @2;
	if (self.bindingStack.lastObject == nodeID) [self.bindingStack removeLastObject];
	else [self.bindingStack removeObject: nodeID];
	return node;
}

#pragma mark Star expansion

- (MADQLSelectItem *)generatedStarItemForInput:(MADQLBoundInput *)input
									 fieldName:(NSString *)fieldName
										  span:(MADQLSpan *)span {
	MADQLExpression *reference = [[MADQLExpression alloc] init];
	reference.kind = MADQLExpressionKindReference;
	reference.span = span;
	MADQLIdentifier *aliasIdentifier = [[MADQLIdentifier alloc] initWithText: input.alias quoted: NO span: span];
	MADQLIdentifier *fieldIdentifier = [[MADQLIdentifier alloc] initWithText: fieldName quoted: NO span: span];
	reference.name = [[MADQLName alloc] initWithComponents: @[ aliasIdentifier, fieldIdentifier ] span: span];
	MADQLSelectItem *item = [[MADQLSelectItem alloc] init];
	item.kind = MADQLSelectItemKindExpression;
	item.expression = reference;
	item.span = span;
	return item;
}

- (nullable NSArray<MADQLSelectItem *> *)expandStarItem:(MADQLSelectItem *)item state:(MADQLQueryState *)state {
	MADQLSpan *span = item.span ?: state.query.span ?: state.node.span;
	NSArray<MADQLBoundInput *> *targets = nil;
	if (item.kind == MADQLSelectItemKindQualifiedStar) {
		MADQLIdentifier *qualifier = item.starQualifier;
		MADQLBoundInput *input = [self matchingAliasIdentifier: qualifier inInputs: state.inputs];
		if (input == nil) {
			[self emitError: @"E_REFERENCE" reason: @"unknown_alias"
					detail: [NSString stringWithFormat: @"The alias '%@' is not defined in this SELECT.",
							  qualifier.text ?: @""]
					 nodeID: state.node.nodeID identifier: qualifier.text
					   span: qualifier.span ?: span relatedSpan: nil];
			return nil;
		}
		targets = @[ input ];
	} else {
		targets = state.inputs;
	}
	NSMutableArray<MADQLSelectItem *> *generated = [NSMutableArray array];
	for (MADQLBoundInput *input in targets) {
		if ([self isInputUnresolved: input]) return nil;
		if ([self isDerivedOrWithInput: input]) {
			MADQLBoundNode *child = input.upstreamNodeID.length > 0 ? self.nodesByID[(NSString * _Nonnull)input.upstreamNodeID] : nil;
			if (child == nil) return nil;
			for (MADQLBoundOutput *output in child.outputs) {
				[generated addObject: [self generatedStarItemForInput: input fieldName: output.key span: span]];
			}
			continue;
		}
		MADQLTableInfo *table = [self tableInfoForInput: input node: state.node];
		if (table == nil) {
			if (self.catalog == nil) {
				[self emitError: @"E_UNSUPPORTED" reason: @"feature_unavailable"
						detail: @"SELECT * requires catalog metadata to expand; list outputs or use --live/--snapshot."
						 nodeID: state.node.nodeID identifier: @"*" span: span relatedSpan: nil];
			} else {
				[self emitError: @"E_UNSUPPORTED" reason: @"feature_unavailable"
						detail: [NSString stringWithFormat: @"SELECT * cannot expand input '%@' because its table metadata is unavailable.", input.alias]
						 nodeID: state.node.nodeID identifier: input.alias span: span relatedSpan: nil];
			}
			return nil;
		}
		for (MADQLFieldInfo *field in table.fields) {
			[generated addObject: [self generatedStarItemForInput: input fieldName: field.name span: span]];
		}
	}
	return generated;
}

#pragma mark Lineage

- (NSArray<NSString *> *)lineageForBoundReferenceExpression:(MADQLExpression *)expression
													 state:(MADQLQueryState *)state {
	if (expression.boundInputAlias.length == 0) return @[];
	MADQLBoundInput *input = nil;
	for (MADQLBoundInput *candidate in state.inputs) {
		if (MADQLFoldEqual(candidate.alias, expression.boundInputAlias)) { input = candidate; break; }
	}
	if (input == nil) return @[];
	NSString *fieldName = expression.boundFieldName ?: expression.name.components.lastObject.text ?: @"";
	if ([self isDerivedOrWithInput: input]) {
		MADQLBoundNode *child = input.upstreamNodeID.length > 0 ? self.nodesByID[(NSString * _Nonnull)input.upstreamNodeID] : nil;
		if (child != nil) {
			for (MADQLBoundOutput *output in child.outputs) {
				if (MADQLExactEqual(output.key, fieldName) || MADQLFoldEqual(output.key, fieldName)) {
					return [self lineageForChildOutput: output childNode: child];
				}
			}
		}
		return @[];
	}
	return [self physicalLineageForInput: input fieldName: fieldName];
}

- (void)collectLineagesFromExpression:(MADQLExpression *)expression
								state:(MADQLQueryState *)state
								 into:(NSMutableArray<NSString *> *)lineage
								 seen:(NSMutableSet<NSString *> *)seen {
	if (expression == nil) return;
	if (expression.kind == MADQLExpressionKindReference) {
		if (expression.referenceBindingKind == MADQLReferenceBindingKindInputField) {
			for (NSString *entry in [self lineageForBoundReferenceExpression: expression state: state]) {
				if (![seen containsObject: entry]) { [seen addObject: entry]; [lineage addObject: entry]; }
			}
		}
		return;
	}
	switch (expression.kind) {
		case MADQLExpressionKindUnary:
		case MADQLExpressionKindNot:
		case MADQLExpressionKindIsNull:
		case MADQLExpressionKindAggregate:
			[self collectLineagesFromExpression: expression.operand state: state into: lineage seen: seen];
			break;
		case MADQLExpressionKindBinary:
		case MADQLExpressionKindComparison:
		case MADQLExpressionKindLogical:
		case MADQLExpressionKindLike:
			[self collectLineagesFromExpression: expression.left state: state into: lineage seen: seen];
			[self collectLineagesFromExpression: expression.right state: state into: lineage seen: seen];
			break;
		case MADQLExpressionKindInList:
			[self collectLineagesFromExpression: MADQLInSubject(expression) state: state into: lineage seen: seen];
			for (MADQLExpression *argument in expression.arguments) {
				[self collectLineagesFromExpression: argument state: state into: lineage seen: seen];
			}
			break;
		case MADQLExpressionKindBetween: {
			MADQLExpression *value = nil, *low = nil, *high = nil;
			MADQLBetweenParts(expression, &value, &low, &high);
			[self collectLineagesFromExpression: value state: state into: lineage seen: seen];
			[self collectLineagesFromExpression: low state: state into: lineage seen: seen];
			[self collectLineagesFromExpression: high state: state into: lineage seen: seen];
			break;
		}
		case MADQLExpressionKindCoalesce:
			for (MADQLExpression *argument in expression.arguments) {
				[self collectLineagesFromExpression: argument state: state into: lineage seen: seen];
			}
			break;
		case MADQLExpressionKindCase:
			for (MADQLExpression *argument in expression.arguments) {
				[self collectLineagesFromExpression: argument state: state into: lineage seen: seen];
			}
			[self collectLineagesFromExpression: expression.elseExpression state: state into: lineage seen: seen];
			break;
		case MADQLExpressionKindFunction:
			for (MADQLExpression *argument in expression.arguments) {
				[self collectLineagesFromExpression: argument state: state into: lineage seen: seen];
			}
			break;
		case MADQLExpressionKindCast:
			[self collectLineagesFromExpression: expression.operand state: state into: lineage seen: seen];
			break;
		case MADQLExpressionKindReference:
		case MADQLExpressionKindParameter:
		case MADQLExpressionKindLiteral:
			break;
	}
}

#pragma mark Grouping validation

- (void)validateGroupedExpression:(MADQLExpression *)expression
				  groupSignatures:(NSSet<NSString *> *)groupSignatures
							state:(MADQLQueryState *)state {
	if (expression == nil) return;
	NSString *signature = MADQLExpressionSignature(expression);
	if ([groupSignatures containsObject: signature]) return;
	switch (expression.kind) {
		case MADQLExpressionKindReference: {
			if (expression.referenceBindingKind != MADQLReferenceBindingKindInputField) return;
			NSString *display = [NSString stringWithFormat: @"%@.%@",
								 expression.boundInputAlias ?: @"?", expression.boundFieldName ?: @"?"];
			[self emitError: @"E_TYPE" reason: @"ungrouped_field"
					detail: [NSString stringWithFormat:
							  @"The field '%@' is not grouped. Include it in GROUP BY, aggregate it, or use Report Groups to keep detail.", display]
					 nodeID: state.node.nodeID identifier: display
					   span: expression.span ?: expression.name.span ?: state.node.span relatedSpan: nil];
			return;
		}
		case MADQLExpressionKindParameter:
		case MADQLExpressionKindLiteral:
			return;
		case MADQLExpressionKindUnary:
		case MADQLExpressionKindNot:
		case MADQLExpressionKindIsNull:
			[self validateGroupedExpression: expression.operand groupSignatures: groupSignatures state: state];
			return;
		case MADQLExpressionKindBinary:
		case MADQLExpressionKindComparison:
		case MADQLExpressionKindLogical:
		case MADQLExpressionKindLike:
			[self validateGroupedExpression: expression.left groupSignatures: groupSignatures state: state];
			[self validateGroupedExpression: expression.right groupSignatures: groupSignatures state: state];
			return;
		case MADQLExpressionKindInList:
			[self validateGroupedExpression: MADQLInSubject(expression) groupSignatures: groupSignatures state: state];
			for (MADQLExpression *argument in expression.arguments) {
				[self validateGroupedExpression: argument groupSignatures: groupSignatures state: state];
			}
			return;
		case MADQLExpressionKindBetween: {
			MADQLExpression *value = nil, *low = nil, *high = nil;
			MADQLBetweenParts(expression, &value, &low, &high);
			[self validateGroupedExpression: value groupSignatures: groupSignatures state: state];
			[self validateGroupedExpression: low groupSignatures: groupSignatures state: state];
			[self validateGroupedExpression: high groupSignatures: groupSignatures state: state];
			return;
		}
		case MADQLExpressionKindAggregate:
			// Fields inside an aggregate are allowed.
			return;
		case MADQLExpressionKindCoalesce:
			for (MADQLExpression *argument in expression.arguments) {
				[self validateGroupedExpression: argument groupSignatures: groupSignatures state: state];
			}
			return;
		case MADQLExpressionKindCase:
			for (MADQLExpression *argument in expression.arguments) {
				[self validateGroupedExpression: argument groupSignatures: groupSignatures state: state];
			}
			[self validateGroupedExpression: expression.elseExpression groupSignatures: groupSignatures state: state];
			return;
		case MADQLExpressionKindFunction:
			for (MADQLExpression *argument in expression.arguments) {
				[self validateGroupedExpression: argument groupSignatures: groupSignatures state: state];
			}
			return;
		case MADQLExpressionKindCast:
			[self validateGroupedExpression: expression.operand groupSignatures: groupSignatures state: state];
			return;
	}
}

#pragma mark ORDER BY and REPORT GROUP BY

- (MADQLBoundOrderKey *)bindOrderKey:(MADQLOrderKey *)key state:(MADQLQueryState *)state {
	MADQLBoundOrderKey *bound = [[MADQLBoundOrderKey alloc] init];
	bound.sourceKey = key;
	bound.direction = key.direction;
	bound.nullsPlacement = key.nullsPlacement;
	bound.ownerNodeID = state.node.nodeID;
	bound.span = key.span ?: key.name.span ?: state.node.span ?: [MADQLSpan unknownSpan];
	bound.kind = MADQueryValueKindUnknown;
	MADQLName *name = key.name;
	NSArray<MADQLIdentifier *> *components = name.components ?: @[];
	if (components.count == 0) {
		[self emitError: @"E_SYNTAX" reason: @"expected_token"
				detail: @"ORDER BY requires a column or output name."
				 nodeID: state.node.nodeID identifier: nil span: bound.span relatedSpan: nil];
		return bound;
	}
	if (components.count == 1) {
		MADQLIdentifier *identifier = components.firstObject;
		MADQLBoundOutput *output = [self matchOutputForIdentifier: identifier inOutputs: state.node.outputs];
		if (output != nil) {
			bound.referenceBindingKind = MADQLReferenceBindingKindOutputKey;
			bound.outputKey = output.key;
			bound.kind = output.kind;
			bound.scale = output.scale;
			key.referenceBindingKind = MADQLReferenceBindingKindOutputKey;
			key.boundOutputKey = output.key;
			key.boundInputAlias = nil;
			key.boundFieldName = nil;
			key.boundOwnerNodeID = state.node.nodeID;
			if (output.kind == MADQueryValueKindBinary) {
				[self emitError: @"E_TYPE" reason: @"incompatible_types"
						detail: @"ORDER BY over a binary value is not supported."
						 nodeID: state.node.nodeID identifier: output.key
						   span: bound.span relatedSpan: nil];
			}
			return bound;
		}
		MADQLResolvedField *resolved = [self resolveBareFieldIdentifier: identifier
															   inInputs: state.inputs
																  state: state
																   span: bound.span];
		if (resolved == nil) return bound;
		[self applyResolvedField: resolved toBoundOrderKey: bound sourceKey: key state: state];
	} else {
		MADQLResolvedField *resolved = [self resolveQualifiedPath: components
														 inInputs: state.inputs
															state: state
															 span: bound.span];
		if (resolved == nil) return bound;
		[self applyResolvedField: resolved toBoundOrderKey: bound sourceKey: key state: state];
	}
	if (bound.kind == MADQueryValueKindBinary) {
		[self emitError: @"E_TYPE" reason: @"incompatible_types"
				detail: @"ORDER BY over a binary value is not supported."
				 nodeID: state.node.nodeID identifier: bound.outputKey ?: bound.fieldName
				   span: bound.span relatedSpan: nil];
	}
	return bound;
}

- (void)applyResolvedField:(MADQLResolvedField *)resolved
		toBoundOrderKey:(MADQLBoundOrderKey *)bound
			   sourceKey:(MADQLOrderKey *)key
				   state:(MADQLQueryState *)state {
	bound.referenceBindingKind = MADQLReferenceBindingKindInputField;
	bound.inputAlias = resolved.alias;
	bound.fieldName = resolved.fieldName;
	bound.outputKey = nil;
	bound.kind = resolved.kind;
	bound.scale = resolved.scale;
	bound.ownerNodeID = state.node.nodeID;
	key.referenceBindingKind = MADQLReferenceBindingKindInputField;
	key.boundInputAlias = resolved.alias;
	key.boundFieldName = resolved.fieldName;
	key.boundOutputKey = nil;
	key.boundOwnerNodeID = state.node.nodeID;

	BOOL restricted = state.node.distinct || state.node.hasAggregates || state.node.hasGrouping;
	if (!restricted) return;
	BOOL allowed = NO;
	for (MADQLBoundOutput *output in state.node.outputs) {
		if (output.isSimpleField && MADQLFoldEqual(output.sourceAlias, resolved.alias) &&
			MADQLFoldEqual(output.sourceField, resolved.fieldName)) {
			allowed = YES;
			break;
		}
	}
	if (!allowed) {
		MADQLExpression *probe = [[MADQLExpression alloc] init];
		probe.kind = MADQLExpressionKindReference;
		probe.referenceBindingKind = MADQLReferenceBindingKindInputField;
		probe.boundInputAlias = resolved.alias;
		probe.boundFieldName = resolved.fieldName;
		if ([state.groupSignatures containsObject: MADQLExpressionSignature(probe)]) allowed = YES;
	}
	if (!allowed) {
		NSString *display = [NSString stringWithFormat: @"%@.%@", resolved.alias ?: @"?", resolved.fieldName ?: @"?"];
		[self emitError: @"E_FIELD" reason: @"unreturned_order_field"
				detail: [NSString stringWithFormat: @"ORDER BY field '%@' must be a returned output field under DISTINCT or aggregation.", display]
				 nodeID: state.node.nodeID identifier: display span: bound.span relatedSpan: nil];
	}
}

- (void)validateReportGroupKeysForState:(MADQLQueryState *)state {
	NSMutableDictionary<NSString *, MADQLSpan *> *seen = [NSMutableDictionary dictionary];
	for (MADQLOrderKey *key in state.query.reportGroupByKeys) {
		MADQLSpan *span = key.span ?: key.name.span ?: state.node.span;
		NSArray<MADQLIdentifier *> *components = key.name.components ?: @[];
		if (components.count == 0) {
			[self emitError: @"E_SYNTAX" reason: @"expected_token"
					detail: @"REPORT GROUP BY requires an output column name."
					 nodeID: state.node.nodeID identifier: nil span: span relatedSpan: nil];
			continue;
		}
		if (components.count != 1) {
			[self emitError: @"E_FIELD" reason: @"unknown_output"
					detail: [NSString stringWithFormat: @"REPORT GROUP BY key '%@' must name a single output column.",
							  key.name.displayText]
					 nodeID: state.node.nodeID identifier: key.name.displayText span: span relatedSpan: nil];
			continue;
		}
		MADQLIdentifier *identifier = components.firstObject;
		MADQLBoundOutput *output = [self matchOutputForIdentifier: identifier inOutputs: state.node.outputs];
		if (output == nil) {
			[self emitError: @"E_FIELD" reason: @"unknown_output"
					detail: [NSString stringWithFormat: @"REPORT GROUP BY names the unknown output '%@'.", identifier.text ?: @""]
					 nodeID: state.node.nodeID identifier: identifier.text span: span relatedSpan: nil];
			continue;
		}
		NSString *fold = MADQLFoldASCII(output.key);
		MADQLSpan *firstSpan = seen[fold];
		if (firstSpan != nil) {
			[self emitError: @"E_DUPLICATE" reason: @"duplicate_report_group"
					detail: [NSString stringWithFormat: @"REPORT GROUP BY names the output '%@' more than once.", output.key]
					 nodeID: state.node.nodeID identifier: output.key span: span relatedSpan: firstSpan];
		} else {
			seen[fold] = span;
		}
		key.referenceBindingKind = MADQLReferenceBindingKindOutputKey;
		key.boundOutputKey = output.key;
		key.boundInputAlias = nil;
		key.boundFieldName = nil;
		key.boundOwnerNodeID = state.node.nodeID;
	}
}

- (MADQLBoundOrderKey *)bindCompoundOrderKey:(MADQLOrderKey *)key node:(MADQLBoundNode *)node {
	MADQLBoundOrderKey *bound = [[MADQLBoundOrderKey alloc] init];
	bound.sourceKey = key;
	bound.direction = key.direction;
	bound.nullsPlacement = key.nullsPlacement;
	bound.ownerNodeID = node.nodeID;
	bound.span = key.span ?: key.name.span ?: node.span ?: [MADQLSpan unknownSpan];
	bound.kind = MADQueryValueKindUnknown;
	NSArray<MADQLIdentifier *> *components = key.name.components ?: @[];
	if (components.count != 1) {
		[self emitError: @"E_FIELD" reason: @"unknown_output"
				detail: @"ORDER BY on a compound query must name a visible output column."
				 nodeID: node.nodeID identifier: key.name.displayText span: bound.span relatedSpan: nil];
		return bound;
	}
	MADQLBoundOutput *output = [self matchOutputForIdentifier: components.firstObject inOutputs: node.outputs];
	if (output == nil) {
		[self emitError: @"E_FIELD" reason: @"unknown_output"
				detail: [NSString stringWithFormat: @"The output '%@' is not a visible result column of this query.",
						  components.firstObject.text ?: @""]
				 nodeID: node.nodeID identifier: components.firstObject.text span: bound.span relatedSpan: nil];
		return bound;
	}
	bound.referenceBindingKind = MADQLReferenceBindingKindOutputKey;
	bound.outputKey = output.key;
	bound.kind = output.kind;
	bound.scale = output.scale;
	key.referenceBindingKind = MADQLReferenceBindingKindOutputKey;
	key.boundOutputKey = output.key;
	key.boundInputAlias = nil;
	key.boundFieldName = nil;
	key.boundOwnerNodeID = node.nodeID;
	if (output.kind == MADQueryValueKindBinary) {
		[self emitError: @"E_TYPE" reason: @"incompatible_types"
				detail: @"ORDER BY over a binary value is not supported."
				 nodeID: node.nodeID identifier: output.key span: bound.span relatedSpan: nil];
	}
	return bound;
}

- (nullable MADQLBinderType *)commonSetTypeForLeft:(MADQLBinderType *)left
											 right:(MADQLBinderType *)right
											span:(nullable MADQLSpan *)span
										   nodeID:(NSString *)nodeID
									   identifier:(nullable NSString *)identifier {
	BOOL leftNullLiteral = (left.kind == MADQueryValueKindNull && left.isNullLiteral);
	BOOL rightNullLiteral = (right.kind == MADQueryValueKindNull && right.isNullLiteral);
	if (leftNullLiteral && rightNullLiteral) {
		[self emitError: @"E_TYPE" reason: @"untyped_null"
				detail: @"A compound query column whose branches are all untyped NULL requires a CAST or a typed operand."
				 nodeID: nodeID identifier: identifier span: span relatedSpan: nil];
		return nil;
	}
	if (leftNullLiteral) {
		if (right.kind == MADQueryValueKindUnknown) return [MADQLBinderType unknownType];
		MADQLBinderType *result = [MADQLBinderType typeWithKind: right.kind scale: right.scale nullable: YES];
		result.offsetAware = right.offsetAware;
		return result;
	}
	if (rightNullLiteral) {
		if (left.kind == MADQueryValueKindUnknown) return [MADQLBinderType unknownType];
		MADQLBinderType *result = [MADQLBinderType typeWithKind: left.kind scale: left.scale nullable: YES];
		result.offsetAware = left.offsetAware;
		return result;
	}
	BOOL leftNumeric = MADQLIsNumericKind(left.kind);
	BOOL rightNumeric = MADQLIsNumericKind(right.kind);
	if (leftNumeric && rightNumeric) {
		BOOL anyNumber = (left.kind == MADQueryValueKindNumber || right.kind == MADQueryValueKindNumber);
		int16_t scale = anyNumber ? MAX(left.kind == MADQueryValueKindNumber ? left.scale : (int16_t)0,
										 right.kind == MADQueryValueKindNumber ? right.scale : (int16_t)0) : 0;
		return [MADQLBinderType typeWithKind: (anyNumber ? MADQueryValueKindNumber : MADQueryValueKindInteger)
									   scale: scale nullable: (left.nullable || right.nullable)];
	}
	if (left.kind == MADQueryValueKindUnknown || right.kind == MADQueryValueKindUnknown) {
		return [MADQLBinderType unknownType];
	}
	if (left.kind != right.kind) {
		[self emitError: @"E_TYPE" reason: @"incompatible_types"
				detail: [NSString stringWithFormat: @"Compound query columns must have a common type; %@ and %@ differ.",
						  MADQueryValueTypeName(left.kind), MADQueryValueTypeName(right.kind)]
				 nodeID: nodeID identifier: identifier span: span relatedSpan: nil];
		return nil;
	}
	if (left.kind == MADQueryValueKindTimestamp && left.offsetAware != right.offsetAware) {
		[self emitError: @"E_TYPE" reason: @"incompatible_types"
				detail: @"Cannot combine wall-clock TIMESTAMP and offset-aware TIMESTAMPTZ columns in a compound query."
				 nodeID: nodeID identifier: identifier span: span relatedSpan: nil];
		return nil;
	}
	MADQLBinderType *result = [MADQLBinderType typeWithKind: left.kind scale: left.scale
													nullable: (left.nullable || right.nullable)];
	result.offsetAware = left.offsetAware;
	return result;
}

- (void)bindSetQuery:(MADQLSelectQuery *)query node:(MADQLBoundNode *)node state:(MADQLQueryState *)state {
	node.kind = MADQLBoundNodeKindSetOperation;
	node.pushable = NO;
	node.sourceName = nil;
	node.driverToken = nil;
	node.distinct = NO;
	node.hasAggregates = NO;
	node.hasGrouping = NO;
	node.hasHaving = NO;
	node.setOperation = query.setOperation;
	node.setLeftNodeID = nil;
	node.setRightNodeID = nil;
	NSMutableArray<NSString *> *dependencies = [NSMutableArray array];
	MADQLSelectQuery *leftQuery = query.setLeft;
	MADQLBoundNode *leftNode = nil;
	if (leftQuery != nil) {
		leftNode = [self bindQuery: leftQuery
						 outerWith: state.outerWith
					   reservations: state.reservations
						   nameHint: nil
							 isRoot: NO];
		NSString *leftID = leftNode != nil ? leftNode.nodeID : (leftQuery.nodeID ?: @"");
		if (leftID.length > 0) {
			node.setLeftNodeID = leftID;
			[dependencies addObject: leftID];
		}
	} else {
		[self emitError: @"E_SYNTAX" reason: @"expected_token"
				detail: @"A compound query requires a left operand."
				 nodeID: node.nodeID identifier: nil span: query.span ?: node.span relatedSpan: nil];
	}
	MADQLBoundNode *rightNode = nil;
	if (query.setOperation != MADQLSetOperationNone) {
		MADQLSelectQuery *rightQuery = query.setRight;
		if (rightQuery != nil) {
			rightNode = [self bindQuery: rightQuery
							  outerWith: state.outerWith
							reservations: state.reservations
								nameHint: nil
								 isRoot: NO];
			NSString *rightID = rightNode != nil ? rightNode.nodeID : (rightQuery.nodeID ?: @"");
			if (rightID.length > 0) {
				node.setRightNodeID = rightID;
				if (![dependencies containsObject: rightID]) [dependencies addObject: rightID];
			}
		} else {
			[self emitError: @"E_SYNTAX" reason: @"expected_token"
					detail: @"A compound query requires a right operand."
					 nodeID: node.nodeID identifier: nil span: query.span ?: node.span relatedSpan: nil];
		}
	}
	node.dependencies = [dependencies copy];

	NSMutableArray<MADQLBoundOutput *> *outputs = [NSMutableArray array];
	if (query.setOperation == MADQLSetOperationNone) {
		// Single-operand wrapper: expose the operand's outputs and apply the
		// wrapper's own ordering.  The operand already validated its projection.
		NSArray<MADQLBoundOutput *> *leftOutputs = leftNode.outputs ?: @[];
		for (NSUInteger ordinal = 0; ordinal < leftOutputs.count; ordinal++) {
			MADQLBoundOutput *source = leftOutputs[ordinal];
			MADQLBoundOutput *output = [[MADQLBoundOutput alloc] init];
			output.identifier = [NSString stringWithFormat: @"%@.o%lu", node.nodeID, (unsigned long)ordinal];
			output.key = source.key;
			output.name = source.name;
			output.ordinal = ordinal;
			output.kind = source.kind;
			output.scale = source.scale;
			output.nullable = source.nullable;
			output.offsetAware = source.offsetAware;
			output.nullLiteral = source.nullLiteral;
			output.lineage = source.lineage ?: @[];
			[outputs addObject: output];
		}
	} else if (leftNode != nil) {
		NSArray<MADQLBoundOutput *> *leftOutputs = leftNode.outputs ?: @[];
		NSArray<MADQLBoundOutput *> *rightOutputs = rightNode.outputs ?: @[];
		NSString *operatorName = @"UNION";
		switch (query.setOperation) {
			case MADQLSetOperationUnionAll: operatorName = @"UNION ALL"; break;
			case MADQLSetOperationUnionDistinct: operatorName = @"UNION"; break;
			case MADQLSetOperationIntersect: operatorName = @"INTERSECT"; break;
			case MADQLSetOperationExcept: operatorName = @"EXCEPT"; break;
			case MADQLSetOperationNone: break;
		}
		if (rightNode != nil && leftOutputs.count != rightOutputs.count) {
			[self emitError: @"E_TYPE" reason: @"incompatible_column_count"
					detail: [NSString stringWithFormat: @"The operands of %@ must return the same number of columns (left has %lu, right has %lu).",
							  operatorName, (unsigned long)leftOutputs.count, (unsigned long)rightOutputs.count]
					 nodeID: node.nodeID identifier: nil
					   span: query.span ?: rightNode.span ?: node.span relatedSpan: leftNode.span];
		}
		for (NSUInteger ordinal = 0; ordinal < leftOutputs.count; ordinal++) {
			MADQLBoundOutput *leftOutput = leftOutputs[ordinal];
			MADQLBinderType *leftType = [MADQLBinderType typeWithKind: leftOutput.kind
																 scale: leftOutput.scale
															  nullable: leftOutput.nullable];
			leftType.offsetAware = leftOutput.offsetAware;
			leftType.isNullLiteral = leftOutput.nullLiteral;
			MADQLBinderType *common = leftType;
			if (ordinal < rightOutputs.count) {
				MADQLBoundOutput *rightOutput = rightOutputs[ordinal];
				MADQLBinderType *rightType = [MADQLBinderType typeWithKind: rightOutput.kind
																	  scale: rightOutput.scale
																   nullable: rightOutput.nullable];
				rightType.offsetAware = rightOutput.offsetAware;
				rightType.isNullLiteral = rightOutput.nullLiteral;
				MADQLBinderType *resolved = [self commonSetTypeForLeft: leftType
																 right: rightType
																  span: rightOutput.expression != nil ? rightOutput.expression.span : (query.span ?: node.span)
																nodeID: node.nodeID
															identifier: leftOutput.key];
				if (resolved != nil) common = resolved;
			}
			if (common.kind == MADQueryValueKindTimestamp && common.offsetAware) {
				[self emitError: @"E_UNSUPPORTED" reason: @"temporal_offset_comparison"
						detail: [NSString stringWithFormat: @"Compound query output '%@' uses offset-aware TIMESTAMPTZ; normalize to a common offset or cast to TEXT before combining branches.",
								  leftOutput.key]
						 nodeID: node.nodeID identifier: leftOutput.key
						   span: query.span ?: node.span relatedSpan: nil];
			}
			MADQLBoundOutput *output = [[MADQLBoundOutput alloc] init];
			output.identifier = [NSString stringWithFormat: @"%@.o%lu", node.nodeID, (unsigned long)ordinal];
			output.key = leftOutput.key;
			output.name = leftOutput.name.length > 0 ? leftOutput.name : leftOutput.key;
			output.ordinal = ordinal;
			output.kind = common.kind;
			output.scale = common.scale;
			output.nullable = (rightNode == nil || ordinal >= rightOutputs.count) ? YES : common.nullable;
			output.offsetAware = common.offsetAware;
			output.nullLiteral = (common.kind == MADQueryValueKindNull);
			output.lineage = @[ [NSString stringWithFormat: @"%@.%@", node.nodeID, output.key] ];
			[outputs addObject: output];
		}
	}
	node.outputs = [outputs copy];

	NSMutableArray<MADQLBoundOrderKey *> *orderKeys = [NSMutableArray array];
	for (MADQLOrderKey *orderKey in query.orderByKeys) {
		MADQLBoundOrderKey *boundKey = [self bindCompoundOrderKey: orderKey node: node];
		if (boundKey != nil) {
			for (MADQLBoundOutput *output in outputs) {
				if (boundKey.outputKey != nil && [output.key isEqualToString: boundKey.outputKey] &&
					output.kind == MADQueryValueKindTimestamp && output.offsetAware) {
					[self emitError: @"E_UNSUPPORTED" reason: @"temporal_offset_comparison"
							detail: [NSString stringWithFormat: @"ORDER BY over offset-aware TIMESTAMPTZ output '%@' is not supported; normalize the value or cast to TEXT.",
									  output.key]
							 nodeID: node.nodeID identifier: output.key span: boundKey.span relatedSpan: nil];
					break;
				}
			}
		}
		if (boundKey != nil) [orderKeys addObject: boundKey];
	}
	node.orderKeys = [orderKeys copy];

	MADQLQueryState *setState = [[MADQLQueryState alloc] init];
	setState.node = node;
	setState.query = query;
	[self validateReportGroupKeysForState: setState];

	NSMutableArray<NSString *> *operations = [NSMutableArray array];
	switch (query.setOperation) {
		case MADQLSetOperationUnionAll: [operations addObject: @"union-all"]; break;
		case MADQLSetOperationUnionDistinct: [operations addObject: @"union"]; break;
		case MADQLSetOperationIntersect: [operations addObject: @"intersect"]; break;
		case MADQLSetOperationExcept: [operations addObject: @"except"]; break;
		case MADQLSetOperationNone: [operations addObject: @"project"]; break;
	}
	if (query.orderByKeys.count > 0) [operations addObject: @"order"];
	[operations addObject: @"project"];
	node.localOperations = [operations copy];
	[self rebuildColumnsForNode: node];
}

#pragma mark Pushdown classification

- (BOOL)relationContainsJoin:(nullable MADQLRelation *)relation {
	if (relation == nil) return NO;
	if (relation.kind == MADQLRelationKindJoin) return YES;
	if (relation.kind == MADQLRelationKindDerived) return NO;
	return NO;
}

- (BOOL)isPushableOperand:(MADQLExpression *)expression {
	if (expression == nil) return NO;
	switch (expression.kind) {
		case MADQLExpressionKindReference:
			return expression.referenceBindingKind == MADQLReferenceBindingKindInputField;
		case MADQLExpressionKindParameter:
			return YES;
		case MADQLExpressionKindLiteral:
			switch (expression.literalKind) {
				case MADQLLiteralKindInteger:
				case MADQLLiteralKindDecimal:
				case MADQLLiteralKindString:
				case MADQLLiteralKindBoolean:
				case MADQLLiteralKindNull:
				case MADQLLiteralKindDate:
				case MADQLLiteralKindTime:
				case MADQLLiteralKindTimestamp:
					return YES;
				case MADQLLiteralKindTimestamptz:
					return NO;
			}
			return NO;
		default:
			return NO;
	}
}

- (BOOL)isPushableBooleanExpression:(MADQLExpression *)expression {
	if (expression == nil) return YES;
	switch (expression.kind) {
		case MADQLExpressionKindComparison:
			return [self isPushableOperand: expression.left] && [self isPushableOperand: expression.right];
		case MADQLExpressionKindLogical:
			return [self isPushableBooleanExpression: expression.left] &&
				   [self isPushableBooleanExpression: expression.right];
		case MADQLExpressionKindNot:
			return [self isPushableBooleanExpression: expression.operand];
		case MADQLExpressionKindIsNull:
			return [self isPushableOperand: expression.operand];
		default:
			return NO;
	}
}

- (BOOL)allJoinExpressionsPushableInRelation:(nullable MADQLRelation *)relation {
	if (relation == nil) return YES;
	if (relation.kind == MADQLRelationKindTable) return YES;
	if (relation.kind == MADQLRelationKindDerived) return NO;
	if (relation.kind == MADQLRelationKindJoin) {
		if (relation.onExpression == nil) return NO;
		if (![self isPushableBooleanExpression: relation.onExpression]) return NO;
		return [self allJoinExpressionsPushableInRelation: relation.left] &&
			   [self allJoinExpressionsPushableInRelation: relation.right];
	}
	return NO;
}

- (MADQueryValueKind)kindForInputAlias:(nullable NSString *)inputAlias
							 fieldName:(nullable NSString *)fieldName
								 state:(MADQLQueryState *)state {
	if (inputAlias.length == 0 || fieldName.length == 0) return MADQueryValueKindUnknown;
	MADQLBoundInput *input = nil;
	for (MADQLBoundInput *candidate in state.inputs) {
		if (MADQLFoldEqual(candidate.alias, inputAlias)) {
			input = candidate;
			break;
		}
	}
	if (input == nil) return MADQueryValueKindUnknown;
	if ([self isDerivedOrWithInput: input]) {
		MADQLBoundNode *child = input.upstreamNodeID.length > 0 ? self.nodesByID[(NSString * _Nonnull)input.upstreamNodeID] : nil;
		for (MADQLBoundOutput *output in child.outputs) {
			if (MADQLFoldEqual(output.key, fieldName)) return output.kind;
		}
		return MADQueryValueKindUnknown;
	}
	MADQLTableInfo *table = [self tableInfoForInput: input node: state.node];
	if (table == nil) return MADQueryValueKindUnknown;
	for (MADQLFieldInfo *field in table.fields) {
		if (MADQLExactEqual(field.name, fieldName) ||
			MADQLFoldEqual(field.name, fieldName)) return field.kind;
	}
	return MADQueryValueKindUnknown;
}

- (MADQueryValueKind)kindForBoundReference:(MADQLExpression *)expression state:(MADQLQueryState *)state {
	if (expression.referenceBindingKind == MADQLReferenceBindingKindOutputKey) {
		for (MADQLBoundOutput *output in state.node.outputs) {
			if (MADQLExactEqual(output.key, expression.boundOutputKey)) return output.kind;
		}
		return MADQueryValueKindUnknown;
	}
	if (expression.referenceBindingKind != MADQLReferenceBindingKindInputField) return MADQueryValueKindUnknown;
	return [self kindForInputAlias: expression.boundInputAlias
						 fieldName: expression.boundFieldName
							 state: state];
}

- (BOOL)expressionReferencesNumberField:(nullable MADQLExpression *)expression
								  state:(MADQLQueryState *)state {
	if (expression == nil) return NO;
	if (expression.kind == MADQLExpressionKindReference &&
		[self kindForBoundReference: expression state: state] == MADQueryValueKindNumber) return YES;
	if ([self expressionReferencesNumberField: expression.operand state: state]) return YES;
	if ([self expressionReferencesNumberField: expression.left state: state]) return YES;
	if ([self expressionReferencesNumberField: expression.right state: state]) return YES;
	if ([self expressionReferencesNumberField: expression.elseExpression state: state]) return YES;
	for (MADQLExpression *argument in expression.arguments) {
		if ([self expressionReferencesNumberField: argument state: state]) return YES;
	}
	return NO;
}

- (BOOL)sqliteQueryReferencesNumberField:(MADQLQueryState *)state {
	for (MADQLBoundOutput *output in state.node.outputs) {
		if (output.kind == MADQueryValueKindNumber) return YES;
	}
	for (MADQLBoundOrderKey *key in state.node.orderKeys) {
		if (key.kind == MADQueryValueKindNumber) return YES;
		MADQLOrderKey *sourceKey = key.sourceKey;
		if (sourceKey.referenceBindingKind == MADQLReferenceBindingKindOutputKey) {
			for (MADQLBoundOutput *output in state.node.outputs) {
				if (MADQLExactEqual(output.key, sourceKey.boundOutputKey) &&
					output.kind == MADQueryValueKindNumber) return YES;
			}
		} else if (sourceKey.referenceBindingKind == MADQLReferenceBindingKindInputField &&
				   [self kindForInputAlias: sourceKey.boundInputAlias
								 fieldName: sourceKey.boundFieldName
									 state: state] == MADQueryValueKindNumber) {
			return YES;
		}
	}
	if ([self expressionReferencesNumberField: state.query.whereExpression state: state]) return YES;
	for (MADQLExpression *expression in state.query.groupByExpressions) {
		if ([self expressionReferencesNumberField: expression state: state]) return YES;
	}
	if ([self expressionReferencesNumberField: state.query.havingExpression state: state]) return YES;
	NSMutableArray<MADQLExpression *> *joinExpressions = [NSMutableArray array];
	[self collectJoinOnExpressions: state.query.fromRelation into: joinExpressions];
	for (MADQLExpression *expression in joinExpressions) {
		if ([self expressionReferencesNumberField: expression state: state]) return YES;
	}
	for (MADQLSelectItem *item in state.query.selectItems) {
		if ([self expressionReferencesNumberField: item.expression state: state]) return YES;
	}
	return NO;
}

- (BOOL)queryIsPushableSourceLocal:(MADQLQueryState *)state {
	MADQLQueryState *s = state;
	MADQLSelectQuery *query = s.query;
	MADQLBoundNode *node = s.node;
	if (query.distinct) return NO;
	if (node.hasAggregates || query.groupByExpressions.count > 0 || query.havingExpression != nil) return NO;
	if (query.fromRelation == nil || s.inputs.count == 0) return NO;
	NSMutableSet<NSString *> *sourceKeys = [NSMutableSet set];
	for (MADQLBoundInput *input in s.inputs) {
		if (input.relation == nil || input.relation.kind != MADQLRelationKindTable) return NO;
		if (input.withName != nil || input.isDerived || input.upstreamNodeID != nil) return NO;
		if (input.physicalPathComponents.count == 0) return NO;
		[sourceKeys addObject: input.sourceName ?: @""];
	}
	if (sourceKeys.count > 1) return NO;
	NSString * _Nullable sourceKey = sourceKeys.anyObject;
	if (sourceKey != nil && [self.driverTokensBySource[sourceKey] isEqualToString: @"sqlite3"] &&
		[self sqliteQueryReferencesNumberField: state]) return NO;
	for (MADQLSelectItem *item in query.selectItems) {
		if (item.kind != MADQLSelectItemKindExpression) return NO;
		MADQLExpression *expression = item.expression;
		if (expression == nil || expression.kind != MADQLExpressionKindReference ||
			expression.referenceBindingKind != MADQLReferenceBindingKindInputField) return NO;
	}
	if (query.whereExpression != nil && ![self isPushableBooleanExpression: query.whereExpression]) return NO;
	if (![self allJoinExpressionsPushableInRelation: query.fromRelation]) return NO;
	return YES;
}

#pragma mark Local lowering

- (void)collectJoinOnExpressions:(nullable MADQLRelation *)relation
							into:(NSMutableArray<MADQLExpression *> *)expressions {
	if (relation == nil) return;
	if (relation.kind == MADQLRelationKindJoin) {
		[self collectJoinOnExpressions: relation.left into: expressions];
		[self collectJoinOnExpressions: relation.right into: expressions];
		if (relation.onExpression != nil) [expressions addObject: (MADQLExpression * _Nonnull)relation.onExpression];
	} else if (relation.kind == MADQLRelationKindDerived) {
		// Derived inputs are separate nodes; their expressions are not part of
		// this node's field references.
	}
}

- (void)collectReferencedFieldsFromExpression:(MADQLExpression *)expression
										 input:(MADQLBoundInput *)input
										fields:(NSMutableArray<NSString *> *)fields
										  seen:(NSMutableSet<NSString *> *)seen {
	if (expression == nil) return;
	if (expression.kind == MADQLExpressionKindReference) {
		if (expression.referenceBindingKind == MADQLReferenceBindingKindInputField &&
			expression.boundFieldName.length > 0 &&
			MADQLFoldEqual(expression.boundInputAlias, input.alias)) {
			NSString *fold = MADQLFoldASCII(expression.boundFieldName);
			if (![seen containsObject: fold]) {
				[seen addObject: fold];
				[fields addObject: (NSString * _Nonnull)expression.boundFieldName];
			}
		}
		return;
	}
	switch (expression.kind) {
		case MADQLExpressionKindUnary:
		case MADQLExpressionKindNot:
		case MADQLExpressionKindIsNull:
		case MADQLExpressionKindAggregate:
			[self collectReferencedFieldsFromExpression: expression.operand input: input fields: fields seen: seen];
			break;
		case MADQLExpressionKindBinary:
		case MADQLExpressionKindComparison:
		case MADQLExpressionKindLogical:
		case MADQLExpressionKindLike:
			[self collectReferencedFieldsFromExpression: expression.left input: input fields: fields seen: seen];
			[self collectReferencedFieldsFromExpression: expression.right input: input fields: fields seen: seen];
			break;
		case MADQLExpressionKindInList:
			[self collectReferencedFieldsFromExpression: MADQLInSubject(expression) input: input fields: fields seen: seen];
			for (MADQLExpression *argument in expression.arguments) {
				[self collectReferencedFieldsFromExpression: argument input: input fields: fields seen: seen];
			}
			break;
		case MADQLExpressionKindBetween: {
			MADQLExpression *value = nil, *low = nil, *high = nil;
			MADQLBetweenParts(expression, &value, &low, &high);
			[self collectReferencedFieldsFromExpression: value input: input fields: fields seen: seen];
			[self collectReferencedFieldsFromExpression: low input: input fields: fields seen: seen];
			[self collectReferencedFieldsFromExpression: high input: input fields: fields seen: seen];
			break;
		}
		case MADQLExpressionKindCoalesce:
			for (MADQLExpression *argument in expression.arguments) {
				[self collectReferencedFieldsFromExpression: argument input: input fields: fields seen: seen];
			}
			break;
		case MADQLExpressionKindCase:
			for (MADQLExpression *argument in expression.arguments) {
				[self collectReferencedFieldsFromExpression: argument input: input fields: fields seen: seen];
			}
			[self collectReferencedFieldsFromExpression: expression.elseExpression input: input fields: fields seen: seen];
			break;
		case MADQLExpressionKindFunction:
			for (MADQLExpression *argument in expression.arguments) {
				[self collectReferencedFieldsFromExpression: argument input: input fields: fields seen: seen];
			}
			break;
		case MADQLExpressionKindCast:
			[self collectReferencedFieldsFromExpression: expression.operand input: input fields: fields seen: seen];
			break;
		case MADQLExpressionKindReference:
		case MADQLExpressionKindParameter:
		case MADQLExpressionKindLiteral:
			break;
	}
}

- (NSArray<NSString *> *)referencedFieldsForInput:(MADQLBoundInput *)input state:(MADQLQueryState *)state {
	NSMutableArray<NSString *> *fields = [NSMutableArray array];
	NSMutableSet<NSString *> *seen = [NSMutableSet set];
	for (MADQLSelectItem *item in state.query.selectItems) {
		if (item.kind == MADQLSelectItemKindExpression && item.expression != nil) {
			[self collectReferencedFieldsFromExpression: item.expression input: input fields: fields seen: seen];
		}
	}
	NSMutableArray<MADQLExpression *> *onExpressions = [NSMutableArray array];
	[self collectJoinOnExpressions: state.query.fromRelation into: onExpressions];
	for (MADQLExpression *onExpr in onExpressions) {
		[self collectReferencedFieldsFromExpression: onExpr input: input fields: fields seen: seen];
	}
	[self collectReferencedFieldsFromExpression: state.query.whereExpression input: input fields: fields seen: seen];
	for (MADQLExpression *groupExpr in state.query.groupByExpressions) {
		[self collectReferencedFieldsFromExpression: groupExpr input: input fields: fields seen: seen];
	}
	[self collectReferencedFieldsFromExpression: state.query.havingExpression input: input fields: fields seen: seen];
	for (MADQLOrderKey *orderKey in state.query.orderByKeys) {
		if (orderKey.referenceBindingKind != MADQLReferenceBindingKindInputField) continue;
		if (orderKey.boundFieldName.length == 0) continue;
		if (!MADQLFoldEqual(orderKey.boundInputAlias, input.alias)) continue;
		NSString *fold = MADQLFoldASCII(orderKey.boundFieldName);
		if (![seen containsObject: fold]) {
			[seen addObject: fold];
			[fields addObject: (NSString * _Nonnull)orderKey.boundFieldName];
		}
	}
	return [fields copy];
}

- (void)lowerPhysicalInputsForLocalNode:(MADQLBoundNode *)node state:(MADQLQueryState *)state {
	NSMutableArray<MADQLBoundInput *> *inputs = [node.inputs mutableCopy] ?: [NSMutableArray array];
	for (MADQLBoundInput *input in inputs) {
		if ([self isDerivedOrWithInput: input] || input.upstreamNodeID != nil) {
			if (input.upstreamOutputsByKey == nil && input.upstreamNodeID.length > 0) {
				MADQLBoundNode *child = self.nodesByID[(NSString * _Nonnull)input.upstreamNodeID];
				if (child != nil) input.upstreamOutputsByKey = [self outputsDictionaryForNode: child];
			}
			continue;
		}
		if (input.relation == nil || input.relation.kind != MADQLRelationKindTable) continue;

		MADQLBoundNode *synthetic = [[MADQLBoundNode alloc] init];
		synthetic.nodeID = [NSString stringWithFormat: @"%@#s%lu", node.nodeID, (unsigned long)input.index];
		synthetic.name = [NSString stringWithFormat: @"%@#scan", input.alias ?: @"input"];
		synthetic.kind = MADQLBoundNodeKindSyntheticScan;
		synthetic.isSynthetic = YES;
		synthetic.isRoot = NO;
		synthetic.reachable = NO;
		synthetic.query = nil;
		synthetic.span = input.span ?: node.span;
		synthetic.sourceName = input.sourceName;
		synthetic.driverToken = input.sourceName.length > 0 ? self.driverTokensBySource[(NSString * _Nonnull)input.sourceName] : nil;
		synthetic.physicalPathComponents = [input.physicalPathComponents copy] ?: @[];
		synthetic.physicalTableName = input.physicalPathComponents.lastObject;
		synthetic.effectiveTableAlias = input.alias;
		synthetic.pushable = YES;
		synthetic.localOperations = @[ @"project" ];
		synthetic.inputs = @[];
		synthetic.dependencies = @[];
		synthetic.orderKeys = @[];

		NSArray<NSString *> *fields = [self referencedFieldsForInput: input state: state];
		MADQLTableInfo *tableInfo = [self tableInfoForInput: input node: node];
		if (fields.count == 0) {
			// A local scan still needs at least one projected field to preserve
			// row count (for example SELECT COUNT(*) with no referenced column).
			if (tableInfo.fields.count > 0) {
				fields = @[ tableInfo.fields.firstObject.name ?: @"rowid" ];
			} else if (input.sourceName.length > 0 &&
					   [self.driverTokensBySource[(NSString * _Nonnull)input.sourceName] isEqualToString: @"sqlite3"]) {
				fields = @[ @"rowid" ];
			}
		}
		NSMutableArray<MADQLBoundOutput *> *synthOutputs = [NSMutableArray array];
		NSUInteger ordinal = 0;
		for (NSString *fieldName in fields) {
			MADQLBoundOutput *output = [[MADQLBoundOutput alloc] init];
			output.identifier = [NSString stringWithFormat: @"%@.o%lu", synthetic.nodeID, (unsigned long)ordinal];
			output.key = fieldName;
			output.name = fieldName;
			output.ordinal = ordinal++;
			MADQLExpression *reference = [[MADQLExpression alloc] init];
			reference.kind = MADQLExpressionKindReference;
			reference.span = synthetic.span;
			MADQLIdentifier *aliasIdent = [[MADQLIdentifier alloc] initWithText: input.alias ?: @"" quoted: NO span: synthetic.span];
			MADQLIdentifier *fieldIdent = [[MADQLIdentifier alloc] initWithText: fieldName quoted: NO span: synthetic.span];
			reference.name = [[MADQLName alloc] initWithComponents: @[ aliasIdent, fieldIdent ] span: synthetic.span];
			reference.referenceBindingKind = MADQLReferenceBindingKindInputField;
			reference.boundInputAlias = input.alias;
			reference.boundFieldName = fieldName;
			reference.boundOwnerNodeID = node.nodeID;
			output.expression = reference;
			MADQLFieldInfo *fieldInfo = nil;
			if (tableInfo != nil) {
				for (MADQLFieldInfo *candidate in tableInfo.fields) {
					if (MADQLExactEqual(candidate.name, fieldName) || MADQLFoldEqual(candidate.name, fieldName)) {
						fieldInfo = candidate;
						break;
					}
				}
			}
			output.kind = fieldInfo != nil ? fieldInfo.kind : MADQueryValueKindUnknown;
			output.scale = (fieldInfo != nil && fieldInfo.kind == MADQueryValueKindNumber) ?
				MADQLScaleFromTypeName(fieldInfo.typeName) : 0;
			output.nullable = YES;
			output.lineage = [self physicalLineageForInput: input fieldName: fieldName];
			output.isSimpleField = YES;
			output.sourceAlias = input.alias;
			output.sourceField = fieldName;
			output.sourceFieldName = fieldName;
			output.isPrivate = YES;
			[synthOutputs addObject: output];
		}
		synthetic.outputs = [synthOutputs copy];
		[self rebuildColumnsForNode: synthetic];
		self.nodesByID[synthetic.nodeID] = synthetic;
		[self.allNodes addObject: synthetic];

		input.upstreamNodeID = synthetic.nodeID;
		input.upstreamOutputsByKey = [self outputsDictionaryForNode: synthetic];
		input.isDerived = YES;
	}
	node.inputs = [inputs copy];
	NSMutableArray<NSString *> *dependencies = [NSMutableArray array];
	NSMutableSet<NSString *> *seenDependencies = [NSMutableSet set];
	for (MADQLBoundInput *input in inputs) {
		if (input.upstreamNodeID.length > 0 && ![seenDependencies containsObject: (NSString * _Nonnull)input.upstreamNodeID]) {
			[seenDependencies addObject: (NSString * _Nonnull)input.upstreamNodeID];
			[dependencies addObject: (NSString * _Nonnull)input.upstreamNodeID];
		}
	}
	node.dependencies = [dependencies copy];
}

#pragma mark Join fanout risks

- (void)collectInputsInRelation:(nullable MADQLRelation *)relation
						  state:(MADQLQueryState *)state
						   into:(NSMutableArray<MADQLBoundInput *> *)result {
	if (relation == nil) return;
	if (relation.kind == MADQLRelationKindJoin) {
		[self collectInputsInRelation: relation.left state: state into: result];
		[self collectInputsInRelation: relation.right state: state into: result];
		return;
	}
	for (MADQLBoundInput *input in state.inputs) {
		if (input.relation == relation) { [result addObject: input]; return; }
	}
}

- (void)collectComparisonStringsInExpression:(MADQLExpression *)expression
									   left:(NSSet<NSString *> *)leftAliases
									  right:(NSSet<NSString *> *)rightAliases
								 links:(NSMutableArray<NSString *> *)links
							  hasEquality:(BOOL *)hasEquality {
	if (expression == nil) return;
	if (expression.kind == MADQLExpressionKindLogical) {
		[self collectComparisonStringsInExpression: expression.left left: leftAliases right: rightAliases links: links hasEquality: hasEquality];
		[self collectComparisonStringsInExpression: expression.right left: leftAliases right: rightAliases links: links hasEquality: hasEquality];
		return;
	}
	if (expression.kind == MADQLExpressionKindNot) {
		[self collectComparisonStringsInExpression: expression.operand left: leftAliases right: rightAliases links: links hasEquality: hasEquality];
		return;
	}
	if (expression.kind != MADQLExpressionKindComparison) return;
	NSMutableSet<NSString *> *leftRefs = [NSMutableSet set];
	NSMutableSet<NSString *> *rightRefs = [NSMutableSet set];
	NSMutableArray<NSString *> *displayParts = [NSMutableArray array];
	for (MADQLExpression *operand in @[ expression.left ?: (id)[NSNull null], expression.right ?: (id)[NSNull null] ]) {
		if (![operand isKindOfClass: [MADQLExpression class]]) continue;
		if (operand.kind == MADQLExpressionKindReference && operand.boundInputAlias.length > 0) {
			NSString *fold = MADQLFoldASCII(operand.boundInputAlias);
			if ([leftAliases containsObject: fold]) [leftRefs addObject: fold];
			if ([rightAliases containsObject: fold]) [rightRefs addObject: fold];
			[displayParts addObject: [NSString stringWithFormat: @"%@.%@",
									  operand.boundInputAlias, operand.boundFieldName ?: @"?"]];
		} else {
			[displayParts addObject: @"?"];
		}
	}
	if ((leftRefs.count > 0 && rightRefs.count > 0) || (leftRefs.count > 0 && rightAliases.count == 0)) {
		NSString *text = [NSString stringWithFormat: @"%@ %@ %@",
						  displayParts.count > 0 ? displayParts[0] : @"?",
						  MADQLComparisonSymbol(expression.operation),
						  displayParts.count > 1 ? displayParts[1] : @"?"];
		[links addObject: text];
		if (expression.operation == MADQLExpressionOperatorEqual && leftRefs.count > 0 && rightRefs.count > 0) {
			if (hasEquality) *hasEquality = YES;
		}
	}
}

- (void)analyzeJoinRisksForState:(MADQLQueryState *)state {
	NSArray<MADQLExpression *> *onExpressions = [NSMutableArray array];
	NSMutableArray<MADQLExpression *> *collected = [NSMutableArray array];
	[self collectJoinOnExpressions: state.query.fromRelation into: collected];
	onExpressions = collected;
	if (onExpressions.count == 0) return;

	// Prefer numeric measure output keys when the catalog identifies them.  When
	// types are pending (offline check without a catalog) still report the
	// node's displayed output keys so the fan-out risk names affected fields.
	NSMutableArray<NSString *> *measureKeys = [NSMutableArray array];
	for (MADQLBoundOutput *output in state.node.outputs) {
		if (output.kind == MADQueryValueKindInteger || output.kind == MADQueryValueKindNumber) {
			[measureKeys addObject: output.key];
		}
	}
	if (measureKeys.count == 0) {
		for (MADQLBoundOutput *output in state.node.outputs) {
			if (output.key.length > 0) [measureKeys addObject: output.key];
		}
	}
	NSString *measureText = measureKeys.count > 0 ? [measureKeys componentsJoinedByString: @", "] : @"displayed fields";

	[self analyzeJoinRelation: state.query.fromRelation state: state measures: measureText];
}

- (void)analyzeJoinRelation:(nullable MADQLRelation *)relation
					  state:(MADQLQueryState *)state
				   measures:(nullable NSString *)measureText {
	if (relation == nil) return;
	if (relation.kind != MADQLRelationKindJoin) return;
	[self analyzeJoinRelation: relation.left state: state measures: measureText];
	[self analyzeJoinRelation: relation.right state: state measures: measureText];

	NSMutableArray<MADQLBoundInput *> *leftInputs = [NSMutableArray array];
	NSMutableArray<MADQLBoundInput *> *rightInputs = [NSMutableArray array];
	[self collectInputsInRelation: relation.left state: state into: leftInputs];
	[self collectInputsInRelation: relation.right state: state into: rightInputs];
	NSMutableSet<NSString *> *leftAliases = [NSMutableSet set];
	NSMutableSet<NSString *> *rightAliases = [NSMutableSet set];
	for (MADQLBoundInput *input in leftInputs) [leftAliases addObject: MADQLFoldASCII(input.alias ?: @"")];
	for (MADQLBoundInput *input in rightInputs) [rightAliases addObject: MADQLFoldASCII(input.alias ?: @"")];

	NSMutableArray<NSString *> *links = [NSMutableArray array];
	BOOL hasEquality = NO;
	[self collectComparisonStringsInExpression: relation.onExpression
										 left: leftAliases right: rightAliases
										links: links hasEquality: &hasEquality];
	if (links.count == 0) {
		NSString *message = [NSString stringWithFormat:
			@"possible_fanout (Cartesian product): the join has no comparison connecting its two sides; every row pair may match. Affected fields: %@.",
			measureText ?: @"displayed fields"];
		[self addWarningString: message toNode: state.node];
		return;
	}
	NSString *keys = [links componentsJoinedByString: @" AND "];
	NSString *message = [NSString stringWithFormat:
		@"possible_fanout: join keys %@ have no proven uniqueness; matching rows may multiply. Affected fields: %@. Verify the join keys are unique or aggregate the measures at the intended grain.",
		keys, measureText ?: @"displayed fields"];
	[self addWarningString: message toNode: state.node];
}

#pragma mark Reachability and topological order

- (void)computeReachabilityAndOrderFromRoot:(MADQLBoundNode *)root {
	self.orderedNodes = [NSMutableArray array];
	NSMutableArray<NSString *> *stack = [NSMutableArray array];
	[self visitTopoNode: root.nodeID stack: stack];
}

- (void)visitTopoNode:(NSString *)nodeID stack:(NSMutableArray<NSString *> *)stack {
	if (nodeID.length == 0) return;
	MADQLBoundNode *node = self.nodesByID[nodeID];
	if (node == nil) return;
	NSMutableDictionary<NSString *, NSNumber *> *topoState = self.topoState;
	NSNumber *value = topoState[nodeID];
	if (value.integerValue == 2) return;
	if (value.integerValue == 1) {
		NSUInteger index = [stack indexOfObject: nodeID];
		NSMutableArray<NSString *> *path = [NSMutableArray array];
		if (index != NSNotFound) {
			for (NSUInteger i = index; i < stack.count; i++) [path addObject: stack[i]];
		} else {
			[path addObject: nodeID];
		}
		[path addObject: nodeID];
		[self emitCyclePath: [path componentsJoinedByString: @" -> "] span: node.span querySymbol: nodeID];
		return;
	}
	topoState[nodeID] = @1;
	node.reachable = YES;
	[stack addObject: nodeID];
	for (NSString *dependency in node.dependencies) {
		[self visitTopoNode: dependency stack: stack];
	}
	[stack removeLastObject];
	topoState[nodeID] = @2;
	[self.orderedNodes addObject: node];
}

#pragma mark Columns and query helpers

- (void)rebuildColumnsForNode:(MADQLBoundNode *)node {
	if (node == nil) return;
	NSMutableArray<MADQueryColumn *> *columns = [NSMutableArray array];
	for (MADQLBoundOutput *output in node.outputs) {
		NSString *key = output.key ?: @"";
		NSString *name = output.name.length > 0 ? output.name : key;
		[columns addObject: [[MADQueryColumn alloc] initWithKey: key name: name kind: output.kind scale: output.scale]];
	}
	self.columnsByNodeID[node.nodeID ?: @""] = [columns copy];
}

@end

#pragma mark - Binder entry point

@implementation MADQLBinder

+ (MADQLBoundStatement *)bindStatement:(MADQLStatement *)statement
							  bindings:(nullable NSDictionary<NSString *, MADQLSourceDescriptor *> *)bindings
							   catalog:(nullable id<MADQLSourceCatalog>)catalog {
	MADQLBindingEngine *engine = [[MADQLBindingEngine alloc] init];
	return [engine runWithStatement: statement bindings: bindings catalog: catalog];
}

@end

#pragma mark - Bound model classes

@implementation MADQLBoundOutput
- (instancetype)init {
	if (self = [super init]) {
		_identifier = @"";
		_key = @"";
		_name = @"";
		_lineage = @[];
		_kind = MADQueryValueKindUnknown;
		_nullable = YES;
	}
	return self;
}
@end

@implementation MADQLBoundInput
- (instancetype)init {
	if (self = [super init]) {
		_alias = @"";
		_physicalPathComponents = @[];
		_tablePath = @[];
	}
	return self;
}
@end

@implementation MADQLBoundOrderKey
- (instancetype)init {
	if (self = [super init]) {
		_span = [MADQLSpan unknownSpan];
		_kind = MADQueryValueKindUnknown;
		_direction = MADQLOrderDirectionAscending;
		_nullsPlacement = MADQLNullsPlacementLast;
	}
	return self;
}
@end

@implementation MADQLBoundNode
- (instancetype)init {
	if (self = [super init]) {
		_nodeID = @"";
		_name = @"";
		_inputs = @[];
		_dependencies = @[];
		_outputs = @[];
		_orderKeys = @[];
		_localOperations = @[];
		_warnings = @[];
	}
	return self;
}
@end

@implementation MADQLBoundStatement
- (instancetype)init {
	if (self = [super init]) {
		_rootNodeID = @"";
		_nodesByID = @{};
		_orderedNodes = @[];
		_columnsByNodeID = @{};
		_diagnostics = @[];
		_warnings = @[];
		_checksPerformed = @[];
		_checksPending = @[];
	}
	return self;
}
- (BOOL)succeeded {
	return self.diagnostics.count == 0;
}
@end

static NSString *MADQLRemappedNodeID(NSString * _Nullable nodeID, NSDictionary<NSString *, NSString *> *mapping) {
	if (nodeID == nil) return nil;
	NSString *mapped = mapping[nodeID];
	return mapped != nil ? mapped : nodeID;
}

static NSString *MADQLRemappedDottedIdentifier(NSString *identifier, NSDictionary<NSString *, NSString *> *mapping) {
	if (identifier.length == 0 || mapping.count == 0) return identifier;
	NSRange dot = [identifier rangeOfString: @"."];
	NSString *head = dot.location == NSNotFound ? identifier : [identifier substringToIndex: dot.location];
	NSString *mapped = mapping[head];
	if (mapped == nil || [mapped isEqualToString: head]) return identifier;
	if (dot.location == NSNotFound) return mapped;
	return [mapped stringByAppendingString: [identifier substringFromIndex: dot.location]];
}

static NSArray<NSString *> *MADQLRemappedDependencyList(NSArray<NSString *> *dependencies,
													   NSDictionary<NSString *, NSString *> *mapping) {
	if (dependencies.count == 0 || mapping.count == 0) return dependencies;
	NSMutableArray<NSString *> *result = [NSMutableArray arrayWithCapacity: dependencies.count];
	for (NSString *entry in dependencies) {
		[result addObject: MADQLRemappedNodeID(entry, mapping) ?: entry];
	}
	return [result copy];
}

@implementation MADQLBoundOrderKey (MADQLInternalFinalization)

+ (MADQLBoundOrderKey *)madql_boundOrderKeyFromQueryOrderKey:(MADQLOrderKey *)sourceKey {
	MADQLBoundOrderKey *key = [[self alloc] init];
	key.sourceKey = sourceKey;
	key.referenceBindingKind = sourceKey.referenceBindingKind;
	key.inputAlias = sourceKey.boundInputAlias;
	key.fieldName = sourceKey.boundFieldName;
	key.outputKey = sourceKey.boundOutputKey;
	key.ownerNodeID = sourceKey.boundOwnerNodeID;
	key.direction = sourceKey.direction;
	key.nullsPlacement = sourceKey.nullsPlacement;
	key.kind = MADQueryValueKindUnknown;
	key.scale = 0;
	key.span = sourceKey.span;
	return key;
}

@end

@implementation MADQLBoundStatement (MADQLInternalFinalization)

- (nullable MADQLBoundStatement *)madql_boundStatementByRemappingNodeIDs:(NSDictionary<NSString *, NSString *> *)nodeIDMapping
																   error:(NSError * _Nullable * _Nullable)error {
	NSDictionary<NSString *, NSString *> *mapping = nodeIDMapping ?: @{};
	for (id key in mapping) {
		id value = mapping[key];
		if (![key isKindOfClass: [NSString class]] || ![value isKindOfClass: [NSString class]] ||
			[(NSString *)key length] == 0 || [(NSString *)value length] == 0) {
			if (error) {
				*error = MADQLErrorMake(MADQLErrorInternal, @"E_INTERNAL",
										@"The bound node ID remapping must map non-empty identifiers to non-empty identifiers.",
										@"bind", nil, nil);
			}
			return nil;
		}
	}

	NSMutableDictionary<NSString *, NSString *> *newIDByOldID = [NSMutableDictionary dictionary];
	NSMutableSet<NSString *> *usedNewIDs = [NSMutableSet set];
	for (MADQLBoundNode *node in self.nodesByID.allValues) {
		NSString *newID = MADQLRemappedNodeID(node.nodeID, mapping) ?: @"";
		if (newID.length == 0 || [usedNewIDs containsObject: newID]) {
			if (error) {
				*error = MADQLErrorMake(MADQLErrorInternal, @"E_INTERNAL",
										[NSString stringWithFormat: @"The bound node ID remapping produced an empty or duplicate node ID '%@'.",
										 newID],
										@"bind", nil, node.nodeID);
			}
			return nil;
		}
		[usedNewIDs addObject: newID];
		newIDByOldID[node.nodeID] = newID;
	}

	NSMutableDictionary<NSString *, MADQLBoundNode *> *newNodesByID = [NSMutableDictionary dictionaryWithCapacity: self.nodesByID.count];
	NSMutableDictionary<NSValue *, MADQLBoundOutput *> *newOutputByOldOutput = [NSMutableDictionary dictionary];
	for (MADQLBoundNode *oldNode in self.nodesByID.allValues) {
		NSString *newNodeID = newIDByOldID[oldNode.nodeID] ?: oldNode.nodeID;
		MADQLBoundNode *newNode = [[MADQLBoundNode alloc] init];
		newNode.nodeID = newNodeID;
		newNode.name = oldNode.name;
		newNode.kind = oldNode.kind;
		newNode.isSynthetic = oldNode.isSynthetic;
		newNode.isRoot = oldNode.isRoot;
		newNode.reachable = oldNode.reachable;
		newNode.query = oldNode.query;
		newNode.setOperation = oldNode.setOperation;
		newNode.setLeftNodeID = MADQLRemappedNodeID(oldNode.setLeftNodeID, mapping);
		newNode.setRightNodeID = MADQLRemappedNodeID(oldNode.setRightNodeID, mapping);
		newNode.sourceName = oldNode.sourceName;
		newNode.driverToken = oldNode.driverToken;
		newNode.physicalPathComponents = oldNode.physicalPathComponents;
		newNode.effectiveTableAlias = oldNode.effectiveTableAlias;
		newNode.physicalTableName = oldNode.physicalTableName;
		newNode.distinct = oldNode.distinct;
		newNode.hasAggregates = oldNode.hasAggregates;
		newNode.hasGrouping = oldNode.hasGrouping;
		newNode.hasHaving = oldNode.hasHaving;
		newNode.pushable = oldNode.pushable;
		newNode.localOperations = [oldNode.localOperations copy];
		newNode.warnings = [oldNode.warnings copy];
		newNode.span = oldNode.span;
		newNode.dependencies = MADQLRemappedDependencyList(oldNode.dependencies, mapping);

		NSMutableArray<MADQLBoundOutput *> *newOutputs = [NSMutableArray arrayWithCapacity: oldNode.outputs.count];
		for (MADQLBoundOutput *oldOutput in oldNode.outputs) {
			MADQLBoundOutput *newOutput = [[MADQLBoundOutput alloc] init];
			newOutput.identifier = MADQLRemappedDottedIdentifier(oldOutput.identifier, mapping);
			newOutput.key = oldOutput.key;
			newOutput.name = oldOutput.name;
			newOutput.ordinal = oldOutput.ordinal;
			newOutput.expression = oldOutput.expression;
			newOutput.kind = oldOutput.kind;
			newOutput.scale = oldOutput.scale;
			newOutput.nullable = oldOutput.nullable;
			newOutput.offsetAware = oldOutput.offsetAware;
			newOutput.nullLiteral = oldOutput.nullLiteral;
			NSMutableArray<NSString *> *lineage = [NSMutableArray arrayWithCapacity: oldOutput.lineage.count];
			for (NSString *entry in oldOutput.lineage) {
				[lineage addObject: MADQLRemappedDottedIdentifier(entry, mapping) ?: entry];
			}
			newOutput.lineage = [lineage copy];
			newOutput.isSimpleField = oldOutput.isSimpleField;
			newOutput.sourceAlias = oldOutput.sourceAlias;
			newOutput.sourceField = oldOutput.sourceField;
			newOutput.sourceFieldName = oldOutput.sourceFieldName;
			newOutput.isPrivate = oldOutput.isPrivate;
			[newOutputs addObject: newOutput];
			newOutputByOldOutput[[NSValue valueWithPointer: (__bridge const void *)oldOutput]] = newOutput;
		}
		newNode.outputs = [newOutputs copy];
		newNodesByID[newNodeID] = newNode;
	}

	NSMutableDictionary<NSString *, MADQLBoundNode *> *newNodeByOldID = [NSMutableDictionary dictionaryWithCapacity: self.nodesByID.count];
	for (MADQLBoundNode *oldNode in self.nodesByID.allValues) {
		NSString *newNodeID = newIDByOldID[oldNode.nodeID] ?: oldNode.nodeID;
		MADQLBoundNode *newNode = newNodesByID[newNodeID];
		newNodeByOldID[oldNode.nodeID] = newNode;

		NSMutableArray<MADQLBoundInput *> *inputs = [NSMutableArray arrayWithCapacity: oldNode.inputs.count];
		for (MADQLBoundInput *oldInput in oldNode.inputs) {
			MADQLBoundInput *newInput = [[MADQLBoundInput alloc] init];
			newInput.alias = oldInput.alias;
			newInput.declaredAlias = oldInput.declaredAlias;
			newInput.explicitAlias = oldInput.explicitAlias;
			newInput.index = oldInput.index;
			newInput.relationKind = oldInput.relationKind;
			newInput.isDerived = oldInput.isDerived;
			newInput.upstreamNodeID = MADQLRemappedNodeID(oldInput.upstreamNodeID, mapping);
			newInput.sourceName = oldInput.sourceName;
			newInput.physicalPathComponents = [oldInput.physicalPathComponents copy];
			newInput.tablePath = [oldInput.tablePath copy];
			newInput.withName = oldInput.withName;
			newInput.relation = oldInput.relation;
			newInput.span = oldInput.span;
			if (oldInput.upstreamOutputsByKey != nil) {
				NSMutableDictionary<NSString *, MADQLBoundOutput *> *outputsByKey =
					[NSMutableDictionary dictionaryWithCapacity: oldInput.upstreamOutputsByKey.count];
				for (NSString *key in oldInput.upstreamOutputsByKey) {
					MADQLBoundOutput *oldOutput = oldInput.upstreamOutputsByKey[key];
					MADQLBoundOutput *newOutput =
						newOutputByOldOutput[[NSValue valueWithPointer: (__bridge const void *)oldOutput]];
					outputsByKey[key] = newOutput ?: oldOutput;
				}
				newInput.upstreamOutputsByKey = [outputsByKey copy];
			}
			[inputs addObject: newInput];
		}
		newNode.inputs = [inputs copy];

		NSMutableArray<MADQLBoundOrderKey *> *orderKeys = [NSMutableArray arrayWithCapacity: oldNode.orderKeys.count];
		for (MADQLBoundOrderKey *oldKey in oldNode.orderKeys) {
			MADQLBoundOrderKey *newKey = [[MADQLBoundOrderKey alloc] init];
			newKey.sourceKey = oldKey.sourceKey;
			newKey.referenceBindingKind = oldKey.referenceBindingKind;
			newKey.inputAlias = oldKey.inputAlias;
			newKey.fieldName = oldKey.fieldName;
			newKey.outputKey = oldKey.outputKey;
			newKey.ownerNodeID = MADQLRemappedNodeID(oldKey.ownerNodeID, mapping);
			newKey.direction = oldKey.direction;
			newKey.nullsPlacement = oldKey.nullsPlacement;
			newKey.kind = oldKey.kind;
			newKey.scale = oldKey.scale;
			newKey.span = oldKey.span;
			[orderKeys addObject: newKey];
		}
		newNode.orderKeys = [orderKeys copy];
	}

	NSMutableArray<MADQLBoundNode *> *orderedNodes = [NSMutableArray arrayWithCapacity: self.orderedNodes.count];
	for (MADQLBoundNode *oldNode in self.orderedNodes) {
		MADQLBoundNode *newNode = newNodeByOldID[oldNode.nodeID];
		if (newNode != nil) [orderedNodes addObject: newNode];
	}

	NSMutableDictionary<NSString *, NSArray<MADQueryColumn *> *> *columnsByNodeID =
		[NSMutableDictionary dictionaryWithCapacity: self.columnsByNodeID.count];
	for (NSString *oldNodeID in self.columnsByNodeID) {
		NSString *newNodeID = MADQLRemappedNodeID(oldNodeID, mapping) ?: oldNodeID;
		if (columnsByNodeID[newNodeID] != nil) {
			if (error) {
				*error = MADQLErrorMake(MADQLErrorInternal, @"E_INTERNAL",
										[NSString stringWithFormat: @"The bound column remapping produced duplicate node ID '%@'.",
										 newNodeID],
										@"bind", nil, oldNodeID);
			}
			return nil;
		}
		columnsByNodeID[newNodeID] = [self.columnsByNodeID[oldNodeID] copy];
	}

	MADQLBoundStatement *result = [[MADQLBoundStatement alloc] init];
	result.statement = self.statement;
	result.rootNodeID = MADQLRemappedNodeID(self.rootNodeID, mapping) ?: @"";
	result.nodesByID = [newNodesByID copy];
	result.orderedNodes = [orderedNodes copy];
	result.columnsByNodeID = [columnsByNodeID copy];
	result.diagnostics = [self.diagnostics copy];
	result.warnings = [self.warnings copy];
	result.checksPerformed = [self.checksPerformed copy];
	result.checksPending = [self.checksPending copy];
	result.catalogChecked = self.catalogChecked;
	return result;
}

@end

#pragma mark - Canonical text

NSString *MADQLCanonicalTextForBoundStatement(MADQLBoundStatement *boundStatement) {
	if (boundStatement == nil || boundStatement.statement == nil) return @"";
	return MADQLCanonicalTextForStatement(boundStatement.statement);
}

#pragma mark - Plan

static NSString *MADQLSourcePathString(NSArray<NSString *> *components) {
	return [components componentsJoinedByString: @"."];
}

static NSArray<NSString *> *MADQLOutputKeys(NSArray<MADQLBoundOutput *> *outputs) {
	NSMutableArray<NSString *> *keys = [NSMutableArray arrayWithCapacity: outputs.count];
	for (MADQLBoundOutput *output in outputs) {
		if (output.key.length > 0) [keys addObject: output.key];
	}
	return [keys copy];
}

static NSString *MADQLQualifiedTableSQL(NSArray<NSString *> *components, MADDatabase *database) {
	NSMutableArray<NSString *> *parts = [NSMutableArray array];
	for (NSString *component in components) {
		[parts addObject: [database newSafeIdentifier: component]];
	}
	return [parts componentsJoinedByString: @"."];
}

static NSString *MADQLSQLExpression(MADQLExpression *expression,
									NSDictionary<NSString *, NSString *> *sqlAliases,
									MADDatabase *database) {
	if (expression == nil) return @"NULL";
	switch (expression.kind) {
		case MADQLExpressionKindReference: {
			NSString *alias = expression.boundInputAlias;
			NSString *sqlAlias = nil;
			for (NSString *key in sqlAliases) {
				if (MADQLExactEqual(key, alias) || MADQLFoldEqual(key, alias)) { sqlAlias = sqlAliases[key]; break; }
			}
			if (sqlAlias == nil) sqlAlias = alias ?: @"?";
			return [NSString stringWithFormat: @"%@.%@", sqlAlias,
					[database newSafeFieldIdentifier: expression.boundFieldName ?: @"?"]];
		}
		case MADQLExpressionKindParameter:
			return @"?";
		case MADQLExpressionKindLiteral: {
			switch (expression.literalKind) {
				case MADQLLiteralKindNull: return @"NULL";
				case MADQLLiteralKindInteger:
				case MADQLLiteralKindDecimal:
					return expression.literalText ?: @"0";
				case MADQLLiteralKindBoolean: {
					BOOL postgres = [NSStringFromClass([database class]) rangeOfString: @"Postgres" options: NSCaseInsensitiveSearch].location != NSNotFound;
					if (postgres) return expression.literalBoolean ? @"TRUE" : @"FALSE";
					return expression.literalBoolean ? @"1" : @"0";
				}
				case MADQLLiteralKindString:
				case MADQLLiteralKindDate:
				case MADQLLiteralKindTime:
				case MADQLLiteralKindTimestamp:
				case MADQLLiteralKindTimestamptz:
					return [database newSafeLiteral: expression.literalText ?: @"" onConnection: nil];
			}
			return @"NULL";
		}
		case MADQLExpressionKindComparison: {
			NSString *left = MADQLSQLExpression(expression.left, sqlAliases, database);
			NSString *right = MADQLSQLExpression(expression.right, sqlAliases, database);
			return [NSString stringWithFormat: @"(%@ %@ %@)", left,
					MADQLComparisonSymbol(expression.operation), right];
		}
		case MADQLExpressionKindLogical: {
			NSString *left = MADQLSQLExpression(expression.left, sqlAliases, database);
			NSString *right = MADQLSQLExpression(expression.right, sqlAliases, database);
			NSString *op = expression.operation == MADQLExpressionOperatorOr ? @"OR" : @"AND";
			return [NSString stringWithFormat: @"(%@ %@ %@)", left, op, right];
		}
		case MADQLExpressionKindNot:
			return [NSString stringWithFormat: @"(NOT %@)", MADQLSQLExpression(expression.operand, sqlAliases, database)];
		case MADQLExpressionKindIsNull: {
			NSString *operand = MADQLSQLExpression(expression.operand, sqlAliases, database);
			return expression.operation == MADQLExpressionOperatorIsNotNull ?
				[NSString stringWithFormat: @"(%@ IS NOT NULL)", operand] :
				[NSString stringWithFormat: @"(%@ IS NULL)", operand];
		}
		default:
			return @"?";
	}
}

static NSString *MADQLLocalSQLForSourceLocalNode(MADQLBoundNode *node,
												 NSDictionary<NSString *, NSString *> *dependencies,
												 MADDatabase *database);

static NSString *MADQLRelationSQL(MADQLRelation *relation,
								  NSDictionary<NSString *, MADQLBoundInput *> *inputsByRelationKey,
								  NSDictionary<NSString *, NSString *> *sqlAliases,
								  MADDatabase *database,
								  NSMutableArray<MADQLBoundInput *> *orderedInputs) {
	if (relation == nil) return @"";
	if (relation.kind == MADQLRelationKindTable) {
		MADQLBoundInput *input = nil;
		NSString *relationKey = [NSString stringWithFormat: @"%p", (__bridge void *)relation];
		input = inputsByRelationKey[relationKey];
		if (input == nil) return @"";
		[orderedInputs addObject: input];
		NSArray<NSString *> *path = input.physicalPathComponents.count > 0 ? input.physicalPathComponents : input.tablePath;
		NSString *sqlAlias = sqlAliases[input.alias] ?: [NSString stringWithFormat: @"t%lu", (unsigned long)input.index];
		return [NSString stringWithFormat: @"%@ AS %@",
				MADQLQualifiedTableSQL(path, database), [database newSafeIdentifier: sqlAlias]];
	}
	if (relation.kind == MADQLRelationKindDerived) {
		return @"";
	}
	NSString *left = MADQLRelationSQL(relation.left, inputsByRelationKey, sqlAliases, database, orderedInputs);
	NSString *right = MADQLRelationSQL(relation.right, inputsByRelationKey, sqlAliases, database, orderedInputs);
	NSString *on = MADQLSQLExpression(relation.onExpression, sqlAliases, database);
	NSString *joined = [NSString stringWithFormat: @"%@\n%@ %@\n    ON %@",
						left, MADQLJoinSQLName(relation.joinType), right, on];
	if (relation.explicitParentheses) joined = [NSString stringWithFormat: @"(%@)", joined];
	return joined;
}

static NSString *MADQLLocalSQLForSourceLocalNode(MADQLBoundNode *node,
												 NSDictionary<NSString *, NSString *> *dependencies,
												 MADDatabase *database) {
	(void)dependencies;
	MADQLSelectQuery *query = node.query;
	if (query == nil) return nil;
	NSMutableDictionary<NSString *, NSString *> *sqlAliases = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, MADQLBoundInput *> *inputsByRelationKey = [NSMutableDictionary dictionary];
	NSUInteger index = 0;
	for (MADQLBoundInput *input in node.inputs) {
		NSString *sqlAlias = [NSString stringWithFormat: @"t%lu", (unsigned long)index++];
		sqlAliases[input.alias] = sqlAlias;
		if (input.relation != nil) {
			inputsByRelationKey[[NSString stringWithFormat: @"%p", (__bridge void *)input.relation]] = input;
		}
	}
	if (inputsByRelationKey.count == 0) return nil;
	NSMutableArray<MADQLBoundInput *> *orderedInputs = [NSMutableArray array];
	NSString *from = MADQLRelationSQL(query.fromRelation, inputsByRelationKey, sqlAliases, database, orderedInputs);
	if (from.length == 0) return nil;

	NSMutableArray<NSString *> *projections = [NSMutableArray array];
	for (MADQLBoundOutput *output in node.outputs) {
		NSString *sqlAlias = nil;
		for (NSString *key in sqlAliases) {
			if (MADQLExactEqual(key, output.sourceAlias) || MADQLFoldEqual(key, output.sourceAlias)) {
				sqlAlias = sqlAliases[key];
				break;
			}
		}
		if (sqlAlias == nil) sqlAlias = @"t0";
		NSString *field = [database newSafeFieldIdentifier: output.sourceField ?: output.key ?: @"?"];
		[projections addObject: [NSString stringWithFormat: @"%@.%@ AS %@",
								 sqlAlias, field, [database newSafeIdentifier: output.key ?: @"?"]]];
	}
	if (projections.count == 0) [projections addObject: @"1"];
	NSString *selectPart = [database selectPart] ?: @"SELECT";
	NSMutableString *sql = [NSMutableString stringWithFormat: @"%@ %@\nFROM\n%@",
							selectPart, [projections componentsJoinedByString: @",\n"], from];
	if (query.whereExpression != nil) {
		[sql appendFormat: @"\nWHERE\n%@", MADQLSQLExpression(query.whereExpression, sqlAliases, database)];
	}
	if (node.orderKeys.count > 0) {
		NSMutableArray<NSString *> *terms = [NSMutableArray array];
		NSString *driverToken = node.driverToken ?: @"";
		for (MADQLBoundOrderKey *key in node.orderKeys) {
			NSString *expressionSQL = nil;
			if (key.referenceBindingKind == MADQLReferenceBindingKindOutputKey && key.outputKey.length > 0) {
				MADQLBoundOutput *output = nil;
				for (MADQLBoundOutput *candidate in node.outputs) {
					if (MADQLExactEqual(candidate.key, key.outputKey) || MADQLFoldEqual(candidate.key, key.outputKey)) {
						output = candidate;
						break;
					}
				}
				if (output.isSimpleField && output.sourceAlias.length > 0 && output.sourceField.length > 0) {
					NSString *sqlAlias = nil;
					for (NSString *alias in sqlAliases) {
						if (MADQLExactEqual(alias, output.sourceAlias) || MADQLFoldEqual(alias, output.sourceAlias)) {
							sqlAlias = sqlAliases[alias];
							break;
						}
					}
					if (sqlAlias.length > 0) {
						expressionSQL = [NSString stringWithFormat: @"%@.%@",
										 [database newSafeIdentifier: sqlAlias],
										 [database newSafeFieldIdentifier: output.sourceField]];
					}
				}
			} else if (key.inputAlias.length > 0 && key.fieldName.length > 0) {
				NSString *sqlAlias = nil;
				for (NSString *alias in sqlAliases) {
					if (MADQLExactEqual(alias, key.inputAlias) || MADQLFoldEqual(alias, key.inputAlias)) {
						sqlAlias = sqlAliases[alias];
						break;
					}
				}
				if (sqlAlias.length == 0) return nil;
				expressionSQL = [NSString stringWithFormat: @"%@.%@",
								 [database newSafeIdentifier: sqlAlias],
								 [database newSafeFieldIdentifier: key.fieldName]];
			}
			if (expressionSQL == nil) return nil;
			NSString *term = MADQLSourceOrderTermsForKey(expressionSQL, driverToken, key.direction, key.nullsPlacement);
			if (term == nil) return nil;
			[terms addObject: term];
		}
		if (terms.count > 0) [sql appendFormat: @"\nORDER BY\n%@", [terms componentsJoinedByString: @", "]];
	}
	[sql appendString: @";"];
	return sql;
}

MADQLSourceOrderStrategy MADQLSourceOrderStrategyForDriverToken(NSString *driverToken,
																MADQLOrderDirection direction,
																MADQLNullsPlacement placement) {
	NSString *token = [MADQLSourceDescriptor canonicalDriverTokenForToken: driverToken] ?: driverToken;
	if ([token isEqualToString: @"sqlite3"] || [token isEqualToString: @"postgres"]) {
		return MADQLSourceOrderStrategyNativeClause;
	}
	if ([token isEqualToString: @"mysql"] || [token isEqualToString: @"sqlserver"]) {
		// Both drivers order NULL below every non-NULL value: ascending places
		// NULLs first and descending places NULLs last.
		BOOL nativeNullsFirst = direction != MADQLOrderDirectionDescending;
		BOOL requestedNullsFirst = placement == MADQLNullsPlacementFirst;
		return nativeNullsFirst == requestedNullsFirst
			? MADQLSourceOrderStrategyNativeDirection
			: MADQLSourceOrderStrategyRankTerm;
	}
	return MADQLSourceOrderStrategyUnsupported;
}

NSString * _Nullable MADQLSourceOrderTermsForKey(NSString *expressionSQL,
												 NSString *driverToken,
												 MADQLOrderDirection direction,
												 MADQLNullsPlacement placement) {
	if (expressionSQL.length == 0) return nil;
	NSString *token = [MADQLSourceDescriptor canonicalDriverTokenForToken: driverToken] ?: driverToken;
	MADQLSourceOrderStrategy strategy = MADQLSourceOrderStrategyForDriverToken(token, direction, placement);
	NSString *directionSQL = direction == MADQLOrderDirectionDescending ? @"DESC" : @"ASC";
	switch (strategy) {
		case MADQLSourceOrderStrategyNativeClause: {
			NSString *valueSQL = [token isEqualToString: @"sqlite3"]
				? [NSString stringWithFormat: @"((%@) COLLATE BINARY)", expressionSQL]
				: expressionSQL;
			NSString *nullsSQL = placement == MADQLNullsPlacementFirst ? @"NULLS FIRST" : @"NULLS LAST";
			return [NSString stringWithFormat: @"%@ %@ %@", valueSQL, directionSQL, nullsSQL];
		}
		case MADQLSourceOrderStrategyNativeDirection:
			return [NSString stringWithFormat: @"%@ %@", expressionSQL, directionSQL];
		case MADQLSourceOrderStrategyRankTerm: {
			// NULLS LAST: non-NULL (0) sorts before NULL (1).
			// NULLS FIRST: NULL (0) sorts before non-NULL (1).
			NSString *rankSQL = placement == MADQLNullsPlacementFirst
				? [NSString stringWithFormat: @"CASE WHEN (%@) IS NULL THEN 0 ELSE 1 END ASC", expressionSQL]
				: [NSString stringWithFormat: @"CASE WHEN (%@) IS NULL THEN 1 ELSE 0 END ASC", expressionSQL];
			return [NSString stringWithFormat: @"%@, %@ %@", rankSQL, expressionSQL, directionSQL];
		}
		case MADQLSourceOrderStrategyUnsupported:
			return nil;
	}
	return nil;
}

static NSString *MADQLSQLForSyntheticScanNode(MADQLBoundNode *node, MADDatabase *database) {
	NSArray<NSString *> *path = node.physicalPathComponents.count > 0 ? node.physicalPathComponents : @[];
	if (path.count == 0) return nil;
	NSMutableArray<NSString *> *projections = [NSMutableArray array];
	for (MADQLBoundOutput *output in node.outputs) {
		NSString *field = [database newSafeFieldIdentifier: output.sourceFieldName ?: output.key ?: @"?"];
		[projections addObject: [NSString stringWithFormat: @"t0.%@ AS %@",
								 field, [database newSafeIdentifier: output.key ?: @"?"]]];
	}
	if (projections.count == 0) [projections addObject: @"1"];
	NSString *selectPart = [database selectPart] ?: @"SELECT";
	return [NSString stringWithFormat: @"%@ %@\nFROM\n%@ AS %@;",
			selectPart, [projections componentsJoinedByString: @",\n"],
			MADQLQualifiedTableSQL(path, database), [database newSafeIdentifier: @"t0"]];
}

MADQLPlan * _Nullable MADQLPlanForBoundStatement(MADQLBoundStatement *boundStatement,
												 MADDatabase * _Nullable (^ _Nullable driverProvider)(NSString *sourceName),
												 NSError * _Nullable * _Nullable error) {
	if (boundStatement == nil) {
		if (error) {
			*error = MADQLErrorMake(MADQLErrorInput, @"E_INPUT", @"No bound statement was supplied.", @"plan", nil, nil);
		}
		return nil;
	}
	if (boundStatement.diagnostics.count > 0) {
		if (error) *error = MADQLErrorWithDiagnostics(boundStatement.diagnostics, @"plan");
		return nil;
	}
	MADQLBoundNode *root = boundStatement.nodesByID[boundStatement.rootNodeID ?: @""];
	MADQLPlan *plan = [[MADQLPlan alloc] init];
	NSMutableArray<MADQLPlanStage *> *stages = [NSMutableArray array];
	NSMutableDictionary<NSString *, NSString *> *drivers = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, MADDatabase *> *databaseCache = [NSMutableDictionary dictionary];
	NSMutableSet<NSString *> *missingDatabases = [NSMutableSet set];

	for (MADQLBoundNode *node in boundStatement.orderedNodes) {
		MADQLPlanStage *stage = [[MADQLPlanStage alloc] init];
		stage.nodeID = node.nodeID;
		stage.nodeName = node.name;
		stage.querySymbol = node.nodeID ?: @"";
		MADQLPlanStageKind kind = MADQLPlanStageKindLocalJoin;
		if (node.kind == MADQLBoundNodeKindSyntheticScan) kind = MADQLPlanStageKindSyntheticScan;
		else if (node.kind == MADQLBoundNodeKindSourceLocal) kind = MADQLPlanStageKindSourceRead;
		else if (node.kind == MADQLBoundNodeKindSetOperation) kind = MADQLPlanStageKindSetOperation;
		else if (node.hasAggregates || node.hasGrouping || node.hasHaving) kind = MADQLPlanStageKindLocalAggregate;
		stage.kind = kind;
		BOOL sourceSite = (node.kind == MADQLBoundNodeKindSyntheticScan || node.kind == MADQLBoundNodeKindSourceLocal);
		stage.executionSite = sourceSite ? @"source" : @"local";
		stage.sourceName = node.sourceName;
		stage.driverToken = node.driverToken;
		if (node.sourceName.length > 0 && node.driverToken.length > 0) {
			drivers[(NSString * _Nonnull)node.sourceName] = (NSString * _Nonnull)node.driverToken;
		}

		NSMutableArray<NSString *> *reads = [NSMutableArray array];
		NSString *sourceTable = nil;
		if (kind == MADQLPlanStageKindSyntheticScan) {
			NSString *path = MADQLSourcePathString(node.physicalPathComponents ?: @[]);
			if (path.length > 0) [reads addObject: path];
			sourceTable = path.length > 0 ? path : nil;
		} else if (kind == MADQLPlanStageKindSourceRead) {
			NSMutableArray<NSString *> *paths = [NSMutableArray array];
			for (MADQLBoundInput *input in node.inputs) {
				NSArray<NSString *> *components = input.physicalPathComponents.count > 0 ?
					input.physicalPathComponents : input.tablePath;
				NSString *path = MADQLSourcePathString(components ?: @[]);
				if (path.length > 0) { [reads addObject: path]; [paths addObject: path]; }
			}
			if (paths.count > 0) sourceTable = [paths componentsJoinedByString: @", "];
		} else if (kind == MADQLPlanStageKindSetOperation) {
			for (NSString *dependency in node.dependencies) {
				MADQLBoundNode *upstream = boundStatement.nodesByID[dependency];
				NSString *readName = upstream.name.length > 0 ? upstream.name : dependency;
				if (readName.length > 0) [reads addObject: readName];
			}
		} else {
			for (MADQLBoundInput *input in node.inputs) {
				MADQLBoundNode *upstream = input.upstreamNodeID.length > 0 ?
					boundStatement.nodesByID[(NSString * _Nonnull)input.upstreamNodeID] : nil;
				NSString *readName = upstream.name.length > 0 ? upstream.name : input.alias;
				if (readName.length > 0) [reads addObject: readName];
			}
		}
		stage.reads = [reads copy];
		stage.localOperations = node.localOperations ?: @[];
		NSMutableArray<NSString *> *publicOutputKeys = [NSMutableArray array];
		NSMutableArray<MADQueryColumn *> *internalColumns = [NSMutableArray array];
		for (MADQLBoundOutput *output in node.outputs ?: @[]) {
			if (output.isPrivate) {
				[internalColumns addObject: [[MADQueryColumn alloc] initWithKey: output.key
																		   name: output.name.length > 0 ? output.name : output.key
																		   kind: output.kind
																		  scale: output.scale]];
			} else if (output.key.length > 0) {
				[publicOutputKeys addObject: output.key];
			}
		}
		stage.outputKeys = [publicOutputKeys copy];
		stage.columns = boundStatement.columnsByNodeID[node.nodeID] ?: @[];
		stage.internalColumns = [internalColumns copy];
		stage.dependencies = node.dependencies ?: @[];
		stage.risks = node.warnings ?: @[];
		stage.sourceTable = sourceTable;

		if (sourceSite && driverProvider != nil && node.sourceName.length > 0) {
			MADDatabase *database = databaseCache[(NSString * _Nonnull)node.sourceName];
			if (database == nil && ![missingDatabases containsObject: (NSString * _Nonnull)node.sourceName]) {
				database = driverProvider((NSString * _Nonnull)node.sourceName);
				if (database != nil) databaseCache[(NSString * _Nonnull)node.sourceName] = database;
				else [missingDatabases addObject: (NSString * _Nonnull)node.sourceName];
			}
			if (database != nil) {
				if (kind == MADQLPlanStageKindSyntheticScan) {
					stage.sql = MADQLSQLForSyntheticScanNode(node, database);
				} else if (kind == MADQLPlanStageKindSourceRead) {
					stage.sql = MADQLLocalSQLForSourceLocalNode(node, @{}, database);
				}
			}
		}
		if (node.span != nil && node.span.startByte != NSNotFound) {
			stage.spanKnown = YES;
			stage.spanStartByte = node.span.startByte;
			stage.spanEndByte = node.span.endByte;
		} else {
			stage.spanKnown = NO;
		}
		[stages addObject: stage];
	}

	MADQLPlanStage *returnStage = [[MADQLPlanStage alloc] init];
	returnStage.kind = MADQLPlanStageKindReturn;
	returnStage.nodeID = root.nodeID;
	returnStage.querySymbol = root.nodeID ?: @"";
	returnStage.nodeName = @"return";
	returnStage.executionSite = @"local";
	returnStage.reads = root != nil ? @[ root.nodeID ?: @"" ] : @[];
	returnStage.localOperations = @[ @"project" ];
	returnStage.outputKeys = root != nil ? MADQLOutputKeys(root.outputs ?: @[]) : @[];
	returnStage.columns = root != nil ? (boundStatement.columnsByNodeID[root.nodeID] ?: @[]) : @[];
	returnStage.internalColumns = @[];
	returnStage.dependencies = root != nil ? @[ root.nodeID ?: @"" ] : @[];
	returnStage.risks = @[];
	if (root != nil && root.span != nil && root.span.startByte != NSNotFound) {
		returnStage.spanKnown = YES;
		returnStage.spanStartByte = root.span.startByte;
		returnStage.spanEndByte = root.span.endByte;
	} else {
		returnStage.spanKnown = NO;
	}
	[stages addObject: returnStage];

	plan.stages = [stages copy];
	plan.warnings = boundStatement.warnings ?: @[];
	plan.checksPerformed = boundStatement.checksPerformed ?: @[];
	plan.checksPending = boundStatement.checksPending ?: @[];
	plan.sourceDrivers = [drivers copy];
	plan.rootNodeID = boundStatement.rootNodeID;
	return plan;
}
