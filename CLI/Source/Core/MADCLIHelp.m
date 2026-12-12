//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIHelp.m
//  mad
//

#import "MADCLIHelp.h"

static NSArray<MADCLIOptionSpec *> *MADCLIGlobalOptions(void) {
	static NSArray<MADCLIOptionSpec *> *options;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		options = @[
			[MADCLIOptionSpec flag: @"json" summary: @"Write one JSON object to stdout."],
			[MADCLIOptionSpec flag: @"quiet" summary: @"Suppress informational messages."],
			[MADCLIOptionSpec flag: @"verbose" summary: @"Add detail to stderr."],
			[MADCLIOptionSpec flag: @"non-interactive" summary: @"Reject prompts and interactive input."],
			[MADCLIOptionSpec value: @"locale" summary: @"Human language tag, for example pt-BR."],
			[MADCLIOptionSpec value: @"color" summary: @"auto, always or never; NO_COLOR is honoured."],
		];
	});
	return options;
}

static NSString *MADCLIAlignedLine(NSString *left, NSString *right, NSUInteger width) {
	NSMutableString *line = [NSMutableString stringWithString: left];
	NSUInteger length = left.length;
	if (length < width) [line appendString: [@"" stringByPaddingToLength: width - length withString: @" " startingAtIndex: 0]];
	[line appendString: right];
	return line;
}

NSString *MADCLIGeneralHelp(MADCLIContext *context) {
	NSMutableString *help = [NSMutableString string];
	[help appendString: [context localized: @"cli.help.title"
								  fallback: @"mad    Query databases and build portable reports"]];
	[help appendString: @"\n\n"];

	[help appendString: [context localized: @"cli.help.start" fallback: @"Start here"]];
	[help appendString: @"\n"];
	NSArray<NSArray<NSString *> *> *starters = @[
		@[ @"mad demo", @"cli.help.starter.demo", @"Try a local two-source join" ],
		@[ @"mad run FILE.madql", @"cli.help.starter.run", @"Run a query against bound sources" ],
		@[ @"mad inspect FILE.mad", @"cli.help.starter.inspect", @"See a report's sources and queries" ],
		@[ @"mad refresh FILE.mad", @"cli.help.starter.refresh", @"Replace its cached results" ],
		@[ @"mad result FILE.mad", @"cli.help.starter.result", @"Read cached rows offline" ],
		@[ @"mad export FILE.mad --format csv", @"cli.help.starter.export", @"Refresh and export" ],
	];
	for (NSArray<NSString *> *starter in starters) {
		NSString *description = [context localizedString: starter[1] fallback: starter[2] arguments: @[]];
		[help appendString: MADCLIAlignedLine([@"  " stringByAppendingString: starter[0]], description, 36)];
		[help appendString: @"\n"];
	}

	MADCLICommandRegistry *registry = [MADCLICommandRegistry sharedRegistry];
	NSArray<NSArray<NSString *> *> *groups = @[
		@[ @"Run", @"cli.help.group.run", @"Run" ],
		@[ @"Work with reports", @"cli.help.group.reports", @"Work with reports" ],
		@[ @"Discover", @"cli.help.group.discover", @"Discover" ],
		@[ @"Credentials", @"cli.help.group.credentials", @"Credentials" ],
		@[ @"Automate", @"cli.help.group.automate", @"Automate" ],
	];
	for (NSArray<NSString *> *groupInfo in groups) {
		NSString *group = groupInfo[0];
		NSMutableArray<NSString *> *lines = [NSMutableArray array];
		for (MADCLICommandSpec *spec in registry.commands) {
			if (spec.isAlias || ![spec.group isEqualToString: group]) continue;
			NSString *summary = [context localizedString: spec.summaryId fallback: spec.summary arguments: @[]];
			[lines addObject: MADCLIAlignedLine([@"  mad " stringByAppendingString: spec.path], summary, 36)];
		}
		if (lines.count == 0) continue;
		[help appendFormat: @"\n%@\n", [context localizedString: groupInfo[1] fallback: groupInfo[2] arguments: @[]]];
		for (NSString *line in lines) {
			[help appendString: line];
			[help appendString: @"\n"];
		}
	}

	[help appendFormat: @"\n%@\n", [context localized: @"cli.help.learn" fallback: @"Learn"]];
	[help appendString: @"  mad help COMMAND                 Context help and examples\n"];
	[help appendString: @"  mad capabilities --json          What this build can do\n"];
	[help appendString: @"  mad contract --json              Machine-readable command schemas\n"];
	[help appendFormat: @"\n%@\n", [context localized: @"cli.help.examples" fallback: @"Examples"]];
	for (NSString *example in @[
		@"  mad demo --out trial && cd trial && mad run balance.madql",
		@"  mad inspect report.mad --json",
		@"  mad result report.mad --limit 20",
		@"  mad export report.mad --format csv --out report.csv --no-clobber",
	]) {
		[help appendString: example];
		[help appendString: @"\n"];
	}
	[help appendFormat: @"\n%@\n", [context localized: @"cli.help.locale"
												 fallback: @"Human text follows --locale, MAD_LOCALE, then the platform preference; machine keys never change."]];
	return help;
}

NSString *MADCLIHelpForSpec(MADCLICommandSpec *spec, MADCLIContext *context) {
	if (spec == nil) return MADCLIGeneralHelp(context);
	NSMutableString *help = [NSMutableString string];
	NSString *summary = [context localizedString: spec.summaryId fallback: spec.summary arguments: @[]];

	[help appendFormat: @"mad %@", spec.path];
	if (spec.usage.length > 0) [help appendFormat: @" %@", spec.usage];
	[help appendString: @"\n\n"];
	[help appendString: summary];
	[help appendString: @"\n"];

	if (spec.operandNames.count > 0) {
		[help appendFormat: @"\n%@\n", [context localized: @"cli.help.operands" fallback: @"Operands"]];
		for (NSString *operand in spec.operandNames) {
			[help appendFormat: @"  %@\n", operand];
		}
	}

	NSMutableArray<MADCLIOptionSpec *> *options = [NSMutableArray arrayWithArray: spec.options];
	[options addObjectsFromArray: MADCLIGlobalOptions()];
	if (options.count > 0) {
		[help appendFormat: @"\n%@\n", [context localized: @"cli.help.options" fallback: @"Options"]];
		for (MADCLIOptionSpec *option in options) {
			NSString *left = [NSString stringWithFormat: @"  --%@%@", option.name,
							  option.takesValue ? @" VALUE" : @""];
			NSString *optionSummary = [context localizedString: option.summaryId
													   fallback: option.summary ?: @""
													  arguments: @[]];
			[help appendString: MADCLIAlignedLine(left, optionSummary, 30)];
			[help appendString: @"\n"];
		}
	}

	if (spec.examples.count > 0) {
		[help appendFormat: @"\n%@\n", [context localized: @"cli.help.examples" fallback: @"Examples"]];
		for (NSString *example in spec.examples) {
			[help appendFormat: @"  %@\n", example];
		}
	}

	if (spec.effect.length > 0) {
		[help appendFormat: @"\n%@ %@\n", [context localized: @"cli.help.effect" fallback: @"Effect:"], spec.effect];
	}
	return help;
}
