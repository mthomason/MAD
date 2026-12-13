//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIAuthoringSupport.h
//  mad
//
//  The small shared pieces every authoring command uses: a strict JSON reader
//  (duplicate keys rejected), typed usage/unsupported/conflict failures, a
//  document digest, and an exclusive atomic artifact writer that never exposes
//  a partial destination.
//

#ifndef MAD_MADCLIAuthoringSupport_h
#define MAD_MADCLIAuthoringSupport_h

#import <Foundation/Foundation.h>
#import "MADCLIKit.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *MADCLIAuthoringErrorDomain;

/// E_USAGE / E_INPUT / E_OUTPUT / E_CONFLICT / E_UNSUPPORTED / E_BINDING.
FOUNDATION_EXPORT NSError *MADCLIAuthoringError(NSString *code,
												NSString *message,
												NSString * _Nullable phase);

FOUNDATION_EXPORT MADCLIOutcome *MADCLIOutcomeForAuthoringError(NSError * _Nullable error,
																 NSString *fallbackCode,
																 NSString *phase);

/// Reads exactly one UTF-8 JSON object.  Rejects a BOM, trailing data, an
/// embedded NUL, duplicate object keys at any depth, and non-JSON numbers.
FOUNDATION_EXPORT id _Nullable MADCLIStrictJSONObjectFromData(NSData *data,
															 NSError * _Nullable * _Nullable error);

FOUNDATION_EXPORT id _Nullable MADCLIStrictJSONObjectFromFile(NSString *path,
															  NSError * _Nullable * _Nullable error);

/// The SHA-256 of a file's bytes, lowercase hex, or nil when unreadable.
FOUNDATION_EXPORT NSString * _Nullable MADCLIFileDigest(NSURL *url);

/// Writes `data` to `url` through a sibling temporary file and an exclusive
/// link/rename.  With `noClobber`, an existing destination is `E_CONFLICT`
/// before any bytes are written.  The parent must already exist.
FOUNDATION_EXPORT BOOL MADCLIWriteArtifact(NSData *data,
											NSURL *url,
											BOOL noClobber,
											NSError * _Nullable * _Nullable error);

/// A compact UTF-8 object plus LF, the one machine line every command writes.
FOUNDATION_EXPORT NSData * _Nullable MADCLIJSONLine(id object,
													NSError * _Nullable * _Nullable error);

/// `NSJSONWritingSortedKeys` where Foundation declares it (Apple), zero where
/// it does not (GNUstep Base).  Every artifact writer uses this so the option
/// list is written once.
FOUNDATION_EXPORT NSJSONWritingOptions MADCLIJSONSortedWritingOptions(void);

/// "query 2 'sales'" style location for a diagnostic.
FOUNDATION_EXPORT NSString *MADCLILocation(NSString * _Nullable query, NSString * _Nullable field);

/// The stable type name a document schema stores: "Number", "String", ...
FOUNDATION_EXPORT NSString *MADCLIStableDataTypeName(NSInteger dataType);

/// A query identifier list rendered for human output.
FOUNDATION_EXPORT NSString *MADCLIIdentifierList(NSArray<NSNumber *> *identifiers);

NS_ASSUME_NONNULL_END

#endif
