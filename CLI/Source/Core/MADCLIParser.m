//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIParser.m
//  mad
//

#import "MADCLIParser.h"

#if defined(_WIN32)
#include <io.h>
#define MADCLIisatty _isatty
#define MADCLIfileno _fileno
#else
#include <unistd.h>
#define MADCLIisatty isatty
#define MADCLIfileno fileno
#endif
#import "MADCLIKit.h"
#import "MADCLIHelp.h"
#import "MADCLILocalization.h"

#import <MAD/MADQLError.h>

static MADCLIOptionSpec *MADCLIGlobalOptionSpecNamed(NSString *name) {
	for (MADCLIOptionSpec *spec in MADCLIGlobalOptionSpecs()) {
		if ([spec.name isEqualToString: name]) return spec;
	}
	return nil;
}

static BOOL MADCLIIsGlobalOption(NSString *name) {
	return MADCLIGlobalOptionSpecNamed(name) != nil;
}

/// A usage failure discovered before the command function runs.  The parser
/// still has to honour --json: a machine caller gets the same envelope shape
/// as every command-level failure, in addition to the human stderr lines.
static void MADCLIEmitParseFailure(NSArray<NSString *> *arguments,
								   NSString *command,
								   NSString *reason,
								   NSString *message,
								   NSString *hint) {
	BOOL json = NO;
	for (NSUInteger i = 0; i < arguments.count; i++) {
		NSString *argument = arguments[i];
		if ([argument isEqualToString: @"--"]) break;
		if ([argument isEqualToString: @"--json"] || [argument isEqualToString: @"--json=true"]) {
			json = YES;
			break;
		}
		if ([argument isEqualToString: @"--locale"] || [argument isEqualToString: @"--color"]) i++;
	}
	if (!json) return;
	MADCLIContext *context = [[MADCLIContext alloc] init];
	context.commandPath = command.length > 0 ? command : @"help";
	context.jsonRequested = YES;
	MADCLICommandError *error = [MADCLICommandError errorWithCode: @"E_USAGE"
														 reason: reason
														message: message
														  phase: @"parse"];
	[context writeJSONObject: [[MADCLIOutcome failure: error] envelopeForCommand: context.commandPath]];
	if (hint.length > 0) [context writeErrorLine: hint];
}

/// An option before any command is still parsed and validated; an unknown or
/// incomplete one cannot silently fall through to general help.
static int MADCLIPreCommandUsageFailure(NSArray<NSString *> *arguments,
										NSString *reason,
										NSString *message) {
	MADCLIContext *context = [[MADCLIContext alloc] init];
	context.commandPath = @"help";
	[context writeErrorLine: message];
	MADCLIEmitParseFailure(arguments, @"", reason, message, nil);
	return MADCLIExitStatusUsage;
}


static void MADCLIInstallRegistry(void) {
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		MADCLICommandRegistry *registry = [MADCLICommandRegistry sharedRegistry];
		MADCLIRegisterDiscoveryCommands(registry);
		MADCLIRegisterReportCommands(registry);
		MADCLIRegisterQueryCommands(registry);
		MADCLIRegisterCredentialCommands(registry);
	});
}

static MADCLIOptionSpec *MADCLIOptionSpecNamed(NSArray<MADCLIOptionSpec *> *specs, NSString *name) {
	for (MADCLIOptionSpec *spec in specs) {
		if ([spec.name isEqualToString: name]) return spec;
	}
	return nil;
}

static NSString *MADCLICanonicalOptionName(NSString *name) {
	if ([name isEqualToString: @"o"]) return @"out";
	if ([name isEqualToString: @"f"]) return @"format";
	return name;
}

/// Parses the options and operands of one command.  Returns NO and fills a
/// usage error on an unknown, repeated or value-less option.
static BOOL MADCLIParseOptions(NSArray<NSString *> *arguments,
							   MADCLICommandSpec *spec,
							   NSMutableDictionary<NSString *, NSArray<NSString *> *> *values,
							   NSMutableArray<NSString *> *operands,
							   BOOL *helpRequested,
							   NSError **error) {
	NSMutableArray<MADCLIOptionSpec *> *specs = [NSMutableArray arrayWithArray: spec.options ?: @[]];
	BOOL afterTerminator = NO;
	NSUInteger index = 0;
	while (index < arguments.count) {
		NSString *argument = arguments[index];
		if (afterTerminator) {
			[operands addObject: argument];
			index++;
			continue;
		}
		if ([argument isEqualToString: @"--"]) {
			afterTerminator = YES;
			index++;
			continue;
		}
		if ([argument isEqualToString: @"-h"] || [argument isEqualToString: @"--help"]) {
			if (helpRequested) *helpRequested = YES;
			index++;
			continue;
		}
		if ([argument hasPrefix: @"-"] && argument.length > 1) {
			NSString *name = nil;
			NSString *value = nil;
			if ([argument hasPrefix: @"--"]) {
				name = [argument substringFromIndex: 2];
				NSRange equals = [name rangeOfString: @"="];
				if (equals.location != NSNotFound) {
					value = [name substringFromIndex: equals.location + 1];
					name = [name substringToIndex: equals.location];
				}
			} else {
				name = [argument substringFromIndex: 1];
			}
			name = MADCLICanonicalOptionName(name);
			MADCLIOptionSpec *option = MADCLIOptionSpecNamed(specs, name);
			BOOL global = MADCLIIsGlobalOption(name);
			if (option == nil && !global) {
				if (error) {
					NSString *option = [NSString stringWithFormat: @"--%@", name];
					*error = MADCLIUsageMessageError(@"cli.error.unknownOption",
													 [NSString stringWithFormat: @"Unknown option '%@'.", option],
													 @[ option ]);
				}
				return NO;
			}
			MADCLIOptionSpec *globalSpec = MADCLIGlobalOptionSpecNamed(name);
			BOOL takesValue = option != nil ? option.takesValue :
				(globalSpec != nil ? globalSpec.takesValue :
				 ([name isEqualToString: @"locale"] || [name isEqualToString: @"color"]));
			if (takesValue && value == nil) {
				index++;
				if (index >= arguments.count) {
					if (error) {
						NSString *option = [NSString stringWithFormat: @"--%@", name];
						*error = MADCLIUsageMessageError(@"cli.error.missingValue",
														 [NSString stringWithFormat: @"Option '%@' needs a value.", option],
														 @[ option ]);
					}
					return NO;
				}
				value = arguments[index];
			}
			if (!takesValue && value == nil) value = @"";
			if (values[name] != nil && (option == nil || !option.repeatable)) {
				if (error) *error = MADCLIUsageError([NSString stringWithFormat:
					@"Option '--%@' was given more than once.", name]);
				return NO;
			}
			NSMutableArray *list = [values[name] mutableCopy] ?: [NSMutableArray array];
			[list addObject: value ?: @""];
			values[name] = list;
			index++;
			continue;
		}
		[operands addObject: argument];
		index++;
	}
	return YES;
}

static NSString *MADCLICommandPathForSpec(MADCLICommandSpec *spec) {
	return spec.canonicalPath.length > 0 ? spec.canonicalPath : spec.path;
}

static BOOL colorEnabledForValues(NSDictionary<NSString *, NSArray<NSString *> *> *values);

/// Select a valid `--locale` before parsing, so a parse error is already in the
/// language the user asked for.  An unsupported tag is left for the normal
/// post-parse check, which reports it.
static void MADCLISelectLocaleFromArguments(NSArray<NSString *> *arguments) {
	for (NSUInteger i = 0; i < arguments.count; i++) {
		NSString *argument = arguments[i];
		if ([argument isEqualToString: @"--"]) break;
		NSString *tag = nil;
		if ([argument isEqualToString: @"--locale"] && i + 1 < arguments.count) {
			tag = arguments[i + 1];
		} else if ([argument hasPrefix: @"--locale="]) {
			tag = [argument substringFromIndex: @"--locale=".length];
		}
		if (tag.length > 0) {
			[[MADCLILocalization sharedLocalization] selectLocaleIdentifier: tag error: NULL];
			return;
		}
	}
}

static void MADCLIWriteHumanFailure(MADCLIContext *context, MADCLICommandError *error) {
	if (error == nil) return;
	NSString *message = error.message;
	if (error.messageId.length > 0) {
		message = [[MADCLILocalization sharedLocalization] stringForMessageId: error.messageId
																	 fallback: error.message
																	arguments: error.arguments];
	}
	[context writeErrorLine: [NSString stringWithFormat: @"error [%@]: %@", error.code, message]];
	if (error.reason.length > 0) {
		[context writeErrorLine: [NSString stringWithFormat: @"reason: %@", error.reason]];
	}
	if (error.phase.length > 0) {
		[context writeErrorLine: [NSString stringWithFormat: @"phase: %@", error.phase]];
	}
	if (error.sourceName.length > 0) {
		[context writeErrorLine: [NSString stringWithFormat: @"source: %@", error.sourceName]];
	}
	if (error.span.location != NSNotFound) {
		[context writeErrorLine: [NSString stringWithFormat: @"span: bytes %lu-%lu",
								  (unsigned long)error.span.location,
								  (unsigned long)(error.span.location + error.span.length)]];
	}
}

int MADCLIMain(NSArray<NSString *> *arguments) {
	MADCLIInstallRegistry();
	MADCLICommandRegistry *registry = [MADCLICommandRegistry sharedRegistry];
	MADCLISelectLocaleFromArguments(arguments);

	if (arguments.count == 0) {
		MADCLIContext *context = [[MADCLIContext alloc] init];
		context.commandPath = @"help";
		[context writeText: MADCLIGeneralHelp(context)];
		return MADCLIExitStatusSuccess;
	}
	if ([arguments.firstObject isEqualToString: @"--help"] || [arguments.firstObject isEqualToString: @"-h"]) {
		MADCLIContext *context = [[MADCLIContext alloc] init];
		context.commandPath = @"help";
		[context writeText: MADCLIGeneralHelp(context)];
		return MADCLIExitStatusSuccess;
	}
	// --version and -V are a shortcut only before a command, and everything else
	// on the line still has to parse: the other arguments are handed to the
	// version command rather than silently dropped.
	NSInteger versionIndex = NSNotFound;
	for (NSUInteger i = 0; i < arguments.count; ) {
		NSString *argument = arguments[i];
		if ([argument isEqualToString: @"--"]) break;
		if ([argument isEqualToString: @"--version"] || [argument isEqualToString: @"-V"]) {
			versionIndex = (NSInteger)i;
			break;
		}
		if (![argument hasPrefix: @"-"] || [argument isEqualToString: @"-"]) break;
		NSString *name = [argument hasPrefix: @"--"] ? [argument substringFromIndex: 2] : argument;
		NSRange equals = [name rangeOfString: @"="];
		if (equals.location != NSNotFound) name = [name substringToIndex: equals.location];
		BOOL takesValue = [name isEqualToString: @"locale"] || [name isEqualToString: @"color"];
		i += (takesValue && equals.location == NSNotFound) ? 2 : 1;
	}
	if (versionIndex != NSNotFound) {
		NSMutableArray<NSString *> *versionArguments = [NSMutableArray arrayWithObject: @"version"];
		for (NSUInteger i = 0; i < arguments.count; i++) {
			if (i != (NSUInteger)versionIndex) [versionArguments addObject: arguments[i]];
		}
		arguments = versionArguments;
	}

	NSUInteger commandIndex = 0;
	while (commandIndex < arguments.count) {
		NSString *candidate = arguments[commandIndex];
		if ([candidate isEqualToString: @"--"]) {
			commandIndex++;
			break;
		}
		if ([candidate hasPrefix: @"--"]) {
			NSString *name = [candidate substringFromIndex: 2];
			NSRange equals = [name rangeOfString: @"="];
			NSString *inlineValue = nil;
			if (equals.location != NSNotFound) {
				inlineValue = [name substringFromIndex: equals.location + 1];
				name = [name substringToIndex: equals.location];
			}
			MADCLIOptionSpec *spec = MADCLIGlobalOptionSpecNamed(name);
			if (spec == nil) {
				return MADCLIPreCommandUsageFailure(arguments, @"unknown_option",
					[NSString stringWithFormat: @"Unknown option '--%@'. Run 'mad help' for usage.", name]);
			}
			if (spec.takesValue) {
				NSString *value = inlineValue;
				if (value == nil) {
					if (commandIndex + 1 >= arguments.count) {
						return MADCLIPreCommandUsageFailure(arguments, @"missing_value",
							[NSString stringWithFormat: @"--%@ needs a value.", name]);
					}
					value = arguments[commandIndex + 1];
					commandIndex++;
				}
				if (value.length == 0) {
					return MADCLIPreCommandUsageFailure(arguments, @"missing_value",
						[NSString stringWithFormat: @"--%@ needs a value.", name]);
				}
				if ([name isEqualToString: @"color"] &&
					![@[ @"auto", @"always", @"never" ] containsObject: value.lowercaseString]) {
					return MADCLIPreCommandUsageFailure(arguments, @"invalid_option",
						@"--color accepts auto, always or never.");
				}
			} else if (inlineValue != nil) {
				return MADCLIPreCommandUsageFailure(arguments, @"invalid_option",
					[NSString stringWithFormat: @"--%@ does not take a value.", name]);
			}
			commandIndex++;
			continue;
		}
		if ([candidate hasPrefix: @"-"] && candidate.length > 1) {
			if (![candidate isEqualToString: @"-h"] && ![candidate isEqualToString: @"-V"]) {
				return MADCLIPreCommandUsageFailure(arguments, @"unknown_option",
					[NSString stringWithFormat: @"Unknown option '%@'. Run 'mad help' for usage.", candidate]);
			}
			commandIndex++;
			continue;
		}
		break;
	}
	if (commandIndex >= arguments.count) {
		MADCLIContext *context = [[MADCLIContext alloc] init];
		context.commandPath = @"help";
		[context writeText: MADCLIGeneralHelp(context)];
		return MADCLIExitStatusSuccess;
	}
	NSArray<NSString *> *commandArguments = [arguments subarrayWithRange: NSMakeRange(commandIndex, arguments.count - commandIndex)];
	NSUInteger consumed = 0;
	MADCLICommandSpec *spec = [registry specForArguments: commandArguments consumed: &consumed];
	if (spec == nil) {
		MADCLIContext *context = [[MADCLIContext alloc] init];
		context.commandPath = @"help";
		NSString *first = commandArguments.firstObject ?: arguments.firstObject ?: @"";
		MADCLILocalization *localization = [MADCLILocalization sharedLocalization];
		[context writeErrorLine: [localization stringForMessageId: @"cli.error.unknownCommand"
														   fallback: [NSString stringWithFormat: @"Unknown command '%@'.", first]
														  arguments: @[ first ]]];
		NSString *hint = [localization stringForMessageId: @"cli.error.unknownCommandHelp"
												 fallback: @"Run 'mad help' to see the implemented commands."
												arguments: @[]];
		[context writeErrorLine: hint];
		MADCLIEmitParseFailure(arguments, first, @"unknown_command",
			[NSString stringWithFormat: @"Unknown command '%@'.", first], nil);
		return MADCLIExitStatusUsage;
	}

	NSMutableDictionary<NSString *, NSArray<NSString *> *> *values = [NSMutableDictionary dictionary];
	NSMutableArray<NSString *> *operands = [NSMutableArray array];
	BOOL helpRequested = NO;
	NSError *parseError = nil;
	NSMutableArray<NSString *> *remaining = [NSMutableArray array];
	for (NSUInteger i = 0; i < arguments.count; i++) {
		if (i >= commandIndex && i < commandIndex + consumed) continue;
		[remaining addObject: arguments[i]];
	}
	NSArray<NSString *> *rest = remaining;
	if (!MADCLIParseOptions(rest, spec, values, operands, &helpRequested, &parseError)) {
		MADCLIContext *context = [[MADCLIContext alloc] init];
		context.commandPath = MADCLICommandPathForSpec(spec);
		[context writeErrorLine: [NSString stringWithFormat: @"error: %@", MADCLILocalizedErrorText(parseError)]];
		NSString *hint = [NSString stringWithFormat: @"Run 'mad help %@' for usage.", spec.path];
		[context writeErrorLine: hint];
		MADCLIEmitParseFailure(arguments, MADCLICommandPathForSpec(spec), @"invalid_option",
			MADCLILocalizedErrorText(parseError) ?: @"The arguments could not be parsed.", nil);
		return MADCLIExitStatusUsage;
	}

	if ([values[@"quiet"] count] > 0 && [values[@"verbose"] count] > 0) {
		MADCLIContext *conflict = [[MADCLIContext alloc] init];
		conflict.commandPath = MADCLICommandPathForSpec(spec);
		[conflict writeErrorLine: @"error [E_USAGE]: --quiet and --verbose are mutually exclusive."];
		MADCLIEmitParseFailure(arguments, MADCLICommandPathForSpec(spec), @"conflicting_options",
			@"--quiet and --verbose are mutually exclusive.", nil);
		return MADCLIExitStatusUsage;
	}
	NSString *colorValue = values[@"color"].lastObject;
	if (colorValue.length > 0 &&
		![@[ @"auto", @"always", @"never" ] containsObject: colorValue]) {
		MADCLIContext *colorContext = [[MADCLIContext alloc] init];
		colorContext.commandPath = MADCLICommandPathForSpec(spec);
		NSString *message = @"--color accepts auto, always or never.";
		[colorContext writeErrorLine: message];
		MADCLIEmitParseFailure(arguments, MADCLICommandPathForSpec(spec), @"invalid_option", message, nil);
		return MADCLIExitStatusUsage;
	}
	MADCLIContext *context = [[MADCLIContext alloc] init];
	context.commandPath = MADCLICommandPathForSpec(spec);
	context.operands = operands;
	context.options = [[MADCLIOptions alloc] initWithValues: values];
	context.jsonRequested = [values[@"json"] count] > 0;
	context.quiet = [values[@"quiet"] count] > 0;
	context.verbose = [values[@"verbose"] count] > 0;
	context.nonInteractive = [values[@"non-interactive"] count] > 0;
	context.color = colorEnabledForValues(values);
	context.localeIdentifier = values[@"locale"].lastObject;

	if (helpRequested) {
		[context writeText: MADCLIHelpForSpec(spec, context)];
		return MADCLIExitStatusSuccess;
	}

	for (NSString *required in spec.requiredOptions) {
		if ([values[required] count] == 0) {
			NSString *message = [NSString stringWithFormat:
				@"mad %@ needs --%@. Run 'mad help %@'.", spec.path, required, spec.path];
			[context writeErrorLine: message];
			MADCLIEmitParseFailure(arguments, MADCLICommandPathForSpec(spec), @"missing_option", message, nil);
			return MADCLIExitStatusUsage;
		}
	}

	if (operands.count < spec.minimumOperands || operands.count > spec.maximumOperands) {
		NSString *operative = spec.operandNames.count > 0 ? spec.operandNames.firstObject : @"operand";
		NSString *message = [NSString stringWithFormat:
			@"mad %@ needs %@. Run 'mad help %@'.", spec.path,
			spec.minimumOperands == spec.maximumOperands && spec.minimumOperands == 1 ? operative : @"different operands",
			spec.path];
		[context writeErrorLine: message];
		MADCLIEmitParseFailure(arguments, MADCLICommandPathForSpec(spec), @"missing_operand", message, nil);
		return MADCLIExitStatusUsage;
	}

	MADCLILocalization *localization = [MADCLILocalization sharedLocalization];
	NSError *localeError = nil;
	NSString *requestedLocale = context.localeIdentifier ?: [NSProcessInfo processInfo].environment[@"MAD_LOCALE"];
	if (requestedLocale.length > 0) {
		if (![localization selectLocaleIdentifier: requestedLocale error: &localeError]) {
			MADCLICommandError *error = MADCLIErrorFromNSError(localeError, @"E_USAGE");
			error.message = [NSString stringWithFormat: @"The language '%@' is not installed.", requestedLocale];
			error.code = @"E_USAGE";
			if (context.jsonRequested) [context writeJSONObject: [[MADCLIOutcome failure: error] envelopeForCommand: context.commandPath]];
			else MADCLIWriteHumanFailure(context, error);
			return MADCLIExitStatusUsage;
		}
	} else {
		[localization selectPreferredLocaleIdentifiers: [NSLocale preferredLanguages]];
	}

	NSError *commandError = nil;
	MADCLIOutcome *outcome = nil;
	@try {
		outcome = spec.function ? spec.function(context, &commandError) : nil;
	} @catch (NSException *exception) {
		commandError = MADQLErrorMake(MADQLErrorInput, @"E_INPUT",
									  [NSString stringWithFormat: @"The input could not be read: %@",
									   exception.reason ?: exception.name],
									  @"open", nil, nil);
		outcome = nil;
	}
	if (outcome == nil) {
		MADCLICommandError *error = MADCLIErrorFromNSError(commandError, @"E_INTERNAL");
		outcome = [MADCLIOutcome failure: error];
	}

	if (context.jsonRequested) {
		if ([context.commandPath isEqualToString: @"version"] && outcome.error == nil) {
			// version --json keeps its shipped identity object and gains members
			// additively; it is the one command whose JSON is not an envelope.
			[context writeJSONObject: outcome.body];
		} else {
			[context writeJSONObject: [outcome envelopeForCommand: context.commandPath]];
		}
		if (outcome.error != nil) MADCLIWriteHumanFailure(context, outcome.error);
	} else if (outcome.error != nil) {
		MADCLIWriteHumanFailure(context, outcome.error);
	}
	return outcome.status;
}

static BOOL colorEnabledForValues(NSDictionary<NSString *, NSArray<NSString *> *> *values) {
	if ([values[@"no-color"] count] > 0) return NO;
	if ([[NSProcessInfo processInfo].environment[@"NO_COLOR"] length] > 0) return NO;
	NSString *color = values[@"color"].lastObject;
	if ([color isEqualToString: @"always"]) return YES;
	if ([color isEqualToString: @"never"]) return NO;
	return MADCLIisatty(MADCLIfileno(stdout)) != 0;
}

#pragma mark - Legacy routing

BOOL MADCLIIsLegacyInvocation(NSArray<NSString *> *arguments) {
	if (arguments.count == 0) return NO;

	// The legacy parser accepts options before the command; find the command.
	NSString *command = nil;
	for (NSString *argument in arguments) {
		if ([argument hasPrefix: @"-"] && ![argument isEqualToString: @"--"]) continue;
		command = argument;
		break;
	}
	if (command == nil) return NO;

	NSSet<NSString *> *legacyCommands = [NSSet setWithArray: @[
		@"inspect", @"schema", @"query", @"refresh", @"export", @"write", @"serve", @"version", @"help" ]];
	if (![legacyCommands containsObject: command]) return NO;

	// Collect the option names, skipping each value of a value-taking legacy option.
	NSSet<NSString *> *valued = [NSSet setWithArray: @[
		@"format", @"out", @"credentials", @"host", @"port", @"database", @"rows" ]];
	NSMutableArray<NSString *> *options = [NSMutableArray array];
	NSUInteger positionalCount = 0;
	for (NSUInteger i = 0; i < arguments.count; i++) {
		NSString *argument = arguments[i];
		if ([argument hasPrefix: @"--"] && argument.length > 2) {
			NSString *name = [argument substringFromIndex: 2];
			NSRange equals = [name rangeOfString: @"="];
			if (equals.location != NSNotFound) name = [name substringToIndex: equals.location];
			[options addObject: name];
			if ([valued containsObject: name] && equals.location == NSNotFound) i++;
			continue;
		}
		if ([argument hasPrefix: @"-"] && argument.length > 1) {
			if ([argument isEqualToString: @"-h"]) [options addObject: @"help"];
			continue;
		}
		positionalCount++;
	}

	NSArray<NSString *> *allowed = nil;
	if ([command isEqualToString: @"serve"]) return YES;
	if ([command isEqualToString: @"help"] || [command isEqualToString: @"version"]) return NO;
	if ([command isEqualToString: @"inspect"] ||
			[command isEqualToString: @"schema"] ||
			[command isEqualToString: @"query"]) {
		allowed = @[ @"quiet", @"verbose", @"no-keychain" ];
	} else if ([command isEqualToString: @"refresh"]) {
		allowed = @[ @"quiet", @"verbose", @"no-keychain", @"credentials", @"host",
					 @"port", @"database", @"rows" ];
	} else if ([command isEqualToString: @"export"]) {
		allowed = @[ @"quiet", @"verbose", @"no-keychain", @"credentials", @"host",
					 @"port", @"database", @"format", @"out", @"deterministic" ];
	} else if ([command isEqualToString: @"write"]) {
		allowed = @[ @"quiet", @"verbose", @"no-keychain", @"out", @"reproducible" ];
	}
	if (allowed == nil) return NO;
	for (NSString *option in options) {
		if (![allowed containsObject: option]) return NO;
	}
	// The legacy verbs take exactly one document (or none for version/serve/help).
	if ([command isEqualToString: @"version"] || [command isEqualToString: @"serve"] ||
		[command isEqualToString: @"help"]) return YES;
	return positionalCount == 2;	// command token + document
}
