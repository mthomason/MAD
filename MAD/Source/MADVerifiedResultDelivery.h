//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADVerifiedResultDelivery.h
//  MAD
//
//  Shared engine integration for delivering a verified result supplied by a
//  trusted caller (R1.0D3B, extracted for native consumption in R1.0D3D).
//
//  The public executable and the shipping native apps never construct a
//  delivery: there is no command option, environment switch, user default or
//  hidden flag that provisions one.  A trusted engine caller (for example the
//  test-only compiled CLI harness, or a future activation stage) attaches a
//  MADVerifiedResultDelivery with a MADVerifiedResult handle already opened
//  against the requested document and independently supplied evidence.
//  Existing CLI, serve and native handlers then project observations,
//  summaries, rows and reviewed data exports through the same row writers,
//  exporters, staging and error vocabulary; without a delivery every ordinary
//  receipt path is unchanged and v3 receipts remain refused.
//
//  Views separate what an operation establishes now from retained handle state:
//  the pure metadata projection exposes only the validated declared count and
//  never claims an observed count, structure, content verification or
//  consumption permission even when the handle retains an earlier observation.
//

#ifndef MAD_MADVerifiedResultDelivery_h
#define MAD_MADVerifiedResultDelivery_h

#import <Foundation/Foundation.h>
#import <MAD/MADVerifiedResult.h>

NS_ASSUME_NONNULL_BEGIN

@class MADReportExportSource;
@class MADQLParameterDeclaration;
@class RptqQuery;
@protocol MADDocumentDataProtocol;
@class MADVerifiedResultView;
@class MADVerifiedResultDelivery;

/// Trusted-caller interface.  A provider returns an owned delivery when it has
/// a verified result provisioned for `documentURL`, nil with no error when the
/// document is not provisioned (ordinary paths continue), or nil with an error
/// when provisioning exists but verification/evidence selection was refused.
@protocol MADVerifiedResultDeliveryProviding <NSObject>
- (nullable MADVerifiedResultDelivery *)verifiedDeliveryForDocumentAtURL:(NSURL *)documentURL
																	error:(NSError * _Nullable __autoreleasing * _Nullable)error;
@end

/// Immutable projection of one verified result entry for one operation.
@interface MADVerifiedResultView : NSObject

@property (nonatomic, readonly) MADVerifiedResultOperation operation;
@property (nonatomic, readonly, copy) NSString *queryIdentifier;
@property (nonatomic, readonly, copy) NSString *generation;
@property (nonatomic, readonly, copy) NSString *publishedAt;
@property (nonatomic, readonly) BOOL metadataValidated;
/// Declared count from validated receipt metadata.
@property (nonatomic, readonly, copy, nullable) NSNumber *declaredRowCount;
/// Observed SQLite count.  Always nil for the declared-only metadata projection;
/// nil also means unknown/not observed, @0 means observed empty.
@property (nonatomic, readonly, copy, nullable) NSNumber *observedRowCount;
@property (nonatomic, readonly) MADVerifiedResultStructureState structureState;
@property (nonatomic, readonly) MADVerifiedResultContentState contentVerificationState;
@property (nonatomic, readonly) BOOL structurallyAvailable;
@property (nonatomic, readonly) BOOL contentVerified;
@property (nonatomic, readonly) BOOL mayConsumeRows;
@property (nonatomic, readonly, copy, nullable) NSString *rowConsumptionRefusalReason;
@property (nonatomic, readonly, copy, nullable) NSError *failureError;
@property (nonatomic, readonly) BOOL cancelled;
/// YES for the pure metadata projection: no observed count, structure, content
/// or consumption claim is exposed even if the handle retained them.
@property (nonatomic, readonly) BOOL declaredOnly;
/// YES when this observation reused current verified evidence on the handle
/// instead of performing new verification work.
@property (nonatomic, readonly) BOOL reusedCurrentVerification;
/// Exact verification work attributed to this observation call.
@property (nonatomic, readonly) uint64_t mapBytesVerifiedDuringObservation;
@property (nonatomic, readonly) uint64_t rowBytesHashedDuringObservation;
@property (nonatomic, readonly) uint64_t snapshotBytesCopiedDuringObservation;
/// The underlying immutable engine observation (nil only for a synthetic
/// error projection).  Used for operation-boundary revalidation.
@property (nonatomic, readonly, strong, nullable) MADVerifiedResultObservation *rawObservation;
@end

/// One document/session verified-result delivery.  Owns the engine handle and
/// its pins/snapshot until closed; `-closeWithError:` is idempotent.
@interface MADVerifiedResultDelivery : NSObject

/// `handle` must be a live handle whose metadata validated with complete
/// independent evidence.  `documentFingerprint` is the lowercase SHA-256 of the
/// document file the trusted caller provisioned; `parameterDeclarationDigest`
/// and `normalizedParameterValues` are the caller's effective parameter
/// binding (nil/empty for an unparameterized document).
- (nullable instancetype)initWithHandle:(MADVerifiedResult *)handle
							documentURL:(NSURL *)documentURL
					  documentFingerprint:(NSString *)documentFingerprint
			  parameterDeclarationDigest:(nullable NSString *)parameterDeclarationDigest
			 normalizedParameterValues:(nullable NSDictionary<NSString *, id> *)normalizedParameterValues
								  error:(NSError * _Nullable __autoreleasing * _Nullable)error NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;
+ (instancetype)new NS_UNAVAILABLE;

@property (nonatomic, readonly, copy) NSString *documentURLPath;
@property (nonatomic, readonly, copy) NSString *documentFingerprint;
@property (nonatomic, readonly, copy) NSString *publicationId;
/// Publication time from validated receipt metadata (unchanged public meaning).
@property (nonatomic, readonly, copy) NSString *publishedAt;
/// Execution time from validated receipt metadata; the result-age clock.
@property (nonatomic, readonly, copy) NSString *executedAt;
@property (nonatomic, readonly, strong) MADVerifiedResult *handle;
@property (nonatomic, readonly) BOOL isClosed;

/// Canonical receipt query identifier for `query`: "0" for the report root
/// (or nil), otherwise the decimal query identifier.  Shared by every adapter
/// so root/node selection mapping is one decision.
+ (NSString *)queryIdentifierForQuery:(nullable RptqQuery *)query
							 document:(nullable id<MADDocumentDataProtocol>)document;

/// Checks the requested document file identity and parameter binding against
/// the trusted caller's provisioned facts.
- (BOOL)bindToDocumentAtURL:(NSURL *)documentURL
				   document:(id<MADDocumentDataProtocol>)document
	normalizedParameterValues:(nullable NSDictionary<NSString *, id> *)normalizedValues
					  error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Checks one request's resolved parameter values against the trusted binding
/// captured when this delivery was bound.  The caller resolves aliases,
/// declarations, normalization, omitted values and malformed input through the
/// existing parameter resolver first; this method performs no document/source
/// access and refuses mismatch before any summary, row access or export.
- (BOOL)validateNormalizedParameterValues:(nullable NSDictionary<NSString *, id> *)normalizedValues
							 declarations:(NSArray<MADQLParameterDeclaration *> *)declarations
									error:(NSError * _Nullable __autoreleasing * _Nullable)error;

- (BOOL)hasEntryForQueryIdentifier:(NSString *)queryIdentifier;
- (nullable NSString *)generationForQueryIdentifier:(NSString *)queryIdentifier;

/// Validates an explicit reviewed generation request (nil = none requested).
- (BOOL)validateRequestedGeneration:(nullable NSString *)requestedGeneration
				  forQueryIdentifier:(NSString *)queryIdentifier
								error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Pure metadata projection: validates metadata on the handle and reports only
/// the declared count.  Performs no row hashing, snapshot copy, SQLite recount
/// or structure check, and never exposes retained observed counts, content
/// verification or consumption permission from earlier handle operations.
- (MADVerifiedResultView *)metadataViewForQueryIdentifier:(NSString *)queryIdentifier
													   error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Structural observation through verified bytes/connections.  Exposes no rows
/// and never authorizes consumption.
- (MADVerifiedResultView *)structureViewForQueryIdentifier:(NSString *)queryIdentifier
											  freshContent:(BOOL)freshContent
													 error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Row-consumption observation.  Only an approved view (`mayConsumeRows`,
/// `structureState == Valid`, content verified, no failure) authorizes creating
/// a row source; the caller chooses fresh content verification at full-result
/// and export boundaries.
- (MADVerifiedResultView *)consumeViewForQueryIdentifier:(NSString *)queryIdentifier
											freshContent:(BOOL)freshContent
												   error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Cheap operation-boundary revalidation of a view's observation against the
/// live handle and current entry state (no whole-file hash).
- (BOOL)revalidateView:(MADVerifiedResultView *)view
				 error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Creates a verified export source backed by an owner-issued verified table.
/// Requires an approved ConsumeRows view for `queryIdentifier`.  The source's
/// full row stream reuses the fresh verification already performed at this
/// boundary (identity/epoch revalidated without a second whole-file hash).
- (nullable MADReportExportSource *)newExportSourceForQueryIdentifier:(NSString *)queryIdentifier
															 document:(id<MADDocumentDataProtocol>)document
																query:(nullable RptqQuery *)query
														  consumeView:(MADVerifiedResultView *)consumeView
																error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Creates a verified presentation source (columns, types, names and scales)
/// after a successful structure observation.  Intended for metadata/summary
/// output; the source still preserves the D2B fresh full-stream guarantee.
- (nullable MADReportExportSource *)newPresentationSourceForQueryIdentifier:(NSString *)queryIdentifier
																  document:(id<MADDocumentDataProtocol>)document
																	 query:(nullable RptqQuery *)query
															 structureView:(MADVerifiedResultView *)structureView
																	 error:(NSError * _Nullable __autoreleasing * _Nullable)error;

- (BOOL)closeWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;

@end

NS_ASSUME_NONNULL_END

#endif
