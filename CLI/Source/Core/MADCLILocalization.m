//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLILocalization.m
//  MAD Designer
//

#import "MADCLILocalization.h"

NSString * const MADCLILocalizationErrorDomain = @"com.everydayapps.mad.cli.localization";

@interface MADCLILocalization ()

@property (nonatomic, copy) NSDictionary *registry;
@property (nonatomic, copy) NSString *selectedLocaleIdentifier;
@property (nonatomic, strong) NSLock *lock;

- (instancetype)initWithRegistryURL:(nullable NSURL *)url;

@end

#pragma mark - Locale tags

static NSArray <NSString *> *MADCLISupportedLocaleIdentifiers(void) {
	static NSArray <NSString *> *identifiers = nil;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		identifiers = @[ @"en", @"zh-Hans", @"ja", @"pt-BR", @"de", @"es" ];
	});
	return identifiers;
}

static NSString *MADCLINormalizedLocaleIdentifier(NSString *identifier) {
	NSString *trimmed = [identifier stringByTrimmingCharactersInSet:
		[NSCharacterSet whitespaceAndNewlineCharacterSet]];
	return [trimmed stringByReplacingOccurrencesOfString: @"_" withString: @"-"];
}

/// The exact tag first, then each supported parent tag.  Parent matching
/// deliberately does not widen a script: zh-Hant has only the parent zh, which
/// is not a supported tag, so it does not become zh-Hans.
static NSString *MADCLIResolvedLocaleIdentifier(NSString *identifier) {
	NSString *candidate = MADCLINormalizedLocaleIdentifier(identifier);
	NSArray <NSString *> *supported = MADCLISupportedLocaleIdentifiers();

	while (candidate.length > 0) {
		for (NSString *tag in supported) {
			if ([tag caseInsensitiveCompare: candidate] == NSOrderedSame) return tag;
		}
		NSRange separator = [candidate rangeOfString: @"-" options: NSBackwardsSearch];
		if (separator.location == NSNotFound) break;
		candidate = [candidate substringToIndex: separator.location];
	}
	return nil;
}

static BOOL MADCLILocaleUsesSingleCategory(NSString *locale) {
	return [locale isEqualToString: @"zh-Hans"] || [locale isEqualToString: @"ja"];
}

#pragma mark - Registry discovery

/// An argument from $MAD_CLI_MESSAGES or MAD_CLI_MESSAGES_PATH may name the
/// registry itself or a directory holding Messages.json.
static NSString *MADCLIRegistryPathFromArgument(NSString *argument) {
	NSString *path = [argument stringByExpandingTildeInPath];
	BOOL isDirectory = NO;
	if ([[NSFileManager defaultManager] fileExistsAtPath: path isDirectory: &isDirectory]) {
		if (isDirectory) return [path stringByAppendingPathComponent: @"Messages.json"];
		return path;
	}
	if ([path.pathExtension caseInsensitiveCompare: @"json"] == NSOrderedSame) return path;
	return [path stringByAppendingPathComponent: @"Messages.json"];
}

static NSString *MADCLIExecutableDirectoryPath(void) {
	NSString *path = [NSBundle mainBundle].executablePath;
	if (path.length == 0) {
		NSArray <NSString *> *arguments = [NSProcessInfo processInfo].arguments;
		if (arguments.count > 0) path = arguments.firstObject;
	}
	if (path.length == 0) return nil;
	if (![path isAbsolutePath]) {
		path = [[[NSFileManager defaultManager] currentDirectoryPath] stringByAppendingPathComponent: path];
	}
	return [[path stringByResolvingSymlinksInPath] stringByDeletingLastPathComponent];
}

static NSURL *MADCLIDefaultRegistryURL(void) {
	NSMutableArray <NSString *> *candidates = [NSMutableArray array];

	NSString *environmentPath = [NSProcessInfo processInfo].environment[@"MAD_CLI_MESSAGES"];
	if (environmentPath.length > 0) {
		[candidates addObject: MADCLIRegistryPathFromArgument(environmentPath)];
	}

	NSString *executableDirectory = MADCLIExecutableDirectoryPath();
	if (executableDirectory.length > 0) {
		[candidates addObject:
			[executableDirectory stringByAppendingPathComponent: @"Resources/Messages.json"]];
		[candidates addObject:
			[[[executableDirectory stringByAppendingPathComponent: @"../share/mad/messages"]
				stringByStandardizingPath]
				stringByAppendingPathComponent: @"Messages.json"]];
		[candidates addObject:
			[[[executableDirectory stringByAppendingPathComponent: @"../Resources"]
				stringByStandardizingPath]
				stringByAppendingPathComponent: @"Messages.json"]];
	}

#ifdef MAD_CLI_MESSAGES_PATH
	[candidates addObject: MADCLIRegistryPathFromArgument(@MAD_CLI_MESSAGES_PATH)];
#endif

	NSFileManager *fileManager = [NSFileManager defaultManager];
	for (NSString *candidate in candidates) {
		if ([fileManager fileExistsAtPath: candidate]) return [NSURL fileURLWithPath: candidate];
	}
	return nil;
}

#pragma mark - Message values

static BOOL MADCLIIsDecimalToken(NSString *token) {
	if (token.length == 0) return NO;
	for (NSUInteger index = 0; index < token.length; index++) {
		unichar character = [token characterAtIndex: index];
		if (character < '0' || character > '9') return NO;
	}
	return YES;
}

static NSString *MADCLIDescriptionOfArgument(id argument) {
	if ([argument isKindOfClass: [NSString class]]) return argument;
	if ([argument isKindOfClass: [NSNumber class]]) return [argument stringValue];
	if (argument == [NSNull null]) return @"NULL";
	return [argument description] ?: @"";
}

/// A single-pass substitution: text introduced by one argument is never scanned
/// again for another placeholder.  Unknown or out-of-range tokens stay literal.
static NSString *MADCLIStringBySubstitutingPlaceholders(NSString *template,
													   NSArray *arguments,
													   BOOL substitutesCount,
													   NSInteger count) {
	if (template.length == 0) return template;

	NSMutableString *result = [NSMutableString stringWithCapacity: template.length];
	NSUInteger index = 0;
	while (index < template.length) {
		unichar character = [template characterAtIndex: index];
		if (character == '{') {
			NSRange searchRange = NSMakeRange(index + 1, template.length - index - 1);
			NSRange closing = [template rangeOfString: @"}" options: 0 range: searchRange];
			if (closing.location != NSNotFound) {
				NSString *token = [template substringWithRange:
					NSMakeRange(index + 1, closing.location - index - 1)];
				NSString *replacement = nil;
				if (substitutesCount && [token isEqualToString: @"count"]) {
					replacement = [NSString stringWithFormat: @"%ld", (long)count];
				} else if (MADCLIIsDecimalToken(token)) {
					NSUInteger argumentIndex = (NSUInteger)token.integerValue;
					if (argumentIndex < arguments.count) {
						replacement = MADCLIDescriptionOfArgument(arguments[argumentIndex]);
					}
				}
				if (replacement != nil) {
					[result appendString: replacement];
					index = closing.location + 1;
					continue;
				}
			}
		}
		[result appendString: [NSString stringWithCharacters: &character length: 1]];
		index++;
	}
	return result;
}

/// A language value is a string, a plural dictionary, or (for a singular
/// translation under review) { "value": ..., "review": true }.
static NSString *MADCLITextFromValue(id value) {
	if ([value isKindOfClass: [NSString class]]) {
		return [(NSString *)value length] > 0 ? value : nil;
	}
	if (![value isKindOfClass: [NSDictionary class]]) return nil;

	for (NSString *key in @[ @"other", @"one", @"value" ]) {
		id candidate = ((NSDictionary *)value)[key];
		if ([candidate isKindOfClass: [NSString class]] && [candidate length] > 0) return candidate;
	}
	return nil;
}

static NSString *MADCLIPluralTextFromValue(id value, NSString *locale, NSInteger count) {
	if ([value isKindOfClass: [NSString class]]) {
		return [(NSString *)value length] > 0 ? value : nil;
	}
	if (![value isKindOfClass: [NSDictionary class]]) return nil;

	NSArray <NSString *> *keys;
	if (MADCLILocaleUsesSingleCategory(locale)) {
		keys = @[ @"other", @"one", @"value" ];
	} else if (count == 1) {
		keys = @[ @"one", @"other", @"value" ];
	} else {
		keys = @[ @"other", @"one", @"value" ];
	}

	for (NSString *key in keys) {
		id candidate = ((NSDictionary *)value)[key];
		if ([candidate isKindOfClass: [NSString class]] && [candidate length] > 0) return candidate;
	}
	return nil;
}

#pragma mark -

@implementation MADCLILocalization

+ (NSArray <NSString *> *)supportedLocaleIdentifiers {
	return MADCLISupportedLocaleIdentifiers();
}

+ (NSDictionary *)messagesAtRegistryURL:(NSURL *)url {
	if (url == nil) return nil;

	NSData *data = [NSData dataWithContentsOfURL: url options: 0 error: NULL];
	if (data.length == 0) return nil;

	id object = [NSJSONSerialization JSONObjectWithData: data options: 0 error: NULL];
	if (![object isKindOfClass: [NSDictionary class]]) return nil;

	NSDictionary *root = object;
	NSNumber *version = root[@"version"];
	if (![version isKindOfClass: [NSNumber class]] || version.integerValue != 1) return nil;

	id messages = root[@"messages"];
	if (![messages isKindOfClass: [NSDictionary class]]) return nil;
	return messages;
}

+ (NSURL *)registryURLFromURL:(NSURL *)url {
	if (url == nil) return MADCLIDefaultRegistryURL();
	if (!url.isFileURL) return url;

	NSString *path = url.path;
	BOOL isDirectory = NO;
	if (path.length > 0 &&
		[[NSFileManager defaultManager] fileExistsAtPath: path isDirectory: &isDirectory] &&
		isDirectory) {
		return [url URLByAppendingPathComponent: @"Messages.json"];
	}
	return url;
}

+ (instancetype)localizationWithRegistryURL:(NSURL *)url {
	return [[self alloc] initWithRegistryURL: [self registryURLFromURL: url]];
}

+ (instancetype)sharedLocalization {
	static MADCLILocalization *shared = nil;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		shared = [[MADCLILocalization alloc] initWithRegistryURL: MADCLIDefaultRegistryURL()];
	});
	return shared;
}

- (instancetype)initWithRegistryURL:(NSURL *)url {
	self = [super init];
	if (self) {
		_lock = [[NSLock alloc] init];
		_selectedLocaleIdentifier = @"en";
		_registry = [MADCLILocalization messagesAtRegistryURL: url];
	}
	return self;
}

#pragma mark - Locale selection

- (BOOL)selectLocaleIdentifier:(NSString *)localeIdentifier error:(NSError **)error {
	NSString *normalized = localeIdentifier != nil ? MADCLINormalizedLocaleIdentifier(localeIdentifier) : @"";
	if (normalized.length == 0) {
		[self.lock lock];
		self.selectedLocaleIdentifier = @"en";
		[self.lock unlock];
		return YES;
	}

	NSString *resolved = MADCLIResolvedLocaleIdentifier(normalized);
	if (resolved == nil) {
		if (error != NULL) {
			NSString *supported = [MADCLISupportedLocaleIdentifiers() componentsJoinedByString: @", "];
			NSString *description = [self stringForMessageId: @"cli.error.unsupportedLocale"
													fallback: @"Unsupported locale '{0}'. Supported locales: {1}."
												   arguments: @[ normalized, supported ]];
			*error = [NSError errorWithDomain: MADCLILocalizationErrorDomain
										 code: MADCLILocalizationErrorUnsupportedLocale
									 userInfo: @{ NSLocalizedDescriptionKey: description }];
		}
		return NO;
	}

	[self.lock lock];
	self.selectedLocaleIdentifier = resolved;
	[self.lock unlock];
	return YES;
}

- (void)selectPreferredLocaleIdentifiers:(NSArray <NSString *> *)preferredIdentifiers {
	NSString *resolved = nil;
	for (NSString *identifier in preferredIdentifiers) {
		if (![identifier isKindOfClass: [NSString class]]) continue;
		resolved = MADCLIResolvedLocaleIdentifier(identifier);
		if (resolved != nil) break;
	}

	[self.lock lock];
	self.selectedLocaleIdentifier = resolved ?: @"en";
	[self.lock unlock];
}

- (NSString *)resolvedLocaleIdentifier {
	[self.lock lock];
	NSString *identifier = self.selectedLocaleIdentifier;
	[self.lock unlock];
	return identifier.length > 0 ? identifier : @"en";
}

- (NSArray <NSString *> *)availableLocaleIdentifiers {
	[self.lock lock];
	NSDictionary *registry = self.registry;
	[self.lock unlock];

	NSMutableArray <NSString *> *available = [NSMutableArray array];
	for (NSString *locale in MADCLISupportedLocaleIdentifiers()) {
		for (id entry in registry.allValues) {
			if (![entry isKindOfClass: [NSDictionary class]]) continue;
			id value = ((NSDictionary *)entry)[locale];
			if ([value isKindOfClass: [NSString class]] || [value isKindOfClass: [NSDictionary class]]) {
				[available addObject: locale];
				break;
			}
		}
	}
	return available;
}

#pragma mark - Lookup

/// The language's value for `messageId`, trying the selected language, then
/// English, and reporting which language produced the text so a plural uses the
/// matching rules.
- (id)valueForMessageId:(NSString *)messageId language:(NSString **)language {
	[self.lock lock];
	NSDictionary *registry = self.registry;
	NSString *selected = self.selectedLocaleIdentifier;
	[self.lock unlock];

	id entry = registry[messageId];
	if (![entry isKindOfClass: [NSDictionary class]]) return nil;

	id value = ((NSDictionary *)entry)[selected];
	if (value != nil && value != [NSNull null]) {
		if (language != NULL) *language = selected;
		return value;
	}

	value = ((NSDictionary *)entry)[@"en"];
	if (value != nil && value != [NSNull null]) {
		if (language != NULL) *language = @"en";
		return value;
	}
	return nil;
}

- (NSString *)stringForMessageId:(NSString *)messageId
						fallback:(NSString *)fallback
					   arguments:(nullable NSArray *)arguments {
	NSString *language = nil;
	id value = [self valueForMessageId: messageId language: &language];

	NSString *template = MADCLITextFromValue(value);
	if (template == nil && language != nil && ![language isEqualToString: @"en"]) {
		[self.lock lock];
		NSDictionary *registry = self.registry;
		[self.lock unlock];
		id english = ((NSDictionary *)registry[messageId])[@"en"];
		template = MADCLITextFromValue(english);
	}
	if (template == nil) template = fallback;

	return MADCLIStringBySubstitutingPlaceholders(template, arguments ?: @[], NO, 0);
}

- (NSString *)pluralStringForMessageId:(NSString *)messageId
							  fallback:(NSString *)fallback
								 count:(NSInteger)count
							 arguments:(nullable NSArray *)arguments {
	NSString *language = nil;
	id value = [self valueForMessageId: messageId language: &language];

	NSString *template = MADCLIPluralTextFromValue(value, language ?: @"en", count);
	if (template == nil && language != nil && ![language isEqualToString: @"en"]) {
		[self.lock lock];
		NSDictionary *registry = self.registry;
		[self.lock unlock];
		id english = ((NSDictionary *)registry[messageId])[@"en"];
		template = MADCLIPluralTextFromValue(english, @"en", count);
	}
	if (template == nil) template = fallback;

	return MADCLIStringBySubstitutingPlaceholders(template, arguments ?: @[], YES, count);
}

@end
