//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLProgram.h
//  MAD
//
//  The MADQL 1 program model, the closed diagnostic vocabulary, and the parser
//  entry point.  See docs/developers/madql-spec.md and the Stage 1 architecture
//  record.  The parser performs no I/O: it turns UTF-8 text into this model and
//  diagnostics.  Binding, checking and execution are separate stages.
//

#ifndef MAD_MADQLProgram_h
#define MAD_MADQLProgram_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, MADQLJoinKind) {
	MADQLJoinKindInner = 0,
	MADQLJoinKindLeft,
	MADQLJoinKindRight,
	MADQLJoinKindFull,
};

typedef NS_ENUM(NSInteger, MADQLPredicateOperator) {
	MADQLPredicateOperatorEqual = 0,
	MADQLPredicateOperatorNotEqual,
	MADQLPredicateOperatorGreaterThan,
	MADQLPredicateOperatorGreaterOrEqual,
	MADQLPredicateOperatorLessThan,
	MADQLPredicateOperatorLessOrEqual,
};

typedef NS_ENUM(NSInteger, MADQLAggregateFunction) {
	MADQLAggregateFunctionNone = 0,
	MADQLAggregateFunctionCount,
	MADQLAggregateFunctionSum,
	MADQLAggregateFunctionMin,
	MADQLAggregateFunctionMax,
	MADQLAggregateFunctionAverage,
};

FOUNDATION_EXPORT NSString *MADQLStringForJoinKind(MADQLJoinKind kind);
FOUNDATION_EXPORT NSString *MADQLStringForPredicateOperator(MADQLPredicateOperator op);
FOUNDATION_EXPORT NSString *MADQLStringForAggregateFunction(MADQLAggregateFunction function);

#pragma mark - Diagnostics

/// A byte range in the program's UTF-8 text, zero-based, end-exclusive.
@interface MADQLSpan : NSObject

- (instancetype)initWithStartByte:(NSUInteger)startByte endByte:(NSUInteger)endByte NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@property (readonly, nonatomic) NSUInteger startByte;
@property (readonly, nonatomic) NSUInteger endByte;

+ (instancetype)spanWithStartByte:(NSUInteger)startByte endByte:(NSUInteger)endByte;
+ (instancetype)unknownSpan;

@end

/// One machine-readable diagnostic.  `code` is closed for the contract version;
/// `message` is invariant English for machines, while the CLI localizes its own
/// human presentation from `messageId` and `arguments`.
@interface MADQLDiagnostic : NSObject

- (instancetype)initWithCode:(NSString *)code
					 message:(NSString *)message
			   messageId:(nullable NSString *)messageId
					 span:(nullable MADQLSpan *)span
				  arguments:(nullable NSArray<NSString *> *)arguments NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@property (readonly, copy, nonatomic) NSString *code;
@property (readonly, copy, nonatomic) NSString *message;
@property (readonly, copy, nonatomic, nullable) NSString *messageId;
@property (readonly, strong, nonatomic, nullable) MADQLSpan *span;
@property (readonly, copy, nonatomic) NSArray<NSString *> *arguments;

@property (copy, nonatomic, nullable) NSString *querySymbol;

/// Structured diagnostic fields for the Stage 3 MADQL surface.  Each is
/// optional so existing diagnostics and envelopes remain valid when absent.
@property (copy, nonatomic, nullable) NSString *reason;
@property (copy, nonatomic, nullable) NSString *phase;
@property (copy, nonatomic, nullable) NSString *severity;
@property (copy, nonatomic, nullable) NSString *nodePath;
@property (copy, nonatomic, nullable) NSString *identifier;
@property (strong, nonatomic, nullable) MADQLSpan *relatedSpan;

/// The closed code vocabulary.
@property (class, readonly, copy, nonatomic) NSArray<NSString *> *diagnosticCodes;

@end

#pragma mark - Program model

@interface MADQLSourceDeclaration : NSObject
@property (copy, nonatomic) NSString *symbol;
@property (strong, nonatomic, nullable) MADQLSpan *span;
- (instancetype)initWithSymbol:(NSString *)symbol span:(nullable MADQLSpan *)span;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

/// One input of a query: a physical table (leaf) or a query symbol (composing).
@interface MADQLInput : NSObject
@property (copy, nonatomic) NSString *name;
@property (copy, nonatomic) NSString *alias;
@property (strong, nonatomic, nullable) MADQLSpan *span;
- (instancetype)initWithName:(NSString *)name alias:(NSString *)alias span:(nullable MADQLSpan *)span;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;
@end

@interface MADQLJoin : NSObject
@property (nonatomic) MADQLJoinKind kind;
@property (strong, nonatomic) MADQLInput *input;
@property (copy, nonatomic) NSString *leftAlias;
@property (copy, nonatomic) NSString *leftField;
@property (copy, nonatomic) NSString *rightAlias;
@property (copy, nonatomic) NSString *rightField;
@property (strong, nonatomic, nullable) MADQLSpan *span;
@end

@interface MADQLPredicate : NSObject
@property (copy, nonatomic) NSString *leftAlias;
@property (copy, nonatomic) NSString *leftField;
@property (nonatomic) MADQLPredicateOperator predicateOperator;
/// Exactly one of the two is meaningful: a field operand, or a literal.
@property (copy, nonatomic, nullable) NSString *rightAlias;
@property (copy, nonatomic, nullable) NSString *rightField;
@property (copy, nonatomic, nullable) NSString *literalValue;
@property (strong, nonatomic, nullable) MADQLSpan *span;
@end

@interface MADQLOutput : NSObject
@property (copy, nonatomic) NSString *inputAlias;
@property (copy, nonatomic) NSString *fieldName;
/// Explicit `AS name`, or nil to use the field name.
@property (copy, nonatomic, nullable) NSString *explicitKey;
@property (nonatomic) MADQLAggregateFunction aggregate;
/// YES for COUNT(*) only.
@property (nonatomic) BOOL aggregateStar;
@property (strong, nonatomic, nullable) MADQLSpan *span;

/// The key the program exposes: the explicit key, else the field name.
@property (readonly, copy, nonatomic) NSString *key;
@end

@interface MADQLOrdering : NSObject
@property (copy, nonatomic) NSString *inputAlias;
@property (copy, nonatomic) NSString *fieldName;
@property (nonatomic) BOOL ascending;
@property (strong, nonatomic, nullable) MADQLSpan *span;
@end

@interface MADQLQuery : NSObject
@property (copy, nonatomic) NSString *symbol;
/// The declared source for a leaf query; nil for a composing query.
@property (copy, nonatomic, nullable) NSString *sourceSymbol;
@property (copy, nonatomic) NSArray<MADQLInput *> *inputs;
@property (copy, nonatomic) NSArray<MADQLJoin *> *joins;
@property (copy, nonatomic) NSArray<MADQLPredicate *> *predicates;
@property (copy, nonatomic) NSArray<MADQLOutput *> *outputs;
@property (copy, nonatomic) NSArray<MADQLOrdering *> *orderings;
/// `GROUP BY` operands as `alias.field` strings, in written order.
@property (copy, nonatomic) NSArray<NSString *> *groupBy;
@property (strong, nonatomic, nullable) MADQLSpan *span;

@property (readonly, nonatomic) BOOL isComposing;
@property (readonly, nonatomic) BOOL hasAggregates;
@end

@interface MADQLProgram : NSObject
@property (nonatomic) NSInteger version;
@property (copy, nonatomic) NSArray<MADQLSourceDeclaration *> *sources;
@property (copy, nonatomic) NSArray<MADQLQuery *> *queries;
@property (copy, nonatomic) NSString *rootSymbol;
@property (copy, nonatomic) NSString *sourceText;
@end

@interface MADQLParseResult : NSObject
@property (strong, nonatomic, nullable) MADQLProgram *program;
@property (copy, nonatomic) NSArray<MADQLDiagnostic *> *diagnostics;
@property (readonly, nonatomic) BOOL succeeded;
@end

/// Parse `text` as a MADQL 1 program.  Never throws; malformed input produces
/// diagnostics and a nil program.  Spans index the UTF-8 byte sequence.
FOUNDATION_EXPORT MADQLParseResult *MADQLParseProgram(NSString *text);

/// Parse a bindings file's JSON object into a source-name -> descriptor map.
/// The descriptor is an NSDictionary with the portable fields; validation
/// (unknown fields, ports, driver tokens) is the CLI's binding resolution.
FOUNDATION_EXPORT BOOL MADQLValidateBindingsDictionary(NSDictionary *dictionary,
													   NSError * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END

#endif
