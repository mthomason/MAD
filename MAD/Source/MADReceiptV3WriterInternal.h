//
//  MADReceiptV3WriterInternal.h
//  MAD
//
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//
//  Framework-private declarations shared by the receipt-v3 writer and the
//  document execution integration.  Not a public header.
//

#ifndef MAD_MADReceiptV3WriterInternal_h
#define MAD_MADReceiptV3WriterInternal_h

#if defined(MAD_TEST_HOOKS)

#import <Foundation/Foundation.h>
#import "MADReceiptV3Writer.h"
#import "MADDocumentExecution.h"

FOUNDATION_EXPORT NSString * _Nonnull MADReceiptV3WriterCanonicalUUID(void);

NS_ASSUME_NONNULL_BEGIN

@class MADDataResult;
@class MADDocumentExecution;
@class MADExecutionProvenance;
@class MADRefreshTelemetry;
@protocol MADDocumentDataProtocol;

/// Test-only attachment stored on the document execution.  Implemented in
/// MADDocumentExecution.m; declared here for the writer module.
@interface MADDocumentExecution (MADReceiptV3WriterTestState)
@property (nonatomic, strong, nullable) MADReceiptV3WriterConfiguration *receiptV3TestConfiguration;
- (void)storeCapturedReceiptV3Execution:(MADReceiptV3CapturedExecution *)capture
					  forRootGeneration:(NSString *)rootGeneration;
- (nullable MADReceiptV3CapturedExecution *)capturedReceiptV3ExecutionForRootGeneration:(NSString *)rootGeneration;
- (void)forgetCapturedReceiptV3ExecutionForRootGeneration:(NSString *)rootGeneration;
- (void)clearCapturedReceiptV3Executions;
@end

/// Captures the execution snapshot for a produced result.  `documentURL` is
/// the document's file URL (nil is recorded as unavailable evidence).
/// `requireComplete` refuses an incomplete snapshot with an error; otherwise
/// the snapshot is returned with its recorded completeness (promotion later
/// refuses incomplete provenance).  Returns nil only when engine snapshot
/// capture itself fails or the identity provider refuses.
FOUNDATION_EXPORT MADReceiptV3CapturedExecution * _Nullable
	MADReceiptV3WriterCaptureExecutionForDocument(id<MADDocumentDataProtocol> document,
												   NSURL * _Nullable documentURL,
												   NSURL *cacheDirectory,
												   MADDataResult *rootResult,
												   NSDictionary<NSNumber *, MADDataResult *> * _Nullable nodeResults,
												   MADReceiptV3WriterConfiguration *configuration,
												   BOOL requireComplete,
												   NSError * _Nullable __autoreleasing * _Nullable error);

/// Publishes already-staged root and node results through the receipt-v3
/// writer with captured `provenance`.  The caller has checked supersession,
/// holds the document publication gate and pins, and performs in-memory
/// installation from the returned result.  For an ordinary refresh the caller
/// owns the active staging registrations for every entry until publication
/// succeeds or the caller discards the staging; the writer validates those
/// leases under the publication lock and never releases caller-owned leases
/// itself.  Promotion creates and releases its own target-cache leases.
/// `resultOut` is populated for a confirmed, failed (before commit), or
/// unconfirmed outcome.
FOUNDATION_EXPORT BOOL MADReceiptV3WriterPublishStagedResult(id<MADDocumentDataProtocol> document,
															   NSURL *cacheDirectory,
															   NSURL *stableMapURL,
															   MADDataResult *rootResult,
															   NSDictionary<NSNumber *, MADDataResult *> * _Nullable nodeResults,
															   MADExecutionProvenance *provenance,
															   MADRefreshTelemetry * _Nullable telemetry,
															   MADReceiptV3WriterConfiguration *configuration,
															   MADPublicationCommitValidationBlock _Nullable validateCommit,
															   MADReceiptV3WriterResult * _Nullable * _Nullable resultOut,
															   NSError * _Nullable __autoreleasing * _Nullable error);

/// YES when `document` has a shared execution carrying a test configuration.
FOUNDATION_EXPORT MADDocumentExecution * _Nullable MADReceiptV3WriterExecutionForDocument(id document);

#if defined(MAD_TEST_HOOKS)
/// Test-only barrier invoked before recovery acquires the publication lock.
FOUNDATION_EXPORT void MADReceiptV3WriterSetRecoveryInterlock(void (^ _Nullable block)(NSString *stage, NSUInteger attempt));

/// Test-only inspection of in-process staging registrations and protected
/// generations.  Compiled only in explicit MAD_TEST_HOOKS builds; never a
/// shipping symbol or public header contract.
FOUNDATION_EXPORT NSDictionary<NSString *, NSNumber *> *MADPublicationActiveStageRegistrationsForTesting(void);
FOUNDATION_EXPORT NSArray<NSString *> *MADPublicationProtectedGenerationsForTesting(void);
#endif

NS_ASSUME_NONNULL_END

#endif /* defined(MAD_TEST_HOOKS) */

#endif
