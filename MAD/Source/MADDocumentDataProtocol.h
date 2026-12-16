//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADDocumentDataProtocol.h
//  MAD
//
//  The data half of a document: the definition's store, the query it compiles to,
//  the database that query runs against and the table the rows land in.  It is what
//  the refresh chain works through (MADOperationRefresh and its two initializers),
//  and what the CLI's verbs read.
//
//  MADocument conforms -- every member here is one of its own accessors -- and so
//  does MADHeadlessDocument, which is the same half of a document with no
//  UIDocument underneath it and nothing to render (docs/developers/build/linux.md §9 Phase D).  The
//  point of the protocol is that the refresh chain runs against either, on one
//  implementation: docs/developers/cli.md §5.2 forbids a second refresh path.
//
//  Everything render-side -- the report formatter, the section layout managers,
//  the thumbnail -- is deliberately absent; those live on MADocument.
//

#ifndef MAD_MADDocumentDataProtocol_h
#define MAD_MADDocumentDataProtocol_h

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@class MADDataTableFast, MADDataColumn, MADDatabase, MADDatabaseConnection, MADQueryFull;
@class MADRefreshTelemetry;
@class RptqDocument, RptqQuery, RptqStoreContext;

@protocol MADDataProtocol;

/// One complete refresh result: the generation token, the row table (its rows and
/// its column map), the row database file, and the column map file.  A consumer
/// that holds one keeps reading the same generation even after a later refresh
/// publishes another.
@interface MADDataResult : NSObject

@property (readonly, nonatomic, copy) NSString *identifier;
@property (readonly, nonatomic, strong) MADDataTableFast *dataTable;
/// The `.maddb` file: the rows and the physical columns.
@property (readonly, nonatomic, copy) NSURL *rowDatabaseURL;
/// The `.mdcache` file: the column map that points at the row database.
@property (readonly, nonatomic, copy) NSURL *columnMapURL;
/// The logical field keys, in projection order.
@property (readonly, nonatomic, copy) NSArray<NSString *> *columnKeys;
/// The columns keyed by their logical field key.
@property (readonly, nonatomic, copy) NSDictionary<NSString *, MADDataColumn *> *columns;
@property (readonly, nonatomic) NSUInteger numberOfRows;
/// Telemetry of the refresh that produced this generation, when recorded.  A
/// result read from an older cache without a sidecar leaves this nil; callers
/// must not invent counts for it.
@property (nonatomic, strong, nullable) MADRefreshTelemetry *refreshTelemetry;

- (instancetype)initWithIdentifier:(NSString *)identifier
                         dataTable:(MADDataTableFast *)dataTable
                    rowDatabaseURL:(NSURL *)rowDatabaseURL
                      columnMapURL:(NSURL *)columnMapURL;

/// A result for a table loaded from an existing cache.  The identifier is the row
/// file's generation token, which is the file's name.
+ (nullable instancetype)resultWithDataTable:(MADDataTableFast *)dataTable
                                columnMapURL:(NSURL *)columnMapURL;

@end

/// In-process transport policy for a refresh.  The portable credential row does
/// not carry secrets or transport policy; the CLI installs this for one refresh.
@protocol MADDocumentTransportConfiguration <NSObject>
- (void)setTransportConfiguration:(NSDictionary<NSString *, id> *)configuration
			   forQueryIdentifier:(int64_t)queryIdentifier;
- (nullable NSDictionary<NSString *, id> *)transportConfigurationForQueryIdentifier:(int64_t)queryIdentifier;
@end

/// Session-only connection overrides.  They change the endpoint a refresh
/// connects to for this process only; they are never part of the document's
/// definition, are not written by a save, and do not mark the store dirty.
/// Query identifier 0 names the document's default database.  A document that
/// does not conform cannot take an override.
@protocol MADDocumentSessionConnectionConfiguration <NSObject>
- (void)setSessionConnection:(nullable MADDatabaseConnection *)connection
		  forQueryIdentifier:(int64_t)queryIdentifier;
- (nullable MADDatabaseConnection *)sessionConnectionForQueryIdentifier:(int64_t)queryIdentifier;
/// YES while any session-only endpoint override is installed.
@property (readonly, nonatomic) BOOL hasSessionConnectionOverrides;
@end

/// Publication parameter identity input for direct engine publishers.  The
/// values are the runtime values used for the staged refresh; they stay in the
/// caller/document's memory and are only recorded as a keyed fingerprint in a
/// version-2 generation receipt, never written as plaintext.
@protocol MADDocumentPublicationParameterConfiguration <NSObject>
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> *publicationParameterValues;
@end

/// Session-only derived-file location.  When set, the refresh stages and
/// publishes its row cache here instead of the document's shared cache
/// directory, so a preview of unsaved work cannot replace the publication of
/// the saved definition.  The caller owns the directory and its cleanup.
@protocol MADDocumentSessionCacheConfiguration <NSObject>
@property (nonatomic, copy, nullable) NSURL *sessionCacheDirectory;
@end

@protocol MADDocumentDataProtocol <NSObject>
@required

/// The portable store, opened: every Rptq object hangs off this.
@property (readonly, nonatomic, strong) RptqStoreContext *storeContext;

/// The document definition read out of that store.
@property (readonly, nonatomic, strong) RptqDocument *activeDocumentModel;

/// The document's main query, compiled from the definition.
@property (readonly, nonatomic, strong) MADQueryFull *mainQuery;

/// The driver-backed connection the query runs against, built from the stored
/// credentials through the driver registry (MADDatabaseDriverRegistry.h).
@property (readonly, nonatomic, strong) MADDatabase *database;

/// The rows: the .maddb table the refresh fills.
@property (readonly, nonatomic, strong) MADDataTableFast *dataTable;

/// The cache file the row table is written to; derived, and outside the document.
@property (readonly, nonatomic, copy) NSURL *urlDataTableCache;

/// The last successfully published result.  nil until a refresh, or the existing
/// cache at open, produces one.  This is the generation a consumer should read.
@property (readonly, nonatomic, strong, nullable) MADDataResult *currentResult;

/// The result a refresh is building, if one is in flight.  nil otherwise.
@property (readonly, nonatomic, strong, nullable) MADDataResult *pendingResult;

/// The per-node results of the last composed refresh, keyed by query identifier.
/// The root is not here (it is `currentResult`); these are the leaves and any
/// intermediate composers.  Empty until a composed refresh publishes them.
@property (readonly, nonatomic, copy) NSDictionary<NSNumber *, MADDataResult *> *nodeResults;

/// Replace the per-node results atomically, on the same refresh-completion path that
/// publishes `currentResult`.  Superseded results are not deleted here (they follow the
/// root's P4 discipline); their tables close once no reader still pins them.
- (void)setNodeResults:(NSDictionary<NSNumber *, MADDataResult *> *)results;

/// Stage a new generation without touching the current result.
- (nullable MADDataResult *)beginRefreshResultWithError:(NSError * _Nullable __autoreleasing *)error;

/// Atomically publish `pendingResult`, which must still be this document's staged
/// result.  When `nodeResults` is non-nil the per-node results are installed in
/// the same commit as the root and its telemetry; when nil the existing node
/// results are left as they were (the legacy single-query behavior).  The column
/// map written through -writePublishedColumnMapData:toURL:error: is the commit
/// point: on success the root, node results and telemetry become visible
/// together and the previously published generation is replaced; on failure the
/// previous generation and its node results are untouched and the staged result
/// remains staged for the caller to discard.  A `pendingResult` that another
/// refresh has superseded is refused without changing anything.
- (BOOL)publishPendingResult:(MADDataResult *)pendingResult
       installingNodeResults:(nullable NSDictionary<NSNumber *, MADDataResult *> *)nodeResults
            refreshTelemetry:(nullable MADRefreshTelemetry *)telemetry
                       error:(NSError * _Nullable __autoreleasing *)error;

/// Publish the document's current staged result without replacing node results
/// or attaching telemetry.  Equivalent to the three-argument form with the
/// staged result, nil node results and nil telemetry.
- (BOOL)publishPendingResultWithError:(NSError * _Nullable __autoreleasing *)error;

/// Discard `pendingResult` only if it is still this document's staged result;
/// a newer staged generation is left alone.  Closing the staged table and
/// removing its files happen before this returns.  Returns the cleanup failure
/// when a staged file could not be removed (the staged result is detached
/// either way), so a caller can surface it without hiding its own outcome.
- (nullable NSError *)discardPendingResult:(MADDataResult *)pendingResult;

/// Drop the currently staged result after a failed refresh; the current result
/// is untouched.
- (void)discardPendingResult;

/// Returns the verified telemetry attached to `result`, loading the derived
/// sidecar when the result was installed from a retained cache.  Answers nil
/// when no verified telemetry exists for that generation.
- (nullable MADRefreshTelemetry *)refreshTelemetryForResult:(nullable MADDataResult *)result;

/// How many rows the table holds.
@property (readonly, nonatomic) NSUInteger numberOfResults;

/// Set by a refresh that finished, cleared by an edit that invalidates it.  The
/// getter is spelled -didRefresh because that is what the app asks.
@property (nonatomic, readwrite, getter=didRefresh) BOOL refreshed;

/// The app caps a designer's query so the editor shows a preview of the data; a
/// headless caller has no editor, but the cap is the query's LIMIT and nothing
/// else, so the flag means the same thing to either.
@property (nonatomic, readwrite) BOOL limitResultsDesignMode;

/// Connects to a different source database.
- (void)updateDatabaseWithConnection:(MADDatabaseConnection *)databaseConnection;

/// Empty the row table and load whatever cache exists for it.
- (void)resetCache;

/// Hand the row table the object the database reports rows to.
- (void)dataTableSetDataDelegate:(id <MADDataProtocol>)delegate;

/// Order the rows by the query's sort descriptors -- groupings are indexes over
/// this order, so it runs before an aggregate reads anything.
- (void)dataTableSort:(RptqQuery *)query;

/// Write the row table to urlDataTableCache.  The refresh's last step.
- (BOOL)dataTableMakeCache;

@end

NS_ASSUME_NONNULL_END

#endif
