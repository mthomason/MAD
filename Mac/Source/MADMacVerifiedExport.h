//
//  MADMacVerifiedExport.h
//  MAD Designer (macOS)
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Internal macOS seam for engine-owned verified-result export (R1.0D3D).
//  Not a framework or public app API.  The shipping application never attaches
//  a provider; a test may inject one through the provider-aware initializer or
//  the provider property to supply a trusted MADVerifiedResultDelivery opened
//  from independently supplied evidence.  When no provider is attached every
//  ordinary v1/v2/legacy export path is unchanged.
//

#ifndef MAD_MacVerifiedExport_h
#define MAD_MacVerifiedExport_h

#import <Foundation/Foundation.h>
#import <MAD/MADExecutionDefinition.h>
#import <MAD/MADPaperType.h>
#import <MAD/MADVerifiedResultDelivery.h>
#import "MADMacDocument.h"

NS_ASSUME_NONNULL_BEGIN

@class RptqQuery, MADDataResult, MADReportExportCancellation, MADMacReviewedExport;

/// Stable refusal-stage token in a reviewed export error's userInfo.  Values are
/// internal diagnostic identifiers (never credentials or parameter values).
FOUNDATION_EXPORT NSString * const MADMacReviewedExportReasonErrorKey;

/// What the reviewing user actually selected when the export panel opened.
/// Verified-only review is represented here without manufacturing an ordinary
/// MADDataResult: SelectionKindVerified carries the delivery/handle owner,
/// publication and generation identity captured at panel open.
typedef NS_ENUM(NSInteger, MADMacReviewedExportSelectionKind) {
	MADMacReviewedExportSelectionKindOrdinary = 0,
	MADMacReviewedExportSelectionKindVerified = 1,
};

/// Immutable-in-use capture of the reviewed result identity taken when the
/// export panel opens (same production capture code for the app and tests).
/// Weak document/viewer/delivery/handle/provider references express owner
/// lifetime: releasing or replacing any of them invalidates the review.
@interface MADMacReviewedExport : NSObject

@property (nonatomic, readonly, weak, nullable) id owner;
@property (nonatomic, readonly, weak, nullable) MADMacDocument *document;
@property (nonatomic, readonly, strong, nullable) MADHeadlessDocument *headlessDocument;
@property (nonatomic, readonly, strong, nullable) RptqQuery *query;
@property (nonatomic, readonly, copy) NSString *queryIdentifier;
@property (nonatomic, readonly) MADMacReviewedExportSelectionKind selectionKind;
@property (nonatomic, readonly, strong, nullable) MADDataResult *ordinaryResult;
@property (nonatomic, readonly, copy, nullable) NSString *ordinaryResultIdentifier;
@property (nonatomic, readonly, weak, nullable) MADVerifiedResultDelivery *verifiedDelivery;
@property (nonatomic, readonly, weak, nullable) MADVerifiedResult *verifiedHandle;
@property (nonatomic, readonly, copy, nullable) NSString *verifiedPublicationId;
@property (nonatomic, readonly, copy, nullable) NSString *verifiedGeneration;
@property (nonatomic, readonly, copy, nullable) NSString *verifiedDocumentFingerprint;
@property (nonatomic, readonly, copy, nullable) NSString *sourceDigest;
@property (nonatomic, readonly, strong, nullable) MADExecutionSourceContextSnapshot *verifiedSourceContext;
@property (nonatomic, readonly, weak, nullable) RptqStoreContext *storeContext;
@property (nonatomic, readonly, copy, nullable) NSDictionary<NSString *, id> *parameterValues;
@property (nonatomic, readonly, copy, nullable) NSString *documentPath;
@property (nonatomic, readonly, copy, nullable) NSString *cacheDirectoryPath;
@property (nonatomic, readonly) NSUInteger cacheNamespaceHash;
@property (nonatomic, readonly) NSUInteger definitionRevision;
@property (nonatomic, readonly) NSUInteger queryChangeRevision;
@property (nonatomic, readonly) MTPaperType paperType;
@property (nonatomic, readonly, weak, nullable) id<MADVerifiedResultDeliveryProviding> verifiedProvider;

@end

@interface MADMacDocument (MADMacVerifiedExport)

/// Source of a trusted verified-result delivery for this document's URL.  A
/// provider returning nil with no error means the document is not provisioned
/// and ordinary paths continue; nil with an error refuses verified delivery.
- (void)setVerifiedDeliveryProvider:(nullable id<MADVerifiedResultDeliveryProviding>)provider;
- (nullable id<MADVerifiedResultDeliveryProviding>)verifiedDeliveryProvider;

/// Queries the provider once per session (or returns the retained refusal).
/// YES means no verified-refusal state exists (either ordinary, not
/// provisioned, or a live verified delivery is bound); NO fills `error`.
- (BOOL)resolveVerifiedDeliveryIfProvisionedWithError:(NSError * _Nullable __autoreleasing *)error;

/// YES when this document is in verified-delivery mode: a delivery was bound
/// or a provisioned verified result was refused/retired.  Such a document
/// never silently falls back to an ordinary result lookup for export.
- (BOOL)isVerifiedDeliveryProvisioned;
- (nullable MADVerifiedResultDelivery *)verifiedDelivery;

/// Verified-aware reviewed-result identity check used by the export panel
/// completion and readiness check.
- (BOOL)isReviewedResult:(nullable MADDataResult *)reviewedResult
		 currentForQuery:(nullable RptqQuery *)query
				   error:(NSError * _Nullable __autoreleasing *)error;

/// Synchronous verified export through the production exporter and writer:
/// fresh consume observation, engine-owned verified export source, staged and
/// atomic file delivery, and operation-boundary revalidation before replacement.
- (BOOL)exportVerifiedQuery:(nullable RptqQuery *)query
					 format:(NSString *)format
					  toURL:(NSURL *)url
					options:(MADReportExportOptions)options
			   cancellation:(nullable MADReportExportCancellation *)cancellation
					  error:(NSError * _Nullable __autoreleasing *)error;

/// Exports using a previously approved consume view (fresh verification has
/// already completed) with staged output and final revalidation.
- (BOOL)exportVerifiedQuery:(nullable RptqQuery *)query
					 format:(NSString *)format
					  toURL:(NSURL *)url
					options:(MADReportExportOptions)options
				consumeView:(MADVerifiedResultView *)consumeView
			   cancellation:(nullable MADReportExportCancellation *)cancellation
					  error:(NSError * _Nullable __autoreleasing *)error;

/// Deliberately selects a verified result as the result under review for a
/// query and owner.  This is the only operation that establishes verified
/// review selection: attaching a provider, resolving a delivery or requesting
/// export never selects a verified result.  The method resolves the current
/// verified delivery once, verifies the requested publication/generation entry
/// through the shared engine (`metadataViewForQueryIdentifier:error:`),
/// and binds the live owner, query, delivery/handle, provider, publication and
/// generation.  Replaces any earlier selection.
- (BOOL)selectVerifiedResultForReviewForQuery:(nullable RptqQuery *)query
                                         owner:(nullable id)owner
                                 publicationId:(nullable NSString *)publicationId
                                    generation:(nullable NSString *)generation
                                         error:(NSError * _Nullable __autoreleasing *)error;

/// Captures the reviewed result identity at panel open.  Resolves verified
/// delivery provisioning once (never at acceptance on behalf of the review) and
/// uses the single authoritative selection decision: an explicit verified
/// selection when one exists, otherwise an ordinary result only when no
/// verified delivery is provisioned; a provisioned verified result with no
/// deliberate selection refuses (`reviewed_selection_missing`).  Captures the
/// actual selection kind and its identity (ordinary result or verified
/// delivery/handle/publication/generation), namespace, effective parameters,
/// store/source context, owner lifetime and paper type, and validates that the
/// captured identity is currently exportable.
- (nullable MADMacReviewedExport *)captureReviewedExportForQuery:(nullable RptqQuery *)query
                                                           owner:(nullable id)owner
                                                       paperType:(MTPaperType)paperType
                                                           error:(NSError * _Nullable __autoreleasing *)error;

/// Synchronous verified export for a captured verified review (fresh consume
/// view on the calling thread, then the same review-bound staged export).  Used
/// by the historical synchronous completion entry point; the save panel uses
/// the asynchronous verification path.
- (BOOL)exportVerifiedReviewSynchronously:(nullable MADMacReviewedExport *)review
                                   format:(NSString *)format
                                    toURL:(NSURL *)url
                                    error:(NSError * _Nullable __autoreleasing *)error;

/// Test/legacy explicit snapshot used by the historical explicit-argument
/// completion entry points.  Captures the current document state while keeping
/// the caller-supplied query, result and paper values the review claims.  A nil
/// ordinary result requires an explicit verified selection; it is never
/// inferred from provider/delivery availability.  Not used by the production
/// save panel.
- (nullable MADMacReviewedExport *)legacyReviewedExportForQuery:(nullable RptqQuery *)query
                                                            owner:(nullable id)owner
                                                   ordinaryResult:(nullable MADDataResult *)ordinaryResult
                                                        paperType:(MTPaperType)paperType
                                                            error:(NSError * _Nullable __autoreleasing *)error;

/// Full agreement check for a captured review: document/owner/namespace,
/// selection kind, query/context revisions, effective parameters, document
/// bytes, ordinary result or verified delivery/handle/publication/generation
/// and D3C source-context compatibility.  Performs no provider resolution,
/// credential lookup, row access or destination work.  Used at acceptance, on
/// return from async verification and immediately before replacement.
- (nullable NSError *)refusalForReviewedExport:(nullable MADMacReviewedExport *)review
                                         owner:(nullable id)owner;

/// Fresh verified-result content verification for a captured verified review on
/// a background queue.  Pushes `cancellation` as the thread's operation-scoped
/// token so cancelling stops the bounded scan without invalidating the handle.
/// The completion is delivered on the main thread and reports cancellation or
/// any verification refusal.
- (void)verifyReviewedQueryForExport:(nullable MADMacReviewedExport *)review
                        cancellation:(nullable MADReportExportCancellation *)cancellation
                          completion:(void (^)(MADVerifiedResultView * _Nullable view, NSError * _Nullable error))completion;

/// Verified export for a captured verified review: revalidates the capture and
/// its generation, binds, stages through the production exporter/writer,
/// revalidates the capture, delivery, view, source context and cancellation
/// immediately before atomic replacement, and cleans staging/connections on
/// every failure.  No ordinary fallback exists.
- (BOOL)exportVerifiedQueryForReview:(nullable MADMacReviewedExport *)review
                              format:(NSString *)format
                               toURL:(NSURL *)url
                         consumeView:(MADVerifiedResultView *)consumeView
                        cancellation:(nullable MADReportExportCancellation *)cancellation
                               error:(NSError * _Nullable __autoreleasing *)error;

/// Provider-aware opening used only by tests to inject a trusted provider
/// before the document reads its cache.  The ordinary AppKit initializer
/// passes nil and is unchanged.
- (nullable instancetype)initWithContentsOfURL:(NSURL *)url
										ofType:(nullable NSString *)typeName
				  verifiedDeliveryProvider:(nullable id<MADVerifiedResultDeliveryProviding>)provider
										 error:(NSError * _Nullable __autoreleasing *)error;

@end

NS_ASSUME_NONNULL_END

#endif
