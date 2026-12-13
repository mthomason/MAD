//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLError.h
//  MAD
//
//  One error domain for the MADQL surface.  A diagnostic keeps its closed code
//  and UTF-8 span; the error's localized description is invariant English, and
//  the CLI adds the localized presentation.
//

#ifndef MAD_MADQLError_h
#define MAD_MADQLError_h

#import <Foundation/Foundation.h>
#import "MADQLProgram.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const MADQLErrorDomain;

typedef NS_ENUM(NSInteger, MADQLErrorCode) {
	MADQLErrorSyntax = 1,
	MADQLErrorVersion,
	MADQLErrorDuplicate,
	MADQLErrorReference,
	MADQLErrorField,
	MADQLErrorType,
	MADQLErrorCycle,
	MADQLErrorRoot,
	MADQLErrorBinding,
	MADQLErrorSource,
	MADQLErrorCredential,
	MADQLErrorUnrepresentable,
	MADQLErrorUnsupported,
	MADQLErrorTimeout,
	MADQLErrorLimit,
	MADQLErrorInput,
	MADQLErrorOutput,
	MADQLErrorCancelled,
	MADQLErrorInternal,
};

/// Keys in the error's userInfo.
FOUNDATION_EXPORT NSString * const MADQLDiagnosticsErrorKey;	// NSArray<MADQLDiagnostic *>
FOUNDATION_EXPORT NSString * const MADQLDiagnosticCodeErrorKey;	// NSString, e.g. E_TYPE
FOUNDATION_EXPORT NSString * const MADQLQuerySymbolErrorKey;	// NSString
FOUNDATION_EXPORT NSString * const MADQLSourceNameErrorKey;		// NSString
FOUNDATION_EXPORT NSString * const MADQLPhaseErrorKey;			// NSString
FOUNDATION_EXPORT NSString * const MADQLReasonErrorKey;			// NSString

FOUNDATION_EXPORT MADQLErrorCode MADQLErrorCodeForDiagnostic(NSString *diagnosticCode);

/// The error carrying a single diagnostic.
FOUNDATION_EXPORT NSError *MADQLErrorWithDiagnostic(MADQLDiagnostic *diagnostic, NSString *phase);

/// The error carrying the first diagnostic of a parse result.
FOUNDATION_EXPORT NSError *MADQLErrorWithDiagnostics(NSArray<MADQLDiagnostic *> *diagnostics, NSString *phase);

/// A plain error with a code, message and optional source/query.
FOUNDATION_EXPORT NSError *MADQLErrorMake(MADQLErrorCode code,
										  NSString *diagnosticCode,
										  NSString *message,
										  NSString *phase,
										  NSString * _Nullable sourceName,
										  NSString * _Nullable querySymbol);

/// Wraps a driver connection failure for the MADQL surface.  A policy the
/// driver cannot enforce becomes E_UNSUPPORTED; every other failure keeps
/// E_SOURCE and is classified as transport or authentication in
/// MADQLReasonErrorKey.  The driver error is preserved as the underlying error.
FOUNDATION_EXPORT NSError *MADQLErrorWithConnectionFailure(NSError * _Nullable failure,
														   NSString * _Nullable sourceName);

NS_ASSUME_NONNULL_END

#endif
