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

#import <Foundation/NSArray.h>

@interface MADOperationRefreshReload ()

	@property (nonatomic, readwrite, weak) MADocument *document;
	@property (nonatomic, readwrite, strong) MADOperationGetCredentials *getCredentials;
	@property (nonatomic, readwrite, assign) BOOL completedSuccessfully;
	@property (nonatomic, readwrite, strong) id /* UIViewController * */ <MADOperationRefreshReloadProtocol> viewController;
	@property (nonatomic, readwrite, strong) MADDatabaseConnection *databaseConnection;
	@property (atomic) NSUInteger latestRecordCount;
	@property (atomic, assign) BOOL updatePending;
	@property (nonatomic, strong) dispatch_queue_t updateQueue;

@end

@implementation MADOperationRefreshReload {
	NSUInteger _skipCount, _displayCount;
}

- (void)dealloc {
	_updateQueue = NULL;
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
		_databaseConnection = databaseConnection;
		_viewController = viewController;
		_document = document;
		_completedSuccessfully = NO;
		_updateQueue = dispatch_queue_create("com.mad.designer.updateQueue", DISPATCH_QUEUE_SERIAL);
	}
	return self;
}

- (void)execute {
	if (self.cancelled) {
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
	
	MADRefreshOperationReload *reload = [[MADRefreshOperationReload alloc] initWithDocument: document
																			 viewController: (NSObject <MADOperationRefreshReloadProtocol> *)_viewController];
	[reload addDependency:refresh];
	
	NSArray <__kindof NSOperation *> *operations = [[NSArray alloc] initWithObjects: getCredentials, initializeMainDataTable, initialize, reload, refresh, nil];
		
	MADOperationRefreshReload * __weak wself = self;
	NSBlockOperation *finishingOperation = [NSBlockOperation blockOperationWithBlock:^{
		MADOperationRefreshReload *sself = wself;
		MADocument *sdocument = sself.document;
		[sself ignoreDatabase:sdocument.database];
		[sself updateNumberOfRecords:sdocument.numberOfResults];
		sself.viewController = nil;
		sself.databaseConnection = nil;
		sself.completedSuccessfully = YES;
		
		if ([refresh.errors count] > 0) {
			for (NSError *error in refresh.errors) {
				os_log_info(GetDesignerLog(), "%s: Finish error: %@", __PRETTY_FUNCTION__, error);
			}
			[sself finishWithError:[[refresh.errors firstObject] copy]];
			return;
		}
		if ([reload.errors count] > 0) {
			for (NSError *error in reload.errors) {
				os_log_info(GetDesignerLog(), "%s: Finish error: %@", __PRETTY_FUNCTION__, error);
			}
		}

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
			NSUInteger count = 0;
			for (MADQLExecutionRecord *record in trace) {
				if (record.nodeKind == MADQLBoundNodeKindSourceLocal && record.sourceName.length > 0) {
					count += record.rowsMaterialized;
				}
			}
			doc.refreshed = YES;
			dispatch_async(dispatch_get_main_queue(), ^{
				[sself updateNumberOfRecords: count];
			});
		} else {
			refreshError = error ?: [NSError errorWithDomain: MADOperationRefreshErrorDomain
														 code: MADOperationRefreshErrorExecute
													 userInfo: @{ NSLocalizedDescriptionKey: NSLocalizedString(@"Could not refresh report data. Check the query and database connection settings.", @"Error: the report refresh failed with no more specific reason.") }];
		}
	}];

	MADRefreshOperationReload *reload = [[MADRefreshOperationReload alloc] initWithDocument: document
																			viewController: (NSObject <MADOperationRefreshReloadProtocol> *)_viewController];
	[reload addDependency: refresh];

	NSBlockOperation *finishingOperation = [NSBlockOperation blockOperationWithBlock:^{
		MADOperationRefreshReload *sself = wself;
		if (sself == nil) return;
		MADocument *sdocument = sself.document;
		[sself ignoreDatabase: sdocument.database];
		sself.viewController = nil;
		sself.databaseConnection = nil;
		if (refreshError != nil) {
			[sself finishWithError: refreshError];
			return;
		}
		sself.completedSuccessfully = YES;
		[sself finish];
	}];

	[self watchDatabase: document.database];
	self.getCredentials = getCredentials;
	[self addOperations: @[ getCredentials, refresh, reload ] finishingOperation: finishingOperation];
	[super execute];
}

- (void)reportDocumentDidReadRows:(NSNotification *)sender {
	NSNumber *rowNumber = sender.userInfo[MADDatabaseNumberOfRowsReadKey];
	[self updateNumberOfRecords:rowNumber.unsignedIntegerValue];
}

- (void)updateNumberOfRecords:(NSUInteger)numberOfRecords {
	// Store latest value atomically
	self.latestRecordCount = numberOfRecords;
	
	// Use serial queue for update management
	dispatch_async(self.updateQueue, ^{
		if (!self.updatePending) {
			self.updatePending = YES;
			
			// Immediate first update
			[self performUpdate];
			
			// Schedule deferred final update
			dispatch_async(dispatch_get_main_queue(), ^{
				if (self.updatePending) {
					[self performFinalUpdate];
				}
			});
		}
	});
}

- (void)performUpdate {
	self.updatePending = NO;
	NSUInteger currentCount = self.latestRecordCount;
	dispatch_async(dispatch_get_main_queue(), ^{
		[self.viewController operation:self updateRecordsRead:currentCount];
	});
}

- (void)performFinalUpdate {
	self.updatePending = NO;
	NSUInteger currentCount = self.latestRecordCount;
	dispatch_async(dispatch_get_main_queue(), ^{
		[self.viewController operation:self updateRecordsRead:currentCount];
	});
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
