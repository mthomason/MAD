//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLError.m
//  MAD
//

#import "MADQLError.h"
#import <MADAPI/MADDatabaseConnection.h>

NSString * const MADQLErrorDomain = @"com.everydayapps.mad.madql";

NSString * const MADQLDiagnosticsErrorKey		= @"MADQLDiagnostics";
NSString * const MADQLDiagnosticCodeErrorKey	= @"MADQLDiagnosticCode";
NSString * const MADQLQuerySymbolErrorKey		= @"MADQLQuerySymbol";
NSString * const MADQLSourceNameErrorKey		= @"MADQLSourceName";
NSString * const MADQLPhaseErrorKey				= @"MADQLPhase";
NSString * const MADQLReasonErrorKey			= @"MADQLReason";

MADQLErrorCode MADQLErrorCodeForDiagnostic(NSString *diagnosticCode) {
	if ([diagnosticCode isEqualToString: @"E_SYNTAX"]) return MADQLErrorSyntax;
	if ([diagnosticCode isEqualToString: @"E_VERSION"]) return MADQLErrorVersion;
	if ([diagnosticCode isEqualToString: @"E_DUPLICATE"]) return MADQLErrorDuplicate;
	if ([diagnosticCode isEqualToString: @"E_REFERENCE"]) return MADQLErrorReference;
	if ([diagnosticCode isEqualToString: @"E_FIELD"]) return MADQLErrorField;
	if ([diagnosticCode isEqualToString: @"E_TYPE"]) return MADQLErrorType;
	if ([diagnosticCode isEqualToString: @"E_CYCLE"]) return MADQLErrorCycle;
	if ([diagnosticCode isEqualToString: @"E_ROOT"]) return MADQLErrorRoot;
	if ([diagnosticCode isEqualToString: @"E_BINDING"]) return MADQLErrorBinding;
	if ([diagnosticCode isEqualToString: @"E_SOURCE"]) return MADQLErrorSource;
	if ([diagnosticCode isEqualToString: @"E_CREDENTIAL"]) return MADQLErrorCredential;
	if ([diagnosticCode isEqualToString: @"E_UNREPRESENTABLE"]) return MADQLErrorUnrepresentable;
	if ([diagnosticCode isEqualToString: @"E_UNSUPPORTED"]) return MADQLErrorUnsupported;
	if ([diagnosticCode isEqualToString: @"E_TIMEOUT"]) return MADQLErrorTimeout;
	if ([diagnosticCode isEqualToString: @"E_LIMIT"]) return MADQLErrorLimit;
	if ([diagnosticCode isEqualToString: @"E_INPUT"]) return MADQLErrorInput;
	if ([diagnosticCode isEqualToString: @"E_OUTPUT"]) return MADQLErrorOutput;
	if ([diagnosticCode isEqualToString: @"E_CANCELLED"]) return MADQLErrorCancelled;
	return MADQLErrorInternal;
}

NSError *MADQLErrorWithDiagnostic(MADQLDiagnostic *diagnostic, NSString *phase) {
	return MADQLErrorWithDiagnostics(diagnostic ? @[ diagnostic ] : @[], phase);
}

NSError *MADQLErrorWithDiagnostics(NSArray<MADQLDiagnostic *> *diagnostics, NSString *phase) {
	MADQLDiagnostic *first = diagnostics.firstObject;
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = first.message ?: @"The MADQL program could not be validated.";
	userInfo[MADQLDiagnosticCodeErrorKey] = first.code ?: @"E_INTERNAL";
	userInfo[MADQLDiagnosticsErrorKey] = diagnostics;
	if (phase.length > 0) userInfo[MADQLPhaseErrorKey] = phase;
	if (first.querySymbol.length > 0) userInfo[MADQLQuerySymbolErrorKey] = first.querySymbol;
	if (first.reason.length > 0) userInfo[MADQLReasonErrorKey] = first.reason;
	return [NSError errorWithDomain: MADQLErrorDomain
							   code: MADQLErrorCodeForDiagnostic(first.code ?: @"E_INTERNAL")
						   userInfo: userInfo];
}

NSError *MADQLErrorMake(MADQLErrorCode code,
						NSString *diagnosticCode,
						NSString *message,
						NSString *phase,
						NSString *sourceName,
						NSString *querySymbol) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = message;
	userInfo[MADQLDiagnosticCodeErrorKey] = diagnosticCode;
	if (phase.length > 0) userInfo[MADQLPhaseErrorKey] = phase;
	if (sourceName.length > 0) userInfo[MADQLSourceNameErrorKey] = sourceName;
	if (querySymbol.length > 0) userInfo[MADQLQuerySymbolErrorKey] = querySymbol;
	MADQLDiagnostic *diagnostic =
		[[MADQLDiagnostic alloc] initWithCode: diagnosticCode ?: @"E_INTERNAL"
									  message: message ?: @"The MADQL operation failed."
									messageId: nil
										 span: nil
								  arguments: @[]];
	diagnostic.phase = phase;
	diagnostic.severity = @"error";
	diagnostic.querySymbol = querySymbol;
	diagnostic.nodePath = querySymbol;
	diagnostic.identifier = sourceName;
	userInfo[MADQLDiagnosticsErrorKey] = @[ diagnostic ];
	return [NSError errorWithDomain: MADQLErrorDomain code: code userInfo: userInfo];
}

NSError *MADQLErrorWithConnectionFailure(NSError *failure, NSString *sourceName) {
	NSString *detail = failure.userInfo[NSLocalizedFailureReasonErrorKey]
		?: failure.localizedFailureReason
		?: failure.localizedDescription
		?: @"unknown error";
	BOOL unsupported = [failure.userInfo[MADDatabaseTransportUnsupportedErrorKey] boolValue]
		|| ([failure.domain hasSuffix: @"MADTds"] && failure.code == 3)
		|| ([failure.domain hasSuffix: @"MTDatabaseTds"] && failure.code == 3)
		|| ([failure.domain containsString: @"Postgres"] && failure.code == 1003);
	if (unsupported) {
		return MADQLErrorMake(MADQLErrorUnsupported, @"E_UNSUPPORTED",
							  [NSString stringWithFormat: @"The source '%@' cannot enforce the requested transport policy: %@",
							   sourceName ?: @"", detail],
							  @"connect", sourceName, nil);
	}
	NSString *lower = detail.lowercaseString;
	BOOL transport = [lower rangeOfString: @"tls"].location != NSNotFound
		|| [lower rangeOfString: @"ssl"].location != NSNotFound
		|| [lower rangeOfString: @"certificate"].location != NSNotFound
		|| [lower rangeOfString: @"handshake"].location != NSNotFound;
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = [NSString stringWithFormat: @"The source '%@' could not connect: %@",
										   sourceName ?: @"", detail];
	userInfo[MADQLDiagnosticCodeErrorKey] = @"E_SOURCE";
	userInfo[MADQLPhaseErrorKey] = @"connect";
	userInfo[MADQLReasonErrorKey] = transport ? @"transport" : @"authentication";
	if (sourceName.length > 0) userInfo[MADQLSourceNameErrorKey] = sourceName;
	if (failure != nil) userInfo[NSUnderlyingErrorKey] = failure;
	return [NSError errorWithDomain: MADQLErrorDomain code: MADQLErrorSource userInfo: userInfo];
}
