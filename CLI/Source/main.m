//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  main.m
//  mad -- MAD Designer command line
//

#import <Foundation/Foundation.h>
#import "MADCLIParser.h"
#import "Output/MADCLIRowOutput.h"
#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
#import <MADFoundation/MADAggregateDiagnostics.h>
#endif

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

#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
		MADAggregateDiagnosticContext diagnosticContext;
		MADAggregateDiagnosticContextReset(&diagnosticContext);
		MADAggregateDiagnosticSave diagnosticSave;
		MADAggregateDiagnosticContextEnter(&diagnosticContext, &diagnosticSave);
		int status = MADCLIMain(arguments);
		MADAggregateDiagnosticContextLeave(&diagnosticSave);
		MADAggregateDiagnosticsWriteSummaryForContext(stderr, &diagnosticContext, "cli");
#else
		int status = MADCLIMain(arguments);
#endif
		return status;
	}
}
