//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

#ifndef MAD_MADCLIPublication_h
#define MAD_MADCLIPublication_h

#import <Foundation/Foundation.h>
#import <MAD/MADDocumentDataProtocol.h>

NS_ASSUME_NONNULL_BEGIN

/// The generation whose receipt failed after the engine had written it.  The
/// error's userInfo states whether the previous publication was restored.
FOUNDATION_EXPORT NSString * const MADCLIPublicationCommittedGenerationErrorKey;
FOUNDATION_EXPORT NSString * const MADCLIPublicationPreviousGenerationErrorKey;
FOUNDATION_EXPORT NSString * const MADCLIPublicationRollbackFailedErrorKey;

/// Runs a refresh as one publication transaction:
///
/// 1. takes the document's publication lock;
/// 2. snapshots the stable column map and receipt;
/// 3. runs `refreshBlock` (the engine stages rows and only commits on success);
/// 4. writes and verifies the generation receipt;
/// 5. if the receipt cannot be committed, restores the previous stable map and
///    receipt and removes the uncommitted generation files.
///
/// A YES answer therefore means the receipt and the rows it names are both
/// present and consistent.  A NO answer preserves the previous publication when
/// rollback succeeds; if rollback itself fails, the error carries the committed
/// generation and the rollback failure.
/// Refuses an export destination that is the input document, a hard link to it,
/// or a path whose parent cannot accept a file.  This runs before a live refresh
/// so a destination failure cannot leave a newly committed generation behind.
FOUNDATION_EXPORT BOOL MADCLIPreflightExportDestination(NSURL * _Nullable outURL,
														NSURL * _Nullable documentURL,
														NSError * _Nullable * _Nullable error);

FOUNDATION_EXPORT BOOL MADCLIRefreshWithReceipt(id<MADDocumentDataProtocol> document,
											   BOOL (^refreshBlock)(NSError * _Nullable * _Nullable error),
											   NSError * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END

#endif
