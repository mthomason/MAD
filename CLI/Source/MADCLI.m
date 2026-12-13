//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLI.m
//  MAD Designer
//

#import "MADCLI.h"

#import <MAD/MADReportExporterRegistry.h>
#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADDatabaseConnection+Constructor.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDocument.h>
#import <MAD/MADConstants.h>
#import <MADAPI/MADConnectionsPropertiesProtocol.h>

static NSString * const MADCLICommandInspect	= @"inspect";
static NSString * const MADCLICommandSchema		= @"schema";
static NSString * const MADCLICommandQuery		= @"query";
static NSString * const MADCLICommandRefresh	= @"refresh";
static NSString * const MADCLICommandExport		= @"export";
static NSString * const MADCLICommandWrite		= @"write";
static NSString * const MADCLICommandServe		= @"serve";
static NSString * const MADCLICommandVersion	= @"version";

static NSError *MADCLIUsageError(NSString *message) {
	return [NSError errorWithDomain: @"MADCLI"
							   code: MADCLIExitUsage
						   userInfo: @{ NSLocalizedDescriptionKey: message }];
}

/// A relative path is relative to the caller's shell, not to this process: the tool
/// runs inside the simulator, whose working directory is a container on the far side
/// of the host.  build.sh passes the shell's directory in MAD_HOST_CWD.
NSString *MADCLIResolveArgumentPath(NSString *path) {
	if (path.length == 0 || [path isAbsolutePath]) return path;
	NSString *workingDirectory = [NSProcessInfo processInfo].environment[@"MAD_HOST_CWD"];
	if (workingDirectory.length == 0) {
		workingDirectory = [NSFileManager defaultManager].currentDirectoryPath;
	}
	return [workingDirectory stringByAppendingPathComponent: path];
}

#pragma mark - Build identity

/// The directory holding the `mad` executable.  The generated MADBuildInfo.plist
/// is written beside it by the build, so no source file carries the identity.
static NSString *MADCLIExecutableDirectory(void) {
	NSString *path = [NSBundle mainBundle].executablePath;
	if (path.length == 0) {
		NSArray <NSString *> *arguments = [NSProcessInfo processInfo].arguments;
		if (arguments.count > 0) path = arguments[0];
	}
	if (path.length == 0) return nil;
	return MADCLIResolveArgumentPath(path).stringByDeletingLastPathComponent;
}

NSDictionary * MADCLIBuildInfo(void) {
	NSString *directory = MADCLIExecutableDirectory();
	if (directory.length == 0) return nil;
	NSString *path = [directory stringByAppendingPathComponent: @"MADBuildInfo.plist"];
	return [NSDictionary dictionaryWithContentsOfFile: path];
}

static id MADCLIIdentityValue(NSDictionary *info, NSString *key) {
	// The version contract types these as strings; a build with no plist has no
	// identity to name, which is an empty string, not JSON null.
	id value = info[key];
	return [value isKindOfClass: [NSString class]] ? value : @"";
}

NSDictionary * MADCLIEngineInfoDictionary(void) {
	NSDictionary *info = MADCLIBuildInfo() ?: @{};
	NSNumber *dirty = info[@"MADSourceDirty"] ?: @NO;
	return @{
		@"protocolVersion": @([info[@"MADServeProtocolVersion"] integerValue]),
		@"engineVersion": MADCLIIdentityValue(info, @"MADEngineVersion"),
		@"engineRevision": MADCLIIdentityValue(info, @"MADEngineRevision"),
		@"sourceCommit": MADCLIIdentityValue(info, @"MADSourceCommit"),
		@"sourceCommitShort": MADCLIIdentityValue(info, @"MADSourceCommitShort"),
		@"sourceDirty": dirty,
		@"capabilities": @[ @"open", @"describe", @"query", @"refresh", @"export",
							@"write", @"query-model", @"layout-model", @"sql-entry",
							@"node-result", @"engine-info", MADDocumentCapabilityQueryComposition ],
	};
}

MADCLIExitCode MADCLIRunVersion(MADCLIInvocation *invocation) {
	NSDictionary *info = MADCLIEngineInfoDictionary();

	if (invocation.json) {
		NSData *data = [NSJSONSerialization dataWithJSONObject: info options: 0 error: NULL];
		if (data == nil) return MADCLIExitUsage;
		fwrite(data.bytes, 1, data.length, stdout);
		fputc('\n', stdout);
		return MADCLIExitSuccess;
	}

	NSString *version = [info[@"engineVersion"] isKindOfClass: [NSString class]] ? info[@"engineVersion"] : @"unknown";
	NSString *revision = [info[@"engineRevision"] isKindOfClass: [NSString class]] ? info[@"engineRevision"] : @"unknown";
	NSString *commit = [info[@"sourceCommitShort"] isKindOfClass: [NSString class]] ? info[@"sourceCommitShort"] : @"unknown";
	BOOL dirty = [info[@"sourceDirty"] boolValue];
	printf("MAD Designer engine %s (%s) commit %s%s\n",
		   version.UTF8String, revision.UTF8String, commit.UTF8String,
		   dirty ? " · local build" : "");
	return MADCLIExitSuccess;
}

@implementation MADCLIInvocation

- (NSURL *)documentURL {
	return self.documentPath.length > 0 ? [NSURL fileURLWithPath: MADCLIResolveArgumentPath(self.documentPath)] : nil;
}

@end

#pragma mark -

MADCLIInvocation *MADCLIParseInvocation(NSArray <NSString *> *arguments, NSError **error) {

	MADCLIInvocation *invocation = [[MADCLIInvocation alloc] init];
	NSMutableArray <NSString *> *positional = [NSMutableArray array];

	NSUInteger index = 0;
	while (index < arguments.count) {
		NSString *argument = arguments[index];

		if ([argument isEqualToString: @"--verbose"]) {
			invocation.verbose = YES;
		} else if ([argument isEqualToString: @"--quiet"]) {
			invocation.quiet = YES;
		} else if ([argument isEqualToString: @"--no-keychain"]) {
			invocation.noKeychain = YES;
		} else if ([argument isEqualToString: @"--deterministic"]) {
			invocation.deterministic = YES;
		} else if ([argument isEqualToString: @"--reproducible"]) {
			invocation.reproducible = YES;
		} else if ([argument isEqualToString: @"--json"]) {
			invocation.json = YES;
		} else if ([argument hasPrefix: @"--"]) {

			// Every remaining option takes a value.  A missing value is a usage error
			// rather than a silent default, because the only caller is a script.
			NSString *name = [argument substringFromIndex: 2];
			NSString *value = nil;
			NSRange equals = [name rangeOfString: @"="];
			if (equals.location != NSNotFound) {
				value = [name substringFromIndex: equals.location + 1];
				name = [name substringToIndex: equals.location];
			} else {
				index++;
				if (index >= arguments.count) {
					if (error) *error = MADCLIUsageError([NSString stringWithFormat: @"Option --%@ needs a value.", name]);
					return nil;
				}
				value = arguments[index];
			}

			if ([name isEqualToString: @"format"]) {
				invocation.format = value;
			} else if ([name isEqualToString: @"out"]) {
				invocation.outPath = value;
			} else if ([name isEqualToString: @"credentials"]) {
				invocation.credentials = value;
			} else if ([name isEqualToString: @"host"]) {
				if (value.length == 0) {
					if (error) *error = MADCLIUsageError(@"--host needs a non-empty value.");
					return nil;
				}
				invocation.host = value;
			} else if ([name isEqualToString: @"database"]) {
				if (value.length == 0) {
					if (error) *error = MADCLIUsageError(@"--database needs a non-empty value.");
					return nil;
				}
				invocation.databaseName = value;
			} else if ([name isEqualToString: @"port"]) {
				NSScanner *scanner = [NSScanner scannerWithString: value];
				long long port = 0;
				if (![scanner scanLongLong: &port] || !scanner.isAtEnd || port < 1 || port > 65535) {
					if (error) *error = MADCLIUsageError([NSString stringWithFormat: @"--port needs a port number between 1 and 65535, got '%@'.", value]);
					return nil;
				}
				invocation.port = (NSInteger)port;
			} else if ([name isEqualToString: @"rows"]) {
				NSScanner *scanner = [NSScanner scannerWithString: value];
				long long rows = 0;
				if (![scanner scanLongLong: &rows] || !scanner.isAtEnd || rows < 0) {
					if (error) *error = MADCLIUsageError([NSString stringWithFormat: @"--rows needs a non-negative number, got '%@'.", value]);
					return nil;
				}
				invocation.rows = (NSInteger)rows;
			} else {
				if (error) *error = MADCLIUsageError([NSString stringWithFormat: @"Unknown option --%@.", argument]);
				return nil;
			}
		} else {
			[positional addObject: argument];
		}
		index++;
	}

	if (positional.count == 0) {
		if (error) *error = MADCLIUsageError(@"No command given.");
		return nil;
	}
	invocation.command = positional[0];

	if ([invocation.command isEqualToString: @"help"] ||
		[invocation.command isEqualToString: @"--help"] ||
		[invocation.command isEqualToString: @"-h"]) {
		invocation.command = @"help";
		return invocation;
	}

	// `version` reports the build identity; like `help` and `serve` it takes no document.
	if ([invocation.command isEqualToString: MADCLICommandVersion]) {
		if (positional.count > 1) {
			if (error) *error = MADCLIUsageError(@"mad version takes no document.");
			return nil;
		}
		return invocation;
	}

	// `serve` is the long-lived stdio mode (docs/developers/build/windows.md §Phase 4): it takes
	// no document on the command line -- the path arrives in the `open` request.
	if ([invocation.command isEqualToString: MADCLICommandServe]) {
		if (positional.count > 1) {
			if (error) *error = MADCLIUsageError(@"mad serve takes no document.");
			return nil;
		}
		return invocation;
	}

	if (positional.count < 2) {
		if (error) *error = MADCLIUsageError([NSString stringWithFormat: @"mad %@ needs a document.", invocation.command]);
		return nil;
	}
	invocation.documentPath = positional[1];

	static NSSet <NSString *> *known = nil;
	static dispatch_once_t onceToken;
	dispatch_once(&onceToken, ^{
		known = [NSSet setWithObjects: MADCLICommandInspect, MADCLICommandSchema, MADCLICommandQuery,
									   MADCLICommandRefresh, MADCLICommandExport, MADCLICommandWrite, nil];
	});
	if (![known containsObject: invocation.command]) {
		if (error) *error = MADCLIUsageError([NSString stringWithFormat: @"Unknown command '%@'.", invocation.command]);
		return nil;
	}

	return invocation;
}

BOOL MADCLIApplyConnectionOverrides(MADCLIInvocation *invocation,
									id <MADDocumentDataProtocol> document,
									NSError **error) {

	if (invocation.host.length == 0 && invocation.databaseName.length == 0 && invocation.port == 0) {
		return YES;
	}

	RptqDocument *model = document.activeDocumentModel;
	RptqDatabase *storedDatabase = model.hasDatabaseSchemas.anyObject;
	if (storedDatabase == nil) {
		if (error) *error = MADCLIUsageError(@"The document has no source database to override.");
		return NO;
	}

	NSObject <MADConnectionsPropertiesProtocol> *stored =
		(NSObject <MADConnectionsPropertiesProtocol> *)storedDatabase.ownedByUser;
	if (stored == nil) {
		if (error) *error = MADCLIUsageError(@"The document has no stored connection to override.");
		return NO;
	}

	// A Sqlite3 connection is a file, not a server: silently ignoring the flags
	// would make a script believe it had pointed the run somewhere it had not.
	if (stored.databaseType == MADDatabaseTypeSqlite3) {
		if (error) *error = MADCLIUsageError(@"--host, --port and --database only apply to a server database; this document uses Sqlite3.");
		return NO;
	}

	// Anything not overridden keeps what the document stored.  The port in the
	// document is the default, not a requirement.
	NSString *host = invocation.host.length > 0 ? invocation.host : stored.host;
	NSString *databaseName = invocation.databaseName.length > 0 ? invocation.databaseName : stored.database;
	NSInteger port = invocation.port > 0 ? invocation.port : stored.port;

	MADDatabaseConnection *connection =
		[MADDatabaseConnection newDatabaseConnectionWithType: stored.databaseType
														host: host
													database: databaseName
														port: port];
	if (connection == nil) {
		if (error) *error = MADCLIUsageError(@"Could not build a connection for this document's driver.");
		return NO;
	}

	[document updateDatabaseWithConnection: connection];
	return YES;
}

NSString *MADCLIUsageString(void) {
	// The format list is the export seam's, so a format added as a new class appears
	// here without this string being edited (MADReportExporterRegistry.h).  It is
	// every registered format, pdf included -- it is an exporter now, and a build
	// that cannot produce it says so when it is asked for.
	NSArray <NSString *> *formats = [MADReportExporterRegistry registeredFormatNames];

	NSMutableString *usage = [[NSMutableString alloc] init];
	[usage appendFormat:
			@"mad -- MAD Designer command line\n"
			"\n"
			"  mad <command> [options] <document.mad>\n"
			"\n"
			"Commands:\n"
			"  inspect   read the container and report what is in it\n"
			"  schema    print the database schema the document was built against\n"
			"  query     print the SQL the document's query generates\n"
			"  refresh   run the query and fill the row cache\n"
			"  export    render the report and write it out\n"
			"  write     write the document out as a .mad (a copy; --out is required)\n"
			"  serve     speak newline-delimited JSON over stdio (the Windows shell's boundary)\n"
			"  version   print the engine identity and the source commit (--json for machines)\n"
			"\n"
			"Options:\n"
			"  --format <name>          output format (export: %@)\n"
			"  --out <path>             output path; '-' or absent is stdout\n",
			[formats componentsJoinedByString: @", "]];
	[usage appendString:
			@"  --credentials user:pass  source-database credentials\n"
			@"  --host <name>            source-database host override\n"
			@"  --port <n>               source-database port override, 1-65535\n"
			@"  --database <name>        source-database name override\n"
			@"  --no-keychain            never read the keychain\n"
			@"  --deterministic          pin the export's dates and identifier, so two\n"
			@"                           runs over unchanged data are byte-identical\n"
			@"  --reproducible           pin the .mad archive's inputs -- time, ownership,\n"
			@"                           member order -- so the same document writes the\n"
			@"                           same bytes anywhere (write)\n"
			@"  --rows N                 stop after N rows (refresh)\n"
			@"  --verbose                log the data path at each stage\n"
			@"  --quiet                  suppress everything but the result\n"
			@"\n"
			@"Exit codes: 0 success, 1 usage, 2 bad document, 3 database unreachable,\n"
			@"            4 query failed, 5 export failed\n"];
	return usage;
}

#pragma mark - Logging

void MADCLILog(MADCLIInvocation *invocation, NSString *format, ...) {
	if (invocation.quiet) return;
	va_list arguments;
	va_start(arguments, format);
	NSString *message = [[NSString alloc] initWithFormat: format arguments: arguments];
	va_end(arguments);
	fprintf(stderr, "%s\n", message.UTF8String);
}

void MADCLIVerbose(MADCLIInvocation *invocation, NSString *format, ...) {
	if (!invocation.verbose || invocation.quiet) return;
	va_list arguments;
	va_start(arguments, format);
	NSString *message = [[NSString alloc] initWithFormat: format arguments: arguments];
	va_end(arguments);
	fprintf(stderr, "%s\n", message.UTF8String);
}

void MADCLIError(NSString *format, ...) {
	va_list arguments;
	va_start(arguments, format);
	NSString *message = [[NSString alloc] initWithFormat: format arguments: arguments];
	va_end(arguments);
	fprintf(stderr, "%s\n", message.UTF8String);
}

NSString *MADCLIDescriptionForError(NSError *error) {
	if (error == nil) return @"no error given";
	NSString *description = error.localizedDescription;
	NSString *reason = error.localizedFailureReason;
	if (reason.length == 0 || [reason isEqualToString: description]) {
		return description.length > 0 ? description : @"Error";
	}
	return [NSString stringWithFormat: @"%@: %@", description, reason];
}
