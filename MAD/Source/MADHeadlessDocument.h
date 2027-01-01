//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADHeadlessDocument.h
//  MAD
//
//  A document with no interface and no UIDocument: it opens a .mad, reads its
//  definition out of the portable store, compiles the query, holds the row table and
//  lays the report out.  It is the same document MADocument is, for a process that
//  has no window and no run loop to hand a UIDocument to -- the CLI's verbs on Linux,
//  and any other client that wants the document without the app (docs/developers/build/linux.md §9
//  Phases D and E; docs/developers/data-object.md §6's entry point).
//
//  It is not a second implementation of anything.  The refresh chain
//  (MADOperationRefresh and its initializers) runs against
//  MADDocumentDataProtocol, and the render half -- MADReportFormatter, the page
//  walk, the section reads -- against MADDocumentRenderProtocol, both of which this
//  and MADocument conform to.  What it does not have is what only a windowed document
//  has: the designer's section layout managers, the thumbnail, the printing formatter.
//  What it writes is a copy: the guts directory it read, archived again with the v1
//  header (docs/developers/cli.md's `mad write`), which is what makes a document writable on a
//  platform that has no app.
//

#ifndef MAD_MADHeadlessDocument_h
#define MAD_MADHeadlessDocument_h

#import <Foundation/Foundation.h>

#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADDocumentRenderProtocol.h>
#import <MAD/MADDocumentStore.h>
#import <MAD/MADPaperType.h>
#import <MAD/MADSQLQueryCompiler.h>

#import <MADAPI/MADDatabaseResultsProtocol.h>
#import <MADFoundation/MADCacheProtocol.h>
#import <MADFoundation/MADDataProtocol.h>

@class MADCredential, MADDataTableFast, MADDatabase, MADDatabaseConnection, MADQueryFull, MADReportFormatter, MTPaper, RptqStoreContext;

NS_ASSUME_NONNULL_BEGIN

typedef BOOL (^MADHeadlessPublicationCommitValidator)(NSURL *cacheDirectory,
													  NSString * _Nullable definitionFingerprint,
													  NSError * _Nullable * _Nullable error);
typedef void (^MADHeadlessPublicationCommitObserver)(NSURL *cacheDirectory, NSString *rootGeneration);

@class MADVisiblePageAggregateScheduler;
@interface MADHeadlessDocument : NSObject <MADDocumentDataProtocol, MADDocumentRenderProtocol, MADDataProtocol, MADCacheProtocol, MADDatabaseResultsProtocol, MADSQLQueryDocument, MADDocumentTransportConfiguration, MADDocumentSessionConnectionConfiguration, MADDocumentSessionCacheConfiguration, MADDocumentPublicationParameterConfiguration>

/// Opens `url`: unarchives the container, opens the portable store inside it
/// (converting a legacy store when that is all the document has) and leaves the
/// document ready to be queried.  Answers nil, with `error`, when it cannot.
+ (nullable instancetype)documentWithContentsOfURL:(NSURL *)url error:(NSError * _Nullable __autoreleasing *)error;

/// Creates a new `.mad` document at `url` from `databaseConnection` and optional
/// `credentials`: initializes the portable store, connects to the source database,
/// imports its table and field schema, and writes the `.mad` archive to `url`.
+ (nullable instancetype)createDocumentAtURL:(NSURL *)url
					  withDatabaseConnection:(MADDatabaseConnection *)databaseConnection
								 credentials:(nullable MADCredential *)credentials
									   error:(NSError * _Nullable __autoreleasing *)outError;

/// The same, without the open: the accessors read the store lazily.  The
/// document allocates its own owner-private temporary workspace here; nil when
/// that workspace cannot be created.
- (nullable instancetype)initWithFileURL:(NSURL *)url;

/// Creates an empty `.mad` document at `url` -- the document row and its default
/// report sections, but no database connection or schema. The composition flows
/// import child reports into it. Returns nil with `error` when it cannot.
+ (nullable instancetype)createEmptyDocumentAtURL:(NSURL *)url
											error:(NSError * _Nullable __autoreleasing *)outError;

@property (readonly, nonatomic, copy) NSURL *fileURL;
@property (readonly, nonatomic, copy) NSString *filename;

/// Runtime parameter values used by the publication currently being committed
/// (optional; set by the MADQL refresh, never persisted as plaintext).
@property (nonatomic, copy, nullable) NSDictionary<NSString *, id> *publicationParameterValues;

/// Optional hooks for a caller sharing a cache namespace with other publishers.
/// The validator runs under the shared publication lock before the durable
/// commit mutates anything; returning NO refuses the commit without changing
/// the previous publication.  The observer runs under the same lock after a
/// successful commit and before the lock is released.  Both must be fast and
/// must not query sources or recursively acquire the publication lock.
@property (nonatomic, copy, nullable) MADHeadlessPublicationCommitValidator publicationCommitValidator;
@property (nonatomic, copy, nullable) MADHeadlessPublicationCommitObserver publicationCommitObserver;

/// Unarchive and open.  YES when the document's store is readable.
- (BOOL)readFromURL:(NSURL *)url error:(NSError * _Nullable __autoreleasing *)error;

@property (readonly, nonatomic, strong) MADDocumentStore *documentStore;
@property (readonly, nonatomic, strong) MTPaper *paper;
@property (readonly, nonatomic) CGSize paperSize;
@property (readwrite, nonatomic, strong, nullable) MADVisiblePageAggregateScheduler *visiblePageAggregateScheduler;

- (void)setPaperType:(MTPaperType)paperType;

/// Writes the document to `url`: the store as it stands, then the guts directory
/// archived over it with the v1 header.  MADocument's own save
/// (-writeStoreAndArchiveWithError:) without the parts only a UIDocument has -- the
/// metadata plist and the thumbnail ride in the guts as they were read rather than
/// being regenerated.  Fails when the document has not been opened.
///
/// `reproducible` pins what the clock and the filesystem would otherwise stamp into
/// the archive (MADArchiveManager.reproducible); it is the mode docs/developers/cli.md's
/// byte-comparison uses.  The file the source was read from is never touched.
- (BOOL)writeToURL:(NSURL *)url
	  reproducible:(BOOL)reproducible
			 error:(NSError * _Nullable __autoreleasing *)error;

/// Writes a checkpoint of the working definition without clearing its pending
/// changes.  The archived bytes are a complete `.mad` working copy; the editing
/// session remains dirty relative to the file it was read from.
- (BOOL)writeCheckpointToURL:(NSURL *)url
					   error:(NSError * _Nullable __autoreleasing *)error;

/// Proves a staged checkpoint is a complete, reopenable MAD archive.  The
/// recovery store calls this before publishing the checkpoint.
- (BOOL)validateCheckpointAtURL:(NSURL *)url
						  error:(NSError * _Nullable __autoreleasing *)error;

/// Rebinds the working definition to the saved document a recovered checkpoint
/// belongs to.  Relative source paths and an explicit save resolve against the
/// original; the private working store is unchanged.
- (void)adoptWorkingSourceURL:(NSURL * _Nullable)url;

/// Resets cached query and paper objects after query or layout edits so the next
/// refresh or render reflects the updated store state.
- (void)invalidateQueryAndModelCaches;

/// Updates both the persisted `RptqDatabaseCredentals` row in `storeContext` and
/// the active `database` instance to reflect `databaseConnection`.
- (void)applyDatabaseConnection:(MADDatabaseConnection *)databaseConnection;

/// Updates only one query's source database, leaving the document-level connection
/// and every sibling source untouched — how a composition edits the connection of a
/// single source.  Answers NO, with `error`, when the query does not exist or has no
/// source database.
- (BOOL)applyDatabaseConnection:(MADDatabaseConnection *)databaseConnection
             forQueryIdentifier:(int64_t)queryIdentifier
                           error:(NSError * _Nullable __autoreleasing *)error;

/// The publication's commit point: writes the staged column map over the
/// document's stable one.  Overridable so a test can fail a publication after the
/// rows are staged.
- (BOOL)writePublishedColumnMapData:(NSData *)data
							  toURL:(NSURL *)url
							  error:(NSError * _Nullable __autoreleasing *)error;

/// Loads a retained generation's column map into a fresh table and returns its
/// result.  This is how `result --generation` and a pinned export read one
/// reviewed publication without touching the latest one.
- (nullable MADDataResult *)loadResultFromColumnMapURL:(NSURL *)columnMapURL
												 error:(NSError * _Nullable __autoreleasing *)error;
- (nullable MADDataResult *)loadResultFromColumnMapURL:(NSURL *)columnMapURL
									 queryIdentifier:(int64_t)queryIdentifier
												 error:(NSError * _Nullable __autoreleasing *)error;

/// Makes `result` the document's current generation for a pinned read.  The
/// root replaces `currentResult`; a non-root node is installed in
/// `nodeResults`, which is what the exporters read for a selected node.
- (BOOL)installResult:(MADDataResult *)result
   forQueryIdentifier:(int64_t)queryIdentifier
			   isRoot:(BOOL)isRoot
				error:(NSError * _Nullable __autoreleasing *)error;

/// The offline cache read's diagnostic when a legacy/session cache load was
/// refused (nil for a missing cache or a healthy load).  Mirrors MADocument.
@property (readonly, nonatomic, strong, nullable) NSError *publicationLoadError;

@end

NS_ASSUME_NONNULL_END

#endif
