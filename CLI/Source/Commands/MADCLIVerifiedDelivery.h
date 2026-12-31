//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIVerifiedDelivery.h
//  mad
//
//  CLI and `serve` presentation for the shared verified-result delivery
//  handoff (R1.0D3B, shared engine extraction in R1.0D3D).  The binding,
//  observation, revalidation and export-source decisions live in
//  <MAD/MADVerifiedResultDelivery.h>; this header keeps the CLI error and
//  verification-object mapping and the trusted-caller provider protocol.
//

#ifndef MAD_MADCLIVerifiedDelivery_h
#define MAD_MADCLIVerifiedDelivery_h

#import <Foundation/Foundation.h>
#import <MAD/MADVerifiedResultDelivery.h>

NS_ASSUME_NONNULL_BEGIN

/// Trusted-caller interface shared with the CLI/serve provider wiring.
@protocol MADCLIVerifiedDeliveryProviding <MADVerifiedResultDeliveryProviding>
@end

/// Safe, category-derived message for a verified-result failure.  Never
/// includes paths, credentials, parameter values or row data.
FOUNDATION_EXPORT NSString *MADCLIVerifiedSafeMessage(NSError * _Nullable error);
/// Human-readable safe detail: delivery/CLI errors keep their safe message;
/// engine errors use the category mapping above.
FOUNDATION_EXPORT NSString *MADCLIVerifiedDetailText(NSError * _Nullable error);
FOUNDATION_EXPORT BOOL MADCLIVerifiedErrorIsCancellation(NSError * _Nullable error);
/// YES for a non-cancellation verified-result integrity/identity/context failure
/// (verified error code or category/reason token in the error chain). Used by
/// rendered verified exports to preserve E_GENERATION for integrity failures
/// while ordinary render/output errors keep their existing code.
FOUNDATION_EXPORT BOOL MADCLIVerifiedErrorIsIntegrityFailure(NSError * _Nullable error);
/// Wraps a verified-result failure in the CLI error contract:
/// cancellation becomes E_CANCELLED, other verification/structure/binding
/// failures become E_GENERATION (exit 4).
FOUNDATION_EXPORT NSError *MADCLIVerifiedDeliveryError(NSError * _Nullable underlying, NSString * _Nullable phase);
/// Maps a verified view to the existing verification triad.  `structure` is
/// "verified" only for a current valid structure; `content` is "verified" only
/// when the observation exposes a current verified content epoch, otherwise
/// "not-checked" (the existing legacy label).  Never emits a new public field.
FOUNDATION_EXPORT NSDictionary<NSString *, NSString *> *MADCLIVerificationObjectForView(MADVerifiedResultView * _Nullable view, BOOL rowsRead);
FOUNDATION_EXPORT NSString *MADCLIVerificationStructureTokenForError(NSError * _Nullable error);

/// Test/entry-point dispatcher: runs one CLI invocation with an optional
/// trusted verified-delivery provider.  `MADCLIMain` is exactly this with a nil
/// provider.  Not exposed through any CLI option or environment variable.
FOUNDATION_EXPORT int MADCLIMainWithVerifiedDeliveryProvider(NSArray<NSString *> *arguments,
															 id<MADCLIVerifiedDeliveryProviding> _Nullable provider);

#if defined(MAD_TEST_HOOKS)
/// Test-only observer notified when a trusted provider attached the internal
/// receipt-v3 writer configuration to a document.  Used by the compiled test
/// harness to inspect the live execution state after publication.
@protocol MADCLIReceiptV3WriterAttachmentObserving <NSObject>
- (void)receiptV3WriterDidAttachDocument:(id _Nonnull)document;
@end

/// Test-only: if `provider` also supplies an internal receipt-v3 writer
/// configuration for `documentURL`, attach it to the opened engine document so
/// the real refresh/session/promotion entry points use the internal writer.
/// Ordinary CLI main passes a nil provider; this is never reachable through a
/// command option, environment variable or preference.
FOUNDATION_EXPORT void MADCLIAttachReceiptV3WriterConfiguration(id _Nullable provider,
																  id _Nullable document,
																  NSURL * _Nullable documentURL);
#endif

NS_ASSUME_NONNULL_END

#endif
