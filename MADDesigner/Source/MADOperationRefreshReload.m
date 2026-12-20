//
//  MADRefreshReloadOperation.m
//  MAD Designer
//
//  Created by Michael Thomason on 4/2/16.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADOperationRefreshReload.h"
#import "MADOperationGetCredentials.h"
#import <MAD/MADOperationRefreshInitalizeMainDataTable.h>
#import <MAD/MADOperationRefreshInitialize.h>
#import <MAD/MADOperationRefresh.h>
#import "MADRefreshOperationReload.h"
#import "MADOperationRefreshReloadProtocol.h"
#import <MADFoundation/madlog.h>
#import <MADFoundation/MADProgressTracker.h>
#import <MADFoundation/MADOperationQueue.h>

#import <MADFoundation/MADCredential.h>
#import <MADFoundation/MADKeyChain.h>
#import <MADAPI/MADNotificationDidReadRows.h>
#import <MADAPI/MADDatabaseConnection.h>
#import <MAD/MADocument.h>
#import <MAD/MADDocumentDataProtocol.h>
#import <MAD/MADStore.h>
#import <MAD/RptqDocument.h>
#import <MAD/RptqDocument+Extras.h>
#import <MAD/RptqQuery.h>
#import <MAD/RptqDatabase.h>
#import <MAD/RptqDatabaseCredentals.h>
#import <MAD/MADDatabaseConnection+Constructor.h>
#import <MAD/MADQLDocumentPersistence.h>
#import <MAD/MADQLDocumentAuthoring.h>
#import <MAD/MADQLDocumentRefresh.h>
#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
#import <MADFoundation/MADAggregateDiagnostics.h>
#endif

#import <Foundation/NSArray.h>

static NSError *MADRefreshReloadCancelledError(void) {
	return [NSError errorWithDomain:MADOperationRefreshErrorDomain
							   code:MADOperationRefreshErrorCancelled
						   userInfo:@{
		NSLocalizedDescriptionKey: NSLocalizedString(@"The refresh was cancelled before publication.",
			@"Refresh cancelled before publication."),
		NSLocalizedFailureReasonErrorKey: NSLocalizedString(@"Cancellation took effect before the new result was committed; the previous result was left unchanged.",
			@"Refresh cancellation reason."),
		@"code": @"E_CANCELLED"
	}];
}

@interface MADOperationRefreshReload ()

	@property (nonatomic, readwrite, weak) MADocument *document;
	@property (nonatomic, readwrite, strong) MADOperationGetCredentials *getCredentials;
	@property (nonatomic, readwrite, assign) BOOL completedSuccessfully;
	@property (nonatomic, readwrite, strong) id /* UIViewController * */ <MADOperationRefreshReloadProtocol> viewController;
	@property (nonatomic, readwrite, strong) MADDatabaseConnection *databaseConnection;
	@property (nonatomic, strong) MADProgressTracker *rowProgressTracker;
	@property (nonatomic, strong) NSLock *rowProgressLock;
	@property (nonatomic, assign) BOOL rowProgressFinalized;

@end

@implementation MADOperationRefreshReload {
	NSUInteger _skipCount, _displayCount;
#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
	MADAggregateDiagnosticContext _diagnosticContext;
#endif
}

- (void)dealloc {
	[self cancelRowProgress];
	[[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (MADCredential *)getCredentialsForKey:(NSString *)key {
	MADOperationGetCredentials *getCredentials = self.getCredentials;
	if (getCredentials.gotCredentials) {
		MADCredential *c = getCredentials.credentials.copy;
		return c;
	} else {
		return nil;
	}
}

- (instancetype)initWithDocument: (MADocument *)document
				  viewController: (UIViewController <MADOperationRefreshReloadProtocol> *)viewController
			  databaseConnection: (MADDatabaseConnection *)databaseConnection {
	if (self = [super init]) {
		_skipCount = 0; _displayCount = 0;
		_rowProgressLock = [[NSLock alloc] init];
		_rowProgressFinalized = NO;
		_databaseConnection = databaseConnection;
		_viewController = viewController;
		_document = document;
		_completedSuccessfully = NO;
		MADProgressScheduler scheduler = ^(NSTimeInterval delay, dispatch_block_t work) {
			if (delay <= 0.0 && [NSThread isMainThread]) {
				work();
			} else if (delay <= 0.0) {
				dispatch_async(dispatch_get_main_queue(), work);
			} else {
				dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
							   dispatch_get_main_queue(), work);
			}
		};
		MADProgressClock clock = ^NSTimeInterval{
			return [NSProcessInfo processInfo].systemUptime;
		};
		_rowProgressTracker = [[MADProgressTracker alloc] initWithMinimumInterval:(1.0 / 30.0)
																		scheduler:scheduler
																			clock:clock];
		// The tracker clears this handler on finish and cancel, so retaining the
		// operation until the terminal delivery runs does not leave a cycle.
		_rowProgressTracker.deliveryHandler = ^(NSUInteger value) {
			MADOperationRefreshReload *sself = self;
			if (sself.isCancelled) return;
			id <MADOperationRefreshReloadProtocol> viewController = sself.viewController;
			if (viewController == nil) return;
			[viewController operation:sself updateRecordsRead:value];
		};
	}
	return self;
}

- (BOOL)claimRowProgressFinalization {
	[self.rowProgressLock lock];
	BOOL already = self.rowProgressFinalized;
	if (!already) self.rowProgressFinalized = YES;
	[self.rowProgressLock unlock];
	return !already;
}

- (void)cancelRowProgress {
	if (![self claimRowProgressFinalization]) return;
	[self.rowProgressTracker cancel];
}

- (void)cancel {
	[self cancelRowProgress];
	NSArray<NSOperation *> *operations = [self.internalQueue.operations copy];
	for (NSOperation *operation in operations) {
		if (operation != self.finishingOperation) [operation cancel];
	}
	[super cancel];
}

- (void)finishRowProgressWithValue:(NSUInteger)value success:(BOOL)success {
	// Both the refresh completion block and the finishing operation can report
	// the terminal count on different threads.  Exactly one of them wins, and a
	// cancel that claimed the terminal state first cannot be overwritten by a
	// late success (or the reverse).
	if (![self claimRowProgressFinalization]) return;
	if (success) {
		[self.rowProgressTracker finishWithValue:value];
	} else {
		[self.rowProgressTracker cancel];
	}
}

- (NSUInteger)rowsReceivedCount { return self.rowProgressTracker.updatesReceivedCount; }
- (NSUInteger)rowDeliveriesScheduled { return self.rowProgressTracker.scheduledDeliveryCount; }
- (NSUInteger)rowDeliveriesCompleted { return self.rowProgressTracker.deliveredCount; }
- (NSUInteger)lastDeliveredRowCount { return self.rowProgressTracker.lastDeliveredValue; }

- (void)execute {
#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
	MADAggregateDiagnosticContextReset(&_diagnosticContext);
#endif
	if (self.cancelled) {
		[self cancelRowProgress];
		return [self finish];
	}
	if (_document.storeContext != nil && _document.storeContext.store.isMADQLStore) {
		[self executeMADQL];
		return;
	}

	MADOperationGetCredentials *getCredentials = [[MADOperationGetCredentials alloc] initWithDatabaseConnection: _databaseConnection
																								 viewController: (UIViewController *)_viewController];
	MADocument *document = _document;
	
	MADOperationRefreshInitializeMainDataTable *initializeMainDataTable = [[MADOperationRefreshInitializeMainDataTable alloc] initWithDocument:document];
	[initializeMainDataTable addDependency: getCredentials];
	
	MADOperationRefreshInitialize *initialize = [[MADOperationRefreshInitialize alloc] initWithDocument:document];
	[initialize addDependency: initializeMainDataTable];
	[initialize addDependency: getCredentials];
	
	MADOperationRefresh *refresh = [[MADOperationRefresh alloc] initWithDocument:document];
	[refresh addDependency: initializeMainDataTable];
	[refresh addDependency: getCredentials];
	[refresh addDependency: initialize];
	MADOperationRefreshReload * __weak weakRowProgressSelf = self;
	__weak MADOperationRefresh *weakRefresh = refresh;
	refresh.completionBlock = ^{
		MADOperationRefreshReload *strongSelf = weakRowProgressSelf;
		MADOperationRefresh *strongRefresh = weakRefresh;
		if (strongSelf == nil) return;
		BOOL success = strongRefresh != nil && strongRefresh.errors.count == 0 && !strongRefresh.isCancelled;
		MADocument *strongDocument = strongSelf.document;
		[strongSelf finishRowProgressWithValue:(strongDocument != nil ? strongDocument.numberOfResults : 0)
										success:success];
	};
	
	MADRefreshOperationReload *reload = [[MADRefreshOperationReload alloc] initWithDocument: document
																			 viewController: (NSObject <MADOperationRefreshReloadProtocol> *)_viewController];
	reload.groupOperation = self;
#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
	reload.diagnosticContext = &_diagnosticContext;
#endif
	[reload addDependency:refresh];
	
	NSArray <__kindof NSOperation *> *operations = [[NSArray alloc] initWithObjects: getCredentials, initializeMainDataTable, initialize, reload, refresh, nil];
		
	MADOperationRefreshReload * __weak wself = self;
	NSBlockOperation *finishingOperation = [NSBlockOperation blockOperationWithBlock:^{
		MADOperationRefreshReload *sself = wself;
		if (sself == nil) return;
		MADocument *sdocument = sself.document;
		[sself ignoreDatabase:sdocument.database];
		NSArray<NSError *> *refreshErrors = refresh.errors ?: @[];
		NSArray<NSError *> *reloadErrors = reload.errors ?: @[];
		BOOL cancelled = sself.isCancelled || refresh.isCancelled || reload.isCancelled ||
			sself.finishingOperation.isCancelled;
		BOOL refreshSucceeded = refreshErrors.count == 0 && !refresh.isCancelled;
		[sself finishRowProgressWithValue:(sdocument != nil ? sdocument.numberOfResults : 0)
									success:refreshSucceeded];
		sself.databaseConnection = nil;
		sself.completedSuccessfully = NO;

		if (refreshErrors.count > 0) {
			for (NSError *error in refreshErrors) {
				os_log_info(GetDesignerLog(), "%s: Finish error: %@", __PRETTY_FUNCTION__, error);
			}
			[sself finishWithError:[refreshErrors.firstObject copy]];
			return;
		}
		if (reloadErrors.count > 0) {
			for (NSError *error in reloadErrors) {
				os_log_info(GetDesignerLog(), "%s: Finish error: %@", __PRETTY_FUNCTION__, error);
			}
			[sself finishWithError:[reloadErrors.firstObject copy]];
			return;
		}
		if (cancelled) {
			[sself finishWithError:MADRefreshReloadCancelledError()];
			return;
		}
		sself.completedSuccessfully = YES;
		[sself finish];
	}];
	
	[self watchDatabase:document.database];
	
	[self addOperations:operations finishingOperation:finishingOperation];

	self.getCredentials = getCredentials;

	[super execute];
}

- (void)executeMADQL {
	MADocument *document = _document;
	MADDatabaseConnection *connection = _databaseConnection;
	UIViewController *viewController = (UIViewController *)_viewController;
	MADOperationGetCredentials *getCredentials =
		[[MADOperationGetCredentials alloc] initWithDatabaseConnection: connection
														 viewController: viewController];

	__block NSError *refreshError = nil;
	MADOperationRefreshReload * __weak wself = self;
	NSBlockOperation *refresh = [NSBlockOperation blockOperationWithBlock:^{
		MADOperationRefreshReload *sself = wself;
		if (sself == nil || sself.cancelled) return;
		MADocument *doc = sself.document;
		NSURL *documentURL = doc.fileURL;
		__block MADQLDocumentStoredProgram *program = nil;
		__block NSDictionary<NSString *, MADQLSourceDescriptor *> *descriptors = nil;
		__block NSError *prepError = nil;
		dispatch_block_t prepare = ^{
			program = [MADQLDocumentPersistence readProgramFromStore: doc.storeContext.store error: &prepError];
			if (program != nil) {
				descriptors = [MADQLDocumentAuthoring sourceDescriptorsForModel: doc.activeDocumentModel
																	  sources: program.sources
																  documentURL: documentURL
																		error: &prepError];
			}
		};
		if ([NSThread isMainThread]) prepare();
		else dispatch_sync(dispatch_get_main_queue(), prepare);
		if (program == nil || descriptors == nil) {
			refreshError = prepError;
			return;
		}
		NSMutableDictionary<NSString *, MADCredential *> *credentials = [NSMutableDictionary dictionary];
		MADCredential *activeCredential = sself.getCredentials.gotCredentials ? sself.getCredentials.credentials.copy : nil;
		NSMutableArray<NSString *> *missing = [NSMutableArray array];
		for (MADQLDocumentSource *source in program.sources) {
			MADQLSourceDescriptor *descriptor = descriptors[source.logicalName];
			if (!descriptor.requiresCredentials) continue;
			MADCredential *credential = nil;
			__block RptqQuery *representative = nil;
			dispatch_block_t findRepresentative = ^{
				for (NSString *nodeID in program.queryIDByNodeID) {
					NSNumber *queryID = program.queryIDByNodeID[nodeID];
					RptqQuery *query = (RptqQuery *)[doc.storeContext objectForEntity: @"RptqQuery"
																			identifier: queryID.longLongValue];
					if (query != nil && query.inDatabase != nil &&
						query.inDatabase.identifier == source.databaseIdentifier) {
						representative = query;
						break;
					}
				}
			};
			if ([NSThread isMainThread]) findRepresentative();
			else dispatch_sync(dispatch_get_main_queue(), findRepresentative);
			NSString *connectionString = nil;
			if (representative.inDatabase.ownedByUser != nil) {
				connectionString = [MADDatabaseConnection newDatabaseConnection: representative.inDatabase.ownedByUser
																	documentURL: documentURL].connectionString;
			}
			if (connectionString.length > 0) {
				NSString *username = [MADKeyChain usernameForKey: [MADKeyChain newKeyForUsernameWithMainKey: connectionString]];
				NSString *password = [MADKeyChain passwordForKey: [MADKeyChain newKeyForPasswordWithMainKey: connectionString]];
				if (username.length > 0 && password.length > 0) {
					credential = [[MADCredential alloc] initWithUsername: username andPassword: password];
				}
			}
			if (credential == nil && activeCredential != nil &&
				(connectionString.length == 0 || [connectionString isEqualToString: connection.connectionString])) {
				credential = activeCredential;
			}
			if (credential == nil) {
				[missing addObject: source.logicalName];
			} else {
				credentials[source.logicalName] = credential;
			}
		}
		if (missing.count > 0) {
			NSString *name = missing.firstObject;
			NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
			userInfo[NSLocalizedDescriptionKey] = NSLocalizedString(@"Credentials required", @"Credentials required");
			userInfo[NSLocalizedFailureReasonErrorKey] = [[NSString alloc] initWithFormat:
				NSLocalizedString(@"Enter the password for the '%@' source.", @"Composition prompt reason naming the source that needs a password."), name];
			userInfo[MADOperationRefreshSourceNameKey] = name;
			refreshError = [NSError errorWithDomain: MADOperationRefreshErrorDomain
											   code: MADOperationRefreshErrorMissingCredentials
										   userInfo: userInfo];
			return;
		}
		MADQLDocumentProvider *provider = [[MADQLDocumentProvider alloc] initWithSources: descriptors
																		   credentials: credentials];
		NSError *error = nil;
		NSArray<MADQLExecutionRecord *> *trace = nil;
		BOOL ok = [MADQLDocumentRefresh refreshDocument: doc
										 documentURL: documentURL
										 descriptors: descriptors
											provider: provider
									 parameterValues: nil
									  executionOptions: nil
											traceOut: &trace
											   error: &error];
		[provider closeAll];
		if (ok) {
			doc.refreshed = YES;
			// The terminal row count is delivered once by the finishing operation,
			// after publication, so the reported count is the result's row count
			// rather than a race between two terminal deliveries.
		} else {
			refreshError = error ?: [NSError errorWithDomain: MADOperationRefreshErrorDomain
														 code: MADOperationRefreshErrorExecute
													 userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"Could not refresh report data. Check the query and database connection settings.", @"Error: the report refresh failed with no more specific reason.") }];
		}
	}];

	MADRefreshOperationReload *reload = [[MADRefreshOperationReload alloc] initWithDocument: document
																			viewController: (NSObject <MADOperationRefreshReloadProtocol> *)_viewController];
	reload.groupOperation = self;
#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
	reload.diagnosticContext = &_diagnosticContext;
#endif
	[reload addDependency: refresh];

	NSBlockOperation *finishingOperation = [NSBlockOperation blockOperationWithBlock:^{
		MADOperationRefreshReload *sself = wself;
		if (sself == nil) return;
		MADocument *sdocument = sself.document;
		[sself ignoreDatabase: sdocument.database];
		sself.databaseConnection = nil;
		sself.completedSuccessfully = NO;
		if (refreshError != nil || sself.isCancelled || refresh.isCancelled) {
			NSError *error = refreshError ?: MADRefreshReloadCancelledError();
			[sself finishRowProgressWithValue:0 success:NO];
			[sself finishWithError:error];
			return;
		}
		[sself finishRowProgressWithValue:(sdocument != nil ? sdocument.numberOfResults : 0) success:YES];
		sself.completedSuccessfully = YES;
		[sself finish];
	}];

	[self watchDatabase: document.database];
	self.getCredentials = getCredentials;
	[self addOperations: @[ getCredentials, refresh, reload ] finishingOperation: finishingOperation];
	[super execute];
}

#if defined(MAD_AGGREGATE_DIAGNOSTICS) && MAD_AGGREGATE_DIAGNOSTICS
- (MADAggregateDiagnosticCounters)diagnosticCounters {
	return _diagnosticContext.counters;
}
#endif

- (void)reportDocumentDidReadRows:(NSNotification *)sender {
	if (self.isCancelled) return;
	id source = sender.object;
	MADocument *document = self.document;
	MADDatabase *ownDatabase = document != nil ? document.database : nil;
	// Only the document's own database may report rows for this operation.  A nil
	// database (closed document, failed preparation) or an unattributed post must
	// not contaminate the count either.
	if (ownDatabase == nil || source != ownDatabase) return;
	NSNumber *rowNumber = sender.userInfo[MADDatabaseNumberOfRowsReadKey];
	if (![rowNumber isKindOfClass:[NSNumber class]]) return;
	[self updateNumberOfRecords:rowNumber.unsignedIntegerValue];
}

- (void)updateNumberOfRecords:(NSUInteger)numberOfRecords {
	[self.rowProgressTracker updateValue:numberOfRecords];
}

- (void)watchDatabase:(MADDatabase *)database {
	// Observe without an object filter, as the reload operation observes the
	// formatter: the document's database can be recreated (the open flow calls
	// -updateDatabaseWithConnection:), and an observation keyed to the instance
	// would miss the row-read posts from a replacement.  This operation only
	// ever cares about its own document's streaming.
	[[NSNotificationCenter defaultCenter] addObserver: self
											 selector: @selector(reportDocumentDidReadRows:)
												 name: MADNotificationDidReadRowsName
											   object: nil];
}

- (void)ignoreDatabase:(MADDatabase *)database {
	[[NSNotificationCenter defaultCenter] removeObserver: self
													name: MADNotificationDidReadRowsName
												  object: nil];
}

- (void)operationDidFinish:(NSOperation *)operation withErrors:(NSArray<NSError *> *)errors {
	if (errors.count > 0) {
		for (NSError *error in errors) {
			os_log_error(GetDesignerLog(), "%s: %@", __PRETTY_FUNCTION__, error);
		}
	}
}

@end
