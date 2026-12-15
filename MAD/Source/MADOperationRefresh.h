//
//  MADOperationRefresh.h
//  MAD Designer
//
//  Created by Michael Thomason on 3/15/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#ifndef Reports_MADRefreshOperation_h
#define Reports_MADRefreshOperation_h

#import <MADFoundation/MADOperation.h>

#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADRefreshTelemetry.h>

@class MADCredential, MADDataResult;

/// The refresh operations' error domain.
extern NSString * const MADOperationRefreshErrorDomain;

typedef NS_ENUM(NSInteger, MADOperationRefreshErrorCode) {
	MADOperationRefreshErrorCache = 2,
	MADOperationRefreshErrorMissingCredentials = 3,
	MADOperationRefreshErrorExecute = 4,
	MADOperationRefreshErrorNoPendingResult = 5,
	/// Cancellation took effect before the publication commitment point.
	MADOperationRefreshErrorCancelled = 6,
	/// A newer refresh superseded the staged result or state needed to publish.
	MADOperationRefreshErrorStale = 7,
};

/// The source whose leaf query needed (or rejected) credentials.  Present in the
/// error a composed refresh finishes with, so a caller can prompt for that source
/// instead of guessing which one failed.
extern NSString * const MADOperationRefreshSourceNameKey;

/// The failing source's `MADDatabaseConnection.connectionString`, the same key
/// `MADOperationRefreshComposed.credentialsByConnectionString` is keyed by.
extern NSString * const MADOperationRefreshSourceConnectionStringKey;

/// The failing source's `RptqQuery.identifier`, so a caller that can prompt for one
/// source (the WPF app and the `mad serve` client) names it without matching the
/// connection string back to a query.
extern NSString * const MADOperationRefreshSourceQueryIdentifierKey;

@interface MADOperationRefresh : MADOperation

	- (instancetype)initWithDocument:(id <MADDocumentDataProtocol>)document;

	/// YES when the document carries an explicit composition root and must refresh
	/// through MADOperationRefreshComposed rather than the ordinary single-query
	/// chain.  The CLI and the native application both use this to pick the
	/// coordinator, so the decision lives in one place.
	+ (BOOL)documentUsesComposedRefresh:(id <MADDocumentDataProtocol>)document;

	/// YES when a cancel request took effect before the publication commitment
	/// point (the operation is cancelled and no new generation was published).
	@property (nonatomic, readonly) BOOL cancelledBeforeCommit;
	/// YES when a cancel request arrived at or after the commitment point and was
	/// ignored: the publication's success or failure is reported as its own outcome.
	@property (nonatomic, readonly) BOOL lateCancellationIgnored;
	/// Cleanup failures observed while discarding owned staging.  Any such error is
	/// also appended after the primary outcome in `errors`; it never hides the
	/// primary error or cancels a committed publication.
	@property (nonatomic, readonly, copy) NSArray<NSError *> *cleanupErrors;
	/// Telemetry attached to the generation this operation published, when it
	/// published one.
	@property (nonatomic, readonly, strong, nullable) MADRefreshTelemetry *publishedTelemetry;
	/// The staged result this operation is publishing.  Exposed for tests and
	/// diagnostics; nil before staging and after publication.
	@property (nonatomic, readonly, strong, nullable) MADDataResult *stagedResult;

@end

/// The refresh a composed document runs: resolves the explicit root, validates its
/// dependencies, walks the whole graph topologically (children before parents, root
/// last, each node once), compiles every composing node as a general query against
/// its attached children, and publishes the completed root for normal consumers.
/// The ordinary document path is MADOperationRefresh; a caller selects this one when
/// the document has an explicit root query.
@interface MADOperationRefreshComposed : MADOperation

	- (instancetype)initWithDocument:(id <MADDocumentDataProtocol>)document;

	/// The names of the nodes in the order they executed — children before parents,
	/// root last, each once.  Populated after a refresh succeeds or fails partway; a
	/// diagnostic of the walk, and what the tests assert the order and once-only
	/// invariants against.
	@property (nonatomic, readonly, copy) NSArray<NSString *> *executedNodeNames;

	/// Credentials for each leaf source, keyed by its connection string.  A source
	/// not named here falls back to `credentialsByQueryIdentifier`, then to the
	/// credential a dependency supplied, so a single-credential caller (the
	/// pre-composition path) keeps working.
	@property (nonatomic, copy) NSDictionary<NSString *, MADCredential *> *credentialsByConnectionString;

	/// Credentials keyed by `RptqQuery.identifier`.  Preferred over the
	/// connection-string map, so two sources that share one connection string can
	/// still hold different credentials.  Both maps are optional; the leaf refresh
	/// consults the query id first, then the connection string, then the single
	/// dependency credential.
	@property (nonatomic, copy) NSDictionary<NSNumber *, MADCredential *> *credentialsByQueryIdentifier;

	/// The credential this operation would give one source: the query-id entry first,
	/// then the connection-string entry, then `fallbackCredential`.  Public so the
	/// serve adapter and the tests can pin the precedence.
	- (nullable MADCredential *)credentialForQueryIdentifier:(int64_t)queryIdentifier
											connectionString:(nullable NSString *)connectionString
										  fallbackCredential:(nullable MADCredential *)fallbackCredential;

	/// Same outcome and diagnostics as MADOperationRefresh.
	@property (nonatomic, readonly) BOOL cancelledBeforeCommit;
	@property (nonatomic, readonly) BOOL lateCancellationIgnored;
	@property (nonatomic, readonly, copy) NSArray<NSError *> *cleanupErrors;
	@property (nonatomic, readonly, strong, nullable) MADRefreshTelemetry *publishedTelemetry;
	@property (nonatomic, readonly, strong, nullable) MADDataResult *stagedResult;

@end

#endif
