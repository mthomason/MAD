//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLILocalization.h
//  MAD Designer
//
//  The CLI's message registry and locale selection.  One checked-in registry
//  (CLI/Resources/Messages.json) holds every human-facing string the tool prints;
//  machine-facing text -- command names, flags, MADQL keywords, JSON keys, error
//  codes, type tags, exit codes -- is never translated and never stored here.
//
//  The registry is optional at run time.  When it is missing or unreadable the
//  selected locale still resolves, and every lookup returns the English fallback
//  its caller supplied.  Reading from the registry is thread-safe; the class
//  performs no locale-dependent parsing or number formatting.
//

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Failures raised before command work begins.  Message lookups never raise;
/// they fall back to English instead.
FOUNDATION_EXPORT NSString * const MADCLILocalizationErrorDomain;	// com.everydayapps.mad.cli.localization

typedef NS_ENUM(NSInteger, MADCLILocalizationErrorCode) {
	MADCLILocalizationErrorUnsupportedLocale = 1,
};

@interface MADCLILocalization : NSObject

/// en, zh-Hans, ja, pt-BR, de, es -- every language the CLI supports, in the
/// order the language list and help use.
+ (NSArray <NSString *> *)supportedLocaleIdentifiers;

/// A localization loaded from the registry at `url`.  When `url` is nil the
/// default search runs: $MAD_CLI_MESSAGES (a file, or a directory containing
/// Messages.json), <exe dir>/Resources/Messages.json,
/// <exe dir>/../share/mad/messages/Messages.json, <exe dir>/../Resources/
/// Messages.json, then MAD_CLI_MESSAGES_PATH when the build defines it as a
/// C string literal.  A missing registry is not an error.
+ (instancetype)localizationWithRegistryURL:(nullable NSURL *)url;

/// The process-wide instance, loaded with the default search.
+ (instancetype)sharedLocalization;

/// Languages with at least one message in the loaded registry, in
/// +supportedLocaleIdentifiers order.  Empty when no registry was loaded, or
/// when a registry carries no translated values.
@property (readonly, nonatomic, copy) NSArray <NSString *> *availableLocaleIdentifiers;

/// The canonical tag in use: en until a selection is made.
@property (readonly, nonatomic, copy) NSString *resolvedLocaleIdentifier;

/// Explicit selection (--locale, MAD_LOCALE).  Accepts BCP 47; '_' is
/// normalized to '-', and matching is case-insensitive.  The exact tag is
/// tried, then each supported parent tag, so de-DE resolves to de and
/// zh-Hans-CN resolves to zh-Hans; zh-Hant does not resolve to zh-Hans.
/// nil or an empty string selects en.  An explicitly unsupported tag returns
/// NO and fills `error`; the previous selection stays.
- (BOOL)selectLocaleIdentifier:(nullable NSString *)localeIdentifier error:(NSError **)error;

/// Implicit selection from platform UI preferences.  The first preference that
/// resolves wins, using the same exact-then-parent matching; when none resolves,
/// en is selected.  This never fails and fills no error.
- (void)selectPreferredLocaleIdentifiers:(NSArray <NSString *> *)preferredIdentifiers;

/// The selected language's text for `messageId`, replacing {0}..{N} with the
/// matching argument descriptions.  The registry's English text is tried before
/// `fallback`.  `arguments` may be nil.
- (NSString *)stringForMessageId:(NSString *)messageId
						fallback:(NSString *)fallback
					   arguments:(nullable NSArray *)arguments;

/// The plural form for `count`: one only when count == 1 in en, de, es and
/// pt-BR; other for every count in zh-Hans and ja.  {count} is replaced with
/// the count and then {0}..{N} are substituted from `arguments`.  The
/// registry's English text is tried before `fallback`.
- (NSString *)pluralStringForMessageId:(NSString *)messageId
							  fallback:(NSString *)fallback
								 count:(NSInteger)count
							 arguments:(nullable NSArray *)arguments;

- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
