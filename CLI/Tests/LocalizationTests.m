//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  LocalizationTests.m
//  MAD Designer
//
//  A standalone Foundation-only test for MADCLILocalization.  It is not an XCTest
//  bundle: CLI/Tests/run-localization-tests.sh compiles it with
//  xcrun --sdk macosx clang and runs it against CLI/Resources/Messages.json.
//

#import <Foundation/Foundation.h>
#import "MADCLILocalization.h"

#include <stdlib.h>

static NSUInteger MADTestCheckCount = 0;
static NSUInteger MADTestFailureCount = 0;

static void MADTestExpect(BOOL condition, NSString *format, ...) {
	MADTestCheckCount++;
	if (condition) return;

	MADTestFailureCount++;
	va_list arguments;
	va_start(arguments, format);
	NSString *message = [[NSString alloc] initWithFormat: format arguments: arguments];
	va_end(arguments);
	fprintf(stderr, "FAIL: %s\n", message.UTF8String);
}

static void MADTestExpectEqualObjects(id actual, id expected, NSString *format, ...)
	NS_FORMAT_FUNCTION(3, 4);

static void MADTestExpectEqualObjects(id actual, id expected, NSString *format, ...) {
	BOOL equal = (actual == expected) || [actual isEqual: expected];
	if (equal) {
		MADTestCheckCount++;
		return;
	}

	MADTestFailureCount++;
	va_list arguments;
	va_start(arguments, format);
	NSString *label = [[NSString alloc] initWithFormat: format arguments: arguments];
	va_end(arguments);
	NSString *expectedText = expected != nil ? [expected description] : @"(nil)";
	NSString *actualText = actual != nil ? [actual description] : @"(nil)";
	fprintf(stderr, "FAIL: %s (expected %s, got %s)\n",
			label.UTF8String, expectedText.UTF8String, actualText.UTF8String);
}

static NSDictionary *MADTestRegistryRoot(NSURL *registryURL) {
	NSData *data = [NSData dataWithContentsOfURL: registryURL options: 0 error: NULL];
	if (data == nil) return nil;
	id root = [NSJSONSerialization JSONObjectWithData: data options: 0 error: NULL];
	return [root isKindOfClass: [NSDictionary class]] ? root : nil;
}

#pragma mark - Selection

static void MADTestExactAndNormalizedSelection(NSURL *registryURL) {
	MADCLILocalization *localization = [MADCLILocalization localizationWithRegistryURL: registryURL];

	NSError *error = nil;
	MADTestExpect([localization selectLocaleIdentifier: @"pt-BR" error: &error],
				  @"an exact supported tag is accepted");
	MADTestExpect(error == nil, @"a successful selection fills no error");
	MADTestExpectEqualObjects(localization.resolvedLocaleIdentifier, @"pt-BR",
							  @"an exact selection resolves to the canonical tag");

	MADTestExpect([localization selectLocaleIdentifier: @"pt_BR" error: &error],
				  @"a tag with '_' is normalized and accepted");
	MADTestExpectEqualObjects(localization.resolvedLocaleIdentifier, @"pt-BR",
							  @"pt_BR resolves to pt-BR");

	MADTestExpect([localization selectLocaleIdentifier: @"ZH-hans" error: &error],
				  @"tag matching is case-insensitive");
	MADTestExpectEqualObjects(localization.resolvedLocaleIdentifier, @"zh-Hans",
							  @"a case-insensitive selection resolves to the canonical tag");

	MADTestExpect([localization selectLocaleIdentifier: @"zh-Hans-CN" error: &error],
				  @"a regional tag falls back to its supported parent");
	MADTestExpectEqualObjects(localization.resolvedLocaleIdentifier, @"zh-Hans",
							  @"zh-Hans-CN resolves to zh-Hans");

	MADTestExpect([localization selectLocaleIdentifier: @"de-DE" error: &error],
				  @"de-DE falls back to de");
	MADTestExpectEqualObjects(localization.resolvedLocaleIdentifier, @"de",
							  @"de-DE resolves to de");

	MADTestExpect([localization selectLocaleIdentifier: @"es-419" error: &error],
				  @"es-419 falls back to es");
	MADTestExpectEqualObjects(localization.resolvedLocaleIdentifier, @"es",
							  @"es-419 resolves to es");

	MADTestExpect([localization selectLocaleIdentifier: @"ja-JP" error: &error],
				  @"ja-JP falls back to ja");
	MADTestExpectEqualObjects(localization.resolvedLocaleIdentifier, @"ja",
							  @"ja-JP resolves to ja");

	MADTestExpect([localization selectLocaleIdentifier: @"en-US" error: &error],
				  @"en-US falls back to en");
	MADTestExpectEqualObjects(localization.resolvedLocaleIdentifier, @"en",
							  @"en-US resolves to en");

	MADTestExpect([localization selectLocaleIdentifier: nil error: &error],
				  @"nil selects the default");
	MADTestExpectEqualObjects(localization.resolvedLocaleIdentifier, @"en",
							  @"nil resolves to en");

	MADTestExpect([localization selectLocaleIdentifier: @"" error: &error],
				  @"an empty tag selects the default");
	MADTestExpectEqualObjects(localization.resolvedLocaleIdentifier, @"en",
							  @"an empty tag resolves to en");
}

static void MADTestUnsupportedSelection(NSURL *registryURL) {
	MADCLILocalization *localization = [MADCLILocalization localizationWithRegistryURL: registryURL];
	[localization selectLocaleIdentifier: @"de" error: NULL];

	NSError *error = nil;
	BOOL selected = [localization selectLocaleIdentifier: @"fr" error: &error];
	MADTestExpect(!selected, @"an explicit unsupported tag is rejected");
	MADTestExpectEqualObjects(error.domain, MADCLILocalizationErrorDomain,
							  @"an unsupported selection uses the localization error domain");
	MADTestExpect(error.code == MADCLILocalizationErrorUnsupportedLocale,
				  @"an unsupported selection uses the unsupported-locale code");
	MADTestExpect(error.localizedDescription.length > 0,
				  @"an unsupported selection explains itself");
	MADTestExpectEqualObjects(localization.resolvedLocaleIdentifier, @"de",
							  @"a rejected selection keeps the previous locale");

	error = nil;
	MADTestExpect(![localization selectLocaleIdentifier: @"zh-Hant" error: &error],
				  @"zh-Hant is not accepted explicitly");
	MADTestExpect(error != nil && error.code == MADCLILocalizationErrorUnsupportedLocale,
				  @"zh-Hant is unsupported, not remapped to zh-Hans");

	error = nil;
	MADTestExpect(![localization selectLocaleIdentifier: @"fr-CA" error: &error],
				  @"a tag whose parent is unsupported is rejected");
	MADTestExpect(error != nil && error.code == MADCLILocalizationErrorUnsupportedLocale,
				  @"fr-CA is unsupported");

	MADTestExpect(![localization selectLocaleIdentifier: @"fr" error: NULL],
				  @"error:NULL still reports failure through the return value");
}

static void MADTestImplicitSelection(NSURL *registryURL) {
	MADCLILocalization *localization = [MADCLILocalization localizationWithRegistryURL: registryURL];

	[localization selectPreferredLocaleIdentifiers: @[ @"fr-FR", @"zh-Hant", @"zh-Hant-TW" ]];
	MADTestExpectEqualObjects(localization.resolvedLocaleIdentifier, @"en",
							  @"unresolvable implicit preferences resolve to en, not zh-Hans");

	[localization selectPreferredLocaleIdentifiers: @[ @"fr-FR", @"pt_BR", @"de-DE" ]];
	MADTestExpectEqualObjects(localization.resolvedLocaleIdentifier, @"pt-BR",
							  @"the first resolvable implicit preference wins");

	[localization selectPreferredLocaleIdentifiers: @[ @"zh-Hans-CN" ]];
	MADTestExpectEqualObjects(localization.resolvedLocaleIdentifier, @"zh-Hans",
							  @"implicit preferences use exact-then-parent matching");

	[localization selectPreferredLocaleIdentifiers: @[]];
	MADTestExpectEqualObjects(localization.resolvedLocaleIdentifier, @"en",
							  @"an empty implicit preference list resolves to en");
}

#pragma mark - Lookup

static void MADTestLocalizedLookup(NSURL *registryURL) {
	NSDictionary *expected = @{
		@"en": @"Options",
		@"zh-Hans": @"选项",
		@"ja": @"オプション",
		@"pt-BR": @"Opções",
		@"de": @"Optionen",
		@"es": @"Opciones",
	};

	MADCLILocalization *localization = [MADCLILocalization localizationWithRegistryURL: registryURL];
	for (NSString *locale in [MADCLILocalization supportedLocaleIdentifiers]) {
		NSError *error = nil;
		MADTestExpect([localization selectLocaleIdentifier: locale error: &error],
					  @"%@ selects for the lookup test", locale);
		NSString *text = [localization stringForMessageId: @"cli.help.options"
												 fallback: @"caller fallback"
												arguments: nil];
		MADTestExpectEqualObjects(text, expected[locale], @"%@ returns its translated text", locale);
	}
}

static void MADTestPlaceholderSubstitution(NSURL *registryURL) {
	MADCLILocalization *localization = [MADCLILocalization localizationWithRegistryURL: registryURL];
	[localization selectLocaleIdentifier: @"en" error: NULL];

	NSString *documentError = [localization stringForMessageId: @"cli.error.documentUnreadable"
													  fallback: @"caller fallback"
													 arguments: @[ @"demo.mad", @"No such file" ]];
	MADTestExpectEqualObjects(documentError,
							  @"Cannot read the document demo.mad: No such file",
							  @"{0} and {1} are substituted");

	NSString *missing = [localization stringForMessageId: @"cli.message.doesNotExist"
												fallback: @"Value {0} and {1}."
											   arguments: @[ @"A", @"B" ]];
	MADTestExpectEqualObjects(missing, @"Value A and B.",
							  @"a missing message uses the caller fallback and substitutes it");

	NSString *outOfRange = [localization stringForMessageId: @"cli.message.doesNotExist"
												   fallback: @"Value {2}"
												  arguments: @[ @"A" ]];
	MADTestExpectEqualObjects(outOfRange, @"Value {2}",
							  @"an out-of-range placeholder stays literal");

	NSString *singlePass = [localization stringForMessageId: @"cli.message.doesNotExist"
												   fallback: @"{0}"
												  arguments: @[ @"{1}" ]];
	MADTestExpectEqualObjects(singlePass, @"{1}",
							  @"argument text is not rescanned for placeholders");

	NSString *unknownToken = [localization stringForMessageId: @"cli.message.doesNotExist"
													 fallback: @"{name}"
													arguments: @[ @"A" ]];
	MADTestExpectEqualObjects(unknownToken, @"{name}",
							  @"an unknown placeholder stays literal");

	NSString *nilArguments = [localization stringForMessageId: @"cli.help.options"
													 fallback: @"caller fallback"
													arguments: nil];
	MADTestExpectEqualObjects(nilArguments, @"Options", @"nil arguments are accepted");
}

static void MADTestPluralForms(NSURL *registryURL) {
	NSDictionary *expectedOne = @{
		@"en": @"1 row",
		@"zh-Hans": @"1 行",
		@"ja": @"1 行",
		@"pt-BR": @"1 linha",
		@"de": @"1 Zeile",
		@"es": @"1 fila",
	};
	NSDictionary *expectedTwo = @{
		@"en": @"2 rows",
		@"zh-Hans": @"2 行",
		@"ja": @"2 行",
		@"pt-BR": @"2 linhas",
		@"de": @"2 Zeilen",
		@"es": @"2 filas",
	};
	NSDictionary *expectedZero = @{
		@"en": @"0 rows",
		@"zh-Hans": @"0 行",
		@"ja": @"0 行",
		@"pt-BR": @"0 linhas",
		@"de": @"0 Zeilen",
		@"es": @"0 filas",
	};

	NSArray <NSString *> *locales = [MADCLILocalization supportedLocaleIdentifiers];
	for (NSString *locale in locales) {
		MADCLILocalization *localization = [MADCLILocalization localizationWithRegistryURL: registryURL];
		NSError *error = nil;
		MADTestExpect([localization selectLocaleIdentifier: locale error: &error],
					  @"%@ selects for the plural test", locale);

		NSString *one = [localization pluralStringForMessageId: @"cli.table.rowsCount"
													  fallback: @"{count} rows"
														 count: 1
													 arguments: nil];
		NSString *two = [localization pluralStringForMessageId: @"cli.table.rowsCount"
													  fallback: @"{count} rows"
														 count: 2
													 arguments: nil];
		NSString *zero = [localization pluralStringForMessageId: @"cli.table.rowsCount"
													   fallback: @"{count} rows"
														  count: 0
													  arguments: nil];
		MADTestExpectEqualObjects(one, expectedOne[locale], @"%@ singular row text", locale);
		MADTestExpectEqualObjects(two, expectedTwo[locale], @"%@ plural row text", locale);
		MADTestExpectEqualObjects(zero, expectedZero[locale],
								  @"%@ zero rows uses the plural category", locale);
	}

	MADCLILocalization *localization = [MADCLILocalization localizationWithRegistryURL: registryURL];
	[localization selectLocaleIdentifier: @"en" error: NULL];
	NSString *withArguments = [localization pluralStringForMessageId: @"cli.message.doesNotExist"
															fallback: @"{count} {0}"
															   count: 3
														   arguments: @[ @"things" ]];
	MADTestExpectEqualObjects(withArguments, @"3 things",
							  @"{count} and {0} are both substituted");

	NSArray <NSString *> *pluralIds = @[
		@"cli.table.rowsCount",
		@"cli.table.moreRows",
		@"cli.table.columnsOmitted",
		@"cli.doctor.summary.ok",
		@"cli.doctor.summary.problems",
	];
	NSArray <NSNumber *> *counts = @[ @0, @1, @2, @7 ];
	for (NSString *locale in locales) {
		MADCLILocalization *localizationForLocale = [MADCLILocalization localizationWithRegistryURL: registryURL];
		[localizationForLocale selectLocaleIdentifier: locale error: NULL];
		for (NSString *messageId in pluralIds) {
			for (NSNumber *count in counts) {
				NSString *text = [localizationForLocale pluralStringForMessageId: messageId
																		fallback: @"fallback {count}"
																		   count: count.integerValue
																	   arguments: nil];
				MADTestExpect(text.length > 0, @"%@ %@ count %@ is not empty",
							  locale, messageId, count);
				MADTestExpect([text rangeOfString: @"{"].location == NSNotFound,
							  @"%@ %@ count %@ leaves no open placeholder",
							  locale, messageId, count);
				MADTestExpect([text rangeOfString: @"}"].location == NSNotFound,
							  @"%@ %@ count %@ leaves no close placeholder",
							  locale, messageId, count);
				MADTestExpect([text rangeOfString: @"%@"].location == NSNotFound,
							  @"%@ %@ count %@ contains no raw %%@",
							  locale, messageId, count);
			}
		}
	}
}

#pragma mark - Registry fallback

static void MADTestMissingRegistry(void) {
	NSURL *missingURL = [NSURL fileURLWithPath: @"/nonexistent/mad-localization/Messages.json"];
	MADCLILocalization *localization = [MADCLILocalization localizationWithRegistryURL: missingURL];

	MADTestExpectEqualObjects(localization.availableLocaleIdentifiers, @[],
							  @"a missing registry reports no available locales");
	MADTestExpect([localization selectLocaleIdentifier: @"de" error: NULL],
				  @"a missing registry still accepts a supported locale");
	MADTestExpectEqualObjects(localization.resolvedLocaleIdentifier, @"de",
							  @"the selected tag resolves without a registry");
	MADTestExpectEqualObjects([localization stringForMessageId: @"cli.help.options"
													 fallback: @"Options fallback"
													arguments: nil],
							  @"Options fallback",
							  @"a missing registry uses the caller fallback");
	MADTestExpectEqualObjects([localization pluralStringForMessageId: @"cli.table.rowsCount"
														   fallback: @"{count} rows"
															  count: 4
														  arguments: nil],
							  @"4 rows",
							  @"a missing registry substitutes the plural fallback");
}

static void MADTestRegistrySearch(NSURL *realRegistryURL) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:
		[NSString stringWithFormat: @"mad-localization-%@", [NSUUID UUID].UUIDString]];

	NSError *error = nil;
	MADTestExpect([fileManager createDirectoryAtPath: directory
						 withIntermediateDirectories: YES
										  attributes: nil
											   error: &error],
				  @"create the temporary registry directory: %@", error);
	if (![fileManager fileExistsAtPath: directory]) return;

	NSDictionary *minimal = @{
		@"version": @1,
		@"messages": @{
			@"test.only": @{
				@"comment": @"test fixture",
				@"en": @"English",
				@"de": @"Deutsch",
			},
			@"test.englishOnly": @{
				@"comment": @"test fixture",
				@"en": @"English fallback",
				@"de": @"Deutscher Text",
			},
			@"test.plural": @{
				@"comment": @"test fixture",
				@"en": @{ @"one": @"one thing", @"other": @"many things" },
			},
		},
	};
	NSData *data = [NSJSONSerialization dataWithJSONObject: minimal options: 0 error: &error];
	NSString *path = [directory stringByAppendingPathComponent: @"Messages.json"];
	MADTestExpect(data != nil && [data writeToFile: path options: NSDataWritingAtomic error: &error],
				  @"write the temporary registry: %@", error);

	setenv("MAD_CLI_MESSAGES", directory.fileSystemRepresentation, 1);
	MADCLILocalization *fromDirectory = [MADCLILocalization localizationWithRegistryURL: nil];
	MADTestExpectEqualObjects(fromDirectory.availableLocaleIdentifiers, (@[ @"en", @"de" ]),
							  @"MAD_CLI_MESSAGES may name a directory");
	[fromDirectory selectLocaleIdentifier: @"de" error: NULL];
	MADTestExpectEqualObjects([fromDirectory stringForMessageId: @"test.only"
													  fallback: @"caller"
													 arguments: nil],
							  @"Deutsch",
							  @"the environment registry is read");

	setenv("MAD_CLI_MESSAGES", path.fileSystemRepresentation, 1);
	MADCLILocalization *fromFile = [MADCLILocalization localizationWithRegistryURL: nil];
	MADTestExpectEqualObjects(fromFile.availableLocaleIdentifiers, (@[ @"en", @"de" ]),
							  @"MAD_CLI_MESSAGES may name the file itself");

	[fromFile selectLocaleIdentifier: @"ja" error: NULL];
	MADTestExpectEqualObjects([fromFile stringForMessageId: @"test.englishOnly"
												 fallback: @"caller fallback"
												arguments: nil],
							  @"English fallback",
							  @"a missing language falls back to the registry's English text");
	MADTestExpectEqualObjects([fromFile pluralStringForMessageId: @"test.plural"
													   fallback: @"{count} fallback"
														  count: 1
													  arguments: nil],
							  @"one thing",
							  @"the English plural entry uses English plural rules");
	MADTestExpectEqualObjects([fromFile pluralStringForMessageId: @"test.plural"
													   fallback: @"{count} fallback"
														  count: 2
													  arguments: nil],
							  @"many things",
							  @"the English plural entry uses its other form");

	MADCLILocalization *explicit = [MADCLILocalization localizationWithRegistryURL: realRegistryURL];
	MADTestExpectEqualObjects(explicit.availableLocaleIdentifiers,
							  [MADCLILocalization supportedLocaleIdentifiers],
							  @"an explicit registry URL wins over the environment");
	MADTestExpectEqualObjects(explicit.availableLocaleIdentifiers,
							  (@[ @"en", @"zh-Hans", @"ja", @"pt-BR", @"de", @"es" ]),
							  @"the shipped registry provides every supported locale");

	unsetenv("MAD_CLI_MESSAGES");
	[fileManager removeItemAtPath: directory error: NULL];
}

#pragma mark - Structure

static NSArray <NSString *> *MADTestStringsInValue(id value) {
	if ([value isKindOfClass: [NSString class]]) return @[ value ];
	if (![value isKindOfClass: [NSDictionary class]]) return @[];

	NSMutableArray <NSString *> *strings = [NSMutableArray array];
	for (NSString *key in ((NSDictionary *)value).allKeys) {
		if ([key isEqualToString: @"review"]) continue;
		id candidate = ((NSDictionary *)value)[key];
		if ([candidate isKindOfClass: [NSString class]]) [strings addObject: candidate];
	}
	return strings;
}

static NSSet <NSString *> *MADTestPlaceholdersInValue(id value) {
	NSMutableSet <NSString *> *placeholders = [NSMutableSet set];
	for (NSString *text in MADTestStringsInValue(value)) {
		NSUInteger index = 0;
		while (index < text.length) {
			unichar character = [text characterAtIndex: index];
			if (character == '{') {
				NSRange searchRange = NSMakeRange(index + 1, text.length - index - 1);
				NSRange closing = [text rangeOfString: @"}" options: 0 range: searchRange];
				if (closing.location != NSNotFound) {
					[placeholders addObject:
						[text substringWithRange: NSMakeRange(index + 1, closing.location - index - 1)]];
					index = closing.location + 1;
					continue;
				}
			}
			index++;
		}
	}
	return placeholders;
}

static BOOL MADTestPlaceholderTokenIsValid(NSString *token) {
	if ([token isEqualToString: @"count"]) return YES;
	if (token.length == 0) return NO;
	for (NSUInteger index = 0; index < token.length; index++) {
		unichar character = [token characterAtIndex: index];
		if (character < '0' || character > '9') return NO;
	}
	return YES;
}

static void MADTestRegistryStructure(NSURL *registryURL) {
	NSDictionary *root = MADTestRegistryRoot(registryURL);
	MADTestExpect(root != nil, @"the registry parses as a JSON object");
	if (root == nil) return;

	MADTestExpectEqualObjects(root[@"version"], @1, @"the registry version is 1");
	NSDictionary *messages = root[@"messages"];
	MADTestExpect([messages isKindOfClass: [NSDictionary class]],
				  @"the registry has a messages object");
	if (![messages isKindOfClass: [NSDictionary class]]) return;
	MADTestExpect(messages.count > 0, @"the registry carries at least one message");

	NSArray <NSString *> *languages = @[ @"en", @"zh-Hans", @"ja", @"pt-BR", @"de", @"es" ];
	NSSet <NSString *> *languageSet = [NSSet setWithArray: languages];
	NSMutableArray <NSString *> *reviewed = [NSMutableArray array];
	NSUInteger reviewCount = 0;
	NSUInteger messageCount = 0;

	for (NSString *messageId in messages.allKeys) {
		messageCount++;
		id entryObject = messages[messageId];
		MADTestExpect([entryObject isKindOfClass: [NSDictionary class]],
					  @"%@ is an object", messageId);
		if (![entryObject isKindOfClass: [NSDictionary class]]) continue;
		NSDictionary *entry = entryObject;

		id comment = entry[@"comment"];
		MADTestExpect([comment isKindOfClass: [NSString class]] && [comment length] > 0,
					  @"%@ has a non-empty comment", messageId);
		for (NSString *key in entry.allKeys) {
			MADTestExpect([key isEqualToString: @"comment"] || [languageSet containsObject: key],
						  @"%@ has no unexpected key '%@'", messageId, key);
		}

		NSSet <NSString *> *englishPlaceholders = MADTestPlaceholdersInValue(entry[@"en"]);
		for (NSString *language in languages) {
			id value = entry[language];
			MADTestExpect(value != nil, @"%@ has a %@ value", messageId, language);
			if (value == nil) continue;

			if ([value isKindOfClass: [NSString class]]) {
				MADTestExpect([value length] > 0, @"%@ %@ is not empty", messageId, language);
			} else if ([value isKindOfClass: [NSDictionary class]]) {
				NSDictionary *dictionary = value;
				id review = dictionary[@"review"];
				if (review != nil) {
					MADTestExpect([review isKindOfClass: [NSNumber class]] && [review boolValue],
								  @"%@ %@ marks review as a true boolean", messageId, language);
					reviewCount++;
					[reviewed addObject: [NSString stringWithFormat: @"%@ %@", messageId, language]];
				}

				id singular = dictionary[@"value"];
				if (singular != nil) {
					MADTestExpect([singular isKindOfClass: [NSString class]] && [singular length] > 0,
								  @"%@ %@ has a non-empty value string", messageId, language);
					MADTestExpect(dictionary[@"one"] == nil && dictionary[@"other"] == nil,
								  @"%@ %@ does not mix value and plural forms", messageId, language);
				} else {
					id other = dictionary[@"other"];
					MADTestExpect([other isKindOfClass: [NSString class]] && [other length] > 0,
								  @"%@ %@ has a non-empty other form", messageId, language);
					if ([language isEqualToString: @"zh-Hans"] || [language isEqualToString: @"ja"]) {
						MADTestExpect(dictionary[@"one"] == nil,
									  @"%@ %@ uses only the other form", messageId, language);
					} else {
						id one = dictionary[@"one"];
						MADTestExpect([one isKindOfClass: [NSString class]] && [one length] > 0,
									  @"%@ %@ has a non-empty one form", messageId, language);
					}
				}
			} else {
				MADTestExpect(NO, @"%@ %@ is a string or an object", messageId, language);
			}

			NSSet <NSString *> *placeholders = MADTestPlaceholdersInValue(value);
			MADTestExpect([placeholders isEqualToSet: englishPlaceholders],
						  @"%@ %@ has the same placeholders as en (expected %@, got %@)",
						  messageId, language, englishPlaceholders, placeholders);
			for (NSString *placeholder in placeholders) {
				MADTestExpect(MADTestPlaceholderTokenIsValid(placeholder),
							  @"%@ %@ placeholder {%@} is well formed",
							  messageId, language, placeholder);
			}
			for (NSString *text in MADTestStringsInValue(value)) {
				MADTestExpect([text rangeOfString: @"%@"].location == NSNotFound,
							  @"%@ %@ contains no raw %%@", messageId, language);
			}
		}
	}

	MADTestExpect(reviewCount <= 12, @"the review list stays small (found %lu)",
				  (unsigned long)reviewCount);
	printf("\nMessages: %lu; review-flagged translations: %lu\n",
		   (unsigned long)messageCount, (unsigned long)reviewCount);
	for (NSString *item in reviewed) printf("  review: %s\n", item.UTF8String);
}

static void MADTestRequiredMessages(NSURL *registryURL) {
	NSDictionary *root = MADTestRegistryRoot(registryURL);
	NSDictionary *messages = root[@"messages"];
	if (![messages isKindOfClass: [NSDictionary class]]) {
		MADTestExpect(NO, @"the registry is available for the completeness check");
		return;
	}

	NSArray <NSString *> *commands = @[
		@"help", @"version", @"capabilities", @"contract", @"completion", @"doctor", @"demo",
		@"madql.run", @"madql.check", @"madql.plan",
		@"sources.list", @"sources.show", @"sources.test", @"sources.schema",
		@"inspect", @"schema", @"describe", @"query", @"validate", @"refresh", @"result",
		@"export", @"write",
		@"formats.list", @"formats.show",
		@"locales.list",
		@"credentials.status", @"credentials.add", @"credentials.list", @"credentials.check",
		@"credentials.remove", @"credentials.link", @"credentials.uses", @"credentials.rotate",
		@"credentials.disable", @"credentials.delete", @"credentials.template",
		@"serve",
	];
	for (NSString *command in commands) {
		NSString *messageId = [NSString stringWithFormat: @"cli.command.%@.summary", command];
		MADTestExpect(messages[messageId] != nil, @"the Stage 1 command %@ has a summary", command);
	}

	NSArray <NSString *> *options = @[
		@"json", @"out", @"format", @"bindings", @"against", @"limit", @"offset", @"columns",
		@"vertical", @"width", @"store", @"prompt", @"credentialsStdin", @"passwordStdin",
		@"credentialMap", @"credentialDir", @"nonInteractive", @"cached", @"generation",
		@"maxAgeSeconds", @"timeoutMs", @"maxRows", @"maxBytes", @"maxTempBytes", @"noClobber",
		@"locale",
	];
	for (NSString *option in options) {
		NSString *messageId = [NSString stringWithFormat: @"cli.option.%@", option];
		MADTestExpect(messages[messageId] != nil, @"the common option --%@ is described", option);
	}

	NSArray <NSString *> *errors = @[
		@"usage", @"unknownOption", @"missingValue", @"documentUnreadable", @"noResult",
		@"generationUnavailable", @"stale", @"credentialMissing", @"credentialDenied",
		@"credentialEndpointMismatch", @"credentialDisabled", @"sourceUnavailable",
		@"unsupported", @"cancelled", @"internal", @"unsupportedLocale",
	];
	for (NSString *errorName in errors) {
		NSString *messageId = [NSString stringWithFormat: @"cli.error.%@", errorName];
		MADTestExpect(messages[messageId] != nil, @"the common error %@ is described", errorName);
	}

	NSArray <NSString *> *tableMessages = @[
		@"cli.table.null", @"cli.table.empty", @"cli.table.rowsCount",
		@"cli.table.moreRows", @"cli.table.columnsOmitted",
	];
	for (NSString *messageId in tableMessages) {
		MADTestExpect(messages[messageId] != nil, @"the table marker %@ exists", messageId);
	}

	NSArray <NSString *> *prompts = @[
		@"cli.prompt.username", @"cli.prompt.password",
		@"cli.prompt.confirmPassword", @"cli.prompt.destination",
	];
	for (NSString *messageId in prompts) {
		MADTestExpect(messages[messageId] != nil, @"the credential prompt %@ exists", messageId);
	}

	NSArray <NSString *> *doctorAndCapabilities = @[
		@"cli.capabilities.heading.commands", @"cli.capabilities.heading.features",
		@"cli.capabilities.heading.drivers", @"cli.capabilities.heading.formats",
		@"cli.capabilities.heading.languages", @"cli.capabilities.available",
		@"cli.capabilities.unavailable",
		@"cli.doctor.heading", @"cli.doctor.check.installation", @"cli.doctor.check.drivers",
		@"cli.doctor.check.credentials", @"cli.doctor.check.locales",
		@"cli.doctor.check.messages", @"cli.doctor.status.ok",
		@"cli.doctor.status.warning", @"cli.doctor.status.error",
		@"cli.doctor.summary.ok", @"cli.doctor.summary.problems",
	];
	for (NSString *messageId in doctorAndCapabilities) {
		MADTestExpect(messages[messageId] != nil,
					  @"the doctor/capabilities label %@ exists", messageId);
	}
}

#pragma mark -

int main(int argc, const char *argv[]) {
	@autoreleasepool {
		unsetenv("MAD_CLI_MESSAGES");

		NSString *registryPath = argc > 1
			? [NSString stringWithUTF8String: argv[1]]
			: @"CLI/Resources/Messages.json";
		if (![registryPath isAbsolutePath]) {
			registryPath = [[[NSFileManager defaultManager] currentDirectoryPath]
				stringByAppendingPathComponent: registryPath];
		}
		NSURL *registryURL = [NSURL fileURLWithPath: registryPath];
		if (![[NSFileManager defaultManager] fileExistsAtPath: registryPath]) {
			fprintf(stderr, "FAIL: registry not found at %s\n", registryPath.UTF8String);
			return 1;
		}

		printf("MAD CLI localization tests\n");
		printf("Registry: %s\n", registryPath.UTF8String);
		printf("Error domain: %s\n", MADCLILocalizationErrorDomain.UTF8String);
		printf("Supported locales: %s\n",
			   [[[MADCLILocalization supportedLocaleIdentifiers]
				 componentsJoinedByString: @", "] UTF8String]);

		MADTestExpectEqualObjects(MADCLILocalizationErrorDomain,
								  @"com.everydayapps.mad.cli.localization",
								  @"the error domain is namespaced");
		MADTestExpectEqualObjects([MADCLILocalization supportedLocaleIdentifiers],
								  (@[ @"en", @"zh-Hans", @"ja", @"pt-BR", @"de", @"es" ]),
								  @"the supported locale list is fixed and ordered");

		MADTestExactAndNormalizedSelection(registryURL);
		MADTestUnsupportedSelection(registryURL);
		MADTestImplicitSelection(registryURL);
		MADTestLocalizedLookup(registryURL);
		MADTestPlaceholderSubstitution(registryURL);
		MADTestPluralForms(registryURL);
		MADTestMissingRegistry();
		MADTestRegistrySearch(registryURL);
		MADTestRegistryStructure(registryURL);
		MADTestRequiredMessages(registryURL);

		MADCLILocalization *shared = [MADCLILocalization sharedLocalization];
		MADTestExpect(shared == [MADCLILocalization sharedLocalization],
					  @"sharedLocalization returns one instance");
		MADTestExpectEqualObjects(shared.resolvedLocaleIdentifier, @"en",
								  @"the shared instance starts at en");

		printf("\n%lu checks, %lu failure%s\n",
			   (unsigned long)MADTestCheckCount,
			   (unsigned long)MADTestFailureCount,
			   MADTestFailureCount == 1 ? "" : "s");
		if (MADTestFailureCount > 0) {
			fprintf(stderr, "%lu check(s) failed\n", (unsigned long)MADTestFailureCount);
			return 1;
		}
		printf("PASS\n");
		return 0;
	}
}
