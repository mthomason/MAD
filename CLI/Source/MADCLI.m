//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLI.m
//  MAD Designer
//
//  The build identity and path resolution shared by the registry and the serve
//  protocol.  Command parsing and dispatch live in MADCLIParser.m; this file has
//  no second dispatcher.
//

#import "MADCLI.h"

#import <MAD/MADReportExporterRegistry.h>
#import <MAD/MADConstants.h>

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
							@"node-result", @"engine-info", @"close", @"exact-values",
							@"set-element-numeric-format",
							MADDocumentCapabilityQueryComposition,
							MADDocumentCapabilityMADQL,
							MADDocumentCapabilityMADQLExtended,
							@"recovery-list", @"recovery-checkpoint", @"recovery-recover",
							@"recovery-adopt", @"recovery-discard", @"recovery-close" ],
	};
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
