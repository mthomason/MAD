//  Copyright © 2012-2026 Michael Thomason. SPDX-License-Identifier: MIT

//
//  MADQLTests.m
//  MADTests
//
//  The MADQL candidate-2 frontend, binder and standalone executor: token
//  spans, parser diagnostics, names, canonical text, lexical scopes, catalog
//  checks, dependency identities, plans and execution over real SQLite files.
//  Nothing here needs a server.
//

#import <XCTest/XCTest.h>
#import <dispatch/dispatch.h>
#import <objc/runtime.h>
#import <sqlite3.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <limits.h>
#if defined(_WIN32)
#include <direct.h>
#include <process.h>
#else
#include <sys/stat.h>
#include <unistd.h>
#endif
#include <time.h>
#if defined(_WIN32)
#include <windows.h>
#endif

#import <MAD/MADQLProgram.h>
#import <MAD/MADQLStatement.h>
#import <MAD/MADQLBinding.h>
#import <MAD/MADQLError.h>
#import <MAD/MADQLSource.h>
#import <MAD/MADQLPlan.h>
#import <MAD/MADQLExecutor.h>
#import <MAD/MADQueryResult.h>
#import <MADAPI/MADDatabaseDriverRegistry.h>
#import <MADAPI/MADDatabaseType.h>
#import <MADAPI/MADDatabaseDataBinding.h>
#import <MADSqlite3/MADDatabaseConnectionSqlite3.h>
#import <MADSqlite3/MADDatabaseSqlite3.h>
#import <MADFoundation/MADCredential.h>
#import <MAD/MADStore.h>
#import <MAD/RptqStoreContext.h>
#import <MAD/RptqDocumentElement.h>
#import <MAD/RptqDocumentElement+Extras.h>
#import <MAD/RptqNumericFormat.h>
#import <Foundation/NSDecimalNumber.h>

#if !__has_feature(objc_arc)
#define MADQL_TEST_RELEASE(object) do { [(object) release]; (object) = nil; } while (0)
#else
#define MADQL_TEST_RELEASE(object) do { (object) = nil; } while (0)
#endif

@interface MADQLExecutor (MADQLTestsFaultInjection)
- (void)setTestingSuppressLocalInterrupt:(BOOL)suppress;
- (void)setTestingLocalSQLWillStepBlock:(void (^)(void))block;
- (void)testingArmTimeoutWithDuration:(NSTimeInterval)duration;
- (unsigned long long)testingPeakWorkspaceBytes;
@end

#pragma mark - Test doubles

static NSUInteger MADQLTestExecuteSQLCalls = 0;
static NSUInteger MADQLTestRefuseAfterExecuteSQLCalls = 0;
static BOOL MADQLTestRefuseExecuteSQL = NO;
static BOOL MADQLTestEchoSQLOnError = NO;
static NSString * const MADQLTestCountingDriverErrorDomain = @"MADQLTestsCountingDriver";
static void MADQLTestProbeFunction(sqlite3_context *context, int argc, sqlite3_value **argv);

@interface MADQLTestOperationGate : NSObject {
	NSCondition *_condition;
	BOOL _started;
	BOOL _released;
}
- (void)signalStarted;
- (BOOL)waitUntilStartedWithTimeout:(NSTimeInterval)timeout;
- (void)waitUntilReleasedWithTimeout:(NSTimeInterval)timeout;
- (void)releaseGate;
@end

@implementation MADQLTestOperationGate

- (instancetype)init {
	if (self = [super init]) {
		_condition = [[NSCondition alloc] init];
	}
	return self;
}

- (void)signalStarted {
	[_condition lock];
	_started = YES;
	[_condition broadcast];
	[_condition unlock];
}

- (BOOL)waitUntilStartedWithTimeout:(NSTimeInterval)timeout {
	BOOL started = NO;
	NSDate *limit = [NSDate dateWithTimeIntervalSinceNow: timeout];
	[_condition lock];
	while (!_started) {
		if (![_condition waitUntilDate: limit]) break;
	}
	started = _started;
	[_condition unlock];
	return started;
}

- (void)waitUntilReleasedWithTimeout:(NSTimeInterval)timeout {
	NSDate *limit = [NSDate dateWithTimeIntervalSinceNow: timeout];
	[_condition lock];
	while (!_released) {
		if (![_condition waitUntilDate: limit]) break;
	}
	[_condition unlock];
}

- (void)releaseGate {
	[_condition lock];
	_released = YES;
	[_condition broadcast];
	[_condition unlock];
}

@end

static MADQLTestOperationGate *MADQLTestActiveOperationGate = nil;

@interface MADQLTestCountingDatabase : MADDatabaseSqlite3
@end

@implementation MADQLTestCountingDatabase

- (id)connectWithConnection:(MADDatabaseConnection *)connection
				  credentals:(MADCredential * __unused)credentals
			 connectionError:(NSError * __autoreleasing *)error {
	id result = [super connectWithConnection: connection credentals: credentals connectionError: error];
	if (result != nil && self->_database != NULL) {
		sqlite3_create_function((sqlite3 *)self->_database, "madql_test_probe", 1, SQLITE_UTF8,
								NULL, MADQLTestProbeFunction, NULL, NULL);
	}
	return result;
}

- (BOOL)executeSQL:(NSString *)sql
         fieldKeys:(NSArray *)fieldKeys
      onConnection:(id)dbconn
   intoResultTable:(id <MADDataTableWriting>)dataTable
         withError:(NSError * __autoreleasing *)error {
	MADQLTestExecuteSQLCalls += 1;
	MADQLTestOperationGate *gate = MADQLTestActiveOperationGate;
	if (gate != nil) {
		[gate signalStarted];
		[gate waitUntilReleasedWithTimeout: 10.0];
	}
	if (MADQLTestEchoSQLOnError) {
		if (error != NULL) {
			NSString *description = [NSString stringWithFormat: @"The test counting driver rejected the statement: %@", sql];
			*error = [NSError errorWithDomain: MADQLTestCountingDriverErrorDomain
										 code: 4243
									 userInfo: @{
				NSLocalizedDescriptionKey: description,
				NSLocalizedFailureReasonErrorKey: description }];
		}
		return NO;
	}
	if (MADQLTestRefuseExecuteSQL) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: MADQLTestCountingDriverErrorDomain
										 code: 4242
									 userInfo: @{
				NSLocalizedDescriptionKey: @"The test counting driver refused a source read." }];
		}
		return NO;
	}
	BOOL result = [super executeSQL: sql fieldKeys: fieldKeys onConnection: dbconn
					intoResultTable: dataTable withError: error];
	if (MADQLTestRefuseAfterExecuteSQLCalls > 0 &&
		MADQLTestExecuteSQLCalls >= MADQLTestRefuseAfterExecuteSQLCalls) {
		MADQLTestRefuseExecuteSQL = YES;
	}
	return result;
}

- (BOOL)executeSQL:(NSString *)sql
	withParameters:(NSArray<MADDatabaseParameter *> *)parameters
		 fieldKeys:(NSArray *)fieldKeys
	  onConnection:(id)dbconn
   intoResultTable:(id <MADDataTableWriting>)dataTable
		 withError:(NSError * __autoreleasing *)error {
	MADQLTestExecuteSQLCalls += 1;
	MADQLTestOperationGate *gate = MADQLTestActiveOperationGate;
	if (gate != nil) {
		[gate signalStarted];
		[gate waitUntilReleasedWithTimeout: 10.0];
	}
	if (MADQLTestEchoSQLOnError) {
		if (error != NULL) {
			NSString *description = [NSString stringWithFormat: @"The test counting driver rejected the statement: %@", sql];
			*error = [NSError errorWithDomain: MADQLTestCountingDriverErrorDomain
										 code: 4243
									 userInfo: @{
				NSLocalizedDescriptionKey: description,
				NSLocalizedFailureReasonErrorKey: description }];
		}
		return NO;
	}
	if (MADQLTestRefuseExecuteSQL) {
		if (error != NULL) {
			*error = [NSError errorWithDomain: MADQLTestCountingDriverErrorDomain
										 code: 4242
									 userInfo: @{
				NSLocalizedDescriptionKey: @"The test counting driver refused a source read." }];
		}
		return NO;
	}
	BOOL result = [super executeSQL: sql withParameters: parameters fieldKeys: fieldKeys
					   onConnection: dbconn intoResultTable: dataTable withError: error];
	if (MADQLTestRefuseAfterExecuteSQLCalls > 0 &&
		MADQLTestExecuteSQLCalls >= MADQLTestRefuseAfterExecuteSQLCalls) {
		MADQLTestRefuseExecuteSQL = YES;
	}
	return result;
}

@end

@interface MADQLTestCountingConnection : MADDatabaseConnectionSqlite3
@end

@implementation MADQLTestCountingConnection

+ (MADDatabaseType)databaseType { return MADDatabaseTypeSample1; }
- (MADDatabaseType)databaseType { return MADDatabaseTypeSample1; }
+ (Class)databaseClass { return [MADQLTestCountingDatabase class]; }
+ (NSString *)Identifier { return @"MADQL Test Counting Sqlite"; }

@end

static NSCondition *MADQLTestProbeCondition = nil;
static BOOL MADQLTestProbeEntered = NO;
static BOOL MADQLTestProbeReleased = NO;

static void MADQLTestProbeReset(void) {
	if (MADQLTestProbeCondition == nil) {
		MADQLTestProbeCondition = [[NSCondition alloc] init];
	}
	[MADQLTestProbeCondition lock];
	MADQLTestProbeEntered = NO;
	MADQLTestProbeReleased = NO;
	[MADQLTestProbeCondition broadcast];
	[MADQLTestProbeCondition unlock];
}

static void MADQLTestProbeFunction(sqlite3_context *context, int argc, sqlite3_value **argv) {
	NSCondition *condition = MADQLTestProbeCondition;
	if (condition != nil) {
		[condition lock];
		MADQLTestProbeEntered = YES;
		[condition broadcast];
		NSDate *limit = [NSDate dateWithTimeIntervalSinceNow: 10.0];
		while (!MADQLTestProbeReleased) {
			if (![condition waitUntilDate: limit]) break;
		}
		[condition unlock];
	}
	sqlite3_result_int(context, argc > 0 ? sqlite3_value_int(argv[0]) : 1);
}

static BOOL MADQLTestProbeIsEntered(void) {
	BOOL entered = NO;
	if (MADQLTestProbeCondition != nil) {
		[MADQLTestProbeCondition lock];
		entered = MADQLTestProbeEntered;
		[MADQLTestProbeCondition unlock];
	}
	return entered;
}

static void MADQLTestProbeRelease(void) {
	if (MADQLTestProbeCondition != nil) {
		[MADQLTestProbeCondition lock];
		MADQLTestProbeReleased = YES;
		[MADQLTestProbeCondition broadcast];
		[MADQLTestProbeCondition unlock];
	}
}

static NSTimeInterval MADQLTestMonotonicTime(void) {
#if defined(_WIN32)
	LARGE_INTEGER frequency;
	LARGE_INTEGER counter;
	QueryPerformanceFrequency(&frequency);
	QueryPerformanceCounter(&counter);
	return (NSTimeInterval)counter.QuadPart / (NSTimeInterval)frequency.QuadPart;
#else
	struct timespec now;
	clock_gettime(CLOCK_MONOTONIC, &now);
	return (NSTimeInterval)now.tv_sec + (NSTimeInterval)now.tv_nsec / 1.0e9;
#endif
}

@interface MADQLTestCanceller : NSObject
@property (nonatomic, strong) MADQLExecutionOptions *options;
@property (nonatomic, strong) MADQLTestOperationGate *gate;
@property (nonatomic) BOOL observedOperation;
- (void)run:(id)__unused unused;
@end

@implementation MADQLTestCanceller

- (void)run:(id)__unused unused {
	BOOL started = [self.gate waitUntilStartedWithTimeout: 10.0];
	self.observedOperation = started;
	if (started) [self.options cancel];
	[self.gate releaseGate];
}

@end

@interface MADQLTestProbeCanceller : NSObject {
	NSCondition *_condition;
	BOOL _observedOperation;
	NSTimeInterval _cancelRequestedAt;
	BOOL _completed;
}
@property (nonatomic, strong) MADQLExecutionOptions *options;
- (BOOL)waitUntilCompletedWithTimeout:(NSTimeInterval)timeout;
- (BOOL)observedOperation;
- (NSTimeInterval)cancelRequestedAt;
- (BOOL)completed;
- (void)run:(id)__unused unused;
@end

@implementation MADQLTestProbeCanceller

- (instancetype)init {
	if (self = [super init]) {
		_condition = [[NSCondition alloc] init];
	}
	return self;
}

- (void)run:(id)__unused unused {
	BOOL entered = NO;
	NSTimeInterval requestedAt = 0;
	NSCondition *condition = MADQLTestProbeCondition;
	if (condition != nil) {
		[condition lock];
		NSDate *limit = [NSDate dateWithTimeIntervalSinceNow: 10.0];
		while (!MADQLTestProbeEntered) {
			if (![condition waitUntilDate: limit]) break;
		}
		entered = MADQLTestProbeEntered;
		[condition unlock];
	}
	if (entered) {
		requestedAt = MADQLTestMonotonicTime();
		[self.options cancel];
		// Leave time for the monitor thread to set SQLite's interrupt flag while
		// the test SQLite function is still executing inside sqlite3_step.
		[NSThread sleepForTimeInterval: 0.03];
		MADQLTestProbeRelease();
	}
	// Publish all result state before signaling completion under the same lock.
	[_condition lock];
	_observedOperation = entered;
	_cancelRequestedAt = requestedAt;
	_completed = YES;
	[_condition broadcast];
	[_condition unlock];
}

- (BOOL)waitUntilCompletedWithTimeout:(NSTimeInterval)timeout {
	[_condition lock];
	NSDate *limit = [NSDate dateWithTimeIntervalSinceNow: timeout];
	while (!_completed) {
		if (![_condition waitUntilDate: limit]) break;
	}
	BOOL completed = _completed;
	[_condition unlock];
	return completed;
}

- (BOOL)observedOperation {
	[_condition lock];
	BOOL observed = _observedOperation;
	[_condition unlock];
	return observed;
}

- (NSTimeInterval)cancelRequestedAt {
	[_condition lock];
	NSTimeInterval requestedAt = _cancelRequestedAt;
	[_condition unlock];
	return requestedAt;
}

- (BOOL)completed {
	[_condition lock];
	BOOL completed = _completed;
	[_condition unlock];
	return completed;
}

@end

#pragma mark - BUG-070 / BUG-072 synchronization helpers

/// Coordinates concurrent cancellation observers and requesters behind one
/// NSCondition.  Readers verify that cancellation is observed monotonically and
/// never leaks to an independent control options object; requesters call
/// -cancel repeatedly from several threads.
@interface MADQL070CancellationWave : NSObject {
	NSCondition *_condition;
	NSUInteger _readerCount;
	NSUInteger _cancellerCount;
	NSUInteger _readyCount;
	NSUInteger _finishedCount;
	NSUInteger _cancellationRequests;
	BOOL _released;
	BOOL _allReadersSawCancelled;
	BOOL _allReadersMonotonic;
	BOOL _anyReaderTimedOut;
}
@property (nonatomic, strong) MADQLExecutionOptions *options;
@property (nonatomic, strong) MADQLExecutionOptions *controlOptions;
- (instancetype)initWithOptions:(MADQLExecutionOptions *)options
				 controlOptions:(MADQLExecutionOptions *)controlOptions
					readerCount:(NSUInteger)readerCount
				 cancellerCount:(NSUInteger)cancellerCount;
- (void)runReader:(id)__unused unused;
- (void)runCanceller:(id)__unused unused;
- (BOOL)waitUntilReadyWithTimeout:(NSTimeInterval)timeout;
- (void)releaseAll;
- (BOOL)waitUntilFinishedWithTimeout:(NSTimeInterval)timeout;
- (BOOL)allReadersSawCancelled;
- (BOOL)allReadersMonotonic;
- (BOOL)anyReaderTimedOut;
- (NSUInteger)cancellationRequests;
@end

@implementation MADQL070CancellationWave

- (instancetype)initWithOptions:(MADQLExecutionOptions *)options
				 controlOptions:(MADQLExecutionOptions *)controlOptions
					readerCount:(NSUInteger)readerCount
				 cancellerCount:(NSUInteger)cancellerCount {
	if (self = [super init]) {
		_condition = [[NSCondition alloc] init];
		self.options = options;
		self.controlOptions = controlOptions;
		_readerCount = readerCount;
		_cancellerCount = cancellerCount;
		_allReadersSawCancelled = YES;
		_allReadersMonotonic = YES;
	}
	return self;
}

- (void)runReader:(id)__unused unused {
	[_condition lock];
	_readyCount += 1;
	[_condition broadcast];
	NSDate *readyLimit = [NSDate dateWithTimeIntervalSinceNow: 10.0];
	while (!_released) {
		if (![_condition waitUntilDate: readyLimit]) break;
	}
	BOOL released = _released;
	[_condition unlock];
	BOOL sawCancelled = NO;
	BOOL monotonic = YES;
	BOOL timedOut = NO;
	if (released) {
		NSTimeInterval limit = MADQLTestMonotonicTime() + 5.0;
		for (;;) {
			BOOL cancelled = [self.options cancelled];
			BOOL controlCancelled = [self.controlOptions cancelled];
			if (controlCancelled) monotonic = NO;
			if (cancelled) {
				sawCancelled = YES;
				if (![self.options cancelled]) monotonic = NO;
				if ([self.controlOptions cancelled]) monotonic = NO;
				break;
			}
			if (MADQLTestMonotonicTime() >= limit) {
				timedOut = YES;
				break;
			}
			[NSThread sleepForTimeInterval: 0.0001];
		}
	}
	[_condition lock];
	if (!sawCancelled) _allReadersSawCancelled = NO;
	if (!monotonic) _allReadersMonotonic = NO;
	if (timedOut) _anyReaderTimedOut = YES;
	_finishedCount += 1;
	[_condition broadcast];
	[_condition unlock];
}

- (void)runCanceller:(id)__unused unused {
	[_condition lock];
	_readyCount += 1;
	[_condition broadcast];
	NSDate *readyLimit = [NSDate dateWithTimeIntervalSinceNow: 10.0];
	while (!_released) {
		if (![_condition waitUntilDate: readyLimit]) break;
	}
	BOOL released = _released;
	[_condition unlock];
	NSUInteger requests = 0;
	if (released) {
		for (NSUInteger i = 0; i < 100; i++) {
			[self.options cancel];
			requests += 1;
		}
	}
	[_condition lock];
	_cancellationRequests += requests;
	_finishedCount += 1;
	[_condition broadcast];
	[_condition unlock];
}

- (BOOL)waitUntilReadyWithTimeout:(NSTimeInterval)timeout {
	[_condition lock];
	NSDate *limit = [NSDate dateWithTimeIntervalSinceNow: timeout];
	while (_readyCount < _readerCount + _cancellerCount) {
		if (![_condition waitUntilDate: limit]) break;
	}
	BOOL ready = (_readyCount >= _readerCount + _cancellerCount);
	[_condition unlock];
	return ready;
}

- (void)releaseAll {
	[_condition lock];
	_released = YES;
	[_condition broadcast];
	[_condition unlock];
}

- (BOOL)waitUntilFinishedWithTimeout:(NSTimeInterval)timeout {
	[_condition lock];
	NSDate *limit = [NSDate dateWithTimeIntervalSinceNow: timeout];
	while (_finishedCount < _readerCount + _cancellerCount) {
		if (![_condition waitUntilDate: limit]) break;
	}
	BOOL finished = (_finishedCount >= _readerCount + _cancellerCount);
	[_condition unlock];
	return finished;
}

- (BOOL)allReadersSawCancelled {
	[_condition lock];
	BOOL value = _allReadersSawCancelled;
	[_condition unlock];
	return value;
}

- (BOOL)allReadersMonotonic {
	[_condition lock];
	BOOL value = _allReadersMonotonic;
	[_condition unlock];
	return value;
}

- (BOOL)anyReaderTimedOut {
	[_condition lock];
	BOOL value = _anyReaderTimedOut;
	[_condition unlock];
	return value;
}

- (NSUInteger)cancellationRequests {
	[_condition lock];
	NSUInteger value = _cancellationRequests;
	[_condition unlock];
	return value;
}

@end

@interface MADQLTestProvider : NSObject <MADQLSourceConnectionProvider>
@property (nonatomic, copy) NSDictionary<NSString *, NSURL *> *urls;
@property (nonatomic) NSUInteger connectionCalls;
@property (nonatomic) NSUInteger maximumConnectionCalls;
@property (nonatomic) BOOL countingConnections;
@property (nonatomic) BOOL refuseConnections;
@property (nonatomic) NSTimeInterval connectionDelay;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *callsBySource;
- (NSUInteger)connectionCallsForSource:(NSString *)name;
@end

@implementation MADQLTestProvider

- (instancetype)init {
	if (self = [super init]) {
		_callsBySource = [NSMutableDictionary dictionary];
	}
	return self;
}

- (NSUInteger)connectionCallsForSource:(NSString *)name {
	return [self.callsBySource[name] unsignedIntegerValue];
}

- (MADDatabaseConnection *)connectionForSource:(MADQLSourceDescriptor *)source error:(NSError **)error {
	self.connectionCalls += 1;
	NSNumber *previous = self.callsBySource[source.logicalName] ?: @0;
	self.callsBySource[source.logicalName] = @(previous.unsignedIntegerValue + 1);
	if (self.connectionDelay > 0) [NSThread sleepForTimeInterval: self.connectionDelay];
	if (self.refuseConnections) {
		if (error) *error = [NSError errorWithDomain: @"MADQLTests" code: 4 userInfo: @{
			NSLocalizedDescriptionKey: @"Test connection refusal." }];
		return nil;
	}
	if (self.maximumConnectionCalls > 0 && self.connectionCalls > self.maximumConnectionCalls) {
		if (error) *error = [NSError errorWithDomain: @"MADQLTests" code: 2 userInfo: @{
			NSLocalizedDescriptionKey: @"Test connection limit exceeded." }];
		return nil;
	}
	NSURL *url = self.urls[source.logicalName];
	if (url == nil) {
		if (error) *error = [NSError errorWithDomain: @"MADQLTests" code: 1 userInfo: @{
			NSLocalizedDescriptionKey: @"No test URL for this source." }];
		return nil;
	}
	if (self.countingConnections) return [[MADQLTestCountingConnection alloc] initWithUrl: url];
	return [[MADDatabaseConnectionSqlite3 alloc] initWithUrl: url];
}

- (MADCredential *)credentialForSource:(__unused MADQLSourceDescriptor *)source
								 error:(__unused NSError **)error {
	return nil;
}

@end

@interface MADQLTestCatalog : NSObject <MADQLSourceCatalog>
@property (nonatomic, copy) NSDictionary<NSString *, NSArray<MADQLTableInfo *> *> *tables;
@end

@implementation MADQLTestCatalog
- (NSArray<MADQLTableInfo *> *)tablesForSourceNamed:(NSString *)name error:(NSError **)error {
	NSArray<MADQLTableInfo *> *tables = self.tables[name];
	if (tables == nil && error) {
		*error = [NSError errorWithDomain: @"MADQLTests" code: 3 userInfo: @{
			NSLocalizedDescriptionKey: @"No test catalog for this source." }];
	}
	return tables;
}
@end

@interface MADQLTestDialectDatabase : MADDatabaseSqlite3 {
	NSString *_dialect;
}
- (NSString *)dialect;
- (void)setDialect:(NSString *)dialect;
@end

@implementation MADQLTestDialectDatabase
- (NSString *)dialect { return _dialect; }
- (void)setDialect:(NSString *)dialect { _dialect = dialect; }
- (MADSafeQueryField *)newSafeIdentifier:(NSString *)fieldOrTableName {
	NSString *dialect = self.dialect ?: @"";
	if ([dialect isEqualToString: @"mysql"]) {
		NSString *escaped = [fieldOrTableName stringByReplacingOccurrencesOfString: @"`" withString: @"``"];
		return [[NSString alloc] initWithFormat: @"`%@`", escaped];
	}
	if ([dialect isEqualToString: @"sqlserver"]) {
		NSString *escaped = [fieldOrTableName stringByReplacingOccurrencesOfString: @"]" withString: @"]]"];
		return [[NSString alloc] initWithFormat: @"[%@]", escaped];
	}
	return [super newSafeIdentifier: fieldOrTableName];
}
- (MADSafeQueryField *)newSafeFieldIdentifier:(NSString *)fieldName {
	return [self newSafeIdentifier: fieldName];
}
@end

@interface MADQLTestDialectProvider : NSObject <MADQLSourceConnectionProvider>
@property (nonatomic, strong) NSURL *url;
@property (nonatomic, strong) MADCredential *credential;
@property (nonatomic) NSUInteger connectionCalls;
@end

@implementation MADQLTestDialectProvider
- (instancetype)init {
	if (self = [super init]) {
		_credential = [[MADCredential alloc] initWithUsername: @"fixture" andPassword: @"fixture"];
	}
	return self;
}
- (MADDatabaseConnection *)connectionForSource:(MADQLSourceDescriptor *)__unused source
										 error:(NSError * __autoreleasing *)__unused error {
	self.connectionCalls += 1;
	MADDatabaseConnectionSqlite3 *connection = [[MADDatabaseConnectionSqlite3 alloc] initWithUrl: self.url];
#if !__has_feature(objc_arc)
	return [connection autorelease];
#else
	return connection;
#endif
}
- (MADCredential *)credentialForSource:(MADQLSourceDescriptor *)__unused source
								 error:(NSError * __autoreleasing *)__unused error {
	return self.credential;
}
@end

#pragma mark - Helpers

static NSURL *MADQLCreateSQLiteFile(NSString *name, NSArray<NSString *> *statements) {
	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:
						   [NSString stringWithFormat: @"madql-tests-%@", NSUUID.UUID.UUIDString]];
	[[NSFileManager defaultManager] createDirectoryAtPath: directory
							  withIntermediateDirectories: YES
											   attributes: nil
													error: NULL];
	NSString *path = [directory stringByAppendingPathComponent: name];
	sqlite3 *database = NULL;
	XCTAssertEqual(sqlite3_open(path.UTF8String, &database), SQLITE_OK);
	for (NSString *statement in statements) {
		char *message = NULL;
		int result = sqlite3_exec(database, statement.UTF8String, NULL, NULL, &message);
		if (result != SQLITE_OK) {
			NSLog(@"SQLite fixture error: %s", message ?: "unknown");
		}
		XCTAssertEqual(result, SQLITE_OK);
		sqlite3_free(message);
	}
	sqlite3_close(database);
	return [NSURL fileURLWithPath: path];
}

static MADQLSourceDescriptor *MADQLSQLiteSource(NSString *name, NSURL *url) {
	return [[MADQLSourceDescriptor alloc] initWithLogicalName: name
												  driverToken: @"sqlite3"
														 host: nil
														 port: 0
													 database: nil
													 instance: nil
													 filePath: url.path];
}

static NSDictionary<NSString *, MADQLSourceDescriptor *> *MADQLBindingsForSources(NSDictionary<NSString *, NSURL *> *urls) {
	NSMutableDictionary<NSString *, MADQLSourceDescriptor *> *bindings = [NSMutableDictionary dictionary];
	for (NSString *name in urls) {
		bindings[name] = MADQLSQLiteSource(name, urls[name]);
	}
	return bindings;
}

static NSDictionary<NSString *, MADQLSourceDescriptor *> *MADQLDummyBindings(void) {
	return @{
		@"alpha": MADQLSQLiteSource(@"alpha", [NSURL fileURLWithPath: @"/tmp/madql-alpha.sqlite3"]),
		@"beta": MADQLSQLiteSource(@"beta", [NSURL fileURLWithPath: @"/tmp/madql-beta.sqlite3"]),
	};
}

static NSDictionary<NSString *, NSURL *> *MADQLFixtureSources(void) {
	NSURL *alpha = MADQLCreateSQLiteFile(@"alpha.sqlite3", @[
		@"CREATE TABLE Orders(OrderId INTEGER PRIMARY KEY, OrderCode TEXT, OrderDay TEXT, AccountId INTEGER);",
		@"CREATE TABLE Lines(OrderId INTEGER, Item TEXT, Qty INTEGER, LineTotal NUMERIC(12,2));",
		@"CREATE TABLE \"Order.Table\"(\"total.amount\" NUMERIC(10,2), \"select\" TEXT);",
		@"INSERT INTO Orders VALUES (1,'K-1','2026-02-01',100),(2,'K-2','2026-02-02',100),(3,'K-3','2026-02-03',200),(4,'K-4','2026-02-04',300),(5,'K-5','2026-02-05',400);",
		@"INSERT INTO Lines VALUES (1,'Bolt',1,50.00),(1,'Nut',2,120.00),(1,'Washer',1,30.00),(2,'Gasket',1,25.00),(3,'Tape',1,15.00),(4,'Clip',1,5.00),(5,'Pin',1,7.00);",
		@"INSERT INTO \"Order.Table\" VALUES (12.50,'yes');",
	]);
	NSURL *beta = MADQLCreateSQLiteFile(@"beta.sqlite3", @[
		@"CREATE TABLE Accounts(AccountId INTEGER PRIMARY KEY, Email TEXT);",
		@"CREATE TABLE Notes(AccountId INTEGER, Body TEXT);",
		@"CREATE TABLE EmptyNotes(AccountId INTEGER, Body TEXT);",
		@"INSERT INTO Accounts VALUES (100,'north@example.invalid'),(200,'south@example.invalid'),(300,'west@example.invalid'),(500,'orphan@example.invalid');",
		@"INSERT INTO Notes VALUES (100,'note-a'),(100,'note-b'),(100,'note-c'),(300,NULL);",
	]);
	return @{ @"alpha": alpha, @"beta": beta };
}

static NSDictionary<NSString *, NSURL *> *MADQLBigFixture(NSUInteger rowCount, NSString *fileName) {
	NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject: @"CREATE TABLE Big(id INTEGER, label TEXT);"];
	[statements addObject: @"BEGIN;"];
	for (NSUInteger i = 1; i <= rowCount; i++) {
		[statements addObject: [NSString stringWithFormat: @"INSERT INTO Big VALUES (%lu, 'row-%lu');",
								(unsigned long)i, (unsigned long)i]];
	}
	[statements addObject: @"COMMIT;"];
	NSURL *url = MADQLCreateSQLiteFile(fileName, statements);
	return @{ @"big": url };
}

static NSDictionary<NSString *, NSURL *> *MADQLProbeBigFixture(NSUInteger rowCount, NSString *fileName) {
	NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject: @"CREATE TABLE Base(id INTEGER, label TEXT);"];
	[statements addObject: @"BEGIN;"];
	for (NSUInteger i = 1; i <= rowCount; i++) {
		[statements addObject: [NSString stringWithFormat: @"INSERT INTO Base VALUES (%lu, 'row-%lu');",
								(unsigned long)i, (unsigned long)i]];
	}
	[statements addObject: @"COMMIT;"];
	[statements addObject: @"CREATE VIEW Big AS SELECT madql_test_probe(a.id) AS id, a.label AS label "
							@"FROM Base AS a INNER JOIN Base AS b ON a.id <= b.id "
							@"INNER JOIN Base AS c ON b.id <= c.id;"];
	NSURL *url = MADQLCreateSQLiteFile(fileName, statements);
	return @{ @"big": url };
}

#pragma mark - Test-process temporary directory isolation

#if !defined(__APPLE__)
// Each GNUstep test executable gets its own temporary root, so parallel test
// processes cannot observe or interfere with each other's MADQL workspaces and
// scratch files.  GNUstep on Linux resolves NSTemporaryDirectory() from a
// cached NSProcessInfo environment snapshot, so after creating the private root
// the constructor installs an environment hook that exposes it as TMP, TEMP
// and TMPDIR.  Windows GetTempPath() reads the process environment updated
// below.  Apple's NSTemporaryDirectory() is a fixed per-user path; Apple tests
// instead rely on per-thread workspace ownership below.
#if defined(_WIN32)
static char MADQLTestPrivateTemporaryPath[1024];
#else
static char MADQLTestPrivateTemporaryPath[PATH_MAX];
#endif

#if defined(_WIN32)
static void MADQLTestInstallEnvironmentObservation(void) {
}
#else
static IMP MADQLTestEnvironmentOriginalIMP = NULL;

static id MADQLTestEnvironmentObservation(id self, SEL _cmd) {
	NSDictionary *original = ((id (*)(id, SEL))MADQLTestEnvironmentOriginalIMP)(self, _cmd);
	NSMutableDictionary *environment = original != nil
		? [NSMutableDictionary dictionaryWithDictionary: original]
		: [NSMutableDictionary dictionary];
	if (MADQLTestPrivateTemporaryPath[0] != '\0') {
		NSString *root = [NSString stringWithUTF8String: MADQLTestPrivateTemporaryPath];
		environment[@"TMP"] = root;
		environment[@"TEMP"] = root;
		environment[@"TMPDIR"] = root;
	}
	return environment;
}

static void MADQLTestInstallEnvironmentObservation(void) {
	static BOOL installed = NO;
	if (installed) return;
	installed = YES;
	Method method = class_getInstanceMethod([NSProcessInfo class], @selector(environment));
	if (method != NULL) {
		MADQLTestEnvironmentOriginalIMP = method_setImplementation(method, (IMP)MADQLTestEnvironmentObservation);
	}
}
#endif

static void MADQLTestPreparePrivateTemporaryDirectory(void) __attribute__((constructor));
static void MADQLTestPreparePrivateTemporaryDirectory(void) {
#if defined(_WIN32)
	const char *base = getenv("TEMP");
	if (base == NULL || base[0] == '\0') base = getenv("TMP");
	if (base == NULL || base[0] == '\0') base = getenv("TMPDIR");
	if (base == NULL || base[0] == '\0') base = "C:\\Windows\\Temp";
	char path[1024];
	snprintf(path, sizeof(path), "%s\\mad-madql-tests-%lu-%lu", base,
			 (unsigned long)_getpid(), (unsigned long)time(NULL));
	if (_mkdir(path) == 0) {
		strncpy(MADQLTestPrivateTemporaryPath, path, sizeof(MADQLTestPrivateTemporaryPath) - 1);
		_putenv_s("TMP", path);
		_putenv_s("TEMP", path);
	}
#else
	const char *base = getenv("TMP");
	if (base == NULL || base[0] == '\0') base = getenv("TEMP");
	if (base == NULL || base[0] == '\0') base = getenv("TMPDIR");
	if (base == NULL || base[0] == '\0') base = "/tmp";
	char path[PATH_MAX];
	snprintf(path, sizeof(path), "%s/mad-madql-tests-XXXXXX", base);
	char *created = mkdtemp(path);
	if (created != NULL) {
		strncpy(MADQLTestPrivateTemporaryPath, created, sizeof(MADQLTestPrivateTemporaryPath) - 1);
		setenv("TMP", created, 1);
		setenv("TEMP", created, 1);
		setenv("TMPDIR", created, 1);
	}
#endif
	MADQLTestInstallEnvironmentObservation();
}
#endif

#pragma mark - Operation-specific workspace ownership observation (test-only)

/// Records mad-run-* workspaces created by this test process, per thread, by
/// observing NSFileManager directory creation.  The production executor is not
/// modified: the hook only remembers the exact paths created on the current
/// test thread so cleanup assertions can verify those paths were removed without
/// scanning NSTemporaryDirectory() for another concurrent process's work.
@interface MADQLTestWorkspaceObserver : NSObject
+ (void)install;
+ (NSUInteger)mark;
+ (NSArray<NSString *> *)createdPathsSinceMark:(NSUInteger)mark;
+ (NSSet<NSString *> *)existingWorkspaceNames;
+ (void)recordCreatedPath:(NSString *)path;
@end

static IMP MADQLTestCreateDirectoryOriginalIMP = NULL;
static NSObject *MADQLTestObserverLock = nil;

static BOOL MADQLTestCreateDirectoryObservation(id self, SEL _cmd, NSString *path,
												BOOL withIntermediateDirectories,
												NSDictionary *attributes,
												NSError **error) {
	BOOL result = ((BOOL (*)(id, SEL, NSString *, BOOL, NSDictionary *, NSError **))MADQLTestCreateDirectoryOriginalIMP)(
		self, _cmd, path, withIntermediateDirectories, attributes, error);
	if (result && path.length > 0 && [[path lastPathComponent] hasPrefix: @"mad-run-"]) {
		[MADQLTestWorkspaceObserver recordCreatedPath: path];
	}
	return result;
}

@implementation MADQLTestWorkspaceObserver

+ (void)initialize {
	if (self != [MADQLTestWorkspaceObserver class]) return;
	MADQLTestObserverLock = [[NSObject alloc] init];
	Method method = class_getInstanceMethod([NSFileManager class],
										   @selector(createDirectoryAtPath:withIntermediateDirectories:attributes:error:));
	if (method != NULL) {
		MADQLTestCreateDirectoryOriginalIMP = method_setImplementation(method, (IMP)MADQLTestCreateDirectoryObservation);
	}
}

+ (void)install {
	// Trigger +initialize and the NSFileManager hook before any operation runs.
	(void)MADQLTestObserverLock;
}

+ (NSMutableArray<NSString *> *)pathsForCurrentThreadLocked {
	NSMutableDictionary *threadDictionary = [[NSThread currentThread] threadDictionary];
	NSMutableArray<NSString *> *paths = threadDictionary[@"MADQLTestObservedWorkspacePaths"];
	if (paths == nil) {
		paths = [[NSMutableArray alloc] init];
		threadDictionary[@"MADQLTestObservedWorkspacePaths"] = paths;
	}
	return paths;
}

+ (void)recordCreatedPath:(NSString *)path {
	if (path.length == 0) return;
	@synchronized(MADQLTestObserverLock) {
		[[self pathsForCurrentThreadLocked] addObject: [path copy]];
	}
}

+ (NSUInteger)mark {
	@synchronized(MADQLTestObserverLock) {
		return [self pathsForCurrentThreadLocked].count;
	}
}

+ (NSArray<NSString *> *)createdPathsSinceMark:(NSUInteger)mark {
	@synchronized(MADQLTestObserverLock) {
		NSMutableArray<NSString *> *paths = [self pathsForCurrentThreadLocked];
		if (mark >= paths.count) return @[];
		return [paths subarrayWithRange: NSMakeRange(mark, paths.count - mark)];
	}
}

+ (NSSet<NSString *> *)existingWorkspaceNames {
	NSArray<NSString *> *paths = nil;
	@synchronized(MADQLTestObserverLock) {
		paths = [[self pathsForCurrentThreadLocked] copy];
	}
	NSMutableSet<NSString *> *names = [NSMutableSet set];
	NSFileManager *fileManager = [NSFileManager defaultManager];
	for (NSString *path in paths) {
		if ([fileManager fileExistsAtPath: path]) [names addObject: path.lastPathComponent];
	}
	return names;
}

@end

static BOOL MADQLWorkspacePathsAllRemoved(NSArray<NSString *> *paths, NSString **outLeakedPath) {
	NSFileManager *fileManager = [NSFileManager defaultManager];
	for (NSString *path in paths) {
		if ([fileManager fileExistsAtPath: path]) {
			if (outLeakedPath != NULL) *outLeakedPath = path.lastPathComponent;
			return NO;
		}
	}
	return YES;
}

static NSUInteger MADQLWorkspaceFixtureRowCount(NSUInteger workerIndex) {
	return 16 + workerIndex;
}

static long long MADQLWorkspaceFixtureRowID(NSUInteger workerIndex, NSUInteger rowIndex) {
	return (long long)((workerIndex + 1) * 1000 + rowIndex + 1);
}

static NSString *MADQLWorkspaceFixtureLabel(NSUInteger workerIndex, NSUInteger rowIndex) {
	return [NSString stringWithFormat: @"worker-%lu-row-%02lu",
			(unsigned long)workerIndex, (unsigned long)rowIndex];
}

static NSDictionary<NSString *, NSURL *> *MADQLWorkspaceFixture(NSUInteger workerIndex, NSString *fileName) {
	NSUInteger rowCount = MADQLWorkspaceFixtureRowCount(workerIndex);
	NSMutableArray<NSString *> *statements = [NSMutableArray arrayWithObject: @"CREATE TABLE Big(id INTEGER, label TEXT);"];
	[statements addObject: @"BEGIN;"];
	for (NSUInteger rowIndex = 0; rowIndex < rowCount; rowIndex++) {
		[statements addObject: [NSString stringWithFormat: @"INSERT INTO Big VALUES (%lld, '%@');",
								MADQLWorkspaceFixtureRowID(workerIndex, rowIndex),
								MADQLWorkspaceFixtureLabel(workerIndex, rowIndex)]];
	}
	[statements addObject: @"COMMIT;"];
	NSURL *url = MADQLCreateSQLiteFile(fileName, statements);
	return @{ @"big": url };
}

@interface MADQLTestWorkspaceConcurrentWorker : NSObject
@property (nonatomic, copy) NSString *query;
@property (nonatomic, copy) NSDictionary<NSString *, NSURL *> *urls;
@property (nonatomic, assign) NSUInteger workerIndex;
@property (nonatomic, assign) NSUInteger expectedRowCount;
@property (nonatomic, assign) BOOL finished;
@property (nonatomic, assign) BOOL succeeded;
@property (nonatomic, copy) NSString *failure;
- (void)run:(id)__unused unused;
- (BOOL)isFinished;
- (BOOL)isSucceeded;
- (NSString *)failureMessage;
@end

@implementation MADQLTestWorkspaceConcurrentWorker
- (void)run:(id)__unused unused {
	@autoreleasepool {
		BOOL succeeded = NO;
		NSString *failure = nil;
		@try {
			NSUInteger mark = [MADQLTestWorkspaceObserver mark];
			NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLBindingsForSources(self.urls);
			MADQLStatementParseResult *parsed = MADQLParseStatement(self.query);
			MADQLBoundStatement *bound = parsed.succeeded
				? [MADQLBinder bindStatement: parsed.statement bindings: bindings catalog: nil]
				: nil;
			if (!parsed.succeeded) {
				failure = [NSString stringWithFormat: @"worker %lu query parse failed: %@",
						   (unsigned long)self.workerIndex, parsed.diagnostics];
			} else if (bound == nil || !bound.succeeded) {
				failure = [NSString stringWithFormat: @"worker %lu query bind failed: %@",
						   (unsigned long)self.workerIndex, bound.diagnostics ?: @[]];
			} else {
				NSError *error = nil;
				MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
				provider.urls = self.urls;
				MADQLExecutor *executor = [[MADQLExecutor alloc] initWithBoundStatement: bound
																				 bindings: bindings
																				 provider: provider
																				  options: nil];
				MADQueryResult *result = [executor executeWithError: &error];
				NSArray<NSArray *> *rows = result.rows;
				NSArray<NSString *> *paths = [MADQLTestWorkspaceObserver createdPathsSinceMark: mark];
				NSString *leaked = nil;
				BOOL removed = MADQLWorkspacePathsAllRemoved(paths, &leaked);
				BOOL exact = (result != nil && error == nil &&
							  result.rowCount == self.expectedRowCount &&
							  result.returned == self.expectedRowCount &&
							  !result.truncated &&
							  rows.count == self.expectedRowCount &&
							  result.columns.count == 2 &&
							  result.columns[0].kind == MADQueryValueKindInteger &&
							  result.columns[1].kind == MADQueryValueKindText);
				for (NSUInteger rowIndex = 0; exact && rowIndex < rows.count; rowIndex++) {
					NSArray *row = rows[rowIndex];
					long long expectedID = MADQLWorkspaceFixtureRowID(self.workerIndex, rowIndex);
					NSString *expectedLabel = MADQLWorkspaceFixtureLabel(self.workerIndex, rowIndex);
					exact = (row.count == 2 &&
							 [row[0] isKindOfClass: [NSNumber class]] &&
							 [row[0] longLongValue] == expectedID &&
							 [row[1] isKindOfClass: [NSString class]] &&
							 [row[1] isEqual: expectedLabel]);
				}
				succeeded = (exact && paths.count > 0 && removed);
				if (!succeeded) {
					failure = [NSString stringWithFormat:
							   @"worker=%lu exact=%d result=%d error=%@ rows=%lu expected=%lu workspaces=%lu removed=%d leaked=%@",
							   (unsigned long)self.workerIndex, exact ? 1 : 0,
							   result != nil ? 1 : 0, error.localizedDescription ?: @"none",
							   (unsigned long)rows.count, (unsigned long)self.expectedRowCount,
							   (unsigned long)paths.count, removed ? 1 : 0, leaked ?: @"none"];
				}
			}
		} @catch (NSException *exception) {
			succeeded = NO;
			failure = [NSString stringWithFormat: @"exception: %@", exception.reason ?: exception.name];
		}
		@synchronized(self) {
			self.succeeded = succeeded;
			self.failure = failure;
		}
	}
	// Publish completion only after the autorelease pool and its temporaries are gone.
	@synchronized(self) { self.finished = YES; }
}

- (BOOL)isFinished {
	@synchronized(self) { return self.finished; }
}

- (BOOL)isSucceeded {
	@synchronized(self) { return self.succeeded; }
}

- (NSString *)failureMessage {
	NSString *failure = nil;
	@synchronized(self) {
		failure = self.failure;
#if !__has_feature(objc_arc)
		failure = [[failure retain] autorelease];
#endif
	}
	return failure;
}
@end


static NSSet<NSString *> *MADQLTemporaryEntryNames(void) {
	[MADQLTestWorkspaceObserver install];
	return [MADQLTestWorkspaceObserver existingWorkspaceNames];
}

static NSSet<NSString *> *MADQLUnownedTemporaryEntryNames(void) {
	NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath: NSTemporaryDirectory()
																				   error: NULL];
	return [NSSet setWithArray: names ?: @[]];
}

static NSArray<NSString *> *MADQLNewTemporaryEntryNames(NSSet<NSString *> *before, NSSet<NSString *> *after) {
	NSMutableArray<NSString *> *added = [NSMutableArray array];
	for (NSString *name in after) {
		if (![before containsObject: name]) [added addObject: name];
	}
	return added;
}

static MADQLFieldInfo *MADQLField(NSString *name, NSString *typeName, MADQueryValueKind kind) {
	return [[MADQLFieldInfo alloc] initWithName: name typeName: typeName kind: kind];
}

static MADQLTableInfo *MADQLTable(NSString *name, NSArray<MADQLFieldInfo *> *fields) {
	return [[MADQLTableInfo alloc] initWithName: name fields: fields];
}

static MADQLTestCatalog *MADQLFixtureCatalog(void) {
	MADQLTestCatalog *catalog = [[MADQLTestCatalog alloc] init];
	MADQLTableInfo *orders = MADQLTable(@"Orders", @[
		MADQLField(@"OrderId", @"Integer", MADQueryValueKindInteger),
		MADQLField(@"OrderCode", @"String", MADQueryValueKindText),
		MADQLField(@"OrderDay", @"String", MADQueryValueKindText),
		MADQLField(@"AccountId", @"Integer", MADQueryValueKindInteger),
	]);
	MADQLTableInfo *lines = MADQLTable(@"Lines", @[
		MADQLField(@"OrderId", @"Integer", MADQueryValueKindInteger),
		MADQLField(@"Item", @"String", MADQueryValueKindText),
		MADQLField(@"Qty", @"Integer", MADQueryValueKindInteger),
		MADQLField(@"LineTotal", @"Decimal", MADQueryValueKindNumber),
	]);
	MADQLTableInfo *orderTable = MADQLTable(@"Order.Table", @[
		MADQLField(@"total.amount", @"Decimal", MADQueryValueKindNumber),
		MADQLField(@"select", @"String", MADQueryValueKindText),
	]);
	MADQLTableInfo *accounts = MADQLTable(@"Accounts", @[
		MADQLField(@"AccountId", @"Integer", MADQueryValueKindInteger),
		MADQLField(@"Email", @"String", MADQueryValueKindText),
	]);
	MADQLTableInfo *notes = MADQLTable(@"Notes", @[
		MADQLField(@"AccountId", @"Integer", MADQueryValueKindInteger),
		MADQLField(@"Body", @"String", MADQueryValueKindText),
	]);
	catalog.tables = @{
		@"alpha": @[ orders, lines, orderTable ],
		@"beta": @[ accounts, notes ],
	};
	return catalog;
}

static NSString *MADQLExplicitProgram(void) {
	return @"SELECT x.OrderCode, x.OrderDay, x.Item, x.Qty, x.LineTotal, y.Email, y.Body\n"
		   @"FROM (SELECT o.OrderCode, o.OrderDay, o.AccountId, l.Item, l.Qty, l.LineTotal\n"
		   @"      FROM alpha.Orders AS o INNER JOIN alpha.Lines AS l ON o.OrderId = l.OrderId) AS x\n"
		   @"LEFT OUTER JOIN (SELECT a.AccountId, a.Email, n.Body\n"
		   @"      FROM beta.Accounts AS a LEFT OUTER JOIN beta.Notes AS n ON a.AccountId = n.AccountId) AS y\n"
		   @"    ON x.AccountId = y.AccountId\n"
		   @"ORDER BY x.OrderCode ASC;";
}

static NSString *MADQLAbbreviatedProgram(void) {
	return @"select x.OrderCode, x.OrderDay, x.Item, x.Qty, x.LineTotal, y.Email, y.Body\n"
		   @"from (select o.OrderCode, o.OrderDay, o.AccountId, l.Item, l.Qty, l.LineTotal\n"
		   @"      from alpha.Orders o join alpha.Lines l on o.OrderId = l.OrderId) x\n"
		   @"left join (select a.AccountId, a.Email, n.Body\n"
		   @"      from beta.Accounts a left join beta.Notes n on a.AccountId = n.AccountId) y\n"
		   @"    on x.AccountId = y.AccountId\n"
		   @"order by x.OrderCode";
}

static MADQLStatement *MADQLParseExpectSuccess(NSString *text) {
	MADQLStatementParseResult *result = MADQLParseStatement(text);
	XCTAssertNotNil(result);
	XCTAssertTrue(result.succeeded, @"diagnostics: %@", result.diagnostics);
	XCTAssertNotNil(result.statement, @"diagnostics: %@", result.diagnostics);
	XCTAssertEqual(result.diagnostics.count, 0, @"diagnostics: %@", result.diagnostics);
	return result.statement;
}

static MADQLBoundStatement *MADQLBindExpectSuccess(NSString *text,
													NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings,
													id<MADQLSourceCatalog> catalog) {
	MADQLStatement *statement = MADQLParseExpectSuccess(text);
	if (statement == nil) return nil;
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: statement bindings: bindings catalog: catalog];
	XCTAssertNotNil(bound);
	XCTAssertTrue(bound.succeeded, @"diagnostics: %@", bound.diagnostics);
	XCTAssertEqual(bound.diagnostics.count, 0, @"diagnostics: %@", bound.diagnostics);
	return bound;
}

static MADQLBoundStatement *MADQLBindExpectFailure(NSString *text,
													NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings,
													id<MADQLSourceCatalog> catalog) {
	MADQLStatement *statement = MADQLParseExpectSuccess(text);
	if (statement == nil) return nil;
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: statement bindings: bindings catalog: catalog];
	XCTAssertNotNil(bound);
	XCTAssertFalse(bound.succeeded, @"expected the statement to fail binding");
	XCTAssertGreaterThan(bound.diagnostics.count, 0u);
	return bound;
}

static NSArray<MADQLDiagnostic *> *MADQLDiagnosticsForProgram(NSString *text,
															  NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings,
															  id<MADQLSourceCatalog> catalog) {
	MADQLStatementParseResult *parsed = MADQLParseStatement(text);
	if (!parsed.succeeded) return parsed.diagnostics;
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: parsed.statement bindings: bindings catalog: catalog];
	if (bound.succeeded) return @[];
	return bound.diagnostics;
}

static BOOL MADQLHasDiagnostic(NSArray<MADQLDiagnostic *> *diagnostics,
							   NSArray<NSString *> *codes,
							   NSString * _Nullable reason) {
	for (MADQLDiagnostic *diagnostic in diagnostics) {
		if (![codes containsObject: diagnostic.code]) continue;
		if (reason == nil || [diagnostic.reason isEqualToString: reason]) return YES;
	}
	return NO;
}

static BOOL MADQLArrayContainsToken(NSArray<NSString *> *array, NSString *token) {
	NSString *needle = token.lowercaseString;
	for (NSString *item in array) {
		if (![item isKindOfClass: [NSString class]]) continue;
		if ([item.lowercaseString rangeOfString: needle].location != NSNotFound) return YES;
	}
	return NO;
}

static BOOL MADQLWarningsMentionFanout(NSArray<NSString *> *warnings) {
	for (NSString *warning in warnings) {
		NSString *lower = warning.lowercaseString;
		if ([lower rangeOfString: @"fan"].location != NSNotFound ||
			[lower rangeOfString: @"multipl"].location != NSNotFound ||
			[lower rangeOfString: @"repeat"].location != NSNotFound ||
			[lower rangeOfString: @"unique"].location != NSNotFound) {
			return YES;
		}
	}
	return NO;
}

static NSUInteger MADQLUTF8Offset(NSString *text, NSUInteger location) {
	return [[text substringToIndex: location] lengthOfBytesUsingEncoding: NSUTF8StringEncoding];
}

static NSString *MADQLUTF8Slice(NSString *text, MADQLSpan *span) {
	if (span == nil || span.startByte == NSNotFound || span.endByte < span.startByte) return nil;
	NSData *data = [text dataUsingEncoding: NSUTF8StringEncoding];
	if (span.endByte > data.length) return nil;
	NSData *slice = [data subdataWithRange: NSMakeRange(span.startByte, span.endByte - span.startByte)];
	return [[NSString alloc] initWithData: slice encoding: NSUTF8StringEncoding];
}

static NSString *MADQLCellString(id value) {
	if (value == nil || [value isKindOfClass: [NSNull class]]) return @"NULL";
	if ([value isKindOfClass: [NSString class]]) return value;
	if ([value isKindOfClass: [NSNumber class]]) return [value stringValue];
	return [value description];
}

static NSString *MADQLRowString(NSArray *row) {
	NSMutableArray<NSString *> *cells = [NSMutableArray arrayWithCapacity: row.count];
	for (id value in row) [cells addObject: MADQLCellString(value)];
	return [cells componentsJoinedByString: @"|"];
}

static NSArray<NSString *> *MADQLRowStringsInOrder(MADQueryResult *result) {
	NSMutableArray<NSString *> *rows = [NSMutableArray arrayWithCapacity: result.rows.count];
	for (NSArray *row in result.rows) [rows addObject: MADQLRowString(row)];
	return rows;
}

static NSArray<NSString *> *MADQLSortedStrings(NSArray<NSString *> *strings) {
	return [strings sortedArrayUsingSelector: @selector(compare:)];
}

static NSArray<NSString *> *MADQLSortedRowStrings(MADQueryResult *result) {
	return MADQLSortedStrings(MADQLRowStringsInOrder(result));
}

static NSArray<NSString *> *MADQLColumnKeys(MADQueryResult *result) {
	NSMutableArray<NSString *> *keys = [NSMutableArray arrayWithCapacity: result.columns.count];
	for (MADQueryColumn *column in result.columns) [keys addObject: column.key];
	return keys;
}

static BOOL MADQLResultHasColumnKey(MADQueryResult *result, NSString *key) {
	return [result indexOfColumnWithKey: key] != NSNotFound;
}

static NSArray<NSString *> *MADQLExpectedNestedRowsSorted(void) {
	return MADQLSortedStrings(@[
		@"K-1|2026-02-01|Bolt|1|50.00|north@example.invalid|note-a",
		@"K-1|2026-02-01|Bolt|1|50.00|north@example.invalid|note-b",
		@"K-1|2026-02-01|Bolt|1|50.00|north@example.invalid|note-c",
		@"K-1|2026-02-01|Nut|2|120.00|north@example.invalid|note-a",
		@"K-1|2026-02-01|Nut|2|120.00|north@example.invalid|note-b",
		@"K-1|2026-02-01|Nut|2|120.00|north@example.invalid|note-c",
		@"K-1|2026-02-01|Washer|1|30.00|north@example.invalid|note-a",
		@"K-1|2026-02-01|Washer|1|30.00|north@example.invalid|note-b",
		@"K-1|2026-02-01|Washer|1|30.00|north@example.invalid|note-c",
		@"K-2|2026-02-02|Gasket|1|25.00|north@example.invalid|note-a",
		@"K-2|2026-02-02|Gasket|1|25.00|north@example.invalid|note-b",
		@"K-2|2026-02-02|Gasket|1|25.00|north@example.invalid|note-c",
		@"K-3|2026-02-03|Tape|1|15.00|south@example.invalid|NULL",
		@"K-4|2026-02-04|Clip|1|5.00|west@example.invalid|NULL",
		@"K-5|2026-02-05|Pin|1|7.00|NULL|NULL",
	]);
}

static MADQueryResult *MADQLExecuteProgramText(NSString *text,
											   NSDictionary<NSString *, NSURL *> *urls,
											   MADQLTestProvider *provider,
											   MADQLExecutionOptions *options,
											   NSError **error) {
	MADQLStatement *statement = MADQLParseExpectSuccess(text);
	if (statement == nil) return nil;
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLBindingsForSources(urls);
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: statement bindings: bindings catalog: nil];
	XCTAssertTrue(bound.succeeded, @"diagnostics: %@", bound.diagnostics);
	if (!bound.succeeded) return nil;
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithBoundStatement: bound
															 bindings: bindings
															 provider: provider
															  options: options];
	return [executor executeWithError: error];
}

#pragma mark - Stage 3D shared checks

#if __APPLE__
#define MADQL3D_CHECK(condition, message) XCTAssertTrue((condition), @"%s", (message))
#define MADQL3D_FALSE(condition, message) XCTAssertFalse((condition), @"%s", (message))
#define MADQL3D_EQ(left, right, message) do { \
	id _mad3dLeft = (left); \
	id _mad3dRight = (right); \
	BOOL _mad3dSame = (_mad3dLeft == _mad3dRight) || \
		(_mad3dLeft != nil && _mad3dRight != nil && [_mad3dLeft isEqual: _mad3dRight]); \
	XCTAssertTrue(_mad3dSame, @"%s (got %@ expected %@)", (message), _mad3dLeft, _mad3dRight); \
} while (0)
#else
#define MADQL3D_CHECK(condition, message) MAD_PASS((condition), "%s", (message))
#define MADQL3D_FALSE(condition, message) MAD_PASS(!(condition), "%s", (message))
#define MADQL3D_EQ(left, right, message) do { \
	id _mad3dLeft = (left); \
	id _mad3dRight = (right); \
	BOOL _mad3dSame = (_mad3dLeft == _mad3dRight) || \
		(_mad3dLeft != nil && _mad3dRight != nil && [_mad3dLeft isEqual: _mad3dRight]); \
	MAD_PASS(_mad3dSame, "%s (got %s expected %s)", (message), \
			 [[_mad3dLeft description] UTF8String] ?: "(null)", \
			 [[_mad3dRight description] UTF8String] ?: "(null)"); \
} while (0)
#endif

static MADQLTestCatalog *MADQL3DCatalogWithTables(NSDictionary<NSString *, NSArray<MADQLTableInfo *> *> *tables) {
	MADQLTestCatalog *catalog = [[MADQLTestCatalog alloc] init];
	catalog.tables = tables;
	return catalog;
}

static MADQLTableInfo *MADQL3DTable(NSString *name, NSArray<NSString *> *fieldSpecs) {
	NSMutableArray<MADQLFieldInfo *> *fields = [NSMutableArray array];
	for (NSString *spec in fieldSpecs) {
		NSArray<NSString *> *parts = [spec componentsSeparatedByString: @":"];
		MADQueryValueKind kind = MADQueryValueKindText;
		NSString *typeName = @"String";
		if (parts.count > 1) {
			if ([parts[1] isEqualToString: @"Integer"]) { kind = MADQueryValueKindInteger; typeName = @"Integer"; }
			else if ([parts[1] isEqualToString: @"Decimal"]) { kind = MADQueryValueKindNumber; typeName = @"Decimal"; }
			else if ([parts[1] isEqualToString: @"Boolean"]) { kind = MADQueryValueKindBoolean; typeName = @"Boolean"; }
		}
		[fields addObject: [[MADQLFieldInfo alloc] initWithName: parts[0] typeName: typeName kind: kind]];
	}
	return [[MADQLTableInfo alloc] initWithName: name fields: fields];
}

static MADQueryResult *MADQL3DExecuteCatalog(NSString *text,
											 NSDictionary<NSString *, NSURL *> *urls,
											 id<MADQLSourceCatalog> catalog,
											 MADQLExecutionOptions *options,
											 MADQLTestProvider *provider,
											 NSError **error) {
	MADQLStatementParseResult *parsed = MADQLParseStatement(text);
	if (!parsed.succeeded) {
		if (error) *error = MADQLErrorWithDiagnostics(parsed.diagnostics, @"parse");
		return nil;
	}
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLBindingsForSources(urls);
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: parsed.statement bindings: bindings catalog: catalog];
	if (!bound.succeeded) {
		if (error) *error = MADQLErrorWithDiagnostics(bound.diagnostics, @"bind");
		return nil;
	}
	if (provider == nil) {
		provider = [[MADQLTestProvider alloc] init];
		provider.urls = urls;
	}
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithBoundStatement: bound
																bindings: bindings
																provider: provider
																 options: options];
	return [executor executeWithError: error];
}

static NSArray<MADQLDiagnostic *> *MADQL3DBindDiagnostics(NSString *text, id<MADQLSourceCatalog> catalog) {
	MADQLStatementParseResult *parsed = MADQLParseStatement(text);
	if (!parsed.succeeded) return parsed.diagnostics;
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLBindingsForSources(@{
		@"sales": [NSURL fileURLWithPath: @"/tmp/madql-stage3d-sales.sqlite3"],
		@"web": [NSURL fileURLWithPath: @"/tmp/madql-stage3d-web.sqlite3"],
		@"north": [NSURL fileURLWithPath: @"/tmp/madql-stage3d-north.sqlite3"],
		@"south": [NSURL fileURLWithPath: @"/tmp/madql-stage3d-south.sqlite3"],
		@"west": [NSURL fileURLWithPath: @"/tmp/madql-stage3d-west.sqlite3"],
		@"catalog": [NSURL fileURLWithPath: @"/tmp/madql-stage3d-catalog.sqlite3"],
		@"finance": [NSURL fileURLWithPath: @"/tmp/madql-stage3d-finance.sqlite3"],
	});
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: parsed.statement bindings: bindings catalog: catalog];
	return bound.diagnostics ?: @[];
}

static MADQLTestCatalog *MADQL3DAcceptanceCatalog(void) {
	MADQLTableInfo *header = MADQL3DTable(@"InvoiceHeader", @[ @"InvoiceId:Integer", @"CustomerId:Integer" ]);
	MADQLTableInfo *rows = MADQL3DTable(@"InvoiceRows", @[ @"InvoiceId:Integer", @"LineNo:Integer", @"Product", @"AmountCents:Integer" ]);
	MADQLTableInfo *customer = MADQL3DTable(@"Customer", @[ @"CustomerId:Integer", @"Email" ]);
	MADQLTableInfo *reviews = MADQL3DTable(@"Reviews", @[ @"ReviewId:Integer", @"CustomerId:Integer", @"Review" ]);
	MADQLTableInfo *invoices = MADQL3DTable(@"Invoices", @[ @"InvoiceId:Integer", @"AmountCents:Integer" ]);
	MADQLTableInfo *lines = MADQL3DTable(@"Lines", @[ @"CustomerId:Integer", @"ProductId:Integer", @"Qty:Integer", @"UnitCents:Integer" ]);
	MADQLTableInfo *products = MADQL3DTable(@"Products", @[ @"ProductId:Integer", @"CostCents:Integer" ]);
	MADQLTableInfo *expenses = MADQL3DTable(@"Expenses", @[ @"CustomerId:Integer", @"ExpenseCents:Integer" ]);
	MADQLTableInfo *duplicates = MADQL3DTable(@"DuplicateLines", @[ @"InvoiceId:Integer", @"AmountCents:Integer" ]);
	MADQLTableInfo *texts = MADQL3DTable(@"TextData", @[ @"Id:Integer", @"Body" ]);
	return MADQL3DCatalogWithTables(@{
		@"sales": @[ header, rows, lines, duplicates ],
		@"web": @[ customer, reviews ],
		@"north": @[ invoices ],
		@"south": @[ invoices ],
		@"west": @[ invoices ],
		@"catalog": @[ products ],
		@"finance": @[ expenses, texts ],
	});
}

static NSDictionary<NSString *, NSURL *> *MADQL3DAcceptanceSources(void) {
	NSURL *sales = MADQLCreateSQLiteFile(@"stage3d-sales.sqlite3", @[
		@"CREATE TABLE InvoiceHeader(InvoiceId INTEGER PRIMARY KEY, CustomerId INTEGER);",
		@"CREATE TABLE InvoiceRows(InvoiceId INTEGER, LineNo INTEGER, Product TEXT, AmountCents INTEGER, PRIMARY KEY(InvoiceId, LineNo));",
		@"INSERT INTO InvoiceHeader VALUES (101,1),(102,2),(103,3),(104,4);",
		@"INSERT INTO InvoiceRows VALUES (101,1,'Pen',1000),(101,2,'Pad',500),(102,1,'Ink',2500),(103,1,'Clip',700),(104,1,'Box',300);",
		@"CREATE TABLE Lines(CustomerId INTEGER, ProductId INTEGER, Qty INTEGER, UnitCents INTEGER);",
		@"CREATE TABLE DuplicateLines(InvoiceId INTEGER, AmountCents INTEGER);",
		@"INSERT INTO Lines VALUES (1,10,2,1200),(1,11,1,600),(2,10,1,1200),(3,11,1,300);",
		@"INSERT INTO DuplicateLines VALUES (1,1000),(1,1000),(2,500);",
	]);
	NSURL *web = MADQLCreateSQLiteFile(@"stage3d-web.sqlite3", @[
		@"CREATE TABLE Customer(CustomerId INTEGER PRIMARY KEY, Email TEXT);",
		@"CREATE TABLE Reviews(ReviewId INTEGER PRIMARY KEY, CustomerId INTEGER, Review TEXT);",
		@"INSERT INTO Customer VALUES (1,'one@example.test'),(2,'two@example.test'),(4,'four@example.test');",
		@"INSERT INTO Reviews VALUES (11,1,'Good'),(12,1,'Again'),(41,4,'Good');",
	]);
	NSURL *north = MADQLCreateSQLiteFile(@"stage3d-north.sqlite3", @[
		@"CREATE TABLE Invoices(InvoiceId INTEGER PRIMARY KEY, AmountCents INTEGER);",
		@"INSERT INTO Invoices VALUES (1,1000),(2,2000),(3,NULL);",
	]);
	NSURL *south = MADQLCreateSQLiteFile(@"stage3d-south.sqlite3", @[
		@"CREATE TABLE Invoices(InvoiceId INTEGER PRIMARY KEY, AmountCents INTEGER);",
		@"INSERT INTO Invoices VALUES (1,1000),(4,500),(3,NULL);",
	]);
	NSURL *west = MADQLCreateSQLiteFile(@"stage3d-west.sqlite3", @[
		@"CREATE TABLE Invoices(InvoiceId INTEGER PRIMARY KEY, AmountCents INTEGER);",
		@"INSERT INTO Invoices VALUES (5,0),(6,-250),(2,2000);",
	]);
	NSURL *catalog = MADQLCreateSQLiteFile(@"stage3d-catalog.sqlite3", @[
		@"CREATE TABLE Products(ProductId INTEGER PRIMARY KEY, CostCents INTEGER);",
		@"INSERT INTO Products VALUES (10,700),(11,400);",
	]);
	NSURL *finance = MADQLCreateSQLiteFile(@"stage3d-finance.sqlite3", @[
		@"CREATE TABLE Expenses(CustomerId INTEGER, ExpenseCents INTEGER);",
		@"INSERT INTO Expenses VALUES (1,200),(1,100),(2,500);",
		@"CREATE TABLE TextData(Id INTEGER, Body TEXT);",
		@"INSERT INTO TextData VALUES (1, CAST(X'610062' AS TEXT)), (2, '  tab	 '), (3, 'é');",
	]);
	return @{ @"sales": sales, @"web": web, @"north": north, @"south": south,
			  @"west": west, @"catalog": catalog, @"finance": finance };
}

static NSString *MADQL3DProgramA1(void) {
	return @"SELECT h.InvoiceId, r.LineNo, r.Product, r.AmountCents, c.Email, v.ReviewId, v.Review "
		   @"FROM sales.InvoiceHeader AS h "
		   @"INNER JOIN sales.InvoiceRows AS r ON h.InvoiceId = r.InvoiceId "
		   @"LEFT JOIN web.Customer AS c ON h.CustomerId = c.CustomerId "
		   @"LEFT JOIN web.Reviews AS v ON c.CustomerId = v.CustomerId "
		   @"ORDER BY h.InvoiceId, r.LineNo, v.ReviewId;";
}

static void MADQL3DRunParserPrinterChecks(void) {
	NSString *unionText = @"SELECT a.InvoiceId AS v FROM sales.InvoiceHeader AS a "
						  @"UNION ALL SELECT b.InvoiceId FROM sales.InvoiceHeader AS b ORDER BY v;";
	MADQLStatementParseResult *parsed = MADQLParseStatement(unionText);
	MADQL3D_CHECK(parsed.succeeded, "the UNION ALL program parses");
	MADQLSelectQuery *root = parsed.statement.rootQuery;
	MADQL3D_CHECK(root.isSetQuery, "the root is a set query");
	MADQL3D_CHECK(root.setOperation == MADQLSetOperationUnionAll, "the operator is UNION ALL");
	MADQL3D_CHECK(root.setLeft != nil && root.setRight != nil, "the compound has two operands");
	NSString *canonical = MADQLCanonicalTextForStatement(parsed.statement);
	MADQL3D_CHECK([canonical rangeOfString: @"UNION ALL"].location != NSNotFound,
				  "canonical text keeps UNION ALL");
	MADQLStatementParseResult *again = MADQLParseStatement(canonical);
	MADQL3D_CHECK(again.succeeded, "the canonical compound text reparses");
	if (again.succeeded) {
		MADQL3D_EQ(MADQLCanonicalTextForStatement(again.statement), canonical,
				   "canonical compound printing is stable");
	}

	MADQLStatementParseResult *precedence = MADQLParseStatement(
		@"SELECT a.InvoiceId AS v FROM sales.InvoiceHeader AS a "
		@"UNION SELECT b.InvoiceId FROM sales.InvoiceHeader AS b "
		@"INTERSECT SELECT c.InvoiceId FROM sales.InvoiceHeader AS c;");
	MADQL3D_CHECK(precedence.succeeded, "UNION and INTERSECT parse");
	if (precedence.succeeded) {
		MADQL3D_CHECK(precedence.statement.rootQuery.setOperation == MADQLSetOperationUnionDistinct,
					  "UNION is the lower-precedence root");
		MADQL3D_CHECK(precedence.statement.rootQuery.setRight.setOperation == MADQLSetOperationIntersect,
					  "INTERSECT binds tighter than UNION");
	}
	MADQLStatementParseResult *parens = MADQLParseStatement(
		@"(SELECT a.InvoiceId AS v FROM sales.InvoiceHeader AS a "
		@"UNION SELECT b.InvoiceId FROM sales.InvoiceHeader AS b) "
		@"INTERSECT SELECT c.InvoiceId FROM sales.InvoiceHeader AS c;");
	MADQL3D_CHECK(parens.succeeded, "parenthesized UNION operand parses");
	if (parens.succeeded) {
		MADQL3D_CHECK(parens.statement.rootQuery.setOperation == MADQLSetOperationIntersect,
					  "parentheses override precedence");
		MADQL3D_CHECK(parens.statement.rootQuery.setLeft.setOperation == MADQLSetOperationUnionDistinct,
					  "the left operand is the parenthesized UNION");
	}

	MADQLStatementParseResult *intersectAll = MADQLParseStatement(
		@"SELECT a.InvoiceId FROM sales.InvoiceHeader AS a INTERSECT ALL SELECT b.InvoiceId FROM sales.InvoiceHeader AS b;");
	MADQL3D_FALSE(intersectAll.succeeded, "INTERSECT ALL is refused");
	if (!intersectAll.succeeded) {
		MADQL3D_CHECK(MADQLHasDiagnostic(intersectAll.diagnostics, @[ @"E_UNSUPPORTED" ], @"unsupported_set_variant"),
					  "INTERSECT ALL reports unsupported_set_variant");
	}
	MADQLStatementParseResult *exceptAll = MADQLParseStatement(
		@"SELECT a.InvoiceId FROM sales.InvoiceHeader AS a EXCEPT ALL SELECT b.InvoiceId FROM sales.InvoiceHeader AS b;");
	MADQL3D_FALSE(exceptAll.succeeded, "EXCEPT ALL is refused");
	if (!exceptAll.succeeded) {
		MADQL3D_CHECK(MADQLHasDiagnostic(exceptAll.diagnostics, @[ @"E_UNSUPPORTED" ], @"unsupported_set_variant"),
					  "EXCEPT ALL reports unsupported_set_variant");
	}
	MADQL3D_FALSE(MADQLParseStatement(@"SELECT CASE ELSE 1 END FROM sales.InvoiceHeader;").succeeded,
				  "an empty CASE is refused");
	MADQL3D_FALSE(MADQLParseStatement(@"SELECT CASE WHEN TRUE THEN 1 END FROM sales.InvoiceHeader;").succeeded,
				  "CASE without ELSE is refused");
	MADQL3D_FALSE(MADQLParseStatement(@"SELECT ABS(1, 2) FROM sales.InvoiceHeader;").succeeded,
				  "wrong scalar function arity is refused");
	MADQL3D_FALSE(MADQLParseStatement(@"SELECT NOPE(1) FROM sales.InvoiceHeader;").succeeded,
				  "unknown function calls are refused");

	NSString *exprText = @"SELECT round, upper, union FROM sales.InvoiceHeader AS union "
						 @"WHERE ABS(-1) = 1 AND 7 % 3 = 1 "
						 @"AND CAST('1.5' AS DECIMAL(10, 2)) = 1.50 "
						 @"AND NULLIF(1, 2) = 1 AND SUBSTRING('abc', 1, 2) = 'ab' "
						 @"AND ROUND(2.5, 0) = 3 AND CEILING(1.2) = 2 AND FLOOR(-1.2) = -2 "
						 @"AND LENGTH('abc') = 3 AND TRIM(' x ') = 'x' AND LOWER('A') = 'a';";
	MADQLStatementParseResult *exprs = MADQLParseStatement(exprText);
	MADQL3D_CHECK(exprs.succeeded, "contextual names and scalar expressions parse");
	if (exprs.succeeded) {
		NSString *exprCanonical = MADQLCanonicalTextForStatement(exprs.statement);
		MADQL3D_CHECK([exprCanonical rangeOfString: @"AS union"].location != NSNotFound,
					  "a keyword-like alias remains a valid identifier");
		MADQL3D_CHECK([exprCanonical rangeOfString: @"CAST('1.5' AS DECIMAL(10, 2))"].location != NSNotFound,
					  "CAST canonical spelling is stable");
		MADQLStatementParseResult *re = MADQLParseStatement(exprCanonical);
		MADQL3D_CHECK(re.succeeded, "canonical expression text reparses");
		if (re.succeeded) {
			MADQL3D_EQ(MADQLCanonicalTextForStatement(re.statement), exprCanonical,
					   "canonical expression printing is stable");
		}
	}

	MADQLTestCatalog *catalog = MADQL3DAcceptanceCatalog();
	NSArray<MADQLDiagnostic *> *arity = MADQL3DBindDiagnostics(
		@"SELECT a.InvoiceId FROM sales.InvoiceHeader AS a UNION ALL SELECT b.InvoiceId, b.CustomerId FROM sales.InvoiceHeader AS b;",
		catalog);
	MADQL3D_CHECK(MADQLHasDiagnostic(arity, @[ @"E_TYPE" ], @"incompatible_column_count"),
				  "unequal compound arity is a typed diagnostic");
	NSArray<MADQLDiagnostic *> *kinds = MADQL3DBindDiagnostics(
		@"SELECT a.InvoiceId FROM sales.InvoiceHeader AS a UNION ALL SELECT b.Email FROM web.Customer AS b;",
		catalog);
	MADQL3D_CHECK(MADQLHasDiagnostic(kinds, @[ @"E_TYPE" ], @"incompatible_types"),
				  "incompatible compound kinds are refused");
	NSArray<MADQLDiagnostic *> *nulls = MADQL3DBindDiagnostics(
		@"SELECT NULL AS v FROM sales.InvoiceHeader UNION ALL SELECT NULL AS v FROM sales.InvoiceHeader;",
		catalog);
	MADQL3D_CHECK(MADQLHasDiagnostic(nulls, @[ @"E_TYPE" ], @"untyped_null"),
				  "all-NULL compound columns need a cast");
	NSArray<MADQLDiagnostic *> *leaked = MADQL3DBindDiagnostics(
		@"SELECT a.InvoiceId AS v FROM sales.InvoiceHeader AS a "
		@"UNION ALL SELECT b.InvoiceId FROM sales.InvoiceHeader AS b ORDER BY a.InvoiceId;",
		catalog);
	MADQL3D_CHECK(MADQLHasDiagnostic(leaked, @[ @"E_FIELD" ], @"unknown_output"),
				  "compound ORDER BY cannot use an arm alias");
	NSArray<MADQLDiagnostic *> *remainder = MADQL3DBindDiagnostics(
		@"SELECT a.InvoiceId % a.CustomerId AS r FROM sales.InvoiceHeader AS a;", catalog);
	MADQL3D_CHECK(remainder.count == 0, "integer remainder binds");
	NSArray<MADQLDiagnostic *> *decimalRemainder = MADQL3DBindDiagnostics(
		@"SELECT 5.0 % 2 AS r FROM sales.InvoiceHeader;", catalog);
	MADQL3D_CHECK(MADQLHasDiagnostic(decimalRemainder, @[ @"E_TYPE" ], @"incompatible_types"),
				  "decimal remainder is refused");
	NSArray<MADQLDiagnostic *> *badCast = MADQL3DBindDiagnostics(
		@"SELECT CAST(a.Email AS DATE) AS d FROM web.Customer AS a;", catalog);
	MADQL3D_CHECK(badCast.count == 0, "text-to-date CAST binds with runtime validation");
	NSArray<MADQLDiagnostic *> *unsupportedCast = MADQL3DBindDiagnostics(
		@"SELECT CAST(1.5 AS BOOLEAN) AS b FROM sales.InvoiceHeader;", catalog);
	MADQL3D_CHECK(MADQLHasDiagnostic(unsupportedCast, @[ @"E_TYPE" ], @"unsupported_cast"),
				  "unsupported CAST matrix cells are refused statically");

	// Contextual set words remain valid shorthand aliases when not followed by an operand.
	MADQLStatementParseResult *aliasUnion = MADQLParseStatement(@"SELECT a.InvoiceId union FROM sales.InvoiceHeader AS a;");
	MADQL3D_CHECK(aliasUnion.succeeded && aliasUnion.statement.rootQuery.selectItems.count == 1 &&
				  [aliasUnion.statement.rootQuery.selectItems.firstObject.alias.text isEqualToString: @"union"],
				  "UNION remains a valid shorthand select alias without AS");
	MADQLStatementParseResult *aliasRelation = MADQLParseStatement(@"SELECT x.InvoiceId FROM sales.InvoiceHeader union;");
	MADQL3D_CHECK(aliasRelation.succeeded &&
				  [aliasRelation.statement.rootQuery.fromRelation.alias.text isEqualToString: @"union"],
				  "UNION remains a valid shorthand relation alias without AS");
	MADQLStatementParseResult *aliasExcept = MADQLParseStatement(@"SELECT a.InvoiceId FROM sales.InvoiceHeader except;");
	MADQL3D_CHECK(aliasExcept.succeeded &&
				  [aliasExcept.statement.rootQuery.fromRelation.alias.text isEqualToString: @"except"],
				  "EXCEPT remains a valid shorthand relation alias without AS");
	MADQLStatementParseResult *aliasIntersect = MADQLParseStatement(@"SELECT a.InvoiceId intersect FROM sales.InvoiceHeader AS a;");
	MADQL3D_CHECK(aliasIntersect.succeeded &&
				  [aliasIntersect.statement.rootQuery.selectItems.firstObject.alias.text isEqualToString: @"intersect"],
				  "INTERSECT remains a valid shorthand select alias without AS");

	// Default-schema-qualified catalog lookups: PostgreSQL public tables are captured
	// unqualified; SQL Server catalogs always carry dbo.
	MADQLTableInfo *pgInvoices = MADQL3DTable(@"Invoices", @[ @"InvoiceId:Integer", @"AmountCents:Integer" ]);
	MADQLTableInfo *tdsHeader = [[MADQLTableInfo alloc] initWithName: @"dbo.InvoiceHeader"
															 fields: @[ [[MADQLFieldInfo alloc] initWithName: @"InvoiceId" typeName: @"Integer" kind: MADQueryValueKindInteger] ]];
	MADQLTestCatalog *qualificationCatalog = MADQL3DCatalogWithTables(@{
		@"north": @[ pgInvoices ],
		@"sales": @[ tdsHeader ],
	});
	MADQLSourceDescriptor *pgSource = [[MADQLSourceDescriptor alloc] initWithLogicalName: @"north"
																			driverToken: @"postgres"
																				   host: @"127.0.0.1"
																				   port: 5432
																			   database: @"d"
																			   instance: nil
																			   filePath: nil];
	MADQLSourceDescriptor *tdsSource = [[MADQLSourceDescriptor alloc] initWithLogicalName: @"sales"
																			 driverToken: @"sqlserver"
																					host: @"127.0.0.1"
																					port: 1433
																				database: @"d"
																				instance: nil
																				filePath: nil];
	NSDictionary<NSString *, MADQLSourceDescriptor *> *qualificationBindings = @{ @"north": pgSource, @"sales": tdsSource };
	for (NSString *text in @[
		@"SELECT i.InvoiceId AS v FROM north.public.Invoices AS i;",
		@"SELECT i.InvoiceId AS v FROM north.\"public\".\"Invoices\" AS i;",
		@"SELECT i.InvoiceId AS v FROM sales.InvoiceHeader AS i;",
		@"SELECT i.InvoiceId AS v FROM sales.dbo.InvoiceHeader AS i;",
		@"SELECT i.InvoiceId AS v FROM sales.\"dbo\".\"InvoiceHeader\" AS i;",
	]) {
		MADQLStatementParseResult *qualified = MADQLParseStatement(text);
		MADQLBoundStatement *boundQualified = qualified.succeeded
			? [MADQLBinder bindStatement: qualified.statement bindings: qualificationBindings catalog: qualificationCatalog] : nil;
		MADQL3D_CHECK(boundQualified != nil && boundQualified.succeeded,
					  @"explicit default-schema qualification binds against an unqualified catalog name");
	}
	MADQLStatementParseResult *wrongSchema = MADQLParseStatement(@"SELECT i.InvoiceId AS v FROM north.private.Invoices AS i;");
	MADQLBoundStatement *wrongBound = wrongSchema.succeeded
		? [MADQLBinder bindStatement: wrongSchema.statement bindings: qualificationBindings catalog: qualificationCatalog] : nil;
	MADQL3D_CHECK(wrongBound == nil || !wrongBound.succeeded,
				  "a non-default schema qualification does not fall back to the default schema");
}

static void MADQL3DRunAcceptanceAAndPlanningChecks(void) {
	NSDictionary<NSString *, NSURL *> *urls = MADQL3DAcceptanceSources();
	MADQLTestCatalog *catalog = MADQL3DAcceptanceCatalog();
	NSArray<NSString *> *expectedRows = @[
		@"101|1|Pen|1000|one@example.test|11|Good",
		@"101|1|Pen|1000|one@example.test|12|Again",
		@"101|2|Pad|500|one@example.test|11|Good",
		@"101|2|Pad|500|one@example.test|12|Again",
		@"102|1|Ink|2500|two@example.test|NULL|NULL",
		@"103|1|Clip|700|NULL|NULL|NULL",
		@"104|1|Box|300|four@example.test|41|Good",
	];
	NSString *a2 = @"SELECT s.InvoiceId, s.LineNo, s.Product, s.AmountCents, w.Email, w.ReviewId, w.Review "
				   @"FROM (SELECT h.InvoiceId, h.CustomerId, r.LineNo, r.Product, r.AmountCents "
				   @"FROM sales.InvoiceHeader AS h INNER JOIN sales.InvoiceRows AS r ON h.InvoiceId = r.InvoiceId) AS s "
				   @"LEFT JOIN (SELECT c.CustomerId, c.Email, v.ReviewId, v.Review "
				   @"FROM web.Customer AS c LEFT JOIN web.Reviews AS v ON c.CustomerId = v.CustomerId) AS w "
				   @"ON s.CustomerId = w.CustomerId ORDER BY s.InvoiceId, s.LineNo, w.ReviewId;";
	NSString *a3 = @"WITH SalesLines AS (SELECT h.InvoiceId, h.CustomerId, r.LineNo, r.Product, r.AmountCents "
				   @"FROM sales.InvoiceHeader AS h INNER JOIN sales.InvoiceRows AS r ON h.InvoiceId = r.InvoiceId), "
				   @"Feedback AS (SELECT c.CustomerId, c.Email, v.ReviewId, v.Review "
				   @"FROM web.Customer AS c LEFT JOIN web.Reviews AS v ON c.CustomerId = v.CustomerId) "
				   @"SELECT s.InvoiceId, s.LineNo, s.Product, s.AmountCents, w.Email, w.ReviewId, w.Review "
				   @"FROM SalesLines AS s LEFT JOIN Feedback AS w ON s.CustomerId = w.CustomerId "
				   @"ORDER BY s.InvoiceId, s.LineNo, w.ReviewId;";
	NSArray<NSString *> *forms = @[ MADQL3DProgramA1(), a2, a3 ];
	for (NSString *program in forms) {
		MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
		provider.urls = urls;
		NSError *error = nil;
		MADQueryResult *result = MADQL3DExecuteCatalog(program, urls, catalog, nil, provider, &error);
		MADQL3D_CHECK(result != nil, "the acceptance A form succeeds");
		MADQL3D_CHECK(error == nil, "the acceptance A form leaves no error");
		if (result != nil) {
			MADQL3D_EQ(MADQLColumnKeys(result),
					   (@[ @"InvoiceId", @"LineNo", @"Product", @"AmountCents", @"Email", @"ReviewId", @"Review" ]),
					   "the acceptance A projection order is stable");
			MADQL3D_EQ(MADQLRowStringsInOrder(result), expectedRows,
					   "the acceptance A rows match the independent oracle");
			MADQL3D_CHECK(result.rowCount == 7, "the join returns seven rows");
			MADQL3D_CHECK(!MADQLResultHasColumnKey(result, @"CustomerId"), "hidden join keys never leak");
			MADQL3D_CHECK(provider.connectionCalls <= 4, "direct cross-source joins open bounded connections");
		}
	}

	MADQLTestProvider *planProvider = [[MADQLTestProvider alloc] init];
	planProvider.urls = urls;
	NSError *error = nil;
	MADQLStatementParseResult *parsed = MADQLParseStatement(MADQL3DProgramA1());
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLBindingsForSources(urls);
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: parsed.statement bindings: bindings catalog: catalog];
	MADQL3D_CHECK(bound.succeeded, "direct acceptance A binds");
	MADQLPlan *plan = MADQLPlanForBoundStatement(bound, nil, &error);
	MADQL3D_CHECK(plan != nil && error == nil, "the direct acceptance A plan is available");
	NSUInteger syntheticStages = 0;
	NSUInteger hiddenColumns = 0;
	for (MADQLPlanStage *stage in plan.stages ?: @[]) {
		if (stage.kind == MADQLPlanStageKindSyntheticScan) {
			syntheticStages++;
			hiddenColumns += stage.internalColumns.count;
		}
		if ([stage.nodeID isEqualToString: bound.rootNodeID]) {
			MADQL3D_EQ(stage.outputKeys,
					   (@[ @"InvoiceId", @"LineNo", @"Product", @"AmountCents", @"Email", @"ReviewId", @"Review" ]),
					   "the plan exposes only public root outputs");
			MADQL3D_CHECK(![stage.outputKeys containsObject: @"CustomerId"], "the plan root has no hidden keys");
		}
	}
	MADQL3D_CHECK(syntheticStages == 4, "the direct cross-source join plans four source scans");
	MADQL3D_CHECK(hiddenColumns >= 4, "the synthetic scans report hidden join keys as internal columns");

	MADQueryResult *lineTotal = MADQL3DExecuteCatalog(
		@"SELECT SUM(r.AmountCents) AS Total FROM sales.InvoiceRows AS r;", urls, catalog, nil, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(lineTotal), (@[ @"5000" ]), "the five invoice lines total 5000 cents");
	MADQueryResult *joinedTotal = MADQL3DExecuteCatalog(
		@"SELECT SUM(r.AmountCents) AS Total FROM sales.InvoiceHeader AS h "
		@"INNER JOIN sales.InvoiceRows AS r ON h.InvoiceId = r.InvoiceId "
		@"LEFT JOIN web.Customer AS c ON h.CustomerId = c.CustomerId "
		@"LEFT JOIN web.Reviews AS v ON c.CustomerId = v.CustomerId;", urls, catalog, nil, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(joinedTotal), (@[ @"6500" ]),
			   "the seven joined rows total 6500 cents (fan-out at line grain)");
	MADQueryResult *fanoutDistinct = MADQL3DExecuteCatalog(
		@"SELECT SUM(AmountCents) AS Correct, SUM(DISTINCT AmountCents) AS Wrong "
		@"FROM sales.DuplicateLines;", urls, catalog, nil, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(fanoutDistinct), (@[ @"2500|1500" ]),
			   "SUM(DISTINCT) collapses legitimate duplicate prices");

	NSString *onFilter = @"SELECT h.InvoiceId, r.LineNo, r.Product, r.AmountCents, c.Email, v.ReviewId, v.Review "
						 @"FROM sales.InvoiceHeader AS h INNER JOIN sales.InvoiceRows AS r ON h.InvoiceId = r.InvoiceId "
						 @"LEFT JOIN web.Customer AS c ON h.CustomerId = c.CustomerId "
						 @"LEFT JOIN web.Reviews AS v ON c.CustomerId = v.CustomerId AND v.Review = 'Good' "
						 @"ORDER BY h.InvoiceId, r.LineNo, v.ReviewId;";
	MADQueryResult *onResult = MADQL3DExecuteCatalog(onFilter, urls, catalog, nil, nil, &error);
	MADQL3D_CHECK(onResult != nil && onResult.rowCount == 5, "an ON filter preserves unmatched left rows");
	NSString *whereFilter = @"SELECT h.InvoiceId, r.LineNo, r.Product, r.AmountCents, c.Email, v.ReviewId, v.Review "
							@"FROM sales.InvoiceHeader AS h INNER JOIN sales.InvoiceRows AS r ON h.InvoiceId = r.InvoiceId "
							@"LEFT JOIN web.Customer AS c ON h.CustomerId = c.CustomerId "
							@"LEFT JOIN web.Reviews AS v ON c.CustomerId = v.CustomerId "
							@"WHERE v.Review = 'Good' ORDER BY h.InvoiceId, r.LineNo, v.ReviewId;";
	MADQueryResult *whereResult = MADQL3DExecuteCatalog(whereFilter, urls, catalog, nil, nil, &error);
	MADQL3D_CHECK(whereResult != nil && whereResult.rowCount == 3, "a WHERE filter removes unmatched left rows");
	if (whereResult != nil) {
		NSMutableArray<NSString *> *ids = [NSMutableArray array];
		for (NSArray *row in whereResult.rows) [ids addObject: MADQLCellString(row[0])];
		MADQL3D_EQ(ids, (@[ @"101", @"101", @"104" ]), "the WHERE filter keeps invoice 101 and 104 rows");
	}
	NSString *nullFilter = @"SELECT h.InvoiceId, r.LineNo, r.Product, r.AmountCents, c.Email, v.ReviewId, v.Review "
						   @"FROM sales.InvoiceHeader AS h INNER JOIN sales.InvoiceRows AS r ON h.InvoiceId = r.InvoiceId "
						   @"LEFT JOIN web.Customer AS c ON h.CustomerId = c.CustomerId "
						   @"LEFT JOIN web.Reviews AS v ON c.CustomerId = v.CustomerId "
						   @"WHERE v.ReviewId IS NULL ORDER BY h.InvoiceId;";
	MADQueryResult *nullResult = MADQL3DExecuteCatalog(nullFilter, urls, catalog, nil, nil, &error);
	if (nullResult != nil) {
		NSMutableArray<NSString *> *ids = [NSMutableArray array];
		for (NSArray *row in nullResult.rows) [ids addObject: MADQLCellString(row[0])];
		MADQL3D_EQ(ids, (@[ @"102", @"103" ]), "WHERE v.ReviewId IS NULL selects unmatched rows");
	}

	MADQueryResult *unaliased = MADQL3DExecuteCatalog(
		@"SELECT InvoiceHeader.InvoiceId, InvoiceRows.Product FROM sales.InvoiceHeader "
		@"INNER JOIN sales.InvoiceRows ON InvoiceHeader.InvoiceId = InvoiceRows.InvoiceId "
		@"WHERE InvoiceHeader.InvoiceId = 101 ORDER BY InvoiceRows.LineNo;",
		urls, catalog, nil, nil, &error);
	MADQL3D_CHECK(unaliased != nil, "source.table.column works for unaliased relations");
	if (unaliased != nil) {
		MADQL3D_EQ(MADQLRowStringsInOrder(unaliased), (@[ @"101|Pen", @"101|Pad" ]),
				   "unaliased source-qualified references resolve");
	}
	MADQueryResult *implicitAlias = MADQL3DExecuteCatalog(
		@"SELECT h.InvoiceId, r.Product FROM sales.InvoiceHeader h "
		@"INNER JOIN sales.InvoiceRows r ON h.InvoiceId = r.InvoiceId "
		@"WHERE h.InvoiceId = 102;", urls, catalog, nil, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(implicitAlias), (@[ @"102|Ink" ]), "aliases without AS work");
	MADQueryResult *quoted = MADQL3DExecuteCatalog(
		@"SELECT h.""InvoiceId"" FROM sales.""InvoiceHeader"" AS h WHERE h.""InvoiceId"" = 104;",
		urls, catalog, nil, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(quoted), (@[ @"104" ]), "quoted identifiers bind exactly");
	MADQueryResult *selfJoin = MADQL3DExecuteCatalog(
		@"SELECT a.InvoiceId, b.InvoiceId AS Other FROM sales.InvoiceHeader AS a "
		@"INNER JOIN sales.InvoiceHeader AS b ON a.InvoiceId = b.InvoiceId + 1 "
		@"WHERE a.InvoiceId <= 103 ORDER BY a.InvoiceId;", urls, catalog, nil, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(selfJoin), (@[ @"102|101", @"103|102" ]), "self-join aliases resolve per scope");
	NSArray<MADQLDiagnostic *> *ambiguous = MADQL3DBindDiagnostics(
		@"SELECT CustomerId FROM sales.InvoiceHeader AS h "
		@"INNER JOIN web.Customer AS c ON h.CustomerId = c.CustomerId;", catalog);
	MADQL3D_CHECK(MADQLHasDiagnostic(ambiguous, @[ @"E_FIELD" ], @"ambiguous_field"),
				  "an ambiguous bare column is refused");
	NSArray<MADQLDiagnostic *> *wrongScope = MADQL3DBindDiagnostics(
		@"SELECT h.InvoiceId, w.Review FROM sales.InvoiceHeader AS h LEFT JOIN web.Customer AS w ON h.CustomerId = w.CustomerId;",
		catalog);
	MADQL3D_CHECK(wrongScope.count > 0, "a cross-scope field reference is refused");
}

static void MADQL3DRunSetOperationAndExpressionChecks(void) {
	NSDictionary<NSString *, NSURL *> *urls = MADQL3DAcceptanceSources();
	MADQLTestCatalog *catalog = MADQL3DAcceptanceCatalog();
	NSError *error = nil;
	NSString *grouped = @"WITH AllSales AS ("
		@"SELECT 'North' AS Region, InvoiceId, AmountCents FROM north.Invoices "
		@"UNION ALL SELECT 'South' AS Region, InvoiceId, AmountCents FROM south.Invoices "
		@"UNION ALL SELECT 'West' AS Region, InvoiceId, AmountCents FROM west.Invoices) "
		@"SELECT Region, COUNT(*) AS InvoiceCount, COUNT(AmountCents) AS PricedCount, SUM(AmountCents) AS TotalCents "
		@"FROM AllSales GROUP BY Region ORDER BY Region;";
	MADQueryResult *groupedResult = MADQL3DExecuteCatalog(grouped, urls, catalog, nil, nil, &error);
	MADQL3D_CHECK(groupedResult != nil, "acceptance B grouped UNION ALL succeeds");
	MADQL3D_EQ(MADQLRowStringsInOrder(groupedResult),
			   (@[ @"North|3|2|3000", @"South|3|2|1500", @"West|3|3|1750" ]),
			   "regional counts, priced counts and exact totals match");

	NSString *unionDistinct = @"SELECT InvoiceId, AmountCents FROM north.Invoices "
		@"UNION SELECT InvoiceId, AmountCents FROM south.Invoices "
		@"UNION SELECT InvoiceId, AmountCents FROM west.Invoices ORDER BY InvoiceId;";
	MADQueryResult *distinctResult = MADQL3DExecuteCatalog(unionDistinct, urls, catalog, nil, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(distinctResult),
			   (@[ @"1|1000", @"2|2000", @"3|NULL", @"4|500", @"5|0", @"6|-250" ]),
			   "UNION removes duplicate rows and keeps NULL distinct");
	NSString *unionAll = @"SELECT InvoiceId, AmountCents FROM north.Invoices "
		@"UNION ALL SELECT InvoiceId, AmountCents FROM south.Invoices "
		@"UNION ALL SELECT InvoiceId, AmountCents FROM west.Invoices ORDER BY InvoiceId;";
	MADQueryResult *allResult = MADQL3DExecuteCatalog(unionAll, urls, catalog, nil, nil, &error);
	MADQL3D_CHECK(allResult != nil && allResult.rowCount == 9, "UNION ALL preserves all nine rows");
	MADQueryResult *distinctSum = MADQL3DExecuteCatalog(
		@"SELECT SUM(AmountCents) AS Total FROM (SELECT InvoiceId, AmountCents FROM north.Invoices "
		@"UNION SELECT InvoiceId, AmountCents FROM south.Invoices "
		@"UNION SELECT InvoiceId, AmountCents FROM west.Invoices) AS u;", urls, catalog, nil, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(distinctSum), (@[ @"3250" ]), "the UNION remains total 3250 cents");
	MADQueryResult *allSum = MADQL3DExecuteCatalog(
		@"SELECT SUM(AmountCents) AS Total FROM (SELECT InvoiceId, AmountCents FROM north.Invoices "
		@"UNION ALL SELECT InvoiceId, AmountCents FROM south.Invoices "
		@"UNION ALL SELECT InvoiceId, AmountCents FROM west.Invoices) AS u;", urls, catalog, nil, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(allSum), (@[ @"6250" ]), "the UNION ALL remains total 6250 cents");
	MADQueryResult *intersect = MADQL3DExecuteCatalog(
		@"SELECT InvoiceId, AmountCents FROM north.Invoices INTERSECT "
		@"SELECT InvoiceId, AmountCents FROM south.Invoices ORDER BY InvoiceId;", urls, catalog, nil, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(intersect), (@[ @"1|1000", @"3|NULL" ]), "INTERSECT matches NULL positions");
	MADQueryResult *except = MADQL3DExecuteCatalog(
		@"SELECT InvoiceId, AmountCents FROM north.Invoices EXCEPT "
		@"SELECT InvoiceId, AmountCents FROM south.Invoices ORDER BY InvoiceId;", urls, catalog, nil, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(except), (@[ @"2|2000" ]), "EXCEPT removes matching rows");
	MADQueryResult *precedence = MADQL3DExecuteCatalog(
		@"SELECT 1 AS v FROM north.Invoices WHERE InvoiceId = 1 "
		@"UNION SELECT 2 AS v FROM north.Invoices WHERE InvoiceId = 1 "
		@"INTERSECT SELECT 2 AS v FROM north.Invoices WHERE InvoiceId = 1 ORDER BY v;",
		urls, catalog, nil, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(precedence), (@[ @"1", @"2" ]), "INTERSECT binds more tightly than UNION");
	MADQueryResult *parens = MADQL3DExecuteCatalog(
		@"(SELECT 1 AS v FROM north.Invoices WHERE InvoiceId = 1 UNION SELECT 2 AS v FROM north.Invoices WHERE InvoiceId = 1) "
		@"INTERSECT SELECT 2 AS v FROM north.Invoices WHERE InvoiceId = 1 ORDER BY v;",
		urls, catalog, nil, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(parens), (@[ @"2" ]), "parentheses override compound precedence");

	MADQueryResult *mixed = MADQL3DExecuteCatalog(
		@"SELECT CAST('1.5' AS DECIMAL(10,1)) AS v FROM north.Invoices WHERE InvoiceId = 1 "
		@"UNION ALL SELECT CAST('1.50' AS DECIMAL(10,2)) AS v FROM north.Invoices WHERE InvoiceId = 1 "
		@"UNION ALL SELECT 2 AS v FROM north.Invoices WHERE InvoiceId = 1 ORDER BY v;",
		urls, catalog, nil, nil, &error);
	MADQL3D_CHECK(mixed != nil, "mixed integer and decimal compound columns succeed");
	if (mixed != nil) {
		MADQL3D_EQ(MADQLRowStringsInOrder(mixed), (@[ @"1.50", @"1.50", @"2.00" ]),
				   "mixed scales convert to one exact declared scale");
		MADQL3D_CHECK(mixed.columns[0].kind == MADQueryValueKindNumber && mixed.columns[0].scale == 2,
					  "the compound output has the common decimal scale");
	}
	MADQueryResult *equalSpellings = MADQL3DExecuteCatalog(
		@"SELECT CAST('1.0' AS DECIMAL(10,1)) AS v FROM north.Invoices WHERE InvoiceId = 1 "
		@"UNION SELECT CAST('1.00' AS DECIMAL(10,2)) AS v FROM north.Invoices WHERE InvoiceId = 1;",
		urls, catalog, nil, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(equalSpellings), (@[ @"1.00" ]),
			   "UNION deduplicates equal decimal values at one scale");
	MADQueryResult *texts = MADQL3DExecuteCatalog(
		@"SELECT CAST(NULL AS TEXT) AS v FROM north.Invoices WHERE InvoiceId = 1 "
		@"UNION ALL SELECT '' FROM north.Invoices WHERE InvoiceId = 1 "
		@"UNION ALL SELECT '0' FROM north.Invoices WHERE InvoiceId = 1 "
		@"UNION ALL SELECT 'NULL' FROM north.Invoices WHERE InvoiceId = 1 "
		@"UNION ALL SELECT 'a' FROM north.Invoices WHERE InvoiceId = 1 "
		@"UNION ALL SELECT 'A' FROM north.Invoices WHERE InvoiceId = 1 "
		@"UNION ALL SELECT ' x ' FROM north.Invoices WHERE InvoiceId = 1 "
		@"UNION ALL SELECT 'x' FROM north.Invoices WHERE InvoiceId = 1;",
		urls, catalog, nil, nil, &error);
	if (texts != nil) {
		MADQL3D_CHECK(texts.rowCount == 8, "NULL, empty text, zero text and case variants remain distinct");
		NSUInteger nullCount = 0, textNullCount = 0, emptyCount = 0;
		NSMutableArray<NSString *> *values = [NSMutableArray array];
		for (NSArray *row in texts.rows) {
			id value = row[0];
			[values addObject: MADQLCellString(value)];
			if (value == [NSNull null]) nullCount++;
			else if ([value isKindOfClass: [NSString class]] && [value isEqualToString: @"NULL"]) textNullCount++;
			else if ([value isKindOfClass: [NSString class]] && [value length] == 0) emptyCount++;
		}
		MADQL3D_CHECK(nullCount == 1 && textNullCount == 1 && emptyCount == 1,
					  "SQL NULL, empty text and the text 'NULL' stay distinct");
		MADQL3D_CHECK([values containsObject: @"0"] && [values containsObject: @" x "] &&
					  [values containsObject: @"a"] && [values containsObject: @"A"],
					  "text values are not trimmed, stringified or case-folded");
	}
	MADQueryResult *emptyArm = MADQL3DExecuteCatalog(
		@"SELECT InvoiceId FROM north.Invoices WHERE InvoiceId = 999 "
		@"UNION ALL SELECT InvoiceId FROM north.Invoices WHERE InvoiceId = 1;",
		urls, catalog, nil, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(emptyArm), (@[ @"1" ]), "an empty compound arm contributes no rows");
	MADQueryResult *duplicates = MADQL3DExecuteCatalog(
		@"SELECT InvoiceId FROM north.Invoices "
		@"UNION ALL SELECT InvoiceId FROM north.Invoices ORDER BY InvoiceId;",
		urls, catalog, nil, nil, &error);
	MADQL3D_CHECK(duplicates != nil && duplicates.rowCount == 6, "UNION ALL keeps duplicate rows within and across arms");

	NSString *profitability = @"WITH Margins AS ("
		@"SELECT l.CustomerId, SUM(l.Qty * (l.UnitCents - p.CostCents)) AS MarginCents "
		@"FROM sales.Lines AS l INNER JOIN catalog.Products AS p ON l.ProductId = p.ProductId GROUP BY l.CustomerId), "
		@"Costs AS (SELECT e.CustomerId, SUM(e.ExpenseCents) AS ExpenseCents FROM finance.Expenses AS e GROUP BY e.CustomerId), "
		@"Profits AS (SELECT m.CustomerId, m.MarginCents - COALESCE(c.ExpenseCents, 0) AS ProfitCents "
		@"FROM Margins AS m LEFT JOIN Costs AS c ON m.CustomerId = c.CustomerId) "
		@"SELECT CustomerId, ProfitCents, CASE WHEN ProfitCents > 0 THEN 'Profit' "
		@"WHEN ProfitCents = 0 THEN 'Even' ELSE 'Loss' END AS Outcome FROM Profits ORDER BY CustomerId;";
	MADQueryResult *profitResult = MADQL3DExecuteCatalog(profitability, urls, catalog, nil, nil, &error);
	MADQL3D_CHECK(profitResult != nil, "acceptance C1 profitability succeeds");
	MADQL3D_EQ(MADQLRowStringsInOrder(profitResult),
			   (@[ @"1|900|Profit", @"2|0|Even", @"3|-100|Loss" ]),
			   "acceptance C1 margins, zero and loss match");
	MADQL3D_EQ(@(profitResult.columns[1].kind), @(MADQueryValueKindNumber), "ProfitCents stays exact Number");
	MADQueryResult *profitTotal = MADQL3DExecuteCatalog(
		@"SELECT SUM(ProfitCents) AS Total FROM (WITH Margins AS ("
		@"SELECT l.CustomerId, SUM(l.Qty * (l.UnitCents - p.CostCents)) AS MarginCents "
		@"FROM sales.Lines AS l INNER JOIN catalog.Products AS p ON l.ProductId = p.ProductId GROUP BY l.CustomerId), "
		@"Costs AS (SELECT e.CustomerId, SUM(e.ExpenseCents) AS ExpenseCents FROM finance.Expenses AS e GROUP BY e.CustomerId) "
		@"SELECT m.CustomerId, m.MarginCents - COALESCE(c.ExpenseCents, 0) AS ProfitCents "
		@"FROM Margins AS m LEFT JOIN Costs AS c ON m.CustomerId = c.CustomerId) AS p;",
		urls, catalog, nil, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(profitTotal), (@[ @"800" ]), "the profitability total is 800 cents");

	NSString *parameterized = @"PARAMETER minimumProfit INTEGER; "
		@"WITH Margins AS (SELECT l.CustomerId, SUM(l.Qty * (l.UnitCents - p.CostCents)) AS MarginCents "
		@"FROM sales.Lines AS l INNER JOIN catalog.Products AS p ON l.ProductId = p.ProductId GROUP BY l.CustomerId), "
		@"Costs AS (SELECT e.CustomerId, SUM(e.ExpenseCents) AS ExpenseCents FROM finance.Expenses AS e GROUP BY e.CustomerId), "
		@"Profits AS (SELECT m.CustomerId, m.MarginCents - COALESCE(c.ExpenseCents, 0) AS ProfitCents "
		@"FROM Margins AS m LEFT JOIN Costs AS c ON m.CustomerId = c.CustomerId) "
		@"SELECT CustomerId, ProfitCents FROM Profits WHERE ProfitCents >= :minimumProfit ORDER BY CustomerId;";
	MADQLExecutionOptions *zeroOptions = [[MADQLExecutionOptions alloc] init];
	zeroOptions.parameterValues = @{ @"minimumProfit": @0 };
	MADQueryResult *zeroResult = MADQL3DExecuteCatalog(parameterized, urls, catalog, zeroOptions, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(zeroResult), (@[ @"1|900", @"2|0" ]), "zero admits customers 1 and 2");
	MADQLExecutionOptions *oneOptions = [[MADQLExecutionOptions alloc] init];
	oneOptions.parameterValues = @{ @"minimumProfit": @1 };
	MADQueryResult *oneResult = MADQL3DExecuteCatalog(parameterized, urls, catalog, oneOptions, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(oneResult), (@[ @"1|900" ]), "one admits only customer 1");
	MADQLTestProvider *missingProvider = [[MADQLTestProvider alloc] init];
	missingProvider.urls = urls;
	error = nil;
	MADQueryResult *missingResult = MADQL3DExecuteCatalog(parameterized, urls, catalog, nil, missingProvider, &error);
	MADQL3D_CHECK(missingResult == nil && error != nil, "a missing parameter fails before execution");
	MADQL3D_CHECK(missingProvider.connectionCalls == 0, "missing parameter validation opens no source connection");

	MADQueryResult *aggregates = MADQL3DExecuteCatalog(
		@"SELECT COUNT(*) AS c, COUNT(AmountCents) AS n, SUM(AmountCents) AS s, AVG(AmountCents) AS a, "
		@"MIN(AmountCents) AS mn, MAX(AmountCents) AS mx FROM north.Invoices WHERE InvoiceId = 999;",
		urls, catalog, nil, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(aggregates), (@[ @"0|0|NULL|NULL|NULL|NULL" ]),
			   "empty aggregates return zero counts and NULL for the rest");
	MADQueryResult *allNull = MADQL3DExecuteCatalog(
		@"SELECT COUNT(*) AS c, COUNT(AmountCents) AS n, SUM(AmountCents) AS s FROM south.Invoices WHERE InvoiceId = 3;",
		urls, catalog, nil, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(allNull), (@[ @"1|0|NULL" ]), "all-NULL aggregates skip NULL values");
	MADQueryResult *distinctAggregate = MADQL3DExecuteCatalog(
		@"SELECT SUM(DISTINCT x) AS s, COUNT(DISTINCT x) AS c FROM ("
		@"SELECT 10 AS x FROM north.Invoices WHERE InvoiceId = 1 "
		@"UNION ALL SELECT CAST('10.00' AS DECIMAL(10,2)) AS x FROM north.Invoices WHERE InvoiceId = 1 "
		@"UNION ALL SELECT CAST(NULL AS DECIMAL(10,2)) AS x FROM north.Invoices WHERE InvoiceId = 1) AS u;",
		urls, catalog, nil, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(distinctAggregate), (@[ @"10.00|1" ]),
			   "DISTINCT aggregates compare numeric values and skip NULL");

	NSString *expressionQuery =
		@"SELECT ABS(-5) AS A, CEILING(1.20) AS C, FLOOR(-1.20) AS F, "
		@"ROUND(2.345, 2) AS R, ROUND(-2.345, 2) AS RN, ROUND(2.5, 0) AS RT, ROUND(-2.5, 0) AS RTN, "
		@"ROUND(125, -1) AS RI, CAST(12.00 AS INTEGER) AS CI, CAST(CAST('12.5' AS DECIMAL(10,1)) AS TEXT) AS CT, "
		@"CAST('TRUE' AS BOOLEAN) AS CB, CAST('2026-01-02' AS DATE) AS CD, "
		@"CAST('2026-01-02 03:04:05' AS TIMESTAMP) AS CTS, UPPER('abcé') AS U, LOWER('ABCÉ') AS L, "
		@"TRIM('  x  ') AS T, LENGTH('a😀b') AS LEN, SUBSTRING('a😀bc', 2, 2) AS SUB, "
		@"SUBSTRING('a😀bc', 2) AS SUB2, SUBSTRING('a😀bc', 3, 0) AS SUB0, "
		@"NULLIF(5, 5) AS N1, NULLIF(5, 6) AS N2, NULLIF(CAST('1.0' AS DECIMAL(10,1)), CAST('1.00' AS DECIMAL(10,2))) AS N3, "
		@"7 % 3 AS M1, -7 % 3 AS M2, 7 % -3 AS M3, 5 + 2 * 3 AS P, "
		@"CASE WHEN FALSE THEN 1 / 0 ELSE 7 END AS SC, COALESCE(7, 1 / 0) AS CS, "
		@"CAST('99999999999999999999999999999999999999' AS DECIMAL(38,0)) AS BIG, "
		@"CAST('0.00000000000000000000000000000000000001' AS DECIMAL(38,38)) AS TINY, "
		@"ROUND(5, 20) AS R20, ROUND(5, -20) AS RM20 "
		@"FROM north.Invoices WHERE InvoiceId = 1;";
	MADQueryResult *exprResult = MADQL3DExecuteCatalog(expressionQuery, urls, catalog, nil, nil, &error);
	MADQL3D_CHECK(exprResult != nil, "the exact scalar expression query succeeds");
	if (exprResult != nil) {
		NSArray *row = exprResult.rows.firstObject;
		MADQL3D_EQ(MADQLCellString(row[0]), @"5", "ABS(-5) is 5");
		MADQL3D_EQ(MADQLCellString(row[1]), @"2", "CEILING(1.20) is exact 2");
		MADQL3D_EQ(MADQLCellString(row[2]), @"-2", "FLOOR(-1.20) is exact -2");
		MADQL3D_EQ(MADQLCellString(row[3]), @"2.350", "ROUND rounds the positive tie away from zero at the declared scale");
		MADQL3D_EQ(MADQLCellString(row[4]), @"-2.350", "ROUND rounds the negative tie away from zero at the declared scale");
		MADQL3D_EQ(MADQLCellString(row[5]), @"3.0", "ROUND(2.5, 0) is 3 at the declared scale");
		MADQL3D_EQ(MADQLCellString(row[6]), @"-3.0", "ROUND(-2.5, 0) is -3 at the declared scale");
		MADQL3D_EQ(MADQLCellString(row[7]), @"130", "ROUND(125, -1) rounds to tens");
		MADQL3D_EQ(MADQLCellString(row[8]), @"12", "exact integral decimal casts to INTEGER");
		MADQL3D_EQ(MADQLCellString(row[9]), @"12.5", "decimal-to-text cast keeps deterministic text");
		MADQL3D_CHECK([row[10] isKindOfClass: [NSNumber class]] && [row[10] boolValue] == YES,
					  "text TRUE casts to BOOLEAN");
		MADQL3D_EQ(MADQLCellString(row[11]), @"2026-01-02", "date cast keeps canonical text");
		MADQL3D_EQ(MADQLCellString(row[12]), @"2026-01-02T03:04:05", "timestamp cast canonicalizes text");
		MADQL3D_EQ(MADQLCellString(row[13]), @"ABCé", "UPPER folds ASCII only");
		MADQL3D_EQ(MADQLCellString(row[14]), @"abcÉ", "LOWER folds ASCII only");
		MADQL3D_EQ(MADQLCellString(row[15]), @"x", "TRIM removes U+0020 at both ends");
		MADQL3D_EQ(MADQLCellString(row[16]), @"3", "LENGTH counts Unicode scalar values");
		MADQL3D_EQ(MADQLCellString(row[17]), @"😀b", "SUBSTRING uses one-based scalar positions");
		MADQL3D_EQ(MADQLCellString(row[18]), @"😀bc", "SUBSTRING without length runs to the end");
		MADQL3D_EQ(MADQLCellString(row[19]), @"", "zero-length SUBSTRING returns empty text");
		MADQL3D_CHECK(row[20] == [NSNull null], "NULLIF equal values returns NULL");
		MADQL3D_EQ(MADQLCellString(row[21]), @"5", "NULLIF unequal values returns the first value");
		MADQL3D_CHECK(row[22] == [NSNull null], "NULLIF compares decimals by value");
		MADQL3D_EQ(MADQLCellString(row[23]), @"1", "positive remainder");
		MADQL3D_EQ(MADQLCellString(row[24]), @"-1", "negative remainder keeps the dividend sign");
		MADQL3D_EQ(MADQLCellString(row[25]), @"1", "remainder truncates toward zero");
		MADQL3D_EQ(MADQLCellString(row[26]), @"11", "arithmetic precedence");
		MADQL3D_EQ(MADQLCellString(row[27]), @"7.000000", "CASE does not evaluate the unchosen invalid branch");
		MADQL3D_EQ(MADQLCellString(row[28]), @"7.000000", "COALESCE short-circuits invalid later arguments");
		MADQL3D_EQ(MADQLCellString(row[29]), @"99999999999999999999999999999999999999",
				   "38-digit exact integer remains exact");
		MADQL3D_EQ(MADQLCellString(row[30]), @"0.00000000000000000000000000000000000001",
				   "38 fractional places remain exact");
		MADQL3D_EQ(MADQLCellString(row[31]), @"5", "ROUND integer with large positive digit count is unchanged");
		MADQL3D_EQ(MADQLCellString(row[32]), @"0", "ROUND integer with large negative digit count is zero");
	}

	NSArray<NSDictionary<NSString *, NSString *> *> *failures = @[
		@{ @"q": @"SELECT ABS(-9223372036854775808) AS x FROM north.Invoices WHERE InvoiceId = 1;", @"code": @"E_UNREPRESENTABLE" },
		@{ @"q": @"SELECT 9223372036854775807 + 1 AS x FROM north.Invoices WHERE InvoiceId = 1;", @"code": @"E_UNREPRESENTABLE" },
		@{ @"q": @"SELECT 7 / 0 AS x FROM north.Invoices WHERE InvoiceId = 1;", @"code": @"E_UNREPRESENTABLE" },
		@{ @"q": @"SELECT 7 % 0 AS x FROM north.Invoices WHERE InvoiceId = 1;", @"code": @"E_UNREPRESENTABLE" },
		@{ @"q": @"SELECT CAST(12.5 AS INTEGER) AS x FROM north.Invoices WHERE InvoiceId = 1;", @"code": @"E_UNREPRESENTABLE" },
		@{ @"q": @"SELECT CAST('12x' AS INTEGER) AS x FROM north.Invoices WHERE InvoiceId = 1;", @"code": @"E_UNREPRESENTABLE" },
		@{ @"q": @"SELECT CAST('2026-02-30' AS DATE) AS x FROM north.Invoices WHERE InvoiceId = 1;", @"code": @"E_UNREPRESENTABLE" },
		@{ @"q": @"SELECT CAST(2 AS BOOLEAN) AS x FROM north.Invoices WHERE InvoiceId = 1;", @"code": @"E_UNREPRESENTABLE" },
		@{ @"q": @"SELECT CAST('12.34' AS DECIMAL(3,2)) AS x FROM north.Invoices WHERE InvoiceId = 1;", @"code": @"E_UNREPRESENTABLE" },
		@{ @"q": @"SELECT CAST('1.25' AS DECIMAL(10,1)) AS x FROM north.Invoices WHERE InvoiceId = 1;", @"code": @"E_UNREPRESENTABLE" },
		@{ @"q": @"SELECT SUBSTRING('abc', 0, 1) AS x FROM north.Invoices WHERE InvoiceId = 1;", @"code": @"E_TYPE" },
		@{ @"q": @"SELECT SUBSTRING('abc', 1, -1) AS x FROM north.Invoices WHERE InvoiceId = 1;", @"code": @"E_TYPE" },
	];
	for (NSDictionary<NSString *, NSString *> *entry in failures) {
		error = nil;
		MADQueryResult *result = MADQL3DExecuteCatalog(entry[@"q"], urls, catalog, nil, nil, &error);
		MADQL3D_CHECK(result == nil && error != nil, "the invalid expression is refused");
		if (error != nil) {
			MADQL3D_EQ(error.userInfo[MADQLDiagnosticCodeErrorKey], entry[@"code"],
					   "the refusal uses the expected diagnostic code");
		}
	}

	MADQueryResult *minRemainder = MADQL3DExecuteCatalog(
		@"SELECT (-9223372036854775808) % -1 AS r, -7 % 3 AS n FROM north.Invoices WHERE InvoiceId = 1;",
		urls, catalog, nil, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(minRemainder), (@[ @"0|-1" ]),
			   "minimum integer remainder and sign follow truncation toward zero");

	MADQueryResult *textData = MADQL3DExecuteCatalog(
		@"SELECT Id, LENGTH(Body) AS l, UPPER(Body) AS u, SUBSTRING(Body, 2, 1) AS s, TRIM(Body) AS t "
		@"FROM finance.TextData ORDER BY Id;", urls, catalog, nil, nil, &error);
	MADQL3D_CHECK(textData != nil, "text scalar functions read stored data");
	if (textData != nil && textData.rowCount == 3) {
		NSArray *row0 = textData.rows[0];
		MADQL3D_EQ(MADQLCellString(row0[1]), @"3", "LENGTH counts a scalar inside embedded-NUL text");
		NSArray *row1 = textData.rows[1];
		MADQL3D_EQ(MADQLCellString(row1[4]), @"tab\t", "TRIM preserves tabs (only U+0020 is trimmed)");
		NSArray *row2 = textData.rows[2];
		MADQL3D_EQ(MADQLCellString(row2[1]), @"1", "LENGTH of a precomposed scalar is one");
	}

	MADQLExecutionOptions *limitOptions = [[MADQLExecutionOptions alloc] init];
	limitOptions.maximumRows = 5;
	error = nil;
	MADQueryResult *limited = MADQL3DExecuteCatalog(unionAll, urls, catalog, limitOptions, nil, &error);
	MADQL3D_CHECK(limited == nil && error != nil, "a compound result over the row budget is refused");
	if (error != nil) {
		MADQL3D_EQ(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_LIMIT", "row budget refusal keeps E_LIMIT");
	}
	limitOptions.maximumRows = 9;
	error = nil;
	MADQueryResult *atLimit = MADQL3DExecuteCatalog(unionAll, urls, catalog, limitOptions, nil, &error);
	MADQL3D_CHECK(atLimit != nil && atLimit.rowCount == 9, "the exact compound row budget succeeds");

	NSURL *brokenWest = MADQLCreateSQLiteFile(@"stage3d-broken-west.sqlite3", @[
		@"CREATE TABLE Other(Id INTEGER);",
	]);
	NSMutableDictionary<NSString *, NSURL *> *brokenURLs = [urls mutableCopy];
	brokenURLs[@"west"] = brokenWest;
	NSSet<NSString *> *before = MADQLTemporaryEntryNames();
	error = nil;
	MADQueryResult *broken = MADQL3DExecuteCatalog(unionDistinct, brokenURLs, catalog, nil, nil, &error);
	MADQL3D_CHECK(broken == nil && error != nil, "a failing final compound arm fails the whole query");
	if (error != nil) {
		MADQL3D_EQ(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_SOURCE", "the final-arm failure is E_SOURCE");
	}
	for (NSString *name in MADQLNewTemporaryEntryNames(before, MADQLTemporaryEntryNames())) {
		MADQL3D_CHECK(![name hasPrefix: @"mad-run-"], "a failed compound query removes its workspace");
	}

	// NULL-literal arms adopt their sibling's known type at runtime on either side.
	MADQueryResult *nullLeft = MADQL3DExecuteCatalog(
		@"SELECT NULL AS v FROM north.Invoices WHERE InvoiceId = 1 "
		@"UNION SELECT 1 AS v FROM north.Invoices WHERE InvoiceId = 1 ORDER BY v;",
		urls, catalog, nil, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(nullLeft), (@[ @"1", @"NULL" ]), "NULL literal on the left adopts the integer type");
	MADQueryResult *nullRight = MADQL3DExecuteCatalog(
		@"SELECT 1 AS v FROM north.Invoices WHERE InvoiceId = 1 "
		@"UNION ALL SELECT NULL AS v FROM north.Invoices WHERE InvoiceId = 1 ORDER BY v;",
		urls, catalog, nil, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(nullRight), (@[ @"1", @"NULL" ]), "NULL literal on the right adopts the integer type");
	MADQueryResult *nullDecimal = MADQL3DExecuteCatalog(
		@"SELECT NULL AS v FROM north.Invoices WHERE InvoiceId = 1 "
		@"UNION SELECT CAST('1.50' AS DECIMAL(10,2)) AS v FROM north.Invoices WHERE InvoiceId = 1 ORDER BY v;",
		urls, catalog, nil, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(nullDecimal), (@[ @"1.50", @"NULL" ]), "NULL literal adopts the decimal type and scale");
	MADQueryResult *nullText = MADQL3DExecuteCatalog(
		@"SELECT NULL AS v FROM north.Invoices WHERE InvoiceId = 1 "
		@"UNION SELECT CAST('x' AS TEXT) AS v FROM north.Invoices WHERE InvoiceId = 1 ORDER BY v;",
		urls, catalog, nil, nil, &error);
	MADQL3D_EQ(MADQLRowStringsInOrder(nullText), (@[ @"x", @"NULL" ]), "NULL literal adopts the text type");

	// Offset-aware TIMESTAMPTZ comparisons are refused in compound membership/order.
	error = nil;
	MADQueryResult *offsetCompound = MADQL3DExecuteCatalog(
		@"SELECT CAST('2026-01-02T03:04:05+02:00' AS TIMESTAMPTZ) AS v FROM north.Invoices WHERE InvoiceId = 1 "
		@"UNION SELECT CAST('2026-01-02T01:04:05Z' AS TIMESTAMPTZ) AS v FROM north.Invoices WHERE InvoiceId = 1;",
		urls, catalog, nil, nil, &error);
	MADQL3D_CHECK(offsetCompound == nil && error != nil &&
				  [error.userInfo[MADQLDiagnosticCodeErrorKey] isEqualToString: @"E_UNSUPPORTED"] &&
				  [error.userInfo[MADQLReasonErrorKey] isEqualToString: @"temporal_offset_comparison"],
				  "offset-aware TIMESTAMPTZ compound queries are refused rather than compared as text");
}


static MADDatabase *MADQLTestPlanDatabase = nil;
static NSString *MADQLTestPlanSourceName = nil;

static NSArray<NSString *> *MADQLDialectExecuteRows(NSString *text,
													MADQLSourceDescriptor *source,
													MADQLTestDialectProvider *provider,
													NSString **outSQL,
													NSError **error) {
	MADQLStatementParseResult *parsed = MADQLParseStatement(text);
	if (!parsed.succeeded) {
		if (error) *error = MADQLErrorWithDiagnostics(parsed.diagnostics, @"parse");
		return nil;
	}
	NSMutableDictionary<NSString *, MADQLSourceDescriptor *> *bindings = [[NSMutableDictionary alloc] init];
	bindings[source.logicalName] = source;
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: parsed.statement bindings: bindings catalog: nil];
	if (!bound.succeeded) {
		if (error) *error = MADQLErrorWithDiagnostics(bound.diagnostics, @"bind");
		return nil;
	}
	MADQLExecutionOptions *options = [[MADQLExecutionOptions alloc] init];
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithBoundStatement: bound
																	bindings: bindings
																	provider: provider
																	 options: options];
	MADQueryResult *result = [executor executeWithError: error];
	NSMutableArray<NSString *> *rows = nil;
	if (result != nil) rows = [MADQLRowStringsInOrder(result) mutableCopy];
	if (outSQL != NULL) {
		NSString *sql = nil;
		for (MADQLExecutionRecord *record in executor.executionTrace) {
			if (record.sourceSQL.length > 0) { sql = record.sourceSQL; break; }
		}
		*outSQL = sql;
	}
	MADQL_TEST_RELEASE(executor);
	return rows;
}

static NSString *MADQLDialectPlanSQL(NSString *text, MADQLSourceDescriptor *source, MADDatabase *database) {
	MADQLStatementParseResult *parsed = MADQLParseStatement(text);
	if (!parsed.succeeded) return nil;
	NSMutableDictionary<NSString *, MADQLSourceDescriptor *> *bindings = [[NSMutableDictionary alloc] init];
	bindings[source.logicalName] = source;
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: parsed.statement bindings: bindings catalog: nil];
	if (!bound.succeeded) return nil;
	MADQLTestPlanDatabase = database;
	MADQLTestPlanSourceName = source.logicalName;
	NSError *planError = nil;
	MADQLPlan *plan = MADQLPlanForBoundStatement(bound, ^MADDatabase * _Nullable(NSString *name) {
		return [name isEqualToString: MADQLTestPlanSourceName] ? MADQLTestPlanDatabase : nil;
	}, &planError);
	if (plan == nil) return nil;
	for (MADQLPlanStage *stage in plan.stages) {
		if (stage.kind == MADQLPlanStageKindSourceRead && stage.sql.length > 0) return stage.sql;
	}
	return nil;
}

static void MADQLRunSourceOrderLoweringChecks(void) {
	// Shared decision: native clause drivers, rank-term emulation, refusal.
	MADQL3D_CHECK(MADQLSourceOrderStrategyForDriverToken(@"sqlite3", MADQLOrderDirectionAscending, MADQLNullsPlacementLast) == MADQLSourceOrderStrategyNativeClause,
				  "SQLite uses native NULLS placement");
	MADQL3D_CHECK(MADQLSourceOrderStrategyForDriverToken(@"postgres", MADQLOrderDirectionDescending, MADQLNullsPlacementFirst) == MADQLSourceOrderStrategyNativeClause,
				  "PostgreSQL uses native NULLS placement");
	MADQL3D_CHECK(MADQLSourceOrderStrategyForDriverToken(@"mysql", MADQLOrderDirectionAscending, MADQLNullsPlacementLast) == MADQLSourceOrderStrategyRankTerm,
				  "MySQL ascending NULLS LAST needs a rank term");
	MADQL3D_CHECK(MADQLSourceOrderStrategyForDriverToken(@"mysql", MADQLOrderDirectionDescending, MADQLNullsPlacementLast) == MADQLSourceOrderStrategyNativeDirection,
				  "MySQL descending NULLS LAST is native");
	MADQL3D_CHECK(MADQLSourceOrderStrategyForDriverToken(@"mysql", MADQLOrderDirectionAscending, MADQLNullsPlacementFirst) == MADQLSourceOrderStrategyNativeDirection,
				  "MySQL ascending NULLS FIRST is native");
	MADQL3D_CHECK(MADQLSourceOrderStrategyForDriverToken(@"mysql", MADQLOrderDirectionDescending, MADQLNullsPlacementFirst) == MADQLSourceOrderStrategyRankTerm,
				  "MySQL descending NULLS FIRST needs a rank term");
	MADQL3D_CHECK(MADQLSourceOrderStrategyForDriverToken(@"sqlserver", MADQLOrderDirectionAscending, MADQLNullsPlacementLast) == MADQLSourceOrderStrategyRankTerm,
				  "SQL Server ascending NULLS LAST needs a rank term");
	MADQL3D_CHECK(MADQLSourceOrderStrategyForDriverToken(@"sqlserver", MADQLOrderDirectionDescending, MADQLNullsPlacementFirst) == MADQLSourceOrderStrategyRankTerm,
				  "SQL Server descending NULLS FIRST needs a rank term");
	MADQL3D_CHECK(MADQLSourceOrderStrategyForDriverToken(@"sqlserver", MADQLOrderDirectionAscending, MADQLNullsPlacementFirst) == MADQLSourceOrderStrategyNativeDirection,
				  "SQL Server ascending NULLS FIRST is native");
	MADQL3D_CHECK(MADQLSourceOrderStrategyForDriverToken(@"sqlserver", MADQLOrderDirectionDescending, MADQLNullsPlacementLast) == MADQLSourceOrderStrategyNativeDirection,
				  "SQL Server descending NULLS LAST is native");
	MADQL3D_CHECK(MADQLSourceOrderStrategyForDriverToken(@"MySQL", MADQLOrderDirectionAscending, MADQLNullsPlacementLast) == MADQLSourceOrderStrategyRankTerm,
				  "stored driver token spelling is canonicalized");
	MADQL3D_CHECK(MADQLSourceOrderStrategyForDriverToken(@"unknown", MADQLOrderDirectionAscending, MADQLNullsPlacementLast) == MADQLSourceOrderStrategyUnsupported,
				  "unknown drivers remain refused");
	MADQL3D_CHECK(MADQLSourceOrderTermsForKey(@"x", @"unknown", MADQLOrderDirectionAscending, MADQLNullsPlacementLast) == nil,
				  "unknown drivers produce no SQL term");
	MADQL3D_EQ(MADQLSourceOrderTermsForKey(@"t0.\"score\"", @"sqlite3", MADQLOrderDirectionAscending, MADQLNullsPlacementLast),
			   @"((t0.\"score\") COLLATE BINARY) ASC NULLS LAST", "SQLite term shape is unchanged");
	MADQL3D_EQ(MADQLSourceOrderTermsForKey(@"t0.\"score\"", @"postgres", MADQLOrderDirectionDescending, MADQLNullsPlacementFirst),
			   @"t0.\"score\" DESC NULLS FIRST", "PostgreSQL native clause");
	MADQL3D_EQ(MADQLSourceOrderTermsForKey(@"`t0`.`score`", @"mysql", MADQLOrderDirectionAscending, MADQLNullsPlacementLast),
			   @"CASE WHEN (`t0`.`score`) IS NULL THEN 1 ELSE 0 END ASC, `t0`.`score` ASC",
			   "MySQL rank term for ascending NULLS LAST");
	MADQL3D_EQ(MADQLSourceOrderTermsForKey(@"`t0`.`score`", @"mysql", MADQLOrderDirectionDescending, MADQLNullsPlacementFirst),
			   @"CASE WHEN (`t0`.`score`) IS NULL THEN 0 ELSE 1 END ASC, `t0`.`score` DESC",
			   "MySQL rank term for descending NULLS FIRST");
	MADQL3D_EQ(MADQLSourceOrderTermsForKey(@"[t0].[score]", @"sqlserver", MADQLOrderDirectionAscending, MADQLNullsPlacementLast),
			   @"CASE WHEN ([t0].[score]) IS NULL THEN 1 ELSE 0 END ASC, [t0].[score] ASC",
			   "SQL Server rank term for ascending NULLS LAST");
	MADQL3D_EQ(MADQLSourceOrderTermsForKey(@"[t0].[score]", @"sqlserver", MADQLOrderDirectionDescending, MADQLNullsPlacementLast),
			   @"[t0].[score] DESC", "SQL Server descending NULLS LAST is native direction");

	NSURL *fixture = MADQLCreateSQLiteFile(@"order-lowering.sqlite3", @[
		@"CREATE TABLE Items(id INTEGER PRIMARY KEY, score INTEGER);",
		@"INSERT INTO Items VALUES (1,NULL),(2,5),(3,-2),(4,NULL),(5,5),(6,0);",
		@"CREATE TABLE Lefts(lid INTEGER PRIMARY KEY);",
		@"INSERT INTO Lefts VALUES (1),(2),(3);",
		@"CREATE TABLE Rights(rid INTEGER PRIMARY KEY, lid INTEGER, note TEXT);",
		@"INSERT INTO Rights VALUES (10,1,NULL),(11,2,'x');",
	]);
	NSArray<NSString *> *ascLast = @[ @"3|-2", @"6|0", @"2|5", @"5|5", @"1|NULL", @"4|NULL" ];
	NSArray<NSString *> *descLast = @[ @"2|5", @"5|5", @"6|0", @"3|-2", @"1|NULL", @"4|NULL" ];
	NSArray<NSString *> *ascFirst = @[ @"1|NULL", @"4|NULL", @"3|-2", @"6|0", @"2|5", @"5|5" ];
	NSArray<NSString *> *descFirst = @[ @"1|NULL", @"4|NULL", @"2|5", @"5|5", @"6|0", @"3|-2" ];
	for (NSString *token in @[ @"mysql", @"sqlserver" ]) {
		BOOL mysql = [token isEqualToString: @"mysql"];
		MADQLSourceDescriptor *source = [[MADQLSourceDescriptor alloc]
			initWithLogicalName: @"hr"
					driverToken: token
						   host: @"127.0.0.1"
						   port: mysql ? 3306 : 1433
					   database: @"fixture"
					   instance: nil
					   filePath: nil];
		MADQLTestDialectProvider *provider = [[MADQLTestDialectProvider alloc] init];
		provider.url = fixture;
		NSString *sql = nil;
		NSError *error = nil;

		NSArray<NSString *> *rows = MADQLDialectExecuteRows(
			@"SELECT i.id, i.score FROM hr.Items AS i ORDER BY i.score ASC, i.id ASC;",
			source, provider, &sql, &error);
		MADQL3D_CHECK(rows != nil && error == nil, "ordered flat query executes for the emulated driver");
		MADQL3D_EQ(rows, ascLast, "ascending default NULLS LAST order");
		MADQL3D_CHECK([sql rangeOfString: @"CASE WHEN ("].location != NSNotFound,
					  "rank term is emitted for ascending NULLS LAST");
		MADQL3D_CHECK([sql rangeOfString: @"NULLS FIRST"].location == NSNotFound &&
					  [sql rangeOfString: @"NULLS LAST"].location == NSNotFound,
					  "emulated dialect never receives the unsupported NULLS clause");

		error = nil;
		rows = MADQLDialectExecuteRows(
			@"SELECT i.id, i.score FROM hr.Items AS i ORDER BY i.score DESC, i.id ASC;",
			source, provider, &sql, &error);
		MADQL3D_EQ(rows, descLast, "descending default NULLS LAST order");
		MADQL3D_CHECK([sql rangeOfString: @"CASE WHEN (\"t0\".\"score\") IS NULL"].location == NSNotFound,
					  "descending NULLS LAST uses the native direction without ranking the value");

		error = nil;
		rows = MADQLDialectExecuteRows(
			@"SELECT i.id, i.score FROM hr.Items AS i ORDER BY i.score ASC NULLS FIRST, i.id ASC;",
			source, provider, &sql, &error);
		MADQL3D_EQ(rows, ascFirst, "ascending NULLS FIRST order");
		MADQL3D_CHECK([sql rangeOfString: @"CASE WHEN (\"t0\".\"score\") IS NULL"].location == NSNotFound,
					  "ascending NULLS FIRST uses the native direction without ranking the value");

		error = nil;
		rows = MADQLDialectExecuteRows(
			@"SELECT i.id, i.score FROM hr.Items AS i ORDER BY i.score DESC NULLS FIRST, i.id ASC;",
			source, provider, &sql, &error);
		MADQL3D_EQ(rows, descFirst, "descending NULLS FIRST order");
		MADQL3D_CHECK([sql rangeOfString: @"THEN 0 ELSE 1 END ASC"].location != NSNotFound,
					  "descending NULLS FIRST emits the reversed rank term");

		error = nil;
		rows = MADQLDialectExecuteRows(
			@"SELECT i.id, i.score FROM hr.Items AS i ORDER BY i.score ASC NULLS FIRST, i.id DESC;",
			source, provider, NULL, &error);
		MADQL3D_EQ(rows, (@[ @"4|NULL", @"1|NULL", @"3|-2", @"6|0", @"5|5", @"2|5" ]),
				   "mixed key direction and explicit NULL policy preserve precedence");

		error = nil;
		rows = MADQLDialectExecuteRows(
			@"SELECT i.id AS ident, i.score AS total FROM hr.Items AS i ORDER BY total ASC, ident ASC;",
			source, provider, &sql, &error);
		MADQL3D_EQ(rows, ascLast, "ordering by output aliases resolves to the source field");
		MADQL3D_CHECK([sql rangeOfString: @"CASE WHEN ("].location != NSNotFound,
					  "alias ordering still emits the rank term");
		// The executing test double is SQLite-backed, so its SQL quotes with double
		// quotes; the plan-path assertions above verify the MySQL/SQL Server quoting.
		MADQL3D_CHECK([sql rangeOfString: @"CASE WHEN (\"t0\".\"score\") IS NULL"].location != NSNotFound,
					  "alias ordering ranks the source field, not the select alias");
		MADQL3D_CHECK([sql rangeOfString: @"CASE WHEN (\"o1\"."].location == NSNotFound &&
					  [sql rangeOfString: @"CASE WHEN (\"total\""].location == NSNotFound,
					  "alias ordering never places the output alias inside the rank expression");

		error = nil;
		rows = MADQLDialectExecuteRows(
			@"SELECT i.id FROM hr.Items AS i ORDER BY i.score ASC, i.id ASC;",
			source, provider, &sql, &error);
		MADQL3D_EQ(rows, (@[ @"3", @"6", @"2", @"5", @"1", @"4" ]),
				   "hidden order key is sorted without becoming an output column");

		error = nil;
		rows = MADQLDialectExecuteRows(
			@"SELECT l.lid, r.note FROM hr.Lefts AS l LEFT OUTER JOIN hr.Rights AS r ON l.lid = r.lid "
			@"ORDER BY r.note ASC, l.lid ASC;",
			source, provider, &sql, &error);
		MADQL3D_EQ(rows, (@[ @"2|x", @"1|NULL", @"3|NULL" ]),
				   "outer-join-introduced NULLs follow MADQL NULLS LAST");

		error = nil;
		rows = MADQLDialectExecuteRows(
			@"SELECT l.lid, r.note FROM hr.Lefts AS l LEFT OUTER JOIN hr.Rights AS r ON l.lid = r.lid "
			@"ORDER BY r.note DESC NULLS FIRST, l.lid ASC;",
			source, provider, NULL, &error);
		MADQL3D_EQ(rows, (@[ @"1|NULL", @"3|NULL", @"2|x" ]),
				   "outer-join NULLs follow explicit NULLS FIRST");

		error = nil;
		rows = MADQLDialectExecuteRows(
			@"SELECT i.id FROM hr.Items AS i WHERE i.id > 100 ORDER BY i.score ASC;",
			source, provider, NULL, &error);
		MADQL3D_CHECK(rows != nil && error == nil && rows.count == 0, "empty ordered result succeeds");

		error = nil;
		rows = MADQLDialectExecuteRows(
			@"SELECT i.id FROM hr.Items AS i ORDER BY i.missing ASC;",
			source, provider, NULL, &error);
		MADQL3D_CHECK(rows == nil && error != nil, "unknown order field is refused");
		id orderFailureCode = error.userInfo[MADQLDiagnosticCodeErrorKey];
		MADQL3D_CHECK([orderFailureCode isEqualToString: @"E_REFERENCE"] ||
					  [orderFailureCode isEqualToString: @"E_FIELD"] ||
					  [orderFailureCode isEqualToString: @"E_SOURCE"],
					  "unknown order field reports a structured diagnostic");

		MADQLTestDialectDatabase *planDatabase = [[MADQLTestDialectDatabase alloc] init];
		planDatabase.dialect = token;
		NSString *planSQL = MADQLDialectPlanSQL(
			@"SELECT i.id, i.score FROM hr.Items AS i ORDER BY i.score ASC, i.id ASC;",
			source, planDatabase);
		MADQL3D_CHECK(planSQL.length > 0, "plan SQL is generated for the emulated driver");
		MADQL3D_CHECK([planSQL rangeOfString: @"CASE WHEN ("].location != NSNotFound,
					  "plan SQL uses the same rank-term lowering");
		MADQL3D_CHECK([planSQL rangeOfString: @"NULLS FIRST"].location == NSNotFound &&
					  [planSQL rangeOfString: @"NULLS LAST"].location == NSNotFound,
					  "plan SQL never emits an unsupported NULLS clause");
		if (mysql) {
			MADQL3D_CHECK([planSQL rangeOfString: @"`score`"].location != NSNotFound &&
						  [planSQL rangeOfString: @"`t0`"].location != NSNotFound,
						  "MySQL plan SQL uses backtick quoting from the dialect");
		} else {
			MADQL3D_CHECK([planSQL rangeOfString: @"[score]"].location != NSNotFound &&
						  [planSQL rangeOfString: @"[t0]"].location != NSNotFound,
						  "SQL Server plan SQL uses bracket quoting from the dialect");
		}
		MADQL_TEST_RELEASE(planDatabase);
	}

	// SQLite control keeps its native clause and exact ordering.
	MADQLSourceDescriptor *sqliteSource = MADQLSQLiteSource(@"hr", fixture);
	MADQLTestDialectProvider *sqliteProvider = [[MADQLTestDialectProvider alloc] init];
	sqliteProvider.url = fixture;
	NSString *sql = nil;
	NSError *error = nil;
	NSArray<NSString *> *rows = MADQLDialectExecuteRows(
		@"SELECT i.id, i.score FROM hr.Items AS i ORDER BY i.score ASC, i.id ASC;",
		sqliteSource, sqliteProvider, &sql, &error);
	MADQL3D_EQ(rows, ascLast, "SQLite control keeps the same NULLS LAST ordering");
	MADQL3D_CHECK([sql rangeOfString: @"NULLS LAST"].location != NSNotFound,
				  "SQLite control keeps the native NULLS clause");
}

#pragma mark - Stage 3E.3B.5 (BUG-069) immutable bound statements and execution isolation

// Internal finalization helper used by authoring stable-ID adoption; declared
// here so the test can exercise a non-identity remap directly.
@interface MADQLBoundStatement (MADQL069FinalizationTesting)
- (nullable MADQLBoundStatement *)madql_boundStatementByRemappingNodeIDs:(NSDictionary<NSString *, NSString *> *)nodeIDMapping
																   error:(NSError * _Nullable * _Nullable)error;
@end

// The shared bound statement is reused sequentially and concurrently; explicit
// expected columns/values are asserted alongside comparisons with fresh
// independent bindings.  No test below serializes executors.

static NSString *MADQL069ColumnSignature(MADQueryResult *result) {
	NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithCapacity: result.columns.count];
	for (MADQueryColumn *column in result.columns) {
		[parts addObject: [NSString stringWithFormat: @"%@:(%@,%d)", column.key,
						   MADQueryValueTypeName(column.kind), (int)column.scale]];
	}
	return [parts componentsJoinedByString: @","];
}

static NSString *MADQL069RowSignature(MADQueryResult *result) {
	NSMutableString *text = [NSMutableString string];
	for (NSUInteger index = 0; index < result.returned; index++) {
		NSArray *row = [result rowAtIndex: index];
		NSMutableArray<NSString *> *cells = [NSMutableArray arrayWithCapacity: row.count];
		for (id value in row ?: @[]) {
			if (value == nil || value == [NSNull null]) [cells addObject: @"NULL"];
			else if ([value isKindOfClass: [NSNumber class]]) {
				[cells addObject: [NSString stringWithFormat: @"%lld", (long long)[(NSNumber *)value longLongValue]]];
			} else {
				[cells addObject: [value description]];
			}
		}
		[text appendFormat: @"[%@]", [cells componentsJoinedByString: @","]];
	}
	return text;
}

static NSString *MADQL069ResultSignature(MADQueryResult *result) {
	if (result == nil) return @"(nil)";
	return [NSString stringWithFormat: @"%lu|%lu|%d|%@|%@",
			(unsigned long)result.rowCount, (unsigned long)result.returned,
			result.truncated ? 1 : 0, MADQL069ColumnSignature(result), MADQL069RowSignature(result)];
}

static void MADQL069AddFailure(NSMutableArray<NSString *> *failures, NSString *message) {
	[failures addObject: message ?: @"<no failure detail>"];
}

static NSDictionary<NSString *, NSURL *> *MADQL069CreateT(NSString *fileName,
														   NSString *amountType,
														   NSArray<NSString *> *insertStatements) {
	NSMutableArray<NSString *> *statements = [NSMutableArray array];
	[statements addObject: [NSString stringWithFormat: @"CREATE TABLE T(id INTEGER, amount %@, label TEXT);", amountType]];
	[statements addObjectsFromArray: insertStatements ?: @[]];
	return @{ @"t": MADQLCreateSQLiteFile(fileName, statements) };
}

static NSDictionary<NSString *, NSURL *> *MADQL069CreateCompound(NSString *fileName,
																  NSString *leftType,
																  NSString *rightType,
																  NSArray<NSString *> *leftRows,
																  NSArray<NSString *> *rightRows) {
	NSMutableArray<NSString *> *statements = [NSMutableArray array];
	[statements addObject: [NSString stringWithFormat: @"CREATE TABLE L(id INTEGER, amount %@);", leftType]];
	[statements addObject: [NSString stringWithFormat: @"CREATE TABLE R(id INTEGER, amount %@);", rightType]];
	[statements addObjectsFromArray: leftRows ?: @[]];
	[statements addObjectsFromArray: rightRows ?: @[]];
	return @{ @"t": MADQLCreateSQLiteFile(fileName, statements) };
}

static MADQueryResult *MADQL069ExecuteBound(MADQLBoundStatement *bound,
											NSDictionary<NSString *, NSURL *> *urls,
											MADQLExecutionOptions *options,
											NSError **outError,
											MADQLTestProvider * _Nullable reusedProvider) {
	MADQLTestProvider *provider = reusedProvider ?: [[MADQLTestProvider alloc] init];
	if (provider.urls != urls) provider.urls = urls;
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithBoundStatement: bound
																	bindings: MADQLBindingsForSources(urls)
																	provider: provider
																	 options: options];
	return [executor executeWithError: outError];
}

static BOOL MADQL069CheckResult(NSString *label,
								MADQueryResult *result,
								NSError *error,
								NSString *expectedColumns,
								NSString *expectedRows,
								NSUInteger expectedRowCount,
								NSMutableArray<NSString *> *failures) {
	if (result == nil) {
		MADQL069AddFailure(failures, [NSString stringWithFormat: @"%@: expected a result, got error %@ (%ld) %@",
									  label, error.domain ?: @"(none)", (long)error.code,
									  error.localizedDescription ?: @"(none)"]);
		return NO;
	}
	if (error != nil) {
		MADQL069AddFailure(failures, [NSString stringWithFormat: @"%@: expected no error, got %@", label, error]);
		return NO;
	}
	BOOL ok = YES;
	NSString *columns = MADQL069ColumnSignature(result);
	if (![columns isEqualToString: expectedColumns]) {
		MADQL069AddFailure(failures, [NSString stringWithFormat: @"%@: columns=%@ expected=%@", label, columns, expectedColumns]);
		ok = NO;
	}
	NSString *rows = MADQL069RowSignature(result);
	if (![rows isEqualToString: expectedRows]) {
		MADQL069AddFailure(failures, [NSString stringWithFormat: @"%@: rows=%@ expected=%@", label, rows, expectedRows]);
		ok = NO;
	}
	if (result.rowCount != expectedRowCount || result.returned != expectedRowCount || result.truncated) {
		MADQL069AddFailure(failures, [NSString stringWithFormat: @"%@: rowCount=%lu returned=%lu truncated=%d expected=%lu",
									  label, (unsigned long)result.rowCount, (unsigned long)result.returned,
									  result.truncated ? 1 : 0, (unsigned long)expectedRowCount]);
		ok = NO;
	}
	return ok;
}

static BOOL MADQL069CheckError(NSString *label,
							   MADQueryResult *result,
							   NSError *error,
							   MADQLErrorCode expectedCode,
							   NSString *expectedDiagnostic,
							   NSString * _Nullable expectedReason,
							   NSMutableArray<NSString *> *failures) {
	if (result != nil) {
		MADQL069AddFailure(failures, [NSString stringWithFormat: @"%@: expected failure %@, got result %@",
									  label, expectedDiagnostic, MADQL069ResultSignature(result)]);
		return NO;
	}
	if (error == nil) {
		MADQL069AddFailure(failures, [NSString stringWithFormat: @"%@: expected %@ error, got no error", label, expectedDiagnostic]);
		return NO;
	}
	BOOL ok = YES;
	NSString *domain = error.domain ?: @"";
	NSString *diagnostic = error.userInfo[MADQLDiagnosticCodeErrorKey] ?: @"";
	NSString *reason = error.userInfo[MADQLReasonErrorKey];
	if (![domain isEqualToString: MADQLErrorDomain] || error.code != expectedCode ||
		![diagnostic isEqualToString: expectedDiagnostic] ||
		(expectedReason != nil && ![reason isEqualToString: expectedReason])) {
		MADQL069AddFailure(failures, [NSString stringWithFormat: @"%@: error domain=%@ code=%ld diagnostic=%@ reason=%@; expected code=%ld diagnostic=%@ reason=%@ message=%@",
									  label, domain, (long)error.code, diagnostic, reason ?: @"(none)",
									  (long)expectedCode, expectedDiagnostic, expectedReason ?: @"(any)",
									  error.localizedDescription ?: @"(none)"]);
		ok = NO;
	}
	return ok;
}

static void MADQL069AppendSpan(NSMutableString *out, MADQLSpan * _Nullable span) {
	if (span == nil) {
		[out appendString: @"span=nil;"];
		return;
	}
	[out appendFormat: @"span=%lu-%lu;", (unsigned long)span.startByte, (unsigned long)span.endByte];
}

static void MADQL069AppendExpression(NSMutableString *out, MADQLExpression * _Nullable expression) {
	if (expression == nil) {
		[out appendString: @"expr=nil;"];
		return;
	}
	[out appendFormat: @"expr@%p(kind=%ld;op=%ld;", (__bridge const void *)expression,
	 (long)expression.kind, (long)expression.operation];
	MADQL069AppendSpan(out, expression.span);
	if (expression.name != nil && expression.name.displayText.length > 0) {
		[out appendFormat: @"name=%@;", expression.name.displayText];
	}
	[out appendFormat: @"param=%@;lit=%ld:%@:%d;agg=%ld:%d:%d;scalar=%ld;cast=%ld:%lu:%lu;binding=%ld:%@:%@:%@:%@;",
	 expression.parameterName ?: @"-", (long)expression.literalKind, expression.literalText ?: @"-",
	 expression.literalBoolean ? 1 : 0, (long)expression.aggregateKind,
	 expression.aggregateDistinct ? 1 : 0, expression.aggregateStar ? 1 : 0,
	 (long)expression.scalarFunction, (long)expression.castTypeKind,
	 (unsigned long)expression.castPrecision, (unsigned long)expression.castScale,
	 (long)expression.referenceBindingKind, expression.boundInputAlias ?: @"-",
	 expression.boundFieldName ?: @"-", expression.boundOutputKey ?: @"-",
	 expression.boundOwnerNodeID ?: @"-"];
	MADQL069AppendExpression(out, expression.operand);
	MADQL069AppendExpression(out, expression.left);
	MADQL069AppendExpression(out, expression.right);
	MADQL069AppendExpression(out, expression.elseExpression);
	[out appendString: @"args["];
	for (MADQLExpression *argument in expression.arguments ?: @[]) {
		MADQL069AppendExpression(out, argument);
	}
	[out appendString: @"]);"];
}

static void MADQL069AppendOrderKey(NSMutableString *out, MADQLOrderKey *key) {
	[out appendFormat: @"orderKey@%p(name=%@;dir=%ld;nulls=%ld;explicit=%d;kind=%ld;alias=%@;field=%@;out=%@;owner=%@;",
	 (__bridge const void *)key, key.name.displayText ?: @"-", (long)key.direction,
	 (long)key.nullsPlacement, key.nullsWasExplicit ? 1 : 0, (long)key.referenceBindingKind,
	 key.boundInputAlias ?: @"-", key.boundFieldName ?: @"-", key.boundOutputKey ?: @"-",
	 key.boundOwnerNodeID ?: @"-"];
	MADQL069AppendSpan(out, key.span);
	[out appendString: @");"];
}

static void MADQL069AppendRelation(NSMutableString *out, MADQLRelation * _Nullable relation) {
	if (relation == nil) {
		[out appendString: @"rel=nil;"];
		return;
	}
	[out appendFormat: @"rel@%p(kind=%ld;join=%ld;paren=%d;path=%@;alias=%@:%d:%d;effective=%@;",
	 (__bridge const void *)relation, (long)relation.kind, (long)relation.joinType,
	 relation.explicitParentheses ? 1 : 0, relation.path.displayText ?: @"-",
	 relation.alias.text ?: @"-", relation.alias.quoted ? 1 : 0, relation.aliasWasExplicit ? 1 : 0,
	 relation.effectiveAlias ?: @"-"];
	MADQL069AppendSpan(out, relation.span);
	MADQL069AppendExpression(out, relation.onExpression);
	MADQL069AppendRelation(out, relation.left);
	MADQL069AppendRelation(out, relation.right);
	if (relation.query != nil) {
		// Forward declaration via recursive block-free helper below.
		[out appendFormat: @"relQuery@%p(nodeID=%@);", (__bridge const void *)relation.query, relation.query.nodeID ?: @"-"];
	}
	[out appendString: @");"];
}

static void MADQL069AppendQuery(NSMutableString *out, MADQLSelectQuery *query);

static void MADQL069AppendQueryFull(NSMutableString *out, MADQLSelectQuery * _Nullable query) {
	if (query == nil) {
		[out appendString: @"query=nil;"];
		return;
	}
	[out appendFormat: @"query@%p(nodeID=%@;distinct=%d;isSet=%d;setOp=%ld;",
	 (__bridge const void *)query, query.nodeID ?: @"-", query.distinct ? 1 : 0,
	 query.isSetQuery ? 1 : 0, (long)query.setOperation];
	MADQL069AppendSpan(out, query.span);
	for (MADQLWithDefinition *definition in query.withDefinitions ?: @[]) {
		[out appendFormat: @"with=%@:%d:", definition.name.text ?: @"-", definition.name.quoted ? 1 : 0];
		MADQL069AppendSpan(out, definition.span);
		MADQL069AppendQueryFull(out, definition.query);
	}
	for (MADQLSelectItem *item in query.selectItems ?: @[]) {
		[out appendFormat: @"item@%p(kind=%ld;star=%@:%d;alias=%@:%d:%d;", (__bridge const void *)item,
		 (long)item.kind, item.starQualifier.text ?: @"-", item.starQualifier.quoted ? 1 : 0,
		 item.alias.text ?: @"-", item.alias.quoted ? 1 : 0, item.aliasWasExplicitAS ? 1 : 0];
		MADQL069AppendSpan(out, item.span);
		MADQL069AppendExpression(out, item.expression);
		[out appendString: @");"];
	}
	// Relations and expressions are captured fully; the shallow relation helper above is
	// supplemented with a recursive query walk for derived relations.
	[out appendString: @"from="];
	MADQL069AppendRelation(out, query.fromRelation);
	[out appendString: @"where="];
	MADQL069AppendExpression(out, query.whereExpression);
	[out appendString: @"group=["];
	for (MADQLExpression *expression in query.groupByExpressions ?: @[]) MADQL069AppendExpression(out, expression);
	[out appendString: @"];having="];
	MADQL069AppendExpression(out, query.havingExpression);
	[out appendString: @"order=["];
	for (MADQLOrderKey *key in query.orderByKeys ?: @[]) MADQL069AppendOrderKey(out, key);
	[out appendString: @"];reportOrder=["];
	for (MADQLOrderKey *key in query.reportGroupByKeys ?: @[]) MADQL069AppendOrderKey(out, key);
	[out appendString: @"];setLeft="];
	MADQL069AppendQueryFull(out, query.setLeft);
	[out appendString: @"setRight="];
	MADQL069AppendQueryFull(out, query.setRight);
	// Derived relation queries are traversed separately to avoid unbounded context coupling.
	NSMutableArray<MADQLSelectQuery *> *stack = [NSMutableArray array];
	NSMutableArray<MADQLRelation *> *relationStack = [NSMutableArray array];
	if (query.fromRelation != nil) [relationStack addObject: query.fromRelation];
	while (relationStack.count > 0) {
		MADQLRelation *relation = relationStack.lastObject;
		[relationStack removeLastObject];
		if (relation.kind == MADQLRelationKindJoin) {
			if (relation.right != nil) [relationStack addObject: relation.right];
			if (relation.left != nil) [relationStack addObject: relation.left];
		} else if (relation.kind == MADQLRelationKindDerived && relation.query != nil) {
			[stack addObject: relation.query];
		}
	}
	for (MADQLSelectQuery *derived in stack) {
		[out appendString: @"derivedQuery="];
		MADQL069AppendQueryFull(out, derived);
	}
	[out appendString: @");"];
}

static void MADQL069AppendQuery(NSMutableString *out, MADQLSelectQuery *query) {
	MADQL069AppendQueryFull(out, query);
}

static NSString *MADQL069BoundSummary(MADQLBoundStatement *bound) {
	NSMutableString *out = [NSMutableString string];
	[out appendFormat: @"root=%@ nodes=%lu cols=%lu columnsDict=%p nodesDict=%p;",
	 bound.rootNodeID, (unsigned long)bound.nodesByID.count,
	 (unsigned long)bound.columnsByNodeID.count,
	 (__bridge const void *)bound.columnsByNodeID, (__bridge const void *)bound.nodesByID];
	for (MADQLBoundNode *node in bound.orderedNodes) {
		[out appendFormat: @"%@[%@] outs=(", node.nodeID, node.name];
		for (MADQLBoundOutput *output in node.outputs) {
			[out appendFormat: @"%@=%@,", output.key, MADQueryValueTypeName(output.kind)];
			[out appendFormat: @"%d,", (int)output.scale];
		}
		[out appendString: @") cols=("];
		for (MADQueryColumn *column in bound.columnsByNodeID[node.nodeID] ?: @[]) {
			[out appendFormat: @"%@=%@:%d,", column.key, MADQueryValueTypeName(column.kind), (int)column.scale];
		}
		[out appendString: @");"];
	}
	return out;
}

static NSString *MADQL069BoundFingerprint(MADQLBoundStatement *bound) {
	NSMutableString *out = [NSMutableString string];
	[out appendFormat: @"bound@%p(statement@%p;root=%@;catalog=%d;columnsDict@%p;nodesDict@%p;",
	 (__bridge const void *)bound, (__bridge const void *)bound.statement, bound.rootNodeID,
	 bound.catalogChecked ? 1 : 0, (__bridge const void *)bound.columnsByNodeID,
	 (__bridge const void *)bound.nodesByID];
	[out appendFormat: @"diag=%lu;warn=%@;performed=%@;pending=%@;canonical=%@;",
	 (unsigned long)bound.diagnostics.count, bound.warnings, bound.checksPerformed,
	 bound.checksPending, MADQLCanonicalTextForBoundStatement(bound)];
	MADQLStatement *statement = bound.statement;
	[out appendFormat: @"statement@%p(rootQuery@%p;params=%lu;source=%@;",
	 (__bridge const void *)statement, (__bridge const void *)statement.rootQuery,
	 (unsigned long)statement.parameters.count, statement.sourceText ?: @"-"];
	for (MADQLParameterDeclaration *parameter in statement.parameters ?: @[]) {
		[out appendFormat: @"param(%@:%d:type=%ld:%lu:%lu:%d;", parameter.name.text ?: @"-",
		 parameter.name.quoted ? 1 : 0, (long)parameter.typeKind, (unsigned long)parameter.precision,
		 (unsigned long)parameter.scale, parameter.nullable ? 1 : 0];
		MADQL069AppendSpan(out, parameter.span);
		[out appendString: @");"];
	}
	MADQL069AppendQuery(out, statement.rootQuery);
	[out appendString: @");"];
	for (MADQLBoundNode *node in bound.orderedNodes) {
		[out appendFormat: @"node@%p(id=%@;name=%@;kind=%ld;syn=%d;root=%d;reach=%d;dist=%d;agg=%d;grp=%d;having=%d;push=%d;query@%p:%@;set=%ld:%@:%@;deps=%@;local=%@;warn=%@;source=%@;driver=%@;path=%@;alias=%@;table=%@;",
		 (__bridge const void *)node, node.nodeID, node.name, (long)node.kind,
		 node.isSynthetic ? 1 : 0, node.isRoot ? 1 : 0, node.reachable ? 1 : 0,
		 node.distinct ? 1 : 0, node.hasAggregates ? 1 : 0, node.hasGrouping ? 1 : 0,
		 node.hasHaving ? 1 : 0, node.pushable ? 1 : 0,
		 (__bridge const void *)node.query, node.query.nodeID ?: @"-",
		 (long)node.setOperation, node.setLeftNodeID ?: @"-", node.setRightNodeID ?: @"-",
		 node.dependencies, node.localOperations, node.warnings,
		 node.sourceName ?: @"-", node.driverToken ?: @"-", node.physicalPathComponents ?: @[],
		 node.effectiveTableAlias ?: @"-", node.physicalTableName ?: @"-"];
		MADQL069AppendSpan(out, node.span);
		[out appendFormat: @"inputsArr@%p(", (__bridge const void *)node.inputs];
		for (MADQLBoundInput *input in node.inputs) {
			[out appendFormat: @"in@%p(%@;decl=%@:%d;explicit=%d;idx=%lu;relKind=%ld;derived=%d;up=%@;src=%@;phys=%@;table=%@;with=%@;relation@%p:%ld:%@;",
			 (__bridge const void *)input, input.alias, input.declaredAlias.text ?: @"-",
			 input.declaredAlias.quoted ? 1 : 0, input.explicitAlias ? 1 : 0,
			 (unsigned long)input.index, (long)input.relationKind, input.isDerived ? 1 : 0,
			 input.upstreamNodeID ?: @"-", input.sourceName ?: @"-",
			 input.physicalPathComponents, input.tablePath, input.withName ?: @"-",
			 (__bridge const void *)input.relation, (long)input.relation.kind,
			 input.relation.effectiveAlias ?: @"-"];
			MADQL069AppendSpan(out, input.span);
			if (input.upstreamOutputsByKey != nil) {
				NSArray<NSString *> *keys = [input.upstreamOutputsByKey.allKeys sortedArrayUsingSelector: @selector(compare:)];
				[out appendFormat: @"upstream=%@;", keys];
				for (NSString *key in keys) {
					MADQLBoundOutput *output = input.upstreamOutputsByKey[key];
					[out appendFormat: @"%@=@%p:%@;", key, (__bridge const void *)output, output.identifier];
				}
			}
			[out appendString: @");"];
		}
		[out appendFormat: @")outputsArr@%p(", (__bridge const void *)node.outputs];
		for (MADQLBoundOutput *output in node.outputs) {
			[out appendFormat: @"out@%p(id=%@;key=%@;name=%@;ord=%lu;expr@%p;kind=%ld;scale=%d;null=%d;offset=%d;nullLit=%d;simple=%d;srcAlias=%@;srcField=%@;srcFieldName=%@;private=%d;linArr@%p=%@;",
			 (__bridge const void *)output, output.identifier, output.key, output.name,
			 (unsigned long)output.ordinal, (__bridge const void *)output.expression,
			 (long)output.kind, (int)output.scale, output.nullable ? 1 : 0,
			 output.offsetAware ? 1 : 0, output.nullLiteral ? 1 : 0, output.isSimpleField ? 1 : 0,
			 output.sourceAlias ?: @"-", output.sourceField ?: @"-", output.sourceFieldName ?: @"-",
			 output.isPrivate ? 1 : 0, (__bridge const void *)output.lineage, output.lineage];
			MADQL069AppendExpression(out, output.expression);
			[out appendString: @");"];
		}
		[out appendFormat: @")orderArr@%p(", (__bridge const void *)node.orderKeys];
		for (MADQLBoundOrderKey *key in node.orderKeys) {
			[out appendFormat: @"key@%p(source@%p:%@:%ld:%ld:%d:%ld:%@:%@:%@:%@;ref=%ld;alias=%@;field=%@;out=%@;owner=%@;dir=%ld;nulls=%ld;kind=%ld;scale=%d;",
			 (__bridge const void *)key, (__bridge const void *)(key.sourceKey),
			 key.sourceKey.name.displayText ?: @"-", (long)key.sourceKey.direction,
			 (long)key.sourceKey.nullsPlacement, key.sourceKey.nullsWasExplicit ? 1 : 0,
			 (long)key.sourceKey.referenceBindingKind, key.sourceKey.boundInputAlias ?: @"-",
			 key.sourceKey.boundFieldName ?: @"-", key.sourceKey.boundOutputKey ?: @"-",
			 key.sourceKey.boundOwnerNodeID ?: @"-", (long)key.referenceBindingKind,
			 key.inputAlias ?: @"-", key.fieldName ?: @"-", key.outputKey ?: @"-",
			 key.ownerNodeID ?: @"-", (long)key.direction, (long)key.nullsPlacement,
			 (long)key.kind, (int)key.scale];
			MADQL069AppendSpan(out, key.span);
			[out appendString: @");"];
		}
		[out appendFormat: @")colsArr@%p(", (__bridge const void *)bound.columnsByNodeID[node.nodeID]];
		for (MADQueryColumn *column in bound.columnsByNodeID[node.nodeID] ?: @[]) {
			[out appendFormat: @"col@%p(%@;%@;%ld;%d);", (__bridge const void *)column,
			 column.key, column.name, (long)column.kind, (int)column.scale];
		}
		[out appendString: @");"];
	}
	[out appendString: @");"];
	return out;
}

static void MADQL069CheckBoundUnchanged(NSString *label,
										MADQLBoundStatement *bound,
										NSString *before,
										NSMutableArray<NSString *> *failures) {
	NSString *after = MADQL069BoundFingerprint(bound);
	if (![before isEqualToString: after]) {
		MADQL069AddFailure(failures, [NSString stringWithFormat: @"%@: bound graph mutated; current=%@",
									  label, MADQL069BoundSummary(bound)]);
		MADQL069AddFailure(failures, [NSString stringWithFormat: @"%@: fingerprint before=%@", label, before]);
		MADQL069AddFailure(failures, [NSString stringWithFormat: @"%@: fingerprint after=%@", label, after]);
	}
}

@interface MADQL069Barrier : NSObject
@property (nonatomic, assign) NSUInteger expectedArrivals;
@property (nonatomic, assign) NSUInteger arrived;
@property (nonatomic, strong) NSCondition *condition;
- (instancetype)initWithExpectedArrivals:(NSUInteger)expected;
- (BOOL)arriveAndWaitForSeconds:(NSTimeInterval)seconds;
@end

@implementation MADQL069Barrier
- (instancetype)initWithExpectedArrivals:(NSUInteger)expected {
	if (self = [super init]) {
		_expectedArrivals = expected;
		_condition = [[NSCondition alloc] init];
	}
	return self;
}
- (BOOL)arriveAndWaitForSeconds:(NSTimeInterval)seconds {
	[self.condition lock];
	self.arrived += 1;
	if (self.arrived >= self.expectedArrivals) [self.condition broadcast];
	NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow: seconds];
	while (self.arrived < self.expectedArrivals) {
		if (![self.condition waitUntilDate: deadline]) break;
	}
	BOOL ok = self.arrived >= self.expectedArrivals;
	[self.condition unlock];
	return ok;
}
@end

@interface MADQL069GatingProvider : MADQLTestProvider
@property (nonatomic, strong) MADQL069Barrier *barrier;
@property (nonatomic) BOOL barrierFailed;
@end

@implementation MADQL069GatingProvider
- (MADDatabaseConnection *)connectionForSource:(MADQLSourceDescriptor *)source error:(NSError **)error {
	if (self.barrier != nil && ![self.barrier arriveAndWaitForSeconds: 15.0]) {
		self.barrierFailed = YES;
		if (error) *error = [NSError errorWithDomain: @"MADQL069" code: 99 userInfo: @{
			NSLocalizedDescriptionKey: @"deterministic concurrency barrier timed out" }];
		return nil;
	}
	return [super connectionForSource: source error: error];
}
@end

typedef NS_ENUM(NSInteger, MADQL069WorkerMode) {
	MADQL069WorkerModeSuccess = 0,
	MADQL069WorkerModeRefusedConnection = 1,
	MADQL069WorkerModeCancelled = 2,
};

static NSUInteger MADQL069WorkerRowCount(NSUInteger workerIndex) {
	return 16 + workerIndex;
}

static long long MADQL069WorkerRowID(NSUInteger workerIndex, NSUInteger rowIndex) {
	return (long long)((workerIndex + 1) * 1000 + rowIndex + 1);
}

static NSString *MADQL069WorkerLabel(NSUInteger workerIndex, NSUInteger rowIndex) {
	return [NSString stringWithFormat: @"worker-%lu-row-%02lu", (unsigned long)workerIndex, (unsigned long)rowIndex];
}

static NSString *MADQL069WorkerAmountType(NSUInteger workerIndex) {
	switch (workerIndex % 3) {
		case 0: return @"NUMERIC(12,2)";
		case 1: return @"NUMERIC(18,4)";
		default: return @"INTEGER";
	}
}

static MADQueryValueKind MADQL069WorkerAmountKind(NSUInteger workerIndex) {
	switch (workerIndex % 3) {
		case 0: return MADQueryValueKindNumber;
		case 1: return MADQueryValueKindNumber;
		default: return MADQueryValueKindInteger;
	}
}

static int16_t MADQL069WorkerAmountScale(NSUInteger workerIndex) {
	return (workerIndex % 3 == 0) ? 2 : ((workerIndex % 3 == 1) ? 4 : 0);
}

static BOOL MADQL069WorkerRowIsNull(NSUInteger workerIndex, NSUInteger rowIndex) {
	return (workerIndex == 4 && rowIndex == 1);
}

static id MADQL069WorkerExpectedAmount(NSUInteger workerIndex, NSUInteger rowIndex) {
	if (MADQL069WorkerRowIsNull(workerIndex, rowIndex)) return [NSNull null];
	if (workerIndex % 3 == 2) {
		return @((long long)((workerIndex + 1) * 100 + rowIndex));
	}
	if (workerIndex % 3 == 0) {
		long long whole = (long long)((workerIndex + 1) * 10 + rowIndex);
		int fraction = (int)((rowIndex % 4) * 25);
		return [NSString stringWithFormat: @"%lld.%02d", whole, fraction];
	}
	long long whole = (long long)((workerIndex + 1) * 10 + rowIndex);
	int fraction = (int)(((rowIndex % 4) == 0) ? 0 : ((rowIndex % 4) == 1 ? 1250 : ((rowIndex % 4) == 2 ? 5000 : 6250)));
	return [NSString stringWithFormat: @"%lld.%04d", whole, fraction];
}

static NSDictionary<NSString *, NSURL *> *MADQL069CreateWorkerFixture(NSUInteger workerIndex) {
	NSUInteger rowCount = MADQL069WorkerRowCount(workerIndex);
	NSString *type = MADQL069WorkerAmountType(workerIndex);
	NSMutableArray<NSString *> *inserts = [NSMutableArray arrayWithCapacity: rowCount];
	for (NSUInteger rowIndex = 0; rowIndex < rowCount; rowIndex++) {
		id amount = MADQL069WorkerExpectedAmount(workerIndex, rowIndex);
		NSString *value = [amount isKindOfClass: [NSString class]] ? [NSString stringWithFormat: @"'%@'", amount]
			: [amount isKindOfClass: [NSNull class]] ? @"NULL" : [amount description];
		[inserts addObject: [NSString stringWithFormat: @"INSERT INTO T VALUES (%lld, %@, '%@');",
							 MADQL069WorkerRowID(workerIndex, rowIndex), value,
							 MADQL069WorkerLabel(workerIndex, rowIndex)]];
	}
	return MADQL069CreateT([NSString stringWithFormat: @"bug069-concurrent-%lu.sqlite3", (unsigned long)workerIndex],
						   type, inserts);
}

@interface MADQL069ConcurrentWorker : NSObject
@property (nonatomic, strong) MADQLBoundStatement *boundStatement;
@property (nonatomic, strong) NSDictionary<NSString *, NSURL *> *urls;
@property (nonatomic, assign) NSUInteger workerIndex;
@property (nonatomic, assign) MADQL069WorkerMode mode;
@property (nonatomic, strong) MADQL069Barrier *barrier;
@property (nonatomic, assign) BOOL finished;
@property (nonatomic, assign) BOOL succeeded;
@property (nonatomic, copy) NSString *failure;
- (void)run:(id)__unused unused;
- (BOOL)isFinished;
- (BOOL)isSucceeded;
- (NSString *)failureMessage;
@end

@implementation MADQL069ConcurrentWorker
- (void)run:(id)__unused unused {
	@autoreleasepool {
		BOOL succeeded = NO;
		NSString *failure = nil;
		@try {
			NSUInteger mark = [MADQLTestWorkspaceObserver mark];
			MADQLExecutionOptions *options = nil;
			MADQLTestProvider *provider = nil;
			if (self.mode == MADQL069WorkerModeCancelled) {
				options = [[MADQLExecutionOptions alloc] init];
				[options cancel];
				provider = [[MADQLTestProvider alloc] init];
			} else {
				MADQL069GatingProvider *gating = [[MADQL069GatingProvider alloc] init];
				gating.barrier = self.barrier;
				gating.refuseConnections = (self.mode == MADQL069WorkerModeRefusedConnection);
				provider = gating;
			}
			provider.urls = self.urls;
			MADQLExecutor *executor = [[MADQLExecutor alloc] initWithBoundStatement: self.boundStatement
																		 bindings: MADQLBindingsForSources(self.urls)
																		 provider: provider
																		  options: options];
			NSError *error = nil;
			MADQueryResult *result = [executor executeWithError: &error];
			if (self.mode == MADQL069WorkerModeSuccess && result != nil) {
				// Materializing rows releases the lazily owned result workspace.
				(void)result.rows;
			}
			NSArray<NSString *> *paths = [MADQLTestWorkspaceObserver createdPathsSinceMark: mark];
			NSString *leaked = nil;
			BOOL removed = MADQLWorkspacePathsAllRemoved(paths, &leaked);
			BOOL exact = NO;
			if (self.mode == MADQL069WorkerModeCancelled) {
				exact = (result == nil && error != nil &&
						 [error.domain isEqualToString: MADQLErrorDomain] &&
						 error.code == MADQLErrorCancelled &&
						 [error.userInfo[MADQLDiagnosticCodeErrorKey] isEqualToString: @"E_CANCELLED"] &&
						 paths.count == 0 && removed);
				if (!exact) {
					failure = [NSString stringWithFormat: @"worker %lu cancelled: result=%d error=%@ code=%ld paths=%lu removed=%d",
							   (unsigned long)self.workerIndex, result != nil ? 1 : 0,
							   error.localizedDescription ?: @"none", (long)error.code,
							   (unsigned long)paths.count, removed ? 1 : 0];
				}
			} else if (self.mode == MADQL069WorkerModeRefusedConnection) {
				BOOL barrierOK = !((MADQL069GatingProvider *)provider).barrierFailed;
				exact = (barrierOK && result == nil && error != nil &&
						 [error.domain isEqualToString: MADQLErrorDomain] &&
						 error.code == MADQLErrorSource &&
						 [error.userInfo[MADQLDiagnosticCodeErrorKey] isEqualToString: @"E_SOURCE"] &&
						 paths.count > 0 && removed);
				if (!exact) {
					failure = [NSString stringWithFormat: @"worker %lu refused: barrier=%d result=%d error=%@ code=%ld paths=%lu removed=%d leaked=%@",
							   (unsigned long)self.workerIndex, barrierOK ? 1 : 0, result != nil ? 1 : 0,
							   error.localizedDescription ?: @"none", (long)error.code,
							   (unsigned long)paths.count, removed ? 1 : 0, leaked ?: @"none"];
				}
			} else {
				NSUInteger expectedRows = MADQL069WorkerRowCount(self.workerIndex);
				MADQueryValueKind expectedKind = MADQL069WorkerAmountKind(self.workerIndex);
				int16_t expectedScale = MADQL069WorkerAmountScale(self.workerIndex);
				exact = (error == nil && result != nil && !result.truncated &&
						 result.rowCount == expectedRows && result.returned == expectedRows &&
						 result.columns.count == 3 &&
						 result.columns[0].kind == MADQueryValueKindInteger && result.columns[0].scale == 0 &&
						 result.columns[1].kind == expectedKind && result.columns[1].scale == expectedScale &&
						 result.columns[2].kind == MADQueryValueKindText && result.columns[2].scale == 0 &&
						 paths.count > 0 && removed);
				for (NSUInteger rowIndex = 0; exact && rowIndex < expectedRows; rowIndex++) {
					NSArray *row = [result rowAtIndex: rowIndex];
					exact = (row.count == 3 &&
							 [row[0] isKindOfClass: [NSNumber class]] &&
							 [row[0] longLongValue] == MADQL069WorkerRowID(self.workerIndex, rowIndex) &&
							 [row[2] isKindOfClass: [NSString class]] &&
							 [row[2] isEqualToString: MADQL069WorkerLabel(self.workerIndex, rowIndex)]);
					if (!exact) break;
					id expectedAmount = MADQL069WorkerExpectedAmount(self.workerIndex, rowIndex);
					if (expectedAmount == [NSNull null]) {
						exact = (row[1] == [NSNull null]);
					} else if (expectedKind == MADQueryValueKindInteger) {
						exact = ([row[1] isKindOfClass: [NSNumber class]] &&
								 [row[1] longLongValue] == [expectedAmount longLongValue]);
					} else {
						exact = ([row[1] isKindOfClass: [NSString class]] &&
								 [row[1] isEqualToString: expectedAmount]);
					}
				}
				if (!exact) {
					failure = [NSString stringWithFormat: @"worker %lu success: rows=%lu/%lu cols=%@ expectedKind=%@:%d paths=%lu removed=%d leaked=%@ error=%@ firstRow=%@",
							   (unsigned long)self.workerIndex, (unsigned long)(result ? result.returned : 0),
							   (unsigned long)expectedRows, result ? MADQL069ColumnSignature(result) : @"(nil)",
							   MADQueryValueTypeName(expectedKind), (int)expectedScale,
							   (unsigned long)paths.count, removed ? 1 : 0, leaked ?: @"none",
							   error.localizedDescription ?: @"none",
							   (result && result.returned > 0) ? [result rowAtIndex: 0] : @[]];
				}
			}
			succeeded = exact;
		} @catch (NSException *exception) {
			succeeded = NO;
			failure = [NSString stringWithFormat: @"worker %lu exception: %@", (unsigned long)self.workerIndex,
					   exception.reason ?: exception.name];
		}
		@synchronized(self) {
			self.succeeded = succeeded;
			self.failure = failure;
		}
	}
	// Publish completion only after the autorelease pool and its temporaries are gone.
	@synchronized(self) { self.finished = YES; }
}
- (BOOL)isFinished {
	@synchronized(self) { return self.finished; }
}
- (BOOL)isSucceeded {
	@synchronized(self) { return self.succeeded; }
}
- (NSString *)failureMessage {
	NSString *failure = nil;
	@synchronized(self) {
		failure = self.failure;
#if !__has_feature(objc_arc)
		failure = [[failure retain] autorelease];
#endif
	}
	return failure;
}
@end

static NSArray<NSString *> *MADQL069RunSequentialChecks(void) {
	NSMutableArray<NSString *> *failures = [NSMutableArray array];
	NSString *query = @"SELECT t.id AS id, t.amount AS amount, t.label AS label FROM t.T AS t ORDER BY t.id ASC;";
	NSDictionary<NSString *, NSURL *> *urlA = MADQL069CreateT(@"bug069-seq-a.sqlite3", @"NUMERIC(12,2)", @[
		@"INSERT INTO T VALUES (1, '12.34', 'two-scale'), (2, '0.10', 'second');"]);
	NSDictionary<NSString *, NSURL *> *urlB = MADQL069CreateT(@"bug069-seq-b.sqlite3", @"NUMERIC(18,4)", @[
		@"INSERT INTO T VALUES (1, '12.3456', 'four-scale'), (2, '0.1000', 'second');"]);
	NSDictionary<NSString *, NSURL *> *urlC = MADQL069CreateT(@"bug069-seq-c.sqlite3", @"INTEGER", @[
		@"INSERT INTO T VALUES (1, 7, 'integer'), (2, 0, 'second');"]);
	NSDictionary<NSString *, NSURL *> *urlD = MADQL069CreateT(@"bug069-seq-d.sqlite3", @"NUMERIC(18,4)", @[
		@"INSERT INTO T VALUES (1, NULL, 'null-value'), (2, '0.2500', 'second');"]);
	NSDictionary<NSString *, NSURL *> *urlE = MADQL069CreateT(@"bug069-seq-e.sqlite3", @"NUMERIC(12,2)", @[]);
	NSDictionary<NSString *, NSURL *> *urlBad = MADQL069CreateT(@"bug069-seq-bad.sqlite3", @"NUMERIC(12,2)", @[]);
	sqlite3 *badDB = NULL;
	if (sqlite3_open([urlBad[@"t"] path].UTF8String, &badDB) == SQLITE_OK) {
		sqlite3_exec(badDB, "DROP TABLE T;", NULL, NULL, NULL);
		sqlite3_close(badDB);
	}

	NSString *columnsA = @"id:(Integer,0),amount:(Number,2),label:(String,0)";
	NSString *rowsA = @"[1,12.34,two-scale][2,0.10,second]";
	NSString *columnsB = @"id:(Integer,0),amount:(Number,4),label:(String,0)";
	NSString *rowsB = @"[1,12.3456,four-scale][2,0.1000,second]";
	NSString *columnsC = @"id:(Integer,0),amount:(Integer,0),label:(String,0)";
	NSString *rowsC = @"[1,7,integer][2,0,second]";
	NSString *columnsD = @"id:(Integer,0),amount:(Number,4),label:(String,0)";
	NSString *rowsD = @"[1,NULL,null-value][2,0.2500,second]";
	NSString *columnsE = @"id:(Integer,0),amount:(Number,2),label:(String,0)";

	NSArray<NSDictionary *> *cases = @[
		@{ @"name": @"A", @"urls": urlA, @"columns": columnsA, @"rows": rowsA, @"count": @2 },
		@{ @"name": @"B", @"urls": urlB, @"columns": columnsB, @"rows": rowsB, @"count": @2 },
		@{ @"name": @"C", @"urls": urlC, @"columns": columnsC, @"rows": rowsC, @"count": @2 },
		@{ @"name": @"D", @"urls": urlD, @"columns": columnsD, @"rows": rowsD, @"count": @2 },
		@{ @"name": @"E", @"urls": urlE, @"columns": columnsE, @"rows": @"", @"count": @0 },
	];

	// Fresh independent bindings establish control signatures for every fixture.
	NSMutableDictionary<NSString *, NSString *> *controls = [NSMutableDictionary dictionary];
	for (NSDictionary *item in cases) {
		NSString *itemName = item[@"name"];
		NSDictionary<NSString *, NSURL *> *itemURLs = item[@"urls"];
		NSString *itemColumns = item[@"columns"];
		NSString *itemRows = item[@"rows"];
		NSUInteger itemCount = [item[@"count"] unsignedIntegerValue];
		MADQLStatementParseResult *parsed = MADQLParseStatement(query);
		if (!parsed.succeeded) {
			MADQL069AddFailure(failures, [NSString stringWithFormat: @"fresh %@ parse failed: %@", itemName, parsed.diagnostics]);
			continue;
		}
		MADQLBoundStatement *control = [MADQLBinder bindStatement: parsed.statement
														 bindings: MADQLBindingsForSources(itemURLs)
														  catalog: nil];
		if (!control.succeeded) {
			MADQL069AddFailure(failures, [NSString stringWithFormat: @"fresh %@ bind failed: %@", itemName, control.diagnostics]);
			continue;
		}
		NSString *before = MADQL069BoundFingerprint(control);
		NSError *error = nil;
		MADQueryResult *result = MADQL069ExecuteBound(control, itemURLs, nil, &error, nil);
		if (MADQL069CheckResult([@"fresh-" stringByAppendingString: itemName], result, error,
								itemColumns, itemRows, itemCount, failures)) {
			controls[itemName] = MADQL069ResultSignature(result);
		}
		MADQL069CheckBoundUnchanged([@"fresh-" stringByAppendingString: itemName], control, before, failures);
	}

	// One shared structurally bound statement reused with a new executor per execution.
	MADQLStatementParseResult *sharedParsed = MADQLParseStatement(query);
	if (!sharedParsed.succeeded) {
		MADQL069AddFailure(failures, [NSString stringWithFormat: @"shared parse failed: %@", sharedParsed.diagnostics]);
		return failures;
	}
	MADQLBoundStatement *shared = [MADQLBinder bindStatement: sharedParsed.statement
													bindings: MADQLBindingsForSources(urlA)
													 catalog: nil];
	if (!shared.succeeded) {
		MADQL069AddFailure(failures, [NSString stringWithFormat: @"shared bind failed: %@", shared.diagnostics]);
		return failures;
	}
	MADQLBoundNode *sharedRoot = shared.nodesByID[shared.rootNodeID];
	for (MADQLBoundOutput *output in sharedRoot.outputs ?: @[]) {
		if (output.kind != MADQueryValueKindUnknown || output.scale != 0) {
			MADQL069AddFailure(failures, [NSString stringWithFormat: @"shared bind should leave output %@ Unknown/0, got %@/%d",
										  output.key, MADQueryValueTypeName(output.kind), (int)output.scale]);
		}
	}
	NSString *sharedBefore = MADQL069BoundFingerprint(shared);
	NSUInteger sequence[] = { 0, 1, 2, 1, 0, 3, 4, 0, 1 };
	for (NSUInteger i = 0; i < sizeof(sequence) / sizeof(sequence[0]); i++) {
		NSDictionary *item = cases[sequence[i]];
		NSString *itemName = item[@"name"];
		NSDictionary<NSString *, NSURL *> *itemURLs = item[@"urls"];
		NSString *itemColumns = item[@"columns"];
		NSString *itemRows = item[@"rows"];
		NSUInteger itemCount = [item[@"count"] unsignedIntegerValue];
		NSError *error = nil;
		MADQueryResult *result = MADQL069ExecuteBound(shared, itemURLs, nil, &error, nil);
		NSString *label = [NSString stringWithFormat: @"shared-on-%@#%lu", itemName, (unsigned long)i];
		if (MADQL069CheckResult(label, result, error, itemColumns, itemRows, itemCount, failures)) {
			NSString *control = controls[itemName];
			if (control != nil && ![MADQL069ResultSignature(result) isEqualToString: control]) {
				MADQL069AddFailure(failures, [NSString stringWithFormat: @"%@: signature %@ differs from fresh control %@",
											  label, MADQL069ResultSignature(result), control]);
			}
		}
		MADQL069CheckBoundUnchanged(label, shared, sharedBefore, failures);
	}

	// Failed execution followed by successful execution on the same shared statement.
	{
		NSError *error = nil;
		MADQueryResult *result = MADQL069ExecuteBound(shared, urlBad, nil, &error, nil);
		MADQL069CheckError(@"shared-on-bad-source", result, error, MADQLErrorSource, @"E_SOURCE", nil, failures);
		MADQL069CheckBoundUnchanged(@"shared-on-bad-source", shared, sharedBefore, failures);
		error = nil;
		result = MADQL069ExecuteBound(shared, urlA, nil, &error, nil);
		MADQL069CheckResult(@"shared-on-A-after-failure", result, error, columnsA, rowsA, 2, failures);
		MADQL069CheckBoundUnchanged(@"shared-on-A-after-failure", shared, sharedBefore, failures);
	}
	// Cancelled execution followed by successful execution on the same shared statement.
	{
		MADQLExecutionOptions *options = [[MADQLExecutionOptions alloc] init];
		[options cancel];
		NSError *error = nil;
		MADQueryResult *result = MADQL069ExecuteBound(shared, urlA, options, &error, nil);
		MADQL069CheckError(@"shared-cancelled", result, error, MADQLErrorCancelled, @"E_CANCELLED", nil, failures);
		MADQL069CheckBoundUnchanged(@"shared-cancelled", shared, sharedBefore, failures);
		error = nil;
		result = MADQL069ExecuteBound(shared, urlB, nil, &error, nil);
		MADQL069CheckResult(@"shared-on-B-after-cancel", result, error, columnsB, rowsB, 2, failures);
		MADQL069CheckBoundUnchanged(@"shared-on-B-after-cancel", shared, sharedBefore, failures);
	}

	// Integer-first then four-decimal then two-decimal through one shared statement.
	MADQLStatementParseResult *cfParsed = MADQLParseStatement(query);
	MADQLBoundStatement *sharedCF = [MADQLBinder bindStatement: cfParsed.statement
													  bindings: MADQLBindingsForSources(urlC)
													   catalog: nil];
	NSString *cfBefore = MADQL069BoundFingerprint(sharedCF);
	NSError *cfError = nil;
	MADQueryResult *cfResult = MADQL069ExecuteBound(sharedCF, urlC, nil, &cfError, nil);
	MADQL069CheckResult(@"sharedCB-on-C", cfResult, cfError, columnsC, rowsC, 2, failures);
	cfError = nil;
	cfResult = MADQL069ExecuteBound(sharedCF, urlB, nil, &cfError, nil);
	MADQL069CheckResult(@"sharedCB-on-B", cfResult, cfError, columnsB, rowsB, 2, failures);
	cfError = nil;
	cfResult = MADQL069ExecuteBound(sharedCF, urlA, nil, &cfError, nil);
	MADQL069CheckResult(@"sharedCB-on-A", cfResult, cfError, columnsA, rowsA, 2, failures);
	MADQL069CheckBoundUnchanged(@"sharedCB", sharedCF, cfBefore, failures);

	// One executor reused sequentially while its provider swaps fixtures.
	MADQLStatementParseResult *sameParsed = MADQLParseStatement(query);
	MADQLBoundStatement *sameBound = [MADQLBinder bindStatement: sameParsed.statement
													   bindings: MADQLBindingsForSources(urlA)
														catalog: nil];
	NSString *sameBefore = MADQL069BoundFingerprint(sameBound);
	MADQLTestProvider *mutableProvider = [[MADQLTestProvider alloc] init];
	mutableProvider.urls = urlA;
	MADQLExecutor *sameExecutor = [[MADQLExecutor alloc] initWithBoundStatement: sameBound
																	 bindings: MADQLBindingsForSources(urlA)
																	 provider: mutableProvider
																	  options: nil];
	NSUInteger sameSequence[] = { 0, 1, 2, 3, 4, 0, 1 };
	for (NSUInteger i = 0; i < sizeof(sameSequence) / sizeof(sameSequence[0]); i++) {
		NSDictionary *item = cases[sameSequence[i]];
		NSString *itemName = item[@"name"];
		NSDictionary<NSString *, NSURL *> *itemURLs = item[@"urls"];
		NSString *itemColumns = item[@"columns"];
		NSString *itemRows = item[@"rows"];
		NSUInteger itemCount = [item[@"count"] unsignedIntegerValue];
		mutableProvider.urls = itemURLs;
		NSError *error = nil;
		MADQueryResult *result = [sameExecutor executeWithError: &error];
		NSString *label = [NSString stringWithFormat: @"same-executor-%@#%lu", itemName, (unsigned long)i];
		if (MADQL069CheckResult(label, result, error, itemColumns, itemRows, itemCount, failures)) {
			NSString *control = controls[itemName];
			if (control != nil && ![MADQL069ResultSignature(result) isEqualToString: control]) {
				MADQL069AddFailure(failures, [NSString stringWithFormat: @"%@: signature %@ differs from fresh control %@",
											  label, MADQL069ResultSignature(result), control]);
			}
		}
		MADQL069CheckBoundUnchanged(label, sameBound, sameBefore, failures);
	}
	return failures;
}

static NSArray<NSString *> *MADQL069RunImmutabilityChecks(void) {
	NSMutableArray<NSString *> *failures = [NSMutableArray array];
	NSDictionary<NSString *, NSURL *> *urlA = MADQL069CreateT(@"bug069-imm-a.sqlite3", @"NUMERIC(12,2)", @[
		@"INSERT INTO T VALUES (1, '12.34', 'two-scale'), (2, '0.10', 'second');"]);
	NSDictionary<NSString *, NSURL *> *urlB = MADQL069CreateT(@"bug069-imm-b.sqlite3", @"NUMERIC(18,4)", @[
		@"INSERT INTO T VALUES (1, '12.3456', 'four-scale'), (2, '0.1000', 'second');"]);
	NSDictionary<NSString *, NSURL *> *urlBad = MADQL069CreateT(@"bug069-imm-bad.sqlite3", @"NUMERIC(12,2)", @[]);
	sqlite3 *badDB = NULL;
	if (sqlite3_open([urlBad[@"t"] path].UTF8String, &badDB) == SQLITE_OK) {
		sqlite3_exec(badDB, "DROP TABLE T;", NULL, NULL, NULL);
		sqlite3_close(badDB);
	}
	NSString *query = @"WITH D AS (SELECT a.id AS id, a.amount AS amount FROM t.T AS a) "
					  @"SELECT d.id AS id, d.amount AS amount FROM D AS d ORDER BY d.id ASC;";
	MADQLStatementParseResult *parsed = MADQLParseStatement(query);
	if (!parsed.succeeded) {
		MADQL069AddFailure(failures, [NSString stringWithFormat: @"immutability parse failed: %@", parsed.diagnostics]);
		return failures;
	}
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: parsed.statement
												   bindings: MADQLBindingsForSources(urlA)
													catalog: nil];
	if (!bound.succeeded) {
		MADQL069AddFailure(failures, [NSString stringWithFormat: @"immutability bind failed: %@", bound.diagnostics]);
		return failures;
	}
	if (bound.nodesByID.count < 2 || bound.orderedNodes.count < 2) {
		MADQL069AddFailure(failures, @"immutability query should bind multiple nested nodes");
	}
	NSString *columns2 = @"id:(Integer,0),amount:(Number,2)";
	NSString *rows2 = @"[1,12.34][2,0.10]";
	NSString *columns4 = @"id:(Integer,0),amount:(Number,4)";
	NSString *rows4 = @"[1,12.3456][2,0.1000]";
	NSString *before = MADQL069BoundFingerprint(bound);
	NSError *error = nil;
	MADQueryResult *result = MADQL069ExecuteBound(bound, urlA, nil, &error, nil);
	MADQL069CheckResult(@"immutable-success-A", result, error, columns2, rows2, 2, failures);
	MADQL069CheckBoundUnchanged(@"immutable-success-A", bound, before, failures);
	error = nil;
	result = MADQL069ExecuteBound(bound, urlB, nil, &error, nil);
	MADQL069CheckResult(@"immutable-success-B", result, error, columns4, rows4, 2, failures);
	MADQL069CheckBoundUnchanged(@"immutable-success-B", bound, before, failures);
	error = nil;
	result = MADQL069ExecuteBound(bound, urlBad, nil, &error, nil);
	MADQL069CheckError(@"immutable-failure", result, error, MADQLErrorSource, @"E_SOURCE", nil, failures);
	MADQL069CheckBoundUnchanged(@"immutable-failure", bound, before, failures);
	MADQLExecutionOptions *options = [[MADQLExecutionOptions alloc] init];
	[options cancel];
	error = nil;
	result = MADQL069ExecuteBound(bound, urlB, options, &error, nil);
	MADQL069CheckError(@"immutable-cancel", result, error, MADQLErrorCancelled, @"E_CANCELLED", nil, failures);
	MADQL069CheckBoundUnchanged(@"immutable-cancel", bound, before, failures);
	for (NSUInteger i = 0; i < 6; i++) {
		BOOL useB = (i % 2) == 1;
		error = nil;
		result = MADQL069ExecuteBound(bound, useB ? urlB : urlA, nil, &error, nil);
		MADQL069CheckResult([NSString stringWithFormat: @"immutable-repeat-%lu", (unsigned long)i], result, error,
							useB ? columns4 : columns2, useB ? rows4 : rows2, 2, failures);
		MADQL069CheckBoundUnchanged([NSString stringWithFormat: @"immutable-repeat-%lu", (unsigned long)i],
									bound, before, failures);
	}

	// Catalog-bound immutable statement also stays unchanged across execution.
	MADQLTestCatalog *catalog = [[MADQLTestCatalog alloc] init];
	catalog.tables = @{ @"t": @[ MADQLTable(@"T", @[
		MADQLField(@"id", @"Integer", MADQueryValueKindInteger),
		MADQLField(@"amount", @"Numeric(18,4)", MADQueryValueKindNumber),
		MADQLField(@"label", @"String", MADQueryValueKindText),
	]) ] };
	NSString *simpleQuery = @"SELECT t.id AS id, t.amount AS amount, t.label AS label FROM t.T AS t ORDER BY t.id ASC;";
	MADQLStatementParseResult *catalogParsed = MADQLParseStatement(simpleQuery);
	MADQLBoundStatement *catalogBound = [MADQLBinder bindStatement: catalogParsed.statement
														  bindings: MADQLBindingsForSources(urlA)
														   catalog: catalog];
	if (!catalogBound.succeeded) {
		MADQL069AddFailure(failures, [NSString stringWithFormat: @"catalog bind failed: %@", catalogBound.diagnostics]);
	} else {
		NSString *catalogBefore = MADQL069BoundFingerprint(catalogBound);
		error = nil;
		result = MADQL069ExecuteBound(catalogBound, urlA, nil, &error, nil);
		MADQL069CheckResult(@"immutable-catalog-A", result, error,
							@"id:(Integer,0),amount:(Number,4),label:(String,0)",
							@"[1,12.3400,two-scale][2,0.1000,second]", 2, failures);
		MADQL069CheckBoundUnchanged(@"immutable-catalog-A", catalogBound, catalogBefore, failures);
	}

	// Non-identity finalization (used by authoring stable-ID adoption) returns a new
	// immutable statement without changing the receiver or its referenced AST.
	{
		NSMutableDictionary<NSString *, NSString *> *mapping = [NSMutableDictionary dictionary];
		NSUInteger remapIndex = 0;
		for (MADQLBoundNode *node in bound.orderedNodes) {
			mapping[node.nodeID] = [NSString stringWithFormat: @"q%lu", (unsigned long)(remapIndex++ + 20)];
		}
		NSError *remapError = nil;
		MADQLBoundStatement *adopted = [bound madql_boundStatementByRemappingNodeIDs: mapping error: &remapError];
		if (adopted == nil) {
			MADQL069AddFailure(failures, [NSString stringWithFormat: @"remapping returned nil: %@", remapError]);
		} else {
			if (adopted == bound) MADQL069AddFailure(failures, @"remapping must return a new bound statement");
			if (![adopted.rootNodeID isEqualToString: mapping[bound.rootNodeID] ?: bound.rootNodeID]) {
				MADQL069AddFailure(failures, [NSString stringWithFormat: @"remapped root=%@ expected=%@",
											  adopted.rootNodeID, mapping[bound.rootNodeID]]);
			}
			if (adopted.statement != bound.statement) {
				MADQL069AddFailure(failures, @"remapping should reuse the read-only parsed AST");
			}
			for (MADQLBoundNode *oldNode in bound.orderedNodes) {
				NSString *newID = mapping[oldNode.nodeID];
				MADQLBoundNode *newNode = adopted.nodesByID[newID];
				if (newNode == nil) {
					MADQL069AddFailure(failures, [NSString stringWithFormat: @"remapped node %@ missing", newID]);
					continue;
				}
				if (![newNode.nodeID isEqualToString: newID] || newNode.query != oldNode.query) {
					MADQL069AddFailure(failures, [NSString stringWithFormat: @"remapped node %@ identity mismatch", newID]);
				}
				NSArray<MADQueryColumn *> *oldColumns = bound.columnsByNodeID[oldNode.nodeID];
				NSArray<MADQueryColumn *> *newColumns = adopted.columnsByNodeID[newID];
				if (oldColumns.count != newColumns.count || !oldColumns.firstObject || !newColumns.firstObject ||
					oldColumns.firstObject.kind != newColumns.firstObject.kind ||
					oldColumns.firstObject.scale != newColumns.firstObject.scale) {
					MADQL069AddFailure(failures, [NSString stringWithFormat: @"remapped columns mismatch for %@", newID]);
				}
				for (NSUInteger i = 0; i < oldNode.outputs.count && i < newNode.outputs.count; i++) {
					MADQLBoundOutput *oldOut = oldNode.outputs[i];
					MADQLBoundOutput *newOut = newNode.outputs[i];
					NSString *expectedIdentifier = oldOut.identifier;
					NSString *prefix = [oldNode.nodeID stringByAppendingString: @"."];
					if ([expectedIdentifier hasPrefix: prefix]) {
						expectedIdentifier = [newID stringByAppendingFormat: @".%@",
											  [expectedIdentifier substringFromIndex: prefix.length]];
					}
					if (![newOut.identifier isEqualToString: expectedIdentifier] ||
						![newOut.key isEqualToString: oldOut.key] ||
						newOut.expression != oldOut.expression) {
						MADQL069AddFailure(failures, [NSString stringWithFormat: @"remapped output mismatch %@->%@",
													  oldOut.identifier, newOut.identifier]);
					}
				}
				NSMutableArray<NSString *> *expectedDeps = [NSMutableArray array];
				for (NSString *dep in oldNode.dependencies) {
					[expectedDeps addObject: mapping[dep] ?: dep];
				}
				if (![[NSSet setWithArray: newNode.dependencies] isEqualToSet: [NSSet setWithArray: expectedDeps]]) {
					MADQL069AddFailure(failures, [NSString stringWithFormat: @"remapped dependencies mismatch for %@", newID]);
				}
				for (MADQLBoundInput *input in newNode.inputs) {
					if (input.upstreamNodeID != nil && mapping[input.upstreamNodeID] != nil) {
						MADQL069AddFailure(failures, [NSString stringWithFormat: @"remapped input upstream %@ was not mapped",
													  input.upstreamNodeID]);
					}
				}
			}
			MADQL069CheckBoundUnchanged(@"source-bound-after-remap", bound, before, failures);
			// The original bound's summary must also differ only in the new object; executing
			// the adopted statement resolves metadata identically to the source statement.
			remapError = nil;
			MADQueryResult *remappedResult = MADQL069ExecuteBound(adopted, urlB, nil, &remapError, nil);
			MADQL069CheckResult(@"remapped-execute-B", remappedResult, remapError, columns4, rows4, 2, failures);
			remapError = nil;
			remappedResult = MADQL069ExecuteBound(adopted, urlA, nil, &remapError, nil);
			MADQL069CheckResult(@"remapped-execute-A", remappedResult, remapError, columns2, rows2, 2, failures);
		}
		// Colliding new IDs are refused and leave the receiver unchanged.
		NSMutableDictionary<NSString *, NSString *> *collision = [NSMutableDictionary dictionary];
		for (MADQLBoundNode *node in bound.orderedNodes) collision[node.nodeID] = @"qX";
		remapError = nil;
		MADQLBoundStatement *collided = [bound madql_boundStatementByRemappingNodeIDs: collision error: &remapError];
		if (collided != nil || remapError == nil ||
			![remapError.domain isEqualToString: MADQLErrorDomain] || remapError.code != MADQLErrorInternal) {
			MADQL069AddFailure(failures, @"colliding remap must fail with an internal MADQLError");
		}
		MADQL069CheckBoundUnchanged(@"source-bound-after-collision", bound, before, failures);
	}
	return failures;
}

static NSArray<NSString *> *MADQL069RunCompoundChecks(void) {
	NSMutableArray<NSString *> *failures = [NSMutableArray array];
	// Set-operation statement with a structural bind: operand and compound kinds/scales resolve at execution.
	NSDictionary<NSString *, NSURL *> *soA = MADQL069CreateCompound(@"bug069-so-a.sqlite3",
		@"NUMERIC(12,2)", @"NUMERIC(12,2)",
		@[ @"INSERT INTO L VALUES (1, '12.34'), (2, '0.10');" ],
		@[ @"INSERT INTO R VALUES (3, '1.20'), (4, '0.00');" ]);
	NSDictionary<NSString *, NSURL *> *soB = MADQL069CreateCompound(@"bug069-so-b.sqlite3",
		@"NUMERIC(18,4)", @"NUMERIC(18,4)",
		@[ @"INSERT INTO L VALUES (1, '12.3456');" ],
		@[ @"INSERT INTO R VALUES (3, '1.2000');" ]);
	NSDictionary<NSString *, NSURL *> *soMix = MADQL069CreateCompound(@"bug069-so-mix.sqlite3",
		@"NUMERIC(18,4)", @"NUMERIC(12,2)",
		@[ @"INSERT INTO L VALUES (1, '12.3456');" ],
		@[ @"INSERT INTO R VALUES (3, '1.20');" ]);
	NSDictionary<NSString *, NSURL *> *soBad = MADQL069CreateCompound(@"bug069-so-bad.sqlite3",
		@"INTEGER", @"TEXT",
		@[ @"INSERT INTO L VALUES (1, 7);" ],
		@[ @"INSERT INTO R VALUES (3, 'text');" ]);
	NSString *compoundQuery =
		@"SELECT l.id AS id, l.amount AS amount FROM t.L AS l "
		@"UNION ALL SELECT r.id AS id, r.amount AS amount FROM t.R AS r ORDER BY id ASC;";
	MADQLStatementParseResult *compoundParsed = MADQLParseStatement(compoundQuery);
	if (!compoundParsed.succeeded) {
		MADQL069AddFailure(failures, [NSString stringWithFormat: @"compound parse failed: %@", compoundParsed.diagnostics]);
	} else {
		MADQLBoundStatement *bound = [MADQLBinder bindStatement: compoundParsed.statement
													   bindings: MADQLBindingsForSources(soA)
														catalog: nil];
		if (!bound.succeeded) {
			MADQL069AddFailure(failures, [NSString stringWithFormat: @"compound bind failed: %@", bound.diagnostics]);
		} else {
			NSString *before = MADQL069BoundFingerprint(bound);
			NSError *error = nil;
			MADQueryResult *result = MADQL069ExecuteBound(bound, soA, nil, &error, nil);
			MADQL069CheckResult(@"compound-A", result, error,
								@"id:(Integer,0),amount:(Number,2)",
								@"[1,12.34][2,0.10][3,1.20][4,0.00]", 4, failures);
			MADQL069CheckBoundUnchanged(@"compound-A", bound, before, failures);
			error = nil;
			result = MADQL069ExecuteBound(bound, soB, nil, &error, nil);
			MADQL069CheckResult(@"compound-B", result, error,
								@"id:(Integer,0),amount:(Number,4)",
								@"[1,12.3456][3,1.2000]", 2, failures);
			MADQL069CheckBoundUnchanged(@"compound-B", bound, before, failures);
			error = nil;
			result = MADQL069ExecuteBound(bound, soMix, nil, &error, nil);
			MADQL069CheckResult(@"compound-mixed-scales", result, error,
								@"id:(Integer,0),amount:(Number,4)",
								@"[1,12.3456][3,1.2000]", 2, failures);
			MADQL069CheckBoundUnchanged(@"compound-mixed-scales", bound, before, failures);
			error = nil;
			result = MADQL069ExecuteBound(bound, soBad, nil, &error, nil);
			MADQL069CheckError(@"compound-incompatible", result, error,
							   MADQLErrorType, @"E_TYPE", @"incompatible_types", failures);
			MADQL069CheckBoundUnchanged(@"compound-incompatible", bound, before, failures);
			error = nil;
			result = MADQL069ExecuteBound(bound, soB, nil, &error, nil);
			MADQL069CheckResult(@"compound-B-after-refusal", result, error,
								@"id:(Integer,0),amount:(Number,4)",
								@"[1,12.3456][3,1.2000]", 2, failures);
			MADQL069CheckBoundUnchanged(@"compound-B-after-refusal", bound, before, failures);
		}
		// All-untyped-NULL compound remains refused at bind time.
		NSString *nullCompound = @"SELECT NULL AS v FROM t.L AS l UNION ALL SELECT NULL AS v FROM t.R AS r ORDER BY v ASC;";
		MADQLStatementParseResult *nullParsed = MADQLParseStatement(nullCompound);
		if (!nullParsed.succeeded) {
			MADQL069AddFailure(failures, [NSString stringWithFormat: @"null compound should parse: %@", nullParsed.diagnostics]);
		} else {
			MADQLBoundStatement *nullBound = [MADQLBinder bindStatement: nullParsed.statement
															   bindings: MADQLBindingsForSources(soA)
																catalog: nil];
			BOOL found = NO;
			for (MADQLDiagnostic *diagnostic in nullBound.diagnostics) {
				if ([diagnostic.code isEqualToString: @"E_TYPE"] &&
					[diagnostic.reason isEqualToString: @"untyped_null"]) {
					found = YES;
				}
			}
			if (nullBound.succeeded || !found) {
				MADQL069AddFailure(failures, [NSString stringWithFormat: @"all-NULL compound refusal lost: %@", nullBound.diagnostics]);
			}
		}
	}

	// Multi-source composition: alpha (join Orders/Lines) LEFT JOIN beta Accounts.
	NSArray<NSString *> *betaStatements = @[
		@"CREATE TABLE Accounts(AccountId INTEGER PRIMARY KEY, Email TEXT);",
		@"INSERT INTO Accounts VALUES (100, 'north@example.invalid');",
	];
	NSMutableArray<NSString *> *alphaStatements1 = [NSMutableArray arrayWithObjects:
		@"CREATE TABLE Orders(OrderId INTEGER PRIMARY KEY, OrderCode TEXT, OrderDay TEXT, AccountId INTEGER);",
		@"CREATE TABLE Lines(OrderId INTEGER, Item TEXT, Qty INTEGER, LineTotal NUMERIC(12,2));",
		@"INSERT INTO Orders VALUES (1, 'K-1', '2026-02-01', 100);",
		@"INSERT INTO Lines VALUES (1, 'Bolt', 1, 50.00), (1, 'Nut', 2, 120.00), (1, 'Washer', 1, 30.00);",
		nil];
	NSMutableArray<NSString *> *alphaStatements2 = [NSMutableArray arrayWithObjects:
		@"CREATE TABLE Orders(OrderId INTEGER PRIMARY KEY, OrderCode TEXT, OrderDay TEXT, AccountId INTEGER);",
		@"CREATE TABLE Lines(OrderId INTEGER, Item TEXT, Qty INTEGER, LineTotal NUMERIC(18,4));",
		@"INSERT INTO Orders VALUES (1, 'K-1', '2026-02-01', 100);",
		@"INSERT INTO Lines VALUES (1, 'Bolt', 1, '50.1250'), (1, 'Nut', 2, '120.0625'), (1, 'Washer', 1, '30.0000');",
		nil];
	NSDictionary<NSString *, NSURL *> *urls1 = @{
		@"alpha": MADQLCreateSQLiteFile(@"bug069-comp-alpha1.sqlite3", alphaStatements1),
		@"beta": MADQLCreateSQLiteFile(@"bug069-comp-beta1.sqlite3", betaStatements),
	};
	NSDictionary<NSString *, NSURL *> *urls2 = @{
		@"alpha": MADQLCreateSQLiteFile(@"bug069-comp-alpha2.sqlite3", alphaStatements2),
		@"beta": MADQLCreateSQLiteFile(@"bug069-comp-beta2.sqlite3", betaStatements),
	};
	NSString *composedQuery =
		@"SELECT o.OrderCode AS code, l.Item AS item, l.LineTotal AS lineTotal, a.Email AS email "
		@"FROM alpha.Orders AS o INNER JOIN alpha.Lines AS l ON o.OrderId = l.OrderId "
		@"LEFT OUTER JOIN beta.Accounts AS a ON o.AccountId = a.AccountId "
		@"WHERE o.OrderId = 1 ORDER BY l.Item ASC;";
	MADQLStatementParseResult *composedParsed = MADQLParseStatement(composedQuery);
	if (!composedParsed.succeeded) {
		MADQL069AddFailure(failures, [NSString stringWithFormat: @"composed parse failed: %@", composedParsed.diagnostics]);
	} else {
		MADQLBoundStatement *bound = [MADQLBinder bindStatement: composedParsed.statement
													   bindings: MADQLBindingsForSources(urls1)
														catalog: nil];
		if (!bound.succeeded) {
			MADQL069AddFailure(failures, [NSString stringWithFormat: @"composed bind failed: %@", bound.diagnostics]);
		} else {
			if (bound.nodesByID.count < 2) {
				MADQL069AddFailure(failures, @"composed query should bind multiple nodes");
			}
			NSString *before = MADQL069BoundFingerprint(bound);
			NSError *error = nil;
			MADQueryResult *result = MADQL069ExecuteBound(bound, urls1, nil, &error, nil);
			MADQL069CheckResult(@"composed-scale2", result, error,
								@"code:(String,0),item:(String,0),lineTotal:(Number,2),email:(String,0)",
								@"[K-1,Bolt,50.00,north@example.invalid][K-1,Nut,120.00,north@example.invalid][K-1,Washer,30.00,north@example.invalid]",
								3, failures);
			MADQL069CheckBoundUnchanged(@"composed-scale2", bound, before, failures);
			error = nil;
			result = MADQL069ExecuteBound(bound, urls2, nil, &error, nil);
			MADQL069CheckResult(@"composed-scale4", result, error,
								@"code:(String,0),item:(String,0),lineTotal:(Number,4),email:(String,0)",
								@"[K-1,Bolt,50.1250,north@example.invalid][K-1,Nut,120.0625,north@example.invalid][K-1,Washer,30.0000,north@example.invalid]",
								3, failures);
			MADQL069CheckBoundUnchanged(@"composed-scale4", bound, before, failures);
			error = nil;
			result = MADQL069ExecuteBound(bound, urls1, nil, &error, nil);
			MADQL069CheckResult(@"composed-scale2-again", result, error,
								@"code:(String,0),item:(String,0),lineTotal:(Number,2),email:(String,0)",
								@"[K-1,Bolt,50.00,north@example.invalid][K-1,Nut,120.00,north@example.invalid][K-1,Washer,30.00,north@example.invalid]",
								3, failures);
			MADQL069CheckBoundUnchanged(@"composed-scale2-again", bound, before, failures);
		}
	}
	return failures;
}

static NSArray<NSString *> *MADQL069RunConcurrentChecks(void) {
	[MADQLTestWorkspaceObserver install];
	NSMutableArray<NSString *> *failures = [NSMutableArray array];
	NSString *query = @"SELECT t.id AS id, t.amount AS amount, t.label AS label FROM t.T AS t ORDER BY t.id ASC;";
	const NSUInteger workerCount = 8;
	NSMutableArray<NSDictionary<NSString *, NSURL *> *> *urlsByWorker = [NSMutableArray arrayWithCapacity: workerCount];
	for (NSUInteger worker = 0; worker < workerCount; worker++) {
		[urlsByWorker addObject: MADQL069CreateWorkerFixture(worker)];
	}
	MADQLStatementParseResult *parsed = MADQLParseStatement(query);
	if (!parsed.succeeded) {
		MADQL069AddFailure(failures, [NSString stringWithFormat: @"concurrent parse failed: %@", parsed.diagnostics]);
		return failures;
	}
	MADQLBoundStatement *shared = [MADQLBinder bindStatement: parsed.statement
													bindings: MADQLBindingsForSources(urlsByWorker[0])
													 catalog: nil];
	if (!shared.succeeded) {
		MADQL069AddFailure(failures, [NSString stringWithFormat: @"concurrent bind failed: %@", shared.diagnostics]);
		return failures;
	}
	NSString *before = MADQL069BoundFingerprint(shared);
	const NSUInteger rounds = 8;
	dispatch_queue_t queue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
	for (NSUInteger round = 0; round < rounds; round++) {
		MADQL069Barrier *barrier = [[MADQL069Barrier alloc] initWithExpectedArrivals: workerCount - 1];
		NSMutableArray<MADQL069ConcurrentWorker *> *workers = [NSMutableArray arrayWithCapacity: workerCount];
		for (NSUInteger workerIndex = 0; workerIndex < workerCount; workerIndex++) {
			MADQL069ConcurrentWorker *worker = [[MADQL069ConcurrentWorker alloc] init];
			worker.boundStatement = shared;
			worker.urls = urlsByWorker[workerIndex];
			worker.workerIndex = workerIndex;
			if (workerIndex == workerCount - 2) {
				worker.mode = MADQL069WorkerModeRefusedConnection;
				worker.barrier = barrier;
			} else if (workerIndex == workerCount - 1) {
				worker.mode = MADQL069WorkerModeCancelled;
			} else {
				worker.mode = MADQL069WorkerModeSuccess;
				worker.barrier = barrier;
			}
			[workers addObject: worker];
		}
		dispatch_group_t group = dispatch_group_create();
		for (NSUInteger workerIndex = 0; workerIndex < workerCount; workerIndex++) {
			MADQL069ConcurrentWorker *worker = workers[workerIndex];
			dispatch_group_async(group, queue, ^{
				[worker run: nil];
			});
		}
		long waitResult = dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(45 * NSEC_PER_SEC)));
		if (waitResult != 0) {
			MADQL069AddFailure(failures, [NSString stringWithFormat: @"round %lu workers timed out",
										  (unsigned long)round]);
			break;
		}
		for (MADQL069ConcurrentWorker *worker in workers) {
			if (![worker isFinished]) {
				MADQL069AddFailure(failures, [NSString stringWithFormat: @"round %lu worker %lu reported before cleanup completion",
											  (unsigned long)round, (unsigned long)worker.workerIndex]);
			}
			if (![worker isSucceeded]) {
				MADQL069AddFailure(failures, [NSString stringWithFormat: @"round %lu: %@",
											  (unsigned long)round, [worker failureMessage] ?: @"unknown"]);
			}
		}
		if (failures.count > 0) break;
		MADQL069CheckBoundUnchanged([NSString stringWithFormat: @"concurrent-round-%lu", (unsigned long)round],
									shared, before, failures);
		if (failures.count > 0) break;
	}
	return failures;
}

#pragma mark - BUG-070 / BUG-072 checks

static void MADQL070RecordFailure(NSMutableArray<NSString *> *failures, NSString *message) {
	if (message != nil) [failures addObject: message];
}

static void MADQL070Check(BOOL condition, NSString *message, NSMutableArray<NSString *> *failures) {
	if (!condition) MADQL070RecordFailure(failures, message);
}

static void MADQL070CheckError(NSError *error, NSInteger code, NSString *diagnostic,
							   NSString *label, NSMutableArray<NSString *> *failures) {
	if (error == nil) {
		MADQL070RecordFailure(failures, [NSString stringWithFormat: @"%@: missing error", label]);
		return;
	}
	if (![error.domain isEqualToString: MADQLErrorDomain]) {
		MADQL070RecordFailure(failures, [NSString stringWithFormat: @"%@: domain=%@", label, error.domain]);
	}
	if (error.code != code) {
		MADQL070RecordFailure(failures, [NSString stringWithFormat: @"%@: code=%ld expected=%ld", label,
										  (long)error.code, (long)code]);
	}
	NSString *actualDiagnostic = error.userInfo[MADQLDiagnosticCodeErrorKey];
	if (![actualDiagnostic isEqualToString: diagnostic]) {
		MADQL070RecordFailure(failures, [NSString stringWithFormat: @"%@: diagnostic=%@ expected=%@", label,
										  actualDiagnostic ?: @"(none)", diagnostic]);
	}
}

static void MADQL070CheckNoWorkspaceLeak(NSSet<NSString *> *before, NSSet<NSString *> *after,
										 NSString *label, NSMutableArray<NSString *> *failures) {
	for (NSString *name in MADQLNewTemporaryEntryNames(before, after)) {
		if ([name hasPrefix: @"mad-run-"]) {
			MADQL070RecordFailure(failures, [NSString stringWithFormat: @"%@: leaked workspace %@", label, name]);
		}
	}
}

/// Runs one executor on a background thread and publishes its result, error
/// and workspace-cleanup observation under a condition before signaling
/// completion.
@interface MADQL070ExecutionWorker : NSObject {
	NSCondition *_condition;
	MADQueryResult *_result;
	NSError *_error;
	NSUInteger _workspacePathCount;
	BOOL _workspaceClean;
	BOOL _finished;
}
@property (nonatomic, strong) MADQLExecutor *executor;
- (void)run:(id)__unused unused;
- (BOOL)waitUntilFinishedWithTimeout:(NSTimeInterval)timeout;
- (MADQueryResult *)finishedResult;
- (NSError *)finishedError;
- (NSUInteger)workspacePathCount;
- (BOOL)workspaceClean;
@end

@implementation MADQL070ExecutionWorker

- (instancetype)init {
	if (self = [super init]) {
		_condition = [[NSCondition alloc] init];
	}
	return self;
}

- (void)run:(id)__unused unused {
	MADQueryResult *result = nil;
	NSError *error = nil;
	NSUInteger pathCount = 0;
	BOOL clean = YES;
	@autoreleasepool {
		NSUInteger mark = [MADQLTestWorkspaceObserver mark];
		result = [self.executor executeWithError: &error];
		NSArray<NSString *> *paths = [MADQLTestWorkspaceObserver createdPathsSinceMark: mark];
		pathCount = paths.count;
		clean = MADQLWorkspacePathsAllRemoved(paths, NULL);
#if !__has_feature(objc_arc)
		// Keep the results alive past the worker's autorelease pool in MRC.
		[result retain];
		[error retain];
#endif
	}
	[_condition lock];
	_result = result;
	_error = error;
	_workspacePathCount = pathCount;
	_workspaceClean = clean;
	_finished = YES;
	[_condition broadcast];
	[_condition unlock];
}

- (BOOL)waitUntilFinishedWithTimeout:(NSTimeInterval)timeout {
	[_condition lock];
	NSDate *limit = [NSDate dateWithTimeIntervalSinceNow: timeout];
	while (!_finished) {
		if (![_condition waitUntilDate: limit]) break;
	}
	BOOL finished = _finished;
	[_condition unlock];
	return finished;
}

- (MADQueryResult *)finishedResult {
	[_condition lock];
	MADQueryResult *result = _result;
#if !__has_feature(objc_arc)
	result = [[result retain] autorelease];
#endif
	[_condition unlock];
	return result;
}

- (NSError *)finishedError {
	[_condition lock];
	NSError *error = _error;
#if !__has_feature(objc_arc)
	error = [[error retain] autorelease];
#endif
	[_condition unlock];
	return error;
}

- (NSUInteger)workspacePathCount {
	[_condition lock];
	NSUInteger count = _workspacePathCount;
	[_condition unlock];
	return count;
}

- (BOOL)workspaceClean {
	[_condition lock];
	BOOL clean = _workspaceClean;
	[_condition unlock];
	return clean;
}

@end

static NSArray<NSString *> *MADQL070RunProbeCompletionChecks(void) {
	NSMutableArray<NSString *> *failures = [NSMutableArray array];
	MADQLExecutionOptions *options = [[MADQLExecutionOptions alloc] init];
	MADQLTestProbeCanceller *idle = [[MADQLTestProbeCanceller alloc] init];
	idle.options = options;
	MADQL070Check(!idle.completed, @"an unstarted probe canceller is not completed", failures);
	MADQL070Check(!idle.observedOperation, @"an unstarted probe canceller observed no operation", failures);
	MADQL070Check(idle.cancelRequestedAt == 0, @"an unstarted probe canceller has no cancellation timestamp", failures);
	MADQL070Check(![idle waitUntilCompletedWithTimeout: 0.1],
				  @"the bounded probe completion wait does not fabricate completion", failures);
	MADQL070Check(!idle.completed, @"the probe canceller remains incomplete after a bounded wait timeout", failures);
	MADQL070Check(!options.cancelled, @"an incomplete probe canceller did not cancel its options", failures);
	return failures;
}

static NSArray<NSString *> *MADQL070RunOptionsSynchronizationChecks(void) {
	[MADQLTestWorkspaceObserver install];
	NSMutableArray<NSString *> *failures = [NSMutableArray array];
	MADQLExecutionOptions *options = [[MADQLExecutionOptions alloc] init];
	MADQLExecutionOptions *other = [[MADQLExecutionOptions alloc] init];

	MADQL070Check(!options.cancelled, @"execution options start uncancelled", failures);
	MADQL070Check(!other.cancelled, @"an independent options instance starts uncancelled", failures);
	[options cancel];
	MADQL070Check(options.cancelled, @"cancel transitions the options instance to cancelled", failures);
	for (NSUInteger i = 0; i < 100; i++) [options cancel];
	MADQL070Check(options.cancelled, @"repeated cancellation stays cancelled", failures);
	MADQL070Check(!other.cancelled, @"cancelling one options instance leaves another uncancelled", failures);

	// Multiple independent readers and concurrent cancellation requesters all
	// meet at a start barrier so reads and writes genuinely overlap.
	const NSUInteger readerCount = 4;
	const NSUInteger cancellerCount = 4;
	MADQLExecutionOptions *waveOptions = [[MADQLExecutionOptions alloc] init];
	MADQLExecutionOptions *controlOptions = [[MADQLExecutionOptions alloc] init];
	MADQL070CancellationWave *wave = [[MADQL070CancellationWave alloc] initWithOptions: waveOptions
																		controlOptions: controlOptions
																		   readerCount: readerCount
																		cancellerCount: cancellerCount];
	for (NSUInteger i = 0; i < readerCount; i++) {
		[NSThread detachNewThreadSelector: @selector(runReader:) toTarget: wave withObject: nil];
	}
	for (NSUInteger i = 0; i < cancellerCount; i++) {
		[NSThread detachNewThreadSelector: @selector(runCanceller:) toTarget: wave withObject: nil];
	}
	if (![wave waitUntilReadyWithTimeout: 10.0]) {
		MADQL070RecordFailure(failures, @"cancellation wave threads did not reach the start barrier");
	}
	[wave releaseAll];
	if (![wave waitUntilFinishedWithTimeout: 15.0]) {
		MADQL070RecordFailure(failures, @"cancellation wave threads did not complete");
	}
	MADQL070Check([wave allReadersSawCancelled], @"every independent reader observed cancellation from another thread", failures);
	MADQL070Check([wave allReadersMonotonic], @"cancellation stayed monotonic and did not leak to the control options", failures);
	MADQL070Check(![wave anyReaderTimedOut], @"no cancellation reader timed out", failures);
	MADQL070Check([wave cancellationRequests] == cancellerCount * 100,
				  @"all concurrent cancellation requests were issued", failures);
	MADQL070Check(waveOptions.cancelled, @"the wave options instance is cancelled", failures);
	MADQL070Check(!controlOptions.cancelled, @"the control options instance stayed uncancelled", failures);

	// Observers that start after a cancellation request observe the cancelled
	// state without further action from the requester.
	MADQLExecutionOptions *presetOptions = [[MADQLExecutionOptions alloc] init];
	[presetOptions cancel];
	MADQL070CancellationWave *presetWave = [[MADQL070CancellationWave alloc] initWithOptions: presetOptions
																			  controlOptions: other
																				 readerCount: readerCount
																			  cancellerCount: 0];
	for (NSUInteger i = 0; i < readerCount; i++) {
		[NSThread detachNewThreadSelector: @selector(runReader:) toTarget: presetWave withObject: nil];
	}
	if (![presetWave waitUntilReadyWithTimeout: 10.0]) {
		MADQL070RecordFailure(failures, @"preset cancellation readers did not reach the start barrier");
	}
	[presetWave releaseAll];
	if (![presetWave waitUntilFinishedWithTimeout: 15.0]) {
		MADQL070RecordFailure(failures, @"preset cancellation readers did not complete");
	}
	MADQL070Check([presetWave allReadersSawCancelled],
				  @"every reader observed a cancellation requested before observation", failures);
	MADQL070Check([presetWave allReadersMonotonic], @"preset cancellation stayed monotonic and independent", failures);
	MADQL070Check(![presetWave anyReaderTimedOut], @"no preset cancellation reader timed out", failures);
	MADQL070Check(!other.cancelled, @"the independent control options instance stayed uncancelled", failures);

	// Cancel before execution: return the cancellation error before connecting
	// and leave no workspace behind.
	NSDictionary<NSString *, NSURL *> *urls = MADQLBigFixture(20, @"bug070-pre-cancel.sqlite3");
	MADQLExecutionOptions *preCancelOptions = [[MADQLExecutionOptions alloc] init];
	[preCancelOptions cancel];
	MADQLTestProvider *preCancelProvider = [[MADQLTestProvider alloc] init];
	preCancelProvider.urls = urls;
	NSSet<NSString *> *before = MADQLTemporaryEntryNames();
	NSError *preCancelError = nil;
	MADQueryResult *preCancelResult = MADQLExecuteProgramText(
		@"SELECT a.id AS id FROM big.Big AS a ORDER BY a.id ASC;",
		urls, preCancelProvider, preCancelOptions, &preCancelError);
	NSSet<NSString *> *after = MADQLTemporaryEntryNames();
	MADQL070Check(preCancelResult == nil, @"cancellation before execution returns no result", failures);
	MADQL070CheckError(preCancelError, MADQLErrorCancelled, @"E_CANCELLED", @"pre-execution cancellation", failures);
	MADQL070Check(preCancelProvider.connectionCalls == 0, @"a pre-cancelled execution does not connect to sources", failures);
	MADQL070CheckNoWorkspaceLeak(before, after, @"pre-execution cancellation", failures);
	return failures;
}

static NSArray<NSString *> *MADQL070RunConcurrentIsolationChecks(void) {
	[MADQLTestWorkspaceObserver install];
	NSMutableArray<NSString *> *failures = [NSMutableArray array];
	NSString *blockingQuery =
		@"SELECT COUNT(*) AS Total FROM "
		@"(SELECT id FROM big.Big) AS a "
		@"INNER JOIN (SELECT id FROM big.Big) AS b ON a.id <= b.id "
		@"INNER JOIN (SELECT id FROM big.Big) AS c ON b.id <= c.id;";
	NSDictionary<NSString *, NSURL *> *urlA = MADQLBigFixture(40, @"bug070-isolation-a.sqlite3");
	NSDictionary<NSString *, NSURL *> *urlB = MADQLBigFixture(25, @"bug070-isolation-b.sqlite3");
	MADQLStatementParseResult *parsed = MADQLParseStatement(blockingQuery);
	if (!parsed.succeeded) {
		MADQL070RecordFailure(failures, [NSString stringWithFormat: @"shared query parse failed: %@", parsed.diagnostics]);
		return failures;
	}
	MADQLBoundStatement *shared = [MADQLBinder bindStatement: parsed.statement
													bindings: MADQLBindingsForSources(urlA)
													 catalog: nil];
	if (!shared.succeeded) {
		MADQL070RecordFailure(failures, [NSString stringWithFormat: @"shared query bind failed: %@", shared.diagnostics]);
		return failures;
	}
	NSString *fingerprintBefore = MADQL069BoundFingerprint(shared);

	// Execution A is parked at its local statement readiness hook while
	// execution B, sharing the same immutable bound statement with independent
	// options and source fixture, runs to completion on the calling thread.
	MADQLExecutionOptions *cancelledOptions = [[MADQLExecutionOptions alloc] init];
	MADQLTestProvider *cancelledProvider = [[MADQLTestProvider alloc] init];
	cancelledProvider.urls = urlA;
	MADQLExecutor *cancelledExecutor = [[MADQLExecutor alloc] initWithBoundStatement: shared
																		   bindings: MADQLBindingsForSources(urlA)
																		   provider: cancelledProvider
																			options: cancelledOptions];
	MADQLTestOperationGate *activeGate = [[MADQLTestOperationGate alloc] init];
	[cancelledExecutor setTestingLocalSQLWillStepBlock: ^{
		[activeGate signalStarted];
		[activeGate waitUntilReleasedWithTimeout: 10.0];
	}];
	MADQL070ExecutionWorker *cancelledWorker = [[MADQL070ExecutionWorker alloc] init];
	cancelledWorker.executor = cancelledExecutor;
	[NSThread detachNewThreadSelector: @selector(run:) toTarget: cancelledWorker withObject: nil];
	MADQL070Check([activeGate waitUntilStartedWithTimeout: 10.0],
				  @"the background execution reached its local statement readiness gate", failures);

	MADQLExecutionOptions *independentOptions = [[MADQLExecutionOptions alloc] init];
	MADQLTestProvider *independentProvider = [[MADQLTestProvider alloc] init];
	independentProvider.urls = urlB;
	MADQLExecutor *independentExecutor = [[MADQLExecutor alloc] initWithBoundStatement: shared
																			 bindings: MADQLBindingsForSources(urlB)
																			 provider: independentProvider
																			  options: independentOptions];
	NSSet<NSString *> *before = MADQLTemporaryEntryNames();
	NSError *independentError = nil;
	MADQueryResult *independentResult = [independentExecutor executeWithError: &independentError];
	long long independentValue = -1;
	BOOL independentShape = (independentResult != nil && independentError == nil &&
							 independentResult.rowCount == 1 && independentResult.columns.count == 1);
	if (independentShape) independentValue = [independentResult.rows[0][0] longLongValue];
	NSSet<NSString *> *after = MADQLTemporaryEntryNames();
	MADQL070Check(independentResult != nil && independentError == nil,
				  [NSString stringWithFormat: @"the independent execution sharing the bound statement failed: %@",
				   independentError], failures);
	MADQL070Check(independentShape && independentValue == 2925,
				  [NSString stringWithFormat: @"the independent execution returned %lld instead of 2925",
				   independentValue], failures);
	MADQL070Check(!independentOptions.cancelled, @"the independent execution options remained uncancelled", failures);
	MADQL070CheckNoWorkspaceLeak(before, after, @"independent execution", failures);

	// Request cancellation from this thread while the background execution is
	// active, then let its local statement proceed and wait for completion.
	[cancelledOptions cancel];
	[activeGate releaseGate];
	MADQL070Check([cancelledWorker waitUntilFinishedWithTimeout: 15.0],
				  @"the cancelled background execution completed", failures);
	MADQueryResult *cancelledResult = [cancelledWorker finishedResult];
	NSError *cancelledError = [cancelledWorker finishedError];
	MADQL070Check(cancelledResult == nil, @"the actively cancelled execution returns no result", failures);
	MADQL070CheckError(cancelledError, MADQLErrorCancelled, @"E_CANCELLED", @"active cross-thread cancellation", failures);
	MADQL070Check([cancelledWorker workspacePathCount] > 0,
				  @"the cancelled execution created a workspace before cancellation", failures);
	MADQL070Check([cancelledWorker workspaceClean], @"the cancelled execution removed its workspace", failures);
	MADQL070Check(!independentOptions.cancelled,
				  @"cancelling one execution did not cancel the independent execution options", failures);
	MADQL070Check([MADQL069BoundFingerprint(shared) isEqualToString: fingerprintBefore],
				  @"the shared immutable bound statement was unchanged after independent success and cancellation", failures);

	// Cancellation near normal completion: the request arrives from another
	// thread through the final local statement readiness hook, and the
	// execution must report E_CANCELLED with no partial result or workspace.
	MADQLExecutionOptions *nearOptions = [[MADQLExecutionOptions alloc] init];
	MADQLTestProvider *nearProvider = [[MADQLTestProvider alloc] init];
	nearProvider.urls = urlA;
	MADQLExecutor *nearExecutor = [[MADQLExecutor alloc] initWithBoundStatement: shared
																	  bindings: MADQLBindingsForSources(urlA)
																	  provider: nearProvider
																	   options: nearOptions];
	MADQLTestOperationGate *nearGate = [[MADQLTestOperationGate alloc] init];
	MADQLTestCanceller *nearCanceller = [[MADQLTestCanceller alloc] init];
	nearCanceller.options = nearOptions;
	nearCanceller.gate = nearGate;
	[NSThread detachNewThreadSelector: @selector(run:) toTarget: nearCanceller withObject: nil];
	__block BOOL nearHookRan = NO;
	[nearExecutor setTestingLocalSQLWillStepBlock: ^{
		nearHookRan = YES;
		[nearGate signalStarted];
		[nearGate waitUntilReleasedWithTimeout: 10.0];
	}];
	before = MADQLTemporaryEntryNames();
	NSError *nearError = nil;
	MADQueryResult *nearResult = [nearExecutor executeWithError: &nearError];
	after = MADQLTemporaryEntryNames();
	MADQL070Check(nearHookRan, @"cancellation near completion reached the local statement readiness hook", failures);
	MADQL070Check(nearResult == nil, @"cancellation near completion returns no partial result", failures);
	MADQL070CheckError(nearError, MADQLErrorCancelled, @"E_CANCELLED", @"near-completion cancellation", failures);
	MADQL070CheckNoWorkspaceLeak(before, after, @"near-completion cancellation", failures);

	// Cancellation versus timeout precedence: when the deadline has expired
	// and cancellation is also requested, the failure stays E_CANCELLED.
	MADQLExecutionOptions *precedenceOptions = [[MADQLExecutionOptions alloc] init];
	precedenceOptions.timeout = 3600.0;
	MADQLTestProvider *precedenceProvider = [[MADQLTestProvider alloc] init];
	precedenceProvider.urls = urlA;
	MADQLExecutor *precedenceExecutor = [[MADQLExecutor alloc] initWithBoundStatement: shared
																			 bindings: MADQLBindingsForSources(urlA)
																			 provider: precedenceProvider
																			  options: precedenceOptions];
	__block BOOL precedenceHookRan = NO;
	[precedenceExecutor setTestingLocalSQLWillStepBlock: ^{
		precedenceHookRan = YES;
		[precedenceExecutor testingArmTimeoutWithDuration: -1.0];
		[precedenceOptions cancel];
	}];
	before = MADQLTemporaryEntryNames();
	NSError *precedenceError = nil;
	MADQueryResult *precedenceResult = [precedenceExecutor executeWithError: &precedenceError];
	after = MADQLTemporaryEntryNames();
	MADQL070Check(precedenceHookRan, @"the cancellation/timeout precedence case reached the local step", failures);
	MADQL070Check(precedenceResult == nil, @"combined cancellation and expired timeout returns no result", failures);
	MADQL070CheckError(precedenceError, MADQLErrorCancelled, @"E_CANCELLED",
					   @"cancellation precedence over an expired timeout", failures);
	MADQL070CheckNoWorkspaceLeak(before, after, @"cancellation/timeout precedence", failures);
	MADQL070Check([MADQL069BoundFingerprint(shared) isEqualToString: fingerprintBefore],
				  @"the shared immutable bound statement was unchanged after cancellation and cleanup", failures);
	return failures;
}

#pragma mark - Tests

@interface MADQLTests : XCTestCase
@end

@implementation MADQLTests

#pragma mark - Stage 3E.3B.5 (BUG-069)

- (void)testBug069SequentialHeterogeneousReuseAndImmutability {
	NSMutableArray<NSString *> *failures = [NSMutableArray array];
	[failures addObjectsFromArray: MADQL069RunSequentialChecks()];
	[failures addObjectsFromArray: MADQL069RunImmutabilityChecks()];
	XCTAssertEqual(failures.count, 0u, @"BUG-069 sequential/immutability failures: %@", failures);
}

- (void)testBug069CompoundAndComposedRuntimeResolution {
	NSMutableArray<NSString *> *failures = [NSMutableArray array];
	[failures addObjectsFromArray: MADQL069RunCompoundChecks()];
	XCTAssertEqual(failures.count, 0u, @"BUG-069 compound/composed failures: %@", failures);
}

- (void)testBug069ConcurrentSharedStatementIsolation {
	NSMutableArray<NSString *> *failures = [NSMutableArray array];
	[failures addObjectsFromArray: MADQL069RunConcurrentChecks()];
	XCTAssertEqual(failures.count, 0u, @"BUG-069 concurrent shared-statement failures: %@", failures);
}

#pragma mark - Stage 3E.3B.6 (BUG-070 / BUG-072)

- (void)testBug070CancellationOptionsSynchronization {
	NSMutableArray<NSString *> *failures = [NSMutableArray array];
	[failures addObjectsFromArray: MADQL070RunOptionsSynchronizationChecks()];
	XCTAssertEqual(failures.count, 0u, @"BUG-070 options synchronization failures: %@", failures);
}

- (void)testBug070ConcurrentCancellationIsolation {
	NSMutableArray<NSString *> *failures = [NSMutableArray array];
	[failures addObjectsFromArray: MADQL070RunConcurrentIsolationChecks()];
	XCTAssertEqual(failures.count, 0u, @"BUG-070 concurrent cancellation isolation failures: %@", failures);
}

- (void)testBug072ProbeCancellerSynchronizedCompletion {
	NSMutableArray<NSString *> *failures = [NSMutableArray array];
	[failures addObjectsFromArray: MADQL070RunProbeCompletionChecks()];
	XCTAssertEqual(failures.count, 0u, @"BUG-072 probe canceller synchronization failures: %@", failures);
}

#pragma mark Parser

- (void)testParserAcceptsCanonicalAbbreviatedAndPlainSelect {
	MADQLStatement *explicit = MADQLParseExpectSuccess(MADQLExplicitProgram());
	XCTAssertNotNil(explicit.rootQuery);
	XCTAssertEqual(explicit.parameters.count, 0u);
	MADQLSelectQuery *root = explicit.rootQuery;
	XCTAssertEqual(root.selectItems.count, 7u);
	XCTAssertEqual(root.fromRelation.kind, MADQLRelationKindJoin);
	XCTAssertEqual(root.fromRelation.joinType, MADQLJoinTypeLeft);
	XCTAssertEqual(root.fromRelation.left.kind, MADQLRelationKindDerived);
	XCTAssertEqual(root.fromRelation.right.kind, MADQLRelationKindDerived);
	XCTAssertEqualObjects(root.fromRelation.left.alias.text, @"x");
	XCTAssertEqualObjects(root.fromRelation.right.alias.text, @"y");
	XCTAssertEqual(root.fromRelation.left.query.fromRelation.joinType, MADQLJoinTypeInner);
	XCTAssertEqual(root.fromRelation.right.query.fromRelation.joinType, MADQLJoinTypeLeft);
	XCTAssertEqual(root.orderByKeys.count, 1u);
	XCTAssertEqual(root.orderByKeys[0].direction, MADQLOrderDirectionAscending);
	XCTAssertFalse(root.orderByKeys[0].nullsWasExplicit);

	MADQLStatement *abbreviated = MADQLParseExpectSuccess(MADQLAbbreviatedProgram());
	XCTAssertNotNil(abbreviated.rootQuery);
	XCTAssertEqual(abbreviated.rootQuery.selectItems.count, 7u);
	XCTAssertEqual(abbreviated.rootQuery.fromRelation.joinType, MADQLJoinTypeLeft);
	XCTAssertEqual(abbreviated.rootQuery.orderByKeys.count, 1u);
	XCTAssertEqual(abbreviated.rootQuery.orderByKeys[0].direction, MADQLOrderDirectionAscending);
	XCTAssertEqual(abbreviated.rootQuery.fromRelation.left.query.fromRelation.joinType, MADQLJoinTypeInner);

	MADQLStatement *plain = MADQLParseExpectSuccess(@"SELECT a.OrderCode FROM alpha.Orders AS a;");
	XCTAssertNotNil(plain.rootQuery);
	XCTAssertEqual(plain.rootQuery.selectItems.count, 1u);
	MADQLSelectItem *item = plain.rootQuery.selectItems[0];
	XCTAssertEqual(item.kind, MADQLSelectItemKindExpression);
	XCTAssertEqual(item.expression.kind, MADQLExpressionKindReference);
	XCTAssertEqual(item.expression.name.componentCount, 2u);
	XCTAssertEqualObjects(item.expression.name.components[0].text, @"a");
	XCTAssertEqualObjects(item.expression.name.components[1].text, @"OrderCode");
	XCTAssertNil(item.alias);
	XCTAssertEqual(plain.rootQuery.fromRelation.kind, MADQLRelationKindTable);
	XCTAssertEqual(plain.rootQuery.fromRelation.path.componentCount, 2u);
	XCTAssertEqualObjects(plain.rootQuery.fromRelation.path.components[0].text, @"alpha");
	XCTAssertEqualObjects(plain.rootQuery.fromRelation.path.components[1].text, @"Orders");
	XCTAssertTrue(plain.rootQuery.fromRelation.aliasWasExplicit);
	XCTAssertEqualObjects(plain.rootQuery.fromRelation.alias.text, @"a");

	MADQLStatement *unaliased = MADQLParseExpectSuccess(@"SELECT alpha.Orders.OrderCode FROM alpha.Orders;");
	XCTAssertNil(unaliased.rootQuery.fromRelation.alias);
	XCTAssertFalse(unaliased.rootQuery.fromRelation.aliasWasExplicit);
	XCTAssertEqual(unaliased.rootQuery.selectItems[0].expression.name.componentCount, 3u);
}

- (void)testParserAcceptsGrammarFeaturesAndBuildsAst {
	NSArray<NSString *> *accepted = @[
		@"SELECT * FROM sales.T",
		@"select s.* from sales.dbo.T s;",
		@"SELECT \"a.b\".\"日本\" FROM sales.\"Order\" AS \"a.b\"",
		@"SELECT h.a x FROM (s.h h JOIN s.b b ON h.a=b.a) LEFT JOIN w.c c ON c.a=h.a",
		@"SELECT db.t.x FROM db.t",
		@"SELECT a.x FROM (SELECT x FROM d.t) a WHERE a.x IS NOT NULL",
		@"SELECT COUNT(DISTINCT a) AS n FROM d.t HAVING COUNT(*) > 1",
		@"SELECT a FROM d.t WHERE NOT x BETWEEN 1 AND 3 OR y IN (2,3) AND z NOT LIKE 'a%'",
		@"SELECT CASE WHEN x=2 THEN 'don''t' ELSE 'ok' END AS label FROM d.t",
		@"/* a */ SELECT x FROM d.t -- foo\n ORDER BY x DESC NULLS FIRST;",
		@"SELECT s.x FROM a.b s FULL OUTER JOIN c.d w ON s.x=w.x AND s.y=w.y",
		@"PARAMETER a TEXT NULL; SELECT x FROM d.t WHERE :a IS NULL OR x = :a;",
		@"SELECT x FROM d.t WHERE x>=DATE '2026-12-13'",
		@"SELECT x FROM d.t REPORT GROUP BY x",
		@"SELECT x FROM d.t RIGHT JOIN w.r ON t.x=r.x",
		@"PARAMETER minimum DECIMAL(12, 2) NULL; WITH Detail AS (SELECT d.CustomerId, SUM(d.Amount) AS Total FROM sales.Line AS d GROUP BY d.CustomerId) SELECT d.CustomerId, d.Total FROM Detail AS d WHERE d.Total > :minimum ORDER BY d.Total DESC, d.CustomerId ASC;",
	];
	for (NSString *text in accepted) {
		MADQLStatementParseResult *result = MADQLParseStatement(text);
		XCTAssertTrue(result.succeeded, @"accepted text failed: %@ diagnostics: %@", text, result.diagnostics);
		XCTAssertNotNil(result.statement, @"%@", text);
		XCTAssertEqual(result.diagnostics.count, 0u, @"%@", result.diagnostics);
	}

	MADQLStatement *structured = MADQLParseExpectSuccess(
		@"PARAMETER minimum DECIMAL(12, 2) NULL; "
		@"WITH Detail AS (SELECT d.CustomerId, SUM(d.Amount) AS Total FROM sales.Line AS d GROUP BY d.CustomerId) "
		@"SELECT d.CustomerId, d.Total FROM Detail AS d WHERE d.Total > :minimum ORDER BY d.Total DESC NULLS FIRST;");
	XCTAssertEqual(structured.parameters.count, 1u);
	MADQLParameterDeclaration *parameter = structured.parameters[0];
	XCTAssertEqualObjects(parameter.name.text, @"minimum");
	XCTAssertFalse(parameter.name.quoted);
	XCTAssertEqual(parameter.typeKind, MADQLParameterTypeKindDecimal);
	XCTAssertEqual(parameter.precision, 12u);
	XCTAssertEqual(parameter.scale, 2u);
	XCTAssertTrue(parameter.nullable);
	XCTAssertEqual(structured.rootQuery.withDefinitions.count, 1u);
	XCTAssertEqualObjects(structured.rootQuery.withDefinitions[0].name.text, @"Detail");
	XCTAssertNotNil(structured.rootQuery.withDefinitions[0].query);
	MADQLSelectQuery *structuredRoot = structured.rootQuery;
	XCTAssertEqual(structuredRoot.orderByKeys.count, 1u);
	XCTAssertEqual(structuredRoot.orderByKeys[0].direction, MADQLOrderDirectionDescending);
	XCTAssertEqual(structuredRoot.orderByKeys[0].nullsPlacement, MADQLNullsPlacementFirst);
	XCTAssertTrue(structuredRoot.orderByKeys[0].nullsWasExplicit);
	XCTAssertEqual(structuredRoot.whereExpression.kind, MADQLExpressionKindComparison);
	XCTAssertEqual(structuredRoot.whereExpression.operation, MADQLExpressionOperatorGreaterThan);
	XCTAssertEqual(structuredRoot.whereExpression.right.kind, MADQLExpressionKindParameter);
	XCTAssertEqualObjects(structuredRoot.whereExpression.right.parameterName, @"minimum");

	MADQLStatement *expressions = MADQLParseExpectSuccess(
		@"SELECT COUNT(DISTINCT a.OrderCode) AS n, COUNT(*) AS row_count, SUM(a.Qty) AS total, "
		@"COALESCE(a.Qty, 0) AS q, CASE WHEN a.Qty > 1 THEN 'many' ELSE 'one' END AS label "
		@"FROM alpha.Lines AS a WHERE a.Item NOT LIKE 'x%' AND a.OrderId BETWEEN 1 AND 3 OR NOT a.Qty IS NULL "
		@"ORDER BY n DESC NULLS FIRST;");
	MADQLSelectQuery *exprRoot = expressions.rootQuery;
	XCTAssertEqual(exprRoot.selectItems.count, 5u);
	MADQLSelectItem *countDistinct = exprRoot.selectItems[0];
	XCTAssertEqual(countDistinct.expression.kind, MADQLExpressionKindAggregate);
	XCTAssertEqual(countDistinct.expression.aggregateKind, MADQLAggregateKindCount);
	XCTAssertTrue(countDistinct.expression.aggregateDistinct);
	XCTAssertFalse(countDistinct.expression.aggregateStar);
	XCTAssertEqualObjects(countDistinct.alias.text, @"n");
	XCTAssertTrue(countDistinct.aliasWasExplicitAS);
	MADQLSelectItem *countStar = exprRoot.selectItems[1];
	XCTAssertEqual(countStar.expression.kind, MADQLExpressionKindAggregate);
	XCTAssertEqual(countStar.expression.aggregateKind, MADQLAggregateKindCount);
	XCTAssertTrue(countStar.expression.aggregateStar);
	MADQLSelectItem *sum = exprRoot.selectItems[2];
	XCTAssertEqual(sum.expression.aggregateKind, MADQLAggregateKindSum);
	MADQLSelectItem *coalesce = exprRoot.selectItems[3];
	XCTAssertEqual(coalesce.expression.kind, MADQLExpressionKindCoalesce);
	XCTAssertEqual(coalesce.expression.arguments.count, 2u);
	MADQLSelectItem *caseItem = exprRoot.selectItems[4];
	XCTAssertEqual(caseItem.expression.kind, MADQLExpressionKindCase);
	XCTAssertNotNil(caseItem.expression.elseExpression);
	XCTAssertEqual(caseItem.expression.arguments.count, 2u);
	MADQLExpression *where = exprRoot.whereExpression;
	XCTAssertEqual(where.kind, MADQLExpressionKindLogical);
	XCTAssertEqual(where.operation, MADQLExpressionOperatorOr);
	XCTAssertEqual(where.left.kind, MADQLExpressionKindLogical);
	XCTAssertEqual(where.left.operation, MADQLExpressionOperatorAnd);
	XCTAssertEqual(where.left.left.kind, MADQLExpressionKindLike);
	XCTAssertEqual(where.left.left.operation, MADQLExpressionOperatorNotLike);
	XCTAssertEqual(where.left.right.kind, MADQLExpressionKindBetween);
	XCTAssertEqual(where.left.right.operation, MADQLExpressionOperatorBetween);
	XCTAssertEqual(where.right.kind, MADQLExpressionKindNot);
	XCTAssertEqual(where.right.operand.kind, MADQLExpressionKindIsNull);
	XCTAssertEqual(exprRoot.orderByKeys[0].direction, MADQLOrderDirectionDescending);
	XCTAssertEqual(exprRoot.orderByKeys[0].nullsPlacement, MADQLNullsPlacementFirst);
	XCTAssertTrue(exprRoot.orderByKeys[0].nullsWasExplicit);
}

- (void)testParserRejectsVersionsAndMalformedInput {
	MADQLStatementParseResult *v1 = MADQLParseStatement(@"MADQL 1; SELECT a.OrderCode FROM alpha.Orders AS a;");
	XCTAssertFalse(v1.succeeded);
	XCTAssertNil(v1.statement);
	XCTAssertTrue(MADQLHasDiagnostic(v1.diagnostics, (@[@"E_VERSION"]), @"unsupported_version"), @"%@", v1.diagnostics);

	MADQLStatementParseResult *v2 = MADQLParseStatement(@"MADQL 2; SELECT a.OrderCode FROM alpha.Orders AS a;");
	XCTAssertFalse(v2.succeeded);
	XCTAssertNil(v2.statement);
	XCTAssertTrue(MADQLHasDiagnostic(v2.diagnostics, (@[@"E_VERSION"]), @"unsupported_version"), @"%@", v2.diagnostics);

	NSArray<NSString *> *syntaxCases = @[
		@"",
		@"   \n\t",
		@"SELECT a.OrderCode;",
		@"SELECT a.OrderCode FROM;",
		@"SELECT a.OrderCode FROM alpha.Orders AS a; SELECT a.AccountId FROM alpha.Orders AS a;",
		@"SELECT a.OrderCode FROM alpha.Orders AS a WHERE a.AccountId = 1 = 2;",
		@"SELECT x.OrderCode FROM (SELECT a.OrderCode FROM alpha.Orders AS a);",
		@"SELECT a.OrderCode FROM alpha.Orders AS a, beta.Accounts AS b;",
		@"SELECT a.OrderCode FROM alpha.Orders AS a /* unclosed comment",
		@"SELECT a.OrderCode FROM alpha.Orders AS a WHERE a.OrderCode = 'unclosed;",
		@"SELECT f(a.OrderCode) AS x FROM alpha.Orders AS a;",
		@"DROP TABLE alpha.Orders;",
	];
	for (NSString *text in syntaxCases) {
		MADQLStatementParseResult *result = MADQLParseStatement(text);
		XCTAssertFalse(result.succeeded, @"should reject: %@", text);
		XCTAssertNil(result.statement, @"%@", text);
		XCTAssertGreaterThan(result.diagnostics.count, 0u, @"%@", text);
		XCTAssertEqualObjects(result.diagnostics.firstObject.code, @"E_SYNTAX", @"%@: %@", text, result.diagnostics);
	}

	MADQLStatementParseResult *limit = MADQLParseStatement(
		@"SELECT a.OrderCode FROM alpha.Orders AS a LIMIT 5;");
	XCTAssertFalse(limit.succeeded);
	XCTAssertNil(limit.statement);
	XCTAssertTrue([(@[@"E_SYNTAX", @"E_UNSUPPORTED"]) containsObject: limit.diagnostics.firstObject.code],
				  @"LIMIT diagnostic: %@", limit.diagnostics);

	MADQLStatementParseResult *bom = MADQLParseStatement(@"\uFEFFSELECT a.OrderCode FROM alpha.Orders AS a;");
	XCTAssertFalse(bom.succeeded);
	XCTAssertNil(bom.statement);
	XCTAssertEqualObjects(bom.diagnostics.firstObject.code, @"E_SYNTAX", @"BOM diagnostic: %@", bom.diagnostics);

	unichar nulCharacter = 0;
	NSString *nulText = [@"SELECT a.OrderCode FROM alpha.Orders AS a;"
						 stringByAppendingString: [NSString stringWithCharacters: &nulCharacter length: 1]];
	MADQLStatementParseResult *nul = MADQLParseStatement(nulText);
	XCTAssertFalse(nul.succeeded);
	XCTAssertNil(nul.statement);
	XCTAssertEqualObjects(nul.diagnostics.firstObject.code, @"E_SYNTAX", @"NUL diagnostic: %@", nul.diagnostics);
}

- (void)testParserTokenLocationsAndDiagnosticSpansAreUtf8Bytes {
	NSString *text = @"SELECT \"日本\".x AS y FROM alpha.Orders AS a WHERE a.OrderCode = 'café';";
	NSArray<MADQLDiagnostic *> *tokenDiagnostics = nil;
	NSArray<MADQLSyntaxToken *> *tokens = MADQLTokenizeStatement(text, &tokenDiagnostics);
	XCTAssertTrue(tokenDiagnostics == nil || tokenDiagnostics.count == 0u, @"%@", tokenDiagnostics);
	XCTAssertGreaterThan(tokens.count, 0u);
	MADQLSyntaxToken *multibyteIdentifier = nil;
	MADQLSyntaxToken *multibyteString = nil;
	for (MADQLSyntaxToken *token in tokens) {
		if (token.kind == MADQLSyntaxTokenKindIdentifier && [token.text isEqualToString: @"日本"]) multibyteIdentifier = token;
		if (token.kind == MADQLSyntaxTokenKindString && [token.text isEqualToString: @"café"]) multibyteString = token;
	}
	XCTAssertNotNil(multibyteIdentifier);
	XCTAssertNotNil(multibyteString);
	NSRange identRange = [text rangeOfString: @"\"日本\""];
	XCTAssertNotEqual(identRange.location, NSNotFound);
	NSUInteger identStart = MADQLUTF8Offset(text, identRange.location);
	NSUInteger identEnd = identStart + [@"\"日本\"" lengthOfBytesUsingEncoding: NSUTF8StringEncoding];
	XCTAssertEqual(multibyteIdentifier.startByte, identStart);
	XCTAssertEqual(multibyteIdentifier.endByte, identEnd);
	XCTAssertTrue(multibyteIdentifier.quoted);
	XCTAssertEqual(multibyteIdentifier.line, 1u);
	XCTAssertEqual(multibyteIdentifier.column, 8u);
	NSRange stringRange = [text rangeOfString: @"'café'"];
	XCTAssertNotEqual(stringRange.location, NSNotFound);
	NSUInteger stringStart = MADQLUTF8Offset(text, stringRange.location);
	NSUInteger stringEnd = stringStart + [@"'café'" lengthOfBytesUsingEncoding: NSUTF8StringEncoding];
	XCTAssertEqual(multibyteString.startByte, stringStart);
	XCTAssertEqual(multibyteString.endByte, stringEnd);
	XCTAssertTrue(multibyteString.quoted);
	XCTAssertGreaterThan(stringStart, stringRange.location);

	MADQLSyntaxToken *first = tokens.firstObject;
	XCTAssertEqual(first.kind, MADQLSyntaxTokenKindKeyword);
	XCTAssertEqualObjects(first.keyword, @"SELECT");
	XCTAssertEqual(first.startByte, 0u);
	XCTAssertEqual(first.endByte, 6u);
	XCTAssertEqual(first.line, 1u);
	XCTAssertEqual(first.column, 1u);

	NSString *bad = @"SELECT o.OrderCode FROM alpha.Orders AS o WHERE o.OrderCode = 'café日本' AND f(o.OrderCode);";
	MADQLStatementParseResult *parsed = MADQLParseStatement(bad);
	XCTAssertFalse(parsed.succeeded);
	MADQLDiagnostic *diagnostic = parsed.diagnostics.firstObject;
	XCTAssertEqualObjects(diagnostic.code, @"E_SYNTAX");
	XCTAssertNotNil(diagnostic.span);
	NSRange fRange = [bad rangeOfString: @"f("];
	XCTAssertNotEqual(fRange.location, NSNotFound);
	NSUInteger fByte = MADQLUTF8Offset(bad, fRange.location);
	NSUInteger parenByte = fByte + 1;
	XCTAssertTrue(diagnostic.span.startByte == fByte || diagnostic.span.startByte == parenByte,
				  @"span start %lu expected %lu or %lu", (unsigned long)diagnostic.span.startByte,
				  (unsigned long)fByte, (unsigned long)parenByte);
	XCTAssertGreaterThan(diagnostic.span.endByte, diagnostic.span.startByte);
	NSString *slice = MADQLUTF8Slice(bad, diagnostic.span);
	XCTAssertTrue([slice isEqualToString: @"f"] || [slice isEqualToString: @"("] ||
				  [slice isEqualToString: @"f("] || [slice isEqualToString: @"f(o.OrderCode)"],
				  @"unexpected diagnostic slice: %@", slice);
}

- (void)testParserQuotedIdentifiersCommentsAndAliasFlags {
	MADQLStatement *statement = MADQLParseExpectSuccess(
		@"SELECT q.\"total.amount\" AS \"select\", q.\"select\" plain -- line comment\n"
		@"FROM alpha.\"Order.Table\" AS q /* block comment */\n"
		@"WHERE q.\"select\" <> 'it''s';");
	MADQLSelectQuery *query = statement.rootQuery;
	XCTAssertEqual(query.selectItems.count, 2u);
	MADQLSelectItem *first = query.selectItems[0];
	XCTAssertEqual(first.expression.kind, MADQLExpressionKindReference);
	XCTAssertEqual(first.expression.name.componentCount, 2u);
	XCTAssertEqualObjects(first.expression.name.components[0].text, @"q");
	XCTAssertFalse(first.expression.name.components[0].quoted);
	XCTAssertEqualObjects(first.expression.name.components[1].text, @"total.amount");
	XCTAssertTrue(first.expression.name.components[1].quoted);
	XCTAssertEqualObjects(first.alias.text, @"select");
	XCTAssertTrue(first.alias.quoted);
	XCTAssertTrue(first.aliasWasExplicitAS);
	MADQLSelectItem *second = query.selectItems[1];
	XCTAssertEqualObjects(second.expression.name.components[1].text, @"select");
	XCTAssertTrue(second.expression.name.components[1].quoted);
	XCTAssertEqualObjects(second.alias.text, @"plain");
	XCTAssertFalse(second.alias.quoted);
	XCTAssertFalse(second.aliasWasExplicitAS);
	MADQLRelation *relation = query.fromRelation;
	XCTAssertEqual(relation.kind, MADQLRelationKindTable);
	XCTAssertEqual(relation.path.componentCount, 2u);
	XCTAssertEqualObjects(relation.path.components[0].text, @"alpha");
	XCTAssertEqualObjects(relation.path.components[1].text, @"Order.Table");
	XCTAssertTrue(relation.path.components[1].quoted);
	XCTAssertEqualObjects(relation.alias.text, @"q");
	XCTAssertTrue(relation.aliasWasExplicit);
	MADQLExpression *where = query.whereExpression;
	XCTAssertEqual(where.kind, MADQLExpressionKindComparison);
	XCTAssertEqual(where.operation, MADQLExpressionOperatorNotEqual);
	XCTAssertEqualObjects(where.left.name.components[1].text, @"select");
	XCTAssertTrue(where.left.name.components[1].quoted);
	XCTAssertEqual(where.right.kind, MADQLExpressionKindLiteral);
	XCTAssertEqual(where.right.literalKind, MADQLLiteralKindString);
	XCTAssertEqualObjects(where.right.literalText, @"it's");

	MADQLStatement *doubled = MADQLParseExpectSuccess(@"SELECT \"a\"\"b\" FROM d.\"t\"\"u\"");
	XCTAssertEqualObjects(doubled.rootQuery.selectItems[0].expression.name.components[0].text, @"a\"b");
	XCTAssertTrue(doubled.rootQuery.selectItems[0].expression.name.components[0].quoted);
	XCTAssertEqualObjects(doubled.rootQuery.fromRelation.path.components[1].text, @"t\"u");
	XCTAssertTrue(doubled.rootQuery.fromRelation.path.components[1].quoted);
}

- (void)testIdentifierHelpersAndReservedKeywords {
	XCTAssertTrue(MADQLIsReservedKeyword(@"SELECT"));
	XCTAssertTrue(MADQLIsReservedKeyword(@"select"));
	XCTAssertTrue(MADQLIsReservedKeyword(@"ORDER"));
	XCTAssertTrue(MADQLIsReservedKeyword(@"NULL"));
	XCTAssertTrue(MADQLIsReservedKeyword(@"DATE"));
	XCTAssertFalse(MADQLIsReservedKeyword(@"OrderCode"));
	XCTAssertTrue(MADQLIsReservedKeyword(@"Order"));
	XCTAssertEqualObjects(MADQLCanonicalIdentifier(@"OrderCode", NO), @"OrderCode");
	XCTAssertEqualObjects(MADQLCanonicalIdentifier(@"orderCode", NO), @"orderCode");
	XCTAssertEqualObjects(MADQLCanonicalIdentifier(@"select", NO), @"\"select\"");
	XCTAssertEqualObjects(MADQLCanonicalIdentifier(@"a.b", NO), @"\"a.b\"");
	XCTAssertEqualObjects(MADQLCanonicalIdentifier(@"OrderCode", YES), @"\"OrderCode\"");
	XCTAssertEqualObjects(MADQLCanonicalIdentifier(@"a\"b", YES), @"\"a\"\"b\"");
	XCTAssertEqualObjects(MADQLCanonicalIdentifier(@"1bad", NO), @"\"1bad\"");
	XCTAssertEqualObjects(MADQLCanonicalIdentifier(@"a b", NO), @"\"a b\"");
	XCTAssertTrue(MADQLASCIIIdentifierEqual(@"OrderCode", @"ORDERCODE"));
	XCTAssertTrue(MADQLASCIIIdentifierEqual(@"alpha_1", @"ALPHA_1"));
	XCTAssertFalse(MADQLASCIIIdentifierEqual(@"Order", @"Orders"));
	XCTAssertFalse(MADQLASCIIIdentifierEqual(@"Café", @"CAFÉ"));
	XCTAssertFalse(MADQLASCIIIdentifierEqual(@"ß", @"SS"));
	XCTAssertTrue(MADQLASCIIIdentifierEqual(@"日本", @"日本"));
}

- (void)testCanonicalPrinterIsStableAndUnifiesShorthand {
	MADQLStatement *explicit = MADQLParseExpectSuccess(MADQLExplicitProgram());
	NSString *canonical = MADQLCanonicalTextForStatement(explicit);
	XCTAssertNotNil(canonical);
	XCTAssertTrue([canonical rangeOfString: @" AS "].location != NSNotFound, @"%@", canonical);
	XCTAssertTrue([canonical rangeOfString: @"INNER JOIN"].location != NSNotFound, @"%@", canonical);
	XCTAssertTrue([canonical rangeOfString: @"LEFT OUTER JOIN"].location != NSNotFound, @"%@", canonical);
	XCTAssertTrue([canonical rangeOfString: @"ORDER BY"].location != NSNotFound, @"%@", canonical);
	XCTAssertTrue([canonical rangeOfString: @" ASC;"].location != NSNotFound, @"%@", canonical);
	NSString *canonicalTrimmed = [canonical stringByTrimmingCharactersInSet: [NSCharacterSet whitespaceAndNewlineCharacterSet]];
	XCTAssertTrue([canonicalTrimmed hasSuffix: @";"], @"%@", canonical);
	NSUInteger semicolons = 0;
	for (NSUInteger index = 0; index < canonical.length; index++) {
		if ([canonical characterAtIndex: index] == ';') semicolons++;
	}
	XCTAssertEqual(semicolons, 1u, @"%@", canonical);

	MADQLStatement *reparsed = MADQLParseExpectSuccess(canonical);
	NSString *reprinted = MADQLCanonicalTextForStatement(reparsed);
	XCTAssertEqualObjects(reprinted, canonical);

	MADQLStatement *abbreviated = MADQLParseExpectSuccess(MADQLAbbreviatedProgram());
	NSString *abbreviatedCanonical = MADQLCanonicalTextForStatement(abbreviated);
	XCTAssertEqualObjects(abbreviatedCanonical, canonical);

	MADQLBoundStatement *bound = MADQLBindExpectSuccess(MADQLExplicitProgram(), MADQLDummyBindings(), nil);
	XCTAssertEqualObjects(MADQLCanonicalTextForBoundStatement(bound), canonical);
	MADQLBoundStatement *abbreviatedBound = MADQLBindExpectSuccess(MADQLAbbreviatedProgram(), MADQLDummyBindings(), nil);
	XCTAssertEqualObjects(MADQLCanonicalTextForBoundStatement(abbreviatedBound), canonical);
}

- (void)testCanonicalUnaliasedSourceQualifiedReferencesBind {
	NSString *text = @"SELECT alpha.Orders.OrderCode FROM alpha.Orders "
		@"ORDER BY alpha.Orders.OrderCode ASC;";
	MADQLStatement *statement = MADQLParseExpectSuccess(text);
	NSString *canonical = MADQLCanonicalTextForStatement(statement);
	XCTAssertNotNil(canonical);
	XCTAssertFalse([canonical containsString: @"Orders AS Orders"], @"%@", canonical);
	MADQLStatement *reparsed = MADQLParseExpectSuccess(canonical);
	XCTAssertEqualObjects(MADQLCanonicalTextForStatement(reparsed), canonical);
	MADQLBoundStatement *bound = MADQLBindExpectSuccess(canonical, MADQLDummyBindings(), nil);
	XCTAssertEqualObjects(MADQLCanonicalTextForBoundStatement(bound), canonical);
}

#pragma mark Binder

- (void)testBinderTwoSourceFixtureAndDependencyOrder {
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLDummyBindings();
	MADQLStatement *statement = MADQLParseExpectSuccess(MADQLExplicitProgram());
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: statement bindings: bindings catalog: nil];
	XCTAssertTrue(bound.succeeded, @"%@", bound.diagnostics);
	XCTAssertFalse(bound.catalogChecked);
	XCTAssertNotNil(bound.rootNodeID);
	XCTAssertEqual(bound.nodesByID.count, 3u);
	XCTAssertEqual(bound.orderedNodes.count, 3u);
	MADQLBoundNode *root = bound.nodesByID[bound.rootNodeID];
	XCTAssertNotNil(root);
	XCTAssertTrue(root.isRoot);
	XCTAssertTrue(root.reachable);
	XCTAssertEqualObjects(root.name, @"root");
	XCTAssertEqualObjects(bound.orderedNodes.lastObject.nodeID, bound.rootNodeID);
	XCTAssertEqual(root.dependencies.count, 2u);
	XCTAssertEqual(root.inputs.count, 2u);
	XCTAssertEqualObjects(root.inputs[0].alias, @"x");
	XCTAssertEqualObjects(root.inputs[1].alias, @"y");
	XCTAssertTrue(root.inputs[0].isDerived);
	XCTAssertTrue(root.inputs[1].isDerived);
	XCTAssertTrue(root.inputs[0].explicitAlias);
	XCTAssertTrue(root.inputs[1].explicitAlias);
	XCTAssertNotNil(root.inputs[0].upstreamNodeID);
	XCTAssertNotNil(root.inputs[1].upstreamNodeID);
	NSMutableSet<NSString *> *rootDeps = [NSMutableSet setWithArray: root.dependencies];
	XCTAssertEqualObjects(rootDeps, ([NSSet setWithObjects: root.inputs[0].upstreamNodeID, root.inputs[1].upstreamNodeID, nil]));

	NSMutableSet<NSString *> *childNames = [NSMutableSet set];
	NSMutableSet<NSString *> *childSources = [NSMutableSet set];
	for (NSUInteger index = 0; index < 2; index++) {
		MADQLBoundNode *child = bound.orderedNodes[index];
		XCTAssertFalse(child.isRoot);
		XCTAssertTrue(child.reachable);
		XCTAssertEqual(child.kind, MADQLBoundNodeKindSourceLocal);
		XCTAssertNotNil(child.nodeID);
		XCTAssertGreaterThan(child.nodeID.length, 0u);
		XCTAssertNotNil(child.sourceName);
		[childNames addObject: child.name];
		[childSources addObject: child.sourceName];
		XCTAssertEqual(child.dependencies.count, 0u);
		if ([child.name isEqualToString: @"x"]) {
			XCTAssertEqual(child.outputs.count, 6u);
		} else {
			XCTAssertEqual(child.outputs.count, 3u);
		}
	}
	XCTAssertEqualObjects(childNames, ([NSSet setWithObjects: @"x", @"y", nil]));
	XCTAssertEqualObjects(childSources, ([NSSet setWithObjects: @"alpha", @"beta", nil]));

	NSArray<NSString *> *expectedKeys = @[ @"OrderCode", @"OrderDay", @"Item", @"Qty", @"LineTotal", @"Email", @"Body" ];
	MADQLBoundNode *rootNode = bound.orderedNodes.lastObject;
	NSMutableArray<NSString *> *outputKeys = [NSMutableArray array];
	for (MADQLBoundOutput *output in rootNode.outputs) {
		[outputKeys addObject: output.key];
		XCTAssertNotNil(output.identifier);
	}
	XCTAssertEqualObjects(outputKeys, expectedKeys);
	XCTAssertEqual(rootNode.outputs.count, 7u);
	for (MADQLBoundOutput *output in rootNode.outputs) {
		XCTAssertNotNil(output.identifier);
		XCTAssertNotNil(output.expression);
		XCTAssertGreaterThan(output.key.length, 0u);
	}
	NSUInteger totalOutputs = 0;
	NSMutableSet<NSString *> *identifiers = [NSMutableSet set];
	for (MADQLBoundNode *node in bound.orderedNodes) {
		NSArray<MADQueryColumn *> *columns = bound.columnsByNodeID[node.nodeID];
		XCTAssertNotNil(columns);
		NSMutableArray<NSString *> *columnKeys = [NSMutableArray array];
		for (MADQueryColumn *column in columns) [columnKeys addObject: column.key];
		NSMutableArray<NSString *> *nodeKeys = [NSMutableArray array];
		for (MADQLBoundOutput *output in node.outputs) {
			[nodeKeys addObject: output.key];
			totalOutputs++;
			XCTAssertNotNil(output.identifier);
			[identifiers addObject: output.identifier];
		}
		XCTAssertEqualObjects(columnKeys, nodeKeys);
	}
	XCTAssertEqual(identifiers.count, totalOutputs);

	MADQLStatement *statementAgain = MADQLParseExpectSuccess(MADQLExplicitProgram());
	MADQLBoundStatement *boundAgain = [MADQLBinder bindStatement: statementAgain bindings: bindings catalog: nil];
	XCTAssertTrue(boundAgain.succeeded);
	NSMutableArray<NSString *> *ids = [NSMutableArray array];
	NSMutableArray<NSString *> *idsAgain = [NSMutableArray array];
	for (NSUInteger index = 0; index < bound.orderedNodes.count; index++) {
		[ids addObject: bound.orderedNodes[index].nodeID];
		[idsAgain addObject: boundAgain.orderedNodes[index].nodeID];
	}
	XCTAssertEqualObjects(ids, idsAgain);
	MADQLBoundNode *rootAgain = boundAgain.orderedNodes.lastObject;
	for (NSUInteger index = 0; index < rootNode.outputs.count; index++) {
		XCTAssertEqualObjects(rootNode.outputs[index].identifier, rootAgain.outputs[index].identifier);
		XCTAssertEqualObjects(rootNode.outputs[index].key, rootAgain.outputs[index].key);
	}
}

- (void)testBinderOutputIdentityStableAcrossAliasRename {
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLDummyBindings();
	MADQLBoundStatement *first = MADQLBindExpectSuccess(
		@"SELECT o.OrderCode AS code, o.AccountId AS acct FROM alpha.Orders AS o ORDER BY acct ASC;",
		bindings, nil);
	MADQLBoundStatement *second = MADQLBindExpectSuccess(
		@"SELECT ord.OrderCode AS code, ord.AccountId AS acct FROM alpha.Orders AS ord ORDER BY acct ASC;",
		bindings, nil);
	XCTAssertEqualObjects(first.rootNodeID, second.rootNodeID);
	MADQLBoundNode *firstRoot = first.nodesByID[first.rootNodeID];
	MADQLBoundNode *secondRoot = second.nodesByID[second.rootNodeID];
	XCTAssertEqual(firstRoot.outputs.count, secondRoot.outputs.count);
	NSMutableArray<NSString *> *firstKeys = [NSMutableArray array];
	NSMutableArray<NSString *> *secondKeys = [NSMutableArray array];
	for (NSUInteger index = 0; index < firstRoot.outputs.count; index++) {
		MADQLBoundOutput *left = firstRoot.outputs[index];
		MADQLBoundOutput *right = secondRoot.outputs[index];
		XCTAssertEqualObjects(left.identifier, right.identifier);
		XCTAssertEqualObjects(left.key, right.key);
		[firstKeys addObject: left.key];
		[secondKeys addObject: right.key];
	}
	XCTAssertEqualObjects(firstKeys, (@[ @"code", @"acct" ]));
	XCTAssertEqualObjects(secondKeys, (@[ @"code", @"acct" ]));
}

- (void)testBinderScopeIsolationAndAliasDiagnostics {
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLDummyBindings();
	MADQLBoundStatement *siblings = MADQLBindExpectSuccess(
		@"SELECT s.OrderCode, s.AccountId, w.Email "
		@"FROM (SELECT r.OrderCode, r.AccountId FROM alpha.Orders AS r) AS s "
		@"LEFT OUTER JOIN (SELECT r.AccountId, r.Email FROM beta.Accounts AS r) AS w "
		@"    ON s.AccountId = w.AccountId ORDER BY s.OrderCode ASC;",
		bindings, nil);
	XCTAssertEqual(siblings.orderedNodes.count, 3u);
	MADQLBoundNode *siblingsRoot = siblings.orderedNodes.lastObject;
	XCTAssertTrue(siblingsRoot.isRoot);
	NSMutableSet<NSString *> *childNames = [NSMutableSet set];
	for (NSUInteger index = 0; index < 2; index++) [childNames addObject: siblings.orderedNodes[index].name];
	XCTAssertEqualObjects(childNames, ([NSSet setWithObjects: @"s", @"w", nil]));

	MADQLBoundStatement *duplicateAlias = MADQLBindExpectFailure(
		@"SELECT a.OrderCode FROM alpha.Orders AS a INNER JOIN alpha.Lines AS a ON a.OrderId = a.OrderId;",
		bindings, nil);
	XCTAssertTrue(MADQLHasDiagnostic(duplicateAlias.diagnostics, (@[ @"E_DUPLICATE" ]), nil), @"%@", duplicateAlias.diagnostics);

	MADQLBoundStatement *unknownAlias = MADQLBindExpectFailure(
		@"SELECT q.OrderCode FROM alpha.Orders AS a;", bindings, nil);
	XCTAssertTrue(MADQLHasDiagnostic(unknownAlias.diagnostics, (@[ @"E_FIELD", @"E_REFERENCE" ]), nil),
				  @"%@", unknownAlias.diagnostics);

	MADQLBoundStatement *ambiguous = MADQLBindExpectFailure(
		@"SELECT OrderId FROM alpha.Orders AS o INNER JOIN alpha.Lines AS l ON o.OrderId = l.OrderId;",
		bindings, nil);
	XCTAssertTrue(MADQLHasDiagnostic(ambiguous.diagnostics, (@[ @"E_FIELD" ]), @"ambiguous_field"),
				  @"%@", ambiguous.diagnostics);
}

- (void)testBinderRejectsHiddenFieldsOuterReferencesAndDuplicateOutputs {
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLDummyBindings();
	MADQLBoundStatement *hidden = MADQLBindExpectFailure(
		@"SELECT s.OrderCode, w.Email "
		@"FROM (SELECT o.OrderCode FROM alpha.Orders AS o) AS s "
		@"LEFT OUTER JOIN (SELECT a.Email FROM beta.Accounts AS a) AS w "
		@"    ON s.AccountId = w.AccountId;",
		bindings, nil);
	XCTAssertTrue(MADQLHasDiagnostic(hidden.diagnostics, (@[ @"E_FIELD" ]), @"not_projected"),
				  @"%@", hidden.diagnostics);

	MADQLBoundStatement *unknownChildOutput = MADQLBindExpectFailure(
		@"SELECT s.Missing FROM (SELECT o.OrderCode, o.AccountId FROM alpha.Orders AS o) AS s;",
		bindings, nil);
	XCTAssertTrue(MADQLHasDiagnostic(unknownChildOutput.diagnostics, (@[ @"E_FIELD" ]), @"not_projected"),
				  @"%@", unknownChildOutput.diagnostics);

	MADQLBoundStatement *outerReference = MADQLBindExpectFailure(
		@"SELECT s.OrderCode FROM (SELECT a.OrderCode FROM alpha.Orders AS a WHERE s.AccountId = 1) AS s;",
		bindings, nil);
	XCTAssertTrue(MADQLHasDiagnostic(outerReference.diagnostics, (@[ @"E_FIELD", @"E_REFERENCE" ]), nil),
				  @"%@", outerReference.diagnostics);

	MADQLBoundStatement *duplicateOutput = MADQLBindExpectFailure(
		@"SELECT o.OrderCode AS Code, o.OrderDay AS code FROM alpha.Orders AS o;",
		bindings, nil);
	XCTAssertTrue(MADQLHasDiagnostic(duplicateOutput.diagnostics, (@[ @"E_DUPLICATE" ]), nil),
				  @"%@", duplicateOutput.diagnostics);
}

- (void)testBinderWithDefinitions {
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLDummyBindings();
	MADQLBoundStatement *forward = MADQLBindExpectFailure(
		@"WITH A AS (SELECT b.OrderCode FROM B AS b), B AS (SELECT o.OrderCode FROM alpha.Orders AS o) "
		@"SELECT a.OrderCode FROM A AS a ORDER BY a.OrderCode ASC;",
		bindings, nil);
	XCTAssertTrue(MADQLHasDiagnostic(forward.diagnostics,
									 (@[ @"E_REFERENCE", @"E_CYCLE", @"E_BINDING", @"E_FIELD" ]), nil),
				  @"%@", forward.diagnostics);

	MADQLBoundStatement *selfReference = MADQLBindExpectFailure(
		@"WITH A AS (SELECT a.OrderCode FROM A AS a) SELECT a.OrderCode FROM A AS a;",
		bindings, nil);
	XCTAssertTrue(MADQLHasDiagnostic(selfReference.diagnostics,
									 (@[ @"E_REFERENCE", @"E_CYCLE", @"E_BINDING", @"E_FIELD" ]), nil),
				  @"%@", selfReference.diagnostics);

	MADQLBoundStatement *unused = MADQLBindExpectSuccess(
		@"WITH Unused AS (SELECT u.AccountId FROM alpha.Orders AS u) "
		@"SELECT o.OrderCode FROM alpha.Orders AS o ORDER BY o.OrderCode ASC;",
		bindings, nil);
	XCTAssertGreaterThan(unused.warnings.count, 0u);
	BOOL sawUnused = NO;
	for (NSString *warning in unused.warnings) {
		if ([warning.lowercaseString rangeOfString: @"unused"].location != NSNotFound) sawUnused = YES;
	}
	XCTAssertTrue(sawUnused, @"warnings: %@", unused.warnings);
	XCTAssertEqual(unused.orderedNodes.count, 1u);
	XCTAssertTrue(unused.orderedNodes.lastObject.isRoot);
	for (MADQLBoundNode *node in unused.orderedNodes) {
		XCTAssertNotEqualObjects(node.name, @"Unused");
	}

	MADQLBoundStatement *used = MADQLBindExpectSuccess(
		@"WITH Detail AS (SELECT o.OrderCode, o.AccountId FROM alpha.Orders AS o) "
		@"SELECT d.OrderCode, d.AccountId FROM Detail AS d ORDER BY d.OrderCode ASC;",
		bindings, nil);
	XCTAssertEqual(used.orderedNodes.count, 2u);
	MADQLBoundNode *detail = used.orderedNodes[0];
	MADQLBoundNode *usedRoot = used.orderedNodes.lastObject;
	XCTAssertEqualObjects(detail.name, @"Detail");
	XCTAssertTrue(usedRoot.isRoot);
	XCTAssertTrue([usedRoot.dependencies containsObject: detail.nodeID]);
	XCTAssertEqualObjects(usedRoot.inputs[0].upstreamNodeID, detail.nodeID);
	XCTAssertEqualObjects(usedRoot.inputs[0].withName, @"Detail");
}

- (void)testBinderSourceAndParameterErrors {
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLDummyBindings();
	MADQLBoundStatement *missing = MADQLBindExpectFailure(
		@"SELECT a.OrderCode FROM gamma.Orders AS a;", bindings, nil);
	XCTAssertTrue(MADQLHasDiagnostic(missing.diagnostics, (@[ @"E_BINDING" ]), nil), @"%@", missing.diagnostics);

	NSArray<MADQLDiagnostic *> *duplicateParameter = MADQLDiagnosticsForProgram(
		@"PARAMETER p TEXT; PARAMETER P TEXT NULL; "
		@"SELECT o.OrderCode FROM alpha.Orders AS o WHERE o.OrderCode = :p;",
		bindings, nil);
	XCTAssertTrue(MADQLHasDiagnostic(duplicateParameter, (@[ @"E_DUPLICATE" ]), nil), @"%@", duplicateParameter);
}

- (void)testBinderCatalogValidation {
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLDummyBindings();
	MADQLTestCatalog *catalog = MADQLFixtureCatalog();
	MADQLBoundStatement *valid = MADQLBindExpectSuccess(MADQLExplicitProgram(), bindings, catalog);
	XCTAssertTrue(valid.catalogChecked);
	XCTAssertFalse(MADQLArrayContainsToken(valid.checksPending, @"physical-field"), @"%@", valid.checksPending);
	NSArray<MADQueryColumn *> *columns = valid.columnsByNodeID[valid.rootNodeID];
	XCTAssertEqual(columns.count, 7u);
	NSArray<NSString *> *expectedKeys = @[ @"OrderCode", @"OrderDay", @"Item", @"Qty", @"LineTotal", @"Email", @"Body" ];
	NSMutableArray<NSString *> *keys = [NSMutableArray array];
	for (MADQueryColumn *column in columns) [keys addObject: column.key];
	XCTAssertEqualObjects(keys, expectedKeys);
	NSDictionary<NSString *, NSNumber *> *expectedKinds = @{
		@"OrderCode": @(MADQueryValueKindText),
		@"OrderDay": @(MADQueryValueKindText),
		@"Item": @(MADQueryValueKindText),
		@"Qty": @(MADQueryValueKindInteger),
		@"LineTotal": @(MADQueryValueKindNumber),
		@"Email": @(MADQueryValueKindText),
		@"Body": @(MADQueryValueKindText),
	};
	for (MADQueryColumn *column in columns) {
		XCTAssertNotEqual(column.kind, MADQueryValueKindUnknown, @"%@", column.key);
		XCTAssertEqual(column.kind, [expectedKinds[column.key] integerValue], @"%@", column.key);
	}

	MADQLBoundStatement *unknownField = MADQLBindExpectFailure(
		@"SELECT o.Nope FROM alpha.Orders AS o;", bindings, catalog);
	XCTAssertTrue(MADQLHasDiagnostic(unknownField.diagnostics, (@[ @"E_FIELD" ]), nil),
				  @"%@", unknownField.diagnostics);

	MADQLBoundStatement *unknownTable = MADQLBindExpectFailure(
		@"SELECT o.OrderCode FROM alpha.Missing AS o;", bindings, catalog);
	XCTAssertTrue(MADQLHasDiagnostic(unknownTable.diagnostics, (@[ @"E_BINDING", @"E_FIELD" ]), nil),
				  @"%@", unknownTable.diagnostics);

	MADQLBoundStatement *typeMismatch = MADQLBindExpectFailure(
		@"SELECT o.OrderCode FROM alpha.Orders AS o WHERE o.OrderCode = o.OrderId;",
		bindings, catalog);
	XCTAssertTrue(MADQLHasDiagnostic(typeMismatch.diagnostics, (@[ @"E_TYPE" ]), nil),
				  @"%@", typeMismatch.diagnostics);

	MADQLBoundStatement *ungrouped = MADQLBindExpectFailure(
		@"SELECT o.OrderCode, o.OrderDay, SUM(l.LineTotal) AS Total "
		@"FROM alpha.Orders AS o INNER JOIN alpha.Lines AS l ON o.OrderId = l.OrderId "
		@"GROUP BY o.OrderCode;",
		bindings, catalog);
	XCTAssertTrue(MADQLHasDiagnostic(ungrouped.diagnostics, (@[ @"E_TYPE" ]), @"ungrouped_field"),
				  @"%@", ungrouped.diagnostics);

	NSArray<MADQLDiagnostic *> *aggregateWithoutAlias = MADQLDiagnosticsForProgram(
		@"SELECT o.OrderCode, SUM(l.LineTotal) "
		@"FROM alpha.Orders AS o INNER JOIN alpha.Lines AS l ON o.OrderId = l.OrderId "
		@"GROUP BY o.OrderCode;",
		bindings, catalog);
	XCTAssertTrue(MADQLHasDiagnostic(aggregateWithoutAlias, (@[ @"E_SYNTAX" ]), nil),
				  @"%@", aggregateWithoutAlias);

	MADQLBoundStatement *starWithoutCatalog = MADQLBindExpectFailure(
		@"SELECT * FROM alpha.Orders AS o;", bindings, nil);
	XCTAssertTrue(MADQLHasDiagnostic(starWithoutCatalog.diagnostics, (@[ @"E_UNSUPPORTED" ]), nil),
				  @"%@", starWithoutCatalog.diagnostics);

	MADQLBoundStatement *star = MADQLBindExpectSuccess(
		@"SELECT * FROM alpha.Orders AS o;", bindings, catalog);
	XCTAssertTrue(star.catalogChecked);
	MADQLBoundNode *starRoot = star.nodesByID[star.rootNodeID];
	NSMutableArray<NSString *> *starKeys = [NSMutableArray array];
	for (MADQLBoundOutput *output in starRoot.outputs) [starKeys addObject: output.key];
	XCTAssertEqualObjects(starKeys, (@[ @"OrderId", @"OrderCode", @"OrderDay", @"AccountId" ]));
	for (MADQueryColumn *column in star.columnsByNodeID[star.rootNodeID]) {
		XCTAssertNotEqual(column.kind, MADQueryValueKindUnknown, @"%@", column.key);
	}

	MADQLBoundStatement *qualifiedStar = MADQLBindExpectSuccess(
		@"SELECT o.* FROM alpha.Orders AS o;", bindings, catalog);
	MADQLBoundNode *qualifiedStarRoot = qualifiedStar.nodesByID[qualifiedStar.rootNodeID];
	NSMutableArray<NSString *> *qualifiedStarKeys = [NSMutableArray array];
	for (MADQLBoundOutput *output in qualifiedStarRoot.outputs) [qualifiedStarKeys addObject: output.key];
	XCTAssertEqualObjects(qualifiedStarKeys, starKeys);
}

- (void)testPlanForBoundStatementDoesNotConnect {
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLDummyBindings();
	MADQLBoundStatement *bound = MADQLBindExpectSuccess(MADQLExplicitProgram(), bindings, nil);
	XCTAssertFalse(bound.catalogChecked);
	NSError *error = nil;
	MADQLPlan *directPlan = MADQLPlanForBoundStatement(bound, nil, &error);
	XCTAssertNotNil(directPlan, @"%@", error);
	XCTAssertNil(error);
	XCTAssertTrue(MADQLArrayContainsToken(directPlan.checksPending, @"physical-field"), @"%@", directPlan.checksPending);
	XCTAssertTrue(MADQLWarningsMentionFanout(directPlan.warnings), @"%@", directPlan.warnings);
	XCTAssertGreaterThanOrEqual(directPlan.stages.count, 3u);

	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = @{};
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithBoundStatement: bound
															 bindings: bindings
															 provider: provider
															  options: nil];
	XCTAssertEqual(provider.connectionCalls, 0u);
	error = nil;
	MADQLPlan *plan = [executor planWithCatalog: nil error: &error];
	XCTAssertNotNil(plan, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual(provider.connectionCalls, 0u);
	XCTAssertTrue(MADQLArrayContainsToken(plan.checksPending, @"physical-field"), @"%@", plan.checksPending);
	XCTAssertEqualObjects(plan.rootNodeID, bound.rootNodeID);
	XCTAssertTrue(MADQLWarningsMentionFanout(plan.warnings), @"warnings: %@", plan.warnings);
	XCTAssertEqualObjects(plan.sourceDrivers[@"alpha"], @"sqlite3");
	XCTAssertEqualObjects(plan.sourceDrivers[@"beta"], @"sqlite3");

	NSUInteger sourceStages = 0;
	NSUInteger rootStages = 0;
	BOOL sawLocalRoot = NO;
	BOOL sawAlpha = NO;
	BOOL sawBeta = NO;
	for (MADQLPlanStage *stage in plan.stages) {
		if ([stage.nodeID isEqualToString: bound.rootNodeID]) {
			rootStages++;
			if (stage.kind == MADQLPlanStageKindLocalJoin ||
				stage.kind == MADQLPlanStageKindLocalOrder ||
				stage.kind == MADQLPlanStageKindLocalAggregate ||
				stage.kind == MADQLPlanStageKindLocalEvaluate ||
				stage.kind == MADQLPlanStageKindReturn) {
				sawLocalRoot = YES;
			}
			continue;
		}
		MADQLBoundNode *node = bound.nodesByID[stage.nodeID];
		if (node != nil && node.kind == MADQLBoundNodeKindSourceLocal) {
			sourceStages++;
			XCTAssertTrue(stage.kind == MADQLPlanStageKindSourceRead ||
						  stage.kind == MADQLPlanStageKindSyntheticScan,
						  @"source stage kind %@", stage);
			XCTAssertEqualObjects(stage.sourceName, node.sourceName);
			XCTAssertEqualObjects(stage.driverToken, @"sqlite3");
			XCTAssertGreaterThan(stage.outputKeys.count, 0u);
			if ([node.sourceName isEqualToString: @"alpha"]) sawAlpha = YES;
			if ([node.sourceName isEqualToString: @"beta"]) sawBeta = YES;
		}
	}
	XCTAssertGreaterThanOrEqual(sourceStages, 2u, @"stages: %@", plan.stages);
	XCTAssertGreaterThanOrEqual(rootStages, 1u, @"stages: %@", plan.stages);
	XCTAssertTrue(sawLocalRoot, @"stages: %@", plan.stages);
	XCTAssertTrue(sawAlpha && sawBeta);

	MADQLTestProvider *catalogProvider = [[MADQLTestProvider alloc] init];
	catalogProvider.urls = @{};
	MADQLExecutor *catalogExecutor = [[MADQLExecutor alloc] initWithBoundStatement: bound
																	bindings: bindings
																	provider: catalogProvider
																	 options: nil];
	MADQLTestCatalog *catalog = MADQLFixtureCatalog();
	error = nil;
	MADQLPlan *catalogPlan = [catalogExecutor planWithCatalog: catalog error: &error];
	XCTAssertNotNil(catalogPlan, @"%@", error);
	XCTAssertEqual(catalogProvider.connectionCalls, 0u);
	MADQLBoundStatement *checkedCatalog = [catalogExecutor checkWithCatalog: catalog];
	XCTAssertTrue(checkedCatalog.succeeded, @"%@", checkedCatalog.diagnostics);
	XCTAssertTrue(checkedCatalog.catalogChecked);
	XCTAssertEqual(catalogProvider.connectionCalls, 0u);
	MADQLBoundStatement *checkedStructural = [executor checkWithCatalog: nil];
	XCTAssertTrue(checkedStructural.succeeded, @"%@", checkedStructural.diagnostics);
	XCTAssertEqual(provider.connectionCalls, 0u);
}

#pragma mark Executor


- (void)testExactDecimalAverageRoundsSixPlacesHalfAway {
	NSURL *url = MADQLCreateSQLiteFile(@"avg-decimal.sqlite3", @[
		@"CREATE TABLE D(v NUMERIC(12,7));",
		@"INSERT INTO D VALUES (1),(1.0000002);",
	]);
	NSDictionary<NSString *, NSURL *> *urls = @{ @"data": url };
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = urls;
	NSError *error = nil;
	MADQueryResult *result = MADQLExecuteProgramText(
		@"SELECT AVG(a.v) AS AvgTotal FROM data.D AS a;", urls, provider, nil, &error);
	XCTAssertNotNil(result, @"%@", error);
	XCTAssertNil(error);
	if (result == nil) return;
	XCTAssertEqualObjects(MADQLColumnKeys(result), (@[ @"AvgTotal" ]));
	XCTAssertEqualObjects(MADQLRowStringsInOrder(result), (@[ @"1.000000" ]),
						  @"AVG rounds to six decimal places with half-away-from-zero");
}

- (void)testExecutorSingleSourceFilterAndOrdering {
	NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = urls;
	NSError *error = nil;
	MADQueryResult *result = MADQLExecuteProgramText(
		@"SELECT o.OrderCode, o.AccountId FROM alpha.Orders AS o "
		@"WHERE o.AccountId >= 200 ORDER BY o.AccountId DESC, o.OrderCode ASC;",
		urls, provider, nil, &error);
	XCTAssertNotNil(result, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual(provider.connectionCalls, 1u);
	XCTAssertEqual([provider connectionCallsForSource: @"alpha"], 1u);
	XCTAssertEqualObjects(MADQLColumnKeys(result), (@[ @"OrderCode", @"AccountId" ]));
	XCTAssertEqual(result.columns[0].kind, MADQueryValueKindText);
	XCTAssertEqual(result.columns[1].kind, MADQueryValueKindInteger);
	XCTAssertEqual(result.rowCount, 3u);
	XCTAssertEqualObjects(MADQLRowStringsInOrder(result),
						  (@[ @"K-5|400", @"K-4|300", @"K-3|200" ]));

	MADQLTestProvider *renamedProvider = [[MADQLTestProvider alloc] init];
	renamedProvider.urls = urls;
	error = nil;
	MADQueryResult *renamed = MADQLExecuteProgramText(
		@"SELECT ord.OrderCode, ord.AccountId FROM alpha.Orders AS ord "
		@"WHERE ord.AccountId >= 200 ORDER BY ord.AccountId DESC, ord.OrderCode ASC;",
		urls, renamedProvider, nil, &error);
	XCTAssertNotNil(renamed, @"%@", error);
	XCTAssertEqualObjects(MADQLColumnKeys(renamed), (@[ @"OrderCode", @"AccountId" ]));
	XCTAssertEqualObjects(MADQLRowStringsInOrder(renamed),
						  (@[ @"K-5|400", @"K-4|300", @"K-3|200" ]));

	MADQLTestProvider *emptyProvider = [[MADQLTestProvider alloc] init];
	emptyProvider.urls = urls;
	error = nil;
	MADQueryResult *emptyResult = MADQLExecuteProgramText(
		@"SELECT o.OrderCode FROM alpha.Orders AS o WHERE o.AccountId = 999;",
		urls, emptyProvider, nil, &error);
	XCTAssertNotNil(emptyResult, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual(emptyResult.rowCount, 0u);
	XCTAssertEqual(emptyResult.rows.count, 0u);
	XCTAssertEqualObjects(MADQLColumnKeys(emptyResult), (@[ @"OrderCode" ]));
}

- (void)testExecutorNullPlacement {
	NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = urls;
	NSError *error = nil;
	MADQueryResult *first = MADQLExecuteProgramText(
		@"SELECT n.AccountId, n.Body FROM beta.Notes AS n ORDER BY n.Body DESC NULLS FIRST;",
		urls, provider, nil, &error);
	XCTAssertNotNil(first, @"%@", error);
	XCTAssertEqualObjects(MADQLColumnKeys(first), (@[ @"AccountId", @"Body" ]));
	XCTAssertEqual(first.rowCount, 4u);
	XCTAssertEqualObjects(MADQLRowStringsInOrder(first),
						  (@[ @"300|NULL", @"100|note-c", @"100|note-b", @"100|note-a" ]));

	error = nil;
	MADQueryResult *last = MADQLExecuteProgramText(
		@"SELECT n.AccountId, n.Body FROM beta.Notes AS n ORDER BY n.Body DESC NULLS LAST;",
		urls, provider, nil, &error);
	XCTAssertNotNil(last, @"%@", error);
	XCTAssertEqual(last.rowCount, 4u);
	XCTAssertEqualObjects(MADQLRowStringsInOrder(last),
						  (@[ @"100|note-c", @"100|note-b", @"100|note-a", @"300|NULL" ]));

	error = nil;
	MADQueryResult *byDefault = MADQLExecuteProgramText(
		@"SELECT n.AccountId, n.Body FROM beta.Notes AS n ORDER BY n.Body DESC;",
		urls, provider, nil, &error);
	XCTAssertNotNil(byDefault, @"%@", error);
	XCTAssertEqualObjects(MADQLRowStringsInOrder(byDefault),
						  (@[ @"100|note-c", @"100|note-b", @"100|note-a", @"300|NULL" ]));
}

- (void)testExecutorNestedTwoSourceComposition {
	NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = urls;
	provider.maximumConnectionCalls = 2;
	NSError *error = nil;
	MADQueryResult *result = MADQLExecuteProgramText(MADQLExplicitProgram(), urls, provider, nil, &error);
	XCTAssertNotNil(result, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual(provider.connectionCalls, 2u);
	XCTAssertEqual(result.rowCount, 15u);
	XCTAssertEqual(result.rows.count, 15u);
	XCTAssertEqualObjects(MADQLColumnKeys(result),
						  (@[ @"OrderCode", @"OrderDay", @"Item", @"Qty", @"LineTotal", @"Email", @"Body" ]));
	XCTAssertFalse(MADQLResultHasColumnKey(result, @"AccountId"));
	XCTAssertEqual(result.columns[3].kind, MADQueryValueKindInteger);
	XCTAssertEqual(result.columns[4].kind, MADQueryValueKindNumber);
	XCTAssertEqual(result.columns[4].scale, 2);
	XCTAssertEqual(result.columns[5].kind, MADQueryValueKindText);
	XCTAssertEqual(result.columns[6].kind, MADQueryValueKindText);

	NSMutableArray<NSString *> *orderCodes = [NSMutableArray array];
	for (NSArray *row in result.rows) {
		XCTAssertTrue([row[0] isKindOfClass: [NSString class]]);
		[orderCodes addObject: row[0]];
	}
	NSArray<NSString *> *expectedOrder = @[
		@"K-1", @"K-1", @"K-1", @"K-1", @"K-1", @"K-1", @"K-1", @"K-1", @"K-1",
		@"K-2", @"K-2", @"K-2", @"K-3", @"K-4", @"K-5",
	];
	XCTAssertEqualObjects(orderCodes, expectedOrder);
	XCTAssertEqualObjects(MADQLSortedRowStrings(result), MADQLExpectedNestedRowsSorted());

	NSDecimalNumber *k1Total = [NSDecimalNumber zero];
	NSUInteger k1Count = 0;
	NSArray *k3 = nil;
	NSArray *k4 = nil;
	NSArray *k5 = nil;
	NSArray<NSString *> *k1Values = @[ @"50.00", @"120.00", @"30.00" ];
	for (NSArray *row in result.rows) {
		NSString *code = row[0];
		if ([code isEqualToString: @"K-1"]) {
			k1Count++;
			id cell = row[4];
			XCTAssertTrue([cell isKindOfClass: [NSString class]], @"LineTotal is a decimal string");
			XCTAssertTrue([k1Values containsObject: cell], @"unexpected K-1 LineTotal %@", cell);
			k1Total = [k1Total decimalNumberByAdding: [NSDecimalNumber decimalNumberWithString: (NSString *)cell]];
		} else if ([code isEqualToString: @"K-3"]) {
			k3 = row;
		} else if ([code isEqualToString: @"K-4"]) {
			k4 = row;
		} else if ([code isEqualToString: @"K-5"]) {
			k5 = row;
		}
	}
	XCTAssertEqual(k1Count, 9u);
	XCTAssertTrue([k1Total isEqualToNumber: [NSDecimalNumber decimalNumberWithString: @"600.00"]]);
	XCTAssertEqualObjects(MADQueryStringAtScale(k1Total.stringValue, 2), @"600.00");
	XCTAssertNotNil(k3);
	XCTAssertNotNil(k4);
	XCTAssertNotNil(k5);
	XCTAssertTrue([k3[3] isKindOfClass: [NSNumber class]]);
	XCTAssertEqual([k3[3] integerValue], 1);
	XCTAssertEqualObjects(k3[2], @"Tape");
	XCTAssertEqualObjects(k3[3], @1);
	XCTAssertEqualObjects(k3[4], @"15.00");
	XCTAssertEqualObjects(k3[5], @"south@example.invalid");
	XCTAssertEqualObjects(k3[6], [NSNull null]);
	XCTAssertEqualObjects(k4[2], @"Clip");
	XCTAssertEqualObjects(k4[4], @"5.00");
	XCTAssertEqualObjects(k4[5], @"west@example.invalid");
	XCTAssertEqualObjects(k4[6], [NSNull null]);
	XCTAssertEqualObjects(k5[2], @"Pin");
	XCTAssertEqualObjects(k5[4], @"7.00");
	XCTAssertEqualObjects(k5[5], [NSNull null]);
	XCTAssertEqualObjects(k5[6], [NSNull null]);

	MADQLTestProvider *abbreviatedProvider = [[MADQLTestProvider alloc] init];
	abbreviatedProvider.urls = urls;
	abbreviatedProvider.maximumConnectionCalls = 2;
	error = nil;
	MADQueryResult *abbreviated = MADQLExecuteProgramText(MADQLAbbreviatedProgram(), urls, abbreviatedProvider, nil, &error);
	XCTAssertNotNil(abbreviated, @"%@", error);
	XCTAssertEqual(abbreviatedProvider.connectionCalls, 2u);
	XCTAssertEqual(abbreviated.rowCount, 15u);
	XCTAssertEqual(abbreviated.columns.count, result.columns.count);
	for (NSUInteger index = 0; index < result.columns.count; index++) {
		MADQueryColumn *expected = result.columns[index];
		MADQueryColumn *actual = abbreviated.columns[index];
		XCTAssertEqualObjects(actual.key, expected.key);
		XCTAssertEqual(actual.kind, expected.kind);
		XCTAssertEqual(actual.scale, expected.scale);
	}
	XCTAssertEqualObjects(MADQLSortedRowStrings(abbreviated), MADQLSortedRowStrings(result));
	XCTAssertEqualObjects(MADQLSortedRowStrings(abbreviated), MADQLExpectedNestedRowsSorted());
	XCTAssertEqual([abbreviated indexOfColumnWithKey: @"AccountId"], NSNotFound);
}

- (void)testExecutorSeparateChildQueriesAndEmptyChild {
	NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = urls;
	NSError *error = nil;
	MADQueryResult *alphaChild = MADQLExecuteProgramText(
		@"SELECT o.OrderCode, o.OrderDay, o.AccountId, l.Item, l.Qty, l.LineTotal "
		@"FROM alpha.Orders AS o INNER JOIN alpha.Lines AS l ON o.OrderId = l.OrderId "
		@"ORDER BY o.OrderCode ASC, l.Item ASC;",
		urls, provider, nil, &error);
	XCTAssertNotNil(alphaChild, @"%@", error);
	XCTAssertEqual(alphaChild.rowCount, 7u);
	XCTAssertEqualObjects(MADQLColumnKeys(alphaChild),
						  (@[ @"OrderCode", @"OrderDay", @"AccountId", @"Item", @"Qty", @"LineTotal" ]));
	XCTAssertEqual(alphaChild.columns[5].kind, MADQueryValueKindNumber);
	XCTAssertEqual(alphaChild.columns[5].scale, 2);
	NSArray<NSString *> *alphaRows = @[
		@"K-1|2026-02-01|100|Bolt|1|50.00",
		@"K-1|2026-02-01|100|Nut|2|120.00",
		@"K-1|2026-02-01|100|Washer|1|30.00",
		@"K-2|2026-02-02|100|Gasket|1|25.00",
		@"K-3|2026-02-03|200|Tape|1|15.00",
		@"K-4|2026-02-04|300|Clip|1|5.00",
		@"K-5|2026-02-05|400|Pin|1|7.00",
	];
	XCTAssertEqualObjects(MADQLRowStringsInOrder(alphaChild), alphaRows);
	NSDecimalNumber *k1Total = [NSDecimalNumber zero];
	for (NSArray *row in alphaChild.rows) {
		if ([row[0] isEqualToString: @"K-1"]) {
			k1Total = [k1Total decimalNumberByAdding: [NSDecimalNumber decimalNumberWithString: row[5]]];
		}
	}
	XCTAssertEqualObjects(MADQueryStringAtScale(k1Total.stringValue, 2), @"200.00");

	error = nil;
	MADQueryResult *betaChild = MADQLExecuteProgramText(
		@"SELECT a.AccountId, a.Email, n.Body FROM beta.Accounts AS a "
		@"LEFT OUTER JOIN beta.Notes AS n ON a.AccountId = n.AccountId "
		@"ORDER BY a.AccountId ASC, n.Body ASC;",
		urls, provider, nil, &error);
	XCTAssertNotNil(betaChild, @"%@", error);
	XCTAssertEqual(betaChild.rowCount, 6u);
	XCTAssertEqualObjects(MADQLColumnKeys(betaChild), (@[ @"AccountId", @"Email", @"Body" ]));
	NSArray<NSString *> *betaRows = @[
		@"100|north@example.invalid|note-a",
		@"100|north@example.invalid|note-b",
		@"100|north@example.invalid|note-c",
		@"200|south@example.invalid|NULL",
		@"300|west@example.invalid|NULL",
		@"500|orphan@example.invalid|NULL",
	];
	XCTAssertEqualObjects(MADQLRowStringsInOrder(betaChild), betaRows);

	error = nil;
	MADQueryResult *emptyChild = MADQLExecuteProgramText(
		@"SELECT a.AccountId, a.Email, n.Body FROM beta.Accounts AS a "
		@"LEFT OUTER JOIN beta.EmptyNotes AS n ON a.AccountId = n.AccountId "
		@"ORDER BY a.AccountId ASC;",
		urls, provider, nil, &error);
	XCTAssertNotNil(emptyChild, @"%@", error);
	XCTAssertEqual(emptyChild.rowCount, 4u);
	NSArray<NSString *> *emptyRows = @[
		@"100|north@example.invalid|NULL",
		@"200|south@example.invalid|NULL",
		@"300|west@example.invalid|NULL",
		@"500|orphan@example.invalid|NULL",
	];
	XCTAssertEqualObjects(MADQLRowStringsInOrder(emptyChild), emptyRows);
	for (NSArray *row in emptyChild.rows) {
		XCTAssertEqualObjects(row[2], [NSNull null]);
	}
}

- (void)testExecutorThirdNestingLevel {
	NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = urls;
	provider.maximumConnectionCalls = 2;
	NSString *wrapped =
		@"SELECT z.OrderCode, z.Item, z.LineTotal, z.Email FROM ("
		@"  SELECT x.OrderCode, x.OrderDay, x.Item, x.Qty, x.LineTotal, y.Email, y.Body "
		@"  FROM ("
		@"    SELECT o.OrderCode, o.OrderDay, o.AccountId, l.Item, l.Qty, l.LineTotal "
		@"    FROM alpha.Orders AS o INNER JOIN alpha.Lines AS l ON o.OrderId = l.OrderId"
		@"  ) AS x "
		@"  LEFT OUTER JOIN ("
		@"    SELECT a.AccountId, a.Email, n.Body "
		@"    FROM beta.Accounts AS a LEFT OUTER JOIN beta.Notes AS n ON a.AccountId = n.AccountId"
		@"  ) AS y ON x.AccountId = y.AccountId"
		@") AS z WHERE z.OrderCode = 'K-3' ORDER BY z.Item ASC;";
	NSError *error = nil;
	MADQueryResult *result = MADQLExecuteProgramText(wrapped, urls, provider, nil, &error);
	XCTAssertNotNil(result, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual(provider.connectionCalls, 2u);
	XCTAssertEqual(result.rowCount, 1u);
	XCTAssertEqualObjects(MADQLColumnKeys(result), (@[ @"OrderCode", @"Item", @"LineTotal", @"Email" ]));
	XCTAssertEqualObjects(MADQLRowStringsInOrder(result),
						  (@[ @"K-3|Tape|15.00|south@example.invalid" ]));
}

- (void)testExecutorSourceBoundaryTraceAndPositiveControl {
	NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = urls;
	provider.maximumConnectionCalls = 2;
	MADQLStatement *statement = MADQLParseExpectSuccess(MADQLExplicitProgram());
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLBindingsForSources(urls);
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: statement bindings: bindings catalog: nil];
	XCTAssertTrue(bound.succeeded, @"%@", bound.diagnostics);
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithBoundStatement: bound
															 bindings: bindings
															 provider: provider
															  options: nil];
	NSError *error = nil;
	MADQueryResult *result = [executor executeWithError: &error];
	XCTAssertNotNil(result, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual(provider.connectionCalls, 2u);
	XCTAssertEqual([provider connectionCallsForSource: @"alpha"], 1u);
	XCTAssertEqual([provider connectionCallsForSource: @"beta"], 1u);
	NSArray<MADQLExecutionRecord *> *trace = executor.executionTrace;
	XCTAssertEqual(trace.count, 3u);
	XCTAssertNotNil(executor.boundStatement);
	BOOL sawAlpha = NO;
	BOOL sawBeta = NO;
	NSUInteger sourceRecords = 0;
	for (MADQLExecutionRecord *record in trace) {
		XCTAssertTrue(record.executed);
		XCTAssertNotNil(record.nodeID);
		if ([record.nodeID isEqualToString: bound.rootNodeID]) continue;
		sourceRecords++;
		XCTAssertNotEqual(record.nodeKind, MADQLBoundNodeKindLocal);
		XCTAssertEqual(record.sourceReads, 1u);
		XCTAssertGreaterThan(record.rowsMaterialized, 0u);
		XCTAssertGreaterThan(record.outputKeys.count, 0u);
		if ([record.sourceName isEqualToString: @"alpha"]) {
			sawAlpha = YES;
			XCTAssertEqual(record.rowsMaterialized, 7u);
		} else if ([record.sourceName isEqualToString: @"beta"]) {
			sawBeta = YES;
			XCTAssertEqual(record.rowsMaterialized, 6u);
		} else {
			XCTFail(@"unexpected source record %@", record.sourceName);
		}
	}
	XCTAssertEqual(sourceRecords, 2u);
	XCTAssertTrue(sawAlpha && sawBeta);
	MADQLExecutionRecord *rootRecord = trace.lastObject;
	XCTAssertEqualObjects(rootRecord.nodeID, bound.rootNodeID);
	XCTAssertEqual(rootRecord.nodeKind, MADQLBoundNodeKindLocal);
	XCTAssertEqual(rootRecord.sourceReads, 0u);
	XCTAssertEqual(rootRecord.rowsMaterialized, 15u);
	XCTAssertGreaterThan(rootRecord.outputKeys.count, 0u);
	XCTAssertTrue(rootRecord.sourceName == nil || rootRecord.sourceName.length == 0u);

	MADQLTestProvider *missingProvider = [[MADQLTestProvider alloc] init];
	missingProvider.urls = @{ @"alpha": urls[@"alpha"] };
	MADQLExecutor *failing = [[MADQLExecutor alloc] initWithBoundStatement: bound
															  bindings: bindings
															  provider: missingProvider
															   options: nil];
	NSError *failure = nil;
	MADQueryResult *failedResult = [failing executeWithError: &failure];
	XCTAssertNil(failedResult);
	XCTAssertNotNil(failure);
	XCTAssertEqualObjects(failure.domain, MADQLErrorDomain);
	NSString *diagnosticCode = failure.userInfo[MADQLDiagnosticCodeErrorKey];
	XCTAssertTrue([(@[ @"E_SOURCE", @"E_BINDING" ]) containsObject: diagnosticCode],
				  @"unexpected diagnostic %@", failure);
	XCTAssertTrue(failure.code == MADQLErrorSource || failure.code == MADQLErrorBinding);
}

- (void)testExecutorLimitsCancellationAndTemporaryBudget {
	NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
	NSError *error = nil;

	MADQLExecutionOptions *rowOptions = [[MADQLExecutionOptions alloc] init];
	rowOptions.maximumRows = 2;
	MADQLTestProvider *rowProvider = [[MADQLTestProvider alloc] init];
	rowProvider.urls = urls;
	MADQueryResult *rowResult = MADQLExecuteProgramText(
		@"SELECT o.OrderCode FROM alpha.Orders AS o ORDER BY o.OrderCode ASC;",
		urls, rowProvider, rowOptions, &error);
	XCTAssertNil(rowResult);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADQLErrorDomain);
	XCTAssertEqual(error.code, MADQLErrorLimit);
	XCTAssertEqualObjects(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_LIMIT");
	XCTAssertGreaterThan([error.userInfo[MADQLDiagnosticsErrorKey] count], 0u);

	MADQLExecutionOptions *cancelOptions = [[MADQLExecutionOptions alloc] init];
	[cancelOptions cancel];
	XCTAssertTrue(cancelOptions.cancelled);
	MADQLTestProvider *cancelProvider = [[MADQLTestProvider alloc] init];
	cancelProvider.urls = urls;
	error = nil;
	MADQueryResult *cancelled = MADQLExecuteProgramText(
		@"SELECT o.OrderCode FROM alpha.Orders AS o ORDER BY o.OrderCode ASC;",
		urls, cancelProvider, cancelOptions, &error);
	XCTAssertNil(cancelled);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADQLErrorDomain);
	XCTAssertEqual(error.code, MADQLErrorCancelled);
	XCTAssertEqualObjects(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_CANCELLED");

	MADQLExecutionOptions *tempOptions = [[MADQLExecutionOptions alloc] init];
	tempOptions.maximumTemporaryBytes = 1;
	MADQLTestProvider *tempProvider = [[MADQLTestProvider alloc] init];
	tempProvider.urls = urls;
	error = nil;
	MADQueryResult *tempResult = MADQLExecuteProgramText(MADQLExplicitProgram(), urls, tempProvider, tempOptions, &error);
	XCTAssertNil(tempResult);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADQLErrorDomain);
	XCTAssertEqual(error.code, MADQLErrorLimit);
	XCTAssertEqualObjects(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_LIMIT");
}

- (void)testExecutorBudgetsArePerNodeWithExactBoundaries {
	NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = urls;
	NSError *error = nil;

	// One source of five rows: five passes, four fails.
	MADQLExecutionOptions *exactRows = [[MADQLExecutionOptions alloc] init];
	exactRows.maximumRows = 5;
	MADQueryResult *exact = MADQLExecuteProgramText(
		@"SELECT o.OrderCode FROM alpha.Orders AS o ORDER BY o.OrderCode ASC;",
		urls, provider, exactRows, &error);
	XCTAssertNotNil(exact, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual(exact.rowCount, 5u);
	MADQLExecutionOptions *oneOverRows = [[MADQLExecutionOptions alloc] init];
	oneOverRows.maximumRows = 4;
	error = nil;
	MADQueryResult *oneOver = MADQLExecuteProgramText(
		@"SELECT o.OrderCode FROM alpha.Orders AS o ORDER BY o.OrderCode ASC;",
		urls, provider, oneOverRows, &error);
	XCTAssertNil(oneOver);
	XCTAssertEqualObjects(error.domain, MADQLErrorDomain);
	XCTAssertEqual(error.code, MADQLErrorLimit);
	XCTAssertEqualObjects(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_LIMIT");
	XCTAssertEqualObjects(error.userInfo[MADQLReasonErrorKey], @"budget_exceeded");

	// Two leaves with 5 + 4 source rows and a 5-row result pass a per-node
	// ceiling of 5; the old cumulative source-row ceiling would have refused it.
	MADQLExecutionOptions *perNodeRows = [[MADQLExecutionOptions alloc] init];
	perNodeRows.maximumRows = 5;
	error = nil;
	MADQueryResult *composed = MADQLExecuteProgramText(
		@"SELECT o.OrderCode, a.Email FROM alpha.Orders AS o "
		@"LEFT OUTER JOIN beta.Accounts AS a ON o.AccountId = a.AccountId "
		@"ORDER BY o.OrderCode ASC;",
		urls, provider, perNodeRows, &error);
	XCTAssertNotNil(composed, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual(composed.rowCount, 5u);
	NSArray *composedRows = MADQLRowStringsInOrder(composed);
	XCTAssertEqualObjects(composedRows[0], @"K-1|north@example.invalid");
	XCTAssertEqualObjects(composedRows[4], @"K-5|NULL");

	// A local join that expands 5 x 4 rows to 20: the leaves are under the
	// ceiling, and the root result trips it at exactly 20.
	MADQLExecutionOptions *expandedRows = [[MADQLExecutionOptions alloc] init];
	expandedRows.maximumRows = 20;
	error = nil;
	MADQueryResult *expanded = MADQLExecuteProgramText(
		@"SELECT x.OrderCode AS OrderCode, y.Email AS Email "
		@"FROM (SELECT o.OrderCode AS OrderCode, o.AccountId AS AccountId FROM alpha.Orders AS o) AS x "
		@"INNER JOIN (SELECT a.AccountId AS AccountId, a.Email AS Email FROM beta.Accounts AS a) AS y "
		@"ON x.AccountId >= 0 AND y.AccountId >= 0;",
		urls, provider, expandedRows, &error);
	XCTAssertNotNil(expanded, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual(expanded.rowCount, 20u);
	MADQLExecutionOptions *expandedOver = [[MADQLExecutionOptions alloc] init];
	expandedOver.maximumRows = 19;
	error = nil;
	MADQueryResult *expandedRefused = MADQLExecuteProgramText(
		@"SELECT x.OrderCode AS OrderCode, y.Email AS Email "
		@"FROM (SELECT o.OrderCode AS OrderCode, o.AccountId AS AccountId FROM alpha.Orders AS o) AS x "
		@"INNER JOIN (SELECT a.AccountId AS AccountId, a.Email AS Email FROM beta.Accounts AS a) AS y "
		@"ON x.AccountId >= 0 AND y.AccountId >= 0;",
		urls, provider, expandedOver, &error);
	XCTAssertNil(expandedRefused);
	XCTAssertEqual(error.code, MADQLErrorLimit);
	XCTAssertEqualObjects(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_LIMIT");

	// Value bytes: five three-byte order codes are 15 bytes; 15 passes and 14
	// fails.
	MADQLExecutionOptions *exactBytes = [[MADQLExecutionOptions alloc] init];
	exactBytes.maximumBytes = 15;
	error = nil;
	MADQueryResult *byteExact = MADQLExecuteProgramText(
		@"SELECT o.OrderCode FROM alpha.Orders AS o ORDER BY o.OrderCode ASC;",
		urls, provider, exactBytes, &error);
	XCTAssertNotNil(byteExact, @"%@", error);
	XCTAssertNil(error);
	MADQLExecutionOptions *oneOverBytes = [[MADQLExecutionOptions alloc] init];
	oneOverBytes.maximumBytes = 14;
	error = nil;
	MADQueryResult *byteOver = MADQLExecuteProgramText(
		@"SELECT o.OrderCode FROM alpha.Orders AS o ORDER BY o.OrderCode ASC;",
		urls, provider, oneOverBytes, &error);
	XCTAssertNil(byteOver);
	XCTAssertEqual(error.code, MADQLErrorLimit);
	XCTAssertEqualObjects(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_LIMIT");

	// Workspace storage: measure the peak of one run, then the exact limit
	// passes and one byte less fails.
	MADQLStatement *statement = MADQLParseExpectSuccess(MADQLExplicitProgram());
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLBindingsForSources(urls);
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: statement bindings: bindings catalog: nil];
	XCTAssertTrue(bound.succeeded, @"%@", bound.diagnostics);
	MADQLTestProvider *probeProvider = [[MADQLTestProvider alloc] init];
	probeProvider.urls = urls;
	MADQLExecutionOptions *probeOptions = [[MADQLExecutionOptions alloc] init];
	probeOptions.maximumTemporaryBytes = 64ull * 1024 * 1024;
	MADQLExecutor *probe = [[MADQLExecutor alloc] initWithBoundStatement: bound
																bindings: bindings
																provider: probeProvider
																 options: probeOptions];
	error = nil;
	XCTAssertNotNil([probe executeWithError: &error], @"%@", error);
	unsigned long long peak = [probe testingPeakWorkspaceBytes];
	XCTAssertGreaterThan(peak, 0ull);
	MADQLTestProvider *exactProvider = [[MADQLTestProvider alloc] init];
	exactProvider.urls = urls;
	MADQLExecutionOptions *exactTemp = [[MADQLExecutionOptions alloc] init];
	exactTemp.maximumTemporaryBytes = peak;
	MADQLExecutor *exactExecutor = [[MADQLExecutor alloc] initWithBoundStatement: bound
																	   bindings: bindings
																	   provider: exactProvider
																		options: exactTemp];
	error = nil;
	XCTAssertNotNil([exactExecutor executeWithError: &error], @"%@", error);
	MADQLTestProvider *overProvider = [[MADQLTestProvider alloc] init];
	overProvider.urls = urls;
	MADQLExecutionOptions *overTemp = [[MADQLExecutionOptions alloc] init];
	overTemp.maximumTemporaryBytes = peak - 1;
	MADQLExecutor *overExecutor = [[MADQLExecutor alloc] initWithBoundStatement: bound
																	  bindings: bindings
																	  provider: overProvider
																	   options: overTemp];
	error = nil;
	XCTAssertNil([overExecutor executeWithError: &error]);
	XCTAssertNotNil(error);
	XCTAssertEqual(error.code, MADQLErrorLimit);
	XCTAssertEqualObjects(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_LIMIT");
}

- (void)testExecutorTypedParameters {
	NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
	NSString *typesProgram =
		@"PARAMETER i INTEGER;\n"
		@"PARAMETER amount DECIMAL(12, 2);\n"
		@"PARAMETER code TEXT;\n"
		@"PARAMETER flag BOOLEAN;\n"
		@"PARAMETER day DATE;\n"
		@"PARAMETER at TIME;\n"
		@"PARAMETER ts TIMESTAMP;\n"
		@"PARAMETER tz TIMESTAMPTZ;\n"
		@"PARAMETER note TEXT NULL;\n"
		@"SELECT o.OrderCode AS OrderCode, :i AS I, :amount AS Amount, :code AS Code, "
		@":flag AS Flag, :day AS Day, :at AS At, :ts AS Ts, :tz AS Tz, :note AS Note "
		@"FROM alpha.Orders AS o WHERE o.OrderId = :i ORDER BY o.OrderCode ASC;";
	NSDictionary<NSString *, id> *typesValues = @{
		@"i": @3,
		@"amount": @"0012.5",
		@"code": @"K-3",
		@"flag": @YES,
		@"day": @"2026-02-28",
		@"at": @"23:59:59.125",
		@"ts": @"2026-02-28T23:59:59",
		@"tz": @"2026-02-28T23:59:59+05:30",
		@"note": [NSNull null],
	};
	NSError *error = nil;
	MADQLTestProvider *sourceProvider = [[MADQLTestProvider alloc] init];
	sourceProvider.urls = urls;
	MADQLExecutionOptions *sourceOptions = [[MADQLExecutionOptions alloc] init];
	sourceOptions.parameterValues = typesValues;
	MADQueryResult *sourceResult = MADQLExecuteProgramText(typesProgram, urls, sourceProvider, sourceOptions, &error);
	XCTAssertNotNil(sourceResult, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual(sourceResult.rowCount, 1u);
	NSArray<MADQueryColumn *> *columns = sourceResult.columns;
	XCTAssertEqualObjects(MADQLColumnKeys(sourceResult),
						  (@[ @"OrderCode", @"I", @"Amount", @"Code", @"Flag", @"Day", @"At", @"Ts", @"Tz", @"Note" ]));
	XCTAssertEqual(columns[1].kind, MADQueryValueKindInteger);
	XCTAssertEqual(columns[2].kind, MADQueryValueKindNumber);
	XCTAssertEqual(columns[2].scale, 2);
	XCTAssertEqual(columns[3].kind, MADQueryValueKindText);
	XCTAssertEqual(columns[4].kind, MADQueryValueKindBoolean);
	XCTAssertEqual(columns[5].kind, MADQueryValueKindDate);
	XCTAssertEqual(columns[6].kind, MADQueryValueKindTime);
	XCTAssertEqual(columns[7].kind, MADQueryValueKindTimestamp);
	XCTAssertEqual(columns[8].kind, MADQueryValueKindTimestamp);
	XCTAssertEqual(columns[9].kind, MADQueryValueKindText);
	NSArray *sourceRow = sourceResult.rows.firstObject;
	XCTAssertEqualObjects(sourceRow[0], @"K-3");
	XCTAssertEqualObjects(sourceRow[1], @3);
	XCTAssertEqualObjects(sourceRow[2], @"12.50");
	XCTAssertEqualObjects(sourceRow[3], @"K-3");
	XCTAssertEqualObjects(sourceRow[4], @YES);
	XCTAssertEqualObjects(sourceRow[5], @"2026-02-28");
	XCTAssertEqualObjects(sourceRow[6], @"23:59:59.125");
	XCTAssertEqualObjects(sourceRow[7], @"2026-02-28T23:59:59");
	XCTAssertEqualObjects(sourceRow[8], @"2026-02-28T23:59:59+05:30");
	XCTAssertEqualObjects(sourceRow[9], [NSNull null]);

	// The same values through local SQLite execution with a nested derived relation.
	NSString *localProgram =
		@"PARAMETER amount DECIMAL(12, 2);\n"
		@"PARAMETER code TEXT;\n"
		@"PARAMETER flag BOOLEAN;\n"
		@"PARAMETER note TEXT NULL;\n"
		@"SELECT x.OrderCode AS OrderCode, :amount AS Amount, :code AS Code, :flag AS Flag, :note AS Note "
		@"FROM (SELECT o.OrderId AS OrderId, o.OrderCode AS OrderCode FROM alpha.Orders AS o) AS x "
		@"WHERE x.OrderId = 3 AND :code = x.OrderCode ORDER BY x.OrderCode ASC;";
	MADQLTestProvider *localProvider = [[MADQLTestProvider alloc] init];
	localProvider.urls = urls;
	MADQLExecutionOptions *localOptions = [[MADQLExecutionOptions alloc] init];
	localOptions.parameterValues = @{ @"amount": @"12.5", @"code": @"K-3", @"flag": @NO, @"note": [NSNull null] };
	error = nil;
	MADQueryResult *localResult = MADQLExecuteProgramText(localProgram, urls, localProvider, localOptions, &error);
	XCTAssertNotNil(localResult, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual(localResult.rowCount, 1u);
	NSArray *localRow = localResult.rows.firstObject;
	XCTAssertEqualObjects(localRow[0], @"K-3");
	XCTAssertEqualObjects(localRow[1], @"12.50");
	XCTAssertEqualObjects(localRow[2], @"K-3");
	XCTAssertEqualObjects(localRow[3], @NO);
	XCTAssertEqualObjects(localRow[4], [NSNull null]);

	// Repeated references and BETWEEN over exact decimals.
	MADQLTestProvider *rangeProvider = [[MADQLTestProvider alloc] init];
	rangeProvider.urls = urls;
	MADQLExecutionOptions *rangeOptions = [[MADQLExecutionOptions alloc] init];
	rangeOptions.parameterValues = @{ @"low": @"25.0", @"high": @"50.00", @"tag": @"same" };
	error = nil;
	MADQueryResult *rangeResult = MADQLExecuteProgramText(
		@"PARAMETER low DECIMAL(12, 2); PARAMETER high DECIMAL(12, 2); PARAMETER tag TEXT; "
		@"SELECT l.Item AS Item, l.LineTotal AS LineTotal FROM alpha.Lines AS l "
		@"WHERE l.LineTotal BETWEEN :low AND :high AND :tag = :tag ORDER BY l.Item ASC;",
		urls, rangeProvider, rangeOptions, &error);
	XCTAssertNotNil(rangeResult, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqualObjects(MADQLRowStringsInOrder(rangeResult),
						  (@[ @"Bolt|50.00", @"Gasket|25.00", @"Washer|30.00" ]));

	// Explicit NULL on a nullable declaration and IS NULL on a bound value.
	MADQLTestProvider *nullProvider = [[MADQLTestProvider alloc] init];
	nullProvider.urls = urls;
	MADQLExecutionOptions *nullOptions = [[MADQLExecutionOptions alloc] init];
	nullOptions.parameterValues = @{ @"note": [NSNull null] };
	error = nil;
	MADQueryResult *nullResult = MADQLExecuteProgramText(
		@"PARAMETER note TEXT NULL; SELECT o.OrderCode AS OrderCode, :note AS Note "
		@"FROM alpha.Orders AS o WHERE :note IS NULL ORDER BY o.OrderCode ASC;",
		urls, nullProvider, nullOptions, &error);
	XCTAssertNotNil(nullResult, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual(nullResult.rowCount, 5u);
	for (NSArray *row in nullResult.rows) {
		XCTAssertEqualObjects(row[1], [NSNull null]);
	}
	MADQLTestProvider *noMatchProvider = [[MADQLTestProvider alloc] init];
	noMatchProvider.urls = urls;
	MADQLExecutionOptions *noMatchOptions = [[MADQLExecutionOptions alloc] init];
	noMatchOptions.parameterValues = @{ @"note": @"present" };
	error = nil;
	MADQueryResult *noMatch = MADQLExecuteProgramText(
		@"PARAMETER note TEXT NULL; SELECT o.OrderCode AS OrderCode FROM alpha.Orders AS o WHERE :note IS NULL;",
		urls, noMatchProvider, noMatchOptions, &error);
	XCTAssertNotNil(noMatch, @"%@", error);
	XCTAssertEqual(noMatch.rowCount, 0u);

	// Validation failures happen before any source connection opens.
	NSArray<NSDictionary *> *failures = @[
		@{ @"values": @{ @"i": @1 }, @"code": @"E_BINDING", @"reason": @"missing_parameter" },
		@{ @"values": @{ @"i": @1, @"amount": @"1.00", @"code": @"K-1", @"flag": @YES, @"day": @"2026-01-01", @"at": @"00:00:00", @"ts": @"2026-01-01T00:00:00", @"tz": @"2026-01-01T00:00:00Z", @"note": [NSNull null], @"other": @1 }, @"code": @"E_BINDING", @"reason": @"unknown_parameter" },
		@{ @"values": @{ @"i": @"1", @"amount": @"1.00", @"code": @"K-1", @"flag": @YES, @"day": @"2026-01-01", @"at": @"00:00:00", @"ts": @"2026-01-01T00:00:00", @"tz": @"2026-01-01T00:00:00Z", @"note": [NSNull null] }, @"code": @"E_TYPE", @"reason": @"type_mismatch" },
		@{ @"values": @{ @"i": @1, @"amount": @"1.234", @"code": @"K-1", @"flag": @YES, @"day": @"2026-01-01", @"at": @"00:00:00", @"ts": @"2026-01-01T00:00:00", @"tz": @"2026-01-01T00:00:00Z", @"note": [NSNull null] }, @"code": @"E_UNREPRESENTABLE", @"reason": @"numeric_loss" },
		@{ @"values": @{ @"i": @1, @"amount": @"10000000000.00", @"code": @"K-1", @"flag": @YES, @"day": @"2026-01-01", @"at": @"00:00:00", @"ts": @"2026-01-01T00:00:00", @"tz": @"2026-01-01T00:00:00Z", @"note": [NSNull null] }, @"code": @"E_UNREPRESENTABLE", @"reason": @"numeric_loss" },
		@{ @"values": @{ @"i": @1, @"amount": [NSNull null], @"code": @"K-1", @"flag": @YES, @"day": @"2026-01-01", @"at": @"00:00:00", @"ts": @"2026-01-01T00:00:00", @"tz": @"2026-01-01T00:00:00Z", @"note": [NSNull null] }, @"code": @"E_TYPE", @"reason": @"null_not_allowed" },
		@{ @"values": @{ @"i": @1, @"amount": @"1.00", @"code": @"K-1", @"flag": @YES, @"day": @"2026-02-30", @"at": @"00:00:00", @"ts": @"2026-01-01T00:00:00", @"tz": @"2026-01-01T00:00:00Z", @"note": [NSNull null] }, @"code": @"E_TYPE", @"reason": @"invalid_temporal_value" },
		@{ @"values": @{ @"i": @1, @"amount": @"1.00", @"code": @"K-1", @"flag": @1, @"day": @"2026-01-01", @"at": @"00:00:00", @"ts": @"2026-01-01T00:00:00", @"tz": @"2026-01-01T00:00:00Z", @"note": [NSNull null] }, @"code": @"E_TYPE", @"reason": @"type_mismatch" },
	];
	for (NSDictionary *expectation in failures) {
		MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
		provider.urls = urls;
		MADQLExecutionOptions *options = [[MADQLExecutionOptions alloc] init];
		options.parameterValues = expectation[@"values"];
		NSError *failure = nil;
		MADQueryResult *result = MADQLExecuteProgramText(typesProgram, urls, provider, options, &failure);
		XCTAssertNil(result);
		XCTAssertNotNil(failure);
		XCTAssertEqualObjects(failure.domain, MADQLErrorDomain);
		XCTAssertEqualObjects(failure.userInfo[MADQLDiagnosticCodeErrorKey], expectation[@"code"], @"%@", expectation);
		XCTAssertEqualObjects(failure.userInfo[MADQLReasonErrorKey], expectation[@"reason"], @"%@", expectation);
		XCTAssertEqual(provider.connectionCalls, 0u, @"validation must precede any source connection");
	}

	// Execution trace SQL is redacted: it shows a placeholder, never the value.
	MADQLStatement *statement = MADQLParseExpectSuccess(
		@"PARAMETER code TEXT; SELECT o.OrderCode AS OrderCode FROM alpha.Orders AS o "
		@"WHERE o.OrderCode = :code ORDER BY o.OrderCode ASC;");
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLBindingsForSources(urls);
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: statement bindings: bindings catalog: nil];
	XCTAssertTrue(bound.succeeded, @"%@", bound.diagnostics);
	MADQLTestProvider *traceProvider = [[MADQLTestProvider alloc] init];
	traceProvider.urls = urls;
	MADQLExecutionOptions *traceOptions = [[MADQLExecutionOptions alloc] init];
	traceOptions.parameterValues = @{ @"code": @"K-3-secret" };
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithBoundStatement: bound
																	bindings: bindings
																	provider: traceProvider
																	 options: traceOptions];
	error = nil;
	MADQueryResult *traceResult = [executor executeWithError: &error];
	XCTAssertNotNil(traceResult, @"%@", error);
	XCTAssertEqual(traceResult.rowCount, 0u);
	// The source SQL contains the placeholder and no bound value.
	MADQLExecutionRecord *sourceRecord = nil;
	for (MADQLExecutionRecord *record in executor.executionTrace) {
		if (record.sourceSQL.length > 0) { sourceRecord = record; break; }
	}
	XCTAssertNotNil(sourceRecord);
	XCTAssertTrue([sourceRecord.sourceSQL rangeOfString: @"?"].location != NSNotFound);
	XCTAssertTrue([sourceRecord.sourceSQL rangeOfString: @"K-3-secret"].location == NSNotFound);
}

- (void)testExecutorLargeStreamingAndEmptyVersusNullValues {
	NSDictionary<NSString *, NSURL *> *urls = MADQLBigFixture(3000, @"big-stream.sqlite3");
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = urls;
	NSError *error = nil;
	MADQueryResult *result = MADQLExecuteProgramText(
		@"SELECT a.id AS id, a.label AS label FROM big.Big AS a ORDER BY a.id ASC;",
		urls, provider, nil, &error);
	XCTAssertNotNil(result, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual(result.rowCount, 3000u);
	XCTAssertEqual(result.returned, 3000u);
	NSArray *first = [result rowAtIndex: 0];
	XCTAssertNotNil(first);
	XCTAssertEqualObjects(first[0], @1);
	XCTAssertEqualObjects(first[1], @"row-1");
	NSArray *last = [result rowAtIndex: 2999];
	XCTAssertEqualObjects(last[0], @3000);
	XCTAssertEqualObjects(last[1], @"row-3000");
	XCTAssertNil([result rowAtIndex: 3000]);
	XCTAssertEqual(result.rows.count, 3000u);

	NSURL *emptyURL = MADQLCreateSQLiteFile(@"empty-null.sqlite3", @[
		@"CREATE TABLE V(id INTEGER, txt TEXT, note TEXT);",
		@"INSERT INTO V VALUES (1, '', 'first'), (2, NULL, 'second'), (3, '', ''), (4, 'x', NULL);",
	]);
	NSDictionary<NSString *, NSURL *> *emptyURLs = @{ @"alpha": emptyURL };
	MADQLTestProvider *emptyProvider = [[MADQLTestProvider alloc] init];
	emptyProvider.urls = emptyURLs;
	error = nil;
	MADQueryResult *values = MADQLExecuteProgramText(
		@"SELECT v.id AS id, v.txt AS txt, v.note AS note FROM alpha.V AS v ORDER BY v.id ASC;",
		emptyURLs, emptyProvider, nil, &error);
	XCTAssertNotNil(values, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual(values.rowCount, 4u);
	XCTAssertEqualObjects(values.rows[0][1], @"");
	XCTAssertEqualObjects(values.rows[0][2], @"first");
	XCTAssertEqualObjects(values.rows[1][1], [NSNull null]);
	XCTAssertEqualObjects(values.rows[1][2], @"second");
	XCTAssertEqualObjects(values.rows[2][1], @"");
	XCTAssertEqualObjects(values.rows[2][2], @"");
	XCTAssertEqualObjects(values.rows[3][1], @"x");
	XCTAssertEqualObjects(values.rows[3][2], [NSNull null]);
	NSURL *badURL = MADQLCreateSQLiteFile(@"bad-numeric.sqlite3", @[
		@"CREATE TABLE B(id INTEGER, amount NUMERIC(12, 2));",
		@"INSERT INTO B VALUES (1, 'not-a-number');",
	]);
	NSDictionary<NSString *, NSURL *> *badURLs = @{ @"alpha": badURL };
	MADQLTestProvider *badProvider = [[MADQLTestProvider alloc] init];
	badProvider.urls = badURLs;
	error = nil;
	MADQueryResult *badResult = MADQLExecuteProgramText(
		@"SELECT b.amount AS amount FROM alpha.B AS b ORDER BY b.id ASC;",
		badURLs, badProvider, nil, &error);
	XCTAssertNil(badResult, @"malformed numeric source text must not become a plausible decimal");
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADQLErrorDomain);
	XCTAssertEqual(error.code, MADQLErrorUnrepresentable);
	XCTAssertEqualObjects(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_UNREPRESENTABLE");
	XCTAssertEqualObjects(error.userInfo[MADQLReasonErrorKey], @"numeric_loss");
}


- (void)testExecutorGroupBySumExactDecimals {
	NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = urls;
	NSError *error = nil;
	MADQueryResult *result = MADQLExecuteProgramText(
		@"SELECT o.OrderCode, SUM(l.LineTotal) AS Total "
		@"FROM alpha.Orders AS o INNER JOIN alpha.Lines AS l ON o.OrderId = l.OrderId "
		@"GROUP BY o.OrderCode ORDER BY o.OrderCode ASC;",
		urls, provider, nil, &error);
	XCTAssertNotNil(result, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual(result.rowCount, 5u);
	XCTAssertEqualObjects(MADQLColumnKeys(result), (@[ @"OrderCode", @"Total" ]));
	XCTAssertEqual(result.columns[0].kind, MADQueryValueKindText);
	XCTAssertEqual(result.columns[1].kind, MADQueryValueKindNumber);
	XCTAssertEqual(result.columns[1].scale, 2);
	XCTAssertEqualObjects(MADQLRowStringsInOrder(result), (@[
		@"K-1|200.00",
		@"K-2|25.00",
		@"K-3|15.00",
		@"K-4|5.00",
		@"K-5|7.00",
	]));
}

- (void)testExecutorQuotedAndUnaliasedQualifiedIdentifiers {
	NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
	NSError *error = nil;
	MADQLTestProvider *qualifiedProvider = [[MADQLTestProvider alloc] init];
	qualifiedProvider.urls = urls;
	MADQueryResult *qualified = MADQLExecuteProgramText(
		@"SELECT alpha.Orders.OrderCode FROM alpha.Orders ORDER BY alpha.Orders.OrderCode ASC;",
		urls, qualifiedProvider, nil, &error);
	XCTAssertNotNil(qualified, @"%@", error);
	XCTAssertEqual(qualified.columns.count, 1u);
	XCTAssertEqualObjects(qualified.columns[0].key, @"OrderCode");
	XCTAssertEqual(qualified.columns[0].kind, MADQueryValueKindText);
	XCTAssertEqual(qualified.rowCount, 5u);
	XCTAssertEqualObjects(MADQLRowStringsInOrder(qualified),
						  (@[ @"K-1", @"K-2", @"K-3", @"K-4", @"K-5" ]));

	MADQLTestProvider *quotedProvider = [[MADQLTestProvider alloc] init];
	quotedProvider.urls = urls;
	error = nil;
	MADQueryResult *quoted = MADQLExecuteProgramText(
		@"SELECT q.\"total.amount\" AS amount, q.\"select\" AS \"select\" "
		@"FROM alpha.\"Order.Table\" AS q;",
		urls, quotedProvider, nil, &error);
	XCTAssertNotNil(quoted, @"%@", error);
	XCTAssertEqual(quoted.columns.count, 2u);
	XCTAssertEqualObjects(MADQLColumnKeys(quoted), (@[ @"amount", @"select" ]));
	XCTAssertEqual(quoted.columns[0].kind, MADQueryValueKindNumber);
	XCTAssertEqual(quoted.columns[0].scale, 2);
	XCTAssertEqual(quoted.columns[1].kind, MADQueryValueKindText);
	XCTAssertEqual(quoted.rowCount, 1u);
	XCTAssertTrue([quoted.rows[0][0] isKindOfClass: [NSString class]]);
	XCTAssertEqualObjects(quoted.rows[0][0], @"12.50");
	XCTAssertEqualObjects(quoted.rows[0][1], @"yes");
}

- (void)testExecutorPaging {
	NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = urls;
	MADQLExecutionOptions *options = [[MADQLExecutionOptions alloc] init];
	options.pageOffset = 1;
	options.pageLimit = 2;
	NSError *error = nil;
	MADQueryResult *result = MADQLExecuteProgramText(
		@"SELECT o.OrderCode, o.AccountId FROM alpha.Orders AS o ORDER BY o.OrderCode ASC;",
		urls, provider, options, &error);
	XCTAssertNotNil(result, @"%@", error);
	XCTAssertEqual(result.rowCount, 5u);
	XCTAssertEqual(result.returned, 2u);
	XCTAssertEqual(result.rows.count, 2u);
	XCTAssertEqualObjects(MADQLColumnKeys(result), (@[ @"OrderCode", @"AccountId" ]));
	XCTAssertEqualObjects(MADQLRowStringsInOrder(result), (@[ @"K-2|100", @"K-3|200" ]));

	MADQLExecutionOptions *tailOptions = [[MADQLExecutionOptions alloc] init];
	tailOptions.pageOffset = 4;
	tailOptions.pageLimit = 10;
	error = nil;
	MADQueryResult *tail = MADQLExecuteProgramText(
		@"SELECT o.OrderCode, o.AccountId FROM alpha.Orders AS o ORDER BY o.OrderCode ASC;",
		urls, provider, tailOptions, &error);
	XCTAssertNotNil(tail, @"%@", error);
	XCTAssertEqual(tail.rowCount, 5u);
	XCTAssertEqual(tail.rows.count, 1u);
	XCTAssertEqualObjects(MADQLRowStringsInOrder(tail), (@[ @"K-5|400" ]));
}

- (void)testExecutorBlockingLocalQueryCancellationAndTimeout {
	NSString *blockingQuery =
		@"SELECT COUNT(*) AS Total FROM "
		@"(SELECT id FROM big.Big) AS a "
		@"INNER JOIN (SELECT id FROM big.Big) AS b ON a.id <= b.id "
		@"INNER JOIN (SELECT id FROM big.Big) AS c ON b.id <= c.id;";

	NSError *error = nil;
	NSDictionary<NSString *, NSURL *> *smallURLs = MADQLBigFixture(80, @"big-small.sqlite3");
	MADQLTestProvider *smallProvider = [[MADQLTestProvider alloc] init];
	smallProvider.urls = smallURLs;
	NSSet<NSString *> *before = MADQLTemporaryEntryNames();
	MADQueryResult *smallResult = MADQLExecuteProgramText(blockingQuery, smallURLs, smallProvider, nil, &error);
	XCTAssertNotNil(smallResult, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual(smallResult.rowCount, 1u);
	XCTAssertEqualObjects(MADQLColumnKeys(smallResult), (@[ @"Total" ]));
	XCTAssertEqualObjects(smallResult.rows[0][0], @(88560));
	NSSet<NSString *> *after = MADQLTemporaryEntryNames();
	for (NSString *name in MADQLNewTemporaryEntryNames(before, after)) {
		XCTAssertFalse([name hasPrefix: @"mad-run-"], @"the workspace directory was removed: %@", name);
	}

	NSDictionary<NSString *, NSURL *> *urls = MADQLBigFixture(1200, @"big-slow.sqlite3");
	MADQLStatement *statement = MADQLParseExpectSuccess(blockingQuery);
	XCTAssertNotNil(statement);
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLBindingsForSources(urls);
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: statement bindings: bindings catalog: nil];
	XCTAssertTrue(bound.succeeded, @"%@", bound.diagnostics);

	// Cancellation requested after the source nodes have materialized and just
	// before the blocking local aggregate's sqlite3_step: the statement then
	// runs with the request pending, so a pre-step sqlite3_interrupt is cleared
	// by SQLite and only a monitor that keeps interrupting the active step stops
	// the query promptly.
	MADQLExecutionOptions *cancelOptions = [[MADQLExecutionOptions alloc] init];
	MADQLTestProvider *cancelProvider = [[MADQLTestProvider alloc] init];
	cancelProvider.urls = urls;
	MADQLExecutor *cancelExecutor = [[MADQLExecutor alloc] initWithBoundStatement: bound
																		   bindings: bindings
																		   provider: cancelProvider
																			options: cancelOptions];
	__block BOOL enteredLocalStep = NO;
	__block NSTimeInterval cancelRequestedAt = 0;
	[cancelExecutor setTestingLocalSQLWillStepBlock: ^{
		enteredLocalStep = YES;
		[cancelOptions cancel];
		cancelRequestedAt = MADQLTestMonotonicTime();
	}];
	before = MADQLTemporaryEntryNames();
	error = nil;
	MADQueryResult *cancelled = [cancelExecutor executeWithError: &error];
	NSTimeInterval cancelElapsed = enteredLocalStep ? MADQLTestMonotonicTime() - cancelRequestedAt : NAN;
	after = MADQLTemporaryEntryNames();
	XCTAssertTrue(enteredLocalStep, @"the cancellation was requested during the local query");
	XCTAssertNil(cancelled, @"the cancelled blocking local query returns no result");
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADQLErrorDomain);
	XCTAssertEqual(error.code, MADQLErrorCancelled);
	XCTAssertEqualObjects(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_CANCELLED");
	XCTAssertLessThan(cancelElapsed, 2.0, @"cancellation stopped the blocking local query promptly");
	for (NSString *name in MADQLNewTemporaryEntryNames(before, after)) {
		XCTAssertFalse([name hasPrefix: @"mad-run-"], @"the cancelled workspace directory was removed: %@", name);
	}

	// Immediate retry on a fresh source fixture after a cancelled run succeeds
	// and is not hit by a late interrupt from the previous run.
	MADQLTestProvider *retryProvider = [[MADQLTestProvider alloc] init];
	retryProvider.urls = smallURLs;
	before = MADQLTemporaryEntryNames();
	error = nil;
	MADQueryResult *retried = MADQLExecuteProgramText(blockingQuery, smallURLs, retryProvider, nil, &error);
	XCTAssertNotNil(retried, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqualObjects(retried.rows[0][0], @(88560));
	after = MADQLTemporaryEntryNames();
	for (NSString *name in MADQLNewTemporaryEntryNames(before, after)) {
		XCTAssertFalse([name hasPrefix: @"mad-run-"], @"the retry workspace directory was removed: %@", name);
	}

	// Timeout expiry around the local statement: SQLite clears a pending
	// interrupt when the step begins, so the monitor must deliver a fresh
	// interrupt while the expensive join is actually running.  Preparation runs
	// before the local statement is ready; a generous pre-arm budget keeps setup
	// from consuming the 0.5 s deadline, which is armed when the step is ready.
	MADQLExecutionOptions *timeoutOptions = [[MADQLExecutionOptions alloc] init];
	timeoutOptions.timeout = 3600.0;
	MADQLTestProvider *timeoutProvider = [[MADQLTestProvider alloc] init];
	timeoutProvider.urls = urls;
	MADQLExecutor *timeoutExecutor = [[MADQLExecutor alloc] initWithBoundStatement: bound
																			 bindings: bindings
																			 provider: timeoutProvider
																			  options: timeoutOptions];
	__block BOOL enteredTimeoutStep = NO;
	__block NSTimeInterval timeoutHookReturnedAt = 0;
	NSTimeInterval timeoutStart = MADQLTestMonotonicTime();
	[timeoutExecutor setTestingLocalSQLWillStepBlock: ^{
		enteredTimeoutStep = YES;
		[timeoutExecutor testingArmTimeoutWithDuration: 0.5];
		NSTimeInterval target = MADQLTestMonotonicTime() + 0.55;
		while (MADQLTestMonotonicTime() < target) {
			[NSThread sleepForTimeInterval: 0.002];
		}
		timeoutHookReturnedAt = MADQLTestMonotonicTime();
	}];
	before = MADQLTemporaryEntryNames();
	error = nil;
	MADQueryResult *timedOut = [timeoutExecutor executeWithError: &error];
	NSTimeInterval timeoutAfterHook = (enteredTimeoutStep && timeoutHookReturnedAt > 0)
		? MADQLTestMonotonicTime() - timeoutHookReturnedAt : NAN;
	NSTimeInterval timeoutElapsed = MADQLTestMonotonicTime() - timeoutStart;
	after = MADQLTemporaryEntryNames();
	XCTAssertTrue(enteredTimeoutStep, @"the timeout expired around the local query");
	XCTAssertNil(timedOut, @"the timed-out blocking local query returns no result");
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADQLErrorDomain);
	XCTAssertEqual(error.code, MADQLErrorTimeout);
	XCTAssertEqualObjects(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_TIMEOUT");
	XCTAssertLessThan(timeoutAfterHook, 2.0, @"the timeout stopped the blocking local query promptly");
	XCTAssertLessThan(timeoutElapsed, 5.0, @"the timeout stopped the blocking local query promptly");
	for (NSString *name in MADQLNewTemporaryEntryNames(before, after)) {
		XCTAssertFalse([name hasPrefix: @"mad-run-"], @"the timed-out workspace directory was removed: %@", name);
	}
}

- (void)testExecutorSourceQueryCancellationDuringSQLiteStep {
	MADQLTestProbeReset();
	[MADDatabaseDriverRegistry registerDriverClass: [MADQLTestCountingConnection class]];
	NSDictionary<NSString *, NSURL *> *urls = MADQLProbeBigFixture(300, @"big-probe.sqlite3");
	MADQLExecutionOptions *options = [[MADQLExecutionOptions alloc] init];
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = urls;
	provider.countingConnections = YES;
	MADQLTestProbeCanceller *canceller = [[MADQLTestProbeCanceller alloc] init];
	canceller.options = options;
	[NSThread detachNewThreadSelector: @selector(run:) toTarget: canceller withObject: nil];
	NSSet<NSString *> *before = MADQLTemporaryEntryNames();
	NSError *error = nil;
	MADQueryResult *result = MADQLExecuteProgramText(
		@"SELECT COUNT(*) AS Total FROM "
		@"(SELECT id FROM big.Big) AS a "
		@"INNER JOIN (SELECT id FROM big.Big) AS b ON a.id <= b.id "
		@"INNER JOIN (SELECT id FROM big.Big) AS c ON b.id <= c.id;",
		urls, provider, options, &error);
	NSSet<NSString *> *after = MADQLTemporaryEntryNames();
	BOOL probeCompleted = [canceller waitUntilCompletedWithTimeout: 2.0];
	XCTAssertTrue(MADQLTestProbeIsEntered(), @"the test SQLite function ran inside sqlite3_step");
	XCTAssertTrue(canceller.observedOperation, @"the cancellation was requested during SQLite execution");
	XCTAssertTrue(probeCompleted && canceller.completed, @"the probe canceller completed");
	XCTAssertNil(result, @"the cancelled source query returns no result");
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADQLErrorDomain);
	XCTAssertEqual(error.code, MADQLErrorCancelled);
	XCTAssertEqualObjects(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_CANCELLED");
	NSTimeInterval elapsed = MADQLTestMonotonicTime() - canceller.cancelRequestedAt;
	XCTAssertLessThan(elapsed, 2.0, @"the interrupt stopped the in-flight source statement promptly");
	for (NSString *name in MADQLNewTemporaryEntryNames(before, after)) {
		XCTAssertFalse([name hasPrefix: @"mad-run-"], @"the source-cancelled workspace directory was removed: %@", name);
	}
}

- (void)testExecutorLocalTimeoutDetectsIneffectiveInterrupt {
	NSString *blockingQuery =
		@"SELECT COUNT(*) AS Total FROM "
		@"(SELECT id FROM big.Big) AS a "
		@"INNER JOIN (SELECT id FROM big.Big) AS b ON a.id <= b.id "
		@"INNER JOIN (SELECT id FROM big.Big) AS c ON b.id <= c.id;";
	NSDictionary<NSString *, NSURL *> *urls = MADQLBigFixture(500, @"big-positive.sqlite3");
	MADQLStatement *statement = MADQLParseExpectSuccess(blockingQuery);
	XCTAssertNotNil(statement);
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLBindingsForSources(urls);
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: statement bindings: bindings catalog: nil];
	XCTAssertTrue(bound.succeeded, @"%@", bound.diagnostics);

	// Preparation (workspace, source materialization) precedes the local step and
	// can take longer than the measured deadline under load.  The deadline that
	// the interrupt test measures is armed deterministically at step readiness,
	// so readiness never races the deadline and hook timestamps stay set.
	MADQLExecutionOptions *timeoutOptions = [[MADQLExecutionOptions alloc] init];
	timeoutOptions.timeout = 3600.0;
	MADQLTestProvider *timeoutProvider = [[MADQLTestProvider alloc] init];
	timeoutProvider.urls = urls;
	MADQLExecutor *timeoutExecutor = [[MADQLExecutor alloc] initWithBoundStatement: bound
																			 bindings: bindings
																			 provider: timeoutProvider
																			  options: timeoutOptions];
	__block NSTimeInterval normalHookAt = 0;
	[timeoutExecutor setTestingLocalSQLWillStepBlock: ^{
		[timeoutExecutor testingArmTimeoutWithDuration: 0.5];
		NSTimeInterval target = MADQLTestMonotonicTime() + 0.55;
		while (MADQLTestMonotonicTime() < target) {
			[NSThread sleepForTimeInterval: 0.002];
		}
		normalHookAt = MADQLTestMonotonicTime();
	}];
	NSError *error = nil;
	MADQueryResult *normalTimeout = [timeoutExecutor executeWithError: &error];
	NSTimeInterval normalAfterHook = normalHookAt > 0 ? MADQLTestMonotonicTime() - normalHookAt : NAN;
	XCTAssertGreaterThan(normalHookAt, 0, @"the normal timeout reached the local sqlite3_step hook");
	XCTAssertNil(normalTimeout);
	XCTAssertEqual(error.code, MADQLErrorTimeout);

	// Positive control: with local interrupts deliberately suppressed, the
	// same timeout must take the full scan for the test to detect an
	// ineffective interrupt.
	MADQLExecutionOptions *suppressedOptions = [[MADQLExecutionOptions alloc] init];
	suppressedOptions.timeout = 3600.0;
	MADQLTestProvider *suppressedProvider = [[MADQLTestProvider alloc] init];
	suppressedProvider.urls = urls;
	MADQLExecutor *suppressedExecutor = [[MADQLExecutor alloc] initWithBoundStatement: bound
																				 bindings: bindings
																				 provider: suppressedProvider
																				  options: suppressedOptions];
	[suppressedExecutor setTestingSuppressLocalInterrupt: YES];
	__block NSTimeInterval suppressedHookAt = 0;
	[suppressedExecutor setTestingLocalSQLWillStepBlock: ^{
		[suppressedExecutor testingArmTimeoutWithDuration: 0.5];
		NSTimeInterval target = MADQLTestMonotonicTime() + 0.55;
		while (MADQLTestMonotonicTime() < target) {
			[NSThread sleepForTimeInterval: 0.002];
		}
		suppressedHookAt = MADQLTestMonotonicTime();
	}];
	error = nil;
	MADQueryResult *suppressedTimeout = [suppressedExecutor executeWithError: &error];
	NSTimeInterval suppressedAfterHook = suppressedHookAt > 0 ? MADQLTestMonotonicTime() - suppressedHookAt : NAN;
	XCTAssertGreaterThan(suppressedHookAt, 0, @"the positive control timeout reached the local sqlite3_step hook");
	XCTAssertNil(suppressedTimeout);
	XCTAssertEqual(error.code, MADQLErrorTimeout);
	XCTAssertGreaterThan(suppressedAfterHook, 0.2,
						 @"the positive control runs the full blocking scan without an interrupt");
	XCTAssertLessThan(normalAfterHook, suppressedAfterHook * 0.5,
					  @"the bounded-cancellation assertion detects an ineffective interrupt");
}

- (void)testExecutorTimeoutDeadlineIncludesPreparation {
	// Independent end-to-end deadline test: the production deadline starts at
	// execute entry and therefore includes workspace and source preparation.
	// A deterministic connection delay longer than the deadline must expire the
	// operation during preparation, before the local statement is ready.
	NSString *blockingQuery =
		@"SELECT COUNT(*) AS Total FROM "
		@"(SELECT id FROM big.Big) AS a "
		@"INNER JOIN (SELECT id FROM big.Big) AS b ON a.id <= b.id "
		@"INNER JOIN (SELECT id FROM big.Big) AS c ON b.id <= c.id;";
	NSDictionary<NSString *, NSURL *> *urls = MADQLBigFixture(500, @"big-timeout-preparation.sqlite3");
	MADQLStatement *statement = MADQLParseExpectSuccess(blockingQuery);
	XCTAssertNotNil(statement);
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLBindingsForSources(urls);
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: statement bindings: bindings catalog: nil];
	XCTAssertTrue(bound.succeeded, @"%@", bound.diagnostics);
	MADQLExecutionOptions *timeoutOptions = [[MADQLExecutionOptions alloc] init];
	timeoutOptions.timeout = 0.15;
	MADQLTestProvider *timeoutProvider = [[MADQLTestProvider alloc] init];
	timeoutProvider.urls = urls;
	timeoutProvider.connectionDelay = 0.4;
	MADQLExecutor *timeoutExecutor = [[MADQLExecutor alloc] initWithBoundStatement: bound
																		 bindings: bindings
																		 provider: timeoutProvider
																		  options: timeoutOptions];
	__block BOOL reachedLocalStep = NO;
	[timeoutExecutor setTestingLocalSQLWillStepBlock: ^{
		reachedLocalStep = YES;
	}];
	NSTimeInterval start = MADQLTestMonotonicTime();
	NSError *error = nil;
	MADQueryResult *result = [timeoutExecutor executeWithError: &error];
	NSTimeInterval elapsed = MADQLTestMonotonicTime() - start;
	XCTAssertNil(result, @"an operation whose preparation exceeds the deadline returns no result");
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADQLErrorDomain);
	XCTAssertEqual(error.code, MADQLErrorTimeout);
	XCTAssertFalse(reachedLocalStep, @"the deadline expired during preparation before the local step");
	XCTAssertLessThan(elapsed, 5.0, @"the preparation deadline stopped the operation promptly");
}

- (void)testWorkspaceOwnershipObservationNegativeControl {
	[MADQLTestWorkspaceObserver install];
	NSFileManager *fileManager = [NSFileManager defaultManager];
	NSString *name = [NSString stringWithFormat: @"mad-run-%@", NSUUID.UUID.UUIDString];
	NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent: name];
	NSUInteger mark = [MADQLTestWorkspaceObserver mark];
	XCTAssertTrue([fileManager createDirectoryAtPath: path withIntermediateDirectories: NO attributes: nil error: NULL]);
	NSArray<NSString *> *created = [MADQLTestWorkspaceObserver createdPathsSinceMark: mark];
	XCTAssertTrue([created containsObject: path], @"the observer records workspace creation for this thread");
	XCTAssertFalse(MADQLWorkspacePathsAllRemoved(created, NULL), @"negative control: a retained workspace is detected as a leak");
	XCTAssertTrue([fileManager removeItemAtPath: path error: NULL]);
	XCTAssertTrue(MADQLWorkspacePathsAllRemoved(created, NULL), @"removing the workspace clears the leak detection");
}

static NSArray<NSString *> *MADQLWorkspaceConcurrentRunRounds(void) {
	[MADQLTestWorkspaceObserver install];
	const NSUInteger workerCount = 8;
	const NSUInteger rounds = 8;
	NSString *query = @"SELECT a.id AS id, a.label AS label FROM big.Big AS a ORDER BY a.id ASC;";
	NSMutableArray<NSDictionary<NSString *, NSURL *> *> *workerURLs =
		[NSMutableArray arrayWithCapacity: workerCount];
	for (NSUInteger index = 0; index < workerCount; index++) {
		[workerURLs addObject: MADQLWorkspaceFixture(index, [NSString stringWithFormat: @"workspace-observation-%lu.sqlite3",
																			 (unsigned long)index])];
	}
	NSMutableArray<NSString *> *failures = [NSMutableArray array];
	dispatch_queue_t queue = dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0);
	for (NSUInteger round = 0; round < rounds; round++) {
		NSMutableArray<MADQLTestWorkspaceConcurrentWorker *> *workers =
			[NSMutableArray arrayWithCapacity: workerCount];
		for (NSUInteger index = 0; index < workerCount; index++) {
			MADQLTestWorkspaceConcurrentWorker *worker = [[MADQLTestWorkspaceConcurrentWorker alloc] init];
			worker.query = query;
			worker.urls = workerURLs[index];
			worker.workerIndex = index;
			worker.expectedRowCount = MADQLWorkspaceFixtureRowCount(index);
			[workers addObject: worker];
		}
		dispatch_group_t group = dispatch_group_create();
		for (NSUInteger index = 0; index < workerCount; index++) {
			MADQLTestWorkspaceConcurrentWorker *worker = workers[index];
			dispatch_group_async(group, queue, ^{
				[worker run: nil];
			});
		}
		long waitResult = dispatch_group_wait(group,
			dispatch_time(DISPATCH_TIME_NOW, (int64_t)(30 * NSEC_PER_SEC)));
		if (waitResult != 0) {
			[failures addObject: [NSString stringWithFormat: @"round %lu workers timed out",
								  (unsigned long)round]];
			break;
		}
		for (MADQLTestWorkspaceConcurrentWorker *worker in workers) {
			if (![worker isFinished]) {
				[failures addObject: [NSString stringWithFormat: @"round %lu worker %lu reported before cleanup completion",
								  (unsigned long)round, (unsigned long)worker.workerIndex]];
			}
			if (![worker isSucceeded]) {
				[failures addObject: [NSString stringWithFormat: @"round %lu: %@",
								  (unsigned long)round, [worker failureMessage] ?: @"unknown"]];
			}
		}
		if (failures.count > 0) break;
	}
	return failures;
}

- (void)testWorkspaceOwnershipIsolatesRepeatedConcurrentExecutions {
	NSArray<NSString *> *failures = MADQLWorkspaceConcurrentRunRounds();
	XCTAssertEqual(failures.count, (NSUInteger)0, @"repeated concurrent workspace ownership failures: %@", failures);
}

- (void)testExecutorMaterializedSourceCacheBoundary {
	NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
	[MADDatabaseDriverRegistry registerDriverClass: [MADQLTestCountingConnection class]];
	MADQLTestExecuteSQLCalls = 0;
	MADQLTestRefuseExecuteSQL = NO;
	MADQLTestRefuseAfterExecuteSQLCalls = 2;

	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = urls;
	provider.countingConnections = YES;
	provider.maximumConnectionCalls = 2;
	MADQLStatement *statement = MADQLParseExpectSuccess(MADQLExplicitProgram());
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLBindingsForSources(urls);
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: statement bindings: bindings catalog: nil];
	XCTAssertTrue(bound.succeeded, @"%@", bound.diagnostics);
	MADQLExecutor *executor = [[MADQLExecutor alloc] initWithBoundStatement: bound
																 bindings: bindings
																 provider: provider
																  options: nil];
	NSSet<NSString *> *before = MADQLTemporaryEntryNames();
	NSSet<NSString *> *beforeTemp = MADQLUnownedTemporaryEntryNames();
	NSError *error = nil;
	MADQueryResult *result = [executor executeWithError: &error];
	XCTAssertNotNil(result, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual(MADQLTestExecuteSQLCalls, 2u, @"the parent issues no further source reads");
	XCTAssertTrue(MADQLTestRefuseExecuteSQL, @"the driver refused every further source read");
	XCTAssertEqual(provider.connectionCalls, 2u);
	XCTAssertEqual(result.rowCount, 15u);
	XCTAssertEqualObjects(MADQLColumnKeys(result),
						  (@[ @"OrderCode", @"OrderDay", @"Item", @"Qty", @"LineTotal", @"Email", @"Body" ]));
	XCTAssertEqualObjects(MADQLSortedRowStrings(result), MADQLExpectedNestedRowsSorted());
	NSSet<NSString *> *after = MADQLTemporaryEntryNames();
	NSSet<NSString *> *afterTemp = MADQLUnownedTemporaryEntryNames();

	NSArray<MADQLExecutionRecord *> *trace = executor.executionTrace;
	XCTAssertEqual(trace.count, 3u);
	NSUInteger sourceReadsTotal = 0;
	for (MADQLExecutionRecord *record in trace) {
		XCTAssertTrue(record.executed);
		if ([record.nodeID isEqualToString: bound.rootNodeID]) {
			XCTAssertEqual(record.nodeKind, MADQLBoundNodeKindLocal);
			XCTAssertEqual(record.sourceReads, 0u);
			XCTAssertEqual(record.rowsMaterialized, 15u);
		} else {
			XCTAssertNotEqual(record.nodeKind, MADQLBoundNodeKindLocal);
			XCTAssertEqual(record.sourceReads, 1u);
			XCTAssertGreaterThan(record.rowsMaterialized, 0u);
			sourceReadsTotal += record.sourceReads;
		}
	}
	XCTAssertEqual(sourceReadsTotal, 2u);
	for (NSString *name in MADQLNewTemporaryEntryNames(before, after)) {
		XCTAssertFalse([name hasPrefix: @"mad-run-"], @"the workspace directory was removed: %@", name);
	}
	for (NSString *name in MADQLNewTemporaryEntryNames(beforeTemp, afterTemp)) {
		NSString *extension = name.pathExtension.lowercaseString;
		XCTAssertFalse([extension isEqualToString: @"maddb"] ||
					   [extension isEqualToString: @"mdcache"] ||
					   [extension isEqualToString: @"mad"],
					   @"the standalone MADQL run published no cache file: %@", name);
	}

	// A source read after the refusal is enabled fails with a source error naming
	// the source and the node.
	MADQLTestExecuteSQLCalls = 0;
	MADQLTestProvider *refusalProvider = [[MADQLTestProvider alloc] init];
	refusalProvider.urls = urls;
	refusalProvider.countingConnections = YES;
	error = nil;
	MADQueryResult *refused = MADQLExecuteProgramText(
		@"SELECT o.OrderCode FROM alpha.Orders AS o ORDER BY o.OrderCode ASC;",
		urls, refusalProvider, nil, &error);
	XCTAssertNil(refused);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADQLErrorDomain);
	XCTAssertEqual(error.code, MADQLErrorSource);
	XCTAssertEqualObjects(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_SOURCE");
	XCTAssertEqualObjects(error.userInfo[MADQLSourceNameErrorKey], @"alpha");
	XCTAssertNotNil(error.userInfo[MADQLQuerySymbolErrorKey]);
	XCTAssertTrue([error.localizedDescription containsString: @"refused a source read"]);
	XCTAssertEqual(MADQLTestExecuteSQLCalls, 1u);
	XCTAssertEqual(refusalProvider.connectionCalls, 1u);

	// A provider-level connection refusal is a source error naming its source too.
	MADQLTestProvider *connectRefusal = [[MADQLTestProvider alloc] init];
	connectRefusal.urls = urls;
	connectRefusal.refuseConnections = YES;
	error = nil;
	MADQueryResult *connectRefused = MADQLExecuteProgramText(
		@"SELECT o.OrderCode FROM alpha.Orders AS o;",
		urls, connectRefusal, nil, &error);
	XCTAssertNil(connectRefused);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADQLErrorDomain);
	XCTAssertEqual(error.code, MADQLErrorSource);
	XCTAssertEqualObjects(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_SOURCE");
	XCTAssertEqualObjects(error.userInfo[MADQLSourceNameErrorKey], @"alpha");
	XCTAssertTrue([error.localizedDescription containsString: @"connection refusal"]);
	XCTAssertEqual(connectRefusal.connectionCalls, 1u);

	MADQLTestRefuseAfterExecuteSQLCalls = 0;
	MADQLTestRefuseExecuteSQL = NO;
	MADQLTestExecuteSQLCalls = 0;
}

- (void)testExecutorWithSharedNodeExecutesOnce {
	NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
	NSString *sharedText =
		@"WITH Shared AS (SELECT o.OrderCode, o.AccountId FROM alpha.Orders AS o) "
		@"SELECT a.OrderCode AS LeftCode, b.OrderCode AS RightCode "
		@"FROM Shared AS a INNER JOIN Shared AS b ON a.AccountId = b.AccountId "
		@"ORDER BY a.OrderCode ASC, b.OrderCode ASC;";
	NSArray<NSString *> *expectedRows = @[
		@"K-1|K-1", @"K-1|K-2", @"K-2|K-1", @"K-2|K-2",
		@"K-3|K-3", @"K-4|K-4", @"K-5|K-5",
	];
	MADQLTestProvider *sharedProvider = [[MADQLTestProvider alloc] init];
	sharedProvider.urls = urls;
	MADQLStatement *sharedStatement = MADQLParseExpectSuccess(sharedText);
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLBindingsForSources(urls);
	MADQLBoundStatement *sharedBound = [MADQLBinder bindStatement: sharedStatement bindings: bindings catalog: nil];
	XCTAssertTrue(sharedBound.succeeded, @"%@", sharedBound.diagnostics);
	MADQLExecutor *sharedExecutor = [[MADQLExecutor alloc] initWithBoundStatement: sharedBound
																		bindings: bindings
																		provider: sharedProvider
																		 options: nil];
	NSError *error = nil;
	MADQueryResult *sharedResult = [sharedExecutor executeWithError: &error];
	XCTAssertNotNil(sharedResult, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqualObjects(MADQLColumnKeys(sharedResult), (@[ @"LeftCode", @"RightCode" ]));
	XCTAssertEqual(sharedResult.rowCount, 7u);
	XCTAssertEqualObjects(MADQLRowStringsInOrder(sharedResult), expectedRows);
	XCTAssertEqual(sharedProvider.connectionCalls, 1u);
	NSArray<MADQLExecutionRecord *> *sharedTrace = sharedExecutor.executionTrace;
	XCTAssertEqual(sharedTrace.count, 2u, @"one shared source node plus the local root");
	MADQLExecutionRecord *sharedSource = nil;
	NSUInteger sharedSourceReads = 0;
	for (MADQLExecutionRecord *record in sharedTrace) {
		if (record.nodeKind == MADQLBoundNodeKindLocal) continue;
		sharedSource = record;
		sharedSourceReads += record.sourceReads;
	}
	XCTAssertNotNil(sharedSource);
	XCTAssertEqual(sharedSourceReads, 1u);
	XCTAssertEqual(sharedSource.sourceReads, 1u);
	XCTAssertEqual(sharedSource.rowsMaterialized, 5u);
	XCTAssertTrue([sharedSource.nodeName caseInsensitiveCompare: @"Shared"] == NSOrderedSame,
				  @"the source node is Shared, got %@", sharedSource.nodeName);
	MADQLExecutionRecord *sharedRootRecord = sharedTrace.lastObject;
	XCTAssertEqual(sharedRootRecord.nodeKind, MADQLBoundNodeKindLocal);
	XCTAssertEqual(sharedRootRecord.sourceReads, 0u);
	XCTAssertEqual(sharedRootRecord.rowsMaterialized, 7u);

	NSString *separateText =
		@"SELECT a.OrderCode AS LeftCode, b.OrderCode AS RightCode "
		@"FROM (SELECT o.OrderCode, o.AccountId FROM alpha.Orders AS o) AS a "
		@"INNER JOIN (SELECT o.OrderCode, o.AccountId FROM alpha.Orders AS o) AS b "
		@"ON a.AccountId = b.AccountId "
		@"ORDER BY a.OrderCode ASC, b.OrderCode ASC;";
	MADQLTestProvider *separateProvider = [[MADQLTestProvider alloc] init];
	separateProvider.urls = urls;
	MADQLStatement *separateStatement = MADQLParseExpectSuccess(separateText);
	MADQLBoundStatement *separateBound = [MADQLBinder bindStatement: separateStatement bindings: bindings catalog: nil];
	XCTAssertTrue(separateBound.succeeded, @"%@", separateBound.diagnostics);
	MADQLExecutor *separateExecutor = [[MADQLExecutor alloc] initWithBoundStatement: separateBound
																		  bindings: bindings
																		  provider: separateProvider
																		   options: nil];
	error = nil;
	MADQueryResult *separateResult = [separateExecutor executeWithError: &error];
	XCTAssertNotNil(separateResult, @"%@", error);
	XCTAssertNil(error);
	XCTAssertEqual(separateResult.rowCount, 7u);
	XCTAssertEqualObjects(MADQLRowStringsInOrder(separateResult), expectedRows);
	NSArray<MADQLExecutionRecord *> *separateTrace = separateExecutor.executionTrace;
	XCTAssertEqual(separateTrace.count, 3u, @"two separately spelled derived subqueries plus the local root");
	NSUInteger separateSourceNodes = 0;
	NSUInteger separateSourceReads = 0;
	for (MADQLExecutionRecord *record in separateTrace) {
		if (record.nodeKind == MADQLBoundNodeKindLocal) continue;
		separateSourceNodes++;
		separateSourceReads += record.sourceReads;
		XCTAssertEqual(record.sourceReads, 1u);
		XCTAssertEqual(record.rowsMaterialized, 5u);
	}
	XCTAssertEqual(separateSourceNodes, 2u);
	XCTAssertEqual(separateSourceReads, 2u);
	MADQLExecutionRecord *separateRootRecord = separateTrace.lastObject;
	XCTAssertEqual(separateRootRecord.nodeKind, MADQLBoundNodeKindLocal);
	XCTAssertEqual(separateRootRecord.sourceReads, 0u);
	XCTAssertEqual(separateRootRecord.rowsMaterialized, 7u);
}


	- (void)testQueryStringAtScaleRoundsBinaryArtifacts {
		XCTAssertEqualObjects(MADQueryStringAtScale(@"1158.3799999999999", 2), @"1158.38");
		XCTAssertEqualObjects(MADQueryStringAtScale(@"-1158.3799999999999", 2), @"-1158.38");
		XCTAssertEqualObjects(MADQueryStringAtScale(@"1079.19", 2), @"1079.19");
		XCTAssertEqualObjects(MADQueryStringAtScale(@"40", 2), @"40.00");
		XCTAssertEqualObjects(MADQueryStringAtScale(@"1234.5", 2), @"1234.50");
		XCTAssertEqualObjects(MADQueryStringAtScale(@"1E-3", 2), @"0.00");
		XCTAssertEqualObjects(MADQueryStringAtScale(@"12345678901234567890123456789012345678.999", 2),
							  @"12345678901234567890123456789012345679.00");
		XCTAssertEqualObjects(MADQueryStringAtScale(@"123456789012345678901234567890123456789.567", 2),
							  @"123456789012345678901234567890123456789.57");
		XCTAssertEqualObjects(MADQueryStringAtScale(@"1e10", 2), @"10000000000.00");
		XCTAssertEqualObjects(MADQueryStringAtScale(@"1.234e-127", 2), @"0.00");
		XCTAssertEqualObjects(MADQueryStringAtScale(@"1e-128", 2), @"0.00");
		XCTAssertEqualObjects(MADQueryStringAtScale(@"-0.004", 2), @"0.00");
		XCTAssertEqualObjects(MADQueryStringAtScale(@"-0.005", 2), @"-0.01");
		NSMutableString *huge = [NSMutableString stringWithString:@"1"];
		for (int i = 0; i < 128; i++) [huge appendString:@"0"];
		[huge appendString:@".00"];
		XCTAssertEqualObjects(MADQueryStringAtScale(@"1e128", 2), huge);
		XCTAssertEqualObjects(MADQueryStringAtScale(@"not-a-number", 2), @"not-a-number");
	}

// Exact decimal values must keep every digit through formatting; the old NSNumber
// double path rounded 1158.38 through a binary double and capped the configured
// precision at 12 places.  NSDecimalNumber values now use exact decimal scaling
// with the documented half-away-from-zero rule.
- (void)testFormattedStringUsesExactDecimalForNSDecimalNumber {

	NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
	[[NSFileManager defaultManager] createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
	NSURL *url = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"decimal-test.sqlite"]];
	MADStore *store = [MADStore storeWithURL:url];
	NSError *contextError = nil;
	XCTAssertTrue([store openWithError:&contextError], @"store open failed: %@", contextError);
	RptqStoreContext *context = [RptqStoreContext contextWithStore:store];
	XCTAssertTrue([context loadAllWithError:&contextError], @"store load failed: %@", contextError);
	RptqDocumentElement *element =
		[context insertObjectForEntity:@"RptqDocumentElement" identifier:0];
	RptqNumericFormat *format =
		[context insertObjectForEntity:@"RptqNumericFormat" identifier:0];
	format.enabled = NO;
	format.decimalCount = 0;
	element.numericFormat = format;

	XCTAssertEqualObjects([element formattedString: MADDataTypeDecimal
										 forValue: [NSDecimalNumber decimalNumberWithString:@"1158.38"]
										  decimals: 2],
						  @"1158.38");
	XCTAssertEqualObjects([element formattedString: MADDataTypeDecimal
										 forValue: [NSDecimalNumber decimalNumberWithString:@"1158.3799999999999"]
										  decimals: 2],
						  @"1158.38");
	XCTAssertEqualObjects([element formattedString: MADDataTypeDecimal
										 forValue: [NSDecimalNumber decimalNumberWithString:@"2.345"]
										  decimals: 2],
						  @"2.35");
	XCTAssertEqualObjects([element formattedString: MADDataTypeDecimal
										 forValue: [NSDecimalNumber decimalNumberWithString:@"-2.345"]
										  decimals: 2],
						  @"-2.35");
	XCTAssertEqualObjects([element formattedString: MADDataTypeDecimal
										 forValue: [NSDecimalNumber decimalNumberWithString:@"-0.00"]
										  decimals: 2],
						  @"0.00");

	NSString *wide = @"12345678901234567890123456789012345678";
	XCTAssertEqualObjects([element formattedString: MADDataTypeDecimal
										 forValue: [NSDecimalNumber decimalNumberWithString:wide]
										  decimals: 0],
						  wide);
	NSString *twentyPlaces = @"0.12345678901234567890";
	XCTAssertEqualObjects([element formattedString: MADDataTypeDecimal
										 forValue: [NSDecimalNumber decimalNumberWithString:twentyPlaces]
										  decimals: 20],
						  twentyPlaces);
	XCTAssertEqualObjects([element formattedString: MADDataTypeDecimal
										 forValue: @"1158.3799999999999"
										  decimals: 2],
						  @"1158.38");
	XCTAssertEqualObjects([element formattedString: MADDataTypeDecimal
										 forValue: @"NaN"
										  decimals: 2],
						  @"NaN");

	format.decimalCount = 3;
	XCTAssertEqualObjects([element formattedString: MADDataTypeDecimal
										 forValue: [NSDecimalNumber decimalNumberWithString:@"1158.38"]
										  decimals: 2],
						  @"1158.380");
	[[NSFileManager defaultManager] removeItemAtPath:directory error:NULL];
}

- (void)testSourceParameterValuesAreRedactedFromDriverErrors {
	NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
	[MADDatabaseDriverRegistry registerDriverClass: [MADQLTestCountingConnection class]];
	MADQLTestExecuteSQLCalls = 0;
	MADQLTestRefuseExecuteSQL = NO;
	MADQLTestEchoSQLOnError = YES;
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = urls;
	provider.countingConnections = YES;
	MADQLExecutionOptions *options = [[MADQLExecutionOptions alloc] init];
	options.parameterValues = @{ @"p": @"secret-value" };
	NSError *error = nil;
	MADQueryResult *result = MADQLExecuteProgramText(
		@"PARAMETER p TEXT; SELECT o.OrderCode AS OrderCode FROM alpha.Orders AS o WHERE o.OrderCode = :p;",
		urls, provider, options, &error);
	MADQLTestEchoSQLOnError = NO;
	XCTAssertNil(result);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.domain, MADQLErrorDomain);
	XCTAssertEqual(error.code, MADQLErrorSource);
	XCTAssertEqualObjects(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_SOURCE");
	XCTAssertTrue([error.localizedDescription containsString: @"rejected the statement"]);
	XCTAssertFalse([error.localizedDescription containsString: @"secret-value"]);
	XCTAssertFalse([error.localizedDescription containsString: @"'secret-value'"]);
	NSError *underlying = error.userInfo[NSUnderlyingErrorKey];
	if (underlying != nil) {
		XCTAssertFalse([underlying.localizedDescription containsString: @"secret-value"]);
		XCTAssertFalse([(underlying.localizedFailureReason ?: @"") containsString: @"secret-value"]);
	}
	MADQLTestExecuteSQLCalls = 0;
}

- (void)testTextParameterRejectsInvalidUTF8 {
	NSDictionary<NSString *, NSURL *> *urls = MADQLFixtureSources();
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = urls;
	unichar lone = 0xD800;
	NSString *invalid = [NSString stringWithCharacters: &lone length: 1];
	MADQLExecutionOptions *options = [[MADQLExecutionOptions alloc] init];
	options.parameterValues = @{ @"p": invalid };
	NSError *error = nil;
	MADQueryResult *result = MADQLExecuteProgramText(
		@"PARAMETER p TEXT; SELECT o.OrderCode AS OrderCode FROM alpha.Orders AS o WHERE o.OrderCode = :p;",
		urls, provider, options, &error);
	XCTAssertNil(result);
	XCTAssertNotNil(error);
	XCTAssertEqualObjects(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_TYPE");
	XCTAssertEqualObjects(error.userInfo[MADQLReasonErrorKey], @"type_mismatch");
	XCTAssertEqual(provider.connectionCalls, 0u);
}

- (void)testExecutorDiskBackedResultRowsPagingAndCleanup {
	NSDictionary<NSString *, NSURL *> *urls = MADQLBigFixture(3000, @"big-disk-result.sqlite3");
	MADQLTestProvider *provider = [[MADQLTestProvider alloc] init];
	provider.urls = urls;
	NSString *query = @"SELECT a.id AS id, a.label AS label FROM big.Big AS a ORDER BY a.id ASC;";
	NSError *error = nil;
	NSSet<NSString *> *before = MADQLTemporaryEntryNames();
	NSUInteger workspaceMark = [MADQLTestWorkspaceObserver mark];
	@autoreleasepool {
		MADQueryResult *result = MADQLExecuteProgramText(query, urls, provider, nil, &error);
		XCTAssertNotNil(result, @"%@", error);
		XCTAssertNil(error);
		XCTAssertEqual(result.rowCount, 3000u);
		XCTAssertEqual(result.returned, 3000u);
		XCTAssertFalse(result.truncated);
		NSArray<NSString *> *ownedWorkspaces = [MADQLTestWorkspaceObserver createdPathsSinceMark: workspaceMark];
		BOOL ownsWorkspace = ownedWorkspaces.count > 0;
		for (NSString *path in ownedWorkspaces) {
			if (![[NSFileManager defaultManager] fileExistsAtPath: path]) ownsWorkspace = NO;
		}
		XCTAssertTrue(ownsWorkspace, @"a live result owns its private workspace");
		NSUInteger indexes[] = { 2999, 0, 1500, 1, 2998, 42, 1234 };
		for (NSUInteger i = 0; i < sizeof(indexes) / sizeof(indexes[0]); i++) {
			NSUInteger index = indexes[i];
			NSArray *row = [result rowAtIndex: index];
			XCTAssertNotNil(row);
			XCTAssertEqual(row.count, 2u);
			XCTAssertEqualObjects(row[0], @(index + 1));
			NSString *expectedLabel = [NSString stringWithFormat: @"row-%lu", (unsigned long)(index + 1)];
			XCTAssertEqualObjects(row[1], expectedLabel);
		}
		XCTAssertNil([result rowAtIndex: 3000]);
		XCTAssertEqualObjects([[result rowAtIndex: 5] objectAtIndex: 1], @"row-6");
	}
	for (NSString *name in MADQLNewTemporaryEntryNames(before, MADQLTemporaryEntryNames())) {
		XCTAssertFalse([name hasPrefix: @"mad-run-"], @"releasing the result removes its workspace: %@", name);
	}

	MADQLExecutionOptions *paging = [[MADQLExecutionOptions alloc] init];
	paging.selectedColumnKeys = @[ @"label" ];
	paging.pageOffset = 1000;
	paging.pageLimit = 250;
	error = nil;
	NSSet<NSString *> *beforePaging = MADQLTemporaryEntryNames();
	@autoreleasepool {
		MADQueryResult *page = MADQLExecuteProgramText(query, urls, provider, paging, &error);
		XCTAssertNotNil(page, @"%@", error);
		XCTAssertNil(error);
		XCTAssertEqual(page.rowCount, 3000u);
		XCTAssertEqual(page.returned, 250u);
		XCTAssertTrue(page.truncated);
		XCTAssertEqualObjects(MADQLColumnKeys(page), (@[ @"label" ]));
		XCTAssertEqualObjects([page rowAtIndex: 0][0], @"row-1001");
		XCTAssertEqualObjects([page rowAtIndex: 125][0], @"row-1126");
		XCTAssertEqualObjects([page rowAtIndex: 249][0], @"row-1250");
		XCTAssertNil([page rowAtIndex: 250]);
		XCTAssertEqual(page.rows.count, 250u);
	}
	for (NSString *name in MADQLNewTemporaryEntryNames(beforePaging, MADQLTemporaryEntryNames())) {
		XCTAssertFalse([name hasPrefix: @"mad-run-"], @"releasing a paged result removes its workspace: %@", name);
	}

	MADQLExecutionOptions *tailOptions = [[MADQLExecutionOptions alloc] init];
	tailOptions.pageOffset = 2990;
	tailOptions.pageLimit = 20;
	error = nil;
	@autoreleasepool {
		MADQueryResult *tail = MADQLExecuteProgramText(query, urls, provider, tailOptions, &error);
		XCTAssertNotNil(tail, @"%@", error);
		XCTAssertNil(error);
		XCTAssertEqual(tail.rowCount, 3000u);
		XCTAssertEqual(tail.returned, 10u);
		XCTAssertTrue(tail.truncated);
		XCTAssertEqualObjects([tail rowAtIndex: 0][0], @2991);
		XCTAssertEqualObjects([tail rowAtIndex: 9][0], @3000);
		XCTAssertNil([tail rowAtIndex: 10]);
	}

	before = MADQLTemporaryEntryNames();
	@autoreleasepool {
		MADQueryResult *rowsResult = MADQLExecuteProgramText(query, urls, provider, nil, &error);
		XCTAssertNotNil(rowsResult, @"%@", error);
		NSArray<NSArray *> *rows = rowsResult.rows;
		XCTAssertEqual(rows.count, 3000u);
		XCTAssertEqualObjects(rows[2999][1], @"row-3000");
		for (NSString *name in MADQLNewTemporaryEntryNames(before, MADQLTemporaryEntryNames())) {
			XCTAssertFalse([name hasPrefix: @"mad-run-"], @"materializing rows releases the workspace: %@", name);
		}
	}

	NSURL *typesURL = MADQLCreateSQLiteFile(@"disk-types.sqlite3", @[
		@"CREATE TABLE T(id INTEGER, amount NUMERIC(12,2), label TEXT, payload BLOB);",
		@"INSERT INTO T VALUES (1,'12.5','café',X'0001FE'),(2,NULL,'',X'');",
	]);
	NSDictionary<NSString *, NSURL *> *typesURLs = @{ @"t": typesURL };
	MADQLTestProvider *typesProvider = [[MADQLTestProvider alloc] init];
	typesProvider.urls = typesURLs;
	error = nil;
	@autoreleasepool {
		MADQueryResult *types = MADQLExecuteProgramText(
			@"SELECT t.id AS id, t.amount AS amount, t.label AS label, t.payload AS payload "
			@"FROM t.T AS t ORDER BY t.id ASC;",
			typesURLs, typesProvider, nil, &error);
		XCTAssertNotNil(types, @"%@", error);
		XCTAssertNil(error);
		XCTAssertEqual(types.rowCount, 2u);
		XCTAssertEqual(types.columns[1].kind, MADQueryValueKindNumber);
		XCTAssertEqual(types.columns[1].scale, 2);
		XCTAssertEqual(types.columns[3].kind, MADQueryValueKindBinary);
		NSArray *first = [types rowAtIndex: 0];
		NSArray *second = [types rowAtIndex: 1];
		const uint8_t bytes[] = { 0x00, 0x01, 0xFE };
		XCTAssertEqualObjects(first[0], @1);
		XCTAssertEqualObjects(first[1], @"12.50");
		XCTAssertEqualObjects(first[2], @"café");
		NSData *expectedPayload = [NSData dataWithBytes: bytes length: sizeof(bytes)];
		XCTAssertEqualObjects(first[3], expectedPayload);
		XCTAssertEqualObjects(second[0], @2);
		XCTAssertEqualObjects(second[1], [NSNull null]);
		XCTAssertEqualObjects(second[2], @"");
		XCTAssertEqualObjects(second[3], [NSData data]);
	}
}

- (void)testExecutorResultWorkspaceBudgetAndCleanup {
	NSDictionary<NSString *, NSURL *> *urls = MADQLBigFixture(100, @"big-budget-result.sqlite3");
	NSString *query = @"SELECT a.id AS id, a.label AS label FROM big.Big AS a ORDER BY a.id ASC;";
	MADQLStatement *statement = MADQLParseExpectSuccess(query);
	XCTAssertNotNil(statement);
	NSDictionary<NSString *, MADQLSourceDescriptor *> *bindings = MADQLBindingsForSources(urls);
	MADQLBoundStatement *bound = [MADQLBinder bindStatement: statement bindings: bindings catalog: nil];
	XCTAssertTrue(bound.succeeded, @"%@", bound.diagnostics);

	MADQLTestProvider *probeProvider = [[MADQLTestProvider alloc] init];
	probeProvider.urls = urls;
	MADQLExecutionOptions *probeOptions = [[MADQLExecutionOptions alloc] init];
	probeOptions.maximumTemporaryBytes = 64ull * 1024 * 1024;
	MADQLExecutor *probe = [[MADQLExecutor alloc] initWithBoundStatement: bound
																bindings: bindings
																provider: probeProvider
																 options: probeOptions];
	NSSet<NSString *> *before = MADQLTemporaryEntryNames();
	unsigned long long peak = 0;
	@autoreleasepool {
		NSError *error = nil;
		MADQueryResult *result = [probe executeWithError: &error];
		XCTAssertNotNil(result, @"%@", error);
		XCTAssertNil(error);
		XCTAssertEqual(result.rowCount, 100u);
		XCTAssertEqualObjects([[result rowAtIndex: 0] objectAtIndex: 0], @1);
		peak = [probe testingPeakWorkspaceBytes];
	}
	MADQL_TEST_RELEASE(probe);
	XCTAssertGreaterThan(peak, 0ull);
	for (NSString *name in MADQLNewTemporaryEntryNames(before, MADQLTemporaryEntryNames())) {
		XCTAssertFalse([name hasPrefix: @"mad-run-"], @"releasing the result removes its workspace: %@", name);
	}

	MADQLTestProvider *exactProvider = [[MADQLTestProvider alloc] init];
	exactProvider.urls = urls;
	MADQLExecutionOptions *exactOptions = [[MADQLExecutionOptions alloc] init];
	exactOptions.maximumTemporaryBytes = peak;
	MADQLExecutor *exact = [[MADQLExecutor alloc] initWithBoundStatement: bound
																bindings: bindings
																provider: exactProvider
																 options: exactOptions];
	@autoreleasepool {
		NSError *error = nil;
		MADQueryResult *exactResult = [exact executeWithError: &error];
		MADQL_TEST_RELEASE(exact);
		XCTAssertNotNil(exactResult, @"%@", error);
		XCTAssertNil(error);
		XCTAssertEqual(exactResult.rowCount, 100u);
		XCTAssertEqualObjects([[exactResult rowAtIndex: 99] objectAtIndex: 1], @"row-100");
	}

	MADQLTestProvider *overProvider = [[MADQLTestProvider alloc] init];
	overProvider.urls = urls;
	MADQLExecutionOptions *overOptions = [[MADQLExecutionOptions alloc] init];
	overOptions.maximumTemporaryBytes = peak - 1;
	MADQLExecutor *over = [[MADQLExecutor alloc] initWithBoundStatement: bound
															   bindings: bindings
															   provider: overProvider
																options: overOptions];
	NSSet<NSString *> *beforeOver = MADQLTemporaryEntryNames();
	@autoreleasepool {
		NSError *error = nil;
		MADQueryResult *overResult = [over executeWithError: &error];
		MADQL_TEST_RELEASE(over);
		XCTAssertNil(overResult);
		XCTAssertNotNil(error);
		XCTAssertEqualObjects(error.domain, MADQLErrorDomain);
		XCTAssertEqual(error.code, MADQLErrorLimit);
		XCTAssertEqualObjects(error.userInfo[MADQLDiagnosticCodeErrorKey], @"E_LIMIT");
		XCTAssertEqualObjects(error.userInfo[MADQLReasonErrorKey], @"budget_exceeded");
	}
	for (NSString *name in MADQLNewTemporaryEntryNames(beforeOver, MADQLTemporaryEntryNames())) {
		XCTAssertFalse([name hasPrefix: @"mad-run-"], @"the refused execution removes its workspace: %@", name);
	}
}


- (void)testSourceOrderLoweringAcrossDrivers {
	MADQLRunSourceOrderLoweringChecks();
}

- (void)testStage3DParserPrinterAndBinder {
	MADQL3DRunParserPrinterChecks();
}

- (void)testStage3DAcceptanceAAndPlanning {
	MADQL3DRunAcceptanceAAndPlanningChecks();
}

- (void)testStage3DSetOperationsExpressionsAndAggregates {
	MADQL3DRunSetOperationAndExpressionChecks();
}
@end
