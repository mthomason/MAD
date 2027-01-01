//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIVerifiedDelivery.m
//  mad
//
//  See MADCLIVerifiedDelivery.h.
//

#import "MADCLIVerifiedDelivery.h"
#if defined(MAD_TEST_HOOKS)
#import <MAD/MADReceiptV3Writer.h>
#endif

#import <MAD/MADDocumentExecution.h>
#import <MAD/MADQLError.h>
#import <MAD/MADReceiptV3.h>

#pragma mark - Safe diagnostics

static void MADCLICollectErrorTokens(NSError *error, NSString **categoryOut, NSString **reasonOut) {
	NSError *current = error;
	for (NSUInteger depth = 0; depth < 8 && [current isKindOfClass: [NSError class]]; depth++) {
		NSDictionary *info = current.userInfo;
		if (*categoryOut == nil) {
			for (NSString *key in @[ MADVerifiedResultFailureCategoryErrorKey, MADReceiptV3FailureCategoryErrorKey ]) {
				id value = info[key];
				if ([value isKindOfClass: [NSString class]] && ((NSString *)value).length > 0) {
					*categoryOut = (NSString *)value;
					break;
				}
			}
		}
		if (*reasonOut == nil) {
			for (NSString *key in @[ MADVerifiedResultReasonErrorKey, MADReceiptV3ReasonErrorKey ]) {
				id value = info[key];
				if ([value isKindOfClass: [NSString class]] && ((NSString *)value).length > 0) {
					*reasonOut = (NSString *)value;
					break;
				}
			}
		}
		id underlying = info[NSUnderlyingErrorKey];
		if (![underlying isKindOfClass: [NSError class]]) break;
		current = (NSError *)underlying;
	}
}

static BOOL MADCLIReasonContains(NSString * _Nullable reason, NSString *needle) {
	return reason != nil && [reason rangeOfString: needle options: NSCaseInsensitiveSearch].location != NSNotFound;
}

static BOOL MADCLIErrorChainHasVerifiedCode(NSError *error, MADVerifiedResultErrorCode code) {
	NSError *current = error;
	for (NSUInteger depth = 0; depth < 8 && [current isKindOfClass: [NSError class]]; depth++) {
		if ([current.domain isEqualToString: MADVerifiedResultErrorDomain] && current.code == code) return YES;
		id underlying = current.userInfo[NSUnderlyingErrorKey];
		if (![underlying isKindOfClass: [NSError class]]) break;
		current = (NSError *)underlying;
	}
	return NO;
}

BOOL MADCLIVerifiedErrorIsCancellation(NSError *error) {
	if (error == nil) return NO;
	NSString *category = nil;
	NSString *reason = nil;
	MADCLICollectErrorTokens(error, &category, &reason);
	if ([category isEqualToString: @"cancelled"] ||
		[reason isEqualToString: @"cancelled"] ||
		[reason hasPrefix: @"cancel"]) return YES;
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorCancelled)) return YES;
	NSError *current = error;
	for (NSUInteger depth = 0; depth < 8 && [current isKindOfClass: [NSError class]]; depth++) {
		if ([current.domain isEqualToString: @"MADReportExport"] && current.code == 11) return YES;
		if ([current.domain isEqualToString: MADQLErrorDomain] &&
			[current.userInfo[MADQLDiagnosticCodeErrorKey] isEqualToString: @"E_CANCELLED"]) return YES;
		id underlying = current.userInfo[NSUnderlyingErrorKey];
		if (![underlying isKindOfClass: [NSError class]]) break;
		current = (NSError *)underlying;
	}
	return NO;
}

static BOOL MADCLIVerifiedErrorIsConfirmedInvalid(NSError *error);

BOOL MADCLIVerifiedErrorIsIntegrityFailure(NSError *error) {
	if (error == nil) return NO;
	if (MADCLIVerifiedErrorIsCancellation(error)) return NO;
	if (MADCLIVerifiedErrorIsConfirmedInvalid(error)) return YES;
	NSString *category = nil;
	NSString *reason = nil;
	MADCLICollectErrorTokens(error, &category, &reason);
	if (category.length > 0 && ![category isEqualToString: @"cancelled"]) return YES;
	if (reason.length > 0 && ![reason isEqualToString: @"cancelled"]) return YES;
	static const NSInteger codes[] = {
		MADVerifiedResultErrorReceiptUnavailable,
		MADVerifiedResultErrorReceiptInvalid,
		MADVerifiedResultErrorUnsupportedPublication,
		MADVerifiedResultErrorVerificationEvidenceUnavailable,
		MADVerifiedResultErrorDefinitionIncompatible,
		MADVerifiedResultErrorContextIncompatible,
		MADVerifiedResultErrorStructuralDamage,
		MADVerifiedResultErrorContentDigestMismatch,
		MADVerifiedResultErrorUnverifiedHistorical,
		MADVerifiedResultErrorDatabaseInUse,
		MADVerifiedResultErrorPublicationChanged,
		MADVerifiedResultErrorInvalidated,
		MADVerifiedResultErrorAdapterUnavailable,
		MADVerifiedResultErrorPermission,
		MADVerifiedResultErrorIO,
		MADVerifiedResultErrorInvalidRequest,
		MADVerifiedResultErrorCloseTimedOut,
	};
	for (size_t i = 0; i < sizeof(codes) / sizeof(codes[0]); i++) {
		if (MADCLIErrorChainHasVerifiedCode(error, (MADVerifiedResultErrorCode)codes[i])) return YES;
	}
	return NO;
}

NSString *MADCLIVerifiedSafeMessage(NSError *error) {
	if (error == nil) return @"The verified result could not be used.";
	if (MADCLIVerifiedErrorIsCancellation(error)) {
		return @"The operation was cancelled.";
	}
	NSString *category = nil;
	NSString *reason = nil;
	MADCLICollectErrorTokens(error, &category, &reason);
	if ([category isEqualToString: @"content_digest_mismatch"] ||
		MADCLIReasonContains(reason, @"digest") ||
		MADCLIReasonContains(reason, @"sha") ||
		MADCLIReasonContains(reason, @"length_mismatch")) {
		return @"The published result content does not match its verified digest. Refresh the report.";
	}
	if ([category isEqualToString: @"structural_damage"]) {
		return @"The published result's structure does not match its verified metadata. Refresh the report.";
	}
	if ([category isEqualToString: @"unsupported_publication"] ||
		[reason isEqualToString: @"unsupported_version"] ||
		MADCLIReasonContains(reason, @"unsupported")) {
		return @"The published result uses a format this build does not support.";
	}
	if ([category isEqualToString: @"definition_incompatible"]) {
		return @"The published result was created for a different document definition.";
	}
	if ([category isEqualToString: @"context_incompatible"]) {
		return @"The published result is not bound to the current execution context.";
	}
	if ([category isEqualToString: @"unverified_historical"] ||
		[reason isEqualToString: @"legacy_receipt_version"]) {
		return @"The cached result uses a legacy receipt and is not content-verified.";
	}
	if ([category isEqualToString: @"malformed_receipt"] ||
		[category isEqualToString: @"inconsistent_metadata"] ||
		[category isEqualToString: @"incomplete_publication"]) {
		return @"The published result metadata is invalid or incomplete. Refresh the report.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorVerificationEvidenceUnavailable) ||
		[reason isEqualToString: @"verification_evidence_unavailable"] ||
		MADCLIReasonContains(reason, @"evidence")) {
		return @"Required verification evidence for the published result is unavailable.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorDefinitionIncompatible)) {
		return @"The published result was created for a different document definition.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorContextIncompatible)) {
		return @"The published result is not bound to the current execution context.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorUnsupportedPublication)) {
		return @"The published result uses a format this build does not support.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorContentDigestMismatch)) {
		return @"The published result content does not match its verified digest. Refresh the report.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorStructuralDamage)) {
		return @"The published result's structure does not match its verified metadata. Refresh the report.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorReceiptInvalid) ||
		MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorReceiptUnavailable)) {
		return @"The published result metadata is invalid or incomplete. Refresh the report.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorPublicationChanged)) {
		return @"The publication changed; the requested generation is no longer available.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorInvalidated)) {
		return @"The verified result is no longer available.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorPermission)) {
		return @"The result cache is not authorized for verified reading.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorAdapterUnavailable)) {
		return @"A verified SQLite connection is not available on this platform.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorDatabaseInUse) ||
		MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorCloseTimedOut)) {
		return @"The verified result is in use; retry the operation.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorInvalidRequest)) {
		return @"The verified result selection is invalid.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorUnverifiedHistorical)) {
		return @"The cached result uses a legacy receipt and is not content-verified.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorIO) ||
		MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorReceiptUnavailable)) {
		return @"The verified result could not be read.";
	}
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorCancelled)) {
		return @"The operation was cancelled.";
	}
	return @"The verified result could not be used.";
}

NSString *MADCLIVerifiedDetailText(NSError *error) {
	if (error == nil) return @"The verified result could not be used.";
	if ([error.domain isEqualToString: MADQLErrorDomain]) {
		return error.localizedDescription.length > 0 ? error.localizedDescription : @"The verified result could not be used.";
	}
	return MADCLIVerifiedSafeMessage(error);
}

static NSError *MADCLIErrorAddingUnderlying(NSError *error, NSError *underlying) {
	if (underlying == nil) return error;
	NSMutableDictionary *info = [error.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
	info[NSUnderlyingErrorKey] = underlying;
	return [NSError errorWithDomain: error.domain code: error.code userInfo: info];
}

NSError *MADCLIVerifiedDeliveryError(NSError *underlying, NSString *phase) {
	if (underlying != nil && [underlying.domain isEqualToString: MADQLErrorDomain]) {
		NSString *code = underlying.userInfo[MADQLDiagnosticCodeErrorKey];
		if ([code isEqualToString: @"E_GENERATION"] || [code isEqualToString: @"E_CANCELLED"]) {
			return underlying;
		}
	}
	NSString *safePhase = phase.length > 0 ? phase : @"read";
	NSString *message = MADCLIVerifiedSafeMessage(underlying);
	if (underlying != nil &&
		([underlying.domain isEqualToString: @"MADReportExport"] ||
		 [underlying.domain isEqualToString: MADDocumentExecutionErrorDomain]) &&
		underlying.localizedDescription.length > 0 &&
		!MADCLIVerifiedErrorIsCancellation(underlying)) {
		message = underlying.localizedDescription;
	}
	if (MADCLIVerifiedErrorIsCancellation(underlying)) {
		return MADCLIErrorAddingUnderlying(MADQLErrorMake(MADQLErrorCancelled, @"E_CANCELLED", message, safePhase, nil, nil), underlying);
	}
	return MADCLIErrorAddingUnderlying(MADQLErrorMake(MADQLErrorInput, @"E_GENERATION", message, safePhase, nil, nil), underlying);
}

static NSError *MADCLIVerifiedSyntheticFailure(MADVerifiedResultErrorCode code,
											   NSString *category,
											   NSString *reason,
											   NSString *message,
											   NSString *generation) {
	NSMutableDictionary *info = [NSMutableDictionary dictionary];
	info[NSLocalizedDescriptionKey] = message;
	if (category.length > 0) info[MADVerifiedResultFailureCategoryErrorKey] = category;
	if (reason.length > 0) info[MADVerifiedResultReasonErrorKey] = reason;
	if (generation.length > 0) info[MADVerifiedResultEntryGenerationErrorKey] = generation;
	return [NSError errorWithDomain: MADVerifiedResultErrorDomain code: code userInfo: info];
}

static BOOL MADCLIVerifiedErrorIsConfirmedInvalid(NSError *error) {
	if (error == nil) return NO;
	if (MADCLIVerifiedErrorIsCancellation(error)) return NO;
	NSString *category = nil;
	NSString *reason = nil;
	MADCLICollectErrorTokens(error, &category, &reason);
	for (NSString *token in @[ @"content_digest_mismatch", @"structural_damage",
								 @"malformed_receipt", @"inconsistent_metadata",
								 @"incomplete_publication", @"unsupported_publication" ]) {
		if ([category isEqualToString: token]) return YES;
	}
	if ([reason isEqualToString: @"unsupported_version"]) return YES;
	if (MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorContentDigestMismatch) ||
		MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorStructuralDamage) ||
		MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorReceiptInvalid) ||
		MADCLIErrorChainHasVerifiedCode(error, MADVerifiedResultErrorUnsupportedPublication)) return YES;
	return NO;
}

NSString *MADCLIVerificationStructureTokenForError(NSError *error) {
	if (error == nil) return @"unavailable";
	if (MADCLIVerifiedErrorIsConfirmedInvalid(error)) return @"invalid";
	return @"unavailable";
}

NSDictionary<NSString *, NSString *> *MADCLIVerificationObjectForView(MADVerifiedResultView *view, BOOL rowsRead) {
	NSString *structure = @"unavailable";
	NSString *content = @"not-checked";
	if (view != nil) {
		if (view.declaredOnly || view.operation == MADVerifiedResultOperationInspectMetadata) {
			structure = MADCLIVerificationStructureTokenForError(view.failureError);
			if (view.metadataValidated && view.failureError == nil) structure = @"unavailable";
		} else if (view.structurallyAvailable) {
			structure = @"verified";
		} else if (view.structureState == MADVerifiedResultStructureStateInvalid) {
			structure = @"invalid";
		} else if (view.structureState == MADVerifiedResultStructureStateUnavailable ||
				   view.structureState == MADVerifiedResultStructureStateUnobserved) {
			structure = MADCLIVerificationStructureTokenForError(view.failureError);
			if (view.structureState == MADVerifiedResultStructureStateUnavailable) structure = @"unavailable";
		}
		if (!view.declaredOnly && view.metadataValidated &&
			view.contentVerificationState == MADVerifiedResultContentStateVerified) {
			content = @"verified";
		}
	}
	return @{
		@"structure": structure,
		@"rows": rowsRead ? @"read" : @"not-read",
		@"content": content,
	};
}

#if defined(MAD_TEST_HOOKS)
void MADCLIAttachReceiptV3WriterConfiguration(id provider, id document, NSURL *documentURL) {
	if (provider == nil || document == nil || documentURL == nil) return;
	if (![provider respondsToSelector:@selector(receiptV3WriterConfigurationForDocumentAtURL:)]) return;
	MADReceiptV3WriterConfiguration *configuration = nil;
	@try {
		configuration = [(id<MADReceiptV3WriterProviding>)provider receiptV3WriterConfigurationForDocumentAtURL:documentURL];
	} @catch (__unused NSException *exception) {
		configuration = nil;
	}
	if (configuration == nil) return;
	(void)MADReceiptV3WriterAttachTestConfiguration(document, configuration, NULL);
	if ([provider conformsToProtocol:@protocol(MADCLIReceiptV3WriterAttachmentObserving)] &&
		[provider respondsToSelector:@selector(receiptV3WriterDidAttachDocument:)]) {
		[(id<MADCLIReceiptV3WriterAttachmentObserving>)provider receiptV3WriterDidAttachDocument:document];
	}
}
#endif
