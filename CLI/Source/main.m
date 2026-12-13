//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  main.m
//  mad -- MAD Designer command line
//

#import <Foundation/Foundation.h>
#import "MADCLI.h"
#import "MADCLIParser.h"

#if defined(_WIN32)
#include <fcntl.h>
#include <io.h>
#endif

int main(int argc, const char *argv[]) {
	@autoreleasepool {
#if defined(_WIN32)
		// The machine contract is one UTF-8 JSON object and LF, and data formats
		// are byte-identical across platforms.  Keep the CRT from rewriting LF.
		_setmode(_fileno(stdout), _O_BINARY);
		_setmode(_fileno(stdin), _O_BINARY);
#endif

		NSMutableArray <NSString *> *arguments = [NSMutableArray array];
		for (int i = 1; i < argc; i++) {
			[arguments addObject: [NSString stringWithUTF8String: argv[i]]];
		}

		// The shipped verbs keep their exact grammar, output and exit codes
		// through the legacy dispatcher.  Everything else -- a new option, a new
		// command, help and version -- runs through the registry-based parser.
		if (!MADCLIIsLegacyInvocation(arguments)) {
			return MADCLIMain(arguments);
		}

		NSError *parseError = nil;
		MADCLIInvocation *invocation = MADCLIParseInvocation(arguments, &parseError);
		if (invocation == nil) {
			MADCLIError(@"%@", parseError.localizedDescription);
			fputs("\n", stderr);
			fputs(MADCLIUsageString().UTF8String, stderr);
			return MADCLIExitUsage;
		}

		@try {
			if ([invocation.command isEqualToString: @"help"]) {
				fputs(MADCLIUsageString().UTF8String, stdout);
				return MADCLIExitSuccess;
			}

			if ([invocation.command isEqualToString: @"version"])	return MADCLIRunVersion(invocation);
			if ([invocation.command isEqualToString: @"inspect"])	return MADCLIRunInspect(invocation);
			if ([invocation.command isEqualToString: @"schema"])		return MADCLIRunSchema(invocation);
			if ([invocation.command isEqualToString: @"query"])		return MADCLIRunQuery(invocation);
			if ([invocation.command isEqualToString: @"refresh"])	return MADCLIRunRefresh(invocation);
			if ([invocation.command isEqualToString: @"export"])		return MADCLIRunExport(invocation);
			if ([invocation.command isEqualToString: @"write"])		return MADCLIRunWrite(invocation);
			if ([invocation.command isEqualToString: @"serve"])		return MADCLIRunServe(invocation);

			return MADCLIExitUsage;
		} @catch (NSException *exception) {
			MADCLIError(@"The document could not be read: %@", exception.reason ?: exception.name);
			return MADCLIExitBadDocument;
		}
	}
}
