//
//  MTArrayCached.m
//  MAD
//
//  Created by Michael Thomason on 7/4/14.
//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT
//

#import "MADArrayCaching.h"

#import "MADDatabaseConnectionSqlite3.h"
#import "MADQueryCacheAddColumn.h"

#import <MADSqlite3/sqlite3.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>
#import <MADSqlite3/MADQueryCacheDeleteAllFromTable.h>
#import <MADFoundation/MADCacheProtocol.h>
#import <MADFoundation/MADPrivateStorage.h>
#import <MADFoundation/MADDataColumn.h>
#import <MADDataStructures/MADIndex.h>
#import <MADSqlite3/MADQueryCacheSelectLimitOffsetParamaters.h>

#import <Foundation/NSFileManager.h>
#import <Foundation/NSURL.h>
#import <Foundation/NSException.h>
#import <Foundation/NSPropertyList.h>
#import <Foundation/NSData.h>
#import <Foundation/NSBundle.h>
#import <Foundation/NSSortDescriptor.h>
#import <Foundation/NSKeyedArchiver.h>
#import <Foundation/NSNull.h>
#import <Foundation/NSValue.h>
#import <Foundation/NSError.h>
#import <Foundation/NSOrderedSet.h>
#import <dispatch/dispatch.h>
#import <MADFoundation/madlog.h>
#import <MADFoundation/MADAggregateDiagnostics.h>

#include <stdlib.h>
#include <stdint.h>
#include <string.h>

static os_log_t caching_log;
NSString * const MTArrayCachedTableName = @"ac";
NSString * const MTArrayCachedColumnKey = @"ci";
NSString * const MTArrayCachedColumnValue = @"ck";
NSString * const MTArrayCachedExtension = @"madac";

// Selected from corrected Stage 3E.3B.4 measurements (see the layout-cache
// design record and evidence): smallest budget that keeps page revisits warm.
// Stage 3E.3B.4 corrected access-pattern experiments selected the smallest
// budget that retained every measured working set: 64 KiB per cache.  Larger
// budgets produced no additional hits on the corrected sequences, while 8 MiB
// raised peak footprint by up to ~9.6 MiB and lengthened eviction spikes.
const NSUInteger MADArrayCachingDefaultDecodedByteBudget = (NSUInteger)65536;
const NSUInteger MADArrayCachingMetadataBytesPerEntry = (NSUInteger)128;

// Versioned derived layout store namespace.  The v2 table names and the
// `_v2_<digest>` file suffix keep older readers from opening these records as
// legacy NSKeyedArchiver archives in table `ac`.
static NSString * const MADLayoutPagesTableName = @"layout_pages_v1";
static NSString * const MADLayoutManifestTableName = @"layout_manifest_v1";
static const uint32_t MADLayoutManifestFormatVersion = 1;

typedef NS_ENUM(short, MADObjectInitalized) {
	MADObjectInitalizedYes = 2,
	MADObjectInitalizedNo = 3,
	MADObjectInitalizedNotSets = 4,
};

#ifdef MAD_MTArrayCached_DEBUG
void sqliteCallbackFunc(void *foo, const char* statement);
void sqliteCallbackFunc(void *foo, const char* statement) {
	MTLogStatic(@"=> %s", statement);
}
#endif

@interface MADArrayCaching ()

	@property (nonatomic, strong, readwrite) MADDatabaseSqlite3 *database;
	@property (nonatomic, retain) NSSet <Class> *types;

	@property (nonatomic, copy, readwrite) NSString *identifier;
#if __APPLE__
	@property (nonatomic, copy, readwrite) dispatch_queue_t archivingQueue;
	@property (nonatomic, copy, readwrite) dispatch_queue_t unarchiveQueue;
#else
	// Dispatch objects are plain C pointers off Apple (os/object.h declines
	// ObjC support outside Darwin), so ARC cannot own one.
	@property (nonatomic, assign, readwrite) dispatch_queue_t archivingQueue;
	@property (nonatomic, assign, readwrite) dispatch_queue_t unarchiveQueue;
#endif

	@property (nonatomic, strong, readwrite) MADIndex *lastObjectSelected;

	@property (nonatomic, copy, readonly) NSURL *url;
	@property (nonatomic, readwrite, assign) MADArrayCachingState state;

- (BOOL)reopenDatabaseAtUrl:(NSURL *)url error:(NSError * _Nullable __autoreleasing *)error;
- (void)arrayResetLegacyRuntimeState;
- (void)layoutResetRuntimeState;
- (BOOL)addColumn:(MADDataColumn *)column
		   toTable:(NSString *)table
		columnName:(NSString *)columnName
	   createTable:(BOOL)create
			unique:(BOOL)unique
			 error:(NSError * _Nullable __autoreleasing *)error;

// Versioned derived layout store helpers.
- (BOOL)initializeLayoutDatabaseWithError:(NSError * _Nullable __autoreleasing *)error;
- (BOOL)layoutOpenDatabaseWithError:(NSError * _Nullable __autoreleasing *)error;
- (BOOL)layoutCreateSchemaWithError:(NSError * _Nullable __autoreleasing *)error;
- (BOOL)layoutValidateExistingStoreWithError:(NSError * _Nullable __autoreleasing *)error;
- (BOOL)layoutPrepareStatementsWithError:(NSError * _Nullable __autoreleasing *)error;
- (void)layoutFinalizeStatements;
- (void)layoutCloseDatabase;
- (void)layoutClearDecodedCache;
- (void)layoutStoreDecodedObject:(id)object forKey:(NSNumber *)key;
- (id _Nullable)layoutDecodedObjectForKey:(NSNumber *)key;
- (id _Nullable)layoutReadObjectAtIndex:(NSUInteger)index error:(NSError * _Nullable __autoreleasing *)error;
- (BOOL)layoutExecSQL:(const char *)sql error:(NSError * _Nullable __autoreleasing *)error;
- (uint64_t)layoutManifestChecksumForIdentityDigest:(NSString *)digest pageCount:(uint64_t)pageCount;
- (void)layoutSetBulkError:(NSError *)error;
- (NSError *)layoutErrorWithCode:(MADLayoutRecordErrorCode)code reason:(nullable NSString *)reason;

@end


// Managed cache directories produced by MADURLFactory live under the shared
// Caches root or an Apple app-group Cache container.  When namespace
// preparation fails the factory still returns a URL for document-only work,
// so the cache must verify or re-establish that directory before opening its
// SQLite file.  Caller-supplied temporary directories keep their contract.

static BOOL MADArrayCachingPrepareStorageDirectory(NSURL *fileURL, NSError **outError) {
	NSURL *parent = fileURL.URLByDeletingLastPathComponent;
	NSString *parentPath = parent.path;
	if (parentPath.length == 0) {
		if (outError != NULL) {
			*outError = [NSError errorWithDomain:MADPrivateStorageErrorDomain
											 code:MADPrivateStorageErrorInvalidPath
										 userInfo:@{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The array cache directory could not be resolved.", @"Error when an array cache file has no parent directory.") }];
		}
		return NO;
	}
	if ([MADPrivateStorage isCallerTemporaryPath: parentPath]) return YES;
	NSError *directoryError = nil;
	if (![MADPrivateStorage prepareManagedDirectoryAtURL:parent createIfMissing:YES error:&directoryError]) {
		if (outError != NULL) {
			*outError = directoryError ?: [NSError errorWithDomain:MADPrivateStorageErrorDomain
															  code:MADPrivateStorageErrorIO
														  userInfo:@{ NSLocalizedDescriptionKey:
				NSLocalizedString(@"The array cache directory could not be prepared privately.",
					@"Error when the array cache directory failed privacy preparation."),
				NSFilePathErrorKey: parentPath }];
		}
		return NO;
	}
	return YES;
}

@implementation MADArrayCaching {
	MADObjectInitalized _hasNumberOfRows;
	long long _numberOfRows;
	NSURL *_url;
	sqlite3_stmt *_statementInsert;
	sqlite3_stmt *_statementSelect;
	sqlite3_stmt *_statementCount;
	// Elements unarchived on first read, keyed by index, so a repeated read does not
	// pay the SQLite round-trip and the unarchive again.  NSNull marks "read, but nil".
	NSMutableDictionary <NSNumber *, id> *_cachedElements;

	// Versioned derived layout store state.
	BOOL _usesLayoutRecords;
	MADLayoutRecordKind _layoutRecordKind;
	NSString *_layoutIdentityDigest;
	uint64_t _layoutIdentityHash;
	NSUInteger _layoutDecodedBudget;
	NSMutableDictionary <NSNumber *, id> *_layoutDecodedElements;
	NSMutableOrderedSet <NSNumber *> *_layoutLRUOrder;
	NSMutableDictionary <NSNumber *, NSNumber *> *_layoutElementCosts;
	NSUInteger _layoutDecodedBytes;
	BOOL _layoutBulkOpen;
	BOOL _layoutBuildFailed;
	NSUInteger _layoutBulkCount;
	NSError *_bulkInsertError;
	sqlite3_stmt *_layoutSelectPage;
	sqlite3_stmt *_layoutInsertPage;
	sqlite3_stmt *_layoutInsertManifest;
}

@dynamic url;

+ (void)initialize {
	if (self == [MADArrayCaching self]) {
		NSString *name = NSStringFromClass([MADArrayCaching class]);
		caching_log = os_log_create("com.mad", name.UTF8String);
	}
}

- (void)dealloc {
	_lastObjectSelected = nil;
	if (_usesLayoutRecords) {
		[self layoutFinalizeStatements];
		_layoutDecodedElements = nil;
		_layoutLRUOrder = nil;
		_layoutElementCosts = nil;
		_layoutIdentityDigest = nil;
		_bulkInsertError = nil;
		return;
	}
	if (_statementInsert != NULL) {
		sqlite3_finalize(_statementInsert);
		sqlite3_finalize(_statementSelect);
		sqlite3_finalize(_statementCount);
		_statementCount = NULL;
		_statementInsert = NULL;
		_statementSelect = NULL;
	}
	//sqlite3_close_v2(_database.databaseHandle);
}

- (void)finalizeDatabase {
	if (_usesLayoutRecords) {
		[self layoutFinalizeStatements];
		[self layoutClearDecodedCache];
		_layoutBulkOpen = NO;
		_layoutBuildFailed = NO;
		_layoutBulkCount = 0;
		_bulkInsertError = nil;
		// Close the handle so a caller discarding scratch can remove its files
		// (Windows refuses to delete a file with an open handle).
		[self layoutCloseDatabase];
		return;
	}
	if (_statementInsert != NULL) { sqlite3_finalize(_statementInsert); _statementInsert = NULL; }
	if (_statementSelect != NULL) { sqlite3_finalize(_statementSelect); _statementSelect = NULL; }
	if (_statementCount != NULL) { sqlite3_finalize(_statementCount); _statementCount = NULL; }
	[_cachedElements removeAllObjects];
	_numberOfRows = 0;
	_hasNumberOfRows = MADObjectInitalizedNotSets;
	// Close the handle so a caller discarding scratch can remove its files
	// (Windows refuses to delete a file with an open handle).  The object is
	// only finalized when it is being discarded; endBulkInserts reopens instead.
	[self.database closeDatabaseConnectionIfOpen];
	self.database = nil;
}

- (instancetype _Nonnull)initWithIdentifier:(nonnull NSString *)identifier
							 cachedDelegate:(nonnull id <MADCacheProtocol>)cachedDelegate
									  types:(nonnull NSSet<Class> *)classes {
	// The identifier becomes the on-disk file name; an empty one cannot build
	// a URL and was the reachable nil case in -url.
	NSParameterAssert(identifier.length > 0);
	if (self = [super init]) {
		
		NSSet <Class> *types = [[NSSet alloc] initWithSet:classes];
		self.types = types;
		
		_state = MADArrayCachingStateInital;
		_hasNumberOfRows = MADObjectInitalizedNotSets;
		_numberOfRows = 0;
		
		NSAssert(cachedDelegate != nil, @"We need delegate to get cache location.");
		
		_archivingQueue = dispatch_queue_create("MADArrayCachingQueue", DISPATCH_QUEUE_SERIAL);
		_unarchiveQueue = dispatch_queue_create("MADArrayCachingQueueReader", DISPATCH_QUEUE_SERIAL);
		_statementCount = NULL;
		_statementInsert = NULL;
		_statementSelect = NULL;
		
		_identifier = [identifier copy];
		_cachedDelegate = cachedDelegate;
		_cachedElements = [NSMutableDictionary dictionary];
	}
	return self;
}

- (instancetype)initWithIdentifier:(nonnull NSString *)identifier
					cachedDelegate:(nonnull id <MADCacheProtocol>)cachedDelegate
							 types:(nonnull NSSet<Class> *)classes
						recordKind:(MADLayoutRecordKind)recordKind
					identityDigest:(nonnull NSString *)identityDigest
				 decodedByteBudget:(NSUInteger)decodedByteBudget {
	NSParameterAssert(identifier.length > 0);
	NSParameterAssert(identityDigest.length == 64);
	for (NSUInteger i = 0; i < identityDigest.length; i++) {
		unichar c = [identityDigest characterAtIndex:i];
		BOOL hex = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f');
		NSParameterAssert(hex);
		(void)hex;
	}
	NSParameterAssert(recordKind == MADLayoutRecordKindRowIDs || recordKind == MADLayoutRecordKindSections);
	if (self = [super init]) {
		_types = [[NSSet alloc] initWithSet:classes];
		_state = MADArrayCachingStateInital;
		_hasNumberOfRows = MADObjectInitalizedNotSets;
		_numberOfRows = 0;
		NSAssert(cachedDelegate != nil, @"We need delegate to get cache location.");
		_archivingQueue = dispatch_queue_create("MADArrayCachingQueue", DISPATCH_QUEUE_SERIAL);
		_unarchiveQueue = dispatch_queue_create("MADArrayCachingQueueReader", DISPATCH_QUEUE_SERIAL);
		_statementCount = NULL;
		_statementInsert = NULL;
		_statementSelect = NULL;
		_identifier = [identifier copy];
		_cachedDelegate = cachedDelegate;
		_cachedElements = [NSMutableDictionary dictionary];
		_usesLayoutRecords = YES;
		_layoutRecordKind = recordKind;
		_layoutIdentityDigest = [identityDigest copy];
		_layoutIdentityHash = MADLayoutRecordHashIdentityString(identityDigest);
		_layoutDecodedBudget = decodedByteBudget;
		_layoutDecodedElements = [NSMutableDictionary dictionary];
		_layoutLRUOrder = [NSMutableOrderedSet orderedSet];
		_layoutElementCosts = [NSMutableDictionary dictionary];
		_layoutDecodedBytes = 0;
		_layoutBulkOpen = NO;
		_layoutBuildFailed = NO;
		_layoutBulkCount = 0;
		_bulkInsertError = nil;
		_layoutSelectPage = NULL;
		_layoutInsertPage = NULL;
		_layoutInsertManifest = NULL;
	}
	return self;
}

static NSError *MADArrayCachingInitializationErrorWithUnderlying(NSInteger code,
																   NSString *description,
																   NSError *underlying);

- (BOOL)reopenDatabaseAtUrl:(NSURL *)url error:(NSError * _Nullable __autoreleasing *)error {
	if (url == nil) {
		NSError *failure = MADArrayCachingInitializationError(MADDatabaseSqlite3ErrorFileNotFound,
			NSLocalizedString(@"The cached row database could not be opened.", @"Error when the array cache location could not be resolved."));
		if (error != NULL) *error = failure;
		return NO;
	}
	NSError *privacyError = nil;
	BOOL directoryOK = MADArrayCachingPrepareStorageDirectory(url, &privacyError);
	if (!directoryOK || ![MADPrivateStorage prepareManagedFileAtURL: url
													   createIfMissing: YES
																 error: &privacyError]) {
		NSError *failure = MADArrayCachingInitializationErrorWithUnderlying(
			MADDatabaseSqlite3ErrorConnectFailed,
			privacyError.localizedDescription ?: NSLocalizedString(@"The cached row database could not be opened.",
				@"Error when the array cache database could not be initialized."),
			privacyError);
		if (error != NULL) *error = failure;
		return NO;
	}
	MADDatabaseConnection *databaseConnection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:url];
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	[database setDatabaseConnection:databaseConnection];
	NSError *openError = nil;
	BOOL opened = [database openDatabaseWithFlags:(SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE |
													SQLITE_OPEN_SHAREDCACHE | SQLITE_OPEN_FULLMUTEX)
											error:&openError];
	if (!opened) {
		[database closeDatabaseConnectionIfOpen];
		if (error != NULL) *error = openError ?: MADArrayCachingInitializationError(
			MADDatabaseSqlite3ErrorConnectFailed,
			NSLocalizedString(@"The cached row database could not be opened.", @"Error when the array cache database could not be initialized."));
		return NO;
	}

#ifdef MAD_MTArrayCached_DEBUG
	sqlite3_trace(database.databaseHandle, sqliteCallbackFunc, NULL);
#endif
	self.database = database;
	return YES;
}

static NSError *MADArrayCachingInitializationError(NSInteger code, NSString *description) {
	return [NSError errorWithDomain:MADDatabaseSqlite3ErrorDomain
							   code:code
						   userInfo:@{ NSLocalizedDescriptionKey: description ?: NSLocalizedString(@"The cached row database could not be opened.", @"Error when the array cache database could not be initialized.") }];
}

static NSError *MADArrayCachingInitializationErrorWithUnderlying(NSInteger code,
																   NSString *description,
																   NSError *underlying) {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionaryWithObject:
		description ?: NSLocalizedString(@"The cached row database could not be opened.",
			@"Error when the array cache database could not be initialized.")
																   forKey: NSLocalizedDescriptionKey];
	if (underlying != nil) userInfo[NSUnderlyingErrorKey] = underlying;
	return [NSError errorWithDomain: MADDatabaseSqlite3ErrorDomain code: code userInfo: userInfo];
}

- (void)arrayResetLegacyRuntimeState {
	if (_statementInsert != NULL) { sqlite3_finalize(_statementInsert); _statementInsert = NULL; }
	if (_statementSelect != NULL) { sqlite3_finalize(_statementSelect); _statementSelect = NULL; }
	if (_statementCount != NULL) { sqlite3_finalize(_statementCount); _statementCount = NULL; }
	if (self.database != nil) {
		[self.database closeDatabaseConnectionIfOpen];
		self.database = nil;
	}
	[_cachedElements removeAllObjects];
	_numberOfRows = 0;
	_hasNumberOfRows = MADObjectInitalizedNotSets;
}

- (void)layoutResetRuntimeState {
	[self layoutFinalizeStatements];
	[self layoutClearDecodedCache];
	if (self.database != nil) {
		[self.database closeDatabaseConnectionIfOpen];
		self.database = nil;
	}
	_layoutBulkOpen = NO;
	_layoutBuildFailed = NO;
	_layoutBulkCount = 0;
	_numberOfRows = 0;
	_hasNumberOfRows = MADObjectInitalizedNotSets;
}

#if defined(MAD_TEST_HOOKS)
static BOOL MADArrayCachingTestFailureHooked(NSString *identifier) {
	const char *hook = getenv("MAD_TEST_FAIL_ARRAY_CACHE_INIT");
	if (hook == NULL || hook[0] == '\0') return NO;
	if (strstr(hook, "all") != NULL) return YES;
	if (strstr(hook, "index") != NULL && [identifier rangeOfString:@"ih"].location != NSNotFound) return YES;
	if (strstr(hook, "layout") != NULL && [identifier rangeOfString:@"lh"].location != NSNotFound) return YES;
	return NO;
}
#endif

- (BOOL)initializeDatabaseWithError:(NSError * _Nullable __autoreleasing *)error {
	self.state = MADArrayCachingStateLoading;
	_bulkInsertError = nil;
#if defined(MAD_TEST_HOOKS)
	if (getenv("MAD_TEST_THROW_ARRAY_CACHE_INIT") != NULL) {
		@throw [NSException exceptionWithName: @"MADTestInjectedException"
									   reason: @"Injected array cache initialization exception."
									 userInfo: nil];
	}
	if (MADArrayCachingTestFailureHooked(self.identifier)) {
		self.state = MADArrayCachingStateUnknown;
		NSError *failure = MADArrayCachingInitializationError(MADDatabaseSqlite3ErrorConnectFailed,
			NSLocalizedString(@"The report could not be rendered.", @"Error when array cache initialization is injected to fail."));
		[self layoutSetBulkError:failure];
		if (error != NULL) *error = failure;
		return NO;
	}
#endif
	if (_usesLayoutRecords) {
		return [self initializeLayoutDatabaseWithError:error];
	}
	// A reinitialization never keeps the previous connection or statements.
	[self arrayResetLegacyRuntimeState];
	NSURL *url = [self url];
	if (url == nil) {
		self.state = MADArrayCachingStateUnknown;
		NSError *failure = MADArrayCachingInitializationError(MADDatabaseSqlite3ErrorFileNotFound,
			NSLocalizedString(@"The cached row database could not be opened.", @"Error when the array cache location could not be resolved."));
		[self layoutSetBulkError:failure];
		if (error != NULL) *error = failure;
		return NO;
	}
	NSError *openError = nil;
	if (![self reopenDatabaseAtUrl: url error: &openError]) {
		[self arrayResetLegacyRuntimeState];
		self.state = MADArrayCachingStateUnknown;
		NSError *failure = openError ?: MADArrayCachingInitializationError(MADDatabaseSqlite3ErrorConnectFailed,
			NSLocalizedString(@"The cached row database could not be opened.", @"Error when the array cache database could not be initialized."));
		[self layoutSetBulkError:failure];
		if (error != NULL) *error = failure;
		return NO;
	}
	if (![self.database tableExist:MTArrayCachedTableName]) {
		MADDataColumn *columnKey = [[MADDataColumn alloc] initWithIdentifier:MTArrayCachedColumnKey];
		columnKey.type = MADDataTypeInteger;
		columnKey.primaryKey = YES;
		columnKey.notNull = YES;
		columnKey.autoIncrement = NO;

		NSError *columnError = nil;
		if (![self addColumn: columnKey toTable: MTArrayCachedTableName
				  columnName: columnKey.identifier
				 createTable: YES
					  unique: NO
					   error: &columnError]) {
			[self arrayResetLegacyRuntimeState];
			self.state = MADArrayCachingStateUnknown;
			NSError *failure = columnError ?: MADArrayCachingInitializationError(MADDatabaseSqlite3ErrorExecuteFailed,
				NSLocalizedString(@"The cached row database could not be opened.", @"Error when the array cache table could not be created."));
			[self layoutSetBulkError:failure];
			if (error != NULL) *error = failure;
			return NO;
		}

		MADDataColumn *columnValue = [[MADDataColumn alloc] initWithIdentifier:MTArrayCachedColumnValue];
		columnValue.type = MADDataTypeBlob;
		columnValue.primaryKey = NO;
		columnValue.notNull = YES;
		columnValue.autoIncrement = NO;

		if (![self addColumn: columnValue
					   toTable: MTArrayCachedTableName
					columnName: columnValue.identifier
					createTable: NO
						unique: NO
						 error: &columnError]) {
			[self arrayResetLegacyRuntimeState];
			self.state = MADArrayCachingStateUnknown;
			NSError *failure = columnError ?: MADArrayCachingInitializationError(MADDatabaseSqlite3ErrorExecuteFailed,
				NSLocalizedString(@"The cached row database could not be opened.", @"Error when the array cache table could not be created."));
			[self layoutSetBulkError:failure];
			if (error != NULL) *error = failure;
			return NO;
		}

		_numberOfRows = 0;
		self.state = MADArrayCachingStateEmpty;
	} else {
		self.state = MADArrayCachingStateLoaded;
	}
	if (![self prepareStatements]) {
		[self arrayResetLegacyRuntimeState];
		self.state = MADArrayCachingStateUnknown;
		NSError *failure = MADArrayCachingInitializationError(MADDatabaseSqlite3ErrorExecuteFailed,
			NSLocalizedString(@"The cached row database could not be opened.", @"Error when the array cache statements could not be prepared."));
		[self layoutSetBulkError:failure];
		if (error != NULL) *error = failure;
		return NO;
	}
	_numberOfRows = 0;
	_hasNumberOfRows = MADObjectInitalizedNo;
	_bulkInsertError = nil;
	return YES;
}

- (void)beginBulkInserts {
	if (_usesLayoutRecords) {
		_layoutBulkOpen = NO;
		_layoutBuildFailed = NO;
		_layoutBulkCount = 0;
		_bulkInsertError = nil;
		[self layoutClearDecodedCache];
		NSError *error = nil;
		if (![self layoutExecSQL:"BEGIN IMMEDIATE;" error:&error]) {
			_layoutBuildFailed = YES;
			[self layoutSetBulkError:error];
			return;
		}
		_layoutBulkOpen = YES;
		return;
	}
	// Legacy cache: a new bulk build starts from a clean count/cache and
	// records the first failure if the connection is no longer usable.
	_bulkInsertError = nil;
	if (self.database == nil || self.database.databaseHandle == NULL) {
		NSError *failure = MADArrayCachingInitializationError(MADDatabaseSqlite3ErrorConnectFailed,
			NSLocalizedString(@"The cached row database could not be opened.", @"Error when the array cache database is not usable."));
		[self layoutSetBulkError:failure];
		self.state = MADArrayCachingStateUnknown;
		return;
	}
	[_cachedElements removeAllObjects];
	_numberOfRows = 0;
	_hasNumberOfRows = MADObjectInitalizedYes;
	self.state = MADArrayCachingStateEmpty;
	[self.database beginBulkInsert];
}

- (void)endBulkInserts {
	if (_usesLayoutRecords) {
		if (!_layoutBulkOpen) {
			if (_layoutBuildFailed && _bulkInsertError == nil) {
				[self layoutSetBulkError:[self layoutErrorWithCode:MADLayoutRecordErrorStoreWrite reason:nil]];
			}
			return;
		}
		BOOL ok = !_layoutBuildFailed;
		NSError *error = nil;
		if (ok) {
			uint64_t checksum = [self layoutManifestChecksumForIdentityDigest:_layoutIdentityDigest pageCount:(uint64_t)_layoutBulkCount];
			if (_layoutInsertManifest == NULL) {
				error = [self layoutErrorWithCode:MADLayoutRecordErrorStoreSchema reason:nil];
				ok = NO;
			} else {
				sqlite3_reset(_layoutInsertManifest);
				sqlite3_clear_bindings(_layoutInsertManifest);
				int bindResult = sqlite3_bind_int(_layoutInsertManifest, 1, (int)MADLayoutManifestFormatVersion);
				if (bindResult == SQLITE_OK) bindResult = sqlite3_bind_int(_layoutInsertManifest, 2, (int)_layoutRecordKind);
				if (bindResult == SQLITE_OK) bindResult = sqlite3_bind_text(_layoutInsertManifest, 3, _layoutIdentityDigest.UTF8String ?: "", -1, SQLITE_TRANSIENT);
				if (bindResult == SQLITE_OK) bindResult = sqlite3_bind_int64(_layoutInsertManifest, 4, (sqlite3_int64)_layoutBulkCount);
				if (bindResult == SQLITE_OK) bindResult = sqlite3_bind_int(_layoutInsertManifest, 5, 1);
				if (bindResult == SQLITE_OK) bindResult = sqlite3_bind_int64(_layoutInsertManifest, 6, (sqlite3_int64)checksum);
				int stepResult = bindResult == SQLITE_OK ? sqlite3_step(_layoutInsertManifest) : bindResult;
				sqlite3_reset(_layoutInsertManifest);
				sqlite3_clear_bindings(_layoutInsertManifest);
				if (stepResult != SQLITE_DONE) {
					error = [self layoutErrorWithCode:MADLayoutRecordErrorStoreWrite reason:nil];
					ok = NO;
				}
			}
		}
		if (ok) {
			if (![self layoutExecSQL:"COMMIT;" error:&error]) {
				[self layoutExecSQL:"ROLLBACK;" error:NULL];
				ok = NO;
			}
		} else {
			[self layoutExecSQL:"ROLLBACK;" error:NULL];
		}
		if (ok) {
			_numberOfRows = (long long)_layoutBulkCount;
			_hasNumberOfRows = MADObjectInitalizedYes;
			self.state = _layoutBulkCount > 0 ? MADArrayCachingStateLoaded : MADArrayCachingStateEmpty;
			[self layoutClearDecodedCache];
		} else if (error != nil && _bulkInsertError == nil) {
			_bulkInsertError = error;
		} else if (_bulkInsertError == nil) {
			[self layoutSetBulkError:[self layoutErrorWithCode:MADLayoutRecordErrorStoreWrite reason:nil]];
		}
		_layoutBulkOpen = NO;
		_layoutBuildFailed = NO;
		_layoutBulkCount = 0;
		return;
	}
	// Legacy cache: finish the driver transaction, finalize our statements
	// before the driver closes its handle, then reopen and prepare statements.
	// Both results are checked and recorded; a failure leaves no stale
	// connection, row count, cached object or successful state.
	if (_statementInsert != NULL) { sqlite3_finalize(_statementInsert); _statementInsert = NULL; }
	if (_statementSelect != NULL) { sqlite3_finalize(_statementSelect); _statementSelect = NULL; }
	if (_statementCount != NULL) { sqlite3_finalize(_statementCount); _statementCount = NULL; }
	if (self.database != nil) {
		[self.database endBulkInsert];
		self.database = nil;
	}
	NSURL *url = [self url];
	NSError *reopenError = nil;
	if (url == nil || ![self reopenDatabaseAtUrl: url error: &reopenError]) {
		NSError *failure = reopenError ?: MADArrayCachingInitializationError(MADDatabaseSqlite3ErrorFileNotFound,
			NSLocalizedString(@"The cached row database could not be opened.", @"Error when the array cache location could not be resolved."));
		[self layoutSetBulkError:failure];
		[self arrayResetLegacyRuntimeState];
		self.state = MADArrayCachingStateUnknown;
		return;
	}
	if (![self prepareStatements]) {
		NSError *failure = MADArrayCachingInitializationError(MADDatabaseSqlite3ErrorExecuteFailed,
			NSLocalizedString(@"The cached row database could not be opened.", @"Error when the array cache statements could not be prepared."));
		[self layoutSetBulkError:failure];
		[self arrayResetLegacyRuntimeState];
		self.state = MADArrayCachingStateUnknown;
		return;
	}
	[_cachedElements removeAllObjects];
	_hasNumberOfRows = MADObjectInitalizedYes;
	self.state = _numberOfRows > 0 ? MADArrayCachingStateLoaded : MADArrayCachingStateEmpty;

}

- (void)abortBulkInserts {
	if (_usesLayoutRecords) {
		if (_layoutBulkOpen) {
			_layoutBuildFailed = YES;
			if (_bulkInsertError == nil) {
				[self layoutSetBulkError:[self layoutErrorWithCode:MADLayoutRecordErrorStoreWrite reason:nil]];
			}
		}
		return;
	}
	// The legacy archive path has no transaction rollback.  The matching
	// -endBulkInserts finishes the batch so the connection is not left mid-transaction.
}

- (BOOL)prepareStatements {
	BOOL ok = [self prepareStatementInsert];
	if (ok) ok = [self prepareStatementSelect];
	if (ok) ok = [self prepareStatementCount];
	if (!ok) {
		if (_statementInsert != NULL) { sqlite3_finalize(_statementInsert); _statementInsert = NULL; }
		if (_statementSelect != NULL) { sqlite3_finalize(_statementSelect); _statementSelect = NULL; }
		if (_statementCount != NULL) { sqlite3_finalize(_statementCount); _statementCount = NULL; }
	}
	return ok;
}

- (BOOL)prepareStatementInsert {
	NSString *queryString = [[NSString alloc] initWithFormat: @"INSERT INTO %@ (%@, %@) VALUES (?1, ?2);",
															  MTArrayCachedTableName,
															  MTArrayCachedColumnKey,
															  MTArrayCachedColumnValue];
	if (_statementInsert != NULL) {
		sqlite3_finalize(_statementInsert);
		_statementInsert = NULL;
	}
	__block BOOL success = YES;
	if (_statementInsert == NULL) {
		MADDatabaseSqlite3 *database = self.database;
		if (database == nil || database->_database == NULL) return NO;
		__block sqlite3_stmt *stmt_insert = _statementInsert;
		void (^prepareBlock)(void) = ^{
			@autoreleasepool {
				int prepare_result = sqlite3_prepare_v2(database->_database, queryString.UTF8String, -1, &stmt_insert, NULL);
				success = prepare_result == SQLITE_OK;
				if (!success) {
					if (database->_database != NULL) {
						os_log_error(caching_log, "sqlite3_prepare_v2 failed (%s).", (char *)sqlite3_errmsg(database->_database));
					}
					if (stmt_insert != NULL) {
						sqlite3_finalize(stmt_insert);
						stmt_insert = NULL;
					}
				}
			}
		};
		if (self.archivingQueue != nil) {
			dispatch_sync(self.archivingQueue, prepareBlock);
		} else {
			prepareBlock();
		}
		_statementInsert = stmt_insert;
	}
	return success;
}

- (BOOL)prepareStatementSelect {
	NSString *queryString = [[NSString alloc] initWithFormat: @"SELECT %@ FROM %@ WHERE %@ = ? LIMIT 1  OFFSET 0;",
															  MTArrayCachedColumnValue,
															  MTArrayCachedTableName,
															  MTArrayCachedColumnKey];
	if (_statementSelect != NULL) {
		sqlite3_finalize(_statementSelect);
		_statementSelect = NULL;
	}
	BOOL success = YES;
	if (_statementSelect == NULL) {
		MADDatabaseSqlite3 *database = self.database;
		if (database == nil || database->_database == NULL) return NO;
		int prepare_result = sqlite3_prepare_v2(database->_database, queryString.UTF8String, -1,
									 &_statementSelect, NULL);
		success = prepare_result == SQLITE_OK;
		if (!success) {
			os_log_error(caching_log, "sqlite3_prepare_v2 failed (%s).", (char *)sqlite3_errmsg(database->_database));
			if (_statementSelect != NULL) {
				sqlite3_finalize(_statementSelect);
				_statementSelect = NULL;
			}
		}
	}
	return success;

}

- (BOOL)prepareStatementCount {
	NSString *queryString = [[NSString alloc] initWithFormat: @"SELECT %@ FROM %@ ORDER BY %@ DESC LIMIT 1 OFFSET 0;",
															  MTArrayCachedColumnKey,
															  MTArrayCachedTableName,
															  MTArrayCachedColumnKey];
	if (_statementCount != NULL) {
		sqlite3_finalize(_statementCount);
		_statementCount = NULL;
	}
	BOOL success = YES;
	if (_statementCount == NULL) {
		MADDatabaseSqlite3 *database = self.database;
		if (database == nil || database->_database == NULL) return NO;
		int prepare_result = sqlite3_prepare_v2(database->_database, queryString.UTF8String, -1, &_statementCount, NULL);
		success = prepare_result == SQLITE_OK;
		if (!success) {
			os_log_error(caching_log, "sqlite3_prepare_v2 failed (%s).", (char *)sqlite3_errmsg(database->_database));
			if (_statementCount != NULL) {
				sqlite3_finalize(_statementCount);
				_statementCount = NULL;
			}
		}
	}
	return success;
}

- (NSURL *)url {
	NSURL *cachedArrayDirectories = [self.cachedDelegate cachedFilesDirectory];
	NSString *baseName = self.identifier;
	if (_usesLayoutRecords) {
		// Isolated versioned namespace: older readers construct `<identifier>.madac`
		// and can never open or interpret these records as legacy archives.
		baseName = [[NSString alloc] initWithFormat:@"%@_v2_%@", self.identifier, _layoutIdentityDigest];
	}
	NSString *fileName = [baseName stringByAppendingPathExtension:@"madac"];
	if (fileName == nil) return nil;
	_url = [cachedArrayDirectories URLByAppendingPathComponent:fileName isDirectory:NO];
	return _url;
}

- (BOOL)addColumn:(MADDataColumn *)column
		   toTable:(NSString *)table
		columnName:(NSString *)columnName
	   createTable:(BOOL)create
			unique:(BOOL)unique
			 error:(NSError * _Nullable __autoreleasing *)error {
	NSString *columnAffinity = [MADDatabaseSqlite3 sqlite3NativeType:column.type];
	MADQueryCacheAddColumn *queryCacheAddColumn = [[MADQueryCacheAddColumn alloc] initWithTableName: table
																						 columnName: columnName
																							 column: column
																						createTable: create
																				   uniqueColumnHack: unique
																					 columnAffinity: columnAffinity];
	NSError *executeError = nil;
	BOOL success = [self.database executeQuery:queryCacheAddColumn withError:&executeError];
	if (!success) {
		if (error != NULL) {
			*error = executeError ?: MADArrayCachingInitializationError(MADDatabaseSqlite3ErrorExecuteFailed,
				NSLocalizedString(@"The cached row database could not be opened.", @"Error when the array cache table could not be created."));
		}
		os_log_error(caching_log, "Error: %@", error != NULL ? *error : executeError);
	}
	return success;
}

- (void)addObject:(id _Nonnull)object {
	_lastObjectSelected = nil;
	NSAssert(object != nil, @"Need an object.");
	if (_usesLayoutRecords) {
		if (!_layoutBulkOpen) {
			_layoutBuildFailed = YES;
			if (_bulkInsertError == nil) {
				[self layoutSetBulkError:[self layoutErrorWithCode:MADLayoutRecordErrorNotInTransaction reason:nil]];
			}
			return;
		}
		if (_layoutBuildFailed) return;
		if (_layoutBulkCount > (NSUInteger)INT64_MAX) {
			_layoutBuildFailed = YES;
			[self layoutSetBulkError:[self layoutErrorWithCode:MADLayoutRecordErrorCountOverflow reason:nil]];
			return;
		}
		uint64_t pageIndex = (uint64_t)_layoutBulkCount;
		MADArrayCaching *cache = self;
		dispatch_sync(self.archivingQueue, ^{
			@autoreleasepool {
				NSError *encodeError = nil;
				NSData *record = nil;
				if (cache->_layoutRecordKind == MADLayoutRecordKindRowIDs) {
					record = MADLayoutRecordEncodeRowIDs(object, pageIndex, cache->_layoutIdentityHash, &encodeError);
				} else {
					record = MADLayoutRecordEncodeSections(object, pageIndex, cache->_layoutIdentityHash, &encodeError);
				}
				if (record == nil) {
					cache->_layoutBuildFailed = YES;
					if (encodeError != nil) [cache layoutSetBulkError:encodeError];
					return;
				}
				MAD_AGGREGATE_DIAG_INC(MADDiag_layout_record_encodes);
				if (cache->_layoutInsertPage == NULL) {
					cache->_layoutBuildFailed = YES;
					[cache layoutSetBulkError:[cache layoutErrorWithCode:MADLayoutRecordErrorStoreSchema reason:nil]];
					return;
				}
				sqlite3_stmt *statement = cache->_layoutInsertPage;
				sqlite3_reset(statement);
				sqlite3_clear_bindings(statement);
				if (record.length > (NSUInteger)INT_MAX) {
					cache->_layoutBuildFailed = YES;
					[cache layoutSetBulkError:[cache layoutErrorWithCode:MADLayoutRecordErrorCountOverflow reason:nil]];
					return;
				}
				int bindResult = sqlite3_bind_int64(statement, 1, (sqlite3_int64)pageIndex);
				if (bindResult == SQLITE_OK) bindResult = sqlite3_bind_int(statement, 2, (int)cache->_layoutRecordKind);
				if (bindResult == SQLITE_OK) bindResult = sqlite3_bind_blob(statement, 3, record.bytes, (int)record.length, SQLITE_TRANSIENT);
				int stepResult = bindResult == SQLITE_OK ? sqlite3_step(statement) : bindResult;
				sqlite3_reset(statement);
				sqlite3_clear_bindings(statement);
				if (stepResult != SQLITE_DONE) {
					cache->_layoutBuildFailed = YES;
					[cache layoutSetBulkError:[cache layoutErrorWithCode:MADLayoutRecordErrorStoreWrite reason:nil]];
					return;
				}
			}
		});
		if (!_layoutBuildFailed) {
			_layoutBulkCount++;
		}
		return;
	}
	if (_bulkInsertError != nil || self.database == nil || _statementInsert == NULL) {
		NSError *failure = _bulkInsertError ?: MADArrayCachingInitializationError(MADDatabaseSqlite3ErrorExecuteFailed,
			NSLocalizedString(@"The cached row database could not be opened.", @"Error when the array cache database is not usable."));
		[self layoutSetBulkError:failure];
		self.state = MADArrayCachingStateUnknown;
		return;
	}
	long long numberOfRows = _numberOfRows;
	sqlite3_stmt *statementInsert = _statementInsert;
	id objectToAdd = object;
	dispatch_sync(self.archivingQueue, ^{
		//NSData *data = [NSKeyedArchiver archivedDataWithRootObject:objectToAdd];
		NSError *error = nil;
#if __APPLE__
		NSData *data = [NSKeyedArchiver archivedDataWithRootObject:objectToAdd requiringSecureCoding:YES error:&error];
#else
		// GNUstep has no secure coding: the strict archive is nil and the cache
		// could store nothing.  The permissive archive is the same coder without
		// the hardening, which is what the .madac cache needs to function off
		// Apple (the toolchain probe records the gap).
		NSData *data = [NSKeyedArchiver archivedDataWithRootObject:objectToAdd requiringSecureCoding:NO error:&error];
#endif
		if (error != nil) {
			os_log_error(caching_log, "NSKeyedArchiver Error: %@", error.localizedDescription);
		}
		int bind_result = sqlite3_bind_int(statementInsert, 1, (int)numberOfRows);
		NSAssert(bind_result == SQLITE_OK, @"Error: '%s'.", __PRETTY_FUNCTION__);
		bind_result = sqlite3_bind_blob(statementInsert, 2, data.bytes, (int)data.length, SQLITE_STATIC);
		NSAssert(bind_result == SQLITE_OK, @"Error: '%s'.", __PRETTY_FUNCTION__);
		bind_result = sqlite3_step(statementInsert);
		NSAssert((bind_result == SQLITE_OK) || (bind_result == SQLITE_ROW) || (bind_result == SQLITE_DONE), @"Error: '%s'.", __PRETTY_FUNCTION__);
		if (bind_result == SQLITE_DONE) {
			sqlite3_reset(statementInsert);
			sqlite3_clear_bindings(statementInsert);
		}
	});
	_hasNumberOfRows = MADObjectInitalizedYes;
	++_numberOfRows;
}

- (id)objectAtIndexedSubscript:(NSUInteger)index { return [self objectAtIndex: index]; }

- (id)objectAtIndex:(NSUInteger)index {
	id result = nil;
	[self objectAtIndex:index object:&result error:NULL];
	return result;
}

- (BOOL)objectAtIndex:(NSUInteger)index
				 object:(id _Nullable __autoreleasing * _Nullable)outObject
				  error:(NSError * _Nullable __autoreleasing *)error {
	if (outObject != NULL) *outObject = nil;
	if (error != NULL) *error = nil;
	if (_usesLayoutRecords) {
		if (self.state == MADArrayCachingStateUnknown) {
			NSError *failure = _bulkInsertError ?: [self layoutErrorWithCode:MADLayoutRecordErrorStoreRead reason:nil];
			if (error != NULL) *error = failure;
			return NO;
		}
		if (index >= self.count) return YES;
		NSNumber *key = @(index);
		id cached = [self layoutDecodedObjectForKey:key];
		if (cached != nil) {
			MADIndex *idx = [[MADIndex alloc] initWithIndex:index andObject:cached];
			self.lastObjectSelected = idx;
			if (outObject != NULL) *outObject = cached;
			return YES;
		}
		NSError *readError = nil;
		id result = [self layoutReadObjectAtIndex:index error:&readError];
		if (result == nil) {
			if (readError == nil) readError = [self layoutErrorWithCode:MADLayoutRecordErrorStoreRead reason:nil];
			MAD_AGGREGATE_DIAG_INC(MADDiag_layout_record_validation_failures);
			if (error != NULL) *error = readError;
			return NO;
		}
		[self layoutStoreDecodedObject:result forKey:key];
		MADIndex *idx = [[MADIndex alloc] initWithIndex:index andObject:result];
		self.lastObjectSelected = idx;
		if (outObject != NULL) *outObject = result;
		return YES;
	}

	if (_bulkInsertError != nil || self.database == nil || self.database.databaseHandle == NULL || _statementSelect == NULL) {
		NSError *failure = _bulkInsertError ?: MADArrayCachingInitializationError(MADDatabaseSqlite3ErrorExecuteFailed,
			NSLocalizedString(@"The cached row database could not be opened.", @"Error when the array cache database is not usable."));
		if (error != NULL) *error = failure;
		return NO;
	}
	// Legacy NSKeyedArchiver cache path: the render cache is read many times a
	// second during layout, and the disk read plus the unarchive dominate each
	// access.  Serve every element from memory after its first read; NSNull
	// marks an element that was read and came back nil.
	NSNumber *key = @(index);
	id cached = _cachedElements[key];
	if (cached != nil) {
		id result = cached == (id)[NSNull null] ? nil : cached;
		if (outObject != NULL) *outObject = result;
		return YES;
	}

	__block id result = nil;
	sqlite3_stmt *statementSelect = _statementSelect;
	dispatch_sync(self.unarchiveQueue, ^{
		sqlite3_bind_int(statementSelect, 1, (int)index);

		if (sqlite3_step(statementSelect) == SQLITE_ROW) {
			const void *blob = sqlite3_column_blob(statementSelect, 0);
			int bytes = sqlite3_column_bytes(statementSelect, 0);
			if (blob != NULL && bytes > 0) {
				NSData *queryResult = [[NSData alloc] initWithBytes: blob
															 length: (NSUInteger)bytes];
				if (MADLayoutRecordIsModernRecord(queryResult)) {
					// A modern record is never interpreted as a legacy archive.
					MAD_AGGREGATE_DIAG_INC(MADDiag_layout_record_validation_failures);
					os_log_error(caching_log, "Refusing a modern layout record in the legacy namespace.");
					result = nil;
				} else {
					MAD_AGGREGATE_DIAG_INC(MADDiag_layout_record_legacy_decodes);
					NSError *unarchiveError = nil;
					result = [NSKeyedUnarchiver unarchivedObjectOfClasses:self.types fromData:queryResult error:&unarchiveError];
					if (unarchiveError != nil) {
						os_log_error(caching_log, "NSKeyedArchiver Error: %@", unarchiveError.localizedDescription);
					}
				}
			}
		}
		sqlite3_clear_bindings(statementSelect);
		sqlite3_reset(statementSelect);
	});

	_cachedElements[key] = result ?: (id)[NSNull null];

	MADIndex *idx = [[MADIndex alloc] initWithIndex:index andObject:result];
	self.lastObjectSelected = idx;
	if (outObject != NULL) *outObject = result;
	return YES;
}

- (id)nextObject {
	return _lastObjectSelected ? [self objectAtIndex: _lastObjectSelected.index + 1] :
								 [self objectAtIndex: 0];
}

- (BOOL)removeAllObjects {
	_lastObjectSelected = nil;
	if (_usesLayoutRecords) {
		[self layoutClearDecodedCache];
		BOOL ownTransaction = !_layoutBulkOpen;
		NSError *error = nil;
		if (ownTransaction && ![self layoutExecSQL:"BEGIN IMMEDIATE;" error:&error]) {
			if (_bulkInsertError == nil) _bulkInsertError = error;
			return NO;
		}
		BOOL ok = [self layoutExecSQL:"DELETE FROM layout_pages_v1;" error:&error]
			&& [self layoutExecSQL:"DELETE FROM layout_manifest_v1;" error:&error];
		if (ownTransaction) {
			if (ok && ![self layoutExecSQL:"COMMIT;" error:&error]) ok = NO;
			if (!ok) {
				[self layoutExecSQL:"ROLLBACK;" error:NULL];
				if (_bulkInsertError == nil) _bulkInsertError = error ?: [self layoutErrorWithCode:MADLayoutRecordErrorStoreWrite reason:nil];
			} else {
				_numberOfRows = 0;
				_hasNumberOfRows = MADObjectInitalizedYes;
				self.state = MADArrayCachingStateEmpty;
			}
		} else {
			if (ok) {
				_layoutBulkCount = 0;
			} else {
				_layoutBuildFailed = YES;
				if (_bulkInsertError == nil) [self layoutSetBulkError:error ?: [self layoutErrorWithCode:MADLayoutRecordErrorStoreWrite reason:nil]];
			}
		}
		return ok;
	}
	_numberOfRows = 0;
	_hasNumberOfRows = MADObjectInitalizedNotSets;
	[_cachedElements removeAllObjects];
	MADQuery *query = [[MADQueryCacheDeleteAllFromTable alloc] initWithTableName:MTArrayCachedTableName];
	NSError *error = nil;
	BOOL result = [self.database executeQuery:query withError:&error];
	if (error != nil) {
		os_log_error(caching_log, "Error: %@", error);
	}
	return result;
}

- (NSUInteger)count {
	if (_usesLayoutRecords) {
		return (NSUInteger)_numberOfRows;
	}
	if (_hasNumberOfRows != MADObjectInitalizedYes) {
		sqlite_int64 count = 0;
		sqlite3_stmt *stmt_count = _statementCount;
		if (stmt_count == NULL) {
			_hasNumberOfRows = MADObjectInitalizedYes;
			_numberOfRows = 0;
			return 0;
		}

		int stepResult = sqlite3_step(stmt_count);
		if (stepResult == SQLITE_ROW) {
			// ci is the element index (0-based), so the count is the largest index plus
			// one.  An empty table returns SQLITE_DONE and has a count of zero.
			count = sqlite3_column_int64(stmt_count, 0) + 1;
			sqlite3_reset(stmt_count);
		} else {
			count = 0;
		}
		_hasNumberOfRows = MADObjectInitalizedYes;
		_numberOfRows = count;
	}
	return (NSUInteger)_numberOfRows;
}

- (BOOL)isEmpty { return _numberOfRows == 0; }

#pragma mark - Versioned derived layout store

- (BOOL)usesLayoutRecords { return _usesLayoutRecords; }
- (NSURL *)storeURL { return [self url]; }
- (MADLayoutRecordKind)layoutRecordKind { return _layoutRecordKind; }
- (NSString *)layoutIdentityDigest { return _layoutIdentityDigest; }
- (NSUInteger)decodedByteBudget {
	@synchronized(self) {
		return _layoutDecodedBudget;
	}
}

- (void)setDecodedByteBudget:(NSUInteger)decodedByteBudget {
	@synchronized(self) {
		if (_layoutDecodedBudget == decodedByteBudget) return;
		_layoutDecodedBudget = decodedByteBudget;
		if (decodedByteBudget == 0) {
			[self layoutClearDecodedCache];
			return;
		}
		while (_layoutDecodedBytes > decodedByteBudget && _layoutLRUOrder.count > 0) {
			NSNumber *victimKey = _layoutLRUOrder.firstObject;
			NSUInteger victimCost = [_layoutElementCosts[victimKey] unsignedIntegerValue];
			_layoutDecodedBytes = _layoutDecodedBytes >= victimCost ? _layoutDecodedBytes - victimCost : 0;
			[_layoutDecodedElements removeObjectForKey:victimKey];
			[_layoutElementCosts removeObjectForKey:victimKey];
			[_layoutLRUOrder removeObject:victimKey];
			MAD_AGGREGATE_DIAG_INC(MADDiag_layout_decoded_cache_evictions);
		}
	}
}

- (NSUInteger)decodedByteUsage {
	@synchronized(self) {
		return _layoutDecodedBytes;
	}
}

- (NSError *)bulkInsertError {
	@synchronized(self) {
		return [_bulkInsertError copy];
	}
}

+ (NSUInteger)estimatedDecodedCostForKind:(MADLayoutRecordKind)kind elementCount:(NSUInteger)elementCount {
	NSUInteger perItem = kind == MADLayoutRecordKindSections ? 48 : 40;
	NSUInteger container = 64;
	NSUInteger base = container + MADArrayCachingMetadataBytesPerEntry;
	if (elementCount > (NSUIntegerMax - base) / perItem) return NSUIntegerMax;
	return base + elementCount * perItem;
}

- (NSError *)layoutErrorWithCode:(MADLayoutRecordErrorCode)code reason:(nullable NSString *)reason {
	NSMutableDictionary *userInfo = [NSMutableDictionary dictionary];
	userInfo[NSLocalizedDescriptionKey] = NSLocalizedString(@"The report could not be rendered.", @"Error when the derived layout store fails.");
	if (reason.length > 0) userInfo[NSLocalizedFailureReasonErrorKey] = reason;
	return [NSError errorWithDomain:MADLayoutRecordErrorDomain code:code userInfo:userInfo];
}

- (void)layoutSetBulkError:(NSError *)error {
	if (error == nil) return;
	@synchronized(self) {
		if (_bulkInsertError == nil) _bulkInsertError = [error copy];
	}
}

- (BOOL)layoutExecSQL:(const char *)sql error:(NSError * _Nullable __autoreleasing *)error {
	sqlite3 *handle = self.database != nil ? (sqlite3 *)self.database->_database : NULL;
	if (handle == NULL) {
		if (error != NULL) *error = [self layoutErrorWithCode:MADLayoutRecordErrorStoreRead reason:nil];
		return NO;
	}
	char *message = NULL;
	int result = sqlite3_exec(handle, sql, NULL, NULL, &message);
	if (result != SQLITE_OK) {
		if (message != NULL) sqlite3_free(message);
		if (error != NULL) *error = [self layoutErrorWithCode:MADLayoutRecordErrorStoreWrite reason:nil];
		return NO;
	}
	if (message != NULL) sqlite3_free(message);
	return YES;
}

- (BOOL)layoutOpenDatabaseWithError:(NSError * _Nullable __autoreleasing *)error {
	NSURL *url = [self url];
	if (url == nil) {
		if (error != NULL) *error = [self layoutErrorWithCode:MADLayoutRecordErrorStoreSchema reason:nil];
		return NO;
	}
	NSError *privacyError = nil;
	BOOL directoryOK = MADArrayCachingPrepareStorageDirectory(url, &privacyError);
	if (!directoryOK || ![MADPrivateStorage prepareManagedFileAtURL: url
													   createIfMissing: YES
																 error: &privacyError]) {
		NSError *layoutError = [self layoutErrorWithCode: MADLayoutRecordErrorStoreRead
												 reason: privacyError.localizedDescription];
		NSMutableDictionary *userInfo = [layoutError.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
		if (privacyError != nil) userInfo[NSUnderlyingErrorKey] = privacyError;
		if (error != NULL) {
			*error = [NSError errorWithDomain: layoutError.domain code: layoutError.code userInfo: userInfo];
		}
		return NO;
	}
	MADDatabaseConnection *databaseConnection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl:url];
	MADDatabaseSqlite3 *database = [[MADDatabaseSqlite3 alloc] init];
	[database setDatabaseConnection:databaseConnection];
	NSError *openError = nil;
	BOOL opened = [database openDatabaseWithFlags:(SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX)
											error:&openError];
	if (!opened) {
		[database closeDatabaseConnectionIfOpen];
		if (error != NULL) *error = openError ?: [self layoutErrorWithCode:MADLayoutRecordErrorStoreRead reason:nil];
		return NO;
	}
	sqlite3_busy_timeout((sqlite3 *)database->_database, 5000);
	self.database = database;
	return YES;
}

- (void)layoutCloseDatabase {
	[self.database closeDatabaseConnectionIfOpen];
	self.database = nil;
}

- (void)layoutFinalizeStatements {
	if (_layoutSelectPage != NULL) { sqlite3_finalize(_layoutSelectPage); _layoutSelectPage = NULL; }
	if (_layoutInsertPage != NULL) { sqlite3_finalize(_layoutInsertPage); _layoutInsertPage = NULL; }
	if (_layoutInsertManifest != NULL) { sqlite3_finalize(_layoutInsertManifest); _layoutInsertManifest = NULL; }
}

- (BOOL)layoutCreateSchemaWithError:(NSError * _Nullable __autoreleasing *)error {
	static const char *schema =
		"BEGIN IMMEDIATE;"
		"CREATE TABLE IF NOT EXISTS layout_pages_v1 ("
		"page_index INTEGER PRIMARY KEY NOT NULL,"
		"kind INTEGER NOT NULL,"
		"record BLOB NOT NULL);"
		"CREATE TABLE IF NOT EXISTS layout_manifest_v1 ("
		"id INTEGER PRIMARY KEY CHECK (id = 1),"
		"format_version INTEGER NOT NULL,"
		"kind INTEGER NOT NULL,"
		"identity_digest TEXT NOT NULL,"
		"page_count INTEGER NOT NULL,"
		"completed INTEGER NOT NULL,"
		"manifest_checksum INTEGER NOT NULL);"
		"COMMIT;";
	if (![self layoutExecSQL:schema error:error]) {
		[self layoutExecSQL:"ROLLBACK;" error:NULL];
		return NO;
	}
	return YES;
}

- (BOOL)layoutPrepareStatementsWithError:(NSError * _Nullable __autoreleasing *)error {
	sqlite3 *handle = self.database != nil ? (sqlite3 *)self.database->_database : NULL;
	if (handle == NULL) {
		if (error != NULL) *error = [self layoutErrorWithCode:MADLayoutRecordErrorStoreRead reason:nil];
		return NO;
	}
	static const char *selectPage = "SELECT record FROM layout_pages_v1 WHERE page_index = ?1 AND kind = ?2 LIMIT 1;";
	static const char *insertPage = "INSERT INTO layout_pages_v1 (page_index, kind, record) VALUES (?1, ?2, ?3);";
	static const char *insertManifest =
		"INSERT OR REPLACE INTO layout_manifest_v1 "
		"(id, format_version, kind, identity_digest, page_count, completed, manifest_checksum) "
		"VALUES (1, ?1, ?2, ?3, ?4, ?5, ?6);";
	if (sqlite3_prepare_v2(handle, selectPage, -1, &_layoutSelectPage, NULL) != SQLITE_OK ||
		sqlite3_prepare_v2(handle, insertPage, -1, &_layoutInsertPage, NULL) != SQLITE_OK ||
		sqlite3_prepare_v2(handle, insertManifest, -1, &_layoutInsertManifest, NULL) != SQLITE_OK) {
		[self layoutFinalizeStatements];
		if (error != NULL) *error = [self layoutErrorWithCode:MADLayoutRecordErrorStoreSchema reason:nil];
		return NO;
	}
	return YES;
}

- (uint64_t)layoutManifestChecksumForIdentityDigest:(NSString *)digest pageCount:(uint64_t)pageCount {
	static const char prefix[] = "MAD-LAYOUT-MANIFEST-V1";
	uint64_t hash = MADLayoutRecordHashBytes(prefix, strlen(prefix), MADLayoutRecordChecksumSeed);
	uint8_t fixed[13];
	uint32_t version = MADLayoutManifestFormatVersion;
	fixed[0] = (uint8_t)(version & 0xffu);
	fixed[1] = (uint8_t)((version >> 8) & 0xffu);
	fixed[2] = (uint8_t)((version >> 16) & 0xffu);
	fixed[3] = (uint8_t)((version >> 24) & 0xffu);
	fixed[4] = (uint8_t)_layoutRecordKind;
	for (unsigned i = 0; i < 8; i++) fixed[5 + i] = (uint8_t)((pageCount >> (8u * i)) & 0xffu);
	hash = MADLayoutRecordHashBytes(fixed, sizeof(fixed), hash);
	NSData *digestData = [digest dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
	if (digestData.length > 0) hash = MADLayoutRecordHashBytes(digestData.bytes, digestData.length, hash);
	return hash;
}

- (BOOL)layoutValidateExistingStoreWithError:(NSError * _Nullable __autoreleasing *)error {
	sqlite3 *handle = (sqlite3 *)self.database->_database;
	if (handle == NULL) {
		if (error != NULL) *error = [self layoutErrorWithCode:MADLayoutRecordErrorStoreSchema reason:nil];
		return NO;
	}
	BOOL tablesOK = NO;
	{
		sqlite3_stmt *statement = NULL;
		static const char *sql = "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name IN ('layout_pages_v1','layout_manifest_v1');";
		if (sqlite3_prepare_v2(handle, sql, -1, &statement, NULL) == SQLITE_OK) {
			if (sqlite3_step(statement) == SQLITE_ROW && sqlite3_column_int(statement, 0) == 2) tablesOK = YES;
		}
		if (statement != NULL) sqlite3_finalize(statement);
	}
	if (!tablesOK) {
		if (error != NULL) *error = [self layoutErrorWithCode:MADLayoutRecordErrorStoreSchema reason:nil];
		return NO;
	}

	uint64_t pageCount = 0;
	BOOL manifestOK = NO;
	{
		sqlite3_stmt *statement = NULL;
		static const char *sql = "SELECT format_version, kind, identity_digest, page_count, completed, manifest_checksum FROM layout_manifest_v1 WHERE id = 1;";
		if (sqlite3_prepare_v2(handle, sql, -1, &statement, NULL) == SQLITE_OK) {
			if (sqlite3_step(statement) == SQLITE_ROW &&
				sqlite3_column_type(statement, 0) == SQLITE_INTEGER &&
				sqlite3_column_type(statement, 1) == SQLITE_INTEGER &&
				sqlite3_column_type(statement, 2) == SQLITE_TEXT &&
				sqlite3_column_type(statement, 3) == SQLITE_INTEGER &&
				sqlite3_column_type(statement, 4) == SQLITE_INTEGER &&
				sqlite3_column_type(statement, 5) == SQLITE_INTEGER) {
				sqlite3_int64 version = sqlite3_column_int64(statement, 0);
				sqlite3_int64 kind = sqlite3_column_int64(statement, 1);
				const unsigned char *digestText = sqlite3_column_text(statement, 2);
				sqlite3_int64 count = sqlite3_column_int64(statement, 3);
				sqlite3_int64 completed = sqlite3_column_int64(statement, 4);
				sqlite3_int64 storedChecksum = sqlite3_column_int64(statement, 5);
				const char *expectedDigest = _layoutIdentityDigest.UTF8String;
				if (version == (sqlite3_int64)MADLayoutManifestFormatVersion &&
					kind == (sqlite3_int64)_layoutRecordKind &&
					digestText != NULL && expectedDigest != NULL &&
					strcmp((const char *)digestText, expectedDigest) == 0 &&
					completed == 1 &&
					count >= 0 && (uint64_t)count <= (uint64_t)UINT32_MAX &&
					(uint64_t)storedChecksum == [self layoutManifestChecksumForIdentityDigest:_layoutIdentityDigest pageCount:(uint64_t)count]) {
					pageCount = (uint64_t)count;
					manifestOK = YES;
				}
			}
		}
		if (statement != NULL) sqlite3_finalize(statement);
	}
	if (!manifestOK) {
		if (error != NULL) *error = [self layoutErrorWithCode:MADLayoutRecordErrorStoreManifest reason:nil];
		return NO;
	}

	BOOL coverageOK = NO;
	{
		sqlite3_stmt *statement = NULL;
		static const char *sql =
			"SELECT COUNT(*), COALESCE(MIN(page_index), -1), COALESCE(MAX(page_index), -1),"
			" COALESCE(SUM(CASE WHEN typeof(page_index) != 'integer' THEN 1 ELSE 0 END), 0),"
			" COALESCE(SUM(CASE WHEN kind != ?1 THEN 1 ELSE 0 END), 0),"
			" COALESCE(SUM(CASE WHEN typeof(record) != 'blob' OR length(record) < 40 OR length(record) > ?2 THEN 1 ELSE 0 END), 0)"
			" FROM layout_pages_v1;";
		if (sqlite3_prepare_v2(handle, sql, -1, &statement, NULL) == SQLITE_OK) {
			sqlite3_bind_int(statement, 1, (int)_layoutRecordKind);
			sqlite3_bind_int64(statement, 2, (sqlite3_int64)MADLayoutRecordMaximumBytes);
			if (sqlite3_step(statement) == SQLITE_ROW) {
				sqlite3_int64 count = sqlite3_column_int64(statement, 0);
				sqlite3_int64 minimum = sqlite3_column_int64(statement, 1);
				sqlite3_int64 maximum = sqlite3_column_int64(statement, 2);
				sqlite3_int64 badIndexTypes = sqlite3_column_int64(statement, 3);
				sqlite3_int64 badKinds = sqlite3_column_int64(statement, 4);
				sqlite3_int64 badRecords = sqlite3_column_int64(statement, 5);
				BOOL contiguous = pageCount == 0 ? (count == 0 && minimum == -1 && maximum == -1)
					: (count == (sqlite3_int64)pageCount && minimum == 0 && maximum == (sqlite3_int64)pageCount - 1);
				if (contiguous && badIndexTypes == 0 && badKinds == 0 && badRecords == 0) coverageOK = YES;
			}
		}
		if (statement != NULL) sqlite3_finalize(statement);
	}
	if (!coverageOK) {
		if (error != NULL) *error = [self layoutErrorWithCode:MADLayoutRecordErrorStoreCoverage reason:nil];
		return NO;
	}
	_numberOfRows = (long long)pageCount;
	_hasNumberOfRows = MADObjectInitalizedYes;
	self.state = pageCount > 0 ? MADArrayCachingStateLoaded : MADArrayCachingStateEmpty;
	return YES;
}

- (BOOL)initializeLayoutDatabaseWithError:(NSError * _Nullable __autoreleasing *)error {
	// A reinitialization never keeps previous statements, decoded pages,
	// connection or row count; any failure below leaves the store unusable.
	[self layoutResetRuntimeState];
	_bulkInsertError = nil;
	self.state = MADArrayCachingStateLoading;
	NSURL *url = [self url];
	if (url == nil) {
		self.state = MADArrayCachingStateUnknown;
		NSError *failure = [self layoutErrorWithCode:MADLayoutRecordErrorStoreSchema reason:nil];
		[self layoutSetBulkError:failure];
		if (error != NULL) *error = failure;
		return NO;
	}
	NSString *urlPath = url.path;
	BOOL existed = urlPath.length > 0 && [[NSFileManager defaultManager] fileExistsAtPath:urlPath];
	NSError *openError = nil;
	if (![self layoutOpenDatabaseWithError:&openError]) {
		[self layoutResetRuntimeState];
		self.state = MADArrayCachingStateUnknown;
		NSError *failure = openError ?: [self layoutErrorWithCode:MADLayoutRecordErrorStoreRead reason:nil];
		[self layoutSetBulkError:failure];
		if (error != NULL) *error = failure;
		return NO;
	}
	BOOL ok = NO;
	NSError *stepError = nil;
	if (!existed) {
		if ([self layoutCreateSchemaWithError:&stepError]) {
			_numberOfRows = 0;
			_hasNumberOfRows = MADObjectInitalizedYes;
			self.state = MADArrayCachingStateEmpty;
			ok = [self layoutPrepareStatementsWithError:&stepError];
		}
	} else {
		if ([self layoutValidateExistingStoreWithError:&stepError]) {
			ok = [self layoutPrepareStatementsWithError:&stepError];
		}
	}
	if (!ok) {
		[self layoutResetRuntimeState];
		self.state = MADArrayCachingStateUnknown;
		NSError *failure = stepError ?: [self layoutErrorWithCode:MADLayoutRecordErrorStoreRead reason:nil];
		[self layoutSetBulkError:failure];
		if (error != NULL) *error = failure;
		return NO;
	}
	_bulkInsertError = nil;
	_layoutBulkOpen = NO;
	_layoutBuildFailed = NO;
	_layoutBulkCount = 0;
	return YES;
}

- (void)layoutClearDecodedCache {
	@synchronized(self) {
		if (_layoutDecodedElements.count > 0) MAD_AGGREGATE_DIAG_INC(MADDiag_layout_decoded_cache_clears);
		[_layoutDecodedElements removeAllObjects];
		[_layoutLRUOrder removeAllObjects];
		[_layoutElementCosts removeAllObjects];
		_layoutDecodedBytes = 0;
	}
}

- (void)purgeDecodedCache {
	[self layoutClearDecodedCache];
}

- (id _Nullable)layoutDecodedObjectForKey:(NSNumber *)key {
	@synchronized(self) {
		id cached = _layoutDecodedElements[key];
		if (cached == nil) {
			MAD_AGGREGATE_DIAG_INC(MADDiag_layout_decoded_cache_misses);
			return nil;
		}
		MAD_AGGREGATE_DIAG_INC(MADDiag_layout_decoded_cache_hits);
		[_layoutLRUOrder removeObject:key];
		[_layoutLRUOrder addObject:key];
		return cached;
	}
}

- (void)layoutStoreDecodedObject:(id)object forKey:(NSNumber *)key {
	NSUInteger count = [object isKindOfClass:[NSArray class]] ? [(NSArray *)object count] : 0;
	NSUInteger cost = [MADArrayCaching estimatedDecodedCostForKind:_layoutRecordKind elementCount:count];
	@synchronized(self) {
		if (_layoutDecodedBudget == 0 || cost == NSUIntegerMax || cost > _layoutDecodedBudget) {
			MAD_AGGREGATE_DIAG_INC(MADDiag_layout_decoded_cache_oversized);
			return;
		}
		NSNumber *existingCost = _layoutElementCosts[key];
		if (existingCost != nil) {
			NSUInteger old = existingCost.unsignedIntegerValue;
			_layoutDecodedBytes = _layoutDecodedBytes >= old ? _layoutDecodedBytes - old : 0;
			[_layoutDecodedElements removeObjectForKey:key];
			[_layoutLRUOrder removeObject:key];
			[_layoutElementCosts removeObjectForKey:key];
		}
		while (_layoutDecodedBytes > _layoutDecodedBudget - cost && _layoutLRUOrder.count > 0) {
			NSNumber *victimKey = _layoutLRUOrder.firstObject;
			NSUInteger victimCost = [_layoutElementCosts[victimKey] unsignedIntegerValue];
			_layoutDecodedBytes = _layoutDecodedBytes >= victimCost ? _layoutDecodedBytes - victimCost : 0;
			[_layoutDecodedElements removeObjectForKey:victimKey];
			[_layoutElementCosts removeObjectForKey:victimKey];
			[_layoutLRUOrder removeObject:victimKey];
			MAD_AGGREGATE_DIAG_INC(MADDiag_layout_decoded_cache_evictions);
		}
		if (_layoutDecodedBytes > _layoutDecodedBudget - cost) return;
		_layoutDecodedElements[key] = object;
		_layoutElementCosts[key] = @(cost);
		[_layoutLRUOrder addObject:key];
		_layoutDecodedBytes += cost;
		MAD_AGGREGATE_DIAG_MAX(MADDiag_layout_decoded_cache_peak_bytes, _layoutDecodedBytes);
	}
}

- (id _Nullable)layoutReadObjectAtIndex:(NSUInteger)index error:(NSError * _Nullable __autoreleasing *)error {
	__block id result = nil;
	__block NSError *readError = nil;
	MADArrayCaching *cache = self;
	__block MADLayoutRecordKind kind = _layoutRecordKind;
	__block uint64_t identityHash = _layoutIdentityHash;
	dispatch_sync(self.unarchiveQueue, ^{
		@autoreleasepool {
			sqlite3_stmt *statement = cache->_layoutSelectPage;
			if (statement == NULL) {
				readError = [cache layoutErrorWithCode:MADLayoutRecordErrorStoreRead reason:nil];
				return;
			}
			sqlite3_reset(statement);
			sqlite3_clear_bindings(statement);
			int bindResult = sqlite3_bind_int64(statement, 1, (sqlite3_int64)index);
			if (bindResult == SQLITE_OK) bindResult = sqlite3_bind_int(statement, 2, (int)kind);
			int stepResult = bindResult == SQLITE_OK ? sqlite3_step(statement) : bindResult;
			if (stepResult == SQLITE_ROW) {
				const void *blob = sqlite3_column_blob(statement, 0);
				int bytes = sqlite3_column_bytes(statement, 0);
				if (blob == NULL || bytes < (int)MADLayoutRecordHeaderSize ||
					(uint64_t)bytes > (uint64_t)MADLayoutRecordMaximumBytes) {
					MAD_AGGREGATE_DIAG_INC(MADDiag_layout_record_validation_failures);
					readError = [cache layoutErrorWithCode:MADLayoutRecordErrorInvalidLength reason:nil];
				} else {
					NSData *data = [NSData dataWithBytes:blob length:(NSUInteger)bytes];
					if (kind == MADLayoutRecordKindRowIDs) {
						NSArray<NSNumber *> *rows = MADLayoutRecordDecodeRowIDs(data, (uint64_t)index, identityHash, &readError);
						if (rows != nil) {
							MAD_AGGREGATE_DIAG_INC(MADDiag_layout_record_decodes);
							result = rows;
						} else {
							MAD_AGGREGATE_DIAG_INC(MADDiag_layout_record_validation_failures);
						}
					} else {
						uint32_t count = 0;
						const uint8_t *payload = NULL;
						if (!MADLayoutRecordValidate(data, kind, (uint64_t)index, identityHash, &count, &payload, &readError)) {
							MAD_AGGREGATE_DIAG_INC(MADDiag_layout_record_validation_failures);
						} else {
							Class sectionClass = NSClassFromString(@"MADSectionRepresentation");
							SEL factorySelector = NSSelectorFromString(@"newSectionRepresentation:groupLevel:row:");
							IMP factoryIMP = (sectionClass != Nil && [sectionClass respondsToSelector:factorySelector])
								? [sectionClass methodForSelector:factorySelector] : NULL;
							if (factoryIMP == NULL) {
								readError = [cache layoutErrorWithCode:MADLayoutRecordErrorUnsupportedSectionClass reason:nil];
							} else {
								typedef void *(*MADLayoutSectionFactory)(Class, SEL, int16_t, NSUInteger, NSUInteger);
								MADLayoutSectionFactory factory = (MADLayoutSectionFactory)factoryIMP;
								NSMutableArray *sections = [NSMutableArray arrayWithCapacity:count];
								BOOL createdAll = YES;
								for (uint32_t i = 0; i < count; i++) {
									MADLayoutRecordSection fields;
									MADLayoutRecordReadSectionAt(payload, i, &fields);
									void *pointer = factory(sectionClass, factorySelector, fields.sectionType,
															(NSUInteger)fields.groupLevel, (NSUInteger)fields.rowID);
									id section = pointer != NULL ? (__bridge_transfer id)pointer : nil;
									if (section == nil) {
										createdAll = NO;
										readError = [cache layoutErrorWithCode:MADLayoutRecordErrorAllocationFailed reason:nil];
										break;
									}
									[sections addObject:section];
								}
								if (createdAll) {
									MAD_AGGREGATE_DIAG_INC(MADDiag_layout_record_decodes);
									result = [sections copy];
								}
							}
						}
					}
				}
			} else if (stepResult == SQLITE_DONE) {
				MAD_AGGREGATE_DIAG_INC(MADDiag_layout_record_validation_failures);
				readError = [cache layoutErrorWithCode:MADLayoutRecordErrorStoreCoverage reason:nil];
			} else {
				readError = [cache layoutErrorWithCode:MADLayoutRecordErrorStoreRead reason:nil];
			}
			sqlite3_reset(statement);
			sqlite3_clear_bindings(statement);
		}
	});
	if (readError != nil && error != NULL) *error = readError;
	return result;
}


@end
