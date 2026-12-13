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
#include <shellapi.h>
#include <windows.h>
#include <wchar.h>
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
#if defined(_WIN32)
		// The CRT's argv is in the active code page, so a Unicode argument can
		// arrive as bytes that are not UTF-8 (and stringWithUTF8String: then
		// returns nil).  Take the wide command line instead; the UTF-16 form is
		// the one Windows itself parsed.
		int wideCount = 0;
		wchar_t **wideArguments = CommandLineToArgvW(GetCommandLineW(), &wideCount);
		if (wideArguments != NULL) {
			for (int i = 1; i < wideCount; i++) {
				NSString *argument = [[NSString alloc] initWithBytes: wideArguments[i]
															  length: wcslen(wideArguments[i]) * sizeof(wchar_t)
															encoding: NSUTF16LittleEndianStringEncoding];
				[arguments addObject: argument ?: @""];
			}
			LocalFree(wideArguments);
		} else {
			for (int i = 1; i < argc; i++) {
				[arguments addObject: [NSString stringWithUTF8String: argv[i]] ?: @""];
			}
		}
#else
		for (int i = 1; i < argc; i++) {
			[arguments addObject: [NSString stringWithUTF8String: argv[i]]];
		}
#endif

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
