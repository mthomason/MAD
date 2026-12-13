//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLI.h
//  MAD Designer
//
//  Facts shared by the command registry and the serve protocol: the shipped
//  exit vocabulary, build identity, path resolution and the serve command.
//  Every command is implemented in the registry (MADCLIKit.h); this header no
//  longer declares a second invocation parser or a second set of verbs.
//

#ifndef MAD_MADCLI_h
#define MAD_MADCLI_h

#import <Foundation/Foundation.h>

#import "MADCLIKit.h"

/// The shipped process exit vocabulary.  The Stage 1 dispatcher reports the
/// wider rev 5 set (MADCLIExitStatus); these remain the codes the serve
/// protocol puts in an error response and the codes a native command returns.
typedef NS_ENUM(int, MADCLIExitCode) {
	MADCLIExitSuccess				= 0,
	MADCLIExitUsage					= 1,
	MADCLIExitBadDocument			= 2,
	MADCLIExitDatabaseUnreachable	= 3,
	MADCLIExitQueryFailed			= 4,
	MADCLIExitExportFailed			= 5,
};

/// Make a path from the command line absolute, relative to the caller's shell
/// rather than to this process.  The iOS Simulator build runs on the far side
/// of a container, so build.sh passes the shell's directory in MAD_HOST_CWD.
FOUNDATION_EXPORT NSString *MADCLIResolveArgumentPath(NSString *path);

/// The generated build identity (MADBuildInfo.plist) beside the executable, or
/// nil when this build did not produce one.  Never a tracked plist.
FOUNDATION_EXPORT NSDictionary * _Nullable MADCLIBuildInfo(void);

/// The identity object shared by `mad version --json` and `mad serve`'s
/// `engine-info`: protocolVersion, engineVersion, engineRevision, sourceCommit,
/// sourceCommitShort, sourceDirty, capabilities.  Missing values are empty
/// strings rather than JSON null.
FOUNDATION_EXPORT NSDictionary * MADCLIEngineInfoDictionary(void);

/// An error's text for the terminal.  -localizedDescription alone is often just
/// "Error"; the drivers put the database's own words in the failure reason, and
/// printing only the description made a failed refresh read as a bare "Error".
FOUNDATION_EXPORT NSString *MADCLIDescriptionForError(NSError * _Nullable error);

/// The long-lived newline-delimited JSON protocol on stdin/stdout.  It owns the
/// streams for its whole run and never writes a command envelope to stdout.
FOUNDATION_EXPORT MADCLIOutcome * _Nullable MADCLIServeCommand(MADCLIContext *context,
															   NSError * _Nullable * _Nullable error);

#endif
