//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADCLIDocument.m
//  MAD Designer
//

#import "MADCLIDocument.h"
#import "MADCLI.h"

// The refresh chain.  It lives in the MAD framework (it used to be compiled in from
// the application target), so the CLI and the application run the same code by
// linking it rather than by copying it.  docs/developers/cli.md section 4.1, docs/project/registers/ROADMAP.md §3.4.
#import <MAD/MADOperationRefresh.h>
#import <MAD/MADOperationRefreshInitialize.h>
#import <MAD/MADOperationRefreshInitalizeMainDataTable.h>

#import <MAD/MADConstants.h>
#import <MAD/MADDatabaseConnection+Constructor.h>
#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADOperationHoldsCredentialsProtocol.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqQuery+Extras.h>

#import <MADFoundation/MADOperation.h>
#import <MADFoundation/MADOperationQueue.h>
#import <MADFoundation/MADCredential.h>

#if defined(__APPLE__)
#import <TargetConditionals.h>
#endif

#if defined(TARGET_OS_IPHONE) && TARGET_OS_IPHONE
// The app's document class.  MADocument is a UIDocument, so a process with no run
// loop gets a MADHeadlessDocument instead -- the same data half and the same render
// half, on the protocols the refresh chain and the exporters take.  A native macOS
// process has no UIDocument at all, so it takes the headless document too.
#import <MAD/MADocument.h>
#else
#import <MAD/MADHeadlessDocument.h>
#endif

#if defined(TARGET_OS_IPHONE) && TARGET_OS_IPHONE
static NSError *MADCLIDocumentError(NSString *message) {
	return [NSError errorWithDomain: @"MADCLI" code: MADCLIExitBadDocument
						   userInfo: @{ NSLocalizedDescriptionKey: message }];
}
#endif

/// Stands in for MADOperationGetCredentials, which is a view controller.  The CLI
/// never prompts: it carries what it was given and nothing more.  It is an operation
/// because that is how MADOperationRefresh looks for credentials -- it inspects its
/// own dependencies for the protocol.
@interface MADCLICredentialsOperation : MADOperation <MADOperationHoldsCredentialsProtocol>
@property (nonatomic, strong) MADCredential *credentials;
@end

@implementation MADCLICredentialsOperation
- (BOOL)isAsynchronous { return YES; }
- (void)execute { [self finish]; }
- (BOOL)gotCredentials { return self.credentials != nil; }
- (BOOL)manuallyInputtedCredentials { return NO; }
@end

@interface MADCLIDocument ()
@property (nonatomic, strong) id <MADDocumentDataProtocol> document;
@end

static void MADCLITraceRefreshSources(id <MADDocumentDataProtocol> document) {
	NSString *fallback = [document respondsToSelector: @selector(fileURL)]
		? [(id)document fileURL].lastPathComponent : nil;
	if (fallback.length == 0) fallback = @"source";
	RptqDocument *model = document.activeDocumentModel;
	NSMutableOrderedSet <NSString *> *names = [NSMutableOrderedSet orderedSetWithCapacity: 4];
	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		for (RptqQuery *query in database.hasQueries) {
			if ([query isComposing]) continue;
			[names addObject: query.name.length > 0 ? query.name : fallback];
		}
	}
	if (names.count == 0) [names addObject: fallback];
	for (NSString *name in names) {
		MADCLITestTraceEvent(@"source-open", name);
	}
}

@implementation MADCLIDocument

+ (instancetype)documentWithURL:(NSURL *)url error:(NSError **)error {

	id <MADDocumentDataProtocol> document = nil;

#if defined(TARGET_OS_IPHONE) && TARGET_OS_IPHONE
	MADocument *appDocument = [[MADocument alloc] initWithFileURL: url];
	document = appDocument;

	__block BOOL finished = NO;
	__block BOOL success = NO;
	[appDocument openWithCompletionHandler: ^(BOOL opened) {
		success = opened;
		finished = YES;
	}];

	// UIDocument opens asynchronously and delivers its completion on the main queue,
	// so the run loop has to turn while we wait.  A CLI has no other use for it.
	while (!finished) {
		@autoreleasepool {
			[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode
									 beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
		}
	}

	if (!success) {
		if (error) *error = MADCLIDocumentError([NSString stringWithFormat: @"Could not open %@.", url.lastPathComponent]);
		return nil;
	}
#else
	document = [MADHeadlessDocument documentWithContentsOfURL: url error: error];
	if (document == nil) {
		return nil;
	}
#endif

	document.limitResultsDesignMode = NO;

	MADCLIDocument *cli = [[MADCLIDocument alloc] init];
	cli.document = document;
	return cli;
}

- (instancetype)initWithDocument:(id <MADDocumentDataProtocol>)document {
	if (self = [super init]) {
		_document = document;
	}
	return self;
}

#pragma mark - Refresh

- (BOOL)refreshWithCredentials:(MADCredential *)credentials error:(NSError **)error {
	return [self refreshWithCredentials: credentials sourceCredentials: nil error: error];
}

- (BOOL)refreshWithCredentials:(MADCredential *)credentials
			sourceCredentials:(NSDictionary<NSNumber *, MADCredential *> *)sourceCredentials
						 error:(NSError **)error {

	id <MADDocumentDataProtocol> document = self.document;
	MADCLITraceRefreshSources(document);
	MADOperationQueue *queue = [[MADOperationQueue alloc] init];
	queue.maxConcurrentOperationCount = 1;

	// A composed document runs its own refresh: each source, then the join.  The
	// operation below is the same MADOperation the app's refresh would build for an
	// ordinary document, and the composed one is the engine's, so the CLI stays a
	// thin adapter over the shared engine work.
	if ([MADOperationRefresh documentUsesComposedRefresh: document]) {
		MADOperationRefreshComposed *refresh = [[MADOperationRefreshComposed alloc] initWithDocument: document];
		// The caller's map is keyed by query id, so pass it as-is and keep a resolved
		// connection-string map for callers and tests that use that shape.  The query-id
		// map is preferred, which is what lets two sources on one connection string hold
		// different credentials; the single credential stays the last fallback.
		refresh.credentialsByQueryIdentifier = sourceCredentials;
		refresh.credentialsByConnectionString = [self credentialsByConnectionStringForSources: sourceCredentials];
		if (credentials != nil) {
			MADCLICredentialsOperation *holder = [[MADCLICredentialsOperation alloc] init];
			holder.credentials = credentials;
			[refresh addDependency: holder];
			[queue addOperation: holder];
		}
		[queue addOperation: refresh];

		while (queue.operationCount > 0) {
			@autoreleasepool {
				[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode
										 beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
			}
		}
		if (refresh.errors.count > 0) {
			if (error) *error = refresh.errors.firstObject;
			return NO;
		}
		return YES;
	}

	MADOperationRefreshInitializeMainDataTable *initializeTable =
		[[MADOperationRefreshInitializeMainDataTable alloc] initWithDocument: document];

	MADOperationRefreshInitialize *initialize =
		[[MADOperationRefreshInitialize alloc] initWithDocument: document];
	[initialize addDependency: initializeTable];

	MADOperationRefresh *refresh = [[MADOperationRefresh alloc] initWithDocument: document];
	[refresh addDependency: initializeTable];
	[refresh addDependency: initialize];

	[queue addOperation: initializeTable];
	[queue addOperation: initialize];

	if (credentials != nil) {
		MADCLICredentialsOperation *holder = [[MADCLICredentialsOperation alloc] init];
		holder.credentials = credentials;
		[refresh addDependency: holder];
		[queue addOperation: holder];
	}

	[queue addOperation: refresh];

	while (queue.operationCount > 0) {
		@autoreleasepool {
			[[NSRunLoop currentRunLoop] runMode: NSDefaultRunLoopMode
									 beforeDate: [NSDate dateWithTimeIntervalSinceNow: 0.05]];
		}
	}

	// The credentials holder is not an NSOperation, so it cannot sit in the queue
	// directly; see the note on MADCLICredentialsOperation above.
	if (refresh.errors.count > 0) {
		if (error) *error = refresh.errors.firstObject;
		return NO;
	}
	return YES;
}

/// Maps the query-id credentials a caller supplied to the connection strings the
/// engine's composed refresh is keyed by.  A query the document does not contain, or
/// one with no source database, is skipped: the engine reports the source that fails.
- (NSDictionary<NSString *, MADCredential *> *)credentialsByConnectionStringForSources:
		(NSDictionary<NSNumber *, MADCredential *> *)sourceCredentials {
	if (sourceCredentials.count == 0) return @{};

	id <MADDocumentDataProtocol> document = self.document;
	NSURL *documentURL = [document respondsToSelector: @selector(fileURL)] ? [(id)document fileURL] : nil;
	RptqDocument *model = [RptqDocument newDocumentReadFromManagedObjectContext: document.storeContext];

	NSMutableDictionary<NSString *, MADCredential *> *byConnectionString = [NSMutableDictionary dictionary];
	for (RptqDatabase *database in model.hasDatabaseSchemas) {
		for (RptqQuery *query in database.hasQueries) {
			MADCredential *credential = sourceCredentials[@(query.identifier)];
			if (credential == nil) continue;
			RptqDatabase *queryDatabase = query.inDatabase;
			if (queryDatabase.ownedByUser == nil) continue;
			NSObject <MADConnectionsPropertiesProtocol> *user =
				(NSObject <MADConnectionsPropertiesProtocol> *)queryDatabase.ownedByUser;
			MADDatabaseConnection *connection = [MADDatabaseConnection newDatabaseConnection: user documentURL: documentURL];
			NSString *key = connection.connectionString;
			if (key.length > 0) byConnectionString[key] = credential;
		}
	}
	return byConnectionString;
}

@end
