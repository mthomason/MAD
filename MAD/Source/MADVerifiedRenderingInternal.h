//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADVerifiedRenderingInternal.h
//  MAD
//
//  Engine-internal interface for R1.0D5 verified rendering
//  (MAD-LAYOUT-DEPENDENCY-V2).  None of these declarations belong in the
//  distributed MAD framework public headers: MADVerifiedResultDelivery.h keeps
//  only the established trusted-caller delivery surface.  Engine sources, the
//  test-only compiled harness and tests import this header directly; a normal
//  external consumer compiling against installed framework headers cannot see
//  the render binding, installation surface, exporter capability or the
//  verified stream-reuse control.
//
//  One-query-per-binding assumption.  A MADVerifiedRenderBinding authorizes
//  rendering of exactly one verified publication entry: the render node's own
//  query entry, identified by `queryIdentifier` ("0" for the report root,
//  otherwise the node's query identifier).  Every row, group-key, formula,
//  aggregate and First/Last value read by a supported render is served from
//  that bound entry's verified table; no supported report element reads a
//  second independent publication entry during rendering (composition joins
//  upstream child data during refresh and materializes the result into the
//  rendering node's own entry, and MAD has no subreport element).  The binding
//  therefore records exactly that one consumed entry identity end to end.  The
//  consumed-entry framing helper below accepts a deterministic array for the
//  V2 identity format, and its unit test exercises synthetic multi-entry
//  arrays; those are digest-framing checks only, not an end-to-end multi-entry
//  render.  A future feature that consumes another entry must extend the
//  binding to verify and bind every consumed entry or refuse the unsupported
//  mix; a binding used with a different render role is refused with
//  `render_dependency_mismatch`.
//
//  Pass authority.  MADReportFormatter records the verified binding of the
//  format pass that produced its cached pages.  Page and cached row-ID
//  requests revalidate that same pass binding: after unbind, rebinding,
//  generation replacement, role change or handle close the request is refused
//  (never paired with restored ordinary rows or another operation's rows)
//  until a new authorized format runs.
//

#ifndef MAD_MADVerifiedRenderingInternal_h
#define MAD_MADVerifiedRenderingInternal_h

#import <Foundation/Foundation.h>
#import <MAD/MADVerifiedResult.h>
#import <MAD/MADVerifiedResultDelivery.h>

NS_ASSUME_NONNULL_BEGIN

@class MADDataResult;
@class MADDocumentRenderDataSource;
@class MADVerifiedRenderBinding;
@class MADReportExportSource;
@class RptqQuery;
@protocol MADDocumentDataProtocol;

/// Canonical consumed-entry dependency digest (`MAD-LAYOUT-CONSUMED-ENTRIES-V1`)
/// used as the framed derived-layout identity input for MAD-LAYOUT-DEPENDENCY-V2.
/// Deterministic ordering independent of the input array order; role/queryIdentifier
/// separation; explicit unbound markers. Never includes raw credentials, parameter
/// values or private context keys. Nil verificationClass is treated as unbound.
/// End-to-end verified render bindings pass the single identity of their bound
/// render entry; arrays with several identities are supported by this framing
/// function for the V2 format and are covered only as digest-only tests.
FOUNDATION_EXPORT NSString *MADLayoutDependencyConsumedEntriesDigestV1(NSString * _Nullable verificationClass,
																	  NSArray<MADVerifiedEntryIdentity *> * _Nullable consumedEntries);

/// Implemented by the engine's verified render result wrapper (private class).
@protocol MADVerifiedRenderResultIdentifying <NSObject>
@property (nonatomic, readonly, strong) MADVerifiedRenderBinding *verifiedRenderBinding;
@end

/// One authorized render operation bound to a single verified publication entry
/// (R1.0D5). Created by a MADVerifiedResultDelivery after a fresh whole-entry
/// ConsumeRows verification; owns the verified table and installs it as the
/// document's render row source until -unbind. Metadata, a generation string or
/// a layout cache hit alone never grants row access. -unbind is idempotent and
/// closes the verified table lease before the owning delivery is closed.
/// The operation binds one entry (see the one-query-per-binding note above).
@interface MADVerifiedRenderBinding : NSObject

@property (nonatomic, readonly, copy) NSString *queryIdentifier;
@property (nonatomic, readonly, copy) NSString *generation;
@property (nonatomic, readonly, copy) NSString *publicationId;
@property (nonatomic, readonly, copy) NSString *metadataSha256;
/// `content-verified` while every consumed entry is content-verified for this
/// operation; otherwise `unbound` (never promoted).
@property (nonatomic, readonly, copy) NSString *verificationClass;
/// Consumed authoritative entries in canonical query-identifier order.  A
/// supported render binding contains exactly the bound render entry identity.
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
