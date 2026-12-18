//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLISourceMigration.m
//  mad
//

#import "MADCLISourceMigration.h"
#import "MADCLISourceSnapshot.h"
#import "MADCLIAuthoringSupport.h"

#import <MAD/RptqDocument.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqStoreContext.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabase+Extras.h>
#import <MAD/RptqDatabaseSchemaTable.h>
#import <MAD/RptqDatabaseSchemaTable+Extras.h>
#import <MAD/RptqDatabaseSchemaField.h>
#import <MAD/RptqDatabaseSchemaField+Extras.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>
#import <MAD/RptqQueryTable.h>
#import <MAD/RptqQueryTable+Extras.h>
#import <MAD/RptqQueryField.h>
#import <MAD/RptqQueryLinks.h>
#import <MAD/RptqQueryPredicate.h>
#import <MAD/RptqQuerySort.h>
#import <MAD/RptqQueryGroup.h>
#import <MAD/RptqDocumentSection.h>
#import <MAD/RptqDocumentSection+Extras.h>
#import <MAD/RptqDocumentSectionRows.h>
#import <MAD/RptqDocumentElement.h>
#import <MAD/RptqDocumentElementLabel.h>
#import <MAD/RptqDocumentElementLabelDataField.h>
#import <MAD/RptqDocumentElementAggregate.h>
#import <MAD/RptqDocumentElementBarcode.h>
#import <MAD/RptqDocumentElementFormula.h>
#import <MAD/RptqDocumentElementLabelLink.h>
#import <MAD/RptqDocumentElementGroupKey.h>
#import <MAD/RptqDocumentElementImage.h>
#import <MAD/RptqDocumentElement+Extras.h>
#import <MADAPI/MADDatabaseField.h>
#import <MADFoundation/MADDataType.h>

#include <math.h>
#include <string.h>

static BOOL MADCLIMigIntegerValue(id value, long long *result) {
	if (![value isKindOfClass: [NSNumber class]]) return NO;
	NSNumber *number = (NSNumber *)value;
	if (MADNumberIsBoolean(number)) return NO;
	double d = number.doubleValue;
	if (!isfinite(d) || d != floor(d) || d < -9007199254740991.0 || d > 9007199254740991.0) return NO;
	if (result) *result = number.longLongValue;
	return YES;
}

#pragma mark - Diagnostics

static void MADCLIMigAddDiagnostic(NSMutableArray<NSDictionary<NSString *, id> *> *diagnostics,
								   NSString *severity, NSString *code, NSString *message,
								   NSNumber * _Nullable element,
								   NSDictionary<NSString *, id> * _Nullable extra) {
	NSMutableDictionary *entry = [@{ @"severity": severity ?: @"error",
									 @"code": code ?: @"migration",
									 @"message": message ?: @"The migration is not usable." } mutableCopy];
	if (element != nil) entry[@"element"] = element;
	if (extra.count > 0) [entry addEntriesFromDictionary: extra];
	[diagnostics addObject: entry];
}

static void MADCLIMigError(NSMutableArray *diagnostics, NSString *code, NSString *message,
						   NSNumber *element, NSDictionary *extra) {
	MADCLIMigAddDiagnostic(diagnostics, @"error", code, message, element, extra);
}

static void MADCLIMigWarning(NSMutableArray *diagnostics, NSString *code, NSString *message,
							 NSNumber *element, NSDictionary *extra) {
	MADCLIMigAddDiagnostic(diagnostics, @"warning", code, message, element, extra);
}

static NSNumber *MADCLIMigObjectKey(RptqObject *object) {
	return @(object.identifier);
}

static NSString *MADCLIMigTableKey(NSArray<NSString *> *name) {
	return [name componentsJoinedByString: @"\x1f"];
}

static NSString *MADCLIMigTargetKey(NSArray<NSString *> *tableName, NSString *fieldName) {
	return [NSString stringWithFormat: @"%@\x1e%@", MADCLIMigTableKey(tableName), fieldName ?: @""];
}

#pragma mark - Formula tokens

typedef NS_ENUM(NSInteger, MADCLISourceTokenKind) {
	MADCLISourceTokenWhitespace,
	MADCLISourceTokenIdentifier,
	MADCLISourceTokenNumber,
	MADCLISourceTokenSingleQuoted,
	MADCLISourceTokenDoubleQuoted,
	MADCLISourceTokenBracketQuoted,
	MADCLISourceTokenBacktickQuoted,
	MADCLISourceTokenDot,
	MADCLISourceTokenLParen,
	MADCLISourceTokenRParen,
	MADCLISourceTokenComma,
	MADCLISourceTokenComment,
	MADCLISourceTokenOther,
};

@interface MADCLISourceToken : NSObject
@property (nonatomic) MADCLISourceTokenKind kind;
@property (nonatomic) NSRange range;
@property (copy, nonatomic) NSString *text;
@end
@implementation MADCLISourceToken
@end

static BOOL MADCLISourceIsIdentifierStart(unichar c) {
	if (c == '_' || c == '$') return YES;
	return [[NSCharacterSet letterCharacterSet] characterIsMember: c];
}

static BOOL MADCLISourceIsIdentifierContinue(unichar c) {
	if (c == '_' || c == '$') return YES;
	if ([[NSCharacterSet alphanumericCharacterSet] characterIsMember: c]) return YES;
	return [[NSCharacterSet letterCharacterSet] characterIsMember: c];
}

static BOOL MADCLISourceIsDigit(unichar c) {
	return c >= '0' && c <= '9';
}

static BOOL MADCLISourceIsBareIdentifier(NSString *text) {
	if (text.length == 0) return NO;
	if (!MADCLISourceIsIdentifierStart([text characterAtIndex: 0])) return NO;
	for (NSUInteger i = 1; i < text.length; i++) {
		if (!MADCLISourceIsIdentifierContinue([text characterAtIndex: i])) return NO;
	}
	return YES;
}

static NSArray<MADCLISourceToken *> *MADCLISourceTokenize(NSString *source,
														   NSString **errorCode,
														   NSString **errorDetail) {
	NSMutableArray<MADCLISourceToken *> *tokens = [NSMutableArray array];
	NSUInteger length = source.length;
	NSUInteger i = 0;
	#define MADCLI_TOKEN_FAIL(codeValue, detailValue) do { \
		if (errorCode) *errorCode = (codeValue); \
		if (errorDetail) *errorDetail = (detailValue); \
		return nil; \
	} while (0)
	while (i < length) {
		unichar c = [source characterAtIndex: i];
		if (c == ' ' || c == '\t' || c == '\r' || c == '\n') {
			NSUInteger start = i;
			while (i < length) {
				unichar w = [source characterAtIndex: i];
				if (w != ' ' && w != '\t' && w != '\r' && w != '\n') break;
				i++;
			}
			MADCLISourceToken *token = [[MADCLISourceToken alloc] init];
			token.kind = MADCLISourceTokenWhitespace;
			token.range = NSMakeRange(start, i - start);
			token.text = [source substringWithRange: token.range];
			[tokens addObject: token];
			continue;
		}
		if (c == '-' && i + 1 < length && [source characterAtIndex: i + 1] == '-') {
			NSUInteger start = i;
			i += 2;
			while (i < length && [source characterAtIndex: i] != '\n') i++;
			MADCLISourceToken *token = [[MADCLISourceToken alloc] init];
			token.kind = MADCLISourceTokenComment;
			token.range = NSMakeRange(start, i - start);
			token.text = [source substringWithRange: token.range];
			[tokens addObject: token];
			continue;
		}
		if (c == '/' && i + 1 < length && [source characterAtIndex: i + 1] == '*') {
			NSUInteger start = i;
			i += 2;
			BOOL closed = NO;
			while (i + 1 < length) {
				if ([source characterAtIndex: i] == '*' && [source characterAtIndex: i + 1] == '/') {
					i += 2;
					closed = YES;
					break;
				}
				i++;
			}
			if (!closed) {
				MADCLI_TOKEN_FAIL(@"unsupported-expression", @"the formula has an unterminated block comment");
			}
			MADCLISourceToken *token = [[MADCLISourceToken alloc] init];
			token.kind = MADCLISourceTokenComment;
			token.range = NSMakeRange(start, i - start);
			token.text = [source substringWithRange: token.range];
			[tokens addObject: token];
			continue;
		}
		if (c == '\'' || c == '"' || c == '`') {
			NSUInteger start = i;
			unichar quote = c;
			i++;
			NSMutableString *content = [NSMutableString string];
			BOOL closed = NO;
			while (i < length) {
				unichar q = [source characterAtIndex: i];
				if (q == quote) {
					if (i + 1 < length && [source characterAtIndex: i + 1] == quote) {
						[content appendFormat: @"%C", quote];
						i += 2;
						continue;
					}
					i++;
					closed = YES;
					break;
				}
				[content appendFormat: @"%C", q];
				i++;
			}
			if (!closed) {
				MADCLI_TOKEN_FAIL(@"unsupported-expression", quote == '\'' ? @"the formula has an unterminated string literal"
															: @"the formula has an unterminated quoted identifier");
			}
			MADCLISourceToken *token = [[MADCLISourceToken alloc] init];
			token.kind = quote == '\'' ? MADCLISourceTokenSingleQuoted :
				quote == '"' ? MADCLISourceTokenDoubleQuoted : MADCLISourceTokenBacktickQuoted;
			token.range = NSMakeRange(start, i - start);
			token.text = content;
			[tokens addObject: token];
			continue;
		}
		if (c == '[') {
			NSUInteger start = i;
			i++;
			NSMutableString *content = [NSMutableString string];
			BOOL closed = NO;
			while (i < length) {
				unichar q = [source characterAtIndex: i];
				if (q == ']') {
					if (i + 1 < length && [source characterAtIndex: i + 1] == ']') {
						[content appendString: @"]"];
						i += 2;
						continue;
					}
					i++;
					closed = YES;
					break;
				}
				[content appendFormat: @"%C", q];
				i++;
			}
			if (!closed) {
				MADCLI_TOKEN_FAIL(@"unsupported-expression", @"the formula has an unterminated bracketed identifier");
			}
			MADCLISourceToken *token = [[MADCLISourceToken alloc] init];
			token.kind = MADCLISourceTokenBracketQuoted;
			token.range = NSMakeRange(start, i - start);
			token.text = content;
			[tokens addObject: token];
			continue;
		}
		if (MADCLISourceIsIdentifierStart(c)) {
			NSUInteger start = i;
			i++;
			while (i < length && MADCLISourceIsIdentifierContinue([source characterAtIndex: i])) i++;
			MADCLISourceToken *token = [[MADCLISourceToken alloc] init];
			token.kind = MADCLISourceTokenIdentifier;
			token.range = NSMakeRange(start, i - start);
			token.text = [source substringWithRange: token.range];
			[tokens addObject: token];
			continue;
		}
		if (MADCLISourceIsDigit(c)) {
			NSUInteger start = i;
			i++;
			while (i < length && MADCLISourceIsDigit([source characterAtIndex: i])) i++;
			if (i + 1 < length && [source characterAtIndex: i] == '.' &&
				MADCLISourceIsDigit([source characterAtIndex: i + 1])) {
				i++;
				while (i < length && MADCLISourceIsDigit([source characterAtIndex: i])) i++;
			}
			if (i < length && ([source characterAtIndex: i] == 'e' || [source characterAtIndex: i] == 'E')) {
				NSUInteger exponent = i++;
				if (i < length && ([source characterAtIndex: i] == '+' || [source characterAtIndex: i] == '-')) i++;
				if (i < length && MADCLISourceIsDigit([source characterAtIndex: i])) {
					while (i < length && MADCLISourceIsDigit([source characterAtIndex: i])) i++;
				} else {
					i = exponent;
				}
			}
			MADCLISourceToken *token = [[MADCLISourceToken alloc] init];
			token.kind = MADCLISourceTokenNumber;
			token.range = NSMakeRange(start, i - start);
			token.text = [source substringWithRange: token.range];
			[tokens addObject: token];
			continue;
		}
		MADCLISourceTokenKind kind = MADCLISourceTokenOther;
		if (c == '.') kind = MADCLISourceTokenDot;
		else if (c == '(') kind = MADCLISourceTokenLParen;
		else if (c == ')') kind = MADCLISourceTokenRParen;
		else if (c == ',') kind = MADCLISourceTokenComma;
		else if (c == 0) {
			MADCLI_TOKEN_FAIL(@"unsupported-expression", @"the formula contains a NUL character");
		}
		MADCLISourceToken *token = [[MADCLISourceToken alloc] init];
		token.kind = kind;
		token.range = NSMakeRange(i, 1);
		token.text = [source substringWithRange: token.range];
		[tokens addObject: token];
		i++;
	}
	NSInteger depth = 0;
	for (MADCLISourceToken *token in tokens) {
		if (token.kind == MADCLISourceTokenLParen) depth++;
		else if (token.kind == MADCLISourceTokenRParen) {
			depth--;
			if (depth < 0) {
				MADCLI_TOKEN_FAIL(@"unsupported-expression", @"the formula has an unmatched closing parenthesis");
			}
		}
	}
	if (depth != 0) {
		MADCLI_TOKEN_FAIL(@"unsupported-expression", @"the formula has an unclosed parenthesis");
	}
	return tokens;
}
#undef MADCLI_TOKEN_FAIL

static BOOL MADCLISourceIsIgnorable(MADCLISourceToken *token) {
	return token.kind == MADCLISourceTokenWhitespace || token.kind == MADCLISourceTokenComment;
}

static NSInteger MADCLISourceNextSignificant(NSArray<MADCLISourceToken *> *tokens, NSInteger index) {
	for (NSInteger i = index + 1; i < (NSInteger)tokens.count; i++) {
		if (!MADCLISourceIsIgnorable(tokens[(NSUInteger)i])) return i;
	}
	return NSNotFound;
}

static NSInteger MADCLISourcePreviousSignificant(NSArray<MADCLISourceToken *> *tokens, NSInteger index) {
	for (NSInteger i = index - 1; i >= 0; i--) {
		if (!MADCLISourceIsIgnorable(tokens[(NSUInteger)i])) return i;
	}
	return NSNotFound;
}

static BOOL MADCLISourceIsIdentifierAtom(MADCLISourceToken *token) {
	return token.kind == MADCLISourceTokenIdentifier ||
		token.kind == MADCLISourceTokenDoubleQuoted ||
		token.kind == MADCLISourceTokenBracketQuoted ||
		token.kind == MADCLISourceTokenBacktickQuoted;
}

static NSSet<NSString *> *MADCLISourceAllowedKeywords(void) {
	static NSSet *keywords = nil;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		keywords = [NSSet setWithArray: @[
			@"and", @"or", @"not", @"in", @"is", @"null", @"like", @"glob", @"regexp",
			@"match", @"between", @"case", @"when", @"then", @"else", @"end", @"true",
			@"false", @"unknown", @"escape", @"collate", @"distinct", @"as", @"asc",
			@"desc", @"all", @"any", @"some", @"exists", @"div", @"mod"
		]];
	});
	return keywords;
}

static NSSet<NSString *> *MADCLISourceRejectedKeywords(void) {
	static NSSet *keywords = nil;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		keywords = [NSSet setWithArray: @[
			@"select", @"from", @"where", @"join", @"inner", @"left", @"right", @"outer",
			@"cross", @"natural", @"group", @"order", @"having", @"limit", @"offset",
			@"union", @"insert", @"update", @"delete", @"drop", @"alter", @"create"
		]];
	});
	return keywords;
}

static NSString *MADCLISourceQuoteReplacement(NSString *newName, MADCLISourceToken *token) {
	switch (token.kind) {
		case MADCLISourceTokenIdentifier: {
			if (!MADCLISourceIsBareIdentifier(newName)) return nil;
			NSString *lowered = newName.lowercaseString;
			if ([MADCLISourceRejectedKeywords() containsObject: lowered] ||
				[MADCLISourceAllowedKeywords() containsObject: lowered]) return nil;
			return newName;
		}
		case MADCLISourceTokenBracketQuoted:
			return [NSString stringWithFormat: @"[%@]", [newName stringByReplacingOccurrencesOfString: @"]"
																					withString: @"]]"]];
		case MADCLISourceTokenBacktickQuoted:
			return [NSString stringWithFormat: @"`%@`", [newName stringByReplacingOccurrencesOfString: @"`"
																					  withString: @"``"]];
		case MADCLISourceTokenDoubleQuoted:
			return [NSString stringWithFormat: @"\"%@\"", [newName stringByReplacingOccurrencesOfString: @"\""
																						withString: @"\"\""]];
		default:
			return nil;
	}
}

#pragma mark - Formula field resolution

@interface MADCLISourceFormulaField : NSObject
@property (strong, nonatomic) RptqQueryField *queryField;
@property (copy, nonatomic) NSString *oldName;
@property (copy, nonatomic) NSString *targetName;
@property (copy, nonatomic) NSString *outputKey;
@property (assign, nonatomic) BOOL dropped;
@property (copy, nonatomic) NSArray<NSString *> *qualifiers;
@end
@implementation MADCLISourceFormulaField

- (BOOL)matchesName:(NSString *)name {
	if (name.length == 0) return NO;
	if ([name isEqualToString: self.oldName]) return YES;
	if (self.outputKey.length > 0 && [name isEqualToString: self.outputKey]) return YES;
	return NO;
}

- (NSString *)targetForName:(NSString *)name {
	if (self.dropped) return nil;
	if ([name isEqualToString: self.outputKey] && self.outputKey.length > 0) return self.outputKey;
	return self.targetName;
}

@end

@interface MADCLISourceFormulaResolver : NSObject
@property (copy, nonatomic) NSArray<MADCLISourceFormulaField *> *fields;
@property (copy, nonatomic) NSDictionary<NSString *, NSArray<MADCLISourceFormulaField *> *> *byQualifier;
@property (copy, nonatomic) NSSet<NSString *> *qualifiers;
@end
@implementation MADCLISourceFormulaResolver

- (instancetype)initWithFields:(NSArray<MADCLISourceFormulaField *> *)fields {
	self = [super init];
	if (self) {
		_fields = fields;
		NSMutableDictionary<NSString *, NSMutableArray<MADCLISourceFormulaField *> *> *map = [NSMutableDictionary dictionary];
		NSMutableSet<NSString *> *qualifiers = [NSMutableSet set];
		for (MADCLISourceFormulaField *field in fields) {
			for (NSString *qualifier in field.qualifiers) {
				if (qualifier.length == 0) continue;
				NSMutableArray *list = map[qualifier] ?: [NSMutableArray array];
				if (![list containsObject: field]) [list addObject: field];
				map[qualifier] = list;
				[qualifiers addObject: qualifier];
			}
		}
		_byQualifier = map;
		_qualifiers = qualifiers;
	}
	return self;
}

static NSArray<MADCLISourceFormulaField *> *MADCLISourceUniqueFields(NSArray<MADCLISourceFormulaField *> *fields) {
	NSMutableArray *unique = [NSMutableArray array];
	NSMutableSet<NSNumber *> *seen = [NSMutableSet set];
	for (MADCLISourceFormulaField *field in fields) {
		NSNumber *key = @(field.queryField.identifier);
		if ([seen containsObject: key]) continue;
		[seen addObject: key];
		[unique addObject: field];
	}
	return unique;
}

- (NSArray<MADCLISourceFormulaField *> *)fieldsMatchingName:(NSString *)name {
	NSMutableArray *matches = [NSMutableArray array];
	for (MADCLISourceFormulaField *field in self.fields) {
		if ([field matchesName: name]) [matches addObject: field];
	}
	return MADCLISourceUniqueFields(matches);
}

- (NSArray<MADCLISourceFormulaField *> *)fieldsForQualifier:(NSString *)qualifier name:(NSString *)name {
	NSArray *candidates = self.byQualifier[qualifier];
	if (candidates == nil) return nil;
	NSMutableArray *matches = [NSMutableArray array];
	for (MADCLISourceFormulaField *field in candidates) {
		if ([field matchesName: name]) [matches addObject: field];
	}
	return MADCLISourceUniqueFields(matches);
}

- (nullable NSString *)rewriteSource:(NSString *)source
								errorCode:(NSString **)errorCode
							  errorDetail:(NSString **)errorDetail {
	NSMutableArray<NSDictionary *> *replacements = [NSMutableArray array];
	NSString *tokenErrorCode = nil;
	NSString *tokenErrorDetail = nil;
	NSArray<MADCLISourceToken *> *tokens = MADCLISourceTokenize(source, &tokenErrorCode, &tokenErrorDetail);
	if (tokens == nil) {
		if (errorCode) *errorCode = tokenErrorCode ?: @"unsupported-expression";
		if (errorDetail) *errorDetail = tokenErrorDetail ?: @"the formula could not be tokenized";
		return nil;
	}
	__block BOOL failed = NO;
	__block NSString *failureCode = nil;
	__block NSString *failureDetail = nil;
	void (^fail)(NSString *, NSString *) = ^(NSString *code, NSString *detail) {
		if (failed) return;
		failed = YES;
		failureCode = code;
		failureDetail = detail;
	};
	for (NSInteger index = 0; index < (NSInteger)tokens.count && !failed; index++) {
		MADCLISourceToken *token = tokens[(NSUInteger)index];
		if (!MADCLISourceIsIdentifierAtom(token)) continue;
		if (token.kind == MADCLISourceTokenSingleQuoted) continue;
		NSInteger previous = MADCLISourcePreviousSignificant(tokens, index);
		if (previous != NSNotFound && tokens[(NSUInteger)previous].kind == MADCLISourceTokenDot) continue;
		// A standalone double-quoted token is a string literal, not an identifier.
		if (token.kind == MADCLISourceTokenDoubleQuoted) {
			NSInteger next = MADCLISourceNextSignificant(tokens, index);
			if (next == NSNotFound || tokens[(NSUInteger)next].kind != MADCLISourceTokenDot) continue;
		}
		NSMutableArray<MADCLISourceToken *> *chain = [NSMutableArray arrayWithObject: token];
		NSInteger cursor = MADCLISourceNextSignificant(tokens, index);
		while (cursor != NSNotFound && tokens[(NSUInteger)cursor].kind == MADCLISourceTokenDot) {
			NSInteger after = MADCLISourceNextSignificant(tokens, cursor);
			if (after == NSNotFound || !MADCLISourceIsIdentifierAtom(tokens[(NSUInteger)after])) break;
			if (tokens[(NSUInteger)after].kind == MADCLISourceTokenSingleQuoted) break;
			[chain addObject: tokens[(NSUInteger)after]];
			cursor = MADCLISourceNextSignificant(tokens, after);
		}
		NSInteger afterChain = cursor;
		if (chain.count > 2) {
			NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithCapacity: chain.count];
			for (MADCLISourceToken *part in chain) [parts addObject: part.text ?: @""];
			fail(@"unsupported-expression", [NSString stringWithFormat:
				@"the nested qualified reference '%@' is not supported",
				[parts componentsJoinedByString: @"."]]);
			break;
		}
		MADCLISourceToken *fieldToken = chain.lastObject;
		NSString *fieldName = fieldToken.text;
		if (chain.count == 1) {
			// A function call's own name is an operator, not a field reference.
			if (token.kind == MADCLISourceTokenIdentifier) {
				if (afterChain != NSNotFound && tokens[(NSUInteger)afterChain].kind == MADCLISourceTokenLParen) continue;
				NSString *lowered = token.text.lowercaseString;
				NSArray<MADCLISourceFormulaField *> *matches = [self fieldsMatchingName: token.text];
				if (matches.count == 0 && [MADCLISourceRejectedKeywords() containsObject: lowered]) {
					fail(@"unsupported-expression", [NSString stringWithFormat:
						@"the SQL keyword '%@' is not supported in a formula", token.text]);
					break;
				}
				if (matches.count == 0 && [MADCLISourceAllowedKeywords() containsObject: lowered]) continue;
				if (matches.count == 0 && [self.qualifiers containsObject: token.text]) {
					fail(@"unsupported-expression", [NSString stringWithFormat:
						@"the table occurrence '%@' is used without a field", token.text]);
					break;
				}
			}
			NSArray<MADCLISourceFormulaField *> *matches = [self fieldsMatchingName: fieldName];
			if (matches.count == 0) {
				fail(@"dangling-reference", [NSString stringWithFormat:
					@"the identifier '%@' is not a field of this query", fieldName]);
				break;
			}
			if (matches.count > 1) {
				fail(@"ambiguous-reference", [NSString stringWithFormat:
					@"the field reference '%@' matches more than one field in this query", fieldName]);
				break;
			}
			MADCLISourceFormulaField *field = matches.firstObject;
			if (field.dropped) {
				fail(@"dangling-reference", [NSString stringWithFormat:
					@"the field reference '%@' names a field the plan drops", fieldName]);
				break;
			}
			NSString *target = [field targetForName: fieldName];
			if (target.length == 0 || [target isEqualToString: fieldName]) continue;
			NSString *replacement = MADCLISourceQuoteReplacement(target, token);
			if (replacement == nil) {
				fail(@"unsupported-expression", [NSString stringWithFormat:
					@"the field reference '%@' cannot be rewritten as an unquoted name", fieldName]);
				break;
			}
			NSString *original = [source substringWithRange: token.range];
			if (![replacement isEqualToString: original]) {
				[replacements addObject: @{ @"range": [NSValue valueWithRange: token.range],
											@"text": replacement }];
			}
		} else {
			MADCLISourceToken *qualifierToken = chain.firstObject;
			NSString *qualifier = qualifierToken.text;
			NSArray<MADCLISourceFormulaField *> *candidates = self.byQualifier[qualifier];
			if (candidates == nil) {
				fail(@"unsupported-expression", [NSString stringWithFormat:
					@"the qualified reference '%@.%@' does not name a table occurrence in this query",
					qualifier, fieldName]);
				break;
			}
			NSArray<MADCLISourceFormulaField *> *matches = [self fieldsForQualifier: qualifier name: fieldName];
			if (matches.count == 0) {
				fail(@"dangling-reference", [NSString stringWithFormat:
					@"the field '%@' is not a field of table occurrence '%@'", fieldName, qualifier]);
				break;
			}
			if (matches.count > 1) {
				fail(@"ambiguous-reference", [NSString stringWithFormat:
					@"the field reference '%@.%@' matches more than one field in this query",
					qualifier, fieldName]);
				break;
			}
			MADCLISourceFormulaField *field = matches.firstObject;
			if (field.dropped) {
				fail(@"dangling-reference", [NSString stringWithFormat:
					@"the field reference '%@.%@' names a field the plan drops", qualifier, fieldName]);
				break;
			}
			NSString *target = [field targetForName: fieldName];
			if (target.length == 0 || [target isEqualToString: fieldName]) continue;
			NSString *replacement = MADCLISourceQuoteReplacement(target, fieldToken);
			if (replacement == nil) {
				fail(@"unsupported-expression", [NSString stringWithFormat:
					@"the field reference '%@.%@' cannot be rewritten as an unquoted name",
					qualifier, fieldName]);
				break;
			}
			NSString *original = [source substringWithRange: fieldToken.range];
			if (![replacement isEqualToString: original]) {
				[replacements addObject: @{ @"range": [NSValue valueWithRange: fieldToken.range],
											@"text": replacement }];
			}
		}
	}
	if (failed) {
		if (errorCode) *errorCode = failureCode;
		if (errorDetail) *errorDetail = failureDetail;
		return nil;
	}
	if (replacements.count == 0) return source;
	[replacements sortUsingComparator: ^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
		NSRange ra = [a[@"range"] rangeValue];
		NSRange rb = [b[@"range"] rangeValue];
		if (ra.location != rb.location) return ra.location < rb.location ? NSOrderedDescending : NSOrderedAscending;
		return NSOrderedSame;
	}];
	NSMutableString *result = [source mutableCopy];
	for (NSDictionary *replacement in replacements) {
		NSRange range = [replacement[@"range"] rangeValue];
		[result replaceCharactersInRange: range withString: replacement[@"text"]];
	}
	return result;
}

@end

#pragma mark - Migration model

@interface MADCLISourceFieldMapping : NSObject
@property (strong, nonatomic) RptqDatabaseSchemaField *oldSchemaField;
@property (copy, nonatomic) NSString *oldName;
@property (copy, nonatomic) NSString *targetName;
@property (assign, nonatomic) BOOL dropped;
@property (strong, nonatomic) MADCLISnapshotTable *targetTable;
@property (strong, nonatomic) MADCLISnapshotField *targetField;
@property (strong, nonatomic) RptqDatabaseSchemaField *materializedField;
@end
@implementation MADCLISourceFieldMapping
@end

@interface MADCLISourceOccurrence : NSObject
@property (strong, nonatomic) RptqQueryTable *queryTable;
@property (copy, nonatomic) NSString *oldTableName;
@property (copy, nonatomic) NSString *targetTableName;
@property (strong, nonatomic) MADCLISnapshotTable *targetSnapshotTable;
@property (assign, nonatomic) BOOL needsUpdate;
@property (assign, nonatomic) BOOL hasValidTarget;
@property (strong, nonatomic) NSMutableDictionary<NSString *, MADCLISourceFieldMapping *> *mappingsByOldName;
@property (strong, nonatomic) RptqDatabaseSchemaTable *materializedTable;
@end
@implementation MADCLISourceOccurrence
@end

@interface MADCLISourceMigration ()
@property (copy, nonatomic, readwrite) NSArray<NSDictionary<NSString *, id> *> *diagnostics;
@property (nonatomic, readwrite) BOOL hasErrors;
@property (copy, nonatomic, readwrite) NSArray<NSDictionary<NSString *, id> *> *formulaRewrites;
@property (strong, nonatomic) RptqDocument *model;
@property (strong, nonatomic) RptqQuery *leaf;
@property (strong, nonatomic) MADCLISourceSnapshot *snapshot;
@property (copy, nonatomic) NSArray<MADCLISourceOccurrence *> *occurrences;
@property (copy, nonatomic) NSDictionary<NSNumber *, MADCLISourceFieldMapping *> *leafFieldMappings;
@property (copy, nonatomic) NSDictionary<NSNumber *, MADCLISourceFieldMapping *> *ancestorFieldMappings;
@property (copy, nonatomic) NSDictionary<NSNumber *, RptqQueryField *> *ancestorQueryFields;
@property (copy, nonatomic) NSArray<RptqQuery *> *ancestors;
@property (strong, nonatomic) NSMutableArray<NSDictionary *> *formulaSourceUpdates;
@property (strong, nonatomic) NSMutableArray<NSDictionary *> *labelFieldIDUpdates;
@property (strong, nonatomic) NSMutableArray<NSDictionary *> *barcodeInputUpdates;
@end

@interface MADCLISourceMigration ()
- (instancetype)initInternal;
@end

@implementation MADCLISourceMigration

- (instancetype)initInternal {
	return [super init];
}

static NSArray<RptqQueryTable *> *MADCLIMigOrderedTables(RptqQuery *leaf) {
	return [leaf.hasQueryTables.allObjects sortedArrayUsingComparator: ^NSComparisonResult(RptqQueryTable *a,
																						  RptqQueryTable *b) {
		NSComparisonResult ordered = [@(a.dropIndex) compare: @(b.dropIndex)];
		return ordered != NSOrderedSame ? ordered : [@(a.identifier) compare: @(b.identifier)];
	}];
}

static NSArray<RptqQuery *> *MADCLIMigAllQueries(RptqDocument *model) {
	NSMutableArray<RptqQuery *> *queries = [NSMutableArray array];
	NSMutableSet<NSNumber *> *seen = [NSMutableSet set];
	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		for (RptqQuery *query in database.hasQueries) {
			NSNumber *key = @(query.identifier);
			if ([seen containsObject: key]) continue;
			[seen addObject: key];
			[queries addObject: query];
		}
	}
	if (model.rootQuery != nil) {
		NSNumber *key = @(model.rootQuery.identifier);
		if (![seen containsObject: key]) [queries addObject: model.rootQuery];
	}
	[queries sortUsingComparator: ^NSComparisonResult(RptqQuery *a, RptqQuery *b) {
		return [@(a.identifier) compare: @(b.identifier)];
	}];
	return queries;
}

static RptqDatabaseSchemaField *MADCLIMigFieldNamed(RptqDatabaseSchemaTable *table, NSString *name) {
	if (table == nil || name.length == 0) return nil;
	for (RptqDatabaseSchemaField *field in table.hasFields) {
		if ([field.name isEqualToString: name]) return field;
	}
	return nil;
}

static void MADCLIMigAddMappingForKey(NSMutableDictionary<NSNumber *, NSMutableArray<MADCLISourceFieldMapping *> *> *map,
									  NSNumber *key, MADCLISourceFieldMapping *mapping) {
	if (key == nil || mapping == nil) return;
	NSMutableArray *list = map[key] ?: [NSMutableArray array];
	if (![list containsObject: mapping]) [list addObject: mapping];
	map[key] = list;
}

+ (instancetype)migrationForModel:(RptqDocument *)model
							 leaf:(RptqQuery *)leaf
						   change:(NSDictionary<NSString *, id> *)change
						 snapshot:(MADCLISourceSnapshot *)snapshot {
	if (model == nil || leaf == nil || change == nil || snapshot == nil) {
		[NSException raise: NSInvalidArgumentException
					format: @"+[MADCLISourceMigration migrationForModel:leaf:change:snapshot:] received nil."];
	}
	MADCLISourceMigration *migration = [[self alloc] initInternal];
	migration.model = model;
	migration.leaf = leaf;
	migration.snapshot = snapshot;
	migration.formulaRewrites = @[];
	migration.formulaSourceUpdates = [NSMutableArray array];
	migration.labelFieldIDUpdates = [NSMutableArray array];
	migration.barcodeInputUpdates = [NSMutableArray array];
	NSMutableArray<NSDictionary<NSString *, id> *> *diagnostics = [NSMutableArray array];

	NSArray<RptqQueryTable *> *orderedTables = MADCLIMigOrderedTables(leaf);
	NSMutableDictionary<NSNumber *, NSDictionary *> *tableChangeByOccurrence = [NSMutableDictionary dictionary];
	id tableChangesObject = change[@"tables"];
	if (![tableChangesObject isKindOfClass: [NSArray class]]) {
		MADCLIMigError(diagnostics, @"missing-tables", @"A change has no tables array.", nil, nil);
		migration.diagnostics = diagnostics;
		migration.hasErrors = YES;
		return migration;
	}
	NSMutableSet<NSNumber *> *seenOccurrences = [NSMutableSet set];
	for (id candidate in (NSArray *)tableChangesObject) {
		if (![candidate isKindOfClass: [NSDictionary class]]) {
			MADCLIMigError(diagnostics, @"malformed-occurrence",
						   @"A table change is not an object.", nil, nil);
			continue;
		}
		id occurrenceObject = candidate[@"occurrence"];
		long long occurrenceValue = 0;
		if (!MADCLIMigIntegerValue(occurrenceObject, &occurrenceValue) ||
			occurrenceValue < 1 || occurrenceValue > 9007199254740991LL) {
			MADCLIMigError(diagnostics, @"malformed-occurrence",
						   [NSString stringWithFormat: @"A table change has an invalid occurrence %@.", occurrenceObject],
						   nil, nil);
			continue;
		}
		NSNumber *occurrence = @(occurrenceValue);
		if ([seenOccurrences containsObject: occurrence]) {
			MADCLIMigError(diagnostics, @"duplicate-occurrence",
						   [NSString stringWithFormat: @"The plan names table occurrence %@ twice.", occurrence],
						   nil, nil);
			continue;
		}
		[seenOccurrences addObject: occurrence];
		tableChangeByOccurrence[occurrence] = candidate;
	}

	NSMutableArray<MADCLISourceOccurrence *> *occurrences = [NSMutableArray array];
	NSMutableDictionary<NSNumber *, NSMutableArray<MADCLISourceFieldMapping *> *> *mappingsByOldSchemaField =
		[NSMutableDictionary dictionary];
	for (NSUInteger i = 0; i < orderedTables.count; i++) {
		RptqQueryTable *queryTable = orderedTables[i];
		MADCLISourceOccurrence *occurrence = [[MADCLISourceOccurrence alloc] init];
		occurrence.queryTable = queryTable;
		occurrence.mappingsByOldName = [NSMutableDictionary dictionary];
		RptqDatabaseSchemaTable *storedTable = queryTable.databaseSchemaTable;
		occurrence.oldTableName = storedTable.name ?: @"";
		NSDictionary *tableChange = tableChangeByOccurrence[@(i + 1)];
		MADCLISnapshotTable *target = nil;
		if (tableChange != nil) {
			NSArray *to = tableChange[@"to"];
			if ([to isKindOfClass: [NSArray class]] && to.count > 0) {
				target = [snapshot tableNamed: to];
			}
			if (target != nil) {
				occurrence.targetSnapshotTable = target;
				occurrence.targetTableName = target.name.lastObject ?: @"";
				occurrence.needsUpdate = YES;
				occurrence.hasValidTarget = YES;
			}
		} else {
			target = [snapshot tableNamed: @[ occurrence.oldTableName ]];
			if (target == nil) {
				for (MADCLISnapshotTable *candidate in snapshot.tables) {
					if ([candidate.name.lastObject isEqualToString: occurrence.oldTableName]) {
						if (target != nil) { target = nil; break; }
						target = candidate;
					}
				}
			}
			if (target != nil) {
				occurrence.targetSnapshotTable = target;
				occurrence.targetTableName = target.name.lastObject ?: occurrence.oldTableName;
				occurrence.needsUpdate = NO;
				occurrence.hasValidTarget = YES;
			} else {
				MADCLIMigError(diagnostics, @"unresolved-table",
							   [NSString stringWithFormat:
								@"The table '%@' has no target in the snapshot; occurrence %lu needs a reviewed change.",
								occurrence.oldTableName, (unsigned long)(i + 1)],
							   nil, @{ @"occurrence": @(i + 1) });
			}
		}
		if (occurrence.hasValidTarget) {
			NSArray *fieldChanges = nil;
			BOOL hasFieldChanges = NO;
			if (tableChange != nil) {
				id fieldsObject = tableChange[@"fields"];
				if (fieldsObject != nil) {
					if ([fieldsObject isKindOfClass: [NSArray class]]) {
						fieldChanges = fieldsObject;
						hasFieldChanges = YES;
					} else {
						MADCLIMigError(diagnostics, @"missing-fields",
									   @"A table change has a fields member that is not an array.", nil, nil);
					}
				} else {
					fieldChanges = @[];
					hasFieldChanges = YES;
				}
			}
			NSMutableSet<NSString *> *storedFieldNames = [NSMutableSet set];
			for (RptqDatabaseSchemaField *storedField in storedTable.hasFields) {
				if (storedField.name.length > 0) [storedFieldNames addObject: storedField.name];
			}
			for (id candidate in fieldChanges) {
				if (![candidate isKindOfClass: [NSDictionary class]]) {
					MADCLIMigError(diagnostics, @"malformed-field-decision",
								   @"A field decision is not an object.", nil, nil);
					continue;
				}
				id from = candidate[@"from"];
				id decisionName = candidate[@"decision"];
				// Compare emits an `add` decision with a null from for a captured
				// field the stored table lacks; it is a review item, not a mapping.
				if ((from == nil || from == [NSNull null]) &&
					[decisionName isEqual: @"add"]) continue;
				if (![from isKindOfClass: [NSString class]] || [(NSString *)from length] == 0 ||
					![storedFieldNames containsObject: from]) {
					MADCLIMigError(diagnostics, @"unknown-field-decision",
								   [NSString stringWithFormat: @"A field decision names an unknown stored field '%@'.", from ?: @""],
								   nil, nil);
				}
			}
			NSMutableSet<NSString *> *targetNames = [NSMutableSet set];
			NSArray<RptqDatabaseSchemaField *> *storedFields =
				[storedTable.hasFields.array sortedArrayUsingComparator: ^NSComparisonResult(RptqDatabaseSchemaField *a,
																							RptqDatabaseSchemaField *b) {
					return [(a.name ?: @"") compare: (b.name ?: @"")];
				}];
			for (RptqDatabaseSchemaField *storedField in storedFields) {
				NSString *oldName = storedField.name ?: @"";
				if (oldName.length == 0) continue;
				NSDictionary *decision = nil;
				NSInteger decisionCount = 0;
				if (hasFieldChanges) {
					for (id candidate in fieldChanges) {
						if (![candidate isKindOfClass: [NSDictionary class]]) continue;
						id from = candidate[@"from"];
						if (![from isKindOfClass: [NSString class]]) continue;
						if (![from isEqualToString: oldName]) continue;
						decision = candidate;
						decisionCount++;
					}
				}
				if (decisionCount > 1) {
					MADCLIMigError(diagnostics, @"ambiguous-decision",
								   [NSString stringWithFormat: @"The field '%@' has more than one decision.", oldName],
								   nil, nil);
					continue;
				}
				MADCLISourceFieldMapping *mapping = [[MADCLISourceFieldMapping alloc] init];
				mapping.oldSchemaField = storedField;
				mapping.oldName = oldName;
				mapping.targetTable = occurrence.targetSnapshotTable;
				BOOL resolved = NO;
				if (decision == nil) {
					MADCLISnapshotField *targetField = [occurrence.targetSnapshotTable fieldNamed: oldName];
					if (targetField == nil) {
						MADCLIMigError(diagnostics, @"unresolved-field",
									   [NSString stringWithFormat: @"The field '%@' has no target mapping.", oldName],
									   nil, nil);
						continue;
					}
					if (targetField.dataType != storedField.dataType || targetField.scale != storedField.decimals) {
						MADCLIMigError(diagnostics, @"unresolved-field",
									   [NSString stringWithFormat:
										@"The field '%@' changed type and is still unresolved.", oldName],
									   nil, nil);
						continue;
					}
					mapping.targetName = oldName;
					mapping.targetField = targetField;
					resolved = YES;
				} else {
					id decisionObject = decision[@"decision"];
					if (decisionObject != nil && ![decisionObject isKindOfClass: [NSString class]]) {
						MADCLIMigError(diagnostics, @"unknown-decision",
									   [NSString stringWithFormat: @"The field '%@' has a non-string decision.", oldName],
									   nil, nil);
						continue;
					}
					NSString *decisionName = decisionObject;
					if (decisionName == nil) {
						MADCLIMigError(diagnostics, @"unresolved-field",
									   [NSString stringWithFormat: @"The field '%@' has no decision.", oldName],
									   nil, nil);
						continue;
					}
					if ([decisionName isEqualToString: @"unresolved"]) {
						MADCLIMigError(diagnostics, @"unresolved-field",
									   [NSString stringWithFormat: @"The field '%@' is still unresolved.", oldName],
									   nil, nil);
						continue;
					}
					if ([decisionName isEqualToString: @"map"] || [decisionName isEqualToString: @"keep"]) {
						id toName = decision[@"to"];
						MADCLISnapshotField *targetField = [toName isKindOfClass: [NSString class]]
							? [occurrence.targetSnapshotTable fieldNamed: toName] : nil;
						if (targetField == nil) {
							MADCLIMigError(diagnostics, @"unknown-field",
										   [NSString stringWithFormat:
											@"The mapping for '%@' names a field the snapshot lacks.", oldName],
										   nil, nil);
							continue;
						}
						mapping.targetName = toName;
						mapping.targetField = targetField;
						resolved = YES;
					} else if ([decisionName isEqualToString: @"drop"]) {
						mapping.dropped = YES;
						resolved = YES;
					} else if ([decisionName isEqualToString: @"add"]) {
						MADCLIMigError(diagnostics, @"unknown-decision",
									   [NSString stringWithFormat:
										@"The field '%@' has an unknown decision '%@'.", oldName, decisionName],
									   nil, nil);
						continue;
					} else {
						MADCLIMigError(diagnostics, @"unknown-decision",
									   [NSString stringWithFormat:
										@"The field '%@' has an unknown decision '%@'.", oldName, decisionName],
									   nil, nil);
						continue;
					}
				}
				if (!resolved) continue;
				if (!mapping.dropped) {
					if ([targetNames containsObject: mapping.targetName]) {
						MADCLIMigError(diagnostics, @"ambiguous-mapping",
									   [NSString stringWithFormat: @"Two stored fields map to '%@'.", mapping.targetName],
									   nil, nil);
						continue;
					}
					[targetNames addObject: mapping.targetName];
				}
				occurrence.mappingsByOldName[oldName] = mapping;
				MADCLIMigAddMappingForKey(mappingsByOldSchemaField, MADCLIMigObjectKey(storedField), mapping);
			}
		}
		[occurrences addObject: occurrence];
	}

	NSMutableDictionary<NSNumber *, MADCLISourceFieldMapping *> *leafFieldMappings = [NSMutableDictionary dictionary];
	NSMutableSet<NSNumber *> *leafQueryFieldIDs = [NSMutableSet set];
	NSMutableArray<MADCLISourceFormulaField *> *formulaFields = [NSMutableArray array];
	for (MADCLISourceOccurrence *occurrence in occurrences) {
		RptqQueryTable *queryTable = occurrence.queryTable;
		NSArray<RptqQueryField *> *queryFields = [queryTable.hasQueryFields.allObjects sortedArrayUsingComparator:
			^NSComparisonResult(RptqQueryField *a, RptqQueryField *b) {
				return [@(a.identifier) compare: @(b.identifier)];
			}];
		for (RptqQueryField *queryField in queryFields) {
			[leafQueryFieldIDs addObject: @(queryField.identifier)];
			if (!occurrence.hasValidTarget) continue;
			RptqDatabaseSchemaField *oldSchemaField = queryField.databaseSchemaField;
			if (oldSchemaField == nil) {
				MADCLIMigError(diagnostics, @"dangling-reference",
							   [NSString stringWithFormat:
								@"The query field %lld in query %lld has no schema field.",
								(long long)queryField.identifier, (long long)leaf.identifier],
							   nil, @{ @"queryField": @(queryField.identifier) });
				continue;
			}
			NSString *oldName = oldSchemaField.name ?: @"";
			MADCLISourceFieldMapping *mapping = occurrence.mappingsByOldName[oldName];
			if (mapping == nil) {
				MADCLIMigError(diagnostics, @"dangling-reference",
							   [NSString stringWithFormat:
								@"The query field %lld in query %lld binds field '%@', which table occurrence %lu does not define.",
								(long long)queryField.identifier, (long long)leaf.identifier, oldName,
								(unsigned long)([orderedTables indexOfObject: queryTable] + 1)],
							   nil, @{ @"queryField": @(queryField.identifier) });
				continue;
			}
			leafFieldMappings[@(queryField.identifier)] = mapping;
			MADCLIMigAddMappingForKey(mappingsByOldSchemaField, MADCLIMigObjectKey(oldSchemaField), mapping);
			MADCLISourceFormulaField *formulaField = [[MADCLISourceFormulaField alloc] init];
			formulaField.queryField = queryField;
			formulaField.oldName = oldName;
			formulaField.targetName = mapping.dropped ? oldName : (mapping.targetName ?: oldName);
			formulaField.outputKey = queryField.outputKey ?: @"";
			formulaField.dropped = mapping.dropped;
			NSMutableOrderedSet<NSString *> *qualifiers = [NSMutableOrderedSet orderedSet];
			if (queryTable.alias.length > 0) [qualifiers addObject: queryTable.alias];
			NSString *queryAlias = [queryTable queryAlias];
			if (queryAlias.length > 0) [qualifiers addObject: queryAlias];
			if (occurrence.oldTableName.length > 0) [qualifiers addObject: occurrence.oldTableName];
			formulaField.qualifiers = qualifiers.array;
			[formulaFields addObject: formulaField];
		}
	}

	NSArray<RptqQuery *> *allQueries = MADCLIMigAllQueries(model);
	NSMutableArray<RptqQuery *> *ancestors = [NSMutableArray array];
	NSMutableSet<NSNumber *> *discovered = [NSMutableSet setWithObject: @(leaf.identifier)];
	BOOL progress = YES;
	while (progress) {
		progress = NO;
		for (RptqQuery *candidate in allQueries) {
			if ([discovered containsObject: @(candidate.identifier)]) continue;
			for (RptqQueryTable *table in candidate.hasQueryTables) {
				if (table.upstreamQuery != nil &&
					[discovered containsObject: @(table.upstreamQuery.identifier)]) {
					[discovered addObject: @(candidate.identifier)];
					[ancestors addObject: candidate];
					progress = YES;
					break;
				}
			}
		}
	}

	NSMutableDictionary<NSNumber *, MADCLISourceFieldMapping *> *ancestorFieldMappings = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSNumber *, RptqQueryField *> *ancestorQueryFields = [NSMutableDictionary dictionary];
	for (RptqQuery *ancestor in ancestors) {
		NSArray<RptqQueryTable *> *tables = [ancestor.hasQueryTables.allObjects sortedArrayUsingComparator:
			^NSComparisonResult(RptqQueryTable *a, RptqQueryTable *b) {
				NSComparisonResult ordered = [@(a.dropIndex) compare: @(b.dropIndex)];
				return ordered != NSOrderedSame ? ordered : [@(a.identifier) compare: @(b.identifier)];
			}];
		for (RptqQueryTable *table in tables) {
			NSArray<RptqQueryField *> *fields = [table.hasQueryFields.allObjects sortedArrayUsingComparator:
				^NSComparisonResult(RptqQueryField *a, RptqQueryField *b) {
					return [@(a.identifier) compare: @(b.identifier)];
				}];
			for (RptqQueryField *field in fields) {
				RptqDatabaseSchemaField *oldSchemaField = field.databaseSchemaField;
				if (oldSchemaField == nil) {
					MADCLIMigError(diagnostics, @"dangling-reference",
								   [NSString stringWithFormat:
									@"The composing field %lld in query %lld has no schema field.",
									(long long)field.identifier, (long long)ancestor.identifier],
								   nil, @{ @"queryField": @(field.identifier) });
					continue;
				}
				NSArray<MADCLISourceFieldMapping *> *list = mappingsByOldSchemaField[@(oldSchemaField.identifier)];
				if (list.count == 0) continue;
				NSMutableOrderedSet<NSString *> *outcomes = [NSMutableOrderedSet orderedSet];
				MADCLISourceFieldMapping *chosen = nil;
				for (MADCLISourceFieldMapping *mapping in list) {
					NSString *outcome = mapping.dropped
						? @"drop"
						: MADCLIMigTargetKey(mapping.targetTable.name, mapping.targetName);
					[outcomes addObject: outcome];
					if (chosen == nil) chosen = mapping;
				}
				if (outcomes.count > 1) {
					MADCLIMigError(diagnostics, @"ambiguous-reference",
								   [NSString stringWithFormat:
									@"The composing field %lld in query %lld projects field '%@' through more than one target mapping.",
									(long long)field.identifier, (long long)ancestor.identifier, oldSchemaField.name ?: @""],
								   nil, @{ @"queryField": @(field.identifier) });
					continue;
				}
				if ([outcomes.firstObject isEqualToString: @"drop"]) {
					MADCLIMigError(diagnostics, @"dangling-reference",
								   [NSString stringWithFormat:
									@"The composing field %lld in query %lld projects field '%@', which the plan drops.",
									(long long)field.identifier, (long long)ancestor.identifier, oldSchemaField.name ?: @""],
								   nil, @{ @"queryField": @(field.identifier) });
					continue;
				}
				ancestorFieldMappings[@(field.identifier)] = chosen;
				ancestorQueryFields[@(field.identifier)] = field;
			}
		}
	}

	migration.occurrences = occurrences;
	migration.leafFieldMappings = leafFieldMappings;
	migration.ancestors = ancestors;
	migration.ancestorFieldMappings = ancestorFieldMappings;
	migration.ancestorQueryFields = ancestorQueryFields;

	MADCLISourceFormulaResolver *formulaResolver =
		[[MADCLISourceFormulaResolver alloc] initWithFields: formulaFields];

	// Layout elements of the selected leaf: labels, links, aggregates, barcodes,
	// group keys, formatting and formulas all stay attached to their elements.
	NSMutableDictionary<NSNumber *, RptqDocumentElementFormula *> *formulas = [NSMutableDictionary dictionary];
	NSMutableSet<NSNumber *> *warnedLinks = [NSMutableSet set];
	BOOL (^validateLeafField)(RptqQueryField *, NSString *, NSNumber *, NSString *) =
		^BOOL(RptqQueryField *field, NSString *kind, NSNumber *elementID, NSString *role) {
		if (field == nil) return NO;
		NSNumber *key = @(field.identifier);
		if (![leafQueryFieldIDs containsObject: key]) {
			MADCLIMigError(diagnostics, @"dangling-reference",
						   [NSString stringWithFormat:
							@"The %@ element %@ binds query field %lld (%@), which is not part of query %lld.",
							kind, elementID, (long long)field.identifier, role, (long long)leaf.identifier],
						   elementID, @{ @"field": field.databaseSchemaField.name ?: @"",
										 @"queryField": @(field.identifier) });
			return NO;
		}
		MADCLISourceFieldMapping *mapping = leafFieldMappings[key];
		if (mapping == nil) {
			MADCLIMigError(diagnostics, @"dangling-reference",
						   [NSString stringWithFormat:
							@"The %@ element %@ binds field '%@', which is not part of the migration.",
							kind, elementID, role],
						   elementID, @{ @"field": role });
			return NO;
		}
		if (mapping.dropped) {
			MADCLIMigError(diagnostics, @"dangling-reference",
						   [NSString stringWithFormat:
							@"The %@ element %@ (%@) binds field '%@', which the plan drops.",
							kind, elementID, role, mapping.oldName],
						   elementID, @{ @"field": mapping.oldName });
			return NO;
		}
		return YES;
	};

	for (RptqDocumentSection *section in [leaf orderedLayoutSectionsForDocument: model]) {
		for (RptqDocumentSectionRows *row in section.hasRows) {
			NSArray<RptqDocumentElement *> *elements = [row.hasObjects.array sortedArrayUsingComparator:
				^NSComparisonResult(RptqDocumentElement *a, RptqDocumentElement *b) {
					return [@(a.identifier) compare: @(b.identifier)];
				}];
			for (RptqDocumentElement *element in elements) {
				NSNumber *elementID = @(element.identifier);
				if ([element isKindOfClass: [RptqDocumentElementLabelDataField class]]) {
					RptqDocumentElementLabelDataField *dataField = (RptqDocumentElementLabelDataField *)element;
					RptqQueryField *field = dataField.referencesQueryField;
					if (field != nil && validateLeafField(field, @"data-field", elementID, @"label")) {
						MADCLISourceFieldMapping *mapping = leafFieldMappings[@(field.identifier)];
						if (mapping != nil && !mapping.dropped &&
							![mapping.oldName isEqualToString: mapping.targetName]) {
							NSString *oldID = dataField.fieldID;
							NSString *newID = nil;
							if ([oldID isEqualToString: mapping.oldName]) {
								newID = mapping.targetName;
							} else if (oldID.length > 0) {
								NSMutableOrderedSet<NSString *> *prefixes = [NSMutableOrderedSet orderedSet];
								RptqQueryTable *table = field.inQueryTable;
								if (table.alias.length > 0) [prefixes addObject: table.alias];
								NSString *alias = [table queryAlias];
								if (alias.length > 0) [prefixes addObject: alias];
								if (table.databaseSchemaTable.name.length > 0) {
									[prefixes addObject: table.databaseSchemaTable.name];
								}
								NSString *oldSuffix = [NSString stringWithFormat: @".%@", mapping.oldName];
								for (NSString *prefix in prefixes) {
									NSString *oldKey = [prefix stringByAppendingString: oldSuffix];
									if ([oldID isEqualToString: oldKey]) {
										newID = [prefix stringByAppendingFormat: @".%@", mapping.targetName];
										break;
									}
								}
							}
							if (newID.length > 0 && ![newID isEqualToString: oldID]) {
								[migration.labelFieldIDUpdates addObject: @{ @"element": dataField,
																		   @"fieldID": newID }];
							}
						}
					}
				} else if ([element isKindOfClass: [RptqDocumentElementAggregate class]]) {
					RptqDocumentElementAggregate *aggregate = (RptqDocumentElementAggregate *)element;
					RptqQueryField *field = aggregate.aggregateField;
					if (field != nil) validateLeafField(field, @"aggregate", elementID, @"input");
					RptqDocumentElementFormula *formula = aggregate.aggregateFunction;
					if (formula != nil) formulas[@(formula.identifier)] = formula;
				} else if ([element isKindOfClass: [RptqDocumentElementBarcode class]]) {
					RptqDocumentElementBarcode *barcode = (RptqDocumentElementBarcode *)element;
					RptqQueryField *field1 = barcode.referencesField1;
					if (field1 != nil && validateLeafField(field1, @"barcode", elementID, @"input 1")) {
						MADCLISourceFieldMapping *mapping = leafFieldMappings[@(field1.identifier)];
						if (mapping != nil && !mapping.dropped &&
							![mapping.oldName isEqualToString: mapping.targetName] &&
							[barcode.inputField1 isEqualToString: mapping.oldName]) {
							[migration.barcodeInputUpdates addObject: @{ @"element": barcode,
																	   @"key": @"inputField1",
																	   @"value": mapping.targetName }];
						}
					}
					RptqQueryField *field2 = barcode.referencesField2;
					if (field2 != nil && validateLeafField(field2, @"barcode", elementID, @"input 2")) {
						MADCLISourceFieldMapping *mapping = leafFieldMappings[@(field2.identifier)];
						if (mapping != nil && !mapping.dropped &&
							![mapping.oldName isEqualToString: mapping.targetName] &&
							[barcode.inputField2 isEqualToString: mapping.oldName]) {
							[migration.barcodeInputUpdates addObject: @{ @"element": barcode,
																	   @"key": @"inputField2",
																	   @"value": mapping.targetName }];
						}
					}
				} else if ([element isKindOfClass: [RptqDocumentElementImage class]]) {
					RptqDocumentElementImage *image = (RptqDocumentElementImage *)element;
					RptqQueryField *field = image.referencesField;
					// A field-backed PNG stays bound to the same query field when a
					// plan maps/renames it (its databaseSchemaField updates in
					// place); a plan that drops or omits that field is refused as a
					// dangling reference instead of leaving an unusable binding.
					if (field != nil) validateLeafField(field, @"image", elementID, @"field");
				} else if ([element isKindOfClass: [RptqDocumentElementFormula class]]) {
					RptqDocumentElementFormula *formula = (RptqDocumentElementFormula *)element;
					formulas[elementID] = formula;
				} else if ([element isKindOfClass: [RptqDocumentElementLabelLink class]]) {
					// Label-link stores only opaque text and url strings; there is no
					// typed field relationship to follow, so it is preserved untouched.
					if (![warnedLinks containsObject: elementID]) {
						[warnedLinks addObject: elementID];
						MADCLIMigWarning(diagnostics, @"label-link-not-field-bound",
										 [NSString stringWithFormat:
											@"The label-link element %lld stores text and url as opaque strings with no typed field binding; they are preserved unchanged.",
											(long long)element.identifier],
										 elementID, nil);
					}
				}
			}
		}
	}

	NSMutableArray<NSDictionary *> *formulaRewrites = [NSMutableArray array];
	NSArray<RptqDocumentElementFormula *> *orderedFormulas = [formulas.allValues sortedArrayUsingComparator:
		^NSComparisonResult(RptqDocumentElementFormula *a, RptqDocumentElementFormula *b) {
			return [@(a.identifier) compare: @(b.identifier)];
		}];
	for (RptqDocumentElementFormula *formula in orderedFormulas) {
		NSString *source = formula.source;
		if (source.length == 0) continue;
		NSString *errorCode = nil;
		NSString *errorDetail = nil;
		NSString *rewritten = [formulaResolver rewriteSource: source errorCode: &errorCode errorDetail: &errorDetail];
		if (rewritten == nil) {
			MADCLIMigError(diagnostics, errorCode ?: @"unsupported-expression",
						   [NSString stringWithFormat:
							@"The formula element %lld cannot be migrated: %@.",
							(long long)formula.identifier, errorDetail ?: @"the expression is not supported"],
						   @(formula.identifier), @{ @"source": source });
			continue;
		}
		if (![rewritten isEqualToString: source]) {
			[migration.formulaSourceUpdates addObject: @{ @"element": formula, @"source": rewritten }];
			[formulaRewrites addObject: @{ @"element": @(formula.identifier),
										   @"before": source, @"after": rewritten }];
		}
	}
	migration.formulaRewrites = formulaRewrites;

	// Query structures bind fields through typed relationships; validate every
	// reference before any mutation and refuse a dropped field still in use.
	NSMutableDictionary<NSNumber *, NSString *> *queryFieldNames = [NSMutableDictionary dictionary];
	NSMutableSet<NSNumber *> *droppedQueryFieldIDs = [NSMutableSet set];
	for (MADCLISourceOccurrence *occurrence in occurrences) {
		for (MADCLISourceFieldMapping *mapping in occurrence.mappingsByOldName.allValues) {
			if (mapping.dropped) continue;
			for (RptqQueryField *field in occurrence.queryTable.hasQueryFields) {
				if (field.databaseSchemaField == mapping.oldSchemaField ||
					[field.databaseSchemaField.name isEqualToString: mapping.oldName]) {
					queryFieldNames[@(field.identifier)] = mapping.oldName;
				}
			}
		}
	}
	for (NSNumber *key in leafFieldMappings) {
		MADCLISourceFieldMapping *mapping = leafFieldMappings[key];
		if (mapping.dropped) [droppedQueryFieldIDs addObject: key];
		queryFieldNames[key] = mapping.oldName;
	}

	void (^validateQueryStructure)(RptqQuery *, BOOL) = ^(RptqQuery *query, BOOL isLeaf) {
		NSMutableSet<NSNumber *> *queryFieldIDs = [NSMutableSet set];
		for (RptqQueryTable *table in query.hasQueryTables) {
			for (RptqQueryField *field in table.hasQueryFields) {
				[queryFieldIDs addObject: @(field.identifier)];
				if (isLeaf && field.databaseSchemaField == nil) {
					MADCLIMigError(diagnostics, @"dangling-reference",
								   [NSString stringWithFormat:
									@"The query field %lld in query %lld has no schema field.",
									(long long)field.identifier, (long long)query.identifier],
								   nil, @{ @"queryField": @(field.identifier) });
				}
			}
		}
		BOOL (^checkField)(RptqQueryField *, NSString *, NSString *, NSNumber *) =
			^BOOL(RptqQueryField *field, NSString *role, NSString *owner, NSNumber *ownerID) {
			if (field == nil) {
				MADCLIMigError(diagnostics, @"dangling-reference",
							   [NSString stringWithFormat: @"The %@ in query %lld has no field.",
								role, (long long)query.identifier],
							   nil, @{ @"query": @(query.identifier), (owner ?: @"owner"): (ownerID ?: @0) });
				return NO;
			}
			NSNumber *key = @(field.identifier);
			if (![queryFieldIDs containsObject: key]) {
				MADCLIMigError(diagnostics, @"dangling-reference",
							   [NSString stringWithFormat:
								@"The %@ %@ in query %lld binds query field %lld, which is not part of the query.",
								role, owner, (long long)query.identifier, (long long)field.identifier],
							   nil, @{ @"query": @(query.identifier), @"queryField": key });
				return NO;
			}
			if (isLeaf && [droppedQueryFieldIDs containsObject: key]) {
				MADCLIMigError(diagnostics, @"dangling-reference",
							   [NSString stringWithFormat:
								@"The %@ %@ in query %lld binds field '%@', which the plan drops.",
								role, owner, (long long)query.identifier,
								queryFieldNames[key] ?: field.databaseSchemaField.name ?: @""],
							   nil, @{ @"query": @(query.identifier), @"queryField": key });
				return NO;
			}
			return YES;
		};
		for (RptqQueryLinks *link in query.hasQueryLinks) {
			NSString *owner = [NSString stringWithFormat: @"join %lld", (long long)link.identifier];
			checkField(link.hasLeftField, @"join", owner, @(link.identifier));
			checkField(link.hasRightField, @"join", owner, @(link.identifier));
		}
		for (RptqQueryPredicate *predicate in query.hasQueryPredicate) {
			NSString *owner = [NSString stringWithFormat: @"predicate %lld", (long long)predicate.identifier];
			if (predicate.hasLeftField != nil) checkField(predicate.hasLeftField, @"predicate", owner, @(predicate.identifier));
			if (predicate.hasRightField != nil) checkField(predicate.hasRightField, @"predicate", owner, @(predicate.identifier));
		}
		if (query.hasQuerySort != nil) {
			NSString *owner = [NSString stringWithFormat: @"sort %lld", (long long)query.hasQuerySort.identifier];
			checkField(query.hasQuerySort.hasField, @"sort", owner, @(query.hasQuerySort.identifier));
		}
		for (RptqQueryGroup *group in query.hasQueryGroups) {
			NSString *owner = [NSString stringWithFormat: @"group %lld", (long long)group.identifier];
			checkField(group.hasField, @"group", owner, @(group.identifier));
		}
	};
	validateQueryStructure(leaf, YES);
	for (RptqQuery *ancestor in ancestors) validateQueryStructure(ancestor, NO);

	migration.diagnostics = diagnostics;
	migration.hasErrors = NO;
	for (NSDictionary *diagnostic in diagnostics) {
		if ([diagnostic[@"severity"] isEqualToString: @"error"]) { migration.hasErrors = YES; break; }
	}
	return migration;
}

#pragma mark - Apply

- (nullable MADCLISourceFieldMapping *)mappingForQueryFieldIdentifier:(NSNumber *)identifier {
	MADCLISourceFieldMapping *mapping = self.leafFieldMappings[identifier];
	if (mapping != nil) return mapping;
	return self.ancestorFieldMappings[identifier];
}

- (void)updatePredicateCachesForQuery:(RptqQuery *)query {
	for (RptqQueryPredicate *predicate in query.hasQueryPredicate) {
		if (predicate.hasLeftField != nil) {
			MADCLISourceFieldMapping *mapping =
				[self mappingForQueryFieldIdentifier: @(predicate.hasLeftField.identifier)];
			if (mapping != nil && !mapping.dropped && predicate.leftFieldID != nil &&
				[mapping.oldName isEqualToString: mapping.targetName] == NO &&
				[predicate.leftFieldID isEqualToString: mapping.oldName]) {
				predicate.leftFieldID = mapping.targetName;
			}
		}
		if (predicate.hasRightField != nil) {
			MADCLISourceFieldMapping *mapping =
				[self mappingForQueryFieldIdentifier: @(predicate.hasRightField.identifier)];
			if (mapping != nil && !mapping.dropped && predicate.rigthFieldID != nil &&
				[mapping.oldName isEqualToString: mapping.targetName] == NO &&
				[predicate.rigthFieldID isEqualToString: mapping.oldName]) {
				predicate.rigthFieldID = mapping.targetName;
			}
		}
	}
}

static NSString *MADCLIMigQueryTableAlias(RptqQueryTable *table, NSString *fallback) {
	if (table.alias.length > 0) return table.alias;
	if (table.upstreamQuery.name.length > 0) return table.upstreamQuery.name;
	if (table.databaseSchemaTable.name.length > 0) return table.databaseSchemaTable.name;
	return fallback;
}

- (void)refreshLinkCachesForQuery:(RptqQuery *)query {
	for (RptqQueryLinks *link in query.hasQueryLinks) {
		if (link.hasLeftField != nil) {
			NSString *name = link.hasLeftField.databaseSchemaField.name;
			if (name.length > 0) link.fieldLeftID = name;
			NSString *table = MADCLIMigQueryTableAlias(link.hasLeftField.inQueryTable, link.tableLeftID);
			if (table.length > 0) link.tableLeftID = table;
		}
		if (link.hasRightField != nil) {
			NSString *name = link.hasRightField.databaseSchemaField.name;
			if (name.length > 0) link.fieldRightID = name;
			NSString *table = MADCLIMigQueryTableAlias(link.hasRightField.inQueryTable, link.tableRightID);
			if (table.length > 0) link.tableRightID = table;
		}
	}
}

- (RptqDatabaseSchemaTable *)materializeSnapshotTable:(MADCLISnapshotTable *)snapshotTable
											database:(RptqDatabase *)database
											 context:(RptqStoreContext *)context
											fieldMap:(NSMutableDictionary<NSString *, RptqDatabaseSchemaField *> *)fieldMap
									   detachedFields:(NSMutableArray<RptqDatabaseSchemaField *> *)detachedFields {
	NSString *name = snapshotTable.name.lastObject ?: @"";
	RptqDatabaseSchemaTable *table = [database getTableWithName: name];
	if (table == nil) {
		table = [RptqDatabaseSchemaTable newDatabaseSchemaTableFactoryForManagedObjectContext: context
																						  name: name
																				  andQueryable: YES];
		[database addHasTablesObject: table];
	} else {
		table.queryable = YES;
	}
	NSMutableDictionary<NSString *, RptqDatabaseSchemaField *> *existing = [NSMutableDictionary dictionary];
	for (RptqDatabaseSchemaField *field in table.hasFields) {
		if (field.name.length > 0) existing[field.name] = field;
	}
	NSMutableArray<RptqDatabaseSchemaField *> *desired = [NSMutableArray array];
	for (MADCLISnapshotField *snapshotField in snapshotTable.fields) {
		RptqDatabaseSchemaField *field = existing[snapshotField.name];
		if (field == nil) {
			MADDatabaseField *definition = [[MADDatabaseField alloc] initWithName: snapshotField.name];
			field = [RptqDatabaseSchemaField newDatabaseSchemaFieldFactoryForManagedObjectContext: context
																						  andField: definition];
		}
		field.dataType = snapshotField.dataType;
		field.dataTypeNative = snapshotField.nativeType;
		field.width = snapshotField.width;
		field.decimals = snapshotField.scale;
		field.primaryKey = snapshotField.primaryKey;
		[desired addObject: field];
		[existing removeObjectForKey: snapshotField.name];
		fieldMap[MADCLIMigTargetKey(snapshotTable.name, snapshotField.name)] = field;
	}
	if (existing.count > 0) [detachedFields addObjectsFromArray: existing.allValues];
	table.hasFields = [NSOrderedSet orderedSetWithArray: desired];
	return table;
}

- (BOOL)applyToContext:(RptqStoreContext *)context error:(NSError **)error {
	if (self.hasErrors) {
		if (error) *error = MADCLIAuthoringError(@"E_UNSUPPORTED",
			@"The migration has unresolved diagnostics and cannot be applied.", @"apply");
		return NO;
	}
	if (context == nil || self.model == nil || context != self.model.storeContext) {
		if (error) *error = MADCLIAuthoringError(@"E_INPUT",
			@"The migration does not belong to this document store context.", @"apply");
		return NO;
	}
	RptqQuery *leaf = self.leaf;
	RptqDatabase *database = leaf.inDatabase;
	if (database == nil) {
		if (error) *error = MADCLIAuthoringError(@"E_BINDING",
			[NSString stringWithFormat: @"Query %lld has no database binding.", (long long)leaf.identifier], @"apply");
		return NO;
	}

	NSMutableSet<NSString *> *updateTargetTableKeys = [NSMutableSet set];
	for (MADCLISourceOccurrence *occurrence in self.occurrences) {
		if (occurrence.hasValidTarget && occurrence.needsUpdate) {
			[updateTargetTableKeys addObject: MADCLIMigTableKey(occurrence.targetSnapshotTable.name)];
		}
	}
	NSMutableDictionary<NSString *, RptqDatabaseSchemaTable *> *targetTables = [NSMutableDictionary dictionary];
	NSMutableDictionary<NSString *, RptqDatabaseSchemaField *> *targetFields = [NSMutableDictionary dictionary];
	NSMutableArray<RptqDatabaseSchemaField *> *detachedFields = [NSMutableArray array];
	NSMutableArray<RptqDatabaseSchemaTable *> *retiredTables = [NSMutableArray array];
	for (MADCLISourceOccurrence *occurrence in self.occurrences) {
		if (!occurrence.hasValidTarget) continue;
		MADCLISnapshotTable *snapshotTable = occurrence.targetSnapshotTable;
		NSString *tableKey = MADCLIMigTableKey(snapshotTable.name);
		RptqDatabaseSchemaTable *table = targetTables[tableKey];
		if (table == nil) {
			if ([updateTargetTableKeys containsObject: tableKey]) {
				table = [self materializeSnapshotTable: snapshotTable
												database: database
												 context: context
												fieldMap: targetFields
										   detachedFields: detachedFields];
				targetTables[tableKey] = table;
				RptqDatabaseSchemaTable *oldTable = occurrence.queryTable.databaseSchemaTable;
				if (oldTable != nil && oldTable != table &&
					![retiredTables containsObject: oldTable]) {
					[retiredTables addObject: oldTable];
				}
			} else {
				table = occurrence.queryTable.databaseSchemaTable;
				if (table != nil) {
					targetTables[tableKey] = table;
					for (MADCLISnapshotField *snapshotField in snapshotTable.fields) {
						RptqDatabaseSchemaField *field = MADCLIMigFieldNamed(table, snapshotField.name);
						if (field != nil) {
							targetFields[MADCLIMigTargetKey(snapshotTable.name, snapshotField.name)] = field;
						}
					}
				}
			}
		}
		occurrence.materializedTable = table;
		RptqDatabaseSchemaTable *priorTable = occurrence.queryTable.databaseSchemaTable;
		if (priorTable != nil && priorTable != table && ![retiredTables containsObject: priorTable]) {
			[retiredTables addObject: priorTable];
		}
		for (MADCLISourceFieldMapping *mapping in occurrence.mappingsByOldName.allValues) {
			if (mapping.dropped) {
				mapping.materializedField = nil;
				continue;
			}
			mapping.materializedField = targetFields[MADCLIMigTargetKey(mapping.targetTable.name, mapping.targetName)];
		}
	}

	// Remap the selected leaf's fields and drop explicitly unreferenced fields.
	for (MADCLISourceOccurrence *occurrence in self.occurrences) {
		if (!occurrence.hasValidTarget) continue;
		if (occurrence.materializedTable != nil) {
			occurrence.queryTable.databaseSchemaTable = occurrence.materializedTable;
		}
		NSArray<RptqQueryField *> *fields = [occurrence.queryTable.hasQueryFields.allObjects sortedArrayUsingComparator:
			^NSComparisonResult(RptqQueryField *a, RptqQueryField *b) {
				return [@(a.identifier) compare: @(b.identifier)];
			}];
		for (RptqQueryField *field in fields) {
			MADCLISourceFieldMapping *mapping = self.leafFieldMappings[@(field.identifier)];
			if (mapping == nil) continue;
			if (mapping.dropped) {
				[occurrence.queryTable removeHasQueryFieldsObject: field];
				NSError *deleteError = nil;
				if (![context deleteObject: field error: &deleteError]) {
					if (error) *error = deleteError ?: MADCLIAuthoringError(@"E_OUTPUT",
						@"The dropped query field could not be removed.", @"apply");
					return NO;
				}
				continue;
			}
			if (mapping.materializedField != nil) field.databaseSchemaField = mapping.materializedField;
		}
	}
	for (NSNumber *key in self.ancestorFieldMappings) {
		RptqQueryField *field = self.ancestorQueryFields[key];
		MADCLISourceFieldMapping *mapping = self.ancestorFieldMappings[key];
		if (field != nil && mapping.materializedField != nil) {
			field.databaseSchemaField = mapping.materializedField;
		}
	}

	NSMutableArray<RptqQuery *> *queries = [NSMutableArray arrayWithObject: leaf];
	[queries addObjectsFromArray: self.ancestors];
	for (RptqQuery *query in queries) {
		[self updatePredicateCachesForQuery: query];
		[self refreshLinkCachesForQuery: query];
	}

	for (NSDictionary *update in self.labelFieldIDUpdates) {
		RptqDocumentElementLabelDataField *element = update[@"element"];
		element.fieldID = update[@"fieldID"];
	}
	for (NSDictionary *update in self.barcodeInputUpdates) {
		RptqDocumentElementBarcode *element = update[@"element"];
		NSString *key = update[@"key"];
		if ([key isEqualToString: @"inputField1"]) element.inputField1 = update[@"value"];
		else if ([key isEqualToString: @"inputField2"]) element.inputField2 = update[@"value"];
	}
	for (NSDictionary *update in self.formulaSourceUpdates) {
		RptqDocumentElementFormula *element = update[@"element"];
		element.source = update[@"source"];
	}

	// Retire detached schema fields only when no query field still names one;
	// an unrelated query keeps its referenced schema objects intact.
	NSMutableSet<NSValue *> *referenced = [NSMutableSet set];
	for (RptqQueryField *field in [context objectsForEntity: NSStringFromClass([RptqQueryField class])]) {
		if (field.inQueryTable == nil) continue;
		if (field.databaseSchemaField != nil) {
			[referenced addObject: [NSValue valueWithPointer: (__bridge const void *)field.databaseSchemaField]];
		}
	}
	for (RptqDatabaseSchemaField *field in detachedFields) {
		NSValue *pointer = [NSValue valueWithPointer: (__bridge const void *)field];
		if ([referenced containsObject: pointer]) continue;
		if (field.inQueryField.count > 0 || field.inQuery.count > 0) continue;
		NSError *deleteError = nil;
		if (![context deleteObject: field error: &deleteError]) {
			if (error) *error = deleteError ?: MADCLIAuthoringError(@"E_OUTPUT",
				@"The retired schema field could not be removed.", @"apply");
			return NO;
		}
	}
	for (RptqDatabaseSchemaTable *oldTable in retiredTables) {
		BOOL stillUsed = NO;
		for (RptqQuery *query in queries) {
			for (RptqQueryTable *table in query.hasQueryTables) {
				if (table.databaseSchemaTable == oldTable) { stillUsed = YES; break; }
			}
			if (stillUsed) break;
		}
		if (!stillUsed) {
			for (RptqDatabase *other in self.model.hasDatabaseSchemas) {
				for (RptqQuery *query in other.hasQueries) {
					for (RptqQueryTable *table in query.hasQueryTables) {
						if (table.databaseSchemaTable == oldTable) { stillUsed = YES; break; }
					}
					if (stillUsed) break;
				}
				if (stillUsed) break;
			}
		}
		if (stillUsed) continue;
		[database removeHasTablesObject: oldTable];
		NSMutableArray<RptqDatabaseSchemaField *> *oldFields = [oldTable.hasFields.array mutableCopy] ?: [NSMutableArray array];
		oldTable.hasFields = [NSOrderedSet orderedSet];
		for (RptqDatabaseSchemaField *field in oldFields) {
			NSValue *pointer = [NSValue valueWithPointer: (__bridge const void *)field];
			if ([referenced containsObject: pointer]) continue;
			if (field.inQueryField.count > 0 || field.inQuery.count > 0) continue;
			NSError *deleteError = nil;
			if (![context deleteObject: field error: &deleteError]) {
				if (error) *error = deleteError ?: MADCLIAuthoringError(@"E_OUTPUT",
					@"The retired table field could not be removed.", @"apply");
				return NO;
			}
		}
		NSError *tableError = nil;
		if (![context deleteObject: oldTable error: &tableError]) {
			if (error) *error = tableError ?: MADCLIAuthoringError(@"E_OUTPUT",
				@"The retired schema table could not be removed.", @"apply");
			return NO;
		}
	}
	// Updating an element row through the store replaces its row without the
	// ordered-collection position column; dirty the loaded graph so the save
	// writes every collection's positions back from memory and the layout order
	// stays intact.
	if (self.formulaSourceUpdates.count > 0 || self.labelFieldIDUpdates.count > 0 ||
		self.barcodeInputUpdates.count > 0) {
		[context markAllLoadedObjectsChanged];
	}
	return YES;
}

@end
