//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLStatement.m
//  MAD
//
//  MADQL candidate 2 lexer, recursive-descent parser, AST storage and
//  canonical text printer.  All offsets are UTF-8 byte offsets.
//

#import "MADQLStatement.h"
#import <string.h>

static const NSUInteger MADQLMaximumNestingDepth = 128;

#pragma mark - Keywords and identifiers

static const char * const MADQLReservedKeywordTable[] = {
	"PARAMETER", "INTEGER", "DECIMAL", "TEXT", "BOOLEAN", "DATE", "TIME",
	"TIMESTAMP", "TIMESTAMPTZ", "NULL", "WITH", "AS", "SELECT", "DISTINCT",
	"FROM", "JOIN", "INNER", "LEFT", "OUTER", "RIGHT", "FULL", "ON",
	"WHERE", "GROUP", "BY", "HAVING", "REPORT", "ORDER", "ASC", "DESC",
	"NULLS", "FIRST", "LAST", "OR", "AND", "NOT", "IS", "IN", "BETWEEN",
	"LIKE", "TRUE", "FALSE", "WHEN", "THEN", "ELSE", "END", "CASE",
	"COALESCE", "COUNT", "SUM", "MIN", "MAX", "AVG"
};

static BOOL MADQLWordMatchesASCIIKeyword(NSString *text, const char *keyword) {
	NSUInteger length = strlen(keyword);
	if (text.length != length) return NO;
	for (NSUInteger index = 0; index < length; index++) {
		unichar character = [text characterAtIndex: index];
		if (character > 0x7F) return NO;
		if (character >= 'a' && character <= 'z') character = (unichar)(character - ('a' - 'A'));
		if (character != (unichar)(unsigned char)keyword[index]) return NO;
	}
	return YES;
}

BOOL MADQLIsReservedKeyword(NSString *text) {
	if (text.length == 0) return NO;
	NSUInteger count = sizeof(MADQLReservedKeywordTable) / sizeof(MADQLReservedKeywordTable[0]);
	for (NSUInteger index = 0; index < count; index++) {
		if (MADQLWordMatchesASCIIKeyword(text, MADQLReservedKeywordTable[index])) return YES;
	}
	return NO;
}

BOOL MADQLASCIIIdentifierEqual(NSString *left, NSString *right) {
	if (left == right) return YES;
	if (left == nil || right == nil) return NO;
	NSUInteger length = left.length;
	if (length != right.length) return NO;
	for (NSUInteger index = 0; index < length; index++) {
		unichar a = [left characterAtIndex: index];
		unichar b = [right characterAtIndex: index];
		if (a >= 'a' && a <= 'z') a = (unichar)(a - ('a' - 'A'));
		if (b >= 'a' && b <= 'z') b = (unichar)(b - ('a' - 'A'));
		if (a != b) return NO;
	}
	return YES;
}

static BOOL MADQLIsBareIdentifierText(NSString *text) {
	if (text.length == 0) return NO;
	for (NSUInteger index = 0; index < text.length; index++) {
		unichar character = [text characterAtIndex: index];
		BOOL isLetter = (character >= 'A' && character <= 'Z') || (character >= 'a' && character <= 'z') || character == '_';
		BOOL isDigit = character >= '0' && character <= '9';
		if (index == 0) {
			if (!isLetter) return NO;
		} else if (!isLetter && !isDigit) {
			return NO;
		}
	}
	return YES;
}

NSString *MADQLCanonicalIdentifier(NSString *text, BOOL wasQuoted) {
	if (text == nil) text = @"";
	BOOL mustQuote = wasQuoted || MADQLIsReservedKeyword(text) || !MADQLIsBareIdentifierText(text) ||
		[text rangeOfString: @"."].location != NSNotFound;
	if (!mustQuote) return [text copy];
	NSMutableString *escaped = [text mutableCopy];
	[escaped replaceOccurrencesOfString: @"\""
							 withString: @"\"\""
								options: 0
								  range: NSMakeRange(0, escaped.length)];
	return [NSString stringWithFormat: @"\"%@\"", escaped];
}

static NSString *MADQLCanonicalKeywordForWordBytes(const uint8_t *bytes, NSUInteger length) {
	NSUInteger count = sizeof(MADQLReservedKeywordTable) / sizeof(MADQLReservedKeywordTable[0]);
	for (NSUInteger index = 0; index < count; index++) {
		const char *keyword = MADQLReservedKeywordTable[index];
		NSUInteger keywordLength = strlen(keyword);
		if (keywordLength != length) continue;
		BOOL matches = YES;
		for (NSUInteger offset = 0; offset < length; offset++) {
			uint8_t byte = bytes[offset];
			if (byte >= 'a' && byte <= 'z') byte = (uint8_t)(byte - ('a' - 'A'));
			if (byte != (uint8_t)keyword[offset]) {
				matches = NO;
				break;
			}
		}
		if (matches) return [NSString stringWithUTF8String: keyword];
	}
	return nil;
}

#pragma mark - Diagnostics

static NSString *MADQLDiagnosticMessageIdentifier(NSString *code) {
	if ([code isEqualToString: @"E_SYNTAX"]) return @"madql.syntax";
	if ([code isEqualToString: @"E_VERSION"]) return @"madql.version";
	if ([code isEqualToString: @"E_LIMIT"]) return @"madql.limit";
	if ([code isEqualToString: @"E_UNSUPPORTED"]) return @"madql.unsupported";
	return [@"madql." stringByAppendingString: code.lowercaseString];
}

static MADQLSpan *MADQLMakeSpan(NSUInteger startByte, NSUInteger endByte) {
	return [MADQLSpan spanWithStartByte: startByte endByte: endByte];
}

static MADQLDiagnostic *MADQLMakeDiagnostic(NSString *code, NSString *reason, NSString *message,
											MADQLSpan *span, NSArray<NSString *> *arguments) {
	MADQLDiagnostic *diagnostic =
		[[MADQLDiagnostic alloc] initWithCode: code
									  message: message
									messageId: MADQLDiagnosticMessageIdentifier(code)
										 span: span
								  arguments: arguments ?: @[]];
	diagnostic.reason = reason;
	diagnostic.phase = @"parse";
	diagnostic.severity = @"error";
	diagnostic.querySymbol = nil;
	return diagnostic;
}

static MADQLDiagnostic *MADQLSyntaxDiagnostic(NSString *message, MADQLSpan *span) {
	return MADQLMakeDiagnostic(@"E_SYNTAX", @"expected_token", message, span, @[]);
}

#pragma mark - AST implementations

@implementation MADQLSyntaxToken

- (instancetype)init {
	if (self = [super init]) {
		_kind = MADQLSyntaxTokenKindEnd;
		_text = @"";
		_line = 1;
		_column = 1;
	}
	return self;
}

@end

@implementation MADQLIdentifier

- (instancetype)initWithText:(NSString *)text quoted:(BOOL)quoted span:(MADQLSpan *)span {
	if (self = [super init]) {
		_text = [text copy];
		_quoted = quoted;
		_span = span;
	}
	return self;
}

@end

@implementation MADQLName

- (instancetype)initWithComponents:(NSArray<MADQLIdentifier *> *)components span:(MADQLSpan *)span {
	if (self = [super init]) {
		_components = [components copy] ?: @[];
		_span = span;
	}
	return self;
}

- (NSString *)displayText {
	NSMutableString *text = [NSMutableString string];
	BOOL first = YES;
	for (MADQLIdentifier *component in self.components) {
		if (!first) [text appendString: @"."];
		first = NO;
		if (component.quoted) {
			NSMutableString *escaped = [component.text mutableCopy];
			[escaped replaceOccurrencesOfString: @"\""
									 withString: @"\"\""
										options: 0
										  range: NSMakeRange(0, escaped.length)];
			[text appendFormat: @"\"%@\"", escaped];
		} else {
			[text appendString: component.text ?: @""];
		}
	}
	return [text copy];
}

- (NSUInteger)componentCount {
	return self.components.count;
}

@end

@implementation MADQLExpression

- (instancetype)init {
	if (self = [super init]) {
		_kind = MADQLExpressionKindReference;
		_operation = MADQLExpressionOperatorNone;
		_literalKind = MADQLLiteralKindNull;
		_aggregateKind = MADQLAggregateKindCount;
		_referenceBindingKind = MADQLReferenceBindingKindNone;
		_arguments = @[];
	}
	return self;
}

@end

@implementation MADQLSelectItem

- (instancetype)init {
	if (self = [super init]) {
		_kind = MADQLSelectItemKindStar;
	}
	return self;
}

@end

@implementation MADQLRelation

- (instancetype)init {
	if (self = [super init]) {
		_kind = MADQLRelationKindTable;
		_joinType = MADQLJoinTypeInner;
	}
	return self;
}

@end

@implementation MADQLOrderKey

- (instancetype)init {
	if (self = [super init]) {
		_direction = MADQLOrderDirectionAscending;
		_nullsPlacement = MADQLNullsPlacementLast;
		_referenceBindingKind = MADQLReferenceBindingKindNone;
	}
	return self;
}

@end

@implementation MADQLWithDefinition
@end

@implementation MADQLSelectQuery

- (instancetype)init {
	if (self = [super init]) {
		_withDefinitions = @[];
		_selectItems = @[];
		_groupByExpressions = @[];
		_reportGroupByKeys = @[];
		_orderByKeys = @[];
	}
	return self;
}

@end

@implementation MADQLParameterDeclaration

- (instancetype)init {
	if (self = [super init]) {
		_typeKind = MADQLParameterTypeKindInteger;
	}
	return self;
}

@end

@implementation MADQLStatement

- (instancetype)init {
	if (self = [super init]) {
		_parameters = @[];
		_sourceText = @"";
	}
	return self;
}

@end

@implementation MADQLStatementParseResult

- (instancetype)init {
	if (self = [super init]) {
		_diagnostics = @[];
	}
	return self;
}

- (BOOL)succeeded {
	return self.statement != nil && self.diagnostics.count == 0;
}

@end

#pragma mark - UTF-8 lexer

typedef struct {
	const uint8_t *bytes;
	NSUInteger length;
	NSUInteger pos;
	NSUInteger line;
	NSUInteger column;
} MADQLLexCursor;

static BOOL MADQLDecodeUTF8Scalar(const uint8_t *bytes, NSUInteger length, NSUInteger offset,
								  uint32_t *outScalar, NSUInteger *outWidth) {
	if (offset >= length) return NO;
	uint8_t first = bytes[offset];
	if (first < 0x80) {
		if (outScalar) *outScalar = first;
		if (outWidth) *outWidth = 1;
		return YES;
	}
	uint32_t scalar = 0;
	NSUInteger width = 0;
	if (first >= 0xC2 && first <= 0xDF) {
		if (offset + 1 >= length) return NO;
		uint8_t b1 = bytes[offset + 1];
		if (b1 < 0x80 || b1 > 0xBF) return NO;
		scalar = ((uint32_t)(first & 0x1F) << 6) | (uint32_t)(b1 & 0x3F);
		width = 2;
	} else if (first >= 0xE0 && first <= 0xEF) {
		if (offset + 2 >= length) return NO;
		uint8_t b1 = bytes[offset + 1];
		uint8_t b2 = bytes[offset + 2];
		if (b2 < 0x80 || b2 > 0xBF) return NO;
		if (first == 0xE0) {
			if (b1 < 0xA0 || b1 > 0xBF) return NO;
		} else if (first == 0xED) {
			if (b1 < 0x80 || b1 > 0x9F) return NO;
		} else {
			if (b1 < 0x80 || b1 > 0xBF) return NO;
		}
		scalar = ((uint32_t)(first & 0x0F) << 12) | ((uint32_t)(b1 & 0x3F) << 6) | (uint32_t)(b2 & 0x3F);
		width = 3;
	} else if (first >= 0xF0 && first <= 0xF4) {
		if (offset + 3 >= length) return NO;
		uint8_t b1 = bytes[offset + 1];
		uint8_t b2 = bytes[offset + 2];
		uint8_t b3 = bytes[offset + 3];
		if (b2 < 0x80 || b2 > 0xBF || b3 < 0x80 || b3 > 0xBF) return NO;
		if (first == 0xF0) {
			if (b1 < 0x90 || b1 > 0xBF) return NO;
		} else if (first == 0xF4) {
			if (b1 < 0x80 || b1 > 0x8F) return NO;
		} else {
			if (b1 < 0x80 || b1 > 0xBF) return NO;
		}
		scalar = ((uint32_t)(first & 0x07) << 18) | ((uint32_t)(b1 & 0x3F) << 12) |
			((uint32_t)(b2 & 0x3F) << 6) | (uint32_t)(b3 & 0x3F);
		width = 4;
	} else {
		return NO;
	}
	if (outScalar) *outScalar = scalar;
	if (outWidth) *outWidth = width;
	return YES;
}

static BOOL MADQLLexAdvance(MADQLLexCursor *cursor) {
	if (cursor->pos >= cursor->length) return NO;
	uint8_t byte = cursor->bytes[cursor->pos];
	if (byte == 0) return NO;
	if (byte == '\r') {
		if (cursor->pos + 1 < cursor->length && cursor->bytes[cursor->pos + 1] == '\n') {
			cursor->pos += 2;
		} else {
			cursor->pos += 1;
		}
		cursor->line += 1;
		cursor->column = 1;
		return YES;
	}
	if (byte == '\n') {
		cursor->pos += 1;
		cursor->line += 1;
		cursor->column = 1;
		return YES;
	}
	if (byte < 0x80) {
		cursor->pos += 1;
		cursor->column += 1;
		return YES;
	}
	uint32_t scalar = 0;
	NSUInteger width = 0;
	if (!MADQLDecodeUTF8Scalar(cursor->bytes, cursor->length, cursor->pos, &scalar, &width)) return NO;
	cursor->pos += width;
	cursor->column += 1;
	return YES;
}

static BOOL MADQLIsIdentifierStart(uint8_t byte) {
	return (byte >= 'A' && byte <= 'Z') || (byte >= 'a' && byte <= 'z') || byte == '_';
}

static BOOL MADQLIsIdentifierContinuation(uint8_t byte) {
	return MADQLIsIdentifierStart(byte) || (byte >= '0' && byte <= '9');
}

static BOOL MADQLIsASCIIDigit(uint8_t byte) {
	return byte >= '0' && byte <= '9';
}

static MADQLSyntaxToken *MADQLMakeInvalidToken(NSUInteger startByte, NSUInteger endByte,
											   NSUInteger line, NSUInteger column,
											   NSString *error, BOOL quoted) {
	MADQLSyntaxToken *token = [[MADQLSyntaxToken alloc] init];
	token.kind = MADQLSyntaxTokenKindInvalid;
	token.startByte = startByte;
	token.endByte = endByte;
	token.line = line;
	token.column = column;
	token.quoted = quoted;
	token.error = error;
	return token;
}

static NSArray<MADQLSyntaxToken *> *MADQLTokenizeBytes(const uint8_t *bytes, NSUInteger length,
													   NSArray<MADQLDiagnostic *> * _Nullable * _Nullable diagnostics) {
	NSMutableArray<MADQLSyntaxToken *> *tokens = [NSMutableArray array];
	NSMutableArray<MADQLDiagnostic *> *diagnosticsArray = [NSMutableArray array];
	MADQLLexCursor cursor = { bytes, length, 0, 1, 1 };
	BOOL failed = NO;

	if (length >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
		MADQLSyntaxToken *token = MADQLMakeInvalidToken(0, 3, 1, 1,
			@"A program must not begin with a byte-order mark.", NO);
		[tokens addObject: token];
		[diagnosticsArray addObject: MADQLSyntaxDiagnostic(token.error, MADQLMakeSpan(0, 3))];
		if (diagnostics) *diagnostics = [diagnosticsArray copy];
		return [tokens copy];
	}

	while (!failed) {
		// Skip whitespace and comments.
		for (;;) {
			while (cursor.pos < length &&
				   (bytes[cursor.pos] == ' ' || bytes[cursor.pos] == '\t' ||
					bytes[cursor.pos] == '\r' || bytes[cursor.pos] == '\n')) {
				if (!MADQLLexAdvance(&cursor)) {
					NSUInteger start = cursor.pos;
					MADQLSyntaxToken *token = MADQLMakeInvalidToken(start, start + 1, cursor.line, cursor.column,
						@"Invalid UTF-8 byte sequence.", NO);
					[tokens addObject: token];
					[diagnosticsArray addObject: MADQLSyntaxDiagnostic(token.error, MADQLMakeSpan(start, start + 1))];
					failed = YES;
					break;
				}
			}
			if (failed) break;
			if (cursor.pos >= length) break;

			if (bytes[cursor.pos] == '-' && cursor.pos + 1 < length && bytes[cursor.pos + 1] == '-') {
				cursor.pos += 2;
				cursor.column += 2;
				while (cursor.pos < length && bytes[cursor.pos] != '\r' && bytes[cursor.pos] != '\n') {
					if (bytes[cursor.pos] == 0) {
						NSUInteger start = cursor.pos;
						NSString *message = @"NUL bytes are not allowed.";
						MADQLSyntaxToken *token = MADQLMakeInvalidToken(start, start + 1, cursor.line, cursor.column, message, NO);
						[tokens addObject: token];
						[diagnosticsArray addObject: MADQLSyntaxDiagnostic(message, MADQLMakeSpan(start, start + 1))];
						failed = YES;
						break;
					}
					if (!MADQLLexAdvance(&cursor)) {
						NSUInteger start = cursor.pos;
						NSString *message = @"Invalid UTF-8 byte sequence.";
						MADQLSyntaxToken *token = MADQLMakeInvalidToken(start, start + 1, cursor.line, cursor.column, message, NO);
						[tokens addObject: token];
						[diagnosticsArray addObject: MADQLSyntaxDiagnostic(message, MADQLMakeSpan(start, start + 1))];
						failed = YES;
						break;
					}
				}
				if (failed) break;
				continue;
			}

			if (bytes[cursor.pos] == '/' && cursor.pos + 1 < length && bytes[cursor.pos + 1] == '*') {
				NSUInteger commentStart = cursor.pos;
				NSUInteger commentLine = cursor.line;
				NSUInteger commentColumn = cursor.column;
				cursor.pos += 2;
				cursor.column += 2;
				BOOL closed = NO;
				while (cursor.pos < length) {
					if (bytes[cursor.pos] == 0) {
						NSUInteger start = cursor.pos;
						NSString *message = @"NUL bytes are not allowed.";
						MADQLSyntaxToken *token = MADQLMakeInvalidToken(start, start + 1, cursor.line, cursor.column, message, NO);
						[tokens addObject: token];
						[diagnosticsArray addObject: MADQLSyntaxDiagnostic(message, MADQLMakeSpan(start, start + 1))];
						failed = YES;
						break;
					}
					if (cursor.pos + 1 < length && bytes[cursor.pos] == '*' && bytes[cursor.pos + 1] == '/') {
						cursor.pos += 2;
						cursor.column += 2;
						closed = YES;
						break;
					}
					if (!MADQLLexAdvance(&cursor)) {
						NSUInteger start = cursor.pos;
						NSString *message = @"Invalid UTF-8 byte sequence.";
						MADQLSyntaxToken *token = MADQLMakeInvalidToken(start, start + 1, cursor.line, cursor.column, message, NO);
						[tokens addObject: token];
						[diagnosticsArray addObject: MADQLSyntaxDiagnostic(message, MADQLMakeSpan(start, start + 1))];
						failed = YES;
						break;
					}
				}
				if (failed) break;
				if (!closed) {
					NSString *message = @"The /* comment is not closed.";
					MADQLSyntaxToken *token = MADQLMakeInvalidToken(commentStart, length, commentLine, commentColumn, message, NO);
					[tokens addObject: token];
					[diagnosticsArray addObject: MADQLSyntaxDiagnostic(message, MADQLMakeSpan(commentStart, length))];
					failed = YES;
					break;
				}
				continue;
			}
			break;
		}
		if (failed) break;

		if (cursor.pos >= length) {
			MADQLSyntaxToken *endToken = [[MADQLSyntaxToken alloc] init];
			endToken.kind = MADQLSyntaxTokenKindEnd;
			endToken.startByte = length;
			endToken.endByte = length;
			endToken.text = @"";
			endToken.line = cursor.line;
			endToken.column = cursor.column;
			[tokens addObject: endToken];
			break;
		}

		NSUInteger start = cursor.pos;
		NSUInteger startLine = cursor.line;
		NSUInteger startColumn = cursor.column;
		uint8_t byte = bytes[cursor.pos];
		MADQLSyntaxToken *token = [[MADQLSyntaxToken alloc] init];
		token.startByte = start;
		token.line = startLine;
		token.column = startColumn;
		token.text = @"";

		if (byte == '(' || byte == ')' || byte == ';' || byte == ',' || byte == '.' ||
			byte == '+' || byte == '-' || byte == '*' || byte == '/' || byte == '%' || byte == '=') {
			MADQLSyntaxTokenKind kind;
			NSString *text;
			switch (byte) {
				case '(': kind = MADQLSyntaxTokenKindLeftParen; text = @"("; break;
				case ')': kind = MADQLSyntaxTokenKindRightParen; text = @")"; break;
				case ';': kind = MADQLSyntaxTokenKindSemicolon; text = @";"; break;
				case ',': kind = MADQLSyntaxTokenKindComma; text = @","; break;
				case '.': kind = MADQLSyntaxTokenKindDot; text = @"."; break;
				case '+': kind = MADQLSyntaxTokenKindPlus; text = @"+"; break;
				case '-': kind = MADQLSyntaxTokenKindMinus; text = @"-"; break;
				case '*': kind = MADQLSyntaxTokenKindStar; text = @"*"; break;
				case '/': kind = MADQLSyntaxTokenKindSlash; text = @"/"; break;
				case '%': kind = MADQLSyntaxTokenKindPercent; text = @"%"; break;
				default: kind = MADQLSyntaxTokenKindEqual; text = @"="; break;
			}
			MADQLLexAdvance(&cursor);
			token.kind = kind;
			token.text = text;
			token.endByte = cursor.pos;
			[tokens addObject: token];
			continue;
		}

		if (byte == '<' || byte == '>' || byte == '!') {
			uint8_t next = (cursor.pos + 1 < length) ? bytes[cursor.pos + 1] : 0;
			MADQLSyntaxTokenKind kind;
			NSString *text;
			if (byte == '<') {
				if (next == '=') { kind = MADQLSyntaxTokenKindLessThanOrEqual; text = @"<="; MADQLLexAdvance(&cursor); MADQLLexAdvance(&cursor); }
				else if (next == '>') { kind = MADQLSyntaxTokenKindNotEqual; text = @"<>"; MADQLLexAdvance(&cursor); MADQLLexAdvance(&cursor); }
				else { kind = MADQLSyntaxTokenKindLessThan; text = @"<"; MADQLLexAdvance(&cursor); }
			} else if (byte == '>') {
				if (next == '=') { kind = MADQLSyntaxTokenKindGreaterThanOrEqual; text = @">="; MADQLLexAdvance(&cursor); MADQLLexAdvance(&cursor); }
				else { kind = MADQLSyntaxTokenKindGreaterThan; text = @">"; MADQLLexAdvance(&cursor); }
			} else {
				if (next == '=') { kind = MADQLSyntaxTokenKindNotEqual; text = @"!="; MADQLLexAdvance(&cursor); MADQLLexAdvance(&cursor); }
				else {
					NSString *message = @"Unexpected character '!'.";
					token = MADQLMakeInvalidToken(start, start + 1, startLine, startColumn, message, NO);
					[tokens addObject: token];
					[diagnosticsArray addObject: MADQLSyntaxDiagnostic(message, MADQLMakeSpan(start, start + 1))];
					failed = YES;
					break;
				}
			}
			token.kind = kind;
			token.text = text;
			token.endByte = cursor.pos;
			[tokens addObject: token];
			continue;
		}

		if (byte == '"') {
			MADQLLexAdvance(&cursor);
			NSMutableData *content = [NSMutableData data];
			BOOL closed = NO;
			while (cursor.pos < length) {
				uint8_t current = bytes[cursor.pos];
				if (current == 0) {
					NSUInteger bad = cursor.pos;
					NSString *message = @"NUL bytes are not allowed.";
					MADQLSyntaxToken *invalid = MADQLMakeInvalidToken(bad, bad + 1, cursor.line, cursor.column, message, YES);
					[tokens addObject: invalid];
					[diagnosticsArray addObject: MADQLSyntaxDiagnostic(message, MADQLMakeSpan(bad, bad + 1))];
					failed = YES;
					break;
				}
				if (current == '"') {
					if (cursor.pos + 1 < length && bytes[cursor.pos + 1] == '"') {
						uint8_t quote = '"';
						[content appendBytes: &quote length: 1];
						MADQLLexAdvance(&cursor);
						MADQLLexAdvance(&cursor);
						continue;
					}
					MADQLLexAdvance(&cursor);
					closed = YES;
					break;
				}
				NSUInteger old = cursor.pos;
				if (!MADQLLexAdvance(&cursor)) {
					NSUInteger bad = cursor.pos;
					NSString *message = @"Invalid UTF-8 byte sequence.";
					MADQLSyntaxToken *invalid = MADQLMakeInvalidToken(bad, bad + 1, cursor.line, cursor.column, message, YES);
					[tokens addObject: invalid];
					[diagnosticsArray addObject: MADQLSyntaxDiagnostic(message, MADQLMakeSpan(bad, bad + 1))];
					failed = YES;
					break;
				}
				[content appendBytes: bytes + old length: cursor.pos - old];
			}
			if (failed) break;
			if (!closed) {
				NSString *message = @"The quoted name is not closed.";
				MADQLSyntaxToken *invalid = MADQLMakeInvalidToken(start, length, startLine, startColumn, message, YES);
				[tokens addObject: invalid];
				[diagnosticsArray addObject: MADQLSyntaxDiagnostic(message, MADQLMakeSpan(start, length))];
				failed = YES;
				break;
			}
			if (content.length == 0) {
				NSString *message = @"A quoted name may not be empty.";
				MADQLSyntaxToken *invalid = MADQLMakeInvalidToken(start, cursor.pos, startLine, startColumn, message, YES);
				[tokens addObject: invalid];
				[diagnosticsArray addObject: MADQLSyntaxDiagnostic(message, MADQLMakeSpan(start, cursor.pos))];
				failed = YES;
				break;
			}
			NSString *decoded = [[NSString alloc] initWithData: content encoding: NSUTF8StringEncoding];
			if (decoded == nil) {
				NSString *message = @"Invalid UTF-8 byte sequence.";
				MADQLSyntaxToken *invalid = MADQLMakeInvalidToken(start, cursor.pos, startLine, startColumn, message, YES);
				[tokens addObject: invalid];
				[diagnosticsArray addObject: MADQLSyntaxDiagnostic(message, MADQLMakeSpan(start, cursor.pos))];
				failed = YES;
				break;
			}
			token.kind = MADQLSyntaxTokenKindIdentifier;
			token.endByte = cursor.pos;
			token.text = decoded;
			token.quoted = YES;
			[tokens addObject: token];
			continue;
		}

		if (byte == '\'') {
			MADQLLexAdvance(&cursor);
			NSMutableData *content = [NSMutableData data];
			BOOL closed = NO;
			while (cursor.pos < length) {
				uint8_t current = bytes[cursor.pos];
				if (current == 0) {
					NSUInteger bad = cursor.pos;
					NSString *message = @"NUL bytes are not allowed.";
					MADQLSyntaxToken *invalid = MADQLMakeInvalidToken(bad, bad + 1, cursor.line, cursor.column, message, YES);
					[tokens addObject: invalid];
					[diagnosticsArray addObject: MADQLSyntaxDiagnostic(message, MADQLMakeSpan(bad, bad + 1))];
					failed = YES;
					break;
				}
				if (current == '\'') {
					if (cursor.pos + 1 < length && bytes[cursor.pos + 1] == '\'') {
						uint8_t quote = '\'';
						[content appendBytes: &quote length: 1];
						MADQLLexAdvance(&cursor);
						MADQLLexAdvance(&cursor);
						continue;
					}
					MADQLLexAdvance(&cursor);
					closed = YES;
					break;
				}
				NSUInteger old = cursor.pos;
				if (!MADQLLexAdvance(&cursor)) {
					NSUInteger bad = cursor.pos;
					NSString *message = @"Invalid UTF-8 byte sequence.";
					MADQLSyntaxToken *invalid = MADQLMakeInvalidToken(bad, bad + 1, cursor.line, cursor.column, message, YES);
					[tokens addObject: invalid];
					[diagnosticsArray addObject: MADQLSyntaxDiagnostic(message, MADQLMakeSpan(bad, bad + 1))];
					failed = YES;
					break;
				}
				[content appendBytes: bytes + old length: cursor.pos - old];
			}
			if (failed) break;
			if (!closed) {
				NSString *message = @"The string literal is not closed.";
				MADQLSyntaxToken *invalid = MADQLMakeInvalidToken(start, length, startLine, startColumn, message, YES);
				[tokens addObject: invalid];
				[diagnosticsArray addObject: MADQLSyntaxDiagnostic(message, MADQLMakeSpan(start, length))];
				failed = YES;
				break;
			}
			NSString *decoded = [[NSString alloc] initWithData: content encoding: NSUTF8StringEncoding];
			if (decoded == nil) {
				NSString *message = @"Invalid UTF-8 byte sequence.";
				MADQLSyntaxToken *invalid = MADQLMakeInvalidToken(start, cursor.pos, startLine, startColumn, message, YES);
				[tokens addObject: invalid];
				[diagnosticsArray addObject: MADQLSyntaxDiagnostic(message, MADQLMakeSpan(start, cursor.pos))];
				failed = YES;
				break;
			}
			token.kind = MADQLSyntaxTokenKindString;
			token.endByte = cursor.pos;
			token.text = decoded;
			token.quoted = YES;
			[tokens addObject: token];
			continue;
		}

		if (byte == ':') {
			if (cursor.pos + 1 < length && MADQLIsIdentifierStart(bytes[cursor.pos + 1])) {
				MADQLLexAdvance(&cursor);
				NSUInteger nameStart = cursor.pos;
				while (cursor.pos < length && MADQLIsIdentifierContinuation(bytes[cursor.pos])) {
					MADQLLexAdvance(&cursor);
				}
				NSString *name = [[NSString alloc] initWithBytes: bytes + nameStart
														  length: cursor.pos - nameStart
														encoding: NSASCIIStringEncoding];
				token.kind = MADQLSyntaxTokenKindParameter;
				token.endByte = cursor.pos;
				token.text = name;
				[tokens addObject: token];
				continue;
			}
			NSString *message = @"Expected an identifier after ':'.";
			MADQLSyntaxToken *invalid = MADQLMakeInvalidToken(start, start + 1, startLine, startColumn, message, NO);
			[tokens addObject: invalid];
			[diagnosticsArray addObject: MADQLSyntaxDiagnostic(message, MADQLMakeSpan(start, start + 1))];
			failed = YES;
			break;
		}

		if (MADQLIsASCIIDigit(byte)) {
			while (cursor.pos < length && MADQLIsASCIIDigit(bytes[cursor.pos])) {
				MADQLLexAdvance(&cursor);
			}
			BOOL isDecimal = NO;
			if (cursor.pos + 1 < length && bytes[cursor.pos] == '.' && MADQLIsASCIIDigit(bytes[cursor.pos + 1])) {
				MADQLLexAdvance(&cursor);
				while (cursor.pos < length && MADQLIsASCIIDigit(bytes[cursor.pos])) {
					MADQLLexAdvance(&cursor);
				}
				isDecimal = YES;
			}
			NSString *text = [[NSString alloc] initWithBytes: bytes + start
													  length: cursor.pos - start
													encoding: NSASCIIStringEncoding];
			token.kind = isDecimal ? MADQLSyntaxTokenKindDecimal : MADQLSyntaxTokenKindInteger;
			token.endByte = cursor.pos;
			token.text = text;
			[tokens addObject: token];
			continue;
		}

		if (MADQLIsIdentifierStart(byte)) {
			while (cursor.pos < length && MADQLIsIdentifierContinuation(bytes[cursor.pos])) {
				MADQLLexAdvance(&cursor);
			}
			NSString *word = [[NSString alloc] initWithBytes: bytes + start
													  length: cursor.pos - start
													encoding: NSASCIIStringEncoding];
			NSString *keyword = MADQLCanonicalKeywordForWordBytes(bytes + start, cursor.pos - start);
			token.endByte = cursor.pos;
			token.text = word;
			if (keyword != nil) {
				token.kind = MADQLSyntaxTokenKindKeyword;
				token.keyword = keyword;
			} else {
				token.kind = MADQLSyntaxTokenKindIdentifier;
			}
			[tokens addObject: token];
			continue;
		}

		if (byte == 0) {
			NSString *message = @"NUL bytes are not allowed.";
			MADQLSyntaxToken *invalid = MADQLMakeInvalidToken(start, start + 1, startLine, startColumn, message, NO);
			[tokens addObject: invalid];
			[diagnosticsArray addObject: MADQLSyntaxDiagnostic(message, MADQLMakeSpan(start, start + 1))];
			failed = YES;
			break;
		}

		uint32_t scalar = 0;
		NSUInteger width = 0;
		if (!MADQLDecodeUTF8Scalar(bytes, length, cursor.pos, &scalar, &width)) {
			NSString *message = @"Invalid UTF-8 byte sequence.";
			NSUInteger end = (cursor.pos + 1 <= length) ? cursor.pos + 1 : length;
			MADQLSyntaxToken *invalid = MADQLMakeInvalidToken(start, end, startLine, startColumn, message, NO);
			[tokens addObject: invalid];
			[diagnosticsArray addObject: MADQLSyntaxDiagnostic(message, MADQLMakeSpan(start, end))];
			failed = YES;
			break;
		}
		NSString *message = @"Unexpected character.";
		MADQLSyntaxToken *invalid = MADQLMakeInvalidToken(start, start + width, startLine, startColumn, message, NO);
		[tokens addObject: invalid];
		[diagnosticsArray addObject: MADQLSyntaxDiagnostic(message, MADQLMakeSpan(start, start + width))];
		failed = YES;
		break;
	}

	if (diagnostics) *diagnostics = [diagnosticsArray copy];
	return [tokens copy];
}

NSArray<MADQLSyntaxToken *> *MADQLTokenizeStatement(NSString *text,
													NSArray<MADQLDiagnostic *> * _Nullable * _Nullable diagnostics) {
	NSString *source = text ?: @"";
	NSData *data = [source dataUsingEncoding: NSUTF8StringEncoding allowLossyConversion: NO];
	if (data == nil) {
		MADQLSyntaxToken *token = MADQLMakeInvalidToken(0, 0, 1, 1, @"The program is not valid UTF-8.", NO);
		MADQLDiagnostic *diagnostic = MADQLSyntaxDiagnostic(token.error, MADQLMakeSpan(0, 0));
		if (diagnostics) *diagnostics = @[ diagnostic ];
		return @[ token ];
	}
	return MADQLTokenizeBytes(data.bytes, data.length, diagnostics);
}

#pragma mark - Parser

@interface MADQLParseState : NSObject
@property (copy, nonatomic) NSArray<MADQLSyntaxToken *> *tokens;
@property (nonatomic) NSUInteger index;
@property (strong, nonatomic) NSMutableArray<MADQLDiagnostic *> *diagnostics;
@property (nonatomic) BOOL failed;
@property (nonatomic) NSUInteger depth;
@end

@implementation MADQLParseState
@end

static MADQLExpression *MADQLParseExpression(MADQLParseState *state);
static MADQLRelation *MADQLParseRelation(MADQLParseState *state);
static MADQLRelation *MADQLParseJoined(MADQLParseState *state);
static MADQLSelectQuery *MADQLParseQuery(MADQLParseState *state);
static MADQLWithDefinition *MADQLParseWithDefinition(MADQLParseState *state);
static BOOL MADQLTokenIsSetStart(MADQLSyntaxToken *token);
static BOOL MADQLTokenStartsSetOperatorAt(MADQLParseState *state, NSUInteger offset);

static MADQLSyntaxToken *MADQLTokenAt(MADQLParseState *state, NSUInteger offset) {
	if (state.tokens.count == 0) {
		MADQLSyntaxToken *token = [[MADQLSyntaxToken alloc] init];
		return token;
	}
	NSUInteger index = state.index + offset;
	if (index >= state.tokens.count) index = state.tokens.count - 1;
	return state.tokens[index];
}

static MADQLSyntaxToken *MADQLCurrentToken(MADQLParseState *state) {
	return MADQLTokenAt(state, 0);
}

static void MADQLConsumeToken(MADQLParseState *state) {
	if (state.index + 1 < state.tokens.count) state.index += 1;
}

static MADQLSpan *MADQLSpanForSyntaxToken(MADQLSyntaxToken *token) {
	return MADQLMakeSpan(token.startByte, token.endByte);
}

static BOOL MADQLTokenIsKeyword(MADQLSyntaxToken *token, NSString *keyword) {
	return token.kind == MADQLSyntaxTokenKindKeyword && [token.keyword isEqualToString: keyword];
}

static BOOL MADQLTokenIsIdentifier(MADQLSyntaxToken *token) {
	return token.kind == MADQLSyntaxTokenKindIdentifier;
}

static BOOL MADQLParserFail(MADQLParseState *state, NSString *code, NSString *reason,
							NSString *message, MADQLSpan *span) {
	if (state.failed) return NO;
	state.failed = YES;
	MADQLDiagnostic *diagnostic = MADQLMakeDiagnostic(code, reason, message, span, @[]);
	[state.diagnostics addObject: diagnostic];
	return NO;
}

static BOOL MADQLParserFailCurrent(MADQLParseState *state, NSString *message) {
	return MADQLParserFail(state, @"E_SYNTAX", @"expected_token", message,
						   MADQLSpanForSyntaxToken(MADQLCurrentToken(state)));
}

static BOOL MADQLParserEnter(MADQLParseState *state) {
	if (state.depth >= MADQLMaximumNestingDepth) {
		MADQLParserFail(state, @"E_LIMIT", @"budget_exceeded",
						[NSString stringWithFormat: @"Nesting exceeds the maximum parse depth of %lu.",
						 (unsigned long)MADQLMaximumNestingDepth],
						MADQLSpanForSyntaxToken(MADQLCurrentToken(state)));
		return NO;
	}
	state.depth += 1;
	return YES;
}

static void MADQLParserLeave(MADQLParseState *state) {
	if (state.depth > 0) state.depth -= 1;
}

static MADQLIdentifier *MADQLIdentifierFromToken(MADQLSyntaxToken *token) {
	return [[MADQLIdentifier alloc] initWithText: token.text
										  quoted: token.quoted
											span: MADQLSpanForSyntaxToken(token)];
}

static NSUInteger MADQLParseUnsignedIntegerText(NSString *text) {
	NSUInteger value = 0;
	NSUInteger maximum = NSUIntegerMax;
	for (NSUInteger index = 0; index < text.length; index++) {
		unichar character = [text characterAtIndex: index];
		if (character < '0' || character > '9') continue;
		NSUInteger digit = (NSUInteger)(character - '0');
		if (value > (maximum - digit) / 10) return maximum;
		value = value * 10 + digit;
	}
	return value;
}

static MADQLName *MADQLParsePath(MADQLParseState *state) {
	if (!MADQLTokenIsIdentifier(MADQLCurrentToken(state))) {
		MADQLParserFailCurrent(state, @"Expected an identifier.");
		return nil;
	}
	MADQLSyntaxToken *first = MADQLCurrentToken(state);
	NSMutableArray<MADQLIdentifier *> *components = [NSMutableArray array];
	MADQLSyntaxToken *last = first;
	[components addObject: MADQLIdentifierFromToken(first)];
	MADQLConsumeToken(state);
	while (MADQLCurrentToken(state).kind == MADQLSyntaxTokenKindDot) {
		MADQLConsumeToken(state);
		if (!MADQLTokenIsIdentifier(MADQLCurrentToken(state))) {
			MADQLParserFailCurrent(state, @"Expected an identifier after '.'.");
			return nil;
		}
		last = MADQLCurrentToken(state);
		[components addObject: MADQLIdentifierFromToken(last)];
		MADQLConsumeToken(state);
	}
	MADQLSpan *span = MADQLMakeSpan(first.startByte, last.endByte);
	return [[MADQLName alloc] initWithComponents: components span: span];
}

static BOOL MADQLTokenIsBareWord(MADQLSyntaxToken *token, NSString *word) {
	return token.kind == MADQLSyntaxTokenKindIdentifier && !token.quoted &&
		   MADQLASCIIIdentifierEqual(token.text, word);
}

static MADQLScalarFunctionKind MADQLScalarFunctionForToken(MADQLSyntaxToken *token) {
	if (token.kind != MADQLSyntaxTokenKindIdentifier || token.quoted) return MADQLScalarFunctionNone;
	struct { const char *name; MADQLScalarFunctionKind kind; } table[] = {
		{ "ABS", MADQLScalarFunctionAbs },
		{ "CEILING", MADQLScalarFunctionCeiling },
		{ "FLOOR", MADQLScalarFunctionFloor },
		{ "ROUND", MADQLScalarFunctionRound },
		{ "NULLIF", MADQLScalarFunctionNullIf },
		{ "UPPER", MADQLScalarFunctionUpper },
		{ "LOWER", MADQLScalarFunctionLower },
		{ "TRIM", MADQLScalarFunctionTrim },
		{ "LENGTH", MADQLScalarFunctionLength },
		{ "SUBSTRING", MADQLScalarFunctionSubstring },
	};
	for (NSUInteger index = 0; index < sizeof(table) / sizeof(table[0]); index++) {
		if (MADQLWordMatchesASCIIKeyword(token.text, table[index].name)) return table[index].kind;
	}
	return MADQLScalarFunctionNone;
}

static NSString *MADQLScalarFunctionName(MADQLScalarFunctionKind kind) {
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

static NSString *MADQLTypeTextForCast(MADQLParameterTypeKind typeKind, NSUInteger precision, NSUInteger scale) {
	switch (typeKind) {
		case MADQLParameterTypeKindInteger: return @"INTEGER";
		case MADQLParameterTypeKindDecimal:
			return [NSString stringWithFormat: @"DECIMAL(%lu, %lu)",
				(unsigned long)precision, (unsigned long)scale];
		case MADQLParameterTypeKindText: return @"TEXT";
		case MADQLParameterTypeKindBoolean: return @"BOOLEAN";
		case MADQLParameterTypeKindDate: return @"DATE";
		case MADQLParameterTypeKindTime: return @"TIME";
		case MADQLParameterTypeKindTimestamp: return @"TIMESTAMP";
		case MADQLParameterTypeKindTimestamptz: return @"TIMESTAMPTZ";
	}
	return @"TEXT";
}

static BOOL MADQLParseSignedTypeSpec(MADQLParseState *state,
									 MADQLParameterTypeKind *outTypeKind,
									 NSUInteger *outPrecision,
									 NSUInteger *outScale) {
	MADQLSyntaxToken *token = MADQLCurrentToken(state);
	if (token.kind != MADQLSyntaxTokenKindKeyword) {
		MADQLParserFailCurrent(state, @"Expected a type name.");
		return NO;
	}
	NSString *keyword = token.keyword;
	if ([keyword isEqualToString: @"INTEGER"]) {
		*outTypeKind = MADQLParameterTypeKindInteger;
		*outPrecision = 0; *outScale = 0;
		MADQLConsumeToken(state);
		return YES;
	}
	if ([keyword isEqualToString: @"DECIMAL"]) {
		MADQLConsumeToken(state);
		if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindLeftParen) {
			MADQLParserFailCurrent(state, @"Expected '(' after DECIMAL.");
			return NO;
		}
		MADQLConsumeToken(state);
		if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindInteger) {
			MADQLParserFailCurrent(state, @"Expected a DECIMAL precision.");
			return NO;
		}
		NSUInteger precision = MADQLParseUnsignedIntegerText(MADQLCurrentToken(state).text);
		MADQLConsumeToken(state);
		if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindComma) {
			MADQLParserFailCurrent(state, @"Expected ',' after the DECIMAL precision.");
			return NO;
		}
		MADQLConsumeToken(state);
		if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindInteger) {
			MADQLParserFailCurrent(state, @"Expected a DECIMAL scale.");
			return NO;
		}
		NSUInteger scale = MADQLParseUnsignedIntegerText(MADQLCurrentToken(state).text);
		MADQLConsumeToken(state);
		if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindRightParen) {
			MADQLParserFailCurrent(state, @"Expected ')' after the DECIMAL scale.");
			return NO;
		}
		MADQLConsumeToken(state);
		*outTypeKind = MADQLParameterTypeKindDecimal;
		*outPrecision = precision; *outScale = scale;
		return YES;
	}
	*outPrecision = 0; *outScale = 0;
	if ([keyword isEqualToString: @"TEXT"]) *outTypeKind = MADQLParameterTypeKindText;
	else if ([keyword isEqualToString: @"BOOLEAN"]) *outTypeKind = MADQLParameterTypeKindBoolean;
	else if ([keyword isEqualToString: @"DATE"]) *outTypeKind = MADQLParameterTypeKindDate;
	else if ([keyword isEqualToString: @"TIME"]) *outTypeKind = MADQLParameterTypeKindTime;
	else if ([keyword isEqualToString: @"TIMESTAMP"]) *outTypeKind = MADQLParameterTypeKindTimestamp;
	else if ([keyword isEqualToString: @"TIMESTAMPTZ"]) *outTypeKind = MADQLParameterTypeKindTimestamptz;
	else {
		MADQLParserFailCurrent(state, @"Expected a type name.");
		return NO;
	}
	MADQLConsumeToken(state);
	return YES;
}

static MADQLExpression *MADQLParseScalarFunction(MADQLParseState *state,
												 MADQLScalarFunctionKind functionKind,
												 MADQLSyntaxToken *nameToken) {
	NSString *functionName = MADQLScalarFunctionName(functionKind);
	MADQLConsumeToken(state);
	if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindLeftParen) {
		MADQLParserFailCurrent(state, [NSString stringWithFormat: @"Expected '(' after %@.", functionName]);
		return nil;
	}
	MADQLConsumeToken(state);
	NSMutableArray<MADQLExpression *> *arguments = [NSMutableArray array];
	if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindRightParen) {
		for (;;) {
			MADQLExpression *argument = MADQLParseExpression(state);
			if (argument == nil) return nil;
			[arguments addObject: argument];
			if (MADQLCurrentToken(state).kind == MADQLSyntaxTokenKindComma) {
				MADQLConsumeToken(state);
				continue;
			}
			break;
		}
	}
	if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindRightParen) {
		MADQLParserFailCurrent(state, [NSString stringWithFormat: @"Expected ')' after the %@ arguments.", functionName]);
		return nil;
	}
	MADQLSyntaxToken *rightParen = MADQLCurrentToken(state);
	MADQLConsumeToken(state);
	NSUInteger count = arguments.count;
	BOOL valid = NO;
	NSString *expected = nil;
	switch (functionKind) {
		case MADQLScalarFunctionAbs:
		case MADQLScalarFunctionCeiling:
		case MADQLScalarFunctionFloor:
		case MADQLScalarFunctionUpper:
		case MADQLScalarFunctionLower:
		case MADQLScalarFunctionTrim:
		case MADQLScalarFunctionLength:
			valid = (count == 1);
			expected = [NSString stringWithFormat: @"%@ takes one argument.", functionName];
			break;
		case MADQLScalarFunctionRound:
			valid = (count == 1 || count == 2);
			expected = @"ROUND takes one or two arguments.";
			break;
		case MADQLScalarFunctionNullIf:
			valid = (count == 2);
			expected = @"NULLIF takes two arguments.";
			break;
		case MADQLScalarFunctionSubstring:
			valid = (count == 2 || count == 3);
			expected = @"SUBSTRING takes two or three arguments.";
			break;
		case MADQLScalarFunctionNone:
			break;
	}
	if (!valid) {
		MADQLParserFail(state, @"E_SYNTAX", @"expected_token", expected ?: @"Wrong function arity.",
						MADQLMakeSpan(nameToken.startByte, rightParen.endByte));
		return nil;
	}
	MADQLExpression *expression = [[MADQLExpression alloc] init];
	expression.kind = MADQLExpressionKindFunction;
	expression.scalarFunction = functionKind;
	expression.arguments = arguments;
	expression.span = MADQLMakeSpan(nameToken.startByte, rightParen.endByte);
	return expression;
}

static MADQLExpression *MADQLParseCast(MADQLParseState *state) {
	MADQLSyntaxToken *castToken = MADQLCurrentToken(state);
	MADQLConsumeToken(state);
	if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindLeftParen) {
		MADQLParserFailCurrent(state, @"Expected '(' after CAST.");
		return nil;
	}
	MADQLConsumeToken(state);
	MADQLExpression *operand = MADQLParseExpression(state);
	if (operand == nil) return nil;
	if (!MADQLTokenIsKeyword(MADQLCurrentToken(state), @"AS")) {
		MADQLParserFailCurrent(state, @"Expected AS in CAST.");
		return nil;
	}
	MADQLConsumeToken(state);
	MADQLParameterTypeKind typeKind = MADQLParameterTypeKindInteger;
	NSUInteger precision = 0;
	NSUInteger scale = 0;
	if (!MADQLParseSignedTypeSpec(state, &typeKind, &precision, &scale)) return nil;
	if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindRightParen) {
		MADQLParserFailCurrent(state, @"Expected ')' after the CAST target type.");
		return nil;
	}
	MADQLSyntaxToken *rightParen = MADQLCurrentToken(state);
	MADQLConsumeToken(state);
	MADQLExpression *expression = [[MADQLExpression alloc] init];
	expression.kind = MADQLExpressionKindCast;
	expression.operand = operand;
	expression.castTypeKind = typeKind;
	expression.castPrecision = precision;
	expression.castScale = scale;
	expression.span = MADQLMakeSpan(castToken.startByte, rightParen.endByte);
	return expression;
}

static MADQLExpression *MADQLParseAggregate(MADQLParseState *state) {
	MADQLSyntaxToken *nameToken = MADQLCurrentToken(state);
	MADQLAggregateKind aggregateKind;
	if ([nameToken.keyword isEqualToString: @"COUNT"]) aggregateKind = MADQLAggregateKindCount;
	else if ([nameToken.keyword isEqualToString: @"SUM"]) aggregateKind = MADQLAggregateKindSum;
	else if ([nameToken.keyword isEqualToString: @"MIN"]) aggregateKind = MADQLAggregateKindMin;
	else if ([nameToken.keyword isEqualToString: @"MAX"]) aggregateKind = MADQLAggregateKindMax;
	else aggregateKind = MADQLAggregateKindAverage;
	MADQLConsumeToken(state);
	if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindLeftParen) {
		MADQLParserFailCurrent(state, @"Expected '(' after the aggregate name.");
		return nil;
	}
	MADQLConsumeToken(state);
	if (aggregateKind == MADQLAggregateKindCount && MADQLCurrentToken(state).kind == MADQLSyntaxTokenKindStar) {
		MADQLConsumeToken(state);
		if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindRightParen) {
			MADQLParserFailCurrent(state, @"Expected ')' after '*'.");
			return nil;
		}
		MADQLSyntaxToken *rightParen = MADQLCurrentToken(state);
		MADQLConsumeToken(state);
		MADQLExpression *expression = [[MADQLExpression alloc] init];
		expression.kind = MADQLExpressionKindAggregate;
		expression.aggregateKind = MADQLAggregateKindCount;
		expression.aggregateStar = YES;
		expression.aggregateDistinct = NO;
		expression.span = MADQLMakeSpan(nameToken.startByte, rightParen.endByte);
		return expression;
	}
	BOOL distinct = NO;
	if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"DISTINCT")) {
		distinct = YES;
		MADQLConsumeToken(state);
	}
	MADQLExpression *argument = MADQLParseExpression(state);
	if (argument == nil) return nil;
	if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindRightParen) {
		MADQLParserFailCurrent(state, @"Expected ')' after the aggregate argument.");
		return nil;
	}
	MADQLSyntaxToken *rightParen = MADQLCurrentToken(state);
	MADQLConsumeToken(state);
	MADQLExpression *expression = [[MADQLExpression alloc] init];
	expression.kind = MADQLExpressionKindAggregate;
	expression.aggregateKind = aggregateKind;
	expression.aggregateDistinct = distinct;
	expression.aggregateStar = NO;
	expression.operand = argument;
	expression.span = MADQLMakeSpan(nameToken.startByte, rightParen.endByte);
	return expression;
}

static MADQLExpression *MADQLParseCoalesce(MADQLParseState *state) {
	MADQLSyntaxToken *nameToken = MADQLCurrentToken(state);
	MADQLConsumeToken(state);
	if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindLeftParen) {
		MADQLParserFailCurrent(state, @"Expected '(' after COALESCE.");
		return nil;
	}
	MADQLConsumeToken(state);
	MADQLExpression *first = MADQLParseExpression(state);
	if (first == nil) return nil;
	if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindComma) {
		MADQLParserFailCurrent(state, @"COALESCE needs at least two arguments.");
		return nil;
	}
	MADQLConsumeToken(state);
	MADQLExpression *second = MADQLParseExpression(state);
	if (second == nil) return nil;
	NSMutableArray<MADQLExpression *> *arguments = [NSMutableArray arrayWithObjects: first, second, nil];
	while (MADQLCurrentToken(state).kind == MADQLSyntaxTokenKindComma) {
		MADQLConsumeToken(state);
		MADQLExpression *argument = MADQLParseExpression(state);
		if (argument == nil) return nil;
		[arguments addObject: argument];
	}
	if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindRightParen) {
		MADQLParserFailCurrent(state, @"Expected ')' after the COALESCE arguments.");
		return nil;
	}
	MADQLSyntaxToken *rightParen = MADQLCurrentToken(state);
	MADQLConsumeToken(state);
	MADQLExpression *expression = [[MADQLExpression alloc] init];
	expression.kind = MADQLExpressionKindCoalesce;
	expression.arguments = arguments;
	expression.span = MADQLMakeSpan(nameToken.startByte, rightParen.endByte);
	return expression;
}

static MADQLExpression *MADQLParseCase(MADQLParseState *state) {
	MADQLSyntaxToken *caseToken = MADQLCurrentToken(state);
	MADQLConsumeToken(state);
	if (!MADQLTokenIsKeyword(MADQLCurrentToken(state), @"WHEN")) {
		MADQLParserFailCurrent(state, @"Expected WHEN after CASE.");
		return nil;
	}
	NSMutableArray<MADQLExpression *> *branches = [NSMutableArray array];
	while (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"WHEN")) {
		MADQLConsumeToken(state);
		MADQLExpression *condition = MADQLParseExpression(state);
		if (condition == nil) return nil;
		if (!MADQLTokenIsKeyword(MADQLCurrentToken(state), @"THEN")) {
			MADQLParserFailCurrent(state, @"Expected THEN after the CASE condition.");
			return nil;
		}
		MADQLConsumeToken(state);
		MADQLExpression *result = MADQLParseExpression(state);
		if (result == nil) return nil;
		[branches addObject: condition];
		[branches addObject: result];
	}
	if (!MADQLTokenIsKeyword(MADQLCurrentToken(state), @"ELSE")) {
		MADQLParserFailCurrent(state, @"Expected ELSE in CASE.");
		return nil;
	}
	MADQLConsumeToken(state);
	MADQLExpression *elseExpression = MADQLParseExpression(state);
	if (elseExpression == nil) return nil;
	if (!MADQLTokenIsKeyword(MADQLCurrentToken(state), @"END")) {
		MADQLParserFailCurrent(state, @"Expected END after CASE.");
		return nil;
	}
	MADQLSyntaxToken *endToken = MADQLCurrentToken(state);
	MADQLConsumeToken(state);
	MADQLExpression *expression = [[MADQLExpression alloc] init];
	expression.kind = MADQLExpressionKindCase;
	expression.arguments = branches;
	expression.elseExpression = elseExpression;
	expression.span = MADQLMakeSpan(caseToken.startByte, endToken.endByte);
	return expression;
}

static NSUInteger MADQLMatchingRightParenEnd(MADQLParseState *state) {
	NSInteger depth = 0;
	BOOL sawLeft = NO;
	NSUInteger offset = 0;
	while (state.index + offset < state.tokens.count) {
		MADQLSyntaxToken *token = state.tokens[state.index + offset];
		if (token.kind == MADQLSyntaxTokenKindEnd) break;
		if (token.kind == MADQLSyntaxTokenKindLeftParen) {
			depth += 1;
			sawLeft = YES;
		} else if (token.kind == MADQLSyntaxTokenKindRightParen) {
			depth -= 1;
			if (sawLeft && depth == 0) return token.endByte;
		}
		offset += 1;
	}
	return 0;
}

static MADQLExpression *MADQLParseAtom(MADQLParseState *state) {
	MADQLSyntaxToken *token = MADQLCurrentToken(state);
	if (token.kind == MADQLSyntaxTokenKindInteger) {
		MADQLConsumeToken(state);
		MADQLExpression *expression = [[MADQLExpression alloc] init];
		expression.kind = MADQLExpressionKindLiteral;
		expression.literalKind = MADQLLiteralKindInteger;
		expression.literalText = token.text;
		expression.span = MADQLSpanForSyntaxToken(token);
		return expression;
	}
	if (token.kind == MADQLSyntaxTokenKindDecimal) {
		MADQLConsumeToken(state);
		MADQLExpression *expression = [[MADQLExpression alloc] init];
		expression.kind = MADQLExpressionKindLiteral;
		expression.literalKind = MADQLLiteralKindDecimal;
		expression.literalText = token.text;
		expression.span = MADQLSpanForSyntaxToken(token);
		return expression;
	}
	if (token.kind == MADQLSyntaxTokenKindString) {
		MADQLConsumeToken(state);
		MADQLExpression *expression = [[MADQLExpression alloc] init];
		expression.kind = MADQLExpressionKindLiteral;
		expression.literalKind = MADQLLiteralKindString;
		expression.literalText = token.text;
		expression.span = MADQLSpanForSyntaxToken(token);
		return expression;
	}
	if (token.kind == MADQLSyntaxTokenKindParameter) {
		MADQLConsumeToken(state);
		MADQLExpression *expression = [[MADQLExpression alloc] init];
		expression.kind = MADQLExpressionKindParameter;
		expression.parameterName = token.text;
		expression.span = MADQLSpanForSyntaxToken(token);
		return expression;
	}
	if (token.kind == MADQLSyntaxTokenKindLeftParen) {
		MADQLConsumeToken(state);
		MADQLExpression *inner = MADQLParseExpression(state);
		if (inner == nil) return nil;
		if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindRightParen) {
			MADQLParserFailCurrent(state, @"Expected ')'.");
			return nil;
		}
		MADQLSyntaxToken *rightParen = MADQLCurrentToken(state);
		MADQLConsumeToken(state);
		inner.span = MADQLMakeSpan(token.startByte, rightParen.endByte);
		return inner;
	}
	if (token.kind == MADQLSyntaxTokenKindIdentifier) {
		if (MADQLTokenAt(state, 1).kind == MADQLSyntaxTokenKindLeftParen) {
			MADQLScalarFunctionKind functionKind = MADQLScalarFunctionForToken(token);
			if (functionKind != MADQLScalarFunctionNone) {
				return MADQLParseScalarFunction(state, functionKind, token);
			}
			if (MADQLTokenIsBareWord(token, @"CAST")) {
				return MADQLParseCast(state);
			}
		}
		MADQLName *name = MADQLParsePath(state);
		if (name == nil) return nil;
		if (MADQLCurrentToken(state).kind == MADQLSyntaxTokenKindLeftParen) {
			MADQLSyntaxToken *paren = MADQLCurrentToken(state);
			NSUInteger matchingEnd = MADQLMatchingRightParenEnd(state);
			NSUInteger endByte = matchingEnd > paren.startByte ? matchingEnd : paren.endByte;
			MADQLParserFail(state, @"E_SYNTAX", @"expected_token",
							@"Function calls are not supported.",
							MADQLMakeSpan(name.span.startByte, endByte));
			return nil;
		}
		MADQLExpression *expression = [[MADQLExpression alloc] init];
		expression.kind = MADQLExpressionKindReference;
		expression.name = name;
		expression.span = name.span;
		return expression;
	}
	if (token.kind == MADQLSyntaxTokenKindKeyword) {
		NSString *keyword = token.keyword;
		if ([keyword isEqualToString: @"NULL"]) {
			MADQLConsumeToken(state);
			MADQLExpression *expression = [[MADQLExpression alloc] init];
			expression.kind = MADQLExpressionKindLiteral;
			expression.literalKind = MADQLLiteralKindNull;
			expression.span = MADQLSpanForSyntaxToken(token);
			return expression;
		}
		if ([keyword isEqualToString: @"TRUE"] || [keyword isEqualToString: @"FALSE"]) {
			MADQLConsumeToken(state);
			MADQLExpression *expression = [[MADQLExpression alloc] init];
			expression.kind = MADQLExpressionKindLiteral;
			expression.literalKind = MADQLLiteralKindBoolean;
			expression.literalBoolean = [keyword isEqualToString: @"TRUE"];
			expression.literalText = keyword;
			expression.span = MADQLSpanForSyntaxToken(token);
			return expression;
		}
		if ([keyword isEqualToString: @"DATE"] || [keyword isEqualToString: @"TIME"] ||
			[keyword isEqualToString: @"TIMESTAMP"] || [keyword isEqualToString: @"TIMESTAMPTZ"]) {
			MADQLConsumeToken(state);
			if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindString) {
				MADQLParserFailCurrent(state, [NSString stringWithFormat: @"Expected a string literal after %@.", keyword]);
				return nil;
			}
			MADQLSyntaxToken *stringToken = MADQLCurrentToken(state);
			MADQLConsumeToken(state);
			MADQLExpression *expression = [[MADQLExpression alloc] init];
			expression.kind = MADQLExpressionKindLiteral;
			if ([keyword isEqualToString: @"DATE"]) expression.literalKind = MADQLLiteralKindDate;
			else if ([keyword isEqualToString: @"TIME"]) expression.literalKind = MADQLLiteralKindTime;
			else if ([keyword isEqualToString: @"TIMESTAMP"]) expression.literalKind = MADQLLiteralKindTimestamp;
			else expression.literalKind = MADQLLiteralKindTimestamptz;
			expression.literalText = stringToken.text;
			expression.span = MADQLMakeSpan(token.startByte, stringToken.endByte);
			return expression;
		}
		if ([keyword isEqualToString: @"COUNT"] || [keyword isEqualToString: @"SUM"] ||
			[keyword isEqualToString: @"MIN"] || [keyword isEqualToString: @"MAX"] ||
			[keyword isEqualToString: @"AVG"]) {
			return MADQLParseAggregate(state);
		}
		if ([keyword isEqualToString: @"COALESCE"]) {
			return MADQLParseCoalesce(state);
		}
		if ([keyword isEqualToString: @"CASE"]) {
			return MADQLParseCase(state);
		}
	}
	MADQLParserFailCurrent(state, @"Expected an expression.");
	return nil;
}

static MADQLExpression *MADQLParseUnary(MADQLParseState *state) {
	NSMutableArray<MADQLSyntaxToken *> *operators = [NSMutableArray array];
	while (MADQLCurrentToken(state).kind == MADQLSyntaxTokenKindPlus ||
		   MADQLCurrentToken(state).kind == MADQLSyntaxTokenKindMinus) {
		[operators addObject: MADQLCurrentToken(state)];
		MADQLConsumeToken(state);
	}
	MADQLExpression *operand = MADQLParseAtom(state);
	if (operand == nil) return nil;
	for (NSInteger index = (NSInteger)operators.count - 1; index >= 0; index--) {
		MADQLSyntaxToken *operatorToken = operators[(NSUInteger)index];
		MADQLExpression *expression = [[MADQLExpression alloc] init];
		expression.kind = MADQLExpressionKindUnary;
		expression.operation = (operatorToken.kind == MADQLSyntaxTokenKindPlus)
			? MADQLExpressionOperatorUnaryPlus : MADQLExpressionOperatorUnaryMinus;
		expression.operand = operand;
		expression.span = MADQLMakeSpan(operatorToken.startByte, operand.span.endByte);
		operand = expression;
	}
	return operand;
}

static MADQLExpression *MADQLParseProduct(MADQLParseState *state) {
	MADQLExpression *left = MADQLParseUnary(state);
	if (left == nil) return nil;
	while (MADQLCurrentToken(state).kind == MADQLSyntaxTokenKindStar ||
		   MADQLCurrentToken(state).kind == MADQLSyntaxTokenKindSlash ||
		   MADQLCurrentToken(state).kind == MADQLSyntaxTokenKindPercent) {
		MADQLSyntaxToken *operatorToken = MADQLCurrentToken(state);
		MADQLConsumeToken(state);
		MADQLExpression *right = MADQLParseUnary(state);
		if (right == nil) return nil;
		MADQLExpression *expression = [[MADQLExpression alloc] init];
		expression.kind = MADQLExpressionKindBinary;
		if (operatorToken.kind == MADQLSyntaxTokenKindStar) expression.operation = MADQLExpressionOperatorMultiply;
		else if (operatorToken.kind == MADQLSyntaxTokenKindSlash) expression.operation = MADQLExpressionOperatorDivide;
		else expression.operation = MADQLExpressionOperatorRemainder;
		expression.left = left;
		expression.right = right;
		expression.span = MADQLMakeSpan(left.span.startByte, right.span.endByte);
		left = expression;
	}
	return left;
}

static MADQLExpression *MADQLParseSum(MADQLParseState *state) {
	MADQLExpression *left = MADQLParseProduct(state);
	if (left == nil) return nil;
	while (MADQLCurrentToken(state).kind == MADQLSyntaxTokenKindPlus ||
		   MADQLCurrentToken(state).kind == MADQLSyntaxTokenKindMinus) {
		MADQLSyntaxToken *operatorToken = MADQLCurrentToken(state);
		MADQLConsumeToken(state);
		MADQLExpression *right = MADQLParseProduct(state);
		if (right == nil) return nil;
		MADQLExpression *expression = [[MADQLExpression alloc] init];
		expression.kind = MADQLExpressionKindBinary;
		expression.operation = (operatorToken.kind == MADQLSyntaxTokenKindPlus)
			? MADQLExpressionOperatorAdd : MADQLExpressionOperatorSubtract;
		expression.left = left;
		expression.right = right;
		expression.span = MADQLMakeSpan(left.span.startByte, right.span.endByte);
		left = expression;
	}
	return left;
}

static MADQLExpression *MADQLParsePredicate(MADQLParseState *state) {
	MADQLExpression *tested = MADQLParseSum(state);
	if (tested == nil) return nil;

	MADQLSyntaxToken *token = MADQLCurrentToken(state);
	MADQLExpressionOperator comparison = MADQLExpressionOperatorNone;
	switch (token.kind) {
		case MADQLSyntaxTokenKindEqual: comparison = MADQLExpressionOperatorEqual; break;
		case MADQLSyntaxTokenKindNotEqual: comparison = MADQLExpressionOperatorNotEqual; break;
		case MADQLSyntaxTokenKindLessThan: comparison = MADQLExpressionOperatorLessThan; break;
		case MADQLSyntaxTokenKindLessThanOrEqual: comparison = MADQLExpressionOperatorLessThanOrEqual; break;
		case MADQLSyntaxTokenKindGreaterThan: comparison = MADQLExpressionOperatorGreaterThan; break;
		case MADQLSyntaxTokenKindGreaterThanOrEqual: comparison = MADQLExpressionOperatorGreaterThanOrEqual; break;
		default: break;
	}
	if (comparison != MADQLExpressionOperatorNone) {
		MADQLConsumeToken(state);
		MADQLExpression *right = MADQLParseSum(state);
		if (right == nil) return nil;
		MADQLExpression *expression = [[MADQLExpression alloc] init];
		expression.kind = MADQLExpressionKindComparison;
		expression.operation = comparison;
		expression.left = tested;
		expression.right = right;
		expression.span = MADQLMakeSpan(tested.span.startByte, right.span.endByte);
		return expression;
	}

	if (MADQLTokenIsKeyword(token, @"IS")) {
		MADQLConsumeToken(state);
		BOOL negated = NO;
		if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"NOT")) {
			negated = YES;
			MADQLConsumeToken(state);
		}
		if (!MADQLTokenIsKeyword(MADQLCurrentToken(state), @"NULL")) {
			MADQLParserFailCurrent(state, @"Expected NULL after IS.");
			return nil;
		}
		MADQLSyntaxToken *nullToken = MADQLCurrentToken(state);
		MADQLConsumeToken(state);
		MADQLExpression *expression = [[MADQLExpression alloc] init];
		expression.kind = MADQLExpressionKindIsNull;
		expression.operation = negated ? MADQLExpressionOperatorIsNotNull : MADQLExpressionOperatorIsNull;
		expression.operand = tested;
		expression.span = MADQLMakeSpan(tested.span.startByte, nullToken.endByte);
		return expression;
	}

	BOOL prefixNot = NO;
	if (MADQLTokenIsKeyword(token, @"NOT")) {
		prefixNot = YES;
		MADQLConsumeToken(state);
	}

	if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"IN")) {
		MADQLConsumeToken(state);
		if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindLeftParen) {
			MADQLParserFailCurrent(state, @"Expected '(' after IN.");
			return nil;
		}
		MADQLSyntaxToken *leftParen = MADQLCurrentToken(state);
		MADQLConsumeToken(state);
		if (MADQLCurrentToken(state).kind == MADQLSyntaxTokenKindRightParen) {
			MADQLSyntaxToken *rightParen = MADQLCurrentToken(state);
			MADQLParserFail(state, @"E_SYNTAX", @"expected_token",
							@"An IN list may not be empty.",
							MADQLMakeSpan(leftParen.startByte, rightParen.endByte));
			return nil;
		}
		MADQLExpression *first = MADQLParseExpression(state);
		if (first == nil) return nil;
		NSMutableArray<MADQLExpression *> *arguments = [NSMutableArray arrayWithObject: first];
		while (MADQLCurrentToken(state).kind == MADQLSyntaxTokenKindComma) {
			MADQLConsumeToken(state);
			MADQLExpression *argument = MADQLParseExpression(state);
			if (argument == nil) return nil;
			[arguments addObject: argument];
		}
		if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindRightParen) {
			MADQLParserFailCurrent(state, @"Expected ')' after the IN list.");
			return nil;
		}
		MADQLSyntaxToken *rightParen = MADQLCurrentToken(state);
		MADQLConsumeToken(state);
		MADQLExpression *expression = [[MADQLExpression alloc] init];
		expression.kind = MADQLExpressionKindInList;
		expression.operation = prefixNot ? MADQLExpressionOperatorNotIn : MADQLExpressionOperatorIn;
		expression.operand = tested;
		expression.arguments = arguments;
		expression.span = MADQLMakeSpan(tested.span.startByte, rightParen.endByte);
		return expression;
	}

	if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"BETWEEN")) {
		MADQLConsumeToken(state);
		MADQLExpression *lower = MADQLParseSum(state);
		if (lower == nil) return nil;
		if (!MADQLTokenIsKeyword(MADQLCurrentToken(state), @"AND")) {
			MADQLParserFailCurrent(state, @"Expected AND in BETWEEN.");
			return nil;
		}
		MADQLConsumeToken(state);
		MADQLExpression *upper = MADQLParseSum(state);
		if (upper == nil) return nil;
		MADQLExpression *expression = [[MADQLExpression alloc] init];
		expression.kind = MADQLExpressionKindBetween;
		expression.operation = prefixNot ? MADQLExpressionOperatorNotBetween : MADQLExpressionOperatorBetween;
		expression.operand = tested;
		expression.left = lower;
		expression.right = upper;
		expression.span = MADQLMakeSpan(tested.span.startByte, upper.span.endByte);
		return expression;
	}

	if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"LIKE")) {
		MADQLConsumeToken(state);
		MADQLExpression *pattern = MADQLParseSum(state);
		if (pattern == nil) return nil;
		MADQLExpression *expression = [[MADQLExpression alloc] init];
		expression.kind = MADQLExpressionKindLike;
		expression.operation = prefixNot ? MADQLExpressionOperatorNotLike : MADQLExpressionOperatorLike;
		expression.left = tested;
		expression.right = pattern;
		expression.span = MADQLMakeSpan(tested.span.startByte, pattern.span.endByte);
		return expression;
	}

	if (prefixNot) {
		MADQLParserFailCurrent(state, @"Expected IN, BETWEEN or LIKE after NOT.");
		return nil;
	}
	return tested;
}

static MADQLExpression *MADQLParseInversion(MADQLParseState *state) {
	if (!MADQLTokenIsKeyword(MADQLCurrentToken(state), @"NOT")) {
		return MADQLParsePredicate(state);
	}
	NSMutableArray<MADQLSyntaxToken *> *notTokens = [NSMutableArray array];
	while (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"NOT")) {
		[notTokens addObject: MADQLCurrentToken(state)];
		MADQLConsumeToken(state);
	}
	MADQLExpression *operand = MADQLParsePredicate(state);
	if (operand == nil) return nil;
	for (NSInteger index = (NSInteger)notTokens.count - 1; index >= 0; index--) {
		MADQLSyntaxToken *notToken = notTokens[(NSUInteger)index];
		MADQLExpression *expression = [[MADQLExpression alloc] init];
		expression.kind = MADQLExpressionKindNot;
		expression.operand = operand;
		expression.span = MADQLMakeSpan(notToken.startByte, operand.span.endByte);
		operand = expression;
	}
	return operand;
}

static MADQLExpression *MADQLParseConjunction(MADQLParseState *state) {
	MADQLExpression *left = MADQLParseInversion(state);
	if (left == nil) return nil;
	while (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"AND")) {
		MADQLConsumeToken(state);
		MADQLExpression *right = MADQLParseInversion(state);
		if (right == nil) return nil;
		MADQLExpression *expression = [[MADQLExpression alloc] init];
		expression.kind = MADQLExpressionKindLogical;
		expression.operation = MADQLExpressionOperatorAnd;
		expression.left = left;
		expression.right = right;
		expression.span = MADQLMakeSpan(left.span.startByte, right.span.endByte);
		left = expression;
	}
	return left;
}

static MADQLExpression *MADQLParseExpressionInner(MADQLParseState *state) {
	MADQLExpression *left = MADQLParseConjunction(state);
	if (left == nil) return nil;
	while (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"OR")) {
		MADQLConsumeToken(state);
		MADQLExpression *right = MADQLParseConjunction(state);
		if (right == nil) return nil;
		MADQLExpression *expression = [[MADQLExpression alloc] init];
		expression.kind = MADQLExpressionKindLogical;
		expression.operation = MADQLExpressionOperatorOr;
		expression.left = left;
		expression.right = right;
		expression.span = MADQLMakeSpan(left.span.startByte, right.span.endByte);
		left = expression;
	}
	return left;
}

static MADQLExpression *MADQLParseExpression(MADQLParseState *state) {
	if (!MADQLParserEnter(state)) return nil;
	MADQLExpression *expression = MADQLParseExpressionInner(state);
	MADQLParserLeave(state);
	return expression;
}

static MADQLSelectItem *MADQLParseSelectItem(MADQLParseState *state) {
	MADQLSyntaxToken *startToken = MADQLCurrentToken(state);
	if (startToken.kind == MADQLSyntaxTokenKindStar) {
		MADQLConsumeToken(state);
		MADQLSelectItem *item = [[MADQLSelectItem alloc] init];
		item.kind = MADQLSelectItemKindStar;
		item.span = MADQLSpanForSyntaxToken(startToken);
		return item;
	}
	if (startToken.kind == MADQLSyntaxTokenKindIdentifier) {
		MADQLSyntaxToken *dotToken = MADQLTokenAt(state, 1);
		MADQLSyntaxToken *starToken = MADQLTokenAt(state, 2);
		if (dotToken.kind == MADQLSyntaxTokenKindDot && starToken.kind == MADQLSyntaxTokenKindStar) {
			MADQLConsumeToken(state);
			MADQLConsumeToken(state);
			MADQLConsumeToken(state);
			MADQLSelectItem *item = [[MADQLSelectItem alloc] init];
			item.kind = MADQLSelectItemKindQualifiedStar;
			item.starQualifier = MADQLIdentifierFromToken(startToken);
			item.span = MADQLMakeSpan(startToken.startByte, starToken.endByte);
			return item;
		}
	}
	MADQLExpression *expression = MADQLParseExpression(state);
	if (expression == nil) return nil;
	MADQLSelectItem *item = [[MADQLSelectItem alloc] init];
	item.kind = MADQLSelectItemKindExpression;
	item.expression = expression;
	NSUInteger endByte = expression.span.endByte;
	if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"AS")) {
		MADQLConsumeToken(state);
		if (!MADQLTokenIsIdentifier(MADQLCurrentToken(state))) {
			MADQLParserFailCurrent(state, @"Expected an alias after AS.");
			return nil;
		}
		MADQLSyntaxToken *aliasToken = MADQLCurrentToken(state);
		MADQLConsumeToken(state);
		item.alias = MADQLIdentifierFromToken(aliasToken);
		item.aliasWasExplicitAS = YES;
		endByte = aliasToken.endByte;
	} else if (MADQLTokenIsIdentifier(MADQLCurrentToken(state)) &&
			   !MADQLTokenStartsSetOperatorAt(state, 0)) {
		MADQLSyntaxToken *aliasToken = MADQLCurrentToken(state);
		MADQLConsumeToken(state);
		item.alias = MADQLIdentifierFromToken(aliasToken);
		item.aliasWasExplicitAS = NO;
		endByte = aliasToken.endByte;
	}
	item.span = MADQLMakeSpan(startToken.startByte, endByte);
	return item;
}

static BOOL MADQLTokenIsJoinStartKeyword(MADQLSyntaxToken *token) {
	if (token.kind != MADQLSyntaxTokenKindKeyword) return NO;
	NSString *keyword = token.keyword;
	return [keyword isEqualToString: @"JOIN"] || [keyword isEqualToString: @"INNER"] ||
		[keyword isEqualToString: @"LEFT"] || [keyword isEqualToString: @"RIGHT"] ||
		[keyword isEqualToString: @"FULL"];
}

static MADQLRelation *MADQLParseRelationInner(MADQLParseState *state) {
	MADQLSyntaxToken *startToken = MADQLCurrentToken(state);
	if (startToken.kind == MADQLSyntaxTokenKindLeftParen) {
		MADQLConsumeToken(state);
		if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"SELECT") ||
			MADQLTokenIsKeyword(MADQLCurrentToken(state), @"WITH")) {
			MADQLSelectQuery *query = MADQLParseQuery(state);
			if (query == nil) return nil;
			if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindRightParen) {
				MADQLParserFailCurrent(state, @"Expected ')' after the derived query.");
				return nil;
			}
			MADQLConsumeToken(state);
			MADQLIdentifier *alias = nil;
			if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"AS")) {
				MADQLConsumeToken(state);
				if (!MADQLTokenIsIdentifier(MADQLCurrentToken(state))) {
					MADQLParserFailCurrent(state, @"Expected a relation alias after AS.");
					return nil;
				}
				alias = MADQLIdentifierFromToken(MADQLCurrentToken(state));
				MADQLConsumeToken(state);
			} else if (MADQLTokenIsIdentifier(MADQLCurrentToken(state)) &&
					   !MADQLTokenStartsSetOperatorAt(state, 0)) {
				alias = MADQLIdentifierFromToken(MADQLCurrentToken(state));
				MADQLConsumeToken(state);
			} else {
				MADQLParserFailCurrent(state, @"A derived relation needs an alias.");
				return nil;
			}
			MADQLRelation *relation = [[MADQLRelation alloc] init];
			relation.kind = MADQLRelationKindDerived;
			relation.query = query;
			relation.alias = alias;
			relation.aliasWasExplicit = YES;
			relation.span = MADQLMakeSpan(startToken.startByte, alias.span.endByte);
			return relation;
		}
		MADQLRelation *inner = MADQLParseJoined(state);
		if (inner == nil) return nil;
		if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindRightParen) {
			MADQLParserFailCurrent(state, @"Expected ')' after the parenthesized relation.");
			return nil;
		}
		MADQLSyntaxToken *rightParen = MADQLCurrentToken(state);
		MADQLConsumeToken(state);
		inner.explicitParentheses = YES;
		inner.span = MADQLMakeSpan(startToken.startByte, rightParen.endByte);
		return inner;
	}

	MADQLName *path = MADQLParsePath(state);
	if (path == nil) return nil;
	MADQLRelation *relation = [[MADQLRelation alloc] init];
	relation.kind = MADQLRelationKindTable;
	relation.path = path;
	NSUInteger endByte = path.span.endByte;
	if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"AS")) {
		MADQLConsumeToken(state);
		if (!MADQLTokenIsIdentifier(MADQLCurrentToken(state))) {
			MADQLParserFailCurrent(state, @"Expected a relation alias after AS.");
			return nil;
		}
		MADQLSyntaxToken *aliasToken = MADQLCurrentToken(state);
		MADQLConsumeToken(state);
		relation.alias = MADQLIdentifierFromToken(aliasToken);
		relation.aliasWasExplicit = YES;
		endByte = aliasToken.endByte;
	} else if (MADQLTokenIsIdentifier(MADQLCurrentToken(state)) &&
			   !MADQLTokenStartsSetOperatorAt(state, 0)) {
		MADQLSyntaxToken *aliasToken = MADQLCurrentToken(state);
		if (!aliasToken.quoted &&
			(MADQLASCIIIdentifierEqual(aliasToken.text, @"NATURAL") ||
			 MADQLASCIIIdentifierEqual(aliasToken.text, @"CROSS")) &&
			MADQLTokenIsJoinStartKeyword(MADQLTokenAt(state, 1))) {
			NSString *message = MADQLASCIIIdentifierEqual(aliasToken.text, @"NATURAL")
				? @"NATURAL joins are not supported." : @"CROSS joins are not supported.";
			MADQLParserFail(state, @"E_SYNTAX", @"expected_token", message,
							MADQLSpanForSyntaxToken(aliasToken));
			return nil;
		}
		MADQLConsumeToken(state);
		relation.alias = MADQLIdentifierFromToken(aliasToken);
		relation.aliasWasExplicit = YES;
		endByte = aliasToken.endByte;
	}
	relation.span = MADQLMakeSpan(path.span.startByte, endByte);
	return relation;
}

static MADQLRelation *MADQLParseRelation(MADQLParseState *state) {
	if (!MADQLParserEnter(state)) return nil;
	MADQLRelation *relation = MADQLParseRelationInner(state);
	MADQLParserLeave(state);
	return relation;
}

static MADQLRelation *MADQLParseJoined(MADQLParseState *state) {
	MADQLRelation *left = MADQLParseRelation(state);
	if (left == nil) return nil;
	for (;;) {
		MADQLJoinType joinType = MADQLJoinTypeInner;
		BOOL isJoin = NO;
		if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"JOIN")) {
			MADQLConsumeToken(state);
			joinType = MADQLJoinTypeInner;
			isJoin = YES;
		} else if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"INNER")) {
			MADQLConsumeToken(state);
			if (!MADQLTokenIsKeyword(MADQLCurrentToken(state), @"JOIN")) {
				MADQLParserFailCurrent(state, @"Expected JOIN after INNER.");
				return nil;
			}
			MADQLConsumeToken(state);
			joinType = MADQLJoinTypeInner;
			isJoin = YES;
		} else if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"LEFT")) {
			MADQLConsumeToken(state);
			if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"OUTER")) MADQLConsumeToken(state);
			if (!MADQLTokenIsKeyword(MADQLCurrentToken(state), @"JOIN")) {
				MADQLParserFailCurrent(state, @"Expected JOIN after LEFT.");
				return nil;
			}
			MADQLConsumeToken(state);
			joinType = MADQLJoinTypeLeft;
			isJoin = YES;
		} else if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"RIGHT")) {
			MADQLConsumeToken(state);
			if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"OUTER")) MADQLConsumeToken(state);
			if (!MADQLTokenIsKeyword(MADQLCurrentToken(state), @"JOIN")) {
				MADQLParserFailCurrent(state, @"Expected JOIN after RIGHT.");
				return nil;
			}
			MADQLConsumeToken(state);
			joinType = MADQLJoinTypeRight;
			isJoin = YES;
		} else if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"FULL")) {
			MADQLConsumeToken(state);
			if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"OUTER")) MADQLConsumeToken(state);
			if (!MADQLTokenIsKeyword(MADQLCurrentToken(state), @"JOIN")) {
				MADQLParserFailCurrent(state, @"Expected JOIN after FULL.");
				return nil;
			}
			MADQLConsumeToken(state);
			joinType = MADQLJoinTypeFull;
			isJoin = YES;
		}
		if (!isJoin) break;
		MADQLRelation *right = MADQLParseRelation(state);
		if (right == nil) return nil;
		if (!MADQLTokenIsKeyword(MADQLCurrentToken(state), @"ON")) {
			MADQLParserFailCurrent(state, @"Expected ON after the joined relation.");
			return nil;
		}
		MADQLConsumeToken(state);
		MADQLExpression *onExpression = MADQLParseExpression(state);
		if (onExpression == nil) return nil;
		MADQLRelation *join = [[MADQLRelation alloc] init];
		join.kind = MADQLRelationKindJoin;
		join.left = left;
		join.right = right;
		join.joinType = joinType;
		join.onExpression = onExpression;
		join.span = MADQLMakeSpan(left.span.startByte, onExpression.span.endByte);
		left = join;
	}
	return left;
}

static MADQLWithDefinition *MADQLParseWithDefinition(MADQLParseState *state) {
	if (!MADQLTokenIsIdentifier(MADQLCurrentToken(state))) {
		MADQLParserFailCurrent(state, @"Expected a WITH definition name.");
		return nil;
	}
	MADQLSyntaxToken *nameToken = MADQLCurrentToken(state);
	MADQLConsumeToken(state);
	if (!MADQLTokenIsKeyword(MADQLCurrentToken(state), @"AS")) {
		MADQLParserFailCurrent(state, @"Expected AS after the WITH definition name.");
		return nil;
	}
	MADQLConsumeToken(state);
	if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindLeftParen) {
		MADQLParserFailCurrent(state, @"Expected '(' after AS.");
		return nil;
	}
	MADQLConsumeToken(state);
	MADQLSelectQuery *query = MADQLParseQuery(state);
	if (query == nil) return nil;
	if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindRightParen) {
		MADQLParserFailCurrent(state, @"Expected ')' after the WITH definition query.");
		return nil;
	}
	MADQLSyntaxToken *rightParen = MADQLCurrentToken(state);
	MADQLConsumeToken(state);
	MADQLWithDefinition *definition = [[MADQLWithDefinition alloc] init];
	definition.name = MADQLIdentifierFromToken(nameToken);
	definition.query = query;
	definition.span = MADQLMakeSpan(nameToken.startByte, rightParen.endByte);
	return definition;
}

static MADQLOrderKey *MADQLParseOrderKey(MADQLParseState *state) {
	MADQLName *path = MADQLParsePath(state);
	if (path == nil) return nil;
	MADQLOrderKey *key = [[MADQLOrderKey alloc] init];
	key.name = path;
	key.direction = MADQLOrderDirectionAscending;
	key.nullsPlacement = MADQLNullsPlacementLast;
	NSUInteger endByte = path.span.endByte;
	if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"ASC")) {
		key.direction = MADQLOrderDirectionAscending;
		endByte = MADQLCurrentToken(state).endByte;
		MADQLConsumeToken(state);
	} else if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"DESC")) {
		key.direction = MADQLOrderDirectionDescending;
		endByte = MADQLCurrentToken(state).endByte;
		MADQLConsumeToken(state);
	}
	if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"NULLS")) {
		MADQLConsumeToken(state);
		if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"FIRST")) {
			key.nullsPlacement = MADQLNullsPlacementFirst;
			key.nullsWasExplicit = YES;
			endByte = MADQLCurrentToken(state).endByte;
			MADQLConsumeToken(state);
		} else if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"LAST")) {
			key.nullsPlacement = MADQLNullsPlacementLast;
			key.nullsWasExplicit = YES;
			endByte = MADQLCurrentToken(state).endByte;
			MADQLConsumeToken(state);
		} else {
			MADQLParserFailCurrent(state, @"Expected FIRST or LAST after NULLS.");
			return nil;
		}
	}
	key.span = MADQLMakeSpan(path.span.startByte, endByte);
	return key;
}

static NSArray<MADQLOrderKey *> *MADQLParseKeysList(MADQLParseState *state) {
	MADQLOrderKey *first = MADQLParseOrderKey(state);
	if (first == nil) return nil;
	NSMutableArray<MADQLOrderKey *> *keys = [NSMutableArray arrayWithObject: first];
	while (MADQLCurrentToken(state).kind == MADQLSyntaxTokenKindComma) {
		MADQLConsumeToken(state);
		MADQLOrderKey *key = MADQLParseOrderKey(state);
		if (key == nil) return nil;
		[keys addObject: key];
	}
	return keys;
}

static BOOL MADQLTokenIsSetStart(MADQLSyntaxToken *token) {
	return MADQLTokenIsBareWord(token, @"UNION") ||
		   MADQLTokenIsBareWord(token, @"EXCEPT") ||
		   MADQLTokenIsBareWord(token, @"INTERSECT");
}

/// YES only when the current bare word begins a real set operator (followed by
/// an operand start).  In alias positions an unquoted identifier spelled
/// `union`/`except`/`intersect` remains a valid shorthand alias when no operand
/// follows it (for example `FROM t union` or `SELECT a union FROM t`).
static BOOL MADQLTokenStartsSetOperatorAt(MADQLParseState *state, NSUInteger offset) {
	MADQLSyntaxToken *token = MADQLTokenAt(state, offset);
	if (!MADQLTokenIsSetStart(token)) return NO;
	NSUInteger next = offset + 1;
	MADQLSyntaxToken *candidate = MADQLTokenAt(state, next);
	if (MADQLTokenIsBareWord(candidate, @"ALL") || MADQLTokenIsKeyword(candidate, @"DISTINCT")) {
		next++;
		candidate = MADQLTokenAt(state, next);
	}
	return MADQLTokenIsKeyword(candidate, @"SELECT") ||
		   candidate.kind == MADQLSyntaxTokenKindLeftParen;
}

static MADQLSelectQuery *MADQLParseSelectCore(MADQLParseState *state) {
	NSUInteger startIndex = state.index;
	MADQLSelectQuery *query = [[MADQLSelectQuery alloc] init];
	if (!MADQLTokenIsKeyword(MADQLCurrentToken(state), @"SELECT")) {
		MADQLParserFailCurrent(state, @"Expected SELECT.");
		return nil;
	}
	MADQLConsumeToken(state);
	if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"DISTINCT")) {
		query.distinct = YES;
		MADQLConsumeToken(state);
	}

	MADQLSelectItem *firstItem = MADQLParseSelectItem(state);
	if (firstItem == nil) return nil;
	NSMutableArray<MADQLSelectItem *> *items = [NSMutableArray arrayWithObject: firstItem];
	while (MADQLCurrentToken(state).kind == MADQLSyntaxTokenKindComma) {
		MADQLConsumeToken(state);
		MADQLSelectItem *item = MADQLParseSelectItem(state);
		if (item == nil) return nil;
		[items addObject: item];
	}
	query.selectItems = items;

	if (!MADQLTokenIsKeyword(MADQLCurrentToken(state), @"FROM")) {
		MADQLParserFailCurrent(state, @"Expected FROM.");
		return nil;
	}
	MADQLConsumeToken(state);
	MADQLRelation *fromRelation = MADQLParseJoined(state);
	if (fromRelation == nil) return nil;
	query.fromRelation = fromRelation;

	if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"WHERE")) {
		MADQLConsumeToken(state);
		MADQLExpression *whereExpression = MADQLParseExpression(state);
		if (whereExpression == nil) return nil;
		query.whereExpression = whereExpression;
	}

	if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"GROUP")) {
		MADQLConsumeToken(state);
		if (!MADQLTokenIsKeyword(MADQLCurrentToken(state), @"BY")) {
			MADQLParserFailCurrent(state, @"Expected BY after GROUP.");
			return nil;
		}
		MADQLConsumeToken(state);
		MADQLExpression *first = MADQLParseExpression(state);
		if (first == nil) return nil;
		NSMutableArray<MADQLExpression *> *groups = [NSMutableArray arrayWithObject: first];
		while (MADQLCurrentToken(state).kind == MADQLSyntaxTokenKindComma) {
			MADQLConsumeToken(state);
			MADQLExpression *groupExpression = MADQLParseExpression(state);
			if (groupExpression == nil) return nil;
			[groups addObject: groupExpression];
		}
		query.groupByExpressions = groups;
	}

	if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"HAVING")) {
		MADQLConsumeToken(state);
		MADQLExpression *havingExpression = MADQLParseExpression(state);
		if (havingExpression == nil) return nil;
		query.havingExpression = havingExpression;
	}
	NSUInteger endIndex = state.index;
	if (endIndex > startIndex) {
		MADQLSyntaxToken *firstToken = state.tokens[startIndex];
		MADQLSyntaxToken *lastToken = state.tokens[endIndex - 1];
		query.span = MADQLMakeSpan(firstToken.startByte, lastToken.endByte);
	}
	return query;
}

static MADQLSelectQuery *MADQLParseQueryOperand(MADQLParseState *state, BOOL *outParenthesized) {
	if (outParenthesized) *outParenthesized = NO;
	if (MADQLCurrentToken(state).kind == MADQLSyntaxTokenKindLeftParen) {
		MADQLConsumeToken(state);
		MADQLSelectQuery *inner = MADQLParseQuery(state);
		if (inner == nil) return nil;
		if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindRightParen) {
			MADQLParserFailCurrent(state, @"Expected ')' after the parenthesized query.");
			return nil;
		}
		MADQLConsumeToken(state);
		if (outParenthesized) *outParenthesized = YES;
		return inner;
	}
	return MADQLParseSelectCore(state);
}

static MADQLSpan *MADQLQuerySpan(MADQLSelectQuery *query, MADQLSpan *fallback) {
	if (query != nil && query.span != nil) return query.span;
	return fallback;
}

static MADQLSelectQuery *MADQLParseIntersectExpr(MADQLParseState *state, BOOL *outSingleParenthesized) {
	BOOL parenthesized = NO;
	MADQLSelectQuery *left = MADQLParseQueryOperand(state, &parenthesized);
	if (left == nil) return nil;
	BOOL isCompound = NO;
	while (MADQLTokenIsBareWord(MADQLCurrentToken(state), @"INTERSECT")) {
		MADQLSyntaxToken *operatorToken = MADQLCurrentToken(state);
		MADQLConsumeToken(state);
		if (MADQLTokenIsBareWord(MADQLCurrentToken(state), @"ALL")) {
			MADQLParserFail(state, @"E_UNSUPPORTED", @"unsupported_set_variant",
							@"INTERSECT ALL is not supported.", MADQLSpanForSyntaxToken(MADQLCurrentToken(state)));
			return nil;
		}
		if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"DISTINCT")) MADQLConsumeToken(state);
		BOOL rightParenthesized = NO;
		MADQLSelectQuery *right = MADQLParseQueryOperand(state, &rightParenthesized);
		if (right == nil) return nil;
		MADQLSelectQuery *combined = [[MADQLSelectQuery alloc] init];
		combined.isSetQuery = YES;
		combined.setOperation = MADQLSetOperationIntersect;
		combined.setLeft = left;
		combined.setRight = right;
		MADQLSpan *leftSpan = MADQLQuerySpan(left, MADQLSpanForSyntaxToken(operatorToken));
		MADQLSpan *rightSpan = MADQLQuerySpan(right, leftSpan);
		combined.span = MADQLMakeSpan(leftSpan.startByte, rightSpan.endByte);
		left = combined;
		isCompound = YES;
	}
	if (outSingleParenthesized) *outSingleParenthesized = (!isCompound && parenthesized);
	return left;
}

static MADQLSelectQuery *MADQLParseUnionExpr(MADQLParseState *state, BOOL *outSingleParenthesized) {
	BOOL parenthesized = NO;
	MADQLSelectQuery *left = MADQLParseIntersectExpr(state, &parenthesized);
	if (left == nil) return nil;
	BOOL isCompound = NO;
	while (MADQLTokenIsBareWord(MADQLCurrentToken(state), @"UNION") ||
		   MADQLTokenIsBareWord(MADQLCurrentToken(state), @"EXCEPT")) {
		MADQLSyntaxToken *operatorToken = MADQLCurrentToken(state);
		BOOL isUnion = MADQLTokenIsBareWord(operatorToken, @"UNION");
		MADQLConsumeToken(state);
		MADQLSetOperationKind operation = isUnion ? MADQLSetOperationUnionDistinct : MADQLSetOperationExcept;
		if (MADQLTokenIsBareWord(MADQLCurrentToken(state), @"ALL")) {
			if (isUnion) {
				MADQLConsumeToken(state);
				operation = MADQLSetOperationUnionAll;
			} else {
				MADQLParserFail(state, @"E_UNSUPPORTED", @"unsupported_set_variant",
								@"EXCEPT ALL is not supported.", MADQLSpanForSyntaxToken(MADQLCurrentToken(state)));
				return nil;
			}
		} else if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"DISTINCT")) {
			MADQLConsumeToken(state);
			operation = isUnion ? MADQLSetOperationUnionDistinct : MADQLSetOperationExcept;
		}
		BOOL rightParenthesized = NO;
		MADQLSelectQuery *right = MADQLParseIntersectExpr(state, &rightParenthesized);
		if (right == nil) return nil;
		MADQLSelectQuery *combined = [[MADQLSelectQuery alloc] init];
		combined.isSetQuery = YES;
		combined.setOperation = operation;
		combined.setLeft = left;
		combined.setRight = right;
		MADQLSpan *leftSpan = MADQLQuerySpan(left, MADQLSpanForSyntaxToken(operatorToken));
		MADQLSpan *rightSpan = MADQLQuerySpan(right, leftSpan);
		combined.span = MADQLMakeSpan(leftSpan.startByte, rightSpan.endByte);
		left = combined;
		isCompound = YES;
	}
	if (outSingleParenthesized) *outSingleParenthesized = (!isCompound && parenthesized);
	return left;
}

static MADQLSelectQuery *MADQLParseQueryInner(MADQLParseState *state) {
	NSUInteger startIndex = state.index;
	NSMutableArray<MADQLWithDefinition *> *definitions = [NSMutableArray array];
	if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"WITH")) {
		MADQLConsumeToken(state);
		for (;;) {
			MADQLWithDefinition *definition = MADQLParseWithDefinition(state);
			if (definition == nil) return nil;
			[definitions addObject: definition];
			if (MADQLCurrentToken(state).kind == MADQLSyntaxTokenKindComma) {
				MADQLConsumeToken(state);
				continue;
			}
			break;
		}
	}

	BOOL singleParenthesized = NO;
	MADQLSelectQuery *query = MADQLParseUnionExpr(state, &singleParenthesized);
	if (query == nil) return nil;

	NSArray<MADQLOrderKey *> *reportKeys = @[];
	NSArray<MADQLOrderKey *> *orderKeys = @[];
	if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"REPORT")) {
		MADQLConsumeToken(state);
		if (!MADQLTokenIsKeyword(MADQLCurrentToken(state), @"GROUP")) {
			MADQLParserFailCurrent(state, @"Expected GROUP after REPORT.");
			return nil;
		}
		MADQLConsumeToken(state);
		if (!MADQLTokenIsKeyword(MADQLCurrentToken(state), @"BY")) {
			MADQLParserFailCurrent(state, @"Expected BY after REPORT GROUP.");
			return nil;
		}
		MADQLConsumeToken(state);
		NSArray<MADQLOrderKey *> *keys = MADQLParseKeysList(state);
		if (keys == nil) return nil;
		reportKeys = keys;
	}
	if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"ORDER")) {
		MADQLConsumeToken(state);
		if (!MADQLTokenIsKeyword(MADQLCurrentToken(state), @"BY")) {
			MADQLParserFailCurrent(state, @"Expected BY after ORDER.");
			return nil;
		}
		MADQLConsumeToken(state);
		NSArray<MADQLOrderKey *> *keys = MADQLParseKeysList(state);
		if (keys == nil) return nil;
		orderKeys = keys;
	}
	BOOL hasOuterClauses = (definitions.count > 0 || reportKeys.count > 0 || orderKeys.count > 0);
	if (singleParenthesized) {
		BOOL innerHasClauses = (query.withDefinitions.count > 0 ||
								query.reportGroupByKeys.count > 0 || query.orderByKeys.count > 0);
		if (hasOuterClauses && innerHasClauses) {
			MADQLSelectQuery *wrapper = [[MADQLSelectQuery alloc] init];
			wrapper.isSetQuery = YES;
			wrapper.setOperation = MADQLSetOperationNone;
			wrapper.setLeft = query;
			wrapper.withDefinitions = definitions;
			wrapper.reportGroupByKeys = reportKeys;
			wrapper.orderByKeys = orderKeys;
			query = wrapper;
		} else if (hasOuterClauses) {
			query.withDefinitions = definitions;
			query.reportGroupByKeys = reportKeys;
			query.orderByKeys = orderKeys;
		}
	} else if (query.isSetQuery) {
		query.withDefinitions = definitions;
		query.reportGroupByKeys = reportKeys;
		query.orderByKeys = orderKeys;
	} else {
		query.withDefinitions = definitions;
		query.reportGroupByKeys = reportKeys;
		query.orderByKeys = orderKeys;
	}

	NSUInteger endIndex = state.index;
	if (endIndex > startIndex) {
		MADQLSyntaxToken *firstToken = state.tokens[startIndex];
		MADQLSyntaxToken *lastToken = state.tokens[endIndex - 1];
		query.span = MADQLMakeSpan(firstToken.startByte, lastToken.endByte);
	}
	return query;
}

static MADQLSelectQuery *MADQLParseQuery(MADQLParseState *state) {
	if (!MADQLParserEnter(state)) return nil;
	MADQLSelectQuery *query = MADQLParseQueryInner(state);
	MADQLParserLeave(state);
	return query;
}

static MADQLParameterDeclaration *MADQLParseParameterDeclaration(MADQLParseState *state) {
	MADQLSyntaxToken *parameterToken = MADQLCurrentToken(state);
	MADQLConsumeToken(state);
	if (!MADQLTokenIsIdentifier(MADQLCurrentToken(state))) {
		MADQLParserFailCurrent(state, @"Expected a parameter name.");
		return nil;
	}
	MADQLSyntaxToken *nameToken = MADQLCurrentToken(state);
	if (nameToken.quoted &&
		(!MADQLIsBareIdentifierText(nameToken.text) || MADQLIsReservedKeyword(nameToken.text))) {
		MADQLParserFail(state, @"E_SYNTAX", @"expected_token",
						@"A parameter name must be an ASCII identifier and not a keyword.",
						MADQLSpanForSyntaxToken(nameToken));
		return nil;
	}
	MADQLConsumeToken(state);
	if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindKeyword) {
		MADQLParserFailCurrent(state, @"Expected a parameter type.");
		return nil;
	}
	NSString *typeKeyword = MADQLCurrentToken(state).keyword;
	MADQLParameterTypeKind typeKind = MADQLParameterTypeKindInteger;
	NSUInteger precision = 0;
	NSUInteger scale = 0;
	if ([typeKeyword isEqualToString: @"INTEGER"]) {
		typeKind = MADQLParameterTypeKindInteger;
		MADQLConsumeToken(state);
	} else if ([typeKeyword isEqualToString: @"DECIMAL"]) {
		typeKind = MADQLParameterTypeKindDecimal;
		MADQLConsumeToken(state);
		if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindLeftParen) {
			MADQLParserFailCurrent(state, @"Expected '(' after DECIMAL.");
			return nil;
		}
		MADQLConsumeToken(state);
		if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindInteger) {
			MADQLParserFailCurrent(state, @"Expected a DECIMAL precision.");
			return nil;
		}
		precision = MADQLParseUnsignedIntegerText(MADQLCurrentToken(state).text);
		MADQLConsumeToken(state);
		if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindComma) {
			MADQLParserFailCurrent(state, @"Expected ',' after the DECIMAL precision.");
			return nil;
		}
		MADQLConsumeToken(state);
		if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindInteger) {
			MADQLParserFailCurrent(state, @"Expected a DECIMAL scale.");
			return nil;
		}
		scale = MADQLParseUnsignedIntegerText(MADQLCurrentToken(state).text);
		MADQLConsumeToken(state);
		if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindRightParen) {
			MADQLParserFailCurrent(state, @"Expected ')' after the DECIMAL scale.");
			return nil;
		}
		MADQLConsumeToken(state);
	} else if ([typeKeyword isEqualToString: @"TEXT"]) {
		typeKind = MADQLParameterTypeKindText;
		MADQLConsumeToken(state);
	} else if ([typeKeyword isEqualToString: @"BOOLEAN"]) {
		typeKind = MADQLParameterTypeKindBoolean;
		MADQLConsumeToken(state);
	} else if ([typeKeyword isEqualToString: @"DATE"]) {
		typeKind = MADQLParameterTypeKindDate;
		MADQLConsumeToken(state);
	} else if ([typeKeyword isEqualToString: @"TIME"]) {
		typeKind = MADQLParameterTypeKindTime;
		MADQLConsumeToken(state);
	} else if ([typeKeyword isEqualToString: @"TIMESTAMP"]) {
		typeKind = MADQLParameterTypeKindTimestamp;
		MADQLConsumeToken(state);
	} else if ([typeKeyword isEqualToString: @"TIMESTAMPTZ"]) {
		typeKind = MADQLParameterTypeKindTimestamptz;
		MADQLConsumeToken(state);
	} else {
		MADQLParserFailCurrent(state, @"Expected a parameter type.");
		return nil;
	}
	BOOL nullable = NO;
	if (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"NULL")) {
		nullable = YES;
		MADQLConsumeToken(state);
	}
	if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindSemicolon) {
		MADQLParserFailCurrent(state, @"Expected ';' after the parameter declaration.");
		return nil;
	}
	MADQLSyntaxToken *semicolonToken = MADQLCurrentToken(state);
	MADQLConsumeToken(state);
	MADQLParameterDeclaration *declaration = [[MADQLParameterDeclaration alloc] init];
	declaration.name = MADQLIdentifierFromToken(nameToken);
	declaration.typeKind = typeKind;
	declaration.precision = precision;
	declaration.scale = scale;
	declaration.nullable = nullable;
	declaration.span = MADQLMakeSpan(parameterToken.startByte, semicolonToken.endByte);
	return declaration;
}

MADQLStatementParseResult *MADQLParseStatement(NSString *text) {
	MADQLStatementParseResult *result = [[MADQLStatementParseResult alloc] init];
	NSString *source = text ?: @"";
	NSArray<MADQLDiagnostic *> *lexicalDiagnostics = nil;
	NSArray<MADQLSyntaxToken *> *tokens = MADQLTokenizeStatement(source, &lexicalDiagnostics);
	if (lexicalDiagnostics.count > 0) {
		result.diagnostics = lexicalDiagnostics;
		return result;
	}

	MADQLParseState *state = [[MADQLParseState alloc] init];
	state.tokens = tokens;
	state.index = 0;
	state.diagnostics = [NSMutableArray array];

	MADQLSyntaxToken *firstToken = tokens.firstObject;
	if (firstToken.kind == MADQLSyntaxTokenKindIdentifier && !firstToken.quoted &&
		MADQLASCIIIdentifierEqual(firstToken.text, @"MADQL")) {
		MADQLSyntaxToken *secondToken = MADQLTokenAt(state, 1);
		if (secondToken.kind == MADQLSyntaxTokenKindInteger ||
			secondToken.kind == MADQLSyntaxTokenKindSemicolon) {
			MADQLDiagnostic *diagnostic =
				MADQLMakeDiagnostic(@"E_VERSION", @"unsupported_version",
					@"MADQL has no version header; start directly with SELECT, WITH or PARAMETER.",
					MADQLMakeSpan(firstToken.startByte, secondToken.endByte), @[]);
			result.diagnostics = @[ diagnostic ];
			return result;
		}
	}

	NSMutableArray<MADQLParameterDeclaration *> *parameters = [NSMutableArray array];
	while (MADQLTokenIsKeyword(MADQLCurrentToken(state), @"PARAMETER")) {
		MADQLParameterDeclaration *declaration = MADQLParseParameterDeclaration(state);
		if (declaration == nil) {
			result.diagnostics = [state.diagnostics copy];
			return result;
		}
		[parameters addObject: declaration];
	}

	if (!MADQLTokenIsKeyword(MADQLCurrentToken(state), @"SELECT") &&
		!MADQLTokenIsKeyword(MADQLCurrentToken(state), @"WITH") &&
		MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindLeftParen) {
		MADQLParserFailCurrent(state, @"Expected SELECT, WITH or PARAMETER.");
		result.diagnostics = [state.diagnostics copy];
		return result;
	}

	MADQLSelectQuery *rootQuery = MADQLParseQuery(state);
	if (rootQuery == nil) {
		result.diagnostics = [state.diagnostics copy];
		return result;
	}

	if (MADQLCurrentToken(state).kind == MADQLSyntaxTokenKindSemicolon) {
		MADQLConsumeToken(state);
	}
	if (MADQLCurrentToken(state).kind != MADQLSyntaxTokenKindEnd) {
		MADQLParserFailCurrent(state, @"Unexpected text after the query; only one statement is allowed.");
		result.diagnostics = [state.diagnostics copy];
		return result;
	}

	MADQLStatement *statement = [[MADQLStatement alloc] init];
	statement.parameters = parameters;
	statement.rootQuery = rootQuery;
	statement.sourceText = source;
	if (state.index > 0) {
		MADQLSyntaxToken *first = state.tokens[0];
		MADQLSyntaxToken *last = state.tokens[state.index - 1];
		statement.span = MADQLMakeSpan(first.startByte, last.endByte);
	}
	result.statement = statement;
	result.diagnostics = @[];
	return result;
}

#pragma mark - Canonical printer

@interface MADQLPrintInputInfo : NSObject
@property (strong, nonatomic) MADQLRelation *relation;
@property (copy, nonatomic) NSString *aliasText;
@property (nonatomic) BOOL aliasWasQuoted;
@property (copy, nonatomic) NSString *canonicalAlias;
@property (nonatomic) BOOL explicitAlias;
@property (nonatomic) BOOL isTable;
@property (copy, nonatomic) NSArray<MADQLIdentifier *> *pathComponents;
@end
@implementation MADQLPrintInputInfo
@end

@interface MADQLPrintOutputKey : NSObject
@property (copy, nonatomic) NSString *text;
@property (nonatomic) BOOL quoted;
@property (copy, nonatomic) NSString *canonicalText;
@end
@implementation MADQLPrintOutputKey
@end

@interface MADQLPrintScope : NSObject
@property (strong, nonatomic) MADQLSelectQuery *query;
@property (copy, nonatomic) NSArray<MADQLPrintInputInfo *> *inputs;
@property (copy, nonatomic) NSArray<MADQLPrintOutputKey *> *outputKeys;
@end
@implementation MADQLPrintScope
@end

@interface MADQLPrintSegment : NSObject
@property (nonatomic) MADQLJoinType joinType;
@property (strong, nonatomic) MADQLRelation *right;
@property (strong, nonatomic) MADQLExpression *onExpression;
@end
@implementation MADQLPrintSegment
@end

static NSString *MADQLFoldAliasKey(NSString *text) {
	NSMutableString *folded = [NSMutableString stringWithCapacity: text.length];
	for (NSUInteger index = 0; index < text.length; index++) {
		unichar character = [text characterAtIndex: index];
		if (character >= 'a' && character <= 'z') character = (unichar)(character - ('a' - 'A'));
		[folded appendString: [NSString stringWithCharacters: &character length: 1]];
	}
	return folded;
}

static void MADQLCollectRelationInputs(MADQLRelation *relation, NSMutableArray<MADQLRelation *> *output) {
	if (relation == nil) return;
	if (relation.kind == MADQLRelationKindJoin) {
		MADQLCollectRelationInputs(relation.left, output);
		MADQLCollectRelationInputs(relation.right, output);
	} else {
		[output addObject: relation];
	}
}

static BOOL MADQLComponentMatchesAlias(MADQLIdentifier *component, NSString *aliasText) {
	if (component == nil || aliasText == nil) return NO;
	if (component.quoted) return [component.text isEqualToString: aliasText];
	return MADQLASCIIIdentifierEqual(component.text, aliasText);
}

static BOOL MADQLComponentMatchesPathComponent(MADQLIdentifier *reference, MADQLIdentifier *pathComponent) {
	if (reference == nil || pathComponent == nil) return NO;
	if (reference.quoted) return [reference.text isEqualToString: pathComponent.text];
	return MADQLASCIIIdentifierEqual(reference.text, pathComponent.text);
}

static MADQLPrintScope *MADQLBuildPrintScope(MADQLSelectQuery *query) {
	MADQLPrintScope *scope = [[MADQLPrintScope alloc] init];
	scope.query = query;
	NSMutableArray<MADQLRelation *> *relations = [NSMutableArray array];
	MADQLCollectRelationInputs(query.fromRelation, relations);

	NSMutableSet<NSString *> *usedAliasKeys = [NSMutableSet set];
	for (MADQLRelation *relation in relations) {
		if (relation.kind == MADQLRelationKindTable) {
			if (relation.alias != nil) {
				[usedAliasKeys addObject: MADQLFoldAliasKey(relation.alias.text)];
			} else if (relation.effectiveAlias.length > 0) {
				[usedAliasKeys addObject: MADQLFoldAliasKey(relation.effectiveAlias)];
			}
		} else if (relation.kind == MADQLRelationKindDerived) {
			NSString *name = relation.alias.text;
			if (name == nil || name.length == 0) name = relation.effectiveAlias;
			if (name == nil || name.length == 0) name = @"derived";
			[usedAliasKeys addObject: MADQLFoldAliasKey(name)];
		}
	}

	NSMutableArray<MADQLPrintInputInfo *> *inputs = [NSMutableArray array];
	for (MADQLRelation *relation in relations) {
		MADQLPrintInputInfo *info = [[MADQLPrintInputInfo alloc] init];
		info.relation = relation;
		if (relation.kind == MADQLRelationKindTable) {
			info.isTable = YES;
			info.pathComponents = relation.path.components ?: @[];
			if (relation.alias != nil) {
				info.aliasText = relation.alias.text;
				info.aliasWasQuoted = relation.alias.quoted;
				info.explicitAlias = YES;
			} else if (relation.effectiveAlias.length > 0) {
				NSString *effectiveAlias = relation.effectiveAlias ?: @"";
				info.aliasText = effectiveAlias;
				info.aliasWasQuoted = NO;
				MADQLIdentifier *last = info.pathComponents.lastObject;
				if (last != nil && [last.text isEqualToString: effectiveAlias]) {
					info.aliasWasQuoted = last.quoted;
				}
				info.explicitAlias = relation.aliasWasExplicit;
			} else {
				MADQLIdentifier *last = info.pathComponents.lastObject;
				NSString *base = last.text ?: @"table";
				NSString *candidate = base;
				NSUInteger suffix = 2;
				while ([usedAliasKeys containsObject: MADQLFoldAliasKey(candidate)]) {
					candidate = [NSString stringWithFormat: @"%@_%lu", base, (unsigned long)suffix];
					suffix += 1;
				}
				[usedAliasKeys addObject: MADQLFoldAliasKey(candidate)];
				info.aliasText = candidate;
				info.aliasWasQuoted = last ? last.quoted : NO;
				info.explicitAlias = NO;
			}
			info.canonicalAlias = MADQLCanonicalIdentifier(info.aliasText, info.aliasWasQuoted);
		} else if (relation.kind == MADQLRelationKindDerived) {
			info.isTable = NO;
			info.pathComponents = @[];
			NSString *name = relation.alias.text;
			BOOL quoted = relation.alias.quoted;
			if (name == nil || name.length == 0) {
				name = relation.effectiveAlias.length > 0 ? relation.effectiveAlias : @"derived";
				quoted = NO;
			}
			info.aliasText = name;
			info.aliasWasQuoted = quoted;
			info.explicitAlias = YES;
			info.canonicalAlias = MADQLCanonicalIdentifier(name, quoted);
		} else {
			continue;
		}
		[inputs addObject: info];
	}
	scope.inputs = inputs;

	NSMutableArray<MADQLPrintOutputKey *> *outputKeys = [NSMutableArray array];
	MADQLSelectQuery *selectOwner = query;
	while (selectOwner.isSetQuery && selectOwner.setLeft != nil) selectOwner = selectOwner.setLeft;
	NSArray<MADQLSelectItem *> *scopeItems = query.selectItems.count > 0 ? query.selectItems : selectOwner.selectItems;
	for (MADQLSelectItem *item in scopeItems) {
		if (item.kind != MADQLSelectItemKindExpression) continue;
		MADQLIdentifier *itemAlias = item.alias;
		if (itemAlias != nil) {
			MADQLPrintOutputKey *key = [[MADQLPrintOutputKey alloc] init];
			key.text = itemAlias.text;
			key.quoted = itemAlias.quoted;
			key.canonicalText = MADQLCanonicalIdentifier(itemAlias.text ?: @"", itemAlias.quoted);
			[outputKeys addObject: key];
		} else if (item.expression.kind == MADQLExpressionKindReference &&
				   item.expression.name.components.count > 0) {
			MADQLIdentifier *last = item.expression.name.components.lastObject;
			MADQLPrintOutputKey *key = [[MADQLPrintOutputKey alloc] init];
			key.text = last.text;
			key.quoted = last.quoted;
			key.canonicalText = MADQLCanonicalIdentifier(last.text, last.quoted);
			[outputKeys addObject: key];
		}
	}
	scope.outputKeys = outputKeys;
	return scope;
}

static BOOL MADQLScopeAliasWasQuoted(MADQLPrintScope *scope, NSString *aliasText) {
	if (aliasText == nil) return NO;
	for (MADQLPrintInputInfo *info in scope.inputs) {
		if ([info.aliasText isEqualToString: aliasText]) return info.aliasWasQuoted;
	}
	for (MADQLPrintInputInfo *info in scope.inputs) {
		if (MADQLASCIIIdentifierEqual(info.aliasText, aliasText)) return info.aliasWasQuoted;
	}
	return NO;
}

static BOOL MADQLScopeOutputWasQuoted(MADQLPrintScope *scope, NSString *keyText) {
	if (keyText == nil) return NO;
	for (MADQLPrintOutputKey *key in scope.outputKeys) {
		if ([key.text isEqualToString: keyText]) return key.quoted;
	}
	for (MADQLPrintOutputKey *key in scope.outputKeys) {
		if (MADQLASCIIIdentifierEqual(key.text, keyText)) return key.quoted;
	}
	return NO;
}

static BOOL MADQLNameWasQuotedForText(MADQLName *name, NSString *text) {
	if (name == nil || text == nil) return NO;
	for (MADQLIdentifier *component in name.components) {
		if ([component.text isEqualToString: text]) return component.quoted;
	}
	for (MADQLIdentifier *component in name.components) {
		if (MADQLASCIIIdentifierEqual(component.text, text)) return component.quoted;
	}
	return NO;
}

static NSString *MADQLCanonicalNameText(MADQLName *name) {
	NSMutableString *text = [NSMutableString string];
	BOOL first = YES;
	for (MADQLIdentifier *component in name.components) {
		if (!first) [text appendString: @"."];
		first = NO;
		[text appendString: MADQLCanonicalIdentifier(component.text, component.quoted)];
	}
	return [text copy];
}

static NSString *MADQLCanonicalTablePath(MADQLName *name) {
	return MADQLCanonicalNameText(name);
}

static NSString *MADQLResolveReferenceName(MADQLName *name, MADQLPrintScope *scope);

static NSString *MADQLBoundInputFieldText(NSString *alias, NSString *field,
										  MADQLPrintScope *scope, MADQLName *name) {
	for (MADQLPrintInputInfo *info in scope.inputs) {
		if (MADQLASCIIIdentifierEqual(info.aliasText, alias)) {
			// A bound reference to an unaliased table uses its implicit alias;
			// print the same source-qualified or implicit form as the unbound
			// canonical printer so bound and stored canonical text agree.
			if (!info.explicitAlias) {
				return MADQLResolveReferenceName(name, scope);
			}
			break;
		}
	}
	BOOL aliasQuoted = MADQLScopeAliasWasQuoted(scope, alias);
	BOOL fieldQuoted = MADQLNameWasQuotedForText(name, field);
	return [NSString stringWithFormat: @"%@.%@",
		MADQLCanonicalIdentifier(alias, aliasQuoted),
		MADQLCanonicalIdentifier(field, fieldQuoted)];
}

static NSString *MADQLResolveReferenceName(MADQLName *name, MADQLPrintScope *scope) {
	NSArray<MADQLIdentifier *> *components = name.components;
	if (components.count == 0) return @"";
	if (scope != nil && components.count >= 2) {
		MADQLIdentifier *firstComponent = components.firstObject;
		for (MADQLPrintInputInfo *info in scope.inputs) {
			if (MADQLComponentMatchesAlias(firstComponent, info.aliasText)) {
				NSMutableString *text = [NSMutableString stringWithString: info.canonicalAlias];
				for (NSUInteger index = 1; index < components.count; index++) {
					MADQLIdentifier *component = components[index];
					[text appendFormat: @".%@", MADQLCanonicalIdentifier(component.text, component.quoted)];
				}
				return [text copy];
			}
		}
		for (MADQLPrintInputInfo *info in scope.inputs) {
			if (!info.isTable || info.explicitAlias || info.pathComponents.count == 0) continue;
			if (components.count <= info.pathComponents.count) continue;
			BOOL matches = YES;
			for (NSUInteger index = 0; index < info.pathComponents.count; index++) {
				if (!MADQLComponentMatchesPathComponent(components[index], info.pathComponents[index])) {
					matches = NO;
					break;
				}
			}
			if (matches) {
				return MADQLCanonicalNameText(name);
			}
		}
	}
	if (scope != nil && components.count == 1 && scope.inputs.count == 1) {
		MADQLPrintInputInfo *info = scope.inputs.firstObject;
		MADQLIdentifier *component = components.firstObject;
		return [NSString stringWithFormat: @"%@.%@",
			info.canonicalAlias,
			MADQLCanonicalIdentifier(component.text, component.quoted)];
	}
	return MADQLCanonicalNameText(name);
}

static MADQLPrintOutputKey *MADQLMatchingOutputKey(MADQLIdentifier *component, MADQLPrintScope *scope) {
	if (component == nil || scope == nil) return nil;
	for (MADQLPrintOutputKey *key in scope.outputKeys) {
		if (component.quoted) {
			if ([component.text isEqualToString: key.text]) return key;
		} else {
			if (MADQLASCIIIdentifierEqual(component.text, key.text)) return key;
		}
	}
	return nil;
}

static NSString *MADQLOrderKeyText(MADQLOrderKey *key, MADQLPrintScope *scope) {
	NSString *base = nil;
	MADQLName *name = key.name;
	if (key.referenceBindingKind == MADQLReferenceBindingKindInputField &&
		key.boundInputAlias.length > 0 && key.boundFieldName.length > 0) {
		base = MADQLBoundInputFieldText(key.boundInputAlias, key.boundFieldName, scope, name);
	} else if (key.referenceBindingKind == MADQLReferenceBindingKindOutputKey &&
			   key.boundOutputKey.length > 0) {
		NSString *boundOutputKey = key.boundOutputKey ?: @"";
		BOOL quoted = MADQLScopeOutputWasQuoted(scope, boundOutputKey);
		if (!quoted) quoted = MADQLNameWasQuotedForText(name, boundOutputKey);
		base = MADQLCanonicalIdentifier(boundOutputKey, quoted);
	} else if (name != nil && name.components.count == 1) {
		MADQLIdentifier *component = name.components.firstObject;
		MADQLPrintOutputKey *matching = MADQLMatchingOutputKey(component, scope);
		if (matching != nil) {
			base = matching.canonicalText;
		} else if (scope.inputs.count == 1) {
			MADQLPrintInputInfo *info = scope.inputs.firstObject;
			base = [NSString stringWithFormat: @"%@.%@",
				info.canonicalAlias,
				MADQLCanonicalIdentifier(component.text, component.quoted)];
		} else {
			base = MADQLCanonicalIdentifier(component.text, component.quoted);
		}
	} else if (name != nil && name.components.count > 1) {
		base = MADQLResolveReferenceName(name, scope);
	} else {
		base = @"";
	}
	NSMutableString *text = [NSMutableString stringWithString: base ?: @""];
	if (key.direction == MADQLOrderDirectionDescending) {
		[text appendString: @" DESC"];
	} else {
		[text appendString: @" ASC"];
	}
	if (key.nullsPlacement == MADQLNullsPlacementFirst) {
		[text appendString: @" NULLS FIRST"];
	}
	return [text copy];
}

static NSString *MADQLExpressionText(MADQLExpression *expression, MADQLPrintScope *scope);

static NSUInteger MADQLExpressionPrecedence(MADQLExpression *expression) {
	switch (expression.kind) {
		case MADQLExpressionKindLogical:
			return expression.operation == MADQLExpressionOperatorOr || expression.operation == MADQLExpressionOperatorAnd
				? (expression.operation == MADQLExpressionOperatorOr ? 1 : 2) : 2;
		case MADQLExpressionKindNot:
			return 3;
		case MADQLExpressionKindComparison:
		case MADQLExpressionKindIsNull:
		case MADQLExpressionKindInList:
		case MADQLExpressionKindBetween:
		case MADQLExpressionKindLike:
			return 4;
		case MADQLExpressionKindBinary:
			if (expression.operation == MADQLExpressionOperatorMultiply ||
				expression.operation == MADQLExpressionOperatorDivide ||
				expression.operation == MADQLExpressionOperatorRemainder) return 6;
			return 5;
		case MADQLExpressionKindUnary:
			return 7;
		default:
			return 8;
	}
}

static NSString *MADQLExpressionTextWithContext(MADQLExpression *expression, MADQLPrintScope *scope,
												NSUInteger parentPrecedence, BOOL isRight,
												BOOL parentIsLogical, MADQLExpressionOperator parentOperation) {
	NSString *text = MADQLExpressionText(expression, scope);
	if (parentPrecedence == 0) return text;
	NSUInteger own = MADQLExpressionPrecedence(expression);
	BOOL parentheses = NO;
	if (own < parentPrecedence) parentheses = YES;
	else if (own == parentPrecedence && isRight) parentheses = YES;
	if (parentIsLogical && expression.kind == MADQLExpressionKindLogical &&
		expression.operation != parentOperation) parentheses = YES;
	return parentheses ? [NSString stringWithFormat: @"(%@)", text] : text;
}

static NSString *MADQLFormatSumOperand(MADQLExpression *expression, MADQLPrintScope *scope) {
	NSString *text = MADQLExpressionText(expression, scope);
	if (MADQLExpressionPrecedence(expression) < 5) {
		return [NSString stringWithFormat: @"(%@)", text];
	}
	return text;
}

static NSString *MADQLEscapeStringLiteral(NSString *content) {
	NSMutableString *escaped = [(content ?: @"") mutableCopy];
	[escaped replaceOccurrencesOfString: @"'"
							 withString: @"''"
								options: 0
								  range: NSMakeRange(0, escaped.length)];
	return escaped;
}

static NSString *MADQLAggregateName(MADQLAggregateKind kind) {
	switch (kind) {
		case MADQLAggregateKindCount: return @"COUNT";
		case MADQLAggregateKindSum: return @"SUM";
		case MADQLAggregateKindMin: return @"MIN";
		case MADQLAggregateKindMax: return @"MAX";
		case MADQLAggregateKindAverage: return @"AVG";
	}
	return @"COUNT";
}

static NSString *MADQLComparisonOperatorText(MADQLExpressionOperator operation) {
	switch (operation) {
		case MADQLExpressionOperatorEqual: return @"=";
		case MADQLExpressionOperatorNotEqual: return @"<>";
		case MADQLExpressionOperatorLessThan: return @"<";
		case MADQLExpressionOperatorLessThanOrEqual: return @"<=";
		case MADQLExpressionOperatorGreaterThan: return @">";
		case MADQLExpressionOperatorGreaterThanOrEqual: return @">=";
		default: return @"=";
	}
}

static NSString *MADQLExpressionText(MADQLExpression *expression, MADQLPrintScope *scope) {
	if (expression == nil) return @"";
	switch (expression.kind) {
		case MADQLExpressionKindReference: {
			if (expression.referenceBindingKind == MADQLReferenceBindingKindInputField &&
				expression.boundInputAlias.length > 0 && expression.boundFieldName.length > 0) {
				return MADQLBoundInputFieldText(expression.boundInputAlias, expression.boundFieldName,
												scope, expression.name);
			}
			if (expression.referenceBindingKind == MADQLReferenceBindingKindOutputKey &&
				expression.boundOutputKey.length > 0) {
				NSString *boundOutputKey = expression.boundOutputKey ?: @"";
				BOOL quoted = MADQLScopeOutputWasQuoted(scope, boundOutputKey);
				if (!quoted) quoted = MADQLNameWasQuotedForText(expression.name, boundOutputKey);
				return MADQLCanonicalIdentifier(boundOutputKey, quoted);
			}
			return MADQLResolveReferenceName(expression.name, scope);
		}
		case MADQLExpressionKindParameter:
			return [@":" stringByAppendingString: expression.parameterName ?: @""];
		case MADQLExpressionKindLiteral: {
			switch (expression.literalKind) {
				case MADQLLiteralKindNull:
					return @"NULL";
				case MADQLLiteralKindInteger:
				case MADQLLiteralKindDecimal:
					return expression.literalText ?: @"0";
				case MADQLLiteralKindString:
					return [NSString stringWithFormat: @"'%@'",
						MADQLEscapeStringLiteral(expression.literalText)];
				case MADQLLiteralKindBoolean:
					return expression.literalBoolean ? @"TRUE" : @"FALSE";
				case MADQLLiteralKindDate:
					return [NSString stringWithFormat: @"DATE '%@'",
						MADQLEscapeStringLiteral(expression.literalText)];
				case MADQLLiteralKindTime:
					return [NSString stringWithFormat: @"TIME '%@'",
						MADQLEscapeStringLiteral(expression.literalText)];
				case MADQLLiteralKindTimestamp:
					return [NSString stringWithFormat: @"TIMESTAMP '%@'",
						MADQLEscapeStringLiteral(expression.literalText)];
				case MADQLLiteralKindTimestamptz:
					return [NSString stringWithFormat: @"TIMESTAMPTZ '%@'",
						MADQLEscapeStringLiteral(expression.literalText)];
			}
			return @"NULL";
		}
		case MADQLExpressionKindUnary: {
			NSString *sign = expression.operation == MADQLExpressionOperatorUnaryPlus ? @"+" : @"-";
			NSString *operand = MADQLExpressionText(expression.operand, scope);
			if (MADQLExpressionPrecedence(expression.operand) <= 7) {
				operand = [NSString stringWithFormat: @"(%@)", operand];
			}
			return [sign stringByAppendingString: operand];
		}
		case MADQLExpressionKindBinary: {
			NSUInteger precedence = MADQLExpressionPrecedence(expression);
			NSString *left = MADQLExpressionTextWithContext(expression.left, scope, precedence, NO, NO, MADQLExpressionOperatorNone);
			NSString *right = MADQLExpressionTextWithContext(expression.right, scope, precedence, YES, NO, MADQLExpressionOperatorNone);
			NSString *symbol = @"+";
			switch (expression.operation) {
				case MADQLExpressionOperatorAdd: symbol = @"+"; break;
				case MADQLExpressionOperatorSubtract: symbol = @"-"; break;
				case MADQLExpressionOperatorMultiply: symbol = @"*"; break;
				case MADQLExpressionOperatorDivide: symbol = @"/"; break;
				case MADQLExpressionOperatorRemainder: symbol = @"%"; break;
				default: break;
			}
			return [NSString stringWithFormat: @"%@ %@ %@", left, symbol, right];
		}
		case MADQLExpressionKindComparison: {
			NSString *left = MADQLFormatSumOperand(expression.left, scope);
			NSString *right = MADQLFormatSumOperand(expression.right, scope);
			return [NSString stringWithFormat: @"%@ %@ %@", left, MADQLComparisonOperatorText(expression.operation), right];
		}
		case MADQLExpressionKindLogical: {
			NSUInteger precedence = MADQLExpressionPrecedence(expression);
			NSString *left = MADQLExpressionTextWithContext(expression.left, scope, precedence, NO, YES, expression.operation);
			NSString *right = MADQLExpressionTextWithContext(expression.right, scope, precedence, YES, YES, expression.operation);
			NSString *symbol = expression.operation == MADQLExpressionOperatorOr ? @"OR" : @"AND";
			return [NSString stringWithFormat: @"%@ %@ %@", left, symbol, right];
		}
		case MADQLExpressionKindNot: {
			NSString *operand = MADQLExpressionText(expression.operand, scope);
			if (MADQLExpressionPrecedence(expression.operand) < 3) {
				operand = [NSString stringWithFormat: @"(%@)", operand];
			}
			return [@"NOT " stringByAppendingString: operand];
		}
		case MADQLExpressionKindIsNull: {
			NSString *operand = MADQLFormatSumOperand(expression.operand, scope);
			return [NSString stringWithFormat: @"%@ %@", operand,
				expression.operation == MADQLExpressionOperatorIsNotNull ? @"IS NOT NULL" : @"IS NULL"];
		}
		case MADQLExpressionKindInList: {
			NSString *operand = MADQLFormatSumOperand(expression.operand, scope);
			NSMutableArray<NSString *> *arguments = [NSMutableArray array];
			for (MADQLExpression *argument in expression.arguments) {
				[arguments addObject: MADQLExpressionText(argument, scope)];
			}
			return [NSString stringWithFormat: @"%@ %@ (%@)", operand,
				expression.operation == MADQLExpressionOperatorNotIn ? @"NOT IN" : @"IN",
				[arguments componentsJoinedByString: @", "]];
		}
		case MADQLExpressionKindBetween: {
			NSString *operand = MADQLFormatSumOperand(expression.operand, scope);
			NSString *lower = MADQLFormatSumOperand(expression.left, scope);
			NSString *upper = MADQLFormatSumOperand(expression.right, scope);
			return [NSString stringWithFormat: @"%@ %@ %@ AND %@", operand,
				expression.operation == MADQLExpressionOperatorNotBetween ? @"NOT BETWEEN" : @"BETWEEN",
				lower, upper];
		}
		case MADQLExpressionKindLike: {
			NSString *left = MADQLFormatSumOperand(expression.left, scope);
			NSString *right = MADQLFormatSumOperand(expression.right, scope);
			return [NSString stringWithFormat: @"%@ %@ %@", left,
				expression.operation == MADQLExpressionOperatorNotLike ? @"NOT LIKE" : @"LIKE", right];
		}
		case MADQLExpressionKindAggregate: {
			NSString *name = MADQLAggregateName(expression.aggregateKind);
			if (expression.aggregateStar) {
				return [NSString stringWithFormat: @"%@(*)", name];
			}
			NSString *argument = MADQLExpressionText(expression.operand, scope);
			if (expression.aggregateDistinct) {
				return [NSString stringWithFormat: @"%@(DISTINCT %@)", name, argument];
			}
			return [NSString stringWithFormat: @"%@(%@)", name, argument];
		}
		case MADQLExpressionKindCoalesce: {
			NSMutableArray<NSString *> *arguments = [NSMutableArray array];
			for (MADQLExpression *argument in expression.arguments) {
				[arguments addObject: MADQLExpressionText(argument, scope)];
			}
			return [NSString stringWithFormat: @"COALESCE(%@)", [arguments componentsJoinedByString: @", "]];
		}
		case MADQLExpressionKindCase: {
			NSMutableString *text = [NSMutableString stringWithString: @"CASE"];
			NSUInteger count = expression.arguments.count;
			for (NSUInteger index = 0; index + 1 < count; index += 2) {
				MADQLExpression *whenExpression = expression.arguments[index];
				MADQLExpression *thenExpression = expression.arguments[index + 1];
				[text appendFormat: @" WHEN %@ THEN %@",
					MADQLExpressionText(whenExpression, scope),
					MADQLExpressionText(thenExpression, scope)];
			}
			if (expression.elseExpression != nil) {
				[text appendFormat: @" ELSE %@", MADQLExpressionText(expression.elseExpression, scope)];
			}
			[text appendString: @" END"];
			return [text copy];
		}
		case MADQLExpressionKindFunction: {
			NSMutableArray<NSString *> *arguments = [NSMutableArray array];
			for (MADQLExpression *argument in expression.arguments) {
				[arguments addObject: MADQLExpressionText(argument, scope)];
			}
			return [NSString stringWithFormat: @"%@(%@)",
				MADQLScalarFunctionName(expression.scalarFunction),
				[arguments componentsJoinedByString: @", "]];
		}
		case MADQLExpressionKindCast: {
			NSString *operand = MADQLExpressionText(expression.operand, scope);
			return [NSString stringWithFormat: @"CAST(%@ AS %@)", operand,
				MADQLTypeTextForCast(expression.castTypeKind, expression.castPrecision, expression.castScale)];
		}
	}
	return @"";
}

static void MADQLAddLine(NSMutableArray<NSString *> *lines, NSUInteger indent, NSString *text) {
	if (text.length == 0) {
		[lines addObject: @""];
		return;
	}
	NSMutableString *line = [NSMutableString stringWithCapacity: indent + text.length];
	for (NSUInteger index = 0; index < indent; index++) [line appendString: @" "];
	[line appendString: text];
	[lines addObject: [line copy]];
}

static NSString *MADQLJoinKeyword(MADQLJoinType joinType) {
	switch (joinType) {
		case MADQLJoinTypeInner: return @"INNER JOIN";
		case MADQLJoinTypeLeft: return @"LEFT OUTER JOIN";
		case MADQLJoinTypeRight: return @"RIGHT OUTER JOIN";
		case MADQLJoinTypeFull: return @"FULL OUTER JOIN";
	}
	return @"INNER JOIN";
}

static MADQLPrintInputInfo *MADQLInputInfoForRelation(MADQLPrintScope *scope, MADQLRelation *relation) {
	for (MADQLPrintInputInfo *info in scope.inputs) {
		if (info.relation == relation) return info;
	}
	return nil;
}

static NSString *MADQLTableRelationText(MADQLRelation *relation, MADQLPrintScope *scope) {
	MADQLPrintInputInfo *info = MADQLInputInfoForRelation(scope, relation);
	// An unaliased physical table keeps its written path alone.  Printing an
	// implicit `AS <basename>` makes the canonical text treat the relation as
	// explicitly aliased on reparse, so a source-qualified reference such as
	// `source.table.field` would no longer bind as a full table path.
	if (info != nil && !info.explicitAlias) {
		return MADQLCanonicalTablePath(relation.path);
	}
	if (info == nil && relation.alias == nil && !relation.aliasWasExplicit) {
		return MADQLCanonicalTablePath(relation.path);
	}
	NSString *alias = info ? info.canonicalAlias : MADQLCanonicalIdentifier(@"table", NO);
	return [NSString stringWithFormat: @"%@ AS %@", MADQLCanonicalTablePath(relation.path), alias];
}

static NSString *MADQLDerivedRelationAliasText(MADQLRelation *relation, MADQLPrintScope *scope) {
	MADQLPrintInputInfo *info = MADQLInputInfoForRelation(scope, relation);
	if (info) return info.canonicalAlias;
	NSString *name = relation.alias.text ?: (relation.effectiveAlias ?: @"derived");
	return MADQLCanonicalIdentifier(name, relation.alias ? relation.alias.quoted : NO);
}

static void MADQLEmitSelectQuery(MADQLSelectQuery *query, NSUInteger indent, NSMutableArray<NSString *> *lines);

static MADQLRelation *MADQLFlattenJoinChain(MADQLRelation *relation, BOOL ignoreOwnParentheses,
											NSMutableArray<MADQLPrintSegment *> *segments) {
	if (relation == nil || relation.kind != MADQLRelationKindJoin) return relation;
	if (!ignoreOwnParentheses && relation.explicitParentheses) return relation;
	MADQLRelation *base = relation.left;
	if (base != nil && base.kind == MADQLRelationKindJoin && !base.explicitParentheses) {
		base = MADQLFlattenJoinChain(base, NO, segments);
	}
	MADQLPrintSegment *segment = [[MADQLPrintSegment alloc] init];
	segment.joinType = relation.joinType;
	segment.right = relation.right;
	segment.onExpression = relation.onExpression;
	[segments addObject: segment];
	return base;
}

static void MADQLEmitRelationUnit(MADQLRelation *relation, MADQLPrintScope *scope,
								  NSUInteger indent, NSMutableArray<NSString *> *lines,
								  BOOL includeFromPrefix);
static void MADQLEmitParenthesizedRelation(MADQLRelation *relation, MADQLPrintScope *scope,
										   NSUInteger indent, NSMutableArray<NSString *> *lines);

static void MADQLEmitDerivedBlock(MADQLRelation *relation, MADQLPrintScope *scope,
								  NSUInteger indent, NSMutableArray<NSString *> *lines) {
	MADQLAddLine(lines, indent, @"(");
	if (relation.query != nil) MADQLEmitSelectQuery(relation.query, indent + 4, lines);
	MADQLAddLine(lines, indent, [NSString stringWithFormat: @") AS %@",
		MADQLDerivedRelationAliasText(relation, scope)]);
}

static void MADQLEmitJoinedStructure(MADQLRelation *relation, MADQLPrintScope *scope,
									 NSUInteger indent, NSMutableArray<NSString *> *lines,
									 BOOL ignoreOwnParentheses, BOOL includeFromPrefix) {
	NSMutableArray<MADQLPrintSegment *> *segments = [NSMutableArray array];
	MADQLRelation *base = MADQLFlattenJoinChain(relation, ignoreOwnParentheses, segments);
	if (includeFromPrefix) {
		if (base != nil && base.kind == MADQLRelationKindTable && !base.explicitParentheses) {
			MADQLAddLine(lines, indent, [@"FROM " stringByAppendingString: MADQLTableRelationText(base, scope)]);
		} else if (base != nil && base.kind == MADQLRelationKindDerived && !base.explicitParentheses) {
			MADQLAddLine(lines, indent, @"FROM");
			MADQLEmitDerivedBlock(base, scope, indent, lines);
		} else {
			MADQLAddLine(lines, indent, @"FROM");
			if (base != nil) MADQLEmitParenthesizedRelation(base, scope, indent, lines);
		}
	} else {
		MADQLEmitRelationUnit(base, scope, indent, lines, NO);
	}
	for (MADQLPrintSegment *segment in segments) {
		MADQLRelation *right = segment.right;
		NSString *keyword = MADQLJoinKeyword(segment.joinType);
		if (right != nil && right.kind == MADQLRelationKindTable && !right.explicitParentheses) {
			MADQLAddLine(lines, indent, [NSString stringWithFormat: @"%@ %@", keyword, MADQLTableRelationText(right, scope)]);
		} else if (right != nil && right.kind == MADQLRelationKindDerived && !right.explicitParentheses) {
			MADQLAddLine(lines, indent, keyword);
			MADQLEmitDerivedBlock(right, scope, indent, lines);
		} else {
			MADQLAddLine(lines, indent, keyword);
			if (right != nil) MADQLEmitParenthesizedRelation(right, scope, indent, lines);
		}
		if (segment.onExpression != nil) {
			MADQLAddLine(lines, indent + 4, [@"ON " stringByAppendingString:
				MADQLExpressionText(segment.onExpression, scope)]);
		}
	}
}

static void MADQLEmitRelationUnit(MADQLRelation *relation, MADQLPrintScope *scope,
								  NSUInteger indent, NSMutableArray<NSString *> *lines,
								  BOOL includeFromPrefix) {
	if (relation == nil) return;
	if (relation.kind == MADQLRelationKindTable && !relation.explicitParentheses) {
		NSString *text = includeFromPrefix
			? [@"FROM " stringByAppendingString: MADQLTableRelationText(relation, scope)]
			: MADQLTableRelationText(relation, scope);
		MADQLAddLine(lines, indent, text);
		return;
	}
	if (relation.kind == MADQLRelationKindDerived && !relation.explicitParentheses) {
		if (includeFromPrefix) MADQLAddLine(lines, indent, @"FROM");
		MADQLEmitDerivedBlock(relation, scope, indent, lines);
		return;
	}
	if (includeFromPrefix) MADQLAddLine(lines, indent, @"FROM");
	MADQLEmitParenthesizedRelation(relation, scope, indent, lines);
}

static void MADQLEmitParenthesizedRelation(MADQLRelation *relation, MADQLPrintScope *scope,
										   NSUInteger indent, NSMutableArray<NSString *> *lines) {
	MADQLAddLine(lines, indent, @"(");
	if (relation.kind == MADQLRelationKindJoin) {
		MADQLEmitJoinedStructure(relation, scope, indent + 4, lines, YES, NO);
	} else if (relation.kind == MADQLRelationKindTable) {
		MADQLAddLine(lines, indent + 4, MADQLTableRelationText(relation, scope));
	} else if (relation.kind == MADQLRelationKindDerived) {
		MADQLEmitDerivedBlock(relation, scope, indent + 4, lines);
	}
	MADQLAddLine(lines, indent, @")");
}

static void MADQLEmitFromClause(MADQLRelation *relation, MADQLPrintScope *scope,
								NSUInteger indent, NSMutableArray<NSString *> *lines) {
	if (relation == nil) return;
	if (relation.kind == MADQLRelationKindJoin && !relation.explicitParentheses) {
		MADQLEmitJoinedStructure(relation, scope, indent, lines, NO, YES);
	} else {
		MADQLEmitRelationUnit(relation, scope, indent, lines, YES);
	}
}

static void MADQLEmitWithDefinitions(MADQLSelectQuery *query, NSUInteger indent, NSMutableArray<NSString *> *lines) {
	if (query.withDefinitions.count == 0) return;
	NSUInteger index = 0;
	NSUInteger count = query.withDefinitions.count;
	for (MADQLWithDefinition *definition in query.withDefinitions) {
		NSString *name = MADQLCanonicalIdentifier(definition.name.text, definition.name.quoted);
		NSString *firstLine = (index == 0)
			? [NSString stringWithFormat: @"WITH %@ AS", name]
			: [NSString stringWithFormat: @"%@ AS", name];
		MADQLAddLine(lines, indent, firstLine);
		MADQLAddLine(lines, indent, @"(");
		if (definition.query != nil) MADQLEmitSelectQuery(definition.query, indent + 4, lines);
		MADQLAddLine(lines, indent, (index + 1 < count) ? @")," : @")");
		index += 1;
	}
}

static void MADQLEmitQueryOrderAndReportKeys(MADQLSelectQuery *query, MADQLPrintScope *scope,
											 NSUInteger indent, NSMutableArray<NSString *> *lines) {
	if (query.reportGroupByKeys.count > 0) {
		NSMutableArray<NSString *> *keys = [NSMutableArray array];
		for (MADQLOrderKey *key in query.reportGroupByKeys) {
			[keys addObject: MADQLOrderKeyText(key, scope)];
		}
		MADQLAddLine(lines, indent, [@"REPORT GROUP BY " stringByAppendingString:
			[keys componentsJoinedByString: @", "]]);
	}
	if (query.orderByKeys.count == 1) {
		MADQLAddLine(lines, indent, @"ORDER BY");
		MADQLAddLine(lines, indent + 4, MADQLOrderKeyText(query.orderByKeys.firstObject, scope));
	} else if (query.orderByKeys.count > 1) {
		NSMutableArray<NSString *> *keys = [NSMutableArray array];
		for (MADQLOrderKey *key in query.orderByKeys) {
			[keys addObject: MADQLOrderKeyText(key, scope)];
		}
		MADQLAddLine(lines, indent, [@"ORDER BY " stringByAppendingString:
			[keys componentsJoinedByString: @", "]]);
	}
}

static NSUInteger MADQLSetOperationPrecedence(MADQLSetOperationKind operation) {
	return operation == MADQLSetOperationIntersect ? 2 : 1;
}

static NSString *MADQLSetOperationText(MADQLSetOperationKind operation) {
	switch (operation) {
		case MADQLSetOperationUnionAll: return @"UNION ALL";
		case MADQLSetOperationUnionDistinct: return @"UNION";
		case MADQLSetOperationIntersect: return @"INTERSECT";
		case MADQLSetOperationExcept: return @"EXCEPT";
		case MADQLSetOperationNone: break;
	}
	return @"UNION";
}

static BOOL MADQLQueryHasOwnClauses(MADQLSelectQuery *query) {
	return query.withDefinitions.count > 0 ||
		   query.reportGroupByKeys.count > 0 || query.orderByKeys.count > 0;
}

static void MADQLEmitSetOperand(MADQLSelectQuery *operand, MADQLSetOperationKind parentOperation,
								BOOL isRight, NSUInteger indent, NSMutableArray<NSString *> *lines) {
	if (operand == nil) return;
	BOOL parentheses = NO;
	if (operand.isSetQuery && operand.setOperation == MADQLSetOperationNone) {
		parentheses = YES;
	} else if (operand.isSetQuery && operand.setOperation != MADQLSetOperationNone) {
		NSUInteger own = MADQLSetOperationPrecedence(operand.setOperation);
		NSUInteger parent = MADQLSetOperationPrecedence(parentOperation);
		if (own < parent) parentheses = YES;
		else if (isRight && own <= parent) parentheses = YES;
		if (MADQLQueryHasOwnClauses(operand)) parentheses = YES;
	} else if (MADQLQueryHasOwnClauses(operand)) {
		parentheses = YES;
	}
	if (parentheses) {
		MADQLAddLine(lines, indent, @"(");
		MADQLEmitSelectQuery(operand, indent + 4, lines);
		MADQLAddLine(lines, indent, @")");
	} else {
		MADQLEmitSelectQuery(operand, indent, lines);
	}
}

static void MADQLEmitSetExpression(MADQLSelectQuery *query, NSUInteger indent, NSMutableArray<NSString *> *lines) {
	if (query.isSetQuery && query.setOperation == MADQLSetOperationNone) {
		MADQLAddLine(lines, indent, @"(");
		if (query.setLeft != nil) MADQLEmitSelectQuery(query.setLeft, indent + 4, lines);
		MADQLAddLine(lines, indent, @")");
		return;
	}
	MADQLEmitSetOperand(query.setLeft, query.setOperation, NO, indent, lines);
	MADQLAddLine(lines, indent, MADQLSetOperationText(query.setOperation));
	MADQLEmitSetOperand(query.setRight, query.setOperation, YES, indent, lines);
}

static void MADQLEmitSelectQuery(MADQLSelectQuery *query, NSUInteger indent, NSMutableArray<NSString *> *lines) {
	if (query == nil) return;
	MADQLPrintScope *scope = MADQLBuildPrintScope(query);

	MADQLEmitWithDefinitions(query, indent, lines);

	if (query.isSetQuery) {
		MADQLEmitSetExpression(query, indent, lines);
		MADQLEmitQueryOrderAndReportKeys(query, scope, indent, lines);
		return;
	}

	NSMutableArray<NSString *> *itemTexts = [NSMutableArray array];
	for (MADQLSelectItem *item in query.selectItems) {
		if (item.kind == MADQLSelectItemKindStar) {
			[itemTexts addObject: @"*"];
		} else if (item.kind == MADQLSelectItemKindQualifiedStar) {
			MADQLIdentifier *qualifierIdentifier = item.starQualifier;
			NSString *qualifier = qualifierIdentifier
				? MADQLCanonicalIdentifier(qualifierIdentifier.text ?: @"", qualifierIdentifier.quoted)
				: @"";
			[itemTexts addObject: [qualifier stringByAppendingString: @".*"]];
		} else {
			NSString *text = MADQLExpressionText(item.expression, scope);
			MADQLIdentifier *itemAlias = item.alias;
			if (itemAlias != nil) {
				text = [text stringByAppendingFormat: @" AS %@",
					MADQLCanonicalIdentifier(itemAlias.text ?: @"", itemAlias.quoted)];
			}
			[itemTexts addObject: text];
		}
	}
	NSString *selectKeyword = query.distinct ? @"SELECT DISTINCT" : @"SELECT";
	if (itemTexts.count == 1) {
		MADQLAddLine(lines, indent, [NSString stringWithFormat: @"%@ %@", selectKeyword, itemTexts.firstObject]);
	} else {
		MADQLAddLine(lines, indent, selectKeyword);
		for (NSUInteger index = 0; index < itemTexts.count; index++) {
			NSString *text = itemTexts[index];
			if (index + 1 < itemTexts.count) text = [text stringByAppendingString: @","];
			MADQLAddLine(lines, indent + 4, text);
		}
	}

	if (query.fromRelation != nil) {
		MADQLEmitFromClause(query.fromRelation, scope, indent, lines);
	}
	if (query.whereExpression != nil) {
		MADQLAddLine(lines, indent, [@"WHERE " stringByAppendingString:
			MADQLExpressionText(query.whereExpression, scope)]);
	}
	if (query.groupByExpressions.count > 0) {
		NSMutableArray<NSString *> *groups = [NSMutableArray array];
		for (MADQLExpression *expression in query.groupByExpressions) {
			[groups addObject: MADQLExpressionText(expression, scope)];
		}
		MADQLAddLine(lines, indent, [@"GROUP BY " stringByAppendingString:
			[groups componentsJoinedByString: @", "]]);
	}
	if (query.havingExpression != nil) {
		MADQLAddLine(lines, indent, [@"HAVING " stringByAppendingString:
			MADQLExpressionText(query.havingExpression, scope)]);
	}
	MADQLEmitQueryOrderAndReportKeys(query, scope, indent, lines);
}

static NSString *MADQLParameterTypeText(MADQLParameterDeclaration *declaration) {
	switch (declaration.typeKind) {
		case MADQLParameterTypeKindInteger: return @"INTEGER";
		case MADQLParameterTypeKindDecimal:
			return [NSString stringWithFormat: @"DECIMAL(%lu, %lu)",
				(unsigned long)declaration.precision, (unsigned long)declaration.scale];
		case MADQLParameterTypeKindText: return @"TEXT";
		case MADQLParameterTypeKindBoolean: return @"BOOLEAN";
		case MADQLParameterTypeKindDate: return @"DATE";
		case MADQLParameterTypeKindTime: return @"TIME";
		case MADQLParameterTypeKindTimestamp: return @"TIMESTAMP";
		case MADQLParameterTypeKindTimestamptz: return @"TIMESTAMPTZ";
	}
	return @"TEXT";
}

NSString *MADQLCanonicalTextForStatement(MADQLStatement *statement) {
	if (statement == nil) return @"";
	NSMutableArray<NSString *> *lines = [NSMutableArray array];
	if (statement.parameters.count > 0) {
		for (MADQLParameterDeclaration *declaration in statement.parameters) {
			NSString *name = declaration.name
				? MADQLCanonicalIdentifier(declaration.name.text, declaration.name.quoted)
				: @"";
			NSMutableString *line = [NSMutableString stringWithFormat: @"PARAMETER %@ %@",
				name, MADQLParameterTypeText(declaration)];
			if (declaration.nullable) [line appendString: @" NULL"];
			[line appendString: @";"];
			MADQLAddLine(lines, 0, line);
		}
		[lines addObject: @""];
	}
	if (statement.rootQuery != nil) {
		MADQLEmitSelectQuery(statement.rootQuery, 0, lines);
	}
	if (statement.rootQuery == nil) {
		if (lines.count > 0 && lines.lastObject.length == 0) [lines removeLastObject];
		if (lines.count == 0) return @"";
		return [[lines componentsJoinedByString: @"\n"] stringByAppendingString: @"\n"];
	}
	if (lines.count > 0) {
		NSString *last = lines.lastObject;
		if (last.length == 0) {
			[lines removeLastObject];
			if (lines.count == 0) [lines addObject: @""];
		}
	}
	if (lines.count > 0) {
		NSString *last = [lines.lastObject stringByAppendingString: @";"];
		[lines replaceObjectAtIndex: lines.count - 1 withObject: last];
		return [[lines componentsJoinedByString: @"\n"] stringByAppendingString: @"\n"];
	}
	return @";\n";
}
