//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIAuthoringCommands.h
//  mad
//
//  The Stage 2 authoring command families: create, madql, layout, compose,
//  diff, sources, labels and layout preview.  One registry entry per signature.
//

#ifndef MAD_MADCLIAuthoringCommands_h
#define MAD_MADCLIAuthoringCommands_h

#import <Foundation/Foundation.h>
#import "MADCLIKit.h"

@class MADQLProgram, RptqQuery, MADQLSourceDescriptor, MADCLISourceSnapshot;

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT void MADCLIRegisterAuthoringCommands(MADCLICommandRegistry *registry);

/// Shared by the authoring modules: the canonical selection options
/// (--query ID / --root) and the bindings option.
FOUNDATION_EXPORT NSArray<MADCLIOptionSpec *> *MADCLIAuthoringSelectionOptions(void);
FOUNDATION_EXPORT MADCLIOptionSpec *MADCLIAuthoringBindingsOption(void);

/// Opens a `.mad` with the headless document, converting a failure to a typed
/// outcome.  The caller owns the returned document.
FOUNDATION_EXPORT id _Nullable MADCLIAuthoringOpenDocument(MADCLIContext *context,
														   NSURL *url,
														   MADCLIOutcome * _Nullable * _Nullable failure);

/// Reads a program path or `-` and parses MADQL 1.
FOUNDATION_EXPORT MADQLProgram * _Nullable MADCLIAuthoringParseProgram(NSString *path,
																	  MADCLIContext *context,
																	  MADCLIOutcome * _Nullable * _Nullable failure);

/// Writes `text` to the command's --out (or stdout), atomically.  Returns the
/// outcome or nil with `failure` set.
FOUNDATION_EXPORT MADCLIOutcome * _Nullable MADCLIAuthoringWriteText(MADCLIContext *context,
																	 NSString *text,
																	 NSString * _Nullable defaultName,
																	 MADCLIOutcome * _Nullable * _Nullable failure);

/// The selected query in a document, or a typed failure.
FOUNDATION_EXPORT RptqQuery * _Nullable MADCLIAuthoringSelectQuery(MADCLIContext *context,
																   id document,
																   MADCLIOutcome * _Nullable * _Nullable failure);

/// A typed diagnostic body for the editing-profile diagnostics.
FOUNDATION_EXPORT NSArray<NSDictionary *> *MADCLIAuthoringDiagnosticObjects(NSArray *diagnostics);

/// Loads the snapshots a program needs, from --snapshot files or live
/// metadata.  Snapshot mode is offline and rejects every AUTH, LIVE and TLS
/// selector.  Returns nil with a typed outcome on failure.
FOUNDATION_EXPORT NSDictionary<NSString *, MADCLISourceSnapshot *> * _Nullable
MADCLIAuthoringSchemasForProgram(MADCLIContext *context,
								 MADQLProgram *program,
								 NSDictionary<NSString *, MADQLSourceDescriptor *> *sources,
								 NSString * _Nullable canonicalPath,
								 BOOL * _Nullable liveValidation,
								 MADCLIOutcome * _Nullable * _Nullable failure);

/// The shared failure envelopes for the authoring families.
FOUNDATION_EXPORT MADCLIOutcome *MADCLIAuthoringFailureOutcome(NSError * _Nullable error,
															  NSString *fallbackCode,
															  NSString *phase);
FOUNDATION_EXPORT MADCLIOutcome *MADCLIAuthoringUsageOutcome(NSString *message);

NS_ASSUME_NONNULL_END

#endif
