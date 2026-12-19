//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADocumentResult.h
//  MAD
//
//  The UIKit document's result-integrity surface.  The decisions themselves
//  (receipt read/write, generation verification, pinning and publication) are
//  MADDocumentExecution's and are shared with the headless engine; this is the
//  adapter API the app uses to prepare a refresh and to verify the result before
//  printing or exporting it.
//

#ifndef MAD_MADocumentResult_h
#define MAD_MADocumentResult_h

#import <Foundation/Foundation.h>
#import <MAD/MADDocumentExecution.h>

@class MADocument, MADDataResult;

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString * const MADocumentErrorDomain;

typedef NS_ENUM(NSInteger, MADocumentErrorCode) {
	MADocumentErrorResultMissing = 1,
	MADocumentErrorResultNotVerified,
	MADocumentErrorSourceChanged,
	MADocumentErrorResultStale,
	MADocumentErrorSaveDuringRefresh,
	MADocumentErrorSaveDestinationUnavailable,
	MADocumentErrorRefreshPreparationFailed,
	MADocumentErrorResultIncomplete,
};

@interface MADocument (MADocumentResult)

/// The outcome of the last offline publication read (not the live refresh).
@property (readonly, nonatomic) MADDocumentPublicationLoadState publicationLoadState;
@property (readonly, nonatomic, strong, nullable) NSError *publicationLoadError;

/// YES when the installed result has been verified against its generation
/// receipt for the current query definition and on-disk document bytes.
@property (readonly, nonatomic) BOOL resultVerified;

/// YES when the installed result still matches the current query definition; a
/// layout or style edit does not make it stale for these rows.  Parameter-only
/// binding changes are included: a result acquired under one binding is never
/// considered current for another.
@property (readonly, nonatomic) BOOL isCurrentResultStaleForQueryChange;

/// YES when the installed rows lack a column required by the current layout or
/// query projection (a newly placed label for a field that was not materialized,
/// or an unbound/invalid field binding).  SQL NULL, empty strings, zero and empty
/// sections are not missing fields.
- (BOOL)isCurrentResultIncompleteForCurrentLayout;

/// YES when the installed result can be shown as a clearly labelled design
/// preview: either it is current for the query, or the only definition changes
/// leave the row-producing semantics (source, SQL, joins, filters, grouping,
/// sort, parameters) identical so the prior rows still describe the same rows.
- (BOOL)canDesignPreviewCurrentResult;

/// YES while rendering a design preview of a prior result whose row semantics
/// are proven unchanged but which is either stale for a changed query or missing
/// fields required by the current layout.  Missing fields render as explicit
/// placeholders; verification and export still refuse the incomplete/stale result.
- (BOOL)isDesignPreviewMode;

/// The verified publication timestamp for a result: telemetry sidecar first,
/// then the generation receipt, so an offline reopen keeps the refresh time.
- (nullable NSDate *)publishedAtForResult:(nullable MADDataResult *)result;

/// Prepares the document for the coming refresh: refuses a clean saved report
/// that changed on disk, chooses the durable namespace for a clean saved report
/// and an unpublished session cache for unsaved work, and records the identity
/// the publication commit must preserve.  Called by the refresh chain before
/// staging; idempotent for a single refresh.
- (BOOL)prepareForRefreshWithError:(NSError * _Nullable * _Nullable)error;

/// Verifies that the installed result can be printed or exported in full:
/// a result exists, the query definition it was materialized for is unchanged,
/// and its generation files and receipt still verify.  Session-only results are
/// accepted while their files are intact; a changed query or damaged generation
/// is refused before any destination is touched.
- (BOOL)verifyCurrentResultForExportWithError:(NSError * _Nullable * _Nullable)error;

@end

NS_ASSUME_NONNULL_END

#endif
