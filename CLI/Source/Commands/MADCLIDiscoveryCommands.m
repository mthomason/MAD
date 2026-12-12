//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIDiscoveryCommands.m
//  mad
//
//  help, version, capabilities, contract, completion, doctor, formats and
//  locales.  Every answer comes from the running build: the command registry,
//  the linked exporters, the linked database drivers and the installed message
//  catalogs.  Nothing here probes a network.
//

#import "MADCLIKit.h"
#import "MADCLIHelp.h"
#import "MADCLILocalization.h"
#import "MADCLIDocument.h"

#import <MAD/RptqDocument.h>
#import <MAD/RptqDatabase.h>

#import <MAD/MADReportExporterRegistry.h>
#import <MAD/MADReportExporting.h>
#import <MAD/MADDatabaseConnection+Constructor.h>
#import <MADAPI/MADDatabaseDriverRegistry.h>
#import <MADAPI/MADDatabaseType.h>
#import <MADFoundation/MADDataType.h>

FOUNDATION_EXPORT NSString *MADCLIExecutionCacheDirectory(void);

#pragma mark - Helpers

static NSString *MADCLIDriverToken(MADDatabaseType type) {
	switch (type) {
		case MADDatabaseTypeSqlite3:	return @"sqlite3";
		case MADDatabaseTypeMySQL:		return @"mysql";
		case MADDatabaseTypePostgres:	return @"postgres";
		case MADDatabaseTypeTDS:		return @"sqlserver";
		default:						return @"unknown";
	}
}

static NSArray<NSNumber *> *MADCLIShippedDriverTypes(void) {
	return @[ @(MADDatabaseTypeSqlite3), @(MADDatabaseTypeMySQL),
			  @(MADDatabaseTypePostgres), @(MADDatabaseTypeTDS) ];
}

static NSArray<NSDictionary *> *MADCLICredentialProviderObjects(void) {
	NSMutableArray *providers = [NSMutableArray array];
	// The service map is always compiled and needs no desktop service.
	[providers addObject: @{ @"name": @"service-map", @"available": @YES, @"scope": @"service" }];
#if __APPLE__
	[providers addObject: @{ @"name": @"keychain", @"available": @YES, @"scope": @"user" }];
#elif defined(_WIN32)
	[providers addObject: @{ @"name": @"windows-credential", @"available": @YES, @"scope": @"user" }];
#else
	[providers addObject: @{ @"name": @"unavailable", @"available": @NO,
							  @"reason": @"libsecret_absent", @"scope": @"user" }];
#endif
	return providers;
}

static NSDictionary *MADCLIDriverObject(MADDatabaseType type) {
	Class <MADDatabaseDriver> driver = [MADDatabaseDriverRegistry driverClassForType: type];
	NSMutableDictionary *object = [NSMutableDictionary dictionary];
	object[@"token"] = MADCLIDriverToken(type);
	object[@"available"] = driver != Nil ? @YES : @NO;
	object[@"requiresCredentials"] = type != MADDatabaseTypeSqlite3 ? @YES : @NO;
	if (driver != Nil) {
		NSString *identifier = [driver respondsToSelector: @selector(Identifier)] ? [driver Identifier] : nil;
		if (identifier.length > 0) object[@"storedIdentifier"] = identifier;
	} else {
		object[@"reason"] = @"not linked into this build";
	}
	return object;
}

static NSDictionary *MADCLIFormatObject(Class <MADReportExporting> exporter) {
	NSMutableDictionary *object = [NSMutableDictionary dictionary];
	object[@"name"] = [exporter formatName];
	object[@"extension"] = [exporter fileExtension] ?: @"";
	object[@"description"] = [exporter formatDescription] ?: @"";
	object[@"available"] = [exporter isAvailable] ? @YES : @NO;
	object[@"requiresOutputPath"] = [exporter requiresOutputPath] ? @YES : @NO;
	object[@"scope"] = @"document";
	NSString *reason = [exporter unavailableReason];
	if (reason.length > 0) object[@"reason"] = reason;
	return object;
}

static NSDictionary *MADCLIErrorSchema(void) {
	return @{
		@"type": @"object",
		@"required": @[ @"code", @"message" ],
		@"properties": @{
			@"code": @{ @"type": @"string" },
			@"reason": @{ @"type": @[ @"string", @"null" ] },
			@"phase": @{ @"type": @[ @"string", @"null" ] },
			@"message": @{ @"type": @"string" },
			@"messageId": @{ @"type": @[ @"string", @"null" ] },
			@"retryable": @{ @"type": @"boolean" },
			@"queryId": @{ @"type": @[ @"integer", @"null" ] },
			@"source": @{ @"type": @[ @"string", @"null" ] },
			@"span": @{ @"type": @[ @"object", @"null" ] },
		},
		@"additionalProperties": @YES,
	};
}

static NSDictionary *MADCLICommandContract(MADCLICommandSpec *spec) {
	NSMutableDictionary *properties = [NSMutableDictionary dictionary];
	NSMutableArray<NSString *> *required = [NSMutableArray array];
	NSUInteger index = 0;
	for (NSString *operand in spec.operandNames) {
		NSString *name = [NSString stringWithFormat: @"operand%lu", (unsigned long)index];
		properties[name] = @{ @"type": @"string", @"description": operand };
		if (index < spec.minimumOperands) [required addObject: name];
		index++;
	}
	for (MADCLIOptionSpec *option in spec.options) {
		properties[option.name] = option.takesValue
			? @{ @"type": @"string", @"description": option.summary ?: @"" }
			: @{ @"type": @"boolean", @"description": option.summary ?: @"" };
	}
	NSDictionary *input = @{
		@"$schema": @"https://json-schema.org/draft/2020-12/schema",
		@"title": [NSString stringWithFormat: @"mad %@ input", spec.path],
		@"type": @"object",
		@"properties": properties,
		@"required": required,
		@"additionalProperties": @NO,
	};
	NSDictionary *success = @{
		@"$schema": @"https://json-schema.org/draft/2020-12/schema",
		@"title": [NSString stringWithFormat: @"mad %@ success", spec.path],
		@"type": @"object",
		@"required": @[ @"ok", @"command", @"commandContractVersion" ],
		@"properties": @{
			@"ok": @{ @"const": @YES },
			@"command": @{ @"const": spec.canonicalPath ?: spec.path },
			@"commandContractVersion": @{ @"const": @(MADCLICommandContractVersion) },
		},
		@"additionalProperties": @YES,
	};
	NSDictionary *failure = @{
		@"$schema": @"https://json-schema.org/draft/2020-12/schema",
		@"title": [NSString stringWithFormat: @"mad %@ failure", spec.path],
		@"type": @"object",
		@"required": @[ @"ok", @"command", @"commandContractVersion", @"error" ],
		@"properties": @{
			@"ok": @{ @"const": @NO },
			@"command": @{ @"const": spec.canonicalPath ?: spec.path },
			@"commandContractVersion": @{ @"const": @(MADCLICommandContractVersion) },
			@"error": MADCLIErrorSchema(),
		},
		@"additionalProperties": @YES,
	};
	return @{
		@"path": spec.path,
		@"effect": spec.effect ?: @"offline",
		@"summary": spec.summary,
		@"operands": spec.operandNames ?: @[],
		@"options": [spec.options valueForKey: @"name"] ?: @[],
		@"input": input,
		@"success": success,
		@"failure": failure,
	};
}

#pragma mark - Commands

static MADCLIOutcome *MADCLIHelpCommand(MADCLIContext *context, NSError **error) {
	if (context.jsonRequested) {
		if (error) *error = MADCLIUsageError(@"help writes text; omit --json.");
		return nil;
	}
	MADCLICommandRegistry *registry = [MADCLICommandRegistry sharedRegistry];
	if (context.operands.count == 0) {
		[context writeText: MADCLIGeneralHelp(context)];
		return [MADCLIOutcome success];
	}
	NSString *topic = [context.operands componentsJoinedByString: @" "];
	MADCLICommandSpec *spec = [registry specForPath: topic];
	if (spec == nil) {
		if (context.operands.count == 2) {
			spec = [registry specForPath: context.operands[0]];
		}
	}
	if (spec == nil) {
		return [MADCLIOutcome failure: [MADCLICommandError errorWithCode: @"E_USAGE"
														 reason: @"unknown_topic"
														message: [NSString stringWithFormat: @"There is no help for '%@'.", topic]
														  phase: @"parse"]];
	}
	[context writeText: MADCLIHelpForSpec(spec, context)];
	return [MADCLIOutcome successWithBody: @{ @"topic": spec.path }];
}

static MADCLIOutcome *MADCLIVersionCommand(MADCLIContext *context, NSError **error) {
	NSDictionary *info = MADCLIExtendedVersionInfo();
	if (context.jsonRequested) {
		return [MADCLIOutcome successWithBody: info];
	}
	NSString *version = info[@"engineVersion"] ?: @"unknown";
	NSString *revision = info[@"engineRevision"] ?: @"unknown";
	NSString *commit = info[@"sourceCommitShort"] ?: @"unknown";
	NSString *appVersion = info[@"appVersion"] ?: @"";
	BOOL dirty = [info[@"sourceDirty"] boolValue];
	[context writeLine: [NSString stringWithFormat: @"mad%@ · engine %@ (%@) · commit %@%@",
						 appVersion.length > 0 ? [@" " stringByAppendingString: appVersion] : @"",
						 version, revision, commit, dirty ? @" · local build" : @""]];
	[context writeLine: [NSString stringWithFormat: @"command contract %ld · MADQL %@",
						 (long)MADCLICommandContractVersion,
						 [info[@"madqlVersions"] componentsJoinedByString: @", "]]];
	return [MADCLIOutcome success];
}

static MADCLIOutcome *MADCLICapabilitiesCommand(MADCLIContext *context, NSError **error) {
	MADCLICommandRegistry *registry = [MADCLICommandRegistry sharedRegistry];
	NSMutableArray *commands = [NSMutableArray array];
	for (MADCLICommandSpec *spec in registry.commands) {
		if (spec.isAlias) continue;
		[commands addObject: @{
			@"path": spec.path,
			@"effect": spec.effect ?: @"offline",
			@"operands": spec.operandNames ?: @[],
			@"options": [spec.options valueForKey: @"name"] ?: @[],
		}];
	}
	NSMutableArray *drivers = [NSMutableArray array];
	for (NSNumber *type in MADCLIShippedDriverTypes()) {
		[drivers addObject: MADCLIDriverObject((MADDatabaseType)type.integerValue)];
	}
	NSMutableArray *formats = [NSMutableArray array];
	for (Class <MADReportExporting> exporter in [MADReportExporterRegistry registeredExporterClasses]) {
		[formats addObject: MADCLIFormatObject(exporter)];
	}
	NSArray *rowFormats = @[
		@{ @"name": @"table", @"stream": @YES },
		@{ @"name": @"text", @"stream": @YES },
		@{ @"name": @"csv", @"stream": @YES },
		@{ @"name": @"json", @"stream": @NO },
		@{ @"name": @"ndjson", @"stream": @YES },
	];
	NSMutableArray *aliases = [NSMutableArray array];
	for (MADCLICommandSpec *spec in registry.commands) {
		if (!spec.isAlias) continue;
		[aliases addObject: @{ @"path": spec.path, @"canonical": spec.canonicalPath }];
	}
	NSDictionary *body = @{
		@"commandContractVersion": @(MADCLICommandContractVersion),
		@"madqlVersions": @[ @1 ],
		@"grammarProfiles": @[ @"standalone-1" ],
		@"commands": commands,
		@"aliases": aliases,
		@"drivers": drivers,
		@"formats": formats,
		@"rowFormats": rowFormats,
		@"locales": [MADCLILocalization supportedLocaleIdentifiers],
		@"installedLocales": [MADCLILocalization sharedLocalization].availableLocaleIdentifiers,
		@"limits": @{
			@"timeoutMs": @60000,
			@"maxRows": @1000000,
			@"maxBytes": @(128ull * 1024 * 1024),
			@"maxTempBytes": @(512ull * 1024 * 1024),
		},
		// Honest capability statements: these are contract facts, not goals.
		@"transport": @{
			@"verification": @"not-enforced",
			@"note": @"Drivers do not yet enforce certificate or server-name verification; profiles record the requested mode.",
		},
		@"freshness": @{
			@"maxAgeBasis": @"publication",
			@"sourceReadIntervals": @NO,
		},
		@"credentialProviders": MADCLICredentialProviderObjects(),
		@"parameters": @NO,
	};
	if (context.jsonRequested) return [MADCLIOutcome successWithBody: body];

	NSMutableString *text = [NSMutableString string];
	[text appendFormat: @"mad capabilities · command contract %ld\n", (long)MADCLICommandContractVersion];
	[text appendFormat: @"\nCommands (%lu)\n", (unsigned long)commands.count];
	for (NSDictionary *command in commands) [text appendFormat: @"  %@\n", command[@"path"]];
	[text appendString: @"\nDrivers\n"];
	for (NSDictionary *driver in drivers) {
		[text appendFormat: @"  %-10s %@%@\n", [driver[@"token"] UTF8String],
			[driver[@"available"] boolValue] ? @"available" : @"unavailable",
			[driver[@"storedIdentifier"] length] > 0 ? [@" · " stringByAppendingString: driver[@"storedIdentifier"]] : @""];
	}
	[text appendString: @"\nDocument formats\n"];
	for (NSDictionary *format in formats) {
		[text appendFormat: @"  %-12s %@%@\n", [format[@"name"] UTF8String],
			[format[@"available"] boolValue] ? @"available" : @"unavailable",
			[format[@"reason"] length] > 0 ? [@" · " stringByAppendingString: format[@"reason"]] : @""];
	}
	[text appendString: @"\nRow formats\n  table text csv json ndjson\n"];
	[text appendFormat: @"\nLocales\n  %@\n", [[MADCLILocalization supportedLocaleIdentifiers] componentsJoinedByString: @" "]];
	[context writeText: text];
	return [MADCLIOutcome success];
}

static MADCLIOutcome *MADCLIContractCommand(MADCLIContext *context, NSError **error) {
	MADCLICommandRegistry *registry = [MADCLICommandRegistry sharedRegistry];
	NSMutableArray *contracts = [NSMutableArray array];
	if (context.operands.count == 0) {
		for (MADCLICommandSpec *spec in registry.commands) {
			if (spec.isAlias) continue;
			[contracts addObject: MADCLICommandContract(spec)];
		}
	} else {
		NSString *topic = [context.operands componentsJoinedByString: @" "];
		MADCLICommandSpec *spec = [registry specForPath: topic];
		if (spec == nil) {
			return [MADCLIOutcome failure: [MADCLICommandError errorWithCode: @"E_UNSUPPORTED"
															 reason: @"unknown_command"
															message: [NSString stringWithFormat: @"No contract exists for '%@'.", topic]
															  phase: @"parse"]];
		}
		[contracts addObject: MADCLICommandContract(spec)];
	}
	NSDictionary *body = @{
		@"commandContractVersion": @(MADCLICommandContractVersion),
		@"commands": contracts,
	};
	if (!context.jsonRequested) {
		NSData *data = MADCLIJSONData(body, error);
		if (data == nil) return nil;
		[context writeData: data];
	}
	return [MADCLIOutcome successWithBody: body];
}

static NSString *MADCLICompletionBash(MADCLICommandRegistry *registry) {
	NSMutableArray *paths = [NSMutableArray array];
	for (MADCLICommandSpec *spec in registry.commands) {
		[paths addObject: spec.path];
	}
	NSMutableString *script = [NSMutableString string];
	[script appendString: @"# bash completion for mad -- generated from the command registry\n"];
	[script appendFormat: @"_mad_commands='%@'\n", [paths componentsJoinedByString: @" "]];
	[script appendString: @"_mad() {\n"];
	[script appendString: @"  local cur=\"${COMP_WORDS[COMP_CWORD]}\"\n"];
	[script appendString: @"  if [[ $COMP_CWORD -eq 1 ]]; then\n"];
	[script appendString: @"    COMPREPLY=( $(compgen -W \"$_mad_commands help version\" -- \"$cur\") )\n"];
	[script appendString: @"  fi\n"];
	[script appendString: @"}\n"];
	[script appendString: @"complete -F _mad mad\n"];
	return script;
}

static NSString *MADCLICompletionZsh(MADCLICommandRegistry *registry) {
	NSMutableArray *paths = [NSMutableArray array];
	for (MADCLICommandSpec *spec in registry.commands) {
		[paths addObject: spec.path];
	}
	return [NSString stringWithFormat:
		@"#compdef mad\n"
		 "# zsh completion for mad -- generated from the command registry\n"
		 "_mad() {\n"
		 "  local -a commands\n"
		 "  commands=(%@)\n"
		 "  if (( CURRENT == 2 )); then\n"
		 "    _describe 'command' commands\n"
		 "  fi\n"
		 "}\n"
		 "compdef _mad mad\n",
		[paths componentsJoinedByString: @" "]];
}

static NSString *MADCLICompletionFish(MADCLICommandRegistry *registry) {
	NSMutableString *script = [NSMutableString string];
	[script appendString: @"# fish completion for mad -- generated from the command registry\n"];
	for (MADCLICommandSpec *spec in registry.commands) {
		[script appendFormat: @"complete -c mad -n '__fish_use_subcommand' -a '%@' -d '%@'\n",
			spec.path, [spec.summary stringByReplacingOccurrencesOfString: @"'" withString: @""]];
	}
	return script;
}

static NSString *MADCLICompletionPowerShell(MADCLICommandRegistry *registry) {
	NSMutableArray *paths = [NSMutableArray array];
	for (MADCLICommandSpec *spec in registry.commands) {
		[paths addObject: [NSString stringWithFormat: @"'%@'", spec.path]];
	}
	return [NSString stringWithFormat:
		@"# PowerShell completion for mad -- generated from the command registry\n"
		 "Register-ArgumentCompleter -Native -CommandName mad -ScriptBlock {\n"
		 "    param($wordToComplete, $commandAst, $cursorPosition)\n"
		 "    $commands = @(%@)\n"
		 "    $commands | Where-Object { $_ -like \"$wordToComplete*\" } | ForEach-Object {\n"
		 "        [System.Management.Automation.CompletionResult]::new($_, $_, 'ParameterValue', $_)\n"
		 "    }\n"
		 "}\n",
		[paths componentsJoinedByString: @", "]];
}

static MADCLIOutcome *MADCLICompletionCommand(MADCLIContext *context, NSError **error) {
	if (context.jsonRequested) {
		if (error) *error = MADCLIUsageError(@"completion writes a script; omit --json.");
		return nil;
	}
	NSString *shell = context.operands.firstObject.lowercaseString;
	MADCLICommandRegistry *registry = [MADCLICommandRegistry sharedRegistry];
	NSString *script = nil;
	if ([shell isEqualToString: @"bash"]) script = MADCLICompletionBash(registry);
	else if ([shell isEqualToString: @"zsh"]) script = MADCLICompletionZsh(registry);
	else if ([shell isEqualToString: @"fish"]) script = MADCLICompletionFish(registry);
	else if ([shell isEqualToString: @"powershell"] || [shell isEqualToString: @"pwsh"]) script = MADCLICompletionPowerShell(registry);
	if (script == nil) {
		return [MADCLIOutcome failure: [MADCLICommandError errorWithCode: @"E_USAGE"
														 reason: @"unknown_shell"
														message: @"completion needs bash, zsh, fish or powershell."
														  phase: @"parse"]];
	}
	[context writeText: script];
	return [MADCLIOutcome success];
}

static MADCLIOutcome *MADCLIFormatsListCommand(MADCLIContext *context, NSError **error) {
	NSMutableArray *document = [NSMutableArray array];
	for (Class <MADReportExporting> exporter in [MADReportExporterRegistry registeredExporterClasses]) {
		[document addObject: MADCLIFormatObject(exporter)];
	}
	NSArray *rows = @[
		@{ @"name": @"table", @"description": @"terminal table, 25 rows by default", @"stream": @YES },
		@{ @"name": @"text", @"description": @"fixed-width text without color", @"stream": @YES },
		@{ @"name": @"csv", @"description": @"RFC 4180 CSV, NULL as empty", @"stream": @YES },
		@{ @"name": @"json", @"description": @"typed row envelope", @"stream": @NO },
		@{ @"name": @"ndjson", @"description": @"schema, row and end records", @"stream": @YES },
	];
	if (context.jsonRequested) {
		return [MADCLIOutcome successWithBody: @{ @"document": document, @"rows": rows }];
	}
	NSMutableString *text = [NSMutableString string];
	[text appendString: @"Document formats\n"];
	for (NSDictionary *format in document) {
		[text appendFormat: @"  %-12s %@%@%@\n", [format[@"name"] UTF8String],
			[format[@"available"] boolValue] ? @"available" : @"unavailable",
			[format[@"requiresOutputPath"] boolValue] ? @" · needs --out" : @"",
			[format[@"reason"] length] > 0 ? [@" · " stringByAppendingString: format[@"reason"]] : @""];
	}
	[text appendString: @"\nRow formats\n"];
	for (NSDictionary *format in rows) {
		[text appendFormat: @"  %-8s %@\n", [format[@"name"] UTF8String], format[@"description"]];
	}
	[context writeText: text];
	return [MADCLIOutcome success];
}

static MADCLIOutcome *MADCLIFormatsShowCommand(MADCLIContext *context, NSError **error) {
	NSString *name = context.operands.firstObject.lowercaseString;
	Class <MADReportExporting> exporter = [MADReportExporterRegistry exporterClassForFormat: name];
	if (exporter != nil) {
		NSDictionary *object = MADCLIFormatObject(exporter);
		if (context.jsonRequested) return [MADCLIOutcome successWithBody: object];
		[context writeLine: [NSString stringWithFormat: @"%@ (%@) -- %@",
							 object[@"name"], object[@"extension"], object[@"description"]]];
		[context writeLine: [NSString stringWithFormat: @"  available: %@",
							 [object[@"available"] boolValue] ? @"yes" : @"no"]];
		[context writeLine: [NSString stringWithFormat: @"  requires --out: %@",
							 [object[@"requiresOutputPath"] boolValue] ? @"yes" : @"no"]];
		if ([object[@"reason"] length] > 0) [context writeLine: [NSString stringWithFormat: @"  reason: %@", object[@"reason"]]];
		return [MADCLIOutcome success];
	}
	NSSet *rowFormats = [NSSet setWithArray: @[ @"table", @"text", @"csv", @"json", @"ndjson" ]];
	if ([rowFormats containsObject: name]) {
		NSDictionary *object = @{ @"name": name, @"scope": @"rows",
								  @"available": @YES, @"requiresOutputPath": @NO };
		if (context.jsonRequested) return [MADCLIOutcome successWithBody: object];
		[context writeLine: [NSString stringWithFormat: @"%@ -- a row format for run and result", name]];
		return [MADCLIOutcome success];
	}
	return [MADCLIOutcome failure: [MADCLICommandError errorWithCode: @"E_UNSUPPORTED"
													 reason: @"unknown_format"
													message: [NSString stringWithFormat: @"'%@' is not a format in this build.", name]
													  phase: @"parse"]];
}

static MADCLIOutcome *MADCLILocalesCommand(MADCLIContext *context, NSError **error) {
	MADCLILocalization *localization = [MADCLILocalization sharedLocalization];
	NSMutableArray *catalogs = [NSMutableArray array];
	for (NSString *tag in [MADCLILocalization supportedLocaleIdentifiers]) {
		[catalogs addObject: @{ @"tag": tag,
								@"installed": [localization.availableLocaleIdentifiers containsObject: tag] ? @YES : @NO }];
	}
	NSDictionary *body = @{ @"catalogs": catalogs,
							@"resolved": localization.resolvedLocaleIdentifier ?: @"en" };
	if (context.jsonRequested) return [MADCLIOutcome successWithBody: body];
	NSMutableString *text = [NSMutableString string];
	[text appendFormat: @"Resolved: %@\n", body[@"resolved"]];
	for (NSDictionary *catalog in catalogs) {
		[text appendFormat: @"  %-8s %@\n", [catalog[@"tag"] UTF8String],
			[catalog[@"installed"] boolValue] ? @"installed" : @"not installed"];
	}
	[context writeText: text];
	return [MADCLIOutcome success];
}

static MADCLIOutcome *MADCLIDoctorCommand(MADCLIContext *context, NSError **error) {
	NSMutableArray *checks = [NSMutableArray array];
	NSDictionary *info = MADCLIExtendedVersionInfo();
	[checks addObject: @{ @"id": @"build", @"status": [info[@"engineVersion"] isKindOfClass: [NSString class]] ? @"ok" : @"warn",
						  @"detail": [NSString stringWithFormat: @"engine %@ (%@)",
									  info[@"engineVersion"] ?: @"unknown", info[@"engineRevision"] ?: @"unknown"] }];
	NSString *cache = MADCLIExecutionCacheDirectory();
	BOOL writable = cache.length > 0 && [[NSFileManager defaultManager] isWritableFileAtPath: cache];
	[checks addObject: @{ @"id": @"cache", @"status": writable ? @"ok" : @"warn",
						  @"detail": cache ?: @"no cache directory" }];
	for (NSNumber *type in MADCLIShippedDriverTypes()) {
		NSDictionary *driver = MADCLIDriverObject((MADDatabaseType)type.integerValue);
		[checks addObject: @{ @"id": [@"driver." stringByAppendingString: driver[@"token"]],
							  @"status": [driver[@"available"] boolValue] ? @"ok" : @"warn",
							  @"detail": [driver[@"available"] boolValue] ? @"linked" : driver[@"reason"] }];
	}
	for (Class <MADReportExporting> exporter in [MADReportExporterRegistry registeredExporterClasses]) {
		BOOL available = [exporter isAvailable];
		[checks addObject: @{ @"id": [@"format." stringByAppendingString: [exporter formatName]],
							  @"status": available ? @"ok" : @"warn",
							  @"detail": available ? @"available" : ([exporter unavailableReason] ?: @"unavailable") }];
	}
	NSArray *installed = [MADCLILocalization sharedLocalization].availableLocaleIdentifiers;
	[checks addObject: @{ @"id": @"messages", @"status": installed.count > 0 ? @"ok" : @"warn",
						  @"detail": installed.count > 0 ? [installed componentsJoinedByString: @", "] : @"no message catalog found; English fallbacks are in use" }];

	NSMutableDictionary *body = [NSMutableDictionary dictionary];
	body[@"checks"] = checks;
	body[@"build"] = info;

	if (context.operands.count > 0) {
		NSString *path = [context resolvePath: context.operands.firstObject];
		NSURL *url = [NSURL fileURLWithPath: path];
		NSError *openError = nil;
		MADCLIDocument *document = [MADCLIDocument documentWithURL: url error: &openError];
		if (document == nil) {
			body[@"document"] = @{ @"path": path, @"status": @"unreadable",
								  @"detail": openError.localizedDescription ?: @"could not open" };
			[checks addObject: @{ @"id": @"document", @"status": @"fail",
								  @"detail": openError.localizedDescription ?: @"could not open" }];
		} else {
			@try {
				RptqDocument *model = document.document.activeDocumentModel;
				NSUInteger queryCount = 0;
				for (RptqDatabase *database in model.hasDatabaseSchemas) queryCount += database.hasQueries.count;
				body[@"document"] = @{ @"path": path, @"status": @"readable",
									  @"queries": @(queryCount),
									  @"composed": @(model.rootQuery != nil) };
				[checks addObject: @{ @"id": @"document", @"status": @"ok", @"detail": @"readable" }];
			} @catch (NSException *exception) {
				body[@"document"] = @{ @"path": path, @"status": @"unreadable",
									  @"detail": exception.reason ?: exception.name };
				[checks addObject: @{ @"id": @"document", @"status": @"fail",
									  @"detail": exception.reason ?: exception.name }];
			}
		}
	}

	BOOL failed = NO;
	for (NSDictionary *check in checks) if ([check[@"status"] isEqualToString: @"fail"]) failed = YES;

	if (context.jsonRequested) {
		if (!failed) return [MADCLIOutcome successWithBody: body];
		MADCLIOutcome *outcome = [MADCLIOutcome failureWithCode: @"E_INPUT"
														 message: @"The document could not be read."];
		outcome.body = body;
		return outcome;
	}
	NSMutableString *text = [NSMutableString string];
	[text appendString: @"mad doctor\n"];
	for (NSDictionary *check in checks) {
		[text appendFormat: @"  %-24s %-5s %@\n", [check[@"id"] UTF8String],
			[check[@"status"] uppercaseString].UTF8String, check[@"detail"]];
	}
	[context writeText: text];
	if (failed) {
		return [MADCLIOutcome failureWithCode: @"E_INPUT" message: @"The document could not be read."];
	}
	return [MADCLIOutcome success];
}

#pragma mark - Registration

void MADCLIRegisterDiscoveryCommands(MADCLICommandRegistry *registry) {
	MADCLICommandSpec *spec = nil;

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"help"; spec.group = @"Learn"; spec.summary = @"Context help and executable examples";
	spec.summaryId = @"cli.command.help.summary"; spec.effect = @"offline";
	spec.usage = @"[TOPIC...]"; spec.operandNames = @[ @"TOPIC..." ];
	spec.maximumOperands = NSUIntegerMax; spec.function = MADCLIHelpCommand;
	spec.examples = @[ @"mad help", @"mad help run", @"mad help credentials add" ];
	[registry registerSpec: spec];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"version"; spec.group = @"Discover"; spec.summary = @"Build and protocol identities";
	spec.summaryId = @"cli.command.version.summary"; spec.effect = @"offline";
	spec.maximumOperands = 0; spec.function = MADCLIVersionCommand;
	[registry registerSpec: spec];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"capabilities"; spec.group = @"Discover"; spec.summary = @"Available operations, drivers, exporters, grammar profiles and limits";
	spec.summaryId = @"cli.command.capabilities.summary"; spec.effect = @"offline";
	spec.maximumOperands = 0; spec.function = MADCLICapabilitiesCommand;
	[registry registerSpec: spec];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"contract"; spec.group = @"Automate"; spec.summary = @"Machine-readable request and response schemas by command";
	spec.summaryId = @"cli.command.contract.summary"; spec.effect = @"offline";
	spec.usage = @"[COMMAND...]"; spec.operandNames = @[ @"COMMAND..." ];
	spec.maximumOperands = NSUIntegerMax; spec.function = MADCLIContractCommand;
	[registry registerSpec: spec];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"completion"; spec.group = @"Automate"; spec.summary = @"Completion script to stdout";
	spec.summaryId = @"cli.command.completion.summary"; spec.effect = @"offline";
	spec.operandNames = @[ @"bash|zsh|fish|powershell" ]; spec.minimumOperands = 1; spec.maximumOperands = 1;
	spec.function = MADCLICompletionCommand;
	[registry registerSpec: spec];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"doctor"; spec.group = @"Discover"; spec.summary = @"Build, paths, permissions, missing features and document readiness";
	spec.summaryId = @"cli.command.doctor.summary"; spec.effect = @"offline";
	spec.usage = @"[DOC]"; spec.operandNames = @[ @"DOC" ]; spec.maximumOperands = 1;
	spec.function = MADCLIDoctorCommand;
	[registry registerSpec: spec];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"formats list"; spec.group = @"Discover"; spec.summary = @"Discover installed exporters and row formats";
	spec.summaryId = @"cli.command.formats.list.summary"; spec.effect = @"offline";
	spec.maximumOperands = 0; spec.function = MADCLIFormatsListCommand;
	[registry registerSpec: spec];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"formats show"; spec.group = @"Discover"; spec.summary = @"Describe supported inputs, options and destination requirements";
	spec.summaryId = @"cli.command.formats.show.summary"; spec.effect = @"offline";
	spec.operandNames = @[ @"NAME" ]; spec.minimumOperands = 1; spec.maximumOperands = 1;
	spec.function = MADCLIFormatsShowCommand;
	[registry registerSpec: spec];

	spec = [[MADCLICommandSpec alloc] init];
	spec.path = @"locales list"; spec.group = @"Discover"; spec.summary = @"List UI catalogs and report formatting support";
	spec.summaryId = @"cli.command.locales.list.summary"; spec.effect = @"offline";
	spec.maximumOperands = 0; spec.function = MADCLILocalesCommand;
	[registry registerSpec: spec];
}
