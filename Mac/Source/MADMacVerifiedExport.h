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
#import <MAD/MADVerifiedResultDelivery.h>
#import "MADMacDocument.h"

NS_ASSUME_NONNULL_BEGIN

@class RptqQuery, MADDataResult, MADReportExportCancellation;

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

/// Fresh content verification for `query` on a background queue; returns the
/// approved consume view to the main thread through `completion`.
- (void)verifyVerifiedQuery:(nullable RptqQuery *)query
				 completion:(void (^)(MADVerifiedResultView * _Nullable view, NSError * _Nullable error))completion;

/// Exports using a previously approved consume view (fresh verification has
/// already completed) with staged output and final revalidation.
- (BOOL)exportVerifiedQuery:(nullable RptqQuery *)query
					 format:(NSString *)format
					  toURL:(NSURL *)url
					options:(MADReportExportOptions)options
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
