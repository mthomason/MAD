//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLStatement.h
//  MAD
//
//  The MADQL language frontend (candidate 2): UTF-8 byte spans, a general
//  lexer and recursive-descent parser for the BNF in docs/developers/madql-spec.md,
//  a structured query AST, and the canonical text printer.  Nothing here performs
//  I/O or binds a source.
//
//  The historical MADQLProgram/MADQLQuery model in MADQLProgram.h is retained
//  only as the temporary existing-document editing-profile frontend; the
//  standalone run/check/plan route uses these statement types exclusively.
//

#ifndef MAD_MADQLStatement_h
#define MAD_MADQLStatement_h

#import <Foundation/Foundation.h>
#import "MADQLProgram.h"

NS_ASSUME_NONNULL_BEGIN

@class MADQLSelectQuery;

#pragma mark - Tokens

typedef NS_ENUM(NSInteger, MADQLSyntaxTokenKind) {
	MADQLSyntaxTokenKindEnd = 0,
	MADQLSyntaxTokenKindIdentifier,
	MADQLSyntaxTokenKindParameter,
	MADQLSyntaxTokenKindString,
	MADQLSyntaxTokenKindInteger,
	MADQLSyntaxTokenKindDecimal,
	MADQLSyntaxTokenKindKeyword,
	MADQLSyntaxTokenKindLeftParen,
	MADQLSyntaxTokenKindRightParen,
	MADQLSyntaxTokenKindSemicolon,
	MADQLSyntaxTokenKindComma,
	MADQLSyntaxTokenKindDot,
	MADQLSyntaxTokenKindPlus,
	MADQLSyntaxTokenKindMinus,
	MADQLSyntaxTokenKindStar,
	MADQLSyntaxTokenKindSlash,
	MADQLSyntaxTokenKindPercent,
	MADQLSyntaxTokenKindEqual,
	MADQLSyntaxTokenKindNotEqual,
	MADQLSyntaxTokenKindLessThan,
	MADQLSyntaxTokenKindLessThanOrEqual,
	MADQLSyntaxTokenKindGreaterThan,
	MADQLSyntaxTokenKindGreaterThanOrEqual,
	MADQLSyntaxTokenKindInvalid,
};

/// One lexical token with its zero-based end-exclusive UTF-8 byte span.
@interface MADQLSyntaxToken : NSObject

@property (nonatomic) MADQLSyntaxTokenKind kind;
@property (nonatomic) NSUInteger startByte;
@property (nonatomic) NSUInteger endByte;
/// Decoded identifier/string/number text, or the original spelling for a keyword.
@property (copy, nonatomic) NSString *text;
/// Uppercase keyword spelling when kind is Keyword.
@property (copy, nonatomic, nullable) NSString *keyword;
/// YES when the identifier was written with double quotes or the string with single quotes.
@property (nonatomic) BOOL quoted;
/// 1-based human line and Unicode scalar column of the first byte.
@property (nonatomic) NSUInteger line;
@property (nonatomic) NSUInteger column;
/// A lexical error, when kind is Invalid.
@property (copy, nonatomic, nullable) NSString *error;

@end

/// Tokenize `text` without parsing.  On invalid input returns the tokens produced
/// up to and including the invalid token and fills `diagnostics` when supplied.
FOUNDATION_EXPORT NSArray<MADQLSyntaxToken *> *MADQLTokenizeStatement(NSString *text,
																	  NSArray<MADQLDiagnostic *> * _Nullable * _Nullable diagnostics);

#pragma mark - Names and spans

/// One identifier token: its decoded text, whether it was quoted, and its span.
@interface MADQLIdentifier : NSObject

- (instancetype)initWithText:(NSString *)text quoted:(BOOL)quoted span:(nullable MADQLSpan *)span NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@property (copy, nonatomic) NSString *text;
@property (nonatomic) BOOL quoted;
@property (strong, nonatomic, nullable) MADQLSpan *span;

@end

/// A dotted path: `a`, `a.b`, `a.b.c`, ...  The components preserve whether each
/// was quoted, so a quoted name containing a dot stays one component.
@interface MADQLName : NSObject

- (instancetype)initWithComponents:(NSArray<MADQLIdentifier *> *)components
							  span:(nullable MADQLSpan *)span NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@property (copy, nonatomic) NSArray<MADQLIdentifier *> *components;
@property (strong, nonatomic, nullable) MADQLSpan *span;

/// The dotted display text with each component quoted only when its own quote
/// flag requires it (diagnostics and lineage).
@property (readonly, copy, nonatomic) NSString *displayText;
@property (readonly, nonatomic) NSUInteger componentCount;

@end

#pragma mark - Expressions

typedef NS_ENUM(NSInteger, MADQLAggregateKind) {
	MADQLAggregateKindCount = 0,
	MADQLAggregateKindSum,
	MADQLAggregateKindMin,
	MADQLAggregateKindMax,
	MADQLAggregateKindAverage,
};

typedef NS_ENUM(NSInteger, MADQLLiteralKind) {
	MADQLLiteralKindNull = 0,
	MADQLLiteralKindInteger,
	MADQLLiteralKindDecimal,
	MADQLLiteralKindString,
	MADQLLiteralKindBoolean,
	MADQLLiteralKindDate,
	MADQLLiteralKindTime,
	MADQLLiteralKindTimestamp,
	MADQLLiteralKindTimestamptz,
};

typedef NS_ENUM(NSInteger, MADQLParameterTypeKind) {
	MADQLParameterTypeKindInteger = 0,
	MADQLParameterTypeKindDecimal,
	MADQLParameterTypeKindText,
	MADQLParameterTypeKindBoolean,
	MADQLParameterTypeKindDate,
	MADQLParameterTypeKindTime,
	MADQLParameterTypeKindTimestamp,
	MADQLParameterTypeKindTimestamptz,
};

typedef NS_ENUM(NSInteger, MADQLScalarFunctionKind) {
	MADQLScalarFunctionNone = 0,
	MADQLScalarFunctionAbs,
	MADQLScalarFunctionCeiling,
	MADQLScalarFunctionFloor,
	MADQLScalarFunctionRound,
	MADQLScalarFunctionNullIf,
	MADQLScalarFunctionUpper,
	MADQLScalarFunctionLower,
	MADQLScalarFunctionTrim,
	MADQLScalarFunctionLength,
	MADQLScalarFunctionSubstring,
};

typedef NS_ENUM(NSInteger, MADQLExpressionKind) {
	MADQLExpressionKindReference = 0,
	MADQLExpressionKindParameter,
	MADQLExpressionKindLiteral,
	MADQLExpressionKindUnary,
	MADQLExpressionKindBinary,
	MADQLExpressionKindComparison,
	MADQLExpressionKindLogical,
	MADQLExpressionKindNot,
	MADQLExpressionKindIsNull,
	MADQLExpressionKindInList,
	MADQLExpressionKindBetween,
	MADQLExpressionKindLike,
	MADQLExpressionKindAggregate,
	MADQLExpressionKindCoalesce,
	MADQLExpressionKindCase,
	MADQLExpressionKindFunction,
	MADQLExpressionKindCast,
};

typedef NS_ENUM(NSInteger, MADQLExpressionOperator) {
	MADQLExpressionOperatorNone = 0,
	MADQLExpressionOperatorUnaryPlus,
	MADQLExpressionOperatorUnaryMinus,
	MADQLExpressionOperatorAdd,
	MADQLExpressionOperatorSubtract,
	MADQLExpressionOperatorMultiply,
	MADQLExpressionOperatorDivide,
	MADQLExpressionOperatorEqual,
	MADQLExpressionOperatorNotEqual,
	MADQLExpressionOperatorLessThan,
	MADQLExpressionOperatorLessThanOrEqual,
	MADQLExpressionOperatorGreaterThan,
	MADQLExpressionOperatorGreaterThanOrEqual,
	MADQLExpressionOperatorAnd,
	MADQLExpressionOperatorOr,
	MADQLExpressionOperatorIsNull,
	MADQLExpressionOperatorIsNotNull,
	MADQLExpressionOperatorIn,
	MADQLExpressionOperatorNotIn,
	MADQLExpressionOperatorBetween,
	MADQLExpressionOperatorNotBetween,
	MADQLExpressionOperatorLike,
	MADQLExpressionOperatorNotLike,
	MADQLExpressionOperatorRemainder,
};

/// Binding annotations filled by MADQLBinder; all nil before binding.
typedef NS_ENUM(NSInteger, MADQLReferenceBindingKind) {
	MADQLReferenceBindingKindNone = 0,
	MADQLReferenceBindingKindInputField,
	MADQLReferenceBindingKindOutputKey,
};

@interface MADQLExpression : NSObject

@property (nonatomic) MADQLExpressionKind kind;
@property (strong, nonatomic, nullable) MADQLSpan *span;
@property (nonatomic) MADQLExpressionOperator operation;

/// Reference: a dotted path.  Its components are a field path (`alias.field` or
/// a fully qualified `source.table.field`), later bound to an input or output.
@property (strong, nonatomic, nullable) MADQLName *name;
/// Parameter: the bare name after the colon, without the colon.
@property (copy, nonatomic, nullable) NSString *parameterName;

/// Literal payloads.
@property (nonatomic) MADQLLiteralKind literalKind;
@property (copy, nonatomic, nullable) NSString *literalText;
@property (nonatomic) BOOL literalBoolean;

/// Unary, NOT, IS NULL and aggregate operand.
@property (strong, nonatomic, nullable) MADQLExpression *operand;
/// Binary, comparison, logical, LIKE and BETWEEN lower bound.
@property (strong, nonatomic, nullable) MADQLExpression *left;
/// Binary, comparison, logical, LIKE and BETWEEN upper bound.
@property (strong, nonatomic, nullable) MADQLExpression *right;
/// IN list, COALESCE arguments, and CASE WHEN/THEN pairs.
@property (copy, nonatomic) NSArray<MADQLExpression *> *arguments;
/// CASE ELSE result (the grammar requires ELSE).
@property (strong, nonatomic, nullable) MADQLExpression *elseExpression;

/// Aggregate payload.
@property (nonatomic) MADQLAggregateKind aggregateKind;
@property (nonatomic) BOOL aggregateDistinct;
@property (nonatomic) BOOL aggregateStar;

/// Scalar function payload (kind == MADQLExpressionKindFunction), with its
/// arguments stored in `arguments`.
@property (nonatomic) MADQLScalarFunctionKind scalarFunction;

/// CAST payload (kind == MADQLExpressionKindCast).
@property (nonatomic) MADQLParameterTypeKind castTypeKind;
@property (nonatomic) NSUInteger castPrecision;
@property (nonatomic) NSUInteger castScale;

/// Binding annotations (set by MADQLBinder on references and order keys).
@property (nonatomic) MADQLReferenceBindingKind referenceBindingKind;
/// The effective input alias the reference bound to (printed qualification).
@property (copy, nonatomic, nullable) NSString *boundInputAlias;
/// The field name within that input, or the child/output key.
@property (copy, nonatomic, nullable) NSString *boundFieldName;
/// The output key when the reference bound to an output alias (ORDER BY).
@property (copy, nonatomic, nullable) NSString *boundOutputKey;
/// The source-local node or local table owner for this resolved field.
@property (copy, nonatomic, nullable) NSString *boundOwnerNodeID;

@end

#pragma mark - Query structure

typedef NS_ENUM(NSInteger, MADQLJoinType) {
	MADQLJoinTypeInner = 0,
	MADQLJoinTypeLeft,
	MADQLJoinTypeRight,
	MADQLJoinTypeFull,
};

typedef NS_ENUM(NSInteger, MADQLOrderDirection) {
	MADQLOrderDirectionAscending = 0,
	MADQLOrderDirectionDescending,
};

typedef NS_ENUM(NSInteger, MADQLNullsPlacement) {
	MADQLNullsPlacementLast = 0,
	MADQLNullsPlacementFirst,
};

typedef NS_ENUM(NSInteger, MADQLSetOperationKind) {
	MADQLSetOperationNone = -1,
	MADQLSetOperationUnionAll = 0,
	MADQLSetOperationUnionDistinct = 1,
	MADQLSetOperationIntersect = 2,
	MADQLSetOperationExcept = 3,
};

typedef NS_ENUM(NSInteger, MADQLSelectItemKind) {
	MADQLSelectItemKindStar = 0,
	MADQLSelectItemKindQualifiedStar,
	MADQLSelectItemKindExpression,
};

@interface MADQLSelectItem : NSObject

@property (nonatomic) MADQLSelectItemKind kind;
/// For QualifiedStar only: the alias before `.*`.
@property (strong, nonatomic, nullable) MADQLIdentifier *starQualifier;
/// For Expression only.
@property (strong, nonatomic, nullable) MADQLExpression *expression;
/// Explicit or implicit output alias.  For `AS` vs bare the flag records which.
@property (strong, nonatomic, nullable) MADQLIdentifier *alias;
@property (nonatomic) BOOL aliasWasExplicitAS;
@property (strong, nonatomic, nullable) MADQLSpan *span;

@end

typedef NS_ENUM(NSInteger, MADQLRelationKind) {
	MADQLRelationKindTable = 0,
	MADQLRelationKindDerived,
	MADQLRelationKindJoin,
};

/// A FROM relation: a physical table path, a parenthesized query with an
/// alias, or a join tree node.  A join tree associates left unless parentheses
/// say otherwise; `explicitParentheses` preserves authored parentheses.
@interface MADQLRelation : NSObject

@property (nonatomic) MADQLRelationKind kind;
@property (strong, nonatomic, nullable) MADQLSpan *span;

/// Table relation.
@property (strong, nonatomic, nullable) MADQLName *path;
/// Effective alias token as written (nil when no alias was written).
@property (strong, nonatomic, nullable) MADQLIdentifier *alias;
/// YES when an alias token (with or without AS) was supplied.
@property (nonatomic) BOOL aliasWasExplicit;
/// Binding/printer annotation: the alias this input is known by.
@property (copy, nonatomic, nullable) NSString *effectiveAlias;

/// Derived relation.
@property (strong, nonatomic, nullable) MADQLSelectQuery *query;
/// For a derived relation the grammar requires an alias (AS optional).
@property (nonatomic) BOOL explicitParentheses;

/// Join relation.
@property (strong, nonatomic, nullable) MADQLRelation *left;
@property (strong, nonatomic, nullable) MADQLRelation *right;
@property (nonatomic) MADQLJoinType joinType;
@property (strong, nonatomic, nullable) MADQLExpression *onExpression;

@end

/// WHERE/GROUP BY/HAVING expressions and select items are owned by MADQLSelectQuery.
@interface MADQLOrderKey : NSObject

- (instancetype)init;
@property (strong, nonatomic, nullable) MADQLName *name;
@property (nonatomic) MADQLOrderDirection direction;
@property (nonatomic) MADQLNullsPlacement nullsPlacement;
/// YES when `NULLS FIRST`/`NULLS LAST` was written (canonical printing omits LAST).
@property (nonatomic) BOOL nullsWasExplicit;
@property (strong, nonatomic, nullable) MADQLSpan *span;

/// Binding annotations.
@property (nonatomic) MADQLReferenceBindingKind referenceBindingKind;
@property (copy, nonatomic, nullable) NSString *boundInputAlias;
@property (copy, nonatomic, nullable) NSString *boundFieldName;
@property (copy, nonatomic, nullable) NSString *boundOutputKey;
@property (copy, nonatomic, nullable) NSString *boundOwnerNodeID;

@end

@interface MADQLWithDefinition : NSObject

@property (strong, nonatomic) MADQLIdentifier *name;
@property (strong, nonatomic) MADQLSelectQuery *query;
@property (strong, nonatomic, nullable) MADQLSpan *span;

@end

@interface MADQLSelectQuery : NSObject

/// WITH definitions visible to this query, in written order.
@property (copy, nonatomic) NSArray<MADQLWithDefinition *> *withDefinitions;
@property (nonatomic) BOOL distinct;
@property (copy, nonatomic) NSArray<MADQLSelectItem *> *selectItems;
@property (strong, nonatomic, nullable) MADQLRelation *fromRelation;
@property (strong, nonatomic, nullable) MADQLExpression *whereExpression;
@property (copy, nonatomic) NSArray<MADQLExpression *> *groupByExpressions;
@property (strong, nonatomic, nullable) MADQLExpression *havingExpression;
/// REPORT GROUP BY is presentation metadata; validated and preserved by the
/// printer, never applied as relational grouping.
@property (copy, nonatomic) NSArray<MADQLOrderKey *> *reportGroupByKeys;
@property (copy, nonatomic) NSArray<MADQLOrderKey *> *orderByKeys;
@property (strong, nonatomic, nullable) MADQLSpan *span;

/// Binding annotation: stable logical node ID (`q0`, `q1`, ... in source order).
@property (copy, nonatomic, nullable) NSString *nodeID;

/// YES when this query is a set-operation node (left/right operands) or a
/// single-operand wrapper carrying query-level clauses around a parenthesized
/// query.  Plain SELECT queries leave this NO and use the fields above.
@property (nonatomic) BOOL isSetQuery;
/// The set operator (`None` for a single-operand wrapper).
@property (nonatomic) MADQLSetOperationKind setOperation;
@property (strong, nonatomic, nullable) MADQLSelectQuery *setLeft;
@property (strong, nonatomic, nullable) MADQLSelectQuery *setRight;

@end

@interface MADQLParameterDeclaration : NSObject

@property (strong, nonatomic) MADQLIdentifier *name;
@property (nonatomic) MADQLParameterTypeKind typeKind;
@property (nonatomic) NSUInteger precision;
@property (nonatomic) NSUInteger scale;
@property (nonatomic) BOOL nullable;
@property (strong, nonatomic, nullable) MADQLSpan *span;

@end

@interface MADQLStatement : NSObject

@property (copy, nonatomic) NSArray<MADQLParameterDeclaration *> *parameters;
@property (strong, nonatomic) MADQLSelectQuery *rootQuery;
@property (copy, nonatomic) NSString *sourceText;
@property (strong, nonatomic, nullable) MADQLSpan *span;

@end

@interface MADQLStatementParseResult : NSObject

@property (strong, nonatomic, nullable) MADQLStatement *statement;
@property (copy, nonatomic) NSArray<MADQLDiagnostic *> *diagnostics;
@property (readonly, nonatomic) BOOL succeeded;

@end

/// Parse one MADQL program.  Never throws; malformed input produces diagnostics
/// with zero-based end-exclusive UTF-8 byte spans and a nil statement.
FOUNDATION_EXPORT MADQLStatementParseResult *MADQLParseStatement(NSString *text);

/// The canonical text for a statement.  Bound annotations (effective aliases,
/// resolved field qualifications and output-key order resolution) are used when
/// present; unbound statements are resolved against their lexical scopes.
/// Re-parsing the canonical text preserves the normalized tree and printing it
/// again is byte-for-byte identical.
FOUNDATION_EXPORT NSString *MADQLCanonicalTextForStatement(MADQLStatement *statement);

/// Canonical spelling of one identifier: quote when it is reserved, is not a
/// bare identifier spelling, contains a dot, or was originally quoted.
FOUNDATION_EXPORT NSString *MADQLCanonicalIdentifier(NSString *text, BOOL wasQuoted);

/// YES when `text` is a reserved word of MADQL.
FOUNDATION_EXPORT BOOL MADQLIsReservedKeyword(NSString *text);

/// ASCII case-insensitive comparison helper for unquoted name matching.
FOUNDATION_EXPORT BOOL MADQLASCIIIdentifierEqual(NSString *left, NSString *right);

NS_ASSUME_NONNULL_END

#endif
