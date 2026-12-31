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
#import <MAD/MADDocumentDataProtocol.h>

NS_ASSUME_NONNULL_BEGIN

@class MADReportExportSource;
@class MADQLParameterDeclaration;
@class RptqQuery;
@protocol MADDocumentDataProtocol;
@class MADDataResult;
@class MADDocumentRenderDataSource;
@class MADVerifiedResultView;
@class MADVerifiedResultDelivery;
@class MADVerifiedRenderBinding;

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

#pragma mark - Verified rendering (R1.0D5, MAD-LAYOUT-DEPENDENCY-V2)

/// Canonical consumed-entry dependency digest (`MAD-LAYOUT-CONSUMED-ENTRIES-V1`)
/// used as the framed derived-layout identity input for MAD-LAYOUT-DEPENDENCY-V2.
/// Deterministic ordering independent of the input array order; role/queryIdentifier
/// separation; explicit unbound markers. Never includes raw credentials, parameter
/// values or private context keys. Nil verificationClass is treated as unbound.
FOUNDATION_EXPORT NSString *MADLayoutDependencyConsumedEntriesDigestV1(NSString * _Nullable verificationClass,
																	  NSArray<MADVerifiedEntryIdentity *> * _Nullable consumedEntries);

/// Implemented by the engine's verified render result wrapper (private class).
@protocol MADVerifiedRenderResultIdentifying <NSObject>
@property (nonatomic, readonly, strong) MADVerifiedRenderBinding *verifiedRenderBinding;
@end

/// One authorized render operation bound to a verified publication entry
/// (R1.0D5). Created by a MADVerifiedResultDelivery after a fresh whole-entry
/// ConsumeRows verification; owns the verified table and installs it as the
/// document's render row source until -unbind. Metadata, a generation string or
/// a layout cache hit alone never grants row access. -unbind is idempotent and
/// closes the verified table lease before the owning delivery is closed.
@interface MADVerifiedRenderBinding : NSObject

@property (nonatomic, readonly, copy) NSString *queryIdentifier;
@property (nonatomic, readonly, copy) NSString *generation;
@property (nonatomic, readonly, copy) NSString *publicationId;
@property (nonatomic, readonly, copy) NSString *metadataSha256;
/// `content-verified` while every consumed entry is content-verified for this
/// operation; otherwise `unbound` (never promoted).
@property (nonatomic, readonly, copy) NSString *verificationClass;
/// Consumed authoritative entries in canonical query-identifier order.
@property (nonatomic, readonly, copy) NSArray<MADVerifiedEntryIdentity *> *consumedEntryIdentities;
/// Approved ConsumeRows observation retained for operation-boundary revalidation.
@property (nonatomic, readonly, strong) MADVerifiedResultView *consumeView;
@property (nonatomic, readonly) BOOL isActive;
@property (nonatomic, readonly, copy, nullable) NSError *failureError;

/// Cheap lifetime check for repeated per-page boundaries: verifies the binding,
/// delivery, handle and lease are still live without re-hashing result rows.
- (BOOL)checkOperationalWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (BOOL)revalidateWithError:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Creates a verified export source for rows from this operation's verified
/// entry. Requires an active binding and the approved consume view.
- (nullable MADReportExportSource *)newExportSourceWithDocument:(id<MADDocumentDataProtocol>)document
														  query:(nullable RptqQuery *)query
														  error:(NSError * _Nullable __autoreleasing * _Nullable)error;

/// Restores the document's prior render state and closes the verified table
/// lease. Safe to call more than once; no-op after the first call.
- (void)unbind;
@end

/// Optional inspection/control surface implemented by MADDocumentRenderDataSource
/// and forwarded by MADocument/MADHeadlessDocument (engine-internal; not part of
/// the public render protocols).
@protocol MADVerifiedRenderHostInspection <NSObject>
@optional
- (nullable MADVerifiedRenderBinding *)verifiedRenderBinding;
- (nullable NSError *)verifiedRenderFailure;
- (void)noteVerifiedRenderFailure:(NSError *)error;
- (nullable MADDocumentRenderDataSource *)renderDataSource;
@end

/// Returns `object`'s active verified render binding, if any (a document or its
/// render data source). Never grants access; ordinary rendering returns nil.
FOUNDATION_EXPORT MADVerifiedRenderBinding * _Nullable MADVerifiedRenderBindingForObject(id _Nullable object);

/// Internal exporter capability (R1.0D5): rendered layout formats implement
/// +supportsVerifiedRendering and consume the document's active verified render
/// binding. This is separate from the data-export +supportsVerifiedDataExport
/// contract in MADReportExporting.h (unchanged).
@protocol MADVerifiedRenderingExporter <NSObject>
+ (BOOL)supportsVerifiedRendering;
@end

FOUNDATION_EXPORT BOOL MADVerifiedRenderingSupportsExporterClass(Class _Nullable exporterClass);

@interface MADVerifiedResultDelivery (VerifiedRendering)

/// Performs a fresh whole-entry ConsumeRows verification for the requested
/// entry, validates the verified table against the document declaration and
/// installs a verified render result on the document's render data source.
/// Returns nil with an actionable error on refusal/cancellation; never falls
/// back to an ordinary, session or unbound result. The returned binding must be
/// unbound before this delivery is closed.
- (nullable MADVerifiedRenderBinding *)newRenderBindingForQueryIdentifier:(NSString *)queryIdentifier
																 document:(id<MADDocumentDataProtocol>)document
																	query:(nullable RptqQuery *)query
																	error:(NSError * _Nullable __autoreleasing * _Nullable)error;

@end

/// Engine-internal installation surface implemented by MADDocumentRenderDataSource.
@protocol MADVerifiedRenderInstalling <NSObject>
- (BOOL)installVerifiedRenderResult:(MADDataResult *)result
							binding:(MADVerifiedRenderBinding *)binding
							  error:(NSError * _Nullable __autoreleasing * _Nullable)error;
- (void)uninstallVerifiedRenderResultForBinding:(MADVerifiedRenderBinding *)binding;
@end

NS_ASSUME_NONNULL_END

#endif
