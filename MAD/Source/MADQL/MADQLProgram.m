//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLProgram.m
//  MAD
//
//  The MADQL 1 lexer and parser.  It is deliberately a single pass over the
//  UTF-8 bytes: spans are byte offsets, which is the contract every diagnostic
//  and every machine consumer sees.  Nothing here touches a source database.
//

#import "MADQLProgram.h"

NSString *MADQLStringForJoinKind(MADQLJoinKind kind) {
	switch (kind) {
		case MADQLJoinKindInner:	return @"INNER";
		case MADQLJoinKindLeft:		return @"LEFT";
		case MADQLJoinKindRight:	return @"RIGHT";
		case MADQLJoinKindFull:		return @"FULL";
	}
	return @"INNER";
}

NSString *MADQLStringForPredicateOperator(MADQLPredicateOperator op) {
	switch (op) {
		case MADQLPredicateOperatorEqual:			return @"=";
		case MADQLPredicateOperatorNotEqual:		return @"<>";
		case MADQLPredicateOperatorGreaterThan:		return @">";
		case MADQLPredicateOperatorGreaterOrEqual:	return @">=";
		case MADQLPredicateOperatorLessThan:		return @"<";
		case MADQLPredicateOperatorLessOrEqual:		return @"<=";
	}
	return @"=";
}

NSString *MADQLStringForAggregateFunction(MADQLAggregateFunction function) {
	switch (function) {
		case MADQLAggregateFunctionNone:	return @"";
		case MADQLAggregateFunctionCount:	return @"COUNT";
		case MADQLAggregateFunctionSum:		return @"SUM";
		case MADQLAggregateFunctionMin:		return @"MIN";
		case MADQLAggregateFunctionMax:		return @"MAX";
		case MADQLAggregateFunctionAverage:	return @"AVG";
	}
	return @"";
}

#pragma mark - Diagnostics

@implementation MADQLSpan

- (instancetype)initWithStartByte:(NSUInteger)startByte endByte:(NSUInteger)endByte {
	if (self = [super init]) {
		_startByte = startByte;
		_endByte = endByte;
	}
	return self;
}

+ (instancetype)spanWithStartByte:(NSUInteger)startByte endByte:(NSUInteger)endByte {
	return [[self alloc] initWithStartByte:startByte endByte:endByte];
}

+ (instancetype)unknownSpan {
	return [[self alloc] initWithStartByte:NSNotFound endByte:NSNotFound];
}

@end

@implementation MADQLDiagnostic

- (instancetype)initWithCode:(NSString *)code
					 message:(NSString *)message
			   messageId:(NSString *)messageId
					 span:(MADQLSpan *)span
				  arguments:(NSArray<NSString *> *)arguments {
	if (self = [super init]) {
		_code = [code copy];
		_message = [message copy];
		_messageId = [messageId copy];
		_span = span;
		_arguments = [arguments copy] ?: @[];
	}
	return self;
}

+ (NSArray<NSString *> *)diagnosticCodes {
	static NSArray<NSString *> *codes;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		codes = @[ @"E_SYNTAX", @"E_VERSION", @"E_DUPLICATE", @"E_REFERENCE",
				   @"E_FIELD", @"E_TYPE", @"E_CYCLE", @"E_ROOT", @"E_BINDING",
				   @"E_SOURCE", @"E_CREDENTIAL", @"E_UNREPRESENTABLE",
				   @"E_UNSUPPORTED", @"E_TIMEOUT", @"E_LIMIT", @"E_INPUT", @"E_OUTPUT", @"E_CANCELLED" ];
	});
	return codes;
}

@end

#pragma mark - Model objects

@implementation MADQLSourceDeclaration
- (instancetype)initWithSymbol:(NSString *)symbol span:(MADQLSpan *)span {
	if (self = [super init]) {
		_symbol = [symbol copy];
		_span = span;
	}
	return self;
}
@end

@implementation MADQLInput
- (instancetype)initWithName:(NSString *)name alias:(NSString *)alias span:(MADQLSpan *)span {
	if (self = [super init]) {
		_name = [name copy];
		_alias = [alias copy];
		_span = span;
	}
	return self;
}
@end

@implementation MADQLJoin
@end
@implementation MADQLPredicate
@end

@implementation MADQLOutput
- (NSString *)key {
	return self.explicitKey.length > 0 ? self.explicitKey : self.fieldName;
}
@end

@implementation MADQLOrdering
@end

@implementation MADQLQuery
- (BOOL)isComposing { return self.sourceSymbol.length == 0; }
- (BOOL)hasAggregates {
	for (MADQLOutput *output in self.outputs) {
		if (output.aggregate != MADQLAggregateFunctionNone) return YES;
	}
	return NO;
}
@end

@implementation MADQLProgram
@end

@implementation MADQLParseResult
- (BOOL)succeeded { return self.program != nil && self.diagnostics.count == 0; }
@end

#pragma mark - Lexer

typedef NS_ENUM(NSInteger, MADQLTokenKind) {
	MADQLTokenKindEnd = 0,
	MADQLTokenKindIdentifier,
	MADQLTokenKindQuotedIdentifier,
	MADQLTokenKindString,
	MADQLTokenKindNumber,
	MADQLTokenKindKeyword,
	MADQLTokenKindPunctuation,
	MADQLTokenKindInvalid,
};

@interface MADQLToken : NSObject
@property (nonatomic) MADQLTokenKind kind;
@property (nonatomic) NSUInteger start;
@property (nonatomic) NSUInteger end;
@property (nonatomic, copy) NSString *text;				// decoded identifier/string/number text
@property (nonatomic, copy) NSString *keyword;			// uppercase keyword, when kind is keyword
@property (nonatomic) unichar punctuation;				// ';' ',' '.' '*' '(' ')'
@property (nonatomic, copy) NSString *punctuationText;	// "<>", ">=", "<=", ">", "<", "="
@property (nonatomic, copy) NSString *error;
@end

@implementation MADQLToken
@end

static BOOL MADQLKeywordIsReserved(NSString *word) {
	static NSSet<NSString *> *reserved;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		reserved = [NSSet setWithArray:@[
			@"MADQL", @"SOURCE", @"QUERY", @"ON", @"AS", @"SELECT", @"FROM",
			@"INNER", @"LEFT", @"RIGHT", @"FULL", @"OUTER", @"JOIN", @"WHERE",
			@"AND", @"GROUP", @"BY", @"ORDER", @"ASC", @"DESC", @"ROOT",
			@"COUNT", @"SUM", @"MIN", @"MAX", @"AVG"
		]];
	});
	return [reserved containsObject: word];
}

/// Reads one token starting at `index`, skipping whitespace and line comments.
static MADQLToken *MADQLNextToken(const uint8_t *bytes, NSUInteger length, NSUInteger *index) {
	MADQLToken *token = [[MADQLToken alloc] init];
	token.start = token.end = *index;

	NSUInteger i = *index;
	for (;;) {
		while (i < length && (bytes[i] == ' ' || bytes[i] == '\t' || bytes[i] == '\r' || bytes[i] == '\n')) i++;
		if (i + 1 < length && bytes[i] == '-' && bytes[i + 1] == '-') {
			i += 2;
			while (i < length && bytes[i] != '\n' && bytes[i] != '\r') i++;
			continue;
		}
		break;
	}

	if (i >= length) {
		token.kind = MADQLTokenKindEnd;
		token.start = token.end = i;
		*index = i;
		return token;
	}

	uint8_t byte = bytes[i];
	token.start = i;

	if (byte == ';' || byte == ',' || byte == '.' || byte == '*' || byte == '(' || byte == ')') {
		token.kind = MADQLTokenKindPunctuation;
		token.punctuation = byte;
		token.end = i + 1;
		*index = i + 1;
		return token;
	}

	if (byte == '=') {
		token.kind = MADQLTokenKindPunctuation;
		token.punctuationText = @"=";
		token.end = i + 1;
		*index = i + 1;
		return token;
	}

	if (byte == '>' || byte == '<') {
		token.kind = MADQLTokenKindPunctuation;
		if (i + 1 < length && bytes[i + 1] == '=') {
			token.punctuationText = byte == '>' ? @">=" : @"<=";
			token.end = i + 2;
		} else if (byte == '<' && i + 1 < length && bytes[i + 1] == '>') {
			token.punctuationText = @"<>";
			token.end = i + 2;
		} else {
			token.punctuationText = byte == '>' ? @">" : @"<";
			token.end = i + 1;
		}
		*index = token.end;
		return token;
	}

	if (byte == '"') {
		NSUInteger j = i + 1;
		BOOL closed = NO;
		while (j < length) {
			if (bytes[j] == '"') {
				if (j + 1 < length && bytes[j + 1] == '"') { j += 2; continue; }
				closed = YES;
				break;
			}
			j++;
		}
		if (!closed) {
			token.kind = MADQLTokenKindInvalid;
			token.error = @"The quoted name is not closed.";
			token.end = length;
			*index = length;
			return token;
		}
		NSMutableData *data = [NSMutableData data];
		NSUInteger k = i + 1;
		while (k < j) {
			uint8_t b = bytes[k];
			if (b == '"' && k + 1 < j && bytes[k + 1] == '"') {
				[data appendBytes: &b length: 1];
				k += 2;
				continue;
			}
			[data appendBytes: &b length: 1];
			k++;
		}
		NSString *decoded = [[NSString alloc] initWithData: data encoding: NSUTF8StringEncoding];
		if (decoded == nil) {
			token.kind = MADQLTokenKindInvalid;
			token.error = @"The quoted name is not valid UTF-8.";
			token.end = j + 1;
			*index = j + 1;
			return token;
		}
		if (decoded.length == 0) {
			token.kind = MADQLTokenKindInvalid;
			token.error = @"A quoted name may not be empty.";
			token.end = j + 1;
			*index = j + 1;
			return token;
		}
		if ([decoded rangeOfString: @"\0"].location != NSNotFound ||
			[decoded rangeOfCharacterFromSet: [NSCharacterSet characterSetWithCharactersInString: @"\r\n"]].location != NSNotFound) {
			token.kind = MADQLTokenKindInvalid;
			token.error = @"A quoted name may not contain NUL, CR or LF.";
			token.end = j + 1;
			*index = j + 1;
			return token;
		}
		token.kind = MADQLTokenKindQuotedIdentifier;
		token.text = decoded;
		token.end = j + 1;
		*index = j + 1;
		return token;
	}

	if (byte == '\'') {
		NSUInteger j = i + 1;
		BOOL closed = NO;
		while (j < length) {
			if (bytes[j] == '\'') {
				if (j + 1 < length && bytes[j + 1] == '\'') { j += 2; continue; }
				closed = YES;
				break;
			}
			j++;
		}
		if (!closed) {
			token.kind = MADQLTokenKindInvalid;
			token.error = @"The string literal is not closed.";
			token.end = length;
			*index = length;
			return token;
		}
		NSMutableData *data = [NSMutableData data];
		NSUInteger k = i + 1;
		while (k < j) {
			uint8_t b = bytes[k];
			if (b == 0) {
				token.kind = MADQLTokenKindInvalid;
				token.error = @"A string literal may not contain NUL.";
				token.end = j + 1;
				*index = j + 1;
				return token;
			}
			if (b == '\'' && k + 1 < j && bytes[k + 1] == '\'') {
				[data appendBytes: &b length: 1];
				k += 2;
				continue;
			}
			[data appendBytes: &b length: 1];
			k++;
		}
		NSString *decoded = [[NSString alloc] initWithData: data encoding: NSUTF8StringEncoding];
		if (decoded == nil) {
			token.kind = MADQLTokenKindInvalid;
			token.error = @"The string literal is not valid UTF-8.";
			token.end = j + 1;
			*index = j + 1;
			return token;
		}
		token.kind = MADQLTokenKindString;
		token.text = decoded;
		token.end = j + 1;
		*index = j + 1;
		return token;
	}

	BOOL negative = NO;
	if (byte == '-' && i + 1 < length && bytes[i + 1] >= '0' && bytes[i + 1] <= '9') {
		negative = YES;
		i++;
		byte = bytes[i];
	}

	if (byte >= '0' && byte <= '9') {
		NSUInteger j = i;
		while (j < length && bytes[j] >= '0' && bytes[j] <= '9') j++;
		NSString *digits = [[NSString alloc] initWithBytes: bytes + i length: j - i encoding: NSASCIIStringEncoding];
		if (digits.length > 1 && [digits hasPrefix: @"0"]) {
			token.kind = MADQLTokenKindInvalid;
			token.error = @"A number may not have a leading zero.";
			token.end = j;
			*index = j;
			return token;
		}
		token.kind = MADQLTokenKindNumber;
		token.text = negative ? [@"-" stringByAppendingString: digits] : digits;
		token.end = j;
		token.start = negative ? i - 1 : i;
		*index = j;
		return token;
	}

	BOOL identifierStart = (byte >= 'A' && byte <= 'Z') || (byte >= 'a' && byte <= 'z') || byte == '_';
	if (identifierStart) {
		NSUInteger j = i;
		while (j < length) {
			uint8_t b = bytes[j];
			BOOL ok = (b >= 'A' && b <= 'Z') || (b >= 'a' && b <= 'z') || (b >= '0' && b <= '9') || b == '_';
			if (!ok) break;
			j++;
		}
		NSString *word = [[NSString alloc] initWithBytes: bytes + i length: j - i encoding: NSASCIIStringEncoding];
		NSString *upper = word.uppercaseString;
		token.end = j;
		*index = j;
		if (MADQLKeywordIsReserved(upper)) {
			token.kind = MADQLTokenKindKeyword;
			token.keyword = upper;
			token.text = word;
		} else {
			token.kind = MADQLTokenKindIdentifier;
			token.text = word;
		}
		return token;
	}

	token.kind = MADQLTokenKindInvalid;
	token.error = [NSString stringWithFormat: @"Unexpected character at byte %lu.", (unsigned long)i];
	token.end = i + 1;
	*index = i + 1;
	return token;
}

#pragma mark - Parser

@interface MADQLParserState : NSObject {
@public
	NSUInteger _index;
}
@property (nonatomic, strong) NSData *bytes;
@property (nonatomic) NSUInteger index;
@property (nonatomic, strong) MADQLToken *token;
@property (nonatomic, strong) NSMutableArray<MADQLDiagnostic *> *diagnostics;
@property (nonatomic) BOOL failed;
@end

@implementation MADQLParserState
@end

static void MADQLAdvance(MADQLParserState *state) {
	const uint8_t *raw = state.bytes.bytes;
	state.token = MADQLNextToken(raw, state.bytes.length, &state->_index);
	state.index = state->_index;
}

static BOOL MADQLFail(MADQLParserState *state, NSString *code, NSString *message, MADQLSpan *span, NSArray *arguments) {
	if (state.failed) return NO;
	state.failed = YES;
	MADQLSpan *useSpan = span ?: [MADQLSpan spanWithStartByte: state.token.start endByte: state.token.end];
	MADQLDiagnostic *diagnostic =
		[[MADQLDiagnostic alloc] initWithCode: code
									 message: message
								   messageId: [@"madql." stringByAppendingString: [code.lowercaseString stringByReplacingOccurrencesOfString: @"e_" withString: @""]]
									 span: useSpan
								  arguments: arguments];
	[state.diagnostics addObject: diagnostic];
	return NO;
}

static MADQLSpan *MADQLSpanForToken(MADQLToken *token) {
	return [MADQLSpan spanWithStartByte: token.start endByte: token.end];
}

static BOOL MADQLIsPunctuation(MADQLToken *token, unichar punctuation) {
	return token.kind == MADQLTokenKindPunctuation && token.punctuation == punctuation;
}

static BOOL MADQLIsKeyword(MADQLToken *token, NSString *keyword) {
	return token.kind == MADQLTokenKindKeyword && [token.keyword isEqualToString: keyword];
}

static BOOL MADQLIsTextPunctuation(MADQLToken *token, NSString *text) {
	return token.kind == MADQLTokenKindPunctuation && [token.punctuationText isEqualToString: text];
}

static NSString *MADQLReadName(MADQLParserState *state) {
	if (state.token.kind == MADQLTokenKindIdentifier || state.token.kind == MADQLTokenKindQuotedIdentifier) {
		NSString *name = state.token.text;
		MADQLAdvance(state);
		return name;
	}
	MADQLFail(state, @"E_SYNTAX", @"Expected a name.", MADQLSpanForToken(state.token), nil);
	return nil;
}

static BOOL MADQLExpectPunctuation(MADQLParserState *state, unichar punctuation, NSString *what) {
	if (!MADQLIsPunctuation(state.token, punctuation)) {
		return MADQLFail(state, @"E_SYNTAX",
						 [NSString stringWithFormat: @"Expected %@.", what],
						 MADQLSpanForToken(state.token), nil);
	}
	MADQLAdvance(state);
	return YES;
}

@interface MADQLFieldReference : NSObject
@property (nonatomic, copy) NSString *alias;
@property (nonatomic, copy) NSString *field;
@property (nonatomic, strong) MADQLSpan *span;
@end
@implementation MADQLFieldReference
@end

/// Reads `alias.field`.
static MADQLFieldReference *MADQLReadField(MADQLParserState *state) {
	NSUInteger start = state.token.start;
	NSString *left = MADQLReadName(state);
	if (left == nil || state.failed) return nil;
	if (!MADQLExpectPunctuation(state, '.', @"'.' followed by a field name")) return nil;
	NSString *right = MADQLReadName(state);
	if (right == nil || state.failed) return nil;
	MADQLFieldReference *reference = [[MADQLFieldReference alloc] init];
	reference.alias = left;
	reference.field = right;
	reference.span = [MADQLSpan spanWithStartByte: start endByte: state.token.start];
	return reference;
}

static NSDictionary<NSString *, NSNumber *> *MADQLAggregateKeywords(void) {
	static NSDictionary<NSString *, NSNumber *> *map;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		map = @{ @"COUNT": @(MADQLAggregateFunctionCount),
				 @"SUM": @(MADQLAggregateFunctionSum),
				 @"MIN": @(MADQLAggregateFunctionMin),
				 @"MAX": @(MADQLAggregateFunctionMax),
				 @"AVG": @(MADQLAggregateFunctionAverage) };
	});
	return map;
}

static MADQLQuery *MADQLParseQuery(MADQLParserState *state) {
	MADQLQuery *query = [[MADQLQuery alloc] init];
	query.span = MADQLSpanForToken(state.token);
	query.symbol = MADQLReadName(state);
	if (query.symbol == nil) return nil;

	if (MADQLIsKeyword(state.token, @"ON")) {
		MADQLAdvance(state);
		query.sourceSymbol = MADQLReadName(state);
		if (query.sourceSymbol == nil) return nil;
	}

	if (!MADQLIsKeyword(state.token, @"AS")) {
		MADQLFail(state, @"E_SYNTAX", @"Expected AS after the query symbol.", MADQLSpanForToken(state.token), nil);
		return nil;
	}
	MADQLAdvance(state);

	if (!MADQLIsKeyword(state.token, @"SELECT")) {
		MADQLFail(state, @"E_SYNTAX", @"Expected SELECT.", MADQLSpanForToken(state.token), nil);
		return nil;
	}
	MADQLAdvance(state);

	// A `SELECT *` is deliberately unsupported: the target profile's output
	// order would depend on metadata the program does not declare.
	if (MADQLIsPunctuation(state.token, '*')) {
		MADQLFail(state, @"E_UNSUPPORTED",
				  @"SELECT * is not supported; list each output as alias.field AS key.",
				  MADQLSpanForToken(state.token), nil);
		return nil;
	}

	NSMutableArray<MADQLOutput *> *outputs = [NSMutableArray array];
	NSDictionary<NSString *, NSNumber *> *aggregates = MADQLAggregateKeywords();
	do {
		MADQLOutput *output = [[MADQLOutput alloc] init];
		output.span = MADQLSpanForToken(state.token);

		if (state.token.kind == MADQLTokenKindKeyword && aggregates[state.token.keyword] != nil) {
			output.aggregate = (MADQLAggregateFunction)aggregates[state.token.keyword].integerValue;
			MADQLAdvance(state);
			if (!MADQLExpectPunctuation(state, '(', @"'(' after the aggregate function")) return nil;
			if (output.aggregate == MADQLAggregateFunctionCount && MADQLIsPunctuation(state.token, '*')) {
				output.aggregateStar = YES;
				MADQLAdvance(state);
			} else {
				MADQLFieldReference *reference = MADQLReadField(state);
				if (reference == nil) return nil;
				output.inputAlias = reference.alias;
				output.fieldName = reference.field;
			}
			if (!MADQLExpectPunctuation(state, ')', @"')' after the aggregate argument")) return nil;
		} else {
			MADQLFieldReference *reference = MADQLReadField(state);
			if (reference == nil) return nil;
			output.inputAlias = reference.alias;
			output.fieldName = reference.field;
		}

		if (MADQLIsKeyword(state.token, @"AS")) {
			MADQLAdvance(state);
			output.explicitKey = MADQLReadName(state);
			if (output.explicitKey == nil) return nil;
		}
		[outputs addObject: output];
		if (!MADQLIsPunctuation(state.token, ',')) break;
		MADQLAdvance(state);
	} while (!state.failed);
	if (state.failed) return nil;
	if (outputs.count == 0) {
		MADQLFail(state, @"E_SYNTAX", @"A query needs at least one output.", MADQLSpanForToken(state.token), nil);
		return nil;
	}
	query.outputs = outputs;

	if (!MADQLIsKeyword(state.token, @"FROM")) {
		MADQLFail(state, @"E_SYNTAX", @"Expected FROM.", MADQLSpanForToken(state.token), nil);
		return nil;
	}
	MADQLAdvance(state);

	NSString *firstName = MADQLReadName(state);
	if (firstName == nil) return nil;
	NSString *firstAlias = firstName;
	if (MADQLIsKeyword(state.token, @"AS")) {
		MADQLAdvance(state);
		firstAlias = MADQLReadName(state);
		if (firstAlias == nil) return nil;
	}
	MADQLInput *firstInput = [[MADQLInput alloc] initWithName: firstName alias: firstAlias span: query.span];
	NSMutableArray<MADQLInput *> *inputs = [NSMutableArray arrayWithObject: firstInput];

	NSMutableArray<MADQLJoin *> *joins = [NSMutableArray array];
	for (;;) {
		MADQLJoinKind kind;
		if (MADQLIsKeyword(state.token, @"INNER")) {
			kind = MADQLJoinKindInner; MADQLAdvance(state);
		} else if (MADQLIsKeyword(state.token, @"LEFT")) {
			kind = MADQLJoinKindLeft; MADQLAdvance(state);
		} else if (MADQLIsKeyword(state.token, @"RIGHT")) {
			kind = MADQLJoinKindRight; MADQLAdvance(state);
		} else if (MADQLIsKeyword(state.token, @"FULL")) {
			kind = MADQLJoinKindFull; MADQLAdvance(state);
		} else {
			break;
		}
		if (MADQLIsKeyword(state.token, @"OUTER")) MADQLAdvance(state);
		if (!MADQLIsKeyword(state.token, @"JOIN")) {
			MADQLFail(state, @"E_SYNTAX", @"Expected JOIN.", MADQLSpanForToken(state.token), nil);
			return nil;
		}
		MADQLAdvance(state);
		NSString *name = MADQLReadName(state);
		if (name == nil) return nil;
		NSString *alias = name;
		if (MADQLIsKeyword(state.token, @"AS")) {
			MADQLAdvance(state);
			alias = MADQLReadName(state);
			if (alias == nil) return nil;
		}
		MADQLInput *input = [[MADQLInput alloc] initWithName: name alias: alias span: query.span];
		[inputs addObject: input];
		if (!MADQLIsKeyword(state.token, @"ON")) {
			MADQLFail(state, @"E_SYNTAX", @"Expected ON after the joined input.", MADQLSpanForToken(state.token), nil);
			return nil;
		}
		MADQLAdvance(state);
		MADQLJoin *join = [[MADQLJoin alloc] init];
		join.kind = kind;
		join.input = input;
		join.span = MADQLSpanForToken(state.token);
		MADQLFieldReference *joinLeft = MADQLReadField(state);
		if (joinLeft == nil) return nil;
		join.leftAlias = joinLeft.alias;
		join.leftField = joinLeft.field;
		if (!MADQLIsTextPunctuation(state.token, @"=")) {
			MADQLFail(state, @"E_SYNTAX", @"A join needs one equality: left = right.", MADQLSpanForToken(state.token), nil);
			return nil;
		}
		MADQLAdvance(state);
		MADQLFieldReference *joinRight = MADQLReadField(state);
		if (joinRight == nil) return nil;
		join.rightAlias = joinRight.alias;
		join.rightField = joinRight.field;
		[joins addObject: join];
	}
	query.inputs = inputs;
	query.joins = joins;

	NSMutableArray<MADQLPredicate *> *predicates = [NSMutableArray array];
	if (MADQLIsKeyword(state.token, @"WHERE")) {
		MADQLAdvance(state);
		do {
			MADQLPredicate *predicate = [[MADQLPredicate alloc] init];
			predicate.span = MADQLSpanForToken(state.token);
			MADQLFieldReference *predicateLeft = MADQLReadField(state);
			if (predicateLeft == nil) return nil;
			predicate.leftAlias = predicateLeft.alias;
			predicate.leftField = predicateLeft.field;
			NSString *op = nil;
			if (MADQLIsTextPunctuation(state.token, @"=")) op = @"=";
			else if (MADQLIsTextPunctuation(state.token, @"<>")) op = @"<>";
			else if (MADQLIsTextPunctuation(state.token, @">")) op = @">";
			else if (MADQLIsTextPunctuation(state.token, @">=")) op = @">=";
			else if (MADQLIsTextPunctuation(state.token, @"<")) op = @"<";
			else if (MADQLIsTextPunctuation(state.token, @"<=")) op = @"<=";
			if (op == nil) {
				MADQLFail(state, @"E_SYNTAX", @"Expected a comparison operator.", MADQLSpanForToken(state.token), nil);
				return nil;
			}
			if ([op isEqualToString: @"="]) predicate.predicateOperator = MADQLPredicateOperatorEqual;
			else if ([op isEqualToString: @"<>"]) predicate.predicateOperator = MADQLPredicateOperatorNotEqual;
			else if ([op isEqualToString: @">"]) predicate.predicateOperator = MADQLPredicateOperatorGreaterThan;
			else if ([op isEqualToString: @">="]) predicate.predicateOperator = MADQLPredicateOperatorGreaterOrEqual;
			else if ([op isEqualToString: @"<"]) predicate.predicateOperator = MADQLPredicateOperatorLessThan;
			else predicate.predicateOperator = MADQLPredicateOperatorLessOrEqual;
			MADQLAdvance(state);

			if (state.token.kind == MADQLTokenKindString || state.token.kind == MADQLTokenKindNumber) {
				predicate.literalValue = state.token.text;
				MADQLAdvance(state);
			} else {
				MADQLFieldReference *predicateRight = MADQLReadField(state);
				if (predicateRight == nil) return nil;
				predicate.rightAlias = predicateRight.alias;
				predicate.rightField = predicateRight.field;
			}
			[predicates addObject: predicate];
			if (!MADQLIsKeyword(state.token, @"AND")) break;
			MADQLAdvance(state);
		} while (!state.failed);
		if (state.failed) return nil;
	}
	query.predicates = predicates;

	NSMutableArray<NSString *> *groups = [NSMutableArray array];
	if (MADQLIsKeyword(state.token, @"GROUP")) {
		MADQLAdvance(state);
		if (!MADQLIsKeyword(state.token, @"BY")) {
			MADQLFail(state, @"E_SYNTAX", @"Expected BY after GROUP.", MADQLSpanForToken(state.token), nil);
			return nil;
		}
		MADQLAdvance(state);
		do {
			MADQLFieldReference *reference = MADQLReadField(state);
			if (reference == nil) return nil;
			[groups addObject: [NSString stringWithFormat: @"%@.%@", reference.alias, reference.field]];
			if (!MADQLIsPunctuation(state.token, ',')) break;
			MADQLAdvance(state);
		} while (!state.failed);
		if (state.failed) return nil;
	}
	query.groupBy = groups;

	NSMutableArray<MADQLOrdering *> *orderings = [NSMutableArray array];
	if (MADQLIsKeyword(state.token, @"ORDER")) {
		MADQLAdvance(state);
		if (!MADQLIsKeyword(state.token, @"BY")) {
			MADQLFail(state, @"E_SYNTAX", @"Expected BY after ORDER.", MADQLSpanForToken(state.token), nil);
			return nil;
		}
		MADQLAdvance(state);
		do {
			MADQLOrdering *ordering = [[MADQLOrdering alloc] init];
			ordering.span = MADQLSpanForToken(state.token);
			ordering.ascending = YES;
			MADQLFieldReference *reference = MADQLReadField(state);
			if (reference == nil) return nil;
			ordering.inputAlias = reference.alias;
			ordering.fieldName = reference.field;
			if (MADQLIsKeyword(state.token, @"ASC")) {
				ordering.ascending = YES;
				MADQLAdvance(state);
			} else if (MADQLIsKeyword(state.token, @"DESC")) {
				ordering.ascending = NO;
				MADQLAdvance(state);
			}
			[orderings addObject: ordering];
			if (!MADQLIsPunctuation(state.token, ',')) break;
			MADQLAdvance(state);
		} while (!state.failed);
		if (state.failed) return nil;
	}
	query.orderings = orderings;

	if (!MADQLExpectPunctuation(state, ';', @"';' after the query")) return nil;
	return query;
}

MADQLParseResult *MADQLParseProgram(NSString *text) {
	MADQLParseResult *result = [[MADQLParseResult alloc] init];
	MADQLParserState *state = [[MADQLParserState alloc] init];
	state.bytes = [text dataUsingEncoding: NSUTF8StringEncoding];
	state.diagnostics = [NSMutableArray array];

	if (state.bytes == nil) {
		[state.diagnostics addObject:
			[[MADQLDiagnostic alloc] initWithCode: @"E_SYNTAX"
										  message: NSLocalizedString(@"The program is not valid UTF-8.", @"MADQL diagnostic when the program bytes are not UTF-8.")
										messageId: @"madql.syntax"
											 span: [MADQLSpan unknownSpan]
										arguments: @[]]];
		result.diagnostics = state.diagnostics;
		return result;
	}

	const uint8_t *raw = state.bytes.bytes;
	NSUInteger length = state.bytes.length;
	if (length >= 3 && raw[0] == 0xEF && raw[1] == 0xBB && raw[2] == 0xBF) {
		[state.diagnostics addObject:
			[[MADQLDiagnostic alloc] initWithCode: @"E_SYNTAX"
										  message: NSLocalizedString(@"A program must not begin with a byte-order mark.", @"MADQL diagnostic when the program begins with a UTF-8 BOM.")
										messageId: @"madql.syntax"
											 span: [MADQLSpan spanWithStartByte: 0 endByte: 3]
										arguments: @[]]];
		result.diagnostics = state.diagnostics;
		return result;
	}

	state.index = 0;
	MADQLAdvance(state);

	if (!MADQLIsKeyword(state.token, @"MADQL")) {
		MADQLFail(state, @"E_SYNTAX", @"A program must begin with MADQL 1;.", MADQLSpanForToken(state.token), nil);
		result.diagnostics = state.diagnostics;
		return result;
	}
	MADQLAdvance(state);

	if (state.token.kind != MADQLTokenKindNumber) {
		MADQLFail(state, @"E_VERSION", @"Expected a MADQL version number.", MADQLSpanForToken(state.token), nil);
		result.diagnostics = state.diagnostics;
		return result;
	}
	NSString *versionText = state.token.text;
	MADQLSpan *versionSpan = MADQLSpanForToken(state.token);
	MADQLAdvance(state);
	if (![versionText isEqualToString: @"1"]) {
		MADQLSpan *span = versionSpan;
		[state.diagnostics addObject:
			[[MADQLDiagnostic alloc] initWithCode: @"E_VERSION"
										  message: [NSString stringWithFormat: @"MADQL version %@ is not supported; this build reads version 1.", versionText]
										messageId: @"madql.version"
											 span: span
										arguments: @[ versionText ]]];
		result.diagnostics = state.diagnostics;
		return result;
	}
	if (!MADQLExpectPunctuation(state, ';', @"';' after the version")) {
		result.diagnostics = state.diagnostics;
		return result;
	}

	NSMutableArray<MADQLSourceDeclaration *> *sources = [NSMutableArray array];
	while (MADQLIsKeyword(state.token, @"SOURCE")) {
		MADQLSpan *span = MADQLSpanForToken(state.token);
		MADQLAdvance(state);
		NSString *symbol = MADQLReadName(state);
		if (symbol == nil) {
			result.diagnostics = state.diagnostics;
			return result;
		}
		[sources addObject: [[MADQLSourceDeclaration alloc] initWithSymbol: symbol span: span]];
		if (!MADQLExpectPunctuation(state, ';', @"';' after the source")) {
			result.diagnostics = state.diagnostics;
			return result;
		}
	}

	NSMutableArray<MADQLQuery *> *queries = [NSMutableArray array];
	while (MADQLIsKeyword(state.token, @"QUERY")) {
		MADQLAdvance(state);
		MADQLQuery *query = MADQLParseQuery(state);
		if (query == nil) {
			result.diagnostics = state.diagnostics;
			return result;
		}
		[queries addObject: query];
	}

	if (queries.count == 0) {
		MADQLFail(state, @"E_SYNTAX", @"A program needs at least one QUERY.", MADQLSpanForToken(state.token), nil);
		result.diagnostics = state.diagnostics;
		return result;
	}

	if (!MADQLIsKeyword(state.token, @"ROOT")) {
		MADQLFail(state, @"E_SYNTAX", @"Expected ROOT after the queries.", MADQLSpanForToken(state.token), nil);
		result.diagnostics = state.diagnostics;
		return result;
	}
	MADQLAdvance(state);
	NSString *root = MADQLReadName(state);
	if (root == nil) {
		result.diagnostics = state.diagnostics;
		return result;
	}
	if (!MADQLExpectPunctuation(state, ';', @"';' after ROOT")) {
		result.diagnostics = state.diagnostics;
		return result;
	}
	if (state.token.kind != MADQLTokenKindEnd) {
		MADQLFail(state, @"E_SYNTAX", @"Unexpected text after ROOT.", MADQLSpanForToken(state.token), nil);
		result.diagnostics = state.diagnostics;
		return result;
	}

	if (state.failed) {
		result.diagnostics = state.diagnostics;
		return result;
	}

	MADQLProgram *program = [[MADQLProgram alloc] init];
	program.version = 1;
	program.sources = sources;
	program.queries = queries;
	program.rootSymbol = root;
	program.sourceText = text;
	result.program = program;
	result.diagnostics = state.diagnostics;
	return result;
}

BOOL MADQLValidateBindingsDictionary(NSDictionary *dictionary, NSError **error) {
	if (![dictionary isKindOfClass: [NSDictionary class]]) {
		if (error) *error = [NSError errorWithDomain: @"MADQL" code: 1 userInfo: @{
			NSLocalizedDescriptionKey: NSLocalizedString(@"A bindings file must contain a JSON object.", @"Error when the bindings root is not a JSON object.") }];
		return NO;
	}
	static NSSet<NSString *> *drivers;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		drivers = [NSSet setWithArray: @[ @"sqlite3", @"mysql", @"postgres", @"sqlserver",
										   @"Sqlite 3", @"MySQL", @"PostgreSQL", @"TDS" ]];
	});
	for (id key in dictionary) {
		if (![key isKindOfClass: [NSString class]] || [key length] == 0) {
			if (error) *error = [NSError errorWithDomain: @"MADQL" code: 2 userInfo: @{
				NSLocalizedDescriptionKey: NSLocalizedString(@"A source name must be a non-empty string.", @"Error when a bindings key is not a usable source name.") }];
			return NO;
		}
		id value = dictionary[key];
		if (![value isKindOfClass: [NSDictionary class]]) {
			if (error) *error = [NSError errorWithDomain: @"MADQL" code: 3 userInfo: @{
				NSLocalizedDescriptionKey: [NSString stringWithFormat: @"The source '%@' must be an object.", key] }];
			return NO;
		}
		NSDictionary *descriptor = value;
		static NSSet<NSString *> *allowed;
		static dispatch_once_t onceAllowed;
		dispatch_once(&onceAllowed, ^{
			allowed = [NSSet setWithArray: @[ @"driver", @"host", @"port", @"database",
											  @"instance", @"file", @"server", @"transport", @"transportMode",
											  @"serverName", @"trust", @"trustPolicy", @"ca", @"caFile" ]];
		});
		for (id field in descriptor) {
			if (![allowed containsObject: field]) {
				if (error) *error = [NSError errorWithDomain: @"MADQL" code: 4 userInfo: @{
					NSLocalizedDescriptionKey: [NSString stringWithFormat: @"The source '%@' has an unknown field '%@'.", key, field] }];
				return NO;
			}
		}
		id transportValue = descriptor[@"transport"] ?: descriptor[@"transportMode"];
		if (transportValue != nil) {
			static NSSet<NSString *> *modes;
			static dispatch_once_t onceModes;
			dispatch_once(&onceModes, ^{
				modes = [NSSet setWithArray: @[ @"verify-full", @"verify-ca", @"require",
												 @"prefer", @"allow", @"disable", @"plaintext" ]];
			});
			if (![transportValue isKindOfClass: [NSString class]] ||
				![modes containsObject: [transportValue lowercaseString]]) {
				if (error) *error = [NSError errorWithDomain: @"MADQL" code: 11 userInfo: @{
					NSLocalizedDescriptionKey: [NSString stringWithFormat: @"The source '%@' has an invalid transport mode.", key] }];
				return NO;
			}
		}
		for (NSString *field in @[ @"serverName", @"trust", @"trustPolicy", @"ca", @"caFile" ]) {
			id value = descriptor[field];
			if (value != nil && ![value isKindOfClass: [NSString class]]) {
				if (error) *error = [NSError errorWithDomain: @"MADQL" code: 12 userInfo: @{
					NSLocalizedDescriptionKey: [NSString stringWithFormat: @"The source '%@' has an invalid %@ value.", key, field] }];
				return NO;
			}
		}
		NSString *driver = descriptor[@"driver"];
		if (![driver isKindOfClass: [NSString class]] || ![drivers containsObject: driver]) {
			if (error) *error = [NSError errorWithDomain: @"MADQL" code: 5 userInfo: @{
				NSLocalizedDescriptionKey: [NSString stringWithFormat: @"The source '%@' needs a supported driver.", key] }];
			return NO;
		}
		NSString *canonical = driver.lowercaseString;
		BOOL sqlite = [canonical isEqualToString: @"sqlite3"] || [canonical isEqualToString: @"sqlite 3"];
		NSString *file = descriptor[@"file"];
		NSString *host = descriptor[@"host"];
		NSString *database = descriptor[@"database"];
		if (sqlite) {
			if (![file isKindOfClass: [NSString class]] || [file length] == 0) {
				if (error) *error = [NSError errorWithDomain: @"MADQL" code: 6 userInfo: @{
					NSLocalizedDescriptionKey: [NSString stringWithFormat: @"The SQLite source '%@' needs a file.", key] }];
				return NO;
			}
			id sqliteTransport = descriptor[@"transport"] ?: descriptor[@"transportMode"];
			if (sqliteTransport != nil && ![[sqliteTransport lowercaseString] isEqualToString: @"plaintext"]) {
				if (error) *error = [NSError errorWithDomain: @"MADQL" code: 13 userInfo: @{
					NSLocalizedDescriptionKey: [NSString stringWithFormat: @"The SQLite source '%@' cannot use a network transport.", key] }];
				return NO;
			}
			if (host != nil || database != nil || descriptor[@"port"] != nil) {
				if (error) *error = [NSError errorWithDomain: @"MADQL" code: 7 userInfo: @{
					NSLocalizedDescriptionKey: [NSString stringWithFormat: @"The SQLite source '%@' uses file, not host, port or database.", key] }];
				return NO;
			}
		} else {
			if (file != nil) {
				if (error) *error = [NSError errorWithDomain: @"MADQL" code: 8 userInfo: @{
					NSLocalizedDescriptionKey: [NSString stringWithFormat: @"The server source '%@' does not take a file.", key] }];
				return NO;
			}
			if (![host isKindOfClass: [NSString class]] || [host length] == 0 ||
				![database isKindOfClass: [NSString class]] || [database length] == 0) {
				if (error) *error = [NSError errorWithDomain: @"MADQL" code: 9 userInfo: @{
					NSLocalizedDescriptionKey: [NSString stringWithFormat: @"The source '%@' needs host and database.", key] }];
				return NO;
			}
			id port = descriptor[@"port"];
			if (port != nil) {
				const char *numberType = [port isKindOfClass: [NSNumber class]] ? [port objCType] : NULL;
				BOOL boolean = numberType != NULL && (numberType[0] == 'c' || numberType[0] == 'B');
				if (![port isKindOfClass: [NSNumber class]] || boolean ||
					[port integerValue] < 1 || [port integerValue] > 65535 ||
					([port doubleValue] != [port integerValue])) {
					if (error) *error = [NSError errorWithDomain: @"MADQL" code: 10 userInfo: @{
						NSLocalizedDescriptionKey: [NSString stringWithFormat: @"The source '%@' has an invalid port.", key] }];
					return NO;
				}
			}
		}
	}
	return YES;
}
